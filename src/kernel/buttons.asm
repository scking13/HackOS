; ============================================================================
; HackOS 95 - Hardware Button Tester & Configurator (v0.12)
; ============================================================================
; Stores 12 configurable button bindings and 16-entry raw event tape in
; high RAM at BTN_RAM_BASE (0x01310000) to keep kernel + .bss well under 304 KB.
; Persists bindings to HackFS "buttons.cfg" (4-byte magic "BTN1" + 96 bytes).
; ============================================================================

BTN_MAX_SLOTS       equ 12
BTN_SLOT_SZ         equ 8               ; +0:e0, +1:sc, +2:action, +3:flags, +4:rsv
BTN_LOG_OFF         equ 0x0100
BTN_LOG_MAX         equ 16              ; 16 x 4 bytes: e0, sc, make_flag, pad
BTN_VIS_ROWS        equ 8

; Action IDs (0..17)
BTN_ACT_NONE        equ 0
BTN_ACT_START       equ 1
BTN_ACT_ALTTAB      equ 2
BTN_ACT_SHOWDESK    equ 3
BTN_ACT_WEB_BACK    equ 4
BTN_ACT_WEB_FWD     equ 5
BTN_ACT_SCROLL_UP   equ 6
BTN_ACT_SCROLL_DN   equ 7
BTN_ACT_PERF        equ 8
BTN_ACT_TERM        equ 9
BTN_ACT_WEB         equ 10
BTN_ACT_CAL         equ 11
BTN_ACT_GEMINI      equ 12
BTN_ACT_GH          equ 13
BTN_ACT_THEME       equ 14
BTN_ACT_CHIME       equ 15
BTN_ACT_MAX         equ 16
BTN_ACT_CLOSE       equ 17
BTN_ACT_COUNT       equ 18

; ----------------------------------------------------------------------------
; btn_init: zeroes high-RAM arena and seeds IBM ThinkPad X41 Tablet defaults
; ----------------------------------------------------------------------------
btn_init:
    pushad
    mov edi, BTN_RAM_BASE
    xor eax, eax
    mov ecx, 256                        ; 1 KB zero
    rep stosd

    mov byte [btn_last_e0], 0
    mov byte [btn_last_sc], 0
    mov byte [btn_last_make], 0
    mov byte [btn_learn_mode], 0
    mov byte [btn_pending_action], 0
    mov dword [btn_sel_slot], 0
    mov dword [btn_scroll], 0
    mov dword [btn_log_head], 0
    mov dword [btn_log_cnt], 0
    mov dword [btn_status_ptr], str_bt_st_ready

    call btn_load_defaults
    popad
    ret

btn_load_defaults:
    pushad
    mov edi, BTN_RAM_BASE
    xor eax, eax
    mov ecx, (BTN_MAX_SLOTS * BTN_SLOT_SZ) / 4
    rep stosd

    mov esi, btn_default_table
    mov edi, BTN_RAM_BASE
    mov ecx, BTN_MAX_SLOTS * BTN_SLOT_SZ
    rep movsb
    mov dword [btn_status_ptr], str_bt_st_def
    popad
    ret

; ----------------------------------------------------------------------------
; btn_record_raw_event (CALLED FROM IRQ1 ISR - keep fast & non-blocking!)
;   Input:  AL = raw scancode, BL = e0_flag (0 or 1)
;   Output: CF=1 if event was consumed by Learn mode or matched a binding
; ----------------------------------------------------------------------------
btn_record_raw_event:
    pushad
    mov bh, al                          ; save raw sc
    mov [btn_last_e0], bl
    mov [btn_last_sc], al
    mov dl, 1
    test al, 0x80
    jz .is_make
    xor dl, dl
.is_make:
    mov [btn_last_make], dl

    ; Push into 16-entry ring at BTN_RAM_BASE + BTN_LOG_OFF
    mov ecx, [btn_log_head]
    lea edi, [BTN_RAM_BASE + BTN_LOG_OFF + ecx*4]
    mov [edi + 0], bl
    mov [edi + 1], al
    mov [edi + 2], dl
    mov byte [edi + 3], 0
    inc ecx
    and ecx, BTN_LOG_MAX - 1
    mov [btn_log_head], ecx
    cmp dword [btn_log_cnt], BTN_LOG_MAX
    jae .chk_tab
    inc dword [btn_log_cnt]

.chk_tab:
    ; Refresh live Buttons tab if Diagnostics is open on tab 4
    cmp byte [diag_tab], 4
    jne .chk_learn
    cmp byte [win_table + WIN_DIAG*WIN_STRUCT_SZ + WF_STATE], 1
    jne .chk_learn
    mov byte [gui_full_dirty], 1

