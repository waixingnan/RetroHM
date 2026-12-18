/*
 * video_renderer.cpp —— NativeWindow 视频渲染器实现
 * 说明：
 *  - OnSurfaceCreated 回调的 window 参数本身就是 XComponent 创建好的
 *    OHNativeWindow*，直接持有使用；窗口归 XComponent 所有，
 *    OnSurfaceDestroyed 时仅解除引用，不销毁；
 *  - 每帧 Request 一个窗口缓冲，缓冲几何与 surface 像素尺寸一致；
 *    核心输出帧先按行归一化为 RGBA8888，再按显示参数（比例模式 + 缩放）
 *    最近邻缩放到缓冲内居中区域，超出缓冲居中裁剪（源采样窗口同步裁剪），
 *    其余区域补不透明黑边；
 *  - CPU 访问：优先用 BufferHandle.virAddr，否则 mmap(fd)；写完 munmap/Flush。
 */

#include "video_renderer.h"

#include <sys/mman.h>

// NEON 仅存在于 ARM 目标；x86_64（模拟器架构）走标量路径
#if defined(__aarch64__)
#include <arm_neon.h>
#endif

#include <atomic>
#include <chrono>

#include <algorithm>
#include <cstring>

// hilog 域与标签：必须在包含 <hilog/log.h> 之前定义为宏
#define LOG_DOMAIN 0x0001
#define LOG_TAG "RetroHM.Video"
#include <hilog/log.h>
#include <native_buffer/buffer_common.h>

// 把核心输出的一行像素归一化为 RGBA8888（内存序 R,G,B,A）
static void ConvertSourceLine(const void* data, size_t pitch, unsigned y, unsigned width,
    enum retro_pixel_format fmt, uint32_t* out)
{
    const uint8_t* src = static_cast<const uint8_t*>(data);
    switch (fmt) {
        case RETRO_PIXEL_FORMAT_0RGB1555: {
            const uint16_t* in = reinterpret_cast<const uint16_t*>(src + y * pitch);
            for (unsigned x = 0; x < width; ++x) {
                const uint16_t v = in[x];
                const uint32_t r = ((v >> 10) & 0x1F) << 3 | ((v >> 10) & 0x1F) >> 2;
                const uint32_t g = ((v >> 5) & 0x1F) << 3 | ((v >> 5) & 0x1F) >> 2;
                const uint32_t b = (v & 0x1F) << 3 | (v & 0x1F) >> 2;
                out[x] = 0xFF000000u | (b << 16) | (g << 8) | r;
            }
            break;
        }
        case RETRO_PIXEL_FORMAT_RGB565: {
            const uint16_t* in = reinterpret_cast<const uint16_t*>(src + y * pitch);
            for (unsigned x = 0; x < width; ++x) {
                const uint16_t v = in[x];
                const uint32_t r = ((v >> 11) & 0x1F) << 3 | ((v >> 11) & 0x1F) >> 2;
                const uint32_t g = ((v >> 5) & 0x3F) << 2 | ((v >> 5) & 0x3F) >> 4;
                const uint32_t b = (v & 0x1F) << 3 | (v & 0x1F) >> 2;
                out[x] = 0xFF000000u | (b << 16) | (g << 8) | r;
            }
            break;
        }
        case RETRO_PIXEL_FORMAT_XRGB8888: {
            const uint32_t* in = reinterpret_cast<const uint32_t*>(src + y * pitch);
            for (unsigned x = 0; x < width; ++x) {
                const uint32_t v = in[x];
                const uint32_t r = (v >> 16) & 0xFF;
                const uint32_t g = (v >> 8) & 0xFF;
                const uint32_t b = v & 0xFF;
                out[x] = 0xFF000000u | (b << 16) | (g << 8) | r;
            }
            break;
        }
        default:
            // 未知格式：理论上 environment 已拦截，防御性清行
            OH_LOG_WARN(LOG_APP, "unknown pixel format %{public}d", static_cast<int>(fmt));
            std::memset(out, 0, sizeof(uint32_t) * width);
            break;
    }
}

// 通道值 × 定点因子（256 = 1.0，CRT 荫罩可超 1.0）后夹紧到 0-255
static inline uint32_t ScaleChannel(uint32_t channel, uint32_t factor)
{
    const uint32_t v = (channel * factor) >> 8;
    return v > 255u ? 255u : v;
}

