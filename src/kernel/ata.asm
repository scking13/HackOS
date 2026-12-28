; ============================================================================
; HackOS Kernel - ATA/ATAPI PIO & Bus Master DMA Disk Driver (v0.20)
; ============================================================================
; Supports IBM ThinkPad X41 Tablet internal ICH6-M PATA HDD (0x1F0/0x3F6)
; and all 4 QEMU/PC standard IDE slots (Primary/Secondary Master/Slave).
; Discovers ATA HDDs (0xEC) and ATAPI optical drives (0xA1), parses full
; IDENTIFY metadata (Serial, FW, CHS, UDMA, WCache, SMART, RPM/SSD, ATA ver),
; tracks per-drive live I/O stats, and supports SMART health & temp queries.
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
ATA_CMD_IDENTIFY_PKT equ 0xA1
ATA_CMD_SMART       equ 0xB0

ATA_SR_ERR          equ 0x01
ATA_SR_DRQ          equ 0x08
ATA_SR_DF           equ 0x20
ATA_SR_DRDY         equ 0x40
ATA_SR_BSY          equ 0x80

ATA_MAX_DRIVES      equ 8
ATA_DRV_SZ          equ 128

ATA_TYPE_NONE       equ 0
ATA_TYPE_HDD        equ 1
ATA_TYPE_ATAPI      equ 2
ATA_TYPE_USB_MSC    equ 3

ATA_FLG_LBA48       equ 0x01
ATA_FLG_DMA_CAP     equ 0x02
ATA_FLG_WCACHE_SUP  equ 0x04
ATA_FLG_WCACHE_EN   equ 0x08
ATA_FLG_SMART_SUP   equ 0x10
ATA_FLG_SMART_EN    equ 0x20
ATA_FLG_REMOVABLE   equ 0x40
ATA_FLG_SSD         equ 0x80

; ata_drive_table entry offsets (128 bytes; +0..+55 backward-compatible)
AD_BASE             equ 0               ; dw
AD_CTRL             equ 2               ; dw
AD_ID_SEL           equ 4               ; db
AD_LBA_SEL          equ 5               ; db
AD_TYPE             equ 6               ; db (ATA_TYPE_*)
AD_DRV_FLAGS        equ 7               ; db (ATA_FLG_*)
AD_SECTORS          equ 8               ; dd
AD_SIZE_MB          equ 12              ; dd
AD_MODEL            equ 16              ; 40 B NUL-terminated
AD_SERIAL           equ 56              ; 24 B NUL-terminated
AD_FWREV            equ 80              ; 12 B NUL-terminated
AD_CHANNEL          equ 92              ; db (0=primary, 1=secondary)
AD_ROLE             equ 93              ; db (0=master, 1=slave)
AD_UDMA_SUP         equ 94              ; db (word 88 low byte)
AD_UDMA_ACT         equ 95              ; db (word 88 high byte)
AD_CYL              equ 96              ; dw
AD_HEADS            equ 98              ; dw
AD_SPT              equ 100             ; dw
AD_RPM              equ 102             ; dw
AD_SEC_SIZE         equ 104             ; dw
AD_SMART_STAT       equ 106             ; db (0=N/A, 1=PASS, 2=WARN, 3=ERR)
AD_SMART_TEMP       equ 107             ; db (Celsius or 0)
AD_RD_SECS          equ 108             ; dd
AD_WR_SECS          equ 112             ; dd
AD_IO_OPS           equ 116             ; dd
AD_IO_ERRS          equ 120             ; dd
AD_BM_BASE          equ 124             ; dw
AD_DMA_ACT          equ 126             ; db
AD_ATA_VER          equ 127             ; db

