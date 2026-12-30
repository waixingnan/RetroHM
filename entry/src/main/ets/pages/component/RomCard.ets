/*
 * pages/component/RomCard.ets —— ROM 网格卡片组件（海报墙展示模式）
 * 职责：卡片式大海报（封面 3:4 区域，无缓存回退首字母色块）+ 文件名/格式/大小 +
 * 右上角悬浮收藏星标；点击卡片进详情（onOpenRom），点击星标切换收藏（onToggleFavorite）；
 * 长按卡片弹菜单：「自定义封面」（相册选图转 PNG 覆盖缓存）、「重新获取封面」
 * （网络异常导致未显示时的手动重试）、「多选删除」（宿主支持时进入批量删除模式）
 * 与「删除」（onDeleteRom）；多选模式下卡片右上角显示勾选标记、点击切换选中；
 * 首次挂载时确保封面可用（命中缓存直接显示，否则入队联网下载，完成后刷新）。
 */

import { RomEntry } from '../../common/RomLibraryUtil';
import { extensionOf, formatSize } from '../../common/GameUtil';
import { isFavorite } from '../../common/FavoriteUtil';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import {
  ensureThumbnail,
  extractFrameCover,
  hasThumbnail,

  isBlankThumbnail,

  refreshThumbnail,
  saveCustomThumbnail,
  thumbnailUriOf,
  ThumbFetchResult,
} from '../../common/ThumbnailUtil';
import { BusinessError } from '@kit.BasicServicesKit';
import { GamepadPlaceholder } from './GamepadPlaceholder';
import { vibrator } from '@kit.SensorServiceKit';

/** 按压反馈时长 */
const PRESSED_DURATION = 100;

@ComponentV2
export struct RomCard {
  /** 列表项对应的 ROM 条目 */
  @Param rom: RomEntry = { name: '', displayName: '', path: '', size: 0, coreId: '' };
  /** 收藏的 ROM 文件名列表（星标状态来源） */
  @Param favoriteNames: string[] = [];
  /** 点击卡片：打开详情页 */
  @Event onOpenRom: (rom: RomEntry) => void = (rom: RomEntry) => {
  };
  /** 点击星标：切换收藏 */
  @Event onToggleFavorite: (rom: RomEntry) => void = (rom: RomEntry) => {
  };
  /** 长按菜单「删除」：交由宿主二次确认并删除 */
  @Event onDeleteRom: (rom: RomEntry) => void = (rom: RomEntry) => {
  };
  /** 多选删除模式中（卡片点击变为切换选中，右上角显示勾选标记） */
  @Param selectMode: boolean = false;
  /** 多选模式下本卡片是否已选中 */
  @Param selected: boolean = false;
  /** 是否显示「会员解锁」标记（非会员的 GBA 游戏卡片） */
  @Param showMemberTag: boolean = false;
  /** 长按菜单是否展示「多选删除」入口（宿主支持批量删除时为 true） */
  @Param multiSelectEnabled: boolean = false;
  /** 长按菜单「多选删除」：进入多选模式并选中当前卡片 */
  @Event onStartMultiSelect: (rom: RomEntry) => void = (rom: RomEntry) => {
  };
  /** 封面缓存路径（空串表示无封面，展示首字母色块） */
  @Local thumbPath: string = '';
  /** 封面为纯黑/纯白（无效）时回退手柄图标占位 */
  @Local useFallback: boolean = false;
  /** 是否按压中（驱动卡片按压缩放反馈） */
  @Local pressed: boolean = false;

