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

#include "frame_extractor.h" // WritePngFileToDisk：存档快照落盘复用 PNG 编码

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
varying highp vec2 vTex;
void main() {
    vTex = aTex;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
)";

// ---------------------------------------------------------------------------
// 滤镜着色器移植自 RetroArch GLSL shader 库（libretro/glsl-shaders）：
//   滤镜 1 扫描线：crt/shaders/zfast_crt.glsl（Greg Hogan，GPL-2.0-or-later）
//   滤镜 2 CRT：  crt/shaders/crt-easymode.glsl（EasyMode，GPL）
//   滤镜 3 点阵：handheld/shaders/dot.glsl（Themaister，Public domain）
// 移植说明：
//   1. 原 shader 由 RetroArch 的顶点/片元双阶段与 MVPMatrix 提供坐标，这里改为
//      单个全屏 quad + vTex，并把 RetroArch 的「纹理 uv」换成本地采样窗口映射
//      （uTexRect 为居中裁剪后的可见 uv 窗口）；
//   2. 参数用 #pragma 声明、由 RetroArch 菜单调节，这里统一映射到 uIntensity
//      （设置页的「滤镜强度」滑块）；
//   3. XRGB8888 零拷贝直传时纹理内存序为 BGR，采样后按 uSwapRB 交换。
// ---------------------------------------------------------------------------

// 滤镜 1：zfast_crt 的扫描线（Quilez 锐化采样 + 亮度自适应扫描线，不含掩膜）
const char* kFragmentScanline = R"(
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
varying highp vec2 vTex;
uniform sampler2D uTex;
uniform vec2 uSrcSize;
uniform vec4 uTexRect;
uniform int uSwapRB;
uniform float uIntensity;

vec3 tap(vec2 uv) {
    vec3 c = texture2D(uTex, uv).rgb;
    return (uSwapRB == 1) ? c.bgr : c;
}

void main() {
    vec2 uv = uTexRect.xy + vTex * (uTexRect.zw - uTexRect.xy);
    // iquilezles 纹理采样锐化：把采样点向像素中心收敛
    vec2 p = uv * uSrcSize;
    vec2 i = floor(p) + 0.5;
    vec2 f = p - i;
    vec2 sp = (i + 4.0 * f * f * f) / uSrcSize;
    sp.x = mix(sp.x, uv.x, 0.30); // BLURSCALEX

    float y = f.y * f.y;
    float yy = y * y;
    // LOWLUMSCAN/HILUMSCAN 由强度映射；BRIGHTBOOST 取原版 1.25
    float lowScan = 6.0 * uIntensity;
    float highScan = 8.0 * uIntensity;
    float scanA = 1.25 - lowScan * (y - 2.05 * yy);
    float scanB = 1.0 - highScan * (yy - 2.8 * yy * y);
    vec3 colour = tap(sp);
    // 按像素亮度在「暗部扫描线」与「亮部扫描线」之间过渡（原版 maskFade = 0.3333*0.8）
    float w = mix(scanA, scanB, dot(colour, vec3(0.2666)));
    // 亮度补偿：原版扫描线会整体略压暗，按强度补回，保持开关滤镜亮度一致
    gl_FragColor = vec4(colour * w * (1.0 + 0.12 * uIntensity), 1.0);
}
)";

// 滤镜 2：crt-easymode（关闭 Lanczos 以适配移动 GPU，保留线性 2x2 采样）。
// 掩膜相位按屏幕像素计算，必须用高精度：mediump 在 1000+ 像素坐标下会丢精度，
// 导致相位错乱、画面右半出现粗彩色竖线。
const char* kFragmentCrt = R"(
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
varying highp vec2 vTex;
uniform sampler2D uTex;
uniform highp vec2 uSrcSize;
uniform highp vec4 uTexRect;
uniform int uSwapRB;
uniform float uIntensity;
uniform highp vec2 uOutSize;

