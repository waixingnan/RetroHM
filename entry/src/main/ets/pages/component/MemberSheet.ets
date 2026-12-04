/*
 * pages/component/MemberSheet.ets —— 会员购买半模态弹层
 * 职责：
 *   1. 展示终身会员的权益与价格；
 *   2. 「立即解锁」拉起应用内支付收银台，支付成功后弹窗提示「终身会员已解锁」；
 *   3. 「恢复购买」用于卸载重装或更换设备后，从华为账号已购记录找回会员。
 * 注意：按 IAP Kit 接入规范，本页面不展示任何支付方式名称/logo 等信息。
 */

import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  MEMBER_PRICE_DISPLAY,
  purchaseMembership,
  restoreMembership,
  saveLocalMembership,
} from '../../common/MemberUtil';
import { appendPayLog } from '../../common/PayLogUtil';

/** MemberBenefitItem —— 单条会员权益 */
interface MemberBenefitItem {
  title: string;
  desc: string;
}

@ComponentV2
export struct MemberSheet {
  /** 购买/恢复成功：由宿主页刷新会员状态并关闭弹层 */
  @Event onPurchased: () => void = () => {
  };
  // 购买进行中标志（防止重复拉起收银台）
  @Local purchasing: boolean = false;
  // 恢复购买进行中标志
  @Local restoring: boolean = false;
  // 会员权益列表
  private benefits: MemberBenefitItem[] = [
    {
      title: '不限数量导入游戏',
      desc: '免费版最多导入 3 个游戏，会员解除数量限制',
    },
    {
      title: '不限设备使用',
      desc: '权益与华为账号绑定，登录同一账号的设备均可使用',
    },
    {
      title: '持续解锁新功能',
      desc: '后续版本升级带来的更多会员功能，免费自动解锁，无需再次付费',
    },
    {
      title: '一次购买，永久有效',
      desc: '终身权益，卸载重装或更换设备后可随时恢复',
    },
  ];

  /** 获取 UIAbility 上下文（IAP 接口需要） */
  private abilityContext(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  /** 发放会员权益：本地持久化 + 弹窗提示 + 通知宿主页 */
  private grantMembership(): void {
    saveLocalMembership(getContext(this).filesDir, true);
    appendPayLog(getContext(this).filesDir, '会员权益已发放: 本地标记已写入');
    this.onPurchased();
    this.getUIContext().showAlertDialog({
      message: '终身会员已解锁',
      confirm: {
        value: '知道了',
        action: () => {
        },
      },
    });
  }

  /** 立即解锁：拉起收银台购买终身会员 */
  private async startPurchase(): Promise<void> {
    if (this.purchasing) {
      return;
    }
    this.purchasing = true;
    try {
      const purchased = await purchaseMembership(this.abilityContext());
      if (purchased) {
        this.grantMembership();
      }
    } catch (error) {
      const err = error as BusinessError;
      this.getUIContext().getPromptAction().showToast({ message: `购买失败：${err.message}` });
    } finally {
      this.purchasing = false;
    }
  }

  /** 恢复购买：从华为账号已购记录找回会员 */
  private async startRestore(): Promise<void> {
    if (this.restoring) {
      return;
    }
    this.restoring = true;
    try {
      const restored = await restoreMembership(this.abilityContext());
      if (restored) {
        this.grantMembership();
      } else {
        this.getUIContext().getPromptAction().showToast({ message: '未找到已购买的会员' });
      }
    } catch (error) {
      const err = error as BusinessError;
      this.getUIContext().getPromptAction().showToast({ message: `恢复失败：${err.message}` });
    } finally {
      this.restoring = false;
    }
  }

  build() {
    Column({ space: 16 }) {
      // 标题
      Column({ space: 6 }) {
        Text('终身会员')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Text('一次购买，终身有效，解锁全部会员权益')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')

      // 权益说明卡片
      Column({ space: 14 }) {
        ForEach(this.benefits, (item: MemberBenefitItem) => {
          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(22)
              .fontColor([$r('app.color.accent_primary')])
            Column({ space: 2 }) {
              Text(item.title)
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
              Text(item.desc)
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
        }, (item: MemberBenefitItem) => item.title)
      }
      .width('100%')
      .padding(16)
      .borderRadius(16)
      .backgroundColor($r('app.color.card_background'))
      .alignItems(HorizontalAlign.Start)

      // 价格
      Text(MEMBER_PRICE_DISPLAY)
        .fontSize(28)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.accent_primary'))

      // 立即解锁按钮
      Button(this.purchasing ? '正在唤起收银台…' : `立即解锁  ${MEMBER_PRICE_DISPLAY}`, {
        type: ButtonType.Capsule,
      })
        .width('100%')
        .height(48)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .backgroundColor($r('app.color.accent_primary'))
        .enabled(!this.purchasing)
        .onClick(() => {
          this.startPurchase();
        })

      // 恢复购买入口（重装/换机找回）
      Text(this.restoring ? '正在恢复…' : '恢复已购买的会员')
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .onClick(() => {
          this.startRestore();
        })
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 8, bottom: 32 })
    .alignItems(HorizontalAlign.Center)
  }
}
