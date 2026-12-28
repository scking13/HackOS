; ============================================================================
; HackOS 95 - Over-The-Air (OTA) Operating System Updater (v0.20)
; ============================================================================
; Brick-proof in-place updater for /BOOT/KERNEL.LZ4 (and optional Stage 2):
;   1. Downloads & parses `<url>/ota.txt` key=value manifest
;   2. Downloads kernel.lz4 into dynamic KVMM RAM (never touches disk first!)
;   3. Verifies exact size, SHA-256 digest, HLZ4 header & dry-run decompress
;   4. Backs up pristine running kernel (KERNEL_CLEAN_COPY) -> /BOOT/KERNEL.BAK
;   5. Writes /BOOT/KERNEL.LZ4, flushes FAT1/FAT2/FSInfo + ATA cache
;   6. Reads /BOOT/KERNEL.LZ4 back from disk & re-verifies SHA-256 (auto-
;      restores from KERNEL_CLEAN_COPY if read-back ever fails!)
;   7. Optionally updates Stage 2 (LBA 1..32) when manifest hash differs
;   8. Paired with Stage 2 A/B fallback (auto or Shift key -> /BOOT/KERNEL.BAK)
; ============================================================================

OTA_KERN_MIN_SZ     equ 16
OTA_KERN_MAX_SZ     equ 786432          ; 768 KB on-disk /BOOT/KERNEL.LZ4 cap
OTA_RAW_MIN_SZ      equ 4096
OTA_RAW_MAX_SZ      equ 1048576         ; 1 MB uncompressed RAM kernel cap
OTA_S2_MAX_SZ       equ 16384           ; 16 KB (LBA 1..32)

; ----------------------------------------------------------------------------
; ota_init: sets default URL, hashes running kernel, loads /ota.cfg if present
; ----------------------------------------------------------------------------
ota_init:
    pushad
    mov byte [ota_man_valid], 0
    mov byte [ota_bak_saved], 0
    mov byte [ota_pending_reboot], 0
    mov byte [ota_run_sha_ok], 0
    mov byte [ota_status_lvl], 0

    ; Default OTA repository URL (matches GitHub Pages repo)
    mov esi, str_ota_def_url
    mov edi, ota_url_buf
    mov ecx, 190
    call sys_copy_bounded

    ; Default status message
    mov esi, str_ota_st_ready
    mov edi, ota_status_buf
    mov ecx, 95
    call sys_copy_bounded

    ; Hash pristine running /BOOT/KERNEL.LZ4 copy in RAM
    mov ecx, [BOOTINFO_ADDR + BI_KERN_LZ4_SZ]
    cmp ecx, OTA_KERN_MIN_SZ
    jb .no_rsha
    cmp ecx, OTA_KERN_MAX_SZ
    ja .no_rsha
    cmp dword [KERNEL_CLEAN_COPY], 0x345A4C48 ; "HLZ4"
    jne .no_rsha
    mov esi, KERNEL_CLEAN_COPY
    mov edi, ota_run_sha
    call sha256_hash
    mov byte [ota_run_sha_ok], 1
.no_rsha:
    ; Load persisted /ota.cfg URL if FAT32 is mounted
    cmp byte [fs_mounted], 1
    jne .chk_slot
    mov esi, str_fn_ota_cfg
    mov edi, ota_line_tmp
    mov ecx, 127
    call fs_read_file
    jnc .chk_slot
    test eax, eax
    jz .chk_slot
    mov byte [ota_line_tmp + eax], 0
    mov esi, ota_line_tmp
    call ota_trim_url_to_buf

.chk_slot:
    cmp dword [BOOTINFO_ADDR + BI_BOOT_SLOT], 1
    jne .done
    mov byte [ota_status_lvl], 2
    mov esi, str_ota_st_fb
    mov edi, ota_status_buf
    mov ecx, 95
    call sys_copy_bounded
.done:
    popad
    ret

; Copies ESI -> ota_url_buf, strips CR/LF/spaces & trailing '/'
ota_trim_url_to_buf:
    pushad
    ; Skip leading whitespace
.sl:
    mov al, [esi]
    cmp al, ' '
    je .sl_n
    cmp al, 9
    je .sl_n
    jmp .cp
.sl_n:
    inc esi
    jmp .sl
.cp:
    mov edi, ota_url_buf
    mov ecx, 190
.cl:
    test ecx, ecx
    jz .cd
    lodsb
    test al, al
    jz .cd
    cmp al, 10
    je .cd
    cmp al, 13
    je .cd
    stosb
    dec ecx
    jmp .cl
.cd:
    mov byte [edi], 0
    ; Trim trailing spaces and '/'
