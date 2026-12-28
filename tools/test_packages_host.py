#!/usr/bin/env python3
"""
Host Runtime Verification Suite for HackOS 95 Packages (tools/test_packages_host.py)

Loads every freestanding -nostdlib host DLL in build/host_dlls/*.dll via ctypes,
binds a complete mock HackABI v1 (virtual HackFS, captured terminal output,
tracked heap allocator, mock gfx/window/timer callbacks), and executes real
smoke tests against all 14 C packages.
"""

import ctypes
import io
import os
import struct
import sys
import zipfile
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DLL_DIR = os.path.join(ROOT, "build", "host_dlls")

# Bind host CRT malloc/realloc/free strictly for the mock HackABI heap backing.
_crt = ctypes.CDLL("ucrtbase")
_crt.malloc.argtypes = [ctypes.c_size_t]
_crt.malloc.restype = ctypes.c_void_p
_crt.realloc.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
_crt.realloc.restype = ctypes.c_void_p
_crt.free.argtypes = [ctypes.c_void_p]
_crt.free.restype = None


class HackRTC(ctypes.Structure):
    _fields_ = [
        ("year", ctypes.c_uint16),
        ("month", ctypes.c_uint8),
        ("day", ctypes.c_uint8),
        ("hour", ctypes.c_uint8),
        ("min", ctypes.c_uint8),
        ("sec", ctypes.c_uint8),
        ("pad", ctypes.c_uint8),
    ]


class HackFSStat(ctypes.Structure):
    _fields_ = [
        ("size", ctypes.c_uint32),
        ("flags", ctypes.c_uint32),
        ("date", ctypes.c_uint32),
    ]


class HackFSEntry(ctypes.Structure):
    _fields_ = [
        ("name", ctypes.c_char * 32),
        ("size", ctypes.c_uint32),
        ("flags", ctypes.c_uint32),
        ("date", ctypes.c_uint32),
    ]


ON_DRAW = ctypes.CFUNCTYPE(None, ctypes.c_uint32, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int)
ON_KEY = ctypes.CFUNCTYPE(None, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_uint32)
ON_CLICK = ctypes.CFUNCTYPE(None, ctypes.c_uint32, ctypes.c_int, ctypes.c_int, ctypes.c_uint32)
ON_WHEEL = ctypes.CFUNCTYPE(None, ctypes.c_uint32, ctypes.c_int)
ON_POLL = ctypes.CFUNCTYPE(None, ctypes.c_uint32, ctypes.c_uint32)
ON_CLOSE = ctypes.CFUNCTYPE(None, ctypes.c_uint32)


class HackAppVTable(ctypes.Structure):
    _fields_ = [
        ("on_draw", ON_DRAW),
        ("on_key", ON_KEY),
        ("on_click", ON_CLICK),
        ("on_wheel", ON_WHEEL),
        ("on_poll", ON_POLL),
        ("on_close", ON_CLOSE),
    ]


F_TICKS = ctypes.CFUNCTYPE(ctypes.c_uint32)
F_UPTIME = ctypes.CFUNCTYPE(ctypes.c_uint32)
F_RTC = ctypes.CFUNCTYPE(None, ctypes.POINTER(HackRTC))
F_SLEEP = ctypes.CFUNCTYPE(None, ctypes.c_uint32)
F_THEME = ctypes.CFUNCTYPE(ctypes.c_uint32, ctypes.c_uint32)
F_SCRINFO = ctypes.CFUNCTYPE(None, ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int))
F_REDRAW = ctypes.CFUNCTYPE(None)
F_SYSINFO = ctypes.CFUNCTYPE(ctypes.c_uint32, ctypes.c_uint32)
F_ALLOC = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_uint32)
F_FREE = ctypes.CFUNCTYPE(None, ctypes.c_void_p)
F_REALLOC = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32)
F_MEMSTAT = ctypes.CFUNCTYPE(None, ctypes.POINTER(ctypes.c_uint32), ctypes.POINTER(ctypes.c_uint32))
F_RECT = ctypes.CFUNCTYPE(None, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_uint32)
F_HLINE = ctypes.CFUNCTYPE(None, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_uint32)
F_LINE = ctypes.CFUNCTYPE(None, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_uint32)
F_STR = ctypes.CFUNCTYPE(None, ctypes.c_int, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32)
F_STR_T = ctypes.CFUNCTYPE(None, ctypes.c_int, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32, ctypes.c_int)
F_BLIT = ctypes.CFUNCTYPE(None, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_void_p)
F_BLIT_S = ctypes.CFUNCTYPE(None, ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int)
F_BTN = ctypes.CFUNCTYPE(None, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32)
F_PANEL = ctypes.CFUNCTYPE(None, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int)
F_STATUS = ctypes.CFUNCTYPE(None, ctypes.c_char_p, ctypes.c_char_p)
F_WCLIENT = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_uint32, ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int))
F_WTITLE = ctypes.CFUNCTYPE(None, ctypes.c_uint32, ctypes.c_char_p)
F_WCLOSE = ctypes.CFUNCTYPE(None, ctypes.c_uint32)
F_TPRINT = ctypes.CFUNCTYPE(None, ctypes.c_char_p, ctypes.c_uint32)
F_TFLUSH = ctypes.CFUNCTYPE(None)
F_CLIPGET = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32)
F_CLIPSET = ctypes.CFUNCTYPE(None, ctypes.c_char_p)
F_FSREAD = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_char_p, ctypes.c_void_p, ctypes.c_uint32)
F_FSWRITE = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_char_p, ctypes.c_void_p, ctypes.c_uint32)
F_FSDEL = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_char_p)
F_FSSTAT = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_char_p, ctypes.POINTER(HackFSStat))
F_FSLIST = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_uint32, ctypes.POINTER(HackFSEntry))
F_HTTP = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_char_p, ctypes.c_void_p, ctypes.c_uint32, ctypes.POINTER(ctypes.c_int))
F_SHA = ctypes.CFUNCTYPE(None, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p)
F_BEEP = ctypes.CFUNCTYPE(None, ctypes.c_uint32, ctypes.c_uint32)
F_AUDIO = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32)
F_AUDIO_POLL = ctypes.CFUNCTYPE(None, ctypes.c_void_p, ctypes.c_uint32)
F_AUDIO_SINK = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_uint32, F_AUDIO_POLL, ctypes.c_void_p)
F_AUDIO_PULL = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32)
F_AUDIO_CTL = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p)
# HackABI v2 function pointer types
F_FS_PATH = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_char_p)
F_FS_GETCWD = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32)
F_NET_RESOLVE = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_char_p, ctypes.POINTER(ctypes.c_uint32))
F_SOCK_CONN = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_uint32, ctypes.c_uint32)
F_SOCK_SEND = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32)
F_SOCK_RECV = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint32)
F_SOCK_CLOSE = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_int)
F_HTTP_REQ = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)
F_PROG_BEGIN = ctypes.CFUNCTYPE(None, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint32)
F_PROG_UPD = ctypes.CFUNCTYPE(None, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_char_p)
F_PROG_END = ctypes.CFUNCTYPE(None)
F_UI_PROG = ctypes.CFUNCTYPE(None, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_char_p)
F_YIELD = ctypes.CFUNCTYPE(None)
F_CURSOR = ctypes.CFUNCTYPE(None, ctypes.c_uint32)
F_KEY_DOWN = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_uint32)
# HackABI v3 function pointer types
F_HTTP_ASYNC_START = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p)
F_HTTP_ASYNC_POLL = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_int, ctypes.c_void_p)
F_HTTP_ASYNC_CANCEL = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_int)
F_USB_CTL = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_uint32, ctypes.c_void_p)


class HackHttpReq(ctypes.Structure):
    _fields_ = [
        ("method", ctypes.c_char_p),
        ("url", ctypes.c_char_p),
        ("req_headers", ctypes.c_char_p),
        ("req_body", ctypes.c_void_p),
        ("req_body_len", ctypes.c_uint32),
        ("flags", ctypes.c_uint32),
    ]


