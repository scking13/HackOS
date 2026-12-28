; ============================================================================
; HackOS 95 - Disk Information & Management System (v0.20)
; ============================================================================
; Lives in System Diagnostics Tab 5 ("Disks") and powers Terminal `diskinfo`,
; `lsblk`, and `mount` commands.
; High-RAM arena: DISK_RAM_BASE (0x007C0000, 64 KB)
;   +0x0000: DISK_INFO_TBL   (4 x 256 B per-drive partition/volume/test info)
;   +0x2000: DISK_IO_SCRATCH (32 KB = 64 sectors isolated bounce buffer)
; ============================================================================

DISK_INFO_TBL       equ (DISK_RAM_BASE + 0x0000)
DISK_IO_SCRATCH     equ (DISK_RAM_BASE + 0x2000)

DI_SZ               equ 256
DI_MBR_VALID        equ 0x00            ; db (0/1)
DI_IS_GPT           equ 0x01            ; db (0/1)
DI_PART_CNT         equ 0x02            ; db (0..4)
DI_FS_TYPE          equ 0x03            ; db (0=raw, 1=FAT32, 2=other part, 3=ATAPI)
DI_NUM_FATS         equ 0x04            ; db
DI_USED_PCT         equ 0x05            ; db (0..100)
DI_VER_STAT         equ 0x06            ; db (0=none, 1=PASS, 2=FAIL)
DI_FLUSH_STAT       equ 0x07            ; db (0=none, 1=OK, 2=ERR)
DI_PART_LBA         equ 0x08            ; dd
DI_CLUS_BYTES       equ 0x0C            ; dd
DI_TOT_KB           equ 0x10            ; dd
DI_FREE_KB          equ 0x14            ; dd
DI_VOL_SERIAL       equ 0x18            ; dd
DI_VER_SECS         equ 0x1C            ; dd
DI_BENCH_KBS        equ 0x20            ; dd
DI_VOL_LABEL        equ 0x24            ; 16 B NUL-terminated trimmed
DI_OEM_ID           equ 0x34            ; 12 B NUL-terminated trimmed
DI_PARTS            equ 0x40            ; 4 x 20 B MBR partition entries

DP_SZ               equ 20
DP_BOOT             equ 0x00            ; db
DP_TYPE             equ 0x01            ; db
DP_FLAGS            equ 0x02            ; db (bit0=active)
DP_START            equ 0x04            ; dd
DP_SECS             equ 0x08            ; dd
DP_SIZE_MB          equ 0x0C            ; dd
DP_FREE_KB          equ 0x10            ; dd

; ----------------------------------------------------------------------------
; disk_mgr_init: zeroes metadata arena and scans all discovered drives
; ----------------------------------------------------------------------------
disk_mgr_init:
    pushad
    mov edi, DISK_INFO_TBL
    xor eax, eax
    mov ecx, (ATA_MAX_DRIVES * DI_SZ) / 4
    rep stosd
    mov byte [dm_sel_drive], 0
    mov byte [dm_subtab], 0
    mov byte [dm_fmt_arm], 0
    mov byte [dm_inst_arm], 0
    mov dword [dm_status_buf], 0
    call disk_mgr_scan_all
    popad
    ret

disk_mgr_disarm:
    mov byte [dm_fmt_arm], 0
    mov byte [dm_inst_arm], 0
    ret

; ----------------------------------------------------------------------------
; dm_trim_copy: copies ECX ASCII bytes from ESI -> EDI, sanitizes, trims
;               trailing spaces, NUL-terminates.
; ----------------------------------------------------------------------------
dm_trim_copy:
    pushad
    mov ebp, edi
.cp:
    test ecx, ecx
    jz .cp_d
    lodsb
    cmp al, 0x20
    jb .sp
    cmp al, 0x7E
    jbe .ok
.sp:
    mov al, ' '
.ok:
    mov [edi], al
    inc edi
    dec ecx
    jmp .cp
.cp_d:
    mov byte [edi], 0
    dec edi
.tr:
    cmp edi, ebp
    jb .done
    cmp byte [edi], ' '
    jne .done
    mov byte [edi], 0
    dec edi
    jmp .tr
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; dm_fmt_drive_tag: AL=index (0..3) -> writes "hdX" or "cdX" into EDI (no NUL)
; ----------------------------------------------------------------------------
dm_fmt_drive_tag:
    push eax
    push esi
    movzx esi, al
    imul esi, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_ATAPI
    je .cd
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    je .usb
    mov word [edi], 'hd'
    jmp .num
.usb:
    mov word [edi], 'us'
    mov al, [esi + AD_ROLE]
    jmp .num
.cd:
    mov word [edi], 'cd'
.num:
    add al, '0'
    mov [edi + 2], al
    add edi, 3
    pop esi
    pop eax
    ret

; ----------------------------------------------------------------------------
; dm_fmt_size_mb: EAX=size_mb -> formats "36 MB" or "40.0 GB" into EDI
; ----------------------------------------------------------------------------
dm_fmt_size_mb:
    pushad
    cmp eax, 1024
    jae .gb
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov dword [edi], ' MB'
    mov byte [edi + 3], 0
    popad
    ret
.gb:
    ; tenths = (size_mb * 10) / 1024
    mov ebx, 10
    mul ebx
    shr eax, 10
    xor edx, edx
    mov ebx, 10
    div ebx                             ; EAX=int GB, EDX=tenths
    push edx
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], '.'
    inc edi
    pop edx
    add dl, '0'
    mov [edi], dl
    inc edi
    mov dword [edi], ' GB'
    mov byte [edi + 3], 0
    popad
    ret

; ----------------------------------------------------------------------------
; dm_ch_short: ESI = ata_drive_table entry -> ESI = "PRI-M"/"PRI-S"/"SEC-M"/"SEC-S"
; ----------------------------------------------------------------------------
dm_ch_short:
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    jne .not_u
    mov esi, str_dm_usb
    ret
.not_u:
    cmp byte [esi + AD_CHANNEL], 0
    jne .sec
    cmp byte [esi + AD_ROLE], 0
    jne .ps
    mov esi, str_dm_pm
    ret
.ps:
    mov esi, str_dm_ps
    ret
.sec:
    cmp byte [esi + AD_ROLE], 0
    jne .ss
    mov esi, str_dm_sm
    ret
.ss:
    mov esi, str_dm_ss
    ret

dm_ch_long:
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    jne .not_ul
    mov esi, str_dm_usbl
    ret
.not_ul:
    cmp byte [esi + AD_CHANNEL], 0
    jne .sec
    cmp byte [esi + AD_ROLE], 0
    jne .ps
    mov esi, str_dm_pml
    ret
.ps:
    mov esi, str_dm_psl
    ret
.sec:
    cmp byte [esi + AD_ROLE], 0
    jne .ss
    mov esi, str_dm_sml
    ret
.ss:
    mov esi, str_dm_ssl
    ret

; ----------------------------------------------------------------------------
; dm_part_type_name: AL = MBR partition type -> ESI = friendly string
; ----------------------------------------------------------------------------
dm_part_type_name:
    cmp al, 0x00
    jne .t1
    mov esi, str_pt_empty
    ret
.t1: cmp al, 0x05
    je .t_ext
    cmp al, 0x0F
    jne .t2
.t_ext:
    mov esi, str_pt_ext
    ret
.t2: cmp al, 0x06
    je .t_f16
    cmp al, 0x0E
    jne .t3
.t_f16:
    mov esi, str_pt_f16
    ret
.t3: cmp al, 0x07
    jne .t4
    mov esi, str_pt_ntfs
    ret
.t4: cmp al, 0x0B
    jne .t5
    mov esi, str_pt_f32
    ret
.t5: cmp al, 0x0C
    jne .t6
    mov esi, str_pt_f32l
    ret
.t6: cmp al, 0x82
    jne .t7
    mov esi, str_pt_swap
    ret
.t7: cmp al, 0x83
    jne .t8
    mov esi, str_pt_lnx
    ret
.t8: cmp al, 0xEE
    jne .t_oth
    mov esi, str_pt_gpt
    ret
.t_oth:
    mov esi, str_pt_other
    ret

; ----------------------------------------------------------------------------
; disk_mgr_scan_all: scans MBR, BPB, FSInfo & SMART for all connected drives
; ----------------------------------------------------------------------------
disk_mgr_scan_all:
    pushad
    movzx eax, byte [ata_cur_drive]
    push eax                            ; save active drive

    xor ecx, ecx
.drv_loop:
    movzx eax, byte [ata_drive_count]
    cmp ecx, eax
    jae .scan_done

    push ecx
    imul edi, ecx, DI_SZ
    add edi, DISK_INFO_TBL

    ; Preserve prior test results across rescan
    mov al, [edi + DI_VER_STAT]
    mov ah, [edi + DI_FLUSH_STAT]
    push eax
    mov eax, [edi + DI_VER_SECS]
    push eax
    mov eax, [edi + DI_BENCH_KBS]
    push eax

    ; Zero entry
    push edi
    xor eax, eax
    push ecx
    mov ecx, DI_SZ / 4
    rep stosd
    pop ecx
    pop edi

    ; Restore test results
    pop eax
    mov [edi + DI_BENCH_KBS], eax
    pop eax
    mov [edi + DI_VER_SECS], eax
    pop eax
    mov [edi + DI_VER_STAT], al
    mov [edi + DI_FLUSH_STAT], ah

    imul esi, ecx, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_ATAPI
    jne .chk_hdd
    mov byte [edi + DI_FS_TYPE], 3
    push esi
    push edi
    mov esi, str_dm_optical
    add edi, DI_VOL_LABEL
    mov ecx, 15
    call sys_copy_bounded
    pop edi
    pop esi
    jmp .drv_next

.chk_hdd:
    cmp byte [esi + AD_TYPE], ATA_TYPE_HDD
    je .scan_blk
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    jne .drv_next
.scan_blk:
    mov eax, ecx
    call ata_select_drive
    jnc .drv_next

    ; Read MBR (LBA 0) into DISK_IO_SCRATCH
    xor eax, eax
    mov ecx, 1
    push edi
    mov edi, DISK_IO_SCRATCH
    call ata_read_sectors
    pop edi
    jnc .do_smart

    cmp word [DISK_IO_SCRATCH + 510], 0xAA55
    jne .do_smart
    mov byte [edi + DI_MBR_VALID], 1

    ; Parse all 4 MBR partition entries
    mov [dm_fat_part_lba], dword 0
    push esi
    mov esi, DISK_IO_SCRATCH + 0x1BE
    lea ebx, [edi + DI_PARTS]
    xor ecx, ecx
.pt_loop:
    mov al, [esi + 4]                   ; partition type
    test al, al
    jz .pt_nx
    mov edx, [esi + 12]                 ; sector count
    test edx, edx
    jz .pt_nx
    inc byte [edi + DI_PART_CNT]
    mov [ebx + DP_TYPE], al
    mov ah, [esi + 0]                   ; boot flag
    mov [ebx + DP_BOOT], ah
    cmp ah, 0x80
    jne .pt_na
    or byte [ebx + DP_FLAGS], 1
