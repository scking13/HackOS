/*
 * HackOS 95 - NetSurf 3.11 Frontend Entry Point & UI Chrome
 */
#include "hackos_netsurf.h"
#include "ns_embedded_res.h"

#include "utils/nsoption.h"
#include "utils/messages.h"
#include "utils/corestrings.h"
#include "desktop/gui_internal.h"
#include "desktop/browser_history.h"
#include "desktop/search.h"
#include "netsurf/netsurf.h"

#include <stdlib.h>
#include <string.h>
#include <stdio.h>

HackNSApp *g_ns_app = NULL;

/* --- Cooperative scheduler --- */
#define MAX_SCHED_ITEMS 128
typedef struct {
    bool     used;
    uint32_t due_ms;
    void   (*cb)(void *p);
    void    *p;
} SchedItem;

static SchedItem g_sched[MAX_SCHED_ITEMS];

static uint32_t _now_ms(void) {
    return (g_os && g_os->ticks_ms) ? g_os->ticks_ms() : 0u;
}

static nserror hackos_schedule(int t, void (*callback)(void *p), void *p) {
    if (!callback) return NSERROR_BAD_PARAMETER;

    /* Remove any existing matching callback first */
    for (int i = 0; i < MAX_SCHED_ITEMS; i++) {
        if (g_sched[i].used && g_sched[i].cb == callback && g_sched[i].p == p) {
            g_sched[i].used = false;
        }
    }
    if (t < 0) return NSERROR_OK;

    uint32_t due = _now_ms() + (uint32_t)t;
    for (int i = 0; i < MAX_SCHED_ITEMS; i++) {
        if (!g_sched[i].used) {
            g_sched[i].used = true;
            g_sched[i].due_ms = due;
            g_sched[i].cb = callback;
            g_sched[i].p = p;
            return NSERROR_OK;
        }
    }
    return NSERROR_NOMEM;
}

static void _sched_pump(uint32_t now_ms, int max_steps) {
    for (int step = 0; step < max_steps; step++) {
        int picked = -1;
        for (int i = 0; i < MAX_SCHED_ITEMS; i++) {
            if (!g_sched[i].used) continue;
            if ((int32_t)(now_ms - g_sched[i].due_ms) >= 0) {
                picked = i;
                break;
            }
        }
        if (picked < 0) break;
        void (*cb)(void *) = g_sched[picked].cb;
        void *p = g_sched[picked].p;
        g_sched[picked].used = false;
        if (cb) cb(p);
    }
}

static int _chrome_top(const HackNSApp *a) {
    (void)a;
    return NS_TOPBAR_H + NS_TABBAR_H;
}

static int _chrome_bot(const HackNSApp *a) {
    return NS_STATUS_H + ((a && a->find_open) ? NS_FINDBAR_H : 0);
}

/* --- Persistent Bookmarks (/ns_bmarks.txt) & History (/ns_hist.txt) --- */
#define NS_MAX_BMARKS  32
#define NS_MAX_HIST    64
#define NS_FN_BMARKS   "/ns_bmarks.txt"
#define NS_FN_HIST     "/ns_hist.txt"

typedef struct {
    char url[NS_URL_MAX];
    char title[NS_TITLE_MAX];
} HackNSEntry;

static HackNSEntry g_bmarks[NS_MAX_BMARKS];
static int g_bmark_cnt = 0;
static HackNSEntry g_hist[NS_MAX_HIST];
static int g_hist_cnt = 0;
static bool g_bh_loaded = false;
static bool g_hist_dirty = false;

static void _bh_save_list(const char *fname, const HackNSEntry *arr, int cnt) {
    if (!g_os || !g_os->fs_write) return;
    char *buf = (char *)malloc(16384);
    if (!buf) return;
    size_t pos = 0;
    for (int i = 0; i < cnt && pos + 640 < 16384; i++) {
        int n = snprintf(buf + pos, 16384 - pos, "%s|%s\n", arr[i].url, arr[i].title);
        if (n > 0) pos += (size_t)n;
    }
    g_os->fs_write(fname, buf, (uint32_t)pos);
    free(buf);
}

static int _bh_load_list(const char *fname, HackNSEntry *arr, int max_cnt) {
    if (!g_os || !g_os->fs_read) return 0;
    char *buf = (char *)malloc(16384);
    if (!buf) return 0;
    int rd = g_os->fs_read(fname, buf, 16383);
    int cnt = 0;
    if (rd > 0) {
        buf[rd] = '\0';
        char *p = buf;
        while (*p && cnt < max_cnt) {
            char *nl = strchr(p, '\n');
            if (nl) *nl = '\0';
            char *cr = strchr(p, '\r');
            if (cr) *cr = '\0';
            if (*p) {
                char *sep = strchr(p, '|');
                if (sep) {
                    *sep = '\0';
                    strncpy(arr[cnt].url, p, NS_URL_MAX - 1);
                    arr[cnt].url[NS_URL_MAX - 1] = '\0';
                    strncpy(arr[cnt].title, sep + 1, NS_TITLE_MAX - 1);
                    arr[cnt].title[NS_TITLE_MAX - 1] = '\0';
                } else {
                    strncpy(arr[cnt].url, p, NS_URL_MAX - 1);
                    arr[cnt].url[NS_URL_MAX - 1] = '\0';
                    strncpy(arr[cnt].title, p, NS_TITLE_MAX - 1);
                    arr[cnt].title[NS_TITLE_MAX - 1] = '\0';
                }
                cnt++;
            }
            if (!nl) break;
            p = nl + 1;
        }
    }
    free(buf);
    return cnt;
}

static void _bh_ensure_loaded(void) {
    if (g_bh_loaded) return;
    g_bh_loaded = true;
    g_bmark_cnt = _bh_load_list(NS_FN_BMARKS, g_bmarks, NS_MAX_BMARKS);
    g_hist_cnt  = _bh_load_list(NS_FN_HIST, g_hist, NS_MAX_HIST);
}

static void _bmark_add(const char *url, const char *title) {
    if (!url || !url[0] || strncmp(url, "data:", 5) == 0) return;
    _bh_ensure_loaded();
    for (int i = 0; i < g_bmark_cnt; i++) {
        if (strcmp(g_bmarks[i].url, url) == 0) return;
    }
    if (g_bmark_cnt >= NS_MAX_BMARKS) return;
    strncpy(g_bmarks[g_bmark_cnt].url, url, NS_URL_MAX - 1);
    g_bmarks[g_bmark_cnt].url[NS_URL_MAX - 1] = '\0';
    strncpy(g_bmarks[g_bmark_cnt].title, (title && title[0]) ? title : url, NS_TITLE_MAX - 1);
    g_bmarks[g_bmark_cnt].title[NS_TITLE_MAX - 1] = '\0';
    g_bmark_cnt++;
    _bh_save_list(NS_FN_BMARKS, g_bmarks, g_bmark_cnt);
}

