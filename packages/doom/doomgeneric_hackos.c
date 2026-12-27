/*
 * HackOS 95 - DOOM Platform Glue (packages/doom/doomgeneric_hackos.c)
 * Thin 5-function platform backend for unmodified upstream ozkl/doomgeneric.
 * Users supply their own legal IWAD (doom1.wad / doom.wad / freedoom1.wad).
 */
#include "hacklibc.h"
#include "fb_host.h"
#include "doomgeneric.h"
/* Avoid KEY_ENTER macro collision between HackABI and doomkeys.h */
#define HACKOS_KEY_UP    KEY_UP
#define HACKOS_KEY_DOWN  KEY_DOWN
#define HACKOS_KEY_LEFT  KEY_LEFT
#define HACKOS_KEY_RIGHT KEY_RIGHT
#define HACKOS_KEY_ENTER KEY_ENTER
#undef KEY_ENTER
#include "doomkeys.h"

static FbhState g_fbh;
static int g_started = 0;
static int g_wad_ready = 0;
static char g_wad_name[32];
static uint32_t g_last_w = 644, g_last_h = 446;
static uint32_t g_start_ms = 0;
static uint32_t *g_fb2x = NULL;

#define DG_KEY_Q 32
static unsigned short g_keyq[DG_KEY_Q];
static unsigned char g_keyp[DG_KEY_Q];
static int g_kq_r = 0, g_kq_w = 0;

static void push_key(unsigned char pressed, unsigned short dkey) {
    int next = (g_kq_w + 1) % DG_KEY_Q;
    if (next == g_kq_r) return;
    g_keyq[g_kq_w] = dkey;
    g_keyp[g_kq_w] = pressed;
    g_kq_w = next;
}

static unsigned short map_key(uint32_t ch) {
    if (ch == HACKOS_KEY_UP || ch == 'w' || ch == 'W')    return KEY_UPARROW;
    if (ch == HACKOS_KEY_DOWN || ch == 's' || ch == 'S')  return KEY_DOWNARROW;
    if (ch == HACKOS_KEY_LEFT || ch == 'a' || ch == 'A')  return KEY_LEFTARROW;
    if (ch == HACKOS_KEY_RIGHT || ch == 'd' || ch == 'D') return KEY_RIGHTARROW;
    if (ch == HACKOS_KEY_ENTER) return KEY_ENTER;
    if (ch == 27)        return KEY_ESCAPE;
    if (ch == ' ')       return KEY_USE;
    if (ch == 'f' || ch == 'F' || ch == '\t') return KEY_FIRE;
    if (ch >= 'a' && ch <= 'z') return (unsigned short)ch;
    if (ch >= '0' && ch <= '9') return (unsigned short)ch;
    return 0;
}

/* --- Required doomgeneric 5-function platform backend --- */
void DG_Init(void) {
    g_start_ms = (g_os && g_os->ticks_ms) ? g_os->ticks_ms() : 0;
}

void DG_DrawFrame(void) {
    /* HackOS paints from on_draw() using DG_ScreenBuffer. */
}

void DG_SleepMs(uint32_t ms) {
    if (g_os && g_os->sleep_ms) g_os->sleep_ms(ms);
}

uint32_t DG_GetTicksMs(void) {
    if (!g_os || !g_os->ticks_ms) return 0;
    return g_os->ticks_ms() - g_start_ms;
}

int DG_GetKey(int *pressed, unsigned char *doomKey) {
    if (g_kq_r == g_kq_w) return 0;
    *pressed = (int)g_keyp[g_kq_r];
    *doomKey = (unsigned char)g_keyq[g_kq_r];
    g_kq_r = (g_kq_r + 1) % DG_KEY_Q;
    return 1;
}

void DG_SetWindowTitle(const char *title) {
    if (title) {
        strncpy(g_fbh.status, title, sizeof(g_fbh.status) - 1);
        g_fbh.status[sizeof(g_fbh.status) - 1] = '\0';
    }
}

