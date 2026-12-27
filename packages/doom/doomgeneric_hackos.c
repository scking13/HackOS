/*
 * HackOS 95 - DOOM Platform Glue (packages/doom/doomgeneric_hackos.c)
 * Neo-Cyber GUI wrapper & 5-function platform backend for unmodified upstream
 * ozkl/doomgeneric. Users supply their own legal IWAD (doom1.wad / freedoom1.wad).
 */
#include "hacklibc.h"
#include "fb_host.h"
#include "doomgeneric.h"

/* Evaluate HackABI key constants as integer enums BEFORE doomkeys.h redefines them! */
enum {
    HK_LEFT  = KEY_LEFT,
    HK_RIGHT = KEY_RIGHT,
    HK_UP    = KEY_UP,
    HK_DOWN  = KEY_DOWN,
    HK_ESC   = KEY_ESC,
    HK_BS    = KEY_BS,
    HK_ENTER = KEY_ENTER
};
#undef KEY_ENTER
#include "doomkeys.h"

/* Layout */
#define TOOLBAR_H 26
#define STATUS_H  20

typedef struct { int x, y, w, h; } Rect;
static int pt_in(const Rect *r, int x, int y) {
    return x >= r->x && x < (r->x + r->w) && y >= r->y && y < (r->y + r->h);
}

static FbhState g_fbh;
static uint32_t g_slot_id = 0;
static int g_started = 0;
static int g_wad_ready = 0;
static int g_paused = 0;
static int g_autorun = 0;
static char g_wad_name[32];
static uint32_t g_last_w = 648, g_last_h = 454;
static uint32_t g_start_ms = 0;
static uint32_t g_last_tick_ms = 0;
static uint32_t g_last_handoff_ms = 0;
static uint32_t g_fps_last_ms = 0;
static uint32_t g_fps_accum = 0;
static uint32_t g_fps = 0;
static uint32_t *g_fb2x = NULL;

/* Event ring buffer consumed by doomgeneric's I_GetEvent() via DG_GetKey() */
#define DG_KEY_Q 64
static unsigned char g_keyq[DG_KEY_Q];
static unsigned char g_keyp[DG_KEY_Q];
static int g_kq_r = 0, g_kq_w = 0;

/* Timed key-hold table (HackOS PS/2 delivers key-down without key-up events) */
#define MAX_HELD 16
typedef struct {
    unsigned char key;
    uint32_t until_ms;
} HeldKey;
static HeldKey g_held[MAX_HELD];

static void push_key(unsigned char pressed, unsigned char dkey) {
    int next = (g_kq_w + 1) % DG_KEY_Q;
    if (next == g_kq_r) return;
    g_keyq[g_kq_w] = dkey;
    g_keyp[g_kq_w] = pressed;
    g_kq_w = next;
}

static uint32_t cur_ms(void) {
    return (g_os && g_os->ticks_ms) ? g_os->ticks_ms() : 0;
}

void press_doom_key(unsigned char dk, uint32_t hold_ms) {
    if (!dk) return;
    uint32_t now = cur_ms();
    int free_slot = -1;
    for (int i = 0; i < MAX_HELD; i++) {
        if (g_held[i].key == dk) {
            /* Already held: extend hold timer without duplicate key-down */
            g_held[i].until_ms = now + hold_ms;
            return;
        }
        if (g_held[i].key == 0 && free_slot < 0) free_slot = i;
    }
    push_key(1, dk);
    if (free_slot >= 0) {
        g_held[free_slot].key = dk;
        g_held[free_slot].until_ms = now + hold_ms;
    } else {
        /* Fallback if table full: schedule immediate release */
        push_key(0, dk);
    }
}

static void release_expired_keys(uint32_t now) {
    for (int i = 0; i < MAX_HELD; i++) {
        if (g_held[i].key == 0) continue;
        if (g_autorun && g_held[i].key == KEY_RSHIFT) continue;
        if ((int32_t)(now - g_held[i].until_ms) >= 0) {
            push_key(0, g_held[i].key);
            g_held[i].key = 0;
            g_held[i].until_ms = 0;
        }
    }
}

static void clear_held_keys(void) {
    for (int i = 0; i < MAX_HELD; i++) {
        g_held[i].key = 0;
        g_held[i].until_ms = 0;
    }
    g_kq_r = g_kq_w = 0;
}

