; ============================================================================
; HackOS Kernel - Bare-Metal FAT32 + VFAT LFN Read/Write Driver (v0.19)
; ============================================================================
; Replaces HackFS v1 with a spec-compliant Microsoft FAT32 driver supporting:
;   - MBR Partition 1 (0x0C / 0x0B) auto-detection (fallback LBA 2048)
;   - Dual FAT1 + FAT2 updates & FSInfo sector maintenance
;   - VFAT Long File Names (LFN, attr=0x0F, 8.3 checksum validation)
;   - Hierarchical subdirectories: fs_cd, fs_mkdir, fs_get_cwd, '/' root paths
;   - Dynamic cluster-chain growth for both files and directories
;   - Bootable fs_format (writes /BOOT/KERNEL.LZ4 & /BOOT/IPW2200.FW!)
;   - Backward-compatible FS_DIR_BUF (256 x 64 B) cache & ABI for all apps
; ============================================================================

FS_MAX_FILES    equ 256
FS_ENTRY_SZ     equ 64
FS_MAX_SIZE     equ 65536
FS_LARGE_MAX    equ MEDIA_FILE_MAX
FSE_FLAG_DIR    equ 4

; Cached 64-byte directory entry layout (compatible with HackFS v1 callers)
FSE_NAME        equ 0                   ; char[32] NUL-terminated
FSE_FLAGS       equ 32                  ; 0=free, 1=user file, 3=sys, 4=dir
FSE_SIZE        equ 36                  ; dd file size in bytes
FSE_START       equ 40                  ; dd first FAT32 cluster
FSE_ALLOC       equ 44                  ; dd sector LBA of 8.3 dir entry
FSE_DATE        equ 48                  ; dd (year<<16)|(month<<8)|day
FSE_DIR_OFF     equ 52                  ; dw byte offset inside entry sector
FSE_LFN_CNT     equ 54                  ; db preceding LFN entries count
FSE_SHORT       equ 55                  ; db[8] reserved/unused

; FAT32 path scratch inside FAT_PATH_BUF (4 KB)
FAT_CWD_STR     equ (FAT_PATH_BUF + 0x000) ; 256 B current working dir string
FAT_SEG_BUF     equ (FAT_PATH_BUF + 0x100) ; 64 B current path segment
FAT_LFN_BUF     equ (FAT_PATH_BUF + 0x140) ; 256 B assembled LFN name
FAT_WORK_NAME   equ (FAT_PATH_BUF + 0x240) ; 256 B normalized filename/path
FAT_SHORT_BUF   equ (FAT_PATH_BUF + 0x340) ; 16 B generated 8.3 shortname
FAT_TMP_ENT     equ (FAT_PATH_BUF + 0x380) ; 64 B resolved entry struct
FAT_DIR_NAME    equ (FAT_PATH_BUF + 0x3C0) ; 256 B parent dir copy for fs_write
FAT_LEAF_BUF    equ (FAT_PATH_BUF + 0x4C0) ; 64 B leaf filename for fs_write
FAT_MKDIR_DOT   equ (FAT_PATH_BUF + 0x500) ; 64 B scratch
FAT_NEW_CWD     equ (FAT_PATH_BUF + 0x540) ; 256 B candidate CWD string

; ============================================================================
; fs_init: non-destructive FAT32 mount at boot
; ============================================================================
fs_init:
    call ata_init
    ; fall through into fs_mount_active

fs_mount_active:
    pushad
    mov byte [fs_mounted], 0
    mov byte [fs_mounted_drive], 0xFF
    mov dword [fat_cached_sec], 0xFFFFFFFF
    mov byte [fat_sec_dirty], 0
    mov dword [FAT_CWD_STR], 0x0000002F ; "/"

    cmp byte [ata_present], 1
    jne .done
    cmp dword [ata_sectors], 4096
    jb .done

    ; Read MBR (LBA 0) -> FS_IO_BUF
    xor eax, eax
    mov ecx, 1
    mov edi, FS_IO_BUF
    call ata_read_sectors
    jnc .done

    ; Find Partition 1 (0x0C or 0x0B), fallback BI_PART_LBA or 2048
    mov eax, [BOOTINFO_ADDR + BI_PART_LBA]
    test eax, eax
    jnz .def_ok
    mov eax, FAT_PART_LBA_DEF
.def_ok:
    mov [fat_part_lba], eax

    mov esi, FS_IO_BUF + 0x01BE
    mov ecx, 4
.pt_l:
    mov bl, [esi + 4]
    cmp bl, 0x0C
    je .pt_found
    cmp bl, 0x0B
    je .pt_found
    add esi, 16
    dec ecx
    jnz .pt_l
    ; No MBR 0x0C/0x0B partition: check if LBA 0 itself is a superfloppy FAT32 BPB
    cmp word [FS_IO_BUF + 510], 0xAA55
    jne .read_bpb
    cmp word [FS_IO_BUF + 11], 512
    jne .read_bpb
    cmp byte [FS_IO_BUF + 13], 0
    je .read_bpb
    cmp dword [FS_IO_BUF + 36], 0
    je .read_bpb
    cmp dword [FS_IO_BUF + 44], 2
    jb .read_bpb
    cmp dword [FS_IO_BUF + 82], "FAT3"
    jne .read_bpb
    cmp byte [FS_IO_BUF + 86], '2'
    jne .read_bpb
    mov dword [fat_part_lba], 0
    jmp .read_bpb
.pt_found:
    mov eax, [esi + 8]
    test eax, eax
    jz .read_bpb
    mov [fat_part_lba], eax

.read_bpb:
    ; Read BPB at fat_part_lba -> FS_SUPER_BUF
    mov eax, [fat_part_lba]
    mov ecx, 1
    mov edi, FS_SUPER_BUF
    call ata_read_sectors
    jnc .done

    cmp word [FS_SUPER_BUF + 510], 0xAA55
    jne .done
    cmp word [FS_SUPER_BUF + 11], 512   ; BPB_BytsPerSec == 512
    jne .done
    movzx eax, byte [FS_SUPER_BUF + 13] ; BPB_SecPerClus
    test eax, eax
    jz .done
    mov [fat_spc], eax
    movzx ebx, word [FS_SUPER_BUF + 14] ; BPB_RsvdSecCnt
    test ebx, ebx
    jz .done
    mov [fat_rsvd], ebx
    movzx ecx, byte [FS_SUPER_BUF + 16] ; BPB_NumFATs
    test ecx, ecx
    jz .done
    mov [fat_num_fats], ecx
    mov edx, [FS_SUPER_BUF + 36]        ; BPB_FATSz32
    test edx, edx
    jz .done
    mov [fat_sz32], edx
    mov esi, [FS_SUPER_BUF + 44]        ; BPB_RootClus
    cmp esi, 2
    jb .done
    mov [fat_root_clus], esi
    mov [fat_cwd_clus], esi

    ; fat_lba = fat_part_lba + fat_rsvd
    mov eax, [fat_part_lba]
    add eax, ebx
    mov [fat_lba], eax

    ; fat_data_lba = fat_lba + fat_num_fats * fat_sz32
    mov ebx, ecx
    imul ebx, edx
    add eax, ebx
    mov [fat_data_lba], eax

    ; fat_total_clus = (tot_sec - rsvd - num_fats * fat_sz32) / spc
    mov eax, [FS_SUPER_BUF + 32]        ; BPB_TotSec32
    sub eax, [fat_rsvd]
    sub eax, ebx
    jc .done
    xor edx, edx
    div dword [fat_spc]
    cmp eax, 16
    jb .done
    mov [fat_total_clus], eax

    ; Read FSInfo (fat_part_lba + 1) -> FS_SUPER_BUF + 512
    mov eax, [fat_part_lba]
    inc eax
    mov ecx, 1
    mov edi, FS_SUPER_BUF + 512
    call ata_read_sectors
    jnc .calc_free
    cmp dword [FS_SUPER_BUF + 512], 0x41615252
    jne .calc_free
    mov eax, [FS_SUPER_BUF + 512 + 488]
    cmp eax, [fat_total_clus]
    ja .calc_free
    mov [fat_free_clus], eax
    mov eax, [FS_SUPER_BUF + 512 + 492]
    cmp eax, 2
    jb .calc_free
    cmp eax, [fat_total_clus]
    ja .calc_free
    mov [fat_next_alloc], eax
    jmp .finish_mnt

.calc_free:
    mov dword [fat_next_alloc], 2
    call fat_recount_free

.finish_mnt:
    mov eax, [fat_free_clus]
    mov [fs_next_free], eax
    mov byte [fs_mounted], 1
    mov al, [ata_cur_drive]
    mov [fs_mounted_drive], al
    call fs_scan_dir_cache

.done:
    popad
    ret

; ============================================================================
; FAT Table Engine (cached sector + dual FAT1/FAT2 write + FSInfo update)
; ============================================================================
fat_clus_to_lba:
    push edx
    sub eax, 2
    mul dword [fat_spc]
    add eax, [fat_data_lba]
    pop edx
    ret

