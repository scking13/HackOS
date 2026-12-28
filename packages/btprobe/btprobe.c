/*
 * HackOS 95 - BT Probe 95 v0.4.0 (Milestone 3: System-Wide BT A2DP Audio Sink)
 *
 * Standalone Ring-0 C hpkg GUI application.
 * - EHCI companion routing + 4 simultaneous UHCI BAR4 controllers
 * - Live USB port & hotplug watcher (*NEW* badge + auto HCI init)
 * - Bluetooth Classic Inquiry + SSP "Just Works" pairing + bt_keys.cfg bonding
 * - L2CAP + AVDTP 1.3 A2DP Source + Google libsbc stereo TestTone streamer
 * - System-wide HackOS audio sink hook (Media Player, HKAV, Spotify, apps)
 */
#include "hacklibc.h"
#include "uhci.h"
#include "hci.h"
#include "a2dp.h"

#define LOG_MAX_LINES   128
#define LOG_LINE_LEN    96
#define ROW_H           17
#define COL_NEW_GREEN   0x004ADE80u
#define COL_SEL_BG      0x001E3A5Fu

typedef struct {
    UhciState uhci;
    HciState  hci;
    A2dpState a2dp;

    char      log[LOG_MAX_LINES][LOG_LINE_LEN];
    int       log_count;
    int       log_scroll;
    int       dev_scroll;
    int       usb_scroll;
    int       selected_dev;
    int       tab;              /* 0 = USB, 1 = BT, 2 = Log */
    int       last_w;
    int       last_h;
    int       last_dev_count;
    int       last_scanning;
    uint8_t   last_conn_state;
    uint8_t   last_a2dp_state;
    uint8_t   sink_registered;
    uint8_t   last_sys_playing;
    uint32_t  last_media_pkts;
    uint32_t  last_poll_redraw;
    uint32_t  last_hp_poll;
    char      status[96];
} BtProbeApp;

static BtProbeApp *g_app = NULL;

static void on_bt_audio_poll(void *ctx, uint32_t ticks_ms) {
    BtProbeApp *a = (BtProbeApp *)ctx;
    if (!a) return;
    hci_poll(&a->hci);
    a2dp_poll(&a->a2dp, ticks_ms);
}

static void bt_set_sys_audio(BtProbeApp *a, int enable) {
    if (!a) return;
    if (enable) {
        if (a->a2dp.state != A2DP_STREAMING) return;
        if (g_os && g_os->count >= 42u && g_os->audio_set_sink) {
            if (!a->sink_registered) {
                g_os->audio_set_sink(a->a2dp.sample_rate, on_bt_audio_poll, a);
                a->sink_registered = 1u;
            }
            a2dp_set_sys_audio(&a->a2dp, 1);
        }
    } else {
        a2dp_set_sys_audio(&a->a2dp, 0);
        if (a->sink_registered && g_os && g_os->count >= 42u && g_os->audio_set_sink) {
            g_os->audio_set_sink(0u, NULL, NULL);
        }
        a->sink_registered = 0u;
    }
}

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

static void on_hci_acl_rx(void *user, uint16_t handle, uint8_t pb,
                          const uint8_t *payload, uint16_t len) {
    BtProbeApp *a = (BtProbeApp *)user;
    if (a) a2dp_on_acl_rx(&a->a2dp, handle, pb, payload, len);
}

static void on_hci_link(void *user, int ready, uint8_t reason) {
    BtProbeApp *a = (BtProbeApp *)user;
    if (!a) return;
    if (!ready) {
        bt_set_sys_audio(a, 0);
    }
    a2dp_on_link(&a->a2dp, ready, reason);
    if (!ready) {
        snprintf(a->status, sizeof(a->status), "Disconnected (0x%02X)", reason);
    } else {
        snprintf(a->status, sizeof(a->status), "Link encrypted - opening A2DP...");
    }
}

