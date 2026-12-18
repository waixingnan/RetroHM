/*
 * frame_extractor.cpp —— ROM 帧画面提取器实现
 * 流程：借用互斥 → （同核心时）卸载 EmuHost 核心 → 独立 dlopen 核心 →
 *       最小 libretro 回调接线 → load ROM → 顺序跑 N 帧（无输入，画面停于
 *       标题/演示）→ 末帧转 RGBA → 手写 PNG（stored deflate 无压缩）写盘 →
 *       反初始化并 dlclose → 归还借用。
 * 线程模型：由 NAPI async work 在 libuv 线程调用；g_extractMutex 保证多次
 *           提取串行执行（libuv 线程池可并发进入）。
 */

#include <dlfcn.h>

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <mutex>
#include <vector>

#define LOG_DOMAIN 0x0001
#define LOG_TAG "RetroHM.Frame"
#include <hilog/log.h>

#include "frame_extractor.h"
#include "libretro.h"
#include "libretro_host.h"

namespace {

// 提取串行互斥（libuv 线程池并发进入时排队执行）
std::mutex g_extractMutex;

// ---- 提取上下文（单次提取期间使用；g_extractMutex 保证无并发） ----
struct ExtractContext {
    enum retro_pixel_format pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555;
    unsigned width = 0;
    unsigned height = 0;
    std::vector<uint8_t> rgba;     // 末帧 RGBA 数据（无有效帧时为空）
    std::string systemDir;
    std::string saveDir;
};

ExtractContext g_ctx;

// 核心 dlopen 句柄与符号表
void* g_coreLib = nullptr;
void (*g_setEnv)(retro_environment_t) = nullptr;
void (*g_setVideoRefresh)(retro_video_refresh_t) = nullptr;
void (*g_setAudioSample)(retro_audio_sample_t) = nullptr;
void (*g_setAudioSampleBatch)(retro_audio_sample_batch_t) = nullptr;
void (*g_setInputPoll)(retro_input_poll_t) = nullptr;
void (*g_setInputState)(retro_input_state_t) = nullptr;
void (*g_coreInit)() = nullptr;
void (*g_coreDeinit)() = nullptr;
void (*g_coreRun)() = nullptr;
bool (*g_coreLoadGame)(const retro_game_info*) = nullptr;
void (*g_coreUnloadGame)() = nullptr;
void (*g_coreGetSystemInfo)(retro_system_info*) = nullptr;

// ---- libretro 回调（静态 C 函数，读写 g_ctx） ----

bool EnvCallback(unsigned cmd, void* data)
{
    switch (cmd) {
        case RETRO_ENVIRONMENT_GET_OVERSCAN:
            return false; // 不裁剪过扫描
        case RETRO_ENVIRONMENT_GET_CAN_DUPE:
            if (data == nullptr) {
                return false;
            }
            *(static_cast<bool*>(data)) = true;
            return true;
        case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
            if (data == nullptr) {
                return false;
            }
            const auto fmt = *static_cast<enum retro_pixel_format*>(data);
            if (fmt > RETRO_PIXEL_FORMAT_RGB565) {
                return false;
            }
            g_ctx.pixelFormat = fmt;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
            if (data == nullptr) {
                return false;
            }
            *(static_cast<const char**>(data)) = g_ctx.systemDir.c_str();
            return true;
        case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
            if (data == nullptr) {
                return false;
            }
            *(static_cast<const char**>(data)) = g_ctx.saveDir.c_str();
            return true;
        case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
            if (data == nullptr) {
                return false;
            }
            *(static_cast<unsigned*>(data)) = 0; // 旧式 SET_VARIABLES
            return true;
        case RETRO_ENVIRONMENT_SET_VARIABLES:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL:
        case RETRO_ENVIRONMENT_SET_VARIABLE:
        case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
        case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
        case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
            return true;
        case RETRO_ENVIRONMENT_GET_VARIABLE:
            return false; // 未配置选项 → 核心使用内置默认值
        case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
            if (data == nullptr) {
                return false;
            }
            *(static_cast<bool*>(data)) = false;
            return true;
        case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
            return true;
        case RETRO_ENVIRONMENT_GET_LANGUAGE:
            if (data == nullptr) {
                return false;
            }
            *(static_cast<unsigned*>(data)) = RETRO_LANGUAGE_CHINESE_SIMPLIFIED;
            return true;
        default:
            return false;
    }
}

void VideoRefreshCallback(const void* data, unsigned width, unsigned height, size_t pitch)
{
    // 空数据 = 重复帧，保留上一帧
    if (data == nullptr || width == 0 || height == 0 || pitch == 0) {
        return;
    }
    g_ctx.width = width;
    g_ctx.height = height;
    g_ctx.rgba.assign(static_cast<size_t>(width) * height * 4, 0);
    uint8_t* out = g_ctx.rgba.data();
    const size_t outStride = static_cast<size_t>(width) * 4;
    switch (g_ctx.pixelFormat) {
        case RETRO_PIXEL_FORMAT_XRGB8888: {
            const uint32_t* in = static_cast<const uint32_t*>(data);
            const size_t inStride = pitch / 4;
            for (unsigned y = 0; y < height; ++y) {
                const uint32_t* row = in + y * inStride;
                uint8_t* dst = out + y * outStride;
                for (unsigned x = 0; x < width; ++x) {
                    const uint32_t v = row[x];
                    dst[x * 4 + 0] = static_cast<uint8_t>((v >> 16) & 0xFF); // R
                    dst[x * 4 + 1] = static_cast<uint8_t>((v >> 8) & 0xFF);  // G
                    dst[x * 4 + 2] = static_cast<uint8_t>(v & 0xFF);         // B
                    dst[x * 4 + 3] = 0xFF;                                   // A
                }
            }
            break;
        }
        case RETRO_PIXEL_FORMAT_RGB565: {
            const uint16_t* in = static_cast<const uint16_t*>(data);
            const size_t inStride = pitch / 2;
            for (unsigned y = 0; y < height; ++y) {
                const uint16_t* row = in + y * inStride;
                uint8_t* dst = out + y * outStride;
                for (unsigned x = 0; x < width; ++x) {
                    const uint16_t v = row[x];
                    const uint8_t r5 = static_cast<uint8_t>((v >> 11) & 0x1F);
                    const uint8_t g6 = static_cast<uint8_t>((v >> 5) & 0x3F);
                    const uint8_t b5 = static_cast<uint8_t>(v & 0x1F);
                    dst[x * 4 + 0] = static_cast<uint8_t>((r5 * 255 + 15) / 31);
                    dst[x * 4 + 1] = static_cast<uint8_t>((g6 * 255 + 31) / 63);
                    dst[x * 4 + 2] = static_cast<uint8_t>((b5 * 255 + 15) / 31);
                    dst[x * 4 + 3] = 0xFF;
                }
            }
            break;
        }
        default: { // RETRO_PIXEL_FORMAT_0RGB1555
            const uint16_t* in = static_cast<const uint16_t*>(data);
            const size_t inStride = pitch / 2;
            for (unsigned y = 0; y < height; ++y) {
                const uint16_t* row = in + y * inStride;
                uint8_t* dst = out + y * outStride;
                for (unsigned x = 0; x < width; ++x) {
                    const uint16_t v = row[x];
                    const uint8_t r5 = static_cast<uint8_t>((v >> 10) & 0x1F);
                    const uint8_t g5 = static_cast<uint8_t>((v >> 5) & 0x1F);
                    const uint8_t b5 = static_cast<uint8_t>(v & 0x1F);
                    dst[x * 4 + 0] = static_cast<uint8_t>((r5 * 255 + 15) / 31);
                    dst[x * 4 + 1] = static_cast<uint8_t>((g5 * 255 + 15) / 31);
                    dst[x * 4 + 2] = static_cast<uint8_t>((b5 * 255 + 15) / 31);
                    dst[x * 4 + 3] = 0xFF;
                }
            }
            break;
        }
    }
}

void AudioSampleCallback(int16_t /*left*/, int16_t /*right*/)
{
    // 离屏提取：不输出音频
}

size_t AudioBatchCallback(const int16_t* /*data*/, size_t frames)
{
    return frames;
}

void InputPollCallback(void)
{
}

int16_t InputStateCallback(unsigned /*port*/, unsigned /*device*/,
                           unsigned /*index*/, unsigned /*id*/)
{
    return 0; // 无输入：画面停在标题/演示
}

// ---- PNG 编码（stored deflate，无 zlib 依赖） ----

uint32_t g_crcTable[256];
bool g_crcTableInit = false;

void InitCrcTable()
{
    for (uint32_t n = 0; n < 256; ++n) {
        uint32_t c = n;
        for (int k = 0; k < 8; ++k) {
            c = (c & 1) != 0 ? 0xEDB88320u ^ (c >> 1) : c >> 1;
        }
        g_crcTable[n] = c;
    }
    g_crcTableInit = true;
}

uint32_t Crc32(const uint8_t* data, size_t len)
{
    if (!g_crcTableInit) {
        InitCrcTable();
    }
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < len; ++i) {
        crc = g_crcTable[(crc ^ data[i]) & 0xFF] ^ (crc >> 8);
    }
    return crc ^ 0xFFFFFFFFu;
}

