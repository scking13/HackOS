; ============================================================================
; HackOS - Shared Boot & Memory Contract (v0.19 "FAT32 + Paging + Ring 3")
; ============================================================================
; Disk Layout (build\hackos.img, default 36 MB = 73,728 sectors):
;   LBA 0        (512 B)    Stage 1 MBR (loads LBA 1..32 -> Stage 2)
;   LBA 1..32    (16 KB)    Stage 2 FAT32 Loader (reads /BOOT/KERNEL.LZ4 & FW)
;   LBA 2048..end           Active FAT32 Partition (type 0x0C, cluster >= 65525)
;     /BOOT/KERNEL.LZ4      HLZ4-compressed 32-bit kernel (up to 768 KB on disk)
;     /BOOT/IPW2200.FW      Intel ipw2200-bss.fw v3.0 firmware image
;
; Physical Memory Map:
;   0x00005000 - 0x00005FFF  (4 KB)   IBM 8x16 VGA BIOS ROM font
;   0x00006000 - 0x000061FF  (512 B)  VBE VbeInfoBlock
;   0x00006200 - 0x000062FF  (256 B)  VBE ModeInfoBlock
;   0x00006400 - 0x000064FF  (256 B)  BootInfo struct
;   0x00006600 - 0x00007BFF           16-bit Real Mode stack (SS=0, SP=0x7C00)
;   0x00007C00 - 0x00007DFF  (512 B)  Stage 1 MBR
;   0x00007E00 - 0x0000BDFF  (16 KB)  Stage 2 FAT32 Loader
;   0x0000C000 - 0x0000CFFF  (4 KB)   Stage 2 FAT sector cache
;   0x00010000 - 0x00017FFF  (32 KB)  Stage 2 real-mode disk read bounce buffer
;   0x00100000 - 0x001FFFFF  (1 MB)   32-bit Protected Mode Kernel (decompressed)
;   0x00200000 - 0x005FFFFF  (4 MB)   32-bit ARGB Software Backbuffer
;   0x00600000 - 0x0060FFFF  (64 KB)  Paintbrush 320x200 1-byte/pixel canvas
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
;   0x00780000 - 0x00783FFF  (16 KB)  FAT32 CWD directory cache (256 x 64 B)
;   0x00784000 - 0x00784FFF  (4 KB)   FAT32 BPB + FSInfo cache
;   0x00785000 - 0x00794FFF  (64 KB)  FAT32 file read/write scratch buffer
;   0x00795000 - 0x00795FFF  (4 KB)   FAT32 cached FAT table sector
;   0x00796000 - 0x00799FFF  (16 KB)  FAT32 directory cluster scratch
;   0x0079A000 - 0x0079AFFF  (4 KB)   FAT32 CWD string + path walk scratch
;   0x007C0000 - 0x007CFFFF  (64 KB)  Disk Info/Management cache & scratch
;   0x007D8000 - 0x007FFFFF           TLS 1.3 staging/transcript/record buffers
;   0x00880000 - 0x0089FFFF  (128 KB) Gemini AI chat transcript & JSON buffer
;   0x008A0000 - 0x008CFFFF  (192 KB) Notepad text/clip/undo buffers
;   0x00900000 - 0x0090FFFF  (64 KB)  Kernel USB UHCI DMA slab + MSC bounce
;   0x00910000 - 0x00913FFF  (16 KB)  Kernel USB controller/device/HID/MSC state
;   0x00980000 - 0x00A3FFFF  (768 KB) Inline image download/decode workspace
;   0x00A80000 - 0x00B7FFFF  (1 MB)   Pristine /BOOT/KERNEL.LZ4 copy (HDD inst)
;   0x00B80000 - 0x00B87FFF  (32 KB)  PMM page-frame bitmap (covers up to 1 GB)
;   0x00BA0000 - 0x00BA0FFF  (4 KB)   Kernel Page Directory (VMM_KPD_ADDR)
;   0x00BA1000 - 0x00C20FFF  (512 KB) Kernel Page Tables 0..127 (0..512 MB)
;   0x00C30000 - 0x00C30FFF  (4 KB)   Ring-3 read-only HackABI/syscall page
;   0x00C31000 - 0x00C31FFF  (4 KB)   32-bit TSS + relocated 6-entry GDT
;   0x00C32000 - 0x00C3FFFF  (56 KB)  Per-process Ring-3 ProcCtx table
;   0x00C52000 - 0x00C53FFF  (8 KB)   Multi-socket TCP TCB table
;   0x00C54000 - 0x00C57FFF  (16 KB)  Async HTTP/TLS worker job queue table
;   0x00CC0000 - 0x00CFFFF0  (256 KB) 32-bit Kernel Stack (ESP=0x00CFFFF0)
;   0x00D00000 - 0x00E8FFFF           Greenhouse, Calendar v2, SSH-2 buffers
;   0x01000000 - 0x010AFFFF           Paintbrush undo/fill/BMP buffers
;   0x01200000 - 0x012A0FFF           Navigator 95 high-RAM arena
;   0x01300000 - 0x0132FFFF           PerfMon, Buttons, Kernel high-RAM .bss
;   0x01400000 - 0x0144FFFF           AC'97 BDL + DMA ring buffers
;   0x01500000 - 0x016FFFFF  (2 MB)   Navigator 95 JS engine arena
;   0x01740000 - 0x017FFFFF           MP3 tables + SMB2 arena
;   0x01800000 - 0x03FFFFFF  (40 MB)  Media file, PCM ring, H.264 arena
;   0x04000000 - 0x04DFFFFF           HackDOOM, Web buffers, Image cache
;   0x05000000 - 0x05BFFFFF           hpkg DB/repo + Ring-0 KMOD/staging slots
;   0x06000000 - 0x06FFFFFF  (16 MB)  Kernel/KMOD free-list heap (SYS_HEAP_BASE)
;   0x07000000 - RAM_END              PMM allocatable physical pages (Ring 3)
; ============================================================================

