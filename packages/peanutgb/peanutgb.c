/*
 * HackOS 95 - Peanut-GB Game Boy Emulator Frontend v2.0.0
 *
 * Uses the unmodified upstream packages/peanutgb/peanut_gb.h library
 * compiled against HackOS sdk/include/ + sdk/hacklibc.c.
 *
 * Features (v2.0.0):
 *   - Built-in ROM Library / Browser ([ROMs] / Tab) listing HackFS *.gb / *.gbc
 *     plus built-in 32 KB Sharp SM83 demo ROM ("HACKBOY DEMO")
 *   - Direct HTTP/HTTPS URL ROM downloader ([URL...]) with HackFS save
 *     (falls back to RAM-only play when HackFS is unmounted)
 *   - Fast bitmask ROM/RAM reads + 64-entry precomputed ARGB palette LUT
 *   - 8 curated palettes (DMG Olive, Zelda GBC, Pocket LCD, Cyber 95,
 *     SGB Classic, Amber CRT, Matrix, Hi-Contrast)
 *   - Speed / frameskip modes (1x / FS / 2x / 4x) + live FPS counter
 *   - Save States (RAM quick slot + HackFS <rom>.sta) & auto-save SRAM (.sav)
 *   - Auto-fix bad ROM header checksum (RAM copy only, with toast notice)
 *   - File Manager .gb/.gbc handoff via "peanutgb.rom" + prefs ("peanutgb.cfg")
 *   - MBC3 RTC initialization from HackOS system clock
 *   - Responsive integer LCD scaling (1x..4x), LED indicator, pressed-state
 *     X41 stylus gamepad, persistent error/status toast banner
 */

#define ENABLE_LCD 1
#define ENABLE_SOUND 0
#define PEANUT_GB_HIGH_LCD_ACCURACY 1
#define PEANUT_GB_USE_INTRINSICS 0
#define PEANUT_GB_IS_LITTLE_ENDIAN 1

#include "hacklibc.h"
#include "peanut_gb.h"
#include "builtin_rom.h"

#define MAX_ROMS         32
#define MAX_ROM_BYTES    4194304u   /* 4 MB HackFS ROM cap */
#define DL_ROM_MAX       1048576u   /* 1 MB HTTP/HTTPS download cap */
#define STATE_MAGIC      0x53424750u /* "PGBS" */
#define STATE_VERSION    1u
#define STATUS_H         22
#define TOOLBAR_Y        6
#define TOOLBAR_H        24
#define SB_W             174
#define VIEW_PLAY        0
#define VIEW_ROMS        1
#define ROM_ROW_H        20
#define URL_BUF_MAX      192

/* Button indices matching gb.direct.joypad bits (active-low) */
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

/* Speed / frameskip modes */
enum {
    SPD_1X = 0,
    SPD_FS = 1,
    SPD_2X = 2,
    SPD_4X = 3,
    SPD_COUNT = 4
};

static const char *const g_spd_labels[SPD_COUNT] = { "1x", "FS", "2x", "4x" };

typedef struct {
    const char *name;
    uint32_t bg[4];
    uint32_t obj0[4];
    uint32_t obj1[4];
} GbPalette;

#define PAL_COUNT 8
static const GbPalette g_palettes[PAL_COUNT] = {
    {
        "DMG Olive",
        { 0x00E0F8D0u, 0x0088C070u, 0x00346856u, 0x00081820u },
        { 0x00E0F8D0u, 0x0088C070u, 0x00346856u, 0x00081820u },
        { 0x00F8F0C0u, 0x00A8C870u, 0x00407058u, 0x00081820u },
    },
    {
        "Zelda GBC",
        { 0x00F8F0C8u, 0x0090C868u, 0x00387848u, 0x00102018u },
        { 0x00FFF8D8u, 0x0060D050u, 0x00C88828u, 0x00181810u },
        { 0x00FFF0E0u, 0x00E85848u, 0x00782828u, 0x00180C10u },
    },
    {
        "Pocket LCD",
        { 0x00EAEFE0u, 0x00A8B0A0u, 0x00586058u, 0x00181E18u },
        { 0x00F2F6ECu, 0x00A8B0A0u, 0x00586058u, 0x00181E18u },
        { 0x00F2F6ECu, 0x009CA496u, 0x004C544Cu, 0x00181E18u },
    },
    {
        "Cyber 95",
        { 0x00D8FCFFu, 0x0000B8D8u, 0x00004868u, 0x0004101Cu },
        { 0x00FFE8F0u, 0x00FF2090u, 0x00781048u, 0x0010040Cu },
        { 0x00FFF8D0u, 0x00FFB800u, 0x00704000u, 0x00100800u },
    },
    {
        "SGB Classic",
        { 0x00F8E8C8u, 0x00D89860u, 0x00785040u, 0x00281820u },
        { 0x00FFF0D8u, 0x0068B870u, 0x00306048u, 0x00181418u },
        { 0x00FFF0D8u, 0x00D86858u, 0x00682830u, 0x00181018u },
    },
    {
        "Amber CRT",
        { 0x00FFF0C8u, 0x00E0A030u, 0x00784808u, 0x00180C00u },
        { 0x00FFF8E0u, 0x00FF7020u, 0x00802800u, 0x00200800u },
        { 0x00FFF0C8u, 0x00E0A030u, 0x00784808u, 0x00180C00u },
    },
    {
        "Matrix",
        { 0x00C8FFC8u, 0x0040D850u, 0x00106828u, 0x00041408u },
        { 0x00E8FFE8u, 0x0068F060u, 0x00187828u, 0x00041808u },
        { 0x00D8FFD0u, 0x0038C858u, 0x000C5820u, 0x00041408u },
    },
    {
        "Hi-Contrast",
        { 0x00FFFFFFu, 0x00B4B4B4u, 0x00585858u, 0x00000000u },
        { 0x00FFFFFFu, 0x00A8A8A8u, 0x00484848u, 0x00000000u },
        { 0x00FFFFFFu, 0x00989898u, 0x00404040u, 0x00000000u },
    },
};

typedef struct {
    char name[32];
    uint32_t size;
    uint8_t has_sav;
    uint8_t is_builtin;
} RomEntry;

typedef struct {
    uint32_t magic;
    uint32_t version;
    uint32_t gb_struct_sz;
    uint32_t rom_crc32;
    uint32_t cart_ram_sz;
    uint32_t frames;
} StateHeader;

typedef struct {
    int x, y, w, h;
} Rect;

typedef struct {
    int cw, ch;
    Rect tb_roms, tb_pal, tb_spd, tb_save, tb_load, tb_pause, tb_reset;
    int left_x, left_y, left_w, left_h;
    int sb_x, sb_y, sb_w;
    Rect btn_u, btn_d, btn_l, btn_r, btn_b, btn_a, btn_sel, btn_sta;
    int lcd_scale, lcd_dx, lcd_dy, lcd_dw, lcd_dh;
    int bz_x, bz_y, bz_w, bz_h;
    /* ROM browser controls */
    Rect br_rescan, br_url, br_play;
    Rect url_box, url_paste, url_get, url_close;
    int list_x, list_y, list_w, list_h, list_vis;
} Layout;

typedef struct {
    struct gb_s gb;
    uint32_t fb[LCD_WIDTH * LCD_HEIGHT];
    uint32_t pal_lut[64];

    const uint8_t *rom_ptr;
    uint32_t rom_len;
    uint32_t rom_mask;      /* rom_len - 1 when power-of-two, else 0 */
    uint32_t rom_crc32;
    uint8_t *rom_alloc;
    uint8_t is_builtin;
    uint8_t is_ram_dl;

    uint8_t *cart_ram;
    size_t cart_ram_sz;
    uint32_t ram_mask;      /* cart_ram_sz - 1 when power-of-two, else 0 */
    uint8_t ram_dirty;
    uint32_t ram_dirty_ms;

    uint8_t *quick_state;
    uint32_t quick_state_sz;
    uint32_t quick_state_crc;

    RomEntry roms[MAX_ROMS];
    int rom_count;
    int rom_idx;            /* currently loaded index, -1 if RAM download */
    int sel_idx;            /* highlighted row in ROM browser */
    int list_scroll;
    int last_click_row;
    uint32_t last_click_ms;

    int view_mode;          /* VIEW_PLAY or VIEW_ROMS */
    int url_open;
    int url_focus;
    char url_buf[URL_BUF_MAX];
    int url_len;

    int pal_idx;
    int spd_mode;
    int paused;
    uint32_t slot_id;

    uint32_t frames;
    uint32_t fps;
    uint32_t fps_accum;
    uint32_t fps_last_ms;
    uint32_t last_poll_ms;
    uint32_t last_handoff_ms;
    uint32_t save_flash_until;
    uint32_t btn_until_ms[8];

    char title[24];
    char mapper_str[20];
    char err_msg[64];
    char toast_msg[64];
    uint32_t toast_col;
    uint32_t toast_until_ms;

    int last_cw;
    int last_ch;
} EmuState;