  /** 设置封面路径并检测是否纯黑/纯白（无效封面）→ 无效时回退手柄图标占位 */
  private applyThumb(path: string): void {
    this.thumbPath = path;
    this.useFallback = false;
    if (path !== '') {
      isBlankThumbnail(path).then((blank: boolean) => {
        // 仅当当前仍显示该路径时应用结果（避免异步回调时封面已切换）
        if (this.thumbPath === path) {
          this.useFallback = blank;
        }
      });
    }
  }
  aboutToAppear(): void {
    const filesDir = getContext(this).filesDir;
    if (hasThumbnail(filesDir, this.rom.name)) {
      this.applyThumb(thumbnailUriOf(filesDir, this.rom.name));
      return;
    }
    ensureThumbnail(filesDir, this.rom).then((ok: boolean) => {
      if (ok) {
        this.applyThumb(thumbnailUriOf(filesDir, this.rom.name));
        return;
      }
      // 网络封面不可用：回退用游戏实际画面生成封面
      extractFrameCover(filesDir, this.rom, false).then((frameOk: boolean) => {
        if (frameOk) {
          this.applyThumb(thumbnailUriOf(filesDir, this.rom.name));
        }
      });
    });
  }

  /** 长按菜单「用游戏画面生成封面」：离线跑核心截取游戏画面为封面 */
  private async generateFrameCover(): Promise<void> {
    const filesDir = getContext(this).filesDir;
    this.getUIContext().getPromptAction().showToast({ message: $r('app.string.romcard_generating_cover') });
    const ok = await extractFrameCover(filesDir, this.rom, true);
    if (ok) {
      this.applyThumb(thumbnailUriOf(filesDir, this.rom.name));
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.romcard_cover_generated') });
    } else {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.romcard_cover_generate_failed'), duration: 3500 });
    }
  }

