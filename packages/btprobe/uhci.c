/*
 * HackOS 95 - BT Probe 95: Intel ICH6-M / PIIX3 UHCI USB Host Driver (v0.2.0)
 *
 * Dual-mode implementation:
 *   - Real hardware (!HACKLIBC_HOST_TEST): direct x86 port I/O, PCI 0xCF8/0xCFC,
 *     EHCI BIOS handoff (USBLEGSUP + CONFIGFLAG=0 + PORT_OWNER|PORT_POWER),
 *     up to 4 simultaneous UHCI controllers sharing one 64 KB aligned DMA slab,
 *     and live hotplug detection.
 *   - Host test (HACKLIBC_HOST_TEST): virtual simulator modeling ICH6-M EHCI/UHCI,
 *     CSR8510/clone 0A12:0001 rev 8891 dongle, live FRNUM/PORTSC, and hotplug.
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

/* 64 KB aligned DMA slab split into 4 x 8 KB per-controller slices */
#define DMA_SLAB_BYTES      65536u
#define DMA_SLOT_STRIDE     0x2000u   /* 8 KB per UHCI controller (up to 4) */
#define DMA_OFF_FRAMELIST   0x0000u   /* 1024 * 4 = 4096 B */
#define DMA_OFF_QH_ASYNC    0x1000u   /* 16 B */
#define DMA_OFF_QH_INTR     0x1010u   /* 16 B */
#define DMA_OFF_QH_BULK_IN  0x1020u   /* 16 B */
#define DMA_OFF_QH_BULK_OUT 0x1030u   /* 16 B */
#define DMA_OFF_TD_CTRL     0x1100u   /* 32 B */
#define DMA_OFF_TD_INTR     0x1140u   /* 32 B */
#define DMA_OFF_TD_BULK_IN  0x1180u   /* 32 B */
#define DMA_OFF_CTRL_SETUP  0x1200u   /* 16 B */
#define DMA_OFF_CTRL_BUF    0x1300u   /* 1024 B */
#define DMA_OFF_INTR_BUF    0x1700u   /* 64 B */
#define DMA_OFF_BULK_IN_BUF 0x1740u   /* 64 B */
#define DMA_OFF_TD_BULK_OUT 0x1800u   /* 16 x 32 B = 512 B */
#define DMA_OFF_BULK_OUT_BUF 0x1A00u  /* 1024 B */
#define BULK_OUT_MAX_TDS    16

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

static uint32_t slot_ptr(const UhciState *st, int slot, uint32_t off) {
    return st->dma_base + ((uint32_t)(slot & 3) * DMA_SLOT_STRIDE) + off;
}

static int is_known_bt_vidpid(uint16_t vid, uint16_t pid) {
    if (vid == 0x0A12u && pid == 0x0001u) return 1; /* CSR8510 / clone */
    if (vid == 0x0A5Cu && pid == 0x201Eu) return 1; /* ThinkPad BMDC-3 */
    return 0;
}

static void ehci_refresh_one(UhciController *c) {
    if (!c || !c->is_ehci || c->ehci_bar0 == 0u) return;
    uint8_t cap_len = mmio_r8(c->ehci_bar0 + 0x00u);
    uint32_t op_base = c->ehci_bar0 + (uint32_t)cap_len;
    c->ehci_cf = mmio_r32(op_base + 0x40u);
    for (uint8_t p = 0; p < c->ehci_n_ports && p < 8u; p++) {
        c->ehci_portsc[p] = mmio_r32(op_base + 0x44u + (uint32_t)p * 4u);
    }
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
    uint32_t hcs = mmio_r32(bar0 + 0x04u);
    uint32_t hcc = mmio_r32(bar0 + 0x08u);
    uint8_t n_ports = (uint8_t)(hcs & 0x0Fu);
    if (n_ports > 8u) n_ports = 8u;
    c->ehci_n_ports = n_ports;
    c->ehci_ppc = (uint8_t)((hcs >> 4) & 1u);

    uint8_t eecp = (uint8_t)((hcc >> 8) & 0xFFu);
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

    /* Route ALL ports to companion UHCI controllers & keep 5V VBUS powered ON */
    mmio_w32(op_base + 0x40u, 0x00000000u);
    for (uint8_t p = 0; p < n_ports; p++) {
        mmio_w32(op_base + 0x44u + (uint32_t)p * 4u, (1u << 13) | (1u << 12));
    }
    g_os->sleep_ms(100);
    ehci_refresh_one(c);

    c->handoff_ok = 1u;
    ulog(st, "EHCI %04X:%04X CF=%u PPC=%u NP=%u -> UHCI route+PWR",
         c->vid, c->pid, (unsigned)(c->ehci_cf & 1u), c->ehci_ppc, c->ehci_n_ports);
}

static void uhci_reset_links(UhciState *st, int slot) {
    uint32_t *fl = (uint32_t *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_FRAMELIST);
    UhciQH *qh_async    = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_ASYNC);
    UhciQH *qh_intr     = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_INTR);
    UhciQH *qh_bulk_in  = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_BULK_IN);
    UhciQH *qh_bulk_out = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_BULK_OUT);

    qh_async->head_link    = slot_ptr(st, slot, DMA_OFF_QH_INTR) | UHCI_LP_QH;
    qh_async->elem_link    = UHCI_LP_TERM;
    qh_intr->head_link     = slot_ptr(st, slot, DMA_OFF_QH_BULK_IN) | UHCI_LP_QH;
    qh_intr->elem_link     = UHCI_LP_TERM;
    qh_bulk_in->head_link  = slot_ptr(st, slot, DMA_OFF_QH_BULK_OUT) | UHCI_LP_QH;
    qh_bulk_in->elem_link  = UHCI_LP_TERM;
    qh_bulk_out->head_link = UHCI_LP_TERM;
    qh_bulk_out->elem_link = UHCI_LP_TERM;

    uint32_t head = slot_ptr(st, slot, DMA_OFF_QH_ASYNC) | UHCI_LP_QH;
    for (int i = 0; i < 1024; i++) {
        fl[i] = head;
    }
}

static void uhci_refresh_one(UhciController *c) {
    if (!c || c->is_ehci || c->io_base == 0u) return;
    c->frnum     = inw((uint16_t)(c->io_base + UHCI_FRNUM));
    c->usbsts    = inw((uint16_t)(c->io_base + UHCI_USBSTS));
    c->portsc[0] = inw((uint16_t)(c->io_base + UHCI_PORTSC1));
    c->portsc[1] = inw((uint16_t)(c->io_base + UHCI_PORTSC2));
    c->ports_connected = (uint8_t)(((c->portsc[0] & 1u) ? 1u : 0u) |
                                   ((c->portsc[1] & 1u) ? 2u : 0u));
}

static int uhci_start_ctrl(UhciState *st, UhciController *c) {
    uint16_t io = c->io_base;
    int slot = (int)c->uhci_slot;
    if (io == 0u || slot < 0 || slot >= UHCI_MAX_SLOTS) return -1;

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

    uhci_reset_links(st, slot);
    outl((uint16_t)(io + UHCI_FRBASEADD), slot_ptr(st, slot, DMA_OFF_FRAMELIST));
    outw((uint16_t)(io + UHCI_USBCMD), 0x00C1u); /* MAXP | CF | RS */
    g_os->sleep_ms(100); /* attach debounce after GRESET */

    uhci_refresh_one(c);
    if (c->usbsts & 0x0020u) {
        ulog(st, "U%d %04X:%04X io=%04X halted (STS=%04X)", slot, c->vid, c->pid, io, c->usbsts);
        return -1;
    }
    c->running = 1u;
    return 0;
}

