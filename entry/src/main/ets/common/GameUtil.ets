/*
 * common/GameUtil.ets —— 游戏页面共享工具
 * 职责：
 *   1. 每游戏设置（GameSettingsData）按 ROM 文件名持久化为 JSON；
 *   2. 按键位置偏移按横屏/竖屏各存一份（PadOffsets），互不影响；
 *   3. 分类显示名、扩展名提取、文件大小格式化等公共工具。
 */

import { fileIo as fs } from '@kit.CoreFileKit';

/**
 * PadOffsets —— 单一屏幕方向（横屏或竖屏）的按键位置偏移。
 * padDirDx/Dy：方向键组偏移；padStartDx/Dy、padSelectDx/Dy、padA/B/X/YDx/Dy：
 * 开始/选择与 A/B/X/Y 各按键独立偏移（编辑模式单独拖拽）。
 */
export interface PadOffsets {
  padDirDx: number;
  padDirDy: number;
  padStartDx: number;
  padStartDy: number;
  padSelectDx: number;
  padSelectDy: number;
  padADx: number;
  padADy: number;
  padBDx: number;
  padBDy: number;
  padXDx: number;
  padXDy: number;
  padYDx: number;
  padYDy: number;
}

/** 默认按键偏移（全部归位，无自定义偏移） */
export function defaultPadOffsets(): PadOffsets {
  return {
    padDirDx: 0,
    padDirDy: 0,
    padStartDx: 0,
    padStartDy: 0,
    padSelectDx: 0,
    padSelectDy: 0,
    padADx: 0,
    padADy: 0,
    padBDx: 0,
    padBDy: 0,
    padXDx: 0,
    padXDy: 0,
    padYDx: 0,
    padYDy: 0,
  };
}

/**
 * GameSettingsData —— 每游戏设置数据模型。
 * showPad：游戏页是否显示虚拟手柄；
 * autoLoadSlot：启动后自动读档槽位（-1 关闭，0-2 对应槽 1-3）；
 * orientation：屏幕方向（'auto' 默认横屏 / 'portrait' 竖屏）；
 * swapPad：方向键与 A/B/X/Y 左右互换；
 * useStick：使用摇杆替代十字方向键（默认开）；
 * padScale：按键大小缩放（0.7-1.4）；
 * padOpacity：按键透明度（0.15-1.0）；
 * screenScale：画面大小缩放（0.6-1.5，1.0=适配）；
 * screenRatio：画面比例（'fit' 等比适配 / '43' 4:3 / '169' 16:9 / 'stretch' 拉伸铺满）；
 * showFps：本游戏帧率显示（仅影响本游戏，不影响其它游戏与全局开关）；
 * offsetsPortrait / offsetsLandscape：竖屏与横屏各自的按键位置偏移（互不影响）；
 * padCustomized：本游戏是否在游戏内自定义过按键布局。未自定义时游戏页使用
 * 应用级全局按键布局（PadLayout 页设置），自定义后使用本游戏自己的布局。
 */
export interface GameSettingsData {
  showPad: boolean;
  autoLoadSlot: number;
  orientation: string;
  swapPad: boolean;
  useStick: boolean;
  padScale: number;
  padOpacity: number;
  screenScale: number;
  screenRatio: string;
  showFps: boolean;
  padCustomized: boolean;
  offsetsPortrait: PadOffsets;
  offsetsLandscape: PadOffsets;
}

/**
 * GameSettingsRaw —— 设置 JSON 的原始结构（字段均可缺失）。
 * 兼容两种历史格式：旧版按键偏移平铺单份字段、新版横竖屏双份嵌套字段。
 */