.pt_na:
    mov eax, [esi + 8]                  ; start LBA
    mov [ebx + DP_START], eax
    mov [ebx + DP_SECS], edx
    shr edx, 11                         ; /2048 -> MB
    mov [ebx + DP_SIZE_MB], edx
    mov al, [esi + 4]
    cmp al, 0xEE
    jne .pt_nf32
    mov byte [edi + DI_IS_GPT], 1
    jmp .pt_nx
.pt_nf32:
    cmp al, 0x0C
    je .pt_f32
    cmp al, 0x0B
    jne .pt_nx
.pt_f32:
    cmp dword [dm_fat_part_lba], 0
    jne .pt_nx
    mov eax, [esi + 8]
    mov [dm_fat_part_lba], eax
.pt_nx:
    add esi, 16
    add ebx, DP_SZ
    inc ecx
    cmp ecx, 4
    jb .pt_loop
    pop esi

    mov eax, [dm_fat_part_lba]
    test eax, eax
    jnz .probe_bpb
    ; Check superfloppy FAT32 BPB directly at LBA 0
    cmp word [DISK_IO_SCRATCH + 11], 512
    jne .no_sf
    cmp byte [DISK_IO_SCRATCH + 13], 0
    je .no_sf
    cmp dword [DISK_IO_SCRATCH + 36], 0
    je .no_sf
    cmp dword [DISK_IO_SCRATCH + 82], "FAT3"
    jne .no_sf
    cmp byte [DISK_IO_SCRATCH + 86], '2'
    jne .no_sf
    xor eax, eax
    jmp .probe_bpb
.no_sf:
    cmp byte [edi + DI_PART_CNT], 0
    je .do_smart
    mov byte [edi + DI_FS_TYPE], 2
    jmp .do_smart

.probe_bpb:
    mov [edi + DI_PART_LBA], eax
    mov ecx, 1
    push edi
    mov edi, DISK_IO_SCRATCH + 512
    call ata_read_sectors
    pop edi
    jnc .has_part_only

    cmp word [DISK_IO_SCRATCH + 512 + 510], 0xAA55
    jne .has_part_only
    cmp word [DISK_IO_SCRATCH + 512 + 11], 512
    jne .has_part_only
    movzx eax, byte [DISK_IO_SCRATCH + 512 + 13] ; SecPerClus
    test eax, eax
    jz .has_part_only
    mov ebx, [DISK_IO_SCRATCH + 512 + 36]        ; FATSz32
    test ebx, ebx
    jz .has_part_only

    mov byte [edi + DI_FS_TYPE], 1      ; FAT32 verified!
    mov al, [DISK_IO_SCRATCH + 512 + 16]
    mov [edi + DI_NUM_FATS], al
    mov eax, [DISK_IO_SCRATCH + 512 + 67]
    mov [edi + DI_VOL_SERIAL], eax

    ; Cluster size in bytes = SecPerClus * 512
    movzx eax, byte [DISK_IO_SCRATCH + 512 + 13]
    shl eax, 9
    mov [edi + DI_CLUS_BYTES], eax

    ; Trim OEM ID (8 B @ +3) & Volume Label (11 B @ +71)
    push esi
    push edi
    mov esi, DISK_IO_SCRATCH + 512 + 3
    add edi, DI_OEM_ID
    mov ecx, 8
    call dm_trim_copy
    pop edi
    push edi
    mov esi, DISK_IO_SCRATCH + 512 + 71
    add edi, DI_VOL_LABEL
    mov ecx, 11
    call dm_trim_copy
    pop edi
    pop esi

    ; Compute total clusters = (TotSec32 - Rsvd - NumFATs*FATSz32) / SecPerClus
    mov eax, [DISK_IO_SCRATCH + 512 + 32]        ; TotSec32
    movzx ebx, word [DISK_IO_SCRATCH + 512 + 14] ; RsvdSecCnt
    sub eax, ebx
    jbe .do_smart
    movzx ecx, byte [DISK_IO_SCRATCH + 512 + 16] ; NumFATs
    imul ecx, [DISK_IO_SCRATCH + 512 + 36]       ; * FATSz32
    sub eax, ecx
    jbe .do_smart
    mov [dm_data_secs], eax
    shr eax, 1                          ; total data KB
    mov [edi + DI_TOT_KB], eax

    mov eax, [dm_data_secs]
    movzx ecx, byte [DISK_IO_SCRATCH + 512 + 13] ; SecPerClus
    xor edx, edx
    div ecx
    mov [dm_tot_clus], eax

    ; Read FSInfo (part_lba + 1)
    mov eax, [edi + DI_PART_LBA]
    inc eax
    mov ecx, 1
    push edi
    mov edi, DISK_IO_SCRATCH + 1024
    call ata_read_sectors
    pop edi
    jnc .do_smart
    cmp dword [DISK_IO_SCRATCH + 1024], 0x41615252
    jne .do_smart
    mov eax, [DISK_IO_SCRATCH + 1024 + 488]      ; free_clus
    cmp eax, [dm_tot_clus]
    ja .do_smart
    movzx ecx, byte [DISK_IO_SCRATCH + 512 + 13] ; SecPerClus
    imul eax, ecx
    shr eax, 1                          ; free KB
    mov [edi + DI_FREE_KB], eax

    ; Used % = ((tot_kb - free_kb) * 100) / tot_kb
    mov ecx, [edi + DI_TOT_KB]
    test ecx, ecx
    jz .do_smart
    mov ebx, ecx
    sub ebx, eax
    jns .pct_pos
    xor ebx, ebx
.pct_pos:
    mov eax, ebx
    mov edx, 100
    mul edx
    div ecx
    cmp eax, 100
    jbe .pct_ok
    mov eax, 100
.pct_ok:
    mov [edi + DI_USED_PCT], al
    jmp .do_smart

.has_part_only:
    mov byte [edi + DI_FS_TYPE], 2

.do_smart:
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    je .drv_next
    mov eax, [esp]                      ; drive index
    call ata_smart_query

.drv_next:
    pop ecx
    inc ecx
    jmp .drv_loop

.scan_done:
    pop eax                             ; restore active drive
    cmp al, 0xFF
    je .clamp_sel
    call ata_select_drive

.clamp_sel:
    movzx eax, byte [ata_drive_count]
    test eax, eax
    jz .set_empty
    cmp [dm_sel_drive], al
    jb .status_ok
    mov byte [dm_sel_drive], 0
.status_ok:
    mov edi, dm_status_buf
    mov esi, str_dm_st_found
    call copy_z_adv
    movzx eax, byte [ata_drive_count]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_st_drvs
    call copy_z_adv
    mov byte [edi], 0
    popad
    ret
.set_empty:
    mov byte [dm_sel_drive], 0
    mov esi, str_dm_st_none
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    popad
    ret

; ----------------------------------------------------------------------------
; Management Actions
; ----------------------------------------------------------------------------
disk_mgr_rescan:
    pushad
    call disk_mgr_disarm
    ; Save mounted drive identity (base, id_sel)
    mov word [dm_saved_base], 0
    mov byte [dm_saved_id], 0
    cmp byte [fs_mounted], 1
    jne .do_init
    movzx eax, byte [fs_mounted_drive]
    cmp al, 0xFF
    je .do_init
    imul esi, eax, ATA_DRV_SZ
    add esi, ata_drive_table
    mov ax, [esi + AD_BASE]
    mov [dm_saved_base], ax
    mov al, [esi + AD_ID_SEL]
    mov [dm_saved_id], al
.do_init:
    call ata_init
    call usb_rescan_all
    ; Re-match mounted drive index if previously mounted
    cmp word [dm_saved_base], 0
    je .do_scan
    xor ecx, ecx
.match_l:
    movzx eax, byte [ata_drive_count]
    cmp ecx, eax
    jae .do_scan
    imul esi, ecx, ATA_DRV_SZ
    add esi, ata_drive_table
    mov ax, [esi + AD_BASE]
    cmp ax, [dm_saved_base]
    jne .m_nx
    mov al, [esi + AD_ID_SEL]
    cmp al, [dm_saved_id]
    jne .m_nx
    mov eax, ecx
    call ata_select_drive
    mov [fs_mounted_drive], cl
    jmp .do_scan
.m_nx:
    inc ecx
    jmp .match_l
.do_scan:
    call disk_mgr_scan_all
    mov esi, str_dm_st_rescan
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
    popad
    ret

; disk_mgr_mount_drive: EAX = drive index -> CF=1 ok, CF=0 fail (restores prev)
disk_mgr_mount_drive:
    pushad
    call disk_mgr_disarm
    movzx ebx, byte [ata_drive_count]
    cmp eax, ebx
    jae .bad_drv
    imul esi, eax, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_HDD
    je .dm_mnt_ok
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    jne .bad_atapi
.dm_mnt_ok:

    mov [dm_act_idx], eax
    mov al, [fs_mounted]
    mov [dm_prev_mnt_ok], al
    mov al, [fs_mounted_drive]
    mov [dm_prev_mnt_idx], al

    ; Flush dirty FAT on current drive before switching
    cmp byte [dm_prev_mnt_ok], 1
    jne .do_sel
    call fat_flush_fat
    call fat_flush_fsinfo

.do_sel:
    mov eax, [dm_act_idx]
    call ata_select_drive
    jnc .bad_drv
    call fs_mount_active
    cmp byte [fs_mounted], 1
    jne .restore_prev

    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    call disk_mgr_scan_all

    ; Status: "Mounted hdX as active FAT32 volume"
    mov edi, dm_status_buf
    mov esi, str_dm_st_mnt1
    call copy_z_adv
    mov eax, [dm_act_idx]
    call dm_fmt_drive_tag
    mov esi, str_dm_st_mnt2
    call copy_z_adv
    mov byte [edi], 0
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret

.restore_prev:
    cmp byte [dm_prev_mnt_ok], 1
    jne .mnt_fail_msg
    movzx eax, byte [dm_prev_mnt_idx]
    cmp al, 0xFF
    je .mnt_fail_msg
    call ata_select_drive
    call fs_mount_active
.mnt_fail_msg:
    mov edi, dm_status_buf
    mov esi, str_dm_st_mntf1
    call copy_z_adv
    mov eax, [dm_act_idx]
    call dm_fmt_drive_tag
    mov esi, str_dm_st_mntf2
    call copy_z_adv
    mov byte [edi], 0
    mov byte [gui_full_dirty], 1
    popad
    clc
    ret

.bad_atapi:
    mov esi, str_dm_st_cderr
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
    popad
    clc
    ret

.bad_drv:
    mov esi, str_dm_st_nodrv
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
    popad
    clc
    ret

