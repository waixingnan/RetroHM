# ============================================================================
# Gambatte（GB/GBC）核心构建规则
# 转译自上游 Makefile.libretro + Makefile.common：
#   - 关闭网络对战（HAVE_NETWORK=0，不编 net_serial.cpp）
#   - 开启 RGB565 视频输出（VIDEO_RGB565=1，对应上游默认）
#   - C++98、无异常无 RTTI，与上游 unix 构建一致
# ============================================================================
set(GAMBATTE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/cores/gambatte)

add_library(gambatte_libretro SHARED
    # libretro 胶水层（C）
    ${GAMBATTE_DIR}/libgambatte/libretro/gambatte_log.c
    ${GAMBATTE_DIR}/libgambatte/libretro/blipper.c
    ${GAMBATTE_DIR}/libgambatte/libretro/cc_resampler.c
    # 模拟器主体（C++）
    ${GAMBATTE_DIR}/libgambatte/src/bootloader.cpp
    ${GAMBATTE_DIR}/libgambatte/src/cpu.cpp
    ${GAMBATTE_DIR}/libgambatte/src/gambatte.cpp
    ${GAMBATTE_DIR}/libgambatte/src/initstate.cpp
    ${GAMBATTE_DIR}/libgambatte/src/interrupter.cpp
    ${GAMBATTE_DIR}/libgambatte/src/interruptrequester.cpp
    ${GAMBATTE_DIR}/libgambatte/src/gambatte-memory.cpp
    ${GAMBATTE_DIR}/libgambatte/src/sound.cpp
    ${GAMBATTE_DIR}/libgambatte/src/statesaver.cpp
    ${GAMBATTE_DIR}/libgambatte/src/tima.cpp
    ${GAMBATTE_DIR}/libgambatte/src/video.cpp
    ${GAMBATTE_DIR}/libgambatte/src/video_libretro.cpp
    ${GAMBATTE_DIR}/libgambatte/src/mem/cartridge.cpp
    ${GAMBATTE_DIR}/libgambatte/src/mem/cartridge_libretro.cpp
    ${GAMBATTE_DIR}/libgambatte/src/mem/huc3.cpp
    ${GAMBATTE_DIR}/libgambatte/src/mem/memptrs.cpp
    ${GAMBATTE_DIR}/libgambatte/src/mem/rtc.cpp
    ${GAMBATTE_DIR}/libgambatte/src/sound/channel1.cpp
    ${GAMBATTE_DIR}/libgambatte/src/sound/channel2.cpp
    ${GAMBATTE_DIR}/libgambatte/src/sound/channel3.cpp
    ${GAMBATTE_DIR}/libgambatte/src/sound/channel4.cpp
    ${GAMBATTE_DIR}/libgambatte/src/sound/duty_unit.cpp
    ${GAMBATTE_DIR}/libgambatte/src/sound/envelope_unit.cpp
    ${GAMBATTE_DIR}/libgambatte/src/sound/length_counter.cpp
    ${GAMBATTE_DIR}/libgambatte/src/video/ly_counter.cpp
    ${GAMBATTE_DIR}/libgambatte/src/video/lyc_irq.cpp
    ${GAMBATTE_DIR}/libgambatte/src/video/next_m0_time.cpp
    ${GAMBATTE_DIR}/libgambatte/src/video/ppu.cpp
    ${GAMBATTE_DIR}/libgambatte/src/video/sprite_mapper.cpp
    ${GAMBATTE_DIR}/libgambatte/libretro/libretro.cpp
    # 内嵌 libretro-common 基础设施（文件/VFS/编码等）
    ${GAMBATTE_DIR}/libgambatte/libretro-common/compat/compat_posix_string.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/compat/compat_snprintf.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/compat/compat_strcasestr.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/compat/compat_strl.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/compat/fopen_utf8.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/encodings/encoding_utf.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/file/file_path.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/file/file_path_io.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/streams/file_stream.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/streams/file_stream_transforms.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/string/stdstring.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/time/rtime.c
    ${GAMBATTE_DIR}/libgambatte/libretro-common/vfs/vfs_implementation.c)

# 头文件搜索路径（对应上游 INCFLAGS）
target_include_directories(gambatte_libretro PRIVATE
    ${GAMBATTE_DIR}/libgambatte/src
    ${GAMBATTE_DIR}/libgambatte/include
    ${GAMBATTE_DIR}/common
    ${GAMBATTE_DIR}/common/resample
    ${GAMBATTE_DIR}/libgambatte/libretro
    ${GAMBATTE_DIR}/libgambatte/libretro-common/include)

# 编译宏（对应上游 DEFINES：-D__LIBRETRO__ -DHAVE_STDINT_H -DHAVE_INTTYPES_H -DCC_RESAMPLER_NO_HIGHPASS -DVIDEO_RGB565）
target_compile_definitions(gambatte_libretro PRIVATE
    __LIBRETRO__
    HAVE_STDINT_H
    HAVE_INTTYPES_H
    CC_RESAMPLER_NO_HIGHPASS
    VIDEO_RGB565)

# 编译选项：C++98（仅 C++ 源文件，C 源文件用编译器默认）/ 无异常无 RTTI /
# 隐藏内部符号（retro_* 由 RETRO_API 声明为默认可见）
target_compile_options(gambatte_libretro PRIVATE
    $<$<COMPILE_LANGUAGE:CXX>:-std=gnu++98>
    -fno-exceptions -fno-rtti
    -fvisibility=hidden -O2 -DNDEBUG -fPIC)

target_link_libraries(gambatte_libretro PRIVATE m)
