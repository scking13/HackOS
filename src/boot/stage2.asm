; ============================================================================
; HackOS Stage 2 - Real Mode FAT32 Loader & Protected Mode Switch (v0.19)
; ============================================================================
; Loaded at 0x0000:0x7E00 (16 KB max, LBA 1..32)
; 1. Saves boot drive into BootInfo
; 2. Copies authentic IBM 8x16 VGA ROM font to 0x00005000 (before VBE switch)
; 3. Enables A20 address line (BIOS -> Fast A20 -> i8042 fallback)
; 4. Detects usable physical RAM (INT 15h E820 -> E801 -> 64 MB)
; 5. Mounts FAT32 Partition 1 & loads /BOOT/KERNEL.LZ4 -> KERNEL_CLEAN_COPY
;    and /BOOT/IPW2200.FW -> IWI_FW_DMA using BIOS-safe Unreal Mode copies
; 6. Queries VESA VBE dynamically (prefers 1024x768x32 for X41 Tablet)
; 7. Switches to 32-bit PM, decompresses HLZ4 -> KERNEL_LOAD (0x00100000)
; ============================================================================

[bits 16]
[org 0x7E00]

%include "src/kernel/bootinfo.inc"

stage2_start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7C00
    cld
    sti

    ; Zero BootInfo (256 bytes at 0x6400)
    mov di, BOOTINFO_ADDR
    xor ax, ax
    mov cx, 128
    rep stosw

    ; Store boot drive
    movzx eax, dl
    mov [BOOTINFO_ADDR + BI_BOOT_DRIVE], eax
    mov [s2_boot_drive], dl

    mov si, msg_s2
    call s2_print

    ; ------------------------------------------------------------------------
    ; 1. Copy IBM 8x16 VGA ROM font (INT 10h AX=1130h, BH=06h) -> 0x00005000
    ; ------------------------------------------------------------------------
    push es
    mov ax, 0x1130
    mov bh, 0x06
    int 0x10
    mov si, bp
    push es
    pop ds
    xor ax, ax
    mov es, ax
    mov di, FONT_ADDR
    mov cx, 2048
    rep movsw
    xor ax, ax
    mov ds, ax
    pop es
    mov dword [BOOTINFO_ADDR + BI_FONT_ADDR], FONT_ADDR

    ; ------------------------------------------------------------------------
    ; 2. Enable A20 Line (must precede Unreal Mode high-RAM copies!)
    ; ------------------------------------------------------------------------
    call enable_a20

    ; ------------------------------------------------------------------------
    ; 3. Detect Total Usable Physical RAM (INT 15h E820 -> E801 -> 64 MB)
    ; ------------------------------------------------------------------------
    call detect_ram_kb

    ; ------------------------------------------------------------------------
    ; 4. Read-Only FAT32 Loader: /BOOT/KERNEL.LZ4 & /BOOT/IPW2200.FW
    ; ------------------------------------------------------------------------
    mov si, msg_fat
    call s2_print
    call fat32_boot_load

    ; ------------------------------------------------------------------------
    ; 5. Query VESA VBE & Pick Best Linear Framebuffer Mode
    ; ------------------------------------------------------------------------
    mov si, msg_vbe
    call s2_print

    xor ax, ax
    mov es, ax
    mov di, VBE_INFO_ADDR
    mov cx, 256
    rep stosw
    mov dword [VBE_INFO_ADDR], 0x32454256   ; 'VBE2'

    mov ax, 0x4F00
    mov di, VBE_INFO_ADDR
    int 0x10
    cmp ax, 0x004F
    jne .no_vbe
    cmp dword [VBE_INFO_ADDR], 0x41534556   ; 'VESA'
    jne .no_vbe

    mov ax, [VBE_INFO_ADDR + 4]
    mov [vbe_version], ax
    mov ax, [VBE_INFO_ADDR + 0x0E]
    mov [mode_ptr_off], ax
    mov ax, [VBE_INFO_ADDR + 0x10]
    mov [mode_ptr_seg], ax
    mov byte [best_score], 0

