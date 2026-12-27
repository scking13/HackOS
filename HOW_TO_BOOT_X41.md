# Booting & Installing HackOS 95 (v0.18.0 — Desktop Icon Fix, Self-Healing Wi-Fi, Modern File Explorer + SMB Sidebar, Modern Web Engine & HackDOOM) on an IBM ThinkPad X41 Tablet

HackOS is a pure **32-bit x86 NASM Assembly** operating system running 100% standalone on the **IBM ThinkPad X41 Tablet**:
- Dual-theme **Cyber 3.11 / Classic 3.11** desktop (9 apps + featured Gemini AI bar in Program Manager)
- **304 KB Kernel** headroom (proven X41 `src/boot/mbr.asm` untouched!)
- **Pure-Assembly TLS 1.3** (`X25519` + `SHA-256` + `HKDF-SHA256` + `AES-128-GCM`, RFC 8446 — NO proxy needed!)
- **Rich Cyber Browser** (`620×450`, native `https://` + `http://` + `file://`, 4-hop redirects, clickable `<a href>` links, tables, blockquotes, inline search forms, extended entities, scrollbar, Back/Forward history, persistent HackFS `bookmarks.txt`)
- **Cyberpunk Gemini AI Neural Link** (`POST https://generativelanguage.googleapis.com/v1/interactions`, default `gemini-helium`, switcher for `gemini-4-neon`, `gemini-4-carbon`, `gemini-3.5-flash-lite`, multi-turn `previous_interaction_id`, HackFS `gemini.key` & `gemini.log`)
- **ATA/IDE PIO LBA28** multi-drive driver + **HackFS v1** persistent flat filesystem + **File Manager** GUI
- **Interactive HDD Installer** (writes MBR + Stage 2 + pristine kernel + 2915ABG firmware + HackFS to internal X41 PATA HDD with read-back verification)
- **Wacom `WACF004`** serial stylus driver + 2-point `Calib` wizard
- **Intel PRO/Wireless 2915ABG (`8086:4224`)** WPA2-PSK (AES-128-CCMP) + embedded `ipw2200-bss.fw` v3.0
- **Smart Cyber Calendar** + **4-tab System Diagnostics** + **Terminal** (`wget`/`curl`/`smb`/`ssh`) + **Notepad** + **Paintbrush**

---

## 1. What's New in v0.18.0 (Desktop Icon Fix, Self-Healing Wi-Fi, Modern File Explorer + SMB Sidebar, Modern Web Engine & HackDOOM)

- **Desktop Icon Double-Click Fix (`src/kernel/gui.asm`, `src/kernel/gui_shell.asm`, `src/kernel/ui_kit.asm`):**
  - Preserved `ECX` across `ui_is_dblclick` and reloaded `[desk_sel_idx]` before calling `gui_launch_desktop_icon`, with bounds guards in `win_restore_and_focus` and `gui_launch_desktop_icon`.
  - Widened the double-click tolerance window to `65` ticks / `±16 px` for easier clicking on mouse and X41 stylus.
- **Self-Healing Wi-Fi Stability (`src/kernel/entry.asm`, `src/kernel/wifi.asm`, `src/kernel/net.asm`, `src/kernel/iwi2915.asm`):**
  - Enabled continuous `net_poll_idle` (up to `16` frames/tick) even while SMB2 is connected, with proper server FIN/RST handling and fixed bare keepalive ACKs (`mov bl, 0x10` + sender MAC copy).
  - Added `iwi_tick_1hz` watchdog (RF-Kill polling, TX stall / 65s RX silence detection, 20s idle gateway ARP keepalive, DHCP T1 renew using parsed Option 51 lease time, and exponential-backoff auto-reconnect).
  - Upgraded rekey handling to `iwi_handle_eapol_rekey` (GTK Group Key Msg 1/2 + Pairwise PTK Rekey Msg 1/4 & 3/4 via `wpa_ptk_new` staging) and added `rc:XX rk:XX` diagnostics to `iwi_format_dbg_line`.
  - Handled `IWI_INTR_FATAL_ERROR`, `IWI_INTR_RADIO_OFF`, missed beacons, and unexpected deassociations cleanly.
- **Modern File Explorer & Integrated Samba/SMB2 Sidebar (`src/kernel/app_files.asm`, `src/kernel/gui.asm`):**
  - Redesigned layout (`720×480` default; `600×420` fallback on 640×480) with Back/Fwd/Up/Refresh history (16 entries), clickable Address Bar (`C:`, `\\host`, `\\host\share`), live Search/Filter box, context command ribbon, and widened `[List|Grid]` toggle.
  - Added left navigation sidebar (`THIS PC` + category filters; `NETWORK (SMB)` with `Discover LAN`, saved server, up to 2 discovered hosts, up to 4 disk shares, and `+ Add / Creds...`) plus a collapsible SMB Connect/Credentials drawer.
  - Added sortable Details view with procedural color icons, human-readable sizes (`B`/`KB`/`MB`), Grid/Tile view, proportional scrollbar, and status bar.
