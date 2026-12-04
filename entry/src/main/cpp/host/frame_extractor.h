/*
 * frame_extractor.h —— ROM 帧画面提取器
 * 职责：离线加载模拟核心跑指定帧数，捕获末帧画面并编码为 PNG 写盘，
 *       作为网络封面下载失败时的本地回退封面（游戏实际画面）。
 * 与 EmuHost 单例完全独立（自建 dlopen/回调），但通过核心库借用互斥
 * 与 EmuHost::LoadCore 协调，避免同库被二次 retro_init。
 */
#ifndef FRAME_EXTRACTOR_H
#define FRAME_EXTRACTOR_H

#include <string>

/**
 * 提取 ROM 内画面帧为 PNG 封面。
 * filesDir   应用沙箱 files 目录（核心 SYSTEM/SAVE 目录）
 * coreId     核心标识（gambatte/fceumm/snes9x/gplusgx）
 * romPath    ROM 绝对路径
 * frames     运行帧数（如 300 ≈ 5 秒游戏画面，多落在标题画面）
 * outPngPath 输出 PNG 路径（由 ArkTS 指定为封面缓存路径）
 * err        失败原因（成功时不修改）
 */
bool ExtractRomFrame(const std::string& filesDir, const std::string& coreId,
                     const std::string& romPath, int frames,
                     const std::string& outPngPath, std::string& err);

#endif // FRAME_EXTRACTOR_H