void AppendU32BE(std::vector<uint8_t>& out, uint32_t v)
{
    out.push_back(static_cast<uint8_t>((v >> 24) & 0xFF));
    out.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
    out.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
    out.push_back(static_cast<uint8_t>(v & 0xFF));
}

void AppendChunk(std::vector<uint8_t>& out, const char* type, const uint8_t* data, size_t len)
{
    AppendU32BE(out, static_cast<uint32_t>(len));
    // CRC 覆盖 type + data
    std::vector<uint8_t> body(type, type + 4);
    if (data != nullptr && len > 0) {
        body.insert(body.end(), data, data + len);
    }
    out.insert(out.end(), body.begin(), body.begin() + 4);
    if (data != nullptr && len > 0) {
        out.insert(out.end(), data, data + len);
    }
    AppendU32BE(out, Crc32(body.data(), body.size()));
}

uint32_t Adler32(const uint8_t* data, size_t len)
{
    uint32_t a = 1;
    uint32_t b = 0;
    for (size_t i = 0; i < len; ++i) {
        a = (a + data[i]) % 65521u;
        b = (b + a) % 65521u;
    }
    return (b << 16) | a;
}

// 把 RGBA 帧写成 8bit RGBA PNG 文件
bool WritePngFile(const std::string& path, const std::vector<uint8_t>& rgba,
                  unsigned width, unsigned height)
{
    // 1. 原始扫描线：每行前加 filter 字节 0
    const size_t rowBytes = static_cast<size_t>(width) * 4;
    std::vector<uint8_t> raw;
    raw.reserve(static_cast<size_t>(height) * (rowBytes + 1));
    for (unsigned y = 0; y < height; ++y) {
        raw.push_back(0);
        const uint8_t* src = rgba.data() + static_cast<size_t>(y) * rowBytes;
        raw.insert(raw.end(), src, src + rowBytes);
    }

    // 2. zlib 流：0x78 0x01 + stored deflate 块（每块 ≤ 65535 字节）+ adler32
    std::vector<uint8_t> idat;
    idat.push_back(0x78);
    idat.push_back(0x01);
    size_t pos = 0;
    do {
        const size_t n = raw.size() - pos > 65535 ? 65535 : raw.size() - pos;
        const bool isLast = (pos + n == raw.size());
        idat.push_back(static_cast<uint8_t>(isLast ? 1 : 0));
        idat.push_back(static_cast<uint8_t>(n & 0xFF));
        idat.push_back(static_cast<uint8_t>((n >> 8) & 0xFF));
        idat.push_back(static_cast<uint8_t>(~n & 0xFF));
        idat.push_back(static_cast<uint8_t>((~n >> 8) & 0xFF));
        idat.insert(idat.end(), raw.begin() + static_cast<long>(pos),
                    raw.begin() + static_cast<long>(pos + n));
        pos += n;
    } while (pos < raw.size());
    AppendU32BE(idat, Adler32(raw.data(), raw.size()));

    // 3. 组装 PNG：签名 + IHDR + IDAT + IEND
    std::vector<uint8_t> png;
    const uint8_t sig[8] = { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
    png.insert(png.end(), sig, sig + 8);
    uint8_t ihdr[13];
    ihdr[0] = static_cast<uint8_t>((width >> 24) & 0xFF);
    ihdr[1] = static_cast<uint8_t>((width >> 16) & 0xFF);
    ihdr[2] = static_cast<uint8_t>((width >> 8) & 0xFF);
    ihdr[3] = static_cast<uint8_t>(width & 0xFF);
    ihdr[4] = static_cast<uint8_t>((height >> 24) & 0xFF);
    ihdr[5] = static_cast<uint8_t>((height >> 16) & 0xFF);
    ihdr[6] = static_cast<uint8_t>((height >> 8) & 0xFF);
    ihdr[7] = static_cast<uint8_t>(height & 0xFF);
    ihdr[8] = 8;  // 位深
    ihdr[9] = 6;  // 颜色类型：RGBA
    ihdr[10] = 0; // 压缩
    ihdr[11] = 0; // 滤波
    ihdr[12] = 0; // 隔行
    AppendChunk(png, "IHDR", ihdr, sizeof(ihdr));
    AppendChunk(png, "IDAT", idat.data(), idat.size());
    AppendChunk(png, "IEND", nullptr, 0);

    // 4. 写盘（先写临时文件再改名，避免半截文件被封面加载命中）
    const std::string tmpPath = path + ".tmp";
    {
        std::ofstream file(tmpPath, std::ios::binary | std::ios::trunc);
        if (!file.is_open()) {
            return false;
        }
        file.write(reinterpret_cast<const char*>(png.data()),
                   static_cast<std::streamsize>(png.size()));
        if (!file.good()) {
            return false;
        }
    }
    (void)std::remove(path.c_str()); // 旧文件不存在时 remove 失败属正常
    return std::rename(tmpPath.c_str(), path.c_str()) == 0;
}

// ---- 核心加载/卸载 ----

// 按 coreId 查核心动态库 soname；未找到返回空串
std::string CoreLibNameOf(const std::string& coreId)
{
    for (const auto& core : EmuHost::GetCoreList()) {
        if (core.id == coreId) {
            return core.libName;
        }
    }
    return "";
}

} // namespace

