/*
 * common/RomLibraryUtil.ets —— ROM 库共享模型与扫描工具
 * 职责：
 *   1. RomEntry 列表条目模型、RomCategory 分类页签模型与清单（游戏/收藏/设置页面共用）；
 *   2. 扩展名支持判断、扩展名 → 核心标识映射；
 *   3. 扫描沙箱 files/roms 目录重建 ROM 列表（显示名优先取 ROM 内部标题）；
 *   4. GB/SNES/MD 系 ROM 内部标题读取（显示命名与封面回退共用）。
 */

import { fileIo as fs } from '@kit.CoreFileKit';
import { extensionOf } from './GameUtil';

/**
 * RomEntry —— ROM 列表条目模型。
 * 显式声明字段类型，满足 ArkTS 严格模式。
 */
export interface RomEntry {
  name: string;        // ROM 文件名（含扩展名），如 "塞尔达.gb"
  displayName: string; // 显示名：ROM 内部标题（GB 0x134 / SNES 0x7FC0|0xFFC0 / MD 0x120|0x150），无则用文件名
  path: string;        // 沙箱内绝对路径
  size: number;        // 文件大小（字节）
  coreId: string;      // 按扩展名推断的核心标识
}

/** 受支持的 ROM 扩展名集合（与原生侧核心清单一致） */
const ROM_EXTENSIONS: string[] = [
  'gb', 'gbc', 'dmg', 'sgb',
  'nes', 'fds', 'unf', 'unif', 'qd',
  'gba',
];

/** 支持格式说明（用于不支持文件的弹窗提示；zip 压缩包会自动解压提取） */
export const FORMATS_HINT: ResourceStr = $r('app.string.common_formats_hint');

/** 判断文件名是否为受支持的 ROM */
export function isSupportedRom(name: string): boolean {
  return ROM_EXTENSIONS.indexOf(extensionOf(name)) >= 0;
}

/** 扩展名 → 核心标识 映射（与原生侧核心清单一致） */
export function coreForExtension(ext: string): string {
  switch (ext) {
    case 'gb':
    case 'gbc':
    case 'dmg':
    case 'sgb':
      return 'gambatte';
    case 'nes':
    case 'fds':
    case 'unf':
    case 'unif':
    case 'qd':
      return 'fceumm';
    case 'gba':
      return 'mgba';
    default:
      return '';
  }
}

/**
 * RomCategory —— 首页分类页签模型：一种游戏格式一个页签（页面）。
 * label 为页签名，coreId 为对应模拟核心，导入的 ROM 按核心归入对应页签。
 */
export interface RomCategory {
  label: string;  // 页签名称，如 "GB"
  coreId: string; // 对应核心标识
  /** 该页签包含的 ROM 扩展名（GB 与 GBC 共用 gambatte 核心，但按扩展名分页） */
  extensions: string[];
}

/** 主机 ROM 扩展名（压缩包内是否含主机 ROM 的判定用） */
const CONSOLE_ROM_EXTENSIONS: string[] = [
  'gb', 'gbc', 'dmg', 'sgb',
  'nes', 'fds', 'unf', 'unif', 'qd',
  'gba'
];

/** 解压产物中是否含主机 ROM 扩展名文件（有则按普通压缩包提取） */
export function containsConsoleRom(entryNames: string[]): boolean {
  for (const entry of entryNames) {
    const baseName = entry.split('/').pop() ?? '';
    if (CONSOLE_ROM_EXTENSIONS.indexOf(extensionOf(baseName)) >= 0) {
      return true;
    }
  }
  return false;
}

/** 首页分类页签（与原生侧核心清单一致，顺序即页签顺序） */
export const ROM_CATEGORIES: RomCategory[] = [
  { label: 'GB', coreId: 'gambatte', extensions: ['gb', 'dmg', 'sgb'] },
  { label: 'GBC', coreId: 'gambatte', extensions: ['gbc'] },
  { label: 'NES', coreId: 'fceumm', extensions: ['nes', 'fds', 'unf', 'unif', 'qd'] },
  { label: 'GBA', coreId: 'mgba', extensions: ['gba'] },
];

/** GB 系列内部标题偏移（0x134，16 字节区域） */
const GB_TITLE_OFFSET = 0x134;

/**
 * 读取 GB 系列 ROM 内部标题（0x134 处 ASCII；CGB 标志时标题仅前 11 字节）。
 * 无效（过短/无可打印内容/字母数 <3）返回空串。
 */
