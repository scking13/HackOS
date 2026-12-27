/*
 * HackOS 95 - BT Probe 95: Intel ICH6-M / PIIX3 UHCI USB Host Driver
 *
 * Dual-mode implementation:
 *   - Real hardware (!HACKLIBC_HOST_TEST): direct x86 port I/O, PCI 0xCF8/0xCFC,
 *     EHCI BIOS handoff (USBLEGSUP + CONFIGFLAG=0), UHCI DMA TD/QH rings.
 *   - Host test (HACKLIBC_HOST_TEST): virtual simulator modeling ICH6-M EHCI/UHCI
 *     and a CSR8510/clone 0A12:0001 rev 8891 Bluetooth Classic HCI dongle.
 */
#include "hacklibc.h"
#include "uhci.h"

static void ulog(UhciState *st, const char *fmt, ...) {
    if (!st || !st->log_fn) return;
    char buf[160];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    st->log_fn(st->log_user, buf);
}

#ifndef HACKLIBC_HOST_TEST

/* ==========================================================================
 * Real Hardware UHCI / EHCI / PCI Driver (Flat Identity-Mapped Ring 0)
 * ========================================================================== */

#define PCI_CFG_ADDR    0x0CF8u
#define PCI_CFG_DATA    0x0CFCu

/* UHCI register offsets from BAR4 io_base */
#define UHCI_USBCMD     0x00u
#define UHCI_USBSTS     0x02u
#define UHCI_USBINTR    0x04u
#define UHCI_FRNUM      0x06u
#define UHCI_FRBASEADD  0x08u
#define UHCI_SOFMOD     0x0Cu
#define UHCI_PORTSC1    0x10u
#define UHCI_PORTSC2    0x12u

/* UHCI Transfer Descriptor (32 bytes, 16-byte aligned) */
typedef struct {
    volatile uint32_t link;
    volatile uint32_t ctrl;
    volatile uint32_t token;
    volatile uint32_t buffer;
    uint32_t          sw[4];
} __attribute__((packed)) UhciTD;

/* UHCI Queue Head (16 bytes, 16-byte aligned) */
typedef struct {
    volatile uint32_t head_link;
    volatile uint32_t elem_link;
    uint32_t          sw[2];
} __attribute__((packed)) UhciQH;

_Static_assert(sizeof(UhciTD) == 32, "UhciTD must be 32 bytes");
_Static_assert(sizeof(UhciQH) == 16, "UhciQH must be 16 bytes");

/* DMA Slab layout inside 64 KB aligned region */
#define DMA_SLAB_BYTES      65536u
#define DMA_OFF_FRAMELIST   0x0000u   /* 1024 * 4 = 4096 B */
#define DMA_OFF_QH_ASYNC    0x1000u   /* 16 B */
#define DMA_OFF_QH_INTR     0x1010u   /* 16 B */
#define DMA_OFF_TD_CTRL     0x1100u   /* 16 B aligned */
#define DMA_OFF_TD_INTR     0x1140u   /* 32 B */
#define DMA_OFF_CTRL_SETUP  0x1200u   /* 8 B */
#define DMA_OFF_CTRL_BUF    0x1300u   /* 1024 B */
#define DMA_OFF_INTR_BUF    0x1800u   /* 64 B */

/* UHCI Link Pointer flags */
#define UHCI_LP_TERM        0x00000001u
#define UHCI_LP_QH          0x00000002u
#define UHCI_LP_DEPTH       0x00000004u

/* UHCI TD ctrl bits */
#define UHCI_TD_ACTLEN_MASK 0x000007FFu
#define UHCI_TD_BITSTUFF    (1u << 17)
#define UHCI_TD_CRCTMO      (1u << 18)
#define UHCI_TD_NAK         (1u << 19)
#define UHCI_TD_BABBLE      (1u << 20)
#define UHCI_TD_DATABUF     (1u << 21)
#define UHCI_TD_STALLED     (1u << 22)
#define UHCI_TD_ACTIVE      (1u << 23)
#define UHCI_TD_ERR_MASK    (UHCI_TD_BITSTUFF | UHCI_TD_CRCTMO | UHCI_TD_BABBLE | UHCI_TD_DATABUF | UHCI_TD_STALLED)
#define UHCI_TD_LS          (1u << 26)
#define UHCI_TD_CERR3       (3u << 27)
#define UHCI_TD_SPD         (1u << 29)

/* UHCI PIDs */
#define UHCI_PID_OUT        0xE1u
#define UHCI_PID_IN         0x69u
#define UHCI_PID_SETUP      0x2Du

static inline uint8_t inb(uint16_t port) {
    uint8_t val;
    __asm__ volatile ("inb %1, %0" : "=a"(val) : "Nd"(port));
    return val;
}

static inline void outb(uint16_t port, uint8_t val) {
    __asm__ volatile ("outb %0, %1" : : "a"(val), "Nd"(port));
}

static inline uint16_t inw(uint16_t port) {
    uint16_t val;
    __asm__ volatile ("inw %1, %0" : "=a"(val) : "Nd"(port));
    return val;
}

static inline void outw(uint16_t port, uint16_t val) {
    __asm__ volatile ("outw %0, %1" : : "a"(val), "Nd"(port));
}

static inline uint32_t inl(uint16_t port) {
    uint32_t val;
    __asm__ volatile ("inl %1, %0" : "=a"(val) : "Nd"(port));
    return val;
}

static inline void outl(uint16_t port, uint32_t val) {
    __asm__ volatile ("outl %0, %1" : : "a"(val), "Nd"(port));
}

static inline void io_delay(void) {
    outb(0x80u, 0x00u);
}

static inline uint8_t mmio_r8(uint32_t addr) {
    return *(volatile uint8_t *)(uintptr_t)addr;
}

static inline uint32_t mmio_r32(uint32_t addr) {
    return *(volatile uint32_t *)(uintptr_t)addr;
}

static inline void mmio_w32(uint32_t addr, uint32_t val) {
    *(volatile uint32_t *)(uintptr_t)addr = val;
}

static uint32_t pci_addr(uint8_t bus, uint8_t slot, uint8_t func, uint8_t off) {
    return 0x80000000u
        | ((uint32_t)bus << 16)
        | ((uint32_t)(slot & 0x1Fu) << 11)
        | ((uint32_t)(func & 0x07u) << 8)
        | (uint32_t)(off & 0xFCu);
}

static uint32_t pci_read32(uint8_t bus, uint8_t slot, uint8_t func, uint8_t off) {
    outl(PCI_CFG_ADDR, pci_addr(bus, slot, func, off));
    return inl(PCI_CFG_DATA);
}