class HackHttpResp(ctypes.Structure):
    _fields_ = [
        ("status", ctypes.c_int),
        ("body_buf", ctypes.c_void_p),
        ("body_cap", ctypes.c_uint32),
        ("body_len", ctypes.c_uint32),
        ("content_type", ctypes.c_char * 64),
        ("location", ctypes.c_char * 256),
        ("resp_headers_buf", ctypes.c_void_p),
        ("resp_headers_cap", ctypes.c_uint32),
        ("resp_headers_len", ctypes.c_uint32),
    ]


class HackAudioStreamReq(ctypes.Structure):
    _fields_ = [
        ("url", ctypes.c_char_p),
        ("title", ctypes.c_char_p),
    ]


class HackABI(ctypes.Structure):
    _fields_ = [
        ("magic", ctypes.c_uint32),
        ("version", ctypes.c_uint16),
        ("count", ctypes.c_uint16),
        ("ticks_ms", F_TICKS),
        ("uptime_sec", F_UPTIME),
        ("rtc_get", F_RTC),
        ("sleep_ms", F_SLEEP),
        ("theme_color", F_THEME),
        ("screen_info", F_SCRINFO),
        ("request_redraw", F_REDRAW),
        ("sys_info", F_SYSINFO),
        ("alloc", F_ALLOC),
        ("free", F_FREE),
        ("realloc", F_REALLOC),
        ("mem_stats", F_MEMSTAT),
        ("gfx_fill_rect", F_RECT),
        ("gfx_rect_outline", F_RECT),
        ("gfx_hline", F_HLINE),
        ("gfx_vline", F_HLINE),
        ("gfx_draw_line", F_LINE),
        ("gfx_draw_string", F_STR),
        ("gfx_draw_string_trunc", F_STR_T),
        ("gfx_blit_argb", F_BLIT),
        ("gfx_blit_argb_scaled", F_BLIT_S),
        ("ui_draw_btn", F_BTN),
        ("ui_draw_panel", F_PANEL),
        ("ui_draw_status_bar", F_STATUS),
        ("win_get_client", F_WCLIENT),
        ("win_set_title", F_WTITLE),
        ("win_close", F_WCLOSE),
        ("term_print", F_TPRINT),
        ("term_flush", F_TFLUSH),
        ("clip_get", F_CLIPGET),
        ("clip_set", F_CLIPSET),
        ("fs_read", F_FSREAD),
        ("fs_write", F_FSWRITE),
        ("fs_delete", F_FSDEL),
        ("fs_stat", F_FSSTAT),
        ("fs_list", F_FSLIST),
        ("http_get", F_HTTP),
        ("sha256", F_SHA),
        ("sound_beep", F_BEEP),
        ("audio_play_mem", F_AUDIO),
        ("audio_set_sink", F_AUDIO_SINK),
        ("audio_pull_pcm", F_AUDIO_PULL),
        ("audio_ctl", F_AUDIO_CTL),
        # HackABI v2 (43..59)
        ("fs_chdir", F_FS_PATH),
        ("fs_mkdir", F_FS_PATH),
        ("fs_getcwd", F_FS_GETCWD),
        ("fs_rmdir", F_FS_PATH),
        ("net_resolve", F_NET_RESOLVE),
        ("sock_connect", F_SOCK_CONN),
        ("sock_send", F_SOCK_SEND),
        ("sock_recv", F_SOCK_RECV),
        ("sock_close", F_SOCK_CLOSE),
        ("http_request", F_HTTP_REQ),
        ("progress_begin", F_PROG_BEGIN),
        ("progress_update", F_PROG_UPD),
        ("progress_end", F_PROG_END),
        ("ui_draw_progress", F_UI_PROG),
        ("sched_yield", F_YIELD),
        ("ui_set_cursor", F_CURSOR),
        ("key_is_down", F_KEY_DOWN),
        # HackABI v3 (60..63)
        ("http_async_start", F_HTTP_ASYNC_START),
        ("http_async_poll", F_HTTP_ASYNC_POLL),
        ("http_async_cancel", F_HTTP_ASYNC_CANCEL),
        ("usb_ctl", F_USB_CTL),
    ]