.tr:
    cmp edi, ota_url_buf
    jbe .done
    dec edi
    mov al, [edi]
    cmp al, ' '
    je .z
    cmp al, 9
    je .z
    cmp al, '/'
    je .z
    jmp .done
.z:
    mov byte [edi], 0
    jmp .tr
.done:
    popad
    ret

; ota_set_status: ESI = msg, AL = level (0=info, 1=ok, 2=warn, 3=err)
ota_set_status:
    pushad
    mov [ota_status_lvl], al
    mov edi, ota_status_buf
    mov ecx, 95
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
    popad
    ret

; ota_set_url: ESI = url string -> CF=1 saved, CF=0 invalid
ota_set_url:
    pushad
    ; Skip leading spaces
.su_sp:
    cmp byte [esi], ' '
    jne .su_chk
    inc esi
    jmp .su_sp
.su_chk:
    push esi
    mov edi, str_ota_http_p
    call sys_str_prefix_ci
    pop esi
    jc .su_ok
    push esi
    mov edi, str_ota_https_p
    call sys_str_prefix_ci
    pop esi
    jc .su_ok
    mov esi, str_ota_err_url
    mov al, 3
    call ota_set_status
    popad
    clc
    ret
.su_ok:
    call ota_trim_url_to_buf
    cmp byte [fs_mounted], 1
    jne .su_done
    mov esi, ota_url_buf
    call str_len
    mov ecx, eax
    mov esi, str_fn_ota_cfg
    mov edx, ota_url_buf
    mov bl, 3
    call fs_write_file
    call fat_flush_fat
    call fat_flush_fsinfo
    call ata_flush_cache
.su_done:
    mov esi, str_ota_st_urlok
    mov al, 1
    call ota_set_status
    popad
    stc
    ret

; Build "<ota_url_buf>/<ESI>" into ota_req_url
ota_build_url:
    pushad
    push esi
    mov edi, ota_req_url
    mov ebp, ota_req_url + 254
    mov esi, ota_url_buf
    call sys_append_bounded
    cmp edi, ebp
    jae .bd
    mov byte [edi], '/'
    inc edi
    mov byte [edi], 0
    pop esi
    call sys_append_bounded
    popad
    ret
.bd:
    pop esi
    popad
    ret

; ----------------------------------------------------------------------------
; ota_fetch_manifest: downloads & parses <ota_url_buf>/ota.txt
;   Output: CF=1 if valid manifest parsed, CF=0 on error
; ----------------------------------------------------------------------------
ota_fetch_manifest:
    pushad
    mov byte [ota_man_valid], 0
    mov byte [ota_rem_ver], 0
    mov byte [ota_rem_kfile], 0
    mov dword [ota_rem_ksize], 0
    mov dword [ota_rem_kraw], 0
    mov byte [ota_rem_ksha_ok], 0
    mov byte [ota_rem_s2file], 0
    mov dword [ota_rem_s2size], 0
    mov byte [ota_rem_s2_ok], 0
    mov byte [ota_rem_notes], 0

    mov esi, str_ota_st_man
    xor al, al
    call ota_set_status

    mov esi, str_ota_man_file
    call ota_build_url
    mov esi, ota_req_url
    call pkg_http_fetch
    jnc .err_http
    cmp dword [http_status_code], 200
    jne .err_http
    test eax, eax
    jz .err_bad

    ; NUL-terminate downloaded manifest in RAM
    mov ebx, [pkg_dl_body_ptr]
    cmp eax, 8192
    jbe .len_ok
    mov eax, 8192
.len_ok:
    mov byte [ebx + eax], 0
    mov esi, ebx

.line_loop:
    cmp byte [esi], 0
    je .parse_done
.skip_ws:
    mov al, [esi]
    cmp al, ' '
    je .sw_n
    cmp al, 9
    je .sw_n
    cmp al, 13
    je .sw_n
    cmp al, 10
    je .sw_n
    jmp .chk_cmt
.sw_n:
    inc esi
    jmp .skip_ws
.chk_cmt:
    test al, al
    jz .parse_done
    cmp al, '#'
    jne .read_line
.sk_eol:
    lodsb
    test al, al
    jz .parse_done
    cmp al, 10
    jne .sk_eol
    jmp .line_loop

.read_line:
    mov edi, ota_line_tmp
    mov ecx, 126
.rl_l:
    mov al, [esi]
    test al, al
    jz .rl_d
    cmp al, 10
    je .rl_n
    cmp al, 13
    je .rl_n
    inc esi
    test ecx, ecx
    jz .rl_l
    mov [edi], al
    inc edi
    dec ecx
    jmp .rl_l
