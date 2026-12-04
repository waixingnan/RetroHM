/*
 * common/LibretroDbUtil.ets —— libretro 数据库（.rdb）下载、缓存、解析与 CRC 反查
 * 职责：
 *   1. 文件名未命中封面时，用 ROM 的 CRC32 反查 libretro 数据库得到 No-Intro 标准名；
 *   2. .rdb 为 libretro-db 二进制格式：16 字节头（"RARCHDB\0" + 大端 uint64 元数据偏移）
 *      + MessagePack 记录流（每条为 map：name/rom_name/crc/md5/...）+ 0xC0 哨兵；
 *   3. rdb 按平台下载一次缓存到 files/libretro-db/，解析结果驻留内存（CRC → 标准名）；
 *   4. 下载源：jsdelivr 主源 + GitHub raw 备源；均失败或解析失败本会话内不再重试。
 */

import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';

/** 日志域与标签（与 ThumbnailUtil 一致，hilog 过滤 RetroThumb） */
const LOG_DOMAIN = 0x0000;
const LOG_TAG = 'RetroThumb';

/** rdb 缓存目录名（files/ 下） */
const DB_DIR_NAME = 'libretro-db';

/** rdb 下载源（目录前缀，后接 URL 编码的 <系统目录>.rdb） */
const DB_SOURCES: string[] = [
  'https://cdn.jsdelivr.net/gh/libretro/libretro-database@master/rdb/',
  'https://raw.githubusercontent.com/libretro/libretro-database/master/rdb/',
];

/** 各系统解析结果内存缓存（系统目录 → CRC32 → 标准名） */
const gDbCache: Map<string, Map<number, string>> = new Map<string, Map<number, string>>();

/** 本会话下载/解析失败的系统目录（避免反复下载） */
const gDbFailed: Set<string> = new Set<string>();

/** rdb 缓存文件路径 */
function dbPathOf(filesDir: string, systemDir: string): string {
  return `${filesDir}/${DB_DIR_NAME}/${systemDir}.rdb`;
}

/** 确保 rdb 缓存目录存在 */
function ensureDbDir(filesDir: string): string {
  const dir = `${filesDir}/${DB_DIR_NAME}`;
  if (!fs.accessSync(dir)) {
    fs.mkdirSync(dir, true);
  }
  return dir;
}

/** 从下载源拉取某系统的 rdb 并写入缓存文件 */
async function downloadDb(filesDir: string, systemDir: string): Promise<boolean> {
  // 【联网下载海报功能已屏蔽】不再联网下载 rdb 数据库（仅使用已有本地缓存），原下载逻辑见下方注释
  /*
  ensureDbDir(filesDir);
  for (const base of DB_SOURCES) {
    const url = `${base}${encodeURIComponent(systemDir)}.rdb`;
    const client = http.createHttp();
    try {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'rdb fetch: %{public}s', url);
      const resp = await client.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 60000,
      });
      const data = resp.result;
      if (resp.responseCode !== 200 || !(data instanceof ArrayBuffer) || data.byteLength < 32) {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'rdb miss %{public}d: %{public}s', resp.responseCode, url);
        continue;
      }
      const finalPath = dbPathOf(filesDir, systemDir);
      const tmpPath = `${finalPath}.tmp`;
      const file = fs.openSync(tmpPath,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, data);
      } finally {
        fs.closeSync(file);
      }
      fs.renameSync(tmpPath, finalPath);
      return true;
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'rdb error %{public}d %{public}s: %{public}s',
        err.code, err.message ?? '', url);
    } finally {
      client.destroy();
    }
  }
  */
  return false;
}

/**
 * RdbReader —— .rdb 记录流扫描器（MessagePack 子集）。
 * 每条记录为 map，仅提取 name（str）与 crc（bin8/bin16/bin32 前 4 字节大端，或整型），
 * 其余字段（description/rom_name/md5/sha1 等）直接跳过不解码。
 */
class RdbReader {
  private bytes: Uint8Array = new Uint8Array(0);
  private view: DataView = new DataView(new ArrayBuffer(0));
  private pos: number = 0;
  private decoder: util.TextDecoder = util.TextDecoder.create('utf-8');

  constructor(buffer: ArrayBuffer) {
    this.bytes = new Uint8Array(buffer);
    this.view = new DataView(buffer);
    this.pos = 16; // 跳过 "RARCHDB\0" + 8 字节元数据偏移
  }

  /** 是否到达记录流末尾（EOF 或 0xC0 哨兵） */
  atEnd(): boolean {
    if (this.pos >= this.bytes.length) {
      return true;
    }
    return this.bytes[this.pos] === 0xC0;
  }

