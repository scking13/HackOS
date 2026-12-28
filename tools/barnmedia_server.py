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
import base64
import hashlib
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
import tempfile
import threading
import time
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
HKAV_PKT_META = 4

# ============================================================================
# Spotify 95 Companion Bridge (OAuth Web API + iTunes/yt-dlp + Local + librespot)
# ============================================================================
_SP_LOCK = threading.Lock()
_SP_CFG_PATH = os.environ.get("HACKOS_SPOTIFY_CFG", "")
_SP_CACHE_DIR = os.path.join(tempfile.gettempdir(), "hackos_spotify_cache")
_SP_FIFO_PATH = os.environ.get("HACKOS_LIBRESPOT_FIFO", "/tmp/hackos_librespot.pcm")
_SP_MAX_TRACKS = 512
_SP_MAX_ART = 128
_SP_TRACKS = {}     # track_id -> dict(title, artist, album, dur, art_id, kind, ref, preview_url)
_SP_ART_URLS = {}   # art_id -> url or local path
_SP_ART_BYTES = {}  # art_id -> 96x96 baseline JPEG bytes
_SP_TOKEN = {"access_token": "", "expires_at": 0.0}
_SP_LIVE = {
    "state": "idle",
    "title": "",
    "artist": "",
    "album": "",
    "dur": 0,
    "art_id": "",
    "seq": 0,
}

_SP_MIXES = [
    ("mix:synthwave",  "Synthwave Mix",  "synthwave"),
    ("mix:lofi",       "Lo-Fi Beats",    "lofi chill beats"),
    ("mix:rock",       "Classic Rock",   "classic rock"),
    ("mix:electronic", "Electronic",     "electronic dance"),
    ("mix:jazz",       "Late Night Jazz", "smooth jazz"),
    ("mix:90s",        "90s Nostalgia",  "90s hits"),
]


def _sp_default_cfg_path():
    if _SP_CFG_PATH:
        return _SP_CFG_PATH
    p1 = "/opt/barnmedia/spotify.json"
    if os.path.exists(p1) or (os.name != "nt" and os.access(os.path.dirname(p1), os.W_OK)):
        return p1
    return os.path.join(os.path.expanduser("~"), ".config", "hackos_spotify.json")


def _sp_load_cfg():
    path = _sp_default_cfg_path()
    try:
        if os.path.exists(path):
            with open(path, "r", encoding="utf-8") as f:
                data = json.load(f)
                if isinstance(data, dict):
                    return data
    except Exception:
        pass
    return {}


def _sp_save_cfg(cfg):
    path = _sp_default_cfg_path()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2)


def _sp_clean(val, max_len=96):
    s = str(val or "").replace("\t", " ").replace("\r", " ").replace("\n", " ").strip()
    return s.encode("ascii", "replace").decode("ascii")[:max_len]


def _sp_reg_art(url_or_path):
    if not url_or_path:
        return ""
    aid = "a" + hashlib.sha1(url_or_path.encode("utf-8", "replace")).hexdigest()[:10]
    with _SP_LOCK:
        if len(_SP_ART_URLS) >= _SP_MAX_ART and aid not in _SP_ART_URLS:
            first = next(iter(_SP_ART_URLS))
            _SP_ART_URLS.pop(first, None)
            _SP_ART_BYTES.pop(first, None)
        _SP_ART_URLS[aid] = url_or_path
    return aid


def _sp_reg_track(meta):
    key = f"{meta.get('kind','')}:{meta.get('ref','')}:{meta.get('title','')}"
    tid = "t" + hashlib.sha1(key.encode("utf-8", "replace")).hexdigest()[:10]
    with _SP_LOCK:
        if len(_SP_TRACKS) >= _SP_MAX_TRACKS and tid not in _SP_TRACKS:
            first = next(iter(_SP_TRACKS))
            _SP_TRACKS.pop(first, None)
        _SP_TRACKS[tid] = meta
    return tid