.mode_loop:
    push ds
    mov si, [mode_ptr_off]
    mov ds, [mode_ptr_seg]
    mov cx, [si]
    pop ds
    cmp cx, 0xFFFF
    je .modes_done
    add word [mode_ptr_off], 2
    mov [cur_mode], cx

    xor ax, ax
    mov es, ax
    mov di, VBE_MODE_ADDR
    mov cx, 128
    rep stosw

    mov ax, 0x4F01
    mov cx, [cur_mode]
    mov di, VBE_MODE_ADDR
    int 0x10
    cmp ax, 0x004F
    jne .mode_loop

    mov ax, [VBE_MODE_ADDR + 0x00]
    and ax, 0x0091
    cmp ax, 0x0091
    jne .mode_loop
    cmp byte [VBE_MODE_ADDR + 0x1B], 6
    jne .mode_loop
    cmp dword [VBE_MODE_ADDR + 0x28], 0
    je .mode_loop

    movzx eax, word [VBE_MODE_ADDR + 0x12]
    movzx ebx, word [VBE_MODE_ADDR + 0x14]
    movzx ecx, byte [VBE_MODE_ADDR + 0x19]

    xor dl, dl
    cmp eax, 1024
    jne .chk_800
    cmp ebx, 768
    jne .mode_loop
    cmp ecx, 32
    jne .chk_1024_24
    mov dl, 6
    jmp .got_score
.chk_1024_24:
    cmp ecx, 24
    jne .chk_1024_16
    mov dl, 5
    jmp .got_score
.chk_1024_16:
    cmp ecx, 16
    jne .mode_loop
    mov dl, 4
    jmp .got_score

.chk_800:
    cmp eax, 800
    jne .chk_640
    cmp ebx, 600
    jne .mode_loop
    cmp ecx, 32
    je .s3
    cmp ecx, 24
    je .s3
    cmp ecx, 16
    je .s1
    jmp .mode_loop

.chk_640:
    cmp eax, 640
    jne .mode_loop
    cmp ebx, 480
    jne .mode_loop
    cmp ecx, 32
    je .s2
    cmp ecx, 24
    je .s2
    cmp ecx, 16
    je .s1
    jmp .mode_loop

.s3: mov dl, 3
     jmp .got_score
.s2: mov dl, 2
     jmp .got_score
.s1: mov dl, 1

.got_score:
    cmp dl, [best_score]
    jbe .mode_loop
    mov [best_score], dl
    mov [BOOTINFO_ADDR + BI_FB_WIDTH], eax
    mov [BOOTINFO_ADDR + BI_FB_HEIGHT], ebx
    mov [BOOTINFO_ADDR + BI_FB_BPP], ecx
    mov eax, [VBE_MODE_ADDR + 0x28]
    mov [BOOTINFO_ADDR + BI_FB_ADDR], eax
    movzx eax, word [cur_mode]
    mov [BOOTINFO_ADDR + BI_VBE_MODE], eax
    movzx eax, word [VBE_MODE_ADDR + 0x10]
    cmp word [vbe_version], 0x0300
    jb .save_pitch
    movzx ebx, word [VBE_MODE_ADDR + 0x32]
    test ebx, ebx
    jz .save_pitch
    mov eax, ebx
.save_pitch:
    mov [BOOTINFO_ADDR + BI_FB_PITCH], eax
    jmp .mode_loop

.modes_done:
    cmp byte [best_score], 0
    je .no_vbe

    mov ax, 0x4F02
    mov bx, [BOOTINFO_ADDR + BI_VBE_MODE]
    or bx, 0x4000
    int 0x10
    cmp ax, 0x004F
    jne .no_vbe

    ; ------------------------------------------------------------------------
    ; 6. Switch to 32-bit Protected Mode
    ; ------------------------------------------------------------------------
    cli
    lgdt [gdt_desc]
    mov eax, cr0
    or eax, 1
    mov cr0, eax
    jmp 0x08:pm_start

.no_vbe:
    mov si, msg_novbe
    call s2_print
    cli
.hang:
    hlt
    jmp .hang

