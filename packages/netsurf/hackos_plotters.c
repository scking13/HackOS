/*
 * HackOS 95 - NetSurf 3.11 Plotters, Bitmap & Built-in Font Layout Engine
 *
 * Uses NetSurf's own compiled 8x16 glyph_data font (font-ns-sans.h) and
 * draws directly to a 32-bit ARGB canvas (0xAARRGGBB).
 */
#include "hackos_netsurf.h"
#include "netsurf/content.h"
#include "netsurf/utf8.h"
#include "utils/utf8.h"
#include "utils/nsoption.h"
#include "font-ns-sans.h"
#include "ns_ttf_fonts.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define STB_TRUETYPE_IMPLEMENTATION
#define STBTT_STATIC
#define STBTT_malloc(x,u)  ((void)(u), malloc(x))
#define STBTT_free(x,u)    ((void)(u), free(x))
#include "stb_truetype.h"

#define GLYPH_LEN 16

/* --- TrueType Anti-Aliased Font Engine & 512-slot Glyph Cache --- */
enum {
    TT_FACE_SANS_REG  = 0,
    TT_FACE_SANS_BOLD = 1,
    TT_FACE_MONO_REG  = 2,
    TT_FACE_COUNT     = 3
};

typedef struct {
    bool     used;
    uint32_t ucs4;
    uint8_t  face;
    uint8_t  px_size;
    uint32_t stamp;
    int      advance;
    int      w;
    int      h;
    int      xoff;
    int      yoff;
    uint8_t *alpha;
} TtGlyph;

#define TT_CACHE_SIZE 512

static bool           g_tt_inited = false;
static bool           g_tt_ok[TT_FACE_COUNT];
static stbtt_fontinfo g_tt_info[TT_FACE_COUNT];
static TtGlyph        g_tt_cache[TT_CACHE_SIZE];
static uint32_t       g_tt_stamp = 1;

static void _tt_init(void) {
    if (g_tt_inited) return;
    g_tt_inited = true;
    const uint8_t *data[TT_FACE_COUNT] = { ns_ttf_sans_reg, ns_ttf_sans_bold, ns_ttf_mono_reg };
    for (int i = 0; i < TT_FACE_COUNT; i++) {
        int off = stbtt_GetFontOffsetForIndex(data[i], 0);
        g_tt_ok[i] = (off >= 0 && stbtt_InitFont(&g_tt_info[i], data[i], off) != 0);
    }
}

static int _tt_face_for_style(const plot_font_style_t *fstyle) {
    if (!fstyle) return TT_FACE_SANS_REG;
    if (fstyle->family == PLOT_FONT_FAMILY_MONOSPACE) return TT_FACE_MONO_REG;
    if (fstyle->weight >= 700) return TT_FACE_SANS_BOLD;
    return TT_FACE_SANS_REG;
}

static int _tt_px_size(const plot_font_style_t *fstyle) {
    if (!fstyle) return 14;
    /* NetSurf size is fixed-point pt (PLOT_STYLE_SCALE=1024); convert pt -> 96 DPI px */
    int px = (int)(((long long)fstyle->size * 96) / (72 * PLOT_STYLE_SCALE));
    if (px < 11) px = 11;
    if (px > 48) px = 48;
    return px;
}

static const TtGlyph *_tt_get_glyph(uint32_t ucs4, int face, int px_size) {
    _tt_init();
    if (face < 0 || face >= TT_FACE_COUNT || !g_tt_ok[face]) return NULL;
    if (px_size < 6) px_size = 6;
    if (px_size > 64) px_size = 64;

    uint32_t h = (ucs4 * 2654435761u ^ ((uint32_t)face << 16) ^ ((uint32_t)px_size << 8));
    int start = (int)(h & (TT_CACHE_SIZE - 1));
    int evict_idx = start;
    uint32_t oldest = 0xFFFFFFFFu;

    for (int p = 0; p < 8; p++) {
        int idx = (start + p) & (TT_CACHE_SIZE - 1);
        TtGlyph *g = &g_tt_cache[idx];
        if (g->used && g->ucs4 == ucs4 && g->face == (uint8_t)face && g->px_size == (uint8_t)px_size) {
            g->stamp = g_tt_stamp++;
            return g;
        }
        if (!g->used) {
            evict_idx = idx;
            break;
        }
        if (g->stamp < oldest) {
            oldest = g->stamp;
            evict_idx = idx;
        }
    }

    int gi = stbtt_FindGlyphIndex(&g_tt_info[face], (int)ucs4);
    if (gi == 0 && ucs4 != ' ') return NULL;

    TtGlyph *slot = &g_tt_cache[evict_idx];
    if (slot->used && slot->alpha) {
        free(slot->alpha);
        slot->alpha = NULL;
    }

    float scale = stbtt_ScaleForPixelHeight(&g_tt_info[face], (float)px_size);
    int adv_raw = 0, lsb = 0;
    stbtt_GetGlyphHMetrics(&g_tt_info[face], gi, &adv_raw, &lsb);
    slot->used = true;
    slot->ucs4 = ucs4;
    slot->face = (uint8_t)face;
    slot->px_size = (uint8_t)px_size;
    slot->stamp = g_tt_stamp++;
    slot->advance = (int)(adv_raw * scale + 0.5f);
    if (slot->advance < 1 && ucs4 == ' ') slot->advance = px_size / 3;
    slot->w = 0;
    slot->h = 0;
    slot->xoff = 0;
    slot->yoff = 0;
    slot->alpha = NULL;

    if (ucs4 != ' ') {
        int w = 0, hgt = 0, xoff = 0, yoff = 0;
        uint8_t *bmp = stbtt_GetGlyphBitmap(&g_tt_info[face], scale, scale, gi, &w, &hgt, &xoff, &yoff);
        if (bmp && w > 0 && hgt > 0 && w <= 128 && hgt <= 128) {
            slot->w = w;
            slot->h = hgt;
            slot->xoff = xoff;
            slot->yoff = yoff;
            slot->alpha = bmp;
        } else if (bmp) {
            free(bmp);
        }
    }
    return slot;
}

