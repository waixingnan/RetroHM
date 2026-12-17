/*
 * common/ThumbnailUtil.ets —— 游戏封面（海报）下载与缓存
 * 职责：
 *   1. 按扩展名映射 libretro 缩略图库系统目录（Named_Boxarts 盒装封面）；
 *   2. 命中沙箱缓存（files/thumbnails/<ROM 名>.png）直接返回，不发网络请求；
 *   3. 未命中且「联网获取游戏封面」开启时入队下载（串行执行，避免并发请求风暴），
 *      单个下载源网络异常（超时/DNS/TLS）只跳过该源继续试备源与回退链；
 *      走完全部候选均 404（确定无封面）本会话内不重试，网络异常则下次挂载自动重试；
 *   4. 下载回退链：先按文件名匹配 libretro No-Intro 命名规范；404 时计算 ROM 的
 *      CRC32 反查 libretro 数据库得到标准名再试（rdb 按平台下载缓存一次）；
 *      仍未命中时：常见中文命名汉化 ROM 查文件名别名表；国内合集「编号.分类：
 *      游戏名」命名再解析剥前缀（繁体归简体、去尾部修饰）查中文游戏名映射表
 *      （NES 盗版移植跨平台借图）；GB/SNES/MD 系读 ROM 内部
 *      标题（GB 0x134 / SNES 0x7FC0|0xFFC0 / MD 0x120|0x150），先查已知内部标题
 *      别名表（官方内部名与标准名差异大的硬个案），再与 rdb 标准名归一化模糊匹配
 *      （编号改名/汉化/改版 ROM 兜底），全部未命中才回退占位图；候选名统一走撇号
 *      空格折叠变体（rdb 名 "Rush 'n Attack" ↔ 库文件 "Rush'n Attack"）；
 *   5. 缩略图下载源：jsdelivr 直连 GitHub 仓库（主源）+ 官方 CDN（备源）。
 */

import { fileIo as fs } from '@kit.CoreFileKit';
import { fileUri } from '@kit.CoreFileKit';
import { http, connection } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { RomEntry, internalTitleOf } from './RomLibraryUtil';
import { extensionOf, saveBaseName } from './GameUtil';
import { loadAppSettings } from './AppSettingsUtil';
import { crcCandidatesOf } from './Crc32Util';
import { lookupNameByCrc, allNamesOfSystem } from './LibretroDbUtil';
import retrohost from 'libretrohost.so';

/** 日志域与标签（hilog 过滤用：hdc shell hilog | grep RetroThumb） */
const LOG_DOMAIN = 0x0000;
const LOG_TAG = 'RetroThumb';

/** 封面缓存目录名（files/ 下） */
const THUMB_DIR_NAME = 'thumbnails';
/** libretro 缩略图库基础地址（主源 jsdelivr 直连 GitHub 仓库，备源官方 CDN） */
const THUMB_URL_BASES: string[] = [
  'https://cdn.jsdelivr.net/gh/libretro/libretro-thumbnails@master/',
  'https://thumbnails.libretro.com/',
];

/** 扩展名/核心 → libretro 缩略图库系统目录（与当前内置核心一致） */
function systemDirOf(ext: string, coreId: string): string {
  switch (ext) {
    case 'gb':
    case 'dmg':
    case 'sgb':
      return 'Nintendo - Game Boy';
    case 'gbc':
      return 'Nintendo - Game Boy Color';
    case 'nes':
    case 'unf':
    case 'unif':
    case 'qd':
      return 'Nintendo - Nintendo Entertainment System';
    case 'fds':
      return 'Nintendo - Family Computer Disk System';
    case 'gba':
      return 'Nintendo - Game Boy Advance';
    default:
      return '';
  }
}

/** 封面缓存文件路径（完整 ROM 文件名 + .png，避免不同格式同名冲突） */
export function thumbnailPathOf(filesDir: string, romName: string): string {
  return `${filesDir}/${THUMB_DIR_NAME}/${romName}.png`;
}

/**
 * 封面显示用沙箱 URI（Image 组件不能直接加载沙箱路径，
 * 必须经 fileUri.getUriFromPath 转为 file:// URI 才能显示）。
 */
export function thumbnailUriOf(filesDir: string, romName: string): string {
  return fileUri.getUriFromPath(thumbnailPathOf(filesDir, romName));
}

/** 封面缓存目录（不存在则创建） */
function ensureThumbDir(filesDir: string): string {
  const dir = `${filesDir}/${THUMB_DIR_NAME}`;
  if (!fs.accessSync(dir)) {
    fs.mkdirSync(dir, true);
  }
  return dir;
}

/** 校验本地文件是完整 PNG（≥100 字节且魔数 89 50 4E 47 0D 0A 1A 0A） */
function isValidPngFile(path: string): boolean {
  try {
    if (fs.statSync(path).size < 100) {
      return false;
    }
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    try {
      const head = new ArrayBuffer(8);
      if (fs.readSync(file.fd, head) < 8) {
        return false;
      }
      const b = new Uint8Array(head);
      return b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47
        && b[4] === 0x0d && b[5] === 0x0a && b[6] === 0x1a && b[7] === 0x0a;
    } finally {
      fs.closeSync(file);
    }
  } catch {
    return false;
  }
}

