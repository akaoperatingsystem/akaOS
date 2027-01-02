#!/usr/bin/env bash
# Cross-build the local-playback subset of upstream FFmpeg for akaOS x86_64.
set -euo pipefail

unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1
export SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION="7.1.1"
SHA256="733984395e0dbbe5c046abda2dc49a5544e7e0e1e2366bba849222ae9e3a03b1"
URL="https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz"
WORKROOT="${AKAOS_FFMPEG_WORKROOT:-$HOME/.cache/akaos/ffmpeg-$VERSION/x86_64-akaos}"
ARCHIVE="${AKAOS_FFMPEG_ARCHIVE:-$WORKROOT/src/ffmpeg-$VERSION.tar.xz}"
SOURCE_ROOT="$WORKROOT/source"
SOURCE_DIR="$SOURCE_ROOT/ffmpeg-$VERSION"
TARGET_BUILD="$WORKROOT/build"
STAGE="$WORKROOT/stage"
LOG_DIR="$WORKROOT/logs"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
PATCH_FILE="$ROOT_DIR/tools/ffmpeg-akaos.patch"
JOBS="${AKAOS_FFMPEG_BUILD_JOBS:-2}"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
HOST="x86_64-akaos-linux-gnu"

fail_log() {
    local log="$1"
    echo "FFmpeg build failed; see $log" >&2
    tail -n 80 "$log" >&2
    exit 1
}

for command_name in curl sha256sum tar make patch clang llvm-ar llvm-ranlib \
    llvm-strip llvm-nm llvm-readelf pkg-config; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Missing FFmpeg build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar make patch clang lld llvm pkg-config" >&2
        exit 2
    fi
done
if [[ ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "AKAOS_FFMPEG_BUILD_JOBS must be a positive integer" >&2
    exit 2
fi
for required_file in "$CC_WRAPPER" "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$GRAPHICS_SYSROOT/usr/local/include/zlib.h" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libz.so" "$LLVM_RESOURCE_DIR/stddef.h"; do
    if [[ ! -f "$required_file" ]]; then
        echo "Missing akaOS FFmpeg prerequisite: $required_file" >&2
        exit 2
    fi
done

mkdir -p "$SOURCE_ROOT" "$TARGET_BUILD" "$STAGE" "$LOG_DIR" "$(dirname "$ARCHIVE")"
LINK_WRAPPER="$WORKROOT/akaos-cc-x86_64-link.sh"
export AKAOS_CC_WRAPPER="$CC_WRAPPER"
cat >"$LINK_WRAPPER" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
compile_mode=0
has_source=0
for arg in "$@"; do
    case "$arg" in
        -c|-E|-S|-M|-MM) compile_mode=1 ;;
        *.c|*.cc|*.cpp|*.cxx|*.C|*.m|*.mm|*.S|*.s) has_source=1 ;;
    esac
done
if (( compile_mode || has_source )); then
    exec "$AKAOS_CC_WRAPPER" "$@"
fi
args=()
for arg in "$@"; do
    case "$arg" in
        -Wl,*)
            IFS=',' read -r -a pieces <<<"${arg#-Wl,}"
            for piece in "${pieces[@]}"; do
                [[ -n "$piece" ]] && args+=("-Wl,$piece")
            done
            ;;
        *) args+=("$arg") ;;
    esac
done
exec "$AKAOS_CC_WRAPPER" "${args[@]}"
EOF
chmod +x "$LINK_WRAPPER"
if [[ ! -s "$ARCHIVE" ]]; then
    echo "[ffmpeg] fetching FFmpeg $VERSION"
    curl -fL --retry 3 --connect-timeout 30 --max-time 600 \
        -o "$ARCHIVE.part" "$URL" || {
        echo "[ffmpeg] download failed: $URL" >&2
        exit 1
    }
    mv "$ARCHIVE.part" "$ARCHIVE"
fi
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum -c -

PATCH_SHA256=none
if [[ -f "$PATCH_FILE" ]]; then
    PATCH_SHA256="$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)"
fi
SOURCE_STAMP="$SOURCE_ROOT/.akaos-$SHA256-$PATCH_SHA256"
if [[ ! -f "$SOURCE_DIR/configure" || ! -f "$SOURCE_STAMP" ]]; then
    echo "[ffmpeg] extracting FFmpeg $VERSION"
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
    touch "$SOURCE_STAMP"
