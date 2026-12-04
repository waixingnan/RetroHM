# ============================================================================
# Genesis Plus GX（MD）核心构建规则
# 转译自上游 Makefile.libretro + libretro/Makefile.common：
#   - HAVE_CHD=0 / HAVE_CDROM=0：MVP 只跑卡带 ROM，不编译 libchcd/lzma/zstd 与 CD 链路
#   - USE_LIBTREMOR：内置 tremor 做 Ogg 解码（不依赖系统 libvorbis）
#   - FRONTEND_SUPPORTS_RGB565=1：使用 16BPP 渲染路径
#   - 内置 zlib-1.2.11 子集与 minimp3，无外部依赖
# ============================================================================
set(GPLUSGX_DIR ${CMAKE_CURRENT_SOURCE_DIR}/cores/gplusgx)

# 上游 GENPLUS_SRC_DIR 用 wildcard 收集核心各子目录源码，此处等价收集
file(GLOB GPLUSGX_CORE_SRCS     ${GPLUSGX_DIR}/core/*.c)
file(GLOB GPLUSGX_Z80_SRCS      ${GPLUSGX_DIR}/core/z80/*.c)
file(GLOB GPLUSGX_M68K_SRCS     ${GPLUSGX_DIR}/core/m68k/*.c)
file(GLOB GPLUSGX_NTSC_SRCS     ${GPLUSGX_DIR}/core/ntsc/*.c)
file(GLOB GPLUSGX_SOUND_SRCS    ${GPLUSGX_DIR}/core/sound/*.c)
file(GLOB GPLUSGX_MINIMP3_SRCS  ${GPLUSGX_DIR}/core/sound/minimp3/*.c)
file(GLOB GPLUSGX_INPUTHW_SRCS  ${GPLUSGX_DIR}/core/input_hw/*.c)
file(GLOB GPLUSGX_CDHW_SRCS     ${GPLUSGX_DIR}/core/cd_hw/*.c)
file(GLOB GPLUSGX_CARTHW_SRCS   ${GPLUSGX_DIR}/core/cart_hw/*.c)
file(GLOB GPLUSGX_SVP_SRCS      ${GPLUSGX_DIR}/core/cart_hw/svp/*.c)
# tremor（Ogg Vorbis 解码，SHARED_LIBVORBIS 未启用时编译内置版本）
file(GLOB GPLUSGX_TREMOR_SRCS   ${GPLUSGX_DIR}/core/sound/tremor/*.c)

add_library(genesis_plus_gx_libretro SHARED
    ${GPLUSGX_CORE_SRCS}
    ${GPLUSGX_Z80_SRCS}
    ${GPLUSGX_M68K_SRCS}
    ${GPLUSGX_NTSC_SRCS}
    ${GPLUSGX_SOUND_SRCS}
    ${GPLUSGX_MINIMP3_SRCS}
    ${GPLUSGX_INPUTHW_SRCS}
    ${GPLUSGX_CDHW_SRCS}
    ${GPLUSGX_CARTHW_SRCS}
    ${GPLUSGX_SVP_SRCS}
    ${GPLUSGX_TREMOR_SRCS}
    # 内置 zlib 子集（压缩 ROM 解压用）
    ${GPLUSGX_DIR}/libretro/deps/zlib-1.2.11/adler32.c
    ${GPLUSGX_DIR}/libretro/deps/zlib-1.2.11/crc32.c
    ${GPLUSGX_DIR}/libretro/deps/zlib-1.2.11/inffast.c
    ${GPLUSGX_DIR}/libretro/deps/zlib-1.2.11/inflate.c
    ${GPLUSGX_DIR}/libretro/deps/zlib-1.2.11/inftrees.c
    ${GPLUSGX_DIR}/libretro/deps/zlib-1.2.11/zutil.c
    # libretro 胶水层
    ${GPLUSGX_DIR}/libretro/libretro.c
    # 内嵌 libretro-common 基础设施
    ${GPLUSGX_DIR}/libretro/libretro-common/streams/file_stream.c
    ${GPLUSGX_DIR}/libretro/libretro-common/streams/file_stream_transforms.c
    ${GPLUSGX_DIR}/libretro/libretro-common/compat/fopen_utf8.c
    ${GPLUSGX_DIR}/libretro/libretro-common/compat/compat_snprintf.c
    ${GPLUSGX_DIR}/libretro/libretro-common/compat/compat_strl.c
    ${GPLUSGX_DIR}/libretro/libretro-common/compat/compat_strcasestr.c
    ${GPLUSGX_DIR}/libretro/libretro-common/compat/compat_posix_string.c
    ${GPLUSGX_DIR}/libretro/libretro-common/encodings/encoding_utf.c
    ${GPLUSGX_DIR}/libretro/libretro-common/file/file_path.c
    ${GPLUSGX_DIR}/libretro/libretro-common/file/retro_dirent.c
    ${GPLUSGX_DIR}/libretro/libretro-common/lists/string_list.c
    ${GPLUSGX_DIR}/libretro/libretro-common/lists/dir_list.c
    ${GPLUSGX_DIR}/libretro/libretro-common/memmap/memalign.c
    ${GPLUSGX_DIR}/libretro/libretro-common/string/stdstring.c
    ${GPLUSGX_DIR}/libretro/libretro-common/vfs/vfs_implementation.c)

target_include_directories(genesis_plus_gx_libretro PRIVATE
    ${GPLUSGX_DIR}/core
    ${GPLUSGX_DIR}/core/z80
    ${GPLUSGX_DIR}/core/m68k
    ${GPLUSGX_DIR}/core/ntsc
    ${GPLUSGX_DIR}/core/sound
    ${GPLUSGX_DIR}/core/sound/minimp3
    ${GPLUSGX_DIR}/core/input_hw
    ${GPLUSGX_DIR}/core/cd_hw
    ${GPLUSGX_DIR}/core/cart_hw
    ${GPLUSGX_DIR}/core/cart_hw/svp
    ${GPLUSGX_DIR}/libretro
    ${GPLUSGX_DIR}/libretro/libretro-common/include)

# 上游 LIBRETRO_CFLAGS 全量宏转译（unix 分支：LSB_FIRST / HAVE_ZLIB / RGB565 / MAXROMSIZE 32MB）
target_compile_definitions(genesis_plus_gx_libretro PRIVATE
    # 上游关键宏：z80/m68k 的 opcode 函数用 INLINE 声明，必须显式给 static，
    # 否则 retro_inline.h 的默认裸 inline（C99 语义）不产生外部符号，链接报 cb_XX 未定义
    "INLINE=static inline"
    USE_LIBTREMOR
    USE_PER_SOUND_CHANNELS_CONFIG
    LSB_FIRST
    BYTE_ORDER=LITTLE_ENDIAN
    HAVE_ZLIB
    __LIBRETRO__
    USE_LIBRETRO_VFS
    M68K_OVERCLOCK_SHIFT=20
    Z80_OVERCLOCK_SHIFT=20
    HAVE_YM3438_CORE
    HAVE_OPLL_CORE
    MAXROMSIZE=33554432
    USE_16BPP_RENDERING
    FRONTEND_SUPPORTS_RGB565)

target_compile_options(genesis_plus_gx_libretro PRIVATE
    -fvisibility=hidden -O2 -DNDEBUG -fPIC
    -Wno-unused-variable -Wno-sign-compare)

target_link_libraries(genesis_plus_gx_libretro PRIVATE m)
