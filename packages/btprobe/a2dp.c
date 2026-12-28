/*
 * HackOS 95 - BT Probe 95: L2CAP + AVDTP 1.3 A2DP Source & Google libsbc Streamer
 */
#include "hacklibc.h"
#include "a2dp.h"

#define L2CAP_CID_SIG       0x0001u
#define L2CAP_LOCAL_SIG     0x0040u
#define L2CAP_LOCAL_MEDIA   0x0041u
#define L2CAP_PSM_AVDTP     0x0019u

static void alog(A2dpState *a, const char *fmt, ...) {
    if (!a || !a->log_fn) return;
    char buf[160];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    a->log_fn(a->log_user, buf);
}

static uint16_t rd16le(const uint8_t *p) { return (uint16_t)(p[0] | ((uint16_t)p[1] << 8)); }
static void wr16le(uint8_t *p, uint16_t v) { p[0] = (uint8_t)(v & 0xFFu); p[1] = (uint8_t)(v >> 8); }
static void wr16be(uint8_t *p, uint16_t v) { p[0] = (uint8_t)(v >> 8); p[1] = (uint8_t)(v & 0xFFu); }
static void wr32be(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)((v >> 16) & 0xFFu);
    p[2] = (uint8_t)((v >> 8) & 0xFFu);
    p[3] = (uint8_t)(v & 0xFFu);
}

/* Quarter-wave mirrored 256-entry integer sine LUT (-32767..32767, zero FPU) */
static const int16_t k_sin_q64[65] = {
        0,   804,  1608,  2410,  3212,  4011,  4808,  5602,
     6393,  7179,  7962,  8739,  9512, 10278, 11039, 11793,
    12539, 13279, 14010, 14732, 15446, 16151, 16846, 17530,
    18204, 18868, 19519, 20159, 20787, 21403, 22005, 22594,
    23170, 23731, 24279, 24811, 25329, 25832, 26319, 26790,
    27245, 27683, 28105, 28510, 28898, 29268, 29621, 29956,
    30273, 30571, 30852, 31113, 31356, 31580, 31785, 31971,
    32137, 32285, 32412, 32521, 32609, 32678, 32728, 32757,
    32767
};

static int16_t sin_lut256(uint8_t idx) {
    if (idx < 64u)  return k_sin_q64[idx];
    if (idx < 128u) return k_sin_q64[128u - idx];
    if (idx < 192u) return (int16_t)(-k_sin_q64[idx - 128u]);
    return (int16_t)(-k_sin_q64[256u - idx]);
}

const char *a2dp_state_str(uint8_t st) {
    switch (st) {
        case A2DP_IDLE:        return "Idle";
        case A2DP_L2_SIG:      return "L2CAP Sig";
        case A2DP_AV_DISCOVER: return "AVDTP Disc";
        case A2DP_AV_GET_CAPS: return "AVDTP Caps";
        case A2DP_AV_SET_CFG:  return "AVDTP Cfg";
        case A2DP_AV_OPEN:     return "AVDTP Open";
        case A2DP_L2_MEDIA:    return "L2CAP Media";
        case A2DP_AV_START:    return "AVDTP Start";
        case A2DP_STREAMING:   return "LIVE";
        case A2DP_ERROR:       return "Error";
        default:               return "?";
    }
}

static int l2cap_send(A2dpState *a, uint16_t dcid, const uint8_t *data, uint16_t len) {
    if (!a->hci || a->hci->conn_state != HCI_CONN_READY) return -1;
    uint8_t buf[700];
    if (4u + len > sizeof(buf)) return -1;
    wr16le(buf, len);
    wr16le(buf + 2, dcid);
    if (len > 0u && data) memcpy(buf + 4, data, len);
    return hci_send_acl(a->hci, a->hci->conn_handle, 2u, buf, (uint16_t)(4u + len));
}

static void l2cap_send_conn_req(A2dpState *a, uint16_t psm, uint16_t scid) {
    uint8_t p[8];
    p[0] = 0x02u; /* Connection Request */
    p[1] = ++a->sig_id;
    wr16le(p + 2, 4u);
    wr16le(p + 4, psm);
    wr16le(p + 6, scid);
    (void)l2cap_send(a, L2CAP_CID_SIG, p, 8u);
}