function readGbInternalTitle(romPath: string, romSize: number): string {
  if (romSize < GB_TITLE_OFFSET + 16) {
    return '';
  }
  try {
    const file = fs.openSync(romPath, fs.OpenMode.READ_ONLY);
    try {
      const buf = new ArrayBuffer(16);
      const got = fs.readSync(file.fd, buf, { offset: GB_TITLE_OFFSET, length: 16 });
      if (got < 16) {
        return '';
      }
      const b = new Uint8Array(buf);
      let titleLen = 15; // 旧式标题：0x134-0x142
      if ((b[15] & 0x80) !== 0) {
        titleLen = 11; // CGB 标志：0x13F-0x142 为厂商代码，标题仅 0x134-0x13E
      }
      let s = '';
      for (let i = 0; i < titleLen; i++) {
        const c = b[i];
        if (c < 0x20 || c > 0x7E) {
          break; // 0x00 填充或非 ASCII：标题到此为止
        }
        s += String.fromCharCode(c);
      }
      s = s.trim();
      let letters = 0;
      for (let i = 0; i < s.length; i++) {
        const ch = s.charAt(i);
        if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) {
          letters++;
        }
      }
      return letters >= 3 ? s : '';
    } finally {
      fs.closeSync(file);
    }
  } catch {
    return '';
  }
}

/** SNES 内部标题候选偏移：LoROM 0x7FC0 / HiROM 0xFFC0，各 21 字节 */
const SNES_TITLE_OFFSETS: number[] = [0x7FC0, 0xFFC0];

/**
 * 读取 SNES ROM 内部标题（标题区在 LoROM 0x7FC0 / HiROM 0xFFC0，各 21 字节，
 * 前置 512 字节拷贝器头的 dump 需整体偏移）。两个位置都读，取字母数更多且可打印
 * 的那个。无效（过短/无可打印内容/字母数 <3）返回空串。
 */
function readSnesInternalTitle(romPath: string, romSize: number): string {
  // smc/sfc 带 512 字节拷贝器头的 dump：大小 %1024==512，标题区整体后移
  const header = (romSize % 1024 === 512) ? 512 : 0;
  if (romSize < header + SNES_TITLE_OFFSETS[1] + 21) {
    return '';
  }
  let best = '';
  let bestLetters = 0;
  try {
    const file = fs.openSync(romPath, fs.OpenMode.READ_ONLY);
    try {
      for (const base of SNES_TITLE_OFFSETS) {
        const off = header + base;
        if (off + 21 > romSize) {
          continue;
        }
        const buf = new ArrayBuffer(21);
        const got = fs.readSync(file.fd, buf, { offset: off, length: 21 });
        if (got < 21) {
          continue;
        }
        const b = new Uint8Array(buf);
        let s = '';
        for (let i = 0; i < b.length; i++) {
          const c = b[i];
          if (c < 0x20 || c > 0x7E) {
            break; // 0x00/0x20 填充或非 ASCII：标题到此为止
          }
          s += String.fromCharCode(c);
        }
        s = s.trim();
        let letters = 0;
        for (let i = 0; i < s.length; i++) {
          const ch = s.charAt(i);
          if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) {
            letters++;
          }
        }
        if (letters > bestLetters) {
          bestLetters = letters;
          best = s;
        }
      }
    } finally {
      fs.closeSync(file);
    }
  } catch {
    return '';
  }
  return bestLetters >= 3 ? best : '';
}

/** MD 系列内部标题偏移（ROM 头逻辑地址）：海外名 0x150（通常英文）、国内名 0x120 */
const MD_TITLE_OFFSETS: number[] = [0x150, 0x120];

/**
 * 读取 MD 系列内部标题。ROM 头逻辑 0x100 处为 "SEGA" 标记，其后为国内名（0x120）
 * 与海外名（0x150），各 48 字节。.smd 交错格式（512 字节头 + 16KB 块内奇偶字节
 * 分离存储）与「512 字节杂散前缀 + 明文 dump」两种解释都尝试，取含 "SEGA" 标记
 * 或可读字母最多者。无效（字母数 <3）返回空串。
 */
