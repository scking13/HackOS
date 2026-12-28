/*
 * HackOS 95 - Spotify 95 v0.1.0
 *
 * Streams music via skserver's /spotify/ bridge (tools/barnmedia_server.py)
 * directly through HackOS Milestone 3 audio routing -> Bluetooth A2DP speaker
 * (or internal AC'97 speaker when BT is disconnected).
 *
 * Uses unmodified upstream nothings/stb_image.h (JPEG-only, zero FPU/SIMD).
 */
#include "hacklibc.h"

#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_JPEG
#define STBI_NO_STDIO
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#define STBI_NO_THREAD_LOCALS
#define STBI_NO_SIMD
#include "stb_image.h"

#define COL_BG          0x000B0F14u
#define COL_SIDE        0x000E131Au
#define COL_CARD        0x00131922u
#define COL_BORDER      0x00242E3Cu
#define COL_GREEN       0x001DB954u
#define COL_GREEN_DIM   0x0015803Du
#define COL_TEXT        0x00EDF2F7u
#define COL_DIM         0x008A99AAu
#define COL_SEL         0x001B2A38u
#define COL_WARN        0x00F59E0Bu

#define TOP_H           38
#define SIDE_W          172
#define BAR_H           84
#define ROW_H           20

#define MAX_PLAYLISTS   24
#define MAX_TRACKS      64
#define CHUNK_SZ        262144u
#define MAX_MP3_BYTES   (12u * 1024u * 1024u)

typedef struct {
    char id[40];
    char name[36];
    char source[16];
    int  count;
} SpPlaylist;

typedef struct {
    char id[24];
    char title[64];
    char artist[48];
    char album[48];
    char art_id[20];
    int  dur_sec;
} SpTrack;

typedef struct {
    char host[96];
    char search[64];
    char host_edit[96];
    int  focus;             /* 0=none, 1=search, 2=host */
    int  connected;
    int  mode_stream;       /* 0=Buffered MP3 (audio_play_mem), 1=Live HKAV */
    int  live_connect;      /* 1 when streaming /spotify/live */
    int  owns_playback;
    int  auto_next_armed;

    SpPlaylist playlists[MAX_PLAYLISTS];
    int        pl_count;
    int        sel_pl;

    SpTrack    tracks[MAX_TRACKS];
    int        tr_count;
    int        sel_tr;
    int        tr_scroll;
    int        last_click_tr;
    uint32_t   last_click_ms;

    /* Currently playing metadata */
    char       now_title[64];
    char       now_artist[48];
    char       now_album[48];
    char       now_art_id[20];
    int        now_dur_sec;
    int        now_idx;

    /* Decoded album cover art (ARGB32) */
    uint32_t  *art_argb;
    int        art_w;
    int        art_h;

    /* Downloaded MP3 buffer (buffered mode) */
    uint8_t   *mp3_buf;
    uint32_t   mp3_len;

    uint32_t   last_poll_ms;
    int        last_w;
    int        last_h;
    char       status[96];
} SpotifyApp;

static SpotifyApp *g_sp = NULL;

static int sp_ctl(uint32_t cmd, uint32_t arg1, void *arg2) {
    if (!g_os || g_os->count < 43u || !g_os->audio_ctl) return -1;
    return g_os->audio_ctl(cmd, arg1, arg2);
}

static void sp_set_status(SpotifyApp *a, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(a->status, sizeof(a->status), fmt, ap);
    va_end(ap);
}

static void url_encode(const char *src, char *dst, size_t max_len) {
    static const char hex[] = "0123456789ABCDEF";
    size_t o = 0;
    for (size_t i = 0; src[i] && o + 4 < max_len; i++) {
        unsigned char c = (unsigned char)src[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == ':') {
            dst[o++] = (char)c;
        } else {
            dst[o++] = '%';
            dst[o++] = hex[c >> 4];
            dst[o++] = hex[c & 0x0Fu];
        }
    }
    dst[o] = '\0';
}

static int split_tsv(char *line, char *cols[], int max_cols) {
    int n = 0;
    cols[n++] = line;
    for (char *p = line; *p && n < max_cols; p++) {
        if (*p == '\t') {
            *p = '\0';
            cols[n++] = p + 1;
        }
    }
    return n;
}

static void sp_free_art(SpotifyApp *a) {
    if (a->art_argb) {
        free(a->art_argb);
        a->art_argb = NULL;
    }
    a->art_w = 0;
    a->art_h = 0;
}

static void sp_free_mp3(SpotifyApp *a) {
    if (a->mp3_buf) {
        free(a->mp3_buf);
        a->mp3_buf = NULL;
    }
    a->mp3_len = 0;
}

