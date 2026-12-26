; ============================================================================
; HackOS Kernel - Complete Notepad Text Editor (v0.10)
; ============================================================================
; Features:
;   - 64 KB text buffer (NOTE_BUF_ADDR), 64 KB clipboard, 64 KB undo/redo
;   - Full cursor navigation (arrows, Home/End, Ctrl+Home/End, PgUp/PgDn)
;   - Keyboard (Shift+Nav, Ctrl+A) and mouse/stylus drag text selection
;   - Cut / Copy / Paste / Delete / Backspace / Tab / Enter / RTC timestamp
;   - Single-step Undo/Redo with typing & deletion grouping
;   - Word wrap toggle (Ctrl+W) & line numbers gutter toggle
;   - Inline Find & Replace bar (Ctrl+F, Ctrl+R/H, Ctrl+G, case toggle, All)
;   - Inline Go To Line bar (Ctrl+L or click "Ln X, Col Y" in status bar)
;   - Inline HackFS Open picker (Ctrl+O) & Save As bar + Save (Ctrl+S)
;   - Clickable & draggable vertical scrollbar + horizontal scrolling
;   - Live dirty flag (*) in window title bar & status bar
;   - Theme-aware Cyber 3.11 / Classic 3.11 colors via thm_* variables
; ============================================================================

NOTE_MODE_EDIT   equ 0
NOTE_MODE_SAVEAS equ 1
NOTE_MODE_OPEN   equ 2
NOTE_MODE_FIND   equ 3
NOTE_MODE_GOTO   equ 4

NOTE_LINE_H      equ 18
NOTE_TOOLBAR_H   equ 28
NOTE_STATUS_H    equ 22
NOTE_SB_W        equ 14
NOTE_GUTTER_STD  equ 44
NOTE_OPEN_ROWS   equ 5
NOTE_FIND_MAX    equ 60
NOTE_FN_MAX      equ 31
NOTE_NO_ANCHOR   equ 0xFFFFFFFF

; ----------------------------------------------------------------------------
; note_init: initializes Notepad buffers, defaults, and welcome document
; ----------------------------------------------------------------------------
note_init:
    pushad
    mov byte [note_wrap], 1
    mov byte [note_show_linenos], 1
    mov byte [note_mode], NOTE_MODE_EDIT
    mov byte [note_drag_mode], 0
    mov byte [note_dirty], 0
    mov byte [note_find_focus], 0
    mov byte [note_find_case], 0
    mov byte [note_undo_valid], 0
    mov byte [note_undo_group], 0
    mov dword [note_undo_len], 0
    mov dword [note_undo_cursor], 0
    mov dword [note_clip_len], 0
    mov dword [note_cursor], 0
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    mov dword [note_scroll_line], 0
    mov dword [note_scroll_col], 0
    mov dword [note_open_scroll], 0
    mov dword [note_in_len], 0
    mov byte [note_in_buf], 0
    mov dword [note_find_len], 0
    mov byte [note_find_buf], 0
    mov dword [note_repl_len], 0
    mov byte [note_repl_buf], 0

    ; Default filename "notes.txt"
    mov esi, str_nt_def_file
    mov edi, note_filename
    call copy_z_adv
    mov byte [edi], 0
    sub edi, note_filename
    mov [note_fn_len], edi

    ; Copy default welcome text into NOTE_BUF_ADDR
    mov esi, str_nt_welcome
    mov edi, NOTE_BUF_ADDR
    xor ecx, ecx
.cp:
    lodsb
    test al, al
    jz .cp_done
    mov [edi], al
    inc edi
    inc ecx
    jmp .cp
.cp_done:
    mov byte [edi], 0
    mov [note_len], ecx

    ; Clear clipboard/undo first byte
    mov byte [NOTE_CLIP_ADDR], 0
    mov byte [NOTE_UNDO_ADDR], 0

    ; Initial status & title
    mov esi, str_nt_st_ready
    call note_set_status
    call note_update_title
    popad
    ret

; ----------------------------------------------------------------------------
; note_set_status: copies NUL-terminated ESI into note_status_buf (max 79 B)
; ----------------------------------------------------------------------------
note_set_status:
    pushad
    mov edi, note_status_buf
    mov ecx, 79
.l:
    lodsb
    test al, al
    jz .d
    mov [edi], al
    inc edi
    dec ecx
    jnz .l
.d:
    mov byte [edi], 0
    popad
    ret

; ----------------------------------------------------------------------------
; note_update_title: formats "Notepad - [*]filename" into note_win_title
; ----------------------------------------------------------------------------
note_update_title:
    pushad
    mov edi, note_win_title
    mov esi, str_nt_title_pfx
    call copy_z_adv
    cmp byte [note_dirty], 1
    jne .fn
    mov byte [edi], '*'
    inc edi
.fn:
    mov esi, note_filename
    cmp byte [esi], 0
    jne .cp_fn
    mov esi, str_nt_def_file
.cp_fn:
    mov ecx, 32
.fl:
    lodsb
    test al, al
    jz .done
    mov [edi], al
    inc edi
    dec ecx
    jnz .fl
.done:
    mov byte [edi], 0
    popad
    ret

; ----------------------------------------------------------------------------
; note_calc_layout: reads WIN_NOTEPAD live rect from win_table
; ----------------------------------------------------------------------------
note_calc_layout:
    pushad
    mov esi, win_table + WIN_NOTEPAD * WIN_STRUCT_SZ
    mov eax, [esi + WF_X]
    add eax, WIN_FRAME
    mov [note_wx], eax
    mov eax, [esi + WF_Y]
    add eax, WIN_CLIENT_DY
    mov [note_wy], eax

    mov eax, [esi + WF_W]
    sub eax, WIN_FRAME * 2
    cmp eax, 160
    jge .cw_ok
    mov eax, 160
.cw_ok:
    mov [note_cw], eax

    mov eax, [esi + WF_H]
    sub eax, WIN_CLIENT_DY + WIN_FRAME
    cmp eax, 100
    jge .ch_ok
    mov eax, 100
.ch_ok:
    mov [note_ch], eax

    ; Sub-bar height based on note_mode
    xor eax, eax
    mov bl, [note_mode]
    cmp bl, NOTE_MODE_SAVEAS
    jne .m_open
    mov eax, 28
    jmp .sub_ok
.m_open:
    cmp bl, NOTE_MODE_OPEN
    jne .m_find
    mov eax, 128
    jmp .sub_ok
.m_find:
    cmp bl, NOTE_MODE_FIND
    jne .m_goto
    mov eax, 56
    jmp .sub_ok
.m_goto:
    cmp bl, NOTE_MODE_GOTO
    jne .sub_ok
    mov eax, 28
.sub_ok:
    mov [note_sub_h], eax

    mov eax, NOTE_TOOLBAR_H
    add eax, [note_sub_h]
    mov [note_vp_y], eax

    mov ebx, [note_ch]
    sub ebx, NOTE_STATUS_H
    sub ebx, eax
    cmp ebx, NOTE_LINE_H
    jge .vh_ok
    mov ebx, NOTE_LINE_H
.vh_ok:
    mov [note_vp_h], ebx

    xor eax, eax
    cmp byte [note_show_linenos], 1
    jne .gw_ok
    mov eax, NOTE_GUTTER_STD
.gw_ok:
    mov [note_gutter_w], eax

    mov ebx, [note_cw]
    sub ebx, NOTE_SB_W
    mov [note_sb_x], ebx

    add eax, 4
    mov [note_text_x], eax

    sub ebx, eax
    sub ebx, 4
    sar ebx, 3
    cmp ebx, 8
    jge .tc_ok
    mov ebx, 8
.tc_ok:
    mov [note_text_cols], ebx

    mov eax, [note_vp_h]
    sub eax, 4
    cmp eax, NOTE_LINE_H
    jge .vr_div
    mov dword [note_vis_rows], 1
    jmp .done
.vr_div:
    xor edx, edx
    mov ecx, NOTE_LINE_H
    div ecx
    cmp eax, 1
    jge .vr_ok
    mov eax, 1
.vr_ok:
    mov [note_vis_rows], eax
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; note_next_vline: single source of truth for wrapping & tab expansion
; Input:  ESI = start_off (0..note_len), ECX = wrap_cols (or 0x7FFFFFFF)
; Output:
;   note_vl_start       = start_off
;   note_vl_end         = exclusive end offset of visible text on this line
;   note_vl_next        = start offset of next visual line
;   note_vl_nl          = 1 if ended by '\n', 0 otherwise
;   note_vl_eof         = 1 if ended at EOF ('\0'), 0 otherwise
;   note_vl_has_more    = 1 if another visual line follows this one
; ----------------------------------------------------------------------------
note_next_vline:
    push eax
    push ebx
    push ecx
    push edx
    push edi

    mov [note_vl_start], esi
    mov edi, esi                        ; pos
    xor ebx, ebx                        ; vcol = 0
    mov edx, 0                          ; last_space_after = 0 (<= start means none)
    mov byte [note_vl_nl], 0
    mov byte [note_vl_eof], 0
    mov byte [note_vl_has_more], 0

.scan:
    cmp edi, [note_len]
    jae .hit_eof
    mov al, [NOTE_BUF_ADDR + edi]
    test al, al
    jz .hit_eof
    cmp al, 10
    je .hit_nl

    ; Glyph width: tab = 4 - (vcol & 3), else 1
    mov eax, 1
    cmp byte [NOTE_BUF_ADDR + edi], 9
    jne .w_ok
    mov eax, ebx
    and eax, 3
    neg eax
    add eax, 4
.w_ok:
    ; Wrap check (only when wrap enabled and vcol > 0)
    cmp byte [note_wrap], 1
    jne .no_wrap
    test ebx, ebx
    jz .no_wrap
    push eax
    add eax, ebx
    cmp eax, ecx
    pop eax
    ja .do_wrap
.no_wrap:
    ; Record space/tab break opportunity
    push eax
    mov al, [NOTE_BUF_ADDR + edi]
    cmp al, ' '
    je .mark_sp
    cmp al, 9
    je .mark_sp
    jmp .sp_done
.mark_sp:
    lea edx, [edi + 1]
.sp_done:
    pop eax
    add ebx, eax
    inc edi
    jmp .scan

.do_wrap:
    cmp edx, esi
    jbe .hard_wrap
    mov [note_vl_end], edx
    mov [note_vl_next], edx
    mov byte [note_vl_has_more], 1
    jmp .done
.hard_wrap:
    mov [note_vl_end], edi
    mov [note_vl_next], edi
    mov byte [note_vl_has_more], 1
    jmp .done

.hit_nl:
    mov [note_vl_end], edi
    lea eax, [edi + 1]
    mov [note_vl_next], eax
    mov byte [note_vl_nl], 1
    mov byte [note_vl_has_more], 1      ; even at EOF, trailing '\n' yields empty line
    jmp .done

.hit_eof:
    mov [note_vl_end], edi
    mov [note_vl_next], edi
    mov byte [note_vl_eof], 1
    mov byte [note_vl_has_more], 0

.done:
    pop edi
    pop edx
    pop ecx
    pop ebx
    pop eax
    ret

; Helper: returns wrap_cols in ECX (note_text_cols if wrap==1 else 0x7FFFFFFF)
note_get_wrap_cols:
    mov ecx, 0x7FFFFFFF
    cmp byte [note_wrap], 1
    jne .d
    mov ecx, [note_text_cols]
.d:
    ret

; Helper: compute vcol of target_off (EAX) within visual line starting at note_vl_start
; Returns EAX = vcol
note_vcol_in_line:
    push ebx
    push ecx
    push esi
    mov ebx, eax                        ; target_off
    mov esi, [note_vl_start]
    xor eax, eax                        ; vcol
.l:
    cmp esi, ebx
    jae .d
    cmp esi, [note_vl_end]
    jae .d
    cmp byte [NOTE_BUF_ADDR + esi], 9
    jne .c1
    mov ecx, eax
    and ecx, 3
    neg ecx
    add ecx, 4
    add eax, ecx
    jmp .nx
