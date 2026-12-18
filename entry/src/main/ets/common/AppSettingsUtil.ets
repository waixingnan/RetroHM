/*
 * common/AppSettingsUtil.ets —— 应用级设置
 * 职责：跨游戏的全局设置持久化为 JSON（files/app_settings.json）。
 * 当前含：按键震动反馈（总开关 + 档位 high/mid/low）、主题模式（auto/dark/light）、
 * 画面参数（画面滤镜 0-3 + 强度 0.05-1.0、纹理过滤 nearest/linear）。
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
  fetchArtwork: boolean; // 联网获取游戏封面（libretro 缩略图库，仅本机缓存显示）
  gameDisplayMode: string; // 游戏页展示方式：'list' 列表 | 'grid' 网格（卡片式大海报）
  showFps: boolean; // 游戏帧率显示总开关（全部游戏生效；单游戏可在详情页/游戏内单独关闭）
  avatarIndex: number; // 「我的」页动物头像索引（-1 未分配，首次进入随机分配）
  padOffsetsLandscape: PadOffsets; // 全局按键布局：横屏方向各按键位置偏移（全部游戏生效）
  padOffsetsPortrait: PadOffsets; // 全局按键布局：竖屏方向各按键位置偏移（全部游戏生效）
  language: string; // 应用语言偏好：'system' 跟随系统 | 'zh-Hans' 简体中文 | 'zh-Hant' 繁体中文 | 'en' 英文（默认跟随系统）
  screenFilter: number; // 画面滤镜：0 关闭 | 1 扫描线 | 2 CRT | 3 点阵（全局，进入游戏时下发）
  filterIntensity: number; // 画面滤镜强度：0.05-1.0（数值越大扫描线/荫罩越深）
  textureFilter: string; // 纹理过滤：'nearest' 最近邻（像素风） | 'linear' 双线性平滑
}

/** 默认应用设置 */
export function defaultAppSettings(): AppSettingsData {
  return {
    vibrationEnabled: true,
    vibrationLevel: 'mid',
    themeMode: 'auto',
    fetchArtwork: true,
    gameDisplayMode: 'list',
    showFps: true,
    avatarIndex: -1,
    padOffsetsLandscape: defaultPadOffsets(),
    padOffsetsPortrait: defaultPadOffsets(),
    language: 'system',
    screenFilter: 0,
    filterIntensity: 0.5,
    textureFilter: 'nearest',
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
    // 应用语言偏好（system / zh-Hans / zh-Hant / en；非法值回落默认）
    if (raw.language === 'system' || raw.language === 'zh-Hans' || raw.language === 'zh-Hant' || raw.language === 'en') {
      result.language = raw.language;
    }
    // 画面滤镜（0-3）与强度（0.05-1.0）：非法值回落默认
    if (typeof raw.screenFilter === 'number' && Number.isInteger(raw.screenFilter)
      && raw.screenFilter >= 0 && raw.screenFilter <= 3) {
      result.screenFilter = raw.screenFilter;
    }
    if (typeof raw.filterIntensity === 'number' && raw.filterIntensity >= 0.05
      && raw.filterIntensity <= 1.0) {
      result.filterIntensity = raw.filterIntensity;
    }
    if (raw.textureFilter === 'nearest' || raw.textureFilter === 'linear') {
      result.textureFilter = raw.textureFilter;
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

export function applyAppLanguage(language: string): void {
  try {
    // 'system' 跟随系统语言：系统接口以 'default' 表示随系统
    const target = language === 'system' ? 'default' : language;
    i18n.System.setAppPreferredLanguage(target);
  } catch (error) {
    // 设置失败时忽略，保持当前语言
  }
}
