/*
 * pages/Settings.ets —— 设置页（Navigation 子页，路由表 name=Settings）
 * 职责：
 *   1. 按键震动反馈（总开关 + 高/中/低档位），变更立即持久化；
 *   2. 联网获取游戏封面、游戏帧率显示开关；
 *   3. 导出日志（已屏蔽，设置页不再展示）。
 */

import { loadAppSettings, saveAppSettings } from '../common/AppSettingsUtil';

/** VibrationOption —— 按键震动反馈档位选项 */
interface VibrationOption {
  label: ResourceStr; // 显示名（高/中/低）
  value: string; // 档位值（high/mid/low）
}

/** 按键震动反馈档位选项（设置页「按键震动反馈」） */
const VIBRATION_OPTIONS: VibrationOption[] = [
  { label: $r('app.string.settings_vibration_high'), value: 'high' },
  { label: $r('app.string.settings_vibration_mid'), value: 'mid' },
  { label: $r('app.string.settings_vibration_low'), value: 'low' },
];

/** 路由表 buildMethod（router_map.json → SettingsBuilder） */
@Builder
export function SettingsBuilder() {
  Settings()
}

@ComponentV2
struct Settings {
  /** 应用沙箱 files 目录（持久化用） */
  private filesDir: string = '';
  // 按键震动反馈总开关（关闭后游戏页按键不震动）
  @Local vibrationEnabled: boolean = true;
  // 按键震动反馈档位（high/mid/low；游戏页虚拟手柄按键按下时震动）
  @Local vibrationLevel: string = 'mid';
  // 联网获取游戏封面（libretro 缩略图库，仅本机缓存显示）
  @Local fetchArtwork: boolean = true;
  // 游戏帧率显示总开关（全部游戏生效；单游戏可在详情页/游戏内单独关闭）
  @Local showFps: boolean = true;

  aboutToAppear(): void {
    this.filesDir = getContext(this).filesDir;
    const settings = loadAppSettings(this.filesDir);
    this.vibrationEnabled = settings.vibrationEnabled;
    this.vibrationLevel = settings.vibrationLevel;
    this.fetchArtwork = settings.fetchArtwork;
    this.showFps = settings.showFps;
  }

  /** 切换按键震动反馈档位（立即持久化） */
  private setVibrationLevel(level: string): void {
    this.vibrationLevel = level;
    this.persistAppSettings();
  }

  /** 切换按键震动反馈开关（立即持久化） */
  private setVibrationEnabled(enabled: boolean): void {
    this.vibrationEnabled = enabled;
    this.persistAppSettings();
  }

  /** 切换联网获取游戏封面开关（立即持久化） */
  private setFetchArtwork(enabled: boolean): void {
    this.fetchArtwork = enabled;
    this.persistAppSettings();
  }

  /** 切换游戏帧率显示总开关（立即持久化，全部游戏生效） */
  private setShowFps(enabled: boolean): void {
    this.showFps = enabled;
    this.persistAppSettings();
  }

  /** 持久化应用设置（读取现值合并后保存，避免覆盖未在本页编辑的字段如主题/画面滤镜） */
  private persistAppSettings(): void {
    const current = loadAppSettings(this.filesDir);
    current.vibrationEnabled = this.vibrationEnabled;
    current.vibrationLevel = this.vibrationLevel;
    current.fetchArtwork = this.fetchArtwork;
    current.showFps = this.showFps;
    saveAppSettings(this.filesDir, current);
  }