static void sp_load_cfg(SpotifyApp *a) {
    a->host[0] = '\0';
    if (g_os && g_os->fs_read) {
        char buf[128];
        int n = g_os->fs_read("spotify.cfg", buf, sizeof(buf) - 1u);
        if (n > 0) {
            buf[n] = '\0';
            while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r' || buf[n - 1] == ' ')) {
                buf[--n] = '\0';
            }
            strncpy(a->host, buf, sizeof(a->host) - 1u);
        }
    }
    if (!a->host[0]) {
        char bhost[96];
        bhost[0] = '\0';
        int n = sp_ctl(AUDIO_CTL_GET_BARN_HOST, sizeof(bhost), bhost);
        if (n > 0 && bhost[0]) {
            strncpy(a->host, bhost, sizeof(a->host) - 1u);
        }
    }
    strncpy(a->host_edit, a->host, sizeof(a->host_edit) - 1u);
}

static void sp_save_cfg(SpotifyApp *a) {
    if (g_os && g_os->fs_write && a->host[0]) {
        (void)g_os->fs_write("spotify.cfg", a->host, (uint32_t)strlen(a->host));
    }
}

/* Stop active HKAV stream before issuing a new http_get (single global TCP socket) */
static void sp_ensure_tcp_free(SpotifyApp *a) {
    int flags = sp_ctl(AUDIO_CTL_GET_STATUS, 3u, NULL);
    if (flags > 0 && (flags & 8)) {
        (void)sp_ctl(AUDIO_CTL_STOP, 0u, NULL);
        a->live_connect = 0;
        a->auto_next_armed = 0;
    }
}

static int sp_http_get_text(SpotifyApp *a, const char *path, char *buf, uint32_t max_len) {
    if (!a->host[0] || !g_os || !g_os->http_get) return -1;
    sp_ensure_tcp_free(a);
    char url[256];
    snprintf(url, sizeof(url), "http://%s%s", a->host, path);
    int st = 0;
    int n = g_os->http_get(url, buf, max_len - 1u, &st);
    if (n < 0 || st != 200) return -1;
    buf[n] = '\0';
    return n;
}

static void sp_fetch_art(SpotifyApp *a, const char *art_id) {
    sp_free_art(a);
    if (!art_id || !art_id[0] || !a->host[0] || !g_os || !g_os->http_get) return;
    /* Do not interrupt active HKAV stream just for cover art */
    int flags = sp_ctl(AUDIO_CTL_GET_STATUS, 3u, NULL);
    if (flags > 0 && (flags & 8)) return;

    uint8_t *jpg = (uint8_t *)malloc(65536u);
    if (!jpg) return;
    char url[256];
    snprintf(url, sizeof(url), "http://%s/spotify/art?id=%s", a->host, art_id);
    int st = 0;
    int n = g_os->http_get(url, jpg, 65536u, &st);
    if (n <= 0 || st != 200) {
        free(jpg);
        return;
    }
    int w = 0, h = 0, comp = 0;
    unsigned char *pix = stbi_load_from_memory(jpg, n, &w, &h, &comp, 4);
    free(jpg);
    if (!pix || w <= 0 || h <= 0) return;

    uint32_t *argb = (uint32_t *)malloc((size_t)w * (size_t)h * 4u);
    if (!argb) {
        stbi_image_free(pix);
        return;
    }
    for (int i = 0; i < w * h; i++) {
        uint32_t r = pix[i * 4 + 0];
        uint32_t g = pix[i * 4 + 1];
        uint32_t b = pix[i * 4 + 2];
        argb[i] = (r << 16) | (g << 8) | b;
    }
    stbi_image_free(pix);
    a->art_argb = argb;
    a->art_w = w;
    a->art_h = h;
}

static void sp_parse_tracks(SpotifyApp *a, char *body) {
    a->tr_count = 0;
    a->sel_tr = 0;
    a->tr_scroll = 0;
    char *p = body;
    while (*p && a->tr_count < MAX_TRACKS) {
        char *eol = p;
        while (*eol && *eol != '\n' && *eol != '\r') eol++;
        char saved = *eol;
        *eol = '\0';
        if (*p) {
            char *cols[6];
            int nc = split_tsv(p, cols, 6);
            if (nc >= 2) {
                SpTrack *t = &a->tracks[a->tr_count++];
                memset(t, 0, sizeof(*t));
                strncpy(t->id, cols[0], sizeof(t->id) - 1u);
                strncpy(t->title, cols[1], sizeof(t->title) - 1u);
                if (nc >= 3) strncpy(t->artist, cols[2], sizeof(t->artist) - 1u);
                if (nc >= 4) strncpy(t->album, cols[3], sizeof(t->album) - 1u);
                if (nc >= 5) t->dur_sec = atoi(cols[4]);
                if (nc >= 6) strncpy(t->art_id, cols[5], sizeof(t->art_id) - 1u);
            }
        }
        if (!saved) break;
        p = eol + 1;
        while (*p == '\n' || *p == '\r') p++;
    }
}

