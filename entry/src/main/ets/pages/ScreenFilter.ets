/*
 * pages/ScreenFilter.ets —— 画面滤镜设置页（Navigation 子页，路由表 name=ScreenFilter）
 * 职责：
 *   1. 滤镜选择：关闭 / 扫描线 / CRT / 点阵 四选项卡（示意图 + 名称 + 描述 + 选中标记），
 *      选中即持久化到应用设置；下次进入游戏页时生效；
 *   2. 滤镜强度：0.1-1.0 滑杆（仅对已选滤镜生效），滑动结束时持久化。
 */

import { loadAppSettings, saveAppSettings } from '../common/AppSettingsUtil';

/** FilterOption —— 滤镜选项条目 */
interface FilterOption {
  name: string;        // 持久化名称：'off' | 'scanline' | 'crt' | 'dotmatrix'
  label: string;       // 展示名称
  description: string; // 效果描述
}

/** 滤镜选项清单（顺序即展示顺序） */
const FILTER_OPTIONS: FilterOption[] = [
  { name: 'off', label: '关闭', description: '不应用任何滤镜，原始像素直通显示' },
  { name: 'scanline', label: '扫描线', description: '模拟 CRT 电视的水平扫描线明暗条纹' },
  { name: 'crt', label: 'CRT', description: '扫描线叠加 RGB 荫罩条纹，还原老式彩电质感' },
  { name: 'dotmatrix', label: '点阵', description: '模拟液晶点阵屏幕的横竖像素网格' },
];

/** 滤镜示意图横线数量（扫描线/CRT 用） */
const SWATCH_LINES: number[] = [0, 1, 2, 3, 4, 5, 6, 7, 8];
/** 滤镜示意图 RGB 荫罩条纹列数（CRT 用） */
const SWATCH_COLS: number[] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
/** CRT 荫罩三色循环 */
const GRILLE_COLORS: string[] = ['#FF4444', '#44FF44', '#4444FF'];

/** 路由表 buildMethod（router_map.json → ScreenFilterBuilder） */
@Builder
export function ScreenFilterBuilder() {
  ScreenFilter()
}

@ComponentV2
struct ScreenFilter {
  /** 当前选中滤镜名称（独立 @Local 基本类型：V2 下对象属性赋值不触发刷新） */
  @Local screenFilter: string = 'off';
  /** 滤镜强度（滑动中跟随，结束时写回持久化） */
  @Local intensityValue: number = 0.5;
  /** 应用沙箱 files 目录（持久化用） */
  private filesDir: string = '';

  aboutToAppear(): void {
    this.filesDir = getContext(this).filesDir;
    // 读取持久化设置填充本页状态（对象仅作数据载体，UI 状态用独立基本类型持有）
    const appSettings = loadAppSettings(this.filesDir);
    this.screenFilter = appSettings.screenFilter;
    this.intensityValue = appSettings.filterIntensity;
  }

  /** 选中滤镜并持久化 */
  private selectFilter(name: string): void {
    this.screenFilter = name;
    this.persistFilterSettings();
  }

  /** 强度滑杆结束时写回并持久化 */
  private persistIntensity(): void {
    this.persistFilterSettings();
  }

