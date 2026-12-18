/*
 * libretro_host.cpp —— libretro 宿主核心实现
 * 说明：
 *  - 核心 .so 从 HAP libs 目录按 soname dlopen（应用 lib 目录在默认搜索路径内）；
 *  - environment 回调实现最小可用集：像素格式协商、系统/存档目录、位掩码输入、
 *    核心选项全部回退默认值（GET_VARIABLE 返回 false 即用核心内置默认）；
 *  - 音频节流：retro_run 内音频写入环形缓冲，缓冲满则阻塞，形成音频时钟；
 *  - SRAM（电池存档）在 loadRom 时恢复、stop/saveState 时落盘；
 *  - 3 个即时存档槽持久化在 files/states 下，retro_serialize 全量快照。
 */

#include "libretro_host.h"

#include <dlfcn.h>
#include <sys/stat.h>

#include <algorithm>
#include <chrono>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <fstream>

// hilog 域与标签：必须在包含 <hilog/log.h> 之前定义为宏
#define LOG_DOMAIN 0x0001
#define LOG_TAG "RetroHM.Host"
#include <hilog/log.h>

#include "audio_renderer.h"
#include "video_renderer.h"

// libretro.h 已定义 RETRO_DEVICE_ID_JOYPAD_MASK 宏（位掩码输入查询 id），直接使用
// SRAM/即时存档子目录
static const char* SRAM_DIR = "/sram";
static const char* STATE_DIR = "/states";

EmuHost& EmuHost::GetInstance()
{
    // C++11 起静态局部变量初始化线程安全，天然单例
    static EmuHost instance;
    return instance;
}

const std::vector<CoreDescriptor>& EmuHost::GetCoreList()
{
    // 静态注册的内置核心表：与 CMake 目标名 / 扩展名映射一一对应
    static const std::vector<CoreDescriptor> cores = {
        { "gambatte", "Gambatte (GB/GBC)", "libgambatte_libretro.so", "gb|gbc|dmg|sgb" },
        { "fceumm", "FCEUmm (FC/NES)", "libfceumm_libretro.so", "nes|fds|unf|unif|qd" },
        { "mgba", "mGBA (GBA)", "mgba_libretro.so", "gba" },
    };
    return cores;
}

bool EmuHost::Init(const std::string& filesDir)
{
    if (filesDir.empty()) {
        return false;
    }
    filesDir_ = filesDir;
    systemDir_ = filesDir;  // GET_SYSTEM_DIRECTORY：系统目录与 files 相同
    saveDir_ = filesDir;    // GET_SAVE_DIRECTORY：存档目录与 files 相同

    // 建立存档子目录（已存在则忽略错误）
    mkdir((filesDir_ + SRAM_DIR).c_str(), 0755);
    mkdir((filesDir_ + STATE_DIR).c_str(), 0755);

    // 渲染器随宿主创建，Shutdown 时销毁
    if (audio_ == nullptr) {
        audio_ = new AudioRenderer();
    }
    if (video_ == nullptr) {
        video_ = new VideoRenderer();
    }
    OH_LOG_INFO(LOG_APP, "host init at %{public}s", filesDir_.c_str());
    return true;
}

// 从路径提取文件名（不含目录），用于存档文件命名
static std::string BaseName(const std::string& path)
{
    const size_t slash = path.find_last_of('/');
    std::string name = (slash == std::string::npos) ? path : path.substr(slash + 1);
    const size_t dot = name.find_last_of('.');
    return (dot == std::string::npos) ? name : name.substr(0, dot);
}

