/*
 * pages/GameDetail.ets —— 游戏详情页（Navigation 子页，路由表 name=GameDetail）
 * 官方沉浸光感案例风格（参考官方 Spatialization 示例，UI Design Kit）：
 *   顶栏为 HdsNavDestination HDS 标题栏（返回箭头 + 标题 + 右侧重命名/收藏菜单），
 *   titleBar GRADIENT_BLUR 滚动渐变模糊 + ADAPTIVE 系统自适应材质，
 *   avoidLayoutSafeArea/enableComponentSafeArea 关闭 + ignoreLayoutSafeArea 延伸，
 *   静止透明融入头部渐变，滚动后状态栏+标题栏一体高斯模糊磨砂；
 *   头部为封面主色亮色渐变（DominantColorUtil 提取，官方蓝渐变头部风格），
 *   居中展示封面/游戏名大标题/元信息（格式·平台·大小）+ 品牌渐变胶囊主按钮；
 *   内容区为白底扁平列表（条目 + 细分隔线）：存档槽 / 游戏设置 / 游戏信息 / 删除入口。
 * 职责：
 *   1. 游戏信息：文件名、格式、分类、大小、修改时间、存储路径；
 *   2. 游戏存档：即时存档槽（1-3）状态查看与删除（二次确认）；
 *   3. 当前游戏设置：虚拟手柄开关、自动存读档槽位（退出自动存/启动自动读，按 ROM 持久化）；
 *   4. 「开始游戏」携带参数跳转 Game 页启动模拟；
 *   5. 收藏/取消收藏（持久化 favorites.json，与主界面收藏页联动）。
 */

import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { HdsNavDestination, hdsMaterial, ScrollEffectType as HdsScrollEffectType } from '@kit.UIDesignKit';
import { router, uiMaterial } from '@kit.ArkUI';
import { RomEntry, removeCustomRomAlias, setCustomRomAlias } from '../common/RomLibraryUtil';
import {
  GameSettingsData,
  PadOffsets,
  SLOT_COUNT,
  coreLabelOf,
  defaultPadOffsets,
  deleteRomWithSaves,
  extensionOf,
  formatSize,
  loadGameSettings,
  loadSlotLabels,
  saveBaseName,
  saveGameSettings,
  saveSlotLabels,
} from '../common/GameUtil';
import { isFavorite, loadFavoriteNames, saveFavoriteNames } from '../common/FavoriteUtil';
import { ensureThumbnail, hasThumbnail, thumbnailPathOf, thumbnailUriOf } from '../common/ThumbnailUtil';
import { ImmersiveUtil } from '../common/ImmersiveUtil';
import { DominantColorUtil, RgbColor } from '../common/DominantColorUtil';
import { setStatusBarTransparent } from '../common/StatusBarUtil';
import { FREE_SLOT_COUNT, MemberFeature, isMemberFeatureLocked } from '../common/MemberUtil';
import { MemberSheet } from './component/MemberSheet';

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
  snapshotUri: string; // 该槽位的游戏画面快照（file:// URI；无存档或未截到图为空）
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