function readMdInternalTitle(romPath: string, romSize: number): string {
  if (romSize < 0x200) {
    return '';
  }
  const hasHeader = (romSize % 1024 === 512);
  let best = '';
  let bestScore = 0;
  try {
    const file = fs.openSync(romPath, fs.OpenMode.READ_ONLY);
    try {
      const buffers: Uint8Array[] = [];
      // 解释一：明文 dump（有杂散前缀时物理地址整体 +512），直接连续读取 0x100-0x17F
      const base = hasHeader ? 512 : 0;
      if (base + 0x180 <= romSize) {
        const buf = new ArrayBuffer(128);
        if (fs.readSync(file.fd, buf, { offset: base + 0x100, length: 128 }) >= 128) {
          buffers.push(new Uint8Array(buf));
        }
      }
      // 解释二：SMD 交错格式——逻辑偶字节在块前半、奇字节在块后半，按逻辑地址交织还原
      if (hasHeader && 512 + 8192 + 0xC0 <= romSize) {
        const evens = new ArrayBuffer(64);
        const odds = new ArrayBuffer(64);
        if (fs.readSync(file.fd, evens, { offset: 512 + 0x80, length: 64 }) >= 64
          && fs.readSync(file.fd, odds, { offset: 512 + 8192 + 0x80, length: 64 }) >= 64) {
          const ev = new Uint8Array(evens);
          const od = new Uint8Array(odds);
          const inter = new Uint8Array(128);
          for (let i = 0; i < 64; i++) {
            inter[i * 2] = ev[i];
            inter[i * 2 + 1] = od[i];
          }
          buffers.push(inter);
        }
      }
      for (const b of buffers) {
        // "SEGA" 标记加权：正确解释必然带标记，随机数据几乎不可能有
        const segaBonus = (b[0] === 0x53 && b[1] === 0x45 && b[2] === 0x47 && b[3] === 0x41) ? 1000 : 0;
        for (const titleOff of MD_TITLE_OFFSETS) {
          let s = '';
          for (let i = 0; i < 48; i++) {
            const c = b[titleOff - 0x100 + i];
            if (c < 0x20 || c > 0x7E) {
              break; // 0x00/0x20 填充或非 ASCII：标题到此为止
            }
            s += String.fromCharCode(c);
          }
          s = s.trim();
          let letters = 0;
          for (let i = 0; i < s.length; i++) {
            const ch = s.charAt(i);
            if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) {
              letters++;
            }
          }
          const score = segaBonus + letters;
          if (score > bestScore) {
            bestScore = score;
            best = s;
          }
        }
      }
    } finally {
      fs.closeSync(file);
    }
  } catch {
    return '';
  }
  // 无 "SEGA" 标记时阈值从严（6 字母），避免异常 dump 的随机字节被当成标题
  return (bestScore >= 1003 || (bestScore >= 6 && bestScore < 1000)) ? best : '';
}

/** 内部标题缓存：key = 路径|大小（大小变化即视为内容变化），避免重复同步读取 ROM 头 */
const gInternalTitleCache: Map<string, string> = new Map<string, string>();

/**
 * 读取 ROM 内部标题（按扩展名选择解析器；NES/FDS 系无内部标题，
 * CD 镜像（cue）无标准 ROM 头，均返回空串）。
 */
export function internalTitleOf(romPath: string, romSize: number, ext: string): string {
  // 缓存：列表每次刷新（onPageShow/导入/删除）都会扫全部 ROM，
  // 命中缓存后不再同步打开文件读头部，避免主线程 IO 抖动
  const cacheKey = `${romPath}|${romSize}`;
  const cached = gInternalTitleCache.get(cacheKey);
  if (cached !== undefined) {
    return cached;
  }
  let title = '';
  if (ext === 'gb' || ext === 'dmg' || ext === 'sgb' || ext === 'gbc') {
    title = readGbInternalTitle(romPath, romSize);
  } else if (ext === 'smc' || ext === 'sfc' || ext === 'swc' || ext === 'fig') {
    title = readSnesInternalTitle(romPath, romSize);
  } else if (ext === 'md' || ext === 'gen' || ext === 'smd' || ext === 'bin') {
    title = readMdInternalTitle(romPath, romSize);
  }
  gInternalTitleCache.set(cacheKey, title);
  return title;
}

/** 标题归一化键：小写、仅保留字母数字（内部标题常无空格或被截断） */
function titleKeyOf(s: string): string {
  return s.toLowerCase().replace(/[^a-z0-9]/g, '');
}

/** 显示名映射键：归一化内部标题；标题全为非拉丁字符（如日文 SFO 标题归一化为空）时用原标题，
 *  保证不同标题不撞键 */
function displayKeyOf(title: string): string {
  const key = titleKeyOf(title);
  return key !== '' ? key : title;
}

/**
 * 已知 ROM 内部标题 → 中文显示名（库内汉化/编号 ROM 的友好名）。
 * 键为归一化内部标题（小写字母数字）；未收录的标题仍显示原文。
 */
