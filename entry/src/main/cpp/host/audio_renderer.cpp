/*
 * audio_renderer.cpp —— OHAudio 音频渲染器实现
 * 说明：
 *  - OHAudio 通过 OH_AudioStreamBuilder_SetRendererWriteDataCallback 注册拉取式回调，
 *    我们在回调里从环形缓冲取数，缓冲空则补静音；
 *  - PushBatch 在缓冲满时阻塞（等待 spaceCond_），模拟线程因此被音频消费节流，
 *    实现"音频时钟驱动"的音画同步（模拟器标准做法）；
 *  - 环形缓冲容量 capacityMs 毫秒，控制在低延迟与抗抖动之间取平衡。
 */

#include "audio_renderer.h"

#include <algorithm>

// hilog 域与标签：log.h 会把未定义的 LOG_TAG/LOG_DOMAIN 定义为空值，
// 因此必须在包含 <hilog/log.h> 之前以宏形式定义（OH_LOG_* 宏展开时引用）。
#define LOG_DOMAIN 0x0001
#define LOG_TAG "RetroHM.Audio"
#include <hilog/log.h>

// 静音样本：缓冲不足时填充，避免 OHAudio 播放残留数据
static constexpr int16_t SILENCE = 0;

// OHAudio 流采样率策略：统一请求 48000。实测部分真机对 44100 等标准率
// 会把延迟模式降级为 NORMAL（低功耗路径，回调 ~93ms 一包、单包大于环形
// 缓冲容量，每次回调必欠载，模拟被节流到 ~28fps），而 48000 能稳定拿到
// FAST 低延迟。核心率→流率由线性重采样桥接，开销可忽略。
static constexpr int32_t STREAM_RATE = 48000;