; fat_load_sec: EAX = FAT sector offset (0..fat_sz32-1) -> CF=1 ok
fat_load_sec:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    cmp eax, [fat_cached_sec]
    je .ok
    push eax
    call fat_flush_fat
    pop eax
    jnc .fail
    mov [fat_cached_sec], eax
    add eax, [fat_lba]
    mov ecx, 1
    mov edi, FAT_SEC_BUF
    call ata_read_sectors
    jnc .fail_inv
    mov byte [fat_sec_dirty], 0
.ok:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.fail_inv:
    mov dword [fat_cached_sec], 0xFFFFFFFF
.fail:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

fat_flush_fat:
    pushad
    cmp byte [fat_sec_dirty], 1
    jne .ok
    mov eax, [fat_cached_sec]
    cmp eax, [fat_sz32]
    jae .ok
    ; Write FAT1
    add eax, [fat_lba]
    mov ecx, 1
    mov esi, FAT_SEC_BUF
    call ata_write_sectors
    jnc .fail
    ; Write FAT2 (if num_fats >= 2)
    cmp dword [fat_num_fats], 2
    jb .clean
    mov eax, [fat_cached_sec]
    add eax, [fat_lba]
    add eax, [fat_sz32]
    mov ecx, 1
    mov esi, FAT_SEC_BUF
    call ata_write_sectors
    jnc .fail
.clean:
    mov byte [fat_sec_dirty], 0
.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

fat_flush_fsinfo:
    pushad
    cmp dword [FS_SUPER_BUF + 512], 0x41615252
    jne .ok
    mov eax, [fat_free_clus]
    mov [FS_SUPER_BUF + 512 + 488], eax
    mov [fs_next_free], eax
    mov eax, [fat_next_alloc]
    mov [FS_SUPER_BUF + 512 + 492], eax
    mov eax, [fat_part_lba]
    inc eax
    mov ecx, 1
    mov esi, FS_SUPER_BUF + 512
    call ata_write_sectors
    jnc .ok
    ; Update backup FSInfo at part_lba + 7
    mov eax, [fat_part_lba]
    add eax, 7
    mov ecx, 1
    mov esi, FS_SUPER_BUF + 512
    call ata_write_sectors
.ok:
    popad
    ret

; fat_get_entry: EAX = cluster -> CF=1, EAX = next cluster (masked 28-bit)
fat_get_entry:
    push ebx
    mov ebx, eax
    and ebx, 0x0FFFFFFF
    mov eax, ebx
    shr eax, 7                          ; 128 FAT32 entries per 512B sector
    cmp eax, [fat_sz32]
    jae .bad
    call fat_load_sec
    jnc .bad
    and ebx, 127
    mov eax, [FAT_SEC_BUF + ebx*4]
    and eax, 0x0FFFFFFF
    pop ebx
    stc
    ret
.bad:
    mov eax, 0x0FFFFFFF
    pop ebx
    clc
    ret

; fat_set_entry: EAX = cluster, EDX = new value (28-bit) -> CF=1
fat_set_entry:
    push ebx
    push ecx
    mov ebx, eax
    and ebx, 0x0FFFFFFF
    mov eax, ebx
    shr eax, 7
    cmp eax, [fat_sz32]
    jae .bad
    call fat_load_sec
    jnc .bad
    and ebx, 127
    mov ecx, [FAT_SEC_BUF + ebx*4]
    and ecx, 0xF0000000                 ; preserve top 4 reserved bits
    and edx, 0x0FFFFFFF
    or ecx, edx
    mov [FAT_SEC_BUF + ebx*4], ecx
    mov byte [fat_sec_dirty], 1
    pop ecx
    pop ebx
    stc
    ret
.bad:
    pop ecx
    pop ebx
    clc
    ret

fat_recount_free:
    pushad
    xor esi, esi                        ; free count
    mov ebx, 2
    mov ecx, [fat_total_clus]
    add ecx, 2                          ; max exclusive cluster
.l:
    cmp ebx, ecx
    jae .d
    mov eax, ebx
    call fat_get_entry
    jnc .d
    test eax, eax
    jnz .nx
    inc esi
.nx:
    inc ebx
    jmp .l
.d:
    mov [fat_free_clus], esi
    mov [fs_next_free], esi
    popad
    ret

; fat_alloc_cluster: allocates 1 free cluster, marks EOC, returns CF=1, EAX=clus
fat_alloc_cluster:
    push ebx
    push ecx
    push edx
    mov ebx, [fat_next_alloc]
    cmp ebx, 2
    jb .fix_b
    mov eax, [fat_total_clus]
    add eax, 2
    cmp ebx, eax
    jb .go
.fix_b:
    mov ebx, 2
.go:
    mov ecx, [fat_total_clus]
.scan:
    test ecx, ecx
    jz .full
    mov eax, ebx
    call fat_get_entry
    jnc .full
    test eax, eax
    jz .found
    inc ebx
    mov eax, [fat_total_clus]
    add eax, 2
    cmp ebx, eax
    jb .wrap_ok
    mov ebx, 2
.wrap_ok:
    dec ecx
    jmp .scan

.found:
    mov eax, ebx
    mov edx, 0x0FFFFFFF
    call fat_set_entry
    jnc .full
    cmp dword [fat_free_clus], 0
    je .nf_d
    dec dword [fat_free_clus]
.nf_d:
    lea eax, [ebx + 1]
    mov [fat_next_alloc], eax
    mov eax, ebx
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.full:
    pop edx
    pop ecx
    pop ebx
    xor eax, eax
    clc
    ret

; fat_free_chain: EAX = first cluster -> frees entire chain in FAT1/FAT2
fat_free_chain:
    pushad
    mov ebx, eax
.l:
    and ebx, 0x0FFFFFFF
    cmp ebx, 2
    jb .d
    cmp ebx, 0x0FFFFFF8
    jae .d
    mov eax, [fat_total_clus]
    add eax, 2
    cmp ebx, eax
    jae .d
    mov eax, ebx
    call fat_get_entry
    jnc .d
    push eax                            ; save next
    mov eax, ebx
    xor edx, edx
    call fat_set_entry
    inc dword [fat_free_clus]
    pop ebx
    jmp .l
.d:
    call fat_flush_fat
    call fat_flush_fsinfo
    popad
    ret

; fat_zero_cluster: EAX = cluster -> zeroes all sectors in cluster on disk
fat_zero_cluster:
    pushad
    call fat_clus_to_lba
    mov ebx, eax
    push ebx
    mov edi, FS_IO_BUF
    xor eax, eax
    mov ecx, 128
    rep stosd
    pop ebx
    mov edx, [fat_spc]
.l:
    mov eax, ebx
    mov ecx, 1
    mov esi, FS_IO_BUF
    call ata_write_sectors
    jnc .fail
    inc ebx
    dec edx
    jnz .l
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ============================================================================
; VFAT 8.3 & LFN Helpers
; ============================================================================
; fat_short_checksum: ESI = 11-byte 8.3 name -> AL = checksum
fat_short_checksum:
    push ecx
    push esi
    xor eax, eax
    mov ecx, 11
.l:
    ror al, 1
    add al, [esi]
    inc esi
    dec ecx
    jnz .l
    pop esi
    pop ecx
    ret

; Exact case-insensitive equality for NUL-terminated ESI vs EDI (CF=1 equal)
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

; fat_decode_83: ESI = 11-byte 8.3 name, EDI = dst (lowercased NUL-terminated)
fat_decode_83:
    pushad
    mov ecx, 8
.b:
    mov al, [esi]
    inc esi
    cmp al, ' '
    je .b_skip
    cmp al, 'A'
    jb .b_st
    cmp al, 'Z'
    ja .b_st
    add al, 32
.b_st:
    mov [edi], al
    inc edi
.b_skip:
    dec ecx
    jnz .b
    ; Check extension
    cmp byte [esi], ' '
    je .done
    mov byte [edi], '.'
    inc edi
    mov ecx, 3
.e:
    mov al, [esi]
    inc esi
    cmp al, ' '
    je .done
    cmp al, 'A'
    jb .e_st
    cmp al, 'Z'
    ja .e_st
    add al, 32
.e_st:
    mov [edi], al
    inc edi
    dec ecx
    jnz .e
.done:
    mov byte [edi], 0
    popad
    ret

; fat_lfn_extract_chunk: ESI = 32-byte LFN entry -> writes ASCII into FAT_LFN_BUF
fat_lfn_extract_chunk:
    pushad
    movzx eax, byte [esi]
    and eax, 0x1F
    test eax, eax
    jz .done
    dec eax
    imul eax, 13
    cmp eax, 240
    jae .done
    lea edi, [FAT_LFN_BUF + eax]
    mov ecx, 13
    xor ebx, ebx
.l:
    movzx edx, byte [fat_lfn_offs + ebx]
    mov ax, [esi + edx]
    test ax, ax
    jz .nul
    cmp ax, 0xFFFF
    je .done
    cmp ax, 127
    jbe .asc
    mov al, '?'
.asc:
    mov [edi], al
    inc edi
    inc ebx
    dec ecx
    jnz .l
    jmp .done
.nul:
    mov byte [edi], 0
.done:
    popad
    ret

fat_lfn_offs: db 1,3,5,7,9,14,16,18,20,22,24,28,30

