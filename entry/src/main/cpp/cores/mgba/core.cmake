# ============================================================================
# mGBA（GBA）核心构建规则
# 复用 mGBA 官方 CMake：开启 BUILD_LIBRETRO，关闭前端与可选依赖，只保留 GBA 核心。
# 产物：mgba_libretro.so（mGBA 的 libretro 目标 PREFIX 为空）
# ============================================================================
set(MGBA_DIR ${CMAKE_CURRENT_SOURCE_DIR}/cores/mgba)

set(BUILD_LIBRETRO ON CACHE BOOL "" FORCE)
set(SKIP_LIBRARY ON CACHE BOOL "" FORCE)
set(BUILD_QT OFF CACHE BOOL "" FORCE)
set(BUILD_SDL OFF CACHE BOOL "" FORCE)
set(BUILD_GL OFF CACHE BOOL "" FORCE)
set(BUILD_GLES2 OFF CACHE BOOL "" FORCE)
set(BUILD_GLES3 OFF CACHE BOOL "" FORCE)
set(BUILD_EPOXY OFF CACHE BOOL "" FORCE)
set(USE_EPOXY OFF CACHE BOOL "" FORCE)
set(USE_FFMPEG OFF CACHE BOOL "" FORCE)
set(USE_ZLIB OFF CACHE BOOL "" FORCE)
set(USE_PNG OFF CACHE BOOL "" FORCE)
set(USE_SQLITE3 OFF CACHE BOOL "" FORCE)
set(USE_MINIZIP OFF CACHE BOOL "" FORCE)
set(USE_LZMA OFF CACHE BOOL "" FORCE)
set(USE_LIBZIP OFF CACHE BOOL "" FORCE)
set(ENABLE_SCRIPTING OFF CACHE BOOL "" FORCE)
set(ENABLE_DEBUGGERS OFF CACHE BOOL "" FORCE)
set(BUILD_SUITE OFF CACHE BOOL "" FORCE)
set(BUILD_MAINTAINER_TOOLS OFF CACHE BOOL "" FORCE)
set(DISABLE_DEPS ON CACHE BOOL "" FORCE)
set(DISABLE_FRONTENDS ON CACHE BOOL "" FORCE)
set(M_CORE_GBA ON CACHE BOOL "" FORCE)
set(M_CORE_GB OFF CACHE BOOL "" FORCE)

add_subdirectory(${MGBA_DIR} ${CMAKE_CURRENT_BINARY_DIR}/mgba)

# OHOS 的 time.h 需 _GNU_SOURCE 才声明 localtime_r 等 POSIX 接口
if(TARGET mgba_libretro)
    target_compile_definitions(mgba_libretro PRIVATE _GNU_SOURCE)
    target_compile_options(mgba_libretro PRIVATE
        -Wno-error=implicit-function-declaration
        # hvigor Debug 默认 -O0，GBA 模拟在 -O0 下只有 ~30fps；
        # 对齐其他核心显式开 -O3（mGBA 官方 libretro 构建同样使用 -O3）
        -O3 -ffast-math -DNDEBUG -fvisibility=hidden -fPIC)
endif()