interface GameSettingsRaw {
  showPad?: boolean;
  autoLoadSlot?: number;
  orientation?: string;
  swapPad?: boolean;
  useStick?: boolean;
  padScale?: number;
  padOpacity?: number;
  screenScale?: number;
  screenRatio?: string;
  showFps?: boolean;
  // 旧版单份按键偏移（平铺；仅迁移用）
  padDirDx?: number;
  padDirDy?: number;
  padStartDx?: number;
  padStartDy?: number;
  padSelectDx?: number;
  padSelectDy?: number;
  padADx?: number;
  padADy?: number;
  padBDx?: number;
  padBDy?: number;
  padXDx?: number;
  padXDy?: number;
  padYDx?: number;
  padYDy?: number;
  // 新版横竖屏双份按键偏移
  padCustomized?: boolean;
  offsetsPortrait?: PadOffsets;
  offsetsLandscape?: PadOffsets;
}

/** 校验并拷贝一份按键偏移原始数据（非法/缺失字段保持目标默认值） */
export function sanitizePadOffsets(raw: PadOffsets, out: PadOffsets): void {
  if (typeof raw.padDirDx === 'number') {
    out.padDirDx = raw.padDirDx;
  }
  if (typeof raw.padDirDy === 'number') {
    out.padDirDy = raw.padDirDy;
  }
  if (typeof raw.padStartDx === 'number') {
    out.padStartDx = raw.padStartDx;
  }
  if (typeof raw.padStartDy === 'number') {
    out.padStartDy = raw.padStartDy;
  }
  if (typeof raw.padSelectDx === 'number') {
    out.padSelectDx = raw.padSelectDx;
  }
  if (typeof raw.padSelectDy === 'number') {
    out.padSelectDy = raw.padSelectDy;
  }
  if (typeof raw.padADx === 'number') {
    out.padADx = raw.padADx;
  }
  if (typeof raw.padADy === 'number') {
    out.padADy = raw.padADy;
  }
  if (typeof raw.padBDx === 'number') {
    out.padBDx = raw.padBDx;
  }
  if (typeof raw.padBDy === 'number') {
    out.padBDy = raw.padBDy;
  }
  if (typeof raw.padXDx === 'number') {
    out.padXDx = raw.padXDx;
  }
  if (typeof raw.padXDy === 'number') {
    out.padXDy = raw.padXDy;
  }
  if (typeof raw.padYDx === 'number') {
    out.padYDx = raw.padYDx;
  }
  if (typeof raw.padYDy === 'number') {
    out.padYDy = raw.padYDy;
  }
}

/** 旧版单份平铺偏移 → 迁移为一份按键偏移（横竖屏共用初始值） */
function legacyPadOffsets(raw: GameSettingsRaw): PadOffsets {
  const out = defaultPadOffsets();
  if (typeof raw.padDirDx === 'number') {
    out.padDirDx = raw.padDirDx;
  }
  if (typeof raw.padDirDy === 'number') {
    out.padDirDy = raw.padDirDy;
  }
  if (typeof raw.padStartDx === 'number') {
    out.padStartDx = raw.padStartDx;
  }
  if (typeof raw.padStartDy === 'number') {
    out.padStartDy = raw.padStartDy;
  }
  if (typeof raw.padSelectDx === 'number') {
    out.padSelectDx = raw.padSelectDx;
  }
  if (typeof raw.padSelectDy === 'number') {
    out.padSelectDy = raw.padSelectDy;
  }
  if (typeof raw.padADx === 'number') {
    out.padADx = raw.padADx;
  }
  if (typeof raw.padADy === 'number') {
    out.padADy = raw.padADy;
  }
  if (typeof raw.padBDx === 'number') {
    out.padBDx = raw.padBDx;
  }
  if (typeof raw.padBDy === 'number') {
    out.padBDy = raw.padBDy;
  }
  if (typeof raw.padXDx === 'number') {
    out.padXDx = raw.padXDx;
  }
  if (typeof raw.padXDy === 'number') {
    out.padXDy = raw.padXDy;
  }
  if (typeof raw.padYDx === 'number') {
    out.padYDx = raw.padYDx;
  }
  if (typeof raw.padYDy === 'number') {
    out.padYDy = raw.padYDy;
  }
  return out;
}