// 导出 PNG 写入能力：GL 渲染器按需截取当前帧作为存档快照时复用
bool WritePngFileToDisk(const std::string& path, const std::vector<uint8_t>& rgba,
                        unsigned width, unsigned height)
{
    return WritePngFile(path, rgba, width, height);
}

bool ExtractRomFrame(const std::string& filesDir, const std::string& coreId,
                     const std::string& romPath, int frames,
                     const std::string& outPngPath, std::string& err)
{
    std::lock_guard<std::mutex> lock(g_extractMutex);

    // 参数校验
    if (romPath.empty() || outPngPath.empty()) {
        err = "参数错误";
        return false;
    }
    if (frames < 1) {
        frames = 1;
    } else if (frames > 3600) {
        frames = 3600;
    }
    const std::string libName = CoreLibNameOf(coreId);
    if (libName.empty()) {
        err = "未知的核心：" + coreId;
        return false;
    }
    // 游戏运行中不允许提取（核心可能被同库占用且无法安全卸载）
    if (EmuHost::GetInstance().IsRunning()) {
        err = "请先退出正在运行的游戏";
        return false;
    }
    // 借用互斥：阻止提取期间 EmuHost::LoadCore 加载同库
    if (!EmuHost::TryBeginCoreBorrow()) {
        err = "正在生成其他封面，请稍候";
        return false;
    }
    // EmuHost 已加载同一核心：先卸载（同 soname dlopen 返回同句柄，二次 retro_init 会破坏核心状态）
    if (EmuHost::GetInstance().GetCoreId() == coreId) {
        EmuHost::GetInstance().UnloadCore();
    }

    bool ok = false;
    do {
        // 1. dlopen 核心库
        g_coreLib = dlopen(libName.c_str(), RTLD_NOW | RTLD_LOCAL);
        if (g_coreLib == nullptr) {
            err = "核心加载失败";
            OH_LOG_ERROR(LOG_APP, "extract dlopen %{public}s failed: %{public}s",
                libName.c_str(), dlerror());
            break;
        }
        // 2. 解析符号
        g_setEnv = reinterpret_cast<void (*)(retro_environment_t)>(dlsym(g_coreLib, "retro_set_environment"));
        g_setVideoRefresh =
            reinterpret_cast<void (*)(retro_video_refresh_t)>(dlsym(g_coreLib, "retro_set_video_refresh"));
        g_setAudioSample =
            reinterpret_cast<void (*)(retro_audio_sample_t)>(dlsym(g_coreLib, "retro_set_audio_sample"));
        g_setAudioSampleBatch =
            reinterpret_cast<void (*)(retro_audio_sample_batch_t)>(dlsym(g_coreLib, "retro_set_audio_sample_batch"));
        g_setInputPoll = reinterpret_cast<void (*)(retro_input_poll_t)>(dlsym(g_coreLib, "retro_set_input_poll"));
        g_setInputState = reinterpret_cast<void (*)(retro_input_state_t)>(dlsym(g_coreLib, "retro_set_input_state"));
        g_coreInit = reinterpret_cast<void (*)()>(dlsym(g_coreLib, "retro_init"));
        g_coreDeinit = reinterpret_cast<void (*)()>(dlsym(g_coreLib, "retro_deinit"));
        g_coreRun = reinterpret_cast<void (*)()>(dlsym(g_coreLib, "retro_run"));
        g_coreLoadGame =
            reinterpret_cast<bool (*)(const retro_game_info*)>(dlsym(g_coreLib, "retro_load_game"));
        g_coreUnloadGame = reinterpret_cast<void (*)()>(dlsym(g_coreLib, "retro_unload_game"));
        g_coreGetSystemInfo =
            reinterpret_cast<void (*)(retro_system_info*)>(dlsym(g_coreLib, "retro_get_system_info"));
        if (g_setEnv == nullptr || g_coreRun == nullptr || g_coreLoadGame == nullptr
            || g_coreInit == nullptr || g_coreDeinit == nullptr) {
            err = "核心符号缺失";
            OH_LOG_ERROR(LOG_APP, "extract core %{public}s missing retro_* symbols", coreId.c_str());
            break;
        }

        // 3. 接线 + 初始化
        g_ctx = ExtractContext();
        g_ctx.systemDir = filesDir;
        g_ctx.saveDir = filesDir;
        g_setEnv(EnvCallback);
        g_setVideoRefresh(VideoRefreshCallback);
        g_setAudioSample(AudioSampleCallback);
        g_setAudioSampleBatch(AudioBatchCallback);
        g_setInputPoll(InputPollCallback);
        g_setInputState(InputStateCallback);
        g_coreInit();

        // 4. 加载 ROM（need_fullpath 核心传路径；否则读文件全量传内存）
        retro_system_info info {};
        g_coreGetSystemInfo(&info);
        retro_game_info gi {};
        std::vector<uint8_t> romData;
        gi.path = romPath.c_str();
        if (info.need_fullpath == 0) {
            std::ifstream file(romPath, std::ios::binary | std::ios::ate);
            if (!file.is_open()) {
                err = "ROM 文件读取失败";
                break;
            }
            const std::streamsize size = file.tellg();
            file.seekg(0, std::ios::beg);
            romData.resize(static_cast<size_t>(size));
            if (!file.read(reinterpret_cast<char*>(romData.data()), size)) {
                err = "ROM 文件读取失败";
                break;
            }
            gi.data = romData.data();
            gi.size = static_cast<size_t>(size);
        }
        if (!g_coreLoadGame(&gi)) {
            err = "核心无法加载该 ROM";
            OH_LOG_ERROR(LOG_APP, "extract load game failed: %{public}s", romPath.c_str());
            break;
        }

        // 5. 顺序跑 N 帧无输入模拟（画面通常落在标题/演示）
        for (int i = 0; i < frames; ++i) {
            g_coreRun();
        }
        if (g_ctx.rgba.empty() || g_ctx.width == 0 || g_ctx.height == 0) {
            err = "未捕获到游戏画面";
            break;
        }

        // 6. 末帧编码 PNG 写盘
        if (!WritePngFile(outPngPath, g_ctx.rgba, g_ctx.width, g_ctx.height)) {
            err = "封面文件写入失败";
            break;
        }
        OH_LOG_INFO(LOG_APP, "frame cover %{public}s saved %ux%u (%{public}d frames)",
            outPngPath.c_str(), g_ctx.width, g_ctx.height, frames);
        ok = true;

        // 7. 卸载对局与核心
        if (g_coreUnloadGame != nullptr) {
            g_coreUnloadGame();
        }
        g_coreDeinit();
        dlclose(g_coreLib);
        g_coreLib = nullptr;
    } while (false);

    // 异常路径兜底清理（正常路径已清理并置空）
    if (g_coreLib != nullptr) {
        if (g_coreUnloadGame != nullptr) {
            g_coreUnloadGame();
        }
        if (g_coreDeinit != nullptr) {
            g_coreDeinit();
        }
        dlclose(g_coreLib);
        g_coreLib = nullptr;
    }

    EmuHost::EndCoreBorrow();
    return ok;
}