static void uhci_stop_ctrl(UhciState *st, UhciController *c) {
    if (!c || c->is_ehci || c->io_base == 0u) return;
    int slot = (int)c->uhci_slot;
    if (slot >= 0 && slot < UHCI_MAX_SLOTS && st->dma_base != 0u) {
        UhciQH *qh_async    = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_ASYNC);
        UhciQH *qh_intr     = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_INTR);
        UhciQH *qh_bulk_in  = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_BULK_IN);
        UhciQH *qh_bulk_out = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_BULK_OUT);
        qh_async->elem_link    = UHCI_LP_TERM;
        qh_intr->elem_link     = UHCI_LP_TERM;
        qh_bulk_in->elem_link  = UHCI_LP_TERM;
        qh_bulk_out->elem_link = UHCI_LP_TERM;
    }
    g_os->sleep_ms(20);
    outw((uint16_t)(c->io_base + UHCI_USBCMD), 0x0000u);
    outw((uint16_t)(c->io_base + UHCI_USBSTS), 0x003Fu);
    c->running = 0u;
}

static int uhci_wait_td(UhciState *st, int slot, UhciTD *td, uint32_t timeout_ms) {
    UhciQH *qh_async = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_ASYNC);
    uint32_t t0 = g_os->ticks_ms();
    uint32_t spins = 0u;

    while ((td->ctrl & UHCI_TD_ACTIVE) != 0u) {
        if ((g_os->ticks_ms() - t0) >= timeout_ms) {
            st->last_td_ctrl = td->ctrl;
            st->last_td_token = td->token;
            qh_async->elem_link = UHCI_LP_TERM;
            /* Wait >1 USB frame (~1.5 ms) so HC releases TD_CTRL before reuse */
            for (int u = 0; u < 1500; u++) io_delay();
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
        st->last_td_ctrl = td->ctrl;
        st->last_td_token = td->token;
        return -1;
    }
    return (int)td_actlen(td->ctrl);
}

static int uhci_run_single_td(UhciState *st, int slot, uint8_t pid, uint8_t addr, uint8_t ep,
                              uint8_t toggle, uint8_t low_speed, uint32_t buf_phys,
                              uint16_t len, uint32_t timeout_ms) {
    UhciQH *qh_async = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_ASYNC);
    UhciTD *td = (UhciTD *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_TD_CTRL);

    td->link = UHCI_LP_TERM;
    td->ctrl = UHCI_TD_ACTIVE | UHCI_TD_CERR3 | (low_speed ? UHCI_TD_LS : 0u);
    td->token = td_token(pid, addr, ep, toggle, len);
    td->buffer = (len == 0u) ? 0u : buf_phys;

    __asm__ volatile("" ::: "memory");
    qh_async->elem_link = slot_ptr(st, slot, DMA_OFF_TD_CTRL);
    return uhci_wait_td(st, slot, td, timeout_ms);
}

static uint16_t uhci_slot_io(const UhciState *st, int slot) {
    for (int i = 0; i < st->ctrl_count; i++) {
        if (!st->ctrls[i].is_ehci && (int)st->ctrls[i].uhci_slot == slot) {
            return st->ctrls[i].io_base;
        }
    }
    return 0u;
}

/* Phase-by-phase UHCI Control transfer (avoids SPD short-packet bug) */
static int uhci_control_xfer(UhciState *st, int slot, uint8_t addr, uint8_t mps, uint8_t low_speed,
                             const uint8_t setup8[8], uint8_t *data, uint16_t len,
                             int is_in, uint32_t timeout_ms, const char *tag) {
    if (mps == 0u) mps = 8u;
    uint16_t io = uhci_slot_io(st, slot);
    if (io != 0u) {
        outw((uint16_t)(io + UHCI_USBSTS), 0x003Fu); /* clear sticky status before transfer */
    }

    uint8_t *setup_buf = (uint8_t *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_CTRL_SETUP);
    uint8_t *data_buf  = (uint8_t *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_CTRL_BUF);
    memcpy(setup_buf, setup8, 8);

    /* SETUP phase (D=0) */
    int rc = uhci_run_single_td(st, slot, UHCI_PID_SETUP, addr, 0u, 0u, low_speed,
                                slot_ptr(st, slot, DMA_OFF_CTRL_SETUP), 8u, timeout_ms);
    if (rc < 0) {
        snprintf(st->last_fail_stage, sizeof(st->last_fail_stage), "%s:SET", tag ? tag : "CTL");
        return rc;
    }

    /* DATA phase (D toggles 1,0,1,...) */
    uint16_t done = 0u;
    uint8_t toggle = 1u;
    while (done < len) {
        uint16_t chunk = (uint16_t)(len - done);
        if (chunk > mps) chunk = mps;

        if (!is_in && data) {
            memcpy(data_buf, data + done, chunk);
        }
        rc = uhci_run_single_td(st, slot, is_in ? UHCI_PID_IN : UHCI_PID_OUT, addr, 0u,
                                toggle, low_speed, slot_ptr(st, slot, DMA_OFF_CTRL_BUF),
                                chunk, timeout_ms);
        if (rc < 0) {
            snprintf(st->last_fail_stage, sizeof(st->last_fail_stage), "%s:DAT", tag ? tag : "CTL");
            return rc;
        }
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
    rc = uhci_run_single_td(st, slot, st_pid, addr, 0u, 1u, low_speed, 0u, 0u, timeout_ms);
    if (rc < 0) {
        snprintf(st->last_fail_stage, sizeof(st->last_fail_stage), "%s:STA", tag ? tag : "CTL");
        return rc;
    }
    return (int)done;
}

static int uhci_reset_port(UhciController *c, int port, uint8_t *out_ls,
                           uint16_t *out_pre, uint16_t *out_post) {
    uint16_t portsc = (uint16_t)(c->io_base + (port ? UHCI_PORTSC2 : UHCI_PORTSC1));
    uint16_t v = inw(portsc);
    if (out_pre) *out_pre = v;
    if ((v & 0x0001u) == 0u) return 0;

    /* 1. Assert Port Reset (PR) for 50 ms */
    outw(portsc, 0x0200u);
    g_os->sleep_ms(50);

    /* 2. Clear PR and wait only ~50 us (MUST be <3 ms so device doesn't enter USB Suspend!) */
    outw(portsc, 0x0000u);
    for (int u = 0; u < 50; u++) io_delay();

    /* 3. Immediately clear CSC|PEDC and assert PED=1 so SOF packets start right away */
    outw(portsc, 0x000Au);
    io_delay();
    outw(portsc, 0x0004u);

    int enabled = 0;
    for (int i = 0; i < 20; i++) {
        for (int u = 0; u < 100; u++) io_delay();
        v = inw(portsc);
        if (v & 0x0004u) {
            enabled = 1;
            break;
        }
        outw(portsc, 0x0004u);
    }
    /* Clear any lingering CSC|PEDC while preserving PED */
    outw(portsc, (uint16_t)((v & 0x0004u) | 0x000Au));
    if (out_post) *out_post = v;
    if (!enabled) return -1;
    *out_ls = (uint8_t)((v & 0x0100u) ? 1u : 0u);
    /* 4. With PED=1 (SOFs flowing every 1 ms), wait 20 ms TRSTRCY recovery */
    g_os->sleep_ms(20);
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
    int slot = (int)st->ctrls[dev->ctrl_idx].uhci_slot;
    if (slot < 0 || slot >= UHCI_MAX_SLOTS) return;

    uint8_t ep = (uint8_t)(dev->ep_intr & 0x0Fu);
    uint16_t mps = dev->ep_intr_mps ? dev->ep_intr_mps : 16u;

    UhciQH *qh_intr = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_INTR);
    UhciTD *td = (UhciTD *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_TD_INTR);

    td->link = UHCI_LP_TERM;
    td->ctrl = UHCI_TD_ACTIVE | UHCI_TD_CERR3 | UHCI_TD_SPD | (dev->low_speed ? UHCI_TD_LS : 0u);
    td->token = td_token(UHCI_PID_IN, dev->addr, ep, st->intr_toggle, mps);
    td->buffer = slot_ptr(st, slot, DMA_OFF_INTR_BUF);

    __asm__ volatile("" ::: "memory");
    qh_intr->elem_link = slot_ptr(st, slot, DMA_OFF_TD_INTR);
    st->intr_armed = 1u;
}

