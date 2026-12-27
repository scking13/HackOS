/*
 * HackOS 95 - Peanut-GB Game Boy Emulator Frontend (MIT Upstream Core)
 *
 * Uses the unmodified upstream packages/peanutgb/peanut_gb.h library
 * compiled against HackOS sdk/include/ + sdk/hacklibc.c.
 *
 * Features:
 *   - Built-in 32 KB Sharp SM83 demo ROM ("HACKBOY DEMO")
 *   - Auto-scans HackFS for *.gb ROM files (click [ROM] to cycle)
 *   - Battery SRAM auto-save/load (<rom>.sav) when cartridge has RAM
 *   - 2x nearest-neighbor scaled 320x288 LCD via gfx_blit_argb_scaled
 *   - 4 switchable palettes (DMG Olive, Cyber Cyan, Classic Gray, Amber)
 *   - Keyboard + X41 stylus D-Pad / A / B / Start / Select controls
 */

#define ENABLE_LCD 1
#define ENABLE_SOUND 0
#define PEANUT_GB_HIGH_LCD_ACCURACY 1
#define PEANUT_GB_USE_INTRINSICS 0
#define PEANUT_GB_IS_LITTLE_ENDIAN 1

#include "hacklibc.h"
#include "peanut_gb.h"
#include "builtin_rom.h"

#define MAX_ROMS 16
#define LCD_DX   10
#define LCD_DY   40
#define LCD_DW   (LCD_WIDTH * 2)   /* 320 */
#define LCD_DH   (LCD_HEIGHT * 2)  /* 288 */

/* Button indices matching gb.direct.joypad_bits */
enum {
    GB_BTN_A = 0,
    GB_BTN_B = 1,
    GB_BTN_SELECT = 2,
    GB_BTN_START = 3,
    GB_BTN_RIGHT = 4,
    GB_BTN_LEFT = 5,
    GB_BTN_UP = 6,
    GB_BTN_DOWN = 7
};

typedef struct {
    const char *name;
    uint32_t bg[4];
    uint32_t obj0[4];
    uint32_t obj1[4];
} GbPalette;

static const GbPalette g_palettes[4] = {
    {
        "DMG Olive",
        { 0x00E0F8D0u, 0x0088C070u, 0x00346856u, 0x00081820u },
        { 0x00E0F8D0u, 0x0088C070u, 0x00346856u, 0x00081820u },
        { 0x00F8F0C0u, 0x00A8C870u, 0x00407058u, 0x00081820u },
    },
    {
        "Cyber Cyan",
        { 0x00D8FCFFu, 0x0000B8D8u, 0x00004868u, 0x0004101Cu },
        { 0x00FFE8F0u, 0x00FF2090u, 0x00781048u, 0x0010040Cu },
        { 0x00FFF8D0u, 0x00FFB800u, 0x00704000u, 0x00100800u },
    },
    {
        "Classic Gray",
        { 0x00FFFFFFu, 0x00AAAAAAu, 0x00555555u, 0x00000000u },
        { 0x00FFFFFFu, 0x00AAAAAAu, 0x00555555u, 0x00000000u },
        { 0x00FFFFFFu, 0x00999999u, 0x00444444u, 0x00000000u },
    },
    {
        "Pocket Amber",
        { 0x00FFF0C8u, 0x00E0A030u, 0x00784808u, 0x00180C00u },
        { 0x00FFF8E0u, 0x00FF7020u, 0x00802800u, 0x00200800u },
        { 0x00FFF0C8u, 0x00E0A030u, 0x00784808u, 0x00180C00u },
    },
};

typedef struct {
    struct gb_s gb;
    uint32_t fb[LCD_WIDTH * LCD_HEIGHT];
    const uint8_t *rom_ptr;
    uint32_t rom_len;
    uint8_t *rom_alloc;
    uint8_t *cart_ram;
    size_t cart_ram_sz;
    char rom_names[MAX_ROMS][32];
    int rom_count;
    int rom_idx;
    int pal_idx;
    int paused;
    uint32_t frames;
    uint32_t last_poll_ms;
    uint32_t btn_until_ms[8];
    char title[24];
    char err_msg[48];
} EmuState;

