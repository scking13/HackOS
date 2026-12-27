/*
 * HackOS 95 - Image Viewer (packages/imgview/imgview.c)
 * Thin Neo-Cyber GUI wrapper around unmodified upstream nothings/stb_image.h.
 */
#include "hacklibc.h"
#include "fb_host.h"

#define STB_IMAGE_IMPLEMENTATION
#define STBI_NO_STDIO
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#define STBI_NO_THREAD_LOCALS
#define STBI_NO_SIMD
#include "stb_image.h"

static FbhState g_fbh;
static uint32_t *g_img_argb = NULL;
static int g_img_w = 0;
static int g_img_h = 0;
static int g_zoom_mode = 0; /* 0 = fit, 1 = 1:1 */
static char g_cur_name[32];
static uint32_t g_last_w = 0, g_last_h = 0;
static uint32_t *g_scaled = NULL;
static int g_sc_w = 0, g_sc_h = 0;

static void free_image(void) {
    if (g_img_argb) { free(g_img_argb); g_img_argb = NULL; }
    if (g_scaled) { free(g_scaled); g_scaled = NULL; }
    g_img_w = g_img_h = g_sc_w = g_sc_h = 0;
}

static int load_image_file(const char *name) {
    if (!g_os || !g_os->fs_stat || !g_os->fs_read) return -1;
    HackFSStat hs;
    if (g_os->fs_stat(name, &hs) != 0 || hs.size == 0 || hs.size > 4u * 1024u * 1024u) {
        snprintf(g_fbh.status, sizeof(g_fbh.status), "Bad file: %s", name);
        return -1;
    }
    unsigned char *raw = (unsigned char *)malloc(hs.size);
    if (!raw) {
        snprintf(g_fbh.status, sizeof(g_fbh.status), "Out of memory");
        return -1;
    }
    int rd = g_os->fs_read(name, raw, hs.size);
    if (rd <= 0) {
        free(raw);
        snprintf(g_fbh.status, sizeof(g_fbh.status), "Read failed: %s", name);
        return -1;
    }
    int w = 0, h = 0, comp = 0;
    unsigned char *pix = stbi_load_from_memory(raw, rd, &w, &h, &comp, 4);
    free(raw);
    if (!pix || w <= 0 || h <= 0) {
        snprintf(g_fbh.status, sizeof(g_fbh.status), "Decode error: %s", name);
        return -1;
    }
    uint32_t *argb = (uint32_t *)malloc((size_t)w * (size_t)h * 4u);
    if (!argb) {
        stbi_image_free(pix);
        snprintf(g_fbh.status, sizeof(g_fbh.status), "OOM %dx%d", w, h);
        return -1;
    }
    for (int i = 0; i < w * h; i++) {
        uint32_t r = pix[i * 4 + 0];
        uint32_t g = pix[i * 4 + 1];
        uint32_t b = pix[i * 4 + 2];
        argb[i] = (r << 16) | (g << 8) | b;
    }
    stbi_image_free(pix);

    free_image();
    g_img_argb = argb;
    g_img_w = w;
    g_img_h = h;
    strncpy(g_cur_name, name, 31);
    g_cur_name[31] = '\0';
    g_fbh.show_browser = 0;
    snprintf(g_fbh.status, sizeof(g_fbh.status), "%s  %dx%d", name, w, h);
    return 0;
}

static void build_scaled(int dw, int dh) {
    if (!g_img_argb || dw <= 0 || dh <= 0) return;
    if (g_scaled && g_sc_w == dw && g_sc_h == dh) return;
    if (g_scaled) { free(g_scaled); g_scaled = NULL; }
    g_scaled = (uint32_t *)malloc((size_t)dw * (size_t)dh * 4u);
    if (!g_scaled) return;
    g_sc_w = dw;
    g_sc_h = dh;
    for (int y = 0; y < dh; y++) {
        int sy = (int)((uint32_t)y * (uint32_t)g_img_h / (uint32_t)dh);
        if (sy >= g_img_h) sy = g_img_h - 1;
        const uint32_t *src = g_img_argb + sy * g_img_w;
        uint32_t *dst = g_scaled + y * dw;
        for (int x = 0; x < dw; x++) {
            int sx = (int)((uint32_t)x * (uint32_t)g_img_w / (uint32_t)dw);
            if (sx >= g_img_w) sx = g_img_w - 1;
            dst[x] = src[sx];
        }
    }
}