/* --- HackOS GUI entrypoints --- */
static void on_draw(uint32_t ctx, int cx, int cy, int cw, int ch) {
    (void)ctx;
    if (!g_os) return;
    g_last_w = (uint32_t)cw;
    g_last_h = (uint32_t)ch;
    int hdr_h = 24, st_h = 20;
    int body_h = ch - hdr_h - st_h;

    g_os->gfx_fill_rect(cx, cy, cw, ch, 0x000A0D12u);
    g_os->gfx_fill_rect(cx, cy, cw, hdr_h, 0x0011161Fu);
    g_os->gfx_hline(cx, cy + hdr_h - 1, cw, 0x0026303Fu);
    g_os->gfx_draw_string(cx + 8, cy + 5, "DOOM (doomgeneric)", 0x0038BDF8u);

    if (g_wad_ready && !g_started) {
        static char arg0[] = "doom";
        static char arg1[] = "-iwad";
        static char *argv[3];
        argv[0] = arg0;
        argv[1] = arg1;
        argv[2] = g_wad_name;
        doomgeneric_Create(3, argv);
        g_started = 1;
        snprintf(g_fbh.status, sizeof(g_fbh.status), "Running: %s", g_wad_name);
    }

    if (g_started && DG_ScreenBuffer) {
        doomgeneric_Tick();
        int dw = DOOMGENERIC_RESX * 2;
        int dh = DOOMGENERIC_RESY * 2;
        if (cw >= dw && body_h >= dh) {
            if (!g_fb2x) g_fb2x = (uint32_t *)malloc((size_t)dw * (size_t)dh * sizeof(uint32_t));
            if (g_fb2x) {
                for (int y = 0; y < DOOMGENERIC_RESY; y++) {
                    const uint32_t *src = DG_ScreenBuffer + y * DOOMGENERIC_RESX;
                    uint32_t *r0 = g_fb2x + (y * 2) * dw;
                    uint32_t *r1 = r0 + dw;
                    for (int x = 0; x < DOOMGENERIC_RESX; x++) {
                        uint32_t p = src[x];
                        r0[x * 2] = p; r0[x * 2 + 1] = p;
                        r1[x * 2] = p; r1[x * 2 + 1] = p;
                    }
                }
                int ox = (cw - dw) / 2;
                int oy = hdr_h + (body_h - dh) / 2;
                g_os->gfx_blit_argb(cx + ox, cy + oy, dw, dh, g_fb2x);
            }
        } else {
            int ox = (cw - DOOMGENERIC_RESX) / 2;
            int oy = hdr_h + (body_h - DOOMGENERIC_RESY) / 2;
            if (ox < 0) ox = 0;
            if (oy < hdr_h) oy = hdr_h;
            g_os->gfx_blit_argb(cx + ox, cy + oy, DOOMGENERIC_RESX, DOOMGENERIC_RESY, DG_ScreenBuffer);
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
    if (!g_started) {
        char sel[32];
        if (fbh_browser_click(&g_fbh, rx, ry, 10, 34, (int)g_last_w - 20, (int)g_last_h - 64, sel, sizeof(sel)) == 2) {
            strncpy(g_wad_name, sel, 31);
            g_wad_name[31] = '\0';
            g_wad_ready = 1;
            g_fbh.show_browser = 0;
        }
    }
}

static void on_key(uint32_t ctx, uint32_t ch, uint32_t mods) {
    (void)ctx; (void)mods;
    if (!g_started) {
        char sel[32];
        if (fbh_browser_key(&g_fbh, ch, sel, sizeof(sel)) == 2) {
            strncpy(g_wad_name, sel, 31);
            g_wad_name[31] = '\0';
            g_wad_ready = 1;
            g_fbh.show_browser = 0;
        }
        return;
    }
    unsigned short dk = map_key(ch);
    if (dk) {
        push_key(1, dk);
        push_key(0, dk);
    }
}

static void on_close(uint32_t ctx) {
    (void)ctx;
    if (g_fb2x) { free(g_fb2x); g_fb2x = NULL; }
}

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    (void)slot_id;
    g_os = os;
    memset(&g_fbh, 0, sizeof(g_fbh));
    g_fbh.pkg_name = "DOOM";
    g_fbh.handoff_file = "doom.rom";
    g_fbh.exts = ".wad";
    g_fbh.empty_hint = "Put doom1.wad / freedoom1.wad on HackFS.";
    g_fbh.show_browser = 1;
    strncpy(g_fbh.status, "Select a .WAD file to launch DOOM", sizeof(g_fbh.status) - 1);
    fbh_scan_files(&g_fbh);
    char hand[32];
    if (fbh_check_handoff(&g_fbh, hand, sizeof(hand))) {
        strncpy(g_wad_name, hand, 31);
        g_wad_name[31] = '\0';
        g_wad_ready = 1;
        g_fbh.show_browser = 0;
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
