; ============================================================================
; HackOS - Shared Boot & Memory Contract (v0.6 "256KB + ATA + HackFS")
; ============================================================================
; Disk Layout (build\hackos.img, 1,474,560 bytes = 2,880 sectors):
;   LBA 0        (512 B)    Stage 1 MBR (loads LBA 1..16 and LBA 17..144)
;   LBA 1..16    (8 KB)     Stage 2 Loader (loads LBA 145..624 and 625..1008)
;   LBA 17..624  (304 KB)   32-bit Protected Mode Kernel (max 311,296 bytes)
;   LBA 625..1008 (192 KB)  Intel ipw2200-bss.fw v3.0 firmware image
;   LBA 1024..end           HackFS v1 persistent filesystem (superblock + dir + data)
;
; Physical Memory Map:
;   0x00005000 - 0x00005FFF  (4 KB)   IBM 8x16 VGA BIOS ROM font
;   0x00006000 - 0x000061FF  (512 B)  VBE VbeInfoBlock
;   0x00006200 - 0x000062FF  (256 B)  VBE ModeInfoBlock
;   0x00006400 - 0x000064FF  (256 B)  BootInfo struct
;   0x00006600 - 0x00007BFF           16-bit Real Mode stack (SS=0, SP=0x7C00)
;   0x00007C00 - 0x00007DFF  (512 B)  Stage 1 MBR
;   0x00007E00 - 0x00009DFF  (8 KB)   Stage 2 Loader
;   0x00010000 - 0x0008FFFF  (512 KB) 32-bit Protected Mode Kernel (decompressed from HLZ4)
;   0x00060000 - 0x0008FFFF  (192 KB) Stage 2 temporary firmware load buffer (copied to 0x00700000)
;   0x00100000 - 0x001F0000           32-bit Kernel Stack (ESP=0x001F0000)
;   0x00200000 - 0x005FFFFF  (4 MB)   32-bit ARGB Software Backbuffer
;   0x00600000 - 0x0060FFFF  (64 KB)  Paintbrush 320x200 1-byte/pixel canvas buffer
;   0x00610000 - 0x00613FFF  (16 KB)  Calendar events (64 x 64-byte slots)
;   0x00614000 - 0x00614FFF  (4 KB)   PCI device table (32 x 32-byte entries)
;   0x00620000 - 0x0062FFFF  (64 KB)  e1000 RX/TX rings & packet DMA buffers
;   0x00630000 - 0x00637FFF  (32 KB)  Terminal scrollback buffer (256 x 128 B)
;   0x00638000 - 0x00638FFF  (4 KB)   Terminal command history (16 x 128 B)
;   0x00640000 - 0x0064FFFF  (64 KB)  Streaming TCP RX buffer
;   0x00660000 - 0x0066FFFF  (64 KB)  iwi2915 CMD + TX0..TX3 descriptor rings
;   0x00680000 - 0x0069FFFF  (128 KB) iwi2915 TX data buffers (64 x 2048 B)
;   0x006A0000 - 0x006BFFFF  (128 KB) iwi2915 RX data buffers (32 x 4096 B)
;   0x00700000 - 0x0073FFFF  (256 KB) Intel ipw2200-bss.fw contiguous copy
;   0x00740000 - 0x0077FFFF  (256 KB) iwi2915 firmware DMA staging buffer
;   0x00780000 - 0x00780FFF  (4 KB)   HackFS directory cache (64 x 64 B)
;   0x00781000 - 0x00781FFF  (4 KB)   HackFS superblock cache
;   0x00782000 - 0x00791FFF  (64 KB)  HackFS file read/write scratch buffer
;   0x007D8000 - 0x007DFFFF  (32 KB)  TLS 1.3 TX plaintext staging buffer
;   0x007E0000 - 0x007E7FFF  (32 KB)  TLS 1.3 handshake transcript buffer
;   0x007E8000 - 0x007EDFFF  (24 KB)  TLS 1.3 raw record buffer
;   0x007EE000 - 0x007F5FFF  (32 KB)  TLS 1.3 handshake reassembly buffer
;   0x007F6000 - 0x007FBFFF  (24 KB)  TLS 1.3 decrypted plaintext buffer
;   0x007FC000 - 0x007FFFFF  (16 KB)  TLS 1.3 encrypted record staging
;   0x00800000 - 0x0083FFFF  (256 KB) Raw HTTP/HTTPS response buffer
;   0x00840000 - 0x0087FFFF  (256 KB) Decoded HTML body / edit buffer
;   0x00880000 - 0x0089FFFF  (128 KB) Gemini AI chat transcript & JSON buffer
;   0x008A0000 - 0x008AFFFF  (64 KB)  Notepad text buffer
;   0x008B0000 - 0x008BFFFF  (64 KB)  Notepad clipboard buffer
;   0x008C0000 - 0x008CFFFF  (64 KB)  Notepad undo snapshot buffer
;   0x00900000 - 0x0094BFFF  (304 KB) Pristine kernel snapshot for HDD installer
;   0x00980000 - 0x009BFFFF  (256 KB) Raw HTTP/HTTPS inline image download buffer
;   0x009C0000 - 0x009FFFFF  (256 KB) De-chunked inline image file buffer
;   0x00A00000 - 0x00A3FFFF  (256 KB) GIF LZW / PNG inflate & scanline workspace
;   0x00A40000 - 0x00C3FFFF  (2 MB)   8-slot decoded ARGB image cache (8 x 256 KB)
;   0x00E40000 - 0x00E4FFFF  (64 KB)  SSH-2 TX packet staging (+32KB msg stage)
;   0x00E50000 - 0x00E5FFFF  (64 KB)  SSH-2 RX packet decrypt (+36KB SFTP pkt)
;   0x00E60000 - 0x00E6FFFF  (64 KB)  SSH-2 SCP/SFTP file transfer buffer
;   0x00E70000 - 0x00E77FFF  (32 KB)  SSH-2 KEX staging + 16 KB SFTP RX stream
;   0x00E78000 - 0x00E7FFFF  (32 KB)  Terminal '>' / '>>' output capture buffer
;   0x00E80000 - 0x00E8FFFF  (64 KB)  SSH-2 SFTP TX buf (+0) & hosts table (+16KB)
;   0x00D80000 - 0x00D87FFF  (32 KB)  Calendar v2 events (128 x 256 B)
;   0x00D90000 - 0x00DCFFFF  (256 KB) Dedicated Calendar raw HTTP/HTTPS buffer
;   0x00DD0000 - 0x00E0FFFF  (256 KB) Dedicated Calendar decoded HTTP body buffer
;   0x00D00000 - 0x00D3FFFF  (256 KB) Greenhouse raw HTTP response buffer
;   0x00D40000 - 0x00D7FFFF  (256 KB) Greenhouse decoded JSON body buffer
;   0x01000000 - 0x0107FFFF  (512 KB) Paintbrush 8-slot undo/redo ring (8 x 64 KB)
;   0x01080000 - 0x0108FFFF  (64 KB)  Paintbrush scanline flood-fill stack
;   0x01090000 - 0x010AFFFF  (128 KB) Paintbrush BMP encode/decode staging buffer
;   0x01200000 - 0x012A0FFF  (644 KB) Navigator 95 high-RAM arena (WEB_RAM_BASE in app_web.asm)
;   0x01300000 - 0x0130FFFF  (64 KB)  Performance Monitor CPU/RAM/IRQ histories
;   0x01310000 - 0x0131FFFF  (64 KB)  Hardware Button bindings & raw event ring
;   0x01320000 - 0x0132FFFF  (64 KB)  Relocated kernel .bss (KERNEL_BSS_HIGH)
;   0x01400000 - 0x0144FFFF  (320 KB) AC'97 BDL + 32x8KB PCM DMA ring buffers
;   0x01500000 - 0x016FFFFF  (2 MB)   Navigator 95 JavaScript engine arena (JS_RAM_BASE)
;   0x01740000 - 0x0177FFFF  (256 KB) MP3 math tables, bit reservoir & filterbank
;   0x01780000 - 0x017FFFFF  (512 KB) SMB2 TX/RX buffers, dir table & NTLMv2 work
;   0x01800000 - 0x027FFFFF  (16 MB)  Media file / large download buffer (MEDIA_FILE_BUF)
;   0x02800000 - 0x037FFFFF  (16 MB)  Decoded 16-bit stereo PCM circular ring (MEDIA_PCM_BUF)
;   0x03800000 - 0x03FFFFFF  (8 MB)   H.264 Baseline decoder & MP4 sample arena (H264_RAM_BASE)
;   0x05000000 - 0x051FFFFF  (2 MB)   hpkg DB, repo index, HTTP staging & menu buffers (PKG_RAM_BASE)
;   0x05200000 - 0x059FFFFF  (8 MB)   4 dynamic GUI package slots x 2 MB (APP_SLOTS_BASE)
;   0x05A00000 - 0x05BFFFFF  (2 MB)   Synchronous CLI package execution slot (PKG_CLI_SLOT)
;   0x06000000 - RAM_END              General-purpose free-list heap (SYS_HEAP_BASE)
; ============================================================================

