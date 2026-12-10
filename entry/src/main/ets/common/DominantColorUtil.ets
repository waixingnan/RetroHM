/*
 * common/DominantColorUtil.ets —— 封面主色提取工具
 * 游戏详情页头部亮色渐变背景（官方沉浸光感风格）取色：
 *   封面缩略图解码缩小采样 → 饱和度加权平均得到主色
 *   → 亮度归一化（过暗提亮、过亮压暗）→ 混白生成渐变中间色。
 * 提取失败（无封面/解码失败/整体低饱和）返回 undefined，调用方保持默认品牌色渐变。
 */

import { image } from '@kit.ImageKit';

/** RgbColor —— 主色提取结果（各通道 0-255） */
export interface RgbColor {
  red: number;
  green: number;
  blue: number;
}

export class DominantColorUtil {
  /**
   * 从图片文件提取主色。
   * 策略：24x24 采样，逐像素按「饱和度² × 亮度居中权重」加权平均；
   * 过暗（近黑）与过亮（近白）像素降权，避免主色发灰发暗。
   */
  static extract(path: string): Promise<RgbColor | undefined> {
    return DominantColorUtil.doExtract(path);
  }

  private static async doExtract(path: string): Promise<RgbColor | undefined> {
    let source: image.ImageSource | undefined = undefined;
    try {
      source = image.createImageSource(path);
      const pixelMap = await source.createPixelMap({
        editable: false,
        desiredSize: { width: 24, height: 24 },
      });
      const buffer = new ArrayBuffer(24 * 24 * 4);
      await pixelMap.readPixelsToBuffer(buffer);
      await pixelMap.release();
      const bytes = new Uint8Array(buffer);
      let redSum = 0;
      let greenSum = 0;
      let blueSum = 0;
      let weightSum = 0;
      for (let i = 0; i + 3 < bytes.length; i += 4) {
        const red = bytes[i];
        const green = bytes[i + 1];
        const blue = bytes[i + 2];
        const max = Math.max(red, green, blue);
        const min = Math.min(red, green, blue);
        const saturation = max === 0 ? 0 : (max - min) / max;
        const luminance = (0.299 * red + 0.587 * green + 0.114 * blue) / 255;
        let weight = saturation * saturation * (1 - Math.abs(luminance - 0.5) * 1.4);
        if (weight < 0) {
          weight = 0;
        }
        weightSum += weight;
        redSum += red * weight;
        greenSum += green * weight;
        blueSum += blue * weight;
      }
      if (weightSum < 0.01) {
        return undefined;
      }
      const dominant: RgbColor = {
        red: Math.round(redSum / weightSum),
        green: Math.round(greenSum / weightSum),
        blue: Math.round(blueSum / weightSum),
      };
      return DominantColorUtil.normalize(dominant);
    } catch (error) {
      return undefined;
    } finally {
      if (source !== undefined) {
        source.release();
      }
    }
  }

  /** 亮度归一化：主色过暗向白提亮、过亮向黑压暗，保证头部渐变明快可读 */
  private static normalize(rgb: RgbColor): RgbColor {
    const luminance = (0.299 * rgb.red + 0.587 * rgb.green + 0.114 * rgb.blue) / 255;
    if (luminance < 0.42) {
      return DominantColorUtil.mixWithWhite(rgb, (0.45 - luminance) / (1 - luminance));
    }
    if (luminance > 0.68) {
      const ratio = (luminance - 0.6) / luminance;
      return {
        red: Math.round(rgb.red * (1 - ratio)),
        green: Math.round(rgb.green * (1 - ratio)),
        blue: Math.round(rgb.blue * (1 - ratio)),
      };
    }
    return rgb;
  }

  /** 向白色混合（ratio 0-1） */
  static mixWithWhite(rgb: RgbColor, ratio: number): RgbColor {
    let r = ratio;
    if (r < 0) {
      r = 0;
    }
    if (r > 1) {
      r = 1;
    }
    return {
      red: Math.round(rgb.red + (255 - rgb.red) * r),
      green: Math.round(rgb.green + (255 - rgb.green) * r),
      blue: Math.round(rgb.blue + (255 - rgb.blue) * r),
    };
  }

  /** 转 #RRGGBB（大写） */
  static toHex(rgb: RgbColor): string {
    return `#${DominantColorUtil.hex2(rgb.red)}${DominantColorUtil.hex2(rgb.green)}${DominantColorUtil.hex2(rgb.blue)}`;
  }

  private static hex2(value: number): string {
    const hex = value.toString(16).toUpperCase();
    return hex.length < 2 ? `0${hex}` : hex;
  }
}