static EmuState *g_emu = NULL;

/* --- Utilities --- */
static int is_pow2(uint32_t v) {
    return v != 0 && (v & (v - 1u)) == 0;
}

static uint32_t crc32_sample(const uint8_t *data, uint32_t len) {
    uint32_t crc = 0xFFFFFFFFu;
    uint32_t limit = len < 32768u ? len : 32768u;
    for (uint32_t i = 0; i < limit; i++) {
        crc ^= data[i];
        for (int b = 0; b < 8; b++) {
            uint32_t mask = (uint32_t)-(int32_t)(crc & 1u);
            crc = (crc >> 1) ^ (0xEDB88320u & mask);
        }
    }
    return ~crc;
}

static void set_toast(EmuState *s, const char *msg, uint32_t color, uint32_t dur_ms) {
    strncpy(s->toast_msg, msg, sizeof(s->toast_msg) - 1);
    s->toast_msg[sizeof(s->toast_msg) - 1] = '\0';
    s->toast_col = color;
    s->toast_until_ms = g_os->ticks_ms() + dur_ms;
}

static void rebuild_pal_lut(EmuState *s) {
    const GbPalette *p = &g_palettes[s->pal_idx & (PAL_COUNT - 1)];
    for (uint32_t px = 0; px < 64; px++) {
        uint32_t shade = px & 0x03u;
        uint32_t pal = (px >> 4) & 0x03u;
        if (pal == 0) s->pal_lut[px] = p->obj0[shade];
        else if (pal == 1) s->pal_lut[px] = p->obj1[shade];
        else s->pal_lut[px] = p->bg[shade];
    }
}

static void apply_speed_mode(EmuState *s) {
    s->gb.direct.frame_skip = (s->spd_mode == SPD_1X) ? 0 : 1;
    s->gb.direct.interlace = 0;
}

static int pt_in(const Rect *r, int x, int y) {
    return x >= r->x && x < (r->x + r->w) && y >= r->y && y < (r->y + r->h);
}

static void fmt_size_kb(uint32_t bytes, char *out, size_t max_len) {
    if (bytes >= 1048576u) {
        uint32_t mb = bytes / 1048576u;
        uint32_t frac = ((bytes % 1048576u) * 10u) / 1048576u;
        if (frac) snprintf(out, max_len, "%u.%uMB", mb, frac);
        else snprintf(out, max_len, "%uMB", mb);
    } else {
        uint32_t kb = (bytes + 512u) / 1024u;
        if (kb == 0 && bytes > 0) kb = 1;
        snprintf(out, max_len, "%uKB", kb);
    }
}

static const char *mbc_name(uint8_t mbc_byte) {
    switch (mbc_byte) {
    case 0x00: return "ROM ONLY";
    case 0x01: return "MBC1";
    case 0x02: return "MBC1+RAM";
    case 0x03: return "MBC1+BAT";
    case 0x05: return "MBC2";
    case 0x06: return "MBC2+BAT";
    case 0x08: case 0x09: return "ROM+RAM";
    case 0x0F: case 0x10: return "MBC3+RTC";
    case 0x11: case 0x12: return "MBC3";
    case 0x13: return "MBC3+BAT";
    case 0x19: case 0x1A: return "MBC5";
    case 0x1B: return "MBC5+BAT";
    case 0x1C: case 0x1D: case 0x1E: return "MBC5+RUM";
    default:   return "MBC?";
    }
}

static int ends_with_gb_ext(const char *name) {
    size_t n = strlen(name);
    if (n >= 4 && strcasecmp(name + n - 3, ".gb") == 0) return 1;
    if (n >= 5 && strcasecmp(name + n - 4, ".gbc") == 0) return 1;
    return 0;
}

static void make_ext_name(const char *rom_name, const char *ext, char *out, size_t max_len) {
    size_t elen = strlen(ext);
    if (max_len <= elen + 1) {
        if (max_len) out[0] = '\0';
        return;
    }
    strncpy(out, rom_name, max_len - elen - 1);
    out[max_len - elen - 1] = '\0';
    char *dot = strrchr(out, '.');
    if (dot) *dot = '\0';
    strncat(out, ext, max_len - strlen(out) - 1);
}

static int fs_is_mounted(void) {
    return (g_os && g_os->sys_info) ? (g_os->sys_info(3) != 0) : 0;
}

/* --- Peanut-GB Callbacks (Hot Path) --- */
static uint8_t cb_rom_read(struct gb_s *gb, const uint_fast32_t addr) {
    EmuState *s = (EmuState *)gb->direct.priv;
    if (s->rom_mask) return s->rom_ptr[addr & s->rom_mask];
    if (s->rom_len == 0) return 0xFF;
    return s->rom_ptr[addr % s->rom_len];
}

static uint8_t cb_cart_ram_read(struct gb_s *gb, const uint_fast32_t addr) {
    EmuState *s = (EmuState *)gb->direct.priv;
    if (!s->cart_ram || s->cart_ram_sz == 0) return 0xFF;
    if (s->ram_mask) return s->cart_ram[addr & s->ram_mask];
    return s->cart_ram[addr % s->cart_ram_sz];
}

static void cb_cart_ram_write(struct gb_s *gb, const uint_fast32_t addr, const uint8_t val) {
    EmuState *s = (EmuState *)gb->direct.priv;
    if (!s->cart_ram || s->cart_ram_sz == 0) return;
    uint32_t idx = s->ram_mask ? (addr & s->ram_mask) : (uint32_t)(addr % s->cart_ram_sz);
    if (s->cart_ram[idx] != val) {
        s->cart_ram[idx] = val;
        if (!s->ram_dirty) {
            s->ram_dirty = 1;
            s->ram_dirty_ms = g_os->ticks_ms();
        }
    }
}

static void cb_error(struct gb_s *gb, const enum gb_error_e gb_err, const uint16_t addr) {
    EmuState *s = (EmuState *)gb->direct.priv;
    snprintf(s->err_msg, sizeof(s->err_msg), "GB ERR %d @ 0x%04X", (int)gb_err, (unsigned)addr);
    set_toast(s, s->err_msg, 0x00FF5060u, 8000);
    s->paused = 1;
}

static void cb_lcd_draw_line(struct gb_s *gb, const uint8_t *pixels, const uint_fast8_t line) {
    EmuState *s = (EmuState *)gb->direct.priv;
    if (line >= LCD_HEIGHT) return;
    const uint32_t *lut = s->pal_lut;
    uint32_t *dst = &s->fb[(uint32_t)line * LCD_WIDTH];
    for (int x = 0; x < LCD_WIDTH; x++) {
        dst[x] = lut[pixels[x] & 0x3Fu];
    }
}

static void rebind_gb_callbacks(EmuState *s) {
    s->gb.gb_rom_read = cb_rom_read;
    s->gb.gb_cart_ram_read = cb_cart_ram_read;
    s->gb.gb_cart_ram_write = cb_cart_ram_write;
    s->gb.gb_error = cb_error;
    s->gb.gb_serial_tx = NULL;
    s->gb.gb_serial_rx = NULL;
    s->gb.gb_bootrom_read = NULL;
    s->gb.display.lcd_draw_line = cb_lcd_draw_line;
    s->gb.direct.priv = s;
    s->gb.direct.joypad = 0xFF;
}

/* --- Prefs Persistence ("peanutgb.cfg") --- */
static void save_prefs(EmuState *s) {
    if (!fs_is_mounted()) return;
    char buf[96];
    const char *rn = "";
    if (!s->is_builtin && s->rom_idx >= 0 && s->rom_idx < s->rom_count) {
        rn = s->roms[s->rom_idx].name;
    }
    int n = snprintf(buf, sizeof(buf), "pal=%d\nspd=%d\nrom=%s\n", s->pal_idx, s->spd_mode, rn);
    if (n > 0) g_os->fs_write("peanutgb.cfg", buf, (uint32_t)n);
}

static void load_prefs(EmuState *s, char *out_rom, size_t out_max) {
    out_rom[0] = '\0';
    if (!fs_is_mounted()) return;
    char buf[128];
    int rd = g_os->fs_read("peanutgb.cfg", buf, sizeof(buf) - 1);
    if (rd <= 0) return;
    buf[rd] = '\0';

    char *p = buf;
    while (*p) {
        char *eol = strchr(p, '\n');
        if (eol) *eol = '\0';
        size_t len = strlen(p);
        while (len > 0 && (p[len - 1] == '\r' || p[len - 1] == ' ')) p[--len] = '\0';

        if (strncmp(p, "pal=", 4) == 0) {
            int v = atoi(p + 4);
            if (v >= 0 && v < PAL_COUNT) s->pal_idx = v;
        } else if (strncmp(p, "spd=", 4) == 0) {
            int v = atoi(p + 4);
            if (v >= 0 && v < SPD_COUNT) s->spd_mode = v;
        } else if (strncmp(p, "rom=", 4) == 0) {
            strncpy(out_rom, p + 4, out_max - 1);
            out_rom[out_max - 1] = '\0';
        }
        if (!eol) break;
        p = eol + 1;
    }
}

