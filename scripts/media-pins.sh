#!/usr/bin/env bash
# Pinned versions and checksums of ffmpeg, the JPEG XL programs, the libraries
# linked into them, and the tools that build them. Sourced by build-ffmpeg.sh, pack-ffmpeg-sources.sh
# and release.sh, so they can't drift apart.
#
# Only variable assignments here: this is sourced, never run.
#
# To bump one: set the version, URL and hash, run scripts/build-ffmpeg.sh, then
# every test. The hashes match Homebrew's formulas for the same tarballs
# (Meson's and CMake's: their GitHub releases).

FFMPEG_VERSION="9.1"
FFMPEG_URL="https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz"
FFMPEG_SHA256="1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433"

# Linked into ffmpeg and ffprobe. None of them is GPL or nonfree.
# LAME, the MP3 encoder (LGPL).
LAME_VERSION="4.1"
LAME_URL="https://downloads.sourceforge.net/project/lame/lame/$LAME_VERSION/lame-$LAME_VERSION.tar.gz"
LAME_SHA256="9e429838b6f7d222c1c8b13aba22adf51a3dbb5e85ef835a1a9dc3d17967bb11"
# dav1d, the AV1 decoder (BSD).
DAV1D_VERSION="1.6.0"
DAV1D_URL="https://code.videolan.org/videolan/dav1d/-/archive/$DAV1D_VERSION/dav1d-$DAV1D_VERSION.tar.bz2"
DAV1D_SHA256="5df52713ac44bb3465aa423ff6000974a783ff09d6b0bff4099488ea30bdc061"
# SVT-AV1, the AV1 encoder (BSD, with the AOM patent licence).
SVTAV1_VERSION="4.3.0"
SVTAV1_URL="https://gitlab.com/AOMediaCodec/SVT-AV1/-/archive/v$SVTAV1_VERSION/SVT-AV1-v$SVTAV1_VERSION.tar.bz2"
SVTAV1_SHA256="9223ce06e6172ad41357ed23b3b00f036e03794b86b0e20ea9ccb3f648b8955d"
# libvpx, the VP9 encoder (BSD).
VPX_VERSION="1.17.0"
VPX_URL="https://github.com/webmproject/libvpx/archive/refs/tags/v$VPX_VERSION.tar.gz"
VPX_SHA256="1020f184046187baa2985dbde38e0691f49c44088bca7a1842b0236c6081dc0a"
# libopus, the Opus encoder (BSD).
OPUS_VERSION="1.6.1"
OPUS_URL="https://ftp.osuosl.org/pub/xiph/releases/opus/opus-$OPUS_VERSION.tar.gz"
OPUS_SHA256="6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1"
# libvorbis, the Vorbis encoder (BSD), and libogg, which it needs (BSD):
# ffmpeg's own Vorbis encoder is an experiment that sounds worse.
OGG_VERSION="1.3.6"
OGG_URL="https://ftp.osuosl.org/pub/xiph/releases/ogg/libogg-$OGG_VERSION.tar.gz"
OGG_SHA256="83e6704730683d004d20e21b8f7f55dcb3383cdf84c0daedf30bde175f774638"
VORBIS_VERSION="1.3.7"
VORBIS_URL="https://ftp.osuosl.org/pub/xiph/releases/vorbis/libvorbis-$VORBIS_VERSION.tar.xz"
VORBIS_SHA256="b33cc4934322bcbf6efcbacf49e3ca01aadbea4114ec9589d1b1e9d20f72954b"
# libwebp, for animated WebP (BSD).
WEBP_VERSION="1.6.0"
WEBP_URL="https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-$WEBP_VERSION.tar.gz"
WEBP_SHA256="e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564"
# libass draws subtitles onto the picture (ISC); it needs the next three:
# FreeType (FreeType License), FriBidi (LGPL) and HarfBuzz (Old MIT).
ASS_VERSION="0.17.5"
ASS_URL="https://github.com/libass/libass/releases/download/$ASS_VERSION/libass-$ASS_VERSION.tar.xz"
ASS_SHA256="2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc"
FREETYPE_VERSION="2.15.0"
FREETYPE_URL="https://downloads.sourceforge.net/project/freetype/freetype2/$FREETYPE_VERSION/freetype-$FREETYPE_VERSION.tar.xz"
FREETYPE_SHA256="93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5"
FRIBIDI_VERSION="1.0.18"
FRIBIDI_URL="https://github.com/fribidi/fribidi/releases/download/v$FRIBIDI_VERSION/fribidi-$FRIBIDI_VERSION.tar.xz"
FRIBIDI_SHA256="1de5e8073d035388b71d0b2d452b1da1f8caeea8a7702997b401fe1b6250727f"
HARFBUZZ_VERSION="15.2.0"
HARFBUZZ_URL="https://github.com/harfbuzz/harfbuzz/releases/download/$HARFBUZZ_VERSION/harfbuzz-$HARFBUZZ_VERSION.tar.xz"
HARFBUZZ_SHA256="e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb"

