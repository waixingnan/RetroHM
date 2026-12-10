/*
 * common/MemberUtil.ets —— 会员管理
 * 职责：
 *   1. 会员权益本地持久化（files/membership.json）；
 *   2. 基于华为 IAP Kit（应用内支付）的终身会员购买与恢复：
 *      - purchaseMembership：拉起收银台购买非消耗型商品，成功后确认发货；
 *      - restoreMembership：查询华为账号已购商品（卸载重装/换设备后找回会员）。
 *   商品需在 AppGallery Connect 配置为「非消耗型商品」，商品 ID 与 MEMBER_PRODUCT_ID 一致。
 */

import { fileIo as fs } from '@kit.CoreFileKit';
import { iap } from '@kit.IAPKit';
import { common } from '@kit.AbilityKit';
import { buffer } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { appendPayLog } from './PayLogUtil';

/** AppGallery Connect 中配置的会员商品 ID（非消耗型商品，一次性购买永久拥有） */
export const MEMBER_PRODUCT_ID: string = 'retrohm_lifetime_member';
/** 购买页展示的价格（与 AppGallery Connect 配置的商品价格保持一致） */
export const MEMBER_PRICE_DISPLAY: string = '¥9.90';
/** 非会员可导入的 ROM 数量上限 */
export const FREE_IMPORT_LIMIT: number = 3;

/**
 * 【会员收费已屏蔽】true：关闭全部会员限制与购买/恢复入口——
 *   - 导入不再受 FREE_IMPORT_LIMIT 限制；
 *   - 首页不再弹出会员购买弹窗；
 *   - 购买/恢复流程直接返回，不拉起 IAP 收银台。
 * 如需恢复收费功能，改回 false 即可（相关调用点均保留）。
 */
export const MEMBERSHIP_DISABLED: boolean = true;

/** MembershipRecord —— 本地会员记录（membership.json） */
interface MembershipRecord {
  lifetime: boolean;
}

/** PurchaseDataRaw —— IAP 购买结果外层数据（PurchaseData 的 JSON） */
interface PurchaseDataRaw {
  type?: number;
  jwsPurchaseOrder?: string;
}

/** PurchaseOrderPayloadRaw —— 解码 JWS 后的订单负载（仅声明用到的字段） */
interface PurchaseOrderPayloadRaw {
  productId?: string;
  purchaseToken?: string;
  purchaseOrderId?: string;
  purchaseOrderRevocationReasonCode?: string;
}

/** IapError —— IAP 流程异常（携带华为应用内支付错误码） */
export class IapError extends Error {
  readonly iapCode: number;

  constructor(code: number, message: string) {
    super(message);
    this.name = 'IapError';
    this.iapCode = code;
  }
}

/** 读取本地会员标记（文件缺失或损坏时视为非会员） */
export function loadLocalMembership(filesDir: string): boolean {
  const path = `${filesDir}/membership.json`;
  try {
    if (!fs.accessSync(path)) {
      return false;
    }
    const raw = JSON.parse(fs.readTextSync(path)) as MembershipRecord;
    return raw.lifetime === true;
  } catch (error) {
    return false;
  }
}

/** 写入本地会员标记 */
export function saveLocalMembership(filesDir: string, member: boolean): void {
  const record: MembershipRecord = { lifetime: member };
  const path = `${filesDir}/membership.json`;
  const file = fs.openSync(path,
    fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(file.fd, JSON.stringify(record));
  } finally {
    fs.closeSync(file);
  }
}

/** 开发者临时解锁时长（关于页连点解锁，24 小时后自动恢复限制） */
export const DEV_UNLOCK_DURATION_MS: number = 24 * 60 * 60 * 1000;

/** DevUnlockRecord —— 开发者临时解锁记录（dev_unlock.json） */
interface DevUnlockRecord {
  unlockAt: number; // 解锁时刻（毫秒时间戳）
}

/** 是否处于开发者临时解锁期（解锁起 24 小时内会员限制不生效） */
export function isDevUnlocked(filesDir: string): boolean {
  const path = `${filesDir}/dev_unlock.json`;
  try {
    if (!fs.accessSync(path)) {
      return false;
    }
    const raw = JSON.parse(fs.readTextSync(path)) as DevUnlockRecord;
    return typeof raw.unlockAt === 'number'
      && Date.now() - raw.unlockAt < DEV_UNLOCK_DURATION_MS;
  } catch (error) {
    return false;
  }
}

/** 开发者临时解锁会员限制（从当前时刻起 24 小时） */
export function unlockMembershipTemporarily(filesDir: string): void {
  const record: DevUnlockRecord = { unlockAt: Date.now() };
  const path = `${filesDir}/dev_unlock.json`;
  const file = fs.openSync(path,
    fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(file.fd, JSON.stringify(record));
  } finally {
    fs.closeSync(file);
  }
}

/**
 * 解码 JWS 的 Payload 段（Base64URL 编码的订单 JSON）。
 * 说明：客户端仅解码不验签；有应用服务器时建议改为服务端解码验签。
 */
function decodeJwsPayload(jws: string): PurchaseOrderPayloadRaw | undefined {
  const parts = jws.split('.');
  if (parts.length !== 3) {
    return undefined;
  }
  // Base64URL → Base64：替换字母表字符并补齐填充
  let base64 = parts[1].replace(/-/g, '+').replace(/_/g, '/');
  const pad = base64.length % 4;
  if (pad === 2) {
    base64 += '==';
  } else if (pad === 3) {
    base64 += '=';
  }
  try {
    const orderJson = buffer.from(base64, 'base64').toString('utf-8');
    return JSON.parse(orderJson) as PurchaseOrderPayloadRaw;
  } catch (error) {
    return undefined;
  }
}

