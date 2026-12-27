; ============================================================================
; HackOS Kernel - HackFS v1 Persistent Flat Filesystem (v0.6)
; ============================================================================
; Disk Layout (starting at FS_START_LBA = 1024):
;   LBA 1024       : Superblock (512 B, magic "HACKFS01")
;   LBA 1025..1032 : Directory (8 sectors = 4 KB = 64 x 64-byte entries)
;   LBA 1033..end  : Contiguous file data (allocated in 8-sector / 4 KB units)
;
; Never writes automatically on boot — only mounts if "HACKFS01" is present.
; ============================================================================

FS_START_LBA    equ 1024
FS_DIR_LBA      equ 1025
FS_DIR_SECTS    equ 8
FS_DATA_START   equ 1033
FS_MAX_FILES    equ 64
FS_ENTRY_SZ     equ 64
FS_MAX_SIZE     equ 65536
FS_LARGE_MAX    equ MEDIA_FILE_MAX

; Entry field offsets
FSE_NAME        equ 0                   ; char[32] NUL-terminated
FSE_FLAGS       equ 32                  ; 0=free, 1=user, 3=system/config
FSE_SIZE        equ 36                  ; dd bytes
FSE_START       equ 40                  ; dd start LBA
FSE_ALLOC       equ 44                  ; dd allocated sectors
FSE_DATE        equ 48                  ; dd (year<<16)|(month<<8)|day

; Superblock field offsets
FSS_MAGIC       equ 0                   ; "HACKFS01"
FSS_VER         equ 8                   ; dd 1
FSS_TOTAL       equ 12                  ; dd total sectors
FSS_NEXT_FREE   equ 16                  ; dd next free LBA
FSS_COUNT       equ 20                  ; dd active file count

; ----------------------------------------------------------------------------
; fs_init: non-destructive mount check at boot
; ----------------------------------------------------------------------------
fs_init:
    pushad
    mov byte [fs_mounted], 0
    call ata_init
    cmp byte [ata_present], 1
    jne .done
    cmp dword [ata_sectors], FS_DATA_START + 16
    jb .done

    ; Read superblock at LBA 1024
    mov eax, FS_START_LBA
    mov ecx, 1
    mov edi, FS_SUPER_BUF
    call ata_read_sectors
    jnc .done

    ; Verify magic "HACKFS01" + superblock bounds
    cmp dword [FS_SUPER_BUF + 0], "HACK"
    jne .done
    cmp dword [FS_SUPER_BUF + 4], "FS01"
    jne .done
    cmp dword [FS_SUPER_BUF + FSS_VER], 1
    jne .done
    mov eax, [FS_SUPER_BUF + FSS_NEXT_FREE]
    cmp eax, FS_DATA_START
    jb .done
    cmp eax, [ata_sectors]
    ja .done
    cmp dword [FS_SUPER_BUF + FSS_COUNT], FS_MAX_FILES
    ja .done

    ; Load directory cache (8 sectors -> FS_DIR_BUF)
    mov eax, FS_DIR_LBA
    mov ecx, FS_DIR_SECTS
    mov edi, FS_DIR_BUF
    call ata_read_sectors
    jnc .done

    mov eax, [FS_SUPER_BUF + FSS_NEXT_FREE]
    mov [fs_next_free], eax
    mov eax, [FS_SUPER_BUF + FSS_COUNT]
    mov [fs_file_count], eax
    mov byte [fs_mounted], 1

.done:
    popad
    ret

; ----------------------------------------------------------------------------
; fs_flush_meta: writes superblock + directory back to disk
; ----------------------------------------------------------------------------
fs_flush_meta:
    pushad
    mov eax, [fs_next_free]
    mov [FS_SUPER_BUF + FSS_NEXT_FREE], eax
    mov eax, [fs_file_count]
    mov [FS_SUPER_BUF + FSS_COUNT], eax

    mov eax, FS_START_LBA
    mov ecx, 1
    mov esi, FS_SUPER_BUF
    call ata_write_sectors
    jnc .fail

    mov eax, FS_DIR_LBA
    mov ecx, FS_DIR_SECTS
    mov esi, FS_DIR_BUF
    call ata_write_sectors
    jnc .fail

    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; fs_format: initializes HackFS v1, seeds welcome.txt & index.htm, saves state
