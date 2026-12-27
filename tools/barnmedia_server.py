#!/usr/bin/env python3
"""
HackOS 95 - Barnmedia LAN Live A/V Transcoding Server (v0.17.0)
Pure Python 3 stdlib; uses ffmpeg + ffprobe on skserver (Ubuntu).

Default shares (matching /etc/samba/smb.conf on skserver):
  Barnmedia -> /mnt/usb20tb/Barnmedia
  Media     -> /srv/localnet/media
  Shared    -> /srv/localnet/shared

Endpoints (HTTP/1.0, Connection: close):
  GET /ping
  GET /shares
  GET /browse?share=<share>&path=<rel>
  GET /stream?share=<share>&path=<rel>&w=<320|480>&fps=<15>&t=<sec>&mode=<auto|av|audio>
"""

import argparse
import http.server
import io
import json
import os
import re
import shlex
import shutil
import socketserver
import struct
import subprocess
import sys
import threading
import urllib.parse
import urllib.request
from pathlib import Path

try:
    from playwright.sync_api import sync_playwright
    HAS_PLAYWRIGHT = True
except Exception:
    HAS_PLAYWRIGHT = False

try:
    from PIL import Image
    HAS_PIL = True
except Exception:
    HAS_PIL = False

_WEB_LOCK = threading.Lock()
_WEB_PW = None
_WEB_BROWSER = None
_WEB_PAGE = None
_WEB_CUR_URL = ""
_WEB_CUR_W = 640
_WEB_CUR_H = 360


def _encode_baseline_jpg(raw_bytes, quality=72):
    if HAS_PIL:
        im = Image.open(io.BytesIO(raw_bytes)).convert("RGB")
        buf = io.BytesIO()
        im.save(buf, format="JPEG", quality=quality, progressive=False, optimize=False, subsampling=2)
        return buf.getvalue()
    # Fallback via ffmpeg if Pillow isn't installed
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg:
        p = subprocess.run(
            [ffmpeg, "-hide_banner", "-loglevel", "error", "-i", "pipe:0",
             "-vf", "format=yuvj420p", "-q:v", "6", "-f", "mjpeg", "pipe:1"],
            input=raw_bytes, capture_output=True, timeout=15,
        )
        if p.returncode == 0 and p.stdout.startswith(b"\xff\xd8"):
            return p.stdout
    return raw_bytes


def _ensure_pw_page(w, h):
    global _WEB_PW, _WEB_BROWSER, _WEB_PAGE, _WEB_CUR_W, _WEB_CUR_H
    w = max(320, min(1024, int(w)))
    h = max(200, min(700, int(h)))
    if _WEB_PAGE is None:
        _WEB_PW = sync_playwright().start()
        _WEB_BROWSER = _WEB_PW.chromium.launch(headless=True)
        _WEB_PAGE = _WEB_BROWSER.new_page(viewport={"width": w, "height": h}, device_scale_factor=1)
        _WEB_CUR_W, _WEB_CUR_H = w, h
    elif w != _WEB_CUR_W or h != _WEB_CUR_H:
        _WEB_PAGE.set_viewport_size({"width": w, "height": h})
        _WEB_CUR_W, _WEB_CUR_H = w, h
    return _WEB_PAGE


def _capture_hkwb(page, code=200):
    global _WEB_CUR_URL
    title = (page.title() or "")[:62].encode("ascii", "replace")
    url = (page.url or _WEB_CUR_URL)[:510].encode("ascii", "replace")
    _WEB_CUR_URL = page.url or _WEB_CUR_URL
    png = page.screenshot(type="png")
    jpg = _encode_baseline_jpg(png, quality=72)
    try:
        info = page.evaluate("() => [Math.round(window.scrollY||0), Math.round(document.documentElement.scrollHeight||0)]")
        sy, doch = int(info[0]), int(info[1])
    except Exception:
        sy, doch = 0, _WEB_CUR_H
    hdr = struct.pack("<4sHHHHHIII", b"HKWB", int(code), _WEB_CUR_W, _WEB_CUR_H,
                      len(title), len(url), len(jpg), max(0, sy), max(_WEB_CUR_H, doch))
    return hdr + title + url + jpg


