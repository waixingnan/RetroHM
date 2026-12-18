/*
 * pages/Game.ets —— 游戏运行页
 * 职责：
 *   1. 携带 ROM 路径与核心标识进入，完成 init→loadCore→loadRom→start 启动链路；
 *   2. XComponent(surface) 承载原生渲染画面（libraryname 指向 retrohost 模块），
 *      沉浸式全屏（隐藏状态栏/导航条）；窗口恒竖屏、永不转屏（杜绝窗口级
 *      旋转动画与页面转场交叠闪烁），横屏游戏由页面内容整体旋转 90° 呈现；
 *   3. 按每游戏设置生效：虚拟手柄显隐、摇杆/十字键、左右互换、按键大小与透明度、
 *      按键位置（方向键组、开始/选择、A/B/X/Y 单独拖拽自定义）、
 *      画面大小与比例（原生层实时缩放）、启动后自动读档；
 *   4. 右侧悬浮「⚙」打开滑入式设置面板：即时存档、读档、屏幕与画面、编辑按键、操作；
 *   5. 触摸按键/摇杆合成 libretro 手柄位掩码实时下发原生层；
 *   6. 退出时落盘 SRAM 并恢复系统栏与方向跟随。
 */

import retrohost from 'libretrohost.so';
import { display, router, window } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { vibrator } from '@kit.SensorServiceKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  GameSettingsData,
  PadOffsets,
  SLOT_COUNT,
  defaultPadOffsets,
  loadGameSettings,
  saveBaseName,
  saveGameSettings,
} from '../common/GameUtil';
import { loadAppSettings } from '../common/AppSettingsUtil';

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
  label: ResourceStr; // 显示名
  value: string; // 设置值
}

/** 画面比例选项（设置面板「屏幕与画面」） */
const RATIO_OPTIONS: RatioOption[] = [
  { label: $r('app.string.game_ratio_fit'), value: 'fit' },
  { label: '4:3', value: '43' },
  { label: '16:9', value: '169' },
  { label: $r('app.string.game_ratio_stretch'), value: 'stretch' },
];

/** loadCore 失败内部标记（catch 中映射为国际化文案，不直接对用户显示） */
const CORE_LOAD_FAILED_MARK: string = 'core_load_failed';