vec3 tap(vec2 uv) {
    vec3 c = texture2D(uTex, uv).rgb;
    return (uSwapRB == 1) ? c.bgr : c;
}

// 半圆 S 曲线：让像素内插值更锐利（原版 curve_distance）
float curveDistance(float x, float sharp) {
    float xs = step(0.5, x);
    float d = x - xs;
    float curve = 0.5 - sqrt(max(0.25 - d * d, 0.0)) * sign(0.5 - x);
    return mix(x, curve, sharp);
}

void main() {
    vec2 uv = uTexRect.xy + vTex * (uTexRect.zw - uTexRect.xy);
    vec2 texel = 1.0 / uSrcSize;
    vec2 pixCo = uv * uSrcSize - vec2(0.5);
    vec2 texCo = (floor(pixCo) + vec2(0.5)) / uSrcSize;
    vec2 dist = fract(pixCo);

    // 水平锐化（SHARPNESS_H = 0.5）后做垂直混合（SHARPNESS_V = 1.0）
    float cx = curveDistance(dist.x, 0.25);
    vec3 c0 = mix(tap(texCo), tap(texCo + vec2(texel.x, 0.0)), cx);
    vec3 c1 = mix(tap(texCo + vec2(0.0, texel.y)),
                  tap(texCo + vec2(texel.x, texel.y)), cx);
    vec3 col = mix(c0, c1, curveDistance(dist.y, 1.0));

    col = col * col; // GAMMA_INPUT（等价 pow(col, 2.0)，省一次超越函数）

    // 扫描线：按像素亮度自适应束宽，频率对齐源像素行
    float luma = dot(vec3(0.2126, 0.7152, 0.0722), col);
    float bright = (max(col.r, max(col.g, col.b)) + luma) * 0.5;
    float scanBright = clamp(bright, 0.35, 0.65);
    // 1.5 次幂用 s*sqrt(s) 代替 pow(s, 1.5)（s >= 0）
    float s = cos(uv.y * 2.0 * 3.14159265 * uSrcSize.y) * 0.5 + 0.5;
    float scanWeight = 1.0 - (s * sqrt(s)) * uIntensity;

    // RGB 点阵掩膜（MASK_STRENGTH 0.3，按屏幕像素相位取三通道之一）。
    // 掩膜把每像素的两个通道压暗，是 CRT 偏暗的主因，这里随强度收浅并在下面提亮补偿。
    // 相位直接取屏幕像素列号（gl_FragCoord.x，高精度），避免插值坐标乘大数后丢精度
    float mask = 1.0 - 0.3 * uIntensity;
    float dotNo = mod(floor(gl_FragCoord.x), 3.0);
    vec3 maskW;
    if (dotNo < 1.0) {
        maskW = vec3(1.0, mask, mask);
    } else if (dotNo < 2.0) {
        maskW = vec3(mask, 1.0, mask);
    } else {
        maskW = vec3(mask, mask, 1.0);
    }

    vec3 base = col;
    col *= vec3(scanWeight);
    col = mix(col, base, scanBright);
    col *= maskW;
    col = pow(col, vec3(1.0 / 1.8)); // GAMMA_OUTPUT
    // BRIGHT_BOOST：原版 1.2，再按强度补一点掩膜/扫描线造成的亮度损失
    gl_FragColor = vec4(col * (1.2 + 0.2 * uIntensity), 1.0);
}
)";

// 滤镜 3：dot.glsl（Game Boy 点阵，9 tap 的 exp 衰减点阵）
const char* kFragmentDot = R"(
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
varying highp vec2 vTex;
uniform sampler2D uTex;
uniform vec2 uSrcSize;
uniform vec4 uTexRect;
uniform int uSwapRB;
uniform float uIntensity;

vec3 tap(vec2 uv) {
    vec3 c = texture2D(uTex, uv).rgb;
    return (uSwapRB == 1) ? c.bgr : c;
}

