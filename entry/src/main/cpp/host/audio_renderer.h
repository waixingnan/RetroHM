/*
 * audio_renderer.h —— OHAudio 音频渲染器头文件
 * 职责：以 S16LE 立体声格式创建 OHAudio 渲染流，维护一个环形样本缓冲；
 *       核心产生的 PCM 推入缓冲，OHAudio 写回调从缓冲拉取。
 *       缓冲写满时 Push 阻塞运行线程，天然形成"音频驱动"的音画同步节流。
 */
#ifndef AUDIO_RENDERER_H
#define AUDIO_RENDERER_H

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <vector>

#include <ohaudio/native_audiostreambuilder.h>

/**
 * AudioRenderer —— 环形缓冲 + OHAudio 渲染器。
 * 线程模型：Push* 由模拟运行线程调用；OnWrite 回调在 OHAudio 内部线程。
 */
class AudioRenderer {
public:
    AudioRenderer() = default;
    ~AudioRenderer() = default;

    // 按采样率/声道数创建渲染流并启动；capacityMs 为环形缓冲时长上限（节流粒度）
    bool Start(int32_t sampleRate, int32_t channels, int32_t capacityMs);

    // 停止并释放渲染流（可再次 Start 复用对象）
    void Stop();

    // 推入一批交错的立体声样本（frames 帧 = frames*2 个 int16）
    // 缓冲不足时阻塞等待消费，返回后保证全部入队
    void PushBatch(const int16_t* data, size_t frames);

    // 推入单个单声道样本（libretro audio_sample 回调用，复制成双声道）
    void PushSample(int16_t left, int16_t right);

    // 清空缓冲（暂停恢复/读档后丢弃过期音频用）
    void Reset();

    // 校正重采样的源采样率（核心实际输出率与 av_info 声明不符时使用，
    // 例如 mGBA 的 GBA 路径实测每帧 1097 帧音频，是声明 32768Hz 的两倍）
    void SetSourceRate(double rate);

    // 暂停期间丢弃新样本（避免暂停时缓冲被无声填满）
    void SetDiscard(bool discard) { discard_.store(discard); }

    // 当前缓冲的帧数（运行循环判断本帧是否产出音频、决定限速策略用）
    size_t BufferedFrames();

    // 环形缓冲总容量（帧数计；运行循环水位限速的基准）
    size_t CapacityFrames() const { return ring_.size() / static_cast<size_t>(channels_); }

    // OHAudio 回调时缓冲耗尽（补静音）的累计次数（性能诊断用）
    size_t Underruns() const { return underruns_.load(); }

    // 因环形缓冲已满而丢弃的样本数（模拟线程不再被音频阻塞后，
    // 该值增长说明核心产出快于设备消费，需要重新校准重采样比例）
    size_t Dropped() const { return dropped_.load(); }

    // OHAudio 写回调累计次数（诊断回调周期用）
    size_t Callbacks() const { return cbCount_.load(); }

private:
    // OHAudio 写数据回调：从环形缓冲拉取样本填入，不足部分补静音
    static OH_AudioData_Callback_Result OnWriteData(OH_AudioRenderer* renderer,
        void* userData, void* buffer, int32_t bufferLen);

    // 将交错立体声样本写入环形缓冲（缓冲满时丢弃多余样本并计数）；
    // 样本已是设备流采样率（必要时已重采样）
    void PushRing(const int16_t* data, size_t samples);

    // 重算抗镜像低通系数（一阶 IIR，仅在上采样时启用）
    void UpdateLowpass();

    OH_AudioRenderer* renderer_ = nullptr; // OHAudio 渲染流实例
    int32_t channels_ = 2;                 // 声道数（libretro 惯例双声道）

    std::vector<int16_t> ring_;  // 环形缓冲（样本数计）
    size_t head_ = 0;            // 写指针
    size_t tail_ = 0;            // 读指针
    size_t used_ = 0;            // 已占用样本数
    std::mutex mutex_;           // 保护环形缓冲
    std::atomic<bool> discard_{ false }; // 暂停丢弃开关
    std::atomic<size_t> underruns_{ 0 }; // 缓冲耗尽累计（诊断用）
    std::atomic<size_t> dropped_{ 0 };   // 缓冲满丢弃样本数（诊断用）
    std::atomic<size_t> cbCount_{ 0 };   // 写回调累计次数（诊断用）

    // ---- 重采样（核心采样率 → OHAudio 实际流采样率） ----
    // OHAudio 仅支持标准采样率表（8k/16k/44.1k/48k...），核心自带的采样率
    //（如 gambatte 的 32768 Hz）会被 SetSamplingRate 静默忽略并回退 48k，
    // 不重采样会导致播放消费速率 > 生产速率，持续欠载（声音断续）。
    int32_t srcRate_ = 0;   // 核心输出采样率
    int32_t dstRate_ = 0;   // OHAudio 实际流采样率（Start 后查询所得）
    double resampleStep_ = 1.0; // 每输出样本推进的输入样本数（src/dst）
    double resamplePos_ = 1.0;  // 输入域插值位置（>1 表示需消费下一输入对）
    int16_t prevL_ = 0;         // 上一输入样本（左），线性插值用
    int16_t prevR_ = 0;         // 上一输入样本（右）
    std::vector<int16_t> resampleBuf_; // 重采样暂存（避免逐样本加锁）

    // 抗镜像低通（一阶 IIR）：线性上采样会在源 Nyquist 之上留下镜像，
    // 听感偏刺耳。alpha 为 0 表示旁路（源流采样率一致时不需要）
    double lpfAlpha_ = 0.0;
    double lpfL_ = 0.0;
    double lpfR_ = 0.0;
};

#endif // AUDIO_RENDERER_H
