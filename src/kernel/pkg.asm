; ============================================================================
; HackOS Kernel - Native Package Manager (hpkg), ELF32 & HXA1 Loader (v0.18)
; ============================================================================
; Direct X41 HTTP/HTTPS installation (no middle-man proxy), HLZ4 payload
; decompression, SHA-256 verification, ELF32 (ET_DYN PIE + ET_EXEC) loader,
; HXA1 relocatable loader, HackFS v1 persistence, and 4 dynamic GUI slots.
; ============================================================================

; HPK1 container header (128 bytes)
HPK_HDR_SZ          equ 128
HPK_F_GUI           equ 0x0001
HPK_F_CLI           equ 0x0002
HPK_F_HLZ4          equ 0x0004
HPK_F_ELF32         equ 0x0008
HPK_F_HXA1          equ 0x0010
HPK_F_KMOD          equ 0x0020

HPK_OFF_MAGIC       equ 0x00            ; "HPK1"
HPK_OFF_VER         equ 0x04            ; u16 = 1
HPK_OFF_ABI         equ 0x06            ; u16 = min ABI version
HPK_OFF_FLAGS       equ 0x08            ; u32
HPK_OFF_NAME        equ 0x0C            ; char[24]
HPK_OFF_TITLE       equ 0x24            ; char[32]
HPK_OFF_VERSION     equ 0x44            ; char[12]
HPK_OFF_RAW_SZ      equ 0x50            ; u32
HPK_OFF_COMP_SZ     equ 0x54            ; u32
HPK_OFF_SHA256      equ 0x58            ; u8[32]
HPK_OFF_MIN_W       equ 0x78            ; u16
HPK_OFF_MIN_H       equ 0x7A            ; u16
HPK_OFF_DEF_W       equ 0x7C            ; u16
HPK_OFF_DEF_H       equ 0x7E            ; u16

PKG_DL_DYN_SZ       equ 0x00400000      ; 4 MB dynamic download / .hpk read buffer
PKG_DEC_DYN_SZ      equ 0x00800000      ; 8 MB dynamic HLZ4 decompress staging cap

; Work buffers inside PKG_WORK_BUF (4 KB)
PKW_URL             equ (PKG_WORK_BUF + 0x000) ; 512 B
PKW_HOST            equ (PKG_WORK_BUF + 0x200) ; 128 B
PKW_PATH            equ (PKG_WORK_BUF + 0x280) ; 512 B
PKW_LOC             equ (PKG_WORK_BUF + 0x480) ; 512 B
PKW_REPO_URL        equ (PKG_WORK_BUF + 0x680) ; 256 B
PKW_ARGS            equ (PKG_WORK_BUF + 0x780) ; 128 B
PKW_ARGV            equ (PKG_WORK_BUF + 0x800) ; 64 B (16 dd)
PKW_SHA_CALC        equ (PKG_WORK_BUF + 0x840) ; 32 B
PKW_SHA_EXP         equ (PKG_WORK_BUF + 0x860) ; 32 B
PKW_FN              equ (PKG_WORK_BUF + 0x880) ; 64 B
PKW_LINE            equ (PKG_WORK_BUF + 0x8C0) ; 256 B

; Menu & slot buffers inside PKG_MENU_BUF (4 KB)
PKM_ITEMS           equ (PKG_MENU_BUF + 0x000) ; 33 x 12 B dynamic Start->Packages menu
PKM_SLOTS           equ (PKG_MENU_BUF + 0x200) ; 4 x 80 B GUI slot structs
PKM_SLOT_SZ         equ 80

; Slot struct offsets
PSL_ACTIVE          equ 0               ; db
PSL_DB_IDX          equ 4               ; dd
PSL_BASE            equ 8               ; dd
PSL_ON_DRAW         equ 12              ; dd
PSL_ON_KEY          equ 16              ; dd
PSL_ON_CLICK        equ 20              ; dd
PSL_ON_WHEEL        equ 24              ; dd
PSL_ON_POLL         equ 28              ; dd
PSL_ON_CLOSE        equ 32              ; dd
PSL_CTX             equ 36              ; dd (slot_id)
PSL_TITLE           equ 40              ; char[40]

; Installed DB (PKG_DB_BUF: 32 x 128 B)
PKG_DB_MAX          equ 32
PKG_DB_SZ           equ 128
PDB_USED            equ 0               ; db
PDB_FLAGS           equ 1               ; db
PDB_MIN_W           equ 2               ; dw
PDB_MIN_H           equ 4               ; dw
PDB_DEF_W           equ 6               ; dw
PDB_DEF_H           equ 8               ; dw
PDB_HPK_SZ          equ 12              ; dd
PDB_NAME            equ 16              ; char[24]
PDB_TITLE           equ 40              ; char[32]
PDB_VER             equ 72              ; char[12]
PDB_SHA256          equ 84              ; u8[32]

; Repo index (PKG_REPO_BUF: 64 x 256 B)
PKG_REPO_MAX        equ 64
PKG_REPO_SZ         equ 256
PRE_USED            equ 0               ; db
PRE_IS_GUI          equ 1               ; db
PRE_SIZE            equ 4               ; dd
PRE_SHA256          equ 8               ; u8[32]
PRE_NAME            equ 40              ; char[24]
PRE_VER             equ 64              ; char[12]
PRE_FILE            equ 76              ; char[48]
PRE_TITLE           equ 124             ; char[32]
PRE_SUM             equ 156             ; char[96]

; ============================================================================
; pkg_init: initialize package DB, slots, menu, and load HackFS state
; ============================================================================
pkg_init:
    pushad
    ; Zero DB, repo, work, menu/slot arenas
    mov edi, PKG_RAM_BASE
    xor eax, eax
    mov ecx, (0x7000 / 4)
    rep stosd

    mov dword [pkg_db_cnt], 0
    mov dword [pkg_repo_cnt], 0
    mov byte [pkg_cli_busy], 0

    ; Initialize 4 GUI slot bases and default titles
    xor ecx, ecx
.sl_init:
    cmp ecx, APP_SLOT_CNT
    jae .sl_done
    imul edi, ecx, PKM_SLOT_SZ
    add edi, PKM_SLOTS
    mov eax, ecx
    imul eax, APP_SLOT_SZ
    add eax, APP_SLOTS_BASE
    mov [edi + PSL_BASE], eax
    mov [edi + PSL_CTX], ecx
    add edi, PSL_TITLE
    mov esi, str_pkg_slot_def
    call copy_z_adv
    mov al, cl
    add al, '0'
    mov [edi], al
    mov byte [edi + 1], 0
    inc ecx
    jmp .sl_init
.sl_done:

    ; Pre-populate default public GitHub Pages repo URL (overridden by hpkg.cfg)
    mov esi, str_pkg_def_repo
    mov edi, PKW_REPO_URL
    mov ecx, 255
    call sys_copy_bounded

    ; Load saved repo URL, DB, and cached repo index if HackFS is mounted
    cmp byte [fs_mounted], 1
    jne .finish

    mov esi, str_fn_hpkg_cfg
    mov edi, PKW_REPO_URL
    mov ecx, 255
    call fs_read_file
    jnc .try_db
    ; Strip trailing CR/LF/spaces
    mov edi, PKW_REPO_URL
    add edi, eax
.tr_r:
    cmp edi, PKW_REPO_URL
    jbe .tr_d
    mov al, [edi - 1]
    cmp al, 10
    je .tr_st
    cmp al, 13
    je .tr_st
    cmp al, ' '
    je .tr_st
    jmp .tr_d
.tr_st:
    dec edi
    jmp .tr_r
.tr_d:
    mov byte [edi], 0

.try_db:
    call pkg_load_db

    mov esi, str_fn_hpkg_idx
    mov edi, PKG_REPO_RAW
    mov ecx, 65535
    call fs_read_file
    jnc .finish
    mov byte [PKG_REPO_RAW + eax], 0
    call pkg_parse_repo

.finish:
    call pkg_rebuild_menu
    popad
    ret

; Helper: EAX = slot_id (0..3) -> EDI = &slot.title[0]
pkg_get_slot_title_ptr:
    imul edi, eax, PKM_SLOT_SZ
    add edi, PKM_SLOTS + PSL_TITLE
    ret

; Helper: ESI = pkg name -> writes "/pkg_<name>.hpk" into PKW_FN (max 31 chars)
pkg_build_hpk_fname:
    push eax
    push ecx
    push esi
    push edi
    mov edi, PKW_FN
    mov byte [edi], '/'
    inc edi
    mov dword [edi], "pkg_"
    add edi, 4
    mov ecx, 22
.cp:
    lodsb
    test al, al
    jz .d
    mov [edi], al
    inc edi
    dec ecx
    jnz .cp
.d:
    mov dword [edi], ".hpk"
    mov byte [edi + 4], 0
    pop edi
    pop esi
    pop ecx
    pop eax
    ret

; ============================================================================
; Bounds-Checked HLZ4 Block Decompressor (matches stage2.asm & build.ps1)
;   ESI = src, ECX = src_len, EDI = dst, EDX = dst_max
;   Output: CF=1, EAX = bytes_written; CF=0 on bounds error
; ============================================================================
pkg_lz4_decompress:
    pushad
    mov [plz_dst_start], edi
    lea eax, [edi + edx]
    mov [plz_dst_end], eax
    lea ebx, [esi + ecx]                ; src_end

.loop:
    cmp esi, ebx
    jae .ok
    movzx edx, byte [esi]               ; token
    inc esi

    ; Literal length = token >> 4
    mov ecx, edx
    shr ecx, 4
    cmp ecx, 15
    jne .lit_cp
.lit_ext:
    cmp esi, ebx
    jae .fail
    movzx eax, byte [esi]
    inc esi
    add ecx, eax
    cmp al, 255
    je .lit_ext
.lit_cp:
    lea eax, [esi + ecx]
    cmp eax, ebx
    ja .fail
    lea eax, [edi + ecx]
    cmp eax, [plz_dst_end]
    ja .fail
    rep movsb

    cmp esi, ebx
    jae .ok

    ; Match offset (16-bit LE)
    lea eax, [esi + 2]
    cmp eax, ebx
    ja .fail
    movzx eax, word [esi]
    add esi, 2
    test eax, eax
    jz .fail

    ; Match length = (token & 15) + 4
    mov ecx, edx
    and ecx, 15
    cmp ecx, 15
    jne .mat_go
.mat_ext:
    cmp esi, ebx
    jae .fail
    push eax
    movzx eax, byte [esi]
    inc esi
    add ecx, eax
    cmp al, 255
    pop eax
    je .mat_ext
.mat_go:
    add ecx, 4
    ; Bounds check match source & dst
    push edx
    mov edx, edi
    sub edx, eax                        ; match_src
    cmp edx, [plz_dst_start]
    pop edx
    jb .fail
    push eax
    lea eax, [edi + ecx]
    cmp eax, [plz_dst_end]
    pop eax
    ja .fail

    push esi
    mov esi, edi
    sub esi, eax
    rep movsb                           ; byte-by-byte handles overlapping RLE
    pop esi
    jmp .loop

.ok:
    sub edi, [plz_dst_start]
    mov [esp + 28], edi                 ; return EAX = bytes_written
    popad
    stc
    ret
.fail:
    popad
    xor eax, eax
    clc
    ret

; ============================================================================
; HXA1 Relocatable Loader
;   ESI = buf, ECX = len, EDI = slot_base, EDX = slot_size
;   Output: CF=1, EAX = entry_addr; CF=0 on error
; ============================================================================
pkg_load_hxa1:
    pushad
    cmp ecx, 32
    jb .fail
    cmp dword [esi + 0], "HXA1"
    jne .fail

    mov eax, [esi + 4]                  ; entry_off
    mov [pld_entry], eax
    mov ebx, [esi + 8]                  ; code_data_sz
    mov [pld_cd_sz], ebx
    mov ebp, [esi + 12]                 ; bss_sz
    mov [pld_bss_sz], ebp

    ; Check code_data_sz + bss_sz <= slot_size
    mov eax, ebx
    add eax, ebp
    jc .fail
    cmp eax, edx
    ja .fail
    cmp [pld_entry], ebx
    jae .fail

    ; Check reloc table fits inside buf
    mov eax, [esi + 16]                 ; reloc_off
    mov edx, [esi + 20]                 ; reloc_cnt
    mov [pld_rel_cnt], edx
    lea edx, [edx * 4]
    add edx, eax
    jc .fail
    cmp edx, ecx
    ja .fail
    ; Also verify code_data_sz fits after 32-byte header
    lea edx, [ebx + 32]
    cmp edx, ecx
    ja .fail

    ; Copy code+data into slot_base
    push esi
    push edi
    add esi, 32
    mov ecx, ebx
    rep movsb
    ; Zero .bss
    xor eax, eax
    mov ecx, ebp
    rep stosb
    pop edi                             ; edi = slot_base
    pop esi                             ; esi = hxa buf

    ; Apply relocations
    mov ecx, [pld_rel_cnt]
    test ecx, ecx
    jz .done_ok
    add esi, [esi + 16]                 ; esi = reloc array
    sub ebx, 4                          ; max valid reloc offset = code_data_sz - 4
.rel_l:
    mov eax, [esi]
    cmp eax, ebx
    ja .fail
    add [edi + eax], edi
    add esi, 4
    dec ecx
    jnz .rel_l

.done_ok:
    mov eax, [pld_entry]
    add eax, edi
    mov [esp + 28], eax
    popad
    stc
    ret
.fail:
    popad
    xor eax, eax
    clc
    ret

; ============================================================================
; ELF32 Loader (Supports ET_DYN PIE w/ R_386_RELATIVE and ET_EXEC)
;   ESI = elf_buf, ECX = elf_len, EDI = slot_base, EDX = slot_size
;   Output: CF=1, EAX = entry_addr; CF=0 on error
; ============================================================================
pkg_load_elf32:
    pushad
    mov [pe_buf], esi
    mov [pe_len], ecx
    mov [pe_slot], edi
    mov [pe_slotsz], edx

    ; Validate ELF32 header (52 bytes)
    cmp ecx, 52
    jb .fail
    cmp dword [esi + 0], 0x464C457F     ; "\x7fELF"
    jne .fail
    cmp byte [esi + 4], 1               ; EI_CLASS = ELFCLASS32
    jne .fail
    cmp byte [esi + 5], 1               ; EI_DATA = ELFDATA2LSB
    jne .fail
    movzx eax, word [esi + 16]          ; e_type
    cmp eax, 2                          ; ET_EXEC
    je .type_ok
    cmp eax, 3                          ; ET_DYN
    jne .fail
.type_ok:
    mov [pe_type], eax
    cmp word [esi + 18], 3              ; e_machine = EM_386
    jne .fail

    mov eax, [esi + 24]                 ; e_entry
    mov [pe_entry], eax
    mov eax, [esi + 28]                 ; e_phoff
    mov [pe_phoff], eax
    movzx ebx, word [esi + 42]          ; e_phentsize
    mov [pe_phent], ebx
    movzx ebp, word [esi + 44]          ; e_phnum
    mov [pe_phnum], ebp

    cmp ebx, 32
    jb .fail
    test ebp, ebp
    jz .fail
    cmp ebp, 16
    ja .fail

    ; Bounds check program header table
    mov eax, ebx
    imul eax, ebp
    add eax, [pe_phoff]
    jc .fail
    cmp eax, ecx
    ja .fail

    ; Pass 1: find min_vaddr, max_vaddr across PT_LOAD (1), find PT_DYNAMIC (2)
    mov dword [pe_min_va], 0xFFFFFFFF
    mov dword [pe_max_va], 0
    mov dword [pe_has_load], 0
    mov dword [pe_dyn_va], 0
    mov dword [pe_dyn_sz], 0

    mov esi, [pe_buf]
    add esi, [pe_phoff]
    mov ecx, [pe_phnum]
.p1:
    mov eax, [esi + 0]                  ; p_type
    cmp eax, 1                          ; PT_LOAD
    jne .p1_dyn
    mov dword [pe_has_load], 1
    mov eax, [esi + 8]                  ; p_vaddr
    cmp eax, [pe_min_va]
    jae .p1_max
    mov [pe_min_va], eax
.p1_max:
    add eax, [esi + 20]                 ; p_vaddr + p_memsz
    jc .fail
    cmp eax, [pe_max_va]
    jbe .p1_nx
    mov [pe_max_va], eax
    jmp .p1_nx