void hackos_tt_shutdown(void) {
    for (int i = 0; i < TT_CACHE_SIZE; i++) {
        if (g_tt_cache[i].alpha) {
            free(g_tt_cache[i].alpha);
            g_tt_cache[i].alpha = NULL;
        }
    }
    memset(g_tt_cache, 0, sizeof(g_tt_cache));
    memset(g_tt_ok, 0, sizeof(g_tt_ok));
    g_tt_inited = false;
    g_tt_stamp = 1;
}

/* --- Canvas helpers --- */
static inline int _imax(int a, int b) { return a > b ? a : b; }
static inline int _imin(int a, int b) { return a < b ? a : b; }
static inline int _iabs(int a) { return a < 0 ? -a : a; }

static inline void _put_px(HackCanvas *cv, int x, int y, uint32_t argb) {
    if (!cv || !cv->pixels) return;
    if (x < cv->clip.x0 || x >= cv->clip.x1 || y < cv->clip.y0 || y >= cv->clip.y1) return;
    if (x < 0 || x >= cv->width || y < 0 || y >= cv->height) return;
    cv->pixels[y * cv->stride + x] = argb;
}

static inline void _blend_px(HackCanvas *cv, int x, int y, uint32_t src_argb) {
    if (!cv || !cv->pixels) return;
    if (x < cv->clip.x0 || x >= cv->clip.x1 || y < cv->clip.y0 || y >= cv->clip.y1) return;
    if (x < 0 || x >= cv->width || y < 0 || y >= cv->height) return;
    uint32_t a = (src_argb >> 24) & 0xFFu;
    if (a == 0) return;
    if (a == 255) {
        cv->pixels[y * cv->stride + x] = src_argb & 0x00FFFFFFu;
        return;
    }
    uint32_t dst = cv->pixels[y * cv->stride + x];
    uint32_t ia = 255u - a;
    uint32_t r = (((src_argb >> 16) & 0xFFu) * a + ((dst >> 16) & 0xFFu) * ia) / 255u;
    uint32_t g = (((src_argb >>  8) & 0xFFu) * a + ((dst >>  8) & 0xFFu) * ia) / 255u;
    uint32_t b = (( src_argb        & 0xFFu) * a + ( dst        & 0xFFu) * ia) / 255u;
    cv->pixels[y * cv->stride + x] = (r << 16) | (g << 8) | b;
}

static void _fill_rect_raw(HackCanvas *cv, int x0, int y0, int x1, int y1, uint32_t argb) {
    if (!cv || !cv->pixels) return;
    if (x0 < cv->clip.x0) x0 = cv->clip.x0;
    if (y0 < cv->clip.y0) y0 = cv->clip.y0;
    if (x1 > cv->clip.x1) x1 = cv->clip.x1;
    if (y1 > cv->clip.y1) y1 = cv->clip.y1;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > cv->width) x1 = cv->width;
    if (y1 > cv->height) y1 = cv->height;
    if (x0 >= x1 || y0 >= y1) return;
    for (int y = y0; y < y1; y++) {
        uint32_t *row = cv->pixels + y * cv->stride;
        for (int x = x0; x < x1; x++) row[x] = argb;
    }
}

