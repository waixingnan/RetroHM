/*
 * pages/tab/MineTab.ets —— 底部导航「我的」页签
 * 职责：
 *   1. 整页单 Scroll（页面底色沉浸延伸进状态栏区域，由根 Scroll
 *      expandSafeArea 铺底色，透明状态栏）；
 *   2. 用户头像（预置动物头像池，首次进入随机分配）与当前身份（游客/永久会员）；
 *   3. 游戏库统计、支持格式说明（左侧彩色圆形图标）；
 *   4. 主题、语言、画面滤镜、按键布局、设置、关于入口（跳转 Navigation 子页）；
 *   5. 可点条目按压反馈：整行灰色高亮（与 Settings 等页面一致）。
 */

import { RomEntry, FORMATS_HINT } from '../../common/RomLibraryUtil';
import { formatSize } from '../../common/GameUtil';
import { loadAppSettings, saveAppSettings } from '../../common/AppSettingsUtil';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';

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

/** 按压反馈时长（行背景高亮，文字不变色不位移，避免闪烁/跳动） */
const PRESSED_DURATION = 100;

/** 用户交流 QQ 群号 */
const QQ_GROUP_NUMBER = '1136744397';

/** QQ 群资料卡 scheme（拉起 QQ 后可在资料卡中申请加群） */
const QQ_GROUP_CARD_LINK =
  `mqqapi://card/show_pslcard?src_type=internal&version=1&uin=${QQ_GROUP_NUMBER}&card_type=group&source=qrcode`;

@ComponentV2
export struct MineTab {
  /** ROM 列表（存储统计展示） */
  @Param romList: RomEntry[] = [];
  /** 是否已是终身会员（会员状态卡展示） */
  @Param isMember: boolean = false;
  /** Navigation 路由栈（由宿主 Index 传入，用于跳转 NavDestination 子页） */
  @Param navPathStack: NavPathStack = new NavPathStack();
  /** 顶部避让高度（状态栏 + Hds 标题栏，vp）：头部内容避开悬浮标题栏 */
  @Param topInset: number = 0;
  /** 底部避让高度（悬浮页签栏 + 手势条，vp）：末尾内容不被悬浮页签栏遮挡 */
  @Param bottomInset: number = 0;
  /** 当前动物头像索引（头像池内） */
  @Local avatarIndex: number = 0;
  /** 当前按压的行 key（'' 无按压；驱动行高亮反馈） */
  @Local pressedKey: string = '';
  /** 整页滚动控制器（宿主创建并绑定给标题栏滚动联动） */
  @Param scroller: Scroller = new Scroller();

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

  /** 按压反馈：Down 记录按下行（行高亮），Up/Cancel 释放；
   *  仅在值变化时赋值（@Local 相同值重复赋值仍会触发状态通知） */
  private pressFeedback(event: TouchEvent, key: string): void {
    if (event.type === TouchType.Down) {
      if (this.pressedKey !== key) {
        this.pressedKey = key;
      }
    } else if ((event.type === TouchType.Up || event.type === TouchType.Cancel)
      && this.pressedKey !== '') {
      this.pressedKey = '';
    }
  }

  /** 支持格式说明弹窗 */
  private showFormatsDialog(): void {
    this.getUIContext().showAlertDialog({
      title: $r('app.string.mine_supported_formats'),
      message: FORMATS_HINT,
      confirm: {
        value: $r('app.string.mine_got_it'),
        action: () => {
        },
      },
    });
  }

  /** 跳转 QQ 加群：拉起 QQ 群资料卡；未安装 QQ 时复制群号并提示 */
  private joinQQGroup(): void {
    const context = getContext(this) as common.UIAbilityContext;
    context.openLink(QQ_GROUP_CARD_LINK, { appLinkingOnly: false }).catch(() => {
      this.copyGroupNumber();
    });
  }

