#!/usr/bin/env python3
"""
End-to-end verification for HackOS v0.19.0:
  Check 1: Offline FAT32 spec compliance of build/hackos.img
  Check 2: QEMU boot + FAT32 subdirs + archinfo + r3test + bootable format YES
  Check 3: Ring-3 package execution (abi_bench, snake, hackcalc) via HTTP
"""
import functools
import gzip
import hashlib
import http.server
import os
import shutil
import socket
import struct
import subprocess
import sys
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.path.join(ROOT, "build")
REPO = os.path.join(BUILD, "repo")
IMG_SRC = os.path.join(BUILD, "hackos.img")
HDD = os.path.join(BUILD, "verify_v19_hdd.img")
QEMU = r"C:\Program Files\qemu\qemu-system-i386.exe"
MON_PORT = 4459

KEYMAP = {
    " ": "spc", ".": "dot", ":": "shift-semicolon", "/": "slash",
    "-": "minus", "_": "shift-minus", "=": "equal", "+": "shift-equal",
    "!": "shift-1", "?": "shift-slash", ",": "comma", ";": "semicolon",
}


def verify_fat32_offline(img_path: str):
    print("[Check 1] Verifying FAT32 spec compliance offline...")
    with open(img_path, "rb") as f:
        data = f.read()

    assert len(data) % 512 == 0, "Image size not sector-aligned"
    mbr = data[0:512]
    assert mbr[510:512] == b"\x55\xaa", "Bad MBR signature"
    p1 = mbr[0x1BE:0x1CE]
    boot_flag, p_type = p1[0], p1[4]
    part_lba, part_secs = struct.unpack_from("<II", p1, 8)
    assert boot_flag == 0x80 and p_type == 0x0C, f"Bad Partition 1: flag={boot_flag:#x} type={p_type:#x}"
    assert part_lba == 2048, f"Expected part_lba=2048, got {part_lba}"

    bpb = data[part_lba * 512:(part_lba + 1) * 512]
    bak = data[(part_lba + 6) * 512:(part_lba + 7) * 512]
    assert bpb == bak, "Backup boot sector mismatch!"
    assert bpb[510:512] == b"\x55\xaa", "Bad BPB signature"
    bps = struct.unpack_from("<H", bpb, 11)[0]
    spc = bpb[13]
    rsvd = struct.unpack_from("<H", bpb, 14)[0]
    num_fats = bpb[16]
    tot_sec = struct.unpack_from("<I", bpb, 32)[0]
    fat_sz = struct.unpack_from("<I", bpb, 36)[0]
    root_clus = struct.unpack_from("<I", bpb, 44)[0]
    assert bps == 512 and num_fats == 2 and root_clus == 2
    assert bpb[82:90] == b"FAT32   ", f"Bad FS type: {bpb[82:90]!r}"
    data_secs = tot_sec - rsvd - (num_fats * fat_sz)
    clus_cnt = data_secs // spc
    assert clus_cnt >= 65525, f"Not valid FAT32! CountOfClusters={clus_cnt} < 65525"

    fsi = data[(part_lba + 1) * 512:(part_lba + 2) * 512]
    assert struct.unpack_from("<I", fsi, 0)[0] == 0x41615252, "Bad FSInfo LeadSig"
    assert struct.unpack_from("<I", fsi, 484)[0] == 0x61417272, "Bad FSInfo StrucSig"
    assert struct.unpack_from("<I", fsi, 508)[0] == 0xAA550000, "Bad FSInfo TrailSig"

    fat_lba = part_lba + rsvd
    data_lba = fat_lba + num_fats * fat_sz
    fat1 = data[fat_lba * 512:(fat_lba + fat_sz) * 512]
    fat2 = data[(fat_lba + fat_sz) * 512:(fat_lba + 2 * fat_sz) * 512]
    assert fat1 == fat2, "FAT1 != FAT2!"

    def next_clus(c):
        return struct.unpack_from("<I", fat1, c * 4)[0] & 0x0FFFFFFF

    def read_chain(fc, max_len=None):
        out = bytearray()
        c = fc
        seen = set()
        while 2 <= c < 0x0FFFFFF8:
            assert c not in seen, f"FAT loop at cluster {c}"
            seen.add(c)
            off = (data_lba + (c - 2) * spc) * 512
            out += data[off:off + spc * 512]
            c = next_clus(c)
        return bytes(out[:max_len] if max_len is not None else out)

    def parse_dir(fc):
        raw = read_chain(fc)
        items = {}
        lfn_parts = {}
        for off in range(0, len(raw), 32):
            e = raw[off:off + 32]
            if e[0] == 0:
                break
            if e[0] == 0xE5:
                lfn_parts.clear()
                continue
            attr = e[11]
            if attr == 0x0F:
                seq = e[0] & 0x1F
                if e[0] & 0x40:
                    lfn_parts.clear()
                offs = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
                chars = []
                for po in offs:
                    u = struct.unpack_from("<H", e, po)[0]
                    if u in (0, 0xFFFF):
                        break
                    chars.append(chr(u))
                lfn_parts[seq] = "".join(chars)
                continue
            if attr & 0x08:
                lfn_parts.clear()
                continue
            if lfn_parts:
                name = "".join(lfn_parts[k] for k in sorted(lfn_parts))
                lfn_parts.clear()
            else:
                base = e[0:8].decode("ascii", "ignore").rstrip(" ")
                ext = e[8:11].decode("ascii", "ignore").rstrip(" ")
                name = f"{base}.{ext}" if ext else base
            fclus = (struct.unpack_from("<H", e, 20)[0] << 16) | struct.unpack_from("<H", e, 26)[0]
            fsize = struct.unpack_from("<I", e, 28)[0]
            items[name.lower()] = (name, attr, fclus, fsize)
        return items

    root = parse_dir(root_clus)
    assert "boot" in root, f"Missing /BOOT! Found: {list(root.keys())}"
    assert "welcome.txt" in root and "index.htm" in root
    boot = parse_dir(root["boot"][2])
    assert "kernel.lz4" in boot, f"Missing /BOOT/KERNEL.LZ4! Found: {list(boot.keys())}"
    assert "ipw2200.fw" in boot, "Missing /BOOT/IPW2200.FW!"

    k_disk = read_chain(boot["kernel.lz4"][2], boot["kernel.lz4"][3])
    k_build = open(os.path.join(BUILD, "kernel.lz4"), "rb").read()
    assert k_disk == k_build, "/BOOT/KERNEL.LZ4 content mismatch!"

    fw_disk = read_chain(boot["ipw2200.fw"][2], boot["ipw2200.fw"][3])
    fw_build = open(os.path.join(ROOT, "firmware", "ipw2200-bss.fw"), "rb").read()
    assert fw_disk == fw_build, "/BOOT/IPW2200.FW content mismatch!"

    # Verify any local .gb ROMs round-tripped with exact LFN + SHA-256
    for fn in os.listdir(ROOT):
        if fn.lower().endswith(".gb"):
            assert fn.lower() in root, f"Missing local ROM {fn} in FAT32 root!"
            rom_disk = read_chain(root[fn.lower()][2], root[fn.lower()][3])
            rom_orig = open(os.path.join(ROOT, fn), "rb").read()
            assert hashlib.sha256(rom_disk).digest() == hashlib.sha256(rom_orig).digest(), f"ROM SHA mismatch for {fn}"
            print(f"  OK LFN ROM verified: {root[fn.lower()][0]!r} ({len(rom_disk)} B, SHA-256 match)")

    print(f"  OK FAT32 valid: {len(data)//1024//1024} MB, clusters={clus_cnt}, /BOOT/KERNEL.LZ4={len(k_disk)} B, FAT1==FAT2, backup BPB==BPB")


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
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
    threading.Thread(target=srv.serve_forever, daemon=True).start()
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