static void pci_write32(uint8_t bus, uint8_t slot, uint8_t func, uint8_t off, uint32_t val) {
    outl(PCI_CFG_ADDR, pci_addr(bus, slot, func, off));
    outl(PCI_CFG_DATA, val);
}

static void pci_write16(uint8_t bus, uint8_t slot, uint8_t func, uint8_t off, uint16_t val) {
    outl(PCI_CFG_ADDR, pci_addr(bus, slot, func, off));
    outw((uint16_t)(PCI_CFG_DATA + (off & 2u)), val);
}

static uint32_t td_token(uint8_t pid, uint8_t addr, uint8_t ep, uint8_t toggle, uint16_t len) {
    uint32_t max_len = (len == 0u) ? 0x7FFu : (uint32_t)(len - 1u);
    return (max_len << 21)
        | ((uint32_t)(toggle & 1u) << 19)
        | ((uint32_t)(ep & 0x0Fu) << 15)
        | ((uint32_t)(addr & 0x7Fu) << 8)
        | (uint32_t)pid;
}

static uint32_t td_actlen(uint32_t ctrl) {
    uint32_t raw = ctrl & UHCI_TD_ACTLEN_MASK;
    return (raw + 1u) & 0x7FFu;
}

static uint32_t dma_ptr(const UhciState *st, uint32_t off) {
    return st->dma_base + off;
}

static void ehci_handoff_one(UhciState *st, UhciController *c) {
    uint32_t cmd = pci_read32(c->bus, c->slot, c->func, 0x04u);
    cmd |= 0x00000006u; /* Mem + Bus Master */
    pci_write32(c->bus, c->slot, c->func, 0x04u, cmd);

    uint32_t bar0 = pci_read32(c->bus, c->slot, c->func, 0x10u) & 0xFFFFFFF0u;
    c->ehci_bar0 = bar0;
    if (bar0 == 0u) {
        ulog(st, "EHCI %04X:%04X @ %u:%u.%u BAR0=0 (skip)",
             c->vid, c->pid, c->bus, c->slot, c->func);
        return;
    }

    uint8_t cap_len = mmio_r8(bar0 + 0x00u);
    uint32_t hcc = mmio_r32(bar0 + 0x08u);
    uint8_t eecp = (uint8_t)((hcc >> 8) & 0xFFu);

    /* Walk EHCI Extended Capabilities for USBLEGSUP (cap_id == 0x01) */
    int guard = 16;
    while (eecp >= 0x40u && guard-- > 0) {
        uint32_t leg = pci_read32(c->bus, c->slot, c->func, eecp);
        uint8_t cap_id = (uint8_t)(leg & 0xFFu);
        uint8_t next = (uint8_t)((leg >> 8) & 0xFFu);
        if (cap_id == 0x01u) {
            if (leg & (1u << 16)) {
                pci_write32(c->bus, c->slot, c->func, eecp, leg | (1u << 24));
                uint32_t t0 = g_os->ticks_ms();
                while ((pci_read32(c->bus, c->slot, c->func, eecp) & (1u << 16)) != 0u) {
                    if ((g_os->ticks_ms() - t0) >= 500u) break;
                    g_os->sleep_ms(10);
                }
            }
            /* Clear USBLEGCTLSTS to disable BIOS SMIs */
            pci_write32(c->bus, c->slot, c->func, (uint8_t)(eecp + 4u), 0x00000000u);
            break;
        }
        if (next == 0u || next == eecp) break;
        eecp = next;
    }

    uint32_t op_base = bar0 + (uint32_t)cap_len;

    /* Halt EHCI */
    uint32_t usbcmd = mmio_r32(op_base + 0x00u);
    mmio_w32(op_base + 0x00u, usbcmd & ~1u);
    uint32_t t0 = g_os->ticks_ms();
    while ((mmio_r32(op_base + 0x04u) & (1u << 12)) == 0u) {
        if ((g_os->ticks_ms() - t0) >= 100u) break;
        g_os->sleep_ms(10);
    }

    /* Reset EHCI */
    mmio_w32(op_base + 0x00u, mmio_r32(op_base + 0x00u) | 2u);
    t0 = g_os->ticks_ms();
    while ((mmio_r32(op_base + 0x00u) & 2u) != 0u) {
        if ((g_os->ticks_ms() - t0) >= 100u) break;
        g_os->sleep_ms(10);
    }

    /* Route ALL ports to companion UHCI controllers */
    mmio_w32(op_base + 0x40u, 0x00000000u);
    g_os->sleep_ms(50);

    c->handoff_ok = 1u;
    ulog(st, "EHCI %04X:%04X @ %u:%u.%u -> CONFIGFLAG=0 (UHCI route)",
         c->vid, c->pid, c->bus, c->slot, c->func);
}

static void uhci_reset_links(UhciState *st) {
    uint32_t *fl = (uint32_t *)(uintptr_t)dma_ptr(st, DMA_OFF_FRAMELIST);
    UhciQH *qh_async = (UhciQH *)(uintptr_t)dma_ptr(st, DMA_OFF_QH_ASYNC);
    UhciQH *qh_intr  = (UhciQH *)(uintptr_t)dma_ptr(st, DMA_OFF_QH_INTR);

    qh_async->head_link = dma_ptr(st, DMA_OFF_QH_INTR) | UHCI_LP_QH;
    qh_async->elem_link = UHCI_LP_TERM;
    qh_intr->head_link  = UHCI_LP_TERM;
    qh_intr->elem_link  = UHCI_LP_TERM;

    uint32_t head = dma_ptr(st, DMA_OFF_QH_ASYNC) | UHCI_LP_QH;
    for (int i = 0; i < 1024; i++) {
        fl[i] = head;
    }
    st->intr_armed = 0u;
    st->intr_toggle = 0u;
}

