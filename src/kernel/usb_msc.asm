; ============================================================================
; HackOS Kernel - USB Bulk-Only Mass Storage (BOT/SCSI) Driver (v0.21)
; ============================================================================
; Integrates USB flash drives into ata_drive_table (slots 4..7, "usb0".."usb3")
; so Disk Manager, File Manager, Terminal (`mount usb0`), and FAT32 work
; transparently over USB.
; ============================================================================

UM_CBW_SIG          equ 0x43425355      ; "USBC"
UM_CSW_SIG          equ 0x53425355      ; "USBS"

usb_msc_init:
    mov dword [um_tag], 1
    ret

; usb_msc_attach: EAX = usb_dev_idx
usb_msc_attach:
    pushad
    movzx eax, al
    mov [um_dev_idx], al
    call usb_get_dev
    jnc .done
    mov [um_dev_ptr], esi

    ; Verify both Bulk IN and Bulk OUT endpoints exist
    cmp byte [esi + UD_EP_IN], 0
    je .done
    cmp byte [esi + UD_EP_OUT], 0
    je .done

    ; Clear toggles
    mov byte [esi + UD_TOG_IN], 0
    mov byte [esi + UD_TOG_OUT], 0

    ; 1. SCSI INQUIRY (0x12, 36 bytes)
    call um_zero_cdb
    mov byte [um_cdb + 0], 0x12
    mov byte [um_cdb + 4], 36
    mov ecx, 36
    mov bl, 1
    call um_bot_cmd
    jnc .done

    ; Extract vendor + product (bytes 8..31) into um_model
    mov esi, USB_MSC_BOUNCE + 8
    mov edi, um_model
    mov ecx, 24
.mc:
    lodsb
    cmp al, 0x20
    jb .msp
    cmp al, 0x7E
    jbe .mok
.msp:
    mov al, ' '
.mok:
    stosb
    dec ecx
    jnz .mc
    mov byte [edi], 0

    ; 2. TEST UNIT READY (up to 3 retries with REQUEST SENSE for Unit Attention)
    mov ecx, 3
.tur_l:
    push ecx
    call um_zero_cdb
    xor ecx, ecx
    xor bl, bl
    call um_bot_cmd
    pop ecx
    jc .tur_ok
    push ecx
    call um_zero_cdb
    mov byte [um_cdb + 0], 0x03         ; REQUEST SENSE
    mov byte [um_cdb + 4], 18
    mov ecx, 18
    mov bl, 1
    call um_bot_cmd
    mov eax, 50
    call usb_sleep_ms
    pop ecx
    dec ecx
    jnz .tur_l
.tur_ok:

    ; 3. READ CAPACITY(10) (0x25, 8 bytes) — retry up to 3x with REQUEST SENSE
    mov ecx, 3
.rc_l:
    push ecx
    call um_zero_cdb
    mov byte [um_cdb + 0], 0x25
    mov ecx, 8
    mov bl, 1
    call um_bot_cmd
    pop ecx
    jc .rc_ok
    push ecx
    call um_zero_cdb
    mov byte [um_cdb + 0], 0x03         ; REQUEST SENSE
    mov byte [um_cdb + 4], 18
    mov ecx, 18
    mov bl, 1
    call um_bot_cmd
    mov eax, 50
    call usb_sleep_ms
    pop ecx
    dec ecx
    jnz .rc_l
    jmp .done
.rc_ok:

    mov eax, [USB_MSC_BOUNCE + 0]       ; last LBA (BE)
    bswap eax
    inc eax                             ; total sectors
    mov ebx, [USB_MSC_BOUNCE + 4]       ; block size (BE)
    bswap ebx
    cmp ebx, 512
    jne .done
    test eax, eax
    jz .done

    ; Register into ata_drive_table
    movzx edx, byte [um_dev_idx]        ; usb_dev_idx
    mov esi, um_model                   ; model str
    call ata_register_usb_msc
    jnc .done
    mov esi, [um_dev_ptr]
    mov [esi + UD_DRIVE_SLOT], al
    call disk_mgr_scan_all
.done:
    popad
    ret

