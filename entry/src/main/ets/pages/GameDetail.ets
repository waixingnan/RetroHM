/*
 * pages/GameDetail.ets —— 游戏详情页（Navigation 子页，路由表 name=GameDetail）
 * 职责：
 *   1. 游戏信息：文件名、格式、分类、大小、修改时间、存储路径；
 *   2. 游戏存档：电池存档（SRAM）状态展示；即时存档槽（1-3）状态查看与删除（二次确认）；
 *   3. 当前游戏设置：虚拟手柄开关、自动存读档槽位（退出自动存/启动自动读，按 ROM 持久化）；
 *   4. 「开始游戏」携带参数跳转 Game 页启动模拟；
 *   5. 收藏/取消收藏（持久化 favorites.json，与主界面收藏页联动）。
 */

import { fileIo as fs } from '@kit.CoreFileKit';
import { router } from '@kit.ArkUI';
import { RomEntry, displayNameOf } from '../common/RomLibraryUtil';
import {
  GameSettingsData,
  PadOffsets,
  coreLabelOf,
  defaultPadOffsets,
  deleteRomWithSaves,
  extensionOf,
  formatSize,
  loadGameSettings,
  saveBaseName,
  saveGameSettings,
} from '../common/GameUtil';
import { isFavorite, loadFavoriteNames, saveFavoriteNames } from '../common/FavoriteUtil';
import { ensureThumbnail, hasThumbnail, thumbnailPathOf, thumbnailUriOf } from '../common/ThumbnailUtil';

/** GameDetailParam —— 详情页路由参数模型（Index 跳转时传入） */
export interface GameDetailParam {
  romPath: string;
  romName: string;
  displayName: string; // 显示名：ROM 内部标题，无则用文件名
  coreId: string;
}

/** SaveInfo —— 存档文件状态 */
interface SaveInfo {
  exists: boolean;
  size: number;  // 字节
  mtime: number; // 修改时间（秒）
}

/** StateSlot —— 即时存档槽条目 */
interface StateSlot {
  slot: number; // 槽位编号 0-2
  info: SaveInfo;
}

/** 补齐两位数字 */
function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

/** 秒级时间戳 → "YYYY-MM-DD HH:mm" */
function formatTime(seconds: number): string {
  const d = new Date(seconds * 1000);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} `
    + `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

/** 路由表 buildFunction（router_map.json → GameDetailBuilder） */
@Builder
export function GameDetailBuilder() {
  GameDetail()
}

@ComponentV2
struct GameDetail {
  /** Navigation 路由栈（onReady 时从 NavDestinationContext 获取） */
  private navPathStack: NavPathStack = new NavPathStack();

  /** ROM 路径与核心 */
  private romPath: string = '';
  private coreId: string = '';

  /** ROM 文件名（可重命名，驱动界面刷新） */
  @Local romName: string = '';

  /** 显示名：ROM 内部标题，无则用文件名（重命名后重算） */
  @Local displayName: string = '';

  /** 游戏信息 */
  @Local fileSize: number = 0;
  @Local fileMtime: number = 0;

  /** 存档状态 */
  @Local slots: StateSlot[] = [];

  /** 当前游戏设置（即改即存） */
  @Local showPad: boolean = true;
  @Local autoLoadSlot: number = 0;
  @Local orientationMode: string = 'auto';
  @Local swapPad: boolean = false;
  @Local useStick: boolean = true;
  @Local padScale: number = 1.0;
  @Local padOpacity: number = 1.0;
  /** 本游戏帧率显示（仅影响本游戏，不影响其它游戏与全局开关） */
  @Local showFps: boolean = true;

  /** 画面设置（仅保存时透传，不在详情页编辑） */
  private screenScale: number = 1.0;
  private screenRatio: string = 'fit';

  /** 按键元素位置偏移（横竖屏各一份，仅保存时透传，不在详情页编辑） */
  private offsetsPortrait: PadOffsets = defaultPadOffsets();
  private offsetsLandscape: PadOffsets = defaultPadOffsets();

  /** 重命名弹窗状态 */
  @Local showRenameSheet: boolean = false;
  @Local renameInput: string = '';