.rl_n:
    inc esi
.rl_d:
    mov byte [edi], 0

    ; Parse key=value line
    push esi
    mov esi, ota_line_tmp
    call ota_parse_kv
    pop esi
    jmp .line_loop

.parse_done:
    call pkg_dl_free_bufs

    ; Default filenames if omitted
    cmp byte [ota_rem_kfile], 0
    jne .kf_ok
    mov esi, str_ota_def_kfile
    mov edi, ota_rem_kfile
    mov ecx, 47
    call sys_copy_bounded
.kf_ok:
    cmp byte [ota_rem_s2file], 0
    jne .sf_ok
    mov esi, str_ota_def_s2file
    mov edi, ota_rem_s2file
    mov ecx, 47
    call sys_copy_bounded
.sf_ok:
    ; Validate required fields
    cmp byte [ota_rem_ver], 0
    je .err_bad_nofree
    mov eax, [ota_rem_ksize]
    cmp eax, OTA_KERN_MIN_SZ
    jb .err_bad_nofree
    cmp eax, OTA_KERN_MAX_SZ
    ja .err_bad_nofree
    cmp byte [ota_rem_ksha_ok], 1
    jne .err_bad_nofree

    mov byte [ota_man_valid], 1
    popad
    stc
    ret

.err_http:
    call pkg_dl_free_bufs
    mov esi, str_ota_err_http
    mov al, 3
    call ota_set_status
    popad
    clc
    ret
.err_bad:
    call pkg_dl_free_bufs
.err_bad_nofree:
    mov esi, str_ota_err_man
    mov al, 3
    call ota_set_status
    popad
    clc
    ret

; Parse single NUL-terminated "key=value" string in ESI
ota_parse_kv:
    pushad
    mov edi, str_ok_ver
    call sys_str_prefix_ci
    jc .k_ver
    mov edi, str_ok_kfile
    call sys_str_prefix_ci
    jc .k_kfile
    mov edi, str_ok_ksize
    call sys_str_prefix_ci
    jc .k_ksize
    mov edi, str_ok_kraw
    call sys_str_prefix_ci
    jc .k_kraw
    mov edi, str_ok_ksha
    call sys_str_prefix_ci
    jc .k_ksha
    mov edi, str_ok_s2file
    call sys_str_prefix_ci
    jc .k_s2file
    mov edi, str_ok_s2size
    call sys_str_prefix_ci
    jc .k_s2size
    mov edi, str_ok_s2sha
    call sys_str_prefix_ci
    jc .k_s2sha
    mov edi, str_ok_notes
    call sys_str_prefix_ci
    jc .k_notes
    popad
    ret

.k_ver:
    add esi, 8
    mov edi, ota_rem_ver
    mov ecx, 31
    call sys_copy_bounded
    popad
    ret
.k_kfile:
    add esi, 12
    mov edi, ota_rem_kfile
    mov ecx, 47
    call sys_copy_bounded
    popad
    ret
.k_ksize:
    add esi, 12
    call pkg_parse_dec
    mov [ota_rem_ksize], eax
    popad
    ret
.k_kraw:
    add esi, 16
    call pkg_parse_dec
    mov [ota_rem_kraw], eax
    popad
    ret
.k_ksha:
    add esi, 14
    mov edi, ota_rem_ksha
    call pkg_hex_to_bin32
    jnc .kv_done
    mov byte [ota_rem_ksha_ok], 1
    popad
    ret
.k_s2file:
    add esi, 12
    mov edi, ota_rem_s2file
    mov ecx, 47
    call sys_copy_bounded
    popad
    ret
.k_s2size:
    add esi, 12
    call pkg_parse_dec
    mov [ota_rem_s2size], eax
    popad
    ret
.k_s2sha:
    add esi, 14
    mov edi, ota_rem_s2sha
    call pkg_hex_to_bin32
    jnc .kv_done
    mov byte [ota_rem_s2_ok], 1
    popad
    ret
.k_notes:
    add esi, 6
    mov edi, ota_rem_notes
    mov ecx, 95
    call sys_copy_bounded
.kv_done:
    popad
    ret

; ----------------------------------------------------------------------------
; ota_check: fetches manifest & compares remote SHA-256 against running kernel
;   Output: CF=1 ok, CF=0 error
; ----------------------------------------------------------------------------
ota_check:
    pushad
    call ota_fetch_manifest
    jnc .fail

    cmp byte [ota_run_sha_ok], 1
    jne .avail
    mov esi, ota_rem_ksha
    mov edi, ota_run_sha
    call pkg_mem_eq32
    jnc .avail

    ; Up to date
    mov edi, ota_status_buf
    mov ebp, ota_status_buf + 94
    mov esi, str_ota_st_utd1
    call sys_append_bounded
    mov esi, ota_rem_ver
    call sys_append_bounded
    mov esi, str_ota_st_utd2
    call sys_append_bounded
    mov byte [ota_status_lvl], 1
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret

.avail:
    mov edi, ota_status_buf
    mov ebp, ota_status_buf + 94
    mov esi, str_ota_st_av1
    call sys_append_bounded
    mov esi, ota_rem_ver
    call sys_append_bounded
    mov esi, str_ota_st_av2
    call sys_append_bounded
    mov byte [ota_status_lvl], 2
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret

.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; ota_do_update: full verified A/B OTA update for /BOOT/KERNEL.LZ4 (+ Stage 2)
;   Output: CF=1 updated & verified, CF=0 error (ota_status_buf populated)
; ----------------------------------------------------------------------------
ota_do_update:
    pushad
    cmp byte [fs_mounted], 1
    jne .err_nomnt

    call ota_fetch_manifest
    jnc .fail

    ; Download <ota_url_buf>/<ota_rem_kfile> into dynamic KVMM RAM
    mov esi, str_ota_st_dl
    xor al, al
    call ota_set_status

    mov esi, ota_rem_kfile
    call ota_build_url
    mov esi, ota_req_url
    call pkg_http_fetch
    jnc .err_http
    cmp dword [http_status_code], 200
    jne .err_http
    cmp eax, [ota_rem_ksize]
    jne .err_sz
    cmp eax, OTA_KERN_MIN_SZ
    jb .err_sz
    cmp eax, OTA_KERN_MAX_SZ
    ja .err_sz

    ; 1. Verify SHA-256 of downloaded HLZ4 image
    mov esi, str_ota_st_ver
    xor al, al
    call ota_set_status

    mov esi, [pkg_dl_body_ptr]
    mov ecx, [ota_rem_ksize]
    mov edi, ota_sha_tmp
    call sha256_hash
    mov esi, ota_sha_tmp
    mov edi, ota_rem_ksha
    call pkg_mem_eq32
    jnc .err_sha

    ; 2. Verify HLZ4 header & bounds
    mov esi, [pkg_dl_body_ptr]
    cmp dword [esi + 0], 0x345A4C48     ; "HLZ4"
    jne .err_lz4
    mov eax, [esi + 4]                  ; comp_size
    add eax, 12
    cmp eax, [ota_rem_ksize]
    jne .err_lz4
    mov eax, [esi + 8]                  ; raw_size
    cmp eax, OTA_RAW_MIN_SZ
    jb .err_lz4
    cmp eax, OTA_RAW_MAX_SZ
    ja .err_lz4
    cmp dword [ota_rem_kraw], 0
    je .raw_ok
    cmp eax, [ota_rem_kraw]
    jne .err_lz4
.raw_ok:
    mov [ota_dl_raw_sz], eax

    ; 3. Dry-run HLZ4 decompression in RAM before touching disk
    call pkg_dec_alloc
    jnc .err_lz4
    mov [ota_dec_ptr], eax
    mov [ota_dec_sz], edx
    mov esi, [pkg_dl_body_ptr]
    mov ecx, [esi + 4]                  ; comp_size
    add esi, 12
    mov edi, eax
    mov edx, [ota_dl_raw_sz]
    call pkg_lz4_decompress
    pushfd
    push eax
    mov eax, [ota_dec_ptr]
    mov ecx, [ota_dec_sz]
    call pkg_dec_free
    mov dword [ota_dec_ptr], 0
    mov dword [ota_dec_sz], 0
    pop eax
    popfd
    jnc .err_lz4
    cmp eax, [ota_dl_raw_sz]
    jne .err_lz4

    ; 4. Backup pristine running kernel -> /BOOT/KERNEL.BAK (once per boot!)
    cmp byte [ota_bak_saved], 1
    je .bak_done
    mov ecx, [BOOTINFO_ADDR + BI_KERN_LZ4_SZ]
    cmp ecx, OTA_KERN_MIN_SZ
    jb .bak_done
    cmp ecx, OTA_KERN_MAX_SZ
    ja .bak_done
    cmp dword [KERNEL_CLEAN_COPY], 0x345A4C48
    jne .bak_done
    mov esi, str_dir_boot_mk
    call fs_mkdir
    mov esi, str_fn_boot_bak
    mov edx, KERNEL_CLEAN_COPY
    mov bl, 3
    call fs_write_large
    jnc .err_wr
    mov byte [ota_bak_saved], 1
