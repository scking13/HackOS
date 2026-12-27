; ============================================================================
; HackOS Kernel - ATA/IDE PIO LBA28 Disk Driver (v0.6)
; ============================================================================
; Supports IBM ThinkPad X41 Tablet internal ICH6-M PATA HDD (0x1F0/0x3F6)
; and QEMU primary/secondary IDE drives.
; Safe floating-bus (0xFF), ATAPI, and bounded BSY/DRQ polling guards.
; ============================================================================

ATA_CMD_READ_PIO    equ 0x20
ATA_CMD_WRITE_PIO   equ 0x30
ATA_CMD_CACHE_FLUSH equ 0xE7
ATA_CMD_IDENTIFY    equ 0xEC

ATA_SR_ERR          equ 0x01
ATA_SR_DRQ          equ 0x08
ATA_SR_DF           equ 0x20
ATA_SR_DRDY         equ 0x40
ATA_SR_BSY          equ 0x80

ata_init:
    pushad
    mov byte [ata_present], 0
    mov word [ata_base], 0
    mov word [ata_ctrl], 0
    mov byte [ata_id_sel], 0
    mov byte [ata_lba_sel], 0
    mov dword [ata_sectors], 0
    mov dword [ata_size_mb], 0
    mov esi, str_ata_none
    mov edi, ata_model_str
    call copy_z_adv
    mov byte [edi], 0

    ; Probe all 3 standard slots: Primary Master, Primary Slave, Secondary Master
    mov byte [ata_drive_count], 0
    mov eax, 0x01F0
    mov ebx, 0x03F6
    mov cl, 0xA0                        ; IDENTIFY drive select
    mov ch, 0xE0                        ; LBA28 drive select
    call ata_try_drive
    jnc .p1
    call ata_record_drive
.p1:
    mov eax, 0x01F0
    mov ebx, 0x03F6
    mov cl, 0xB0
    mov ch, 0xF0
    call ata_try_drive
    jnc .p2
    call ata_record_drive
.p2:
    mov eax, 0x0170
    mov ebx, 0x0376
    mov cl, 0xA0
    mov ch, 0xE0
    call ata_try_drive
    jnc .sel0
    call ata_record_drive

.sel0:
    cmp byte [ata_drive_count], 0
    je .done
    xor eax, eax
    call ata_select_drive

.done:
    popad
    ret

ATA_DRV_SZ          equ 56
ata_record_drive:
    pushad
    movzx eax, byte [ata_drive_count]
    cmp eax, 3
    jae .done
    imul edi, eax, ATA_DRV_SZ
    add edi, ata_drive_table
    mov ax, [ata_base]
    mov [edi + 0], ax
    mov ax, [ata_ctrl]
    mov [edi + 2], ax
    mov al, [ata_id_sel]
    mov [edi + 4], al
    mov al, [ata_lba_sel]
    mov [edi + 5], al
    mov eax, [ata_sectors]
    mov [edi + 8], eax
    mov eax, [ata_size_mb]
    mov [edi + 12], eax
    mov esi, ata_model_str
    add edi, 16
    mov ecx, 39
.cm:
    lodsb
    test al, al
    jz .cmd
    mov [edi], al
    inc edi
    dec ecx
    jnz .cm
.cmd:
    mov byte [edi], 0
    inc byte [ata_drive_count]
.done:
    popad
    ret

ata_select_drive:
    pushad
    movzx ebx, byte [ata_drive_count]
    cmp eax, ebx
    jae .fail
    imul esi, eax, ATA_DRV_SZ
    add esi, ata_drive_table
    mov ax, [esi + 0]
    mov [ata_base], ax
    mov ax, [esi + 2]
    mov [ata_ctrl], ax
    mov al, [esi + 4]
    mov [ata_id_sel], al
    mov al, [esi + 5]
    mov [ata_lba_sel], al
    mov eax, [esi + 8]
    mov [ata_sectors], eax
    mov eax, [esi + 12]
    mov [ata_size_mb], eax
    add esi, 16
    mov edi, ata_model_str
    mov ecx, 40
    rep movsb
    mov byte [ata_present], 1
    ; Suppress unused IRQ14/15 during PIO polling (nIEN = bit 1)
    mov dx, [ata_ctrl]
    mov al, 0x02
    out dx, al
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; Try IDENTIFY on (EAX=base, EBX=ctrl, CL=id_sel, CH=lba_sel) -> CF=1 if ATA HDD
ata_try_drive:
    pushad
    mov [ata_try_base], ax
    mov [ata_try_ctrl], bx
    mov [ata_try_id], cl
    mov [ata_try_lba], ch

    ; Floating-bus check
    mov dx, ax
    add dx, 7                           ; status
    in al, dx
    cmp al, 0xFF
    je .fail

    ; Select drive, suppress IRQ (nIEN=0x02) & wait 400ns (4 alt-status reads)
    mov dx, [ata_try_ctrl]
    mov al, 0x02
    out dx, al
    mov dx, [ata_try_base]
    add dx, 6
    mov al, [ata_try_id]
    out dx, al
    call ata_io_delay_try

    ; Zero sector count & LBA registers
    mov dx, [ata_try_base]
    add dx, 2
    xor al, al
    out dx, al                          ; seccount
    inc dx
    out dx, al                          ; lba_lo
    inc dx
    out dx, al                          ; lba_mid
    inc dx
    out dx, al                          ; lba_hi

    ; Send IDENTIFY DEVICE (0xEC)
    mov dx, [ata_try_base]
    add dx, 7
    mov al, ATA_CMD_IDENTIFY
    out dx, al
    call ata_io_delay_try

    ; Status == 0 means no drive
    mov dx, [ata_try_base]
    add dx, 7
    in al, dx
    test al, al
    jz .fail
    cmp al, 0xFF
    je .fail

    ; Wait for BSY to clear (bounded)
    mov ecx, 200000
