/*
 * common/Crc32Util.ets —— ROM 文件 CRC32 计算（用于 libretro 数据库反查）
 * 职责：
 *   1. IEEE CRC32 表与分块流式计算（跳过文件头若干字节）；
 *   2. 按扩展名给出 CRC 候选列表（No-Intro 去 CRC 约定优先，全文件 CRC 兜底）：
 *      - nes：优先跳过 iNES/NES2.0 头（含 512 字节 trainer 时一并跳过，No-Intro CRC
 *        覆盖 PRG+CHR）；
 *      - fds/qd：优先全文件（No-Intro FDS/QD 盘头计入 CRC），再试去 16 字节头；
 *      - gb/gbc/dmg/sgb、unf/unif：全文件（卡带 dump 无文件头）；
 *      - smc/sfc/swc/fig、md/gen/smd/bin：文件大小对 1024 取余为 512 时
 *        优先跳过 512 字节拷贝器头，否则全文件；
 *      - cue/iso 等超大镜像不做哈希反查。
 */

import { fileIo as fs } from '@kit.CoreFileKit';

/** 分块读取大小（256KB） */
const CHUNK_SIZE = 262144;

/** CRC32 查找表（IEEE 反射多项式 0xEDB88320） */
const CRC_TABLE: number[] = buildCrcTable();

/** 构建 CRC32 查找表 */
function buildCrcTable(): number[] {
  const table: number[] = [];
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) {
      c = (c & 1) !== 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table.push(c);
  }
  return table;
}

/**
 * 计算文件 [skip, size) 区间的 CRC32。
 * 文件不存在、过小或读取异常返回 -1。
 */
export function crc32OfRange(path: string, skip: number): number {
  let stat: fs.Stat;
  try {
    stat = fs.statSync(path);
  } catch (error) {
    return -1;
  }
  if (!stat.isFile() || stat.size <= skip) {
    return -1;
  }
  const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    let crc = 0xFFFFFFFF;
    if (skip > 0) {
      fs.lseek(file.fd, skip, fs.WhenceType.SEEK_SET);
    }
    const buffer = new ArrayBuffer(CHUNK_SIZE);
    const view = new Uint8Array(buffer);
    let remain = stat.size - skip;
    while (remain > 0) {
      const want = Math.min(CHUNK_SIZE, remain);
      const got = fs.readSync(file.fd, buffer, { offset: 0, length: want });
      if (got <= 0) {
        break;
      }
      for (let i = 0; i < got; i++) {
        crc = CRC_TABLE[(crc ^ view[i]) & 0xFF] ^ (crc >>> 8);
      }
      remain -= got;
    }
    return (crc ^ 0xFFFFFFFF) >>> 0;
  } finally {
    fs.closeSync(file);
  }
}

/**
 * 读取 iNES/NES2.0 头判断 PRG 数据起始偏移：
 * 合法头（"NES\x1A"）16 字节；flags6 bit2 置位时头后还有 512 字节 trainer。
 * 非法头（无 iNES 魔数）返回 0（按无头 ROM 处理）。
 */
function nesDataStartOf(path: string): number {
  let head: Uint8Array;
  try {
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    try {
      const buffer = new ArrayBuffer(16);
      const got = fs.readSync(file.fd, buffer, { offset: 0, length: 16 });
      if (got < 16) {
        return 0;
      }
      head = new Uint8Array(buffer);
    } finally {
      fs.closeSync(file);
    }
  } catch (error) {
    return 0;
  }
  if (head[0] !== 0x4E || head[1] !== 0x45 || head[2] !== 0x53 || head[3] !== 0x1A) {
    return 0; // 非 "NES\x1A"
  }
  return (head[6] & 0x04) !== 0 ? 16 + 512 : 16;
}

/**
 * 按扩展名给出 ROM 文件的 CRC32 候选列表（顺序即优先级）。
 * 候选 1 为 No-Intro 约定 CRC（封面库覆盖最好），候选 2 为全文件 CRC（老数据库条目）。
 * 不适用哈希反查的格式（cue/iso、超大镜像）返回空列表。
 */
export function crcCandidatesOf(path: string, size: number, ext: string): number[] {
  const out: number[] = [];
  if (size <= 0 || size > 16 * 1024 * 1024) {
    return out;
  }
  switch (ext) {
    case 'nes':
      // No-Intro CRC 覆盖 PRG+CHR（跳过 iNES 头及可能存在的 512 字节 trainer）
      out.push(crc32OfRange(path, nesDataStartOf(path)));
      out.push(crc32OfRange(path, 0));
      break;
    case 'qd':
    case 'fds':
      // No-Intro FDS/QD 盘头计入 CRC
      out.push(crc32OfRange(path, 0));
      out.push(crc32OfRange(path, 16));
      break;
    case 'unf':
    case 'unif':
    case 'gb':
    case 'gbc':
    case 'dmg':
    case 'sgb':
      // 无文件头
      out.push(crc32OfRange(path, 0));
      break;
    case 'smc':
    case 'sfc':
    case 'swc':
    case 'fig':
    case 'md':
    case 'gen':
    case 'smd':
    case 'bin':
      // 拷贝器 dump 带 512 字节头时优先去头 CRC
      if (size % 1024 === 512) {
        out.push(crc32OfRange(path, 512));
        out.push(crc32OfRange(path, 0));
      } else {
        out.push(crc32OfRange(path, 0));
      }
      break;
    default:
      // cue/iso 等不做哈希反查
      break;
  }
  return out;
}