; disk_mgr_verify_drive: EAX = drive index -> reads MBR + part start + SMART + flush
disk_mgr_verify_drive:
    pushad
    call disk_mgr_disarm
    movzx ebx, byte [ata_drive_count]
    cmp eax, ebx
    jae .done
    imul esi, eax, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_HDD
    jne .not_hdd

    mov [dm_act_idx], eax
    movzx ebp, byte [ata_cur_drive]
    push ebp
    call ata_select_drive
    jnc .restore_fail

    imul edi, [dm_act_idx], DI_SZ
    add edi, DISK_INFO_TBL
    mov dword [edi + DI_VER_SECS], 0
    mov byte [edi + DI_VER_STAT], 2     ; assume fail

    ; Read up to 32 sectors at LBA 0
    mov ecx, 32
    cmp dword [ata_sectors], 32
    jae .v1_ok
    mov ecx, [ata_sectors]
.v1_ok:
    xor eax, eax
    push edi
    mov edi, DISK_IO_SCRATCH
    call ata_read_sectors
    pop edi
    jnc .ver_done
    add [edi + DI_VER_SECS], ecx

    ; Also read 32 sectors at Partition 1 start if present & in range
    mov eax, [edi + DI_PART_LBA]
    test eax, eax
    jz .ver_pass
    lea ebx, [eax + 32]
    cmp ebx, [ata_sectors]
    ja .ver_pass
    mov ecx, 32
    push edi
    mov edi, DISK_IO_SCRATCH
    call ata_read_sectors
    pop edi
    jnc .ver_done
    add [edi + DI_VER_SECS], ecx

.ver_pass:
    mov byte [edi + DI_VER_STAT], 1     ; PASS
    mov eax, [dm_act_idx]
    call ata_smart_query
    call ata_flush_cache
    mov byte [edi + DI_FLUSH_STAT], 1
    jc .ver_done
    mov byte [edi + DI_FLUSH_STAT], 2

.ver_done:
    pop eax
    cmp al, 0xFF
    je .ver_msg
    call ata_select_drive
.ver_msg:
    imul edi, [dm_act_idx], DI_SZ
    add edi, DISK_INFO_TBL
    mov al, [edi + DI_VER_STAT]
    mov ebx, [edi + DI_VER_SECS]
    mov edi, dm_status_buf
    cmp al, 1
    jne .ver_fm
    mov esi, str_dm_st_vp
    call copy_z_adv
    mov eax, ebx
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_st_vs
    call copy_z_adv
    mov byte [edi], 0
    jmp .ver_ui
.ver_fm:
    mov esi, str_dm_st_vf
    call copy_z_adv
    mov byte [edi], 0
.ver_ui:
    mov byte [dm_subtab], 2
    mov byte [gui_full_dirty], 1
    popad
    ret

.restore_fail:
    pop eax
    cmp al, 0xFF
    je .done
    call ata_select_drive
    jmp .done
.not_hdd:
    mov esi, str_dm_st_cderr
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; disk_mgr_bench_drive: EAX = drive index -> sequential read speed (up to 512 KB)
disk_mgr_bench_drive:
    pushad
    call disk_mgr_disarm
    movzx ebx, byte [ata_drive_count]
    cmp eax, ebx
    jae .done
    imul esi, eax, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_HDD
    jne .not_hdd

    mov [dm_act_idx], eax
    movzx ebp, byte [ata_cur_drive]
    push ebp
    call ata_select_drive
    jnc .restore_fail

    ; Total sectors = min(1024, ata_sectors)
    mov ecx, 1024
    cmp ecx, [ata_sectors]
    jbe .bc_ok
    mov ecx, [ata_sectors]
.bc_ok:
    mov [dm_bench_tot], ecx
    mov [dm_bench_rem], ecx
    mov dword [dm_bench_lba], 0

    mov eax, [pit_ticks]
    mov [dm_bench_t0], eax
    rdtsc
    mov [dm_bench_c0_lo], eax
    mov [dm_bench_c0_hi], edx

.bl:
    mov ecx, [dm_bench_rem]
    test ecx, ecx
    jz .bl_done
    cmp ecx, 64
    jbe .bl_go
    mov ecx, 64
.bl_go:
    mov eax, [dm_bench_lba]
    mov edi, DISK_IO_SCRATCH
    call ata_read_sectors
    jnc .bl_fail
    add [dm_bench_lba], ecx
    sub [dm_bench_rem], ecx
    jmp .bl

.bl_done:
    rdtsc
    mov [dm_bench_c1_lo], eax
    mov [dm_bench_c1_hi], edx
    mov eax, [pit_ticks]
    sub eax, [dm_bench_t0]              ; elapsed PIT ticks (10 ms each)
    mov ebx, [dm_bench_tot]
    shr ebx, 1                          ; KB transferred

    cmp eax, 2
    jb .use_rdtsc
    ; KB/s = (KB * 100) / elapsed_ticks
    mov ecx, eax
    mov eax, ebx
    mov edx, 100
    mul edx
    div ecx
    jmp .save_bench

.use_rdtsc:
    ; elapsed_us ~= elapsed_cycles / max(100, perf_cpu_mhz)
    mov eax, [dm_bench_c1_lo]
    mov edx, [dm_bench_c1_hi]
    sub eax, [dm_bench_c0_lo]
    sbb edx, [dm_bench_c0_hi]
    shrd eax, edx, 10                   ; kilo-cycles
    mov ecx, [perf_cpu_mhz]
    cmp ecx, 100
    jae .mhz_ok
    mov ecx, 1000
.mhz_ok:
    xor edx, edx
    div ecx                             ; approx elapsed ms (kcyc / mhz)
    test eax, eax
    jnz .ms_ok
    mov eax, 1
.ms_ok:
    mov ecx, eax
    mov eax, ebx
    mov edx, 1000
    mul edx
    div ecx                             ; KB/s

.save_bench:
    imul edi, [dm_act_idx], DI_SZ
    add edi, DISK_INFO_TBL
    mov [edi + DI_BENCH_KBS], eax

    pop edx
    cmp dl, 0xFF
    je .bm_msg
    push eax
    mov eax, edx
    call ata_select_drive
    pop eax
.bm_msg:
    mov edi, dm_status_buf
    mov esi, str_dm_st_bn
    push eax
    call copy_z_adv
    pop eax
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_st_kbs
    call copy_z_adv
    mov byte [edi], 0
    mov byte [dm_subtab], 2
    mov byte [gui_full_dirty], 1
    popad
    ret

.bl_fail:
    pop eax
    cmp al, 0xFF
    je .bf_m
    call ata_select_drive
.bf_m:
    mov esi, str_dm_st_vf
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [dm_subtab], 2
    mov byte [gui_full_dirty], 1
    popad
    ret

.restore_fail:
    pop eax
    cmp al, 0xFF
    je .done
    call ata_select_drive
    jmp .done
.not_hdd:
    mov esi, str_dm_st_cderr
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; disk_mgr_format_drive: EAX = drive index -> bootable FAT32 format
disk_mgr_format_drive:
    pushad
    call disk_mgr_disarm
    movzx ebx, byte [ata_drive_count]
    cmp eax, ebx
    jae .done
    imul esi, eax, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_HDD
    jne .err_cd
    cmp dword [esi + AD_SECTORS], 8192
    jb .err_sm
    mov [dm_act_idx], eax
    call ata_select_drive
    jnc .done
    call fs_format
    jnc .err_fmt
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    call disk_mgr_scan_all
    mov edi, dm_status_buf
    mov esi, str_dm_st_fmt1
    call copy_z_adv
    mov eax, [dm_act_idx]
    call dm_fmt_drive_tag
    mov esi, str_dm_st_fmt2
    call copy_z_adv
    mov byte [edi], 0
    mov byte [gui_full_dirty], 1
    popad
    ret
.err_cd:
    mov esi, str_dm_st_cderr
    jmp .err_cp
.err_sm:
    mov esi, str_hi_small
    jmp .err_cp
.err_fmt:
    mov esi, str_dm_st_fmte
.err_cp:
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; disk_mgr_install_drive: EAX = drive index -> MBR + Stage 2 + FAT32 + verify
disk_mgr_install_drive:
    pushad
    call disk_mgr_disarm
    movzx ebx, byte [ata_drive_count]
    cmp eax, ebx
    jae .done
    imul esi, eax, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_HDD
    jne .err_cd
    cmp dword [esi + AD_SECTORS], 8192
    jb .err_sm
    call hdd_install_to_drive
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    call disk_mgr_scan_all
    mov esi, [hi_status_ptr]
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
    popad
    ret
.err_cd:
    mov esi, str_dm_st_cderr
    jmp .err_cp
.err_sm:
    mov esi, str_hi_small
.err_cp:
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; disk_mgr_flush_drive: EAX = drive index -> flush FAT/FSInfo + ATA cache
disk_mgr_flush_drive:
    pushad
    call disk_mgr_disarm
    movzx ebx, byte [ata_drive_count]
    cmp eax, ebx
    jae .done
    imul esi, eax, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_HDD
    jne .err_cd

    mov [dm_act_idx], eax
    cmp byte [fs_mounted], 1
    jne .do_ata_fl
    cmp al, [fs_mounted_drive]
    jne .do_ata_fl
    call fat_flush_fat
    call fat_flush_fsinfo
.do_ata_fl:
    movzx ebp, byte [ata_cur_drive]
    push ebp
    mov eax, [dm_act_idx]
    call ata_select_drive
    call ata_flush_cache
    pushfd
    mov eax, [esp + 4]
    cmp al, 0xFF
    je .fl_res
    call ata_select_drive
.fl_res:
    popfd
    pop ebp
    imul edi, [dm_act_idx], DI_SZ
    add edi, DISK_INFO_TBL
    jnc .fl_err
    mov byte [edi + DI_FLUSH_STAT], 1
    mov esi, str_dm_st_flok
    jmp .fl_cp
.fl_err:
    mov byte [edi + DI_FLUSH_STAT], 2
    mov esi, str_dm_st_fler
    jmp .fl_cp
.err_cd:
    mov esi, str_dm_st_cderr
.fl_cp:
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Input Handlers for Tab 5 ("Disks")
; ----------------------------------------------------------------------------
diag_disks_wheel:
    pushad
    movzx ecx, byte [ata_drive_count]
    test ecx, ecx
    jz .done
    movzx edx, byte [dm_sel_drive]
    test eax, eax
    js .up
    inc edx
    cmp edx, ecx
    jb .save
    mov edx, ecx
    dec edx
    jmp .save
.up:
    test edx, edx
    jz .done
    dec edx
.save:
    mov [dm_sel_drive], dl
    call disk_mgr_disarm
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