static EmuState *g_emu = NULL;

/* --- Peanut-GB Callbacks --- */
static uint8_t cb_rom_read(struct gb_s *gb, const uint_fast32_t addr) {
    EmuState *s = (EmuState *)gb->direct.priv;
    if (s->rom_len == 0) return 0xFF;
    return s->rom_ptr[addr % s->rom_len];
}

static uint8_t cb_cart_ram_read(struct gb_s *gb, const uint_fast32_t addr) {
    EmuState *s = (EmuState *)gb->direct.priv;
    if (!s->cart_ram || s->cart_ram_sz == 0) return 0xFF;
    return s->cart_ram[addr % s->cart_ram_sz];
}

static void cb_cart_ram_write(struct gb_s *gb, const uint_fast32_t addr, const uint8_t val) {
    EmuState *s = (EmuState *)gb->direct.priv;
    if (!s->cart_ram || s->cart_ram_sz == 0) return;
    s->cart_ram[addr % s->cart_ram_sz] = val;
}

static void cb_error(struct gb_s *gb, const enum gb_error_e gb_err, const uint16_t addr) {
    EmuState *s = (EmuState *)gb->direct.priv;
    snprintf(s->err_msg, sizeof(s->err_msg), "GB ERR %d @ 0x%04X", (int)gb_err, (unsigned)addr);
    s->paused = 1;
}

static void cb_lcd_draw_line(struct gb_s *gb, const uint8_t *pixels, const uint_fast8_t line) {
    EmuState *s = (EmuState *)gb->direct.priv;
    if (line >= LCD_HEIGHT) return;
    const GbPalette *p = &g_palettes[s->pal_idx & 3];
    uint32_t *dst = &s->fb[(uint32_t)line * LCD_WIDTH];
    for (int x = 0; x < LCD_WIDTH; x++) {
        uint8_t px = pixels[x];
        uint8_t shade = px & 0x03;
        uint8_t pal = (px >> 4) & 0x03;
        if (pal == 0) dst[x] = p->obj0[shade];
        else if (pal == 1) dst[x] = p->obj1[shade];
        else dst[x] = p->bg[shade];
    }
}

/* --- ROM / Save Helpers --- */
static void make_sav_name(const char *rom_name, char *out, size_t max_len) {
    strncpy(out, rom_name, max_len - 5);
    out[max_len - 5] = '\0';
    char *dot = strrchr(out, '.');
    if (dot) *dot = '\0';
    strncat(out, ".sav", max_len - strlen(out) - 1);
}

static void save_cart_ram(EmuState *s) {
    if (!s->cart_ram || s->cart_ram_sz == 0 || s->rom_idx == 0) return;
    char sav[32];
    make_sav_name(s->rom_names[s->rom_idx], sav, sizeof(sav));
    g_os->fs_write(sav, s->cart_ram, (uint32_t)s->cart_ram_sz);
}

static void free_rom_buffers(EmuState *s) {
    save_cart_ram(s);
    if (s->cart_ram) { free(s->cart_ram); s->cart_ram = NULL; s->cart_ram_sz = 0; }
    if (s->rom_alloc) { free(s->rom_alloc); s->rom_alloc = NULL; }
    s->rom_ptr = NULL;
    s->rom_len = 0;
}

static int ends_with_gb(const char *name) {
    size_t n = strlen(name);
    if (n < 4) return 0;
    return strcasecmp(name + n - 3, ".gb") == 0;
}

