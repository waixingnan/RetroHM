/*
 * pages/tab/MineTab.ets —— 底部导航「我的」页签
 * 职责：
 *   1. 用户头像（预置动物头像池，首次进入随机分配）与当前身份（游客/永久会员）；
 *   2. 会员状态卡（已开通会员时展示）；
 *   3. 游戏库统计、支持格式说明；
 *   4. 主题、画面滤镜、设置、关于入口（跳转 Navigation 子页）。
 */

import { RomEntry, FORMATS_HINT } from '../../common/RomLibraryUtil';
import { formatSize } from '../../common/GameUtil';
import { loadAppSettings, saveAppSettings } from '../../common/AppSettingsUtil';

/** AvatarOption —— 预置动物头像（类似 QQ 的动物头像） */
interface AvatarOption {
  emoji: string; // 动物 emoji
  bgFrom: string; // 圆形底渐变起始色
  bgTo: string; // 圆形底渐变结束色
}

/** 预置动物头像池 */
const AVATAR_OPTIONS: AvatarOption[] = [
  { emoji: '🦊', bgFrom: '#FFE0B2', bgTo: '#FFB74D' },
  { emoji: '🐰', bgFrom: '#F8BBD0', bgTo: '#F48FB1' },
  { emoji: '🐼', bgFrom: '#ECEFF1', bgTo: '#B0BEC5' },
  { emoji: '🐻', bgFrom: '#D7CCC8', bgTo: '#A1887F' },
  { emoji: '🐱', bgFrom: '#E1F5FE', bgTo: '#81D4FA' },
  { emoji: '🐶', bgFrom: '#DCEDC8', bgTo: '#AED581' },
  { emoji: '🐨', bgFrom: '#E0F2F1', bgTo: '#80CBC4' },
  { emoji: '🐯', bgFrom: '#FFCCBC', bgTo: '#FF8A65' },
  { emoji: '🦁', bgFrom: '#FFF3E0', bgTo: '#FFB74D' },
  { emoji: '🐮', bgFrom: '#F0F4C3', bgTo: '#DCE775' },
  { emoji: '🐷', bgFrom: '#FCE4EC', bgTo: '#F8BBD0' },
  { emoji: '🐸', bgFrom: '#C8E6C9', bgTo: '#81C784' },
];

@ComponentV2
export struct MineTab {
  /** ROM 列表（存储统计展示） */
  @Param romList: RomEntry[] = [];
  /** 是否已是终身会员（会员状态卡展示） */
  @Param isMember: boolean = false;
  /** Navigation 路由栈（由宿主 Index 传入，用于跳转 NavDestination 子页） */
  @Param navPathStack: NavPathStack = new NavPathStack();
  /** 当前动物头像索引（头像池内） */
  @Local avatarIndex: number = 0;

  aboutToAppear(): void {
    const filesDir = getContext(this).filesDir;
    const current = loadAppSettings(filesDir);
    if (current.avatarIndex < 0 || current.avatarIndex >= AVATAR_OPTIONS.length) {
      // 首次进入：从动物头像池随机分配一个并持久化（之后保持稳定）
      current.avatarIndex = Math.floor(Math.random() * AVATAR_OPTIONS.length);
      saveAppSettings(filesDir, current);
    }
    this.avatarIndex = current.avatarIndex;
  }

  /** ROM 库总大小（存储统计展示） */
  private romTotalSizeText(): string {
    let total = 0;
    for (const rom of this.romList) {
      total += rom.size;
    }
    return formatSize(total);
  }

  /** 支持格式说明弹窗 */
  private showFormatsDialog(): void {
    this.getUIContext().showAlertDialog({
      title: '支持的格式',
      message: FORMATS_HINT,
      confirm: {
        value: '知道了',
        action: () => {
        },
      },
    });
  }

  build() {
    Column() {
      Row() {
        Text('我的')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })

      Scroll() {
        Column({ space: 12 }) {
          // ---------- 用户头像与当前身份 ----------
          Column({ space: 8 }) {
            Stack() {
              Text(AVATAR_OPTIONS[this.avatarIndex].emoji)
                .fontSize(46)
            }
            .width(84)
            .height(84)
            .borderRadius(42)
            .linearGradient({
              angle: 135,
              colors: [[AVATAR_OPTIONS[this.avatarIndex].bgFrom, 0],
                [AVATAR_OPTIONS[this.avatarIndex].bgTo, 1]],
            })
            .clip(true)

            Text('游客')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
          }
          .width('100%')
          .margin({ top: 4, bottom: 4 })

          // ---------- 游戏库 ----------
          Column() {
            Row() {
              Text('游戏库')
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
              Blank()
              Text(`${this.romList.length} 个游戏 · ${this.romTotalSizeText()}`)
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)

            Divider()
              .color($r('app.color.divider_color'))
              .margin({ left: 14, right: 14 })

            Row() {
              Text('支持的格式')
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
              Blank()
              Text('查看')
                .fontSize(13)
                .fontColor($r('app.color.accent_primary'))
            }
            .width('100%')
            .padding(14)
            .onClick(() => {
              this.showFormatsDialog();
            })
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))

          // ---------- 设置分组卡片（主题/画面滤镜/按键布局/设置/关于） ----------
          Column() {
            // 主题
            Row() {
              Column() {
                Text('主题')
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text('跟随系统、深色或浅色主题')
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)

              Blank()

              Text('›')
                .fontSize(18)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)
            .onClick(() => {
              this.navPathStack.pushDestination({ name: 'ThemeSettings' }).catch(() => {
              });
            })

            Divider()
              .color($r('app.color.divider_color'))
              .margin({ left: 14, right: 14 })

            // 画面滤镜
            Row() {
              Column() {
                Text('画面滤镜')
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text('扫描线、CRT、点阵等复古画面效果')
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)

              Blank()

              Text('›')
                .fontSize(18)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)
            .onClick(() => {
              this.navPathStack.pushDestination({ name: 'ScreenFilter' }).catch(() => {
              });
            })

            Divider()
              .color($r('app.color.divider_color'))
              .margin({ left: 14, right: 14 })

            // 按键布局
            Row() {
              Column() {
                Text('按键布局')
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text('调整横屏与竖屏下按键位置，对全部游戏生效')
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)

              Blank()

              Text('›')
                .fontSize(18)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)
            .onClick(() => {
              this.navPathStack.pushDestination({ name: 'PadLayout' }).catch(() => {
              });
            })

            Divider()
              .color($r('app.color.divider_color'))
              .margin({ left: 14, right: 14 })

            // 设置
            Row() {
              Column() {
                Text('设置')
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text('震动反馈、主题、封面下载、帧率与滤镜')
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)

              Blank()

              Text('›')
                .fontSize(18)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)
            .onClick(() => {
              this.navPathStack.pushDestination({ name: 'Settings' }).catch(() => {
              });
            })

            Divider()
              .color($r('app.color.divider_color'))
              .margin({ left: 14, right: 14 })

            // 关于
            Row() {
              Text('关于')
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
              Blank()
              Text('›')
                .fontSize(18)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)
            .onClick(() => {
              this.navPathStack.pushDestination({ name: 'About' }).catch(() => {
              });
            })
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .width('100%')
    }
    .width('100%')
    .height('100%')
  }
}