/* --- ROM / Save / State Management --- */
static void flush_cart_ram(EmuState *s) {
    if (!s->cart_ram || s->cart_ram_sz == 0 || s->is_builtin) return;
    if (s->rom_idx < 0 || s->rom_idx >= s->rom_count) return;
    if (!fs_is_mounted()) return;
    char sav[32];
    make_ext_name(s->roms[s->rom_idx].name, ".sav", sav, sizeof(sav));
    if (g_os->fs_write(sav, s->cart_ram, (uint32_t)s->cart_ram_sz) == 0) {
        s->ram_dirty = 0;
        s->roms[s->rom_idx].has_sav = 1;
    }
}

static void free_rom_buffers(EmuState *s) {
    flush_cart_ram(s);
    if (s->cart_ram) { free(s->cart_ram); s->cart_ram = NULL; s->cart_ram_sz = 0; s->ram_mask = 0; }
    if (s->rom_alloc) { free(s->rom_alloc); s->rom_alloc = NULL; }
    s->rom_ptr = NULL;
    s->rom_len = 0;
    s->rom_mask = 0;
    s->ram_dirty = 0;
}

static void scan_roms(EmuState *s) {
    s->rom_count = 0;
    if (g_os->fs_list && fs_is_mounted()) {
        HackFSEntry ent;
        for (uint32_t i = 0; i < 64 && s->rom_count < MAX_ROMS - 1; i++) {
            if (g_os->fs_list(i, &ent) != 0) break;
            if (ends_with_gb_ext(ent.name)) {
                RomEntry *r = &s->roms[s->rom_count++];
                strncpy(r->name, ent.name, 31);
                r->name[31] = '\0';
                r->size = ent.size;
                r->is_builtin = 0;
                char sav[32];
                HackFSStat st;
                make_ext_name(r->name, ".sav", sav, sizeof(sav));
                r->has_sav = (g_os->fs_stat(sav, &st) == 0) ? 1 : 0;
            }
        }
    }
    /* Append built-in demo ROM at the end so HackFS ROMs show first */
    RomEntry *b = &s->roms[s->rom_count++];
    strncpy(b->name, "HACKBOY DEMO (Built-in)", 31);
    b->name[31] = '\0';
    b->size = (uint32_t)sizeof(builtin_gb_rom);
    b->has_sav = 0;
    b->is_builtin = 1;

    if (s->sel_idx >= s->rom_count) s->sel_idx = 0;
    if (s->sel_idx < 0) s->sel_idx = 0;
}

static int find_rom_by_name(const EmuState *s, const char *name) {
    if (!name || !name[0]) return -1;
    for (int i = 0; i < s->rom_count; i++) {
        if (!s->roms[i].is_builtin && strcasecmp(s->roms[i].name, name) == 0) return i;
    }
    return -1;
}

static void init_gb_rtc_from_os(struct gb_s *gb) {
    if (!g_os->rtc_get) return;
    HackRTC r;
    g_os->rtc_get(&r);
    struct tm t;
    memset(&t, 0, sizeof(t));
    t.tm_sec = r.sec;
    t.tm_min = r.min;
    t.tm_hour = r.hour;
    t.tm_mday = r.day;
    t.tm_mon = r.month > 0 ? r.month - 1 : 0;
    t.tm_year = r.year >= 1900 ? r.year - 1900 : 126;
    gb_set_rtc(gb, &t);
}

static int start_loaded_rom(EmuState *s, int keep_err) {
    if (!keep_err) s->err_msg[0] = '\0';
    s->frames = 0;
    s->fps = 0;
    s->fps_accum = 0;
    s->fps_last_ms = g_os->ticks_ms();
    s->paused = 0;
    s->ram_dirty = 0;

    s->rom_mask = is_pow2(s->rom_len) ? (s->rom_len - 1u) : 0;
    s->rom_crc32 = crc32_sample(s->rom_ptr, s->rom_len);

    memset(&s->gb, 0, sizeof(s->gb));
    memset(s->fb, 0, sizeof(s->fb));

    enum gb_init_error_e err = gb_init(&s->gb, cb_rom_read, cb_cart_ram_read, cb_cart_ram_write, cb_error, s);
    if (err == GB_INIT_INVALID_CHECKSUM && s->rom_alloc && s->rom_len >= 0x150) {
        /* Auto-fix bad header checksum on RAM copy only */
        uint8_t x = 0;
        for (uint16_t i = 0x0134; i <= 0x014C; i++) {
            x = (uint8_t)(x - s->rom_alloc[i] - 1);
        }
        s->rom_alloc[0x014D] = x;
        s->rom_crc32 = crc32_sample(s->rom_ptr, s->rom_len);
        err = gb_init(&s->gb, cb_rom_read, cb_cart_ram_read, cb_cart_ram_write, cb_error, s);
        if (err == GB_INIT_NO_ERROR) {
            set_toast(s, "Fixed ROM header checksum", 0x00FFB840u, 4500);
        }
    }
    if (err != GB_INIT_NO_ERROR) {
        snprintf(s->err_msg, sizeof(s->err_msg), "gb_init failed (%d)", (int)err);
        set_toast(s, s->err_msg, 0x00FF5060u, 6000);
        return -1;
    }

    init_gb_rtc_from_os(&s->gb);
    strncpy(s->mapper_str, mbc_name(s->rom_ptr[0x0147]), sizeof(s->mapper_str) - 1);
    s->mapper_str[sizeof(s->mapper_str) - 1] = '\0';

    size_t ram_sz = 0;
    if (gb_get_save_size_s(&s->gb, &ram_sz) == 0 && ram_sz > 0) {
        s->cart_ram = (uint8_t *)calloc(1, ram_sz);
        if (s->cart_ram) {
            s->cart_ram_sz = ram_sz;
            s->ram_mask = is_pow2((uint32_t)ram_sz) ? ((uint32_t)ram_sz - 1u) : 0;
            if (!s->is_builtin && s->rom_idx >= 0 && s->rom_idx < s->rom_count && fs_is_mounted()) {
                char sav[32];
                make_ext_name(s->roms[s->rom_idx].name, ".sav", sav, sizeof(sav));
                int rd = g_os->fs_read(sav, s->cart_ram, (uint32_t)ram_sz);
                if (rd > 0) s->roms[s->rom_idx].has_sav = 1;
            }
        }
    }

    gb_init_lcd(&s->gb, cb_lcd_draw_line);
    rebuild_pal_lut(s);
    apply_speed_mode(s);
    gb_get_rom_name(&s->gb, s->title);
    if (!s->title[0]) strcpy(s->title, s->is_builtin ? "HACKBOY DEMO" : "GAME BOY");

    if (g_os->win_set_title) {
        char wtitle[40];
        snprintf(wtitle, sizeof(wtitle), "Peanut-GB - %s", s->title);
        g_os->win_set_title(s->slot_id, wtitle);
    }

    /* Render 1 initial frame immediately so window opens cleanly */
    gb_run_frame(&s->gb);
    s->frames = 1;
    s->last_poll_ms = g_os->ticks_ms();
    return 0;
}

static int load_rom_index(EmuState *s, int idx, int keep_err) {
    free_rom_buffers(s);
    if (!keep_err) s->err_msg[0] = '\0';

    if (idx < 0 || idx >= s->rom_count) {
        idx = s->rom_count - 1;
    }
    if (idx < 0) return -1;

    if (s->roms[idx].is_builtin) {
        s->rom_idx = idx;
        s->sel_idx = idx;
        s->is_builtin = 1;
        s->is_ram_dl = 0;
        s->rom_ptr = builtin_gb_rom;
        s->rom_len = (uint32_t)sizeof(builtin_gb_rom);
        return start_loaded_rom(s, keep_err);
    }

    HackFSStat st;
    if (g_os->fs_stat(s->roms[idx].name, &st) != 0 || st.size < 0x150 || st.size > MAX_ROM_BYTES) {
        snprintf(s->err_msg, sizeof(s->err_msg), "Bad ROM size: %u B", (unsigned)st.size);
        set_toast(s, s->err_msg, 0x00FF5060u, 7000);
        return load_rom_index(s, s->rom_count - 1, 1);
    }

    uint32_t alloc_sz = (st.size + 511u) & ~511u;
    uint8_t *buf = (uint8_t *)malloc(alloc_sz);
    if (!buf) {
        snprintf(s->err_msg, sizeof(s->err_msg), "OOM allocating %u KB", (unsigned)(alloc_sz / 1024u));
        set_toast(s, s->err_msg, 0x00FF5060u, 7000);
        return load_rom_index(s, s->rom_count - 1, 1);
    }

    int rd = g_os->fs_read(s->roms[idx].name, buf, alloc_sz);
    if (rd < (int)st.size) {
        free(buf);
        snprintf(s->err_msg, sizeof(s->err_msg), "Read %d/%u B (kernel cap?)", rd, (unsigned)st.size);
        set_toast(s, s->err_msg, 0x00FF5060u, 7000);
        return load_rom_index(s, s->rom_count - 1, 1);
    }

    s->rom_idx = idx;
    s->sel_idx = idx;
    s->is_builtin = 0;
    s->is_ram_dl = 0;
    s->rom_alloc = buf;
    s->rom_ptr = buf;
    s->rom_len = st.size;

    int rc = start_loaded_rom(s, keep_err);
    if (rc != 0) {
        return load_rom_index(s, s->rom_count - 1, 1);
    }
    save_prefs(s);
    return 0;
}

