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
media=false
if [[ $profile == media ]]; then
  [[ $version == 8.1 ]] || exit 2
  media=true
  profile=pro
fi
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
if [[ $profile == gpu || $profile == pro ]]; then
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
if [[ $profile == pro ]]; then
  source "$root/scripts.d/50-x265.sh"
  fetch_dep x265 "$SCRIPT_REPO" "$SCRIPT_COMMIT"
  cmake -S "$work/x265/source" -B "$work/x265-build" -GNinja -DCMAKE_SYSTEM_NAME=Windows \
    -DCMAKE_SYSTEM_PROCESSOR=x86_64 -DCMAKE_C_COMPILER="${cross}gcc" -DCMAKE_CXX_COMPILER="${cross}g++" \
    -DCMAKE_RC_COMPILER="${cross}windres" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_ASM_NASM_FLAGS=-w-macro-params-legacy \
    -DENABLE_SHARED=OFF -DENABLE_CLI=OFF -DHIGH_BIT_DEPTH=ON -DMAIN12=OFF -DEXPORT_C_API=ON
  cmake --build "$work/x265-build" --target install -j "$(nproc)"
  # Windows static-only builds install the archive and headers without pkg-config metadata.
  cat > "$prefix/lib/pkgconfig/x265.pc" <<EOF
Name: x265
Description: x265 Main10 static
Version: 4.1
Libs: -L$prefix/lib -lx265
Libs.private: -lstdc++ -lm
Cflags: -I$prefix/include
EOF
  gpu+=(--enable-libx265 --enable-encoder=libx265,prores_ks --enable-muxer=mov)
fi
if $media; then
  source "$root/scripts.d/50-libvpx.sh"
  fetch_dep vpx https://github.com/webmproject/libvpx.git "$SCRIPT_COMMIT"
  (cd "$work/vpx"
   CROSS="$cross" ./configure --target=x86_64-win64-gcc --prefix="$prefix" --as=nasm \
     --disable-shared --enable-static --disable-examples --disable-tools --disable-docs \
     --disable-unit-tests --disable-vp8-encoder --disable-vp9-encoder --enable-vp9-highbitdepth
   make -j"$(nproc)" && make install)
  gpu+=(--enable-libvpx --enable-demuxer=mov,matroska --enable-muxer=rawvideo,pcm_f32le,wav
        --enable-encoder=pcm_f32le,pcm_s16le
        --enable-decoder=aac,aac_latm,mp3float,opus,vorbis,flac,alac,ac3,eac3,pcm_s16le,pcm_s24le,pcm_s32le,pcm_s16be,pcm_s24be,pcm_s32be,pcm_f32be
        --enable-parser=aac,aac_latm,mpegaudio,opus,vorbis,flac,ac3
        --enable-filter=atempo,asetpts,afade,volume,pan
        --enable-encoder=rawvideo --enable-decoder=h264,hevc,prores,mpeg4,mjpeg,png,libvpx_vp8,libvpx_vp9
        --enable-parser=h264,hevc,mpeg4video,mjpeg,vp8,vp9,png
        --enable-filter=fps,tpad,transpose,hflip,vflip,rotate,setsar,setpts)
  cp "$work/vpx/LICENSE" "$root/dist/libvpx-LICENSE.txt"
  cp "$work/vpx/PATENTS" "$root/dist/libvpx-PATENTS.txt"
fi
cd "$work"
git clone -q --depth 1 --branch "$branch" https://github.com/FFmpeg/FFmpeg.git ffmpeg
cd ffmpeg
if [[ $profile == pro && $version == 8.1 ]]; then
  git fetch --depth 1 origin fc652537fd46691a7f29c9dcd2de4aaca45cec6f
  git checkout -q FETCH_HEAD
fi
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

if $media; then
  mkdir -p "$root/sources"
  for dep in ffmpeg x264 x265 nv amf vpl vpx; do
    rev=HEAD
    if [[ $dep == amf ]]; then rev=FETCH_HEAD; fi
    git -C "$work/$dep" archive --prefix="$dep/" "$rev" | gzip -1 > "$root/sources/$dep.tar.gz"
  done
  git -C "$root" archive --prefix=recipe/ HEAD | gzip -1 > "$root/sources/recipe.tar.gz"
  cp "$root/dist/versions.txt" "$root/sources/"
  cd "$root/sources"
  sha256sum *.tar.gz > SHA256SUMS
fi