// 构建行因子字节查找表：lut[c] = (c * factor) >> 8（夹紧 0-255）。
// 滤镜开启时每目标行最多构建一次（256 次乘法，成本可忽略），
// 使内层缩放循环对每像素仅做 3 次查表，无乘法
static inline void BuildRowLut(uint32_t factor, uint8_t* lut)
{
    for (unsigned c = 0; c < 256; ++c) {
        const uint32_t v = (c * factor) >> 8;
        lut[c] = static_cast<uint8_t>(v > 255u ? 255u : v);
    }
}

VideoRenderer::~VideoRenderer()
{
    // 模块卸载路径：释放 EGL/GL 资源；窗口归 XComponent 所有，不在此销毁
    gl_.Shutdown();
}

void VideoRenderer::SetWindow(void* window, uint64_t surfaceWidth, uint64_t surfaceHeight)
{    DestroyWindow(); // 幂等：重复绑定时先解除旧窗口引用
    if (window == nullptr) {
        return;
    }
    // XComponent 回调的 window 即 OHNativeWindow*，直接持有；
    // 不能再调用 OH_NativeWindow_CreateNativeWindow（其入参是 OHOS::Surface*，
    // 对 OHNativeWindow* 做引用计数写入会类型混淆崩溃）
    window_ = static_cast<OHNativeWindow*>(window);
    // 重置几何记录，确保新窗口按目标尺寸重新设置
    bufWidth_ = 0;
    bufHeight_ = 0;
    if (surfaceWidth > 0 && surfaceHeight > 0) {
        surfaceW_.store(static_cast<uint32_t>(surfaceWidth), std::memory_order_relaxed);
        surfaceH_.store(static_cast<uint32_t>(surfaceHeight), std::memory_order_relaxed);
    }
    OH_LOG_INFO(LOG_APP, "native window ready (%{public}llu x %{public}llu)",
        static_cast<unsigned long long>(surfaceWidth), static_cast<unsigned long long>(surfaceHeight));
    // GPU 路径同步窗口：EGL surface 在渲染线程首次渲染时创建
    gl_.SetWindow(window, surfaceWidth, surfaceHeight);
}

void VideoRenderer::UpdateSurfaceSize(uint64_t surfaceWidth, uint64_t surfaceHeight)
{
    // 仅记录 surface 像素尺寸；RenderFrame 每帧用当前目标尺寸与缓冲几何比对，
    // 尺寸变化时 EnsureGeometry 自动重设，无需在此触碰缓冲几何记录
    if (surfaceWidth == 0 || surfaceHeight == 0) {
        return;
    }
    surfaceW_.store(static_cast<uint32_t>(surfaceWidth), std::memory_order_relaxed);
    surfaceH_.store(static_cast<uint32_t>(surfaceHeight), std::memory_order_relaxed);
    OH_LOG_INFO(LOG_APP, "surface size %{public}llu x %{public}llu",
        static_cast<unsigned long long>(surfaceWidth), static_cast<unsigned long long>(surfaceHeight));
}

void VideoRenderer::SetDisplayParams(double scale, int ratioMode)
{
    // 夹紧非法值：缩放 0.3-3.0，比例模式 0-3
    if (!(scale >= 0.3)) {
        scale = 0.3;
    }
    if (scale > 3.0) {
        scale = 3.0;
    }
    if (ratioMode < 0) {
        ratioMode = 0;
    }
    if (ratioMode > 3) {
        ratioMode = 3;
    }
    displayScale_.store(scale, std::memory_order_relaxed);
    ratioMode_.store(ratioMode, std::memory_order_relaxed);
    // GPU 路径共享同一组夹紧后的参数
    gl_.SetDisplayParams(scale, ratioMode);
    OH_LOG_INFO(LOG_APP, "display params: scale %{public}.2f ratio %{public}d", scale, ratioMode);
}

void VideoRenderer::SetScreenFilter(int filterId, double intensity)
{
    // 夹紧非法值：滤镜 0-3，强度 0.05-1.0
    if (filterId < 0 || filterId > 3) {
        filterId = 0;
    }
    if (!(intensity >= 0.05)) {
        intensity = 0.05;
    }
    if (intensity > 1.0) {
        intensity = 1.0;
    }
    filterId_.store(filterId, std::memory_order_relaxed);
    filterIntensity_.store(intensity, std::memory_order_relaxed);
    // GPU 路径共享同一组夹紧后的参数
    gl_.SetScreenFilter(filterId, intensity);
    OH_LOG_INFO(LOG_APP, "screen filter: id %{public}d intensity %{public}.2f", filterId, intensity);
}