.c1:
    inc eax
.nx:
    inc esi
    jmp .l
.d:
    pop esi
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; note_compute_cursor_info: single pass over visual lines
; Computes note_cur_vline, note_cur_vcol, note_cur_log_line (1-based),
; note_cur_log_col (1-based), note_total_vlines
; ----------------------------------------------------------------------------
note_compute_cursor_info:
    pushad
    call note_get_wrap_cols
    xor esi, esi                        ; offset
    xor edx, edx                        ; vline_idx
    mov ebp, 1                          ; log_line (1-based)
    mov byte [note_ci_found], 0
    mov dword [note_cur_vline], 0
    mov dword [note_cur_vcol], 0
    mov dword [note_cur_log_line], 1
    mov dword [note_cur_log_col], 1

.loop:
    call note_next_vline

    ; Check if note_cursor belongs to this visual line
    cmp byte [note_ci_found], 1
    je .after_chk
    mov eax, [note_cursor]
    cmp eax, [note_vl_start]
    jb .after_chk
    cmp byte [note_vl_nl], 1
    je .incl_end
    cmp byte [note_vl_eof], 1
    je .incl_end
    ; Wrapped line: [start .. end)
    cmp eax, [note_vl_end]
    jae .after_chk
    jmp .found
.incl_end:
    ; Hard newline or EOF line: [start .. end]
    cmp eax, [note_vl_end]
    ja .after_chk
.found:
    mov byte [note_ci_found], 1
    mov [note_cur_vline], edx
    mov [note_cur_log_line], ebp
    call note_vcol_in_line
    mov [note_cur_vcol], eax
    inc eax
    mov [note_cur_log_col], eax
    ; Compute exact 1-based logical column from start of logical line
    push esi
    push ebx
    mov esi, [note_cursor]
.back_nl:
    test esi, esi
    jz .got_lstart
    cmp byte [NOTE_BUF_ADDR + esi - 1], 10
    je .got_lstart
    dec esi
    jmp .back_nl
.got_lstart:
    xor ebx, ebx
.lc_fwd:
    cmp esi, [note_cursor]
    jae .lc_done
    cmp byte [NOTE_BUF_ADDR + esi], 9
    jne .lc_1
    mov eax, ebx
    and eax, 3
    neg eax
    add eax, 4
    add ebx, eax
    jmp .lc_nx
.lc_1:
    inc ebx
.lc_nx:
    inc esi
    jmp .lc_fwd
.lc_done:
    inc ebx
    mov [note_cur_log_col], ebx
    pop ebx
    pop esi

.after_chk:
    inc edx
    cmp byte [note_vl_nl], 1
    jne .no_inc_log
    inc ebp
.no_inc_log:
    cmp byte [note_vl_has_more], 1
    jne .done
    mov esi, [note_vl_next]
    jmp .loop

.done:
    mov [note_total_vlines], edx
    popad
    ret

; ----------------------------------------------------------------------------
; note_ensure_visible: clamps scroll_line & scroll_col to keep cursor visible
; ----------------------------------------------------------------------------
note_ensure_visible:
    pushad
    call note_calc_layout
    call note_compute_cursor_info

    ; Vertical scroll
    mov eax, [note_cur_vline]
    cmp eax, [note_scroll_line]
    jge .v_chk_bot
    mov [note_scroll_line], eax
    jmp .v_clamp
.v_chk_bot:
    mov ebx, [note_scroll_line]
    add ebx, [note_vis_rows]
    dec ebx
    cmp eax, ebx
    jle .v_clamp
    sub eax, [note_vis_rows]
    inc eax
    mov [note_scroll_line], eax
.v_clamp:
    mov eax, [note_total_vlines]
    sub eax, [note_vis_rows]
    jge .vmax_ok
    xor eax, eax
.vmax_ok:
    cmp [note_scroll_line], eax
    jle .vlo_ok
    mov [note_scroll_line], eax
.vlo_ok:
    cmp dword [note_scroll_line], 0
    jge .h_chk
    mov dword [note_scroll_line], 0

    ; Horizontal scroll (forced 0 when wrapped)
.h_chk:
    cmp byte [note_wrap], 1
    jne .h_unwrap
    mov dword [note_scroll_col], 0
    jmp .done
.h_unwrap:
    mov eax, [note_cur_vcol]
    cmp eax, [note_scroll_col]
    jge .h_chk_r
    mov [note_scroll_col], eax
    jmp .h_lo
.h_chk_r:
    mov ebx, [note_scroll_col]
    add ebx, [note_text_cols]
    dec ebx
    cmp eax, ebx
    jle .h_lo
    sub eax, [note_text_cols]
    inc eax
    mov [note_scroll_col], eax
.h_lo:
    cmp dword [note_scroll_col], 0
    jge .done
    mov dword [note_scroll_col], 0
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; note_offset_for_vline_col: EAX=target_vline, EBX=target_vcol -> EAX=offset
; ----------------------------------------------------------------------------
note_offset_for_vline_col:
    push ebx
    push ecx
    push edx
    push esi
    push edi

    mov edi, eax                        ; target_vline
    test edi, edi
    jge .tv_ok
    xor edi, edi
.tv_ok:
    mov edx, ebx                        ; target_vcol
    test edx, edx
    jge .tc_ok
    xor edx, edx
.tc_ok:
    call note_get_wrap_cols
    xor esi, esi                        ; offset
    xor eax, eax                        ; current vline
.walk:
    call note_next_vline
    cmp eax, edi
    je .found_line
    cmp byte [note_vl_has_more], 1
    jne .found_line                     ; clamp to last visual line
    inc eax
    mov esi, [note_vl_next]
    jmp .walk

.found_line:
    ; Max cursor offset allowed on this line
    mov ecx, [note_vl_end]
    cmp byte [note_vl_nl], 1
    je .max_ok
    cmp byte [note_vl_eof], 1
    je .max_ok
    cmp ecx, [note_vl_start]
    jbe .max_ok
    dec ecx
.max_ok:
    mov esi, [note_vl_start]
    xor eax, eax                        ; current vcol
.col_walk:
    cmp esi, ecx
    jae .cw_done
    cmp eax, edx
    jae .cw_done
    cmp byte [NOTE_BUF_ADDR + esi], 9
    jne .cw_1
    mov ebx, eax
    and ebx, 3
    neg ebx
    add ebx, 4
    add eax, ebx
    jmp .cw_nx
.cw_1:
    inc eax
.cw_nx:
    inc esi
    jmp .col_walk
.cw_done:
    mov eax, esi
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; note_get_sel: returns CF=1 and EAX=start, EBX=end (start < end) if active
; ----------------------------------------------------------------------------
note_get_sel:
    mov eax, [note_sel_anchor]
    cmp eax, NOTE_NO_ANCHOR
    je .none
    mov ebx, [note_cursor]
    cmp eax, ebx
    je .none
    jl .ok
    xchg eax, ebx
.ok:
    stc
    ret
.none:
    clc
    ret

; ----------------------------------------------------------------------------
; note_push_undo: snapshots NOTE_BUF_ADDR -> NOTE_UNDO_ADDR
; ----------------------------------------------------------------------------
note_push_undo:
    pushad
    mov ecx, [note_len]
    mov [note_undo_len], ecx
    mov eax, [note_cursor]
    mov [note_undo_cursor], eax
    mov byte [note_undo_valid], 1
    inc ecx                             ; include NUL
    shr ecx, 2
    inc ecx
    cmp ecx, NOTE_MAX / 4
    jbe .cnt_ok
    mov ecx, NOTE_MAX / 4
.cnt_ok:
    mov esi, NOTE_BUF_ADDR
    mov edi, NOTE_UNDO_ADDR
    cld
    rep movsd
    popad
    ret

; ----------------------------------------------------------------------------
; note_do_undo: swaps live buffer & undo snapshot (supports Undo <-> Redo!)
; ----------------------------------------------------------------------------
note_do_undo:
    pushad
    cmp byte [note_undo_valid], 1
    jne .no_undo
    mov byte [note_undo_group], 0
    mov ecx, [note_len]
    cmp ecx, [note_undo_len]
    jae .mx_ok
    mov ecx, [note_undo_len]
.mx_ok:
    inc ecx
    shr ecx, 2
    inc ecx
    cmp ecx, NOTE_MAX / 4
    jbe .cnt_ok
    mov ecx, NOTE_MAX / 4
.cnt_ok:
    mov esi, NOTE_BUF_ADDR
    mov edi, NOTE_UNDO_ADDR
.swap_l:
    mov eax, [esi]
    mov ebx, [edi]
    mov [esi], ebx
    mov [edi], eax
    add esi, 4
    add edi, 4
    dec ecx
    jnz .swap_l

    mov eax, [note_len]
    mov ebx, [note_undo_len]
    mov [note_len], ebx
    mov [note_undo_len], eax

    mov eax, [note_cursor]
    mov ebx, [note_undo_cursor]
    cmp ebx, [note_len]
    jbe .c_ok
    mov ebx, [note_len]
.c_ok:
    mov [note_cursor], ebx
    mov [note_undo_cursor], eax
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    mov byte [note_dirty], 1
    call note_update_title
    mov esi, str_nt_st_undo
    call note_set_status
    call note_ensure_visible
    popad
    ret
.no_undo:
    mov esi, str_nt_st_noundo
    call note_set_status
    popad
    ret

; ----------------------------------------------------------------------------
; note_insert_bytes: ESI=src, ECX=count -> inserts at note_cursor
; ----------------------------------------------------------------------------
note_insert_bytes:
    pushad
    test ecx, ecx
    jz .done
    mov eax, NOTE_MAX - 1
    sub eax, [note_len]
    jbe .full
    cmp ecx, eax
    jbe .cnt_ok
    mov ecx, eax
.cnt_ok:
    ; Shift tail [note_cursor .. note_len] right by ECX bytes (backward copy!)
    mov edx, [note_len]
    sub edx, [note_cursor]
    inc edx                             ; include trailing NUL
    push esi
    push ecx
    mov esi, NOTE_BUF_ADDR
    add esi, [note_len]
    mov edi, esi
    add edi, ecx
    mov ecx, edx
    std
    rep movsb
    cld
    pop ecx
    pop esi

    ; Copy inserted bytes into hole
    mov edi, NOTE_BUF_ADDR
    add edi, [note_cursor]
    push ecx
    rep movsb
    pop ecx

    add [note_len], ecx
    add [note_cursor], ecx
    mov eax, [note_len]
    mov byte [NOTE_BUF_ADDR + eax], 0
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    mov byte [note_dirty], 1
    call note_update_title
    popad
    ret
.full:
    mov esi, str_nt_st_full
    call note_set_status
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; note_delete_range: EAX=start, EBX=end (start < end)
; ----------------------------------------------------------------------------
note_delete_range:
    pushad
    cmp eax, ebx
    jae .done
    cmp ebx, [note_len]
    jbe .end_ok
    mov ebx, [note_len]
.end_ok:
    mov ecx, [note_len]
    sub ecx, ebx
    inc ecx                             ; include trailing NUL
    mov esi, NOTE_BUF_ADDR
    add esi, ebx
    mov edi, NOTE_BUF_ADDR
    add edi, eax
    cld
    rep movsb

    sub ebx, eax
    sub [note_len], ebx
    mov [note_cursor], eax
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    mov byte [note_dirty], 1
    call note_update_title
.done:
    popad
    ret

; Helper: deletes active selection if any (returns CF=1 if deleted)
note_delete_selection:
    call note_get_sel
    jnc .none
    call note_delete_range
    stc
    ret
.none:
    clc
    ret

; ----------------------------------------------------------------------------
; Clipboard: note_do_copy, note_do_cut, note_do_paste
; (If no selection, Copy/Cut operate on the current logical line.)
; ----------------------------------------------------------------------------
note_get_sel_or_line:
    call note_get_sel
    jc .d
    mov eax, [note_cursor]
.bk:
    test eax, eax
    jz .fd_start
    cmp byte [NOTE_BUF_ADDR + eax - 1], 10
    je .fd_start
    dec eax
    jmp .bk