.p1_dyn:
    cmp eax, 2                          ; PT_DYNAMIC
    jne .p1_nx
    mov eax, [esi + 8]                  ; p_vaddr
    mov [pe_dyn_va], eax
    mov eax, [esi + 16]                 ; p_filesz
    mov [pe_dyn_sz], eax
.p1_nx:
    add esi, [pe_phent]
    dec ecx
    jnz .p1

    cmp dword [pe_has_load], 1
    jne .fail
    mov eax, [pe_max_va]
    sub eax, [pe_min_va]                ; image span
    jbe .fail
    cmp eax, [pe_slotsz]
    ja .fail
    mov [pe_img_sz], eax

    ; Compute load_delta
    cmp dword [pe_type], 3              ; ET_DYN
    jne .exec_delta
    mov eax, [pe_slot]
    sub eax, [pe_min_va]
    mov [pe_delta], eax
    jmp .zero_slot

.exec_delta:
    mov eax, [pe_min_va]
    cmp eax, [pe_slot]
    jb .fail
    mov eax, [pe_slot]
    add eax, [pe_slotsz]
    cmp [pe_max_va], eax
    ja .fail
    mov dword [pe_delta], 0

.zero_slot:
    ; Zero entire loaded image span (handles .bss cleanly)
    mov edi, [pe_slot]
    xor eax, eax
    mov ecx, [pe_img_sz]
    rep stosb

    ; Pass 2: copy PT_LOAD segments
    mov esi, [pe_buf]
    add esi, [pe_phoff]
    mov ecx, [pe_phnum]
.p2:
    cmp dword [esi + 0], 1              ; PT_LOAD
    jne .p2_nx
    mov eax, [esi + 4]                  ; p_offset
    mov ebx, [esi + 16]                 ; p_filesz
    mov edx, [esi + 20]                 ; p_memsz
    cmp ebx, edx
    ja .fail
    mov edx, eax
    add edx, ebx
    jc .fail
    cmp edx, [pe_len]
    ja .fail
    test ebx, ebx
    jz .p2_nx
    push esi
    push ecx
    mov edi, [esi + 8]                  ; p_vaddr
    add edi, [pe_delta]
    mov esi, [pe_buf]
    add esi, eax
    mov ecx, ebx
    rep movsb
    pop ecx
    pop esi
.p2_nx:
    add esi, [pe_phent]
    dec ecx
    jnz .p2

    ; Pass 3: process PT_DYNAMIC for DT_REL / R_386_RELATIVE (ET_DYN)
    cmp dword [pe_type], 3
    jne .entry_chk
    cmp dword [pe_dyn_sz], 8
    jb .entry_chk

    mov dword [pe_dt_rel], 0
    mov dword [pe_dt_relsz], 0
    mov dword [pe_dt_relent], 8

    mov esi, [pe_dyn_va]
    add esi, [pe_delta]
    ; Verify dyn table lies inside slot
    cmp esi, [pe_slot]
    jb .fail
    mov ecx, [pe_dyn_sz]
    shr ecx, 3                          ; number of 8-byte Elf32_Dyn entries
.dyn_l:
    test ecx, ecx
    jz .apply_rel
    mov eax, [esi + 0]                  ; d_tag
    mov ebx, [esi + 4]                  ; d_val
    test eax, eax                       ; DT_NULL
    jz .apply_rel
    cmp eax, 17                         ; DT_REL
    jne .d1
    mov [pe_dt_rel], ebx
    jmp .dn
.d1:
    cmp eax, 18                         ; DT_RELSZ
    jne .d2
    mov [pe_dt_relsz], ebx
    jmp .dn
.d2:
    cmp eax, 19                         ; DT_RELENT
    jne .dn
    mov [pe_dt_relent], ebx
.dn:
    add esi, 8
    dec ecx
    jnz .dyn_l

.apply_rel:
    mov eax, [pe_dt_relsz]
    test eax, eax
    jz .entry_chk
    mov ecx, [pe_dt_relent]
    cmp ecx, 8
    jb .fail

    mov esi, [pe_dt_rel]
    add esi, [pe_delta]
    mov ebx, [pe_slot]
    add ebx, [pe_img_sz]                ; slot_end
    cmp esi, [pe_slot]
    jb .fail
    mov edx, esi
    add edx, eax
    jc .fail
    cmp edx, ebx
    ja .fail

    xor edx, edx
    div ecx                             ; eax = reloc count
    mov ecx, eax
    mov edi, ebx
    sub edi, 4                          ; max target addr = slot_end - 4
.rel_l:
    test ecx, ecx
    jz .entry_chk
    mov eax, [esi + 4]                  ; r_info
    and eax, 0xFF                       ; ELF32_R_TYPE
    test eax, eax                       ; R_386_NONE
    jz .rel_nx
    cmp eax, 8                          ; R_386_RELATIVE
    jne .fail
    mov eax, [esi + 0]                  ; r_offset
    add eax, [pe_delta]
    cmp eax, [pe_slot]
    jb .fail
    cmp eax, edi
    ja .fail
    mov edx, [pe_delta]
    add [eax], edx
.rel_nx:
    add esi, [pe_dt_relent]
    dec ecx
    jnz .rel_l

.entry_chk:
    mov eax, [pe_entry]
    add eax, [pe_delta]
    cmp eax, [pe_slot]
    jb .fail
    mov ebx, [pe_slot]
    add ebx, [pe_img_sz]
    cmp eax, ebx
    jae .fail
    mov [esp + 28], eax                 ; return EAX = entry
    popad
    stc
    ret

.fail:
    popad
    xor eax, eax
    clc
    ret

; ============================================================================
; Dynamic KVMM Staging Buffer Helpers (4 MB HTTP/FAT32, 8 MB HLZ4 Decompress)
; ============================================================================
pkg_dl_alloc_http:
    pushad
    call pkg_dl_free_bufs
    mov eax, PKG_DL_DYN_SZ
    call vmm_kalloc
    jnc .fb
    mov esi, eax                        ; raw_ptr
    mov eax, PKG_DL_DYN_SZ
    call vmm_kalloc
    jnc .rollback
    mov [pkg_dl_raw_ptr], esi
    mov dword [pkg_dl_raw_sz], PKG_DL_DYN_SZ
    mov [pkg_dl_body_ptr], eax
    mov dword [pkg_dl_body_sz], PKG_DL_DYN_SZ
    mov dword [pkg_dl_cap], PKG_DL_DYN_SZ
    popad
    ret
.rollback:
    mov eax, esi
    mov ecx, PKG_DL_DYN_SZ
    call vmm_kfree
.fb:
    mov dword [pkg_dl_raw_ptr], PKG_DL_RAW
    mov dword [pkg_dl_raw_sz], 0
    mov dword [pkg_dl_body_ptr], PKG_DL_BODY
    mov dword [pkg_dl_body_sz], 0
    mov dword [pkg_dl_cap], PKG_DL_RAW_MAX
    popad
    ret

pkg_dl_alloc_body:
    pushad
    call pkg_dl_free_bufs
    mov eax, PKG_DL_DYN_SZ
    call vmm_kalloc
    jnc .fb
    mov dword [pkg_dl_raw_ptr], 0
    mov dword [pkg_dl_raw_sz], 0
    mov [pkg_dl_body_ptr], eax
    mov dword [pkg_dl_body_sz], PKG_DL_DYN_SZ
    mov dword [pkg_dl_cap], PKG_DL_DYN_SZ
    popad
    ret
.fb:
    mov dword [pkg_dl_raw_ptr], 0
    mov dword [pkg_dl_raw_sz], 0
    mov dword [pkg_dl_body_ptr], PKG_DL_BODY
    mov dword [pkg_dl_body_sz], 0
    mov dword [pkg_dl_cap], PKG_DL_BODY_MAX
    popad
    ret

; Preserves EFLAGS and all GPRs so callers can free immediately before jnc/jc
pkg_dl_free_bufs:
    pushfd
    pushad
    mov ecx, [pkg_dl_raw_sz]
    test ecx, ecx
    jz .no_raw
    mov eax, [pkg_dl_raw_ptr]
    call vmm_kfree
.no_raw:
    mov ecx, [pkg_dl_body_sz]
    test ecx, ecx
    jz .no_body
    mov eax, [pkg_dl_body_ptr]
    call vmm_kfree
.no_body:
    xor eax, eax
    mov [pkg_dl_raw_ptr], eax
    mov [pkg_dl_raw_sz], eax
    mov [pkg_dl_body_ptr], eax
    mov [pkg_dl_body_sz], eax
    mov [pkg_dl_cap], eax
    popad
    popfd
    ret

; pkg_dec_alloc: EAX = raw_sz -> CF=1, EAX = ptr, EDX = alloc_sz
pkg_dec_alloc:
    push ebx
    push ecx
    test eax, eax
    jz .fail
    cmp eax, PKG_DEC_DYN_SZ
    ja .fail
    mov ebx, eax                        ; save raw_sz
    add eax, 4096 + 4095
    and eax, 0xFFFFF000
    cmp eax, 65536
    jae .sz_min
    mov eax, 65536
.sz_min:
    cmp eax, PKG_DEC_DYN_SZ
    jbe .sz_max
    mov eax, PKG_DEC_DYN_SZ
.sz_max:
    mov ecx, eax                        ; save alloc_sz
    call vmm_kalloc
    jc .ok
    ; Fallback to static PKG_CLI_SLOT when <= 1.5 MB
    cmp ebx, 0x00180000
    ja .fail
    mov eax, PKG_CLI_SLOT
    mov edx, 0x00180000
    pop ecx
    pop ebx
    stc
    ret
.ok:
    mov edx, ecx
    pop ecx
    pop ebx
    stc
    ret
.fail:
    pop ecx
    pop ebx
    xor eax, eax
    xor edx, edx
    clc
    ret

; pkg_dec_free: EAX = ptr, ECX = sz (preserves EFLAGS and all GPRs)
pkg_dec_free:
    pushfd
    pushad
    test ecx, ecx
    jz .done
    cmp eax, KVMM_BASE
    jb .done
    call vmm_kfree
.done:
    popad
    popfd
    ret

; ============================================================================
; Direct HTTP/HTTPS Fetcher (512 B URLs, 4 redirects, dynamic 4 MB KVMM bufs)
;   ESI = URL string (http://... or https://...)
;   Output: CF=1, EAX = body_len (in [pkg_dl_body_ptr]), [http_status_code] set
;           Caller MUST call pkg_dl_free_bufs after consuming [pkg_dl_body_ptr].
; ============================================================================
pkg_http_fetch:
    pushad
    cmp byte [async_net_busy], 1
    jne .an_ok
    cmp byte [r3_in_user], 0
    jne .err_nobufs
.an_wait:
    cmp byte [async_net_busy], 1
    jne .an_ok
    call sched_yield
    hlt
    jmp .an_wait
.an_ok:
    call pkg_dl_alloc_http
    mov edi, PKW_URL
    mov ecx, 511
    call sys_copy_bounded
    mov dword [pkg_dl_hops], 0

    mov esi, str_prog_pkg_dl
    mov edi, PKW_URL
    xor eax, eax
    call ui_progress_begin

.fetch_loop:
    call pkg_parse_url
    jnc .err

    mov esi, PKW_HOST
    call net_parse_ipv4
    jc .ip_ok
    call net_dns_resolve
    jnc .err
.ip_ok:
    mov [http_req_ip], eax

    mov eax, [pkg_dl_raw_ptr]
    mov [http_raw_dst], eax
    mov eax, [pkg_dl_body_ptr]
    mov [http_body_dst], eax
    mov eax, [pkg_dl_cap]
    dec eax
    mov [http_max_len], eax
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], PKW_HOST
    mov dword [http_req_path], PKW_PATH
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 800
    call net_http_request
    jnc .err_rst

    ; Follow 301/302/303/307/308 redirects (up to 4 hops)
    mov eax, [http_status_code]
    cmp eax, 301
    je .redir
    cmp eax, 302
    je .redir
    cmp eax, 303
    je .redir
    cmp eax, 307
    je .redir
    cmp eax, 308
    je .redir

    ; Auto-decompress gzip responses (0x1F 0x8B) from CDNs like GitHub Pages
    mov eax, [http_last_body_len]
    cmp eax, 18
    jb .body_ok
    mov esi, [pkg_dl_body_ptr]
    cmp word [esi], 0x8B1F
    jne .body_ok
    mov ecx, eax
    mov edi, [pkg_dl_raw_ptr]
    mov edx, [pkg_dl_cap]
    dec edx
    call img_gunzip
    jnc .err_rst
    push eax
    mov esi, [pkg_dl_raw_ptr]
    mov edi, [pkg_dl_body_ptr]
    mov ecx, eax
    rep movsb
    mov byte [edi], 0
    pop eax
.body_ok:
    mov dword [http_raw_dst], HTML_BUF_ADDR
    mov dword [http_body_dst], HTML_BODY_BUF
    mov dword [http_max_len], 0
    push eax
    mov ebx, eax
    xor esi, esi
    call ui_progress_update
    call ui_progress_end
    pop eax
    mov [esp + 28], eax
    popad
    stc
    ret

.redir:
    cmp dword [pkg_dl_hops], 4
    jae .err_rst
    call pkg_extract_location
    jnc .err_rst
    inc dword [pkg_dl_hops]
    jmp .fetch_loop

.err_rst:
    mov dword [http_raw_dst], HTML_BUF_ADDR
    mov dword [http_body_dst], HTML_BODY_BUF
    mov dword [http_max_len], 0
.err:
    call pkg_dl_free_bufs
    call ui_progress_end
.err_nobufs:
    popad
    xor eax, eax
    clc
    ret

str_prog_pkg_dl: db "Downloading Package...", 0

; Parse PKW_URL -> http_req_use_tls, http_req_port, PKW_HOST, PKW_PATH
pkg_parse_url:
    pushad
    mov esi, PKW_URL
    mov byte [http_req_use_tls], 0
    mov word [http_req_port], 80
    cmp dword [esi], "http"
    jne .bad
    add esi, 4
    cmp byte [esi], 's'
    jne .nt
    inc esi
    mov byte [http_req_use_tls], 1
    mov word [http_req_port], 443
.nt:
    cmp byte [esi], ':'
    jne .bad
    inc esi
    cmp word [esi], "//"
    jne .bad
    add esi, 2

    mov edi, PKW_HOST
    xor ecx, ecx
.hl:
    mov al, [esi]
    test al, al
    jz .hd
    cmp al, '/'
    je .hd
    cmp al, ':'
    je .port
    cmp al, '?'
    je .hd
    cmp ecx, 126
    jae .hd
    mov [edi], al
    inc edi
    inc esi
    inc ecx
    jmp .hl
.port:
    inc esi
    xor eax, eax
.pl:
    mov bl, [esi]
    cmp bl, '0'
    jb .pd
    cmp bl, '9'
    ja .pd
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .pl
.pd:
    test eax, eax
    jz .hd
    mov [http_req_port], ax
.hd:
    mov byte [edi], 0
    cmp byte [PKW_HOST], 0
    je .bad
    mov edi, PKW_PATH
    cmp byte [esi], '/'
    je .cp
    mov byte [edi], '/'
    inc edi
    cmp byte [esi], '?'
    jne .pdone
.cp:
    mov ecx, 510
    call sys_copy_bounded
    popad
    stc
    ret
.pdone:
    mov byte [edi], 0
    popad
    stc
    ret
.bad:
    popad
    clc
    ret

; Extract Location header from [pkg_dl_raw_ptr] -> PKW_URL
pkg_extract_location:
    pushad
    mov esi, [pkg_dl_raw_ptr]
    test esi, esi
    jz .fail
    mov ecx, [html_raw_len]
    cmp ecx, 4096
    jbe .s0
    mov ecx, 4096
.s0:
    lea ebx, [esi + ecx]
.scan:
    cmp esi, ebx
    jae .fail
    ; End of headers?
    cmp dword [esi], 0x0A0D0A0D
    je .fail
    ; Match "\nLocation:" case-insensitive
    cmp byte [esi], 10
    jne .nx
    inc esi
    push esi
    mov edi, str_pkg_loc_hdr
    call sys_str_prefix_ci
    pop esi
    jnc .scan
    add esi, 9
