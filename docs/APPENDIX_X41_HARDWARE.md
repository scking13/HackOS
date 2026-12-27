# Appendix: IBM ThinkPad X41 Tablet Hardware Components

Hardware component reference for the **IBM / Lenovo ThinkPad X41 Tablet** (Machine Types `1866`, `1867`, `1869`; Intel Centrino Sonoma platform).

---

## 1. Processor (CPU)

| Component | Specification / Identifier |
| :--- | :--- |
| Architecture | Intel Pentium M (Dothan core, 90 nm, 32-bit x86, 2 MB L2 cache, 400 MHz FSB) |
| Factory CPU Options | Intel Pentium M ULV 753 (1.20 GHz)<br>Intel Pentium M LV 758 (1.50 GHz)<br>Intel Pentium M LV 778 (1.60 GHz) |

---

## 2. Chipset & System Controllers

| Component | Specification / Identifier |
| :--- | :--- |
| Northbridge / Host Bridge | Intel Mobile 915GM Express (`8086:2590`, Alviso-GM) |
| Southbridge / LPC Bridge | Intel 82801FBM ICH6-M (`8086:2641`) — SMBus controller, PCI Express root ports, PCI bridge, 8259A-compatible PIC (`0x20`/`0xA0`), 8254-compatible PIT (`0x40`–`0x43`), CMOS RTC (`0x70`/`0x71`) |
| Embedded Controller (EC) | Renesas (Hitachi) H8S series microcontroller (i8042-compatible PS/2 controller at `0x60`/`0x64`) |
| Super I/O & Infrared Controller | National Semiconductor `PC87382` (legacy I/O and Fast Infrared / IrDA) |
| System Firmware | IBM / Phoenix legacy 16-bit BIOS (VBE, `INT 13h`, `E820`/`E801`) |

---

## 3. Memory (RAM)

| Component | Specification / Identifier |
| :--- | :--- |
| Onboard (Soldered) | 256 MB or 512 MB DDR2-533 (PC2-4200, running at 400 MHz effective) |
| Expansion Slot | 1× DDR2 SO-DIMM slot (PC2-4200; official max 1.25 GB / 1.5 GB with 1 GB module; chipset supports up to ~2 GB total) |

---

## 4. Graphics & Display

| Component | Specification / Identifier |
| :--- | :--- |
| Integrated GPU | Intel Graphics Media Accelerator (GMA) 900 (`8086:2592`, dual display functions, shared system memory up to 128 MB DVMT) |
| Internal Display | 12.1-inch XGA (`1024 × 768`) Super Wide Angle AFFS/IPS TFT LCD (Boe-Hydis `HV121X03-100`) |
| Hinge Mechanism | 180° bi-directional convertible swivel hinge with lid-closed and tablet-mode orientation switches |
| External Display Output | 1× Analog VGA (DE-15) |

---

## 5. Storage & Drive Protection

| Component | Specification / Identifier |
| :--- | :--- |
| Storage Controller | Intel ICH6-M IDE/SATA Controller (`8086:266F`, legacy primary PATA I/O `0x1F0`/`0x3F6`) |
| Onboard Storage Bridge | Marvell `88SA8040` SATA-to-PATA bridge chip |
| Internal Hard Drive | 1.8-inch 44-pin UltraATA/100 (PATA/IDE) 4200 RPM HDD (Hitachi Travelstar C4K60 — factory 30 GB, 40 GB, or 60 GB) |
| Motion Sensor | Analog Devices `ADXL320` dual-axis accelerometer (ThinkVantage Active Protection System for HDD head parking) |

---

## 6. Digitizer & Input Devices

| Component | Specification / Identifier |
| :--- | :--- |
| Pen Digitizer | Wacom Penabled electromagnetic resonance (EMR) active digitizer (`WACF004`, ISDV4 serial protocol on UART `0x0200` / IRQ 5) |
| Stylus | Battery-free Wacom EMR digitizer pen with pressure sensitivity, side button, and eraser tip (stored in internal chassis pen garage) |
| Keyboard | Full-size 7-row ThinkPad keyboard (i8042 PS/2 Set 1 / IRQ 1, dedicated Volume Up/Down/Mute and Access IBM / ThinkVantage keys) |
| Pointing Device | IBM TrackPoint (PS/2 Aux / IRQ 12) with 3 buttons (left, right, center scroll); no touchpad |
| Tablet Bezel Controls | Power slide switch with hold lock, Security/SAS (`Ctrl+Alt+Del`) button, Screen Rotate button, Toolbox/Menu button, Escape/Enter and 4-way navigation rocker, hardware wireless radio switch |

