; ============================================================================
; HackOS Stage 1 - 512-byte MBR Bootloader (16-bit Real Mode, FAT32 Boot)
; ============================================================================
; - Canonicalizes CS:IP, sets up a clean stack below 0x7C00
; - Loads Stage 2 (32 sectors = 16 KB @ LBA 1..32 -> 0x0000:0x7E00) in two
;   16-sector chunks so ThinkPad BIOS transfer limits are respected
; - Stage 2 mounts Partition 1 (FAT32) and loads /BOOT/KERNEL.LZ4 & IPW2200.FW
; - Uses INT 13h AH=42h LBA read with CHS fallback (18 SPT, 2 heads)
; - Includes active FAT32 LBA (0x0C) MBR partition entry at LBA 2048
; ============================================================================

[bits 16]
[org 0x7C00]

STAGE2_SEG      equ 0x0000
STAGE2_OFF      equ 0x7E00
STAGE2_LBA      equ 1
STAGE2_CHUNKS   equ 2       ; 2 * 16 = 32 sectors = 16 KB
CHUNK_SECTORS   equ 16

start:
    cli
    jmp 0x0000:.canon
.canon:
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7C00
    cld
    mov [boot_drive], dl
    sti

    mov si, msg_mbr
    call print_str

    ; Check for INT 13h LBA extensions (AH=41h, BX=0x55AA)
    mov ah, 0x41
    mov bx, 0x55AA
    mov dl, [boot_drive]
    int 0x13
    jc .no_lba
    cmp bx, 0xAA55
    jne .no_lba
    test cx, 1
    jz .no_lba
    mov byte [use_lba], 1
.no_lba:

    ; Load Stage 2: 2 chunks of 16 sectors -> 0x0000:0x7E00 .. 0x0000:0xBDFF
    mov bp, STAGE2_CHUNKS
    mov word [dap_count], CHUNK_SECTORS
    mov word [dap_off], STAGE2_OFF
    mov word [dap_seg], STAGE2_SEG
    mov dword [dap_lba_lo], STAGE2_LBA
    mov dword [dap_lba_hi], 0
.load_s2:
    call read_sectors
    add dword [dap_lba_lo], CHUNK_SECTORS
    add word [dap_off], 0x2000          ; 16 * 512 = 8192 = 0x2000 bytes
    dec bp
    jnz .load_s2

    ; Jump to Stage 2 with boot drive in DL
    mov dl, [boot_drive]
    jmp 0x0000:0x7E00

; ----------------------------------------------------------------------------
; read_sectors: reads [dap_count] sectors from [dap_lba_lo] to [dap_seg:dap_off]
; ----------------------------------------------------------------------------
read_sectors:
    pusha
    mov byte [retries], 3
.retry:
    cmp byte [use_lba], 1
    jne .chs

    mov ah, 0x42
    mov dl, [boot_drive]
    mov si, dap
    int 0x13
    jnc .ok
    jmp .fail_try

.chs:
    mov ax, [dap_lba_lo]
    mov bx, 18
    xor dx, dx
    div bx
    mov cl, dl
    inc cl
    xor dx, dx
    mov bx, 2
    div bx
    mov ch, al
    mov dh, dl
    mov ah, 0x02
    mov al, [dap_count]
    mov dl, [boot_drive]
    push es
    mov bx, [dap_seg]
    mov es, bx
    mov bx, [dap_off]
    int 0x13
    pop es
    jnc .ok

.fail_try:
    mov [last_err], ah
    xor ax, ax
    mov dl, [boot_drive]
    int 0x13
    dec byte [retries]
    jnz .retry

    mov si, msg_err
    call print_str
    mov al, [last_err]
    call print_hex8
    cli
.halt:
    hlt
    jmp .halt

.ok:
    popa
    ret

print_str:
    pusha
    mov ah, 0x0E
    mov bh, 0x00
.loop:
    lodsb
    test al, al
    jz .done
    int 0x10
    jmp .loop
.done:
    popa
    ret

print_hex8:
    push ax
    shr al, 4
    call .nibble
    pop ax
    and al, 0x0F
.nibble:
    cmp al, 10
    jb .digit
    add al, 'A' - 10
    jmp .emit
.digit:
    add al, '0'
.emit:
    mov ah, 0x0E
    xor bx, bx
    int 0x10
    ret

msg_mbr:    db "HackOS MBR...", 13, 10, 0
msg_err:    db "Disk err 0x", 0
boot_drive: db 0
use_lba:    db 0
retries:    db 0
last_err:   db 0

align 4
dap:
    db 0x10
    db 0x00
dap_count:  dw 0
dap_off:    dw 0
dap_seg:    dw 0
dap_lba_lo: dd 0
dap_lba_hi: dd 0

; Pad up to MBR partition table at offset 446 (0x1BE)
times 446 - ($ - $$) db 0

; Partition 1: Active FAT32 LBA (0x0C) starting at LBA 2048
; (SectorCount is patched dynamically by build.ps1 and hdd_install.asm)
db 0x80                     ; bootable / active
db 0x20, 0x21, 0x00         ; start CHS (approx LBA 2048)
db 0x0C                     ; partition type (FAT32 LBA)
db 0xFE, 0xFF, 0xFF         ; end CHS (LBA)
dd 2048                     ; starting LBA
dd 71680                    ; default sector count (35 MB)

; Partitions 2-4: empty
times 48 db 0

; Boot signature
dw 0xAA55