.w_bsy:
    in al, dx
    test al, ATA_SR_BSY
    jz .bsy_clr
    dec ecx
    jnz .w_bsy
    jmp .fail

.bsy_clr:
    ; Check LBA_MID / LBA_HI == 0 (reject ATAPI / SATA packet devices)
    mov dx, [ata_try_base]
    add dx, 4
    in al, dx
    test al, al
    jnz .fail
    inc dx
    in al, dx
    test al, al
    jnz .fail

    ; Wait for DRQ or ERR (bounded)
    mov dx, [ata_try_base]
    add dx, 7
    mov ecx, 200000
.w_drq:
    in al, dx
    test al, ATA_SR_ERR | ATA_SR_DF
    jnz .fail
    test al, ATA_SR_DRQ
    jnz .got_drq
    dec ecx
    jnz .w_drq
    jmp .fail

.got_drq:
    ; Read 256 words into ata_id_buf
    mov dx, [ata_try_base]
    mov edi, ata_id_buf
    mov ecx, 256
.rd_id:
    in ax, dx
    mov [edi], ax
    add edi, 2
    dec ecx
    jnz .rd_id

    ; Check LBA28 total addressable sectors (words 60..61 = byte offset 120)
    mov eax, [ata_id_buf + 120]
    test eax, eax
    jz .fail
    mov [ata_sectors], eax
    shr eax, 11                         ; / 2048 -> MB
    mov [ata_size_mb], eax

    ; Extract 40-char byte-swapped model string (words 27..46 = offset 54)
    mov esi, ata_id_buf + 54
    mov edi, ata_model_str
    mov ecx, 20
.md_l:
    lodsw
    xchg al, ah
    mov [edi + 0], al
    mov [edi + 1], ah
    add edi, 2
    dec ecx
    jnz .md_l
    mov byte [edi], 0
    ; Trim trailing spaces
    dec edi
.trim:
    cmp edi, ata_model_str
    jb .trim_d
    cmp byte [edi], ' '
    jne .trim_d
    mov byte [edi], 0
    dec edi
    jmp .trim
.trim_d:
    ; Save active drive geometry
    mov ax, [ata_try_base]
    mov [ata_base], ax
    mov ax, [ata_try_ctrl]
    mov [ata_ctrl], ax
    mov al, [ata_try_id]
    mov [ata_id_sel], al
    mov al, [ata_try_lba]
    mov [ata_lba_sel], al
    mov byte [ata_present], 1

    popad
    stc
    ret

.fail:
    popad
    clc
    ret

ata_io_delay_try:
    push eax
    push edx
    mov dx, [ata_try_ctrl]
    in al, dx
    in al, dx
    in al, dx
    in al, dx
    pop edx
    pop eax
    ret

ata_io_delay:
    push eax
    push edx
    mov dx, [ata_ctrl]
    in al, dx
    in al, dx
    in al, dx
    in al, dx
    pop edx
    pop eax
    ret

; Wait for !BSY and DRQ (returns CF=1 on ready, CF=0 on error/timeout)
ata_wait_drq:
    push eax
    push ecx
    push edx
    mov dx, [ata_base]
    add dx, 7
    mov ecx, 400000
.l:
    in al, dx
    test al, ATA_SR_BSY
    jnz .nx
    test al, ATA_SR_ERR | ATA_SR_DF
    jnz .err
    test al, ATA_SR_DRQ
    jnz .ok
.nx:
    dec ecx
    jnz .l
.err:
    pop edx
    pop ecx
    pop eax
    clc
    ret
.ok:
    pop edx
    pop ecx
    pop eax
    stc
    ret

; Wait for !BSY (returns CF=1 on ok, CF=0 on timeout)
ata_wait_bsy:
    push eax
    push ecx
    push edx
    mov dx, [ata_base]
    add dx, 7
    mov ecx, 400000
.l:
    in al, dx
    test al, ATA_SR_BSY
    jz .ok
    dec ecx
    jnz .l
    pop edx
    pop ecx
    pop eax
    clc
    ret
