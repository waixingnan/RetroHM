/*
 * gl_video_renderer.cpp —— EGL/GLES2 视频渲染器实现
 * 说明：
 *  - 核心帧（0RGB1555 / RGB565 / XRGB8888）逐行归一化为 RGBA8888 后作为
 *    纹理上传（宽度通常 <= 320，单帧约 150KB），放大与滤镜全部交给 GPU；
 *  - 比例模式、缩放倍数、居中裁剪的几何计算与 CPU 渲染器保持同一套公式，
 *    因此切换实现时画面位置与裁剪行为不变；
 *  - 所有 EGL/GL 调用都在模拟运行线程执行（RenderFrame 所在线程），
 *    context 与线程绑定，不需要跨线程 make current。
 */

#include "gl_video_renderer.h"

#include <algorithm>
#include <cstring>

// hilog 域与标签：必须在包含 <hilog/log.h> 之前定义为宏
#define LOG_DOMAIN 0x0001
#define LOG_TAG "RetroHM.GL"
#include <hilog/log.h>

namespace {

// 顶点着色器：aPos 为 NDC 坐标，aTex 为纹理坐标
const char* kVertexShader = R"(
attribute vec2 aPos;
attribute vec2 aTex;
varying vec2 vTex;
void main() {
    vTex = aTex;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
)";

// 片元着色器：比例适配由视口完成，这里只负责采样与滤镜。
// 滤镜按目标像素（gl_FragCoord）计算扫描线/荫罩，与 CPU 版的按目标行暗化一致。
// 三个滤镜都用原始乘性暗化，再按各自的平均衰减量反向提亮（gain），
// 使开关滤镜时整体亮度基本一致；亮部会被帧缓冲削顶，这是 8bit 输出下保持
// 平均亮度的代价（与 RetroArch 同类做法）。
const char* kFragmentShader = R"(
precision mediump float;
varying vec2 vTex;
uniform sampler2D uTex;
uniform int uFilter;
uniform float uIntensity;
uniform vec2 uSrcSize;
uniform vec4 uTexRect;
uniform int uSwapRB;
void main() {
    // XRGB8888 直传时纹理内存序为 B,G,R,X，采样得到 BGR，此处交换回 RGB（省去每帧逐像素转换）
    vec3 sampled = texture2D(uTex, vTex).rgb;
    vec3 rgb = (uSwapRB == 1) ? sampled.bgr : sampled;
    if (uFilter == 0) {
        gl_FragColor = vec4(rgb, 1.0);
        return;
    }
    float gain = 1.0;
    if (uFilter == 1) {
        // 扫描线：隔行暗化，隔行覆盖率 0.5，按此反向提亮
        gain = 1.0 / (1.0 - 0.5 * uIntensity);
        float row = floor(gl_FragCoord.y);
        if (mod(row, 2.0) < 1.0) {
            rgb *= (1.0 - uIntensity);
        }
    } else if (uFilter == 2) {
        // CRT：隔行暗化 + RGB 荫罩。平均行因子 1-0.4i，荫罩平均 (1+2(1-0.5i))/3 = 1-i/3
        float dim = 1.0 - uIntensity * 0.5;
        gain = 1.0 / ((1.0 - 0.4 * uIntensity) * (1.0 - uIntensity / 3.0));
        float row = floor(gl_FragCoord.y);
        if (mod(row, 2.0) < 1.0) {
            rgb *= (1.0 - uIntensity * 0.8);
        }
        float col = mod(floor(gl_FragCoord.x), 3.0);
        if (col < 1.0) {
            rgb *= vec3(1.0, dim, dim);
        } else if (col < 2.0) {
            rgb *= vec3(dim, 1.0, dim);
        } else {
            rgb *= vec3(dim, dim, 1.0);
        }
    } else {
        // 点阵：源像素边界处压暗成网格线（线宽约 0.16 源像素）。
        // 覆盖率按 0.26 估计（含 smoothstep 过渡带）：高光削顶会吃掉一部分增益
        gain = 1.0 / (1.0 - 0.26 * uIntensity);
        vec2 span = uTexRect.zw - uTexRect.xy;
        vec2 sp = (vTex - uTexRect.xy) / span * uSrcSize;
        vec2 f = fract(sp);
        float edge = min(min(f.x, 1.0 - f.x), min(f.y, 1.0 - f.y));
        float line = smoothstep(0.0, 0.08, edge);
        rgb *= mix(1.0 - uIntensity, 1.0, line);
    }
    gl_FragColor = vec4(rgb * gain, 1.0);
}
)";