diag_disks_key:
    pushad
    cmp al, 27                          ; Esc disarms
    je .esc
    cmp al, 0x83                        ; Up
    je .k_up
    cmp al, 0x84                        ; Down
    je .k_dn
    cmp al, 0x81                        ; Left
    je .k_lt
    cmp al, 0x82                        ; Right
    je .k_rt
    cmp al, '1'
    je .st0
    cmp al, '2'
    je .st1
    cmp al, '3'
    je .st2
    cmp al, 'r'
    je .k_res
    cmp al, 'R'
    je .k_res
    cmp al, 'm'
    je .k_mnt
    cmp al, 'M'
    je .k_mnt
    cmp al, 'v'
    je .k_ver
    cmp al, 'V'
    je .k_ver
    cmp al, 'b'
    je .k_bnc
    cmp al, 'B'
    je .k_bnc
    jmp .done
.esc:
    call disk_mgr_disarm
    mov byte [gui_full_dirty], 1
    jmp .done
.k_up:
    mov eax, -1
    call diag_disks_wheel
    jmp .done
.k_dn:
    mov eax, 1
    call diag_disks_wheel
    jmp .done
.k_lt:
    cmp byte [dm_subtab], 0
    je .done
    dec byte [dm_subtab]
    mov byte [gui_full_dirty], 1
    jmp .done
.k_rt:
    cmp byte [dm_subtab], 2
    jae .done
    inc byte [dm_subtab]
    mov byte [gui_full_dirty], 1
    jmp .done
.st0:
    mov byte [dm_subtab], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.st1:
    mov byte [dm_subtab], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.st2:
    mov byte [dm_subtab], 2
    mov byte [gui_full_dirty], 1
    jmp .done
.k_res:
    call disk_mgr_rescan
    jmp .done
.k_mnt:
    movzx eax, byte [dm_sel_drive]
    call disk_mgr_mount_drive
    jmp .done
.k_ver:
    movzx eax, byte [dm_sel_drive]
    call disk_mgr_verify_drive
    jmp .done
.k_bnc:
    movzx eax, byte [dm_sel_drive]
    call disk_mgr_bench_drive
.done:
    popad
    ret

; diag_disks_click: EAX=cx, EBX=cy (client-relative)
diag_disks_click:
    pushad
    ; 1. Drive list rows: y in [72..144), 4 rows x 18px
    cmp ebx, 72
    jl .chk_sub
    cmp ebx, 144
    jge .chk_sub
    sub ebx, 72
    mov eax, ebx
    xor edx, edx
    mov ecx, 18
    div ecx
    movzx ecx, byte [ata_drive_count]
    cmp eax, ecx
    jae .done
    mov [dm_sel_drive], al
    call disk_mgr_disarm
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_sub:
    ; 2. Detail sub-tabs: y in [159..181)
    cmp ebx, 159
    jl .chk_act
    cmp ebx, 181
    jge .chk_act
    cmp eax, 16
    jl .done
    cmp eax, 84
    jge .cs1
    mov byte [dm_subtab], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.cs1:
    cmp eax, 88
    jl .done
    cmp eax, 180
    jge .cs2
    mov byte [dm_subtab], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.cs2:
    cmp eax, 184
    jl .done
    cmp eax, 270
    jge .done
    mov byte [dm_subtab], 2
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_act:
    ; 3. Action bar: y in [364..388)
    cmp ebx, 364
    jl .done
    cmp ebx, 388
    jge .done

    ; [Rescan] x=10..72
    cmp eax, 10
    jl .done
    cmp eax, 72
    jge .a_mnt
    call disk_mgr_rescan
    jmp .done
.a_mnt:
    ; [Mount] x=76..134
    cmp eax, 76
    jl .done
    cmp eax, 134
    jge .a_ver
    movzx eax, byte [dm_sel_drive]
    call disk_mgr_mount_drive
    jmp .done
.a_ver:
    ; [Verify] x=138..196
    cmp eax, 138
    jl .done
    cmp eax, 196
    jge .a_bnc
    movzx eax, byte [dm_sel_drive]
    call disk_mgr_verify_drive
    jmp .done
.a_bnc:
    ; [Bench] x=200..256
    cmp eax, 200
    jl .done
    cmp eax, 256
    jge .a_fmt
    movzx eax, byte [dm_sel_drive]
    call disk_mgr_bench_drive
    jmp .done
.a_fmt:
    ; [Format] / [Format!] x=260..328
    cmp eax, 260
    jl .done
    cmp eax, 328
    jge .a_inst
    mov byte [dm_inst_arm], 0
    cmp byte [dm_fmt_arm], 1
    je .do_fmt
    mov byte [dm_fmt_arm], 1
    mov esi, str_dm_st_farm
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
    jmp .done
.do_fmt:
    movzx eax, byte [dm_sel_drive]
    call disk_mgr_format_drive
    jmp .done
.a_inst:
    ; [Install OS] / [Install!] x=332..424
    cmp eax, 332
    jl .done
    cmp eax, 424
    jge .a_fl
    mov byte [dm_fmt_arm], 0
    cmp byte [dm_inst_arm], 1
    je .do_inst
    mov byte [dm_inst_arm], 1
    mov esi, str_dm_st_iarm
    mov edi, dm_status_buf
    mov ecx, 63
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
    jmp .done
.do_inst:
    movzx eax, byte [dm_sel_drive]
    call disk_mgr_install_drive
    jmp .done
.a_fl:
    ; [Flush] x=428..488
    cmp eax, 428
    jl .done
    cmp eax, 488
    jge .done
    movzx eax, byte [dm_sel_drive]
    call disk_mgr_flush_drive
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; draw_diag_disks: Tab 5 UI inside System Diagnostics
;   CRITICAL ABI: Tail-jumped from draw_client_diag (after pushad in gui.asm).
;   MUST NOT pushad at entry; MUST end with popad; ret!
; ----------------------------------------------------------------------------
draw_diag_disks:
    ; Sync live free/used stats for currently mounted drive
    cmp byte [fs_mounted], 1
    jne .no_sync
    movzx eax, byte [fs_mounted_drive]
    cmp al, 0xFF
    je .no_sync
    cmp al, [ata_drive_count]
    jae .no_sync
    imul edi, eax, DI_SZ
    add edi, DISK_INFO_TBL
    mov eax, [fat_free_clus]
    imul eax, [fat_spc]
    shr eax, 1                          ; free KB
    mov [edi + DI_FREE_KB], eax
    mov ecx, [edi + DI_TOT_KB]
    test ecx, ecx
    jz .no_sync
    mov ebx, ecx
    sub ebx, eax
    jns .sy_pos
    xor ebx, ebx
.sy_pos:
    mov eax, ebx
    mov edx, 100
    mul edx
    div ecx
    cmp eax, 100
    jbe .sy_ok
    mov eax, 100
.sy_ok:
    mov [edi + DI_USED_PCT], al
.no_sync:

    ; --- Top Drive List Panel (x=10, y=32, w=cli_w-20, h=116) ---
    mov eax, 10
    mov ebx, 32
    mov ecx, [cli_w]
    sub ecx, 20
    mov edx, 116
    call ui_draw_panel

    mov eax, [cli_x]
    add eax, 16
    mov ebx, [cli_y]
    add ebx, 36
    mov esi, str_dm_hdr
    mov edi, [thm_accent]
    call gfx_draw_string_bold

    ; Right-aligned summary: "N Drives | BM-DMA 0xXXXX" or "PIO"
    mov edi, dm_line_buf
    movzx eax, byte [ata_drive_count]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_drvs_s
    call copy_z_adv
    cmp word [ata_bm_bar4], 0
    je .sum_pio
    mov esi, str_dm_bmdma
    call copy_z_adv
    movzx eax, word [ata_bm_bar4]
    call fmt_hex16
    mov esi, edi
    call str_len
    add edi, eax
    jmp .sum_draw
.sum_pio:
    mov esi, str_dm_pio_s
    call copy_z_adv
.sum_draw:
    mov byte [edi], 0
    mov esi, dm_line_buf
    call str_len
    shl eax, 3
    mov edx, [cli_x]
    add edx, [cli_w]
    sub edx, 18
    sub edx, eax
    mov eax, edx
    mov ebx, [cli_y]
    add ebx, 36
    mov esi, dm_line_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; Column headers (y=54) — pixel-aligned to data columns
    mov ebx, [cli_y]
    add ebx, 54
    mov edi, 0x008AA4B8
    mov eax, [cli_x]
    add eax, 18
    mov esi, str_ch_drv
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, 52
    mov esi, str_ch_ch
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, 100
    mov esi, str_ch_mdl
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 228
    mov esi, str_ch_sz
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 148
    mov esi, str_ch_md
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 86
    mov esi, str_ch_st
    call gfx_draw_string

    ; Divider (y=69)
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 69
    mov ecx, [cli_w]
    sub ecx, 28
    mov esi, [thm_grid_line]
    call gfx_hline

    ; Up to 4 drive rows (y=72, 90, 108, 126)
    cmp byte [ata_drive_count], 0
    jne .draw_rows
    mov eax, [cli_x]
    add eax, 20
    mov ebx, [cli_y]
    add ebx, 92
    mov esi, str_dm_no_drv
    mov edi, 0x00FF5050
    call gfx_draw_string
    jmp .detail_card

.draw_rows:
    xor ecx, ecx
.row_l:
    movzx eax, byte [ata_drive_count]
    cmp ecx, eax
    jae .detail_card
    cmp ecx, ATA_MAX_DRIVES
    jae .detail_card

    push ecx
    mov [dm_row_idx], ecx
    imul ebx, ecx, 18
    add ebx, 72
    add ebx, [cli_y]
    mov [dm_row_y], ebx

    ; Selected row highlight
    cmp cl, [dm_sel_drive]
    jne .row_unsel
    mov eax, [cli_x]
    add eax, 12
    mov ecx, [cli_w]
    sub ecx, 24
    mov edx, 17
    mov esi, [thm_menu_hl_bg]
    call gfx_fill_rect
    mov ecx, 3
    mov esi, [thm_accent]
    call gfx_fill_rect
.row_unsel:
    mov ecx, [dm_row_idx]
    imul esi, ecx, ATA_DRV_SZ
    add esi, ata_drive_table
    imul ebp, ecx, DI_SZ
    add ebp, DISK_INFO_TBL

    ; Col 1: hdX / cdX (x+18)
    mov edi, dm_line_buf
    mov al, cl
    call dm_fmt_drive_tag
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [dm_row_y]
    push esi
    mov esi, dm_line_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    pop esi

    ; Col 2: PRI-M / PRI-S / SEC-M / SEC-S (x+52)
    push esi
    call dm_ch_short
    mov eax, [cli_x]
    add eax, 52
    mov ebx, [dm_row_y]
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop esi

    ; Col 3: Model truncated (x+100)
    mov eax, [cli_x]
    add eax, 100
    mov ebx, [dm_row_y]
    push esi
    add esi, AD_MODEL
    mov ecx, [cli_w]
    sub ecx, 344
    shr ecx, 3
    cmp ecx, 14
    jge .mc_ok
    mov ecx, 14