/** 是否已有封面缓存（损坏/不完整的缓存文件会被清除，下次调用触发重新下载） */
export function hasThumbnail(filesDir: string, romName: string): boolean {
  const path = thumbnailPathOf(filesDir, romName);
  if (!fs.accessSync(path)) {
    return false;
  }
  if (isValidPngFile(path)) {
    return true;
  }
  hilog.warn(LOG_DOMAIN, LOG_TAG, 'thumb cache invalid, removed: %{public}s', romName);
  try {
    fs.unlinkSync(path);
  } catch {
    // 删除失败不影响后续下载覆盖
  }
  return false;
}

/** 本会话内下载失败的 ROM 文件名（避免反复请求同一地址） */
const gMissSet: Set<string> = new Set<string>();

/** 串行任务链：封面下载逐个执行，避免首屏大量并发请求 */
let gTaskChain: Promise<void> = Promise.resolve();

/**
 * 单次封面下载的结果状态。
 * 网络异常（超时/DNS/TLS）与确定 404 区分：仅 404（走完全部候选仍无）记入 gMissSet；
 * 网络异常不记 miss，卡片下次挂载时自动重试。
 */
class FetchOutcome {
  hadNetworkError: boolean = false;
}

/**
 * 下载单个候选名的封面到缓存（依次尝试各下载源；HTTP 200 才落盘，临时文件写完改名防半截图片）。
 * 单个源网络异常（超时/DNS/TLS 抛异常而非返回非 200）只跳过该源继续试下一个，
 * 不中断整个回退链。
 */
async function fetchThumbnail(filesDir: string, romName: string, systemDir: string,
  candidate: string, outcome: FetchOutcome): Promise<boolean> {
  // rdb 名与缩略图文件名在撇号空格上有差异（如 "Rush 'n Attack" vs "Rush'n Attack"），折叠变体兜底
  const variants: string[] = [candidate];
  const collapsed = candidate.replace(/ '/g, "'");
  if (collapsed !== candidate) {
    variants.push(collapsed);
  }
  for (const cand of variants) {
    for (const base of THUMB_URL_BASES) {
      const url = `${base}${encodeURIComponent(systemDir)}/Named_Boxarts/`
        + `${encodeURIComponent(cand)}.png`;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb fetch: %{public}s', url);
      const client = http.createHttp();
      try {
        const resp = await client.request(url, {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          connectTimeout: 10000,
          readTimeout: 15000,
        });
        if (resp.responseCode !== 200) {
          hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb miss %{public}d: %{public}s', resp.responseCode, url);
          continue;
        }
        const data = resp.result;
        if (!(data instanceof ArrayBuffer) || data.byteLength === 0) {
          hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb empty body: %{public}s', url);
          continue;
        }
        ensureThumbDir(filesDir);
        const finalPath = thumbnailPathOf(filesDir, romName);
        const tmpPath = `${finalPath}.tmp`;
        const file = fs.openSync(tmpPath,
          fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        let written = 0;
        try {
          written = fs.writeSync(file.fd, data);
        } finally {
          fs.closeSync(file);
        }
        fs.renameSync(tmpPath, finalPath);
        // 诊断：落盘后回读文件大小与 PNG 魔数，确认内容完整
        const stat = fs.statSync(finalPath);
        const head = new ArrayBuffer(8);
        const rf = fs.openSync(finalPath, fs.OpenMode.READ_ONLY);
        try {
          fs.readSync(rf.fd, head);
        } finally {
          fs.closeSync(rf);
        }
        const bytes = new Uint8Array(head);
        let sig = '';
        for (let i = 0; i < bytes.length; i++) {
          sig += bytes[i].toString(16).padStart(2, '0');
        }
        hilog.info(LOG_DOMAIN, LOG_TAG,
          'thumb saved %{public}s: written=%{public}d size=%{public}d sig=%{public}s',
          finalPath, written, stat.size, sig);
        return true;
      } catch (error) {
        // 网络异常：标记后继续试下一个源/候选，不中断回退链
        const err = error as BusinessError;
        outcome.hadNetworkError = true;
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'thumb net error %{public}d %{public}s: %{public}s',
          err.code, err.message ?? '', url);
      } finally {
        client.destroy();
      }
    }
  }
  return false;
}

/**
 * 去掉 GoodTools 风格的中括号标签（汉化/训练器/版本等修饰）得到基础游戏名。
 * 如 "Bomberman (Japan)[tr zh MS emumax][v.20060219]" → "Bomberman (Japan)"。
 */
function cleanTaggedName(name: string): string {
  return name.replace(/\[[^\]]*\]/g, '').replace(/\s{2,}/g, ' ').trim();
}

/**
 * 去掉尾部圆括号地区/版本标签得到裸名（仅当它是最后一段时）。
 * 如 "Bomberman (Japan)" → "Bomberman"；"Street Fighter II (USA)" → "Street Fighter II"。
 * 用于基础名无封面时以裸名在 rdb 全名中做前缀模糊匹配（同作其他地区版本）。
 */