; ----------------------------------------------------------------------------
fs_format:
    pushad
    cmp byte [ata_present], 1
    jne .fail
    cmp dword [ata_sectors], FS_DATA_START + 16
    jb .fail

    ; Zero superblock + dir buffer
    mov edi, FS_SUPER_BUF
    xor eax, eax
    mov ecx, 128
    rep stosd
    mov edi, FS_DIR_BUF
    mov ecx, 1024
    rep stosd

    ; Populate superblock
    mov dword [FS_SUPER_BUF + 0], "HACK"
    mov dword [FS_SUPER_BUF + 4], "FS01"
    mov dword [FS_SUPER_BUF + FSS_VER], 1
    mov eax, [ata_sectors]
    mov [FS_SUPER_BUF + FSS_TOTAL], eax
    mov dword [fs_next_free], FS_DATA_START
    mov dword [fs_file_count], 0
    mov byte [fs_mounted], 1

    call fs_flush_meta
    jnc .fail

    ; Seed welcome.txt
    mov esi, str_fn_welcome
    mov edx, str_seed_welcome
    push esi
    mov esi, edx
    call str_len
    mov ecx, eax
    pop esi
    mov bl, 1
    call fs_write_file

    ; Seed index.htm (local retro homepage for Cyber Browser)
    mov esi, str_fn_index
    mov edx, str_seed_index
    push esi
    mov esi, edx
    call str_len
    mov ecx, eax
    pop esi
    mov bl, 1
    call fs_write_file

    ; Persist current Wi-Fi, Wacom, Calendar, and Notes
    call fs_save_all_state

    popad
    stc
    ret
.fail:
    mov byte [fs_mounted], 0
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; fs_find_file: ESI = filename (NUL-terminated, case-insensitive)
; Output: CF=1 -> EDI = entry ptr, EAX = index (0..63); CF=0 if not found
; ----------------------------------------------------------------------------
fs_find_file:
    push ebx
    push ecx
    push edx
    cmp byte [fs_mounted], 1
    jne .nf
    xor ecx, ecx
    mov edi, FS_DIR_BUF
.l:
    cmp ecx, FS_MAX_FILES
    jae .nf
    cmp byte [edi + FSE_FLAGS], 0
    je .nx
    call str_icmp_exact
    jc .found
.nx:
    add edi, FS_ENTRY_SZ
    inc ecx
    jmp .l
.found:
    mov eax, ecx
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.nf:
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; Exact case-insensitive equality for NUL-terminated ESI vs EDI
str_icmp_exact:
    push eax
    push ebx
    push esi
    push edi
.l:
    mov al, [esi]
    mov bl, [edi]
    cmp al, 'A'
    jb .a_ok
    cmp al, 'Z'
    ja .a_ok
    add al, 32
.a_ok:
    cmp bl, 'A'
    jb .b_ok
    cmp bl, 'Z'
    ja .b_ok
    add bl, 32
.b_ok:
    cmp al, bl
    jne .no
    test al, al
    jz .yes
    inc esi
    inc edi
    jmp .l
.yes:
    pop edi
    pop esi
    pop ebx
    pop eax
    stc
    ret
.no:
    pop edi
    pop esi
    pop ebx
    pop eax
    clc
    ret

; ----------------------------------------------------------------------------
; fs_read_file: ESI = name, EDI = dst, ECX = max_bytes
; Output: CF=1, EAX = bytes_read (NUL-terminated if bytes_read < max_bytes)
; ----------------------------------------------------------------------------
fs_read_file:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp
    mov [fs_tmp_dst], edi
    mov [fs_tmp_max], ecx

    call fs_find_file
    jnc .fail
    mov ebx, [edi + FSE_SIZE]           ; file size
    mov eax, [edi + FSE_START]          ; start LBA
    mov ecx, [edi + FSE_ALLOC]          ; sectors allocated
    cmp ecx, 128
    jbe .sc_ok
    mov ecx, 128
.sc_ok:
    push ebx
    mov edi, FS_IO_BUF
    call ata_read_sectors
    pop ebx
    jnc .fail

    ; Clamp bytes to 64 KB FS_IO_BUF then caller max_bytes
    mov ecx, ebx
    cmp ecx, 65536
    jbe .bs_ok
    mov ecx, 65536