  /** 长按菜单「自定义封面」：相册选图 → 缩放转 PNG 覆盖封面缓存 → 刷新卡片 */
  private async pickCustomCover(): Promise<void> {
    try {
      const picker = new photoAccessHelper.PhotoViewPicker();
      const result = await picker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 1,
      });
      const uri = result.photoUris[0] ?? '';
      if (uri === '') {
        return;
      }
      const filesDir = getContext(this).filesDir;
      if (await saveCustomThumbnail(filesDir, this.rom.name, uri)) {
        this.applyThumb(thumbnailUriOf(filesDir, this.rom.name));
        this.getUIContext().getPromptAction().showToast({ message: $r('app.string.romcard_cover_updated') });
      }
    } catch (error) {
      const err = error as BusinessError;
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.romcard_cover_save_failed', err.message) });
    }
  }

  /** 长按菜单「重新获取封面」：清 miss 标记并删除旧缓存，强制重新下载（按失败原因精准提示） */
  private async refetchThumb(): Promise<void> {
    const filesDir = getContext(this).filesDir;
    this.getUIContext().getPromptAction().showToast({ message: $r('app.string.romcard_fetching_cover') });
    const result = await refreshThumbnail(filesDir, this.rom);
    if (result === ThumbFetchResult.SUCCESS) {
      this.applyThumb(thumbnailUriOf(filesDir, this.rom.name));
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.romcard_cover_updated') });
    } else if (result === ThumbFetchResult.NETWORK_ERROR) {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.romcard_network_error'), duration: 3500 });
    } else if (result === ThumbFetchResult.SWITCH_OFF) {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.romcard_switch_off'), duration: 3500 });
    } else {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.romcard_no_cover'), duration: 3500 });
    }
  }

  /** 长按卡片弹出的操作菜单 */
  @Builder
  private cardMenu() {
    Menu() {
      MenuItem({ content: $r('app.string.romcard_custom_cover') })
        .onClick(() => {
          this.pickCustomCover();
        })
      MenuItem({ content: $r('app.string.romcard_refetch_cover') })
        .onClick(() => {
          this.refetchThumb();
        })
      MenuItem({ content: $r('app.string.romcard_frame_cover') })
        .onClick(() => {
          this.generateFrameCover();
        })
      if (this.multiSelectEnabled) {
        MenuItem({ content: $r('app.string.romcard_multi_delete') })
          .onClick(() => {
            this.onStartMultiSelect(this.rom);
          })
      }
      MenuItem({ content: $r('app.string.romcard_delete') })
        .onClick(() => {
          this.onDeleteRom(this.rom);
        })
    }
    .onAppear(() => {
      this.hapticFeedback(); // 长按弹出菜单时短震一次
    })
  }

  /** 长按菜单弹出时的震动反馈（短促一次，设备不支持时静默忽略） */
  private hapticFeedback(): void {
    try {
      vibrator.startVibration({ type: 'time', duration: 20 },
        { id: 0, usage: 'physicalFeedback' }).catch(() => {
        // 部分机型不支持 time 类型：回落预设短震
        vibrator.startVibration({
          type: 'preset',
          effectId: vibrator.HapticFeedback.EFFECT_SOFT,
          count: 1,
        }, { id: 0, usage: 'physicalFeedback' }).catch(() => {
          // 无震动能力时忽略
        });
      });
    } catch (error) {
      // 忽略
    }
  }

  build() {
    Column() {
      // 海报区：封面 3:4（无缓存回退首字母色块），右上角悬浮收藏星标
      Stack({ alignContent: Alignment.TopEnd }) {
        if (this.thumbPath !== '' && !this.useFallback) {
          Image(this.thumbPath)
            .draggable(false)
            .width('100%')
            .aspectRatio(0.75)
            .objectFit(ImageFit.Cover)
            .borderRadius(12)
        } else if (this.useFallback) {
          // 纯黑/纯白无效封面：米粒风格手柄占位（与卡片封面同尺寸 3:4 区域）
          Column() {
            GamepadPlaceholder({ boxSize: 64 })
          }
          .width('100%')
          .aspectRatio(0.75)
          .borderRadius(12)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .backgroundColor($r('app.color.gamepad_placeholder_bg'))
        } else {
          Column() {
            Text(this.rom.displayName.substring(0, 1).toUpperCase())
              .fontSize(36)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
          }
          .width('100%')
          .aspectRatio(0.75)
          .borderRadius(12)
          .justifyContent(FlexAlign.Center)
          // 占位背景：品牌蓝上下渐变（深 → 浅）
          .linearGradient({
            angle: 180,
            colors: [[$r('app.color.accent_gradient_start'), 0], [$r('app.color.accent_gradient_end'), 1]],
          })
        }
        // 右上角标记：多选模式显示勾选标记（选中实心高亮），普通模式显示收藏星标
        if (this.selectMode) {
          Text(this.selected ? '✓' : '')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center)
            .borderRadius(11)
            .backgroundColor(this.selected ? $r('app.color.accent_primary') : '#59000000')
            .margin(6)
        } else {
          // 收藏星标：半透明黑底胶囊，已收藏金色、未收藏白色
          Text(isFavorite(this.favoriteNames, this.rom.name) ? '★' : '☆')
            .fontSize(14)
            .fontColor(isFavorite(this.favoriteNames, this.rom.name) ? '#FFC53D' : Color.White)
            .padding({ left: 7, right: 7, top: 3, bottom: 3 })
            .backgroundColor('#59000000')
            .borderRadius(12)
            .margin(6)
            .onClick(() => {
              this.onToggleFavorite(this.rom);
            })
        }
      }
      .width('100%')
      .padding(2)

      // 文件名 + 格式/大小
      Column({ space: 3 }) {
        Text(this.rom.displayName)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Row({ space: 4 }) {
          Text(`${extensionOf(this.rom.name).toUpperCase()} · ${formatSize(this.rom.size)}`)
            .fontSize(10)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.showMemberTag) {
            // 与详情页存档槽同款的「会员解锁」标签
            Text($r('app.string.detail_slot_member_tag'))
              .fontSize(9)
              .fontColor('#A66A00')
              .padding({ left: 5, right: 5, top: 1, bottom: 1 })
              .borderRadius(4)
              .backgroundColor('#33FFC53D')
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 2, right: 2, top: 7 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    // 多选模式下选中卡片高亮描边（恒定 2px 透明边框避免选中时布局跳动）
    .border({
      width: 2,
      color: this.selectMode && this.selected ? $r('app.color.accent_primary') : Color.Transparent,
      radius: 12,
    })
    .scale({ x: this.pressed ? 0.97 : 1, y: this.pressed ? 0.97 : 1 })
    .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.pressed = true;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick(() => {
      this.onOpenRom(this.rom);
    })
    .bindContextMenu(this.cardMenu(), ResponseType.LongPress)
  }
}
