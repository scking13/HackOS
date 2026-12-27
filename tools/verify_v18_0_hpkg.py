#!/usr/bin/env python3
"""
End-to-end QEMU verification for HackOS v0.18.0 Direct Package Manager (hpkg),
HackABI v1, HXA1 CLI (abi_bench), and dual ELF32 ET_DYN PIE GUI apps
(Neon Snake 95 + HackCalc 95).

Serves build/repo/ via plain Python stdlib http.server (zero middleware).
"""
import functools
import gzip
import http.server
import os
import shutil
import socket
import subprocess
import sys
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.path.join(ROOT, "build")
REPO = os.path.join(BUILD, "repo")
IMG_SRC = os.path.join(BUILD, "hackos.img")
HDD = os.path.join(BUILD, "verify_v18_hdd.img")
QEMU = r"C:\Program Files\qemu\qemu-system-i386.exe"
MON_PORT = 4458

KEYMAP = {
    " ": "spc", ".": "dot", ":": "shift-semicolon", "/": "slash",
    "-": "minus", "_": "shift-minus", "=": "equal", "+": "shift-equal",
    "!": "shift-1", "?": "shift-slash", ",": "comma", ";": "semicolon",
}


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        # Serve repo.txt gzip-compressed (matching GitHub Pages / Fastly CDN behavior!)
        if self.path == "/repo.txt":
            raw = open(os.path.join(REPO, "repo.txt"), "rb").read()
            gz = gzip.compress(raw)
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Encoding", "gzip")
            self.send_header("Content-Length", str(len(gz)))
            self.end_headers()
            self.wfile.write(gz)
            print(f'  [HTTP] "GET /repo.txt HTTP/1.1" 200 (gzip {len(raw)}->{len(gz)} B)')
            return
        super().do_GET()

    def log_message(self, fmt, *args):
        print(f"  [HTTP] {fmt % args}")


def start_static_server():
    handler = functools.partial(QuietHandler, directory=REPO)
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    port = srv.server_address[1]
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    return srv, port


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

    def key(self, k, wait=0.06):
        self.cmd(f"sendkey {k}", wait)

    def type_text(self, text, wait=0.035):
        for ch in text:
            if ch in KEYMAP:
                self.key(KEYMAP[ch], wait)
            elif ch.isupper():
                self.key(f"shift-{ch.lower()}", wait)
            else:
                self.key(ch, wait)

    def enter(self, wait=0.25):
        self.key("ret", wait)

    def screendump(self, path):
        self.cmd("screendump " + path.replace("\\", "/"), 0.6)

    def close(self):
        try:
            self.cmd("quit", 0.2)
            self.s.close()
        except Exception:
            pass


