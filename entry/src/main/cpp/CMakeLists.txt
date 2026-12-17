# ============================================================================
# RetroHM 原生构建脚本（入口）
# 职责：构建 5 个目标
#   1. retrohost                —— libretro 宿主（NAPI 模块，ArkTS 通过它驱动核心）
#   2. gambatte_libretro        —— GB/GBC 模拟核心（Gambatte）
#   3. fceumm_libretro          —— NES 模拟核心（FCEUmm）
#   4. snes9x_libretro          —— SFC 模拟核心（Snes9x）
#   5. genesis_plus_gx_libretro —— MD 模拟核心（Genesis Plus GX）
# 说明：4 个核心源码 vendor 在 cores/ 目录下，各自构建规则见 cores/<name>/core.cmake，
#       规则内容从上游 Makefile.libretro / Makefile.common 转译而来（单 ABI arm64-v8a）。
# ============================================================================
cmake_minimum_required(VERSION 3.16)
project(RetroHM)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

include_directories(${CMAKE_CURRENT_SOURCE_DIR})

# ---------- libretro 宿主（NAPI 模块） ----------
# retrohost.so 是 ArkTS 侧 import 'libretrohost.so' 的目标，
# 同时也是 XComponent(libraryname='retrohost') 的 surface 回调注册方。
add_library(retrohost SHARED
    host/libretro_host.cpp
    host/audio_renderer.cpp
    host/video_renderer.cpp
    host/gl_video_renderer.cpp
    host/frame_extractor.cpp
    host/napi_bridge.cpp)

target_include_directories(retrohost PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${CMAKE_CURRENT_SOURCE_DIR}/host)

target_link_libraries(retrohost PUBLIC
    libace_napi.z.so
    libace_ndk.z.so
    libnative_window.so
    libohaudio.so
    libhilog_ndk.z.so
    libEGL.so
    libGLESv3.so)

# hvigor Debug 构建默认给宿主 -O0，逐像素渲染/重采样循环慢约一个数量级
#（实测全屏填充 26ms/帧 → 掉帧）；此处显式覆盖为 -O2（调试信息保留）
target_compile_options(retrohost PRIVATE -O2)

# ---------- 4 个模拟核心 ----------
include(cores/gambatte/core.cmake)
include(cores/fceumm/core.cmake)
include(cores/mgba/core.cmake)