.fd_start:
    mov ebx, [note_cursor]
.fd:
    cmp ebx, [note_len]
    jae .d_chk
    cmp byte [NOTE_BUF_ADDR + ebx], 10
    jne .fd_nx
    inc ebx                             ; include '\n'
    jmp .d_chk
.fd_nx:
    inc ebx
    jmp .fd
.d_chk:
    cmp eax, ebx
    jb .d
    clc
    ret
.d:
    stc
    ret

note_do_copy:
    pushad
    call note_get_sel_or_line
    jnc .done
    mov ecx, ebx
    sub ecx, eax
    cmp ecx, NOTE_MAX - 1
    jbe .cl_ok
    mov ecx, NOTE_MAX - 1
.cl_ok:
    mov esi, NOTE_BUF_ADDR
    add esi, eax
    mov edi, NOTE_CLIP_ADDR
    push ecx
    cld
    rep movsb
    pop ecx
    mov byte [edi], 0
    mov [note_clip_len], ecx

    ; Status: "Copied N B"
    mov edi, note_status_buf
    mov esi, str_nt_st_copied
    call copy_z_adv
    mov eax, ecx
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_nt_st_bytes
    call copy_z_adv
    mov byte [edi], 0
.done:
    popad
    ret

note_do_cut:
    pushad
    call note_get_sel_or_line
    jnc .done
    mov [note_tmp_a], eax
    mov [note_tmp_b], ebx
    call note_push_undo
    mov byte [note_undo_group], 0
    call note_do_copy
    mov eax, [note_tmp_a]
    mov ebx, [note_tmp_b]
    call note_delete_range
    mov esi, str_nt_st_cut
    call note_set_status
    call note_ensure_visible
.done:
    popad
    ret

note_do_paste:
    pushad
    mov ecx, [note_clip_len]
    test ecx, ecx
    jz .empty
    call note_push_undo
    mov byte [note_undo_group], 0
    call note_delete_selection
    mov esi, NOTE_CLIP_ADDR
    mov ecx, [note_clip_len]
    call note_insert_bytes
    mov esi, str_nt_st_paste
    call note_set_status
    call note_ensure_visible
    popad
    ret
.empty:
    mov esi, str_nt_st_clip0
    call note_set_status
    popad
    ret

; ----------------------------------------------------------------------------
; File Operations: note_open_file, note_load_from_fs, note_new_named,
;                  note_do_new, note_do_save, note_insert_datetime
; ----------------------------------------------------------------------------
; note_open_file: ESI = filename (NUL-terminated). Aliasing-safe!
; Output: CF=1 on success, CF=0 on error. Does NOT change window focus.
note_open_file:
    pushad
    ; Copy filename into scratch first in case ESI aliases note_in_buf/note_filename
    mov edi, note_tmp_name
    mov ecx, NOTE_FN_MAX
.cfn:
    lodsb
    test al, al
    jz .cfn_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .cfn
.cfn_d:
    mov byte [edi], 0
    cmp byte [note_tmp_name], 0
    je .fail

    mov esi, note_tmp_name
    mov edi, NOTE_BUF_ADDR
    mov ecx, NOTE_MAX - 1
    call fs_read_file
    jnc .fail

    ; Strip any '\r' bytes in-place (keep '\n')
    mov esi, NOTE_BUF_ADDR
    mov edi, NOTE_BUF_ADDR
    mov ecx, eax
    xor edx, edx
.strip:
    test ecx, ecx
    jz .strip_d
    lodsb
    dec ecx
    cmp al, 13
    je .strip
    mov [edi], al
    inc edi
    inc edx
    jmp .strip
.strip_d:
    mov byte [edi], 0
    mov [note_len], edx

    ; Commit filename
    mov esi, note_tmp_name
    mov edi, note_filename
    call copy_z_adv
    mov byte [edi], 0
    sub edi, note_filename
    mov [note_fn_len], edi

    mov dword [note_cursor], 0
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    mov dword [note_scroll_line], 0
    mov dword [note_scroll_col], 0
    mov byte [note_dirty], 0
    mov byte [note_undo_valid], 0
    mov byte [note_undo_group], 0
    mov byte [note_mode], NOTE_MODE_EDIT
    call note_update_title

    ; Format "Opened <name> (<len> B)"
    mov edi, note_status_buf
    mov esi, str_nt_st_opened
    call copy_z_adv
    mov esi, note_filename
    call copy_z_adv
    mov byte [edi], ' '
    mov byte [edi + 1], '('
    add edi, 2
    mov eax, [note_len]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_nt_st_b_end
    call copy_z_adv
    mov byte [edi], 0
    call note_ensure_visible
    popad
    stc
    ret
.fail:
    mov esi, str_nt_st_oerr
    call note_set_status
    popad
    clc
    ret

note_load_from_fs:
    push esi
    mov esi, str_nt_def_file
    call note_open_file
    pop esi
    ret

; note_new_named: clears buffer and sets filename to ESI
note_new_named:
    pushad
    mov edi, note_tmp_name
    mov ecx, NOTE_FN_MAX
.cp:
    lodsb
    test al, al
    jz .cp_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .cp
.cp_d:
    mov byte [edi], 0
    call note_push_undo
    mov byte [note_undo_group], 0
    mov byte [NOTE_BUF_ADDR], 0
    mov dword [note_len], 0
    mov dword [note_cursor], 0
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    mov dword [note_scroll_line], 0
    mov dword [note_scroll_col], 0
    mov byte [note_dirty], 0
    mov byte [note_mode], NOTE_MODE_EDIT

    mov esi, note_tmp_name
    cmp byte [esi], 0
    jne .has_n
    mov esi, str_nt_def_file
.has_n:
    mov edi, note_filename
    call copy_z_adv
    mov byte [edi], 0
    sub edi, note_filename
    mov [note_fn_len], edi

    call note_update_title
    mov edi, note_status_buf
    mov esi, str_nt_st_newf
    call copy_z_adv
    mov esi, note_filename
    call copy_z_adv
    mov byte [edi], 0
    call note_ensure_visible
    popad
    ret

note_do_new:
    pushad
    mov esi, str_nt_def_file
    call note_new_named
    popad
    ret

note_do_save:
    pushad
    cmp byte [fs_mounted], 1
    jne .no_fs
    cmp byte [note_filename], 0
    jne .fn_ok
    mov esi, str_nt_def_file
    mov edi, note_filename
    call copy_z_adv
    mov byte [edi], 0
    sub edi, note_filename
    mov [note_fn_len], edi
.fn_ok:
    mov esi, note_filename
    mov edx, NOTE_BUF_ADDR
    mov ecx, [note_len]
    mov bl, 1
    call fs_write_file
    jnc .save_err
    mov byte [note_dirty], 0
    call note_update_title

    ; Format "Saved <name> (<len> B)"
    mov edi, note_status_buf
    mov esi, str_nt_st_saved
    call copy_z_adv
    mov esi, note_filename
    call copy_z_adv
    mov byte [edi], ' '
    mov byte [edi + 1], '('
    add edi, 2
    mov eax, [note_len]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_nt_st_b_end
    call copy_z_adv
    mov byte [edi], 0
    popad
    stc
    ret
.no_fs:
    mov esi, str_nt_st_nofs
    call note_set_status
    popad
    clc
    ret
.save_err:
    mov esi, str_nt_st_serr
    call note_set_status
    popad
    clc
    ret

note_insert_datetime:
    pushad
    call note_push_undo
    mov byte [note_undo_group], 0
    call note_delete_selection
    mov edi, note_tmp_dt
    mov esi, cal_date_buf
    call copy_z_adv
    mov byte [edi], ' '
    inc edi
    mov esi, cal_clock_buf
    call copy_z_adv
    mov byte [edi], 0
    sub edi, note_tmp_dt
    mov ecx, edi
    mov esi, note_tmp_dt
    call note_insert_bytes
    mov esi, str_nt_st_dt
    call note_set_status
    call note_ensure_visible
    popad
    ret

; ----------------------------------------------------------------------------
; Find & Replace Engine
; ----------------------------------------------------------------------------
; Helper: compares [NOTE_BUF_ADDR + EAX] against note_find_buf (length note_find_len)
; Returns CF=1 on match
note_match_at:
    push eax
    push ebx
    push ecx
    push esi
    push edi
    mov ecx, [note_find_len]
    test ecx, ecx
    jz .no
    mov ebx, eax
    add ebx, ecx
    cmp ebx, [note_len]
    ja .no
    lea esi, [NOTE_BUF_ADDR + eax]
    mov edi, note_find_buf
.ml:
    mov al, [esi]
    mov bl, [edi]
    cmp byte [note_find_case], 1
    je .cmp_b
    cmp al, 'A'
    jb .a_ok
    cmp al, 'Z'
    ja .a_ok
    add al, 32
.a_ok:
    cmp bl, 'A'
    jb .cmp_b
    cmp bl, 'Z'
    ja .cmp_b
    add bl, 32
.cmp_b:
    cmp al, bl
    jne .no
    inc esi
    inc edi
    dec ecx
    jnz .ml
    pop edi
    pop esi
    pop ecx
    pop ebx
    pop eax
    stc
    ret
.no:
    pop edi
    pop esi
    pop ecx
    pop ebx
    pop eax
    clc
    ret

note_find_next:
    pushad
    cmp dword [note_find_len], 0
    je .no_q
    mov eax, [note_cursor]
    call note_get_sel
    jnc .st_ok
    inc eax                             ; advance past start of current match
.st_ok:
    mov [note_tmp_a], eax
    ; Forward pass: [start .. note_len]
.fwd:
    cmp eax, [note_len]
    ja .wrap
    call note_match_at
    jc .found
    inc eax
    jmp .fwd
.wrap:
    xor eax, eax
.fwd2:
    cmp eax, [note_tmp_a]
    jae .not_found
    call note_match_at
    jc .found
    inc eax
    jmp .fwd2
.found:
    mov [note_sel_anchor], eax
    add eax, [note_find_len]
    mov [note_cursor], eax
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    call note_ensure_visible
    mov esi, str_nt_st_found
    call note_set_status
    popad
    stc
    ret
.not_found:
    mov esi, str_nt_st_nf
    call note_set_status
    popad
    clc
    ret
.no_q:
    mov esi, str_nt_st_noq
    call note_set_status
    popad
    clc
    ret

note_find_prev:
    pushad
    cmp dword [note_find_len], 0
    je .no_q
    mov eax, [note_cursor]
    call note_get_sel
    jnc .st_ok
    ; start just before current selection start
.st_ok:
    test eax, eax
    jz .wrap
    dec eax
    mov [note_tmp_a], eax
.bk:
    call note_match_at
    jc .found
    test eax, eax
    jz .wrap_from
    dec eax
    jmp .bk
.wrap:
    mov dword [note_tmp_a], 0
.wrap_from:
    mov eax, [note_len]
    sub eax, [note_find_len]
    jl .not_found
.bk2:
    cmp eax, [note_tmp_a]
    jb .not_found
    call note_match_at
    jc .found
    test eax, eax
    jz .not_found
    dec eax
    jmp .bk2
.found:
    mov [note_sel_anchor], eax
    add eax, [note_find_len]
    mov [note_cursor], eax
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    call note_ensure_visible
    mov esi, str_nt_st_found
    call note_set_status
    popad
    stc
    ret
.not_found:
    mov esi, str_nt_st_nf
    call note_set_status
    popad
    clc
    ret
.no_q:
    mov esi, str_nt_st_noq
    call note_set_status
    popad
    clc
    ret

note_replace_one:
    pushad
    cmp dword [note_find_len], 0
    je .done
    ; If active selection matches query, replace it; else find next first
    call note_get_sel
    jnc .just_find
    mov ecx, ebx
    sub ecx, eax
    cmp ecx, [note_find_len]
    jne .just_find
    call note_match_at
    jnc .just_find

    call note_push_undo
    mov byte [note_undo_group], 0
    call note_delete_range
    mov esi, note_repl_buf
    mov ecx, [note_repl_len]
    call note_insert_bytes
    call note_find_next
    mov esi, str_nt_st_repl
    call note_set_status
    call note_ensure_visible
    popad
    ret
