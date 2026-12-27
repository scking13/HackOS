#!/usr/bin/env python3
"""
HackOS Package Recipe Scaffolder (tools/import_pkg.py)
Downloads an upstream release archive or single C file, computes its SHA-256,
discovers C source files, and writes packages/<name>/pkg.json.

Example:
  python tools/import_pkg.py --name lua --type cli --version 5.4.7 \
      --url https://www.lua.org/ftp/lua-5.4.7.tar.gz --license MIT
"""

import argparse
import hashlib
import json
import os
import shutil
import tarfile
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.path.join(ROOT, "build", "upstream_cache")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True)
    ap.add_argument("--title", default="")
    ap.add_argument("--version", default="1.0.0")
    ap.add_argument("--type", choices=["cli", "gui"], default="cli")
    ap.add_argument("--url", required=True)
    ap.add_argument("--license", default="MIT")
    ap.add_argument("--summary", default="")
    ap.add_argument("--strip", type=int, default=1)
    args = ap.parse_args()

    os.makedirs(CACHE, exist_ok=True)
    fname = os.path.basename(args.url.split("?")[0])
    dst = os.path.join(CACHE, fname)
    if not os.path.exists(dst):
        print(f"Downloading {args.url}...")
        req = urllib.request.Request(args.url, headers={"User-Agent": "HackOS-Import/1.0"})
        with urllib.request.urlopen(req, timeout=60) as resp, open(dst + ".part", "wb") as out:
            shutil.copyfileobj(resp, out)
        os.replace(dst + ".part", dst)

    h = hashlib.sha256()
    with open(dst, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    sha = h.hexdigest()

    is_archive = fname.endswith((".tar.gz", ".tgz", ".tar.bz2", ".tar.xz", ".zip"))
    if is_archive:
        upstream = {
            "url": args.url,
            "sha256": sha,
            "strip_components": args.strip,
            "globs": ["**/*.c"],
            "exclude": [],
            "include_dirs": ["."],
        }
        names = []
        if fname.endswith(".zip"):
            with zipfile.ZipFile(dst) as zf:
                names = [n for n in zf.namelist() if n.endswith(".c")][:20]
        else:
            with tarfile.open(dst, "r:*") as tf:
                names = [m.name for m in tf.getmembers() if m.isfile() and m.name.endswith(".c")][:20]
        print(f"Sample .c files ({len(names)} shown):")
        for n in names:
            print(" ", n)
    else:
        upstream = {
            "files": [{"url": args.url, "sha256": sha, "dest": fname}],
            "sources": [fname] if fname.endswith(".c") else [],
            "include_dirs": ["."],
        }

    recipe = {
        "name": args.name,
        "title": args.title or args.name,
        "version": args.version,
        "type": args.type,
        "lang": "c",
        "format": "elf32",
        "crt": "cli" if args.type == "cli" else "gui",
        "license": args.license,
        "summary": args.summary or f"Upstream {args.name}",
        "opt": "-Os",
        "cflags": [],
        "sources": [],
        "upstream": upstream,
    }
    pkg_dir = os.path.join(ROOT, "packages", args.name)
    os.makedirs(pkg_dir, exist_ok=True)
    out_p = os.path.join(pkg_dir, "pkg.json")
    with open(out_p, "w", encoding="utf-8", newline="\n") as f:
        json.dump(recipe, f, indent=2)
        f.write("\n")
    print(f"Wrote {out_p} (sha256={sha})")


if __name__ == "__main__":
    main()
