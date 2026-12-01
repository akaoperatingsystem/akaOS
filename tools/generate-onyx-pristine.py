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
source_root = root / "build" / "upstream-source" / "cutefish"
patch = runpy.run_path(str(root / "tools" / "patch-onyx-privacy.py"))
paths = sorted(set(patch["PATCHES"]) | patch["DELETIONS"])
lines = []
for path in paths:
    repo, relative = path.split("/", 1)
    result = subprocess.run(
        ["git", "-C", str(source_root / repo), "show", f"HEAD:{relative}"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if result.returncode != 0:
        raise SystemExit(f"cannot read pinned blob {path}: {result.stderr.decode(errors='replace')}")
    digest = hashlib.sha256(result.stdout.replace(b"\r\n", b"\n")).hexdigest()
    lines.append(f"{digest}  {path}\n")
(root / "config" / "onyx-pristine.sha256").write_text("".join(lines), encoding="utf-8")
print(f"generated {len(lines)} pristine source hashes")