  /** 收藏的 ROM 文件名列表（与主界面收藏页共用 favorites.json） */
  @Local favoriteNames: string[] = [];

  /** 封面缓存路径（空串表示无封面，展示首字母色块） */
  @Local thumbPath: string = '';

  /** 加载封面：命中缓存立即显示；未命中入队联网下载，完成后刷新 */
  private refreshThumb(): void {
    const filesDir = getContext(this).filesDir;
    if (hasThumbnail(filesDir, this.romName)) {
      this.thumbPath = thumbnailUriOf(filesDir, this.romName);
      return;
    }
    const romEntry: RomEntry = {
      name: this.romName,
      displayName: this.displayName,
      path: this.romPath,
      size: this.fileSize,
      coreId: this.coreId,
    };
    ensureThumbnail(filesDir, romEntry).then((ok: boolean) => {
      if (ok) {
        this.thumbPath = thumbnailUriOf(filesDir, this.romName);
      }
    });
  }

  /** 即时存档槽路径（slot 0-2；与原生侧一致：去扩展名基名 + .slotN） */
  private statePath(slot: number): string {
    return `${getContext(this).filesDir}/states/${saveBaseName(this.romName)}.slot${slot}`;
  }

  /** 探测单个存档文件状态 */
  private statSave(path: string): SaveInfo {
    if (fs.accessSync(path)) {
      const stat = fs.statSync(path);
      return { exists: true, size: stat.size, mtime: stat.mtime };
    }
    return { exists: false, size: 0, mtime: 0 };
  }

  /** 刷新存档状态（进入页面与从游戏返回时调用） */
  private refreshSaves(): void {
    const list: StateSlot[] = [];
    for (let slot = 0; slot < 3; slot++) {
      list.push({ slot: slot, info: this.statSave(this.statePath(slot)) });
    }
    this.slots = list;
  }

  /** 持久化当前设置（含游戏页保存的按键布局，避免覆盖丢失） */
  private persistSettings(): void {
    const settings: GameSettingsData = {
      showPad: this.showPad,
      autoLoadSlot: this.autoLoadSlot,
      orientation: this.orientationMode,
      swapPad: this.swapPad,
      useStick: this.useStick,
      padScale: this.padScale,
      padOpacity: this.padOpacity,
      screenScale: this.screenScale,
      screenRatio: this.screenRatio,
      showFps: this.showFps,
      offsetsPortrait: this.offsetsPortrait,
      offsetsLandscape: this.offsetsLandscape,
    };
    saveGameSettings(getContext(this).filesDir, this.romName, settings);
  }

  /** 切换屏幕方向：默认横屏 → 竖屏 → 默认横屏 */
  private cycleOrientation(): void {
    if (this.orientationMode === 'portrait') {
      this.orientationMode = 'auto';
    } else {
      this.orientationMode = 'portrait';
    }
    this.persistSettings();
  }

  /** 屏幕方向显示文案 */
  private orientationLabel(): string {
    if (this.orientationMode === 'portrait') {
      return '竖屏';
    }
    if (this.orientationMode === 'landscape') {
      return '横屏';
    }
    return '默认横屏';
  }

