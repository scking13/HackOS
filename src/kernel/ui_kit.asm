; ============================================================================
; HackOS 95 - System UI Kit, Clipboard, Line Editor & String Utilities
; ============================================================================
; Shared OS-level primitives consumed by gui.asm, gui_shell.asm, and all apps.
; ============================================================================

; Single-line editor key flags (ui_line_key ESI, sys_clip_paste_at EAX)
UI_LF_DIGITS    equ 1       ; accept '0'..'9' only
UI_LF_NOSPACE   equ 2       ; strip spaces on type & paste
UI_LF_FOLD_NL   equ 4       ; fold CR/LF into spaces on paste
UI_LF_NO_CLIP   equ 8       ; disable Ctrl+C/X/V shortcuts

; Single-line editor draw flags (ui_line_draw EDI)
UI_LD_FOCUSED   equ 1       ; draw accent border & blinking caret
UI_LD_PASSWORD  equ 2       ; mask visible chars with '*'
UI_LD_CLI_REL   equ 4       ; offset X/Y by [cli_x]/[cli_y]
UI_LD_LIGHT     equ 8       ; light white bg / black fg Win95 box

; ----------------------------------------------------------------------------
; Shared Case-Insensitive & Bounded String Utilities
; ----------------------------------------------------------------------------
; sys_str_eq_ci: ESI vs EDI (exact NUL-term, ASCII case-insensitive) -> CF=1 eq
sys_str_eq_ci:
    push eax
    push esi
    push edi
.l:
    mov al, [esi]
    mov ah, [edi]
    cmp al, 'A'
    jb .c1
    cmp al, 'Z'
    ja .c1
    add al, 32
.c1:
    cmp ah, 'A'
    jb .c2
    cmp ah, 'Z'
    ja .c2
    add ah, 32
.c2:
    cmp al, ah
    jne .no
    test al, al
    jz .yes
    inc esi
    inc edi
    jmp .l
.yes:
    pop edi
    pop esi
    pop eax
    stc
    ret
.no:
    pop edi
    pop esi
    pop eax
    clc
    ret

; sys_str_prefix_ci: ESI starts with EDI (ASCII case-insensitive) -> CF=1 yes
sys_str_prefix_ci:
    push eax
    push esi
    push edi
.l:
    mov ah, [edi]
    test ah, ah
    jz .yes
    mov al, [esi]
    cmp al, 'A'
    jb .c1
    cmp al, 'Z'
    ja .c1
    add al, 32
.c1:
    cmp ah, 'A'
    jb .c2
    cmp ah, 'Z'
    ja .c2
    add ah, 32
.c2:
    cmp al, ah
    jne .no
    inc esi
    inc edi
    jmp .l
.yes:
    pop edi
    pop esi
    pop eax
    stc
    ret
.no:
    pop edi
    pop esi
    pop eax
    clc
    ret

; sys_copy_bounded: ESI -> EDI, max ECX chars + guaranteed NUL terminator
sys_copy_bounded:
    push eax
    push ecx
    push esi
    push edi
.l:
    test ecx, ecx
    jz .end
    lodsb
    test al, al
    jz .end
    stosb
    dec ecx
    jmp .l
.end:
    mov byte [edi], 0
    pop edi
    pop esi
    pop ecx
    pop eax
    ret

; sys_append_bounded: append ESI -> EDI stopping before EBP, NUL-term, adv EDI
sys_append_bounded:
    push eax
    push esi
.l:
    cmp edi, ebp
    jae .end
    lodsb
    test al, al
    jz .end
    mov [edi], al
    inc edi
    jmp .l
.end:
    mov byte [edi], 0
    pop esi
    pop eax
    ret

; ----------------------------------------------------------------------------
; Unified OS-Wide Clipboard (shares NOTE_CLIP_ADDR = 0x008B0000!)
; ----------------------------------------------------------------------------
; sys_clip_copy_z: ESI = NUL-terminated source string
sys_clip_copy_z:
    pushad
    mov edi, NOTE_CLIP_ADDR
    xor ecx, ecx