def _reader_fetch_html(target_url):
    req = urllib.request.Request(
        target_url,
        headers={
            "User-Agent": "Mozilla/5.0 (X11; Linux i686) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
            "Accept": "text/html,application/xhtml+xml,text/plain,*/*;q=0.5",
        },
    )
    with urllib.request.urlopen(req, timeout=15) as resp:
        data = resp.read(1040000)
    html = data.decode("utf-8", errors="replace")
    # Strip heavy non-renderable modern blocks
    html = re.sub(r"<script\b[^>]*>.*?</script>", "", html, flags=re.I | re.S)
    html = re.sub(r"<svg\b[^>]*>.*?</svg>", "", html, flags=re.I | re.S)
    html = re.sub(r"<template\b[^>]*>.*?</template>", "", html, flags=re.I | re.S)
    return html.encode("utf-8", errors="replace")

DEFAULT_ROOTS = {
    "Barnmedia": "/mnt/usb20tb/Barnmedia",
    "Media": "/srv/localnet/media",
    "Shared": "/srv/localnet/shared",
}

AUDIO_EXTS = {
    ".mp3", ".wav", ".qoa", ".mod", ".adp", ".aif", ".aiff",
    ".flac", ".ogg", ".opus", ".m4a", ".m4b", ".aac", ".wma", ".mp2",
}
VIDEO_EXTS = {
    ".mp4", ".mkv", ".avi", ".mov", ".m4v", ".webm",
    ".mpg", ".mpeg", ".h264", ".264", ".flv", ".ts", ".wmv",
}

HKAV_MAGIC = b"HKAV"
HKAV_VER = 1
HKAV_FLAG_VIDEO = 1
HKAV_FLAG_AUDIO = 2
HKAV_PKT_VIDEO = 1
HKAV_PKT_AUDIO = 2
HKAV_PKT_EOF = 3


def read_exact(fp, n):
    buf = bytearray()
    while len(buf) < n:
        ch = fp.read(n - len(buf))
        if not ch:
            return None
        buf += ch
    return bytes(buf)


def parse_avcc_sps_pps(data):
    """Extract (nal_len_sz, [sps...], [pps...]) from an avcC record."""
    if len(data) < 7:
        return 4, [], []
    nal_len_sz = (data[4] & 3) + 1
    pos = 5
    num_sps = data[pos] & 0x1F
    pos += 1
    sps_list = []
    for _ in range(num_sps):
        if pos + 2 > len(data):
            break
        ln = struct.unpack_from(">H", data, pos)[0]
        pos += 2
        if pos + ln > len(data):
            break
        sps_list.append(data[pos:pos + ln])
        pos += ln
    pps_list = []
    if pos < len(data):
        num_pps = data[pos]
        pos += 1
        for _ in range(num_pps):
            if pos + 2 > len(data):
                break
            ln = struct.unpack_from(">H", data, pos)[0]
            pos += 2
            if pos + ln > len(data):
                break
            pps_list.append(data[pos:pos + ln])
            pos += ln
    return nal_len_sz, sps_list, pps_list


def make_hkav_pkt(pkt_type, pkt_flags, pts_ms, payload):
    return struct.pack("<BBHII", pkt_type, pkt_flags, 0, pts_ms & 0xFFFFFFFF, len(payload)) + payload