ata_init:
    pushad
    mov byte [ata_present], 0
    mov word [ata_base], 0
    mov word [ata_ctrl], 0
    mov word [ata_bm_base], 0
    mov word [ata_bm_bar4], 0
    mov byte [ata_id_sel], 0
    mov byte [ata_lba_sel], 0
    mov byte [ata_lba48_active], 0
    mov byte [ata_dma_cap], 0
    mov byte [ata_dma_active], 0
    mov byte [ata_cur_drive], 0xFF
    mov dword [ata_cur_ptr], 0
    mov dword [ata_sectors], 0
    mov dword [ata_size_mb], 0
    mov esi, str_ata_none
    mov edi, ata_model_str
    call copy_z_adv
    mov byte [edi], 0

    ; Clear drive table & count
    mov edi, ata_drive_table
    xor eax, eax
    mov ecx, (ATA_MAX_DRIVES * ATA_DRV_SZ) / 4
    rep stosd
    mov byte [ata_drive_count], 0

    ; Probe all 4 standard IDE slots:
    ; Slot 0: Primary Master
    mov eax, 0x01F0
    mov ebx, 0x03F6
    mov cl, 0xA0                        ; IDENTIFY drive select
    mov ch, 0xE0                        ; LBA28 drive select
    mov byte [ata_try_ch], 0
    mov byte [ata_try_role], 0
    call ata_try_drive
    jnc .p1
    call ata_record_drive
.p1:
    ; Slot 1: Primary Slave
    mov eax, 0x01F0
    mov ebx, 0x03F6
    mov cl, 0xB0
    mov ch, 0xF0
    mov byte [ata_try_ch], 0
    mov byte [ata_try_role], 1
    call ata_try_drive
    jnc .p2
    call ata_record_drive
.p2:
    ; Slot 2: Secondary Master
    mov eax, 0x0170
    mov ebx, 0x0376
    mov cl, 0xA0
    mov ch, 0xE0
    mov byte [ata_try_ch], 1
    mov byte [ata_try_role], 0
    call ata_try_drive
    jnc .p3
    call ata_record_drive
.p3:
    ; Slot 3: Secondary Slave
    mov eax, 0x0170
    mov ebx, 0x0376
    mov cl, 0xB0
    mov ch, 0xF0
    mov byte [ata_try_ch], 1
    mov byte [ata_try_role], 1
    call ata_try_drive
    jnc .sel0
    call ata_record_drive

.sel0:
    cmp byte [ata_drive_count], 0
    je .done
    call ata_dma_init

    ; Select first ATA HDD as active drive (skip ATAPI devices)
    xor ecx, ecx
.find_hdd:
    movzx eax, byte [ata_drive_count]
    cmp ecx, eax
    jae .no_hdd
    imul esi, ecx, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_HDD
    je .pick_hdd
    inc ecx
    jmp .find_hdd
.pick_hdd:
    mov eax, ecx
    call ata_select_drive
    jmp .done
.no_hdd:
    mov byte [ata_present], 0
    mov byte [ata_cur_drive], 0xFF
    mov dword [ata_cur_ptr], 0

.done:
    popad
    ret

; ata_dma_init: discovers PCI IDE Bus Master BAR4 (class=0x01, subclass=0x01)
; and populates AD_BM_BASE / AD_DMA_ACT for every recorded drive.
ata_dma_init:
    pushad
    mov word [ata_bm_base], 0
    mov word [ata_bm_bar4], 0
    mov byte [ata_dma_active], 0
    mov ecx, [pci_count]
    test ecx, ecx
    jz .apply_drives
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
    mov [ata_bm_bar4], ax
    jmp .apply_drives
.nx:
    add esi, PCI_ENTRY_SZ
    dec ecx
    jnz .pl

.apply_drives:
    xor ecx, ecx
.dl:
    movzx eax, byte [ata_drive_count]
    cmp ecx, eax
    jae .done
    imul edi, ecx, ATA_DRV_SZ
    add edi, ata_drive_table
    mov word [edi + AD_BM_BASE], 0
    mov byte [edi + AD_DMA_ACT], 0
    mov ax, [ata_bm_bar4]
    test ax, ax
    jz .d_nx
    cmp byte [edi + AD_CHANNEL], 1
    jne .bm_ch_ok
    add ax, 8
.bm_ch_ok:
    mov [edi + AD_BM_BASE], ax
    cmp byte [edi + AD_TYPE], ATA_TYPE_HDD
    jne .d_nx
    test byte [edi + AD_DRV_FLAGS], ATA_FLG_DMA_CAP
    jz .d_nx
    mov byte [edi + AD_DMA_ACT], 1
.d_nx:
    inc ecx
    jmp .dl
.done:
    popad
    ret

; ata_copy_id_str: extracts byte-swapped ATA IDENTIFY ASCII string, sanitizes,
; trims leading & trailing spaces; writes "N/A" if empty.
;   Input: ESI = ata_id_buf + offset, EDI = dst, ECX = word_count
ata_copy_id_str:
    pushad
    mov ebp, edi                        ; save start of dst