static int uhci_start_ctrl(UhciState *st, UhciController *c) {
    uint16_t io = c->io_base;
    if (io == 0u) return -1;

    /* Enable I/O space + Bus Master */
    uint32_t cmd = pci_read32(c->bus, c->slot, c->func, 0x04u);
    cmd |= 0x00000005u;
    pci_write32(c->bus, c->slot, c->func, 0x04u, cmd);

    /* Disable legacy keyboard/mouse SMI & PIRQ (write 0x8F00 to LEGSUP @ 0xC0) */
    pci_write16(c->bus, c->slot, c->func, 0xC0u, 0x8F00u);

    /* Global reset 50 ms */
    outw((uint16_t)(io + UHCI_USBCMD), 0x0004u);
    g_os->sleep_ms(50);
    outw((uint16_t)(io + UHCI_USBCMD), 0x0000u);
    g_os->sleep_ms(10);

    /* Host controller reset */
    outw((uint16_t)(io + UHCI_USBCMD), 0x0002u);
    uint32_t t0 = g_os->ticks_ms();
    while ((inw((uint16_t)(io + UHCI_USBCMD)) & 0x0002u) != 0u) {
        if ((g_os->ticks_ms() - t0) >= 100u) break;
        g_os->sleep_ms(10);
    }

    outw((uint16_t)(io + UHCI_USBINTR), 0x0000u);
    outw((uint16_t)(io + UHCI_USBSTS), 0x003Fu);
    outw((uint16_t)(io + UHCI_FRNUM), 0x0000u);
    outb((uint16_t)(io + UHCI_SOFMOD), 0x40u);

    uhci_reset_links(st);
    outl((uint16_t)(io + UHCI_FRBASEADD), dma_ptr(st, DMA_OFF_FRAMELIST));
    outw((uint16_t)(io + UHCI_USBCMD), 0x00C1u); /* MAXP | CF | RS */
    g_os->sleep_ms(10);

    uint16_t sts = inw((uint16_t)(io + UHCI_USBSTS));
    if (sts & 0x0020u) {
        ulog(st, "UHCI %04X:%04X io=%04X halted (STS=%04X)", c->vid, c->pid, io, sts);
        return -1;
    }
    c->running = 1u;
    st->active_io = io;
    return 0;
}

static void uhci_stop_ctrl(UhciState *st, UhciController *c) {
    if (!c || c->io_base == 0u) return;
    UhciQH *qh_async = (UhciQH *)(uintptr_t)dma_ptr(st, DMA_OFF_QH_ASYNC);
    UhciQH *qh_intr  = (UhciQH *)(uintptr_t)dma_ptr(st, DMA_OFF_QH_INTR);
    qh_async->elem_link = UHCI_LP_TERM;
    qh_intr->elem_link  = UHCI_LP_TERM;
    g_os->sleep_ms(10);
    outw((uint16_t)(c->io_base + UHCI_USBCMD), 0x0000u);
    outw((uint16_t)(c->io_base + UHCI_USBSTS), 0x003Fu);
    c->running = 0u;
    st->intr_armed = 0u;
    if (st->active_io == c->io_base) {
        st->active_io = 0u;
    }
}

static int uhci_wait_td(UhciState *st, UhciTD *td, uint32_t timeout_ms) {
    UhciQH *qh_async = (UhciQH *)(uintptr_t)dma_ptr(st, DMA_OFF_QH_ASYNC);
    uint32_t t0 = g_os->ticks_ms();
    uint32_t spins = 0u;

    while ((td->ctrl & UHCI_TD_ACTIVE) != 0u) {
        if ((g_os->ticks_ms() - t0) >= timeout_ms) {
            qh_async->elem_link = UHCI_LP_TERM;
            return -2; /* timeout */
        }
        io_delay();
        spins++;
        if (spins > 2000u) {
            g_os->sleep_ms(10);
        }
    }
    qh_async->elem_link = UHCI_LP_TERM;
    if (td->ctrl & UHCI_TD_ERR_MASK) {
        return -1;
    }
    return (int)td_actlen(td->ctrl);
}

static int uhci_run_single_td(UhciState *st, uint8_t pid, uint8_t addr, uint8_t ep,
                              uint8_t toggle, uint8_t low_speed, uint32_t buf_phys,
                              uint16_t len, uint32_t timeout_ms) {
    UhciQH *qh_async = (UhciQH *)(uintptr_t)dma_ptr(st, DMA_OFF_QH_ASYNC);
    UhciTD *td = (UhciTD *)(uintptr_t)dma_ptr(st, DMA_OFF_TD_CTRL);

    td->link = UHCI_LP_TERM;
    td->ctrl = UHCI_TD_ACTIVE | UHCI_TD_CERR3 | (low_speed ? UHCI_TD_LS : 0u);
    td->token = td_token(pid, addr, ep, toggle, len);
    td->buffer = (len == 0u) ? 0u : buf_phys;

    qh_async->elem_link = dma_ptr(st, DMA_OFF_TD_CTRL);
    return uhci_wait_td(st, td, timeout_ms);
}

/* Phase-by-phase UHCI Control transfer (avoids SPD short-packet bug) */
static int uhci_control_xfer(UhciState *st, uint8_t addr, uint8_t mps, uint8_t low_speed,
                             const uint8_t setup8[8], uint8_t *data, uint16_t len,
                             int is_in, uint32_t timeout_ms) {
    if (mps == 0u) mps = 8u;

    uint8_t *setup_buf = (uint8_t *)(uintptr_t)dma_ptr(st, DMA_OFF_CTRL_SETUP);
    uint8_t *data_buf  = (uint8_t *)(uintptr_t)dma_ptr(st, DMA_OFF_CTRL_BUF);
    memcpy(setup_buf, setup8, 8);

    /* SETUP phase (D=0) */
    int rc = uhci_run_single_td(st, UHCI_PID_SETUP, addr, 0u, 0u, low_speed,
                                dma_ptr(st, DMA_OFF_CTRL_SETUP), 8u, timeout_ms);
    if (rc < 0) return rc;

    /* DATA phase (D toggles 1,0,1,...) */
    uint16_t done = 0u;
    uint8_t toggle = 1u;
    while (done < len) {
        uint16_t chunk = (uint16_t)(len - done);
        if (chunk > mps) chunk = mps;

        if (!is_in && data) {
            memcpy(data_buf, data + done, chunk);
        }
        rc = uhci_run_single_td(st, is_in ? UHCI_PID_IN : UHCI_PID_OUT, addr, 0u,
                                toggle, low_speed, dma_ptr(st, DMA_OFF_CTRL_BUF),
                                chunk, timeout_ms);
        if (rc < 0) return rc;
        if (is_in) {
            if (data && rc > 0) {
                memcpy(data + done, data_buf, (size_t)rc);
            }
            done = (uint16_t)(done + (uint16_t)rc);
            if ((uint16_t)rc < chunk) break; /* short packet ends IN DATA phase */
        } else {
            done = (uint16_t)(done + chunk);
        }
        toggle ^= 1u;
    }

    /* STATUS phase (opposite direction, 0 B encoded as 0x7FF, D=1) */
    uint8_t st_pid = (len == 0u || !is_in) ? UHCI_PID_IN : UHCI_PID_OUT;
    rc = uhci_run_single_td(st, st_pid, addr, 0u, 1u, low_speed, 0u, 0u, timeout_ms);
    if (rc < 0) return rc;
    return (int)done;
}

