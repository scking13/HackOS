/*
 * HackOS 95 - BT Probe 95: Intel ICH6-M / PIIX3 UHCI USB Host Driver Header
 *
 * v0.3.0:
 *   - EHCI BIOS handoff + explicit PORT_OWNER|PORT_POWER routing & telemetry
 *   - Up to 4 simultaneous UHCI controllers inside one 64 KB aligned DMA slab
 *   - Hardened <3ms post-reset PED timing, fallback BT HCI endpoints
 *   - Live USB port & hotplug watcher (uhci_watch_snapshot / uhci_poll_hotplug)
 *   - USB Bulk IN/OUT ACL transport for Bluetooth A2DP streaming
 */
#ifndef BTPROBE_UHCI_H
#define BTPROBE_UHCI_H

#include <stdint.h>

#define UHCI_MAX_CTRLS  8
#define UHCI_MAX_SLOTS  4
#define UHCI_MAX_DEVS   16

typedef void (*UhciLogFn)(void *user, const char *line);

typedef struct {
    uint8_t  bus;
    uint8_t  slot;
    uint8_t  func;
    uint8_t  is_ehci;
    uint16_t vid;
    uint16_t pid;
    uint16_t io_base;          /* UHCI BAR4 I/O base */
    uint8_t  handoff_ok;
    uint8_t  running;
    int8_t   uhci_slot;        /* 0..3 for active UHCI controllers, -1 for EHCI */
    uint8_t  next_addr;        /* per-controller USB address counter (starts at 1) */
    uint8_t  ports_connected;  /* 2-bit mask for UHCI root ports 0..1 */
    uint8_t  port_base_conn;   /* 2-bit snapshot mask for "Watch New" */
    uint8_t  port_tried;       /* 2-bit mask to avoid retrying failed port every 250ms */
    uint8_t  pad0;
    uint16_t frnum;            /* live UHCI FRNUM */
    uint16_t usbsts;           /* live UHCI USBSTS */
    uint16_t portsc[2];        /* live UHCI PORTSC1 / PORTSC2 */
    int8_t   port_dev_idx[2];  /* index into devs[], -1 if empty/unenumerated */
    uint16_t pad1;

    /* EHCI-specific telemetry */
    uint32_t ehci_bar0;        /* EHCI BAR0 MMIO base */
    uint8_t  ehci_n_ports;
    uint8_t  ehci_ppc;
    uint8_t  ehci_pad[2];
    uint32_t ehci_cf;
    uint32_t ehci_portsc[8];
} UhciController;

typedef struct {
    int      ctrl_idx;
    int      port;             /* 0 or 1 */
    uint8_t  addr;             /* assigned USB address */
    uint8_t  low_speed;
    uint8_t  dev_class;
    uint8_t  dev_sub;
    uint8_t  dev_proto;
    uint8_t  ep0_mps;
    uint8_t  cfg_val;
    uint8_t  num_intf;
    uint16_t vid;
    uint16_t pid;
    uint16_t bcd_dev;
    uint8_t  is_bt_hci;
    uint8_t  bt_intf_num;
    uint8_t  ep_intr;          /* e.g. 0x81 */
    uint8_t  ep_intr_mps;
    uint8_t  ep_bulk_out;      /* e.g. 0x02 */
    uint8_t  ep_bulk_out_mps;
    uint8_t  ep_bulk_in;       /* e.g. 0x82 */
    uint8_t  ep_bulk_in_mps;
    uint8_t  is_new;           /* 1 if discovered after startup / watch snapshot */
    uint8_t  fallback_eps;     /* 1 if standard HCI fallback endpoints were used */
} UhciUsbDev;

typedef struct {
    UhciController ctrls[UHCI_MAX_CTRLS];
    int            ctrl_count;

    UhciUsbDev     devs[UHCI_MAX_DEVS];
    int            dev_count;
    int            bt_dev_idx;       /* -1 if none selected */

    uint16_t       active_io;        /* I/O base of owning BT UHCI controller */
    int            active_ctrl_idx;  /* -1 if none owning BT */

    void          *dma_raw;          /* unaligned calloc pointer */
    uint32_t       dma_base;         /* 4096-byte aligned physical base */
    uint32_t       last_td_ctrl;     /* raw ctrl word of last failed TD */
    uint32_t       last_td_token;    /* raw token word of last failed TD */
    char           last_fail_stage[20];

    uint8_t        intr_toggle;
    uint8_t        intr_armed;
    uint8_t        bulk_in_toggle;
    uint8_t        bulk_out_toggle;
    uint8_t        bulk_in_armed;
    uint8_t        sim_mode;         /* 1 when running host-test simulator */
    uint8_t        watching;         /* 1 after uhci_watch_snapshot() */
    uint8_t        pad_b;

    UhciLogFn      log_fn;
    void          *log_user;

    /* Host-test simulator state (unused on real hardware) */
    uint8_t        sim_q[64][64];
    uint16_t       sim_q_len[64];
    uint8_t        sim_q_short[64];
    int            sim_q_head;
    int            sim_q_tail;

    uint8_t        sim_acl_q[32][128];
    uint16_t       sim_acl_len[32];
    int            sim_acl_head;
    int            sim_acl_tail;

    uint8_t        sim_inq_pending;
    uint32_t       sim_inq_due_ms;
    uint8_t        sim_rnr_pending;
    uint8_t        sim_rnr_addr[6];
    uint32_t       sim_rnr_due_ms;
    uint8_t        sim_hotplug_armed;
    uint8_t        sim_peer_bd[6];
    uint8_t        sim_sig_id;
    uint16_t       sim_sig_scid;
    uint16_t       sim_media_scid;
    uint32_t       sim_media_pkts;
    uint8_t        sim_last_sbc[128];
    uint16_t       sim_last_sbc_len;
} UhciState;

int  uhci_probe_and_attach(UhciState *st, UhciLogFn log_fn, void *log_user);
void uhci_watch_snapshot(UhciState *st);
int  uhci_poll_hotplug(UhciState *st); /* 0=none, 1=usb changed, 2=new BT attached */
int  uhci_hci_send_cmd(UhciState *st, const uint8_t *cmd, uint16_t len);
int  uhci_hci_poll_intr(UhciState *st, uint8_t *out_pkt, uint16_t max_len, int *out_short_pkt);
int  uhci_hci_send_acl(UhciState *st, const uint8_t *acl, uint16_t len);
int  uhci_hci_poll_acl(UhciState *st, uint8_t *out_pkt, uint16_t max_len);
void uhci_shutdown(UhciState *st);

#endif /* BTPROBE_UHCI_H */
