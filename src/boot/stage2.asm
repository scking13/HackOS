; ============================================================================
; HackOS Stage 2 - Real Mode Hardware Setup & Protected Mode Switch
; ============================================================================
; Loaded at 0x0000:0x7E00 (8 KB max)
; 1. Saves boot drive into BootInfo
; 2. Copies authentic IBM 8x16 VGA ROM font to 0x00005000 (before VBE switch)
; 3. Enables A20 address line (BIOS -> Fast A20 -> i8042 fallback)
; 4. Queries VESA VBE dynamically (prefers 1024x768x32 for X41 Tablet)
; 5. Sets linear framebuffer video mode
; 6. Loads flat 32-bit GDT, enables CR0.PE, jumps to kernel at 0x00010000
; ============================================================================

[bits 16]
[org 0x7E00]

%include "src/kernel/bootinfo.inc"

stage2_start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7C00
    cld
    sti

    ; Zero BootInfo (256 bytes at 0x6400)
    mov di, BOOTINFO_ADDR
    xor ax, ax
    mov cx, 128
    rep stosw

    ; Store boot drive
    movzx eax, dl
    mov [BOOTINFO_ADDR + BI_BOOT_DRIVE], eax

    mov si, msg_s2
    call s2_print

    ; ------------------------------------------------------------------------
    ; 0. Load kernel overflow (LBA 145..208 -> 0x2000:0000, 32 KB) and
    ;    Intel ipw2200-bss.fw (LBA 209..592 -> 0x3000:0000, 192 KB)
    ;    via INT 13h AH=42h in safe 16-sector chunks
    ; ------------------------------------------------------------------------
    mov ax, [BOOTINFO_ADDR + BI_BOOT_DRIVE]
    mov [s2_boot_drive], al

    ; Check LBA extension support
    mov ah, 0x41
    mov bx, 0x55AA
    mov dl, [s2_boot_drive]
    int 0x13
    jc .skip_extra_load
    cmp bx, 0xAA55
    jne .skip_extra_load

    ; Kernel overflow: 24 chunks x 16 sectors (192 KB) from LBA 145..528 -> 0x2000:0000..0x4E00:0000
    mov bp, 24
    mov word [s2_dap_count], 16
    mov word [s2_dap_off], 0
    mov word [s2_dap_seg], 0x2000
    mov dword [s2_dap_lba_lo], 145
    mov dword [s2_dap_lba_hi], 0
.load_k_ext:
    mov ah, 0x42
    mov dl, [s2_boot_drive]
    mov si, s2_dap
    int 0x13
    jc .skip_extra_load
    add dword [s2_dap_lba_lo], 16
    add word [s2_dap_seg], 0x0200
    dec bp
    jnz .load_k_ext

    ; Firmware: 24 chunks x 16 sectors from LBA 529..912 -> 0x5000:0000 (192 KB)
    mov bp, 24
    mov word [s2_dap_count], 16
    mov word [s2_dap_off], 0
    mov word [s2_dap_seg], 0x5000
    mov dword [s2_dap_lba_lo], 529
    mov dword [s2_dap_lba_hi], 0
.load_fw:
    mov ah, 0x42
    mov dl, [s2_boot_drive]
    mov si, s2_dap
    int 0x13
    jc .skip_extra_load
    add dword [s2_dap_lba_lo], 16
    add word [s2_dap_seg], 0x0200
    dec bp
    jnz .load_fw

    ; Validate firmware header at 0x5000:0000 and record size in BootInfo
    push ds
    mov ax, 0x5000
    mov ds, ax
    cmp byte [2], 3                     ; vermaj >= 3?
    jb .fw_bad
    mov eax, 16
    add eax, [4]                        ; + bootsz
    add eax, [8]                        ; + ucodesz
    add eax, [12]                       ; + mainsz
    pop ds
    cmp eax, 196608
    ja .skip_extra_load
    mov dword [BOOTINFO_ADDR + BI_FW_ADDR], IWI_FW_DMA
    mov [BOOTINFO_ADDR + BI_FW_SIZE], eax
    jmp .skip_extra_load