%define HACKOS_VERSION "v0.22.1"

FONT_ADDR          equ 0x00005000
VBE_INFO_ADDR      equ 0x00006000
VBE_MODE_ADDR      equ 0x00006200
BOOTINFO_ADDR      equ 0x00006400
S2_FAT_CACHE       equ 0x0000C000
S2_BOUNCE_ADDR     equ 0x00010000
KERNEL_LOAD        equ 0x00100000
KERNEL_STACK       equ 0x00CFFFF0
BACKBUF_ADDR       equ 0x00200000
PAINT_BUF_ADDR     equ 0x00600000
CAL_EVENTS_ADDR    equ 0x00610000
PCI_TABLE_ADDR     equ 0x00614000
NET_DMA_ADDR       equ 0x00620000
NET_TX_BUF         equ 0x0062D000
NET_RX_BUF         equ 0x0062D800
TERM_BUF_ADDR      equ 0x00630000
TERM_HIST_ADDR     equ 0x00638000
TCP_RX_BUF         equ 0x00640000

IWI_CMD_RING       equ 0x00660000
IWI_TX0_RING       equ 0x00661000
IWI_TX1_RING       equ 0x00665000
IWI_TX2_RING       equ 0x00669000
IWI_TX3_RING       equ 0x0066D000
IWI_TX_BUFS        equ 0x00680000
IWI_RX_BUFS        equ 0x006A0000
IWI_FW_DMA         equ 0x00700000
IWI_FW_STAGE       equ 0x00740000

FAT_PART_LBA_DEF   equ 2048
FS_DIR_BUF         equ 0x00780000    ; 16 KB (256 x 64 B)
FS_SUPER_BUF       equ 0x00784000    ; 4 KB (BPB + FSInfo)
FS_IO_BUF          equ 0x00785000    ; 64 KB
FAT_SEC_BUF        equ 0x00795000    ; 4 KB (cached FAT sector)
FAT_DIR_SEC        equ 0x00796000    ; 16 KB (dir cluster scratch)
FAT_PATH_BUF       equ 0x0079A000    ; 4 KB (CWD + path scratch)
ATA_DMA_PRDT       equ 0x007A0000    ; 4 KB PCI Bus Master IDE PRDT (aligned)
ATA_DMA_BUF        equ 0x007B0000    ; 64 KB DMA bounce buffer (64 KB-aligned!)
DISK_RAM_BASE      equ 0x007C0000    ; 64 KB Disk Info/Management cache & scratch

TLS_TX_BUF         equ 0x007D8000
TLS_TRANSCRIPT     equ 0x007E0000
TLS_REC_BUF        equ 0x007E8000
TLS_HS_BUF         equ 0x007EE000
TLS_DEC_BUF        equ 0x007F6000
TLS_ENC_BUF        equ 0x007FC000

HTML_BUF_ADDR      equ 0x04400000    ; 1 MB raw HTTP/HTTPS response buffer
HTML_BODY_BUF      equ 0x04500000    ; 1 MB decoded/gunzipped HTML body
WEB_MODERN_IMG_RAW equ 0x04600000    ; 1 MB gzip staging / [Modern] HKWB buffer
WEB_CSS_EXT_BUF    equ 0x04700000    ; 256 KB external <link rel=stylesheet>
WEB_MODERN_FRAME   equ 0x04800000    ; 2 MB [Modern] 32-bit ARGB viewport frame
DOOM_RAM_BASE      equ 0x04000000    ; 4 MB HackDOOM arena
GEMINI_BUF_ADDR    equ 0x00880000
NOTE_BUF_ADDR      equ 0x008A0000
NOTE_CLIP_ADDR     equ 0x008B0000
NOTE_UNDO_ADDR     equ 0x008C0000
NOTE_MAX           equ 65536
KERNEL_CLEAN_COPY  equ 0x00A80000    ; 1 MB pristine /BOOT/KERNEL.LZ4 copy

IMG_RAW_BUF        equ 0x00980000
USB_DMA_BASE       equ 0x00900000    ; 64 KB aligned: 4x8 KB UHCI + 32 KB MSC bounce
USB_STATE_BASE     equ 0x00910000    ; 16 KB USB ctrl/dev/HID/MSC state tables
IMG_BODY_BUF       equ 0x009C0000
IMG_WORK_BUF       equ 0x00A00000
IMG_CACHE_PIXELS   equ 0x04A00000    ; 4 MB (16 slots x 256 KB)

; PMM / Paging / Ring-3 Kernel Structures
PMM_BITMAP_ADDR    equ 0x00B80000    ; 32 KB (1 GB of 4 KB pages)
VMM_KPD_ADDR       equ 0x00BA0000    ; 4 KB Kernel Page Directory
VMM_KPT_BASE       equ 0x00BA1000    ; 512 KB (128 x 4 KB kernel PTs)
RING3_TRAMP_PHYS   equ 0x00C30000    ; 4 KB read-only user HackABI/syscall page
KERNEL_TSS_ADDR    equ 0x00C31000    ; 4 KB 32-bit TSS + relocated 6-entry GDT
PROC_TABLE_BASE    equ 0x00C32000    ; 56 KB per-process Ring-3 ProcCtx table
VMM_KVPT_BASE      equ 0x00C40000    ; 64 KB (16 PTs mapping KVMM_BASE 64 MB)
KVMM_BITMAP_ADDR   equ 0x00C50000    ; 4 KB dynamic KVMM page bitmap
SCHED_TCB_BASE     equ 0x00C51000    ; 4 KB preemptive thread control blocks
TCP_SOCK_TABLE     equ 0x00C52000    ; 4 KB multi-socket TCP TCB table
ASYNC_NET_BASE     equ 0x00C54000    ; 16 KB async HTTP/TLS worker job table
KVMM_BASE          equ 0x20000000    ; 64 MB dynamic kernel virtual arena
KVMM_PAGES         equ 16384         ; 64 MB / 4 KB

SSH_TX_BUF         equ 0x00E40000
SSH_RX_BUF         equ 0x00E50000
SSH_XFER_BUF       equ 0x00E60000
SSH_KEX_BUF        equ 0x00E70000
TERM_REDIR_BUF     equ 0x00E78000
SSH_STATE_BUF      equ 0x00E80000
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
H264_DPB_BASE      equ (H264_RAM_BASE + 0x000000)
H264_RGB_BUF       equ (H264_RAM_BASE + 0x400000)
H264_MB_CTX        equ (H264_RAM_BASE + 0x580000)
H264_RBSP_BUF      equ (H264_RAM_BASE + 0x600000)
MP4_SAMPLE_TAB     equ (H264_RAM_BASE + 0x680000)
H264_WORK_BUF      equ (H264_RAM_BASE + 0x780000)
MP3_WORK_BASE      equ 0x01740000
SMB_RAM_BASE       equ 0x01780000
SMB_TX_BUF         equ (SMB_RAM_BASE + 0x00000)
SMB_RX_BUF         equ (SMB_RAM_BASE + 0x10000)
SMB_DIR_TABLE      equ (SMB_RAM_BASE + 0x20000)
SMB_WORK_BUF       equ (SMB_RAM_BASE + 0x28000)
SMB_HOST_TABLE     equ (SMB_RAM_BASE + 0x38000)
SMB_SHARE_TABLE    equ (SMB_RAM_BASE + 0x3A000)