/** 即时存档槽位总数（slot 0-9 对应槽 1-10；原生侧按槽号拼存档路径，无数量限制） */
export const SLOT_COUNT = 10;

/** 默认游戏设置（autoLoadSlot 默认槽 1：退出自动存档、启动自动读档） */
export function defaultGameSettings(): GameSettingsData {
  return {
    showPad: true,
    autoLoadSlot: 0,
    orientation: 'auto',
    swapPad: false,
    useStick: true, // 方向控制默认使用摇杆
    padScale: 1.0,
    padOpacity: 1.0,
    screenScale: 1.0,
    screenRatio: 'fit',
    showFps: true,
    padCustomized: false,
    offsetsPortrait: defaultPadOffsets(),
    offsetsLandscape: defaultPadOffsets(),
  };
}

/** 读取某 ROM 的设置（文件缺失或损坏时返回默认值；旧版单份偏移自动迁移为双份） */
export function loadGameSettings(filesDir: string, romName: string): GameSettingsData {
  const result = defaultGameSettings();
  try {
    const path = `${filesDir}/settings/${romName}.json`;
    if (!fs.accessSync(path)) {
      return result;
    }
    const raw = JSON.parse(fs.readTextSync(path)) as GameSettingsRaw;
    if (typeof raw.showPad === 'boolean') {
      result.showPad = raw.showPad;
    }
    if (typeof raw.autoLoadSlot === 'number' && Number.isInteger(raw.autoLoadSlot)
      && raw.autoLoadSlot >= -1 && raw.autoLoadSlot < SLOT_COUNT) {
      result.autoLoadSlot = raw.autoLoadSlot;
    }
    if (raw.orientation === 'landscape' || raw.orientation === 'portrait') {
      result.orientation = raw.orientation;
    }
    if (typeof raw.swapPad === 'boolean') {
      result.swapPad = raw.swapPad;
    }
    if (typeof raw.useStick === 'boolean') {
      result.useStick = raw.useStick;
    }
    if (typeof raw.padScale === 'number') {
      result.padScale = raw.padScale;
    }
    if (typeof raw.padOpacity === 'number') {
      result.padOpacity = raw.padOpacity;
    }
    if (typeof raw.screenScale === 'number') {
      result.screenScale = raw.screenScale;
    }
    if (raw.screenRatio === '43' || raw.screenRatio === '169' || raw.screenRatio === 'stretch') {
      result.screenRatio = raw.screenRatio;
    }
    if (typeof raw.showFps === 'boolean') {
      result.showFps = raw.showFps;
    }
    if (typeof raw.padCustomized === 'boolean') {
      result.padCustomized = raw.padCustomized;
    }
    // 新版：横竖屏双份按键偏移
    if (raw.offsetsPortrait !== undefined && raw.offsetsPortrait !== null) {
      sanitizePadOffsets(raw.offsetsPortrait, result.offsetsPortrait);
    }
    if (raw.offsetsLandscape !== undefined && raw.offsetsLandscape !== null) {
      sanitizePadOffsets(raw.offsetsLandscape, result.offsetsLandscape);
    }
    // 旧版：单份平铺偏移迁移为横竖屏两份共用初始值（仅当新版字段缺失时）
    if (raw.offsetsPortrait === undefined && raw.offsetsLandscape === undefined) {
      const legacy = legacyPadOffsets(raw);
      result.offsetsPortrait = legacy;
      result.offsetsLandscape = legacy;
    }
  } catch (error) {
    // 解析失败时使用默认设置
  }
  return result;
}

/** 保存某 ROM 的设置 */
export function saveGameSettings(filesDir: string, romName: string, settings: GameSettingsData): void {
  const dir = `${filesDir}/settings`;
  if (!fs.accessSync(dir)) {
    fs.mkdirSync(dir, true);
  }
  const path = `${dir}/${romName}.json`;
  const file = fs.openSync(path,
    fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(file.fd, JSON.stringify(settings));
  } finally {
    fs.closeSync(file);
  }
}

