/*
 * HackOS 95 - HackABI v2 C SDK Header
 * Compatible with 32-bit cdecl compilers (i686-elf-gcc / gcc -m32 / clang).
 * Backward-compatible superset of HackABI v1 (entries 0..42 unchanged).
 */
#ifndef HACKOS_ABI_H
#define HACKOS_ABI_H

#include <stdint.h>

#define HACK_ABI_MAGIC   0x49424148u  /* "HABI" */
#define HACK_ABI_VERSION 2u
#define HACK_ABI_COUNT   60u

/* Mouse/button flags passed in HackAppVTable.on_click(..., buttons) */
#define BTN_LEFT         1u
#define BTN_RIGHT        2u
#define BTN_DRAG         4u
#define BTN_UP           8u
#define BTN_MOVE         16u

/* Cursor shapes for abi->ui_set_cursor(cursor_id) */
#define CURSOR_ARROW     0u
#define CURSOR_HAND      1u
#define CURSOR_IBEAM     2u
#define CURSOR_WAIT      3u

/* HackHttpReq / HackHttpResp for abi->http_request (entry 52) */
#define HTTP_F_NO_REDIRECT  1u
#define HTTP_F_NO_PROGRESS  2u

typedef struct {
    const char *method;             /* "GET", "POST", "HEAD" (NULL -> "GET") */
    const char *url;                /* http:// or https:// URL */
    const char *req_headers;        /* optional extra "Key: Val\r\n" lines */
    const void *req_body;           /* optional request body (POST/PUT) */
    uint32_t    req_body_len;
    uint32_t    flags;              /* HTTP_F_* */
} HackHttpReq;

typedef struct {
    int         status;             /* HTTP status code (e.g. 200, 404) */
    void       *body_buf;           /* caller-provided body buffer */
    uint32_t    body_cap;           /* capacity of body_buf */
    uint32_t    body_len;           /* actual bytes written into body_buf */
    char        content_type[64];   /* parsed Content-Type (NUL-terminated) */
    char        location[256];      /* parsed Location header if present */
    char       *resp_headers_buf;   /* optional raw response headers buffer */
    uint32_t    resp_headers_cap;
    uint32_t    resp_headers_len;
} HackHttpResp;

/* audio_ctl commands (HackABI entry 42) */
#define AUDIO_CTL_STOP          0u
#define AUDIO_CTL_PAUSE         1u
#define AUDIO_CTL_GET_STATUS    2u
#define AUDIO_CTL_SET_VOL       3u
#define AUDIO_CTL_STREAM_HKAV   4u
#define AUDIO_CTL_GET_BARN_HOST 5u
#define AUDIO_CTL_GET_META      6u

typedef void (*HackAudioPollFn)(void *ctx, uint32_t ticks_ms);

typedef struct {
    const char *url;
    const char *title;
} HackAudioStreamReq;

/* Theme color indices for abi->theme_color(idx) */
enum {
    THM_DESKTOP = 0,
    THM_GRID_BG,
    THM_DECK_BG,
    THM_FRAME,
    THM_BEVEL_HI,
    THM_BEVEL_MID_HI,
    THM_BEVEL_LO,
    THM_BEVEL_DK,
    THM_BTN_BG,
    THM_BTN_FG,
    THM_TITLE_ACT,
    THM_TITLE_ACT2,
    THM_TITLE_FG,
    THM_TITLE_INA,
    THM_TITLE_INA2,
    THM_TITLE_INA_FG,
    THM_MENU_BG,
    THM_MENU_FG,
    THM_MENU_HL_BG,
    THM_MENU_HL_FG,
    THM_ACCENT,
    THM_ACCENT2,
    THM_PANEL_BG,
    THM_PANEL_FG,
    THM_CELL_BG,
    THM_CELL_DIM,
    THM_GRID_LINE,
    THM_TODAY_BG,
    THM_SEL_BG,
};

/* Special key codes from PS/2 driver */
#define KEY_LEFT  0x81
#define KEY_RIGHT 0x82
#define KEY_UP    0x83
#define KEY_DOWN  0x84
#define KEY_ESC   0x1B
#define KEY_BS    0x08
#define KEY_ENTER 0x0A

/* Terminal color indices */
#define TCOL_WHITE   0
#define TCOL_CYAN    1
#define TCOL_GREEN   2
#define TCOL_AMBER   3
#define TCOL_RED     4
#define TCOL_MAGENTA 5
#define TCOL_BLUE    6
#define TCOL_GRAY    7

