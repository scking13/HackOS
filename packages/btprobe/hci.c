/*
 * HackOS 95 - BT Probe 95: Bluetooth Classic HCI Layer (v0.3.0)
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

static void wr_le16(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)(v >> 8);
}

void hci_format_bdaddr(const uint8_t bd[6], char *out, size_t max_len) {
    snprintf(out, max_len, "%02X:%02X:%02X:%02X:%02X:%02X",
             bd[5], bd[4], bd[3], bd[2], bd[1], bd[0]);
}

const char *hci_conn_state_str(uint8_t st) {
    switch (st) {
        case HCI_CONN_IDLE:     return "Idle";
        case HCI_CONN_CREATING: return "Connecting";
        case HCI_CONN_AUTH:     return "Pairing";
        case HCI_CONN_ENCRYPT:  return "Encrypting";
        case HCI_CONN_READY:    return "Connected";
        default:                return "?";
    }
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
    if (svc & (1u << 5)) return 1;
    if (svc & (1u << 8)) return 1;
    return 0;
}

static int hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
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
    for (int k = 0; k < h->key_count; k++) {
        if (h->keys[k].used && memcmp(h->keys[k].bd_addr, bd, 6) == 0) {
            d->bonded = 1u;
            break;
        }
    }
    return d;
}

static BtLinkKey *find_key(HciState *h, const uint8_t bd[6]) {
    for (int i = 0; i < BT_MAX_KEYS; i++) {
        if (h->keys[i].used && memcmp(h->keys[i].bd_addr, bd, 6) == 0) {
            return &h->keys[i];
        }
    }
    return NULL;
}

static void save_keys_to_fs(HciState *h) {
    if (!g_os || !g_os->fs_write) return;
    char buf[1024];
    size_t pos = 0;
    for (int i = 0; i < BT_MAX_KEYS && pos + 112 < sizeof(buf); i++) {
        const BtLinkKey *lk = &h->keys[i];
        if (!lk->used) continue;
        char mac[20], khex[33];
        hci_format_bdaddr(lk->bd_addr, mac, sizeof(mac));
        for (int b = 0; b < 16; b++) {
            snprintf(khex + b * 2, 3, "%02X", lk->key[b]);
        }
        khex[32] = '\0';
        pos += (size_t)snprintf(buf + pos, sizeof(buf) - pos, "%s %s %s\n",
                                mac, khex, lk->name[0] ? lk->name : "Speaker");
    }
    (void)g_os->fs_write("bt_keys.cfg", buf, (uint32_t)pos);
}

static void store_key(HciState *h, const uint8_t bd[6], const uint8_t key[16], const char *name) {
    BtLinkKey *lk = find_key(h, bd);
    if (!lk) {
        for (int i = 0; i < BT_MAX_KEYS; i++) {
            if (!h->keys[i].used) {
                lk = &h->keys[i];
                if (i + 1 > h->key_count) h->key_count = i + 1;
                break;
            }
        }
        if (!lk) lk = &h->keys[0];
    }
    lk->used = 1u;
    memcpy(lk->bd_addr, bd, 6);
    memcpy(lk->key, key, 16);
    if (name && name[0]) {
        strncpy(lk->name, name, sizeof(lk->name) - 1u);
        lk->name[sizeof(lk->name) - 1u] = '\0';
    }
    BtDevice *d = find_or_add_dev(h, bd);
    if (d) d->bonded = 1u;
    save_keys_to_fs(h);
}

static void delete_key(HciState *h, const uint8_t bd[6]) {
    BtLinkKey *lk = find_key(h, bd);
    if (!lk) return;
    memset(lk, 0, sizeof(*lk));
    for (int i = 0; i < h->dev_count; i++) {
        if (memcmp(h->devs[i].bd_addr, bd, 6) == 0) {
            h->devs[i].bonded = 0u;
        }
    }
    save_keys_to_fs(h);
}

static void load_keys_from_fs(HciState *h) {
    if (!g_os || !g_os->fs_read) return;
    char buf[1024];
    int n = g_os->fs_read("bt_keys.cfg", buf, sizeof(buf) - 1u);
    if (n <= 0) return;
    buf[n] = '\0';

    char *p = buf;
    while (*p && h->key_count < BT_MAX_KEYS) {
        char *eol = p;
        while (*eol && *eol != '\n' && *eol != '\r') eol++;
        char saved = *eol;
        *eol = '\0';

        /* Format: AA:BB:CC:DD:EE:FF <32-hex key> <name> */
        if (strlen(p) >= 50 && p[2] == ':' && p[17] == ' ') {
            uint8_t bd[6], key[16];
            int ok = 1;
            for (int i = 0; i < 6; i++) {
                int hi = hex_val(p[i * 3]);
                int lo = hex_val(p[i * 3 + 1]);
                if (hi < 0 || lo < 0) { ok = 0; break; }
                bd[5 - i] = (uint8_t)((hi << 4) | lo);
            }
            for (int i = 0; i < 16 && ok; i++) {
                int hi = hex_val(p[18 + i * 2]);
                int lo = hex_val(p[18 + i * 2 + 1]);
                if (hi < 0 || lo < 0) { ok = 0; break; }
                key[i] = (uint8_t)((hi << 4) | lo);
            }
            if (ok) {
                BtLinkKey *lk = &h->keys[h->key_count++];
                lk->used = 1u;
                memcpy(lk->bd_addr, bd, 6);
                memcpy(lk->key, key, 16);
                const char *nm = (strlen(p) > 51) ? (p + 51) : "Speaker";
                strncpy(lk->name, nm, sizeof(lk->name) - 1u);
                lk->name[sizeof(lk->name) - 1u] = '\0';
                /* Seed bonded speaker into device list for 1-click reconnect */
                BtDevice *d = find_or_add_dev(h, bd);
                if (d) {
                    d->bonded = 1u;
                    d->is_audio = 1u;
                    d->has_a2dp_uuid = 1u;
                    d->psrm = 1u;
                    if (!d->name[0] && lk->name[0]) {
                        strncpy(d->name, lk->name, sizeof(d->name) - 1u);
                        d->name[sizeof(d->name) - 1u] = '\0';
                    }
                }
            }
        }
        if (!saved) break;
        p = eol + 1;
        while (*p == '\n' || *p == '\r') p++;
    }
    if (h->key_count > 0) {
        hlog(h, "Loaded %d bonded device(s) from bt_keys.cfg", h->key_count);
    }
}