; ============================================================================
; Minimal Read-Only FAT32 Loader (16-bit Real Mode + BIOS-Safe Unreal Copy)
; ============================================================================
fat32_boot_load:
    ; Check INT 13h LBA extensions
    mov ah, 0x41
    mov bx, 0x55AA
    mov dl, [s2_boot_drive]
    int 0x13
    jc .err_disk
    cmp bx, 0xAA55
    jne .err_disk

    mov dword [f32_cached_fat], 0xFFFFFFFF

    ; Read MBR (LBA 0) -> S2_BOUNCE_ADDR (0x1000:0x0000)
    xor eax, eax
    mov cx, 1
    mov bx, 0x1000
    xor dx, dx
    call s2_read_lba
    jc .err_disk

    ; Locate active/FAT32 partition (type 0x0C or 0x0B), fallback LBA 2048
    mov dword [f32_part_lba], FAT_PART_LBA_DEF
    push ds
    mov ax, 0x1000
    mov ds, ax
    mov si, 0x01BE
    mov cx, 4
.pt_l:
    mov al, [si + 4]
    cmp al, 0x0C
    je .pt_ok
    cmp al, 0x0B
    je .pt_ok
    add si, 16
    loop .pt_l
    jmp .pt_def
.pt_ok:
    mov eax, [si + 8]
    pop ds
    test eax, eax
    jz .pt_def2
    mov [f32_part_lba], eax
    jmp .pt_def2
.pt_def:
    pop ds
.pt_def2:
    mov eax, [f32_part_lba]
    mov [BOOTINFO_ADDR + BI_PART_LBA], eax

    ; Read FAT32 BPB at part_lba -> 0x1000:0x0000
    mov cx, 1
    mov bx, 0x1000
    xor dx, dx
    call s2_read_lba
    jc .err_disk

    push ds
    mov ax, 0x1000
    mov ds, ax
    cmp word [510], 0xAA55
    jne .bpb_bad
    cmp word [11], 512                  ; BPB_BytsPerSec == 512
    jne .bpb_bad
    movzx eax, byte [13]                ; BPB_SecPerClus
    movzx ebx, word [14]                ; BPB_RsvdSecCnt
    movzx ecx, byte [16]                ; BPB_NumFATs
    mov edx, [36]                       ; BPB_FATSz32
    mov esi, [44]                       ; BPB_RootClus
    pop ds

    test eax, eax
    jz .err_fat
    test edx, edx
    jz .err_fat
    test esi, esi
    jz .err_fat

    mov [f32_spc], eax
    mov [f32_root_clus], esi

    ; fat_lba = part_lba + rsvd
    add ebx, [f32_part_lba]
    mov [f32_fat_lba], ebx

    ; data_lba = fat_lba + num_fats * fat_sz32
    imul ecx, edx
    add ebx, ecx
    mov [f32_data_lba], ebx

    ; 1. Find directory "BOOT       " in root cluster chain
    mov eax, [f32_root_clus]
    mov si, str_dir_boot
    mov bl, 0x10                        ; require directory attr
    call f32_find_in_dir
    jnc .err_nokern
    mov [f32_boot_clus], eax

    ; 2. Find & load /BOOT/KERNEL.LZ4 -> KERNEL_CLEAN_COPY (0x00A80000)
    ;    Holding Left/Right Shift at boot forces fallback /BOOT/KERNEL.BAK.
    ;    Missing or corrupt primary also falls back automatically.
    mov ah, 0x02
    int 0x16
    test al, 0x03
    jnz .try_bak

    mov eax, [f32_boot_clus]
    mov si, str_file_kern
    xor bl, bl                          ; regular file
    call f32_find_in_dir
    jnc .try_bak
    cmp ecx, 16
    jb .try_bak
    cmp ecx, 786432
    ja .try_bak
    mov edi, KERNEL_CLEAN_COPY
    call f32_load_chain
    jnc .try_bak
    call s2_verify_hlz4
    jnc .try_bak
    mov [BOOTINFO_ADDR + BI_KERN_LZ4_SZ], ecx
    mov dword [BOOTINFO_ADDR + BI_BOOT_SLOT], 0
    jmp .load_fw