static int uhci_reset_port(UhciController *c, int port, uint8_t *out_ls) {
    uint16_t portsc = (uint16_t)(c->io_base + (port ? UHCI_PORTSC2 : UHCI_PORTSC1));
    uint16_t v = inw(portsc);
    if ((v & 0x0001u) == 0u) return 0; /* no device */

    c->ports_connected |= (uint8_t)(1u << port);

    /* Assert Port Reset (PR) for 60 ms */
    outw(portsc, 0x0200u);
    g_os->sleep_ms(60);
    outw(portsc, 0x0000u);
    g_os->sleep_ms(10);

    int enabled = 0;
    for (int i = 0; i < 10; i++) {
        v = inw(portsc);
        if (v & 0x000Au) {
            outw(portsc, (uint16_t)((v & 0x0004u) | 0x000Au)); /* clear CSC|PEDC */
        }
        outw(portsc, 0x0004u); /* set PED */
        g_os->sleep_ms(10);
        v = inw(portsc);
        if (v & 0x0004u) {
            enabled = 1;
            break;
        }
    }
    if (!enabled) return -1;
    *out_ls = (uint8_t)((inw(portsc) & 0x0100u) ? 1u : 0u);
    return 1;
}

static void uhci_parse_config(UhciUsbDev *dev, const uint8_t *cfg, int cfg_len) {
    if (cfg_len < 9) return;
    dev->num_intf = cfg[4];
    dev->cfg_val = cfg[5];

    int off = 0;
    int cur_intf = -1;
    int cur_alt = -1;
    int cur_is_bt = 0;

    while (off + 2 <= cfg_len) {
        uint8_t dlen = cfg[off];
        uint8_t dtype = cfg[off + 1];
        if (dlen < 2 || off + dlen > cfg_len) break;

        if (dtype == 4u && dlen >= 9u) {
            cur_intf = cfg[off + 2];
            cur_alt  = cfg[off + 3];
            uint8_t icls = cfg[off + 5];
            uint8_t isub = cfg[off + 6];
            uint8_t ipro = cfg[off + 7];
            cur_is_bt = (cur_alt == 0 && icls == 0xE0u && isub == 0x01u && ipro == 0x01u);
            if (cur_is_bt) {
                dev->is_bt_hci = 1u;
                dev->bt_intf_num = (uint8_t)cur_intf;
            }
        } else if (dtype == 5u && dlen >= 7u && cur_is_bt) {
            uint8_t ep = cfg[off + 2];
            uint8_t attr = (uint8_t)(cfg[off + 3] & 0x03u);
            uint8_t mps = cfg[off + 4];
            if (attr == 3u && (ep & 0x80u)) {
                dev->ep_intr = ep;
                dev->ep_intr_mps = mps ? mps : 16u;
            } else if (attr == 2u && (ep & 0x80u) == 0u) {
                dev->ep_bulk_out = ep;
                dev->ep_bulk_out_mps = mps ? mps : 64u;
            } else if (attr == 2u && (ep & 0x80u) != 0u) {
                dev->ep_bulk_in = ep;
                dev->ep_bulk_in_mps = mps ? mps : 64u;
            }
        }
        off += dlen;
    }
}

static void uhci_arm_intr(UhciState *st) {
    if (st->bt_dev_idx < 0 || st->bt_dev_idx >= st->dev_count) return;
    const UhciUsbDev *dev = &st->devs[st->bt_dev_idx];
    uint8_t ep = (uint8_t)(dev->ep_intr & 0x0Fu);
    uint16_t mps = dev->ep_intr_mps ? dev->ep_intr_mps : 16u;

    UhciQH *qh_intr = (UhciQH *)(uintptr_t)dma_ptr(st, DMA_OFF_QH_INTR);
    UhciTD *td = (UhciTD *)(uintptr_t)dma_ptr(st, DMA_OFF_TD_INTR);

    td->link = UHCI_LP_TERM;
    td->ctrl = UHCI_TD_ACTIVE | UHCI_TD_CERR3 | UHCI_TD_SPD | (dev->low_speed ? UHCI_TD_LS : 0u);
    td->token = td_token(UHCI_PID_IN, dev->addr, ep, st->intr_toggle, mps);
    td->buffer = dma_ptr(st, DMA_OFF_INTR_BUF);

    qh_intr->elem_link = dma_ptr(st, DMA_OFF_TD_INTR);
    st->intr_armed = 1u;
}

