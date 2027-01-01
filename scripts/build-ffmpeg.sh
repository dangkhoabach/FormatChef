#!/usr/bin/env bash
# Builds the programs bundled in Contents/Resources/bin from pinned sources
# (scripts/media-pins.sh) into vendor/binaries/: ffmpeg and ffprobe, and cjxl
# and djxl for JPEG XL. Each is one file holding an arm64 and an x86_64 build;
# release.sh splits them, one chip per disk image.
#
# LGPL only: no --enable-gpl, no nonfree parts, nothing found on the Mac by
# itself (--disable-autodetect). H.264, HEVC and ProRes are encoded by Apple's
# VideoToolbox.
#
# No network: FormatChef works on files, and media files are untrusted input.
# The formats that point at other files (playlists, manifests) and the capture
# devices are left out for the same reason. lavfi stays: the tests draw their
# clips with it.
#
# Needs Xcode's command line tools, which bring python3 for Meson. Does nothing
# when the pins and this script have not changed since the last build.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=media-pins.sh
source scripts/media-pins.sh

ROOT=$PWD
WORK="$ROOT/build/ffmpeg"
OUT="$ROOT/vendor/binaries"
PROGRAMS=(ffmpeg ffprobe)
JXL_PROGRAMS=(cjxl djxl)
DEPLOYMENT_TARGET="14.0"
JOBS=$(sysctl -n hw.ncpu)
ARCHS=(arm64 x86_64)

STAMP=$(cat scripts/media-pins.sh scripts/build-ffmpeg.sh | shasum -a 256 | awk '{print $1}')
if [ -x "$OUT/ffmpeg" ] && [ -x "$OUT/ffprobe" ] && [ -x "$OUT/cjxl" ] && [ -x "$OUT/djxl" ] && [ "$(cat "$OUT/stamp" 2>/dev/null)" = "$STAMP" ]; then
  echo "  ffmpeg: up to date ($("$OUT/ffmpeg" -version | head -1))"
  exit 0
fi

mkdir -p "$WORK/downloads" "$WORK/src" "$OUT"

# Downloads a file once and checks it against its pinned hash every time.
fetch() {
  local url=$1 sha=$2
  local file="$WORK/downloads/$(basename "$url")"
  if [ ! -f "$file" ] || [ "$(shasum -a 256 "$file" | awk '{print $1}')" != "$sha" ]; then
    echo "==> Downloading $(basename "$url")" >&2
    curl -fL --silent --show-error --retry 3 -o "$file.part" "$url"
    local actual
    actual=$(shasum -a 256 "$file.part" | awk '{print $1}')
    if [ "$actual" != "$sha" ]; then
      rm -f "$file.part"
      echo "Error: $(basename "$url") has SHA-256 $actual, expected $sha" >&2
      exit 1
    fi
    mv "$file.part" "$file"
  fi
  echo "$file"
}

# Unpacks a tarball into src/<name>, dropping its top folder.
unpack() {
  local name=$1 tarball
  tarball=$(fetch "$2" "$3")
  rm -rf "$WORK/src/$name"
  mkdir -p "$WORK/src/$name"
  tar -xf "$tarball" -C "$WORK/src/$name" --strip-components 1
}

unpack ffmpeg "$FFMPEG_URL" "$FFMPEG_SHA256"
unpack lame "$LAME_URL" "$LAME_SHA256"
unpack dav1d "$DAV1D_URL" "$DAV1D_SHA256"
unpack svtav1 "$SVTAV1_URL" "$SVTAV1_SHA256"
unpack vpx "$VPX_URL" "$VPX_SHA256"
unpack opus "$OPUS_URL" "$OPUS_SHA256"
unpack ogg "$OGG_URL" "$OGG_SHA256"
unpack vorbis "$VORBIS_URL" "$VORBIS_SHA256"
unpack webp "$WEBP_URL" "$WEBP_SHA256"
unpack ass "$ASS_URL" "$ASS_SHA256"
unpack freetype "$FREETYPE_URL" "$FREETYPE_SHA256"
unpack fribidi "$FRIBIDI_URL" "$FRIBIDI_SHA256"
unpack harfbuzz "$HARFBUZZ_URL" "$HARFBUZZ_SHA256"
unpack jxl "$JXL_URL" "$JXL_SHA256"
unpack highway "$HIGHWAY_URL" "$HIGHWAY_SHA256"
unpack brotli "$BROTLI_URL" "$BROTLI_SHA256"
unpack lcms "$LCMS_URL" "$LCMS_SHA256"
unpack nasm "$NASM_URL" "$NASM_SHA256"
unpack meson "$MESON_URL" "$MESON_SHA256"
unpack ninja "$NINJA_URL" "$NINJA_SHA256"
unpack pkgconf "$PKGCONF_URL" "$PKGCONF_SHA256"
unpack cmake "$CMAKE_URL" "$CMAKE_SHA256"