def stream_flv_to_hkav(fp, send_fn):
    """
    Parse an FLV stream from fp and emit HKAV v1 packets via send_fn(bytes).
    Returns number of (video_pkts, audio_pkts) emitted.
    """
    hdr = read_exact(fp, 9)
    if not hdr or hdr[:3] != b"FLV":
        send_fn(make_hkav_pkt(HKAV_PKT_EOF, 0, 0, b""))
        return 0, 0
    data_off = struct.unpack_from(">I", hdr, 5)[0]
    if data_off > 9:
        read_exact(fp, data_off - 9)
    # PreviousTagSize0
    if read_exact(fp, 4) is None:
        send_fn(make_hkav_pkt(HKAV_PKT_EOF, 0, 0, b""))
        return 0, 0

    nal_len_sz = 4
    v_cnt = 0
    a_cnt = 0

    while True:
        th = read_exact(fp, 11)
        if not th:
            break
        tag_type = th[0]
        data_size = (th[1] << 16) | (th[2] << 8) | th[3]
        ts = ((th[7] << 24) | (th[4] << 16) | (th[5] << 8) | th[6]) & 0xFFFFFFFF
        payload = read_exact(fp, data_size) if data_size else b""
        if payload is None:
            break
        prev_sz = read_exact(fp, 4)
        if prev_sz is None:
            pass

        if tag_type == 9 and len(payload) >= 5:
            # Video tag: codecID = low nibble of byte 0
            codec_id = payload[0] & 0x0F
            if codec_id != 7:
                continue  # AVC (H.264) only
            avc_pkt_type = payload[1]
            # composition time offset in payload[2:5] (always 0 for Baseline / -bf 0)
            body = payload[5:]
            if avc_pkt_type == 0:
                nal_len_sz, sps_list, pps_list = parse_avcc_sps_pps(body)
                for nal in sps_list:
                    send_fn(make_hkav_pkt(HKAV_PKT_VIDEO, 1, 0, nal))
                    v_cnt += 1
                for nal in pps_list:
                    send_fn(make_hkav_pkt(HKAV_PKT_VIDEO, 1, 0, nal))
                    v_cnt += 1
            elif avc_pkt_type == 1:
                pos = 0
                blen = len(body)
                while pos + nal_len_sz <= blen:
                    nlen = int.from_bytes(body[pos:pos + nal_len_sz], "big")
                    pos += nal_len_sz
                    if nlen == 0 or pos + nlen > blen:
                        break
                    nal = body[pos:pos + nlen]
                    pos += nlen
                    ntype = nal[0] & 0x1F
                    if ntype in (1, 5, 7, 8):
                        pfl = 1 if ntype == 5 else 0
                        send_fn(make_hkav_pkt(HKAV_PKT_VIDEO, pfl, ts, nal))
                        v_cnt += 1

        elif tag_type == 8 and len(payload) >= 2:
            # Audio tag: soundFormat = high nibble of byte 0 (2 = MP3)
            sound_fmt = (payload[0] >> 4) & 0x0F
            if sound_fmt == 2:
                mp3_data = payload[1:]
                if mp3_data:
                    send_fn(make_hkav_pkt(HKAV_PKT_AUDIO, 0, ts, mp3_data))
                    a_cnt += 1

    send_fn(make_hkav_pkt(HKAV_PKT_EOF, 0, 0, b""))
    return v_cnt, a_cnt


def safe_resolve(roots, share, rel_path):
    """Safely resolve a (share, rel_path) pair inside its configured root."""
    if share not in roots:
        return None
    base = Path(roots[share]).resolve()
    rel = (rel_path or "").replace("\\", "/").lstrip("/")
    if "\x00" in rel:
        return None
    parts = [p for p in rel.split("/") if p and p != "."]
    if any(p == ".." for p in parts):
        return None
    target = (base / Path(*parts)).resolve() if parts else base
    try:
        target.relative_to(base)
    except ValueError:
        return None
    return target


def probe_media(path: Path, mode: str):
    """Probe duration/streams/dimensions with ffprobe, with clean extension fallback."""
    ext = path.suffix.lower()
    has_video = ext in VIDEO_EXTS
    has_audio = ext in AUDIO_EXTS or ext in VIDEO_EXTS
    src_w, src_h, duration_sec = 320, 240, 0

    ffprobe = shutil.which("ffprobe")
    if ffprobe:
        try:
            proc = subprocess.run(
                [
                    ffprobe, "-v", "error", "-print_format", "json",
                    "-show_format", "-show_streams", str(path),
                ],
                capture_output=True, text=True, timeout=10,
            )
            if proc.returncode == 0 and proc.stdout:
                info = json.loads(proc.stdout)
                fmt = info.get("format") or {}
                if fmt.get("duration"):
                    duration_sec = max(0, int(float(fmt["duration"])))
                streams = info.get("streams") or []
                has_video = False
                has_audio = False
                for st in streams:
                    ctype = st.get("codec_type")
                    if ctype == "video" and not has_video:
                        disp = st.get("disposition") or {}
                        if disp.get("attached_pic"):
                            continue
                        has_video = True
                        src_w = int(st.get("width") or 320)
                        src_h = int(st.get("height") or 240)
                    elif ctype == "audio":
                        has_audio = True
        except Exception:
            pass

    if mode == "audio":
        has_video = False
    elif mode == "av" and not has_video:
        has_video = True

    return {
        "has_video": has_video,
        "has_audio": has_audio,
        "src_w": src_w,
        "src_h": src_h,
        "duration_sec": duration_sec,
    }