FONT_ADDR       equ 0x00005000
VBE_INFO_ADDR   equ 0x00006000
VBE_MODE_ADDR   equ 0x00006200
BOOTINFO_ADDR   equ 0x00006400
KERNEL_LOAD     equ 0x00010000
FW_STAGE_LOW    equ 0x00060000
KERNEL_STACK    equ 0x001F0000
BACKBUF_ADDR    equ 0x00200000
PAINT_BUF_ADDR  equ 0x00600000
CAL_EVENTS_ADDR equ 0x00610000
PCI_TABLE_ADDR  equ 0x00614000
NET_DMA_ADDR    equ 0x00620000
NET_TX_BUF      equ 0x0062D000
NET_RX_BUF      equ 0x0062D800
TERM_BUF_ADDR   equ 0x00630000
TERM_HIST_ADDR  equ 0x00638000
TCP_RX_BUF      equ 0x00640000

IWI_CMD_RING    equ 0x00660000
IWI_TX0_RING    equ 0x00661000
IWI_TX1_RING    equ 0x00665000
IWI_TX2_RING    equ 0x00669000
IWI_TX3_RING    equ 0x0066D000
IWI_TX_BUFS     equ 0x00680000
IWI_RX_BUFS     equ 0x006A0000
IWI_FW_DMA      equ 0x00700000
IWI_FW_STAGE    equ 0x00740000