static void uhci_enum_port(UhciState *st, int ctrl_idx, int port, uint8_t *next_addr) {
    UhciController *c = &st->ctrls[ctrl_idx];
    uint8_t low_speed = 0u;
    int prs = uhci_reset_port(c, port, &low_speed);
    if (prs == 0) return;
    if (prs < 0) {
        ulog(st, "  UHCI %u P%d: connect seen, port enable failed", ctrl_idx, port);
        return;
    }
    if (st->dev_count >= UHCI_MAX_DEVS) return;

    uint8_t tmp[1024];
    uint8_t setup_dev8[8] = { 0x80u, 0x06u, 0x00u, 0x01u, 0x00u, 0x00u, 0x08u, 0x00u };
    int rc = uhci_control_xfer(st, 0u, 8u, low_speed, setup_dev8, tmp, 8u, 1, 250u);
    if (rc < 8) {
        ulog(st, "  UHCI %u P%d: GET_DESC(8) failed (rc=%d)", ctrl_idx, port, rc);
        return;
    }
    uint8_t ep0_mps = tmp[7];
    if (ep0_mps != 8u && ep0_mps != 16u && ep0_mps != 32u && ep0_mps != 64u) {
        ep0_mps = 8u;
    }

    uint8_t addr = (*next_addr)++;
    uint8_t setup_addr[8] = { 0x00u, 0x05u, addr, 0x00u, 0x00u, 0x00u, 0x00u, 0x00u };
    rc = uhci_control_xfer(st, 0u, ep0_mps, low_speed, setup_addr, NULL, 0u, 0, 250u);
    if (rc < 0) {
        ulog(st, "  UHCI %u P%d: SET_ADDR(%u) failed (rc=%d)", ctrl_idx, port, addr, rc);
        return;
    }
    g_os->sleep_ms(10);

    uint8_t setup_dev18[8] = { 0x80u, 0x06u, 0x00u, 0x01u, 0x00u, 0x00u, 18u, 0x00u };
    rc = uhci_control_xfer(st, addr, ep0_mps, low_speed, setup_dev18, tmp, 18u, 1, 250u);
    if (rc < 18) {
        ulog(st, "  UHCI %u P%d: GET_DESC(18) failed (rc=%d)", ctrl_idx, port, rc);
        return;
    }

    UhciUsbDev *dev = &st->devs[st->dev_count++];
    memset(dev, 0, sizeof(*dev));
    dev->ctrl_idx = ctrl_idx;
    dev->port = port;
    dev->addr = addr;
    dev->low_speed = low_speed;
    dev->dev_class = tmp[4];
    dev->dev_sub   = tmp[5];
    dev->dev_proto = tmp[6];
    dev->ep0_mps   = ep0_mps;
    dev->vid       = (uint16_t)(tmp[8] | ((uint16_t)tmp[9] << 8));
    dev->pid       = (uint16_t)(tmp[10] | ((uint16_t)tmp[11] << 8));
    dev->bcd_dev   = (uint16_t)(tmp[12] | ((uint16_t)tmp[13] << 8));

    if (dev->dev_class == 0xE0u && dev->dev_sub == 0x01u && dev->dev_proto == 0x01u) {
        dev->is_bt_hci = 1u;
    }

    uint8_t setup_cfg9[8] = { 0x80u, 0x06u, 0x00u, 0x02u, 0x00u, 0x00u, 9u, 0x00u };
    rc = uhci_control_xfer(st, addr, ep0_mps, low_speed, setup_cfg9, tmp, 9u, 1, 250u);
    if (rc >= 9) {
        uint16_t wtot = (uint16_t)(tmp[2] | ((uint16_t)tmp[3] << 8));
        if (wtot > sizeof(tmp)) wtot = (uint16_t)sizeof(tmp);
        uint8_t setup_cfg[8] = {
            0x80u, 0x06u, 0x00u, 0x02u, 0x00u, 0x00u,
            (uint8_t)(wtot & 0xFFu), (uint8_t)(wtot >> 8)
        };
        rc = uhci_control_xfer(st, addr, ep0_mps, low_speed, setup_cfg, tmp, wtot, 1, 400u);
        if (rc >= 9) {
            uhci_parse_config(dev, tmp, rc);
        }
    }

    const char *tag = "";
    if (dev->is_bt_hci) {
        tag = (dev->vid == 0x0A5Cu && dev->pid == 0x201Eu) ? " [BT BMDC-3 1.2]" : " [BT HCI]";
    } else if (dev->dev_class == 0x09u) {
        tag = " [USB HUB]";
    }
    ulog(st, "  P%d addr=%u %s %04X:%04X rev %04X cls=%02X:%02X:%02X%s",
         port, dev->addr, low_speed ? "LS" : "FS", dev->vid, dev->pid,
         dev->bcd_dev, dev->dev_class, dev->dev_sub, dev->dev_proto, tag);
}