.mc_ok:
    mov edi, [thm_panel_fg]
    call gfx_draw_string_trunc
    pop esi

    ; Col 4: Size (cli_x + cli_w - 228)
    mov edi, dm_line_buf
    cmp byte [esi + AD_TYPE], ATA_TYPE_ATAPI
    jne .sz_hdd
    push esi
    mov esi, str_dm_opt_sz
    call copy_z_adv
    mov byte [edi], 0
    pop esi
    jmp .sz_draw
.sz_hdd:
    mov eax, [esi + AD_SIZE_MB]
    call dm_fmt_size_mb
.sz_draw:
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 228
    mov ebx, [dm_row_y]
    push esi
    mov esi, dm_line_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop esi

    ; Col 5: Mode (cli_x + cli_w - 148)
    push esi
    cmp byte [esi + AD_TYPE], ATA_TYPE_ATAPI
    je .md_ap
    cmp byte [esi + AD_DMA_ACT], 1
    je .md_dma
    test byte [esi + AD_DRV_FLAGS], ATA_FLG_LBA48
    jnz .md_p48
    mov esi, str_dm_p28
    jmp .md_go
.md_p48:
    mov esi, str_dm_p48
    jmp .md_go
.md_dma:
    test byte [esi + AD_DRV_FLAGS], ATA_FLG_LBA48
    jnz .md_d48
    mov esi, str_dm_d28
    jmp .md_go
.md_d48:
    mov esi, str_dm_d48
    jmp .md_go
.md_ap:
    mov esi, str_dm_atapi
.md_go:
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 148
    mov ebx, [dm_row_y]
    mov edi, [thm_accent]
    call gfx_draw_string
    pop esi

    ; Col 6: Status badge (cli_x + cli_w - 86)
    cmp byte [esi + AD_TYPE], ATA_TYPE_ATAPI
    je .st_cd
    cmp byte [fs_mounted], 1
    jne .st_not_mnt
    mov al, [dm_row_idx]
    cmp al, [fs_mounted_drive]
    jne .st_not_mnt
    mov esi, str_dm_b_mnt
    mov edi, 0x0040F090
    jmp .st_go
.st_not_mnt:
    cmp byte [ebp + DI_FS_TYPE], 1
    je .st_f32
    cmp byte [ebp + DI_FS_TYPE], 2
    je .st_prt
    mov esi, str_dm_b_raw
    mov edi, 0x00FFB800
    jmp .st_go
.st_f32:
    mov esi, str_dm_b_f32
    mov edi, 0x0038BDF8
    jmp .st_go
.st_prt:
    mov esi, str_dm_b_prt
    mov edi, 0x00FFB800
    jmp .st_go
.st_cd:
    mov esi, str_dm_b_cd
    mov edi, 0x008AA4B8
.st_go:
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 86
    mov ebx, [dm_row_y]
    call gfx_draw_string

    pop ecx
    inc ecx
    jmp .row_l

    ; --- Middle Detail Card (x=10, y=154, w=cli_w-20, h=204) ---
.detail_card:
    mov eax, 10
    mov ebx, 154
    mov ecx, [cli_w]
    sub ecx, 20
    mov edx, 204
    call ui_draw_panel

    ; Sub-tab pills (y=159, h=20)
    mov eax, 16
    mov ebx, 159
    mov ecx, 68
    mov edx, 20
    mov esi, str_dm_st0
    xor edi, edi
    cmp byte [dm_subtab], 0
    jne .st0_d
    inc edi
.st0_d:
    call ui_draw_btn

    mov eax, 88
    mov ebx, 159
    mov ecx, 92
    mov edx, 20
    mov esi, str_dm_st1
    xor edi, edi
    cmp byte [dm_subtab], 1
    jne .st1_d
    inc edi
.st1_d:
    call ui_draw_btn

    mov eax, 184
    mov ebx, 159
    mov ecx, 86
    mov edx, 20
    mov esi, str_dm_st2
    xor edi, edi
    cmp byte [dm_subtab], 2
    jne .st2_d
    inc edi
.st2_d:
    call ui_draw_btn

    ; Divider under sub-tabs (y=183)
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 183
    mov ecx, [cli_w]
    sub ecx, 28
    mov esi, [thm_grid_line]
    call gfx_hline

    ; Guard: if no drives, skip detail body
    cmp byte [ata_drive_count], 0
    je .action_bar

    ; Selected drive pointers: ESI = ata_drive_table entry, EBP = DISK_INFO_TBL entry
    movzx ecx, byte [dm_sel_drive]
    imul esi, ecx, ATA_DRV_SZ
    add esi, ata_drive_table
    imul ebp, ecx, DI_SZ
    add ebp, DISK_INFO_TBL
    mov [dm_cur_ad], esi
    mov [dm_cur_di], ebp

    ; Right-aligned selected drive label in sub-tab bar
    mov edi, dm_line_buf
    mov al, cl
    call dm_fmt_drive_tag
    mov word [edi], ' :'
    add edi, 2
    mov byte [edi], ' '
    inc edi
    push esi
    call dm_ch_long
    call copy_z_adv
    mov byte [edi], 0
    pop esi
    push esi
    mov esi, dm_line_buf
    call str_len
    shl eax, 3
    mov edx, [cli_x]
    add edx, [cli_w]
    sub edx, 18
    sub edx, eax
    mov eax, edx
    mov ebx, [cli_y]
    add ebx, 161
    mov esi, dm_line_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    pop esi

    cmp byte [dm_subtab], 1
    je .draw_parts
    cmp byte [dm_subtab], 2
    je .draw_health

    ; --- Sub-tab 0: Details ---
    mov esi, [dm_cur_ad]
    mov ebp, [dm_cur_di]

    ; Model (bold accent, y=189)
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 189
    push esi
    mov esi, str_dm_lbl_mdl
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop esi
    add eax, 88
    push esi
    add esi, AD_MODEL
    mov edi, [thm_accent]
    call gfx_draw_string_bold
    pop esi

    ; Serial + FW (y=207)
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 207
    mov esi, str_dm_lbl_ser
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 88
    mov esi, [dm_cur_ad]
    add esi, AD_SERIAL
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, 290
    mov esi, str_dm_lbl_fw
    call gfx_draw_string
    add eax, 40
    mov esi, [dm_cur_ad]
    add esi, AD_FWREV
    mov edi, [thm_accent]
    call gfx_draw_string

    ; Bus / Ports / IRQ (y=225)
    mov edi, dm_line_buf
    mov esi, [dm_cur_ad]
    push esi
    call dm_ch_long
    call copy_z_adv
    pop esi
    mov esi, str_dm_lp_op
    call copy_z_adv
    mov eax, [dm_cur_ad]
    movzx eax, word [eax + AD_BASE]
    call fmt_hex16
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], '/'
    inc edi
    mov eax, [dm_cur_ad]
    movzx eax, word [eax + AD_CTRL]
    call fmt_hex16
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_irq14
    mov eax, [dm_cur_ad]
    cmp byte [eax + AD_CHANNEL], 0
    je .irq_ok
    mov esi, str_dm_irq15
.irq_ok:
    call copy_z_adv
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 225
    mov esi, str_dm_lbl_bus
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 88
    mov esi, dm_line_buf
    call gfx_draw_string

    ; Capacity / Sectors (y=243)
    mov edi, dm_line_buf
    mov esi, [dm_cur_ad]
    cmp byte [esi + AD_TYPE], ATA_TYPE_ATAPI
    jne .cap_hdd
    mov esi, str_dm_cap_cd
    call copy_z_adv
    jmp .cap_d
.cap_hdd:
    mov eax, [esi + AD_SIZE_MB]
    call dm_fmt_size_mb
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_lp_op2
    call copy_z_adv
    mov eax, [dm_cur_ad]
    mov eax, [eax + AD_SECTORS]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_secs_x
    call copy_z_adv
    mov eax, [dm_cur_ad]
    movzx eax, word [eax + AD_SEC_SIZE]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov dword [edi], ' B)'
    add edi, 3
.cap_d:
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 243
    mov esi, str_dm_lbl_cap
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 88
    mov esi, dm_line_buf
    call gfx_draw_string

    ; Geometry / Media (y=261)
    mov edi, dm_line_buf
    mov esi, [dm_cur_ad]
    cmp byte [esi + AD_TYPE], ATA_TYPE_ATAPI
    jne .geo_hdd
    mov esi, str_dm_geo_cd
    call copy_z_adv
    jmp .geo_d
.geo_hdd:
    movzx eax, word [esi + AD_CYL]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], '/'
    inc edi
    mov eax, [dm_cur_ad]
    movzx eax, word [eax + AD_HEADS]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], '/'
    inc edi
    mov eax, [dm_cur_ad]
    movzx eax, word [eax + AD_SPT]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_chs_s
    call copy_z_adv
    mov eax, [dm_cur_ad]
    test byte [eax + AD_DRV_FLAGS], ATA_FLG_SSD
    jz .not_ssd
    mov esi, str_dm_ssd
    call copy_z_adv
    jmp .geo_d
.not_ssd:
    movzx eax, word [eax + AD_RPM]
    cmp eax, 100
    jb .rpm_unk
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_rpm_s
    call copy_z_adv
    jmp .geo_d
.rpm_unk:
    mov esi, str_dm_hdd_s
    call copy_z_adv
.geo_d:
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 261
    mov esi, str_dm_lbl_geo
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 88
    mov esi, dm_line_buf
    call gfx_draw_string

    ; Transfer (y=279)
    mov edi, dm_line_buf
    mov ebx, [dm_cur_ad]
    test byte [ebx + AD_DRV_FLAGS], ATA_FLG_LBA48
    jz .tr_28
    mov esi, str_dm_tr_l48
    jmp .tr_ad
.tr_28:
    mov esi, str_dm_tr_l28
.tr_ad:
    call copy_z_adv
    mov ebx, [dm_cur_ad]
    cmp byte [ebx + AD_DMA_ACT], 1
    jne .tr_pio
    mov esi, str_dm_tr_dma
    jmp .tr_ud
.tr_pio:
    mov esi, str_dm_tr_pio
.tr_ud:
    call copy_z_adv
    mov ebx, [dm_cur_ad]
    cmp byte [ebx + AD_ATA_VER], 0
    je .tr_d
    mov esi, str_dm_tr_ver
    call copy_z_adv
    movzx eax, byte [ebx + AD_ATA_VER]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
.tr_d:
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 279
    mov esi, str_dm_lbl_trn
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 88
    mov esi, dm_line_buf
    call gfx_draw_string

    ; Features (y=297)
    mov edi, dm_line_buf
    mov ebx, [dm_cur_ad]
    mov al, [ebx + AD_DRV_FLAGS]
    mov esi, str_dm_ft_wc
    call copy_z_adv
    test al, ATA_FLG_WCACHE_EN
    jz .fwc_n
    mov esi, str_dm_on
    jmp .fwc_d