static void _hist_record(const char *url, const char *title) {
    if (!url || !url[0] || strncmp(url, "data:", 5) == 0 || strncmp(url, "about:", 6) == 0) return;
    _bh_ensure_loaded();
    if (g_hist_cnt > 0 && strcmp(g_hist[0].url, url) == 0) return;
    int keep = (g_hist_cnt < NS_MAX_HIST) ? g_hist_cnt : (NS_MAX_HIST - 1);
    if (keep > 0) memmove(&g_hist[1], &g_hist[0], (size_t)keep * sizeof(HackNSEntry));
    strncpy(g_hist[0].url, url, NS_URL_MAX - 1);
    g_hist[0].url[NS_URL_MAX - 1] = '\0';
    strncpy(g_hist[0].title, (title && title[0]) ? title : url, NS_TITLE_MAX - 1);
    g_hist[0].title[NS_TITLE_MAX - 1] = '\0';
    if (g_hist_cnt < NS_MAX_HIST) g_hist_cnt++;
    g_hist_dirty = true;
}

static bool _build_bh_data_url(const char *heading, const HackNSEntry *arr, int cnt, char *out, size_t cap) {
    size_t pos = 0;
    int n = snprintf(out + pos, cap - pos,
                     "data:text/html,<html><head><title>%s</title></head>"
                     "<body style='font-family:sans-serif;padding:12px;'>"
                     "<h2>%s</h2><p><a href='about:bookmarks'>Bookmarks</a> | "
                     "<a href='about:history'>History</a> | <a href='about:welcome'>Home</a></p><ul>",
                     heading, heading);
    if (n > 0) pos += (size_t)n;
    if (cnt == 0) {
        n = snprintf(out + pos, cap - pos, "<li>(Empty)</li>");
        if (n > 0) pos += (size_t)n;
    }
    for (int i = 0; i < cnt && pos + 320 < cap; i++) {
        n = snprintf(out + pos, cap - pos, "<li><a href='%s'>%s</a></li>", arr[i].url, arr[i].title);
        if (n > 0) pos += (size_t)n;
    }
    n = snprintf(out + pos, cap - pos, "</ul></body></html>");
    return (n > 0 && pos + (size_t)n < cap);
}

/* --- GUI Window table --- */
static struct gui_window *hgw_create(struct browser_window *bw,
                                     struct gui_window *existing,
                                     gui_window_create_flags flags) {
    (void)existing;
    (void)flags;
    struct gui_window *gw = (struct gui_window *)calloc(1, sizeof(*gw));
    if (!gw) return NULL;
    gw->bw = bw;
    gw->view_w = (g_ns_app && g_ns_app->last_cw > NS_SCROLLBAR_W) ? (g_ns_app->last_cw - NS_SCROLLBAR_W) : 746;
    gw->view_h = (g_ns_app && g_ns_app->last_ch > _chrome_top(g_ns_app) + _chrome_bot(g_ns_app))
                 ? (g_ns_app->last_ch - _chrome_top(g_ns_app) - _chrome_bot(g_ns_app)) : 442;
    gw->dirty = true;
    strcpy(gw->title, "NetSurf 3.12");
    strcpy(gw->status, "Ready");
    if (g_ns_app && !g_ns_app->gw) g_ns_app->gw = gw;
    return gw;
}

static void hgw_destroy(struct gui_window *gw) {
    if (!gw) return;
    hackos_js_cancel_relayout(gw->bw);
    if (g_ns_app) {
        if (g_ns_app->gw == gw) g_ns_app->gw = NULL;
        for (int i = 0; i < g_ns_app->tab_count; i++) {
            if (g_ns_app->tabs[i].gw == gw) g_ns_app->tabs[i].gw = NULL;
        }
    }
    free(gw);
}

static nserror hgw_invalidate(struct gui_window *gw, const struct rect *rect) {
    (void)rect;
    if (gw) gw->dirty = true;
    if (g_os && g_os->request_redraw) g_os->request_redraw();
    return NSERROR_OK;
}

static bool hgw_get_scroll(struct gui_window *gw, int *sx, int *sy) {
    if (!gw) return false;
    if (sx) *sx = gw->scroll_x;
    if (sy) *sy = gw->scroll_y;
    return true;
}

static nserror hgw_set_scroll(struct gui_window *gw, const struct rect *rect) {
    if (!gw || !rect) return NSERROR_BAD_PARAMETER;
    int max_x = gw->content_w - gw->view_w;
    int max_y = gw->content_h - gw->view_h;
    if (max_x < 0) max_x = 0;
    if (max_y < 0) max_y = 0;
    gw->scroll_x = rect->x0;
    gw->scroll_y = rect->y0;
    if (gw->scroll_x < 0) gw->scroll_x = 0;
    if (gw->scroll_y < 0) gw->scroll_y = 0;
    if (gw->scroll_x > max_x) gw->scroll_x = max_x;
    if (gw->scroll_y > max_y) gw->scroll_y = max_y;
    gw->dirty = true;
    if (g_os && g_os->request_redraw) g_os->request_redraw();
    return NSERROR_OK;
}

static nserror hgw_get_dimensions(struct gui_window *gw, int *width, int *height) {
    if (!gw) return NSERROR_BAD_PARAMETER;
    if (width) *width = gw->view_w > 0 ? gw->view_w : 746;
    if (height) *height = gw->view_h > 0 ? gw->view_h : 466;
    return NSERROR_OK;
}

static nserror hgw_event(struct gui_window *gw, enum gui_window_event event) {
    if (!gw) return NSERROR_OK;
    switch (event) {
    case GW_EVENT_UPDATE_EXTENT:
        if (gw->bw) {
            browser_window_get_extents(gw->bw, true, &gw->content_w, &gw->content_h);
        }
        gw->dirty = true;
        break;
    case GW_EVENT_START_THROBBER:
        gw->throbber = true;
        break;
    case GW_EVENT_STOP_THROBBER:
        gw->throbber = false;
        if (gw->bw) browser_window_get_extents(gw->bw, true, &gw->content_w, &gw->content_h);
        gw->dirty = true;
        break;
    case GW_EVENT_NEW_CONTENT:
        gw->scroll_x = 0;
        gw->scroll_y = 0;
        if (gw->bw) browser_window_get_extents(gw->bw, true, &gw->content_w, &gw->content_h);
        gw->dirty = true;
        break;
    default:
        break;
    }
    if (g_os && g_os->request_redraw) g_os->request_redraw();
    return NSERROR_OK;
}