.just_find:
    call note_find_next
.done:
    popad
    ret

note_replace_all:
    pushad
    cmp dword [note_find_len], 0
    je .done
    call note_push_undo
    mov byte [note_undo_group], 0
    xor eax, eax                        ; scan offset
    xor edx, edx                        ; count
.loop:
    cmp eax, [note_len]
    ja .fin
    call note_match_at
    jnc .nx
    push eax
    push edx
    mov ebx, eax
    add ebx, [note_find_len]
    call note_delete_range
    mov esi, note_repl_buf
    mov ecx, [note_repl_len]
    test ecx, ecx
    jz .no_ins
    call note_insert_bytes
.no_ins:
    pop edx
    pop eax
    inc edx
    add eax, [note_repl_len]
    jmp .loop
.nx:
    inc eax
    jmp .loop
.fin:
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    mov edi, note_status_buf
    mov esi, str_nt_st_rall
    call copy_z_adv
    mov eax, edx
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_nt_st_matches
    call copy_z_adv
    mov byte [edi], 0
    call note_ensure_visible
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Navigation Helpers
; ----------------------------------------------------------------------------
note_open_find_mode:
    pushad
    mov [note_find_focus], al
    ; Pre-fill Find box from single-line selection if <= NOTE_FIND_MAX
    call note_get_sel
    jnc .set_mode
    mov ecx, ebx
    sub ecx, eax
    cmp ecx, NOTE_FIND_MAX
    ja .set_mode
    mov esi, NOTE_BUF_ADDR
    add esi, eax
    mov edi, note_find_buf
    xor edx, edx
.pf:
    lodsb
    cmp al, 10
    je .set_mode
    mov [edi], al
    inc edi
    inc edx
    dec ecx
    jnz .pf
    mov byte [edi], 0
    mov [note_find_len], edx
.set_mode:
    mov byte [note_mode], NOTE_MODE_FIND
    call note_calc_layout
    call note_ensure_visible
    popad
    ret

note_open_saveas_mode:
    pushad
    mov esi, note_filename
    mov edi, note_in_buf
    call copy_z_adv
    mov byte [edi], 0
    sub edi, note_in_buf
    mov [note_in_len], edi
    mov byte [note_mode], NOTE_MODE_SAVEAS
    call note_calc_layout
    call note_ensure_visible
    popad
    ret

note_open_picker_mode:
    pushad
    mov byte [note_in_buf], 0
    mov dword [note_in_len], 0
    mov dword [note_open_scroll], 0
    mov byte [note_mode], NOTE_MODE_OPEN
    call note_calc_layout
    call note_ensure_visible
    popad
    ret

note_open_goto_mode:
    pushad
    mov byte [note_in_buf], 0
    mov dword [note_in_len], 0
    mov byte [note_mode], NOTE_MODE_GOTO
    call note_calc_layout
    call note_ensure_visible
    popad
    ret

; Jump to 1-based logical line in EAX
note_goto_line:
    pushad
    cmp eax, 1
    jae .ok
    mov eax, 1
.ok:
    mov ebx, eax                        ; target line
    xor esi, esi                        ; offset
    mov ecx, 1                          ; current line
.l:
    cmp ecx, ebx
    jae .found
    cmp esi, [note_len]
    jae .found
    cmp byte [NOTE_BUF_ADDR + esi], 10
    jne .nx
    inc ecx
.nx:
    inc esi
    jmp .l
.found:
    mov [note_cursor], esi
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    mov byte [note_mode], NOTE_MODE_EDIT
    call note_ensure_visible
    popad
    ret

; Begin/clear selection based on kbd_shift before moving cursor
note_nav_begin:
    cmp byte [kbd_shift], 1
    jne .clear_sel
    cmp dword [note_sel_anchor], NOTE_NO_ANCHOR
    jne .keep
    mov eax, [note_cursor]
    mov [note_sel_anchor], eax
.keep:
    ret
.clear_sel:
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    ret

; Move cursor vertically by signed delta in EAX
note_move_vertical:
    pushad
    push eax
    call note_nav_begin
    call note_compute_cursor_info
    cmp dword [note_goal_col], NOTE_NO_ANCHOR
    jne .gc_ok
    mov ebx, [note_cur_vcol]
    mov [note_goal_col], ebx
.gc_ok:
    pop eax
    add eax, [note_cur_vline]
    mov ebx, [note_goal_col]
    call note_offset_for_vline_col
    mov [note_cursor], eax
    popad
    ret

; ----------------------------------------------------------------------------
; note_handle_key: called from gui_handle_key when WIN_NOTEPAD is active
; ----------------------------------------------------------------------------
note_handle_key:
    pushad
    call note_calc_layout

    mov bl, [note_mode]
    cmp bl, NOTE_MODE_SAVEAS
    je .k_saveas
    cmp bl, NOTE_MODE_OPEN
    je .k_open
    cmp bl, NOTE_MODE_FIND
    je .k_find
    cmp bl, NOTE_MODE_GOTO
    je .k_goto

    ; ---------------- EDIT MODE ----------------
    cmp al, 27                          ; Esc clears selection
    jne .e_ctrls
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    jmp .done

.e_ctrls:
    cmp al, 0x01                        ; Ctrl+A Select All
    jne .e_c
    mov dword [note_sel_anchor], 0
    mov eax, [note_len]
    mov [note_cursor], eax
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    jmp .done
.e_c:
    cmp al, 0x03                        ; Ctrl+C Copy
    jne .e_d
    call note_do_copy
    jmp .done
.e_d:
    cmp al, 0x04                        ; Ctrl+D Insert RTC Date/Time
    jne .e_f
    call note_insert_datetime
    jmp .done
.e_f:
    cmp al, 0x06                        ; Ctrl+F Find
    jne .e_g
    xor al, al
    call note_open_find_mode
    jmp .done
.e_g:
    cmp al, 0x07                        ; Ctrl+G Find Next
    jne .e_l
    call note_find_next
    jmp .done
.e_l:
    cmp al, 0x0C                        ; Ctrl+L Go To Line
    jne .e_n
    call note_open_goto_mode
    jmp .done
.e_n:
    cmp al, 0x0E                        ; Ctrl+N New
    jne .e_o
    call note_do_new
    jmp .done
.e_o:
    cmp al, 0x0F                        ; Ctrl+O Open
    jne .e_r
    call note_open_picker_mode
    jmp .done
.e_r:
    cmp al, 0x12                        ; Ctrl+R Find & Replace (focus Replace)
    jne .e_s
    mov al, 1
    call note_open_find_mode
    jmp .done
.e_s:
    cmp al, 0x13                        ; Ctrl+S Save
    jne .e_v
    call note_do_save
    jmp .done
.e_v:
    cmp al, 0x16                        ; Ctrl+V Paste
    jne .e_w
    call note_do_paste
    jmp .done
.e_w:
    cmp al, 0x17                        ; Ctrl+W Toggle Word Wrap
    jne .e_x
    xor byte [note_wrap], 1
    mov dword [note_scroll_col], 0
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    mov esi, str_nt_st_wrap1
    cmp byte [note_wrap], 1
    je .w_st
    mov esi, str_nt_st_wrap0
.w_st:
    call note_set_status
    call note_ensure_visible
    jmp .done
.e_x:
    cmp al, 0x18                        ; Ctrl+X Cut
    jne .e_z
    call note_do_cut
    jmp .done
.e_z:
    cmp al, 0x1A                        ; Ctrl+Z Undo/Redo
    jne .e_nav
    call note_do_undo
    jmp .done

.e_nav:
    cmp al, 0x81                        ; Left
    jne .e_right
    cmp byte [kbd_shift], 1
    je .left_move
    call note_get_sel
    jnc .left_move
    mov [note_cursor], eax
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    jmp .done
.left_move:
    call note_nav_begin
    cmp dword [note_cursor], 0
    je .nav_fin
    dec dword [note_cursor]
    jmp .nav_fin

.e_right:
    cmp al, 0x82                        ; Right
    jne .e_up
    cmp byte [kbd_shift], 1
    je .right_move
    call note_get_sel
    jnc .right_move
    mov [note_cursor], ebx
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    jmp .done
.right_move:
    call note_nav_begin
    mov eax, [note_cursor]
    cmp eax, [note_len]
    jae .nav_fin
    inc dword [note_cursor]
    jmp .nav_fin

.e_up:
    cmp al, 0x83                        ; Up
    jne .e_down
    mov eax, -1
    call note_move_vertical
    jmp .done

.e_down:
    cmp al, 0x84                        ; Down
    jne .e_pgup
    mov eax, 1
    call note_move_vertical
    jmp .done

.e_pgup:
    cmp al, 0x87                        ; Page Up
    jne .e_pgdn
    mov eax, [note_vis_rows]
    neg eax
    call note_move_vertical
    jmp .done

.e_pgdn:
    cmp al, 0x88                        ; Page Down
    jne .e_home
    mov eax, [note_vis_rows]
    call note_move_vertical
    jmp .done

.e_home:
    cmp al, 0x89                        ; Home / Ctrl+Home
    jne .e_end
    call note_nav_begin
    cmp byte [kbd_ctrl], 1
    jne .home_line
    mov dword [note_cursor], 0
    jmp .nav_fin
.home_line:
    call note_compute_cursor_info
    mov eax, [note_cur_vline]
    xor ebx, ebx
    call note_offset_for_vline_col
    mov [note_cursor], eax
    jmp .nav_fin

.e_end:
    cmp al, 0x8A                        ; End / Ctrl+End
    jne .e_del
    call note_nav_begin
    cmp byte [kbd_ctrl], 1
    jne .end_line
    mov eax, [note_len]
    mov [note_cursor], eax
    jmp .nav_fin
.end_line:
    call note_compute_cursor_info
    mov eax, [note_cur_vline]
    mov ebx, 0x0000FFFF
    call note_offset_for_vline_col
    mov [note_cursor], eax
    jmp .nav_fin

.nav_fin:
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    jmp .done

.e_del:
    cmp al, 0x86                        ; Delete
    jne .e_bs
    cmp byte [note_undo_group], 2
    je .del_go
    call note_push_undo
    mov byte [note_undo_group], 2
.del_go:
    call note_delete_selection
    jc .done
    mov eax, [note_cursor]
    cmp eax, [note_len]
    jae .done
    lea ebx, [eax + 1]
    call note_delete_range
    jmp .done

.e_bs:
    cmp al, 8                           ; Backspace (or Ctrl+H -> Replace)
    jne .e_char
    cmp byte [kbd_ctrl], 1
    jne .bs_real
    mov al, 1
    call note_open_find_mode
    jmp .done
.bs_real:
    cmp byte [note_undo_group], 2
    je .bs_go
    call note_push_undo
    mov byte [note_undo_group], 2
.bs_go:
    call note_delete_selection
    jc .done
    mov eax, [note_cursor]
    test eax, eax
    jz .done
    mov ebx, eax
    dec eax
    call note_delete_range
    jmp .done

.e_char:
    cmp al, 9                           ; Tab
    je .ins_ch
    cmp al, 10                          ; Enter
    je .ins_ch
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
.ins_ch:
    mov [note_tmp_ch], al
    cmp byte [note_undo_group], 1
    je .ins_go
    call note_push_undo
    mov byte [note_undo_group], 1
.ins_go:
    call note_delete_selection
    mov esi, note_tmp_ch
    mov ecx, 1
    call note_insert_bytes
    jmp .done

    ; ---------------- SAVE AS MODE ----------------
.k_saveas:
    cmp al, 27
    je .sub_cancel
    cmp al, 10
    je .sa_commit
    cmp al, 8
    je .in_bs
    cmp al, 32
    jb .done_raw
    cmp al, 126
    ja .done_raw
    mov ecx, [note_in_len]
    cmp ecx, NOTE_FN_MAX
    jae .done_raw
    mov [note_in_buf + ecx], al
    inc ecx
    mov byte [note_in_buf + ecx], 0
    mov [note_in_len], ecx
    jmp .done_raw
