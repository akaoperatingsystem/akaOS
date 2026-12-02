#!/usr/bin/env python3
import hashlib
import os
from pathlib import Path
import runpy
import subprocess
import sys

if os.name != "nt":
    raise SystemExit("run this generator on the Windows host; Git must not run inside WSL")

root = Path(__file__).resolve().parents[1]
source_root = root / "onyx"
patch = runpy.run_path(str(root / "tools" / "patch-onyx-privacy.py"))
paths = sorted(set(patch["PATCHES"]) | patch["DELETIONS"])
lines = []
for path in paths:
    repo, relative = path.split("/", 1)
    result = subprocess.run(
        ["git", "-C", str(root), "show", f"HEAD:onyx/{path}"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if result.returncode == 0:
        raw = result.stdout
    else:
        file_path = source_root / path
        if not file_path.is_file():
            raise SystemExit(f"cannot read pristine source {path}: {result.stderr.decode(errors='replace')}")
        raw = file_path.read_bytes()
    digest = hashlib.sha256(raw.replace(b"\r\n", b"\n")).hexdigest()
    lines.append(f"{digest}  {path}\n")
(root / "config" / "onyx-pristine.sha256").write_text("".join(lines), encoding="utf-8")
print(f"generated {len(lines)} pristine source hashes")