static void sp_connect_host(SpotifyApp *a) {
    a->pl_count = 0;
    a->connected = 0;
    if (!a->host[0]) {
        sp_set_status(a, "Set skserver host (press H or click Host)");
        return;
    }
    char *buf = (char *)malloc(16384u);
    if (!buf) return;
    int n = sp_http_get_text(a, "/spotify/ping", buf, 16384u);
    if (n < 0 || !strstr(buf, "SPOTIFY_BRIDGE OK")) {
        free(buf);
        sp_set_status(a, "Cannot reach %s/spotify/ping", a->host);
        return;
    }
    a->connected = 1;
    n = sp_http_get_text(a, "/spotify/playlists", buf, 16384u);
    if (n > 0) {
        char *p = buf;
        while (*p && a->pl_count < MAX_PLAYLISTS) {
            char *eol = p;
            while (*eol && *eol != '\n' && *eol != '\r') eol++;
            char saved = *eol;
            *eol = '\0';
            if (*p) {
                char *cols[4];
                int nc = split_tsv(p, cols, 4);
                if (nc >= 2) {
                    SpPlaylist *pl = &a->playlists[a->pl_count++];
                    memset(pl, 0, sizeof(*pl));
                    strncpy(pl->id, cols[0], sizeof(pl->id) - 1u);
                    strncpy(pl->name, cols[1], sizeof(pl->name) - 1u);
                    if (nc >= 3) pl->count = atoi(cols[2]);
                    if (nc >= 4) strncpy(pl->source, cols[3], sizeof(pl->source) - 1u);
                }
            }
            if (!saved) break;
            p = eol + 1;
            while (*p == '\n' || *p == '\r') p++;
        }
    }
    free(buf);
    sp_set_status(a, "Connected to %s (%d playlists)", a->host, a->pl_count);
}

static void sp_load_playlist(SpotifyApp *a, int idx) {
    if (idx < 0 || idx >= a->pl_count) return;
    a->sel_pl = idx;
    const SpPlaylist *pl = &a->playlists[idx];
    if (strcmp(pl->id, "librespot:live") == 0) {
        /* Switch into Spotify Connect live mode */
        char *buf = (char *)malloc(1024u);
        if (buf) {
            int n = sp_http_get_text(a, "/spotify/now", buf, 1024u);
            if (n > 0) {
                char *cols[6];
                int nc = split_tsv(buf, cols, 6);
                if (nc >= 2 && cols[1][0]) strncpy(a->now_title, cols[1], sizeof(a->now_title) - 1u);
                if (nc >= 3) strncpy(a->now_artist, cols[2], sizeof(a->now_artist) - 1u);
                if (nc >= 4) strncpy(a->now_album, cols[3], sizeof(a->now_album) - 1u);
                if (nc >= 5) a->now_dur_sec = atoi(cols[4]);
                if (nc >= 6 && cols[5][0]) sp_fetch_art(a, cols[5]);
            }
            free(buf);
        }
        char url[256];
        snprintf(url, sizeof(url), "http://%s/spotify/live", a->host);
        HackAudioStreamReq req;
        req.url = url;
        req.title = a->now_title[0] ? a->now_title : "Spotify Connect";
        if (sp_ctl(AUDIO_CTL_STREAM_HKAV, 0u, &req) == 0) {
            a->live_connect = 1;
            a->owns_playback = 1;
            a->auto_next_armed = 0;
            sp_set_status(a, "Spotify Connect LIVE -> audio sink");
        } else {
            sp_set_status(a, "librespot FIFO unavailable on server");
        }
        return;
    }

    char enc[80], path[160];
    url_encode(pl->id, enc, sizeof(enc));
    snprintf(path, sizeof(path), "/spotify/playlist?id=%s", enc);
    char *buf = (char *)malloc(32768u);
    if (!buf) return;
    sp_set_status(a, "Loading %s...", pl->name);
    int n = sp_http_get_text(a, path, buf, 32768u);
    if (n > 0) {
        sp_parse_tracks(a, buf);
        sp_set_status(a, "%s: %d track(s)", pl->name, a->tr_count);
    } else {
        a->tr_count = 0;
        sp_set_status(a, "No tracks in %s", pl->name);
    }
    free(buf);
}

static void sp_do_search(SpotifyApp *a) {
    if (!a->search[0]) return;
    char enc[128], path[192];
    url_encode(a->search, enc, sizeof(enc));
    snprintf(path, sizeof(path), "/spotify/search?q=%s", enc);
    char *buf = (char *)malloc(32768u);
    if (!buf) return;
    sp_set_status(a, "Searching '%s'...", a->search);
    int n = sp_http_get_text(a, path, buf, 32768u);
    if (n > 0) {
        sp_parse_tracks(a, buf);
        sp_set_status(a, "Search '%s': %d result(s)", a->search, a->tr_count);
    } else {
        sp_set_status(a, "Search failed for '%s'", a->search);
    }
    free(buf);
}