.rd:
    test ecx, ecx
    jz .rd_d
    lodsw
    xchg al, ah
    cmp al, 0x20
    jb .al_sp
    cmp al, 0x7E
    jbe .al_ok
.al_sp:
    mov al, ' '
.al_ok:
    cmp ah, 0x20
    jb .ah_sp
    cmp ah, 0x7E
    jbe .ah_ok
.ah_sp:
    mov ah, ' '
.ah_ok:
    mov [edi + 0], al
    mov [edi + 1], ah
    add edi, 2
    dec ecx
    jnz .rd
.rd_d:
    mov byte [edi], 0
    ; Trim trailing spaces
    dec edi
.tr_end:
    cmp edi, ebp
    jb .tr_lead
    cmp byte [edi], ' '
    jne .tr_lead
    mov byte [edi], 0
    dec edi
    jmp .tr_end
.tr_lead:
    ; Trim leading spaces in-place
    mov esi, ebp
.sk_sp:
    cmp byte [esi], ' '
    jne .shift_chk
    inc esi
    jmp .sk_sp
.shift_chk:
    cmp byte [esi], 0
    jne .do_shift
    ; Empty -> "N/A"
    mov dword [ebp], 0x00412F4E         ; "N/A\0"
    jmp .done
.do_shift:
    cmp esi, ebp
    je .done
    mov edi, ebp
.sh_l:
    lodsb
    stosb
    test al, al
    jnz .sh_l
.done:
    popad
    ret

ata_record_drive:
    pushad
    movzx eax, byte [ata_drive_count]
    cmp eax, ATA_MAX_DRIVES
    jae .done
    imul edi, eax, ATA_DRV_SZ
    add edi, ata_drive_table

    mov ax, [ata_try_base]
    mov [edi + AD_BASE], ax
    mov ax, [ata_try_ctrl]
    mov [edi + AD_CTRL], ax
    mov al, [ata_try_id]
    mov [edi + AD_ID_SEL], al
    mov al, [ata_try_lba]
    mov [edi + AD_LBA_SEL], al
    mov al, [ata_try_type]
    mov [edi + AD_TYPE], al
    mov al, [ata_try_flags]
    mov [edi + AD_DRV_FLAGS], al
    mov eax, [ata_try_sectors]
    mov [edi + AD_SECTORS], eax
    mov eax, [ata_try_size_mb]
    mov [edi + AD_SIZE_MB], eax

    ; Model (39 chars + NUL)
    push edi
    mov esi, ata_try_model
    add edi, AD_MODEL
    mov ecx, 39
    call sys_copy_bounded
    pop edi

    ; Serial (20 chars + NUL)
    push edi
    mov esi, ata_try_serial
    add edi, AD_SERIAL
    mov ecx, 20
    call sys_copy_bounded
    pop edi

    ; Firmware revision (8 chars + NUL)
    push edi
    mov esi, ata_try_fwrev
    add edi, AD_FWREV
    mov ecx, 8
    call sys_copy_bounded
    pop edi

    mov al, [ata_try_ch]
    mov [edi + AD_CHANNEL], al
    mov al, [ata_try_role]
    mov [edi + AD_ROLE], al
    mov al, [ata_try_udma_sup]
    mov [edi + AD_UDMA_SUP], al
    mov al, [ata_try_udma_act]
    mov [edi + AD_UDMA_ACT], al
    mov ax, [ata_try_cyl]
    mov [edi + AD_CYL], ax
    mov ax, [ata_try_heads]
    mov [edi + AD_HEADS], ax
    mov ax, [ata_try_spt]
    mov [edi + AD_SPT], ax
    mov ax, [ata_try_rpm]
    mov [edi + AD_RPM], ax
    mov ax, [ata_try_sec_sz]
    mov [edi + AD_SEC_SIZE], ax
    mov al, [ata_try_ver]
    mov [edi + AD_ATA_VER], al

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
    cmp byte [esi + AD_TYPE], ATA_TYPE_HDD
    je .sel_ok
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    jne .fail
    mov [ata_cur_drive], al
    mov [ata_cur_ptr], esi
    mov eax, [esi + AD_SECTORS]
    mov [ata_sectors], eax
    mov eax, [esi + AD_SIZE_MB]
    mov [ata_size_mb], eax
    mov byte [ata_dma_active], 0
    mov byte [ata_dma_cap], 0
    mov byte [ata_lba48_active], 0
    push esi
    add esi, AD_MODEL
    mov edi, ata_model_str
    mov ecx, 40
    rep movsb
    pop esi
    mov byte [ata_present], 1
    popad
    stc
    ret
