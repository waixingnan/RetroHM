/*
 * common/ImmersiveUtil.ets —— 沉浸光感材质工具
 * 参考官方 Spatialization 示例 MaterialUtil 的实现模式：
 *   设备支持时创建 uiMaterial.ImmersiveMaterial（沉浸式材质 + 光感交互反馈 lightEffect），
 *   不支持时返回 undefined，由调用方回退普通背景样式，保证低端设备可用。
 */

import { uiMaterial } from '@kit.ArkUI';

export class ImmersiveUtil {
  /** 当前设备是否支持沉浸式材质（false 时 systemMaterial 属性设置不生效） */
  public static isSupported(): boolean {
    return uiMaterial.isImmersiveMaterialSupported();
  }

  /**
   * 创建沉浸式材质；设备不支持时返回 undefined（调用方保持系统默认样式）。
   * options 缺省时使用系统默认材质配置（REGULAR 常规厚度等）。
   */
  public static createMaterial(options?: uiMaterial.ImmersiveOptions):
    uiMaterial.ImmersiveMaterial | undefined {
    if (!uiMaterial.isImmersiveMaterialSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial(options);
  }
}