.fw_bad:
    pop ds
.skip_extra_load:

    ; ------------------------------------------------------------------------
    ; 1. Copy IBM 8x16 VGA ROM font (INT 10h AX=1130h, BH=06h) -> 0x00005000
    ; ------------------------------------------------------------------------
    push es
    mov ax, 0x1130
    mov bh, 0x06            ; ROM 8x16 font
    int 0x10                ; returns pointer in ES:BP
    mov si, bp
    push es
    pop ds                  ; DS:SI = ROM font
    xor ax, ax
    mov es, ax
    mov di, FONT_ADDR       ; ES:DI = 0x0000:0x5000
    mov cx, 2048            ; 4096 bytes / 2
    rep movsw
    xor ax, ax
    mov ds, ax
    pop es

    mov dword [BOOTINFO_ADDR + BI_FONT_ADDR], FONT_ADDR

    ; ------------------------------------------------------------------------
    ; 2. Enable A20 Line
    ; ------------------------------------------------------------------------
    call enable_a20

    ; ------------------------------------------------------------------------
    ; 3. Query VESA VBE & Pick Best Linear Framebuffer Mode
    ; ------------------------------------------------------------------------
    mov si, msg_vbe
    call s2_print

    ; Zero VbeInfoBlock (512 bytes at 0x6000)
    xor ax, ax
    mov es, ax
    mov di, VBE_INFO_ADDR
    mov cx, 256
    rep stosw

    ; Signature 'VBE2' requests VBE 2.0+ extended info
    mov dword [VBE_INFO_ADDR], 0x32454256   ; 'VBE2'

    mov ax, 0x4F00
    mov di, VBE_INFO_ADDR
    int 0x10
    cmp ax, 0x004F
    jne .no_vbe

    ; Verify 'VESA' signature
    cmp dword [VBE_INFO_ADDR], 0x41534556   ; 'VESA'
    jne .no_vbe

    ; Save VBE version word (offset 4)
    mov ax, [VBE_INFO_ADDR + 4]
    mov [vbe_version], ax

    ; Save VideoModePtr (far pointer at offset 0x0E)
    mov ax, [VBE_INFO_ADDR + 0x0E]
    mov [mode_ptr_off], ax
    mov ax, [VBE_INFO_ADDR + 0x10]
    mov [mode_ptr_seg], ax

    mov byte [best_score], 0

.mode_loop:
    ; Read next 16-bit mode number from [mode_ptr_seg:mode_ptr_off]
    push ds
    mov ds, [mode_ptr_seg]
    mov si, [mode_ptr_off]
    mov cx, [si]
    pop ds

    cmp cx, 0xFFFF
    je .modes_done

    add word [mode_ptr_off], 2
    mov [cur_mode], cx

    ; Zero ModeInfoBlock (256 bytes at 0x6200)
    xor ax, ax
    mov es, ax
    mov di, VBE_MODE_ADDR
    mov cx, 128
    rep stosw

    ; Query mode info (INT 10h AX=4F01h)
    mov ax, 0x4F01
    mov cx, [cur_mode]
    mov di, VBE_MODE_ADDR
    int 0x10
    cmp ax, 0x004F
    jne .mode_loop

    ; Require: supported (bit 0) + graphics (bit 4) + LFB (bit 7) => 0x91
    mov ax, [VBE_MODE_ADDR + 0x00]      ; ModeAttributes
    and ax, 0x0091
    cmp ax, 0x0091
    jne .mode_loop

    ; Require MemoryModel == 6 (Direct Color)
    cmp byte [VBE_MODE_ADDR + 0x1B], 6
    jne .mode_loop

    ; Require non-zero PhysBasePtr
    cmp dword [VBE_MODE_ADDR + 0x28], 0
    je .mode_loop

    ; Read width, height, bpp
    movzx eax, word [VBE_MODE_ADDR + 0x12]  ; XResolution
    movzx ebx, word [VBE_MODE_ADDR + 0x14]  ; YResolution
    movzx ecx, byte [VBE_MODE_ADDR + 0x19]  ; BitsPerPixel

    ; Score candidate mode (prefer native 1024x768 for IBM X41 Tablet)
    xor dl, dl
    cmp eax, 1024
    jne .chk_800
    cmp ebx, 768
    jne .mode_loop
    cmp ecx, 32
    jne .chk_1024_24
    mov dl, 6
    jmp .got_score