bool AudioRenderer::Start(int32_t sampleRate, int32_t channels, int32_t capacityMs)
{
    Stop(); // 幂等：重复 Start 先释放旧资源

    channels_ = channels;

    // 创建渲染流 Builder（RENDERER 类型）
    OH_AudioStreamBuilder* builder = nullptr;
    if (OH_AudioStreamBuilder_Create(&builder, AUDIOSTREAM_TYPE_RENDERER) != AUDIOSTREAM_SUCCESS) {
        OH_LOG_ERROR(LOG_APP, "create audio builder failed");
        return false;
    }

    // 依次设置流参数：S16LE 采样格式 / RAW 编码 / 常规延迟 / 游戏用途
    const int32_t streamRate = STREAM_RATE;
    if (streamRate != sampleRate) {
        OH_LOG_WARN(LOG_APP,
            "audio rate %{public}d non-standard, snap stream to 48000 (resample enabled)",
            sampleRate);
    }
    OH_AudioStreamBuilder_SetSamplingRate(builder, streamRate);
    OH_AudioStreamBuilder_SetChannelCount(builder, channels);
    OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_S16LE);
    OH_AudioStreamBuilder_SetEncodingType(builder, AUDIOSTREAM_ENCODING_TYPE_RAW);
    // FAST 低延迟：游戏实时音频。NORMAL 模式部分设备走低功耗路径，
    // 回调周期可达 ~93ms 且单次要 4458 帧（17832 字节），大于环形缓冲
    // 整体容量，导致每次回调都欠载（声音断续）且限速粒度过粗
    OH_AudioStreamBuilder_SetLatencyMode(builder, AUDIOSTREAM_LATENCY_MODE_FAST);
    OH_AudioStreamBuilder_SetRendererInfo(builder, AUDIOSTREAM_USAGE_GAME);
    // 注册写数据回调（拉取式渲染）
    OH_AudioStreamBuilder_SetRendererWriteDataCallback(builder, OnWriteData, this);

    // 生成渲染器并启动
    bool ok = false;
    if (OH_AudioStreamBuilder_GenerateRenderer(builder, &renderer_) == AUDIOSTREAM_SUCCESS
        && renderer_ != nullptr) {
        ok = (OH_AudioRenderer_Start(renderer_) == AUDIOSTREAM_SUCCESS);
        if (!ok) {
            OH_LOG_ERROR(LOG_APP, "audio renderer start failed");
        }
    } else {
        OH_LOG_ERROR(LOG_APP, "generate audio renderer failed");
    }

    OH_AudioStreamBuilder_Destroy(builder); // Builder 用完即毁，与渲染器解耦
    if (!ok) {
        Stop();
        return false;
    }

    // 查询流实际采样率：OHAudio 不支持的请求率（如 gambatte 的 32768）会被
    // 静默回退到标准率（通常 48000），此处按实际值启用线性重采样
    int32_t actualRate = 0;
    OH_AudioRenderer_GetSamplingRate(renderer_, &actualRate);
    if (actualRate <= 0) {
        actualRate = sampleRate; // 查询失败：保守按请求值处理
    }
    OH_AudioStream_LatencyMode actualMode = AUDIOSTREAM_LATENCY_MODE_NORMAL;
    OH_AudioRenderer_GetLatencyMode(renderer_, &actualMode);
    OH_LOG_INFO(LOG_APP, "audio stream: rate %{public}d, latency mode %{public}d",
        actualRate, static_cast<int>(actualMode));
    srcRate_ = sampleRate;
    dstRate_ = actualRate;
    resampleStep_ = static_cast<double>(sampleRate) / static_cast<double>(actualRate);
    resamplePos_ = 1.0;
    prevL_ = 0;
    prevR_ = 0;
    UpdateLowpass();
    if (sampleRate != actualRate) {
        OH_LOG_WARN(LOG_APP,
            "audio rate %{public}d unsupported, stream runs at %{public}d, linear resample enabled",
            sampleRate, actualRate);
    }

    // 环形缓冲容量按实际流采样率计算（样本数计），保证 capacityMs 时长语义。
    // NORMAL 延迟回退保护：回调周期可达 ~93ms 且单次要整包（大于默认 80ms
    // 容量），此时把容量扩大到 300ms，保证回调不欠载、模拟线程限速粒度可用
    int32_t effectiveCapacityMs = capacityMs;
    if (actualMode != AUDIOSTREAM_LATENCY_MODE_FAST && effectiveCapacityMs < 300) {
        effectiveCapacityMs = 300;
        OH_LOG_WARN(LOG_APP,
            "latency mode NORMAL, enlarge ring from %{public}dms to %{public}dms to absorb long callbacks",
            capacityMs, effectiveCapacityMs);
    }
    const size_t capacity = static_cast<size_t>(actualRate) * effectiveCapacityMs / 1000 * channels;
    if (capacity == 0) {
        OH_LOG_ERROR(LOG_APP, "audio capacity is zero, rate=%{public}d", actualRate);
        Stop();
        return false;
    }
    ring_.assign(capacity, SILENCE);
    // 预填 40ms 静音垫底：音频流启动后 OHAudio 会立即拉取，而核心还没产出
    // 音频，缓冲为空时前几次回调只能补静音（underrun 爆音）。
    const size_t prefill = std::min(
        static_cast<size_t>(actualRate) * 40 / 1000 * static_cast<size_t>(channels),
        capacity);
    used_ = prefill;
    head_ = prefill % ring_.size();
    tail_ = 0;
    discard_.store(false);
    underruns_.store(0);
    cbCount_.store(0);
    return true;
}

void AudioRenderer::Stop()
{
    if (renderer_ != nullptr) {
        OH_AudioRenderer_Stop(renderer_);
        OH_AudioRenderer_Release(renderer_);
        renderer_ = nullptr;
    }
}