/* Non-reentrant raw HCI command sender (safe inside dispatch_hci_event) */
static int hci_send_cmd_raw(HciState *h, uint16_t opcode, const uint8_t *params, uint8_t plen) {
    uint8_t cmd[260];
    if (!h || !h->uhci) return -1;
    cmd[0] = (uint8_t)(opcode & 0xFFu);
    cmd[1] = (uint8_t)(opcode >> 8);
    cmd[2] = plen;
    if (plen > 0u && params) memcpy(cmd + 3, params, plen);
    return uhci_hci_send_cmd(h->uhci, cmd, (uint16_t)(3u + plen));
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
            size_t cp = (vlen < sizeof(d->name) - 1u) ? vlen : (sizeof(d->name) - 1u);
            if (type == 0x09u || d->name[0] == '\0') {
                memcpy(d->name, val, cp);
                d->name[cp] = '\0';
            }
        } else if (type == 0x02u || type == 0x03u) {
            for (uint8_t i = 0; (uint8_t)(i + 1u) < vlen; i = (uint8_t)(i + 2u)) {
                uint16_t uuid = rd_le16(val + i);
                if (uuid == 0x110Bu) {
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
            hlog(h, "Inquiry complete: %d device(s)", h->dev_count);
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
        case 0x03u: { /* Connection Complete */
            if (plen < 11u) return;
            uint8_t status = p[0];
            uint16_t handle = (uint16_t)(rd_le16(p + 1) & 0x0FFFu);
            if (status != 0x00u) {
                hlog(h, "Connect failed (status=0x%02X)", status);
                h->conn_state = HCI_CONN_IDLE;
                h->conn_handle = 0u;
                if (h->link_cb) h->link_cb(h->link_user, 0, status);
                return;
            }
            h->conn_handle = handle;
            memcpy(h->peer_bd, p + 3, 6);
            h->conn_encrypted = 0u;
            h->auth_retried = 0u;
            h->acl_credits = h->acl_pkts ? h->acl_pkts : 4u;
            h->conn_state = HCI_CONN_AUTH;
            hlog(h, "ACL connected handle=0x%04X -> auth...", handle);
            uint8_t ap[2];
            wr_le16(ap, handle);
            (void)hci_send_cmd_raw(h, 0x0411u, ap, 2u); /* Authentication_Requested */
            break;
        }
        case 0x17u: { /* Link Key Request */
            if (plen < 6u) return;
            const uint8_t *bd = p;
            BtLinkKey *lk = find_key(h, bd);
            if (lk) {
                uint8_t rp[22];
                memcpy(rp, bd, 6);
                memcpy(rp + 6, lk->key, 16);
                hlog(h, "Replying with bonded link key");
                (void)hci_send_cmd_raw(h, 0x040Bu, rp, 22u);
            } else {
                hlog(h, "No stored key -> SSP pairing");
                (void)hci_send_cmd_raw(h, 0x040Cu, bd, 6u);
            }
            break;
        }
        case 0x31u: { /* IO Capability Request */
            if (plen < 6u) return;
            /* NoInputNoOutput (0x03), OOB=0, AuthReq=0x04 (General Bonding, No MITM) */
            uint8_t rp[9];
            memcpy(rp, p, 6);
            rp[6] = 0x03u;
            rp[7] = 0x00u;
            rp[8] = 0x04u;
            (void)hci_send_cmd_raw(h, 0x042Bu, rp, 9u);
            break;
        }
        case 0x33u: { /* User Confirmation Request ("Just Works") */
            if (plen < 6u) return;
            hlog(h, "SSP Just Works confirm -> accept");
            (void)hci_send_cmd_raw(h, 0x042Cu, p, 6u);
            break;
        }
        case 0x16u: { /* Legacy PIN Code Request -> fallback "0000" */
            if (plen < 6u) return;
            uint8_t rp[23];
            memset(rp, 0, sizeof(rp));
            memcpy(rp, p, 6);
            rp[6] = 4u;
            rp[7] = '0'; rp[8] = '0'; rp[9] = '0'; rp[10] = '0';
            hlog(h, "Legacy PIN req -> sending 0000");
            (void)hci_send_cmd_raw(h, 0x040Du, rp, 23u);
            break;
        }
        case 0x18u: { /* Link Key Notification */
            if (plen < 22u) return;
            store_key(h, p, p + 6, h->peer_name);
            hlog(h, "Bonded link key saved to bt_keys.cfg");
            break;
        }
        case 0x06u: { /* Authentication Complete */
            if (plen < 3u) return;
            uint8_t status = p[0];
            uint16_t handle = (uint16_t)(rd_le16(p + 1) & 0x0FFFu);
            if (status == 0x00u) {
                h->conn_state = HCI_CONN_ENCRYPT;
                uint8_t ep[3];
                wr_le16(ep, handle);
                ep[2] = 0x01u;
                (void)hci_send_cmd_raw(h, 0x0413u, ep, 3u); /* Set_Conn_Encryption */
            } else if ((status == 0x05u || status == 0x06u) && !h->auth_retried) {
                h->auth_retried = 1u;
                delete_key(h, h->peer_bd);
                hlog(h, "Stale key (0x%02X) cleared, retrying auth", status);
                uint8_t ap[2];
                wr_le16(ap, handle);
                (void)hci_send_cmd_raw(h, 0x0411u, ap, 2u);
            } else {
                hlog(h, "Auth failed (status=0x%02X)", status);
                uint8_t dp[3];
                wr_le16(dp, handle);
                dp[2] = 0x13u;
                (void)hci_send_cmd_raw(h, 0x0406u, dp, 3u);
            }
            break;
        }
        case 0x08u: { /* Encryption Change */
            if (plen < 4u) return;
            uint8_t status = p[0];
            uint8_t enc = p[3];
            if (status == 0x00u && enc != 0u) {
                h->conn_encrypted = 1u;
                h->conn_state = HCI_CONN_READY;
                hlog(h, "Link encrypted & READY!");
                if (h->link_cb) h->link_cb(h->link_user, 1, 0u);
            } else {
                hlog(h, "Encryption failed (st=0x%02X enc=%u)", status, enc);
            }
            break;
        }
        case 0x13u: { /* Number of Completed Packets */
            if (plen < 1u) return;
            uint8_t n = p[0];
            for (uint8_t i = 0; i < n; i++) {
                uint16_t off = (uint16_t)(1u + i * 4u);
                if (off + 4u > plen) break;
                uint16_t hnd = rd_le16(p + off);
                uint16_t cnt = rd_le16(p + off + 2);
                if (hnd == h->conn_handle) {
                    h->acl_credits = (uint16_t)(h->acl_credits + cnt);
                    if (h->acl_credits > h->acl_pkts && h->acl_pkts > 0u) {
                        h->acl_credits = h->acl_pkts;
                    }
                }
            }
            break;
        }
        case 0x05u: { /* Disconnection Complete */
            if (plen < 4u) return;
            uint8_t reason = p[3];
            hlog(h, "Disconnected (reason=0x%02X)", reason);
            h->conn_state = HCI_CONN_IDLE;
            h->conn_handle = 0u;
            h->conn_encrypted = 0u;
            h->acl_rx_len = 0u;
            if (h->link_cb) h->link_cb(h->link_user, 0, reason);
            break;
        }
        default:
            break;
    }
}

static void hci_pump_intr(HciState *h) {
    if (!h || !h->uhci) return;
    uint8_t pkt[64];
    for (int guard = 0; guard < 24; guard++) {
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

static void hci_pump_acl(HciState *h) {
    if (!h || !h->uhci) return;
    uint8_t pkt[128];
    for (int guard = 0; guard < 16; guard++) {
        int n = uhci_hci_poll_acl(h->uhci, pkt, sizeof(pkt));
        if (n <= 0) break;

        uint16_t space = (uint16_t)(sizeof(h->acl_rx_buf) - h->acl_rx_len);
        uint16_t cp = ((uint16_t)n < space) ? (uint16_t)n : space;
        if (cp > 0u) {
            memcpy(h->acl_rx_buf + h->acl_rx_len, pkt, cp);
            h->acl_rx_len = (uint16_t)(h->acl_rx_len + cp);
        }

        while (h->acl_rx_len >= 4u) {
            uint16_t hraw = rd_le16(h->acl_rx_buf);
            uint16_t dlen = rd_le16(h->acl_rx_buf + 2);
            uint16_t total = (uint16_t)(4u + dlen);
            if (total > sizeof(h->acl_rx_buf)) {
                h->acl_rx_len = 0u;
                break;
            }
            if (h->acl_rx_len < total) break;
            if (h->acl_cb) {
                h->acl_cb(h->acl_user, (uint16_t)(hraw & 0x0FFFu),
                          (uint8_t)((hraw >> 12) & 0x03u),
                          h->acl_rx_buf + 4, dlen);
            }
            uint16_t rem = (uint16_t)(h->acl_rx_len - total);
            if (rem > 0u) {
                memmove(h->acl_rx_buf, h->acl_rx_buf + total, rem);
            }
            h->acl_rx_len = rem;
        }
    }
}

static void hci_start_next_rnr(HciState *h) {
    if (h->scanning || h->rnr_active || h->conn_state != HCI_CONN_IDLE || !h->ready) return;
    for (int i = 0; i < h->dev_count; i++) {
        BtDevice *d = &h->devs[i];
        if (d->name[0] == '\0' && !d->name_tried) {
            d->name_tried = 1u;
            uint8_t params[10];
            memcpy(params, d->bd_addr, 6);
            params[6] = d->psrm;
            params[7] = 0x00u;
            wr_le16(params + 8, d->clk_off);
            if (hci_send_cmd_raw(h, 0x0419u, params, 10u) >= 0) {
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
    hci_pump_acl(h);

    uint32_t now = g_os->ticks_ms();
    if (h->scanning && (now - h->scan_start_ms) >= 12000u) {
        h->scanning = 0u;
        hlog(h, "Inquiry timed out (12s) - %d device(s)", h->dev_count);
    }
    if (h->rnr_active && (now - h->rnr_start_ms) >= 4000u) {
        h->rnr_active = 0u;
    }
    if (!h->scanning && !h->rnr_active && h->conn_state == HCI_CONN_IDLE) {
        hci_start_next_rnr(h);
    }
}

static int hci_cmd_sync(HciState *h, uint16_t opcode, const uint8_t *params, uint8_t plen,
                        uint8_t *resp_out, uint8_t *resp_len, uint32_t timeout_ms,
                        int expect_status_only) {
    uint8_t cmd[260];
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
            return -2;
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

void hci_set_callbacks(HciState *h, HciAclRxFn acl_cb, void *acl_user,
                       HciLinkFn link_cb, void *link_user) {
    if (!h) return;
    h->acl_cb = acl_cb;
    h->acl_user = acl_user;
    h->link_cb = link_cb;
    h->link_user = link_user;
}

int hci_init_radio(HciState *h, UhciState *u, UhciLogFn log_fn, void *log_user) {
    HciAclRxFn saved_acl = h->acl_cb;
    void *saved_acl_u = h->acl_user;
    HciLinkFn saved_link = h->link_cb;
    void *saved_link_u = h->link_user;

    memset(h, 0, sizeof(*h));
    h->uhci = u;
    h->log_fn = log_fn;
    h->log_user = log_user;
    h->acl_cb = saved_acl;
    h->acl_user = saved_acl_u;
    h->link_cb = saved_link;
    h->link_user = saved_link_u;

    uint8_t resp[64];
    uint8_t rlen = 0u;

    /* 1. HCI_Reset */
    int st = hci_cmd_sync(h, 0x0C03u, NULL, 0u, resp, &rlen, 1000u, 0);
    if (st < 0) {
        g_os->sleep_ms(50);
        st = hci_cmd_sync(h, 0x0C03u, NULL, 0u, resp, &rlen, 1000u, 0);
    }
    if (st != 0) {
        hlog(h, "HCI_Reset failed (rc=%d)", st);
        return -1;
    }

    /* 2. Read_Local_Version_Information */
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
    }

    /* 3. Read_BD_ADDR */
    st = hci_cmd_sync(h, 0x1009u, NULL, 0u, resp, &rlen, 600u, 0);
    if (st == 0 && rlen >= 7u) {
        memcpy(h->bd_addr, resp + 1, 6);
        char mac[20];
        hci_format_bdaddr(h->bd_addr, mac, sizeof(mac));
        hlog(h, "Local BD_ADDR: %s", mac);
    }

    /* 4. Read_Local_Supported_Features */
    st = hci_cmd_sync(h, 0x1003u, NULL, 0u, resp, &rlen, 600u, 0);
    if (st == 0 && rlen >= 9u) {
        h->has_edr_2m = (uint8_t)((resp[4] & (1u << 1)) ? 1u : 0u);
        h->has_edr_3m = (uint8_t)((resp[4] & (1u << 2)) ? 1u : 0u);
        h->has_eir    = (uint8_t)((resp[7] & (1u << 0)) ? 1u : 0u);
        h->has_ssp    = (uint8_t)((resp[7] & (1u << 3)) ? 1u : 0u);
    }

    /* 5. Read_Buffer_Size */
    st = hci_cmd_sync(h, 0x1005u, NULL, 0u, resp, &rlen, 600u, 0);
    if (st == 0 && rlen >= 8u) {
        h->acl_mtu     = rd_le16(resp + 1);
        h->sco_mtu     = resp[3];
        h->acl_pkts    = rd_le16(resp + 4);
        h->sco_pkts    = resp[6];
        h->acl_credits = h->acl_pkts;
    }

    /* 6. Set_Event_Mask */
    static const uint8_t mask1[8] = { 0xFF, 0xFF, 0xFB, 0xFF, 0x07, 0xF8, 0xBF, 0x3D };
    static const uint8_t mask2[8] = { 0xFF, 0xFF, 0xFF, 0xFF, 0x1F, 0xF8, 0x00, 0x00 };
    if (hci_cmd_sync(h, 0x0C01u, mask1, 8u, resp, &rlen, 600u, 0) != 0) {
        (void)hci_cmd_sync(h, 0x0C01u, mask2, 8u, resp, &rlen, 600u, 0);
    }

    /* 7. Write_Inquiry_Mode (EIR -> RSSI -> Standard) */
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

    /* 8. Write_Simple_Pairing_Mode */
    uint8_t ssp = 1u;
    h->ssp_enabled = (uint8_t)(hci_cmd_sync(h, 0x0C56u, &ssp, 1u, resp, &rlen, 600u, 0) == 0);

    /* 9. Write_Class_Of_Device (Laptop Computer) & Write_Local_Name (non-fatal) */
    uint8_t cod[3] = { 0x0Cu, 0x01u, 0x00u };
    (void)hci_cmd_sync(h, 0x0C24u, cod, 3u, resp, &rlen, 400u, 0);
    uint8_t name_buf[248];
    memset(name_buf, 0, sizeof(name_buf));
    memcpy(name_buf, "HackOS X41", 10);
    (void)hci_cmd_sync(h, 0x0C13u, name_buf, 248u, resp, &rlen, 500u, 0);

    /* 10. Load bonded speakers from HackFS bt_keys.cfg */
    load_keys_from_fs(h);

    h->ready = 1u;
    hlog(h, "Radio ready (IM=%u SSP=%s ACL=%ux%u)",
         h->inquiry_mode, h->ssp_enabled ? "ON" : "OFF", h->acl_mtu, h->acl_pkts);
    return 0;
}

int hci_start_scan(HciState *h) {
    if (!h || !h->ready) return -1;
    h->rnr_active = 0u;
    h->scanning = 1u;
    h->scan_start_ms = g_os->ticks_ms();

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

int hci_connect_device(HciState *h, int dev_idx) {
    if (!h || !h->ready || dev_idx < 0 || dev_idx >= h->dev_count) return -1;
    if (h->conn_state != HCI_CONN_IDLE) return -1;
    if (h->scanning) {
        (void)hci_stop_scan(h);
    }
    h->rnr_active = 0u;

    const BtDevice *d = &h->devs[dev_idx];
    memcpy(h->peer_bd, d->bd_addr, 6);
    strncpy(h->peer_name, d->name[0] ? d->name : "Speaker", sizeof(h->peer_name) - 1u);
    h->peer_name[sizeof(h->peer_name) - 1u] = '\0';

    uint8_t p[13];
    memcpy(p, d->bd_addr, 6);
    wr_le16(p + 6, 0xCC18u); /* all BR + EDR 2M/3M packets */
    p[8] = d->psrm;
    p[9] = 0x00u;
    wr_le16(p + 10, (uint16_t)(d->clk_off | 0x8000u));
    p[12] = 0x01u; /* Allow role switch */

    h->conn_state = HCI_CONN_CREATING;
    char mac[20];
    hci_format_bdaddr(d->bd_addr, mac, sizeof(mac));
    hlog(h, "Connecting to %s (%s)...", h->peer_name, mac);

    uint8_t resp[16];
    uint8_t rlen = 0u;
    int st = hci_cmd_sync(h, 0x0405u, p, 13u, resp, &rlen, 1000u, 1);
    if (st != 0) {
        h->conn_state = HCI_CONN_IDLE;
        hlog(h, "Create_Connection failed (rc=%d)", st);
        return -1;
    }
    return 0;
}

int hci_disconnect(HciState *h) {
    if (!h || h->conn_state == HCI_CONN_IDLE || h->conn_handle == 0u) return 0;
    uint8_t p[3];
    wr_le16(p, h->conn_handle);
    p[2] = 0x13u; /* Remote User Terminated */
    uint8_t resp[16];
    uint8_t rlen = 0u;
    (void)hci_cmd_sync(h, 0x0406u, p, 3u, resp, &rlen, 800u, 1);
    return 0;
}

int hci_send_acl(HciState *h, uint16_t handle, uint8_t pb,
                 const uint8_t *payload, uint16_t len) {
    if (!h || !h->uhci || !payload || len == 0u) return -1;
    uint16_t mtu = h->acl_mtu ? h->acl_mtu : 339u;
    if (mtu > 672u) mtu = 672u;

    uint16_t off = 0u;
    uint8_t cur_pb = pb;
    while (off < len) {
        if (h->acl_credits == 0u) {
            hci_pump_intr(h);
            if (h->acl_credits == 0u) return -2; /* no controller buffer credits */
        }
        uint16_t chunk = (uint16_t)(len - off);
        if (chunk > mtu) chunk = mtu;

        uint8_t pkt[680];
        uint16_t hdr = (uint16_t)((handle & 0x0FFFu) | ((uint16_t)(cur_pb & 3u) << 12));
        wr_le16(pkt, hdr);
        wr_le16(pkt + 2, chunk);
        memcpy(pkt + 4, payload + off, chunk);

        int rc = uhci_hci_send_acl(h->uhci, pkt, (uint16_t)(4u + chunk));
        if (rc < 0) return rc;
        h->acl_credits--;
        off = (uint16_t)(off + chunk);
        cur_pb = 1u; /* continuation fragment */
    }
    return (int)off;
}
