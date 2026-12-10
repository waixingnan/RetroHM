/*
 * pages/LanguageSettings.ets —— 语言设置页（Navigation 子页，路由表 name=LanguageSettings）
 * 职责：应用语言选择（跟随系统/简体中文/繁体中文/English，四选一，默认跟随系统），
 *      选中即持久化并调用系统接口设置应用偏好语言。
 */

import { loadAppSettings, saveAppSettings, applyAppLanguage } from '../common/AppSettingsUtil';
import { applyStatusBarColor } from '../common/StatusBarUtil';

/** LanguageOption —— 语言选项条目 */
interface LanguageOption {
  label: ResourceStr;         // 展示名称（简体中文/繁體中文/English；语言自身名称，固定显示原样）
  value: string;              // 语言值（zh-Hans/zh-Hant/en）
  description: ResourceStr;   // 效果描述
}

/** 语言选项清单（顺序即展示顺序；默认 system 跟随系统） */
const LANGUAGE_OPTIONS: LanguageOption[] = [
  { label: $r('app.string.lang_system'), value: 'system', description: $r('app.string.lang_system_desc') },
  { label: '简体中文', value: 'zh-Hans', description: $r('app.string.lang_zh_hans_desc') },
  { label: '繁體中文', value: 'zh-Hant', description: $r('app.string.lang_zh_hant_desc') },
  { label: 'English', value: 'en', description: $r('app.string.lang_en_desc') },
];

/** 按压反馈时长（行背景高亮，文字不变色不位移，避免闪烁/跳动） */
const PRESSED_DURATION = 100;

/** 路由表 buildMethod（router_map.json → LanguageSettingsBuilder） */
@Builder
export function LanguageSettingsBuilder() {
  LanguageSettings()
}

@ComponentV2
struct LanguageSettings {
  /** 当前语言偏好（zh-Hans 简体中文 / zh-Hant 繁体中文 / en 英文） */
  @Local language: string = 'system';
  /** 应用沙箱 files 目录（持久化用） */
  private filesDir: string = '';
  /** 当前按压的行 key（'' 无按压；驱动行高亮反馈） */
  @Local pressedKey: string = '';

  aboutToAppear(): void {
    this.filesDir = getContext(this).filesDir;
    this.language = loadAppSettings(this.filesDir).language;
  }

  /** 选中语言（立即持久化并生效） */
  private selectLanguage(language: string): void {
    this.language = language;
    const current = loadAppSettings(this.filesDir);
    current.language = language;
    saveAppSettings(this.filesDir, current);
    applyAppLanguage(language);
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
          // ---------- 语言选项 ----------
          Column() {
            ForEach(LANGUAGE_OPTIONS, (option: LanguageOption) => {
              Column() {
                Row() {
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

                  if (this.language === option.value) {
                    Text('✓')
                      .fontSize(17)
                      .fontWeight(FontWeight.Bold)
                      .fontColor($r('app.color.accent_primary'))
                  }
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 14, bottom: 14 })
                .backgroundColor(this.pressedKey === option.value ? $r('app.color.item_pressed_background') : Color.Transparent)
                .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
                .onTouch((event: TouchEvent) => {
                  this.pressFeedback(event, option.value);
                })
                .onClick(() => {
                  this.selectLanguage(option.value);
                })

                if (option.value !== 'en') {
                  Divider()
                    .color($r('app.color.divider_color'))
                    .margin({ left: 14, right: 14 })
                }
              }
            }, (option: LanguageOption) => option.value)
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .clip(true)

          // ---------- 说明 ----------
          Text($r('app.string.lang_hint'))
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
    .title($r('app.string.lang_title'))
    .backgroundColor($r('app.color.page_background'))
    // 进入时恢复不透明状态栏（与页面底色一致），避免继承沉浸页签的透明状态栏
    .onShown(() => {
      applyStatusBarColor(getContext(this));
    })
  }
}