  /** 复制群号到剪贴板并 toast 提示 */
  private copyGroupNumber(): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, QQ_GROUP_NUMBER);
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.mine_qq_group_copied') });
    }).catch(() => {
    });
  }

  /** 点击用户卡片：切换到下一个预置头像并持久化 */
  private cycleAvatar(): void {
    this.avatarIndex = (this.avatarIndex + 1) % AVATAR_OPTIONS.length;
    const filesDir = getContext(this).filesDir;
    const current = loadAppSettings(filesDir);
    current.avatarIndex = this.avatarIndex;
    saveAppSettings(filesDir, current);
  }

  /** 条目左侧彩色圆形图标（emoji + 色底，36vp 圆） */
  @Builder
  private EntryIcon(emoji: string, bgColor: Resource)
  {
    Stack() {
      Text(emoji)
        .fontSize(17)
    }
    .width(36)
    .height(36)
    .borderRadius(18)
    .backgroundColor(bgColor)
  }

  /** QQ 群条目按压态背景（stateStyles 由框架手势驱动：
   *  openLink 拉起外部应用打断触摸时由框架自动复位按压态，
   *  不依赖 onTouch/动画，从机制上杜绝高亮反复重播闪烁） */
  @Styles
  private qqPressedStyle() {
    .backgroundColor($r('app.color.item_pressed_background'))
  }

  /** QQ 群条目常态背景 */
  @Styles
  private qqNormalStyle() {
    .backgroundColor($r('app.color.card_background'))
  }

  build() {
    // 整页单 Scroll：用户卡片 + 白区内容，随滚动整体上移
    Scroll(this.scroller) {
      // ---------- 白区内容（用户资料卡 + 统计 + 设置入口 + QQ 群） ----------
      Column({ space: 12 }) {
        // ---------- 用户资料卡（头像 + 身份昵称，点击切换头像） ----------
        Row({ space: 14 }) {
          // 头像（圆形渐变底）
          Stack() {
            Text(AVATAR_OPTIONS[this.avatarIndex].emoji)
              .fontSize(32)
          }
          .width(64)
          .height(64)
          .borderRadius(32)
          .linearGradient({
            angle: 135,
            colors: [[AVATAR_OPTIONS[this.avatarIndex].bgFrom, 0],
              [AVATAR_OPTIONS[this.avatarIndex].bgTo, 1]],
          })
          .clip(true)

          // 身份昵称 + 换头像提示
          Column() {
            Text(this.isMember ? $r('app.string.mine_member') : $r('app.string.mine_guest'))
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            Text($r('app.string.mine_change_avatar_hint'))
              .fontSize(11)
              .fontColor($r('app.color.text_secondary'))
              .margin({ top: 3 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text('›')
            .fontSize(18)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .padding(16)
        .borderRadius(12)
        .backgroundColor($r('app.color.card_background'))
        .onClick(() => {
          this.cycleAvatar();
        })

        // ---------- 游戏库 ----------
          Column() {
            Row({ space: 12 }) {
              this.EntryIcon('📚', $r('app.color.mine_icon_bg_game'))

              Text($r('app.string.mine_game_library'))
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1)

              Text($r('app.string.mine_game_count', this.romList.length, this.romTotalSizeText()))
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)

            Divider()
              .color($r('app.color.divider_color'))
              .margin({ left: 14, right: 14 })

            Row({ space: 12 }) {
              this.EntryIcon('📄', $r('app.color.mine_icon_bg_formats'))

              Text($r('app.string.mine_supported_formats'))
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1)

              Text($r('app.string.mine_view'))
                .fontSize(13)
                .fontColor($r('app.color.accent_primary'))
            }
            .width('100%')
            .padding(14)
            .backgroundColor(this.pressedKey === 'formats'
              ? $r('app.color.item_pressed_background') : Color.Transparent)
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'formats');
            })
            .onClick(() => {
              this.showFormatsDialog();
            })
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .clip(true)

          // ---------- 设置分组卡片（主题/语言/画面滤镜/PSP/按键布局/设置/关于） ----------
          Column() {
            // 主题
            Row({ space: 12 }) {
              this.EntryIcon('🎨', $r('app.color.mine_icon_bg_theme'))

              Column() {
                Text($r('app.string.mine_theme'))
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text($r('app.string.mine_theme_desc'))
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text('›')
                .fontSize(18)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)
            .backgroundColor(this.pressedKey === 'theme'
              ? $r('app.color.item_pressed_background') : Color.Transparent)
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'theme');
            })
            .onClick(() => {
              this.navPathStack.pushDestination({ name: 'ThemeSettings' }).catch(() => {
              });
            })

            Divider()
              .color($r('app.color.divider_color'))
              .margin({ left: 14, right: 14 })

            // 语言
            Row({ space: 12 }) {
              this.EntryIcon('🌐', $r('app.color.mine_icon_bg_language'))

              Column() {
                Text($r('app.string.mine_language'))
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text($r('app.string.mine_language_desc'))
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text('›')
                .fontSize(18)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)
            .backgroundColor(this.pressedKey === 'language'
              ? $r('app.color.item_pressed_background') : Color.Transparent)
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'language');
            })
            .onClick(() => {
              this.navPathStack.pushDestination({ name: 'LanguageSettings' }).catch(() => {
              });
            })

            Divider()
              .color($r('app.color.divider_color'))
              .margin({ left: 14, right: 14 })

            // 按键布局
            Row({ space: 12 }) {
              this.EntryIcon('🎮', $r('app.color.mine_icon_bg_pad'))

              Column() {
                Text($r('app.string.mine_pad_layout'))
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text($r('app.string.mine_pad_layout_desc'))
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text('›')
                .fontSize(18)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)
            .backgroundColor(this.pressedKey === 'pad'
              ? $r('app.color.item_pressed_background') : Color.Transparent)
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'pad');
            })
            .onClick(() => {
              this.navPathStack.pushDestination({ name: 'PadLayout' }).catch(() => {
              });
            })

            Divider()
              .color($r('app.color.divider_color'))
              .margin({ left: 14, right: 14 })

            // 设置
            Row({ space: 12 }) {
              this.EntryIcon('⚙️', $r('app.color.mine_icon_bg_settings'))

              Column() {
                Text($r('app.string.mine_settings'))
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text($r('app.string.mine_settings_desc'))
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text('›')
                .fontSize(18)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)
            .backgroundColor(this.pressedKey === 'settings'
              ? $r('app.color.item_pressed_background') : Color.Transparent)
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'settings');
            })
            .onClick(() => {
              this.navPathStack.pushDestination({ name: 'Settings' }).catch(() => {
              });
            })

            Divider()
              .color($r('app.color.divider_color'))
              .margin({ left: 14, right: 14 })

            // 关于
            Row({ space: 12 }) {
              this.EntryIcon('ℹ️', $r('app.color.mine_icon_bg_about'))

              Text($r('app.string.mine_about'))
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1)

              Text('›')
                .fontSize(18)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(14)
            .backgroundColor(this.pressedKey === 'about'
              ? $r('app.color.item_pressed_background') : Color.Transparent)
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'about');
            })
            .onClick(() => {
              this.navPathStack.pushDestination({ name: 'About' }).catch(() => {
              });
            })
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .clip(true)

          // ---------- 加入QQ群（独立卡片，拉起 QQ 群资料卡，未安装时复制群号） ----------
          Row({ space: 12 }) {
            this.EntryIcon('🐧', $r('app.color.mine_icon_bg_qq'))

            Text($r('app.string.mine_join_qq_group'))
              .fontSize(15)
              .fontColor($r('app.color.text_primary'))
              .layoutWeight(1)

            Text('›')
              .fontSize(18)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')
          .padding(14)
          .borderRadius(12)
          .clip(true)
          .stateStyles({
            pressed: this.qqPressedStyle,
            normal: this.qqNormalStyle,
          })
          .onClick(() => {
            this.joinQQGroup();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: this.topInset + 10, bottom: this.bottomInset + 24 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    // 沉浸状态栏：根 Scroll 以页面底色延伸铺进状态栏区域，避免露出窗口背景断层
    .backgroundColor($r('app.color.page_background'))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
  }
}