/* --- Save State / Load State --- */
static void save_state(EmuState *s) {
    flush_cart_ram(s);
    uint32_t total = (uint32_t)(sizeof(StateHeader) + sizeof(struct gb_s) + s->cart_ram_sz);
    uint8_t *buf = (uint8_t *)malloc(total);
    if (!buf) {
        set_toast(s, "OOM saving state!", 0x00FF5060u, 3500);
        return;
    }
    StateHeader hdr;
    hdr.magic = STATE_MAGIC;
    hdr.version = STATE_VERSION;
    hdr.gb_struct_sz = (uint32_t)sizeof(struct gb_s);
    hdr.rom_crc32 = s->rom_crc32;
    hdr.cart_ram_sz = (uint32_t)s->cart_ram_sz;
    hdr.frames = s->frames;

    memcpy(buf, &hdr, sizeof(hdr));
    memcpy(buf + sizeof(hdr), &s->gb, sizeof(struct gb_s));
    if (s->cart_ram && s->cart_ram_sz > 0) {
        memcpy(buf + sizeof(hdr) + sizeof(struct gb_s), s->cart_ram, s->cart_ram_sz);
    }

    if (s->quick_state) free(s->quick_state);
    s->quick_state = buf;
    s->quick_state_sz = total;
    s->quick_state_crc = s->rom_crc32;

    int wrote_disk = 0;
    if (!s->is_builtin && s->rom_idx >= 0 && s->rom_idx < s->rom_count && fs_is_mounted()) {
        char sta[32];
        make_ext_name(s->roms[s->rom_idx].name, ".sta", sta, sizeof(sta));
        if (g_os->fs_write(sta, buf, total) == 0) wrote_disk = 1;
    }

    s->save_flash_until = g_os->ticks_ms() + 350;
    if (wrote_disk) set_toast(s, "Saved state + SRAM!", 0x0050F090u, 2500);
    else set_toast(s, "Saved RAM state!", 0x0050F090u, 2500);
    if (g_os->sound_beep) g_os->sound_beep(880, 35);
}

static void load_state(EmuState *s) {
    uint8_t *buf = NULL;
    uint32_t sz = 0;
    int temp_alloc = 0;

    if (s->quick_state && s->quick_state_crc == s->rom_crc32) {
        buf = s->quick_state;
        sz = s->quick_state_sz;
    } else if (!s->is_builtin && s->rom_idx >= 0 && s->rom_idx < s->rom_count && fs_is_mounted()) {
        char sta[32];
        HackFSStat st;
        make_ext_name(s->roms[s->rom_idx].name, ".sta", sta, sizeof(sta));
        if (g_os->fs_stat(sta, &st) == 0 && st.size >= sizeof(StateHeader) + sizeof(struct gb_s)) {
            uint32_t alloc_sz = (st.size + 511u) & ~511u;
            buf = (uint8_t *)malloc(alloc_sz);
            if (buf) {
                int rd = g_os->fs_read(sta, buf, alloc_sz);
                if (rd >= (int)st.size) {
                    sz = st.size;
                    temp_alloc = 1;
                } else {
                    free(buf);
                    buf = NULL;
                }
            }
        }
    }

    if (!buf || sz < sizeof(StateHeader) + sizeof(struct gb_s)) {
        if (temp_alloc) free(buf);
        set_toast(s, "No saved state found", 0x00FFB840u, 2500);
        return;
    }

    StateHeader hdr;
    memcpy(&hdr, buf, sizeof(hdr));
    if (hdr.magic != STATE_MAGIC || hdr.version != STATE_VERSION ||
        hdr.gb_struct_sz != (uint32_t)sizeof(struct gb_s) ||
        hdr.rom_crc32 != s->rom_crc32 ||
        hdr.cart_ram_sz != (uint32_t)s->cart_ram_sz ||
        sz < (uint32_t)(sizeof(StateHeader) + sizeof(struct gb_s) + s->cart_ram_sz)) {
        if (temp_alloc) free(buf);
        set_toast(s, "State incompatible!", 0x00FF5060u, 3000);
        return;
    }

    memcpy(&s->gb, buf + sizeof(hdr), sizeof(struct gb_s));
    if (s->cart_ram && s->cart_ram_sz > 0) {
        memcpy(s->cart_ram, buf + sizeof(hdr) + sizeof(struct gb_s), s->cart_ram_sz);
    }
    s->frames = hdr.frames;
    if (temp_alloc) free(buf);

    /* CRITICAL: Rebind all runtime function pointers & priv */
    rebind_gb_callbacks(s);
    apply_speed_mode(s);
    gb_run_frame(&s->gb);
    s->save_flash_until = g_os->ticks_ms() + 350;
    set_toast(s, "State loaded!", 0x0040E8FFu, 2500);
    if (g_os->sound_beep) g_os->sound_beep(1100, 35);
}

/* --- Direct HTTP/HTTPS ROM Downloader --- */
static void sanitize_url_rom_name(const char *url, char *out, size_t max_len) {
    const char *base = strrchr(url, '/');
    base = base ? (base + 1) : url;
    char clean[32];
    size_t len = 0;
    for (size_t i = 0; base[i] && base[i] != '?' && base[i] != '#' && len < 26; i++) {
        char c = base[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.') {
            clean[len++] = c;
        } else if (c == ' ' || (c == '%' && base[i+1] == '2' && base[i+2] == '0')) {
            clean[len++] = '_';
            if (c == '%') i += 2;
        }
    }
    clean[len] = '\0';
    if (len < 4) {
        strncpy(out, "dl_rom.gb", max_len - 1);
        out[max_len - 1] = '\0';
        return;
    }
    if (!ends_with_gb_ext(clean)) {
        strncat(clean, ".gb", sizeof(clean) - strlen(clean) - 1);
    }
    strncpy(out, clean, max_len - 1);
    out[max_len - 1] = '\0';
}

static void download_rom_url(EmuState *s) {
    if (!g_os->http_get) {
        set_toast(s, "HTTP unavailable", 0x00FF5060u, 3500);
        return;
    }
    if (strncmp(s->url_buf, "http://", 7) != 0 && strncmp(s->url_buf, "https://", 8) != 0) {
        set_toast(s, "URL must start http(s)://", 0x00FF5060u, 3500);
        return;
    }
    uint8_t *buf = (uint8_t *)malloc(DL_ROM_MAX);
    if (!buf) {
        set_toast(s, "OOM for download buffer", 0x00FF5060u, 3500);
        return;
    }

    set_toast(s, "Downloading ROM...", 0x0040E8FFu, 15000);
    g_os->request_redraw();

    int http_st = 0;
    int rd = g_os->http_get(s->url_buf, buf, DL_ROM_MAX, &http_st);
    if (rd < 0x150 || (http_st != 0 && http_st != 200)) {
        free(buf);
        char msg[48];
        if (http_st > 0 && http_st != 200) snprintf(msg, sizeof(msg), "HTTP %d", http_st);
        else snprintf(msg, sizeof(msg), "Download failed (%d B)", rd);
        set_toast(s, msg, 0x00FF5060u, 5000);
        return;
    }

    char fname[32];
    sanitize_url_rom_name(s->url_buf, fname, sizeof(fname));
    if (fs_is_mounted() && g_os->fs_write(fname, buf, (uint32_t)rd) == 0) {
        free(buf);
        scan_roms(s);
        int idx = find_rom_by_name(s, fname);
        s->url_open = 0;
        s->url_focus = 0;
        s->view_mode = VIEW_PLAY;
        if (idx >= 0) {
            load_rom_index(s, idx, 0);
            char msg[48];
            snprintf(msg, sizeof(msg), "Saved & loaded %s", fname);
            set_toast(s, msg, 0x0050F090u, 3500);
        }
        return;
    }

    /* Fallback: boot directly from RAM when HackFS is unmounted */
    free_rom_buffers(s);
    s->rom_alloc = buf;
    s->rom_ptr = buf;
    s->rom_len = (uint32_t)rd;
    s->rom_idx = -1;
    s->is_builtin = 0;
    s->is_ram_dl = 1;
    s->url_open = 0;
    s->url_focus = 0;
    s->view_mode = VIEW_PLAY;
    if (start_loaded_rom(s, 0) != 0) {
        load_rom_index(s, s->rom_count - 1, 1);
    } else {
        set_toast(s, "Loaded ROM in RAM", 0x0050F090u, 3500);
    }
}