  /** 执行重命名：ROM 文件与关联存档/设置文件一并改名，保持数据不丢 */
  private doRename(): void {
    let newName = this.renameInput.trim();
    if (newName === '') {
      this.getUIContext().getPromptAction().showToast({ message: '名称不能为空' });
      return;
    }
    // 未写扩展名时保持原扩展名
    if (extensionOf(newName) === '') {
      newName = `${newName}.${extensionOf(this.romName)}`;
    }
    if (newName === this.romName) {
      this.showRenameSheet = false;
      return;
    }
    const filesDir = getContext(this).filesDir;
    const newRomPath = `${filesDir}/roms/${newName}`;
    if (fs.accessSync(newRomPath)) {
      this.getUIContext().getPromptAction().showToast({ message: '已存在同名游戏' });
      return;
    }
    try {
      // 1. ROM 文件改名
      fs.renameSync(`${filesDir}/roms/${this.romName}`, newRomPath);
      // 2. 电池存档（SRAM）跟随改名（原生命名：去扩展名基名 + .srm）
      const oldSram = `${filesDir}/sram/${saveBaseName(this.romName)}.srm`;
      if (fs.accessSync(oldSram)) {
        fs.renameSync(oldSram, `${filesDir}/sram/${saveBaseName(newName)}.srm`);
      }
      // 3. 即时存档槽跟随改名（原生命名：去扩展名基名 + .slotN）
      for (let slot = 0; slot < 3; slot++) {
        const oldState = `${filesDir}/states/${saveBaseName(this.romName)}.slot${slot}`;
        if (fs.accessSync(oldState)) {
          fs.renameSync(oldState, `${filesDir}/states/${saveBaseName(newName)}.slot${slot}`);
        }
      }
      // 4. 每游戏设置跟随改名
      const oldJson = `${filesDir}/settings/${this.romName}.json`;
      if (fs.accessSync(oldJson)) {
        fs.renameSync(oldJson, `${filesDir}/settings/${newName}.json`);
      }
      // 5. 封面缓存跟随改名
      const oldThumb = thumbnailPathOf(filesDir, this.romName);
      if (fs.accessSync(oldThumb)) {
        fs.renameSync(oldThumb, thumbnailPathOf(filesDir, newName));
      }
      // 6. 收藏记录跟随改名
      if (this.isFav()) {
        this.favoriteNames = this.favoriteNames.map((name: string): string =>
          name === this.romName ? newName : name);
        saveFavoriteNames(filesDir, this.favoriteNames);
      }
      // 7. 更新页面状态并刷新
      this.romName = newName;
      this.romPath = newRomPath;
      this.showRenameSheet = false;
      if (fs.accessSync(newRomPath)) {
        const stat = fs.statSync(newRomPath);
        this.fileSize = stat.size;
        this.fileMtime = stat.mtime;
        this.displayName = displayNameOf(newRomPath, stat.size, extensionOf(newName), newName);
      }
      this.refreshSaves();
      this.getUIContext().getPromptAction().showToast({ message: '重命名成功' });
    } catch (error) {
      const err = error as BusinessError;
      this.getUIContext().getPromptAction().showToast({ message: `重命名失败：${err.message}` });
    }
  }

  /** 删除即时存档（二次确认） */
  private confirmDeleteSlot(slot: number): void {
    this.getUIContext().showAlertDialog({
      title: '删除存档',
      message: `确定删除「槽 ${slot + 1}」的即时存档吗？该操作不可恢复。`,
      primaryButton: {
        value: '取消',
        action: () => {
        },
      },
      secondaryButton: {
        value: '删除',
        fontColor: Color.Red,
        action: () => {
          try {
            fs.unlinkSync(this.statePath(slot));
            this.getUIContext().getPromptAction().showToast({ message: `已删除槽 ${slot + 1} 存档` });
          } catch (error) {
            const err = error as BusinessError;
            this.getUIContext().getPromptAction().showToast({ message: `删除失败：${err.message}` });
          }
          this.refreshSaves();
        },
      },
    });
  }

  /** 切换自动存读档槽位：槽1 → 槽2 → 槽3 → 关闭 → 槽1 */
  private cycleAutoLoadSlot(): void {
    this.autoLoadSlot = this.autoLoadSlot >= 2 ? -1 : this.autoLoadSlot + 1;
    this.persistSettings();
  }

  /** 自动读档槽位显示文案 */
  private autoLoadLabel(): string {
    return this.autoLoadSlot < 0 ? '关闭' : `槽 ${this.autoLoadSlot + 1}`;
  }

  /** 当前游戏是否已收藏 */
  private isFav(): boolean {
    return isFavorite(this.favoriteNames, this.romName);
  }

  /** 收藏/取消收藏（立即持久化并提示） */
  private toggleFavorite(): void {
    if (this.isFav()) {
      this.favoriteNames = this.favoriteNames.filter((name: string): boolean => name !== this.romName);
      saveFavoriteNames(getContext(this).filesDir, this.favoriteNames);
      this.getUIContext().getPromptAction().showToast({ message: '已取消收藏' });
    } else {
      this.favoriteNames = this.favoriteNames.concat([this.romName]);
      saveFavoriteNames(getContext(this).filesDir, this.favoriteNames);
      this.getUIContext().getPromptAction().showToast({ message: '已收藏' });
    }
  }