.fwc_n:
    test al, ATA_FLG_WCACHE_SUP
    jz .fwc_na
    mov esi, str_dm_off
    jmp .fwc_d
.fwc_na:
    mov esi, str_dm_na
.fwc_d:
    call copy_z_adv
    mov esi, str_dm_ft_sm
    call copy_z_adv
    mov ebx, [dm_cur_ad]
    mov al, [ebx + AD_DRV_FLAGS]
    test al, ATA_FLG_SMART_EN
    jz .fsm_n
    mov esi, str_dm_on
    jmp .fsm_d
.fsm_n:
    test al, ATA_FLG_SMART_SUP
    jz .fsm_na
    mov esi, str_dm_off
    jmp .fsm_d
.fsm_na:
    mov esi, str_dm_na
.fsm_d:
    call copy_z_adv
    mov esi, str_dm_ft_rm
    call copy_z_adv
    mov ebx, [dm_cur_ad]
    test byte [ebx + AD_DRV_FLAGS], ATA_FLG_REMOVABLE
    jz .frm_n
    mov esi, str_dm_yes
    jmp .frm_d
.frm_n:
    mov esi, str_dm_no
.frm_d:
    call copy_z_adv
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 297
    mov esi, str_dm_lbl_fea
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 88
    mov esi, dm_line_buf
    call gfx_draw_string

    ; Volume Summary (y=315) + Usage Bar (y=334)
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 315
    mov esi, str_dm_lbl_vol
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov ebp, [dm_cur_di]
    mov edi, dm_line_buf
    cmp byte [ebp + DI_FS_TYPE], 1
    jne .vol_nof32
    mov esi, str_dm_v_f32
    call copy_z_adv
    mov esi, ebp
    add esi, DI_VOL_LABEL
    call copy_z_adv
    mov esi, str_dm_v_free
    call copy_z_adv
    mov eax, [ebp + DI_FREE_KB]
    shr eax, 10
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], '/'
    inc edi
    mov eax, [ebp + DI_TOT_KB]
    shr eax, 10
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_mb_free
    call copy_z_adv
    jmp .vol_draw
.vol_nof32:
    cmp byte [ebp + DI_FS_TYPE], 3
    je .vol_cd
    cmp byte [ebp + DI_FS_TYPE], 2
    je .vol_oth
    mov esi, str_dm_v_raw
    call copy_z_adv
    jmp .vol_draw
.vol_cd:
    mov esi, str_dm_v_cd
    call copy_z_adv
    jmp .vol_draw
.vol_oth:
    mov esi, str_dm_v_oth
    call copy_z_adv
.vol_draw:
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 106
    mov ebx, [cli_y]
    add ebx, 315
    mov esi, dm_line_buf
    mov edi, [thm_accent]
    call gfx_draw_string

    ; Capacity usage bar (y=334, h=14)
    cmp byte [ebp + DI_FS_TYPE], 1
    jne .action_bar
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 334
    mov ecx, [cli_w]
    sub ecx, 84
    mov edx, 14
    movzx esi, byte [ebp + DI_USED_PCT]
    mov edi, 0x0038BDF8
    cmp esi, 85
    jb .ub_col
    mov edi, 0x00F43F5E
.ub_col:
    call ui_draw_bar
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 58
    mov ebx, [cli_y]
    add ebx, 334
    mov edi, dm_line_buf
    movzx eax, byte [ebp + DI_USED_PCT]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov word [edi], '%'
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 58
    mov esi, dm_line_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    jmp .action_bar

    ; --- Sub-tab 1: Partitions ---
.draw_parts:
    mov ebp, [dm_cur_di]
    mov edi, dm_line_buf
    mov esi, str_dm_pt_sch
    call copy_z_adv
    cmp byte [ebp + DI_FS_TYPE], 3
    je .ps_cd
    cmp byte [ebp + DI_IS_GPT], 1
    je .ps_gpt
    cmp byte [ebp + DI_MBR_VALID], 1
    je .ps_mbr
    mov esi, str_dm_pt_raw
    jmp .ps_go
.ps_cd:
    mov esi, str_dm_optical
    jmp .ps_go
.ps_gpt:
    mov esi, str_dm_pt_gpt
    jmp .ps_go
.ps_mbr:
    mov esi, str_dm_pt_mbr
.ps_go:
    call copy_z_adv
    mov esi, str_dm_pt_bdrv
    call copy_z_adv
    mov eax, [BOOTINFO_ADDR + BI_BOOT_DRIVE]
    call fmt_hex8
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 189
    mov esi, dm_line_buf
    mov edi, [thm_accent]
    call gfx_draw_string

    ; Column headers (y=208) — pixel-aligned to MBR partition columns
    mov ebx, [cli_y]
    add ebx, 208
    mov edi, 0x008AA4B8
    mov eax, [cli_x]
    add eax, 18
    mov esi, str_ph_num
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, 34
    mov esi, str_ph_act
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, 58
    mov esi, str_ph_type
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, 198
    mov esi, str_ph_lba
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, 276
    mov esi, str_ph_sec
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, 366
    mov esi, str_ph_sz
    call gfx_draw_string

    ; 4 MBR partition rows (y=226, 244, 262, 280)
    xor ecx, ecx
.pr_l:
    push ecx
    imul ebx, ecx, 18
    add ebx, 226
    add ebx, [cli_y]
    mov [dm_row_y], ebx
    imul esi, ecx, DP_SZ
    add esi, ebp
    add esi, DI_PARTS

    ; Row #
    mov eax, [cli_x]
    add eax, 18
    mov cl, [esp]
    add cl, '1'
    push esi
    mov esi, [thm_panel_fg]
    call gfx_draw_char
    pop esi

    cmp byte [esi + DP_TYPE], 0
    jne .pr_used
    mov eax, [cli_x]
    add eax, 58
    push esi
    mov esi, str_pt_empty
    mov edi, 0x0064748B
    call gfx_draw_string
    pop esi
    jmp .pr_nx

.pr_used:
    ; Active flag
    mov eax, [cli_x]
    add eax, 42
    test byte [esi + DP_FLAGS], 1
    jz .pr_na
    push esi
    mov cl, '*'
    mov esi, 0x0040F090
    call gfx_draw_char
    pop esi
.pr_na:
    ; Type byte + name
    mov eax, [cli_x]
    add eax, 58
    mov edi, dm_line_buf
    push eax
    mov al, [esi + DP_TYPE]
    call fmt_hex8_raw
    pop eax
    push esi
    mov esi, dm_line_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    pop esi
    add eax, 24
    push eax
    push esi
    mov al, [esi + DP_TYPE]
    call dm_part_type_name
    mov edi, [thm_panel_fg]
    pop edx                             ; restore DP ptr without clobbering ESI
    pop eax
    call gfx_draw_string
    mov esi, edx

    ; Start LBA
    mov eax, [esi + DP_START]
    mov edi, dm_line_buf
    call fmt_dec
    mov eax, [cli_x]
    add eax, 198
    push esi
    mov esi, dm_line_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop esi

    ; Sectors
    mov eax, [esi + DP_SECS]
    mov edi, dm_line_buf
    call fmt_dec
    mov eax, [cli_x]
    add eax, 276
    push esi
    mov esi, dm_line_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop esi

    ; Size
    mov eax, [esi + DP_SIZE_MB]
    mov edi, dm_line_buf
    call dm_fmt_size_mb
    mov eax, [cli_x]
    add eax, 366
    mov esi, dm_line_buf
    mov edi, [thm_accent]
    call gfx_draw_string

.pr_nx:
    pop ecx
    inc ecx
    cmp ecx, 4
    jb .pr_l

    ; Divider (y=299)
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 299
    mov ecx, [cli_w]
    sub ecx, 28
    mov esi, [thm_grid_line]
    call gfx_hline

    ; FAT32 volume metadata (y=305, 322)
    cmp byte [ebp + DI_FS_TYPE], 1
    jne .pt_nofat
    mov edi, dm_line_buf
    mov esi, str_dm_f_lbl
    call copy_z_adv
    mov esi, ebp
    add esi, DI_VOL_LABEL
    call copy_z_adv
    mov esi, str_dm_f_ser
    call copy_z_adv
    mov eax, [ebp + DI_VOL_SERIAL]
    call fmt_hex32
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_f_cls
    call copy_z_adv
    mov eax, [ebp + DI_CLUS_BYTES]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], 'B'
    mov byte [edi + 1], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 305
    mov esi, dm_line_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov edi, dm_line_buf
    mov esi, str_dm_f_fr
    call copy_z_adv
    mov eax, [ebp + DI_FREE_KB]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_f_of
    call copy_z_adv
    mov eax, [ebp + DI_TOT_KB]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_f_kb
    call copy_z_adv
    mov al, [dm_sel_drive]
    cmp byte [fs_mounted], 1
    jne .pt_draw_f2
    cmp al, [fs_mounted_drive]
    jne .pt_draw_f2
    mov esi, str_dm_f_it
    call copy_z_adv
    mov eax, [fs_file_count]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
.pt_draw_f2:
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 322
    mov esi, dm_line_buf
    mov edi, [thm_accent]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 339
    mov ecx, [cli_w]
    sub ecx, 36
    mov edx, 12
    movzx esi, byte [ebp + DI_USED_PCT]
    mov edi, 0x0040F090
    call ui_draw_bar
    jmp .action_bar
.pt_nofat:
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 314
    mov esi, str_dm_pt_nf
    mov edi, 0x00FFB800
    call gfx_draw_string
    jmp .action_bar

    ; --- Sub-tab 2: Health / I/O ---
.draw_health:
    mov esi, [dm_cur_ad]
    mov ebp, [dm_cur_di]

    ; SMART Status + Temp (y=189)
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 189
    mov esi, str_dm_h_sm
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 88
    mov esi, [dm_cur_ad]
    mov al, [esi + AD_SMART_STAT]
    cmp al, 1
    je .sm_p_b
    cmp al, 2
    je .sm_w_b
    cmp al, 3
    je .sm_e_b
    mov esi, str_dm_sm_na
    mov edi, 0x008AA4B8
    jmp .sm_b_d
.sm_p_b:
    mov esi, str_dm_sm_ok
    mov edi, 0x0040F090
    jmp .sm_b_d
.sm_w_b:
    mov esi, str_dm_sm_wn
    mov edi, 0x00FFB800
    jmp .sm_b_d
.sm_e_b:
    mov esi, str_dm_sm_er
    mov edi, 0x00FF5050
.sm_b_d:
    mov eax, [cli_x]
    add eax, 106
    call gfx_draw_string

    ; Temperature
    mov eax, [cli_x]
    add eax, 250
    mov esi, str_dm_h_tmp
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 48
    mov esi, [dm_cur_ad]
    movzx eax, byte [esi + AD_SMART_TEMP]
    test eax, eax
    jz .tmp_na
    mov edi, dm_line_buf
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov word [edi], ' C'
    mov byte [edi + 2], 0
    mov eax, [cli_x]
    add eax, 298
    mov esi, dm_line_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    jmp .h_ctrl
.tmp_na:
    mov eax, [cli_x]
    add eax, 298
    mov esi, str_dm_na
    mov edi, 0x008AA4B8
    call gfx_draw_string

.h_ctrl:
    ; PCI Bus Master / DMA (y=207)
    mov edi, dm_line_buf
    mov esi, [dm_cur_ad]
    movzx eax, word [esi + AD_BM_BASE]
    test eax, eax
    jz .hc_none
    mov esi, str_dm_h_bm1
    push eax
    call copy_z_adv
    pop eax
    call fmt_hex16
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_h_act
    mov eax, [dm_cur_ad]
    cmp byte [eax + AD_DMA_ACT], 1
    je .hc_yes
    mov esi, str_dm_h_pio
.hc_yes:
    call copy_z_adv
    jmp .hc_d
.hc_none:
    mov esi, str_dm_pio_s
    call copy_z_adv
.hc_d:
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 207
    mov esi, str_dm_h_dma
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 88
    mov esi, dm_line_buf
    mov edi, [thm_accent]
    call gfx_draw_string

    ; PCI Storage Controller (y=225)
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 225
    mov esi, str_dm_h_pci
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    mov ecx, [pci_count]
    mov esi, PCI_TABLE_ADDR
.pc_scan:
    test ecx, ecx
    jz .pc_none
    cmp byte [esi + PE_CLASS], 0x01
    je .pc_found
    add esi, PCI_ENTRY_SZ
    dec ecx
    jmp .pc_scan
.pc_found:
    mov edi, esi
    call pci_device_name
    jmp .pc_draw
.pc_none:
    mov esi, str_dm_h_pcidef
.pc_draw:
    mov eax, [cli_x]
    add eax, 106
    mov ebx, [cli_y]
    add ebx, 225
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; Live I/O counters (y=243, 261, 279)
    mov edi, dm_line_buf
    mov esi, [dm_cur_ad]
    mov eax, [esi + AD_IO_OPS]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_h_err
    call copy_z_adv
    mov eax, [dm_cur_ad]
    mov eax, [eax + AD_IO_ERRS]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 243
    mov esi, str_dm_h_ops
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 88
    mov esi, dm_line_buf
    call gfx_draw_string

    mov edi, dm_line_buf
    mov esi, [dm_cur_ad]
    mov eax, [esi + AD_RD_SECS]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_h_sec
    call copy_z_adv
    mov eax, [dm_cur_ad]
    mov eax, [eax + AD_RD_SECS]
    shr eax, 1
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_h_kbp
    call copy_z_adv
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 261
    mov esi, str_dm_h_rd
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 88
    mov esi, dm_line_buf
    call gfx_draw_string

    mov edi, dm_line_buf
    mov esi, [dm_cur_ad]
    mov eax, [esi + AD_WR_SECS]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_h_sec
    call copy_z_adv
    mov eax, [dm_cur_ad]
    mov eax, [eax + AD_WR_SECS]
    shr eax, 1
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_h_kbp
    call copy_z_adv
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 279
    mov esi, str_dm_h_wr
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 88
    mov esi, dm_line_buf
    call gfx_draw_string

    ; Divider (y=297)
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 297
    mov ecx, [cli_w]
    sub ecx, 28
    mov esi, [thm_grid_line]
    call gfx_hline

    ; Self-Test & Benchmark results (y=302, 319, 336)
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 302
    mov esi, str_dm_h_ver
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    mov ebp, [dm_cur_di]
    mov edi, dm_line_buf
    mov al, [ebp + DI_VER_STAT]
    cmp al, 1
    je .hv_p
    cmp al, 2
    je .hv_f
    mov esi, str_dm_h_nr
    call copy_z_adv
    mov byte [edi], 0
    mov edi, 0x008AA4B8
    jmp .hv_d
.hv_p:
    mov esi, str_dm_st_vp
    call copy_z_adv
    mov eax, [ebp + DI_VER_SECS]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_st_vs
    call copy_z_adv
    mov byte [edi], 0
    mov edi, 0x0040F090
    jmp .hv_d
.hv_f:
    mov esi, str_dm_st_vf
    call copy_z_adv
    mov byte [edi], 0
    mov edi, 0x00FF5050
.hv_d:
    mov eax, [cli_x]
    add eax, 126
    mov esi, dm_line_buf
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 319
    mov esi, str_dm_h_bnc
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    mov ebp, [dm_cur_di]
    mov eax, [ebp + DI_BENCH_KBS]
    test eax, eax
    jz .hb_nr
    mov edi, dm_line_buf
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dm_st_kbs
    call copy_z_adv
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 126
    mov esi, dm_line_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    jmp .hb_fl
.hb_nr:
    mov eax, [cli_x]
    add eax, 126
    mov esi, str_dm_h_nr
    mov edi, 0x008AA4B8
    call gfx_draw_string
.hb_fl:
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 336
    mov esi, str_dm_h_fl
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    mov ebp, [dm_cur_di]
    mov al, [ebp + DI_FLUSH_STAT]
    cmp al, 1
    je .hf_ok
    cmp al, 2
    je .hf_er
    mov esi, str_dm_h_nr
    mov edi, 0x008AA4B8
    jmp .hf_d
.hf_ok:
    mov esi, str_dm_h_fok
    mov edi, 0x0040F090
    jmp .hf_d
.hf_er:
    mov esi, str_dm_h_fer
    mov edi, 0x00FF5050
.hf_d:
    mov eax, [cli_x]
    add eax, 126
    call gfx_draw_string

    ; --- Action Bar (y=364..388, height 24px) ---
.action_bar:
    mov eax, 10
    mov ebx, 364
    mov ecx, 62
    mov esi, str_dm_btn_res
    call diag_draw_btn

    mov eax, 76
    mov ebx, 364
    mov ecx, 58
    mov esi, str_dm_btn_mnt
    call diag_draw_btn

    mov eax, 138
    mov ebx, 364
    mov ecx, 58
    mov esi, str_dm_btn_ver
    call diag_draw_btn

    mov eax, 200
    mov ebx, 364
    mov ecx, 56
    mov esi, str_dm_btn_bnc
    call diag_draw_btn

    mov eax, 260
    mov ebx, 364
    mov ecx, 68
    mov edx, 24
    mov esi, str_dm_btn_fmt
    xor edi, edi
    cmp byte [dm_fmt_arm], 1
    jne .df_b
    mov esi, str_dm_btn_fmt2
    mov edi, 2
.df_b:
    call ui_draw_btn

    mov eax, 332
    mov ebx, 364
    mov ecx, 92
    mov edx, 24
    mov esi, str_dm_btn_ins
    xor edi, edi
    cmp byte [dm_inst_arm], 1
    jne .di_b
    mov esi, str_dm_btn_ins2
    mov edi, 2
.di_b:
    call ui_draw_btn

    mov eax, 428
    mov ebx, 364
    mov ecx, 60
    mov esi, str_dm_btn_fl
    call diag_draw_btn

    ; Status Bar
    mov esi, dm_status_buf
    mov edi, 0
    cmp byte [ata_drive_count], 0
    je .sb_go
    mov edi, dm_badge_buf
    push edi
    mov al, [dm_sel_drive]
    call dm_fmt_drive_tag
    mov byte [edi], 0
    pop edi
.sb_go:
    call ui_draw_status_bar

    popad
    ret

; ----------------------------------------------------------------------------
; disk_mgr_term_list: Terminal `diskinfo` / `lsblk` output for all drives
; ----------------------------------------------------------------------------
disk_mgr_term_list:
    pushad
    mov esi, str_dmt_hdr
    mov al, 1
    call term_print
    cmp byte [ata_drive_count], 0
    jne .lp_init
    mov esi, str_dm_no_drv
    mov al, 4
    call term_print
    popad
    ret
.lp_init:
    xor ecx, ecx
.lp:
    movzx eax, byte [ata_drive_count]
    cmp ecx, eax
    jae .mnt_sum
    push ecx
    imul esi, ecx, ATA_DRV_SZ
    add esi, ata_drive_table
    imul ebp, ecx, DI_SZ
    add ebp, DISK_INFO_TBL

    mov edi, dm_line_buf
    mov al, cl
    call dm_fmt_drive_tag
    mov word [edi], ' ['
    add edi, 2
    push esi
    call dm_ch_short
    call copy_z_adv
    pop esi
    mov word [edi], '] '
    add edi, 2
    push esi
    add esi, AD_MODEL
    mov ecx, 24
.tl_mdl:
    lodsb
    test al, al
    jz .tl_mdl_d
    stosb
    dec ecx
    jnz .tl_mdl
.tl_mdl_d:
    pop esi
    mov byte [edi], ' '
    inc edi
    cmp byte [esi + AD_TYPE], ATA_TYPE_ATAPI
    jne .tl_hdd
    push esi
    mov esi, str_dm_opt_sz
    call copy_z_adv
    pop esi
    jmp .tl_st
.tl_hdd:
    mov eax, [esi + AD_SIZE_MB]
    call dm_fmt_size_mb
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
.tl_st:
    mov byte [edi], ' '
    inc edi
    cmp byte [esi + AD_TYPE], ATA_TYPE_ATAPI
    je .tl_cd
    cmp byte [fs_mounted], 1
    jne .tl_nm
    mov al, [esp]
    cmp al, [fs_mounted_drive]
    jne .tl_nm
    mov esi, str_dm_b_mnt
    jmp .tl_cp
.tl_nm:
    cmp byte [ebp + DI_FS_TYPE], 1
    je .tl_f32
    cmp byte [ebp + DI_FS_TYPE], 2
    je .tl_prt
    mov esi, str_dm_b_raw
    jmp .tl_cp
.tl_f32:
    mov esi, str_dm_b_f32
    jmp .tl_cp
.tl_prt:
    mov esi, str_dm_b_prt
    jmp .tl_cp
.tl_cd:
    mov esi, str_dm_b_cd
.tl_cp:
    call copy_z_adv
    mov byte [edi], 0
    mov esi, dm_line_buf
    xor al, al
    call term_print
    pop ecx
    inc ecx
    jmp .lp

.mnt_sum:
    cmp byte [fs_mounted], 1
    jne .not_mnt
    mov edi, dm_line_buf
    mov esi, str_dmt_mnt
    call copy_z_adv
    mov al, [fs_mounted_drive]
    call dm_fmt_drive_tag
    mov esi, str_dk_f32_p
    call copy_z_adv
    mov eax, [fat_part_lba]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dk_f32_f
    call copy_z_adv
    mov eax, [fat_free_clus]
    imul eax, [fat_spc]
    shr eax, 1
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dk_f32_c
    call copy_z_adv
    mov eax, [fs_file_count]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], 0
    mov esi, dm_line_buf
    mov al, 2
    call term_print
    popad
    ret