static void set_autorun(int on) {
    g_autorun = on ? 1 : 0;
    if (g_autorun) {
        press_doom_key(KEY_RSHIFT, 0x7FFFFFFFu);
    } else {
        for (int i = 0; i < MAX_HELD; i++) {
            if (g_held[i].key == KEY_RSHIFT) {
                g_held[i].key = 0;
                g_held[i].until_ms = 0;
                break;
            }
        }
        push_key(0, KEY_RSHIFT);
    }
}

unsigned char map_key(uint32_t ch, uint32_t *out_hold_ms) {
    uint32_t hold = 70u; /* >= 2 full 35 Hz tics for menus / discrete actions */
    unsigned char dk = 0;

    if (ch == (uint32_t)HK_ENTER || ch == '\r') { dk = KEY_ENTER; }
    else if (ch == (uint32_t)HK_ESC)            { dk = KEY_ESCAPE; }
    else if (ch == (uint32_t)HK_BS || ch == 127){ dk = KEY_BACKSPACE; }
    else if (ch == '\t')                        { dk = KEY_TAB; }
    else if (ch == (uint32_t)HK_UP || ch == 'w' || ch == 'W')    { dk = KEY_UPARROW; hold = 190u; }
    else if (ch == (uint32_t)HK_DOWN || ch == 's' || ch == 'S')  { dk = KEY_DOWNARROW; hold = 190u; }
    else if (ch == (uint32_t)HK_LEFT || ch == 'a' || ch == 'A')  { dk = KEY_LEFTARROW; hold = 190u; }
    else if (ch == (uint32_t)HK_RIGHT || ch == 'd' || ch == 'D') { dk = KEY_RIGHTARROW; hold = 190u; }
    else if (ch == 'q' || ch == 'Q' || ch == ',') { dk = KEY_STRAFE_L; hold = 190u; }
    else if (ch == 'e' || ch == 'E' || ch == '.') { dk = KEY_STRAFE_R; hold = 190u; }
    else if (ch == 'f' || ch == 'F' || ch == 'z' || ch == 'Z' || ch == 'j' || ch == 'J') { dk = KEY_FIRE; hold = 190u; }
    else if (ch == ' ' || ch == 'x' || ch == 'X' || ch == 'k' || ch == 'K') { dk = KEY_USE; hold = 120u; }
    else if (ch == '-' || ch == '_') { dk = KEY_MINUS; }
    else if (ch == '=' || ch == '+') { dk = KEY_EQUALS; }
    else if (ch >= '0' && ch <= '9') { dk = (unsigned char)ch; }
    else if (ch >= 'a' && ch <= 'z') { dk = (unsigned char)ch; }
    else if (ch >= 'A' && ch <= 'Z') { dk = (unsigned char)(ch + 32); }

    if (out_hold_ms) *out_hold_ms = hold;
    return dk;
}

/* --- Required doomgeneric 5-function platform backend --- */
void DG_Init(void) {
    g_start_ms = cur_ms();
}

void DG_DrawFrame(void) {
    /* HackOS paints from on_draw() using DG_ScreenBuffer. */
}

void DG_SleepMs(uint32_t ms) {
    if (g_os && g_os->sleep_ms) g_os->sleep_ms(ms);
}

uint32_t DG_GetTicksMs(void) {
    return cur_ms() - g_start_ms;
}

int DG_GetKey(int *pressed, unsigned char *doomKey) {
    if (g_kq_r == g_kq_w) return 0;
    *pressed = (int)g_keyp[g_kq_r];
    *doomKey = g_keyq[g_kq_r];
    g_kq_r = (g_kq_r + 1) % DG_KEY_Q;
    return 1;
}

void DG_SetWindowTitle(const char *title) {
    if (title) {
        strncpy(g_fbh.status, title, sizeof(g_fbh.status) - 1);
        g_fbh.status[sizeof(g_fbh.status) - 1] = '\0';
        if (g_os && g_os->win_set_title) g_os->win_set_title(g_slot_id, title);
    }
}

/* --- Toolbar Layout --- */
static void get_toolbar_rects(Rect *menu, Rect *save, Rect *load, Rect *run, Rect *gam, Rect *pause) {
    int bx = 6, by = 4, bh = 18, gap = 4;
    *menu  = (Rect){ bx, by, 48, bh }; bx += 48 + gap;
    *save  = (Rect){ bx, by, 48, bh }; bx += 48 + gap;
    *load  = (Rect){ bx, by, 48, bh }; bx += 48 + gap;
    *run   = (Rect){ bx, by, 44, bh }; bx += 44 + gap;
    *gam   = (Rect){ bx, by, 44, bh }; bx += 44 + gap;
    *pause = (Rect){ bx, by, 54, bh };
}