int uhci_probe_and_attach(UhciState *st, UhciLogFn log_fn, void *log_user) {
    memset(st, 0, sizeof(*st));
    st->bt_dev_idx = -1;
    st->active_ctrl_idx = -1;
    st->log_fn = log_fn;
    st->log_user = log_user;

    /* 1. Scan PCI buses 0..7 for EHCI (0C:03:20) and UHCI (0C:03:00) */
    for (uint8_t bus = 0; bus < 8; bus++) {
        for (uint8_t slot = 0; slot < 32; slot++) {
            uint32_t id0 = pci_read32(bus, slot, 0, 0x00u);
            if ((uint16_t)id0 == 0xFFFFu) continue;
            uint32_t hdr = pci_read32(bus, slot, 0, 0x0Cu);
            uint8_t max_fn = (hdr & 0x00800000u) ? 8u : 1u;

            for (uint8_t fn = 0; fn < max_fn; fn++) {
                uint32_t id = pci_read32(bus, slot, fn, 0x00u);
                if ((uint16_t)id == 0xFFFFu) continue;
                uint32_t cls_reg = pci_read32(bus, slot, fn, 0x08u);
                uint8_t cls  = (uint8_t)(cls_reg >> 24);
                uint8_t sub  = (uint8_t)((cls_reg >> 16) & 0xFFu);
                uint8_t prog = (uint8_t)((cls_reg >> 8) & 0xFFu);
                if (cls != 0x0Cu || sub != 0x03u) continue;
                if (prog != 0x00u && prog != 0x20u) continue;
                if (st->ctrl_count >= UHCI_MAX_CTRLS) continue;

                UhciController *c = &st->ctrls[st->ctrl_count++];
                c->bus = bus;
                c->slot = slot;
                c->func = fn;
                c->vid = (uint16_t)(id & 0xFFFFu);
                c->pid = (uint16_t)(id >> 16);
                c->is_ehci = (prog == 0x20u) ? 1u : 0u;
                if (!c->is_ehci) {
                    /* CRITICAL: UHCI I/O base is in BAR4 (offset 0x20) */
                    uint32_t bar4 = pci_read32(bus, slot, fn, 0x20u);
                    if (bar4 & 1u) {
                        c->io_base = (uint16_t)(bar4 & 0xFFE0u);
                    }
                }
            }
        }
    }

    ulog(st, "PCI scan found %d USB (UHCI/EHCI) controllers", st->ctrl_count);

    /* 2. EHCI BIOS handoff & CONFIGFLAG=0 routing */
    for (int i = 0; i < st->ctrl_count; i++) {
        if (st->ctrls[i].is_ehci) {
            ehci_handoff_one(st, &st->ctrls[i]);
        }
    }

    /* 3. Allocate 4096-byte aligned 64 KB DMA slab */
    st->dma_raw = calloc(1, DMA_SLAB_BYTES + 4096u);
    if (!st->dma_raw) {
        ulog(st, "ERROR: DMA slab alloc failed");
        return -1;
    }
    uint32_t raw_addr = (uint32_t)(uintptr_t)st->dma_raw;
    st->dma_base = (raw_addr + 4095u) & ~4095u;

    /* 4. Probe UHCI controllers one at a time, keeping DMA active only on BT owner */
    int best_bt = -1;
    int best_ctrl = -1;
    for (int i = 0; i < st->ctrl_count; i++) {
        UhciController *c = &st->ctrls[i];
        if (c->is_ehci) continue;
        ulog(st, "UHCI %04X:%04X @ %u:%u.%u io=%04X", c->vid, c->pid, c->bus, c->slot, c->func, c->io_base);
        if (uhci_start_ctrl(st, c) != 0) continue;

        uint8_t next_addr = 1u;
        int before = st->dev_count;
        uhci_enum_port(st, i, 0, &next_addr);
        uhci_enum_port(st, i, 1, &next_addr);

        int found_bt_here = -1;
        for (int d = before; d < st->dev_count; d++) {
            if (st->devs[d].is_bt_hci && st->devs[d].ep_intr != 0u) {
                int is_bmdc = (st->devs[d].vid == 0x0A5Cu && st->devs[d].pid == 0x201Eu);
                if (found_bt_here < 0 || !is_bmdc) {
                    found_bt_here = d;
                }
            }
        }
        /* Stop this controller before moving shared DMA slab to next */
        uhci_stop_ctrl(st, c);

        if (found_bt_here >= 0) {
            int cur_is_bmdc = (st->devs[found_bt_here].vid == 0x0A5Cu &&
                               st->devs[found_bt_here].pid == 0x201Eu);
            int best_is_bmdc = (best_bt >= 0 &&
                                st->devs[best_bt].vid == 0x0A5Cu &&
                                st->devs[best_bt].pid == 0x201Eu);
            if (best_bt < 0 || (best_is_bmdc && !cur_is_bmdc)) {
                best_bt = found_bt_here;
                best_ctrl = i;
            }
        }
    }

    if (best_bt < 0 || best_ctrl < 0) {
        ulog(st, "No USB Bluetooth HCI (E0:01:01) dongle detected.");
        return -1;
    }

    /* 5. Re-start owning UHCI controller, re-enable & configure chosen BT dongle */
    UhciController *owner = &st->ctrls[best_ctrl];
    if (uhci_start_ctrl(st, owner) != 0) {
        ulog(st, "Failed to restart owning UHCI %04X:%04X", owner->vid, owner->pid);
        return -1;
    }
    st->active_ctrl_idx = best_ctrl;

    UhciUsbDev *bt = &st->devs[best_bt];
    uint8_t ls = 0u;
    if (uhci_reset_port(owner, bt->port, &ls) <= 0) {
        ulog(st, "Failed to re-reset BT port P%d", bt->port);
        uhci_stop_ctrl(st, owner);
        return -1;
    }
    uint8_t setup_addr[8] = { 0x00u, 0x05u, bt->addr, 0x00u, 0x00u, 0x00u, 0x00u, 0x00u };
    if (uhci_control_xfer(st, 0u, bt->ep0_mps, ls, setup_addr, NULL, 0u, 0, 250u) < 0) {
        ulog(st, "SET_ADDRESS failed on BT attach");
        uhci_stop_ctrl(st, owner);
        return -1;
    }
    g_os->sleep_ms(10);

    uint8_t cfg_val = bt->cfg_val ? bt->cfg_val : 1u;
    uint8_t setup_cfg[8] = { 0x00u, 0x09u, cfg_val, 0x00u, 0x00u, 0x00u, 0x00u, 0x00u };
    if (uhci_control_xfer(st, bt->addr, bt->ep0_mps, ls, setup_cfg, NULL, 0u, 0, 300u) < 0) {
        ulog(st, "SET_CONFIGURATION(%u) failed on BT attach", cfg_val);
        uhci_stop_ctrl(st, owner);
        return -1;
    }
    g_os->sleep_ms(20);

    st->bt_dev_idx = best_bt;
    st->intr_toggle = 0u;
    uhci_arm_intr(st);

    ulog(st, "Attached BT HCI %04X:%04X (cfg=%u intr=0x%02X/%u bulk=0x%02X/0x%02X)",
         bt->vid, bt->pid, cfg_val, bt->ep_intr, bt->ep_intr_mps,
         bt->ep_bulk_out, bt->ep_bulk_in);
    return 0;
}

int uhci_hci_send_cmd(UhciState *st, const uint8_t *cmd, uint16_t len) {
    if (!st || st->bt_dev_idx < 0 || !st->active_io) return -1;
    const UhciUsbDev *bt = &st->devs[st->bt_dev_idx];
    uint8_t setup[8] = {
        0x20u, 0x00u, 0x00u, 0x00u,
        bt->bt_intf_num, 0x00u,
        (uint8_t)(len & 0xFFu), (uint8_t)(len >> 8)
    };
    return uhci_control_xfer(st, bt->addr, bt->ep0_mps, bt->low_speed,
                             setup, (uint8_t *)(uintptr_t)cmd, len, 0, 500u);
}

int uhci_hci_poll_intr(UhciState *st, uint8_t *out_pkt, uint16_t max_len, int *out_short_pkt) {
    if (out_short_pkt) *out_short_pkt = 0;
    if (!st || !st->intr_armed || st->bt_dev_idx < 0 || !st->active_io) return 0;

    UhciTD *td = (UhciTD *)(uintptr_t)dma_ptr(st, DMA_OFF_TD_INTR);
    uint32_t ctrl = td->ctrl;
    if (ctrl & UHCI_TD_ACTIVE) return 0;

    const UhciUsbDev *bt = &st->devs[st->bt_dev_idx];
    uint16_t mps = bt->ep_intr_mps ? bt->ep_intr_mps : 16u;

    if (ctrl & UHCI_TD_ERR_MASK) {
        st->intr_toggle ^= 1u;
        uhci_arm_intr(st);
        return -1;
    }

    uint32_t act = td_actlen(ctrl);
    uint16_t cp = (uint16_t)((act < max_len) ? act : max_len);
    if (cp > 0u) {
        memcpy(out_pkt, (const void *)(uintptr_t)dma_ptr(st, DMA_OFF_INTR_BUF), cp);
    }
    if (out_short_pkt && act < mps) {
        *out_short_pkt = 1;
    }
    st->intr_toggle ^= 1u;
    uhci_arm_intr(st);
    return (int)cp;
}

void uhci_shutdown(UhciState *st) {
    if (!st) return;
    if (st->active_ctrl_idx >= 0 && st->active_ctrl_idx < st->ctrl_count) {
        uhci_stop_ctrl(st, &st->ctrls[st->active_ctrl_idx]);
    }
    st->active_ctrl_idx = -1;
    st->bt_dev_idx = -1;
    if (st->dma_raw) {
        free(st->dma_raw);
        st->dma_raw = NULL;
        st->dma_base = 0u;
    }
}

#else /* HACKLIBC_HOST_TEST */

/* ==========================================================================
 * Host-Test Virtual ICH6-M UHCI + CSR8510/Clone 0A12:0001 Simulator
 * ========================================================================== */

