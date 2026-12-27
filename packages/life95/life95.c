/*
 * HackOS 95 - Conway's Life 95 (100% C Tier 2 GUI Package)
 * Built as a relocatable ELF32 ET_DYN PIE linked against sdk/hacklibc.c.
 */
#include "hacklibc.h"

#define GRID_W 32
#define GRID_H 22
#define CELL_PX 10
#define BOARD_X 14
#define BOARD_Y 40

typedef struct {
    uint8_t cells[GRID_H][GRID_W];
    uint8_t next[GRID_H][GRID_W];
    uint32_t gen;
    uint32_t alive;
    uint32_t last_ms;
    int running;
} LifeState;

static LifeState *g_life = 0;

static void life_count_alive(LifeState *s) {
    uint32_t c = 0;
    for (int y = 0; y < GRID_H; y++) {
        for (int x = 0; x < GRID_W; x++) {
            c += (s->cells[y][x] != 0);
        }
    }
    s->alive = c;
}

static void life_seed_demo(LifeState *s) {
    memset(s->cells, 0, sizeof(s->cells));
    /* Classic Glider */
    s->cells[2][3] = 1; s->cells[3][4] = 1;
    s->cells[4][2] = 1; s->cells[4][3] = 1; s->cells[4][4] = 1;
    /* R-pentomino */
    s->cells[10][16] = 1; s->cells[10][17] = 1;
    s->cells[11][15] = 1; s->cells[11][16] = 1;
    s->cells[12][16] = 1;
    /* Blinker */
    s->cells[16][6] = 1; s->cells[16][7] = 1; s->cells[16][8] = 1;
    s->gen = 0;
    life_count_alive(s);
}

static void life_randomize(LifeState *s) {
    for (int y = 0; y < GRID_H; y++) {
        for (int x = 0; x < GRID_W; x++) {
            s->cells[y][x] = (uint8_t)((rand() % 4) == 0);
        }
    }
    s->gen = 0;
    life_count_alive(s);
}

static void life_step(LifeState *s) {
    for (int y = 0; y < GRID_H; y++) {
        for (int x = 0; x < GRID_W; x++) {
            int n = 0;
            for (int dy = -1; dy <= 1; dy++) {
                for (int dx = -1; dx <= 1; dx++) {
                    if (dx == 0 && dy == 0) continue;
                    int ny = (y + dy + GRID_H) % GRID_H;
                    int nx = (x + dx + GRID_W) % GRID_W;
                    n += (s->cells[ny][nx] != 0);
                }
            }
            if (s->cells[y][x]) {
                s->next[y][x] = (n == 2 || n == 3) ? 1 : 0;
            } else {
                s->next[y][x] = (n == 3) ? 1 : 0;
            }
        }
    }
    memcpy(s->cells, s->next, sizeof(s->cells));
    s->gen++;
    life_count_alive(s);
}

static void life_draw(uint32_t ctx, int cx, int cy, int cw, int ch) {
    (void)ctx;
    LifeState *s = g_life;
    uint32_t bg = g_os->theme_color(THM_PANEL_BG);
    uint32_t accent = g_os->theme_color(THM_ACCENT);
    g_os->gfx_fill_rect(cx, cy, cw, ch, bg);

    /* Toolbar buttons */
    g_os->ui_draw_btn(14,  8, 72, 24, s->running ? "Pause" : "Play", s->running ? 1 : 0);
    g_os->ui_draw_btn(92,  8, 56, 24, "Step", 0);
    g_os->ui_draw_btn(154, 8, 56, 24, "Rand", 0);
    g_os->ui_draw_btn(216, 8, 56, 24, "Clear", 0);

    /* Board frame */
    int bw = GRID_W * CELL_PX;
    int bh = GRID_H * CELL_PX;
    g_os->gfx_fill_rect(cx + BOARD_X, cy + BOARD_Y, bw, bh, 0x0006101Au);
    g_os->gfx_rect_outline(cx + BOARD_X, cy + BOARD_Y, bw, bh, 0x00244A64u);

    for (int y = 0; y < GRID_H; y++) {
        for (int x = 0; x < GRID_W; x++) {
            if (s->cells[y][x]) {
                g_os->gfx_fill_rect(
                    cx + BOARD_X + x * CELL_PX + 1,
                    cy + BOARD_Y + y * CELL_PX + 1,
                    CELL_PX - 2, CELL_PX - 2, accent);
            }
        }
    }

    char status[64];
    snprintf(status, sizeof(status), "Gen:%u Alive:%u (Click cells)", s->gen, s->alive);
    g_os->ui_draw_status_bar(status, "C / ELF32 PIE");
}

static void life_key(uint32_t ctx, uint32_t ch, uint32_t mods) {
    (void)ctx;
    (void)mods;
    LifeState *s = g_life;
    if (ch == ' ') {
        s->running = !s->running;
        s->last_ms = g_os->ticks_ms();
    } else if (ch == 's' || ch == 'S') {
        life_step(s);
    } else if (ch == 'r' || ch == 'R') {
        life_randomize(s);
    } else if (ch == 'c' || ch == 'C') {
        memset(s->cells, 0, sizeof(s->cells));
        s->gen = 0;
        s->alive = 0;
        s->running = 0;
    } else {
        return;
    }
    g_os->request_redraw();
}

static void life_click(uint32_t ctx, int rx, int ry, uint32_t buttons) {
    (void)ctx;
    (void)buttons;
    LifeState *s = g_life;
    if (ry >= 8 && ry <= 32) {
        if (rx >= 14 && rx <= 86) {
            s->running = !s->running;
            s->last_ms = g_os->ticks_ms();
        } else if (rx >= 92 && rx <= 148) {
            life_step(s);
        } else if (rx >= 154 && rx <= 210) {
            life_randomize(s);
        } else if (rx >= 216 && rx <= 272) {
            memset(s->cells, 0, sizeof(s->cells));
            s->gen = 0;
            s->alive = 0;
            s->running = 0;
        }
        g_os->request_redraw();
        return;
    }

    int gx = (rx - BOARD_X) / CELL_PX;
    int gy = (ry - BOARD_Y) / CELL_PX;
    if (gx >= 0 && gx < GRID_W && gy >= 0 && gy < GRID_H) {
        s->cells[gy][gx] ^= 1;
        life_count_alive(s);
        g_os->request_redraw();
    }
}

static void life_poll(uint32_t ctx, uint32_t ticks_ms) {
    (void)ctx;
    LifeState *s = g_life;
    if (!s->running) return;
    if (ticks_ms - s->last_ms >= 150) {
        s->last_ms = ticks_ms;
        life_step(s);
        g_os->request_redraw();
    }
}

static void life_close(uint32_t ctx) {
    (void)ctx;
    if (g_life) {
        free(g_life);
        g_life = 0;
    }
}

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    (void)slot_id;
    hacklibc_init(os);
    g_life = (LifeState *)calloc(1, sizeof(LifeState));
    if (!g_life) return 1;
    life_seed_demo(g_life);
    g_life->running = 1;
    g_life->last_ms = os->ticks_ms();

    vt->on_draw  = life_draw;
    vt->on_key   = life_key;
    vt->on_click = life_click;
    vt->on_wheel = 0;
    vt->on_poll  = life_poll;
    vt->on_close = life_close;
    return 0;
}