// 源像素中心坐标 → 纹理 uv
vec3 samplePix(vec2 pixel) {
    vec2 uv = uTexRect.xy + pixel / uSrcSize * (uTexRect.zw - uTexRect.xy);
    return tap(uv);
}

// exp(-x) 的有理近似（x >= 0，误差 <2%，点阵衰减曲线观感一致）：
// 每次 lookup 都要算一次 exp，9 tap 时是主要 ALU 开销，改乘加后随之下降
float fastExpNeg(float x) {
    return 1.0 / (1.0 + x + 0.4805 * x * x + 0.2351 * x * x * x);
}

// 单个点的亮度衰减：距点中心越远越暗（原版 lookup）
vec3 lookup(vec2 local, vec2 offset, vec3 color) {
    vec2 delta = local - (offset + vec2(0.5));
    float d = sqrt(dot(delta, delta));
    float bright = dot(color, vec3(0.30, 0.59, 0.11));
    float bloom = mix(1.05, 0.95, bright); // 1.0 ± shine(0.05)
    return color * fastExpNeg(2.4 * d * bloom);
}

void main() {
    vec2 uv = uTexRect.xy + vTex * (uTexRect.zw - uTexRect.xy);
    vec2 pos = uv * uSrcSize;
    vec2 local = fract(pos);
    vec2 base = floor(pos) + 0.5;

    vec3 mid = samplePix(base);
    vec3 color = vec3(0.0);
    color += lookup(local, vec2(-1.0, -1.0), samplePix(base + vec2(-1.0, -1.0)));
    color += lookup(local, vec2( 0.0, -1.0), samplePix(base + vec2( 0.0, -1.0)));
    color += lookup(local, vec2( 1.0, -1.0), samplePix(base + vec2( 1.0, -1.0)));
    color += lookup(local, vec2(-1.0,  0.0), samplePix(base + vec2(-1.0,  0.0)));
    color += lookup(local, vec2( 0.0,  0.0), mid);
    color += lookup(local, vec2( 1.0,  0.0), samplePix(base + vec2( 1.0,  0.0)));
    color += lookup(local, vec2(-1.0,  1.0), samplePix(base + vec2(-1.0,  1.0)));
    color += lookup(local, vec2( 0.0,  1.0), samplePix(base + vec2( 0.0,  1.0)));
    color += lookup(local, vec2( 1.0,  1.0), samplePix(base + vec2( 1.0,  1.0)));

    float blend = 0.35 + 0.6 * uIntensity; // Dot Blend：强度越高越接近纯点阵
    vec3 outColor = mix(1.2 * mid, color, blend);
    gl_FragColor = vec4(outColor, 1.0);
}
)";

// 直通（无滤镜）：仅采样 + R/B 交换
const char* kFragmentPassthrough = R"(
precision mediump float;
varying highp vec2 vTex;
uniform sampler2D uTex;
uniform vec4 uTexRect;
uniform int uSwapRB;
void main() {
    vec2 uv = uTexRect.xy + vTex * (uTexRect.zw - uTexRect.xy);
    vec3 c = texture2D(uTex, uv).rgb;
    gl_FragColor = vec4((uSwapRB == 1) ? c.bgr : c, 1.0);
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
    for (int i = 0; i < 4; ++i) {
        if (programs_[i].id != 0) {
            glDeleteProgram(programs_[i].id);
        }
        programs_[i] = GlProgram();
    }
    texW_ = 0;
    texH_ = 0;
}