static void scan_roms(EmuState *s) {
    s->rom_count = 1;
    strcpy(s->rom_names[0], "BUILTIN");
    if (!g_os->fs_list) return;
    HackFSEntry ent;
    for (uint32_t i = 0; i < 64 && s->rom_count < MAX_ROMS; i++) {
        if (g_os->fs_list(i, &ent) != 0) break;
        if (ends_with_gb(ent.name)) {
            strncpy(s->rom_names[s->rom_count], ent.name, 31);
            s->rom_names[s->rom_count][31] = '\0';
            s->rom_count++;
        }
    }
}

static int load_rom_index(EmuState *s, int idx) {
    free_rom_buffers(s);
    s->err_msg[0] = '\0';
    s->frames = 0;
    s->paused = 0;

    if (idx <= 0 || idx >= s->rom_count) {
        s->rom_idx = 0;
        s->rom_ptr = builtin_gb_rom;
        s->rom_len = (uint32_t)sizeof(builtin_gb_rom);
    } else {
        HackFSStat st;
        if (g_os->fs_stat(s->rom_names[idx], &st) != 0 || st.size < 0x150 || st.size > 1048576u) {
            snprintf(s->err_msg, sizeof(s->err_msg), "ROM load failed");
            return load_rom_index(s, 0);
        }
        uint8_t *buf = (uint8_t *)malloc(st.size);
        if (!buf) {
            snprintf(s->err_msg, sizeof(s->err_msg), "Out of memory");
            return load_rom_index(s, 0);
        }
        int rd = g_os->fs_read(s->rom_names[idx], buf, st.size);
        if (rd < 0x150) {
            free(buf);
            snprintf(s->err_msg, sizeof(s->err_msg), "ROM read error");
            return load_rom_index(s, 0);
        }
        s->rom_idx = idx;
        s->rom_alloc = buf;
        s->rom_ptr = buf;
        s->rom_len = (uint32_t)rd;
    }

    memset(&s->gb, 0, sizeof(s->gb));
    memset(s->fb, 0, sizeof(s->fb));

    enum gb_init_error_e err = gb_init(&s->gb, cb_rom_read, cb_cart_ram_read, cb_cart_ram_write, cb_error, s);
    if (err != GB_INIT_NO_ERROR) {
        snprintf(s->err_msg, sizeof(s->err_msg), "gb_init error %d", (int)err);
        return -1;
    }

    size_t ram_sz = 0;
    if (gb_get_save_size_s(&s->gb, &ram_sz) == 0 && ram_sz > 0) {
        s->cart_ram = (uint8_t *)calloc(1, ram_sz);
        if (s->cart_ram) {
            s->cart_ram_sz = ram_sz;
            if (s->rom_idx > 0) {
                char sav[32];
                make_sav_name(s->rom_names[s->rom_idx], sav, sizeof(sav));
                g_os->fs_read(sav, s->cart_ram, (uint32_t)ram_sz);
            }
        }
    }

    gb_init_lcd(&s->gb, cb_lcd_draw_line);
    gb_get_rom_name(&s->gb, s->title);
    if (!s->title[0]) strcpy(s->title, "GAME BOY");
    s->last_poll_ms = g_os->ticks_ms();
    return 0;
}

static void press_gb_btn(EmuState *s, int btn, uint32_t hold_ms) {
    if (btn < 0 || btn >= 8) return;
    uint32_t now = g_os->ticks_ms();
    s->btn_until_ms[btn] = now + hold_ms;
    s->gb.direct.joypad &= (uint8_t)~(1u << btn);
}

static void update_joypad_timers(EmuState *s, uint32_t now) {
    for (int i = 0; i < 8; i++) {
        if (s->btn_until_ms[i] != 0 && (int32_t)(now - s->btn_until_ms[i]) >= 0) {
            s->btn_until_ms[i] = 0;
            s->gb.direct.joypad |= (uint8_t)(1u << i);
        }
    }
}

