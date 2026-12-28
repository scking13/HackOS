; ============================================================================
; HackOS Kernel - ATA/IDE PIO LBA28 Disk Driver (v0.6)
; ============================================================================
; Supports IBM ThinkPad X41 Tablet internal ICH6-M PATA HDD (0x1F0/0x3F6)
; and QEMU primary/secondary IDE drives.
; Safe floating-bus (0xFF), ATAPI, and bounded BSY/DRQ polling guards.
; ============================================================================

ATA_CMD_READ_PIO    equ 0x20
ATA_CMD_WRITE_PIO   equ 0x30
ATA_CMD_READ_EXT    equ 0x24
ATA_CMD_WRITE_EXT   equ 0x34
ATA_CMD_READ_DMA    equ 0xC8
ATA_CMD_WRITE_DMA   equ 0xCA
ATA_CMD_READ_DMA_EX equ 0x25
ATA_CMD_WRITE_DMA_EX equ 0x35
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
    call ata_dma_init

.done:
    popad
    ret

; ata_dma_init: discovers PCI IDE Bus Master BAR4 (class=0x01, subclass=0x01)
ata_dma_init:
    pushad
    mov word [ata_bm_base], 0
    mov byte [ata_dma_active], 0
    mov ecx, [pci_count]
    test ecx, ecx
    jz .done
    mov esi, PCI_TABLE_ADDR
.pl:
    cmp byte [esi + PE_CLASS], 0x01
    jne .nx
    cmp byte [esi + PE_SUBCLASS], 0x01
    jne .nx
    ; Read PCI BAR4 (offset 0x20)
    mov bl, [esi + PE_BUS]
    mov bh, [esi + PE_SLOT]
    push ecx
    mov cl, [esi + PE_FUNC]
    mov ch, 0x20
    call pci_read_dword
    pop ecx
    test al, 1                          ; I/O space BAR?
    jz .nx
    and eax, 0xFFFC
    test ax, ax
    jz .nx
    push eax
    push ecx
    mov bl, [esi + PE_BUS]
    mov bh, [esi + PE_SLOT]
    mov cl, [esi + PE_FUNC]
    call pci_enable_io_mem_bm
    pop ecx
    pop eax
    ; Secondary channel uses BAR4 + 8
    cmp word [ata_base], 0x0170
    jne .bm_ok
    add ax, 8
.bm_ok:
    mov [ata_bm_base], ax
    cmp byte [ata_dma_cap], 1
    jne .done
    mov byte [ata_dma_active], 1
    jmp .done
.nx:
    add esi, PCI_ENTRY_SZ
    dec ecx
    jnz .pl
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

    ; Check LBA48 support (word 83 bit 10 = byte offset 166)
    mov byte [ata_lba48_active], 0
    test word [ata_id_buf + 166], 0x0400
    jz .no_lba48
    mov eax, [ata_id_buf + 200]         ; words 100..101 (low 32 bits)
    mov edx, [ata_id_buf + 204]         ; words 102..103 (high 32 bits)
    test edx, edx
    jz .l48_ok
    mov eax, 0xFFFFFFFF                 ; clamp >2 TB to 32-bit sector count
.l48_ok:
    test eax, eax
    jz .no_lba48
    mov [ata_sectors], eax
    mov byte [ata_lba48_active], 1
.no_lba48:
    ; Check DMA support (word 49 bit 8 = byte offset 98)
    mov byte [ata_dma_cap], 0
    test word [ata_id_buf + 98], 0x0100
    jz .no_dma_cap
    mov byte [ata_dma_cap], 1