function stripRegionTail(name: string): string {
  return name.replace(/\s*\([^)]*\)\s*$/, '').trim();
}

/** 去空格归一化：小写、仅保留字母数字（内部标题常无空格或被 11 字节截断） */
function stripNorm(s: string): string {
  return s.toLowerCase().replace(/[^a-z0-9]/g, '');
}

/** 标题匹配用归一化：小写、非字母数字折叠为单空格（地区词判断用） */
function normalizeForMatch(s: string): string {
  return s.toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
}

/** 带得分的标准名候选 */
class ScoredName {
  name: string;
  score: number;

  constructor(name: string, score: number) {
    this.name = name;
    this.score = score;
  }
}

/**
 * 标题键中的独立数字 2/3/4/5 转罗马数字（内部标题 "Bare Knuckle3" ↔
 * 标准名 "Bare Knuckle III"；多位数如 96 不转换）。
 */
function romanizeKey(key: string): string {
  let out = '';
  for (let i = 0; i < key.length; i++) {
    const c = key.charAt(i);
    const prev = i > 0 ? key.charAt(i - 1) : '';
    const next = i + 1 < key.length ? key.charAt(i + 1) : '';
    const prevDigit = prev >= '0' && prev <= '9';
    const nextDigit = next >= '0' && next <= '9';
    if (!prevDigit && !nextDigit) {
      if (c === '2') {
        out += 'ii';
        continue;
      }
      if (c === '3') {
        out += 'iii';
        continue;
      }
      if (c === '4') {
        out += 'iv';
        continue;
      }
      if (c === '5') {
        out += 'v';
        continue;
      }
    }
    out += c;
  }
  return out;
}

/**
 * 按去空格归一化标题在标准名列表中挑匹配候选（置信度降序，最多 3 个）。
 * 原键与罗马数字变体键（2→II）都参与匹配；
 * 完全一致 > 前缀 > 包含（仅长标题）；同级名字越短越优先，USA > Europe/World > Japan 加权。
 */
function matchNamesByTitle(titleKey: string, names: string[]): string[] {
  const keys: string[] = [titleKey];
  const roman = romanizeKey(titleKey);
  if (roman !== titleKey) {
    keys.push(roman);
  }
  const scored: ScoredName[] = [];
  for (const name of names) {
    const n = stripNorm(name);
    let score = 0;
    for (const k of keys) {
      if (n === k) {
        score = Math.max(score, 40000);
      } else if (n.startsWith(k)) {
        score = Math.max(score, 30000);
      } else if (k.length >= 6 && n.includes(k)) {
        score = Math.max(score, 20000);
      }
    }
    if (score === 0) {
      continue;
    }
    score -= n.length;
    const tokens = normalizeForMatch(name).split(' ');
    if (tokens.indexOf('usa') >= 0) {
      score += 500;
    } else if (tokens.indexOf('europe') >= 0 || tokens.indexOf('world') >= 0) {
      score += 300;
    } else if (tokens.indexOf('japan') >= 0) {
      score += 50;
    }
    scored.push(new ScoredName(name, score));
  }
  scored.sort((a: ScoredName, b: ScoredName): number => b.score - a.score);
  const out: string[] = [];
  for (const s of scored) {
    if (out.length >= 3) {
      break;
    }
    out.push(s.name);
  }
  return out;
}

/** 封面候选：标准名 + 所在系统目录（内部标题匹配可能跨 GB/GBC 目录） */
class ArtCandidate {
  readonly systemDir: string;
  readonly name: string;

  constructor(systemDir: string, name: string) {
    this.systemDir = systemDir;
    this.name = name;
  }
}

const GB_ART_DIR = 'Nintendo - Game Boy';
const GBC_ART_DIR = 'Nintendo - Game Boy Color';
const NES_ART_DIR = 'Nintendo - Nintendo Entertainment System';
const SNES_ART_DIR = 'Nintendo - Super Nintendo Entertainment System';

/**
 * 已知 GB/GBC 官方内部标题 → 封面候选（官方内部名与 No-Intro 标准名差异大、
 * 无法归一化匹配的硬个案；键为 stripNorm 后的内部标题，文件名均已在缩略图仓库确认存在）。
 */
const gTitleAlias: Map<string, ArtCandidate[]> = new Map<string, ArtCandidate[]>();
gTitleAlias.set('zeldadin',
  [new ArtCandidate(GBC_ART_DIR, 'Legend of Zelda, The - Oracle of Seasons (USA)')]);
gTitleAlias.set('zeldanayr',
  [new ArtCandidate(GBC_ART_DIR, 'Legend of Zelda, The - Oracle of Ages (USA)')]);
gTitleAlias.set('zeldanayru',
  [new ArtCandidate(GBC_ART_DIR, 'Legend of Zelda, The - Oracle of Ages (USA)')]);
gTitleAlias.set('aloneinthed',
  [new ArtCandidate(GBC_ART_DIR, 'Alone in the Dark - The New Nightmare (USA) (En,Fr,Es)')]);