/* --- GUI VTable Callbacks --- */
static void emu_draw(uint32_t ctx, int cx, int cy, int cw, int ch) {
    (void)ctx;
    EmuState *s = g_emu;
    uint32_t bg = g_os->theme_color(THM_FRAME);
    uint32_t accent = g_os->theme_color(THM_ACCENT);
    g_os->gfx_fill_rect(cx, cy, cw, ch, bg);

    /* Top toolbar */
    g_os->ui_draw_btn(10,  8, 66, 24, "ROM", 0);
    g_os->ui_draw_btn(82,  8, 66, 24, "Pal", 0);
    g_os->ui_draw_btn(154, 8, 76, 24, s->paused ? "Play" : "Pause", s->paused ? 1 : 0);
    g_os->ui_draw_btn(236, 8, 76, 24, "Reset", 0);

    /* LCD Bezel & 2x scaled framebuffer */
    g_os->gfx_fill_rect(cx + LCD_DX - 2, cy + LCD_DY - 2, LCD_DW + 4, LCD_DH + 4, 0x000A141Eu);
    g_os->gfx_rect_outline(cx + LCD_DX - 2, cy + LCD_DY - 2, LCD_DW + 4, LCD_DH + 4, accent);
    g_os->gfx_blit_argb_scaled(s->fb, LCD_WIDTH, LCD_HEIGHT, cx + LCD_DX, cy + LCD_DY, LCD_DW, LCD_DH);

    /* Right-side X41 Stylus Gamepad */
    g_os->gfx_draw_string(cx + 344, cy + 44, "D-PAD", accent);
    g_os->ui_draw_btn(376, 66,  36, 30, "U", 0);
    g_os->ui_draw_btn(340, 100, 36, 30, "L", 0);
    g_os->ui_draw_btn(412, 100, 36, 30, "R", 0);
    g_os->ui_draw_btn(376, 134, 36, 30, "D", 0);

    g_os->gfx_draw_string(cx + 344, cy + 178, "BUTTONS", accent);
    g_os->ui_draw_btn(344, 200, 48, 30, "B", 0);
    g_os->ui_draw_btn(398, 200, 48, 30, "A", 1);
    g_os->ui_draw_btn(344, 240, 48, 26, "SEL", 0);
    g_os->ui_draw_btn(398, 240, 48, 26, "STA", 0);

    g_os->gfx_draw_string(cx + 340, cy + 280, "Arrows/WASD", 0x0090B0C8u);
    g_os->gfx_draw_string(cx + 340, cy + 298, "Z=B X=A Ent", 0x0090B0C8u);

    /* Status bar */
    char status[64];
    if (s->err_msg[0]) {
        snprintf(status, sizeof(status), "%s", s->err_msg);
    } else {
        snprintf(status, sizeof(status), "%s  F:%u  %s", s->title, s->frames, g_palettes[s->pal_idx & 3].name);
    }
    g_os->ui_draw_status_bar(status, "Peanut-GB");
}

static void emu_key(uint32_t ctx, uint32_t ch, uint32_t mods) {
    (void)ctx; (void)mods;
    EmuState *s = g_emu;
    if (ch == KEY_UP || ch == 'w' || ch == 'W')        press_gb_btn(s, GB_BTN_UP, 180);
    else if (ch == KEY_DOWN || ch == 's' || ch == 'S') press_gb_btn(s, GB_BTN_DOWN, 180);
    else if (ch == KEY_LEFT || ch == 'a' || ch == 'A') press_gb_btn(s, GB_BTN_LEFT, 180);
    else if (ch == KEY_RIGHT || ch == 'd' || ch == 'D') press_gb_btn(s, GB_BTN_RIGHT, 180);
    else if (ch == 'x' || ch == 'X')                   press_gb_btn(s, GB_BTN_A, 150);
    else if (ch == 'z' || ch == 'Z')                   press_gb_btn(s, GB_BTN_B, 150);
    else if (ch == KEY_ENTER)                          press_gb_btn(s, GB_BTN_START, 160);
    else if (ch == ' ')                                press_gb_btn(s, GB_BTN_SELECT, 160);
    else if (ch == 'p' || ch == 'P') { s->paused = !s->paused; g_os->request_redraw(); }
    else if (ch == 'r' || ch == 'R') { gb_reset(&s->gb); s->frames = 0; s->err_msg[0] = '\0'; g_os->request_redraw(); }
    else if (ch == 'c' || ch == 'C') { s->pal_idx = (s->pal_idx + 1) & 3; g_os->request_redraw(); }
}