.no_dma_cap:
    mov eax, [ata_sectors]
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
; ata_rw_dma: PCI Bus Master DMA chunked transfer (<= 128 sectors / 64 KB)
;   EAX = LBA, ECX = count (1..128), ESI/EDI = caller buf, DL = 0 read / 1 write
;   Output: CF=1 ok, CF=0 fallback to PIO
; ----------------------------------------------------------------------------
ata_rw_dma:
    pushad
    cmp byte [ata_dma_active], 1
    jne .fail
    cmp word [ata_bm_base], 0
    je .fail
    test ecx, ecx
    jz .ok
    cmp ecx, 128
    ja .fail

    mov [adma_lba], eax
    mov [adma_cnt], ecx
    mov [adma_buf], edi
    mov [adma_dir], dl
    test dl, dl
    jz .no_cp_in
    ; Write: copy caller ESI -> ATA_DMA_BUF (64 KB aligned physical)
    push ecx
    push esi
    mov edi, ATA_DMA_BUF
    shl ecx, 7                          ; dwords = sectors * 128
    rep movsd
    pop esi
    pop ecx
.no_cp_in:
    ; Build 1-entry PRDT at ATA_DMA_PRDT (phys=ATA_DMA_BUF, bytes, EOT=0x8000)
    mov dword [ATA_DMA_PRDT + 0], ATA_DMA_BUF
    mov eax, [adma_cnt]
    shl eax, 9                          ; bytes = sectors * 512 (0x10000 -> 0)
    cmp eax, 0x10000
    jne .sz_ok
    xor eax, eax
.sz_ok:
    mov word [ATA_DMA_PRDT + 4], ax
    mov word [ATA_DMA_PRDT + 6], 0x8000

    ; Stop Bus Master, clear Interrupt/Error flags (0x06), load PRDT
    mov dx, [ata_bm_base]
    xor al, al
    out dx, al                          ; BM Command = stop
    add dx, 2
    mov al, 0x06                        ; clear IRQ + ERR
    out dx, al
    add dx, 2
    mov eax, ATA_DMA_PRDT
    out dx, eax                         ; BM PRDT addr

    ; Set direction (bit 3 = 1 for read-into-RAM, 0 for write-to-disk)
    mov dx, [ata_bm_base]
    mov al, 0x08
    cmp byte [adma_dir], 1
    jne .dir_ok
    xor al, al
.dir_ok:
    out dx, al

    ; Wait for drive not busy
    call ata_wait_bsy
    jnc .fail

    ; Program ATA registers (LBA48 or LBA28)
    mov eax, [adma_lba]
    mov ecx, [adma_cnt]
    cmp byte [ata_lba48_active], 1
    jne .prog28

    mov dx, [ata_base]
    add dx, 6
    mov al, [ata_lba_sel]
    and al, 0xF0                        ; LBA mode, top 4 bits unused
    out dx, al
    call ata_io_delay
    ; High bytes first (count_hi=0, lba 24..47)
    mov dx, [ata_base]
    add dx, 2
    xor al, al
    out dx, al                          ; count_hi
    inc dx
    mov eax, [adma_lba]
    shr eax, 24
    out dx, al                          ; lba 24..31
    inc dx
    xor al, al
    out dx, al                          ; lba 32..39
    inc dx
    out dx, al                          ; lba 40..47
    ; Low bytes (count_lo, lba 0..23)
    mov dx, [ata_base]
    add dx, 2
    mov al, [adma_cnt]
    out dx, al
    inc dx
    mov eax, [adma_lba]
    out dx, al
    inc dx
    shr eax, 8
    out dx, al
    inc dx
    shr eax, 8
    out dx, al
    mov al, ATA_CMD_READ_DMA_EX
    cmp byte [adma_dir], 1
    jne .cmd_go
    mov al, ATA_CMD_WRITE_DMA_EX
    jmp .cmd_go

.prog28:
    mov dx, [ata_base]
    add dx, 6
    mov ebx, eax
    shr ebx, 24
    and bl, 0x0F
    or bl, [ata_lba_sel]
    mov al, bl
    out dx, al
    call ata_io_delay
    mov dx, [ata_base]
    add dx, 2
    mov al, [adma_cnt]
    out dx, al
    inc dx
    mov eax, [adma_lba]
    out dx, al
    inc dx
    shr eax, 8
    out dx, al
    inc dx
    shr eax, 8
    out dx, al
    mov al, ATA_CMD_READ_DMA
    cmp byte [adma_dir], 1
    jne .cmd_go
    mov al, ATA_CMD_WRITE_DMA