  /** 扫描全部记录，写入目标映射（CRC → 标准名，先到先得） */
  parseInto(map: Map<number, string>): void {
    let guard = 0;
    while (!this.atEnd()) {
      this.readRecord(map);
      guard++;
      if (guard > 2000000) {
        break; // 防御性上限（正常记录数 <= 数十万）
      }
    }
  }

  /** 读取单条记录（map 头 + 逐对键值），格式异常时跳到末尾终止 */
  private readRecord(map: Map<number, string>): void {
    const head = this.readByte();
    let pairCount = -1;
    if (head >= 0x80 && head <= 0x8F) {
      pairCount = head & 0x0F; // fixmap
    } else if (head === 0xDE) {
      pairCount = this.readUint16(); // map16
    } else if (head === 0xDF) {
      pairCount = this.readUint32(); // map32
    } else {
      this.pos = this.bytes.length; // 非记录头，终止
      return;
    }
    let name = '';
    let crc = -1;
    for (let i = 0; i < pairCount; i++) {
      const key = this.readStringValue();
      if (key === 'name') {
        name = this.readStringValue();
      } else if (key === 'crc') {
        crc = this.readCrcValue();
      } else {
        this.skipValue();
      }
    }
    if (name !== '' && crc >= 0 && !map.has(crc)) {
      map.set(crc, name);
    }
  }

  /** 读 1 字节（越界返回 -1 并终止扫描） */
  private readByte(): number {
    if (this.pos >= this.bytes.length) {
      this.pos = this.bytes.length;
      return -1;
    }
    const b = this.bytes[this.pos];
    this.pos++;
    return b;
  }

  /** 读大端 uint16 */
  private readUint16(): number {
    if (this.pos + 2 > this.bytes.length) {
      this.pos = this.bytes.length;
      return 0;
    }
    const v = this.view.getUint16(this.pos);
    this.pos += 2;
    return v;
  }

  /** 读大端 uint32 */
  private readUint32(): number {
    if (this.pos + 4 > this.bytes.length) {
      this.pos = this.bytes.length;
      return 0;
    }
    const v = this.view.getUint32(this.pos);
    this.pos += 4;
    return v;
  }

  /** 读 msgpack 字符串（fixstr/str8/str16/str32）；非字符串 token 消费掉并返回空串（保持字段同步） */
  private readStringValue(): string {
    if (this.pos >= this.bytes.length) {
      this.pos = this.bytes.length;
      return '';
    }
    const b = this.bytes[this.pos];
    if (!((b >= 0xA0 && b <= 0xBF) || b === 0xD9 || b === 0xDA || b === 0xDB)) {
      this.skipValue(); // 非字符串值：消费跳过，保证后续字段对齐
      return '';
    }
    let len = 0;
    let headLen = 0;
    if (b >= 0xA0 && b <= 0xBF) {
      len = b & 0x1F;
      headLen = 1;
    } else if (b === 0xD9) {
      if (this.pos + 1 >= this.bytes.length) {
        this.pos = this.bytes.length;
        return '';
      }
      len = this.bytes[this.pos + 1];
      headLen = 2;
    } else if (b === 0xDA) {
      if (this.pos + 2 > this.bytes.length) {
        this.pos = this.bytes.length;
        return '';
      }
      len = this.view.getUint16(this.pos + 1);
      headLen = 3;
    } else {
      if (this.pos + 3 > this.bytes.length) {
        this.pos = this.bytes.length;
        return '';
      }
      len = this.view.getUint32(this.pos + 1);
      headLen = 5;
    }
    const start = this.pos + headLen;
    if (start + len > this.bytes.length) {
      this.pos = this.bytes.length;
      return '';
    }
    this.pos = start + len;
    return this.decodeUtf8(start, len);
  }