.ok:
    pop edx
    pop ecx
    pop eax
    stc
    ret

; ----------------------------------------------------------------------------
; ata_read_sectors: reads ECX sectors starting at LBA28 EAX -> EDI
; Output: CF=1 on success, CF=0 on error/no drive
; ----------------------------------------------------------------------------
ata_read_sectors:
    pushad
    cmp byte [ata_present], 1
    jne .fail
    test ecx, ecx
    jz .ok

.sec_loop:
    push eax
    push ecx
    call ata_wait_bsy
    jnc .pop_fail

    ; Program drive/head + LBA28 high nibble
    mov dx, [ata_base]
    add dx, 6
    mov ebx, eax
    shr ebx, 24
    and bl, 0x0F
    or bl, [ata_lba_sel]
    mov al, bl
    out dx, al
    call ata_io_delay

    pop ecx
    pop eax
    push eax
    push ecx

    ; Sector count = 1, LBA bits 0..23
    mov dx, [ata_base]
    add dx, 2
    mov al, 1
    out dx, al
    inc dx
    mov al, [esp + 4]                   ; LBA 0..7
    out dx, al
    inc dx
    mov al, [esp + 5]                   ; LBA 8..15
    out dx, al
    inc dx
    mov al, [esp + 6]                   ; LBA 16..23
    out dx, al

    ; Issue READ SECTORS PIO (0x20)
    mov dx, [ata_base]
    add dx, 7
    mov al, ATA_CMD_READ_PIO
    out dx, al
    call ata_io_delay

    call ata_wait_drq
    jnc .pop_fail

    ; Read 256 words (512 bytes)
    mov dx, [ata_base]
    mov ecx, 256
.rd_w:
    in ax, dx
    mov [edi], ax
    add edi, 2
    dec ecx
    jnz .rd_w

    pop ecx
    pop eax
    inc eax
    dec ecx
    jnz .sec_loop

.ok:
    popad
    stc
    ret

.pop_fail:
    pop ecx
    pop eax
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; ata_write_sectors: writes ECX sectors from ESI -> LBA28 EAX
; Flushes drive cache after completing writes. Output: CF=1 on success.
; ----------------------------------------------------------------------------
ata_write_sectors:
    pushad
    cmp byte [ata_present], 1
    jne .fail
    test ecx, ecx
    jz .ok

.sec_loop:
    push eax
    push ecx
    call ata_wait_bsy
    jnc .pop_fail

    ; Program drive/head + LBA28 high nibble
    mov dx, [ata_base]
    add dx, 6
    mov ebx, eax
    shr ebx, 24
    and bl, 0x0F
    or bl, [ata_lba_sel]
    mov al, bl
    out dx, al
    call ata_io_delay

    ; Sector count = 1, LBA bits 0..23
    mov dx, [ata_base]
    add dx, 2
    mov al, 1
    out dx, al
    inc dx
    mov al, [esp + 4]                   ; LBA 0..7
    out dx, al
    inc dx
    mov al, [esp + 5]                   ; LBA 8..15
    out dx, al
    inc dx
    mov al, [esp + 6]                   ; LBA 16..23
    out dx, al

    ; Issue WRITE SECTORS PIO (0x30)
    mov dx, [ata_base]
    add dx, 7
    mov al, ATA_CMD_WRITE_PIO
    out dx, al
    call ata_io_delay

    call ata_wait_drq
    jnc .pop_fail

    ; Write 256 words (512 bytes)
    mov dx, [ata_base]
    mov ecx, 256
.wr_w:
    mov ax, [esi]
    out dx, ax
    add esi, 2
    dec ecx
    jnz .wr_w

    pop ecx
    pop eax
    inc eax
    dec ecx
    jnz .sec_loop

    ; Flush write cache (0xE7)
    call ata_wait_bsy
    jnc .fail
    mov dx, [ata_base]
    add dx, 7
    mov al, ATA_CMD_CACHE_FLUSH
    out dx, al
    call ata_wait_bsy
    jnc .fail
    mov dx, [ata_base]
    add dx, 7
    in al, dx
    test al, ATA_SR_ERR | ATA_SR_DF
    jnz .fail

.ok:
    popad
    stc
    ret

.pop_fail:
    pop ecx
    pop eax
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; ATA State
; ----------------------------------------------------------------------------
ata_present:    db 0
ata_drive_count: db 0
ata_drive_table: times (3 * 56) db 0
ata_id_sel:     db 0
ata_lba_sel:    db 0
ata_base:       dw 0
ata_ctrl:       dw 0
ata_sectors:    dd 0
ata_size_mb:    dd 0
ata_try_base:   dw 0
ata_try_ctrl:   dw 0
ata_try_id:     db 0
ata_try_lba:    db 0
ata_model_str:  times 44 db 0
str_ata_none:   db "No ATA HDD detected", 0