# Runs a build step quietly, showing its output only when it fails: the
# sources' own warnings are not ours to fix and would bury real errors.
quiet() {
  local log
  log=$(mktemp)
  "$@" >"$log" 2>&1 || { tail -60 "$log" >&2; rm -f "$log"; exit 1; }
  rm -f "$log"
}

echo "==> Build tools for this Mac"
TOOLS="$WORK/tools"
rm -rf "$TOOLS"
mkdir -p "$TOOLS"
(
  cd "$WORK/src/nasm"
  quiet ./configure
  quiet make -j"$JOBS" nasm
)
(
  cd "$WORK/src/ninja"
  quiet python3 configure.py --bootstrap
)
(
  cd "$WORK/src/pkgconf"
  quiet ./configure --disable-shared
  quiet make -j"$JOBS"
)
ln -s "$WORK/src/nasm/nasm" "$WORK/src/ninja/ninja" "$WORK/src/pkgconf/pkgconf" "$TOOLS/"
ln -s pkgconf "$TOOLS/pkg-config"
# Found on the PATH rather than by their full paths, which ffmpeg would record.
export PATH="$TOOLS:$WORK/src/cmake/CMake.app/Contents/bin:$PATH"
# Only the libraries built here are ever found, never Homebrew's.
export PKG_CONFIG_LIBDIR=/nonexistent

for arch in "${ARCHS[@]}"; do
  prefix="$WORK/$arch-prefix"
  build="$WORK/$arch"
  rm -rf "$prefix" "$build"
  mkdir -p "$build"/{lame,opus,webp,vpx,ass,lcms,ffmpeg}
  case $arch in
    arm64) host=aarch64-apple-darwin cpu=aarch64 ;;
    x86_64) host=x86_64-apple-darwin cpu=x86_64 ;;
  esac
  # The prefix map keeps this Mac's folders out of the libraries' messages.
  flags="-arch $arch -mmacosx-version-min=$DEPLOYMENT_TARGET"
  cflags="$flags -O2 -ffile-prefix-map=$WORK=."
  export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"

  cat > "$build/cross.txt" <<CROSS
[binaries]
c = ['clang', '-arch', '$arch']
cpp = ['clang++', '-arch', '$arch']
ar = 'ar'
strip = 'strip'
nasm = 'nasm'
pkg-config = 'pkgconf'

[built-in options]
c_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET', '-ffile-prefix-map=$WORK=.']
cpp_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET', '-ffile-prefix-map=$WORK=.']
c_link_args = ['-arch', '$arch', '-mmacosx-version-min=$DEPLOYMENT_TARGET']
cpp_link_args = ['-arch', '$arch', '-mmacosx-version-min=$DEPLOYMENT_TARGET']