.l:
    lodsb
    test al, al
    jz .done
    cmp ecx, NOTE_MAX - 1
    jae .done
    mov [edi], al
    inc edi
    inc ecx
    jmp .l
.done:
    mov byte [edi], 0
    mov [note_clip_len], ecx
    popad
    ret

; sys_clip_copy_n: ESI = source ptr, ECX = byte count
sys_clip_copy_n:
    pushad
    cmp ecx, NOTE_MAX - 1
    jbe .ok
    mov ecx, NOTE_MAX - 1
.ok:
    mov [note_clip_len], ecx
    mov edi, NOTE_CLIP_ADDR
    rep movsb
    mov byte [edi], 0
    popad
    ret

; sys_clip_paste_line: appends printable clipboard text up to CR/LF or max_len
;   EDI = dst buffer, EBX = ptr to dword len, ECX = max chars
sys_clip_paste_line:
    push eax
    push edx
    xor edx, edx
    xor eax, eax
    call sys_clip_paste_at
    pop edx
    pop eax
    ret

; sys_clip_paste_at: inserts clipboard text at cursor (or appends if EDX=0)
;   EDI = dst, EBX = ptr_to_len (or 0), EDX = ptr_to_cur (or 0),
;   ECX = max_chars, EAX = UI_LF_* flags (DIGITS / NOSPACE / FOLD_NL)
sys_clip_paste_at:
    pushad
    mov ebp, [note_clip_len]
    test ebp, ebp
    jz .done
    push ebp                            ; [esp+0] clip remaining (unused later)
    ; Determine current len & cursor
    push eax                            ; [esp+0] flags
    push ecx                            ; [esp+4] max_chars
    push edx                            ; [esp+8] cur_ptr
    push ebx                            ; [esp+12] len_ptr
    push edi                            ; [esp+16] dst buf

    test ebx, ebx
    jz .calc_len
    mov eax, [ebx]
    jmp .got_len
.calc_len:
    mov esi, edi
    call str_len
.got_len:
    mov ebx, eax                        ; EBX = cur_len
    cmp ebx, ecx
    jae .pop_done

    test edx, edx
    jz .cur_end
    mov edx, [edx]
    cmp edx, ebx
    jbe .got_cur
.cur_end:
    mov edx, ebx                        ; EDX = insert cursor (0..len)
.got_cur:
    ; Compute max room = max_chars - cur_len
    sub ecx, ebx                        ; ECX = max chars we can insert
    mov [ui_pa_room], ecx
    mov [ui_pa_len], ebx
    mov [ui_pa_cur], edx
    mov dword [ui_pa_cnt], 0

    ; Filter eligible bytes from NOTE_CLIP_ADDR into ui_pa_tmp (max 256 B)
    cmp ecx, 255
    jbe .r_ok
    mov ecx, 255
.r_ok:
    mov [ui_pa_room], ecx
    mov esi, NOTE_CLIP_ADDR
    mov edi, ui_pa_tmp
    mov ebx, [esp + 0]                  ; flags
    xor edx, edx                        ; prev_was_nl
.flt_l:
    test ebp, ebp
    jz .flt_d
    mov eax, [ui_pa_cnt]
    cmp eax, [ui_pa_room]
    jae .flt_d
    lodsb
    dec ebp
    cmp al, 13
    je .is_nl
    cmp al, 10
    je .is_nl
    xor edx, edx
    cmp al, 32
    jb .flt_l
    cmp al, 126
    ja .flt_l
    test ebx, UI_LF_NOSPACE
    jz .ck_dig
    cmp al, ' '
    je .flt_l
.ck_dig:
    test ebx, UI_LF_DIGITS
    jz .emit_ch
    cmp al, '0'
    jb .flt_l
    cmp al, '9'
    ja .flt_l
.emit_ch:
    stosb
    inc dword [ui_pa_cnt]
    jmp .flt_l