.bs_ok:
    cmp ecx, [fs_tmp_max]
    jbe .cl_ok
    mov ecx, [fs_tmp_max]
.cl_ok:
    mov esi, FS_IO_BUF
    mov edi, [fs_tmp_dst]
    push ecx
    rep movsb
    pop eax
    ; NUL-terminate if space remains
    cmp eax, [fs_tmp_max]
    jae .no_nul
    mov byte [edi], 0
.no_nul:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret

.fail:
    xor eax, eax
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; ----------------------------------------------------------------------------
; fs_write_large / fs_write_file:
;   ESI = name, EDX = src, ECX = len (<=FS_LARGE_MAX), BL = flags (1/3)
; Streams directly in 64-sector (32 KB) ATA PIO chunks (tail via FS_IO_BUF).
; Only commits fs_next_free / fs_file_count AFTER ATA writes succeed.
; ----------------------------------------------------------------------------
fs_write_large:
fs_write_file:
    pushad
    cmp byte [fs_mounted], 1
    jne .fail
    cmp ecx, FS_LARGE_MAX
    ja .fail
    mov [fs_tmp_name], esi
    mov [fs_tmp_src], edx
    mov [fs_tmp_len], ecx
    mov [fs_tmp_flags], bl
    mov byte [fs_tmp_is_new], 0
    mov eax, [fs_next_free]
    mov [fs_tmp_new_next], eax

    ; Compute needed sectors rounded up to multiple of 8 (4 KB min)
    mov eax, ecx
    add eax, 511
    shr eax, 9                          ; ceil(len / 512)
    test eax, eax
    jnz .nz_sec
    mov eax, 1
.nz_sec:
    add eax, 7
    and eax, ~7                         ; round up to 8-sector (4 KB) chunk
    mov [fs_tmp_need], eax

    ; Existing entry?
    call fs_find_file
    jnc .new_entry
    mov [fs_tmp_entry], edi
    mov eax, [edi + FSE_ALLOC]
    cmp eax, [fs_tmp_need]
    jb .realloc
    mov eax, [edi + FSE_START]
    mov [fs_tmp_lba], eax
    mov eax, [edi + FSE_ALLOC]
    mov [fs_tmp_need], eax
    jmp .write_data

.realloc:
    mov eax, [fs_tmp_need]
    mov dword [fs_tmp_entry], 0
    call fs_find_free_gap
    jnc .fail
    mov [fs_tmp_lba], eax
    add eax, [fs_tmp_need]
    cmp eax, [fs_next_free]
    jbe .re_nn_ok
    mov [fs_tmp_new_next], eax
.re_nn_ok:
    jmp .write_data

.new_entry:
    ; Find first free directory slot
    mov edi, FS_DIR_BUF
    xor ecx, ecx
.find_slot:
    cmp ecx, FS_MAX_FILES
    jae .fail
    cmp byte [edi + FSE_FLAGS], 0
    je .got_slot
    add edi, FS_ENTRY_SZ
    inc ecx
    jmp .find_slot
.got_slot:
    mov [fs_tmp_entry], edi
    mov eax, [fs_tmp_need]
    push dword [fs_tmp_entry]
    mov dword [fs_tmp_entry], 0
    call fs_find_free_gap
    pop dword [fs_tmp_entry]
    jnc .fail
    mov [fs_tmp_lba], eax
    add eax, [fs_tmp_need]
    cmp eax, [fs_next_free]
    jbe .ne_nn_ok
    mov [fs_tmp_new_next], eax
.ne_nn_ok:
    mov byte [fs_tmp_is_new], 1

.write_data:
    ; Stream full 512-byte sectors directly from src in chunks up to 64 sectors
    mov ebx, [fs_tmp_lba]               ; current LBA
    mov esi, [fs_tmp_src]               ; current src ptr
    mov edx, [fs_tmp_len]
    shr edx, 9                          ; full sectors remaining
.wr_chunk:
    test edx, edx
    jz .wr_tail
    mov ecx, edx
    cmp ecx, 64
    jbe .wr_do
    mov ecx, 64