static void _draw_line_raw(HackCanvas *cv, int x0, int y0, int x1, int y1,
                           uint32_t argb, plot_operation_type_t stype) {
    int dx = _iabs(x1 - x0), sx = x0 < x1 ? 1 : -1;
    int dy = -_iabs(y1 - y0), sy = y0 < y1 ? 1 : -1;
    int err = dx + dy;
    int step = 0;
    for (;;) {
        bool draw = true;
        if (stype == PLOT_OP_TYPE_DOT) draw = ((step & 1) == 0);
        else if (stype == PLOT_OP_TYPE_DASH) draw = ((step & 7) < 4);
        if (draw) _put_px(cv, x0, y0, argb);
        if (x0 == x1 && y0 == y1) break;
        int e2 = err * 2;
        if (e2 >= dy) { err += dy; x0 += sx; }
        if (e2 <= dx) { err += dx; y0 += sy; }
        step++;
    }
}

static void _draw_thick_line(HackCanvas *cv, int x0, int y0, int x1, int y1,
                             int width, uint32_t argb, plot_operation_type_t stype) {
    if (width <= 1) {
        _draw_line_raw(cv, x0, y0, x1, y1, argb, stype);
        return;
    }
    int half = width / 2;
    if (_iabs(y1 - y0) >= _iabs(x1 - x0)) {
        for (int o = -half; o < width - half; o++) {
            _draw_line_raw(cv, x0 + o, y0, x1 + o, y1, argb, stype);
        }
    } else {
        for (int o = -half; o < width - half; o++) {
            _draw_line_raw(cv, x0, y0 + o, x1, y1 + o, argb, stype);
        }
    }
}

/* --- Built-in font helpers (mirrors NetSurf font_internal.c) --- */
enum {
    HFONT_REGULAR = 0,
    HFONT_ITALIC  = 1,
    HFONT_BOLD    = 2,
    HFONT_BOLD_IT = 3,
};

static int _font_style_idx(const plot_font_style_t *fstyle) {
    int s = HFONT_REGULAR;
    if (!fstyle) return s;
    if (fstyle->weight >= 700) s |= HFONT_BOLD;
    if ((fstyle->flags & FONTF_ITALIC) || (fstyle->flags & FONTF_OBLIQUE)) s |= HFONT_ITALIC;
    return s;
}

static int _font_scale(const plot_font_style_t *fstyle) {
    if (!fstyle) return 1;
    int px = fstyle->size / PLOT_STYLE_SCALE;
    return (px >= 18) ? 2 : 1;
}

static bool _is_displayable(uint32_t ucs4) {
    if (ucs4 < 0x20u) return false;
    if (ucs4 >= 0x7Fu && ucs4 <= 0x9Fu) return false;
    if (ucs4 == 0xADu || ucs4 == 0xFEFFu) return false;
    if (ucs4 >= 0x200Bu && ucs4 <= 0x200Fu) return false;
    return true;
}

static const uint8_t *_get_glyph(uint32_t ucs4, int style) {
    if (ucs4 > 0xFFFFu) ucs4 = 0xFFFDu;
    unsigned int sec, off;
    uint32_t goff;

    switch (style) {
    case HFONT_BOLD_IT:
        sec = fb_bold_italic_section_table[ucs4 / 256u];
        if (sec != 0 || (ucs4 / 256u) == 0) {
            off = sec * 256u + (ucs4 & 0xFFu);
            goff = (uint32_t)fb_bold_italic_sections[off] * 16u;
            if (goff != 0) return &font_glyph_data[goff];
        }
        /* fall through */
    case HFONT_BOLD:
        sec = fb_bold_section_table[ucs4 / 256u];
        if (sec != 0 || (ucs4 / 256u) == 0) {
            off = sec * 256u + (ucs4 & 0xFFu);
            goff = (uint32_t)fb_bold_sections[off] * 16u;
            if (goff != 0) return &font_glyph_data[goff];
        }
        /* fall through */
    case HFONT_ITALIC:
        sec = fb_italic_section_table[ucs4 / 256u];
        if (sec != 0 || (ucs4 / 256u) == 0) {
            off = sec * 256u + (ucs4 & 0xFFu);
            goff = (uint32_t)fb_italic_sections[off] * 16u;
            if (goff != 0) return &font_glyph_data[goff];
        }
        /* fall through */
    case HFONT_REGULAR:
    default:
        sec = fb_regular_section_table[ucs4 / 256u];
        if (sec != 0 || (ucs4 / 256u) == 0) {
            off = sec * 256u + (ucs4 & 0xFFu);
            goff = (uint32_t)fb_regular_sections[off] * 16u;
            if (goff != 0) return &font_glyph_data[goff];
        }
        break;
    }
    return &font_glyph_data[0];
}