static void draw_tb_btn(int cx, int cy, const Rect *r, const char *label, int active, uint32_t accent) {
    g_os->gfx_fill_rect(cx + r->x, cy + r->y, r->w, r->h, active ? 0x001D3849u : 0x001A2230u);
    g_os->gfx_rect_outline(cx + r->x, cy + r->y, r->w, r->h, active ? accent : 0x00334155u);
    int tw = (int)strlen(label) * 8;
    int tx = cx + r->x + (r->w - tw) / 2;
    g_os->gfx_draw_string(tx, cy + r->y + 2, label, active ? accent : 0x00E2E8F0u);
}

static void start_selected_wad(const char *name) {
    strncpy(g_wad_name, name, 31);
    g_wad_name[31] = '\0';
    g_wad_ready = 1;
    g_paused = 0;
    g_fbh.show_browser = 0;
    snprintf(g_fbh.status, sizeof(g_fbh.status), "Loading %s...", g_wad_name);
}

static void handle_doom_exit(void) {
    g_exit_armed = 0;
    g_started = 0;
    g_wad_ready = 0;
    g_paused = 0;
    clear_held_keys();
    if (g_exit_code == 0) {
        if (g_os && g_os->win_close) g_os->win_close(g_slot_id);
        return;
    }
    g_fbh.show_browser = 1;
    fbh_scan_files(&g_fbh);
    strncpy(g_fbh.status, "DOOM error (check WAD)", sizeof(g_fbh.status) - 1);
    g_fbh.status[sizeof(g_fbh.status) - 1] = '\0';
}

/* --- HackOS GUI entrypoints --- */
static void on_draw(uint32_t ctx, int cx, int cy, int cw, int ch) {
    (void)ctx;
    if (!g_os) return;
    g_last_w = (uint32_t)cw;
    g_last_h = (uint32_t)ch;
    int body_h = ch - TOOLBAR_H - STATUS_H;
    if (body_h < 20) body_h = 20;
    uint32_t accent = g_os->theme_color(THM_ACCENT);

    /* Neo-Cyber frame */
    g_os->gfx_fill_rect(cx, cy, cw, ch, 0x000A0D12u);
    g_os->gfx_fill_rect(cx, cy, cw, TOOLBAR_H, 0x0011161Fu);
    g_os->gfx_hline(cx, cy + TOOLBAR_H - 1, cw, 0x0026303Fu);

    Rect r_menu, r_save, r_load, r_run, r_gam, r_pause;
    get_toolbar_rects(&r_menu, &r_save, &r_load, &r_run, &r_gam, &r_pause);
    draw_tb_btn(cx, cy, &r_menu,  "MENU", 0, accent);
    draw_tb_btn(cx, cy, &r_save,  "SAVE", 0, accent);
    draw_tb_btn(cx, cy, &r_load,  "LOAD", 0, accent);
    draw_tb_btn(cx, cy, &r_run,   "RUN",  g_autorun, accent);
    draw_tb_btn(cx, cy, &r_gam,   "GAM",  0, accent);
    draw_tb_btn(cx, cy, &r_pause, g_paused ? "PLAY" : "PAUSE", g_paused, accent);

    if (g_started) {
        char fps_buf[24];
        snprintf(fps_buf, sizeof(fps_buf), "%u FPS", (unsigned)g_fps);
        int fw = (int)strlen(fps_buf) * 8;
        if (cw > 330 + fw) {
            g_os->gfx_draw_string(cx + cw - fw - 8, cy + 6, fps_buf, 0x0038BDF8u);
        }
    } else if (cw > 420) {
        g_os->gfx_draw_string(cx + cw - 148, cy + 6, "DOOM v1.1.0", 0x0064748Bu);
    }

    if (g_started && DG_ScreenBuffer) {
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
                int oy = TOOLBAR_H + (body_h - dh) / 2;
                g_os->gfx_blit_argb(cx + ox, cy + oy, dw, dh, g_fb2x);
            }
        } else {
            int ox = (cw - DOOMGENERIC_RESX) / 2;
            int oy = TOOLBAR_H + (body_h - DOOMGENERIC_RESY) / 2;
            if (ox < 0) ox = 0;
            if (oy < TOOLBAR_H) oy = TOOLBAR_H;
            g_os->gfx_blit_argb(cx + ox, cy + oy, DOOMGENERIC_RESX, DOOMGENERIC_RESY, DG_ScreenBuffer);
        }
    } else {
        fbh_draw_browser(&g_fbh, cx, cy, 10, TOOLBAR_H + 10, cw - 20, body_h - 20);
    }

    int sy = ch - STATUS_H;
    g_os->gfx_fill_rect(cx, cy + sy, cw, STATUS_H, 0x0011161Fu);
    g_os->gfx_hline(cx, cy + sy, cw, 0x0026303Fu);
    const char *st = g_started
        ? "WASD/Arr:Move Q/E:Strafe F/LClk:Fire Spc:Use Tab:Map Esc:Menu"
        : g_fbh.status;
    g_os->gfx_draw_string_trunc(cx + 8, cy + sy + 3, st, 0x0094A3B8u, (cw - 16) / 8);
}