; Unpack FAT16 date AX -> EAX = (year<<16)|(month<<8)|day
fat_unpack_date:
    push ebx
    push ecx
    movzx ebx, ax
    mov eax, ebx
    shr eax, 9
    add eax, 1980
    shl eax, 16
    mov ecx, ebx
    shr ecx, 5
    and ecx, 0x0F
    mov ah, cl
    and bl, 0x1F
    mov al, bl
    pop ecx
    pop ebx
    ret

; Pack RTC date -> AX = FAT16 date
fat_pack_date:
    push ebx
    mov eax, [rtc_year]
    sub eax, 1980
    jns .y_ok
    xor eax, eax
.y_ok:
    shl eax, 9
    movzx ebx, byte [rtc_month]
    shl ebx, 5
    or eax, ebx
    movzx ebx, byte [rtc_day]
    or eax, ebx
    pop ebx
    ret

; ============================================================================
; Directory Scanner: scans cluster chain EAX -> calls callback or fills cache
; ============================================================================
; fs_scan_dir_cache: scans fat_cwd_clus -> populates FS_DIR_BUF & fs_file_count
fs_scan_dir_cache:
    pushad
    mov edi, FS_DIR_BUF
    xor eax, eax
    mov ecx, (FS_MAX_FILES * FS_ENTRY_SZ) / 4
    rep stosd
    mov dword [fs_file_count], 0
    cmp byte [fs_mounted], 1
    jne .done

    mov eax, [fat_cwd_clus]
    xor ebx, ebx                        ; mode 0 = fill FS_DIR_BUF
    xor esi, esi
    call fat_scan_dir_internal
.done:
    popad
    ret

; fat_scan_dir_internal:
;   EAX = dir start cluster
;   EBX = 0 (populate FS_DIR_BUF), 1 (search for ESI name -> FAT_TMP_ENT)
;   Output for EBX=1: CF=1 if found (FAT_TMP_ENT populated)
fat_scan_dir_internal:
    pushad
    mov [fsd_clus], eax
    mov [fsd_mode], bl
    mov [fsd_target], esi
    mov byte [fsd_lfn_valid], 0
    mov byte [fsd_lfn_cnt], 0
    mov byte [fsd_found], 0
    mov byte [FAT_LFN_BUF], 0

.cl_l:
    mov eax, [fsd_clus]
    cmp eax, 2
    jb .end
    cmp eax, 0x0FFFFFF8
    jae .end
    call fat_clus_to_lba
    mov [fsd_sec_lba], eax
    mov eax, [fat_spc]
    mov [fsd_sec_rem], eax

.sc_l:
    mov eax, [fsd_sec_lba]
    mov ecx, 1
    mov edi, FAT_DIR_SEC
    call ata_read_sectors
    jnc .end

    xor ebp, ebp                        ; byte offset inside sector (0..480)
.en_l:
    cmp ebp, 512
    jae .nx_sec
    lea esi, [FAT_DIR_SEC + ebp]
    mov al, [esi]
    test al, al
    jz .end
    cmp al, 0xE5
    je .clr_lfn
    mov ah, [esi + 11]
    cmp ah, 0x0F                        ; LFN entry?
    jne .reg_ent

    ; Handle LFN fragment
    test al, 0x40                       ; start of new LFN sequence
    jz .lfn_cont
    mov edi, FAT_LFN_BUF
    xor ecx, ecx
    push eax
    xor eax, eax
    mov ecx, 64
    rep stosd
    pop eax
    mov byte [fsd_lfn_valid], 1
    mov al, [esi + 13]
    mov [fsd_lfn_csum], al
    mov al, [esi]
    and al, 0x1F
    mov [fsd_lfn_cnt], al
    jmp .lfn_ext
.lfn_cont:
    cmp byte [fsd_lfn_valid], 1
    jne .nx_en
    mov al, [esi + 13]
    cmp al, [fsd_lfn_csum]
    jne .clr_lfn
.lfn_ext:
    call fat_lfn_extract_chunk
    jmp .nx_en

.clr_lfn:
    mov byte [fsd_lfn_valid], 0
    mov byte [fsd_lfn_cnt], 0
    jmp .nx_en

.reg_ent:
    test ah, 0x08                       ; skip volume label
    jnz .clr_lfn
    ; Skip "." entry always; skip ".." if in root
    cmp byte [esi], '.'
    jne .not_dot
    cmp byte [esi + 1], ' '
    je .clr_lfn
    cmp byte [esi + 1], '.'
    jne .not_dot
    cmp byte [esi + 2], ' '
    jne .not_dot
    mov eax, [fsd_clus]
    cmp eax, [fat_root_clus]
    je .clr_lfn
.not_dot:
    ; Decide display name: LFN if checksum matches, else decoded 8.3
    mov byte [FAT_WORK_NAME], 0
    cmp byte [fsd_lfn_valid], 1
    jne .use_83
    call fat_short_checksum
    cmp al, [fsd_lfn_csum]
    jne .use_83
    cmp byte [FAT_LFN_BUF], 0
    je .use_83
    push esi
    mov esi, FAT_LFN_BUF
    mov edi, FAT_WORK_NAME
    mov ecx, 63
    call sys_copy_bounded
    pop esi
    jmp .have_name
.use_83:
    mov byte [fsd_lfn_cnt], 0
    mov edi, FAT_WORK_NAME
    call fat_decode_83
.have_name:
    ; Reset LFN state for next entry
    movzx edx, byte [fsd_lfn_cnt]
    mov [fsd_cur_lfn], dl
    mov byte [fsd_lfn_valid], 0
    mov byte [fsd_lfn_cnt], 0

    cmp byte [fsd_mode], 1
    je .search_cmp

    ; Mode 0: append to FS_DIR_BUF if space remains
    mov ecx, [fs_file_count]
    cmp ecx, FS_MAX_FILES
    jae .nx_en
    imul edi, ecx, FS_ENTRY_SZ
    add edi, FS_DIR_BUF
    call .fill_ent
    inc dword [fs_file_count]
    jmp .nx_en

.search_cmp:
    push esi
    mov esi, FAT_WORK_NAME
    mov edi, [fsd_target]
    call str_icmp_exact
    pop esi
    jc .search_hit
    ; Also match raw 8.3 short name (use dedicated fsd_short_tmp so FAT_SHORT_BUF is never clobbered!)
    push esi
    mov edi, fsd_short_tmp
    call fat_decode_83
    mov esi, fsd_short_tmp
    mov edi, [fsd_target]
    call str_icmp_exact
    pop esi
    jnc .nx_en
.search_hit:
    mov edi, FAT_TMP_ENT
    call .fill_ent
    mov byte [fsd_found], 1
    jmp .end

.nx_en:
    add ebp, 32
    jmp .en_l
.nx_sec:
    inc dword [fsd_sec_lba]
    dec dword [fsd_sec_rem]
    jnz .sc_l
    mov eax, [fsd_clus]
    call fat_get_entry
    jnc .end
    mov [fsd_clus], eax
    jmp .cl_l

.end:
    cmp byte [fsd_mode], 1
    jne .ret_ok
    cmp byte [fsd_found], 1
    jne .ret_nf
.ret_ok:
    popad
    stc
    ret
.ret_nf:
    popad
    clc
    ret

; Helper: ESI = 32-byte disk dir entry, EDI = 64-byte FSE_* dst
.fill_ent:
    pushad
    push edi
    xor eax, eax
    mov ecx, FS_ENTRY_SZ / 4
    rep stosd
    pop edi
    push esi
    push edi
    mov esi, FAT_WORK_NAME
    mov ecx, 31
    call sys_copy_bounded
    pop edi
    pop esi
    ; Flags
    mov bl, 1
    test byte [esi + 11], 0x10          ; directory
    jz .not_d
    mov bl, FSE_FLAG_DIR
.not_d:
    mov [edi + FSE_FLAGS], bl
    ; File size
    mov eax, [esi + 28]
    mov [edi + FSE_SIZE], eax
    ; First cluster
    movzx eax, word [esi + 20]
    shl eax, 16
    mov ax, [esi + 26]
    mov [edi + FSE_START], eax
    ; Dir entry disk location
    mov eax, [fsd_sec_lba]
    mov [edi + FSE_ALLOC], eax
    mov [edi + FSE_DIR_OFF], bp
    mov al, [fsd_cur_lfn]
    mov [edi + FSE_LFN_CNT], al
    ; Date
    mov ax, [esi + 24]
    call fat_unpack_date
    mov [edi + FSE_DATE], eax
    popad
    ret

; ============================================================================
; Path Resolution & Public Read/Find API
; ============================================================================
; fat_split_dir_leaf: ESI = path -> writes parent dir to FAT_DIR_NAME,
;   leaf name to FAT_LEAF_BUF, returns AL = 1 if rooted at '/'
fat_split_dir_leaf:
    pushad
    mov byte [FAT_DIR_NAME], 0
    mov byte [FAT_LEAF_BUF], 0
    xor ebx, ebx                        ; is_abs
    cmp byte [esi], '/'
    jne .not_abs
    mov bl, 1
    inc esi