.is_nl:
    test ebx, UI_LF_FOLD_NL
    jz .flt_d
    test edx, edx
    jnz .flt_l
    mov edx, 1
    test ebx, UI_LF_NOSPACE
    jnz .flt_l
    mov al, ' '
    stosb
    inc dword [ui_pa_cnt]
    jmp .flt_l
.flt_d:
    mov ecx, [ui_pa_cnt]
    test ecx, ecx
    jz .pop_done

    ; Shift tail [cur..len] right by cnt (backwards copy)
    mov edi, [esp + 16]                 ; dst buf
    mov eax, [ui_pa_len]                ; old len
    mov edx, [ui_pa_cur]                ; insert pos
    cmp edx, eax
    jae .copy_in
    push edi
    mov esi, edi
    add esi, eax                        ; src = dst + old_len (includes NUL)
    mov edi, esi
    add edi, ecx                        ; dst_end = src + cnt
    push ecx
    mov ecx, eax
    sub ecx, edx
    inc ecx                             ; include NUL
    std
    rep movsb
    cld
    pop ecx
    pop edi
.copy_in:
    lea edi, [edi + edx]
    mov esi, ui_pa_tmp
    rep movsb
    mov eax, [ui_pa_len]
    add eax, [ui_pa_cnt]
    mov edi, [esp + 16]
    mov byte [edi + eax], 0
    mov ebx, [esp + 12]
    test ebx, ebx
    jz .no_wr_l
    mov [ebx], eax
.no_wr_l:
    mov edx, [esp + 8]
    test edx, edx
    jz .no_wr_c
    mov eax, [ui_pa_cur]
    add eax, [ui_pa_cnt]
    mov [edx], eax
.no_wr_c:
    mov byte [gui_full_dirty], 1
.pop_done:
    add esp, 24
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Unified Single-Line Text Input Editor
; ----------------------------------------------------------------------------
; ui_line_key: AL=char, EDI=buf, EBX=len_ptr(or 0), EDX=cur_ptr(or 0),
;              ECX=max_chars, ESI=UI_LF_* flags
;   Output: CF=1 if handled (AH=1 if text modified, AH=0 if nav/copy only)
;           CF=0 if unhandled (Enter, Esc, Tab, etc.)
ui_line_key:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp

    ; Save len & cur pointers
    mov [ui_lk_flags], esi
    ; Current len -> EBP
    push eax
    test ebx, ebx
    jz .lk_slen
    mov ebp, [ebx]
    jmp .lk_gotl
.lk_slen:
    push esi
    mov esi, edi
    call str_len
    pop esi
    mov ebp, eax
.lk_gotl:
    pop eax

    ; Clipboard shortcuts unless UI_LF_NO_CLIP
    test esi, UI_LF_NO_CLIP
    jnz .lk_no_clip
    cmp al, 0x03                        ; Ctrl+C
    jne .lk_ck_x
    mov esi, edi
    call sys_clip_copy_z
    xor ah, ah
    jmp .lk_handled
.lk_ck_x:
    cmp al, 0x18                        ; Ctrl+X
    jne .lk_ck_v
    mov esi, edi
    call sys_clip_copy_z
    jmp .lk_clear
.lk_ck_v:
    cmp al, 0x16                        ; Ctrl+V
    jne .lk_no_clip
    mov eax, [ui_lk_flags]
    call sys_clip_paste_at
    mov ah, 1
    jmp .lk_handled_dirty
.lk_no_clip:
    cmp al, 0x15                        ; Ctrl+U (clear line)
    je .lk_clear

    ; Cursor navigation (only if cur_ptr != 0)
    test edx, edx
    jz .lk_bs
    cmp al, 0x81                        ; Left
    jne .lk_r
    cmp dword [edx], 0
    je .lk_nav_ok
    dec dword [edx]
    jmp .lk_nav_ok
.lk_r:
    cmp al, 0x82                        ; Right
    jne .lk_home
    cmp [edx], ebp
    jae .lk_nav_ok
    inc dword [edx]
    jmp .lk_nav_ok
.lk_home:
    cmp al, 0x89                        ; Home
    jne .lk_end
    mov dword [edx], 0
    jmp .lk_nav_ok