  /** 持久化滤镜设置（读取现值合并后保存，避免覆盖未在本页编辑的字段） */
  private persistFilterSettings(): void {
    const current = loadAppSettings(this.filesDir);
    current.screenFilter = this.screenFilter;
    current.filterIntensity = this.intensityValue;
    saveAppSettings(this.filesDir, current);
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: 12 }) {
          // ---------- 滤镜说明 ----------
          Text('选择游戏画面滤镜效果，进入游戏时生效。')
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')

          // ---------- 滤镜选项 ----------
          Column() {
            ForEach(FILTER_OPTIONS, (option: FilterOption) => {
              Column() {
                Row({ space: 12 }) {
                  FilterSwatch({ kind: option.name })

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

                  if (this.screenFilter === option.name) {
                    Text('✓')
                      .fontSize(17)
                      .fontWeight(FontWeight.Bold)
                      .fontColor($r('app.color.accent_primary'))
                  }
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 12, bottom: 12 })
                .onClick(() => {
                  this.selectFilter(option.name);
                })

                if (option.name !== 'dotmatrix') {
                  Divider()
                    .color($r('app.color.divider_color'))
                    .margin({ left: 14, right: 14 })
                }
              }
            }, (option: FilterOption) => option.name)
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))

          // ---------- 滤镜强度 ----------
          Column() {
            Row() {
              Text('滤镜强度')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
              Blank()
              Text(`${Math.round(this.intensityValue * 100)}%`)
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 14 })

            Slider({ value: this.intensityValue, min: 0.1, max: 1.0, step: 0.05 })
              .blockColor($r('app.color.accent_primary'))
              .selectedColor($r('app.color.accent_primary'))
              .trackColor($r('app.color.divider_color'))
              .width('100%')
              .padding({ left: 14, right: 14 })
              .onChange((value: number, mode: SliderChangeMode) => {
                if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                  this.intensityValue = value;
                  this.persistIntensity();
                } else {
                  this.intensityValue = value;
                }
              })

            Text('强度越大，扫描线/网格/荫罩效果越明显。')
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .padding({ left: 14, right: 14, bottom: 14 })
          }
          .width('100%')
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .alignItems(HorizontalAlign.Start)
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
    .title('画面滤镜')
    .backgroundColor($r('app.color.page_background'))
  }
}

/**
 * FilterSwatch —— 滤镜效果示意图（48×48 小色块）。
 * 2×2 四色象限为基底，按 kind 覆盖滤镜特征线：
 * scanline 水平暗线 / CRT 水平暗线 + RGB 荫罩竖条纹 / dotmatrix 横竖网格。
 */
@ComponentV2
struct FilterSwatch {
  /** 滤镜名称：'off' | 'scanline' | 'crt' | 'dotmatrix' */
  @Param kind: string = 'off';
  /** 色块边长（vp） */
  @Param swatchSize: number = 48;

  build() {
    Stack() {
      // 基底：2×2 四色象限
      Column() {
        Row() {
          Column().backgroundColor('#E8703A').layoutWeight(1).height('50%')
          Column().backgroundColor('#F5A623').layoutWeight(1).height('50%')
        }
        .width('100%')
        .height('50%')

        Row() {
          Column().backgroundColor('#4A90D9').layoutWeight(1).height('50%')
          Column().backgroundColor('#7ED321').layoutWeight(1).height('50%')
        }
        .width('100%')
        .height('50%')
      }
      .width('100%')
      .height('100%')

      // 覆盖层：扫描线（水平暗线）
      if (this.kind === 'scanline' || this.kind === 'crt') {
        Column({ space: 3 }) {
          ForEach(SWATCH_LINES, (lineIndex: number) => {
            Row()
              .width('100%')
              .height(1)
              .backgroundColor('#66000000')
          }, (lineIndex: number) => `line-${lineIndex}`)
        }
        .width('100%')
        .padding({ top: 2, bottom: 2 })
        .justifyContent(FlexAlign.SpaceBetween)
      }

      // 覆盖层：CRT RGB 荫罩竖条纹
      if (this.kind === 'crt') {
        Row({ space: 0 }) {
          ForEach(SWATCH_COLS, (colIndex: number) => {
            Column()
              .layoutWeight(1)
              .height('100%')
              .backgroundColor(GRILLE_COLORS[colIndex % 3])
              .opacity(0.30)
          }, (colIndex: number) => `col-${colIndex}`)
        }
        .width('100%')
        .height('100%')
      }

      // 覆盖层：点阵横竖网格线
      if (this.kind === 'dotmatrix') {
        Column() {
          ForEach(SWATCH_LINES, (lineIndex: number) => {
            Row()
              .width('100%')
              .height(1)
              .backgroundColor('#8C000000')
          }, (lineIndex: number) => `h-${lineIndex}`)
          Row()
            .width('100%')
            .height(1)
            .backgroundColor('#8C000000')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.SpaceBetween)
        .padding({ top: 0, bottom: 0 })

        Row() {
          ForEach(SWATCH_COLS, (colIndex: number) => {
            Column()
              .width(1)
              .height('100%')
              .backgroundColor('#8C000000')
          }, (colIndex: number) => `v-${colIndex}`)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.SpaceBetween)
        .padding({ left: 0, right: 0 })
      }
    }
    .width(this.swatchSize)
    .height(this.swatchSize)
    .borderRadius(8)
    .clip(true)
  }
}