.sel_ok:
    mov [ata_cur_drive], al
    mov [ata_cur_ptr], esi
    mov ax, [esi + AD_BASE]
    mov [ata_base], ax
    mov ax, [esi + AD_CTRL]
    mov [ata_ctrl], ax
    mov al, [esi + AD_ID_SEL]
    mov [ata_id_sel], al
    mov al, [esi + AD_LBA_SEL]
    mov [ata_lba_sel], al
    mov eax, [esi + AD_SECTORS]
    mov [ata_sectors], eax
    mov eax, [esi + AD_SIZE_MB]
    mov [ata_size_mb], eax

    ; Sync feature flags & BM-DMA state from drive record
    mov al, [esi + AD_DRV_FLAGS]
    mov bl, al
    and bl, ATA_FLG_LBA48
    mov [ata_lba48_active], bl
    mov bl, al
    shr bl, 1
    and bl, 1                           ; ATA_FLG_DMA_CAP -> 0/1
    mov [ata_dma_cap], bl
    mov ax, [esi + AD_BM_BASE]
    mov [ata_bm_base], ax
    mov al, [esi + AD_DMA_ACT]
    mov [ata_dma_active], al

    push esi
    add esi, AD_MODEL
    mov edi, ata_model_str
    mov ecx, 40
    rep movsb
    pop esi
    mov byte [ata_present], 1
    ; Suppress unused IRQ14/15 during polling (nIEN = bit 1)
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

; Try IDENTIFY (0xEC) / IDENTIFY PACKET (0xA1) on
;   (EAX=base, EBX=ctrl, CL=id_sel, CH=lba_sel) -> CF=1 if HDD or ATAPI found
ata_try_drive:
    pushad
    mov [ata_try_base], ax
    mov [ata_try_ctrl], bx
    mov [ata_try_id], cl
    mov [ata_try_lba], ch
    mov byte [ata_try_type], ATA_TYPE_NONE
    mov byte [ata_try_flags], 0
    mov dword [ata_try_sectors], 0
    mov dword [ata_try_size_mb], 0
    mov byte [ata_try_udma_sup], 0
    mov byte [ata_try_udma_act], 0
    mov word [ata_try_cyl], 0
    mov word [ata_try_heads], 0
    mov word [ata_try_spt], 0
    mov word [ata_try_rpm], 0
    mov word [ata_try_sec_sz], 512
    mov byte [ata_try_ver], 0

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
    ; Inspect LBA_MID / LBA_HI signature:
    ;   (0x00, 0x00) -> ATA HDD
    ;   (0x14, 0xEB) or (0x69, 0x96) -> ATAPI / SATAPI packet device
    mov dx, [ata_try_base]
    add dx, 4
    in al, dx
    mov bl, al                          ; BL = LBA_MID
    inc dx
    in al, dx
    mov bh, al                          ; BH = LBA_HI

    test bx, bx
    jz .path_hdd
    cmp bx, 0xEB14
    je .path_atapi
    cmp bx, 0x9669
    je .path_atapi
    jmp .fail

.path_atapi:
    ; Re-select drive & send IDENTIFY PACKET DEVICE (0xA1)
    mov dx, [ata_try_base]
    add dx, 6
    mov al, [ata_try_id]
    out dx, al
    call ata_io_delay_try
    mov dx, [ata_try_base]
    add dx, 7
    mov al, ATA_CMD_IDENTIFY_PKT
    out dx, al
    call ata_io_delay_try

    ; Wait for !BSY (bounded)
    mov ecx, 200000
.ap_bsy:
    in al, dx
    test al, ATA_SR_BSY
    jz .ap_drq
    dec ecx
    jnz .ap_bsy
    jmp .fail

.ap_drq:
    mov ecx, 200000
.ap_drql:
    in al, dx
    test al, ATA_SR_ERR | ATA_SR_DF
    jnz .fail
    test al, ATA_SR_DRQ
    jnz .ap_got_drq
    dec ecx
    jnz .ap_drql
    jmp .fail