.not_abs:
    ; Copy remaining path into FAT_WORK_NAME and find last '/'
    mov edi, FAT_WORK_NAME
    mov ecx, 250
    call sys_copy_bounded
    mov esi, FAT_WORK_NAME
    xor edx, edx                        ; last slash ptr (0 = none)
.fsl:
    lodsb
    test al, al
    jz .fsl_d
    cmp al, '/'
    jne .fsl
    lea edx, [esi - 1]
    jmp .fsl
.fsl_d:
    test edx, edx
    jz .no_slash
    mov byte [edx], 0
    mov edi, FAT_DIR_NAME
    test bl, bl
    jz .d_rel
    mov byte [edi], '/'
    inc edi
.d_rel:
    mov esi, FAT_WORK_NAME
    mov ecx, 250
    call sys_copy_bounded
    lea esi, [edx + 1]
    mov edi, FAT_LEAF_BUF
    mov ecx, 63
    call sys_copy_bounded
    jmp .done
.no_slash:
    test bl, bl
    jz .r_rel
    mov word [FAT_DIR_NAME], 0x002F     ; "/"
.r_rel:
    mov esi, FAT_WORK_NAME
    mov edi, FAT_LEAF_BUF
    mov ecx, 63
    call sys_copy_bounded
.done:
    popad
    ret

; fat_walk_dir_path: ESI = dir path (empty -> CWD, "/" -> root) -> CF=1, EAX=clus
fat_walk_dir_path:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    mov eax, [fat_cwd_clus]
    cmp byte [esi], 0
    je .ok
    cmp byte [esi], '/'
    jne .seg_loop
    mov eax, [fat_root_clus]
.sk_sl:
    cmp byte [esi], '/'
    jne .seg_loop
    inc esi
    jmp .sk_sl
.seg_loop:
    cmp byte [esi], 0
    je .ok
    ; Copy next path segment -> FAT_SEG_BUF
    mov edi, FAT_SEG_BUF
    mov ecx, 62
.sg_c:
    mov bl, [esi]
    test bl, bl
    jz .sg_d
    cmp bl, '/'
    je .sg_d
    mov [edi], bl
    inc edi
    inc esi
    dec ecx
    jnz .sg_c
.sg_d:
    mov byte [edi], 0
    cmp byte [esi], '/'
    jne .sg_ns
    inc esi
.sg_ns:
    ; Handle "."
    cmp word [FAT_SEG_BUF], 0x002E
    je .seg_loop
    ; Search segment inside directory cluster EAX
    mov ebx, 1
    push esi
    mov esi, FAT_SEG_BUF
    call fat_scan_dir_internal
    pop esi
    jnc .fail
    cmp byte [FAT_TMP_ENT + FSE_FLAGS], FSE_FLAG_DIR
    jne .fail
    mov eax, [FAT_TMP_ENT + FSE_START]
    test eax, eax
    jnz .seg_loop
    mov eax, [fat_root_clus]            ; FAT32 ".." to root stores cluster 0!
    jmp .seg_loop
.ok:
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

; ----------------------------------------------------------------------------
; fs_find_file: ESI = filename or path (case-insensitive)
; Output: CF=1 -> EDI = entry ptr, EAX = index (or 0 if via path); CF=0 nf
; ----------------------------------------------------------------------------
fs_find_file:
    push ebx
    push ecx
    push edx
    push esi
    cmp byte [fs_mounted], 1
    jne .nf
    test esi, esi
    jz .nf
    cmp byte [esi], 0
    je .nf

    ; Check if ESI contains '/'
    push esi
.chk_sl:
    lodsb
    test al, al
    jz .plain_cwd
    cmp al, '/'
    je .has_sl
    jmp .chk_sl
.has_sl:
    pop esi
    call fat_split_dir_leaf
    cmp byte [FAT_LEAF_BUF], 0
    je .nf
    mov esi, FAT_DIR_NAME
    call fat_walk_dir_path
    jnc .nf
    mov ebx, 1
    mov esi, FAT_LEAF_BUF
    call fat_scan_dir_internal
    jnc .nf
    mov edi, FAT_TMP_ENT
    xor eax, eax
    jmp .found

.plain_cwd:
    pop esi
    ; Fast scan of FS_DIR_BUF first
    xor ecx, ecx
    mov edi, FS_DIR_BUF
.l:
    cmp ecx, FS_MAX_FILES
    jae .try_disk
    cmp byte [edi + FSE_FLAGS], 0
    je .nx
    call str_icmp_exact
    jc .got_cache
.nx:
    add edi, FS_ENTRY_SZ
    inc ecx
    jmp .l
.got_cache:
    mov eax, ecx
    jmp .found

.try_disk:
    mov eax, [fat_cwd_clus]
    mov ebx, 1
    call fat_scan_dir_internal
    jnc .nf
    mov edi, FAT_TMP_ENT
    xor eax, eax
.found:
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.nf:
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; ----------------------------------------------------------------------------
; fs_read_file / fs_read_large:
;   ESI = name/path, EDI = dst, ECX = max_bytes
;   Output: CF=1, EAX = bytes_read (NUL-terminated if < max_bytes)
; ----------------------------------------------------------------------------
fs_read_file:
fs_read_large:
    pushad
    mov byte [fs_last_err], '0'
    mov [fs_tmp_dst], edi
    mov [fs_tmp_max], ecx
    cmp byte [fs_mounted], 1
    jne .fail_e1
    call fs_find_file
    jnc .fail_e2
    cmp byte [edi + FSE_FLAGS], FSE_FLAG_DIR
    je .fail_e3

    mov eax, [edi + FSE_SIZE]
    cmp eax, [fs_tmp_max]
    jbe .sz_ok
    mov eax, [fs_tmp_max]
.sz_ok:
    mov [fs_tmp_len], eax               ; bytes to read
    mov ebx, [edi + FSE_START]          ; current cluster
    mov [fr_clus], ebx
    mov edi, [fs_tmp_dst]
    mov edx, eax                        ; bytes remaining

.cl_l:
    test edx, edx
    jz .done_ok
    mov eax, [fr_clus]
    cmp eax, 2
    jb .fail_e4
    cmp eax, 0x0FFFFFF8
    jae .fail_e4
    call fat_clus_to_lba
    mov [fr_sec_lba], eax
    mov eax, [fat_spc]
    mov [fr_sec_rem], eax

.sc_l:
    test edx, edx
    jz .done_ok
    ; Full sector read direct to dst if edx >= 512, else via FS_IO_BUF
    cmp edx, 512
    jb .tail
    mov eax, [fr_sec_lba]
    mov ecx, 1
    push edx
    call ata_read_sectors
    pop edx
    jnc .fail_e5
    add edi, 512
    sub edx, 512
    jmp .nx_sc
.tail:
    push edi
    push edx
    mov eax, [fr_sec_lba]
    mov ecx, 1
    mov edi, FS_IO_BUF
    call ata_read_sectors
    pop edx
    pop edi
    jnc .fail_e5
    mov esi, FS_IO_BUF
    mov ecx, edx
    rep movsb
    xor edx, edx
    jmp .done_ok
.nx_sc:
    inc dword [fr_sec_lba]
    dec dword [fr_sec_rem]
    jnz .sc_l
    mov eax, [fr_clus]
    call fat_get_entry
    jnc .fail_e6
    mov [fr_clus], eax
    jmp .cl_l

.done_ok:
    mov eax, [fs_tmp_len]
    cmp eax, [fs_tmp_max]
    jae .no_nul
    mov ebx, [fs_tmp_dst]
    mov byte [ebx + eax], 0
.no_nul:
    mov [esp + 28], eax
    popad
    stc
    ret
.fail_e1:
    mov byte [fs_last_err], '1'
    jmp .fail
.fail_e2:
    mov byte [fs_last_err], '2'
    jmp .fail
.fail_e3:
    mov byte [fs_last_err], '3'
    jmp .fail
.fail_e4:
    mov byte [fs_last_err], '4'
    jmp .fail
.fail_e5:
    mov byte [fs_last_err], '5'
    jmp .fail
.fail_e6:
    mov byte [fs_last_err], '6'
.fail:
    popad
    xor eax, eax
    clc
    ret

; ============================================================================
; FAT32 Write Engine (8.3 + VFAT LFN creation, cluster chain allocation)
; ============================================================================
; Generates valid 8.3 short name in FAT_SHORT_BUF from FAT_LEAF_BUF;
; returns AL = 1 if LFN entries are needed, 0 if pure uppercase 8.3
fat_make_83_name:
    pushad
    mov edi, FAT_SHORT_BUF
    mov ecx, 11
    mov al, ' '
    rep stosb
    mov byte [fm83_need_lfn], 0

    mov esi, FAT_LEAF_BUF
    xor ecx, ecx                        ; base len (<=8)
    xor edx, edx                        ; seen dot
    xor ebx, ebx                        ; ext len (<=3)
    ; Check length & chars
.l:
    lodsb
    test al, al
    jz .d
    cmp al, '.'
    jne .not_dot
    test edx, edx
    jnz .force_lfn
    mov edx, 1
    jmp .l