.try_bak:
    mov si, msg_bak
    call s2_print
    mov eax, [f32_boot_clus]
    mov si, str_file_kern_bak
    xor bl, bl
    call f32_find_in_dir
    jnc .err_nokern
    cmp ecx, 16
    jb .err_nokern
    cmp ecx, 786432
    ja .err_nokern
    mov edi, KERNEL_CLEAN_COPY
    call f32_load_chain
    jnc .err_nokern
    call s2_verify_hlz4
    jnc .err_nokern
    mov [BOOTINFO_ADDR + BI_KERN_LZ4_SZ], ecx
    mov dword [BOOTINFO_ADDR + BI_BOOT_SLOT], 1

.load_fw:
    ; 3. Find & load /BOOT/IPW2200.FW -> IWI_FW_DMA (0x00700000) (optional if absent)
    mov eax, [f32_boot_clus]
    mov si, str_file_fw
    xor bl, bl
    call f32_find_in_dir
    jnc .no_fw
    mov [s2_fw_sz], ecx
    cmp ecx, 262144
    ja .no_fw
    mov edi, IWI_FW_DMA
    call f32_load_chain
    jnc .no_fw
    mov dword [BOOTINFO_ADDR + BI_FW_ADDR], IWI_FW_DMA
    mov eax, [s2_fw_sz]
    mov [BOOTINFO_ADDR + BI_FW_SIZE], eax
.no_fw:
    ret

.bpb_bad:
    pop ds
.err_fat:
    mov si, msg_badfat
    jmp .die
.err_disk:
    mov si, msg_diskerr
    jmp .die
.err_nokern:
    mov si, msg_nokern
.die:
    call s2_print
    cli
.dh:
    hlt
    jmp .dh

; s2_read_lba: EAX = LBA, CX = sector count (<=64), BX:DX = seg:off
s2_read_lba:
    pushad
    mov [s2_dap_lba_lo], eax
    mov dword [s2_dap_lba_hi], 0
    mov [s2_dap_count], cx
    mov [s2_dap_seg], bx
    mov [s2_dap_off], dx
    mov ah, 0x42
    mov dl, [s2_boot_drive]
    mov si, s2_dap
    int 0x13
    jc .fail
    popad
    clc
    ret
.fail:
    popad
    stc
    ret

; f32_clus_to_lba: EAX = cluster -> EAX = LBA
f32_clus_to_lba:
    push edx
    sub eax, 2
    mul dword [f32_spc]
    add eax, [f32_data_lba]
    pop edx
    ret

; f32_next_clus: EAX = cluster -> EAX = next cluster (or 0x0FFFFFFF on EOC)
f32_next_clus:
    push ebx
    push ecx
    push edx
    push si
    ; fat_sec = fat_lba + (clus >> 7)
    mov ebx, eax
    and ebx, 0x0FFFFFFF
    mov edx, ebx
    shr edx, 7
    add edx, [f32_fat_lba]
    cmp edx, [f32_cached_fat]
    je .hit
    push bx
    mov eax, edx
    mov cx, 1
    xor bx, bx
    mov dx, S2_FAT_CACHE
    call s2_read_lba
    jc .eof_pop
    pop bx
    mov eax, [s2_dap_lba_lo]
    mov [f32_cached_fat], eax
.hit:
    mov si, bx
    and si, 127
    shl si, 2
    add si, S2_FAT_CACHE
    mov eax, [si]
    and eax, 0x0FFFFFFF
    jmp .done
.eof_pop:
    pop bx
    mov eax, 0x0FFFFFFF
.done:
    pop si
    pop edx
    pop ecx
    pop ebx
    ret

; f32_find_in_dir: EAX = start_clus, SI = 11-byte 8.3 name, BL = 0x10 for dir else 0
; Output: CF=1 -> EAX = first_clus, ECX = file_size; CF=0 if not found
f32_find_in_dir:
    push ebx
    push edx
    push esi
    push edi
    mov [f32_cur_clus], eax
    mov [f32_want_name], si
    mov [f32_want_dir], bl