.ap_got_drq:
    mov dx, [ata_try_base]
    mov edi, ata_id_buf
    mov ecx, 256
.ap_rd_id:
    in ax, dx
    mov [edi], ax
    add edi, 2
    dec ecx
    jnz .ap_rd_id

    mov byte [ata_try_type], ATA_TYPE_ATAPI
    mov dword [ata_try_sectors], 0
    mov dword [ata_try_size_mb], 0
    mov word [ata_try_sec_sz], 2048
    jmp .parse_common

.path_hdd:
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
    mov [ata_try_sectors], eax

    ; Check LBA48 support (word 83 bit 10 = byte offset 166)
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
    mov [ata_try_sectors], eax
    or byte [ata_try_flags], ATA_FLG_LBA48
.no_lba48:
    mov eax, [ata_try_sectors]
    shr eax, 11                         ; / 2048 -> MB
    mov [ata_try_size_mb], eax
    mov byte [ata_try_type], ATA_TYPE_HDD

    ; CHS geometry (words 1, 3, 6)
    mov ax, [ata_id_buf + 2]
    mov [ata_try_cyl], ax
    mov ax, [ata_id_buf + 6]
    mov [ata_try_heads], ax
    mov ax, [ata_id_buf + 12]
    mov [ata_try_spt], ax

    ; Nominal media rotation rate (word 217 = offset 434): 1 = SSD
    mov ax, [ata_id_buf + 434]
    mov [ata_try_rpm], ax
    cmp ax, 1
    jne .no_ssd
    or byte [ata_try_flags], ATA_FLG_SSD
.no_ssd:

    ; Logical sector size (word 106 = offset 212; bit 12 = logical >256 words)
    mov word [ata_try_sec_sz], 512
    mov ax, [ata_id_buf + 212]
    test ax, 0x4000
    jz .sec_ok
    test ax, 0x8000
    jnz .sec_ok
    test ax, 0x1000
    jz .sec_ok
    mov eax, [ata_id_buf + 234]         ; words 117..118 = words per logical sector
    shl eax, 1                          ; * 2 -> bytes
    cmp eax, 512
    jb .sec_ok
    cmp eax, 4096
    ja .sec_ok
    mov [ata_try_sec_sz], ax
.sec_ok:

    ; Write cache (word 82 bit 5 = supported, word 85 bit 5 = enabled)
    test word [ata_id_buf + 164], 0x0020
    jz .no_wc
    or byte [ata_try_flags], ATA_FLG_WCACHE_SUP
.no_wc:
    test word [ata_id_buf + 170], 0x0020
    jz .no_wce
    or byte [ata_try_flags], ATA_FLG_WCACHE_EN
.no_wce:

    ; SMART (word 82 bit 0 = supported, word 85 bit 0 = enabled)
    test word [ata_id_buf + 164], 0x0001
    jz .no_sm
    or byte [ata_try_flags], ATA_FLG_SMART_SUP
.no_sm:
    test word [ata_id_buf + 170], 0x0001
    jz .no_sme
    or byte [ata_try_flags], ATA_FLG_SMART_EN
.no_sme:

.parse_common:
    ; DMA support (word 49 bit 8 = byte offset 98)
    test word [ata_id_buf + 98], 0x0100
    jz .no_dma_cap
    or byte [ata_try_flags], ATA_FLG_DMA_CAP
.no_dma_cap:

    ; Removable media (word 0 bit 7 = offset 0)
    test word [ata_id_buf + 0], 0x0080
    jz .no_rem
    or byte [ata_try_flags], ATA_FLG_REMOVABLE
.no_rem:

    ; UDMA modes supported/active (word 88 = offset 176)
    mov ax, [ata_id_buf + 176]
    mov [ata_try_udma_sup], al
    mov [ata_try_udma_act], ah

    ; Highest ATA major version bit (word 80 = offset 160, bits 1..14)
    mov ax, [ata_id_buf + 160]
    cmp ax, 0xFFFF
    je .ver_done
    mov ecx, 14
.ver_l:
    bt eax, ecx
    jc .ver_found
    dec ecx
    jnz .ver_l
    jmp .ver_done
.ver_found:
    mov [ata_try_ver], cl