  /** 读记录的 crc 值：bin8/bin16/bin32 取前 4 字节大端，或无符号整型；其余消费掉并返回 -1 */
  private readCrcValue(): number {
    if (this.pos >= this.bytes.length) {
      this.pos = this.bytes.length;
      return -1;
    }
    const b = this.bytes[this.pos];
    if (b === 0xC4 || b === 0xC5 || b === 0xC6) {
      // bin8/bin16/bin32
      let len = 0;
      let headLen = 0;
      if (b === 0xC4) {
        if (this.pos + 1 >= this.bytes.length) {
          this.pos = this.bytes.length;
          return -1;
        }
        len = this.bytes[this.pos + 1];
        headLen = 2;
      } else if (b === 0xC5) {
        if (this.pos + 2 > this.bytes.length) {
          this.pos = this.bytes.length;
          return -1;
        }
        len = this.view.getUint16(this.pos + 1);
        headLen = 3;
      } else {
        if (this.pos + 3 > this.bytes.length) {
          this.pos = this.bytes.length;
          return -1;
        }
        len = this.view.getUint32(this.pos + 1);
        headLen = 5;
      }
      const start = this.pos + headLen;
      if (len < 4 || start + 4 > this.bytes.length) {
        this.pos = this.bytes.length;
        return -1;
      }
      const v = this.view.getUint32(start);
      this.pos = start + len;
      return v;
    }
    if (b === 0xCE) {
      if (this.pos + 4 > this.bytes.length) {
        this.pos = this.bytes.length;
        return -1;
      }
      const v = this.view.getUint32(this.pos + 1);
      this.pos += 5;
      return v;
    }
    if (b === 0xCC) {
      if (this.pos + 1 >= this.bytes.length) {
        this.pos = this.bytes.length;
        return -1;
      }
      const v = this.bytes[this.pos + 1];
      this.pos += 2;
      return v;
    }
    // 其他 token（如 null）：消费跳过，保证后续字段对齐
    this.skipValue();
    return -1;
  }

  /** 跳过任意 msgpack 值（含嵌套容器，深度上限 16） */
  private skipValue(depth: number = 0): void {
    if (depth > 16 || this.pos >= this.bytes.length) {
      this.pos = this.bytes.length;
      return;
    }
    const b = this.bytes[this.pos];
    if (b <= 0x7F || (b >= 0xE0 && b <= 0xFF)) {
      this.pos += 1; // fixint
    } else if (b >= 0xA0 && b <= 0xBF) {
      this.pos += 1 + (b & 0x1F); // fixstr
    } else if (b >= 0x90 && b <= 0x9F) {
      this.pos += 1; // fixarray 头
      const n = b & 0x0F;
      for (let i = 0; i < n; i++) {
        this.skipValue(depth + 1);
      }
    } else if (b >= 0x80 && b <= 0x8F) {
      this.pos += 1; // fixmap 头
      const n = b & 0x0F;
      for (let i = 0; i < n * 2; i++) {
        this.skipValue(depth + 1);
      }
    } else {
      switch (b) {
        case 0xC0:
        case 0xC2:
        case 0xC3:
          this.pos += 1;
          break;
        case 0xC4:
        case 0xD9:
          this.pos += this.rawLen(1);
          break;
        case 0xC5:
        case 0xDA:
          this.pos += this.rawLen(2);
          break;
        case 0xC6:
        case 0xDB:
          this.pos += this.rawLen(4);
          break;
        case 0xCA: // f32
          this.pos += 5;
          break;
        case 0xCB: // f64
          this.pos += 9;
          break;
        case 0xCC:
          this.pos += 2;
          break;
        case 0xCD:
          this.pos += 3;
          break;
        case 0xCE:
          this.pos += 5;
          break;
        case 0xCF:
          this.pos += 9;
          break;
        case 0xD0:
          this.pos += 2;
          break;
        case 0xD1:
          this.pos += 3;
          break;
        case 0xD2:
          this.pos += 5;
          break;
        case 0xD3:
          this.pos += 9;
          break;
        case 0xDC: // array16
          this.pos += 3;
          this.skipChildren(this.readUint16At(), depth);
          break;
        case 0xDD: // array32
          this.pos += 5;
          this.skipChildren(this.readUint32At(), depth);
          break;
        case 0xDE: // map16
          this.pos += 3;
          this.skipChildren(this.readUint16At() * 2, depth);
          break;
        case 0xDF: // map32
          this.pos += 5;
          this.skipChildren(this.readUint32At() * 2, depth);
          break;
        default:
          this.pos = this.bytes.length; // 未知类型终止
          break;
      }
    }
  }

  /** 读 lenSize 字节长度并跳过对应数据 */
  private rawLen(lenSize: number): number {
    if (this.pos + 1 + lenSize > this.bytes.length) {
      return this.bytes.length - this.pos;
    }
    let len = 0;
    if (lenSize === 1) {
      len = this.bytes[this.pos + 1];
    } else if (lenSize === 2) {
      len = this.view.getUint16(this.pos + 1);
    } else {
      len = this.view.getUint32(this.pos + 1);
    }
    return 1 + lenSize + len;
  }

  /** 跳过 n 个子值 */
  private skipChildren(n: number, depth: number): void {
    for (let i = 0; i < n; i++) {
      this.skipValue(depth + 1);
    }
  }

  /** 读当前位置 +1 处的 uint16（不移动指针） */
  private readUint16At(): number {
    if (this.pos + 2 > this.bytes.length) {
      this.pos = this.bytes.length;
      return 0;
    }
    return this.view.getUint16(this.pos + 1);
  }