static void sim_push_raw(UhciState *st, const uint8_t *pkt, uint16_t len, uint8_t is_short) {
    int next = (st->sim_q_tail + 1) & 63;
    if (next == st->sim_q_head) return;
    if (len > 64u) len = 64u;
    memcpy(st->sim_q[st->sim_q_tail], pkt, len);
    st->sim_q_len[st->sim_q_tail] = len;
    st->sim_q_short[st->sim_q_tail] = is_short;
    st->sim_q_tail = next;
}

static void sim_push_evt(UhciState *st, const uint8_t *evt, uint16_t len) {
    /* Split into 16-byte USB Interrupt IN packets to exercise reassembly! */
    uint16_t off = 0u;
    while (off < len) {
        uint16_t chunk = (uint16_t)(len - off);
        if (chunk > 16u) chunk = 16u;
        sim_push_raw(st, evt + off, chunk, (uint8_t)(chunk < 16u));
        off = (uint16_t)(off + chunk);
    }
}

static void sim_push_cmd_complete(UhciState *st, uint16_t opcode, const uint8_t *payload, uint8_t plen) {
    uint8_t evt[64];
    evt[0] = 0x0Eu;
    evt[1] = (uint8_t)(3u + plen);
    evt[2] = 1u; /* num_hci_cmd_pkts */
    evt[3] = (uint8_t)(opcode & 0xFFu);
    evt[4] = (uint8_t)(opcode >> 8);
    if (plen > 0u && payload) {
        memcpy(evt + 5, payload, plen);
    }
    sim_push_evt(st, evt, (uint16_t)(5u + plen));
}

static void sim_push_cmd_status(UhciState *st, uint16_t opcode, uint8_t status) {
    uint8_t evt[6];
    evt[0] = 0x0Fu;
    evt[1] = 4u;
    evt[2] = status;
    evt[3] = 1u;
    evt[4] = (uint8_t)(opcode & 0xFFu);
    evt[5] = (uint8_t)(opcode >> 8);
    sim_push_evt(st, evt, 6u);
}

static void sim_emit_inquiry_results(UhciState *st) {
    /* Device 1: Extended Inquiry Result (0x2F) - JBL Flip 6 w/ A2DP Sink UUID 0x110B */
    uint8_t eir[257];
    memset(eir, 0, sizeof(eir));
    eir[0] = 0x2Fu;
    eir[1] = 255u;
    eir[2] = 1u; /* num_responses */
    /* BD_ADDR (LSB first): 11:22:33:44:55:AA */
    eir[3] = 0xAAu; eir[4] = 0x55u; eir[5] = 0x44u;
    eir[6] = 0x33u; eir[7] = 0x22u; eir[8] = 0x11u;
    eir[9] = 0x01u; /* PSRM */
    eir[10] = 0x00u;
    /* CoD = 0x240414 (Audio | Rendering | Loudspeaker) */
    eir[11] = 0x14u; eir[12] = 0x04u; eir[13] = 0x24u;
    eir[14] = 0x00u; eir[15] = 0x12u; /* clock offset */
    eir[16] = (uint8_t)(int8_t)(-54); /* RSSI -54 dBm */
    /* EIR LTV: Complete Local Name "JBL Flip 6" */
    const char *nm = "JBL Flip 6";
    uint8_t nlen = (uint8_t)strlen(nm);
    int p = 17;
    eir[p++] = (uint8_t)(1u + nlen);
    eir[p++] = 0x09u;
    memcpy(eir + p, nm, nlen);
    p += nlen;
    /* EIR LTV: Complete List of 16-bit Service Class UUIDs (0x110B = A2DP Sink) */
    eir[p++] = 3u;
    eir[p++] = 0x03u;
    eir[p++] = 0x0Bu;
    eir[p++] = 0x11u;
    /* Send full 257-byte event (exercises 16-byte multi-packet reassembly) */
    sim_push_evt(st, eir, 257u);

    /* Device 2: Inquiry Result with RSSI (0x22) - unnamed Sony WH-1000XM5 */
    uint8_t ir[16];
    ir[0] = 0x22u;
    ir[1] = 15u;
    ir[2] = 1u; /* num_responses */
    /* BD_ADDR (LSB first): 88:92:CC:17:3B:C1 */
    ir[3] = 0xC1u; ir[4] = 0x3Bu; ir[5] = 0x17u;
    ir[6] = 0xCCu; ir[7] = 0x92u; ir[8] = 0x88u;
    ir[9] = 0x01u; /* PSRM */
    ir[10] = 0x00u;
    /* CoD = 0x240418 (Audio | Rendering | Headphones) */
    ir[11] = 0x18u; ir[12] = 0x04u; ir[13] = 0x24u;
    ir[14] = 0x00u; ir[15] = 0x20u;
    uint8_t ir2[17];
    memcpy(ir2, ir, 16);
    ir2[16] = (uint8_t)(int8_t)(-67); /* RSSI -67 dBm */
    sim_push_evt(st, ir2, 17u);

    /* Inquiry Complete (0x01) */
    uint8_t done[3] = { 0x01u, 1u, 0x00u };
    sim_push_evt(st, done, 3u);
}

int uhci_probe_and_attach(UhciState *st, UhciLogFn log_fn, void *log_user) {
    memset(st, 0, sizeof(*st));
    st->sim_mode = 1u;
    st->log_fn = log_fn;
    st->log_user = log_user;
    st->bt_dev_idx = 0;
    st->active_ctrl_idx = 0;
    st->active_io = 0x4020u;
    st->intr_armed = 1u;

    /* Simulate ICH6-M UHCI + EHCI */
    st->ctrl_count = 2;
    st->ctrls[0].bus = 0; st->ctrls[0].slot = 29; st->ctrls[0].func = 0;
    st->ctrls[0].vid = 0x8086u; st->ctrls[0].pid = 0x2658u;
    st->ctrls[0].io_base = 0x4020u; st->ctrls[0].running = 1u;
    st->ctrls[0].ports_connected = 1u;

    st->ctrls[1].bus = 0; st->ctrls[1].slot = 29; st->ctrls[1].func = 7;
    st->ctrls[1].vid = 0x8086u; st->ctrls[1].pid = 0x265Cu;
    st->ctrls[1].is_ehci = 1u; st->ctrls[1].handoff_ok = 1u;

    st->dev_count = 1;
    UhciUsbDev *bt = &st->devs[0];
    bt->ctrl_idx = 0;
    bt->port = 0;
    bt->addr = 1;
    bt->low_speed = 0;
    bt->vid = 0x0A12u;
    bt->pid = 0x0001u;
    bt->bcd_dev = 0x8891u;
    bt->dev_class = 0xE0u;
    bt->dev_sub = 0x01u;
    bt->dev_proto = 0x01u;
    bt->ep0_mps = 64u;
    bt->cfg_val = 1u;
    bt->num_intf = 2u;
    bt->is_bt_hci = 1u;
    bt->bt_intf_num = 0u;
    bt->ep_intr = 0x81u;
    bt->ep_intr_mps = 16u;
    bt->ep_bulk_out = 0x02u;
    bt->ep_bulk_out_mps = 64u;
    bt->ep_bulk_in = 0x82u;
    bt->ep_bulk_in_mps = 64u;

    ulog(st, "[SIM] PCI scan found 2 USB (UHCI/EHCI) controllers");
    ulog(st, "[SIM] EHCI 8086:265C @ 0:29.7 -> CONFIGFLAG=0 (UHCI route)");
    ulog(st, "[SIM] UHCI 8086:2658 @ 0:29.0 io=4020");
    ulog(st, "  P0 addr=1 FS 0A12:0001 rev 8891 cls=E0:01:01 [BT HCI]");
    ulog(st, "Attached BT HCI 0A12:0001 (cfg=1 intr=0x81/16 bulk=0x02/0x82)");
    return 0;
}

