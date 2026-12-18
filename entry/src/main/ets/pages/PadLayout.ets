/*
 * pages/PadLayout.ets —— 按键布局页（Navigation 子页，路由表 name=PadLayout）
 * 职责：全局调整虚拟手柄按键在横屏/竖屏两种界面下的位置布局，
 *      结果写入应用级设置（app_settings.json）的 padOffsetsLandscape/padOffsetsPortrait，
 *      对所有「未在游戏内自定义过按键布局」的游戏生效；游戏内「编辑按键位置」
 *      实际拖动过的游戏会标记 padCustomized，此后使用该游戏自己的布局，不再跟随全局。
 * 交互：横屏/竖屏各一个预览区 —— 按设备真实屏幕等比缩放（所见即游戏内布局比例），
 *      含「游戏画面」示意区；拖动预览中的方向键/摇杆、开始/选择、A/B/X/Y 调整位置，
 *      支持整组/单独两种调整模式；拖动结束自动保存，另有「重置当前布局」一键归位。
 * 坐标：内部全部按真实屏幕坐标（vp）计算与存储（与 Game.ets 公式一致），
 *      仅渲染时乘缩放因子 scaleK，拖拽位移除以 scaleK 还原为真实偏移。
 */

import { display } from '@kit.ArkUI';
import { PadOffsets, defaultPadOffsets } from '../common/GameUtil';
import { loadAppSettings, saveAppSettings } from '../common/AppSettingsUtil';
import { applyStatusBarColor } from '../common/StatusBarUtil';

/** 布局基准常量（与 Game.ets 保持一致，padScale=1） */
const PAD_EDGE: number = 15; // 方向键/ABXY 组贴屏幕左右边缘的边距
const PAD_LAYER_H: number = 170; // 手柄层高度
const PAD_LAYER_BOTTOM_GAP: number = 18; // 横屏手柄层距屏幕底部
const PORTRAIT_VIDEO_TOP: number = 100; // 竖屏画面区距顶部
const PORTRAIT_START_GAP: number = 50; // 竖屏开始/选择区距画面区底部
const ABXY_INNER: number = 160 / 3; // ABXY 菱形内偏移

/** 按压反馈时长（行背景高亮，文字不变色不位移，避免闪烁/跳动） */
const PRESSED_DURATION = 100;

/** PadEditGeom —— 编辑态按键元素几何（真实屏幕坐标系）：默认基准中心 / 半宽半高 / 当前偏移 */
interface PadEditGeom {
  baseX: number;
  baseY: number;
  halfW: number;
  halfH: number;
  ox: number;
  oy: number;
}

/** 路由表 buildMethod（router_map.json → PadLayoutBuilder） */
@Builder
export function PadLayoutBuilder() {
  PadLayoutPage()
}

@ComponentV2
struct PadLayoutPage {
  /** 当前编辑的屏幕方向：'landscape' 横屏 | 'portrait' 竖屏 */
  @Local activeOrientation: string = 'landscape';
  /** 整组位置调整（开：开始/选择、A/B/X/Y 各自整组拖动；关：单个按键单独拖动） */
  @Local groupEditDrag: boolean = true;
  /** 拖动中的按键组（-1 无；拖动者 zIndex 置顶） */
  @Local editDragGroup: number = -1;
  /** 预览区可用区域尺寸（vp，onAreaChange 测量） */
  @Local availW: number = 328;
  @Local availH: number = 520;
  /** 当前方向真实屏幕尺寸（vp，display 获取） */
  @Local realW: number = 780;
  @Local realH: number = 360;
  /** 预览渲染缩放因子（预览尺寸 = 真实尺寸 × scaleK） */
  @Local scaleK: number = 0.4;
  /** 预览区实际尺寸（vp = 真实尺寸 × scaleK） */
  @Local previewW: number = 328;
  @Local previewH: number = 184;
  /** 当前按压的行 key（'' 无按压；驱动行高亮反馈） */
  @Local pressedKey: string = '';
  /** 设备真实屏幕长/短边（vp） */
  private realLongSide: number = 780;
  private realShortSide: number = 360;