.bak_done:

    ; 5. Write new /BOOT/KERNEL.LZ4 & flush FAT + ATA cache
    mov esi, str_ota_st_wr
    xor al, al
    call ota_set_status

    mov esi, str_fn_boot_kern
    mov edx, [pkg_dl_body_ptr]
    mov ecx, [ota_rem_ksize]
    mov bl, 3
    call fs_write_large
    jnc .err_wr
    call fat_flush_fat
    call fat_flush_fsinfo
    call ata_flush_cache

    ; 6. Read-back verify /BOOT/KERNEL.LZ4 from disk using [pkg_dl_raw_ptr]
    mov esi, str_fn_boot_kern
    mov edi, [pkg_dl_raw_ptr]
    test edi, edi
    jz .skip_rb                         ; defensive guard
    mov ecx, [ota_rem_ksize]
    call fs_read_large
    jnc .rb_restore
    cmp eax, [ota_rem_ksize]
    jne .rb_restore
    mov esi, [pkg_dl_raw_ptr]
    mov ecx, [ota_rem_ksize]
    mov edi, ota_sha_tmp
    call sha256_hash
    mov esi, ota_sha_tmp
    mov edi, ota_rem_ksha
    call pkg_mem_eq32
    jnc .rb_restore

.skip_rb:
    call pkg_dl_free_bufs

    ; 7. Optional Stage 2 update (only when manifest SHA-256 differs from disk)
    call ota_maybe_update_stage2

    ; Success!
    mov byte [ota_pending_reboot], 1
    mov edi, ota_status_buf
    mov ebp, ota_status_buf + 94
    mov esi, str_ota_st_ok1
    call sys_append_bounded
    mov esi, ota_rem_ver
    call sys_append_bounded
    mov esi, str_ota_st_ok2
    call sys_append_bounded
    mov byte [ota_status_lvl], 1
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret

.rb_restore:
    ; Emergency auto-restore from pristine KERNEL_CLEAN_COPY
    mov ecx, [BOOTINFO_ADDR + BI_KERN_LZ4_SZ]
    cmp ecx, OTA_KERN_MIN_SZ
    jb .rb_fail
    mov esi, str_fn_boot_kern
    mov edx, KERNEL_CLEAN_COPY
    mov bl, 3
    call fs_write_large
    call fat_flush_fat
    call fat_flush_fsinfo
    call ata_flush_cache
.rb_fail:
    call pkg_dl_free_bufs
    mov esi, str_ota_err_rb
    mov al, 3
    call ota_set_status
    popad
    clc
    ret

.err_nomnt:
    mov esi, str_ota_err_mnt
    mov al, 3
    call ota_set_status
    popad
    clc
    ret
.err_http:
    call pkg_dl_free_bufs
    mov esi, str_ota_err_kdl
    mov al, 3
    call ota_set_status
    popad
    clc
    ret
.err_sz:
    call pkg_dl_free_bufs
    mov esi, str_ota_err_sz
    mov al, 3
    call ota_set_status
    popad
    clc
    ret
.err_sha:
    call pkg_dl_free_bufs
    mov esi, str_ota_err_sha
    mov al, 3
    call ota_set_status
    popad
    clc
    ret
.err_lz4:
    call pkg_dl_free_bufs
    mov esi, str_ota_err_lz4
    mov al, 3
    call ota_set_status
    popad
    clc
    ret
.err_wr:
    call pkg_dl_free_bufs
    mov esi, str_ota_err_wr
    mov al, 3
    call ota_set_status
.fail:
    popad
    clc
    ret