.chk_1024_24:
    cmp ecx, 24
    jne .chk_1024_16
    mov dl, 5
    jmp .got_score
.chk_1024_16:
    cmp ecx, 16
    jne .mode_loop
    mov dl, 4
    jmp .got_score

.chk_800:
    cmp eax, 800
    jne .chk_640
    cmp ebx, 600
    jne .mode_loop
    cmp ecx, 32
    je .s3
    cmp ecx, 24
    je .s3
    cmp ecx, 16
    je .s1
    jmp .mode_loop

.chk_640:
    cmp eax, 640
    jne .mode_loop
    cmp ebx, 480
    jne .mode_loop
    cmp ecx, 32
    je .s2
    cmp ecx, 24
    je .s2
    cmp ecx, 16
    je .s1
    jmp .mode_loop

.s3:
    mov dl, 3
    jmp .got_score
.s2:
    mov dl, 2
    jmp .got_score
.s1:
    mov dl, 1

.got_score:
    cmp dl, [best_score]
    jbe .mode_loop

    mov [best_score], dl
    mov [BOOTINFO_ADDR + BI_FB_WIDTH], eax
    mov [BOOTINFO_ADDR + BI_FB_HEIGHT], ebx
    mov [BOOTINFO_ADDR + BI_FB_BPP], ecx
    mov eax, [VBE_MODE_ADDR + 0x28]         ; PhysBasePtr
    mov [BOOTINFO_ADDR + BI_FB_ADDR], eax
    movzx eax, word [cur_mode]
    mov [BOOTINFO_ADDR + BI_VBE_MODE], eax

    ; Determine pitch (LinBytesPerScanLine on VBE >= 3.0 if non-zero)
    movzx eax, word [VBE_MODE_ADDR + 0x10]  ; BytesPerScanLine
    cmp word [vbe_version], 0x0300
    jb .save_pitch
    movzx ebx, word [VBE_MODE_ADDR + 0x32]  ; LinBytesPerScanLine (offset 50)
    test ebx, ebx
    jz .save_pitch
    mov eax, ebx
.save_pitch:
    mov [BOOTINFO_ADDR + BI_FB_PITCH], eax
    jmp .mode_loop

.modes_done:
    cmp byte [best_score], 0
    je .no_vbe

    ; Switch to selected VBE mode with LFB bit (bit 14 = 0x4000)
    mov ax, 0x4F02
    mov bx, [BOOTINFO_ADDR + BI_VBE_MODE]
    or bx, 0x4000
    int 0x10
    cmp ax, 0x004F
    jne .no_vbe

    ; ------------------------------------------------------------------------
    ; 4. Switch to 32-bit Protected Mode
    ; ------------------------------------------------------------------------
    cli
    lgdt [gdt_desc]
    mov eax, cr0
    or eax, 1
    mov cr0, eax
    jmp 0x08:pm_start

.no_vbe:
    mov si, msg_novbe
    call s2_print
    cli
.hang:
    hlt
    jmp .hang

; ----------------------------------------------------------------------------
; A20 Line Enable & Verification
; ----------------------------------------------------------------------------
enable_a20:
    call check_a20
    test ax, ax
    jnz .done

    ; Method 1: BIOS INT 15h AX=2401h
    mov ax, 0x2401
    int 0x15
    call check_a20
    test ax, ax
    jnz .done

    ; Method 2: Fast A20 via System Control Port A (0x92)
    ; IMPORTANT: never set bit 0 (fast reset!)
    in al, 0x92
    test al, 2
    jnz .try_kbd
    or al, 2
    and al, 0xFE
    out 0x92, al
    call check_a20
    test ax, ax
    jnz .done

