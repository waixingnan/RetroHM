/*
 * pages/Game.ets —— 游戏运行页
 * 职责：
 *   1. 携带 ROM 路径与核心标识进入，完成 init→loadCore→loadRom→start 启动链路；
 *   2. XComponent(surface) 承载原生渲染画面（libraryname 指向 retrohost 模块），
 *      沉浸式全屏（隐藏状态栏/导航条）+ 默认横屏；
 *   3. 按每游戏设置生效：虚拟手柄显隐、摇杆/十字键、左右互换、按键大小与透明度、
 *      按键位置（方向键组、开始/选择、A/B/X/Y 单独拖拽自定义）、
 *      画面大小与比例（原生层实时缩放）、启动后自动读档；
 *   4. 右侧悬浮「⚙」打开滑入式设置面板：即时存档、读档、屏幕与画面、编辑按键、操作；
 *   5. 触摸按键/摇杆合成 libretro 手柄位掩码实时下发原生层；
 *   6. 退出时落盘 SRAM 并恢复系统栏与方向。
 */

import retrohost from 'libretrohost.so';
import { display, router, window } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { vibrator } from '@kit.SensorServiceKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  GameSettingsData,
  PadOffsets,
  defaultPadOffsets,
  loadGameSettings,
  saveBaseName,
  saveGameSettings,
} from '../common/GameUtil';
import { loadAppSettings, saveAppSettings, screenFilterIdOf } from '../common/AppSettingsUtil';

/** libretro 手柄按键位定义（与 libretro.h JOYPAD id 一致） */
const PAD_B: number = 1 << 0;
const PAD_Y: number = 1 << 1;
const PAD_SELECT: number = 1 << 2;
const PAD_START: number = 1 << 3;
const PAD_UP: number = 1 << 4;
const PAD_DOWN: number = 1 << 5;
const PAD_LEFT: number = 1 << 6;
const PAD_RIGHT: number = 1 << 7;
const PAD_A: number = 1 << 8;
const PAD_X: number = 1 << 9;

/** 方向位掩码（摇杆接管这 4 位） */
const DIR_BITS: number = PAD_UP | PAD_DOWN | PAD_LEFT | PAD_RIGHT;

/** RatioOption —— 画面比例选项 */
interface RatioOption {
  label: string; // 显示名
  value: string; // 设置值
}

/** 画面比例选项（设置面板「屏幕与画面」） */
const RATIO_OPTIONS: RatioOption[] = [
  { label: '适配', value: 'fit' },
  { label: '4:3', value: '43' },
  { label: '16:9', value: '169' },
  { label: '拉伸', value: 'stretch' },
];