  /** 开始游戏：跳转 Game 页 */
  private startGame(): void {
    router.pushUrl({
      url: 'pages/Game',
      params: {
        romPath: this.romPath,
        romName: this.romName,
        coreId: this.coreId,
      },
    });
  }

  /** 删除游戏（二次确认）：ROM 文件、电池存档、即时存档、设置一并删除后返回列表 */
  private confirmDeleteRom(): void {
    this.getUIContext().showAlertDialog({
      title: '删除游戏',
      message: `确定删除「${this.romName}」吗？\n游戏文件、存档与设置将一并删除，不可恢复。`,
      primaryButton: {
        value: '取消',
        action: () => {
        },
      },
      secondaryButton: {
        value: '删除',
        fontColor: Color.Red,
        action: () => {
          try {
            deleteRomWithSaves(getContext(this).filesDir, this.romPath, this.romName);
            // 同步移除收藏记录
            this.favoriteNames = this.favoriteNames.filter((name: string): boolean => name !== this.romName);
            saveFavoriteNames(getContext(this).filesDir, this.favoriteNames);
            this.getUIContext().getPromptAction().showToast({ message: '已删除' });
            this.navPathStack.pop(); // 返回首页，宿主 didShow 拦截自动刷新列表
          } catch (error) {
            const err = error as BusinessError;
            this.getUIContext().getPromptAction().showToast({ message: `删除失败：${err.message}` });
          }
        },
      },
    });
  }

  /** 信息键值行 */
  @Builder
  private infoRow(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .width(76)
      Text(value)
        .fontSize(13)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
  }

  /** 卡片小节标题 */
  @Builder
  private sectionHeader(title: string) {
    Text(title)
      .fontSize(15)
      .fontWeight(FontWeight.Bold)
      .fontColor($r('app.color.text_primary'))
  }