.sk_sp:
    cmp byte [esi], ' '
    jne .cp_loc
    inc esi
    jmp .sk_sp
.cp_loc:
    mov edi, PKW_LOC
    mov ecx, 510
.ll:
    cmp esi, ebx
    jae .ld
    lodsb
    cmp al, 13
    je .ld
    cmp al, 10
    je .ld
    test al, al
    jz .ld
    mov [edi], al
    inc edi
    dec ecx
    jnz .ll
.ld:
    mov byte [edi], 0
    cmp byte [PKW_LOC], 0
    je .fail
    ; Absolute http(s):// URL?
    cmp dword [PKW_LOC], "http"
    jne .rel
    mov esi, PKW_LOC
    mov edi, PKW_URL
    mov ecx, 511
    call sys_copy_bounded
    popad
    stc
    ret
.rel:
    ; Root-relative /path: rebuild scheme://host[:port]/path
    cmp byte [PKW_LOC], '/'
    jne .fail
    mov edi, PKW_URL
    mov ebp, PKW_URL + 510
    mov esi, str_pkg_http_p
    cmp byte [http_req_use_tls], 1
    jne .r_sc
    mov esi, str_pkg_https_p
.r_sc:
    call sys_append_bounded
    mov esi, PKW_HOST
    call sys_append_bounded
    mov esi, PKW_LOC
    call sys_append_bounded
    mov byte [edi], 0
    popad
    stc
    ret
.nx:
    inc esi
    jmp .scan
.fail:
    popad
    clc
    ret

; ============================================================================
; Hex & SHA-256 Helpers
; ============================================================================
; pkg_hex_to_bin32: ESI = 64-char hex string, EDI = out32 -> CF=1 ok
pkg_hex_to_bin32:
    pushad
    mov ecx, 32
.l:
    call .nib
    jnc .bad
    shl al, 4
    mov ah, al
    call .nib
    jnc .bad
    or al, ah
    stosb
    dec ecx
    jnz .l
    popad
    stc
    ret
.nib:
    lodsb
    cmp al, '0'
    jb .nb
    cmp al, '9'
    jbe .nd
    cmp al, 'a'
    jb .nu
    cmp al, 'f'
    ja .nb
    sub al, 'a' - 10
    stc
    ret
.nu:
    cmp al, 'A'
    jb .nb
    cmp al, 'F'
    ja .nb
    sub al, 'A' - 10
    stc
    ret
.nd:
    sub al, '0'
    stc
    ret
.nb:
    clc
    ret
.bad:
    popad
    clc
    ret

; pkg_mem_eq32: ESI vs EDI (32 bytes) -> CF=1 equal
pkg_mem_eq32:
    push ecx
    push esi
    push edi
    mov ecx, 8
    repe cmpsd
    jne .ne
    pop edi
    pop esi
    pop ecx
    stc
    ret
.ne:
    pop edi
    pop esi
    pop ecx
    clc
    ret

; ============================================================================
; Repo Index Parser (repo.txt: name|version|type|size|sha256|file|title|sum)
; ============================================================================
pkg_parse_repo:
    pushad
    mov edi, PKG_REPO_BUF
    xor eax, eax
    mov ecx, (PKG_REPO_MAX * PKG_REPO_SZ) / 4
    rep stosd
    mov dword [pkg_repo_cnt], 0

    mov esi, PKG_REPO_RAW
.line_loop:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, 13
    je .skip_eol
    cmp al, 10
    je .skip_eol
    cmp al, ' '
    je .skip_eol
    cmp al, '#'
    jne .parse_ent
.skip_to_eol:
    lodsb
    test al, al
    jz .done
    cmp al, 10
    jne .skip_to_eol
    jmp .line_loop
.skip_eol:
    inc esi
    jmp .line_loop

.parse_ent:
    mov eax, [pkg_repo_cnt]
    cmp eax, PKG_REPO_MAX
    jae .done
    imul ebx, eax, PKG_REPO_SZ
    add ebx, PKG_REPO_BUF

    ; Field 0: name (23 chars)
    lea edi, [ebx + PRE_NAME]
    mov ecx, 23
    call .copy_field
    jnc .skip_to_eol
    cmp byte [ebx + PRE_NAME], 0
    je .skip_to_eol

    ; Field 1: version (11 chars)
    lea edi, [ebx + PRE_VER]
    mov ecx, 11
    call .copy_field
    jnc .skip_to_eol

    ; Field 2: type ("gui" / "cli")
    mov edi, PKW_LINE
    mov ecx, 15
    call .copy_field
    jnc .skip_to_eol
    mov byte [ebx + PRE_IS_GUI], 0
    cmp dword [PKW_LINE], "gui"
    jne .f3
    mov byte [ebx + PRE_IS_GUI], 1
.f3:
    ; Field 3: size (decimal)
    mov edi, PKW_LINE
    mov ecx, 15
    call .copy_field
    jnc .skip_to_eol
    push esi
    mov esi, PKW_LINE
    call pkg_parse_dec
    mov [ebx + PRE_SIZE], eax
    pop esi

    ; Field 4: sha256 (64 hex chars)
    mov edi, PKW_LINE
    mov ecx, 66
    call .copy_field
    jnc .skip_to_eol
    push esi
    mov esi, PKW_LINE
    lea edi, [ebx + PRE_SHA256]
    call pkg_hex_to_bin32
    pop esi
    jnc .skip_to_eol

    ; Field 5: filename (47 chars)
    lea edi, [ebx + PRE_FILE]
    mov ecx, 47
    call .copy_field
    jnc .skip_to_eol

    ; Field 6: title (31 chars)
    lea edi, [ebx + PRE_TITLE]
    mov ecx, 31
    call .copy_field
    ; Field 7: summary (95 chars, optional)
    lea edi, [ebx + PRE_SUM]
    mov ecx, 95
    call .copy_field

    ; Advance past EOL if not already at EOL
    cmp byte [esi], 0
    je .commit
    cmp byte [esi], 10
    jne .adv_eol
    inc esi
    jmp .commit
.adv_eol:
    lodsb
    test al, al
    jz .commit
    cmp al, 10
    jne .adv_eol
.commit:
    mov byte [ebx + PRE_USED], 1
    inc dword [pkg_repo_cnt]
    jmp .line_loop

.done:
    popad
    ret

; Copy characters from ESI until '|' or CR/LF/NUL into EDI (max ECX)
; Advances ESI past '|'; CF=1 if delimiter was '|', CF=0 if EOL/NUL
.copy_field:
    push eax
    push edx
    mov edx, ecx
.cf_l:
    mov al, [esi]
    test al, al
    jz .cf_eol
    cmp al, 13
    je .cf_eol
    cmp al, 10
    je .cf_eol
    cmp al, '|'
    je .cf_pipe
    test edx, edx
    jz .cf_sk
    mov [edi], al
    inc edi
    dec edx
.cf_sk:
    inc esi
    jmp .cf_l
.cf_pipe:
    mov byte [edi], 0
    inc esi
    pop edx
    pop eax
    stc
    ret
.cf_eol:
    mov byte [edi], 0
    cmp byte [esi], 13
    jne .cf_e2
    inc esi
.cf_e2:
    pop edx
    pop eax
    clc
    ret

pkg_parse_dec:
    xor eax, eax
    push ebx
.l:
    mov bl, [esi]
    cmp bl, '0'
    jb .d
    cmp bl, '9'
    ja .d
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .l
.d:
    pop ebx
    ret

; ============================================================================
; DB Lookup, Persistence & Dynamic Start->Packages Menu Builder
; ============================================================================
; pkg_find_db: ESI = name -> CF=1, EAX=db_idx, EDI=entry ptr
pkg_find_db:
    push ebx
    push ecx
    xor ecx, ecx
.l:
    cmp ecx, PKG_DB_MAX
    jae .nf
    imul edi, ecx, PKG_DB_SZ
    add edi, PKG_DB_BUF
    cmp byte [edi + PDB_USED], 1
    jne .nx
    push edi
    add edi, PDB_NAME
    call sys_str_eq_ci
    pop edi
    jc .ok
.nx:
    inc ecx
    jmp .l
.ok:
    mov eax, ecx
    pop ecx
    pop ebx
    stc
    ret
.nf:
    pop ecx
    pop ebx
    clc
    ret

; pkg_find_repo: ESI = name -> CF=1, EAX=repo_idx, EDI=entry ptr
pkg_find_repo:
    push ecx
    xor ecx, ecx
.l:
    cmp ecx, PKG_REPO_MAX
    jae .nf
    imul edi, ecx, PKG_REPO_SZ
    add edi, PKG_REPO_BUF
    cmp byte [edi + PRE_USED], 1
    jne .nx
    push edi
    add edi, PRE_NAME
    call sys_str_eq_ci
    pop edi
    jc .ok
.nx:
    inc ecx
    jmp .l
.ok:
    mov eax, ecx
    pop ecx
    stc
    ret
.nf:
    pop ecx
    clc
    ret

pkg_save_db:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    ; Serialize DB into PKG_DL_RAW (temporary scratch)
    mov edi, PKG_DL_RAW
    mov ebp, PKG_DL_RAW + 8192
    xor ecx, ecx
.l:
    cmp ecx, PKG_DB_MAX
    jae .write
    imul ebx, ecx, PKG_DB_SZ
    add ebx, PKG_DB_BUF
    cmp byte [ebx + PDB_USED], 1
    jne .nx
    ; name|flags|minw|minh|defw|defh|hpk_sz|ver|title\n
    lea esi, [ebx + PDB_NAME]
    call sys_append_bounded
    mov byte [edi], '|'
    inc edi
    movzx eax, byte [ebx + PDB_FLAGS]
    call pkg_append_dec
    mov byte [edi], '|'
    inc edi
    movzx eax, word [ebx + PDB_MIN_W]
    call pkg_append_dec
    mov byte [edi], '|'
    inc edi
    movzx eax, word [ebx + PDB_MIN_H]
    call pkg_append_dec
    mov byte [edi], '|'
    inc edi
    movzx eax, word [ebx + PDB_DEF_W]
    call pkg_append_dec
    mov byte [edi], '|'
    inc edi
    movzx eax, word [ebx + PDB_DEF_H]
    call pkg_append_dec
    mov byte [edi], '|'
    inc edi
    mov eax, [ebx + PDB_HPK_SZ]
    call pkg_append_dec
    mov byte [edi], '|'
    inc edi
    lea esi, [ebx + PDB_VER]
    call sys_append_bounded
    mov byte [edi], '|'
    inc edi
    lea esi, [ebx + PDB_TITLE]
    call sys_append_bounded
    mov byte [edi], 10
    inc edi
.nx:
    inc ecx
    jmp .l
.write:
    mov byte [edi], 0
    mov ecx, edi
    sub ecx, PKG_DL_RAW
    mov esi, str_fn_hpkg_db
    mov edx, PKG_DL_RAW
    mov bl, 3
    call fs_write_file
.done:
    popad
    ret

pkg_append_dec:
    push eax
    push ebx
    push edx
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    pop edx
    pop ebx
    pop eax
    ret

pkg_load_db:
    pushad
    mov edi, PKG_DB_BUF
    xor eax, eax
    mov ecx, (PKG_DB_MAX * PKG_DB_SZ) / 4
    rep stosd
    mov dword [pkg_db_cnt], 0

    mov esi, str_fn_hpkg_db
    mov edi, PKG_DL_RAW
    mov ecx, 8191
    call fs_read_file
    jnc .done
    mov byte [PKG_DL_RAW + eax], 0

    mov esi, PKG_DL_RAW
.l:
    cmp byte [esi], 0
    je .done
    cmp byte [esi], 10
    je .sk_eol
    cmp byte [esi], 13
    je .sk_eol
    mov eax, [pkg_db_cnt]
    cmp eax, PKG_DB_MAX
    jae .done
    imul ebx, eax, PKG_DB_SZ
    add ebx, PKG_DB_BUF

    lea edi, [ebx + PDB_NAME]
    mov ecx, 23
    call pkg_parse_repo.copy_field
    jnc .bad_l
    mov edi, PKW_LINE
    mov ecx, 15
    call pkg_parse_repo.copy_field
    jnc .bad_l
    push esi
    mov esi, PKW_LINE
    call pkg_parse_dec
    mov [ebx + PDB_FLAGS], al
    pop esi
    mov edi, PKW_LINE
    mov ecx, 15
    call pkg_parse_repo.copy_field
    jnc .bad_l
    push esi
    mov esi, PKW_LINE
    call pkg_parse_dec
    mov [ebx + PDB_MIN_W], ax
    pop esi
    mov edi, PKW_LINE
    mov ecx, 15
    call pkg_parse_repo.copy_field
    jnc .bad_l
    push esi
    mov esi, PKW_LINE
    call pkg_parse_dec
    mov [ebx + PDB_MIN_H], ax
    pop esi
    mov edi, PKW_LINE
    mov ecx, 15
    call pkg_parse_repo.copy_field
    jnc .bad_l
    push esi
    mov esi, PKW_LINE
    call pkg_parse_dec
    mov [ebx + PDB_DEF_W], ax
    pop esi
    mov edi, PKW_LINE
    mov ecx, 15
    call pkg_parse_repo.copy_field
    jnc .bad_l
    push esi
    mov esi, PKW_LINE
    call pkg_parse_dec
    mov [ebx + PDB_DEF_H], ax
    pop esi
    mov edi, PKW_LINE
    mov ecx, 15
    call pkg_parse_repo.copy_field
    jnc .bad_l
    push esi
    mov esi, PKW_LINE
    call pkg_parse_dec
    mov [ebx + PDB_HPK_SZ], eax
    pop esi
    lea edi, [ebx + PDB_VER]
    mov ecx, 11
    call pkg_parse_repo.copy_field
    jnc .bad_l
    lea edi, [ebx + PDB_TITLE]
    mov ecx, 31
    call pkg_parse_repo.copy_field
    ; Verify backing .hpk exists on HackFS
    push esi
    lea esi, [ebx + PDB_NAME]
    call pkg_build_hpk_fname
    mov esi, PKW_FN
    call fs_find_file
    pop esi
    jnc .next_l
    mov byte [ebx + PDB_USED], 1
    inc dword [pkg_db_cnt]
    jmp .next_l
.bad_l:
    lodsb
    test al, al
    jz .done
    cmp al, 10
    jne .bad_l
    jmp .l
.next_l:
    cmp byte [esi], 0
    je .done
    lodsb
    cmp al, 10
    jne .next_l
    jmp .l
.sk_eol:
    inc esi
    jmp .l
.done:
    popad
    ret

; Rebuild Start -> Packages submenu items in PKM_ITEMS
pkg_rebuild_menu:
    pushad
    mov edi, PKM_ITEMS
    xor ecx, ecx                        ; db index
    xor edx, edx                        ; emitted count
.l:
    cmp ecx, PKG_DB_MAX
    jae .finish
    imul esi, ecx, PKG_DB_SZ
    add esi, PKG_DB_BUF
    cmp byte [esi + PDB_USED], 1
    jne .nx
    test byte [esi + PDB_FLAGS], HPK_F_GUI
    jz .nx
    lea eax, [esi + PDB_TITLE]
    cmp byte [eax], 0
    jne .t_ok
    lea eax, [esi + PDB_NAME]
.t_ok:
    mov [edi + 0], eax
    mov dword [edi + 4], 19             ; mini icon 19 (package crate)
    lea eax, [ecx + ACT_OPEN_PKG_BASE]
    mov [edi + 8], eax
    add edi, 12
    inc edx
.nx:
    inc ecx
    jmp .l
.finish:
    test edx, edx
    jnz .term
    mov dword [edi + 0], str_pkg_none
    mov dword [edi + 4], -1
    mov dword [edi + 8], ACT_NONE
    add edi, 12
.term:
    mov dword [edi + 0], 0
    mov dword [edi + 4], 0
    mov dword [edi + 8], 0
    popad
    ret