/* --- File Manager Handoff ("peanutgb.rom") --- */
static int check_handoff_rom(EmuState *s) {
    if (!fs_is_mounted()) return 0;
    HackFSStat st;
    if (g_os->fs_stat("peanutgb.rom", &st) != 0) return 0;
    char name[32];
    int rd = g_os->fs_read("peanutgb.rom", name, sizeof(name) - 1);
    g_os->fs_delete("peanutgb.rom");
    if (rd <= 0) return 0;
    name[rd] = '\0';
    while (rd > 0 && (name[rd - 1] == '\r' || name[rd - 1] == '\n' || name[rd - 1] == ' ')) {
        name[--rd] = '\0';
    }
    if (!name[0]) return 0;

    scan_roms(s);
    int idx = find_rom_by_name(s, name);
    if (idx < 0) {
        char msg[48];
        snprintf(msg, sizeof(msg), "ROM not found: %.20s", name);
        set_toast(s, msg, 0x00FF5060u, 5000);
        return 0;
    }
    s->view_mode = VIEW_PLAY;
    s->url_open = 0;
    s->url_focus = 0;
    if (load_rom_index(s, idx, 0) == 0) {
        set_toast(s, "Loaded from File Manager", 0x0050F090u, 2500);
        return 1;
    }
    return 0;
}

