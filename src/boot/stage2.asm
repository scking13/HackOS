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

    ; Kernel overflow: 30 chunks x 16 sectors (240 KB) from LBA 145..624 -> 0x2000:0000..0x5BFFF
    mov bp, 30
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

    ; Firmware: 24 chunks x 16 sectors from LBA 625..1008 -> 0x6000:0000 (192 KB)
    mov bp, 24
    mov word [s2_dap_count], 16
    mov word [s2_dap_off], 0
    mov word [s2_dap_seg], 0x6000
    mov dword [s2_dap_lba_lo], 625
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

    ; Validate firmware header at 0x6000:0000 and record size in BootInfo
    push ds
    mov ax, 0x6000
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
    ; 2b. Detect Total Usable Physical RAM (INT 15h E820 -> E801 -> 64 MB)
    ; ------------------------------------------------------------------------
    call detect_ram_kb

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
    mov si, [mode_ptr_off]
    mov ds, [mode_ptr_seg]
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
; Physical RAM Detection (16-bit Real Mode)
;   Tries INT 15h AX=0xE820 -> INT 15h AX=0xE801 -> 65536 KB fallback
;   Writes total usable RAM in KB to dword [BOOTINFO_ADDR + BI_MEM_KB]
;   Uses scratch buffer 0x6300..0x631F (gap between VBE_MODE_ADDR and BOOTINFO_ADDR)
; ----------------------------------------------------------------------------
detect_ram_kb:
    pushad
    xor eax, eax
    mov [s2_mem_kb], eax
    xor ebx, ebx
    mov si, 64                          ; max 64 E820 entries
.e820_loop:
    mov di, 0x6300
    xor eax, eax
    mov [di + 0], eax
    mov [di + 4], eax
    mov [di + 8], eax
    mov [di + 12], eax
    mov [di + 16], eax
    mov [di + 20], eax
    mov eax, 0x0000E820
    mov ecx, 24
    mov edx, 0x534D4150                 ; 'SMAP'
    int 0x15
    jc .e820_end
    cmp eax, 0x534D4150
    jne .e820_end
    cmp dword [0x6310], 1               ; Type == 1 (usable RAM)?
    jne .e820_next
    mov eax, [0x6308]                   ; length low
    mov edx, [0x630C]                   ; length high
    shrd eax, edx, 10                   ; bytes -> KB
    shr edx, 10
    test edx, edx
    jz .e820_add
    mov eax, 0x003FFFFF                 ; cap 4 GB in KB
.e820_add:
    add [s2_mem_kb], eax
    jnc .e820_next
    mov dword [s2_mem_kb], 0x003FFFFF
.e820_next:
    test ebx, ebx
    jz .e820_end
    dec si
    jnz .e820_loop
.e820_end:
    mov eax, [s2_mem_kb]
    cmp eax, 1024
    jae .ram_done

    ; Fallback: INT 15h AX=0xE801
    xor ax, ax
    xor bx, bx
    xor cx, cx
    xor dx, dx
    mov ax, 0xE801
    int 0x15
    jc .ram_fb
    test ax, ax
    jnz .e801_ok
    test bx, bx
    jnz .e801_ok
    mov ax, cx
    mov bx, dx
.e801_ok:
    movzx eax, ax                       ; KB between 1M..16M
    add eax, 1024                       ; + conventional 1 MB
    movzx ebx, bx                       ; 64 KB blocks above 16M
    shl ebx, 6
    add eax, ebx
    cmp eax, 1024
    jae .ram_store
.ram_fb:
    mov eax, 65536                      ; safe 64 MB fallback
.ram_store:
    mov [s2_mem_kb], eax
.ram_done:
    mov eax, [s2_mem_kb]
    mov [BOOTINFO_ADDR + BI_MEM_KB], eax
    popad
    ret

s2_mem_kb:    dd 0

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
    cld

    ; Copy ipw2200-bss.fw from low RAM (0x00060000) -> page-aligned high RAM (0x00700000)
    mov esi, FW_STAGE_LOW
    mov edi, IWI_FW_DMA
    mov ecx, (196608 / 4)
    rep movsd

    ; Snapshot pristine on-disk kernel payload (304 KB) -> KERNEL_CLEAN_COPY (0x00900000)
    ; (Preserved verbatim for hdd_install.asm before optional HLZ4 decompression!)
    mov esi, KERNEL_LOAD
    mov edi, KERNEL_CLEAN_COPY
    mov ecx, (311296 / 4)
    rep movsd

    ; If compressed with HackOS HLZ4 header ("HLZ4", u32 comp_len, u32 raw_len), decompress
    cmp dword [KERNEL_CLEAN_COPY], "HLZ4"
    jne .launch_k
    lea esi, [KERNEL_CLEAN_COPY + 12]
    mov ebx, [KERNEL_CLEAN_COPY + 4]
    add ebx, esi                        ; src_end
    mov edi, KERNEL_LOAD
.lz4_loop:
    cmp esi, ebx
    jae .launch_k
    movzx edx, byte [esi]               ; token
    inc esi
    ; Literal length = token >> 4
    mov ecx, edx
    shr ecx, 4
    cmp ecx, 15
    jne .lz4_lit_cp
.lz4_lit_ext:
    cmp esi, ebx
    jae .launch_k
    movzx eax, byte [esi]
    inc esi
    add ecx, eax
    cmp al, 255
    je .lz4_lit_ext
.lz4_lit_cp:
    rep movsb
    cmp esi, ebx
    jae .launch_k
    ; Match offset (16-bit LE)
    movzx eax, word [esi]
    add esi, 2
    test eax, eax
    jz .launch_k
    ; Match length = (token & 15) + 4
    mov ecx, edx
    and ecx, 15
    cmp ecx, 15
    jne .lz4_mat_go
.lz4_mat_ext:
    cmp esi, ebx
    jae .launch_k
    push eax
    movzx eax, byte [esi]
    inc esi
    add ecx, eax
    cmp al, 255
    pop eax
    je .lz4_mat_ext
.lz4_mat_go:
    add ecx, 4
    push esi
    mov esi, edi
    sub esi, eax
    rep movsb                           ; byte-by-byte handles overlapping RLE matches!
    pop esi
    jmp .lz4_loop

.launch_k:
    jmp 0x08:KERNEL_LOAD