static void hgw_set_title(struct gui_window *gw, const char *title) {
    if (!gw || !title) return;
    strncpy(gw->title, title, NS_TITLE_MAX - 1);
    gw->title[NS_TITLE_MAX - 1] = '\0';
    if (g_ns_app && g_os && g_os->win_set_title) {
        g_os->win_set_title(g_ns_app->slot_id, gw->title);
    }
}

static nserror hgw_set_url(struct gui_window *gw, struct nsurl *url) {
    if (!gw || !url) return NSERROR_OK;
    const char *s = nsurl_access(url);
    if (!s) return NSERROR_OK;
    strncpy(gw->url, s, NS_URL_MAX - 1);
    gw->url[NS_URL_MAX - 1] = '\0';
    if (g_ns_app && g_ns_app->gw == gw && !g_ns_app->url_focused) {
        strncpy(g_ns_app->url_edit, gw->url, NS_URL_MAX - 1);
        g_ns_app->url_edit[NS_URL_MAX - 1] = '\0';
        g_ns_app->url_len = (int)strlen(g_ns_app->url_edit);
    }
    _hist_record(gw->url, gw->title);
    return NSERROR_OK;
}

static void hgw_set_status(struct gui_window *gw, const char *text) {
    if (!gw) return;
    if (!text) text = "";
    strncpy(gw->status, text, NS_STATUS_MAX - 1);
    gw->status[NS_STATUS_MAX - 1] = '\0';
}

static void hgw_set_pointer(struct gui_window *gw, enum gui_pointer_shape shape) {
    (void)gw;
    if (!g_os || g_os->count < 59u || !g_os->ui_set_cursor) return;
    uint32_t cid = CURSOR_ARROW;
    switch (shape) {
    case GUI_POINTER_POINT:    cid = CURSOR_HAND;  break;
    case GUI_POINTER_CARET:    cid = CURSOR_IBEAM; break;
    case GUI_POINTER_WAIT:
    case GUI_POINTER_PROGRESS: cid = CURSOR_WAIT;  break;
    default:                   cid = CURSOR_ARROW; break;
    }
    g_os->ui_set_cursor(cid);
}

/* --- Fetch resource table (serves embedded CSS/HTML/PNG) --- */
static const char *hf_filetype(const char *path) {
    if (!path) return "application/octet-stream";
    size_t n = strlen(path);
    if (n >= 4 && strcasecmp(path + n - 4, ".css") == 0) return "text/css";
    if (n >= 5 && strcasecmp(path + n - 5, ".html") == 0) return "text/html";
    if (n >= 4 && strcasecmp(path + n - 4, ".htm") == 0) return "text/html";
    if (n >= 4 && strcasecmp(path + n - 4, ".png") == 0) return "image/png";
    if (n >= 4 && strcasecmp(path + n - 4, ".jpg") == 0) return "image/jpeg";
    if (n >= 5 && strcasecmp(path + n - 5, ".jpeg") == 0) return "image/jpeg";
    if (n >= 4 && strcasecmp(path + n - 4, ".gif") == 0) return "image/gif";
    if (n >= 4 && strcasecmp(path + n - 4, ".bmp") == 0) return "image/bmp";
    if (n >= 4 && strcasecmp(path + n - 4, ".ico") == 0) return "image/x-icon";
    if (n >= 4 && strcasecmp(path + n - 4, ".txt") == 0) return "text/plain";
    return "application/octet-stream";
}

static nserror hf_get_res_data(const char *path, const uint8_t **data, size_t *data_len) {
    if (ns_embedded_res_lookup(path, data, data_len)) return NSERROR_OK;
    return NSERROR_NOT_FOUND;
}

static nserror hf_rel_res_data(const uint8_t *data) {
    (void)data;
    return NSERROR_OK;
}

/* --- Clipboard table --- */
static void hc_get(char **buffer, size_t *length) {
    if (!buffer || !length) return;
    *buffer = NULL;
    *length = 0;
    if (!g_os || !g_os->clip_get) return;
    char tmp[1024];
    int n = g_os->clip_get(tmp, sizeof(tmp) - 1);
    if (n <= 0) return;
    tmp[n] = '\0';
    *buffer = strdup(tmp);
    *length = (size_t)n;
}

static void hc_set(const char *buffer, size_t length, nsclipboard_styles styles[], int n_styles) {
    (void)styles;
    (void)n_styles;
    if (!g_os || !g_os->clip_set || !buffer) return;
    size_t n = length < 1023u ? length : 1023u;
    char tmp[1024];
    memcpy(tmp, buffer, n);
    tmp[n] = '\0';
    g_os->clip_set(tmp);
}

static struct gui_misc_table hackos_misc_table = {
    .schedule = hackos_schedule,
};

static struct gui_window_table hackos_window_table = {
    .create         = hgw_create,
    .destroy        = hgw_destroy,
    .invalidate     = hgw_invalidate,
    .get_scroll     = hgw_get_scroll,
    .set_scroll     = hgw_set_scroll,
    .get_dimensions = hgw_get_dimensions,
    .event          = hgw_event,
    .set_title      = hgw_set_title,
    .set_url        = hgw_set_url,
    .set_status     = hgw_set_status,
    .set_pointer    = hgw_set_pointer,
};

static struct gui_fetch_table hackos_fetch_table = {
    .filetype              = hf_filetype,
    .get_resource_data     = hf_get_res_data,
    .release_resource_data = hf_rel_res_data,
};

static struct gui_clipboard_table hackos_clipboard_table = {
    .get = hc_get,
    .set = hc_set,
};

static struct netsurf_table hackos_netsurf_table = {
    .misc      = &hackos_misc_table,
    .window    = &hackos_window_table,
    .clipboard = &hackos_clipboard_table,
    .fetch     = &hackos_fetch_table,
    .bitmap    = &hackos_bitmap_table,
    .layout    = &hackos_layout_table,
};

static nserror hackos_set_defaults(struct nsoption_s *defaults) {
    nsoption_setnull_charp(homepage_url, strdup("about:welcome"));
    nsoption_setnull_charp(accept_language, strdup("en"));
    nsoption_set_bool(core_select_menu, true);
    nsoption_set_bool(enable_javascript, true);
    nsoption_set_int(script_timeout, 5);
    nsoption_set_int(memory_cache_size, 4 * 1024 * 1024);
    nsoption_set_uint(disc_cache_size, 0);
    return NSERROR_OK;
}

void hackos_ns_set_status(const char *text) {
    if (g_ns_app && g_ns_app->gw) hgw_set_status(g_ns_app->gw, text);
}

void hackos_ns_mark_dirty(void) {
    if (g_ns_app && g_ns_app->gw) g_ns_app->gw->dirty = true;
    if (g_os && g_os->request_redraw) g_os->request_redraw();
}