/** 按压反馈时长（行背景高亮，文字不变色不位移，避免闪烁/跳动） */
const PRESSED_DURATION = 100;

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

  /** 存档槽自定义标签（长度 SLOT_COUNT，空串未命名；按 ROM 持久化 slotLabels/<ROM 名>.json） */
  @Local slotLabels: string[] = new Array<string>(SLOT_COUNT).fill('');

  /** 当前游戏设置（即改即存） */
  @Local showPad: boolean = true;
  @Local autoLoadSlot: number = 0;
  /** 存档弹窗中当前选中的槽位（与自动存读档槽位联动；-1 未选中/关闭） */
  @Local selectedSlot: number = 0;
  /** 会员收费组是否限制本机（非会员且不在临时解锁期） */
  @Local memberLocked: boolean = false;
  @Local orientationMode: string = 'auto';
  @Local swapPad: boolean = false;
  @Local useStick: boolean = true;
  @Local padScale: number = 1.0;
  @Local padOpacity: number = 1.0;
  /** 本游戏帧率显示（仅影响本游戏，不影响其它游戏与全局开关） */
  @Local showFps: boolean = true;
  /** 启动中防重复点击标记 */
  @Local launching: boolean = false;

  /** 画面设置（仅保存时透传，不在详情页编辑） */
  private screenScale: number = 1.0;
  private screenRatio: string = 'fit';

  /** 按键元素位置偏移（横竖屏各一份，仅保存时透传，不在详情页编辑） */
  private offsetsPortrait: PadOffsets = defaultPadOffsets();
  private offsetsLandscape: PadOffsets = defaultPadOffsets();

  /** 是否在游戏内自定义过按键布局（仅保存时透传，避免详情页保存设置时丢失） */
  private padCustomized: boolean = false;

  /** 底部弹窗状态：'none' | 'rename' | 'saves' | 'slotRename' | 'settings'（bindSheet 同一组件仅支持一个弹窗，用单一状态分发；
    * sheetVisible 用 $$ 双向绑定，保证 Back 键/蒙层等任意关闭路径都能同步置 false） */
  @Local sheetVisible: boolean = false;
  @Local activeSheet: string = 'none';
  /** 已点击入口但尚未弹出的打开意图（不驱动 UI）：
    * sheet 处于「打开/关闭流程中」（sheetVisible===true，含下拉关闭跟手阶段，
    * 时长不定）时直接置 true 是无变化赋值会被吞掉；此时仅记录意图，
    * 待 $$ 回写 false（关闭流程彻底结束，由 @Monitor 感知）后立即补弹 */
  private sheetDesired: boolean = false;
  @Local renameInput: string = '';

  /** 待重命名的存档槽位（activeSheet='slotRename' 时使用） */
  private pendingSlot: number = 0;

  /** 收藏的 ROM 文件名列表（与主界面收藏页共用 favorites.json） */
  @Local favoriteNames: string[] = [];

  /** 封面缓存路径（空串表示无封面，展示首字母色块） */
  @Local thumbPath: string = '';

  /** 头部渐变起/中色（取封面主色，官方亮色渐变风格；提取前/无封面用品牌蓝默认值） */
  @Local headerTopColor: string = '#387CDF';
  @Local headerMidColor: string = '#AAC8ED';

  /** 当前按压的行 key（'' 无按压；驱动行高亮反馈） */
  @Local pressedKey: string = '';

  /** 沉浸光感材质：详情页标题栏 + 重命名底部弹窗
   *  （沉浸光感仅对标题栏/底部弹窗等系统限定区域生效；
   *    设备不支持时为 undefined，保持系统默认样式） */
  private immersiveMaterial: uiMaterial.ImmersiveMaterial | undefined = undefined;

  /** 内容区滚动控制器：绑定给 NavDestination.bindToScrollable，
   *  驱动标题栏随滚动渐变模糊（滚动渐变模糊必须先绑定滚动容器才生效） */
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.immersiveMaterial = ImmersiveUtil.createMaterial();
  }

  /** 加载封面：命中缓存立即显示；未命中入队联网下载，完成后刷新 */
  private refreshThumb(): void {
    const filesDir = getContext(this).filesDir;
    if (hasThumbnail(filesDir, this.romName)) {
      this.thumbPath = thumbnailUriOf(filesDir, this.romName);
      this.applyHeaderColor(thumbnailPathOf(filesDir, this.romName));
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
        this.applyHeaderColor(thumbnailPathOf(filesDir, this.romName));
      }
    });
  }

  /** 提取封面主色 → 更新头部渐变与沉浸状态栏颜色（官方亮色渐变头部；失败保持默认品牌色） */
  private applyHeaderColor(thumbFilePath: string): void {
    DominantColorUtil.extract(thumbFilePath).then((rgb: RgbColor | undefined) => {
      if (rgb === undefined) {
        return;
      }
      this.headerTopColor = DominantColorUtil.toHex(rgb);
      this.headerMidColor = DominantColorUtil.toHex(DominantColorUtil.mixWithWhite(rgb, 0.55));
      // 渐变顶色同步存全局：Game 页退出全屏时窗口背景设为此色，
      // 布局收缩重绘瞬间状态栏区域露出窗口背景与渐变无缝（白闪根除）
      AppStorage.setOrCreate('detailHeaderTopColor', this.headerTopColor);
      // 状态栏保持透明：头部渐变直达屏幕顶端，状态栏图标悬浮于渐变之上
      setStatusBarTransparent(getContext(this));
    });
  }

  /** 即时存档槽路径（slot 0-9；与原生侧一致：去扩展名基名 + .slotN） */
  private statePath(slot: number): string {
    return `${getContext(this).filesDir}/states/${saveBaseName(this.romName)}.slot${slot}`;
  }

  /** 存档快照路径（与原生存档槽一致：去扩展名基名 + .slotN.png） */
  private snapshotPath(slot: number): string {
    return `${getContext(this).filesDir}/snapshots/${saveBaseName(this.romName)}.slot${slot}.png`;
  }

  /** 探测单个存档文件状态 */
  private statSave(path: string): SaveInfo {
    if (fs.accessSync(path)) {
      const stat = fs.statSync(path);
      return { exists: true, size: stat.size, mtime: stat.mtime };
    }
    return { exists: false, size: 0, mtime: 0 };
  }

  /** 刷新存档状态与槽位标签（进入页面与从游戏返回时调用） */
  private refreshSaves(): void {
    const list: StateSlot[] = [];
    for (let slot = 0; slot < SLOT_COUNT; slot++) {
      const info = this.statSave(this.statePath(slot));
      // 只有存在存档且截到过画面时显示快照，否则用默认占位图
      let uri = '';
      if (info.exists) {
        const snapPath = this.snapshotPath(slot);
        try {
          if (fs.accessSync(snapPath)) {
            uri = fileUri.getUriFromPath(snapPath);
          }
        } catch (error) {
          // 快照读取失败按无快照处理
        }
      }
      list.push({ slot: slot, info: info, snapshotUri: uri });
    }
    this.slots = list;
    this.slotLabels = loadSlotLabels(getContext(this).filesDir, this.romName);
  }

  /** 槽位自定义标签（越界/未加载返回空串） */
  private slotLabelOf(slot: number): string {
    return slot >= 0 && slot < this.slotLabels.length ? this.slotLabels[slot] : '';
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
      padCustomized: this.padCustomized,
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
  private orientationLabel(): ResourceStr {
    if (this.orientationMode === 'portrait') {
      return $r('app.string.detail_orientation_portrait');
    }
    if (this.orientationMode === 'landscape') {
      return $r('app.string.detail_orientation_landscape');
    }
    return $r('app.string.detail_orientation_default');
  }

  /** 执行重命名：仅记录展示用备注名，不改动 ROM 文件本身与其关联存档/设置/收藏
   *  （部分核心依赖 ROM 文件名匹配游戏，物理改名会导致游戏无法运行）。 */
  private doRename(): void {
    const newName = this.renameInput.trim();
    if (newName === '') {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.detail_name_empty') });
      return;
    }
    if (newName === this.displayName) {
      this.activeSheet = 'none';
      this.sheetVisible = false;
      return;
    }
    if (!setCustomRomAlias(getContext(this).filesDir, this.romName, newName)) {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.detail_rename_failed', '') });
      return;
    }
    this.displayName = newName;
    this.activeSheet = 'none';
    this.sheetVisible = false;
    this.getUIContext().getPromptAction().showToast({ message: $r('app.string.detail_rename_success') });
  }

  /** 删除即时存档（二次确认） */
  private confirmDeleteSlot(slot: number): void {
    this.getUIContext().showAlertDialog({
      title: $r('app.string.detail_delete_save_title'),
      message: $r('app.string.detail_delete_slot_confirm', slot + 1),
      primaryButton: {
        value: $r('app.string.detail_cancel'),
        action: () => {
        },
      },
      secondaryButton: {
        value: $r('app.string.detail_delete'),
        fontColor: Color.Red,
        action: () => {
          try {
            fs.unlinkSync(this.statePath(slot));
            this.getUIContext().getPromptAction().showToast({ message: $r('app.string.detail_slot_deleted', slot + 1) });
          } catch (error) {
            const err = error as BusinessError;
            this.getUIContext().getPromptAction().showToast({ message: $r('app.string.detail_delete_failed', err.message) });
          }
          this.refreshSaves();
        },
      },
    });
  }

  /** 切换自动存读档槽位：槽 1 → … → 槽 10 → 关闭 → 槽 1 */
  private cycleAutoLoadSlot(): void {
    // 非会员只能在「关闭 + 前 FREE_SLOT_COUNT 个槽位」之间循环（更多槽位属于会员收费组）
    const maxSlot = this.memberLocked ? FREE_SLOT_COUNT - 1 : SLOT_COUNT - 1;
    this.autoLoadSlot = this.autoLoadSlot >= maxSlot ? -1 : this.autoLoadSlot + 1;
    this.selectedSlot = this.autoLoadSlot; // 与存档弹窗中的选中态保持一致
    this.persistSettings();
  }

  /** 点击存档槽位切换选中：同时作为自动存读档槽位。
   *  已选中的槽位再次点击不取消（避免误触关闭自动存读档）；
   *  非会员只能使用前 FREE_SLOT_COUNT 个槽位，其余提示解锁会员 */
  private selectSlot(slot: number): void {
    if (slot >= FREE_SLOT_COUNT && this.memberLocked) {
      this.openSheet('member');
      return;
    }
    if (this.selectedSlot === slot) {
      return;
    }
    this.selectedSlot = slot;
    this.autoLoadSlot = slot;
    this.persistSettings();
  }

  /** 自动读档槽位显示文案 */
  private autoLoadLabel(): ResourceStr {
    return this.autoLoadSlot < 0 ? $r('app.string.detail_off')
      : $r('app.string.detail_slot_n', this.autoLoadSlot + 1);
  }

  /** 打开存档槽重命名弹窗（预填当前标签，空标签可新增命名） */
  private openSlotRename(slot: number): void {
    this.pendingSlot = slot;
    this.renameInput = this.slotLabelOf(slot);
    this.openSheet('slotRename');
  }

  /** 存档槽重命名：保存标签后返回存档列表（空输入清除标签） */
  private doRenameSlot(): void {
    const labels = this.slotLabels.slice(0);
    if (this.pendingSlot >= 0 && this.pendingSlot < labels.length) {
      labels[this.pendingSlot] = this.renameInput.trim();
      this.slotLabels = labels;
      saveSlotLabels(getContext(this).filesDir, this.romName, labels);
    }
    this.renameInput = '';
    this.activeSheet = 'saves';
  }

  /** 当前游戏是否已收藏（@Computed：favoriteNames/romName 变化时 UI 精确刷新，
   *  方法调用形式在 V2 中不被依赖追踪，收藏后星标不更新） */
  @Computed
  get isFav(): boolean {
    return isFavorite(this.favoriteNames, this.romName);
  }

  /** 收藏/取消收藏（立即持久化并提示） */
  private toggleFavorite(): void {
    if (this.isFav) {
      this.favoriteNames = this.favoriteNames.filter((name: string): boolean => name !== this.romName);
      saveFavoriteNames(getContext(this).filesDir, this.favoriteNames);
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.detail_unfavorited') });
    } else {
      this.favoriteNames = this.favoriteNames.concat([this.romName]);
      saveFavoriteNames(getContext(this).filesDir, this.favoriteNames);
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.detail_favorited') });
    }
  }

  /** 刷新会员收费组限制状态（已购会员或临时解锁期内不限制）。
   *  收费组内各功能规则一致（GBA 运行 / 第 4 个起存档槽），统一据此置位 */
  private refreshMemberState(): void {
    this.memberLocked = isMemberFeatureLocked(getContext(this).filesDir, MemberFeature.GBA_PLAY);
  }

  /** 开始游戏：直接跳转 Game 页（窗口恒竖屏无转屏动画，
   *  Game 页启动遮罩黑底淡入衔接，无竖横交错中间态） */
  private startGame(): void {
    if (this.launching) {
      return; // 启动中防重复点击
    }
    // 收费组：GBA 游戏可导入，运行需要会员（临时解锁期除外）
    if (this.coreId === 'mgba' && this.memberLocked) {
      this.openSheet('member');
      return;
    }
    this.launching = true;
    router.pushUrl({
      url: 'pages/Game',
      params: {
        romPath: this.romPath,
        romName: this.romName,
        coreId: this.coreId,
      },
    })
      .then((): void => { this.launching = false; })
      .catch((): void => { this.launching = false; });
  }

  /** 按压反馈：Down 记录按下行（行高亮），Up/Cancel 释放 */
  private pressFeedback(event: TouchEvent, key: string): void {
    if (event.type === TouchType.Down) {
      this.pressedKey = key;
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.pressedKey = '';
    }
  }

  /** 删除游戏（二次确认）：ROM 文件、电池存档、即时存档、设置一并删除后返回列表 */
  private confirmDeleteRom(): void {
    this.getUIContext().showAlertDialog({
      title: $r('app.string.detail_delete_rom'),
      message: $r('app.string.detail_delete_rom_confirm', this.romName),
      primaryButton: {
        value: $r('app.string.detail_cancel'),
        action: () => {
        },
      },
      secondaryButton: {
        value: $r('app.string.detail_delete'),
        fontColor: Color.Red,
        action: () => {
          try {
            deleteRomWithSaves(getContext(this).filesDir, this.romPath, this.romName);
            // 同步移除收藏记录与展示备注名
            removeCustomRomAlias(getContext(this).filesDir, this.romName);
            this.favoriteNames = this.favoriteNames.filter((name: string): boolean => name !== this.romName);
            saveFavoriteNames(getContext(this).filesDir, this.favoriteNames);
            this.getUIContext().getPromptAction().showToast({ message: $r('app.string.detail_deleted') });
            this.navPathStack.pop(); // 返回首页，宿主 didShow 拦截自动刷新列表
          } catch (error) {
            const err = error as BusinessError;
            this.getUIContext().getPromptAction().showToast({ message: $r('app.string.detail_delete_failed', err.message) });
          }
        },
      },
    });
  }

  /** 信息键值行（扁平条目 + 底部分隔线） */
  @Builder
  private infoRow(label: ResourceStr, value: ResourceStr) {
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
    .padding({ top: 11, bottom: 11 })
    .border({ width: { bottom: 0.5 }, color: $r('app.color.divider_color') })
  }

  /** 打开底部弹窗（统一入口）：静止关闭态立即打开；
   *  打开/关闭流程中（含下拉关闭跟手阶段）仅记录意图，
   *  由 @Monitor 在关闭流程结束（$$ 回写 false）后补弹 */
  private openSheet(which: string): void {
    this.activeSheet = which;
    // 弹窗已处于打开状态（如存档弹窗内点锁定的槽位切换到会员弹窗）：
    // 直接切换内容即可，绝不能再留下 sheetDesired——否则用户关闭弹窗时
    // onSheetVisibleChange 会误判为「关闭期间被吞掉的点击」而重新弹出。
    if (this.sheetVisible) {
      this.sheetDesired = false;
      return;
    }
    this.sheetDesired = true;
    this.sheetVisible = true;
  }

  /** sheetVisible 变化监听：
   *  - 变 true（打开生效）：清除打开意图；
   *  - 变 false（$$ 回写，关闭流程彻底结束）：若关闭期间有点击被吞
   *    （sheetDesired 仍为 true），下一宏任务补弹——不用固定延迟猜测
   *    关闭动画/跟手时长，任意关闭方式、任意拖动时长都覆盖 */
  @Monitor('sheetVisible')
  onSheetVisibleChange(monitor: IMonitor): void {
    const change = monitor.value<boolean>();
    if (change === undefined) {
      return;
    }
    if (change.now) {
      this.sheetDesired = false;
      return;
    }
    if (this.sheetDesired) {
      this.sheetDesired = false;
      setTimeout(() => {
        this.sheetVisible = true;
      }, 0);
    }
  }

  /** 弹窗自绘标题行：左侧标题 + 右侧圆形关闭按钮。
   *  不使用系统标题栏（占位高且打开期间 title 无法动态刷新），样式与主界面会员弹窗
   *  的系统关闭按钮一致（圆形浅灰底 + xmark）。pad：水平内边距（vp） */
  @Builder
  private sheetHeader(pad: number) {
    Row() {
      Text(this.sheetTitle())
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
      Blank()
      Button() {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(20)
          .fontColor([$r('app.color.text_primary')])
      }
      .width(40)
      .height(40)
      .type(ButtonType.Circle)
      .backgroundColor('#0D000000')
      .onClick(() => {
        this.closeSheet();
      })
    }
    .width('100%')
    .padding({ left: pad, right: pad, top: 16, bottom: 8 })
    .alignItems(VerticalAlign.Center)
  }

  /** 关闭底部弹窗并复位状态 */
  private closeSheet(): void {
    this.sheetVisible = false;
    this.activeSheet = 'none';
  }

  /** 底部弹窗标题（按 activeSheet 分发） */
  private sheetTitle(): ResourceStr {
    if (this.activeSheet === 'saves') {
      return $r('app.string.detail_save_section');
    }
    if (this.activeSheet === 'slotRename') {
      return $r('app.string.detail_rename_slot');
    }
    if (this.activeSheet === 'settings') {
      return $r('app.string.detail_settings_section');
    }
    return $r('app.string.detail_rename_game');
  }

  /** 底部弹窗内容（bindSheet 同一组件仅支持一个：按 activeSheet 分发到对应 Builder） */
  @Builder
  private sheetContentBuilder() {
    if (this.activeSheet === 'saves') {
      this.savesSheetBuilder();
    } else if (this.activeSheet === 'slotRename') {
      this.slotRenameSheetBuilder();
    } else if (this.activeSheet === 'settings') {
      this.settingsSheetBuilder();
    } else if (this.activeSheet === 'member') {
      this.memberSheetBuilder();
    } else {
      this.renameSheetBuilder();
    }
  }

  /** 会员购买弹层内容：收费组功能（GBA 运行、额外存档槽）拦截时打开 */
  @Builder
  private memberSheetBuilder() {
    MemberSheet({
      // 弹窗不使用系统标题栏，由 MemberSheet 自绘右上角关闭按钮（样式与系统一致）
      showClose: true,
      onClose: (): void => {
        this.closeSheet();
      },
      onPurchased: (): void => {
        this.refreshMemberState();
        this.sheetVisible = false;
        this.activeSheet = 'none';
      },
    })
  }

  /** 面板小节标题（左侧品牌色竖条 + 加粗标题；扁平列表分组标题，上方留区块间距） */
  @Builder
  private sectionHeader(title: ResourceStr) {
    Row({ space: 7 }) {
      Column()
        .width(3.5)
        .height(13)
        .borderRadius(2)
        .backgroundColor($r('app.color.accent_primary'))
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
    }
    .margin({ top: 22 })
  }

  /** 重命名底部弹窗内容 */
  @Builder
  private renameSheetBuilder() {
    Column({ space: 14 }) {
      this.sheetHeader(0)
      TextInput({ text: this.renameInput, placeholder: $r('app.string.detail_rename_placeholder') })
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
        Button($r('app.string.detail_cancel'))
          .fontSize(15)
          .layoutWeight(1)
          .height(44)
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .fontColor($r('app.color.text_secondary'))
          .onClick(() => {
            this.activeSheet = 'none';
            this.sheetVisible = false;
          })
        Button($r('app.string.detail_confirm'))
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

  /** 快捷入口卡片（白色圆角卡片：图标 + 文字标签，参考官方文件管理分类入口样式；
   *  iconColor 用于文本类图标着色，如收藏星标金色高亮） */
  @Builder
  private entryCard(icon: string, label: ResourceStr, iconColor: ResourceColor, key: string, onTap: () => void) {
    Column({ space: 6 }) {
      Text(icon)
        .fontSize(24)
        .fontColor(iconColor)
      Text(label)
        .fontSize(12)
        .fontColor($r('app.color.text_primary'))
        .maxLines(1)
    }
    .layoutWeight(1)
    .padding({ top: 14, bottom: 12 })
    .borderRadius(16)
    .backgroundColor($r('app.color.card_background'))
    .alignItems(HorizontalAlign.Center)
    .scale({ x: this.pressedKey === key ? 0.94 : 1,
      y: this.pressedKey === key ? 0.94 : 1 })
    .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
    .onTouch((event: TouchEvent) => {
      this.pressFeedback(event, key);
    })
    .onClick(onTap)
  }

  /** 收藏快捷入口：星标/颜色须在 @Builder 体内读取 this.isFav 才能随收藏状态刷新
   *  （@Builder 按值传参只在首次构建时求值，状态变化后参数不会更新） */
  @Builder
  private favoriteCard() {
    Column({ space: 6 }) {
      Text(this.isFav ? '★' : '☆')
        .fontSize(24)
        .fontColor(this.isFav ? '#FFC53D' : $r('app.color.text_primary'))
      Text($r('app.string.detail_favorite_game'))
        .fontSize(12)
        .fontColor($r('app.color.text_primary'))
        .maxLines(1)
    }
    .layoutWeight(1)
    .padding({ top: 14, bottom: 12 })
    .borderRadius(16)
    .backgroundColor($r('app.color.card_background'))
    .alignItems(HorizontalAlign.Center)
    .scale({ x: this.pressedKey === 'favorite' ? 0.94 : 1,
      y: this.pressedKey === 'favorite' ? 0.94 : 1 })
    .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
    .onTouch((event: TouchEvent) => {
      this.pressFeedback(event, 'favorite');
    })
    .onClick(() => {
      this.toggleFavorite();
    })
  }

  /** 游戏存档底部弹窗内容（10 槽位列表 + 自定义标签徽章；条目右侧重命名/删除；
   *  快捷入口「游戏存档」点击弹出，沉浸材质） */
  @Builder
  private savesSheetBuilder() {
    Column() {
      this.sheetHeader(20)
      Scroll() {
      Column() {
        ForEach(this.slots, (item: StateSlot) => {
          Row() {
            // 左侧「缩略图 + 槽位信息」：点击切换选中（右侧编辑/删除按钮不参与）
            Row() {
              // 该槽位的游戏画面快照；无存档或未截到图时显示手柄占位图
              Stack() {
              if (item.snapshotUri !== '') {
                Image(item.snapshotUri)
                  .width(64)
                  .height(48)
                  .objectFit(ImageFit.Cover)
                  .draggable(false)
              } else {
                SymbolGlyph($r('sys.symbol.gamecontroller'))
                  .fontSize(22)
                  .fontColor([$r('app.color.text_secondary')])
              }
            }
            .width(64)
            .height(48)
            .borderRadius(6)
            .backgroundColor($r('app.color.item_pressed_background'))
            .border({
              width: this.selectedSlot === item.slot ? 2 : 0,
              color: $r('app.color.accent_primary'),
            })
            .clip(true)
            .margin({ right: 12 })

            Column({ space: 3 }) {
              Row({ space: 6 }) {
                Text($r('app.string.detail_state_slot', item.slot + 1))
                  .fontSize(15)
                  .fontWeight(this.selectedSlot === item.slot ? FontWeight.Bold : FontWeight.Medium)
                  .fontColor(this.selectedSlot === item.slot
                    ? $r('app.color.accent_primary') : $r('app.color.text_primary'))
                if (this.slotLabelOf(item.slot) !== '') {
                  Text(this.slotLabelOf(item.slot))
                    .fontSize(11)
                    .fontColor($r('app.color.accent_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: 160 })
                    .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                    .borderRadius(8)
                    .backgroundColor($r('app.color.item_pressed_background'))
                }
                // 非会员：第 FREE_SLOT_COUNT 个之后的槽位需要会员解锁，打「会员解锁」标记
                if (item.slot >= FREE_SLOT_COUNT && this.memberLocked) {
                  Text($r('app.string.detail_slot_member_tag'))
                    .fontSize(10)
                    .fontColor('#A66A00')
                    .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                    .borderRadius(6)
                    .backgroundColor('#33FFC53D')
                }
                // 当前游戏使用的槽位标记（与选中态一致，切换槽位时随之移动）
                if (this.selectedSlot === item.slot) {
                  Text($r('app.string.detail_slot_in_use'))
                    .fontSize(10)
                    .fontColor(Color.White)
                    .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                    .borderRadius(6)
                    .backgroundColor($r('app.color.accent_primary'))
                }
              }
              .alignItems(VerticalAlign.Center)
              Text(item.info.exists
                ? `${formatSize(item.info.size)} · ${formatTime(item.info.mtime)}`
                : $r('app.string.detail_empty_slot'))
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            }
            .layoutWeight(1)
            .onClick(() => {
              this.selectSlot(item.slot);
            })

            Row({ space: 8 }) {
              Text('✎')
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
                .textAlign(TextAlign.Center)
                .width(30)
                .height(30)
                .borderRadius(15)
                .backgroundColor($r('app.color.page_background'))
                .scale({ x: this.pressedKey === `slotRename${item.slot}` ? 0.92 : 1,
                  y: this.pressedKey === `slotRename${item.slot}` ? 0.92 : 1 })
                .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
                .onTouch((event: TouchEvent) => {
                  this.pressFeedback(event, `slotRename${item.slot}`);
                })
                .onClick(() => {
                  this.openSlotRename(item.slot);
                })
              if (item.info.exists) {
                Text($r('app.string.detail_delete'))
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#D94838')
                  .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                  .borderRadius(12)
                  .backgroundColor('#0DD94838')
                  .scale({ x: this.pressedKey === `delete${item.slot}` ? 0.92 : 1,
                    y: this.pressedKey === `delete${item.slot}` ? 0.92 : 1 })
                  .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
                  .onTouch((event: TouchEvent) => {
                    this.pressFeedback(event, `delete${item.slot}`);
                  })
                  .onClick(() => {
                    this.confirmDeleteSlot(item.slot);
                  })
              }
            }
            .alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .padding({ left: 8, right: 8, top: 11, bottom: 11 })
          // 选中态：整行浅色背景 + 缩略图描边
          .borderRadius(12)
          .backgroundColor(this.selectedSlot === item.slot
            ? $r('app.color.item_pressed_background') : Color.Transparent)
        }, (item: StateSlot) => `${item.slot}-${item.info.exists}-${item.info.mtime}-${this.slotLabelOf(item.slot)}`)
      }
      .width('100%')
      .padding({ left: 20, right: 20, bottom: 30 })
      .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      // 撑满标题行之外的剩余高度（MEDIUM/LARGE detent）：内容超出时可上下滚动
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
  }

  /** 存档槽重命名底部弹窗内容（预填当前标签；确定保存并返回存档列表，取消直接返回） */
  @Builder
  private slotRenameSheetBuilder() {
    Column({ space: 14 }) {
      this.sheetHeader(0)
      TextInput({ text: this.renameInput, placeholder: $r('app.string.detail_slot_rename_placeholder') })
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
        Button($r('app.string.detail_cancel'))
          .fontSize(15)
          .layoutWeight(1)
          .height(44)
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .fontColor($r('app.color.text_secondary'))
          .onClick(() => {
            this.activeSheet = 'saves';
          })
        Button($r('app.string.detail_confirm'))
          .fontSize(15)
          .layoutWeight(1)
          .height(44)
          .borderRadius(12)
          .backgroundColor($r('app.color.accent_primary'))
          .fontColor(Color.White)
          .onClick(() => {
            this.doRenameSlot();
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: 28 })
  }

  /** 当前游戏设置底部弹窗内容（快捷入口「当前游戏设置」点击弹出，沉浸材质） */
  @Builder
  private settingsSheetBuilder() {
    Column() {
      this.sheetHeader(20)
      Scroll() {
      Column() {
        // 屏幕方向
        Row() {
          Column({ space: 2 }) {
            Text($r('app.string.detail_orientation'))
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
            Text($r('app.string.detail_orientation_hint'))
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
            .backgroundColor(this.pressedKey === 'orientation'
              ? $r('app.color.item_pressed_background')
              : $r('app.color.page_background'))
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'orientation');
            })
            .onClick(() => {
              this.cycleOrientation();
            })
        }
        .width('100%')
        .padding({ top: 13, bottom: 13 })
        .border({ width: { bottom: 0.5 }, color: $r('app.color.divider_color') })

        // 虚拟手柄开关
        Row() {
          Column({ space: 2 }) {
            Text($r('app.string.detail_show_pad'))
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
            Text($r('app.string.detail_show_pad_hint'))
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
        .padding({ top: 13, bottom: 13 })
        .border({ width: { bottom: 0.5 }, color: $r('app.color.divider_color') })

        // 摇杆控制方向
        Row() {
          Column({ space: 2 }) {
            Text($r('app.string.detail_stick'))
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
            Text($r('app.string.detail_stick_hint'))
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
        .padding({ top: 13, bottom: 13 })
        .border({ width: { bottom: 0.5 }, color: $r('app.color.divider_color') })

        // 按键位置互换
        Row() {
          Column({ space: 2 }) {
            Text($r('app.string.detail_swap_pad'))
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
            Text($r('app.string.detail_swap_pad_hint'))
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
        .padding({ top: 13, bottom: 13 })
        .border({ width: { bottom: 0.5 }, color: $r('app.color.divider_color') })

        // 自动存读档（退出自动存、启动自动读，默认槽 1）
        Row() {
          Column({ space: 2 }) {
            Text($r('app.string.detail_auto_save'))
              .fontSize(14)
              .fontColor($r('app.color.text_primary'))
            Text($r('app.string.detail_auto_save_hint'))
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
            .backgroundColor(this.pressedKey === 'autosave'
              ? $r('app.color.item_pressed_background')
              : $r('app.color.page_background'))
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'autosave');
            })
            .onClick(() => {
              this.cycleAutoLoadSlot();
            })
        }
        .width('100%')
        .padding({ top: 13, bottom: 13 })
        .border({ width: { bottom: 0.5 }, color: $r('app.color.divider_color') })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 6, bottom: 34 })
      .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%')
  }

  /** 从磁盘重新加载每游戏设置到页面状态（进页与从 Game 页返回时调用，
   *  保证游戏内修改的按键大小/摇杆/画面/横竖屏/帧率显示等设置同步到本页） */
  private loadSettingsIntoState(): void {
    const settings = loadGameSettings(getContext(this).filesDir, this.romName);
    this.showPad = settings.showPad;
    this.autoLoadSlot = settings.autoLoadSlot;
    this.selectedSlot = settings.autoLoadSlot; // 存档弹窗选中态与设置同步
    this.orientationMode = settings.orientation;
    this.swapPad = settings.swapPad;
    this.useStick = settings.useStick;
    this.padScale = settings.padScale;
    this.padOpacity = settings.padOpacity;
    this.screenScale = settings.screenScale;
    this.screenRatio = settings.screenRatio;
    this.showFps = settings.showFps;
    // 横竖屏两份按键偏移（透传保存，避免覆盖丢失）
    this.padCustomized = settings.padCustomized;
    this.offsetsPortrait = settings.offsetsPortrait;
    this.offsetsLandscape = settings.offsetsLandscape;
  }

  /** 从路由参数初始化页面（NavDestination onReady 时调用） */
  private initFromParams(params: GameDetailParam): void {
    this.romPath = params.romPath;
    this.romName = params.romName;
    this.displayName = params.displayName;
    this.coreId = params.coreId;
    // 会员收费组限制状态（进入页面/购买成功/从游戏返回时刷新）
    this.refreshMemberState();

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
    HdsNavDestination() {
      Scroll(this.scroller) {
        Column() {
          // ---------- 头部：亮色渐变背景 + 居中封面/大标题/元信息（官方沉浸光感风格） ----------
          Column({ space: 12 }) {
            // 居中封面（无封面回退首字母色块）
            if (this.thumbPath !== '') {
              Image(this.thumbPath)
                .width(140)
                .height(187)
                .borderRadius(14)
                .objectFit(ImageFit.Cover)
                .clip(true)
                .draggable(false)
                .shadow({ radius: 18, color: '#26000000', offsetY: 8 })
            } else {
              Column() {
                Text(this.displayName.substring(0, 1).toUpperCase())
                  .fontSize(56)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(Color.White)
              }
              .width(140)
              .height(187)
              .borderRadius(14)
              .justifyContent(FlexAlign.Center)
              .linearGradient({
                angle: 160,
                colors: [[$r('app.color.accent_gradient_start'), 0], [$r('app.color.accent_gradient_end'), 1]],
              })
              .shadow({ radius: 18, color: '#26000000', offsetY: 8 })
            }

            // 游戏名（大标题居中，尾部紧跟重命名入口；
            // 渐变头部背景恒为主色亮渐变（不随深色模式变暗），文字固定深色保证深色模式可读）
            Row({ space: 6 }) {
              Text(this.displayName)
                .fontSize(22)
                .fontWeight(FontWeight.Bold)
                .fontColor('#182431')
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .textAlign(TextAlign.Center)
              // 重命名：仅记录展示用备注名（按 ROM 文件名），不改动游戏包
              Text('✎')
                .fontSize(17)
                .fontColor('#6B7280')
                .onClick(() => {
                  this.renameInput = this.displayName;
                this.openSheet('rename');
              })
            }
            .alignItems(VerticalAlign.Bottom)

            // 元信息（居中一行：格式 · 平台 · 大小；固定深色——亮渐变底）
            Text(`${extensionOf(this.romName).toUpperCase()} · ${coreLabelOf(this.coreId)} · ${formatSize(this.fileSize)}`)
              .fontSize(13)
              .fontColor('#6B7280')

            // 快捷入口（白色圆角卡片，参考官方文件管理分类入口样式）：
            // 游戏存档/当前游戏设置点击弹底部弹窗，收藏即时切换，删除走二次确认
            Row({ space: 10 }) {
              this.entryCard('💾', $r('app.string.detail_save_section'), $r('app.color.text_primary'), 'saves', (): void => {
                this.openSheet('saves');
              })
              this.entryCard('⚙️', $r('app.string.detail_settings_section'), $r('app.color.text_primary'), 'settings', (): void => {
                this.openSheet('settings');
              })
              // 收藏（删除入口前）：星标即时切换，收藏态金色高亮
              // （经 favoriteCard @Builder：体内读 this.isFav 保证刷新）
              this.favoriteCard()
              this.entryCard('🗑️', $r('app.string.detail_delete_rom'), $r('app.color.text_primary'), 'deleteRom', (): void => {
                this.confirmDeleteRom();
              })
            }
            .width('100%')
            .margin({ top: 6 })

            // 开始游戏（品牌渐变胶囊主按钮，纯文字）
            Button($r('app.string.detail_start_game'))
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(Color.White)
              .width(220)
              .height(46)
              .borderRadius(23)
              // .linearGradient({
              //   angle: 135,
              //   colors: [[$r('app.color.accent_gradient_start'), 0], [$r('app.color.accent_gradient_end'), 1]],
              // })
              .linearGradient({
                angle: 135,
                colors: [[this.headerMidColor, 0], [this.headerTopColor, 1]],
              })
              .shadow({ radius: 12, color: '#330057D6', offsetY: 4 })
              .margin({ top: 8 })
              .onClick(() => {
                this.startGame();
              })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)
           .padding({ top: 100, bottom: 28, left: 24, right: 24 })
          .linearGradient({
            angle: 180,
            colors: [[this.headerTopColor, 0], [this.headerMidColor, 0.62],
              [$r('app.color.card_background'), 1]],
          })
          // 实验：渐变头部延伸进状态栏区域（非全屏布局下 expandSafeArea 可延伸，
          // 参考项目 HdsNavigation 主页渐变直达屏幕顶端即此机制）
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])

          // ---------- 内容区：白底扁平列表（条目 + 细分隔线，官方风格） ----------
          Column() {
              // ---------- 游戏信息 ----------
              this.sectionHeader($r('app.string.detail_info_section'))
              this.infoRow($r('app.string.detail_file_name'), this.romName)
              this.infoRow($r('app.string.detail_format'), extensionOf(this.romName).toUpperCase())
              this.infoRow($r('app.string.detail_category'), coreLabelOf(this.coreId))
              this.infoRow($r('app.string.detail_size'), formatSize(this.fileSize))
              this.infoRow($r('app.string.detail_mtime'), this.fileMtime > 0 ? formatTime(this.fileMtime) : $r('app.string.detail_unknown'))
              this.infoRow($r('app.string.detail_core'), this.coreId)
              this.infoRow($r('app.string.detail_path'), this.romPath)

            }
            .width('100%')
            .padding({ left: 20, right: 20, top: 8, bottom: 30 })
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .backgroundColor($r('app.color.card_background'))
          .padding({ bottom: 32 })
          // 底部弹窗（bindSheet 同一组件仅支持一个：重命名/游戏存档/存档重命名/当前游戏设置按 activeSheet 分发）
          .bindSheet($$this.sheetVisible, this.sheetContentBuilder(), {
            preferType: SheetType.BOTTOM,
            // 所有底部弹窗都不显示顶部拖动条（一杠）
            dragBar: false,
            // 不使用系统标题栏/关闭按钮（title 不传、showClose=false）：
            // 系统标题栏占位很高且打开期间无法动态刷新（切换弹窗会残留旧标题），
            // 改为各弹窗内容顶部自绘标题行 + 右侧圆形关闭按钮（见 sheetHeader），
            // 会员弹窗则直接用弹层内部大标题 + 自绘关闭按钮，内容可紧贴弹窗顶部
            showClose: false,
            detents: (this.activeSheet === 'saves' || this.activeSheet === 'settings')
              ? [SheetSize.MEDIUM, SheetSize.LARGE] : [SheetSize.FIT_CONTENT],
            // 打开动画完成：打开已真正生效，清除意图（打开动画早期蒙层若未拦截
            // 入口点击，activeSheet 已切换、内容已更新，意图不应残留到下次关闭）
            onAppear: () => {
              this.sheetDesired = false;
            },
            // 所有底部弹窗都禁用下滑关闭（下拉跟手时系统会在关闭/回弹间反复切换，
            // 与状态刷新叠加会造成闪烁），仅右上角关闭按钮/返回键关闭；
            // 会员弹窗另拦截点击遮罩（连续点入口时第二下会落在遮罩上）
            onWillDismiss: (action: DismissSheetAction) => {
              if (action.reason === DismissReason.SLIDE_DOWN) {
                return;
              }
              if (this.activeSheet === 'member'
                && action.reason === DismissReason.TOUCH_OUTSIDE) {
                return;
              }
              action.dismiss();
            },
            // 沉浸光感：底部弹窗沉浸材质（弹窗类为系统支持区域）
            systemMaterial: this.immersiveMaterial,
          })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        // 滚动容器延伸进状态栏区域：静止时头部渐变直达屏幕顶端（滚动后渐变滚出，
        // 状态栏区域露出 Hds 标题栏 GRADIENT_BLUR 渐变模糊层；状态栏恒透明由 onShown 保证）
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
    }
    // HDS 标题栏（UI Design Kit，参考官方 Spatialization 示例）：
    //   返回箭头 + 标题（重命名/收藏入口在内容区：重命名跟随游戏名，收藏为快捷入口卡片）；
    //   GRADIENT_BLUR 滚动渐变模糊 + ADAPTIVE 系统自适应材质，
    //   关闭安全区避让（avoidLayoutSafeArea/enableComponentSafeArea）并配合
    //   ignoreLayoutSafeArea 让内容与模糊层延伸覆盖状态栏区域（一体沉浸）。
    .titleBar({
      content: {
        title: { mainTitle: $r('app.string.detail_page_title') },
      },
      style: {
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: HdsScrollEffectType.GRADIENT_BLUR,
        },
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.ADAPTIVE,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
        },
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false,
    })
    // 绑定内容滚动容器：滚动渐变模糊依赖此绑定生效
    .bindToScrollable([this.scroller])
    // 内容延伸进系统安全区：头部渐变/标题栏模糊层直达屏幕顶端与底部
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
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
      // 详情页状态栏恒透明：静止时露出直达顶端的头部渐变，
      // 滚动后露出 Hds 标题栏 GRADIENT_BLUR 渐变模糊层
      setStatusBarTransparent(getContext(this));
      // 从 Game 页返回后：刷新存档状态（退出游戏会落盘 SRAM），
      // 并重新加载每游戏设置（游戏内面板修改的按键大小/摇杆方向/画面/帧率显示等同步到本页）
      this.refreshMemberState(); // 购买会员返回后同步收费组状态
      if (this.romPath !== '') {
        this.refreshSaves();
        this.loadSettingsIntoState();
      }
    })
    // 不做 onHidden 状态栏恢复：详情页 pop 只回主页（同为透明状态栏沉浸页），
    // 实色恢复会在返回转场期间闪现一条浅灰状态栏（applyStatusBarColor 与
    // 主页透明样式来回切换即闪烁源）；从游戏页返回由 onShown 重设透明
  }
}