// 把核心输出的一行像素归一化为 RGBA8888（内存序 R,G,B,A，可直接作为
// GL_RGBA/GL_UNSIGNED_BYTE 纹理数据）。逻辑与 CPU 渲染器保持一致。
void ConvertLine(const void* data, size_t pitch, unsigned y, unsigned width,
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
            std::memset(out, 0, sizeof(uint32_t) * width);
            break;
    }
}

// 编译单个着色器；失败返回 0 并打日志
GLuint CompileShader(GLenum type, const char* source)
{
    const GLuint shader = glCreateShader(type);
    if (shader == 0) {
        return 0;
    }
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    GLint ok = GL_FALSE;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (ok != GL_TRUE) {
        char log[512] = { 0 };
        glGetShaderInfoLog(shader, sizeof(log) - 1, nullptr, log);
        OH_LOG_ERROR(LOG_APP, "shader compile failed: %{public}s", log);
        glDeleteShader(shader);
        return 0;
    }
    return shader;
}

} // namespace

void GlVideoRenderer::SetWindow(void* window, uint64_t surfaceWidth, uint64_t surfaceHeight)
{
    // 只记录窗口与尺寸，EGL surface 的创建/重建留给渲染线程
    window_.store(window, std::memory_order_release);
    if (surfaceWidth > 0 && surfaceHeight > 0) {
        surfaceW_.store(static_cast<uint32_t>(surfaceWidth), std::memory_order_relaxed);
        surfaceH_.store(static_cast<uint32_t>(surfaceHeight), std::memory_order_relaxed);
    }
    dirty_.store(true, std::memory_order_release);
    failed_.store(false, std::memory_order_release);
    OH_LOG_INFO(LOG_APP, "gl window set (%{public}llu x %{public}llu)",
        static_cast<unsigned long long>(surfaceWidth),
        static_cast<unsigned long long>(surfaceHeight));
}

void GlVideoRenderer::UpdateSurfaceSize(uint64_t surfaceWidth, uint64_t surfaceHeight)
{
    if (surfaceWidth == 0 || surfaceHeight == 0) {
        return;
    }
    const uint32_t w = static_cast<uint32_t>(surfaceWidth);
    const uint32_t h = static_cast<uint32_t>(surfaceHeight);
    // 尺寸真正变化时才重建，避免旋转/分屏回调重复触发
    if (w != surfaceW_.load(std::memory_order_relaxed)
        || h != surfaceH_.load(std::memory_order_relaxed)) {
        surfaceW_.store(w, std::memory_order_relaxed);
        surfaceH_.store(h, std::memory_order_relaxed);
        dirty_.store(true, std::memory_order_release);
    }
}

void GlVideoRenderer::SetDisplayParams(double scale, int ratioMode)
{
    displayScale_.store(scale, std::memory_order_relaxed);
    ratioMode_.store(ratioMode, std::memory_order_relaxed);
}

void GlVideoRenderer::SetScreenFilter(int filterId, double intensity)
{
    filterId_.store(filterId, std::memory_order_relaxed);
    filterIntensity_.store(intensity, std::memory_order_relaxed);
}

void GlVideoRenderer::SetTextureFilter(bool linear)
{
    // 仅记录目标值：GL 调用必须在渲染线程（context 所属线程）的下一帧执行
    textureFilter_.store(linear ? 1 : 0, std::memory_order_relaxed);
}