void AudioRenderer::PushBatch(const int16_t* data, size_t frames)
{
    if (renderer_ == nullptr || data == nullptr) {
        return;
    }
    if (frames == 0) {
        return;
    }

    // 采样率匹配：直接整批入环
    if (srcRate_ == dstRate_) {
        PushRing(data, frames * static_cast<size_t>(channels_));
        return;
    }

    // 线性重采样（核心率 → 流实际率），插值在暂存区完成后整批入环。
    // 状态机：resamplePos_ 为输入域插值位置，每输出样本推进 resampleStep_
    //（src/dst，上采样时 <1，单个输入对可产出多个输出对）
    const double step = resampleStep_;
    // 暂存容量：单输入对最多产出 ceil(1/step)+1 对，预留余量
    const size_t maxOutPerIn = static_cast<size_t>(2.0 / step) + 2;
    resampleBuf_.resize(frames * 2 * maxOutPerIn + 4);
    size_t outSamples = 0;
    for (size_t i = 0; i < frames; ++i) {
        const int16_t curL = data[i * 2];
        const int16_t curR = data[i * 2 + 1];
        while (resamplePos_ <= 1.0) {
            const double t = resamplePos_;
            // 对称舍入：正负样本都必须四舍五入到最近整数，
            // 旧写法对负数也 +0.5，会向零截断，产生不对称量化失真（听感毛刺）
            double l = prevL_ + (curL - prevL_) * t;
            double r = prevR_ + (curR - prevR_) * t;
            if (lpfAlpha_ > 0.0) {
                // 抗镜像低通：抑制线性插值在源 Nyquist 之上的镜像分量
                lpfL_ += lpfAlpha_ * (l - lpfL_);
                lpfR_ += lpfAlpha_ * (r - lpfR_);
                l = lpfL_;
                r = lpfR_;
            }
            resampleBuf_[outSamples++] = static_cast<int16_t>(
                static_cast<int32_t>(l < 0 ? l - 0.5 : l + 0.5));
            resampleBuf_[outSamples++] = static_cast<int16_t>(
                static_cast<int32_t>(r < 0 ? r - 0.5 : r + 0.5));
            resamplePos_ += step;
        }
        resamplePos_ -= 1.0;
        prevL_ = curL;
        prevR_ = curR;
    }
    PushRing(resampleBuf_.data(), outSamples);
}

void AudioRenderer::PushRing(const int16_t* data, size_t samples)
{
    std::lock_guard<std::mutex> lock(mutex_);
    // 暂停丢弃模式：直接扔掉新样本，维持缓冲内容不变
    if (discard_.load()) {
        return;
    }
    size_t done = 0;
    while (done < samples) {
        const size_t freeSpace = ring_.size() - used_;
        if (freeSpace == 0) {
            // 缓冲已满：不再阻塞模拟线程。旧实现用条件变量等待 OHAudio 消费，
            // 会把 retro_run 的耗时抬到数十毫秒，从而把模拟帧率锁死在 30fps
            //（核心会持续追帧，越追越慢）。这里直接丢弃本次剩余样本，
            // 由 RunLoop 的水位校正把节奏拉回目标帧率。
            dropped_.fetch_add(samples - done, std::memory_order_relaxed);
            break;
        }
        // 本轮最多拷入 min(剩余待写, 空闲, 尾部连续段)
        const size_t chunk = std::min(std::min(samples - done, freeSpace), ring_.size() - head_);
        std::memcpy(&ring_[head_], data + done, chunk * sizeof(int16_t));
        head_ = (head_ + chunk) % ring_.size();
        used_ += chunk;
        done += chunk;
    }
}

void AudioRenderer::PushSample(int16_t left, int16_t right)
{
    // 单样本回调按双声道交错打包后走批量路径
    int16_t pair[2] = { left, right };
    PushBatch(pair, 1);
}