# libjxl's cjxl and djxl, which write JPEG XL (BSD): macOS only reads it.
# Linked into them: Highway (BSD), Brotli (MIT) and Little CMS (MIT).
JXL_VERSION="0.13.0"
JXL_URL="https://github.com/libjxl/libjxl/archive/refs/tags/v$JXL_VERSION.tar.gz"
JXL_SHA256="24d18c9af2d1f5a17730b3f8d3f70a5c16e5ac303f5d9d5fe9dc00cf7ca82af2"
HIGHWAY_VERSION="1.4.0"
HIGHWAY_URL="https://github.com/google/highway/archive/refs/tags/$HIGHWAY_VERSION.tar.gz"
HIGHWAY_SHA256="e72241ac9524bb653ae52ced768b508045d4438726a303f10181a38f764a453c"
BROTLI_VERSION="1.2.1"
BROTLI_URL="https://github.com/google/brotli/archive/refs/tags/v$BROTLI_VERSION.tar.gz"
BROTLI_SHA256="98d35d11a78dc453aebb7d10c3748f3f73ff78c8267c0dc697b8631f67bf7e8f"
LCMS_VERSION="2.20"
LCMS_URL="https://downloads.sourceforge.net/project/lcms/lcms/$LCMS_VERSION/lcms2-$LCMS_VERSION.tar.gz"
LCMS_SHA256="18ff5504fa9cc8a2b1f3591180d90ead16c8a2ea78e530523b46eab70e1ca6b9"

# Used only while building, never bundled: NASM assembles the Intel code,
# Meson, Ninja and CMake build some of the libraries, pkgconf tells ffmpeg's
# configure where they are.
# From a mirror: nasm.us turns away GitHub's build machines now and then.
NASM_URL="https://ftp.osuosl.org/pub/blfs/conglomeration/nasm/nasm-3.02.tar.xz"
NASM_SHA256="87336eba53b4acfe917424ab5d500d2b0054d9f5148d35c2273ccf2cfb712f0d"
# Meson 1.11 is the last to run on the python3 Xcode brings (3.9); 1.12 needs 3.10.
MESON_URL="https://github.com/mesonbuild/meson/releases/download/1.11.2/meson-1.11.2.tar.gz"
MESON_SHA256="698feae069cef3ecd4d7aaf281d7df359bdfcf555a9a1564383d3b913fa8a736"
NINJA_URL="https://github.com/ninja-build/ninja/archive/refs/tags/v1.13.2.tar.gz"
NINJA_SHA256="974d6b2f4eeefa25625d34da3cb36bdcebe7fbce40f4c16ac0835fd1c0cbae17"
PKGCONF_URL="https://distfiles.ariadne.space/pkgconf/pkgconf-3.0.11.tar.xz"
PKGCONF_SHA256="d0cd841bc8e55b9da888106c00dc256d05b7d1d8e5a46f4be4eb4c5125bd2dc4"
# The ready-made CMake: building it from source takes longer than everything else.
CMAKE_URL="https://github.com/Kitware/CMake/releases/download/v4.5.2/cmake-4.5.2-macos-universal.tar.gz"
CMAKE_SHA256="55d0cc30ab949dfa074a84cce5b90b45554ed035e032cd6470bc8dae09e86778"
