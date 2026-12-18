/*
 * pages/tab/FavoritesTab.ets —— 底部导航「收藏」页签
 * 职责：展示已收藏的 ROM 列表（按收藏名单过滤游戏库），
 * 支持长按菜单（自定义封面/删除）、星标取消收藏、点击进详情；空态展示收藏引导；
 * 沉浸布局：内容直达屏幕顶端，topInset 避让宿主悬浮标题栏，bottomInset 避让底部悬浮页签栏。
 */

import { RomEntry } from '../../common/RomLibraryUtil';
import { isFavorite } from '../../common/FavoriteUtil';
import { RomRow } from '../component/RomRow';

@ComponentV2
export struct FavoritesTab {
  /** ROM 列表（宿主页持有并刷新） */
  @Param romList: RomEntry[] = [];
  /** 收藏的 ROM 文件名列表 */
  @Param favoriteNames: string[] = [];
  /** 列表滚动控制器（宿主创建并绑定给标题栏滚动联动） */
  @Param scroller: Scroller = new Scroller();
  /** 顶部避让高度（状态栏 + Hds 标题栏，vp） */
  @Param topInset: number = 0;
  /** 底部避让高度（悬浮页签栏 + 手势条，vp）：列表末尾不被悬浮页签栏遮挡 */
  @Param bottomInset: number = 0;
  /** 点击 ROM：打开详情页 */
  @Event onOpenRom: (rom: RomEntry) => void = (rom: RomEntry) => {
  };
  /** 点击星标：切换收藏 */
  @Event onToggleFavorite: (rom: RomEntry) => void = (rom: RomEntry) => {
  };
  /** 长按菜单「删除」：二次确认并删除 */
  @Event onDeleteRom: (rom: RomEntry) => void = (rom: RomEntry) => {
  };

  /** 收藏的 ROM 列表（按收藏名单过滤游戏库；coreId 为空的历史残留条目不可进入详情）。
   *  用 @Computed 缓存：仅在 romList / favoriteNames 变化时重算，避免每次重建都过滤全量列表。 */
  @Computed
  get favoriteList(): RomEntry[] {
    return this.romList.filter((rom: RomEntry): boolean =>
      rom.coreId !== '' && isFavorite(this.favoriteNames, rom.name));
  }

  build() {
    Column() {
      if (this.favoriteList.length === 0) {
        Column({ space: 12 }) {
          // 底部导航同款收藏星标图标（sys.symbol.star，选中态蓝色）
          SymbolGlyph($r('sys.symbol.star'))
            .fontSize(48)
            .renderingStrategy(SymbolRenderingStrategy.SINGLE)
            .fontColor([$r('app.color.accent_primary')])
          Text($r('app.string.favtab_empty'))
            .fontSize(16)
            .fontColor($r('app.color.text_secondary'))
          Text($r('app.string.favtab_empty_hint'))
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
            .textAlign(TextAlign.Center)
            .padding({ left: 32, right: 32 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 8, scroller: this.scroller }) {
          ForEach(this.favoriteList, (rom: RomEntry) => {
            ListItem() {
              RomRow({
                rom: rom,
                favoriteNames: this.favoriteNames,
                onOpenRom: (item: RomEntry) => {
                  this.onOpenRom(item);
                },
                onToggleFavorite: (item: RomEntry) => {
                  this.onToggleFavorite(item);
                },
                onDeleteRom: (item: RomEntry) => {
                  this.onDeleteRom(item);
                },
              })
            }
          }, (rom: RomEntry) => `${rom.path}|${rom.displayName}`)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: this.topInset + 8, bottom: this.bottomInset + 4 })
      }
    }
    .width('100%')
    .height('100%')
    // 沉浸状态栏：延伸绘制进状态栏区域（铺页面底色），与主页其他页签一致
    .backgroundColor($r('app.color.page_background'))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
  }
}
