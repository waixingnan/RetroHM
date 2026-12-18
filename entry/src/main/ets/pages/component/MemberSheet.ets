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
  title: ResourceStr;
  desc: ResourceStr;
}

@ComponentV2
export struct MemberSheet {
  /** 购买/恢复成功：由宿主页刷新会员状态并关闭弹层 */
  @Event onPurchased: () => void = () => {
  };
  /** 点击自绘关闭按钮（仅 showClose=true 时显示，宿主页隐藏系统标题栏时使用） */
  @Event onClose: () => void = () => {
  };
  /** 是否显示右上角圆形关闭按钮（样式与系统 showClose 一致） */
  @Param showClose: boolean = false;
  // 购买进行中标志（防止重复拉起收银台）
  @Local purchasing: boolean = false;
  // 恢复购买进行中标志
  @Local restoring: boolean = false;
  // 会员权益列表
  private benefits: MemberBenefitItem[] = [
    {
      title: $r('app.string.membersheet_benefit_1_title'),
      desc: $r('app.string.membersheet_benefit_1_desc'),
    },
    {
      title: $r('app.string.membersheet_benefit_2_title'),
      desc: $r('app.string.membersheet_benefit_2_desc'),
    },
    {
      title: $r('app.string.membersheet_benefit_3_title'),
      desc: $r('app.string.membersheet_benefit_3_desc'),
    },
    {
      title: $r('app.string.membersheet_benefit_4_title'),
      desc: $r('app.string.membersheet_benefit_4_desc'),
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
      message: $r('app.string.membersheet_unlocked'),
      confirm: {
        value: $r('app.string.membersheet_got_it'),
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
      this.getUIContext().getPromptAction().showToast({
        message: $r('app.string.membersheet_purchase_failed', err.message),
      });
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
        this.getUIContext().getPromptAction().showToast({
          message: $r('app.string.membersheet_restore_empty'),
        });
      }
    } catch (error) {
      const err = error as BusinessError;
      this.getUIContext().getPromptAction().showToast({
        message: $r('app.string.membersheet_restore_failed', err.message),
      });
    } finally {
      this.restoring = false;
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column({ space: 16 }) {
        // 标题（弹窗内居中显示；系统弹层左上角的标题栏已由宿主页关闭）
        Column({ space: 6 }) {
          Text($r('app.string.membersheet_title'))
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Text($r('app.string.membersheet_subtitle'))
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
          }, (item: MemberBenefitItem, index: number) => `benefit_${index}`)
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
        Button(this.purchasing ? $r('app.string.membersheet_purchasing')
          : $r('app.string.membersheet_unlock_button', MEMBER_PRICE_DISPLAY), {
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
        Text(this.restoring ? $r('app.string.membersheet_restoring')
          : $r('app.string.membersheet_restore_entry'))
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .onClick(() => {
            this.startRestore();
          })
      }
      .width('100%')
      .padding({ left: 24, right: 24, top: 8, bottom: 32 })
      .alignItems(HorizontalAlign.Center)

      // 右上角关闭按钮（宿主页隐藏系统标题栏时使用；样式与系统 showClose 一致：圆形浅灰底 + xmark）
      if (this.showClose) {
        Button() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(20)
            .fontColor([$r('app.color.text_primary')])
        }
        .width(40)
        .height(40)
        .type(ButtonType.Circle)
        .backgroundColor('#0D000000')
        .margin({ top: 12, right: 16 })
        .onClick(() => {
          this.onClose();
        })
      }
    }
    .width('100%')
  }
}
