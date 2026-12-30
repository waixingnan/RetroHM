/*
 * pages/tab/GameTab.ets —— 底部导航「游戏」页签（ROM 库）
 * 职责：
 *   1. 分类页签：一种游戏格式一个页面（GB/GBC、FC/NES、SFC/SNES、MD、PSP），支持左右滑动；
 *   2. ROM 展示：列表 / 网格（卡片式大海报）两种方式（宿主标题栏菜单切换并持久化，
 *      app_settings.json 的 gameDisplayMode 由宿主页持有）；网格列数随窗口宽度自适应
 *      （手机 2 列，平板/PC 横屏时设备越大列数越多）；列表项左滑删除，星标收藏，点击进详情；
 *   3. 多选删除：长按进入，顶栏变为批量操作栏；
 *   4. 沉浸布局：宿主 HdsNavigation 标题栏浮于内容之上（内容从屏幕顶端起），
 *      topInset 避让标题栏区域，bottomInset 避让底部悬浮页签栏。
 */

import { RomEntry, RomCategory, ROM_CATEGORIES } from '../../common/RomLibraryUtil';
import { extensionOf } from '../../common/GameUtil';
import { RomRow } from '../component/RomRow';
import { RomCard } from '../component/RomCard';
import { MEMBERSHIP_DISABLED, isDevUnlocked } from '../../common/MemberUtil';
import { window } from '@kit.ArkUI';

/** 按压反馈时长 */
const PRESSED_DURATION = 100;

@ComponentV2
export struct GameTab {
  /** ROM 列表（宿主页持有并刷新） */
  @Param romList: RomEntry[] = [];
  /** 收藏的 ROM 文件名列表（星标状态来源） */
  @Param favoriteNames: string[] = [];
  /** 是否已是终身会员（宿主页持有并随购买/恢复刷新；非会员 GBA 游戏打「会员解锁」标记） */
  @Param isMember: boolean = false;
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
  /** 游戏页展示方式：'list' 列表 | 'grid' 网格（卡片式大海报）；宿主页持有并持久化 */
  @Param displayMode: string = 'list';
  /** 顶部避让高度（状态栏 + Hds 标题栏，vp）：分类页签/多选栏避开悬浮标题栏 */
  @Param topInset: number = 0;
  /** 底部避让高度（悬浮页签栏 + 手势条，vp）：列表末尾不被悬浮页签栏遮挡 */
  @Param bottomInset: number = 0;
  /** 各分类滚动控制器（宿主创建并绑定给标题栏滚动联动，本页签 Grid/List 使用） */
  @Param scrollers: Scroller[] = [];
  /** 多选删除模式中（顶栏变为批量操作栏，卡片/行点击切换选中） */
  @Local multiSelect: boolean = false;
  /** 多选模式下已选中的 ROM 文件名列表 */
  @Local selectedNames: string[] = [];
  /** 当前分类页签索引（全选/取消全选作用域） */
  @Local currentCategoryIndex: number = 0;
  /** 各分类页签的 ROM 列表缓存：romList 变化时重建，避免渲染期反复 filter 全量列表 */
  @Local categoryRoms: RomEntry[][] = [];
  /** 宿主未提供滚动控制器时的兜底实例（避免 build 内新建 Scroller 导致滚动位置丢失） */
  private fallbackScroller: Scroller = new Scroller();
  /** 网格列数：随窗口宽度自适应（设备越大/越宽列数越多，适配平板/PC 横屏） */
  @Local gridColumns: number = 2;
  /** 按压中的元素 key（驱动多选栏按钮按压反馈） */
  @Local pressedKey: string = '';
  /** 是否处于开发者临时解锁期（关于页连点解锁，进入页面时读取一次） */
  @Local devUnlocked: boolean = false;
  /** 主窗口引用（aboutToDisappear 时解绑尺寸监听） */
  private mainWindow?: window.Window;