  /** 当前方向的 16 个活跃偏移（真实屏幕坐标，驱动预览渲染） */
  @Local padDirDx: number = 0;
  @Local padDirDy: number = 0;
  @Local padStartDx: number = 0;
  @Local padStartDy: number = 0;
  @Local padSelectDx: number = 0;
  @Local padSelectDy: number = 0;
  @Local padADx: number = 0;
  @Local padADy: number = 0;
  @Local padBDx: number = 0;
  @Local padBDy: number = 0;
  @Local padXDx: number = 0;
  @Local padXDy: number = 0;
  @Local padYDx: number = 0;
  @Local padYDy: number = 0;

  /** 竖屏方向的按键偏移存档（全局） */
  private offsetsPortrait: PadOffsets = defaultPadOffsets();
  /** 横屏方向的按键偏移存档（全局） */
  private offsetsLandscape: PadOffsets = defaultPadOffsets();
  /** 应用沙箱 files 目录（持久化用） */
  private filesDir: string = '';
  /** 拖拽：上一次触点屏幕坐标（绝对坐标，免疫组件自身位移） */
  private lastEditX: number = 0;
  private lastEditY: number = 0;
  /** 拖动结束后有待保存的偏移 */
  private hasPendingSave: boolean = false;

  aboutToAppear(): void {
    this.filesDir = getContext(this).filesDir;
    this.refreshRealScreenSize();
    const app = loadAppSettings(this.filesDir);
    this.offsetsLandscape = app.padOffsetsLandscape;
    this.offsetsPortrait = app.padOffsetsPortrait;
    this.applyActiveOffsetsToState();
  }

  /** 离开页面兜底保存（正常路径拖动结束已落盘） */
  aboutToDisappear(): void {
    if (this.hasPendingSave) {
      this.persistLayout();
    }
  }

  /** 读取设备真实屏幕尺寸（vp）：横屏预览取长边为宽，竖屏预览取短边为宽 */
  private refreshRealScreenSize(): void {
    try {
      const disp = display.getDefaultDisplaySync();
      const pxPerVp = disp.densityPixels > 0 ? disp.densityPixels : 3;
      if (disp.width > 0 && disp.height > 0) {
        const w = disp.width / pxPerVp;
        const h = disp.height / pxPerVp;
        this.realLongSide = Math.max(w, h);
        this.realShortSide = Math.min(w, h);
      }
    } catch (error) {
      // 取屏幕失败：沿用主流手机尺寸兜底（780×360）
    }
  }

  /** 是否竖屏预览 */
  private isPortraitPreview(): boolean {
    return this.activeOrientation === 'portrait';
  }

  /** 竖屏画面区高度（真实屏幕 vp）：按 4:3 适配宽度，最高不超过屏幕一半 */
  private portraitVideoH(): number {
    return Math.min(this.realW * 3 / 4, this.realH / 2);
  }

  /** 竖屏画面区底部 y（真实屏幕 vp） */
  private portraitVideoBottomY(): number {
    return PORTRAIT_VIDEO_TOP + this.portraitVideoH();
  }

  /** 手柄层顶部 y（真实屏幕坐标）：竖屏位于开始/选择区之下；横屏贴屏幕底部 */
  private layerTopY(): number {
    return this.isPortraitPreview()
      ? this.portraitVideoBottomY() + PORTRAIT_START_GAP + 47
      : this.realH - PAD_LAYER_BOTTOM_GAP - PAD_LAYER_H;
  }

  /** 开始/选择胶囊中心 y（层内坐标）：竖屏位于画面区下方；横屏居中 */
  private padCenterY(): number {
    return this.isPortraitPreview() ? -47 : 85;
  }

  /** 方向键/摇杆组中心 x（真实屏幕坐标）：左边缘贴边 15vp */
  private dirBaseX(): number {
    return PAD_EDGE + 80;
  }

  /** ABXY 菱形组中心 x（真实屏幕坐标）：右边缘贴边 15vp */
  private abxyBaseX(): number {
    return this.realW - PAD_EDGE - (ABXY_INNER + 26);
  }