; ============================================================================
; Package Install / Remove
;   pkg_install_from_mem: ESI = hpk_buf, ECX = hpk_len, EDX = exp_hpk_sha256 or 0
;   Output: CF=1 on success, EAX = db_idx; CF=0, [pkg_err_ptr] = error msg
; ============================================================================
pkg_install_from_mem:
    pushad
    mov [pi_buf], esi
    mov [pi_len], ecx
    mov [pi_exp_sha], edx
    mov dword [pi_dec_ptr], 0
    mov dword [pi_dec_sz], 0

    cmp byte [fs_mounted], 1
    jne .e_nofs
    cmp ecx, HPK_HDR_SZ + 16
    jb .e_badhdr
    cmp dword [esi + HPK_OFF_MAGIC], "HPK1"
    jne .e_badhdr
    cmp word [esi + HPK_OFF_VER], 1
    jne .e_badhdr
    cmp word [esi + HPK_OFF_ABI], 2
    ja .e_abi

    mov eax, [esi + HPK_OFF_RAW_SZ]
    mov ebx, [esi + HPK_OFF_COMP_SZ]
    test eax, eax
    jz .e_badhdr
    cmp eax, PKG_DEC_DYN_SZ             ; max 8 MB uncompressed payload
    ja .e_badhdr
    lea edx, [ebx + HPK_HDR_SZ]
    cmp edx, ecx
    ja .e_badhdr

    ; Optional SHA-256 check over full .hpk file (from repo.txt)
    mov edx, [pi_exp_sha]
    test edx, edx
    jz .chk_payload
    push esi
    mov edi, PKW_SHA_CALC
    call sha256_hash
    pop esi
    mov esi, PKW_SHA_CALC
    mov edi, [pi_exp_sha]
    call pkg_mem_eq32
    jnc .e_sha

.chk_payload:
    ; Verify internal uncompressed payload SHA-256 (dynamic KVMM buf if HLZ4)
    mov esi, [pi_buf]
    mov eax, [esi + HPK_OFF_RAW_SZ]
    mov ebx, [esi + HPK_OFF_COMP_SZ]
    test dword [esi + HPK_OFF_FLAGS], HPK_F_HLZ4
    jz .pay_raw
    call pkg_dec_alloc
    jnc .e_lz4
    mov [pi_dec_ptr], eax
    mov [pi_dec_sz], edx
    mov esi, [pi_buf]
    mov ebx, [esi + HPK_OFF_COMP_SZ]
    lea esi, [esi + HPK_HDR_SZ]
    mov ecx, ebx
    mov edi, [pi_dec_ptr]
    mov edx, [pi_dec_sz]
    call pkg_lz4_decompress
    jnc .e_lz4
    mov esi, [pi_buf]
    cmp eax, [esi + HPK_OFF_RAW_SZ]
    jne .e_lz4
    mov esi, [pi_dec_ptr]
    mov ecx, eax
    jmp .do_psha
.pay_raw:
    add esi, HPK_HDR_SZ
    mov ecx, eax
.do_psha:
    mov edi, PKW_SHA_CALC
    call sha256_hash
    ; Free temporary decompress buffer immediately after hashing
    mov eax, [pi_dec_ptr]
    mov ecx, [pi_dec_sz]
    call pkg_dec_free
    mov dword [pi_dec_ptr], 0
    mov dword [pi_dec_sz], 0
    mov esi, PKW_SHA_CALC
    mov edi, [pi_buf]
    add edi, HPK_OFF_SHA256
    call pkg_mem_eq32
    jnc .e_psha

    ; Build HackFS filename pkg_<name>.hpk & write
    mov esi, [pi_buf]
    add esi, HPK_OFF_NAME
    cmp byte [esi], 0
    je .e_badhdr
    call pkg_build_hpk_fname
    mov esi, PKW_FN
    mov edx, [pi_buf]
    mov ecx, [pi_len]
    mov bl, 1
    call fs_write_file
    jnc .e_write

    ; Insert or update entry in PKG_DB_BUF
    mov esi, [pi_buf]
    add esi, HPK_OFF_NAME
    call pkg_find_db
    jc .got_db
    ; Allocate free slot
    xor ecx, ecx
.fdb:
    cmp ecx, PKG_DB_MAX
    jae .e_dbfull
    imul edi, ecx, PKG_DB_SZ
    add edi, PKG_DB_BUF
    cmp byte [edi + PDB_USED], 0
    je .new_db
    inc ecx
    jmp .fdb
.new_db:
    mov eax, ecx
    inc dword [pkg_db_cnt]
.got_db:
    mov [pi_db_idx], eax
    mov esi, [pi_buf]
    mov byte [edi + PDB_USED], 1
    mov eax, [esi + HPK_OFF_FLAGS]
    mov [edi + PDB_FLAGS], al
    mov ax, [esi + HPK_OFF_MIN_W]
    mov [edi + PDB_MIN_W], ax
    mov ax, [esi + HPK_OFF_MIN_H]
    mov [edi + PDB_MIN_H], ax
    mov ax, [esi + HPK_OFF_DEF_W]
    mov [edi + PDB_DEF_W], ax
    mov ax, [esi + HPK_OFF_DEF_H]
    mov [edi + PDB_DEF_H], ax
    mov eax, [pi_len]
    mov [edi + PDB_HPK_SZ], eax

    push edi
    push esi
    add esi, HPK_OFF_NAME
    add edi, PDB_NAME
    mov ecx, 23
    call sys_copy_bounded
    pop esi
    pop edi

    push edi
    push esi
    add esi, HPK_OFF_TITLE
    add edi, PDB_TITLE
    mov ecx, 31
    call sys_copy_bounded
    pop esi
    pop edi

    push edi
    push esi
    add esi, HPK_OFF_VERSION
    add edi, PDB_VER
    mov ecx, 11
    call sys_copy_bounded
    pop esi
    pop edi

    push edi
    push esi
    add esi, HPK_OFF_SHA256
    add edi, PDB_SHA256
    mov ecx, 8
    rep movsd
    pop esi
    pop edi

    call pkg_save_db
    call pkg_rebuild_menu

    mov eax, [pi_db_idx]
    mov [esp + 28], eax
    popad
    stc
    ret

.e_nofs:   mov dword [pkg_err_ptr], str_pe_nofs
           jmp .fail
.e_badhdr: mov dword [pkg_err_ptr], str_pe_badhdr
           jmp .fail
.e_abi:    mov dword [pkg_err_ptr], str_pe_abi
           jmp .fail
.e_sha:    mov dword [pkg_err_ptr], str_pe_sha
           jmp .fail
.e_psha:   mov dword [pkg_err_ptr], str_pe_psha
           jmp .fail
.e_lz4:    mov dword [pkg_err_ptr], str_pe_lz4
           jmp .fail
.e_write:  mov dword [pkg_err_ptr], str_pe_write
           jmp .fail
.e_dbfull: mov dword [pkg_err_ptr], str_pe_dbfull
.fail:
    mov eax, [pi_dec_ptr]
    mov ecx, [pi_dec_sz]
    call pkg_dec_free
    mov dword [pi_dec_ptr], 0
    mov dword [pi_dec_sz], 0
    popad
    clc
    ret

; pkg_remove_by_name: ESI = name -> CF=1 on success
pkg_remove_by_name:
    pushad
    call pkg_find_db
    jnc .fail
    mov ebx, eax                        ; db_idx

    ; Close if currently running in any GUI slot
    xor ecx, ecx
.cl_l:
    cmp ecx, APP_SLOT_CNT
    jae .cl_d
    imul esi, ecx, PKM_SLOT_SZ
    add esi, PKM_SLOTS
    cmp byte [esi + PSL_ACTIVE], 1
    jne .cl_n
    cmp [esi + PSL_DB_IDX], ebx
    jne .cl_n
    push ecx
    lea edx, [ecx + WIN_PKG_0]
    call gui_close_window
    pop ecx
.cl_n:
    inc ecx
    jmp .cl_l
.cl_d:
    ; Delete backing .hpk file
    lea esi, [edi + PDB_NAME]
    call pkg_build_hpk_fname
    mov esi, PKW_FN
    call fs_delete_file

    ; Clear DB slot
    xor eax, eax
    mov ecx, PKG_DB_SZ / 4
    rep stosd
    cmp dword [pkg_db_cnt], 0
    je .sv
    dec dword [pkg_db_cnt]
.sv:
    call pkg_save_db
    call pkg_rebuild_menu
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ============================================================================
; Load & Execute Helpers (GUI Slots + CLI Runner)
; ============================================================================
; Loads DB entry EAX from HackFS -> verifies/decompresses -> loads into EDI (slot_base)
; Returns CF=1, EAX = entry_addr
pkg_load_db_to_slot:
    pushad
    mov [pl_db_idx], eax
    mov [pl_slot_base], edi
    mov dword [pl_dec_ptr], 0
    mov dword [pl_dec_sz], 0
    imul ebx, eax, PKG_DB_SZ
    add ebx, PKG_DB_BUF
    cmp byte [ebx + PDB_USED], 1
    jne .fail

    call pkg_dl_alloc_body
    lea esi, [ebx + PDB_NAME]
    call pkg_build_hpk_fname
    mov esi, PKW_FN
    mov edi, [pkg_dl_body_ptr]
    mov ecx, [pkg_dl_cap]
    call fs_read_large
    jnc .fail
    mov ecx, eax                        ; hpk_len
    mov esi, [pkg_dl_body_ptr]
    cmp dword [esi + HPK_OFF_MAGIC], "HPK1"
    jne .fail
    cmp word [esi + HPK_OFF_ABI], 2
    ja .fail
    mov eax, [esi + HPK_OFF_RAW_SZ]
    cmp eax, PKG_DEC_DYN_SZ
    ja .fail
    mov ebx, [esi + HPK_OFF_COMP_SZ]
    test dword [esi + HPK_OFF_FLAGS], HPK_F_HLZ4
    jz .raw_pay
    call pkg_dec_alloc
    jnc .fail
    ; If fallback returned PKG_CLI_SLOT while loading into PKG_CLI_SLOT, use PKG_DL_RAW
    cmp eax, PKG_CLI_SLOT
    jne .dec_ok
    cmp dword [pl_slot_base], PKG_CLI_SLOT
    jne .dec_ok
    mov eax, PKG_DL_RAW
    mov edx, PKG_DL_RAW_MAX
.dec_ok:
    mov [pl_dec_ptr], eax
    mov [pl_dec_sz], edx
    mov [pl_pay_ptr], eax
    mov edi, eax
    mov esi, [pkg_dl_body_ptr]
    mov ebx, [esi + HPK_OFF_COMP_SZ]
    add esi, HPK_HDR_SZ
    mov ecx, ebx
    call pkg_lz4_decompress
    jnc .fail
    mov [pl_pay_len], eax
    jmp .dispatch_fmt
.raw_pay:
    lea eax, [esi + HPK_HDR_SZ]
    mov [pl_pay_ptr], eax
    mov eax, [esi + HPK_OFF_RAW_SZ]
    mov [pl_pay_len], eax

.dispatch_fmt:
    mov esi, [pl_pay_ptr]
    mov ecx, [pl_pay_len]
    mov edi, [pl_slot_base]
    mov edx, APP_SLOT_SZ
    cmp dword [esi + 0], 0x464C457F     ; ELF32
    jne .try_hxa
    call pkg_load_elf32
    jnc .fail
    jmp .ok
.try_hxa:
    call pkg_load_hxa1
    jnc .fail
.ok:
    mov [esp + 28], eax
    mov eax, [pl_dec_ptr]
    mov ecx, [pl_dec_sz]
    call pkg_dec_free
    mov dword [pl_dec_ptr], 0
    mov dword [pl_dec_sz], 0
    call pkg_dl_free_bufs
    popad
    stc
    ret
.fail:
    mov eax, [pl_dec_ptr]
    mov ecx, [pl_dec_sz]
    call pkg_dec_free
    mov dword [pl_dec_ptr], 0
    mov dword [pl_dec_sz], 0
    call pkg_dl_free_bufs
    popad
    clc
    ret

; ============================================================================
; Ring-3 Image Loader & Fault Reporting Helpers (v0.19)
; ============================================================================
; pkg_report_r3_fault: ESI = pkg name -> prints red fault banner to Terminal
pkg_report_r3_fault:
    pushad
    mov edi, PKW_LINE
    push esi
    mov esi, str_r3_flt_pre
    call copy_z_adv
    pop esi
    call copy_z_adv
    mov esi, str_r3_flt_vec
    call copy_z_adv
    mov eax, [r3_fault_vec]
    call pkg_hex32_out
    mov esi, str_r3_flt_eip
    call copy_z_adv
    mov eax, [r3_fault_eip]
    call pkg_hex32_out
    mov esi, str_r3_flt_cr2
    call copy_z_adv
    mov eax, [r3_fault_cr2]
    call pkg_hex32_out
    mov byte [edi], 0
    mov esi, PKW_LINE
    mov al, 4
    call term_print
    popad
    ret

pkg_hex32_out:
    push ecx
    push eax
    mov ecx, 8
.h_l:
    rol eax, 4
    push eax
    and eax, 0x0F
    mov al, [pkg_hexc + eax]
    mov [edi], al
    inc edi
    pop eax
    dec ecx
    jnz .h_l
    pop eax
    pop ecx
    ret

pkg_hexc:       db "0123456789ABCDEF"
str_r3_flt_pre: db "[RING3 FAULT] ", 0
str_r3_flt_vec: db " killed VEC=", 0
str_r3_flt_eip: db " EIP=", 0
str_r3_flt_cr2: db " CR2=", 0

; pkg_load_db_to_ring3: EAX = db_idx, EBX = ProcCtx*
;   Creates fresh Page Directory, maps exact PMM pages for ELF32/HXA1 at
;   USER_VIRT_BASE (0x40000000) + 64 KB stack at USER_STACK_INIT, relocates
;   image straight into USER_VIRT_BASE.
;   Output: CF=1, EAX = entry_va; CF=0 on error
pkg_load_db_to_ring3:
    pushad
    mov [plr_db_idx], eax
    mov [plr_proc], ebx
    mov dword [plr_dec_ptr], 0
    mov dword [plr_dec_sz], 0
    imul edx, eax, PKG_DB_SZ
    add edx, PKG_DB_BUF
    cmp byte [edx + PDB_USED], 1
    jne .fail

    ; 1. Read & decompress .hpk into dynamic KVMM staging
    mov byte [plr_stage], '1'
    call pkg_dl_alloc_body
    lea esi, [edx + PDB_NAME]
    call pkg_build_hpk_fname
    mov esi, PKW_FN
    mov edi, [pkg_dl_body_ptr]
    mov ecx, [pkg_dl_cap]
    call fs_read_large
    jnc .fail
    mov byte [plr_stage], '2'
    mov esi, [pkg_dl_body_ptr]
    cmp dword [esi + HPK_OFF_MAGIC], "HPK1"
    jne .fail
    cmp word [esi + HPK_OFF_ABI], 2
    ja .fail
    mov eax, [esi + HPK_OFF_RAW_SZ]
    cmp eax, PKG_DEC_DYN_SZ
    ja .fail
    mov ebx, [esi + HPK_OFF_COMP_SZ]
    test dword [esi + HPK_OFF_FLAGS], HPK_F_HLZ4
    jz .raw_p
    mov byte [plr_stage], '3'
    call pkg_dec_alloc
    jnc .fail
    mov [plr_dec_ptr], eax
    mov [plr_dec_sz], edx
    mov [plr_pay_ptr], eax
    mov edi, eax
    mov esi, [pkg_dl_body_ptr]
    mov ebx, [esi + HPK_OFF_COMP_SZ]
    lea esi, [esi + HPK_HDR_SZ]
    mov ecx, ebx
    call pkg_lz4_decompress
    jnc .fail
    mov [plr_pay_len], eax
    jmp .span
.raw_p:
    lea eax, [esi + HPK_HDR_SZ]
    mov [plr_pay_ptr], eax
    mov eax, [esi + HPK_OFF_RAW_SZ]
    mov [plr_pay_len], eax

.span:
    ; 2. Compute image byte span to map at USER_VIRT_BASE
    mov esi, [plr_pay_ptr]
    cmp dword [esi + 0], 0x464C457F     ; ELF32?
    jne .span_hxa
    ; ELF32: scan PT_LOAD for max(vaddr+memsz) - min(vaddr)
    mov eax, [esi + 28]                 ; e_phoff
    movzx edx, word [esi + 42]          ; e_phentsize
    movzx ecx, word [esi + 44]          ; e_phnum
    test ecx, ecx
    jz .fail
    add esi, eax
    mov dword [plr_min_va], 0xFFFFFFFF
    mov dword [plr_max_va], 0