  // 【导出日志功能已屏蔽】分享日志方法暂不使用，如需恢复请连同 build() 内注释块与以下导入一起还原：
  // import { appendPayLog, hasPayLog, payLogPath } from '../common/PayLogUtil';
  // import { loadLocalMembership } from '../common/MemberUtil';
  // import { common } from '@kit.AbilityKit';
  // import { systemShare } from '@kit.ShareKit';
  // import { uniformTypeDescriptor } from '@kit.ArkData';
  // import { fileUri } from '@kit.CoreFileKit';
  // import { BusinessError } from '@kit.BasicServicesKit';
  /*
  private shareLog(): void {
    const filesDir = getContext(this).filesDir;
    if (!hasPayLog(filesDir)) {
      this.getUIContext().getPromptAction().showToast({ message: '暂无日志' });
      return;
    }
    // 导出前记录当前本地会员状态，便于核对
    appendPayLog(filesDir, `导出日志，当前本地会员标记: ${loadLocalMembership(filesDir)}`);
    const record: systemShare.SharedRecord = {
      utd: uniformTypeDescriptor.UniformDataType.PLAIN_TEXT,
      uri: fileUri.getUriFromPath(payLogPath(filesDir)),
      title: 'RetroHM支付日志',
    };
    const data: systemShare.SharedData = new systemShare.SharedData(record);
    const controller: systemShare.ShareController = new systemShare.ShareController(data);
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    controller.show(context, {}).catch((error: BusinessError) => {
      this.getUIContext().getPromptAction().showToast({ message: `分享失败：${error.message}` });
    });
  }
  */

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: 12 }) {
          // 【联网下载海报功能已屏蔽】联网获取封面开关已无实际作用，暂时屏蔽该设置项
          /*
          // ---------- 联网获取游戏封面 ----------
          Column() {
            Row() {
              Column() {
                Text($r('app.string.settings_fetch_artwork'))
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text($r('app.string.settings_fetch_artwork_desc'))
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)

              Blank()

              Toggle({ type: ToggleType.Switch, isOn: this.fetchArtwork })
                .selectedColor($r('app.color.accent_primary'))
                .onChange((isOn: boolean) => {
                  this.setFetchArtwork(isOn);
                })
            }
            .width('100%')
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .padding(14)
          */

          // ---------- 游戏帧率显示 ----------
          Column() {
            Row() {
              Column() {
                Text($r('app.string.settings_show_fps'))
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text($r('app.string.settings_show_fps_desc'))
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)

              Blank()

              Toggle({ type: ToggleType.Switch, isOn: this.showFps })
                .selectedColor($r('app.color.accent_primary'))
                .onChange((isOn: boolean) => {
                  this.setShowFps(isOn);
                })
            }
            .width('100%')
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .padding(14)

          // ---------- 按键震动反馈 ----------
          Column({ space: 10 }) {
            Row() {
              Column() {
                Text($r('app.string.settings_vibration'))
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text($r('app.string.settings_vibration_desc'))
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)

              Blank()

              Toggle({ type: ToggleType.Switch, isOn: this.vibrationEnabled })
                .selectedColor($r('app.color.accent_primary'))
                .onChange((isOn: boolean) => {
                  this.setVibrationEnabled(isOn);
                })
            }
            .width('100%')

            Row({ space: 8 }) {
              ForEach(VIBRATION_OPTIONS, (opt: VibrationOption) => {
                Text(opt.label)
                  .fontSize(13)
                  .fontColor(this.vibrationLevel === opt.value ? Color.White : $r('app.color.text_secondary'))
                  .padding({ left: 18, right: 18, top: 7, bottom: 7 })
                  .borderRadius(14)
                  .backgroundColor(this.vibrationLevel === opt.value
                    ? $r('app.color.accent_primary')
                    : $r('app.color.divider_color'))
                  .onClick(() => {
                    this.setVibrationLevel(opt.value);
                  })
              }, (opt: VibrationOption) => opt.value)
            }
            .width('100%')
            .visibility(this.vibrationEnabled ? Visibility.Visible : Visibility.None)
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .padding(14)

          // 【导出日志功能已屏蔽】设置页不再展示导出日志入口
          /*
          // ---------- 导出日志 ----------
          Column() {
            Row() {
              Column() {
                Text('导出日志')
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                Text('记录购买与恢复过程，用于核对付款情况')
                  .fontSize(11)
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)

              Blank()

              Text('分享')
                .fontSize(13)
                .fontColor($r('app.color.accent_primary'))
            }
            .width('100%')
            .onClick(() => {
              this.shareLog();
            })
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .padding(14)
          */
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 24 })
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .width('100%')
      .height('100%')
    }
    .title($r('app.string.settings_title'))
    .backgroundColor($r('app.color.page_background'))
  }
}
