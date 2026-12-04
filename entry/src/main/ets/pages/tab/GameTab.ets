/*
 * pages/tab/GameTab.ets —— 底部导航「游戏」页签（ROM 库）
 * 职责：
 *   1. 顶部标题栏 + 「导入」入口（导入动作通过 onImport 回调交由宿主页执行）；
 *   2. 分类页签：一种游戏格式一个页面（GB/GBC、FC/NES、SFC/SNES、MD），支持左右滑动；
 *   3. ROM 展示：列表 / 网格（卡片式大海报）两种方式，标题栏一键切换并持久化
 *      （app_settings.json 的 gameDisplayMode）；网格列数随窗口宽度自适应
 *      （手机 2 列，平板/PC 横屏时设备越大列数越多）；列表项左滑删除，星标收藏，点击进详情。
 */

import { RomEntry, RomCategory, ROM_CATEGORIES } from '../../common/RomLibraryUtil';
import { RomRow } from '../component/RomRow';
import { RomCard } from '../component/RomCard';
import { loadAppSettings, saveAppSettings } from '../../common/AppSettingsUtil';
import { window } from '@kit.ArkUI';

@ComponentV2
export struct GameTab {
  /** ROM 列表（宿主页持有并刷新） */
  @Param romList: RomEntry[] = [];
  /** 收藏的 ROM 文件名列表（星标状态来源） */
  @Param favoriteNames: string[] = [];
  /** 导入中标志（防止重复打开选择器） */
  @Param importing: boolean = false;
  /** 点击「导入」：由宿主页打开文档选择器 */
  @Event onImport: () => void = () => {
  };
  /** 点击 ROM：打开详情页 */
  @Event onOpenRom: (rom: RomEntry) => void = (rom: RomEntry) => {
  };
  /** 点击星标：切换收藏 */
  @Event onToggleFavorite: (rom: RomEntry) => void = (rom: RomEntry) => {
  };
  /** 左滑删除：二次确认并删除 */
  @Event onDeleteRom: (rom: RomEntry) => void = (rom: RomEntry) => {
  };
  /** 多选删除：宿主批量删除（一次确认） */
  @Event onDeleteRoms: (roms: RomEntry[]) => void = (roms: RomEntry[]) => {
  };
  /** 游戏页展示方式：'list' 列表 | 'grid' 网格（卡片式大海报） */
  @Local displayMode: string = 'list';
  /** 多选删除模式中（顶栏变为批量操作栏，卡片/行点击切换选中） */
  @Local multiSelect: boolean = false;
  /** 多选模式下已选中的 ROM 文件名列表 */
  @Local selectedNames: string[] = [];
  /** 当前分类页签索引（全选/取消全选作用域） */
  @Local currentCategoryIndex: number = 0;
  /** 网格列数：随窗口宽度自适应（设备越大/越宽列数越多，适配平板/PC 横屏） */
  @Local gridColumns: number = 2;
  /** 主窗口引用（aboutToDisappear 时解绑尺寸监听） */
  private mainWindow?: window.Window;

  aboutToAppear(): void {
    this.displayMode = loadAppSettings(getContext(this).filesDir).gameDisplayMode;
    this.setupGridColumns();
  }

  aboutToDisappear(): void {
    if (this.mainWindow) {
      this.mainWindow.off('windowSizeChange');
      this.mainWindow = undefined;
    }
  }