FS_DIR_BUF      equ 0x00780000
FS_SUPER_BUF    equ 0x00781000
FS_IO_BUF       equ 0x00782000

TLS_TX_BUF      equ 0x007D8000
TLS_TRANSCRIPT  equ 0x007E0000
TLS_REC_BUF     equ 0x007E8000
TLS_HS_BUF      equ 0x007EE000
TLS_DEC_BUF     equ 0x007F6000
TLS_ENC_BUF     equ 0x007FC000

HTML_BUF_ADDR       equ 0x04400000   ; 1 MB raw HTTP/HTTPS response buffer
HTML_BODY_BUF       equ 0x04500000   ; 1 MB decoded/gunzipped HTML body
WEB_MODERN_IMG_RAW  equ 0x04600000   ; 1 MB gzip staging / [Modern] HKWB buffer
WEB_CSS_EXT_BUF     equ 0x04700000   ; 256 KB external <link rel=stylesheet> buffer
WEB_MODERN_FRAME    equ 0x04800000   ; 2 MB [Modern] 32-bit ARGB viewport frame
DOOM_RAM_BASE       equ 0x04000000   ; 4 MB HackDOOM arena (FB/ZBUF/TRIG/TEX/SPR/MAP)
GEMINI_BUF_ADDR     equ 0x00880000
NOTE_BUF_ADDR   equ 0x008A0000
NOTE_CLIP_ADDR  equ 0x008B0000
NOTE_UNDO_ADDR  equ 0x008C0000
NOTE_MAX        equ 65536
KERNEL_CLEAN_COPY equ 0x00900000

IMG_RAW_BUF     equ 0x00980000
IMG_BODY_BUF    equ 0x009C0000
IMG_WORK_BUF    equ 0x00A00000
IMG_CACHE_PIXELS equ 0x04A00000      ; 4 MB (16 slots x 256 KB)