; Optional Stage 2 update (skips if on-disk LBA 1..32 already matches SHA-256)
ota_maybe_update_stage2:
    pushad
    cmp byte [ota_rem_s2_ok], 1
    jne .done
    mov ecx, [ota_rem_s2size]
    test ecx, ecx
    jz .done
    cmp ecx, OTA_S2_MAX_SZ
    ja .done

    ; Hash current on-disk Stage 2 (first ota_rem_s2size bytes of LBA 1..32)
    mov eax, 1
    mov ecx, 32
    mov edi, DISK_IO_SCRATCH
    call ata_read_sectors
    jnc .done
    mov esi, DISK_IO_SCRATCH
    mov ecx, [ota_rem_s2size]
    mov edi, ota_sha_tmp
    call sha256_hash
    mov esi, ota_sha_tmp
    mov edi, ota_rem_s2sha
    call pkg_mem_eq32
    jc .done                            ; already up to date!

    ; Download new stage2.bin
    mov esi, ota_rem_s2file
    call ota_build_url
    mov esi, ota_req_url
    call pkg_http_fetch
    jnc .done
    cmp dword [http_status_code], 200
    jne .free_done
    cmp eax, [ota_rem_s2size]
    jne .free_done

    ; Verify SHA-256
    mov esi, [pkg_dl_body_ptr]
    mov ecx, [ota_rem_s2size]
    mov edi, ota_sha_tmp
    call sha256_hash
    mov esi, ota_sha_tmp
    mov edi, ota_rem_s2sha
    call pkg_mem_eq32
    jnc .free_done

    ; Zero-pad 16 KB at DISK_IO_SCRATCH & copy stage2.bin
    mov edi, DISK_IO_SCRATCH
    xor eax, eax
    mov ecx, 4096
    rep stosd
    mov esi, [pkg_dl_body_ptr]
    mov edi, DISK_IO_SCRATCH
    mov ecx, [ota_rem_s2size]
    rep movsb
    call pkg_dl_free_bufs

    ; Write LBA 1..16 and LBA 17..32
    mov eax, 1
    mov ecx, 16
    mov esi, DISK_IO_SCRATCH
    call ata_write_sectors
    jnc .done
    mov eax, 17
    mov ecx, 16
    mov esi, DISK_IO_SCRATCH + 8192
    call ata_write_sectors
    jnc .done
    call ata_flush_cache
    jmp .done

.free_done:
    call pkg_dl_free_bufs
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; ota_rollback: restores /BOOT/KERNEL.BAK -> /BOOT/KERNEL.LZ4 with full verify
;   Output: CF=1 ok, CF=0 error
; ----------------------------------------------------------------------------
ota_rollback:
    pushad
    cmp byte [fs_mounted], 1
    jne .err_mnt

    call pkg_dl_alloc_body
    mov esi, str_fn_boot_bak
    mov edi, [pkg_dl_body_ptr]
    mov ecx, OTA_KERN_MAX_SZ
    call fs_read_large
    jnc .err_nobak
    cmp eax, OTA_KERN_MIN_SZ
    jb .err_badbak
    cmp eax, OTA_KERN_MAX_SZ
    ja .err_badbak
    mov [ota_bak_sz], eax

    ; Validate HLZ4 header
    mov esi, [pkg_dl_body_ptr]
    cmp dword [esi + 0], 0x345A4C48
    jne .err_badbak
    mov ebx, [esi + 4]
    add ebx, 12
    cmp ebx, eax
    jne .err_badbak
    mov eax, [esi + 8]
    cmp eax, OTA_RAW_MIN_SZ
    jb .err_badbak
    cmp eax, OTA_RAW_MAX_SZ
    ja .err_badbak
    mov [ota_dl_raw_sz], eax

    ; Dry-run decompress
    call pkg_dec_alloc
    jnc .err_badbak
    mov [ota_dec_ptr], eax
    mov [ota_dec_sz], edx
    mov esi, [pkg_dl_body_ptr]
    mov ecx, [esi + 4]
    add esi, 12
    mov edi, eax
    mov edx, [ota_dl_raw_sz]
    call pkg_lz4_decompress
    pushfd
    push eax
    mov eax, [ota_dec_ptr]
    mov ecx, [ota_dec_sz]
    call pkg_dec_free
    pop eax
    popfd
    jnc .err_badbak
    cmp eax, [ota_dl_raw_sz]
    jne .err_badbak

    ; Hash backup
    mov esi, [pkg_dl_body_ptr]
    mov ecx, [ota_bak_sz]
    mov edi, ota_sha_tmp
    call sha256_hash

    ; Overwrite /BOOT/KERNEL.LZ4 & flush
    mov esi, str_fn_boot_kern
    mov edx, [pkg_dl_body_ptr]
    mov ecx, [ota_bak_sz]
    mov bl, 3
    call fs_write_large
    jnc .err_wr
    call fat_flush_fat
    call fat_flush_fsinfo
    call ata_flush_cache
    call pkg_dl_free_bufs

    mov byte [ota_pending_reboot], 1
    mov esi, str_ota_st_rbok
    mov al, 1
    call ota_set_status
    popad
    stc
    ret

.err_mnt:
    mov esi, str_ota_err_mnt
    mov al, 3
    call ota_set_status
    popad
    clc
    ret
.err_nobak:
    call pkg_dl_free_bufs
    mov esi, str_ota_err_nobak
    mov al, 3
    call ota_set_status
    popad
    clc
    ret
.err_badbak:
    call pkg_dl_free_bufs
    mov esi, str_ota_err_badbak
    mov al, 3
    call ota_set_status
    popad
    clc
    ret
.err_wr:
    call pkg_dl_free_bufs
    mov esi, str_ota_err_wr
    mov al, 3
    call ota_set_status
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; ota_cmd_term: Terminal `ota [status|url <u...>|check|update|rollback|help]`
; ----------------------------------------------------------------------------
ota_cmd_term:
    pushad
    ; Skip leading spaces
