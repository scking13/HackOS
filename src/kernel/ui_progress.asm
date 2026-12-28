; ============================================================================
; HackOS 95 - Shared System Progress Bar & Transfer Toast Module (v0.20)
; ============================================================================
; Reusable by kernel subsystems (hpkg, HTTP/wget, SMB2, SFTP/SCP, FAT32 format,
; boot splash) AND Ring-3/KMOD apps via HackABI v2 (entries 53..56).
; ============================================================================

; ui_draw_progress:
;   Input: EAX=x, EBX=y, ECX=w, EDX=h, ESI=current, EDI=total
;          [ui_prog_label_arg] = optional NUL-terminated label ptr (or 0 for %)
;   Safe before gui_init (uses fallback Neo-Cyber colors when thm_accent == 0).
ui_draw_progress:
    pushad
    mov [udp_x], eax
    mov [udp_y], ebx
    mov [udp_w], ecx
    mov [udp_h], edx
    mov [udp_cur], esi
    mov [udp_tot], edi

    cmp ecx, 8
    jl .done
    cmp edx, 6
    jl .done

    ; Resolve theme or fallback Neo-Cyber palette
    mov ebp, [thm_panel_bg]
    test ebp, ebp
    jnz .thm_ok
    mov dword [udp_track], 0x00131922
    mov dword [udp_border], 0x00303B4C
    mov dword [udp_fill1], 0x000284C7
    mov dword [udp_fill2], 0x0038BDF8
    mov dword [udp_fg], 0x00EDF2F7
    jmp .draw_track
.thm_ok:
    mov [udp_track], ebp
    mov ebp, [thm_bevel_hi]
    mov [udp_border], ebp
    mov ebp, [thm_accent]
    mov [udp_fill2], ebp
    mov ebp, [thm_title_act2]
    test ebp, ebp
    jnz .f1_ok
    mov ebp, 0x000284C7
.f1_ok:
    mov [udp_fill1], ebp
    mov dword [udp_fg], 0x00FFFFFF

.draw_track:
    ; Track fill + outline
    mov eax, [udp_x]
    mov ebx, [udp_y]
    mov ecx, [udp_w]
    mov edx, [udp_h]
    mov esi, [udp_track]
    call gfx_fill_rect
    mov esi, [udp_border]
    call gfx_rect_outline

    ; Inner bar dimensions
    mov eax, [udp_x]
    add eax, 2
    mov ebx, [udp_y]
    add ebx, 2
    mov ecx, [udp_w]
    sub ecx, 4
    mov edx, [udp_h]
    sub edx, 4
    jle .done
    test ecx, ecx
    jle .done
    mov [udp_iw], ecx

    ; Indeterminate mode (total == 0): animated shimmer block
    mov edi, [udp_tot]
    test edi, edi
    jnz .det

    mov ebp, ecx
    shr ebp, 2                          ; block_w = inner_w / 4
    cmp ebp, 24
    jge .ib_ok
    mov ebp, 24
.ib_ok:
    cmp ebp, ecx
    jle .ib_ok2
    mov ebp, ecx
.ib_ok2:
    mov esi, ecx
    sub esi, ebp                        ; travel
    test esi, esi
    jle .ib_draw
    push eax
    mov eax, [pit_ticks]
    shl eax, 2
    xor edx, edx
    div esi
    mov edi, edx                        ; offset in 0..travel-1
    pop eax
    add eax, edi
.ib_draw:
    mov ecx, ebp
    mov edx, [udp_h]
    sub edx, 4
    mov esi, [udp_fill1]
    mov edi, [udp_fill2]
    call gfx_hgradient_rect
    jmp .draw_label

.det:
    ; Determinate mode: fill_w = min(cur, tot) * inner_w / tot
    mov esi, [udp_cur]
    cmp esi, edi
    jbe .cur_ok
    mov esi, edi
.cur_ok:
    ; Percentage 0..100
    push eax
    push ebx
    mov eax, esi
    mov ebx, 100
    mul ebx
    div edi
    mov [udp_pct], eax
    pop ebx
    pop eax

    ; Bar width
    push eax
    push ebx
    mov eax, esi
    mul dword [udp_iw]
    div edi
    mov ecx, eax
    pop ebx
    pop eax
    test ecx, ecx
    jz .draw_label
    mov edx, [udp_h]
    sub edx, 4
    mov esi, [udp_fill1]
    mov edi, [udp_fill2]
    call gfx_hgradient_rect