static void sp_play_track(SpotifyApp *a, int idx) {
    if (idx < 0 || idx >= a->tr_count) return;
    const SpTrack *t = &a->tracks[idx];
    a->sel_tr = idx;
    a->now_idx = idx;
    a->live_connect = 0;
    strncpy(a->now_title, t->title, sizeof(a->now_title) - 1u);
    strncpy(a->now_artist, t->artist, sizeof(a->now_artist) - 1u);
    strncpy(a->now_album, t->album, sizeof(a->now_album) - 1u);
    strncpy(a->now_art_id, t->art_id, sizeof(a->now_art_id) - 1u);
    a->now_dur_sec = t->dur_sec;

    sp_ensure_tcp_free(a);
    sp_fetch_art(a, t->art_id);

    if (a->mode_stream) {
        char url[256];
        snprintf(url, sizeof(url), "http://%s/spotify/track?id=%s&fmt=hkav", a->host, t->id);
        HackAudioStreamReq req;
        req.url = url;
        req.title = t->title;
        if (sp_ctl(AUDIO_CTL_STREAM_HKAV, 0u, &req) == 0) {
            a->owns_playback = 1;
            a->auto_next_armed = 1;
            sp_set_status(a, "Streaming: %s", t->title);
        } else {
            sp_set_status(a, "Stream failed: %s", t->title);
        }
        return;
    }

    /* Buffered chunked MP3 mode (default: frees TCP immediately for browsing!) */
    uint8_t *pkt = (uint8_t *)malloc(CHUNK_SZ + 16u);
    if (!pkt) {
        sp_set_status(a, "Out of memory");
        return;
    }
    uint32_t off = 0;
    uint32_t total = 0;
    uint8_t *mp3 = NULL;
    int ok = 1;

    sp_set_status(a, "Buffering: %s...", t->title);
    while (1) {
        char url[256];
        snprintf(url, sizeof(url), "http://%s/spotify/chunk?id=%s&off=%u&len=%u",
                 a->host, t->id, (unsigned)off, (unsigned)CHUNK_SZ);
        int st = 0;
        int n = g_os->http_get(url, pkt, CHUNK_SZ + 8u, &st);
        if (n < 8 || st != 200) { ok = 0; break; }
        uint32_t pkt_total = (uint32_t)pkt[0] | ((uint32_t)pkt[1] << 8) |
                             ((uint32_t)pkt[2] << 16) | ((uint32_t)pkt[3] << 24);
        uint32_t chunk_len = (uint32_t)pkt[4] | ((uint32_t)pkt[5] << 8) |
                             ((uint32_t)pkt[6] << 16) | ((uint32_t)pkt[7] << 24);
        if (chunk_len == 0 || (uint32_t)(n - 8) < chunk_len) { ok = 0; break; }
        if (!mp3) {
            total = pkt_total;
            if (total == 0 || total > MAX_MP3_BYTES) total = (total > MAX_MP3_BYTES) ? MAX_MP3_BYTES : chunk_len;
            mp3 = (uint8_t *)malloc(total);
            if (!mp3) { ok = 0; break; }
        }
        uint32_t cp = chunk_len;
        if (off + cp > total) cp = total - off;
        memcpy(mp3 + off, pkt + 8, cp);
        off += cp;
        if (off >= total) break;
    }
    free(pkt);

    if (!ok || !mp3 || off == 0) {
        if (mp3) free(mp3);
        sp_set_status(a, "Failed to load: %s", t->title);
        return;
    }

    sp_free_mp3(a);
    a->mp3_buf = mp3;
    a->mp3_len = off;
    if (g_os->audio_play_mem(a->mp3_buf, a->mp3_len) == 0) {
        a->owns_playback = 1;
        a->auto_next_armed = 1;
        sp_set_status(a, "Playing: %s (%u KB)", t->title, (unsigned)(a->mp3_len / 1024u));
    } else {
        sp_set_status(a, "Decoder error: %s", t->title);
    }
}

static void fmt_mmss(int sec, char *out, size_t cap) {
    if (sec < 0) sec = 0;
    snprintf(out, cap, "%d:%02d", sec / 60, sec % 60);
}

static void draw_btn(int x, int y, int w, int h, const char *lbl, uint32_t bg, uint32_t fg, uint32_t border) {
    g_os->gfx_fill_rect(x, y, w, h, bg);
    g_os->gfx_rect_outline(x, y, w, h, border);
    int tx = x + (w - (int)strlen(lbl) * 8) / 2;
    int ty = y + (h - 14) / 2;
    g_os->gfx_draw_string_trunc(tx > x + 2 ? tx : x + 2, ty, lbl, fg, (w - 4) / 8);
}