.chk_learn:
    ; Only Make events trigger Learn capture or mapped bindings
    test bh, 0x80
    jnz .pass

    cmp byte [btn_learn_mode], 1
    jne .chk_bindings

    ; In Learn mode: Esc (00 01) cancels without modifying slot
    test bl, bl
    jnz .learn_store
    cmp bh, 0x01
    jne .learn_store
    mov byte [btn_learn_mode], 0
    mov dword [btn_status_ptr], str_bt_st_canc
    mov byte [gui_full_dirty], 1
    jmp .consume

.learn_store:
    mov ecx, [btn_sel_slot]
    cmp ecx, BTN_MAX_SLOTS
    jae .learn_end
    imul edi, ecx, BTN_SLOT_SZ
    add edi, BTN_RAM_BASE
    mov [edi + 0], bl
    mov [edi + 1], bh
    mov byte [edi + 3], 1               ; enable slot
    mov dword [btn_status_ptr], str_bt_st_lrn
.learn_end:
    mov byte [btn_learn_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .consume

.chk_bindings:
    ; Do not fire mapped actions while user is typing in Learn mode or modal
    cmp byte [active_modal], 0
    jne .pass
    mov esi, BTN_RAM_BASE
    mov ecx, BTN_MAX_SLOTS
.scan:
    cmp byte [esi + 3], 1               ; enabled?
    jne .nx
    cmp byte [esi + 1], 0               ; assigned?
    je .nx
    cmp [esi + 0], bl
    jne .nx
    cmp [esi + 1], bh
    jne .nx
    mov al, [esi + 2]                   ; action_id
    test al, al
    jz .pass
    mov [btn_pending_action], al
    mov byte [gui_full_dirty], 1
    jmp .consume
.nx:
    add esi, BTN_SLOT_SZ
    dec ecx
    jnz .scan

.pass:
    popad
    clc
    ret
.consume:
    popad
    stc
    ret

; ----------------------------------------------------------------------------
; btn_poll_pending: called from main_loop to execute mapped action safely
; ----------------------------------------------------------------------------
btn_poll_pending:
    movzx eax, byte [btn_pending_action]
    test eax, eax
    jnz .go
    ret
.go:
    mov byte [btn_pending_action], 0
    pushad
    cmp eax, BTN_ACT_START
    je .a_start
    cmp eax, BTN_ACT_ALTTAB
    je .a_atab
    cmp eax, BTN_ACT_SHOWDESK
    je .a_desk
    cmp eax, BTN_ACT_WEB_BACK
    je .a_wback
    cmp eax, BTN_ACT_WEB_FWD
    je .a_wfwd
    cmp eax, BTN_ACT_SCROLL_UP
    je .a_sup
    cmp eax, BTN_ACT_SCROLL_DN
    je .a_sdn
    cmp eax, BTN_ACT_PERF
    je .a_perf
    cmp eax, BTN_ACT_TERM
    je .a_term
    cmp eax, BTN_ACT_WEB
    je .a_web
    cmp eax, BTN_ACT_CAL
    je .a_cal
    cmp eax, BTN_ACT_GEMINI
    je .a_gem
    cmp eax, BTN_ACT_GH
    je .a_gh
    cmp eax, BTN_ACT_THEME
    je .a_theme
    cmp eax, BTN_ACT_CHIME
    je .a_chime
    cmp eax, BTN_ACT_MAX
    je .a_max
    cmp eax, BTN_ACT_CLOSE
    je .a_close
    popad
    ret

.a_start: call gui_toggle_start_menu
          jmp .done
.a_atab:  call gui_alt_tab
          jmp .done
.a_desk:  call gui_toggle_show_desktop
          jmp .done
.a_wback: call web_hist_go_back
          jmp .done
.a_wfwd:  call web_hist_go_fwd
          jmp .done
.a_sup:   mov eax, -3
          call gui_handle_wheel
          jmp .done
.a_sdn:   mov eax, 3
          call gui_handle_wheel
          jmp .done
.a_perf:  mov edi, WIN_PERFMON
          call win_restore_and_focus
          jmp .done
.a_term:  mov edi, WIN_TERM
          call win_restore_and_focus
          jmp .done
.a_web:   mov edi, WIN_WEB
          call win_restore_and_focus
          jmp .done
.a_cal:   mov edi, WIN_CALENDAR
          call win_restore_and_focus
          jmp .done
.a_gem:   mov edi, WIN_GEMINI
          call win_restore_and_focus
          jmp .done
.a_gh:    call gh_open_window
          jmp .done
.a_theme: call gui_next_theme
          jmp .done
.a_chime: mov esi, melody_boot
          call sound_play_melody
          jmp .done
.a_max:   movzx edx, byte [z_order + WIN_COUNT - 1]
          imul esi, edx, WIN_STRUCT_SZ
          add esi, win_table
          cmp byte [esi + WF_STATE], 1
          jne .done
          call win_toggle_maximize
          jmp .done
.a_close: call gui_close_active_win
.done:
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; btn_key_name: AL = scancode (make code), BL = e0_flag -> ESI = friendly string
; ----------------------------------------------------------------------------
btn_key_name:
    push eax
    and al, 0x7F
    test al, al
    jz .none
    cmp bl, 1
    je .ext

    cmp al, 0x01
    jne .n1
    mov esi, str_kn_esc
    jmp .ret
.n1: cmp al, 0x0E
    jne .n2
    mov esi, str_kn_bksp
    jmp .ret
.n2: cmp al, 0x0F
    jne .n3
    mov esi, str_kn_tab
    jmp .ret
.n3: cmp al, 0x1C
    jne .n4
    mov esi, str_kn_enter
    jmp .ret
.n4: cmp al, 0x39
    jne .n5
    mov esi, str_kn_space
    jmp .ret
.n5: cmp al, 0x2A
    je .n_shf
    cmp al, 0x36
    jne .n6
.n_shf:
    mov esi, str_kn_shift
    jmp .ret
.n6: cmp al, 0x1D
    jne .n7
    mov esi, str_kn_ctrl
    jmp .ret
.n7: cmp al, 0x38
    jne .n8
    mov esi, str_kn_alt
    jmp .ret
.n8: cmp al, 0x3A
    jne .n9
    mov esi, str_kn_caps
    jmp .ret
.n9:
    cmp al, 0x3B
    jb .n_ascii
    cmp al, 0x44
    ja .n_f11
    sub al, 0x3B
    movzx eax, al
    mov esi, [btn_fn_names + eax*4]
    jmp .ret
.n_f11:
    cmp al, 0x57
    jne .n_f12
    mov esi, str_kn_f11
    jmp .ret
.n_f12:
    cmp al, 0x58
    jne .n_ascii
    mov esi, str_kn_f12
    jmp .ret
.n_ascii:
    cmp al, 0x58
    jae .unk
    movzx eax, al
    mov al, [scancode_norm + eax]
    cmp al, 33
    jb .unk
    cmp al, 126
    ja .unk
    mov byte [btn_char_tmp + 0], al
    mov byte [btn_char_tmp + 1], 0
    mov esi, btn_char_tmp
    jmp .ret

.ext:
    cmp al, 0x6A
    jne .e1
    mov esi, str_kn_bback
    jmp .ret
.e1: cmp al, 0x69
    jne .e2
    mov esi, str_kn_bfwd
    jmp .ret
.e2: cmp al, 0x30
    jne .e3
    mov esi, str_kn_volup
    jmp .ret
.e3: cmp al, 0x2E
    jne .e4
    mov esi, str_kn_voldn
    jmp .ret
.e4: cmp al, 0x20
    jne .e5
    mov esi, str_kn_mute
    jmp .ret
.e5: cmp al, 0x71
    jne .e6
    mov esi, str_kn_xrot
    jmp .ret
.e6: cmp al, 0x6D
    jne .e7
    mov esi, str_kn_xmed
    jmp .ret
.e7: cmp al, 0x6C
    jne .e8
    mov esi, str_kn_xtool
    jmp .ret
.e8: cmp al, 0x5B
    je .e_win
    cmp al, 0x5C
    jne .e9
.e_win:
    mov esi, str_kn_win
    jmp .ret
.e9: cmp al, 0x5D
    jne .e10
    mov esi, str_kn_menu
    jmp .ret
.e10: cmp al, 0x48
    jne .e11
    mov esi, str_kn_up
    jmp .ret
.e11: cmp al, 0x50
    jne .e12
    mov esi, str_kn_dn
    jmp .ret
.e12: cmp al, 0x4B
    jne .e13
    mov esi, str_kn_left
    jmp .ret
.e13: cmp al, 0x4D
    jne .e14
    mov esi, str_kn_right
    jmp .ret
.e14: cmp al, 0x49
    jne .e15
    mov esi, str_kn_pgup
    jmp .ret
.e15: cmp al, 0x51
    jne .e16
    mov esi, str_kn_pgdn
    jmp .ret
.e16: cmp al, 0x47
    jne .e17
    mov esi, str_kn_home
    jmp .ret
.e17: cmp al, 0x4F
    jne .e18
    mov esi, str_kn_end
    jmp .ret
.e18: cmp al, 0x53
    jne .e19
    mov esi, str_kn_del
    jmp .ret
.e19: cmp al, 0x1D
    jne .e20
    mov esi, str_kn_rctrl
    jmp .ret
.e20: cmp al, 0x38
    jne .unk
    mov esi, str_kn_ralt
    jmp .ret

.none:
    mov esi, str_kn_none
    jmp .ret
.unk:
    mov esi, str_kn_key
.ret:
    pop eax
    ret

; ----------------------------------------------------------------------------
; diag_buttons_wheel: scroll 12-slot mapper list (EAX = signed delta)
; ----------------------------------------------------------------------------
diag_buttons_wheel:
    pushad
    add eax, [btn_scroll]
    cmp eax, 0
    jge .ok1
    xor eax, eax
.ok1:
    cmp eax, BTN_MAX_SLOTS - BTN_VIS_ROWS
    jle .ok2
    mov eax, BTN_MAX_SLOTS - BTN_VIS_ROWS
.ok2:
    mov [btn_scroll], eax
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; diag_buttons_click: client-relative click handler (EAX=cx, EBX=cy)
; ----------------------------------------------------------------------------
diag_buttons_click:
    pushad
    ; Mapper rows: y in [176..352), 8 rows x 22px
    cmp ebx, 176
    jl .chk_btns
    cmp ebx, 352
    jge .chk_btns
    sub ebx, 176
    push eax
    mov eax, ebx
    xor edx, edx
    mov ecx, 22
    div ecx
    add eax, [btn_scroll]
    cmp eax, BTN_MAX_SLOTS
    jae .row_done
    mov [btn_sel_slot], eax
    mov byte [btn_learn_mode], 0
    mov byte [gui_full_dirty], 1
.row_done:
    pop eax
    popad
    ret

.chk_btns:
    ; Control button row: y in [358..382)
    cmp ebx, 358
    jl .done
    cmp ebx, 382
    jge .done

    ; [Learn] x=10..72
    cmp eax, 10
    jl .done
    cmp eax, 72
    jge .b_act
    xor byte [btn_learn_mode], 1
    cmp byte [btn_learn_mode], 1
    jne .lrn_off
    mov dword [btn_status_ptr], str_bt_st_wait
    jmp .lrn_d
.lrn_off:
    mov dword [btn_status_ptr], str_bt_st_canc
.lrn_d:
    mov byte [gui_full_dirty], 1
    jmp .done

.b_act:
    ; [Action>] x=76..154
    cmp eax, 76
    jl .done
    cmp eax, 154
    jge .b_clr
    mov byte [btn_learn_mode], 0
    mov ecx, [btn_sel_slot]
    imul edi, ecx, BTN_SLOT_SZ
    add edi, BTN_RAM_BASE
    movzx edx, byte [edi + 2]
    inc edx
    cmp edx, BTN_ACT_COUNT
    jb .act_ok
    xor edx, edx
.act_ok:
    mov [edi + 2], dl
    mov byte [gui_full_dirty], 1
    jmp .done

.b_clr:
    ; [Clear] x=158..214
    cmp eax, 158
    jl .done
    cmp eax, 214
    jge .b_sav
    mov byte [btn_learn_mode], 0
    mov ecx, [btn_sel_slot]
    imul edi, ecx, BTN_SLOT_SZ
    add edi, BTN_RAM_BASE
    mov dword [edi + 0], 0
    mov dword [btn_status_ptr], str_bt_st_clr
    mov byte [gui_full_dirty], 1
    jmp .done

.b_sav:
    ; [Save] x=218..270
    cmp eax, 218
    jl .done
    cmp eax, 270
    jge .b_def
    mov byte [btn_learn_mode], 0
    call fs_save_buttons
    mov dword [btn_status_ptr], str_bt_st_sav
    mov byte [gui_full_dirty], 1
    jmp .done

.b_def:
    ; [Defaults] x=274..356
    cmp eax, 274
    jl .done
    cmp eax, 356
    jge .b_up
    mov byte [btn_learn_mode], 0
    call btn_load_defaults
    mov byte [gui_full_dirty], 1
    jmp .done

.b_up:
    ; [Up] x=364..404
    cmp eax, 364
    jl .done
    cmp eax, 404
    jge .b_dn
    mov eax, -2
    call diag_buttons_wheel
    jmp .done

.b_dn:
    ; [Dn] x=408..448
    cmp eax, 408
    jl .done
    cmp eax, 448
    jge .done
    mov eax, 2
    call diag_buttons_wheel

.done:
    popad
    ret

; ----------------------------------------------------------------------------
; draw_diag_buttons: Tab 4 UI inside System Diagnostics / Settings
;   Note: jumped to from draw_client_diag (which ends with popad; ret)
; ----------------------------------------------------------------------------
draw_diag_buttons:
    ; --- Live Telemetry Box (x=10, y=32, w=cli_w-20, h=118) ---
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 32
    mov ecx, [cli_w]
    sub ecx, 20
    mov edx, 118
    mov esi, 0x0007121E
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline

    ; Header
    add eax, 8
    add ebx, 4
    mov esi, str_bt_hdr
    mov edi, [thm_accent]
    call gfx_draw_string_bold

    ; Last Raw Scancode line
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 55
    mov esi, str_bt_last
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    push ebx
    add eax, 56
    cmp byte [btn_last_e0], 1
    jne .lb_no_e0
    mov esi, str_bt_e0
    mov edi, 0x00FFB800
    call gfx_draw_string
    add eax, 24
.lb_no_e0:
    push eax
    mov al, [btn_last_sc]
    mov edi, num_buf
    call fmt_hex8_raw
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 24
    mov esi, str_bt_brk
    mov edi, 0x00FF5050
    cmp byte [btn_last_make], 1
    jne .lb_mk
    mov esi, str_bt_mk
    mov edi, 0x0040F090
.lb_mk:
    call gfx_draw_string
    add eax, 40
    push eax
    push ebx
    mov al, [btn_last_sc]
    mov bl, [btn_last_e0]
    call btn_key_name
    pop ebx
    pop eax
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop ebx
    pop eax

    ; Modifiers + Mouse/TrackPoint pills
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 75
    push eax
    push ebx
    test byte [kbd_shift], 1
    mov esi, str_bt_shf
    call .draw_pill
    add eax, 42
    test byte [kbd_ctrl], 1
    mov esi, str_bt_ctl
    call .draw_pill
    add eax, 42
    test byte [kbd_alt], 1
    mov esi, str_bt_alt
    call .draw_pill
    add eax, 42
    test byte [kbd_caps], 1
    mov esi, str_bt_cap
    call .draw_pill
    add eax, 52
    test byte [ps2_buttons], 1
    mov esi, str_bt_ml
    call .draw_pill
    add eax, 28
    test byte [ps2_buttons], 4
    mov esi, str_bt_mm
    call .draw_pill
    add eax, 28
    test byte [ps2_buttons], 2
    mov esi, str_bt_mr
    call .draw_pill
    add eax, 34
    mov esi, str_bt_whl
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 34
    push eax
    mov eax, [mouse_wheel_total]
    test eax, eax
    jns .whl_pos
    neg eax
    push eax
    mov eax, [esp + 4]
    mov cl, '-'
    mov esi, 0x00FFB800
    call gfx_draw_char
    pop eax
    add dword [esp], 8
.whl_pos:
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    pop ebx
    pop eax

    ; Wacom Pen + Wheel Protocol line
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 95
    push eax
    push ebx
    mov esi, str_bt_pen
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 40
    test byte [pen_buttons], 1
    mov esi, str_bt_tip
    call .draw_pill
    add eax, 42
    test byte [pen_buttons], 2
    mov esi, str_bt_side
    call .draw_pill
    add eax, 48
    test byte [pen_buttons], 4
    mov esi, str_bt_ers
    call .draw_pill
    add eax, 48
    mov esi, str_bt_prs
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 24
    push eax
    mov eax, [pen_pressure]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x0000F0FF
    call gfx_draw_string
    add eax, 64
    mov esi, str_bt_tp3b
    mov edi, 0x00FFB800
    cmp byte [mouse_has_wheel], 1
    jne .m_proto
    mov esi, str_bt_im4b
    mov edi, 0x0040F090
.m_proto:
    call gfx_draw_string
    pop ebx
    pop eax

    ; Recent Raw Event Tape (last 3 events)
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 116
    push eax
    push ebx
    mov esi, str_bt_tape
    mov edi, 0x0080A8C0
    call gfx_draw_string
    add eax, 48
    mov ecx, [btn_log_cnt]
    cmp ecx, 3
    jbe .tape_go
    mov ecx, 3
.tape_go:
    mov edx, [btn_log_head]
    xor edi, edi
.tape_l:
    cmp edi, ecx
    jae .tape_done
    dec edx
    and edx, BTN_LOG_MAX - 1
    push ebx
    push ecx
    push edx
    push edi
    lea esi, [BTN_RAM_BASE + BTN_LOG_OFF + edx*4]
    mov ch, [esi + 0]                   ; e0
    mov cl, [esi + 1]                   ; sc
    mov dl, [esi + 2]                   ; make
    push edx
    test ch, ch
    jz .tp_no_e0
    push esi
    mov esi, str_bt_e0
    mov edi, 0x00FFB800
    call gfx_draw_string
    pop esi
    add eax, 20
.tp_no_e0:
    push eax
    mov al, cl
    mov edi, num_buf
    call fmt_hex8_raw
    pop eax
    pop edx
    mov esi, num_buf
    mov edi, 0x0040F090
    test dl, dl
    jnz .tp_col
    mov edi, 0x00906060
.tp_col:
    call gfx_draw_string
    add eax, 28
    pop edi
    pop edx
    pop ecx
    pop ebx
    inc edi
    jmp .tape_l
.tape_done:
    pop ebx
    pop eax

    ; --- Learn Mode Banner or Column Header (y=156..176) ---
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 156
    mov ecx, [cli_w]
    sub ecx, 20
    mov edx, 19
    cmp byte [btn_learn_mode], 1
    jne .col_hdr
    mov esi, 0x006A0040
    call gfx_fill_rect
    add eax, 8
    add ebx, 1
    mov esi, str_bt_learn_ban
    mov edi, 0x00FFFFFF
    call gfx_draw_string_bold
    jmp .draw_rows
.col_hdr:
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    add eax, 6
    add ebx, 1
    mov esi, str_bt_col_hdr
    mov edi, [thm_accent]
    call gfx_draw_string

.draw_rows:
    ; 8 visible rows at y=176..352
    xor ecx, ecx
.rl:
    cmp ecx, BTN_VIS_ROWS
    jae .rows_done
    mov edx, ecx
    add edx, [btn_scroll]
    cmp edx, BTN_MAX_SLOTS
    jae .rows_done

    push ecx
    push edx
    mov eax, [cli_x]
    add eax, 10
    mov ebx, ecx
    imul ebx, 22
    add ebx, 176
    add ebx, [cli_y]
    mov ecx, [cli_w]
    sub ecx, 20
    mov [bt_ry], ebx

    ; Row background (highlight selected slot)
    mov esi, [thm_cell_dim]
    test edx, 1
    jz .r_bg
    mov esi, [thm_cell_bg]
.r_bg:
    cmp edx, [btn_sel_slot]
    jne .r_fill
    mov esi, [thm_menu_hl_bg]
.r_fill:
    push edx
    mov edx, 21
    call gfx_fill_rect
    pop edx

    ; Slot number
    push edx
    add eax, 6
    add ebx, 2
    mov eax, edx
    inc eax
    mov edi, num_buf
    call fmt_dec
    mov eax, [cli_x]
    add eax, 16
    mov ebx, [bt_ry]
    add ebx, 2
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop edx

    ; Trigger (E0 XX Name or <unassigned>)
    imul ebp, edx, BTN_SLOT_SZ
    add ebp, BTN_RAM_BASE
    mov eax, [cli_x]
    add eax, 48
    mov ebx, [bt_ry]
    add ebx, 2
    cmp byte [ebp + 1], 0
    jne .r_trig
    mov esi, str_bt_unass
    mov edi, 0x00708898
    call gfx_draw_string
    jmp .r_act
.r_trig:
    cmp byte [ebp + 0], 1
    jne .r_no_e0
    mov esi, str_bt_e0
    mov edi, 0x00FFB800
    call gfx_draw_string
    add eax, 24
.r_no_e0:
    push eax
    mov al, [ebp + 1]
    mov edi, num_buf
    call fmt_hex8_raw
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 26
    push eax
    push ebx
    mov al, [ebp + 1]
    mov bl, [ebp + 0]
    call btn_key_name
    pop ebx
    pop eax
    mov edi, [thm_panel_fg]
    mov ecx, 16
    call gfx_draw_string_trunc

.r_act:
    movzx eax, byte [ebp + 2]
    cmp eax, BTN_ACT_COUNT
    jb .r_act_ok
    xor eax, eax
.r_act_ok:
    mov esi, [btn_act_names + eax*4]
    mov eax, [cli_x]
    add eax, 266
    mov ebx, [bt_ry]
    add ebx, 2
    mov edi, 0x0040F090
    cmp byte [ebp + 2], 0
    jne .r_act_d
    mov edi, 0x00708898
.r_act_d:
    call gfx_draw_string

    pop edx
    pop ecx
    inc ecx
    jmp .rl

.rows_done:
    ; Control button row (y=358..382)
    mov eax, 10
    mov ebx, 358
    mov ecx, 62
    mov esi, str_bt_btn_lrn
    call diag_draw_btn
    mov eax, 76
    mov ebx, 358
    mov ecx, 78
    mov esi, str_bt_btn_act
    call diag_draw_btn
    mov eax, 158
    mov ebx, 358
    mov ecx, 56
    mov esi, str_bt_btn_clr
    call diag_draw_btn
    mov eax, 218
    mov ebx, 358
    mov ecx, 52
    mov esi, str_bt_btn_sav
    call diag_draw_btn
    mov eax, 274
    mov ebx, 358
    mov ecx, 82
    mov esi, str_bt_btn_def
    call diag_draw_btn
    mov eax, 364
    mov ebx, 358
    mov ecx, 40
    mov esi, str_bt_btn_up
    call diag_draw_btn
    mov eax, 408
    mov ebx, 358
    mov ecx, 40
    mov esi, str_bt_btn_dn
    call diag_draw_btn

    ; Status line (y=386)
    mov eax, [cli_x]
    add eax, 12
    mov ebx, [cli_y]
    add ebx, 388
    mov esi, [btn_status_ptr]
    mov edi, [thm_accent]
    call gfx_draw_string

    popad
    ret

; Local helper: draw active/inactive pill based on ZF (ZF=0 means active!)
.draw_pill:
    pushfd
    push eax
    push ebx
    push ecx
    push edx
    push esi
    mov ecx, 38
    mov edx, 16
    mov edi, 0x00004C66
    jnz .dp_bg
    mov edi, 0x00132230
.dp_bg:
    mov esi, edi
    call gfx_fill_rect
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    popfd
    pushfd
    push eax
    push ebx
    push esi
    mov edi, 0x0000F0FF
    jnz .dp_tx
    mov edi, 0x00587488
.dp_tx:
    add eax, 3
    call gfx_draw_string
    pop esi
    pop ebx
    pop eax
    popfd
    ret

; ----------------------------------------------------------------------------
; Data, Defaults & Tables
; ----------------------------------------------------------------------------
btn_last_e0:        db 0
btn_last_sc:        db 0
btn_last_make:      db 0
btn_learn_mode:     db 0
btn_pending_action: db 0
btn_sel_slot:       dd 0
btn_scroll:         dd 0
btn_log_head:       dd 0
btn_log_cnt:        dd 0
btn_status_ptr:     dd str_bt_st_ready
bt_ry:              dd 0
btn_char_tmp:       db 0, 0

; 12 x 8B default bindings for IBM ThinkPad X41 Tablet
btn_default_table:
    db 1, 0x6A, BTN_ACT_WEB_BACK, 1  ; E0 6A Browser Back
    dd 0
    db 1, 0x69, BTN_ACT_WEB_FWD,  1  ; E0 69 Browser Forward
    dd 0
    db 1, 0x30, BTN_ACT_SCROLL_UP, 1 ; E0 30 Vol Up -> Scroll Up
    dd 0
    db 1, 0x2E, BTN_ACT_SCROLL_DN, 1 ; E0 2E Vol Dn -> Scroll Down
    dd 0
    db 1, 0x20, BTN_ACT_CHIME,    1  ; E0 20 Mute -> Chime
    dd 0
    db 1, 0x71, BTN_ACT_THEME,    1  ; E0 71 X41 Rotate -> Cycle Theme
    dd 0
    db 1, 0x6D, BTN_ACT_START,    1  ; E0 6D X41 Media -> Start Menu
    dd 0
    db 1, 0x6C, BTN_ACT_ALTTAB,   1  ; E0 6C X41 Toolbox -> Alt+Tab
    dd 0
    db 1, 0x5D, BTN_ACT_SHOWDESK, 1  ; E0 5D Apps/Menu -> Show Desktop
    dd 0
    db 0, 0x00, BTN_ACT_NONE,     0  ; User slot 10
    dd 0
    db 0, 0x00, BTN_ACT_NONE,     0  ; User slot 11
    dd 0
    db 0, 0x00, BTN_ACT_NONE,     0  ; User slot 12
    dd 0

btn_act_names:
    dd str_ba_0, str_ba_1, str_ba_2, str_ba_3, str_ba_4, str_ba_5
    dd str_ba_6, str_ba_7, str_ba_8, str_ba_9, str_ba_10, str_ba_11
    dd str_ba_12, str_ba_13, str_ba_14, str_ba_15, str_ba_16, str_ba_17

str_ba_0:  db "(None)", 0
str_ba_1:  db "Start Menu", 0
str_ba_2:  db "Alt+Tab Switch", 0
str_ba_3:  db "Show Desktop", 0
str_ba_4:  db "Browser Back", 0
str_ba_5:  db "Browser Fwd", 0
str_ba_6:  db "Scroll Up", 0
str_ba_7:  db "Scroll Down", 0
str_ba_8:  db "Perf Monitor", 0
str_ba_9:  db "Terminal", 0
str_ba_10: db "Cyber Browser", 0
str_ba_11: db "Calendar", 0
str_ba_12: db "Gemini AI", 0
str_ba_13: db "Greenhouse", 0
str_ba_14: db "Cycle Theme", 0
str_ba_15: db "Play Chime", 0
str_ba_16: db "Toggle Max", 0
str_ba_17: db "Close Window", 0

btn_fn_names:
    dd str_kn_f1, str_kn_f2, str_kn_f3, str_kn_f4, str_kn_f5
    dd str_kn_f6, str_kn_f7, str_kn_f8, str_kn_f9, str_kn_f10

str_kn_f1:    db "F1", 0
str_kn_f2:    db "F2", 0
str_kn_f3:    db "F3", 0
str_kn_f4:    db "F4", 0
str_kn_f5:    db "F5", 0
str_kn_f6:    db "F6", 0
str_kn_f7:    db "F7", 0
str_kn_f8:    db "F8", 0
str_kn_f9:    db "F9", 0
str_kn_f10:   db "F10", 0
str_kn_f11:   db "F11", 0
str_kn_f12:   db "F12", 0
str_kn_esc:   db "Esc", 0
str_kn_bksp:  db "Bksp", 0
str_kn_tab:   db "Tab", 0
str_kn_enter: db "Enter", 0
str_kn_space: db "Space", 0
str_kn_shift: db "Shift", 0
str_kn_ctrl:  db "Ctrl", 0
str_kn_alt:   db "Alt", 0
str_kn_caps:  db "Caps", 0
str_kn_bback: db "Back", 0
str_kn_bfwd:  db "Fwd", 0
str_kn_volup: db "Vol+", 0
str_kn_voldn: db "Vol-", 0
str_kn_mute:  db "Mute", 0
str_kn_xrot:  db "X41Rot", 0
str_kn_xmed:  db "X41Med", 0
str_kn_xtool: db "X41Tl", 0
str_kn_win:   db "WinKey", 0
str_kn_menu:  db "Menu", 0
str_kn_up:    db "Up", 0
str_kn_dn:    db "Down", 0
str_kn_left:  db "Left", 0
str_kn_right: db "Right", 0
str_kn_pgup:  db "PgUp", 0
str_kn_pgdn:  db "PgDn", 0
str_kn_home:  db "Home", 0
str_kn_end:   db "End", 0
str_kn_del:   db "Del", 0
str_kn_rctrl: db "RCtrl", 0
str_kn_ralt:  db "RAlt", 0
str_kn_none:  db "None", 0
str_kn_key:   db "Key/Btn", 0

str_bt_hdr:       db "LIVE INPUT & X41T BUTTON MONITOR", 0
str_bt_last:      db "Last:", 0
str_bt_e0:        db "E0", 0
str_bt_mk:        db "MAKE", 0
str_bt_brk:       db "BRK ", 0
str_bt_shf:       db "SHF", 0
str_bt_ctl:       db "CTL", 0
str_bt_alt:       db "ALT", 0
str_bt_cap:       db "CAP", 0
str_bt_ml:        db "L", 0
str_bt_mm:        db "M", 0
str_bt_mr:        db "R", 0
str_bt_whl:       db "Whl:", 0
str_bt_pen:       db "Pen:", 0
str_bt_tip:       db "TIP", 0
str_bt_side:      db "SID", 0
str_bt_ers:       db "ERS", 0
str_bt_prs:       db "P:", 0
str_bt_tp3b:      db "(3B TrackPt)", 0
str_bt_im4b:      db "(4B Wheel)", 0
str_bt_tape:      db "Tape:", 0
str_bt_learn_ban: db "PRESS ANY BUTTON NOW (ESC = Cancel)", 0
str_bt_col_hdr:   db "#   TRIGGER (SCANCODE)        MAPPED ACTION", 0
str_bt_unass:     db "(unassigned)", 0
str_bt_btn_lrn:   db "Learn", 0
str_bt_btn_act:   db "Action>", 0
str_bt_btn_clr:   db "Clear", 0
str_bt_btn_sav:   db "Save", 0
str_bt_btn_def:   db "Defaults", 0
str_bt_btn_up:    db "Up", 0
str_bt_btn_dn:    db "Dn", 0

str_bt_st_ready:  db "Select a slot, click [Learn], press any button.", 0
str_bt_st_wait:   db "Waiting for physical button/key press...", 0
str_bt_st_lrn:    db "Captured! Click [Action>] then [Save].", 0
str_bt_st_canc:   db "Learn cancelled.", 0
str_bt_st_clr:    db "Slot cleared. Click [Save] to persist.", 0
str_bt_st_sav:    db "Saved bindings to HackFS buttons.cfg!", 0
str_bt_st_def:    db "Loaded X41 Tablet default button bindings.", 0