.not_dot:
    ; Reject spaces / special chars for strict 8.3
    cmp al, ' '
    je .force_lfn
    cmp al, 'a'
    jb .up_ok
    cmp al, 'z'
    ja .up_ok
    mov byte [fm83_need_lfn], 1
    sub al, 32
.up_ok:
    test edx, edx
    jnz .ext
    cmp ecx, 8
    jae .force_lfn
    mov [FAT_SHORT_BUF + ecx], al
    inc ecx
    jmp .l
.ext:
    cmp ebx, 3
    jae .force_lfn
    mov [FAT_SHORT_BUF + 8 + ebx], al
    inc ebx
    jmp .l
.force_lfn:
    ; Build mangled XXXXXX~1.EXT short name
    mov byte [fm83_need_lfn], 1
    mov edi, FAT_SHORT_BUF
    mov ecx, 11
    mov al, ' '
    rep stosb
    mov esi, FAT_LEAF_BUF
    xor ecx, ecx
.mb:
    lodsb
    test al, al
    jz .mb_d
    cmp al, '.'
    je .mb_d
    cmp al, 'a'
    jb .mbu
    cmp al, 'z'
    ja .mbu
    sub al, 32
.mbu:
    cmp al, 'A'
    jb .mb_dig
    cmp al, 'Z'
    jbe .mb_keep
.mb_dig:
    cmp al, '0'
    jb .mb
    cmp al, '9'
    jbe .mb_keep
    cmp al, '_'
    jne .mb
.mb_keep:
    cmp ecx, 6
    jae .mb_d
    mov [FAT_SHORT_BUF + ecx], al
    inc ecx
    jmp .mb
.mb_d:
    test ecx, ecx
    jnz .mb_t
    mov dword [FAT_SHORT_BUF], "FILE"
    mov ecx, 4
.mb_t:
    mov byte [FAT_SHORT_BUF + ecx], '~'
    mov al, [fm83_tilde_seq]
    mov [FAT_SHORT_BUF + ecx + 1], al
    ; Copy last extension (up to 3 chars)
    mov esi, FAT_LEAF_BUF
    xor edx, edx
.fe:
    lodsb
    test al, al
    jz .fe_d
    cmp al, '.'
    jne .fe
    mov edx, esi
    jmp .fe
.fe_d:
    test edx, edx
    jz .d
    mov esi, edx
    xor ebx, ebx
.ce:
    lodsb
    test al, al
    jz .d
    cmp al, 'a'
    jb .ceu
    cmp al, 'z'
    ja .ceu
    sub al, 32
.ceu:
    cmp ebx, 3
    jae .d
    mov [FAT_SHORT_BUF + 8 + ebx], al
    inc ebx
    jmp .ce
.d:
    popad
    mov al, [fm83_need_lfn]
    ret

; fat_find_free_dir_slots: EAX = dir start cluster, ECX = contiguous slots needed (1..20)
; Output: CF=1, EAX = start slot sector LBA, BX = byte offset in sector (extends dir if full!)
fat_find_free_dir_slots:
    pushad
    mov [ff_dir_clus], eax
    mov [ff_need_cnt], ecx
    mov dword [ff_prev_clus], 0

.cl_l:
    mov eax, [ff_dir_clus]
    cmp eax, 2
    jb .extend_dir
    cmp eax, 0x0FFFFFF8
    jae .extend_dir
    mov [ff_prev_clus], eax
    call fat_clus_to_lba
    mov [ff_sec_lba], eax
    mov eax, [fat_spc]
    mov [ff_sec_rem], eax

.sc_l:
    mov eax, [ff_sec_lba]
    mov ecx, 1
    mov edi, FAT_DIR_SEC
    call ata_read_sectors
    jnc .fail

    ; Search for ff_need_cnt contiguous free slots INSIDE this sector
    xor ebp, ebp                        ; candidate byte offset
    xor edx, edx                        ; run length
    xor ebx, ebx                        ; run start offset
.en_l:
    cmp ebp, 512
    jae .nx_sc
    mov al, [FAT_DIR_SEC + ebp]
    test al, al
    jz .is_free
    cmp al, 0xE5
    je .is_free
    xor edx, edx
    jmp .nx_en
.is_free:
    test edx, edx
    jnz .run_inc
    mov ebx, ebp
.run_inc:
    inc edx
    cmp edx, [ff_need_cnt]
    jae .found
.nx_en:
    add ebp, 32
    jmp .en_l
.nx_sc:
    ; Convert any trailing 0x00 end-of-dir sentinels in this skipped sector
    ; to 0xE5 (deleted) so FAT32 readers keep scanning into later sectors/clusters.
    xor ebp, ebp
    xor edx, edx                        ; dirty flag
.nx_pad:
    cmp ebp, 512
    jae .nx_pad_done
    cmp byte [FAT_DIR_SEC + ebp], 0x00
    jne .nx_pad_c
    mov byte [FAT_DIR_SEC + ebp], 0xE5
    mov edx, 1
.nx_pad_c:
    add ebp, 32
    jmp .nx_pad
.nx_pad_done:
    test edx, edx
    jz .nx_adv
    mov eax, [ff_sec_lba]
    mov ecx, 1
    mov esi, FAT_DIR_SEC
    call ata_write_sectors
    jnc .fail
.nx_adv:
    inc dword [ff_sec_lba]
    dec dword [ff_sec_rem]
    jnz .sc_l
    mov eax, [ff_dir_clus]
    call fat_get_entry
    jnc .fail
    mov [ff_dir_clus], eax
    jmp .cl_l

.extend_dir:
.ext_alloc:
    call fat_alloc_cluster
    jnc .fail
    mov ebx, eax
    call fat_zero_cluster
    jnc .fail
    mov eax, [ff_prev_clus]
    test eax, eax
    jz .fail
    mov edx, ebx
    call fat_set_entry
    jnc .fail
    call fat_flush_fat
    call fat_flush_fsinfo
    mov eax, ebx
    call fat_clus_to_lba
    mov [ff_sec_lba], eax
    xor ebx, ebx
.found:
    mov eax, [ff_sec_lba]
    mov [esp + 28], eax                 ; EAX = sector LBA
    mov [esp + 16], ebx                 ; EBX = byte offset
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; fat_write_lfn_and_short:
;   EAX = dir_clus, ESI = FAT_LEAF_BUF, EDX = first_clus, ECX = file_size, BL = attr
fat_create_dir_entry:
    pushad
    mov [fcd_dir_clus], eax
    mov [fcd_fclus], edx
    mov [fcd_fsize], ecx
    mov [fcd_attr], bl

    ; Pick unique ~N suffix (1..9) if LFN needed
    mov byte [fm83_tilde_seq], '1'
.try_83:
    call fat_make_83_name
    mov [fcd_need_lfn], al
    cmp al, 1
    jne .got_83
    ; Check if generated 8.3 short name already exists in directory
    mov esi, FAT_SHORT_BUF
    mov edi, FAT_MKDIR_DOT
    call fat_decode_83
    mov eax, [fcd_dir_clus]
    mov ebx, 1
    mov esi, FAT_MKDIR_DOT
    call fat_scan_dir_internal
    jnc .got_83
    inc byte [fm83_tilde_seq]
    cmp byte [fm83_tilde_seq], '9'
    jbe .try_83
.got_83:

    ; Compute slot count = 1 + (need_lfn ? ceil(len / 13) : 0)
    mov dword [fcd_lfn_cnt], 0
    cmp byte [fcd_need_lfn], 1
    jne .no_lfn_cnt
    mov esi, FAT_LEAF_BUF
    call str_len
    add eax, 12
    xor edx, edx
    mov ecx, 13
    div ecx
    cmp eax, 15
    jbe .lfn_cap_ok
    mov eax, 15
.lfn_cap_ok:
    mov [fcd_lfn_cnt], eax
.no_lfn_cnt:
    mov ecx, [fcd_lfn_cnt]
    inc ecx                             ; total contiguous 32-byte slots

    ; Make sure short name is unique in directory (bump tilde up to '9')
    mov eax, [fcd_dir_clus]
    call fat_find_free_dir_slots
    jnc .fail
    mov [fcd_sec_lba], eax
    mov [fcd_off], ebx

    ; Read target sector -> FAT_DIR_SEC
    mov eax, [fcd_sec_lba]
    mov ecx, 1
    mov edi, FAT_DIR_SEC
    call ata_read_sectors
    jnc .fail

    ; Defensively convert any 0x00 slot before fcd_off into 0xE5
    xor ebp, ebp
.pad_pre:
    cmp ebp, [fcd_off]
    jae .pad_pre_d
    cmp byte [FAT_DIR_SEC + ebp], 0x00
    jne .pad_pre_n
    mov byte [FAT_DIR_SEC + ebp], 0xE5
.pad_pre_n:
    add ebp, 32
    jmp .pad_pre
.pad_pre_d:

    ; Compute 8.3 checksum
    mov esi, FAT_SHORT_BUF
    call fat_short_checksum
    mov [fcd_csum], al

    ; Emit LFN entries in reverse order (N..1)
    mov edi, [fcd_off]
    add edi, FAT_DIR_SEC
    mov edx, [fcd_lfn_cnt]
    test edx, edx
    jz .write_short
    mov esi, FAT_LEAF_BUF
    call str_len
    mov [fcd_name_len], eax

    mov ebx, edx                        ; seq = N down to 1