void hackos_ns_get_view_size(int *w, int *h) {
    if (w) *w = (g_ns_app && g_ns_app->gw && g_ns_app->gw->view_w > 0) ? g_ns_app->gw->view_w : 746;
    if (h) *h = (g_ns_app && g_ns_app->gw && g_ns_app->gw->view_h > 0) ? g_ns_app->gw->view_h : 466;
}

static void _sync_active_tab(HackNSApp *a) {
    if (!a || a->tab_count <= 0) return;
    if (a->active_tab < 0) a->active_tab = 0;
    if (a->active_tab >= a->tab_count) a->active_tab = a->tab_count - 1;
    a->gw = a->tabs[a->active_tab].gw;
    strncpy(a->url_edit, a->tabs[a->active_tab].url_edit, NS_URL_MAX - 1);
    a->url_edit[NS_URL_MAX - 1] = '\0';
    a->url_len = (int)strlen(a->url_edit);
    if (a->gw) {
        a->gw->dirty = true;
        if (g_os && g_os->win_set_title) g_os->win_set_title(a->slot_id, a->gw->title);
    }
}

static void _save_active_tab_url(HackNSApp *a) {
    if (!a || a->active_tab < 0 || a->active_tab >= a->tab_count) return;
    strncpy(a->tabs[a->active_tab].url_edit, a->url_edit, NS_URL_MAX - 1);
    a->tabs[a->active_tab].url_edit[NS_URL_MAX - 1] = '\0';
    a->tabs[a->active_tab].url_len = a->url_len;
}

static void _new_tab(HackNSApp *a, const char *init_url) {
    if (!a || a->tab_count >= NS_MAX_TABS) return;
    _save_active_tab_url(a);
    const char *u = (init_url && init_url[0]) ? init_url : "about:welcome";
    nsurl *url = NULL;
    struct browser_window *bw = NULL;
    struct gui_window *prev_gw = a->gw;
    a->gw = NULL;
    if (nsurl_create(u, &url) == NSERROR_OK && url) {
        browser_window_create(BW_CREATE_HISTORY, url, NULL, NULL, &bw);
        nsurl_unref(url);
    }
    struct gui_window *ngw = a->gw;
    a->gw = prev_gw;
    if (!ngw) return;
    int idx = a->tab_count++;
    a->tabs[idx].gw = ngw;
    a->tabs[idx].zoom_pct = 100;
    strncpy(a->tabs[idx].url_edit, u, NS_URL_MAX - 1);
    a->tabs[idx].url_edit[NS_URL_MAX - 1] = '\0';
    a->tabs[idx].url_len = (int)strlen(a->tabs[idx].url_edit);
    a->active_tab = idx;
    _sync_active_tab(a);
    _sched_pump(_now_ms(), 8);
}

static void _close_tab(HackNSApp *a, int idx) {
    if (!a || a->tab_count <= 1 || idx < 0 || idx >= a->tab_count) return;
    struct gui_window *tgw = a->tabs[idx].gw;
    a->tabs[idx].gw = NULL;
    if (tgw && tgw->bw) {
        hackos_js_cancel_relayout(tgw->bw);
        browser_window_destroy(tgw->bw);
    }
    for (int i = idx; i + 1 < a->tab_count; i++) {
        a->tabs[i] = a->tabs[i + 1];
    }
    a->tab_count--;
    if (a->active_tab >= a->tab_count) a->active_tab = a->tab_count - 1;
    _sync_active_tab(a);
    if (g_os && g_os->request_redraw) g_os->request_redraw();
}

static void _navigate_url(HackNSApp *a, const char *raw) {
    if (!a || !a->gw || !a->gw->bw || !raw || !raw[0]) return;
    nsurl *url = NULL;
    if (strcmp(raw, "about:bookmarks") == 0 || strcmp(raw, "about:history") == 0) {
        _bh_ensure_loaded();
        char *dyn = (char *)malloc(4096);
        if (!dyn) return;
        bool ok = (strcmp(raw, "about:bookmarks") == 0)
                  ? _build_bh_data_url("Bookmarks", g_bmarks, g_bmark_cnt, dyn, 4096)
                  : _build_bh_data_url("History", g_hist, g_hist_cnt, dyn, 4096);
        if (ok) nsurl_create(dyn, &url);
        free(dyn);
    } else {
        char norm[NS_URL_MAX + 16];
        if (strstr(raw, "://") || strncmp(raw, "about:", 6) == 0 || strncmp(raw, "data:", 5) == 0) {
            strncpy(norm, raw, sizeof(norm) - 1);
            norm[sizeof(norm) - 1] = '\0';
        } else {
            snprintf(norm, sizeof(norm), "http://%s", raw);
        }
        nsurl_create(norm, &url);
    }
    if (url) {
        hackos_js_cancel_relayout(a->gw->bw);
        browser_window_navigate(a->gw->bw, url, NULL, BW_NAVIGATE_HISTORY, NULL, NULL, NULL);
        nsurl_unref(url);
        a->gw->dirty = true;
        _sched_pump(_now_ms(), 8);
    }
}

static void _apply_zoom(HackNSApp *a, int delta_pct, bool reset) {
    if (!a || !a->gw || !a->gw->bw) return;
    int idx = a->active_tab;
    if (idx < 0 || idx >= a->tab_count) return;
    int z = reset ? 100 : (a->tabs[idx].zoom_pct + delta_pct);
    if (z < 75) z = 75;
    if (z > 175) z = 175;
    a->tabs[idx].zoom_pct = z;
    browser_window_set_scale(a->gw->bw, (float)z / 100.0f, true);
    char msg[32];
    snprintf(msg, sizeof(msg), "Zoom: %d%%", z);
    hgw_set_status(a->gw, msg);
    a->gw->dirty = true;
    if (g_os && g_os->request_redraw) g_os->request_redraw();
}

static void _ensure_fb(HackNSApp *a, int vw, int vh) {
    if (vw < 16) vw = 16;
    if (vh < 16) vh = 16;
    if (a->fb && a->fb_w == vw && a->fb_h == vh) return;
    uint32_t *nfb = (uint32_t *)realloc(a->fb, (size_t)vw * (size_t)vh * sizeof(uint32_t));
    if (!nfb) return;
    a->fb = nfb;
    a->fb_w = vw;
    a->fb_h = vh;
    if (a->gw) {
        a->gw->view_w = vw;
        a->gw->view_h = vh;
        if (a->gw->bw) {
            browser_window_reformat(a->gw->bw, false, vw, vh);
            browser_window_get_extents(a->gw->bw, true, &a->gw->content_w, &a->gw->content_h);
        }
        a->gw->dirty = true;
    }
}