class MockOS:
    def __init__(self):
        self.vfs = {}
        self.term = []
        self.ticks = 1000
        self.allocs = {}
        self.blits = []
        self.btns = []
        self.blit_transparent_black_hits = 0
        self.blit_opaque_black_hits = 0
        self.blit_aa_gray_hits = 0
        self.strings = []
        self.rects = 0
        self._keep = []
        # Milestone 3 mock kernel audio sink state
        self.sink_rate = 0
        self.sink_poll = None
        self.sink_ctx = None
        self.sink_set_calls = []
        self.audio_playing = 0
        self.audio_vol = 24
        self.audio_muted = 0
        self.audio_hkav_active = 0
        self.audio_meta = ""
        self.barn_host = ""
        self.pull_phase = 0
        self.pull_calls = 0
        self.played_mem = []
        self.http_handler = None
        self.stream_reqs = []
        self.abi = HackABI()
        self.abi.magic = 0x49424148
        self.abi.version = 3
        self.abi.count = 64
        self.async_jobs = {}
        self.async_next_id = 0
        self.cwd = "/"
        self.cursor_id = 0
        self.progress_events = []
        self.win_titles = []
        self._bind()

    def _k(self, fn):
        self._keep.append(fn)
        return fn

    def _bind(self):
        a = self.abi
        a.ticks_ms = self._k(F_TICKS(lambda: self._next_tick()))
        a.uptime_sec = self._k(F_UPTIME(lambda: self.ticks // 1000))
        a.rtc_get = self._k(F_RTC(self._rtc_get))
        a.sleep_ms = self._k(F_SLEEP(lambda ms: setattr(self, "ticks", self.ticks + ms)))
        a.theme_color = self._k(F_THEME(lambda idx: 0x0038BDF8 if idx == 20 else 0x0011161F))
        a.screen_info = self._k(F_SCRINFO(self._scr_info))
        a.request_redraw = self._k(F_REDRAW(lambda: None))
        a.sys_info = self._k(F_SYSINFO(lambda k: 1 if k == 3 else 0))
        a.alloc = self._k(F_ALLOC(self._alloc))
        a.free = self._k(F_FREE(self._free))
        a.realloc = self._k(F_REALLOC(self._realloc))
        a.mem_stats = self._k(F_MEMSTAT(self._mem_stats))
        a.gfx_fill_rect = self._k(F_RECT(lambda x, y, w, h, c: setattr(self, "rects", self.rects + 1)))
        a.gfx_rect_outline = self._k(F_RECT(lambda x, y, w, h, c: None))
        a.gfx_hline = self._k(F_HLINE(lambda x, y, w, c: None))
        a.gfx_vline = self._k(F_HLINE(lambda x, y, h, c: None))
        a.gfx_draw_line = self._k(F_LINE(lambda x0, y0, x1, y1, c: None))
        a.gfx_draw_string = self._k(F_STR(self._draw_str))
        a.gfx_draw_string_trunc = self._k(F_STR_T(lambda x, y, s, fg, mc: self._draw_str(x, y, s, fg)))
        a.gfx_blit_argb = self._k(F_BLIT(self._blit))
        a.gfx_blit_argb_scaled = self._k(F_BLIT_S(lambda src, sw, sh, dx, dy, dw, dh: self.blits.append((dx, dy, dw, dh))))
        a.ui_draw_btn = self._k(F_BTN(lambda x, y, w, h, lbl, fl: self.btns.append((x, y, w, h, lbl.decode("latin1", "replace") if lbl else "", fl))))
        a.ui_draw_panel = self._k(F_PANEL(lambda *args: None))
        a.ui_draw_status_bar = self._k(F_STATUS(lambda *args: None))
        a.win_get_client = self._k(F_WCLIENT(lambda slot, cx, cy, cw, ch: 0))
        a.win_set_title = self._k(F_WTITLE(lambda slot, t: self.win_titles.append(t.decode("latin1", "replace")) if t else None))
        a.win_close = self._k(F_WCLOSE(lambda slot: None))
        a.term_print = self._k(F_TPRINT(self._term_print))
        a.term_flush = self._k(F_TFLUSH(lambda: None))
        a.clip_get = self._k(F_CLIPGET(lambda buf, mx: 0))
        a.clip_set = self._k(F_CLIPSET(lambda s: None))
        a.fs_read = self._k(F_FSREAD(self._fs_read))
        a.fs_write = self._k(F_FSWRITE(self._fs_write))
        a.fs_delete = self._k(F_FSDEL(self._fs_delete))
        a.fs_stat = self._k(F_FSSTAT(self._fs_stat))
        a.fs_list = self._k(F_FSLIST(self._fs_list))
        a.http_get = self._k(F_HTTP(self._http_get))
        a.sha256 = self._k(F_SHA(lambda *args: None))
        a.sound_beep = self._k(F_BEEP(lambda *args: None))
        a.audio_play_mem = self._k(F_AUDIO(self._audio_play_mem))
        a.audio_set_sink = self._k(F_AUDIO_SINK(self._audio_set_sink))
        a.audio_pull_pcm = self._k(F_AUDIO_PULL(self._audio_pull_pcm))
        a.audio_ctl = self._k(F_AUDIO_CTL(self._audio_ctl))
        # HackABI v2 mocks
        a.fs_chdir = self._k(F_FS_PATH(self._fs_chdir))
        a.fs_mkdir = self._k(F_FS_PATH(lambda p: 0))
        a.fs_getcwd = self._k(F_FS_GETCWD(self._fs_getcwd))
        a.fs_rmdir = self._k(F_FS_PATH(lambda p: 0))
        a.net_resolve = self._k(F_NET_RESOLVE(lambda h, out: -1))
        a.sock_connect = self._k(F_SOCK_CONN(lambda ip, p: -1))
        a.sock_send = self._k(F_SOCK_SEND(lambda fd, b, l: -1))
        a.sock_recv = self._k(F_SOCK_RECV(lambda fd, b, m, t: -1))
        a.sock_close = self._k(F_SOCK_CLOSE(lambda fd: 0))
        a.http_request = self._k(F_HTTP_REQ(self._http_request))
        a.progress_begin = self._k(F_PROG_BEGIN(lambda t, d, tot: self.progress_events.append(("begin", t, d, tot))))
        a.progress_update = self._k(F_PROG_UPD(lambda cur, tot, d: self.progress_events.append(("update", cur, tot, d))))
        a.progress_end = self._k(F_PROG_END(lambda: self.progress_events.append(("end",))))
        a.ui_draw_progress = self._k(F_UI_PROG(lambda *args: None))
        a.sched_yield = self._k(F_YIELD(lambda: None))
        a.ui_set_cursor = self._k(F_CURSOR(lambda cid: setattr(self, "cursor_id", int(cid))))
        a.key_is_down = self._k(F_KEY_DOWN(lambda sc: 0))
        a.http_async_start = self._k(F_HTTP_ASYNC_START(self._http_async_start))
        a.http_async_poll = self._k(F_HTTP_ASYNC_POLL(self._http_async_poll))
        a.http_async_cancel = self._k(F_HTTP_ASYNC_CANCEL(self._http_async_cancel))
        a.usb_ctl = self._k(F_USB_CTL(lambda op, arg: 0 if op == 0 else -1))

    def _http_async_start(self, req_ptr):
        req = ctypes.cast(req_ptr, ctypes.POINTER(HackHttpReq)).contents
        url = req.url if req.url else b""
        jid = self.async_next_id
        self.async_next_id += 1
        self.async_jobs[jid] = {"url": url, "polls": 0}
        return jid

    def _http_async_poll(self, jid, resp_ptr):
        job = self.async_jobs.get(jid)
        if not job:
            return -1
        job["polls"] += 1
        if job["polls"] < 2:
            return 0  # simulate async in-flight poll!
        del self.async_jobs[jid]
        req = HackHttpReq(method=b"GET", url=job["url"], req_headers=None, req_body=None, req_body_len=0, flags=2)
        rc = self._http_request(ctypes.byref(req), resp_ptr)
        return 1 if rc >= 0 else -1

    def _http_async_cancel(self, jid):
        self.async_jobs.pop(jid, None)
        return 0

    def _fs_chdir(self, path):
        if path:
            self.cwd = path.decode("latin1", "replace")
            return 0
        return -1

    def _fs_getcwd(self, buf, mx):
        b = self.cwd.encode("latin1", "replace")[:max(0, mx - 1)]
        if buf and mx > 0:
            ctypes.memmove(buf, b + b"\x00", len(b) + 1)
        return len(b)

    def _http_request(self, req_p, resp_p):
        if not req_p or not resp_p or not self.http_handler:
            return -1
        req = ctypes.cast(req_p, ctypes.POINTER(HackHttpReq)).contents
        resp = ctypes.cast(resp_p, ctypes.POINTER(HackHttpResp)).contents
        u = req.url.decode("latin1", "replace") if req.url else ""
        res = self.http_handler(u)
        hdrs_b = b""
        if len(res) == 4:
            code, data, ctype, hdrs = res
            ctype_b = ctype.encode("latin1", "replace") if isinstance(ctype, str) else ctype
            hdrs_b = hdrs.encode("latin1", "replace") if isinstance(hdrs, str) else hdrs
        elif len(res) == 3:
            code, data, ctype = res
            ctype_b = ctype.encode("latin1", "replace") if isinstance(ctype, str) else ctype
        else:
            code, data = res
            if data and data[:8] == b"\x89PNG\r\n\x1a\n":
                ctype_b = b"image/png"
            else:
                ctype_b = b"text/html"
        resp.status = code
        resp.content_type = ctype_b
        resp.location = b""
        if hdrs_b and resp.resp_headers_buf and resp.resp_headers_cap > 1:
            hn = min(len(hdrs_b), resp.resp_headers_cap - 1)
            ctypes.memmove(resp.resp_headers_buf, hdrs_b[:hn], hn)
            ctypes.memset(resp.resp_headers_buf + hn, 0, 1)
            resp.resp_headers_len = hn
            for line in hdrs_b.splitlines():
                if line.lower().startswith(b"location:"):
                    resp.location = line.split(b":", 1)[1].strip()[:255]
                    break
        else:
            resp.resp_headers_len = 0
        if data is None:
            resp.body_len = 0
            return -1
        n = min(len(data), resp.body_cap)
        if resp.body_buf and n > 0:
            ctypes.memmove(resp.body_buf, data[:n], n)
        resp.body_len = n
        return n

    def _http_get(self, url, buf, max_len, out_status):
        if not self.http_handler:
            return -1
        u = url.decode("latin1", "replace")
        code, data = self.http_handler(u)
        if out_status:
            out_status.contents.value = code
        if code != 200 or data is None:
            return -1
        n = min(len(data), max_len)
        if buf and n > 0:
            ctypes.memmove(buf, data[:n], n)
        return n

    def _audio_play_mem(self, buf, length):
        self.played_mem.append(bytes(ctypes.string_at(buf, length)))
        self.audio_playing = 1
        return 0

    def _audio_set_sink(self, rate_hz, poll_fn, ctx):
        self.sink_rate = int(rate_hz)
        self.sink_poll = poll_fn if bool(poll_fn) else None
        self.sink_ctx = ctx
        self.sink_set_calls.append(int(rate_hz))
        return 0

    def _audio_pull_pcm(self, dst, frames):
        import math
        if not self.audio_playing or not dst or frames <= 0:
            return 0
        self.pull_calls += 1
        sr = self.sink_rate or 44100
        out = (ctypes.c_int16 * (frames * 2))()
        for i in range(frames):
            v = int(12000.0 * math.sin(2.0 * math.pi * 1000.0 * self.pull_phase / sr))
            out[i * 2] = v
            out[i * 2 + 1] = v
            self.pull_phase += 1
        ctypes.memmove(dst, out, frames * 4)
        return frames

    def _audio_ctl(self, cmd, arg1, arg2):
        if cmd == 0:  # STOP
            self.audio_playing = 0
            self.audio_hkav_active = 0
            return 0
        if cmd == 1:  # PAUSE
            if arg1 == 2:
                self.audio_playing = 2 if self.audio_playing == 1 else (1 if self.audio_playing == 2 else 0)
            elif arg1 == 1:
                self.audio_playing = 2 if self.audio_playing == 1 else self.audio_playing
            else:
                self.audio_playing = 1 if self.audio_playing == 2 else self.audio_playing
            return self.audio_playing
        if cmd == 2:  # GET_STATUS
            if arg1 == 0:
                return self.audio_playing
            if arg1 == 1:
                return 12000 if self.audio_playing else 0
            if arg1 == 2:
                return 180
            if arg1 == 3:
                rate_h = (self.sink_rate or 44100) // 100
                fl = 1
                if self.sink_rate: fl |= 2
                if self.audio_muted: fl |= 4
                if self.audio_hkav_active: fl |= 8
                fl |= (self.audio_vol & 0xFF) << 8
                fl |= (rate_h & 0xFFFF) << 16
                return fl
            return 0
        if cmd == 3:  # SET_VOL
            if arg1 == 0x100:
                self.audio_muted ^= 1
            else:
                self.audio_vol = min(31, int(arg1))
            return self.audio_vol
        if cmd == 4:  # STREAM_HKAV
            if not arg2:
                return -1
            req = ctypes.cast(arg2, ctypes.POINTER(HackAudioStreamReq)).contents
            u = req.url.decode("latin1", "replace") if req.url else ""
            t = req.title.decode("latin1", "replace") if req.title else ""
            self.stream_reqs.append((u, t))
            self.audio_hkav_active = 1
            self.audio_playing = 1
            return 0
        if cmd == 5:  # GET_BARN_HOST
            if not arg2 or arg1 < 4 or not self.barn_host:
                return 0
            raw = self.barn_host.encode("latin1")[:arg1 - 1] + b"\x00"
            ctypes.memmove(arg2, raw, len(raw))
            return len(raw) - 1
        if cmd == 6:  # GET_META
            if not arg2 or arg1 < 1:
                return 0
            raw = self.audio_meta.encode("latin1")[:arg1 - 1] + b"\x00"
            ctypes.memmove(arg2, raw, len(raw))
            return len(raw) - 1
        return -1

    def _next_tick(self):
        self.ticks += 20
        return self.ticks

    def _rtc_get(self, out):
        out.contents.year = 2026
        out.contents.month = 12
        out.contents.day = 27

    def _scr_info(self, w, h, bpp):
        if w: w.contents.value = 1024
        if h: h.contents.value = 768
        if bpp: bpp.contents.value = 32

    def _alloc(self, sz):
        p = _crt.malloc(max(1, sz))
        if p:
            self.allocs[p] = sz
        return p

    def _free(self, p):
        if p and p in self.allocs:
            del self.allocs[p]
            _crt.free(p)

    def _realloc(self, p, sz):
        if not p:
            return self._alloc(sz)
        if p in self.allocs:
            del self.allocs[p]
        np = _crt.realloc(p, max(1, sz))
        if np:
            self.allocs[np] = sz
        return np

    def _mem_stats(self, used, free_b):
        u = sum(self.allocs.values())
        if used: used.contents.value = u
        if free_b: free_b.contents.value = max(0, 64 * 1024 * 1024 - u)

    def _draw_str(self, x, y, s, fg):
        if s:
            self.strings.append(s.decode("latin1", "replace"))

    def _blit(self, dx, dy, w, h, src):
        self.blits.append((dx, dy, w, h))
        if src and w > 0 and h > 0:
            n = int(w) * int(h)
            arr = (ctypes.c_uint32 * n).from_address(src)
            for i in range(0, n, 1):
                px = arr[i]
                if px == 0xFF000000:
                    self.blit_transparent_black_hits += 1
                elif px == 0x00000000:
                    self.blit_opaque_black_hits += 1
                else:
                    r, g, b = (px >> 16) & 0xFF, (px >> 8) & 0xFF, px & 0xFF
                    if r == g == b and 0 < r < 255:
                        self.blit_aa_gray_hits += 1

    def _term_print(self, s, col):
        if s is not None:
            self.term.append(s.decode("latin1", "replace"))

    def _fs_read(self, name, buf, max_len):
        k = name.decode("latin1")
        data = self.vfs.get(k)
        if data is None:
            return -1
        n = min(len(data), max_len)
        ctypes.memmove(buf, bytes(data[:n]), n)
        return n

    def _fs_write(self, name, buf, length):
        k = name.decode("latin1")
        raw = ctypes.string_at(buf, length)
        self.vfs[k] = bytearray(raw)
        return length

    def _fs_delete(self, name):
        k = name.decode("latin1")
        if k in self.vfs:
            del self.vfs[k]
            return 0
        return -1

    def _fs_stat(self, name, out):
        k = name.decode("latin1")
        data = self.vfs.get(k)
        if data is None:
            return -1
        out.contents.size = len(data)
        out.contents.flags = 0
        out.contents.date = 0
        return 0

    def _fs_list(self, idx, out):
        keys = sorted(self.vfs.keys())
        if idx >= len(keys):
            return -1
        k = keys[idx]
        out.contents.name = k.encode("latin1")[:31]
        out.contents.size = len(self.vfs[k])
        out.contents.flags = 0
        out.contents.date = 0
        return 0

    def out_text(self):
        return "\n".join(self.term)


def make_tiny_png(w=4, h=3):
    def chunk(tag, data):
        c = tag + data
        return struct.pack(">I", len(data)) + c + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF)

    raw = b"".join(b"\x00" + (b"\x38\xbd\xf8" * w) for _ in range(h))
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw))
        + chunk(b"IEND", b"")
    )


