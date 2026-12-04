/*
 * pages/tab/FavoritesTab.ets —— 底部导航「收藏」页签
 * 职责：展示已收藏的 ROM 列表（按收藏名单过滤游戏库），
 * 支持长按菜单（自定义封面/删除）、星标取消收藏、点击进详情；空态展示收藏引导。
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
  /** 点击 ROM：打开详情页 */
  @Event onOpenRom: (rom: RomEntry) => void = (rom: RomEntry) => {
  };
  /** 点击星标：切换收藏 */
  @Event onToggleFavorite: (rom: RomEntry) => void = (rom: RomEntry) => {
  };
  /** 长按菜单「删除」：二次确认并删除 */
  @Event onDeleteRom: (rom: RomEntry) => void = (rom: RomEntry) => {
  };

  /** 取收藏的 ROM 列表（按收藏名单过滤游戏库） */
  private favoriteRoms(): RomEntry[] {
    return this.romList.filter((rom: RomEntry): boolean => isFavorite(this.favoriteNames, rom.name));
  }

  build() {
    Column() {
      Row() {
        Text('收藏')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })

      if (this.favoriteRoms().length === 0) {
        Column({ space: 12 }) {
          Text('⭐')
            .fontSize(48)
          Text('暂无收藏的游戏')
            .fontSize(16)
            .fontColor($r('app.color.text_secondary'))
          Text('在「游戏」页点击 ☆ 即可收藏喜欢的游戏')
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
            .textAlign(TextAlign.Center)
            .padding({ left: 32, right: 32 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 8 }) {
          ForEach(this.favoriteRoms(), (rom: RomEntry) => {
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
          }, (rom: RomEntry) => rom.path)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 4, bottom: 4 })
      }
    }
    .width('100%')
    .height('100%')
  }
}
