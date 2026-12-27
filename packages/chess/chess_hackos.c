/*
 * HackOS 95 - Chess (packages/chess/chess_hackos.c)
 * Thin Neo-Cyber GUI wrapper around unmodified upstream Gissio/mcu-max.
 */
#include "hacklibc.h"
#include "mcu-max.h"

static mcumax_square g_sel = MCUMAX_SQUARE_INVALID;
static mcumax_move g_last = {MCUMAX_SQUARE_INVALID, MCUMAX_SQUARE_INVALID};
static mcumax_move g_valid[128];
static uint32_t g_valid_cnt = 0;
static int g_ai_enabled = 1;
static int g_ai_pending = 0;
static char g_status[48];
static uint32_t g_last_w = 440, g_last_h = 420;

static void refresh_status(void) {
    mcumax_game_state st = mcumax_get_game_state();
    mcumax_piece side = mcumax_get_current_side();
    const char *sname = (side == MCUMAX_WHITE) ? "White" : "Black";
    if (st == MCUMAX_GAME_CHECKMATE) {
        snprintf(g_status, sizeof(g_status), "CHECKMATE! %s loses", sname);
    } else if (st == MCUMAX_GAME_STALEMATE) {
        snprintf(g_status, sizeof(g_status), "STALEMATE");
    } else if (st == MCUMAX_GAME_CHECK) {
        snprintf(g_status, sizeof(g_status), "%s to move (CHECK)", sname);
    } else {
        snprintf(g_status, sizeof(g_status), "%s to move  [AI:%s]", sname, g_ai_enabled ? "ON" : "OFF");
    }
}

static void reset_game(void) {
    mcumax_init();
    g_sel = MCUMAX_SQUARE_INVALID;
    g_last = MCUMAX_MOVE_INVALID;
    g_valid_cnt = mcumax_search_valid_moves(g_valid, 128);
    g_ai_pending = 0;
    refresh_status();
}

static void maybe_ai_move(void) {
    if (!g_ai_pending || !g_ai_enabled) return;
    g_ai_pending = 0;
    if (mcumax_get_current_side() != MCUMAX_BLACK) return;
    mcumax_game_state st = mcumax_get_game_state();
    if (st == MCUMAX_GAME_CHECKMATE || st == MCUMAX_GAME_STALEMATE) return;
    mcumax_move mv = mcumax_search_best_move(12000u, 4u);
    if (mv.from != MCUMAX_SQUARE_INVALID && mcumax_play_move(mv)) {
        g_last = mv;
    }
    g_valid_cnt = mcumax_search_valid_moves(g_valid, 128);
    refresh_status();
}

static int board_geom(uint32_t cw, uint32_t ch, int *out_ox, int *out_oy, int *out_sq) {
    int hdr = 28, foot = 22;
    int avail_w = (int)cw - 24;
    int avail_h = (int)ch - hdr - foot - 16;
    int dim = avail_w < avail_h ? avail_w : avail_h;
    int sq = dim / 8;
    if (sq < 16) sq = 16;
    int bsz = sq * 8;
    *out_ox = ((int)cw - bsz) / 2;
    *out_oy = hdr + ((int)ch - hdr - foot - bsz) / 2;
    *out_sq = sq;
    return bsz;
}

