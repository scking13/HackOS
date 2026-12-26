; ============================================================================
; HackOS 95 - Cyber 95 / Classic 95 / Neon Synth Window Manager (v0.11)
; ============================================================================

WIN_COUNT       equ 12
WIN_PROGMGR     equ 0
WIN_CALENDAR    equ 1
WIN_DIAG        equ 2
WIN_NOTEPAD     equ 3
WIN_PAINT       equ 4
WIN_TERM        equ 5
WIN_WEB         equ 6
WIN_FILES       equ 7
WIN_GEMINI      equ 8
WIN_GREENHOUSE  equ 9
WIN_PERFMON     equ 10
WIN_MEDIA       equ 11

WIN_STRUCT_SZ   equ 32
WF_X            equ 0
WF_Y            equ 4
WF_W            equ 8
WF_H            equ 12
WF_STATE        equ 16  ; 0=closed, 1=open, 2=minimized
WF_MAXED        equ 17
WF_TITLE        equ 20

WIN_FRAME       equ 4
WIN_TITLE_H     equ 22
WIN_MENU_H      equ 20
WIN_CLIENT_DY   equ 47

COL_BLACK       equ 0x00000000
COL_WHITE       equ 0x00FFFFFF
COL_SILVER      equ 0x00C0C0C0
COL_DKGRAY      equ 0x00808080
COL_NAVY        equ 0x00000080
COL_RED         equ 0x00C00000
COL_GREEN       equ 0x00008000
COL_BLUE        equ 0x000000C0
COL_YELLOW      equ 0x00FFFF00
COL_MAGENTA     equ 0x00800080

; ----------------------------------------------------------------------------
; gui_apply_theme: populates active thm_* color globals from [theme_id]
;   0 = Cyber 95 (default)
;   1 = Classic 95
;   2 = Neon Synth
; ----------------------------------------------------------------------------
gui_apply_theme:
    cmp byte [theme_id], 1
    je .classic95
    cmp byte [theme_id], 2
    je .synth95

    ; --- 0: Cyber 95 ---
    mov dword [thm_desktop],      0x0008121C
    mov dword [thm_grid_bg],      0x0011283C
    mov dword [thm_deck_bg],      0x001B2A3A
    mov dword [thm_frame],        0x001B2A3A
    mov dword [thm_bevel_hi],     0x003D6888
    mov dword [thm_bevel_mid_hi], 0x00263B50
    mov dword [thm_bevel_lo],     0x000F1924
    mov dword [thm_bevel_dk],     0x00050A10
    mov dword [thm_btn_bg],       0x001F3244
    mov dword [thm_btn_fg],       0x00D8F4FF
    mov dword [thm_title_act],    0x00003464
    mov dword [thm_title_act2],   0x00008CB4
    mov dword [thm_title_fg],     0x00E8FCFF
    mov dword [thm_title_ina],    0x00131E2A
    mov dword [thm_title_ina2],   0x00203042
    mov dword [thm_title_ina_fg], 0x008AA4B8
    mov dword [thm_menu_bg],      0x00162432
    mov dword [thm_menu_fg],      0x00D8F4FF
    mov dword [thm_menu_hl_bg],   0x00005C88
    mov dword [thm_menu_hl_fg],   0x00FFFFFF
    mov dword [thm_accent],       0x0000F0FF
    mov dword [thm_accent2],      0x00FF2090
    mov dword [thm_panel_bg],     0x000B1520
    mov dword [thm_panel_fg],     0x00E0F2FF
    mov dword [thm_cell_bg],      0x00132A3C
    mov dword [thm_cell_dim],     0x0009131E
    mov dword [thm_grid_line],    0x00244A64
    mov dword [thm_today_bg],     0x0000D0E0
    mov dword [thm_sel_bg],       0x00FFB800
    mov dword [thm_hor_sky1],     0x00030812
    mov dword [thm_hor_sky2],     0x000C2846
    mov dword [thm_hor_floor1],   0x0008182C
    mov dword [thm_hor_floor2],   0x0003070D
    mov dword [thm_hor_grid],     0x0010506C
    ret

.classic95:
    ; --- 1: Classic Windows 95 ---
    mov dword [thm_desktop],      0x00008080
    mov dword [thm_grid_bg],      0x00006E6E
    mov dword [thm_deck_bg],      0x00C0C0C0
    mov dword [thm_frame],        0x00C0C0C0
    mov dword [thm_bevel_hi],     0x00FFFFFF
    mov dword [thm_bevel_mid_hi], 0x00DFDFDF
    mov dword [thm_bevel_lo],     0x00808080
    mov dword [thm_bevel_dk],     0x00000000
    mov dword [thm_btn_bg],       0x00C0C0C0
    mov dword [thm_btn_fg],       0x00000000
    mov dword [thm_title_act],    0x00000080
    mov dword [thm_title_act2],   0x001084D0
    mov dword [thm_title_fg],     0x00FFFFFF
    mov dword [thm_title_ina],    0x00808080
    mov dword [thm_title_ina2],   0x00B5B5B5
    mov dword [thm_title_ina_fg], 0x00DFDFDF
    mov dword [thm_menu_bg],      0x00C0C0C0
    mov dword [thm_menu_fg],      0x00000000
    mov dword [thm_menu_hl_bg],   0x00000080
    mov dword [thm_menu_hl_fg],   0x00FFFFFF
    mov dword [thm_accent],       0x00000080
    mov dword [thm_accent2],      0x001084D0
    mov dword [thm_panel_bg],     0x00FFFFFF
    mov dword [thm_panel_fg],     0x00000000
    mov dword [thm_cell_bg],      0x00F0F0F0
    mov dword [thm_cell_dim],     0x00DCDCDC
    mov dword [thm_grid_line],    0x00808080
    mov dword [thm_today_bg],     0x0080E0FF
    mov dword [thm_sel_bg],       0x00FFFF00
    mov dword [thm_hor_sky1],     0x00004060
    mov dword [thm_hor_sky2],     0x00008080
    mov dword [thm_hor_floor1],   0x00006060
    mov dword [thm_hor_floor2],   0x00003848
    mov dword [thm_hor_grid],     0x0000A0A0
    ret

.synth95:
    ; --- 2: Neon Synth ---
    mov dword [thm_desktop],      0x000D0618
    mov dword [thm_grid_bg],      0x00261240
    mov dword [thm_deck_bg],      0x00201530
    mov dword [thm_frame],        0x00201530
    mov dword [thm_bevel_hi],     0x005A3882
    mov dword [thm_bevel_mid_hi], 0x0033204C
    mov dword [thm_bevel_lo],     0x00120A1E
    mov dword [thm_bevel_dk],     0x0006030C
    mov dword [thm_btn_bg],       0x002A1C40
    mov dword [thm_btn_fg],       0x00F4DCFF
    mov dword [thm_title_act],    0x00A80064
    mov dword [thm_title_act2],   0x001E2888
    mov dword [thm_title_fg],     0x00FFFFFF
    mov dword [thm_title_ina],    0x00181026
    mov dword [thm_title_ina2],   0x0028183C
    mov dword [thm_title_ina_fg], 0x00A084B8
    mov dword [thm_menu_bg],      0x001A1028
    mov dword [thm_menu_fg],      0x00F4DCFF
    mov dword [thm_menu_hl_bg],   0x0090005C
    mov dword [thm_menu_hl_fg],   0x00FFFFFF
    mov dword [thm_accent],       0x00FF2A9D
    mov dword [thm_accent2],      0x0000F0FF
    mov dword [thm_panel_bg],     0x0010081E
    mov dword [thm_panel_fg],     0x00F4E4FF
    mov dword [thm_cell_bg],      0x001D1030
    mov dword [thm_cell_dim],     0x000D0618
    mov dword [thm_grid_line],    0x004A246E
    mov dword [thm_today_bg],     0x00FF2A9D
    mov dword [thm_sel_bg],       0x0000E8FF
    mov dword [thm_hor_sky1],     0x00080214
    mov dword [thm_hor_sky2],     0x003A0A4A
    mov dword [thm_hor_floor1],   0x001E0830
    mov dword [thm_hor_floor2],   0x00090312
    mov dword [thm_hor_grid],     0x008A1A6C
    ret

