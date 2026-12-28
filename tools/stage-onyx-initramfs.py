#!/usr/bin/env python3
import argparse
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from collections import deque
from pathlib import Path

REQUIRED_BINARIES = (
    "onyx-session",
    "onyx-compositor",
    "onyx-services",
    "onyx-filemanager",
    "onyx-terminal",
    "onyx-settings",
    "onyx-text-editor",
    "onyx-calculator",
    "onyx-calendar",
    "onyx-system-monitor",
    "onyx-video-player",
    "onyx-preview",
)
OPTIONAL_BINARIES = (
    "onyx-appruntime",
    "onyx-polkit-agent",
    "onyx-calendar-reminders",
    "onyx-displayctl",
    "onyx-screenshot",
    "onyx-wayland-session",
)
OPTIONAL_LIBEXEC_BINARIES = (
    "onyx-filemanager-daemon",
    "onyx-mountd",
    "onyx-auth-helper",
    "onyx-screenrecorder",
    "onyx-applications-folder",
    "onyx-locales",
    "onyx-privacy",
)
ASSET_PREFIXES = (
    "usr/share/applications",
    "usr/share/backgrounds",
    "usr/share/wallpapers",
    "usr/share/icons",
    "usr/share/locale",
    "usr/share/onyx",
    "usr/share/onyx-compositor",
    "usr/share/onyx-settings",
    "usr/share/onyx-terminal",
    "usr/share/onyx",
    "usr/share/dbus-1",
    "usr/share/polkit-1",
    "usr/share/wayland-sessions",
    "usr/share/licenses",
    "usr/lib/qt6",
    "usr/plugins",
    "usr/local/plugins",
    "etc/xdg",
    "etc/fonts",
)
QT_PLUGIN_SUBPATHS = (
    "platforms/libqwayland.so",
    "wayland-shell-integration/libxdg-shell.so",
    "wayland-decoration-client/libbradient.so",
)
EXTRA_SHARED_LIBS = (
    "libEGL.so.1",
    "libEGL.so.2",
    "libGLESv2.so.2",
    "libgallium-25.2.8.so",
    "libgbm.so.1",
)


def fail(message):
    print(f"error: {message}", file=sys.stderr)
    return 1