.ver_done:

    ; Extract Model (words 27..46, 20 words), Serial (10..19, 10 words), FW (23..26, 4 words)
    mov esi, ata_id_buf + 54
    mov edi, ata_try_model
    mov ecx, 20
    call ata_copy_id_str

    mov esi, ata_id_buf + 20
    mov edi, ata_try_serial
    mov ecx, 10
    call ata_copy_id_str

    mov esi, ata_id_buf + 46
    mov edi, ata_try_fwrev
    mov ecx, 4
    call ata_copy_id_str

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
    jz .ok_zero
    mov [ata_io_req_cnt], ecx

    ; Dispatch USB Mass Storage drives transparently
    mov esi, [ata_cur_ptr]
    test esi, esi
    jz .no_usb_r
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    jne .no_usb_r
    mov dl, [esi + AD_BASE]             ; usb_dev_idx
    call usb_msc_read_sectors
    jnc .fail
    mov eax, [ata_io_req_cnt]
    add [esi + AD_RD_SECS], eax
    inc dword [esi + AD_IO_OPS]
    popad
    stc
    ret
.no_usb_r:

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
    mov esi, [ata_cur_ptr]
    test esi, esi
    jz .ok_zero
    inc dword [esi + AD_IO_OPS]
    mov eax, [ata_io_req_cnt]
    add [esi + AD_RD_SECS], eax
.ok_zero:
    popad
    stc
    ret

.pop_fail:
    pop ecx
    pop eax
.fail:
    mov esi, [ata_cur_ptr]
    test esi, esi
    jz .fail_ret
    inc dword [esi + AD_IO_ERRS]
.fail_ret:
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
    jz .ok_zero
    mov [ata_io_req_cnt], ecx

    ; Dispatch USB Mass Storage drives transparently
    mov ebx, [ata_cur_ptr]
    test ebx, ebx
    jz .no_usb_w
    cmp byte [ebx + AD_TYPE], ATA_TYPE_USB_MSC
    jne .no_usb_w
    mov dl, [ebx + AD_BASE]             ; usb_dev_idx
    call usb_msc_write_sectors
    jnc .fail
    mov eax, [ata_io_req_cnt]
    add [ebx + AD_WR_SECS], eax
    inc dword [ebx + AD_IO_OPS]
    popad
    stc
    ret
.no_usb_w:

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
    mov esi, [ata_cur_ptr]
    test esi, esi
    jz .ok_zero
    inc dword [esi + AD_IO_OPS]
    mov eax, [ata_io_req_cnt]
    add [esi + AD_WR_SECS], eax
.ok_zero:
    popad
    stc
    ret

.pop_fail:
    pop ecx
    pop eax
.fail:
    mov esi, [ata_cur_ptr]
    test esi, esi
    jz .fail_ret
    inc dword [esi + AD_IO_ERRS]
.fail_ret:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; ata_flush_cache: sends ATA CACHE FLUSH (0xE7) to active HDD -> CF=1 ok
; ----------------------------------------------------------------------------
ata_flush_cache:
    pushad
    cmp byte [ata_present], 1
    jne .fail
    mov esi, [ata_cur_ptr]
    test esi, esi
    jz .no_usb_f
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    jne .no_usb_f
    popad
    stc
    ret