.draw_label:
    ; Only draw text if bar height >= 14 px
    cmp dword [udp_h], 14
    jl .mark
    mov esi, [ui_prog_label_arg]
    test esi, esi
    jnz .have_lbl
    cmp dword [udp_tot], 0
    je .mark
    mov eax, [udp_pct]
    mov edi, udp_pct_buf
    call fmt_dec
    mov esi, udp_pct_buf
    call str_len
    mov byte [udp_pct_buf + eax], '%'
    mov byte [udp_pct_buf + eax + 1], 0
    mov esi, udp_pct_buf
.have_lbl:
    call str_len
    shl eax, 3                          ; char_count * 8 px
    mov ecx, [udp_w]
    sub ecx, eax
    sar ecx, 1
    cmp ecx, 4
    jge .lx_ok
    mov ecx, 4
.lx_ok:
    mov eax, [udp_x]
    add eax, ecx
    mov ebx, [udp_h]
    sub ebx, 14
    sar ebx, 1
    add ebx, [udp_y]
    mov edi, [udp_fg]
    call gfx_draw_string

.mark:
    mov eax, [udp_x]
    mov ebx, [udp_y]
    mov ecx, [udp_w]
    mov edx, [udp_h]
    call gfx_mark_dirty
.done:
    mov dword [ui_prog_label_arg], 0
    popad
    ret

; ----------------------------------------------------------------------------
; Floating System Transfer Toast API
; ----------------------------------------------------------------------------
; ui_progress_begin: ESI=title, EDI=detail, EAX=total
ui_progress_begin:
    pushad
    mov [prog_total], eax
    mov dword [prog_cur], 0
    mov eax, [pit_ticks]
    mov [prog_start_tick], eax
    mov [prog_last_tick], eax
    sub dword [prog_last_tick], 20      ; force first update to paint immediately

    push edi
    mov edi, prog_title_buf
    mov ecx, 47
    test esi, esi
    jz .no_t
    call sys_copy_bounded
    jmp .t_ok
.no_t:
    mov esi, str_prog_def_t
    call sys_copy_bounded
.t_ok:
    pop esi
    mov edi, prog_detail_buf
    mov ecx, 63
    test esi, esi
    jz .no_d
    call sys_copy_bounded
    jmp .d_ok
.no_d:
    mov byte [edi], 0
.d_ok:
    mov byte [prog_active], 1
    call ui_progress_paint_card
    popad
    ret

; ui_progress_update: EAX=current, EBX=total (0 keeps/indeterminate), ESI=detail or 0
ui_progress_update:
    pushad
    cmp byte [prog_active], 1
    jne .up_done
    mov [prog_cur], eax
    mov [prog_total], ebx
    test esi, esi
    jz .same_d
    mov edi, prog_detail_buf
    mov ecx, 63
    call sys_copy_bounded
.same_d:
    ; Throttle repaints to ~60 ms unless complete or first tick
    mov eax, [pit_ticks]
    mov ecx, eax
    sub ecx, [prog_last_tick]
    cmp ecx, 6
    jae .do_paint
    mov edx, [prog_total]
    test edx, edx
    jz .up_done
    cmp [prog_cur], edx
    jb .up_done
.do_paint:
    mov [prog_last_tick], eax
    call ui_progress_paint_card
.up_done:
    popad
    ret

; ui_progress_end: closes toast & triggers desktop redraw
ui_progress_end:
    pushad
    cmp byte [prog_active], 0
    je .pe_done
    mov byte [prog_active], 0
    mov byte [gui_full_dirty], 1
.pe_done:
    popad
    ret

; Called from gui_render_scene if prog_active == 1
ui_progress_draw_overlay:
    cmp byte [prog_active], 1
    jne .pdo_done
    call ui_progress_draw_card_bb
.pdo_done:
    ret

; Paint card into BACKBUF and immediately dirty-blit only the card rect!
ui_progress_paint_card:
    pushad
    call ui_progress_draw_card_bb
    call gfx_present_dirty
    popad
    ret

