#!/usr/bin/env python3
"""Apply deterministic akaOS target patches to pinned Cutefish sources."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys


MANIFEST_NAME = ".onyx-akaos-patched.json"
PATCH_DATA = Path(__file__).resolve().with_name("onyx-akaos.json")


def sha256_lf(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def apply_akaos_patches(source_root: Path, check_only: bool = False) -> None:
    spec = json.loads(PATCH_DATA.read_text(encoding="utf-8"))
    entries = spec["entries"]
    pending = []
    manifest_files = {}

    for entry in entries:
        rel = entry["path"]
        target = source_root / rel
        if not target.is_file():
            raise RuntimeError(f"missing Onyx target file for akaOS patch: {target}")
        raw = target.read_bytes()
        newline = b"\r\n" if b"\r\n" in raw else b"\n"
        text = raw.decode("utf-8").replace("\r\n", "\n")
        digest = sha256_lf(text)
        if digest == entry["after_sha256"]:
            manifest_files[rel] = digest
            continue
        if digest != entry["before_sha256"]:
            raise RuntimeError(
                f"{rel}: unexpected contents (sha256 {digest}); "
                f"expected pristine {entry['before_sha256']} or patched {entry['after_sha256']}"
            )
        patched = text
        for hunk in entry["hunks"]:
            old = hunk["old"]
            new = hunk["new"]
            count = patched.count(old)
            if count != 1:
                raise RuntimeError(f"{rel}: expected 1 match for akaOS hunk, found {count}")
            patched = patched.replace(old, new, 1)
        if sha256_lf(patched) != entry["after_sha256"]:
            raise RuntimeError(f"{rel}: post-patch sha256 verification failed")
        manifest_files[rel] = entry["after_sha256"]
        pending.append((target, patched, newline))

    if check_only:
        if pending:
            raise RuntimeError(f"{len(pending)} file(s) still require tools/patch-onyx-akaos.py")
        print(f"Onyx akaOS target patch verified ({len(manifest_files)} files).")
        return

    for target, patched, newline in pending:
        out_bytes = patched.replace("\n", newline.decode("ascii")).encode("utf-8")
        target.write_bytes(out_bytes)

    manifest_path = source_root / MANIFEST_NAME
    manifest_path.write_text(
        json.dumps({"format": 1, "files": manifest_files}, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    if pending:
        print(f"Applied Onyx akaOS target patch to {len(pending)} file(s) ({len(manifest_files)} total).")
    else:
        print(f"Onyx akaOS target patch already applied and verified ({len(manifest_files)} files).")


def main() -> int:
    parser = argparse.ArgumentParser(description="Apply deterministic akaOS patches to Onyx sources")
    parser.add_argument("source_root", nargs="?", type=Path,
                        default=Path(__file__).resolve().parents[1] / "build/upstream-source/cutefish")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    try:
        apply_akaos_patches(args.source_root.resolve(), check_only=args.check)
    except (OSError, RuntimeError, ValueError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
