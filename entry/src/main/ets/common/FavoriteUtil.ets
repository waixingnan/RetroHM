/*
 * common/FavoriteUtil.ets —— 收藏管理
 * 职责：收藏的 ROM 文件名列表持久化为 JSON（files/favorites.json）。
 */

import { fileIo as fs } from '@kit.CoreFileKit';

/** 读取收藏的 ROM 文件名列表（文件缺失或损坏时返回空列表） */
export function loadFavoriteNames(filesDir: string): string[] {
  const path = `${filesDir}/favorites.json`;
  try {
    if (!fs.accessSync(path)) {
      return [];
    }
    const raw = JSON.parse(fs.readTextSync(path)) as string[];
    if (Array.isArray(raw)) {
      const names: string[] = [];
      for (const item of raw) {
        if (typeof item === 'string' && item.length > 0) {
          names.push(item);
        }
      }
      return names;
    }
  } catch (error) {
    // 解析失败时视为无收藏
  }
  return [];
}

/** 保存收藏的 ROM 文件名列表 */
export function saveFavoriteNames(filesDir: string, names: string[]): void {
  const path = `${filesDir}/favorites.json`;
  const file = fs.openSync(path,
    fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(file.fd, JSON.stringify(names));
  } finally {
    fs.closeSync(file);
  }
}

/** 判断某 ROM 是否已收藏 */
export function isFavorite(names: string[], romName: string): boolean {
  return names.indexOf(romName) >= 0;
}
