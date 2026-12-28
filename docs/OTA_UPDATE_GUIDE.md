# HackOS Over-The-Air (OTA) Update Guide

HackOS includes a **brick-proof A/B Over-The-Air (OTA) updater** so you can update your **ThinkPad X41 Tablet** (or QEMU image) straight over Wi-Fi/Ethernet without reflashing a USB drive for every build.

---

## 1. How It Works (Safety Pipeline)

Every OTA update replaces `/BOOT/KERNEL.LZ4` on your active FAT32 partition (and optionally updates Stage 2 at LBA `1..32` only when its SHA-256 changes):

1. **Manifest Fetch (`ota.txt`)** — Downloads `<OTA URL>/ota.txt` using the existing `pkg_http_fetch` stack (HTTP or native TLS 1.3 HTTPS).
2. **RAM-Only Download** — Downloads `kernel.lz4` into a dynamic KVMM buffer (`PKG_DL_DYN_SZ`). Disk is **not** touched until every check passes.
3. **Cryptographic & Format Verification** — Verifies exact byte length, full **SHA-256**, `HLZ4` magic/header bounds, and performs a full **dry-run HLZ4 decompression** in RAM.
4. **Automatic Backup (`/BOOT/KERNEL.BAK`)** — Copies the pristine currently running kernel from `KERNEL_CLEAN_COPY` (`0x00A80000`) to `/BOOT/KERNEL.BAK` once per boot.
5. **Write, Flush & Read-Back Verify** — Writes `/BOOT/KERNEL.LZ4`, flushes `FAT1`, `FAT2`, `FSInfo`, and the ATA write cache (`0xE7`), then reads `/BOOT/KERNEL.LZ4` back from disk and re-verifies its SHA-256. If read-back ever fails, it automatically restores `KERNEL_CLEAN_COPY`.
6. **Optional Stage 2 Update** — Hashes on-disk LBA `1..32`; if `ota.txt` lists a `stage2.bin` with a different SHA-256, downloads, verifies, writes, and flushes it.
7. **Stage 2 A/B Fallback** — On boot, [stage2.asm](../src/boot/stage2.asm) validates `/BOOT/KERNEL.LZ4` (`HLZ4` magic, size, and `raw_size` bounds). If primary is missing/corrupt—or if you hold **Shift** during boot—it automatically boots `/BOOT/KERNEL.BAK` and flags `BI_BOOT_SLOT = 1`.

---

## 2. One-Time Initial Setup

Flash your X41T drive **once** with a build that includes this A/B Stage 2 bootloader and `ota.asm`:

1. Build HackOS:
   ```powershell
   .\build.ps1
   ```
2. Flash `build\hackos.img` (or use `install 0 YES` / `Disks → Install OS` on an existing HackOS drive).
3. After this one-time flash, all future kernel updates can be installed over the network.

---

## 3. Local LAN Dev OTA (Fastest Workflow)

Start the included zero-dependency Python OTA server on your dev PC:

```powershell
python tools\ota_server.py
```

The server prints your LAN IP and copy-pasteable commands, and **regenerates `ota.txt` dynamically on every request** so rebuilding with `.\build.ps1` takes effect immediately without restarting the server.

Optional flags:
- `--port 8088` — change listening port (default `8088`).
- `--notes "Fix Wi-Fi timeout"` — add a release note shown by `ota check`.
- `--no-stage2` — publish kernel-only updates (omit `stage2.bin` from `ota.txt`).
- `--version v0.20.1` — override the version read from `src/kernel/bootinfo.inc`.

> **QEMU tip:** Use `http://10.0.2.2:8088` as the OTA URL inside QEMU user-mode networking.

---

## 4. Updating from HackOS

### Option A: Terminal CLI (`ota`)

```text
ota status                      # Show boot slot, saved URL, and last status
ota url http://192.168.1.50:8088 # Save OTA server URL to /ota.cfg
ota check                       # Fetch ota.txt and compare SHA-256 to running kernel
ota update                      # Download, verify, backup, write & read-back verify
ota rollback                    # Restore /BOOT/KERNEL.BAK -> /BOOT/KERNEL.LZ4
reboot                          # Reboot into the updated/rolled-back kernel
```

### Option B: System Diagnostics GUI

1. Open **System Diagnostics** → **Overview** tab.
2. The OTA panel shows:
   - **OS Boot:** running version + `[Primary]` (green) or `[FALLBACK .BAK]` (amber).
   - **OTA URL:** current persisted URL from `/ota.cfg`.
   - **OTA:** live status message (color-coded info/success/warning/error).
3. Click **`[OTA Update]`** to run the full verified update pipeline.
4. Click **`[Reboot]`** once status turns green (`Updated to ...! Reboot to apply.`).

---

## 5. Static / GitHub Pages Hosting

To publish a static OTA bundle alongside your package repository:

```powershell
python tools\ota_server.py --export build\ota_pages --notes "Release notes"
```

This writes:
- `ota.txt`
- `kernel.lz4`
- `stage2.bin` (unless `--no-stage2` is passed)

The default OTA URL on a fresh install is `https://scking13.github.io/HackOS`, persisted/overridden by `/ota.cfg`.

### `ota.txt` Manifest Format

Plain-text `key=value` lines (`#` comments and blank lines ignored):

```ini
# HackOS OTA Update Manifest
version=v0.20.0
kernel_file=kernel.lz4
kernel_size=316346
kernel_raw_size=485998
kernel_sha256=<64-char-hex-sha256>
stage2_file=stage2.bin
stage2_size=2515
stage2_sha256=<64-char-hex-sha256>
notes=Optional one-line release summary
```

Required fields: `version`, `kernel_size`, `kernel_sha256`. All other fields are optional.

---

## 6. Recovery & Rollback

If an update ever misbehaves or fails to boot:

- **Automatic Fallback:** If `/BOOT/KERNEL.LZ4` is missing or fails HLZ4 header checks, Stage 2 automatically boots `/BOOT/KERNEL.BAK`.
- **Manual Fallback Key:** Hold **Left Shift** or **Right Shift** while Stage 2 boots to force `/BOOT/KERNEL.BAK`.
- **Confirm Slot:** Both System Diagnostics (`[FALLBACK .BAK]`) and `ota status` tell you when you are running the backup kernel.
- **Permanent Rollback:** Run `ota rollback` in Terminal to restore `/BOOT/KERNEL.BAK` back into `/BOOT/KERNEL.LZ4` (with full HLZ4 dry-run verification), then `reboot`.

---

## 7. Troubleshooting

| Symptom | Fix |
| :--- | :--- |
| `ERR: Failed to fetch ota.txt` | Verify Wi-Fi/DHCP (`ifconfig`), URL (`ota url`), and allow TCP port `8088` through Windows Firewall. |
| `ERR: Kernel SHA-256 mismatch!` | A rebuild happened mid-download or the manifest is stale. Re-run `ota update`. Nothing was written to disk. |
| `ERR: No FAT32 volume mounted` | Mount a writable FAT32 drive in **Diagnostics → Disks** or `mount 0`. |
| `ERR: /BOOT/KERNEL.BAK not found` | No backup exists yet until at least one OTA update has completed. |
| Update succeeds, same version shows | Remember to `reboot` so Stage 2 loads the new `/BOOT/KERNEL.LZ4`. |
