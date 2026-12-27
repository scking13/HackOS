/*
 * HackOS 95 - BT Probe 95: Minimal Bluetooth Classic HCI Layer
 */
#include "hacklibc.h"
#include "hci.h"

static void hlog(HciState *h, const char *fmt, ...) {
    if (!h || !h->log_fn) return;
    char buf[160];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    h->log_fn(h->log_user, buf);
}

static uint16_t rd_le16(const uint8_t *p) {
    return (uint16_t)(p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t rd_le24(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16);
}

void hci_format_bdaddr(const uint8_t bd[6], char *out, size_t max_len) {
    snprintf(out, max_len, "%02X:%02X:%02X:%02X:%02X:%02X",
             bd[5], bd[4], bd[3], bd[2], bd[1], bd[0]);
}

const char *hci_bt_ver_str(uint8_t lmp_ver) {
    switch (lmp_ver) {
        case 0:  return "BT 1.0b";
        case 1:  return "BT 1.1";
        case 2:  return "BT 1.2";
        case 3:  return "BT 2.0+EDR";
        case 4:  return "BT 2.1+EDR";
        case 5:  return "BT 3.0+HS";
        case 6:  return "BT 4.0";
        case 7:  return "BT 4.1";
        case 8:  return "BT 4.2";
        case 9:  return "BT 5.0";
        case 10: return "BT 5.1";
        case 11: return "BT 5.2";
        case 12: return "BT 5.3";
        case 13: return "BT 5.4";
        default: return "BT ?";
    }
}

const char *hci_mfg_str(uint16_t mfg) {
    switch (mfg) {
        case 0x0002: return "Intel";
        case 0x000A: return "CSR";
        case 0x000F: return "Broadcom";
        case 0x001D: return "Qualcomm";
        case 0x005D: return "Realtek";
        case 0x006A: return "Atheros";
        case 0x03E0: return "Actions";
        case 0x08E7: return "Barrot";
        default:     return "Vendor";
    }
}

const char *hci_cod_str(uint32_t cod, char *buf, size_t max_len) {
    uint32_t major = (cod >> 8) & 0x1Fu;
    uint32_t minor = (cod >> 2) & 0x3Fu;
    if (major == 4u) {
        switch (minor) {
            case 1:  snprintf(buf, max_len, "Headset"); break;
            case 2:  snprintf(buf, max_len, "Hands-free"); break;
            case 5:  snprintf(buf, max_len, "Loudspeaker"); break;
            case 6:  snprintf(buf, max_len, "Headphones"); break;
            case 7:  snprintf(buf, max_len, "PortableAud"); break;
            case 8:  snprintf(buf, max_len, "Car Audio"); break;
            case 10: snprintf(buf, max_len, "HiFi Audio"); break;
            default: snprintf(buf, max_len, "Audio/%u", (unsigned)minor); break;
        }
    } else if (major == 1u) {
        snprintf(buf, max_len, "Computer");
    } else if (major == 2u) {
        snprintf(buf, max_len, "Phone");
    } else if (major == 5u) {
        snprintf(buf, max_len, "HID/Periph");
    } else {
        snprintf(buf, max_len, "CoD:%06X", (unsigned)(cod & 0xFFFFFFu));
    }
    return buf;
}

static int is_audio_cod(uint32_t cod) {
    uint32_t svc = (cod >> 13) & 0x7FFu;
    uint32_t major = (cod >> 8) & 0x1Fu;
    if (major == 4u) return 1;
    if (svc & (1u << 5)) return 1; /* Rendering bit */
    if (svc & (1u << 8)) return 1; /* Audio bit */
    return 0;
}

static BtDevice *find_or_add_dev(HciState *h, const uint8_t bd[6]) {
    for (int i = 0; i < h->dev_count; i++) {
        if (memcmp(h->devs[i].bd_addr, bd, 6) == 0) {
            return &h->devs[i];
        }
    }
    if (h->dev_count >= BT_MAX_DEVICES) return NULL;
    BtDevice *d = &h->devs[h->dev_count++];
    memset(d, 0, sizeof(*d));
    memcpy(d->bd_addr, bd, 6);
    return d;
}

static void parse_eir_data(BtDevice *d, const uint8_t *eir, uint16_t eir_len) {
    uint16_t off = 0u;
    while (off < eir_len) {
        uint8_t flen = eir[off++];
        if (flen == 0u || off + flen > eir_len) break;
        uint8_t type = eir[off];
        const uint8_t *val = &eir[off + 1];
        uint8_t vlen = (uint8_t)(flen - 1u);

        if ((type == 0x08u || type == 0x09u) && vlen > 0u) {
            /* Shortened / Complete Local Name */
            size_t cp = (vlen < sizeof(d->name) - 1u) ? vlen : (sizeof(d->name) - 1u);
            if (type == 0x09u || d->name[0] == '\0') {
                memcpy(d->name, val, cp);
                d->name[cp] = '\0';
            }
        } else if (type == 0x02u || type == 0x03u) {
            /* 16-bit Service Class UUIDs */
            for (uint8_t i = 0; (uint8_t)(i + 1u) < vlen; i = (uint8_t)(i + 2u)) {
                uint16_t uuid = rd_le16(val + i);
                if (uuid == 0x110Bu) { /* A2DP Audio Sink */
                    d->has_a2dp_uuid = 1u;
                    d->is_audio = 1u;
                }
            }
        }
        off = (uint16_t)(off + flen);
    }
}

static void dispatch_hci_event(HciState *h, const uint8_t *evt, uint16_t total_len) {
    if (total_len < 2u) return;
    uint8_t code = evt[0];
    uint8_t plen = evt[1];
    const uint8_t *p = evt + 2;

    switch (code) {
        case 0x0Eu: { /* Command Complete */
            if (plen < 3u) return;
            uint16_t opcode = rd_le16(p + 1);
            if (h->wait_active && opcode == h->wait_opcode) {
                uint8_t rlen = (uint8_t)(plen - 3u);
                if (rlen > sizeof(h->wait_resp)) rlen = (uint8_t)sizeof(h->wait_resp);
                if (rlen > 0u) memcpy(h->wait_resp, p + 3, rlen);
                h->wait_resp_len = rlen;
                h->wait_status = (rlen > 0u) ? h->wait_resp[0] : 0u;
                h->wait_got_cc = 1u;
            }
            break;
        }
        case 0x0Fu: { /* Command Status */
            if (plen < 4u) return;
            uint8_t status = p[0];
            uint16_t opcode = rd_le16(p + 2);
            if (h->wait_active && opcode == h->wait_opcode) {
                h->wait_status = status;
                h->wait_got_cs = 1u;
            }
            break;
        }
        case 0x01u: { /* Inquiry Complete */
            h->scanning = 0u;
            hlog(h, "Inquiry complete: %d device(s) found", h->dev_count);
            break;
        }
        case 0x02u: { /* Inquiry Result */
            if (plen < 1u) return;
            uint8_t n = p[0];
            for (uint8_t i = 0; i < n; i++) {
                uint16_t off = (uint16_t)(1u + i * 14u);
                if (off + 14u > plen) break;
                BtDevice *d = find_or_add_dev(h, p + off);
                if (!d) break;
                d->psrm = p[off + 6];
                d->cod = rd_le24(p + off + 9);
                d->clk_off = rd_le16(p + off + 12);
                d->is_audio = (uint8_t)(d->is_audio || is_audio_cod(d->cod));
            }
            break;
        }
        case 0x22u: { /* Inquiry Result with RSSI */
            if (plen < 1u) return;
            uint8_t n = p[0];
            for (uint8_t i = 0; i < n; i++) {
                uint16_t off = (uint16_t)(1u + i * 14u);
                if (off + 14u > plen) break;
                BtDevice *d = find_or_add_dev(h, p + off);
                if (!d) break;
                d->psrm = p[off + 6];
                d->cod = rd_le24(p + off + 8);
                d->clk_off = rd_le16(p + off + 11);
                d->rssi = (int8_t)p[off + 13];
                d->has_rssi = 1u;
                d->is_audio = (uint8_t)(d->is_audio || is_audio_cod(d->cod));
            }
            break;
        }
        case 0x2Fu: { /* Extended Inquiry Result (EIR) */
            if (plen < 15u) return;
            BtDevice *d = find_or_add_dev(h, p + 1);
            if (!d) break;
            d->psrm = p[7];
            d->cod = rd_le24(p + 9);
            d->clk_off = rd_le16(p + 12);
            d->rssi = (int8_t)p[14];
            d->has_rssi = 1u;
            d->is_audio = (uint8_t)(d->is_audio || is_audio_cod(d->cod));
            if (plen > 15u) {
                parse_eir_data(d, p + 15, (uint16_t)(plen - 15u));
            }
            break;
        }
        case 0x07u: { /* Remote Name Request Complete */
            h->rnr_active = 0u;
            if (plen >= 7u && p[0] == 0x00u) {
                BtDevice *d = find_or_add_dev(h, p + 1);
                if (d && plen > 7u) {
                    size_t nmax = plen - 7u;
                    if (nmax > sizeof(d->name) - 1u) nmax = sizeof(d->name) - 1u;
                    size_t k = 0u;
                    while (k < nmax && p[7u + k] != '\0') {
                        char ch = (char)p[7u + k];
                        d->name[k] = (ch >= 32 && ch <= 126) ? ch : '?';
                        k++;
                    }
                    d->name[k] = '\0';
                    char mac[20];
                    hci_format_bdaddr(d->bd_addr, mac, sizeof(mac));
                    hlog(h, "  Name %s -> \"%s\"", mac, d->name);
                }
            }
            break;
        }
        default:
            break;
    }
}

static void hci_pump_intr(HciState *h) {
    if (!h || !h->uhci) return;
    uint8_t pkt[64];
    for (int guard = 0; guard < 16; guard++) {
        int is_short = 0;
        int n = uhci_hci_poll_intr(h->uhci, pkt, sizeof(pkt), &is_short);
        if (n <= 0) break;

        uint16_t space = (uint16_t)(sizeof(h->evt_buf) - h->evt_len);
        uint16_t cp = ((uint16_t)n < space) ? (uint16_t)n : space;
        if (cp > 0u) {
            memcpy(h->evt_buf + h->evt_len, pkt, cp);
            h->evt_len = (uint16_t)(h->evt_len + cp);
        }

        if (h->evt_len >= 2u) {
            uint16_t expected = (uint16_t)(2u + h->evt_buf[1]);
            if (is_short && h->evt_len < expected && expected <= sizeof(h->evt_buf)) {
                /* CSR8510 clone quirk: zero-pad truncated event tail */
                memset(h->evt_buf + h->evt_len, 0, (size_t)(expected - h->evt_len));
                h->evt_len = expected;
                h->quirk_padded++;
                hlog(h, "[quirk] padded short HCI evt 0x%02X", h->evt_buf[0]);
            }
            if (h->evt_len >= expected) {
                dispatch_hci_event(h, h->evt_buf, expected);
                h->evt_len = 0u;
            }
        }
    }
}

static void hci_start_next_rnr(HciState *h) {
    if (h->scanning || h->rnr_active || !h->ready) return;
    for (int i = 0; i < h->dev_count; i++) {
        BtDevice *d = &h->devs[i];
        if (d->name[0] == '\0' && !d->name_tried) {
            d->name_tried = 1u;
            uint8_t cmd[13];
            cmd[0] = 0x19u; cmd[1] = 0x04u; cmd[2] = 10u; /* Remote_Name_Request */
            memcpy(cmd + 3, d->bd_addr, 6);
            cmd[9] = d->psrm;
            cmd[10] = 0x00u;
            cmd[11] = (uint8_t)(d->clk_off & 0xFFu);
            cmd[12] = (uint8_t)(d->clk_off >> 8);
            if (uhci_hci_send_cmd(h->uhci, cmd, sizeof(cmd)) >= 0) {
                h->rnr_active = 1u;
                h->rnr_idx = (uint8_t)i;
                h->rnr_start_ms = g_os->ticks_ms();
            }
            break;
        }
    }
}

void hci_poll(HciState *h) {
    if (!h || !h->uhci) return;
    hci_pump_intr(h);

    uint32_t now = g_os->ticks_ms();
    if (h->scanning && (now - h->scan_start_ms) >= 12000u) {
        h->scanning = 0u;
        hlog(h, "Inquiry timed out (12s) - %d device(s)", h->dev_count);
    }
    if (h->rnr_active && (now - h->rnr_start_ms) >= 4000u) {
        h->rnr_active = 0u;
    }
    if (!h->scanning && !h->rnr_active) {
        hci_start_next_rnr(h);
    }
}

static int hci_cmd_sync(HciState *h, uint16_t opcode, const uint8_t *params, uint8_t plen,
                        uint8_t *resp_out, uint8_t *resp_len, uint32_t timeout_ms,
                        int expect_status_only) {
    uint8_t cmd[64];
    if (plen > sizeof(cmd) - 3u) return -1;
    cmd[0] = (uint8_t)(opcode & 0xFFu);
    cmd[1] = (uint8_t)(opcode >> 8);
    cmd[2] = plen;
    if (plen > 0u && params) memcpy(cmd + 3, params, plen);

    h->wait_active = 1u;
    h->wait_got_cc = 0u;
    h->wait_got_cs = 0u;
    h->wait_status = 0xFFu;
    h->wait_opcode = opcode;
    h->wait_resp_len = 0u;

    int rc = uhci_hci_send_cmd(h->uhci, cmd, (uint16_t)(3u + plen));
    if (rc < 0) {
        h->wait_active = 0u;
        return rc;
    }

    uint32_t t0 = g_os->ticks_ms();
    uint32_t spins = 0u;
    while (1) {
        hci_pump_intr(h);
        if (expect_status_only ? (h->wait_got_cs || h->wait_got_cc) : h->wait_got_cc) {
            break;
        }
        if ((g_os->ticks_ms() - t0) >= timeout_ms) {
            h->wait_active = 0u;
            return -2; /* timeout */
        }
        spins++;
        if (spins > 64u) {
            g_os->sleep_ms(10);
        }
    }

    h->wait_active = 0u;
    if (resp_len) *resp_len = h->wait_resp_len;
    if (resp_out && h->wait_resp_len > 0u) {
        memcpy(resp_out, h->wait_resp, h->wait_resp_len);
    }
    return (int)h->wait_status;
}

int hci_init_radio(HciState *h, UhciState *u, UhciLogFn log_fn, void *log_user) {
    memset(h, 0, sizeof(*h));
    h->uhci = u;
    h->log_fn = log_fn;
    h->log_user = log_user;

    uint8_t resp[64];
    uint8_t rlen = 0u;

    /* 1. HCI_Reset (retry once on timeout) */
    int st = hci_cmd_sync(h, 0x0C03u, NULL, 0u, resp, &rlen, 1000u, 0);
    if (st < 0) {
        g_os->sleep_ms(50);
        st = hci_cmd_sync(h, 0x0C03u, NULL, 0u, resp, &rlen, 1000u, 0);
    }
    if (st != 0) {
        hlog(h, "HCI_Reset failed (rc=%d)", st);
        return -1;
    }

    /* 2. Read_Local_Version_Information (0x1001) */
    st = hci_cmd_sync(h, 0x1001u, NULL, 0u, resp, &rlen, 600u, 0);
    if (st == 0 && rlen >= 9u) {
        h->hci_ver    = resp[1];
        h->hci_rev    = rd_le16(resp + 2);
        h->lmp_ver    = resp[4];
        h->mfg        = rd_le16(resp + 5);
        h->lmp_subver = rd_le16(resp + 7);
        hlog(h, "HCI: %s (LMP %u sub=%04X) mfg=%s (0x%04X)",
             hci_bt_ver_str(h->lmp_ver), h->lmp_ver, h->lmp_subver,
             hci_mfg_str(h->mfg), h->mfg);
    } else {
        hlog(h, "Read_Local_Version failed (rc=%d len=%u)", st, rlen);
    }

    /* 3. Read_BD_ADDR (0x1009) */
    st = hci_cmd_sync(h, 0x1009u, NULL, 0u, resp, &rlen, 600u, 0);
    if (st == 0 && rlen >= 7u) {
        memcpy(h->bd_addr, resp + 1, 6);
        char mac[20];
        hci_format_bdaddr(h->bd_addr, mac, sizeof(mac));
        hlog(h, "Local BD_ADDR: %s", mac);
    }

    /* 4. Read_Local_Supported_Features (0x1003) */
    st = hci_cmd_sync(h, 0x1003u, NULL, 0u, resp, &rlen, 600u, 0);
    if (st == 0 && rlen >= 9u) {
        h->has_edr_2m = (uint8_t)((resp[4] & (1u << 1)) ? 1u : 0u);
        h->has_edr_3m = (uint8_t)((resp[4] & (1u << 2)) ? 1u : 0u);
        h->has_eir    = (uint8_t)((resp[7] & (1u << 0)) ? 1u : 0u);
        h->has_ssp    = (uint8_t)((resp[7] & (1u << 3)) ? 1u : 0u);
        hlog(h, "Features: EDR2M=%c EDR3M=%c EIR=%c SSP=%c",
             h->has_edr_2m ? 'Y' : 'N', h->has_edr_3m ? 'Y' : 'N',
             h->has_eir ? 'Y' : 'N', h->has_ssp ? 'Y' : 'N');
    }

    /* 5. Read_Buffer_Size (0x1005) */
    st = hci_cmd_sync(h, 0x1005u, NULL, 0u, resp, &rlen, 600u, 0);
    if (st == 0 && rlen >= 8u) {
        h->acl_mtu  = rd_le16(resp + 1);
        h->sco_mtu  = resp[3];
        h->acl_pkts = rd_le16(resp + 4);
        h->sco_pkts = resp[6];
        hlog(h, "Buffers: ACL %ux%u, SCO %ux%u",
             h->acl_mtu, h->acl_pkts, h->sco_mtu, h->sco_pkts);
    }

    /* 6. Set_Event_Mask (0x0C01) - safe Classic mask w/ fallback */
    static const uint8_t mask1[8] = { 0xFF, 0xFF, 0xFB, 0xFF, 0x07, 0xF8, 0xBF, 0x3D };
    static const uint8_t mask2[8] = { 0xFF, 0xFF, 0xFF, 0xFF, 0x1F, 0xF8, 0x00, 0x00 };
    st = hci_cmd_sync(h, 0x0C01u, mask1, 8u, resp, &rlen, 600u, 0);
    if (st != 0) {
        (void)hci_cmd_sync(h, 0x0C01u, mask2, 8u, resp, &rlen, 600u, 0);
    }

    /* 7. Write_Inquiry_Mode (0x0C45): try EIR (2) -> RSSI (1) -> Standard (0) */
    uint8_t im = 2u;
    if (hci_cmd_sync(h, 0x0C45u, &im, 1u, resp, &rlen, 600u, 0) == 0) {
        h->inquiry_mode = 2u;
    } else {
        im = 1u;
        if (hci_cmd_sync(h, 0x0C45u, &im, 1u, resp, &rlen, 600u, 0) == 0) {
            h->inquiry_mode = 1u;
        } else {
            im = 0u;
            (void)hci_cmd_sync(h, 0x0C45u, &im, 1u, resp, &rlen, 600u, 0);
            h->inquiry_mode = 0u;
        }
    }

    /* 8. Write_Simple_Pairing_Mode (0x0C56): enable SSP if supported */
    uint8_t ssp = 1u;
    if (hci_cmd_sync(h, 0x0C56u, &ssp, 1u, resp, &rlen, 600u, 0) == 0) {
        h->ssp_enabled = 1u;
    } else {
        h->ssp_enabled = 0u;
    }

    h->ready = 1u;
    hlog(h, "Radio ready (InquiryMode=%u, SSP=%s)",
         h->inquiry_mode, h->ssp_enabled ? "ON" : "OFF");
    return 0;
}

int hci_start_scan(HciState *h) {
    if (!h || !h->ready) return -1;
    h->dev_count = 0;
    h->rnr_active = 0u;
    h->scanning = 1u;
    h->scan_start_ms = g_os->ticks_ms();

    /* GIAC LAP = 0x9E8B33, length = 6 (~7.68s), num_responses = 0 (unlimited) */
    uint8_t params[5] = { 0x33u, 0x8Bu, 0x9Eu, 0x06u, 0x00u };
    uint8_t resp[16];
    uint8_t rlen = 0u;
    int st = hci_cmd_sync(h, 0x0401u, params, 5u, resp, &rlen, 800u, 1);
    if (st != 0) {
        h->scanning = 0u;
        hlog(h, "HCI_Inquiry start failed (rc=%d)", st);
        return -1;
    }
    hlog(h, "Scanning Bluetooth Classic (GIAC, ~8s)...");
    return 0;
}

int hci_stop_scan(HciState *h) {
    if (!h || !h->scanning) return 0;
    h->scanning = 0u;
    uint8_t resp[16];
    uint8_t rlen = 0u;
    (void)hci_cmd_sync(h, 0x0402u, NULL, 0u, resp, &rlen, 600u, 0);
    hlog(h, "Inquiry cancelled.");
    return 0;
}