/**
 * 删除 ROM 及其全部关联数据（电池存档、全部即时存档槽、每游戏设置、存档槽标签）。
 * 关联数据删除失败静默忽略；ROM 本体删除失败时抛错交由调用方提示。
 */
export function deleteRomWithSaves(filesDir: string, romPath: string, romName: string): void {
  // 原生层 SRAM / 即时存档按去扩展名基名命名（saveBaseName），
  // 每游戏设置 / 存档槽标签按完整 ROM 文件名（含扩展名）命名
  const base = saveBaseName(romName);
  const related: string[] = [
    `${filesDir}/sram/${base}.srm`,
    `${filesDir}/settings/${romName}.json`,
    `${filesDir}/slotLabels/${romName}.json`,
    `${filesDir}/thumbnails/${romName}.png`,
  ];
  for (let slot = 0; slot < SLOT_COUNT; slot++) {
    related.push(`${filesDir}/states/${base}.slot${slot}`);
    related.push(`${filesDir}/states/${base}.slot${slot}.auto`);
  }
  for (const path of related) {
    if (fs.accessSync(path)) {
      try {
        fs.unlinkSync(path);
      } catch (error) {
        // 关联数据删除失败不阻断整体删除
      }
    }
  }
  fs.unlinkSync(romPath);
}

/**
 * 读取某 ROM 的存档槽自定义标签（长度 SLOT_COUNT，空串表示未命名）。
 * 文件缺失或损坏时返回全空标签数组。
 */
export function loadSlotLabels(filesDir: string, romName: string): string[] {
  const result: string[] = new Array<string>(SLOT_COUNT).fill('');
  try {
    const path = `${filesDir}/slotLabels/${romName}.json`;
    if (!fs.accessSync(path)) {
      return result;
    }
    const raw = JSON.parse(fs.readTextSync(path)) as string[];
    if (!Array.isArray(raw)) {
      return result;
    }
    for (let i = 0; i < raw.length && i < SLOT_COUNT; i++) {
      if (typeof raw[i] === 'string') {
        result[i] = raw[i];
      }
    }
  } catch (error) {
    // 解析失败时返回全空标签
  }
  return result;
}

/** 保存某 ROM 的存档槽自定义标签（长度 SLOT_COUNT 的字符串数组整体覆写） */
export function saveSlotLabels(filesDir: string, romName: string, labels: string[]): void {
  const dir = `${filesDir}/slotLabels`;
  if (!fs.accessSync(dir)) {
    fs.mkdirSync(dir, true);
  }
  const path = `${dir}/${romName}.json`;
  const file = fs.openSync(path,
    fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(file.fd, JSON.stringify(labels));
  } finally {
    fs.closeSync(file);
  }
}

/** 核心标识 → 分类显示名（与首页页签一致） */
export function coreLabelOf(coreId: string): string {
  switch (coreId) {
    case 'gambatte':
      return 'GB/GBC';
    case 'fceumm':
      return 'FC/NES';
    case 'snes9x':
      return 'SFC/SNES';
    case 'ppsspp':
      return 'PSP';
    case 'fbneo':
      return 'ARCADE';
    default:
      return 'MD';
  }
}

/** 提取文件扩展名（小写；无扩展名返回空串） */
export function extensionOf(name: string): string {
  const dot = name.lastIndexOf('.');
  return dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
}

/**
 * ROM 文件名去掉扩展名（与原生侧 BaseName 一致）。
 * 原生层的 SRAM / 即时存档按此命名：<基名>.srm、<基名>.slot0-9。
 */
export function saveBaseName(romName: string): string {
  const dot = romName.lastIndexOf('.');
  return dot >= 0 ? romName.substring(0, dot) : romName;
}

/** 文件大小人性化显示（KB/MB） */
export function formatSize(bytes: number): string {
  if (bytes >= 1024 * 1024) {
    return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
  }
  return `${Math.max(1, Math.round(bytes / 1024))} KB`;
}
