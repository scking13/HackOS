/*
 * HackOS 95 - BT Probe 95: Intel ICH6-M / PIIX3 UHCI USB Host Driver Header
 *
 * Performs EHCI BIOS handoff (USBLEGSUP + CONFIGFLAG=0), enumerates UHCI
 * Full-Speed/Low-Speed root ports, matches Bluetooth HCI (E0:01:01), and
 * exposes EP0 Control OUT + EP Intr IN transport for HCI commands & events.
 */
#ifndef BTPROBE_UHCI_H
#define BTPROBE_UHCI_H

#include <stdint.h>

#define UHCI_MAX_CTRLS  8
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
    uint32_t ehci_bar0;        /* EHCI BAR0 MMIO base */
    uint8_t  ports_connected;  /* 2-bit mask for UHCI root ports 0..1 */
    uint8_t  pad[3];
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
} UhciUsbDev;

typedef struct {
    UhciController ctrls[UHCI_MAX_CTRLS];
    int            ctrl_count;

    UhciUsbDev     devs[UHCI_MAX_DEVS];
    int            dev_count;
    int            bt_dev_idx;       /* -1 if none selected */

    uint16_t       active_io;        /* I/O base of running UHCI controller */
    int            active_ctrl_idx;  /* -1 if none running */

    void          *dma_raw;          /* unaligned calloc pointer */
    uint32_t       dma_base;         /* 4096-byte aligned physical base */

    uint8_t        intr_toggle;
    uint8_t        intr_armed;
    uint8_t        sim_mode;         /* 1 when running host-test simulator */
    uint8_t        pad0;

    UhciLogFn      log_fn;
    void          *log_user;

    /* Host-test simulator ring state (unused on real hardware) */
    uint8_t        sim_q[64][64];
    uint16_t       sim_q_len[64];
    uint8_t        sim_q_short[64];
    int            sim_q_head;
    int            sim_q_tail;
    uint8_t        sim_inq_pending;
    uint32_t       sim_inq_due_ms;
    uint8_t        sim_rnr_pending;
    uint8_t        sim_rnr_addr[6];
    uint32_t       sim_rnr_due_ms;
} UhciState;

int  uhci_probe_and_attach(UhciState *st, UhciLogFn log_fn, void *log_user);
int  uhci_hci_send_cmd(UhciState *st, const uint8_t *cmd, uint16_t len);
int  uhci_hci_poll_intr(UhciState *st, uint8_t *out_pkt, uint16_t max_len, int *out_short_pkt);
void uhci_shutdown(UhciState *st);

#endif /* BTPROBE_UHCI_H */