/* --- Plotter callbacks --- */
static nserror hp_clip(const struct redraw_context *ctx, const struct rect *clip) {
    HackCanvas *cv = (HackCanvas *)ctx->priv;
    if (!cv || !clip) return NSERROR_BAD_PARAMETER;
    cv->clip.x0 = _imax(0, clip->x0);
    cv->clip.y0 = _imax(0, clip->y0);
    cv->clip.x1 = _imin(cv->width, clip->x1);
    cv->clip.y1 = _imin(cv->height, clip->y1);
    if (cv->clip.x1 < cv->clip.x0) cv->clip.x1 = cv->clip.x0;
    if (cv->clip.y1 < cv->clip.y0) cv->clip.y1 = cv->clip.y0;
    return NSERROR_OK;
}

static nserror hp_line(const struct redraw_context *ctx, const plot_style_t *style,
                       const struct rect *line) {
    HackCanvas *cv = (HackCanvas *)ctx->priv;
    if (!cv || !style || !line || style->stroke_type == PLOT_OP_TYPE_NONE) return NSERROR_OK;
    if (style->stroke_colour == NS_TRANSPARENT) return NSERROR_OK;
    int lw = plot_style_fixed_to_int(style->stroke_width);
    if (lw < 1) lw = 1;
    _draw_thick_line(cv, line->x0, line->y0, line->x1, line->y1,
                     lw, ns_col_to_argb(style->stroke_colour), style->stroke_type);
    return NSERROR_OK;
}

static nserror hp_rectangle(const struct redraw_context *ctx, const plot_style_t *style,
                            const struct rect *r) {
    HackCanvas *cv = (HackCanvas *)ctx->priv;
    if (!cv || !style || !r) return NSERROR_OK;

    if (style->fill_type != PLOT_OP_TYPE_NONE && style->fill_colour != NS_TRANSPARENT) {
        _fill_rect_raw(cv, r->x0, r->y0, r->x1, r->y1, ns_col_to_argb(style->fill_colour));
    }
    if (style->stroke_type != PLOT_OP_TYPE_NONE && style->stroke_colour != NS_TRANSPARENT) {
        uint32_t col = ns_col_to_argb(style->stroke_colour);
        int lw = plot_style_fixed_to_int(style->stroke_width);
        if (lw < 1) lw = 1;
        _draw_thick_line(cv, r->x0, r->y0, r->x1, r->y0, lw, col, style->stroke_type);
        _draw_thick_line(cv, r->x1, r->y0, r->x1, r->y1, lw, col, style->stroke_type);
        _draw_thick_line(cv, r->x1, r->y1, r->x0, r->y1, lw, col, style->stroke_type);
        _draw_thick_line(cv, r->x0, r->y1, r->x0, r->y0, lw, col, style->stroke_type);
    }
    return NSERROR_OK;
}

static nserror hp_disc(const struct redraw_context *ctx, const plot_style_t *style,
                       int cx, int cy, int radius) {
    HackCanvas *cv = (HackCanvas *)ctx->priv;
    if (!cv || !style || radius <= 0) return NSERROR_OK;
    int r2 = radius * radius;
    if (style->fill_type != PLOT_OP_TYPE_NONE && style->fill_colour != NS_TRANSPARENT) {
        uint32_t col = ns_col_to_argb(style->fill_colour);
        for (int dy = -radius; dy <= radius; dy++) {
            for (int dx = -radius; dx <= radius; dx++) {
                if (dx * dx + dy * dy <= r2) _put_px(cv, cx + dx, cy + dy, col);
            }
        }
    }
    if (style->stroke_type != PLOT_OP_TYPE_NONE && style->stroke_colour != NS_TRANSPARENT) {
        uint32_t col = ns_col_to_argb(style->stroke_colour);
        int x = radius, y = 0, err = 1 - x;
        while (x >= y) {
            _put_px(cv, cx + x, cy + y, col); _put_px(cv, cx + y, cy + x, col);
            _put_px(cv, cx - y, cy + x, col); _put_px(cv, cx - x, cy + y, col);
            _put_px(cv, cx - x, cy - y, col); _put_px(cv, cx - y, cy - x, col);
            _put_px(cv, cx + y, cy - x, col); _put_px(cv, cx + x, cy - y, col);
            y++;
            if (err < 0) err += 2 * y + 1;
            else { x--; err += 2 * (y - x + 1); }
        }
    }
    return NSERROR_OK;
}

