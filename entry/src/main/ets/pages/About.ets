/*
 * pages/About.ets —— 关于页（Navigation 子页，路由表 name=About）
 * 职责：
 *   1. 展示应用图标、名称、版本号（读取自 bundleManager）；
 *   2. 应用简介（本地复古游戏模拟器说明）；
 *   3. 内置模拟器核心及开源致谢。
 */

import { bundleManager } from '@kit.AbilityKit';
import { MEMBERSHIP_DISABLED, unlockMembershipTemporarily } from '../common/MemberUtil';
import { applyStatusBarColor } from '../common/StatusBarUtil';

/** CoreCredit —— 内置模拟器核心条目 */
interface CoreCredit {
  label: string; // 平台（如 GB/GBC）
  name: string;  // 核心名称
}

/** 内置模拟器核心清单（与 RomLibraryUtil 中核心页签一致） */
const CORE_CREDITS: CoreCredit[] = [
  { label: 'GB/GBC', name: 'Gambatte' },
  { label: 'FC/NES', name: 'FCEUmm' },
  { label: 'GBA', name: 'mGBA' },
];

/** 按压反馈时长（行背景高亮，文字不变色不位移，避免闪烁/跳动） */
const PRESSED_DURATION = 100;

/** 路由表 buildMethod（router_map.json → AboutBuilder） */
@Builder
export function AboutBuilder() {
  About()
}

@ComponentV2
struct About {
  /** 应用版本号（进入页面时读取，读取失败回退 1.0.0） */
  @Local versionName: string = '1.0.0';
  /** 当前按压的行 key（'' 无按压；驱动行高亮反馈） */
  @Local pressedKey: string = '';
  // 「拾光模拟器」连点计数与上次点击时刻（2 秒内连点 5 次解锁会员限制 24 小时）
  private titleTapCount: number = 0;
  private titleLastTapMs: number = 0;
  // 本页路由栈（NavDestination onReady 时由系统注入）
  private navPathStack: NavPathStack = new NavPathStack();

  aboutToAppear(): void {
    this.loadVersionName();
  }

  /** 从包信息读取版本号 */
  private loadVersionName(): void {
    bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT)
      .then((info: bundleManager.BundleInfo) => {
        this.versionName = info.versionName;
      })
      .catch(() => {
      });
  }

  /** 「拾光模拟器」点击：2 秒内连点 5 次临时解锁会员限制（24 小时后自动恢复） */
  private onAppTitleTap(): void {
    // 【会员收费已屏蔽】临时解锁入口不再生效
    if (MEMBERSHIP_DISABLED) {
      return;
    }
    const now = Date.now();
    if (now - this.titleLastTapMs > 2000) {
      this.titleTapCount = 0;
    }
    this.titleLastTapMs = now;
    this.titleTapCount++;
    if (this.titleTapCount >= 5) {
      this.titleTapCount = 0;
      unlockMembershipTemporarily(getContext(this).filesDir);
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.about_dev_unlock_toast') });
    }
  }

  /** 按压反馈：Down 记录按下行（行高亮），Up/Cancel 释放 */
  private pressFeedback(event: TouchEvent, key: string): void {
    if (event.type === TouchType.Down) {
      this.pressedKey = key;
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.pressedKey = '';
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: 12 }) {
          // ---------- 应用信息：图标 / 名称 / 版本 ----------
          Column({ space: 10 }) {
            // 应用启动图标（分层图标：背景层 + 前景层合成，同桌面图标）
            // Stack() {
            //   Image($r('app.media.background'))
            //     .width(72)
            //     .height(72)
            //     .objectFit(ImageFit.Cover)
            //   Image($r('app.media.foreground'))
            //     .width(72)
            //     .height(72)
            //     .objectFit(ImageFit.Cover)
            // }
            // .width(72)
            // .height(72)
            // .borderRadius(18)
            // .clip(true)
            // .margin({ top: 14 })

            Text($r('app.string.about_app_name'))
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
              .backgroundColor(this.pressedKey === 'title' ? $r('app.color.item_pressed_background') : Color.Transparent)
              .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
              .onTouch((event: TouchEvent) => {
                this.pressFeedback(event, 'title');
              })
              .onClick(() => {
                this.onAppTitleTap();
              })

            Text($r('app.string.about_version', this.versionName))
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .margin({ bottom: 4 })
          }
          .width('100%')
          // .borderRadius(12)
          // .backgroundColor($r('app.color.card_background'))

          // ---------- 应用简介 ----------
          Column() {
            Text($r('app.string.about_intro_title'))
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .padding({ left: 14, right: 14, top: 14 })

            Text($r('app.string.about_intro_desc'))
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .lineHeight(20)
              .padding({ left: 14, right: 14, top: 8, bottom: 14 })
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .alignItems(HorizontalAlign.Start)

          // ---------- 内置模拟器核心（开源致谢） ----------
          Column() {
            Text($r('app.string.about_core_title'))
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .padding({ left: 14, right: 14, top: 14 })

            ForEach(CORE_CREDITS, (credit: CoreCredit) => {
              Row() {
                Text(credit.label)
                  .fontSize(13)
                  .fontColor($r('app.color.text_primary'))
                Blank()
                Text(credit.name)
                  .fontSize(13)
                  .fontColor($r('app.color.text_secondary'))
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 10, bottom: 10 })
            }, (credit: CoreCredit) => credit.name)

            Divider()
              .color($r('app.color.divider_color'))
              .margin({ left: 14, right: 14 })

            Text($r('app.string.about_core_thanks'))
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
              .lineHeight(18)
              .padding({ left: 14, right: 14, top: 10, bottom: 14 })
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .alignItems(HorizontalAlign.Start)

          // ---------- 开源许可 ----------
          Column({ space: 6 }) {
            Text($r('app.string.about_license_title'))
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
              .width('100%')
            Text($r('app.string.about_license_desc'))
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
              .lineHeight(18)
              .width('100%')
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .padding(14)
          .alignItems(HorizontalAlign.Start)

          // ---------- 隐私政策入口 ----------
          Column() {
            Row() {
              Text($r('app.string.privacy_title'))
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
              Blank()
              Text('›')
                .fontSize(18)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)
            .backgroundColor(this.pressedKey === 'privacy' ? $r('app.color.item_pressed_background') : Color.Transparent)
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'privacy');
            })
            .onClick(() => {
              this.navPathStack.pushDestination({ name: 'PrivacyPolicy' }).catch(() => {
              });
            })
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .clip(true)
        }
        .height('100%')
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 24 })
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .width('100%')
      .height('100%')
    }
    .title($r('app.string.about_title'))
    .backgroundColor($r('app.color.page_background'))
    // 进入时恢复不透明状态栏（与页面底色一致），避免继承沉浸页签的透明状态栏
    .onShown(() => {
      applyStatusBarColor(getContext(this));
    })
    .onReady((ctx: NavDestinationContext) => {
      this.navPathStack = ctx.pathStack;
    })
  }
}
