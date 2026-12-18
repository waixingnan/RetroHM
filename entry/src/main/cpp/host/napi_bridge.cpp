/*
 * napi_bridge.cpp —— NAPI 桥接层
 * 职责：
 *  1. 把 EmuHost 的能力导出为 ArkTS 可调用的 NAPI 接口
 *     （init/listCores/loadCore/loadRom/start/stop/pause/resume/setInput/
 *      setDisplay/saveState/loadState）；
 *  2. 注册 XComponent surface 生命周期回调
 *     （ArkTS 侧 XComponent(libraryname='retrohost') 会经 OH_NATIVE_XCOMPONENT_OBJ
 *      把原生组件实例挂到模块 exports 上，此处 unwrap 后注册回调）。
 */

#include <cstring>

// hilog 域与标签：必须在包含 <hilog/log.h> 之前定义为宏
#define LOG_DOMAIN 0x0001
#define LOG_TAG "RetroHM.Napi"
#include <hilog/log.h>
#include <ace/xcomponent/native_interface_xcomponent.h>
#include <napi/native_api.h>

#include "libretro_host.h"
#include "frame_extractor.h"

// ---------------------------------------------------------------------------
// 工具：参数读取与返回值构造（统一容错，参数非法时返回 undefined/null）
// ---------------------------------------------------------------------------

// 从 JS 参数取字符串；失败返回 false
static bool GetStringArg(napi_env env, napi_value value, std::string& out)
{
    size_t len = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &len) != napi_ok) {
        return false;
    }
    out.resize(len);
    if (len > 0 && napi_get_value_string_utf8(env, value, &out[0], len + 1, &len) != napi_ok) {
        return false;
    }
    return true;
}

// 构造 JS 布尔返回值
static napi_value MakeBool(napi_env env, bool v)
{
    napi_value result = nullptr;
    napi_get_boolean(env, v, &result);
    return result;
}

// ---------------------------------------------------------------------------
// 导出给 ArkTS 的接口实现
// ---------------------------------------------------------------------------

