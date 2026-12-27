/*
 * HackOS 95 - NES Emulator (packages/nes/nes_hackos.c)
 * Thin Neo-Cyber GUI wrapper around unmodified upstream kgabis/agnes.
 */
#include "hacklibc.h"
#include "fb_host.h"
#include "agnes.h"

static FbhState g_fbh;
static agnes_t *g_nes = NULL;
static uint8_t *g_rom_buf = NULL;
static uint32_t g_rom_size = 0;
static agnes_input_t g_pad;
static uint32_t *g_fb1 = NULL;
static uint32_t *g_fb2 = NULL;
static uint32_t g_last_w = 0, g_last_h = 0;
static uint32_t g_last_ms = 0;
static int g_paused = 0;
static int g_loaded = 0;
static int g_key_ttl[8]; /* decay timers since HackOS delivers key-down events */

static void free_rom(void) {
    if (g_rom_buf) { free(g_rom_buf); g_rom_buf = NULL; }
    g_rom_size = 0;
    g_loaded = 0;
}

static int load_nes_file(const char *name) {
    if (!g_os || !g_os->fs_stat || !g_os->fs_read) return -1;
    HackFSStat hs;
    if (g_os->fs_stat(name, &hs) != 0 || hs.size < 16 || hs.size > 2u * 1024u * 1024u) {
        snprintf(g_fbh.status, sizeof(g_fbh.status), "Bad ROM: %s", name);
        return -1;
    }
    uint8_t *buf = (uint8_t *)malloc(hs.size);
    if (!buf) {
        snprintf(g_fbh.status, sizeof(g_fbh.status), "OOM loading ROM");
        return -1;
    }
    int rd = g_os->fs_read(name, buf, hs.size);
    if (rd <= 16) {
        free(buf);
        snprintf(g_fbh.status, sizeof(g_fbh.status), "Read failed: %s", name);
        return -1;
    }
    if (!g_nes) g_nes = agnes_make();
    if (!g_nes) {
        free(buf);
        snprintf(g_fbh.status, sizeof(g_fbh.status), "agnes_make OOM");
        return -1;
    }
    if (!agnes_load_ines_data(g_nes, buf, (size_t)rd)) {
        free(buf);
        snprintf(g_fbh.status, sizeof(g_fbh.status), "Unsupported mapper: %s", name);
        return -1;
    }
    free_rom();
    g_rom_buf = buf;
    g_rom_size = (uint32_t)rd;
    g_loaded = 1;
    g_paused = 0;
    g_fbh.show_browser = 0;
    snprintf(g_fbh.status, sizeof(g_fbh.status), "%s  (%uK)", name, (unsigned)((hs.size + 512u) / 1024u));
    return 0;
}

static void step_input(void) {
    for (int i = 0; i < 8; i++) {
        if (g_key_ttl[i] > 0) g_key_ttl[i]--;
    }
    g_pad.up     = g_key_ttl[0] > 0;
    g_pad.down   = g_key_ttl[1] > 0;
    g_pad.left   = g_key_ttl[2] > 0;
    g_pad.right  = g_key_ttl[3] > 0;
    g_pad.a      = g_key_ttl[4] > 0;
    g_pad.b      = g_key_ttl[5] > 0;
    g_pad.start  = g_key_ttl[6] > 0;
    g_pad.select = g_key_ttl[7] > 0;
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

    g_os->gfx_fill_rect(cx, cy, cw, ch, 0x000A0D12u);
    g_os->gfx_fill_rect(cx, cy, cw, hdr_h, 0x0011161Fu);
    g_os->gfx_hline(cx, cy + hdr_h - 1, cw, 0x0026303Fu);

    uint32_t accent = g_os->theme_color(THM_ACCENT);
    g_os->gfx_fill_rect(cx + 6, cy + 4, 58, 18, 0x001A2230u);
    g_os->gfx_rect_outline(cx + 6, cy + 4, 58, 18, g_fbh.show_browser ? accent : 0x00334155u);
    g_os->gfx_draw_string(cx + 14, cy + 6, "ROMS", 0x00E2E8F0u);

    g_os->gfx_fill_rect(cx + 70, cy + 4, 58, 18, 0x001A2230u);
    g_os->gfx_rect_outline(cx + 70, cy + 4, 58, 18, g_paused ? accent : 0x00334155u);
    g_os->gfx_draw_string(cx + 76, cy + 6, g_paused ? " PLAY" : "PAUSE", 0x00E2E8F0u);

    if (g_loaded && !g_fbh.show_browser) {
        uint32_t now = g_os->ticks_ms ? g_os->ticks_ms() : 0;
        if (!g_paused && (now - g_last_ms >= 16u)) {
            g_last_ms = now;
            step_input();
            agnes_set_input(g_nes, &g_pad, NULL);
            agnes_next_frame(g_nes);
        }
        if (!g_fb1) g_fb1 = (uint32_t *)malloc(AGNES_SCREEN_WIDTH * AGNES_SCREEN_HEIGHT * sizeof(uint32_t));
        if (g_fb1) {
            for (int y = 0; y < AGNES_SCREEN_HEIGHT; y++) {
                for (int x = 0; x < AGNES_SCREEN_WIDTH; x++) {
                    agnes_color_t c = agnes_get_screen_pixel(g_nes, x, y);
                    g_fb1[y * AGNES_SCREEN_WIDTH + x] = ((uint32_t)c.r << 16) | ((uint32_t)c.g << 8) | c.b;
                }
            }
            if (cw >= AGNES_SCREEN_WIDTH * 2 && body_h >= AGNES_SCREEN_HEIGHT * 2) {
                if (!g_fb2) g_fb2 = (uint32_t *)malloc((AGNES_SCREEN_WIDTH * 2) * (AGNES_SCREEN_HEIGHT * 2) * sizeof(uint32_t));
                if (g_fb2) {
                    int dw = AGNES_SCREEN_WIDTH * 2;
                    int dh = AGNES_SCREEN_HEIGHT * 2;
                    for (int y = 0; y < AGNES_SCREEN_HEIGHT; y++) {
                        const uint32_t *src = g_fb1 + y * AGNES_SCREEN_WIDTH;
                        uint32_t *r0 = g_fb2 + (y * 2) * dw;
                        uint32_t *r1 = r0 + dw;
                        for (int x = 0; x < AGNES_SCREEN_WIDTH; x++) {
                            uint32_t p = src[x];
                            r0[x * 2] = p; r0[x * 2 + 1] = p;
                            r1[x * 2] = p; r1[x * 2 + 1] = p;
                        }
                    }
                    int ox = (cw - dw) / 2;
                    int oy = hdr_h + (body_h - dh) / 2;
                    g_os->gfx_blit_argb(cx + ox, cy + oy, dw, dh, g_fb2);
                }
            } else {
                int ox = (cw - AGNES_SCREEN_WIDTH) / 2;
                int oy = hdr_h + (body_h - AGNES_SCREEN_HEIGHT) / 2;
                if (ox < 0) ox = 0;
                if (oy < hdr_h) oy = hdr_h;
                g_os->gfx_blit_argb(cx + ox, cy + oy, AGNES_SCREEN_WIDTH, AGNES_SCREEN_HEIGHT, g_fb1);
            }
        }
    } else {
        fbh_draw_browser(&g_fbh, cx, cy, 10, hdr_h + 10, cw - 20, body_h - 20);
    }

    int sy = ch - st_h;
    g_os->gfx_fill_rect(cx, cy + sy, cw, st_h, 0x0011161Fu);
    g_os->gfx_hline(cx, cy + sy, cw, 0x0026303Fu);
    g_os->gfx_draw_string_trunc(cx + 8, cy + sy + 3, g_fbh.status, 0x0094A3B8u, (cw - 16) / 8);
}