.clus_loop:
    mov eax, [f32_cur_clus]
    cmp eax, 2
    jb .nf
    cmp eax, 0x0FFFFFF8
    jae .nf
    call f32_clus_to_lba
    mov [f32_sec_lba], eax
    mov eax, [f32_spc]
    mov [f32_sec_rem], eax

.sec_loop:
    mov eax, [f32_sec_lba]
    mov cx, 1
    mov bx, 0x1000
    xor dx, dx
    call s2_read_lba
    jc .nf

    ; Scan 16 x 32-byte directory entries at 0x1000:0000
    xor bp, bp
.ent_loop:
    cmp bp, 512
    jae .next_sec
    push es
    mov ax, 0x1000
    mov es, ax
    mov al, [es:bp + 0]
    test al, al                         ; end of directory
    jz .nf_pop
    cmp al, 0xE5                        ; deleted
    je .ent_nx
    mov ah, [es:bp + 11]                ; attr
    cmp ah, 0x0F                        ; LFN entry
    je .ent_nx
    test ah, 0x08                       ; volume label
    jnz .ent_nx
    ; Check dir vs file match
    mov dl, [f32_want_dir]
    test dl, dl
    jz .want_file
    test ah, 0x10
    jz .ent_nx
    jmp .cmp_name
.want_file:
    test ah, 0x10
    jnz .ent_nx
.cmp_name:
    mov di, bp
    mov si, [f32_want_name]
    mov cx, 11
    repe cmpsb
    jne .ent_nx
    ; Found!
    movzx eax, word [es:bp + 20]        ; FstClusHI
    shl eax, 16
    mov ax, [es:bp + 26]                ; FstClusLO
    mov ecx, [es:bp + 28]               ; FileSize
    pop es
    pop edi
    pop esi
    pop edx
    pop ebx
    stc
    ret
.ent_nx:
    pop es
    add bp, 32
    jmp .ent_loop

.next_sec:
    inc dword [f32_sec_lba]
    dec dword [f32_sec_rem]
    jnz .sec_loop

    mov eax, [f32_cur_clus]
    call f32_next_clus
    mov [f32_cur_clus], eax
    jmp .clus_loop

.nf_pop:
    pop es
.nf:
    pop edi
    pop esi
    pop edx
    pop ebx
    clc
    ret

; f32_load_chain: EAX = start_clus, ECX = byte_size, EDI = high physical dst
; Output: CF=1 on success
f32_load_chain:
    pushad
    mov [f32_cur_clus], eax
    mov [f32_bytes_rem], ecx
    mov [s2_hi_dst], edi

.cl_l:
    cmp dword [f32_bytes_rem], 0
    je .ok
    mov eax, [f32_cur_clus]
    cmp eax, 2
    jb .fail
    cmp eax, 0x0FFFFFF8
    jae .fail
    call f32_clus_to_lba
    mov [f32_sec_lba], eax
    mov eax, [f32_spc]
    mov [f32_sec_rem], eax

.sc_l:
    cmp dword [f32_bytes_rem], 0
    je .ok
    mov eax, [f32_sec_rem]
    cmp eax, 16
    jbe .sc_ok
    mov eax, 16                         ; safe 16-sector (8 KB) BIOS chunk
.sc_ok:
    mov [f32_chunk_sec], eax
    mov cx, ax
    mov eax, [f32_sec_lba]
    mov bx, 0x1000
    xor dx, dx
    call s2_read_lba
    jc .fail

    ; Compute byte count to copy = min(chunk_sec * 512, bytes_rem)
    mov eax, [f32_chunk_sec]
    shl eax, 9
    cmp eax, [f32_bytes_rem]
    jbe .cp_go
    mov eax, [f32_bytes_rem]
.cp_go:
    mov ecx, eax
    push eax
    call s2_copy_to_high
    pop eax
    sub [f32_bytes_rem], eax
    add [s2_hi_dst], eax
    mov eax, [f32_chunk_sec]
    add [f32_sec_lba], eax
    sub [f32_sec_rem], eax
    jnz .sc_l

    mov eax, [f32_cur_clus]
    call f32_next_clus
    mov [f32_cur_clus], eax
    jmp .cl_l