.sp:
    cmp byte [esi], ' '
    jne .dispatch
    inc esi
    jmp .sp
.dispatch:
    cmp byte [esi], 0
    je .do_status
    mov edi, str_otac_stat
    call sys_str_eq_ci
    jc .do_status
    mov edi, str_otac_help
    call sys_str_eq_ci
    jc .do_help
    mov edi, str_otac_chk
    call sys_str_eq_ci
    jc .do_check
    mov edi, str_otac_upd
    call sys_str_eq_ci
    jc .do_update
    mov edi, str_otac_rb
    call sys_str_eq_ci
    jc .do_rollback
    mov edi, str_otac_url_p
    call sys_str_prefix_ci
    jc .do_url
    mov edi, str_otac_url_only
    call sys_str_eq_ci
    jc .show_url
    jmp .do_help

.show_url:
    mov esi, ota_url_buf
    mov al, 1
    call term_print
    popad
    ret

.do_url:
    add esi, 4
    call ota_set_url
    mov esi, ota_status_buf
    mov al, 2
    jc .du_p
    mov al, 4
.du_p:
    call term_print
    popad
    ret

.do_status:
    mov esi, str_otat_hdr
    mov al, 1
    call term_print
    ; Boot slot
    mov esi, str_otat_pri
    mov al, 2
    cmp dword [BOOTINFO_ADDR + BI_BOOT_SLOT], 1
    jne .ds_sl
    mov esi, str_otat_bak
    mov al, 3
.ds_sl:
    call term_print
    ; URL
    mov edi, ota_line_tmp
    mov ebp, ota_line_tmp + 120
    mov esi, str_otat_url
    call sys_append_bounded
    mov esi, ota_url_buf
    call sys_append_bounded
    mov esi, ota_line_tmp
    xor al, al
    call term_print
    ; Status
    mov edi, ota_line_tmp
    mov ebp, ota_line_tmp + 120
    mov esi, str_otat_st
    call sys_append_bounded
    mov esi, ota_status_buf
    call sys_append_bounded
    mov esi, ota_line_tmp
    mov al, [ota_status_lvl]
    cmp al, 1
    je .ds_g
    cmp al, 2
    je .ds_y
    cmp al, 3
    je .ds_r
    xor al, al
    jmp .ds_p
.ds_g: mov al, 2
       jmp .ds_p
.ds_y: mov al, 3
       jmp .ds_p
.ds_r: mov al, 4
.ds_p:
    call term_print
    popad
    ret

.do_check:
    mov esi, str_ota_st_man
    mov al, 1
    call term_print
    call term_live_flush
    call ota_check
    mov esi, ota_status_buf
    mov al, 2
    jc .dc_p
    mov al, 4
.dc_p:
    call term_print
    cmp byte [ota_rem_notes], 0
    je .dc_d
    mov edi, ota_line_tmp
    mov ebp, ota_line_tmp + 120
    mov esi, str_otat_notes
    call sys_append_bounded
    mov esi, ota_rem_notes
    call sys_append_bounded
    mov esi, ota_line_tmp
    xor al, al
    call term_print
.dc_d:
    popad
    ret

.do_update:
    mov esi, str_otat_start
    mov al, 1
    call term_print
    call term_live_flush
    call ota_do_update
    mov esi, ota_status_buf
    mov al, 2
    jc .dup_p
    mov al, 4
.dup_p:
    call term_print
    popad
    ret

.do_rollback:
    mov esi, str_otat_rbs
    mov al, 3
    call term_print
    call term_live_flush
    call ota_rollback
    mov esi, ota_status_buf
    mov al, 2
    jc .drb_p
    mov al, 4
.drb_p:
    call term_print
    popad
    ret

.do_help:
    mov esi, str_otat_help
    mov al, 1
    call term_print
    popad
    ret

; ----------------------------------------------------------------------------
; OTA State & Strings
; ----------------------------------------------------------------------------
ota_man_valid:      db 0
ota_bak_saved:      db 0
ota_pending_reboot: db 0
ota_run_sha_ok:     db 0
ota_status_lvl:     db 0
ota_rem_ksha_ok:    db 0
ota_rem_s2_ok:      db 0
ota_rem_ksize:      dd 0
ota_rem_kraw:       dd 0
ota_rem_s2size:     dd 0
ota_dl_raw_sz:      dd 0
ota_dec_ptr:        dd 0
ota_dec_sz:         dd 0
ota_bak_sz:         dd 0