  /** 按可用区域与当前方向重算预览尺寸：预览 = 真实屏幕等比缩放（scaleK），
   *  保证预览中按键间距比例与游戏内完全一致（所见即所得）。
   *  横屏模型整体旋转 90° 竖着摆放（参考竖屏布局的样子，充分利用竖长预览区）：
   *  旋转后视觉宽 = realH×k、视觉高 = realW×k，按此适配可用区域 */
  private recalcPreviewSize(): void {
    if (this.isPortraitPreview()) {
      this.realW = this.realShortSide;
      this.realH = this.realLongSide;
    } else {
      this.realW = this.realLongSide;
      this.realH = this.realShortSide;
    }
    let k = this.isPortraitPreview()
      ? Math.min(this.availW / this.realW, this.availH / this.realH)
      : Math.min(this.availW / this.realH, this.availH / this.realW);
    if (k <= 0 || Number.isNaN(k)) {
      k = 0.4;
    }
    this.scaleK = k;
    this.previewW = this.realW * k;
    this.previewH = this.realH * k;
  }

  /** 横屏画面区宽度（真实屏幕 vp）：居中 4:3 示意框 */
  private landscapeVideoW(): number {
    return Math.min(this.realW, this.realH * 4 / 3);
  }

  /** 横屏画面区高度（真实屏幕 vp）：居中 4:3 示意框 */
  private landscapeVideoH(): number {
    return this.landscapeVideoW() * 3 / 4;
  }

  /** 当前方向的偏移存档 */
  private activeOffsets(): PadOffsets {
    return this.isPortraitPreview() ? this.offsetsPortrait : this.offsetsLandscape;
  }

  /** 把 16 个活跃偏移写回当前方向的存档 */
  private syncActiveOffsetsFromState(): void {
    const o = this.activeOffsets();
    o.padDirDx = this.padDirDx;
    o.padDirDy = this.padDirDy;
    o.padStartDx = this.padStartDx;
    o.padStartDy = this.padStartDy;
    o.padSelectDx = this.padSelectDx;
    o.padSelectDy = this.padSelectDy;
    o.padADx = this.padADx;
    o.padADy = this.padADy;
    o.padBDx = this.padBDx;
    o.padBDy = this.padBDy;
    o.padXDx = this.padXDx;
    o.padXDy = this.padXDy;
    o.padYDx = this.padYDx;
    o.padYDy = this.padYDy;
  }

  /** 把当前方向存档的偏移应用到 16 个活跃字段 */
  private applyActiveOffsetsToState(): void {
    const o = this.activeOffsets();
    this.padDirDx = o.padDirDx;
    this.padDirDy = o.padDirDy;
    this.padStartDx = o.padStartDx;
    this.padStartDy = o.padStartDy;
    this.padSelectDx = o.padSelectDx;
    this.padSelectDy = o.padSelectDy;
    this.padADx = o.padADx;
    this.padADy = o.padADy;
    this.padBDx = o.padBDx;
    this.padBDy = o.padBDy;
    this.padXDx = o.padXDx;
    this.padXDy = o.padXDy;
    this.padYDx = o.padYDx;
    this.padYDy = o.padYDy;
  }

  /** 开始/选择胶囊中心 y（真实屏幕坐标）：竖屏位于画面区下方；
   *  横屏位于帧率显示底边与方向键组顶边之间的中点 */
  private startSelectY(isStart: boolean): number {
    if (this.isPortraitPreview()) {
      return this.layerTopY() + this.padCenterY() + (isStart ? -20 : 20); // 15+5：边缘间距 10vp
    }
    const dirTop = this.layerTopY() + 5; // 方向键组顶部（与 Game.ets 保持一致）
    const frameBottom = 53; // 顶栏帧率胶囊底边（与 Game.ets 一致）
    return (dirTop + frameBottom) * 0.5;
  }