  /** 按压反馈：Down 记录按下行，Up/Cancel 释放 */
  private pressFeedback(event: TouchEvent, key: string): void {
    if (event.type === TouchType.Down) {
      this.pressedKey = key;
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.pressedKey = '';
    }
  }

  aboutToAppear(): void {
    this.devUnlocked = isDevUnlocked(getContext(this).filesDir);
    this.setupGridColumns();
    this.rebuildCategoryRoms();
  }

  /** GBA 运行是否被会员限制（与 MemberUtil.isMemberFeatureLocked 判断一致） */
  private gbaLocked(): boolean {
    return !MEMBERSHIP_DISABLED && !this.isMember && !this.devUnlocked;
  }

  /** 该 ROM 是否显示「会员解锁」标记：非会员且为 GBA 游戏 */
  private showMemberTagOf(rom: RomEntry): boolean {
    return this.gbaLocked() && extensionOf(rom.name) === 'gba';
  }

  /** romList 变化（导入/删除/刷新）时重建各分类缓存 */
  @Monitor('romList')
  onRomListChanged(): void {
    this.rebuildCategoryRoms();
  }

  /** 按扩展名把 ROM 列表切分为各分类页签的子列表（一次性 O(n*m)，渲染时直接取缓存） */
  private rebuildCategoryRoms(): void {
    const out: RomEntry[][] = [];
    for (const cat of ROM_CATEGORIES) {
      out.push(this.romList.filter((rom: RomEntry): boolean =>
        cat.extensions.indexOf(extensionOf(rom.name)) >= 0));
    }
    this.categoryRoms = out;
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

  /** 取某一分类页签下的 ROM 列表：直接读缓存（romList 变化时由 rebuildCategoryRoms 重建） */
  private romsOfCategory(index: number): RomEntry[] {
    const cached = this.categoryRoms[index];
    return cached !== undefined ? cached : [];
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
    const roms = this.romsOfCategory(this.currentCategoryIndex);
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
    const roms = this.romsOfCategory(this.currentCategoryIndex);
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
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.gametab_select_first') });
      return;
    }
    const roms: RomEntry[] = this.romList.filter((rom: RomEntry): boolean =>
      this.selectedNames.indexOf(rom.name) >= 0);
    this.getUIContext().showAlertDialog({
      title: $r('app.string.gametab_delete_game_title'),
      message: $r('app.string.gametab_delete_selected_message', roms.length),
      primaryButton: {
        value: $r('app.string.gametab_cancel'),
        action: () => {
        },
      },
      secondaryButton: {
        value: $r('app.string.gametab_delete'),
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
  private romListPage(index: number) {
    if (this.romsOfCategory(index).length === 0) {
      // 空列表引导：提示导入
      Column({ space: 12 }) {
        // 底部导航同款游戏手柄图标（sys.symbol.gamecontroller，选中态蓝色）
        SymbolGlyph($r('sys.symbol.gamecontroller'))
          .fontSize(48)
          .renderingStrategy(SymbolRenderingStrategy.SINGLE)
          .fontColor([$r('app.color.accent_primary')])
        Text($r('app.string.gametab_empty_category'))
          .fontSize(16)
          .fontColor($r('app.color.text_secondary'))
        Text($r('app.string.gametab_empty_hint'))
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
      Grid((this.scrollers[index] ?? this.fallbackScroller)) {
        ForEach(this.romsOfCategory(index), (rom: RomEntry) => {
          GridItem() {
            RomCard({
              rom: rom,
              favoriteNames: this.favoriteNames,
              showMemberTag: this.showMemberTagOf(rom),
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
        }, (rom: RomEntry) => `${rom.path}|${rom.displayName}`)
      }
      .columnsTemplate(this.columnsTemplateOf(this.gridColumns))
      .columnsGap(12)
      .rowsGap(12)
      .width('100%')
      .height('100%')
      .padding({ left: 16, right: 16, top: 4, bottom: this.bottomInset + 4 })
    } else {
      List({ space: 8, scroller: (this.scrollers[index] ?? this.fallbackScroller) }) {
        ForEach(this.romsOfCategory(index), (rom: RomEntry) => {
          ListItem() {
            RomRow({
              rom: rom,
              favoriteNames: this.favoriteNames,
              showMemberTag: this.showMemberTagOf(rom),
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
        }, (rom: RomEntry) => `${rom.path}|${rom.displayName}`)
      }
      .width('100%')
      .height('100%')
      .padding({ left: 16, right: 16, top: 4, bottom: 0 })
    }
  }

  build() {
    Column() {
      // 多选模式批量操作栏（普通模式无顶栏——标题在宿主 Hds 标题栏，内容直达屏幕顶端，
      // 由 topInset 避让悬浮标题栏区域，滚动内容穿过标题栏形成渐变模糊）
      if (this.multiSelect) {
        Row({ space: 14 }) {
          Text($r('app.string.gametab_cancel'))
            .fontSize(15)
            .fontColor($r('app.color.text_secondary'))
            .borderRadius(8)
            .backgroundColor(this.pressedKey === 'cancel' ? $r('app.color.item_pressed_background') : Color.Transparent)
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'cancel');
            })
            .onClick(() => {
              this.exitMultiSelect();
            })
          Text($r('app.string.gametab_selected_count', this.selectedNames.length))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
          Blank()
          Text(this.currentTabAllSelected() ? $r('app.string.gametab_deselect_all') : $r('app.string.gametab_select_all'))
            .fontSize(15)
            .fontColor($r('app.color.text_secondary'))
            .borderRadius(8)
            .backgroundColor(this.pressedKey === 'selectAll' ? $r('app.color.item_pressed_background') : Color.Transparent)
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'selectAll');
            })
            .onClick(() => {
              this.toggleSelectAll();
            })
          Text($r('app.string.gametab_delete_count', this.selectedNames.length))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.selectedNames.length > 0 ? Color.Red : $r('app.color.text_secondary'))
            .padding({ left: 12, right: 12, top: 7, bottom: 7 })
            .borderRadius(16)
            .backgroundColor($r('app.color.card_background'))
            .border({ width: 1, color: $r('app.color.divider_color') })
            .scale({ x: this.pressedKey === 'delete' ? 0.95 : 1, y: this.pressedKey === 'delete' ? 0.95 : 1 })
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'delete');
            })
            .onClick(() => {
              this.confirmDeleteSelected();
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: this.topInset + 12, bottom: 12 })
      }

      // 分类页签：一种游戏格式一个页面，支持左右滑动
      Tabs({ barPosition: BarPosition.Start }) {
        ForEach(ROM_CATEGORIES, (cat: RomCategory, index: number) => {
          TabContent() {
            this.romListPage(index)
          }
          .tabBar(SubTabBarStyle.of(cat.label))
        }, (cat: RomCategory) => cat.label)
      }
      .layoutWeight(1)
      .width('100%')
      // 沉浸布局：普通模式分类页签整体下移避开悬浮标题栏（多选模式由批量操作栏占位避让）
      .padding({ top: this.multiSelect ? 0 : this.topInset })
      // Scrollable：页签按标题内容自适应宽度，避免 Fixed 平分挤压导致标题截断
      .barMode(BarMode.Scrollable)
      .scrollable(true) // 允许左右滑动切换分类页
      .onChange((index: number) => {
        this.currentCategoryIndex = index;
      })
    }
    .width('100%')
    .height('100%')
    // 沉浸状态栏：非全屏布局下窗口内容区自带状态栏避让，
    // 组件需 expandSafeArea 延伸绘制进状态栏区域（铺页面底色）才能形成一体沉浸
    .backgroundColor($r('app.color.page_background'))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
  }
}