// init(filesDir)：初始化宿主与持久化目录，页面 aboutToAppear 时调用
static napi_value Init(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = { nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string filesDir;
    if (argc < 1 || !GetStringArg(env, argv[0], filesDir)) {
        return MakeBool(env, false);
    }
    return MakeBool(env, EmuHost::GetInstance().Init(filesDir));
}

// listCores()：返回内置核心清单数组 [{id, name, lib, extensions}]
static napi_value ListCores(napi_env env, napi_callback_info /*info*/)
{
    napi_value array = nullptr;
    napi_create_array(env, &array);
    uint32_t index = 0;
    for (const auto& core : EmuHost::GetCoreList()) {
        napi_value item = nullptr;
        napi_value key = nullptr;
        napi_value val = nullptr;
        napi_create_object(env, &item);
        // id：核心标识
        napi_create_string_utf8(env, core.id.c_str(), core.id.size(), &val);
        napi_set_named_property(env, item, "id", val);
        // name：展示名
        napi_create_string_utf8(env, core.name.c_str(), core.name.size(), &val);
        napi_set_named_property(env, item, "name", val);
        // lib：动态库名
        napi_create_string_utf8(env, core.libName.c_str(), core.libName.size(), &val);
        napi_set_named_property(env, item, "lib", val);
        // extensions：竖线分隔的扩展名串
        napi_create_string_utf8(env, core.extensions.c_str(), core.extensions.size(), &val);
        napi_set_named_property(env, item, "extensions", val);
        (void)key;
        napi_set_element(env, array, index++, item);
    }
    return array;
}

// loadCore(coreId)：动态加载指定核心
static napi_value LoadCore(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = { nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string coreId;
    if (argc < 1 || !GetStringArg(env, argv[0], coreId)) {
        return MakeBool(env, false);
    }
    return MakeBool(env, EmuHost::GetInstance().LoadCore(coreId));
}

// loadRom(path)：加载 ROM 并恢复 SRAM；失败时抛 JS 异常携带原因
static napi_value LoadRom(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = { nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string romPath;
    std::string err;
    if (argc < 1 || !GetStringArg(env, argv[0], romPath)
        || !EmuHost::GetInstance().LoadRom(romPath, err)) {
        if (err.empty()) {
            err = "参数错误";
        }
        napi_throw_error(env, nullptr, err.c_str());
        return nullptr;
    }
    return MakeBool(env, true);
}

// start()：启动运行循环线程
static napi_value Start(napi_env env, napi_callback_info /*info*/)
{
    EmuHost::GetInstance().Start();
    return MakeBool(env, true);
}

// stop()：停止对局（join 线程、落盘 SRAM、卸载对局）
static napi_value Stop(napi_env env, napi_callback_info /*info*/)
{
    EmuHost::GetInstance().Stop();
    return MakeBool(env, true);
}

// pause()：暂停模拟（保留画面）
static napi_value Pause(napi_env env, napi_callback_info /*info*/)
{
    EmuHost::GetInstance().Pause();
    return MakeBool(env, true);
}

// resume()：恢复模拟
static napi_value Resume(napi_env env, napi_callback_info /*info*/)
{
    EmuHost::GetInstance().Resume();
    return MakeBool(env, true);
}

// setInput(mask)：手柄位掩码（bit0=B,1=Y,2=SELECT,3=START,4=UP,5=DOWN,6=LEFT,7=RIGHT,
// 8=A,9=X,10=L,11=R,12=L2,13=R2,14=L3,15=R3）
static napi_value SetInput(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = { nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc >= 1) {
        uint32_t mask = 0;
        if (napi_get_value_uint32(env, argv[0], &mask) == napi_ok) {
            EmuHost::GetInstance().SetInput(static_cast<uint16_t>(mask));
        }
    }
    return MakeBool(env, true);
}

// setDisplay(screenScale, ratioMode)：设置画面显示参数，下一帧实时生效。
// screenScale 缩放倍数；ratioMode 比例模式（0 等比 1 4:3 2 16:9 3 拉伸），
// 非法值由渲染器夹紧
static napi_value SetDisplay(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2] = { nullptr, nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    double scale = 1.0;
    int32_t ratioMode = 0;
    if (argc >= 2 && napi_get_value_double(env, argv[0], &scale) == napi_ok
        && napi_get_value_int32(env, argv[1], &ratioMode) == napi_ok) {
        EmuHost::GetInstance().SetDisplay(scale, ratioMode);
    }
    return MakeBool(env, true);
}

// setScreenFilter(filterId, intensity)：设置画面滤镜，下一帧实时生效。
// filterId 滤镜编号（0 关闭 1 扫描线 2 CRT 3 点阵）；intensity 强度（0.05-1.0），
// 非法值由渲染器夹紧
static napi_value SetScreenFilter(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2] = { nullptr, nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t filterId = 0;
    double intensity = 0.5;
    if (argc >= 2 && napi_get_value_int32(env, argv[0], &filterId) == napi_ok
        && napi_get_value_double(env, argv[1], &intensity) == napi_ok) {
        EmuHost::GetInstance().SetScreenFilter(filterId, intensity);
    }
    return MakeBool(env, true);
}

// setTextureFilter(linear)：设置纹理过滤，下一帧实时生效。
// linear=true 双线性平滑（柔化像素边缘）；false 最近邻（像素风默认）。
// 仅 GPU 渲染路径使用；CPU 回退路径始终为最近邻。
static napi_value SetTextureFilter(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = { nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    bool linear = false;
    if (argc >= 1 && napi_get_value_bool(env, argv[0], &linear) == napi_ok) {
        EmuHost::GetInstance().SetTextureFilter(linear);
    }
    return MakeBool(env, true);
}

// captureGameFrame(path)：把当前游戏画面保存为 PNG（存档快照）。
// 截图在渲染线程下一帧完成（GPU 为 glReadPixels，CPU 兜底为本地帧缓冲）
static napi_value CaptureGameFrame(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = { nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    char path[1024] = { 0 };
    size_t len = 0;
    if (argc >= 1
        && napi_get_value_string_utf8(env, argv[0], path, sizeof(path) - 1, &len) == napi_ok) {
        EmuHost::GetInstance().CaptureFrame(std::string(path, len));
    }
    return MakeBool(env, true);
}

// getFps()：返回当前实测帧率（RunLoop 每秒统计一次；未运行为 0），供帧率显示轮询
static napi_value GetFps(napi_env env, napi_callback_info /*info*/)
{
    napi_value result = nullptr;
    napi_create_double(env, EmuHost::GetInstance().GetFps(), &result);
    return result;
}

// saveState(slot)：即时存档到槽位（0-2）
static napi_value SaveState(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = { nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t slot = 0;
    std::string err;
    if (argc < 1 || napi_get_value_int32(env, argv[0], &slot) != napi_ok
        || !EmuHost::GetInstance().SaveState(slot, err)) {
        if (err.empty()) {
            err = "参数错误";
        }
        napi_throw_error(env, nullptr, err.c_str());
        return nullptr;
    }
    return MakeBool(env, true);
}

// loadState(slot)：从槽位读档
static napi_value LoadState(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = { nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t slot = 0;
    std::string err;
    if (argc < 1 || napi_get_value_int32(env, argv[0], &slot) != napi_ok
        || !EmuHost::GetInstance().LoadState(slot, err)) {
        if (err.empty()) {
            err = "参数错误";
        }
        napi_throw_error(env, nullptr, err.c_str());
        return nullptr;
    }
    return MakeBool(env, true);
}

// extractRomFrame(filesDir, romPath, coreId, frames, outPngPath)：离线跑核心
// 截取 ROM 画面帧为 PNG 封面（Promise<boolean>，执行在 libuv 线程，不阻塞 UI）
struct ExtractWorkData {
    std::string filesDir;
    std::string romPath;
    std::string coreId;
    std::string outPngPath;
    int frames = 0;
    bool ok = false;
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
};

static void ExtractExecute(napi_env /*env*/, void* data)
{
    auto* d = static_cast<ExtractWorkData*>(data);
    std::string err;
    d->ok = ExtractRomFrame(d->filesDir, d->coreId, d->romPath, d->frames, d->outPngPath, err);
    if (!d->ok && !err.empty()) {
        OH_LOG_ERROR(LOG_APP, "extractRomFrame failed: %{public}s", err.c_str());
    }
}

static void ExtractComplete(napi_env env, napi_status /*status*/, void* data)
{
    auto* d = static_cast<ExtractWorkData*>(data);
    napi_value result = nullptr;
    napi_get_boolean(env, d->ok, &result);
    napi_resolve_deferred(env, d->deferred, result);
    napi_delete_async_work(env, d->work);
    delete d;
}

static napi_value ExtractRomFrameNapi(napi_env env, napi_callback_info info)
{
    size_t argc = 5;
    napi_value argv[5] = { nullptr, nullptr, nullptr, nullptr, nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t frames = 0;
    if (argc < 5 || napi_get_value_int32(env, argv[3], &frames) != napi_ok) {
        napi_throw_error(env, nullptr, "参数错误");
        return nullptr;
    }
    auto* d = new ExtractWorkData();
    if (!GetStringArg(env, argv[0], d->filesDir)
        || !GetStringArg(env, argv[1], d->romPath)
        || !GetStringArg(env, argv[2], d->coreId)
        || !GetStringArg(env, argv[4], d->outPngPath)) {
        delete d;
        napi_throw_error(env, nullptr, "参数错误");
        return nullptr;
    }
    d->frames = frames;

    napi_value promise = nullptr;
    napi_create_promise(env, &d->deferred, &promise);
    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "extractRomFrame", NAPI_AUTO_LENGTH, &resourceName);
    napi_create_async_work(env, nullptr, resourceName, ExtractExecute, ExtractComplete,
        d, &d->work);
    napi_queue_async_work(env, d->work);
    return promise;
}

// ---------------------------------------------------------------------------
// XComponent surface 生命周期回调（转发给宿主单例）
// ---------------------------------------------------------------------------

static void OnSurfaceCreatedCB(OH_NativeXComponent* component, void* window)
{
    // 读取 XComponent 像素尺寸，随窗口一并交给宿主（0 表示未知）
    uint64_t width = 0;
    uint64_t height = 0;
    if (component != nullptr && window != nullptr) {
        (void)OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
    }
    OH_LOG_INFO(LOG_APP, "xcomponent surface created %{public}llu x %{public}llu",
        static_cast<unsigned long long>(width), static_cast<unsigned long long>(height));
    EmuHost::GetInstance().OnSurfaceCreated(window, width, height);
}

static void OnSurfaceChangedCB(OH_NativeXComponent* component, void* window)
{
    uint64_t width = 0;
    uint64_t height = 0;
    if (component != nullptr && window != nullptr) {
        (void)OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
    }
    OH_LOG_INFO(LOG_APP, "xcomponent surface changed %{public}llu x %{public}llu",
        static_cast<unsigned long long>(width), static_cast<unsigned long long>(height));
    EmuHost::GetInstance().OnSurfaceChanged(window, width, height);
}

static void OnSurfaceDestroyedCB(OH_NativeXComponent* /*component*/, void* /*window*/)
{
    OH_LOG_INFO(LOG_APP, "xcomponent surface destroyed");
    EmuHost::GetInstance().OnSurfaceDestroyed();
}

static void DispatchTouchEventCB(OH_NativeXComponent* /*component*/, void* /*window*/)
{
    // 输入由 ArkTS 虚拟手柄组件处理，原生层不消费触控事件
}

// ---------------------------------------------------------------------------
// 模块注册入口
// ---------------------------------------------------------------------------

// 注册单个导出函数到 exports
static void RegisterFunc(napi_env env, napi_value exports, const char* name, napi_callback cb)
{
    napi_value fn = nullptr;
    napi_create_function(env, name, NAPI_AUTO_LENGTH, cb, nullptr, &fn);
    napi_set_named_property(env, exports, name, fn);
}

EXTERN_C_START
// 模块初始化：ArkTS import 'libretrohost.so' 时调用
static napi_value InitModule(napi_env env, napi_value exports)
{
    // 1. 导出宿主控制接口
    RegisterFunc(env, exports, "init", Init);
    RegisterFunc(env, exports, "listCores", ListCores);
    RegisterFunc(env, exports, "loadCore", LoadCore);
    RegisterFunc(env, exports, "loadRom", LoadRom);
    RegisterFunc(env, exports, "start", Start);
    RegisterFunc(env, exports, "stop", Stop);
    RegisterFunc(env, exports, "pause", Pause);
    RegisterFunc(env, exports, "resume", Resume);
    RegisterFunc(env, exports, "setInput", SetInput);
    RegisterFunc(env, exports, "setDisplay", SetDisplay);
    RegisterFunc(env, exports, "setScreenFilter", SetScreenFilter);
    RegisterFunc(env, exports, "setTextureFilter", SetTextureFilter);
    RegisterFunc(env, exports, "captureGameFrame", CaptureGameFrame);
    RegisterFunc(env, exports, "getFps", GetFps);
    RegisterFunc(env, exports, "saveState", SaveState);
    RegisterFunc(env, exports, "loadState", LoadState);
    RegisterFunc(env, exports, "extractRomFrame", ExtractRomFrameNapi);

    // 2. 注册 XComponent 回调：模块 exports 上挂有原生组件实例
    napi_value exportInstance = nullptr;
    if (napi_get_named_property(env, exports, OH_NATIVE_XCOMPONENT_OBJ, &exportInstance) == napi_ok
        && exportInstance != nullptr) {
        OH_NativeXComponent* xcomponent = nullptr;
        if (napi_unwrap(env, exportInstance, reinterpret_cast<void**>(&xcomponent)) == napi_ok
            && xcomponent != nullptr) {
            // 回调表为静态存储：surface 生命周期由 ArkTS 保证长于本模块
            static OH_NativeXComponent_Callback callback;
            callback.OnSurfaceCreated = OnSurfaceCreatedCB;
            callback.OnSurfaceChanged = OnSurfaceChangedCB;
            callback.OnSurfaceDestroyed = OnSurfaceDestroyedCB;
            callback.DispatchTouchEvent = DispatchTouchEventCB;
            OH_NativeXComponent_RegisterCallback(xcomponent, &callback);
        }
    }
    return exports;
}
EXTERN_C_END

// NAPI 模块描述符：模块名与 ArkTS import 的库名对应
static napi_module retrohostModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = InitModule,
    .nm_modname = "retrohost",
    .nm_priv = nullptr,
    .reserved = { 0 },
};

// 模块自动注册宏：so 加载时由 runtime 调用注册
extern "C" __attribute__((constructor)) void RegisterRetrohostModule(void)
{
    napi_module_register(&retrohostModule);
}