.sa_commit:
    cmp dword [note_in_len], 0
    je .sub_cancel
    mov esi, note_in_buf
    mov edi, note_filename
    call copy_z_adv
    mov byte [edi], 0
    sub edi, note_filename
    mov [note_fn_len], edi
    call note_do_save
    mov byte [note_mode], NOTE_MODE_EDIT
    jmp .done

    ; ---------------- OPEN PICKER MODE ----------------
.k_open:
    cmp al, 27
    je .sub_cancel
    cmp al, 10
    je .op_commit
    cmp al, 0x83                        ; Up scroll
    jne .op_dn
    cmp dword [note_open_scroll], 0
    je .done_raw
    dec dword [note_open_scroll]
    jmp .done_raw
.op_dn:
    cmp al, 0x84                        ; Down scroll
    jne .op_bs
    mov eax, [note_open_scroll]
    add eax, NOTE_OPEN_ROWS
    cmp eax, [fs_file_count]
    jae .done_raw
    inc dword [note_open_scroll]
    jmp .done_raw
.op_bs:
    cmp al, 8
    je .in_bs
    cmp al, 32
    jb .done_raw
    cmp al, 126
    ja .done_raw
    mov ecx, [note_in_len]
    cmp ecx, NOTE_FN_MAX
    jae .done_raw
    mov [note_in_buf + ecx], al
    inc ecx
    mov byte [note_in_buf + ecx], 0
    mov [note_in_len], ecx
    jmp .done_raw
.op_commit:
    cmp dword [note_in_len], 0
    je .sub_cancel
    mov esi, note_in_buf
    call note_open_file
    jmp .done

    ; ---------------- FIND / REPLACE MODE ----------------
.k_find:
    cmp al, 27
    je .sub_cancel
    cmp al, 9                           ; Tab switches Find <-> Repl
    jne .fn_ent
    xor byte [note_find_focus], 1
    jmp .done_raw
.fn_ent:
    cmp al, 10
    jne .fn_bs
    cmp byte [note_find_focus], 1
    je .fn_do_r
    call note_find_next
    jmp .done
.fn_do_r:
    call note_replace_one
    jmp .done
.fn_bs:
    cmp al, 8
    jne .fn_ch
    cmp byte [note_find_focus], 1
    je .rp_bs
    mov ecx, [note_find_len]
    test ecx, ecx
    jz .done_raw
    dec ecx
    mov byte [note_find_buf + ecx], 0
    mov [note_find_len], ecx
    jmp .done_raw
.rp_bs:
    mov ecx, [note_repl_len]
    test ecx, ecx
    jz .done_raw
    dec ecx
    mov byte [note_repl_buf + ecx], 0
    mov [note_repl_len], ecx
    jmp .done_raw
.fn_ch:
    cmp al, 32
    jb .done_raw
    cmp al, 126
    ja .done_raw
    cmp byte [note_find_focus], 1
    je .rp_ch
    mov ecx, [note_find_len]
    cmp ecx, NOTE_FIND_MAX
    jae .done_raw
    mov [note_find_buf + ecx], al
    inc ecx
    mov byte [note_find_buf + ecx], 0
    mov [note_find_len], ecx
    jmp .done_raw
.rp_ch:
    mov ecx, [note_repl_len]
    cmp ecx, NOTE_FIND_MAX
    jae .done_raw
    mov [note_repl_buf + ecx], al
    inc ecx
    mov byte [note_repl_buf + ecx], 0
    mov [note_repl_len], ecx
    jmp .done_raw

    ; ---------------- GO TO LINE MODE ----------------
.k_goto:
    cmp al, 27
    je .sub_cancel
    cmp al, 10
    je .gt_commit
    cmp al, 8
    je .in_bs
    cmp al, '0'
    jb .done_raw
    cmp al, '9'
    ja .done_raw
    mov ecx, [note_in_len]
    cmp ecx, 6
    jae .done_raw
    mov [note_in_buf + ecx], al
    inc ecx
    mov byte [note_in_buf + ecx], 0
    mov [note_in_len], ecx
    jmp .done_raw
.gt_commit:
    mov esi, note_in_buf
    xor eax, eax
.gt_p:
    movzx ecx, byte [esi]
    test cl, cl
    jz .gt_go
    sub cl, '0'
    imul eax, 10
    add eax, ecx
    inc esi
    jmp .gt_p
.gt_go:
    call note_goto_line
    jmp .done

.in_bs:
    mov ecx, [note_in_len]
    test ecx, ecx
    jz .done_raw
    dec ecx
    mov byte [note_in_buf + ecx], 0
    mov [note_in_len], ecx
    jmp .done_raw

.sub_cancel:
    mov byte [note_mode], NOTE_MODE_EDIT
    call note_calc_layout
    jmp .done

.done:
    call note_ensure_visible
.done_raw:
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; note_handle_click: EAX=cx, EBX=cy (client-relative)
; ----------------------------------------------------------------------------
note_handle_click:
    pushad
    call note_calc_layout

    ; 1. Toolbar (y in [0..28))
    cmp ebx, NOTE_TOOLBAR_H
    jge .chk_subbar
    cmp ebx, 2
    jl .done
    cmp ebx, 26
    jge .done
    ; New (4..44)
    cmp eax, 4
    jl .done
    cmp eax, 44
    jge .tb_open
    call note_do_new
    jmp .done_dirty
.tb_open:
    cmp eax, 47
    jl .done
    cmp eax, 93
    jge .tb_save
    call note_open_picker_mode
    jmp .done_dirty
.tb_save:
    cmp eax, 96
    jl .done
    cmp eax, 142
    jge .tb_saveas
    call note_do_save
    jmp .done_dirty
.tb_saveas:
    cmp eax, 145
    jl .done
    cmp eax, 205
    jge .tb_find
    call note_open_saveas_mode
    jmp .done_dirty
.tb_find:
    cmp eax, 208
    jl .done
    cmp eax, 254
    jge .tb_cut
    xor al, al
    call note_open_find_mode
    jmp .done_dirty
.tb_cut:
    cmp eax, 260
    jl .done
    cmp eax, 298
    jge .tb_copy
    call note_do_cut
    jmp .done_dirty
.tb_copy:
    cmp eax, 301
    jl .done
    cmp eax, 347
    jge .tb_paste
    call note_do_copy
    jmp .done_dirty
.tb_paste:
    cmp eax, 350
    jl .done
    cmp eax, 404
    jge .tb_undo
    call note_do_paste
    jmp .done_dirty
.tb_undo:
    cmp eax, 407
    jl .done
    cmp eax, 453
    jge .tb_wrap
    call note_do_undo
    jmp .done_dirty
.tb_wrap:
    cmp eax, 459
    jl .done
    cmp eax, 507
    jge .tb_ln
    xor byte [note_wrap], 1
    mov dword [note_scroll_col], 0
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    call note_ensure_visible
    jmp .done_dirty
.tb_ln:
    cmp eax, 510
    jl .done
    cmp eax, 550
    jge .done
    xor byte [note_show_linenos], 1
    call note_calc_layout
    call note_ensure_visible
    jmp .done_dirty

    ; 2. Sub-bar (y in [28 .. vp_y))
.chk_subbar:
    cmp ebx, [note_vp_y]
    jge .chk_status
    mov cl, [note_mode]
    cmp cl, NOTE_MODE_SAVEAS
    je .sb_saveas
    cmp cl, NOTE_MODE_OPEN
    je .sb_open
    cmp cl, NOTE_MODE_FIND
    je .sb_find
    cmp cl, NOTE_MODE_GOTO
    je .sb_goto
    jmp .done

.sb_saveas:
    cmp eax, 338
    jl .done
    cmp eax, 390
    jge .sa_x
    cmp dword [note_in_len], 0
    je .done
    mov esi, note_in_buf
    mov edi, note_filename
    call copy_z_adv
    mov byte [edi], 0
    sub edi, note_filename
    mov [note_fn_len], edi
    call note_do_save
    mov byte [note_mode], NOTE_MODE_EDIT
    call note_calc_layout
    jmp .done_dirty
.sa_x:
    cmp eax, 396
    jl .done
    cmp eax, 422
    jge .done
    mov byte [note_mode], NOTE_MODE_EDIT
    call note_calc_layout
    jmp .done_dirty

.sb_goto:
    cmp eax, 198
    jl .done
    cmp eax, 240
    jge .gt_x
    mov esi, note_in_buf
    xor eax, eax
.gt_cp:
    movzx ecx, byte [esi]
    test cl, cl
    jz .gt_cgo
    sub cl, '0'
    imul eax, 10
    add eax, ecx
    inc esi
    jmp .gt_cp
.gt_cgo:
    call note_goto_line
    jmp .done_dirty
.gt_x:
    cmp eax, 246
    jl .done
    cmp eax, 272
    jge .done
    mov byte [note_mode], NOTE_MODE_EDIT
    call note_calc_layout
    jmp .done_dirty

.sb_open:
    cmp ebx, 56
    jge .op_rows
    ; Top row of Open bar: [Load] x=338..390, [X] x=396..422, [Up] x=430..462, [Dn] x=466..498
    cmp eax, 338
    jl .done
    cmp eax, 390
    jge .op_x
    cmp dword [note_in_len], 0
    je .done
    mov esi, note_in_buf
    call note_open_file
    jmp .done_dirty
.op_x:
    cmp eax, 396
    jl .done
    cmp eax, 422
    jge .op_up
    mov byte [note_mode], NOTE_MODE_EDIT
    call note_calc_layout
    jmp .done_dirty
.op_up:
    cmp eax, 430
    jl .done
    cmp eax, 462
    jge .op_dn
    cmp dword [note_open_scroll], 0
    je .done
    dec dword [note_open_scroll]
    jmp .done_dirty
.op_dn:
    cmp eax, 466
    jl .done
    cmp eax, 498
    jge .done
    mov eax, [note_open_scroll]
    add eax, NOTE_OPEN_ROWS
    cmp eax, [fs_file_count]
    jae .done
    inc dword [note_open_scroll]
    jmp .done_dirty
.op_rows:
    ; Clickable file list rows: y in [58..153), 19px each
    cmp ebx, 58
    jl .done
    cmp ebx, 153
    jge .done
    sub ebx, 58
    mov eax, ebx
    xor edx, edx
    mov ecx, 19
    div ecx
    add eax, [note_open_scroll]
    call files_get_nth_entry
    jnc .done
    mov esi, edi
    call note_open_file
    jmp .done_dirty

.sb_find:
    ; Row 1: y in [28..56)
    cmp ebx, 56
    jge .sf_row2
    cmp eax, 62
    jl .done
    cmp eax, 290
    jge .sf_next
    mov byte [note_find_focus], 0
    jmp .done_dirty
.sf_next:
    cmp eax, 296
    jl .done
    cmp eax, 344
    jge .sf_prev
    call note_find_next
    jmp .done_dirty
.sf_prev:
    cmp eax, 348
    jl .done
    cmp eax, 396
    jge .sf_case
    call note_find_prev
    jmp .done_dirty
.sf_case:
    cmp eax, 400
    jl .done
    cmp eax, 434
    jge .sf_x
    xor byte [note_find_case], 1
    jmp .done_dirty
.sf_x:
    cmp eax, 440
    jl .done
    cmp eax, 466
    jge .done
    mov byte [note_mode], NOTE_MODE_EDIT
    call note_calc_layout
    jmp .done_dirty
.sf_row2:
    cmp eax, 62
    jl .done
    cmp eax, 290
    jge .sf_repl
    mov byte [note_find_focus], 1
    jmp .done_dirty
.sf_repl:
    cmp eax, 296
    jl .done
    cmp eax, 346
    jge .sf_all
    call note_replace_one
    jmp .done_dirty
.sf_all:
    cmp eax, 350
    jl .done
    cmp eax, 392
    jge .done
    call note_replace_all
    jmp .done_dirty

    ; 3. Status bar (click Ln/Col region -> Go To Line)
.chk_status:
    mov ecx, [note_ch]
    sub ecx, NOTE_STATUS_H
    cmp ebx, ecx
    jl .chk_scrollbar
    mov edx, [note_cw]
    sub edx, 240
    cmp eax, edx
    jl .done
    call note_open_goto_mode
    jmp .done_dirty

    ; 4. Scrollbar
.chk_scrollbar:
    cmp eax, [note_sb_x]
    jl .click_text
    mov ecx, [note_vp_y]
    cmp ebx, ecx
    jl .done
    ; Top arrow button (16px)
    lea edx, [ecx + 16]
    cmp ebx, edx
    jge .sb_chk_bot
    cmp dword [note_scroll_line], 0
    je .done
    dec dword [note_scroll_line]
    jmp .done_dirty
.sb_chk_bot:
    mov edx, [note_vp_y]
    add edx, [note_vp_h]
    sub edx, 16
    cmp ebx, edx
    jl .sb_chk_thumb
    call note_compute_cursor_info
    mov eax, [note_total_vlines]
    sub eax, [note_vis_rows]
    jle .done
    cmp [note_scroll_line], eax
    jge .done
    inc dword [note_scroll_line]
    jmp .done_dirty
.sb_chk_thumb:
    mov ecx, [note_sb_thumb_y]
    cmp ebx, ecx
    jl .sb_pgup
    add ecx, [note_sb_thumb_h]
    cmp ebx, ecx
    jge .sb_pgdn
    sub ebx, [note_sb_thumb_y]
    mov [note_sb_drag_off], ebx
    mov byte [note_drag_mode], 2
    jmp .done
.sb_pgup:
    mov eax, [note_vis_rows]
    sub [note_scroll_line], eax
    cmp dword [note_scroll_line], 0
    jge .done_dirty
    mov dword [note_scroll_line], 0
    jmp .done_dirty
.sb_pgdn:
    call note_compute_cursor_info
    mov eax, [note_total_vlines]
    sub eax, [note_vis_rows]
    jle .done
    mov ecx, [note_scroll_line]
    add ecx, [note_vis_rows]
    cmp ecx, eax
    jle .sd_ok
    mov ecx, eax
.sd_ok:
    mov [note_scroll_line], ecx
    jmp .done_dirty

    ; 5. Editor Text Area
.click_text:
    mov byte [note_mode], NOTE_MODE_EDIT
    call note_calc_layout
    call note_pos_from_mouse
    mov [note_cursor], eax
    cmp byte [kbd_shift], 1
    je .ct_sel
    mov [note_sel_anchor], eax
.ct_sel:
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    mov byte [note_drag_mode], 1
    call note_ensure_visible
.done_dirty:
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Helper: EAX=cx, EBX=cy (client-relative) -> EAX=buffer offset
note_pos_from_mouse:
    push ebx
    push ecx
    push edx
    ; target_vline = note_scroll_line + max(0, (cy - vp_y - 3) / 18)
    sub ebx, [note_vp_y]
    sub ebx, 3
    test ebx, ebx
    jge .vy_ok
    xor ebx, ebx
.vy_ok:
    push eax
    mov eax, ebx
    xor edx, edx
    mov ecx, NOTE_LINE_H
    div ecx
    add eax, [note_scroll_line]
    mov edx, eax                        ; target_vline
    pop eax

    ; target_col = max(0, (cx - note_text_x + 4) / 8) + note_scroll_col
    sub eax, [note_text_x]
    add eax, 4
    test eax, eax
    jge .vx_ok
    xor eax, eax
.vx_ok:
    sar eax, 3
    add eax, [note_scroll_col]
    mov ebx, eax                        ; target_vcol
    mov eax, edx                        ; target_vline
    call note_offset_for_vline_col
    pop edx
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; note_handle_drag: called from gui_handle_mouse .left_held when note_drag_mode != 0
; ----------------------------------------------------------------------------
note_handle_drag:
    pushad
    call note_calc_layout
    mov eax, [mouse_x]
    sub eax, [note_wx]
    mov ebx, [mouse_y]
    sub ebx, [note_wy]

    cmp byte [note_drag_mode], 1
    je .drag_text
    cmp byte [note_drag_mode], 2
    je .drag_sb
    jmp .done

.drag_text:
    call note_pos_from_mouse
    mov [note_cursor], eax
    mov dword [note_goal_col], NOTE_NO_ANCHOR
    call note_ensure_visible
    mov byte [gui_full_dirty], 1
    jmp .done

.drag_sb:
    call note_compute_cursor_info
    mov ecx, [note_total_vlines]
    sub ecx, [note_vis_rows]
    jle .done
    mov eax, ebx
    sub eax, [note_sb_drag_off]
    sub eax, [note_sb_track_y]
    test eax, eax
    jge .dy_lo
    xor eax, eax
.dy_lo:
    mov edx, [note_sb_track_h]
    sub edx, [note_sb_thumb_h]
    jle .done
    cmp eax, edx
    jle .dy_hi
    mov eax, edx
.dy_hi:
    imul eax, ecx
    push edx
    xor edx, edx
    pop esi
    div esi
    mov [note_scroll_line], eax
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; note_draw_btn: client-rel EAX=x, EBX=y, ECX=w, ESI=label, DL=active(0/1)
; ----------------------------------------------------------------------------
note_draw_btn:
    pushad
    push eax
    add eax, ecx
    cmp eax, [note_cw]
    pop eax
    ja .skip
    add eax, [note_wx]
    add ebx, [note_wy]
    mov [note_tmp_bact], dl
    push esi
    mov edx, 22
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    movzx edi, byte [note_tmp_bact]
    call gfx_bevel_95
    cmp byte [note_tmp_bact], 1
    jne .lbl
    push eax
    push ebx
    push ecx
    add ebx, 19
    add eax, 2
    sub ecx, 4
    mov edx, 2
    mov esi, [thm_accent]
    call gfx_fill_rect
    pop ecx
    pop ebx
    pop eax
.lbl:
    pop esi
    add eax, 6
    add ebx, 3
    mov edi, [thm_btn_fg]
    call gfx_draw_string
.skip:
    popad
    ret

; ----------------------------------------------------------------------------
; draw_client_notepad: EAX=cx, EBX=cy, ECX=cw, EDX=ch
; CRITICAL: Entered via `je` from draw_window AFTER `pushad`!
;           DO NOT `pushad` at entry; MUST exit with `popad / ret`!
; ----------------------------------------------------------------------------
draw_client_notepad:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    call note_calc_layout
    call note_compute_cursor_info

    ; Clamp scroll_line on live resize/maximize so scrollbar stays in bounds
    mov eax, [note_total_vlines]
    sub eax, [note_vis_rows]
    jge .sc_max_ok
    xor eax, eax
.sc_max_ok:
    cmp [note_scroll_line], eax
    jle .sc_lo_ok
    mov [note_scroll_line], eax
.sc_lo_ok:
    cmp dword [note_scroll_line], 0
    jge .sc_clamped
    mov dword [note_scroll_line], 0
.sc_clamped:

    ; Theme-aware editor palette
    mov eax, [thm_panel_bg]
    mov [note_col_bg], eax
    mov eax, [thm_panel_fg]
    mov [note_col_fg], eax
    mov eax, [thm_cell_bg]
    mov [note_col_curline], eax
    mov eax, [thm_cell_dim]
    mov [note_col_gutter], eax
    mov eax, [thm_accent]
    mov [note_col_caret], eax
    mov eax, [thm_menu_hl_bg]
    mov [note_col_sel], eax
    cmp byte [theme_id], 1
    je .pal_classic
    mov dword [note_col_lnum], 0x006A8EA6
    jmp .pal_done
.pal_classic:
    mov dword [note_col_lnum], 0x00606060
.pal_done:

    ; 1. Toolbar background + 11 buttons
    mov eax, [note_wx]
    mov ebx, [note_wy]
    mov ecx, [note_cw]
    mov edx, NOTE_TOOLBAR_H
    mov esi, [thm_frame]
    call gfx_fill_rect
    add ebx, NOTE_TOOLBAR_H - 1
    mov esi, [thm_bevel_lo]
    call gfx_hline

    mov eax, 4
    mov ebx, 3
    mov ecx, 40
    mov esi, str_nt_b_new
    xor dl, dl
    call note_draw_btn

    mov eax, 47
    mov ebx, 3
    mov ecx, 46
    mov esi, str_nt_b_open
    xor dl, dl
    cmp byte [note_mode], NOTE_MODE_OPEN
    sete dl
    call note_draw_btn

    mov eax, 96
    mov ebx, 3
    mov ecx, 46
    mov esi, str_nt_b_save
    xor dl, dl
    call note_draw_btn

    mov eax, 145
    mov ebx, 3
    mov ecx, 60
    mov esi, str_nt_b_saveas
    xor dl, dl
    cmp byte [note_mode], NOTE_MODE_SAVEAS
    sete dl
    call note_draw_btn

    mov eax, 208
    mov ebx, 3
    mov ecx, 46
    mov esi, str_nt_b_find
    xor dl, dl
    cmp byte [note_mode], NOTE_MODE_FIND
    sete dl
    call note_draw_btn

    mov eax, 260
    mov ebx, 3
    mov ecx, 38
    mov esi, str_nt_b_cut
    xor dl, dl
    call note_draw_btn

    mov eax, 301
    mov ebx, 3
    mov ecx, 46
    mov esi, str_nt_b_copy
    xor dl, dl
    call note_draw_btn

    mov eax, 350
    mov ebx, 3
    mov ecx, 54
    mov esi, str_nt_b_paste
    xor dl, dl
    call note_draw_btn

    mov eax, 407
    mov ebx, 3
    mov ecx, 46
    mov esi, str_nt_b_undo
    xor dl, dl
    call note_draw_btn

    mov eax, 459
    mov ebx, 3
    mov ecx, 48
    mov esi, str_nt_b_wrap
    mov dl, [note_wrap]
    call note_draw_btn

    mov eax, 510
    mov ebx, 3
    mov ecx, 40
    mov esi, str_nt_b_ln
    mov dl, [note_show_linenos]
    call note_draw_btn

    ; 2. Inline Sub-Bar (Save As / Open / Find / Go To)
    cmp byte [note_mode], NOTE_MODE_EDIT
    je .draw_vp
    call note_draw_subbar

    ; 3. Editor viewport background & gutter
.draw_vp:
    mov eax, [note_wx]
    mov ebx, [note_wy]
    add ebx, [note_vp_y]
    mov ecx, [note_sb_x]
    mov edx, [note_vp_h]
    mov esi, [note_col_bg]
    call gfx_fill_rect

    cmp byte [note_show_linenos], 1
    jne .vp_lines
    mov eax, [note_wx]
    mov ebx, [note_wy]
    add ebx, [note_vp_y]
    mov ecx, [note_gutter_w]
    mov edx, [note_vp_h]
    mov esi, [note_col_gutter]
    call gfx_fill_rect
    add eax, [note_gutter_w]
    dec eax
    mov esi, [thm_grid_line]
    call gfx_vline

.vp_lines:
    ; Save active selection bounds if any
    mov byte [note_draw_hsel], 0
    call note_get_sel
    jnc .no_sel_d
    mov byte [note_draw_hsel], 1
    mov [note_draw_s0], eax
    mov [note_draw_s1], ebx
.no_sel_d:
    mov byte [note_draw_caret_done], 0

    call note_get_wrap_cols
    xor esi, esi                        ; byte offset
    xor edx, edx                        ; vline_idx
    mov ebp, 1                          ; log_line (1-based)
    xor eax, eax                        ; prev_was_nl flag (0 at start of file)
    mov [note_draw_prev_nl], eax
    mov dword [note_draw_row], 0

.vl_loop:
    call note_next_vline
    cmp edx, [note_scroll_line]
    jb .vl_skip
    mov eax, [note_draw_row]
    cmp eax, [note_vis_rows]
    jae .after_vp

    ; Screen Y of this visual row
    imul ebx, eax, NOTE_LINE_H
    add ebx, [note_vp_y]
    add ebx, [note_wy]
    add ebx, 2
    mov [note_draw_ry], ebx

    ; Current-line highlight (on cursor's visual line)
    cmp edx, [note_cur_vline]
    jne .no_curhl
    pushad
    mov eax, [note_wx]
    add eax, [note_gutter_w]
    mov ebx, [note_draw_ry]
    sub ebx, 1
    mov ecx, [note_sb_x]
    sub ecx, [note_gutter_w]
    mov edx, NOTE_LINE_H
    mov esi, [note_col_curline]
    call gfx_fill_rect
    popad
.no_curhl:

    ; Line number in gutter (only on first visual line of a logical line)
    cmp byte [note_show_linenos], 1
    jne .draw_chars
    cmp edx, 0
    je .show_ln
    cmp dword [note_draw_prev_nl], 1
    jne .draw_chars
.show_ln:
    pushad
    mov eax, ebp
    mov edi, note_tmp_num
    call fmt_dec
    mov esi, note_tmp_num
    call str_len
    mov ecx, eax                        ; digits
    shl ecx, 3
    mov eax, [note_wx]
    add eax, [note_gutter_w]
    sub eax, 6
    sub eax, ecx
    mov ebx, [note_draw_ry]
    mov esi, note_tmp_num
    mov edi, [note_col_lnum]
    cmp ebp, [note_cur_log_line]
    jne .ln_col_ok
    mov edi, [thm_accent]
.ln_col_ok:
    call gfx_draw_string
    popad

.draw_chars:
    ; Walk characters in [note_vl_start .. note_vl_end)
    pushad
    mov esi, [note_vl_start]
    xor ecx, ecx                        ; vcol = 0
.ch_l:
    cmp esi, [note_vl_end]
    jae .ch_end
    movzx eax, byte [NOTE_BUF_ADDR + esi]
    mov [note_draw_ch], al
    ; Tab width
    mov edi, 1
    cmp al, 9
    jne .cw_1
    mov edi, ecx
    and edi, 3
    neg edi
    add edi, 4
.cw_1:
    ; Selection check
    mov byte [note_draw_in_s], 0
    cmp byte [note_draw_hsel], 1
    jne .no_csel
    cmp esi, [note_draw_s0]
    jb .no_csel
    cmp esi, [note_draw_s1]
    jae .no_csel
    mov byte [note_draw_in_s], 1
.no_csel:
    ; Visible column check
    mov eax, ecx
    sub eax, [note_scroll_col]
    cmp eax, 0
    jl .ch_adv
    cmp eax, [note_text_cols]
    jge .ch_adv

    push eax
    push ecx
    push edx
    push esi
    push edi
    shl eax, 3
    add eax, [note_text_x]
    add eax, [note_wx]
    mov ebx, [note_draw_ry]
    ; Draw selection bg if selected
    cmp byte [note_draw_in_s], 1
    jne .ch_glyph
    push eax
    push ebx
    mov ecx, edi
    shl ecx, 3
    mov edx, NOTE_LINE_H
    mov esi, [note_col_sel]
    call gfx_fill_rect
    pop ebx
    pop eax
.ch_glyph:
    mov cl, [note_draw_ch]
    cmp cl, 9
    je .ch_done_g
    cmp cl, 32
    jb .ch_done_g
    mov esi, [note_col_fg]
    cmp byte [note_draw_in_s], 1
    jne .cg_fg
    mov esi, [thm_menu_hl_fg]
.cg_fg:
    call gfx_draw_char
.ch_done_g:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop eax

.ch_adv:
    add ecx, edi
    inc esi
    jmp .ch_l
.ch_end:
    popad

    ; Blinking caret on cursor's visual line (in EDIT mode when window active)
    cmp edx, [note_cur_vline]
    jne .row_done
    cmp byte [note_mode], NOTE_MODE_EDIT
    jne .row_done
    cmp dword [cur_win_active], 1
    jne .row_done
    cmp byte [cursor_blink], 1
    jne .row_done
    mov eax, [note_cur_vcol]
    sub eax, [note_scroll_col]
    cmp eax, 0
    jl .row_done
    cmp eax, [note_text_cols]
    jg .row_done
    pushad
    shl eax, 3
    add eax, [note_text_x]
    add eax, [note_wx]
    mov ebx, [note_draw_ry]
    mov ecx, 2
    mov edx, 16
    mov esi, [note_col_caret]
    call gfx_fill_rect
    popad

.row_done:
    inc dword [note_draw_row]
.vl_skip:
    xor eax, eax
    cmp byte [note_vl_nl], 1
    jne .nl_f
    mov eax, 1
    inc ebp
.nl_f:
    mov [note_draw_prev_nl], eax
    inc edx
    cmp byte [note_vl_has_more], 1
    jne .after_vp
    mov esi, [note_vl_next]
    jmp .vl_loop

    ; 4. Vertical Scrollbar (14px wide)
.after_vp:
    call note_draw_scrollbar

    ; 5. Status bar (22px bottom strip)
    mov eax, [note_wx]
    mov ebx, [note_wy]
    add ebx, [note_ch]
    sub ebx, NOTE_STATUS_H
    mov ecx, [note_cw]
    mov edx, NOTE_STATUS_H
    mov esi, [thm_frame]
    call gfx_fill_rect
    mov esi, [thm_bevel_lo]
    call gfx_hline

    ; Left: "<filename>[*] | <status>"
    mov edi, note_tmp_line
    mov esi, note_filename
    cmp byte [esi], 0
    jne .st_fn
    mov esi, str_nt_def_file
.st_fn:
    call copy_z_adv
    cmp byte [note_dirty], 1
    jne .st_sep
    mov byte [edi], '*'
    inc edi
.st_sep:
    mov byte [edi], ' '
    mov byte [edi + 1], '|'
    mov byte [edi + 2], ' '
    add edi, 3
    mov esi, note_status_buf
    call copy_z_adv
    mov byte [edi], 0

    ; Clip left string so it doesn't collide with right status info
    mov ecx, [note_cw]
    sub ecx, 250
    sar ecx, 3
    cmp ecx, 6
    jge .sl_ok
    mov ecx, 6
.sl_ok:
    mov esi, note_tmp_line
    call str_len
    cmp eax, ecx
    jbe .sl_draw
    mov byte [note_tmp_line + ecx], 0
.sl_draw:
    mov eax, [note_wx]
    add eax, 8
    mov ebx, [note_wy]
    add ebx, [note_ch]
    sub ebx, NOTE_STATUS_H - 3
    mov esi, note_tmp_line
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    ; Right: "Ln <L>, Col <C> | <len> B | WRAP/NOWR"
    mov edi, note_tmp_line
    mov esi, str_nt_st_ln
    call copy_z_adv
    mov eax, [note_cur_log_line]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_nt_st_col
    call copy_z_adv
    mov eax, [note_cur_log_col]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_nt_st_pipe
    call copy_z_adv
    mov eax, [note_len]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_nt_st_bw
    cmp byte [note_wrap], 1
    je .rw_d
    mov esi, str_nt_st_bn
.rw_d:
    call copy_z_adv
    mov byte [edi], 0

    mov esi, note_tmp_line
    call str_len
    shl eax, 3
    mov edx, [note_wx]
    add edx, [note_cw]
    sub edx, 8
    sub edx, eax
    mov eax, edx
    mov ebx, [note_wy]
    add ebx, [note_ch]
    sub ebx, NOTE_STATUS_H - 3
    mov esi, note_tmp_line
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    popad
    ret

; ----------------------------------------------------------------------------
; note_draw_scrollbar: 14px vertical scrollbar on right edge
; ----------------------------------------------------------------------------
note_draw_scrollbar:
    pushad
    mov eax, [note_wx]
    add eax, [note_sb_x]
    mov ebx, [note_wy]
    add ebx, [note_vp_y]
    mov ecx, NOTE_SB_W
    mov edx, [note_vp_h]
    mov esi, [thm_cell_dim]
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_vline

    ; Top [^] button (16px)
    push edx
    mov edx, 16
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 3
    mov cl, '^'
    mov esi, [thm_btn_fg]
    call gfx_draw_char
    sub eax, 3
    pop edx

    ; Bottom [v] button (16px)
    push ebx
    add ebx, edx
    sub ebx, 16
    mov edx, 16
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 3
    mov cl, 'v'
    mov esi, [thm_btn_fg]
    call gfx_draw_char
    sub eax, 3
    pop ebx

    ; Track coordinates (client-relative)
    mov eax, [note_vp_y]
    add eax, 16
    mov [note_sb_track_y], eax
    mov ecx, [note_vp_h]
    sub ecx, 32
    cmp ecx, 18
    jge .tr_ok
    mov ecx, 18
.tr_ok:
    mov [note_sb_track_h], ecx

    ; Proportional thumb size & position
    mov ebx, [note_total_vlines]
    cmp ebx, [note_vis_rows]
    jbe .full_thumb
    mov eax, ecx
    imul eax, [note_vis_rows]
    xor edx, edx
    div ebx
    cmp eax, 18
    jae .th_min
    mov eax, 18
.th_min:
    cmp eax, ecx
    jbe .th_max
    mov eax, ecx
.th_max:
    mov [note_sb_thumb_h], eax
    sub ebx, [note_vis_rows]            ; max_scroll (> 0)
    mov eax, [note_scroll_line]
    mov edx, ecx
    sub edx, [note_sb_thumb_h]
    imul eax, edx
    xor edx, edx
    div ebx
    add eax, [note_sb_track_y]
    mov [note_sb_thumb_y], eax
    jmp .draw_th
.full_thumb:
    mov [note_sb_thumb_h], ecx
    mov eax, [note_sb_track_y]
    mov [note_sb_thumb_y], eax
.draw_th:
    mov eax, [note_wx]
    add eax, [note_sb_x]
    add eax, 1
    mov ebx, [note_wy]
    add ebx, [note_sb_thumb_y]
    mov ecx, NOTE_SB_W - 2
    mov edx, [note_sb_thumb_h]
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    popad
    ret

; ----------------------------------------------------------------------------
; note_draw_subbar: draws active inline bar (SaveAs / Open / Find / GoTo)
; ----------------------------------------------------------------------------
note_draw_subbar:
    pushad
    mov eax, [note_wx]
    mov ebx, [note_wy]
    add ebx, NOTE_TOOLBAR_H
    mov ecx, [note_cw]
    mov edx, [note_sub_h]
    mov esi, [thm_frame]
    call gfx_fill_rect
    add ebx, edx
    dec ebx
    mov esi, [thm_bevel_lo]
    call gfx_hline

    mov al, [note_mode]
    cmp al, NOTE_MODE_SAVEAS
    je .d_saveas
    cmp al, NOTE_MODE_OPEN
    je .d_open
    cmp al, NOTE_MODE_FIND
    je .d_find
    cmp al, NOTE_MODE_GOTO
    je .d_goto
    jmp .done

.d_saveas:
    mov eax, [note_wx]
    add eax, 6
    mov ebx, [note_wy]
    add ebx, NOTE_TOOLBAR_H + 5
    mov esi, str_nt_lbl_file
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    mov eax, 54
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 280
    mov esi, note_in_buf
    mov dl, 1
    call note_draw_textbox
    mov eax, 338
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 52
    mov esi, str_nt_b_save
    xor dl, dl
    call note_draw_btn
    mov eax, 396
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 26
    mov esi, str_nt_b_x
    xor dl, dl
    call note_draw_btn
    jmp .done

.d_goto:
    mov eax, [note_wx]
    add eax, 6
    mov ebx, [note_wy]
    add ebx, NOTE_TOOLBAR_H + 5
    mov esi, str_nt_lbl_goto
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    mov eax, 88
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 104
    mov esi, note_in_buf
    mov dl, 1
    call note_draw_textbox
    mov eax, 198
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 42
    mov esi, str_nt_b_go
    xor dl, dl
    call note_draw_btn
    mov eax, 246
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 26
    mov esi, str_nt_b_x
    xor dl, dl
    call note_draw_btn
    jmp .done

.d_open:
    mov eax, [note_wx]
    add eax, 6
    mov ebx, [note_wy]
    add ebx, NOTE_TOOLBAR_H + 5
    mov esi, str_nt_lbl_open
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    mov eax, 54
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 280
    mov esi, note_in_buf
    mov dl, 1
    call note_draw_textbox
    mov eax, 338
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 52
    mov esi, str_nt_b_load
    xor dl, dl
    call note_draw_btn
    mov eax, 396
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 26
    mov esi, str_nt_b_x
    xor dl, dl
    call note_draw_btn
    mov eax, 430
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 32
    mov esi, str_nt_b_up
    xor dl, dl
    call note_draw_btn
    mov eax, 466
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 32
    mov esi, str_nt_b_dn
    xor dl, dl
    call note_draw_btn

    ; File list box (5 rows x 19px starting at y=58)
    mov eax, [note_wx]
    add eax, 6
    mov ebx, [note_wy]
    add ebx, 56
    mov ecx, [note_cw]
    sub ecx, 12
    mov edx, 97
    mov esi, [thm_panel_bg]
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline

    cmp byte [fs_mounted], 1
    jne .op_nomnt
    xor ebp, ebp
.op_rl:
    cmp ebp, NOTE_OPEN_ROWS
    jae .done
    mov eax, [note_open_scroll]
    add eax, ebp
    cmp eax, [fs_file_count]
    jae .done
    call files_get_nth_entry
    jnc .done
    mov ebx, ebp
    imul ebx, 19
    add ebx, [note_wy]
    add ebx, 58
    mov eax, [note_wx]
    add eax, 14
    mov esi, edi
    push edi
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop edi
    mov eax, [edi + FSE_SIZE]
    mov edi, note_tmp_num
    call fmt_dec
    mov eax, [note_wx]
    add eax, 260
    mov esi, note_tmp_num
    mov edi, [thm_accent]
    call gfx_draw_string
    inc ebp
    jmp .op_rl
.op_nomnt:
    mov eax, [note_wx]
    add eax, 14
    mov ebx, [note_wy]
    add ebx, 68
    mov esi, str_nt_st_nofs
    mov edi, 0x00FFB800
    call gfx_draw_string
    jmp .done

.d_find:
    ; Row 1: Find
    mov eax, [note_wx]
    add eax, 6
    mov ebx, [note_wy]
    add ebx, NOTE_TOOLBAR_H + 5
    mov esi, str_nt_lbl_find
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    mov eax, 62
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 228
    mov esi, note_find_buf
    xor dl, dl
    cmp byte [note_find_focus], 0
    sete dl
    call note_draw_textbox
    mov eax, 296
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 48
    mov esi, str_nt_b_next
    xor dl, dl
    call note_draw_btn
    mov eax, 348
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 48
    mov esi, str_nt_b_prev
    xor dl, dl
    call note_draw_btn
    mov eax, 400
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 34
    mov esi, str_nt_b_case
    mov dl, [note_find_case]
    call note_draw_btn
    mov eax, 440
    mov ebx, NOTE_TOOLBAR_H + 3
    mov ecx, 26
    mov esi, str_nt_b_x
    xor dl, dl
    call note_draw_btn
    ; Row 2: Replace
    mov eax, [note_wx]
    add eax, 6
    mov ebx, [note_wy]
    add ebx, NOTE_TOOLBAR_H + 32
    mov esi, str_nt_lbl_repl
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    mov eax, 62
    mov ebx, NOTE_TOOLBAR_H + 30
    mov ecx, 228
    mov esi, note_repl_buf
    mov dl, [note_find_focus]
    call note_draw_textbox
    mov eax, 296
    mov ebx, NOTE_TOOLBAR_H + 30
    mov ecx, 50
    mov esi, str_nt_b_repl
    xor dl, dl
    call note_draw_btn
    mov eax, 350
    mov ebx, NOTE_TOOLBAR_H + 30
    mov ecx, 42
    mov esi, str_nt_b_all
    xor dl, dl
    call note_draw_btn
.done:
    popad
    ret

; Client-rel EAX=x, EBX=y, ECX=w, ESI=text, DL=focused(0/1)
note_draw_textbox:
    pushad
    add eax, [note_wx]
    add ebx, [note_wy]
    push esi
    mov [note_tmp_bact], dl
    mov edx, 22
    mov esi, [thm_panel_bg]
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    cmp byte [note_tmp_bact], 1
    jne .tb_o
    mov esi, [thm_accent]
.tb_o:
    call gfx_rect_outline
    pop esi
    add eax, 4
    add ebx, 3
    mov edi, ecx
    sub edi, 10
    sar edi, 3                          ; visible chars
    push eax
    call str_len
    mov edx, eax                        ; len
    pop eax
    cmp edx, edi
    jbe .tb_d
    add esi, edx
    sub esi, edi
    mov edx, edi
.tb_d:
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    cmp byte [note_tmp_bact], 1
    jne .done
    cmp dword [cur_win_active], 1
    jne .done
    cmp byte [cursor_blink], 1
    jne .done
    lea eax, [eax + edx*8]
    mov ecx, 2
    mov edx, 16
    mov esi, [thm_accent]
    call gfx_fill_rect
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Notepad State & Strings
; ----------------------------------------------------------------------------
note_len:             dd 0
note_cursor:          dd 0
note_sel_anchor:      dd NOTE_NO_ANCHOR
note_goal_col:        dd NOTE_NO_ANCHOR
note_scroll_line:     dd 0
note_scroll_col:      dd 0
note_total_vlines:    dd 1
note_cur_vline:       dd 0
note_cur_vcol:        dd 0
note_cur_log_line:    dd 1
note_cur_log_col:     dd 1
note_open_scroll:     dd 0

note_dirty:           db 0
note_wrap:            db 1
note_show_linenos:    db 1
note_mode:            db NOTE_MODE_EDIT
note_drag_mode:       db 0
note_find_focus:      db 0
note_find_case:       db 0

note_clip_len:        dd 0
note_undo_len:        dd 0
note_undo_cursor:     dd 0
note_undo_valid:      db 0
note_undo_group:      db 0

note_fn_len:          dd 9
note_in_len:          dd 0
note_find_len:        dd 0
note_repl_len:        dd 0

; Live layout cache
note_wx:              dd 0
note_wy:              dd 0
note_cw:              dd 570
note_ch:              dd 368
note_sub_h:           dd 0
note_vp_y:            dd 28
note_vp_h:            dd 318
note_gutter_w:        dd 44
note_sb_x:            dd 556
note_text_x:          dd 48
note_text_cols:       dd 63
note_vis_rows:        dd 17

note_sb_track_y:      dd 44
note_sb_track_h:      dd 286
note_sb_thumb_y:      dd 44
note_sb_thumb_h:      dd 286
note_sb_drag_off:     dd 0

; Visual line step outputs
note_vl_start:        dd 0
note_vl_end:          dd 0
note_vl_next:         dd 0
note_vl_nl:           db 0
note_vl_eof:          db 0
note_vl_has_more:     db 0
note_ci_found:        db 0

; Draw scratch & palette
note_col_bg:          dd 0
note_col_fg:          dd 0
note_col_curline:     dd 0
note_col_gutter:      dd 0
note_col_lnum:        dd 0
note_col_sel:         dd 0
note_col_caret:       dd 0
note_draw_hsel:       db 0
note_draw_caret_done: db 0
note_draw_ch:         db 0
note_draw_in_s:       db 0
note_draw_s0:         dd 0
note_draw_s1:         dd 0
note_draw_prev_nl:    dd 0
note_draw_row:        dd 0
note_draw_ry:         dd 0

; General scratch
note_tmp_a:           dd 0
note_tmp_b:           dd 0
note_tmp_ch:          db 0
note_tmp_bact:        db 0
note_tmp_num:         times 16 db 0
note_tmp_dt:          times 28 db 0
note_tmp_name:        times 36 db 0
note_tmp_line:        times 128 db 0

note_filename:        times 36 db 0
note_win_title:       times 52 db 0
note_status_buf:      times 80 db 0
note_in_buf:          times 36 db 0
note_find_buf:        times 64 db 0
note_repl_buf:        times 64 db 0

str_nt_def_file:      db "notes.txt", 0
str_nt_title_pfx:     db "Notepad - ", 0
str_nt_welcome:
    db "Welcome to HackOS 95 Notepad!", 10
    db "64 KB buffer | Selection | Undo/Redo | Find/Replace | HackFS", 10
    db 10
    db "Shortcuts:", 10
    db "  Ctrl+S Save     Ctrl+O Open     Ctrl+N New", 10
    db "  Ctrl+F Find     Ctrl+R Replace  Ctrl+G Find Next", 10
    db "  Ctrl+X Cut      Ctrl+C Copy     Ctrl+V Paste", 10
    db "  Ctrl+Z Undo     Ctrl+A All      Ctrl+L Go To Line", 10
    db "  Ctrl+W Wrap     Ctrl+D Date     Shift+Arrows Select", 10, 0

str_nt_b_new:         db "New", 0
str_nt_b_open:        db "Open", 0
str_nt_b_save:        db "Save", 0
str_nt_b_saveas:      db "SaveAs", 0
str_nt_b_find:        db "Find", 0
str_nt_b_cut:         db "Cut", 0
str_nt_b_copy:        db "Copy", 0
str_nt_b_paste:       db "Paste", 0
str_nt_b_undo:        db "Undo", 0
str_nt_b_wrap:        db "Wrap", 0
str_nt_b_ln:          db "Ln#", 0
str_nt_b_load:        db "Load", 0
str_nt_b_x:           db "X", 0
str_nt_b_go:          db "Go", 0
str_nt_b_up:          db "Up", 0
str_nt_b_dn:          db "Dn", 0
str_nt_b_next:        db "Next", 0
str_nt_b_prev:        db "Prev", 0
str_nt_b_case:        db "Aa", 0
str_nt_b_repl:        db "Repl", 0
str_nt_b_all:         db "All", 0

str_nt_lbl_file:      db "File:", 0
str_nt_lbl_open:      db "Open:", 0
str_nt_lbl_goto:      db "Go line:", 0
str_nt_lbl_find:      db "Find:", 0
str_nt_lbl_repl:      db "Repl:", 0

str_nt_st_ready:      db "Ready", 0
str_nt_st_saved:      db "Saved ", 0
str_nt_st_opened:     db "Opened ", 0
str_nt_st_b_end:      db " B)", 0
str_nt_st_bytes:      db " B", 0
str_nt_st_newf:       db "New: ", 0
str_nt_st_nofs:       db "HackFS not mounted", 0
str_nt_st_serr:       db "Save failed", 0
str_nt_st_oerr:       db "Open failed (not found?)", 0
str_nt_st_undo:       db "Undone / Redone", 0
str_nt_st_noundo:     db "Nothing to undo", 0
str_nt_st_copied:     db "Copied ", 0
str_nt_st_cut:        db "Cut to clipboard", 0
str_nt_st_paste:      db "Pasted", 0
str_nt_st_clip0:      db "Clipboard empty", 0
str_nt_st_full:       db "Buffer full (64 KB)", 0
str_nt_st_dt:         db "Inserted timestamp", 0
str_nt_st_wrap1:      db "Word wrap ON", 0
str_nt_st_wrap0:      db "Word wrap OFF", 0
str_nt_st_found:      db "Match selected", 0
str_nt_st_nf:         db "Not found", 0
str_nt_st_noq:        db "Enter search text", 0
str_nt_st_repl:       db "Replaced", 0
str_nt_st_rall:       db "Replaced ", 0
str_nt_st_matches:    db " match(es)", 0
str_nt_st_ln:         db "Ln ", 0
str_nt_st_col:        db ", Col ", 0
str_nt_st_pipe:       db " | ", 0
str_nt_st_bw:         db " B | WRAP", 0
str_nt_st_bn:         db " B | NOWR", 0
