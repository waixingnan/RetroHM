/*
 * pages/ThemeSettings.ets —— 主题设置页（Navigation 子页，路由表 name=ThemeSettings）
 * 职责：主题模式选择（跟随系统/深色模式/浅色模式，三选一），
 *      选中即持久化并立即生效（应用内深浅色切换）。
 */

import { loadAppSettings, saveAppSettings, applyThemeMode } from '../common/AppSettingsUtil';

/** ThemeOption —— 主题模式选项条目 */
interface ThemeOption {
  label: string;       // 展示名称（跟随系统/深色模式/浅色模式）
  value: string;       // 模式值（auto/dark/light）
  description: string; // 效果描述
  icon: string;        // 示意图标字符
  swatch: string;      // 示意色块底色
}

/** 主题模式选项清单（顺序即展示顺序） */
const THEME_OPTIONS: ThemeOption[] = [
  { label: '跟随系统', value: 'auto', description: '随系统深浅色自动切换', icon: '◐', swatch: '#6E7686' },
  { label: '深色模式', value: 'dark', description: '强制使用深色主题，夜间更护眼', icon: '☾', swatch: '#1C1C1E' },
  { label: '浅色模式', value: 'light', description: '强制使用浅色主题，日间更清晰', icon: '☀', swatch: '#F2F2F7' },
];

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

          // ---------- 说明 ----------
          Text('选择应用主题，切换后立即生效。')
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
    .title('主题设置')
    .backgroundColor($r('app.color.page_background'))
  }
}
