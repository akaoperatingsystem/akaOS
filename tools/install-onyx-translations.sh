#!/usr/bin/env bash
# Validate and stage Onyx gettext catalogs below DESTDIR/usr/share/locale.
# Requires GNU gettext and Python 3. Falls back to Ubuntu WSL on Windows.
set -euo pipefail
umask 022

if (( $# != 1 )) || [[ -z $1 ]]; then
    printf 'Usage: %s DESTDIR\n' "${0##*/}" >&2
    exit 2
fi

DESTDIR=$1
case "$DESTDIR" in
    /*|?:/*|?:\\*) ;;
    *)
        printf 'error: DESTDIR must be an absolute path.\n' >&2
        exit 2
        ;;
esac

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PO_DIR="$ROOT_DIR/po"
EXPECTED_LOCALES=(es pt_BR fr de ru ja ko it zh_CN zh_TW zh_HK pl cs id vi ms)

runtime_ready() {
    command -v msgfmt >/dev/null 2>&1 &&
        python3 -c 'import sys' >/dev/null 2>&1
}

reexec_in_ubuntu_wsl() {
    local script_path=$1
    shift

    if ! command -v cygpath >/dev/null 2>&1; then
        return 1
    fi

    local script_wsl arg wsl_arg
    script_wsl=$(MSYS2_ARG_CONV_EXCL='*' wsl.exe -d Ubuntu --exec wslpath -u \
        "$(cygpath -w "$script_path")")
    script_wsl=${script_wsl//$'\r'/}

    local -a wsl_args=()
    for arg in "$@"; do
        wsl_arg=$arg
        case "$arg" in
            /*)
                wsl_arg=$(MSYS2_ARG_CONV_EXCL='*' wsl.exe -d Ubuntu --exec wslpath -u \
                    "$(cygpath -w "$arg")")
                ;;
            ?:/*|?:\\*)
                wsl_arg=$(MSYS2_ARG_CONV_EXCL='*' wsl.exe -d Ubuntu --exec wslpath -u "$arg")
                ;;
        esac
        wsl_args+=("${wsl_arg//$'\r'/}")
    done

    export MSYS2_ARG_CONV_EXCL='*'
    exec wsl.exe -d Ubuntu --exec bash "$script_wsl" "${wsl_args[@]}"
}

if ! runtime_ready; then
    if command -v wsl.exe >/dev/null 2>&1 &&
        wsl.exe -d Ubuntu --exec sh -c \
            'command -v msgfmt >/dev/null 2>&1 && python3 -c "import sys" >/dev/null 2>&1' \
            >/dev/null 2>&1; then
        reexec_in_ubuntu_wsl "$ROOT_DIR/tools/install-onyx-translations.sh" "$@"
    fi
    printf 'error: GNU msgfmt and Python 3 are required (Ubuntu WSL fallback unavailable).\n' >&2
    exit 1
fi

bash "$ROOT_DIR/tools/validate-onyx-translations.sh"

mkdir -p -- "$DESTDIR"
stage_dir=""
cleanup() {
    if [[ -n "$stage_dir" && -d "$stage_dir" ]]; then
        rm -rf -- "$stage_dir"
    fi
}
trap cleanup EXIT

stage_dir=$(mktemp -d "${TMPDIR:-/tmp}/onyx-locales.XXXXXX")
for locale in "${EXPECTED_LOCALES[@]}"; do
    output="$stage_dir/usr/share/locale/$locale/LC_MESSAGES/onyx.mo"
    mkdir -p -- "$(dirname "$output")"
    msgfmt --check --check-format -o "$output" "$PO_DIR/$locale.po"
done

locale_root="$DESTDIR/usr/share/locale"
mkdir -p -- "$locale_root"
cp -R -- "$stage_dir/usr/share/locale/." "$locale_root/"

printf 'Installed %d Onyx catalogs under %s\n' \
    "${#EXPECTED_LOCALES[@]}" "$locale_root"