.lfn_loop:
    push edi
    xor eax, eax
    mov ecx, 8
    rep stosd
    pop edi
    mov al, bl
    cmp ebx, [fcd_lfn_cnt]
    jne .nl_last
    or al, 0x40
.nl_last:
    mov [edi + 0], al
    mov byte [edi + 11], 0x0F
    mov al, [fcd_csum]
    mov [edi + 13], al

    ; Fill 13 UCS-2 chars
    push ebx
    dec ebx
    imul ebx, 13                        ; base char index
    xor ecx, ecx
.ch_l:
    movzx edx, byte [fat_lfn_offs + ecx]
    lea eax, [ebx + ecx]
    cmp eax, [fcd_name_len]
    jb .ch_asc
    je .ch_nul
    mov word [edi + edx], 0xFFFF
    jmp .ch_nx
.ch_nul:
    mov word [edi + edx], 0x0000
    jmp .ch_nx
.ch_asc:
    movzx eax, byte [FAT_LEAF_BUF + eax]
    mov [edi + edx], ax
.ch_nx:
    inc ecx
    cmp ecx, 13
    jb .ch_l
    pop ebx

    add edi, 32
    dec ebx
    jnz .lfn_loop

.write_short:
    push edi
    xor eax, eax
    mov ecx, 8
    rep stosd
    pop edi
    mov esi, FAT_SHORT_BUF
    push edi
    mov ecx, 11
    rep movsb
    pop edi
    mov al, [fcd_attr]
    mov [edi + 11], al
    call fat_pack_date
    mov [edi + 16], ax
    mov [edi + 18], ax
    mov [edi + 24], ax
    mov eax, [fcd_fclus]
    mov [edi + 26], ax
    shr eax, 16
    mov [edi + 20], ax
    mov eax, [fcd_fsize]
    mov [edi + 28], eax

    ; Flush directory sector back to disk
    mov eax, [fcd_sec_lba]
    mov ecx, 1
    mov esi, FAT_DIR_SEC
    call ata_write_sectors
    jnc .fail

    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; fat_write_data_chain: EDX = src, ECX = len -> CF=1, EAX = first_clus (0 if len==0)
fat_write_data_chain:
    pushad
    mov [fw_src], edx
    mov [fw_rem], ecx
    mov dword [fw_first], 0
    mov dword [fw_prev], 0
    test ecx, ecx
    jz .ok

.cl_l:
    cmp dword [fw_rem], 0
    je .ok
    call fat_alloc_cluster
    jnc .fail
    mov ebx, eax                        ; new cluster
    cmp dword [fw_first], 0
    jne .link_prev
    mov [fw_first], ebx
    jmp .wr_cl
.link_prev:
    mov eax, [fw_prev]
    mov edx, ebx
    call fat_set_entry
    jnc .fail
.wr_cl:
    mov [fw_prev], ebx
    mov eax, ebx
    call fat_clus_to_lba
    mov [fw_sec_lba], eax
    mov eax, [fat_spc]
    mov [fw_sec_rem], eax

.sc_l:
    cmp dword [fw_rem], 0
    je .zero_rest
    cmp dword [fw_rem], 512
    jb .sc_tail
    mov eax, [fw_sec_lba]
    mov ecx, 1
    mov esi, [fw_src]
    call ata_write_sectors
    jnc .fail
    add dword [fw_src], 512
    sub dword [fw_rem], 512
    jmp .nx_sc
.sc_tail:
    mov edi, FS_IO_BUF
    xor eax, eax
    mov ecx, 128
    rep stosd
    mov esi, [fw_src]
    mov edi, FS_IO_BUF
    mov ecx, [fw_rem]
    rep movsb
    mov eax, [fw_sec_lba]
    mov ecx, 1
    mov esi, FS_IO_BUF
    call ata_write_sectors
    jnc .fail
    mov dword [fw_rem], 0
.zero_rest:
    jmp .nx_sc
.nx_sc:
    inc dword [fw_sec_lba]
    dec dword [fw_sec_rem]
    jnz .sc_l
    jmp .cl_l

.ok:
    call fat_flush_fat
    call fat_flush_fsinfo
    mov eax, [fw_first]
    mov [esp + 28], eax
    popad
    stc
    ret
.fail:
    call fat_flush_fat
    mov eax, [fw_first]
    test eax, eax
    jz .fd
    call fat_free_chain
.fd:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; fs_write_large / fs_write_file:
;   ESI = name/path, EDX = src, ECX = len (<=FS_LARGE_MAX), BL = flags (1/3)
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

    ; Resolve parent dir & leaf name
    call fat_split_dir_leaf
    cmp byte [FAT_LEAF_BUF], 0
    je .fail
    mov esi, FAT_DIR_NAME
    call fat_walk_dir_path
    jnc .fail
    mov [fw_dir_clus], eax

    ; Check if leaf already exists in parent dir
    mov eax, [fw_dir_clus]
    mov ebx, 1
    mov esi, FAT_LEAF_BUF
    call fat_scan_dir_internal
    jc .overwrite

    ; New file: write data chain & create dir entry
    mov edx, [fs_tmp_src]
    mov ecx, [fs_tmp_len]
    call fat_write_data_chain
    jnc .fail
    mov edx, eax                        ; first_clus
    mov eax, [fw_dir_clus]
    mov ecx, [fs_tmp_len]
    mov bl, 0x20                        ; ARCHIVE attribute
    call fat_create_dir_entry
    jnc .fail
    jmp .refresh

.overwrite:
    ; Free old cluster chain first, then write new chain & update 8.3 entry
    mov eax, [FAT_TMP_ENT + FSE_START]
    push dword [FAT_TMP_ENT + FSE_ALLOC]
    push word [FAT_TMP_ENT + FSE_DIR_OFF]
    test eax, eax
    jz .ow_wr
    call fat_free_chain
.ow_wr:
    mov edx, [fs_tmp_src]
    mov ecx, [fs_tmp_len]
    call fat_write_data_chain
    pop bx                              ; dir entry byte offset
    pop ecx                             ; dir entry sector LBA
    jnc .fail
    mov [fw_new_clus], eax
    push ebx
    push ecx
    mov eax, ecx
    mov ecx, 1
    mov edi, FAT_DIR_SEC
    call ata_read_sectors
    pop ecx
    pop ebx
    jnc .fail
    movzx ebx, bx
    lea edi, [FAT_DIR_SEC + ebx]
    mov eax, [fw_new_clus]
    mov [edi + 26], ax
    shr eax, 16
    mov [edi + 20], ax
    mov eax, [fs_tmp_len]
    mov [edi + 28], eax
    call fat_pack_date
    mov [edi + 24], ax
    mov eax, ecx
    mov ecx, 1
    mov esi, FAT_DIR_SEC
    call ata_write_sectors
    jnc .fail

.refresh:
    call fs_scan_dir_cache
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; fs_delete_file: ESI = filename/path -> CF=1 on success
; ----------------------------------------------------------------------------
fs_delete_file:
    pushad
    cmp byte [fs_mounted], 1
    jne .fail
    call fs_find_file
    jnc .fail
    cmp byte [edi + FSE_FLAGS], FSE_FLAG_DIR
    je .fail
    mov ebx, [edi + FSE_ALLOC]          ; dir entry sector LBA
    movzx edx, word [edi + FSE_DIR_OFF] ; byte offset in sector
    movzx ecx, byte [edi + FSE_LFN_CNT] ; preceding LFN entries
    mov eax, [edi + FSE_START]          ; first cluster

    ; Read dir sector, mark 8.3 entry + preceding LFN entries as 0xE5
    push eax
    push ecx
    push edx
    mov eax, ebx
    mov ecx, 1
    mov edi, FAT_DIR_SEC
    call ata_read_sectors
    pop edx
    pop ecx
    pop eax
    jnc .fail

    push eax
    lea edi, [FAT_DIR_SEC + edx]
    mov byte [edi], 0xE5
    ; Mark LFN entries immediately preceding in same sector
.del_lfn:
    test ecx, ecx
    jz .del_wr
    cmp edx, 32
    jb .del_wr
    sub edx, 32
    lea edi, [FAT_DIR_SEC + edx]
    cmp byte [edi + 11], 0x0F
    jne .del_wr
    mov byte [edi], 0xE5
    dec ecx
    jmp .del_lfn
.del_wr:
    mov eax, ebx
    mov ecx, 1
    mov esi, FAT_DIR_SEC
    call ata_write_sectors
    pop eax
    jnc .fail

    ; Free cluster chain
    test eax, eax
    jz .ref
    call fat_free_chain
.ref:
    call fs_scan_dir_cache
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ============================================================================
; Subdirectory API: fs_cd, fs_mkdir, fs_get_cwd
; ============================================================================
fs_cd:
    pushad
    cmp byte [fs_mounted], 1
    jne .fail
    test esi, esi
    jz .fail
    cmp byte [esi], 0
    je .ok
    call fat_walk_dir_path
    jnc .fail
    mov [fat_cwd_clus], eax

    ; Update fat_cwd_path string
    cmp eax, [fat_root_clus]
    jne .upd_str
    mov word [FAT_CWD_STR], 0x002F
    jmp .ref