.sp_l:
    cmp dword [esi + 0], 1              ; PT_LOAD
    jne .sp_nx
    mov eax, [esi + 8]                  ; p_vaddr
    cmp eax, [plr_min_va]
    jae .sp_mn
    mov [plr_min_va], eax
.sp_mn:
    add eax, [esi + 20]                 ; p_vaddr + p_memsz
    cmp eax, [plr_max_va]
    jbe .sp_nx
    mov [plr_max_va], eax
.sp_nx:
    add esi, edx
    dec ecx
    jnz .sp_l
    mov eax, [plr_max_va]
    sub eax, [plr_min_va]
    jmp .span_ok
.span_hxa:
    ; HXA1 header: +8 = code_data_sz, +12 = bss_sz
    mov eax, [esi + 8]
    add eax, [esi + 12]
    add eax, 4096
.span_ok:
    cmp eax, 0x01000000                 ; max 16 MB image (0x40000000..0x40FFFFFF)
    ja .fail
    add eax, 4095
    shr eax, 12                         ; page count
    test eax, eax
    jz .fail
    mov [plr_img_pages], eax

    ; 3. Create fresh user Page Directory
    mov byte [plr_stage], '4'
    call vmm_create_user_pd
    jnc .fail
    mov ebx, [plr_proc]
    mov [ebx + PC_PD_PHYS], eax
    mov byte [ebx + PC_ACTIVE], 1
    mov byte [ebx + PC_IS_RING3], 1
    mov byte [ebx + PC_FAULTED], 0
    mov byte [ebx + PC_CLOSE_PEND], 0
    mov dword [ebx + PC_HEAP_HEAD], 0
    mov dword [ebx + PC_HEAP_BASE], USER_HEAP_BASE
    mov dword [ebx + PC_HEAP_BRK], USER_HEAP_BASE
    mov dword [ebx + PC_STACK_LOW], USER_STACK_INIT

    ; 4. Map image pages at USER_VIRT_BASE (P | RW | US = 0x007)
    mov byte [plr_stage], '5'
    mov ecx, [plr_img_pages]
    mov edx, USER_VIRT_BASE
.mi_l:
    push ecx
    push edx
    call pmm_alloc_page
    pop edx
    pop ecx
    jnc .fail_pd
    mov esi, eax
    mov eax, [ebx + PC_PD_PHYS]
    push ecx
    push edx
    mov ecx, (PTE_P | PTE_RW | PTE_US)
    call vmm_map_user_page
    pop edx
    pop ecx
    jnc .fail_pd
    add edx, 4096
    dec ecx
    jnz .mi_l

    ; 5. Map initial 128 KB stack (32 pages: USER_STACK_INIT..USER_STACK_TOP)
    mov ecx, 32
    mov edx, USER_STACK_INIT
.ms_l:
    push ecx
    push edx
    call pmm_alloc_page
    pop edx
    pop ecx
    jnc .fail_pd
    mov esi, eax
    mov eax, [ebx + PC_PD_PHYS]
    push ecx
    push edx
    mov ecx, (PTE_P | PTE_RW | PTE_US)
    call vmm_map_user_page
    pop edx
    pop ecx
    jnc .fail_pd
    add edx, 4096
    dec ecx
    jnz .ms_l

    ; 6. Temporarily load user CR3 & relocate image directly into USER_VIRT_BASE
    mov byte [plr_stage], '6'
    mov eax, [ebx + PC_PD_PHYS]
    mov cr3, eax

    mov esi, [plr_pay_ptr]
    mov ecx, [plr_pay_len]
    mov edi, USER_VIRT_BASE
    mov edx, 0x01000000
    cmp dword [esi + 0], 0x464C457F
    jne .ld_hxa
    call pkg_load_elf32
    jmp .ld_done
.ld_hxa:
    call pkg_load_hxa1
.ld_done:
    pushfd
    push eax
    mov eax, VMM_KPD_ADDR
    mov cr3, eax
    pop eax
    popfd
    jnc .fail_pd

    mov [esp + 28], eax                 ; return entry_va
    mov eax, [plr_dec_ptr]
    mov ecx, [plr_dec_sz]
    call pkg_dec_free
    mov dword [plr_dec_ptr], 0
    mov dword [plr_dec_sz], 0
    call pkg_dl_free_bufs
    popad
    stc
    ret

.fail_pd:
    mov ebx, [plr_proc]
    mov eax, [ebx + PC_PD_PHYS]
    call vmm_destroy_user_pd
    mov dword [ebx + PC_PD_PHYS], 0
    mov byte [ebx + PC_ACTIVE], 0
.fail:
    mov eax, [plr_dec_ptr]
    mov ecx, [plr_dec_sz]
    call pkg_dec_free
    mov dword [plr_dec_ptr], 0
    mov dword [plr_dec_sz], 0
    call pkg_dl_free_bufs
    mov al, [plr_stage]
    mov [str_plr_err + 12], al
    mov al, [fs_last_err]
    mov [str_plr_err + 16], al
    mov esi, str_plr_err
    mov al, 4
    call term_print
    popad
    xor eax, eax
    clc
    ret

plr_stage:      db '0'
str_plr_err:    db "[R3 LOAD] S=0 E=0 failed", 0

plr_db_idx:     dd 0
plr_proc:       dd 0
plr_pay_ptr:    dd 0
plr_pay_len:    dd 0
plr_min_va:     dd 0
plr_max_va:     dd 0
plr_img_pages:  dd 0

; pkg_launch_by_db_idx: EAX = db_idx -> launches GUI (Ring 3 or KMOD)
pkg_launch_by_db_idx:
    pushad
    mov ebx, eax
    imul esi, eax, PKG_DB_SZ
    add esi, PKG_DB_BUF
    cmp byte [esi + PDB_USED], 1
    jne .fail
    test byte [esi + PDB_FLAGS], HPK_F_GUI
    jz .fail

    ; Already running? Focus existing window!
    xor ecx, ecx
.chk_run:
    cmp ecx, APP_SLOT_CNT
    jae .alloc_slot
    imul edi, ecx, PKM_SLOT_SZ
    add edi, PKM_SLOTS
    cmp byte [edi + PSL_ACTIVE], 1
    jne .cr_nx
    cmp [edi + PSL_DB_IDX], ebx
    jne .cr_nx
    lea edi, [ecx + WIN_PKG_0]
    call win_restore_and_focus
    popad
    stc
    ret
.cr_nx:
    inc ecx
    jmp .chk_run

.alloc_slot:
    xor ecx, ecx
.fs_l:
    cmp ecx, APP_SLOT_CNT
    jae .fail
    imul edi, ecx, PKM_SLOT_SZ
    add edi, PKM_SLOTS
    cmp byte [edi + PSL_ACTIVE], 0
    je .got_slot
    inc ecx
    jmp .fs_l

.got_slot:
    mov [plg_slot_id], ecx
    mov [plg_slot_ptr], edi
    mov [plg_db_idx], ebx
    mov [plg_db_ptr], esi

    ; Zero callbacks in slot struct
    xor eax, eax
    mov [edi + PSL_ON_DRAW], eax
    mov [edi + PSL_ON_KEY], eax
    mov [edi + PSL_ON_CLICK], eax
    mov [edi + PSL_ON_WHEEL], eax
    mov [edi + PSL_ON_POLL], eax
    mov [edi + PSL_ON_CLOSE], eax

    ; Load package binary: Ring-0 KMOD vs isolated Ring-3 Page Directory
    mov ecx, [plg_slot_id]
    imul edx, ecx, PROC_SZ
    add edx, PROC_TABLE_BASE
    mov [plg_proc_ptr], edx

    mov esi, [plg_db_ptr]
    test byte [esi + PDB_FLAGS], HPK_F_KMOD
    jnz .load_kmod
    cmp byte [r3_ready], 1
    jne .load_kmod

    ; --- Ring-3 GUI Package Launch ---
    mov eax, [plg_db_idx]
    mov ebx, [plg_proc_ptr]
    call pkg_load_db_to_ring3
    jnc .fail_msg
    mov [plg_entry], eax

    ; Copy initial title
    mov esi, [plg_db_ptr]
    add esi, PDB_TITLE
    mov edi, [plg_slot_ptr]
    add edi, PSL_TITLE
    mov ecx, 39
    call sys_copy_bounded

    ; Zero HackAppVTable (24 B) on user stack at USER_STACK_TOP - 256
    mov ebx, [plg_proc_ptr]
    mov eax, [ebx + PC_PD_PHYS]
    mov cr3, eax
    mov edi, USER_STACK_TOP - 256
    xor eax, eax
    mov ecx, 6
    rep stosd
    mov eax, VMM_KPD_ADDR
    mov cr3, eax

    ; Invoke app_init(USER_ABI_ADDR, USER_STACK_TOP - 256, slot_id) in Ring 3
    mov dword [plg_r3_args + 0], USER_ABI_ADDR
    mov dword [plg_r3_args + 4], USER_STACK_TOP - 256
    mov eax, [plg_slot_id]
    mov [plg_r3_args + 8], eax
    mov eax, [plg_proc_ptr]
    mov ebx, [plg_entry]
    mov ecx, 3
    mov esi, plg_r3_args
    call ring3_call
    jnc .r3_init_fault
    test eax, eax
    jnz .r3_init_fail

    ; Read HackAppVTable back from user stack into PKM_SLOTS[slot]
    mov ebx, [plg_proc_ptr]
    mov eax, [ebx + PC_PD_PHYS]
    mov cr3, eax
    mov esi, USER_STACK_TOP - 256
    mov edi, [plg_slot_ptr]
    add edi, PSL_ON_DRAW
    mov ecx, 6
    rep movsd
    mov eax, VMM_KPD_ADDR
    mov cr3, eax

    mov edi, [plg_slot_ptr]
    cmp dword [edi + PSL_ON_DRAW], 0
    je .r3_init_fail
    jmp .slot_ready

.r3_init_fault:
    mov esi, [plg_db_ptr]
    add esi, PDB_NAME
    call pkg_report_r3_fault
.r3_init_fail:
    mov ebx, [plg_proc_ptr]
    mov eax, [ebx + PC_PD_PHYS]
    call vmm_destroy_user_pd
    mov dword [ebx + PC_PD_PHYS], 0
    mov byte [ebx + PC_ACTIVE], 0
    jmp .fail_msg

.load_kmod:
    mov eax, [plg_proc_ptr]
    mov byte [eax + PC_ACTIVE], 1
    mov byte [eax + PC_IS_RING3], 0
    mov dword [eax + PC_PD_PHYS], 0

    ; Load package binary into slot's 2 MB physical arena (Ring-0 KMOD)
    mov eax, [plg_db_idx]
    mov edi, [edi + PSL_BASE]
    call pkg_load_db_to_slot
    jnc .fail_msg
    mov [plg_entry], eax

    ; Copy initial title
    mov esi, [plg_db_ptr]
    add esi, PDB_TITLE
    mov edi, [plg_slot_ptr]
    add edi, PSL_TITLE
    mov ecx, 39
    call sys_copy_bounded

    ; Call cdecl app_init(const HackABI* os, HackAppVTable* vt, u32 slot_id)
    mov eax, [plg_slot_ptr]
    lea edx, [eax + PSL_ON_DRAW]
    push dword [plg_slot_id]
    push edx
    push hack_abi_table
    call [plg_entry]
    add esp, 12
    test eax, eax
    jnz .fail_msg
    mov edi, [plg_slot_ptr]
    cmp dword [edi + PSL_ON_DRAW], 0
    je .fail_msg

.slot_ready:

    ; Mark slot active
    mov byte [edi + PSL_ACTIVE], 1
    mov eax, [plg_db_idx]
    mov [edi + PSL_DB_IDX], eax

    ; Configure win_table[WIN_PKG_0 + slot_id] geometry (side-by-side for slots 0 & 1)
    mov ecx, [plg_slot_id]
    lea eax, [ecx + WIN_PKG_0]
    imul esi, eax, WIN_STRUCT_SZ
    add esi, win_table

    mov edi, [plg_db_ptr]
    movzx edx, word [edi + PDB_DEF_W]
    cmp edx, 220
    jae .dw_ok
    mov edx, 400
.dw_ok:
    mov [esi + WF_W], edx
    movzx edx, word [edi + PDB_DEF_H]
    cmp edx, 160
    jae .dh_ok
    mov edx, 300
.dh_ok:
    mov [esi + WF_H], edx
    mov byte [esi + WF_MAXED], 0

    ; x = 60 + (slot & 1) * 400 + (slot >> 1) * 40 (clamped to screen_w)
    mov edx, ecx
    and edx, 1
    imul edx, 400
    add edx, 60
    mov ebx, ecx
    shr ebx, 1
    imul ebx, 40
    add edx, ebx
    mov ebx, edx
    add ebx, [esi + WF_W]
    cmp ebx, [screen_w]
    jle .px_ok
    mov edx, [screen_w]
    sub edx, [esi + WF_W]
    jns .px_ok
    xor edx, edx
.px_ok:
    mov [esi + WF_X], edx
    ; y = 56 + (slot >> 1) * 40
    mov edx, ecx
    shr edx, 1
    imul edx, 40
    add edx, 56
    mov [esi + WF_Y], edx

    ; Update app_descs min_w/min_h
    imul esi, eax, AD_SZ
    add esi, app_descs
    movzx edx, word [edi + PDB_MIN_W]
    cmp edx, 200
    jae .mw_ok
    mov edx, 240
.mw_ok:
    mov [esi + AD_MIN_W], edx
    movzx edx, word [edi + PDB_MIN_H]
    cmp edx, 140
    jae .mh_ok
    mov edx, 180
.mh_ok:
    mov [esi + AD_MIN_H], edx

    mov edi, eax
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret
.fail_msg:
    mov esi, str_hp_e_launch
    mov al, 4
    call term_print
.fail:
    popad
    clc
    ret

str_hp_e_launch: db "Error: package launch failed.", 0

; pkg_run_cli: EAX = db_idx, ESI = arg string
pkg_run_cli:
    pushad
    mov ebx, eax
    mov [prc_db_save], eax
    mov [prc_arg_ptr], esi
    imul edi, eax, PKG_DB_SZ
    add edi, PKG_DB_BUF
    cmp byte [edi + PDB_USED], 1
    jne .fail
    mov byte [pkg_cli_busy], 1

    ; Build argv[0] = name, argv[1..] = whitespace-split args
    lea eax, [edi + PDB_NAME]
    mov [PKW_ARGV + 0], eax
    mov dword [prc_argc], 1

    mov esi, [prc_arg_ptr]
    mov edi, PKW_ARGS
    mov ecx, 126
    call sys_copy_bounded
    mov esi, PKW_ARGS
.tok_l:
    cmp byte [esi], ' '
    jne .tok_chk
    inc esi
    jmp .tok_l
.tok_chk:
    cmp byte [esi], 0
    je .tok_done
    mov ecx, [prc_argc]
    cmp ecx, 16
    jae .tok_done
    mov [PKW_ARGV + ecx*4], esi
    inc dword [prc_argc]
.tok_end:
    mov al, [esi]
    test al, al
    jz .tok_done
    cmp al, ' '
    je .tok_nul
    inc esi
    jmp .tok_end
.tok_nul:
    mov byte [esi], 0
    inc esi
    jmp .tok_l
.tok_done:

    ; Check if package is Ring-0 KMOD or Ring-3 isolated CLI
    imul edi, ebx, PKG_DB_SZ
    add edi, PKG_DB_BUF
    test byte [edi + PDB_FLAGS], HPK_F_KMOD
    jnz .cli_kmod
    cmp byte [r3_ready], 1
    jne .cli_kmod

    ; --- Ring-3 CLI Execution ---
    mov ebp, PROC_TABLE_BASE + (APP_SLOT_CNT * PROC_SZ)
    mov eax, ebx
    mov ebx, ebp
    call pkg_load_db_to_ring3
    jnc .fail_clr
    mov [prc_entry], eax

    ; Copy argv strings + pointer array to user stack at USER_STACK_TOP - 512
    mov eax, [ebp + PC_PD_PHYS]
    mov cr3, eax
    mov edi, USER_STACK_TOP - 448       ; string area
    mov edx, USER_STACK_TOP - 512       ; argv[] pointer array (max 16 ptrs)
    xor ecx, ecx