void VideoRenderer::SetTextureFilter(bool linear)
{
    // CPU 路径无线性插值采样，仅转发给 GPU 路径
    gl_.SetTextureFilter(linear);
    OH_LOG_INFO(LOG_APP, "texture filter: %{public}s", linear ? "linear" : "nearest");
}

void VideoRenderer::DestroyWindow()
{
    // 窗口由 XComponent 创建并持有，此处仅解除引用；
    // 调用 OH_NativeWindow_DestroyNativeWindow 会销毁不属于自己的窗口
    gl_.DestroyWindow();
    window_ = nullptr;
    bufWidth_ = 0;
    bufHeight_ = 0;
}

void VideoRenderer::ReleaseGl()
{
    // 由模拟运行线程在退出循环后调用：此时 context 仍绑定在本线程，
    // 可以安全释放 EGL surface/context，避免页面销毁后残留失效引用
    gl_.Shutdown();
}

void VideoRenderer::EnsureGeometry(unsigned width, unsigned height)
{
    if (window_ == nullptr || width == 0 || height == 0) {
        return;
    }
    // 目标尺寸变化时重设窗口缓冲几何与像素格式（RGBA8888）
    if (width != bufWidth_ || height != bufHeight_) {
        OH_NativeWindow_NativeWindowHandleOpt(window_, SET_BUFFER_GEOMETRY,
            static_cast<int32_t>(width), static_cast<int32_t>(height));
        OH_NativeWindow_NativeWindowHandleOpt(window_, SET_FORMAT,
            static_cast<int32_t>(NATIVEBUFFER_PIXEL_FMT_RGBA_8888));
        bufWidth_ = width;
        bufHeight_ = height;
        OH_LOG_INFO(LOG_APP, "geometry set to %{public}ux%{public}u", width, height);
    }
}