int uhci_hci_send_cmd(UhciState *st, const uint8_t *cmd, uint16_t len) {
    if (!st || !cmd || len < 3u) return -1;
    uint16_t opcode = (uint16_t)(cmd[0] | ((uint16_t)cmd[1] << 8));

    switch (opcode) {
        case 0x0C03u: { /* HCI_Reset */
            uint8_t p[1] = { 0x00u };
            sim_push_cmd_complete(st, opcode, p, 1u);
            break;
        }
        case 0x1001u: { /* Read_Local_Version_Information: BT 4.0, LMP 6, subver 0x22BB, CSR 0x000A */
            uint8_t p[9] = { 0x00u, 0x06u, 0xBBu, 0x22u, 0x06u, 0x0Au, 0x00u, 0xBBu, 0x22u };
            sim_push_cmd_complete(st, opcode, p, 9u);
            break;
        }
        case 0x1009u: { /* Read_BD_ADDR: 00:1A:7D:DA:71:13 (LSB first) */
            uint8_t p[7] = { 0x00u, 0x13u, 0x71u, 0xDAu, 0x7Du, 0x1Au, 0x00u };
            sim_push_cmd_complete(st, opcode, p, 7u);
            break;
        }
        case 0x1003u: { /* Read_Local_Supported_Features: EDR 2M/3M + EIR + SSP */
            uint8_t p[9] = { 0x00u, 0xFFu, 0xFEu, 0x8Fu, 0xFEu, 0xDBu, 0xFFu, 0x7Bu, 0x87u };
            sim_push_cmd_complete(st, opcode, p, 9u);
            break;
        }
        case 0x1005u: { /* Read_Buffer_Size: ACL 1021 x 8, SCO 64 x 1 */
            uint8_t p[8] = { 0x00u, 0xFDu, 0x03u, 64u, 8u, 0x00u, 1u, 0x00u };
            sim_push_cmd_complete(st, opcode, p, 8u);
            break;
        }
        case 0x0C01u: /* Set_Event_Mask */
        case 0x0C45u: /* Write_Inquiry_Mode */
        case 0x0C56u: { /* Write_Simple_Pairing_Mode */
            uint8_t p[1] = { 0x00u };
            sim_push_cmd_complete(st, opcode, p, 1u);
            break;
        }
        case 0x0401u: { /* Inquiry */
            sim_push_cmd_status(st, opcode, 0x00u);
            st->sim_inq_pending = 1u;
            st->sim_inq_due_ms = g_os->ticks_ms() + 30u;
            break;
        }
        case 0x0402u: { /* Inquiry_Cancel */
            st->sim_inq_pending = 0u;
            uint8_t p[1] = { 0x00u };
            sim_push_cmd_complete(st, opcode, p, 1u);
            break;
        }
        case 0x0419u: { /* Remote_Name_Request */
            sim_push_cmd_status(st, opcode, 0x00u);
            if (len >= 9u) {
                memcpy(st->sim_rnr_addr, cmd + 3, 6);
            }
            st->sim_rnr_pending = 1u;
            st->sim_rnr_due_ms = g_os->ticks_ms() + 20u;
            break;
        }
        default: {
            uint8_t p[1] = { 0x01u }; /* unknown command */
            sim_push_cmd_complete(st, opcode, p, 1u);
            break;
        }
    }
    return (int)len;
}

int uhci_hci_poll_intr(UhciState *st, uint8_t *out_pkt, uint16_t max_len, int *out_short_pkt) {
    if (out_short_pkt) *out_short_pkt = 0;
    if (!st) return 0;

    uint32_t now = g_os->ticks_ms();
    if (st->sim_inq_pending && (int32_t)(now - st->sim_inq_due_ms) >= 0) {
        st->sim_inq_pending = 0u;
        sim_emit_inquiry_results(st);
    }
    if (st->sim_rnr_pending && (int32_t)(now - st->sim_rnr_due_ms) >= 0) {
        st->sim_rnr_pending = 0u;
        uint8_t rnr[257];
        memset(rnr, 0, sizeof(rnr));
        rnr[0] = 0x07u; /* Remote Name Request Complete */
        rnr[1] = 255u;
        rnr[2] = 0x00u; /* status OK */
        memcpy(rnr + 3, st->sim_rnr_addr, 6);
        const char *name = "Sony WH-1000XM5";
        memcpy(rnr + 9, name, strlen(name));
        sim_push_evt(st, rnr, 257u);
    }

    if (st->sim_q_head == st->sim_q_tail) return 0;
    uint16_t len = st->sim_q_len[st->sim_q_head];
    uint16_t cp = (len < max_len) ? len : max_len;
    if (cp > 0u) memcpy(out_pkt, st->sim_q[st->sim_q_head], cp);
    if (out_short_pkt) *out_short_pkt = st->sim_q_short[st->sim_q_head];
    st->sim_q_head = (st->sim_q_head + 1) & 63;
    return (int)cp;
}

void uhci_shutdown(UhciState *st) {
    if (!st) return;
    st->sim_inq_pending = 0u;
    st->sim_rnr_pending = 0u;
    st->active_io = 0u;
    st->bt_dev_idx = -1;
}

#endif /* HACKLIBC_HOST_TEST */