.wr_do:
    push edx
    push ebx
    push esi
    mov eax, ebx
    call ata_write_sectors
    pop esi
    pop ebx
    pop edx
    jnc .fail
    add ebx, ecx
    sub edx, ecx
    shl ecx, 9
    add esi, ecx
    jmp .wr_chunk

.wr_tail:
    ; Write final partial sector (or 1 zeroed sector if len == 0) via FS_IO_BUF
    mov ecx, [fs_tmp_len]
    and ecx, 511
    test ecx, ecx
    jnz .do_tail
    cmp dword [fs_tmp_len], 0
    jne .commit_meta
.do_tail:
    push ecx
    push esi
    mov edi, FS_IO_BUF
    xor eax, eax
    mov ecx, 128
    rep stosd
    pop esi
    pop ecx
    test ecx, ecx
    jz .fl_tail
    mov edi, FS_IO_BUF
    rep movsb
.fl_tail:
    mov eax, ebx
    mov ecx, 1
    mov esi, FS_IO_BUF
    call ata_write_sectors
    jnc .fail

.commit_meta:
    mov eax, [fs_tmp_new_next]
    mov [fs_next_free], eax
    cmp byte [fs_tmp_is_new], 1
    jne .pop_ent
    inc dword [fs_file_count]
.pop_ent:

    ; Populate directory entry
    mov edi, [fs_tmp_entry]
    push edi
    xor eax, eax
    mov ecx, FS_ENTRY_SZ / 4
    rep stosd
    pop edi
    mov esi, [fs_tmp_name]
    push edi
    mov ecx, 31
.ncp:
    lodsb
    test al, al
    jz .ncp_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .ncp
.ncp_d:
    mov byte [edi], 0
    pop edi

    mov al, [fs_tmp_flags]
    mov [edi + FSE_FLAGS], al
    mov eax, [fs_tmp_len]
    mov [edi + FSE_SIZE], eax
    mov eax, [fs_tmp_lba]
    mov [edi + FSE_START], eax
    mov eax, [fs_tmp_need]
    mov [edi + FSE_ALLOC], eax

    ; Pack RTC date: (year << 16) | (month << 8) | day
    mov eax, [rtc_year]
    shl eax, 16
    mov ah, [rtc_month]
    mov al, [rtc_day]
    mov [edi + FSE_DATE], eax

    call fs_flush_meta
    jnc .fail
    popad
    stc
    ret

.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; fs_find_free_gap: finds first contiguous free gap in HackFS data area
;   Input:  EAX = needed sectors, [fs_tmp_entry] = optional entry ptr to ignore
;   Output: CF=1, EAX = start LBA; CF=0 if disk full
; ----------------------------------------------------------------------------
fs_find_free_gap:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    mov ebx, eax                        ; ebx = needed sectors
    mov eax, FS_DATA_START              ; eax = candidate start LBA
.restart:
    mov edx, eax
    add edx, ebx                        ; edx = candidate end LBA (exclusive)
    cmp edx, [ata_sectors]
    ja .full
    mov edi, FS_DIR_BUF
    xor ecx, ecx
.scan:
    cmp ecx, FS_MAX_FILES
    jae .found
    cmp byte [edi + FSE_FLAGS], 0
    je .next
    cmp edi, [fs_tmp_entry]
    je .next
    ; Overlap check: cand_start < ent_end && ent_start < cand_end
    mov esi, [edi + FSE_START]          ; ent_start
    cmp esi, edx
    jae .next
    add esi, [edi + FSE_ALLOC]          ; ent_end
    cmp eax, esi
    jae .next
    ; Overlaps! Advance candidate to ent_end and restart scan
    mov eax, esi
    jmp .restart
.next:
    add edi, FS_ENTRY_SZ
    inc ecx
    jmp .scan
.found:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.full:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; ----------------------------------------------------------------------------
; fs_delete_file: ESI = filename -> CF=1 on success
; ----------------------------------------------------------------------------
fs_delete_file:
    pushad
    call fs_find_file
    jnc .fail
    mov byte [edi + FSE_FLAGS], 0
    mov byte [edi + 0], 0
    cmp dword [fs_file_count], 0
    je .recomp_nf
    dec dword [fs_file_count]