static void emu_click(uint32_t ctx, int rx, int ry, uint32_t buttons) {
    (void)ctx; (void)buttons;
    EmuState *s = g_emu;
    /* Toolbar */
    if (ry >= 8 && ry <= 32) {
        if (rx >= 10 && rx <= 76) {
            scan_roms(s);
            load_rom_index(s, (s->rom_idx + 1) % s->rom_count);
        } else if (rx >= 82 && rx <= 148) {
            s->pal_idx = (s->pal_idx + 1) & 3;
        } else if (rx >= 154 && rx <= 230) {
            s->paused = !s->paused;
        } else if (rx >= 236 && rx <= 312) {
            gb_reset(&s->gb);
            s->frames = 0;
            s->err_msg[0] = '\0';
        }
        g_os->request_redraw();
        return;
    }

    /* Stylus D-Pad & Buttons */
    if (rx >= 376 && rx <= 412 && ry >= 66 && ry <= 96)   press_gb_btn(s, GB_BTN_UP, 220);
    if (rx >= 340 && rx <= 376 && ry >= 100 && ry <= 130) press_gb_btn(s, GB_BTN_LEFT, 220);
    if (rx >= 412 && rx <= 448 && ry >= 100 && ry <= 130) press_gb_btn(s, GB_BTN_RIGHT, 220);
    if (rx >= 376 && rx <= 412 && ry >= 134 && ry <= 164) press_gb_btn(s, GB_BTN_DOWN, 220);
    if (rx >= 344 && rx <= 392 && ry >= 200 && ry <= 230) press_gb_btn(s, GB_BTN_B, 180);
    if (rx >= 398 && rx <= 446 && ry >= 200 && ry <= 230) press_gb_btn(s, GB_BTN_A, 180);
    if (rx >= 344 && rx <= 392 && ry >= 240 && ry <= 266) press_gb_btn(s, GB_BTN_SELECT, 180);
    if (rx >= 398 && rx <= 446 && ry >= 240 && ry <= 266) press_gb_btn(s, GB_BTN_START, 180);
}

static void emu_poll(uint32_t ctx, uint32_t ticks_ms) {
    (void)ctx;
    EmuState *s = g_emu;
    if (!s || s->paused) return;
    if (ticks_ms - s->last_poll_ms < 20) return;
    s->last_poll_ms = ticks_ms;

    update_joypad_timers(s, ticks_ms);
    gb_run_frame(&s->gb);
    s->frames++;
    g_os->request_redraw();
}

static void emu_close(uint32_t ctx) {
    (void)ctx;
    if (g_emu) {
        free_rom_buffers(g_emu);
        free(g_emu);
        g_emu = NULL;
    }
}

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    (void)slot_id;
    hacklibc_init(os);
    g_emu = (EmuState *)calloc(1, sizeof(EmuState));
    if (!g_emu) return 1;

    g_emu->pal_idx = 0; /* Classic DMG Olive */
    g_emu->gb.direct.joypad = 0xFF;
    scan_roms(g_emu);
    if (load_rom_index(g_emu, 0) != 0) {
        free_rom_buffers(g_emu);
        free(g_emu);
        g_emu = NULL;
        return 1;
    }

    /* Render 1 initial frame immediately so window opens with live picture */
    gb_run_frame(&g_emu->gb);
    g_emu->frames = 1;

    vt->on_draw  = emu_draw;
    vt->on_key   = emu_key;
    vt->on_click = emu_click;
    vt->on_wheel = NULL;
    vt->on_poll  = emu_poll;
    vt->on_close = emu_close;
    return 0;
}