.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; Verify HLZ4 header at KERNEL_CLEAN_COPY (0x00A80000) for loaded size ECX
; Output: CF=1 valid HLZ4 kernel image, CF=0 corrupt/invalid
s2_verify_hlz4:
    pushad
    push ds
    push fs
    cmp ecx, 16
    jb .bad
    cmp ecx, 786432
    ja .bad
    mov [s2_chk_sz], ecx
    cli
    lgdt [gdt_desc]
    mov eax, cr0
    or eax, 1
    mov cr0, eax
    jmp .vpm1
.vpm1:
    mov ax, 0x10
    mov fs, ax
    mov eax, cr0
    and eax, 0xFFFFFFFE
    mov cr0, eax
    jmp .vrm1
.vrm1:
    xor ax, ax
    mov ds, ax
    mov fs, ax
    a32 mov eax, [fs:KERNEL_CLEAN_COPY + 0]
    cmp eax, 0x345A4C48                  ; "HLZ4"
    jne .bad_sti
    a32 mov ebx, [fs:KERNEL_CLEAN_COPY + 4] ; comp_size
    add ebx, 12
    cmp ebx, [s2_chk_sz]
    jne .bad_sti
    a32 mov edx, [fs:KERNEL_CLEAN_COPY + 8] ; raw_size
    cmp edx, 4096
    jb .bad_sti
    cmp edx, 1048576
    ja .bad_sti
    pop fs
    pop ds
    sti
    popad
    stc
    ret
.bad_sti:
    sti
.bad:
    pop fs
    pop ds
    popad
    clc
    ret

; BIOS-safe Unreal Mode copy: 0x1000:0000 -> [s2_hi_dst], ECX bytes
; Re-primes FS descriptor cache on EVERY call so BIOS INT 13h cannot break it.
s2_copy_to_high:
    pushad
    push ds
    push fs
    cli

    lgdt [gdt_desc]
    mov eax, cr0
    or eax, 1
    mov cr0, eax
    jmp .pm1
.pm1:
    mov ax, 0x10
    mov fs, ax                          ; load 4 GB flat limit into FS shadow cache
    mov eax, cr0
    and eax, 0xFFFFFFFE
    mov cr0, eax
    jmp .rm1
.rm1:
    xor ax, ax
    mov ds, ax                          ; read s2_hi_dst from segment 0!
    mov fs, ax                          ; real-mode base=0, keeps 4 GB limit!
    mov edi, [s2_hi_dst]

    mov ax, 0x1000
    mov ds, ax
    xor esi, esi
    mov edx, ecx
    shr ecx, 2
    jz .tail
.dw_l:
    mov eax, [ds:si]
    a32 mov [fs:edi], eax
    add esi, 4
    add edi, 4
    dec ecx
    jnz .dw_l
.tail:
    and edx, 3
    jz .done
.b_l:
    mov al, [ds:si]
    a32 mov [fs:edi], al
    inc esi
    inc edi
    dec edx
    jnz .b_l
.done:
    pop fs
    pop ds
    sti
    popad
    ret

; ----------------------------------------------------------------------------
; A20 Line Enable & Verification
; ----------------------------------------------------------------------------
enable_a20:
    call check_a20
    test ax, ax
    jnz .done
    mov ax, 0x2401
    int 0x15
    call check_a20
    test ax, ax
    jnz .done
    in al, 0x92
    test al, 2
    jnz .try_kbd
    or al, 2
    and al, 0xFE
    out 0x92, al
    call check_a20
    test ax, ax
    jnz .done
.try_kbd:
    call a20_wait_write
    mov al, 0xAD
    out 0x64, al
    call a20_wait_write
    mov al, 0xD0
    out 0x64, al
    call a20_wait_read
    in al, 0x60
    push ax
    call a20_wait_write
    mov al, 0xD1
    out 0x64, al
    call a20_wait_write
    pop ax
    or al, 2
    out 0x60, al
    call a20_wait_write
    mov al, 0xAE
    out 0x64, al
    call a20_wait_write