.recomp_nf:
    ; Recompute fs_next_free = max(FS_DATA_START, max(ent.start + ent.alloc))
    mov eax, FS_DATA_START
    mov edi, FS_DIR_BUF
    xor ecx, ecx
.rn_l:
    cmp ecx, FS_MAX_FILES
    jae .rn_d
    cmp byte [edi + FSE_FLAGS], 0
    je .rn_nx
    mov ebx, [edi + FSE_START]
    add ebx, [edi + FSE_ALLOC]
    cmp ebx, eax
    jbe .rn_nx
    mov eax, ebx
.rn_nx:
    add edi, FS_ENTRY_SZ
    inc ecx
    jmp .rn_l
.rn_d:
    mov [fs_next_free], eax
.fl:
    call fs_flush_meta
    jnc .fail
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; OS State Persistence (all safely no-op if fs_mounted == 0)
; ----------------------------------------------------------------------------
fs_save_wifi:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    ; Format "<ssid>\n<pass>\n" into fs_cfg_buf
    mov edi, fs_cfg_buf
    mov esi, wifi_ssid
    call copy_z_adv
    mov byte [edi], 10
    inc edi
    mov esi, wifi_pass
    call copy_z_adv
    mov byte [edi], 10
    inc edi
    mov byte [edi], 0
    sub edi, fs_cfg_buf
    mov ecx, edi
    mov esi, str_fn_wifi
    mov edx, fs_cfg_buf
    mov bl, 3
    call fs_write_file
.done:
    popad
    ret

fs_save_wacom:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov edi, fs_cfg_buf
    mov dword [edi + 0],  "WCAL"
    mov eax, [pen_cal_min_x]
    mov [edi + 4], eax
    mov eax, [pen_cal_max_x]
    mov [edi + 8], eax
    mov eax, [pen_cal_min_y]
    mov [edi + 12], eax
    mov eax, [pen_cal_max_y]
    mov [edi + 16], eax
    mov al, [pen_swap_xy]
    mov [edi + 20], al
    mov al, [pen_flip_x]
    mov [edi + 21], al
    mov al, [pen_flip_y]
    mov [edi + 22], al
    mov al, [pen_calibrated]
    mov [edi + 23], al
    mov esi, str_fn_wacom
    mov edx, fs_cfg_buf
    mov ecx, 24
    mov bl, 3
    call fs_write_file
.done:
    popad
    ret

fs_save_calendar:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov esi, str_fn_cal
    mov edx, CAL_EVENTS_V2_ADDR
    mov ecx, 32768
    mov bl, 3
    call fs_write_file
.done:
    popad
    ret

fs_save_gcal:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov edi, fs_gcal_buf
    call gcal_serialize_cfg
    test eax, eax
    jz .done
    mov esi, str_fn_gcal
    mov edx, fs_gcal_buf
    mov ecx, eax
    mov bl, 3
    call fs_write_file
.done:
    popad
    ret

fs_load_gcal:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov esi, str_fn_gcal
    mov edi, fs_gcal_buf
    mov ecx, 2047
    call fs_read_file
    jnc .done
    test eax, eax
    jz .done
    mov esi, fs_gcal_buf
    call gcal_parse_cfg
.done:
    popad
    ret

fs_save_notes:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov esi, note_filename
    cmp byte [esi], 0
    jne .sn_ok
    mov esi, str_fn_notes
.sn_ok:
    mov edx, NOTE_BUF_ADDR
    mov ecx, [note_len]
    mov bl, 1
    call fs_write_file
    jnc .done
    mov byte [note_dirty], 0
    call note_update_title
.done:
    popad
    ret

fs_save_ui:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov edi, fs_cfg_buf
    mov dword [edi + 0], "UI95"
    mov al, [theme_id]
    mov [edi + 4], al
    mov al, [desktop_wp_id]
    mov [edi + 5], al
    mov al, [opt_shadows]
    mov [edi + 6], al
    mov al, [opt_scanlines]
    mov [edi + 7], al
    mov esi, str_fn_ui
    mov edx, fs_cfg_buf
    mov ecx, 8
    mov bl, 3
    call fs_write_file
