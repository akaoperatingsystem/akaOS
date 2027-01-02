#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE_ROOT="$ROOT_DIR/onyx"
DEPS_ROOT="$ROOT_DIR/build/onyx-dependencies"

fetch_revision() {
    local url="$1" destination="$2" branch="$3" revision="$4"
    if [[ -d "$destination/.git" ]]; then
        local origin
        origin="$(git -C "$destination" remote get-url origin)"
        [[ "$origin" == "$url" ]] || { echo "Unexpected origin for $destination: $origin" >&2; exit 2; }
        if [[ "$(git -C "$destination" rev-parse HEAD)" != "$revision" ]]; then
            git -C "$destination" fetch --depth 1 origin "$revision"
            git -C "$destination" checkout --detach "$revision"
        fi
    else
        [[ ! -e "$destination" ]] || { echo "Refusing to overwrite $destination" >&2; exit 2; }
        git clone --quiet --filter=blob:none --no-checkout --depth 1 --branch "$branch" "$url" "$destination"
        git -C "$destination" fetch --depth 1 origin "$revision"
        git -C "$destination" checkout --detach "$revision"
    fi
    [[ "$(git -C "$destination" rev-parse HEAD)" == "$revision" ]]
}

mkdir -p "$DEPS_ROOT"
SKIA="$SOURCE_ROOT/onyx-toolkit/third_party/skia"
fetch_revision https://skia.googlesource.com/skia "$SKIA" chrome/m156 ea1e651d7a105f5ca327dfd65d28957957279e2e
git -C "$SKIA" sparse-checkout set --cone bin build_overrides experimental/ffmpeg gn include modules src third_party

PDFIUM="$SOURCE_ROOT/onyx-framework/third_party/pdfium"
fetch_revision https://pdfium.googlesource.com/pdfium "$PDFIUM" chromium/8158 99da130a26ad610843d041a509efd8ea68cc05b7
git -C "$PDFIUM" sparse-checkout set --cone constants core fpdfsdk fxjs public third_party/agg23 third_party/bigint third_party/freetype

PDFIUM_DEPS="$SOURCE_ROOT/onyx-framework/third_party/pdfium-deps"
if [[ "$(cat "$PDFIUM_DEPS/.revision" 2>/dev/null || true)" != 99da130a26ad610843d041a509efd8ea68cc05b7 ]]; then
    rm -rf "$PDFIUM_DEPS"
    fetch_file() {
        local repo="$1" revision="$2" target="$3" file="$4"
        mkdir -p "$(dirname "$target")"
        curl -fLsS "https://chromium.googlesource.com/$repo/+/$revision/$file?format=TEXT" | base64 -d > "$target"
    }
    fetch_folder() {
        local repo="$1" revision="$2" target="$3" folder="$4"
        mkdir -p "$target"
        curl -fLsS "https://chromium.googlesource.com/$repo/+archive/$revision/$folder.tar.gz" | tar xzf - -C "$target"
    }
    fetch_file chromium/src/build 0c62137b8623a3fab2c6aa5d7c94f719b3aa31f6 "$PDFIUM_DEPS/build/build_config.h" build_config.h
    fetch_file chromium/src/build 0c62137b8623a3fab2c6aa5d7c94f719b3aa31f6 "$PDFIUM_DEPS/build/buildflag.h" buildflag.h
    fetch_folder external/github.com/jk-jeon/dragonbox beeeef91cf6fef89a4d4ba5e95d47ca64ccb3a44 "$PDFIUM_DEPS/dragonbox/include" include
    fetch_folder external/github.com/fastfloat/fast_float 42f254836ee416ffcf2f4e6576260003ac33d48c "$PDFIUM_DEPS/fast_float/include" include
    printf '%s\n' 99da130a26ad610843d041a509efd8ea68cc05b7 > "$PDFIUM_DEPS/.revision"
fi

GHOSTTY="$DEPS_ROOT/ghostty-vt"
mkdir -p "$GHOSTTY"
ZIG_ARCHIVE="$GHOSTTY/zig-x86_64-linux-0.17.1.tar.xz"
if [[ ! -f "$ZIG_ARCHIVE" ]]; then
    curl -fL --retry 3 -o "$ZIG_ARCHIVE.part" https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz
    mv "$ZIG_ARCHIVE.part" "$ZIG_ARCHIVE"
fi
if [[ ! -f "$ZIG_ARCHIVE.minisig" ]]; then
    curl -fL --retry 3 -o "$ZIG_ARCHIVE.minisig.part" https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz.minisig
    mv "$ZIG_ARCHIVE.minisig.part" "$ZIG_ARCHIVE.minisig"
fi
for file in libghostty-vt-1.0.1.tar.gz libghostty-vt-1.0.1-deps.tar.gz; do
    archive="$GHOSTTY/$file"
    if [[ ! -f "$archive" ]]; then
        curl -fL --retry 3 -o "$archive.part" "https://release.files.ghostty.org/libghostty-vt/1.0.1/$file"
        mv "$archive.part" "$archive"
    fi
    if [[ ! -f "$archive.minisig" ]]; then
        curl -fL --retry 3 -o "$archive.minisig.part" "https://release.files.ghostty.org/libghostty-vt/1.0.1/$file.minisig"
        mv "$archive.minisig.part" "$archive.minisig"
    fi
done

if [[ "$(cat "$GHOSTTY/.publisher-verified" 2>/dev/null || true)" != verified ]]; then
    if [[ "$(uname -s)" == Linux ]]; then
        bash "$ROOT_DIR/tools/verify-onyx-downloads.sh" "$GHOSTTY"
    else
        verifier_wsl=$(MSYS2_ARG_CONV_EXCL='*' wsl.exe -d Ubuntu --exec wslpath -u "$(cygpath -w "$ROOT_DIR/tools/verify-onyx-downloads.sh")")
        deps_wsl=$(MSYS2_ARG_CONV_EXCL='*' wsl.exe -d Ubuntu --exec wslpath -u "$(cygpath -w "$GHOSTTY")")
        MSYS2_ARG_CONV_EXCL='*' wsl.exe -d Ubuntu --exec bash "${verifier_wsl//$'\r'/}" "${deps_wsl//$'\r'/}"
    fi
fi

if [[ ! -x "$GHOSTTY/zig-x86_64-linux-0.17.1/zig" ]]; then
    tar -xJf "$ZIG_ARCHIVE" -C "$GHOSTTY"
fi
for file in libghostty-vt-1.0.1.tar.gz libghostty-vt-1.0.1-deps.tar.gz; do
    if [[ ! -d "$GHOSTTY/${file%.tar.gz}" ]]; then
        tar -xzf "$GHOSTTY/$file" -C "$GHOSTTY"
    fi
done

echo "Onyx dependencies fetched. Run tools/build-onyx.sh in Ubuntu WSL."
