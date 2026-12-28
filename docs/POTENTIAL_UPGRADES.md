# HackOS Potential Upgrades & Roadmap Tracker

A living document tracking planned upgrades, active priorities, and future ideas for HackOS (`v0.21+`).

## Status Legend
- `[ ]` Planned
- `[~]` In Progress
- `[x]` Done

| # | Upgrade | Status | Target |
|---|---|---|---|
| 1 | Kernel USB Subsystem (UHCI/EHCI, Mass Storage, HID, Shared BT) | `[x]` Done | `v0.21.0` |
| 3 | Non-Blocking Async Networking & Dirty-Rect Compositor | `[x]` Done | `v0.21.0` |
| 2 | ThinkPad X41T ACPI Power, Thermal & Tablet Mode | `[ ]` Planned (Next) | `v0.23` |
| 4 | Daily-Driver NetSurf & Crisp TrueType Typography | `[x]` Done | `v0.22.0` |
| 5 | Self-Hosting On-Device Development (HackStudio + `/SDK/`) | `[ ]` Backlog | `v0.23` |
| 6 | Flagship Showcase Apps & Unified OS/Package Updater Hub | `[ ]` Backlog | `v0.23+` |

---

## Completed — `v0.21.0` Roadmap

### #1. Kernel USB Subsystem (Flash Drives + HID + Shared Bluetooth)
Promoted the proven UHCI/EHCI controller code into a shared kernel-level USB stack so multiple devices coexist reliably on the ThinkPad X41T (Intel ICH6-M) and QEMU.

- `[x]` **Core Host Controller Driver (`src/kernel/usb.asm`):**
  - EHCI port-power routing & UHCI reset/PED/TD scheduling in Ring 0.
  - Device enumeration (`GET_DESCRIPTOR`, `SET_ADDRESS`, `SET_CONFIGURATION`), endpoint tracking, and hotplug polling via `usb_poll`.
  - Control, bulk, and interrupt transfers with error recovery and timeouts.
- `[x]` **USB Bulk-Only Mass Storage (`src/kernel/usb_msc.asm`):**
  - BOT (CBW/CSW) + SCSI commands (`INQUIRY`, `TEST UNIT READY`, `REQUEST SENSE`, `READ CAPACITY(10)`, `READ(10)`, `WRITE(10)`).
  - Registered connected FAT32 flash drives (`us0`..`us3`) into `src/kernel/ata.asm`, `src/kernel/disk_mgr.asm`, and `src/kernel/fs.asm` alongside ATA/ATAPI slots (`mount usb0`).
  - Hotplug detection, flush/unmount support in **Disk Manager**.
- `[x]` **USB HID Class Driver (`src/kernel/usb_hid.asm`):**
  - Boot-protocol **USB mice**, **USB keyboards**, and basic **gamepad** support feeding into `ps2_inject_key` / `ps2_inject_mouse`.
- `[x]` **Shared USB ABI for Bluetooth (`src/kernel/abi.asm`, `sdk/hackos_abi.h`):**
  - Exposed `abi_usb_ctl` (HackABI v3 entry 63) for controller/device counts, device info, and rescan.
- `[x]` **Diagnostics & Verification:**
  - Live `USB: <devs>/<ctrls>` telemetry in **System Diagnostics** and Terminal `lsusb`.
  - Verified under QEMU (`piix3-usb-uhci` + `usb-storage` FAT32 image reading `HELLOUSB.TXT` via `mount usb0` and Diagnostics **Disks** tab showing `us0`).

---

### #3. True Non-Blocking Networking & Dirty-Rect Compositor
Delivered non-blocking async HTTP and partial-screen dirty-rectangle rendering across HackOS.

- `[x]` **Async HTTP Worker Pipeline (`src/kernel/async_net.asm`, `src/kernel/net.asm`, `src/kernel/vmm.asm`, `src/kernel/abi.asm`):**
  - Added dedicated `"net-worker"` kernel thread with an 8-slot job queue at `ASYNC_NET_BASE`, guarded KVMM locks, and cooperative `sched_yield` in wait loops.
  - Upgraded `hack_abi_table` to `HackABI v3` (`count=64`) with `60=abi_http_async_start`, `61=abi_http_async_poll`, `62=abi_http_async_cancel`, and `63=abi_usb_ctl`.
  - Upgraded `packages/netsurf/hackos_fetcher.c` for non-blocking parallel fetches with refcounted progress toast and sync fallback (17/17 host tests pass).
- `[x]` **Dirty-Rectangle GUI Compositor (`src/kernel/gui.asm`, `src/kernel/gfx.asm`):**
  - Added `gui_dirty_flag`, `gui_mark_dirty_rect`, `gui_mark_win_dirty`, `gui_mark_taskbar_dirty`, partial-pass culling in `gui_render_scene`, and dirty-rect drag/resize updates.
  - Added `gfx_dirty_blits`/`gfx_full_blits` telemetry displayed live in **System Diagnostics** (`Blit(D/F)`).
- `[x]` **Background Downloads Tray (`src/kernel/gui_shell.asm`):**
  - Added taskbar `"DL:<N>"` background download pill left of the system tray.

---

## Backlog — Future Upgrades

