#!/usr/bin/env python3
import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve()
path = root / "cmake" / "Skia.cmake"
data = path.read_bytes()
newline = b"\r\n" if b"\r\n" in data else b"\n"
text = data.decode("utf-8").replace("\r\n", "\n")

replacements = (
    (
        'find_program(SKIA_CC clang REQUIRED)\nfind_program(SKIA_CXX clang++ REQUIRED)',
        'set(SKIA_CC "${AKAOS_TOOL_ROOT}/akaos-skia-cc.sh")\n'
        'set(SKIA_CXX "${AKAOS_TOOL_ROOT}/akaos-skia-cxx.sh")\n'
        'if(NOT EXISTS ${SKIA_CC} OR NOT EXISTS ${SKIA_CXX})\n'
        '    message(FATAL_ERROR "akaOS Skia compiler wrappers are missing")\n'
        'endif()',
    ),
    (
        '    "is_debug = false"\n',
        '    "is_debug = false"\n'
        '    "target_os = \\"linux\\""\n'
        '    "target_cpu = \\"x86_64\\""\n',
    ),
    (
        '    "extra_cflags = [ \\"-Wno-psabi\\" ]"',
        '    "extra_cflags = [ \\"-Wno-psabi\\", \\"-fPIC\\", \\"-fstack-protector-strong\\", \\"-D_FORTIFY_SOURCE=2\\" ]"\n'
        '    "skia_use_system_freetype2 = true"\n'
        '    "skia_use_system_harfbuzz = true"\n'
        '    "skia_use_system_icu = true"\n'
        '    "skia_use_system_libpng = true"\n'
        '    "skia_use_system_libjpeg_turbo = true"\n'
        '    "skia_use_system_zlib = true"\n'
        '    "skia_use_system_expat = true"',
    ),
    (
        '    "skia_use_piex = false"\n',
        '    "skia_use_piex = false"\n'
        '    "skia_enable_tools = false"\n',
    ),
)

for old, new in replacements:
    if new in text:
        continue
    if old in text:
        text = text.replace(old, new, 1)
    else:
        raise SystemExit(f"unexpected Skia.cmake content: {old[:60]!r}")

text = text.replace(
    '    "target_os = \\"linux\\""\n    "target_cpu = \\"x86_64\\""\n'
    '    "target_os = \\"linux\\""\n    "target_cpu = \\"x86_64\\""\n',
    '    "target_os = \\"linux\\""\n    "target_cpu = \\"x86_64\\""\n',
)

if "host clang" in text:
    text = text.replace("host clang", "akaOS clang")
path.write_bytes(text.replace("\n", newline.decode()).encode("utf-8"))
print(f"Onyx Skia target patch applied: {path}")
