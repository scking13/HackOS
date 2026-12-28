#!/usr/bin/env python3
"""
Declarative HackOS Ports / Package Repository Builder (tools/build_repo.py)

Auto-discovers every `packages/*/pkg.json` recipe, downloads & SHA-256-verifies
upstream archives/files into `build/upstream_cache/`, builds ASM & C packages
into `.hpk` containers, and generates `build/repo/repo.txt` + `index.html`.

Flags:
  --require-c     Fail if no 32-bit C compiler is available (used on GitHub CI)
  --only a,b,c    Only process the named packages
  --host-test     Compile C packages as freestanding 64-bit -nostdlib DLLs into
                  build/host_dlls/ to verify symbol resolution & runtime on Windows
  --update-sha    Write computed SHA-256 back into pkg.json when sha256 is empty
"""

import argparse
import glob
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tarfile
import time
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = os.path.join(ROOT, "build", "repo")
OBJ = os.path.join(ROOT, "build", "pkg_obj")
CACHE = os.path.join(ROOT, "build", "upstream_cache")
SRC_WORK = os.path.join(ROOT, "build", "upstream_src")
HOST_DLLS = os.path.join(ROOT, "build", "host_dlls")
MKHPK = os.path.join(ROOT, "tools", "mkhpk.py")


def find_nasm():
    n = shutil.which("nasm")
    if n:
        return n
    win_cand = os.path.expandvars(r"%LOCALAPPDATA%\bin\NASM\nasm.exe")
    if os.path.exists(win_cand):
        return win_cand
    sys.exit("ERROR: nasm not found")


