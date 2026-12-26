# HackOS Guide — A Plain-English Tour (v0.5.4)

HackOS is a tiny, custom operating system built from scratch in **pure 32-bit x86 Assembly** for your **IBM ThinkPad X41 Tablet**. It weighs about **66 KB** for the entire kernel — smaller than a single modern web image — yet it boots straight from a USB stick into a Windows 3.11 / Cyberpunk-inspired desktop with a working stylus, live clock, terminal, **real WPA2-PSK Wi-Fi**, and a **live web browser**.

---

## 1. How HackOS Boots (The 3-Stage Relay)

When you press **F12** on your X41 Tablet and pick **USB HDD**, the laptop hands control through three tiny programs:

1. **Stage 1 — MBR Bootloader (`512` bytes):** The BIOS loads this first tiny sector. Its only job is to read Stage 2 and the first chunk of the kernel off the USB stick into memory.
2. **Stage 2 — Hardware Setup (`~1.1 KB`):** Still in old-school 16-bit BIOS mode, it loads the rest of the kernel and the Intel Wi-Fi card firmware (`ipw2200-bss.fw`), grabs the classic IBM 8×16 screen font, turns on full memory access (A20), asks the Intel 915GM graphics chip for `1024×768` color mode, and switches the CPU into 32-bit mode.
3. **Stage 3 — The Kernel (`~66 KB`):** Now running in 32-bit mode with no BIOS help needed, HackOS starts its own clock, keyboard/TrackPoint, Wacom stylus, Wi-Fi card, encryption engine, network stack, and desktop windows.

---

## 2. Tour of the 7 Built-In Apps

You can launch or switch to any app using the **Top Deck** buttons (`Prog`, `Cal`, `Diag`, `Term`, `Web`, `Note`, `Paint`), or press **Alt+Tab** to cycle windows. Click **`CYBER` / `3.11`** on the Top Deck to flip between the dark cyberpunk theme and classic Windows 3.11 gray!

### Program Manager (`Prog`)
The retro home screen with clickable icons for every app.

### Cyber Calendar (`Cal`)
A smart monthly calendar powered by your laptop's real hardware clock (CMOS RTC):
- Click any day to view or add agenda notes (arrow keys change months).
- Shows live date, time, and stylus readiness.
- Built-in **Chime** button using the laptop's internal PC speaker.

### System Diagnostics (`Diag`)
Your built-in dashboard with 4 tabs:
- **Overview:** CPU name/features, screen resolution, live RTC clock, uptime, and hardware interrupt counters.
- **Pen/WACF:** Live Wacom stylus coordinates, raw 9-byte packets, pressure bar, button flags (`RDY`, `TIP`, `F1`, `ERS`), and the 2-point **`Calib`** wizard (`SwapXY`, `FlipX`, `FlipY`, `Reset`).
- **WiFi/Net:** Editable **SSID** and **Password** boxes (`Clr`, `Show`/`Hide`), **`Save & Connect`**, **`Scan APs`** (click any discovered network to fill its name), **`DHCP`**, **`Chime`**, firmware/encryption status, your live IP & gateway, and a one-line radio/handshake readout.
- **PCI Bus:** Browsable table of every hardware chip inside your X41 Tablet.

### Terminal (`Term`)
A retro command shell with Up-arrow command recall:

| Command | What it does |
| :--- | :--- |
| `help` | Lists every available command |
| `wifi` | Shows current SSID, firmware, RF switch, crypto self-test, and status line |
| `wifi set <ssid> <pass>` | Changes Wi-Fi network & password live (case-sensitive!) and reconnects |
| `wifi scan` | Scans nearby 2.4 GHz + 5 GHz Wi-Fi networks |
| `wifi connect` | Reconnects using the saved SSID and password |
| `ifconfig` | Shows MAC address, IP, gateway, subnet mask, DNS server, and DHCP status |
| `dhcp` | Requests a fresh IP address from your router |
| `arp` | Looks up your router's hardware MAC address |
| `ping <ip or name>` | Sends 4 test packets (e.g. `ping 1.1.1.1` or `ping google.com`) |
| `nslookup <host>` | Looks up the IP address for a domain name |
| `browse <url>` | Opens the Cyber Browser straight to a web address |
| `calibrate` | Starts the 2-point Wacom stylus calibration wizard |
| `sysinfo`, `pci`, `chime`, `clear`, `reboot` | Hardware info, speaker test, screen clear, or restart |