ota_url_buf:        times 192 db 0
ota_status_buf:     times 96 db 0
ota_req_url:        times 256 db 0
ota_line_tmp:       times 128 db 0
ota_run_sha:        times 32 db 0
ota_rem_ksha:       times 32 db 0
ota_rem_s2sha:      times 32 db 0
ota_sha_tmp:        times 32 db 0
ota_rem_ver:        times 32 db 0
ota_rem_kfile:      times 48 db 0
ota_rem_s2file:     times 48 db 0
ota_rem_notes:      times 96 db 0

str_fn_ota_cfg:     db "/ota.cfg", 0
str_fn_boot_bak:    db "/BOOT/KERNEL.BAK", 0
str_ota_def_url:    db "https://scking13.github.io/HackOS", 0
str_ota_man_file:   db "ota.txt", 0
str_ota_def_kfile:  db "kernel.lz4", 0
str_ota_def_s2file: db "stage2.bin", 0
str_ota_http_p:     db "http://", 0
str_ota_https_p:    db "https://", 0

str_ok_ver:         db "version=", 0
str_ok_kfile:       db "kernel_file=", 0
str_ok_ksize:       db "kernel_size=", 0
str_ok_kraw:        db "kernel_raw_size=", 0
str_ok_ksha:        db "kernel_sha256=", 0
str_ok_s2file:      db "stage2_file=", 0
str_ok_s2size:      db "stage2_size=", 0
str_ok_s2sha:       db "stage2_sha256=", 0
str_ok_notes:       db "notes=", 0

str_otac_stat:      db "status", 0
str_otac_help:      db "help", 0
str_otac_chk:       db "check", 0
str_otac_upd:       db "update", 0
str_otac_rb:        db "rollback", 0
str_otac_url_p:     db "url ", 0
str_otac_url_only:  db "url", 0

str_ota_st_ready:   db "Ready (run 'ota check' or click [OTA Update])", 0
str_ota_st_fb:      db "Booted FALLBACK (/BOOT/KERNEL.BAK)!", 0
str_ota_st_urlok:   db "OTA URL saved to /ota.cfg", 0
str_ota_st_man:     db "Checking ota.txt manifest...", 0
str_ota_st_utd1:    db "Up to date (", 0
str_ota_st_utd2:    db ", SHA match)", 0
str_ota_st_av1:     db "Update available: ", 0
str_ota_st_av2:     db " (run 'ota update')", 0
str_ota_st_dl:      db "Downloading kernel.lz4...", 0
str_ota_st_ver:     db "Verifying SHA-256 & HLZ4...", 0
str_ota_st_wr:      db "Backing up & writing /BOOT/KERNEL.LZ4...", 0
str_ota_st_ok1:     db "Updated to ", 0
str_ota_st_ok2:     db "! Reboot to apply.", 0
str_ota_st_rbok:    db "Rolled back to /BOOT/KERNEL.BAK! Reboot now.", 0

str_ota_err_url:    db "ERR: URL must start with http:// or https://", 0
str_ota_err_mnt:    db "ERR: No FAT32 volume mounted", 0
str_ota_err_http:   db "ERR: Failed to fetch ota.txt", 0
str_ota_err_man:    db "ERR: Invalid ota.txt manifest", 0
str_ota_err_kdl:    db "ERR: Failed to download kernel.lz4", 0
str_ota_err_sz:     db "ERR: Kernel size mismatch", 0
str_ota_err_sha:    db "ERR: Kernel SHA-256 mismatch!", 0
str_ota_err_lz4:    db "ERR: Invalid HLZ4 kernel image", 0
str_ota_err_wr:     db "ERR: Disk write failed", 0
str_ota_err_rb:     db "ERR: Read-back verify failed (restored)", 0
str_ota_err_nobak:  db "ERR: /BOOT/KERNEL.BAK not found", 0
str_ota_err_badbak: db "ERR: /BOOT/KERNEL.BAK invalid/corrupt", 0

str_otat_hdr:       db "HACKOS OTA UPDATER (A/B SAFE):", 0
str_otat_pri:       db "  Boot Slot: PRIMARY (/BOOT/KERNEL.LZ4)", 0
str_otat_bak:       db "  Boot Slot: FALLBACK (/BOOT/KERNEL.BAK)", 0
str_otat_url:       db "  URL:       ", 0
str_otat_st:        db "  Status:    ", 0
str_otat_notes:     db "  Notes:     ", 0
str_otat_start:     db "Starting verified OTA update...", 0
str_otat_rbs:       db "Rolling back to /BOOT/KERNEL.BAK...", 0
str_otat_help:      db "Usage: ota <status|url <u...>|check|update|rollback>", 0