const gChineseTitleNames: Map<string, string> = new Map<string, string>();
// GB/GBC
gChineseTitleNames.set('zeldadin', '塞尔达传说·大地之章');
gChineseTitleNames.set('zeldanayr', '塞尔达传说·时空之章');
gChineseTitleNames.set('zeldanayru', '塞尔达传说·时空之章');
gChineseTitleNames.set('aloneinthed', '鬼屋魔影');
gChineseTitleNames.set('nettoukof96', '热斗拳皇96');
gChineseTitleNames.set('resevil', '生化危机');
// SNES
gChineseTitleNames.set('superstreetfighter2', '超级街头霸王II');
gChineseTitleNames.set('1465allstarsworld', '超级马力欧全明星+世界');
gChineseTitleNames.set('furainosirenchs', '风来的西林2·不可思议的迷宫');
// MD
gChineseTitleNames.set('contrahardcorps', '魂斗罗·铁血兵团');
gChineseTitleNames.set('streetfighter', '街头霸王II·特别冠军版');
gChineseTitleNames.set('bareknuckle2', '怒之铁拳2');
gChineseTitleNames.set('bareknuckle3', '怒之铁拳3');
gChineseTitleNames.set('contrahttpphanteam126com', '魂斗罗·铁血兵团');
/** CustomNameEntry —— 用户自定义显示名条目（custom_display_names.json） */
interface CustomNameEntry {
  key: string;  // 显示名映射键（displayKeyOf）
  name: string; // 自定义显示名
}

/** CustomNamesFile —— 自定义显示名持久化模型 */
interface CustomNamesFile {
  entries: CustomNameEntry[];
}

/** 自定义显示名文件名（filesDir 下） */
const CUSTOM_NAMES_FILE = 'custom_display_names.json';

/** 用户自定义显示名缓存（key = 显示名映射键；详情页重命名写入，扫描/详情页显示时读取） */
const gCustomDisplayNames: Map<string, string> = new Map<string, string>();

/** RomAliasEntry —— ROM 备注名条目（custom_rom_aliases.json） */
interface RomAliasEntry {
  name: string;  // ROM 文件名（键，文件本身不被改动）
  alias: string; // 展示用备注名
}

/** RomAliasFile —— ROM 备注名持久化模型 */
interface RomAliasFile {
  entries: RomAliasEntry[];
}

/** ROM 备注名文件名（filesDir 下） */
const CUSTOM_ROM_ALIASES_FILE = 'custom_rom_aliases.json';

/** ROM 备注名缓存（key = ROM 文件名；详情页重命名写入，仅影响展示，不改动 ROM 文件——
 *  部分核心依赖 ROM 文件名匹配游戏，物理改名会导致游戏无法运行） */
const gCustomRomAliases: Map<string, string> = new Map<string, string>();

/** 加载 ROM 备注名（filesDir/custom_rom_aliases.json → 内存缓存） */
export function loadCustomRomAliases(filesDir: string): void {
  gCustomRomAliases.clear();
  try {
    const path = `${filesDir}/${CUSTOM_ROM_ALIASES_FILE}`;
    if (!fs.accessSync(path)) {
      return;
    }
    const raw = JSON.parse(fs.readTextSync(path)) as RomAliasFile;
    if (raw === null || raw === undefined || !Array.isArray(raw.entries)) {
      return;
    }
    for (const e of raw.entries) {
      if (typeof e.name === 'string' && typeof e.alias === 'string' && e.name !== '' && e.alias !== '') {
        gCustomRomAliases.set(e.name, e.alias);
      }
    }
  } catch {
    // 解析失败保持空映射
  }
}

/** 保存 ROM 备注名（内存缓存 → filesDir/custom_rom_aliases.json） */
function saveCustomRomAliases(filesDir: string): void {
  try {
    const entries: RomAliasEntry[] = [];
    gCustomRomAliases.forEach((alias: string, name: string) => {
      entries.push({ name: name, alias: alias });
    });
    const file: RomAliasFile = { entries: entries };
    const fp = fs.openSync(`${filesDir}/${CUSTOM_ROM_ALIASES_FILE}`,
      fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(fp.fd, JSON.stringify(file));
    } finally {
      fs.closeSync(fp);
    }
  } catch {
    // 写入失败忽略（下次重命名时再尝试）
  }
}

/** 设置/更新 ROM 备注名（详情页重命名）：按 ROM 文件名记录，仅用于展示，
 *  不改动 ROM 文件本身与其关联存档/设置；立即更新内存缓存并持久化 */