def boot_qemu(hdd_path):
    return subprocess.Popen(
        [
            QEMU,
            "-drive", f"format=raw,file={hdd_path},index=0,media=disk",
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


def open_terminal(mon):
    # Open Run dialog via Win/Meta? Easier: click Terminal desktop icon or taskbar Start -> Terminal
    # Click Start button at (28, 753) on 1024x768, move mouse via absolute-ish relative steps from (512,384)
    # Better: use Ctrl+Shift+Esc? No, let's use mouse relative moves from initial center (512, 384).
    pass


def move_mouse_to(mon, cur, target):
    dx = target[0] - cur[0]
    dy = target[1] - cur[1]
    while dx != 0 or dy != 0:
        sx = max(-120, min(120, dx))
        sy = max(-120, min(120, dy))
        mon.cmd(f"mouse_move {sx} {sy}", 0.03)
        dx -= sx
        dy -= sy
    return target


def click_at(mon, cur, target, wait=0.2):
    cur = move_mouse_to(mon, cur, target)
    mon.cmd("mouse_button 1", 0.08)
    mon.cmd("mouse_button 0", wait)
    return cur


def ppm_to_png(ppm_path, png_path):
    # Use PIL if available, else keep PPM
    try:
        from PIL import Image
        Image.open(ppm_path).save(png_path)
        os.remove(ppm_path)
        print(f"  Saved {png_path}")
    except Exception:
        print(f"  Saved {ppm_path} (no PIL)")


def run_session1(port):
    print("[Run 1/2] Format HackFS, hpkg update, abi_bench, dual ELF32 GUI apps...")
    proc = boot_qemu(HDD)
    try:
        time.sleep(16)
        mon = QemuMon(MON_PORT)
        cur = (512, 384)

        # Open Terminal via Quick Launch (Wait: Start is x=0..62, QL icons at x=92..188, icon 2 = Term @ x=152, y=753)
        cur = click_at(mon, cur, (152, 753), 0.4)

        # T1: format YES, hpkg repo, hpkg update, hpkg search
        mon.type_text("format YES"); mon.enter(1.2)
        mon.type_text(f"hpkg repo http://10.0.2.2:{port}"); mon.enter(0.5)
        mon.type_text("hpkg update"); mon.enter(1.8)
        mon.type_text("hpkg search"); mon.enter(0.5)

        # T2: install & run abi_bench (HXA1 CLI)
        mon.type_text("hpkg install abi_bench"); mon.enter(1.5)
        mon.type_text("abi_bench test123"); mon.enter(1.0)
        mon.screendump(os.path.join(BUILD, "v18_t1_t2_bench.ppm"))

        # T3: install snake + hackcalc (both ELF32 ET_DYN PIE!)
        mon.type_text("hpkg install snake"); mon.enter(1.5)
        mon.type_text("hpkg install hackcalc"); mon.enter(1.5)
        mon.type_text("snake"); mon.enter(0.8)
        time.sleep(1.0)  # let on_poll advance snake
        mon.key("down", 0.2)
        time.sleep(0.8)

        # Open Terminal again (QL icon) to launch hackcalc concurrently while snake stays open!
        cur = click_at(mon, cur, (152, 753), 0.4)
        mon.type_text("hackcalc"); mon.enter(0.8)
        # Focus is now on HackCalc: compute 123+456=
        mon.type_text("123+456=", 0.08)
        time.sleep(0.4)
        mon.screendump(os.path.join(BUILD, "v18_t3_dual_elf32.ppm"))

        mon.close()
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except Exception:
            proc.kill()


def run_session2(port):
    print("[Run 2/2] Reboot persistence, Start->Packages, remove + direct URL install...")
    proc = boot_qemu(HDD)
    try:
        time.sleep(16)
        mon = QemuMon(MON_PORT)
        cur = (512, 384)

        # Open Terminal via Quick Launch
        cur = click_at(mon, cur, (152, 753), 0.4)
        mon.type_text("hpkg list"); mon.enter(0.5)

        # T5: remove hackcalc & abi_bench, direct URL install abi_bench.hpk, run it!
        mon.type_text("hpkg remove hackcalc"); mon.enter(0.5)
        mon.type_text("hpkg remove abi_bench"); mon.enter(0.5)
        mon.type_text(f"hpkg install http://10.0.2.2:{port}/abi_bench.hpk"); mon.enter(1.5)
        mon.type_text("abi_bench"); mon.enter(0.8)

        # Open Start -> hover Packages (2nd item in Start menu!)
        cur = click_at(mon, cur, (32, 753), 0.3)
        # Start menu bottom aligns above taskbar (y=738). Measure approximate y for 2nd item (Packages)
        # 15 items + 2 seps -> height ~ 15*22 + 2*8 + 6 = 352 -> top ~ 386. Item 0 (Programs) ~ 400, Item 1 (Packages) ~ 422.
        cur = move_mouse_to(mon, cur, (90, 444))
        time.sleep(0.4)
        mon.screendump(os.path.join(BUILD, "v18_t4_t5_persist_menu.ppm"))

        mon.close()
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except Exception:
            proc.kill()


def main():
    if not os.path.exists(IMG_SRC):
        sys.exit("Missing build/hackos.img")
    shutil.copy2(IMG_SRC, HDD)
    srv, port = start_static_server()
    print(f"Static repo server listening on http://127.0.0.1:{port}/ (QEMU: http://10.0.2.2:{port}/)")
    try:
        run_session1(port)
        time.sleep(0.6)
        run_session2(port)
    finally:
        srv.shutdown()

    for name in ("v18_t1_t2_bench", "v18_t3_dual_elf32", "v18_t4_t5_persist_menu"):
        ppm = os.path.join(BUILD, f"{name}.ppm")
        png = os.path.join(BUILD, f"{name}.png")
        if os.path.exists(ppm):
            ppm_to_png(ppm, png)
    print("Verification complete!")


if __name__ == "__main__":
    main()