gTitleAlias.set('nettoukof96',
  [new ArtCandidate(GB_ART_DIR, "Nettou The King of Fighters '96 (Japan) (SGB Enhanced)")]);
gTitleAlias.set('resevil', [
  new ArtCandidate(GB_ART_DIR, 'Resident Evil (World) (v8.0) (Aftermarket) (GB Studio)'),
  new ArtCandidate(GBC_ART_DIR, 'Resident Evil Gaiden (USA)'),
]);
// SNES 汉化 ROM 内部标题（官方内部名与标准名差异大，通用归一化匹配不到的硬个案）
gTitleAlias.set('superstreetfighter2',
  [new ArtCandidate(SNES_ART_DIR, 'Super Street Fighter II (USA)')]);
gTitleAlias.set('1465allstarsworld',
  [new ArtCandidate(SNES_ART_DIR, 'Super Mario All-Stars + Super Mario World (USA)')]);
gTitleAlias.set('furainosirenchs',
  [new ArtCandidate(SNES_ART_DIR, 'Fushigi no Dungeon 2 - Fuurai no Shiren (Japan)')]);
// MD 汉化 ROM 内部标题（官方内部名与标准名差异大、或 rdb 名在封面库不存在的硬个案）
const MD_ART_DIR = 'Sega - Mega Drive - Genesis';
gTitleAlias.set('contrahardcorps',
  [new ArtCandidate(MD_ART_DIR, 'Contra - Hard Corps (USA, Korea)')]);
gTitleAlias.set('bareknuckle2',
  [new ArtCandidate(MD_ART_DIR, 'Streets of Rage 2 (USA)')]);
gTitleAlias.set('bareknuckle3',
  [new ArtCandidate(MD_ART_DIR, 'Streets of Rage 3 (USA)')]);
// MD 上名为 "CONTRA" 的汉化 ROM：官方只有 Contra - Hard Corps 一个 Contra 系作品
gTitleAlias.set('contrahttpphanteam126com',
  [new ArtCandidate(MD_ART_DIR, 'Contra - Hard Corps (USA, Korea)')]);

/**
 * 常见中文 ROM 文件名（含扩展名前的完整文件名）→ 封面候选。
 * 中文命名汉化 ROM 的 CRC 多不在官方库且 NES 无内部标题，仅能按文件名映射；
 * 文件名均已在缩略图仓库 Named_Boxarts 目录确认存在。
 */
const gFileNameAlias: Map<string, ArtCandidate[]> = new Map<string, ArtCandidate[]>();
gFileNameAlias.set('魂斗罗', [new ArtCandidate(NES_ART_DIR, 'Contra (USA)')]);
gFileNameAlias.set('绿色军团', [new ArtCandidate(NES_ART_DIR, "Rush'n Attack (USA)")]);

/** 繁体 → 简体常用字映射（国内合集 ROM 文件名常见字；逐字查表，无映射保留原字） */
const gT2STable: Map<string, string> = new Map<string, string>();
gT2STable.set('戰', '战');
gT2STable.set('傳', '传');
gT2STable.set('説', '说');
gT2STable.set('說', '说');
gT2STable.set('爾', '尔');
gT2STable.set('達', '达');
gT2STable.set('車', '车');
gT2STable.set('馬', '马');
gT2STable.set('龍', '龙');
gT2STable.set('漢', '汉');
gT2STable.set('風', '风');
gT2STable.set('雲', '云');
gT2STable.set('電', '电');
gT2STable.set('飛', '飞');
gT2STable.set('劍', '剑');
gT2STable.set('槍', '枪');
gT2STable.set('惡', '恶');
gT2STable.set('靈', '灵');
gT2STable.set('獸', '兽');
gT2STable.set('鳥', '鸟');
gT2STable.set('俠', '侠');
gT2STable.set('夢', '梦');
gT2STable.set('記', '记');
gT2STable.set('紀', '纪');
gT2STable.set('鬥', '斗');
gT2STable.set('頭', '头');
gT2STable.set('國', '国');
gT2STable.set('無', '无');
gT2STable.set('雙', '双');
gT2STable.set('隊', '队');
gT2STable.set('樂', '乐');
gT2STable.set('亂', '乱');
gT2STable.set('畫', '画');
gT2STable.set('劇', '剧');
gT2STable.set('鐵', '铁');
gT2STable.set('銀', '银');
gT2STable.set('錄', '录');
gT2STable.set('覺', '觉');
gT2STable.set('聖', '圣');
gT2STable.set('騎', '骑');
gT2STable.set('壓', '压');
gT2STable.set('強', '强');
gT2STable.set('籃', '篮');
gT2STable.set('陸', '陆');
gT2STable.set('運', '运');
gT2STable.set('並', '并');
gT2STable.set('遠', '远');
gT2STable.set('發', '发');
gT2STable.set('門', '门');
gT2STable.set('關', '关');
gT2STable.set('師', '师');
gT2STable.set('島', '岛');
gT2STable.set('賽', '赛');
gT2STable.set('擊', '击');
gT2STable.set('絕', '绝');
gT2STable.set('殺', '杀');
gT2STable.set('橋', '桥');
gT2STable.set('貝', '贝');