static void on_click(uint32_t ctx, int rx, int ry, uint32_t buttons) {
    (void)ctx;
    if (!buttons) return;

    if (ry < TOOLBAR_H && (buttons & 1u)) {
        Rect r_menu, r_save, r_load, r_run, r_gam, r_pause;
        get_toolbar_rects(&r_menu, &r_save, &r_load, &r_run, &r_gam, &r_pause);
        if (pt_in(&r_menu, rx, ry))       { press_doom_key(KEY_ESCAPE, 70u); }
        else if (pt_in(&r_save, rx, ry))  { press_doom_key(KEY_F2, 70u); }
        else if (pt_in(&r_load, rx, ry))  { press_doom_key(KEY_F3, 70u); }
        else if (pt_in(&r_run, rx, ry))   { set_autorun(!g_autorun); }
        else if (pt_in(&r_gam, rx, ry))   { press_doom_key(KEY_F11, 70u); }
        else if (pt_in(&r_pause, rx, ry)) { g_paused = !g_paused; }
        if (g_os && g_os->request_redraw) g_os->request_redraw();
        return;
    }

    if (!g_started) {
        if (!(buttons & 1u)) return;
        char sel[32];
        if (fbh_browser_click(&g_fbh, rx, ry, 10, TOOLBAR_H + 10,
                              (int)g_last_w - 20, (int)g_last_h - TOOLBAR_H - STATUS_H - 20,
                              sel, sizeof(sel)) == 2) {
            start_selected_wad(sel);
        }
        if (g_os && g_os->request_redraw) g_os->request_redraw();
        return;
    }

    /* In-game viewport mouse actions */
    if (ry >= TOOLBAR_H && ry < ((int)g_last_h - STATUS_H)) {
        if (buttons & 1u) press_doom_key(KEY_FIRE, 160u);
        if (buttons & 2u) press_doom_key(KEY_USE, 120u);
        if (g_os && g_os->request_redraw) g_os->request_redraw();
    }
}

static void on_key(uint32_t ctx, uint32_t ch, uint32_t mods) {
    (void)ctx;
    if (!g_started) {
        char sel[32];
        if (fbh_browser_key(&g_fbh, ch, sel, sizeof(sel)) == 2) {
            start_selected_wad(sel);
        }
        if (g_os && g_os->request_redraw) g_os->request_redraw();
        return;
    }

    if (mods & 1u) {
        press_doom_key(KEY_RSHIFT, 190u);
    }
    uint32_t hold = 70u;
    unsigned char dk = map_key(ch, &hold);
    if (dk) {
        press_doom_key(dk, hold);
        if (g_os && g_os->request_redraw) g_os->request_redraw();
    }
}

static void on_wheel(uint32_t ctx, int delta) {
    (void)ctx;
    if (g_started || g_fbh.file_count <= 0) return;
    if (delta > 0 && g_fbh.sel_idx > 0) g_fbh.sel_idx--;
    else if (delta < 0 && g_fbh.sel_idx < g_fbh.file_count - 1) g_fbh.sel_idx++;
    if (g_fbh.sel_idx < g_fbh.scroll) g_fbh.scroll = g_fbh.sel_idx;
    if (g_fbh.sel_idx >= g_fbh.scroll + 8) g_fbh.scroll = g_fbh.sel_idx - 7;
    if (g_os && g_os->request_redraw) g_os->request_redraw();
}