; usb_msc_detach: EAX = usb_dev_idx
usb_msc_detach:
    pushad
    call usb_get_dev
    jnc .done
    movzx eax, byte [esi + UD_DRIVE_SLOT]
    cmp al, 0xFF
    je .done
    call ata_unregister_usb_msc
    mov byte [esi + UD_DRIVE_SLOT], 0xFF
    call disk_mgr_scan_all
.done:
    popad
    ret

um_zero_cdb:
    push edi
    push eax
    push ecx
    mov edi, um_cdb
    xor eax, eax
    mov ecx, 4
    rep stosd
    pop ecx
    pop eax
    pop edi
    ret

; um_clear_halt: ESI = usb_dev ptr, AL = endpoint address (with 0x80 for IN)
um_clear_halt:
    pushad
    mov [um_ch_ep], al
    mov dword [um_ch_setup], 0x00000102 ; CLEAR_FEATURE(ENDPOINT_HALT)
    mov dword [um_ch_setup + 4], 0
    mov [um_ch_setup + 4], al
    push dword 0
    push dword 0
    push dword 0
    push dword um_ch_setup
    movzx eax, byte [esi + UD_LOW_SPEED]
    push eax
    movzx eax, byte [esi + UD_MPS0]
    push eax
    movzx eax, byte [esi + UD_ADDR]
    push eax
    movzx eax, byte [esi + UD_UHCI_SLOT]
    push eax
    call usb_control_xfer
    lea esp, [esp + 32]
    test byte [um_ch_ep], 0x80
    jz .ch_out
    mov byte [esi + UD_TOG_IN], 0
    jmp .ch_done
.ch_out:
    mov byte [esi + UD_TOG_OUT], 0
.ch_done:
    popad
    ret

; um_bot_cmd: [um_dev_ptr], [um_cdb], ECX = data_len, BL = is_in (0/1)
; Data is read/written via USB_MSC_BOUNCE (0x00908000).
; Returns CF=1 on CSW PASS (status == 0).
um_bot_cmd:
    pushad
    mov [um_dlen], ecx
    mov [um_din], bl

    ; Build 31-byte CBW at um_cbw
    mov edi, um_cbw
    xor eax, eax
    mov ecx, 8
    rep stosd
    mov dword [um_cbw + 0], UM_CBW_SIG
    mov eax, [um_tag]
    inc dword [um_tag]
    mov [um_cbw + 4], eax
    mov eax, [um_dlen]
    mov [um_cbw + 8], eax
    xor al, al
    cmp byte [um_din], 1
    jne .fl_ok
    mov al, 0x80
.fl_ok:
    mov [um_cbw + 12], al
    mov byte [um_cbw + 13], 0           ; LUN 0
    mov al, 10
    cmp byte [um_cdb + 0], 0x00         ; TEST UNIT READY (6B)
    je .cdb6
    cmp byte [um_cdb + 0], 0x03         ; REQUEST SENSE (6B)
    je .cdb6
    cmp byte [um_cdb + 0], 0x12         ; INQUIRY (6B)
    jne .cdb_ok
.cdb6:
    mov al, 6
.cdb_ok:
    mov [um_cbw + 14], al               ; CBWCB length
    mov esi, um_cdb
    mov edi, um_cbw + 15
    mov ecx, 10
    rep movsb

    ; 1. Bulk OUT 31-byte CBW
    mov esi, [um_dev_ptr]
    mov eax, um_cbw
    mov ecx, 31
    xor bl, bl
    call usb_bulk_xfer
    jnc .fail

    ; 2. Optional Data Stage (on stall/error, CLEAR_FEATURE HALT and still read CSW!)
    mov ecx, [um_dlen]
    test ecx, ecx
    jz .csw
    mov esi, [um_dev_ptr]
    mov eax, USB_MSC_BOUNCE
    mov bl, [um_din]
    call usb_bulk_xfer
    jc .csw
    mov al, [esi + UD_EP_IN]
    cmp byte [um_din], 1
    je .ch_d
    mov al, [esi + UD_EP_OUT]
.ch_d:
    call um_clear_halt

.csw:
    ; 3. Bulk IN 13-byte CSW (retry once after CLEAR_FEATURE HALT if stalled)
    mov esi, [um_dev_ptr]
    mov eax, um_csw
    mov ecx, 13
    mov bl, 1
    call usb_bulk_xfer
    jc .chk_csw
    mov al, [esi + UD_EP_IN]
    call um_clear_halt
    mov esi, [um_dev_ptr]
    mov eax, um_csw
    mov ecx, 13
    mov bl, 1
    call usb_bulk_xfer
    jnc .fail
.chk_csw:
    cmp dword [um_csw + 0], UM_CSW_SIG
    jne .fail
    cmp byte [um_csw + 12], 0           ; bCSWStatus == 0 (PASS)
    jne .fail
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; usb_msc_read_sectors: EAX=lba, ECX=count, EDI=dst, DL=usb_dev_idx -> CF=1 ok
usb_msc_read_sectors:
    pushad
    mov [um_lba], eax
    mov [um_rem], ecx
    mov [um_dst], edi
    mov [um_dev_idx], dl
    movzx eax, dl
    call usb_get_dev
    jnc .fail
    mov [um_dev_ptr], esi

.rl:
    mov ecx, [um_rem]
    test ecx, ecx
    jz .ok
    cmp ecx, 16                         ; max 16 sectors (8 KB) per BOT xfer
    jbe .rc_ok
    mov ecx, 16
.rc_ok:
    mov [um_cnt], ecx
    call um_zero_cdb
    mov byte [um_cdb + 0], 0x28         ; READ(10)
    mov eax, [um_lba]
    bswap eax
    mov [um_cdb + 2], eax
    mov ax, [um_cnt]
    xchg al, ah
    mov [um_cdb + 7], ax
    mov ecx, [um_cnt]
    shl ecx, 9                          ; * 512
    mov bl, 1
    call um_bot_cmd
    jnc .fail

    mov esi, USB_MSC_BOUNCE
    mov edi, [um_dst]
    mov ecx, [um_cnt]
    shl ecx, 7                          ; dwords
    rep movsd

    mov eax, [um_cnt]
    add [um_lba], eax
    sub [um_rem], eax
    shl eax, 9
    add [um_dst], eax
    jmp .rl
.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; usb_msc_write_sectors: EAX=lba, ECX=count, ESI=src, DL=usb_dev_idx -> CF=1 ok
usb_msc_write_sectors:
    pushad
    mov [um_lba], eax
    mov [um_rem], ecx
    mov [um_src], esi
    mov [um_dev_idx], dl
    movzx eax, dl
    call usb_get_dev
    jnc .fail
    mov [um_dev_ptr], esi

.wl:
    mov ecx, [um_rem]
    test ecx, ecx
    jz .ok
    cmp ecx, 16
    jbe .wc_ok
    mov ecx, 16
.wc_ok:
    mov [um_cnt], ecx
    mov esi, [um_src]
    mov edi, USB_MSC_BOUNCE
    shl ecx, 7
    rep movsd

    call um_zero_cdb
    mov byte [um_cdb + 0], 0x2A         ; WRITE(10)
    mov eax, [um_lba]
    bswap eax
    mov [um_cdb + 2], eax
    mov ax, [um_cnt]
    xchg al, ah
    mov [um_cdb + 7], ax
    mov ecx, [um_cnt]
    shl ecx, 9
    xor bl, bl
    call um_bot_cmd
    jnc .fail

    mov eax, [um_cnt]
    add [um_lba], eax
    sub [um_rem], eax
    shl eax, 9
    add [um_src], eax
    jmp .wl
.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

um_tag:         dd 1
um_dev_idx:     db 0
um_din:         db 0
um_dev_ptr:     dd 0
um_dlen:        dd 0
um_lba:         dd 0
um_rem:         dd 0
um_cnt:         dd 0
um_dst:         dd 0
um_src:         dd 0
um_cdb:         times 16 db 0
um_cbw:         times 32 db 0
um_csw:         times 16 db 0
um_ch_ep:      db 0
um_ch_setup:    times 8 db 0
um_model:       times 28 db 0