static void app_draw(uint32_t ctx, int cx, int cy, int cw, int ch) {
    (void)ctx;
    SpotifyApp *a = g_sp;
    if (!a) return;
    a->last_w = cw;
    a->last_h = ch;

    g_os->gfx_fill_rect(cx, cy, cw, ch, COL_BG);

    /* Top Bar */
    g_os->gfx_fill_rect(cx, cy, cw, TOP_H, COL_CARD);
    g_os->gfx_hline(cx, cy + TOP_H - 1, cw, COL_BORDER);
    g_os->gfx_fill_rect(cx + 10, cy + 10, 18, 18, COL_GREEN);
    g_os->gfx_draw_string(cx + 34, cy + 12, "SPOTIFY 95", COL_GREEN);

    /* Search / Host input box */
    int box_x = cx + 126;
    int box_w = cw - 360;
    if (box_w < 120) box_w = 120;
    const char *box_txt = (a->focus == 2) ? a->host_edit : (a->search[0] ? a->search : "Search tracks (/ to type)");
    uint32_t box_fg = (a->focus == 2 || a->search[0]) ? COL_TEXT : COL_DIM;
    g_os->gfx_fill_rect(box_x, cy + 8, box_w, 22, 0x00090D12u);
    g_os->gfx_rect_outline(box_x, cy + 8, box_w, 22, a->focus ? COL_GREEN : COL_BORDER);
    g_os->gfx_draw_string_trunc(box_x + 6, cy + 11, box_txt, box_fg, (box_w - 12) / 8);

    int gx = box_x + box_w + 6;
    draw_btn(gx, cy + 8, 36, 22, a->focus == 2 ? "Set" : "Go", COL_GREEN_DIM, COL_TEXT, COL_GREEN);
    draw_btn(gx + 40, cy + 8, 62, 22, "Connect", a->live_connect ? COL_GREEN_DIM : 0x00182230u, COL_TEXT,
             a->live_connect ? COL_GREEN : COL_BORDER);
    draw_btn(gx + 106, cy + 8, 42, 22, "Host", a->focus == 2 ? COL_GREEN_DIM : 0x00182230u, COL_TEXT, COL_BORDER);

    /* Output sink badge (BT vs AC'97) */
    int sflags = sp_ctl(AUDIO_CTL_GET_STATUS, 3u, NULL);
    int is_bt = (sflags > 0 && (sflags & 2));
    int rate_khz = (sflags > 0) ? ((sflags >> 16) / 10) : 44;
    char badge[24];
    if (is_bt) snprintf(badge, sizeof(badge), "BT %dk", rate_khz);
    else snprintf(badge, sizeof(badge), "AC'97");
    draw_btn(cx + cw - 66, cy + 8, 58, 22, badge,
             is_bt ? 0x00123A25u : 0x00182230u, is_bt ? COL_GREEN : COL_DIM, is_bt ? COL_GREEN : COL_BORDER);

    /* Middle Area: Left Sidebar + Right Track Table */
    int body_y = cy + TOP_H;
    int body_h = ch - TOP_H - BAR_H;
    if (body_h < 80) body_h = 80;

    g_os->gfx_fill_rect(cx, body_y, SIDE_W, body_h, COL_SIDE);
    g_os->gfx_vline(cx + SIDE_W - 1, body_y, body_h, COL_BORDER);
    g_os->gfx_draw_string(cx + 10, body_y + 8, "LIBRARY", COL_DIM);

    for (int i = 0; i < a->pl_count; i++) {
        int ry = body_y + 26 + i * ROW_H;
        if (ry + ROW_H > body_y + body_h - 4) break;
        if (i == a->sel_pl) {
            g_os->gfx_fill_rect(cx + 4, ry, SIDE_W - 9, ROW_H - 1, COL_SEL);
            g_os->gfx_fill_rect(cx + 4, ry, 3, ROW_H - 1, COL_GREEN);
        }
        uint32_t col = (strcmp(a->playlists[i].id, "librespot:live") == 0) ? COL_GREEN : COL_TEXT;
        g_os->gfx_draw_string_trunc(cx + 12, ry + 3, a->playlists[i].name, col, 18);
    }

    /* Track table */
    int tx = cx + SIDE_W + 8;
    int tw = cw - SIDE_W - 16;
    g_os->gfx_draw_string(tx + 4, body_y + 8, "#   Title", COL_DIM);
    int art_col_x = tx + tw / 2;
    int dur_col_x = tx + tw - 48;
    g_os->gfx_draw_string(art_col_x, body_y + 8, "Artist", COL_DIM);
    g_os->gfx_draw_string(dur_col_x, body_y + 8, "Time", COL_DIM);
    g_os->gfx_hline(tx, body_y + 24, tw, COL_BORDER);

    int rows = (body_h - 30) / ROW_H;
    if (rows < 1) rows = 1;
    int max_sc = a->tr_count - rows;
    if (max_sc < 0) max_sc = 0;
    if (a->tr_scroll > max_sc) a->tr_scroll = max_sc;
    if (a->tr_scroll < 0) a->tr_scroll = 0;

    if (a->tr_count == 0) {
        g_os->gfx_draw_string_trunc(tx + 8, body_y + 42,
            a->connected ? "Pick a playlist on the left or search above."
                         : "Click [Host] to set skserver IP:8095.",
            COL_DIM, (tw - 16) / 8);
    } else {
        for (int r = 0; r < rows; r++) {
            int idx = a->tr_scroll + r;
            if (idx >= a->tr_count) break;
            const SpTrack *t = &a->tracks[idx];
            int ry = body_y + 28 + r * ROW_H;
            if (idx == a->sel_tr) {
                g_os->gfx_fill_rect(tx, ry, tw, ROW_H - 1, COL_SEL);
            }
            char num[8], dur[12];
            snprintf(num, sizeof(num), "%2d", idx + 1);
            fmt_mmss(t->dur_sec, dur, sizeof(dur));
            uint32_t tc = (idx == a->now_idx && a->owns_playback) ? COL_GREEN : COL_TEXT;
            g_os->gfx_draw_string(tx + 4, ry + 3, num, COL_DIM);
            g_os->gfx_draw_string_trunc(tx + 28, ry + 3, t->title, tc, (art_col_x - tx - 34) / 8);
            g_os->gfx_draw_string_trunc(art_col_x, ry + 3, t->artist, COL_DIM, (dur_col_x - art_col_x - 8) / 8);
            g_os->gfx_draw_string(dur_col_x, ry + 3, dur, COL_DIM);
        }
    }

    /* Bottom Now Playing Bar */
    int by = cy + ch - BAR_H;
    g_os->gfx_fill_rect(cx, by, cw, BAR_H, COL_CARD);
    g_os->gfx_hline(cx, by, cw, COL_BORDER);

    /* Album Art 68x68 */
    if (a->art_argb && a->art_w > 0 && a->art_h > 0) {
        g_os->gfx_blit_argb_scaled(a->art_argb, a->art_w, a->art_h, cx + 10, by + 8, 68, 68);
        g_os->gfx_rect_outline(cx + 10, by + 8, 68, 68, COL_BORDER);
    } else {
        g_os->gfx_fill_rect(cx + 10, by + 8, 68, 68, 0x00112218u);
        g_os->gfx_rect_outline(cx + 10, by + 8, 68, 68, COL_GREEN_DIM);
        g_os->gfx_draw_string(cx + 28, by + 35, "SP", COL_GREEN);
    }

    int info_x = cx + 88;
    int info_max = (cw / 2 - 120) / 8;
    if (info_max < 12) info_max = 12;
    g_os->gfx_draw_string_trunc(info_x, by + 12,
        a->now_title[0] ? a->now_title : "Nothing playing", COL_TEXT, info_max);
    char sub[104];
    snprintf(sub, sizeof(sub), "%s%s%s",
             a->now_artist[0] ? a->now_artist : "Spotify 95",
             a->now_album[0] ? " - " : "",
             a->now_album);
    g_os->gfx_draw_string_trunc(info_x, by + 30, sub, COL_DIM, info_max);
    g_os->gfx_draw_string_trunc(info_x, by + 54, a->status, COL_GREEN, (cw - 110) / 8);

    /* Transport buttons */
    int mid = cx + cw / 2;
    int mstate = sp_ctl(AUDIO_CTL_GET_STATUS, 0u, NULL);
    const char *pp = (mstate == 1) ? "Pause" : "Play";
    draw_btn(mid - 74, by + 10, 30, 24, "|<", 0x00182230u, COL_TEXT, COL_BORDER);
    draw_btn(mid - 40, by + 10, 56, 24, pp, COL_GREEN_DIM, COL_TEXT, COL_GREEN);
    draw_btn(mid + 20, by + 10, 30, 24, ">|", 0x00182230u, COL_TEXT, COL_BORDER);
    draw_btn(mid + 54, by + 10, 44, 24, "Stop", 0x00182230u, COL_TEXT, COL_BORDER);
    draw_btn(mid + 102, by + 10, 44, 24, a->mode_stream ? "Strm" : "Buf",
             0x00182230u, a->mode_stream ? COL_WARN : COL_TEXT, COL_BORDER);

    /* Progress bar */
    int el_ms = sp_ctl(AUDIO_CTL_GET_STATUS, 1u, NULL);
    int dur_s = sp_ctl(AUDIO_CTL_GET_STATUS, 2u, NULL);
    if (el_ms < 0) el_ms = 0;
    if (dur_s <= 0) dur_s = a->now_dur_sec;
    int px = mid - 74;
    int pw = 220;
    g_os->gfx_fill_rect(px, by + 42, pw, 6, 0x00243040u);
    if (dur_s > 0) {
        int fw = (int)(((uint32_t)(el_ms / 1000) * (uint32_t)pw) / (uint32_t)dur_s);
        if (fw > pw) fw = pw;
        if (fw > 0) g_os->gfx_fill_rect(px, by + 42, fw, 6, COL_GREEN);
    }

    /* Volume controls */
    int vol = (sflags > 0) ? ((sflags >> 8) & 0xFF) : 24;
    int muted = (sflags > 0 && (sflags & 4));
    int vx = cx + cw - 118;
    draw_btn(vx, by + 10, 24, 24, "-", 0x00182230u, COL_TEXT, COL_BORDER);
    char vtxt[12];
    snprintf(vtxt, sizeof(vtxt), muted ? "MUTE" : "V:%d", vol);
    g_os->gfx_draw_string(vx + 28, by + 14, vtxt, muted ? COL_WARN : COL_TEXT);
    draw_btn(vx + 70, by + 10, 24, 24, "+", 0x00182230u, COL_TEXT, COL_BORDER);
    draw_btn(vx + 96, by + 10, 18, 24, "M", muted ? COL_WARN : 0x00182230u, COL_TEXT, COL_BORDER);
}