static void _draw_toolbar(HackNSApp *a, int cx, int cy, int cw) {
    uint32_t bg = g_os->theme_color(THM_PANEL_BG);
    uint32_t border = g_os->theme_color(THM_GRID_LINE);
    uint32_t accent = g_os->theme_color(THM_ACCENT);
    g_os->gfx_fill_rect(cx, cy, cw, NS_TOPBAR_H, bg);
    g_os->gfx_hline(cx, cy + NS_TOPBAR_H - 1, cw, border);

    bool js_on = nsoption_bool(enable_javascript);
    int stop_flags = (a->gw && a->gw->throbber) ? 2 : 0;

    /* Buttons use CLIENT-RELATIVE coords because kernel ui_draw_btn adds [cli_x]/[cli_y] */
    g_os->ui_draw_btn(4,   4, 24, 24, "<", 0);
    g_os->ui_draw_btn(30,  4, 24, 24, ">", 0);
    g_os->ui_draw_btn(56,  4, 24, 24, "R", 0);
    g_os->ui_draw_btn(82,  4, 24, 24, "X", stop_flags);
    g_os->ui_draw_btn(108, 4, 24, 24, "H", 0);
    g_os->ui_draw_btn(134, 4, 24, 24, "*", 0);
    g_os->ui_draw_btn(160, 4, 24, 24, "B", 0);

    int js_x = cw - 38;
    int go_x = cw - 78;
    int ux = 190;
    int uw = go_x - ux - 4;
    if (uw < 60) uw = 60;

    /* URL bar uses SCREEN-ABSOLUTE coords (gfx_* primitives) */
    g_os->gfx_fill_rect(cx + ux, cy + 4, uw, 24, 0x000B0F17u);
    g_os->gfx_rect_outline(cx + ux, cy + 4, uw, 24, a->url_focused ? accent : border);
    int max_ch = (uw - 14) / 8;
    if (max_ch < 1) max_ch = 1;
    const char *disp = a->url_edit;
    int disp_len = a->url_len;
    if (a->url_focused && disp_len > max_ch) {
        disp = a->url_edit + (disp_len - max_ch);
        disp_len = max_ch;
    }
    g_os->gfx_draw_string_trunc(cx + ux + 6, cy + 8, disp, 0x00F0F6FCu, max_ch);
    if (a->url_focused && (((_now_ms() / 500u) & 1u) == 0u)) {
        int caret_x = cx + ux + 6 + disp_len * 8;
        if (caret_x < cx + ux + uw - 4) {
            g_os->gfx_fill_rect(caret_x, cy + 7, 2, 18, accent);
        }
    }

    /* [Go] and [JS] buttons (client-relative) */
    g_os->ui_draw_btn(go_x, 4, 36, 24, "Go", 1);
    g_os->ui_draw_btn(js_x, 4, 34, 24, "JS", js_on ? 1 : 0);

    /* Tab bar (y = NS_TOPBAR_H .. NS_TOPBAR_H + NS_TABBAR_H) */
    int ty = cy + NS_TOPBAR_H;
    g_os->gfx_fill_rect(cx, ty, cw, NS_TABBAR_H, 0x0011161Fu);
    g_os->gfx_hline(cx, ty + NS_TABBAR_H - 1, cw, border);
    int tx = 4;
    int tw = (cw - 36) / (a->tab_count > 0 ? a->tab_count : 1);
    if (tw > 160) tw = 160;
    if (tw < 60) tw = 60;
    for (int i = 0; i < a->tab_count; i++) {
        bool act = (i == a->active_tab);
        g_os->gfx_fill_rect(cx + tx, ty + 2, tw - 2, NS_TABBAR_H - 3, act ? 0x001E293Bu : 0x000D121Au);
        g_os->gfx_rect_outline(cx + tx, ty + 2, tw - 2, NS_TABBAR_H - 3, act ? accent : border);
        const char *ttl = (a->tabs[i].gw && a->tabs[i].gw->title[0]) ? a->tabs[i].gw->title : "New Tab";
        g_os->gfx_draw_string_trunc(cx + tx + 5, ty + 5, ttl, act ? 0x00F8FAFCu : 0x0094A3B8u, (tw - 24) / 8);
        if (a->tab_count > 1) {
            g_os->gfx_draw_string(cx + tx + tw - 14, ty + 5, "x", 0x0094A3B8u);
        }
        tx += tw;
    }
    if (a->tab_count < NS_MAX_TABS) {
        g_os->ui_draw_btn(tx + 2, NS_TOPBAR_H + 2, 24, NS_TABBAR_H - 4, "+", 0);
    }
}

static void _draw_scrollbar(HackNSApp *a, int cx, int cy, int cw, int vh) {
    int sx = cx + cw - NS_SCROLLBAR_W;
    int sy = cy + _chrome_top(a);
    uint32_t border = g_os->theme_color(THM_GRID_LINE);
    g_os->gfx_fill_rect(sx, sy, NS_SCROLLBAR_W, vh, 0x00161B22u);
    g_os->gfx_vline(sx, sy, vh, border);

    if (!a->gw || a->gw->content_h <= vh || vh <= 8) return;
    int thumb_h = (int)((long long)vh * vh / a->gw->content_h);
    if (thumb_h < 20) thumb_h = 20;
    if (thumb_h > vh) thumb_h = vh;
    int max_scroll = a->gw->content_h - vh;
    int max_ty = vh - thumb_h;
    int ty = (max_scroll > 0) ? (int)((long long)a->gw->scroll_y * max_ty / max_scroll) : 0;
    g_os->gfx_fill_rect(sx + 2, sy + ty, NS_SCROLLBAR_W - 4, thumb_h, g_os->theme_color(THM_ACCENT));
    g_os->gfx_rect_outline(sx + 2, sy + ty, NS_SCROLLBAR_W - 4, thumb_h, 0x00E2E8F0u);
}

