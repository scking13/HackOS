# HackOS `HackABI v2` Contract for NetSurf 3.11 Package

This document is the shared contract between the HackOS kernel (`v0.20.0`) and the `packages/netsurf/` port.

## 1. Ownership Boundary
- **NetSurf Agent owns:**
  - `packages/netsurf/**`
  - `tools/build_repo.py` (pre-build / codegen hooks for NetSurf if needed)
  - `.github/workflows/publish-repo.yml` (installing `perl`, `gperf`, `flex`, `bison`, etc. if needed for CI builds)
  - Registering NetSurf smoke tests in `tools/test_packages_host.py` (without breaking the existing 16 C packages)
- **Kernel Agent owns:**
  - `src/kernel/**`, `src/boot/**`, `build.ps1`, `sdk/**` (already updated for `HackABI v2`).
- **Do NOT edit `src/kernel/` or `build.ps1`.**

## 2. Package & Ring-3 Memory Limits (v0.20.0)
- **Download / `.hpk` staging:** up to **8 MB** (`PKG_DL_MAX = 0x00800000`, dynamically allocated via `vmm_kalloc`).
- **Ring-3 ELF32 virtual window:** `0x40000000 .. 0x40FFFFFF` (**16 MB** image space).
- **Per-process demand-paged heap:** `0x41000000 .. 0x7FE00000` (backed by `abi->alloc/realloc/free`).
- **Auto-growing user stack:** `0x7FF00000 .. 0x7FFFEFF0` (1 MB max).
- **Read-only trampoline:** `0x7FFFF000` (`USER_RET_TRAMP = 0x7FFFFF00`).

## 3. `HackABI v2` (`sdk/hackos_abi.h`)
`HACK_ABI_VERSION = 2`, `HACK_ABI_COUNT = 60` (entries `0..42` unchanged from v1).

### New Entries `43..59`
| Idx | Signature | Notes |
| --- | --- | --- |
| 43 | `int (*fs_chdir)(const char *path)` | Returns `0` ok, `-1` err |
| 44 | `int (*fs_mkdir)(const char *path)` | Returns `0` ok, `-1` err |
| 45 | `int (*fs_getcwd)(char *buf, uint32_t max_len)` | Returns length or `-1` |
| 46 | `int (*fs_rmdir)(const char *path)` | Returns `0` ok, `-1` err |
| 47 | `int (*net_resolve)(const char *host, uint32_t *out_ip_be)` | DNS + dotted IPv4 |
| 48 | `int (*sock_connect)(uint32_t ip_be, uint32_t port)` | Multi-socket TCP (`fd 1..7`) or `-1` |
| 49 | `int (*sock_send)(int fd, const void *buf, uint32_t len)` | Bytes sent or `-1` |
| 50 | `int (*sock_recv)(int fd, void *buf, uint32_t max_len, uint32_t timeout_ms)` | Bytes recv, `0` EOF, `-1` err |
| 51 | `int (*sock_close)(int fd)` | Returns `0` ok |
| 52 | `int (*http_request)(const HackHttpReq *req, HackHttpResp *resp)` | Full GET/POST/HEAD, HTTP+TLS 1.3, redirects, headers, progress toast |
| 53 | `void (*progress_begin)(const char *title, const char *detail, uint32_t total)` | Opens shared floating transfer progress card |
| 54 | `void (*progress_update)(uint32_t current, uint32_t total, const char *detail)` | Updates bar (`total==0` = indeterminate shimmer) |
| 55 | `void (*progress_end)(void)` | Closes card |
| 56 | `void (*ui_draw_progress)(int x, int y, int w, int h, uint32_t cur, uint32_t total, const char *label)` | Inline themed progress bar widget |
| 57 | `void (*sched_yield)(void)` | Yield cooperative/preemptive timeslice |
| 58 | `void (*ui_set_cursor)(uint32_t cursor_id)` | `CURSOR_ARROW=0`, `CURSOR_HAND=1`, `CURSOR_IBEAM=2`, `CURSOR_WAIT=3` |
| 59 | `int (*key_is_down)(uint32_t scancode)` | Bit 8 (`0x100`) = E0 extended scancode |

### Mouse / Pointer Flags (`on_click(ctx, rx, ry, buttons)`)
- `BTN_LEFT = 1`, `BTN_RIGHT = 2`, `BTN_DRAG = 4`, `BTN_UP = 8`, `BTN_MOVE = 16`.
- Note: `on_click` receives hover (`BTN_MOVE`), drag (`BTN_LEFT | BTN_DRAG`), release (`BTN_LEFT | BTN_UP`), and right-click (`BTN_RIGHT`) so links, cursor changes (`CURSOR_HAND` / `CURSOR_IBEAM`), and text selection work natively.

### `HackHttpReq` / `HackHttpResp`
```c
typedef struct {
    const char *method;          /* "GET", "POST", "HEAD" (NULL -> "GET") */
    const char *url;             /* http:// or https:// */
    const char *req_headers;     /* optional extra "Key: Val\r\n" lines */
    const void *req_body;        /* optional request body */
    uint32_t    req_body_len;
    uint32_t    flags;           /* HTTP_F_NO_REDIRECT=1, HTTP_F_NO_PROGRESS=2 */
} HackHttpReq;

typedef struct {
    int         status;
    void       *body_buf;
    uint32_t    body_cap;
    uint32_t    body_len;
    char        content_type[64];
    char        location[256];
    char       *resp_headers_buf;
    uint32_t    resp_headers_cap;
    uint32_t    resp_headers_len;
} HackHttpResp;
```

## 4. POSIX Shims Ready in `sdk/hacklibc.c`
- `<dirent.h>`: `opendir`, `readdir`, `closedir`, `rewinddir`
- `<unistd.h>`: `chdir`, `getcwd`, `rmdir`
- `<sys/stat.h>`: `mkdir`
- `<sys/socket.h>`, `<netdb.h>`, `<arpa/inet.h>`: `socket`, `connect`, `send`, `recv`, `close` (handles socket fds `>= 100`), `gethostbyname`, `inet_aton`, `inet_addr`, `htons`, `ntohs`, `htonl`, `ntohl`

## 5. Expected Deliverable
- `packages/netsurf/pkg.json` (`"name": "netsurf"`, `"type": "gui"`, `"lang": "c"`, `"format": "elf32"`, `"def_w": 760, "def_h": 520`)
- Real upstream **NetSurf 3.11** (`netsurf-all-3.11.tar.gz`) with custom HackOS `gui_table` / `plotter_table` + `abi->http_request()` fetcher + `abi->progress_*` hook (optional `stb_image.h` fallback for PNG/JPEG if needed).
- Compiles cleanly on Windows host via `python tools/build_repo.py --host-test --only netsurf` and passes smoke test in `python tools/test_packages_host.py`.
- CI config in `.github/workflows/publish-repo.yml` updated to install any needed host codegen tools.
- When `build/repo/netsurf.hpk` exists (from 32-bit GCC / CI), `build.ps1` will bundle it at `/APPS/netsurf.hpk`.