; Package Manager (hpkg), Ring-0 KMOD/Staging Slots & Heap/PMM Pools
PKG_RAM_BASE       equ 0x05000000
PKG_DB_BUF         equ (PKG_RAM_BASE + 0x000000) ; 4 KB (32 x 128 B installed DB)
PKG_REPO_BUF       equ (PKG_RAM_BASE + 0x001000) ; 16 KB (64 x 256 B repo index)
PKG_WORK_BUF       equ (PKG_RAM_BASE + 0x005000) ; 4 KB URL/host/path/argv scratch
PKG_MENU_BUF       equ (PKG_RAM_BASE + 0x006000) ; 4 KB dynamic menu + slot state
PKG_REPO_RAW       equ (PKG_RAM_BASE + 0x010000) ; 64 KB raw repo.txt buffer
PKG_DL_RAW         equ (PKG_RAM_BASE + 0x020000) ; 896 KB raw HTTP response staging
PKG_DL_BODY        equ (PKG_RAM_BASE + 0x100000) ; 1 MB de-chunked HTTP / .hpk staging
PKG_DL_RAW_MAX     equ 0x0E0000
PKG_DL_BODY_MAX    equ 0x100000

APP_SLOTS_BASE     equ 0x05200000
APP_SLOT_SZ        equ 0x00200000                ; 2 MB per Ring-0 KMOD GUI slot
APP_SLOT_CNT       equ 8                         ; WIN_PKG_0..WIN_PKG_7
PKG_CLI_SLOT       equ 0x05A00000                ; 2 MB CLI/decompress staging slot
SYS_HEAP_BASE      equ 0x06000000                ; 16 MB kernel/KMOD free-list heap
PMM_POOL_BASE      equ 0x07000000                ; PMM allocatable physical pages

; Per-Process Ring-3 Virtual Address Layout (0x40000000..0x7FFFFFFF)
USER_VIRT_BASE     equ 0x40000000                ; ELF32/HXA1 image base (16 MB max)
USER_HEAP_BASE     equ 0x41000000                ; Per-process demand-paged heap
USER_HEAP_MAX      equ 0x7FE00000                ; Max heap break
USER_STACK_MIN     equ 0x7FF00000                ; Auto-grow stack floor (1 MB max)
USER_STACK_INIT    equ 0x7FFDF000                ; Initial 128 KB mapped stack base
USER_STACK_TOP     equ 0x7FFFEFF0                ; Initial user ESP
USER_ABI_ADDR      equ 0x7FFFF000                ; RO user HackABI table + stubs
USER_RET_TRAMP     equ 0x7FFFFF00                ; RO `int 0x81; jmp $` return pad

; BootInfo field offsets (all dwords, 32-bit)
BI_FB_ADDR         equ 0x00    ; physical linear framebuffer pointer
BI_FB_WIDTH        equ 0x04    ; pixels wide
BI_FB_HEIGHT       equ 0x08    ; pixels tall
BI_FB_PITCH        equ 0x0C    ; bytes per scanline
BI_FB_BPP          equ 0x10    ; 32, 24, or 16
BI_VBE_MODE        equ 0x14    ; selected VBE mode number
BI_FONT_ADDR       equ 0x18    ; 0x00005000
BI_BOOT_DRIVE      equ 0x1C    ; zero-extended BIOS DL
BI_FW_ADDR         equ 0x20    ; 0x00700000 (ipw2200-bss.fw in RAM)
BI_FW_SIZE         equ 0x24    ; firmware size in bytes
BI_MEM_KB          equ 0x28    ; total usable physical RAM in KB (E820/E801)
BI_PART_LBA        equ 0x2C    ; FAT32 Partition 1 starting LBA
BI_KERN_LZ4_SZ     equ 0x30    ; exact size of /BOOT/KERNEL.LZ4 in KERNEL_CLEAN_COPY
BI_BOOT_SLOT       equ 0x34    ; 0 = primary /BOOT/KERNEL.LZ4, 1 = fallback /BOOT/KERNEL.BAK