static void _on_draw(uint32_t ctx, int cx, int cy, int cw, int ch) {
    (void)ctx;
    HackNSApp *a = g_ns_app;
    if (!a || !g_os) return;
    a->last_cw = cw;
    a->last_ch = ch;

    int top_h = _chrome_top(a);
    int bot_h = _chrome_bot(a);
    int vw = cw - NS_SCROLLBAR_W;
    int vh = ch - top_h - bot_h;
    if (vw < 16) vw = 16;
    if (vh < 16) vh = 16;
    _ensure_fb(a, vw, vh);

    _draw_toolbar(a, cx, cy, cw);

    if (a->gw && a->fb && a->gw->bw) {
        if (a->gw->dirty) {
            HackCanvas cv = {
                .pixels = a->fb,
                .width  = a->fb_w,
                .height = a->fb_h,
                .stride = a->fb_w,
                .clip   = { 0, 0, a->fb_w, a->fb_h },
            };
            struct redraw_context rctx = {
                .interactive       = true,
                .background_images = true,
                .plot              = &hackos_plotters,
                .priv              = &cv,
            };
            /* White default document backdrop (0x00RRGGBB so black stays opaque) */
            for (int i = 0; i < a->fb_w * a->fb_h; i++) a->fb[i] = 0x00FFFFFFu;
            browser_window_redraw(a->gw->bw, -a->gw->scroll_x, -a->gw->scroll_y, &cv.clip, &rctx);
            a->gw->dirty = false;
        }
        g_os->gfx_blit_argb(cx, cy + top_h, a->fb_w, a->fb_h, a->fb);
    }

    _draw_scrollbar(a, cx, cy, cw, vh);

    /* Optional Find-in-Page bar (Ctrl+F) */
    if (a->find_open) {
        int fy = cy + ch - NS_STATUS_H - NS_FINDBAR_H;
        g_os->gfx_fill_rect(cx, fy, cw, NS_FINDBAR_H, 0x00131922u);
        g_os->gfx_hline(cx, fy, cw, g_os->theme_color(THM_GRID_LINE));
        g_os->gfx_draw_string(cx + 8, fy + 4, "Find:", 0x0094A3B8u);
        g_os->gfx_fill_rect(cx + 52, fy + 3, 220, 18, 0x000B0F17u);
        g_os->gfx_rect_outline(cx + 52, fy + 3, 220, 18, g_os->theme_color(THM_ACCENT));
        g_os->gfx_draw_string_trunc(cx + 56, fy + 4, a->find_text, 0x00F0F6FCu, 26);
        g_os->gfx_draw_string(cx + 280, fy + 4, "[Enter=Next Esc=Close]", 0x0064748Bu);
    }

    /* Status bar */
    int sy = cy + ch - NS_STATUS_H;
    g_os->gfx_fill_rect(cx, sy, cw, NS_STATUS_H, g_os->theme_color(THM_PANEL_BG));
    g_os->gfx_hline(cx, sy, cw, g_os->theme_color(THM_GRID_LINE));
    const char *st = (a->gw && a->gw->status[0]) ? a->gw->status : "Ready";
    g_os->gfx_draw_string_trunc(cx + 8, sy + 4, st, 0x00CBD5E1u, (cw - 140) / 8);
    if (a->gw && a->gw->throbber && g_os->count >= 57u && g_os->ui_draw_progress) {
        g_os->ui_draw_progress(cx + cw - 120, sy + 3, 112, 16, 0, 0, "Loading");
    } else {
        bool js_on = nsoption_bool(enable_javascript);
        g_os->gfx_draw_string(cx + cw - 58, sy + 4, js_on ? "JS:ON" : "JS:OFF",
                              js_on ? 0x0034D399u : 0x0094A3B8u);
    }
}

static void _on_key(uint32_t ctx, uint32_t ch, uint32_t mods) {
    (void)ctx;
    HackNSApp *a = g_ns_app;
    if (!a || !a->gw || !a->gw->bw) return;
    bool ctrl = (mods & 2u) != 0;

    if (ctrl && (ch == 'l' || ch == 'L' || ch == 12)) {
        a->find_open = false;
        a->url_focused = true;
        if (g_os && g_os->request_redraw) g_os->request_redraw();
        return;
    }
    if (ctrl && (ch == 't' || ch == 'T' || ch == 20)) {
        a->url_focused = false;
        a->find_open = false;
        _new_tab(a, "about:welcome");
        if (g_os && g_os->request_redraw) g_os->request_redraw();
        return;
    }
    if (ctrl && (ch == 'w' || ch == 'W' || ch == 23)) {
        _close_tab(a, a->active_tab);
        return;
    }
    if (ctrl && ch == 9) {
        if (a->tab_count > 1) {
            _save_active_tab_url(a);
            a->active_tab = (a->active_tab + 1) % a->tab_count;
            _sync_active_tab(a);
            if (g_os && g_os->request_redraw) g_os->request_redraw();
        }
        return;
    }
    if (ctrl && (ch == 'f' || ch == 'F' || ch == 6)) {
        a->url_focused = false;
        a->find_open = true;
        if (g_os && g_os->request_redraw) g_os->request_redraw();
        return;
    }
    if (ctrl && (ch == 'b' || ch == 'B' || ch == 2)) {
        a->url_focused = false;
        _navigate_url(a, "about:bookmarks");
        return;
    }
    if (ctrl && (ch == '+' || ch == '=')) {
        _apply_zoom(a, 15, false);
        return;
    }
    if (ctrl && ch == '-') {
        _apply_zoom(a, -15, false);
        return;
    }
    if (ctrl && ch == '0') {
        _apply_zoom(a, 0, true);
        return;
    }

    if (a->find_open) {
        if (ch == KEY_ESC) {
            a->find_open = false;
            browser_window_search_clear(a->gw->bw);
        } else if (ch == KEY_ENTER || ch == '\r') {
            browser_window_search(a->gw->bw, NULL, SEARCH_FLAG_FORWARDS | SEARCH_FLAG_SHOWALL, a->find_text);
        } else if (ch == KEY_BS || ch == 127) {
            if (a->find_len > 0) a->find_text[--a->find_len] = '\0';
            if (a->find_len > 0) browser_window_search(a->gw->bw, NULL, SEARCH_FLAG_FORWARDS | SEARCH_FLAG_SHOWALL, a->find_text);
            else browser_window_search_clear(a->gw->bw);
        } else if (ch >= 32 && ch < 127 && a->find_len < NS_FIND_MAX - 2) {
            a->find_text[a->find_len++] = (char)ch;
            a->find_text[a->find_len] = '\0';
            browser_window_search(a->gw->bw, NULL, SEARCH_FLAG_FORWARDS | SEARCH_FLAG_SHOWALL, a->find_text);
        }
        a->gw->dirty = true;
        if (g_os && g_os->request_redraw) g_os->request_redraw();
        return;
    }

    if (a->url_focused) {
        if (ctrl && (ch == 'u' || ch == 'U' || ch == 21 || ch == 'a' || ch == 'A' || ch == 1)) {
            a->url_edit[0] = '\0';
            a->url_len = 0;
        } else if (ctrl && (ch == 'c' || ch == 'C' || ch == 3)) {
            if (g_os && g_os->clip_set) g_os->clip_set(a->url_edit);
        } else if (ctrl && (ch == 'v' || ch == 'V' || ch == 22)) {
            if (g_os && g_os->clip_get) {
                char tmp[NS_URL_MAX];
                int n = g_os->clip_get(tmp, sizeof(tmp) - 1);
                if (n > 0) {
                    for (int i = 0; i < n && a->url_len < NS_URL_MAX - 2; i++) {
                        unsigned char c = (unsigned char)tmp[i];
                        if (c >= 32 && c < 127) a->url_edit[a->url_len++] = (char)c;
                    }
                    a->url_edit[a->url_len] = '\0';
                }
            }
        } else if (ch == KEY_ESC) {
            a->url_focused = false;
            strncpy(a->url_edit, a->gw->url, NS_URL_MAX - 1);
            a->url_edit[NS_URL_MAX - 1] = '\0';
            a->url_len = (int)strlen(a->url_edit);
        } else if (ch == KEY_ENTER || ch == '\r') {
            a->url_focused = false;
            _navigate_url(a, a->url_edit);
        } else if (ch == KEY_BS || ch == 127) {
            if (a->url_len > 0) a->url_edit[--a->url_len] = '\0';
        } else if (ch >= 32 && ch < 127 && a->url_len < NS_URL_MAX - 2) {
            a->url_edit[a->url_len++] = (char)ch;
            a->url_edit[a->url_len] = '\0';
        }
        if (g_os && g_os->request_redraw) g_os->request_redraw();
        return;
    }

    if (ctrl && (ch == 'r' || ch == 'R' || ch == 18)) {
        browser_window_reload(a->gw->bw, false);
        _sched_pump(_now_ms(), 8);
        a->gw->dirty = true;
        if (g_os && g_os->request_redraw) g_os->request_redraw();
        return;
    }

    uint32_t ns_key = 0;
    if (ch == KEY_LEFT) ns_key = NS_KEY_LEFT;
    else if (ch == KEY_RIGHT) ns_key = NS_KEY_RIGHT;
    else if (ch == KEY_UP) ns_key = NS_KEY_UP;
    else if (ch == KEY_DOWN) ns_key = NS_KEY_DOWN;
    else if (ch == KEY_BS) ns_key = NS_KEY_DELETE_LEFT;
    else if (ch == KEY_ENTER || ch == '\r') ns_key = NS_KEY_CR;
    else if (ch == KEY_ESC) ns_key = NS_KEY_ESCAPE;
    else if (ch >= 9 && ch < 127) ns_key = ch;

    if (ns_key) {
        browser_window_key_press(a->gw->bw, ns_key);
        a->gw->dirty = true;
    }
}