fi
if [[ -f "$PATCH_FILE" ]]; then
    if (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
        echo "[ffmpeg] akaOS patch already applied"
    elif (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
        (cd "$SOURCE_DIR" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
    else
        echo "[ffmpeg] source does not match tools/ffmpeg-akaos.patch; remove $SOURCE_ROOT and retry" >&2
        (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >&2 || true
        exit 1
    fi
fi

# akaOS implements pthread and dl symbols in libc.so.6.  Private linker-name
# aliases let upstream feature probes find them without ever searching host
# libraries; no alias is published into the target sysroot.
PRIVATE_LIB_DIR="$WORKROOT/target-libs"
mkdir -p "$PRIVATE_LIB_DIR"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libc.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$PRIVATE_LIB_DIR/libm.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libpthread.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libdl.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/librt.so"

COMMON_CFLAGS=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -fPIC -D_FORTIFY_SOURCE=2
    -fno-strict-aliasing -fno-omit-frame-pointer
    -ffile-prefix-map="$ROOT_DIR"=/akaos
    -ffile-prefix-map="$WORKROOT"=/akaos-ffmpeg-build
)
CPPFLAGS=(
    -D__AKAOS__ -D_FILE_OFFSET_BITS=64 -D_REENTRANT
    -I"$GRAPHICS_SYSROOT/usr/local/include"
)
COMMON_LDFLAGS=(
    -nostdlib -fuse-ld=lld
    -Wl,--no-undefined -Wl,--gc-sections
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack
    -Wl,-s -Wl,--strip-all
    -L"$PRIVATE_LIB_DIR" -L"$GRAPHICS_SYSROOT/usr/local/lib" -L"$BUILD_DIR"
    -Wl,--no-as-needed "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -Wl,--as-needed
)

SCRIPT_SHA256="$(sha256sum "${BASH_SOURCE[0]}" | cut -d' ' -f1)"
WRAPPER_SHA256="$(sha256sum "$CC_WRAPPER" | cut -d' ' -f1)"
LINK_WRAPPER_SHA256="$(sha256sum "$LINK_WRAPPER" | cut -d' ' -f1)"
TARGET_SIGNATURE="$SHA256:$PATCH_SHA256:$SCRIPT_SHA256:$WRAPPER_SHA256:$LINK_WRAPPER_SHA256"
TARGET_SIGNATURE_SHA256="$(printf '%s\n' "$TARGET_SIGNATURE" | sha256sum | cut -d' ' -f1)"
TARGET_STAMP="$TARGET_BUILD/.akaos-target-$TARGET_SIGNATURE_SHA256"
if [[ ! -f "$TARGET_BUILD/Makefile" || ! -f "$TARGET_STAMP" ]]; then
    echo "[ffmpeg] configuring FFmpeg $VERSION for akaOS x86_64"
    rm -rf "$TARGET_BUILD"
    mkdir -p "$TARGET_BUILD"
    (
        cd "$TARGET_BUILD"
        env \
            CC="$LINK_WRAPPER" AR=llvm-ar RANLIB=llvm-ranlib \
            NM=llvm-nm STRIP=llvm-strip \
            CFLAGS="${COMMON_CFLAGS[*]}" CPPFLAGS="${CPPFLAGS[*]}" \
            LDFLAGS="${COMMON_LDFLAGS[*]} -Wl,-e,main" \
            PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig" \
            PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT" \
            "$SOURCE_DIR/configure" \
                --enable-cross-compile --target-os=linux --arch=x86_64 \
                --cpu=x86-64 --cross-prefix= \
                --cc="$LINK_WRAPPER" --ar=llvm-ar --ranlib=llvm-ranlib \
                --nm=llvm-nm --strip=llvm-strip \
                --prefix=/usr/local --libdir=/usr/local/lib --incdir=/usr/local/include \
                --enable-shared --disable-static --enable-pic \
                --disable-programs --disable-doc --disable-debug \
                --enable-small --disable-autodetect --disable-everything \
                --disable-runtime-cpudetect --disable-asm --disable-x86asm \
                --disable-avdevice --disable-postproc --disable-hwaccels \
                --disable-network --disable-vaapi --disable-vdpau \
                --disable-dxva2 --disable-d3d11va --disable-vulkan \
                --disable-cuda-llvm --disable-cuvid --disable-nvenc --disable-ffnvcodec \
                --disable-videotoolbox --disable-avfoundation --disable-audiotoolbox \
                --disable-lzma --disable-bzlib \
                --disable-iconv --disable-schannel --disable-securetransport \
                --disable-xlib --disable-alsa --disable-sndio --disable-sdl2 \
                --enable-zlib --enable-pthreads --disable-w32threads --disable-os2threads \
                --enable-avcodec --enable-avformat --enable-avutil \
                --enable-avfilter --enable-swscale --enable-swresample \
                --enable-protocol=file,pipe,data,concat,crypto \
                --enable-demuxer=mov,matroska,avi,mpegts,mpeg,mp3,ogg,flac,wav,aac,image2,image2pipe,concat,rawaudio,rawvideo,h264,hevc,gif \
                --enable-muxer=mp4,mov,matroska,webm,avi,mpegts,mp3,ogg,flac,wav,adts,image2,image2pipe,null \
                --enable-decoder=h264,hevc,mpeg4,mpeg2video,mpeg1video,vp8,vp9,av1,aac,mp3,mp2,ac3,eac3,dts,flac,opus,vorbis,alac,truehd,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,pcm_mulaw,pcm_alaw,mjpeg,png,bmp,webp,gif \
                --enable-encoder=aac,pcm_s16le,mjpeg,png \
                --enable-parser=h264,hevc,mpeg4video,mpegvideo,aac,mp3,vp9,av1,opus,vorbis,flac,dts,ac3 \
                --enable-bsf=h264_mp4toannexb,hevc_mp4toannexb,aac_adtstoasc,extract_extradata \
                --enable-filter=scale,format,fps,trim,atrim,asetpts,asetnsamples,asetrate,aresample,aformat,anull,buffer,buffersink,abuffer,abuffersink,pan,volume
    ) >"$LOG_DIR/configure.log" 2>&1 || fail_log "$LOG_DIR/configure.log"
    touch "$TARGET_STAMP"
fi

# Guard against accidentally broadening the playback profile during maintenance.
for required_config in CONFIG_H264_DECODER CONFIG_HEVC_DECODER CONFIG_AAC_DECODER \
    CONFIG_MP3_DECODER CONFIG_OPUS_DECODER CONFIG_VORBIS_DECODER CONFIG_FLAC_DECODER \
    CONFIG_MOV_DEMUXER CONFIG_MATROSKA_DEMUXER CONFIG_MP4_MUXER CONFIG_AAC_ENCODER \
    CONFIG_SCALE_FILTER CONFIG_ARESAMPLE_FILTER CONFIG_SWRESAMPLE CONFIG_SWSCALE; do
    if ! grep -Eq "^#define $required_config[[:space:]]+1" \
        "$TARGET_BUILD/config.h" "$TARGET_BUILD/config_components.h"; then
        echo "[ffmpeg] configured build is missing $required_config" >&2
        exit 1
    fi
done

echo "[ffmpeg] building FFmpeg $VERSION libraries"
make -C "$TARGET_BUILD" -j"$JOBS" >"$LOG_DIR/build.log" 2>&1 || fail_log "$LOG_DIR/build.log"
echo "[ffmpeg] installing FFmpeg $VERSION into the private stage"
DESTDIR="$STAGE/" make -C "$TARGET_BUILD" install >"$LOG_DIR/install.log" 2>&1 || fail_log "$LOG_DIR/install.log"

mkdir -p "$GRAPHICS_SYSROOT/usr/local"
for subtree in include lib share; do
    if [[ -d "$STAGE/usr/local/$subtree" ]]; then
        mkdir -p "$GRAPHICS_SYSROOT/usr/local/$subtree"
        cp -a "$STAGE/usr/local/$subtree/." "$GRAPHICS_SYSROOT/usr/local/$subtree/"
    fi
done

verify_library() {
    local library="$1" soname="$2"
    local header programs dynamic sections dynsyms needed
    if [[ ! -f "$library" ]]; then
        echo "[ffmpeg] install did not produce $library" >&2
        exit 1
    fi
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
    needed="$(sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' <<<"$dynamic")"
    if ! grep -Eq 'Class:[[:space:]]+ELF64' <<<"$header" || \
       ! grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || \
       ! grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || \
       ! grep -Fq "Library soname: [$soname]" <<<"$dynamic"; then
        echo "[ffmpeg] invalid ELF architecture, type, or SONAME: $library" >&2
        exit 1
    fi
    if ! grep -q 'GNU_RELRO' <<<"$programs" || \
       ! grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic" || \
       ! grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs" || \
       grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections" || \
       ! grep -q '__stack_chk_fail' <<<"$dynsyms"; then
        echo "[ffmpeg] output lacks required ELF hardening: $library" >&2
        exit 1
    fi
    if grep -Eq '\((RPATH|RUNPATH)\)|GLIBC_' <<<"$dynamic" || \
       grep -Eq '(^|/)(libstdc\+\+|libgcc_s|libpthread\.so\.0|libdl\.so\.2|librt\.so\.1)' <<<"$needed" || \
       grep -Eq '^/' <<<"$needed"; then
        echo "[ffmpeg] output contains a host runtime dependency or rpath: $library ($needed)" >&2
        exit 1
    fi
    echo "[PASS] $soname: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, stack protector"
}

AVUTIL_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libavutil.so.59"
AVCODEC_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libavcodec.so.61"
AVFORMAT_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libavformat.so.61"
AVFILTER_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libavfilter.so.10"
SWSCALE_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libswscale.so.8"
SWRESAMPLE_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libswresample.so.5"
verify_library "$AVUTIL_LIB" libavutil.so.59
verify_library "$AVCODEC_LIB" libavcodec.so.61
verify_library "$AVFORMAT_LIB" libavformat.so.61
verify_library "$AVFILTER_LIB" libavfilter.so.10
verify_library "$SWSCALE_LIB" libswscale.so.8
verify_library "$SWRESAMPLE_LIB" libswresample.so.5

for required_file in \
    "$GRAPHICS_SYSROOT/usr/local/include/libavcodec/avcodec.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/libavformat/avformat.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/libavutil/avutil.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/libavutil/frame.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/libswscale/swscale.h" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libavcodec.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libavformat.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libavutil.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libavfilter.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libswscale.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libswresample.pc"; do
    if [[ ! -f "$required_file" ]]; then
        echo "[ffmpeg] install is missing $required_file" >&2
        exit 1
    fi
done

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
for package in libavcodec libavformat libavutil libavfilter libswscale libswresample; do
    if ! pkg-config --exists "$package"; then
        echo "[ffmpeg] pkg-config cannot find $package" >&2
        exit 1
    fi
    case "$package" in
        libavcodec) expected_version="61.19.101" ;;
        libavformat) expected_version="61.7.100" ;;
        libavutil) expected_version="59.39.100" ;;
        libavfilter) expected_version="10.4.100" ;;
        libswscale) expected_version="8.3.100" ;;
        libswresample) expected_version="5.3.100" ;;
    esac
    pkg_version="$(pkg-config --modversion "$package")"
    pkg_cflags="$(pkg-config --cflags "$package")"
    pkg_libs="$(pkg-config --libs "$package")"
    if [[ "$pkg_version" != "$expected_version" ]]; then
        echo "[ffmpeg] unexpected pkg-config version for $package: $pkg_version (wanted $expected_version)" >&2
        exit 1
    fi
    if [[ "$pkg_cflags" != *"$GRAPHICS_SYSROOT/usr/local/include"* || \
          "$pkg_libs" == *libstdc++* || "$pkg_libs" == *libgcc_s* || \
          "$pkg_libs" == *"$WORKROOT"* ]]; then
        echo "[ffmpeg] non-self-contained pkg-config metadata for $package: $pkg_cflags $pkg_libs" >&2
        exit 1
    fi
    echo "[PASS] pkg-config $package $pkg_version"
done

check_symbol() {
    local library="$1" symbol="$2"
    local syms
    syms="$(llvm-nm -D --defined-only "$library")"
    if ! grep -Eq "[[:space:]]$symbol(@@|$)" <<<"$syms"; then
        echo "[ffmpeg] $library does not export $symbol" >&2
        exit 1
    fi
}
check_symbol "$AVCODEC_LIB" avcodec_send_packet
check_symbol "$AVCODEC_LIB" avcodec_receive_frame
check_symbol "$AVFORMAT_LIB" avformat_open_input
check_symbol "$AVFORMAT_LIB" avformat_find_stream_info
check_symbol "$AVUTIL_LIB" av_frame_alloc
check_symbol "$SWSCALE_LIB" sws_scale
check_symbol "$AVFILTER_LIB" avfilter_graph_alloc_filter
check_symbol "$SWRESAMPLE_LIB" swr_alloc

echo "[DONE] Upstream FFmpeg $VERSION local-playback libraries installed in $GRAPHICS_SYSROOT/usr/local"