### Cyber Web Browser (`Web`)
A lightweight HTML browser written directly in assembly:
- Click **`Web`**, click **`X`** to clear the bar if needed, **type any address**, and press **Enter**!
- Supports headings, paragraphs, bold, italic, code blocks, lists, underlined links, and a live **`HTML`/`View`** editor.
- Supports automatic `http://` redirects (up to 2 hops).
- **Note:** Modern `https://` encryption isn't built yet, so stick to classic plain-HTTP sites like:
  - `http://frogfind.com` (retro search engine)
  - `http://68k.news` (text-only news headlines)
  - `http://neverssl.com` (simple test page)

### Notepad (`Note`) & Paintbrush (`Paint`)
- **Notepad:** Minimalist text editor with a blinking cursor.
- **Paintbrush:** 8-color drawing canvas that reacts to **Wacom pen pressure** (light strokes draw thin, firm strokes draw thick, and flipping the stylus uses the eraser!).

---

## 3. How the Hardware Works Together (In Plain English)

- **Screen & Cursor:** HackOS draws the desktop in a hidden memory buffer so windows never flicker. When you move the stylus or TrackPoint, it only refreshes a tiny `16×24`-pixel patch under the arrow — making pointer motion super snappy.
- **Wacom Stylus (`WACF004`):** Your tablet's pen talks over an internal serial port (`0x0200`). Whenever you hover, tap, or press, the digitizer sends 9-byte packets that HackOS converts smoothly into exact screen pixels using your 2-point calibration.
- **Wi-Fi (`Intel 2915ABG`):** HackOS wakes up the Wi-Fi chip, uploads Intel's `ipw2200-bss.fw` v3.0 firmware into it, scans both 2.4 GHz and 5 GHz bands for `Barnlink` (case-sensitive!), performs the full **WPA2-PSK 4-way handshake** using its own pure-assembly SHA-1 & AES-128 encryption, decrypts incoming packets in software, and gets an IP address from your router via **DHCP**.
- **Clock & Speaker:** The CMOS real-time clock keeps accurate time across reboots, and the PC speaker plays short startup/Wi-Fi chimes without freezing the UI.

---

## 4. Restore Points & Version History

This **v0.5.4** milestone (the first build with real live Wi-Fi internet on your X41 Tablet!) is safely backed up in two ways:

1. **Ready-to-flash archive (`archives\`):**
   - `archives\hackos-v0.5.4-working-internet.img` — exact copy of the working USB image (flash with Rufus in **DD mode** anytime to restore).
   - `archives\HackOS-v0.5.4-working-internet.zip` — complete snapshot of source code, firmware, docs, build script, binaries, and verification screenshots.
   - `archives\SHA256SUMS.txt` — fingerprints to prove the backups aren't corrupted.
2. **Local Git Version History:**
   - Every future change can be committed and rolled back safely. The **v0.5.4** working internet baseline is tagged **`v0.5.4-internet-ok`**.
   - Useful commands later: `git status`, `git log --oneline --decorate`, `git diff`, or `git checkout v0.5.4-internet-ok` (to inspect/restore).

> **Tip:** Everything inside HackOS lives in RAM right now — unplugging/rebooting resets notes, calendar entries, and any Wi-Fi password changes back to the defaults (`Barnlink` / `cedargrove`). Adding persistent storage or saving settings to disk is a great next project!