/** 繁体字符串 → 简体（仅映射 gT2STable 中的常见游戏用字） */
function toSimplified(s: string): string {
  let out = '';
  for (let i = 0; i < s.length; i++) {
    const c = s.charAt(i);
    const mapped = gT2STable.get(c);
    out += mapped ?? c;
  }
  return out;
}

/**
 * 解析国内合集 ROM 文件名得到游戏名键：
 * 「编号.分类：游戏名」（如 "12.格斗：街霸12人"）先剥编号与分类前缀，
 * 「编号.游戏名」（无分类冒号）只剥编号前缀；结果繁体归简体、去尾部修饰
 * （-新版/-加强版/-汉化版 等、(中文)/(chs) 圆括号标签、中文主体后的
 * 空格描述后缀）。非合集编号命名返回空串。
 */
function parseCollectionGameName(baseName: string): string {
  const simplified = toSimplified(baseName);
  let m = simplified.match(/^\d{1,3}[.．、]\s*[^：:]{1,10}[：:]\s*(.+)$/);
  if (m === null) {
    m = simplified.match(/^\d{1,3}[.．、]\s*(.+)$/);
  }
  if (m === null || m.length < 2) {
    return '';
  }
  let game = m[1] ?? '';
  // 去尾部圆括号中文标签：(中文)/(简体中文)/(繁体中文)/(汉化)/(chs)/(cht) 等
  game = game.replace(/\s*\((中文|简体中文|繁体中文|汉化|汉化版|chs|cht)\)$/i, '');
  // 去尾部修饰：-新版/-加强版/-汉化版 等
  game = game.replace(/[-－]\s*(新版|旧版|加强版|完美版|汉化版|修改版|无敌版|最终版|特别版)$/, '');
  // 中文游戏名几乎不含空格：主体含中文时剥「空格 + 描述后缀」
  // （如 "三国志2-霸王的大陆 手机能运行人名并音版" → "三国志2-霸王的大陆"）
  const parts = game.split(' ');
  const head = parts[0] ?? '';
  if (head !== '' && head !== game && /[\u4e00-\u9fff]/.test(head)) {
    game = head;
  }
  return game.trim();
}

/**
 * 国内合集常见中文游戏名（parseCollectionGameName 解析出的简体名）→ 封面候选。
 * NES 盗版移植无官方封面时跨平台借图（如街霸12人借 SNES 版封面）；
 * 文件名均已在缩略图仓库 Named_Boxarts 目录确认存在。
 */
const gChineseGameThumbs: Map<string, ArtCandidate[]> = new Map<string, ArtCandidate[]>();
gChineseGameThumbs.set('街霸12人', [new ArtCandidate(SNES_ART_DIR, 'Street Fighter II (USA)')]);
gChineseGameThumbs.set('十二人街霸', [new ArtCandidate(SNES_ART_DIR, 'Street Fighter II (USA)')]);
gChineseGameThumbs.set('塞尔达传说2', [new ArtCandidate(NES_ART_DIR, 'Zelda II - The Adventure of Link (USA)')]);
gChineseGameThumbs.set('塞尔达传说II', [new ArtCandidate(NES_ART_DIR, 'Zelda II - The Adventure of Link (USA)')]);
gChineseGameThumbs.set('成吉思汗', [new ArtCandidate(NES_ART_DIR, 'Genghis Khan (USA)')]);
gChineseGameThumbs.set('三国志2-霸王的大陆', [new ArtCandidate(NES_ART_DIR, 'Sangokushi II (Japan)')]);
gChineseGameThumbs.set('三国志2霸王的大陆', [new ArtCandidate(NES_ART_DIR, 'Sangokushi II (Japan)')]);
gChineseGameThumbs.set('三国志2', [new ArtCandidate(NES_ART_DIR, 'Sangokushi II (Japan)')]);

/**
 * 内部标题回退（GB/SNES 共用）：先查已知内部标题别名表，再用去空格归一化标题
 * 与 rdb 标准名模糊匹配（最多 3 个候选依次尝试）。
 */
async function tryTitleFallback(filesDir: string, rom: RomEntry, systemDir: string,
  title: string, triedNames: Set<string>, outcome: FetchOutcome): Promise<boolean> {
  const titleKey = stripNorm(title);
  // 1) 已知内部标题别名表（官方内部名与标准名差异大的硬个案）
  const alias = gTitleAlias.get(titleKey);
  if (alias !== undefined) {
    for (const cand of alias) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb retry by alias "%{public}s" -> %{public}s: %{public}s',
        title, cand.name, rom.name);
      if (await fetchThumbnail(filesDir, rom.name, cand.systemDir, cand.name, outcome)) {
        return true;
      }
    }
  }
  // 2) 归一化模糊匹配 rdb 标准名（前缀/包含，最多 3 个候选依次尝试）
  if (titleKey.length >= 4) {
    const names = await allNamesOfSystem(filesDir, systemDir);
    const cands = matchNamesByTitle(titleKey, names);
    for (const cand of cands) {
      if (triedNames.has(cand)) {
        continue;
      }
      triedNames.add(cand);
      hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb retry by title "%{public}s" -> %{public}s: %{public}s',
        title, cand, rom.name);
      if (await fetchThumbnail(filesDir, rom.name, systemDir, cand, outcome)) {
        return true;
      }
    }
  }
  return false;
}