static void app_key(uint32_t ctx, uint32_t ch, uint32_t mods) {
    (void)ctx; (void)mods;
    SpotifyApp *a = g_sp;
    if (!a) return;

    if (a->focus == 1 || a->focus == 2) {
        char *dst = (a->focus == 2) ? a->host_edit : a->search;
        size_t cap = (a->focus == 2) ? sizeof(a->host_edit) : sizeof(a->search);
        size_t len = strlen(dst);
        if (ch == KEY_ESC) {
            a->focus = 0;
        } else if (ch == KEY_ENTER || ch == '\r') {
            int was = a->focus;
            a->focus = 0;
            if (was == 2) {
                strncpy(a->host, a->host_edit, sizeof(a->host) - 1u);
                sp_save_cfg(a);
                sp_connect_host(a);
            } else {
                sp_do_search(a);
            }
        } else if (ch == KEY_BS) {
            if (len > 0) dst[len - 1] = '\0';
        } else if (ch >= 32 && ch < 127 && len + 1 < cap) {
            dst[len] = (char)ch;
            dst[len + 1] = '\0';
        }
        g_os->request_redraw();
        return;
    }

    if (ch == '/') {
        a->focus = 1;
    } else if (ch == 'h' || ch == 'H') {
        a->focus = 2;
        strncpy(a->host_edit, a->host, sizeof(a->host_edit) - 1u);
    } else if (ch == ' ') {
        (void)sp_ctl(AUDIO_CTL_PAUSE, 2u, NULL);
    } else if (ch == KEY_ENTER || ch == '\r') {
        sp_play_track(a, a->sel_tr);
    } else if (ch == 'n' || ch == 'N') {
        if (a->now_idx + 1 < a->tr_count) sp_play_track(a, a->now_idx + 1);
    } else if (ch == 'p' || ch == 'P') {
        if (a->now_idx > 0) sp_play_track(a, a->now_idx - 1);
    } else if (ch == 's' || ch == 'S') {
        a->mode_stream ^= 1;
    } else if (ch == 'm' || ch == 'M') {
        (void)sp_ctl(AUDIO_CTL_SET_VOL, 0x100u, NULL);
    } else if (ch == '+' || ch == '=') {
        int f = sp_ctl(AUDIO_CTL_GET_STATUS, 3u, NULL);
        int v = (f > 0) ? ((f >> 8) & 0xFF) : 24;
        (void)sp_ctl(AUDIO_CTL_SET_VOL, (uint32_t)(v + 2 > 31 ? 31 : v + 2), NULL);
    } else if (ch == '-') {
        int f = sp_ctl(AUDIO_CTL_GET_STATUS, 3u, NULL);
        int v = (f > 0) ? ((f >> 8) & 0xFF) : 24;
        (void)sp_ctl(AUDIO_CTL_SET_VOL, (uint32_t)(v > 2 ? v - 2 : 0), NULL);
    } else if (ch == KEY_UP && a->sel_tr > 0) {
        a->sel_tr--;
        if (a->sel_tr < a->tr_scroll) a->tr_scroll = a->sel_tr;
    } else if (ch == KEY_DOWN && a->sel_tr + 1 < a->tr_count) {
        a->sel_tr++;
    } else {
        return;
    }
    g_os->request_redraw();
}