; ----------------------------------------------------------------------------
; gui_init
; ----------------------------------------------------------------------------
gui_init:
    pushad
    call gui_apply_theme

    ; Initialize calendar events & RTC view
    call cal_init
    call gui_refresh_datetime_strings

    ; Adjust layout if running on compact 640x480 screen
    cmp dword [screen_w], 800
    jge .layout_ok
    mov dword [win_table + WIN_CALENDAR*WIN_STRUCT_SZ + WF_X], 112
    mov dword [win_table + WIN_CALENDAR*WIN_STRUCT_SZ + WF_Y], 8
    mov dword [win_table + WIN_DIAG*WIN_STRUCT_SZ     + WF_X], 172
    mov dword [win_table + WIN_DIAG*WIN_STRUCT_SZ     + WF_Y], 16
    mov dword [win_table + WIN_DIAG*WIN_STRUCT_SZ     + WF_STATE], 0
    mov dword [win_table + WIN_PAINT*WIN_STRUCT_SZ    + WF_X], 40
    mov dword [win_table + WIN_PAINT*WIN_STRUCT_SZ    + WF_Y], 32
    mov dword [win_table + WIN_NOTEPAD*WIN_STRUCT_SZ  + WF_X], 20
    mov dword [win_table + WIN_NOTEPAD*WIN_STRUCT_SZ  + WF_Y], 32
    mov dword [win_table + WIN_NOTEPAD*WIN_STRUCT_SZ  + WF_W], 580
    mov dword [win_table + WIN_NOTEPAD*WIN_STRUCT_SZ  + WF_H], 400
    mov dword [win_table + WIN_GREENHOUSE*WIN_STRUCT_SZ + WF_X], 4
    mov dword [win_table + WIN_GREENHOUSE*WIN_STRUCT_SZ + WF_Y], 4
    mov dword [win_table + WIN_GREENHOUSE*WIN_STRUCT_SZ + WF_W], 632
    mov dword [win_table + WIN_GREENHOUSE*WIN_STRUCT_SZ + WF_H], 444
.layout_ok:

    mov byte [gui_full_dirty], 1
    popad
    ret

gui_refresh_datetime_strings:
    pushad
    mov edi, cal_clock_buf
    mov al, [rtc_hour]
    call fmt_dec2
    mov byte [edi + 2], ':'
    add edi, 3
    mov al, [rtc_min]
    call fmt_dec2
    mov byte [edi + 2], ':'
    add edi, 3
    mov al, [rtc_sec]
    call fmt_dec2

    mov edi, cal_date_buf
    mov eax, [rtc_year]
    call fmt_dec
    mov byte [edi + 4], '-'
    add edi, 5
    mov al, [rtc_month]
    call fmt_dec2
    mov byte [edi + 2], '-'
    add edi, 3
    mov al, [rtc_day]
    call fmt_dec2
    popad
    ret

; Cycle front window on Alt+Tab
gui_alt_tab:
    pushad
    xor ecx, ecx
.find_open:
    movzx eax, byte [z_order + ecx]
    imul esi, eax, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    je .found
    inc ecx
    cmp ecx, WIN_COUNT - 1
    jb .find_open
    popad
    ret