.done:
    popad
    ret

fs_save_buttons:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov edi, fs_cfg_buf
    mov dword [edi + 0], "BTN1"
    add edi, 4
    mov esi, BTN_RAM_BASE
    mov ecx, BTN_MAX_SLOTS * BTN_SLOT_SZ
    rep movsb
    mov esi, str_fn_buttons
    mov edx, fs_cfg_buf
    mov ecx, 4 + (BTN_MAX_SLOTS * BTN_SLOT_SZ)
    mov bl, 3
    call fs_write_file
.done:
    popad
    ret

fs_load_buttons:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov esi, str_fn_buttons
    mov edi, fs_cfg_buf
    mov ecx, 4 + (BTN_MAX_SLOTS * BTN_SLOT_SZ)
    call fs_read_file
    jnc .done
    cmp eax, 4 + (BTN_MAX_SLOTS * BTN_SLOT_SZ)
    jb .done
    cmp dword [fs_cfg_buf + 0], "BTN1"
    jne .done
    mov esi, fs_cfg_buf + 4
    mov edi, BTN_RAM_BASE
    mov ecx, BTN_MAX_SLOTS * BTN_SLOT_SZ
    rep movsb
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; fs_read_large: reads files >64 KB directly in 64-sector (32 KB) ATA chunks
;   Input:  ESI = filename, EDI = dst buffer, ECX = max_bytes
;   Output: CF=1 on success, EAX = bytes read (clamped to max_bytes)
; ----------------------------------------------------------------------------
fs_read_large:
    pushad
    mov [fs_tmp_dst], edi
    mov [fs_tmp_max], ecx
    cmp byte [fs_mounted], 1
    jne .fail
    call fs_find_file
    jnc .fail

    mov eax, [edi + FSE_SIZE]
    cmp eax, [fs_tmp_max]
    jbe .sz_ok
    mov eax, [fs_tmp_max]
.sz_ok:
    mov [fs_tmp_len], eax               ; total bytes to return
    test eax, eax
    jz .done_ok

    ; Sectors needed = (bytes + 511) / 512
    add eax, 511
    shr eax, 9                          ; ECX = total sectors
    mov ebx, [edi + FSE_START]          ; current LBA
    mov edi, [fs_tmp_dst]               ; dst pointer
    mov edx, eax                        ; remaining sectors
.chunk_loop:
    test edx, edx
    jz .done_ok
    mov ecx, edx
    cmp ecx, 64
    jbe .do_rd
    mov ecx, 64
.do_rd:
    push edx
    push ebx
    push edi
    mov eax, ebx
    call ata_read_sectors
    pop edi
    pop ebx
    pop edx
    jnc .fail
    add ebx, ecx
    sub edx, ecx
    shl ecx, 9
    add edi, ecx
    jmp .chunk_loop

.done_ok:
    mov eax, [fs_tmp_len]
    mov [esp + 28], eax                 ; return EAX through popad
    popad
    stc
    ret
.fail:
    popad
    xor eax, eax
    clc
    ret

fs_save_smb:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov edi, fs_cfg_buf
    mov esi, smb_host
    call copy_z_adv
    mov byte [edi], 10
    inc edi
    mov esi, smb_share
    call copy_z_adv
    mov byte [edi], 10
    inc edi
    mov esi, smb_user
    call copy_z_adv
    mov byte [edi], 10
    inc edi
    mov esi, smb_pass
    call copy_z_adv
    mov byte [edi], 10
    inc edi
    mov byte [edi], 0
    sub edi, fs_cfg_buf
    mov ecx, edi
    mov esi, str_fn_smb
    mov edx, fs_cfg_buf
    mov bl, 3
    call fs_write_file
.done:
    popad
    ret

fs_load_smb:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov esi, str_fn_smb
    mov edi, fs_cfg_buf
    mov ecx, 250
    call fs_read_file
    jnc .done
    mov byte [fs_cfg_buf + eax], 0
    mov esi, fs_cfg_buf
    mov edi, smb_host
    call .rd_line
    mov edi, smb_share
    call .rd_line
    mov edi, smb_user
    call .rd_line
    mov edi, smb_pass
    call .rd_line
