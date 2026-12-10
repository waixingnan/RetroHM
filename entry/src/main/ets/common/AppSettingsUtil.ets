/*
 * common/AppSettingsUtil.ets —— 应用级设置
 * 职责：跨游戏的全局设置持久化为 JSON（files/app_settings.json）。
 * 当前含：按键震动反馈（总开关 + 档位 high/mid/low）、主题模式（auto/dark/light）、
 * 画面滤镜（off/scanline/crt/dotmatrix + 强度 0.1-1.0）。
 */

import { fileIo as fs } from '@kit.CoreFileKit';
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { i18n } from '@kit.LocalizationKit';
import { PadOffsets, defaultPadOffsets, sanitizePadOffsets } from './GameUtil';

/** AppSettingsData —— 应用级设置数据模型 */
export interface AppSettingsData {
  vibrationEnabled: boolean; // 按键震动反馈总开关
  vibrationLevel: string; // 按键震动反馈档位：'high' | 'mid' | 'low'
  themeMode: string; // 主题模式：'auto' 跟随系统 | 'dark' 深色 | 'light' 浅色
  screenFilter: string; // 画面滤镜：'off' 关闭 | 'scanline' 扫描线 | 'crt' CRT | 'dotmatrix' 点阵
  filterIntensity: number; // 滤镜强度：0.1-1.0，越大效果越明显
  fetchArtwork: boolean; // 联网获取游戏封面（libretro 缩略图库，仅本机缓存显示）
  gameDisplayMode: string; // 游戏页展示方式：'list' 列表 | 'grid' 网格（卡片式大海报）
  showFps: boolean; // 游戏帧率显示总开关（全部游戏生效；单游戏可在详情页/游戏内单独关闭）
  avatarIndex: number; // 「我的」页动物头像索引（-1 未分配，首次进入随机分配）
  padOffsetsLandscape: PadOffsets; // 全局按键布局：横屏方向各按键位置偏移（全部游戏生效）
  padOffsetsPortrait: PadOffsets; // 全局按键布局：竖屏方向各按键位置偏移（全部游戏生效）
  language: string; // 应用语言偏好：'system' 跟随系统 | 'zh-Hans' 简体中文 | 'zh-Hant' 繁体中文 | 'en' 英文（默认跟随系统）
}

/** 默认应用设置 */
export function defaultAppSettings(): AppSettingsData {
  return {
    vibrationEnabled: true,
    vibrationLevel: 'mid',
    themeMode: 'auto',
    screenFilter: 'off',
    filterIntensity: 0.5,
    fetchArtwork: true,
    gameDisplayMode: 'list',
    showFps: true,
    avatarIndex: -1,
    padOffsetsLandscape: defaultPadOffsets(),
    padOffsetsPortrait: defaultPadOffsets(),
    language: 'system',
  };
}

/** 读取应用设置（文件缺失或损坏时返回默认值） */
export function loadAppSettings(filesDir: string): AppSettingsData {
  const result = defaultAppSettings();
  try {
    const path = `${filesDir}/app_settings.json`;
    if (!fs.accessSync(path)) {
      return result;
    }
    const raw = JSON.parse(fs.readTextSync(path)) as AppSettingsData;
    if (raw.vibrationEnabled === false) {
      result.vibrationEnabled = false;
    }
    if (raw.vibrationLevel === 'high' || raw.vibrationLevel === 'mid' || raw.vibrationLevel === 'low') {
      result.vibrationLevel = raw.vibrationLevel;
    }
    if (raw.themeMode === 'auto' || raw.themeMode === 'dark' || raw.themeMode === 'light') {
      result.themeMode = raw.themeMode;
    }
    if (raw.screenFilter === 'off' || raw.screenFilter === 'scanline'
      || raw.screenFilter === 'crt' || raw.screenFilter === 'dotmatrix') {
      result.screenFilter = raw.screenFilter;
    }
    if (typeof raw.filterIntensity === 'number' && !Number.isNaN(raw.filterIntensity)) {
      result.filterIntensity = Math.min(1.0, Math.max(0.1, raw.filterIntensity));
    }
    if (raw.fetchArtwork === false) {
      result.fetchArtwork = false;
    }
    if (raw.gameDisplayMode === 'list' || raw.gameDisplayMode === 'grid') {
      result.gameDisplayMode = raw.gameDisplayMode;
    }
    if (raw.showFps === false) {
      result.showFps = false;
    }
    if (typeof raw.avatarIndex === 'number' && Number.isInteger(raw.avatarIndex)
      && raw.avatarIndex >= 0 && raw.avatarIndex < 64) {
      result.avatarIndex = raw.avatarIndex;
    }
    // 全局按键布局（横竖屏各一份；字段缺失/非法时保持默认归位布局）
    if (raw.padOffsetsLandscape !== undefined && raw.padOffsetsLandscape !== null) {
      sanitizePadOffsets(raw.padOffsetsLandscape, result.padOffsetsLandscape);
    }
    if (raw.padOffsetsPortrait !== undefined && raw.padOffsetsPortrait !== null) {
      sanitizePadOffsets(raw.padOffsetsPortrait, result.padOffsetsPortrait);
    }
    // PSP 游戏设置（仅 PPSSPP 核心读取；非法值回落默认）
    if (raw.language === 'system' || raw.language === 'zh-Hans' || raw.language === 'zh-Hant' || raw.language === 'en') {
      result.language = raw.language;
    }
  } catch (error) {
    // 解析失败时使用默认设置
  }
  return result;
}

/** 保存应用设置 */
export function saveAppSettings(filesDir: string, settings: AppSettingsData): void {
  const path = `${filesDir}/app_settings.json`;
  const file = fs.openSync(path,
    fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(file.fd, JSON.stringify(settings));
  } finally {
    fs.closeSync(file);
  }
}

/**
 * 应用主题模式：把持久化的主题设置（auto/dark/light）映射为应用深浅色模式并立即生效。
 * 须在窗口已创建、页面加载完成后调用（如 EntryAbility 的 loadContent 回调后、或页面内交互时）。
 */
export function applyThemeMode(applicationContext: common.ApplicationContext, themeMode: string): void {
  let colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET; // 跟随系统
  if (themeMode === 'dark') {
    colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  } else if (themeMode === 'light') {
    colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  }
  try {
    applicationContext.setColorMode(colorMode);
  } catch (error) {
    // 设置失败时忽略，保持当前模式
  }
}

/**
 * 画面滤镜名称 → 原生滤镜编号（retrohost.setScreenFilter 的 filterId 参数）。
 * 'off' 返回 0（关闭），其余返回 1/2/3；未知名称一律返回 0。
 */
export function screenFilterIdOf(name: string): number {
  if (name === 'scanline') {
    return 1;
  }
  if (name === 'crt') {
    return 2;
  }
  if (name === 'dotmatrix') {
    return 3;
  }
  return 0;
}

/**
 * 画面滤镜名称 → 用户可见名称（设置页展示用）。
 */
export function screenFilterLabelOf(name: string): ResourceStr {
  if (name === 'scanline') {
    return $r('app.string.common_filter_scanline');
  }
  if (name === 'crt') {
    return $r('app.string.common_filter_crt');
  }
  if (name === 'dotmatrix') {
    return $r('app.string.common_filter_dotmatrix');
  }
  return $r('app.string.common_filter_off');
}

export function applyAppLanguage(language: string): void {
  try {
    // 'system' 跟随系统语言：系统接口以 'default' 表示随系统
    const target = language === 'system' ? 'default' : language;
    i18n.System.setAppPreferredLanguage(target);
  } catch (error) {
    // 设置失败时忽略，保持当前语言
  }
}