bool GlVideoRenderer::EnsureProgram()
{
    // 直通 program 必须成功，否则整个 GPU 路径不可用
    if (!EnsureProgramFor(0)) {
        return false;
    }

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

bool GlVideoRenderer::EnsureProgramFor(int filterId)
{
    if (filterId < 0 || filterId > 3) {
        filterId = 0;
    }
    GlProgram& prog = programs_[filterId];
    if (prog.id != 0) {
        return true;
    }
    if (prog.failed) {
        return false;
    }
    const char* fsSource = kFragmentPassthrough;
    if (filterId == 1) {
        fsSource = kFragmentScanline;
    } else if (filterId == 2) {
        fsSource = kFragmentCrt;
    } else if (filterId == 3) {
        fsSource = kFragmentDot;
    }

    const GLuint vs = CompileShader(GL_VERTEX_SHADER, kVertexShader);
    const GLuint fs = CompileShader(GL_FRAGMENT_SHADER, fsSource);
    if (vs == 0 || fs == 0) {
        if (vs != 0) {
            glDeleteShader(vs);
        }
        if (fs != 0) {
            glDeleteShader(fs);
        }
        prog.failed = true;
        OH_LOG_ERROR(LOG_APP, "filter program %{public}d: shader compile failed", filterId);
        return false;
    }
    const GLuint id = glCreateProgram();
    if (id == 0) {
        glDeleteShader(vs);
        glDeleteShader(fs);
        prog.failed = true;
        return false;
    }
    glAttachShader(id, vs);
    glAttachShader(id, fs);
    glLinkProgram(id);
    // 着色器对象链接后即可删除，程序对象已持有其内容
    glDeleteShader(vs);
    glDeleteShader(fs);

    GLint ok = GL_FALSE;
    glGetProgramiv(id, GL_LINK_STATUS, &ok);
    if (ok != GL_TRUE) {
        char log[512] = { 0 };
        glGetProgramInfoLog(id, sizeof(log) - 1, nullptr, log);
        OH_LOG_ERROR(LOG_APP, "filter program %{public}d link failed: %{public}s", filterId, log);
        glDeleteProgram(id);
        prog.failed = true;
        return false;
    }

    prog.id = id;
    prog.attrPos = glGetAttribLocation(id, "aPos");
    prog.attrTex = glGetAttribLocation(id, "aTex");
    prog.uniTex = glGetUniformLocation(id, "uTex");
    prog.uniSrcSize = glGetUniformLocation(id, "uSrcSize");
    prog.uniTexRect = glGetUniformLocation(id, "uTexRect");
    prog.uniSwapRB = glGetUniformLocation(id, "uSwapRB");
    prog.uniIntensity = glGetUniformLocation(id, "uIntensity");
    prog.uniOutSize = glGetUniformLocation(id, "uOutSize");
    OH_LOG_INFO(LOG_APP, "filter program %{public}d ready", filterId);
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

    // 顶点纹理坐标用 0~1 的 quad 坐标；采样窗口（uTexRect，含居中裁剪）由
    // 片元着色器统一映射，避免两处各做一次裁剪导致坐标错位
    const GLfloat vertices[] = {
        -1.0f, -1.0f, 0.0f, 1.0f,
         1.0f, -1.0f, 1.0f, 1.0f,
        -1.0f,  1.0f, 0.0f, 0.0f,
         1.0f,  1.0f, 1.0f, 0.0f
    };

    // ---- 选择滤镜 program（懒编译；编译失败回退直通） ----
    int filterId = filterId_.load(std::memory_order_relaxed);
    if (filterId < 0 || filterId > 3) {
        filterId = 0;
    }
    if (!EnsureProgramFor(filterId)) {
        filterId = 0;
    }
    GlProgram& prog = programs_[filterId];

    glUseProgram(prog.id);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, texture_);
    glUniform1i(prog.uniTex, 0);
    glUniform2f(prog.uniSrcSize, static_cast<GLfloat>(width), static_cast<GLfloat>(height));
    glUniform1f(prog.uniIntensity,
        static_cast<GLfloat>(filterIntensity_.load(std::memory_order_relaxed)));
    glUniform1i(prog.uniSwapRB, directXrgb ? 1 : 0);
    glUniform4f(prog.uniTexRect, static_cast<GLfloat>(u0), static_cast<GLfloat>(v0),
        static_cast<GLfloat>(u1), static_cast<GLfloat>(v1));
    glUniform2f(prog.uniOutSize, static_cast<GLfloat>(visW), static_cast<GLfloat>(visH));

    glBindBuffer(GL_ARRAY_BUFFER, vbo_);
    glBufferData(GL_ARRAY_BUFFER, sizeof(vertices), vertices, GL_STREAM_DRAW);
    if (prog.attrPos >= 0) {
        glEnableVertexAttribArray(static_cast<GLuint>(prog.attrPos));
        glVertexAttribPointer(static_cast<GLuint>(prog.attrPos), 2, GL_FLOAT, GL_FALSE,
            4 * sizeof(GLfloat), reinterpret_cast<const void*>(0));
    }
    if (prog.attrTex >= 0) {
        glEnableVertexAttribArray(static_cast<GLuint>(prog.attrTex));
        glVertexAttribPointer(static_cast<GLuint>(prog.attrTex), 2, GL_FLOAT, GL_FALSE,
            4 * sizeof(GLfloat), reinterpret_cast<const void*>(2 * sizeof(GLfloat)));
    }
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);

    // 存档快照：按需读取一次当前帧缓冲（GL 读取必须在渲染线程、绘制之后）
    if (captureRequested_.exchange(false, std::memory_order_acq_rel)) {
        CaptureVisible(offX, offY, visW, visH, static_cast<int>(dstH));
    }
}

