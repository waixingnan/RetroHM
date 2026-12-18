/*
 * libretro_host.h —— libretro 宿主核心头文件
 * 职责：声明 EmuHost 单例类，负责核心(.so)动态加载、libretro 回调接线、
 *       运行循环线程、SRAM/即时存档持久化，串联音频/视频渲染器。
 */
#ifndef LIBRETRO_HOST_H
#define LIBRETRO_HOST_H

#include <atomic>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "libretro.h"

class AudioRenderer;
class VideoRenderer;

/**
 * 核心描述信息：每个内置核心一条静态记录。
 * libName 是 HAP 内 libs/arm64-v8a 下的核心动态库文件名。
 */
struct CoreDescriptor {
    std::string id;         // 核心唯一标识（ArkTS 侧引用）
    std::string name;       // 展示名称（如 "Gambatte (GB/GBC)"）
    std::string libName;    // 核心动态库文件名（libgambatte_libretro.so）
    std::string extensions; // 支持的 ROM 扩展名，竖线分隔（"gb|gbc|dmg"）
};

/**
 * EmuHost —— libretro 宿主状态机。
 * 生命周期：init(目录) → loadCore(核心) → loadRom(ROM) → start/pause/resume → stop
 * 线程模型：NAPI 调用全部来自 JS 线程；retro_run 运行在独立 run 线程；
 *          音频回调在 OHAudio 内部线程；视频刷新在 run 线程内完成。
 */
class EmuHost {
public:
    // 获取全局单例（NAPI 桥接层与 XComponent 回调共用）
    static EmuHost& GetInstance();

    // 初始化持久化目录（filesDir），必须在 loadRom 之前调用一次
    bool Init(const std::string& filesDir);

    // 获取内置核心清单（静态注册，与 HAP 打包的 .so 一一对应）
    static const std::vector<CoreDescriptor>& GetCoreList();

    // 动态加载指定核心并完成 retro_init 初始化
    bool LoadCore(const std::string& coreId);

    // 卸载当前已加载的核心（帧提取器独占核心库前调用；未运行时有效，幂等）
    void UnloadCore();

    // 核心库借用互斥：帧提取器占用核心库期间阻止 LoadCore
    //（防止同库被二次 dlopen + retro_init 破坏核心全局状态）
    static bool TryBeginCoreBorrow();
    static void EndCoreBorrow();

    // 加载 ROM 文件到已初始化的核心；自动恢复 SRAM；返回 false 时 err 为原因
    bool LoadRom(const std::string& romPath, std::string& err);

    // 启动运行循环线程（幂等：已在运行则直接返回）
    void Start();
    // 停止运行线程并卸载对局（保留核心加载状态，flush SRAM）
    void Stop();
    // 暂停/恢复：暂停时 run 线程空转休眠，不调用 retro_run
    void Pause();
    void Resume();
    bool IsRunning() const { return running_.load(); }
    bool IsPaused() const { return paused_.load(); }

    // 设置手柄按键位掩码（RETRO_DEVICE_ID_JOYPAD_* 位序，ArkTS 触屏按键合成）
    void SetInput(uint16_t mask) { inputMask_ = mask; }

    // 设置画面显示参数（ArkTS setDisplay 转发）：scale 缩放倍数、
    // ratioMode 比例模式（0 等比 1 4:3 2 16:9 3 拉伸），实时生效
    void SetDisplay(double scale, int ratioMode);

    // 设置画面滤镜（ArkTS setScreenFilter 转发）：filterId 0 关闭 / 1 扫描线 /
    // 2 CRT / 3 点阵；intensity 强度（0.05-1.0），实时生效
    void SetScreenFilter(int filterId, double intensity);

    // 设置纹理过滤（ArkTS setTextureFilter 转发）：true 双线性平滑 / false 最近邻，
    // 下一帧生效（GPU 路径）
    void SetTextureFilter(bool linear);

    // 请求把下一帧画面保存为 PNG（存档快照），渲染线程完成后写入 path
    void CaptureFrame(const std::string& path);

    // 当前实测帧率（RunLoop 每秒统计窗口更新；未运行为 0，供 ArkTS 帧率显示轮询）
    double GetFps() const { return fps_.load(std::memory_order_relaxed); }

    // 即时存档/读档（slot 0-2）；存档写入 filesDir/states/<ROM 名>.slot<N>
    bool SaveState(int slot, std::string& err);
    bool LoadState(int slot, std::string& err);

    // 释放全部资源（模块卸载时调用）：停线程、卸核心、销毁渲染器
    void Shutdown();

    // XComponent surface 回调转发（由 napi_bridge 调用）；
    // surfaceWidth/Height 为 XComponent 像素尺寸（0 表示未知）
    void OnSurfaceCreated(void* window, uint64_t surfaceWidth, uint64_t surfaceHeight);
    void OnSurfaceChanged(void* window, uint64_t surfaceWidth, uint64_t surfaceHeight);
    void OnSurfaceDestroyed();

    // 当前加载的核心 id（未加载返回空串）
    const std::string& GetCoreId() const { return coreId_; }

private:
    EmuHost() = default;
    ~EmuHost() = default;
    EmuHost(const EmuHost&) = delete;
    EmuHost& operator=(const EmuHost&) = delete;