static void l2cap_send_cfg_req(A2dpState *a, uint16_t dcid) {
    uint8_t p[12];
    p[0] = 0x04u; /* Configuration Request */
    p[1] = ++a->sig_id;
    wr16le(p + 2, 8u);
    wr16le(p + 4, dcid);
    wr16le(p + 6, 0u);
    p[8] = 0x01u; p[9] = 0x02u; /* MTU option */
    wr16le(p + 10, 672u);
    (void)l2cap_send(a, L2CAP_CID_SIG, p, 12u);
}

static void avdtp_send_cmd(A2dpState *a, uint8_t sig_id, const uint8_t *params, uint16_t plen) {
    uint8_t p[32];
    if (2u + plen > sizeof(p)) return;
    a->av_label = (uint8_t)((a->av_label + 1u) & 0x0Fu);
    p[0] = (uint8_t)((a->av_label << 4) | 0x00u); /* Single, Command */
    p[1] = (uint8_t)(sig_id & 0x3Fu);
    if (plen > 0u && params) memcpy(p + 2, params, plen);
    (void)l2cap_send(a, a->sig_rcid, p, (uint16_t)(2u + plen));
}

static void check_sig_configured(A2dpState *a) {
    if (a->state == A2DP_L2_SIG && a->sig_cfg_local_done && a->sig_cfg_rem_done) {
        a->state = A2DP_AV_DISCOVER;
        alog(a, "AVDTP: Discovering remote SEPs...");
        avdtp_send_cmd(a, 0x01u, NULL, 0u); /* DISCOVER */
    }
}

static void check_media_configured(A2dpState *a) {
    if (a->state == A2DP_L2_MEDIA && a->media_cfg_local_done && a->media_cfg_rem_done) {
        a->state = A2DP_AV_START;
        uint8_t p[1] = { (uint8_t)(a->remote_seid << 2) };
        alog(a, "AVDTP: Starting stream (SEID %u)...", a->remote_seid);
        avdtp_send_cmd(a, 0x07u, p, 1u); /* START */
    }
}

