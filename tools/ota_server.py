#!/usr/bin/env python3
"""
HackOS Over-The-Air (OTA) LAN Update Server & Manifest Generator.

Serves `build/kernel.lz4`, optional `build/stage2.bin`, and a dynamically
generated `ota.txt` manifest (fresh SHA-256 & sizes on every request so
rebuilding with `build.ps1` takes effect immediately without restarting).

Examples:
    python tools/ota_server.py
    python tools/ota_server.py --port 8088 --notes "New disk manager"
    python tools/ota_server.py --export build/ota_pages
"""
import argparse
import hashlib
import http.server
import os
import re
import shutil
import socket
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD_DIR = os.path.join(ROOT, "build")
BOOTINFO_INC = os.path.join(ROOT, "src", "kernel", "bootinfo.inc")


def read_hackos_version():
    try:
        text = open(BOOTINFO_INC, "r", encoding="utf-8").read()
        m = re.search(r'%define\s+HACKOS_VERSION\s+"([^"]+)"', text)
        if m:
            return m.group(1)
    except OSError:
        pass
    return "v0.0.0"


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def build_manifest(build_dir, version, notes="", include_stage2=True):
    kern_lz4 = os.path.join(build_dir, "kernel.lz4")
    kern_bin = os.path.join(build_dir, "kernel.bin")
    s2_bin = os.path.join(build_dir, "stage2.bin")
    eff_version = version or read_hackos_version()

    if not os.path.isfile(kern_lz4):
        raise FileNotFoundError(f"Missing {kern_lz4} (run build.ps1 first)")

    k_sz = os.path.getsize(kern_lz4)
    k_sha = sha256_file(kern_lz4)
    lines = [
        "# HackOS OTA Update Manifest",
        f"version={eff_version}",
        "kernel_file=kernel.lz4",
        f"kernel_size={k_sz}",
    ]
    if os.path.isfile(kern_bin):
        lines.append(f"kernel_raw_size={os.path.getsize(kern_bin)}")
    lines.append(f"kernel_sha256={k_sha}")

    if include_stage2 and os.path.isfile(s2_bin):
        s2_sz = os.path.getsize(s2_bin)
        s2_sha = sha256_file(s2_bin)
        lines.extend([
            "stage2_file=stage2.bin",
            f"stage2_size={s2_sz}",
            f"stage2_sha256={s2_sha}",
        ])

    if notes:
        clean_notes = notes.replace("\r", " ").replace("\n", " ").strip()
        lines.append(f"notes={clean_notes}")

    return ("\n".join(lines) + "\n").encode("ascii", errors="replace")


def detect_lan_ips():
    ips = []
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if ip.startswith("127.") or ip.startswith("169.254."):
                continue
            if ip not in ips:
                ips.append(ip)
    except OSError:
        pass
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        if not ip.startswith("127.") and not ip.startswith("169.254.") and ip not in ips:
            ips.append(ip)
    except OSError:
        pass

    def _rank(ip):
        # Prefer typical home/office LAN ranges over VPN tunnels (e.g. NordLynx 10.5.x.x)
        if ip.startswith("192.168."):
            return 0
        parts = ip.split(".")
        if len(parts) == 4 and parts[0] == "172" and parts[1].isdigit() and 16 <= int(parts[1]) <= 31:
            return 1
        if ip.startswith("10.") and not ip.startswith("10.5."):
            return 2
        return 3

    ips.sort(key=_rank)
    return ips or ["127.0.0.1"]


def detect_lan_ip():
    return detect_lan_ips()[0]


def export_static(export_dir, build_dir, version, notes, include_stage2):
    os.makedirs(export_dir, exist_ok=True)
    manifest = build_manifest(build_dir, version, notes, include_stage2)
    with open(os.path.join(export_dir, "ota.txt"), "wb") as f:
        f.write(manifest)
    shutil.copy2(os.path.join(build_dir, "kernel.lz4"), os.path.join(export_dir, "kernel.lz4"))
    s2_src = os.path.join(build_dir, "stage2.bin")
    if include_stage2 and os.path.isfile(s2_src):
        shutil.copy2(s2_src, os.path.join(export_dir, "stage2.bin"))
    print(f"Exported static OTA bundle to: {export_dir}")
    print(manifest.decode("ascii"))


