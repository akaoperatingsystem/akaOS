#!/usr/bin/env python3
import argparse
import importlib.util
import os
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
FORBIDDEN_PATH = re.compile(
    r"computer[-_]?use|computer[-_]?control|electron|webview|telemetry|analytics|"
    r"sentry|crash[-_]?upload",
    re.IGNORECASE,
)
SKIP_DIRECTORIES = {".git", "third_party"}


def load_patcher():
    path = ROOT / "tools" / "patch-onyx-privacy.py"
    spec = importlib.util.spec_from_file_location("onyx_privacy_patch", path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def scan_artifacts(root, label):
    if not root.exists():
        return
    if not root.is_dir():
        raise RuntimeError(f"{label} is not a directory: {root}")
    for directory, dirs, files in os.walk(root):
        skipped = SKIP_DIRECTORIES | ({"icons"} if label == "source" else set())
        dirs[:] = sorted(name for name in dirs if name not in skipped)
        for name in sorted(files):
            path = Path(directory) / name
            relative = path.relative_to(root)
            if FORBIDDEN_PATH.search(relative.as_posix()):
                raise RuntimeError(f"forbidden {label} artifact: {relative.as_posix()}")


def main():
    parser = argparse.ArgumentParser(description="Verify Onyx source and artifact privacy exclusions")
    parser.add_argument("--source-root", type=Path, default=ROOT / "build/upstream-source/cutefish")
    parser.add_argument("--sysroot", type=Path)
    parser.add_argument("--stage", type=Path)
    args = parser.parse_args()

    patcher = load_patcher()
    try:
        patcher.patch(args.source_root.resolve(), check_only=True)
        scan_artifacts(args.source_root.resolve(), "source")
        for root, label in ((args.sysroot, "sysroot"), (args.stage, "staged")):
            if root is not None:
                scan_artifacts(root.resolve(), label)
    except (patcher.PatchError, OSError, RuntimeError) as error:
        print(f"Onyx privacy test failed: {error}", file=sys.stderr)
        return 1

    print("Onyx privacy test passed: source and artifacts contain no forbidden components")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