static void app_click(uint32_t ctx, int rx, int ry, uint32_t buttons) {
    (void)ctx;
    if (!(buttons & 1u)) return;
    SpotifyApp *a = g_sp;
    if (!a) return;

    int cw = a->last_w;
    int ch = a->last_h;

    if (ry < TOP_H) {
        int box_x = 126;
        int box_w = cw - 360;
        if (box_w < 120) box_w = 120;
        int gx = box_x + box_w + 6;
        if (rx >= box_x && rx < box_x + box_w) {
            if (a->focus == 0) a->focus = 1;
        } else if (rx >= gx && rx < gx + 36) {
            if (a->focus == 2) {
                strncpy(a->host, a->host_edit, sizeof(a->host) - 1u);
                sp_save_cfg(a);
                a->focus = 0;
                sp_connect_host(a);
            } else {
                a->focus = 0;
                sp_do_search(a);
            }
        } else if (rx >= gx + 40 && rx < gx + 102) {
            for (int i = 0; i < a->pl_count; i++) {
                if (strcmp(a->playlists[i].id, "librespot:live") == 0) {
                    sp_load_playlist(a, i);
                    break;
                }
            }
        } else if (rx >= gx + 106 && rx < gx + 148) {
            a->focus = 2;
            strncpy(a->host_edit, a->host, sizeof(a->host_edit) - 1u);
        }
        g_os->request_redraw();
        return;
    }

    int by = ch - BAR_H;
    if (ry >= by) {
        int mid = cw / 2;
        int vx = cw - 118;
        if (ry >= by + 10 && ry <= by + 34) {
            if (rx >= mid - 74 && rx < mid - 44) {
                if (a->now_idx > 0) sp_play_track(a, a->now_idx - 1);
            } else if (rx >= mid - 40 && rx < mid + 16) {
                (void)sp_ctl(AUDIO_CTL_PAUSE, 2u, NULL);
            } else if (rx >= mid + 20 && rx < mid + 50) {
                if (a->now_idx + 1 < a->tr_count) sp_play_track(a, a->now_idx + 1);
            } else if (rx >= mid + 54 && rx < mid + 98) {
                (void)sp_ctl(AUDIO_CTL_STOP, 0u, NULL);
                a->auto_next_armed = 0;
                a->live_connect = 0;
            } else if (rx >= mid + 102 && rx < mid + 146) {
                a->mode_stream ^= 1;
            } else if (rx >= vx && rx < vx + 24) {
                int f = sp_ctl(AUDIO_CTL_GET_STATUS, 3u, NULL);
                int v = (f > 0) ? ((f >> 8) & 0xFF) : 24;
                (void)sp_ctl(AUDIO_CTL_SET_VOL, (uint32_t)(v > 2 ? v - 2 : 0), NULL);
            } else if (rx >= vx + 70 && rx < vx + 94) {
                int f = sp_ctl(AUDIO_CTL_GET_STATUS, 3u, NULL);
                int v = (f > 0) ? ((f >> 8) & 0xFF) : 24;
                (void)sp_ctl(AUDIO_CTL_SET_VOL, (uint32_t)(v + 2 > 31 ? 31 : v + 2), NULL);
            } else if (rx >= vx + 96 && rx < vx + 114) {
                (void)sp_ctl(AUDIO_CTL_SET_VOL, 0x100u, NULL);
            }
        }
        g_os->request_redraw();
        return;
    }

    /* Sidebar click */
    if (rx < SIDE_W) {
        int idx = (ry - TOP_H - 26) / ROW_H;
        if (idx >= 0 && idx < a->pl_count) {
            sp_load_playlist(a, idx);
            g_os->request_redraw();
        }
        return;
    }

    /* Track row click / double-click */
    int idx = a->tr_scroll + (ry - TOP_H - 28) / ROW_H;
    if (idx >= 0 && idx < a->tr_count) {
        uint32_t now = g_os->ticks_ms();
        int dbl = (idx == a->last_click_tr && (now - a->last_click_ms) < 450u);
        a->sel_tr = idx;
        a->last_click_tr = idx;
        a->last_click_ms = now;
        if (dbl) sp_play_track(a, idx);
        g_os->request_redraw();
    }
}