def make_handler(build_dir, version, notes, include_stage2):
    class OtaHandler(http.server.BaseHTTPRequestHandler):
        def _send_bytes(self, data, content_type):
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            path = self.path.split("?", 1)[0]
            try:
                if path in ("/", "/index.html"):
                    man = build_manifest(build_dir, version, notes, include_stage2).decode("ascii")
                    html = (
                        "<html><head><title>HackOS OTA Server</title></head>"
                        "<body><h1>HackOS OTA Server</h1><pre>" + man + "</pre>"
                        "<p>Run <code>ota update</code> on HackOS.</p></body></html>\n"
                    ).encode("utf-8")
                    self._send_bytes(html, "text/html; charset=utf-8")
                elif path == "/ota.txt":
                    man = build_manifest(build_dir, version, notes, include_stage2)
                    self._send_bytes(man, "text/plain; charset=ascii")
                elif path == "/kernel.lz4":
                    data = open(os.path.join(build_dir, "kernel.lz4"), "rb").read()
                    self._send_bytes(data, "application/octet-stream")
                elif path == "/stage2.bin" and include_stage2:
                    p = os.path.join(build_dir, "stage2.bin")
                    if not os.path.isfile(p):
                        self.send_error(404, "stage2.bin not found")
                        return
                    data = open(p, "rb").read()
                    self._send_bytes(data, "application/octet-stream")
                elif path == "/repo.txt":
                    p = os.path.join(build_dir, "repo", "repo.txt")
                    if not os.path.isfile(p):
                        self.send_error(404, "repo.txt not found")
                        return
                    data = open(p, "rb").read()
                    self._send_bytes(data, "text/plain; charset=ascii")
                elif path.startswith("/") and path.endswith(".hpk") and "/" not in path[1:] and ".." not in path:
                    p = os.path.join(build_dir, "repo", path[1:])
                    if not os.path.isfile(p):
                        self.send_error(404, "Package not found")
                        return
                    data = open(p, "rb").read()
                    self._send_bytes(data, "application/octet-stream")
                else:
                    self.send_error(404, "Not found")
            except OSError as exc:
                self.send_error(500, str(exc))

        def log_message(self, fmt, *args):
            print(f"[OTA] {self.address_string()} - {fmt % args}", flush=True)

    return OtaHandler


def main():
    ap = argparse.ArgumentParser(description="HackOS OTA LAN server & manifest generator")
    ap.add_argument("--port", type=int, default=8088, help="TCP port to listen on (default: 8088)")
    ap.add_argument("--bind", default="0.0.0.0", help="Bind address (default: 0.0.0.0)")
    ap.add_argument("--build-dir", default=BUILD_DIR, help="Directory with kernel.lz4/kernel.bin/stage2.bin")
    ap.add_argument("--version", default="", help="Version string for ota.txt (default: read from bootinfo.inc dynamically)")
    ap.add_argument("--notes", default="", help="Optional release notes line")
    ap.add_argument("--no-stage2", action="store_true", help="Omit stage2.bin from manifest")
    ap.add_argument("--export", default="", help="Write static ota.txt + binaries to directory and exit")
    args = ap.parse_args()

    include_stage2 = not args.no_stage2
    if args.export:
        export_static(args.export, args.build_dir, args.version, args.notes, include_stage2)
        return 0

    lan_ips = detect_lan_ips()
    lan_ip = lan_ips[0]
    eff_version = args.version or read_hackos_version()
    handler = make_handler(args.build_dir, args.version, args.notes, include_stage2)
    srv = http.server.ThreadingHTTPServer((args.bind, args.port), handler)
    print("=" * 64)
    print(f"HackOS OTA Server ready ({eff_version}) on http://{lan_ip}:{args.port}")
    if len(lan_ips) > 1:
        print("Other detected IPs: " + ", ".join(f"http://{ip}:{args.port}" for ip in lan_ips[1:]))
    print(f"Serving from: {args.build_dir}")
    print("On your ThinkPad X41T / QEMU, run:")
    print(f"  ota url http://{lan_ip}:{args.port}")
    print("  ota check")
    print("  ota update")
    print("  reboot")
    print("(In QEMU user-mode networking, use http://10.0.2.2:%d)" % args.port)
    print("=" * 64, flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down OTA server.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