void GlVideoRenderer::RequestCapture(const std::string& path)
{
    if (path.empty()) {
        return;
    }
    std::lock_guard<std::mutex> lock(captureMutex_);
    capturePath_ = path;
    captureRequested_.store(true, std::memory_order_release);
}

void GlVideoRenderer::CaptureVisible(int offX, int offY, int visW, int visH, int dstH)
{
    std::string path;
    {
        std::lock_guard<std::mutex> lock(captureMutex_);
        path = capturePath_;
    }
    if (path.empty() || visW <= 0 || visH <= 0) {
        return;
    }
    const size_t rowBytes = static_cast<size_t>(visW) * 4u;
    std::vector<uint8_t> rgba(static_cast<size_t>(visH) * rowBytes);
    // GL 原点在左下，读取 y 需要从视口底部换算
    glReadPixels(offX, dstH - offY - visH, visW, visH, GL_RGBA, GL_UNSIGNED_BYTE, rgba.data());
    // 上下翻转为 PNG 的行序（顶部在上）
    std::vector<uint8_t> flipped(rgba.size());
    for (int y = 0; y < visH; ++y) {
        std::memcpy(flipped.data() + static_cast<size_t>(y) * rowBytes,
            rgba.data() + static_cast<size_t>(visH - 1 - y) * rowBytes, rowBytes);
    }
    // 降采样到约 480 宽：弹窗缩略图足够，避免全分辨率 PNG 体积过大（8MB+ → 数百 KB）
    const int targetW = 480;
    int outW = visW;
    int outH = visH;
    if (visW > targetW) {
        outW = targetW;
        outH = visH * targetW / visW;
        if (outH < 1) {
            outH = 1;
        }
    }
    std::vector<uint8_t> out(static_cast<size_t>(outW) * outH * 4u);
    for (int y = 0; y < outH; ++y) {
        const int sy = y * visH / outH;
        const uint8_t* srcRow = flipped.data() + static_cast<size_t>(sy) * rowBytes;
        uint8_t* dstRow = out.data() + static_cast<size_t>(y) * outW * 4u;
        for (int x = 0; x < outW; ++x) {
            const int sx = x * visW / outW;
            std::memcpy(dstRow + static_cast<size_t>(x) * 4u, srcRow + static_cast<size_t>(sx) * 4u, 4);
        }
    }
    if (WritePngFileToDisk(path, out, static_cast<unsigned>(outW), static_cast<unsigned>(outH))) {
        OH_LOG_INFO(LOG_APP, "snapshot saved (%{public}d x %{public}d)", outW, outH);
    } else {
        OH_LOG_ERROR(LOG_APP, "snapshot write failed");
    }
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