.lk_end:
    cmp al, 0x8A                        ; End
    jne .lk_del
    mov [edx], ebp
    jmp .lk_nav_ok
.lk_del:
    cmp al, 0x86                        ; Delete at cursor
    jne .lk_bs
    mov eax, [edx]
    cmp eax, ebp
    jae .lk_nav_ok
    push esi
    push edi
    lea esi, [edi + eax + 1]
    lea edi, [edi + eax]
    mov ecx, ebp
    sub ecx, eax
    rep movsb
    pop edi
    pop esi
    dec ebp
    mov byte [edi + ebp], 0
    test ebx, ebx
    jz .lk_del_ok
    mov [ebx], ebp
.lk_del_ok:
    mov ah, 1
    jmp .lk_handled_dirty

.lk_bs:
    cmp al, 8                           ; Backspace
    jne .lk_char
    test ebp, ebp
    jz .lk_nav_ok
    test edx, edx
    jz .lk_bs_end
    mov eax, [edx]
    test eax, eax
    jz .lk_nav_ok
    dec eax
    mov [edx], eax
    push esi
    push edi
    lea esi, [edi + eax + 1]
    lea edi, [edi + eax]
    mov ecx, ebp
    sub ecx, eax
    rep movsb
    pop edi
    pop esi
    dec ebp
    jmp .lk_bs_wr
.lk_bs_end:
    dec ebp
.lk_bs_wr:
    mov byte [edi + ebp], 0
    test ebx, ebx
    jz .lk_bs_ok
    mov [ebx], ebp
.lk_bs_ok:
    mov ah, 1
    jmp .lk_handled_dirty

.lk_char:
    cmp al, 32
    jb .lk_unhandled
    cmp al, 126
    ja .lk_unhandled
    test dword [ui_lk_flags], UI_LF_NOSPACE
    jz .lk_dig
    cmp al, ' '
    je .lk_unhandled
.lk_dig:
    test dword [ui_lk_flags], UI_LF_DIGITS
    jz .lk_ins
    cmp al, '0'
    jb .lk_unhandled
    cmp al, '9'
    ja .lk_unhandled
.lk_ins:
    cmp ebp, ecx
    jae .lk_nav_ok
    test edx, edx
    jz .lk_app
    mov esi, [edx]                      ; cursor pos
    cmp esi, ebp
    jae .lk_app
    ; Shift tail [cur..len] right by 1
    push eax
    push edi
    push esi
    lea esi, [edi + ebp]
    lea edi, [esi + 1]
    mov ecx, ebp
    sub ecx, [esp]
    inc ecx
    std
    rep movsb
    cld
    pop esi
    pop edi
    pop eax
    mov [edi + esi], al
    inc dword [edx]
    inc ebp
    jmp .lk_ins_wr
.lk_app:
    mov [edi + ebp], al
    inc ebp
    test edx, edx
    jz .lk_ins_wr
    mov [edx], ebp
.lk_ins_wr:
    mov byte [edi + ebp], 0
    test ebx, ebx
    jz .lk_ins_ok
    mov [ebx], ebp
.lk_ins_ok:
    mov ah, 1
    jmp .lk_handled_dirty

.lk_clear:
    mov byte [edi], 0
    test ebx, ebx
    jz .lk_cl2
    mov dword [ebx], 0
.lk_cl2:
    test edx, edx
    jz .lk_cl3
    mov dword [edx], 0
.lk_cl3:
    mov ah, 1
    jmp .lk_handled_dirty

.lk_nav_ok:
    xor ah, ah
.lk_handled_dirty:
    mov byte [gui_full_dirty], 1
.lk_handled:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret

.lk_unhandled:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; ui_line_draw: EAX=x, EBX=y, ECX=w, EDX=h(0->22), ESI=buf, EDI=UI_LD_* flags
ui_line_draw:
    pushad
    test edx, edx
    jnz .h_ok
    mov edx, 22