typedef struct {
    uint16_t year;
    uint8_t  month;
    uint8_t  day;
    uint8_t  hour;
    uint8_t  min;
    uint8_t  sec;
    uint8_t  pad;
} HackRTC;

typedef struct {
    uint32_t size;
    uint32_t flags;
    uint32_t date;
} HackFSStat;

typedef struct {
    char     name[32];
    uint32_t size;
    uint32_t flags;
    uint32_t date;
} HackFSEntry;

typedef struct {
    void (*on_draw)(uint32_t ctx, int cx, int cy, int cw, int ch);
    void (*on_key)(uint32_t ctx, uint32_t ch, uint32_t mods);
    void (*on_click)(uint32_t ctx, int rx, int ry, uint32_t buttons);
    void (*on_wheel)(uint32_t ctx, int delta);
    void (*on_poll)(uint32_t ctx, uint32_t ticks_ms);
    void (*on_close)(uint32_t ctx);
} HackAppVTable;

typedef struct {
    uint32_t magic;       /* +0x00 "HABI" */
    uint16_t version;     /* +0x04 1 */
    uint16_t count;       /* +0x06 40 */

    /* System */
    uint32_t (*ticks_ms)(void);                                              /*  0 */
    uint32_t (*uptime_sec)(void);                                            /*  1 */
    void     (*rtc_get)(HackRTC *out);                                       /*  2 */
    void     (*sleep_ms)(uint32_t ms);                                       /*  3 */
    uint32_t (*theme_color)(uint32_t idx);                                   /*  4 */
    void     (*screen_info)(int *w, int *h, int *bpp);                       /*  5 */
    void     (*request_redraw)(void);                                        /*  6 */
    uint32_t (*sys_info)(uint32_t key);                                      /*  7 */

    /* Memory (Tier 2 libc malloc/free backing) */
    void *   (*alloc)(uint32_t size);                                        /*  8 */
    void     (*free)(void *ptr);                                             /*  9 */
    void *   (*realloc)(void *ptr, uint32_t new_size);                       /* 10 */
    void     (*mem_stats)(uint32_t *out_used, uint32_t *out_free);           /* 11 */

    /* Graphics & UI */
    void     (*gfx_fill_rect)(int x, int y, int w, int h, uint32_t color);   /* 12 */
    void     (*gfx_rect_outline)(int x, int y, int w, int h, uint32_t col);  /* 13 */
    void     (*gfx_hline)(int x, int y, int w, uint32_t color);              /* 14 */
    void     (*gfx_vline)(int x, int y, int h, uint32_t color);              /* 15 */
    void     (*gfx_draw_line)(int x0, int y0, int x1, int y1, uint32_t col); /* 16 */
    void     (*gfx_draw_string)(int x, int y, const char *s, uint32_t fg);   /* 17 */
    void     (*gfx_draw_string_trunc)(int x, int y, const char *s,
                                      uint32_t fg, int max_chars);           /* 18 */
    void     (*gfx_blit_argb)(int dx, int dy, int w, int h,
                              const uint32_t *src);                          /* 19 */
    void     (*gfx_blit_argb_scaled)(const uint32_t *src, int sw, int sh,
                                     int dx, int dy, int dw, int dh);        /* 20 */
    void     (*ui_draw_btn)(int cx, int cy, int w, int h,
                            const char *label, uint32_t flags);              /* 21 */
    void     (*ui_draw_panel)(int cx, int cy, int w, int h);                 /* 22 */
    void     (*ui_draw_status_bar)(const char *left, const char *right);     /* 23 */

    /* Window */
    int      (*win_get_client)(uint32_t slot, int *cx, int *cy,
                               int *cw, int *ch);                            /* 24 */
    void     (*win_set_title)(uint32_t slot, const char *title);             /* 25 */
    void     (*win_close)(uint32_t slot);                                    /* 26 */

    /* Terminal & Clipboard */
    void     (*term_print)(const char *str, uint32_t color_idx);             /* 27 */
    void     (*term_flush)(void);                                            /* 28 */
    int      (*clip_get)(char *buf, uint32_t max_len);                       /* 29 */
    void     (*clip_set)(const char *str);                                   /* 30 */

    /* Filesystem */
    int      (*fs_read)(const char *name, void *buf, uint32_t max_len);      /* 31 */
    int      (*fs_write)(const char *name, const void *buf, uint32_t len);   /* 32 */
    int      (*fs_delete)(const char *name);                                 /* 33 */
    int      (*fs_stat)(const char *name, HackFSStat *out);                  /* 34 */
    int      (*fs_list)(uint32_t index, HackFSEntry *out);                   /* 35 */

    /* Network, Crypto & Audio */
    int      (*http_get)(const char *url, void *buf, uint32_t max_len,
                         int *out_status);                                   /* 36 */
    void     (*sha256)(const void *data, uint32_t len, uint8_t out32[32]);   /* 37 */
    void     (*sound_beep)(uint32_t freq_hz, uint32_t dur_ms);               /* 38 */
    int      (*audio_play_mem)(const void *buf, uint32_t len);               /* 39 */
    int      (*audio_set_sink)(uint32_t rate_hz, HackAudioPollFn poll_fn,
                               void *ctx);                                   /* 40 */
    int      (*audio_pull_pcm)(int16_t *dst_stereo, uint32_t frames);        /* 41 */
    int      (*audio_ctl)(uint32_t cmd, uint32_t arg1, void *arg2);          /* 42 */

    /* --- HackABI v2 (entries 43..59, appended) --- */
    /* Directories */
    int      (*fs_chdir)(const char *path);                                  /* 43 */
    int      (*fs_mkdir)(const char *path);                                  /* 44 */
    int      (*fs_getcwd)(char *buf, uint32_t max_len);                      /* 45 */
    int      (*fs_rmdir)(const char *path);                                  /* 46 */

    /* Multi-Socket TCP/IP & DNS */
    int      (*net_resolve)(const char *host, uint32_t *out_ip_be);          /* 47 */
    int      (*sock_connect)(uint32_t ip_be, uint32_t port);                 /* 48 */
    int      (*sock_send)(int fd, const void *buf, uint32_t len);            /* 49 */
    int      (*sock_recv)(int fd, void *buf, uint32_t max_len,
                          uint32_t timeout_ms);                              /* 50 */
    int      (*sock_close)(int fd);                                          /* 51 */

    /* Full HTTP/HTTPS (GET/POST/HEAD, headers, redirects) */
    int      (*http_request)(const HackHttpReq *req, HackHttpResp *resp);    /* 52 */

    /* Shared OS Progress Bar Module */
    void     (*progress_begin)(const char *title, const char *detail,
                               uint32_t total);                              /* 53 */
    void     (*progress_update)(uint32_t current, uint32_t total,
                                const char *detail);                         /* 54 */
    void     (*progress_end)(void);                                          /* 55 */
    void     (*ui_draw_progress)(int x, int y, int w, int h, uint32_t cur,
                                 uint32_t total, const char *label);         /* 56 */

    /* Scheduler, Cursor & Raw Keyboard State */
    void     (*sched_yield)(void);                                           /* 57 */
    void     (*ui_set_cursor)(uint32_t cursor_id);                           /* 58 */
    int      (*key_is_down)(uint32_t scancode);                              /* 59 */

    /* --- HackABI v3 (entries 60..63, appended) --- */
    int      (*http_async_start)(const HackHttpReq *req);                    /* 60 */
    int      (*http_async_poll)(int job_id, HackHttpResp *resp);             /* 61 */
    int      (*http_async_cancel)(int job_id);                               /* 62 */
    int      (*usb_ctl)(uint32_t op, void *arg);                             /* 63 */
} HackABI;

/* Shared kernel USB ABI ops (HackABI v3 entry 63) */
#define USB_CTL_COUNTS      0u
#define USB_CTL_GET_DEV     1u
#define USB_CTL_CTRL_XFER   2u
#define USB_CTL_BULK_XFER   3u
#define USB_CTL_RESCAN      4u

typedef struct {
    uint8_t  present;
    uint8_t  ctrl_idx;
    uint8_t  port;
    uint8_t  addr;
    uint8_t  low_speed;
    uint8_t  kind;       /* 0=unknown, 1=MSC, 2=HID Kbd, 3=HID Mouse, 4=HID Pad, 5=BT HCI */
    uint8_t  mps0;
    uint8_t  cfg_val;
    uint16_t vid;
    uint16_t pid;
    uint8_t  ep_in;
    uint8_t  ep_in_mps;
    uint8_t  ep_out;
    uint8_t  ep_out_mps;
    uint8_t  ep_intr;
    uint8_t  ep_intr_mps;
    uint8_t  dev_class;
    uint8_t  dev_subclass;
} HackUsbDevInfo;

/* Package entry points */
/* CLI: int app_main(const HackABI *os, int argc, char **argv); */
/* GUI: int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id); */

#endif /* HACKOS_ABI_H */
