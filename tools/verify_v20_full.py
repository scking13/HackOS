#!/usr/bin/env python3
"""
End-to-end visual verification for HackOS v0.20.0:
  1. build/verify_v20_splash.png  - HackOS vector block logo + live boot progress bar
  2. build/verify_v20_arch.png    - Terminal: archinfo, threads, r3test, /APPS ls
  3. build/verify_v20_sysapps.png - Ring-3 /APPS/hackdoom.hpk + /APPS/paint95.hpk open simultaneously
"""
import os
import shutil
import socket
import subprocess
import time

from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.path.join(ROOT, "build")
IMG_SRC = os.path.join(BUILD, "hackos.img")
HDD = os.path.join(BUILD, "verify_v20_hdd.img")
QEMU = r"C:\Program Files\qemu\qemu-system-i386.exe"
MON_PORT = 4463

KEYMAP = {
    " ": "spc", ".": "dot", ":": "shift-semicolon", "/": "slash",
    "-": "minus", "_": "shift-minus", "=": "equal", "+": "shift-equal",
}


class QemuMon:
    def __init__(self, port):
        self.s = socket.create_connection(("127.0.0.1", port), timeout=10)
        self.s.settimeout(5)
        try:
            self.s.recv(4096)
        except Exception:
            pass

    def cmd(self, line, wait=0.12):
        self.s.sendall((line + "\n").encode("ascii"))
        time.sleep(wait)
        try:
            self.s.setblocking(False)
            self.s.recv(4096)
        except Exception:
            pass
        finally:
            self.s.setblocking(True)

    def key(self, k, wait=0.05):
        self.cmd(f"sendkey {k}", wait)

    def type_text(self, text, wait=0.035):
        for ch in text:
            if ch in KEYMAP:
                self.key(KEYMAP[ch], wait)
            elif ch.isupper():
                self.key(f"shift-{ch.lower()}", wait)
            else:
                self.key(ch, wait)

    def enter(self, wait=0.35):
        self.key("ret", wait)

    def screendump(self, path):
        self.cmd("screendump " + path.replace("\\", "/"), 0.5)

    def close(self):
        try:
            self.cmd("quit", 0.2)
            self.s.close()
        except Exception:
            pass


def move_mouse_to(mon, cur, target):
    dx, dy = target[0] - cur[0], target[1] - cur[1]
    while dx != 0 or dy != 0:
        sx = max(-120, min(120, dx))
        sy = max(-120, min(120, dy))
        mon.cmd(f"mouse_move {sx} {sy}", 0.03)
        dx -= sx
        dy -= sy
    return target


def click_at(mon, cur, target, wait=0.25):
    cur = move_mouse_to(mon, cur, target)
    mon.cmd("mouse_button 1", 0.08)
    mon.cmd("mouse_button 0", wait)
    return cur


def ppm_to_png(ppm_path, png_path):
    Image.open(ppm_path).save(png_path)
    os.remove(ppm_path)
    print(f"  Saved {png_path}")


def is_mostly_black(png_path):
    im = Image.open(png_path).convert("RGB")
    ext = im.getextrema()
    return all(hi < 10 for _, hi in ext)


def main():
    shutil.copyfile(IMG_SRC, HDD)
    proc = subprocess.Popen(
        [
            QEMU,
            "-drive", f"format=raw,file={HDD},index=0,media=disk",
            "-m", "256",
            "-vga", "std",
            "-netdev", "user,id=net0",
            "-device", "e1000,netdev=net0",
            "-display", "none",
            "-monitor", f"tcp:127.0.0.1:{MON_PORT},server,nowait",
        ],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    mon = None
    try:
        for _ in range(40):
            try:
                mon = QemuMon(MON_PORT)
                break
            except Exception:
                time.sleep(0.2)
        if mon is None:
            raise RuntimeError("Could not connect to QEMU monitor")

        # 1. Capture HackOS Boot Splash Screen (poll between 3s and 12s until non-black)
        p_spl_ppm = os.path.join(BUILD, "verify_v20_splash.ppm")
        p_spl_png = os.path.join(BUILD, "verify_v20_splash.png")
        for attempt in range(18):
            time.sleep(0.6)
            mon.screendump(p_spl_ppm)
            if os.path.exists(p_spl_ppm):
                ppm_to_png(p_spl_ppm, p_spl_png)
                if not is_mostly_black(p_spl_png):
                    print(f"  OK Boot splash captured on attempt {attempt + 1}!")
                    break

        # Wait for full desktop init
        time.sleep(10.0)
        cur = (512, 384)

        # 2. Terminal checks: archinfo, threads, /APPS listing
        cur = click_at(mon, cur, (152, 753), 0.5)
        mon.type_text("archinfo"); mon.enter(0.4)
        mon.type_text("threads"); mon.enter(0.4)
        mon.type_text("cd /apps"); mon.enter(0.4)
        mon.type_text("ls"); mon.enter(0.4)
        p_arch_ppm = os.path.join(BUILD, "verify_v20_arch.ppm")
        p_arch_png = os.path.join(BUILD, "verify_v20_arch.png")
        mon.screendump(p_arch_ppm)
        ppm_to_png(p_arch_ppm, p_arch_png)

        # 3. Launch evicted Ring-3 /APPS/hackdoom.hpk & /APPS/paint95.hpk!
        mon.type_text("cd /"); mon.enter(0.3)
        mon.type_text("doom"); mon.enter(0.9)
        cur = click_at(mon, cur, (152, 753), 0.4)
        mon.type_text("paint"); mon.enter(0.9)
        p_sa_ppm = os.path.join(BUILD, "verify_v20_sysapps.ppm")
        p_sa_png = os.path.join(BUILD, "verify_v20_sysapps.png")
        mon.screendump(p_sa_ppm)
        ppm_to_png(p_sa_ppm, p_sa_png)
    finally:
        if mon:
            mon.close()
        try:
            proc.wait(timeout=5)
        except Exception:
            proc.kill()
        if os.path.exists(HDD):
            os.remove(HDD)
    print("DONE v0.20.0 verification!")


if __name__ == "__main__":
    main()