.upd_str:
    cmp byte [esi], '/'
    jne .rel_str
    mov edi, FAT_CWD_STR
    mov ecx, 250
    call sys_copy_bounded
    jmp .strip_sl
.rel_str:
    ; Check ".."
    cmp word [esi], 0x2E2E
    jne .append_str
    cmp byte [esi + 2], 0
    jne .append_str
    mov edi, FAT_CWD_STR
    push esi
    mov esi, edi
    call str_len
    pop esi
    add edi, eax
.pop_l:
    cmp edi, FAT_CWD_STR + 1
    jbe .root_s
    dec edi
    cmp byte [edi], '/'
    jne .pop_l
    mov byte [edi], 0
    jmp .ref
.root_s:
    mov word [FAT_CWD_STR], 0x002F
    jmp .ref
.append_str:
    mov edi, FAT_CWD_STR
    push esi
    mov esi, edi
    call str_len
    pop esi
    cmp eax, 1
    jbe .ap_go
    mov byte [edi + eax], '/'
    inc eax
.ap_go:
    add edi, eax
    mov ecx, 200
    call sys_copy_bounded
.strip_sl:
    mov esi, FAT_CWD_STR
    call str_len
    cmp eax, 1
    jbe .ref
    cmp byte [FAT_CWD_STR + eax - 1], '/'
    jne .ref
    mov byte [FAT_CWD_STR + eax - 1], 0
.ref:
    call fs_scan_dir_cache
.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

fs_mkdir:
    pushad
    cmp byte [fs_mounted], 1
    jne .fail
    call fat_split_dir_leaf
    cmp byte [FAT_LEAF_BUF], 0
    je .fail
    mov esi, FAT_DIR_NAME
    call fat_walk_dir_path
    jnc .fail
    mov [fw_dir_clus], eax

    ; Already exists?
    mov eax, [fw_dir_clus]
    mov ebx, 1
    mov esi, FAT_LEAF_BUF
    call fat_scan_dir_internal
    jc .fail

    ; Allocate & zero 1 cluster for new directory
    call fat_alloc_cluster
    jnc .fail
    mov [fw_new_clus], eax
    call fat_zero_cluster
    jnc .fail

    ; Write "." and ".." entries in new directory cluster
    mov edi, FAT_DIR_SEC
    xor eax, eax
    mov ecx, 128
    rep stosd

    ; "."
    mov edi, FAT_DIR_SEC
    mov byte [edi], '.'
    mov ecx, 10
.d1: mov byte [edi + ecx], ' '
    dec ecx
    jnz .d1
    mov byte [edi + 11], 0x10
    mov eax, [fw_new_clus]
    mov [edi + 26], ax
    shr eax, 16
    mov [edi + 20], ax

    ; ".."
    mov edi, FAT_DIR_SEC + 32
    mov word [edi], 0x2E2E
    mov ecx, 9
.d2: mov byte [edi + ecx + 1], ' '
    dec ecx
    jnz .d2
    mov byte [edi + 11], 0x10
    mov eax, [fw_dir_clus]
    cmp eax, [fat_root_clus]
    jne .pp_ok
    xor eax, eax                        ; root ".." cluster MUST be 0 per FAT32 spec
.pp_ok:
    mov [edi + 26], ax
    shr eax, 16
    mov [edi + 20], ax

    mov eax, [fw_new_clus]
    call fat_clus_to_lba
    mov ecx, 1
    mov esi, FAT_DIR_SEC
    call ata_write_sectors
    jnc .fail

    ; Create entry in parent directory
    mov eax, [fw_dir_clus]
    mov edx, [fw_new_clus]
    xor ecx, ecx
    mov bl, 0x10
    call fat_create_dir_entry
    jnc .fail

    call fat_flush_fat
    call fat_flush_fsinfo
    call fs_scan_dir_cache
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

fs_get_cwd:
    push esi
    push edi
    push ecx
    mov esi, FAT_CWD_STR
    call sys_copy_bounded
    pop ecx
    pop edi
    pop esi
    ret

