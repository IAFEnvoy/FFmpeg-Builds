#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "$1" in
  8.1|9.0) branch="release/$1" ;;
  master) branch=master ;;
  *) exit 2 ;;
esac
version=$1
profile=${2:-minimal}
root=$PWD
work=$(mktemp -d)
export PKG_CONFIG_LIBDIR="$work/prefix/lib/pkgconfig"
export PKG_CONFIG_PATH=''
cross=x86_64-w64-mingw32-
x264=$(sed -n 's/^SCRIPT_COMMIT="\([a-f0-9]*\)"/\1/p' scripts.d/50-x264.sh)
[[ $x264 =~ ^[a-f0-9]{40}$ ]]
mkdir -p dist/bin "$work/x264"
: > dist/versions.txt
cd "$work/x264"
git init -q
git fetch --depth 1 https://github.com/mirror/x264.git "$x264"
git checkout -q FETCH_HEAD
./configure --host=x86_64-w64-mingw32 --cross-prefix="$cross" --prefix="$work/prefix" \
  --enable-static --disable-cli --disable-lavf --disable-swscale --bit-depth=8
make -j"$(nproc)"
make install
gpu=()
if [[ $profile == gpu ]]; then
  prefix="$work/prefix"
  # Follow the dependency pins used by the upstream image recipes.
  fetch_dep() {
    local name=$1 repo=$2 rev=$3
    [[ $rev =~ ^[0-9a-f]{40}$ ]]
    git init -q "$work/$name"
    git -C "$work/$name" fetch --filter=blob:none --depth 1 "$repo" "$rev"
    if [[ $name == amf ]]; then
      git -C "$work/$name" checkout FETCH_HEAD -- amf/public/include
    else
      git -C "$work/$name" checkout -q FETCH_HEAD
    fi
    echo "$name $rev" >> "$root/dist/versions.txt"
  }
  source "$root/scripts.d/50-ffnvcodec.sh"
  if [[ $version == 8.1 ]]; then SCRIPT_COMMIT=$SCRIPT_COMMIT2; fi
  fetch_dep nv "$SCRIPT_REPO" "$SCRIPT_COMMIT"
  make -C "$work/nv" PREFIX="$prefix" install
  source "$root/scripts.d/50-amf.sh"
  fetch_dep amf "$SCRIPT_REPO" "$SCRIPT_COMMIT"
  cp -r "$work/amf/amf/public/include" "$prefix/include/AMF"
  source "$root/scripts.d/50-onevpl.sh"
  fetch_dep vpl "$SCRIPT_REPO" "$SCRIPT_COMMIT"
  sed -i 's/^#if _MSC_VER < 1400$/#if defined(_MSC_VER) \&\& _MSC_VER < 1400/' "$work/vpl/libvpl/src/windows/mfx_dispatcher_defs.h"
  cmake -S "$work/vpl" -B "$work/vpl-build" -GNinja -DCMAKE_SYSTEM_NAME=Windows \
    -DCMAKE_SYSTEM_PROCESSOR=x86_64 -DCMAKE_C_COMPILER="${cross}gcc" -DCMAKE_CXX_COMPILER="${cross}g++" \
    -DCMAKE_RC_COMPILER="${cross}windres" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
    -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_DISPATCHER=ON -DBUILD_DEV=ON -DBUILD_PREVIEW=OFF \
    -DBUILD_TOOLS=OFF -DBUILD_TOOLS_ONEVPL_EXPERIMENTAL=OFF -DINSTALL_EXAMPLE_CODE=OFF \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTS=OFF
  cmake --build "$work/vpl-build" --target install -j "$(nproc)"
  echo 'Libs.private: -lstdc++' >> "$prefix/lib/pkgconfig/vpl.pc"
  gpu=(--extra-cflags="-I$prefix/include" --enable-amf --enable-ffnvcodec --enable-nvenc \
       --enable-libvpl --enable-d3d11va --enable-encoder=h264_nvenc,h264_qsv,h264_amf)
fi
cd "$work"
git clone -q --depth 1 --branch "$branch" https://github.com/FFmpeg/FFmpeg.git ffmpeg
cd ffmpeg
./configure --enable-cross-compile --target-os=mingw32 --arch=x86_64 --cross-prefix="$cross" \
  --pkg-config=pkg-config --pkg-config-flags=--static --extra-ldflags=-static \
  --enable-gpl --enable-version3 --enable-static --disable-shared --enable-small \
  --disable-debug --disable-doc --disable-autodetect --disable-network --disable-avdevice \
  --disable-ffplay --disable-ffprobe --disable-everything --enable-ffmpeg \
  --enable-libx264 --enable-encoder=libx264,aac --enable-decoder=rawvideo,pcm_f32le \
  --enable-protocol=file,pipe --enable-demuxer=rawvideo,pcm_f32le --enable-muxer=mp4 \
  "${gpu[@]}" \
  --enable-filter=scale,format,aresample,aformat,anull,null,trim,atrim \
  || { tail -100 ffbuild/config.log; exit 1; }
make -j"$(nproc)" ffmpeg.exe
"${cross}strip" --strip-all -o "$root/dist/bin/ffmpeg.exe" ffmpeg.exe
cp COPYING.GPLv3 "$root/dist/LICENSE.txt"
printf 'FFmpeg %s\nx264 %s\n' "$(git rev-parse HEAD)" "$x264" >> "$root/dist/versions.txt"
cp config.h config_components.h "$root/dist/"
