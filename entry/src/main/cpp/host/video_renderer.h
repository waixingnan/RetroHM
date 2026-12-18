/*
 * video_renderer.h —— NativeWindow 视频渲染器头文件
 * 职责：持有 XComponent surface 对应的 OHNativeWindow，把 libretro 输出的
 *       软件帧（0RGB1555/RGB565/XRGB8888）转换为 RGBA8888 后写入窗口缓冲。
 *       缓冲几何与 surface 实际像素尺寸一致（1:1 无合成器缩放），
 *       核心帧在缓冲内按显示参数（比例模式 + 缩放）最近邻缩放并居中，
 *       超出缓冲的部分居中裁剪（同步裁剪源采样窗口），四周补不透明黑边。
 */
#ifndef VIDEO_RENDERER_H
#define VIDEO_RENDERER_H

#include <atomic>
#include <cstdint>
#include <vector>

#include <native_window/external_window.h>
#include "gl_video_renderer.h"
#include "libretro.h"

/**
 * VideoRenderer —— 软件帧 → NativeWindow 渲染器。
 * 线程模型：RenderFrame/EnsureGeometry 由模拟运行线程（video_refresh 回调）调用，
 *          SetWindow/UpdateSurfaceSize/DestroyWindow 由 XComponent 回调线程调用，
 *          surface 尺寸用原子量传递，窗口指针沿用 XComponent 生命周期保证。
 */
class VideoRenderer {
public:
    VideoRenderer() = default;
    // 析构时释放 EGL/GL 资源（模块卸载路径；正常运行由 DestroyWindow 触发）
    ~VideoRenderer();

    // 绑定 XComponent 窗口（OnSurfaceCreated 时调用，window 即 OHNativeWindow*）；
    // surfaceWidth/Height 为 XComponent 像素尺寸（0 表示未知）
    void SetWindow(void* window, uint64_t surfaceWidth, uint64_t surfaceHeight);

    // surface 尺寸变化通知（OnSurfaceChanged 时调用）
    void UpdateSurfaceSize(uint64_t surfaceWidth, uint64_t surfaceHeight);

    // 设置画面显示参数（ArkTS setDisplay 转发）：
    // scale 画面缩放倍数（越界夹紧 0.3-3.0）；ratioMode 比例模式
    // （0 等比核心原始比例、1 4:3、2 16:9、3 拉伸铺满），下一帧实时生效
    void SetDisplayParams(double scale, int ratioMode);

    // 设置画面滤镜（ArkTS setScreenFilter 转发），下一帧实时生效。
    // filterId：0 关闭（直通）、1 扫描线、2 CRT（扫描线+RGB 荫罩）、3 点阵网格；
    // intensity 滤镜强度（越界夹紧 0.05-1.0）
    void SetScreenFilter(int filterId, double intensity);

    // 设置纹理过滤（ArkTS setTextureFilter 转发）：true 双线性平滑 / false 最近邻。
    // 仅影响 GPU 路径（CPU 路径为自写最近邻采样，无线性插值能力）。
    void SetTextureFilter(bool linear);

    // 解除窗口引用（OnSurfaceDestroyed 时调用；窗口归 XComponent 所有，不销毁）
    void DestroyWindow();

    // 释放 GPU 渲染资源（必须在模拟运行线程内调用，EGL context 与线程绑定）
    void ReleaseGl();

    // 渲染一帧：data 可能为 null（重复帧，跳过）；pitch 为行字节数
    void RenderFrame(const void* data, unsigned width, unsigned height,
        size_t pitch, enum retro_pixel_format fmt);

private:
    // 按目标尺寸调整窗口缓冲几何（尺寸变化时调用）
    void EnsureGeometry(unsigned width, unsigned height);

    OHNativeWindow* window_ = nullptr;            // NativeWindow 实例（可为 null）
    std::atomic<uint32_t> surfaceW_ { 0 };        // surface 像素宽（0 未知）
    std::atomic<uint32_t> surfaceH_ { 0 };        // surface 像素高（0 未知）
    std::atomic<double> displayScale_ { 1.0 };    // 画面缩放倍数（ArkTS setDisplay）
    std::atomic<int> ratioMode_ { 0 };            // 比例模式（0 等比 1 4:3 2 16:9 3 拉伸）
    std::atomic<int> filterId_ { 0 };             // 画面滤镜（0 关 1 扫描线 2 CRT 3 点阵）
    std::atomic<double> filterIntensity_ { 0.5 }; // 滤镜强度（0.05-1.0）
    unsigned bufWidth_ = 0;                       // 当前窗口缓冲宽
    unsigned bufHeight_ = 0;                      // 当前窗口缓冲高

    // 最近邻缩放映射缓存（仅 RenderFrame 所在线程访问）
    std::vector<int32_t> xMap_;    // 目标列 → 源列（每帧按当前显示参数重建）
    std::vector<uint32_t> lineBuf_; // 源行归一化 RGBA8888 行缓冲
    // 直通路径的列 run 表：连续目标列映射同一源列时合并为一段（每帧重建），
    // 内容行按 run 单调填充，避免逐像素查表（-O2 下自动向量化为宽存储）
    std::vector<uint32_t> runStart_; // 每个 run 的起始目标列
    std::vector<uint32_t> runLen_;   // 每个 run 的目标列数
    std::vector<uint32_t> runSrc_;   // 每个 run 的源列

    // 本地缓存渲染缓冲：gralloc 窗口缓冲的 CPU 映射为非缓存写，逐像素
    // 直写 4 字节粒度极慢（全屏 ~30ms/帧）；先整帧渲染进本地缓存缓冲，
    // 再按行 memcpy（NEON 宽存储）到窗口缓冲，写入带宽提升数倍。
    // 行步长与窗口缓冲 stride 对齐，逐行拷贝零换算
    std::vector<uint32_t> localBuf_; // 本地帧缓冲（像素计，stride 对齐）
    size_t localStridePx_ = 0;       // 本地缓冲行步长（像素）

    // 滤镜因子表（定点 256 = 1.0；仅 RenderFrame 所在线程访问，每帧重建）。
    // 性能设计：列方向因子在源分辨率烤入行缓冲（每源行一次，width 量级），
    // 行方向因子经 256 项字节查找表作用（每行重建一次），
    // 目标像素内层循环零乘法、无大表流式访问
    std::vector<uint32_t> rowFactor_;   // 目标行因子（visH 项）：扫描线渐暗 / 点阵网格横线
    std::vector<uint32_t> colFactorR_;  // 源列 R 通道因子（width 项）：CRT RGB 荫罩
    std::vector<uint32_t> colFactorG_;  // 源列 G 通道因子
    std::vector<uint32_t> colFactorB_;  // 源列 B 通道因子
    std::vector<uint32_t> gridCols_;    // 点阵网格竖线所在目标列（每帧重建，约源列数个）
    std::vector<uint8_t> rowLut_;       // 行因子字节查找表：lut[c] = c*rowF>>8
    std::vector<uint8_t> gridLut_;      // 点阵竖线暗度字节查找表
    uint32_t rowLutFactor_ = 0xFFFFFFFFu; // rowLut_ 已构建的行因子（哨兵表示未构建）

    // GPU 渲染路径：优先接管缩放与滤镜；EGL 不可用时自动回退到本类的 CPU 路径
    GlVideoRenderer gl_;
};

#endif // VIDEO_RENDERER_H