.r3_av:
    cmp ecx, [prc_argc]
    jae .r3_av_d
    mov [edx + ecx*4], edi              ; user VA of argv[ecx]
    mov esi, [PKW_ARGV + ecx*4]
.r3_ac:
    lodsb
    stosb
    test al, al
    jnz .r3_ac
    inc ecx
    jmp .r3_av
.r3_av_d:
    mov eax, VMM_KPD_ADDR
    mov cr3, eax

    mov dword [prc_r3_args + 0], USER_ABI_ADDR
    mov eax, [prc_argc]
    mov [prc_r3_args + 4], eax
    mov dword [prc_r3_args + 8], USER_STACK_TOP - 512
    mov eax, ebp
    mov ebx, [prc_entry]
    mov ecx, 3
    mov esi, prc_r3_args
    call ring3_call
    jc .r3_cli_ok
    ; Report Ring-3 fault!
    imul esi, [prc_db_save], PKG_DB_SZ
    add esi, PKG_DB_BUF + PDB_NAME
    call pkg_report_r3_fault
.r3_cli_ok:
    mov eax, [ebp + PC_PD_PHYS]
    call vmm_destroy_user_pd
    mov dword [ebp + PC_PD_PHYS], 0
    mov byte [ebp + PC_ACTIVE], 0
    mov byte [pkg_cli_busy], 0
    popad
    stc
    ret

.cli_kmod:
    mov eax, [prc_db_save]
    mov edi, PKG_CLI_SLOT
    call pkg_load_db_to_slot
    jnc .fail_clr
    ; Call cdecl app_main(const HackABI* os, int argc, char** argv)
    push PKW_ARGV
    push dword [prc_argc]
    push hack_abi_table
    call eax
    add esp, 12
    mov byte [pkg_cli_busy], 0
    popad
    stc
    ret
.fail_clr:
    mov byte [pkg_cli_busy], 0
.fail:
    popad
    clc
    ret

; pkg_try_exec_cmd: ESI = cmd word, EDI = arg string -> CF=1 if handled
pkg_try_exec_cmd:
    pushad
    mov ebx, edi
    push esi
    call pkg_find_db
    jc .found_db
    pop esi
    ; Fallback: try launching bundled /APPS/<cmd>.hpk
    mov edi, psa_cmd_path
    mov dword [edi], "/APP"
    mov word [edi + 4], "S/"
    add edi, 6
    xor ecx, ecx
.sa_cp:
    lodsb
    test al, al
    jz .sa_end
    cmp al, '/'
    je .no
    cmp al, '\'
    je .no
    cmp al, '.'
    je .no
    cmp ecx, 20
    jae .no
    mov [edi], al
    inc edi
    inc ecx
    jmp .sa_cp
.sa_end:
    test ecx, ecx
    jz .no
    mov dword [edi], ".hpk"
    mov byte [edi + 4], 0
    mov esi, psa_cmd_path
    call pkg_launch_sysapp
    jnc .no
    popad
    stc
    ret
.found_db:
    add esp, 4
    test byte [edi + PDB_FLAGS], HPK_F_GUI
    jz .do_cli
    call pkg_launch_by_db_idx
    popad
    stc
    ret
.do_cli:
    mov esi, ebx
    call pkg_run_cli
    popad
    stc
    ret
.no:
    popad
    clc
    ret

; pkg_install_and_launch_fs: ESI = HackFS filename (.hpk) -> CF=1 ok
pkg_install_and_launch_fs:
    pushad
    call pkg_dl_alloc_body
    mov edi, [pkg_dl_body_ptr]
    mov ecx, [pkg_dl_cap]
    call fs_read_large
    jnc .fail
    mov ecx, eax
    mov esi, [pkg_dl_body_ptr]
    xor edx, edx
    call pkg_install_from_mem
    call pkg_dl_free_bufs
    jnc .fail
    imul edi, eax, PKG_DB_SZ
    add edi, PKG_DB_BUF
    test byte [edi + PDB_FLAGS], HPK_F_GUI
    jz .ok
    call pkg_launch_by_db_idx
.ok:
    popad
    stc
    ret
.fail:
    call pkg_dl_free_bufs
    popad
    clc
    ret

; ============================================================================
; Dynamic GUI Slot Trampolines (Slots 0..3)
; ============================================================================
; Called from gui.asm:
;   draw:  tail-jump after pushad -> EAX=cx, EBX=cy, ECX=cw, EDX=ch, exits popad; ret!
;   key:   AL = char
;   click: EAX = rx, EBX = ry
;   wheel: EAX = delta
;   close: no args
pkg_slot_draw_common:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx
    imul esi, edi, PKM_SLOT_SZ
    add esi, PKM_SLOTS
    cmp byte [esi + PSL_ACTIVE], 1
    jne .d
    mov ebp, [esi + PSL_ON_DRAW]
    test ebp, ebp
    jz .d
    imul ebx, edi, PROC_SZ
    add ebx, PROC_TABLE_BASE
    cmp byte [ebx + PC_IS_RING3], 1
    jne .d_r0
    mov dword [pkg_cb_args + 0], edi
    mov [pkg_cb_args + 4], eax
    mov eax, [cli_y]
    mov [pkg_cb_args + 8], eax
    mov [pkg_cb_args + 12], ecx
    mov [pkg_cb_args + 16], edx
    push edi
    push esi
    push ebx
    mov eax, ebx
    mov ebx, ebp
    mov ecx, 5
    mov esi, pkg_cb_args
    call ring3_call
    pop ebx
    pop esi
    pop edi
    jnc .d_fault
    cmp byte [ebx + PC_CLOSE_PEND], 1
    jne .d
    mov byte [ebx + PC_CLOSE_PEND], 0
    lea edx, [edi + WIN_PKG_0]
    call gui_close_window
    jmp .d
.d_fault:
    call pkg_kill_r3_slot
    jmp .d
.d_r0:
    push edx
    push ecx
    push ebx
    push eax
    push dword [esi + PSL_CTX]
    call ebp
    add esp, 20
.d:
    popad
    ret

; pkg_kill_r3_slot: EDI = slot_id -> logs fault, frees PD, closes window
pkg_kill_r3_slot:
    pushad
    imul esi, edi, PKM_SLOT_SZ
    add esi, PKM_SLOTS
    mov eax, [esi + PSL_DB_IDX]
    imul eax, PKG_DB_SZ
    add eax, PKG_DB_BUF + PDB_NAME
    push esi
    mov esi, eax
    call pkg_report_r3_fault
    pop esi
    imul ebx, edi, PROC_SZ
    add ebx, PROC_TABLE_BASE
    call async_http_cancel_owner
    mov eax, [ebx + PC_PD_PHYS]
    test eax, eax
    jz .no_pd
    call vmm_destroy_user_pd
    mov dword [ebx + PC_PD_PHYS], 0
.no_pd:
    mov byte [ebx + PC_ACTIVE], 0
    mov byte [ebx + PC_IS_RING3], 0
    mov byte [esi + PSL_ACTIVE], 0
    mov dword [esi + PSL_ON_DRAW], 0
    mov dword [esi + PSL_ON_POLL], 0
    mov dword [esi + PSL_ON_CLOSE], 0
    lea edx, [edi + WIN_PKG_0]
    call gui_close_window
    mov byte [gui_full_dirty], 1
    popad
    ret

pkg_slot_draw_0:  mov edi, 0
                  jmp pkg_slot_draw_common
pkg_slot_draw_1:  mov edi, 1
                  jmp pkg_slot_draw_common
pkg_slot_draw_2:  mov edi, 2
                  jmp pkg_slot_draw_common
pkg_slot_draw_3:  mov edi, 3
                  jmp pkg_slot_draw_common
pkg_slot_draw_4:  mov edi, 4
                  jmp pkg_slot_draw_common
pkg_slot_draw_5:  mov edi, 5
                  jmp pkg_slot_draw_common
pkg_slot_draw_6:  mov edi, 6
                  jmp pkg_slot_draw_common
pkg_slot_draw_7:  mov edi, 7
                  jmp pkg_slot_draw_common

pkg_slot_key_common:
    pushad
    movzx eax, al
    movzx edx, byte [kbd_last_mods]
    imul esi, edi, PKM_SLOT_SZ
    add esi, PKM_SLOTS
    cmp byte [esi + PSL_ACTIVE], 1
    jne .d
    mov ebp, [esi + PSL_ON_KEY]
    test ebp, ebp
    jz .d
    imul ebx, edi, PROC_SZ
    add ebx, PROC_TABLE_BASE
    cmp byte [ebx + PC_IS_RING3], 1
    jne .k_r0
    mov [pkg_cb_args + 0], edi
    mov [pkg_cb_args + 4], eax
    mov [pkg_cb_args + 8], edx
    push edi
    push ebx
    mov eax, ebx
    mov ebx, ebp
    mov ecx, 3
    mov esi, pkg_cb_args
    call ring3_call
    pop ebx
    pop edi
    jnc .k_flt
    cmp byte [ebx + PC_CLOSE_PEND], 1
    jne .d
    mov byte [ebx + PC_CLOSE_PEND], 0
    lea edx, [edi + WIN_PKG_0]
    call gui_close_window
    jmp .d
.k_flt:
    call pkg_kill_r3_slot
    jmp .d
.k_r0:
    push edx
    push eax
    push dword [esi + PSL_CTX]
    call ebp
    add esp, 12
.d:
    popad
    ret

pkg_slot_key_0:   push edi
                  mov edi, 0
                  call pkg_slot_key_common
                  pop edi
                  ret
pkg_slot_key_1:   push edi
                  mov edi, 1
                  call pkg_slot_key_common
                  pop edi
                  ret
pkg_slot_key_2:   push edi
                  mov edi, 2
                  call pkg_slot_key_common
                  pop edi
                  ret
pkg_slot_key_3:   push edi
                  mov edi, 3
                  call pkg_slot_key_common
                  pop edi
                  ret
pkg_slot_key_4:   push edi
                  mov edi, 4
                  call pkg_slot_key_common
                  pop edi
                  ret
pkg_slot_key_5:   push edi
                  mov edi, 5
                  call pkg_slot_key_common
                  pop edi
                  ret
pkg_slot_key_6:   push edi
                  mov edi, 6
                  call pkg_slot_key_common
                  pop edi
                  ret
pkg_slot_key_7:   push edi
                  mov edi, 7
                  call pkg_slot_key_common
                  pop edi
                  ret

pkg_slot_click_common:
    pushad
    imul esi, edi, PKM_SLOT_SZ
    add esi, PKM_SLOTS
    cmp byte [esi + PSL_ACTIVE], 1
    jne .d
    mov ebp, [esi + PSL_ON_CLICK]
    test ebp, ebp
    jz .d
    imul ecx, edi, PROC_SZ
    add ecx, PROC_TABLE_BASE
    cmp byte [ecx + PC_IS_RING3], 1
    jne .c_r0
    mov [pkg_cb_args + 0], edi
    mov [pkg_cb_args + 4], eax
    mov [pkg_cb_args + 8], ebx
    mov dword [pkg_cb_args + 12], 1
    push edi
    push ecx
    mov eax, ecx
    mov ebx, ebp
    mov ecx, 4
    mov esi, pkg_cb_args
    call ring3_call
    pop ecx
    pop edi
    jnc .c_flt
    cmp byte [ecx + PC_CLOSE_PEND], 1
    jne .d
    mov byte [ecx + PC_CLOSE_PEND], 0
    lea edx, [edi + WIN_PKG_0]
    call gui_close_window
    jmp .d
.c_flt:
    call pkg_kill_r3_slot
    jmp .d
.c_r0:
    push 1
    push ebx
    push eax
    push dword [esi + PSL_CTX]
    call ebp
    add esp, 16
.d:
    popad
    ret

pkg_slot_click_0: push edi
                  mov edi, 0
                  call pkg_slot_click_common
                  pop edi
                  ret
pkg_slot_click_1: push edi
                  mov edi, 1
                  call pkg_slot_click_common
                  pop edi
                  ret
pkg_slot_click_2: push edi
                  mov edi, 2
                  call pkg_slot_click_common
                  pop edi
                  ret
pkg_slot_click_3: push edi
                  mov edi, 3
                  call pkg_slot_click_common
                  pop edi
                  ret
pkg_slot_click_4: push edi
                  mov edi, 4
                  call pkg_slot_click_common
                  pop edi
                  ret
pkg_slot_click_5: push edi
                  mov edi, 5
                  call pkg_slot_click_common
                  pop edi
                  ret
pkg_slot_click_6: push edi
                  mov edi, 6
                  call pkg_slot_click_common
                  pop edi
                  ret
pkg_slot_click_7: push edi
                  mov edi, 7
                  call pkg_slot_click_common
                  pop edi
                  ret

; Forward arbitrary HackABI v2 pointer flags (EDX = BTN_*) to Ring-3 GUI slot EDI
pkg_slot_ptr_event:
    pushad
    imul esi, edi, PKM_SLOT_SZ
    add esi, PKM_SLOTS
    cmp byte [esi + PSL_ACTIVE], 1
    jne .d
    mov ebp, [esi + PSL_ON_CLICK]
    test ebp, ebp
    jz .d
    imul ecx, edi, PROC_SZ
    add ecx, PROC_TABLE_BASE
    cmp byte [ecx + PC_IS_RING3], 1
    jne .p_r0
    mov [pkg_cb_args + 0], edi
    mov [pkg_cb_args + 4], eax
    mov [pkg_cb_args + 8], ebx
    mov [pkg_cb_args + 12], edx
    push edi
    push ecx
    mov eax, ecx
    mov ebx, ebp
    mov ecx, 4
    mov esi, pkg_cb_args
    call ring3_call
    pop ecx
    pop edi
    jnc .p_flt
    cmp byte [ecx + PC_CLOSE_PEND], 1
    jne .d
    mov byte [ecx + PC_CLOSE_PEND], 0
    lea edx, [edi + WIN_PKG_0]
    call gui_close_window
    jmp .d
.p_flt:
    call pkg_kill_r3_slot
    jmp .d
.p_r0:
    push edx
    push ebx
    push eax
    push dword [esi + PSL_CTX]
    call ebp
    add esp, 16
.d:
    popad
    ret

pkg_slot_wheel_common:
    pushad
    imul esi, edi, PKM_SLOT_SZ
    add esi, PKM_SLOTS
    cmp byte [esi + PSL_ACTIVE], 1
    jne .d
    mov ebp, [esi + PSL_ON_WHEEL]
    test ebp, ebp
    jz .d
    imul ebx, edi, PROC_SZ
    add ebx, PROC_TABLE_BASE
    cmp byte [ebx + PC_IS_RING3], 1
    jne .w_r0
    mov [pkg_cb_args + 0], edi
    mov [pkg_cb_args + 4], eax
    push edi
    push ebx
    mov eax, ebx
    mov ebx, ebp
    mov ecx, 2
    mov esi, pkg_cb_args
    call ring3_call
    pop ebx
    pop edi
    jnc .w_flt
    cmp byte [ebx + PC_CLOSE_PEND], 1
    jne .d
    mov byte [ebx + PC_CLOSE_PEND], 0
    lea edx, [edi + WIN_PKG_0]
    call gui_close_window
    jmp .d
.w_flt:
    call pkg_kill_r3_slot
    jmp .d
.w_r0:
    push eax
    push dword [esi + PSL_CTX]
    call ebp
    add esp, 8
.d:
    popad
    ret

pkg_slot_wheel_0: push edi
                  mov edi, 0
                  call pkg_slot_wheel_common
                  pop edi
                  ret
pkg_slot_wheel_1: push edi
                  mov edi, 1
                  call pkg_slot_wheel_common
                  pop edi
                  ret
pkg_slot_wheel_2: push edi
                  mov edi, 2
                  call pkg_slot_wheel_common
                  pop edi
                  ret
pkg_slot_wheel_3: push edi
                  mov edi, 3
                  call pkg_slot_wheel_common
                  pop edi
                  ret
pkg_slot_wheel_4: push edi
                  mov edi, 4
                  call pkg_slot_wheel_common
                  pop edi
                  ret
pkg_slot_wheel_5: push edi
                  mov edi, 5
                  call pkg_slot_wheel_common
                  pop edi
                  ret