  /** 开始/选择中心 x（真实屏幕坐标）：竖屏居中；
   *  横屏并排于方向键中心两侧，两个胶囊之间留 20vp 间距 */
  private startSelectX(isStart: boolean): number {
    if (this.isPortraitPreview()) {
      return this.realW * 0.5;
    }
    const offset = 28 + 5; // 半宽 28 + 半间距 5（边缘间距 10vp，与 Game.ets 一致）
    return this.dirBaseX() + (isStart ? -offset : offset);
  }

  /** 计算某按键元素的编辑几何（真实屏幕坐标；group: 0=方向键 1=开始 2=选择 3=A 4=B 5=X 6=Y） */
  private editElemGeom(group: number): PadEditGeom {
    const topY = this.layerTopY();
    const midY = topY + 85;
    let baseX = 0.5 * this.realW;
    let baseY = midY;
    let halfW = 26;
    let halfH = 26;
    let ox = 0;
    let oy = 0;
    switch (group) {
      case 0: // 方向键组
        baseX = this.dirBaseX();
        halfW = 80;
        halfH = 80;
        ox = this.padDirDx;
        oy = this.padDirDy;
        break;
      case 1: // 开始
        baseX = this.startSelectX(true);
        baseY = this.startSelectY(true);
        halfW = 28;
        halfH = 15;
        ox = this.padStartDx;
        oy = this.padStartDy;
        break;
      case 2: // 选择
        baseX = this.startSelectX(false);
        baseY = this.startSelectY(false);
        halfW = 28;
        halfH = 15;
        ox = this.padSelectDx;
        oy = this.padSelectDy;
        break;
      case 3: // A（菱形右侧）
        baseX = this.abxyBaseX() + ABXY_INNER;
        ox = this.padADx;
        oy = this.padADy;
        break;
      case 4: // B（菱形下方）
        baseX = this.abxyBaseX();
        baseY = midY + ABXY_INNER;
        ox = this.padBDx;
        oy = this.padBDy;
        break;
      case 5: // X（菱形上方）
        baseX = this.abxyBaseX();
        baseY = midY - ABXY_INNER;
        ox = this.padXDx;
        oy = this.padXDy;
        break;
      default: // Y（菱形左侧）
        baseX = this.abxyBaseX() - ABXY_INNER;
        ox = this.padYDx;
        oy = this.padYDy;
        break;
    }
    const geom: PadEditGeom = {
      baseX: baseX,
      baseY: baseY,
      halfW: halfW,
      halfH: halfH,
      ox: ox,
      oy: oy,
    };
    return geom;
  }

  /** 直接写入某按键元素的用户偏移（group 同 editElemGeom） */
  private applyRawOffset(group: number, nx: number, ny: number): void {
    switch (group) {
      case 0:
        this.padDirDx = nx;
        this.padDirDy = ny;
        break;
      case 1:
        this.padStartDx = nx;
        this.padStartDy = ny;
        break;
      case 2:
        this.padSelectDx = nx;
        this.padSelectDy = ny;
        break;
      case 3:
        this.padADx = nx;
        this.padADy = ny;
        break;
      case 4:
        this.padBDx = nx;
        this.padBDy = ny;
        break;
      case 5:
        this.padXDx = nx;
        this.padXDy = ny;
        break;
      default:
        this.padYDx = nx;
        this.padYDy = ny;
        break;
    }
  }

  /** 整组编辑：对组内所有元素允许的位移取交集，统一移动（保持组内相对布局） */
  private applyGroupEditDelta(members: number[], dx: number, dy: number): void {
    let ndx = dx;
    let ndy = dy;
    for (let i = 0; i < members.length; i++) {
      const g = this.editElemGeom(members[i]);
      const dxMin = g.halfW - g.baseX - g.ox;
      const dxMax = this.realW - g.halfW - g.baseX - g.ox;
      const dyMin = g.halfH - g.baseY - g.oy;
      const dyMax = this.realH - g.halfH - g.baseY - g.oy;
      if (ndx < dxMin) {
        ndx = dxMin;
      }
      if (ndx > dxMax) {
        ndx = dxMax;
      }
      if (ndy < dyMin) {
        ndy = dyMin;
      }
      if (ndy > dyMax) {
        ndy = dyMax;
      }
    }
    for (let i = 0; i < members.length; i++) {
      const g = this.editElemGeom(members[i]);
      this.applyRawOffset(members[i], g.ox + ndx, g.oy + ndy);
    }
  }