  /** 重命名底部弹窗内容 */
  @Builder
  private renameSheetBuilder() {
    Column({ space: 14 }) {
      TextInput({ text: this.renameInput, placeholder: '输入新的游戏名称' })
        .fontSize(15)
        .height(48)
        .padding({ left: 12, right: 12 })
        .backgroundColor($r('app.color.card_background'))
        .fontColor($r('app.color.text_primary'))
        .placeholderColor($r('app.color.text_secondary'))
        .onChange((value: string) => {
          this.renameInput = value;
        })
      Row({ space: 10 }) {
        Button('取消')
          .fontSize(15)
          .layoutWeight(1)
          .height(44)
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .fontColor($r('app.color.text_secondary'))
          .onClick(() => {
            this.showRenameSheet = false;
          })
        Button('确定')
          .fontSize(15)
          .layoutWeight(1)
          .height(44)
          .borderRadius(12)
          .backgroundColor($r('app.color.accent_primary'))
          .fontColor(Color.White)
          .onClick(() => {
            this.doRename();
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: 28 })
  }

  /** 从磁盘重新加载每游戏设置到页面状态（进页与从 Game 页返回时调用，
   *  保证游戏内修改的按键大小/摇杆/画面/横竖屏/帧率显示等设置同步到本页） */
  private loadSettingsIntoState(): void {
    const settings = loadGameSettings(getContext(this).filesDir, this.romName);
    this.showPad = settings.showPad;
    this.autoLoadSlot = settings.autoLoadSlot;
    this.orientationMode = settings.orientation;
    this.swapPad = settings.swapPad;
    this.useStick = settings.useStick;
    this.padScale = settings.padScale;
    this.padOpacity = settings.padOpacity;
    this.screenScale = settings.screenScale;
    this.screenRatio = settings.screenRatio;
    this.showFps = settings.showFps;
    // 横竖屏两份按键偏移（透传保存，避免覆盖丢失）
    this.offsetsPortrait = settings.offsetsPortrait;
    this.offsetsLandscape = settings.offsetsLandscape;
  }

  /** 从路由参数初始化页面（NavDestination onReady 时调用） */
  private initFromParams(params: GameDetailParam): void {
    this.romPath = params.romPath;
    this.romName = params.romName;
    this.displayName = params.displayName;
    this.coreId = params.coreId;

    // 收藏状态
    this.favoriteNames = loadFavoriteNames(getContext(this).filesDir);

    // ROM 文件信息
    if (fs.accessSync(this.romPath)) {
      const stat = fs.statSync(this.romPath);
      this.fileSize = stat.size;
      this.fileMtime = stat.mtime;
    }

    // 每游戏设置
    this.loadSettingsIntoState();

    // 封面（命中缓存立即显示，否则入队下载）
    this.refreshThumb();

    this.refreshSaves();
  }

  build() {
    NavDestination() {
        // ---------- 顶部栏：返回 / 标题 ----------
        // Row() {
        //   Text('‹')
        //     .fontSize(26)
        //     .fontColor($r('app.color.text_primary'))
        //     .width(40)
        //     .textAlign(TextAlign.Center)
        //     .onClick(() => {
        //       this.navPathStack.pop();
        //     })
        //   Text(this.romName)
        //     .fontSize(17)
        //     .fontWeight(FontWeight.Bold)
        //     .fontColor($r('app.color.text_primary'))
        //     .maxLines(1)
        //     .textOverflow({ overflow: TextOverflow.Ellipsis })
        //     .layoutWeight(1)
        //   // 收藏星标
        //   Text(this.isFav() ? '★' : '☆')
        //     .fontSize(22)
        //     .fontColor(this.isFav()
        //       ? $r('app.color.accent_primary') : $r('app.color.text_secondary'))
        //     .width(40)
        //     .textAlign(TextAlign.Center)
        //     .onClick(() => {
        //       this.toggleFavorite();
        //     })
        // }
        // .width('100%')
        // .padding({ left: 6, right: 6, top: 10, bottom: 10 })

      Scroll() {
        Column({ space: 12 }) {
            // ---------- 游戏卡片：封面 / 名称 / 格式标记 ----------
            Row({ space: 14 }) {
              // 封面图（无缓存回退首字母色块）
              if (this.thumbPath !== '') {
                Image(this.thumbPath)
                  .width(64)
                  .height(88)
                  .borderRadius(12)
                  .objectFit(ImageFit.Cover)
                  .clip(true)
              } else {
                Column() {
                  Text(this.displayName.substring(0, 1).toUpperCase())
                    .fontSize(28)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(Color.White)
                }
                .width(64)
                .height(64)
                .borderRadius(16)
                .justifyContent(FlexAlign.Center)
                .backgroundColor($r('app.color.accent_primary'))
              }

            Column({ space: 6 }) {
              Row({ space: 8 }) {
                Text(this.displayName)
                  .fontSize(17)
                  .fontWeight(FontWeight.Medium)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                // 重命名入口
                Text('重命名')
                  .fontSize(13)
                  .fontColor($r('app.color.accent_primary'))
                  .padding({
                    left: 10,
                    right: 10,
                    top: 5,
                    bottom: 5
                  })
                  .borderRadius(10)
                  .backgroundColor($r('app.color.page_background'))
                  .onClick(() => {
                    this.renameInput = this.romName;
                    this.showRenameSheet = true;
                  })
              }

              Row({ space: 6 }) {
                Text(extensionOf(this.romName).toUpperCase())
                  .fontSize(10)
                  .fontColor(Color.White)
                  .padding({
                    left: 6,
                    right: 6,
                    top: 2,
                    bottom: 2
                  })
                  .borderRadius(4)
                  .backgroundColor($r('app.color.accent_primary'))
                Text(coreLabelOf(this.coreId))
                  .fontSize(10)
                  .fontColor($r('app.color.text_secondary'))
                  .padding({
                    left: 6,
                    right: 6,
                    top: 2,
                    bottom: 2
                  })
                  .borderRadius(4)
                  .backgroundColor($r('app.color.card_background'))
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor($r('app.color.card_background'))

          // ---------- 开始游戏 ----------
          Button('开始游戏')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .width('100%')
            .height(48)
            .borderRadius(14)
            .backgroundColor($r('app.color.accent_primary'))
            .fontColor(Color.White)
            .onClick(() => {
              this.startGame();
            })

          // ---------- 收藏游戏 ----------
          Row() {
            Column({ space: 2 }) {
              Text(this.isFav() ? '已收藏' : '收藏游戏')
                .fontSize(14)
                .fontColor($r('app.color.text_primary'))
              Text(this.isFav()
                ? '已在首页「收藏」页签中展示'
                : '收藏后可在首页「收藏」页签快速找到')
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text(this.isFav() ? '★' : '☆')
              .fontSize(22)
              .fontColor(this.isFav()
                ? $r('app.color.accent_primary') : $r('app.color.text_secondary'))
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor($r('app.color.card_background'))
          .onClick(() => {
            this.toggleFavorite();
          })

          // ---------- 游戏存档 ----------
          Column({ space: 12 }) {
            this.sectionHeader('游戏存档')

            // 即时存档槽（1-3）
            ForEach(this.slots, (item: StateSlot) => {
              Row() {
                Column({ space: 2 }) {
                  Text(`即时存档 · 槽 ${item.slot + 1}`)
                    .fontSize(14)
                    .fontColor($r('app.color.text_primary'))
                  Text(item.info.exists
                    ? `${formatSize(item.info.size)} · ${formatTime(item.info.mtime)}`
                    : '空槽位')
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                if (item.info.exists) {
                  Text('删除')
                    .fontSize(13)
                    .fontColor(Color.Red)
                    .padding({
                      left: 10,
                      right: 10,
                      top: 6,
                      bottom: 6
                    })
                    .borderRadius(10)
                    .backgroundColor($r('app.color.page_background'))
                    .onClick(() => {
                      this.confirmDeleteSlot(item.slot);
                    })
                }
              }
              .width('100%')
            }, (item: StateSlot) => `${item.slot}-${item.info.exists}-${item.info.mtime}`)
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor($r('app.color.card_background'))
          .alignItems(HorizontalAlign.Start)

          // ---------- 当前游戏设置 ----------
          Column({ space: 14 }) {
            this.sectionHeader('当前游戏设置')

            // 屏幕方向
            Row() {
              Column({ space: 2 }) {
                Text('屏幕方向')
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                Text('进入游戏时默认横屏全屏，可切换竖屏')
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text(this.orientationLabel())
                .fontSize(13)
                .fontColor($r('app.color.accent_primary'))
                .fontWeight(FontWeight.Medium)
                .padding({
                  left: 10,
                  right: 10,
                  top: 6,
                  bottom: 6
                })
                .borderRadius(10)
                .backgroundColor($r('app.color.page_background'))
                .onClick(() => {
                  this.cycleOrientation();
                })
            }
            .width('100%')

            // 虚拟手柄开关
            Row() {
              Column({ space: 2 }) {
                Text('显示虚拟手柄')
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                Text('关闭后游戏画面更大，适合外接手柄')
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Toggle({ type: ToggleType.Switch, isOn: this.showPad })
                .onChange((value: boolean) => {
                  this.showPad = value;
                  this.persistSettings();
                })
            }
            .width('100%')

            // 摇杆控制方向
            Row() {
              Column({ space: 2 }) {
                Text('摇杆控制方向')
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                Text('用虚拟摇杆替代十字方向键')
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Toggle({ type: ToggleType.Switch, isOn: this.useStick })
                .onChange((value: boolean) => {
                  this.useStick = value;
                  this.persistSettings();
                })
            }
            .width('100%')

            // 帧率显示（单游戏关闭，不影响其它游戏与全局开关）
            Row() {
              Column({ space: 2 }) {
                Text('帧率显示')
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                Text('关闭后此游戏不显示帧率，不影响其它游戏')
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Toggle({ type: ToggleType.Switch, isOn: this.showFps })
                .onChange((value: boolean) => {
                  this.showFps = value;
                  this.persistSettings();
                })
            }
            .width('100%')

            // 按键位置互换
            Row() {
              Column({ space: 2 }) {
                Text('按键位置互换')
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                Text('方向键与 A/B/X/Y 左右互换（左手习惯）')
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Toggle({ type: ToggleType.Switch, isOn: this.swapPad })
                .onChange((value: boolean) => {
                  this.swapPad = value;
                  this.persistSettings();
                })
            }
            .width('100%')

            // 按键大小
            Row() {
              Column({ space: 2 }) {
                Text('按键大小')
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                Text(`${Math.round(this.padScale * 100)}%`)
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .width(72)

              Slider({
                value: this.padScale,
                min: 0.7,
                max: 1.4,
                step: 0.05
              })
                .layoutWeight(1)
                .onChange((value: number, mode: SliderChangeMode) => {
                  this.padScale = value;
                  if (mode === SliderChangeMode.End) {
                    this.persistSettings();
                  }
                })
            }
            .width('100%')

            // 按键透明度
            Row() {
              Column({ space: 2 }) {
                Text('按键透明度')
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                Text(`${Math.round(this.padOpacity * 100)}%`)
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .width(72)

              Slider({
                value: this.padOpacity,
                min: 0.15,
                max: 1.0,
                step: 0.05
              })
                .layoutWeight(1)
                .onChange((value: number, mode: SliderChangeMode) => {
                  this.padOpacity = value;
                  if (mode === SliderChangeMode.End) {
                    this.persistSettings();
                  }
                })
            }
            .width('100%')

            // 自动存读档（退出自动存、启动自动读，默认槽 1）
            Row() {
              Column({ space: 2 }) {
                Text('自动存读档')
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                Text('退出时自动存档、启动后自动读档（默认槽 1）')
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text(this.autoLoadLabel())
                .fontSize(13)
                .fontColor($r('app.color.accent_primary'))
                .fontWeight(FontWeight.Medium)
                .padding({
                  left: 10,
                  right: 10,
                  top: 6,
                  bottom: 6
                })
                .borderRadius(10)
                .backgroundColor($r('app.color.page_background'))
                .onClick(() => {
                  this.cycleAutoLoadSlot();
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor($r('app.color.card_background'))
          .alignItems(HorizontalAlign.Start)

          // ---------- 游戏信息 ----------
          Column({ space: 10 }) {
            this.sectionHeader('游戏信息')
            this.infoRow('文件名', this.romName)
            this.infoRow('格式', extensionOf(this.romName).toUpperCase())
            this.infoRow('分类', coreLabelOf(this.coreId))
            this.infoRow('大小', formatSize(this.fileSize))
            this.infoRow('修改时间', this.fileMtime > 0 ? formatTime(this.fileMtime) : '未知')
            this.infoRow('模拟核心', this.coreId)
            this.infoRow('存储路径', this.romPath)
          }
          .width('100%')
          .padding(14)
          .borderRadius(14)
          .backgroundColor($r('app.color.card_background'))
          .alignItems(HorizontalAlign.Start)

          // ---------- 删除游戏 ----------
          Button('删除游戏')
            .fontSize(15)
            .width('100%')
            .height(46)
            .borderRadius(14)
            .backgroundColor($r('app.color.card_background'))
            .fontColor(Color.Red)
            .onClick(() => {
              this.confirmDeleteRom();
            })
        }
        .width('100%')
        .padding({
          left: 16,
          right: 16,
          top: 4,
          bottom: 32
        })
        // 重命名底部弹窗
        .bindSheet($$this.showRenameSheet, this.renameSheetBuilder(), {
          preferType: SheetType.BOTTOM,
          dragBar: true,
          showClose: false,
          detents: [SheetSize.FIT_CONTENT],
          title: { title: '重命名游戏' },
        })
      }
      .height('100%')
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top)

    }
    .title('游戏详情')
    // .hideTitleBar(true) // 顶栏由页面自绘（返回 + 标题 + 收藏星标）
    .backgroundColor($r('app.color.page_background'))
    .onReady((ctx: NavDestinationContext) => {
      // 取路由栈与跳转参数（Index pushDestination 传入）
      this.navPathStack = ctx.pathStack;
      const params = ctx.pathInfo.param as GameDetailParam;
      if (params === null || params === undefined) {
        this.navPathStack.pop();
        return;
      }
      this.initFromParams(params);
    })
    .onShown(() => {
      // 从 Game 页返回后：刷新存档状态（退出游戏会落盘 SRAM），
      // 并重新加载每游戏设置（游戏内面板修改的按键大小/摇杆方向/画面/帧率显示等同步到本页）
      if (this.romPath !== '') {
        this.refreshSaves();
        this.loadSettingsIntoState();
      }
    })
  }
}