.no_usb_f:
    call ata_wait_bsy
    jnc .fail
    mov dx, [ata_base]
    add dx, 6
    mov al, [ata_lba_sel]
    out dx, al
    call ata_io_delay
    mov dx, [ata_base]
    add dx, 7
    mov al, ATA_CMD_CACHE_FLUSH
    out dx, al
    call ata_io_delay
    call ata_wait_bsy
    jnc .fail
    mov dx, [ata_base]
    add dx, 7
    in al, dx
    test al, ATA_SR_ERR | ATA_SR_DF
    jnz .fail
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; ata_smart_query: queries SMART RETURN STATUS & temperature for drive EAX
; Preserves currently selected drive!
; ----------------------------------------------------------------------------
ata_smart_query:
    pushad
    movzx ebx, byte [ata_drive_count]
    cmp eax, ebx
    jae .done
    imul esi, eax, ATA_DRV_SZ
    add esi, ata_drive_table
    mov byte [esi + AD_SMART_STAT], 0
    mov byte [esi + AD_SMART_TEMP], 0
    cmp byte [esi + AD_TYPE], ATA_TYPE_HDD
    jne .done
    mov cl, [esi + AD_DRV_FLAGS]
    and cl, ATA_FLG_SMART_SUP | ATA_FLG_SMART_EN
    cmp cl, ATA_FLG_SMART_SUP | ATA_FLG_SMART_EN
    jne .done

    ; Save active drive and select target drive
    movzx ebp, byte [ata_cur_drive]
    push ebp
    push esi
    call ata_select_drive
    pop esi
    jnc .restore

    ; Issue SMART RETURN STATUS (Features=0xDA, LBA_MID=0x4F, LBA_HI=0xC2, Cmd=0xB0)
    call ata_wait_bsy
    jnc .sm_err
    mov dx, [ata_base]
    add dx, 6
    mov al, [ata_id_sel]
    out dx, al
    call ata_io_delay
    mov dx, [ata_base]
    add dx, 1
    mov al, 0xDA                        ; SMART RETURN STATUS
    out dx, al
    inc dx
    xor al, al
    out dx, al                          ; seccount
    inc dx
    out dx, al                          ; lba_lo
    inc dx
    mov al, 0x4F
    out dx, al                          ; lba_mid
    inc dx
    mov al, 0xC2
    out dx, al                          ; lba_hi
    add dx, 2
    mov al, ATA_CMD_SMART
    out dx, al
    call ata_io_delay
    call ata_wait_bsy
    jnc .sm_err

    mov dx, [ata_base]
    add dx, 7
    in al, dx
    test al, ATA_SR_ERR | ATA_SR_DF
    jnz .sm_err

    mov dx, [ata_base]
    add dx, 4
    in al, dx
    mov bl, al                          ; LBA_MID
    inc dx
    in al, dx
    mov bh, al                          ; LBA_HI
    cmp bx, 0xC24F
    je .sm_pass
    cmp bx, 0x2CF4
    je .sm_warn
    mov byte [esi + AD_SMART_STAT], 0   ; indeterminate / unsupported
    jmp .restore
.sm_pass:
    mov byte [esi + AD_SMART_STAT], 1
    jmp .sm_temp
.sm_warn:
    mov byte [esi + AD_SMART_STAT], 2
.sm_temp:
    ; Try SMART READ DATA (Features=0xD0) into DISK_RAM_BASE + 0x2000 for temperature
    mov dx, [ata_base]
    add dx, 1
    mov al, 0xD0
    out dx, al
    inc dx
    xor al, al
    out dx, al
    inc dx
    out dx, al
    inc dx
    mov al, 0x4F
    out dx, al
    inc dx
    mov al, 0xC2
    out dx, al
    add dx, 2
    mov al, ATA_CMD_SMART
    out dx, al
    call ata_io_delay
    call ata_wait_drq
    jnc .restore

    mov dx, [ata_base]
    mov edi, DISK_RAM_BASE + 0x2000
    mov ecx, 256
.sm_rd:
    in ax, dx
    mov [edi], ax
    add edi, 2
    dec ecx
    jnz .sm_rd

    ; Scan 30 x 12-byte vendor attributes starting at offset +2 for ID 194 or 190
    push esi
    mov edi, DISK_RAM_BASE + 0x2002
    mov ecx, 30
.sm_attr:
    mov al, [edi]
    cmp al, 194                         ; Temperature Celsius
    je .got_temp
    cmp al, 190                         ; Airflow Temperature
    je .got_temp
    add edi, 12
    dec ecx
    jnz .sm_attr
    pop esi
    jmp .restore
.got_temp:
    mov al, [edi + 5]                   ; raw byte 0 = Celsius
    pop esi
    cmp al, 1
    jb .restore
    cmp al, 95
    ja .restore
    mov [esi + AD_SMART_TEMP], al
    jmp .restore

.sm_err:
    mov byte [esi + AD_SMART_STAT], 3