void GlVideoRenderer::DestroyWindow()
{
    // 持锁等待在途渲染结束：确保返回后渲染线程不再触碰 EGL surface，
    // 页面随后销毁 XComponent surface 才是安全的
    std::lock_guard<std::mutex> lock(glMutex_);
    // 窗口归 XComponent 所有，这里只解除引用并让渲染线程释放 EGL surface
    window_.store(nullptr, std::memory_order_release);
    dirty_.store(true, std::memory_order_release);
}

void GlVideoRenderer::Shutdown()
{
    // 与渲染帧互斥：避免释放 context 时还有在途 GL 调用
    std::lock_guard<std::mutex> lock(glMutex_);
    ReleaseEgl();
    active_.store(false, std::memory_order_relaxed);
}

bool GlVideoRenderer::EnsureEgl()
{
    void* win = window_.load(std::memory_order_acquire);
    if (win == nullptr) {
        return false;
    }

    display_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (display_ == EGL_NO_DISPLAY) {
        OH_LOG_ERROR(LOG_APP, "eglGetDisplay failed");
        return false;
    }
    if (eglInitialize(display_, nullptr, nullptr) != EGL_TRUE) {
        OH_LOG_ERROR(LOG_APP, "eglInitialize failed: 0x%{public}x", eglGetError());
        display_ = EGL_NO_DISPLAY;
        return false;
    }

    const EGLint configAttribs[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLint numConfigs = 0;
    if (eglChooseConfig(display_, configAttribs, &config_, 1, &numConfigs) != EGL_TRUE
        || numConfigs < 1) {
        OH_LOG_ERROR(LOG_APP, "eglChooseConfig failed: 0x%{public}x", eglGetError());
        ReleaseEgl();
        return false;
    }

    // XComponent 的 OHNativeWindow* 可直接作为 EGL 原生窗口
    surface_ = eglCreateWindowSurface(display_, config_,
        reinterpret_cast<EGLNativeWindowType>(win), nullptr);
    if (surface_ == EGL_NO_SURFACE) {
        OH_LOG_ERROR(LOG_APP, "eglCreateWindowSurface failed: 0x%{public}x", eglGetError());
        ReleaseEgl();
        return false;
    }

    const EGLint contextAttribs[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
    context_ = eglCreateContext(display_, config_, EGL_NO_CONTEXT, contextAttribs);
    if (context_ == EGL_NO_CONTEXT) {
        OH_LOG_ERROR(LOG_APP, "eglCreateContext failed: 0x%{public}x", eglGetError());
        ReleaseEgl();
        return false;
    }
    if (eglMakeCurrent(display_, surface_, surface_, context_) != EGL_TRUE) {
        OH_LOG_ERROR(LOG_APP, "eglMakeCurrent failed: 0x%{public}x", eglGetError());
        ReleaseEgl();
        return false;
    }
    // 不等待垂直同步：帧节奏已由 RunLoop 的时间驱动精确控制，vsync 只会
    // 让 eglSwapBuffers 阻塞最多一帧，从而延长窗口销毁时等待渲染锁的时间
    eglSwapInterval(display_, 0);

    if (!EnsureProgram()) {
        ReleaseEgl();
        return false;
    }
    active_.store(true, std::memory_order_relaxed);
    const GLubyte* renderer = glGetString(GL_RENDERER);
    OH_LOG_INFO(LOG_APP, "gl renderer ready (%{public}s)",
        renderer != nullptr ? reinterpret_cast<const char*>(renderer) : "unknown");
    return true;
}

void GlVideoRenderer::ReleaseEgl()
{
    if (display_ != EGL_NO_DISPLAY) {
        ReleaseProgram();
        eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (surface_ != EGL_NO_SURFACE) {
            eglDestroySurface(display_, surface_);
        }
        if (context_ != EGL_NO_CONTEXT) {
            eglDestroyContext(display_, context_);
        }
        eglTerminate(display_);
    }
    display_ = EGL_NO_DISPLAY;
    surface_ = EGL_NO_SURFACE;
    context_ = EGL_NO_CONTEXT;
    config_ = nullptr;
    active_.store(false, std::memory_order_relaxed);
}

void GlVideoRenderer::ReleaseProgram()
{
    if (display_ == EGL_NO_DISPLAY) {
        return;
    }
    if (texture_ != 0) {
        glDeleteTextures(1, &texture_);
        texture_ = 0;
    }
    if (vbo_ != 0) {
        glDeleteBuffers(1, &vbo_);
        vbo_ = 0;
    }
    if (program_ != 0) {
        glDeleteProgram(program_);
        program_ = 0;
    }
    attrPos_ = -1;
    attrTex_ = -1;
    uniTex_ = -1;
    uniSrcSize_ = -1;
    uniFilter_ = -1;
    uniIntensity_ = -1;
    uniTexRect_ = -1;
    texW_ = 0;
    texH_ = 0;
}

bool GlVideoRenderer::EnsureProgram()
{
    const GLuint vs = CompileShader(GL_VERTEX_SHADER, kVertexShader);
    const GLuint fs = CompileShader(GL_FRAGMENT_SHADER, kFragmentShader);
    if (vs == 0 || fs == 0) {
        if (vs != 0) {
            glDeleteShader(vs);
        }
        if (fs != 0) {
            glDeleteShader(fs);
        }
        return false;
    }
    program_ = glCreateProgram();
    if (program_ == 0) {
        glDeleteShader(vs);
        glDeleteShader(fs);
        return false;
    }
    glAttachShader(program_, vs);
    glAttachShader(program_, fs);
    glLinkProgram(program_);
    // 着色器对象链接后即可删除，程序对象已持有其内容
    glDeleteShader(vs);
    glDeleteShader(fs);

    GLint ok = GL_FALSE;
    glGetProgramiv(program_, GL_LINK_STATUS, &ok);
    if (ok != GL_TRUE) {
        char log[512] = { 0 };
        glGetProgramInfoLog(program_, sizeof(log) - 1, nullptr, log);
        OH_LOG_ERROR(LOG_APP, "program link failed: %{public}s", log);
        glDeleteProgram(program_);
        program_ = 0;
        return false;
    }

    attrPos_ = glGetAttribLocation(program_, "aPos");
    attrTex_ = glGetAttribLocation(program_, "aTex");
    uniTex_ = glGetUniformLocation(program_, "uTex");
    uniSrcSize_ = glGetUniformLocation(program_, "uSrcSize");
    uniFilter_ = glGetUniformLocation(program_, "uFilter");
    uniIntensity_ = glGetUniformLocation(program_, "uIntensity");
    uniTexRect_ = glGetUniformLocation(program_, "uTexRect");
    uniSwapRB_ = glGetUniformLocation(program_, "uSwapRB");

    glGenTextures(1, &texture_);
    glBindTexture(GL_TEXTURE_2D, texture_);
    // 像素风默认最近邻 + 边缘夹紧（NPOT 纹理在 GLES2 下只能用这两种参数）；
    // appliedTexFilter_ 置 -1，首帧按 textureFilter_ 目标值刷新一次
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    appliedTexFilter_ = -1;

    glGenBuffers(1, &vbo_);
    glDisable(GL_DEPTH_TEST);
    glDisable(GL_BLEND);
    return true;
}

void GlVideoRenderer::UploadAndDraw(const void* data, unsigned width, unsigned height,
    size_t pitch, enum retro_pixel_format fmt)
{
    // ---- 上传纹理：核心帧第 0 行即图像顶部，与 GL 的 v=0 一致，无需翻转 ----
    // XRGB8888 且行跨度紧凑（pitch == width*4，PPSSPP/多数核心如此）时零拷贝直传：
    // 像素内存序即 B,G,R,X，按 GL_RGBA 上传后由着色器 uSwapRB 交换，省去每帧 O(宽×高) 的逐像素转换。
    const bool directXrgb = fmt == RETRO_PIXEL_FORMAT_XRGB8888
        && pitch == static_cast<size_t>(width) * 4u;
    const void* pixels = data;
    if (!directXrgb) {
        upload_.resize(static_cast<size_t>(width) * height);
        for (unsigned y = 0; y < height; ++y) {
            ConvertLine(data, pitch, y, width, fmt,
                &upload_[static_cast<size_t>(y) * width]);
        }
        pixels = upload_.data();
    }
    glBindTexture(GL_TEXTURE_2D, texture_);
    // 纹理过滤切换（设置页写入原子量）：仅在目标值变化时下发一次，避免每帧重复设置
    const int wantTexFilter = textureFilter_.load(std::memory_order_relaxed);
    if (wantTexFilter != appliedTexFilter_) {
        const GLint filterMode = wantTexFilter == 1 ? GL_LINEAR : GL_NEAREST;
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, filterMode);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, filterMode);
        appliedTexFilter_ = wantTexFilter;
    }
    if (width != texW_ || height != texH_) {
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, static_cast<GLsizei>(width),
            static_cast<GLsizei>(height), 0, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
        texW_ = width;
        texH_ = height;
    } else {
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, static_cast<GLsizei>(width),
            static_cast<GLsizei>(height), GL_RGBA, GL_UNSIGNED_BYTE, pixels);
    }

    // ---- 几何：与 CPU 渲染器同一套 fit + scale + 居中裁剪公式 ----
    const uint32_t surfaceW = surfaceW_.load(std::memory_order_relaxed);
    const uint32_t surfaceH = surfaceH_.load(std::memory_order_relaxed);
    const unsigned dstW = surfaceW > 0 ? surfaceW : width;
    const unsigned dstH = surfaceH > 0 ? surfaceH : height;
    const double scale = displayScale_.load(std::memory_order_relaxed);
    const int ratioMode = ratioMode_.load(std::memory_order_relaxed);

    double fitW;
    double fitH;
    if (ratioMode == 3) {
        fitW = static_cast<double>(dstW);
        fitH = static_cast<double>(dstH);
    } else {
        double aspect;
        if (ratioMode == 0) {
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
    const double visWd = std::min(wantW, static_cast<double>(dstW));
    const double visHd = std::min(wantH, static_cast<double>(dstH));
    double srcVisWd = static_cast<double>(width) * visWd / wantW;
    double srcVisHd = static_cast<double>(height) * visHd / wantH;
    if (srcVisWd < 1.0) {
        srcVisWd = 1.0;
    }
    if (srcVisHd < 1.0) {
        srcVisHd = 1.0;
    }
    const double srcX0 = (static_cast<double>(width) - srcVisWd) * 0.5;
    const double srcY0 = (static_cast<double>(height) - srcVisHd) * 0.5;

    const double u0 = srcX0 / static_cast<double>(width);
    const double u1 = (srcX0 + srcVisWd) / static_cast<double>(width);
    const double v0 = srcY0 / static_cast<double>(height);
    const double v1 = (srcY0 + srcVisHd) / static_cast<double>(height);

    const int visW = std::max(1, static_cast<int>(visWd));
    const int visH = std::max(1, static_cast<int>(visHd));
    const int offX = static_cast<int>((static_cast<double>(dstW) - visWd) * 0.5);
    const int offY = static_cast<int>((static_cast<double>(dstH) - visHd) * 0.5);

    // ---- 清屏（黑边）后只在可见区域内绘制 ----
    glViewport(0, 0, static_cast<GLsizei>(dstW), static_cast<GLsizei>(dstH));
    glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);
    // GL 视口原点在左下，offY 从顶部计算，需要翻转
    glViewport(offX, static_cast<GLsizei>(dstH) - offY - visH, visW, visH);

    const GLfloat vertices[] = {
        -1.0f, -1.0f, static_cast<GLfloat>(u0), static_cast<GLfloat>(v1),
         1.0f, -1.0f, static_cast<GLfloat>(u1), static_cast<GLfloat>(v1),
        -1.0f,  1.0f, static_cast<GLfloat>(u0), static_cast<GLfloat>(v0),
         1.0f,  1.0f, static_cast<GLfloat>(u1), static_cast<GLfloat>(v0)
    };

    glUseProgram(program_);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, texture_);
    glUniform1i(uniTex_, 0);
    glUniform2f(uniSrcSize_, static_cast<GLfloat>(width), static_cast<GLfloat>(height));
    glUniform1i(uniFilter_, filterId_.load(std::memory_order_relaxed));
    glUniform1f(uniIntensity_,
        static_cast<GLfloat>(filterIntensity_.load(std::memory_order_relaxed)));
    glUniform1i(uniSwapRB_, directXrgb ? 1 : 0);
    glUniform4f(uniTexRect_, static_cast<GLfloat>(u0), static_cast<GLfloat>(v0),
        static_cast<GLfloat>(u1), static_cast<GLfloat>(v1));

    glBindBuffer(GL_ARRAY_BUFFER, vbo_);
    glBufferData(GL_ARRAY_BUFFER, sizeof(vertices), vertices, GL_STREAM_DRAW);
    if (attrPos_ >= 0) {
        glEnableVertexAttribArray(static_cast<GLuint>(attrPos_));
        glVertexAttribPointer(static_cast<GLuint>(attrPos_), 2, GL_FLOAT, GL_FALSE,
            4 * sizeof(GLfloat), reinterpret_cast<const void*>(0));
    }
    if (attrTex_ >= 0) {
        glEnableVertexAttribArray(static_cast<GLuint>(attrTex_));
        glVertexAttribPointer(static_cast<GLuint>(attrTex_), 2, GL_FLOAT, GL_FALSE,
            4 * sizeof(GLfloat), reinterpret_cast<const void*>(2 * sizeof(GLfloat)));
    }
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

