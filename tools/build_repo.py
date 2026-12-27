#!/usr/bin/env python3
"""
Cross-platform HackOS 95 Package Repository Builder (tools/build_repo.py)
Works identically on Windows and GitHub Actions (ubuntu-latest).

Builds:
  - abi_bench.hpk  (HXA1 CLI)
  - snake.hpk      (ELF32 ET_DYN PIE GUI, ASM)
  - hackcalc.hpk   (ELF32 ET_DYN PIE GUI, ASM)
  - life95.hpk     (ELF32 ET_DYN PIE GUI, 100% C + hacklibc — when 32-bit CC available)
  - peanutgb.hpk   (ELF32 ET_DYN PIE GUI, upstream Peanut-GB Game Boy emulator)
Generates:
  - build/repo/repo.txt
  - build/repo/index.html
"""

import argparse
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = os.path.join(ROOT, "build", "repo")
OBJ = os.path.join(ROOT, "build", "pkg_obj")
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
    """Return command list prefix for compiling 32-bit i386 freestanding C, or None."""
    for name in ("i686-elf-gcc", "i686-w64-mingw32-gcc"):
        p = shutil.which(name)
        if p:
            return [p]
    for gcc_name in ("gcc",):
        p = shutil.which(gcc_name)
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


def run(cmd):
    r = subprocess.run(cmd)
    if r.returncode != 0:
        sys.exit(f"Command failed ({r.returncode}): {' '.join(cmd)}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--require-c", action="store_true", help="Fail if no 32-bit C compiler is available")
    args = ap.parse_args()

    os.makedirs(REPO, exist_ok=True)
    os.makedirs(OBJ, exist_ok=True)
    nasm = find_nasm()
    py = sys.executable

    print("[1/4] Building abi_bench (HXA1 CLI)...")
    bench_bin = os.path.join(OBJ, "abi_bench.bin")
    run([nasm, "-f", "bin", "-w+all", "-w-reloc-abs-dword", f"-I{ROOT}/",
         os.path.join(ROOT, "packages", "abi_bench", "abi_bench.asm"), "-o", bench_bin])
    run([py, MKHPK, "--hxa", bench_bin, "--entry-off", "0", "--bss", "0",
         "--name", "abi_bench", "--title", "ABI Bench", "--version", "1.0.0", "--type", "cli",
         "-o", os.path.join(REPO, "abi_bench.hpk")])

    print("[2/4] Building Neon Snake 95 (ELF32 ET_DYN PIE GUI)...")
    snake_o = os.path.join(OBJ, "snake.o")
    run([nasm, "-f", "elf32", "-w+all", "-w-reloc-abs-dword", f"-I{ROOT}/",
         os.path.join(ROOT, "packages", "snake", "snake.asm"), "-o", snake_o])
    run([py, MKHPK, "--elf-obj", snake_o, "--entry", "app_init",
         "--name", "snake", "--title", "Neon Snake 95", "--version", "1.0.0", "--type", "gui",
         "--def-w", "380", "--def-h", "370", "--min-w", "350", "--min-h", "320",
         "-o", os.path.join(REPO, "snake.hpk")])

    print("[3/4] Building HackCalc 95 (ELF32 ET_DYN PIE GUI)...")
    calc_o = os.path.join(OBJ, "hackcalc.o")
    run([nasm, "-f", "elf32", "-w+all", "-w-reloc-abs-dword", f"-I{ROOT}/",
         os.path.join(ROOT, "packages", "hackcalc", "hackcalc.asm"), "-o", calc_o])
    run([py, MKHPK, "--elf-obj", calc_o, "--entry", "app_init",
         "--name", "hackcalc", "--title", "HackCalc 95", "--version", "1.0.0", "--type", "gui",
         "--def-w", "286", "--def-h", "382", "--min-w", "280", "--min-h", "372",
         "-o", os.path.join(REPO, "hackcalc.hpk")])

    cc32 = find_cc32()
    if cc32:
        print(f"[4/5] Building Conway's Life 95 (C + hacklibc via {' '.join(cc32)})...")
        cflags = [
            "-ffreestanding", "-fno-pic", "-fno-pie", "-fno-stack-protector",
            "-fno-asynchronous-unwind-tables", "-fno-exceptions", "-O2",
            "-Wall", "-Wextra",
            f"-I{os.path.join(ROOT, 'sdk', 'include')}",
            f"-I{os.path.join(ROOT, 'sdk')}",
        ]
        # Avoid GCC emitting __stack_chk or SSE/MMX traps on older CPUs
        if "gcc" in os.path.basename(cc32[0]).lower():
            cflags += ["-mno-sse", "-mno-mmx", "-fno-builtin"]
        libc_o = os.path.join(OBJ, "hacklibc.o")
        life_o = os.path.join(OBJ, "life95.o")
        gb_o   = os.path.join(OBJ, "peanutgb.o")
        run(cc32 + cflags + ["-c", os.path.join(ROOT, "sdk", "hacklibc.c"), "-o", libc_o])
        run(cc32 + cflags + ["-c", os.path.join(ROOT, "packages", "life95", "life95.c"), "-o", life_o])
        run([py, MKHPK, "--elf-obj", life_o, libc_o, "--entry", "app_init",
             "--name", "life95", "--title", "Conway's Life 95", "--version", "1.0.0", "--type", "gui",
             "--def-w", "360", "--def-h", "336", "--min-w", "350", "--min-h", "320",
             "-o", os.path.join(REPO, "life95.hpk")])

        print(f"[5/5] Building Peanut-GB (upstream MIT Game Boy emulator via {' '.join(cc32)})...")
        run(cc32 + cflags + ["-Wno-unused-parameter", "-c",
                             os.path.join(ROOT, "packages", "peanutgb", "peanutgb.c"), "-o", gb_o])
        run([py, MKHPK, "--elf-obj", gb_o, libc_o, "--entry", "app_init",
             "--name", "peanutgb", "--title", "Peanut-GB", "--version", "1.0.0", "--type", "gui",
             "--def-w", "468", "--def-h", "376", "--min-w", "456", "--min-h", "368",
             "-o", os.path.join(REPO, "peanutgb.hpk")])
    elif args.require_c:
        sys.exit("ERROR: --require-c set, but no 32-bit C compiler found!")
    else:
        print("  [SKIP] life95.c (no 32-bit C compiler on host; built automatically on GitHub Actions)")

    print("[Repo] Generating repo.txt and index.html...")
    run([py, MKHPK, "--repo", REPO])


if __name__ == "__main__":
    main()