/** 确认发货，完成购买流程（已发货过的订单静默忽略） */
async function finishOrder(context: common.UIAbilityContext,
  payload: PurchaseOrderPayloadRaw): Promise<void> {
  if (payload.purchaseToken === undefined || payload.purchaseOrderId === undefined) {
    return;
  }
  const parameter: iap.FinishPurchaseParameter = {
    productType: iap.ProductType.NONCONSUMABLE,
    purchaseToken: payload.purchaseToken,
    purchaseOrderId: payload.purchaseOrderId,
  };
  try {
    await iap.finishPurchase(context, parameter);
    appendPayLog(context.filesDir, `确认发货成功: 订单号=${payload.purchaseOrderId}`);
  } catch (error) {
    const err = error as BusinessError;
    // 1001860053：订单已完成发货，无需重复处理
    if (err.code !== iap.IAPErrorCode.PURCHASE_FINISHED) {
      appendPayLog(context.filesDir, `确认发货失败: code=${err.code}, message=${err.message}`);
      console.error(`[RetroHM] finishPurchase failed: ${err.code} ${err.message}`);
    }
  }
}

/** 判断订单是否为有效的会员购买（商品匹配且未退款撤销） */
function isMemberOrder(payload: PurchaseOrderPayloadRaw): boolean {
  if (payload.productId !== MEMBER_PRODUCT_ID) {
    return false;
  }
  // 撤销原因非空代表已退款，不再享有权益
  const revoked = payload.purchaseOrderRevocationReasonCode;
  return revoked === undefined || revoked.length === 0;
}

/**
 * 发起终身会员购买：拉起 IAP 收银台。
 * 返回 true 表示购买成功（或已拥有该商品）；用户取消返回 false；其他失败抛出 BusinessError。
 */
export async function purchaseMembership(context: common.UIAbilityContext): Promise<boolean> {
  // 【会员收费已屏蔽】不拉起收银台
  if (MEMBERSHIP_DISABLED) {
    return false;
  }
  // 检查当前华为账号所在服务地是否支持 IAP（未登录/不支持地区会抛错）
  try {
    await iap.queryEnvironmentStatus(context);
  } catch (error) {
    const err = error as BusinessError;
    appendPayLog(context.filesDir, `环境检查失败: code=${err.code}, message=${err.message}`);
    throw new IapError(err.code, err.message);
  }
  appendPayLog(context.filesDir, `发起购买: 商品ID=${MEMBER_PRODUCT_ID}`);
  const parameter: iap.PurchaseParameter = {
    productId: MEMBER_PRODUCT_ID,
    productType: iap.ProductType.NONCONSUMABLE,
  };
  try {
    const result: iap.CreatePurchaseResult = await iap.createPurchase(context, parameter);
    appendPayLog(context.filesDir, '支付成功（收银台已返回）');
    // 解析订单负载并确认发货（解码失败不影响权益发放，订单可经恢复流程补处理）
    const data = JSON.parse(result.purchaseData) as PurchaseDataRaw;
    if (data.jwsPurchaseOrder) {
      const payload = decodeJwsPayload(data.jwsPurchaseOrder);
      if (payload !== undefined) {
        appendPayLog(context.filesDir, `订单信息: 订单号=${payload.purchaseOrderId ?? '未知'}`);
        await finishOrder(context, payload);
      } else {
        appendPayLog(context.filesDir, '订单数据解码失败（不影响权益发放）');
      }
    }
    return true;
  } catch (error) {
    const err = error as BusinessError;
    if (err.code === iap.IAPErrorCode.USER_CANCELED) {
      appendPayLog(context.filesDir, '用户取消支付');
      return false;
    }
    // 1001860051：已拥有该商品（此前已购买过），直接视为解锁成功
    if (err.code === iap.IAPErrorCode.PRODUCT_OWNED) {
      appendPayLog(context.filesDir, '已拥有该商品（此前已购买），直接解锁');
      return true;
    }
    appendPayLog(context.filesDir, `购买失败: code=${err.code}, message=${err.message}`);
    throw new IapError(err.code, err.message);
  }
}

/**
 * 从华为账号已购记录恢复会员（卸载重装/换设备后找回）。
 * 找到有效会员订单返回 true（并补发货）；未登录、网络异常或未购买返回 false。
 */
export async function restoreMembership(context: common.UIAbilityContext): Promise<boolean> {
  // 【会员收费已屏蔽】不查询已购记录
  if (MEMBERSHIP_DISABLED) {
    return false;
  }
  const parameter: iap.QueryPurchasesParameter = {
    productType: iap.ProductType.NONCONSUMABLE,
    queryType: iap.PurchaseQueryType.CURRENT_ENTITLEMENT,
  };
  try {
    const result: iap.QueryPurchaseResult = await iap.queryPurchases(context, parameter);
    const purchaseDataList: string[] = result.purchaseDataList ?? [];
    for (const purchaseData of purchaseDataList) {
      const data = JSON.parse(purchaseData) as PurchaseDataRaw;
      if (!data.jwsPurchaseOrder) {
        continue;
      }
      const payload = decodeJwsPayload(data.jwsPurchaseOrder);
      if (payload === undefined || !isMemberOrder(payload)) {
        continue;
      }
      appendPayLog(context.filesDir, `已购查询: 找到会员订单, 订单号=${payload.purchaseOrderId ?? '未知'}`);
      await finishOrder(context, payload); // 掉单补发货
      return true;
    }
    return false;
  } catch (error) {
    const err = error as BusinessError;
    appendPayLog(context.filesDir, `已购查询失败: code=${err.code}, message=${err.message}`);
    console.error(`[RetroHM] queryPurchases failed: ${err.code} ${err.message}`);
    return false;
  }
}