### #2. ThinkPad X41T ACPI Power, Thermal & Tablet Mode
- `[ ]` Parse ACPI tables (RSDP/RSDT/FADT/DSDT) and interface with the ThinkPad Embedded Controller (EC).
- `[ ]` Live **battery %, charging state, and wattage** indicator in the taskbar.
- `[ ]` CPU temperature & fan RPM readout in **System Diagnostics**.
- `[ ]` Clean **ACPI S5 power-off** (shutdown without holding the power button).
- `[ ]` **Tablet Mode:** `90° / 180° / 270°` framebuffer + Wacom stylus (`src/kernel/wacom.asm`) coordinate rotation.
- `[ ]` On-screen touch/stylus virtual keyboard for folded-flat tablet usage.

### #4. Daily-Driver NetSurf & Crisp TrueType Typography
- `[x]` Integrated anti-aliased proportional TrueType fonts (`stb_truetype.h`) in NetSurf (`Ubuntu-Regular`, `Ubuntu-Bold`, `FiraMono-Regular` with 512-slot glyph cache) and a system-wide 4-bit anti-aliased 8×16 UI font (`src/kernel/font_modern_aa.inc`, toggleable in Display Settings).
- `[x]` Multi-tab bar for NetSurf (up to 6 tabs, `Ctrl+T`/`Ctrl+W`/`Ctrl+Tab`).
- `[x]` Persistent **Bookmarks** (`/ns_bmarks.txt`) and **History** (`/ns_hist.txt`) with `about:bookmarks`, `about:history`, `[*]`, and `[B]`.
- `[x]` **File Downloads** auto-saving attachment/binary responses to `/DOWNLOADS/`.
- `[x]` `Ctrl+F` find-in-page, zoom controls (`Ctrl++`/`-`/`0`), and JS `fetch()` API backed by HackABI.
- `[x]` Debounced DOM-to-box relayout (`hackos_js_flush_relayout`) + Duktape 2 s execution timeout guard.

### #5. Self-Hosting On-Device Development (HackStudio + `/SDK/`)
- `[ ]` Ship `/SDK/` (`hackos_abi.h`, `hacklibc`, headers) and a native HackOS `mkhpk` tool on disk.
- `[ ]` Build **HackStudio**: lightweight syntax-highlighted code editor with one-click **Build & Run** using the existing `tcc` (Tiny C Compiler) package directly on HackOS with no host PC required.

### #6. Flagship Showcase Apps & Unified Updater Hub
- `[ ]` **Wacom Ink / PDF & eBook Reader:** portrait tablet mode + pressure-sensitive stylus note-taking & sketching.
- `[ ]` **3D / 16-bit Game Port:** Quake 1 (software renderer) or SNES9x running on Ring-3 VMM + AC'97 / BT A2DP audio.
- `[ ]` **Unified Software & OS Updater Hub:** single GUI app combining `ota update` (kernel `/BOOT/KERNEL.LZ4`) and `hpkg` (`.hpk` packages).

---

## Completed Milestones (Reference)
- `[x]` **`v0.22.0`** — System-wide 4-bit anti-aliased Modern UI font (+ Display Settings toggle); NetSurf `v3.12.0` (`stb_truetype.h` with 3 embedded TTFs, multi-tabs, zoom, bookmarks/history, `/DOWNLOADS/`, `Ctrl+F` find, `fetch()`, debounced JS relayout & 2 s timeout guard); Ring-3 HackABI v3 (`64` syscalls) + `"net-worker"` yield + true dirty-rect compositing (`Blit(D/F): 27/3`); ThinkPad X41T USB reliability (EHCI `USBLEGSUP` handoff, double port reset, `CLEAR_FEATURE(ENDPOINT_HALT)`, superfloppy FAT32); USB drives in **HackFS** sidebar (`USB DRIVES`) & **System Diagnostics** (`PCI/USB` tab).
- `[x]` **`v0.21.0`** — Kernel USB Subsystem (UHCI/EHCI core, Bulk-Only Mass Storage `us0`..`us3` integrated with DiskMgr/FAT32, HID boot keyboard/mouse/gamepad, `lsusb`, `abi_usb_ctl`); Non-Blocking Async Networking (`"net-worker"` thread, HackABI v3 `count=64`, taskbar `DL:<N>` pill, parallel non-blocking NetSurf fetcher); Dirty-Rect GUI Compositor with `Blit(D/F)` telemetry.
- `[x]` **`v0.20.1`** — NetSurf `v3.11.1` toolbar/black-pixel UI fixes + Duktape 2.x JavaScript bridge; dynamic `ota_server.py` LAN IP & manifest handling; Disk Information & Management System (`src/kernel/disk_mgr.asm`); brick-proof A/B OTA updater (`src/kernel/ota.asm`, `src/boot/stage2.asm`); FAT32 & HTTP gzip/redirect fixes.
- `[x]` **`v0.20.0`** — FAT32 with LFN, hardware paging, Ring 3 isolation, KVMM, threads, multi-socket TCP, HackABI v2, boot splash, progress bar, ATA DMA/LBA48, dynamic `pkg.asm`, and initial NetSurf 3.11 port.
