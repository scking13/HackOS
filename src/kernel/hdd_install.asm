; ============================================================================
; HackOS Kernel - Interactive HDD Installer (v0.8)
; ============================================================================
; Safely installs HackOS (MBR + Stage 2 + Pristine Kernel + 2915ABG FW +
; HackFS v1 + current state) onto a selected ATA/IDE HDD with read-back
; verification!
;
; Expects pristine kernel snapshot at KERNEL_CLEAN_COPY (0x00900000), copied
; as the very first action of kernel_entry.
; ============================================================================

; hdd_install_to_drive: EAX = ATA drive index (0..ata_drive_count-1)
; Output: CF=1 on verified install success; hdd_inst_err holds status string
hdd_install_to_drive:
    pushad
    mov [hi_target_idx], eax
    mov dword [hi_status_ptr], str_hi_checking

    call ata_select_drive
    jnc .err_nodrv
    cmp dword [ata_sectors], 2048
    jb .err_small

    ; Sanity-check embedded MBR boot signature 0xAA55
    cmp word [mbr_embed_bin + 510], 0xAA55
    jne .err_badmbr

    ; 1. Write Stage 1 MBR -> LBA 0 (1 sector)
    mov dword [hi_status_ptr], str_hi_w_mbr
    mov eax, 0
    mov ecx, 1
    mov esi, mbr_embed_bin
    call ata_write_sectors
    jnc .err_write

    ; 2. Write Stage 2 -> LBA 1..16 (zero-padded 8 KB in FS_IO_BUF)
    mov dword [hi_status_ptr], str_hi_w_s2
    mov edi, FS_IO_BUF
    xor eax, eax
    mov ecx, 2048                       ; 8192 / 4
    rep stosd
    mov esi, stage2_embed_bin
    mov edi, FS_IO_BUF
    mov ecx, stage2_embed_end - stage2_embed_bin
    cmp ecx, 8192
    jbe .s2_ok
    mov ecx, 8192
.s2_ok:
    rep movsb
    mov eax, 1
    mov ecx, 16
    mov esi, FS_IO_BUF
    call ata_write_sectors
    jnc .err_write

    ; 3. Write Pristine Kernel (KERNEL_CLEAN_COPY) -> LBA 17..624 (608 sectors)
    mov dword [hi_status_ptr], str_hi_w_kern
    mov ebx, 17                         ; start LBA
    mov esi, KERNEL_CLEAN_COPY
    mov edx, 38                         ; 38 * 16 = 608 sectors (304 KB)
.wk_loop:
    mov eax, ebx
    mov ecx, 16
    call ata_write_sectors
    jnc .err_write
    add ebx, 16
    add esi, 8192
    dec edx
    jnz .wk_loop

    ; 4. Write ipw2200-bss.fw (IWI_FW_DMA) -> LBA 625..1008 (384 sectors)
    mov dword [hi_status_ptr], str_hi_w_fw
    mov ebx, 625
    mov esi, IWI_FW_DMA
    mov edx, 24                         ; 24 * 16 = 384 sectors (192 KB)
.wf_loop:
    mov eax, ebx
    mov ecx, 16
    call ata_write_sectors
    jnc .err_write
    add ebx, 16
    add esi, 8192
    dec edx
    jnz .wf_loop

    ; 5. Read-back verification (MBR sig, Stage2[0..63], Kernel[0..63], FW[0..15])
    mov dword [hi_status_ptr], str_hi_verify
    mov eax, 0
    mov ecx, 1
    mov edi, FS_IO_BUF
    call ata_read_sectors
    jnc .err_ver
    cmp word [FS_IO_BUF + 510], 0xAA55
    jne .err_ver

    mov eax, 1
    mov ecx, 1
    mov edi, FS_IO_BUF
    call ata_read_sectors
    jnc .err_ver
    mov esi, FS_IO_BUF
    mov edi, stage2_embed_bin
    mov ecx, 64
    repe cmpsb
    jne .err_ver

    mov eax, 17
    mov ecx, 1
    mov edi, FS_IO_BUF
    call ata_read_sectors
    jnc .err_ver
    mov esi, FS_IO_BUF
    mov edi, KERNEL_CLEAN_COPY
    mov ecx, 64
    repe cmpsb
    jne .err_ver

    mov eax, 625
    mov ecx, 1
    mov edi, FS_IO_BUF
    call ata_read_sectors
    jnc .err_ver
    mov esi, FS_IO_BUF
    mov edi, IWI_FW_DMA
    mov ecx, 16
    repe cmpsb
    jne .err_ver

    ; 6. Format HackFS v1 & persist current state onto target HDD
    mov dword [hi_status_ptr], str_hi_fs
    call fs_format
    jnc .err_fs

    ; Restore active drive 0 if we installed to secondary? No, keep target mounted
    ; so user sees newly formatted HackFS immediately!
    mov dword [hi_status_ptr], str_hi_ok
    popad
    stc
    ret

.err_nodrv:
    mov dword [hi_status_ptr], str_hi_nodrv
    jmp .fail
.err_small:
    mov dword [hi_status_ptr], str_hi_small
    jmp .fail
.err_badmbr:
    mov dword [hi_status_ptr], str_hi_badmbr
    jmp .fail
.err_write:
    mov dword [hi_status_ptr], str_hi_werr
    jmp .fail
.err_ver:
    mov dword [hi_status_ptr], str_hi_verr
    jmp .fail
.err_fs:
    mov dword [hi_status_ptr], str_hi_fserr
.fail:
    popad
    clc
    ret

hi_target_idx:      dd 0
hi_status_ptr:      dd str_hi_checking

str_hi_checking:    db "Checking target ATA drive...", 0
str_hi_w_mbr:       db "Writing MBR (LBA 0)...", 0
str_hi_w_s2:        db "Writing Stage 2 (LBA 1..16)...", 0
str_hi_w_kern:      db "Writing Kernel (LBA 17..624)...", 0
str_hi_w_fw:        db "Writing 2915ABG FW (LBA 625..1008)...", 0
str_hi_verify:      db "Verifying read-back checksums...", 0
str_hi_fs:          db "Formatting HackFS v1 & saving state...", 0
str_hi_ok:          db "INSTALL COMPLETE & VERIFIED!", 0
str_hi_nodrv:       db "ERR: Target ATA drive not found", 0
str_hi_small:       db "ERR: Target drive < 1 MB", 0
str_hi_badmbr:      db "ERR: Invalid embedded MBR", 0
str_hi_werr:        db "ERR: ATA write failed", 0
str_hi_verr:        db "ERR: Read-back verify mismatch", 0
str_hi_fserr:       db "ERR: HackFS format failed", 0

; Embedded pristine bootloader binaries (assembled before kernel in build.ps1)
mbr_embed_bin:
    incbin "build/mbr.bin"
stage2_embed_bin:
    incbin "build/stage2.bin"
stage2_embed_end:
