/*
 * HackOS 95 SDK - Reusable Neo-Cyber Framebuffer & File Browser Host
 *
 * Eliminates bespoke GUI boilerplate for upstream engines/viewers
 * (imgview, nes, doom, etc.). Handles:
 *   - HackFS file scanning matching extensions (e.g., ".nes", ".png;.jpg;.bmp")
 *   - <pkg>.rom File Manager handoff
 *   - Clean Neo-Cyber file picker overlay (click/Up/Down/Enter/wheel)
 *   - Scaled 32-bit ARGB framebuffer blitting + status bar
 */
#ifndef HACKOS_FB_HOST_H
#define HACKOS_FB_HOST_H

#include "hacklibc.h"

#define FBH_MAX_FILES 32
#define FBH_ROW_H     20

typedef struct {
    char name[32];
    uint32_t size;
} FbhFileEntry;

typedef struct {
    const char *pkg_name;
    const char *handoff_file;
    const char *exts;           /* semicolon-separated, e.g. ".png;.jpg;.bmp" */
    const char *empty_hint;
    FbhFileEntry files[FBH_MAX_FILES];
    int file_count;
    int sel_idx;
    int scroll;
    int show_browser;
    uint32_t last_handoff_ms;
    char status[64];
} FbhState;

static inline int fbh_match_ext(const char *name, const char *exts) {
    size_t n = strlen(name);
    const char *p = exts;
    while (*p) {
        const char *sep = strchr(p, ';');
        size_t elen = sep ? (size_t)(sep - p) : strlen(p);
        if (elen > 0 && n > elen && strncasecmp(name + n - elen, p, elen) == 0) {
            return 1;
        }
        if (!sep) break;
        p = sep + 1;
    }
    return 0;
}

static inline void fbh_scan_files(FbhState *st) {
    st->file_count = 0;
    if (!g_os || !g_os->fs_list || !g_os->sys_info || !g_os->sys_info(3)) return;
    HackFSEntry ent;
    for (uint32_t i = 0; i < 64 && st->file_count < FBH_MAX_FILES; i++) {
        if (g_os->fs_list(i, &ent) != 0) break;
        if (fbh_match_ext(ent.name, st->exts)) {
            strncpy(st->files[st->file_count].name, ent.name, 31);
            st->files[st->file_count].name[31] = '\0';
            st->files[st->file_count].size = ent.size;
            st->file_count++;
        }
    }
    if (st->sel_idx >= st->file_count) st->sel_idx = 0;
    if (st->sel_idx < 0) st->sel_idx = 0;
}

static inline int fbh_check_handoff(FbhState *st, char *out_name, size_t max_len) {
    if (!g_os || !st->handoff_file || !g_os->sys_info || !g_os->sys_info(3)) return 0;
    HackFSStat hs;
    if (g_os->fs_stat(st->handoff_file, &hs) != 0) return 0;
    int rd = g_os->fs_read(st->handoff_file, out_name, (uint32_t)(max_len - 1));
    g_os->fs_delete(st->handoff_file);
    if (rd <= 0) return 0;
    out_name[rd] = '\0';
    while (rd > 0 && (out_name[rd - 1] == '\n' || out_name[rd - 1] == '\r' || out_name[rd - 1] == ' ')) {
        out_name[--rd] = '\0';
    }
    return out_name[0] != '\0';
}

static inline void fbh_draw_browser(const FbhState *st, int cx, int cy, int x, int y, int w, int h) {
    uint32_t accent = g_os->theme_color(THM_ACCENT);
    g_os->gfx_fill_rect(cx + x, cy + y, w, h, 0x000F131Au);
    g_os->gfx_rect_outline(cx + x, cy + y, w, h, accent);

    char hdr[48];
    snprintf(hdr, sizeof(hdr), "%s FILES (%d)", st->pkg_name, st->file_count);
    g_os->gfx_draw_string_trunc(cx + x + 10, cy + y + 8, hdr, accent, (w - 20) / 8);
    g_os->gfx_hline(cx + x + 1, cy + y + 26, w - 2, 0x0026303Fu);

    if (st->file_count == 0) {
        g_os->gfx_draw_string_trunc(cx + x + 12, cy + y + 40,
                                    st->empty_hint ? st->empty_hint : "No matching files on HackFS.",
                                    0x0094A3B8u, (w - 24) / 8);
        return;
    }

    int vis = (h - 32) / FBH_ROW_H;
    if (vis < 1) vis = 1;
    for (int i = 0; i < vis && (st->scroll + i) < st->file_count; i++) {
        int idx = st->scroll + i;
        int ry = y + 30 + i * FBH_ROW_H;
        if (idx == st->sel_idx) {
            g_os->gfx_fill_rect(cx + x + 2, cy + ry, w - 4, FBH_ROW_H - 1, 0x001D3849u);
        }
        uint32_t fg = (idx == st->sel_idx) ? 0x00F0F6FCu : 0x00CBD5E1u;
        g_os->gfx_draw_string_trunc(cx + x + 10, cy + ry + 2, st->files[idx].name, fg, (w - 84) / 8);
        char sz[16];
        snprintf(sz, sizeof(sz), "%uK", (unsigned)((st->files[idx].size + 512u) / 1024u));
        g_os->gfx_draw_string(cx + x + w - 58, cy + ry + 2, sz, 0x0038BDF8u);
    }
}

static inline int fbh_browser_key(FbhState *st, uint32_t ch, char *out_selected, size_t max_len) {
    if (ch == KEY_UP || ch == 'w' || ch == 'W') {
        if (st->sel_idx > 0) st->sel_idx--;
        if (st->sel_idx < st->scroll) st->scroll = st->sel_idx;
        return 1;
    }
    if (ch == KEY_DOWN || ch == 's' || ch == 'S') {
        if (st->sel_idx < st->file_count - 1) st->sel_idx++;
        if (st->sel_idx >= st->scroll + 8) st->scroll = st->sel_idx - 7;
        return 1;
    }
    if ((ch == KEY_ENTER || ch == '\r') && st->file_count > 0) {
        strncpy(out_selected, st->files[st->sel_idx].name, max_len - 1);
        out_selected[max_len - 1] = '\0';
        return 2;
    }
    if (ch == 'r' || ch == 'R') {
        fbh_scan_files(st);
        return 1;
    }
    return 0;
}

static inline int fbh_browser_click(FbhState *st, int rx, int ry, int x, int y, int w, int h,
                                    char *out_selected, size_t max_len) {
    if (rx < x || rx >= x + w || ry < y + 30 || ry >= y + h) return 0;
    int idx = st->scroll + (ry - (y + 30)) / FBH_ROW_H;
    if (idx < 0 || idx >= st->file_count) return 0;
    st->sel_idx = idx;
    strncpy(out_selected, st->files[idx].name, max_len - 1);
    out_selected[max_len - 1] = '\0';
    return 2;
}

#endif /* HACKOS_FB_HOST_H */