def run_cli(dll_name, args, os_mock):
    path = os.path.join(DLL_DIR, dll_name)
    lib = ctypes.CDLL(path)
    fn = lib.app_main
    fn.argtypes = [ctypes.POINTER(HackABI), ctypes.c_int, ctypes.POINTER(ctypes.c_char_p)]
    fn.restype = ctypes.c_int
    arr = (ctypes.c_char_p * len(args))(*[a.encode("latin1") for a in args])
    return fn(ctypes.byref(os_mock.abi), len(args), arr)


def run_gui(dll_name, os_mock, w=540, h=420, after_init=None):
    path = os.path.join(DLL_DIR, dll_name)
    lib = ctypes.CDLL(path)
    fn = lib.app_init
    fn.argtypes = [ctypes.POINTER(HackABI), ctypes.POINTER(HackAppVTable), ctypes.c_uint32]
    fn.restype = ctypes.c_int
    vt = HackAppVTable()
    rc = fn(ctypes.byref(os_mock.abi), ctypes.byref(vt), 0)
    assert rc == 0, f"app_init returned {rc}"
    if vt.on_draw:
        vt.on_draw(0, 0, 0, w, h)
    if after_init:
        after_init(vt)
    if vt.on_close:
        vt.on_close(0)


def main():
    tests = []

    def test(name, fn):
        try:
            detail = fn()
            print(f"  [PASS] {name:10s} - {detail}")
            tests.append((name, True))
        except Exception as exc:
            print(f"  [FAIL] {name:10s} - {exc}")
            tests.append((name, False))

    def t_lua():
        m = MockOS()
        rc = run_cli("lua.dll", ["lua", "-e", "print(6*7)"], m)
        assert rc == 0 and "42" in m.out_text(), f"rc={rc} out={m.out_text()!r}"
        return f"rc=0, output={m.term}"

    def t_bc():
        m = MockOS()
        rc = run_cli("bc.dll", ["bc", "2+3*4"], m)
        assert rc == 0 and "14" in m.out_text(), f"rc={rc} out={m.out_text()!r}"
        return f"rc=0, output={m.term}"

    def t_grep():
        m = MockOS()
        m.vfs["hello.txt"] = bytearray(b"alpha\nhackos 95\nomega\n")
        rc = run_cli("grep.dll", ["grep", "hackos", "hello.txt"], m)
        assert rc == 0 and "hackos 95" in m.out_text(), f"rc={rc} out={m.out_text()!r}"
        return f"rc=0, output={m.term}"

    def t_diff():
        m = MockOS()
        m.vfs["a.txt"] = bytearray(b"line1\nold\nline3\n")
        m.vfs["b.txt"] = bytearray(b"line1\nnew\nline3\n")
        rc = run_cli("diff.dll", ["diff", "a.txt", "b.txt"], m)
        out = m.out_text()
        assert "-" in out and "+" in out and "old" in out and "new" in out, f"rc={rc} out={out!r}"
        return f"rc={rc}, hunk emitted ({len(m.term)} lines)"

    def t_xxd():
        m = MockOS()
        m.vfs["bin.dat"] = bytearray(b"HackOS!")
        rc = run_cli("xxd.dll", ["xxd", "bin.dat"], m)
        out = m.out_text()
        assert rc == 0 and "4861" in out and "HackOS!" in out, f"rc={rc} out={out!r}"
        return f"rc=0, hex={out.strip()!r}"

    def t_unzip():
        m = MockOS()
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("note.txt", "unzip-ok")
        m.vfs["arc.zip"] = bytearray(buf.getvalue())
        rc = run_cli("unzip.dll", ["unzip", "arc.zip"], m)
        assert rc == 0 and bytes(m.vfs.get("note.txt", b"")) == b"unzip-ok", f"rc={rc} vfs={list(m.vfs)} out={m.out_text()!r}"
        return f"rc=0, extracted note.txt=8 B"

    def t_sqlite():
        m = MockOS()
        sql = "CREATE TABLE t(x); INSERT INTO t VALUES(99); SELECT x FROM t;"
        rc = run_cli("sqlite.dll", ["sqlite", ":memory:", sql], m)
        assert rc == 0 and "99" in m.out_text(), f"rc={rc} out={m.out_text()!r}"
        return f"rc=0, output={m.term}"

    def t_tcc():
        m = MockOS()
        rc = run_cli("tcc.dll", ["tcc", "-v"], m)
        assert "0.9.27" in m.out_text(), f"rc={rc} out={m.out_text()!r}"
        m2 = MockOS()
        m2.vfs["hi.c"] = bytearray(b"int add(int a,int b){return a+b;}\n")
        rc2 = run_cli("tcc.dll", ["tcc", "-c", "hi.c", "-o", "hi.o"], m2)
        assert rc2 == 0 and "hi.o" in m2.vfs and len(m2.vfs["hi.o"]) > 100, f"rc2={rc2} vfs={list(m2.vfs)} out={m2.out_text()!r}"
        return f"tcc -v OK, hi.o={len(m2.vfs['hi.o'])} B"

    def t_imgview():
        m = MockOS()
        m.vfs["test.png"] = bytearray(make_tiny_png(4, 3))
        m.vfs["imgview.rom"] = bytearray(b"test.png")
        run_gui("imgview.dll", m, 540, 410)
        assert m.blits, f"expected gfx_blit_argb call, strings={m.strings}"
        return f"decoded & blitted {m.blits[-1]}"

    def t_nes():
        m = MockOS()
        run_gui("nes.dll", m, 524, 530)
        assert m.rects > 0, "expected draw calls"
        return f"init/draw/close OK ({m.rects} rects, leaked={len(m.allocs)})"

    def t_chess():
        m = MockOS()
        def play_e2_e4(vt):
            # Board geometry for 440x420: hdr=28, foot=22, avail_w=416, avail_h=354 -> sq=44, bsz=352, ox=44, oy=37
            ox, oy, sq = 44, 37, 44
            vt.on_click(0, ox + 4 * sq + 10, oy + 6 * sq + 10, 1)  # e2
            vt.on_click(0, ox + 4 * sq + 10, oy + 4 * sq + 10, 1)  # e4
            vt.on_draw(0, 0, 0, 440, 420)  # trigger mcu-max AI reply
        run_gui("chess.dll", m, 440, 420, after_init=play_e2_e4)
        assert any("White to move" in s for s in m.strings), f"expected AI reply, strings={m.strings[-5:]}"
        return "e2-e4 played & mcu-max AI replied"

    def t_doom():
        m = MockOS()
        m.vfs["doom1.wad"] = bytearray(b"BAD!")
        lib = ctypes.CDLL(os.path.join(DLL_DIR, "doom.dll"))
        fn = lib.app_init
        fn.argtypes = [ctypes.POINTER(HackABI), ctypes.POINTER(HackAppVTable), ctypes.c_uint32]
        fn.restype = ctypes.c_int
        vt = HackAppVTable()
        rc = fn(ctypes.byref(m.abi), ctypes.byref(vt), 0)
        assert rc == 0, f"app_init returned {rc}"
        assert vt.on_poll and vt.on_wheel, "expected on_poll and on_wheel wired"
        vt.on_draw(0, 0, 0, 648, 454)
        for lbl in ("MENU", "SAVE", "LOAD", "RUN", "GAM", "PAUSE"):
            assert lbl in m.strings, f"missing toolbar btn {lbl}: {m.strings}"

        # 1) Verify HackOS KEY_ENTER (0x0A) launches WAD from browser
        vt.on_key(0, 0x0A, 0)
        vt.on_draw(0, 0, 0, 648, 454)
        assert any("Loading doom1.wad" in s for s in m.strings), f"Enter failed to launch WAD: {m.strings[-5:]}"

        # 2) Verify setjmp guard catches bad-WAD exit() cleanly without crashing
        vt.on_poll(0, m.ticks + 100)
        vt.on_draw(0, 0, 0, 648, 454)
        assert any("DOOM error" in s for s in m.strings), f"expected guarded error msg: {m.strings[-5:]}"

        # 3) Verify in-game KEY_ENTER (0x0A) -> DOOM KEY_ENTER (13) with timed key hold & release
        lib.map_key.argtypes = [ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint32)]
        lib.map_key.restype = ctypes.c_ubyte
        lib.press_doom_key.argtypes = [ctypes.c_ubyte, ctypes.c_uint32]
        lib.press_doom_key.restype = None
        lib.DG_GetKey.argtypes = [ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_ubyte)]
        lib.DG_GetKey.restype = ctypes.c_int

        hold = ctypes.c_uint32(0)
        dk = lib.map_key(0x0A, ctypes.byref(hold))
        assert dk == 13 and hold.value == 70, f"expected KEY_ENTER(13, 70ms), got ({dk}, {hold.value})"
        dk_cr = lib.map_key(0x0D, ctypes.byref(hold))
        assert dk_cr == 13, f"expected CR->13, got {dk_cr}"

        lib.press_doom_key(dk, hold.value)
        pressed = ctypes.c_int(-1)
        out_k = ctypes.c_ubyte(0)
        assert lib.DG_GetKey(ctypes.byref(pressed), ctypes.byref(out_k)) == 1
        assert pressed.value == 1 and out_k.value == 13, f"expected down(13), got ({pressed.value}, {out_k.value})"

        # At +40 ms key must still be held; at +100 ms key must be released
        vt.on_poll(0, m.ticks + 40)
        assert lib.DG_GetKey(ctypes.byref(pressed), ctypes.byref(out_k)) == 0, "key released too early!"
        vt.on_poll(0, m.ticks + 100)
        assert lib.DG_GetKey(ctypes.byref(pressed), ctypes.byref(out_k)) == 1
        assert pressed.value == 0 and out_k.value == 13, f"expected up(13), got ({pressed.value}, {out_k.value})"

        vt.on_close(0)
        return f"v1.1.0 Enter(0x0A->13), hold/release, bad-WAD guard, toolbar OK (leaked={len(m.allocs)})"

    def t_life95():
        m = MockOS()
        run_gui("life95.dll", m, 480, 360)
        assert m.rects > 0, "expected draw calls"
        return f"init/draw/close OK ({m.rects} rects)"

    def t_peanutgb():
        m = MockOS()
        run_gui("peanutgb.dll", m, 544, 432)
        assert m.rects > 0, "expected draw calls"
        return f"init/draw/close OK ({m.rects} rects, leaked={len(m.allocs)})"

    def t_btprobe():
        m = MockOS()
        lib = ctypes.CDLL(os.path.join(DLL_DIR, "btprobe.dll"))
        fn = lib.app_init
        fn.argtypes = [ctypes.POINTER(HackABI), ctypes.POINTER(HackAppVTable), ctypes.c_uint32]
        fn.restype = ctypes.c_int
        vt = HackAppVTable()
        rc = fn(ctypes.byref(m.abi), ctypes.byref(vt), 0)
        assert rc == 0, f"app_init returned {rc}"
        vt.on_draw(0, 0, 0, 620, 460)

        # 1) Verify initial hardware card rendered 0A12:0001 and BT 4.0 / SSP:Y / EDR:Y
        joined = "\n".join(m.strings)
        assert "0A12:0001" in joined, f"missing USB ID in draw: {m.strings}"
        assert "BT 4.0" in joined and "SSP:Y" in joined and "EDR:Y" in joined, f"missing HCI info: {m.strings}"

        # 2) Press 'w' (Watch) -> detects hotplugged BT dongle on P1
        vt.on_key(0, ord("w"), 0)
        m.ticks += 300
        vt.on_poll(0, m.ticks)
        m.strings.clear()
        vt.on_draw(0, 0, 0, 620, 460)
        joined = "\n".join(m.strings)
        assert "EHCI 8086:265C" in joined and "U0 8086:2658" in joined, f"missing EHCI/UHCI rows: {m.strings}"
        assert "*NEW*" in joined and "fr=" in joined, f"missing hotplug *NEW*/fr=: {m.strings}"

        # 3) Start BT scan via Space key, pump on_poll for Inquiry + EIR + RNR
        vt.on_key(0, ord(" "), 0)
        for _ in range(14):
            vt.on_poll(0, m.ticks)
            m.ticks += 20
        m.strings.clear()
        vt.on_draw(0, 0, 0, 620, 460)
        joined = "\n".join(m.strings)
        assert "JBL Flip 6" in joined and "[A2DP]" in joined and "-54" in joined, f"missing EIR speaker: {m.strings}"
        assert "Sony WH-1000XM5" in joined and "-67" in joined, f"missing RNR device: {m.strings}"

        # 4) Connect selected speaker (JBL Flip 6) via Enter -> SSP + L2CAP + AVDTP LIVE + bt_keys.cfg
        vt.on_key(0, 0x0A, 0)
        for _ in range(24):
            vt.on_poll(0, m.ticks)
            m.ticks += 20
        m.strings.clear()
        vt.on_draw(0, 0, 0, 620, 460)
        joined = "\n".join(m.strings)
        assert "A2DP LIVE" in joined and "44.1kHz" in joined, f"A2DP did not reach LIVE: {m.strings}"
        assert "bt_keys.cfg" in m.vfs, "bt_keys.cfg bonding key not saved"

        # 5) Verify Milestone 3 auto-registered audio sink & streams system PCM -> SBC!
        assert m.sink_rate == 44100 and m.sink_poll is not None, \
            f"expected auto-registered sink 44100, got rate={m.sink_rate} calls={m.sink_set_calls}"
        m.audio_playing = 1
        for _ in range(12):
            m.ticks += 20
            m.sink_poll(m.sink_ctx, m.ticks)
        assert m.pull_calls > 0, "expected btprobe to pull system PCM via audio_pull_pcm"
        m.strings.clear()
        vt.on_draw(0, 0, 0, 620, 460)
        joined = "\n".join(m.strings)
        assert "[PLAYING]" in joined or "[SYS AUDIO]" in joined, f"missing sys audio badge: {m.strings}"

        dec_fn = lib.btprobe_test_decode_last_sbc
        dec_fn.argtypes = [ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_uint32)]
        dec_fn.restype = ctypes.c_int
        freq = ctypes.c_int(0)
        peak = ctypes.c_int(0)
        pkts = ctypes.c_uint32(0)
        drc = dec_fn(ctypes.byref(freq), ctypes.byref(peak), ctypes.byref(pkts))
        assert drc == 0, f"SysAudio SBC decode failed: rc={drc} pkts={pkts.value}"
        assert freq.value == 44100 and peak.value > 500 and pkts.value > 0, \
            f"bad SysAudio SBC output: freq={freq.value} peak={peak.value} pkts={pkts.value}"

        # 6) Also toggle TestTone via 't', verify [TONE] and save btprobe.log
        vt.on_key(0, ord("t"), 0)
        for _ in range(6):
            m.ticks += 20
            vt.on_poll(0, m.ticks)
        m.strings.clear()
        vt.on_draw(0, 0, 0, 620, 460)
        joined = "\n".join(m.strings)
        assert "[TONE]" in joined and "pkts=" in joined, f"missing [TONE]/pkts=: {m.strings}"

        vt.on_key(0, ord("s"), 0)
        assert "btprobe.log" in m.vfs, "btprobe.log not written to VFS"
        log_txt = bytes(m.vfs["btprobe.log"]).decode("latin1", "replace")
        for needle in ("EHCI 8086:265C", "U0 8086:2658", "0A12:0001", "A2DP: LIVE", "44100Hz", "JBL Flip 6"):
            assert needle in log_txt, f"missing {needle!r} in btprobe.log"

        vt.on_close(0)
        assert m.sink_rate == 0, f"expected sink unregistered on close, got {m.sink_rate}"
        assert len(m.allocs) == 0, f"leaked {len(m.allocs)} alloc(s)"
        return f"SysAudio+A2DP+SBC OK ({freq.value}Hz pulls={m.pull_calls} peak={peak.value} pkts={pkts.value} leaked=0)"

    def t_spotify():
        import base64
        m = MockOS()
        m.barn_host = "192.168.1.50:8095"
        m.sink_rate = 44100  # Simulate BT A2DP sink active

        # Real valid 4x4 green baseline JPEG (fallback to minimal valid JPEG if PIL absent)
        try:
            from PIL import Image
            jb = io.BytesIO()
            Image.new("RGB", (4, 4), (29, 185, 84)).save(jb, format="JPEG", quality=80, progressive=False)
            tiny_jpg = jb.getvalue()
        except Exception:
            tiny_jpg = bytes.fromhex(
                "ffd8ffe000104a46494600010100000100010000ffdb00430008060607060508070707"
                "0909080a0c140d0c0b0b0c1912130f141d1a1f1e1d1a1c1c20242e2720222c231c1c28"
                "37292c30313434341f27393d38323c2e333432ffc0000b080001000101011100ffc400"
                "1f0000010501010101010100000000000000000102030405060708090a0bffc400b510"
                "0002010303020403050504040000017d01020300041105122131410613516107227114"
                "328191a1082342b1c11552d1f02433627282090a161718191a25262728292a34353637"
                "38393a434445464748494a535455565758595a636465666768696a737475767778797a"
                "838485868788898a92939495969798999aa2a3a4a5a6a7a8a9aab2b3b4b5b6b7b8b9ba"
                "c2c3c4c5c6c7c8c9cad2d3d4d5d6d7d8d9dae1e2e3e4e5e6e7e8e9eaf1f2f3f4f5f6f7"
                "f8f9faffda0008010100003f00fb28a00280ff00ffd9"
            )
        fake_mp3 = b"ID3\x03\x00\x00\x00\x00\x00\x00" + b"\xff\xfb\x90\x00" * 64

        def router(url):
            if url.endswith("/spotify/ping"):
                return 200, b"SPOTIFY_BRIDGE OK v1 oauth=0 librespot=1 ytdlp=1 local_tracks=1 connect_state=playing\n"
            if url.endswith("/spotify/playlists"):
                return 200, (
                    b"librespot:live\tSpotify Connect\t0\tconnect\n"
                    b"local:all\tLocal Music\t1\tlocal\n"
                    b"mix:synthwave\tSynthwave Mix\t1\tmix\n"
                )
            if "/spotify/playlist?id=" in url or "/spotify/search?q=" in url:
                return 200, b"t001\tMidnight City\tM83\tHurry Up\t243\ta001\n"
            if "/spotify/art?id=a001" in url:
                return 200, tiny_jpg
            if "/spotify/chunk?id=t001" in url:
                pkt = struct.pack("<II", len(fake_mp3), len(fake_mp3)) + fake_mp3
                return 200, pkt
            if url.endswith("/spotify/now"):
                return 200, b"playing\tStarboy\tThe Weeknd\tStarboy\t230\ta001\n"
            return 404, b"Not found\n"

        m.http_handler = router
        lib = ctypes.CDLL(os.path.join(DLL_DIR, "spotify.dll"))
        fn = lib.app_init
        fn.argtypes = [ctypes.POINTER(HackABI), ctypes.POINTER(HackAppVTable), ctypes.c_uint32]
        fn.restype = ctypes.c_int
        vt = HackAppVTable()
        rc = fn(ctypes.byref(m.abi), ctypes.byref(vt), 0)
        assert rc == 0, f"spotify app_init returned {rc}"

        vt.on_draw(0, 0, 0, 720, 480)
        joined = "\n".join(m.strings)
        assert "SPOTIFY 95" in joined and "Midnight City" in joined and "BT 44k" in joined, \
            f"missing UI strings: {m.strings}"

        # Play selected track via Enter -> art JPEG decoded & blitted + MP3 played via audio_play_mem
        vt.on_key(0, 0x0A, 0)
        assert len(m.played_mem) == 1 and m.played_mem[0] == fake_mp3, "expected fake_mp3 in audio_play_mem"
        m.blits.clear()
        vt.on_draw(0, 0, 0, 720, 480)
        assert len(m.blits) > 0, "expected album art blit via gfx_blit_argb_scaled"

        # Volume + Mute controls
        vt.on_key(0, ord("+"), 0)
        assert m.audio_vol == 26, f"expected vol=26, got {m.audio_vol}"
        vt.on_key(0, ord("m"), 0)
        assert m.audio_muted == 1, "expected muted=1"

        # Switch to Spotify Connect live stream (click [Connect] button) & poll meta update
        vt.on_click(0, 560, 18, 1)
        assert any("/spotify/live" in u for u, _ in m.stream_reqs), f"missing /spotify/live stream req: {m.stream_reqs}"
        m.audio_meta = "Blinding Lights\tThe Weeknd\tAfter Hours\t200"
        m.ticks += 400
        vt.on_poll(0, m.ticks)
        m.strings.clear()
        vt.on_draw(0, 0, 0, 720, 480)
        assert "Blinding Lights" in "\n".join(m.strings), f"meta did not update: {m.strings}"

        vt.on_close(0)
        assert len(m.allocs) == 0, f"leaked {len(m.allocs)} alloc(s)"
        return f"art+chunk+connect OK (blits={len(m.blits)} mp3={len(fake_mp3)}B leaked=0)"

    def t_netsurf():
        import gzip
        m = MockOS()
        fetched_urls = []
        tiny_png = make_tiny_png(4, 3)
        page_html = (
            b"<!DOCTYPE html><html><head><title>HackOS Gzip Test</title>"
            b"<link rel=\"stylesheet\" href=\"http://example.test/style.css\">"
            b"</head><body><h1>Hello NetSurf 3.11</h1>"
            b"<p><a href=\"http://example.test/page2\">Go Page 2</a></p>"
            b"<img src=\"http://example.test/logo.png\" width=\"4\" height=\"3\">"
            b"</body></html>"
        )
        page_gz = gzip.compress(page_html)
        style_css = b"body{background:#102030;color:#ffffff;} h1{color:#38bdf8;}"
        redir_html = b"<html><body><a href=\"http://example.test/\">here</a></body></html>"
        js_page_html = (
            b"<!DOCTYPE html><html><head><title>JS Init</title>"
            b"<script src=\"http://example.test/app.js\"></script>"
            b"</head><body>"
            b"<p id=\"msg\">before</p>"
            b"<div id=\"dyn\"></div>"
            b"<button id=\"btn\" onclick=\"document.title='JS Click Title'\">Click</button>"
            b"<script>"
            b"document.write('<p id=\"wr\">Written OK</p>');"
            b"document.getElementById('msg').textContent = 'JS OK';"
            b"document.getElementById('dyn').innerHTML = '<span>HTML OK</span>';"
            b"console.log('hi from duktape');"
            b"setTimeout(function(){ document.title = 'JS Timer Title'; }, 100);"
            b"</script>"
            b"</body></html>"
        )
        hang_html = (
            b"<!DOCTYPE html><html><head><title>Hang Guard</title></head>"
            b"<body><p>Before loop</p><script>while(true){}</script><p>After</p></body></html>"
        )
        app_js = b"window.__extLoaded = true; document.title = 'JS External Title';"

        def router(url):
            fetched_urls.append(url)
            if url == "http://google.test/":
                return 301, redir_html, "text/html", "HTTP/1.1 301 Moved Permanently\r\nLocation: http://example.test/\r\nContent-Type: text/html\r\n"
            if url == "http://example.test/":
                hdrs = (
                    "HTTP/1.1 200 OK\r\n"
                    "Content-Type: text/html; charset=ISO-8859-1\r\n"
                    "Content-Encoding: gzip\r\n"
                    f"Content-Length: {len(page_gz)}\r\n"
                )
                return 200, page_gz, "text/html; charset=ISO-8859-1", hdrs
            if url == "http://example.test/style.css":
                return 200, style_css, ""
            if url == "http://example.test/logo.png":
                return 200, tiny_png, "image/png"
            if url == "http://example.test/js.html":
                return 200, js_page_html, "text/html"
            if url == "http://example.test/hang.html":
                return 200, hang_html, "text/html"
            if url == "http://example.test/app.js":
                return 200, app_js, "application/javascript"
            return 404, b"Not found", "text/plain"

        m.http_handler = router
        lib = ctypes.CDLL(os.path.join(DLL_DIR, "netsurf.dll"))
        fn = lib.app_init
        fn.argtypes = [ctypes.POINTER(HackABI), ctypes.POINTER(HackAppVTable), ctypes.c_uint32]
        fn.restype = ctypes.c_int

        # Pass 1: init -> about:welcome -> draw with non-zero window client offset (120, 90)
        vt = HackAppVTable()
        rc = fn(ctypes.byref(m.abi), ctypes.byref(vt), 0)
        assert rc == 0, f"netsurf app_init returned {rc}"
        for _ in range(4):
            m.ticks += 50
            vt.on_poll(0, m.ticks)
        m.btns.clear()
        m.blit_transparent_black_hits = 0
        m.blit_opaque_black_hits = 0
        vt.on_draw(0, 120, 90, 760, 520)
        assert m.blits, "expected initial about:welcome blit"

        # Verify all toolbar buttons use client-relative coords inside (0..760, 0..32)
        # and tab-bar '+' button sits inside (0..760, 32..56)
        btn_labels = {b[4] for b in m.btns}
        for lbl in ("<", ">", "R", "X", "H", "*", "B", "Go", "JS", "+"):
            assert lbl in btn_labels, f"missing toolbar/tab btn {lbl!r}: {m.btns}"
        for x, y, w, h, lbl, fl in m.btns:
            max_y = 56 if lbl == "+" else 32
            assert 0 <= x and x + w <= 760 and 0 <= y and y + h <= max_y, \
                f"toolbar btn {lbl!r} out of client-relative bounds: {(x, y, w, h)}"

        # Verify pure black (#000000) is NOT emitted as 0xFF000000 transparent sentinel
        assert m.blit_transparent_black_hits == 0, \
            f"saw {m.blit_transparent_black_hits} 0xFF000000 transparent-black pixels!"

        # Click URL bar, backspace existing URL, type http://google.test/ + Enter
        vt.on_click(0, 200, 14, 1)
        for _ in range(24):
            vt.on_key(0, 0x08, 0)
        for ch in "http://google.test/":
            vt.on_key(0, ord(ch), 0)
        vt.on_key(0, 0x0A, 0)
        for _ in range(25):
            m.ticks += 50
            vt.on_poll(0, m.ticks)
        m.blits.clear()
        vt.on_draw(0, 0, 0, 760, 520)

        assert "http://google.test/" in fetched_urls, f"missing initial redirect fetch: {fetched_urls}"
        assert "http://example.test/" in fetched_urls, f"301 redirect not followed: {fetched_urls}"
        assert "http://example.test/style.css" in fetched_urls, f"missing CSS fetch: {fetched_urls}"
        assert "http://example.test/logo.png" in fetched_urls, f"missing PNG subresource fetch: {fetched_urls}"
        assert len(m.progress_events) == 0, f"unexpected modal progress toast on async v3 path: {m.progress_events}"
        assert len(m.async_jobs) == 0, f"leaked async jobs after navigation: {m.async_jobs}"
        assert "/ns_hist.txt" not in m.vfs, "history should be buffered in RAM until close"
        assert m.blits, "expected viewport blit after navigation"
        assert any("HackOS Gzip Test" in t for t in m.win_titles), f"gzip HTML title not parsed: {m.win_titles}"

        # Pass 2: navigate to JS test page (external script + inline DOM + console + setTimeout)
        m.win_titles.clear()
        m.blit_transparent_black_hits = 0
        m.blit_opaque_black_hits = 0
        vt.on_click(0, 200, 14, 1)
        for _ in range(32):
            vt.on_key(0, 0x08, 0)
        for ch in "http://example.test/js.html":
            vt.on_key(0, ord(ch), 0)
        vt.on_key(0, 0x0A, 0)
        for _ in range(15):
            m.ticks += 30
            vt.on_poll(0, m.ticks)
        vt.on_draw(0, 0, 0, 760, 520)

        assert m.blit_transparent_black_hits == 0, \
            f"saw {m.blit_transparent_black_hits} 0xFF000000 transparent-black pixels on JS page!"
        assert m.blit_opaque_black_hits > 0, \
            "expected opaque black (0x00000000) pixels on default-styled HTML JS page!"

        # Verify TrueType anti-aliased intermediate gray pixels exist on rendered text
        aa_pixels = m.blit_aa_gray_hits
        assert aa_pixels > 0, "expected anti-aliased TrueType gray pixels (aa_pixels > 0)!"

        # Verify JS setTimeout, console.log, multi-tab (Ctrl+T/W), zoom (Ctrl+=/0)
        assert "http://example.test/app.js" in fetched_urls, f"external JS not fetched: {fetched_urls}"
        lib.hackos_js_last_console.restype = ctypes.c_char_p
        last_con = (lib.hackos_js_last_console() or b"").decode("latin1", "replace")
        assert "hi from duktape" in last_con, f"expected console.log from Duktape, got {last_con!r}"
        assert any("JS Timer Title" in t for t in m.win_titles), f"setTimeout did not update title: {m.win_titles}"

        # Infinite-loop JS timeout guard test (must abort cleanly within ~5s)
        import time as _time
        t0 = _time.monotonic()
        vt.on_click(0, 220, 14, 1)
        for _ in range(40):
            vt.on_key(0, 0x08, 0)
        for ch in "http://example.test/hang.html":
            vt.on_key(0, ord(ch), 0)
        vt.on_key(0, 0x0A, 0)
        for _ in range(10):
            m.ticks += 50
            vt.on_poll(0, m.ticks)
        elapsed = _time.monotonic() - t0
        assert elapsed < 5.0, f"JS infinite loop took too long: {elapsed:.2f}s"

        # Multi-tab + zoom + tab-close during pending JS relayout (UAF regression test)
        vt.on_key(0, ord('t'), 2)  # Ctrl+T new tab
        vt.on_click(0, 220, 14, 1)
        for _ in range(40):
            vt.on_key(0, 0x08, 0)
        for ch in "http://example.test/js.html":
            vt.on_key(0, ord(ch), 0)
        vt.on_key(0, 0x0A, 0)
        for _ in range(4):
            m.ticks += 20
            vt.on_poll(0, m.ticks)
        vt.on_key(0, ord('='), 2)  # Ctrl+= zoom in
        vt.on_key(0, ord('0'), 2)  # Ctrl+0 reset zoom
        vt.on_key(0, ord('w'), 2)  # Ctrl+W close tab while JS relayout/timer may be pending
        m.ticks += 50
        vt.on_poll(0, m.ticks)
        vt.on_draw(0, 0, 0, 760, 520)

        # Bookmarks / History heap-allocated data URLs + deferred history flush check
        assert "/ns_hist.txt" not in m.vfs, "history should stay buffered in RAM mid-session"
        vt.on_click(0, 220, 14, 1)
        for _ in range(40):
            vt.on_key(0, 0x08, 0)
        for ch in "about:history":
            vt.on_key(0, ord(ch), 0)
        vt.on_key(0, 0x0A, 0)
        vt.on_draw(0, 0, 0, 760, 520)
        vt.on_key(0, ord('b'), 2)  # Ctrl+B -> about:bookmarks
        vt.on_draw(0, 0, 0, 760, 520)

        # Hover (BTN_MOVE=16), scroll, and clean close
        vt.on_click(0, 40, 120, 16)
        vt.on_wheel(0, -1)
        vt.on_close(0)
        assert "/ns_hist.txt" in m.vfs and b"example.test" in bytes(m.vfs["/ns_hist.txt"]), \
            f"history not flushed on close: {m.vfs.get('/ns_hist.txt')!r}"
        assert len(m.async_jobs) == 0, f"leaked async jobs on close: {m.async_jobs}"

        # Clean close & relaunch verification in a fresh subprocess (matches HackOS Ring-3 fresh image load)
        import subprocess
        hist_bytes = bytes(m.vfs["/ns_hist.txt"])
        relaunch_code = (
            "import ctypes, os, sys; "
            f"sys.path.insert(0, {os.path.dirname(os.path.abspath(__file__))!r}); "
            "import test_packages_host as t; "
            "m2 = t.MockOS(); "
            f"m2.vfs['/ns_hist.txt'] = bytearray({hist_bytes!r}); "
            "lib2 = ctypes.CDLL(os.path.join(t.DLL_DIR, 'netsurf.dll')); "
            "fn2 = lib2.app_init; "
            "fn2.argtypes = [ctypes.POINTER(t.HackABI), ctypes.POINTER(t.HackAppVTable), ctypes.c_uint32]; "
            "fn2.restype = ctypes.c_int; "
            "vt2 = t.HackAppVTable(); "
            "rc2 = fn2(ctypes.byref(m2.abi), ctypes.byref(vt2), 0); "
            "assert rc2 == 0, f'relaunch app_init returned {rc2}'; "
            "m2.ticks += 50; vt2.on_poll(0, m2.ticks); vt2.on_draw(0, 0, 0, 760, 520); "
            "vt2.on_click(0, 220, 14, 1); "
            "[vt2.on_key(0, 0x08, 0) for _ in range(40)]; "
            "[vt2.on_key(0, ord(ch), 0) for ch in 'about:history']; "
            "vt2.on_key(0, 0x0A, 0); "
            "m2.ticks += 50; vt2.on_poll(0, m2.ticks); vt2.on_draw(0, 0, 0, 760, 520); "
            "assert len(m2.blits) > 0, 'expected blit on relaunch'; "
            "vt2.on_close(0); "
            "assert len(m2.async_jobs) == 0, f'leaked async jobs on relaunch close: {m2.async_jobs}'"
        )
        rr = subprocess.run([sys.executable, "-c", relaunch_code], capture_output=True, text=True)
        assert rr.returncode == 0, f"relaunch subprocess failed (rc={rr.returncode}): {rr.stderr or rr.stdout}"
        return f"TTF(aa={aa_pixels})+Timeout({elapsed:.2f}s)+Tabs+UAF+Reopen+Hist+JS+301+gzip+CSS+PNG OK (urls={len(fetched_urls)} title={m.win_titles[-1]!r} leaked={len(m.allocs)})"

    print(f"Testing HackOS host DLLs in {DLL_DIR}...")
    for name, fn in [
        ("lua", t_lua),
        ("bc", t_bc),
        ("grep", t_grep),
        ("diff", t_diff),
        ("xxd", t_xxd),
        ("unzip", t_unzip),
        ("sqlite", t_sqlite),
        ("tcc", t_tcc),
        ("imgview", t_imgview),
        ("nes", t_nes),
        ("chess", t_chess),
        ("doom", t_doom),
        ("life95", t_life95),
        ("peanutgb", t_peanutgb),
        ("btprobe", t_btprobe),
        ("spotify", t_spotify),
        ("netsurf", t_netsurf),
    ]:
        test(name, fn)

    passed = sum(1 for _, ok in tests if ok)
    print(f"\nResult: {passed}/{len(tests)} packages passed host runtime verification.")
    if passed != len(tests):
        sys.exit(1)


if __name__ == "__main__":
    main()