static void uhci_arm_bulk_in(UhciState *st) {
    if (st->bt_dev_idx < 0 || st->bt_dev_idx >= st->dev_count) return;
    const UhciUsbDev *dev = &st->devs[st->bt_dev_idx];
    if (dev->ep_bulk_in == 0u) return;
    int slot = (int)st->ctrls[dev->ctrl_idx].uhci_slot;
    if (slot < 0 || slot >= UHCI_MAX_SLOTS) return;

    uint8_t ep = (uint8_t)(dev->ep_bulk_in & 0x0Fu);
    uint16_t mps = dev->ep_bulk_in_mps ? dev->ep_bulk_in_mps : 64u;

    UhciQH *qh_bi = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_BULK_IN);
    UhciTD *td = (UhciTD *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_TD_BULK_IN);

    td->link = UHCI_LP_TERM;
    td->ctrl = UHCI_TD_ACTIVE | UHCI_TD_CERR3 | UHCI_TD_SPD | (dev->low_speed ? UHCI_TD_LS : 0u);
    td->token = td_token(UHCI_PID_IN, dev->addr, ep, st->bulk_in_toggle, mps);
    td->buffer = slot_ptr(st, slot, DMA_OFF_BULK_IN_BUF);

    __asm__ volatile("" ::: "memory");
    qh_bi->elem_link = slot_ptr(st, slot, DMA_OFF_TD_BULK_IN);
    st->bulk_in_armed = 1u;
}

static int uhci_attach_bt_dev(UhciState *st, int dev_idx) {
    if (dev_idx < 0 || dev_idx >= st->dev_count) return -1;
    UhciUsbDev *bt = &st->devs[dev_idx];
    UhciController *owner = &st->ctrls[bt->ctrl_idx];
    int slot = (int)owner->uhci_slot;
    if (slot < 0 || slot >= UHCI_MAX_SLOTS || !owner->running) return -1;

    uint8_t cfg_val = bt->cfg_val ? bt->cfg_val : 1u;
    uint8_t setup_cfg[8] = { 0x00u, 0x09u, cfg_val, 0x00u, 0x00u, 0x00u, 0x00u, 0x00u };
    int rc = uhci_control_xfer(st, slot, bt->addr, bt->ep0_mps, bt->low_speed,
                               setup_cfg, NULL, 0u, 0, 300u, "SETCFG");
    if (rc < 0) {
        uhci_refresh_one(owner);
        ulog(st, "SET_CFG(%u) %s rc=%d TD=%08X STS=%04X",
             cfg_val, st->last_fail_stage, rc, st->last_td_ctrl, owner->usbsts);
        return -1;
    }
    g_os->sleep_ms(20);

    st->bt_dev_idx = dev_idx;
    st->active_ctrl_idx = bt->ctrl_idx;
    st->active_io = owner->io_base;
    st->intr_toggle = 0u;
    st->bulk_in_toggle = 0u;
    st->bulk_out_toggle = 0u;
    uhci_arm_intr(st);
    uhci_arm_bulk_in(st);

    ulog(st, "Attached BT HCI %04X:%04X (U%d P%d intr=%02X bo=%02X bi=%02X)",
         bt->vid, bt->pid, slot, bt->port, bt->ep_intr, bt->ep_bulk_out, bt->ep_bulk_in);
    return 0;
}

static int uhci_enum_port(UhciState *st, int ctrl_idx, int port, int mark_new) {
    UhciController *c = &st->ctrls[ctrl_idx];
    int slot = (int)c->uhci_slot;
    if (slot < 0 || slot >= UHCI_MAX_SLOTS || !c->running) return -1;

    uint8_t low_speed = 0u;
    uint16_t pre = 0u, post = 0u;
    int prs = uhci_reset_port(c, port, &low_speed, &pre, &post);
    uhci_refresh_one(c);
    if (prs == 0) return -1;
    if (prs < 0) {
        c->port_tried |= (uint8_t)(1u << port);
        ulog(st, "  U%d P%d: enable fail pre=%04X post=%04X", slot, port, pre, post);
        return -1;
    }
    if (st->dev_count >= UHCI_MAX_DEVS) return -1;

    uint8_t tmp[1024];
    uint8_t setup_dev8[8] = { 0x80u, 0x06u, 0x00u, 0x01u, 0x00u, 0x00u, 0x08u, 0x00u };
    int rc = uhci_control_xfer(st, slot, 0u, 8u, low_speed, setup_dev8, tmp, 8u, 1, 300u, "D8");
    if (rc < 8 && !low_speed) {
        /* Fallback: fresh reset + Windows-style 64-byte GET_DESC(18) */
        (void)uhci_reset_port(c, port, &low_speed, &pre, &post);
        uint8_t setup_dev18_0[8] = { 0x80u, 0x06u, 0x00u, 0x01u, 0x00u, 0x00u, 18u, 0x00u };
        rc = uhci_control_xfer(st, slot, 0u, 64u, low_speed, setup_dev18_0, tmp, 18u, 1, 350u, "D18F");
    }
    if (rc < 8) {
        c->port_tried |= (uint8_t)(1u << port);
        uhci_refresh_one(c);
        ulog(st, "  U%d P%d: %s rc=%d TD=%08X TOK=%08X STS=%04X FR=%04X",
             slot, port, st->last_fail_stage, rc, st->last_td_ctrl,
             st->last_td_token, c->usbsts, c->frnum);
        return -1;
    }
    uint8_t ep0_mps = tmp[7];
    if (ep0_mps != 8u && ep0_mps != 16u && ep0_mps != 32u && ep0_mps != 64u) {
        ep0_mps = 8u;
    }

    /* Windows-style clean reset right before SET_ADDRESS */
    (void)uhci_reset_port(c, port, &low_speed, &pre, &post);

    uint8_t addr = c->next_addr++;
    if (c->next_addr > 120u) c->next_addr = 1u;
    uint8_t setup_addr[8] = { 0x00u, 0x05u, addr, 0x00u, 0x00u, 0x00u, 0x00u, 0x00u };
    rc = uhci_control_xfer(st, slot, 0u, ep0_mps, low_speed, setup_addr, NULL, 0u, 0, 300u, "ADDR");
    if (rc < 0) {
        c->port_tried |= (uint8_t)(1u << port);
        uhci_refresh_one(c);
        ulog(st, "  U%d P%d: %s(%u) rc=%d TD=%08X TOK=%08X STS=%04X",
             slot, port, st->last_fail_stage, addr, rc,
             st->last_td_ctrl, st->last_td_token, c->usbsts);
        return -1;
    }
    g_os->sleep_ms(15);

    uint8_t setup_dev18[8] = { 0x80u, 0x06u, 0x00u, 0x01u, 0x00u, 0x00u, 18u, 0x00u };
    rc = uhci_control_xfer(st, slot, addr, ep0_mps, low_speed, setup_dev18, tmp, 18u, 1, 300u, "D18");
    if (rc < 18) {
        c->port_tried |= (uint8_t)(1u << port);
        uhci_refresh_one(c);
        ulog(st, "  U%d P%d: %s rc=%d TD=%08X TOK=%08X STS=%04X",
             slot, port, st->last_fail_stage, rc,
             st->last_td_ctrl, st->last_td_token, c->usbsts);
        return -1;
    }

    int dev_idx = st->dev_count++;
    UhciUsbDev *dev = &st->devs[dev_idx];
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
    dev->is_new    = (uint8_t)(mark_new ? 1u : 0u);
    c->port_dev_idx[port] = (int8_t)dev_idx;
    c->port_tried |= (uint8_t)(1u << port);

    if ((dev->dev_class == 0xE0u && dev->dev_sub == 0x01u && dev->dev_proto == 0x01u) ||
        is_known_bt_vidpid(dev->vid, dev->pid)) {
        dev->is_bt_hci = 1u;
    }

    uint8_t setup_cfg9[8] = { 0x80u, 0x06u, 0x00u, 0x02u, 0x00u, 0x00u, 9u, 0x00u };
    rc = uhci_control_xfer(st, slot, addr, ep0_mps, low_speed, setup_cfg9, tmp, 9u, 1, 300u, "CFG9");
    if (rc >= 9) {
        uint16_t wtot = (uint16_t)(tmp[2] | ((uint16_t)tmp[3] << 8));
        if (wtot > sizeof(tmp)) wtot = (uint16_t)sizeof(tmp);
        uint8_t setup_cfg[8] = {
            0x80u, 0x06u, 0x00u, 0x02u, 0x00u, 0x00u,
            (uint8_t)(wtot & 0xFFu), (uint8_t)(wtot >> 8)
        };
        rc = uhci_control_xfer(st, slot, addr, ep0_mps, low_speed, setup_cfg, tmp, wtot, 1, 450u, "CFG");
        if (rc >= 9) {
            uhci_parse_config(dev, tmp, rc);
        }
    }

    /* Fallback standard USB Bluetooth HCI endpoints if ConfigDesc failed */
    if (dev->is_bt_hci && dev->ep_intr == 0u) {
        dev->cfg_val = dev->cfg_val ? dev->cfg_val : 1u;
        dev->ep_intr = 0x81u;
        dev->ep_intr_mps = 16u;
        dev->ep_bulk_out = 0x02u;
        dev->ep_bulk_out_mps = 64u;
        dev->ep_bulk_in = 0x82u;
        dev->ep_bulk_in_mps = 64u;
        dev->fallback_eps = 1u;
    }

    const char *tag = "";
    if (dev->is_bt_hci) {
        tag = (dev->vid == 0x0A5Cu && dev->pid == 0x201Eu) ? " [BMDC-3]" : " [BT HCI]";
    } else if (dev->dev_class == 0x09u) {
        tag = " [HUB]";
    }
    ulog(st, "  U%d P%d %s %04X:%04X rev %04X %02X:%02X:%02X%s%s%s",
         slot, port, low_speed ? "LS" : "FS", dev->vid, dev->pid, dev->bcd_dev,
         dev->dev_class, dev->dev_sub, dev->dev_proto, tag,
         dev->fallback_eps ? " [fallback EPs]" : "",
         dev->is_new ? " *NEW*" : "");
    return dev_idx;
}

int uhci_probe_and_attach(UhciState *st, UhciLogFn log_fn, void *log_user) {
    memset(st, 0, sizeof(*st));
    st->bt_dev_idx = -1;
    st->active_ctrl_idx = -1;
    st->log_fn = log_fn;
    st->log_user = log_user;

    /* 1. Scan PCI buses 0..7 for EHCI (0C:03:20) and UHCI (0C:03:00) */
    int uhci_slot_seq = 0;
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
                c->uhci_slot = -1;
                c->next_addr = 1u;
                c->port_dev_idx[0] = -1;
                c->port_dev_idx[1] = -1;
                if (!c->is_ehci) {
                    /* CRITICAL: UHCI I/O base is in BAR4 (offset 0x20) */
                    uint32_t bar4 = pci_read32(bus, slot, fn, 0x20u);
                    if (bar4 & 1u) {
                        c->io_base = (uint16_t)(bar4 & 0xFFE0u);
                    }
                    if (uhci_slot_seq < UHCI_MAX_SLOTS) {
                        c->uhci_slot = (int8_t)(uhci_slot_seq++);
                    }
                }
            }
        }
    }

    ulog(st, "PCI scan: %d USB ctrl (%d UHCI slots)", st->ctrl_count, uhci_slot_seq);

    /* 2. EHCI BIOS handoff & CONFIGFLAG=0 + PORT_OWNER|PORT_POWER */
    for (int i = 0; i < st->ctrl_count; i++) {
        if (st->ctrls[i].is_ehci) {
            ehci_handoff_one(st, &st->ctrls[i]);
        }
    }

    /* 3. Allocate 4096-byte aligned 64 KB DMA slab (4 x 8 KB UHCI slices) */
    st->dma_raw = calloc(1, DMA_SLAB_BYTES + 4096u);
    if (!st->dma_raw) {
        ulog(st, "ERROR: DMA slab alloc failed");
        return -1;
    }
    uint32_t raw_addr = (uint32_t)(uintptr_t)st->dma_raw;
    st->dma_base = (raw_addr + 4095u) & ~4095u;

    /* 4. Start ALL UHCI controllers simultaneously & enumerate root ports */
    int best_bt = -1;
    for (int i = 0; i < st->ctrl_count; i++) {
        UhciController *c = &st->ctrls[i];
        if (c->is_ehci || c->uhci_slot < 0) continue;
        if (uhci_start_ctrl(st, c) != 0) continue;

        ulog(st, "U%d %04X:%04X io=%04X P0=%04X P1=%04X FR=%04X",
             (int)c->uhci_slot, c->vid, c->pid, c->io_base,
             c->portsc[0], c->portsc[1], c->frnum);

        for (int p = 0; p < 2; p++) {
            int idx = uhci_enum_port(st, i, p, 0);
            if (idx >= 0 && st->devs[idx].is_bt_hci) {
                int is_bmdc = (st->devs[idx].vid == 0x0A5Cu && st->devs[idx].pid == 0x201Eu);
                int best_bmdc = (best_bt >= 0 &&
                                 st->devs[best_bt].vid == 0x0A5Cu &&
                                 st->devs[best_bt].pid == 0x201Eu);
                if (best_bt < 0 || (best_bmdc && !is_bmdc)) {
                    best_bt = idx;
                }
            }
        }
    }

    if (best_bt < 0) {
        ulog(st, "No USB BT HCI found yet (live watch active)");
        return -1;
    }

    return uhci_attach_bt_dev(st, best_bt);
}

void uhci_watch_snapshot(UhciState *st) {
    if (!st) return;
    for (int i = 0; i < st->dev_count; i++) {
        st->devs[i].is_new = 0u;
    }
    for (int i = 0; i < st->ctrl_count; i++) {
        UhciController *c = &st->ctrls[i];
        if (c->is_ehci || !c->running) continue;
        uhci_refresh_one(c);
        c->port_base_conn = c->ports_connected;
        /* Allow retrying any currently-empty or failed port on next plug */
        for (int p = 0; p < 2; p++) {
            if (c->port_dev_idx[p] < 0) {
                c->port_tried &= (uint8_t)~(1u << p);
            }
        }
    }
    st->watching = 1u;
    ulog(st, "Watch New snapshot saved - plug in USB dongle now");
}

int uhci_poll_hotplug(UhciState *st) {
    if (!st) return 0;
    int changed = 0;
    int bt_attached = 0;

    for (int i = 0; i < st->ctrl_count; i++) {
        UhciController *c = &st->ctrls[i];
        if (c->is_ehci) {
            ehci_refresh_one(c);
            continue;
        }
        if (!c->running || c->uhci_slot < 0) continue;
        uhci_refresh_one(c);

        for (int p = 0; p < 2; p++) {
            uint16_t ps = c->portsc[p];
            int connected = (ps & 0x0001u) ? 1 : 0;
            int csc = (ps & 0x0002u) ? 1 : 0;

            /* Unplug detection */
            if (!connected && (c->port_dev_idx[p] >= 0 || (c->port_tried & (1u << p)))) {
                int old_idx = c->port_dev_idx[p];
                if (old_idx >= 0) {
                    ulog(st, "USB unplugged: U%d P%d", (int)c->uhci_slot, p);
                    if (old_idx == st->bt_dev_idx) {
                        st->bt_dev_idx = -1;
                        st->active_ctrl_idx = -1;
                        st->active_io = 0u;
                        st->intr_armed = 0u;
                    }
                    c->port_dev_idx[p] = -1;
                    changed = 1;
                }
                c->port_tried &= (uint8_t)~(1u << p);
            }

            /* New plug-in detection */
            if (connected && (c->port_dev_idx[p] < 0) &&
                (!(c->port_tried & (1u << p)) || csc)) {
                ulog(st, "*** NEW USB PLUG-IN U%d P%d (PORTSC=%04X) ***",
                     (int)c->uhci_slot, p, ps);
                g_os->sleep_ms(100);
                int idx = uhci_enum_port(st, i, p, 1);
                changed = 1;
                if (idx >= 0 && st->devs[idx].is_bt_hci && st->bt_dev_idx < 0) {
                    if (uhci_attach_bt_dev(st, idx) == 0) {
                        bt_attached = 1;
                    }
                }
            }
        }
    }

    if (bt_attached) return 2;
    return changed;
}

