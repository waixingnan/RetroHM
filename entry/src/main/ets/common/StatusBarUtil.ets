/*
 * common/StatusBarUtil.ets —— 系统栏（状态栏/底部导航条）工具
 * 窗口保持系统默认布局（普通子页面自动避让系统栏）；
 * 沉浸页面（Index/GameDetail）由 Hds 组件 ignoreLayoutSafeArea 组件级延伸，
 * 配合 setStatusBarTransparent 透明状态栏让渐变/磨砂透出。
 * 本工具提供：
 *   1. getSafeAreaInsets：状态栏/底部手势条避让高度（沉浸页内容按此 padding 避让）；
 *   2. applyStatusBarColor：系统栏内容色（时间/电量图标）与正文主色一致；
 *   颜色由资源体系解析（自动跟随主题/深浅色），
 *   主题切换、系统深浅色变化后需重新调用 applyStatusBarColor 刷新。
 */

import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';

/** SafeAreaInsets —— 沉浸式全屏布局下需避让的系统栏高度（vp） */
export interface SafeAreaInsets {
  /** 状态栏高度（内容顶部避让） */
  top: number;
  /** 底部手势条高度（内容底部避让） */
  bottom: number;
}

/** 资源颜色值（ARGB number）→ '#RRGGBB' 十六进制字符串（忽略透明度） */
function colorToHex(color: number): string {
  const hex = (color >>> 0).toString(16).padStart(8, '0'); // AARRGGBB
  return `#${hex.substring(2)}`; // 去 alpha 取 RRGGBB
}

/** 获取系统栏避让高度（vp）：沉浸式全屏布局下内容需按此避让状态栏/底部手势条 */
export async function getSafeAreaInsets(context: common.Context): Promise<SafeAreaInsets> {
  try {
    const win = await window.getLastWindow(context);
    const topPx = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height;
    const bottomPx = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height;
    return { top: px2vp(topPx), bottom: px2vp(bottomPx) };
  } catch {
    return { top: 0, bottom: 0 };
  }
}

/** 应用系统栏颜色：内容色（时间/电量/手势条图标）与 text_primary 一致，
 *  背景色与 page_background 一致（沉浸式全屏布局下背景不可见，设置仅作兜底）。
 *  内部捕获全部异常，返回的 Promise 不会 reject，调用方可直接忽略 */
export async function applyStatusBarColor(context: common.Context): Promise<void> {
  try {
    const win = await window.getLastWindow(context);
    const mgr = context.resourceManager;
    const bgColor = await mgr.getColorByName('page_background');
    const fgColor = await mgr.getColorByName('text_primary');
    const bgHex = colorToHex(bgColor);
    const fgHex = colorToHex(fgColor);
    await win.setWindowSystemBarProperties({
      statusBarColor: bgHex,
      statusBarContentColor: fgHex,
      navigationBarColor: bgHex,
      navigationBarContentColor: fgHex,
    });
  } catch {
    // 获取窗口/读资源/设置失败均不影响功能（保持系统默认系统栏样式）
  }
}

/**
 * 沉浸式状态栏（详情页头部渐变场景）：状态栏背景直接设为头部渐变起始色，
 * 与渐变 0% 顶色无缝衔接；状态栏图标/文字颜色按背景亮度自适应（亮色深字，深色白字）。
 * 离开页面时调用 applyStatusBarColor 恢复全局默认样式。
 */
export async function applyImmersiveStatusBar(context: common.Context, bgColor: string): Promise<void> {
  try {
    const win = await window.getLastWindow(context);
    const hex = bgColor.replace('#', '');
    const r = parseInt(hex.substring(0, 2), 16);
    const g = parseInt(hex.substring(2, 4), 16);
    const b = parseInt(hex.substring(4, 6), 16);
    const luminance = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
    const fgHex = luminance > 0.65 ? '#000000' : '#FFFFFF';
    const mgr = context.resourceManager;
    const bgHex = colorToHex(await mgr.getColorByName('page_background'));
    await win.setWindowSystemBarProperties({
      statusBarColor: bgColor,
      statusBarContentColor: fgHex,
      navigationBarColor: bgHex,
      navigationBarContentColor: fgHex,
    });
  } catch {
    // 设置失败保持当前系统栏样式
  }
}

/**
 * 滚动态沉浸状态栏（HdsNavDestination GRADIENT_BLUR 场景）：
 * 页面向上滚动、Hds 标题栏渐变模糊层激活后调用。
 * 状态栏背景设为完全透明——露出 Hds 标题栏延伸覆盖状态栏区域的渐变模糊层
 * （状态栏+标题栏一体高斯模糊，参考官方 Spatialization 示例实现）。
 * 内容色（时间/电量图标）用深色（模糊层为浅色磨砂观感）。
 * 滚回顶部后调用 applyImmersiveStatusBar 恢复渐变顶色样式。
 */
export async function setStatusBarTransparent(context: common.Context): Promise<void> {
  try {
    const win = await window.getLastWindow(context);
    const mgr = context.resourceManager;
    const fgColor = await mgr.getColorByName('text_primary');
    const fgHex = colorToHex(fgColor);
    const bgHex = colorToHex(await mgr.getColorByName('page_background'));
    await win.setWindowSystemBarProperties({
      statusBarColor: '#00000000',
      statusBarContentColor: fgHex,
      navigationBarColor: bgHex,
      navigationBarContentColor: fgHex,
    });
  } catch {
    // 设置失败保持当前系统栏样式
  }
}