static void handle_l2cap_sig(A2dpState *a, const uint8_t *p, uint16_t len) {
    uint16_t off = 0u;
    while (off + 4u <= len) {
        uint8_t code = p[off];
        uint8_t id   = p[off + 1];
        uint16_t clen = rd16le(p + off + 2);
        const uint8_t *cp = p + off + 4;
        if (off + 4u + clen > len) break;

        if (code == 0x0Au && clen >= 2u) { /* Info Request */
            uint16_t itype = rd16le(cp);
            if (itype == 0x0002u) { /* Extended Features */
                uint8_t r[12] = { 0x0Bu, id, 8u, 0u, 0x02u, 0x00u, 0x00u, 0x00u, 0, 0, 0, 0 };
                (void)l2cap_send(a, L2CAP_CID_SIG, r, 12u);
            } else if (itype == 0x0003u) { /* Fixed Channels */
                uint8_t r[16] = { 0x0Bu, id, 12u, 0u, 0x03u, 0x00u, 0x00u, 0x00u, 0x02, 0, 0, 0, 0, 0, 0, 0 };
                (void)l2cap_send(a, L2CAP_CID_SIG, r, 16u);
            } else {
                uint8_t r[8] = { 0x0Bu, id, 4u, 0u, cp[0], cp[1], 0x01u, 0x00u };
                (void)l2cap_send(a, L2CAP_CID_SIG, r, 8u);
            }
        } else if (code == 0x08u) { /* Echo Request */
            uint8_t r[64];
            uint16_t e = (clen <= 60u) ? clen : 60u;
            r[0] = 0x09u; r[1] = id; wr16le(r + 2, e);
            if (e > 0u) memcpy(r + 4, cp, e);
            (void)l2cap_send(a, L2CAP_CID_SIG, r, (uint16_t)(4u + e));
        } else if (code == 0x02u && clen >= 4u) { /* Incoming Conn Request */
            uint16_t psm = rd16le(cp);
            uint16_t scid = rd16le(cp + 2);
            if (psm == L2CAP_PSM_AVDTP && a->sig_rcid == 0u) {
                a->sig_rcid = scid;
                uint8_t r[12];
                r[0] = 0x03u; r[1] = id; wr16le(r + 2, 8u);
                wr16le(r + 4, L2CAP_LOCAL_SIG);
                wr16le(r + 6, scid);
                wr16le(r + 8, 0x0000u); wr16le(r + 10, 0x0000u);
                (void)l2cap_send(a, L2CAP_CID_SIG, r, 12u);
                l2cap_send_cfg_req(a, scid);
            } else {
                /* Reject unsupported PSM (e.g. AVRCP 0x0017 / SDP 0x0001) cleanly */
                uint8_t r[12];
                r[0] = 0x03u; r[1] = id; wr16le(r + 2, 8u);
                wr16le(r + 4, 0u); wr16le(r + 6, scid);
                wr16le(r + 8, 0x0002u); /* PSM not supported */
                wr16le(r + 10, 0u);
                (void)l2cap_send(a, L2CAP_CID_SIG, r, 12u);
            }
        } else if (code == 0x03u && clen >= 8u) { /* Connection Response */
            uint16_t dcid = rd16le(cp);
            uint16_t scid = rd16le(cp + 2);
            uint16_t res  = rd16le(cp + 4);
            if (res == 0x0001u) {
                /* Pending (security check on speaker) - wait for Success! */
            } else if (res == 0x0000u) {
                if (scid == L2CAP_LOCAL_SIG) {
                    a->sig_rcid = dcid;
                    l2cap_send_cfg_req(a, dcid);
                } else if (scid == L2CAP_LOCAL_MEDIA) {
                    a->media_rcid = dcid;
                    l2cap_send_cfg_req(a, dcid);
                }
            } else {
                alog(a, "L2CAP ConnRsp err=0x%04X scid=0x%04X", res, scid);
                a->state = A2DP_ERROR;
            }
        } else if (code == 0x04u && clen >= 4u) { /* Configuration Request */
            uint16_t dcid = rd16le(cp);
            uint16_t mtu = 672u;
            uint16_t o = 4u;
            while (o + 2u <= clen) {
                uint8_t ot = (uint8_t)(cp[o] & 0x7Fu);
                uint8_t ol = cp[o + 1];
                if (o + 2u + ol > clen) break;
                if (ot == 0x01u && ol == 2u) mtu = rd16le(cp + o + 2);
                o = (uint16_t)(o + 2u + ol);
            }
            uint16_t rcid = (dcid == L2CAP_LOCAL_SIG) ? a->sig_rcid : a->media_rcid;
            if (dcid == L2CAP_LOCAL_SIG) {
                a->sig_rem_mtu = mtu;
                a->sig_cfg_rem_done = 1u;
            } else if (dcid == L2CAP_LOCAL_MEDIA) {
                a->media_rem_mtu = mtu;
                a->media_cfg_rem_done = 1u;
            }
            uint8_t r[10];
            r[0] = 0x05u; r[1] = id; wr16le(r + 2, 6u);
            wr16le(r + 4, rcid);
            wr16le(r + 6, 0u);
            wr16le(r + 8, 0u);
            (void)l2cap_send(a, L2CAP_CID_SIG, r, 10u);
            check_sig_configured(a);
            check_media_configured(a);
        } else if (code == 0x05u && clen >= 6u) { /* Configuration Response */
            uint16_t scid = rd16le(cp);
            if (scid == L2CAP_LOCAL_SIG) {
                a->sig_cfg_local_done = 1u;
                check_sig_configured(a);
            } else if (scid == L2CAP_LOCAL_MEDIA) {
                a->media_cfg_local_done = 1u;
                check_media_configured(a);
            }
        } else if (code == 0x06u && clen >= 4u) { /* Disconnection Request */
            uint8_t r[8];
            r[0] = 0x07u; r[1] = id; wr16le(r + 2, 4u);
            memcpy(r + 4, cp, 4);
            (void)l2cap_send(a, L2CAP_CID_SIG, r, 8u);
            a->state = A2DP_IDLE;
            a->tone_active = 0u;
        }
        off = (uint16_t)(off + 4u + clen);
    }
}