static nserror hp_arc(const struct redraw_context *ctx, const plot_style_t *style,
                      int cx, int cy, int radius, int angle1, int angle2) {
    HackCanvas *cv = (HackCanvas *)ctx->priv;
    if (!cv || !style || radius <= 0 || style->stroke_colour == NS_TRANSPARENT) return NSERROR_OK;
    if (angle2 < angle1) angle2 += 360;
    uint32_t col = ns_col_to_argb(style->stroke_colour);
    int steps = _imax(8, (angle2 - angle1) * radius / 45);
    int px = 0, py = 0;
    for (int i = 0; i <= steps; i++) {
        double a = (angle1 + (angle2 - angle1) * ((double)i / (double)steps)) * (3.14159265358979 / 180.0);
        int nx = cx + (int)(cos(a) * (double)radius + 0.5);
        int ny = cy - (int)(sin(a) * (double)radius + 0.5);
        if (i > 0) _draw_line_raw(cv, px, py, nx, ny, col, style->stroke_type);
        px = nx; py = ny;
    }
    return NSERROR_OK;
}

static nserror hp_polygon(const struct redraw_context *ctx, const plot_style_t *style,
                          const int *p, unsigned int n) {
    HackCanvas *cv = (HackCanvas *)ctx->priv;
    if (!cv || !style || !p || n < 3 || style->fill_colour == NS_TRANSPARENT) return NSERROR_OK;
    int miny = p[1], maxy = p[1];
    for (unsigned int i = 1; i < n; i++) {
        if (p[i * 2 + 1] < miny) miny = p[i * 2 + 1];
        if (p[i * 2 + 1] > maxy) maxy = p[i * 2 + 1];
    }
    miny = _imax(miny, cv->clip.y0);
    maxy = _imin(maxy, cv->clip.y1 - 1);
    if (miny > maxy) return NSERROR_OK;

    int *nodes = (int *)malloc(sizeof(int) * n);
    if (!nodes) return NSERROR_NOMEM;
    uint32_t col = ns_col_to_argb(style->fill_colour);

    for (int y = miny; y <= maxy; y++) {
        unsigned int count = 0;
        unsigned int j = n - 1;
        for (unsigned int i = 0; i < n; i++) {
            int yi = p[i * 2 + 1], yj = p[j * 2 + 1];
            int xi = p[i * 2],     xj = p[j * 2];
            if ((yi < y && yj >= y) || (yj < y && yi >= y)) {
                nodes[count++] = xi + (int)((long long)(y - yi) * (long long)(xj - xi) / (long long)(yj - yi));
            }
            j = i;
        }
        /* Insertion sort */
        for (unsigned int i = 1; i < count; i++) {
            int key = nodes[i], k = (int)i - 1;
            while (k >= 0 && nodes[k] > key) { nodes[k + 1] = nodes[k]; k--; }
            nodes[k + 1] = key;
        }
        for (unsigned int i = 0; i + 1 < count; i += 2) {
            int x0 = _imax(nodes[i], cv->clip.x0);
            int x1 = _imin(nodes[i + 1], cv->clip.x1 - 1);
            for (int x = x0; x <= x1; x++) _put_px(cv, x, y, col);
        }
    }
    free(nodes);
    return NSERROR_OK;
}

static nserror hp_path(const struct redraw_context *ctx, const plot_style_t *style,
                       const float *p, unsigned int n, const float transform[6]) {
    HackCanvas *cv = (HackCanvas *)ctx->priv;
    if (!cv || !style || !p || n == 0) return NSERROR_OK;
    if (style->stroke_type == PLOT_OP_TYPE_NONE && style->fill_type == PLOT_OP_TYPE_NONE) return NSERROR_OK;

    uint32_t scol = ns_col_to_argb(style->stroke_colour);
    int curx = 0, cury = 0, startx = 0, starty = 0;
    unsigned int i = 0;
    while (i < n) {
        int cmd = (int)p[i++];
        if (cmd == PLOTTER_PATH_MOVE && i + 1 < n) {
            float fx = p[i], fy = p[i + 1]; i += 2;
            if (transform) {
                float tx = fx * transform[0] + fy * transform[2] + transform[4];
                float ty = fx * transform[1] + fy * transform[3] + transform[5];
                fx = tx; fy = ty;
            }
            curx = startx = (int)fx;
            cury = starty = (int)fy;
        } else if (cmd == PLOTTER_PATH_LINE && i + 1 < n) {
            float fx = p[i], fy = p[i + 1]; i += 2;
            if (transform) {
                float tx = fx * transform[0] + fy * transform[2] + transform[4];
                float ty = fx * transform[1] + fy * transform[3] + transform[5];
                fx = tx; fy = ty;
            }
            int nx = (int)fx, ny = (int)fy;
            if (style->stroke_type != PLOT_OP_TYPE_NONE && style->stroke_colour != NS_TRANSPARENT) {
                _draw_line_raw(cv, curx, cury, nx, ny, scol, style->stroke_type);
            }
            curx = nx; cury = ny;
        } else if (cmd == PLOTTER_PATH_BEZIER && i + 5 < n) {
            float x0 = (float)curx, y0 = (float)cury;
            float x1 = p[i], y1 = p[i+1], x2 = p[i+2], y2 = p[i+3], x3 = p[i+4], y3 = p[i+5];
            i += 6;
            if (transform) {
                float t;
                t = x1*transform[0]+y1*transform[2]+transform[4]; y1 = x1*transform[1]+y1*transform[3]+transform[5]; x1 = t;
                t = x2*transform[0]+y2*transform[2]+transform[4]; y2 = x2*transform[1]+y2*transform[3]+transform[5]; x2 = t;
                t = x3*transform[0]+y3*transform[2]+transform[4]; y3 = x3*transform[1]+y3*transform[3]+transform[5]; x3 = t;
            }
            int px = curx, py = cury;
            for (int s = 1; s <= 8; s++) {
                float u = (float)s / 8.0f, v = 1.0f - u;
                float fx = v*v*v*x0 + 3*v*v*u*x1 + 3*v*u*u*x2 + u*u*u*x3;
                float fy = v*v*v*y0 + 3*v*v*u*y1 + 3*v*u*u*y2 + u*u*u*y3;
                int nx = (int)fx, ny = (int)fy;
                if (style->stroke_type != PLOT_OP_TYPE_NONE && style->stroke_colour != NS_TRANSPARENT) {
                    _draw_line_raw(cv, px, py, nx, ny, scol, style->stroke_type);
                }
                px = nx; py = ny;
            }
            curx = px; cury = py;
        } else if (cmd == PLOTTER_PATH_CLOSE) {
            if (style->stroke_type != PLOT_OP_TYPE_NONE && style->stroke_colour != NS_TRANSPARENT) {
                _draw_line_raw(cv, curx, cury, startx, starty, scol, style->stroke_type);
            }
            curx = startx; cury = starty;
        } else {
            break;
        }
    }
    return NSERROR_OK;
}