.restore:
    pop eax
    cmp al, 0xFF
    je .done
    call ata_select_drive
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; ata_register_usb_msc: EAX = total_sectors, EDX = usb_dev_idx, ESI = model
;   Returns: CF=1, EAX = assigned ata_drive_table index (0..7)
; ----------------------------------------------------------------------------
ata_register_usb_msc:
    push ebx
    push ecx
    push edx
    push esi
    push edi

    movzx ecx, byte [ata_drive_count]
    cmp ecx, ATA_MAX_DRIVES
    jae .fail
    push ecx                            ; save drive slot
    push eax                            ; save sectors
    push edx                            ; save usb_dev_idx
    push esi                            ; save model

    imul edi, ecx, ATA_DRV_SZ
    add edi, ata_drive_table
    push edi
    xor eax, eax
    mov ecx, ATA_DRV_SZ / 4
    rep stosd
    pop edi

    pop esi                             ; model
    pop edx                             ; usb_dev_idx
    pop eax                             ; sectors
    pop ecx                             ; drive slot

    mov [edi + AD_BASE], dx             ; store usb_dev_idx
    mov byte [edi + AD_TYPE], ATA_TYPE_USB_MSC
    mov byte [edi + AD_DRV_FLAGS], ATA_FLG_REMOVABLE
    mov byte [edi + AD_CHANNEL], 2      ; USB bus tag
    ; Assign USB unit number (0..3) by counting existing USB MSC drives
    xor bl, bl
    push ecx
    xor ebx, ebx
    push eax
    xor eax, eax
.cu:
    cmp eax, ecx
    jae .cu_d
    push eax
    imul eax, ATA_DRV_SZ
    add eax, ata_drive_table
    cmp byte [eax + AD_TYPE], ATA_TYPE_USB_MSC
    jne .cu_n
    inc bl
.cu_n:
    pop eax
    inc eax
    jmp .cu
.cu_d:
    pop eax
    mov [edi + AD_ROLE], bl
    pop ecx

    mov [edi + AD_SECTORS], eax
    shr eax, 11                         ; / 2048 -> MB
    mov [edi + AD_SIZE_MB], eax
    mov word [edi + AD_SEC_SIZE], 512

    push edi
    push ecx
    add edi, AD_MODEL
    mov ecx, 39
    call sys_copy_bounded
    pop ecx
    pop edi

    inc byte [ata_drive_count]
    mov eax, ecx
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.fail:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; ata_unregister_usb_msc: EAX = drive_slot (0..7)
ata_unregister_usb_msc:
    pushad
    movzx ecx, byte [ata_drive_count]
    cmp eax, ecx
    jae .done
    ; If FAT32 is currently mounted on this detached drive, fall back to hd0
    cmp [fs_mounted_drive], al
    jne .clr
    mov byte [fs_mounted], 0
    mov byte [fs_mounted_drive], 0xFF
.clr:
    imul edi, eax, ATA_DRV_SZ
    add edi, ata_drive_table
    xor eax, eax
    mov ecx, ATA_DRV_SZ / 4
    rep stosd
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; ATA State
; ----------------------------------------------------------------------------
ata_present:      db 0
ata_drive_count:  db 0
ata_cur_drive:    db 0xFF
ata_cur_ptr:      dd 0
ata_io_req_cnt:   dd 0
ata_drive_table:  times (ATA_MAX_DRIVES * ATA_DRV_SZ) db 0
ata_id_sel:       db 0
ata_lba_sel:      db 0
ata_base:         dw 0
ata_ctrl:         dw 0
ata_bm_base:      dw 0
ata_bm_bar4:      dw 0
ata_dma_cap:      db 0
ata_dma_active:   db 0
ata_lba48_active: db 0
adma_lba:         dd 0
adma_cnt:         dd 0
adma_buf:         dd 0
adma_dir:         db 0
ata_sectors:      dd 0
ata_size_mb:      dd 0
ata_try_base:     dw 0
ata_try_ctrl:     dw 0
ata_try_id:       db 0
ata_try_lba:      db 0
ata_try_ch:       db 0
ata_try_role:     db 0
ata_try_type:     db 0
ata_try_flags:    db 0
ata_try_udma_sup: db 0
ata_try_udma_act: db 0
ata_try_ver:      db 0
ata_try_cyl:      dw 0
ata_try_heads:    dw 0
ata_try_spt:      dw 0
ata_try_rpm:      dw 0
ata_try_sec_sz:   dw 512
ata_try_sectors:  dd 0
ata_try_size_mb:  dd 0
ata_try_model:    times 44 db 0
ata_try_serial:   times 24 db 0
ata_try_fwrev:    times 12 db 0
ata_model_str:    times 44 db 0
str_ata_none:     db "No ATA HDD detected", 0