bool EmuHost::LoadCore(const std::string& coreId)
{
    // 帧提取器正在占用核心库（同库二次 retro_init 会破坏核心全局状态）
    if (coreBorrowed_.load()) {
        OH_LOG_ERROR(LOG_APP, "core library busy (frame extracting)");
        return false;
    }
    std::lock_guard<std::mutex> lock(coreMutex_);

    // 重复加载同一核心：直接成功（幂等）
    if (coreLib_ != nullptr && coreId_ == coreId) {
        return true;
    }
    // 已加载其他核心：先释放旧核心
    if (coreLib_ != nullptr) {
        if (coreInited_) {
            coreDeinit_();
        }
        dlclose(coreLib_);
        coreLib_ = nullptr;
        coreInited_ = false;
        coreId_.clear();
    }

    // 查表找到目标核心描述
    const CoreDescriptor* desc = nullptr;
    for (const auto& c : GetCoreList()) {
        if (c.id == coreId) {
            desc = &c;
            break;
        }
    }
    if (desc == nullptr) {
        OH_LOG_ERROR(LOG_APP, "unknown core id %{public}s", coreId.c_str());
        return false;
    }

    // dlopen 核心库（HAP 内置，按 soname 加载）
    coreLib_ = dlopen(desc->libName.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (coreLib_ == nullptr) {
        OH_LOG_ERROR(LOG_APP, "dlopen %{public}s failed: %{public}s", desc->libName.c_str(), dlerror());
        return false;
    }

    // 一次性解析全部 libretro 符号（任一缺失即视为无效核心）
    auto sym = [this](const char* name) -> void* { return dlsym(coreLib_, name); };
    setEnv_ = reinterpret_cast<void (*)(retro_environment_t)>(sym("retro_set_environment"));
    setVideoRefresh_ = reinterpret_cast<void (*)(retro_video_refresh_t)>(sym("retro_set_video_refresh"));
    setAudioSample_ = reinterpret_cast<void (*)(retro_audio_sample_t)>(sym("retro_set_audio_sample"));
    setAudioSampleBatch_ =
        reinterpret_cast<void (*)(retro_audio_sample_batch_t)>(sym("retro_set_audio_sample_batch"));
    setInputPoll_ = reinterpret_cast<void (*)(retro_input_poll_t)>(sym("retro_set_input_poll"));
    setInputState_ = reinterpret_cast<void (*)(retro_input_state_t)>(sym("retro_set_input_state"));
    coreInit_ = reinterpret_cast<void (*)()>(sym("retro_init"));
    coreDeinit_ = reinterpret_cast<void (*)()>(sym("retro_deinit"));
    coreRun_ = reinterpret_cast<void (*)()>(sym("retro_run"));
    coreReset_ = reinterpret_cast<void (*)()>(sym("retro_reset"));
    coreLoadGame_ = reinterpret_cast<bool (*)(const retro_game_info*)>(sym("retro_load_game"));
    coreUnloadGame_ = reinterpret_cast<void (*)()>(sym("retro_unload_game"));
    coreGetSystemInfo_ = reinterpret_cast<void (*)(retro_system_info*)>(sym("retro_get_system_info"));
    coreGetSystemAvInfo_ = reinterpret_cast<void (*)(retro_system_av_info*)>(sym("retro_get_system_av_info"));
    coreGetMemoryData_ = reinterpret_cast<void* (*)(unsigned)>(sym("retro_get_memory_data"));
    coreGetMemorySize_ = reinterpret_cast<size_t (*)(unsigned)>(sym("retro_get_memory_size"));
    coreSerializeSize_ = reinterpret_cast<size_t (*)()>(sym("retro_serialize_size"));
    coreSerialize_ = reinterpret_cast<bool (*)(void*, size_t)>(sym("retro_serialize"));
    coreUnserialize_ = reinterpret_cast<bool (*)(const void*, size_t)>(sym("retro_unserialize"));
    if (setEnv_ == nullptr || coreRun_ == nullptr || coreLoadGame_ == nullptr) {
        OH_LOG_ERROR(LOG_APP, "core %{public}s missing required retro_* symbols", coreId.c_str());
        dlclose(coreLib_);
        coreLib_ = nullptr;
        return false;
    }

    // 接线：注册 environment/视频/音频/输入回调，随后 retro_init
    setEnv_(EnvCallback);
    setVideoRefresh_(VideoRefreshCallback);
    setAudioSample_(AudioSampleCallback);
    setAudioSampleBatch_(AudioBatchCallback);
    setInputPoll_(InputPollCallback);
    setInputState_(InputStateCallback);
    coreInit_();
    coreInited_ = true;

    // 打印核心自我描述，便于诊断
    retro_system_info info {};
    coreGetSystemInfo_(&info);
    OH_LOG_INFO(LOG_APP, "core loaded: %{public}s %{public}s", info.library_name ? info.library_name : "?",
        info.library_version ? info.library_version : "?");

    coreId_ = coreId;
    return true;
}

bool EmuHost::LoadRom(const std::string& romPath, std::string& err)
{
    std::lock_guard<std::mutex> lock(coreMutex_);
    err.clear();
    // 清空上一局的错误缓存，确保失败原因只来自本次加载
    {
        std::lock_guard<std::mutex> logLock(logMutex_);
        lastCoreError_.clear();
    }

    if (coreLib_ == nullptr) {
        err = "核心未加载";
        return false;
    }
    if (audio_ == nullptr || video_ == nullptr) {
        err = "宿主未初始化（请先调用 init）";
        return false;
    }
    // 二进制读入整个 ROM（GB/MD 最大 32MB + 头部，量级可接受）
    std::ifstream file(romPath, std::ios::binary | std::ios::ate);
    if (!file.is_open()) {
        err = "无法打开 ROM 文件";
        return false;
    }
    const std::streamsize size = file.tellg();
    file.seekg(0, std::ios::beg);
    std::vector<char> romData(static_cast<size_t>(size));
    if (size > 0 && !file.read(romData.data(), size)) {
        err = "ROM 读取失败";
        return false;
    }
    file.close();

    // 停掉旧对局（若在运行）再加载新 ROM
    if (running_.load()) {
        running_.store(false);
        if (runThread_.joinable()) {
            runThread_.join();
        }
        coreUnloadGame_();
        audio_->Stop();
    }

    // 交给核心加载；需要全量数据的核心直接读内存（need_fullpath=false 路径）
    retro_game_info gameInfo {};
    gameInfo.path = romPath.c_str();
    gameInfo.size = static_cast<size_t>(size);
    if (size > 0) {
        gameInfo.data = romData.data();
    }
    if (!coreLoadGame_(&gameInfo)) {
        err = "核心加载 ROM 失败（文件损坏或格式不匹配）";
        // 拼接核心给出的具体拒绝原因（如 "Wrong data-format, corrupt or unsupported ROM"）
        std::string reason;
        {
            std::lock_guard<std::mutex> logLock(logMutex_);
            reason = lastCoreError_;
        }
        if (!reason.empty()) {
            err += "：" + reason;
        }
        return false;
    }
    romPath_ = romPath;

    // 恢复 SRAM（电池存档）：核心暴露 SAVE_RAM 内存且磁盘有档则回填
    void* sram = coreGetMemoryData_ != nullptr ? coreGetMemoryData_(RETRO_MEMORY_SAVE_RAM) : nullptr;
    size_t sramSize = coreGetMemorySize_ != nullptr ? coreGetMemorySize_(RETRO_MEMORY_SAVE_RAM) : 0;
    if (sram != nullptr && sramSize > 0) {
        std::ifstream sramFile(SramPath(), std::ios::binary);
        if (sramFile.is_open()) {
            sramFile.read(static_cast<char*>(sram), static_cast<std::streamsize>(sramSize));
            OH_LOG_INFO(LOG_APP, "sram restored (%{public}zu bytes)", sramSize);
        }
    }

    // 读取 AV 信息并启动音频流（双声道 S16LE，缓冲 80ms）
    retro_system_av_info avInfo {};
    coreGetSystemAvInfo_(&avInfo);
    const int32_t sampleRate = static_cast<int32_t>(avInfo.timing.sample_rate);
    // 保存核心目标帧率：RunLoop 以它为时间基准，音频水位只做漂移校正
    if (avInfo.timing.fps >= 1.0 && avInfo.timing.fps <= 1000.0) {
        coreFps_ = avInfo.timing.fps;
    }
    if (sampleRate > 0) {
        audioRate_ = static_cast<double>(sampleRate);
    }
    // 新对局：重置音频源速率探测（不同核心的实际输出率可能不同）
    audioRateLocked_ = false;
    audioRateProbeMax_ = 0;
    audioRateProbeCount_ = 0;
    if (sampleRate > 0 && !audio_->Start(sampleRate, 2, 80)) {
        OH_LOG_WARN(LOG_APP, "audio start failed, run without audio pacing");
    }

    OH_LOG_INFO(LOG_APP, "rom loaded: %{public}s (%{public}d x %{public}d @ %{public}.2f fps, audio %{public}d Hz)",
        romPath.c_str(), avInfo.geometry.base_width, avInfo.geometry.base_height,
        avInfo.timing.fps, sampleRate);
    return true;
}

void EmuHost::Start()
{
    if (running_.load()) {
        return; // 已在运行：幂等
    }
    // 防御：旧线程若因异常路径未 join，直接赋值 std::thread 会触发 terminate
    if (runThread_.joinable()) {
        runThread_.join();
    }
    running_.store(true);
    paused_.store(false);
    audio_->SetDiscard(false);
    runThread_ = std::thread(&EmuHost::RunLoop, this);
}

void EmuHost::Stop()
{
    // 幂等：页面退出会经 exitGame 与 aboutToDisappear 各调一次 stop，
    // 第二次时模拟已停止、对局已卸载，直接返回避免重复访问核心资源
    if (!running_.load() && romPath_.empty() && !runThread_.joinable()) {
        return;
    }
    // 顺序很关键：先置停止标志 + 音频丢弃模式（避免运行线程阻塞在音频缓冲），
    // 再 join 线程，最后落盘 SRAM 并停音频。
    running_.store(false);
    audio_->SetDiscard(true);
    if (runThread_.joinable()) {
        runThread_.join();
    }
    // 线程已停：实测帧率清零，避免 ArkTS 侧轮询到停局前的旧值
    fps_.store(0.0, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lock(coreMutex_);
    FlushSram();
    audio_->Stop();
    if (coreLib_ != nullptr && coreInited_ && !romPath_.empty()) {
        coreUnloadGame_();
        romPath_.clear();
    }
}

void EmuHost::Pause()
{
    if (!running_.load()) {
        return;
    }
    paused_.store(true);
    // 暂停：丢弃新音频并清空缓冲（恢复后不会有旧声音残留）
    audio_->SetDiscard(true);
    audio_->Reset();
}

void EmuHost::Resume()
{
    if (!running_.load()) {
        return;
    }
    audio_->Reset();
    audio_->SetDiscard(false);
    paused_.store(false);
}

void EmuHost::SetDisplay(double scale, int ratioMode)
{
    // 转发给视频渲染器（原子量写入，下一帧生效）；渲染器负责夹紧非法值
    if (video_ != nullptr) {
        video_->SetDisplayParams(scale, ratioMode);
    }
}

void EmuHost::SetScreenFilter(int filterId, double intensity)
{
    // 转发给视频渲染器（原子量写入，下一帧生效）；渲染器负责夹紧非法值
    if (video_ != nullptr) {
        video_->SetScreenFilter(filterId, intensity);
    }
}

void EmuHost::SetTextureFilter(bool linear)
{
    // 转发给视频渲染器（原子量写入，渲染线程下一帧落地）
    if (video_ != nullptr) {
        video_->SetTextureFilter(linear);
    }
}

void EmuHost::CaptureFrame(const std::string& path)
{
    // 截图由渲染线程在下一帧完成（GPU：glReadPixels；CPU：本地帧缓冲）
    if (video_ != nullptr) {
        video_->RequestCapture(path);
    }
}

void EmuHost::RunLoop()
{
    // 帧时序策略：以核心声明的 fps 做时间驱动，音频缓冲水位只做慢速漂移校正。
    // 旧实现「缓冲高水位 + 2ms 轮询等待」在 OHOS 上会把等待放大数倍
    //（实测 60fps 的 GBA 被压到 30fps），因此改为按时间戳推进：
    // 每帧推进一步，只有水位异常时才提前或推迟。
    using Clock = std::chrono::steady_clock;
    const double frameSec = 1.0 / (coreFps_ > 1.0 ? coreFps_ : 60.0);
    const auto frameStep = std::chrono::duration_cast<Clock::duration>(
        std::chrono::duration<double>(frameSec));

    // 安全兜底：核心长时间不产音频时按 ~2ms/帧限速，避免空转烧 CPU
    uint32_t framesSinceAudio = 0;
    // 每秒性能统计（诊断卡顿用）：帧数 / 帧耗时累计 / 上次欠载与回调计数
    uint32_t statFrames = 0;
    double statRunMs = 0.0;
    auto statBegin = Clock::now();
    size_t lastUnderruns = audio_->Underruns();
    size_t lastCallbacks = audio_->Callbacks();
    uint64_t lastVideoFrames = videoFrames_.load();
    uint64_t lastVideoNs = videoNs_.load();
    uint64_t lastAudioPushed = audioPushed_.load();
    size_t lastDropped = audio_->Dropped();

    // 水位阈值：高水位表示模拟超前（跳过等待加快消费），
    // 低水位表示模拟落后（追加等待避免持续欠载爆音）
    const size_t capacityFrames = audio_->CapacityFrames();
    const size_t highWater = capacityFrames * 3 / 4;
    const size_t lowWater = capacityFrames / 5;

    auto nextFrame = Clock::now();
    while (running_.load()) {
        if (paused_.load()) {
            // 暂停：不推进模拟，轻量休眠等待恢复
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
            nextFrame = Clock::now();
            continue;
        }

        const auto runBegin = Clock::now();
        {
            // 与存档/读档互斥：保证序列化核心状态时不会并发执行 retro_run
            std::lock_guard<std::mutex> runLock(runMutex_);
            coreRun_(); // 音频回调内缓冲写满会阻塞，作为最后的背压保护
        }
        const auto runEnd = Clock::now();

        const size_t usedAfter = audio_->BufferedFrames();
        // 时间驱动为基准，水位只做半帧级微调：
        // 水位高 = 音频积压 = 模拟偏快，多等半帧；
        // 水位低 = 音频不足 = 模拟偏慢，少等半帧。
        // 注意不能因为水位高就完全不等待 —— 那会让核心全速空转（实测 240fps），
        // 游戏变成倍速播放。
        nextFrame += frameStep;
        if (usedAfter > highWater) {
            nextFrame += frameStep / 2;
        } else if (usedAfter < lowWater) {
            nextFrame -= frameStep / 2;
        }
        // 落后超过 200ms 时重置基准，避免追帧雪崩
        if (Clock::now() - nextFrame > std::chrono::milliseconds(200)) {
            nextFrame = Clock::now();
        }

        // 精确等待：剩余时间先粗睡，最后一毫秒自旋补齐，
        // 避免 sleep 精度损失在 60fps 下逐帧累积
        const auto remain = nextFrame - Clock::now();
        if (remain > std::chrono::milliseconds(2)) {
            std::this_thread::sleep_for(remain - std::chrono::milliseconds(1));
        }
        while (Clock::now() < nextFrame && running_.load()) {
        }

        if (usedAfter > 0) {
            framesSinceAudio = 0; // 本帧产生了音频
        } else if (++framesSinceAudio > 60) {
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
        }

        // 每秒输出一次运行统计：实际模拟帧率、单帧平均耗时、音频欠载增量、当前缓冲水位
        ++statFrames;
        statRunMs += std::chrono::duration<double, std::milli>(runEnd - runBegin).count();
        const auto statElapsed = Clock::now() - statBegin;
        if (statElapsed >= std::chrono::seconds(1)) {
            const double sec = std::chrono::duration<double>(statElapsed).count();
            // 实测帧率：供 ArkTS getFps 轮询显示（暂停/欠载时自然降为低值）
            fps_.store(static_cast<double>(statFrames) / sec, std::memory_order_relaxed);
            const size_t underruns = audio_->Underruns();
            // 视频渲染耗时：区间内 RenderFrame 平均耗时（无帧则 0）
            const uint64_t videoFrames = videoFrames_.load(std::memory_order_relaxed);
            const uint64_t videoNs = videoNs_.load(std::memory_order_relaxed);
            const double videoMsPerFrame = videoFrames > lastVideoFrames
                ? static_cast<double>(videoNs - lastVideoNs) / 1e6
                    / static_cast<double>(videoFrames - lastVideoFrames)
                : 0.0;
            // 每秒一条性能统计：debug 级别即可（需要时临时调回 INFO）
            OH_LOG_DEBUG(LOG_APP,
                "perf: %{public}u fps, run %{public}.2f ms/f, video %{public}.2f ms/f, "
                "cb %{public}zu/s, underrun +%{public}zu, drop +%{public}zu, buffered %{public}zu, "
                "apush %{public}llu/s (%{public}.0f/frame)",
                static_cast<unsigned>(statFrames / sec), statRunMs / statFrames,
                videoMsPerFrame, static_cast<size_t>(
                    (audio_->Callbacks() - lastCallbacks) / sec),
                underruns - lastUnderruns, audio_->Dropped() - lastDropped, usedAfter,
                static_cast<unsigned long long>(
                    static_cast<double>(audioPushed_.load() - lastAudioPushed) / sec),
                static_cast<double>(audioPushed_.load() - lastAudioPushed)
                    / static_cast<double>(statFrames > 0 ? statFrames : 1));
            lastAudioPushed = audioPushed_.load();
            lastDropped = audio_->Dropped();
            statFrames = 0;
            statRunMs = 0.0;
            lastUnderruns = underruns;
            lastCallbacks = audio_->Callbacks();
            lastVideoFrames = videoFrames;
            lastVideoNs = videoNs;
            statBegin = Clock::now();
        }
    }
    // 线程退出前释放 EGL 资源：context 绑定在本线程，跨线程释放会失效
    if (video_ != nullptr) {
        video_->ReleaseGl();
    }
}

void EmuHost::UnloadCore()
{
    // 帧提取器独占核心库前调用：运行中不允许卸载（由调用方保证未运行）
    if (running_.load()) {
        return;
    }
    std::lock_guard<std::mutex> lock(coreMutex_);
    if (coreLib_ == nullptr) {
        return;
    }
    if (coreInited_) {
        coreDeinit_();
        coreInited_ = false;
    }
    dlclose(coreLib_);
    coreLib_ = nullptr;
    coreId_.clear();
    romPath_.clear();
    OH_LOG_INFO(LOG_APP, "host core unloaded for frame extraction");
}

std::atomic<bool> EmuHost::coreBorrowed_{ false };

bool EmuHost::TryBeginCoreBorrow()
{
    bool expected = false;
    return coreBorrowed_.compare_exchange_strong(expected, true);
}

void EmuHost::EndCoreBorrow()
{
    coreBorrowed_.store(false);
}

void EmuHost::FlushSram()
{
    // 把核心暴露的 SAVE_RAM 内存整块写盘（stop/存档时调用，防丢档）。
    // 必须先判断对局是否已卸载：coreUnloadGame_ 之后核心内部的存档指针
    // 已失效，此时调用 retro_get_memory_size 会 SIGSEGV（页面退出时
    // exitGame 与 aboutToDisappear 会各调一次 stop）。
    if (coreLib_ == nullptr || coreGetMemoryData_ == nullptr
        || coreGetMemorySize_ == nullptr || romPath_.empty()) {
        return;
    }
    void* sram = coreGetMemoryData_(RETRO_MEMORY_SAVE_RAM);
    const size_t size = coreGetMemorySize_(RETRO_MEMORY_SAVE_RAM);
    if (sram == nullptr || size == 0) {
        return;
    }
    std::ofstream file(SramPath(), std::ios::binary | std::ios::trunc);
    if (file.is_open()) {
        file.write(static_cast<const char*>(sram), static_cast<std::streamsize>(size));
    }
}

std::string EmuHost::SramPath() const
{
    return filesDir_ + SRAM_DIR + "/" + BaseName(romPath_) + ".srm";
}

std::string EmuHost::StatePath(int slot) const
{
    return filesDir_ + STATE_DIR + "/" + BaseName(romPath_) + ".slot" + std::to_string(slot);
}

bool EmuHost::SaveState(int slot, std::string& err)
{
    // 序列化必须在核心静止时进行：暂停运行线程，并与 runMutex_ 互斥，
    // 确保当前 retro_run 已经退出后再操作核心内存。
    const bool wasPaused = paused_.load();
    paused_.store(true);
    bool ok = false;
    {
        std::lock_guard<std::mutex> runLock(runMutex_);
        std::lock_guard<std::mutex> lock(coreMutex_);
        err.clear();
        if (coreLib_ == nullptr || coreSerializeSize_ == nullptr || coreSerialize_ == nullptr
            || romPath_.empty()) {
            err = "没有正在运行的游戏";
        } else {
            // 核心自报快照大小，全量序列化后整块写盘
            const size_t size = coreSerializeSize_();
            if (size == 0) {
                err = "核心不支持即时存档";
            } else {
                std::vector<char> buffer(size);
                if (!coreSerialize_(buffer.data(), size)) {
                    err = "序列化失败";
                } else {
                    std::ofstream file(StatePath(slot), std::ios::binary | std::ios::trunc);
                    if (!file.is_open()) {
                        err = "存档文件创建失败";
                    } else {
                        file.write(buffer.data(), static_cast<std::streamsize>(size));
                        FlushSram(); // 顺手落盘 SRAM，双保险
                        ok = true;
                        OH_LOG_INFO(LOG_APP, "state saved slot %{public}d (%{public}zu bytes)", slot, size);
                    }
                }
            }
        }
    }
    paused_.store(wasPaused); // 恢复原运行状态
    return ok;
}

bool EmuHost::LoadState(int slot, std::string& err)
{
    // 读档同样要求核心静止：与 runMutex_ 互斥，等当前帧跑完再反序列化
    const bool wasPaused = paused_.load();
    paused_.store(true);
    bool ok = false;
    {
        std::lock_guard<std::mutex> runLock(runMutex_);
        std::lock_guard<std::mutex> lock(coreMutex_);
        err.clear();
        if (coreLib_ == nullptr || coreUnserialize_ == nullptr || romPath_.empty()) {
            err = "没有正在运行的游戏";
        } else {
            std::ifstream file(StatePath(slot), std::ios::binary | std::ios::ate);
            if (!file.is_open()) {
                err = "存档槽为空";
            } else {
                const std::streamsize size = file.tellg();
                file.seekg(0, std::ios::beg);
                std::vector<char> buffer(static_cast<size_t>(size));
                if (!file.read(buffer.data(), size)) {
                    err = "存档读取失败";
                } else if (!coreUnserialize_(buffer.data(), static_cast<size_t>(size))) {
                    err = "读档失败（版本不兼容？）";
                } else {
                    // 读档后旧音频已过期，清空缓冲避免爆音
                    audio_->Reset();
                    ok = true;
                    OH_LOG_INFO(LOG_APP, "state loaded slot %{public}d", slot);
                }
            }
        }
    }
    paused_.store(wasPaused); // 恢复原运行状态
    return ok;
}

void EmuHost::Shutdown()
{
    Stop();
    std::lock_guard<std::mutex> lock(coreMutex_);
    if (coreLib_ != nullptr) {
        if (coreInited_) {
            coreDeinit_();
            coreInited_ = false;
        }
        dlclose(coreLib_);
        coreLib_ = nullptr;
        coreId_.clear();
    }
    delete audio_;
    audio_ = nullptr;
    delete video_;
    video_ = nullptr;
}

void EmuHost::OnSurfaceCreated(void* window, uint64_t surfaceWidth, uint64_t surfaceHeight)
{
    // XComponent surface 就绪：绑定渲染窗口并记录像素尺寸（驱动缩放与居中）
    video_->SetWindow(window, surfaceWidth, surfaceHeight);
}

void EmuHost::OnSurfaceChanged(void* window, uint64_t surfaceWidth, uint64_t surfaceHeight)
{
    video_->UpdateSurfaceSize(surfaceWidth, surfaceHeight);
}

void EmuHost::OnSurfaceDestroyed()
{
    video_->DestroyWindow();
}

// ---------------------------------------------------------------------------
// libretro C 回调实现（静态函数，经单例取回宿主状态）
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// 核心日志回调：格式化后输出 hilog；ERROR 级别额外缓存，
// 供 LoadRom 失败时把核心的具体拒绝原因拼进用户可见的错误文案。
void EmuHost::LogPrintfCallback(enum retro_log_level level, const char* fmt, ...)
{
    if (fmt == nullptr) {
        return;
    }
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    buf[sizeof(buf) - 1] = '\0';
    // 核心消息不作为 hilog 格式串，避免 %s 等占位符注入
    switch (level) {
        case RETRO_LOG_ERROR:
            OH_LOG_ERROR(LOG_APP, "core: %{public}s", buf);
            break;
        case RETRO_LOG_WARN:
            OH_LOG_WARN(LOG_APP, "core: %{public}s", buf);
            break;
        case RETRO_LOG_DEBUG:
            OH_LOG_DEBUG(LOG_APP, "core: %{public}s", buf);
            break;
        default:
            // 核心 INFO 级别（如 mGBA 的逐帧 DMA 打印）量极大，降为 DEBUG
            // 避免刷屏：它既会挤掉 hilog 缓冲区里的性能日志，也带来每帧三次
            // 同步写日志的开销。需要排查核心行为时再临时调回 INFO。
            OH_LOG_DEBUG(LOG_APP, "core: %{public}s", buf);
            break;
    }
    if (level != RETRO_LOG_ERROR) {
        return;
    }
    std::string msg(buf);
    // 去掉尾部换行，避免错误文案多出空行
    while (!msg.empty() && (msg.back() == '\n' || msg.back() == '\r')) {
        msg.pop_back();
    }
    EmuHost& host = GetInstance();
    std::lock_guard<std::mutex> lock(host.logMutex_);
    host.lastCoreError_ = msg;
}

bool EmuHost::EnvCallback(unsigned cmd, void* data)
{
    EmuHost& host = GetInstance();
    switch (cmd) {
        // 是否裁剪过扫描：不裁剪，按核心原始输出整帧显示
        case RETRO_ENVIRONMENT_GET_OVERSCAN:
            return false;
        // 支持重复帧（data 为 null 的 video_refresh）
        case RETRO_ENVIRONMENT_GET_CAN_DUPE:
            if (data == nullptr) {
                return false;
            }
            *(static_cast<bool*>(data)) = true;
            return true;
        // 像素格式协商：校验合法后记录，供视频转换使用
        // 注意枚举顺序：0RGB1555(0) < XRGB8888(1) < RGB565(2)，
        // 上限是 RGB565 而非 XRGB8888；渲染层三种格式均已支持
        case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
            if (data == nullptr) {
                return false;
            }
            const auto fmt = *static_cast<enum retro_pixel_format*>(data);
            if (fmt > RETRO_PIXEL_FORMAT_RGB565) {
                return false;
            }
            host.pixelFormat_ = fmt;
            return true;
        }
        // 核心日志接口：接入 hilog，并缓存最近一条 ERROR 供启动失败提示
        case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
            if (data == nullptr) {
                return false;
            }
            (static_cast<struct retro_log_callback*>(data))->log = &EmuHost::LogPrintfCallback;
            return true;
        // 系统/存档目录：都指向应用 files 沙箱
        case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
            if (data == nullptr) {
                return false;
            }
            *(static_cast<const char**>(data)) = host.systemDir_.c_str();
            return true;
        case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
            if (data == nullptr) {
                return false;
            }
            *(static_cast<const char**>(data)) = host.saveDir_.c_str();
            return true;
        // 核心选项 v2 版本号：返回 0 让核心回退到旧式 SET_VARIABLES
        case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
            if (data == nullptr) {
                return false;
            }
            *(static_cast<unsigned*>(data)) = 0;
            return true;
        // 接受核心选项/变量声明但不存储：GET_VARIABLE 返回 false 即用核心默认值
        case RETRO_ENVIRONMENT_SET_VARIABLES:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL:
        case RETRO_ENVIRONMENT_SET_VARIABLE:
            return true;
        case RETRO_ENVIRONMENT_GET_VARIABLE:
            return false; // 未配置任何选项 → 核心使用内置默认值
        // 位掩码输入：仅通过返回值声明支持，不回写 data
        //（libretro 约定此命令 data 由核心传 null，写 data 会空指针崩溃）
        case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
            return true;
        // 前端语言：简体中文
        case RETRO_ENVIRONMENT_GET_LANGUAGE:
            if (data == nullptr) {
                return false;
            }
            *(static_cast<unsigned*>(data)) = RETRO_LANGUAGE_CHINESE_SIMPLIFIED;
            return true;
        // 性能等级声明：接受即可（仅作提示）
        case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
            return true;
        // 纯软件渲染，无 GPU 上下文可提供
        case RETRO_ENVIRONMENT_GET_PREFERRED_HW_RENDER:
            return false;
        default:
            // 其余命令一律不支持（支持无游戏启动的核心可忽略此分支）
            return false;
    }
}

void EmuHost::VideoRefreshCallback(const void* data, unsigned width, unsigned height, size_t pitch)
{
    // 帧数据为 null 表示重复帧，渲染器内部跳过
    EmuHost& host = GetInstance();
    if (host.video_ != nullptr) {
        // 渲染耗时累计（诊断 RequestBuffer 阻塞 / CPU 缩放开销）
        const auto renderBegin = std::chrono::steady_clock::now();
        host.video_->RenderFrame(data, width, height, pitch, host.pixelFormat_);
        const auto renderEnd = std::chrono::steady_clock::now();
        host.videoNs_.fetch_add(static_cast<uint64_t>(
            std::chrono::duration_cast<std::chrono::nanoseconds>(renderEnd - renderBegin).count()),
            std::memory_order_relaxed);
        host.videoFrames_.fetch_add(1, std::memory_order_relaxed);
    }
}

void EmuHost::AudioSampleCallback(int16_t left, int16_t right)
{
    EmuHost& host = GetInstance();
    if (host.audio_ != nullptr) {
        host.audio_->PushSample(left, right);
    }
}

size_t EmuHost::AudioBatchCallback(const int16_t* data, size_t frames)
{
    EmuHost& host = GetInstance();
    if (host.audio_ != nullptr && data != nullptr) {
        // 音频源速率探测：核心前若干帧的输出量会从标称值爬升到实际值
        //（mGBA 的 GBA 路径最终稳定在约 2 倍），窗口太短会锁错速率。
        // 这里取 20 帧内的峰值判断，结论一次性锁定；探测期不推入音频，
        // 避免用错误速率重采样后大量丢弃。
        if (!host.audioRateLocked_) {
            host.audioRateProbeMax_ = std::max(host.audioRateProbeMax_, frames);
            ++host.audioRateProbeCount_;
            if (host.audioRateProbeCount_ < 20 || host.coreFps_ <= 1.0
                || host.audioRate_ <= 1.0) {
                host.audioPushed_.fetch_add(frames, std::memory_order_relaxed);
                return frames;
            }
            const double expected = host.audioRate_ / host.coreFps_;
            // 明显超过理论值时按 2 倍校正（mGBA 的 GBA 路径实测 1097 vs 548.5）
            const double rate = static_cast<double>(host.audioRateProbeMax_) > expected * 1.5
                ? host.audioRate_ * 2.0
                : host.audioRate_;
            host.audio_->SetSourceRate(rate);
            // 清掉启动阶段残留的静音垫与旧速率数据
            host.audio_->Reset();
            host.audioRateLocked_ = true;
        }
        host.audioPushed_.fetch_add(frames, std::memory_order_relaxed);
        host.audio_->PushBatch(data, frames);
    }
    return frames;
}

void EmuHost::InputPollCallback(void)
{
    // 输入状态由 NAPI setInput 实时写入原子量，无需轮询
}

int16_t EmuHost::InputStateCallback(unsigned port, unsigned device, unsigned index, unsigned id)
{
    // 只响应 1P 手柄；libretro 惯例 device 用 RETRO_DEVICE_JOYPAD 查询
    if (port != 0 || device != RETRO_DEVICE_JOYPAD || index != 0) {
        return 0;
    }
    const uint16_t mask = GetInstance().inputMask_.load();
    if (id == RETRO_DEVICE_ID_JOYPAD_MASK) {
        // 位掩码模式：返回整个手柄状态
        return static_cast<int16_t>(mask);
    }
    // 单键查询：掩码对应位
    return (mask >> id) & 1;
}