static void on_draw(uint32_t ctx, int cx, int cy, int cw, int ch) {
    (void)ctx;
    if (!g_os) return;
    g_last_w = (uint32_t)cw;
    g_last_h = (uint32_t)ch;
    maybe_ai_move();

    g_os->gfx_fill_rect(cx, cy, cw, ch, 0x000A0D12u);
    g_os->gfx_fill_rect(cx, cy, cw, 28, 0x0011161Fu);
    g_os->gfx_hline(cx, cy + 27, cw, 0x0026303Fu);

    uint32_t accent = g_os->theme_color(THM_ACCENT);
    g_os->gfx_fill_rect(cx + 8, cy + 5, 52, 18, 0x001A2230u);
    g_os->gfx_rect_outline(cx + 8, cy + 5, 52, 18, accent);
    g_os->gfx_draw_string(cx + 18, cy + 7, "NEW", 0x00E2E8F0u);

    g_os->gfx_fill_rect(cx + 66, cy + 5, 62, 18, 0x001A2230u);
    g_os->gfx_rect_outline(cx + 66, cy + 5, 62, 18, g_ai_enabled ? accent : 0x00334155u);
    g_os->gfx_draw_string(cx + 74, cy + 7, g_ai_enabled ? "AI:ON" : "AI:OF", 0x00E2E8F0u);

    g_os->gfx_draw_string(cx + 140, cy + 7, "mcu-max", 0x0064748Bu);

    int ox, oy, sq;
    int bsz = board_geom((uint32_t)cw, (uint32_t)ch, &ox, &oy, &sq);
    g_os->gfx_rect_outline(cx + ox - 1, cy + oy - 1, bsz + 2, bsz + 2, 0x00334155u);

    static const char *glyphs[7] = {" ", "P", "N", "B", "R", "Q", "K"};
    for (int r = 7; r >= 0; r--) {
        int dy = (7 - r) * sq;
        for (int f = 0; f < 8; f++) {
            int dx = f * sq;
            mcumax_square s = MCUMAX_SQUARE(f, r);
            int light = ((f + r) & 1) != 0;
            uint32_t bg = light ? 0x00243040u : 0x00131922u;
            if (s == g_last.from || s == g_last.to) bg = light ? 0x001F3F4Cu : 0x00162E38u;
            if (s == g_sel) bg = 0x000284C7u;

            g_os->gfx_fill_rect(cx + ox + dx, cy + oy + dy, sq, sq, bg);

            if (g_sel != MCUMAX_SQUARE_INVALID) {
                for (uint32_t i = 0; i < g_valid_cnt; i++) {
                    if (g_valid[i].from == g_sel && g_valid[i].to == s) {
                        g_os->gfx_rect_outline(cx + ox + dx + 3, cy + oy + dy + 3,
                                               sq - 6, sq - 6, accent);
                        break;
                    }
                }
            }

            mcumax_piece p = mcumax_get_piece(s);
            uint32_t pt = MCUMAX_PIECE_TYPE(p);
            if (pt > 0 && pt <= 6) {
                int is_w = (MCUMAX_PIECE_COLOR(p) == MCUMAX_WHITE);
                uint32_t fg = is_w ? 0x00F8FAFCu : 0x0038BDF8u;
                char lbl[2];
                lbl[0] = is_w ? glyphs[pt][0] : (char)(glyphs[pt][0] + 32);
                lbl[1] = '\0';
                g_os->gfx_draw_string(cx + ox + dx + (sq - 8) / 2,
                                      cy + oy + dy + (sq - 14) / 2, lbl, fg);
            }
        }
    }

    int sy = ch - 22;
    g_os->gfx_fill_rect(cx, cy + sy, cw, 22, 0x0011161Fu);
    g_os->gfx_hline(cx, cy + sy, cw, 0x0026303Fu);
    g_os->gfx_draw_string_trunc(cx + 8, cy + sy + 4, g_status, 0x0094A3B8u, (cw - 16) / 8);
}

static void on_click(uint32_t ctx, int rx, int ry, uint32_t buttons) {
    (void)ctx;
    if (!(buttons & 1u)) return;
    if (ry < 28) {
        if (rx >= 8 && rx < 60) { reset_game(); return; }
        if (rx >= 66 && rx < 128) {
            g_ai_enabled = !g_ai_enabled;
            refresh_status();
            return;
        }
    }
    int ox, oy, sq;
    int bsz = board_geom(g_last_w, g_last_h, &ox, &oy, &sq);
    if (rx < ox || rx >= ox + bsz || ry < oy || ry >= oy + bsz) return;
    int f = (rx - ox) / sq;
    int r = 7 - (ry - oy) / sq;
    mcumax_square click_sq = MCUMAX_SQUARE(f, r);

    if (g_sel != MCUMAX_SQUARE_INVALID) {
        mcumax_move mv = {g_sel, click_sq};
        if (mcumax_play_move(mv)) {
            g_last = mv;
            g_sel = MCUMAX_SQUARE_INVALID;
            g_valid_cnt = mcumax_search_valid_moves(g_valid, 128);
            refresh_status();
            if (g_ai_enabled && mcumax_get_current_side() == MCUMAX_BLACK) {
                g_ai_pending = 1;
            }
            return;
        }
    }
    mcumax_piece p = mcumax_get_piece(click_sq);
    if (MCUMAX_PIECE_TYPE(p) != MCUMAX_EMPTY && MCUMAX_PIECE_COLOR(p) == mcumax_get_current_side()) {
        g_sel = click_sq;
    } else {
        g_sel = MCUMAX_SQUARE_INVALID;
    }
}

static void on_key(uint32_t ctx, uint32_t ch, uint32_t mods) {
    (void)ctx; (void)mods;
    if (ch == 'n' || ch == 'N') reset_game();
    if (ch == 'a' || ch == 'A') { g_ai_enabled = !g_ai_enabled; refresh_status(); }
}

static void on_close(uint32_t ctx) {
    (void)ctx;
}

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    (void)slot_id;
    g_os = os;
    reset_game();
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