ui_progress_draw_card_bb:
    pushad
    ; Card size: 392 x 86 centered horizontally, 16 px above bottom taskbar
    mov ecx, 392
    mov edx, 86
    mov eax, [screen_w]
    sub eax, ecx
    shr eax, 1
    mov ebx, [screen_h]
    sub ebx, TASKBAR_H + 16
    sub ebx, edx
    mov [pc_x], eax
    mov [pc_y], ebx

    ; Card frame
    mov esi, 0x00111827
    call gfx_fill_rect
    mov esi, 0x0038BDF8
    call gfx_rect_outline

    ; Accent top bar (2 px)
    mov edx, 2
    call gfx_fill_rect

    ; Title
    add eax, 12
    add ebx, 10
    mov esi, prog_title_buf
    mov edi, 0x00F1F5F9
    call gfx_draw_string_bold

    ; Detail
    add ebx, 18
    mov esi, prog_detail_buf
    mov edi, 0x0094A3B8
    mov ecx, 46
    call gfx_draw_string_trunc

    ; Progress bar (368 x 18)
    mov eax, [pc_x]
    add eax, 12
    mov ebx, [pc_y]
    add ebx, 48
    mov ecx, 368
    mov edx, 18
    mov esi, [prog_cur]
    mov edi, [prog_total]
    mov dword [ui_prog_label_arg], 0
    call ui_draw_progress

    ; Bottom stats line: "cur KB / tot KB   rate KB/s"
    mov edi, prog_stat_buf
    mov eax, [prog_cur]
    shr eax, 10
    call fmt_dec
    mov esi, prog_stat_buf
    call str_len
    add edi, eax
    mov esi, str_prog_kb
    call copy_z_adv
    cmp dword [prog_total], 0
    je .no_tot_s
    mov esi, str_prog_sl
    call copy_z_adv
    mov eax, [prog_total]
    shr eax, 10
    call fmt_dec
    push edi
    mov esi, edi
    call str_len
    pop edi
    add edi, eax
    mov esi, str_prog_kb
    call copy_z_adv
.no_tot_s:
    ; Compute KB/s = (cur / 1024) * 100 / max(1, elapsed_ticks)
    mov ecx, [pit_ticks]
    sub ecx, [prog_start_tick]
    cmp ecx, 10
    jb .draw_stat
    mov esi, str_prog_sp
    call copy_z_adv
    mov eax, [prog_cur]
    shr eax, 10
    mov ebx, 100
    mul ebx
    div ecx
    call fmt_dec
    push edi
    mov esi, edi
    call str_len
    pop edi
    add edi, eax
    mov esi, str_prog_kbs
    call copy_z_adv
.draw_stat:
    mov byte [edi], 0
    mov eax, [pc_x]
    add eax, 12
    mov ebx, [pc_y]
    add ebx, 69
    mov esi, prog_stat_buf
    mov edi, 0x0064748B
    call gfx_draw_string

    ; Mark entire card dirty
    mov eax, [pc_x]
    mov ebx, [pc_y]
    mov ecx, 392
    mov edx, 86
    call gfx_mark_dirty
    popad
    ret

; --- Progress State ---
ui_prog_label_arg: dd 0
prog_active:       db 0
prog_cur:          dd 0
prog_total:        dd 0
prog_start_tick:   dd 0
prog_last_tick:    dd 0
udp_x:             dd 0
udp_y:             dd 0
udp_w:             dd 0
udp_h:             dd 0
udp_iw:            dd 0
udp_cur:           dd 0
udp_tot:           dd 0
udp_pct:           dd 0
udp_track:         dd 0
udp_border:        dd 0
udp_fill1:         dd 0
udp_fill2:         dd 0
udp_fg:            dd 0
pc_x:              dd 0
pc_y:              dd 0
udp_pct_buf:       times 16 db 0
prog_title_buf:    times 48 db 0
prog_detail_buf:   times 64 db 0
prog_stat_buf:     times 64 db 0
str_prog_def_t:    db "Transferring...", 0
str_prog_kb:       db " KB", 0
str_prog_sl:       db " / ", 0
str_prog_sp:       db "  |  ", 0
str_prog_kbs:      db " KB/s", 0