static void _on_click(uint32_t ctx, int rx, int ry, uint32_t buttons) {
    (void)ctx;
    HackNSApp *a = g_ns_app;
    if (!a || !a->gw || !a->gw->bw) return;

    int top_h = _chrome_top(a);
    int bot_h = _chrome_bot(a);
    int cw = a->last_cw > 0 ? a->last_cw : 760;
    int ch = a->last_ch > 0 ? a->last_ch : 520;
    int vw = cw - NS_SCROLLBAR_W;
    int vh = ch - top_h - bot_h;
    int js_x = cw - 38;
    int go_x = cw - 78;
    int ux = 190;
    int uw = go_x - ux - 4;
    if (uw < 60) uw = 60;

    bool is_move = (buttons & BTN_MOVE) != 0;
    bool is_drag = (buttons & BTN_DRAG) != 0;
    bool is_up   = (buttons & BTN_UP) != 0;
    bool is_left = (buttons & BTN_LEFT) != 0;
    bool is_right = (buttons & BTN_RIGHT) != 0;

    /* Toolbar hits (only on fresh click) */
    if (ry >= 0 && ry < NS_TOPBAR_H && !is_move && !is_drag && !is_up) {
        if (rx >= 4 && rx < 28) {
            a->url_focused = false;
            if (browser_window_history_back_available(a->gw->bw)) {
                browser_window_history_back(a->gw->bw, false);
                _sched_pump(_now_ms(), 8);
            }
        } else if (rx >= 30 && rx < 54) {
            a->url_focused = false;
            if (browser_window_history_forward_available(a->gw->bw)) {
                browser_window_history_forward(a->gw->bw, false);
                _sched_pump(_now_ms(), 8);
            }
        } else if (rx >= 56 && rx < 80) {
            a->url_focused = false;
            browser_window_reload(a->gw->bw, false);
            _sched_pump(_now_ms(), 8);
        } else if (rx >= 82 && rx < 106) {
            a->url_focused = false;
            browser_window_stop(a->gw->bw);
        } else if (rx >= 108 && rx < 132) {
            a->url_focused = false;
            _navigate_url(a, "about:welcome");
        } else if (rx >= 134 && rx < 158) {
            a->url_focused = false;
            _bmark_add(a->gw->url, a->gw->title);
            hgw_set_status(a->gw, "Bookmarked!");
        } else if (rx >= 160 && rx < 184) {
            a->url_focused = false;
            _navigate_url(a, "about:bookmarks");
        } else if (rx >= ux && rx < ux + uw) {
            a->url_focused = true;
        } else if (rx >= go_x && rx < go_x + 36) {
            a->url_focused = false;
            _navigate_url(a, a->url_edit);
        } else if (rx >= js_x && rx < js_x + 34) {
            a->url_focused = false;
            bool next_js = !nsoption_bool(enable_javascript);
            nsoption_set_bool(enable_javascript, next_js);
            hgw_set_status(a->gw, next_js ? "JavaScript enabled" : "JavaScript disabled");
            browser_window_reload(a->gw->bw, false);
            _sched_pump(_now_ms(), 8);
        }
        a->gw->dirty = true;
        if (g_os && g_os->request_redraw) g_os->request_redraw();
        return;
    }

    /* Tab bar hits */
    if (ry >= NS_TOPBAR_H && ry < top_h && !is_move && !is_drag && !is_up) {
        int tx = 4;
        int tw = (cw - 36) / (a->tab_count > 0 ? a->tab_count : 1);
        if (tw > 160) tw = 160;
        if (tw < 60) tw = 60;
        for (int i = 0; i < a->tab_count; i++) {
            if (rx >= tx && rx < tx + tw - 2) {
                if (a->tab_count > 1 && rx >= tx + tw - 18) {
                    _close_tab(a, i);
                } else if (i != a->active_tab) {
                    _save_active_tab_url(a);
                    a->active_tab = i;
                    _sync_active_tab(a);
                    if (g_os && g_os->request_redraw) g_os->request_redraw();
                }
                return;
            }
            tx += tw;
        }
        if (a->tab_count < NS_MAX_TABS && rx >= tx + 2 && rx < tx + 26) {
            _new_tab(a, "about:welcome");
            if (g_os && g_os->request_redraw) g_os->request_redraw();
        }
        return;
    }

    /* Scrollbar drag */
    if (is_up) a->sb_dragging = false;
    if (rx >= vw && ry >= top_h && ry < top_h + vh && is_left && !is_move && !is_up) {
        a->sb_dragging = true;
    }
    if (a->sb_dragging && vh > 0 && a->gw->content_h > vh) {
        int rel_y = ry - top_h;
        if (rel_y < 0) rel_y = 0;
        if (rel_y > vh) rel_y = vh;
        int max_scroll = a->gw->content_h - vh;
        a->gw->scroll_y = (int)((long long)rel_y * max_scroll / vh);
        a->gw->dirty = true;
        if (g_os && g_os->request_redraw) g_os->request_redraw();
        return;
    }

    /* Viewport pointer dispatch */
    if (rx >= 0 && rx < vw && ry >= top_h && ry < top_h + vh) {
        int vx = rx + a->gw->scroll_x;
        int vy = (ry - top_h) + a->gw->scroll_y;
        a->last_vx = vx;
        a->last_vy = vy;

        if (!is_move && !is_drag && !is_up) a->url_focused = false;

        if (is_move || is_up) {
            a->mouse_down = false;
            browser_window_mouse_track(a->gw->bw, BROWSER_MOUSE_HOVER, vx, vy);
        } else if (is_drag && is_left) {
            browser_window_mouse_track(a->gw->bw, BROWSER_MOUSE_DRAG_1 | BROWSER_MOUSE_HOLDING_1, vx, vy);
        } else if (is_right) {
            browser_window_mouse_click(a->gw->bw, BROWSER_MOUSE_PRESS_2 | BROWSER_MOUSE_CLICK_2, vx, vy);
        } else if (is_left) {
            a->mouse_down = true;
            browser_window_mouse_click(a->gw->bw, BROWSER_MOUSE_PRESS_1 | BROWSER_MOUSE_CLICK_1, vx, vy);
            _sched_pump(_now_ms(), 8);
        }
        a->gw->dirty = true;
    }
}

