#ifndef FRAME_EXTRACTOR_H
#define FRAME_EXTRACTOR_H

#include <cstdint>
#include <string>
#include <vector>

/**
 * 把 RGBA8888 像素数据编码为 PNG 写入磁盘（供存档快照等复用）。
 * rgba 需按行优先、每像素 4 字节（R,G,B,A），大小为 width*height*4。
 */
bool WritePngFileToDisk(const std::string& path, const std::vector<uint8_t>& rgba,
                        unsigned width, unsigned height);

/**
 * 提取 ROM 内画面帧为 PNG 封面。
 * filesDir   应用沙箱 files 目录（核心 SYSTEM/SAVE 目录）
 * coreId     核心标识（gambatte/fceumm/mgba）
 * romPath    ROM 绝对路径
 * frames     运行帧数（如 300 ≈ 5 秒游戏画面，多落在标题画面）
 * outPngPath 输出 PNG 路径（由 ArkTS 指定为封面缓存路径）
 * err        失败原因（成功时不修改）
 */
bool ExtractRomFrame(const std::string& filesDir, const std::string& coreId,
                     const std::string& romPath, int frames,
                     const std::string& outPngPath, std::string& err);

#endif // FRAME_EXTRACTOR_H
