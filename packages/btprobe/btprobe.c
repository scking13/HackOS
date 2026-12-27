/*
 * HackOS 95 - BT Probe 95 (Milestone 1: UHCI USB & Bluetooth Classic HCI Probe)
 *
 * Standalone Ring-0 C hpkg GUI application (zero kernel changes required).
 * - Hands off EHCI companion routing (CONFIGFLAG=0) and scans UHCI BAR4 ports
 * - Identifies USB Bluetooth HCI dongles (e.g. 0A12:0001 rev 8891 & BMDC-3)
 * - Initializes Bluetooth Classic HCI and scans for nearby speakers (EIR + RNR)
 * - Saves a full diagnostic report to HackFS `btprobe.log`
 */
#include "hacklibc.h"
#include "uhci.h"
#include "hci.h"

#define LOG_MAX_LINES   128
#define LOG_LINE_LEN    96
#define ROW_H           18

typedef struct {
    UhciState uhci;
    HciState  hci;

    char      log[LOG_MAX_LINES][LOG_LINE_LEN];
    int       log_count;
    int       log_scroll;
    int       dev_scroll;
    int       tab;              /* 0 = Devices, 1 = USB & Log */
    int       last_w;
    int       last_h;
    int       last_dev_count;
    int       last_scanning;
    uint32_t  last_poll_redraw;
    char      status[96];
} BtProbeApp;

static BtProbeApp *g_app = NULL;

static void app_log(void *user, const char *line) {
    BtProbeApp *a = (BtProbeApp *)user;
    if (!a || !line) return;
    if (a->log_count >= LOG_MAX_LINES) {
        memmove(a->log[0], a->log[1], (size_t)(LOG_MAX_LINES - 1) * LOG_LINE_LEN);
        a->log_count = LOG_MAX_LINES - 1;
    }
    size_t len = strlen(line);
    if (len >= LOG_LINE_LEN) len = LOG_LINE_LEN - 1u;
    memcpy(a->log[a->log_count], line, len);
    a->log[a->log_count][len] = '\0';
    a->log_count++;
}

static void app_run_probe(BtProbeApp *a) {
    if (a->hci.scanning) {
        hci_stop_scan(&a->hci);
    }
    uhci_shutdown(&a->uhci);
    memset(&a->hci, 0, sizeof(a->hci));
    a->log_count = 0;
    a->log_scroll = 0;
    a->dev_scroll = 0;

    app_log(a, "=== BT Probe 95 v0.1.0 ===");
    int rc = uhci_probe_and_attach(&a->uhci, app_log, a);
    if (rc != 0) {
        snprintf(a->status, sizeof(a->status), "No BT HCI dongle found (see USB & Log)");
        a->tab = 1;
        return;
    }

    rc = hci_init_radio(&a->hci, &a->uhci, app_log, a);
    if (rc != 0) {
        snprintf(a->status, sizeof(a->status), "USB OK, HCI init failed (see USB & Log)");
        a->tab = 1;
        return;
    }

    snprintf(a->status, sizeof(a->status), "Ready - click Scan BT (or press Space)");
    a->tab = 0;
}

static void app_toggle_scan(BtProbeApp *a) {
    if (!a->hci.ready) {
        snprintf(a->status, sizeof(a->status), "Radio not ready - click Re-Probe");
        return;
    }
    if (a->hci.scanning) {
        hci_stop_scan(&a->hci);
        snprintf(a->status, sizeof(a->status), "Scan stopped (%d found)", a->hci.dev_count);
    } else {
        a->dev_scroll = 0;
        if (hci_start_scan(&a->hci) == 0) {
            snprintf(a->status, sizeof(a->status), "Scanning BT... (0 found)");
        } else {
            snprintf(a->status, sizeof(a->status), "Failed to start BT scan");
        }
    }
    a->last_scanning = a->hci.scanning;
    a->last_dev_count = a->hci.dev_count;
}

static void app_save_log(BtProbeApp *a) {
    if (!g_os || !g_os->fs_write) {
        snprintf(a->status, sizeof(a->status), "HackFS write unavailable");
        return;
    }
    char *buf = (char *)malloc(16384);
    if (!buf) {
        snprintf(a->status, sizeof(a->status), "Out of memory saving log");
        return;
    }
    size_t pos = 0;
    size_t cap = 16384;

    /* Hardware summary header */
    pos += (size_t)snprintf(buf + pos, cap - pos,
        "BT Probe 95 Diagnostic Log\n"
        "Controllers: %d, USB Devices: %d, BT Dev Idx: %d\n",
        a->uhci.ctrl_count, a->uhci.dev_count, a->uhci.bt_dev_idx);

    if (a->uhci.bt_dev_idx >= 0 && a->uhci.bt_dev_idx < a->uhci.dev_count) {
        const UhciUsbDev *bt = &a->uhci.devs[a->uhci.bt_dev_idx];
        pos += (size_t)snprintf(buf + pos, cap - pos,
            "Active USB BT: %04X:%04X rev %04X cls=%02X:%02X:%02X P%d %s\n",
            bt->vid, bt->pid, bt->bcd_dev, bt->dev_class, bt->dev_sub, bt->dev_proto,
            bt->port, bt->low_speed ? "LS" : "FS");
    }
    if (a->hci.ready) {
        char mac[20];
        hci_format_bdaddr(a->hci.bd_addr, mac, sizeof(mac));
        pos += (size_t)snprintf(buf + pos, cap - pos,
            "HCI: %s LMP=%u sub=%04X mfg=%s(0x%04X) BD=%s SSP=%c EDR=%c ACL=%ux%u\n",
            hci_bt_ver_str(a->hci.lmp_ver), a->hci.lmp_ver, a->hci.lmp_subver,
            hci_mfg_str(a->hci.mfg), a->hci.mfg, mac,
            a->hci.ssp_enabled ? 'Y' : 'N',
            (a->hci.has_edr_2m || a->hci.has_edr_3m) ? 'Y' : 'N',
            a->hci.acl_mtu, a->hci.acl_pkts);
    }

    pos += (size_t)snprintf(buf + pos, cap - pos, "\n--- Log (%d lines) ---\n", a->log_count);
    for (int i = 0; i < a->log_count && pos + LOG_LINE_LEN + 2 < cap; i++) {
        pos += (size_t)snprintf(buf + pos, cap - pos, "%s\n", a->log[i]);
    }

    pos += (size_t)snprintf(buf + pos, cap - pos, "\n--- Discovered BT Devices (%d) ---\n", a->hci.dev_count);
    for (int i = 0; i < a->hci.dev_count && pos + 128 < cap; i++) {
        const BtDevice *d = &a->hci.devs[i];
        char mac[20], cod[24];
        hci_format_bdaddr(d->bd_addr, mac, sizeof(mac));
        hci_cod_str(d->cod, cod, sizeof(cod));
        pos += (size_t)snprintf(buf + pos, cap - pos, "%s  %4d dBm  %-12s %s %s\n",
            mac, (int)d->rssi, cod, d->has_a2dp_uuid ? "[A2DP]" : "      ",
            d->name[0] ? d->name : "(unnamed)");
    }

    int wr = g_os->fs_write("btprobe.log", buf, (uint32_t)pos);
    free(buf);
    if (wr >= 0) {
        snprintf(a->status, sizeof(a->status), "Saved btprobe.log (%u B)", (unsigned)pos);
    } else {
        snprintf(a->status, sizeof(a->status), "Failed to save btprobe.log");
    }
}

static void app_draw(uint32_t ctx, int cx, int cy, int cw, int ch) {
    (void)ctx;
    BtProbeApp *a = g_app;
    if (!a) return;
    a->last_w = cw;
    a->last_h = ch;

    uint32_t bg     = g_os->theme_color(THM_PANEL_BG);
    uint32_t fg     = g_os->theme_color(THM_PANEL_FG);
    uint32_t accent = g_os->theme_color(THM_ACCENT);
    uint32_t dim    = 0x008A99AAu;

    g_os->gfx_fill_rect(cx, cy, cw, ch, bg);

    /* Toolbar buttons */
    g_os->ui_draw_btn(8,   6, 76, 24, "Re-Probe", 0);
    g_os->ui_draw_btn(90,  6, 76, 24, a->hci.scanning ? "Stop" : "Scan BT", a->hci.scanning ? 1 : 0);
    g_os->ui_draw_btn(172, 6, 76, 24, "Save Log", 0);

    int tab2_x = cw - 92;
    int tab1_x = tab2_x - 82;
    g_os->ui_draw_btn(tab1_x, 6, 76, 24, "Devices", a->tab == 0 ? 1 : 0);
    g_os->ui_draw_btn(tab2_x, 6, 84, 24, "USB & Log", a->tab == 1 ? 1 : 0);

    /* Hardware Info Card */
    g_os->ui_draw_panel(8, 36, cw - 16, 46);
    char line1[96], line2[96];
    if (a->uhci.bt_dev_idx >= 0 && a->uhci.bt_dev_idx < a->uhci.dev_count) {
        const UhciUsbDev *bt = &a->uhci.devs[a->uhci.bt_dev_idx];
        const UhciController *c = &a->uhci.ctrls[bt->ctrl_idx];
        snprintf(line1, sizeof(line1), "UHCI %04X:%04X P%d | %04X:%04X rev %04X | %s %02X:%02X:%02X%s",
                 c->vid, c->pid, bt->port, bt->vid, bt->pid, bt->bcd_dev,
                 bt->low_speed ? "1.5Mbps" : "12Mbps",
                 bt->dev_class, bt->dev_sub, bt->dev_proto,
                 a->uhci.sim_mode ? " [SIM]" : "");
    } else {
        snprintf(line1, sizeof(line1), "No USB BT HCI dongle found (see USB & Log)");
    }

    if (a->hci.ready) {
        char mac[20];
        hci_format_bdaddr(a->hci.bd_addr, mac, sizeof(mac));
        snprintf(line2, sizeof(line2), "%s (LMP %u/%04X) %s | BD: %s | SSP:%c EDR:%c ACL:%ux%u",
                 hci_bt_ver_str(a->hci.lmp_ver), a->hci.lmp_ver, a->hci.lmp_subver,
                 hci_mfg_str(a->hci.mfg), mac,
                 a->hci.ssp_enabled ? 'Y' : 'N',
                 (a->hci.has_edr_2m || a->hci.has_edr_3m) ? 'Y' : 'N',
                 a->hci.acl_mtu, a->hci.acl_pkts);
    } else {
        snprintf(line2, sizeof(line2), "HCI radio not initialized");
    }

    int max_hdr_chars = (cw - 32) / 8;
    if (max_hdr_chars < 20) max_hdr_chars = 20;
    g_os->gfx_draw_string_trunc(cx + 16, cy + 43, line1, accent, max_hdr_chars);
    g_os->gfx_draw_string_trunc(cx + 16, cy + 61, line2, fg, max_hdr_chars);

    /* Main Panel */
    int py = 88;
    int ph = ch - py - 26;
    if (ph < 60) ph = 60;
    g_os->ui_draw_panel(8, py, cw - 16, ph);

    int max_chars = (cw - 32) / 8;
    if (max_chars < 20) max_chars = 20;

    if (a->tab == 0) {
        /* Devices table */
        g_os->gfx_draw_string_trunc(cx + 16, cy + py + 6,
            "MAC Address        RSSI  Type         Name", dim, max_chars);
        g_os->gfx_hline(cx + 12, cy + py + 22, cw - 24, 0x00243040u);

        int rows = (ph - 28) / ROW_H;
        if (rows < 1) rows = 1;
        int max_scroll = a->hci.dev_count - rows;
        if (max_scroll < 0) max_scroll = 0;
        if (a->dev_scroll > max_scroll) a->dev_scroll = max_scroll;
        if (a->dev_scroll < 0) a->dev_scroll = 0;

        if (a->hci.dev_count == 0) {
            const char *empty_msg = a->hci.scanning
                ? "Listening for Bluetooth Classic devices..."
                : "No devices yet. Put speaker in pairing mode & click [Scan BT].";
            g_os->gfx_draw_string_trunc(cx + 16, cy + py + 34, empty_msg, dim, max_chars);
        } else {
            for (int r = 0; r < rows; r++) {
                int idx = a->dev_scroll + r;
                if (idx >= a->hci.dev_count) break;
                const BtDevice *d = &a->hci.devs[idx];
                char mac[20], cod[20], row_txt[128];
                hci_format_bdaddr(d->bd_addr, mac, sizeof(mac));
                hci_cod_str(d->cod, cod, sizeof(cod));

                const char *badge = d->has_a2dp_uuid ? "[A2DP] " : "";
                const char *nm = d->name[0] ? d->name : "(resolving...)";
                if (d->has_rssi) {
                    snprintf(row_txt, sizeof(row_txt), "%-17s  %4d  %-12s %s%s",
                             mac, (int)d->rssi, cod, badge, nm);
                } else {
                    snprintf(row_txt, sizeof(row_txt), "%-17s   n/a  %-12s %s%s",
                             mac, cod, badge, nm);
                }
                int ry = cy + py + 26 + r * ROW_H;
                g_os->gfx_draw_string_trunc(cx + 16, ry, row_txt,
                                            d->is_audio ? accent : fg, max_chars);
            }
        }
    } else {
        /* USB & Log view */
        int rows = (ph - 12) / ROW_H;
        if (rows < 1) rows = 1;
        int max_scroll = a->log_count - rows;
        if (max_scroll < 0) max_scroll = 0;
        if (a->log_scroll > max_scroll) a->log_scroll = max_scroll;
        if (a->log_scroll < 0) a->log_scroll = 0;

        for (int r = 0; r < rows; r++) {
            int idx = a->log_scroll + r;
            if (idx >= a->log_count) break;
            int ry = cy + py + 6 + r * ROW_H;
            g_os->gfx_draw_string_trunc(cx + 16, ry, a->log[idx], fg, max_chars);
        }
    }

    g_os->ui_draw_status_bar(a->status, "UHCI + HCI v0.1");
}

static void app_key(uint32_t ctx, uint32_t ch, uint32_t mods) {
    (void)ctx;
    (void)mods;
    BtProbeApp *a = g_app;
    if (!a) return;

    if (ch == ' ' || ch == KEY_ENTER || ch == '\r') {
        app_toggle_scan(a);
    } else if (ch == 'r' || ch == 'R') {
        app_run_probe(a);
    } else if (ch == 's' || ch == 'S') {
        app_save_log(a);
    } else if (ch == '\t') {
        a->tab ^= 1;
    } else if (ch == KEY_UP) {
        if (a->tab == 0 && a->dev_scroll > 0) a->dev_scroll--;
        else if (a->tab == 1 && a->log_scroll > 0) a->log_scroll--;
    } else if (ch == KEY_DOWN) {
        if (a->tab == 0) a->dev_scroll++;
        else a->log_scroll++;
    } else {
        return;
    }
    g_os->request_redraw();
}

static void app_click(uint32_t ctx, int rx, int ry, uint32_t buttons) {
    (void)ctx;
    (void)buttons;
    BtProbeApp *a = g_app;
    if (!a) return;

    if (ry >= 6 && ry <= 30) {
        int tab2_x = a->last_w - 92;
        int tab1_x = tab2_x - 82;
        if (rx >= 8 && rx <= 84) {
            app_run_probe(a);
        } else if (rx >= 90 && rx <= 166) {
            app_toggle_scan(a);
        } else if (rx >= 172 && rx <= 248) {
            app_save_log(a);
        } else if (rx >= tab1_x && rx <= tab1_x + 76) {
            a->tab = 0;
        } else if (rx >= tab2_x && rx <= tab2_x + 84) {
            a->tab = 1;
        } else {
            return;
        }
        g_os->request_redraw();
    }
}

static void app_wheel(uint32_t ctx, int delta) {
    (void)ctx;
    BtProbeApp *a = g_app;
    if (!a) return;
    if (a->tab == 0) {
        a->dev_scroll -= delta;
        if (a->dev_scroll < 0) a->dev_scroll = 0;
    } else {
        a->log_scroll -= delta;
        if (a->log_scroll < 0) a->log_scroll = 0;
    }
    g_os->request_redraw();
}

static void app_poll(uint32_t ctx, uint32_t ticks_ms) {
    (void)ctx;
    BtProbeApp *a = g_app;
    if (!a) return;

    int prev_names = 0;
    for (int i = 0; i < a->hci.dev_count; i++) {
        if (a->hci.devs[i].name[0]) prev_names++;
    }

    hci_poll(&a->hci);

    int cur_names = 0;
    for (int i = 0; i < a->hci.dev_count; i++) {
        if (a->hci.devs[i].name[0]) cur_names++;
    }

    int dirty = 0;
    if (a->hci.dev_count != a->last_dev_count ||
        a->hci.scanning != a->last_scanning ||
        cur_names != prev_names) {
        dirty = 1;
        a->last_dev_count = a->hci.dev_count;
        a->last_scanning = a->hci.scanning;
        if (a->hci.scanning) {
            snprintf(a->status, sizeof(a->status), "Scanning BT... (%d found)", a->hci.dev_count);
        } else if (a->hci.rnr_active) {
            snprintf(a->status, sizeof(a->status), "Resolving names... (%d found)", a->hci.dev_count);
        } else if (a->hci.ready) {
            snprintf(a->status, sizeof(a->status), "Done - %d device(s) found", a->hci.dev_count);
        }
    }

    if (dirty || (a->hci.scanning && (ticks_ms - a->last_poll_redraw) >= 250u)) {
        a->last_poll_redraw = ticks_ms;
        g_os->request_redraw();
    }
}

static void app_close(uint32_t ctx) {
    (void)ctx;
    if (!g_app) return;
    if (g_app->hci.scanning) {
        hci_stop_scan(&g_app->hci);
    }
    uhci_shutdown(&g_app->uhci);
    free(g_app);
    g_app = NULL;
}

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    (void)slot_id;
    hacklibc_init(os);
    g_app = (BtProbeApp *)calloc(1, sizeof(BtProbeApp));
    if (!g_app) return 1;

    g_app->last_w = 620;
    g_app->last_h = 460;
    app_run_probe(g_app);

    vt->on_draw  = app_draw;
    vt->on_key   = app_key;
    vt->on_click = app_click;
    vt->on_wheel = app_wheel;
    vt->on_poll  = app_poll;
    vt->on_close = app_close;
    return 0;
}