SSH_TX_BUF      equ 0x00E40000
SSH_RX_BUF      equ 0x00E50000
SSH_XFER_BUF    equ 0x00E60000
SSH_KEX_BUF     equ 0x00E70000
TERM_REDIR_BUF  equ 0x00E78000
SSH_STATE_BUF   equ 0x00E80000
GH_RAW_BUF         equ 0x00D00000
GH_BODY_BUF        equ 0x00D40000
CAL_EVENTS_V2_ADDR equ 0x00D80000
CAL_HTTP_RAW_BUF   equ 0x00D90000
CAL_HTTP_BODY_BUF  equ 0x00DD0000
PAINT_UNDO_ADDR    equ 0x01000000
PAINT_FILL_STACK   equ 0x01080000
PAINT_BMP_BUF      equ 0x01090000
PERF_RAM_BASE      equ 0x01300000
BTN_RAM_BASE       equ 0x01310000
KERNEL_BSS_HIGH    equ 0x01320000
AC97_DMA_BASE      equ 0x01400000
JS_RAM_BASE        equ 0x01500000
JS_RAM_END         equ 0x01700000
MEDIA_FILE_BUF     equ 0x01800000
MEDIA_FILE_MAX     equ 16777216
MEDIA_PCM_BUF      equ 0x02800000
MEDIA_PCM_MAX      equ 16777216
MEDIA_PCM_FRAMES   equ 4194304       ; 0x00400000 (exact power of 2)
MEDIA_PCM_MASK     equ 0x003FFFFF
H264_RAM_BASE      equ 0x03800000
H264_DPB_BASE      equ (H264_RAM_BASE + 0x000000) ; 8 x 512 KB YUV420p slots (4 MB)
H264_RGB_BUF       equ (H264_RAM_BASE + 0x400000) ; 1.5 MB decoded ARGB32 frame (up to 640x480)
H264_MB_CTX        equ (H264_RAM_BASE + 0x580000) ; 512 KB macroblock context (2048 x 256 B)
H264_RBSP_BUF      equ (H264_RAM_BASE + 0x600000) ; 512 KB de-emulated NAL RBSP
MP4_SAMPLE_TAB     equ (H264_RAM_BASE + 0x680000) ; 1 MB sample table (131072 x 8 B)
H264_WORK_BUF      equ (H264_RAM_BASE + 0x780000) ; 512 KB CAVLC LUTs & scratch
MP3_WORK_BASE      equ 0x01740000
SMB_RAM_BASE       equ 0x01780000
SMB_TX_BUF         equ (SMB_RAM_BASE + 0x00000)
SMB_RX_BUF         equ (SMB_RAM_BASE + 0x10000)
SMB_DIR_TABLE      equ (SMB_RAM_BASE + 0x20000)
SMB_WORK_BUF       equ (SMB_RAM_BASE + 0x28000)
SMB_HOST_TABLE     equ (SMB_RAM_BASE + 0x38000)
SMB_SHARE_TABLE    equ (SMB_RAM_BASE + 0x3A000)

; Package Manager (hpkg), Dynamic App Slots & Tier 2 Free-List Heap
PKG_RAM_BASE       equ 0x05000000
PKG_DB_BUF         equ (PKG_RAM_BASE + 0x000000) ; 4 KB (32 x 128 B installed DB)
PKG_REPO_BUF       equ (PKG_RAM_BASE + 0x001000) ; 16 KB (64 x 256 B repo index)
PKG_WORK_BUF       equ (PKG_RAM_BASE + 0x005000) ; 4 KB URL/host/path/argv scratch
PKG_MENU_BUF       equ (PKG_RAM_BASE + 0x006000) ; 4 KB dynamic menu + slot state + titles
PKG_REPO_RAW       equ (PKG_RAM_BASE + 0x010000) ; 64 KB raw repo.txt buffer
PKG_DL_RAW         equ (PKG_RAM_BASE + 0x020000) ; 896 KB raw HTTP response staging
PKG_DL_BODY        equ (PKG_RAM_BASE + 0x100000) ; 1 MB de-chunked HTTP / .hpk staging
PKG_DL_RAW_MAX     equ 0x0E0000
PKG_DL_BODY_MAX    equ 0x100000

APP_SLOTS_BASE     equ 0x05200000
APP_SLOT_SZ        equ 0x00200000                ; 2 MB per dynamic GUI slot
APP_SLOT_CNT       equ 4                         ; WIN_PKG_0..WIN_PKG_3
PKG_CLI_SLOT       equ 0x05A00000                ; 2 MB dedicated CLI execution slot
SYS_HEAP_BASE      equ 0x06000000                ; General-purpose free-list heap start

; BootInfo field offsets (all dwords, 32-bit)
BI_FB_ADDR      equ 0x00    ; physical linear framebuffer pointer
BI_FB_WIDTH     equ 0x04    ; pixels wide
BI_FB_HEIGHT    equ 0x08    ; pixels tall
BI_FB_PITCH     equ 0x0C    ; bytes per scanline
BI_FB_BPP       equ 0x10    ; 32, 24, or 16
BI_VBE_MODE     equ 0x14    ; selected VBE mode number
BI_FONT_ADDR    equ 0x18    ; 0x00005000
BI_BOOT_DRIVE   equ 0x1C    ; zero-extended BIOS DL
BI_FW_ADDR      equ 0x20    ; 0x00700000 (ipw2200-bss.fw in RAM)
BI_FW_SIZE      equ 0x24    ; firmware size in bytes
BI_MEM_KB       equ 0x28    ; total usable physical RAM in KB (E820/E801)
