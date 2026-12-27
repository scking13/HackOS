/*
 * HackOS 95 - BT Probe 95: Minimal Bluetooth Classic HCI Layer Header
 *
 * Handles USB Interrupt IN event reassembly (including CSR8510 clone short
 * packet padding), minimal Classic HCI init, EIR/RSSI Inquiry scanning, and
 * sequential Remote Name Request resolution.
 */
#ifndef BTPROBE_HCI_H
#define BTPROBE_HCI_H

#include <stdint.h>
#include "uhci.h"

#define BT_MAX_DEVICES 32

typedef struct {
    uint8_t  bd_addr[6];       /* LSB-first wire order */
    uint32_t cod;              /* 24-bit Class of Device */
    uint8_t  psrm;             /* Page Scan Repetition Mode */
    uint8_t  has_rssi;
    int8_t   rssi;             /* signed dBm */
    uint8_t  is_audio;         /* 1 if CoD indicates Audio/Rendering/Speaker/Headphones */
    uint16_t clk_off;
    uint8_t  has_a2dp_uuid;    /* 1 if EIR advertises 0x110B Audio Sink */
    uint8_t  name_tried;       /* 1 if Remote_Name_Request sent/completed */
    uint8_t  pad[2];
    char     name[48];
} BtDevice;

typedef struct {
    UhciState *uhci;
    UhciLogFn  log_fn;
    void      *log_user;

    /* Radio capabilities from HCI init */
    uint8_t    ready;
    uint8_t    hci_ver;
    uint8_t    lmp_ver;
    uint8_t    inquiry_mode;
    uint16_t   hci_rev;
    uint16_t   mfg;
    uint16_t   lmp_subver;
    uint16_t   acl_mtu;
    uint16_t   acl_pkts;
    uint8_t    sco_mtu;
    uint8_t    sco_pkts;
    uint8_t    bd_addr[6];
    uint8_t    has_edr_2m;
    uint8_t    has_edr_3m;
    uint8_t    has_eir;
    uint8_t    has_ssp;
    uint8_t    ssp_enabled;
    uint8_t    quirk_padded;

    /* Event reassembly buffer */
    uint8_t    evt_buf[264];
    uint16_t   evt_len;

    /* Sync command wait state */
    uint8_t    wait_active;
    uint8_t    wait_got_cc;
    uint8_t    wait_got_cs;
    uint8_t    wait_status;
    uint16_t   wait_opcode;
    uint8_t    wait_resp[64];
    uint8_t    wait_resp_len;

    /* Discovery state */
    uint8_t    scanning;       /* 1 = Inquiry running */
    uint8_t    rnr_active;     /* 1 = Remote Name Request in flight */
    uint8_t    rnr_idx;
    uint8_t    pad1;
    uint32_t   rnr_start_ms;
    uint32_t   scan_start_ms;

    BtDevice   devs[BT_MAX_DEVICES];
    int        dev_count;
} HciState;

int  hci_init_radio(HciState *h, UhciState *u, UhciLogFn log_fn, void *log_user);
int  hci_start_scan(HciState *h);
int  hci_stop_scan(HciState *h);
void hci_poll(HciState *h);

const char *hci_bt_ver_str(uint8_t lmp_ver);
const char *hci_mfg_str(uint16_t mfg);
const char *hci_cod_str(uint32_t cod, char *buf, size_t max_len);
void        hci_format_bdaddr(const uint8_t bd[6], char *out, size_t max_len);

#endif /* BTPROBE_HCI_H */