bool GlVideoRenderer::RenderFrame(const void* data, unsigned width, unsigned height,
    size_t pitch, enum retro_pixel_format fmt)
{
    // 与 DestroyWindow 互斥：页面销毁 surface 期间不允许有在途的 GL 调用
    std::lock_guard<std::mutex> lock(glMutex_);
    // 重复帧（data 为 null）在 GL 路径下无需重绘，直接标记已消费
    if (data == nullptr || width == 0 || height == 0) {
        return active_.load(std::memory_order_relaxed);
    }
    void* win = window_.load(std::memory_order_acquire);
    if (win == nullptr) {
        if (active_.load(std::memory_order_relaxed)) {
            ReleaseEgl();
        }
        dirty_.store(false, std::memory_order_relaxed);
        return false;
    }
    if (dirty_.exchange(false, std::memory_order_acq_rel)) {
        ReleaseEgl();
        failed_.store(false, std::memory_order_relaxed);
        if (!EnsureEgl()) {
            failed_.store(true, std::memory_order_relaxed);
            return false;
        }
    }
    if (failed_.load(std::memory_order_relaxed)
        || !active_.load(std::memory_order_relaxed)) {
        return false;
    }

    UploadAndDraw(data, width, height, pitch, fmt);
    if (eglSwapBuffers(display_, surface_) != EGL_TRUE) {
        OH_LOG_WARN(LOG_APP, "eglSwapBuffers failed: 0x%{public}x", eglGetError());
        // 交换失败通常意味着 surface 已失效，下一帧重建并回退 CPU 兜底
        failed_.store(true, std::memory_order_relaxed);
        ReleaseEgl();
        return false;
    }
    return true;
}