int uhci_hci_send_cmd(UhciState *st, const uint8_t *cmd, uint16_t len) {
    if (!st || st->bt_dev_idx < 0 || st->active_ctrl_idx < 0) return -1;
    const UhciUsbDev *bt = &st->devs[st->bt_dev_idx];
    int slot = (int)st->ctrls[bt->ctrl_idx].uhci_slot;
    if (slot < 0 || slot >= UHCI_MAX_SLOTS) return -1;
    uint8_t setup[8] = {
        0x20u, 0x00u, 0x00u, 0x00u,
        bt->bt_intf_num, 0x00u,
        (uint8_t)(len & 0xFFu), (uint8_t)(len >> 8)
    };
    return uhci_control_xfer(st, slot, bt->addr, bt->ep0_mps, bt->low_speed,
                             setup, (uint8_t *)(uintptr_t)cmd, len, 0, 500u, "HCI");
}

int uhci_hci_poll_intr(UhciState *st, uint8_t *out_pkt, uint16_t max_len, int *out_short_pkt) {
    if (out_short_pkt) *out_short_pkt = 0;
    if (!st || !st->intr_armed || st->bt_dev_idx < 0 || st->active_ctrl_idx < 0) return 0;

    const UhciUsbDev *bt = &st->devs[st->bt_dev_idx];
    int slot = (int)st->ctrls[bt->ctrl_idx].uhci_slot;
    if (slot < 0 || slot >= UHCI_MAX_SLOTS) return 0;

    UhciTD *td = (UhciTD *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_TD_INTR);
    uint32_t ctrl = td->ctrl;
    if (ctrl & UHCI_TD_ACTIVE) return 0;

    uint16_t mps = bt->ep_intr_mps ? bt->ep_intr_mps : 16u;
    if (ctrl & UHCI_TD_ERR_MASK) {
        st->last_td_ctrl = ctrl;
        st->intr_toggle ^= 1u;
        uhci_arm_intr(st);
        return -1;
    }

    uint32_t act = td_actlen(ctrl);
    uint16_t cp = (uint16_t)((act < max_len) ? act : max_len);
    if (cp > 0u) {
        memcpy(out_pkt, (const void *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_INTR_BUF), cp);
    }
    if (out_short_pkt && act < mps) {
        *out_short_pkt = 1;
    }
    st->intr_toggle ^= 1u;
    uhci_arm_intr(st);
    return (int)cp;
}

int uhci_hci_send_acl(UhciState *st, const uint8_t *acl, uint16_t len) {
    if (!st || !acl || len == 0u || len > 1024u) return -1;
    if (st->bt_dev_idx < 0 || st->active_ctrl_idx < 0) return -1;

    const UhciUsbDev *bt = &st->devs[st->bt_dev_idx];
    if (bt->ep_bulk_out == 0u) return -1;
    int slot = (int)st->ctrls[bt->ctrl_idx].uhci_slot;
    if (slot < 0 || slot >= UHCI_MAX_SLOTS) return -1;

    uint8_t ep = (uint8_t)(bt->ep_bulk_out & 0x0Fu);
    uint16_t mps = bt->ep_bulk_out_mps ? bt->ep_bulk_out_mps : 64u;

    uint8_t *buf = (uint8_t *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_BULK_OUT_BUF);
    memcpy(buf, acl, len);

    UhciQH *qh_bo = (UhciQH *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_QH_BULK_OUT);
    UhciTD *tds = (UhciTD *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_TD_BULK_OUT);

    int n = 0;
    uint16_t off = 0u;
    uint8_t tok_tog = st->bulk_out_toggle;
    while (off < len && n < BULK_OUT_MAX_TDS) {
        uint16_t chunk = (uint16_t)(len - off);
        if (chunk > mps) chunk = mps;
        int is_last = ((uint16_t)(off + chunk) >= len) || (n + 1 >= BULK_OUT_MAX_TDS);
        uint32_t next_phys = slot_ptr(st, slot, DMA_OFF_TD_BULK_OUT + (uint32_t)(n + 1) * 32u);
        tds[n].link = is_last ? UHCI_LP_TERM : (next_phys | UHCI_LP_DEPTH);
        tds[n].ctrl = UHCI_TD_ACTIVE | UHCI_TD_CERR3 | (bt->low_speed ? UHCI_TD_LS : 0u);
        tds[n].token = td_token(UHCI_PID_OUT, bt->addr, ep, tok_tog, chunk);
        tds[n].buffer = slot_ptr(st, slot, DMA_OFF_BULK_OUT_BUF + off);
        tok_tog ^= 1u;
        off = (uint16_t)(off + chunk);
        n++;
    }
    if (n == 0) return -1;

    __asm__ volatile("" ::: "memory");
    qh_bo->elem_link = slot_ptr(st, slot, DMA_OFF_TD_BULK_OUT);

    uint32_t t0 = g_os->ticks_ms();
    uint32_t spins = 0u;
    int err = 0;
    while (1) {
        int all_done = 1;
        for (int i = 0; i < n; i++) {
            uint32_t c = tds[i].ctrl;
            if (c & UHCI_TD_ERR_MASK) {
                st->last_td_ctrl = c;
                st->last_td_token = tds[i].token;
                err = -1;
                all_done = 1;
                break;
            }
            if (c & UHCI_TD_ACTIVE) {
                all_done = 0;
                break;
            }
        }
        if (all_done) break;
        if ((g_os->ticks_ms() - t0) >= 200u) {
            err = -2;
            break;
        }
        io_delay();
        spins++;
        if (spins > 2000u) {
            g_os->sleep_ms(10);
        }
    }

    qh_bo->elem_link = UHCI_LP_TERM;
    if (err == -2) {
        for (int u = 0; u < 1500; u++) io_delay();
    }

    /* Advance bulk_out_toggle only by cleanly completed TDs */
    for (int i = 0; i < n; i++) {
        uint32_t c = tds[i].ctrl;
        if ((c & (UHCI_TD_ACTIVE | UHCI_TD_ERR_MASK)) == 0u) {
            st->bulk_out_toggle ^= 1u;
        } else {
            break;
        }
    }

    return err ? err : (int)off;
}

int uhci_hci_poll_acl(UhciState *st, uint8_t *out_pkt, uint16_t max_len) {
    if (!st || !st->bulk_in_armed || st->bt_dev_idx < 0 || st->active_ctrl_idx < 0) return 0;
    const UhciUsbDev *bt = &st->devs[st->bt_dev_idx];
    int slot = (int)st->ctrls[bt->ctrl_idx].uhci_slot;
    if (slot < 0 || slot >= UHCI_MAX_SLOTS) return 0;

    UhciTD *td = (UhciTD *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_TD_BULK_IN);
    uint32_t ctrl = td->ctrl;
    if (ctrl & UHCI_TD_ACTIVE) return 0;

    if (ctrl & UHCI_TD_ERR_MASK) {
        st->last_td_ctrl = ctrl;
        st->last_td_token = td->token;
        st->bulk_in_toggle ^= 1u;
        uhci_arm_bulk_in(st);
        return -1;
    }

    uint32_t act = td_actlen(ctrl);
    uint16_t cp = (uint16_t)((act < max_len) ? act : max_len);
    if (cp > 0u) {
        memcpy(out_pkt, (const void *)(uintptr_t)slot_ptr(st, slot, DMA_OFF_BULK_IN_BUF), cp);
    }
    st->bulk_in_toggle ^= 1u;
    uhci_arm_bulk_in(st);
    return (int)cp;
}

void uhci_shutdown(UhciState *st) {
    if (!st) return;
    for (int i = 0; i < st->ctrl_count; i++) {
        if (!st->ctrls[i].is_ehci && st->ctrls[i].running) {
            uhci_stop_ctrl(st, &st->ctrls[i]);
        }
    }
    st->active_ctrl_idx = -1;
    st->active_io = 0u;
    st->bt_dev_idx = -1;
    st->intr_armed = 0u;
    st->bulk_in_armed = 0u;
    if (st->dma_raw) {
        free(st->dma_raw);
        st->dma_raw = NULL;
        st->dma_base = 0u;
    }
}

#else /* HACKLIBC_HOST_TEST */

/* ==========================================================================
 * Host-Test Virtual ICH6-M UHCI + EHCI + Hotplug CSR8510/Clone Simulator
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
    evt[2] = 1u;
    evt[3] = (uint8_t)(opcode & 0xFFu);
    evt[4] = (uint8_t)(opcode >> 8);
    if (plen > 0u && payload) memcpy(evt + 5, payload, plen);
    sim_push_evt(st, evt, (uint16_t)(5u + plen));
}

static void sim_push_cmd_status(UhciState *st, uint16_t opcode, uint8_t status) {
    uint8_t evt[6] = { 0x0Fu, 4u, status, 1u, (uint8_t)(opcode & 0xFFu), (uint8_t)(opcode >> 8) };
    sim_push_evt(st, evt, 6u);
}

static void sim_emit_inquiry_results(UhciState *st) {
    /* Device 1: Extended Inquiry Result (0x2F) - JBL Flip 6 w/ A2DP Sink UUID 0x110B */
    uint8_t eir[257];
    memset(eir, 0, sizeof(eir));
    eir[0] = 0x2Fu;
    eir[1] = 255u;
    eir[2] = 1u;
    eir[3] = 0xAAu; eir[4] = 0x55u; eir[5] = 0x44u;
    eir[6] = 0x33u; eir[7] = 0x22u; eir[8] = 0x11u;
    eir[9] = 0x01u; eir[10] = 0x00u;
    eir[11] = 0x14u; eir[12] = 0x04u; eir[13] = 0x24u;
    eir[14] = 0x00u; eir[15] = 0x12u;
    eir[16] = (uint8_t)(int8_t)(-54);
    const char *nm = "JBL Flip 6";
    uint8_t nlen = (uint8_t)strlen(nm);
    int p = 17;
    eir[p++] = (uint8_t)(1u + nlen);
    eir[p++] = 0x09u;
    memcpy(eir + p, nm, nlen);
    p += nlen;
    eir[p++] = 3u;
    eir[p++] = 0x03u;
    eir[p++] = 0x0Bu;
    eir[p++] = 0x11u;
    sim_push_evt(st, eir, 257u);

    /* Device 2: Inquiry Result with RSSI (0x22) - unnamed Sony WH-1000XM5 */
    uint8_t ir[17];
    ir[0] = 0x22u;
    ir[1] = 15u;
    ir[2] = 1u;
    ir[3] = 0xC1u; ir[4] = 0x3Bu; ir[5] = 0x17u;
    ir[6] = 0xCCu; ir[7] = 0x92u; ir[8] = 0x88u;
    ir[9] = 0x01u; ir[10] = 0x00u;
    ir[11] = 0x18u; ir[12] = 0x04u; ir[13] = 0x24u;
    ir[14] = 0x00u; ir[15] = 0x20u;
    ir[16] = (uint8_t)(int8_t)(-67);
    sim_push_evt(st, ir, 17u);

    uint8_t done[3] = { 0x01u, 1u, 0x00u };
    sim_push_evt(st, done, 3u);
}

static void sim_fill_bt_dev(UhciUsbDev *bt, int ctrl_idx, int port, uint8_t addr, uint8_t is_new) {
    memset(bt, 0, sizeof(*bt));
    bt->ctrl_idx = ctrl_idx;
    bt->port = port;
    bt->addr = addr;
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
    bt->is_new = is_new;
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
    st->ctrls[0].uhci_slot = 0;
    st->ctrls[0].next_addr = 2u;
    st->ctrls[0].frnum = 0x0100u;
    st->ctrls[0].usbsts = 0x0000u;
    st->ctrls[0].portsc[0] = 0x0095u;
    st->ctrls[0].portsc[1] = 0x0080u;
    st->ctrls[0].ports_connected = 1u;
    st->ctrls[0].port_dev_idx[0] = 0;
    st->ctrls[0].port_dev_idx[1] = -1;

    st->ctrls[1].bus = 0; st->ctrls[1].slot = 29; st->ctrls[1].func = 7;
    st->ctrls[1].vid = 0x8086u; st->ctrls[1].pid = 0x265Cu;
    st->ctrls[1].is_ehci = 1u; st->ctrls[1].handoff_ok = 1u;
    st->ctrls[1].uhci_slot = -1;
    st->ctrls[1].ehci_n_ports = 8u;
    st->ctrls[1].ehci_ppc = 1u;
    st->ctrls[1].ehci_cf = 0u;
    for (int p = 0; p < 8; p++) st->ctrls[1].ehci_portsc[p] = 0x3000u;

    st->dev_count = 1;
    sim_fill_bt_dev(&st->devs[0], 0, 0, 1u, 0u);

    ulog(st, "[SIM] PCI scan: 2 USB ctrl (1 UHCI slots)");
    ulog(st, "[SIM] EHCI 8086:265C CF=0 PPC=1 NP=8 -> UHCI route+PWR");
    ulog(st, "[SIM] U0 8086:2658 io=4020 P0=0095 P1=0080 FR=0100");
    ulog(st, "  U0 P0 FS 0A12:0001 rev 8891 E0:01:01 [BT HCI]");
    ulog(st, "Attached BT HCI 0A12:0001 (U0 P0 cfg=1 intr=0x81/16)");
    return 0;
}

void uhci_watch_snapshot(UhciState *st) {
    if (!st) return;
    for (int i = 0; i < st->dev_count; i++) st->devs[i].is_new = 0u;
    st->ctrls[0].port_base_conn = st->ctrls[0].ports_connected;
    /* Simulate unplugging old P0 and plugging new BT dongle into P1 on next poll */
    st->ctrls[0].port_dev_idx[1] = -1;
    st->ctrls[0].portsc[1] = 0x0080u;
    st->watching = 1u;
    st->sim_hotplug_armed = 1u;
    ulog(st, "Watch New snapshot saved - plug in USB dongle now");
}

int uhci_poll_hotplug(UhciState *st) {
    if (!st) return 0;
    st->ctrls[0].frnum = (uint16_t)((st->ctrls[0].frnum + 250u) & 0x07FFu);

    if (st->sim_hotplug_armed && st->dev_count < UHCI_MAX_DEVS) {
        st->sim_hotplug_armed = 0u;
        st->ctrls[0].portsc[1] = 0x0095u;
        st->ctrls[0].ports_connected |= 2u;
        int idx = st->dev_count++;
        sim_fill_bt_dev(&st->devs[idx], 0, 1, 2u, 1u);
        st->ctrls[0].port_dev_idx[1] = (int8_t)idx;
        st->bt_dev_idx = idx;
        st->active_ctrl_idx = 0;
        st->active_io = st->ctrls[0].io_base;
        st->intr_armed = 1u;
        ulog(st, "*** NEW USB PLUG-IN U0 P1 (PORTSC=0095) ***");
        ulog(st, "  U0 P1 FS 0A12:0001 rev 8891 E0:01:01 [BT HCI] *NEW*");
        return 2;
    }
    return 0;
}