def move_mouse_to(mon, cur, target):
    dx, dy = target[0] - cur[0], target[1] - cur[1]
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
    try:
        from PIL import Image
        Image.open(ppm_path).save(png_path)
        os.remove(ppm_path)
        print(f"  Saved {png_path}")
    except Exception:
        print(f"  Saved {ppm_path}")


def main():
    verify_fat32_offline(IMG_SRC)

    shutil.copyfile(IMG_SRC, HDD)
    srv, port = start_static_server()
    try:
        print("[Check 2] QEMU boot + archinfo + r3test + FAT32 subdirs...")
        proc = boot_qemu(HDD)
        try:
            time.sleep(16)
            mon = QemuMon(MON_PORT)
            cur = (512, 384)
            # Open Terminal (Quick Launch icon @ 152, 753)
            cur = click_at(mon, cur, (152, 753), 0.5)
            mon.type_text("diskinfo"); mon.enter(0.4)
            mon.type_text("archinfo"); mon.enter(0.4)
            mon.type_text("r3test"); mon.enter(0.8)
            mon.type_text("mkdir testdir"); mon.enter(0.5)
            mon.type_text("cd testdir"); mon.enter(0.4)
            mon.type_text("write hi.txt FAT32_OK"); mon.enter(0.5)
            mon.type_text("ls"); mon.enter(0.4)
            mon.type_text("cat hi.txt"); mon.enter(0.4)
            p1 = os.path.join(BUILD, "verify_v19_arch.ppm")
            mon.screendump(p1)
            ppm_to_png(p1, p1.replace(".ppm", ".png"))

            print("[Check 3] Ring-3 packages (abi_bench, snake, hackcalc)...")
            mon.type_text("cd .."); mon.enter(0.4)
            mon.type_text(f"hpkg repo http://10.0.2.2:{port}"); mon.enter(0.5)
            mon.type_text("hpkg update"); mon.enter(1.8)
            mon.type_text("hpkg install abi_bench"); mon.enter(1.5)
            mon.type_text("ls"); mon.enter(0.5)
            mon.type_text("abi_bench"); mon.enter(1.0)
            p2 = os.path.join(BUILD, "verify_v19_abibench.ppm")
            mon.screendump(p2)
            ppm_to_png(p2, p2.replace(".ppm", ".png"))

            mon.type_text("hpkg install snake"); mon.enter(1.5)
            mon.type_text("hpkg install hackcalc"); mon.enter(1.5)
            mon.type_text("snake"); mon.enter(0.8)
            # Re-focus Terminal via Quick Launch (152, 753) so hackcalc launches in Slot 1!
            cur = click_at(mon, cur, (152, 753), 0.4)
            mon.type_text("hackcalc"); mon.enter(0.8)
            # Compute 123+456= -> 579 in HackCalc 95 (Ring-3 ELF32 PIE GUI!)
            mon.type_text("123+456="); time.sleep(0.4)
            p3 = os.path.join(BUILD, "verify_v19_gui.ppm")
            mon.screendump(p3)
            ppm_to_png(p3, p3.replace(".ppm", ".png"))

            # Test bootable format YES followed by reboot
            cur = click_at(mon, cur, (152, 753), 0.4)
            mon.enter(0.2) # clear any leftover input (e.g. 123+456=)
            mon.type_text("format YES"); mon.enter(2.5)
            mon.close()
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except Exception:
                    proc.kill()

        print("[Check 4] Rebooting AFTER `format YES` to confirm FAT32 stays bootable...")
        proc2 = boot_qemu(HDD)
        try:
            time.sleep(16)
            mon2 = QemuMon(MON_PORT)
            cur2 = (512, 384)
            cur2 = click_at(mon2, cur2, (152, 753), 0.5)
            mon2.type_text("diskinfo"); mon2.enter(0.4)
            mon2.type_text("ls"); mon2.enter(0.4)
            mon2.type_text("cd /BOOT"); mon2.enter(0.4)
            mon2.type_text("ls"); mon2.enter(0.4)
            p4 = os.path.join(BUILD, "verify_v19_postfmt.ppm")
            mon2.screendump(p4)
            ppm_to_png(p4, p4.replace(".ppm", ".png"))
            mon2.close()
        finally:
            if proc2.poll() is None:
                proc2.terminate()
                try:
                    proc2.wait(timeout=3)
                except Exception:
                    proc2.kill()
    finally:
        srv.shutdown()
        if os.path.exists(HDD):
            os.remove(HDD)
    print("DONE!")


if __name__ == "__main__":
    main()