/**
 * 下载单个封面：先按文件名试，404 再按 CRC32 反查标准名重试。
 * 反查命中的标准名 404 时，再去掉中括号标签试基础名（汉化/魔改 ROM 常有标签修饰）。
 * 每步串行在封面任务链内执行。
 */
async function downloadThumbnail(filesDir: string, rom: RomEntry,
  outcome: FetchOutcome): Promise<boolean> {
  const baseName = saveBaseName(rom.name);
  const ext = extensionOf(rom.name);
  const systemDir = systemDirOf(ext, rom.coreId);
  if (systemDir === '') {
    return false; // 未知平台（无对应封面库目录）：跳过网络请求
  }
  if (await fetchThumbnail(filesDir, rom.name, systemDir, baseName, outcome)) {
    return true;
  }
  // 文件名未命中 → CRC32 反查 libretro 数据库（rdb 按平台下载缓存一次）
  const crcs = crcCandidatesOf(rom.path, rom.size, ext);
  const crcText = crcs.map((c: number): string => `0x${c.toString(16)}`).join(', ');
  hilog.info(LOG_DOMAIN, LOG_TAG, 'crc candidates %{public}s: %{public}s', crcText, rom.name);
  const triedNames: Set<string> = new Set<string>();
  for (const crc of crcs) {
    const stdName = await lookupNameByCrc(filesDir, systemDir, crc);
    if (stdName === '' || stdName === baseName) {
      continue;
    }
    // 候选：标准名 → 去中括号标签的基础名
    const names: string[] = [stdName];
    const cleaned = cleanTaggedName(stdName);
    if (cleaned !== '' && cleaned !== stdName) {
      names.push(cleaned);
    }
    for (const cand of names) {
      if (triedNames.has(cand)) {
        continue;
      }
      triedNames.add(cand);
      hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb retry by crc %{public}s -> %{public}s: %{public}s',
        crc.toString(16), cand, rom.name);
      if (await fetchThumbnail(filesDir, rom.name, systemDir, cand, outcome)) {
        return true;
      }
    }
    // 标准名/基础名均 404 → 剥尾部地区标签后用裸名在 rdb 全名中模糊匹配
    // （汉化版 CRC 指向带 [tr zh] 标签条目，其基础名地区版本无封面，
    //   如 "Bomberman (Japan)[tr zh...]" → 树里只有 "Bomberman (USA).png"）
    const bare = stripRegionTail(cleaned);
    if (bare !== '' && bare !== cleaned) {
      const rdbNames = await allNamesOfSystem(filesDir, systemDir);
      const cands = matchNamesByTitle(stripNorm(bare), rdbNames);
      for (const cand of cands) {
        if (triedNames.has(cand)) {
          continue;
        }
        triedNames.add(cand);
        hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb retry by crc-region %{public}s -> %{public}s: %{public}s',
          stdName, cand, rom.name);
        if (await fetchThumbnail(filesDir, rom.name, systemDir, cand, outcome)) {
          return true;
        }
      }
    }
  }
  // —— CRC 未命中 → 常见中文文件名别名（汉化 ROM 的 CRC 不在官方库且 NES 无内部标题） ——
  const cnAlias = gFileNameAlias.get(baseName);
  if (cnAlias !== undefined) {
    for (const cand of cnAlias) {
      if (triedNames.has(cand.name)) {
        continue;
      }
      triedNames.add(cand.name);
      hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb retry by cn filename %{public}s -> %{public}s: %{public}s',
        baseName, cand.name, rom.name);
      if (await fetchThumbnail(filesDir, rom.name, cand.systemDir, cand.name, outcome)) {
        return true;
      }
    }
  }
  // —— 合集文件名解析回退（「编号.分类：游戏名」命名；剥前缀、繁归简后按游戏名映射；
  //    借查 gFileNameAlias 使带编号前缀的常见汉化名也能命中） ——
  const gameName = parseCollectionGameName(baseName);
  if (gameName !== '' && gameName !== baseName) {
    const gameCands = gChineseGameThumbs.get(gameName) ?? gFileNameAlias.get(gameName);
    if (gameCands !== undefined) {
      for (const cand of gameCands) {
        if (triedNames.has(cand.name)) {
          continue;
        }
        triedNames.add(cand.name);
        hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb retry by cn game "%{public}s" -> %{public}s: %{public}s',
          gameName, cand.name, rom.name);
        if (await fetchThumbnail(filesDir, rom.name, cand.systemDir, cand.name, outcome)) {
          return true;
        }
      }
    }
  }
  // —— 内部标题回退（GB/SNES/MD 系；编号改名/汉化/改版 ROM 的 CRC 不在官方库，
  //    但内部标题通常保留原名） ——
  const title = internalTitleOf(rom.path, rom.size, ext);
  if (title !== '') {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'title fallback: "%{public}s" (%{public}s, %{public}d bytes)',
      title, rom.name, rom.size);
    if (await tryTitleFallback(filesDir, rom, systemDir, title, triedNames, outcome)) {
      return true;
    }
  }
  return false;
}