.done:
    ret

check_a20:
    pushf
    push ds
    push es
    push di
    push si
    cli
    xor ax, ax
    mov es, ax
    mov di, 0x0500
    mov ax, 0xFFFF
    mov ds, ax
    mov si, 0x0510
    mov al, [es:di]
    push ax
    mov al, [ds:si]
    push ax
    mov byte [es:di], 0x00
    mov byte [ds:si], 0xFF
    cmp byte [es:di], 0xFF
    pop ax
    mov [ds:si], al
    pop ax
    mov [es:di], al
    mov ax, 0
    je .ret
    mov ax, 1
.ret:
    pop si
    pop di
    pop es
    pop ds
    popf
    ret

a20_wait_write:
    mov cx, 0xFFFF
.w: in al, 0x64
    test al, 2
    jz .ok
    loop .w
.ok: ret

a20_wait_read:
    mov cx, 0xFFFF
.r: in al, 0x64
    test al, 1
    jnz .ok
    loop .r
.ok: ret

; ----------------------------------------------------------------------------
; Physical RAM Detection (E820 -> E801 -> 64 MB fallback)
; ----------------------------------------------------------------------------
detect_ram_kb:
    pushad
    xor eax, eax
    mov [s2_mem_kb], eax
    xor ebx, ebx
    mov si, 64
.e820_loop:
    mov di, 0x6300
    xor eax, eax
    mov [di + 0], eax
    mov [di + 4], eax
    mov [di + 8], eax
    mov [di + 12], eax
    mov [di + 16], eax
    mov [di + 20], eax
    mov eax, 0x0000E820
    mov ecx, 24
    mov edx, 0x534D4150
    int 0x15
    jc .e820_end
    cmp eax, 0x534D4150
    jne .e820_end
    cmp dword [0x6310], 1
    jne .e820_next
    mov eax, [0x6308]
    mov edx, [0x630C]
    shrd eax, edx, 10
    shr edx, 10
    test edx, edx
    jz .e820_add
    mov eax, 0x003FFFFF
.e820_add:
    add [s2_mem_kb], eax
    jnc .e820_next
    mov dword [s2_mem_kb], 0x003FFFFF
.e820_next:
    test ebx, ebx
    jz .e820_end
    dec si
    jnz .e820_loop
.e820_end:
    mov eax, [s2_mem_kb]
    cmp eax, 1024
    jae .ram_done
    xor ax, ax
    xor bx, bx
    xor cx, cx
    xor dx, dx
    mov ax, 0xE801
    int 0x15
    jc .ram_fb
    test ax, ax
    jnz .e801_ok
    test bx, bx
    jnz .e801_ok
    mov ax, cx
    mov bx, dx
.e801_ok:
    movzx eax, ax
    add eax, 1024
    movzx ebx, bx
    shl ebx, 6
    add eax, ebx
    cmp eax, 1024
    jae .ram_store
.ram_fb:
    mov eax, 65536
.ram_store:
    mov [s2_mem_kb], eax
.ram_done:
    mov eax, [s2_mem_kb]
    mov [BOOTINFO_ADDR + BI_MEM_KB], eax
    popad
    ret

s2_print:
    pusha
    mov ah, 0x0E
    xor bx, bx
.l: lodsb
    test al, al
    jz .d
    int 0x10
    jmp .l
.d: popa
    ret

; ----------------------------------------------------------------------------
; Flat 32-bit GDT (bootstrap; replaced with Ring-3+TSS GDT in ring3.asm)
; ----------------------------------------------------------------------------
align 8
gdt_start:
    dq 0x0000000000000000   ; 0x00: Null
    dq 0x00CF9A000000FFFF   ; 0x08: Ring-0 Code (4 GB)
    dq 0x00CF92000000FFFF   ; 0x10: Ring-0 Data (4 GB)
gdt_end:

gdt_desc:
    dw gdt_end - gdt_start - 1
    dd gdt_start