static void app_run_probe(BtProbeApp *a) {
    bt_set_sys_audio(a, 0);
    a2dp_stop(&a->a2dp);
    if (a->hci.conn_state != HCI_CONN_IDLE) {
        (void)hci_disconnect(&a->hci);
    }
    if (a->hci.scanning) {
        hci_stop_scan(&a->hci);
    }
    uhci_shutdown(&a->uhci);
    memset(&a->hci, 0, sizeof(a->hci));
    hci_set_callbacks(&a->hci, on_hci_acl_rx, a, on_hci_link, a);
    a2dp_init(&a->a2dp, &a->hci, app_log, a);
    a->log_count = 0;
    a->log_scroll = 0;
    a->dev_scroll = 0;
    a->usb_scroll = 0;
    a->selected_dev = 0;

    app_log(a, "=== BT Probe 95 v0.4.0 ===");
    int rc = uhci_probe_and_attach(&a->uhci, app_log, a);
    if (rc != 0) {
        snprintf(a->status, sizeof(a->status), "No BT HCI yet - plug dongle in (live watch)");
        a->tab = 0;
        return;
    }

    rc = hci_init_radio(&a->hci, &a->uhci, app_log, a);
    if (rc != 0) {
        snprintf(a->status, sizeof(a->status), "USB OK, HCI init failed (see Log)");
        a->tab = 2;
        return;
    }

    snprintf(a->status, sizeof(a->status), "Ready - Scan BT or select speaker + Connect");
    a->tab = 1;
}

static void app_watch_new(BtProbeApp *a) {
    uhci_watch_snapshot(&a->uhci);
    a->tab = 0;
    a->usb_scroll = 0;
    snprintf(a->status, sizeof(a->status), "Watching USB ports - plug dongle in now...");
}

static void app_toggle_scan(BtProbeApp *a) {
    if (!a->hci.ready) {
        snprintf(a->status, sizeof(a->status), "Radio not ready - plug dongle or Probe");
        return;
    }
    if (a->hci.scanning) {
        hci_stop_scan(&a->hci);
        snprintf(a->status, sizeof(a->status), "Scan stopped (%d found)", a->hci.dev_count);
    } else {
        a->dev_scroll = 0;
        a->tab = 1;
        if (hci_start_scan(&a->hci) == 0) {
            snprintf(a->status, sizeof(a->status), "Scanning BT... (%d known)", a->hci.dev_count);
        } else {
            snprintf(a->status, sizeof(a->status), "Failed to start BT scan");
        }
    }
    a->last_scanning = a->hci.scanning;
    a->last_dev_count = a->hci.dev_count;
}

static void app_toggle_connect(BtProbeApp *a) {
    if (!a->hci.ready) {
        snprintf(a->status, sizeof(a->status), "Radio not ready");
        return;
    }
    if (a->hci.conn_state != HCI_CONN_IDLE) {
        bt_set_sys_audio(a, 0);
        a2dp_stop(&a->a2dp);
        (void)hci_disconnect(&a->hci);
        snprintf(a->status, sizeof(a->status), "Disconnecting...");
        return;
    }
    if (a->hci.dev_count == 0) {
        snprintf(a->status, sizeof(a->status), "No devices - click Scan first");
        return;
    }
    if (a->selected_dev < 0 || a->selected_dev >= a->hci.dev_count) {
        a->selected_dev = 0;
    }
    a->tab = 1;
    if (hci_connect_device(&a->hci, a->selected_dev) == 0) {
        snprintf(a->status, sizeof(a->status), "Connecting to %s...", a->hci.peer_name);
    } else {
        snprintf(a->status, sizeof(a->status), "Connect failed (see Log)");
    }
}

static void app_toggle_tone(BtProbeApp *a) {
    if (a->a2dp.state != A2DP_STREAMING) {
        snprintf(a->status, sizeof(a->status), "Connect an A2DP speaker first");
        return;
    }
    a2dp_toggle_test_tone(&a->a2dp);
    snprintf(a->status, sizeof(a->status),
             a->a2dp.tone_active ? "TestTone PLAYING -> speaker" : "TestTone stopped");
}

static void app_toggle_sys_audio(BtProbeApp *a) {
    if (a->a2dp.state != A2DP_STREAMING) {
        snprintf(a->status, sizeof(a->status), "Connect an A2DP speaker first");
        return;
    }
    if (!g_os || g_os->count < 42u || !g_os->audio_set_sink) {
        snprintf(a->status, sizeof(a->status), "Update HackOS kernel for SysAudio");
        return;
    }
    bt_set_sys_audio(a, a->sink_registered ? 0 : 1);
    snprintf(a->status, sizeof(a->status),
             a->sink_registered ? "SysAudio ON -> HackOS routed to BT!"
                                : "SysAudio OFF -> returned to AC'97");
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

    pos += (size_t)snprintf(buf + pos, cap - pos,
        "BT Probe 95 v0.4.0 Diagnostic Log\n"
        "Controllers: %d, USB Devices: %d, BT Dev Idx: %d, LastStage: %s LastTD: 0x%08X LastTok: 0x%08X\n",
        a->uhci.ctrl_count, a->uhci.dev_count, a->uhci.bt_dev_idx,
        a->uhci.last_fail_stage[0] ? a->uhci.last_fail_stage : "none",
        (unsigned)a->uhci.last_td_ctrl, (unsigned)a->uhci.last_td_token);

    for (int i = 0; i < a->uhci.ctrl_count && pos + 200 < cap; i++) {
        const UhciController *c = &a->uhci.ctrls[i];
        if (c->is_ehci) {
            pos += (size_t)snprintf(buf + pos, cap - pos,
                "EHCI %04X:%04X @ %u:%u.%u BAR0=%08X CF=%u PPC=%u NP=%u:",
                c->vid, c->pid, c->bus, c->slot, c->func,
                (unsigned)c->ehci_bar0, (unsigned)(c->ehci_cf & 1u),
                c->ehci_ppc, c->ehci_n_ports);
            for (uint8_t p = 0; p < c->ehci_n_ports && p < 8u; p++) {
                pos += (size_t)snprintf(buf + pos, cap - pos, " P%u=%04X",
                                        p, (unsigned)(c->ehci_portsc[p] & 0xFFFFu));
            }
            pos += (size_t)snprintf(buf + pos, cap - pos, "\n");
        } else {
            pos += (size_t)snprintf(buf + pos, cap - pos,
                "U%d %04X:%04X @ %u:%u.%u io=%04X run=%u FR=%04X STS=%04X P0=%04X P1=%04X\n",
                (int)c->uhci_slot, c->vid, c->pid, c->bus, c->slot, c->func,
                c->io_base, c->running, c->frnum, c->usbsts, c->portsc[0], c->portsc[1]);
        }
    }

    if (a->hci.ready) {
        char mac[20];
        hci_format_bdaddr(a->hci.bd_addr, mac, sizeof(mac));
        pos += (size_t)snprintf(buf + pos, cap - pos,
            "HCI: %s LMP=%u sub=%04X mfg=%s(0x%04X) BD=%s SSP=%c EDR=%c ACL=%ux%u Bonded=%d\n",
            hci_bt_ver_str(a->hci.lmp_ver), a->hci.lmp_ver, a->hci.lmp_subver,
            hci_mfg_str(a->hci.mfg), a->hci.mfg, mac,
            a->hci.ssp_enabled ? 'Y' : 'N',
            (a->hci.has_edr_2m || a->hci.has_edr_3m) ? 'Y' : 'N',
            a->hci.acl_mtu, a->hci.acl_pkts, a->hci.key_count);
    }

    pos += (size_t)snprintf(buf + pos, cap - pos,
        "A2DP: %s | %uHz bp=%u fsz=%u fpp=%u pkts=%u tone=%u sys=%u\n",
        a2dp_state_str(a->a2dp.state), a->a2dp.sample_rate, a->a2dp.sbc_bitpool,
        a->a2dp.sbc_frame_bytes, a->a2dp.frames_per_pkt, a->a2dp.media_pkts,
        a->a2dp.tone_active, a->a2dp.sys_audio_active);

    pos += (size_t)snprintf(buf + pos, cap - pos, "\n--- Log (%d lines) ---\n", a->log_count);
    for (int i = 0; i < a->log_count && pos + LOG_LINE_LEN + 2 < cap; i++) {
        pos += (size_t)snprintf(buf + pos, cap - pos, "%s\n", a->log[i]);
    }

    pos += (size_t)snprintf(buf + pos, cap - pos, "\n--- BT Devices (%d) ---\n", a->hci.dev_count);
    for (int i = 0; i < a->hci.dev_count && pos + 128 < cap; i++) {
        const BtDevice *d = &a->hci.devs[i];
        char mac[20], cod[24];
        hci_format_bdaddr(d->bd_addr, mac, sizeof(mac));
        hci_cod_str(d->cod, cod, sizeof(cod));
        pos += (size_t)snprintf(buf + pos, cap - pos, "%s  %4d dBm  %-12s %s%s %s\n",
            mac, (int)d->rssi, cod,
            d->bonded ? "[B] " : "",
            d->has_a2dp_uuid ? "[A2DP] " : "",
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

static void draw_usb_watch(BtProbeApp *a, int cx, int cy, int py, int ph, int max_chars) {
    uint32_t fg     = g_os->theme_color(THM_PANEL_FG);
    uint32_t accent = g_os->theme_color(THM_ACCENT);
    uint32_t dim    = 0x008A99AAu;

    int y = cy + py + 6;
    int max_y = cy + py + ph - 22;

    for (int i = 0; i < a->uhci.ctrl_count && y < max_y; i++) {
        const UhciController *c = &a->uhci.ctrls[i];
        if (!c->is_ehci) continue;
        char ebuf[128];
        size_t ep = (size_t)snprintf(ebuf, sizeof(ebuf),
            "EHCI %04X:%04X CF=%u PPC=%u |",
            c->vid, c->pid, (unsigned)(c->ehci_cf & 1u), c->ehci_ppc);
        for (uint8_t p = 0; p < c->ehci_n_ports && p < 6u && ep + 10 < sizeof(ebuf); p++) {
            ep += (size_t)snprintf(ebuf + ep, sizeof(ebuf) - ep, " P%u:%04X",
                                   p, (unsigned)(c->ehci_portsc[p] & 0xFFFFu));
        }
        g_os->gfx_draw_string_trunc(cx + 14, y, ebuf, dim, max_chars);
        y += ROW_H;
    }

    int skip = a->usb_scroll;
    for (int i = 0; i < a->uhci.ctrl_count && y < max_y; i++) {
        const UhciController *c = &a->uhci.ctrls[i];
        if (c->is_ehci) continue;

        if (skip > 0) {
            skip--;
        } else {
            char cbuf[128];
            snprintf(cbuf, sizeof(cbuf), "U%d %04X:%04X io=%04X fr=%04X sts=%04X%s",
                     (int)c->uhci_slot, c->vid, c->pid, c->io_base,
                     c->frnum, c->usbsts, c->running ? "" : " [STOP]");
            g_os->gfx_draw_string_trunc(cx + 14, y, cbuf, accent, max_chars);
            y += ROW_H;
        }

        for (int p = 0; p < 2 && y < max_y; p++) {
            if (skip > 0) { skip--; continue; }
            char pbuf[128];
            uint32_t col = dim;
            int didx = (int)c->port_dev_idx[p];
            if (didx >= 0 && didx < a->uhci.dev_count) {
                const UhciUsbDev *d = &a->uhci.devs[didx];
                const char *tag = d->is_bt_hci
                    ? ((d->vid == 0x0A5Cu && d->pid == 0x201Eu) ? " [BMDC-3]" : " [BT HCI]")
                    : (d->dev_class == 0x09u ? " [HUB]" : "");
                snprintf(pbuf, sizeof(pbuf),
                         "  P%d [%04X] %s %04X:%04X rev %04X %02X:%02X:%02X%s%s",
                         p, c->portsc[p], d->low_speed ? "LS" : "FS",
                         d->vid, d->pid, d->bcd_dev,
                         d->dev_class, d->dev_sub, d->dev_proto,
                         tag, d->is_new ? " *NEW*" : "");
                col = d->is_new ? COL_NEW_GREEN : (d->is_bt_hci ? accent : fg);
            } else if (c->portsc[p] & 0x0001u) {
                snprintf(pbuf, sizeof(pbuf), "  P%d [%04X] fail %s TD=%08X",
                         p, c->portsc[p],
                         a->uhci.last_fail_stage[0] ? a->uhci.last_fail_stage : "enum",
                         (unsigned)a->uhci.last_td_ctrl);
                col = 0x00F59E0Bu;
            } else {
                snprintf(pbuf, sizeof(pbuf), "  P%d [%04X] empty", p, c->portsc[p]);
            }
            g_os->gfx_draw_string_trunc(cx + 14, y, pbuf, col, max_chars);
            y += ROW_H;
        }
    }

    g_os->gfx_draw_string_trunc(cx + 14, cy + py + ph - 18,
        "Plug USB dongle in anytime (W=Watch New, R=Re-Probe)", dim, max_chars);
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

    /* Compact toolbar (fits min_w = 540 cleanly) */
    g_os->ui_draw_btn(6,   6, 44, 24, "Probe", 0);
    g_os->ui_draw_btn(53,  6, 44, 24, "Watch", a->uhci.watching ? 1 : 0);
    g_os->ui_draw_btn(100, 6, 42, 24, a->hci.scanning ? "Stop" : "Scan", a->hci.scanning ? 1 : 0);
    g_os->ui_draw_btn(145, 6, 62, 24, (a->hci.conn_state != HCI_CONN_IDLE) ? "Disconn" : "Connect",
                      (a->hci.conn_state == HCI_CONN_READY) ? 1 : 0);
    g_os->ui_draw_btn(210, 6, 48, 24, "Tone", a->a2dp.tone_active ? 1 : 0);
    g_os->ui_draw_btn(261, 6, 58, 24, "SysAud", a->sink_registered ? 1 : 0);
    g_os->ui_draw_btn(322, 6, 40, 24, "Save", 0);

    int tab3_x = cw - 46;
    int tab2_x = tab3_x - 36;
    int tab1_x = tab2_x - 42;
    g_os->ui_draw_btn(tab1_x, 6, 38, 24, "USB", a->tab == 0 ? 1 : 0);
    g_os->ui_draw_btn(tab2_x, 6, 32, 24, "BT",  a->tab == 1 ? 1 : 0);
    g_os->ui_draw_btn(tab3_x, 6, 38, 24, "Log", a->tab == 2 ? 1 : 0);

    /* Hardware & A2DP Info Card */
    g_os->ui_draw_panel(8, 36, cw - 16, 46);
    char line1[112], line2[112];
    if (a->uhci.bt_dev_idx >= 0 && a->uhci.bt_dev_idx < a->uhci.dev_count) {
        const UhciUsbDev *bt = &a->uhci.devs[a->uhci.bt_dev_idx];
        const UhciController *c = &a->uhci.ctrls[bt->ctrl_idx];
        if (a->hci.ready) {
            snprintf(line1, sizeof(line1),
                     "UHCI %04X:%04X P%d | %04X:%04X | %s %s SSP:%c EDR:%c%s",
                     c->vid, c->pid, bt->port, bt->vid, bt->pid,
                     hci_bt_ver_str(a->hci.lmp_ver), hci_mfg_str(a->hci.mfg),
                     a->hci.ssp_enabled ? 'Y' : 'N',
                     (a->hci.has_edr_2m || a->hci.has_edr_3m) ? 'Y' : 'N',
                     a->uhci.sim_mode ? " [SIM]" : "");
        } else {
            snprintf(line1, sizeof(line1),
                     "UHCI %04X:%04X P%d | %04X:%04X rev %04X%s",
                     c->vid, c->pid, bt->port, bt->vid, bt->pid, bt->bcd_dev,
                     a->uhci.sim_mode ? " [SIM]" : "");
        }
    } else {
        snprintf(line1, sizeof(line1), "No USB BT HCI dongle yet - plug in or check USB tab");
    }

    uint32_t line2_col = fg;
    if (a->a2dp.state == A2DP_STREAMING) {
        const char *mode = (a->a2dp.sbc_frame.mode == SBC_MODE_STEREO) ? "Stereo" : "JS/Mono";
        const char *tag = a->a2dp.tone_active ? " [TONE]"
                        : (a->a2dp.sys_audio_playing ? " [PLAYING]"
                        : (a->sink_registered ? " [SYS AUDIO]" : ""));
        snprintf(line2, sizeof(line2),
                 "A2DP LIVE: %s | %u.%ukHz %s bp=%u | pkts=%u%s",
                 a->hci.peer_name,
                 a->a2dp.sample_rate / 1000u, (a->a2dp.sample_rate % 1000u) / 100u,
                 mode, a->a2dp.sbc_bitpool, a->a2dp.media_pkts, tag);
        line2_col = COL_NEW_GREEN;
    } else if (a->hci.conn_state != HCI_CONN_IDLE) {
        snprintf(line2, sizeof(line2), "Link: %s -> %s | A2DP: %s",
                 hci_conn_state_str(a->hci.conn_state), a->hci.peer_name,
                 a2dp_state_str(a->a2dp.state));
        line2_col = accent;
    } else if (a->hci.ready) {
        char mac[20];
        hci_format_bdaddr(a->hci.bd_addr, mac, sizeof(mac));
        snprintf(line2, sizeof(line2), "BD: %s | ACL:%ux%u | Bonded:%d | Disconnected",
                 mac, a->hci.acl_mtu, a->hci.acl_pkts, a->hci.key_count);
    } else {
        snprintf(line2, sizeof(line2), "HCI radio not initialized");
    }

    int max_hdr_chars = (cw - 32) / 8;
    if (max_hdr_chars < 20) max_hdr_chars = 20;
    g_os->gfx_draw_string_trunc(cx + 16, cy + 43, line1, accent, max_hdr_chars);
    g_os->gfx_draw_string_trunc(cx + 16, cy + 61, line2, line2_col, max_hdr_chars);

    /* Main Panel */
    int py = 88;
    int ph = ch - py - 26;
    if (ph < 60) ph = 60;
    g_os->ui_draw_panel(8, py, cw - 16, ph);

    int max_chars = (cw - 34) / 8;
    if (max_chars < 20) max_chars = 20;

    if (a->tab == 0) {
        draw_usb_watch(a, cx, cy, py, ph, max_chars);
    } else if (a->tab == 1) {
        g_os->gfx_draw_string_trunc(cx + 16, cy + py + 6,
            "  MAC Address        RSSI  Type         Name", dim, max_chars);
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
                : "No devices yet. Put speaker in pairing mode & click [Scan].";
            g_os->gfx_draw_string_trunc(cx + 16, cy + py + 34, empty_msg, dim, max_chars);
        } else {
            for (int r = 0; r < rows; r++) {
                int idx = a->dev_scroll + r;
                if (idx >= a->hci.dev_count) break;
                const BtDevice *d = &a->hci.devs[idx];
                int ry = cy + py + 26 + r * ROW_H;
                if (idx == a->selected_dev) {
                    g_os->gfx_fill_rect(cx + 12, ry - 1, cw - 24, ROW_H, COL_SEL_BG);
                }
                char mac[20], cod[16], row_txt[128];
                hci_format_bdaddr(d->bd_addr, mac, sizeof(mac));
                hci_cod_str(d->cod, cod, sizeof(cod));

                const char *sel = (idx == a->selected_dev) ? "> " : "  ";
                const char *bnd = d->bonded ? "[Bonded] " : "";
                const char *a2d = d->has_a2dp_uuid ? "[A2DP] " : "";
                const char *nm  = d->name[0] ? d->name : "(resolving...)";
                if (d->has_rssi) {
                    snprintf(row_txt, sizeof(row_txt), "%s%-17s  %4d  %-12s %s%s%s",
                             sel, mac, (int)d->rssi, cod, bnd, a2d, nm);
                } else {
                    snprintf(row_txt, sizeof(row_txt), "%s%-17s   n/a  %-12s %s%s%s",
                             sel, mac, cod, bnd, a2d, nm);
                }
                uint32_t col = (idx == a->selected_dev) ? 0x00FFFFFFu : (d->is_audio ? accent : fg);
                g_os->gfx_draw_string_trunc(cx + 14, ry, row_txt, col, max_chars);
            }
        }
    } else {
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

    g_os->ui_draw_status_bar(a->status, "UHCI+A2DP v0.4.0");
}

static void app_key(uint32_t ctx, uint32_t ch, uint32_t mods) {
    (void)ctx;
    (void)mods;
    BtProbeApp *a = g_app;
    if (!a) return;

    if (ch == ' ') {
        app_toggle_scan(a);
    } else if (ch == KEY_ENTER || ch == '\r') {
        app_toggle_connect(a);
    } else if (ch == 't' || ch == 'T') {
        app_toggle_tone(a);
    } else if (ch == 'a' || ch == 'A') {
        app_toggle_sys_audio(a);
    } else if (ch == 'r' || ch == 'R') {
        app_run_probe(a);
    } else if (ch == 'w' || ch == 'W') {
        app_watch_new(a);
    } else if (ch == 's' || ch == 'S') {
        app_save_log(a);
    } else if (ch == '\t') {
        a->tab = (a->tab + 1) % 3;
    } else if (ch == KEY_UP) {
        if (a->tab == 0 && a->usb_scroll > 0) a->usb_scroll--;
        else if (a->tab == 1 && a->selected_dev > 0) {
            a->selected_dev--;
            if (a->selected_dev < a->dev_scroll) a->dev_scroll = a->selected_dev;
        } else if (a->tab == 2 && a->log_scroll > 0) a->log_scroll--;
    } else if (ch == KEY_DOWN) {
        if (a->tab == 0) a->usb_scroll++;
        else if (a->tab == 1 && a->selected_dev + 1 < a->hci.dev_count) a->selected_dev++;
        else if (a->tab == 2) a->log_scroll++;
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
        int tab3_x = a->last_w - 46;
        int tab2_x = tab3_x - 36;
        int tab1_x = tab2_x - 42;
        if (rx >= 6 && rx <= 50) {
            app_run_probe(a);
        } else if (rx >= 53 && rx <= 97) {
            app_watch_new(a);
        } else if (rx >= 100 && rx <= 142) {
            app_toggle_scan(a);
        } else if (rx >= 145 && rx <= 207) {
            app_toggle_connect(a);
        } else if (rx >= 210 && rx <= 258) {
            app_toggle_tone(a);
        } else if (rx >= 261 && rx <= 319) {
            app_toggle_sys_audio(a);
        } else if (rx >= 322 && rx <= 362) {
            app_save_log(a);
        } else if (rx >= tab1_x && rx <= tab1_x + 38) {
            a->tab = 0;
        } else if (rx >= tab2_x && rx <= tab2_x + 32) {
            a->tab = 1;
        } else if (rx >= tab3_x && rx <= tab3_x + 38) {
            a->tab = 2;
        } else {
            return;
        }
        g_os->request_redraw();
        return;
    }

    /* Row click selection on BT tab */
    if (a->tab == 1 && ry >= 114) {
        int idx = a->dev_scroll + (ry - 114) / ROW_H;
        if (idx >= 0 && idx < a->hci.dev_count) {
            a->selected_dev = idx;
            g_os->request_redraw();
        }
    }
}

static void app_wheel(uint32_t ctx, int delta) {
    (void)ctx;
    BtProbeApp *a = g_app;
    if (!a) return;
    if (a->tab == 0) {
        a->usb_scroll -= delta;
        if (a->usb_scroll < 0) a->usb_scroll = 0;
    } else if (a->tab == 1) {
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
    a2dp_poll(&a->a2dp, ticks_ms);

    int cur_names = 0;
    for (int i = 0; i < a->hci.dev_count; i++) {
        if (a->hci.devs[i].name[0]) cur_names++;
    }

    int dirty = 0;
    if (a->a2dp.state == A2DP_STREAMING && a->last_a2dp_state != A2DP_STREAMING) {
        /* Milestone 3: auto-route system audio to BT speaker on A2DP LIVE */
        bt_set_sys_audio(a, 1);
    }
    if (a->hci.dev_count != a->last_dev_count ||
        a->hci.scanning != a->last_scanning ||
        a->hci.conn_state != a->last_conn_state ||
        a->a2dp.state != a->last_a2dp_state ||
        a->a2dp.sys_audio_playing != a->last_sys_playing ||
        a->a2dp.media_pkts != a->last_media_pkts ||
        cur_names != prev_names) {
        dirty = 1;
        a->last_dev_count = a->hci.dev_count;
        a->last_scanning = a->hci.scanning;
        a->last_conn_state = a->hci.conn_state;
        a->last_a2dp_state = a->a2dp.state;
        a->last_sys_playing = a->a2dp.sys_audio_playing;
        a->last_media_pkts = a->a2dp.media_pkts;
        if (a->a2dp.state == A2DP_STREAMING) {
            if (a->a2dp.tone_active) {
                snprintf(a->status, sizeof(a->status),
                         "Streaming TestTone (%u pkts)", a->a2dp.media_pkts);
            } else if (a->a2dp.sys_audio_playing) {
                snprintf(a->status, sizeof(a->status),
                         "SysAudio PLAYING -> %s (%u pkts)", a->hci.peer_name, a->a2dp.media_pkts);
            } else if (a->sink_registered) {
                snprintf(a->status, sizeof(a->status),
                         "SysAudio READY - play Media/Spotify!");
            } else {
                snprintf(a->status, sizeof(a->status),
                         "A2DP LIVE - click Tone or SysAud!");
            }
        } else if (a->hci.scanning) {
            snprintf(a->status, sizeof(a->status), "Scanning BT... (%d found)", a->hci.dev_count);
        } else if (a->hci.conn_state != HCI_CONN_IDLE) {
            snprintf(a->status, sizeof(a->status), "%s | A2DP: %s",
                     hci_conn_state_str(a->hci.conn_state), a2dp_state_str(a->a2dp.state));
        } else if (a->hci.rnr_active) {
            snprintf(a->status, sizeof(a->status), "Resolving names... (%d found)", a->hci.dev_count);
        }
    }

    /* Gate hotplug polling during active scan/pairing/streaming */
    if (a->hci.conn_state == HCI_CONN_IDLE && !a->hci.scanning && !a->hci.rnr_active &&
        (ticks_ms - a->last_hp_poll) >= 250u) {
        a->last_hp_poll = ticks_ms;
        int hp = uhci_poll_hotplug(&a->uhci);
        if (hp == 2) {
            memset(&a->hci, 0, sizeof(a->hci));
            hci_set_callbacks(&a->hci, on_hci_acl_rx, a, on_hci_link, a);
            a2dp_init(&a->a2dp, &a->hci, app_log, a);
            if (hci_init_radio(&a->hci, &a->uhci, app_log, a) == 0) {
                snprintf(a->status, sizeof(a->status), "Hotplug BT HCI ready! Click Scan");
            } else {
                snprintf(a->status, sizeof(a->status), "Hotplug BT seen, HCI init failed");
            }
            dirty = 1;
        } else if (hp == 1) {
            if (a->uhci.bt_dev_idx < 0) {
                bt_set_sys_audio(a, 0);
                a2dp_stop(&a->a2dp);
                memset(&a->hci, 0, sizeof(a->hci));
                hci_set_callbacks(&a->hci, on_hci_acl_rx, a, on_hci_link, a);
                snprintf(a->status, sizeof(a->status), "USB changed - no BT HCI attached");
            } else {
                snprintf(a->status, sizeof(a->status), "New USB device detected!");
            }
            dirty = 1;
        } else if (a->tab == 0) {
            dirty = 1;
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
    bt_set_sys_audio(g_app, 0);
    a2dp_stop(&g_app->a2dp);
    if (g_app->hci.conn_state != HCI_CONN_IDLE) {
        (void)hci_disconnect(&g_app->hci);
    }
    if (g_app->hci.scanning) {
        hci_stop_scan(&g_app->hci);
    }
    uhci_shutdown(&g_app->uhci);
    free(g_app);
    g_app = NULL;
}

#ifdef HACKLIBC_HOST_TEST
/* Host-test helper: decode the first captured SBC frame via Google libsbc */
int btprobe_test_decode_last_sbc(int *out_freq, int *out_peak, uint32_t *out_pkts) {
    if (!g_app) return -1;
    if (out_pkts) *out_pkts = g_app->uhci.sim_media_pkts;
    if (g_app->uhci.sim_last_sbc_len == 0u) return -2;
    return a2dp_verify_sbc_frame(g_app->uhci.sim_last_sbc,
                                 g_app->uhci.sim_last_sbc_len,
                                 out_freq, out_peak);
}
#endif

int app_init(const HackABI *os, HackAppVTable *vt, uint32_t slot_id) {
    (void)slot_id;
    hacklibc_init(os);
    g_app = (BtProbeApp *)calloc(1, sizeof(BtProbeApp));
    if (!g_app) return 1;

    g_app->last_w = 620;
    g_app->last_h = 460;
    g_app->last_hp_poll = os->ticks_ms();
    app_run_probe(g_app);

    vt->on_draw  = app_draw;
    vt->on_key   = app_key;
    vt->on_click = app_click;
    vt->on_wheel = app_wheel;
    vt->on_poll  = app_poll;
    vt->on_close = app_close;
    return 0;
}