  /** 把拖拽位移应用到指定按键元素；以真实屏幕为界钳制：元素完整保留在屏幕内 */
  private applyEditDelta(group: number, dx: number, dy: number): void {
    if (this.groupEditDrag) {
      if (group === 1 || group === 2) {
        this.applyGroupEditDelta([1, 2], dx, dy); // 开始/选择整组
        return;
      }
      if (group >= 3 && group <= 6) {
        this.applyGroupEditDelta([3, 4, 5, 6], dx, dy); // A/B/X/Y 整组
        return;
      }
    }
    const g = this.editElemGeom(group);
    let cx = g.baseX + g.ox + dx;
    let cy = g.baseY + g.oy + dy;
    if (cx < g.halfW) {
      cx = g.halfW;
    }
    if (cx > this.realW - g.halfW) {
      cx = this.realW - g.halfW;
    }
    if (cy < g.halfH) {
      cy = g.halfH;
    }
    if (cy > this.realH - g.halfH) {
      cy = this.realH - g.halfH;
    }
    this.applyRawOffset(group, cx - g.baseX, cy - g.baseY);
  }

  /** 拖动中的元素是否需要置顶显示（整组模式下同组成员一起置顶） */
  private isEditTop(group: number): boolean {
    if (this.editDragGroup < 0) {
      return false;
    }
    if (this.editDragGroup === group) {
      return true;
    }
    if (!this.groupEditDrag) {
      return false;
    }
    if ((group === 1 || group === 2) && (this.editDragGroup === 1 || this.editDragGroup === 2)) {
      return true; // 开始/选择同组
    }
    if (group >= 3 && group <= 6 && this.editDragGroup >= 3 && this.editDragGroup <= 6) {
      return true; // A/B/X/Y 同组
    }
    return false;
  }

  /** 模型整体旋转角：横屏模型旋转 90° 竖着摆放（参考竖屏布局样子），竖屏不旋转 */
  private previewAngle(): number {
    return this.isPortraitPreview() ? 0 : 90;
  }