void AudioRenderer::SetSourceRate(double rate)
{
    if (rate <= 0.0 || dstRate_ <= 0) {
        return;
    }
    const int32_t newRate = static_cast<int32_t>(rate + 0.5);
    if (newRate == srcRate_) {
        return;
    }
    // 只重算步长，保留插值相位与上一对样本，避免切换瞬间产生跳变
    srcRate_ = newRate;
    resampleStep_ = static_cast<double>(srcRate_) / static_cast<double>(dstRate_);
    UpdateLowpass();
    OH_LOG_INFO(LOG_APP, "audio source rate corrected to %{public}d (stream %{public}d)",
        srcRate_, dstRate_);
}

void AudioRenderer::UpdateLowpass()
{
    if (srcRate_ <= 0 || dstRate_ <= 0 || srcRate_ == dstRate_) {
        // 采样率一致时无需重采样，低通旁路
        lpfAlpha_ = 0.0;
        lpfL_ = 0.0;
        lpfR_ = 0.0;
        return;
    }
    // 一阶 RC 低通：截止取两者较小采样率的 45%，压低线性插值留下的高频镜像
    const double fc = 0.45 * static_cast<double>(std::min(srcRate_, dstRate_));
    const double rc = 1.0 / (2.0 * 3.141592653589793 * fc);
    const double dt = 1.0 / static_cast<double>(dstRate_);
    lpfAlpha_ = dt / (rc + dt);
}

void AudioRenderer::Reset()
{    std::lock_guard<std::mutex> lock(mutex_);
    // 丢弃缓冲内全部样本（读档/恢复后旧音频已过期）
    head_ = tail_ = used_ = 0;
    // 重采样插值状态同步复位：从下一输入对重新起算，避免旧插值基准串音
    resamplePos_ = 1.0;
    prevL_ = 0;
    prevR_ = 0;
    lpfL_ = 0.0;
    lpfR_ = 0.0;
}

size_t AudioRenderer::BufferedFrames()
{
    std::lock_guard<std::mutex> lock(mutex_);
    // 样本数换算为帧数（交错存储，帧 = channels_ 个样本）
    return used_ / static_cast<size_t>(channels_);
}

OH_AudioData_Callback_Result AudioRenderer::OnWriteData(OH_AudioRenderer* renderer,
    void* userData, void* buffer, int32_t bufferLen)
{
    // userData 即 AudioRenderer 实例（注册时传入）
    AudioRenderer* self = static_cast<AudioRenderer*>(userData);
    if (self == nullptr || buffer == nullptr || bufferLen <= 0) {
        return AUDIO_DATA_CALLBACK_RESULT_INVALID;
    }

    int16_t* out = static_cast<int16_t*>(buffer);
    const size_t wanted = static_cast<size_t>(bufferLen) / sizeof(int16_t);

    // 首次回调记录 OHAudio 每次拉取的样本量（诊断回调周期 / 包大小）
    if (self->cbCount_.fetch_add(1, std::memory_order_relaxed) == 0) {
        OH_LOG_INFO(LOG_APP, "first audio cb: bufferLen=%{public}d bytes (%{public}zu samples)",
            bufferLen, wanted);
    }

    std::lock_guard<std::mutex> lock(self->mutex_);
    size_t copied = 0;
    // 从环形缓冲连续段拉取，直到取满或缓冲耗尽
    while (copied < wanted && self->used_ > 0) {
        const size_t chunk = std::min(wanted - copied, std::min(self->used_, self->ring_.size() - self->tail_));
        std::memcpy(out + copied, &self->ring_[self->tail_], chunk * sizeof(int16_t));
        self->tail_ = (self->tail_ + chunk) % self->ring_.size();
        self->used_ -= chunk;
        copied += chunk;
    }
    // 缓冲不足部分补静音，保证 OHAudio 始终有完整一包数据
    if (copied < wanted) {
        std::memset(out + copied, 0, (wanted - copied) * sizeof(int16_t));
        self->underruns_.fetch_add(1, std::memory_order_relaxed);
    }
    return AUDIO_DATA_CALLBACK_RESULT_VALID;
}