pkg_slot_wheel_6: push edi
                  mov edi, 6
                  call pkg_slot_wheel_common
                  pop edi
                  ret
pkg_slot_wheel_7: push edi
                  mov edi, 7
                  call pkg_slot_wheel_common
                  pop edi
                  ret

pkg_slot_close_common:
    pushad
    imul esi, edi, PKM_SLOT_SZ
    add esi, PKM_SLOTS
    cmp byte [esi + PSL_ACTIVE], 1
    jne .d
    imul ebx, edi, PROC_SZ
    add ebx, PROC_TABLE_BASE
    mov ebp, [esi + PSL_ON_CLOSE]
    test ebp, ebp
    jz .clr
    cmp byte [ebx + PC_IS_RING3], 1
    jne .cl_r0
    mov [pkg_cb_args + 0], edi
    push edi
    push esi
    push ebx
    mov eax, ebx
    mov ebx, ebp
    mov ecx, 1
    mov esi, pkg_cb_args
    call ring3_call
    pop ebx
    pop esi
    pop edi
    jmp .clr
.cl_r0:
    push dword [esi + PSL_CTX]
    call ebp
    add esp, 4
.clr:
    ; Destroy Ring-3 Page Directory & reclaim all PMM pages
    cmp byte [ebx + PC_IS_RING3], 1
    jne .cl_kmod
    call async_http_cancel_owner
    mov eax, [ebx + PC_PD_PHYS]
    test eax, eax
    jz .cl_pclr
    call vmm_destroy_user_pd
    mov dword [ebx + PC_PD_PHYS], 0
.cl_pclr:
    mov byte [ebx + PC_ACTIVE], 0
    mov byte [ebx + PC_IS_RING3], 0
    jmp .no_sink_clr
.cl_kmod:
    mov byte [ebx + PC_ACTIVE], 0
    ; Safety belt: unregister external audio sink if its callback lived in this slot
    mov eax, [ac97_ext_poll_fn]
    sub eax, [esi + PSL_BASE]
    cmp eax, APP_SLOT_SZ
    jae .no_sink_clr
    push esi
    xor eax, eax
    xor ebx, ebx
    xor ecx, ecx
    call ac97_set_ext_sink
    pop esi
.no_sink_clr:
    mov byte [esi + PSL_ACTIVE], 0
    mov dword [esi + PSL_ON_DRAW], 0
    mov dword [esi + PSL_ON_POLL], 0
    mov dword [esi + PSL_ON_CLOSE], 0
.d:
    popad
    ret

pkg_slot_close_0: push edi
                  mov edi, 0
                  call pkg_slot_close_common
                  pop edi
                  ret
pkg_slot_close_1: push edi
                  mov edi, 1
                  call pkg_slot_close_common
                  pop edi
                  ret
pkg_slot_close_2: push edi
                  mov edi, 2
                  call pkg_slot_close_common
                  pop edi
                  ret
pkg_slot_close_3: push edi
                  mov edi, 3
                  call pkg_slot_close_common
                  pop edi
                  ret
pkg_slot_close_4: push edi
                  mov edi, 4
                  call pkg_slot_close_common
                  pop edi
                  ret
pkg_slot_close_5: push edi
                  mov edi, 5
                  call pkg_slot_close_common
                  pop edi
                  ret
pkg_slot_close_6: push edi
                  mov edi, 6
                  call pkg_slot_close_common
                  pop edi
                  ret
pkg_slot_close_7: push edi
                  mov edi, 7
                  call pkg_slot_close_common
                  pop edi
                  ret

; ============================================================================
; pkg_launch_sysapp: launches any /APPS/<name>.hpk directly from FAT32
;   Input: ESI = FAT32 path (e.g. "/APPS/hackdoom.hpk")
;   Output: CF=1 on success (focuses existing window if same title already open)
; ============================================================================
pkg_launch_sysapp:
    pushad
    mov dword [plr_dec_ptr], 0
    mov dword [plr_dec_sz], 0
    cmp byte [fs_mounted], 1
    jne .fail
    cmp byte [r3_ready], 1
    jne .fail

    ; 1. Read .hpk into dynamic KVMM staging buffer
    call pkg_dl_alloc_body
    mov edi, [pkg_dl_body_ptr]
    mov ecx, [pkg_dl_cap]
    call fs_read_large
    jnc .fail
    mov esi, [pkg_dl_body_ptr]
    cmp dword [esi + HPK_OFF_MAGIC], "HPK1"
    jne .fail
    cmp word [esi + HPK_OFF_ABI], 2
    ja .fail
    mov eax, [esi + HPK_OFF_RAW_SZ]
    cmp eax, PKG_DEC_DYN_SZ
    ja .fail

    ; 2. Already open? Match title against active slots
    xor ecx, ecx
.dup_l:
    cmp ecx, APP_SLOT_CNT
    jae .find_free
    imul edi, ecx, PKM_SLOT_SZ
    add edi, PKM_SLOTS
    cmp byte [edi + PSL_ACTIVE], 1
    jne .dup_nx
    push esi
    push edi
    add esi, HPK_OFF_TITLE
    add edi, PSL_TITLE
    call sys_str_eq_ci
    pop edi
    pop esi
    jnc .dup_nx
    call pkg_dl_free_bufs
    lea edi, [ecx + WIN_PKG_0]
    call win_restore_and_focus
    popad
    stc
    ret
.dup_nx:
    inc ecx
    jmp .dup_l

.find_free:
    xor ecx, ecx
.ff_l:
    cmp ecx, APP_SLOT_CNT
    jae .fail
    imul edi, ecx, PKM_SLOT_SZ
    add edi, PKM_SLOTS
    cmp byte [edi + PSL_ACTIVE], 0
    je .got_slot
    inc ecx
    jmp .ff_l

.got_slot:
    mov [psa_slot], ecx
    mov [psa_slot_ptr], edi
    imul edx, ecx, PROC_SZ
    add edx, PROC_TABLE_BASE
    mov [psa_proc], edx

    ; Zero callbacks
    xor eax, eax
    mov [edi + PSL_ON_DRAW], eax
    mov [edi + PSL_ON_KEY], eax
    mov [edi + PSL_ON_CLICK], eax
    mov [edi + PSL_ON_WHEEL], eax
    mov [edi + PSL_ON_POLL], eax
    mov [edi + PSL_ON_CLOSE], eax

    ; Save title + window size hints from HPK header
    mov esi, [pkg_dl_body_ptr]
    movzx eax, word [esi + HPK_OFF_DEF_W]
    test eax, eax
    jnz .dw_ok
    mov eax, 500
.dw_ok:
    mov [psa_w], eax
    movzx eax, word [esi + HPK_OFF_DEF_H]
    test eax, eax
    jnz .dh_ok
    mov eax, 360
.dh_ok:
    mov [psa_h], eax
    add esi, HPK_OFF_TITLE
    add edi, PSL_TITLE
    mov ecx, 31
    call sys_copy_bounded

    ; 3. Decompress payload if HLZ4
    mov esi, [pkg_dl_body_ptr]
    mov eax, [esi + HPK_OFF_RAW_SZ]
    mov ebx, [esi + HPK_OFF_COMP_SZ]
    test dword [esi + HPK_OFF_FLAGS], HPK_F_HLZ4
    jz .raw_p
    call pkg_dec_alloc
    jnc .fail
    mov [plr_dec_ptr], eax
    mov [plr_dec_sz], edx
    mov [plr_pay_ptr], eax
    mov edi, eax
    mov esi, [pkg_dl_body_ptr]
    mov ebx, [esi + HPK_OFF_COMP_SZ]
    lea esi, [esi + HPK_HDR_SZ]
    mov ecx, ebx
    call pkg_lz4_decompress
    jnc .fail
    mov [plr_pay_len], eax
    jmp .load_img
.raw_p:
    lea eax, [esi + HPK_HDR_SZ]
    mov [plr_pay_ptr], eax
    mov eax, [esi + HPK_OFF_RAW_SZ]
    mov [plr_pay_len], eax

.load_img:
    mov esi, [plr_pay_ptr]
    cmp dword [esi + 0], 0x464C457F
    jne .fail
    ; Scan PT_LOAD span
    mov eax, [esi + 28]
    movzx edx, word [esi + 42]
    movzx ecx, word [esi + 44]
    test ecx, ecx
    jz .fail
    add esi, eax
    mov dword [plr_min_va], 0xFFFFFFFF
    mov dword [plr_max_va], 0
.sp_l:
    cmp dword [esi + 0], 1
    jne .sp_nx
    mov eax, [esi + 8]
    cmp eax, [plr_min_va]
    jae .sp_m1
    mov [plr_min_va], eax
.sp_m1:
    add eax, [esi + 20]
    cmp eax, [plr_max_va]
    jbe .sp_nx
    mov [plr_max_va], eax
.sp_nx:
    add esi, edx
    dec ecx
    jnz .sp_l
    mov eax, [plr_max_va]
    sub eax, [plr_min_va]
    add eax, 4096
    cmp eax, 0x01000000
    ja .fail
    add eax, 4095
    shr eax, 12
    mov [plr_img_pages], eax

    ; Create user Page Directory
    call vmm_create_user_pd
    jnc .fail
    mov ebx, [psa_proc]
    mov [ebx + PC_PD_PHYS], eax
    mov byte [ebx + PC_ACTIVE], 1
    mov byte [ebx + PC_IS_RING3], 1
    mov byte [ebx + PC_FAULTED], 0
    mov byte [ebx + PC_CLOSE_PEND], 0
    mov dword [ebx + PC_HEAP_HEAD], 0
    mov dword [ebx + PC_HEAP_BASE], USER_HEAP_BASE
    mov dword [ebx + PC_HEAP_BRK], USER_HEAP_BASE
    mov dword [ebx + PC_STACK_LOW], USER_STACK_INIT

    ; Map image pages
    mov ecx, [plr_img_pages]
    mov edx, USER_VIRT_BASE
.mi_l:
    push ecx
    push edx
    call pmm_alloc_page
    pop edx
    pop ecx
    jnc .fail_pd
    mov esi, eax
    mov eax, [ebx + PC_PD_PHYS]
    push ecx
    push edx
    mov ecx, (PTE_P | PTE_RW | PTE_US)
    call vmm_map_user_page
    pop edx
    pop ecx
    jnc .fail_pd
    add edx, 4096
    dec ecx
    jnz .mi_l

    ; Map initial 128 KB stack
    mov ecx, 32
    mov edx, USER_STACK_INIT
.ms_l:
    push ecx
    push edx
    call pmm_alloc_page
    pop edx
    pop ecx
    jnc .fail_pd
    mov esi, eax
    mov eax, [ebx + PC_PD_PHYS]
    push ecx
    push edx
    mov ecx, (PTE_P | PTE_RW | PTE_US)
    call vmm_map_user_page
    pop edx
    pop ecx
    jnc .fail_pd
    add edx, 4096
    dec ecx
    jnz .ms_l

    ; Load ELF32 into USER_VIRT_BASE
    mov eax, [ebx + PC_PD_PHYS]
    mov cr3, eax
    mov esi, [plr_pay_ptr]
    mov ecx, [plr_pay_len]
    mov edi, USER_VIRT_BASE
    mov edx, 0x01000000
    call pkg_load_elf32
    pushfd
    push eax
    mov eax, VMM_KPD_ADDR
    mov cr3, eax
    pop eax
    popfd
    jnc .fail_pd
    mov [psa_entry], eax

    ; Free staging buffers BEFORE running app_init in Ring 3
    mov eax, [plr_dec_ptr]
    mov ecx, [plr_dec_sz]
    call pkg_dec_free
    mov dword [plr_dec_ptr], 0
    mov dword [plr_dec_sz], 0
    call pkg_dl_free_bufs

    ; Zero HackAppVTable on user stack at USER_STACK_TOP - 256
    mov ebx, [psa_proc]
    mov eax, [ebx + PC_PD_PHYS]
    mov cr3, eax
    mov edi, USER_STACK_TOP - 256
    xor eax, eax
    mov ecx, 6
    rep stosd
    mov eax, VMM_KPD_ADDR
    mov cr3, eax

    ; Call app_init(USER_ABI_ADDR, USER_STACK_TOP - 256, slot_id) in Ring 3
    mov dword [plg_r3_args + 0], USER_ABI_ADDR
    mov dword [plg_r3_args + 4], USER_STACK_TOP - 256
    mov eax, [psa_slot]
    mov [plg_r3_args + 8], eax
    mov eax, [psa_proc]
    mov ebx, [psa_entry]
    mov ecx, 3
    mov esi, plg_r3_args
    call ring3_call
    jnc .fail_pd
    test eax, eax
    jnz .fail_pd

    ; Copy HackAppVTable back into PKM_SLOTS[slot]
    mov ebx, [psa_proc]
    mov eax, [ebx + PC_PD_PHYS]
    mov cr3, eax
    mov esi, USER_STACK_TOP - 256
    mov edi, psa_vt_tmp
    mov ecx, 6
    rep movsd
    mov eax, VMM_KPD_ADDR
    mov cr3, eax

    mov edi, [psa_slot_ptr]
    mov eax, [psa_vt_tmp + 0]
    mov [edi + PSL_ON_DRAW], eax
    mov eax, [psa_vt_tmp + 4]
    mov [edi + PSL_ON_KEY], eax
    mov eax, [psa_vt_tmp + 8]
    mov [edi + PSL_ON_CLICK], eax
    mov eax, [psa_vt_tmp + 12]
    mov [edi + PSL_ON_WHEEL], eax
    mov eax, [psa_vt_tmp + 16]
    mov [edi + PSL_ON_POLL], eax
    mov eax, [psa_vt_tmp + 20]
    mov [edi + PSL_ON_CLOSE], eax
    mov dword [edi + PSL_DB_IDX], -1
    mov byte [edi + PSL_ACTIVE], 1

    ; Open window
    mov ecx, [psa_slot]
    lea edi, [ecx + WIN_PKG_0]
    imul esi, edi, WIN_STRUCT_SZ
    add esi, win_table
    mov eax, [psa_w]
    mov [esi + WF_W], eax
    mov eax, [psa_h]
    mov [esi + WF_H], eax
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret

.fail_pd:
    mov ebx, [psa_proc]
    mov eax, [ebx + PC_PD_PHYS]
    call vmm_destroy_user_pd
    mov dword [ebx + PC_PD_PHYS], 0
    mov byte [ebx + PC_ACTIVE], 0
    mov byte [ebx + PC_IS_RING3], 0
.fail:
    mov eax, [plr_dec_ptr]
    mov ecx, [plr_dec_sz]
    call pkg_dec_free
    mov dword [plr_dec_ptr], 0
    mov dword [plr_dec_sz], 0
    call pkg_dl_free_bufs
    popad
    clc
    ret

psa_slot:     dd 0
psa_slot_ptr: dd 0
psa_proc:     dd 0
psa_entry:    dd 0
psa_w:        dd 0
psa_h:        dd 0
psa_vt_tmp:   times 6 dd 0

; Called from main_loop: tick active dynamic GUI slots
pkg_poll_all:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, APP_SLOT_CNT
    jae .d
    imul esi, ecx, PKM_SLOT_SZ
    add esi, PKM_SLOTS
    cmp byte [esi + PSL_ACTIVE], 1
    jne .nx
    lea eax, [ecx + WIN_PKG_0]
    imul edi, eax, WIN_STRUCT_SZ
    add edi, win_table
    cmp byte [edi + WF_STATE], 1
    jne .nx
    mov ebp, [esi + PSL_ON_POLL]
    test ebp, ebp
    jz .nx
    mov eax, [pit_ticks]
    imul eax, 10
    imul ebx, ecx, PROC_SZ
    add ebx, PROC_TABLE_BASE
    cmp byte [ebx + PC_IS_RING3], 1
    jne .p_r0
    mov [pkg_cb_args + 0], ecx
    mov [pkg_cb_args + 4], eax
    push ecx
    push ebx
    mov eax, ebx
    mov ebx, ebp
    mov ecx, 2
    mov esi, pkg_cb_args
    call ring3_call
    pop ebx
    pop ecx
    jnc .p_flt
    cmp byte [ebx + PC_CLOSE_PEND], 1
    jne .nx
    mov byte [ebx + PC_CLOSE_PEND], 0
    lea edx, [ecx + WIN_PKG_0]
    call gui_close_window
    jmp .nx