def _sp_resize_jpg_96(raw_bytes):
    if HAS_PIL:
        try:
            im = Image.open(io.BytesIO(raw_bytes)).convert("RGB")
            im = im.resize((96, 96))
            buf = io.BytesIO()
            im.save(buf, format="JPEG", quality=78, progressive=False, optimize=False, subsampling=2)
            return buf.getvalue()
        except Exception:
            pass
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg:
        p = subprocess.run(
            [ffmpeg, "-hide_banner", "-loglevel", "error", "-i", "pipe:0",
             "-vf", "scale=96:96,format=yuvj420p", "-q:v", "6", "-f", "mjpeg", "pipe:1"],
            input=raw_bytes, capture_output=True, timeout=15,
        )
        if p.returncode == 0 and p.stdout.startswith(b"\xff\xd8"):
            return p.stdout
    return _encode_baseline_jpg(raw_bytes, quality=75)


def _sp_get_art_jpg(art_id):
    with _SP_LOCK:
        cached = _SP_ART_BYTES.get(art_id)
        if cached:
            return cached
        src = _SP_ART_URLS.get(art_id, "")
    if not src:
        return None
    try:
        if src.startswith(("http://", "https://")):
            req = urllib.request.Request(src, headers={"User-Agent": "HackOS-Spotify/0.1"})
            with urllib.request.urlopen(req, timeout=10) as r:
                raw = r.read(2 * 1024 * 1024)
        elif os.path.exists(src):
            with open(src, "rb") as f:
                raw = f.read(2 * 1024 * 1024)
        else:
            return None
        jpg = _sp_resize_jpg_96(raw)
        if jpg and jpg.startswith(b"\xff\xd8"):
            with _SP_LOCK:
                _SP_ART_BYTES[art_id] = jpg
            return jpg
    except Exception:
        pass
    return None


def _sp_oauth_token():
    cfg = _sp_load_cfg()
    cid = cfg.get("client_id", "").strip()
    csec = cfg.get("client_secret", "").strip()
    rtok = cfg.get("refresh_token", "").strip()
    if not (cid and csec and rtok):
        return ""
    now = time.time()
    with _SP_LOCK:
        if _SP_TOKEN["access_token"] and now < _SP_TOKEN["expires_at"] - 30:
            return _SP_TOKEN["access_token"]
    try:
        body = urllib.parse.urlencode({
            "grant_type": "refresh_token",
            "refresh_token": rtok,
        }).encode("utf-8")
        auth = base64.b64encode(f"{cid}:{csec}".encode("utf-8")).decode("ascii")
        req = urllib.request.Request(
            "https://accounts.spotify.com/api/token",
            data=body,
            headers={
                "Authorization": f"Basic {auth}",
                "Content-Type": "application/x-www-form-urlencoded",
            },
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=10) as resp:
            tok = json.loads(resp.read().decode("utf-8"))
        at = tok.get("access_token", "")
        exp = now + float(tok.get("expires_in", 3600))
        if at:
            with _SP_LOCK:
                _SP_TOKEN["access_token"] = at
                _SP_TOKEN["expires_at"] = exp
            if tok.get("refresh_token"):
                cfg["refresh_token"] = tok["refresh_token"]
                _sp_save_cfg(cfg)
            return at
    except Exception:
        pass
    return ""


def _sp_api_get(path):
    tok = _sp_oauth_token()
    if not tok:
        return None
    try:
        url = path if path.startswith("https://") else ("https://api.spotify.com/v1" + path)
        req = urllib.request.Request(url, headers={"Authorization": f"Bearer {tok}"})
        with urllib.request.urlopen(req, timeout=12) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None


def _sp_api_req(method, path, body_obj=None):
    tok = _sp_oauth_token()
    if not tok:
        return False
    try:
        data = json.dumps(body_obj).encode("utf-8") if body_obj is not None else None
        req = urllib.request.Request(
            "https://api.spotify.com/v1" + path,
            data=data,
            headers={
                "Authorization": f"Bearer {tok}",
                "Content-Type": "application/json",
            },
            method=method,
        )
        with urllib.request.urlopen(req, timeout=10) as resp:
            return 200 <= resp.status < 300
    except Exception:
        return False


def _sp_scan_local(roots, limit=64):
    found = []
    for share, root_dir in sorted(roots.items()):
        if not os.path.isdir(root_dir):
            continue
        for dp, dns, fns in os.walk(root_dir):
            dns[:] = [d for d in sorted(dns) if not d.startswith(".")]
            for fn in sorted(fns):
                ext = os.path.splitext(fn)[1].lower()
                if ext not in AUDIO_EXTS:
                    continue
                full = os.path.join(dp, fn)
                stem = os.path.splitext(fn)[0].replace("_", " ")
                title = stem
                artist = share
                if " - " in stem:
                    artist, title = [x.strip() for x in stem.split(" - ", 1)]
                meta = {
                    "title": _sp_clean(title, 64),
                    "artist": _sp_clean(artist, 48),
                    "album": _sp_clean(os.path.basename(dp) or share, 48),
                    "dur": 0,
                    "art_id": "",
                    "kind": "local",
                    "ref": full,
                    "preview_url": "",
                }
                tid = _sp_reg_track(meta)
                found.append((tid, meta))
                if len(found) >= limit:
                    return found
    return found