; ============================================================================
; fs_format: formats Partition 1 as bootable FAT32 & writes /BOOT/*
; ============================================================================
fs_format:
    pushad
    cmp byte [ata_present], 1
    jne .fail
    cmp dword [ata_sectors], 4096 + FAT_PART_LBA_DEF
    jb .fail

    ; Partition 1 starts at LBA 2048
    mov dword [fat_part_lba], FAT_PART_LBA_DEF
    mov eax, [ata_sectors]
    sub eax, FAT_PART_LBA_DEF
    mov [ffmt_part_secs], eax

    ; Dynamic SecPerClus (guarantees FAT32 >= 65525 clusters on standard drives)
    mov ebx, 1
    cmp eax, 262144
    jb .spc_ok
    mov ebx, 2
    cmp eax, 524288
    jb .spc_ok
    mov ebx, 4
    cmp eax, 1048576
    jb .spc_ok
    mov ebx, 8
    cmp eax, 16777216
    jb .spc_ok
    mov ebx, 16
.spc_ok:
    mov [fat_spc], ebx
    mov dword [fat_rsvd], 32
    mov dword [fat_num_fats], 2
    mov dword [fat_root_clus], 2
    mov dword [fat_cwd_clus], 2

    ; FATSz32 = ceil((part_secs - 32) / (128 * spc + 1))  [exact Microsoft formula]
    mov eax, [ffmt_part_secs]
    sub eax, 32
    mov ecx, ebx
    shl ecx, 7                          ; 128 * spc
    inc ecx                             ; (256 * spc + 2) / 2
    add eax, ecx
    dec eax
    xor edx, edx
    div ecx
    mov [fat_sz32], eax

    mov eax, [fat_part_lba]
    add eax, 32
    mov [fat_lba], eax
    mov ecx, [fat_sz32]
    shl ecx, 1                          ; 2 * fat_sz32
    add eax, ecx
    mov [fat_data_lba], eax

    ; Compute total clusters
    mov eax, [ffmt_part_secs]
    sub eax, 32
    sub eax, ecx
    xor edx, edx
    div dword [fat_spc]
    mov [fat_total_clus], eax
    dec eax                             ; reserve cluster 2 for root
    mov [fat_free_clus], eax
    mov [fs_next_free], eax
    mov dword [fat_next_alloc], 3

    ; Ensure MBR Partition 1 entry points to LBA 2048, type 0x0C
    xor eax, eax
    mov ecx, 1
    mov edi, FS_IO_BUF
    call ata_read_sectors
    jnc .fail
    mov byte [FS_IO_BUF + 0x1BE + 0], 0x80
    mov byte [FS_IO_BUF + 0x1BE + 4], 0x0C
    mov dword [FS_IO_BUF + 0x1BE + 8], FAT_PART_LBA_DEF
    mov eax, [ffmt_part_secs]
    mov [FS_IO_BUF + 0x1BE + 12], eax
    mov word [FS_IO_BUF + 510], 0xAA55
    xor eax, eax
    mov ecx, 1
    mov esi, FS_IO_BUF
    call ata_write_sectors
    jnc .fail

    ; Build BPB in FS_SUPER_BUF & write to part_lba and backup part_lba+6
    mov edi, FS_SUPER_BUF
    xor eax, eax
    mov ecx, 256
    rep stosd
    mov word [FS_SUPER_BUF + 0], 0x58EB
    mov byte [FS_SUPER_BUF + 2], 0x90
    mov dword [FS_SUPER_BUF + 3], "HACK"
    mov dword [FS_SUPER_BUF + 7], "OS19"
    mov word [FS_SUPER_BUF + 11], 512
    mov al, [fat_spc]
    mov [FS_SUPER_BUF + 13], al
    mov word [FS_SUPER_BUF + 14], 32
    mov byte [FS_SUPER_BUF + 16], 2
    mov byte [FS_SUPER_BUF + 21], 0xF8
    mov word [FS_SUPER_BUF + 24], 63
    mov word [FS_SUPER_BUF + 26], 255
    mov eax, [fat_part_lba]
    mov [FS_SUPER_BUF + 28], eax
    mov eax, [ffmt_part_secs]
    mov [FS_SUPER_BUF + 32], eax
    mov eax, [fat_sz32]
    mov [FS_SUPER_BUF + 36], eax
    mov dword [FS_SUPER_BUF + 44], 2
    mov word [FS_SUPER_BUF + 48], 1
    mov word [FS_SUPER_BUF + 50], 6
    mov byte [FS_SUPER_BUF + 64], 0x80
    mov byte [FS_SUPER_BUF + 66], 0x29
    mov dword [FS_SUPER_BUF + 67], 0x4841434B
    mov dword [FS_SUPER_BUF + 71], "HACK"
    mov dword [FS_SUPER_BUF + 75], "OS  "
    mov dword [FS_SUPER_BUF + 79], "   F"
    mov dword [FS_SUPER_BUF + 82], "FAT3"
    mov dword [FS_SUPER_BUF + 86], "2   "
    mov word [FS_SUPER_BUF + 510], 0xAA55

    mov eax, [fat_part_lba]
    mov ecx, 1
    mov esi, FS_SUPER_BUF
    call ata_write_sectors
    jnc .fail
    mov eax, [fat_part_lba]
    add eax, 6
    mov ecx, 1
    mov esi, FS_SUPER_BUF
    call ata_write_sectors
    jnc .fail

    ; Build FSInfo in FS_SUPER_BUF + 512 & write to part_lba+1 and backup +7
    mov dword [FS_SUPER_BUF + 512 + 0], 0x41615252
    mov dword [FS_SUPER_BUF + 512 + 484], 0x61417272
    mov eax, [fat_free_clus]
    mov [FS_SUPER_BUF + 512 + 488], eax
    mov dword [FS_SUPER_BUF + 512 + 492], 3
    mov dword [FS_SUPER_BUF + 512 + 508], 0xAA550000
    mov eax, [fat_part_lba]
    inc eax
    mov ecx, 1
    mov esi, FS_SUPER_BUF + 512
    call ata_write_sectors
    jnc .fail
    mov eax, [fat_part_lba]
    add eax, 7
    mov ecx, 1
    mov esi, FS_SUPER_BUF + 512
    call ata_write_sectors
    jnc .fail

    ; Show live progress toast during FAT32 format
    mov esi, str_prog_fmt
    mov edi, str_prog_fmt_fat
    mov eax, [fat_sz32]
    shl eax, 1
    call ui_progress_begin

    ; Zero FAT1 + FAT2 in fast 64-sector chunks
    mov edi, FS_IO_BUF
    xor eax, eax
    mov ecx, 64 * 128
    rep stosd
    mov ebx, [fat_lba]
    mov edx, [fat_sz32]
    shl edx, 1
    mov dword [ffmt_done_secs], 0
.zf_l:
    test edx, edx
    jz .zf_d
    mov ecx, edx
    cmp ecx, 64
    jbe .zf_go
    mov ecx, 64
.zf_go:
    push edx
    push ebx
    mov eax, ebx
    mov esi, FS_IO_BUF
    call ata_write_sectors
    pop ebx
    pop edx
    jnc .fail_prog
    add ebx, ecx
    sub edx, ecx
    add [ffmt_done_secs], ecx
    push eax
    push ebx
    push esi
    mov eax, [ffmt_done_secs]
    mov ebx, [fat_sz32]
    shl ebx, 1
    xor esi, esi
    call ui_progress_update
    pop esi
    pop ebx
    pop eax
    jmp .zf_l
.zf_d:
    call ui_progress_end
    ; Initialize FAT[0], FAT[1], FAT[2]
    mov dword [fat_cached_sec], 0xFFFFFFFF
    mov byte [fat_sec_dirty], 0
    mov eax, 0
    mov edx, 0x0FFFFFF8
    call fat_set_entry
    mov eax, 1
    mov edx, 0x0FFFFFFF
    call fat_set_entry
    mov eax, 2
    mov edx, 0x0FFFFFFF
    call fat_set_entry
    call fat_flush_fat

    ; Zero root directory cluster 2
    mov eax, 2
    call fat_zero_cluster
    jnc .fail

    mov word [FAT_CWD_STR], 0x002F
    mov byte [fs_mounted], 1
    mov al, [ata_cur_drive]
    mov [fs_mounted_drive], al

    ; Create /BOOT and copy kernel + Wi-Fi firmware so drive remains 100% bootable!
    mov esi, str_dir_boot_mk
    call fs_mkdir
    mov ecx, [BOOTINFO_ADDR + BI_KERN_LZ4_SZ]
    test ecx, ecx
    jz .seed_files
    mov esi, str_fn_boot_kern
    mov edx, KERNEL_CLEAN_COPY
    mov bl, 3
    call fs_write_large
    mov ecx, [BOOTINFO_ADDR + BI_FW_SIZE]
    test ecx, ecx
    jz .seed_files
    mov esi, str_fn_boot_fw
    mov edx, IWI_FW_DMA
    mov bl, 3
    call fs_write_large

.seed_files:
    mov esi, str_fn_welcome
    mov edx, str_seed_welcome
    push esi
    mov esi, edx
    call str_len
    mov ecx, eax
    pop esi
    mov bl, 1
    call fs_write_file

    mov esi, str_fn_index
    mov edx, str_seed_index
    push esi
    mov esi, edx
    call str_len
    mov ecx, eax
    pop esi
    mov bl, 1
    call fs_write_file

    call fs_save_all_state
    call fs_scan_dir_cache
    popad
    stc
    ret
.fail_prog:
    call ui_progress_end
.fail:
    mov byte [fs_mounted], 0
    mov byte [fs_mounted_drive], 0xFF
    popad
    clc
    ret

; ============================================================================
; OS State Persistence (root-anchored so CWD never breaks OS configs!)
; ============================================================================
fs_save_wifi:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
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

    ; 1. Load /wifi.cfg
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
    cmp al, 3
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

; ============================================================================
; FAT32 State & Seed Data
; ============================================================================
fs_mounted:       db 0
fs_last_err:      db '0'
fs_mounted_drive: db 0xFF
fs_next_free:     dd 0
fs_file_count:    dd 0

fat_part_lba:     dd FAT_PART_LBA_DEF
fat_spc:          dd 1
fat_rsvd:         dd 32
fat_num_fats:     dd 2
fat_sz32:         dd 0
fat_root_clus:    dd 2
fat_lba:          dd 0
fat_data_lba:     dd 0
fat_total_clus:   dd 0
fat_free_clus:    dd 0
fat_next_alloc:   dd 2
fat_cwd_clus:     dd 2
fat_cached_sec:   dd 0xFFFFFFFF
fat_sec_dirty:    db 0

fs_tmp_dst:       dd 0
fs_tmp_max:       dd 0
fs_tmp_name:      dd 0
fs_tmp_src:       dd 0
fs_tmp_len:       dd 0
fs_tmp_flags:     db 0

fsd_clus:         dd 0
fsd_mode:         db 0
fsd_target:       dd 0
fsd_sec_lba:      dd 0
fsd_sec_rem:      dd 0
fsd_lfn_valid:    db 0
fsd_lfn_csum:     db 0
fsd_lfn_cnt:      db 0
fsd_cur_lfn:      db 0
fsd_found:        db 0
fsd_short_tmp:    times 16 db 0

fr_clus:          dd 0
fr_sec_lba:       dd 0
fr_sec_rem:       dd 0

ff_dir_clus:      dd 0
ff_need_cnt:      dd 0
ff_prev_clus:     dd 0
ff_sec_lba:       dd 0
ff_sec_rem:       dd 0

fm83_need_lfn:    db 0
fm83_tilde_seq:   db '1'

fcd_dir_clus:     dd 0
fcd_fclus:        dd 0
fcd_fsize:        dd 0
fcd_attr:         db 0
fcd_need_lfn:     db 0
fcd_lfn_cnt:      dd 0
fcd_sec_lba:      dd 0
fcd_off:          dd 0
fcd_csum:         db 0
fcd_name_len:     dd 0

fw_src:           dd 0
fw_rem:           dd 0
fw_first:         dd 0
fw_prev:          dd 0
fw_sec_lba:       dd 0
fw_sec_rem:       dd 0
fw_dir_clus:      dd 0
fw_new_clus:      dd 0
ffmt_part_secs:   dd 0

str_prog_fmt:     db "Formatting FAT32 Volume...", 0
str_prog_fmt_fat: db "Zeroing FAT1 + FAT2 allocation tables", 0
ffmt_done_secs:   dd 0
str_dir_boot_mk:  db "/BOOT", 0
str_fn_boot_kern: db "/BOOT/KERNEL.LZ4", 0
str_fn_boot_fw:   db "/BOOT/IPW2200.FW", 0
str_fn_welcome:   db "/welcome.txt", 0
str_fn_index:     db "/index.htm", 0
str_fn_wifi:      db "/wifi.cfg", 0
str_fn_wacom:     db "/wacom.cal", 0
str_fn_cal:       db "/calendar.dat", 0
str_fn_gcal:      db "/gcal.cfg", 0
str_fn_notes:     db "/notes.txt", 0
str_fn_ui:        db "/ui.cfg", 0
str_fn_buttons:   db "/buttons.cfg", 0
str_fn_smb:       db "/smb.cfg", 0

str_seed_welcome:
    db "Welcome to HackOS v0.19 (FAT32 + Paging + Ring 3)!", 10
    db "Your files, Wi-Fi config, Wacom calibration,", 10
    db "Calendar events, and Notes persist across reboots.", 10, 0

str_seed_index:
    db "<html><head><title>HackOS Home</title></head><body>"
    db "<h1>HackOS v0.19 Local Web</h1><hr>"
    db "<p>Loaded directly from <b>FAT32</b> on ATA/IDE storage!</p>"
    db "<ul><li>Edit it in <b>Notepad</b> or click <b>HTML</b> above.</li>"
    db "<li>Browse live web: <a>http://frogfind.com</a> or <a>http://68k.news</a></li></ul>"
    db "</body></html>", 0
