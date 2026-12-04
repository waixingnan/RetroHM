# ============================================================================
# Snes9x（SFC）核心构建规则
# 转译自上游 libretro/Makefile + libretro/Makefile.common：
#   - C++98、无异常无 RTTI（HAVE_EXCEPTIONS=0）
#   - -fno-strict-aliasing：SNES 总线内存复用违反严格别名，必须关闭（上游注释）
#   - ALLOW_CPU_OVERCLOCK / SKIP_STDIO_REDEFINES 与上游一致
# ============================================================================
set(SNES9X_DIR ${CMAKE_CURRENT_SOURCE_DIR}/cores/snes9x)

add_library(snes9x_libretro SHARED
    # 协处理器与特殊芯片（C）
    ${SNES9X_DIR}/c4emu.c
    ${SNES9X_DIR}/msu1.c
    ${SNES9X_DIR}/zipfile.c
    ${SNES9X_DIR}/srtc.c
    ${SNES9X_DIR}/obc1.c
    ${SNES9X_DIR}/bsflash.c
    ${SNES9X_DIR}/tile.c
    ${SNES9X_DIR}/bsx.c
    ${SNES9X_DIR}/spc7110.c
    ${SNES9X_DIR}/fxemu.c
    ${SNES9X_DIR}/sdd1.c
    ${SNES9X_DIR}/seta.c
    ${SNES9X_DIR}/sa1hw.c
    ${SNES9X_DIR}/dsp.c
    ${SNES9X_DIR}/filter/snes_ntsc.c
    # 音频单元（C++）
    ${SNES9X_DIR}/apu/apu.cpp
    ${SNES9X_DIR}/apu/bapu/dsp/sdsp.cpp
    ${SNES9X_DIR}/apu/bapu/smp/smp.cpp
    ${SNES9X_DIR}/apu/bapu/smp/smp_state.cpp
    # 模拟器主体（C++）
    ${SNES9X_DIR}/cheats2.cpp
    ${SNES9X_DIR}/clip.cpp
    ${SNES9X_DIR}/controls.cpp
    ${SNES9X_DIR}/cpu.cpp
    ${SNES9X_DIR}/cpuexec.cpp
    ${SNES9X_DIR}/cpuops.cpp
    ${SNES9X_DIR}/crosshairs.cpp
    ${SNES9X_DIR}/dma.cpp
    ${SNES9X_DIR}/gfx.cpp
    ${SNES9X_DIR}/globals.cpp
    ${SNES9X_DIR}/loadzip.cpp
    ${SNES9X_DIR}/memmap.cpp
    ${SNES9X_DIR}/ppu.cpp
    ${SNES9X_DIR}/sa1.cpp
    ${SNES9X_DIR}/sa1cpu.cpp
    ${SNES9X_DIR}/snapshot.cpp
    ${SNES9X_DIR}/sha256.cpp
    ${SNES9X_DIR}/bml.cpp
    ${SNES9X_DIR}/fscompat.cpp
    ${SNES9X_DIR}/libretro/libretro.cpp
    # 内嵌 libretro-common 基础设施（含 vfs_hybrid / retro_dirent 等）
    ${SNES9X_DIR}/libretro/libretro-common/compat/compat_posix_string.c
    ${SNES9X_DIR}/libretro/libretro-common/compat/compat_strcasestr.c
    ${SNES9X_DIR}/libretro/libretro-common/compat/compat_snprintf.c
    ${SNES9X_DIR}/libretro/libretro-common/compat/compat_strl.c
    ${SNES9X_DIR}/libretro/libretro-common/compat/fopen_utf8.c
    ${SNES9X_DIR}/libretro/libretro-common/encodings/encoding_utf.c
    ${SNES9X_DIR}/libretro/libretro-common/encodings/encoding_crc32.c
    ${SNES9X_DIR}/libretro/libretro-common/encodings/encoding_deflate.c
    ${SNES9X_DIR}/libretro/libretro-common/features/features_cpu.c
    ${SNES9X_DIR}/libretro/libretro-common/file/file_path.c
    ${SNES9X_DIR}/libretro/libretro-common/file/file_path_io.c
    ${SNES9X_DIR}/libretro/libretro-common/streams/file_stream.c
    ${SNES9X_DIR}/libretro/libretro-common/streams/file_stream_transforms.c
    ${SNES9X_DIR}/libretro/libretro-common/string/rstrtod.c
    ${SNES9X_DIR}/libretro/libretro-common/string/stdstring.c
    ${SNES9X_DIR}/libretro/libretro-common/time/rtime.c
    ${SNES9X_DIR}/libretro/libretro-common/vfs/vfs_implementation.c
    ${SNES9X_DIR}/libretro/libretro-common/vfs/vfs_hybrid.c
    ${SNES9X_DIR}/libretro/libretro-common/file/retro_dirent.c)

target_include_directories(snes9x_libretro PRIVATE
    ${SNES9X_DIR}/libretro
    ${SNES9X_DIR}/libretro/libretro-common/include
    ${SNES9X_DIR}
    ${SNES9X_DIR}/apu
    ${SNES9X_DIR}/apu/bapu)

# 上游 DEFINES：__LIBRETRO__ / ALLOW_CPU_OVERCLOCK / SKIP_STDIO_REDEFINES / HAVE_STRINGS_H
target_compile_definitions(snes9x_libretro PRIVATE
    __LIBRETRO__
    ALLOW_CPU_OVERCLOCK
    SKIP_STDIO_REDEFINES
    HAVE_STRINGS_H)

target_compile_options(snes9x_libretro PRIVATE
    -fno-rtti -fno-exceptions
    -fno-strict-aliasing
    -fvisibility=hidden -O3 -DNDEBUG -fPIC
    -Wno-unused-parameter -Wno-missing-field-initializers)

target_link_libraries(snes9x_libretro PRIVATE m)