static void _blit_single_bmp(HackCanvas *cv, const HackBitmap *bm,
                             int dx, int dy, int dw, int dh) {
    if (!bm || !bm->pixels || bm->width <= 0 || bm->height <= 0 || dw <= 0 || dh <= 0) return;
    int x0 = _imax(dx, cv->clip.x0);
    int y0 = _imax(dy, cv->clip.y0);
    int x1 = _imin(dx + dw, cv->clip.x1);
    int y1 = _imin(dy + dh, cv->clip.y1);
    if (x0 >= x1 || y0 >= y1) return;

    for (int y = y0; y < y1; y++) {
        int sy = (int)((long long)(y - dy) * bm->height / dh);
        if (sy < 0) sy = 0;
        if (sy >= bm->height) sy = bm->height - 1;
        const uint32_t *srow = bm->pixels + sy * bm->width;
        for (int x = x0; x < x1; x++) {
            int sx = (int)((long long)(x - dx) * bm->width / dw);
            if (sx < 0) sx = 0;
            if (sx >= bm->width) sx = bm->width - 1;
            uint32_t px = srow[sx];
            if (bm->opaque) _put_px(cv, x, y, px & 0x00FFFFFFu);
            else _blend_px(cv, x, y, px);
        }
    }
}

static nserror hp_bitmap(const struct redraw_context *ctx, struct bitmap *bitmap,
                         int x, int y, int width, int height, colour bg,
                         bitmap_flags_t flags) {
    HackCanvas *cv = (HackCanvas *)ctx->priv;
    const HackBitmap *bm = (const HackBitmap *)bitmap;
    (void)bg;
    if (!cv || !bm || !bm->pixels || width <= 0 || height <= 0) return NSERROR_OK;

    bool rx = (flags & BITMAPF_REPEAT_X) != 0;
    bool ry = (flags & BITMAPF_REPEAT_Y) != 0;
    if (!rx && !ry) {
        _blit_single_bmp(cv, bm, x, y, width, height);
        return NSERROR_OK;
    }

    int start_x = x, end_x = x + width;
    int start_y = y, end_y = y + height;
    if (rx) {
        while (start_x > cv->clip.x0) start_x -= width;
        end_x = cv->clip.x1;
    }
    if (ry) {
        while (start_y > cv->clip.y0) start_y -= height;
        end_y = cv->clip.y1;
    }
    for (int ty = start_y; ty < end_y; ty += height) {
        for (int tx = start_x; tx < end_x; tx += width) {
            _blit_single_bmp(cv, bm, tx, ty, width, height);
        }
    }
    return NSERROR_OK;
}