  /** 初始化网格列数，并监听窗口尺寸变化（适配平板/PC 横屏及 PC 窗口缩放） */
  private setupGridColumns(): void {
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      this.mainWindow = win;
      this.updateGridColumns(win.getWindowProperties().windowRect.width);
      win.on('windowSizeChange', (size: window.Size) => {
        this.updateGridColumns(size.width);
      });
    }).catch(() => {
    });
  }

  /** 按窗口宽度（px→vp）确定网格列数：<600vp 2 列；[600,840) 3 列；[840,1200) 4 列；[1200,1600) 5 列；≥1600 6 列 */
  private updateGridColumns(widthPx: number): void {
    const widthVp = this.getUIContext().px2vp(widthPx);
    let columns = 2;
    if (widthVp >= 1600) {
      columns = 6;
    } else if (widthVp >= 1200) {
      columns = 5;
    } else if (widthVp >= 840) {
      columns = 4;
    } else if (widthVp >= 600) {
      columns = 3;
    }
    this.gridColumns = columns;
  }

  /** 按列数生成 Grid 的 columnsTemplate（如 3 列 → '1fr 1fr 1fr'） */
  private columnsTemplateOf(columns: number): string {
    const parts: string[] = [];
    for (let i = 0; i < columns; i++) {
      parts.push('1fr');
    }
    return parts.join(' ');
  }

  /** 切换列表/网格展示方式并持久化 */
  private toggleDisplayMode(): void {
    this.displayMode = this.displayMode === 'grid' ? 'list' : 'grid';
    const filesDir = getContext(this).filesDir;
    const settings = loadAppSettings(filesDir);
    settings.gameDisplayMode = this.displayMode;
    saveAppSettings(filesDir, settings);
  }

  /** 取某一分类（核心）下的 ROM 列表 */
  private romsOfCore(coreId: string): RomEntry[] {
    return this.romList.filter((rom: RomEntry): boolean => rom.coreId === coreId);
  }

  /** 长按菜单「多选删除」：进入多选模式并选中当前项 */
  private enterMultiSelect(rom: RomEntry): void {
    this.multiSelect = true;
    this.selectedNames = [rom.name];
  }

  /** 退出多选模式并清空选择 */
  private exitMultiSelect(): void {
    this.multiSelect = false;
    this.selectedNames = [];
  }

  /** 多选模式下切换某一项的选中状态 */
  private toggleSelect(rom: RomEntry): void {
    if (this.selectedNames.indexOf(rom.name) >= 0) {
      this.selectedNames = this.selectedNames.filter((name: string): boolean => name !== rom.name);
    } else {
      this.selectedNames = this.selectedNames.concat([rom.name]);
    }
  }

  /** 卡片/行点击：多选模式下切换选中，普通模式进详情 */
  private openOrToggle(rom: RomEntry): void {
    if (this.multiSelect) {
      this.toggleSelect(rom);
    } else {
      this.onOpenRom(rom);
    }
  }

  /** 当前分类页签是否已全部选中 */
  private currentTabAllSelected(): boolean {
    const coreId = ROM_CATEGORIES[this.currentCategoryIndex]?.coreId ?? '';
    const roms = this.romsOfCore(coreId);
    if (roms.length === 0) {
      return false;
    }
    for (const rom of roms) {
      if (this.selectedNames.indexOf(rom.name) < 0) {
        return false;
      }
    }
    return true;
  }

  /** 全选/取消全选当前分类页签的 ROM */
  private toggleSelectAll(): void {
    const coreId = ROM_CATEGORIES[this.currentCategoryIndex]?.coreId ?? '';
    const roms = this.romsOfCore(coreId);
    const currentNames: Set<string> = new Set<string>();
    for (const rom of roms) {
      currentNames.add(rom.name);
    }
    if (this.currentTabAllSelected()) {
      this.selectedNames = this.selectedNames.filter((name: string): boolean => !currentNames.has(name));
    } else {
      const merged: Set<string> = new Set<string>(this.selectedNames);
      currentNames.forEach((name: string) => {
        merged.add(name);
      });
      const out: string[] = [];
      merged.forEach((name: string) => {
        out.push(name);
      });
      this.selectedNames = out;
    }
  }

  /** 多选删除：二次确认后交由宿主批量删除，并退出多选模式 */
  private confirmDeleteSelected(): void {
    if (this.selectedNames.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '请先勾选要删除的游戏' });
      return;
    }
    const roms: RomEntry[] = this.romList.filter((rom: RomEntry): boolean =>
      this.selectedNames.indexOf(rom.name) >= 0);
    this.getUIContext().showAlertDialog({
      title: '删除游戏',
      message: `确定删除选中的 ${roms.length} 个游戏吗？\n游戏文件、存档与设置将一并删除，不可恢复。`,
      primaryButton: {
        value: '取消',
        action: () => {
        },
      },
      secondaryButton: {
        value: '删除',
        fontColor: Color.Red,
        action: () => {
          this.onDeleteRoms(roms);
          this.exitMultiSelect();
        },
      },
    });
  }

  /** 分类页内容：某一游戏格式分类下的 ROM 列表（或空态引导） */
  @Builder
  private romListPage(coreId: string) {
    if (this.romsOfCore(coreId).length === 0) {
      // 空列表引导：提示导入
      Column({ space: 12 }) {
        Text('🎮')
          .fontSize(48)
        Text('该分类下暂无游戏')
          .fontSize(16)
          .fontColor($r('app.color.text_secondary'))
        Text('点击右上角「+」图标，从手机存储中导入游戏')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .textAlign(TextAlign.Center)
          .padding({ left: 32, right: 32 })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.displayMode === 'grid') {
      // 网格模式：卡片式大海报（列数随窗口宽度自适应，设备越大列越多），点击进详情，星标收藏
      Grid() {
        ForEach(this.romsOfCore(coreId), (rom: RomEntry) => {
          GridItem() {
            RomCard({
              rom: rom,
              favoriteNames: this.favoriteNames,
              selectMode: this.multiSelect,
              selected: this.selectedNames.indexOf(rom.name) >= 0,
              multiSelectEnabled: true,
              onOpenRom: (item: RomEntry) => {
                this.openOrToggle(item);
              },
              onToggleFavorite: (item: RomEntry) => {
                this.onToggleFavorite(item);
              },
              onDeleteRom: (item: RomEntry) => {
                this.onDeleteRom(item);
              },
              onStartMultiSelect: (item: RomEntry) => {
                this.enterMultiSelect(item);
              },
            })
          }
        }, (rom: RomEntry) => rom.path)
      }
      .columnsTemplate(this.columnsTemplateOf(this.gridColumns))
      .columnsGap(12)
      .rowsGap(12)
      .width('100%')
      .height('100%')
      .padding({ left: 16, right: 16, top: 4, bottom: 4 })
    } else {
      List({ space: 8 }) {
        ForEach(this.romsOfCore(coreId), (rom: RomEntry) => {
          ListItem() {
            RomRow({
              rom: rom,
              favoriteNames: this.favoriteNames,
              selectMode: this.multiSelect,
              selected: this.selectedNames.indexOf(rom.name) >= 0,
              multiSelectEnabled: true,
              onOpenRom: (item: RomEntry) => {
                this.openOrToggle(item);
              },
              onToggleFavorite: (item: RomEntry) => {
                this.onToggleFavorite(item);
              },
              onDeleteRom: (item: RomEntry) => {
                this.onDeleteRom(item);
              },
              onStartMultiSelect: (item: RomEntry) => {
                this.enterMultiSelect(item);
              },
            })
          }
        }, (rom: RomEntry) => rom.path)
      }
      .width('100%')
      .height('100%')
      .padding({ left: 16, right: 16, top: 4, bottom: 4 })
    }
  }

  build() {
    Column() {
      // 顶部标题栏：多选模式时替换为批量操作栏
      if (this.multiSelect) {
        Row({ space: 14 }) {
          Text('取消')
            .fontSize(15)
            .fontColor($r('app.color.text_secondary'))
            .onClick(() => {
              this.exitMultiSelect();
            })
          Text(`已选 ${this.selectedNames.length} 项`)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
          Blank()
          Text(this.currentTabAllSelected() ? '取消全选' : '全选')
            .fontSize(15)
            .fontColor($r('app.color.text_secondary'))
            .onClick(() => {
              this.toggleSelectAll();
            })
          Text(`删除 ${this.selectedNames.length}`)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.selectedNames.length > 0 ? Color.Red : $r('app.color.text_secondary'))
            .padding({ left: 12, right: 12, top: 7, bottom: 7 })
            .borderRadius(16)
            .backgroundColor($r('app.color.card_background'))
            .border({ width: 1, color: $r('app.color.divider_color') })
            .onClick(() => {
              this.confirmDeleteSelected();
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
      } else {
        Row() {
          Text('游戏')
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
          Blank()
          // 列表/网格切换按钮：图标显示点击后将切换到的模式
          Stack() {
            if (this.displayMode === 'grid') {
              // 四条杠 = 列表模式图标
              Column({ space: 3 }) {
                Rect({ width: 16, height: 1 }).fill($r('app.color.text_secondary'))
                Rect({ width: 16, height: 1 }).fill($r('app.color.text_secondary'))
                Rect({ width: 16, height: 1 }).fill($r('app.color.text_secondary'))
                Rect({ width: 16, height: 1 }).fill($r('app.color.text_secondary'))
              }
            } else {
              Text('▦')
                .fontSize(20)
                .textAlign(TextAlign.Center)
                .fontColor($r('app.color.text_secondary'))
            }
          }
          .width(36)
          .height(36)
          .borderRadius(20)
          .backgroundColor($r('app.color.card_background'))
          .border({ width: 1, color: $r('app.color.divider_color') })
          .margin({ right: 10 })
          .onClick(() => {
            this.toggleDisplayMode();
          })
          // 「导入」按钮：+ 图标
          Text('+')
            .fontSize(20)
            .textAlign(TextAlign.Center)
            .fontColor($r('app.color.text_secondary'))
            .width(36)
            .height(36)
            .borderRadius(20)
            .backgroundColor($r('app.color.card_background'))
            .border({ width: 1, color: $r('app.color.divider_color') })
            .margin({ right: 10 })
            .onClick(() => {
              this.onImport();
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
      }

      // 分类页签：一种游戏格式一个页面，支持左右滑动
      Tabs({ barPosition: BarPosition.Start }) {
        ForEach(ROM_CATEGORIES, (cat: RomCategory) => {
          TabContent() {
            this.romListPage(cat.coreId)
          }
          .tabBar(SubTabBarStyle.of(cat.label))
        }, (cat: RomCategory) => cat.coreId)
      }
      .layoutWeight(1)
      .width('100%')
      .scrollable(true) // 允许左右滑动切换分类页
      .onChange((index: number) => {
        this.currentCategoryIndex = index;
      })
    }
    .width('100%')
    .height('100%')
  }
}