export function setCustomRomAlias(filesDir: string, romName: string, alias: string): boolean {
  if (romName === '' || alias === '') {
    return false;
  }
  gCustomRomAliases.set(romName, alias);
  saveCustomRomAliases(filesDir);
  return true;
}

/** 移除 ROM 备注名（删除游戏时调用，避免映射残留垃圾条目） */
export function removeCustomRomAlias(filesDir: string, romName: string): void {
  if (gCustomRomAliases.delete(romName)) {
    saveCustomRomAliases(filesDir);
  }
}

/** 加载自定义显示名（filesDir/custom_display_names.json → 内存缓存） */
export function loadCustomDisplayNames(filesDir: string): void {
  gCustomDisplayNames.clear();
  try {
    const path = `${filesDir}/${CUSTOM_NAMES_FILE}`;
    if (!fs.accessSync(path)) {
      return;
    }
    const raw = JSON.parse(fs.readTextSync(path)) as CustomNamesFile;
    if (raw === null || raw === undefined || !Array.isArray(raw.entries)) {
      return;
    }
    for (const e of raw.entries) {
      if (typeof e.key === 'string' && typeof e.name === 'string' && e.key !== '' && e.name !== '') {
        gCustomDisplayNames.set(e.key, e.name);
      }
    }
  } catch {
    // 解析失败保持空映射
  }
}

/** 保存自定义显示名（内存缓存 → filesDir/custom_display_names.json） */
function saveCustomDisplayNames(filesDir: string): void {
  try {
    const entries: CustomNameEntry[] = [];
    gCustomDisplayNames.forEach((name: string, key: string) => {
      entries.push({ key: key, name: name });
    });
    const file: CustomNamesFile = { entries: entries };
    const fp = fs.openSync(`${filesDir}/${CUSTOM_NAMES_FILE}`,
      fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(fp.fd, JSON.stringify(file));
    } finally {
      fs.closeSync(fp);
    }
  } catch {
    // 写入失败忽略（下次重命名时再尝试）
  }
}

/** 设置/更新自定义显示名（详情页重命名）：按 ROM 内部标题记录，
 *  同标题的游戏镜像共享显示名；立即更新内存缓存并持久化 */
export function setCustomDisplayName(filesDir: string, romPath: string, romSize: number,
  ext: string, name: string): boolean {
  const title = internalTitleOf(romPath, romSize, ext);
  if (title === '') {
    return false;
  }
  gCustomDisplayNames.set(displayKeyOf(title), name);
  saveCustomDisplayNames(filesDir);
  return true;
}

/**
 * ROM 显示名：用户备注名（按 ROM 文件名记录）> 用户自定义名（按内部标题）> 内置中文映射
 *  > 内部标题，均无则用 ROM 文件名。列表/卡片/详情页标题均使用此名称。
 */
export function displayNameOf(romPath: string, romSize: number, ext: string, romName: string): string {
  // 备注名最高优先：按 ROM 文件名记录的纯展示标记，ROM 文件本身不被改动
  const alias = gCustomRomAliases.get(romName);
  if (alias !== undefined) {
    return alias;
  }
  const title = internalTitleOf(romPath, romSize, ext);
  if (title === '') {
    return romName;
  }
  const key = displayKeyOf(title);
  const custom = gCustomDisplayNames.get(key);
  if (custom !== undefined) {
    return custom;
  }
  const cn = gChineseTitleNames.get(key);
  return cn !== undefined ? cn : title;
}

/** 扫描 roms 目录重建 ROM 列表（跳过子目录，显示名排序保证列表稳定） */
export function scanRomEntries(romsDir: string): RomEntry[] {
  const list: RomEntry[] = [];
  if (!fs.accessSync(romsDir)) {
    return list;
  }
  const names: string[] = fs.listFileSync(romsDir);
  for (const name of names) {
    const path = `${romsDir}/${name}`;
    const stat = fs.statSync(path);
    if (!stat.isFile()) {
      continue; // 跳过意外出现的子目录
    }
    const ext = extensionOf(name);
    const coreId = coreForExtension(ext);
    list.push({
      name: name,
      displayName: displayNameOf(path, stat.size, ext, name),
      path: path,
      size: stat.size,
      coreId: coreId,
    });
  }
  // 显示名排序，保证列表稳定
  list.sort((a: RomEntry, b: RomEntry): number => a.displayName.localeCompare(b.displayName));
  return list;
}
