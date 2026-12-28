/*
 * HackOS 95 - BT Probe 95: L2CAP + AVDTP 1.3 A2DP Source & SBC Streamer Header
 *
 * Uses unmodified upstream Google libsbc (Apache 2.0) for Bluetooth Classic
 * A2DP SBC encoding. Includes a zero-FPU stereo cyber arpeggio test tone.
 */
#ifndef BTPROBE_A2DP_H
#define BTPROBE_A2DP_H

#include <stdint.h>
#include <sbc.h>
#include "hci.h"

enum {
    A2DP_IDLE = 0,
    A2DP_L2_SIG,
    A2DP_AV_DISCOVER,
    A2DP_AV_GET_CAPS,
    A2DP_AV_SET_CFG,
    A2DP_AV_OPEN,
    A2DP_L2_MEDIA,
    A2DP_AV_START,
    A2DP_STREAMING,
    A2DP_ERROR
};

typedef struct {
    HciState *hci;
    UhciLogFn log_fn;
    void     *log_user;

    uint8_t   state;
    uint8_t   sig_id;
    uint8_t   av_label;
    uint8_t   remote_seid;

    uint16_t  sig_lcid;
    uint16_t  sig_rcid;
    uint16_t  media_lcid;
    uint16_t  media_rcid;
    uint16_t  sig_rem_mtu;
    uint16_t  media_rem_mtu;
    uint8_t   sig_cfg_local_done;
    uint8_t   sig_cfg_rem_done;
    uint8_t   media_cfg_local_done;
    uint8_t   media_cfg_rem_done;

    /* L2CAP RX reassembly */
    uint8_t   l2_rx_buf[1024];
    uint16_t  l2_rx_len;
    uint16_t  l2_rx_expected;
    uint16_t  l2_rx_cid;
    uint16_t  pad0;

    /* Negotiated SBC parameters & Google libsbc encoder */
    struct sbc_frame sbc_frame;
    sbc_t            sbc;
    uint32_t         sample_rate;
    uint16_t         sbc_frame_bytes;
    uint16_t         frames_per_pkt;
    uint8_t          sbc_cap_freq;
    uint8_t          sbc_cap_mode;
    uint8_t          sbc_cap_blk;
    uint8_t          sbc_cap_alloc;
    uint8_t          sbc_min_bp;
    uint8_t          sbc_max_bp;
    uint8_t          sbc_cfg_b0;
    uint8_t          sbc_cfg_b1;
    uint8_t          sbc_bitpool;

    /* Test tone, System Audio & RTP media streaming state */
    uint8_t   tone_active;
    uint8_t   sys_audio_active;
    uint8_t   sys_audio_playing;
    uint16_t  rtp_seq;
    uint32_t  rtp_ts;
    uint32_t  media_pkts;
    uint32_t  last_pace_ms;
    uint32_t  sample_acc;
    uint32_t  tone_phase_acc;
    uint32_t  tone_sample_cnt;
    uint32_t  tone_note_idx;
    int16_t   pull_buf[5 * SBC_MAX_SAMPLES * 2];
} A2dpState;

void a2dp_init(A2dpState *a, HciState *h, UhciLogFn log_fn, void *log_user);
void a2dp_on_link(A2dpState *a, int ready, uint8_t reason);
void a2dp_on_acl_rx(A2dpState *a, uint16_t handle, uint8_t pb,
                    const uint8_t *payload, uint16_t len);
void a2dp_toggle_test_tone(A2dpState *a);
void a2dp_set_sys_audio(A2dpState *a, int enable);
void a2dp_stop(A2dpState *a);
void a2dp_poll(A2dpState *a, uint32_t now_ms);
const char *a2dp_state_str(uint8_t st);
int  a2dp_verify_sbc_frame(const uint8_t *frame, unsigned len, int *out_freq, int *out_peak);

#endif /* BTPROBE_A2DP_H */