.h_ok:
    test edi, UI_LD_CLI_REL
    jz .abs
    add eax, [cli_x]
    add ebx, [cli_y]
.abs:
    mov [ui_ld_x], eax
    mov [ui_ld_y], ebx
    mov [ui_ld_w], ecx
    mov [ui_ld_h], edx
    mov [ui_ld_buf], esi
    mov [ui_ld_flg], edi

    ; Box fill (Neo-Cyber uses calm matte dark inputs even when UI_LD_LIGHT is set)
    cmp byte [theme_id], 3
    jne .ld_retro
    mov esi, [thm_panel_bg]
    push eax
    mov eax, [thm_panel_fg]
    mov [ui_ld_fg], eax
    pop eax
    jmp .bg_go
.ld_retro:
    mov esi, [thm_cell_bg]
    mov dword [ui_ld_fg], 0
    test edi, UI_LD_LIGHT
    jnz .is_light
    cmp byte [theme_id], 1
    je .is_light
    push eax
    mov eax, [thm_panel_fg]
    mov [ui_ld_fg], eax
    pop eax
    jmp .bg_go
.is_light:
    mov esi, 0x00FFFFFF
    mov dword [ui_ld_fg], 0x00000000
.bg_go:
    call gfx_fill_rect
    test edi, UI_LD_FOCUSED
    jz .bev_n
    mov esi, [thm_accent]
    call gfx_rect_outline
    jmp .text
.bev_n:
    mov edi, 1
    call gfx_bevel_95

.text:
    ; vis_chars = max(1, (w - 10) / 8)
    mov ecx, [ui_ld_w]
    sub ecx, 10
    cmp ecx, 8
    jge .vc_ok
    mov ecx, 8
.vc_ok:
    shr ecx, 3                          ; ECX = vis_chars
    mov esi, [ui_ld_buf]
    call str_len                        ; EAX = len
    xor edx, edx                        ; start = 0
    cmp eax, ecx
    jbe .sh_ok
    mov edx, eax
    sub edx, ecx                        ; start = len - vis_chars
    mov eax, ecx                        ; shown = vis_chars
.sh_ok:
    mov [ui_ld_shown], eax
    lea ebp, [esi + edx]                ; EBP = start ptr
    mov ecx, eax                        ; remaining chars
    mov eax, [ui_ld_x]
    add eax, 5
    mov ebx, [ui_ld_h]
    sub ebx, 16
    jns .ty_ok
    xor ebx, ebx
.ty_ok:
    shr ebx, 1
    add ebx, [ui_ld_y]
    mov esi, [ui_ld_fg]
.ch_l:
    test ecx, ecx
    jz .caret
    push ecx
    mov cl, [ebp]
    test dword [ui_ld_flg], UI_LD_PASSWORD
    jz .ch_go
    mov cl, '*'
.ch_go:
    call gfx_draw_char
    pop ecx
    add eax, 8
    inc ebp
    dec ecx
    jmp .ch_l

.caret:
    test dword [ui_ld_flg], UI_LD_FOCUSED
    jz .done
    cmp byte [cursor_blink], 1
    jne .done
    mov eax, [ui_ld_shown]
    shl eax, 3
    add eax, [ui_ld_x]
    add eax, 5
    mov ebx, [ui_ld_h]
    sub ebx, 14
    jns .cy_ok
    xor ebx, ebx
.cy_ok:
    shr ebx, 1
    add ebx, [ui_ld_y]
    mov ecx, 2
    mov edx, 14
    mov esi, [ui_ld_fg]
    call gfx_fill_rect
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Standardized Responsive UI Kit Primitives
; ----------------------------------------------------------------------------
; ui_draw_btn: EAX=cx, EBX=cy, ECX=w, EDX=h (0->24), ESI=label, EDI=flags
;   flags: bit0 = active/accent, bit1 = danger
ui_draw_btn:
    pushad
    test edx, edx
    jnz .h_ok
    mov edx, 24