static void configure_sbc_from_caps(A2dpState *a) {
    /* Prefer 44.1 kHz (bit 5 = 0x20), else 48 kHz (bit 4 = 0x10) */
    uint8_t freq_bit;
    if (a->sbc_cap_freq & 0x20u) {
        freq_bit = 0x20u;
        a->sbc_frame.freq = SBC_FREQ_44K1;
        a->sample_rate = 44100u;
    } else if (a->sbc_cap_freq & 0x10u) {
        freq_bit = 0x10u;
        a->sbc_frame.freq = SBC_FREQ_48K;
        a->sample_rate = 48000u;
    } else {
        freq_bit = 0x20u;
        a->sbc_frame.freq = SBC_FREQ_44K1;
        a->sample_rate = 44100u;
    }

    /* Prefer Stereo (0x02), else Joint Stereo (0x01), Dual (0x04), Mono (0x08) */
    uint8_t mode_bit;
    if (a->sbc_cap_mode & 0x02u) {
        mode_bit = 0x02u;
        a->sbc_frame.mode = SBC_MODE_STEREO;
    } else if (a->sbc_cap_mode & 0x01u) {
        mode_bit = 0x01u;
        a->sbc_frame.mode = SBC_MODE_JOINT_STEREO;
    } else if (a->sbc_cap_mode & 0x04u) {
        mode_bit = 0x04u;
        a->sbc_frame.mode = SBC_MODE_DUAL_CHANNEL;
    } else {
        mode_bit = 0x08u;
        a->sbc_frame.mode = SBC_MODE_MONO;
    }

    /* 16 blocks (0x10), 8 subbands (0x04), Loudness (0x01) */
    uint8_t blk_bit = (a->sbc_cap_blk & 0x10u) ? 0x10u : 0x80u;
    uint8_t sb_bit  = (a->sbc_cap_blk & 0x04u) ? 0x04u : 0x08u;
    uint8_t al_bit  = (a->sbc_cap_alloc & 0x01u) ? 0x01u : 0x02u;

    a->sbc_frame.msbc = false;
    a->sbc_frame.nblocks = (blk_bit == 0x10u) ? 16 : 4;
    a->sbc_frame.nsubbands = (sb_bit == 0x04u) ? 8 : 4;
    a->sbc_frame.bam = (al_bit == 0x01u) ? SBC_BAM_LOUDNESS : SBC_BAM_SNR;

    uint8_t bp = 35u;
    if (a->sbc_min_bp > 0u && bp < a->sbc_min_bp) bp = a->sbc_min_bp;
    if (a->sbc_max_bp > 0u && bp > a->sbc_max_bp) bp = a->sbc_max_bp;
    if (bp > 53u) bp = 53u;
    a->sbc_bitpool = bp;
    a->sbc_frame.bitpool = (int)bp;

    a->sbc_cfg_b0 = (uint8_t)(freq_bit | mode_bit);
    a->sbc_cfg_b1 = (uint8_t)(blk_bit | sb_bit | al_bit);

    sbc_reset(&a->sbc);
    unsigned fsz = sbc_get_frame_size(&a->sbc_frame);
    a->sbc_frame_bytes = (uint16_t)fsz;

    uint16_t acl_lim = (a->hci && a->hci->acl_mtu > 16u) ? (uint16_t)(a->hci->acl_mtu - 4u) : 335u;
    uint16_t eff_mtu = a->media_rem_mtu ? a->media_rem_mtu : 672u;
    if (eff_mtu > acl_lim) eff_mtu = acl_lim;
    if (fsz > 0u && eff_mtu > 13u) {
        uint16_t n = (uint16_t)((eff_mtu - 13u) / fsz);
        if (n < 1u) n = 1u;
        if (n > 5u) n = 5u;
        a->frames_per_pkt = n;
    } else {
        a->frames_per_pkt = 1u;
    }
}

static void handle_avdtp_sig(A2dpState *a, const uint8_t *p, uint16_t len) {
    if (len < 2u) return;
    uint8_t mtype = (uint8_t)(p[0] & 0x03u);
    uint8_t label = (uint8_t)(p[0] & 0xF0u);
    uint8_t sig   = (uint8_t)(p[1] & 0x3Fu);
    const uint8_t *cp = p + 2;
    uint16_t clen = (uint16_t)(len - 2u);

    /* Respond politely to speaker-initiated commands */
    if (mtype == 0x00u) {
        if (sig == 0x01u) { /* DISCOVER -> advertise our Audio Source SEID 1 */
            uint8_t r[4] = { (uint8_t)(label | 0x02u), 0x01u, (uint8_t)(1u << 2), 0x00u };
            (void)l2cap_send(a, a->sig_rcid, r, 4u);
        } else if (sig == 0x02u) { /* GET_CAPABILITIES */
            uint8_t r[12] = {
                (uint8_t)(label | 0x02u), 0x02u,
                0x01u, 0x00u,
                0x07u, 0x06u, 0x00u, 0x00u,
                0x3Fu, 0xFFu, 2u, 53u
            };
            (void)l2cap_send(a, a->sig_rcid, r, 12u);
        } else {
            uint8_t r[2] = { (uint8_t)(label | 0x02u), sig };
            (void)l2cap_send(a, a->sig_rcid, r, 2u);
        }
        return;
    }

    if (mtype != 0x02u) { /* Not Response Accept */
        alog(a, "AVDTP reject sig=0x%02X type=%u", sig, mtype);
        a->state = A2DP_ERROR;
        return;
    }

    if (sig == 0x01u && a->state == A2DP_AV_DISCOVER) {
        /* Find first free Audio Sink SEP (media==0, tsep==1, !in_use) */
        for (uint16_t i = 0; i + 1u < clen; i = (uint16_t)(i + 2u)) {
            uint8_t seid = (uint8_t)(cp[i] >> 2);
            uint8_t in_use = (uint8_t)(cp[i] & 0x02u);
            uint8_t media = (uint8_t)(cp[i + 1] >> 4);
            uint8_t tsep  = (uint8_t)((cp[i + 1] >> 3) & 1u);
            if (!in_use && media == 0u && tsep == 1u) {
                a->remote_seid = seid;
                break;
            }
        }
        if (a->remote_seid == 0u) {
            alog(a, "AVDTP: No free Audio Sink SEP");
            a->state = A2DP_ERROR;
            return;
        }
        a->state = A2DP_AV_GET_CAPS;
        uint8_t gcp[1] = { (uint8_t)(a->remote_seid << 2) };
        avdtp_send_cmd(a, 0x02u, gcp, 1u); /* GET_CAPABILITIES */
    } else if (sig == 0x02u && a->state == A2DP_AV_GET_CAPS) {
        a->sbc_cap_freq = 0x20u;
        a->sbc_cap_mode = 0x02u;
        a->sbc_cap_blk  = 0x14u;
        a->sbc_cap_alloc = 0x01u;
        a->sbc_min_bp = 2u;
        a->sbc_max_bp = 53u;

        uint16_t o = 0u;
        while (o + 2u <= clen) {
            uint8_t cat = cp[o];
            uint8_t losc = cp[o + 1];
            if (o + 2u + losc > clen) break;
            if (cat == 0x07u && losc >= 6u && cp[o + 2] == 0x00u && cp[o + 3] == 0x00u) {
                a->sbc_cap_freq  = (uint8_t)(cp[o + 4] & 0xF0u);
                a->sbc_cap_mode  = (uint8_t)(cp[o + 4] & 0x0Fu);
                a->sbc_cap_blk   = cp[o + 5];
                a->sbc_cap_alloc = (uint8_t)(cp[o + 5] & 0x03u);
                a->sbc_min_bp    = cp[o + 6];
                a->sbc_max_bp    = cp[o + 7];
                break;
            }
            o = (uint16_t)(o + 2u + losc);
        }
        configure_sbc_from_caps(a);
        a->state = A2DP_AV_SET_CFG;
        uint8_t cfg[12] = {
            (uint8_t)(a->remote_seid << 2),
            (uint8_t)(1u << 2), /* local INT SEID 1 */
            0x01u, 0x00u,       /* Media Transport */
            0x07u, 0x06u, 0x00u, 0x00u,
            a->sbc_cfg_b0, a->sbc_cfg_b1, a->sbc_bitpool, a->sbc_bitpool
        };
        alog(a, "AVDTP: SET_CFG %uHz bp=%u fsz=%u fpp=%u",
             a->sample_rate, a->sbc_bitpool, a->sbc_frame_bytes, a->frames_per_pkt);
        avdtp_send_cmd(a, 0x03u, cfg, 12u); /* SET_CONFIGURATION */
    } else if (sig == 0x03u && a->state == A2DP_AV_SET_CFG) {
        a->state = A2DP_AV_OPEN;
        uint8_t op[1] = { (uint8_t)(a->remote_seid << 2) };
        avdtp_send_cmd(a, 0x06u, op, 1u); /* OPEN */
    } else if (sig == 0x06u && a->state == A2DP_AV_OPEN) {
        a->state = A2DP_L2_MEDIA;
        alog(a, "AVDTP: Opening L2CAP Media channel...");
        l2cap_send_conn_req(a, L2CAP_PSM_AVDTP, L2CAP_LOCAL_MEDIA);
    } else if (sig == 0x07u && a->state == A2DP_AV_START) {
        a->state = A2DP_STREAMING;
        a->rtp_seq = 0u;
        a->rtp_ts = 0u;
        a->media_pkts = 0u;
        a->last_pace_ms = g_os->ticks_ms();
        a->sample_acc = 0u;
        alog(a, "A2DP STREAM LIVE! (%uHz %s bp=%u)",
             a->sample_rate,
             (a->sbc_frame.mode == SBC_MODE_STEREO) ? "Stereo" : "JS/Mono",
             a->sbc_bitpool);
    }
}

void a2dp_init(A2dpState *a, HciState *h, UhciLogFn log_fn, void *log_user) {
    memset(a, 0, sizeof(*a));
    a->hci = h;
    a->log_fn = log_fn;
    a->log_user = log_user;
    a->sig_lcid = L2CAP_LOCAL_SIG;
    a->media_lcid = L2CAP_LOCAL_MEDIA;
    a->sig_rem_mtu = 672u;
    a->media_rem_mtu = 672u;
}

void a2dp_on_link(A2dpState *a, int ready, uint8_t reason) {
    (void)reason;
    if (!a) return;
    a->tone_active = 0u;
    a->sig_rcid = 0u;
    a->media_rcid = 0u;
    a->sig_cfg_local_done = 0u;
    a->sig_cfg_rem_done = 0u;
    a->media_cfg_local_done = 0u;
    a->media_cfg_rem_done = 0u;
    a->remote_seid = 0u;
    a->l2_rx_len = 0u;
    a->l2_rx_expected = 0u;

    if (ready) {
        a->state = A2DP_L2_SIG;
        alog(a, "L2CAP: Opening AVDTP Signaling...");
        l2cap_send_conn_req(a, L2CAP_PSM_AVDTP, L2CAP_LOCAL_SIG);
    } else {
        a->state = A2DP_IDLE;
    }
}

void a2dp_on_acl_rx(A2dpState *a, uint16_t handle, uint8_t pb,
                    const uint8_t *payload, uint16_t len) {
    (void)handle;
    if (!a || !payload || len == 0u) return;

    if (pb == 2u) { /* Start of L2CAP PDU */
        if (len < 4u) return;
        a->l2_rx_expected = rd16le(payload);
        a->l2_rx_cid = rd16le(payload + 2);
        a->l2_rx_len = 0u;
        if (a->l2_rx_expected > sizeof(a->l2_rx_buf)) {
            a->l2_rx_expected = 0u;
            return;
        }
        uint16_t cp = (uint16_t)(len - 4u);
        if (cp > sizeof(a->l2_rx_buf)) cp = (uint16_t)sizeof(a->l2_rx_buf);
        if (cp > 0u) memcpy(a->l2_rx_buf, payload + 4, cp);
        a->l2_rx_len = cp;
    } else if (pb == 1u && a->l2_rx_expected > 0u) {
        uint16_t space = (uint16_t)(sizeof(a->l2_rx_buf) - a->l2_rx_len);
        uint16_t cp = (len < space) ? len : space;
        if (cp > 0u) memcpy(a->l2_rx_buf + a->l2_rx_len, payload, cp);
        a->l2_rx_len = (uint16_t)(a->l2_rx_len + cp);
    } else {
        return;
    }

    if (a->l2_rx_expected > 0u && a->l2_rx_len >= a->l2_rx_expected) {
        uint16_t cid = a->l2_rx_cid;
        uint16_t pdu_len = a->l2_rx_expected;
        a->l2_rx_expected = 0u;
        a->l2_rx_len = 0u;
        if (cid == L2CAP_CID_SIG) {
            handle_l2cap_sig(a, a->l2_rx_buf, pdu_len);
        } else if (cid == L2CAP_LOCAL_SIG) {
            handle_avdtp_sig(a, a->l2_rx_buf, pdu_len);
        }
    }
}

void a2dp_toggle_test_tone(A2dpState *a) {
    if (!a || a->state != A2DP_STREAMING) return;
    a->tone_active ^= 1u;
    if (a->tone_active) {
        a->last_pace_ms = g_os->ticks_ms();
        a->sample_acc = 0u;
        a->tone_phase_acc = 0u;
        a->tone_sample_cnt = 0u;
        a->tone_note_idx = 0u;
        alog(a, "TestTone ON (stereo cyber arpeggio)");
    } else {
        alog(a, "TestTone OFF (sent %u media pkts)", a->media_pkts);
    }
}

void a2dp_set_sys_audio(A2dpState *a, int enable) {
    if (!a) return;
    a->sys_audio_active = enable ? 1u : 0u;
    if (enable) {
        a->sys_audio_playing = 0u;
        a->last_pace_ms = g_os->ticks_ms();
        a->sample_acc = 0u;
        alog(a, "SysAudio ON (%uHz -> BT speaker)", a->sample_rate);
    } else {
        a->sys_audio_playing = 0u;
        alog(a, "SysAudio OFF (pkts=%u)", a->media_pkts);
    }
}

void a2dp_stop(A2dpState *a) {
    if (!a) return;
    a->tone_active = 0u;
    a->sys_audio_active = 0u;
    a->sys_audio_playing = 0u;
    a->state = A2DP_IDLE;
}

static void synth_stereo_arpeggio(A2dpState *a, int16_t *pcm_l, int16_t *pcm_r, int nsamples) {
    /* C5, E5, G5, C6 (Hz) */
    static const uint32_t k_notes[4] = { 523u, 659u, 784u, 1047u };
    uint32_t sr = a->sample_rate ? a->sample_rate : 44100u;
    uint32_t note_len = sr / 3u; /* ~333 ms per note */

    for (int i = 0; i < nsamples; i++) {
        uint32_t freq = k_notes[a->tone_note_idx & 3u];
        uint32_t step = (freq * 65536u) / sr; /* 8.8 phase in 16-bit */
        a->tone_phase_acc = (a->tone_phase_acc + step) & 0xFFFFu;
        int32_t s = sin_lut256((uint8_t)(a->tone_phase_acc >> 8));

        /* Smooth attack/release envelope */
        uint32_t pos = a->tone_sample_cnt;
        int32_t env = 16000;
        if (pos < 800u) env = (int32_t)((pos * 16000u) / 800u);
        else if (pos + 2400u > note_len) {
            uint32_t rem = (pos < note_len) ? (note_len - pos) : 0u;
            env = (int32_t)((rem * 16000u) / 2400u);
        }
        int32_t val = (s * env) >> 15;

        /* Gentle L/R stereo pan alternating per note */
        int32_t gl = (a->tone_note_idx & 1u) ? 200 : 256;
        int32_t gr = (a->tone_note_idx & 1u) ? 256 : 200;
        pcm_l[i] = (int16_t)((val * gl) >> 8);
        pcm_r[i] = (int16_t)((val * gr) >> 8);

        a->tone_sample_cnt++;
        if (a->tone_sample_cnt >= note_len) {
            a->tone_sample_cnt = 0u;
            a->tone_note_idx = (a->tone_note_idx + 1u) & 3u;
        }
    }
}

void a2dp_poll(A2dpState *a, uint32_t now_ms) {
    if (!a || !a->hci || a->state != A2DP_STREAMING) return;
    if (!a->tone_active && !a->sys_audio_active) return;
    if (a->sbc_frame_bytes == 0u || a->frames_per_pkt == 0u) return;

    uint32_t elapsed = now_ms - a->last_pace_ms;
    a->last_pace_ms = now_ms;
    if (elapsed > 100u) elapsed = 100u; /* clamp after stall */
    uint32_t sr = a->sample_rate ? a->sample_rate : 44100u;
    a->sample_acc += (elapsed * sr) / 1000u;

    uint32_t spf = (uint32_t)(a->sbc_frame.nblocks * a->sbc_frame.nsubbands);
    uint32_t spp = spf * (uint32_t)a->frames_per_pkt;
    if (a->sample_acc > spp * 8u) a->sample_acc = spp * 8u;

    int burst = 0;
    while (a->sample_acc >= spp && burst < 6) {
        if (a->hci->acl_credits <= 1u) break;
        a->sample_acc -= spp;

        int use_sys = (!a->tone_active && a->sys_audio_active);
        if (use_sys) {
            int pulled = 0;
            if (g_os && g_os->count >= 42u && g_os->audio_pull_pcm) {
                pulled = g_os->audio_pull_pcm(a->pull_buf, spp);
            }
            if (pulled > 0) {
                a->sys_audio_playing = 1u;
            } else {
                memset(a->pull_buf, 0, (size_t)spp * 2u * sizeof(int16_t));
                a->sys_audio_playing = 0u;
            }
        }

        uint8_t pkt[680];
        /* 12-byte big-endian RTP header */
        pkt[0] = 0x80u; /* V=2 */
        pkt[1] = 0x60u; /* PT=96 (dynamic SBC) */
        wr16be(pkt + 2, ++a->rtp_seq);
        wr32be(pkt + 4, a->rtp_ts);
        wr32be(pkt + 8, 0x00000001u); /* SSRC */
        /* 1-byte SBC media payload header: frame count */
        pkt[12] = (uint8_t)(a->frames_per_pkt & 0x0Fu);

        uint16_t off = 13u;
        for (uint16_t f = 0; f < a->frames_per_pkt; f++) {
            int16_t pcml[SBC_MAX_SAMPLES];
            int16_t pcmr[SBC_MAX_SAMPLES];
            if (use_sys) {
                const int16_t *src = a->pull_buf + (uint32_t)f * spf * 2u;
                for (uint32_t i = 0; i < spf; i++) {
                    pcml[i] = src[i * 2u];
                    pcmr[i] = src[i * 2u + 1u];
                }
            } else {
                synth_stereo_arpeggio(a, pcml, pcmr, (int)spf);
            }
            if (sbc_encode(&a->sbc, pcml, 1, pcmr, 1, &a->sbc_frame,
                           pkt + off, (unsigned)(sizeof(pkt) - off)) != 0) {
                return;
            }
            off = (uint16_t)(off + a->sbc_frame_bytes);
            a->rtp_ts += spf;
        }

        if (l2cap_send(a, a->media_rcid, pkt, off) >= 0) {
            a->media_pkts++;
        }
        burst++;
    }
}

int a2dp_verify_sbc_frame(const uint8_t *frame, unsigned len, int *out_freq, int *out_peak) {
    if (!frame || len < 4u) return -1;
    struct sbc_frame fr;
    if (sbc_probe(frame, &fr) != 0) return -2;
    sbc_t dec;
    sbc_reset(&dec);
    int16_t pcml[SBC_MAX_SAMPLES];
    int16_t pcmr[SBC_MAX_SAMPLES];
    memset(pcml, 0, sizeof(pcml));
    memset(pcmr, 0, sizeof(pcmr));
    if (sbc_decode(&dec, frame, len, &fr, pcml, 1, pcmr, 1) != 0) return -3;
    int peak = 0;
    int n = fr.nblocks * fr.nsubbands;
    for (int i = 0; i < n; i++) {
        int al = pcml[i] < 0 ? -pcml[i] : pcml[i];
        int ar = pcmr[i] < 0 ? -pcmr[i] : pcmr[i];
        if (al > peak) peak = al;
        if (ar > peak) peak = ar;
    }
    if (out_freq) *out_freq = sbc_get_freq_hz(fr.freq);
    if (out_peak) *out_peak = peak;
    return 0;
}
