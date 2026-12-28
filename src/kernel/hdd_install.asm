; ============================================================================
; HackOS Kernel - Interactive HDD Installer (v0.19 FAT32 Boot)
; ============================================================================
; Installs HackOS (MBR + 16 KB Stage 2 + bootable FAT32 Partition 1 with
; /BOOT/KERNEL.LZ4, /BOOT/IPW2200.FW & current OS state) onto a selected
; ATA/IDE HDD with read-back verification.
; ============================================================================

hdd_install_to_drive:
    pushad
    mov [hi_target_idx], eax
    mov dword [hi_status_ptr], str_hi_checking

    call ata_select_drive
    jnc .err_nodrv
    cmp dword [ata_sectors], 8192
    jb .err_small

    ; Sanity-check embedded MBR boot signature 0xAA55
    cmp word [mbr_embed_bin + 510], 0xAA55
    jne .err_badmbr

    ; 1. Patch Partition 1 SectorCount & write Stage 1 MBR -> LBA 0
    mov dword [hi_status_ptr], str_hi_w_mbr
    mov esi, mbr_embed_bin
    mov edi, FS_IO_BUF
    mov ecx, 128
    rep movsd
    mov eax, [ata_sectors]
    sub eax, FAT_PART_LBA_DEF
    mov byte [FS_IO_BUF + 0x1BE + 0], 0x80
    mov byte [FS_IO_BUF + 0x1BE + 4], 0x0C
    mov dword [FS_IO_BUF + 0x1BE + 8], FAT_PART_LBA_DEF
    mov [FS_IO_BUF + 0x1BE + 12], eax
    mov eax, 0
    mov ecx, 1
    mov esi, FS_IO_BUF
    call ata_write_sectors
    jnc .err_write

    ; 2. Write Stage 2 -> LBA 1..32 (zero-padded 16 KB in FS_IO_BUF)
    mov dword [hi_status_ptr], str_hi_w_s2
    mov edi, FS_IO_BUF
    xor eax, eax
    mov ecx, 4096                       ; 16384 / 4
    rep stosd
    mov esi, stage2_embed_bin
    mov edi, FS_IO_BUF
    mov ecx, stage2_embed_end - stage2_embed_bin
    cmp ecx, 16384
    jbe .s2_ok
    mov ecx, 16384
.s2_ok:
    rep movsb
    mov eax, 1
    mov ecx, 16
    mov esi, FS_IO_BUF
    call ata_write_sectors
    jnc .err_write
    mov eax, 17
    mov ecx, 16
    mov esi, FS_IO_BUF + 8192
    call ata_write_sectors
    jnc .err_write

    ; 3. Read-back verification (MBR sig, Stage2[0..63])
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

    ; 4. Format FAT32, write /BOOT/KERNEL.LZ4 & /BOOT/IPW2200.FW, save state
    mov dword [hi_status_ptr], str_hi_fs
    call fs_format
    jnc .err_fs

    ; 5. Verify /BOOT/KERNEL.LZ4 is readable on the new FAT32 partition
    mov esi, str_fn_boot_kern
    call fs_find_file
    jnc .err_ver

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
str_hi_w_s2:        db "Writing Stage 2 (LBA 1..32)...", 0
str_hi_verify:      db "Verifying read-back checksums...", 0
str_hi_fs:          db "Formatting FAT32 & writing /BOOT/*...", 0
str_hi_ok:          db "INSTALL COMPLETE & VERIFIED!", 0
str_hi_nodrv:       db "ERR: Target ATA drive not found", 0
str_hi_small:       db "ERR: Target drive < 4 MB", 0
str_hi_badmbr:      db "ERR: Invalid embedded MBR", 0
str_hi_werr:        db "ERR: ATA write failed", 0
str_hi_verr:        db "ERR: Read-back verify mismatch", 0
str_hi_fserr:       db "ERR: FAT32 format failed", 0

mbr_embed_bin:
    incbin "build/mbr.bin"
stage2_embed_bin:
    incbin "build/stage2.bin"
stage2_embed_end:
