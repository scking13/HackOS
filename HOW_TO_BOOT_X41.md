# Booting HackOS v0.6 ("256 KB KERNEL + ATA/IDE + HACKFS v1 + FILE MANAGER") on an IBM ThinkPad X41 Tablet

HackOS is a pure **32-bit x86 NASM Assembly** operating system with:
- Dual-theme **Cyber 3.11 / Classic 3.11** desktop & fast 16×24 cursor blitting (2×4 Program Manager)
- **256 KB Kernel** headroom (still keeping the proven X41 MBR untouched!)
- **ATA/IDE PIO LBA28** hard drive driver & **HackFS v1** persistent flat filesystem (`LBA 1024+`)
- **File Manager** GUI app (`[Open]`, `[New]`, `[Del]`, `[SaveAll]`, `[Refresh]`, 2-click `[Format]`)
- Automatic persistence for **Wi-Fi credentials (`wifi.cfg`)**, **Wacom calibration (`wacom.cal`)**, **Calendar (`calendar.dat`)**, and **Notepad (`notes.txt`)**
- Precision **Wacom `WACF004`** serial stylus driver (with 2-point `Calib` wizard!)
- **Intel PRO/Wireless 2915ABG (`8086:4224`)** driver with embedded `ipw2200-bss.fw` v3.0 firmware (dual-band 2.4 + 5 GHz scan, 4-way WPA2-PSK EAPOL handshake, software AES-128-CCMP with QoS header support)
- **Live interactive Wi-Fi setup** (default SSID **`Barnlink`** with capital `B`, password **`cedargrove`**, plus live 4096-iteration `PBKDF2-HMAC-SHA1` in assembly!)
- Bare-metal **Intel e1000** + **iwi2915** network bridge (**ARP / IPv4 / ICMP `ping` / UDP DHCP / UDP DNS / TCP / HTTP/1.0 with redirects**)
- Extensible **Terminal** (`diskinfo`, `format YES`, `ls`, `cat`, `write`, `rm`, `save`, `wifi`, `dhcp`, `nslookup`, `ping`, `ifconfig`, `arp`, `browse`, `calibrate`, `help`, etc.)
- **Cyber HTML Web Browser** (direct URL typing, `file://index.htm` local HackFS pages, `[X]` clear button, HTTP `301`/`302` redirects, raw `[HTML]` editor)
- **Smart Cyber Calendar** (live CMOS RTC) + **4-tab System Diagnostics** + **PC Speaker chimes**

---

## 1. What's New in v0.6

- **256 KB Kernel Budget:** Expanded Stage 2 overflow loader (`LBA 17..528` = 256 KB kernel, `ipw2200-bss.fw` shifted to `LBA 529..912`). `src/boot/mbr.asm` remains **completely untouched**.
- **ATA/IDE & HackFS v1 (`LBA 1024+`):** Non-destructive boot mount (never formats automatically). Once formatted via **`File Manager → [Format] → [CONFIRM?]`** or Terminal **`format YES`**, HackFS seeds `welcome.txt` and `index.htm` and persists Wi-Fi, Wacom, Calendar, and Notes across reboots.
- **File Manager (`[File]` in Top Deck / `Files` in Program Manager):** Browse files with size, type (`SYS`/`HTM`/`TXT`), and year. Click `[Open]` on `.htm`/`.html` to open in **Cyber Browser** (`file://...`), or other files in **Notepad**.
- **Notepad Persistence:** Added **`[Save]`** and **`[Clear]`** toolbar buttons (saves to active `note_filename`, default `notes.txt`).
- **New Terminal Commands:** `diskinfo`, `format YES`, `ls`, `cat <file>`, `write <file> <text>`, `rm <file>`, `save`.

---

## 2. Build & Run Locally (QEMU)

```powershell
.\build.ps1 -Run
```

Headless verification (generates screenshots in `build\`):
```powershell
.\build.ps1 -Verify
.\build.ps1 -Verify -Cirrus
```

---

## 3. Flash to USB & Boot on Your X41 Tablet

> **Warning:** Raw-writing erases the selected USB flash drive. Double-check the drive letter!

1. Open **Rufus** and select `build\hackos.img` (**DD Image mode**).
2. Plug the USB stick into the X41 Tablet, power on, tap **F12**, and select **`USB HDD`**.
3. Make sure the hardware wireless switch is **ON** (`Fn+F5` / radio LED) — HackOS reads `IWI_CSR_IO` (`BAR0 + 0x0030`) bit 16 and displays `RADIO ON` or `HW RF-KILL OFF` in **Diagnostics → `WiFi/Net`**.