  /** 读当前位置 +1 处的 uint32（不移动指针） */
  private readUint32At(): number {
    if (this.pos + 4 > this.bytes.length) {
      this.pos = this.bytes.length;
      return 0;
    }
    return this.view.getUint32(this.pos + 1);
  }

  /** 解码 UTF-8（纯 ASCII 走快速路径） */
  private decodeUtf8(start: number, len: number): string {
    let allAscii = true;
    for (let i = 0; i < len; i++) {
      if (this.bytes[start + i] > 0x7F) {
        allAscii = false;
        break;
      }
    }
    if (allAscii) {
      let s = '';
      for (let i = 0; i < len; i++) {
        s += String.fromCharCode(this.bytes[start + i]);
      }
      return s;
    }
    return this.decoder.decodeWithStream(this.bytes.subarray(start, start + len));
  }
}

/** 解析 rdb 缓存文件为 CRC → 标准名映射（文件缺失/格式非法返回 null） */
function parseDbFile(path: string): Map<number, string> | null {
  if (!fs.accessSync(path)) {
    return null;
  }
  const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
  let buffer: ArrayBuffer;
  try {
    const size = fs.statSync(path).size;
    if (size < 32) {
      return null;
    }
    buffer = new ArrayBuffer(size);
    const got = fs.readSync(file.fd, buffer, { offset: 0, length: size });
    if (got !== size) {
      return null;
    }
  } finally {
    fs.closeSync(file);
  }
  const magic = new Uint8Array(buffer, 0, 8);
  if (magic[0] !== 0x52 || magic[1] !== 0x41 || magic[2] !== 0x52
    || magic[3] !== 0x43 || magic[4] !== 0x48 || magic[5] !== 0x44
    || magic[6] !== 0x42 || magic[7] !== 0x00) {
    return null; // 非 "RARCHDB\0"
  }
  try {
    const map: Map<number, string> = new Map<number, string>();
    new RdbReader(buffer).parseInto(map);
    return map.size > 0 ? map : null;
  } catch (error) {
    const err = error as BusinessError;
    hilog.error(LOG_DOMAIN, LOG_TAG, 'rdb parse error %{public}d %{public}s: %{public}s',
      err.code, err.message ?? '', path);
    return null;
  }
}

/** 确保某系统的 rdb 映射可用（内存缓存 → 本地缓存 → 联网下载），失败返回 null */
async function ensureDbMap(filesDir: string, systemDir: string): Promise<Map<number, string> | null> {
  const cached = gDbCache.get(systemDir);
  if (cached !== undefined) {
    return cached;
  }
  if (gDbFailed.has(systemDir)) {
    return null;
  }
  const path = dbPathOf(filesDir, systemDir);
  let map = parseDbFile(path);
  if (map === null) {
    // 本地缓存缺失或损坏：删除残留后联网下载一次
    if (fs.accessSync(path)) {
      try {
        fs.unlinkSync(path);
      } catch (error) {
        // 删除失败不阻断下载
      }
    }
    const ok = await downloadDb(filesDir, systemDir);
    if (!ok) {
      gDbFailed.add(systemDir);
      return null;
    }
    map = parseDbFile(path);
    if (map === null) {
      gDbFailed.add(systemDir);
      return null;
    }
  }
  gDbCache.set(systemDir, map);
  hilog.info(LOG_DOMAIN, LOG_TAG, 'rdb loaded: %{public}s, %{public}d crcs',
    systemDir, map.size);
  return map;
}

/**
 * 取某系统 rdb 的全部标准名（去重；库缺失/下载失败返回空数组）。
 * 供 CRC 未命中后按 ROM 内部标题做模糊匹配。
 */
export async function allNamesOfSystem(filesDir: string, systemDir: string): Promise<string[]> {
  const map = await ensureDbMap(filesDir, systemDir);
  if (map === null) {
    return [];
  }
  const seen: Set<string> = new Set<string>();
  const names: string[] = [];
  map.forEach((name: string) => {
    if (!seen.has(name)) {
      seen.add(name);
      names.push(name);
    }
  });
  return names;
}

/**
 * 用 CRC32 反查某系统的标准游戏名。
 * 查无（库缺失/下载失败/无此 CRC）返回空串。
 */
export async function lookupNameByCrc(filesDir: string, systemDir: string, crc: number): Promise<string> {
  if (crc < 0) {
    return '';
  }
  const map = await ensureDbMap(filesDir, systemDir);
  if (map === null) {
    return '';
  }
  const name = map.get(crc);
  return name ?? '';
}