/** 两位数字补零（存档时间显示用） */
function twoDigits(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

/** 即时存档时间格式化（MM-dd HH:mm；入参为秒级时间戳） */
function formatSlotTime(sec: number): string {
  const d = new Date(sec * 1000);
  return `${twoDigits(d.getMonth() + 1)}-${twoDigits(d.getDate())} ${twoDigits(d.getHours())}:${twoDigits(d.getMinutes())}`;
}

/** 画面比例设置值 → 原生渲染层比例模式（0 等比 / 1 4:3 / 2 16:9 / 3 拉伸） */
function ratioModeOf(value: string): number {
  switch (value) {
    case '43':
      return 1;
    case '169':
      return 2;
    case 'stretch':
      return 3;
    default:
      return 0;
  }
}

/** 按键震动反馈档位 → 震动时长（ms）；未设置档位返回 0（不震动） */
function vibrationDurationOf(level: string): number {
  switch (level) {
    case 'high':
      return 40;
    case 'mid':
      return 22;
    case 'low':
      return 12;
    default:
      return 0;
  }
}

/** RouterParam —— Game 页路由参数模型 */
interface RouterParam {
  romPath: string;
  romName: string;
  coreId: string;
}

/** 编辑态按键元素几何（屏幕坐标系）：默认基准中心 / 半宽半高 / 当前用户偏移 */
interface EditElemGeom {
  baseX: number;
  baseY: number;
  halfW: number;
  halfH: number;
  ox: number;
  oy: number;
}

/** 竖屏布局常量（vp）：画面区距应用顶部 / 开始选择距画面区底部 */
const PORTRAIT_VIDEO_TOP: number = 100;
const PORTRAIT_START_GAP: number = 50;

/**
 * PadButton —— 虚拟手柄按键（触摸圆形按钮）。
 * 按下/抬起通过 @Event 回调上报，由父组件合成位掩码；
 * 编辑模式（editable=true）下触摸转为拖拽回调，用于单独调整位置。
 */
@ComponentV2
struct PadButton {
  /** 按钮显示文字（A/B/X/Y/方向箭头等） */
  @Param labelText: string = '';
  /** 按钮直径（vp） */
  @Param buttonDiameter: number = 56;
  /** 编辑模式：触摸用于拖拽而非输入 */
  @Param editable: boolean = false;
  /** 触摸回调：down=true 按下，false 抬起/取消 */
  @Event onButtonTouch: (down: boolean) => void = (down: boolean) => {};
  /** 编辑模式拖拽回调（接管触摸） */
  @Event onDragTouch: (event: TouchEvent) => void = (event: TouchEvent) => {};
  /** 按下反馈：按下时缩小 + 提亮背景/描边 */
  @Local pressed: boolean = false;

  build() {
    Text(this.labelText)
      .fontSize(18)
      .fontWeight(FontWeight.Bold)
      .fontColor(Color.White)
      .textAlign(TextAlign.Center)
      .width(this.buttonDiameter)
      .height(this.buttonDiameter)
      .borderRadius(this.buttonDiameter / 2)
      .backgroundColor(this.pressed ? 'rgba(255,255,255,0.45)' : 'rgba(255,255,255,0.18)')
      .border({
        width: this.editable ? 2 : 1,
        color: this.editable ? '#FFD54F' : (this.pressed ? 'rgba(255,255,255,0.9)' : 'rgba(255,255,255,0.35)'),
      })
      .scale({ x: this.pressed ? 0.88 : 1, y: this.pressed ? 0.88 : 1 })
      .animation({ duration: 80, curve: Curve.FastOutSlowIn })
      .onTouch((event: TouchEvent) => {
        if (this.editable) {
          this.onDragTouch(event);
          return;
        }
        if (event.type === TouchType.Down) {
          this.pressed = true;
          this.onButtonTouch(true);
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          this.pressed = false;
          this.onButtonTouch(false); // 取消也要抬起，防止按键卡死
        }
      })
  }
}

/**
 * Joystick —— 虚拟摇杆（拖动控制 8 方向，替代十字方向键）。
 * 通过 @Event onDirection 回调上报方向位掩码；松手自动回中并清零。
 */
@ComponentV2
struct Joystick {
  /** 底盘直径（vp） */
  @Param stickSize: number = 150;
  /** 摇杆头直径（vp） */
  @Param knobSize: number = 60;
  /** 方向回调：上报 UP/DOWN/LEFT/RIGHT 组合位掩码（0 = 回中） */
  @Event onDirection: (mask: number) => void = (mask: number) => {};

  /** 摇杆头偏移（驱动渲染） */
  @Local knobDx: number = 0;
  @Local knobDy: number = 0;

  /** 根据拖动偏移更新摇杆头位置并判定方向 */
  private updateKnob(offsetX: number, offsetY: number): void {
    const maxR = (this.stickSize - this.knobSize) / 2;
    let dx = offsetX;
    let dy = offsetY;
    const len = Math.sqrt(dx * dx + dy * dy);
    if (len > maxR) {
      dx = dx / len * maxR;
      dy = dy / len * maxR;
    }
    this.knobDx = dx;
    this.knobDy = dy;
    // 8 方向判定：总位移超过 30% 行程生效，单轴阈值 40% 行程
    let mask = 0;
    if (len > maxR * 0.3) {
      if (dx > maxR * 0.4) {
        mask |= PAD_RIGHT;
      }
      if (dx < -maxR * 0.4) {
        mask |= PAD_LEFT;
      }
      if (dy > maxR * 0.4) {
        mask |= PAD_DOWN;
      }
      if (dy < -maxR * 0.4) {
        mask |= PAD_UP;
      }
    }
    this.onDirection(mask);
  }

  build() {
    Stack() {
      // 底盘
      Column() {
        Text('✥')
          .fontSize(20)
          .fontColor('rgba(255,255,255,0.35)')
      }
      .width(this.stickSize)
      .height(this.stickSize)
      .borderRadius(this.stickSize / 2)
      .justifyContent(FlexAlign.Center)
      .backgroundColor('rgba(255,255,255,0.10)')
      .border({ width: 1, color: 'rgba(255,255,255,0.25)' })

      // 摇杆头（跟随拖动）
      Column() {
      }
      .width(this.knobSize)
      .height(this.knobSize)
      .borderRadius(this.knobSize / 2)
      .backgroundColor('rgba(255,255,255,0.32)')
      .border({ width: 1, color: 'rgba(255,255,255,0.5)' })
      .position({
        x: (this.stickSize - this.knobSize) / 2 + this.knobDx,
        y: (this.stickSize - this.knobSize) / 2 + this.knobDy,
      })
    }
    .width(this.stickSize)
    .height(this.stickSize)
    .gesture(PanGesture({ fingers: 1, distance: 0 })
      .onActionUpdate((event: GestureEvent) => {
        this.updateKnob(event.offsetX, event.offsetY);
      })
      .onActionEnd(() => {
        this.knobDx = 0;
        this.knobDy = 0;
        this.onDirection(0); // 松手回中，清方向
      })
      .onActionCancel(() => {
        this.knobDx = 0;
        this.knobDy = 0;
        this.onDirection(0);
      }))
  }
}

@Entry
@ComponentV2
struct Game {
  /** 当前运行的 ROM 路径（非响应式：仅启动链路使用） */
  private romPath: string = '';
  /** 核心标识 */
  private coreId: string = '';
  /** 手柄位掩码（非响应式：直接下发原生层，不驱动 UI 刷新） */
  private inputMask: number = 0;
  /** 摇杆方向位掩码（非响应式） */
  private joyMask: number = 0;
  /** 按键震动反馈档位（来自应用设置；'high'/'mid'/'low'） */
  private vibLevel: string = 'mid';
  /** 按键震动反馈总开关（来自应用设置；关闭时不震动） */
  private vibEnabled: boolean = true;

  /** 顶栏展示的 ROM 文件名 */
  @Local romTitle: string = '';
  /** 暂停状态（驱动暂停遮罩层） */
  @Local paused: boolean = false;
  /** 启动失败提示文案（非空时显示错误层） */
  @Local loadError: string = '';
  /** 是否显示虚拟手柄（来自每游戏设置） */
  @Local showPad: boolean = true;
  /** 方向键与 ABXY 左右互换（来自每游戏设置） */
  @Local swapPad: boolean = false;
  /** 使用摇杆替代十字方向键（来自每游戏设置） */
  @Local useStick: boolean = true;
  /** 按键大小缩放（来自每游戏设置） */
  @Local padScale: number = 1.0;
  /** 按键透明度（来自每游戏设置） */
  @Local padOpacity: number = 1.0;
  /** 按键编辑模式：单独拖动各按键调整位置 */
  @Local editMode: boolean = false;
  /** 开始/选择按下反馈（按下时缩小 + 提亮背景） */
  @Local padStartPressed: boolean = false;
  @Local padSelectPressed: boolean = false;
  /** 编辑态正在拖动的按键组（-1 无；拖动者 zIndex 置顶） */
  @Local editDragGroup: number = -1;
  /** 整组位置调整（开：开始/选择、A/B/X/Y 各自整组拖动；关：单个按键单独拖动） */
  @Local groupEditDrag: boolean = true;

  /** 右侧设置面板显隐 */
  @Local showSettingsPanel: boolean = false;

  /** 屏幕与画面设置（原生层实时生效） */
  @Local screenScale: number = 1.0;   // 画面大小（0.6-1.5，1.0=适配）
  @Local screenRatio: string = 'fit'; // 画面比例（fit/43/169/stretch）

  /** 按键元素位置偏移（编辑模式单独拖拽，随设置持久化）：
   *  方向键组 / 开始 / 选择 / A / B / X / Y。
   *  以下 16 个 @Local 为「当前方向」的活跃偏移（驱动布局渲染）；
   *  横竖屏各自的持久化数据见 offsetsPortrait / offsetsLandscape，互不影响 */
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

  /** 竖屏方向的按键偏移存档 */
  private offsetsPortrait: PadOffsets = defaultPadOffsets();
  /** 横屏方向的按键偏移存档 */
  private offsetsLandscape: PadOffsets = defaultPadOffsets();

  /** 编辑态拖拽：上一次触点屏幕坐标（绝对坐标，免疫组件自身位移） */
  private lastEditScreenX: number = 0;
  private lastEditScreenY: number = 0;
  /** windowSizeChange 监听只注册一次 */
  private sizeListenerBound: boolean = false;

  /** 拖动调节中的滑杆（0 无 / 1 画面大小 / 2 按键大小 / 3 透明度）：
   *  拖动期间隐藏面板背景与其它元素，便于实时预览游戏画面与手柄 */
  @Local adjustKind: number = 0;

  /** 屏幕尺寸（vp，进页/进入编辑模式时刷新）：按键贴边定位与拖拽钳制使用；
   *  @Local 保证窗口尺寸异步刷新后布局跟随重算 */
  @Local screenW: number = 1000;
  @Local screenH: number = 500;

  /** 启动后自动读档槽位（-1 关闭；来自每游戏设置，默认 0=槽 1）；
   *  退出时也自动存档到该槽位 */
  private autoLoadSlot: number = 0;
  /** 屏幕方向（来自每游戏设置；auto=默认横屏）；@Local 保证切换按钮文案跟随刷新 */
  @Local orientationMode: string = 'auto';

  /** 当前进度对应槽位（最近一次成功读/存档的槽位；-1 表示尚无） */
  @Local activeSlot: number = -1;
  /** 各槽位是否有存档（打开面板/存读档后刷新） */
  @Local slotHasSave: boolean[] = [false, false, false];
  /** 各槽位保存时间文案（无存档为「空槽位」） */
  @Local slotTimeLabels: string[] = ['空槽位', '空槽位', '空槽位'];

  /** 帧率显示总开关（来自应用设置；全局关闭时全部游戏不显示） */
  private appShowFps: boolean = true;
  /** 帧率显示单游戏开关（来自每游戏设置；关闭仅影响本游戏，不影响其它游戏与全局） */
  @Local gameShowFps: boolean = true;
  /** 顶栏帧率文案（红色显示；轮询原生层实测帧率刷新） */
  @Local fpsText: string = '';
  /** 帧率轮询定时器 id（-1 未启动） */
  private fpsTimerId: number = -1;

  /** 合成最终输入位掩码（按键位 | 摇杆方向位）并下发原生层 */
  private setInputNow(): void {
    retrohost.setInput((this.inputMask & ~DIR_BITS) | this.joyMask);
  }

  /** 按下/抬起某按键：更新位掩码并同步原生层；按下时按档位震动反馈 */
  private touchPadButton(bit: number, down: boolean): void {
    if (down) {
      this.inputMask = this.inputMask | bit;
      this.vibrateOnKey();
    } else {
      this.inputMask = this.inputMask & ~bit;
    }
    retrohost.setInput(this.inputMask);
  }

  /** 摇杆方向变化回调：方向变化时按档位震动反馈（回中不震动） */
  private onJoystickDirection(mask: number): void {
    if (mask !== this.joyMask && mask !== 0) {
      this.vibrateOnKey();
    }
    this.joyMask = mask;
    this.setInputNow();
  }

  /** 时长式震动被设备拒绝后，改用系统预设触感效果（进程内记一次即可） */
  private vibUsePreset: boolean = false;

  /** 按键震动反馈：总开关关闭时直接跳过；优先按时长震动；设备不支持时长式（14600101）时回退预设触感效果 */
  private vibrateOnKey(): void {
    if (!this.vibEnabled) {
      return;
    }
    const duration = vibrationDurationOf(this.vibLevel);
    if (duration <= 0) {
      return;
    }
    if (this.vibUsePreset) {
      this.vibratePreset();
      return;
    }
    vibrator.startVibration({
      type: 'time',
      duration: duration,
    }, {
      id: 0,
      usage: 'physicalFeedback',
    }).then(() => {
      hilog.debug(0x0000, 'RetroHM', `vibrate ok: level=%{public}s duration=%{public}d`,
        this.vibLevel, duration);
    }).catch((error: BusinessError) => {
      hilog.error(0x0000, 'RetroHM',
        `vibrate failed: %{public}d %{public}s level=%{public}s duration=%{public}d`,
        error.code, error.message, this.vibLevel, duration);
      if (error.code === 14600101) {
        this.vibUsePreset = true;
        this.vibratePreset();
      }
    });
  }

  /** 预设触感回退：单次 soft 触感，档位映射震动强度（高 100 / 中 60 / 低 30） */
  private vibratePreset(): void {
    const intensity = this.vibLevel === 'high' ? 100 : (this.vibLevel === 'low' ? 30 : 60);
    vibrator.startVibration({
      type: 'preset',
      effectId: vibrator.HapticFeedback.EFFECT_SOFT,
      count: 1,
      intensity: intensity,
    }, {
      id: 0,
      usage: 'physicalFeedback',
    }).then(() => {
      hilog.debug(0x0000, 'RetroHM', `vibrate preset ok: level=%{public}s intensity=%{public}d`,
        this.vibLevel, intensity);
    }).catch((error: BusinessError) => {
      hilog.error(0x0000, 'RetroHM', `vibrate preset failed: %{public}d %{public}s level=%{public}s`,
        error.code, error.message, this.vibLevel);
    });
  }

  /** 即时存档槽路径（slot 0-2；与原生侧一致：去扩展名基名 + .slotN） */
  private statePathOf(slot: number): string {
    return `${getContext(this).filesDir}/states/${saveBaseName(this.romTitle)}.slot${slot}`;
  }

  /** 刷新三个槽位的存档状态（是否存在 + 保存时间） */
  private refreshSlotStates(): void {
    const has: boolean[] = [false, false, false];
    const labels: string[] = ['空槽位', '空槽位', '空槽位'];
    for (let slot = 0; slot < 3; slot++) {
      const path = this.statePathOf(slot);
      try {
        if (fs.accessSync(path)) {
          has[slot] = true;
          labels[slot] = formatSlotTime(fs.statSync(path).mtime);
        }
      } catch (error) {
        // 状态读取失败按空槽处理
      }
    }
    this.slotHasSave = has;
    this.slotTimeLabels = labels;
  }

  /** 帧率显示是否生效：全局开关开 && 本游戏开关开 */
  private fpsVisible(): boolean {
    return this.appShowFps && this.gameShowFps;
  }

  /** 刷新顶栏帧率文案（取原生层每秒统计的实测帧率；暂停/停止时为 0） */
  private refreshFpsText(): void {
    this.fpsText = `${Math.round(retrohost.getFps())} FPS`;
  }

  /** 启动帧率轮询（启动成功后调用；500ms 粒度足够显示刷新） */
  private startFpsTimer(): void {
    this.stopFpsTimer();
    this.refreshFpsText();
    this.fpsTimerId = setInterval(() => {
      this.refreshFpsText();
    }, 500);
  }

  /** 停止帧率轮询（离开页面时调用） */
  private stopFpsTimer(): void {
    if (this.fpsTimerId >= 0) {
      clearInterval(this.fpsTimerId);
      this.fpsTimerId = -1;
    }
  }

  /** 即时存档到指定槽位（0-2），结果以 Toast 反馈 */
  private saveToSlot(slot: number): void {
    try {
      retrohost.saveState(slot);
      this.activeSlot = slot; // 当前进度对应槽位
      this.refreshSlotStates();
      this.getUIContext().getPromptAction().showToast({ message: `已存档到槽 ${slot + 1}` });
    } catch (error) {
      const err = error as BusinessError;
      this.getUIContext().getPromptAction().showToast({ message: `存档失败：${err.message}` });
    }
  }

  /** 从指定槽位读档（0-2） */
  private loadFromSlot(slot: number): void {
    try {
      retrohost.loadState(slot);
      this.activeSlot = slot; // 当前进度对应槽位
      this.refreshSlotStates();
      this.getUIContext().getPromptAction().showToast({ message: `已读取槽 ${slot + 1}` });
    } catch (error) {
      const err = error as BusinessError;
      this.getUIContext().getPromptAction().showToast({ message: `读档失败：${err.message}` });
    }
  }

  /** 切换暂停/继续 */
  private togglePause(): void {
    if (this.paused) {
      retrohost.resume();
      this.paused = false;
    } else {
      retrohost.pause();
      this.paused = true;
    }
  }

  /** 方向键/摇杆组中心 x（vp）：组左右边缘距屏幕边 15vp（swapPad 时贴右侧） */
  private dirBaseX(): number {
    return this.swapPad ? this.screenW - 15 - 80 * this.padScale : 15 + 80 * this.padScale;
  }

  /** ABXY 菱形组中心 x（vp）：组左右边缘距屏幕边 15vp（swapPad 时贴左侧）。
   *  组半宽 = 菱形内偏移(160/3·s) + 按键半径(26·s) */
  private abxyBaseX(): number {
    const half = 160 * this.padScale / 3 + 26 * this.padScale;
    return this.swapPad ? 15 + half : this.screenW - 15 - half;
  }

  /** 是否竖屏（竖屏专用布局：画面在顶部显示、手柄层随之上移） */
  private isPortrait(): boolean {
    return this.screenH > this.screenW;
  }

  /** 竖屏画面区高度（vp）：按 4:3 适配宽度，最高不超过屏幕一半 */
  private portraitVideoH(): number {
    return Math.min(this.screenW * 3 / 4, this.screenH / 2);
  }

  /** 竖屏画面区底部 y（vp）：画面位于应用顶部 PORTRAIT_VIDEO_TOP 处 */
  private portraitVideoBottomY(): number {
    return PORTRAIT_VIDEO_TOP + this.portraitVideoH();
  }

  /** 手柄层顶部 y（vp，屏幕坐标）：竖屏位于开始/选择区（画面下方）之下；横屏贴屏幕底部 */
  private padLayerTopY(): number {
    return this.isPortrait()
      ? this.portraitVideoBottomY() + PORTRAIT_START_GAP + 35 * this.padScale + 12
      : this.screenH - 18 - 170 * this.padScale;
  }

  /** 开始/选择胶囊对中心 y（手柄层内坐标）：
   *  竖屏位于画面区下方 PORTRAIT_START_GAP（层顶上方，避开两侧按键）；横屏居中（85·s） */
  private padCenterY(): number {
    return this.isPortrait() ? -35 * this.padScale - 12 : 85 * this.padScale;
  }

  /** 计算某按键元素的编辑几何（group: 0=方向键 1=开始 2=选择 3=A 4=B 5=X 6=Y）：
   *  baseX/baseY 为元素中心在屏幕坐标系的默认位置（不含用户偏移） */
  private editElemGeom(group: number): EditElemGeom {
    const s = this.padScale;
    // 手柄公共层顶部 y（竖屏在画面区下方，横屏贴屏幕底部），元素垂直中心 = 层顶 + 85·s
    const midY = this.padLayerTopY() + 85 * s;
    const d = 160 * s / 3; // ABXY 菱形内偏移
    let baseX = 0.5 * this.screenW;
    let baseY = midY;
    let halfW = 26 * s;
    let halfH = 26 * s;
    let ox = 0;
    let oy = 0;
    switch (group) {
      case 0: // 方向键组（左右边缘距屏幕边 15vp）
        baseX = this.dirBaseX();
        halfW = 80 * s;
        halfH = 80 * s;
        ox = this.padDirDx;
        oy = this.padDirDy;
        break;
      case 1: // 开始（中点上方，胶囊形；竖屏整体上移避开两侧按键）
        baseY = this.screenH - 18 - 170 * s + this.padCenterY() - 20 * s;
        halfW = 28 * s;
        halfH = 15 * s;
        ox = this.padStartDx;
        oy = this.padStartDy;
        break;
      case 2: // 选择（中点下方，胶囊形；竖屏整体上移避开两侧按键）
        baseY = this.screenH - 18 - 170 * s + this.padCenterY() + 20 * s;
        halfW = 28 * s;
        halfH = 15 * s;
        ox = this.padSelectDx;
        oy = this.padSelectDy;
        break;
      case 3: // A（菱形右侧）
        baseX = this.abxyBaseX() + d;
        ox = this.padADx;
        oy = this.padADy;
        break;
      case 4: // B（菱形下方）
        baseX = this.abxyBaseX();
        baseY = midY + d;
        ox = this.padBDx;
        oy = this.padBDy;
        break;
      case 5: // X（菱形上方）
        baseX = this.abxyBaseX();
        baseY = midY - d;
        ox = this.padXDx;
        oy = this.padXDy;
        break;
      default: // Y（菱形左侧）
        baseX = this.abxyBaseX() - d;
        ox = this.padYDx;
        oy = this.padYDy;
        break;
    }
    const geom: EditElemGeom = {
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

  /** 把拖拽位移应用到指定按键元素；以屏幕为界钳制：元素完整保留在屏幕内。
   *  整组模式（groupEditDrag=开）：开始/选择、A/B/X/Y 各自作为整组统一移动 */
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
    if (cx > this.screenW - g.halfW) {
      cx = this.screenW - g.halfW;
    }
    if (cy < g.halfH) {
      cy = g.halfH;
    }
    if (cy > this.screenH - g.halfH) {
      cy = this.screenH - g.halfH;
    }
    this.applyRawOffset(group, cx - g.baseX, cy - g.baseY);
  }

  /** 整组编辑：对组内所有元素允许的位移取交集，统一移动（保持组内相对布局） */
  private applyGroupEditDelta(members: number[], dx: number, dy: number): void {
    let ndx = dx;
    let ndy = dy;
    for (let i = 0; i < members.length; i++) {
      const g = this.editElemGeom(members[i]);
      const dxMin = g.halfW - g.baseX - g.ox;
      const dxMax = this.screenW - g.halfW - g.baseX - g.ox;
      const dyMin = g.halfH - g.baseY - g.oy;
      const dyMax = this.screenH - g.halfH - g.baseY - g.oy;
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

  /** 编辑态某元素是否需要置顶显示（整组模式下同组成员一起置顶） */
  private isEditTop(group: number): boolean {
    if (!this.editMode || this.editDragGroup < 0) {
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

  /** 重置按键位置：全部恢复默认布局并保存 */
  private resetPadLayout(): void {
    this.editDragGroup = -1;
    this.padDirDx = 0;
    this.padDirDy = 0;
    this.padStartDx = 0;
    this.padStartDy = 0;
    this.padSelectDx = 0;
    this.padSelectDy = 0;
    this.padADx = 0;
    this.padADy = 0;
    this.padBDx = 0;
    this.padBDy = 0;
    this.padXDx = 0;
    this.padXDy = 0;
    this.padYDx = 0;
    this.padYDy = 0;
    this.persistSettings();
    this.persistGlobalPadLayout();
    this.getUIContext().getPromptAction().showToast({ message: '按键位置已重置' });
  }

  /** 刷新屏幕尺寸（vp）：先用 display 同步兜底（首帧即正确），再用窗口实际尺寸修正；
   *  并注册 windowSizeChange 监听（仅一次），横竖屏切换后贴边布局自动重算 */
  private refreshScreenSize(): void {
    try {
      const disp = display.getDefaultDisplaySync();
      const dPx = disp.densityPixels > 0 ? disp.densityPixels : 3;
      if (disp.width > 0 && disp.height > 0) {
        this.screenW = disp.width / dPx;
        this.screenH = disp.height / dPx;
      }
    } catch (error) {
      // display 取失败：沿用当前值，等待窗口尺寸修正
    }
    window.getLastWindow(getContext(this))
      .then((win: window.Window) => {
        const rect = win.getWindowProperties().windowRect;
        const disp = display.getDefaultDisplaySync();
        const pxPerVp = disp.densityPixels > 0 ? disp.densityPixels : 3;
        this.screenW = rect.width / pxPerVp;
        this.screenH = rect.height / pxPerVp;
        if (!this.sizeListenerBound) {
          this.sizeListenerBound = true;
          win.on('windowSizeChange', (size: window.Size) => {
            const d = display.getDefaultDisplaySync();
            const px = d.densityPixels > 0 ? d.densityPixels : 3;
            this.screenW = size.width / px;
            this.screenH = size.height / px;
          });
        }
      })
      .catch(() => {
        // 取窗口尺寸失败：沿用当前值（钳制范围退化为保守估计）
      });
  }

  /** 编辑态触摸：按下记录屏幕坐标并置顶被拖元素，移动按位移增量更新偏移，抬起恢复层级 */
  private handleEditTouch(event: TouchEvent, group: number): void {
    if (event.touches.length === 0) {
      return;
    }
    const touch = event.touches[0];
    if (event.type === TouchType.Down) {
      this.lastEditScreenX = touch.screenX;
      this.lastEditScreenY = touch.screenY;
      this.editDragGroup = group; // 拖动者置顶（同层元素间 zIndex 提升）
      return;
    }
    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.editDragGroup = -1; // 抬起恢复同层默认层级
      return;
    }
    if (event.type !== TouchType.Move) {
      return;
    }
    const dx = touch.screenX - this.lastEditScreenX;
    const dy = touch.screenY - this.lastEditScreenY;
    this.lastEditScreenX = touch.screenX;
    this.lastEditScreenY = touch.screenY;
    this.applyEditDelta(group, dx, dy);
  }

  /** 进入/退出按键编辑模式（退出时保存布局；不暂停游戏，实时预览） */
  private toggleEditMode(): void {
    this.editMode = !this.editMode;
    if (this.editMode) {
      this.refreshScreenSize(); // 进入编辑：刷新屏幕尺寸，拖拽以屏幕为界
      return;
    }
    this.editDragGroup = -1; // 兜底清拖动状态
    // 完成调整：保存按键布局（全局生效 + 每游戏存档）
    this.persistSettings();
    this.persistGlobalPadLayout();
    this.getUIContext().getPromptAction().showToast({ message: '按键布局已保存（全局生效）' });
  }

  /** 当前屏幕方向对应的偏移存档（orientationMode=portrait → 竖屏那份，否则横屏） */
  private activeOffsets(): PadOffsets {
    return this.orientationMode === 'portrait' ? this.offsetsPortrait : this.offsetsLandscape;
  }

  /** 把 16 个活跃偏移字段写回当前方向的存档（保存/切换方向前调用） */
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

  /** 把当前方向存档的偏移应用到 16 个活跃字段（进页/切换方向时调用） */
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

  /** 持久化全部每游戏设置（按键布局、画面设置等）；横竖屏偏移各自落盘、互不影响 */
  private persistSettings(): void {
    this.syncActiveOffsetsFromState(); // 先把当前方向的活跃偏移写回对应存档
    const settings: GameSettingsData = {      showPad: this.showPad,
      autoLoadSlot: this.autoLoadSlot,
      orientation: this.orientationMode,
      swapPad: this.swapPad,
      useStick: this.useStick,
      padScale: this.padScale,
      padOpacity: this.padOpacity,
      screenScale: this.screenScale,
      screenRatio: this.screenRatio,
      showFps: this.gameShowFps,
      offsetsPortrait: this.offsetsPortrait,
      offsetsLandscape: this.offsetsLandscape,
    };
    saveGameSettings(getContext(this).filesDir, this.romTitle, settings);
  }

  /** 把横竖屏两份按键布局写回全局应用设置（全部游戏生效；先同步当前方向活跃偏移） */
  private persistGlobalPadLayout(): void {
    this.syncActiveOffsetsFromState();
    const app = loadAppSettings(getContext(this).filesDir);
    app.padOffsetsLandscape = this.offsetsLandscape;
    app.padOffsetsPortrait = this.offsetsPortrait;
    saveAppSettings(getContext(this).filesDir, app);
  }

  /** 应用屏幕与画面设置到原生渲染层（实时生效） */
  private applyScreenSettings(): void {
    retrohost.setDisplay(this.screenScale, ratioModeOf(this.screenRatio));
  }

  /** 退出游戏：自动存档到默认槽位（槽 1，可在设置中更改/关闭）→
   *  停止对局（原生层自动落盘 SRAM）→ 返回列表 */
  private exitGame(): void {
    if (this.autoLoadSlot >= 0) {
      try {
        retrohost.saveState(this.autoLoadSlot); // 退出自动存档（默认槽 1）
      } catch (error) {
        // 自动存档失败不阻断退出
      }
    }
    retrohost.stop();
    router.back();
  }

  /** 退出前确认弹窗：提示游戏进度将自动保存，防止误触丢失进度 */
  private confirmExitGame(): void {
    this.getUIContext().showAlertDialog({
      title: '退出游戏',
      message: '退出时会自动保存游戏进度，\n确定要退出吗？',
      width: 360,
      primaryButton: {
        value: '继续游戏',
        action: () => {
        },
      },
      secondaryButton: {
        value: '保存并退出',
        fontColor: Color.Red,
        action: () => {
          this.exitGame();
        },
      },
    });
  }

  /** 系统返回手势：拦截并弹窗确认退出（启动失败时直接返回） */
  onBackPress(): boolean {
    if (this.loadError !== '') {
      return false; // 启动失败页：无对局，无需确认
    }
    this.confirmExitGame();
    return true; // 拦截手势，由弹窗决定是否退出
  }

  /** 应用沉浸式全屏（隐藏状态栏与底部导航条）+ 屏幕方向（默认横屏） */
  private applyImmersiveAndOrientation(): void {
    // 默认（auto）横屏；设置指定竖屏时才用竖屏
    let orientation = window.Orientation.LANDSCAPE;
    if (this.orientationMode === 'portrait') {
      orientation = window.Orientation.PORTRAIT;
    }
    window.getLastWindow(getContext(this))
      .then((win: window.Window) => {
        // 隐藏状态栏与底部多任务导航条，画面铺满全屏
        win.setWindowLayoutFullScreen(true);
        win.setWindowSystemBarEnable([]);
        win.setPreferredOrientation(orientation);
      })
      .catch(() => {
        // 全屏/方向设置失败不阻断游戏
      });
  }

  /** 切换横竖屏（立即生效并持久化到每游戏设置；两方向按键布局各自独立） */
  private toggleOrientation(): void {
    this.syncActiveOffsetsFromState(); // 先保存当前方向的未落盘编辑
    this.orientationMode = this.orientationMode === 'portrait' ? 'auto' : 'portrait';
    this.applyActiveOffsetsToState(); // 应用新方向的按键布局
    this.applyImmersiveAndOrientation();
    this.persistSettings();
    this.persistGlobalPadLayout(); // 切换方向前的编辑同步到全局布局
    this.getUIContext().getPromptAction().showToast({
      message: this.orientationMode === 'portrait' ? '已切换为竖屏' : '已切换为横屏',
    });
  }

  /** 退出游戏：恢复系统栏显示与方向跟随系统 */
  private restoreWindow(): void {
    window.getLastWindow(getContext(this))
      .then((win: window.Window) => {
        win.setWindowLayoutFullScreen(false);
        win.setWindowSystemBarEnable(['status', 'navigation']);
        win.setPreferredOrientation(window.Orientation.UNSPECIFIED);
      })
      .catch(() => {
      });
  }

  aboutToAppear(): void {
    // 解析路由参数
    const params = router.getParams() as RouterParam;
    if (params === null || params === undefined) {
      this.loadError = '页面参数缺失';
      return;
    }
    this.romPath = params.romPath;
    this.coreId = params.coreId;
    this.romTitle = params.romName;

    // 应用级设置：按键震动反馈总开关与档位、帧率显示总开关
    const appSettings = loadAppSettings(getContext(this).filesDir);
    this.vibEnabled = appSettings.vibrationEnabled;
    this.vibLevel = appSettings.vibrationLevel;
    this.appShowFps = appSettings.showFps;

    // 每游戏设置：手柄显隐/互换/摇杆/大小/透明度/位置/画面/自动读档/屏幕方向
    const settings = loadGameSettings(getContext(this).filesDir, params.romName);
    this.showPad = settings.showPad;
    this.autoLoadSlot = settings.autoLoadSlot;
    this.swapPad = settings.swapPad;
    this.useStick = settings.useStick;
    this.padScale = settings.padScale;
    this.padOpacity = settings.padOpacity;
    this.screenScale = settings.screenScale;
    this.screenRatio = settings.screenRatio;
    this.gameShowFps = settings.showFps;
    this.orientationMode = settings.orientation;
    // 按键布局为全局设置（「我的」页「按键布局」统一调整；游戏内编辑也会写回全局）：
    // 横竖屏两份偏移（互不影响），应用当前方向的那份
    this.offsetsPortrait = appSettings.padOffsetsPortrait;
    this.offsetsLandscape = appSettings.padOffsetsLandscape;
    this.applyActiveOffsetsToState();
    this.applyImmersiveAndOrientation();
    this.refreshScreenSize(); // 初始屏幕尺寸（编辑态拖拽钳制基准）

    // 启动链路：初始化 → 画面设置 → 加载核心 → 加载 ROM → 开始运行
    try {
      retrohost.init(getContext(this).filesDir);
      this.applyScreenSettings();
      // 应用级画面滤镜（初始化后下发，原生层在下一帧生效）
      retrohost.setScreenFilter(screenFilterIdOf(appSettings.screenFilter), appSettings.filterIntensity);
      if (!retrohost.loadCore(this.coreId)) {
        throw new Error('核心加载失败');
      }
      retrohost.loadRom(this.romPath); // 失败时原生层抛错，进入 catch
      retrohost.start();
      this.startFpsTimer(); // 帧率轮询（顶栏红色帧率显示）
      // 启动后自动读档（默认槽 1；设置关闭或槽位为空时不阻断游戏）
      if (this.autoLoadSlot >= 0) {
        try {
          retrohost.loadState(this.autoLoadSlot);
          this.activeSlot = this.autoLoadSlot; // 当前进度对应槽位
        } catch (error) {
          // 自动读档失败（槽位为空等）不阻断游戏
        }
      }
    } catch (error) {
      const err = error as BusinessError;
      this.loadError = err.message;
    }
  }

  aboutToDisappear(): void {
    // 停止帧率轮询
    this.stopFpsTimer();
    // 离开页面兜底停止（正常路径已在 exitGame 停止，重复调用幂等安全）
    retrohost.stop();
    // 恢复系统栏显示与屏幕方向跟随系统
    this.restoreWindow();
  }

  /** 面板关闭时复位滑杆调节态（防止拖动被中断导致面板停留在隐藏态） */
  @Monitor('showSettingsPanel')
  onPanelVisibleChange(): void {
    if (!this.showSettingsPanel) {
      this.adjustKind = 0;
    }
  }

  /** 左手区内容：摇杆或十字方向键 */
  @Builder
  private dirArea() {
    if (this.useStick) {
      Joystick({
        stickSize: 150 * this.padScale,
        knobSize: 60 * this.padScale,
        onDirection: (mask: number) => {
          this.onJoystickDirection(mask);
        },
      })
    } else {
      Grid() {
        GridItem() { Text('').width(1).height(1) }
        GridItem() {
          PadButton({ labelText: '▲', buttonDiameter: 52 * this.padScale,
            onButtonTouch: (down: boolean) => this.touchPadButton(PAD_UP, down) })
        }
        GridItem() { Text('').width(1).height(1) }
        GridItem() {
          PadButton({ labelText: '\u25C0\uFE0E', buttonDiameter: 52 * this.padScale,
            onButtonTouch: (down: boolean) => this.touchPadButton(PAD_LEFT, down) })
        }
        GridItem() { Text('').width(1).height(1) }
        GridItem() {
          PadButton({ labelText: '\u25B6\uFE0E', buttonDiameter: 52 * this.padScale,
            onButtonTouch: (down: boolean) => this.touchPadButton(PAD_RIGHT, down) })
        }
        GridItem() { Text('').width(1).height(1) }
        GridItem() {
          PadButton({ labelText: '▼', buttonDiameter: 52 * this.padScale,
            onButtonTouch: (down: boolean) => this.touchPadButton(PAD_DOWN, down) })
        }
        GridItem() { Text('').width(1).height(1) }
      }
      .columnsTemplate('1fr 1fr 1fr')
      .rowsTemplate('1fr 1fr 1fr')
      .width(160 * this.padScale)
      .height(160 * this.padScale)
      .align(Alignment.Center)
    }
  }

  /** 虚拟手柄公共层：方向键组、开始/选择、A/B/X/Y 全部为本容器的直接子节点，
   *  即同一显示层级；编辑态拖动中的元素 zIndex 临时置顶，避免层叠遮挡不一致。
   *  各元素用 position+markAnchor 锚定基准位，translate 叠加用户自定义偏移 */
  @Builder
  private padLayer() {
    Stack() {
      // —— 方向键组（整组拖动；编辑态覆盖层接管触摸） ——
      Stack() {
        this.dirArea()
        if (this.editMode) {
          this.editOverlay(0)
        }
      }
      .width(160 * this.padScale)
      .height(160 * this.padScale)
      .position({ x: this.dirBaseX(), y: 85 * this.padScale })
      .markAnchor({ x: 80 * this.padScale, y: 80 * this.padScale })
      .translate({ x: this.padDirDx, y: this.padDirDy })
      .zIndex(this.isEditTop(0) ? 100 : 1)

      // —— 开始（胶囊形，编辑模式可单独拖动） ——
      Stack() {
        Text('开始')
          .fontSize(11)
          .fontColor(Color.White)
      }
      .width(56 * this.padScale)
      .height(30 * this.padScale)
      .borderRadius(12)
      .backgroundColor(this.padStartPressed ? 'rgba(255,255,255,0.45)' : 'rgba(255,255,255,0.18)')
      .border({ width: this.editMode ? 1 : 0, color: '#FFD54F' })
      .scale({ x: this.padStartPressed ? 0.88 : 1, y: this.padStartPressed ? 0.88 : 1 })
      .animation({ duration: 80, curve: Curve.FastOutSlowIn })
      .position({ x: '50%', y: this.padCenterY() - 20 * this.padScale })
      .markAnchor({ x: 28 * this.padScale, y: 15 * this.padScale })
      .translate({ x: this.padStartDx, y: this.padStartDy })
      .zIndex(this.isEditTop(1) ? 100 : 1)
      .onTouch((event: TouchEvent) => {
        if (this.editMode) {
          this.handleEditTouch(event, 1);
          return;
        }
        if (event.type === TouchType.Down) {
          this.padStartPressed = true;
          this.touchPadButton(PAD_START, true);
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          this.padStartPressed = false;
          this.touchPadButton(PAD_START, false);
        }
      })

      // —— 选择（胶囊形，编辑模式可单独拖动） ——
      Stack() {
        Text('选择')
          .fontSize(11)
          .fontColor(Color.White)
      }
      .width(56 * this.padScale)
      .height(30 * this.padScale)
      .borderRadius(12)
      .backgroundColor(this.padSelectPressed ? 'rgba(255,255,255,0.45)' : 'rgba(255,255,255,0.18)')
      .border({ width: this.editMode ? 1 : 0, color: '#FFD54F' })
      .scale({ x: this.padSelectPressed ? 0.88 : 1, y: this.padSelectPressed ? 0.88 : 1 })
      .animation({ duration: 80, curve: Curve.FastOutSlowIn })
      .position({ x: '50%', y: this.padCenterY() + 20 * this.padScale })
      .markAnchor({ x: 28 * this.padScale, y: 15 * this.padScale })
      .translate({ x: this.padSelectDx, y: this.padSelectDy })
      .zIndex(this.isEditTop(2) ? 100 : 1)
      .onTouch((event: TouchEvent) => {
        if (this.editMode) {
          this.handleEditTouch(event, 2);
          return;
        }
        if (event.type === TouchType.Down) {
          this.padSelectPressed = true;
          this.touchPadButton(PAD_SELECT, true);
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          this.padSelectPressed = false;
          this.touchPadButton(PAD_SELECT, false);
        }
      })

      // —— ABXY 菱形（X 上 / Y 左 / A 右 / B 下；编辑模式可单独拖动） ——
      // 组中心贴屏幕左右边缘（边距 15vp，swapPad 时贴左侧）；菱形内偏移 ±(160/3)*padScale
      PadButton({ labelText: 'X', buttonDiameter: 52 * this.padScale,
        editable: this.editMode,
        onButtonTouch: (down: boolean) => this.touchPadButton(PAD_X, down),
        onDragTouch: (event: TouchEvent) => this.handleEditTouch(event, 5) })
        .position({ x: this.abxyBaseX(), y: 85 * this.padScale - 160 * this.padScale / 3 })
        .markAnchor({ x: 26 * this.padScale, y: 26 * this.padScale })
        .translate({ x: this.padXDx, y: this.padXDy })
        .zIndex(this.isEditTop(5) ? 100 : 1)

      PadButton({ labelText: 'Y', buttonDiameter: 52 * this.padScale,
        editable: this.editMode,
        onButtonTouch: (down: boolean) => this.touchPadButton(PAD_Y, down),
        onDragTouch: (event: TouchEvent) => this.handleEditTouch(event, 6) })
        .position({ x: this.abxyBaseX() - 160 * this.padScale / 3, y: 85 * this.padScale })
        .markAnchor({ x: 26 * this.padScale, y: 26 * this.padScale })
        .translate({ x: this.padYDx, y: this.padYDy })
        .zIndex(this.isEditTop(6) ? 100 : 1)

      PadButton({ labelText: 'A', buttonDiameter: 52 * this.padScale,
        editable: this.editMode,
        onButtonTouch: (down: boolean) => this.touchPadButton(PAD_A, down),
        onDragTouch: (event: TouchEvent) => this.handleEditTouch(event, 3) })
        .position({ x: this.abxyBaseX() + 160 * this.padScale / 3, y: 85 * this.padScale })
        .markAnchor({ x: 26 * this.padScale, y: 26 * this.padScale })
        .translate({ x: this.padADx, y: this.padADy })
        .zIndex(this.isEditTop(3) ? 100 : 1)

      PadButton({ labelText: 'B', buttonDiameter: 52 * this.padScale,
        editable: this.editMode,
        onButtonTouch: (down: boolean) => this.touchPadButton(PAD_B, down),
        onDragTouch: (event: TouchEvent) => this.handleEditTouch(event, 4) })
        .position({ x: this.abxyBaseX(), y: 85 * this.padScale + 160 * this.padScale / 3 })
        .markAnchor({ x: 26 * this.padScale, y: 26 * this.padScale })
        .translate({ x: this.padBDx, y: this.padBDy })
        .zIndex(this.isEditTop(4) ? 100 : 1)
    }
    .width('100%')
    .height(170 * this.padScale)
  }

  /** 布局编辑态覆盖层：拖动移动所在区域（group: 0=方向键组） */
  @Builder
  private editOverlay(group: number) {
    Column() {
      Text('⠿')
        .fontSize(14)
        .fontColor(Color.White)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('rgba(0,0,0,0.35)')
    .borderRadius(12)
    .border({ width: 1, color: 'rgba(255,255,255,0.6)' })
    .onTouch((event: TouchEvent) => {
      this.handleEditTouch(event, group);
    })
  }

  /** 面板小节标题 */
  @Builder
  private panelSection(title: string) {
    Text(title)
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .margin({ top: 12, bottom: 2 })
  }

  /** 面板列表项 */
  @Builder
  private panelItem(label: string, fontColor: ResourceColor, onTap: () => void) {
    Text(label)
      .fontSize(14)
      .fontColor(fontColor)
      .padding({ top: 10, bottom: 10 })
      .width('100%')
      .borderRadius(10)
      .onClick(() => {
        onTap();
      })
  }

  /** 存/读档槽位按钮：槽号 + 保存时间/空槽位，高亮当前进度所在槽位 */
  @Builder
  private slotCell(slot: number, isSave: boolean) {
    Column({ space: 3 }) {
      Row({ space: 5 }) {
        Text(`槽 ${slot + 1}`)
          .fontSize(14)
          .fontWeight(this.activeSlot === slot ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.activeSlot === slot ? $r('app.color.accent_primary') : $r('app.color.text_primary'))
        if (this.activeSlot === slot) {
          Text('当前')
            .fontSize(10)
            .fontColor($r('app.color.accent_primary'))
        }
      }
      Text(this.slotTimeLabels[slot])
        .fontSize(11)
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .padding({ top: 9, bottom: 9 })
    .borderRadius(10)
    .backgroundColor(this.activeSlot === slot ? $r('app.color.page_background') : Color.Transparent)
    .border({
      width: 1,
      color: this.activeSlot === slot ? $r('app.color.accent_primary') : $r('app.color.divider_color'),
    })
    .onClick(() => {
      if (isSave) {
        this.saveToSlot(slot);
      } else {
        this.loadFromSlot(slot);
      }
    })
  }

  /** 右侧设置面板：从右侧滑入（即时存档/读档/屏幕与画面/编辑按键/操作） */
  @Builder
  private settingsPanel() {
    Stack({ alignContent: Alignment.End }) {
      // 半透明遮罩：点击关闭（拖动滑杆预览时隐藏）
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('rgba(0,0,0,0.35)')
        .opacity(this.adjustKind === 0 ? 1 : 0)
        .onClick(() => {
          this.showSettingsPanel = false;
        })
        .transition(TransitionEffect.OPACITY.animation({ duration: 200 }))

      // 面板本体
      Column() {
        // 标题栏（拖动滑杆预览时隐藏）
        Row() {
          Text('设置')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          Text('✕')
            .fontSize(15)
            .fontColor($r('app.color.text_secondary'))
            .width(32)
            .height(32)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.showSettingsPanel = false;
            })
        }
        .width('100%')
        .visibility(this.adjustKind === 0 ? Visibility.Visible : Visibility.Hidden)

        Scroll() {
          Column() {
            // —— 即时存档 / 读档（左右并列，含槽位存档状态与当前槽位标识；拖动滑杆预览时隐藏但保留占位） ——
            Column() {
              this.panelSection('即时存档 / 读档')
              Row({ space: 10 }) {
                Column({ space: 6 }) {
                  Text('存档')
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                    .width('100%')
                    .textAlign(TextAlign.Start)
                  this.slotCell(0, true)
                  this.slotCell(1, true)
                  this.slotCell(2, true)
                }
                .layoutWeight(1)

                Column({ space: 6 }) {
                  Text('读档')
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                    .width('100%')
                    .textAlign(TextAlign.Start)
                  this.slotCell(0, false)
                  this.slotCell(1, false)
                  this.slotCell(2, false)
                }
                .layoutWeight(1)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)

              // —— 屏幕与画面（小节标题与比例选项；拖动滑杆预览时隐藏） ——
              this.panelSection('屏幕与画面')
              Row({ space: 8 }) {
                ForEach(RATIO_OPTIONS, (opt: RatioOption) => {
                  Text(opt.label)
                    .fontSize(12)
                    .fontColor(this.screenRatio === opt.value ? Color.White : $r('app.color.text_secondary'))
                    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                    .borderRadius(12)
                    .backgroundColor(this.screenRatio === opt.value
                      ? $r('app.color.accent_primary')
                      : $r('app.color.divider_color'))
                    .onClick(() => {
                      this.screenRatio = opt.value;
                      this.applyScreenSettings();
                      this.persistSettings();
                    })
              }, (opt: RatioOption) => opt.value)
              }
              .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .visibility(this.adjustKind === 0 ? Visibility.Visible : Visibility.Hidden)

            Row() {
              Text('画面大小')
                .fontSize(13)
                .fontColor($r('app.color.text_primary'))
                .width(60)
                .visibility(this.adjustKind === 1 ? Visibility.Hidden : Visibility.Visible)
              Row() {
                Slider({ value: this.screenScale, min: 0.6, max: 1.5, step: 0.05 })
                  .layoutWeight(1)
                  .onChange((value: number, mode: SliderChangeMode) => {
                    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
                      this.adjustKind = 1; // 拖动中：隐藏面板背景与其它元素
                    }
                    this.screenScale = value;
                    this.applyScreenSettings(); // 拖动实时预览
                    if (mode === SliderChangeMode.End) {
                      this.adjustKind = 0;
                      this.persistSettings();
                    }
                    if (mode === SliderChangeMode.Click) {
                      this.adjustKind = 0;
                    }
                  })
              }
              .layoutWeight(1)
              .padding({ left: 6, right: 6 })
              .borderRadius(18)
              .backgroundColor(this.adjustKind === 1 ? Color.White : Color.Transparent) // 总长背景
              Text(`${Math.round(this.screenScale * 100)}%`)
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .width(44)
                .textAlign(TextAlign.End)
                .visibility(this.adjustKind === 1 ? Visibility.Hidden : Visibility.Visible)
            }
            .width('100%')
            .margin({ top: 8 })
            .visibility(this.adjustKind === 0 || this.adjustKind === 1 ? Visibility.Visible : Visibility.Hidden)

            // —— 按键统一大小（实时预览，松手保存） ——
            Row() {
              Text('按键大小')
                .fontSize(13)
                .fontColor($r('app.color.text_primary'))
                .width(60)
                .visibility(this.adjustKind === 2 ? Visibility.Hidden : Visibility.Visible)
              Row() {
                Slider({ value: this.padScale, min: 0.7, max: 1.4, step: 0.05 })
                  .layoutWeight(1)
                  .onChange((value: number, mode: SliderChangeMode) => {
                    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
                      this.adjustKind = 2; // 拖动中：隐藏面板背景与其它元素
                    }
                    this.padScale = value;
                    if (mode === SliderChangeMode.End) {
                      this.adjustKind = 0;
                      this.persistSettings();
                    }
                    if (mode === SliderChangeMode.Click) {
                      this.adjustKind = 0;
                    }
                  })
              }
              .layoutWeight(1)
              .padding({ left: 6, right: 6 })
              .borderRadius(18)
              .backgroundColor(this.adjustKind === 2 ? Color.White : Color.Transparent) // 总长背景
              Text(`${Math.round(this.padScale * 100)}%`)
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .width(44)
                .textAlign(TextAlign.End)
                .visibility(this.adjustKind === 2 ? Visibility.Hidden : Visibility.Visible)
            }
            .width('100%')
            .margin({ top: 6 })
            .visibility(this.adjustKind === 0 || this.adjustKind === 2 ? Visibility.Visible : Visibility.Hidden)

            // —— 按键透明度（实时预览，松手保存） ——
            Row() {
              Text('按键透明度')
                .fontSize(13)
                .fontColor($r('app.color.text_primary'))
                .width(60)
                .visibility(this.adjustKind === 3 ? Visibility.Hidden : Visibility.Visible)
              Row() {
                Slider({ value: this.padOpacity, min: 0.15, max: 1.0, step: 0.05 })
                  .layoutWeight(1)
                  .onChange((value: number, mode: SliderChangeMode) => {
                    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
                      this.adjustKind = 3; // 拖动中：隐藏面板背景与其它元素
                    }
                    this.padOpacity = value;
                    if (mode === SliderChangeMode.End) {
                      this.adjustKind = 0;
                      this.persistSettings();
                    }
                    if (mode === SliderChangeMode.Click) {
                      this.adjustKind = 0;
                    }
                  })
              }
              .layoutWeight(1)
              .padding({ left: 6, right: 6 })
              .borderRadius(18)
              .backgroundColor(this.adjustKind === 3 ? Color.White : Color.Transparent) // 总长背景
              Text(`${Math.round(this.padOpacity * 100)}%`)
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .width(44)
                .textAlign(TextAlign.End)
                .visibility(this.adjustKind === 3 ? Visibility.Hidden : Visibility.Visible)
            }
            .width('100%')
            .margin({ top: 6 })
            .visibility(this.adjustKind === 0 || this.adjustKind === 3 ? Visibility.Visible : Visibility.Hidden)

            // —— 摇杆控制方向（摇杆/十字键切换） ——
            Row() {
              Text('摇杆控制方向')
                .fontSize(13)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.useStick })
                .selectedColor($r('app.color.accent_primary'))
                .onChange((isOn: boolean) => {
                  this.useStick = isOn;
                  this.persistSettings();
                })
            }
            .width('100%')
            .margin({ top: 8 })
            .visibility(this.adjustKind === 0 ? Visibility.Visible : Visibility.Hidden)

            // —— 帧率显示（仅本游戏；全局开关在设置页，单游戏关闭不影响其它游戏） ——
            Row() {
              Text('帧率显示')
                .fontSize(13)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.gameShowFps })
                .selectedColor($r('app.color.accent_primary'))
                .onChange((isOn: boolean) => {
                  this.gameShowFps = isOn;
                  this.persistSettings();
                })
            }
            .width('100%')
            .margin({ top: 8 })
            .visibility(this.adjustKind === 0 ? Visibility.Visible : Visibility.Hidden)

            // —— 编辑按键（拖动滑杆预览时隐藏但保留占位） ——
            Column() {
              this.panelSection('编辑按键')
              Text(this.groupEditDrag
                ? '整组调整：方向键/摇杆、开始/选择、A/B/X/Y 各自作为整组拖动'
                : '单独调整：拖动方向键、开始/选择、A/B/X/Y 中的单个按键')
                .fontSize(11)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
              Row() {
                Text('整组位置调整')
                  .fontSize(13)
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.groupEditDrag })
                  .selectedColor($r('app.color.accent_primary'))
                  .onChange((isOn: boolean) => {
                    this.groupEditDrag = isOn;
                  })
              }
              .width('100%')
              .margin({ top: 8 })
              Button(this.editMode ? '完成编辑' : '编辑按键位置')
                .fontSize(14)
                .width('100%')
                .height(40)
                .margin({ top: 6 })
                .borderRadius(12)
                .backgroundColor($r('app.color.accent_primary'))
                .fontColor(Color.White)
                .onClick(() => {
                  this.toggleEditMode();
                  this.showSettingsPanel = false; // 关闭面板便于拖动按键
                })
              Button('重置按键位置')
                .fontSize(14)
                .width('100%')
                .height(40)
                .margin({ top: 8 })
                .borderRadius(12)
                .backgroundColor($r('app.color.divider_color'))
                .fontColor($r('app.color.text_primary'))
                .onClick(() => {
                  this.resetPadLayout();
                })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .visibility(this.adjustKind === 0 ? Visibility.Visible : Visibility.Hidden)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width(300)
      .height('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 20 })
      .backgroundColor(this.adjustKind === 0 ? $r('app.color.card_background') : Color.Transparent)
      .transition(TransitionEffect.translate({ x: 320 })
        .animation({ duration: 220, curve: Curve.FastOutSlowIn }))
    }
    .width('100%')
    .height('100%')
  }

  build() {
    // 显示层级（自下而上）：③ 游戏画面 → ② 顶栏（返回/标题/暂停）+ ⚙ 设置按钮
    // → ① 虚拟手柄（方向键/摇杆、开始/选择、A/B/X/Y）→ 弹层（暂停/错误/设置面板）
    // 竖屏：画面区置顶（4:3），手柄层上移至画面下方；横屏：画面铺满、手柄贴底
    Stack({ alignContent: this.isPortrait() ? Alignment.TopStart : Alignment.BottomStart }) {
      // ---------- 第三层：游戏画面（竖屏置顶：距顶 100vp 的 4:3 区域；横屏铺满全屏） ----------
      XComponent({ id: 'gameSurface', type: XComponentType.SURFACE, libraryname: 'retrohost' })
        .width('100%')
        .height(this.isPortrait() ? this.portraitVideoH() : '100%')
        .backgroundColor(Color.Black)
        .position({ x: 0, y: this.isPortrait() ? PORTRAIT_VIDEO_TOP : 0 })

      // ---------- 第二层：顶栏（返回 / 标题 / 暂停），悬浮于画面之上 ----------
      // ---------- 第二层：右侧悬浮设置按钮（与顶栏同层，位于手柄之下） ----------
      Row({ space: 8 }) {
        // Text('‹')
        //   .fontSize(26)
        //   .fontColor(Color.White)
        //   .width(36)
        //   .textAlign(TextAlign.Center)
        //   .onClick(() => {
        //     this.exitGame();
        //   })
        // Text(this.romTitle)
        //   .fontSize(15)
        //   .maxLines(1)
        //   .textOverflow({ overflow: TextOverflow.Ellipsis })
        //   .fontColor(Color.White)
        //   .layoutWeight(1)

        // Text(this.paused ? '继续' : '暂停')
        //   .fontSize(13)
        //   .fontColor(Color.White)
        //   .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        //   .borderRadius(14)
        //   .backgroundColor('rgba(255,255,255,0.18)')
        //   .onClick(() => {
        //     this.togglePause();
        //   })

        // 游戏帧率显示（红色字体；全局开关关闭或本游戏关闭时隐藏）
        Text(this.fpsText)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.Red)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor('rgba(0,0,0,0.45)')
          .visibility(this.fpsVisible() && this.fpsText !== '' ? Visibility.Visible : Visibility.None)

        Blank()

        Text('完成编辑')
          .fontSize(13)
          .fontColor(Color.White)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor('rgba(255,255,255,0.18)')
          .visibility(this.editMode ? Visibility.Visible : Visibility.Hidden)
          .onClick(()=>{
            this.toggleEditMode();
          })

        // 横竖屏切换：点击在横屏/竖屏间切换（立即生效并持久化）
        Text(this.orientationMode === 'portrait' ? '横屏' : '竖屏')
          .fontSize(13)
          .fontColor(Color.White)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor('rgba(255,255,255,0.18)')
          .onClick(() => {
            this.toggleOrientation();
          })

        Text('设置')
          .fontSize(13)
          .fontColor(Color.White)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor('rgba(255,255,255,0.18)')
          .onClick(() => {
            this.refreshSlotStates(); // 打开面板前刷新各槽位存档状态
            this.showSettingsPanel = true;
          })
        Text('退出')
          .fontSize(13)
          .fontColor(Color.White)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor('rgba(255,255,255,0.18)')
          .onClick(() => {
            this.confirmExitGame();
          })

      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 20, bottom: 20 })
      .backgroundColor(Color.Transparent)
      .position({ x: 0, y: 0 })



      // ---------- 第一层（最顶）：虚拟手柄（公共层：各按键同一显示层级） ----------
      if (this.showPad) {
        Column() {
          if (this.editMode) {
            Text(this.groupEditDrag
              ? '整组调整：拖动方向键/摇杆、开始/选择、A/B/X/Y 所在组整体移动，完成后点「完成编辑」保存'
              : '单独调整：拖动方向键、开始/选择、A/B/X/Y 中的单个按键，完成后点「完成编辑」保存')
              .fontSize(11)
              .fontColor(Color.White)
              .padding({ left: 12, right: 12, top: 4, bottom: 4 })
              .borderRadius(10)
              .backgroundColor('rgba(0,0,0,0.55)')
              .margin({ bottom: 8 })
          }
          this.padLayer()
        }
        .width('100%')
        .padding({ bottom: 18 })
        .opacity(this.padOpacity)
        // 竖屏：层顶对齐画面区下方（TopStart + offset）；横屏：贴屏幕底部
        .offset({ y: this.isPortrait() ? this.padLayerTopY() : 0 })
      }

      // ---------- 暂停遮罩层（弹层，置顶） ----------
      if (this.paused) {
        Column({ space: 16 }) {
          Text('已暂停')
            .fontSize(22)
            .fontColor(Color.White)
          Row({ space: 12 }) {
            Button('继续游戏')
              .backgroundColor($r('app.color.accent_primary'))
              .fontColor(Color.White)
              .onClick(() => {
                this.togglePause();
              })
            Button('退出游戏')
              .backgroundColor('rgba(255,255,255,0.2)')
              .fontColor(Color.White)
              .onClick(() => {
                this.confirmExitGame();
              })
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(0,0,0,0.72)')
      }

      // ---------- 启动失败提示层（弹层，置顶） ----------
      if (this.loadError !== '') {
        Column({ space: 16 }) {
          Text('启动失败')
            .fontSize(20)
            .fontColor(Color.White)
          Text(this.loadError)
            .fontSize(14)
            .fontColor('rgba(255,255,255,0.8)')
            .textAlign(TextAlign.Center)
            .padding({ left: 32, right: 32 })
          Button('返回')
            .backgroundColor($r('app.color.accent_primary'))
            .fontColor(Color.White)
            .onClick(() => {
              router.back();
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(0,0,0,0.85)')
      }

      // ---------- 右侧设置面板（滑入，弹层置顶） ----------
      if (this.showSettingsPanel) {
        this.settingsPanel()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
  }
}