static void on_click(uint32_t ctx, int rx, int ry, uint32_t buttons) {
    (void)ctx;
    if (!(buttons & 1u)) return;
    if (ry < 26) {
        if (rx >= 6 && rx < 64) {
            g_fbh.show_browser = !g_fbh.show_browser;
            if (g_fbh.show_browser) fbh_scan_files(&g_fbh);
            return;
        }
        if (rx >= 70 && rx < 128) {
            g_paused = !g_paused;
            return;
        }
    }
    if (g_fbh.show_browser || !g_loaded) {
        char sel[32];
        if (fbh_browser_click(&g_fbh, rx, ry, 10, 36, (int)g_last_w - 20, (int)g_last_h - 66, sel, sizeof(sel)) == 2) {
            load_nes_file(sel);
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
    if (ch == 'p' || ch == 'P') {
        g_paused = !g_paused;
        return;
    }
    if (g_fbh.show_browser || !g_loaded) {
        char sel[32];
        if (fbh_browser_key(&g_fbh, ch, sel, sizeof(sel)) == 2) {
            load_nes_file(sel);
        }
        return;
    }
    if (ch == KEY_UP)    g_key_ttl[0] = 6;
    if (ch == KEY_DOWN)  g_key_ttl[1] = 6;
    if (ch == KEY_LEFT)  g_key_ttl[2] = 6;
    if (ch == KEY_RIGHT) g_key_ttl[3] = 6;
    if (ch == 'z' || ch == 'Z') g_key_ttl[4] = 6;
    if (ch == 'x' || ch == 'X') g_key_ttl[5] = 6;
    if (ch == KEY_ENTER) g_key_ttl[6] = 6;
    if (ch == ' ' || ch == '\t') g_key_ttl[7] = 6;
}

static void on_close(uint32_t ctx) {
    (void)ctx;
    free_rom();
    if (g_nes) { agnes_destroy(g_nes); g_nes = NULL; }
    if (g_fb1) { free(g_fb1); g_fb1 = NULL; }
    if (g_fb2) { free(g_fb2); g_fb2 = NULL; }
}

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    (void)slot_id;
    g_os = os;
    memset(&g_fbh, 0, sizeof(g_fbh));
    memset(&g_pad, 0, sizeof(g_pad));
    memset(g_key_ttl, 0, sizeof(g_key_ttl));
    g_fbh.pkg_name = "NES";
    g_fbh.handoff_file = "nes.rom";
    g_fbh.exts = ".nes";
    g_fbh.empty_hint = "No .nes ROMs found on HackFS.";
    g_fbh.show_browser = 1;
    strncpy(g_fbh.status, "Arrows:Move Z:A X:B Enter:Start O:ROMs", sizeof(g_fbh.status) - 1);
    fbh_scan_files(&g_fbh);
    char hand[32];
    if (fbh_check_handoff(&g_fbh, hand, sizeof(hand))) {
        load_nes_file(hand);
    }
    if (!g_fb1) g_fb1 = (uint32_t *)malloc(AGNES_SCREEN_WIDTH * AGNES_SCREEN_HEIGHT * sizeof(uint32_t));
    if (!g_fb2) g_fb2 = (uint32_t *)malloc((AGNES_SCREEN_WIDTH * 2) * (AGNES_SCREEN_HEIGHT * 2) * sizeof(uint32_t));
    g_last_ms = os && os->ticks_ms ? os->ticks_ms() : 0;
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
