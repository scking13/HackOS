# Booting HackOS v0.5 ("2915ABG WPA2 + LIVE WIFI SETUP + URL BAR") on an IBM ThinkPad X41 Tablet

HackOS is a pure **32-bit x86 NASM Assembly** operating system with:
- Dual-theme **Cyber 3.11 / Classic 3.11** desktop & fast 16×24 cursor blitting
- Precision **Wacom `WACF004`** serial stylus driver (with 2-point `Calib` wizard!)
- **Intel PRO/Wireless 2915ABG (`8086:4224`)** driver with embedded `ipw2200-bss.fw` v3.0 firmware (dual-band 2.4 + 5 GHz scan, 4-way WPA2-PSK EAPOL handshake, software AES-128-CCMP with QoS header support)
- **Live interactive Wi-Fi setup** (default SSID **`Barnlink`** with capital `B`, password **`cedargrove`**, plus live 4096-iteration `PBKDF2-HMAC-SHA1` in assembly!)
- Bare-metal **Intel e1000** + **iwi2915** network bridge (**ARP / IPv4 / ICMP `ping` / UDP DHCP / UDP DNS / TCP / HTTP/1.0 with redirects**)
- Extensible **Terminal** (`wifi`, `dhcp`, `nslookup`, `ping`, `ifconfig`, `arp`, `browse`, `calibrate`, `help`, etc.)
- **Cyber HTML Web Browser** (direct URL typing, `[X]` clear button, neon-cyan focus outline + blinking caret, HTTP `301`/`302` redirects, raw `[HTML]` editor)
- **Smart Cyber Calendar** (live CMOS RTC) + **4-tab System Diagnostics** + **PC Speaker chimes**

---

## 1. What's New in v0.5

- **Case-sensitive `Barnlink` fix:** Precomputed PMK and live default profile now use **`Barnlink`** (capital `B`) + **`cedargrove`**.
- **Interactive Wi-Fi Setup (GUI + Terminal):**
  - Open **`System Diagnostics → WiFi/Net`**, click the **SSID** or **Pass** box to type (`[Clr]`, `[Show]`/`[Hide]`, `Tab`, `Enter`), click **`[Save & Connect]`** to derive the WPA2 PMK live and connect, click **`[Scan APs]`** to list nearby 2.4 GHz + 5 GHz networks (click any row to populate its SSID), or click **`[DHCP]`** to renew your IP.
  - Or run in **Terminal**:
    - `wifi` — show SSID, firmware size, RF switch state, and crypto self-test (`PBKDF2+SHA1+AES+CCMP PASS`)
    - `wifi set <ssid> <pass>` — update SSID/password live (case-sensitive!), derive PMK, and connect
    - `wifi scan` — scan nearby 2.4 GHz + 5 GHz APs
    - `wifi connect` — reconnect with current profile
- **Full 2915ABG WPA2-PSK Data Path:** Implemented `iwi_tx_80211`, 4-way EAPOL-Key handshake (M1→M2→M3→M4 + RFC 3394 GTK unwrap), `iwi_send_eth` / `iwi_recv_eth` with software AES-128-CCMP (including 26-byte QoS headers), and unified `net_tx_frame` / `net_rx_frame` routing across `net.asm`.
- **Cyber Browser URL Typing & Redirects:** Click **`[Web]`** and just start typing! Click **`[X]`** to clear the URL bar, press **`Enter`** or **`[Go]`** to navigate. Plain-HTTP retro sites like `http://frogfind.com`, `http://68k.news`, and `http://neverssl.com` work great. HTTP `3xx` redirects are followed automatically (up to 2 hops), and `https://` redirects show a clear notice.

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