.try_kbd:
    ; Method 3: i8042 keyboard controller output port
    call a20_wait_write
    mov al, 0xAD            ; disable keyboard
    out 0x64, al
    call a20_wait_write
    mov al, 0xD0            ; read output port
    out 0x64, al
    call a20_wait_read
    in al, 0x60
    push ax
    call a20_wait_write
    mov al, 0xD1            ; write output port
    out 0x64, al
    call a20_wait_write
    pop ax
    or al, 2                ; set A20 bit
    out 0x60, al
    call a20_wait_write
    mov al, 0xAE            ; re-enable keyboard
    out 0x64, al
    call a20_wait_write
.done:
    ret

check_a20:
    pushf
    push ds
    push es
    push di
    push si
    cli

    xor ax, ax
    mov es, ax
    mov di, 0x0500
    mov ax, 0xFFFF
    mov ds, ax
    mov si, 0x0510          ; 0xFFFF:0x0510 == 0x100500 (wraps to 0x00500 if A20 off)

    mov al, [es:di]
    push ax
    mov al, [ds:si]
    push ax

    mov byte [es:di], 0x00
    mov byte [ds:si], 0xFF
    cmp byte [es:di], 0xFF

    pop ax
    mov [ds:si], al
    pop ax
    mov [es:di], al

    mov ax, 0               ; AX=0 means A20 disabled (wrapped)
    je .ret
    mov ax, 1               ; AX=1 means A20 enabled
.ret:
    pop si
    pop di
    pop es
    pop ds
    popf
    ret

a20_wait_write:
    mov cx, 0xFFFF
.w:
    in al, 0x64
    test al, 2
    jz .ok
    loop .w
.ok:
    ret

a20_wait_read:
    mov cx, 0xFFFF
.r:
    in al, 0x64
    test al, 1
    jnz .ok
    loop .r
.ok:
    ret

; ----------------------------------------------------------------------------
; BIOS teletype print
; ----------------------------------------------------------------------------
s2_print:
    pusha
    mov ah, 0x0E
    xor bx, bx
.l:
    lodsb
    test al, al
    jz .d
    int 0x10
    jmp .l
.d:
    popa
    ret

; ----------------------------------------------------------------------------
; Flat 32-bit GDT
; ----------------------------------------------------------------------------
align 8
gdt_start:
    dq 0x0000000000000000   ; 0x00: Null descriptor
    dq 0x00CF9A000000FFFF   ; 0x08: 32-bit Code (base 0, limit 4GB, ring 0)
    dq 0x00CF92000000FFFF   ; 0x10: 32-bit Data (base 0, limit 4GB, ring 0)
gdt_end:

gdt_desc:
    dw gdt_end - gdt_start - 1
    dd gdt_start

; Data
msg_s2:       db "Stage 2...", 13, 10, 0
msg_vbe:      db "Setting VBE...", 13, 10, 0
msg_novbe:    db "No VBE mode!", 13, 10, 0

vbe_version:  dw 0
mode_ptr_off: dw 0
mode_ptr_seg: dw 0
cur_mode:     dw 0
best_score:   db 0

s2_boot_drive: db 0
align 4
s2_dap:
    db 0x10
    db 0x00
s2_dap_count:  dw 0
s2_dap_off:    dw 0
s2_dap_seg:    dw 0
s2_dap_lba_lo: dd 0
s2_dap_lba_hi: dd 0

; ----------------------------------------------------------------------------
; 32-bit Protected Mode Trampoline
; ----------------------------------------------------------------------------
[bits 32]
pm_start:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov esp, KERNEL_STACK

    ; Copy ipw2200-bss.fw from low RAM (0x00030000) -> page-aligned high RAM (0x00700000)
    mov esi, FW_STAGE_LOW
    mov edi, IWI_FW_DMA
    mov ecx, (196608 / 4)
    rep movsd

    jmp 0x08:KERNEL_LOAD