[host_machine]
system = 'darwin'
cpu_family = '$cpu'
cpu = '$cpu'
endian = 'little'
CROSS

  meson_library() {
    local name=$1
    shift
    quiet python3 "$WORK/src/meson/meson.py" setup "$build/$name" "$WORK/src/$name" \
      --cross-file "$build/cross.txt" --prefix "$prefix" --libdir lib \
      --buildtype release --default-library static --wrap-mode nodownload "$@"
    quiet ninja -C "$build/$name" install
  }
  configure_library() {
    local name=$1
    shift
    (
      cd "$build/$name"
      quiet "$WORK/src/$name/configure" --host="$host" --prefix="$prefix" \
        --disable-shared --enable-static "$@" \
        CC=clang CFLAGS="$cflags" LDFLAGS="$flags"
      quiet make -j"$JOBS"
      quiet make install
    )
  }

  cmake_library() {
    local name=$1
    shift
    quiet cmake -S "$WORK/src/$name" -B "$build/$name" -G Ninja \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib \
      -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_SYSTEM_PROCESSOR="$arch" -DCMAKE_OSX_ARCHITECTURES="$arch" \
      -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" -DCMAKE_PREFIX_PATH="$prefix" \
      -DCMAKE_C_FLAGS="-ffile-prefix-map=$WORK=." -DCMAKE_CXX_FLAGS="-ffile-prefix-map=$WORK=." \
      -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF "$@"
  }

  echo "==> dav1d $DAV1D_VERSION for $arch"
  meson_library dav1d -Denable_tools=false -Denable_tests=false

  echo "==> LAME $LAME_VERSION for $arch"
  configure_library lame --disable-frontend --disable-decoder

  echo "==> Opus $OPUS_VERSION for $arch"
  configure_library opus --disable-doc --disable-extra-programs

  # Its CMake files are older than what CMake 4 still takes by itself.
  echo "==> libvorbis $VORBIS_VERSION with libogg for $arch"
  cmake_library ogg -DINSTALL_DOCS=OFF
  quiet ninja -C "$build/ogg" install
  cmake_library vorbis -DCMAKE_POLICY_VERSION_MINIMUM=3.10
  quiet ninja -C "$build/vorbis" install

  echo "==> libwebp $WEBP_VERSION for $arch"
  configure_library webp --disable-png --disable-jpeg --disable-tiff --disable-gif \
    --disable-gl --disable-sdl --disable-wic --enable-libwebpmux --disable-libwebpextras

  echo "==> SVT-AV1 $SVTAV1_VERSION for $arch"
  cmake_library svtav1 -DCMAKE_ASM_NASM_COMPILER=nasm -DBUILD_APPS=OFF -DSVT_AV1_LTO=OFF
  quiet ninja -C "$build/svtav1" install

  # libvpx keeps its configure line in the library, so its prefix is relative.
  echo "==> libvpx $VPX_VERSION for $arch"
  (
    cd "$build/vpx"
    CC=clang CXX=clang++ LD=clang quiet ../../src/vpx/configure \
      --target="$arch-darwin23-gcc" --prefix="../../$arch-prefix" \
      --disable-shared --enable-static --enable-pic --enable-vp9-highbitdepth \
      --disable-examples --disable-tools --disable-docs --disable-unit-tests \
      --extra-cflags="-mmacosx-version-min=$DEPLOYMENT_TARGET"
    quiet make -j"$JOBS"
    quiet make install
  )

  echo "==> libass $ASS_VERSION with FreeType, FriBidi and HarfBuzz for $arch"
  meson_library freetype -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled -Dzlib=disabled
  meson_library fribidi -Ddocs=false -Dtests=false -Dbin=false
  meson_library harfbuzz -Dauto_features=disabled -Dtests=disabled -Ddocs=disabled -Dutilities=disabled
  configure_library ass --disable-fontconfig --disable-libunibreak --disable-test --disable-profile

  # Built without the libraries for other picture formats: FormatChef hands the
  # programs plain pixels, or a JPEG to pack without loss.
  echo "==> libjxl $JXL_VERSION with Highway, Brotli and Little CMS for $arch"
  cmake_library brotli
  quiet ninja -C "$build/brotli" install
  cmake_library highway -DHWY_ENABLE_TESTS=OFF -DHWY_ENABLE_EXAMPLES=OFF -DHWY_ENABLE_CONTRIB=OFF
  quiet ninja -C "$build/highway" install
  configure_library lcms --without-jpeg --without-tiff
  cmake_library jxl -DJPEGXL_VERSION="$JXL_VERSION" \
    -DJPEGXL_FORCE_SYSTEM_BROTLI=ON -DJPEGXL_FORCE_SYSTEM_HWY=ON -DJPEGXL_FORCE_SYSTEM_LCMS2=ON \
    -DJPEGXL_ENABLE_{SKCMS,SJPEG,OPENEXR,JPEGLI,DOXYGEN,MANPAGES,BENCHMARK,EXAMPLES,JNI,PLUGINS,DEVTOOLS}=OFF \
    -DJPEGXL_BUNDLE_LIBPNG=OFF -DCMAKE_DISABLE_FIND_PACKAGE_{PNG,JPEG,GIF}=ON
  quiet ninja -C "$build/jxl" "${JXL_PROGRAMS[@]}"

  # Built inside its own copy of the source and pointed at the libraries by a
  # relative path: ffmpeg -buildconf shows its configure line to anyone, so it
  # must not carry this Mac's folders. No --prefix for the same reason; nothing
  # is installed. -liconv: macOS keeps iconv in its own library, which configure
  # misses when cross-compiling.
  echo "==> FFmpeg $FFMPEG_VERSION for $arch"
  cp -R "$WORK/src/ffmpeg/." "$build/ffmpeg"
  (
    cd "$build/ffmpeg"
    quiet ./configure \
      --enable-cross-compile --target-os=darwin --arch="$arch" --cc=clang \
      --extra-cflags="$flags -I../../$arch-prefix/include" --extra-ldflags="$flags -L../../$arch-prefix/lib" \
      --extra-libs=-liconv --pkg-config=pkgconf --pkg-config-flags=--static \
      --disable-autodetect --disable-debug --disable-doc --disable-ffplay \
      --enable-static --disable-shared \
      --disable-network \
      --disable-demuxer=concat,dash,hls,imf,sdp,webm_dash_manifest \
      --disable-outdevs --disable-indevs --enable-indev=lavfi \
      --enable-pthreads --enable-zlib --enable-bzlib --enable-iconv \
      --enable-videotoolbox --enable-audiotoolbox \
      --enable-libmp3lame --enable-libdav1d --enable-libsvtav1 --enable-libvpx \
      --enable-libopus --enable-libvorbis --enable-libwebp --enable-libass
    quiet make -j"$JOBS" "${PROGRAMS[@]}"
  )
  mkdir "$build/bin"
  for program in "${PROGRAMS[@]}"; do cp "$build/ffmpeg/$program" "$build/bin/"; done
  for program in "${JXL_PROGRAMS[@]}"; do cp "$build/jxl/tools/$program" "$build/bin/"; done
  for program in "${PROGRAMS[@]}" "${JXL_PROGRAMS[@]}"; do
    strip -x "$build/bin/$program"
    [ "$(lipo -archs "$build/bin/$program")" = "$arch" ] || {
      echo "Error: the $arch $program is not $arch only." >&2
      exit 1
    }
  done