static nserror hp_text(const struct redraw_context *ctx, const plot_font_style_t *fstyle,
                       int x, int y, const char *text, size_t length) {
    HackCanvas *cv = (HackCanvas *)ctx->priv;
    if (!cv || !text || length == 0 || !fstyle) return NSERROR_OK;

    int face = _tt_face_for_style(fstyle);
    int px_size = _tt_px_size(fstyle);
    bool italic = (fstyle->flags & (FONTF_ITALIC | FONTF_OBLIQUE)) != 0;
    int style = _font_style_idx(fstyle);
    int scale = _font_scale(fstyle);
    uint32_t fg = ns_col_to_argb(fstyle->foreground) & 0x00FFFFFFu;
    int pen_x = x;

    size_t off = 0;
    while (off < length) {
        uint32_t ucs4 = utf8_to_ucs4(text + off, length - off);
        off = utf8_next(text, length, off);
        if (!_is_displayable(ucs4)) continue;

        const TtGlyph *tg = _tt_get_glyph(ucs4, face, px_size);
        if (tg) {
            if (tg->alpha && tg->w > 0 && tg->h > 0) {
                int gx = pen_x + tg->xoff;
                int gy = y + tg->yoff;
                for (int r = 0; r < tg->h; r++) {
                    int slant = italic ? ((tg->h - 1 - r) / 5) : 0;
                    const uint8_t *arow = tg->alpha + r * tg->w;
                    for (int c = 0; c < tg->w; c++) {
                        uint8_t a = arow[c];
                        if (a == 0) continue;
                        if (a >= 250) {
                            _put_px(cv, gx + c + slant, gy + r, fg);
                        } else {
                            _blend_px(cv, gx + c + slant, gy + r, ((uint32_t)a << 24) | fg);
                        }
                    }
                }
            }
            pen_x += tg->advance;
        } else {
            int top_y = y - 12 * scale;
            const uint8_t *g = _get_glyph(ucs4, style);
            for (int row = 0; row < GLYPH_LEN; row++) {
                uint8_t bits = g[row];
                if (!bits) continue;
                for (int col = 0; col < 8; col++) {
                    if (bits & (0x80u >> col)) {
                        if (scale == 1) {
                            _put_px(cv, pen_x + col, top_y + row, fg);
                        } else {
                            int bx = pen_x + col * 2;
                            int by = top_y + row * 2;
                            _put_px(cv, bx,     by,     fg);
                            _put_px(cv, bx + 1, by,     fg);
                            _put_px(cv, bx,     by + 1, fg);
                            _put_px(cv, bx + 1, by + 1, fg);
                        }
                    }
                }
            }
            pen_x += 8 * scale;
        }
        if (pen_x >= cv->clip.x1) break;
    }
    return NSERROR_OK;
}

const struct plotter_table hackos_plotters = {
    .clip           = hp_clip,
    .arc            = hp_arc,
    .disc           = hp_disc,
    .line           = hp_line,
    .rectangle      = hp_rectangle,
    .polygon        = hp_polygon,
    .path           = hp_path,
    .bitmap         = hp_bitmap,
    .text           = hp_text,
    .option_knockout = false,
};

/* --- Bitmap table --- */
static void *hb_create(int width, int height, enum gui_bitmap_flags flags) {
    if (width <= 0 || height <= 0) return NULL;
    HackBitmap *bm = (HackBitmap *)calloc(1, sizeof(HackBitmap));
    if (!bm) return NULL;
    size_t nbytes = (size_t)width * (size_t)height * sizeof(uint32_t);
    bm->pixels = (uint32_t *)malloc(nbytes);
    if (!bm->pixels) {
        free(bm);
        return NULL;
    }
    if (flags & BITMAP_CLEAR) memset(bm->pixels, 0, nbytes);
    bm->width = width;
    bm->height = height;
    bm->opaque = (flags & BITMAP_OPAQUE) != 0;
    return bm;
}

static void hb_destroy(void *bitmap) {
    HackBitmap *bm = (HackBitmap *)bitmap;
    if (!bm) return;
    free(bm->pixels);
    free(bm);
}

static void hb_set_opaque(void *bitmap, bool opaque) {
    HackBitmap *bm = (HackBitmap *)bitmap;
    if (bm) bm->opaque = opaque;
}

static bool hb_get_opaque(void *bitmap) {
    HackBitmap *bm = (HackBitmap *)bitmap;
    return bm ? bm->opaque : false;
}

static unsigned char *hb_get_buffer(void *bitmap) {
    HackBitmap *bm = (HackBitmap *)bitmap;
    return bm ? (unsigned char *)bm->pixels : NULL;
}

static size_t hb_get_rowstride(void *bitmap) {
    HackBitmap *bm = (HackBitmap *)bitmap;
    return bm ? (size_t)bm->width * 4u : 0u;
}

static int hb_get_width(void *bitmap) {
    HackBitmap *bm = (HackBitmap *)bitmap;
    return bm ? bm->width : 0;
}

static int hb_get_height(void *bitmap) {
    HackBitmap *bm = (HackBitmap *)bitmap;
    return bm ? bm->height : 0;
}