def elf_info(path, readelf, require_interp=False):
    result = subprocess.run(
        [readelf, "-hW", "-lW", "-dW", str(path)],
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if result.returncode != 0:
        raise ValueError(f"cannot read ELF {path}: {result.stderr.strip()}")
    output = result.stdout
    if "Advanced Micro Devices X86-64" not in output:
        raise ValueError(f"non-x86_64 Onyx artifact: {path}")
    if "Requesting program interpreter:" in output:
        if "Requesting program interpreter: /lib/ld-akaos.so" not in output:
            raise ValueError(f"Onyx artifact does not use akaOS loader: {path}")
    elif require_interp:
        raise ValueError(f"Onyx executable lacks akaOS loader: {path}")
    return re.findall(r"\(NEEDED\).*Shared library: \[([^\]]+)\]", output)


def is_elf_file(path):
    try:
        with open(path, "rb") as fp:
            return fp.read(4) == b"\x7fELF"
    except OSError:
        return False


def build_library_index(roots):
    index = {}
    for root in roots:
        try:
            with os.scandir(root) as entries:
                for entry in entries:
                    name = entry.name
                    if ".so" not in name or name in index:
                        continue
                    try:
                        if entry.is_file(follow_symlinks=True):
                            index[name] = Path(entry.path)
                    except OSError:
                        continue
        except OSError:
            continue
    return index


def walk_files(root_dir, prefix):
    stack = [root_dir]
    while stack:
        current = stack.pop()
        try:
            with os.scandir(current) as entries:
                for entry in entries:
                    try:
                        if entry.is_dir(follow_symlinks=False):
                            stack.append(Path(entry.path))
                            continue
                        if entry.is_file(follow_symlinks=True):
                            name = entry.name
                            if prefix == "usr/share/locale" and name.endswith(".mo"):
                                if not name.startswith(("onyx",)):
                                    continue
                            if prefix == "usr/share/applications" and name.endswith(".desktop"):
                                if not name.startswith(("onyx",)):
                                    continue
                            if prefix == "usr/local/plugins" and name in (
                                "libqsvg.so", "libqsvgicon.so", "libQt6XdgIconPlugin.so"
                            ):
                                continue
                            yield Path(entry.path)
                    except OSError:
                        continue
        except OSError:
            continue


def collect_files(source_root, prefixes):
    files = []
    for prefix in prefixes:
        root = source_root / prefix
        if not root.exists():
            continue
        if root.is_file():
            files.append(root)
            continue
        if prefix == "usr/share/icons":
            roots = [path for path in root.iterdir()
                     if path.is_dir() and path.name.startswith(("Onyx",))]
        elif prefix == "usr/lib/qt6":
            roots = [root / "plugins"] if (root / "plugins").is_dir() else []
        else:
            roots = [root]
        for current in roots:
            files.extend(walk_files(current, prefix))
    return files


def main():
    parser = argparse.ArgumentParser(description="Stage the built Onyx runtime into an akaOS initramfs")
    parser.add_argument("archive", type=Path)
    parser.add_argument("--sysroot", type=Path, required=True)
    parser.add_argument("--runtime", type=Path, required=True)
    parser.add_argument("--mkinitramfs", type=Path, required=True)
    parser.add_argument("--qt-prefix", type=Path)
    parser.add_argument("--readelf", default="llvm-readelf")
    args = parser.parse_args()

    sysroot = args.sysroot.resolve()
    runtime = args.runtime.resolve()
    qt_prefix = args.qt_prefix.resolve() if args.qt_prefix else (sysroot.parent / "qtbase-6.12.0-x86_64/usr/local")
    qt_qml_lib = qt_prefix / "lib"
    if not (qt_qml_lib / "libQt6Qml.so").is_file():
        qt_qml_cache = Path(os.environ.get("AKAOS_QT_ROOT", str(Path.home() / ".cache/akaos/qt6.12.0"))) / "build-target-qtdeclarative/lib"
        if qt_qml_cache.is_dir():
            qt_qml_lib = qt_qml_cache
    if not args.archive.is_file():
        return fail(f"base initramfs is missing: {args.archive}")
    if not sysroot.is_dir() or not runtime.is_dir():
        return fail("Onyx sysroot and runtime directory must exist")

    staged = {}
    processed = set()
    roots = [
        runtime,
        sysroot / "usr/local/lib",
        sysroot / "usr/lib",
        sysroot / "lib",
        qt_prefix / "lib",
        qt_qml_lib,
    ]
    roots = [r for r in roots if r.is_dir()]
    lib_index = build_library_index(roots)
    queue = deque()

    def enqueue_elf(target_path, source_path, mode, require_interp=False):
        resolved = Path(os.path.realpath(source_path))
        staged[target_path] = (resolved, mode)
        if is_elf_file(resolved):
            queue.append((resolved, require_interp))

    for name in REQUIRED_BINARIES:
        binary = sysroot / "usr/bin" / name
        if not binary.is_file():
            return fail(f"required Onyx binary is missing: {binary}")
        enqueue_elf(f"/usr/bin/{name}", binary, "0555", require_interp=True)
    for name in OPTIONAL_BINARIES:
        binary = sysroot / "usr/bin" / name
        if binary.is_file():
            enqueue_elf(f"/usr/bin/{name}", binary, "0555", require_interp=is_elf_file(binary))
    for name in OPTIONAL_LIBEXEC_BINARIES:
        binary = sysroot / "usr/libexec" / name
        if binary.is_file():
            mode = "4755" if name == "onyx-auth-helper" else "0555"
            enqueue_elf(f"/usr/libexec/{name}", binary, mode, require_interp=True)

    for rel in QT_PLUGIN_SUBPATHS:
        candidate = qt_prefix / "plugins" / rel
        if candidate.is_file():
            enqueue_elf(f"/usr/local/plugins/{rel}", candidate, "0444", require_interp=False)

    gbm_dri = sysroot / "usr/local/lib/gbm/dri_gbm.so"
    if gbm_dri.is_file():
        enqueue_elf("/usr/local/lib/gbm/dri_gbm.so", gbm_dri, "0444", require_interp=False)

    for extra_lib in EXTRA_SHARED_LIBS:
        found = lib_index.get(extra_lib)
        if found is not None:
            enqueue_elf(f"/lib/{extra_lib}", found, "0444", require_interp=False)

    skipped_long = 0
    for source in collect_files(sysroot, ASSET_PREFIXES):
        relative = source.relative_to(sysroot)
        target = "/" + relative.as_posix()
        if len(target.encode("utf-8")) >= 128:
            skipped_long += 1
            continue
        if target.endswith(".so"):
            resolved = Path(os.path.realpath(source))
            staged.setdefault(target, (resolved, "0444"))
            if is_elf_file(resolved):
                queue.append((resolved, False))
        else:
            staged.setdefault(target, (source, "0444"))

    try:
        while queue:
            artifact, require_interp = queue.popleft()
            if artifact in processed:
                continue
            processed.add(artifact)
            for needed in elf_info(artifact, args.readelf, require_interp=require_interp):
                raw_lib = lib_index.get(needed)
                if raw_lib is None:
                    return fail(f"unresolved Onyx dependency {needed} required by {artifact}")
                library = Path(os.path.realpath(raw_lib))
                staged[f"/lib/{needed}"] = (library, "0444")
                if needed.startswith("libQt6"):
                    alias = needed.split(".so", 1)[0] + ".so"
                    staged[f"/lib/{alias}"] = (library, "0444")
                if needed == "libEGL.so.2":
                    staged.setdefault("/lib/libEGL.so.1", (library, "0444"))
                if library not in processed:
                    queue.append((library, False))
    except ValueError as error:
        return fail(str(error))

    for name in ("libc.so.6", "libm.so.6", "libc++.so.1", "libc++abi.so.1", "libunwind.so.1"):
        source = runtime / name
        if not source.is_file():
            return fail(f"required akaOS runtime library is missing: {source}")
        staged[f"/lib/{name}"] = (Path(os.path.realpath(source)), "0444")
    loader = runtime / "ld-akaos.so"
    if not loader.is_file():
        loader = runtime / "LD_AKAOS.ELF"
    if not loader.is_file():
        return fail(f"akaOS dynamic loader is missing: {loader}")
    staged["/lib/ld-akaos.so"] = (Path(os.path.realpath(loader)), "0555")
    onyx_dm = runtime / "ONYX_DM.ELF"
    if not onyx_dm.is_file():
        return fail(f"akaOS display manager binary is missing: {onyx_dm}")
    staged["/usr/bin/onyx-dm"] = (Path(os.path.realpath(onyx_dm)), "0555")

    with tempfile.TemporaryDirectory(prefix="onyx-initramfs-") as tmp_dir:
        tmp_archive = Path(tmp_dir) / "initramfs.img"
        command = [sys.executable, str(args.mkinitramfs), str(tmp_archive), "--base", str(args.archive)]
        for target, (source, mode) in sorted(staged.items()):
            if ":" in str(source):
                return fail(f"initramfs file mapping cannot contain ':' in host path: {source}")
            command.extend(["--file", f"{target}:{source}:{mode}"])
        command.extend(["--dir", "/usr/bin", "--dir", "/usr/libexec", "--dir", "/usr/lib", "--dir", "/usr/share"])
        result = subprocess.run(command, check=False)
        if result.returncode != 0:
            return result.returncode
        archive_data = tmp_archive.read_bytes()
        entry_count = struct.unpack_from("<I", archive_data, 12)[0]
        if skipped_long:
            print(f"Skipped {skipped_long} Onyx asset path(s) >= 128 VFS bytes")
        if entry_count > 8192:
            return fail(f"Onyx initramfs exceeds XSCore VFS capacity: {entry_count} > 8192")
        shutil.copyfile(tmp_archive, args.archive)
    print(f"Onyx runtime staged: {len(staged)} files, {entry_count} total VFS entries, {len(archive_data)} bytes")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