/**
 * 封面获取结果（区分失败原因，供 UI 精准提示而非一律报网络错误）。
 */
export enum ThumbFetchResult {
  /** 成功（命中缓存或下载完成） */
  SUCCESS = 0,
  /** 走完全部候选均 404：线上确定无此游戏封面 */
  NOT_FOUND = 1,
  /** 网络异常（超时/DNS/TLS），下次挂载自动重试 */
  NETWORK_ERROR = 2,
  /** 「联网获取游戏封面」开关已关闭 */
  SWITCH_OFF = 3,
}

/**
 * 确保封面可用（详细结果版）：命中缓存返回 SUCCESS；
 * 未命中且「联网获取游戏封面」开启时入队下载；
 * 开关关闭返回 SWITCH_OFF，本会话已确认无封面返回 NOT_FOUND。
 */
function ensureThumbnailDetail(filesDir: string, rom: RomEntry): Promise<ThumbFetchResult> {
  if (hasThumbnail(filesDir, rom.name)) {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb cached: %{public}s', rom.name);
    return Promise.resolve(ThumbFetchResult.SUCCESS);
  }
  if (!loadAppSettings(filesDir).fetchArtwork) {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb skip (switch off): %{public}s', rom.name);
    return Promise.resolve(ThumbFetchResult.SWITCH_OFF);
  }
  // 无网络（含单机版未申请 INTERNET 权限）时直接视为无封面：
  // 避免每个卡片挂载都发起注定失败的 HTTP 请求并反复重试
  try {
    if (!connection.hasDefaultNetSync()) {
      return Promise.resolve(ThumbFetchResult.NOT_FOUND);
    }
  } catch (error) {
    return Promise.resolve(ThumbFetchResult.NOT_FOUND);
  }  if (gMissSet.has(rom.name)) {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb skip (missed before): %{public}s', rom.name);
    return Promise.resolve(ThumbFetchResult.NOT_FOUND);
  }
  return new Promise<ThumbFetchResult>((resolve) => {
    gTaskChain = gTaskChain.then(async (): Promise<void> => {
      // 排到队列时可能已被其他入口下载完成
      if (hasThumbnail(filesDir, rom.name)) {
        resolve(ThumbFetchResult.SUCCESS);
        return;
      }
      try {
        const outcome = new FetchOutcome();
        const ok = await downloadThumbnail(filesDir, rom, outcome);
        if (ok) {
          hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb saved: %{public}s', rom.name);
          resolve(ThumbFetchResult.SUCCESS);
        } else if (outcome.hadNetworkError) {
          // 网络异常（超时/DNS/TLS）：不记 miss，卡片下次挂载时自动重试
          hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb failed (network error, will retry): %{public}s', rom.name);
          resolve(ThumbFetchResult.NETWORK_ERROR);
        } else {
          // 走完全部候选均 404：确定无封面，本会话不再重试
          hilog.info(LOG_DOMAIN, LOG_TAG, 'thumb failed (no retry this session): %{public}s', rom.name);
          gMissSet.add(rom.name);
          resolve(ThumbFetchResult.NOT_FOUND);
        }
      } catch (error) {
        const err = error as BusinessError;
        hilog.error(LOG_DOMAIN, LOG_TAG, 'thumb error %{public}d %{public}s: %{public}s',
          err.code, err.message ?? '', rom.name);
        gMissSet.add(rom.name);
        resolve(ThumbFetchResult.NOT_FOUND);
      }
    });
  });
}

/**
 * 确保封面可用（布尔版，卡片挂载自动加载用）：命中缓存或下载成功返回 true。
 */
export function ensureThumbnail(filesDir: string, rom: RomEntry): Promise<boolean> {
  return ensureThumbnailDetail(filesDir, rom).then((r: ThumbFetchResult): boolean =>
    r === ThumbFetchResult.SUCCESS);
}

/** 帧封面默认提取帧数（约 5 秒游戏画面，多落在标题/演示画面） */
const FRAME_COVER_FRAMES = 300;

/** 帧封面本会话提取失败的 ROM（滚动反复挂载时不重复跑核心；手动菜单可清除重试） */
const gFrameMissSet: Set<string> = new Set<string>();

/**
 * 用游戏内实际画面生成封面（原生侧离线加载核心跑 N 帧截末帧为 PNG）：
 * 网络封面不可用时的本地回退，也供长按菜单手动触发。
 * 自动场景失败会话内不重试（返回 false）；手动场景传 force 清除失败标记。
 */