static void hb_modified(void *bitmap) {
    (void)bitmap;
}

static nserror hb_render(struct bitmap *bitmap, struct hlcache_handle *content) {
    HackBitmap *bm = (HackBitmap *)bitmap;
    if (!bm || !content) return NSERROR_BAD_PARAMETER;
    HackCanvas cv = {
        .pixels = bm->pixels,
        .width  = bm->width,
        .height = bm->height,
        .stride = bm->width,
        .clip   = { 0, 0, bm->width, bm->height },
    };
    struct redraw_context ctx = {
        .interactive       = false,
        .background_images = true,
        .plot              = &hackos_plotters,
        .priv              = &cv,
    };
    _fill_rect_raw(&cv, 0, 0, bm->width, bm->height, 0x00FFFFFFu);
    struct content_redraw_data data = {
        .x = 0, .y = 0,
        .width = bm->width, .height = bm->height,
        .background_colour = 0xFFFFFF,
        .scale = 1.0f,
        .repeat_x = false, .repeat_y = false,
    };
    content_redraw(content, &data, &cv.clip, &ctx);
    bm->opaque = true;
    return NSERROR_OK;
}

struct gui_bitmap_table hackos_bitmap_table = {
    .create        = hb_create,
    .destroy       = hb_destroy,
    .set_opaque    = hb_set_opaque,
    .get_opaque    = hb_get_opaque,
    .get_buffer    = hb_get_buffer,
    .get_rowstride = hb_get_rowstride,
    .get_width     = hb_get_width,
    .get_height    = hb_get_height,
    .modified      = hb_modified,
    .render        = hb_render,
};

/* --- Layout (proportional TrueType font metrics) table --- */
static int _glyph_adv(const plot_font_style_t *fstyle, uint32_t ucs4) {
    int face = _tt_face_for_style(fstyle);
    int px_size = _tt_px_size(fstyle);
    const TtGlyph *tg = _tt_get_glyph(ucs4, face, px_size);
    if (tg) return tg->advance;
    return 8 * _font_scale(fstyle);
}

static nserror hl_width(const plot_font_style_t *fstyle, const char *string,
                        size_t length, int *width) {
    int w = 0;
    size_t off = 0;
    while (off < length) {
        uint32_t ucs4 = utf8_to_ucs4(string + off, length - off);
        off = utf8_next(string, length, off);
        if (!_is_displayable(ucs4)) continue;
        w += _glyph_adv(fstyle, ucs4);
    }
    *width = w;
    return NSERROR_OK;
}

static nserror hl_position(const plot_font_style_t *fstyle, const char *string,
                           size_t length, int x, size_t *char_offset, int *actual_x) {
    int cur_x = 0;
    size_t off = 0;
    while (off < length) {
        uint32_t ucs4 = utf8_to_ucs4(string + off, length - off);
        size_t next = utf8_next(string, length, off);
        if (!_is_displayable(ucs4)) {
            off = next;
            continue;
        }
        int adv = _glyph_adv(fstyle, ucs4);
        if (cur_x + adv / 2 >= x) break;
        cur_x += adv;
        off = next;
    }
    *char_offset = off;
    *actual_x = cur_x;
    return NSERROR_OK;
}

static nserror hl_split(const plot_font_style_t *fstyle, const char *string,
                        size_t length, int x, size_t *char_offset, int *actual_x) {
    if (length == 0) {
        *char_offset = 0;
        *actual_x = 0;
        return NSERROR_OK;
    }
    int cur_x = 0;
    size_t off = 0;
    size_t last_space_off = 0;
    int last_space_x = 0;
    int first_adv = 8 * _font_scale(fstyle);

    while (off < length) {
        uint32_t ucs4 = utf8_to_ucs4(string + off, length - off);
        size_t next = utf8_next(string, length, off);
        if (string[off] == ' ') {
            last_space_off = off;
            last_space_x = cur_x;
        }
        if (_is_displayable(ucs4)) {
            int adv = _glyph_adv(fstyle, ucs4);
            if (off == 0) first_adv = adv;
            if (cur_x + adv > x && off > 0) {
                break;
            }
            cur_x += adv;
        }
        off = next;
    }

    if (off >= length) {
        *char_offset = length;
        *actual_x = cur_x;
        return NSERROR_OK;
    }
    if (last_space_off > 0) {
        *char_offset = last_space_off;
        *actual_x = last_space_x;
    } else {
        *char_offset = (off > 0) ? off : utf8_next(string, length, 0);
        *actual_x = (off > 0) ? cur_x : first_adv;
    }
    return NSERROR_OK;
}

struct gui_layout_table hackos_layout_table = {
    .width    = hl_width,
    .position = hl_position,
    .split    = hl_split,
};