    // ---- libretro 标准回调（C 函数，通过 userdata 取回宿主指针） ----
    static bool EnvCallback(unsigned cmd, void* data);
    // 核心日志回调（GET_LOG_INTERFACE）：输出 hilog，并缓存最近一条 ERROR
    // 供 LoadRom 失败时把核心给出的具体原因拼进错误文案
    static void LogPrintfCallback(enum retro_log_level level, const char* fmt, ...);
    static void VideoRefreshCallback(const void* data, unsigned width, unsigned height, size_t pitch);
    static void AudioSampleCallback(int16_t left, int16_t right);
    static size_t AudioBatchCallback(const int16_t* data, size_t frames);
    static void InputPollCallback(void);
    static int16_t InputStateCallback(unsigned port, unsigned device, unsigned index, unsigned id);

    // retro_run 线程主体：循环驱动核心，音频缓冲自然形成音画同步节流
    void RunLoop();

    // 将核心 SRAM 持久化到磁盘（stop/saveState 前调用，防丢档）
    void FlushSram();
    // 拼接存档文件绝对路径
    std::string StatePath(int slot) const;
    std::string SramPath() const;

    // ---- 动态库符号表：libretro 核心 API 指针 ----
    void* coreLib_ = nullptr; // dlopen 句柄
    std::string coreId_;
    std::string romPath_;   // 当前 ROM 绝对路径
    std::string filesDir_;  // 应用沙箱 files 目录（存档根目录）
    bool coreInited_ = false; // retro_init 是否已执行（保证 retro_deinit 配对）

    void (*setEnv_)(retro_environment_t) = nullptr;
    void (*setVideoRefresh_)(retro_video_refresh_t) = nullptr;
    void (*setAudioSample_)(retro_audio_sample_t) = nullptr;
    void (*setAudioSampleBatch_)(retro_audio_sample_batch_t) = nullptr;
    void (*setInputPoll_)(retro_input_poll_t) = nullptr;
    void (*setInputState_)(retro_input_state_t) = nullptr;
    void (*coreInit_)() = nullptr;
    void (*coreDeinit_)() = nullptr;
    void (*coreRun_)() = nullptr;
    void (*coreReset_)() = nullptr;
    bool (*coreLoadGame_)(const retro_game_info*) = nullptr;
    void (*coreUnloadGame_)() = nullptr;
    void (*coreGetSystemInfo_)(retro_system_info*) = nullptr;
    void (*coreGetSystemAvInfo_)(retro_system_av_info*) = nullptr;
    void* (*coreGetMemoryData_)(unsigned) = nullptr;
    size_t (*coreGetMemorySize_)(unsigned) = nullptr;
    size_t (*coreSerializeSize_)() = nullptr;
    bool (*coreSerialize_)(void*, size_t) = nullptr;
    bool (*coreUnserialize_)(const void*, size_t) = nullptr;

    // ---- 运行时状态 ----
    std::thread runThread_;              // retro_run 线程
    std::atomic<bool> running_{ false }; // 线程存活标志
    std::atomic<bool> paused_{ false };  // 暂停标志
    std::atomic<uint16_t> inputMask_{ 0 }; // 手柄按键位掩码
    std::mutex coreMutex_; // 保护 loadCore/loadRom/stop 与 run 线程的互斥

    // 保护「retro_run 执行」与「存档/读档」：旧实现用固定 50ms 睡眠等待
    // 运行线程静止，遇到卡顿帧会与核心并发访问而崩溃；改用真互斥后，
    // 存档最多等当前一帧跑完。
    std::mutex runMutex_;

    enum retro_pixel_format pixelFormat_ = RETRO_PIXEL_FORMAT_0RGB1555; // 核心协商的像素格式
    std::string systemDir_; // environment GET_SYSTEM_DIRECTORY 返回值（filesDir）
    std::string saveDir_;   // environment GET_SAVE_DIRECTORY 返回值（filesDir）

    // 核心日志最近一条 ERROR（logMutex_ 保护：日志可能来自 run 线程）
    std::mutex logMutex_;
    std::string lastCoreError_;

    // 视频渲染耗时诊断：RenderFrame 累计纳秒与帧数（每秒 perf 日志清零）
    std::atomic<uint64_t> videoNs_{ 0 };
    std::atomic<uint64_t> videoFrames_{ 0 };

    // 实测模拟帧率（RunLoop 每秒统计窗口更新；GetFps 供 ArkTS 轮询显示）
    std::atomic<double> fps_{ 0.0 };

    // 核心声明的目标帧率（LoadRom 时从 av_info 读取，600 缺省），
    // RunLoop 用它做时间驱动节流
    double coreFps_ = 60.0;

    // 核心声明的音频采样率（LoadRom 时从 av_info 读取），
    // 用于识别核心回调的 frames 单位（样本数 vs 采样帧数）
    double audioRate_ = 48000.0;

    // 核心累计推入的音频帧数（诊断：用于计算每视频帧的音频产出量）
    std::atomic<uint64_t> audioPushed_{ 0 };

    // 音频源速率探测：核心实际输出率可能与 av_info 声明不符（mGBA 的 GBA
    // 路径实测为 2 倍）。取探测窗口内的峰值判断（启动初期个别帧样本偏少，
    // 用平均值会被拉偏），锁定后不再改变，避免音调跳变。
    bool audioRateLocked_ = false;
    size_t audioRateProbeMax_ = 0;
    uint32_t audioRateProbeCount_ = 0;

    // 核心库借用标志（帧提取器独占核心库期间为 true，阻止 LoadCore）
    static std::atomic<bool> coreBorrowed_;

    // 渲染器（惰性创建，Shutdown 时销毁）
    AudioRenderer* audio_ = nullptr;
    VideoRenderer* video_ = nullptr;
};

#endif // LIBRETRO_HOST_H