int uhci_hci_send_cmd(UhciState *st, const uint8_t *cmd, uint16_t len) {
    if (!st || !cmd || len < 3u) return -1;
    uint16_t opcode = (uint16_t)(cmd[0] | ((uint16_t)cmd[1] << 8));

    switch (opcode) {
        case 0x0C03u: {
            uint8_t p[1] = { 0x00u };
            sim_push_cmd_complete(st, opcode, p, 1u);
            break;
        }
        case 0x1001u: {
            uint8_t p[9] = { 0x00u, 0x06u, 0xBBu, 0x22u, 0x06u, 0x0Au, 0x00u, 0xBBu, 0x22u };
            sim_push_cmd_complete(st, opcode, p, 9u);
            break;
        }
        case 0x1009u: {
            uint8_t p[7] = { 0x00u, 0x13u, 0x71u, 0xDAu, 0x7Du, 0x1Au, 0x00u };
            sim_push_cmd_complete(st, opcode, p, 7u);
            break;
        }
        case 0x1003u: {
            uint8_t p[9] = { 0x00u, 0xFFu, 0xFEu, 0x8Fu, 0xFEu, 0xDBu, 0xFFu, 0x7Bu, 0x87u };
            sim_push_cmd_complete(st, opcode, p, 9u);
            break;
        }
        case 0x1005u: {
            uint8_t p[8] = { 0x00u, 0xFDu, 0x03u, 64u, 8u, 0x00u, 1u, 0x00u };
            sim_push_cmd_complete(st, opcode, p, 8u);
            break;
        }
        case 0x0C01u:
        case 0x0C13u: /* Write_Local_Name */
        case 0x0C24u: /* Write_Class_Of_Device */
        case 0x0C45u:
        case 0x0C56u: {
            uint8_t p[1] = { 0x00u };
            sim_push_cmd_complete(st, opcode, p, 1u);
            break;
        }
        case 0x0405u: { /* Create_Connection */
            if (len >= 9u) memcpy(st->sim_peer_bd, cmd + 3, 6);
            sim_push_cmd_status(st, opcode, 0x00u);
            uint8_t cc[13] = {
                0x03u, 11u, 0x00u,
                0x0Cu, 0x00u, /* handle 0x000C */
                st->sim_peer_bd[0], st->sim_peer_bd[1], st->sim_peer_bd[2],
                st->sim_peer_bd[3], st->sim_peer_bd[4], st->sim_peer_bd[5],
                0x01u, 0x00u /* ACL, enc=0 */
            };
            sim_push_evt(st, cc, 13u);
            break;
        }
        case 0x0411u: { /* Authentication_Requested */
            sim_push_cmd_status(st, opcode, 0x00u);
            uint8_t lkr[8] = {
                0x17u, 6u,
                st->sim_peer_bd[0], st->sim_peer_bd[1], st->sim_peer_bd[2],
                st->sim_peer_bd[3], st->sim_peer_bd[4], st->sim_peer_bd[5]
            };
            sim_push_evt(st, lkr, 8u);
            break;
        }
        case 0x040Bu: { /* Link_Key_Request_Reply */
            uint8_t p[7] = {
                0x00u,
                st->sim_peer_bd[0], st->sim_peer_bd[1], st->sim_peer_bd[2],
                st->sim_peer_bd[3], st->sim_peer_bd[4], st->sim_peer_bd[5]
            };
            sim_push_cmd_complete(st, opcode, p, 7u);
            uint8_t ac[5] = { 0x06u, 3u, 0x00u, 0x0Cu, 0x00u };
            sim_push_evt(st, ac, 5u);
            break;
        }
        case 0x040Cu: { /* Link_Key_Request_Negative_Reply -> SSP IO Cap Req */
            uint8_t p[7] = {
                0x00u,
                st->sim_peer_bd[0], st->sim_peer_bd[1], st->sim_peer_bd[2],
                st->sim_peer_bd[3], st->sim_peer_bd[4], st->sim_peer_bd[5]
            };
            sim_push_cmd_complete(st, opcode, p, 7u);
            uint8_t iocr[8] = {
                0x31u, 6u,
                st->sim_peer_bd[0], st->sim_peer_bd[1], st->sim_peer_bd[2],
                st->sim_peer_bd[3], st->sim_peer_bd[4], st->sim_peer_bd[5]
            };
            sim_push_evt(st, iocr, 8u);
            break;
        }
        case 0x042Bu: { /* IO_Capability_Request_Reply -> User Confirmation Req */
            uint8_t p[7] = {
                0x00u,
                st->sim_peer_bd[0], st->sim_peer_bd[1], st->sim_peer_bd[2],
                st->sim_peer_bd[3], st->sim_peer_bd[4], st->sim_peer_bd[5]
            };
            sim_push_cmd_complete(st, opcode, p, 7u);
            uint8_t ucr[12] = {
                0x33u, 10u,
                st->sim_peer_bd[0], st->sim_peer_bd[1], st->sim_peer_bd[2],
                st->sim_peer_bd[3], st->sim_peer_bd[4], st->sim_peer_bd[5],
                0x39u, 0x30u, 0x00u, 0x00u
            };
            sim_push_evt(st, ucr, 12u);
            break;
        }
        case 0x042Cu: { /* User_Confirmation_Request_Reply -> SSP + Link Key + Auth OK */
            uint8_t p[7] = {
                0x00u,
                st->sim_peer_bd[0], st->sim_peer_bd[1], st->sim_peer_bd[2],
                st->sim_peer_bd[3], st->sim_peer_bd[4], st->sim_peer_bd[5]
            };
            sim_push_cmd_complete(st, opcode, p, 7u);
            uint8_t sspc[9] = {
                0x36u, 7u, 0x00u,
                st->sim_peer_bd[0], st->sim_peer_bd[1], st->sim_peer_bd[2],
                st->sim_peer_bd[3], st->sim_peer_bd[4], st->sim_peer_bd[5]
            };
            sim_push_evt(st, sspc, 9u);
            uint8_t lkn[25] = {
                0x18u, 23u,
                st->sim_peer_bd[0], st->sim_peer_bd[1], st->sim_peer_bd[2],
                st->sim_peer_bd[3], st->sim_peer_bd[4], st->sim_peer_bd[5],
                0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
                0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x01,
                0x04u /* Unauthenticated Combination Key */
            };
            sim_push_evt(st, lkn, 25u);
            uint8_t ac[5] = { 0x06u, 3u, 0x00u, 0x0Cu, 0x00u };
            sim_push_evt(st, ac, 5u);
            break;
        }
        case 0x0413u: { /* Set_Connection_Encryption */
            sim_push_cmd_status(st, opcode, 0x00u);
            uint8_t ec[6] = { 0x08u, 4u, 0x00u, 0x0Cu, 0x00u, 0x01u };
            sim_push_evt(st, ec, 6u);
            break;
        }
        case 0x0406u: { /* Disconnect */
            sim_push_cmd_status(st, opcode, 0x00u);
            uint8_t dc[6] = { 0x05u, 4u, 0x00u, 0x0Cu, 0x00u, 0x16u };
            sim_push_evt(st, dc, 6u);
            break;
        }
        case 0x0401u: {
            sim_push_cmd_status(st, opcode, 0x00u);
            st->sim_inq_pending = 1u;
            st->sim_inq_due_ms = g_os->ticks_ms() + 30u;
            break;
        }
        case 0x0402u: {
            st->sim_inq_pending = 0u;
            uint8_t p[1] = { 0x00u };
            sim_push_cmd_complete(st, opcode, p, 1u);
            break;
        }
        case 0x0419u: {
            sim_push_cmd_status(st, opcode, 0x00u);
            if (len >= 9u) memcpy(st->sim_rnr_addr, cmd + 3, 6);
            st->sim_rnr_pending = 1u;
            st->sim_rnr_due_ms = g_os->ticks_ms() + 20u;
            break;
        }
        default: {
            uint8_t p[1] = { 0x01u };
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
        rnr[0] = 0x07u;
        rnr[1] = 255u;
        rnr[2] = 0x00u;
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

static void sim_push_acl(UhciState *st, uint16_t cid, const uint8_t *payload, uint16_t plen) {
    int next = (st->sim_acl_tail + 1) & 31;
    if (next == st->sim_acl_head) return;
    if (plen > 116u) plen = 116u;
    uint8_t *b = st->sim_acl_q[st->sim_acl_tail];
    uint16_t l2_total = (uint16_t)(4u + plen);
    b[0] = 0x0Cu; b[1] = 0x20u; /* handle 0x000C, PB=2 (start) */
    b[2] = (uint8_t)(l2_total & 0xFFu); b[3] = (uint8_t)(l2_total >> 8);
    b[4] = (uint8_t)(plen & 0xFFu);     b[5] = (uint8_t)(plen >> 8);
    b[6] = (uint8_t)(cid & 0xFFu);      b[7] = (uint8_t)(cid >> 8);
    if (plen > 0u && payload) memcpy(b + 8, payload, plen);
    st->sim_acl_len[st->sim_acl_tail] = (uint16_t)(8u + plen);
    st->sim_acl_tail = next;
}

int uhci_hci_send_acl(UhciState *st, const uint8_t *acl, uint16_t len) {
    if (!st || !acl || len < 8u) return -1;

    /* Always replenish 1 ACL packet credit */
    uint8_t nocp[7] = { 0x13u, 5u, 1u, 0x0Cu, 0x00u, 1u, 0x00u };
    sim_push_evt(st, nocp, 7u);

    uint16_t l2_len = (uint16_t)(acl[4] | ((uint16_t)acl[5] << 8));
    uint16_t cid    = (uint16_t)(acl[6] | ((uint16_t)acl[7] << 8));
    const uint8_t *p = acl + 8;
    if (8u + l2_len > len) l2_len = (uint16_t)(len - 8u);

    if (cid == 0x0001u && l2_len >= 4u) {
        /* L2CAP Signaling */
        uint8_t code = p[0];
        uint8_t id   = p[1];
        if (code == 0x02u && l2_len >= 8u) { /* ConnReq */
            uint16_t psm  = (uint16_t)(p[4] | ((uint16_t)p[5] << 8));
            uint16_t scid = (uint16_t)(p[6] | ((uint16_t)p[7] << 8));
            if (psm == 0x0019u) {
                uint16_t dcid = (scid == 0x0040u) ? 0x0050u : 0x0051u;
                if (dcid == 0x0050u) st->sim_sig_scid = scid;
                else st->sim_media_scid = scid;

                /* Pending (0x0001) then Success (0x0000) to test real speaker behavior */
                uint8_t rsp1[12] = {
                    0x03u, id, 8u, 0u,
                    (uint8_t)dcid, (uint8_t)(dcid >> 8),
                    (uint8_t)scid, (uint8_t)(scid >> 8),
                    0x01u, 0x00u, 0x00u, 0x00u
                };
                sim_push_acl(st, 0x0001u, rsp1, 12u);
                uint8_t rsp2[12] = {
                    0x03u, id, 8u, 0u,
                    (uint8_t)dcid, (uint8_t)(dcid >> 8),
                    (uint8_t)scid, (uint8_t)(scid >> 8),
                    0x00u, 0x00u, 0x00u, 0x00u
                };
                sim_push_acl(st, 0x0001u, rsp2, 12u);
                /* Also send speaker-initiated ConfigReq (MTU=672) */
                uint8_t creq[12] = {
                    0x04u, ++st->sim_sig_id, 8u, 0u,
                    (uint8_t)scid, (uint8_t)(scid >> 8),
                    0x00u, 0x00u,
                    0x01u, 0x02u, 0xA0u, 0x02u
                };
                sim_push_acl(st, 0x0001u, creq, 12u);
            }
        } else if (code == 0x04u && l2_len >= 8u) { /* ConfigReq */
            uint16_t dcid = (uint16_t)(p[4] | ((uint16_t)p[5] << 8));
            uint16_t scid = (dcid == 0x0050u) ? st->sim_sig_scid : st->sim_media_scid;
            uint8_t crsp[10] = {
                0x05u, id, 6u, 0u,
                (uint8_t)scid, (uint8_t)(scid >> 8),
                0x00u, 0x00u, 0x00u, 0x00u
            };
            sim_push_acl(st, 0x0001u, crsp, 10u);
        } else if (code == 0x06u && l2_len >= 8u) { /* DisconnReq */
            uint8_t drsp[8] = { 0x07u, id, 4u, 0u, p[4], p[5], p[6], p[7] };
            sim_push_acl(st, 0x0001u, drsp, 8u);
        }
    } else if (cid == 0x0050u && l2_len >= 2u) {
        /* AVDTP Signaling */
        uint8_t label = (uint8_t)(p[0] & 0xF0u);
        uint8_t sig   = (uint8_t)(p[1] & 0x3Fu);
        if (sig == 0x01u) { /* DISCOVER */
            uint8_t r[4] = { (uint8_t)(label | 0x02u), 0x01u, (uint8_t)(1u << 2), 0x08u };
            sim_push_acl(st, st->sim_sig_scid, r, 4u);
        } else if (sig == 0x02u) { /* GET_CAPABILITIES */
            uint8_t r[12] = {
                (uint8_t)(label | 0x02u), 0x02u,
                0x01u, 0x00u,                         /* Media Transport */
                0x07u, 0x06u, 0x00u, 0x00u,           /* Media Codec: Audio, SBC */
                0x3Fu, 0xFFu, 2u, 53u                 /* 44.1/48k, Stereo/JS, 16blk, 8sb, bp 2..53 */
            };
            sim_push_acl(st, st->sim_sig_scid, r, 12u);
        } else if (sig == 0x03u || sig == 0x06u || sig == 0x07u || sig == 0x08u || sig == 0x09u) {
            uint8_t r[2] = { (uint8_t)(label | 0x02u), sig };
            sim_push_acl(st, st->sim_sig_scid, r, 2u);
        }
    } else if (cid == 0x0051u && l2_len > 14u) {
        /* AVDTP Media (12-byte RTP + 1-byte SBC header + SBC frames) */
        st->sim_media_pkts++;
        const uint8_t *sbc = p + 13;
        uint16_t sbc_len = (uint16_t)(l2_len - 13u);
        if (st->sim_last_sbc_len == 0u && sbc_len >= 4u && sbc[0] == 0x9Cu) {
            if (sbc_len > sizeof(st->sim_last_sbc)) sbc_len = (uint16_t)sizeof(st->sim_last_sbc);
            memcpy(st->sim_last_sbc, sbc, sbc_len);
            st->sim_last_sbc_len = sbc_len;
        }
    }
    return (int)len;
}

int uhci_hci_poll_acl(UhciState *st, uint8_t *out_pkt, uint16_t max_len) {
    if (!st || st->sim_acl_head == st->sim_acl_tail) return 0;
    uint16_t len = st->sim_acl_len[st->sim_acl_head];
    uint16_t cp = (len < max_len) ? len : max_len;
    if (cp > 0u) memcpy(out_pkt, st->sim_acl_q[st->sim_acl_head], cp);
    st->sim_acl_head = (st->sim_acl_head + 1) & 31;
    return (int)cp;
}

void uhci_shutdown(UhciState *st) {
    if (!st) return;
    st->sim_inq_pending = 0u;
    st->sim_rnr_pending = 0u;
    st->sim_hotplug_armed = 0u;
    st->active_ctrl_idx = -1;
    st->active_io = 0u;
    st->bt_dev_idx = -1;
}

#endif /* HACKLIBC_HOST_TEST */