done

for program in "${PROGRAMS[@]}" "${JXL_PROGRAMS[@]}"; do
  lipo -create "$WORK/arm64/bin/$program" "$WORK/x86_64/bin/$program" -output "$OUT/$program"
  chmod +x "$OUT/$program"
done
for program in "${PROGRAMS[@]}"; do
  # A GPL or nonfree part could not be shipped the way the app ships ffmpeg.
  if "$OUT/$program" -hide_banner -buildconf | grep -qE -- '--enable-(gpl|nonfree|version3)'; then
    echo "Error: $program was configured with GPL, nonfree or version 3 parts." >&2
    exit 1
  fi
  if "$OUT/$program" -hide_banner -protocols | grep -qE '^ *(ftp|http|https|rtmp|rtp|tcp|tls|udp|unix)$'; then
    echo "Error: $program can open network connections." >&2
    exit 1
  fi
done
for program in "${PROGRAMS[@]}" "${JXL_PROGRAMS[@]}"; do
  # Only what comes with macOS may be linked dynamically.
  if otool -L "$OUT/$program" | grep '^	' | grep -vqE '^	(/usr/lib/|/System/Library/)'; then
    echo "Error: $program needs a library that is not part of macOS." >&2
    exit 1
  fi
  if strings -a "$OUT/$program" | grep -qF "$ROOT"; then
    echo "Error: $program holds this Mac's folder $ROOT." >&2
    exit 1
  fi
done
echo "$STAMP" > "$OUT/stamp"
echo "  ffmpeg: $("$OUT/ffmpeg" -version | head -1) ($(lipo -archs "$OUT/ffmpeg"), with ffprobe, cjxl and djxl)"