static void _on_wheel(uint32_t ctx, int delta) {
    (void)ctx;
    HackNSApp *a = g_ns_app;
    if (!a || !a->gw) return;
    int step = -delta * 48;
    struct rect r = {
        .x0 = a->gw->scroll_x,
        .y0 = a->gw->scroll_y + step,
        .x1 = a->gw->scroll_x,
        .y1 = a->gw->scroll_y + step,
    };
    hgw_set_scroll(a->gw, &r);
}

static void _on_poll(uint32_t ctx, uint32_t ticks_ms) {
    (void)ctx;
    _sched_pump(ticks_ms, 8);
    hackos_js_flush_relayout();
    if (g_ns_app && g_ns_app->gw && g_ns_app->gw->dirty) {
        if (g_os && g_os->request_redraw) g_os->request_redraw();
    }
}

static void _on_close(uint32_t ctx) {
    (void)ctx;
    HackNSApp *a = g_ns_app;
    if (!a) return;

    if (g_hist_dirty) {
        _bh_save_list(NS_FN_HIST, g_hist, g_hist_cnt);
        g_hist_dirty = false;
    }
    hackos_js_cancel_relayout(NULL);

    for (int i = 0; i < a->tab_count; i++) {
        struct gui_window *tgw = a->tabs[i].gw;
        a->tabs[i].gw = NULL;
        if (tgw && tgw->bw) {
            browser_window_destroy(tgw->bw);
        }
    }
    a->gw = NULL;
    hackos_http_fetcher_cleanup();
    netsurf_exit();
    nsoption_finalise(nsoptions, nsoptions_default);
    hackos_tt_shutdown();
    guit = NULL;

    for (int i = 0; i < MAX_SCHED_ITEMS; i++) g_sched[i].used = false;
    g_bh_loaded = false;
    g_hist_dirty = false;
    g_bmark_cnt = 0;
    g_hist_cnt = 0;

    free(a->fb);
    free(a);
    g_ns_app = NULL;
}

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    hacklibc_init(os);
    memset(g_sched, 0, sizeof(g_sched));

    HackNSApp *a = (HackNSApp *)calloc(1, sizeof(*a));
    if (!a) return -1;
    a->slot_id = slot_id;
    a->last_cw = 760;
    a->last_ch = 520;
    g_ns_app = a;

    if (netsurf_register(&hackos_netsurf_table) != NSERROR_OK) {
        free(a);
        g_ns_app = NULL;
        return -2;
    }

    if (nsoption_init(hackos_set_defaults, &nsoptions, &nsoptions_default) != NSERROR_OK) {
        guit = NULL;
        free(a);
        g_ns_app = NULL;
        return -3;
    }

    const uint8_t *msg_data = NULL;
    size_t msg_len = 0;
    if (ns_embedded_res_lookup("Messages", &msg_data, &msg_len) && msg_data && msg_len > 0) {
        messages_add_from_inline(msg_data, msg_len);
    }

    if (netsurf_init(NULL) != NSERROR_OK) {
        nsoption_finalise(nsoptions, nsoptions_default);
        guit = NULL;
        free(a);
        g_ns_app = NULL;
        return -4;
    }

    bitmap_fmt_t fmt = { .layout = BITMAP_LAYOUT_B8G8R8A8, .pma = false };
    bitmap_set_format(&fmt);

    hackos_http_fetcher_register();
    hackos_stb_image_register();

    /* Optional URL handoff from netsurf.url on HackFS */
    char init_url[NS_URL_MAX];
    strcpy(init_url, "about:welcome");
    if (os && os->fs_stat && os->fs_read && os->fs_delete && os->sys_info && os->sys_info(3)) {
        HackFSStat hs;
        if (os->fs_stat("netsurf.url", &hs) == 0) {
            int rd = os->fs_read("netsurf.url", init_url, sizeof(init_url) - 1);
            os->fs_delete("netsurf.url");
            if (rd > 0) {
                init_url[rd] = '\0';
                while (rd > 0 && (init_url[rd - 1] == '\n' || init_url[rd - 1] == '\r' || init_url[rd - 1] == ' ')) {
                    init_url[--rd] = '\0';
                }
                if (!init_url[0]) strcpy(init_url, "about:welcome");
            }
        }
    }

    strncpy(a->url_edit, init_url, sizeof(a->url_edit) - 1);
    a->url_edit[sizeof(a->url_edit) - 1] = '\0';
    a->url_len = (int)strlen(a->url_edit);

    nsurl *url = NULL;
    struct browser_window *bw = NULL;
    if (nsurl_create(init_url, &url) == NSERROR_OK && url) {
        browser_window_create(BW_CREATE_HISTORY, url, NULL, NULL, &bw);
        nsurl_unref(url);
    }
    a->tabs[0].gw = a->gw;
    a->tabs[0].zoom_pct = 100;
    strncpy(a->tabs[0].url_edit, init_url, NS_URL_MAX - 1);
    a->tabs[0].url_edit[NS_URL_MAX - 1] = '\0';
    a->tabs[0].url_len = (int)strlen(a->tabs[0].url_edit);
    a->tab_count = 1;
    a->active_tab = 0;

    _sched_pump(_now_ms(), 8);

    vt->on_draw  = _on_draw;
    vt->on_key   = _on_key;
    vt->on_click = _on_click;
    vt->on_wheel = _on_wheel;
    vt->on_poll  = _on_poll;
    vt->on_close = _on_close;
    return 0;
}
