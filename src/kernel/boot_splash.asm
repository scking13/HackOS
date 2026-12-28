; ============================================================================
; HackOS 95 - Boot Splash Screen with Vector Block Logo & Progress Bar (v0.20)
; ============================================================================
; Runs BEFORE gui_init: uses explicit Neo-Cyber RGB colors only.
; ============================================================================

boot_splash_init:
    pushad
    mov byte [boot_splash_done], 0

    ; Clear entire backbuffer to matte obsidian (#0A0E14)
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [screen_h]
    mov esi, 0x000A0E14
    call gfx_fill_rect

    ; Subtle cyber dot-grid (every 32 px)
    mov ebx, 16
.gy:
    cmp ebx, [screen_h]
    jae .grid_done
    mov eax, 16
.gx:
    cmp eax, [screen_w]
    jae .gnx
    push eax
    push ebx
    mov ecx, 2
    mov edx, 2
    mov esi, 0x0016202E
    call gfx_fill_rect
    pop ebx
    pop eax
    add eax, 32
    jmp .gx
.gnx:
    add ebx, 32
    jmp .gy
.grid_done:

    ; Compute center anchor
    mov eax, [screen_w]
    shr eax, 1
    mov [bs_cx], eax
    mov ebx, [screen_h]
    shr ebx, 1
    sub ebx, 88                         ; logo top Y
    mov [bs_logo_y], ebx

    ; Glowing cyan frame accent bars flanking logo
    mov eax, [bs_cx]
    sub eax, 210
    mov ebx, [bs_logo_y]
    add ebx, 28
    mov ecx, 44
    mov edx, 2
    mov esi, 0x0038BDF8
    call gfx_fill_rect
    mov eax, [bs_cx]
    add eax, 166
    call gfx_fill_rect

    ; Draw 6-glyph "HACKOS" 5x7 block logo scaled 8x8 px (total width 300 px)
    mov eax, [bs_cx]
    sub eax, 150
    mov [bs_lx], eax
    xor ebp, ebp                        ; glyph index 0..5
.glyph_l:
    cmp ebp, 6
    jae .glyph_done
    mov esi, bs_logo_glyphs
    imul edx, ebp, 7
    add esi, edx
    xor edi, edi                        ; row 0..6
.row_l:
    cmp edi, 7
    jae .next_glyph
    movzx edx, byte [esi + edi]
    xor ecx, ecx                        ; col 0..4 (MSB=bit 4)
.col_l:
    cmp ecx, 5
    jae .next_row
    mov eax, 4
    sub eax, ecx
    bt edx, eax
    jnc .skip_px
    push ecx
    push edx
    push esi
    push edi
    ; Pixel position
    mov eax, ecx
    shl eax, 3
    add eax, [bs_lx]
    mov ebx, edi
    shl ebx, 3
    add ebx, [bs_logo_y]
    ; Drop shadow (+3, +3)
    push eax
    push ebx
    add eax, 3
    add ebx, 3
    mov ecx, 7
    mov edx, 7
    mov esi, 0x000D2236
    call gfx_fill_rect
    pop ebx
    pop eax
    ; Main block (cyan for "HACK", bright white-cyan for "OS")
    mov ecx, 7
    mov edx, 7
    mov esi, 0x0038BDF8
    cmp ebp, 4
    jb .mc_ok
    mov esi, 0x00EDF2F7
.mc_ok:
    call gfx_fill_rect
    ; Top 2 px specular highlight
    push edx
    mov edx, 2
    mov esi, 0x00BAE6FD
    cmp ebp, 4
    jb .hl_ok
    mov esi, 0x00FFFFFF
.hl_ok:
    call gfx_fill_rect
    pop edx
    pop edi
    pop esi
    pop edx
    pop ecx
.skip_px:
    inc ecx
    jmp .col_l
.next_row:
    inc edi
    jmp .row_l
.next_glyph:
    add dword [bs_lx], 52               ; 40 px glyph + 12 px spacing
    inc ebp
    jmp .glyph_l
.glyph_done:

    ; Subtitle centered below logo
    mov esi, str_bs_sub
    call str_len
    shl eax, 3
    mov ecx, eax
    mov eax, [bs_cx]
    shr ecx, 1
    sub eax, ecx
    mov ebx, [bs_logo_y]
    add ebx, 76
    mov esi, str_bs_sub
    mov edi, 0x0094A3B8
    call gfx_draw_string

    ; Footer centered near bottom
    mov esi, str_bs_foot
    call str_len
    shl eax, 3
    shr eax, 1
    mov ecx, eax
    mov eax, [bs_cx]
    sub eax, ecx
    mov ebx, [screen_h]
    sub ebx, 42
    mov esi, str_bs_foot
    mov edi, 0x00475569
    call gfx_draw_string

    ; Initial 5% progress bar
    mov eax, 5
    mov esi, str_bs_init
    call boot_splash_step_bb
    call gfx_present_full
    popad
    ret

; boot_splash_step: EAX = pct (0..100), ESI = stage caption ptr
boot_splash_step:
    pushad
    call boot_splash_step_bb
    call gfx_present_dirty
    popad
    ret

boot_splash_step_bb:
    pushad
    mov [bs_pct], eax
    mov [bs_msg], esi

    ; Clear status caption band below progress bar (420 x 24)
    mov eax, [bs_cx]
    sub eax, 210
    mov ebx, [bs_logo_y]
    add ebx, 136
    mov ecx, 420
    mov edx, 24
    mov esi, 0x000A0E14
    call gfx_fill_rect
    call gfx_mark_dirty

    ; Progress bar (380 x 18)
    mov eax, [bs_cx]
    sub eax, 190
    mov ebx, [bs_logo_y]
    add ebx, 110
    mov ecx, 380
    mov edx, 18
    mov esi, [bs_pct]
    mov edi, 100
    mov dword [ui_prog_label_arg], 0
    call ui_draw_progress

    ; Centered caption
    mov esi, [bs_msg]
    test esi, esi
    jz .done
    call str_len
    shl eax, 3
    shr eax, 1
    mov ecx, eax
    mov eax, [bs_cx]
    sub eax, ecx
    mov ebx, [bs_logo_y]
    add ebx, 140
    mov edi, 0x00CBD5E1
    call gfx_draw_string
.done:
    popad
    ret

; 5x7 bitmaps for H, A, C, K, O, S
bs_logo_glyphs:
    ; H
    db 10001b, 10001b, 10001b, 11111b, 10001b, 10001b, 10001b
    ; A
    db 01110b, 10001b, 10001b, 11111b, 10001b, 10001b, 10001b
    ; C
    db 01111b, 10000b, 10000b, 10000b, 10000b, 10000b, 01111b
    ; K
    db 10001b, 10010b, 10100b, 11000b, 10100b, 10010b, 10001b
    ; O
    db 01110b, 10001b, 10001b, 10001b, 10001b, 10001b, 01110b
    ; S
    db 01111b, 10000b, 10000b, 01110b, 00001b, 00001b, 11110b

bs_cx:      dd 0
bs_logo_y:  dd 0
bs_lx:      dd 0
bs_pct:     dd 0
bs_msg:     dd 0

str_bs_sub:  db "HackOS 95  ", HACKOS_VERSION, "  //  Bare-Metal 32-Bit x86", 0
str_bs_foot: db "ThinkPad X41T  |  FAT32  |  HW Paging  |  Ring 3", 0
str_bs_init: db "Starting HackOS Kernel...", 0
str_bs_hw:   db "Initializing Hardware & PCI Bus...", 0
str_bs_net:  db "Initializing Crypto & Network Stack...", 0
str_bs_vm:   db "Enabling PMM, Hardware Paging & Ring 3...", 0
str_bs_aud:  db "Loading Audio & Media Subsystems...", 0
str_bs_fs:   db "Mounting ATA DMA & FAT32 Filesystem...", 0
str_bs_pkg:  db "Initializing Package Manager & Scheduler...", 0
str_bs_gui:  db "Starting Desktop Shell...", 0
str_bs_rdy:  db "Ready.", 0