def find_cc32():
    for name in ("i686-elf-gcc", "i686-w64-mingw32-gcc"):
        p = shutil.which(name)
        if p:
            return [p]
    p = shutil.which("gcc")
    if p:
        test = subprocess.run(
            [p, "-m32", "-ffreestanding", "-x", "c", "-c", "-", "-o", os.devnull],
            input=b"int f(void){return 0;}\n",
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if test.returncode == 0:
            return [p, "-m32"]
    clang = shutil.which("clang")
    if clang:
        test = subprocess.run(
            [clang, "--target=i386-none-elf", "-ffreestanding", "-x", "c", "-c", "-", "-o", os.devnull],
            input=b"int f(void){return 0;}\n",
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if test.returncode == 0:
            return [clang, "--target=i386-none-elf"]
    return None


def find_host_cc():
    p = shutil.which("gcc")
    if p:
        return p
    win_gcc = r"C:\msys64\ucrt64\bin\gcc.exe"
    if os.path.exists(win_gcc):
        return win_gcc
    return None


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def download_cached(url: str, dst: str, expected_sha: str, update_sha=False) -> str:
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    if not os.path.exists(dst):
        print(f"    [fetch] {url}")
        part = dst + ".part"
        last_err = None
        for attempt in range(1, 4):
            try:
                req = urllib.request.Request(url, headers={"User-Agent": "HackOS-Ports/1.0"})
                with urllib.request.urlopen(req, timeout=60) as resp:
                    cl_hdr = resp.headers.get("Content-Length")
                    expected_len = int(cl_hdr) if cl_hdr and cl_hdr.isdigit() else None
                    total = 0
                    with open(part, "wb") as out:
                        while True:
                            chunk = resp.read(65536)
                            if not chunk:
                                break
                            out.write(chunk)
                            total += len(chunk)
                    if expected_len is not None and total != expected_len:
                        raise IOError(f"Short read: got {total} of {expected_len} bytes")
                os.replace(part, dst)
                last_err = None
                break
            except Exception as exc:
                last_err = exc
                if os.path.exists(part):
                    try:
                        os.remove(part)
                    except OSError:
                        pass
                if attempt < 3:
                    print(f"    [retry {attempt}/3] {exc}")
                    time.sleep(1.0)
        if last_err is not None:
            raise last_err
    actual = sha256_file(dst)
    if expected_sha and actual.lower() != expected_sha.lower():
        raise RuntimeError(f"SHA-256 mismatch for {url}\n  expected: {expected_sha}\n  actual:   {actual}")
    return actual


def extract_archive(archive_path: str, out_dir: str, strip_components: int = 0):
    if os.path.exists(out_dir):
        shutil.rmtree(out_dir)
    os.makedirs(out_dir, exist_ok=True)

    def _strip(name: str):
        parts = name.replace("\\", "/").lstrip("/").split("/")
        if parts and parts[0] == ".":
            parts = parts[1:]
        if strip_components > 0:
            if len(parts) <= strip_components:
                return None
            parts = parts[strip_components:]
        if not parts or any(p == ".." for p in parts):
            return None
        return "/".join(parts)

    if archive_path.endswith(".zip"):
        with zipfile.ZipFile(archive_path, "r") as zf:
            for info in zf.infolist():
                if info.is_dir():
                    continue
                rel = _strip(info.filename)
                if not rel:
                    continue
                target = os.path.join(out_dir, rel)
                os.makedirs(os.path.dirname(target), exist_ok=True)
                with zf.open(info, "r") as src, open(target, "wb") as dst:
                    shutil.copyfileobj(src, dst)
    elif archive_path.endswith((".tar.gz", ".tgz", ".tar.bz2", ".tar.xz")):
        mode = "r:*"
        with tarfile.open(archive_path, mode) as tf:
            for mem in tf.getmembers():
                if not mem.isfile():
                    continue
                rel = _strip(mem.name)
                if not rel:
                    continue
                if os.name == "nt" and any(ch in rel for ch in ':*?"<>|'):
                    continue
                target = os.path.join(out_dir, rel)
                os.makedirs(os.path.dirname(target), exist_ok=True)
                src = tf.extractfile(mem)
                if src:
                    with src, open(target, "wb") as dst:
                        shutil.copyfileobj(src, dst)
    else:
        raise ValueError(f"Unsupported archive format: {archive_path}")


def prepare_upstream(pkg_dir: str, recipe: dict, recipe_path: str, update_sha=False):
    """Fetch/extract upstream sources and return (up_dir, extra_sources, extra_includes)."""
    up = recipe.get("upstream")
    if not up:
        return None, None, [], []

    name = recipe["name"]
    up_dir = os.path.join(SRC_WORK, name)
    changed = False

    if "url" in up:
        url = up["url"]
        fname = up.get("archive_name") or os.path.basename(url.split("?")[0])
        arc_path = os.path.join(CACHE, fname)
        actual = download_cached(url, arc_path, up.get("sha256", ""), update_sha=update_sha)
        if not up.get("sha256") and update_sha:
            up["sha256"] = actual
            changed = True
        stamp = os.path.join(up_dir, ".stamp")
        if not os.path.exists(stamp) or open(stamp).read().strip() != actual:
            print(f"    [extract] {fname} -> build/upstream_src/{name}")
            extract_archive(arc_path, up_dir, int(up.get("strip_components", 1)))
            with open(stamp, "w") as sf:
                sf.write(actual)
    file_items = list(up.get("files", [])) + list(up.get("extra_files", []))
    if file_items:
        os.makedirs(up_dir, exist_ok=True)
        for item in file_items:
            url = item["url"]
            dest = item.get("dest") or os.path.basename(url.split("?")[0])
            cache_dst = os.path.join(CACHE, name, dest)
            actual = download_cached(url, cache_dst, item.get("sha256", ""), update_sha=update_sha)
            if not item.get("sha256") and update_sha:
                item["sha256"] = actual
                changed = True
            target = os.path.join(up_dir, dest)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            shutil.copy2(cache_dst, target)

    if changed:
        with open(recipe_path, "w", encoding="utf-8", newline="\n") as f:
            json.dump(recipe, f, indent=2)
            f.write("\n")

    # Write optional generated headers (e.g., config.h) without touching upstream files
    gen = recipe.get("generated_files") or {}
    gen_dir = os.path.join(up_dir, "_hackos_gen")
    if gen:
        os.makedirs(gen_dir, exist_ok=True)
        for rel, content in gen.items():
            target = os.path.join(gen_dir, rel)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with open(target, "w", encoding="utf-8", newline="\n") as gf:
                gf.write(content)

    # Resolve upstream source files
    extra_srcs = []
    excludes = set(os.path.normpath(x) for x in up.get("exclude", []))
    for pat in up.get("globs", []):
        for p in sorted(glob.glob(os.path.join(up_dir, pat), recursive=True)):
            rel = os.path.normpath(os.path.relpath(p, up_dir))
            if rel in excludes or os.path.basename(rel) in excludes:
                continue
            extra_srcs.append(p)
    for rel in up.get("sources", []):
        p = os.path.join(up_dir, rel)
        if not os.path.exists(p):
            raise FileNotFoundError(f"{name}: missing upstream source {rel} in {up_dir}")
        if p not in extra_srcs:
            extra_srcs.append(p)

    extra_incs = []
    if gen:
        extra_incs.append(gen_dir)
    for inc in up.get("include_dirs", ["."]):
        extra_incs.append(os.path.join(up_dir, inc))

    return up_dir, gen_dir, extra_srcs, extra_incs


def _resolve_mod_sources(mod: dict, pkg_dir: str, up_dir: str, gen_dir: str):
    """Resolve source paths for a declarative build module."""
    def _base_tok(p: str) -> str:
        if p.startswith("$GEN/"):
            return os.path.join(gen_dir, p[5:])
        if p.startswith("$PKG/"):
            return os.path.join(pkg_dir, p[5:])
        return os.path.join(up_dir, p) if up_dir else os.path.join(pkg_dir, p)

    excludes = set(os.path.normpath(x) for x in mod.get("exclude", []))
    out = []
    seen = set()
    for pat in mod.get("globs", []):
        full_pat = _base_tok(pat)
        for p in sorted(glob.glob(full_pat, recursive=True)):
            rel = os.path.normpath(os.path.relpath(p, up_dir)) if up_dir and p.startswith(up_dir) else os.path.normpath(os.path.basename(p))
            if rel in excludes or os.path.basename(rel) in excludes:
                continue
            np = os.path.normpath(p)
            if np not in seen:
                seen.add(np)
                out.append(p)
    for rel in mod.get("sources", []):
        p = _base_tok(rel)
        if not os.path.exists(p):
            raise FileNotFoundError(f"module {mod.get('name')}: missing source {p}")
        np = os.path.normpath(p)
        if np not in seen:
            seen.add(np)
            out.append(p)
    return out


def _resolve_mod_incs(mod: dict, pkg_dir: str, up_dir: str, gen_dir: str):
    out = []
    for inc in mod.get("include_dirs", []):
        if inc == "$GEN":
            out.append(gen_dir)
        elif inc.startswith("$GEN/"):
            out.append(os.path.join(gen_dir, inc[5:]))
        elif inc == "$PKG":
            out.append(pkg_dir)
        elif inc.startswith("$PKG/"):
            out.append(os.path.join(pkg_dir, inc[5:]))
        else:
            out.append(os.path.join(up_dir, inc) if up_dir else os.path.join(pkg_dir, inc))
    return out


def run(cmd):
    r = subprocess.run(cmd)
    if r.returncode != 0:
        raise RuntimeError(f"Command failed ({r.returncode}): {' '.join(cmd)}")


def build_asm_package(nasm, py, pkg_dir, recipe):
    name = recipe["name"]
    src = os.path.join(pkg_dir, recipe["sources"][0])
    fmt = recipe.get("format", "elf32")
    title = recipe.get("title", name)
    ver = recipe.get("version", "1.0.0")
    ptype = recipe.get("type", "gui")
    out_hpk = os.path.join(REPO, f"{name}.hpk")

    if fmt == "hxa1":
        bin_p = os.path.join(OBJ, f"{name}.bin")
        run([nasm, "-f", "bin", "-w+all", "-w-reloc-abs-dword", f"-I{ROOT}/", src, "-o", bin_p])
        run([py, MKHPK, "--hxa", bin_p, "--entry-off", str(recipe.get("entry_off", 0)),
             "--bss", str(recipe.get("bss", 0)),
             "--name", name, "--title", title, "--version", ver, "--type", ptype, "-o", out_hpk])
    else:
        obj_p = os.path.join(OBJ, f"{name}.o")
        run([nasm, "-f", "elf32", "-w+all", "-w-reloc-abs-dword", f"-I{ROOT}/", src, "-o", obj_p])
        cmd = [py, MKHPK, "--elf-obj", obj_p, "--entry", recipe.get("entry", "app_init"),
               "--name", name, "--title", title, "--version", ver, "--type", ptype, "-o", out_hpk]
        if "abi" in recipe:
            cmd += ["--abi", str(recipe["abi"])]
        if recipe.get("kmod"):
            cmd.append("--kmod")
        for k, flag in (("def_w", "--def-w"), ("def_h", "--def-h"), ("min_w", "--min-w"), ("min_h", "--min-h")):
            if k in recipe:
                cmd += [flag, str(recipe[k])]
        run(cmd)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--require-c", action="store_true", help="Fail if no 32-bit C compiler is available")
    ap.add_argument("--only", default="", help="Comma-separated list of packages to build")
    ap.add_argument("--host-test", action="store_true", help="Compile C packages as freestanding host DLLs")
    ap.add_argument("--update-sha", action="store_true", help="Populate empty upstream sha256 values")
    args = ap.parse_args()

    os.makedirs(REPO, exist_ok=True)
    os.makedirs(OBJ, exist_ok=True)
    os.makedirs(CACHE, exist_ok=True)
    os.makedirs(SRC_WORK, exist_ok=True)

    only_set = set(x.strip() for x in args.only.split(",") if x.strip())
    recipe_paths = sorted(glob.glob(os.path.join(ROOT, "packages", "*", "pkg.json")))
    if not recipe_paths:
        sys.exit("ERROR: No packages/*/pkg.json recipes found!")

    nasm = find_nasm()
    py = sys.executable
    cc32 = find_cc32()
    host_cc = find_host_cc() if args.host_test else None

    if args.require_c and not cc32:
        sys.exit("ERROR: --require-c set, but no 32-bit C compiler found!")

    # Pre-compile shared 32-bit SDK objects when cc32 is available
    sdk_objs_base = []
    sdk_crt0_cli = None
    if cc32:
        base_cflags = [
            "-ffreestanding", "-fno-pic", "-fno-pie", "-fno-stack-protector",
            "-fno-asynchronous-unwind-tables", "-fno-exceptions", "-O2",
            f"-I{os.path.join(ROOT, 'sdk', 'include')}",
            f"-I{os.path.join(ROOT, 'sdk')}",
        ]
        if "gcc" in os.path.basename(cc32[0]).lower():
            base_cflags += ["-mno-sse", "-mno-mmx", "-fno-builtin"]
        libc_o = os.path.join(OBJ, "hacklibc.o")
        setjmp_o = os.path.join(OBJ, "setjmp_i386.o")
        crt0_o = os.path.join(OBJ, "crt0_cli.o")
        run(cc32 + base_cflags + ["-c", os.path.join(ROOT, "sdk", "hacklibc.c"), "-o", libc_o])
        run([nasm, "-f", "elf32", os.path.join(ROOT, "sdk", "setjmp_i386.asm"), "-o", setjmp_o])
        run(cc32 + base_cflags + ["-c", os.path.join(ROOT, "sdk", "crt0_cli.c"), "-o", crt0_o])
        sdk_objs_base = [libc_o, setjmp_o]
        sdk_crt0_cli = crt0_o

    if args.host_test:
        if not host_cc:
            sys.exit("ERROR: --host-test requested, but no host gcc found!")
        os.makedirs(HOST_DLLS, exist_ok=True)
        # Ensure MSYS2 bin dir is on PATH for cc1/ld
        cc_dir = os.path.dirname(host_cc)
        if cc_dir and cc_dir not in os.environ.get("PATH", ""):
            os.environ["PATH"] = cc_dir + os.pathsep + os.environ.get("PATH", "")

    failures = []
    for rp in recipe_paths:
        pkg_dir = os.path.dirname(rp)
        recipe = json.load(open(rp, "r", encoding="utf-8"))
        name = recipe["name"]
        if only_set and name not in only_set:
            continue
        lang = recipe.get("lang", "c")
        print(f"[{name}] {recipe.get('title', name)} v{recipe.get('version', '1.0.0')} ({lang}/{recipe.get('type', 'gui')})")

        try:
            if lang == "asm":
                build_asm_package(nasm, py, pkg_dir, recipe)
                continue

            # C package: prepare upstream sources
            up_dir, gen_dir, up_srcs, up_incs = prepare_upstream(pkg_dir, recipe, rp, update_sha=args.update_sha)
            prep_script = recipe.get("prep_script")
            if prep_script and up_dir:
                os.makedirs(gen_dir, exist_ok=True)
                tool_cc = find_host_cc() or (cc32[0] if cc32 else "gcc")
                tool_dir = os.path.dirname(tool_cc)
                if tool_dir and tool_dir not in os.environ.get("PATH", ""):
                    os.environ["PATH"] = tool_dir + os.pathsep + os.environ.get("PATH", "")
                run([py, os.path.join(pkg_dir, prep_script), up_dir, gen_dir, tool_cc])

            local_srcs = [os.path.join(pkg_dir, s) for s in recipe.get("sources", [])]
            all_srcs = local_srcs + up_srcs
            local_incs = [os.path.join(pkg_dir, d) for d in recipe.get("local_include_dirs", [])]
            all_incs = [os.path.join(ROOT, "sdk", "include"), os.path.join(ROOT, "sdk")] + local_incs + [pkg_dir] + up_incs
            extra_cflags = list(recipe.get("cflags", []))
            opt_flag = recipe.get("opt", "-O2")
            modules = recipe.get("modules")

            if modules:
                if cc32:
                    pkg_obj_dir = os.path.join(OBJ, name)
                    os.makedirs(pkg_obj_dir, exist_ok=True)
                    base_cf = [
                        "-ffreestanding", "-fno-pic", "-fno-pie", "-fno-stack-protector",
                        "-fno-asynchronous-unwind-tables", "-fno-exceptions", opt_flag,
                        "-Wno-unused-parameter", "-Wno-sign-compare", "-Wno-implicit-fallthrough",
                    ]
                    if "gcc" in os.path.basename(cc32[0]).lower():
                        base_cf += ["-mno-sse", "-mno-mmx", "-fno-builtin"]
                    base_cf += extra_cflags
                    rp_mtime = os.path.getmtime(rp)

                    objs = []
                    for mi, mod in enumerate(modules):
                        mname = mod.get("name", f"mod{mi}")
                        m_dir = os.path.join(pkg_obj_dir, f"{mi:02d}_{mname}")
                        os.makedirs(m_dir, exist_ok=True)
                        m_srcs = _resolve_mod_sources(mod, pkg_dir, up_dir, gen_dir)
                        m_incs = (
                            local_incs
                            + [os.path.join(ROOT, "sdk", "include"), os.path.join(ROOT, "sdk")]
                            + _resolve_mod_incs(mod, pkg_dir, up_dir, gen_dir)
                        )
                        m_cf = list(base_cf) + [f"-I{inc}" for inc in m_incs] + list(mod.get("cflags", []))
                        for si, s in enumerate(m_srcs):
                            base = os.path.splitext(os.path.basename(s))[0]
                            o = os.path.join(m_dir, f"{si:03d}_{base}.o")
                            if not os.path.exists(o) or os.path.getmtime(o) < max(os.path.getmtime(s), rp_mtime):
                                run(cc32 + m_cf + ["-c", s, "-o", o])
                            objs.append(os.path.relpath(o, ROOT))

                    link_objs = objs + [os.path.relpath(x, ROOT) for x in sdk_objs_base]
                    entry = recipe.get("entry", "app_main" if recipe.get("type") == "cli" else "app_init")
                    if recipe.get("crt") == "cli":
                        link_objs.append(os.path.relpath(sdk_crt0_cli, ROOT))
                        entry = "app_main"

                    out_hpk = os.path.join(REPO, f"{name}.hpk")
                    cmd = [py, MKHPK, "--elf-obj"] + link_objs + [
                        "--entry", entry,
                        "--name", name, "--title", recipe.get("title", name),
                        "--version", recipe.get("version", "1.0.0"),
                        "--type", recipe.get("type", "gui"),
                        "-o", out_hpk,
                    ]
                    if "abi" in recipe:
                        cmd += ["--abi", str(recipe["abi"])]
                    if recipe.get("kmod"):
                        cmd.append("--kmod")
                    for k, flag in (("def_w", "--def-w"), ("def_h", "--def-h"), ("min_w", "--min-w"), ("min_h", "--min-h")):
                        if k in recipe:
                            cmd += [flag, str(recipe[k])]
                    run(cmd)
                elif args.host_test:
                    h_obj_root = os.path.join(ROOT, "build", "pkg_obj_host", name)
                    os.makedirs(h_obj_root, exist_ok=True)
                    base_cf = [
                        "-DHACKLIBC_HOST_TEST", "-nostdinc", "-fno-builtin",
                        "-fno-stack-protector", "-fno-asynchronous-unwind-tables",
                        "-mno-stack-arg-probe",
                        "-U_WIN32", "-U_WIN64", "-UWIN32", "-U__WIN32", "-U__WIN32__", "-U__WIN64__",
                        "-U__MINGW32__", "-U__MINGW64__",
                        opt_flag,
                        "-Wno-unused-parameter", "-Wno-sign-compare", "-Wno-implicit-fallthrough",
                    ] + extra_cflags + list(recipe.get("host_cflags", []))
                    shim_inc = f"-I{os.path.join(ROOT, 'sdk', 'host_shim')}"
                    rp_mtime = os.path.getmtime(rp)

                    h_objs = []
                    for mi, mod in enumerate(modules):
                        mname = mod.get("name", f"mod{mi}")
                        m_dir = os.path.join(h_obj_root, f"{mi:02d}_{mname}")
                        os.makedirs(m_dir, exist_ok=True)
                        m_srcs = _resolve_mod_sources(mod, pkg_dir, up_dir, gen_dir)
                        m_incs = (
                            local_incs
                            + [os.path.join(ROOT, "sdk", "include"), os.path.join(ROOT, "sdk")]
                            + _resolve_mod_incs(mod, pkg_dir, up_dir, gen_dir)
                        )
                        m_cf = list(base_cf) + [f"-I{inc}" for inc in m_incs] + [shim_inc] + list(mod.get("cflags", []))
                        for si, s in enumerate(m_srcs):
                            base = os.path.splitext(os.path.basename(s))[0]
                            o = os.path.join(m_dir, f"{si:03d}_{base}.o")
                            if not os.path.exists(o) or os.path.getmtime(o) < max(os.path.getmtime(s), rp_mtime):
                                run([host_cc] + m_cf + ["-c", s, "-o", o])
                            h_objs.append(o)

                    # Compile hacklibc.c (+ optional crt0_cli.c)
                    sdk_cf = (
                        list(base_cf)
                        + [f"-I{inc}" for inc in local_incs]
                        + [
                            f"-I{os.path.join(ROOT, 'sdk', 'include')}",
                            f"-I{os.path.join(ROOT, 'sdk')}",
                            shim_inc,
                        ]
                    )
                    libc_h_o = os.path.join(h_obj_root, "hacklibc.o")
                    libc_s = os.path.join(ROOT, "sdk", "hacklibc.c")
                    if not os.path.exists(libc_h_o) or os.path.getmtime(libc_h_o) < os.path.getmtime(libc_s):
                        run([host_cc] + sdk_cf + ["-c", libc_s, "-o", libc_h_o])
                    h_objs.append(libc_h_o)
                    if recipe.get("crt") == "cli":
                        crt_h_o = os.path.join(h_obj_root, "crt0_cli.o")
                        crt_s = os.path.join(ROOT, "sdk", "crt0_cli.c")
                        if not os.path.exists(crt_h_o) or os.path.getmtime(crt_h_o) < os.path.getmtime(crt_s):
                            run([host_cc] + sdk_cf + ["-c", crt_s, "-o", crt_h_o])
                        h_objs.append(crt_h_o)

                    rsp_path = os.path.join(h_obj_root, "objs.rsp")
                    with open(rsp_path, "w", encoding="utf-8", newline="\n") as rf:
                        for o in h_objs:
                            rf.write('"' + o.replace("\\", "/") + '"\n')
                    dll_out = os.path.join(HOST_DLLS, f"{name}.dll")
                    run([host_cc, "-shared", "-nostdlib", "-Wl,--entry=0,--export-all-symbols",
                         f"@{rsp_path}", "-o", dll_out])
                    print(f"    [host-dll] {dll_out} ({os.path.getsize(dll_out):,} B)")
                else:
                    print(f"    [skip] C package (no 32-bit CC on host; built automatically on GitHub Actions)")
                continue

            if cc32:
                pkg_obj_dir = os.path.join(OBJ, name)
                os.makedirs(pkg_obj_dir, exist_ok=True)
                cflags = [
                    "-ffreestanding", "-fno-pic", "-fno-pie", "-fno-stack-protector",
                    "-fno-asynchronous-unwind-tables", "-fno-exceptions", opt_flag,
                    "-Wno-unused-parameter",
                ]
                if "gcc" in os.path.basename(cc32[0]).lower():
                    cflags += ["-mno-sse", "-mno-mmx", "-fno-builtin"]
                for inc in all_incs:
                    cflags.append(f"-I{inc}")
                cflags += extra_cflags

                objs = []
                for idx, s in enumerate(all_srcs):
                    base = os.path.splitext(os.path.basename(s))[0]
                    o = os.path.join(pkg_obj_dir, f"{idx:02d}_{base}.o")
                    run(cc32 + cflags + ["-c", s, "-o", o])
                    objs.append(o)

                link_objs = objs + sdk_objs_base
                entry = recipe.get("entry", "app_main" if recipe.get("type") == "cli" else "app_init")
                if recipe.get("crt") == "cli":
                    link_objs.append(sdk_crt0_cli)
                    entry = "app_main"

                out_hpk = os.path.join(REPO, f"{name}.hpk")
                cmd = [py, MKHPK, "--elf-obj"] + link_objs + [
                    "--entry", entry,
                    "--name", name, "--title", recipe.get("title", name),
                    "--version", recipe.get("version", "1.0.0"),
                    "--type", recipe.get("type", "gui"),
                    "-o", out_hpk,
                ]
                if "abi" in recipe:
                    cmd += ["--abi", str(recipe["abi"])]
                if recipe.get("kmod"):
                    cmd.append("--kmod")
                for k, flag in (("def_w", "--def-w"), ("def_h", "--def-h"), ("min_w", "--min-w"), ("min_h", "--min-h")):
                    if k in recipe:
                        cmd += [flag, str(recipe[k])]
                run(cmd)
            elif args.host_test:
                h_cflags = [
                    "-DHACKLIBC_HOST_TEST", "-nostdinc", "-shared", "-nostdlib", "-fno-builtin",
                    "-fno-stack-protector", "-fno-asynchronous-unwind-tables",
                    "-mno-stack-arg-probe",
                    "-U_WIN32", "-U_WIN64", "-UWIN32", "-U__WIN32", "-U__WIN32__", "-U__WIN64__",
                    "-U__MINGW32__", "-U__MINGW64__",
                    opt_flag,
                    "-Wno-unused-parameter", "-Wno-sign-compare", "-Wno-implicit-fallthrough",
                    "-Wl,--entry=0,--export-all-symbols",
                ]
                for inc in all_incs:
                    h_cflags.append(f"-I{inc}")
                # Append GCC-builtin freestanding shim AFTER sdk/include and sdk (host-test only)
                h_cflags.append(f"-I{os.path.join(ROOT, 'sdk', 'host_shim')}")
                h_cflags += extra_cflags
                host_srcs = all_srcs + [os.path.join(ROOT, "sdk", "hacklibc.c")]
                if recipe.get("crt") == "cli":
                    host_srcs.append(os.path.join(ROOT, "sdk", "crt0_cli.c"))
                dll_out = os.path.join(HOST_DLLS, f"{name}.dll")
                run([host_cc] + h_cflags + host_srcs + ["-o", dll_out])
                print(f"    [host-dll] {dll_out} ({os.path.getsize(dll_out):,} B)")
            else:
                print(f"    [skip] C package (no 32-bit CC on host; built automatically on GitHub Actions)")
        except Exception as exc:
            print(f"    [FAIL] {name}: {exc}")
            failures.append((name, str(exc)))

    if not args.only:
        print("[Repo] Generating repo.txt and index.html...")
        run([py, MKHPK, "--repo", REPO])

    if failures:
        print("\nFAILURES:")
        for nm, err in failures:
            print(f"  - {nm}: {err}")
        sys.exit(1)


if __name__ == "__main__":
    main()
