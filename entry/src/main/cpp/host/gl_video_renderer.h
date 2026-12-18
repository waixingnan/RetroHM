/*
 * gl_video_renderer.h —— EGL/GLES2 视频渲染器头文件
 * 职责：把 libretro 输出的软件帧作为 240x160 级别的纹理上传，由 GPU 完成
 *       放大、比例适配与滤镜，替代 CPU 全屏像素填充。
 *
 * 线程模型：SetWindow/DestroyWindow 来自 XComponent 回调线程，只记录窗口指针
 *          并置脏标记；所有 EGL/GL 调用都发生在模拟运行线程（RenderFrame），
 *          因此 context 与当前线程绑定，不需要跨线程 make current。
 *
 * 失败回退：EGL 初始化或着色器编译失败时 RenderFrame 返回 false，
 *          调用方（VideoRenderer）继续走原有 CPU 路径，行为不变。
 */
#ifndef GL_VIDEO_RENDERER_H
#define GL_VIDEO_RENDERER_H

#include <atomic>
#include <string>
#include <cstdint>
#include <mutex>
#include <vector>

#include <EGL/egl.h>
#include <GLES3/gl3.h>

#include "libretro.h"

class GlVideoRenderer {
public:
    GlVideoRenderer() = default;
    ~GlVideoRenderer() = default;

    // 绑定 XComponent 窗口（window 即 OHNativeWindow*）；仅记录，EGL 延迟到渲染线程
    void SetWindow(void* window, uint64_t surfaceWidth, uint64_t surfaceHeight);

    // surface 尺寸变化；新尺寸在下一帧重建 EGL surface 时生效
    void UpdateSurfaceSize(uint64_t surfaceWidth, uint64_t surfaceHeight);

    // 显示参数（缩放倍数 / 比例模式），与 CPU 渲染器语义一致
    void SetDisplayParams(double scale, int ratioMode);
    void SetScreenFilter(int filterId, double intensity);

    // 纹理过滤：linear=true 双线性平滑（柔化像素边缘），false 最近邻（像素风）。
    // 此处只记录目标值，真正的 glTexParameteri 在渲染线程的下一帧应用——
    // 设置页调用时 EGL context 不在当前线程，直接调 GL 会失败。
    void SetTextureFilter(bool linear);

    // 请求把下一帧可见画面保存为 PNG（存档快照）。GL 读取必须在渲染线程执行，
    // 这里只记录目标路径，由下一帧绘制完成后落盘。
    void RequestCapture(const std::string& path);

    // 解除窗口引用；EGL surface 在渲染线程下一帧释放
    void DestroyWindow();

    // 渲染一帧；返回 true 表示本帧已由 GL 路径消费（调用方不要再走 CPU 路径），
    // 返回 false 表示 GL 不可用（未初始化/失败/无窗口），调用方应回退
    bool RenderFrame(const void* data, unsigned width, unsigned height,
        size_t pitch, enum retro_pixel_format fmt);

    // 释放全部 EGL/GL 资源（模块卸载时调用）
    void Shutdown();

    // 是否已经成功接管渲染（诊断用）
    bool IsActive() const { return active_.load(std::memory_order_relaxed); }

private:
    // 一个已编译的着色器程序及其 uniform/attribute 位置缓存。
    // 不同滤镜用独立 program：避免单 program 内多套算法分支带来的寄存器和分支开销。
    struct GlProgram {
        GLuint id = 0;
        GLint attrPos = -1;
        GLint attrTex = -1;
        GLint uniTex = -1;
        GLint uniSrcSize = -1;
        GLint uniTexRect = -1;
        GLint uniSwapRB = -1;
        GLint uniIntensity = -1;
        GLint uniOutSize = -1;
        bool failed = false; // 编译/链接失败，不再重试
    };

    // 串行化「渲染帧」与「窗口销毁」：XComponent 销毁 surface 时，渲染线程
    // 可能仍在 eglSwapBuffers 内访问它，会造成页面节点析构崩溃
    //（实测 SIGSEGV@PageNode::~PageNode）。两边都持此锁即可消除竞态。
    std::mutex glMutex_;

    // 在渲染线程创建 EGL display/surface/context 与 GL 资源
    bool EnsureEgl();
    // 释放 EGL surface/context/display（渲染线程）
    void ReleaseEgl();
    // 创建纹理/顶点缓冲并编译直通 program（滤镜 program 按需懒编译）
    bool EnsureProgram();
    // 按滤镜编号编译对应 program（0 直通 / 1 扫描线 / 2 CRT / 3 点阵）
    bool EnsureProgramFor(int filterId);
    // 释放 GL 对象（program/texture/buffer）
    void ReleaseProgram();

    // 上传核心帧并绘制一帧（含比例适配、居中裁剪与滤镜）
    void UploadAndDraw(const void* data, unsigned width, unsigned height,
        size_t pitch, enum retro_pixel_format fmt);

    // 读取当前帧缓冲的可见区域并保存为 PNG（仅渲染线程，绘制后调用）
    void CaptureVisible(int offX, int offY, int visW, int visH, int dstH);

    // ---- 窗口状态（跨线程，原子传递） ----
    std::atomic<void*> window_ { nullptr };    std::atomic<uint32_t> surfaceW_ { 0 };
    std::atomic<uint32_t> surfaceH_ { 0 };
    std::atomic<bool> dirty_ { false };   // 窗口变更，需要重建 EGL surface
    std::atomic<bool> active_ { false };  // GL 是否已接管
    std::atomic<bool> failed_ { false };  // 初始化失败，永不再试（直到窗口重建）

    // ---- 显示参数（ArkTS 写入，下一帧生效） ----
    std::atomic<double> displayScale_ { 1.0 };
    std::atomic<int> ratioMode_ { 0 };
    std::atomic<int> filterId_ { 0 };
    std::atomic<double> filterIntensity_ { 0.5 };
    std::atomic<int> textureFilter_ { 0 }; // 目标纹理过滤：0 最近邻 / 1 双线性

    // ---- 存档快照（按需一次） ----
    std::mutex captureMutex_;              // 保护 capturePath_
    std::string capturePath_;              // 目标 PNG 路径
    std::atomic<bool> captureRequested_ { false };

    // ---- EGL 状态（仅渲染线程访问） ----
    EGLDisplay display_ = EGL_NO_DISPLAY;
    EGLSurface surface_ = EGL_NO_SURFACE;
    EGLContext context_ = EGL_NO_CONTEXT;
    EGLConfig config_ = nullptr;

    // ---- GL 对象（仅渲染线程访问） ----
    GlProgram programs_[4];   // 0 直通 / 1 扫描线 / 2 CRT / 3 点阵（懒编译）
    GLuint texture_ = 0;
    GLuint vbo_ = 0;

    unsigned texW_ = 0;       // 当前纹理宽（核心帧宽）
    unsigned texH_ = 0;       // 当前纹理高
    int appliedTexFilter_ = -1; // 已下发的纹理过滤（-1 表示尚未应用，下帧强制刷一次）
    std::vector<uint32_t> upload_; // RGBA8888 行翻转暂存（width*height）
};

#endif // GL_VIDEO_RENDERER_H