.done:
    popad
    ret
.rd_line:
    mov ecx, 46
.rl_l:
    lodsb
    test al, al
    jz .rl_d
    cmp al, 10
    je .rl_d
    cmp al, 13
    je .rl_l
    test ecx, ecx
    jz .rl_l
    mov [edi], al
    inc edi
    dec ecx
    jmp .rl_l
.rl_d:
    mov byte [edi], 0
    ret

fs_save_all_state:
    call fs_save_wifi
    call fs_save_wacom
    call fs_save_calendar
    call fs_save_notes
    call fs_save_ui
    call fs_save_buttons
    cmp byte [smb_host], 0
    je .sg_chk_gem
    call fs_save_smb
.sg_chk_gem:
    cmp dword [gem_key_len], 0
    je .sg_gcal
    call gem_save_key
.sg_gcal:
    cmp byte [gcal_mode], 0
    jne .sg_do_gcal
    cmp byte [gcal_url], 0
    jne .sg_do_gcal
    cmp byte [gcal_cid], 0
    je .sg_done
.sg_do_gcal:
    call fs_save_gcal
.sg_done:
    ret

fs_load_all_state:
    pushad
    cmp byte [fs_mounted], 1
    jne .done

    ; 1. Load wifi.cfg ("<ssid>\n<pass>\n")
    mov esi, str_fn_wifi
    mov edi, fs_cfg_buf
    mov ecx, 120
    call fs_read_file
    jnc .try_wacom
    mov esi, fs_cfg_buf
    mov edi, wifi_ssid
    xor ecx, ecx
.lw_s:
    lodsb
    test al, al
    jz .try_wacom
    cmp al, 10
    je .lw_sd
    cmp al, 13
    je .lw_s
    cmp ecx, 32
    jae .lw_s
    mov [edi], al
    inc edi
    inc ecx
    jmp .lw_s
.lw_sd:
    test ecx, ecx
    jz .try_wacom
    mov byte [edi], 0
    mov [wifi_ssid_len], ecx
    mov edi, wifi_pass
    xor ecx, ecx
.lw_p:
    lodsb
    test al, al
    jz .lw_pd
    cmp al, 10
    je .lw_pd
    cmp al, 13
    je .lw_p
    cmp ecx, 63
    jae .lw_p
    mov [edi], al
    inc edi
    inc ecx
    jmp .lw_p
.lw_pd:
    mov byte [edi], 0
    mov [wifi_pass_len], ecx
    ; Only recompute 4096-iter PBKDF2 if loaded creds differ from default Barnlink/cedargrove
    cmp dword [wifi_ssid_len], 8
    jne .recomp_pmk
    cmp dword [wifi_pass_len], 10
    jne .recomp_pmk
    cmp dword [wifi_ssid + 0], "Barn"
    jne .recomp_pmk
    cmp dword [wifi_ssid + 4], "link"
    jne .recomp_pmk
    cmp dword [wifi_pass + 0], "ceda"
    jne .recomp_pmk
    cmp dword [wifi_pass + 4], "rgro"
    jne .recomp_pmk
    cmp word [wifi_pass + 8], "ve"
    je .try_wacom
.recomp_pmk:
    call wifi_recompute_pmk

.try_wacom:
    mov esi, str_fn_wacom
    mov edi, fs_cfg_buf
    mov ecx, 24
    call fs_read_file
    jnc .try_cal
    cmp eax, 24
    jb .try_cal
    cmp dword [fs_cfg_buf + 0], "WCAL"
    jne .try_cal
    mov eax, [fs_cfg_buf + 4]
    mov [pen_cal_min_x], eax
    mov eax, [fs_cfg_buf + 8]
    mov [pen_cal_max_x], eax
    mov eax, [fs_cfg_buf + 12]
    mov [pen_cal_min_y], eax
    mov eax, [fs_cfg_buf + 16]
    mov [pen_cal_max_y], eax
    mov al, [fs_cfg_buf + 20]
    mov [pen_swap_xy], al
    mov al, [fs_cfg_buf + 21]
    mov [pen_flip_x], al
    mov al, [fs_cfg_buf + 22]
    mov [pen_flip_y], al
    mov al, [fs_cfg_buf + 23]
    mov [pen_calibrated], al

