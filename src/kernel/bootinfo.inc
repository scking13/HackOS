; ============================================================================
; HackOS - Shared Boot & Memory Contract (v0.6 "256KB + ATA + HackFS")
; ============================================================================
; Disk Layout (build\hackos.img, 1,474,560 bytes = 2,880 sectors):
;   LBA 0        (512 B)    Stage 1 MBR (loads LBA 1..16 and LBA 17..144)
;   LBA 1..16    (8 KB)     Stage 2 Loader (loads LBA 145..528 and 529..912)
;   LBA 17..528  (256 KB)   32-bit Protected Mode Kernel (max 262,144 bytes)
;   LBA 529..912 (192 KB)   Intel ipw2200-bss.fw v3.0 firmware image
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
;   0x00010000 - 0x0004FFFF  (256 KB) 32-bit Protected Mode Kernel
;   0x00050000 - 0x0007FFFF  (192 KB) Stage 2 temporary firmware load buffer
;   0x00100000 - 0x001F0000           32-bit Kernel Stack (ESP=0x001F0000)
;   0x00200000 - 0x005FFFFF  (4 MB)   32-bit ARGB Software Backbuffer
;   0x00600000 - 0x0060FFFF  (64 KB)  Paintbrush 1-byte/pixel canvas buffer
;   0x00610000 - 0x00613FFF  (16 KB)  Calendar events (64 x 64-byte slots)
;   0x00614000 - 0x00614FFF  (4 KB)   PCI device table (32 x 32-byte entries)
;   0x00620000 - 0x0062FFFF  (64 KB)  e1000 RX/TX rings & packet DMA buffers
;   0x00630000 - 0x00633FFF  (16 KB)  Terminal scrollback buffer
;   0x00640000 - 0x0064FFFF  (64 KB)  Streaming TCP RX buffer
;   0x00660000 - 0x0066FFFF  (64 KB)  iwi2915 CMD + TX0..TX3 descriptor rings
;   0x00680000 - 0x0069FFFF  (128 KB) iwi2915 TX data buffers (64 x 2048 B)
;   0x006A0000 - 0x006BFFFF  (128 KB) iwi2915 RX data buffers (32 x 4096 B)
;   0x00700000 - 0x0073FFFF  (256 KB) Intel ipw2200-bss.fw contiguous copy
;   0x00740000 - 0x0077FFFF  (256 KB) iwi2915 firmware DMA staging buffer
;   0x00780000 - 0x00780FFF  (4 KB)   HackFS directory cache (64 x 64 B)
;   0x00781000 - 0x00781FFF  (4 KB)   HackFS superblock cache
;   0x00782000 - 0x00791FFF  (64 KB)  HackFS file read/write scratch buffer
;   0x007E0000 - 0x007E7FFF  (32 KB)  TLS 1.3 handshake transcript buffer
;   0x007E8000 - 0x007EDFFF  (24 KB)  TLS 1.3 raw record buffer
;   0x007EE000 - 0x007F5FFF  (32 KB)  TLS 1.3 handshake reassembly buffer
;   0x007F6000 - 0x007FBFFF  (24 KB)  TLS 1.3 decrypted plaintext buffer
;   0x007FC000 - 0x007FFFFF  (16 KB)  TLS 1.3 encrypted record staging
;   0x00800000 - 0x0083FFFF  (256 KB) Raw HTTP/HTTPS response buffer
;   0x00840000 - 0x0087FFFF  (256 KB) Decoded HTML body / edit buffer
;   0x00880000 - 0x0089FFFF  (128 KB) Gemini AI chat transcript & JSON buffer
;   0x00900000 - 0x0093FFFF  (256 KB) Pristine kernel snapshot for HDD installer
;   0x00980000 - 0x009BFFFF  (256 KB) Raw HTTP/HTTPS inline image download buffer
;   0x009C0000 - 0x009FFFFF  (256 KB) De-chunked inline image file buffer
;   0x00A00000 - 0x00A3FFFF  (256 KB) GIF LZW / PNG inflate & scanline workspace
;   0x00A40000 - 0x00C3FFFF  (2 MB)   8-slot decoded ARGB image cache (8 x 256 KB)
; ============================================================================

FONT_ADDR       equ 0x00005000
VBE_INFO_ADDR   equ 0x00006000
VBE_MODE_ADDR   equ 0x00006200
BOOTINFO_ADDR   equ 0x00006400
KERNEL_LOAD     equ 0x00010000
FW_STAGE_LOW    equ 0x00050000
KERNEL_STACK    equ 0x001F0000
BACKBUF_ADDR    equ 0x00200000
PAINT_BUF_ADDR  equ 0x00600000
CAL_EVENTS_ADDR equ 0x00610000
PCI_TABLE_ADDR  equ 0x00614000
NET_DMA_ADDR    equ 0x00620000
NET_TX_BUF      equ 0x0062D000
NET_RX_BUF      equ 0x0062D800
TERM_BUF_ADDR   equ 0x00630000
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

TLS_TRANSCRIPT  equ 0x007E0000
TLS_REC_BUF     equ 0x007E8000
TLS_HS_BUF      equ 0x007EE000
TLS_DEC_BUF     equ 0x007F6000
TLS_ENC_BUF     equ 0x007FC000

HTML_BUF_ADDR   equ 0x00800000
HTML_BODY_BUF   equ 0x00840000
GEMINI_BUF_ADDR equ 0x00880000
KERNEL_CLEAN_COPY equ 0x00900000

IMG_RAW_BUF     equ 0x00980000
IMG_BODY_BUF    equ 0x009C0000
IMG_WORK_BUF    equ 0x00A00000
IMG_CACHE_PIXELS equ 0x00A40000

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