; Strings & state
msg_s2:       db "[ HackOS v0.20.0 ] Stage 2 (FAT32)...", 13, 10, 0
msg_fat:      db "Loading /BOOT/KERNEL.LZ4...", 13, 10, 0
msg_vbe:      db "Setting VBE graphics...", 13, 10, 0
msg_novbe:    db "No VBE mode!", 13, 10, 0
msg_badfat:   db "Bad FAT32 BPB!", 13, 10, 0
msg_diskerr:  db "Disk read error!", 13, 10, 0
msg_nokern:       db "Missing /BOOT/KERNEL.LZ4!", 13, 10, 0
msg_bak:          db "Fallback: Loading /BOOT/KERNEL.BAK...", 13, 10, 0

str_dir_boot:     db "BOOT       "
str_file_kern:    db "KERNEL  LZ4"
str_file_kern_bak: db "KERNEL  BAK"
str_file_fw:      db "IPW2200 FW "

s2_mem_kb:      dd 0
s2_fw_sz:       dd 0
s2_chk_sz:      dd 0
s2_hi_dst:      dd 0
f32_part_lba:   dd 0
f32_spc:        dd 0
f32_fat_lba:    dd 0
f32_data_lba:   dd 0
f32_root_clus:  dd 0
f32_boot_clus:  dd 0
f32_cached_fat: dd 0xFFFFFFFF
f32_cur_clus:   dd 0
f32_sec_lba:    dd 0
f32_sec_rem:    dd 0
f32_bytes_rem:  dd 0
f32_chunk_sec:  dd 0
f32_want_name:  dw 0
f32_want_dir:   db 0

vbe_version:    dw 0
mode_ptr_off:   dw 0
mode_ptr_seg:   dw 0
cur_mode:       dw 0
best_score:     db 0

s2_boot_drive:  db 0
align 4
s2_dap:
    db 0x10
    db 0x00
s2_dap_count:   dw 0
s2_dap_off:     dw 0
s2_dap_seg:     dw 0
s2_dap_lba_lo:  dd 0
s2_dap_lba_hi:  dd 0

; ----------------------------------------------------------------------------
; 32-bit Protected Mode Trampoline
; ----------------------------------------------------------------------------
[bits 32]
pm_start:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov esp, KERNEL_STACK
    cld

    ; Decompress HLZ4 from KERNEL_CLEAN_COPY (0x00A80000) -> KERNEL_LOAD (0x00100000)
    cmp dword [KERNEL_CLEAN_COPY], "HLZ4"
    jne .copy_raw
    lea esi, [KERNEL_CLEAN_COPY + 12]
    mov ebx, [KERNEL_CLEAN_COPY + 4]
    add ebx, esi
    mov edi, KERNEL_LOAD
.lz4_loop:
    cmp esi, ebx
    jae .launch_k
    movzx edx, byte [esi]
    inc esi
    mov ecx, edx
    shr ecx, 4
    cmp ecx, 15
    jne .lz4_lit_cp
.lz4_lit_ext:
    cmp esi, ebx
    jae .launch_k
    movzx eax, byte [esi]
    inc esi
    add ecx, eax
    cmp al, 255
    je .lz4_lit_ext
.lz4_lit_cp:
    rep movsb
    cmp esi, ebx
    jae .launch_k
    movzx eax, word [esi]
    add esi, 2
    test eax, eax
    jz .launch_k
    mov ecx, edx
    and ecx, 15
    cmp ecx, 15
    jne .lz4_mat_go
.lz4_mat_ext:
    cmp esi, ebx
    jae .launch_k
    push eax
    movzx eax, byte [esi]
    inc esi
    add ecx, eax
    cmp al, 255
    pop eax
    je .lz4_mat_ext
.lz4_mat_go:
    add ecx, 4
    push esi
    mov esi, edi
    sub esi, eax
    rep movsb
    pop esi
    jmp .lz4_loop

.copy_raw:
    mov esi, KERNEL_CLEAN_COPY
    mov edi, KERNEL_LOAD
    mov ecx, [BOOTINFO_ADDR + BI_KERN_LZ4_SZ]
    rep movsb

.launch_k:
    jmp 0x08:KERNEL_LOAD