.try_cal:
    mov esi, str_fn_cal
    mov edi, CAL_EVENTS_V2_ADDR
    mov ecx, 32768
    call fs_read_file
    jnc .try_gcal
    cmp eax, 32768
    je .try_gcal
    cmp eax, 4096
    jne .try_gcal
    ; Migrate legacy 64 x 64B calendar.dat -> CAL_EVENTS_V2_ADDR (128 x 256B)
    mov esi, CAL_EVENTS_V2_ADDR
    mov edi, CAL_EVENTS_ADDR
    mov ecx, 1024
    rep movsd
    mov edi, CAL_EVENTS_V2_ADDR
    xor eax, eax
    mov ecx, 8192
    rep stosd
    mov esi, CAL_EVENTS_ADDR
    mov edx, 64
.mig_l:
    cmp byte [esi + 4], 1
    jne .mig_nx
    movzx eax, word [esi + 0]
    movzx ebx, byte [esi + 2]
    movzx ecx, byte [esi + 3]
    push esi
    add esi, 8
    call cal_add_event_simple
    pop esi
.mig_nx:
    add esi, 64
    dec edx
    jnz .mig_l

.try_gcal:
    call fs_load_gcal

.try_notes:
    call note_load_from_fs

.try_ui:
    mov esi, str_fn_ui
    mov edi, fs_cfg_buf
    mov ecx, 8
    call fs_read_file
    jnc .try_buttons
    cmp eax, 8
    jb .try_buttons
    cmp dword [fs_cfg_buf + 0], "UI95"
    jne .try_buttons
    mov al, [fs_cfg_buf + 4]
    cmp al, 2
    ja .ui_wp
    mov [theme_id], al
.ui_wp:
    mov al, [fs_cfg_buf + 5]
    cmp al, 3
    ja .ui_opt
    mov [desktop_wp_id], al
.ui_opt:
    mov al, [fs_cfg_buf + 6]
    and al, 1
    mov [opt_shadows], al
    mov al, [fs_cfg_buf + 7]
    and al, 1
    mov [opt_scanlines], al
    call gui_apply_theme

.try_buttons:
    call fs_load_buttons
    call fs_load_smb
    call assoc_load

.done:
    popad
    ret

; ----------------------------------------------------------------------------
; HackFS State & Seed Data
; ----------------------------------------------------------------------------
fs_mounted:     db 0
fs_next_free:   dd FS_DATA_START
fs_file_count:  dd 0

fs_tmp_dst:     dd 0
fs_tmp_max:     dd 0
fs_tmp_name:    dd 0
fs_tmp_src:     dd 0
fs_tmp_len:     dd 0
fs_tmp_flags:   db 0
fs_tmp_need:    dd 0
fs_tmp_lba:      dd 0
fs_tmp_entry:    dd 0
fs_tmp_new_next: dd 0
fs_tmp_is_new:   db 0

str_fn_welcome: db "welcome.txt", 0
str_fn_index:   db "index.htm", 0
str_fn_wifi:    db "wifi.cfg", 0
str_fn_wacom:   db "wacom.cal", 0
str_fn_cal:     db "calendar.dat", 0
str_fn_gcal:    db "gcal.cfg", 0
str_fn_notes:   db "notes.txt", 0
str_fn_ui:      db "ui.cfg", 0
str_fn_buttons: db "buttons.cfg", 0
str_fn_smb:     db "smb.cfg", 0

str_seed_welcome:
    db "Welcome to HackOS v0.6 (HackFS v1)!", 10
    db "Your files, Wi-Fi config, Wacom calibration,", 10
    db "Calendar events, and Notes persist across reboots.", 10, 0

str_seed_index:
    db "<html><head><title>HackFS Home</title></head><body>"
    db "<h1>HackOS v0.6 Local Web</h1><hr>"
    db "<p>This page was loaded directly from <b>HackFS v1</b> on ATA/IDE storage!</p>"
    db "<ul><li>Edit it in <b>Notepad</b> or click <b>HTML</b> above.</li>"
    db "<li>Browse live web: <a>http://frogfind.com</a> or <a>http://68k.news</a></li></ul>"
    db "</body></html>", 0
