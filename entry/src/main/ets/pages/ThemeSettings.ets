/*
 * pages/ThemeSettings.ets —— 主题设置页（Navigation 子页，路由表 name=ThemeSettings）
 * 职责：主题模式选择（跟随系统/深色模式/浅色模式，三选一），
 *      选中即持久化并立即生效（应用内深浅色切换）。
 */

import { loadAppSettings, saveAppSettings, applyThemeMode } from '../common/AppSettingsUtil';
import { applyStatusBarColor } from '../common/StatusBarUtil';

/** ThemeOption —— 主题模式选项条目 */
interface ThemeOption {
  label: ResourceStr;       // 展示名称（跟随系统/深色模式/浅色模式）
  value: string;            // 模式值（auto/dark/light）
  description: ResourceStr; // 效果描述
  icon: string;             // 示意图标字符
  swatch: string;           // 示意色块底色
}

/** 主题模式选项清单（顺序即展示顺序） */
const THEME_OPTIONS: ThemeOption[] = [
  { label: $r('app.string.theme_mode_auto'), value: 'auto', description: $r('app.string.theme_mode_auto_desc'), icon: '◐', swatch: '#6E7686' },
  { label: $r('app.string.theme_mode_dark'), value: 'dark', description: $r('app.string.theme_mode_dark_desc'), icon: '☾', swatch: '#1C1C1E' },
  { label: $r('app.string.theme_mode_light'), value: 'light', description: $r('app.string.theme_mode_light_desc'), icon: '☀', swatch: '#F2F2F7' },
];

/** 按压反馈时长（行背景高亮，文字不变色不位移，避免闪烁/跳动） */
const PRESSED_DURATION = 100;

/** 路由表 buildMethod（router_map.json → ThemeSettingsBuilder） */
@Builder
export function ThemeSettingsBuilder() {
  ThemeSettings()
}

@ComponentV2
struct ThemeSettings {
  /** 当前主题模式（auto 跟随系统 / dark 深色 / light 浅色） */
  @Local themeMode: string = 'auto';
  /** 应用沙箱 files 目录（持久化用） */
  private filesDir: string = '';
  /** 当前按压的行 key（'' 无按压；驱动行高亮反馈） */
  @Local pressedKey: string = '';

  aboutToAppear(): void {
    this.filesDir = getContext(this).filesDir;
    this.themeMode = loadAppSettings(this.filesDir).themeMode;
  }

  /** 选中主题模式（立即持久化并生效） */
  private selectTheme(mode: string): void {
    this.themeMode = mode;
    const current = loadAppSettings(this.filesDir);
    current.themeMode = mode;
    saveAppSettings(this.filesDir, current);
    applyThemeMode(getContext(this).getApplicationContext(), mode);
    // 深浅色切换后状态栏颜色需与新页面背景保持一致
    applyStatusBarColor(getContext(this));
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
          // ---------- 主题选项 ----------
          Column() {
            ForEach(THEME_OPTIONS, (option: ThemeOption) => {
              Column() {
                Row({ space: 12 }) {
                  // 示意色块
                  Column() {
                    Text(option.icon)
                      .fontSize(18)
                      .fontColor(Color.White)
                  }
                  .width(40)
                  .height(40)
                  .borderRadius(10)
                  .justifyContent(FlexAlign.Center)
                  .backgroundColor(option.swatch)

                  Column({ space: 3 }) {
                    Text(option.label)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.text_primary'))
                    Text(option.description)
                      .fontSize(12)
                      .fontColor($r('app.color.text_secondary'))
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  if (this.themeMode === option.value) {
                    Text('✓')
                      .fontSize(17)
                      .fontWeight(FontWeight.Bold)
                      .fontColor($r('app.color.accent_primary'))
                  }
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 12, bottom: 12 })
                .backgroundColor(this.pressedKey === option.value ? $r('app.color.item_pressed_background') : Color.Transparent)
                .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
                .onTouch((event: TouchEvent) => {
                  this.pressFeedback(event, option.value);
                })
                .onClick(() => {
                  this.selectTheme(option.value);
                })

                if (option.value !== 'light') {
                  Divider()
                    .color($r('app.color.divider_color'))
                    .margin({ left: 14, right: 14 })
                }
              }
            }, (option: ThemeOption) => option.value)
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .clip(true)

          // ---------- 说明 ----------
          Text($r('app.string.theme_hint'))
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
        }
        .width('100%')
        .height('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 24 })
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .width('100%')
      .height('100%')
    }
    .title($r('app.string.theme_page_title'))
    .backgroundColor($r('app.color.page_background'))
    // 进入时恢复不透明状态栏（与页面底色一致），避免继承沉浸页签的透明状态栏
    .onShown(() => {
      applyStatusBarColor(getContext(this));
    })
  }
}