.found:
    call win_bring_to_front
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; gui_handle_key: modals -> Esc menu close -> desktop icon Enter -> active app
; ----------------------------------------------------------------------------
gui_handle_key:
    pushad
    cmp byte [pen_cal_mode], 0
    je .chk_modal
    cmp al, 27
    jne .done
    mov byte [pen_cal_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_modal:
    cmp byte [active_modal], DLG_NONE
    je .chk_menu
    call gui_modal_key
    jmp .done

.chk_menu:
    cmp byte [active_menu], MENU_NONE
    je .chk_win
    cmp al, 27
    jne .done
    call gui_close_menus
    jmp .done

.chk_win:
    movzx edx, byte [z_order + WIN_COUNT - 1]
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .chk_desk_enter
    call gui_set_cli_from_win

    cmp dl, WIN_CALENDAR
    je .to_cal
    cmp dl, WIN_DIAG
    je .to_diag
    cmp dl, WIN_NOTEPAD
    je .to_note
    cmp dl, WIN_PAINT
    je .to_paint
    cmp dl, WIN_TERM
    je .to_term
    cmp dl, WIN_WEB
    je .to_web
    cmp dl, WIN_FILES
    je .to_files
    cmp dl, WIN_GEMINI
    je .to_gemini
    cmp dl, WIN_GREENHOUSE
    je .to_gh
    cmp dl, WIN_PERFMON
    je .to_perf
    cmp dl, WIN_MEDIA
    je .to_media
    jmp .done

.chk_desk_enter:
    cmp al, 10
    jne .done
    mov ecx, [desk_sel_idx]
    test ecx, ecx
    js .done
    call gui_launch_desktop_icon
    jmp .done

.to_cal:
    call cal_handle_key
    jmp .done
.to_diag:
    call diag_handle_key
    jmp .done
.to_term:
    call term_handle_key
    jmp .done
.to_web:
    call web_handle_key
    jmp .done
.to_files:
    call files_handle_key
    jmp .done
.to_gemini:
    call gem_handle_key
    jmp .done
.to_gh:
    call gh_handle_key
    jmp .done
.to_perf:
    call perf_handle_key
    jmp .done
.to_media:
    call media_handle_key
    jmp .done

.to_note:
    call note_handle_key
    jmp .done
.to_paint:
    call paint_handle_key
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; gui_handle_mouse: modals, menus, taskbar, desktop icons, drag, resize, apps
; ----------------------------------------------------------------------------
gui_handle_mouse:
    pushad
    ; Drain PS/2 IntelliMouse wheel / TrackPoint middle-scroll delta
    call ps2_pop_wheel
    test eax, eax
    jz .no_wheel
    call gui_handle_wheel
.no_wheel:
    mov al, [mouse_buttons]
    mov ah, [mouse_prev_btn]
    mov [mouse_prev_btn], al

    ; Check right-button down edge / hold / release (bit 1)
    test al, 2
    jz .chk_rbtn_rel
    test ah, 2
    jnz .chk_rbtn_hold
    call gui_handle_rclick
    jmp .done
.chk_rbtn_hold:
    cmp byte [paint_active], 1
    jne .chk_left
    cmp byte [paint_btn_mode], 2
    jne .chk_left
    call paint_handle_drag
    jmp .done
.chk_rbtn_rel:
    test ah, 2
    jz .chk_left
    cmp byte [paint_active], 1
    jne .chk_left
    cmp byte [paint_btn_mode], 2
    jne .chk_left
    call paint_handle_mouseup

.chk_left:
    mov bl, al
    and bl, 1
    mov bh, ah
    and bh, 1

    cmp bl, 1
    jne .btn_up
    cmp bh, 0
    je .left_down_edge
    jmp .left_held

.btn_up:
    mov byte [drag_win], 0xFF
    mov byte [resize_win], 0xFF
    mov byte [resize_mode], 0
    test bh, 1
    jz .bu_no_pt
    cmp byte [paint_active], 1
    jne .bu_no_pt
    cmp byte [paint_btn_mode], 1
    jne .bu_no_pt
    call paint_handle_mouseup
.bu_no_pt:
    mov byte [note_drag_mode], 0

    ; Update shell hover states (Quick Launch / Menus)
    call gui_update_hover

    ; Live hover URL preview when Web Browser is active & no modal/menu open
    cmp byte [active_modal], DLG_NONE
    jne .done
    cmp byte [active_menu], MENU_NONE
    jne .done
    movzx edx, byte [z_order + WIN_COUNT - 1]
    cmp dl, WIN_WEB
    jne .done
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .done
    mov eax, [mouse_x]
    mov ebx, [mouse_y]
    call web_handle_hover
    jmp .done

.left_down_edge:
    mov eax, [mouse_x]
    mov ebx, [mouse_y]

    ; 1. Active modal dialog captures all clicks
    cmp byte [active_modal], DLG_NONE
    je .ld_menu
    call gui_modal_click
    jmp .done

.ld_menu:
    ; 2. Active dropdown / Start / context menu
    cmp byte [active_menu], MENU_NONE
    je .ld_tb
    call gui_handle_menu_click
    jc .done

.ld_tb:
    ; 3. Bottom Windows 95 Taskbar
    mov ecx, [screen_h]
    sub ecx, TASKBAR_H
    cmp ebx, ecx
    jl .ld_wins
    call handle_taskbar_click
    jmp .done

.ld_wins:
    ; 4. Hit-test open windows front-to-back
    mov ecx, WIN_COUNT - 1
.z_loop:
    movzx edx, byte [z_order + ecx]
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .next_z

    mov eax, [mouse_x]
    mov ebx, [mouse_y]
    cmp eax, [esi + WF_X]
    jl .next_z
    mov edi, [esi + WF_X]
    add edi, [esi + WF_W]
    cmp eax, edi
    jge .next_z
    cmp ebx, [esi + WF_Y]
    jl .next_z
    mov edi, [esi + WF_Y]
    add edi, [esi + WF_H]
    cmp ebx, edi
    jge .next_z

    ; Deselect desktop icon & bring hit window to front
    mov dword [desk_sel_idx], -1
    push eax
    push ebx
    mov eax, edx
    call win_bring_to_front
    pop ebx
    pop eax
    mov byte [gui_full_dirty], 1

    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table

    ; Resize border/corner detection (only if not maximized)
    cmp byte [esi + WF_MAXED], 1
    je .chk_title
    xor ebp, ebp                        ; resize mode: bit0=W, bit1=H
    mov edi, [esi + WF_X]
    add edi, [esi + WF_W]
    sub edi, 14
    mov ecx, [esi + WF_Y]
    add ecx, [esi + WF_H]
    sub ecx, 14
    cmp eax, edi
    jl .rz_chk_edge
    cmp ebx, ecx
    jl .rz_chk_edge
    mov ebp, 3                          ; bottom-right corner
    jmp .rz_start
.rz_chk_edge:
    mov edi, [esi + WF_X]
    add edi, [esi + WF_W]
    sub edi, 6
    cmp eax, edi
    jl .rz_chk_bot
    or ebp, 1
.rz_chk_bot:
    mov ecx, [esi + WF_Y]
    add ecx, [esi + WF_H]
    sub ecx, 6
    cmp ebx, ecx
    jl .rz_eval
    or ebp, 2
.rz_eval:
    test ebp, ebp
    jz .chk_title
.rz_start:
    mov [resize_win], dl
    push eax
    mov eax, ebp
    mov [resize_mode], al
    pop eax
    mov [resize_start_mx], eax
    mov [resize_start_my], ebx
    mov ecx, [esi + WF_W]
    mov [resize_orig_w], ecx
    mov ecx, [esi + WF_H]
    mov [resize_orig_h], ecx
    jmp .done

.chk_title:
    ; Title bar band: y in [wy+4 .. wy+26)
    mov edi, [esi + WF_Y]
    add edi, WIN_FRAME
    cmp ebx, edi
    jl .done
    add edi, WIN_TITLE_H
    cmp ebx, edi
    jge .chk_menubar

    ; Left 14x14 mini icon -> System Menu (wx+4 .. wx+24)
    mov edi, [esi + WF_X]
    add edi, 24
    cmp eax, edi
    jge .chk_win_btns
    mov [ctx_target_win], dl
    mov eax, [esi + WF_X]
    add eax, 4
    mov ebx, [esi + WF_Y]
    add ebx, 26
    mov edi, MENU_SYS
    call gui_open_popup_menu
    jmp .done

.chk_win_btns:
    ; Close [X]: x >= wx + ww - 24
    mov edi, [esi + WF_X]
    add edi, [esi + WF_W]
    sub edi, 24
    cmp eax, edi
    jge .do_close
    ; Maximize/Restore: x >= wx + ww - 46
    sub edi, 22
    cmp eax, edi
    jge .do_max
    ; Minimize: x >= wx + ww - 66
    sub edi, 20
    cmp eax, edi
    jge .do_min

    ; Titlebar double-click toggles Maximize/Restore!
    mov ecx, [pit_ticks]
    mov edi, ecx
    sub edi, [tb_dbl_tick]
    mov [tb_dbl_tick], ecx
    cmp dl, [tb_dbl_win]
    jne .tb_not_dbl
    cmp edi, 50
    ja .tb_not_dbl
    mov byte [tb_dbl_win], 0xFF
    call win_toggle_maximize
    jmp .done
.tb_not_dbl:
    mov [tb_dbl_win], dl

    ; Start dragging
    cmp byte [esi + WF_MAXED], 1
    je .done
    mov [drag_win], dl
    mov ecx, eax
    sub ecx, [esi + WF_X]
    mov [drag_off_x], ecx
    mov ecx, ebx
    sub ecx, [esi + WF_Y]
    mov [drag_off_y], ecx
    jmp .done

.do_close:
    mov byte [esi + WF_STATE], 0
    call gui_promote_next_open
    jmp .done
.do_min:
    mov byte [esi + WF_STATE], 2
    call gui_promote_next_open
    jmp .done
.do_max:
    call win_toggle_maximize
    jmp .done

.chk_menubar:
    ; Menu bar band: y in [wy+26 .. wy+47)
    mov edi, [esi + WF_Y]
    add edi, WIN_CLIENT_DY
    cmp ebx, edi
    jge .chk_client
    sub eax, [esi + WF_X]
    sub eax, WIN_FRAME
    mov ebx, [esi + WF_Y]
    add ebx, WIN_CLIENT_DY
    ; File (6..46), View (50..90), Window (94..152), Help (156..196)
    cmp eax, 6
    jl .done
    cmp eax, 46
    jge .mb_v
    mov eax, [esi + WF_X]
    add eax, 6
    mov edi, MENU_FILE
    call gui_open_popup_menu
    jmp .done
.mb_v:
    cmp eax, 50
    jl .done
    cmp eax, 90
    jge .mb_w
    mov eax, [esi + WF_X]
    add eax, 50
    mov edi, MENU_VIEW
    call gui_open_popup_menu
    jmp .done
.mb_w:
    cmp eax, 94
    jl .done
    cmp eax, 152
    jge .mb_h
    mov eax, [esi + WF_X]
    add eax, 94
    mov edi, MENU_WINDOW
    call gui_open_popup_menu
    jmp .done
.mb_h:
    cmp eax, 156
    jl .done
    cmp eax, 196
    jge .done
    mov eax, [esi + WF_X]
    add eax, 156
    mov edi, MENU_HELP
    call gui_open_popup_menu
    jmp .done

.chk_client:
    call gui_set_cli_from_win
    sub eax, [esi + WF_X]
    sub eax, WIN_FRAME
    sub ebx, [esi + WF_Y]
    sub ebx, WIN_CLIENT_DY
    test ebx, ebx
    jl .done

    cmp dl, WIN_PROGMGR
    je .click_progmgr
    cmp dl, WIN_CALENDAR
    je .click_cal
    cmp dl, WIN_DIAG
    je .click_diag
    cmp dl, WIN_PAINT
    je .click_paint
    cmp dl, WIN_TERM
    je .click_term
    cmp dl, WIN_WEB
    je .click_web
    cmp dl, WIN_FILES
    je .click_files
    cmp dl, WIN_GEMINI
    je .click_gemini
    cmp dl, WIN_GREENHOUSE
    je .click_gh
    cmp dl, WIN_PERFMON
    je .click_perf
    cmp dl, WIN_MEDIA
    je .click_media
    cmp dl, WIN_NOTEPAD
    je .click_note
    jmp .done

.next_z:
    dec ecx
    jns .z_loop

    ; 5. No window hit -> test Desktop Icons (single-click select, double-click launch)
    mov eax, [mouse_x]
    mov ebx, [mouse_y]
    call gui_hit_desktop_icon
    jnc .desk_clear_sel
    mov [desk_sel_idx], ecx
    mov edx, [pit_ticks]
    mov edi, edx
    sub edi, [desk_last_click_t]
    mov [desk_last_click_t], edx
    cmp ecx, [desk_last_click_i]
    jne .di_single
    cmp edi, 50
    ja .di_single
    mov dword [desk_last_click_i], -1
    call gui_launch_desktop_icon
    jmp .done
.di_single:
    mov [desk_last_click_i], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.desk_clear_sel:
    cmp dword [desk_sel_idx], -1
    je .done
    mov dword [desk_sel_idx], -1
    mov byte [gui_full_dirty], 1
    jmp .done

.click_term:
    call term_handle_click
    jmp .done

.click_progmgr:
    cmp ebx, 12
    jl .done
    cmp ebx, 78
    jge .pm_row2
    cmp eax, 10
    jl .done
    cmp eax, 120
    jge .pm1
    mov edi, WIN_CALENDAR
    call win_restore_and_focus
    jmp .done
.pm1:
    cmp eax, 240
    jge .pm2
    mov edi, WIN_DIAG
    call win_restore_and_focus
    jmp .done
.pm2:
    cmp eax, 370
    jge .done
    mov edi, WIN_TERM
    call win_restore_and_focus
    jmp .done
.pm_row2:
    cmp ebx, 134
    jge .pm_gem_bar
    cmp eax, 10
    jl .done
    cmp eax, 100
    jge .pm4
    mov edi, WIN_WEB
    call win_restore_and_focus
    jmp .done
.pm4:
    cmp eax, 198
    jge .pm5
    mov edi, WIN_FILES
    call win_restore_and_focus
    jmp .done
.pm5:
    cmp eax, 296
    jge .pm6
    mov edi, WIN_NOTEPAD
    call win_restore_and_focus
    jmp .done
.pm6:
    cmp eax, 394
    jge .done
    mov edi, WIN_PAINT
    call win_restore_and_focus
    jmp .done
.pm_gem_bar:
    cmp ebx, 138
    jl .done
    cmp ebx, 170
    jge .done
    cmp eax, 197
    jge .pm_gh_bar
    mov edi, WIN_GEMINI
    call win_restore_and_focus
    jmp .done
.pm_gh_bar:
    cmp eax, 380
    jg .done
    call gh_open_window
    jmp .done

.click_cal:    call cal_handle_click
               jmp .done
.click_diag:   call diag_handle_click
               jmp .done
.click_web:    call web_handle_click
               jmp .done
.click_files:  call files_handle_click
               jmp .done
.click_gemini: call gem_handle_click
               jmp .done
.click_gh:     call gh_handle_click
               jmp .done
.click_perf:   call perf_handle_click
               jmp .done
.click_media:  call media_handle_click
               jmp .done

.click_note:
    call note_handle_click
    jmp .done

.click_paint:
    call paint_handle_click
    jmp .done

.left_held:
    ; Resizing active?
    movzx edx, byte [resize_win]
    cmp dl, 0xFF
    je .chk_drag_win
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    test byte [resize_mode], 1
    jz .rz_h
    mov eax, [mouse_x]
    sub eax, [resize_start_mx]
    add eax, [resize_orig_w]
    mov ecx, [win_min_dims + edx*8 + 0]
    cmp eax, ecx
    jge .rz_wmax
    mov eax, ecx
.rz_wmax:
    mov ecx, [screen_w]
    sub ecx, [esi + WF_X]
    cmp eax, ecx
    jle .rz_wset
    mov eax, ecx
.rz_wset:
    mov [esi + WF_W], eax
.rz_h:
    test byte [resize_mode], 2
    jz .rz_done
    mov eax, [mouse_y]
    sub eax, [resize_start_my]
    add eax, [resize_orig_h]
    mov ecx, [win_min_dims + edx*8 + 4]
    cmp eax, ecx
    jge .rz_hmax
    mov eax, ecx
.rz_hmax:
    mov ecx, [screen_h]
    sub ecx, TASKBAR_H
    sub ecx, [esi + WF_Y]
    cmp eax, ecx
    jle .rz_hset
    mov eax, ecx
.rz_hset:
    mov [esi + WF_H], eax
.rz_done:
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_drag_win:
    movzx edx, byte [drag_win]
    cmp dl, 0xFF
    je .chk_paint_drag
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table

    mov eax, [mouse_x]
    sub eax, [drag_off_x]
    cmp eax, 0
    jge .dx_ok
    xor eax, eax
.dx_ok:
    mov ecx, [screen_w]
    sub ecx, 60
    cmp eax, ecx
    jle .dx_set
    mov eax, ecx
.dx_set:
    mov [esi + WF_X], eax

    mov ebx, [mouse_y]
    sub ebx, [drag_off_y]
    cmp ebx, 0
    jge .dy_ok
    xor ebx, ebx
.dy_ok:
    mov ecx, [screen_h]
    sub ecx, TASKBAR_H + 28
    cmp ebx, ecx
    jle .dy_set
    mov ebx, ecx
.dy_set:
    mov [esi + WF_Y], ebx
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_paint_drag:
    cmp byte [paint_active], 1
    jne .chk_note_drag
    call paint_handle_drag
    jmp .done
.chk_note_drag:
    cmp byte [note_drag_mode], 0
    je .done
    call note_handle_drag

.done:
    popad
    ret

; Right-click handler (taskbar context, window titlebar context, desktop context)
gui_handle_rclick:
    pushad
    cmp byte [active_modal], DLG_NONE
    jne .rc_done
    mov eax, [mouse_x]
    mov ebx, [mouse_y]

    ; Taskbar right-click?
    mov ecx, [screen_h]
    sub ecx, TASKBAR_H
    cmp ebx, ecx
    jl .rc_wins
    call handle_taskbar_rclick
    popad
    ret

.rc_wins:
    ; Check open windows front-to-back; right-click titlebar -> MENU_SYS
    mov ecx, WIN_COUNT - 1
.rc_zl:
    movzx edx, byte [z_order + ecx]
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .rc_nz
    cmp eax, [esi + WF_X]
    jl .rc_nz
    mov edi, [esi + WF_X]
    add edi, [esi + WF_W]
    cmp eax, edi
    jge .rc_nz
    cmp ebx, [esi + WF_Y]
    jl .rc_nz
    mov edi, [esi + WF_Y]
    add edi, [esi + WF_H]
    cmp ebx, edi
    jge .rc_nz
    ; Inside window: if on titlebar open MENU_SYS; if Paint client call rclick
    mov edi, [esi + WF_Y]
    add edi, WIN_FRAME + WIN_TITLE_H
    cmp ebx, edi
    jge .rc_in_cli
    mov [ctx_target_win], dl
    mov edi, MENU_SYS
    call gui_open_popup_menu
    popad
    ret
.rc_in_cli:
    mov edi, [esi + WF_Y]
    add edi, WIN_CLIENT_DY
    cmp ebx, edi
    jl .rc_done
    push eax
    push ebx
    mov eax, edx
    call win_bring_to_front
    pop ebx
    pop eax
    cmp dl, WIN_PAINT
    jne .rc_edit_ctx
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    sub eax, [esi + WF_X]
    sub eax, WIN_FRAME
    sub ebx, [esi + WF_Y]
    sub ebx, WIN_CLIENT_DY
    call paint_handle_rclick
    popad
    ret
.rc_edit_ctx:
    ; Text-capable apps open Win95 Cut/Copy/Paste/Select All/Clear context menu
    cmp dl, WIN_NOTEPAD
    je .rc_open_edit
    cmp dl, WIN_TERM
    je .rc_open_edit
    cmp dl, WIN_WEB
    je .rc_open_edit
    cmp dl, WIN_GEMINI
    je .rc_open_edit
    cmp dl, WIN_DIAG
    je .rc_open_edit
    cmp dl, WIN_GREENHOUSE
    je .rc_open_edit
    cmp dl, WIN_FILES
    je .rc_open_edit
    cmp dl, WIN_MEDIA
    je .rc_open_edit
    cmp dl, WIN_CALENDAR
    jne .rc_done
.rc_open_edit:
    mov [ctx_target_win], dl
    mov edi, MENU_EDIT_CTX
    call gui_open_popup_menu
    popad
    ret
.rc_nz:
    dec ecx
    jns .rc_zl

    ; Empty desktop right-click -> MENU_DESK_CTX
    mov edi, MENU_DESK_CTX
    call gui_open_popup_menu
.rc_done:
    popad
    ret

win_bring_to_front:
    pushad
    xor ecx, ecx
.find:
    cmp [z_order + ecx], al
    je .found
    inc ecx
    cmp ecx, WIN_COUNT
    jb .find
    popad
    ret
.found:
    cmp ecx, WIN_COUNT - 1
    je .done
.shift:
    mov bl, [z_order + ecx + 1]
    mov [z_order + ecx], bl
    inc ecx
    cmp ecx, WIN_COUNT - 1
    jb .shift
    mov [z_order + WIN_COUNT - 1], al
.done:
    popad
    ret

win_restore_and_focus:
    pushad
    imul esi, edi, WIN_STRUCT_SZ
    add esi, win_table
    mov byte [esi + WF_STATE], 1
    mov eax, edi
    call win_bring_to_front
    popad
    ret

win_toggle_maximize:
    pushad
    cmp byte [esi + WF_MAXED], 0
    jne .restore
    imul edi, edx, 16
    add edi, win_saved_rects
    mov eax, [esi + WF_X]
    mov [edi + 0], eax
    mov eax, [esi + WF_Y]
    mov [edi + 4], eax
    mov eax, [esi + WF_W]
    mov [edi + 8], eax
    mov eax, [esi + WF_H]
    mov [edi + 12], eax
    mov dword [esi + WF_X], 0
    mov dword [esi + WF_Y], 0
    mov eax, [screen_w]
    mov [esi + WF_W], eax
    mov eax, [screen_h]
    sub eax, TASKBAR_H
    mov [esi + WF_H], eax
    mov byte [esi + WF_MAXED], 1
    popad
    ret
.restore:
    imul edi, edx, 16
    add edi, win_saved_rects
    mov eax, [edi + 0]
    mov [esi + WF_X], eax
    mov eax, [edi + 4]
    mov [esi + WF_Y], eax
    mov eax, [edi + 8]
    mov [esi + WF_W], eax
    mov eax, [edi + 12]
    mov [esi + WF_H], eax
    mov byte [esi + WF_MAXED], 0
    popad
    ret

; ----------------------------------------------------------------------------
; gui_render_scene: Wallpaper -> Icons -> Windows -> Taskbar -> Menus -> Modal
; ----------------------------------------------------------------------------
gui_render_scene:
    pushad

    ; 1. Desktop Wallpaper + HUD watermark
    call gui_draw_wallpaper

    ; 2. Desktop Icons
    call gui_draw_desktop_icons

    ; 3. Open Windows back-to-front
    xor ecx, ecx
.wloop:
    movzx edx, byte [z_order + ecx]
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .wnext
    xor edi, edi
    cmp ecx, WIN_COUNT - 1
    jne .draw_w
    mov edi, 1
.draw_w:
    call draw_window
.wnext:
    inc ecx
    cmp ecx, WIN_COUNT
    jb .wloop

    ; 4. Bottom Windows 95 Taskbar
    call draw_taskbar

    ; 5. Open Start / Dropdown / Context Menus
    call gui_draw_menus

    ; 6. Active Modal Dialog
    call gui_draw_modal

    ; 7. Full-screen 2-point Wacom calibration overlay (if active)
    cmp byte [pen_cal_mode], 0
    je .scene_done
    call draw_wacom_cal_overlay

.scene_done:
    popad
    ret

draw_wacom_cal_overlay:
    pushad
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [screen_h]
    mov esi, 0x0007121A
    call gfx_fill_rect

    mov eax, CAL_MARGIN_PX
    mov ebx, CAL_MARGIN_PX
    mov esi, str_cal_tl
    cmp byte [pen_cal_mode], 1
    je .draw_t
    mov eax, [screen_w]
    sub eax, CAL_MARGIN_PX
    mov ebx, [screen_h]
    sub ebx, CAL_MARGIN_PX
    mov esi, str_cal_br
.draw_t:
    push eax
    push ebx
    mov eax, [screen_w]
    sub eax, 360
    shr eax, 1
    mov ebx, [screen_h]
    shr ebx, 1
    mov edi, 0x0000F0FF
    call gfx_draw_string
    pop ebx
    pop eax

    push eax
    push ebx
    sub eax, 18
    mov ecx, 37
    mov esi, 0x00FF2090
    call gfx_hline
    pop ebx
    pop eax
    push eax
    push ebx
    sub ebx, 18
    mov edx, 37
    mov esi, 0x00FF2090
    call gfx_vline
    pop ebx
    pop eax
    sub eax, 6
    sub ebx, 6
    mov ecx, 13
    mov edx, 13
    mov esi, 0x0000F0FF
    call gfx_rect_outline
    popad
    ret

; ----------------------------------------------------------------------------
; draw_window: Win95 4-color bevel + drop shadow + gradient titlebar + menu
; ----------------------------------------------------------------------------
draw_window:
    pushad
    mov [cur_win_id], edx
    mov [cur_win_ptr], esi
    mov [cur_win_active], edi

    mov eax, [esi + WF_X]
    mov ebx, [esi + WF_Y]
    mov ecx, [esi + WF_W]
    mov edx, [esi + WF_H]

    ; Translucent drop shadow (if enabled & not maximized)
    cmp byte [opt_shadows], 1
    jne .dw_frame
    cmp byte [esi + WF_MAXED], 1
    je .dw_frame
    push eax
    push ebx
    push ecx
    push edx
    add eax, 4
    add ebx, 4
    call gfx_shadow_rect
    pop edx
    pop ecx
    pop ebx
    pop eax

.dw_frame:
    mov esi, [thm_frame]
    call gfx_fill_rect
    xor edi, edi                        ; 2px raised 4-color Win95 bevel
    call gfx_bevel_95

    ; Outer neon glow outline on active window in cyber themes
    cmp dword [cur_win_active], 1
    jne .dw_title
    cmp byte [theme_id], 1
    je .dw_title
    mov esi, [thm_accent]
    call gfx_rect_outline

.dw_title:
    ; Horizontal gradient titlebar (wx+4, wy+4, ww-8, 22)
    push eax
    push ebx
    push ecx
    push edx
    add eax, WIN_FRAME
    add ebx, WIN_FRAME
    sub ecx, WIN_FRAME * 2
    mov edx, WIN_TITLE_H
    mov esi, [thm_title_ina]
    mov edi, [thm_title_ina2]
    cmp dword [cur_win_active], 1
    jne .tb_grad
    mov esi, [thm_title_act]
    mov edi, [thm_title_act2]
.tb_grad:
    call gfx_hgradient_rect

    ; 1px neon accent underline on active titlebar in cyber themes
    cmp dword [cur_win_active], 1
    jne .tb_icon
    cmp byte [theme_id], 1
    je .tb_icon
    push ebx
    add ebx, WIN_TITLE_H - 1
    mov esi, [thm_accent]
    call gfx_hline
    pop ebx

.tb_icon:
    ; Left 14x14 mini app icon at (wx+7, wy+8)
    push eax
    push ebx
    push ecx
    add eax, 3
    add ebx, 4
    mov ecx, [cur_win_id]
    cmp ecx, WIN_GREENHOUSE
    jne .tb_ico_pf
    mov ecx, 15
    jmp .tb_ico_go
.tb_ico_pf:
    cmp ecx, WIN_PERFMON
    jne .tb_ico_md
    mov ecx, 16
    jmp .tb_ico_go
.tb_ico_md:
    cmp ecx, WIN_MEDIA
    jne .tb_ico_go
    mov ecx, 17
.tb_ico_go:
    call draw_mini_icon
    pop ecx
    pop ebx
    pop eax

    ; Left-aligned title text (truncated before button trio)
    push eax
    push ebx
    push ecx
    sub ecx, 96                         ; reserve space for icon + 3 buttons
    cmp ecx, 16
    jge .tb_mc
    mov ecx, 16
.tb_mc:
    shr ecx, 3
    add eax, 21
    add ebx, 3
    mov esi, [cur_win_ptr]
    mov esi, [esi + WF_TITLE]
    mov edi, [thm_title_ina_fg]
    cmp dword [cur_win_active], 1
    jne .tb_t_draw
    mov edi, [thm_title_fg]
    call gfx_draw_string_trunc
    inc eax
    call gfx_draw_string_trunc
    jmp .tb_t_done
.tb_t_draw:
    call gfx_draw_string_trunc
.tb_t_done:
    pop ecx
    pop ebx
    pop eax

    ; --- Right-aligned Win95 button trio (18x16 at wy+7) ---
    ; [X] Close at wx + ww - 24
    push eax
    push ebx
    push ecx
    add eax, ecx
    sub eax, 20
    add ebx, 3
    mov ecx, 18
    mov edx, 16
    mov esi, [thm_btn_bg]
    cmp byte [theme_id], 1
    je .cb_bg
    mov esi, 0x00481830
.cb_bg:
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 5
    add ebx, 4
    push eax
    push ebx
    mov ecx, eax
    add ecx, 7
    mov edx, ebx
    add edx, 7
    mov esi, [thm_btn_fg]
    call gfx_draw_line
    inc eax
    inc ecx
    call gfx_draw_line
    pop ebx
    pop eax
    mov ecx, eax
    add ecx, 7
    mov edx, ebx
    add ebx, 7
    call gfx_draw_line
    inc eax
    inc ecx
    call gfx_draw_line
    pop ecx
    pop ebx
    pop eax

    ; [□] Maximize / [❐] Restore at wx + ww - 46
    push eax
    push ebx
    push ecx
    add eax, ecx
    sub eax, 42
    add ebx, 3
    mov ecx, 18
    mov edx, 16
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    mov esi, [cur_win_ptr]
    cmp byte [esi + WF_MAXED], 1
    je .mb_rest
    ; Hollow box
    add eax, 4
    add ebx, 3
    mov ecx, 10
    mov edx, 9
    mov esi, [thm_btn_fg]
    call gfx_rect_outline
    inc ebx
    call gfx_hline
    jmp .mb_done
.mb_rest:
    ; Double overlapping boxes
    add eax, 6
    add ebx, 2
    mov ecx, 8
    mov edx, 7
    mov esi, [thm_btn_fg]
    call gfx_rect_outline
    sub eax, 3
    add ebx, 3
    call gfx_rect_outline
.mb_done:
    pop ecx
    pop ebx
    pop eax

    ; [_] Minimize at wx + ww - 65
    push eax
    push ebx
    push ecx
    add eax, ecx
    sub eax, 61
    add ebx, 3
    mov ecx, 18
    mov edx, 16
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 4
    add ebx, 10
    mov ecx, 9
    mov edx, 2
    mov esi, [thm_btn_fg]
    call gfx_fill_rect
    pop ecx
    pop ebx
    pop eax

    pop edx
    pop ecx
    pop ebx
    pop eax

    ; Interactive Menu Bar (y = wy + 26 .. wy + 46)
    push eax
    push ebx
    push ecx
    push edx
    add eax, WIN_FRAME
    add ebx, WIN_FRAME + WIN_TITLE_H
    sub ecx, WIN_FRAME * 2
    mov edx, WIN_MENU_H
    mov esi, [thm_menu_bg]
    call gfx_fill_rect
    ; Bottom etched separator
    push ebx
    add ebx, WIN_MENU_H - 1
    mov esi, [thm_bevel_lo]
    call gfx_hline
    pop ebx

    ; 4 menu tabs: File, View, Window, Help
    add ebx, 2
    mov esi, str_mb_file
    add eax, 8
    mov edi, [thm_menu_fg]
    call gfx_draw_string
    add eax, 44
    mov esi, str_mb_view
    call gfx_draw_string
    add eax, 44
    mov esi, str_mb_win
    call gfx_draw_string
    add eax, 58
    mov esi, str_mb_help
    call gfx_draw_string
    pop edx
    pop ecx
    pop ebx
    pop eax

.dw_client:
    ; Client area bounds (EXACTLY WIN_CLIENT_DY = 47 below WF_Y!)
    add eax, WIN_FRAME
    add ebx, WIN_CLIENT_DY
    sub ecx, WIN_FRAME * 2
    sub edx, WIN_CLIENT_DY + WIN_FRAME

    call .dw_dispatch

    ; Draw Win95 bottom-right resize grip ON TOP of client area (if not maximized)
    mov esi, [cur_win_ptr]
    cmp byte [esi + WF_MAXED], 1
    je .dw_done
    mov eax, [esi + WF_X]
    add eax, [esi + WF_W]
    sub eax, 13
    mov ebx, [esi + WF_Y]
    add ebx, [esi + WF_H]
    sub ebx, 4
    mov ecx, eax
    add ecx, 10
    mov edx, ebx
    sub edx, 10
    mov esi, [thm_bevel_hi]
    call gfx_draw_line
    add eax, 4
    add edx, 4
    call gfx_draw_line
    add eax, 4
    add edx, 4
    call gfx_draw_line
.dw_done:
    popad
    ret

.dw_dispatch:
    pushad
    mov edi, [cur_win_id]
    cmp edi, WIN_PROGMGR
    je draw_client_progmgr
    cmp edi, WIN_CALENDAR
    je draw_client_calendar
    cmp edi, WIN_DIAG
    je draw_client_diag
    cmp edi, WIN_NOTEPAD
    je draw_client_notepad
    cmp edi, WIN_PAINT
    je draw_client_paint
    cmp edi, WIN_TERM
    je draw_client_term
    cmp edi, WIN_WEB
    je draw_client_web
    cmp edi, WIN_FILES
    je draw_client_files
    cmp edi, WIN_GEMINI
    je draw_client_gemini
    cmp edi, WIN_GREENHOUSE
    je draw_client_greenhouse
    cmp edi, WIN_PERFMON
    je draw_client_perf
    cmp edi, WIN_MEDIA
    je draw_client_media
    popad
    ret

; ----------------------------------------------------------------------------
; gui_set_cli_from_win: ESI = win_table entry -> updates cli_x/cli_y/cli_w/cli_h
; ----------------------------------------------------------------------------
gui_set_cli_from_win:
    push eax
    mov eax, [esi + WF_X]
    add eax, WIN_FRAME
    mov [cli_x], eax
    mov eax, [esi + WF_Y]
    add eax, WIN_CLIENT_DY
    mov [cli_y], eax
    mov eax, [esi + WF_W]
    sub eax, WIN_FRAME * 2
    mov [cli_w], eax
    mov eax, [esi + WF_H]
    sub eax, WIN_CLIENT_DY + WIN_FRAME
    mov [cli_h], eax
    pop eax
    ret

; ----------------------------------------------------------------------------
; Standardized Responsive UI Kit Primitives (v0.14.0)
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
    call str_len                        ; EAX = label chars
    shl eax, 3                          ; pixel width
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
    jmp .fg_go
.fg_chk_d:
    test edi, 2
    jz .fg_norm
    mov edi, 0x00FF7070
    jmp .fg_go
.fg_norm:
    mov edi, [thm_btn_fg]
.fg_go:
    call gfx_draw_string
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
    call gfx_rect_outline
    push edx
    mov edx, 2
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
    call gfx_draw_string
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
    ; Compute max chars for left text: (cli_w - 30) / 8 (less if right_text set)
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
    pop esi                             ; right_text
    test esi, esi
    jz .done
    call str_len
    shl eax, 3
    mov edx, [cli_x]
    add edx, [cli_w]
    sub edx, 20                         ; clear resize grip
    sub edx, eax
    mov eax, edx
    mov edi, [thm_accent]
    call gfx_draw_string
.done:
    popad
    ret

; ui_draw_panel: EAX=cx, EBX=cy, ECX=w, EDX=h
ui_draw_panel:
    pushad
    add eax, [cli_x]
    add ebx, [cli_y]
    mov esi, 0x0007121A
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline
    popad
    ret

; ----------------------------------------------------------------------------
; Universal Scroll Wheel Dispatch (EAX = signed wheel delta, +down / -up)
; ----------------------------------------------------------------------------
gui_handle_wheel:
    pushad
    test eax, eax
    jz .done
    cmp byte [active_modal], DLG_NONE
    jne .done
    cmp byte [active_menu], MENU_NONE
    jne .done
    mov ebp, eax                        ; save delta

    ; Find topmost open window under (mouse_x, mouse_y)
    mov eax, [mouse_x]
    mov ebx, [mouse_y]
    mov ecx, WIN_COUNT - 1
.find_w:
    movzx edx, byte [z_order + ecx]
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .nw
    cmp eax, [esi + WF_X]
    jl .nw
    mov edi, [esi + WF_X]
    add edi, [esi + WF_W]
    cmp eax, edi
    jge .nw
    cmp ebx, [esi + WF_Y]
    jl .nw
    mov edi, [esi + WF_Y]
    add edi, [esi + WF_H]
    cmp ebx, edi
    jge .nw
    jmp .dispatch
.nw:
    dec ecx
    jns .find_w

    ; Fallback to active front window
    movzx edx, byte [z_order + WIN_COUNT - 1]
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .done

.dispatch:
    call gui_set_cli_from_win
    mov eax, ebp                        ; EAX = signed wheel delta
    cmp dl, WIN_WEB
    je .w_web
    cmp dl, WIN_TERM
    je .w_term
    cmp dl, WIN_NOTEPAD
    je .w_note
    cmp dl, WIN_FILES
    je .w_files
    cmp dl, WIN_GEMINI
    je .w_gem
    cmp dl, WIN_PERFMON
    je .w_perf
    cmp dl, WIN_MEDIA
    je .w_media
    cmp dl, WIN_DIAG
    je .w_diag
    jmp .done

.w_web:
    imul eax, 48
    add eax, [web_scroll_y]
    cmp eax, 0
    jge .ww_ok
    xor eax, eax
.ww_ok:
    mov [web_scroll_y], eax
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
    jmp .done

.w_term:
    test eax, eax
    js .wt_up
    call term_scroll_dn
    jmp .done
.wt_up:
    call term_scroll_up
    jmp .done

.w_note:
    imul eax, 3
    add eax, [note_scroll_line]
    cmp eax, 0
    jge .wn_ok
    xor eax, eax
.wn_ok:
    mov [note_scroll_line], eax
    mov byte [gui_full_dirty], 1
    jmp .done

.w_files:
    call files_handle_wheel
    jmp .done

.w_gem:
    ; gem_scroll offsets draw Y upward (wheel down = positive delta -> increase gem_scroll)
    imul eax, 36
    add eax, [gem_scroll]
    cmp eax, 0
    jge .wg_ok
    xor eax, eax
.wg_ok:
    mov [gem_scroll], eax
    mov byte [gui_full_dirty], 1
    jmp .done

.w_perf:
    call perf_handle_wheel
    jmp .done
.w_media:
    call media_handle_wheel
    jmp .done

.w_diag:
    cmp byte [diag_tab], 4
    jne .wd_pci
    call diag_buttons_wheel
    jmp .done
.wd_pci:
    cmp byte [diag_tab], 3
    jne .done
    test eax, eax
    js .wd_up
    mov eax, [pci_page]
    inc eax
    imul eax, 12
    cmp eax, [pci_count]
    jae .done
    inc dword [pci_page]
    mov byte [gui_full_dirty], 1
    jmp .done
.wd_up:
    cmp dword [pci_page], 0
    je .done
    dec dword [pci_page]
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Unified OS-Wide Clipboard Helpers (shares NOTE_CLIP_ADDR = 0x008B0000!)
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

; sys_clip_paste_line: appends printable clipboard text up to newline / max_len
;   EDI = dst buffer, EBX = ptr to dword len, ECX = max chars
sys_clip_paste_line:
    pushad
    mov edx, [note_clip_len]
    test edx, edx
    jz .done
    mov esi, NOTE_CLIP_ADDR
    mov eax, [ebx]                      ; current len
    mov ebp, ecx                        ; save max chars (don't clobber with byte read!)
    cmp eax, ebp
    jae .done
.pl:
    test edx, edx
    jz .fin
    cmp eax, ebp
    jae .fin
    mov cl, [esi]
    inc esi
    dec edx
    cmp cl, 10
    je .fin
    cmp cl, 13
    je .fin
    cmp cl, 32
    jb .pl
    cmp cl, 126
    ja .pl
    mov [edi + eax], cl
    inc eax
    jmp .pl
.fin:
    mov byte [edi + eax], 0
    mov [ebx], eax
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Client 0: App Hub (legacy Program Manager)
; ----------------------------------------------------------------------------
draw_client_progmgr:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov esi, [thm_panel_bg]
    call gfx_fill_rect

    ; Row 1: Calendar / Diag / Terminal
    mov eax, [cli_x]
    add eax, 44
    mov ebx, [cli_y]
    add ebx, 12
    mov ecx, 5
    call draw_desktop_icon_art
    mov eax, [cli_x]
    add eax, 26
    mov ebx, [cli_y]
    add ebx, 48
    mov esi, str_ico_cal
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 166
    mov ebx, [cli_y]
    add ebx, 12
    mov ecx, 0
    call draw_desktop_icon_art
    mov eax, [cli_x]
    add eax, 162
    mov ebx, [cli_y]
    add ebx, 48
    mov esi, str_ico_diag
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 290
    mov ebx, [cli_y]
    add ebx, 12
    mov ecx, 3
    call draw_desktop_icon_art
    mov eax, [cli_x]
    add eax, 272
    mov ebx, [cli_y]
    add ebx, 48
    mov esi, str_ico_term
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; Row 2: Browser / Files / Notepad / Paintbrush
    mov eax, [cli_x]
    add eax, 34
    mov ebx, [cli_y]
    add ebx, 74
    mov ecx, 1
    call draw_desktop_icon_art
    mov eax, [cli_x]
    add eax, 20
    mov ebx, [cli_y]
    add ebx, 110
    mov esi, str_ico_web
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 132
    mov ebx, [cli_y]
    add ebx, 74
    mov ecx, 4
    call draw_desktop_icon_art
    mov eax, [cli_x]
    add eax, 126
    mov ebx, [cli_y]
    add ebx, 110
    mov esi, str_ico_files
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 232
    mov ebx, [cli_y]
    add ebx, 74
    mov ecx, 6
    call draw_desktop_icon_art
    mov eax, [cli_x]
    add eax, 216
    mov ebx, [cli_y]
    add ebx, 110
    mov esi, str_ico_note
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 330
    mov ebx, [cli_y]
    add ebx, 74
    mov ecx, 7
    call draw_desktop_icon_art
    mov eax, [cli_x]
    add eax, 304
    mov ebx, [cli_y]
    add ebx, 110
    mov esi, str_ico_paint
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; Featured side-by-side launcher bars (y=138..168): Gemini AI + Greenhouse Hub
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 138
    mov ecx, 180
    mov edx, 30
    mov esi, 0x000B1320
    call gfx_fill_rect
    mov esi, 0x00FF2090
    call gfx_rect_outline
    add eax, 10
    add ebx, 7
    mov esi, str_ico_gem_half
    mov edi, 0x0000F0FF
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 200
    mov ebx, [cli_y]
    add ebx, 138
    mov ecx, 180
    mov edx, 30
    mov esi, 0x00071B14
    call gfx_fill_rect
    mov esi, 0x0030E080
    call gfx_rect_outline
    add eax, 10
    add ebx, 7
    mov esi, str_ico_gh_half
    mov edi, 0x004ADE80
    call gfx_draw_string

    popad
    ret

; Client 3: Notepad lives in src/kernel/app_note.asm (draw_client_notepad)

; ----------------------------------------------------------------------------
; CPUID Brand & Feature Detection
; ----------------------------------------------------------------------------
detect_cpu:
    pushad
    mov eax, 1
    cpuid
    mov edi, cpu_feat_str
    mov byte [edi], 0
    test edx, (1 << 23)
    jz .no_mmx
    mov dword [edi], "MMX "
    add edi, 4
.no_mmx:
    test edx, (1 << 25)
    jz .no_sse
    mov dword [edi], "SSE "
    add edi, 4
.no_sse:
    test edx, (1 << 26)
    jz .no_sse2
    mov dword [edi], "SSE2"
    mov byte [edi+4], " "
    add edi, 5
.no_sse2:
    test edx, (1 << 9)
    jz .no_apic
    mov dword [edi], "APIC"
    add edi, 4
.no_apic:
    mov byte [edi], 0

    mov eax, 0x80000000
    cpuid
    cmp eax, 0x80000004
    jb .vendor
    mov edi, cpu_brand_str
    mov eax, 0x80000002
    cpuid
    mov [edi+0], eax
    mov [edi+4], ebx
    mov [edi+8], ecx
    mov [edi+12], edx
    mov eax, 0x80000003
    cpuid
    mov [edi+16], eax
    mov [edi+20], ebx
    mov [edi+24], ecx
    mov [edi+28], edx
    mov eax, 0x80000004
    cpuid
    mov [edi+32], eax
    mov [edi+36], ebx
    mov [edi+40], ecx
    mov [edi+44], edx
    mov byte [edi+48], 0
    popad
    ret
.vendor:
    xor eax, eax
    cpuid
    mov [cpu_brand_str+0], ebx
    mov [cpu_brand_str+4], edx
    mov [cpu_brand_str+8], ecx
    mov byte [cpu_brand_str+12], 0
    popad
    ret

; ----------------------------------------------------------------------------
; State & Window Table
; ----------------------------------------------------------------------------
gui_full_dirty:   db 1
gui_cursor_dirty: db 0
theme_id:         db 0                  ; 0=Cyber 95, 1=Classic 95, 2=Neon Synth

thm_desktop:      dd 0
thm_grid_bg:      dd 0
thm_deck_bg:      dd 0
thm_frame:        dd 0
thm_bevel_hi:     dd 0
thm_bevel_mid_hi: dd 0
thm_bevel_lo:     dd 0
thm_bevel_dk:     dd 0
thm_btn_bg:       dd 0
thm_btn_fg:       dd 0
thm_title_act:    dd 0
thm_title_act2:   dd 0
thm_title_fg:     dd 0
thm_title_ina:    dd 0
thm_title_ina2:   dd 0
thm_title_ina_fg: dd 0
thm_menu_bg:      dd 0
thm_menu_fg:      dd 0
thm_menu_hl_bg:   dd 0
thm_menu_hl_fg:   dd 0
thm_accent:       dd 0
thm_accent2:      dd 0
thm_panel_bg:     dd 0
thm_panel_fg:     dd 0
thm_cell_bg:      dd 0
thm_cell_dim:     dd 0
thm_grid_line:    dd 0
thm_today_bg:     dd 0
thm_sel_bg:       dd 0
thm_hor_sky1:     dd 0
thm_hor_sky2:     dd 0
thm_hor_floor1:   dd 0
thm_hor_floor2:   dd 0
thm_hor_grid:     dd 0

drag_win:         db 0xFF
drag_off_x:       dd 0
drag_off_y:       dd 0
resize_win:       db 0xFF
resize_mode:      db 0
resize_start_mx:  dd 0
resize_start_my:  dd 0
resize_orig_w:    dd 0
resize_orig_h:    dd 0
tb_dbl_tick:      dd 0
tb_dbl_win:       db 0xFF

cur_win_id:       dd 0
cur_win_ptr:      dd 0
cur_win_active:   dd 0
cli_x:            dd 0
cli_y:            dd 0
cli_w:            dd 0
cli_h:            dd 0

; Frontmost window is WIN_DIAG on fresh boot (Calendar staggered behind left)
z_order:          db WIN_MEDIA, WIN_PERFMON, WIN_GREENHOUSE, WIN_PROGMGR, WIN_GEMINI, WIN_FILES, WIN_WEB, WIN_TERM, WIN_PAINT, WIN_NOTEPAD, WIN_CALENDAR, WIN_DIAG

win_table:
    ; 0: App Hub (closed by default; Desktop Icons + Start Menu replace it)
    dd 220, 80, 404, 232
    db 0, 0, 0, 0
    dd str_title_prog, 0, 0
    ; 1: Cyber Calendar (open, staggered top-center-left)
    dd 204, 22, 510, 470
    db 1, 0, 0, 0
    dd str_title_cal, 0, 0
    ; 2: System Diagnostics (open, frontmost right-lower)
    dd 520, 188, 488, 470
    db 1, 0, 0, 0
    dd str_title_diag, 0, 0
    ; 3: Notepad
    dd 120, 64, 580, 420
    db 0, 0, 0, 0
    dd note_win_title, 0, 0
    ; 4: Paintbrush
    dd 180, 56, 500, 364
    db 0, 0, 0, 0
    dd str_title_paint, 0, 0
    ; 5: Terminal
    dd 36, 110, 624, 432
    db 0, 0, 0, 0
    dd str_title_term, 0, 0
    ; 6: Cyber Browser
    dd 280, 34, 680, 500
    db 0, 0, 0, 0
    dd str_title_web, 0, 0
    ; 7: File Manager
    dd 240, 80, 510, 390
    db 0, 0, 0, 0
    dd str_title_files, 0, 0
    ; 8: Gemini AI Neural Link
    dd 250, 64, 580, 440
    db 0, 0, 0, 0
    dd str_title_gemini, 0, 0
    ; 9: Greenhouse Telemetry
    dd 110, 30, 804, 668
    db 0, 0, 0, 0
    dd str_title_gh, 0, 0
    ; 10: Performance Monitor
    dd 130, 52, 560, 444
    db 0, 0, 0, 0
    dd str_title_perf, 0, 0
    ; 11: Media Player 95
    dd 160, 48, 560, 430
    db 0, 0, 0, 0
    dd str_title_media, 0, 0

win_min_dims:
    dd 404, 232     ; WIN_PROGMGR
    dd 510, 470     ; WIN_CALENDAR
    dd 488, 470     ; WIN_DIAG
    dd 568, 220     ; WIN_NOTEPAD
    dd 500, 364     ; WIN_PAINT
    dd 520, 240     ; WIN_TERM
    dd 676, 320     ; WIN_WEB
    dd 510, 390     ; WIN_FILES
    dd 580, 300     ; WIN_GEMINI
    dd 804, 668     ; WIN_GREENHOUSE
    dd 520, 420     ; WIN_PERFMON
    dd 540, 380     ; WIN_MEDIA

win_saved_rects:
    times (WIN_COUNT * 4) dd 0

str_title_prog:   db "App Hub", 0
str_title_cal:    db "Cyber Calendar", 0
str_title_diag:   db "System Diagnostics", 0
str_title_paint:  db "Paintbrush", 0
str_title_term:   db "Terminal", 0
str_title_web:    db "Cyber Browser", 0
str_title_files:  db "File Manager", 0
str_title_gemini: db "GEMINI // NEURAL LINK", 0
str_title_gh:     db "Greenhouse Smart Hub", 0
str_title_perf:   db "Performance Monitor", 0
str_title_media:  db "Media Player 95", 0

str_mb_file:      db "File", 0
str_mb_view:      db "View", 0
str_mb_win:       db "Window", 0
str_mb_help:      db "Help", 0

str_ico_cal:      db "Calendar", 0
str_ico_diag:     db "Diag", 0
str_ico_term:     db "Terminal", 0
str_ico_web:      db "Browser", 0
str_ico_files:    db "Files", 0
str_ico_note:     db "Notepad", 0
str_ico_paint:    db "Paintbrush", 0
str_ico_gem_bar:  db "[*] GEMINI AI // NEURAL LINK (TLS 1.3)", 0
str_ico_gem_half: db "[*] GEMINI AI (TLS)", 0
str_ico_gh_half:  db "[+] GREENHOUSE HUB", 0
str_cal_tl:       db "Tap TOP-LEFT target (Esc to cancel)", 0
str_cal_br:       db "Tap BOTTOM-RIGHT target (Esc to cancel)", 0
str_clear:        db "Clear", 0

cpu_brand_str:    times 52 db 0
cpu_feat_str:     times 32 db 0
num_buf:          times 16 db 0