export function extractFrameCover(filesDir: string, rom: RomEntry, force: boolean): Promise<boolean> {
  if (force) {
    gFrameMissSet.delete(rom.name);
  } else if (gFrameMissSet.has(rom.name)) {
    return Promise.resolve(false);
  }
  ensureThumbDir(filesDir);
  const outPath = thumbnailPathOf(filesDir, rom.name);
  return retrohost.extractRomFrame(filesDir, rom.path, rom.coreId, FRAME_COVER_FRAMES, outPath)
    .then((ok: boolean): boolean => {
      if (!ok) {
        gFrameMissSet.add(rom.name);
      } else {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'frame cover saved for %{public}s', rom.name);
      }
      return ok;
    });
}

/** 手动自定义封面的最大像素宽（等比缩放，避免相册原图直接入缓存过大） */
const CUSTOM_THUMB_MAX_WIDTH = 640;

/**
 * 手动重新获取封面（卡片长按菜单入口）：清除本会话 miss 标记并删除旧缓存，
 * 强制走完整下载回退链。返回详细结果（区分无封面/网络错误，供 UI 精准提示）。
 */
export async function refreshThumbnail(filesDir: string, rom: RomEntry): Promise<ThumbFetchResult> {
  gMissSet.delete(rom.name);
  const path = thumbnailPathOf(filesDir, rom.name);
  if (fs.accessSync(path)) {
    try {
      fs.unlinkSync(path);
    } catch {
      // 删除失败不阻断重新下载覆盖
    }
  }
  return ensureThumbnailDetail(filesDir, rom);
}

/**
 * 保存用户手动选择的封面：相册 URI 解码 → 等比缩放（宽上限 640px）→ 转 PNG
 * 写入封面缓存路径（覆盖下载封面；临时文件写完改名防半截图片）。
 * 返回是否保存成功（用户取消返回 false）。
 */
export async function saveCustomThumbnail(filesDir: string, romName: string,
  sourceUri: string): Promise<boolean> {
  ensureThumbDir(filesDir);
  const src = fs.openSync(sourceUri, fs.OpenMode.READ_ONLY);
  try {
    const source = image.createImageSource(src.fd);
    const pixelMap = await source.createPixelMap();
    try {
      const info = await pixelMap.getImageInfo();
      if (info.size.width > CUSTOM_THUMB_MAX_WIDTH) {
        const ratio = CUSTOM_THUMB_MAX_WIDTH / info.size.width;
        await pixelMap.scale(ratio, ratio);
      }
      const packer = image.createImagePacker();
      try {
        const data = await packer.packToData(pixelMap,
          { format: 'image/png', quality: 90 });
        const finalPath = thumbnailPathOf(filesDir, romName);
        const tmpPath = `${finalPath}.tmp`;
        const dst = fs.openSync(tmpPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(dst.fd, data);
        } finally {
          fs.closeSync(dst);
        }
        fs.renameSync(tmpPath, finalPath);
        hilog.info(LOG_DOMAIN, LOG_TAG, 'custom thumb saved: %{public}s (%{public}d bytes)',
          romName, data.byteLength);
        return true;
      } finally {
        packer.release();
      }
    } finally {
      pixelMap.release();
    }
  } finally {
    fs.closeSync(src);
  }
}

/** 封面空白检测缓存：key = 封面路径，value = 是否纯黑/纯白（无效封面） */
const blankThumbCache: Map<string, boolean> = new Map<string, boolean>();

/**
 * 检测封面图是否为纯黑/纯白（无效封面）：
 * 降采样到 16×16 解码，平均亮度 < 12（纯黑）或 > 243（纯白）视为无效；
 * 解码失败也视为无效（回退占位更安全）。结果按路径缓存，滚动无重复开销。
 */
export async function isBlankThumbnail(path: string): Promise<boolean> {
  const cached = blankThumbCache.get(path);
  if (cached !== undefined) {
    return cached;
  }
  let blank = true;
  let file: fs.File | null = null;
  try {
    // path 为 file:// URI，需先取 fd 再解码（image.createImageSource 不接受 URI 字符串）
    file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const source = image.createImageSource(file.fd);
    const desiredSize: image.Size = { width: 16, height: 16 };
    const pixelMap = await source.createPixelMap({ desiredSize });
    const buf = new ArrayBuffer(16 * 16 * 4);
    await pixelMap.readPixelsToBuffer(buf);
    const px = new Uint8Array(buf);
    let sum = 0;
    for (let i = 0; i < px.length; i += 4) {
      sum += (px[i] + px[i + 1] + px[i + 2]) / 3;
    }
    const avg = sum / (px.length / 4);
    blank = avg < 12 || avg > 243;
    pixelMap.release();
    source.release();
  } catch (error) {
    const err = error as BusinessError;
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'blank check failed %{public}s: %{public}s', path, err.message);
    blank = true;
  } finally {
    if (file !== null) {
      fs.closeSync(file);
    }
  }
  blankThumbCache.set(path, blank);
  return blank;
}

/** 清除某封面的空白检测缓存（重新生成/自定义封面后调用，使新图重新检测） */
export function invalidateBlankThumbnail(path: string): void {
  blankThumbCache.delete(path);
}