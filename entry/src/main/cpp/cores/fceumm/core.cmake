# ============================================================================
# FCEUmm（NES）核心构建规则
# 转译自上游 Makefile.libretro + Makefile.common：
#   - WANT_32BPP=1（unix 默认）：前端支持 XRGB8888（FRONTEND_SUPPORTS_RGB888）
#   - HAVE_NTSC=1：编译 NTSC 视频滤镜
#   - HAVE_HDPACK=0：MVP 裁剪，不编译 HD 材质包（png/webp/vorbis 等解码链）
#   - boards/ 与 input/ 目录源码为通配收集（上游同样用 wildcard）
# ============================================================================
set(FCEUMM_DIR ${CMAKE_CURRENT_SOURCE_DIR}/cores/fceumm)

# 上游 SOURCES_C := $(wildcard boards/*.c input/*.c) —— 此处等价收集
file(GLOB FCEUMM_BOARD_SRCS ${FCEUMM_DIR}/src/boards/*.c)
file(GLOB FCEUMM_INPUT_SRCS ${FCEUMM_DIR}/src/input/*.c)

add_library(fceumm_libretro SHARED
    ${FCEUMM_BOARD_SRCS}
    ${FCEUMM_INPUT_SRCS}
    # NTSC 视频滤镜
    ${FCEUMM_DIR}/src/ntsc/nes_ntsc.c
    # libretro 胶水层
    ${FCEUMM_DIR}/src/drivers/libretro/libretro.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro_dipswitch.c
    # 模拟器主体
    ${FCEUMM_DIR}/src/cart.c
    ${FCEUMM_DIR}/src/cheat.c
    ${FCEUMM_DIR}/src/crc32.c
    ${FCEUMM_DIR}/src/fceu-endian.c
    ${FCEUMM_DIR}/src/fceu-memory.c
    ${FCEUMM_DIR}/src/fceu.c
    ${FCEUMM_DIR}/src/fds.c
    ${FCEUMM_DIR}/src/fds_apu.c
    ${FCEUMM_DIR}/src/file.c
    ${FCEUMM_DIR}/src/filter.c
    ${FCEUMM_DIR}/src/general.c
    ${FCEUMM_DIR}/src/input.c
    ${FCEUMM_DIR}/src/md5.c
    ${FCEUMM_DIR}/src/nsf.c
    ${FCEUMM_DIR}/src/palette.c
    ${FCEUMM_DIR}/src/ppu.c
    ${FCEUMM_DIR}/src/sound.c
    ${FCEUMM_DIR}/src/state.c
    ${FCEUMM_DIR}/src/video.c
    ${FCEUMM_DIR}/src/vsuni.c
    ${FCEUMM_DIR}/src/ines.c
    ${FCEUMM_DIR}/src/unif.c
    ${FCEUMM_DIR}/src/x6502.c
    # 内嵌 libretro-common 基础设施
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/compat/compat_posix_string.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/compat/compat_snprintf.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/compat/compat_strcasestr.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/compat/compat_strl.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/compat/fopen_utf8.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/encodings/encoding_utf.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/file/file_path.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/file/file_path_io.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/streams/file_stream.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/streams/file_stream_transforms.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/string/stdstring.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/time/rtime.c
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/vfs/vfs_implementation.c)

target_include_directories(fceumm_libretro PRIVATE
    ${FCEUMM_DIR}/src/drivers/libretro
    ${FCEUMM_DIR}/src/drivers/libretro/libretro-common/include
    ${FCEUMM_DIR}/src
    ${FCEUMM_DIR}/src/input
    ${FCEUMM_DIR}/src/boards
    ${FCEUMM_DIR}/src/ntsc)

# 上游 COREDEFINES：__LIBRETRO__ / PATH_MAX=1024 / FCEU_VERSION_NUMERIC=9900
# unix 平台 WANT_32BPP=1 → FRONTEND_SUPPORTS_RGB888；HAVE_NTSC=1 → HAVE_NTSC_FILTER
target_compile_definitions(fceumm_libretro PRIVATE
    __LIBRETRO__
    PATH_MAX=1024
    FCEU_VERSION_NUMERIC=9900
    FRONTEND_SUPPORTS_RGB888
    HAVE_NTSC_FILTER)

target_compile_options(fceumm_libretro PRIVATE
    -fvisibility=hidden -O2 -DNDEBUG -fPIC
    -Wno-write-strings -Wno-sign-compare -Wno-undef)

target_link_libraries(fceumm_libretro PRIVATE m)