void VideoRenderer::RenderFrame(const void* data, unsigned width, unsigned height,
    size_t pitch, enum retro_pixel_format fmt)
{
    // GPU 路径优先接管：EGL 可用时由它完成缩放与滤镜，单帧 CPU 成本从
    // 全屏像素填充降到一次小纹理上传。返回 false 表示不可用（初始化失败或
    // 窗口未就绪），继续走下方 CPU 软件路径兜底。
    if (gl_.RenderFrame(data, width, height, pitch, fmt)) {
        return;
    }
    // 重复帧（data 为 null）或无窗口时跳过，保持上一帧显示
    if (window_ == nullptr || data == nullptr || width == 0 || height == 0) {
        return;
    }

    // 目标缓冲尺寸：优先取 XComponent surface 实际像素尺寸（1:1 映射，
    // 由本渲染器负责缩放与居中）；surface 尺寸未知时回退核心分辨率
    const uint32_t surfaceW = surfaceW_.load(std::memory_order_relaxed);
    const uint32_t surfaceH = surfaceH_.load(std::memory_order_relaxed);
    const unsigned dstW = surfaceW > 0 ? surfaceW : width;
    const unsigned dstH = surfaceH > 0 ? surfaceH : height;

    // ---- 显示参数（ArkTS setDisplay 写入的原子量） ----
    const double scale = displayScale_.load(std::memory_order_relaxed);
    const int ratioMode = ratioMode_.load(std::memory_order_relaxed);

    // ---- 期望内容区域：按比例模式在缓冲内最大适配（fit），再乘缩放 ----
    double fitW;
    double fitH;
    if (ratioMode == 3) {
        // 拉伸：内容铺满整个缓冲（忽略宽高比）
        fitW = static_cast<double>(dstW);
        fitH = static_cast<double>(dstH);
    } else {
        double aspect;
        if (ratioMode == 0) {
            // 等比：保持核心原始画面宽高比
            aspect = static_cast<double>(width) / static_cast<double>(height);
        } else if (ratioMode == 1) {
            aspect = 4.0 / 3.0;
        } else {
            aspect = 16.0 / 9.0;
        }
        const double dstAspect = static_cast<double>(dstW) / static_cast<double>(dstH);
        if (dstAspect > aspect) {
            fitH = static_cast<double>(dstH);
            fitW = fitH * aspect;
        } else {
            fitW = static_cast<double>(dstW);
            fitH = fitW / aspect;
        }
    }
    double wantW = fitW * scale;
    double wantH = fitH * scale;
    if (wantW < 1.0) {
        wantW = 1.0;
    }
    if (wantH < 1.0) {
        wantH = 1.0;
    }

    // ---- 可见区域：期望区域与缓冲取交集（居中，超出部分裁掉） ----
    const double visWd = std::min(wantW, static_cast<double>(dstW));
    const double visHd = std::min(wantH, static_cast<double>(dstH));

    // ---- 源采样窗口：可见区小于期望区时按比例居中裁剪源画面 ----
    double srcVisWd = static_cast<double>(width) * visWd / wantW;
    double srcVisHd = static_cast<double>(height) * visHd / wantH;
    if (srcVisWd < 1.0) {
        srcVisWd = 1.0;
    }
    if (srcVisHd < 1.0) {
        srcVisHd = 1.0;
    }
    if (srcVisWd > width) {
        srcVisWd = width;
    }
    if (srcVisHd > height) {
        srcVisHd = height;
    }
    const unsigned srcStartX = static_cast<unsigned>((static_cast<double>(width) - srcVisWd) / 2.0);
    const unsigned srcStartY = static_cast<unsigned>((static_cast<double>(height) - srcVisHd) / 2.0);

    // ---- 渲染缓冲降采样：内容相对可见源画面放大 >= 2 倍时，缓冲取 surface
    // 的 1/2（宽高同缩，布局等比），由合成器放大到组件尺寸显示。真机窗口
    // 缓冲 CPU 写为非缓存路径（~1.8GB/s），全尺寸逐行拷贝 ~8ms + 填充 ~10ms
    // 是帧率瓶颈；减半后两者降为约 1/4，画面经合成器放大仅轻微变软 ----
    double renderScale = 1.0;
    if (visWd >= 2.0 * srcVisWd && visHd >= 2.0 * srcVisHd) {
        renderScale = 0.5;
    }
    const unsigned bufW = std::max(1u, static_cast<unsigned>(static_cast<double>(dstW) * renderScale));
    const unsigned bufH = std::max(1u, static_cast<unsigned>(static_cast<double>(dstH) * renderScale));
    EnsureGeometry(bufW, bufH);
    // 缓冲空间的内容区与黑边：直接按缓冲尺寸居中，避免两次取整错位
    const unsigned visWb = std::max(1u, std::min(static_cast<unsigned>(visWd * renderScale), bufW));
    const unsigned visHb = std::max(1u, std::min(static_cast<unsigned>(visHd * renderScale), bufH));
    const unsigned offXb = (bufW - visWb) / 2;
    const unsigned offYb = (bufH - visHb) / 2;

    // 诊断：拆分 RequestBuffer 阻塞（等合成器释放缓冲）与 CPU 填充耗时，
    // 每 60 帧输出一次累计均值
    static std::atomic<uint64_t> sReqNs{ 0 };
    static std::atomic<uint64_t> sFillNs{ 0 };
    static std::atomic<uint64_t> sCopyNs{ 0 };
    static std::atomic<uint32_t> sFrames{ 0 };
    const auto reqBegin = std::chrono::steady_clock::now();

    // 申请一块窗口缓冲（fence 传 -1 表示无需等待 GPU 同步）
    OHNativeWindowBuffer* buffer = nullptr;
    int fenceFd = -1;
    if (OH_NativeWindow_NativeWindowRequestBuffer(window_, &buffer, &fenceFd) != 0 || buffer == nullptr) {
        OH_LOG_WARN(LOG_APP, "request buffer failed");
        return;
    }
    const auto fillBegin = std::chrono::steady_clock::now();

    BufferHandle* handle = OH_NativeWindow_GetBufferHandleFromNative(buffer);
    if (handle == nullptr) {
        OH_NativeWindow_NativeWindowAbortBuffer(window_, buffer);
        return;
    }

    // CPU 侧地址映射：优先 virAddr，缺失则 mmap 缓冲 fd
    bool mappedHere = false;
    uint8_t* dstBase = static_cast<uint8_t*>(handle->virAddr);
    if (dstBase == nullptr) {
        dstBase = static_cast<uint8_t*>(mmap(nullptr, static_cast<size_t>(handle->size),
            PROT_READ | PROT_WRITE, MAP_SHARED, handle->fd, 0));
        if (dstBase == MAP_FAILED) {
            OH_LOG_WARN(LOG_APP, "mmap buffer failed");
            OH_NativeWindow_NativeWindowAbortBuffer(window_, buffer);
            return;
        }
        mappedHere = true;
    }

    // 目标行步长（像素）：stride 为字节数，RGBA8888 每像素 4 字节
    const size_t dstStridePx = static_cast<size_t>(handle->stride) / 4;

    // 本地缓存渲染缓冲：窗口缓冲 CPU 映射为非缓存写，逐像素 4 字节直写极慢
    //（全屏 ~30ms/帧）；先整帧写本地缓存（行步长与窗口 stride 对齐），
    // 末尾逐行 memcpy 拷入窗口缓冲（宽存储搬运，带宽数倍提升）
    if (localBuf_.size() < dstStridePx * bufH) {
        localBuf_.assign(dstStridePx * bufH, 0xFF000000u);
    }
    localStridePx_ = dstStridePx;
    uint32_t* const px = localBuf_.data();

    // x 方向最近邻映射表：缓冲可见列 → 源列（每帧按当前显示参数重建，成本可忽略）
    xMap_.resize(visWb);
    for (unsigned i = 0; i < visWb; ++i) {
        double sx = srcStartX + static_cast<double>(i) * srcVisWd / static_cast<double>(visWb);
        if (sx > width - 1) {
            sx = width - 1;
        }
        xMap_[i] = static_cast<int32_t>(sx);
    }
    lineBuf_.resize(width);

    // 直通路径的列 run 表：连续目标列映射同一源列时合并（放大时 run 长度≈缩放倍数），
    // 内容行按 run 单调填充，-O2 下自动向量化为宽存储
    runStart_.clear();
    runLen_.clear();
    runSrc_.clear();
    {
        unsigned runBegin = 0;
        for (unsigned i = 1; i <= visWb; ++i) {
            if (i == visWb || xMap_[i] != xMap_[runBegin]) {
                runStart_.push_back(runBegin);
                runLen_.push_back(i - runBegin);
                runSrc_.push_back(static_cast<uint32_t>(xMap_[runBegin]));
                runBegin = i;
            }
        }
    }

    // ---- 画面滤镜因子表（每帧重建，成本 O(宽+高)；0 关闭走原直通路径） ----
    const int filterId = filterId_.load(std::memory_order_relaxed);
    const double intensity = filterIntensity_.load(std::memory_order_relaxed);
    rowFactor_.assign(visHb, 256);
    bool gridVertical = false;
    uint32_t gridDarkF = 256;
    if (filterId == 1 || filterId == 2) {
        // 扫描线 / CRT 的行因子：每条源行内自上而下按 t² 曲线渐暗。
        // CPU 兜底路径逐像素走字节查找表，只能压暗不能提亮（无 GPU 的 gain 补偿），
        // EGL 不可用时整体亮度会比关闭滤镜略低
        const double k = 220.0 * intensity; // 行底最深暗度（256 系）
        for (unsigned j = 0; j < visHb; ++j) {
            double sydF = srcStartY + static_cast<double>(j) * srcVisHd / static_cast<double>(visHb);
            if (sydF > height - 1) {
                sydF = height - 1;
            }
            const double t = sydF - std::floor(sydF); // 行内位置 0-1
            rowFactor_[j] = static_cast<uint32_t>(256.0 - k * t * t);
        }
    } else if (filterId == 3) {
        // 点阵：源行边界处的目标行压暗为网格横线；竖线仅处理稀疏网格列。
        // 放大倍率过小（目标像素数不足源 1.5 倍，边界线密度接近逐行/逐列）时
        // 跳过对应方向网格线，避免整屏均匀压暗
        const double dark = 0.30 + 0.55 * intensity; // 网格线最深暗度
        gridDarkF = static_cast<uint32_t>(256.0 * (1.0 - dark));
        const bool gridHorizontal = static_cast<double>(visHb) > srcVisHd * 1.5;
        gridVertical = static_cast<double>(visWb) > srcVisWd * 1.5;
        unsigned prevSy = 0xFFFFFFFFu;
        for (unsigned j = 0; j < visHb; ++j) {
            double sydF = srcStartY + static_cast<double>(j) * srcVisHd / static_cast<double>(visHb);
            if (sydF > height - 1) {
                sydF = height - 1;
            }
            const unsigned sy = static_cast<unsigned>(sydF);
            if (gridHorizontal && prevSy != 0xFFFFFFFFu && sy != prevSy) {
                rowFactor_[j] = gridDarkF;
            }
            prevSy = sy;
        }
        // 网格竖线列索引（源列边界后的第一个目标列，约源列数个）+ 竖线暗度查找表
        gridCols_.clear();
        if (gridVertical) {
            int32_t prevSx = -1;
            for (unsigned i = 0; i < visWb; ++i) {
                if (xMap_[i] != prevSx) {
                    if (prevSx >= 0) {
                        gridCols_.push_back(i);
                    }
                    prevSx = xMap_[i];
                }
            }
        }
        gridLut_.resize(256);
        for (unsigned c = 0; c < 256; ++c) {
            const uint32_t v = (c * gridDarkF) >> 8;
            gridLut_[c] = static_cast<uint8_t>(v > 255u ? 255u : v);
        }
    }
    if (filterId == 2) {
        // CRT 的源列因子：按列相位（x%3）提亮本通道、压暗其余通道（RGB 荫罩）。
        // 表宽为源分辨率（width 项），烤入行缓冲时每源行仅 width 次查表
        const double s = 0.10 + 0.20 * intensity; // 荫罩强度
        colFactorR_.resize(width);
        colFactorG_.resize(width);
        colFactorB_.resize(width);
        for (unsigned x = 0; x < width; ++x) {
            const unsigned phase = x % 3u; // 0:R 1:G 2:B
            colFactorR_[x] = static_cast<uint32_t>(256.0 * ((phase == 0) ? (1.0 + 2.0 * s) : (1.0 - s)));
            colFactorG_[x] = static_cast<uint32_t>(256.0 * ((phase == 1) ? (1.0 + 2.0 * s) : (1.0 - s)));
            colFactorB_[x] = static_cast<uint32_t>(256.0 * ((phase == 2) ? (1.0 + 2.0 * s) : (1.0 - s)));
        }
    }

    // 上黑边
    for (unsigned j = 0; j < offYb; ++j) {
        uint32_t* row = px + static_cast<size_t>(j) * dstStridePx;
        std::fill(row, row + bufW, 0xFF000000u);
    }

    // 内容区：每个源行只转换一次，按 yMap 拉伸写入多行
    int lastSy = -1;
    for (unsigned j = 0; j < visHb; ++j) {
        double syd = srcStartY + static_cast<double>(j) * srcVisHd / static_cast<double>(visHb);
        if (syd > height - 1) {
            syd = height - 1;
        }
        const unsigned sy = static_cast<unsigned>(syd);
        if (static_cast<int>(sy) != lastSy) {
            ConvertSourceLine(data, pitch, sy, width, fmt, lineBuf_.data());
            if (filterId == 2) {
                // CRT 荫罩列因子在源分辨率烤入行缓冲（每源行一次，width 量级），
                // 替代目标分辨率逐像素乘法；荫罩提亮在此处即夹紧（高光削顶，视觉可接受）
                uint32_t* lb = lineBuf_.data();
                for (unsigned x = 0; x < width; ++x) {
                    const uint32_t c = lb[x];
                    lb[x] = 0xFF000000u
                        | (ScaleChannel((c >> 16) & 0xFFu, colFactorB_[x]) << 16)
                        | (ScaleChannel((c >> 8) & 0xFFu, colFactorG_[x]) << 8)
                        | ScaleChannel(c & 0xFFu, colFactorR_[x]);
                }
            }
            lastSy = static_cast<int>(sy);
        }
        uint32_t* row = px + static_cast<size_t>(offYb + j) * dstStridePx;
        // 左黑边
        std::fill(row, row + offXb, 0xFF000000u);
        // 缩放行（滤镜关闭：按列 run 单调填充，避免逐像素查表；
        // 滤镜开启：行因子经 256 项字节查找表调制，内层无乘法）
        const uint32_t* srcLine = lineBuf_.data();
        if (filterId == 0) {
            const size_t runCount = runStart_.size();
            for (size_t k = 0; k < runCount; ++k) {
                const uint32_t v = srcLine[runSrc_[k]];
                uint32_t* dst = row + offXb + runStart_[k];
                uint32_t n = runLen_[k];
#if defined(__aarch64__)
                // NEON 宽存储：16 字节/条指令，写吞吐约为逐像素 4 倍
                const uint32x4_t v4 = vdupq_n_u32(v);
                while (n >= 16) {
                    vst1q_u32(dst, v4);
                    vst1q_u32(dst + 4, v4);
                    vst1q_u32(dst + 8, v4);
                    vst1q_u32(dst + 12, v4);
                    dst += 16;
                    n -= 16;
                }
                while (n >= 4) {
                    vst1q_u32(dst, v4);
                    dst += 4;
                    n -= 4;
                }
#endif
                while (n-- != 0) {
                    *dst++ = v;
                }
            }
        } else {
            const uint32_t rowF = rowFactor_[j];
            if (rowF != rowLutFactor_ || rowLut_.empty()) {
                rowLut_.resize(256);
                BuildRowLut(rowF, rowLut_.data());
                rowLutFactor_ = rowF;
            }
            const uint8_t* lut = rowLut_.data();
            for (unsigned i = 0; i < visWb; ++i) {
                const uint32_t c = srcLine[xMap_[i]];
                row[offXb + i] = 0xFF000000u
                    | (static_cast<uint32_t>(lut[(c >> 16) & 0xFFu]) << 16)
                    | (static_cast<uint32_t>(lut[(c >> 8) & 0xFFu]) << 8)
                    | lut[c & 0xFFu];
            }
            if (filterId == 3 && gridVertical) {
                const uint8_t* gl = gridLut_.data();
                const uint32_t gridCount = static_cast<uint32_t>(gridCols_.size());
                for (uint32_t gi = 0; gi < gridCount; ++gi) {
                    const uint32_t c = row[offXb + gridCols_[gi]];
                    row[offXb + gridCols_[gi]] = 0xFF000000u
                        | (static_cast<uint32_t>(gl[(c >> 16) & 0xFFu]) << 16)
                        | (static_cast<uint32_t>(gl[(c >> 8) & 0xFFu]) << 8)
                        | gl[c & 0xFFu];
                }
            }
        }
        // 右黑边
        std::fill(row + offXb + visWb, row + bufW, 0xFF000000u);
    }

    // 下黑边
    for (unsigned j = offYb + visHb; j < bufH; ++j) {
        uint32_t* row = px + static_cast<size_t>(j) * dstStridePx;
        std::fill(row, row + bufW, 0xFF000000u);
    }

    // 本地缓存帧渲染完成，逐行拷入窗口缓冲（非缓存目的地址，memcpy 宽存储）
    const auto fillEnd = std::chrono::steady_clock::now();
    for (unsigned j = 0; j < bufH; ++j) {
        std::memcpy(dstBase + static_cast<size_t>(j) * handle->stride,
            &localBuf_[static_cast<size_t>(j) * localStridePx_],
            static_cast<size_t>(bufW) * sizeof(uint32_t));
    }
    const auto copyEnd = std::chrono::steady_clock::now();

    // 若为本次 mmap 的地址，写入完成后解除映射再提交
    if (mappedHere) {
        munmap(dstBase, static_cast<size_t>(handle->size));
    }

    // 诊断耗时归档（req = 申请缓冲；fill = 本地渲染；copy = 拷入窗口缓冲）
    sReqNs.fetch_add(static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(
        fillBegin - reqBegin).count()), std::memory_order_relaxed);
    sFillNs.fetch_add(static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(
        fillEnd - fillBegin).count()), std::memory_order_relaxed);
    sCopyNs.fetch_add(static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(
        copyEnd - fillEnd).count()), std::memory_order_relaxed);
    const uint32_t rendered = sFrames.fetch_add(1, std::memory_order_relaxed) + 1;
    if (rendered % 60 == 0) {
        OH_LOG_INFO(LOG_APP,
            "render detail: req %{public}.2f ms, fill %{public}.2f ms, copy %{public}.2f ms, buf %{public}ux%{public}u (%{public}u frames)",
            static_cast<double>(sReqNs.load()) / 1e6 / rendered,
            static_cast<double>(sFillNs.load()) / 1e6 / rendered,
            static_cast<double>(sCopyNs.load()) / 1e6 / rendered, bufW, bufH, rendered);
    }

    // 整帧脏区域提交给合成器：
    // Region 的 rects 传 null / rectNumber 传 0 表示默认整块缓冲都是脏区
    Region region;
    region.rects = nullptr;
    region.rectNumber = 0;
    if (OH_NativeWindow_NativeWindowFlushBuffer(window_, buffer, fenceFd, region) != 0) {
        OH_LOG_WARN(LOG_APP, "flush buffer failed");
    }
}