---

## 7. Audio

| Component | Specification / Identifier |
| :--- | :--- |
| Audio Controller | Intel ICH6-M AC'97 Audio Controller (`8086:266E`) |
| Audio Codec | Analog Devices `AD1981B` AC'97 codec |
| Speakers & Buzzer | 1× integrated mono speaker; internal PC speaker buzzer (PIT Ch2, port `0x61`) |
| Microphone & Jacks | Integrated internal microphone; 1× 3.5 mm stereo headphone/line-out jack; 1× 3.5 mm microphone-in jack |

---

## 8. Networking & Wireless

| Component | Specification / Identifier |
| :--- | :--- |
| Wired Ethernet | Broadcom NetXtreme `BCM5751M` Gigabit Ethernet PCI Express controller (`14E4:167D`), 10/100/1000 Mbps RJ-45 |
| Wireless LAN (Mini-PCI slot, factory options) | Intel PRO/Wireless 2200BG (`8086:4220`, 802.11b/g)<br>Intel PRO/Wireless 2915ABG (`8086:4223` / `8086:4224`, 802.11a/b/g)<br>IBM 11a/b/g Wireless LAN Mini-PCI Adapter II (Atheros `AR5212`, `168C:1014` / `168C:0013`) |
| Communications Daughter Card (CDC slot, factory options) | IBM Integrated 56K V.92 AC'97 Modem (`MDC-2`, RJ-11)<br>IBM Integrated Bluetooth IV (internal USB) + 56K V.92 Modem (`BMDC-3`, RJ-11) |
| Infrared | IrDA 1.1 / Fast Infrared (FIR, 4 Mbps) transceiver |
| Antennas | Dual integrated Wi-Fi antennas in display lid (plus Bluetooth antenna when equipped) |

---

## 9. USB, Expansion Slots & Docking

| Component | Specification / Identifier |
| :--- | :--- |
| USB Host Controllers | Intel ICH6-M 4× USB 1.1 UHCI (`8086:2658`–`265B`) + 1× USB 2.0 EHCI (`8086:265C`) |
| USB Ports | 2× standard USB 2.0 ports + 1× IBM Powered USB 2.0 port |
| CardBus & Media Controller | Ricoh CardBus / SD/SDIO/MMC controller (`1180:*`, R5C811 / R5C822 series) |
| Expansion Slots | 1× Type I/II PC Card (CardBus) slot; 1× Secure Digital (SD/SDIO/MMC) card slot |
| Docking Connector | Bottom proprietary expansion connector for **ThinkPad X4 Dock (Type 2506)** (adds UltraBay Slim optical drive bay, 3× USB 2.0, VGA, Serial, Parallel, PS/2, RJ-45, RJ-11, stereo speakers, and audio jacks) |

---

## 10. Security

| Component | Specification / Identifier |
| :--- | :--- |
| Trusted Platform Module (TPM) | IBM Embedded Security Subsystem 2.0 (Atmel `AT97SC3201` TPM chip) |
| Fingerprint Reader (select models) | UPEK TouchStrip swipe biometric sensor integrated into the display bezel (internal USB) |
| Physical Lock | Kensington security lock slot |

---

## 11. Power, Cooling & Chassis

| Component | Specification / Identifier |
| :--- | :--- |
| Main Battery Options | 4-cell prismatic Li-Ion (standard) or 8-cell cylindrical Li-Ion (extended) |
| AC Power Input | 16 V DC coaxial barrel jack (56 W / 3.5 A or 72 W / 4.5 A adapter) |
| CMOS Backup Battery | Internal 3 V lithium coin-cell pack |
| Cooling | Internal CPU heatsink, centrifugal fan, and motherboard/CPU thermal sensors |
| Chassis | Magnesium-alloy structure (~274 × 244 × 27–29 mm; ~1.61 kg / 3.5 lb with 4-cell battery, ~1.72 kg / 3.8 lb with 8-cell battery) |