static void on_poll(uint32_t ctx, uint32_t ticks_ms) {
    (void)ctx;
    if (!g_os) return;

    /* Release expired held keys every poll tick */
    release_expired_keys(ticks_ms);

    /* Check File Manager "doom.rom" handoff every 500 ms when not yet running */
    if (!g_started && !g_wad_ready && (ticks_ms - g_last_handoff_ms) >= 500u) {
        g_last_handoff_ms = ticks_ms;
        char hand[32];
        if (fbh_check_handoff(&g_fbh, hand, sizeof(hand))) {
            start_selected_wad(hand);
            if (g_os->request_redraw) g_os->request_redraw();
        }
    }

    /* Launch DOOM inside setjmp(g_exit_jmp) guard so I_Error/exit() cannot crash HackOS */
    if (g_wad_ready && !g_started) {
        static char arg0[] = "doom";
        static char arg1[] = "-iwad";
        static char *argv[3];
        argv[0] = arg0;
        argv[1] = arg1;
        argv[2] = g_wad_name;

        g_exit_armed = 1;
        if (setjmp(g_exit_jmp) == 0) {
            doomgeneric_Create(3, argv);
            g_exit_armed = 0;
            g_started = 1;
            g_last_tick_ms = ticks_ms;
            g_fps_last_ms = ticks_ms;
            g_fps_accum = 0;
            snprintf(g_fbh.status, sizeof(g_fbh.status), "Running: %s", g_wad_name);
            if (g_os->win_set_title) g_os->win_set_title(g_slot_id, g_wad_name);
        } else {
            handle_doom_exit();
        }
        if (g_os->request_redraw) g_os->request_redraw();
        return;
    }

    if (!g_started || g_paused) return;

    /* ~35 Hz DOOM tic pacing */
    if ((ticks_ms - g_last_tick_ms) < 28u) return;
    g_last_tick_ms = ticks_ms;

    g_exit_armed = 1;
    if (setjmp(g_exit_jmp) == 0) {
        doomgeneric_Tick();
        g_exit_armed = 0;
    } else {
        handle_doom_exit();
        if (g_os->request_redraw) g_os->request_redraw();
        return;
    }

    g_fps_accum++;
    if ((ticks_ms - g_fps_last_ms) >= 1000u) {
        uint32_t elapsed = ticks_ms - g_fps_last_ms;
        g_fps = elapsed > 0 ? (g_fps_accum * 1000u) / elapsed : g_fps_accum;
        g_fps_accum = 0;
        g_fps_last_ms = ticks_ms;
    }
    if (g_os->request_redraw) g_os->request_redraw();
}

static void on_close(uint32_t ctx) {
    (void)ctx;
    g_exit_armed = 0;
    clear_held_keys();
    if (g_fb2x) { free(g_fb2x); g_fb2x = NULL; }
}

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    g_os = os;
    g_slot_id = slot_id;
    g_started = 0;
    g_wad_ready = 0;
    g_paused = 0;
    g_autorun = 0;
    g_fps = 0;
    g_fps_accum = 0;
    clear_held_keys();

    if (os && os->win_get_client) {
        int wx = 0, wy = 0, wcw = 0, wch = 0;
        if (os->win_get_client(slot_id, &wx, &wy, &wcw, &wch) == 0 && wcw > 100 && wch > 100) {
            g_last_w = (uint32_t)wcw;
            g_last_h = (uint32_t)wch;
        }
    }

    memset(&g_fbh, 0, sizeof(g_fbh));
    g_fbh.pkg_name = "DOOM";
    g_fbh.handoff_file = "doom.rom";
    g_fbh.exts = ".wad";
    g_fbh.empty_hint = "Put doom1.wad / freedoom1.wad on HackFS.";
    g_fbh.show_browser = 1;
    strncpy(g_fbh.status, "Select a .WAD file (Up/Down + Enter or Click)", sizeof(g_fbh.status) - 1);
    fbh_scan_files(&g_fbh);
    char hand[32];
    if (fbh_check_handoff(&g_fbh, hand, sizeof(hand))) {
        start_selected_wad(hand);
    }

    uint32_t now = cur_ms();
    g_last_tick_ms = now;
    g_last_handoff_ms = now;
    g_fps_last_ms = now;

    if (vt) {
        vt->on_draw  = on_draw;
        vt->on_key   = on_key;
        vt->on_click = on_click;
        vt->on_wheel = on_wheel;
        vt->on_poll  = on_poll;
        vt->on_close = on_close;
    }
    return 0;
}