- **Cyber Browser Modern Web Upgrades (`src/kernel/bootinfo.inc`, `src/kernel/net.asm`, `src/kernel/img.asm`, `src/kernel/web_js_dom.asm`, `src/kernel/web_net.asm`, `src/kernel/web_render.asm`, `src/kernel/web_ui.asm`, `src/kernel/gui.asm`, `tools/barnmedia_server.py`, `tools/install_barnmedia_skserver.sh`):**
  - Expanded HTML buffers to `1 MB` each (`HTML_BUF_ADDR`, `HTML_BODY_BUF`), upgraded image cache to `16` slots (`4 MB`), added Chrome 120 `User-Agent`, `Accept-Encoding: gzip, deflate, identity`, and real RFC 1952 `img_gunzip` / RFC 1950 `img_inflate_zlib` decompression.
  - Added `[Mod]` bridge mode (`HKWB` v1 JPEG frame protocol via `tools/barnmedia_server.py` `/web/*` endpoints) supporting optional headless Chromium (`playwright` + `pillow`) or zero-dependency TLS 1.3 Reader fallback.
  - Fixed `web_modern_click` coordinate clamping / `EAX` preservation, `web_modern_scroll` `EAX` preservation, and `.mod_done` `web_loading`/history cleanup.
  - To update `skserver`, copy/run `tools/install_barnmedia_skserver.sh` (and optionally `pip install playwright pillow && playwright install chromium` for full Chromium `[Mod]` rendering).
- **Pure-Assembly HackDOOM v2.0 (`src/kernel/app_doom.asm`, `src/kernel/doom_maps.inc`, `src/kernel/gui.asm`):**
  - Exact 16.16 fixed-point **DDA 3D raycaster** (zero fisheye, exact `wallX` mapping, `side==1` face darkening, distance shading, muzzle-flash lighting, view bob, `DOOM_ZBUF` depth buffer).
  - **Z-buffered billboard renderer** with 40 procedural `32×32` sprites (2-frame animated Zombieman, Shotgun Guy, Imp, Pinky, Cacodemon, Baron of Hell boss, Barrel, 2-frame Explosion, all pickups/keys/weapons, projectiles, bullet puffs, blood splatters) and 16 procedural `64×64` wall textures (`STARTAN`, `TECHWALL`, `STARG3`, `COMPBLUE`, `BRICK`, `DOOR`, `EXIT`, `NUKEAGE`, `BLUEDOOR`, `REDDOOR`, `YELLOWDOOR`, `CRATE`, `SECRET`, `EXITPAD`, `MARBLE`, `NUKEPIPE`).
  - **5 full `24×24` Episode 1 maps** (`E1M1: Hangar` .. `E1M5: Phobos Anomaly`), **6 weapons** (Fist/Chainsaw, Pistol, Shotgun 5-pellet spread, Chaingun, Rocket Launcher w/ splash & chain reactions, Plasma Rifle), distinct ammo pools, Mouse Wheel cycling (`doom_handle_wheel`), smooth sliding doors & secret pushwalls, Nukeage damage, armor absorption, wall-colliding AI, fog-of-war `Tab` automap, animated Doomguy status bar, title screen with animated Doom fire, Skill/Pause/Controls/Intermission/Death/Victory menus, cheats (`iddqd`, `idkfa`), and PC speaker SFX + looping E1M1 riff (`B`).
- **Build Sizes (HackDOOM v2.0):**
  - `mbr.bin`: `512 / 512` B (untouched)
  - `stage2.bin`: `1,467 / 8,192` B (untouched)
  - `kernel.bin`: `459,999 / 524,288` B (`64,289` B free in RAM)
  - `kernel.lz4`: `302,583 / 311,296` B (`8,713` B free compressed on disk)
  - `hackos.img`: `1,474,560` B

## 2. Previous Milestone: v0.15.1 (Live MP3 Ring Streaming, AC'97 Underrun Fix & 16 MB Transfers)

- **AC'97 DMA Underrun Recovery & 683 ms Cushion (`src/kernel/ac97.asm`):**
  - Fixed the ICH6 `PO_SR.DCH` underrun deadlock where a halted DMA ring caused `(lvi - civ) & 31` to read `31` and stop refilling forever; added automatic `PO_SR` clear, `LVI` resync, and DMA restart.
  - Added end-of-track draining (`ac97_eof_queued` / `CELV` / `PICB == 0`) so the final queued DMA buffers play out cleanly without clipping.
  - Upgraded DMA buffers from `32×4 KB` to **`32×8 KB`** (`2048` frames/buffer) and pre-fill/refill depth from `4`/`6` to **`16` buffers (`683 ms` at 48 kHz / `743 ms` at 44.1 kHz)**.
- **Hybrid Live MP3 Ring Streaming (`src/kernel/audio_dec.asm`, `src/kernel/app_media.asm`, `src/kernel/bootinfo.inc`):**
  - Expanded **`MEDIA_FILE_BUF` (`0x01800000`) to `16 MB`** and moved **`MEDIA_PCM_BUF` (`0x02800000`) to a `16 MB` power-of-2 circular ring** (`4,194,304` frames, mask `0x003FFFFF`).
  - Pre-decodes the first `160` frames (~4.1 s) for instant start (short clips finish linearly), then decodes ahead live inside `ac97_poll` (`audio_mp3_pump`, max `2` frames/poll keeping ~3 s ahead) with zero UI freeze and unlimited song duration.
  - Added `audio_rewind` for clean replay/stop and byte-offset progress tracking for streaming MP3s.
- **16 MB HTTP/HTTPS Downloads & Idle Timeout (`src/kernel/net.asm`, `src/kernel/app_term.asm`, `src/kernel/app_media.asm`):**
  - Added `http_max_len` (default `250,000` B for Browser/Gemini/Calendar; `MEDIA_FILE_MAX - 1` for `wget`, `curl -o`, `curl -p`, and Media Player `Stream`) using non-overlapping `MEDIA_PCM_BUF` (raw) and `MEDIA_FILE_BUF` (body).
  - Converted `net_http_request`'s total deadline into an **idle timeout** that resets whenever new bytes arrive, and unified `media_stream_url` to support `:port`, literal IPv4, and 4-hop `3xx` redirects.
- **Dynamic TCP Window & Wi-Fi-Friendly SMB2 (`src/kernel/net.asm`, `src/kernel/smb2.asm`):**
  - Replaced the static `32 KB` TCP receive window with a dynamic window clamped to **`16 KB`** (max ~11 frames in flight so gigabit LAN servers don't overflow the 2915ABG RX ring).
  - Rewrote `tcp_recv_exact` to progressively drain `TCP_RX_BUF` into the caller buffer and reset its idle deadline on every progress chunk.
  - Lowered `SMB_READ_CHUNK` from `32 KB` to **`16 KB`** and fixed `>4 GB` `smb_cur_eof_hi` clamping in `smb_read_file`.
- **Multi-MB Streaming HackFS Writes (`src/kernel/fs.asm`, `src/kernel/app_term.asm`, `src/kernel/app_files.asm`):**
  - Added **`fs_write_large`** (streaming direct `64`-sector / `32 KB` ATA PIO writes up to `16 MB`, partial tail via `FS_IO_BUF`, metadata committed only after writes succeed) and wired `wget`, `curl -o`, `smb get`, and File Manager `[->FS]` to it.
- **Verified in QEMU:** `longtrack.mp3` (`460,695` B) HTTP & SMB2 exact SHA-256 + live PCM past frame 160 + advancing AC'97 DMA ring; `big512k.bin` (`524,288` B) `wget` & `smb get` HackFS bit-for-bit SHA-256 match; ISO `l3-compl.bit` **`corr = +0.999945`, `SNR = 39.57 dB`**.
- `kernel.bin` = **`310,345 / 311,296` B** (`951` B free on disk; `mbr.asm` untouched!).

## 2. Previous Milestone: v0.15.0 (Full ISO/IEC 11172-3 + MPEG-2/2.5 Layer III MP3 Decoder)

- **Why real MP3s failed before:** The old `mp3.asm` was a compact stub that only parsed Huffman table 1 (ignoring tables 2–31, `linbits`, and `count1`), skipped `scfsi`/scalefactor application, ignored `MP3_POW43_TAB`, lacked short/start/stop/mixed blocks + reordering + alias reduction, used a generic Hann window instead of the ISO 512-tap synthesis window, and left mono right channels silent.
- **Full ISO-Compliant Pure-Assembly MP3 Decoder (`src/kernel/mp3.asm`, `src/kernel/mp3_tables.inc`):**
  - Supports **MPEG-1, MPEG-2, and MPEG-2.5 Layer III** (`8–48 kHz`, `32–320 kbps`), mono, stereo, and joint stereo (**M/S + Intensity Stereo**).
  - Exact **bit reservoir** (`main_data_begin` back-pointers), stacked ID3v2/v2.4 footers, MPEG-1 `scfsi` & MPEG-2 scalefactors, `preflag`, and `subblock_gain`.
  - All **34 ISO Huffman codebooks** (tables 0–31 + `linbits` + `count1` 32/33) with `MP3_POW43_TAB[0..8207]`.
  - Long, Start, Short (`3×12`-pt IMDCT + reorder), Stop, and Mixed blocks, 8-tap alias reduction butterfly, and verified **ISO/IEC 11172-3 Annex B.3** 512-tap polyphase synthesis window (`std = 0.000013` flatness!).
  - Verified against official ISO conformance vectors in QEMU:
    - `l3-compl.bit` (MPEG-1 48 kHz): **`corr = +0.999945`**, **`SNR = 39.57 dB`**
    - `M2L3_compl24.bit` (MPEG-2 24 kHz): **`corr = +0.999753`**, **`SNR = 33.06 dB`**
    - `l3-he_44khz.bit` (MPEG-1 44.1 kHz): **`corr = +0.968657`**
- **High-RAM `.bss` Reclaim & Compact Demo:** Relocated `5,488` B of zero arrays into `KERNEL_BSS_HIGH` across 16 modules and replaced `mp3_demo.inc` with 5 real frames from `l3-he_48khz.bit` (`480` B).
- `kernel.bin` = **`309,156 / 311,296` B** (`2,140` B free on disk; `mbr.asm` untouched!).

## 2. Previous Milestones: v0.14.1 – v0.14.2 (Smart Codec Probe & Terminal `wget`/`curl`)

- **Content-First Codec Probe (`audio_probe_mem` in `src/kernel/audio_dec.asm`):** Never trusts file extensions — checks unsupported container signatures first (`fLaC`, `OggS`, `ftyp`/M4A, WMA/ASF), then `RIFF....WAVE` (unwrapping `0xFFFE` `WAVE_FORMAT_EXTENSIBLE` for tags `1`/`3`/`0x0011`/`0x0055`), `FORM....AIFF`/`AIFC`, `qoaf`, ProTracker MOD (`M.K.`/`M!K!`/`4CHN`/`FLT4`), and `ID3`/strict 2-frame MP3 sync (rejecting random `0xFF 0xFB` false positives and distinguishing MPEG-2/L2 audio).
- **Hardened MP3 Sync & ID3v2.4 Footer Skipping (`src/kernel/mp3.asm`):** Handles stacked `ID3` tags and ID3v2.4 footer flag (`0x10`), caps strict probes to 16 KB, and requires consecutive 2-frame header validation during probing.
- **Expanded Audio Decoders & Live Resampling (`src/kernel/audio_dec.asm`):**
  - Added **24-bit PCM**, **32-bit PCM**, **32-bit IEEE Float (`fmt=3`)**, **Stereo IMA-ADPCM (`fmt=0x0011`, 2ch)**, **MP3-in-WAV (`fmt=0x0055`)**, and **AIFF** (`8/16/24-bit` big-endian mono/stereo with x87 80-bit extended sample-rate decoding + boot self-test bit 5 `AIF`).
  - Added **16.16 fixed-point linear-interpolation resampler** in `media_fill_dma_buf` (with zero-overhead `rep movsd` fast path when source rate matches AC'97 hardware rate).
- **Expanded High-RAM Audio Arenas (`src/kernel/bootinfo.inc`):** `MEDIA_FILE_BUF` = **8 MB** (`0x01800000`), `MEDIA_PCM_BUF` = **24 MB** (`0x02000000`, ~131 s at 48 kHz / ~142 s at 44.1 kHz).
- **4 KB SMB2 Pre-Flight Probe & Unified Launcher (`app_media.asm`, `app_files.asm`, `app_term.asm`):**
  - Unified `media_open_and_play_mem` resets stale codec/visualizer state on error and shows exact diagnostics (e.g., `FLAC detected (codec not installed)`).
  - SMB2 `.open_audio` inspects the first **4 KB** before downloading the rest — unsupported formats abort immediately without transferring megabytes over Wi-Fi.
  - Media Player 95 adds a **Now Playing** title overlay, channel/resample (`RS`) badges, right-aligned **`[Codec: AUTO]`** override pill (hotkey `c` cycles `AUTO → WAV → ADP → QOA → MOD → MP3 → AIFF`), responsive playlist sizes, and 6-codec self-test badges (`ST: WAV ADP QOA MOD MP3 AIF`).
- `kernel.bin` = **`308,122 / 311,296` B** (`3,174` B free on disk; `mbr.asm` untouched!).

## 2. Previous Milestone: v0.14.0 (Standardized Responsive UI Kit + File Manager Nested SMB2 & App Routing)

- **Standardized Responsive UI Kit (`src/kernel/gui.asm`):** Added `gui_set_cli_from_win` (live client bounds synced on key/mouse/wheel events), 4 shared Win95/Cyber primitives (`ui_draw_btn`, `ui_draw_tab`, `ui_draw_status_bar`, `ui_draw_panel`), and moved the bottom-right diagonal resize grip **on top** of client rendering.
- **Responsive Window Resizing (`app_files.asm`, `app_perf.asm`, `app_media.asm`, `app_diag.asm`):** File Manager (50/50 split SMB inputs, right-aligned pills/scroll/columns, dynamic row count, wheel scrolling across all 3 SMB views + Local), Performance Monitor (dynamic CPU waveform height, proportional magenta threshold, docked Memory Map, unified status bar across all 3 tabs, min height raised to `420`), Media Player 95 (dynamic spectrum bars & rows), and System Diagnostics (docked PCI controls).
- **Fixed Nested SMB2 Directory Navigation (`src/kernel/smb2.asm`):** Fixed `smb_cd` (which was measuring subdir length instead of `smb_cwd`), expanded `smb_cwd` to `256` B (`SMBW_PATH_REL` to `512` B), and added `smb_cd_and_list` with automatic rollback on failed descend. Works cleanly all the way down and back up (`..`) in both File Manager GUI and Terminal `smb cd`.
- **Full File-Type App Routing (`src/kernel/app_files.asm`, `src/kernel/app_paint.asm`):** `files_classify_ext` routes both Local and SMB2 files automatically:
  - Text/code/configs → **Notepad** (`64 KB`)
  - Audio (`.mp3`/`.wav`/`.qoa`/`.mod`/`.adp`) → **Media Player 95** (over AC'97)
  - HTML (`.htm`/`.html`) → **Cyber Browser**
  - BMP (`.bmp`) → **Paintbrush** (via `paint_load_bmp_mem`)
  - Web images (`.gif`/`.png`/`.jpg`/`.jpeg`) → **Cyber Browser** image viewer (`about:localimg`)
  - Video/binary → safe status-bar notice without hanging on multi-GB reads
- **High-RAM `.bss` Reclaim (`src/kernel/entry.asm`):** Relocated ~3.5 KB of zero-initialized arrays into high-RAM `[absolute KERNEL_BSS_HIGH]`.
- `kernel.bin` = **`304,159 / 311,296` B** (`7,137` B free on disk; `mbr.asm` untouched!).

## 2. Previous Milestone: v0.13.6 – v0.13.10 (SMB2 Discovery, Auth, HMAC-SHA256 Signing & Dir Fix)

- **Fast LAN SMB Server Scanner (`smb_scan_lan` in `src/kernel/smb2.asm`):** Broadcasts a NetBIOS-NS (`UDP 137`) wildcard query and runs a paced `/24` ARP sweep (~1.6 s) followed by fast non-blocking TCP `SYN` probes on port `445` (or custom port) with unicast NBNS Node Status name lookup and NTLMSSP `MsvAvNbComputerName` extraction.
- **Automatic Share Enumeration (`smb_enum_shares` in `src/kernel/smb2.asm`):** Connects to `\\<host>\IPC$`, opens named pipe **`srvsvc`**, performs a DCE/RPC **`Bind`** (SRVSVC UUID `4b324fc8-1670-01d3-1278-5a47bf6ee188` v3.0) + **`NetrShareEnum` (Opnum 15, Level 1)** over `SMB2 IOCTL` (`FSCTL_PIPE_TRANSCEIVE = 0x0011C017`), parses NDR `SHARE_INFO_1` entries into high-RAM `SMB_SHARE_TABLE`, and floats browsable `[DISK]` shares ahead of `[IPC]`/`[PRN]`/`[HID]`.
- **3-View Smart SMB Browser in File Manager (`src/kernel/app_files.asm`):** `[Scan]`, `[Shares]`, `[Conn]` (auto-enumerates shares when `Share` is blank), `[Up]`, `[Open]`, `[->FS]`, `[Save]` with clickable **LAN Hosts → Shares → Files** drill-down.
- **Terminal CLI (`src/kernel/app_term.asm`):** `smb scan [port]` and `smb shares [host[:port]] [user] [pass]`.
- `kernel.bin` = **`302,905 / 311,296` B** (`8,391` B free on disk; `mbr.asm` untouched!).

## 2. Previous Milestone: v0.13.5 (Native SMB2 / Samba LAN Client)

- **Pure-Assembly SMB2 + NTLMv2 Stack (`src/kernel/smb2.asm`):** RFC 1320 MD4, RFC 1321 MD5, RFC 2104 HMAC-MD5 (all verified at boot!), genuine NTLMv2 authentication + Guest/Anonymous login, SMB 2.0.2/2.1.0 over NetBIOS-TCP (port 445 or `host:port`): `NEGOTIATE`, `SESSION_SETUP`, `TREE_CONNECT`, `CREATE`, `QUERY_DIRECTORY`, `READ` (32 KB chunks), `CLOSE`, `TREE_DISCONNECT`, `LOGOFF`. High-RAM arena at `SMB_RAM_BASE` (`0x01780000`, 512 KB).
- **File Manager `[Local]` / `[SMB LAN]` Tab (`src/kernel/app_files.asm`):** Focusable `Host`, `Share`, `User`, `Pass` boxes (with `Ctrl+C/X/V` + `Tab` + `Enter`), **`[Connect]`**, **`[UpDir]`**, **`[Open/Play]`**, **`[->HackFS]`**, **`[SaveCfg]`** (persisted to HackFS `smb.cfg`). Clicking `.mp3`/`.wav`/`.qoa`/`.mod`/`.adp` streams straight into **Media Player 95** over AC'97!
- **Media Player 95 `[SMB LAN]` Shortcut (`src/kernel/app_media.asm`)** & **Run alias `smb`**.
- **Terminal `smb` CLI (`src/kernel/app_term.asm`):** `smb status`, `smb connect <host[:port]> <share> [user] [pass]`, `smb ls`, `smb cd <dir>`, `smb play <file>`, `smb get <remote>`.
- `kernel.bin` = **`296,502 / 311,296` B** (`14,794` B free on disk; `mbr.asm` untouched!).

## 2. Previous Milestone: v0.13.0 (Phase 1 Audio)

- **Relocated High-RAM `.bss` (`0x01320000`) & x87 FPU Enable (`src/kernel/entry.asm`):** Moved kernel `.bss` to `[absolute KERNEL_BSS_HIGH]` and enabled the x87 FPU, keeping `kernel.bin` at **`286,178 / 311,296` B** (`25,118` B free on disk; `mbr.asm` untouched!).
- **Intel ICH6 / QEMU AC'97 Audio Driver (`src/kernel/ac97.asm`):** Supports ThinkPad X41 (`8086:266E`) & QEMU (`8086:2415`), unmutes Master/Aux(Headphone)/Mono/PCM Out, probes VRA sample rates, drives a 32-entry BDL DMA ring at `0x01400000` with zero-buzz stop.
- **5 Native Pure-Assembly Audio Decoders (`src/kernel/mp3.asm`, `src/kernel/audio_dec.asm`):**
  1. **WAV PCM** (8/16-bit mono/stereo)
  2. **IMA-ADPCM** (`fmt=0x0011` 4:1 compression)
  3. **QOA** (`"qoaf"` Quite OK Audio, 4-tap LMS predictor)
  4. **ProTracker MOD** (`"M.K."` / `"4CHN"` / `"FLT4"`, 4-channel Paula stereo mixer)
  5. **MP3 (MPEG-1 Layer III)** (ID3v2 skip, frame sync, bit reservoir, Huffman decoding, requantization, MS stereo, 36-pt IMDCT + overlap-add, 32-band polyphase synthesis filterbank)
- **HackOS Media Player 95 (`src/kernel/app_media.asm`):** Launch from Desktop **`Media 95`**, **`Start → Media Player 95`**, or **`Run...` → `media`/`mp3`/`play`**. Features dual-mode spectrum/oscilloscope visualizer (`v`), transport & volume controls, 5 instant codec demos (`1`–`5`), HTTP/HTTPS stream URL player (`Ctrl+C/X/V` + right-click edit menu), HackFS playlist (`fs_read_large` up to 1 MB), and boot self-test badges (`ST: WAV ADP QOA MOD MP3`).

## 2. Previous Milestone: v0.12.0

- **v0.12.0 — Performance Monitor, Robust Mouse & Keyboard, X41T Hardware Button Tester (`kernel.bin` = 264,055 / 311,296 B, `stage2.bin` = 1,331 / 8,192 B, `mbr.asm` untouched):**
  - **Performance Monitor (`src/kernel/app_perf.asm`, `Ctrl+Shift+Esc` / `Start → Perf Monitor` / Desktop icon / `Run → perf|top|taskmgr`):**
    - Real physical RAM detection via BIOS `INT 15h E820` (with `E801` & 64 MB fallback) stored at `BOOTINFO_ADDR + BI_MEM_KB` (`0x28`).
    - Live `RDTSC` busy-vs-`hlt` idle CPU % + MHz + 60-second scrolling neon waveform graph, physical memory allocation breakdown, **`Programs`** Task Manager tab (all 11 apps with `[Switch To]`, `[Minimize]`, `[End Task]`, `[Launch]`), and **`System I/O`** tab (1 Hz IRQ rates, network link/IP/GW, HackFS count, uptime).
    - High-RAM history arena at `0x01300000` (`PERF_RAM_BASE`).
  - **Robust Mouse & Keyboard (`src/kernel/ps2.asm`, `src/kernel/gui.asm`, `src/kernel/gui_shell.asm`):**
    - IntelliMouse **4-byte scroll wheel** (`0xF3 200,100,80` + `0xF2` probe) with safe 3-byte fallback, plus **ThinkPad TrackPoint Middle-Button Drag-Scroll**.
    - Universal scroll wheel routing to the window under cursor (Navigator 95, Terminal, Notepad, File Manager, Gemini AI, PerfMon, Diagnostics Buttons/PCI).
    - Universal **right-click Edit Context Menu** (`Cut`, `Copy`, `Paste`, `Select All`, `Clear Field`) inside text-capable apps.
    - **OS-Wide Clipboard** (`NOTE_CLIP_ADDR = 0x008B0000` shared across Notepad, Terminal, Navigator 95 address/find, Gemini prompt & API key, Diagnostics Wi-Fi SSID/pass, File Manager, Greenhouse URL, and `Run...` dialog).
  - **Settings → Hardware Buttons (`src/kernel/buttons.asm`, `Start → Settings → Hardware Buttons...` / Diagnostics Tab 4 / `Run → buttons|keys`):**
    - Live raw PS/2 scancode hex + `E0` prefix + Make/Break + friendly name, modifier pills (`SHF`/`CTL`/`ALT`/`CAP`), Mouse `L/M/R` + wheel counter, Wacom Pen `TIP/SID/ERS` + pressure, `(4B Wheel)` vs `(3B TrackPt)` indicator, and 3-event raw tape.
    - Interactive 12-slot IBM ThinkPad X41 Tablet button remapper (`[Learn]`, `[Action>]`, `[Clear]`, `[Save]`, `[Defaults]`) pre-seeded with X41 bezel/media keys and persisted to HackFS **`buttons.cfg`**.
    - High-RAM arena at `0x01310000` (`BTN_RAM_BASE`).

## 2. Previous Milestones (v0.7 – v0.11.1)

- **v0.7 — Pure-Assembly TLS 1.3 + Rich Browser:**
  - Verified live `https://example.com` (`HTTP/1.1 200 OK`, `[TLS1.3]`) and all 6 RFC/NIST crypto self-tests (`SHA-256`, `HMAC-SHA256`, `AES-128-GCM`, `X25519`).
  - Terminal `tls [host]` checks crypto self-test and probes live port-443 TLS 1.3 handshakes.
- **v0.11.1 — Pre-Flash Hardening & `.bss` Reclaim (`kernel.bin` = 250,538 / 311,296 B, 60,758 B free on disk):**
  - **Navigator 95 Navigation Fix (`web_net.asm`, `web_ui.asm`):** Extracted `web_navigate_core` with balanced `pushad`/`popad; ret` (eliminating the Back/Forward/Reload/`POST` stack-corruption crash) and added `web_reload_current` (fixing `web_url_buf` aliasing on Reload).
  - **CPU Exception Panic Screen & IRQ Hardening (`idt.asm`, `ps2.asm`, `wacom.asm`):** Wired all 32 CPU exception vectors (`0..31`) to a cyberpunk diagnostic panic panel (`VEC`, `ERR`, `EIP`, GPRs, `EFLAGS`); added `cld` to all hardware ISRs, `AUXB` filtering to `irq1_keyboard`, and a 64-byte `wacom_rx_ring` decoupling IRQ 5 from packet parsing and ATA PIO.
  - **Trailing `.bss` Reclaim (`entry.asm` + 12 modules):** Moved ~35 KB of zero-filled buffers to `section .bss nobits align=4` (zeroed before `KERNEL_CLEAN_COPY` snapshot) with a compile-time 304 KB ceiling assertion, cutting `kernel.bin` from `285,601` B down to **`250,538` B**.
- **v0.11 — HackOS 95 Unified Release (`kernel.bin` = 285,601 / 311,296 B, 25,695 B free):**
  - **Windows 95 Cyberpunk UI (`gui.asm`, `gui_shell.asm`, `gui_icons.asm`):** 10 desktop icons, synthwave horizon wallpaper, Start Menu with submenus, Quick Launch, taskbar, system tray, Run/About/Shutdown dialogs, and 3 themes (`Cyber 95`, `Classic 95`, `Neon Synth`).
  - **HackOS Navigator 95 (`app_web.asm`, `web_net.asm`, `web_render.asm`, `web_ui.asm`):** Dedicated 644 KB high-RAM arena (`0x01200000..0x012A0FFF`), Win95 menu/13-button toolbar/Links bar/Find/Source/Save modal, 8-slot RAM cache, cookies, `IMG:4` (GIF/PNG/BMP/Baseline JPEG).
  - **Terminal + SSH-2 (`app_term.asm`, `ssh.asm`):** 256-line scrollback, history, Tab completion, `>`/`>>` redirection, SSH-2 client with interactive PTY shell, remote `exec`, SFTP v3, and SCP (`ssh`, `scp`, `sftp`, `hosts`, `dns`, `sha256`, `hexdump`).
  - **Calendar + Gmail (`app_cal.asm`, `gcal.asm`), Greenhouse (`app_greenhouse.asm`), Paint (`app_paint.asm`), Notepad (`app_note.asm`):** Full-screen Month/Week/Day Calendar with Google Calendar `.ics` / Bridge sync, live Greenhouse status dashboard, `320×200` 32-color Paint with undo/redo & BMP save/load, and 64 KB Notepad with wrap/selection/find-replace/undo.
  - **Pre-Compile P0 Review Fixes:** Fixed CSS selector >34 B infinite loop (`web_render.asm`), Stage 2 VBE `DS`/`SI` order (`stage2.asm`), `cal_day_of_week` `EDI`/`EBP` clobber (`rtc.asm`), `cal_add_event_simple` `ECX` clobber (`app_cal.asm`), `cmd_mv` same-file delete & `cmd_ping` `ESP` alignment (`app_term.asm`), Gemini role tag `0x00`/`\n` & `"outputs"` key (`app_gemini.asm`), `img.asm` `PLTE`/Deflate EOF/JPEG bounds guards, `sub_hover_idx` width & `"about:"` Run check (`gui_shell.asm`), and Greenhouse SSH collision / `gh_status_msg` buffer expansion (`app_greenhouse.asm`).
- **v0.10 — Bulletproof DNS + Baseline JPEG + Dillo/Arachne Browser (`kernel.bin` = 157,966 / 262,144 B):**
  - **DNS Failure Fix (`src/kernel/net.asm`):** 16-entry DNS cache (5-min TTL) + 1-slot LAN ARP cache, unique TXID & rotating UDP source port per query, incrementing IPv4 ID, strict response validation (`IP dst`, `UDP src=53`, `UDP dst=sport`, `DNS ID`, `QR==1`, `RCODE==0`, bounds checks), 3 UDP retries per server, fallback `primary → 8.8.8.8 → 1.1.1.1` (always restores `net_dns_ip`), HTTP/1.1 fast-close on `Content-Length` / chunked `0\r\n\r\n`, and new Terminal **`dns`** command (`dns`, `dns flush`, `dns <host>`).
  - **Pure-Assembly Baseline JPEG Decoder (`src/kernel/img.asm`):** ITU-T T.81 / ChaN `TJpgDec` style sequential DCT decoder (`SOI/DQT/SOF0/DHT/DRI/SOS`, `FF 00` unstuffing, canonical Huffman, exact separable integer 8×8 IDCT, BT.601 YCbCr→RGB, grayscale/4:4:4/4:2:2/4:2:0, auto-downscale `<= 320×200`) + regenerated vivid `about:logo.gif` + embedded `about:photo.jpg` (`IMG:4` on `about:hackos`!).
  - **Dillo + Arachne Browser Upgrades (`src/kernel/app_web.asm`):** 512 B URL buffers, RFC 3986 relative resolver (`?query`, `./`, `../`, ignores `javascript:`/`mailto:`/`#`), fixed host parser stopping at `?`/`#` and start-of-line `Location:` redirects, Dillo two-pass cell-bounded `<table>` layout w/ tinted `<th>` bars & full-height dividers, mini CSS `<style>` + `display:none` hiding, Arachne `GET`/`POST` + hidden/password/checkbox/`<button>` forms, margin collapsing, dynamic DNS diagnostic error page, numeric apostrophe/quote entities, dark-theme black-text luminance lift, and live hover URL preview in the status bar!
- **v0.9 — Rich "Crunchy" Cyber Browser (`680×500`):**
  - **Pure-Assembly Inline Image Decoders:** Native **GIF87a/89a** (LZW, transparency, interlacing — renders live `http://frogfind.com/img/frogfind.gif`!), **BMP** (8/24/32-bit), and **PNG** (8-bit color types 0/2/3/4/6, all 5 filters, full RFC 1951 Inflate). Toggle with **`[Img]`/`[NoI]`**.
  - **Styled Typography & Layout:** 2× crunchy `<h1>`/`<font size=6|7>`, faux-bold, sheared italic, underline, strikethrough, `<mark>`, `<small>`, `<font color>` (with dark-theme luminance lift!), `<center>` alignment, aligned multi-column `<table>`, `<blockquote>` neon accent bars, `<ol>`/`<ul>`, real `<input type="submit" value="...">` labels, word-boundary wrapping, UTF-8 transliteration, multi-line clickable links, and proportional clickable scrollbar.
- **v0.8 — Cyberpunk Gemini AI + HDD Installer:**
  - Open **`[Gem]`** in the Top Deck (or the featured neon bar in **Program Manager**).
  - Click **`[Key]`** (or run `gemini key <AIza...>` in Terminal) to save your Gemini API key to HackFS `gemini.key`.
  - Click **`[gemini-helium]`** to cycle models (`gemini-helium`, `gemini-4-neon`, `gemini-4-carbon`, `gemini-3.5-flash-lite`), type your prompt, and press **`Enter`** or **`[SEND]`**.
  - **Install to X41 Internal HDD:** Boot from USB, confirm your internal drive with `install` in Terminal, then run **`install YES`** (or click **`[InstHDD]` → `[CONF HDD?]`** in File Manager). Wait for **`INSTALL COMPLETE & VERIFIED!`**, then unplug the USB drive and reboot straight into HackOS from the X41's hard drive!
- **v0.16 — Pure-Assembly H.264 Baseline Video Player:**
  - Open **Media Player 95** (`media` or Desktop icon). All 7 codec self-tests display green in the bottom status bar: `ST: WAV ADP QOA MOD MP3 AIF 264`.
  - Press **`6`** (or click **`6:H264`**) to play the built-in 160×128 24-frame Constrained Baseline H.264 MP4 demo in **Video Mode** (`Play`, `Pause`, `Stop`, `Step`, `Loop`, `Audio`).
  - Stream or play external H.264 MP4/M4V/MOV or raw Annex-B `.h264`/`.264` files (up to 640×480, Baseline/CAVLC, YUV 4:2:0):
    - Terminal HTTP: **`curl -p http://<host>/video.mp4`**
    - Terminal SMB2: **`smb play <video.mp4>`**
    - **File Manager (`HackFS` / `SMB LAN`):** Click any `.mp4`/`.m4v`/`.mov`/`.h264`/`.264` file to open directly in Media Player 95 Video Mode.
  - Stage 2 now transparently decompresses the `HLZ4`-compressed kernel (`kernel.lz4` on disk, `LBA 17..624`, 304 KB slot) to up to **512 KB** in RAM (`0x00010000`), leaving ample headroom for future codecs and features.
- **v0.17 — Barnmedia Live LAN A/V Streaming (`skserver` → X41 Tablet):**
  - **One-command setup on `skserver` (Ubuntu):** Copy `tools/barnmedia_server.py` and `tools/install_barnmedia_skserver.sh` to `skserver` and run:
    ```bash
    bash install_barnmedia_skserver.sh
    ```
    This installs `ffmpeg` if needed, starts the `barnmedia-stream` systemd service on port `8095` (exposing `Barnmedia`, `Media`, and `Shared`), and verifies `/ping`.
  - **Connect from HackOS Terminal:**
    - `barn host <skserver-ip>:8095` — saves server host & verifies `BARNMEDIA OK`
    - `barn ls [share] [path]` — browse shares/folders over HTTP
    - `barn play <share> <path> [sec]` — stream live H.264 Baseline video + MP3 AC'97 audio
    - `barn audio <share> <path> [sec]` — audio-only live MP3 stream (FLAC, M4B, M4A, Opus, Ogg, huge MP3s)
    - `barn seek <sec>` — jump to any timestamp in the stream
    - `barn q <240|360>` — toggle 320×240 or 480×360 transcode resolution
    - `barn stop` — close active stream
  - **Automatic Upgrade in File Manager & Terminal:** Once `barn host` (or your SMB2 host) is set, clicking any `.mkv`/`.mp4`/`.avi`/`.mov`/`.m4v`/`.flv`/`.ts`/`.wmv` movie or unsupported/large (>16 MB) audio file (`.flac`/`.m4b`/`.m4a`/`.opus`/`.ogg`/`.wma`) in **HackFS → SMB LAN** (or `smb play <file>`) automatically streams live via `HKAV` with **`[-30s]` / `[+30s]`** seeking and **`Space`** pause/resume — and transparently reconnects SMB2 when you return to browsing!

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