/* --- Input Helpers --- */
static void press_gb_btn(EmuState *s, int btn, uint32_t hold_ms) {
    if (btn < 0 || btn >= 8) return;
    s->btn_until_ms[btn] = g_os->ticks_ms() + hold_ms;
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

static int btn_is_down(const EmuState *s, int btn) {
    return (s->gb.direct.joypad & (1u << btn)) == 0;
}

/* --- Responsive Shared Layout --- */
static void compute_layout(int cw, int ch, Layout *L) {
    memset(L, 0, sizeof(*L));
    L->cw = cw;
    L->ch = ch;

    /* Top toolbar: 7 buttons */
    int bx = 8, by = TOOLBAR_Y, bh = TOOLBAR_H, gap = 4;
    int bw_roms = 54, bw_pal = 46, bw_spd = 42, bw_save = 50, bw_load = 50, bw_pause = 54, bw_reset = 52;
    L->tb_roms  = (Rect){ bx, by, bw_roms,  bh }; bx += bw_roms  + gap;
    L->tb_pal   = (Rect){ bx, by, bw_pal,   bh }; bx += bw_pal   + gap;
    L->tb_spd   = (Rect){ bx, by, bw_spd,   bh }; bx += bw_spd   + gap;
    L->tb_save  = (Rect){ bx, by, bw_save,  bh }; bx += bw_save  + gap;
    L->tb_load  = (Rect){ bx, by, bw_load,  bh }; bx += bw_load  + gap;
    L->tb_pause = (Rect){ bx, by, bw_pause, bh }; bx += bw_pause + gap;
    L->tb_reset = (Rect){ bx, by, bw_reset, bh };

    L->sb_w = SB_W;
    L->sb_x = cw - L->sb_w - 6;
    L->sb_y = 36;

    L->left_x = 8;
    L->left_y = 36;
    L->left_w = L->sb_x - L->left_x - 8;
    L->left_h = ch - L->left_y - STATUS_H - 4;
    if (L->left_w < 170) L->left_w = 170;
    if (L->left_h < 160) L->left_h = 160;

    /* Integer LCD scaling inside left bezel */
    int avail_w = L->left_w - 14;
    int avail_h = L->left_h - 24;
    int sc = 1;
    for (int k = 4; k >= 1; k--) {
        if (LCD_WIDTH * k <= avail_w && LCD_HEIGHT * k <= avail_h) {
            sc = k;
            break;
        }
    }
    L->lcd_scale = sc;
    L->lcd_dw = LCD_WIDTH * sc;
    L->lcd_dh = LCD_HEIGHT * sc;
    L->bz_w = L->lcd_dw + 14;
    L->bz_h = L->lcd_dh + 24;
    L->bz_x = L->left_x + (L->left_w - L->bz_w) / 2;
    L->bz_y = L->left_y + (L->left_h - L->bz_h) / 2;
    L->lcd_dx = L->bz_x + 7;
    L->lcd_dy = L->bz_y + 19;

    /* Sidebar X41 Stylus Gamepad (compact vertical fit even at ch=328) */
    int sx = L->sb_x;
    L->btn_u   = (Rect){ sx + 64, 128, 46, 24 };
    L->btn_l   = (Rect){ sx + 14, 154, 46, 24 };
    L->btn_r   = (Rect){ sx + 114, 154, 46, 24 };
    L->btn_d   = (Rect){ sx + 64, 180, 46, 24 };
    L->btn_b   = (Rect){ sx + 14, 212, 68, 24 };
    L->btn_a   = (Rect){ sx + 92, 212, 68, 24 };
    L->btn_sel = (Rect){ sx + 14, 240, 68, 22 };
    L->btn_sta = (Rect){ sx + 92, 240, 68, 22 };

    /* ROM browser controls inside left area */
    int ry = L->left_y + 6;
    L->br_play   = (Rect){ L->left_x + L->left_w - 56, ry, 50, 22 };
    L->br_url    = (Rect){ L->left_x + L->left_w - 114, ry, 54, 22 };
    L->br_rescan = (Rect){ L->left_x + L->left_w - 178, ry, 60, 22 };

    L->list_x = L->left_x + 4;
    L->list_w = L->left_w - 8;
    L->list_y = L->left_y + 34;
    L->list_h = L->left_h - 38;

    int url_bar_y = L->left_y + 32;
    L->url_close = (Rect){ L->left_x + L->left_w - 28, url_bar_y, 24, 22 };
    L->url_get   = (Rect){ L->left_x + L->left_w - 72, url_bar_y, 40, 22 };
    L->url_paste = (Rect){ L->left_x + L->left_w - 128, url_bar_y, 52, 22 };
    L->url_box   = (Rect){ L->left_x + 6, url_bar_y, L->left_w - 138, 22 };
}

/* --- Drawing --- */
static void draw_btn_r(const Rect *r, const char *label, uint32_t flags) {
    g_os->ui_draw_btn(r->x, r->y, r->w, r->h, label, flags);
}

static void draw_rom_browser(EmuState *s, const Layout *L, int cx, int cy) {
    uint32_t accent = g_os->theme_color(THM_ACCENT);
    g_os->gfx_fill_rect(cx + L->left_x, cy + L->left_y, L->left_w, L->left_h, 0x000A1420u);
    g_os->gfx_rect_outline(cx + L->left_x, cy + L->left_y, L->left_w, L->left_h, accent);

    /* Sub-header */
    char hdr[32];
    int fs_roms = (s->rom_count > 0) ? (s->rom_count - 1) : 0;
    snprintf(hdr, sizeof(hdr), "ROMS (%d)", fs_roms);
    g_os->gfx_draw_string(cx + L->left_x + 8, cy + L->left_y + 9, hdr, accent);
    draw_btn_r(&L->br_rescan, "Rescan", 0);
    draw_btn_r(&L->br_url, "URL...", s->url_open ? 1 : 0);
    draw_btn_r(&L->br_play, "Play", 1);

    int list_top = L->list_y;
    int list_h = L->list_h;

    if (s->url_open) {
        /* Inline HTTP/HTTPS URL bar */
        g_os->gfx_fill_rect(cx + L->url_box.x, cy + L->url_box.y,
                            L->url_box.w, L->url_box.h,
                            s->url_focus ? 0x00102840u : 0x000C1C2Cu);
        g_os->gfx_rect_outline(cx + L->url_box.x, cy + L->url_box.y,
                               L->url_box.w, L->url_box.h,
                               s->url_focus ? accent : 0x00406078u);
        int max_chars = (L->url_box.w - 10) / 8;
        if (max_chars < 4) max_chars = 4;
        const char *disp = s->url_len > max_chars ? (s->url_buf + (s->url_len - max_chars)) : s->url_buf;
        if (s->url_len == 0) {
            g_os->gfx_draw_string_trunc(cx + L->url_box.x + 5, cy + L->url_box.y + 3,
                                        "http://host/game.gb", 0x00587088u, max_chars);
        } else {
            g_os->gfx_draw_string_trunc(cx + L->url_box.x + 5, cy + L->url_box.y + 3,
                                        disp, 0x00E8F8FFu, max_chars);
        }
        draw_btn_r(&L->url_paste, "Paste", 0);
        draw_btn_r(&L->url_get, "Get", 1);
        draw_btn_r(&L->url_close, "X", 0);
        list_top += 28;
        list_h -= 28;
    }

    int vis = list_h / ROM_ROW_H;
    if (vis < 1) vis = 1;
    if (s->list_scroll < 0) s->list_scroll = 0;
    if (s->rom_count > vis && s->list_scroll > s->rom_count - vis) {
        s->list_scroll = s->rom_count - vis;
    }
    if (s->rom_count <= vis) s->list_scroll = 0;

    g_os->gfx_fill_rect(cx + L->list_x, cy + list_top, L->list_w, list_h, 0x00070E16u);
    g_os->gfx_rect_outline(cx + L->list_x, cy + list_top, L->list_w, list_h, 0x00243C54u);

    for (int i = 0; i < vis && (s->list_scroll + i) < s->rom_count; i++) {
        int idx = s->list_scroll + i;
        const RomEntry *r = &s->roms[idx];
        int ry = list_top + i * ROM_ROW_H + 1;
        if (idx == s->sel_idx) {
            g_os->gfx_fill_rect(cx + L->list_x + 1, cy + ry, L->list_w - 2, ROM_ROW_H - 1, 0x00184060u);
        } else if (idx == s->rom_idx) {
            g_os->gfx_fill_rect(cx + L->list_x + 1, cy + ry, L->list_w - 2, ROM_ROW_H - 1, 0x00102838u);
        }

        const char *pfx = (idx == s->rom_idx) ? ">" : " ";
        g_os->gfx_draw_string(cx + L->list_x + 4, cy + ry + 2, pfx, 0x0050FF90u);

        char sz_str[16];
        fmt_size_kb(r->size, sz_str, sizeof(sz_str));
        int name_max = (L->list_w - 110) / 8;
        if (name_max < 8) name_max = 8;
        uint32_t fg = (idx == s->sel_idx) ? 0x00FFFFFFu : (r->is_builtin ? 0x0090C8E0u : 0x00D8E8F0u);
        g_os->gfx_draw_string_trunc(cx + L->list_x + 14, cy + ry + 2, r->name, fg, name_max);

        if (r->has_sav) {
            g_os->gfx_draw_string(cx + L->list_x + L->list_w - 92, cy + ry + 2, "[SAV]", 0x0050F090u);
        }
        g_os->gfx_draw_string(cx + L->list_x + L->list_w - 48, cy + ry + 2, sz_str, 0x0080A8C0u);
    }

    /* Helpful guide when no HackFS ROMs are found */
    if (fs_roms == 0 && vis >= 6) {
        int gy = list_top + 2 * ROM_ROW_H + 14;
        g_os->gfx_draw_string(cx + L->list_x + 10, cy + gy,      "No .gb ROMs on HackFS yet:", 0x00FFB840u);
        g_os->gfx_draw_string(cx + L->list_x + 10, cy + gy + 18, "1. Click [URL...] to download", 0x0098B8D0u);
        g_os->gfx_draw_string(cx + L->list_x + 10, cy + gy + 36, "2. Or copy via FileMgr SMB/SFTP", 0x0098B8D0u);
        g_os->gfx_draw_string(cx + L->list_x + 10, cy + gy + 54, "3. Or drop *.gb into repo root", 0x0098B8D0u);
    }
}

static void emu_draw(uint32_t ctx, int cx, int cy, int cw, int ch) {
    (void)ctx;
    EmuState *s = g_emu;
    if (!s) return;
    s->last_cw = cw;
    s->last_ch = ch;

    Layout L;
    compute_layout(cw, ch, &L);

    uint32_t bg = g_os->theme_color(THM_FRAME);
    uint32_t accent = g_os->theme_color(THM_ACCENT);
    g_os->gfx_fill_rect(cx, cy, cw, ch, bg);

    /* Top Toolbar */
    draw_btn_r(&L.tb_roms,  "ROMs", s->view_mode == VIEW_ROMS ? 1 : 0);
    draw_btn_r(&L.tb_pal,   "Pal",  0);
    draw_btn_r(&L.tb_spd,   g_spd_labels[s->spd_mode & 3], s->spd_mode != SPD_1X ? 1 : 0);
    draw_btn_r(&L.tb_save,  "Save", 0);
    draw_btn_r(&L.tb_load,  "Load", 0);
    draw_btn_r(&L.tb_pause, s->paused ? "Play" : "Pause", s->paused ? 1 : 0);
    draw_btn_r(&L.tb_reset, "Reset", 0);

    uint32_t now = g_os->ticks_ms();

    /* Left Main Area: LCD or ROM Browser */
    if (s->view_mode == VIEW_ROMS) {
        draw_rom_browser(s, &L, cx, cy);
    } else {
        /* Game Boy Bezel */
        g_os->gfx_fill_rect(cx + L.bz_x, cy + L.bz_y, L.bz_w, L.bz_h, 0x00141C28u);
        g_os->gfx_rect_outline(cx + L.bz_x, cy + L.bz_y, L.bz_w, L.bz_h, accent);

        /* Power / Activity LED */
        uint32_t led_col = 0x0040F070u;
        if ((int32_t)(s->save_flash_until - now) > 0) led_col = 0x0040F0FFu;
        else if (s->paused) led_col = 0x00FFB830u;
        else if (s->err_msg[0]) led_col = 0x00FF4050u;
        g_os->gfx_fill_rect(cx + L.bz_x + 8, cy + L.bz_y + 6, 7, 7, led_col);

        char hdr[40];
        snprintf(hdr, sizeof(hdr), "PEANUT-GB 2.0  %dx", L.lcd_scale);
        g_os->gfx_draw_string_trunc(cx + L.bz_x + 22, cy + L.bz_y + 2, hdr, 0x0080A8C0u, (L.bz_w - 28) / 8);

        /* LCD Framebuffer */
        g_os->gfx_blit_argb_scaled(s->fb, LCD_WIDTH, LCD_HEIGHT,
                                   cx + L.lcd_dx, cy + L.lcd_dy, L.lcd_dw, L.lcd_dh);

        /* Toast or persistent error banner overlaid cleanly at top of LCD */
        const char *banner = NULL;
        uint32_t bcol = accent;
        if ((int32_t)(s->toast_until_ms - now) > 0 && s->toast_msg[0]) {
            banner = s->toast_msg;
            bcol = s->toast_col;
        } else if (s->err_msg[0]) {
            banner = s->err_msg;
            bcol = 0x00FF5060u;
        }
        if (banner) {
            int bh = 20;
            g_os->gfx_fill_rect(cx + L.lcd_dx + 2, cy + L.lcd_dy + 2, L.lcd_dw - 4, bh, 0x00081018u);
            g_os->gfx_rect_outline(cx + L.lcd_dx + 2, cy + L.lcd_dy + 2, L.lcd_dw - 4, bh, bcol);
            g_os->gfx_draw_string_trunc(cx + L.lcd_dx + 7, cy + L.lcd_dy + 4, banner, bcol, (L.lcd_dw - 14) / 8);
        }
    }

    /* Right Sidebar: Cartridge Info Card */
    int sx = L.sb_x;
    g_os->gfx_fill_rect(cx + sx, cy + L.sb_y, L.sb_w, 84, 0x000C1622u);
    g_os->gfx_rect_outline(cx + sx, cy + L.sb_y, L.sb_w, 84, accent);
    char line[32];
    g_os->gfx_draw_string_trunc(cx + sx + 6, cy + L.sb_y + 5, s->title, 0x00FFFFFFu, 20);
    char rsz[12];
    fmt_size_kb(s->rom_len, rsz, sizeof(rsz));
    snprintf(line, sizeof(line), "%s  %s", s->mapper_str, rsz);
    g_os->gfx_draw_string_trunc(cx + sx + 6, cy + L.sb_y + 23, line, 0x0080C0D8u, 20);
    snprintf(line, sizeof(line), "FPS:%2u  %s", s->fps, s->pal_idx >= 0 ? g_palettes[s->pal_idx & (PAL_COUNT - 1)].name : "");
    g_os->gfx_draw_string_trunc(cx + sx + 6, cy + L.sb_y + 41, line, 0x0050F090u, 20);
    snprintf(line, sizeof(line), "RAM:%uK %s", (unsigned)(s->cart_ram_sz / 1024u),
             s->ram_dirty ? "SAVE*" : (s->cart_ram_sz ? "OK" : "NONE"));
    g_os->gfx_draw_string_trunc(cx + sx + 6, cy + L.sb_y + 59, line,
                                s->ram_dirty ? 0x00FFB840u : 0x0090B0C8u, 20);

    /* Right Sidebar: X41 Stylus Gamepad with Live Pressed Highlight */
    draw_btn_r(&L.btn_u,   "U",   btn_is_down(s, GB_BTN_UP) ? 1 : 0);
    draw_btn_r(&L.btn_l,   "L",   btn_is_down(s, GB_BTN_LEFT) ? 1 : 0);
    draw_btn_r(&L.btn_r,   "R",   btn_is_down(s, GB_BTN_RIGHT) ? 1 : 0);
    draw_btn_r(&L.btn_d,   "D",   btn_is_down(s, GB_BTN_DOWN) ? 1 : 0);
    draw_btn_r(&L.btn_b,   "B",   btn_is_down(s, GB_BTN_B) ? 1 : 0);
    draw_btn_r(&L.btn_a,   "A",   btn_is_down(s, GB_BTN_A) ? 1 : 0);
    draw_btn_r(&L.btn_sel, "SEL", btn_is_down(s, GB_BTN_SELECT) ? 1 : 0);
    draw_btn_r(&L.btn_sta, "STA", btn_is_down(s, GB_BTN_START) ? 1 : 0);

    /* Compact keybind legend (safe above status bar even at min_h=376) */
    g_os->gfx_draw_string_trunc(cx + sx + 4, cy + 268, "WASD/Arr  Z=B X=A", 0x0088A8C0u, 21);
    g_os->gfx_draw_string_trunc(cx + sx + 4, cy + 284, "Tab=ROM C=Pal 5/8", 0x0088A8C0u, 21);

    /* Status Bar */
    char status[64];
    if (s->err_msg[0]) {
        snprintf(status, sizeof(status), "%s", s->err_msg);
    } else if ((int32_t)(s->toast_until_ms - now) > 0 && s->toast_msg[0]) {
        snprintf(status, sizeof(status), "%s", s->toast_msg);
    } else {
        snprintf(status, sizeof(status), "%s  F:%u  %u FPS  %s",
                 s->title, s->frames, s->fps, g_palettes[s->pal_idx & (PAL_COUNT - 1)].name);
    }
    g_os->ui_draw_status_bar(status, "Peanut-GB 2.0");
}

/* --- Keyboard Handler --- */
static void emu_key(uint32_t ctx, uint32_t ch, uint32_t mods) {
    (void)ctx; (void)mods;
    EmuState *s = g_emu;
    if (!s) return;

    /* URL Input Box mode */
    if (s->view_mode == VIEW_ROMS && s->url_open && s->url_focus) {
        if (ch == KEY_ESC) {
            s->url_open = 0;
            s->url_focus = 0;
        } else if (ch == KEY_ENTER) {
            download_rom_url(s);
        } else if (ch == KEY_BS) {
            if (s->url_len > 0) s->url_buf[--s->url_len] = '\0';
        } else if (ch == 0x16 && g_os->clip_get) { /* Ctrl+V paste */
            char tmp[URL_BUF_MAX];
            int n = g_os->clip_get(tmp, sizeof(tmp));
            if (n > 0) {
                strncpy(s->url_buf, tmp, URL_BUF_MAX - 1);
                s->url_buf[URL_BUF_MAX - 1] = '\0';
                s->url_len = (int)strlen(s->url_buf);
            }
        } else if (ch >= 32 && ch <= 126 && s->url_len < URL_BUF_MAX - 1) {
            s->url_buf[s->url_len++] = (char)ch;
            s->url_buf[s->url_len] = '\0';
        }
        g_os->request_redraw();
        return;
    }

    /* ROM Browser navigation mode */
    if (s->view_mode == VIEW_ROMS) {
        if (ch == '\t' || ch == KEY_ESC) {
            s->view_mode = VIEW_PLAY;
            s->url_open = 0;
            s->url_focus = 0;
        } else if (ch == KEY_UP || ch == 'w' || ch == 'W') {
            if (s->sel_idx > 0) s->sel_idx--;
            if (s->sel_idx < s->list_scroll) s->list_scroll = s->sel_idx;
        } else if (ch == KEY_DOWN || ch == 's' || ch == 'S') {
            if (s->sel_idx < s->rom_count - 1) s->sel_idx++;
            if (s->sel_idx >= s->list_scroll + 8) s->list_scroll = s->sel_idx - 7;
        } else if (ch == KEY_ENTER) {
            s->view_mode = VIEW_PLAY;
            load_rom_index(s, s->sel_idx, 0);
        } else if (ch == 'u' || ch == 'U') {
            s->url_open = 1;
            s->url_focus = 1;
        } else if (ch == 'r' || ch == 'R') {
            scan_roms(s);
            set_toast(s, "Rescanned HackFS", 0x0040E8FFu, 1500);
        }
        g_os->request_redraw();
        return;
    }

    /* Gameplay controls */
    if (ch == KEY_UP || ch == 'w' || ch == 'W')           press_gb_btn(s, GB_BTN_UP, 220);
    else if (ch == KEY_DOWN || ch == 's' || ch == 'S')    press_gb_btn(s, GB_BTN_DOWN, 220);
    else if (ch == KEY_LEFT || ch == 'a' || ch == 'A')    press_gb_btn(s, GB_BTN_LEFT, 220);
    else if (ch == KEY_RIGHT || ch == 'd' || ch == 'D')   press_gb_btn(s, GB_BTN_RIGHT, 220);
    else if (ch == 'x' || ch == 'X' || ch == 'j' || ch == 'J' || ch == '.') press_gb_btn(s, GB_BTN_A, 150);
    else if (ch == 'z' || ch == 'Z' || ch == 'k' || ch == 'K' || ch == ',') press_gb_btn(s, GB_BTN_B, 150);
    else if (ch == KEY_ENTER)                             press_gb_btn(s, GB_BTN_START, 160);
    else if (ch == ' ' || ch == KEY_BS)                   press_gb_btn(s, GB_BTN_SELECT, 160);
    else if (ch == '\t' || ch == KEY_ESC) {
        scan_roms(s);
        s->view_mode = VIEW_ROMS;
        g_os->request_redraw();
    } else if (ch == 'c' || ch == 'C') {
        s->pal_idx = (s->pal_idx + 1) & (PAL_COUNT - 1);
        rebuild_pal_lut(s);
        set_toast(s, g_palettes[s->pal_idx].name, 0x0040E8FFu, 1500);
        g_os->request_redraw();
    } else if (ch == '1' || ch == '2' || ch == '3' || ch == '4') {
        s->spd_mode = (int)(ch - '1');
        apply_speed_mode(s);
        char msg[24];
        snprintf(msg, sizeof(msg), "Speed: %s", g_spd_labels[s->spd_mode]);
        set_toast(s, msg, 0x0040E8FFu, 1500);
        g_os->request_redraw();
    } else if (ch == '5') {
        save_state(s);
        g_os->request_redraw();
    } else if (ch == '8') {
        load_state(s);
        g_os->request_redraw();
    } else if (ch == 'p' || ch == 'P') {
        s->paused = !s->paused;
        g_os->request_redraw();
    } else if (ch == 'r' || ch == 'R') {
        gb_reset(&s->gb);
        s->frames = 0;
        s->err_msg[0] = '\0';
        set_toast(s, "Reset", 0x00FFB840u, 1200);
        g_os->request_redraw();
    }
}

/* --- Mouse / Stylus Click Handler --- */
static void emu_click(uint32_t ctx, int rx, int ry, uint32_t buttons) {
    (void)ctx; (void)buttons;
    EmuState *s = g_emu;
    if (!s) return;

    Layout L;
    compute_layout(s->last_cw > 0 ? s->last_cw : 536, s->last_ch > 0 ? s->last_ch : 384, &L);

    /* Top Toolbar */
    if (pt_in(&L.tb_roms, rx, ry)) {
        if (s->view_mode == VIEW_ROMS) {
            s->view_mode = VIEW_PLAY;
            s->url_open = 0;
            s->url_focus = 0;
        } else {
            scan_roms(s);
            s->view_mode = VIEW_ROMS;
        }
        g_os->request_redraw();
        return;
    }
    if (pt_in(&L.tb_pal, rx, ry)) {
        s->pal_idx = (s->pal_idx + 1) & (PAL_COUNT - 1);
        rebuild_pal_lut(s);
        set_toast(s, g_palettes[s->pal_idx].name, 0x0040E8FFu, 1500);
        g_os->request_redraw();
        return;
    }
    if (pt_in(&L.tb_spd, rx, ry)) {
        s->spd_mode = (s->spd_mode + 1) % SPD_COUNT;
        apply_speed_mode(s);
        char msg[24];
        snprintf(msg, sizeof(msg), "Speed: %s", g_spd_labels[s->spd_mode]);
        set_toast(s, msg, 0x0040E8FFu, 1500);
        g_os->request_redraw();
        return;
    }
    if (pt_in(&L.tb_save, rx, ry)) {
        save_state(s);
        g_os->request_redraw();
        return;
    }
    if (pt_in(&L.tb_load, rx, ry)) {
        load_state(s);
        g_os->request_redraw();
        return;
    }
    if (pt_in(&L.tb_pause, rx, ry)) {
        s->paused = !s->paused;
        g_os->request_redraw();
        return;
    }
    if (pt_in(&L.tb_reset, rx, ry)) {
        gb_reset(&s->gb);
        s->frames = 0;
        s->err_msg[0] = '\0';
        set_toast(s, "Reset", 0x00FFB840u, 1200);
        g_os->request_redraw();
        return;
    }

    /* ROM Browser clicks */
    if (s->view_mode == VIEW_ROMS) {
        if (pt_in(&L.br_rescan, rx, ry)) {
            scan_roms(s);
            set_toast(s, "Rescanned HackFS", 0x0040E8FFu, 1500);
            g_os->request_redraw();
            return;
        }
        if (pt_in(&L.br_url, rx, ry)) {
            s->url_open = !s->url_open;
            s->url_focus = s->url_open;
            g_os->request_redraw();
            return;
        }
        if (pt_in(&L.br_play, rx, ry)) {
            s->view_mode = VIEW_PLAY;
            s->url_open = 0;
            s->url_focus = 0;
            load_rom_index(s, s->sel_idx, 0);
            g_os->request_redraw();
            return;
        }
        int list_top = L.list_y;
        int list_h = L.list_h;
        if (s->url_open) {
            if (pt_in(&L.url_box, rx, ry)) { s->url_focus = 1; g_os->request_redraw(); return; }
            if (pt_in(&L.url_paste, rx, ry)) {
                if (g_os->clip_get) {
                    char tmp[URL_BUF_MAX];
                    int n = g_os->clip_get(tmp, sizeof(tmp));
                    if (n > 0) {
                        strncpy(s->url_buf, tmp, URL_BUF_MAX - 1);
                        s->url_buf[URL_BUF_MAX - 1] = '\0';
                        s->url_len = (int)strlen(s->url_buf);
                    }
                }
                s->url_focus = 1;
                g_os->request_redraw();
                return;
            }
            if (pt_in(&L.url_get, rx, ry)) {
                download_rom_url(s);
                g_os->request_redraw();
                return;
            }
            if (pt_in(&L.url_close, rx, ry)) {
                s->url_open = 0;
                s->url_focus = 0;
                g_os->request_redraw();
                return;
            }
            list_top += 28;
            list_h -= 28;
        }
        if (rx >= L.list_x && rx < (L.list_x + L.list_w) && ry >= list_top && ry < (list_top + list_h)) {
            s->url_focus = 0;
            int row = (ry - list_top) / ROM_ROW_H + s->list_scroll;
            if (row >= 0 && row < s->rom_count) {
                uint32_t now = g_os->ticks_ms();
                s->sel_idx = row;
                if (row == s->last_click_row && (now - s->last_click_ms) < 450) {
                    s->view_mode = VIEW_PLAY;
                    load_rom_index(s, row, 0);
                }
                s->last_click_row = row;
                s->last_click_ms = now;
                g_os->request_redraw();
            }
            return;
        }
    }

    /* Right Sidebar X41 Stylus Gamepad */
    if (pt_in(&L.btn_u,   rx, ry)) press_gb_btn(s, GB_BTN_UP, 220);
    if (pt_in(&L.btn_d,   rx, ry)) press_gb_btn(s, GB_BTN_DOWN, 220);
    if (pt_in(&L.btn_l,   rx, ry)) press_gb_btn(s, GB_BTN_LEFT, 220);
    if (pt_in(&L.btn_r,   rx, ry)) press_gb_btn(s, GB_BTN_RIGHT, 220);
    if (pt_in(&L.btn_b,   rx, ry)) press_gb_btn(s, GB_BTN_B, 180);
    if (pt_in(&L.btn_a,   rx, ry)) press_gb_btn(s, GB_BTN_A, 180);
    if (pt_in(&L.btn_sel, rx, ry)) press_gb_btn(s, GB_BTN_SELECT, 180);
    if (pt_in(&L.btn_sta, rx, ry)) press_gb_btn(s, GB_BTN_START, 180);
}

static void emu_wheel(uint32_t ctx, int delta) {
    (void)ctx;
    EmuState *s = g_emu;
    if (!s || s->view_mode != VIEW_ROMS) return;
    s->list_scroll -= (delta > 0) ? 1 : -1;
    if (s->list_scroll < 0) s->list_scroll = 0;
    if (s->list_scroll >= s->rom_count) s->list_scroll = s->rom_count - 1;
    g_os->request_redraw();
}

static void emu_poll(uint32_t ctx, uint32_t ticks_ms) {
    (void)ctx;
    EmuState *s = g_emu;
    if (!s) return;

    /* Check File Manager "peanutgb.rom" handoff every 500 ms */
    if ((ticks_ms - s->last_handoff_ms) >= 500) {
        s->last_handoff_ms = ticks_ms;
        if (check_handoff_rom(s)) {
            g_os->request_redraw();
            return;
        }
    }

    /* Periodic SRAM auto-save (3s after last write) */
    if (s->ram_dirty && (ticks_ms - s->ram_dirty_ms) >= 3000) {
        flush_cart_ram(s);
    }

    if (s->paused || s->view_mode == VIEW_ROMS) return;

    uint32_t interval = (s->spd_mode == SPD_FS) ? 30 : 16;
    if ((ticks_ms - s->last_poll_ms) < interval) return;
    s->last_poll_ms = ticks_ms;

    update_joypad_timers(s, ticks_ms);

    int steps = 1;
    if (s->spd_mode == SPD_FS || s->spd_mode == SPD_2X) steps = 2;
    else if (s->spd_mode == SPD_4X) steps = 4;

    for (int i = 0; i < steps; i++) {
        gb_run_frame(&s->gb);
        s->frames++;
        s->fps_accum++;
        if (s->paused) break;
    }

    if ((ticks_ms - s->fps_last_ms) >= 1000) {
        uint32_t elapsed = ticks_ms - s->fps_last_ms;
        s->fps = elapsed > 0 ? (s->fps_accum * 1000u) / elapsed : s->fps_accum;
        s->fps_accum = 0;
        s->fps_last_ms = ticks_ms;
    }
    g_os->request_redraw();
}

static void emu_close(uint32_t ctx) {
    (void)ctx;
    if (g_emu) {
        save_prefs(g_emu);
        free_rom_buffers(g_emu);
        if (g_emu->quick_state) {
            free(g_emu->quick_state);
            g_emu->quick_state = NULL;
        }
        free(g_emu);
        g_emu = NULL;
    }
}

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    hacklibc_init(os);
    g_emu = (EmuState *)calloc(1, sizeof(EmuState));
    if (!g_emu) return 1;

    g_emu->slot_id = slot_id;
    g_emu->pal_idx = 0;        /* DMG Olive default */
    g_emu->spd_mode = SPD_FS;  /* Auto-frameskip default (smooth in TCG & X41) */
    g_emu->last_click_row = -1;
    g_emu->gb.direct.joypad = 0xFF;
    g_emu->last_cw = 536;
    g_emu->last_ch = 384;
    if (os->win_get_client) {
        int wx = 0, wy = 0, wcw = 0, wch = 0;
        if (os->win_get_client(slot_id, &wx, &wy, &wcw, &wch) == 0 && wcw > 100 && wch > 100) {
            g_emu->last_cw = wcw;
            g_emu->last_ch = wch;
        }
    }

    char pref_rom[32];
    load_prefs(g_emu, pref_rom, sizeof(pref_rom));
    scan_roms(g_emu);

    /* Priority: File Manager handoff > saved pref ROM > first HackFS ROM > built-in demo */
    if (!check_handoff_rom(g_emu)) {
        int start_idx = find_rom_by_name(g_emu, pref_rom);
        if (start_idx < 0) start_idx = 0; /* First HackFS ROM, or built-in if none */
        if (load_rom_index(g_emu, start_idx, 0) != 0) {
            free_rom_buffers(g_emu);
            free(g_emu);
            g_emu = NULL;
            return 1;
        }
    }

    vt->on_draw  = emu_draw;
    vt->on_key   = emu_key;
    vt->on_click = emu_click;
    vt->on_wheel = emu_wheel;
    vt->on_poll  = emu_poll;
    vt->on_close = emu_close;
    return 0;
}