def compute_out_dims(src_w, src_h, target_w):
    """Aspect-preserving even dimensions capped at target_w x 360 (max 480x360)."""
    max_w = 480 if target_w >= 400 else 320
    max_h = 360 if target_w >= 400 else 240
    if src_w <= 0 or src_h <= 0:
        return max_w, max_h
    scale = min(max_w / src_w, max_h / src_h)
    ow = int(round(src_w * scale))
    oh = int(round(src_h * scale))
    # Round to even dimensions >= 16 (prefer multiples of 16 on width if close)
    ow = max(16, min(max_w, (ow + 1) & ~1))
    oh = max(16, min(max_h, (oh + 1) & ~1))
    return ow, oh


class BarnmediaHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, fmt, *args):
        sys.stderr.write(f"[barnmedia] {self.address_string()} - {fmt % args}\n")

    def _send_text(self, code, text):
        data = text.encode("utf-8", errors="replace")
        self.send_response(code)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        route = parsed.path
        qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
        roots = self.server.roots

        if route == "/ping":
            self._send_text(200, "BARNMEDIA OK v1\n")
            return

        if route == "/shares":
            lines = "".join(f"{name}\n" for name in sorted(roots.keys()))
            self._send_text(200, lines)
            return

        if route == "/browse":
            share = (qs.get("share") or [""])[0]
            rel = (qs.get("path") or [""])[0]
            target = safe_resolve(roots, share, rel)
            if target is None or not target.exists() or not target.is_dir():
                self._send_text(404, "Directory not found\n")
                return
            dirs = []
            files = []
            try:
                for ent in os.scandir(target):
                    if ent.name.startswith("."):
                        continue
                    try:
                        if ent.is_dir(follow_symlinks=True):
                            dirs.append(ent.name)
                        else:
                            st = ent.stat(follow_symlinks=True)
                            files.append((ent.name, st.st_size))
                    except OSError:
                        continue
            except OSError as exc:
                self._send_text(500, f"Scan error: {exc}\n")
                return
            dirs.sort(key=lambda s: s.lower())
            files.sort(key=lambda item: item[0].lower())
            out = [f"D\t{d}\t0\n" for d in dirs]
            out.extend(f"F\t{n}\t{sz}\n" for n, sz in files)
            self._send_text(200, "".join(out))
            return

        if route == "/stream":
            self._handle_stream(qs)
            return

        if route == "/web/ping":
            eng = "playwright" if HAS_PLAYWRIGHT else "reader"
            self._send_text(200, f"HACKOS_WEB OK engine={eng}\n")
            return

        if route == "/web/reader":
            u = (qs.get("url") or [""])[0]
            if not u.startswith(("http://", "https://")):
                self._send_text(400, "Invalid URL\n")
                return
            try:
                body = _reader_fetch_html(u)
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(body)
            except Exception as exc:
                self._send_text(502, f"Reader error: {exc}\n")
            return

        if route == "/web/nav" and HAS_PLAYWRIGHT:
            u = (qs.get("url") or [""])[0]
            w = int((qs.get("w") or ["640"])[0] or 640)
            h = int((qs.get("h") or ["360"])[0] or 360)
            with _WEB_LOCK:
                try:
                    page = _ensure_pw_page(w, h)
                    resp = page.goto(u, wait_until="domcontentloaded", timeout=20000)
                    page.wait_for_timeout(400)
                    code = resp.status if resp else 200
                    pkt = _capture_hkwb(page, code)
                    self.send_response(200)
                    self.send_header("Content-Type", "application/octet-stream")
                    self.send_header("Content-Length", str(len(pkt)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(pkt)
                except Exception as exc:
                    self._send_text(502, f"Nav error: {exc}\n")
            return

        if route == "/web/click" and HAS_PLAYWRIGHT:
            x = int((qs.get("x") or ["0"])[0] or 0)
            y = int((qs.get("y") or ["0"])[0] or 0)
            w = int((qs.get("w") or ["640"])[0] or 640)
            h = int((qs.get("h") or ["360"])[0] or 360)
            with _WEB_LOCK:
                try:
                    page = _ensure_pw_page(w, h)
                    page.mouse.click(x, y)
                    page.wait_for_timeout(350)
                    pkt = _capture_hkwb(page, 200)
                    self.send_response(200)
                    self.send_header("Content-Type", "application/octet-stream")
                    self.send_header("Content-Length", str(len(pkt)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(pkt)
                except Exception as exc:
                    self._send_text(502, f"Click error: {exc}\n")
            return

        if route == "/web/scroll" and HAS_PLAYWRIGHT:
            dy = int((qs.get("dy") or ["120"])[0] or 120)
            with _WEB_LOCK:
                try:
                    page = _ensure_pw_page(_WEB_CUR_W, _WEB_CUR_H)
                    page.mouse.wheel(0, dy)
                    page.wait_for_timeout(200)
                    pkt = _capture_hkwb(page, 200)
                    self.send_response(200)
                    self.send_header("Content-Type", "application/octet-stream")
                    self.send_header("Content-Length", str(len(pkt)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(pkt)
                except Exception as exc:
                    self._send_text(502, f"Scroll error: {exc}\n")
            return

        if route == "/web/key" and HAS_PLAYWRIGHT:
            key = (qs.get("k") or [""])[0]
            txt = (qs.get("text") or [""])[0]
            with _WEB_LOCK:
                try:
                    page = _ensure_pw_page(_WEB_CUR_W, _WEB_CUR_H)
                    if txt:
                        page.keyboard.type(txt)
                    elif key:
                        page.keyboard.press(key)
                    page.wait_for_timeout(250)
                    pkt = _capture_hkwb(page, 200)
                    self.send_response(200)
                    self.send_header("Content-Type", "application/octet-stream")
                    self.send_header("Content-Length", str(len(pkt)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(pkt)
                except Exception as exc:
                    self._send_text(502, f"Key error: {exc}\n")
            return

        if route in ("/web/back", "/web/fwd", "/web/reload") and HAS_PLAYWRIGHT:
            with _WEB_LOCK:
                try:
                    page = _ensure_pw_page(_WEB_CUR_W, _WEB_CUR_H)
                    if route == "/web/back":
                        page.go_back(wait_until="domcontentloaded", timeout=15000)
                    elif route == "/web/fwd":
                        page.go_forward(wait_until="domcontentloaded", timeout=15000)
                    else:
                        page.reload(wait_until="domcontentloaded", timeout=15000)
                    page.wait_for_timeout(350)
                    pkt = _capture_hkwb(page, 200)
                    self.send_response(200)
                    self.send_header("Content-Type", "application/octet-stream")
                    self.send_header("Content-Length", str(len(pkt)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(pkt)
                except Exception as exc:
                    self._send_text(502, f"Hist error: {exc}\n")
            return

        self._send_text(404, "Not found\n")

    def _handle_stream(self, qs):
        roots = self.server.roots
        share = (qs.get("share") or [""])[0]
        rel = (qs.get("path") or [""])[0]
        mode = (qs.get("mode") or ["auto"])[0].lower()
        try:
            req_w = int((qs.get("w") or ["320"])[0])
        except ValueError:
            req_w = 320
        try:
            fps = int((qs.get("fps") or ["15"])[0])
        except ValueError:
            fps = 15
        try:
            start_sec = max(0, int((qs.get("t") or ["0"])[0]))
        except ValueError:
            start_sec = 0

        req_w = 480 if req_w >= 400 else 320
        fps = max(5, min(30, fps))

        target = safe_resolve(roots, share, rel)
        if target is None or not target.exists() or not target.is_file():
            self._send_text(404, "File not found\n")
            return

        info = probe_media(target, mode)
        has_vid = bool(info["has_video"])
        has_aud = bool(info["has_audio"])
        duration_sec = int(info["duration_sec"])

        if has_vid:
            out_w, out_h = compute_out_dims(info["src_w"], info["src_h"], req_w)
        else:
            out_w, out_h = 0, 0

        flags = (HKAV_FLAG_VIDEO if has_vid else 0) | (HKAV_FLAG_AUDIO if has_aud else 0)
        hkav_hdr = struct.pack(
            "<4sHHIIIIII",
            HKAV_MAGIC, HKAV_VER, flags,
            out_w, out_h, fps,
            44100, 2, duration_sec,
        )

        # Build ffmpeg or test --flv-cmd pipeline
        if self.server.flv_cmd:
            cmd_str = self.server.flv_cmd.format(
                path=str(target), t=start_sec, w=req_w, fps=fps, mode=("audio" if not has_vid else "av"),
            )
            cmd = [tok.strip('"') for tok in shlex.split(cmd_str, posix=(os.name != "nt"))]
        else:
            ffmpeg = shutil.which("ffmpeg")
            if not ffmpeg:
                self._send_text(500, "ffmpeg not installed\n")
                return
            cmd = [ffmpeg, "-hide_banner", "-loglevel", "error"]
            if start_sec > 0:
                cmd += ["-ss", str(start_sec)]
            cmd += ["-i", str(target)]
            if has_vid:
                bv = "550k" if req_w >= 400 else "350k"
                mr = "800k" if req_w >= 400 else "500k"
                cmd += [
                    "-map", "0:v:0", "-map", "0:a:0?",
                    "-vf", f"scale={out_w}:{out_h}",
                    "-r", str(fps),
                    "-c:v", "libx264",
                    "-preset", "ultrafast",
                    "-tune", "zerolatency",
                    "-profile:v", "baseline",
                    "-level", "3.0",
                    "-bf", "0",
                    "-coder", "0",
                    "-g", str(fps * 2),
                    "-x264-params", "cabac=0:bframes=0:ref=1:weightp=0:sliced-threads=0",
                    "-pix_fmt", "yuv420p",
                    "-b:v", bv,
                    "-maxrate", mr,
                    "-bufsize", "600k",
                ]
            else:
                cmd += ["-vn"]
            cmd += [
                "-c:a", "libmp3lame",
                "-ar", "44100",
                "-ac", "2",
                "-b:a", "128k",
                "-f", "flv",
                "pipe:1",
            ]

        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Connection", "close")
        self.end_headers()

        proc = None
        try:
            self.wfile.write(hkav_hdr)
            self.wfile.flush()
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                bufsize=0,
            )

            def _send(chunk):
                self.wfile.write(chunk)
                self.wfile.flush()

            stream_flv_to_hkav(proc.stdout, _send)
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            if proc is not None:
                try:
                    proc.kill()
                except Exception:
                    pass
                try:
                    proc.wait(timeout=2)
                except Exception:
                    pass


class BarnmediaServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, addr, roots, flv_cmd=None):
        super().__init__(addr, BarnmediaHandler)
        self.roots = roots
        self.flv_cmd = flv_cmd


def main():
    ap = argparse.ArgumentParser(description="HackOS 95 Barnmedia LAN Live A/V Server")
    ap.add_argument("--bind", default="0.0.0.0", help="Bind address (default: 0.0.0.0)")
    ap.add_argument("--port", type=int, default=8095, help="Listen port (default: 8095)")
    ap.add_argument("--root", action="append", default=[], metavar="NAME=PATH",
                    help="Share root override/addition (repeatable)")
    ap.add_argument("--flv-cmd", default=None,
                    help="Optional test override command outputting FLV to stdout")
    args = ap.parse_args()

    roots = dict(DEFAULT_ROOTS)
    if args.root:
        roots = {}
        for item in args.root:
            if "=" not in item:
                ap.error(f"Invalid --root '{item}' (expected NAME=PATH)")
            name, path = item.split("=", 1)
            roots[name.strip()] = path.strip()

    srv = BarnmediaServer((args.bind, args.port), roots, flv_cmd=args.flv_cmd)
    print(f"Barnmedia server listening on {args.bind}:{args.port}")
    for name, path in sorted(roots.items()):
        print(f"  {name} -> {path}")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()


if __name__ == "__main__":
    main()