  /** 编辑态触摸：按下记录屏幕坐标并置顶被拖元素，移动按位移增量（÷scaleK 还原为真实偏移）
   *  更新偏移，抬起恢复层级并保存；横屏模型整体旋转 90° 竖放，屏幕位移先映射回模型坐标
   *  （模型 +x → 屏幕 +y，模型 +y → 屏幕 -x，即 model dx = dy、model dy = -dx） */
  private handleEditTouch(event: TouchEvent, group: number): void {
    if (event.touches.length === 0) {
      return;
    }
    const touch = event.touches[0];
    if (event.type === TouchType.Down) {
      this.lastEditX = touch.screenX;
      this.lastEditY = touch.screenY;
      this.editDragGroup = group;
      return;
    }
    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.editDragGroup = -1;
      if (this.hasPendingSave) {
        this.persistLayout();
        this.getUIContext().getPromptAction().showToast({ message: $r('app.string.pad_saved_toast') });
      }
      return;
    }
    if (event.type !== TouchType.Move) {
      return;
    }
    let dx = (touch.screenX - this.lastEditX) / this.scaleK;
    let dy = (touch.screenY - this.lastEditY) / this.scaleK;
    if (!this.isPortraitPreview()) {
      // 横屏模型竖放：把屏幕位移映射回模型坐标系
      const mapped = dy;
      dy = -dx;
      dx = mapped;
    }
    this.lastEditX = touch.screenX;
    this.lastEditY = touch.screenY;
    this.applyEditDelta(group, dx, dy);
    this.hasPendingSave = true;
  }

  /** 切换编辑方向：先同步当前方向偏移，再应用新方向布局并重算预览尺寸 */
  private switchOrientation(orientation: string): void {
    if (orientation === this.activeOrientation) {
      return;
    }
    this.syncActiveOffsetsFromState();
    if (this.hasPendingSave) {
      this.persistLayout(); // 未落盘的拖动结果先保存
    }
    this.activeOrientation = orientation;
    this.recalcPreviewSize();
    this.applyActiveOffsetsToState();
  }

  /** 重置当前方向的按键布局（一键归位）并立即保存 */
  private resetCurrentLayout(): void {
    this.editDragGroup = -1;
    if (this.isPortraitPreview()) {
      this.offsetsPortrait = defaultPadOffsets();
    } else {
      this.offsetsLandscape = defaultPadOffsets();
    }
    this.applyActiveOffsetsToState();
    this.persistLayout();
    this.getUIContext().getPromptAction().showToast({
      message: this.isPortraitPreview() ? $r('app.string.pad_reset_portrait_toast')
        : $r('app.string.pad_reset_landscape_toast'),
    });
  }

  /** 把横竖屏两份按键布局写入全局应用设置（先同步当前方向活跃偏移） */
  private persistLayout(): void {
    this.syncActiveOffsetsFromState();
    const app = loadAppSettings(this.filesDir);
    app.padOffsetsLandscape = this.offsetsLandscape;
    app.padOffsetsPortrait = this.offsetsPortrait;
    saveAppSettings(this.filesDir, app);
    this.hasPendingSave = false;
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
      Column() {
        // ---------- 说明 ----------
        Text($r('app.string.pad_hint'))
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ bottom: 10 })

        // ---------- 方向切换（横屏布局 / 竖屏布局） ----------
        Row({ space: 8 }) {
          Text($r('app.string.pad_landscape'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.activeOrientation === 'landscape' ? Color.White : $r('app.color.text_secondary'))
            .padding({ left: 18, right: 18, top: 8, bottom: 8 })
            .borderRadius(18)
            .backgroundColor(this.activeOrientation === 'landscape'
              ? $r('app.color.accent_primary') : $r('app.color.divider_color'))
            .scale({ x: this.pressedKey === 'tabLandscape' ? 0.95 : 1, y: this.pressedKey === 'tabLandscape' ? 0.95 : 1 })
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'tabLandscape');
            })
            .onClick(() => {
              this.switchOrientation('landscape');
            })
          Text($r('app.string.pad_portrait'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.activeOrientation === 'portrait' ? Color.White : $r('app.color.text_secondary'))
            .padding({ left: 18, right: 18, top: 8, bottom: 8 })
            .borderRadius(18)
            .backgroundColor(this.activeOrientation === 'portrait'
              ? $r('app.color.accent_primary') : $r('app.color.divider_color'))
            .scale({ x: this.pressedKey === 'tabPortrait' ? 0.95 : 1, y: this.pressedKey === 'tabPortrait' ? 0.95 : 1 })
            .animation({ duration: PRESSED_DURATION, curve: Curve.FastOutSlowIn })
            .onTouch((event: TouchEvent) => {
              this.pressFeedback(event, 'tabPortrait');
            })
            .onClick(() => {
              this.switchOrientation('portrait');
            })
          Blank()
          Row({ space: 6 }) {
            Text($r('app.string.pad_group_edit'))
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
            Toggle({ type: ToggleType.Switch, isOn: this.groupEditDrag })
              .selectedColor($r('app.color.accent_primary'))
              .onChange((isOn: boolean) => {
                this.groupEditDrag = isOn;
              })
          }
        }
        .width('100%')
        .margin({ bottom: 10 })

        // ---------- 预览区（真实屏幕等比缩放，居中） ----------
        Stack() {
          Stack() {
            // 横屏：画面区示意（居中 4:3 框，手柄悬浮其上，与游戏页横屏一致）
            if (!this.isPortraitPreview()) {
              Column() {
                Text($r('app.string.pad_game_screen'))
                  .fontSize(10)
                  .fontColor('rgba(255,255,255,0.35)')
              }
              .width(this.landscapeVideoW() * this.scaleK)
              .height(this.landscapeVideoH() * this.scaleK)
              .justifyContent(FlexAlign.Center)
              .backgroundColor('rgba(255,255,255,0.06)')
              .border({ width: 1, color: 'rgba(255,255,255,0.18)' })
              .borderRadius(8)
            }

            // 竖屏：画面区示意（顶部 4:3 黑块）
            if (this.isPortraitPreview()) {
              Column() {
                Text($r('app.string.pad_game_screen'))
                  .fontSize(10)
                  .fontColor('rgba(255,255,255,0.35)')
              }
              .width('100%')
              .height(this.portraitVideoH() * this.scaleK)
              .justifyContent(FlexAlign.Center)
              .backgroundColor('rgba(255,255,255,0.06)')
              .border({ width: 1, color: 'rgba(255,255,255,0.18)' })
              .borderRadius(8)
              .position({ x: 0, y: PORTRAIT_VIDEO_TOP * this.scaleK })
            }

            // —— 方向键/摇杆组（整组拖动） ——
            Stack() {
              Text('✥')
                .fontSize(12)
                .fontColor('rgba(255,255,255,0.35)')
            }
            .width(150 * this.scaleK)
            .height(150 * this.scaleK)
            .borderRadius(75 * this.scaleK)
            .backgroundColor('rgba(255,255,255,0.10)')
            .border({ width: 2, color: '#FFD54F' })
            .position({ x: this.dirBaseX() * this.scaleK, y: (this.layerTopY() + 85) * this.scaleK })
            .markAnchor({ x: 75 * this.scaleK, y: 75 * this.scaleK })
            .translate({ x: this.padDirDx * this.scaleK, y: this.padDirDy * this.scaleK })
            .zIndex(this.isEditTop(0) ? 100 : 1)
            .onTouch((event: TouchEvent) => {
              this.handleEditTouch(event, 0);
            })

            // —— 开始（胶囊形，可拖动） ——
            Stack() {
              Text($r('app.string.pad_button_start'))
                .fontSize(9)
                .fontColor(Color.White)
            }
            .width(56 * this.scaleK)
            .height(30 * this.scaleK)
            .borderRadius(12 * this.scaleK)
            .backgroundColor('rgba(255,255,255,0.18)')
            .border({ width: 1, color: '#FFD54F' })
            .position({ x: this.startSelectX(true) * this.scaleK,
              y: this.startSelectY(true) * this.scaleK })
            .markAnchor({ x: 28 * this.scaleK, y: 15 * this.scaleK })
            .translate({ x: this.padStartDx * this.scaleK, y: this.padStartDy * this.scaleK })
            .zIndex(this.isEditTop(1) ? 100 : 1)
            .onTouch((event: TouchEvent) => {
              this.handleEditTouch(event, 1);
            })

            // —— 选择（胶囊形，可拖动） ——
            Stack() {
              Text($r('app.string.pad_button_select'))
                .fontSize(9)
                .fontColor(Color.White)
            }
            .width(56 * this.scaleK)
            .height(30 * this.scaleK)
            .borderRadius(12 * this.scaleK)
            .backgroundColor('rgba(255,255,255,0.18)')
            .border({ width: 1, color: '#FFD54F' })
            .position({ x: this.startSelectX(false) * this.scaleK,
              y: this.startSelectY(false) * this.scaleK })
            .markAnchor({ x: 28 * this.scaleK, y: 15 * this.scaleK })
            .translate({ x: this.padSelectDx * this.scaleK, y: this.padSelectDy * this.scaleK })
            .zIndex(this.isEditTop(2) ? 100 : 1)
            .onTouch((event: TouchEvent) => {
              this.handleEditTouch(event, 2);
            })

            // —— ABXY 菱形（X 上 / Y 左 / A 右 / B 下，可拖动） ——
            Text('X')
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
              .textAlign(TextAlign.Center)
              .width(52 * this.scaleK)
              .height(52 * this.scaleK)
              .borderRadius(26 * this.scaleK)
              .backgroundColor('rgba(255,255,255,0.18)')
              .border({ width: 2, color: '#FFD54F' })
              .position({ x: this.abxyBaseX() * this.scaleK,
                y: (this.layerTopY() + 85 - ABXY_INNER) * this.scaleK })
              .markAnchor({ x: 26 * this.scaleK, y: 26 * this.scaleK })
              .translate({ x: this.padXDx * this.scaleK, y: this.padXDy * this.scaleK })
              .zIndex(this.isEditTop(5) ? 100 : 1)
              .onTouch((event: TouchEvent) => {
                this.handleEditTouch(event, 5);
              })

            Text('Y')
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
              .textAlign(TextAlign.Center)
              .width(52 * this.scaleK)
              .height(52 * this.scaleK)
              .borderRadius(26 * this.scaleK)
              .backgroundColor('rgba(255,255,255,0.18)')
              .border({ width: 2, color: '#FFD54F' })
              .position({ x: (this.abxyBaseX() - ABXY_INNER) * this.scaleK,
                y: (this.layerTopY() + 85) * this.scaleK })
              .markAnchor({ x: 26 * this.scaleK, y: 26 * this.scaleK })
              .translate({ x: this.padYDx * this.scaleK, y: this.padYDy * this.scaleK })
              .zIndex(this.isEditTop(6) ? 100 : 1)
              .onTouch((event: TouchEvent) => {
                this.handleEditTouch(event, 6);
              })

            Text('A')
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
              .textAlign(TextAlign.Center)
              .width(52 * this.scaleK)
              .height(52 * this.scaleK)
              .borderRadius(26 * this.scaleK)
              .backgroundColor('rgba(255,255,255,0.18)')
              .border({ width: 2, color: '#FFD54F' })
              .position({ x: (this.abxyBaseX() + ABXY_INNER) * this.scaleK,
                y: (this.layerTopY() + 85) * this.scaleK })
              .markAnchor({ x: 26 * this.scaleK, y: 26 * this.scaleK })
              .translate({ x: this.padADx * this.scaleK, y: this.padADy * this.scaleK })
              .zIndex(this.isEditTop(3) ? 100 : 1)
              .onTouch((event: TouchEvent) => {
                this.handleEditTouch(event, 3);
              })

            Text('B')
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
              .textAlign(TextAlign.Center)
              .width(52 * this.scaleK)
              .height(52 * this.scaleK)
              .borderRadius(26 * this.scaleK)
              .backgroundColor('rgba(255,255,255,0.18)')
              .border({ width: 2, color: '#FFD54F' })
              .position({ x: this.abxyBaseX() * this.scaleK,
                y: (this.layerTopY() + 85 + ABXY_INNER) * this.scaleK })
              .markAnchor({ x: 26 * this.scaleK, y: 26 * this.scaleK })
              .translate({ x: this.padBDx * this.scaleK, y: this.padBDy * this.scaleK })
              .zIndex(this.isEditTop(4) ? 100 : 1)
              .onTouch((event: TouchEvent) => {
                this.handleEditTouch(event, 4);
              })
          }
          .width(this.previewW)
          .height(this.previewH)
          .borderRadius(16)
          .backgroundColor('#1C1C1E')
          .clip(true)
          .rotate({ angle: this.previewAngle() }) // 横屏模型旋转 90° 竖着摆放（参考竖屏布局样子）
        }
        .width('100%')
        .layoutWeight(1)
        .alignContent(Alignment.Center)
        .onAreaChange((_oldArea: Area, newArea: Area) => {
          this.availW = Number(newArea.width);
          this.availH = Number(newArea.height);
          this.recalcPreviewSize();
        })

        // ---------- 操作：重置当前布局 ----------
        Button($r('app.string.pad_reset_button'))
          .fontSize(14)
          .width('100%')
          .height(40)
          .margin({ top: 12 })
          .borderRadius(12)
          .backgroundColor($r('app.color.divider_color'))
          .fontColor($r('app.color.text_primary'))
          .onClick(() => {
            this.resetCurrentLayout();
          })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 20 })
    }
    .title($r('app.string.pad_title'))
    .backgroundColor($r('app.color.page_background'))
    // 进入时恢复不透明状态栏（与页面底色一致），避免继承沉浸页签的透明状态栏
    .onShown(() => {
      applyStatusBarColor(getContext(this));
    })
  }
}