.cmd_go:
    mov dx, [ata_base]
    add dx, 7
    out dx, al

    ; Start Bus Master DMA engine (bit 0 = 1)
    mov dx, [ata_bm_base]
    in al, dx
    or al, 0x01
    out dx, al

    ; Poll BM status for IRQ (bit 2) or active=0 (bit 0), bounded timeout
    add dx, 2
    mov ecx, 2000000
.poll:
    in al, dx
    test al, 0x02                       ; DMA error?
    jnz .stop_fail
    test al, 0x04                       ; IRQ set?
    jnz .chk_done
    test al, 0x01                       ; still active?
    jz .chk_done
    dec ecx
    jnz .poll
.stop_fail:
    mov dx, [ata_bm_base]
    in al, dx
    and al, 0xFE
    out dx, al
    jmp .fail

.chk_done:
    mov dx, [ata_bm_base]
    in al, dx
    and al, 0xFE                        ; clear Start bit
    out dx, al
    add dx, 2
    mov al, 0x06                        ; clear IRQ + ERR
    out dx, al

    ; Read ATA status register to ack drive
    mov dx, [ata_base]
    add dx, 7
    in al, dx
    test al, ATA_SR_ERR | ATA_SR_DF
    jnz .fail

    cmp byte [adma_dir], 1
    je .ok
    ; Read: copy ATA_DMA_BUF -> caller EDI
    mov esi, ATA_DMA_BUF
    mov edi, [adma_buf]
    mov ecx, [adma_cnt]
    shl ecx, 7
    rep movsd
.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; ata_read_sectors: reads ECX sectors starting at LBA EAX -> EDI
; Uses PCI Bus Master DMA (LBA48/LBA28) when available, else PIO fallback.
; ----------------------------------------------------------------------------
ata_read_sectors:
    pushad
    cmp byte [ata_present], 1
    jne .fail
    test ecx, ecx
    jz .ok

    ; Try fast Bus Master DMA path first (in <=128-sector chunks)
    cmp byte [ata_dma_active], 1
    jne .sec_loop
    mov ebx, eax
    mov ebp, ecx
.dma_rl:
    test ebp, ebp
    jz .ok
    mov ecx, ebp
    cmp ecx, 128
    jbe .dma_r1
    mov ecx, 128
.dma_r1:
    mov eax, ebx
    xor dl, dl
    call ata_rw_dma
    jnc .pio_fallback_r
    add ebx, ecx
    sub ebp, ecx
    shl ecx, 9
    add edi, ecx
    jmp .dma_rl
.pio_fallback_r:
    mov eax, ebx
    mov ecx, ebp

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

    ; Try fast Bus Master DMA write path first (in <=128-sector chunks)
    cmp byte [ata_dma_active], 1
    jne .sec_loop
    mov ebx, eax
    mov ebp, ecx
.dma_wl:
    test ebp, ebp
    jz .dma_w_flush
    mov ecx, ebp
    cmp ecx, 128
    jbe .dma_w1
    mov ecx, 128
.dma_w1:
    mov eax, ebx
    mov dl, 1
    call ata_rw_dma
    jnc .pio_fallback_w
    add ebx, ecx
    sub ebp, ecx
    shl ecx, 9
    add esi, ecx
    jmp .dma_wl
.pio_fallback_w:
    mov eax, ebx
    mov ecx, ebp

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

.dma_w_flush:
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
ata_present:      db 0
ata_drive_count:  db 0
ata_drive_table:  times (3 * 56) db 0
ata_id_sel:       db 0
ata_lba_sel:      db 0
ata_base:         dw 0
ata_ctrl:         dw 0
ata_bm_base:      dw 0
ata_dma_cap:      db 0
ata_dma_active:   db 0
ata_lba48_active: db 0
adma_lba:         dd 0
adma_cnt:         dd 0
adma_buf:         dd 0
adma_dir:         db 0
ata_sectors:      dd 0
ata_size_mb:    dd 0
ata_try_base:   dw 0
ata_try_ctrl:   dw 0
ata_try_id:     db 0
ata_try_lba:    db 0
ata_model_str:  times 44 db 0
str_ata_none:   db "No ATA HDD detected", 0