.p_flt:
    push ecx
    mov edi, ecx
    call pkg_kill_r3_slot
    pop ecx
    jmp .nx
.p_r0:
    push ecx
    push eax
    push dword [esi + PSL_CTX]
    call ebp
    add esp, 8
    pop ecx
.nx:
    inc ecx
    jmp .l
.d:
    popad
    ret

; ============================================================================
; Terminal `hpkg` Command
; ============================================================================
cmd_hpkg:
    pushad
    call pkg_skip_sp
    cmp byte [esi], 0
    je .help

    ; Extract subcommand token into PKW_FN
    mov edi, PKW_FN
    mov ecx, 20
.sc:
    lodsb
    test al, al
    jz .sd
    cmp al, ' '
    je .sd
    mov [edi], al
    inc edi
    dec ecx
    jnz .sc
.sd:
    mov byte [edi], 0
    call pkg_skip_sp
    mov [prc_arg_ptr], esi

    mov esi, PKW_FN
    mov edi, str_hp_repo
    call sys_str_eq_ci
    jc .do_repo
    mov edi, str_hp_upd
    call sys_str_eq_ci
    jc .do_update
    mov edi, str_hp_srch
    call sys_str_eq_ci
    jc .do_search
    mov edi, str_hp_avail
    call sys_str_eq_ci
    jc .do_search
    mov edi, str_hp_list
    call sys_str_eq_ci
    jc .do_list
    mov edi, str_hp_inst
    call sys_str_eq_ci
    jc .do_install
    mov edi, str_hp_instf
    call sys_str_eq_ci
    jc .do_inst_file
    mov edi, str_hp_rm
    call sys_str_eq_ci
    jc .do_remove
    mov edi, str_hp_run
    call sys_str_eq_ci
    jc .do_run
    jmp .help

.help:
    mov esi, str_hp_usage1
    mov al, 1
    call term_print
    mov esi, str_hp_usage2
    mov al, 0
    call term_print
    mov esi, str_hp_usage3
    mov al, 0
    call term_print
    popad
    ret

.do_repo:
    mov esi, [prc_arg_ptr]
    cmp byte [esi], 0
    jne .set_repo
    mov esi, str_hp_repo_is
    mov al, 1
    call term_print
    mov esi, PKW_REPO_URL
    cmp byte [esi], 0
    jne .pr_r
    mov esi, str_hp_notset
.pr_r:
    mov al, 0
    call term_print
    popad
    ret
.set_repo:
    mov edi, PKW_REPO_URL
    mov ecx, 250
    call sys_copy_bounded
    ; Strip trailing '/'
    mov esi, PKW_REPO_URL
    call str_len
    test eax, eax
    jz .sv_r
    cmp byte [PKW_REPO_URL + eax - 1], '/'
    jne .sv_r
    mov byte [PKW_REPO_URL + eax - 1], 0
.sv_r:
    cmp byte [fs_mounted], 1
    jne .sv_r_ok
    mov esi, PKW_REPO_URL
    call str_len
    mov ecx, eax
    mov esi, str_fn_hpkg_cfg
    mov edx, PKW_REPO_URL
    mov bl, 3
    call fs_write_file
.sv_r_ok:
    mov esi, str_hp_repo_ok
    mov al, 2
    call term_print
    popad
    ret

.do_update:
    cmp byte [PKW_REPO_URL], 0
    je .e_norepo
    mov edi, PKW_URL
    mov ebp, PKW_URL + 510
    mov esi, PKW_REPO_URL
    call sys_append_bounded
    mov esi, str_hp_repotxt
    call sys_append_bounded
    mov byte [edi], 0

    mov esi, str_hp_fetching
    mov al, 1
    call term_print
    call term_live_flush

    mov esi, PKW_URL
    call pkg_http_fetch
    jnc .e_net
    cmp dword [http_status_code], 200
    je .u_200
    call pkg_dl_free_bufs
    jmp .e_http
.u_200:
    cmp eax, 65500
    jbe .u_cp
    mov eax, 65500
.u_cp:
    push eax
    mov esi, [pkg_dl_body_ptr]
    mov edi, PKG_REPO_RAW
    mov ecx, eax
    rep movsb
    pop eax
    call pkg_dl_free_bufs
    mov byte [PKG_REPO_RAW + eax], 0
    cmp byte [fs_mounted], 1
    jne .u_parse
    mov esi, str_fn_hpkg_idx
    mov edx, PKG_REPO_RAW
    mov ecx, eax
    mov bl, 3
    call fs_write_file
.u_parse:
    call pkg_parse_repo
    mov edi, PKW_LINE
    mov esi, str_hp_updok
    call copy_z_adv
    mov eax, [pkg_repo_cnt]
    call pkg_append_dec
    mov esi, str_hp_pkgs_s
    call copy_z_adv
    mov byte [edi], 0
    mov esi, PKW_LINE
    mov al, 2
    call term_print
    popad
    ret

.do_search:
    mov eax, [pkg_repo_cnt]
    test eax, eax
    jnz .sr_go
    mov esi, str_hp_empty_r
    mov al, 3
    call term_print
    popad
    ret
.sr_go:
    xor ecx, ecx
.sr_l:
    cmp ecx, PKG_REPO_MAX
    jae .sr_d
    imul ebx, ecx, PKG_REPO_SZ
    add ebx, PKG_REPO_BUF
    cmp byte [ebx + PRE_USED], 1
    jne .sr_nx
    ; Format "<name> <ver> [GUI|CLI] <title>"
    mov edi, PKW_LINE
    mov ebp, PKW_LINE + 120
    lea esi, [ebx + PRE_NAME]
    call sys_append_bounded
    mov byte [edi], ' '
    inc edi
    lea esi, [ebx + PRE_VER]
    call sys_append_bounded
    mov esi, str_hp_cli_tag
    cmp byte [ebx + PRE_IS_GUI], 1
    jne .sr_tg
    mov esi, str_hp_gui_tag
.sr_tg:
    call sys_append_bounded
    lea esi, [ebx + PRE_TITLE]
    call sys_append_bounded
    mov byte [edi], 0
    mov esi, PKW_LINE
    mov al, 0
    call term_print
.sr_nx:
    inc ecx
    jmp .sr_l
.sr_d:
    popad
    ret

.do_list:
    mov eax, [pkg_db_cnt]
    test eax, eax
    jnz .ls_go
    mov esi, str_hp_none_i
    mov al, 3
    call term_print
    popad
    ret
.ls_go:
    xor ecx, ecx
.ls_l:
    cmp ecx, PKG_DB_MAX
    jae .ls_d
    imul ebx, ecx, PKG_DB_SZ
    add ebx, PKG_DB_BUF
    cmp byte [ebx + PDB_USED], 1
    jne .ls_nx
    mov edi, PKW_LINE
    mov ebp, PKW_LINE + 120
    lea esi, [ebx + PDB_NAME]
    call sys_append_bounded
    mov byte [edi], ' '
    inc edi
    lea esi, [ebx + PDB_VER]
    call sys_append_bounded
    mov esi, str_hp_cli_tag
    test byte [ebx + PDB_FLAGS], HPK_F_GUI
    jz .ls_tg
    mov esi, str_hp_gui_tag
.ls_tg:
    call sys_append_bounded
    lea esi, [ebx + PDB_TITLE]
    call sys_append_bounded
    mov byte [edi], 0
    mov esi, PKW_LINE
    mov al, 2
    call term_print
.ls_nx:
    inc ecx
    jmp .ls_l
.ls_d:
    popad
    ret

.do_install:
    mov esi, [prc_arg_ptr]
    cmp byte [esi], 0
    je .help
    ; Direct URL?
    cmp dword [esi], "http"
    jne .inst_repo
    mov dword [pi_exp_sha], 0
    mov edi, PKW_URL
    mov ecx, 510
    call sys_copy_bounded
    jmp .inst_fetch
.inst_repo:
    call pkg_find_repo
    jnc .e_notfound
    cmp byte [PKW_REPO_URL], 0
    je .e_norepo
    lea eax, [edi + PRE_SHA256]
    mov [pi_exp_sha], eax
    push edi
    mov edi, PKW_URL
    mov ebp, PKW_URL + 510
    mov esi, PKW_REPO_URL
    call sys_append_bounded
    mov byte [edi], '/'
    inc edi
    pop esi
    add esi, PRE_FILE
    call sys_append_bounded
    mov byte [edi], 0
.inst_fetch:
    mov esi, str_hp_fetching
    mov al, 1
    call term_print
    call term_live_flush
    mov esi, PKW_URL
    call pkg_http_fetch
    jnc .e_net
    cmp dword [http_status_code], 200
    je .i_200
    call pkg_dl_free_bufs
    jmp .e_http
.i_200:
    mov ecx, eax
    mov esi, [pkg_dl_body_ptr]
    mov edx, [pi_exp_sha]
    call pkg_install_from_mem
    call pkg_dl_free_bufs
    jnc .e_pkgerr
    mov esi, str_hp_inst_ok
    mov al, 2
    call term_print
    popad
    ret

.do_inst_file:
    mov esi, [prc_arg_ptr]
    cmp byte [esi], 0
    je .help
    call pkg_dl_alloc_body
    mov edi, [pkg_dl_body_ptr]
    mov ecx, [pkg_dl_cap]
    call fs_read_large
    jc .if_ok
    call pkg_dl_free_bufs
    jmp .e_notfound
.if_ok:
    mov ecx, eax
    mov esi, [pkg_dl_body_ptr]
    xor edx, edx
    call pkg_install_from_mem
    call pkg_dl_free_bufs
    jnc .e_pkgerr
    mov esi, str_hp_inst_ok
    mov al, 2
    call term_print
    popad
    ret

.do_remove:
    mov esi, [prc_arg_ptr]
    cmp byte [esi], 0
    je .help
    call pkg_remove_by_name
    jnc .e_notfound
    mov esi, str_hp_rm_ok
    mov al, 2
    call term_print
    popad
    ret

.do_run:
    mov esi, [prc_arg_ptr]
    cmp byte [esi], 0
    je .help
    mov edi, PKW_FN
    mov ecx, 23
.rn_c:
    lodsb
    test al, al
    jz .rn_d
    cmp al, ' '
    je .rn_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .rn_c
.rn_d:
    mov byte [edi], 0
    call pkg_skip_sp
    mov edi, esi
    mov esi, PKW_FN
    call pkg_try_exec_cmd
    jnc .e_notfound
    popad
    ret

.e_norepo:   mov esi, str_hp_e_norepo
             jmp .e_pr
.e_net:      mov esi, str_hp_e_net
             jmp .e_pr
.e_http:     mov esi, str_hp_e_http
             jmp .e_pr
.e_notfound: mov esi, str_hp_e_nf
             jmp .e_pr
.e_pkgerr:   mov esi, [pkg_err_ptr]
.e_pr:
    mov al, 4
    call term_print
    popad
    ret

pkg_skip_sp:
    cmp byte [esi], ' '
    jne .d
    inc esi
    jmp pkg_skip_sp
.d:
    ret

; ============================================================================
; Package Manager State & Strings
; ============================================================================
pkg_db_cnt:     dd 0
pkg_repo_cnt:   dd 0
pkg_cli_busy:   db 0
pkg_err_ptr:    dd str_pe_badhdr
pkg_dl_hops:    dd 0
pkg_dl_raw_ptr: dd 0
pkg_dl_raw_sz:  dd 0
pkg_dl_body_ptr: dd 0
pkg_dl_body_sz: dd 0
pkg_dl_cap:     dd 0
pi_dec_ptr:     dd 0
pi_dec_sz:      dd 0
pl_dec_ptr:     dd 0
pl_dec_sz:      dd 0
plr_dec_ptr:    dd 0
plr_dec_sz:     dd 0
psa_cmd_path:   times 48 db 0

plz_dst_start:  dd 0
plz_dst_end:    dd 0
pld_entry:      dd 0
pld_cd_sz:      dd 0
pld_bss_sz:     dd 0
pld_rel_cnt:    dd 0

pe_buf:         dd 0
pe_len:         dd 0
pe_slot:        dd 0
pe_slotsz:      dd 0
pe_type:        dd 0
pe_entry:       dd 0
pe_phoff:       dd 0
pe_phent:       dd 0
pe_phnum:       dd 0
pe_min_va:      dd 0
pe_max_va:      dd 0
pe_img_sz:      dd 0
pe_delta:       dd 0
pe_has_load:    dd 0
pe_dyn_va:      dd 0
pe_dyn_sz:      dd 0
pe_dt_rel:      dd 0
pe_dt_relsz:    dd 0
pe_dt_relent:   dd 0

pi_buf:         dd 0
pi_len:         dd 0
pi_exp_sha:     dd 0
pi_db_idx:      dd 0
pl_db_idx:      dd 0
pl_slot_base:   dd 0
pl_pay_ptr:     dd 0
pl_pay_len:     dd 0
plg_slot_id:    dd 0
plg_slot_ptr:   dd 0
plg_db_idx:     dd 0
plg_db_ptr:     dd 0
plg_entry:      dd 0
plg_proc_ptr:   dd 0
plg_r3_args:    times 6 dd 0
prc_db_save:    dd 0
prc_entry:      dd 0
prc_r3_args:    times 6 dd 0
pkg_cb_args:    times 6 dd 0
prc_arg_ptr:    dd 0
prc_argc:       dd 0

str_fn_hpkg_cfg: db "/hpkg.cfg", 0
str_fn_hpkg_db:  db "/hpkg_db.cfg", 0
str_fn_hpkg_idx: db "/hpkg_idx.txt", 0
str_pkg_loc_hdr: db "location:", 0
str_pkg_http_p:  db "http://", 0
str_pkg_https_p: db "https://", 0
str_pkg_def_repo: db "https://scking13.github.io/HackOS", 0
str_pkg_slot_def: db "Pkg Slot ", 0
str_pkg_none:    db "(No packages)", 0

str_hp_repo:     db "repo", 0
str_hp_upd:      db "update", 0
str_hp_srch:     db "search", 0
str_hp_avail:    db "avail", 0
str_hp_list:     db "list", 0
str_hp_inst:     db "install", 0
str_hp_instf:    db "install-file", 0
str_hp_rm:       db "remove", 0
str_hp_run:      db "run", 0
str_hp_repotxt:  db "/repo.txt", 0
str_hp_gui_tag:  db " [GUI] ", 0
str_hp_cli_tag:  db " [CLI] ", 0

str_hp_usage1:   db "hpkg - HackOS Direct Package Manager (HPK1/ELF32/HXA1)", 0
str_hp_usage2:   db "  repo [url] | update | search | list | run <name>", 0
str_hp_usage3:   db "  install <name|url> | install-file <f> | remove <name>", 0
str_hp_repo_is:  db "Repo URL:", 0
str_hp_notset:   db "  (not set; use: hpkg repo http://<host>)", 0
str_hp_repo_ok:  db "Repo URL saved.", 0
str_hp_fetching: db "Downloading...", 0
str_hp_updok:    db "Repo updated: ", 0
str_hp_pkgs_s:   db " packages available.", 0
str_hp_empty_r:  db "Repo index empty. Run: hpkg update", 0
str_hp_none_i:   db "No packages installed.", 0
str_hp_inst_ok:  db "Package installed & verified (SHA-256 OK).", 0
str_hp_rm_ok:    db "Package removed.", 0
str_hp_e_norepo: db "Error: no repo URL set (hpkg repo <url>).", 0
str_hp_e_net:    db "Error: download failed.", 0
str_hp_e_http:   db "Error: HTTP status != 200.", 0
str_hp_e_nf:     db "Error: package/file not found.", 0

str_pe_nofs:     db "Error: HackFS not mounted (run: format YES).", 0
str_pe_badhdr:   db "Error: invalid HPK1 header.", 0
str_pe_abi:      db "Error: package requires newer HackABI.", 0
str_pe_sha:      db "Error: .hpk SHA-256 mismatch!", 0
str_pe_psha:     db "Error: payload SHA-256 mismatch!", 0
str_pe_lz4:      db "Error: HLZ4 decompress failed.", 0
str_pe_write:    db "Error: HackFS write failed.", 0
str_pe_dbfull:   db "Error: package DB full (max 32).", 0