.not_mnt:
    mov esi, str_dk_mnt_n
    mov al, 3
    call term_print
    popad
    ret

; ----------------------------------------------------------------------------
; Disk Manager State & Strings
; ----------------------------------------------------------------------------
dm_sel_drive:       db 0
dm_subtab:          db 0
dm_fmt_arm:         db 0
dm_inst_arm:        db 0
dm_prev_mnt_ok:     db 0
dm_prev_mnt_idx:    db 0xFF
dm_saved_base:      dw 0
dm_saved_id:        db 0
dm_act_idx:         dd 0
dm_fat_part_lba:    dd 0
dm_data_secs:       dd 0
dm_tot_clus:        dd 0
dm_bench_tot:       dd 0
dm_bench_rem:       dd 0
dm_bench_lba:       dd 0
dm_bench_t0:        dd 0
dm_bench_c0_lo:     dd 0
dm_bench_c0_hi:     dd 0
dm_bench_c1_lo:     dd 0
dm_bench_c1_hi:     dd 0
dm_row_idx:         dd 0
dm_row_y:           dd 0
dm_cur_ad:          dd 0
dm_cur_di:          dd 0
dm_status_buf:      times 68 db 0
dm_badge_buf:       times 8 db 0
dm_line_buf:        times 112 db 0

str_dm_hdr:         db "CONNECTED DRIVES", 0
str_dm_drvs_s:      db " Drives | ", 0
str_dm_bmdma:       db "BM-DMA ", 0
str_dm_pio_s:       db "PIO Mode", 0
str_ch_drv:         db "DRV", 0
str_ch_ch:          db "CH", 0
str_ch_mdl:         db "MODEL", 0
str_ch_sz:          db "SIZE", 0
str_ch_md:          db "MODE", 0
str_ch_st:          db "STATUS", 0
str_ph_num:         db "#", 0
str_ph_act:         db "ACT", 0
str_ph_type:        db "TYPE", 0
str_ph_lba:         db "START LBA", 0
str_ph_sec:         db "SECTORS", 0
str_ph_sz:          db "SIZE", 0
str_dm_h_pci:       db "PCI Ctrl:", 0
str_dm_h_pcidef:    db "Standard Legacy IDE", 0
str_dm_col_hdr:     db "DRV  CH     MODEL                     SIZE      MODE   STATUS", 0
str_dm_no_drv:      db "No ATA/ATAPI storage drives detected.", 0
str_dm_pm:          db "PRI-M", 0
str_dm_usb:         db "USB", 0
str_dm_usbl:        db "USB Mass Storage (UHCI BOT)", 0
str_dm_ps:          db "PRI-S", 0
str_dm_sm:          db "SEC-M", 0
str_dm_ss:          db "SEC-S", 0
str_dm_pml:         db "Primary Master", 0
str_dm_psl:         db "Primary Slave", 0
str_dm_sml:         db "Secondary Master", 0
str_dm_ssl:         db "Secondary Slave", 0
str_dm_optical:     db "Optical (ATAPI)", 0
str_dm_opt_sz:      db "OPTICAL", 0
str_dm_d48:         db "DMA48", 0
str_dm_d28:         db "DMA28", 0
str_dm_p48:         db "PIO48", 0
str_dm_p28:         db "PIO28", 0
str_dm_atapi:       db "ATAPI", 0
str_dm_b_mnt:       db "[MOUNT]", 0
str_dm_b_f32:       db "[FAT32]", 0
str_dm_b_prt:       db "[PART]", 0
str_dm_b_raw:       db "[RAW]", 0
str_dm_b_cd:        db "[CDROM]", 0

str_dm_st0:         db "Details", 0
str_dm_st1:         db "Partitions", 0
str_dm_st2:         db "Health/IO", 0

str_dm_lbl_mdl:     db "Model:", 0
str_dm_lbl_ser:     db "Serial:", 0
str_dm_lbl_fw:      db "FW:", 0
str_dm_lbl_bus:     db "Bus/IO:", 0
str_dm_lbl_cap:     db "Capacity:", 0
str_dm_lbl_geo:     db "Geometry:", 0
str_dm_lbl_trn:     db "Transfer:", 0
str_dm_lbl_fea:     db "Features:", 0
str_dm_lbl_vol:     db "Volume:", 0

str_dm_lp_op:       db " (", 0
str_dm_lp_op2:      db "  (", 0
str_dm_irq14:       db " IRQ14)", 0
str_dm_irq15:       db " IRQ15)", 0
str_dm_cap_cd:      db "Removable Optical Media (ATAPI)", 0
str_dm_secs_x:      db " sec x ", 0
str_dm_geo_cd:      db "ATAPI Packet / 2048 B logical", 0
str_dm_chs_s:       db " CHS  ", 0
str_dm_ssd:         db "SSD", 0
str_dm_rpm_s:       db " RPM", 0
str_dm_hdd_s:       db "ATA HDD", 0
str_dm_tr_l48:      db "LBA48  ", 0
str_dm_tr_l28:      db "LBA28  ", 0
str_dm_tr_dma:      db "BM-DMA", 0
str_dm_tr_pio:      db "PIO", 0
str_dm_tr_ver:      db "  ATA-", 0
str_dm_ft_wc:       db "WCache:", 0
str_dm_ft_sm:       db "  SMART:", 0
str_dm_ft_rm:       db "  Rem:", 0
str_dm_on:          db "ON", 0
str_dm_off:         db "OFF", 0
str_dm_na:          db "N/A", 0
str_dm_yes:         db "YES", 0
str_dm_no:          db "NO", 0
str_dm_v_f32:       db "FAT32 '", 0
str_dm_v_free:      db "' ", 0
str_dm_mb_free:     db " MB free", 0
str_dm_v_raw:       db "Unformatted / Raw Disk", 0
str_dm_v_cd:        db "ATAPI Optical Drive", 0
str_dm_v_oth:       db "Non-FAT32 Partition(s)", 0

str_dm_pt_sch:      db "Scheme: ", 0
str_dm_pt_mbr:      db "MBR (0xAA55)", 0
str_dm_pt_gpt:      db "GPT Protective", 0
str_dm_pt_raw:      db "Unpartitioned / Raw", 0
str_dm_pt_bdrv:     db "   BIOS Boot: ", 0
str_dm_pt_hdr:      db "#  ACT  TYPE               START_LBA   SECTORS     SIZE", 0
str_dm_f_lbl:       db "Label: ", 0
str_dm_f_ser:       db "   VolID: ", 0
str_dm_f_cls:       db "   Clus: ", 0
str_dm_f_fr:        db "Free: ", 0
str_dm_f_of:        db " / ", 0
str_dm_f_kb:        db " KB", 0
str_dm_f_it:        db "   Items: ", 0
str_dm_pt_nf:       db "No mounted FAT32 filesystem on this drive.", 0

str_pt_empty:       db "(empty)", 0
str_pt_ext:         db "Extended", 0
str_pt_f16:         db "FAT16", 0
str_pt_ntfs:        db "NTFS/HPFS", 0
str_pt_f32:         db "FAT32", 0
str_pt_f32l:        db "FAT32 LBA", 0
str_pt_swap:        db "Linux Swap", 0
str_pt_lnx:         db "Linux", 0
str_pt_gpt:         db "GPT Prot", 0
str_pt_other:       db "Other", 0

str_dm_h_sm:        db "SMART:", 0
str_dm_sm_ok:       db "PASSED (OK)", 0
str_dm_sm_wn:       db "WARNING!", 0
str_dm_sm_er:       db "ERROR", 0
str_dm_sm_na:       db "N/A", 0
str_dm_h_tmp:       db "Temp:", 0
str_dm_h_dma:       db "BusMaster:", 0
str_dm_h_bm1:       db "BAR4 ", 0
str_dm_h_act:       db " (DMA ACTIVE)", 0
str_dm_h_pio:       db " (PIO FALLBACK)", 0
str_dm_h_ops:       db "I/O Ops:", 0
str_dm_h_err:       db "   Errors: ", 0
str_dm_h_rd:        db "Read:", 0
str_dm_h_wr:        db "Write:", 0
str_dm_h_sec:       db " sec (", 0
str_dm_h_kbp:       db " KB)", 0
str_dm_h_ver:       db "Read Verify:", 0
str_dm_h_bnc:       db "Read Speed:", 0
str_dm_h_fl:        db "Cache Flush:", 0
str_dm_h_nr:        db "Not run yet", 0
str_dm_h_fok:       db "OK (0xE7)", 0
str_dm_h_fer:       db "FAILED", 0

str_dm_btn_res:     db "Rescan", 0
str_dm_btn_mnt:     db "Mount", 0
str_dm_btn_ver:     db "Verify", 0
str_dm_btn_bnc:     db "Bench", 0
str_dm_btn_fmt:     db "Format", 0
str_dm_btn_fmt2:    db "Format!", 0
str_dm_btn_ins:     db "Install OS", 0
str_dm_btn_ins2:    db "Install!", 0
str_dm_btn_fl:      db "Flush", 0

str_dm_st_found:    db "Detected ", 0
str_dm_st_drvs:     db " drive(s)", 0
str_dm_st_none:     db "No drives detected", 0
str_dm_st_rescan:   db "Rescan complete", 0
str_dm_st_mnt1:     db "Mounted ", 0
str_dm_st_mnt2:     db " as active FAT32 volume", 0
str_dm_st_mntf1:    db "ERR: No FAT32 on ", 0
str_dm_st_mntf2:    db " (kept prev)", 0
str_dm_st_cderr:    db "ERR: Optical (ATAPI) drive is read-only", 0
str_dm_st_nodrv:    db "ERR: Invalid drive index", 0
str_dm_st_vp:       db "PASS (", 0
str_dm_st_vs:       db " sec read)", 0
str_dm_st_vf:       db "FAIL: Read error", 0
str_dm_st_bn:       db "Seq Read: ", 0
str_dm_st_kbs:      db " KB/s", 0
str_dm_st_farm:     db "WARN: Click Format! again to wipe & format FAT32", 0
str_dm_st_iarm:     db "WARN: Click Install! again to install HackOS", 0
str_dm_st_fmt1:     db "Formatted ", 0
str_dm_st_fmt2:     db " as bootable FAT32", 0
str_dm_st_fmte:     db "ERR: FAT32 format failed", 0
str_dm_st_flok:     db "Cache flushed cleanly (0xE7)", 0
str_dm_st_fler:     db "ERR: Cache flush failed", 0
str_dmt_hdr:        db "CONNECTED STORAGE DRIVES:", 0
str_dmt_mnt:        db "ACTIVE MOUNT: ", 0