.h_ok:
    add eax, [cli_x]
    add ebx, [cli_y]
    push edi
    push esi
    mov esi, [thm_btn_bg]
    cmp byte [theme_id], 3
    jne .btn_bg_go
    test edi, 1
    jz .btn_bg_d
    mov esi, [thm_menu_hl_bg]
    jmp .btn_bg_go
.btn_bg_d:
    test edi, 2
    jz .btn_bg_go
    mov esi, 0x003A1822
.btn_bg_go:
    call gfx_fill_rect
    test edi, 1
    jz .bev_std
    mov esi, [thm_accent]
    call gfx_rect_outline
    jmp .txt
.bev_std:
    test edi, 2
    jz .bev_norm
    mov esi, 0x00FF5050
    cmp byte [theme_id], 3
    jne .bev_d_go
    mov esi, [thm_accent2]
.bev_d_go:
    call gfx_rect_outline
    jmp .txt
.bev_norm:
    xor edi, edi
    call gfx_bevel_95
.txt:
    pop esi
    pop edi
    push eax
    push ebx
    push edx
    call str_len
    shl eax, 3
    mov ebp, ecx
    sub ebp, eax
    cmp ebp, 8
    jge .cx_ok
    mov ebp, 8
.cx_ok:
    shr ebp, 1
    pop edx
    pop ebx
    pop eax
    add eax, ebp
    push edx
    sub edx, 16
    cmp edx, 0
    jge .cy_ok
    xor edx, edx
.cy_ok:
    shr edx, 1
    add ebx, edx
    pop edx
    test edi, 1
    jz .fg_chk_d
    mov edi, [thm_accent]
    cmp byte [theme_id], 3
    jne .fg_go
    mov edi, [thm_menu_hl_fg]
    jmp .fg_go
.fg_chk_d:
    test edi, 2
    jz .fg_norm
    mov edi, 0x00FF7070
    cmp byte [theme_id], 3
    jne .fg_go
    mov edi, 0x00FDA4AF
    jmp .fg_go
.fg_norm:
    mov edi, [thm_btn_fg]
.fg_go:
    sub ecx, 8
    cmp ecx, 8
    jge .mc_ok
    mov ecx, 8
.mc_ok:
    shr ecx, 3
    call gfx_draw_string_trunc
    popad
    ret

; ui_draw_tab: EAX=cx, ECX=w, ESI=label, EDI=is_active (0|1)
ui_draw_tab:
    pushad
    add eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, 3
    mov edx, 23
    push esi
    test edi, edi
    jz .inactive
    mov esi, [thm_panel_bg]
    call gfx_fill_rect
    mov esi, [thm_accent]
    cmp byte [theme_id], 3
    jne .tab_ol
    mov esi, [thm_bevel_hi]
.tab_ol:
    call gfx_rect_outline
    push edx
    mov edx, 2
    mov esi, [thm_accent]
    call gfx_fill_rect
    pop edx
    mov edi, [thm_accent]
    jmp .txt
.inactive:
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    mov edi, [thm_btn_fg]
.txt:
    pop esi
    push eax
    call str_len
    shl eax, 3
    mov ebp, ecx
    sub ebp, eax
    cmp ebp, 8
    jge .tx_ok
    mov ebp, 8
.tx_ok:
    shr ebp, 1
    pop eax
    add eax, ebp
    add ebx, 4
    sub ecx, 8
    cmp ecx, 8
    jge .tm_ok
    mov ecx, 8
.tm_ok:
    shr ecx, 3
    call gfx_draw_string_trunc
    popad
    ret

; ui_draw_status_bar: ESI=left_text, EDI=right_text (or 0)
ui_draw_status_bar:
    pushad
    push edi
    push esi
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, 22
    mov ecx, [cli_w]
    mov edx, 22
    mov esi, [thm_frame]
    call gfx_fill_rect
    mov edi, 2
    call gfx_bevel_95
    pop esi
    pop edi
    push edi
    mov ecx, [cli_w]
    sub ecx, 30
    test edi, edi
    jz .max_ok
    push esi
    mov esi, edi
    push eax
    call str_len
    shl eax, 3
    add eax, 16
    sub ecx, eax
    pop eax
    pop esi
