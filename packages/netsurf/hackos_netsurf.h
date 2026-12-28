/*
 * HackOS 95 - NetSurf 3.11 Frontend Internal Header
 */
#ifndef HACKOS_NETSURF_H
#define HACKOS_NETSURF_H

#include "hacklibc.h"
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#include "utils/errors.h"
#include "utils/nsurl.h"
#include "netsurf/types.h"
#include "netsurf/plotters.h"
#include "netsurf/plot_style.h"
#include "netsurf/bitmap.h"
#include "netsurf/layout.h"
#include "netsurf/window.h"
#include "netsurf/mouse.h"
#include "netsurf/keypress.h"
#include "netsurf/misc.h"
#include "netsurf/fetch.h"
#include "netsurf/clipboard.h"
#include "netsurf/browser_window.h"

/* UI chrome geometry */
#define NS_TOPBAR_H     32
#define NS_TABBAR_H     24
#define NS_FINDBAR_H    24
#define NS_STATUS_H     22
#define NS_SCROLLBAR_W  14

#define NS_MAX_TABS     6
#define NS_URL_MAX      512
#define NS_TITLE_MAX    128
#define NS_STATUS_MAX   128
#define NS_FIND_MAX     64

/* Software ARGB32 canvas with clip rectangle */
typedef struct {
    uint32_t *pixels;
    int       width;
    int       height;
    int       stride; /* in uint32_t pixels */
    struct rect clip;
} HackCanvas;

/* Native NetSurf bitmap (BITMAP_LAYOUT_B8G8R8A8 -> LE uint32_t 0xAARRGGBB) */
typedef struct HackBitmap {
    int       width;
    int       height;
    bool      opaque;
    uint32_t *pixels;
} HackBitmap;

/* Per-window state for NetSurf */
struct gui_window {
    struct browser_window *bw;
    int  scroll_x;
    int  scroll_y;
    int  content_w;
    int  content_h;
    int  view_w;
    int  view_h;
    bool dirty;
    bool throbber;
    char title[NS_TITLE_MAX];
    char url[NS_URL_MAX];
    char status[NS_STATUS_MAX];
};

typedef struct {
    struct gui_window *gw;
    char url_edit[NS_URL_MAX];
    int  url_len;
    int  zoom_pct;
} HackNSTab;

typedef struct {
    uint32_t slot_id;
    struct gui_window *gw;
    HackNSTab tabs[NS_MAX_TABS];
    int tab_count;
    int active_tab;
    uint32_t *fb;
    int fb_w;
    int fb_h;
    int last_cw;
    int last_ch;

    /* URL bar editing state */
    char url_edit[NS_URL_MAX];
    int  url_len;
    bool url_focused;

    /* Find-in-page bar state */
    bool find_open;
    char find_text[NS_FIND_MAX];
    int  find_len;

    /* Scrollbar drag state */
    bool sb_dragging;
    int  sb_drag_off_y;

    /* Pointer tracking */
    int  last_vx;
    int  last_vy;
    bool mouse_down;
} HackNSApp;

extern HackNSApp *g_ns_app;

/* Plotters, bitmap & font layout tables (hackos_plotters.c) */
extern const struct plotter_table hackos_plotters;
extern struct gui_bitmap_table hackos_bitmap_table;
extern struct gui_layout_table hackos_layout_table;

/* Custom HackABI v2 HTTP/HTTPS fetcher (hackos_fetcher.c) */
nserror hackos_http_fetcher_register(void);

/* stb_image PNG/JPEG content handlers & gzip/deflate inflation (hackos_stb_image.c) */
nserror hackos_stb_image_register(void);
uint8_t *hackos_inflate_gzip(const uint8_t *src, size_t src_len, size_t *out_len);
uint8_t *hackos_inflate_deflate(const uint8_t *src, size_t src_len, size_t *out_len);

/* Frontend helpers for JS bridge (hackos_netsurf.c & hackos_js_duktape.c) */
void hackos_ns_set_status(const char *text);
void hackos_ns_mark_dirty(void);
void hackos_ns_get_view_size(int *w, int *h);
void hackos_js_flush_relayout(void);
void hackos_js_cancel_relayout(struct browser_window *bw);
void hackos_tt_shutdown(void);
void hackos_http_fetcher_cleanup(void);

/* Inline color helper: NetSurf colour is 0x00BBGGRR -> HackOS 0x00RRGGBB.
 * Top byte stays 0x00 so pure black (#000000) never collides with the
 * kernel blitter's 0xFF000000 transparency sentinel (gfx.asm). */
static inline uint32_t ns_col_to_argb(colour c) {
    return colour_rb_swap(c & 0x00FFFFFFu);
}

#endif /* HACKOS_NETSURF_H */