static void app_wheel(uint32_t ctx, int delta) {
    (void)ctx;
    SpotifyApp *a = g_sp;
    if (!a) return;
    a->tr_scroll -= delta;
    if (a->tr_scroll < 0) a->tr_scroll = 0;
    g_os->request_redraw();
}

static void app_poll(uint32_t ctx, uint32_t ticks_ms) {
    (void)ctx;
    SpotifyApp *a = g_sp;
    if (!a) return;
    if ((ticks_ms - a->last_poll_ms) < 250u) return;
    a->last_poll_ms = ticks_ms;

    if (a->live_connect) {
        char meta[256];
        int n = sp_ctl(AUDIO_CTL_GET_META, sizeof(meta), meta);
        if (n > 0 && meta[0]) {
            char *cols[4];
            int nc = split_tsv(meta, cols, 4);
            if (nc >= 1 && cols[0][0] && strcmp(cols[0], a->now_title) != 0) {
                strncpy(a->now_title, cols[0], sizeof(a->now_title) - 1u);
                if (nc >= 2) strncpy(a->now_artist, cols[1], sizeof(a->now_artist) - 1u);
                if (nc >= 3) strncpy(a->now_album, cols[2], sizeof(a->now_album) - 1u);
                if (nc >= 4) a->now_dur_sec = atoi(cols[3]);
                g_os->request_redraw();
            }
        }
    } else if (a->auto_next_armed) {
        int st = sp_ctl(AUDIO_CTL_GET_STATUS, 0u, NULL);
        if (st == 0) {
            a->auto_next_armed = 0;
            if (a->now_idx + 1 < a->tr_count) {
                sp_play_track(a, a->now_idx + 1);
            }
            g_os->request_redraw();
        }
    }
}

static void app_close(uint32_t ctx) {
    (void)ctx;
    if (!g_sp) return;
    if (g_sp->live_connect) {
        (void)sp_ctl(AUDIO_CTL_STOP, 0u, NULL);
    }
    sp_free_art(g_sp);
    sp_free_mp3(g_sp);
    free(g_sp);
    g_sp = NULL;
}

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    (void)slot_id;
    hacklibc_init(os);
    g_sp = (SpotifyApp *)calloc(1, sizeof(SpotifyApp));
    if (!g_sp) return 1;

    g_sp->last_w = 720;
    g_sp->last_h = 480;
    g_sp->now_idx = -1;
    g_sp->last_click_tr = -1;
    sp_load_cfg(g_sp);
    if (g_sp->host[0]) {
        sp_connect_host(g_sp);
        if (g_sp->pl_count > 1) {
            sp_load_playlist(g_sp, 1); /* default to Local Music or Liked Songs */
        }
    } else {
        sp_set_status(g_sp, "Click [Host] (or press H) to set skserver:8095");
    }

    vt->on_draw  = app_draw;
    vt->on_key   = app_key;
    vt->on_click = app_click;
    vt->on_wheel = app_wheel;
    vt->on_poll  = app_poll;
    vt->on_close = app_close;
    return 0;
}