.max_ok:
    cmp ecx, 16
    jge .mc_d
    mov ecx, 16
.mc_d:
    shr ecx, 3
    add eax, 8
    add ebx, 3
    mov edi, [thm_btn_fg]
    call gfx_draw_string_trunc
    pop esi
    test esi, esi
    jz .done
    call str_len
    shl eax, 3
    mov edx, [cli_x]
    add edx, [cli_w]
    sub edx, 20
    sub edx, eax
    mov eax, edx
    mov edi, [thm_accent]
    call gfx_draw_string
.done:
    popad
    ret

; ui_draw_panel: EAX=cx, EBX=cy, ECX=w, EDX=h (theme-aware)
ui_draw_panel:
    pushad
    add eax, [cli_x]
    add ebx, [cli_y]
    mov esi, [thm_panel_bg]
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline
    popad
    ret

; ui_draw_bar: EAX=screen_x, EBX=screen_y, ECX=w, EDX=h, ESI=pct(0..100), EDI=color
ui_draw_bar:
    pushad
    push esi
    push edi
    mov esi, [thm_cell_bg]
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline
    pop edi
    pop esi
    cmp esi, 100
    jbe .p_ok
    mov esi, 100
.p_ok:
    sub ecx, 2
    jle .done
    sub edx, 2
    jle .done
    add eax, 1
    add ebx, 1
    push eax
    push edx
    mov eax, ecx
    imul eax, esi
    mov ecx, 100
    xor edx, edx
    div ecx
    mov ecx, eax
    pop edx
    pop eax
    test ecx, ecx
    jle .done
    mov esi, edi
    call gfx_fill_rect
.done:
    popad
    ret

; ui_hit_rect: EAX=px, EBX=py, ECX=rx, EDX=ry, ESI=rw, EDI=rh -> CF=1 inside
ui_hit_rect:
    cmp eax, ecx
    jl .no
    cmp ebx, edx
    jl .no
    push ecx
    add ecx, esi
    cmp eax, ecx
    pop ecx
    jge .no
    push edx
    add edx, edi
    cmp ebx, edx
    pop edx
    jge .no
    stc
    ret
.no:
    clc
    ret

; ui_is_dblclick: EAX=id, EBX=mx, ECX=my, ESI=ptr to 16B {id, tick, x, y}
;   Returns CF=1 if same id, <=65 ticks, and within +-16 px radius.
ui_is_dblclick:
    push eax
    push ebx
    push ecx
    push edx
    push ebp
    mov ebp, eax                        ; save original id
    mov edx, [pit_ticks]
    cmp ebp, [esi + 0]
    jne .single
    mov eax, edx
    sub eax, [esi + 4]
    cmp eax, 65
    ja .single
    mov eax, ebx
    sub eax, [esi + 8]
    cmp eax, 16
    jg .single
    cmp eax, -16
    jl .single
    mov eax, ecx
    sub eax, [esi + 12]
    cmp eax, 16
    jg .single
    cmp eax, -16
    jl .single
    mov dword [esi + 0], -1
    mov [esi + 4], edx
    pop ebp
    pop edx
    pop ecx
    pop ebx
    pop eax
    stc
    ret
.single:
    mov [esi + 0], ebp
    mov [esi + 4], edx
    mov [esi + 8], ebx
    mov [esi + 12], ecx
    pop ebp
    pop edx
    pop ecx
    pop ebx
    pop eax
    clc
    ret

ui_lk_flags:    dd 0
ui_ld_x:        dd 0
ui_ld_y:        dd 0
ui_ld_w:        dd 0
ui_ld_h:        dd 0
ui_ld_buf:      dd 0
ui_ld_flg:      dd 0
ui_ld_fg:       dd 0
ui_ld_shown:    dd 0
ui_pa_room:     dd 0
ui_pa_len:      dd 0
ui_pa_cur:      dd 0
ui_pa_cnt:      dd 0
ui_pa_tmp:      times 256 db 0