/** 两位数字补零（存档时间显示用） */
function twoDigits(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

/** 即时存档时间格式化（MM-dd HH:mm；入参为秒级时间戳） */
function formatSlotTime(sec: number): string {
  const d = new Date(sec * 1000);
  return `${twoDigits(d.getMonth() + 1)}-${twoDigits(d.getDate())} ${twoDigits(d.getHours())}:${twoDigits(d.getMinutes())}`;
}

/** 槽位序号列表（0 到 SLOT_COUNT-1，共 10 个） */
function slotIndexList(): number[] {
  const list: number[] = [];
  for (let i = 0; i < SLOT_COUNT; i++) {
    list.push(i);
  }
  return list;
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
  /** 标签旋转角度（°）：四个方向键共用同一字形旋转，保证外观完全一致 */
  @Param labelRotate: number = 0;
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
      .rotate({ angle: this.labelRotate })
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

  /** 上一帧方向掩码（滞回判定用） */
  private lastMask: number = 0;

  /** 拖动起始触点（组件本地坐标） */
  private gestureStartX: number = 0;
  private gestureStartY: number = 0;

  /** 单轴方向位（带滞回）：已激活方向需回落到 exit 阈值以下才退出 */
  private axisMask(value: number, posBit: number, negBit: number, enter: number, exit: number): number {
    let m = 0;
    if ((this.lastMask & posBit) !== 0) {
      if (value > exit) {
        m |= posBit;
      }
    } else if (value > enter) {
      m |= posBit;
    }
    if ((this.lastMask & negBit) !== 0) {
      if (value < -exit) {
        m |= negBit;
      }
    } else if (value < -enter) {
      m |= negBit;
    }
    return m;
  }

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
    // 8 方向判定（带滞回）：进入阈值 40% 行程、退出阈值 25% 行程。
    // 无滞回时手指在对角边界微动，方向位以 30~70ms 粒度高频翻转，
    // 游戏收到连续换向指令，人物原地抖动走不动
    let mask = 0;
    if (len > maxR * 0.25) {
      const enter = maxR * 0.4;
      const exit = maxR * 0.25;
      mask |= this.axisMask(dx, PAD_RIGHT, PAD_LEFT, enter, exit);
      mask |= this.axisMask(dy, PAD_DOWN, PAD_UP, enter, exit);
    }
    this.lastMask = mask;
    this.onDirection(mask);
  }

  build() {
    Stack() {
      // 底盘（背景/描边与 PadButton 按键同色）
      Column() {
        Text('✥')
          .fontSize(20)
          .fontColor('rgba(255,255,255,0.35)')
      }
      .width(this.stickSize)
      .height(this.stickSize)
      .borderRadius(this.stickSize / 2)
      .justifyContent(FlexAlign.Center)
      .backgroundColor('rgba(255,255,255,0.18)')
      .border({ width: 1, color: 'rgba(255,255,255,0.35)' })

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
    // onTouch + 本地坐标：触摸命中已应用旋转变换的逆映射，
    // 页面整体旋转 90°（横屏内容）时方向计算同样正确
    .onTouch((event: TouchEvent) => {
      if (event.touches.length === 0) {
        return;
      }
      const touch = event.touches[0];
      if (event.type === TouchType.Down) {
        this.gestureStartX = touch.x;
        this.gestureStartY = touch.y;
      } else if (event.type === TouchType.Move) {
        this.updateKnob(touch.x - this.gestureStartX, touch.y - this.gestureStartY);
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.knobDx = 0;
        this.knobDy = 0;
        this.onDirection(0); // 松手回中，清方向
      }
    })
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
  @Local loadError: ResourceStr = '';
  /** 是否显示虚拟手柄（来自每游戏设置） */
  @Local showPad: boolean = true;
  /** 方向键与 ABXY 左右互换（来自每游戏设置） */
  @Local swapPad: boolean = false;
  /** 使用摇杆替代十字方向键（来自每游戏设置） */
  @Local useStick: boolean = true;
  /** 按键大小缩放（来自每游戏设置） */
  @Local padScale: number = 0.8;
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

  /** 即时存档/读档弹窗显隐（设置面板「即时存档」按钮点开） */
  @Local showSlotDialog: boolean = false;

  /** 编辑按键位置悬浮面板显隐（设置面板「编辑按键位置」按钮点开；
   *  与手柄同层布局，显示时可直接拖动按键，非模态） */
  @Local showPadEditPanel: boolean = false;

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
  /** 本游戏是否在游戏内自定义过按键布局（未自定义时跟随 PadLayout 页的全局布局） */
  private padCustomized: boolean = false;

  /** 编辑态拖拽：上一次触点屏幕坐标（绝对坐标，免疫组件自身位移） */
  private lastEditScreenX: number = 0;
  private lastEditScreenY: number = 0;
  /** windowSizeChange 监听只注册一次 */
  private sizeListenerBound: boolean = false;
  /** windowSizeChange 去抖定时器句柄：全屏切换期间窗口尺寸渐变多次回调，
   *  去抖后等尺寸稳定一次到位 */
  private sizeDebounceId: number = -1;

  /** 拖动调节中的滑杆（0 无 / 1 画面大小 / 2 按键大小 / 3 透明度）：
   *  拖动期间隐藏面板背景与其它元素，便于实时预览游戏画面与手柄 */
  @Local adjustKind: number = 0;

  /** 布局尺寸（vp，进页/进入编辑模式时刷新）：按键贴边定位与拖拽钳制使用；
   *  窗口恒竖屏，横屏内容（整体旋转 90°）的布局宽高 = 窗口宽高互换；
   *  @Local 保证窗口尺寸异步刷新后布局跟随重算 */
  @Local screenW: number = 1000;
  @Local screenH: number = 500;

  /** 状态栏高度（vp，进页取一次）：组件级沉浸（状态栏常显悬浮于画面上）时，
   *  竖屏内容下顶栏/浮层顶部按此避让状态栏图标，避免叠压 */
  @Local statusBarH: number = 0;

  /** 启动后自动读档槽位（-1 关闭；来自每游戏设置，默认 0=槽 1）；
   *  退出时也自动存档到该槽位 */
  private autoLoadSlot: number = 0;
  /** 屏幕方向（来自每游戏设置；auto=默认横屏）；@Local 保证切换按钮文案跟随刷新 */
  @Local orientationMode: string = 'auto';

  /** 当前进度对应槽位（最近一次成功读/存档的槽位；-1 表示尚无） */
  @Local activeSlot: number = -1;
  /** 各槽位是否有存档（打开面板/存读档后刷新；槽位 0-9 对应槽 1-10） */
  @Local slotHasSave: boolean[] = new Array<boolean>(SLOT_COUNT).fill(false);
  /** 各槽位保存时间文案（无存档为「空槽位」） */
  @Local slotTimeLabels: ResourceStr[] =
    new Array<ResourceStr>(SLOT_COUNT).fill($r('app.string.game_slot_empty'));
  /** 最近一次长按删除槽位的时间戳（ms）：删除后短时忽略槽位点击，防长按抬手误触存/读档 */
  private lastDeleteAt: number = 0;
  /** 槽位序号列表（0-9，驱动存/读档面板 ForEach 渲染 10 个槽位） */
  private slotIndexList: number[] = slotIndexList();

  /** 启动中遮罩透明度：进页显示（黑底加载层），画面首帧出现后淡出 */
  @Local bootMaskOpacity: number = 1;
  /** 遮罩强制淡出截止时间戳（ms；0 表示未开始计时） */
  private bootMaskDeadline: number = 0;

  /** 退出确认弹层显隐（页面内自绘，随内容方向旋转） */
  @Local showExitConfirm: boolean = false;
  /** 页面内提示文案（非空时顶部显示提示条；横屏内容下系统 Toast 文字躺倒，
   *  改用页面内自绘提示替代系统 Toast） */
  @Local tipMsg: ResourceStr = '';
  /** 提示条自动消失定时器 */
  private tipTimerId: number = -1;

  /** 帧率显示总开关（来自应用设置；全局关闭时全部游戏不显示） */
  private appShowFps: boolean = true;
  /** 画面参数（来自应用设置「画面」区，启动时一次性下发原生层） */
  private pictureTexture: string = 'nearest';
  private pictureFilter: number = 0;
  private pictureIntensity: number = 0.5;
  /** 帧率显示单游戏开关（来自每游戏设置；关闭仅影响本游戏，不影响其它游戏与全局） */
  @Local gameShowFps: boolean = true;
  /** 顶栏帧率文案（红色显示；轮询原生层实测帧率刷新） */
  @Local fpsText: string = '';
  /** 帧率轮询定时器 id（-1 未启动） */
  private fpsTimerId: number = -1;

  /** 提示信息：横屏内容（整体旋转 90°）时系统 Toast 文字不随内容旋转会躺倒，
   *  改为页面内顶部提示条；竖屏内容沿用系统 Toast */
  private showTip(message: ResourceStr): void {
    if (this.isContentLandscape()) {
      this.tipMsg = message;
      if (this.tipTimerId >= 0) {
        clearTimeout(this.tipTimerId);
      }
      this.tipTimerId = setTimeout((): void => {
        this.tipMsg = '';
        this.tipTimerId = -1;
      }, 1500);
    } else {
      this.getUIContext().getPromptAction().showToast({ message: message });
    }
  }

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

  /** 即时存档槽路径（slot 0-9；与原生侧一致：去扩展名基名 + .slotN） */
  private statePathOf(slot: number): string {
    return `${getContext(this).filesDir}/states/${saveBaseName(this.romTitle)}.slot${slot}`;
  }

  /** 刷新全部槽位的存档状态（是否存在 + 保存时间，槽 1-10） */
  private refreshSlotStates(): void {
    const has: boolean[] = new Array<boolean>(SLOT_COUNT).fill(false);
    const labels: ResourceStr[] =
      new Array<ResourceStr>(SLOT_COUNT).fill($r('app.string.game_slot_empty'));
    for (let slot = 0; slot < SLOT_COUNT; slot++) {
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

  /** 启动帧率轮询（启动成功后调用；500ms 粒度足够显示刷新，同时驱动遮罩淡出判断） */
  private startFpsTimer(): void {
    this.stopFpsTimer();
    this.refreshFpsText();
    this.fpsTimerId = setInterval(() => {
      this.refreshFpsText();
      this.tryHideBootMask();
    }, 500);
  }

  /** 启动遮罩淡出：核心已出帧（实测帧率 > 0）后淡出，画面出现前不露出黑屏空窗；
   *  3 秒兜底强制淡出，避免核心无帧率统计时长期黑屏 */
  private tryHideBootMask(): void {
    if (this.bootMaskOpacity <= 0 || this.leavingPage) {
      return;
    }
    const timedOut = this.bootMaskDeadline > 0 && Date.now() >= this.bootMaskDeadline;
    if (retrohost.getFps() <= 0 && !timedOut) {
      return;
    }
    this.bootMaskDeadline = 0;
    this.getUIContext().animateTo({ duration: 400, curve: Curve.EaseOut }, (): void => {
      this.bootMaskOpacity = 0;
    });
  }

  /** 停止帧率轮询（离开页面时调用） */
  private stopFpsTimer(): void {
    if (this.fpsTimerId >= 0) {
      clearInterval(this.fpsTimerId);
      this.fpsTimerId = -1;
    }
  }

  /** 即时存档到指定槽位（0-2），结果以提示反馈 */
  private saveToSlot(slot: number): void {
    try {
      retrohost.saveState(slot);
      this.activeSlot = slot; // 当前进度对应槽位
      this.refreshSlotStates();
      this.showTip($r('app.string.game_saved_to_slot', slot + 1));
    } catch (error) {
      const err = error as BusinessError;
      this.showTip($r('app.string.game_save_failed', err.message));
    }
  }

  /** 从指定槽位读档（0-2） */
  private loadFromSlot(slot: number): void {
    try {
      retrohost.loadState(slot);
      this.activeSlot = slot; // 当前进度对应槽位
      this.refreshSlotStates();
      this.showTip($r('app.string.game_loaded_slot', slot + 1));
    } catch (error) {
      const err = error as BusinessError;
      this.showTip($r('app.string.game_load_failed', err.message));
    }
  }

  /** 长按槽位删除该槽存档（含 .auto 标记）：用于清理早期版本遗留的坏档 */
  private deleteSlotSave(slot: number): void {
    const path = this.statePathOf(slot);
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
      const marker = `${path}.auto`;
      if (fs.accessSync(marker)) {
        fs.unlinkSync(marker);
      }
      if (this.activeSlot === slot) {
        this.activeSlot = -1;
      }
      this.lastDeleteAt = Date.now(); // 删除后短时忽略点击（长按抬手会误触 onClick）
      this.refreshSlotStates();
      this.showTip($r('app.string.game_slot_deleted', slot + 1));
    } catch (error) {
      const err = error as BusinessError;
      this.showTip($r('app.string.game_delete_failed', err.message));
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

  /** 内容是否横屏布局（orientationMode：auto=默认横屏 / portrait=竖屏）。
   *  窗口恒竖屏、永不转屏（杜绝窗口级旋转动画与转场交叠闪烁）；
   *  横屏游戏由页面内容整体旋转 90° 呈现，用户逆时针横持手机观看 */
  private isContentLandscape(): boolean {
    return this.orientationMode !== 'portrait';
  }

  /** 是否竖屏内容（竖屏专用布局：画面在顶部显示、手柄层随之上移） */
  private isPortrait(): boolean {
    return !this.isContentLandscape();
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

  /** 开始/选择横屏时的层内 y（vp）：帧率显示底部与方向键组顶部之间的中点 */
  private startSelectY(): number {
    const layerTop = this.screenH - 18 - 170 * this.padScale;
    const dirTop = layerTop + 5 * this.padScale; // 方向键组顶部（中心 85·s，半径 80·s）
    const frameBottom = 53; // 顶栏帧率胶囊底边（内容坐标，vp；实测顶栏高度）
    return (dirTop + frameBottom) * 0.5 - layerTop;
  }

  /** 开始/选择中心 x（vp）：竖屏屏幕居中；
   *  横屏并排于方向键中心两侧，两个胶囊之间留 20vp 间距 */
  private startSelectX(isStart: boolean): number {
    if (this.isPortrait()) {
      return 0.5 * this.screenW;
    }
    const offset = 28 * this.padScale + 5; // 半宽 28·s + 半间距 5（边缘间距 10vp）
    return this.dirBaseX() + (isStart ? -offset : offset);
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
      case 1: // 开始（竖屏：中点上方；横屏：方向键组正上方并排）
        halfW = 28 * s;
        halfH = 15 * s;
        ox = this.padStartDx;
        oy = this.padStartDy;
        if (this.isPortrait()) {
          baseY = this.screenH - 18 - 170 * s + this.padCenterY() - (15 * s + 5);
        } else {
          baseX = this.startSelectX(true);
          baseY = this.screenH - 18 - 170 * s + this.startSelectY();
        }
        break;
      case 2: // 选择（竖屏：中点下方；横屏：方向键组正上方并排）
        halfW = 28 * s;
        halfH = 15 * s;
        ox = this.padSelectDx;
        oy = this.padSelectDy;
        if (this.isPortrait()) {
          baseY = this.screenH - 18 - 170 * s + this.padCenterY() + (15 * s + 5);
        } else {
          baseX = this.startSelectX(false);
          baseY = this.screenH - 18 - 170 * s + this.startSelectY();
        }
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

  /** 重置按键位置：全部恢复默认布局并保存（此后本游戏固定默认布局，不跟随全局） */
  private resetPadLayout(): void {
    this.editDragGroup = -1;
    this.padCustomized = true;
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
    this.showTip($r('app.string.game_pad_layout_reset'));
  }

  /** 按内容方向换算布局尺寸：横屏内容（整体旋转 90°）的布局宽高 = 窗口宽高互换 */
  private applyLayoutSize(windowW: number, windowH: number): void {
    if (this.isContentLandscape()) {
      this.screenW = windowH;
      this.screenH = windowW;
    } else {
      this.screenW = windowW;
      this.screenH = windowH;
    }
  }

  /** 刷新布局尺寸（vp）：先用 display 同步兜底（首帧即正确），再用窗口实际尺寸修正；
   *  并注册 windowSizeChange 监听（仅一次），尺寸变化后贴边布局自动重算 */
  private refreshScreenSize(): void {
    try {
      const disp = display.getDefaultDisplaySync();
      const dPx = disp.densityPixels > 0 ? disp.densityPixels : 3;
      if (disp.width > 0 && disp.height > 0) {
        this.applyLayoutSize(disp.width / dPx, disp.height / dPx);
      }
    } catch (error) {
      // display 取失败：沿用当前值，等待窗口尺寸修正
    }
    window.getLastWindow(getContext(this))
      .then((win: window.Window) => {
        const rect = win.getWindowProperties().windowRect;
        const disp = display.getDefaultDisplaySync();
        const pxPerVp = disp.densityPixels > 0 ? disp.densityPixels : 3;
        this.applyLayoutSize(rect.width / pxPerVp, rect.height / pxPerVp);
        if (!this.sizeListenerBound) {
          this.sizeListenerBound = true;
          win.on('windowSizeChange', (size: window.Size) => {
            // 去抖 150ms：全屏切换期间回调多次，稳定后一次更新
            if (this.sizeDebounceId >= 0) {
              clearTimeout(this.sizeDebounceId);
            }
            this.sizeDebounceId = setTimeout((): void => {
              this.sizeDebounceId = -1;
              const d = display.getDefaultDisplaySync();
              const px = d.densityPixels > 0 ? d.densityPixels : 3;
              this.applyLayoutSize(size.width / px, size.height / px);
            }, 150);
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
    // 屏幕位移 → 布局（内容）坐标系位移：横屏内容为竖屏窗口内顺时针
    // 旋转 90° 呈现，逆变换 layoutDx = screenDy、layoutDy = -screenDx
    const rawDx = touch.screenX - this.lastEditScreenX;
    const rawDy = touch.screenY - this.lastEditScreenY;
    this.lastEditScreenX = touch.screenX;
    this.lastEditScreenY = touch.screenY;
    const dx = this.isContentLandscape() ? rawDy : rawDx;
    const dy = this.isContentLandscape() ? -rawDx : rawDy;
    // 实际拖动过按键：标记本游戏布局已自定义（此后不再跟随全局布局）
    this.padCustomized = true;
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
    // 完成调整：保存按键布局（仅当前游戏生效，每游戏存档）
    this.persistSettings();
    this.showTip($r('app.string.game_pad_layout_saved'));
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
      showFps: this.gameShowFps,
      padCustomized: this.padCustomized,
      offsetsPortrait: this.offsetsPortrait,
      offsetsLandscape: this.offsetsLandscape,
    };
    saveGameSettings(getContext(this).filesDir, this.romTitle, settings);
  }

  /** 应用屏幕与画面设置到原生渲染层（实时生效） */
  private applyScreenSettings(): void {
    retrohost.setDisplay(this.screenScale, ratioModeOf(this.screenRatio));
  }

  /** 下发应用级画面参数（纹理过滤 / 滤镜与强度）；须在 init 之后调用 */
  private applyPictureSettings(): void {
    retrohost.setTextureFilter(this.pictureTexture === 'linear');
    retrohost.setScreenFilter(this.pictureFilter, this.pictureIntensity);
  }

  /** 退出游戏：自动存档 → 停核 → 返回详情页 → 转场期间恢复系统栏/方向跟随。
   *  窗口恒竖屏无转屏动画，退出即两竖屏页面间的普通转场，无旋转中间态。 */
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
    // 返回后恢复系统栏/退出全屏/方向跟随：详情页转场动画掩盖布局变化，
    // 避免 Game 页可见时内容区缩小挤压游戏画面；留 200ms 让转场先启动
    setTimeout((): void => {
      this.restoreBars();
    }, 200);
  }

  /** 退出前确认弹层（页面内自绘：系统 AlertDialog 是窗口级组件，
   *  不随页面内容旋转，横屏游戏时文字会躺倒） */
  private confirmExitGame(): void {
    this.showExitConfirm = true;
  }

  /** 系统返回手势：拦截并弹层确认退出（启动失败时直接返回） */
  onBackPress(): boolean {
    if (this.loadError !== '') {
      return false; // 启动失败页：无对局，无需确认
    }
    this.confirmExitGame();
    return true; // 拦截手势，由弹层决定是否退出
  }

  /** 应用窗口级沉浸全屏（隐藏状态栏与底部导航条，画面铺满整屏）+ 锁定窗口竖屏：
   *  窗口永不转屏（杜绝转屏动画与页面转场交叠闪烁），
   *  横屏游戏由内容整体旋转 90° 呈现 */
  private applyImmersive(): void {
    window.getLastWindow(getContext(this))
      .then((win: window.Window) => {
        // 布局切全屏的中间态露出窗口背景：预先设为游戏页黑底，进入无闪白
        win.setWindowBackgroundColor('#000000');
        // 禁用系统侧滑返回手势：游戏中边缘滑动易误触拖出返回预览动画干扰操作，
        // 退出统一走页内退出按钮；物理返回键仍经 onBackPress 弹确认层
        win.setGestureBackEnabled(false);
        // 隐藏状态栏与底部多任务导航条，窗口全屏布局：画面铺满整屏（含原状态栏区域）
        win.setWindowLayoutFullScreen(true);
        win.setWindowSystemBarEnable([]);
        win.setPreferredOrientation(window.Orientation.PORTRAIT);
        // 状态栏高度：隐藏成功后避让区为 0（竖屏浮层无需避让）；
        // 个别设备隐藏失败时仍有高度，浮层照常避让
        this.statusBarH = px2vp(win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height);
      })
      .catch(() => {
        // 全屏设置失败不阻断游戏
      });
  }

  /** 切换横竖屏内容（立即生效并持久化到每游戏设置；两方向按键布局各自独立）：
   *  窗口方向不变，仅内容布局（尺寸互换 + 旋转 90°）切换，无转屏动画 */
  private toggleOrientation(): void {
    this.syncActiveOffsetsFromState(); // 先保存当前方向的未落盘编辑
    this.orientationMode = this.orientationMode === 'portrait' ? 'auto' : 'portrait';
    this.applyActiveOffsetsToState(); // 应用新方向的按键布局
    this.refreshScreenSize(); // 布局尺寸按新内容方向重算（宽高互换）
    this.persistSettings();
    this.showTip(this.orientationMode === 'portrait'
      ? $r('app.string.game_switched_portrait')
      : $r('app.string.game_switched_landscape'));
  }

  /** 返回后恢复系统栏与避让布局、方向跟随系统：在详情页转场期间执行，转场动画掩盖布局变化。
   *  白闪根除：退出全屏布局收缩重绘的瞬间，状态栏区域短暂露出窗口背景——
   *  将窗口背景设为详情页头部渐变顶色（GameDetail 经 AppStorage 传入），
   *  露出的颜色与渐变无缝衔接，不再闪 page_background 浅灰白；
   *  状态栏样式由 GameDetail onShown 的 setStatusBarTransparent 接管恢复 */
  private restoreBars(): Promise<void> {
    const headerTop = AppStorage.get<string>('detailHeaderTopColor') ?? '#387CDF';
    return window.getLastWindow(getContext(this))
      .then((win: window.Window): Promise<void> => {
        win.setGestureBackEnabled(true); // 恢复系统侧滑返回手势
        win.setWindowBackgroundColor(headerTop);
        // 先恢复系统栏显示再退出全屏布局：退出时状态栏已就位
        win.setWindowSystemBarEnable(['status', 'navigation']);
        win.setWindowLayoutFullScreen(false);
        return win.setPreferredOrientation(window.Orientation.UNSPECIFIED);
      })
      .catch(() => {
        // 恢复失败不阻断退出
      });
  }

  /** 用户已离开页面（aboutToDisappear 置位）：异步启动链路在 await 后中止，防止 stop 后再次拉起核心 */
  private leavingPage: boolean = false;

  /** 启动链路：初始化 → 画面设置 → 加载核心 → 加载 ROM → 开始运行。
   *  启动后按设置自动读档（槽位为空时不阻断游戏），遮罩在出帧后淡出。 */
  private async launchGame(): Promise<void> {
    try {
      retrohost.init(getContext(this).filesDir);
      this.applyScreenSettings();
      this.applyPictureSettings();
      if (!retrohost.loadCore(this.coreId)) {
        throw new Error(CORE_LOAD_FAILED_MARK);
      }
      retrohost.loadRom(this.romPath); // 失败时原生层抛错，进入 catch
      retrohost.start();
      this.startFpsTimer(); // 帧率轮询（顶栏红色帧率显示，同时驱动遮罩淡出）
      // 遮罩：出帧后由帧率轮询触发淡出；3 秒兜底避免核心无帧率统计时长期黑屏
      this.bootMaskDeadline = Date.now() + 3000;
      this.tryHideBootMask();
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
      this.loadError = err.message === CORE_LOAD_FAILED_MARK
        ? $r('app.string.game_core_load_failed')
        : err.message;
      this.bootMaskOpacity = 0; // 启动失败：隐藏遮罩，露出失败页
    }
  }

  aboutToAppear(): void {
    // 解析路由参数
    const params = router.getParams() as RouterParam;
    if (params === null || params === undefined) {
      this.loadError = $r('app.string.game_missing_params');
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
    this.pictureTexture = appSettings.textureFilter;
    this.pictureFilter = appSettings.screenFilter;
    this.pictureIntensity = appSettings.filterIntensity;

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
    // 按键布局：游戏内编辑过的游戏（padCustomized）用每游戏自己的布局；
    // 未自定义时跟随应用级全局布局（「我的 → 按键布局」页设置，对全部此类游戏生效）；
    // 横竖屏两份偏移（互不影响），应用当前方向的那份
    this.padCustomized = settings.padCustomized;
    if (this.padCustomized) {
      this.offsetsPortrait = settings.offsetsPortrait;
      this.offsetsLandscape = settings.offsetsLandscape;
    } else {
      this.offsetsPortrait = appSettings.padOffsetsPortrait;
      this.offsetsLandscape = appSettings.padOffsetsLandscape;
    }
    this.applyActiveOffsetsToState();
    this.applyImmersive();
    this.refreshScreenSize(); // 初始布局尺寸（编辑态拖拽钳制基准）

    // 启动链路（异步：加载核心与 ROM 可能耗时，遮罩在此期间保持）
    this.launchGame();
  }

  aboutToDisappear(): void {
    // 停止帧率轮询
    this.stopFpsTimer();
    // 清理窗口尺寸去抖与提示条定时器
    if (this.sizeDebounceId >= 0) {
      clearTimeout(this.sizeDebounceId);
      this.sizeDebounceId = -1;
    }
    if (this.tipTimerId >= 0) {
      clearTimeout(this.tipTimerId);
      this.tipTimerId = -1;
    }
    // 离开页面：异步启动链路在资源等待后中止
    this.leavingPage = true;
    // 离开页面兜底停止（正常路径已在 exitGame 停止，重复调用幂等安全）
    retrohost.stop();
    // 恢复系统栏、非全屏与方向跟随（兜底：正常退出路径已在
    // exitGame 返回后恢复，此处仅覆盖异常退出场景）
    this.restoreBars();
  }

  /** 页面完全显示后兜底重申沉浸样式（幂等）：从后台/其他页面返回时保持全屏与透明状态栏 */
  onPageShow(): void {
    if (this.romPath !== '') {
      this.applyImmersive();
    }
  }

  /** 互斥打开浮层：设置面板 / 即时存档弹窗 / 编辑按键悬浮面板
   *  三者同一时间只显示一个，打开其一关闭其余 */
  private openExclusive(which: string): void {
    this.showSettingsPanel = which === 'settings';
    this.showSlotDialog = which === 'slots';
    this.showPadEditPanel = which === 'padEdit';
  }

  /** 面板关闭时复位滑杆调节态（防止拖动被中断导致面板停留在隐藏态）；
   *  浮层互斥由 openExclusive 统一管理，此处不再联动关闭其它浮层 */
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
          PadButton({ labelText: '\u25B2', labelRotate: 0, buttonDiameter: 52 * this.padScale,
            onButtonTouch: (down: boolean) => this.touchPadButton(PAD_UP, down) })
        }
        GridItem() { Text('').width(1).height(1) }
        GridItem() {
          PadButton({ labelText: '\u25B2', labelRotate: 270, buttonDiameter: 52 * this.padScale,
            onButtonTouch: (down: boolean) => this.touchPadButton(PAD_LEFT, down) })
        }
        GridItem() { Text('').width(1).height(1) }
        GridItem() {
          PadButton({ labelText: '\u25B2', labelRotate: 90, buttonDiameter: 52 * this.padScale,
            onButtonTouch: (down: boolean) => this.touchPadButton(PAD_RIGHT, down) })
        }
        GridItem() { Text('').width(1).height(1) }
        GridItem() {
          PadButton({ labelText: '\u25B2', labelRotate: 180, buttonDiameter: 52 * this.padScale,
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

  /** ABXY 面键标签：各核心统一显示字母 */
  private faceLabel(letter: string): string {
    return letter;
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
        Text($r('app.string.game_start'))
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
      .position({ x: this.startSelectX(true),
        y: this.isPortrait() ? this.padCenterY() - (15 * this.padScale + 5) : this.startSelectY() })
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
        Text($r('app.string.game_select'))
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
      .position({ x: this.startSelectX(false),
        y: this.isPortrait() ? this.padCenterY() + (15 * this.padScale + 5) : this.startSelectY() })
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
      PadButton({ labelText: this.faceLabel('X'), buttonDiameter: 52 * this.padScale,
        editable: this.editMode,
        onButtonTouch: (down: boolean) => this.touchPadButton(PAD_X, down),
        onDragTouch: (event: TouchEvent) => this.handleEditTouch(event, 5) })
        .position({ x: this.abxyBaseX(), y: 85 * this.padScale - 160 * this.padScale / 3 })
        .markAnchor({ x: 26 * this.padScale, y: 26 * this.padScale })
        .translate({ x: this.padXDx, y: this.padXDy })
        .zIndex(this.isEditTop(5) ? 100 : 1)

      PadButton({ labelText: this.faceLabel('Y'), buttonDiameter: 52 * this.padScale,
        editable: this.editMode,
        onButtonTouch: (down: boolean) => this.touchPadButton(PAD_Y, down),
        onDragTouch: (event: TouchEvent) => this.handleEditTouch(event, 6) })
        .position({ x: this.abxyBaseX() - 160 * this.padScale / 3, y: 85 * this.padScale })
        .markAnchor({ x: 26 * this.padScale, y: 26 * this.padScale })
        .translate({ x: this.padYDx, y: this.padYDy })
        .zIndex(this.isEditTop(6) ? 100 : 1)

      PadButton({ labelText: this.faceLabel('A'), buttonDiameter: 52 * this.padScale,
        editable: this.editMode,
        onButtonTouch: (down: boolean) => this.touchPadButton(PAD_A, down),
        onDragTouch: (event: TouchEvent) => this.handleEditTouch(event, 3) })
        .position({ x: this.abxyBaseX() + 160 * this.padScale / 3, y: 85 * this.padScale })
        .markAnchor({ x: 26 * this.padScale, y: 26 * this.padScale })
        .translate({ x: this.padADx, y: this.padADy })
        .zIndex(this.isEditTop(3) ? 100 : 1)

      PadButton({ labelText: this.faceLabel('B'), buttonDiameter: 52 * this.padScale,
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
    .border({ width: 1, color: '#FFD54F' }) // 与按键编辑态描边同色
    .onTouch((event: TouchEvent) => {
      this.handleEditTouch(event, group);
    })
  }

  /** 面板小节标题 */
  @Builder
  private panelSection(title: ResourceStr) {
    Text(title)
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .margin({ top: 12, bottom: 2 })
  }

  /** 面板列表项 */
  @Builder
  private panelItem(label: ResourceStr, fontColor: ResourceColor, onTap: () => void) {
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

  /** 存/读档槽位按钮：槽号 + 保存时间/空槽位，高亮当前进度所在槽位；
   *  长按删除该槽存档（清理坏档入口） */
  @Builder
  private slotCell(slot: number, isSave: boolean) {
    Column({ space: 2 }) {
      Row({ space: 4 }) {
        Text($r('app.string.game_slot_n', slot + 1))
          .fontSize(12)
          .fontWeight(this.activeSlot === slot ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.activeSlot === slot ? $r('app.color.accent_primary') : $r('app.color.text_primary'))
        if (this.activeSlot === slot) {
          Text($r('app.string.game_current'))
            .fontSize(9)
            .fontColor($r('app.color.accent_primary'))
        }
        if (this.slotHasSave[slot]) {
          Text($r('app.string.game_long_press_delete'))
            .fontSize(9)
            .fontColor($r('app.color.text_secondary'))
        }
      }
      Text(this.slotTimeLabels[slot])
        .fontSize(10)
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .borderRadius(10)
    .backgroundColor(this.activeSlot === slot ? $r('app.color.page_background') : Color.Transparent)
    .border({
      width: 1,
      color: this.activeSlot === slot ? $r('app.color.accent_primary') : $r('app.color.divider_color'),
    })
    .onClick(() => {
      // 长按删除后的抬手点击忽略（避免误触存/读档）
      if (Date.now() - this.lastDeleteAt < 800) {
        return;
      }
      if (isSave) {
        this.saveToSlot(slot);
      } else {
        this.loadFromSlot(slot);
      }
    })
    .gesture(LongPressGesture({ repeat: false })
      .onAction(() => {
        if (this.slotHasSave[slot]) {
          this.deleteSlotSave(slot);
        }
      }))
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
          Text($r('app.string.game_settings'))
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
            // —— 即时存档 + 编辑按键位置（按钮形态：上文字下图标；点击各弹存/读档与按键编辑弹窗）——
            // （拖动滑杆预览时隐藏但保留占位）
            Column() {
              Row({ space: 10 }) {
                Column({ space: 5 }) {
                  Text($r('app.string.game_instant_save_load'))
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.text_primary'))
                  Text('💾')
                    .fontSize(24)
                    .lineHeight(26)
                }
                .layoutWeight(1)
                .height(76)
                .justifyContent(FlexAlign.Center)
                .borderRadius(12)
                .backgroundColor($r('app.color.divider_color'))
                .onClick(() => {
                  this.refreshSlotStates(); // 打开弹窗前刷新各槽位存档状态
                  this.openExclusive('slots');
                })

                Column({ space: 5 }) {
                  Text($r('app.string.game_edit_buttons'))
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.text_primary'))
                  Text('🎮')
                    .fontSize(24)
                    .lineHeight(26)
                }
                .layoutWeight(1)
                .height(76)
                .justifyContent(FlexAlign.Center)
                .borderRadius(12)
                .backgroundColor($r('app.color.divider_color'))
                .onClick(() => {
                  // 互斥关闭设置面板/即时存档弹窗，打开悬浮编辑面板（与手柄同层，非模态）
                  this.openExclusive('padEdit');
                  if (!this.editMode) {
                    this.toggleEditMode(); // 直接进入编辑模式：立即可拖动按键调整位置
                  }
                })
              }
              .width('100%')
              .margin({ top: 12 })
              .alignItems(VerticalAlign.Top)

              // —— 屏幕与画面（小节标题与比例选项；拖动滑杆预览时隐藏） ——
              this.panelSection($r('app.string.game_screen_and_display'))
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
              Text($r('app.string.game_screen_size'))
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

            // —— 帧率显示（仅本游戏；全局开关在设置页，单游戏关闭不影响其它游戏） ——
            Row() {
              Text($r('app.string.game_fps_display'))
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
      // 竖屏内容：面板顶部下移避让常显状态栏图标
      .padding({ left: 16, right: 16, top: this.isPortrait() ? this.statusBarH + 14 : 14, bottom: 20 })
      .backgroundColor(this.adjustKind === 0 ? $r('app.color.card_background') : Color.Transparent)
      .transition(TransitionEffect.translate({ x: 320 })
        .animation({ duration: 220, curve: Curve.FastOutSlowIn }))
    }
    .width('100%')
    .height('100%')
  }

  /** 即时存档/读档弹窗：设置面板「即时存档」按钮点开（页面内自绘，随内容方向旋转）。
   *  存档/读档左右两列，各含 10 个槽位（复用 slotCell：点击存/读档、长按删除） */
  @Builder
  private slotDialog() {
    Column() {
      Column() {
        // 标题栏
        Row() {
          Text($r('app.string.game_instant_save_load'))
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          Text('✕')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
            .width(28)
            .height(28)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.showSlotDialog = false;
            })
        }
        .width('100%')

        // 存/读档两列（可滚动；小屏/横屏内容下槽位滚动查看）
        Scroll() {
          Row({ space: 8 }) {
            Column({ space: 4 }) {
              Text($r('app.string.game_save'))
                .fontSize(11)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .textAlign(TextAlign.Start)
              ForEach(this.slotIndexList, (slot: number) => {
                this.slotCell(slot, true)
              }, (slot: number) => `save${slot}`)
            }
            .layoutWeight(1)

            Column({ space: 4 }) {
              Text($r('app.string.game_load'))
                .fontSize(11)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .textAlign(TextAlign.Start)
              ForEach(this.slotIndexList, (slot: number) => {
                this.slotCell(slot, false)
              }, (slot: number) => `load${slot}`)
            }
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
        }
        .layoutWeight(1)
        .width('100%')
        .margin({ top: 6 })
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width(320)
      .constraintSize({ maxHeight: '70%' })
      .padding({ left: 16, right: 16, top: 14, bottom: 14 })
      .borderRadius(16)
      .backgroundColor($r('app.color.card_background'))
      .onClick(() => {
        // 拦截冒泡：点卡片不触发外层遮罩关闭
      })
      // 卡片弹入/收起：透明度 + 缩放（0.92→1），系统弹窗式手感
      .transition(TransitionEffect.OPACITY
        .combine(TransitionEffect.scale({ x: 0.92, y: 0.92 }))
        .animation({ duration: 220, curve: Curve.FastOutSlowIn }))
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Center)
    // 竖屏内容：弹窗顶部下移避让常显状态栏图标
    .padding({ top: this.isPortrait() ? this.statusBarH + 8 : 8 })
    .backgroundColor('rgba(0,0,0,0.6)')
    .onClick(() => {
      this.showSlotDialog = false; // 点遮罩关闭
    })
    // 遮罩单独渐变（与卡片缩放解耦，各自节奏）
    .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseOut }))
  }

  /** 编辑按键位置悬浮面板：设置面板「编辑按键位置」按钮点开。
   *  与虚拟手柄同层级的悬浮布局（非模态、无遮罩，build Stack 中注册于手柄层之后），
   *  显示时可直接拖动按键实时调整位置；悬浮于屏幕顶部居中，不遮挡底部手柄。
   *  紧凑布局：按键大小/透明度滑杆（拖动实时预览手柄）、摇杆控制方向与整组位置调整并列、
   *  重置与编辑/完成按钮并列。点击「编辑按键布局」切换编辑模式且面板保持显示 */
  @Builder
  private padEditPanel() {
    Column({ space: 6 }) {
      // —— 按键大小（拖动实时预览手柄，松手保存） ——
      Row({ space: 8 }) {
        Text($r('app.string.game_button_size'))
          .fontSize(12)
          .fontColor($r('app.color.text_primary'))
          .width(58)
        Row() {
          Slider({ value: this.padScale, min: 0.7, max: 1.4, step: 0.05 })
            .layoutWeight(1)
            .onChange((value: number, mode: SliderChangeMode) => {
              this.padScale = value;
              if (mode === SliderChangeMode.End) {
                this.persistSettings();
              }
            })
        }
        .layoutWeight(1)
        .padding({ left: 6, right: 6 })
        .borderRadius(18)
        Text(`${Math.round(this.padScale * 100)}%`)
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
          .width(36)
          .textAlign(TextAlign.End)
      }
      .width('100%')

      // —— 按键透明度（拖动实时预览手柄，松手保存） ——
      Row({ space: 8 }) {
        Text($r('app.string.game_button_opacity'))
          .fontSize(12)
          .fontColor($r('app.color.text_primary'))
          .width(58)
        Row() {
          Slider({ value: this.padOpacity, min: 0.15, max: 1.0, step: 0.05 })
            .layoutWeight(1)
            .onChange((value: number, mode: SliderChangeMode) => {
              this.padOpacity = value;
              if (mode === SliderChangeMode.End) {
                this.persistSettings();
              }
            })
        }
        .layoutWeight(1)
        .padding({ left: 6, right: 6 })
        .borderRadius(18)
        Text(`${Math.round(this.padOpacity * 100)}%`)
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
          .width(36)
          .textAlign(TextAlign.End)
      }
      .width('100%')

      // —— 摇杆控制方向 + 整组位置调整（一行并列） ——
      Row({ space: 14 }) {
        Row({ space: 6 }) {
          Text($r('app.string.game_stick_direction'))
            .fontSize(12)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.useStick })
            .selectedColor($r('app.color.accent_primary'))
            .onChange((isOn: boolean) => {
              this.useStick = isOn;
              this.persistSettings();
            })
        }
        .layoutWeight(1)

        Row({ space: 6 }) {
          Text($r('app.string.game_group_adjust'))
            .fontSize(12)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.groupEditDrag })
            .selectedColor($r('app.color.accent_primary'))
            .onChange((isOn: boolean) => {
              this.groupEditDrag = isOn;
            })
        }
        .layoutWeight(1)
      }
      .width('100%')

      // —— 重置按键位置 + 编辑按键/完成编辑（一行并列） ——
      Row({ space: 10 }) {
        Button($r('app.string.game_reset_button_layout'))
          .fontSize(12)
          .layoutWeight(1)
          .height(34)
          .borderRadius(10)
          .backgroundColor($r('app.color.divider_color'))
          .fontColor($r('app.color.text_primary'))
          .onClick(() => {
            this.resetPadLayout();
          })

        Button(this.editMode
          ? $r('app.string.game_finish_editing')
          : $r('app.string.game_edit_button_layout'))
          .fontSize(12)
          .layoutWeight(1)
          .height(34)
          .borderRadius(10)
          .backgroundColor($r('app.color.accent_primary'))
          .fontColor(Color.White)
          .onClick(() => {
            // 切换编辑模式；面板无关闭按钮，完成编辑时一并收起面板
            this.toggleEditMode();
            if (!this.editMode) {
              this.showPadEditPanel = false;
            }
          })
      }
      .width('100%')
    }
    .width(320)
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .borderRadius(14)
    .backgroundColor($r('app.color.card_background'))
    .border({ width: 1, color: $r('app.color.divider_color') })
    // 悬浮于屏幕顶部居中（与手柄同层级注册，不遮挡底部手柄，可边显示边拖动按键）；
    // 竖屏内容：下移避让常显状态栏图标
    .position({ x: '50%', y: this.isPortrait() ? this.statusBarH + 8 : 8 })
    .markAnchor({ x: '50%', y: 0 })
    // 面板浮现/收起：透明度 + 缩放（0.94→1）
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.scale({ x: 0.94, y: 0.94 }))
      .animation({ duration: 200, curve: Curve.FastOutSlowIn }))
  }

  build() {
    // 显示层级（自下而上）：③ 游戏画面 → ② 顶栏（返回/标题/暂停）+ ⚙ 设置按钮
    // → ① 虚拟手柄（方向键/摇杆、开始/选择、A/B/X/Y）→ 弹层（暂停/错误/提示/退出确认/设置面板）
    // 竖屏内容：画面区置顶（4:3），手柄层上移至画面下方；横屏内容：画面铺满、手柄贴底
    // （横屏内容在竖屏窗口内整体旋转 90° 呈现，布局坐标系宽高与窗口互换）
    Stack({ alignContent: this.isPortrait() ? Alignment.TopStart : Alignment.BottomStart }) {
      // ---------- 第三层：游戏画面（竖屏内容置顶：距顶 100vp 的 4:3 区域；横屏内容铺满全屏） ----------
      XComponent({ id: 'gameSurface', type: XComponentType.SURFACE, libraryname: 'retrohost' })
        .width('100%')
        .height(this.isPortrait() ? this.portraitVideoH() : '100%')
        .backgroundColor(Color.Black)
        .position({ x: 0, y: this.isPortrait() ? PORTRAIT_VIDEO_TOP : 0 })

      // ---------- 第二层：顶栏（返回 / 标题 / 暂停），悬浮于画面之上 ----------
      // ---------- 第二层：右侧悬浮设置按钮（与顶栏同层，位于手柄之下） ----------
      Row({ space: 8 }) {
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

        // Text($r('app.string.game_finish_editing'))
        //   .fontSize(13)
        //   .fontColor(Color.White)
        //   .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        //   .borderRadius(14)
        //   .backgroundColor('rgba(255,255,255,0.18)')
        //   .visibility(this.editMode ? Visibility.Visible : Visibility.Hidden)
        //   .onClick(()=>{
        //     this.toggleEditMode();
        //   })

        // 横竖屏切换：点击在横屏/竖屏间切换（立即生效并持久化）
        Text(this.orientationMode === 'portrait'
          ? $r('app.string.game_landscape')
          : $r('app.string.game_portrait'))
          .fontSize(13)
          .fontColor(Color.White)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor('rgba(255,255,255,0.18)')
          .onClick(() => {
            this.toggleOrientation();
          })

        Text($r('app.string.game_settings'))
          .fontSize(13)
          .fontColor(Color.White)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor('rgba(255,255,255,0.18)')
          .onClick(() => {
            this.refreshSlotStates(); // 打开面板前刷新各槽位存档状态
            this.openExclusive('settings');
          })
        Text($r('app.string.game_exit'))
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
      // 竖屏内容：个别设备状态栏隐藏失败时顶栏下移避让（statusBarH>0）；
      // 横屏内容：布局顶部对应物理左侧，无状态栏叠压，保持原内边距
      .padding({ left: 20, right: 20, top: this.isPortrait() ? this.statusBarH + 20 : 20, bottom: 20 })
      .backgroundColor(Color.Transparent)
      .position({ x: 0, y: 0 })



      // ---------- 第一层（最顶）：虚拟手柄（公共层：各按键同一显示层级） ----------
      if (this.showPad) {
        Column() {
          if (this.editMode) {
            Text(this.groupEditDrag
              ? $r('app.string.game_edit_hint_group_full')
              : $r('app.string.game_edit_hint_single_full'))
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

      // ---------- 编辑按键位置悬浮面板（与手柄同层级布局：非模态、无遮罩，
      // 显示时可直接拖动按键调整位置；悬浮于顶部居中，不遮挡底部手柄） ----------
      if (this.showPadEditPanel) {
        this.padEditPanel()
      }

      // ---------- 页面内提示条（横屏内容时替代系统 Toast：随内容方向旋转，不遮挡触摸） ----------
      if (this.tipMsg !== '') {
        Column() {
          Text(this.tipMsg)
            .fontSize(13)
            .fontColor(Color.White)
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            .borderRadius(16)
            .backgroundColor('rgba(0,0,0,0.75)')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Start)
        .alignItems(HorizontalAlign.Center)
        // 竖屏内容：提示条下移避让常显状态栏图标
        .padding({ top: this.isPortrait() ? this.statusBarH + 12 : 48 })
        .hitTestBehavior(HitTestMode.None)
        .transition(TransitionEffect.OPACITY.animation({ duration: 150 }))
      }

      // ---------- 暂停遮罩层（弹层，置顶） ----------
      if (this.paused) {
        Column({ space: 16 }) {
          Text($r('app.string.game_paused'))
            .fontSize(22)
            .fontColor(Color.White)
          Row({ space: 12 }) {
            Button($r('app.string.game_resume_game'))
              .backgroundColor($r('app.color.accent_primary'))
              .fontColor(Color.White)
              .onClick(() => {
                this.togglePause();
              })
            Button($r('app.string.game_quit_game'))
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
          Text($r('app.string.game_launch_failed'))
            .fontSize(20)
            .fontColor(Color.White)
          Text(this.loadError)
            .fontSize(14)
            .fontColor('rgba(255,255,255,0.8)')
            .textAlign(TextAlign.Center)
            .padding({ left: 32, right: 32 })
          Button($r('app.string.game_back'))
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

      // ---------- 退出确认弹层（页面内自绘：随内容方向旋转，文字方向正确） ----------
      if (this.showExitConfirm) {
        Column() {
          Column({ space: 14 }) {
            Text($r('app.string.game_quit_game'))
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text($r('app.string.game_exit_confirm_msg'))
              .fontSize(14)
              .fontColor($r('app.color.text_secondary'))
              .textAlign(TextAlign.Center)
            Row({ space: 12 }) {
              Button($r('app.string.game_resume_game'))
                .fontSize(14)
                .layoutWeight(1)
                .height(42)
                .borderRadius(12)
                .backgroundColor($r('app.color.divider_color'))
                .fontColor($r('app.color.text_primary'))
                .onClick(() => {
                  this.showExitConfirm = false;
                })
              Button($r('app.string.game_save_and_exit'))
                .fontSize(14)
                .layoutWeight(1)
                .height(42)
                .borderRadius(12)
                .backgroundColor($r('app.color.accent_primary'))
                .fontColor(Color.White)
                .onClick(() => {
                  this.showExitConfirm = false;
                  // 弹层淡出后再存档/停核（saveState/stop 为同步 NAPI 会阻塞渲染）
                  setTimeout(() => {
                    this.exitGame();
                  }, 250);
                })
            }
            .width('100%')
          }
          .width(320)
          .padding(22)
          .borderRadius(16)
          .backgroundColor($r('app.color.card_background'))
          .onClick(() => {
            // 拦截冒泡：点卡片不触发外层遮罩关闭
          })
          // 卡片弹入/收起：透明度 + 缩放（0.92→1），系统弹窗式手感
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.scale({ x: 0.92, y: 0.92 }))
            .animation({ duration: 220, curve: Curve.FastOutSlowIn }))
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('rgba(0,0,0,0.6)')
        .onClick(() => {
          this.showExitConfirm = false; // 点遮罩取消
        })
        // 遮罩单独渐变（与卡片缩放解耦，各自节奏）
        .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseOut }))
      }

      // ---------- 右侧设置面板（滑入，弹层置顶） ----------
      if (this.showSettingsPanel) {
        this.settingsPanel()
      }

      // ---------- 即时存档/读档弹窗（设置面板「即时存档」按钮点开，弹层置顶） ----------
      if (this.showSlotDialog) {
        this.slotDialog()
      }

      // ---------- 启动遮罩：核心 boot 期间显示，画面首帧出现后淡出 ----------
      if (this.bootMaskOpacity > 0) {
        Column({ space: 14 }) {
          LoadingProgress()
            .width(44)
            .height(44)
            .color(Color.White)
          Text($r('app.string.game_starting'))
            .fontSize(13)
            .fontColor('rgba(255,255,255,0.6)')
        }
        .justifyContent(FlexAlign.Center)
        .width('100%')
        .height('100%')
        .opacity(this.bootMaskOpacity)
        .backgroundColor(Color.Black)
      }
    }
    // 横屏内容：布局宽高 = 窗口宽高互换（旋转后包围盒恰好铺满竖屏窗口），
    // 整体顺时针旋转 90°（用户逆时针横持手机时内容正立）；
    // 竖屏内容：正常铺满，不旋转。
    // offset：横屏内容组件比窗口宽、比窗口矮，默认左上布局使旋转中心
    // 偏离窗口中心，需平移 (screenH-screenW)/2 使旋转后包围盒居中铺满
    // 组件级安全区延伸（全屏布局下无裁剪，等价安全；隐藏失败仍有系统栏时兜底铺满）
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .width(this.isContentLandscape() ? this.screenW : '100%')
    .height(this.isContentLandscape() ? this.screenH : '100%')
    .rotate(this.isContentLandscape()
      ? { angle: 90, centerX: '50%', centerY: '50%' }
      : { angle: 0, centerX: '50%', centerY: '50%' })
    .offset(this.isContentLandscape()
      ? { x: (this.screenH - this.screenW) / 2, y: (this.screenW - this.screenH) / 2 }
      : { x: 0, y: 0 })
    .backgroundColor(Color.Black)
  }

  /** 页面转场：进入 50ms 淡入（与启动遮罩衔接）；退出 0ms 立即消失 ——
   *  任何时长的退出动画都会让旋转 90° 的横屏游戏内容与竖屏详情页在
   *  转场期间交叠渲染，立即消失可完全消除叠加 */
  pageTransition(): void {
    PageTransitionEnter({ duration: 50, curve: Curve.EaseOut })
      .opacity(0)
    PageTransitionExit({ duration: 0 })
  }
}