static void on_draw(uint32_t ctx, int cx, int cy, int cw, int ch) {
    (void)ctx;
    if (!g_os) return;
    g_last_w = (uint32_t)cw;
    g_last_h = (uint32_t)ch;
    int hdr_h = 26;
    int st_h = 20;
    int body_h = ch - hdr_h - st_h;
    if (body_h < 20) body_h = 20;

    /* Neo-Cyber backdrop */
    g_os->gfx_fill_rect(cx, cy, cw, ch, 0x000A0D12u);
    g_os->gfx_fill_rect(cx, cy, cw, hdr_h, 0x0011161Fu);
    g_os->gfx_hline(cx, cy + hdr_h - 1, cw, 0x0026303Fu);

    /* Toolbar buttons */
    uint32_t accent = g_os->theme_color(THM_ACCENT);
    g_os->gfx_fill_rect(cx + 6, cy + 4, 62, 18, 0x001A2230u);
    g_os->gfx_rect_outline(cx + 6, cy + 4, 62, 18, g_fbh.show_browser ? accent : 0x00334155u);
    g_os->gfx_draw_string(cx + 14, cy + 6, "FILES", 0x00E2E8F0u);

    g_os->gfx_fill_rect(cx + 74, cy + 4, 58, 18, 0x001A2230u);
    g_os->gfx_rect_outline(cx + 74, cy + 4, 58, 18, g_zoom_mode ? accent : 0x00334155u);
    g_os->gfx_draw_string(cx + 82, cy + 6, g_zoom_mode ? " 1:1" : " FIT", 0x00E2E8F0u);

    if (g_cur_name[0]) {
        g_os->gfx_draw_string_trunc(cx + 142, cy + 6, g_cur_name, 0x0038BDF8u, (cw - 150) / 8);
    }

    if (g_fbh.show_browser || !g_img_argb) {
        fbh_draw_browser(&g_fbh, cx, cy, 10, hdr_h + 10, cw - 20, body_h - 20);
    } else {
        int dw = g_img_w, dh = g_img_h;
        if (!g_zoom_mode) {
            int max_w = cw - 8;
            int max_h = body_h - 8;
            if (max_w < 16) max_w = 16;
            if (max_h < 16) max_h = 16;
            if (dw * max_h > max_w * dh) {
                dw = max_w;
                dh = (int)((uint32_t)g_img_h * (uint32_t)max_w / (uint32_t)g_img_w);
            } else {
                dh = max_h;
                dw = (int)((uint32_t)g_img_w * (uint32_t)max_h / (uint32_t)g_img_h);
            }
        }
        if (dw < 1) dw = 1;
        if (dh < 1) dh = 1;
        if (dw > cw) dw = cw;
        if (dh > body_h) dh = body_h;
        build_scaled(dw, dh);
        int ox = (cw - dw) / 2;
        int oy = hdr_h + (body_h - dh) / 2;
        if (g_scaled) {
            g_os->gfx_blit_argb(cx + ox, cy + oy, dw, dh, g_scaled);
            g_os->gfx_rect_outline(cx + ox - 1, cy + oy - 1, dw + 2, dh + 2, 0x0026303Fu);
        }
    }

    /* Status bar */
    int sy = ch - st_h;
    g_os->gfx_fill_rect(cx, cy + sy, cw, st_h, 0x0011161Fu);
    g_os->gfx_hline(cx, cy + sy, cw, 0x0026303Fu);
    g_os->gfx_draw_string_trunc(cx + 8, cy + sy + 3, g_fbh.status, 0x0094A3B8u, (cw - 16) / 8);
}

static void on_click(uint32_t ctx, int rx, int ry, uint32_t buttons) {
    (void)ctx;
    if (!(buttons & 1u)) return;
    if (ry < 26) {
        if (rx >= 6 && rx < 68) {
            g_fbh.show_browser = !g_fbh.show_browser;
            if (g_fbh.show_browser) fbh_scan_files(&g_fbh);
            return;
        }
        if (rx >= 74 && rx < 132) {
            g_zoom_mode = !g_zoom_mode;
            return;
        }
    }
    if (g_fbh.show_browser || !g_img_argb) {
        char sel[32];
        if (fbh_browser_click(&g_fbh, rx, ry, 10, 36, (int)g_last_w - 20, (int)g_last_h - 66, sel, sizeof(sel)) == 2) {
            load_image_file(sel);
        }
    }
}

static void on_key(uint32_t ctx, uint32_t ch, uint32_t mods) {
    (void)ctx; (void)mods;
    if (ch == 'o' || ch == 'O') {
        g_fbh.show_browser = !g_fbh.show_browser;
        if (g_fbh.show_browser) fbh_scan_files(&g_fbh);
        return;
    }
    if (ch == 'z' || ch == 'Z') {
        g_zoom_mode = !g_zoom_mode;
        return;
    }
    if (g_fbh.show_browser || !g_img_argb) {
        char sel[32];
        if (fbh_browser_key(&g_fbh, ch, sel, sizeof(sel)) == 2) {
            load_image_file(sel);
        }
    }
}

static void on_close(uint32_t ctx) {
    (void)ctx;
    free_image();
}

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    (void)slot_id;
    g_os = os;
    memset(&g_fbh, 0, sizeof(g_fbh));
    g_fbh.pkg_name = "IMGVIEW";
    g_fbh.handoff_file = "imgview.rom";
    g_fbh.exts = ".png;.jpg;.jpeg;.bmp;.tga;.gif;.psd";
    g_fbh.empty_hint = "No images found (.png/.jpg/.bmp/.tga/.gif).";
    g_fbh.show_browser = 1;
    strncpy(g_fbh.status, "O: Files  Z: Zoom  R: Rescan", sizeof(g_fbh.status) - 1);
    fbh_scan_files(&g_fbh);
    char hand[32];
    if (fbh_check_handoff(&g_fbh, hand, sizeof(hand))) {
        load_image_file(hand);
    }
    if (vt) {
        vt->on_draw = on_draw;
        vt->on_key = on_key;
        vt->on_click = on_click;
        vt->on_wheel = NULL;
        vt->on_poll = NULL;
        vt->on_close = on_close;
    }
    return 0;
}