def _sp_parse_spotify_track(item):
    if not item or not isinstance(item, dict):
        return None
    title = _sp_clean(item.get("name"), 64)
    artists = ", ".join(a.get("name", "") for a in (item.get("artists") or []) if isinstance(a, dict))
    album_obj = item.get("album") or {}
    album = _sp_clean(album_obj.get("name"), 48)
    dur = max(0, int((item.get("duration_ms") or 0) // 1000))
    imgs = album_obj.get("images") or []
    art_url = imgs[-1].get("url", "") if imgs else ""
    if len(imgs) >= 2:
        art_url = imgs[1].get("url", art_url)
    art_id = _sp_reg_art(art_url) if art_url else ""
    meta = {
        "title": title,
        "artist": _sp_clean(artists, 48),
        "album": album,
        "dur": dur,
        "art_id": art_id,
        "kind": "remote",
        "ref": f"{title} {artists}".strip(),
        "preview_url": item.get("preview_url") or "",
    }
    return _sp_reg_track(meta), meta


def _sp_search_itunes(query, limit=25):
    q = urllib.parse.quote_plus(query)
    url = f"https://itunes.apple.com/search?media=music&entity=song&limit={limit}&term={q}"
    req = urllib.request.Request(url, headers={"User-Agent": "HackOS-Spotify/0.1"})
    with urllib.request.urlopen(req, timeout=10) as resp:
        data = json.loads(resp.read().decode("utf-8", "replace"))
    out = []
    for item in data.get("results") or []:
        title = _sp_clean(item.get("trackName"), 64)
        artist = _sp_clean(item.get("artistName"), 48)
        album = _sp_clean(item.get("collectionName"), 48)
        dur = max(0, int((item.get("trackTimeMillis") or 0) // 1000))
        art_url = item.get("artworkUrl100") or item.get("artworkUrl60") or ""
        art_id = _sp_reg_art(art_url) if art_url else ""
        meta = {
            "title": title,
            "artist": artist,
            "album": album,
            "dur": dur,
            "art_id": art_id,
            "kind": "remote",
            "ref": f"{title} {artist}".strip(),
            "preview_url": item.get("previewUrl") or "",
        }
        tid = _sp_reg_track(meta)
        out.append((tid, meta))
    return out


def _sp_search_tracks(query, limit=25):
    query = (query or "").strip()
    if not query:
        return []
    # 1) Prefer Spotify Web API if OAuth is linked
    sp = _sp_api_get(f"/search?type=track&limit={limit}&q={urllib.parse.quote_plus(query)}")
    if sp and isinstance(sp.get("tracks"), dict):
        items = []
        for it in sp["tracks"].get("items") or []:
            parsed = _sp_parse_spotify_track(it)
            if parsed:
                items.append(parsed)
        if items:
            return items
    # 2) Zero-auth public iTunes metadata + cover art + preview fallback
    try:
        items = _sp_search_itunes(query, limit=limit)
        if items:
            return items
    except Exception:
        pass
    # 3) yt-dlp flat search fallback
    ytdlp = shutil.which("yt-dlp")
    if ytdlp:
        try:
            p = subprocess.run(
                [ytdlp, "--flat-playlist", "-J", f"ytsearch{min(15, limit)}:{query}"],
                capture_output=True, text=True, timeout=20,
            )
            if p.returncode == 0 and p.stdout:
                data = json.loads(p.stdout)
                out = []
                for e in data.get("entries") or []:
                    u = e.get("url") or e.get("webpage_url") or ""
                    if not u:
                        continue
                    meta = {
                        "title": _sp_clean(e.get("title"), 64),
                        "artist": _sp_clean(e.get("uploader") or "YouTube", 48),
                        "album": "Online",
                        "dur": max(0, int(e.get("duration") or 0)),
                        "art_id": "",
                        "kind": "yturl",
                        "ref": u,
                        "preview_url": "",
                    }
                    out.append((_sp_reg_track(meta), meta))
                return out
        except Exception:
            pass
    return []


def _sp_resolve_audio_source(meta):
    """Return a local path or direct media URL playable by ffmpeg."""
    if not meta:
        return None
    kind = meta.get("kind")
    ref = meta.get("ref") or ""
    if kind == "local":
        return ref if os.path.exists(ref) else None
    ytdlp = shutil.which("yt-dlp")
    if ytdlp and ref:
        try:
            target = ref if kind == "yturl" else f"ytsearch1:{ref}"
            p = subprocess.run(
                [ytdlp, "-f", "bestaudio/best", "-g", "--no-playlist", target],
                capture_output=True, text=True, timeout=20,
            )
            if p.returncode == 0 and p.stdout.strip():
                return p.stdout.strip().splitlines()[0].strip()
        except Exception:
            pass
    if meta.get("preview_url"):
        return meta["preview_url"]
    return None


def _sp_ensure_mp3_cached(tid, meta):
    """Transcode track to 44.1 kHz stereo 96 kbps MP3 in LRU cache dir."""
    os.makedirs(_SP_CACHE_DIR, exist_ok=True)
    out_path = os.path.join(_SP_CACHE_DIR, f"{tid}.mp3")
    if os.path.exists(out_path) and os.path.getsize(out_path) > 1024:
        return out_path
    src = _sp_resolve_audio_source(meta)
    ffmpeg = shutil.which("ffmpeg")
    if not src or not ffmpeg:
        return None
    tmp_path = out_path + ".part"
    cmd = [
        ffmpeg, "-hide_banner", "-loglevel", "error", "-y",
        "-i", src,
        "-vn", "-t", "600",
        "-c:a", "libmp3lame", "-ar", "44100", "-ac", "2", "-b:a", "96k",
        "-f", "mp3", tmp_path,
    ]
    p = subprocess.run(cmd, capture_output=True, timeout=90)
    if p.returncode == 0 and os.path.exists(tmp_path) and os.path.getsize(tmp_path) > 1024:
        os.replace(tmp_path, out_path)
        # Simple LRU cap at 20 files
        try:
            files = [os.path.join(_SP_CACHE_DIR, x) for x in os.listdir(_SP_CACHE_DIR) if x.endswith(".mp3")]
            if len(files) > 20:
                files.sort(key=lambda x: os.path.getmtime(x))
                for old in files[:-20]:
                    os.remove(old)
        except Exception:
            pass
        return out_path
    if os.path.exists(tmp_path):
        try:
            os.remove(tmp_path)
        except OSError:
            pass
    return None


def _sp_tracks_tsv(items):
    lines = []
    for tid, m in items:
        lines.append(f"{tid}\t{m['title']}\t{m['artist']}\t{m['album']}\t{m['dur']}\t{m['art_id']}\n")
    return "".join(lines)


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

        if route.startswith("/spotify/"):
            self._handle_spotify(route, qs)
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


def _attach_spotify_handler():
    def _handle_spotify(self, route, qs):
        roots = self.server.roots

        if route == "/spotify/ping":
            cfg = _sp_load_cfg()
            oauth = 1 if (cfg.get("client_id") and cfg.get("refresh_token")) else 0
            lsp = 1 if (shutil.which("librespot") or os.path.exists(_SP_FIFO_PATH)) else 0
            yt = 1 if shutil.which("yt-dlp") else 0
            local_n = len(_sp_scan_local(roots, limit=64))
            with _SP_LOCK:
                cstate = _SP_LIVE["state"]
            self._send_text(200, f"SPOTIFY_BRIDGE OK v1 oauth={oauth} librespot={lsp} ytdlp={yt} local_tracks={local_n} connect_state={cstate}\n")
            return

        if route == "/spotify/auth":
            cfg = _sp_load_cfg()
            cid = (qs.get("client_id") or [""])[0].strip()
            csec = (qs.get("client_secret") or [""])[0].strip()
            if cid and csec:
                cfg["client_id"] = cid
                cfg["client_secret"] = csec
                _sp_save_cfg(cfg)
                host = self.headers.get("Host", f"127.0.0.1:{self.server.server_port}")
                redir = f"http://{host}/spotify/callback"
                scope = "user-library-read playlist-read-private playlist-read-collaborative user-read-playback-state user-modify-playback-state"
                auth_url = (
                    "https://accounts.spotify.com/authorize?response_type=code"
                    f"&client_id={urllib.parse.quote_plus(cid)}"
                    f"&scope={urllib.parse.quote_plus(scope)}"
                    f"&redirect_uri={urllib.parse.quote_plus(redir)}"
                )
                self.send_response(302)
                self.send_header("Location", auth_url)
                self.send_header("Content-Length", "0")
                self.send_header("Connection", "close")
                self.end_headers()
                return
            html = (
                "<!doctype html><html><body style='background:#0b0f14;color:#e2e8f0;font-family:sans-serif;padding:24px'>"
                "<h2 style='color:#1db954'>HackOS Spotify 95 Bridge Setup</h2>"
                "<p>Enter your Spotify Developer App credentials (Redirect URI: <code>/spotify/callback</code>):</p>"
                "<form method='GET' action='/spotify/auth'>"
                "Client ID: <input name='client_id' size='40'><br><br>"
                "Client Secret: <input name='client_secret' size='40'><br><br>"
                "<button type='submit' style='background:#1db954;border:0;padding:8px 16px;font-weight:bold'>Authorize Spotify</button>"
                "</form></body></html>"
            ).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(html)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(html)
            return

        if route == "/spotify/callback":
            code = (qs.get("code") or [""])[0].strip()
            cfg = _sp_load_cfg()
            cid = cfg.get("client_id", "")
            csec = cfg.get("client_secret", "")
            if not (code and cid and csec):
                self._send_text(400, "Missing code or client credentials\n")
                return
            host = self.headers.get("Host", f"127.0.0.1:{self.server.server_port}")
            redir = f"http://{host}/spotify/callback"
            body = urllib.parse.urlencode({
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": redir,
            }).encode("utf-8")
            auth = base64.b64encode(f"{cid}:{csec}".encode("utf-8")).decode("ascii")
            try:
                req = urllib.request.Request(
                    "https://accounts.spotify.com/api/token",
                    data=body,
                    headers={
                        "Authorization": f"Basic {auth}",
                        "Content-Type": "application/x-www-form-urlencoded",
                    },
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=12) as resp:
                    tok = json.loads(resp.read().decode("utf-8"))
                cfg["refresh_token"] = tok.get("refresh_token", "")
                _sp_save_cfg(cfg)
                with _SP_LOCK:
                    _SP_TOKEN["access_token"] = tok.get("access_token", "")
                    _SP_TOKEN["expires_at"] = time.time() + float(tok.get("expires_in", 3600))
                self._send_text(200, "Spotify linked OK! You can return to HackOS Spotify 95.\n")
            except Exception as exc:
                self._send_text(502, f"OAuth exchange failed: {exc}\n")
            return

        if route == "/spotify/playlists":
            lines = ["librespot:live\tSpotify Connect\t0\tconnect\n"]
            # User Spotify library when OAuth linked
            me = _sp_api_get("/me/playlists?limit=16")
            if me:
                lines.append("sp:liked\tLiked Songs\t50\tspotify\n")
                for pl in me.get("items") or []:
                    pid = pl.get("id", "")
                    nm = _sp_clean(pl.get("name"), 36)
                    cnt = int((pl.get("tracks") or {}).get("total") or 0)
                    if pid and nm:
                        lines.append(f"sp:{pid}\t{nm}\t{cnt}\tspotify\n")
            local_n = len(_sp_scan_local(roots, limit=64))
            lines.append(f"local:all\tLocal Music\t{local_n}\tlocal\n")
            for mid, label, _q in _SP_MIXES:
                lines.append(f"{mid}\t{label}\t20\tmix\n")
            self._send_text(200, "".join(lines))
            return

        if route == "/spotify/playlist":
            pid = (qs.get("id") or ["local:all"])[0]
            if pid == "local:all":
                self._send_text(200, _sp_tracks_tsv(_sp_scan_local(roots, limit=64)))
                return
            if pid == "sp:liked":
                data = _sp_api_get("/me/tracks?limit=30")
                items = []
                for row in (data or {}).get("items") or []:
                    parsed = _sp_parse_spotify_track(row.get("track"))
                    if parsed:
                        items.append(parsed)
                self._send_text(200, _sp_tracks_tsv(items))
                return
            if pid.startswith("sp:"):
                raw_id = urllib.parse.quote(pid[3:])
                data = _sp_api_get(f"/playlists/{raw_id}/tracks?limit=30")
                items = []
                for row in (data or {}).get("items") or []:
                    parsed = _sp_parse_spotify_track(row.get("track"))
                    if parsed:
                        items.append(parsed)
                self._send_text(200, _sp_tracks_tsv(items))
                return
            for mid, _label, q in _SP_MIXES:
                if pid == mid:
                    self._send_text(200, _sp_tracks_tsv(_sp_search_tracks(q, limit=20)))
                    return
            self._send_text(404, "Playlist not found\n")
            return

        if route == "/spotify/search":
            q = (qs.get("q") or [""])[0]
            self._send_text(200, _sp_tracks_tsv(_sp_search_tracks(q, limit=25)))
            return

        if route == "/spotify/art":
            aid = (qs.get("id") or [""])[0]
            jpg = _sp_get_art_jpg(aid)
            if not jpg:
                self._send_text(404, "Artwork unavailable\n")
                return
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.send_header("Content-Length", str(len(jpg)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(jpg)
            return

        if route == "/spotify/chunk":
            tid = (qs.get("id") or [""])[0]
            off = max(0, int((qs.get("off") or ["0"])[0] or 0))
            length = max(1, min(524288, int((qs.get("len") or ["262144"])[0] or 262144)))
            with _SP_LOCK:
                meta = _SP_TRACKS.get(tid)
            if not meta:
                self._send_text(404, "Track not found\n")
                return
            mp3_path = _sp_ensure_mp3_cached(tid, meta)
            if not mp3_path:
                self._send_text(502, "Failed to transcode track\n")
                return
            total = os.path.getsize(mp3_path)
            with open(mp3_path, "rb") as f:
                f.seek(min(off, total))
                chunk = f.read(length)
            pkt = struct.pack("<II", total, len(chunk)) + chunk
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(pkt)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(pkt)
            return

        if route == "/spotify/track":
            tid = (qs.get("id") or [""])[0]
            start_sec = max(0, int((qs.get("t") or ["0"])[0] or 0))
            with _SP_LOCK:
                meta = _SP_TRACKS.get(tid)
            if not meta:
                self._send_text(404, "Track not found\n")
                return
            src = _sp_resolve_audio_source(meta)
            ffmpeg = shutil.which("ffmpeg")
            if not src or not ffmpeg:
                self._send_text(502, "Track audio unavailable\n")
                return
            cmd = [ffmpeg, "-hide_banner", "-loglevel", "error"]
            if start_sec > 0:
                cmd += ["-ss", str(start_sec)]
            cmd += [
                "-i", src, "-vn",
                "-c:a", "libmp3lame", "-ar", "44100", "-ac", "2", "-b:a", "128k",
                "-f", "flv", "pipe:1",
            ]
            hkav_hdr = struct.pack("<4sHHIIIIII", HKAV_MAGIC, HKAV_VER, HKAV_FLAG_AUDIO, 0, 0, 0, 44100, 2, int(meta.get("dur") or 0))
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Connection", "close")
            self.end_headers()
            proc = None
            try:
                self.wfile.write(hkav_hdr)
                mline = f"{meta['title']}\t{meta['artist']}\t{meta['album']}\t{meta['dur']}".encode("ascii", "replace")
                self.wfile.write(make_hkav_pkt(HKAV_PKT_META, 0, 0, mline))
                self.wfile.flush()
                proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
                def _send(chunk):
                    self.wfile.write(chunk)
                    self.wfile.flush()
                stream_flv_to_hkav(proc.stdout, _send)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            finally:
                if proc is not None:
                    try: proc.kill()
                    except Exception: pass
                    try: proc.wait(timeout=2)
                    except Exception: pass
            return

        if route == "/spotify/event":
            ev = (qs.get("ev") or [""])[0].lower()
            with _SP_LOCK:
                if ev in ("playing", "started"):
                    _SP_LIVE["state"] = "playing"
                elif ev in ("paused", "stopped"):
                    _SP_LIVE["state"] = ev
                if "title" in qs:
                    _SP_LIVE["title"] = _sp_clean(qs["title"][0], 64)
                if "artist" in qs:
                    _SP_LIVE["artist"] = _sp_clean(qs["artist"][0], 48)
                if "album" in qs:
                    _SP_LIVE["album"] = _sp_clean(qs["album"][0], 48)
                if "dur" in qs:
                    try:
                        _SP_LIVE["dur"] = max(0, int(float(qs["dur"][0])))
                    except ValueError:
                        pass
                if "art_url" in qs and qs["art_url"][0]:
                    _SP_LIVE["art_id"] = _sp_reg_art(qs["art_url"][0])
                _SP_LIVE["seq"] += 1
            self._send_text(200, "OK\n")
            return

        if route == "/spotify/now":
            with _SP_LOCK:
                line = f"{_SP_LIVE['state']}\t{_SP_LIVE['title']}\t{_SP_LIVE['artist']}\t{_SP_LIVE['album']}\t{_SP_LIVE['dur']}\t{_SP_LIVE['art_id']}\n"
            self._send_text(200, line)
            return

        if route == "/spotify/cmd":
            op = (qs.get("op") or [""])[0].lower()
            val = (qs.get("val") or [""])[0]
            ok = False
            if op == "play":
                ok = _sp_api_req("PUT", "/me/player/play")
            elif op == "pause":
                ok = _sp_api_req("PUT", "/me/player/pause")
            elif op == "next":
                ok = _sp_api_req("POST", "/me/player/next")
            elif op == "prev":
                ok = _sp_api_req("POST", "/me/player/previous")
            elif op == "vol":
                try:
                    v = max(0, min(100, int(val)))
                    ok = _sp_api_req("PUT", f"/me/player/volume?volume_percent={v}")
                except ValueError:
                    pass
            self._send_text(200 if ok else 202, "OK\n" if ok else "NO_OAUTH\n")
            return

        if route == "/spotify/live":
            ffmpeg = shutil.which("ffmpeg")
            if not ffmpeg or not os.path.exists(_SP_FIFO_PATH):
                self._send_text(503, "librespot pipe FIFO not found\n")
                return
            hkav_hdr = struct.pack("<4sHHIIIIII", HKAV_MAGIC, HKAV_VER, HKAV_FLAG_AUDIO, 0, 0, 0, 44100, 2, 0)
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Connection", "close")
            self.end_headers()
            proc = None
            last_seq = -1
            try:
                self.wfile.write(hkav_hdr)
                self.wfile.flush()
                cmd = [
                    ffmpeg, "-hide_banner", "-loglevel", "error",
                    "-f", "s16le", "-ar", "44100", "-ac", "2", "-i", _SP_FIFO_PATH,
                    "-c:a", "libmp3lame", "-ar", "44100", "-ac", "2", "-b:a", "128k",
                    "-f", "flv", "pipe:1",
                ]
                proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
                def _send(chunk):
                    nonlocal last_seq
                    with _SP_LOCK:
                        seq = _SP_LIVE["seq"]
                        mline = f"{_SP_LIVE['title']}\t{_SP_LIVE['artist']}\t{_SP_LIVE['album']}\t{_SP_LIVE['dur']}"
                    if seq != last_seq:
                        last_seq = seq
                        self.wfile.write(make_hkav_pkt(HKAV_PKT_META, 0, 0, mline.encode("ascii", "replace")))
                    self.wfile.write(chunk)
                    self.wfile.flush()
                stream_flv_to_hkav(proc.stdout, _send)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            finally:
                if proc is not None:
                    try: proc.kill()
                    except Exception: pass
                    try: proc.wait(timeout=2)
                    except Exception: pass
            return

        self._send_text(404, "Not found\n")

    BarnmediaHandler._handle_spotify = _handle_spotify


_attach_spotify_handler()


def main():
    ap = argparse.ArgumentParser(description="HackOS 95 Barnmedia LAN Live A/V Server")
    ap.add_argument("--bind", default="0.0.0.0", help="Bind address (default: 0.0.0.0)")
    ap.add_argument("--port", type=int, default=8095, help="Listen port (default: 8095)")
    ap.add_argument("--root", action="append", default=[], metavar="NAME=PATH",
                    help="Share root override/addition (repeatable)")
    ap.add_argument("--flv-cmd", default=None,
                    help="Optional test override command outputting FLV to stdout")
    ap.add_argument("--spotify-config", default=None,
                    help="Optional path to Spotify OAuth JSON config")
    args = ap.parse_args()
    if args.spotify_config:
        global _SP_CFG_PATH
        _SP_CFG_PATH = args.spotify_config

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
