#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "$1" in
  8.1|9.0) branch="release/$1" ;;
  master) branch=master ;;
  *) exit 2 ;;
esac
root=$PWD
work=$(mktemp -d)
export PKG_CONFIG_LIBDIR="$work/prefix/lib/pkgconfig"
export PKG_CONFIG_PATH=''
cross=x86_64-w64-mingw32-
x264=$(sed -n 's/^SCRIPT_COMMIT="\([a-f0-9]*\)"/\1/p' scripts.d/50-x264.sh)
[[ $x264 =~ ^[a-f0-9]{40}$ ]]
mkdir -p dist/bin "$work/x264"
cd "$work/x264"
git init -q
git fetch --depth 1 https://github.com/mirror/x264.git "$x264"
git checkout -q FETCH_HEAD
./configure --host=x86_64-w64-mingw32 --cross-prefix="$cross" --prefix="$work/prefix" \
  --enable-static --disable-cli --disable-lavf --disable-swscale --bit-depth=8
make -j"$(nproc)"
make install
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
  --enable-filter=scale,format,aresample,aformat,anull,null,trim,atrim \
  || { tail -100 ffbuild/config.log; exit 1; }
make -j"$(nproc)" ffmpeg.exe
"${cross}strip" --strip-all -o "$root/dist/bin/ffmpeg.exe" ffmpeg.exe
cp COPYING.GPLv3 "$root/dist/LICENSE.txt"
printf 'FFmpeg %s\nx264 %s\n' "$(git rev-parse HEAD)" "$x264" > "$root/dist/versions.txt"
cp config.h config_components.h "$root/dist/"
