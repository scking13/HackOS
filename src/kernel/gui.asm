; ============================================================================
; HackOS Kernel - Cyber 3.11 / Classic 3.11 Window Manager (v0.2)
; ============================================================================

WIN_COUNT       equ 9
WIN_PROGMGR     equ 0
WIN_CALENDAR    equ 1
WIN_DIAG        equ 2
WIN_NOTEPAD     equ 3
WIN_PAINT       equ 4
WIN_TERM        equ 5
WIN_WEB         equ 6
WIN_FILES       equ 7
WIN_GEMINI      equ 8

WIN_STRUCT_SZ   equ 32
WF_X            equ 0
WF_Y            equ 4
WF_W            equ 8
WF_H            equ 12
WF_STATE        equ 16  ; 0=closed, 1=open, 2=minimized
WF_MAXED        equ 17
WF_TITLE        equ 20

TOP_DECK_H      equ 24
WIN_FRAME       equ 5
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

PAINT_W         equ 280
PAINT_H         equ 168
NOTE_MAX        equ 512

; ----------------------------------------------------------------------------
; gui_apply_theme: populates active thm_* color variables from [theme_id]
; ----------------------------------------------------------------------------
gui_apply_theme:
    cmp byte [theme_id], 0
    jne .classic
    ; Cyber 3.11
    mov dword [thm_desktop],   0x000A1620
    mov dword [thm_grid_bg],   0x00112636
    mov dword [thm_deck_bg],   0x0007121A
    mov dword [thm_frame],     0x00B8C6D0
    mov dword [thm_title_act], 0x00002B4D
    mov dword [thm_title_fg],  0x0000F0FF
    mov dword [thm_title_ina], 0x00DCE4EA
    mov dword [thm_accent],    0x0000F0FF
    mov dword [thm_panel_bg],  0x000E1E2C
    mov dword [thm_panel_fg],  0x00E0F0FF
    mov dword [thm_btn_bg],    0x00B8C6D0
    mov dword [thm_cell_bg],   0x00132A3C
    mov dword [thm_cell_dim],  0x000A1620
    mov dword [thm_grid_line], 0x00244860
    mov dword [thm_today_bg],  0x0000D0E0
    mov dword [thm_sel_bg],    0x00FFB800
    ret
.classic:
    ; Classic Windows 3.11
    mov dword [thm_desktop],   0x00008080
    mov dword [thm_grid_bg],   0x00008080
    mov dword [thm_deck_bg],   0x00C0C0C0
    mov dword [thm_frame],     0x00C0C0C0
    mov dword [thm_title_act], 0x00000080
    mov dword [thm_title_fg],  0x00FFFFFF
    mov dword [thm_title_ina], 0x00FFFFFF
    mov dword [thm_accent],    0x00000080
    mov dword [thm_panel_bg],  0x00FFFFFF
    mov dword [thm_panel_fg],  0x00000000
    mov dword [thm_btn_bg],    0x00C0C0C0
    mov dword [thm_cell_bg],   0x00F0F0F0
    mov dword [thm_cell_dim],  0x00DCDCDC
    mov dword [thm_grid_line], 0x00808080
    mov dword [thm_today_bg],  0x0080E0FF
    mov dword [thm_sel_bg],    0x00FFFF00
    ret

; ----------------------------------------------------------------------------
; gui_init
; ----------------------------------------------------------------------------
gui_init:
    pushad
    call gui_apply_theme

    ; Clear paintbrush canvas to white (7)
    mov edi, PAINT_BUF_ADDR
    mov al, 7
    mov ecx, PAINT_W * PAINT_H
    rep stosb

    ; Initialize calendar events & RTC view
    call cal_init

    ; Format initial clock & date strings so Top Deck & Overview have text on frame 0
    call gui_refresh_datetime_strings

    ; Adjust layout if running on compact 640x480 screen
    cmp dword [screen_w], 800
    jge .layout_ok
    mov dword [win_table + WIN_CALENDAR*WIN_STRUCT_SZ + WF_X], 8
    mov dword [win_table + WIN_CALENDAR*WIN_STRUCT_SZ + WF_Y], 28
    mov dword [win_table + WIN_DIAG*WIN_STRUCT_SZ     + WF_X], 160
    mov dword [win_table + WIN_DIAG*WIN_STRUCT_SZ     + WF_Y], 40
    mov dword [win_table + WIN_PROGMGR*WIN_STRUCT_SZ  + WF_STATE], 2
.layout_ok:

    ; Populate default Notepad greeting
    mov esi, note_default
    mov edi, note_buf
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
    ; Move bottom-most open window to front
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
; gui_handle_key: routes keyboard to active window (or Esc cancels Wacom cal)
; ----------------------------------------------------------------------------
gui_handle_key:
    pushad
    cmp byte [pen_cal_mode], 0
    je .not_cal
    cmp al, 27                          ; Esc cancels calibration
    jne .done
    mov byte [pen_cal_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.not_cal:
    movzx edx, byte [z_order + WIN_COUNT - 1]
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .done

    cmp dl, WIN_CALENDAR
    je .to_cal
    cmp dl, WIN_DIAG
    je .to_diag
    cmp dl, WIN_NOTEPAD
    je .to_note
    cmp dl, WIN_TERM
    je .to_term
    cmp dl, WIN_WEB
    je .to_web
    cmp dl, WIN_FILES
    je .to_files
    cmp dl, WIN_GEMINI
    je .to_gemini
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

.to_note:
    cmp al, 8
    je .bs
    cmp al, 10
    je .append
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
.append:
    mov ecx, [note_len]
    cmp ecx, NOTE_MAX - 1
    jae .done
    mov [note_buf + ecx], al
    inc ecx
    mov byte [note_buf + ecx], 0
    mov [note_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.bs:
    mov ecx, [note_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [note_buf + ecx], 0
    mov [note_len], ecx
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; gui_handle_mouse: handles top deck, minimized icons, windows, painting
; ----------------------------------------------------------------------------
gui_handle_mouse:
    pushad
    mov al, [mouse_buttons]
    mov ah, [mouse_prev_btn]
    mov [mouse_prev_btn], al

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
    mov byte [paint_active], 0
    ; Live hover URL preview when Web Browser is the active front window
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

    ; 1. Hit-test 24px Top System Deck
    cmp ebx, TOP_DECK_H
    jge .not_deck
    call handle_deck_click
    jmp .done
.not_deck:

    ; 2. Hit-test minimized icon tiles along bottom-left
    call hit_test_minimized
    jnc .not_min_icon
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done
.not_min_icon:

    ; 3. Hit-test open windows front-to-back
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

    ; Bring hit window to front
    push eax
    push ebx
    mov eax, edx
    call win_bring_to_front
    pop ebx
    pop eax
    mov byte [gui_full_dirty], 1

    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table

    ; Title bar band?
    mov edi, [esi + WF_Y]
    add edi, WIN_FRAME
    cmp ebx, edi
    jl .done
    add edi, WIN_TITLE_H
    cmp ebx, edi
    jge .chk_client

    ; System menu box [—]
    mov edi, [esi + WF_X]
    add edi, WIN_FRAME + WIN_TITLE_H
    cmp eax, edi
    jge .chk_minmax
    cmp dl, WIN_PROGMGR
    je .do_min
    mov byte [esi + WF_STATE], 0
    jmp .done

.chk_minmax:
    mov edi, [esi + WF_X]
    add edi, [esi + WF_W]
    sub edi, WIN_FRAME + 22
    cmp eax, edi
    jge .do_max
    sub edi, 22
    cmp eax, edi
    jge .do_min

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

.do_min:
    mov byte [esi + WF_STATE], 2
    jmp .done
.do_max:
    call win_toggle_maximize
    jmp .done

.chk_client:
    ; Client-relative coordinates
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
    cmp dl, WIN_WEB
    je .click_web
    cmp dl, WIN_FILES
    je .click_files
    cmp dl, WIN_GEMINI
    je .click_gemini
    cmp dl, WIN_NOTEPAD
    je .click_note
    jmp .done

.next_z:
    dec ecx
    jns .z_loop
    jmp .done

.click_progmgr:
    ; Row 1: Calendar / Diag / Terminal (y in [12..78))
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
    mov edi, WIN_GEMINI
    call win_restore_and_focus
    jmp .done

.click_cal:
    call cal_handle_click
    jmp .done

.click_diag:
    call diag_handle_click
    jmp .done

.click_web:
    call web_handle_click
    jmp .done

.click_files:
    call files_handle_click
    jmp .done

.click_gemini:
    call gem_handle_click
    jmp .done

.click_note:
    ; Notepad toolbar: y in [2..24)
    cmp ebx, 2
    jl .done
    cmp ebx, 24
    jge .done
    ; [Save] x in [296..350)
    cmp eax, 296
    jl .done
    cmp eax, 350
    jge .cn_clr
    mov esi, note_filename
    mov edx, note_buf
    mov ecx, [note_len]
    mov bl, 1
    call fs_write_file
    mov byte [gui_full_dirty], 1
    jmp .done
.cn_clr:
    ; [Clear] x in [356..414)
    cmp eax, 356
    jl .done
    cmp eax, 414
    jge .done
    mov byte [note_buf], 0
    mov dword [note_len], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.click_paint:
    cmp ebx, 6
    jl .chk_canvas
    cmp ebx, 28
    jge .chk_canvas
    cmp eax, 224
    jl .chk_swatch
    cmp eax, 284
    jge .done
    mov edi, PAINT_BUF_ADDR
    mov al, 7
    mov ecx, PAINT_W * PAINT_H
    rep stosb
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_swatch:
    cmp eax, 8
    jl .done
    sub eax, 8
    xor edx, edx
    mov ecx, 26
    div ecx
    cmp eax, 8
    jae .done
    mov [paint_color_idx], al
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_canvas:
    mov byte [paint_active], 1
    call paint_plot_at_mouse
    jmp .done

.left_held:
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
    cmp ebx, TOP_DECK_H
    jge .dy_ok
    mov ebx, TOP_DECK_H
.dy_ok:
    mov ecx, [screen_h]
    sub ecx, 40
    cmp ebx, ecx
    jle .dy_set
    mov ebx, ecx
.dy_set:
    mov [esi + WF_Y], ebx
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_paint_drag:
    cmp byte [paint_active], 1
    jne .done
    call paint_plot_at_mouse

.done:
    popad
    ret

handle_deck_click:
    pushad
    cmp eax, 4
    jl .done
    cmp eax, 43
    jge .d1
    mov edi, WIN_PROGMGR
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done
.d1:
    cmp eax, 78
    jge .d2
    mov edi, WIN_CALENDAR
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done
.d2:
    cmp eax, 121
    jge .d3
    mov edi, WIN_DIAG
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done
.d3:
    cmp eax, 164
    jge .d4
    mov edi, WIN_TERM
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done
.d4:
    cmp eax, 201
    jge .d5
    mov edi, WIN_WEB
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done
.d5:
    cmp eax, 242
    jge .d6
    mov edi, WIN_FILES
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done
.d6:
    cmp eax, 281
    jge .d7
    mov edi, WIN_GEMINI
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done
.d7:
    cmp eax, 324
    jge .d8
    mov edi, WIN_NOTEPAD
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done
.d8:
    cmp eax, 361
    jge .d9
    mov edi, WIN_PAINT
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done
.d9:
    cmp eax, 422
    jge .done
    xor byte [theme_id], 1
    call gui_apply_theme
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Pressure-sensitive Paintbrush plot (eraser supported when pen_eraser == 1)
paint_plot_at_mouse:
    pushad
    mov esi, WIN_PAINT * WIN_STRUCT_SZ + win_table
    cmp byte [esi + WF_STATE], 1
    jne .done
    mov eax, [mouse_x]
    sub eax, [esi + WF_X]
    sub eax, WIN_FRAME + 8
    mov ebx, [mouse_y]
    sub ebx, [esi + WF_Y]
    sub ebx, WIN_CLIENT_DY + 34
    test eax, eax
    jl .done
    cmp eax, PAINT_W - 4
    jge .done
    test ebx, ebx
    jl .done
    cmp ebx, PAINT_H - 4
    jge .done

    ; Color: white (7) when Wacom eraser active, else selected palette color
    mov dl, [paint_color_idx]
    cmp byte [pen_eraser], 1
    jne .col_ok
    mov dl, 7
.col_ok:
    ; Brush size: 2x2 default, 4x4 if pen_pressure > 140
    mov ecx, 2
    cmp dword [pen_pressure], 140
    jbe .plot
    mov ecx, 4
.plot:
    push ecx
    xor esi, esi                        ; dy
.py:
    push ecx
    xor edi, edi                        ; dx
.px:
    push eax
    push ebx
    add eax, edi
    add ebx, esi
    imul ebx, PAINT_W
    add ebx, eax
    mov [PAINT_BUF_ADDR + ebx], dl
    pop ebx
    pop eax
    inc edi
    cmp edi, ecx
    jb .px
    pop ecx
    inc esi
    cmp esi, ecx
    jb .py
    pop ecx

    mov byte [gui_full_dirty], 1
.done:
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
    mov dword [esi + WF_Y], TOP_DECK_H
    mov eax, [screen_w]
    mov [esi + WF_W], eax
    mov eax, [screen_h]
    sub eax, TOP_DECK_H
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

hit_test_minimized:
    push eax
    push ebx
    push ecx
    push edx
    push esi
    mov ebx, [screen_h]
    sub ebx, 66
    mov eax, 16
    xor ecx, ecx
.loop:
    imul esi, ecx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 2
    jne .next
    mov edx, [mouse_x]
    cmp edx, eax
    jl .adv
    lea edi, [eax + 72]
    cmp edx, edi
    jge .adv
    mov edx, [mouse_y]
    cmp edx, ebx
    jl .adv
    lea edi, [ebx + 54]
    cmp edx, edi
    jge .adv
    mov edi, ecx
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    stc
    ret
.adv:
    add eax, 84
.next:
    inc ecx
    cmp ecx, WIN_COUNT
    jb .loop
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    clc
    ret

; ----------------------------------------------------------------------------
; gui_render_scene: renders cursor-free desktop, top deck, windows to BACKBUF
; ----------------------------------------------------------------------------
gui_render_scene:
    pushad

    ; 1. Desktop background
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [screen_h]
    mov esi, [thm_desktop]
    call gfx_fill_rect

    ; Subtle 32px cyber grid in Cyber 3.11 theme
    cmp byte [theme_id], 0
    jne .no_grid
    mov eax, 32
.gv:
    cmp eax, [screen_w]
    jge .gh_start
    mov ebx, TOP_DECK_H
    mov edx, [screen_h]
    sub edx, TOP_DECK_H
    mov esi, [thm_grid_bg]
    call gfx_vline
    add eax, 32
    jmp .gv
.gh_start:
    mov ebx, 32 + TOP_DECK_H
.gh:
    cmp ebx, [screen_h]
    jge .no_grid
    xor eax, eax
    mov ecx, [screen_w]
    mov esi, [thm_grid_bg]
    call gfx_hline
    add ebx, 32
    jmp .gh
.no_grid:

    ; Corner badge
    mov eax, [screen_w]
    sub eax, 206
    mov ebx, [screen_h]
    sub ebx, 22
    mov esi, str_corner_badge
    mov edi, [thm_accent]
    call gfx_draw_string

    ; 2. Minimized icons
    call draw_minimized_icons

    ; 3. Windows back-to-front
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

    ; 4. Top System Deck bar (drawn over desktop/windows top edge)
    call draw_top_deck

    ; 5. Full-screen 2-point Wacom calibration overlay (if active)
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

    ; Compute target coordinates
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
    ; Prompt text centered near middle of screen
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

    ; Neon-magenta crosshair target centered EXACTLY at (eax, ebx)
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
; draw_top_deck: 24px persistent taskbar/launcher with live status & clock
; ----------------------------------------------------------------------------
draw_top_deck:
    pushad
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, TOP_DECK_H
    mov esi, [thm_deck_bg]
    call gfx_fill_rect

    ; Bottom cyan/black accent border
    mov ebx, TOP_DECK_H - 1
    mov esi, [thm_accent]
    call gfx_hline

    ; Launcher buttons (9 apps + theme toggle fit cleanly in <= 422px)
    mov eax, 4
    mov ecx, 38
    mov esi, str_dk_pm
    call draw_deck_btn

    mov eax, 45
    mov ecx, 32
    mov esi, str_dk_cal
    call draw_deck_btn

    mov eax, 80
    mov ecx, 40
    mov esi, str_dk_diag
    call draw_deck_btn

    mov eax, 123
    mov ecx, 40
    mov esi, str_dk_term
    call draw_deck_btn

    mov eax, 166
    mov ecx, 34
    mov esi, str_dk_web
    call draw_deck_btn

    mov eax, 203
    mov ecx, 38
    mov esi, str_dk_file
    call draw_deck_btn

    mov eax, 244
    mov ecx, 36
    mov esi, str_dk_gem
    call draw_deck_btn

    mov eax, 283
    mov ecx, 40
    mov esi, str_dk_note
    call draw_deck_btn

    mov eax, 326
    mov ecx, 34
    mov esi, str_dk_paint
    call draw_deck_btn

    mov eax, 364
    mov ecx, 56
    mov esi, str_dk_thm_cyber
    cmp byte [theme_id], 0
    je .dk_t
    mov esi, str_dk_thm_311
.dk_t:
    call draw_deck_btn

    ; Right status indicators
    mov ebx, 4
    ; PEN indicator
    mov eax, [screen_w]
    sub eax, 344
    mov esi, str_dk_pen_off
    mov edi, 0x008090A0
    cmp byte [wacom_found], 1
    jne .pen_col
    mov esi, str_dk_pen_on
    mov edi, 0x0050E890
.pen_col:
    cmp byte [theme_id], 1
    jne .pen_draw
    mov edi, COL_BLACK
.pen_draw:
    call gfx_draw_string

    ; Dynamic Wi-Fi indicator: "WiFi:" + first 10 chars of wifi_ssid
    mov edi, dk_wifi_buf
    mov dword [edi + 0], "WiFi"
    mov byte [edi + 4], ':'
    add edi, 5
    mov esi, wifi_ssid
    mov ecx, 10
.dk_wc:
    lodsb
    test al, al
    jz .dk_wd
    mov [edi], al
    inc edi
    dec ecx
    jnz .dk_wc
.dk_wd:
    mov byte [edi], 0

    mov eax, [screen_w]
    sub eax, 286
    mov esi, dk_wifi_buf
    mov edi, 0x00FFD040
    cmp byte [wifi_connected], 1
    jne .wf_col
    mov edi, 0x0050E890
.wf_col:
    cmp byte [theme_id], 1
    jne .wf_draw
    mov edi, COL_BLACK
.wf_draw:
    call gfx_draw_string

    ; Live CMOS RTC date & clock
    mov eax, [screen_w]
    sub eax, 160
    mov esi, cal_date_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 88
    mov esi, cal_clock_buf
    mov edi, [thm_title_fg]
    cmp byte [theme_id], 1
    jne .clk_draw
    mov edi, COL_BLACK
.clk_draw:
    call gfx_draw_string

    popad
    ret

draw_deck_btn:
    pushad
    mov ebx, 2
    mov edx, 20
    push esi
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    pop esi
    add eax, 6
    add ebx, 2
    mov edi, COL_BLACK
    call gfx_draw_string
    popad
    ret

draw_minimized_icons:
    pushad
    mov ebx, [screen_h]
    sub ebx, 66
    mov eax, 16
    xor ecx, ecx
.loop:
    imul esi, ecx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 2
    jne .next
    push eax
    push ebx
    push ecx
    push esi
    add eax, 20
    mov ecx, 32
    mov edx, 32
    mov esi, [thm_frame]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    pop esi
    pop ecx
    pop ebx
    pop eax
    push eax
    push ebx
    push ecx
    add ebx, 36
    mov ecx, 72
    mov edx, 18
    push esi
    mov esi, [thm_title_act]
    call gfx_fill_rect
    pop esi
    add eax, 4
    inc ebx
    mov esi, [esi + WF_TITLE]
    mov ecx, 8
.lc:
    push ecx
    mov cl, [esi]
    test cl, cl
    jz .le
    push esi
    mov esi, [thm_title_fg]
    call gfx_draw_char
    pop esi
    add eax, 8
    inc esi
    pop ecx
    loop .lc
    jmp .ld
.le:
    pop ecx
.ld:
    pop ecx
    pop ebx
    pop eax
    add eax, 84
.next:
    inc ecx
    cmp ecx, WIN_COUNT
    jb .loop
    popad
    ret

draw_window:
    pushad
    mov [cur_win_id], edx
    mov [cur_win_ptr], esi
    mov [cur_win_active], edi

    mov eax, [esi + WF_X]
    mov ebx, [esi + WF_Y]
    mov ecx, [esi + WF_W]
    mov edx, [esi + WF_H]

    mov esi, [thm_frame]
    call gfx_fill_rect
    mov esi, COL_BLACK
    call gfx_rect_outline

    ; Active title bar highlight outline
    cmp dword [cur_win_active], 1
    jne .no_cy_out
    cmp byte [theme_id], 0
    jne .no_cy_out
    mov esi, [thm_accent]
    call gfx_rect_outline
.no_cy_out:

    push eax
    push ebx
    push ecx
    push edx
    add eax, 4
    add ebx, 4
    sub ecx, 8
    sub edx, 8
    mov esi, COL_BLACK
    call gfx_rect_outline
    pop edx
    pop ecx
    pop ebx
    pop eax

    ; Title bar
    push eax
    push ebx
    push ecx
    push edx
    add eax, WIN_FRAME
    add ebx, WIN_FRAME
    sub ecx, WIN_FRAME * 2
    mov edx, WIN_TITLE_H
    mov esi, [thm_title_act]
    cmp dword [cur_win_active], 1
    je .tb_fill
    mov esi, [thm_title_ina]
.tb_fill:
    call gfx_fill_rect

    push ebx
    add ebx, WIN_TITLE_H
    mov esi, COL_BLACK
    call gfx_hline
    pop ebx

    ; Centered title text
    push eax
    push ebx
    push ecx
    mov esi, [cur_win_ptr]
    mov esi, [esi + WF_TITLE]
    push eax
    call str_len
    mov edx, eax
    pop eax
    shl edx, 3
    sub ecx, edx
    shr ecx, 1
    add eax, ecx
    add ebx, 3
    mov edi, [thm_title_fg]
    cmp dword [cur_win_active], 1
    je .tb_txt
    mov edi, COL_BLACK
.tb_txt:
    call gfx_draw_string
    pop ecx
    pop ebx
    pop eax

    ; System menu box [—]
    push eax
    push ebx
    push ecx
    mov ecx, 22
    mov edx, WIN_TITLE_H
    mov esi, [thm_frame]
    call gfx_fill_rect
    mov esi, COL_BLACK
    call gfx_rect_outline
    add eax, 5
    add ebx, 10
    mov ecx, 12
    mov edx, 3
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_BLACK
    call gfx_rect_outline
    pop ecx
    pop ebx
    pop eax

    ; Maximize [▲]
    push eax
    push ebx
    push ecx
    add eax, ecx
    sub eax, 22
    mov ecx, 22
    mov edx, WIN_TITLE_H
    mov esi, [thm_frame]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    add eax, 10
    add ebx, 8
    mov esi, COL_BLACK
    mov ecx, 2
    call gfx_hline
    dec eax
    inc ebx
    mov ecx, 4
    call gfx_hline
    dec eax
    inc ebx
    mov ecx, 6
    call gfx_hline
    dec eax
    inc ebx
    mov ecx, 8
    call gfx_hline
    pop ecx
    pop ebx
    pop eax

    ; Minimize [▼]
    push eax
    push ebx
    push ecx
    add eax, ecx
    sub eax, 44
    mov ecx, 22
    mov edx, WIN_TITLE_H
    mov esi, [thm_frame]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    add eax, 7
    add ebx, 9
    mov esi, COL_BLACK
    mov ecx, 8
    call gfx_hline
    inc eax
    inc ebx
    mov ecx, 6
    call gfx_hline
    inc eax
    inc ebx
    mov ecx, 4
    call gfx_hline
    inc eax
    inc ebx
    mov ecx, 2
    call gfx_hline
    pop ecx
    pop ebx
    pop eax

    pop edx
    pop ecx
    pop ebx
    pop eax

    ; Menu bar
    push eax
    push ebx
    push ecx
    push edx
    add eax, WIN_FRAME
    add ebx, WIN_FRAME + WIN_TITLE_H + 1
    sub ecx, WIN_FRAME * 2
    mov edx, WIN_MENU_H - 1
    mov esi, COL_WHITE
    call gfx_fill_rect
    push eax
    push ebx
    add eax, 8
    add ebx, 2
    mov esi, str_menubar
    mov edi, COL_BLACK
    call gfx_draw_string
    pop ebx
    pop eax
    add ebx, WIN_MENU_H - 1
    mov esi, COL_BLACK
    call gfx_hline
    pop edx
    pop ecx
    pop ebx
    pop eax

    ; Client area bounds
    add eax, WIN_FRAME
    add ebx, WIN_CLIENT_DY
    sub ecx, WIN_FRAME * 2
    sub edx, WIN_CLIENT_DY + WIN_FRAME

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
    popad
    ret

; ----------------------------------------------------------------------------
; Client 0: Program Manager (4 icons)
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
    mov ecx, 0
    call draw_pm_icon
    mov eax, [cli_x]
    add eax, 26
    mov ebx, [cli_y]
    add ebx, 44
    mov esi, str_ico_cal
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 166
    mov ebx, [cli_y]
    add ebx, 12
    mov ecx, 1
    call draw_pm_icon
    mov eax, [cli_x]
    add eax, 162
    mov ebx, [cli_y]
    add ebx, 44
    mov esi, str_ico_diag
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 290
    mov ebx, [cli_y]
    add ebx, 12
    mov ecx, 4
    call draw_pm_icon
    mov eax, [cli_x]
    add eax, 272
    mov ebx, [cli_y]
    add ebx, 44
    mov esi, str_ico_term
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; Row 2: Browser / Files / Notepad / Paintbrush (4 columns)
    mov eax, [cli_x]
    add eax, 34
    mov ebx, [cli_y]
    add ebx, 76
    mov ecx, 5
    call draw_pm_icon
    mov eax, [cli_x]
    add eax, 20
    mov ebx, [cli_y]
    add ebx, 108
    mov esi, str_ico_web
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 132
    mov ebx, [cli_y]
    add ebx, 76
    mov ecx, 6
    call draw_pm_icon
    mov eax, [cli_x]
    add eax, 126
    mov ebx, [cli_y]
    add ebx, 108
    mov esi, str_ico_files
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 232
    mov ebx, [cli_y]
    add ebx, 76
    mov ecx, 2
    call draw_pm_icon
    mov eax, [cli_x]
    add eax, 216
    mov ebx, [cli_y]
    add ebx, 108
    mov esi, str_ico_note
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 330
    mov ebx, [cli_y]
    add ebx, 76
    mov ecx, 3
    call draw_pm_icon
    mov eax, [cli_x]
    add eax, 304
    mov ebx, [cli_y]
    add ebx, 108
    mov esi, str_ico_paint
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; Featured Cyberpunk Gemini AI Neural Link bar (y=138..168)
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 138
    mov ecx, 366
    mov edx, 30
    mov esi, 0x000B1320
    call gfx_fill_rect
    mov esi, 0x00FF2090
    call gfx_rect_outline
    add eax, 14
    add ebx, 7
    mov esi, str_ico_gem_bar
    mov edi, 0x0000F0FF
    call gfx_draw_string

    popad
    ret

draw_pm_icon:
    pushad
    cmp ecx, 0
    je .i_cal
    cmp ecx, 1
    je .i_diag
    cmp ecx, 2
    je .i_note
    cmp ecx, 4
    je .i_term
    cmp ecx, 5
    je .i_web
    cmp ecx, 6
    je .i_files
    ; Paintbrush
    mov ecx, 28
    mov edx, 22
    mov esi, 0x00F0E0C0
    call gfx_fill_rect
    mov esi, COL_BLACK
    call gfx_rect_outline
    add eax, 4
    add ebx, 4
    mov ecx, 5
    mov edx, 5
    mov esi, COL_RED
    call gfx_fill_rect
    add eax, 8
    mov esi, COL_BLUE
    call gfx_fill_rect
    add eax, 8
    mov esi, COL_GREEN
    call gfx_fill_rect
    popad
    ret
.i_cal:
    mov ecx, 28
    mov edx, 26
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_BLACK
    call gfx_rect_outline
    mov edx, 7
    mov esi, 0x00FF2090
    call gfx_fill_rect
    add eax, 6
    add ebx, 9
    mov cl, '2'
    mov esi, COL_BLACK
    call gfx_draw_char
    add eax, 8
    mov cl, '6'
    call gfx_draw_char
    popad
    ret
.i_diag:
    mov ecx, 28
    mov edx, 22
    mov esi, 0x00002B4D
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    call gfx_rect_outline
    add eax, 10
    add ebx, 3
    mov cl, 'i'
    mov esi, 0x0000F0FF
    call gfx_draw_char
    popad
    ret
.i_note:
    mov ecx, 24
    mov edx, 26
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_BLACK
    call gfx_rect_outline
    mov edx, 6
    mov esi, 0x000080C0
    call gfx_fill_rect
    add eax, 4
    add ebx, 11
    mov ecx, 16
    mov esi, COL_DKGRAY
    call gfx_hline
    add ebx, 5
    call gfx_hline
    popad
    ret
.i_term:
    mov ecx, 28
    mov edx, 22
    mov esi, 0x0007121A
    call gfx_fill_rect
    mov esi, 0x0050E890
    call gfx_rect_outline
    add eax, 4
    add ebx, 3
    mov cl, '>'
    mov esi, 0x0050E890
    call gfx_draw_char
    add eax, 8
    mov cl, '_'
    call gfx_draw_char
    popad
    ret
.i_web:
    mov ecx, 28
    mov edx, 22
    mov esi, 0x00002B4D
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    call gfx_rect_outline
    add eax, 3
    add ebx, 3
    mov cl, 'W'
    mov esi, 0x00FFFFFF
    call gfx_draw_char
    add eax, 10
    mov cl, '3'
    mov esi, 0x0000F0FF
    call gfx_draw_char
    popad
    ret
.i_files:
    mov ecx, 12
    mov edx, 5
    mov esi, 0x00FFB800
    call gfx_fill_rect
    add ebx, 4
    mov ecx, 28
    mov edx, 18
    mov esi, 0x00FFD040
    call gfx_fill_rect
    mov esi, COL_BLACK
    call gfx_rect_outline
    popad
    ret

; ----------------------------------------------------------------------------
; Client 3: Notepad (with HackFS Save / Clear toolbar)
; ----------------------------------------------------------------------------
draw_client_notepad:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx
    ; White text area below 26px toolbar
    push eax
    push ebx
    push edx
    add ebx, 26
    sub edx, 26
    mov esi, COL_WHITE
    call gfx_fill_rect
    pop edx
    pop ebx
    pop eax
    ; Toolbar
    push edx
    mov edx, 26
    mov esi, [thm_frame]
    call gfx_fill_rect
    add ebx, 25
    mov esi, COL_BLACK
    call gfx_hline
    pop edx
    push eax
    push ebx
    add eax, 8
    add ebx, 5
    mov esi, note_filename
    mov edi, COL_BLACK
    call gfx_draw_string
    pop ebx
    pop eax
    mov eax, 296
    mov ebx, 2
    mov ecx, 54
    mov esi, str_nt_save
    call diag_draw_btn
    mov eax, 356
    mov ebx, 2
    mov ecx, 58
    mov esi, str_clear
    call diag_draw_btn

    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, 26
    mov ecx, [cli_w]
    mov edx, ecx
    sub edx, 16
    shr edx, 3
    cmp edx, 1
    jge .c_ok
    mov edx, 1
.c_ok:
    mov [note_max_cols], edx
    add eax, 8
    add ebx, 8
    mov [note_cur_x], eax
    mov [note_cur_y], ebx
    xor ecx, ecx
    mov esi, note_buf
.loop:
    mov al, [esi]
    test al, al
    jz .caret
    cmp al, 10
    je .nl
    push ecx
    push esi
    mov cl, al
    mov eax, [note_cur_x]
    mov ebx, [note_cur_y]
    mov esi, COL_BLACK
    call gfx_draw_char
    pop esi
    pop ecx
    add dword [note_cur_x], 8
    inc ecx
    cmp ecx, [note_max_cols]
    jb .next
.nl:
    mov eax, [cli_x]
    add eax, 8
    mov [note_cur_x], eax
    add dword [note_cur_y], 18
    xor ecx, ecx
.next:
    inc esi
    jmp .loop
.caret:
    cmp dword [cur_win_active], 1
    jne .done
    cmp byte [cursor_blink], 1
    jne .done
    mov eax, [note_cur_x]
    mov ebx, [note_cur_y]
    mov ecx, 2
    mov edx, 16
    mov esi, COL_BLACK
    call gfx_fill_rect
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Client 4: Paintbrush (pressure-sensitive!)
; ----------------------------------------------------------------------------
draw_client_paint:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov esi, [thm_frame]
    call gfx_fill_rect

    push eax
    push ebx
    add eax, 8
    add ebx, 6
    xor ecx, ecx
.swatch:
    push ecx
    mov esi, [paint_palette + ecx*4]
    mov ecx, 22
    mov edx, 20
    call gfx_fill_rect
    push eax
    mov eax, [esp + 4]
    cmp al, [paint_color_idx]
    pop eax
    jne .sn
    mov esi, COL_BLACK
    call gfx_rect_outline
    jmp .sx
.sn:
    mov esi, COL_DKGRAY
    call gfx_rect_outline
.sx:
    pop ecx
    add eax, 26
    inc ecx
    cmp ecx, 8
    jb .swatch
    pop ebx
    pop eax

    push eax
    push ebx
    add eax, 224
    add ebx, 6
    mov ecx, 60
    mov edx, 20
    mov esi, [thm_frame]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    add eax, 10
    add ebx, 2
    mov esi, str_clear
    mov edi, COL_BLACK
    call gfx_draw_string
    pop ebx
    pop eax

    add eax, 7
    add ebx, 33
    mov ecx, PAINT_W + 2
    mov edx, PAINT_H + 2
    mov edi, 1
    call gfx_bevel_rect

    inc eax
    inc ebx
    mov esi, PAINT_BUF_ADDR
    xor edx, edx
.row:
    mov ecx, ebx
    add ecx, edx
    test ecx, ecx
    jl .sr
    cmp ecx, [screen_h]
    jge .done
    imul edi, ecx, 1
    imul edi, [bb_pitch]
    lea edi, [edi + eax*4 + BACKBUF_ADDR]
    xor ecx, ecx
.col:
    push eax
    add eax, ecx
    test eax, eax
    jl .np
    cmp eax, [screen_w]
    jge .er
    pop eax
    movzx ebp, byte [esi + ecx]
    and ebp, 7
    mov ebp, [paint_palette + ebp*4]
    mov [edi + ecx*4], ebp
    inc ecx
    cmp ecx, PAINT_W
    jb .col
    jmp .sr
.np:
    pop eax
    inc ecx
    cmp ecx, PAINT_W
    jb .col
    jmp .sr
.er:
    pop eax
.sr:
    add esi, PAINT_W
    inc edx
    cmp edx, PAINT_H
    jb .row
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; CPUID Brand & Feature Detection
; ----------------------------------------------------------------------------
detect_cpu:
    pushad
    ; Feature flags (CPUID EAX=1 -> EDX)
    mov eax, 1
    cpuid
    mov edi, cpu_feat_str
    mov byte [edi], 0
    test edx, (1 << 23)                 ; MMX
    jz .no_mmx
    mov dword [edi], "MMX "
    add edi, 4
.no_mmx:
    test edx, (1 << 25)                 ; SSE
    jz .no_sse
    mov dword [edi], "SSE "
    add edi, 4
.no_sse:
    test edx, (1 << 26)                 ; SSE2
    jz .no_sse2
    mov dword [edi], "SSE2"
    mov byte [edi+4], " "
    add edi, 5
.no_sse2:
    test edx, (1 << 9)                  ; APIC
    jz .no_apic
    mov dword [edi], "APIC"
    add edi, 4
.no_apic:
    mov byte [edi], 0

    ; Brand string (0x80000002..0x80000004)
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
theme_id:         db 0                  ; 0 = Cyber 3.11, 1 = Classic 3.11

thm_desktop:      dd 0
thm_grid_bg:      dd 0
thm_deck_bg:      dd 0
thm_frame:        dd 0
thm_title_act:    dd 0
thm_title_fg:     dd 0
thm_title_ina:    dd 0
thm_accent:       dd 0
thm_panel_bg:     dd 0
thm_panel_fg:     dd 0
thm_btn_bg:       dd 0
thm_cell_bg:      dd 0
thm_cell_dim:     dd 0
thm_grid_line:    dd 0
thm_today_bg:     dd 0
thm_sel_bg:       dd 0

drag_win:         db 0xFF
drag_off_x:       dd 0
drag_off_y:       dd 0
paint_active:     db 0
paint_color_idx:  db 0

cur_win_id:       dd 0
cur_win_ptr:      dd 0
cur_win_active:   dd 0
cli_x:            dd 0
cli_y:            dd 0
cli_w:            dd 0
cli_h:            dd 0

note_len:         dd 0
note_max_cols:    dd 40
note_cur_x:       dd 0
note_cur_y:       dd 0

z_order:          db WIN_GEMINI, WIN_FILES, WIN_WEB, WIN_TERM, WIN_PAINT, WIN_NOTEPAD, WIN_PROGMGR, WIN_DIAG, WIN_CALENDAR

win_table:
    ; 0: Program Manager
    dd 20, 496, 404, 232
    db 1, 0, 0, 0
    dd str_title_prog, 0, 0
    ; 1: Cyber Calendar
    dd 20, 34, 510, 470
    db 1, 0, 0, 0
    dd str_title_cal, 0, 0
    ; 2: System Diagnostics
    dd 546, 34, 458, 470
    db 1, 0, 0, 0
    dd str_title_diag, 0, 0
    ; 3: Notepad
    dd 140, 140, 440, 280
    db 0, 0, 0, 0
    dd str_title_note, 0, 0
    ; 4: Paintbrush
    dd 220, 120, 310, 270
    db 0, 0, 0, 0
    dd str_title_paint, 0, 0
    ; 5: Terminal
    dd 44, 180, 520, 396
    db 0, 0, 0, 0
    dd str_title_term, 0, 0
    ; 6: Cyber Browser (v0.9 Rich Crunchy)
    dd 290, 56, 680, 500
    db 0, 0, 0, 0
    dd str_title_web, 0, 0
    ; 7: File Manager
    dd 110, 90, 510, 390
    db 0, 0, 0, 0
    dd str_title_files, 0, 0
    ; 8: Gemini AI Neural Link
    dd 220, 68, 580, 440
    db 0, 0, 0, 0
    dd str_title_gemini, 0, 0

win_saved_rects:
    times (WIN_COUNT * 4) dd 0

paint_palette:
    dd 0x00000000, 0x00C00000, 0x00008000, 0x000000C0
    dd 0x00FFFF00, 0x00800080, 0x00008080, 0x00FFFFFF

str_title_prog:   db "Program Manager", 0
str_title_cal:    db "Cyber Calendar", 0
str_title_diag:   db "System Diagnostics", 0
str_title_note:   db "Notepad", 0
str_title_paint:  db "Paintbrush", 0
str_title_term:   db "Terminal", 0
str_title_web:    db "Cyber Browser", 0
str_title_files:  db "File Manager", 0
str_title_gemini: db "GEMINI // NEURAL LINK", 0
str_menubar:      db "File  Options  Window  Help", 0
str_corner_badge: db "HackOS v0.10 // X41T", 0

str_dk_pm:        db "Prog", 0
str_dk_cal:       db "Cal", 0
str_dk_diag:      db "Diag", 0
str_dk_term:      db "Term", 0
str_dk_web:       db "Web", 0
str_dk_file:      db "File", 0
str_dk_gem:       db "Gem", 0
str_dk_note:      db "Note", 0
str_ico_gem_bar:  db "[*] GEMINI AI // NEURAL LINK (TLS 1.3)", 0
str_dk_paint:     db "Pnt", 0
str_dk_thm_cyber: db "CYBER", 0
str_dk_thm_311:   db "3.11 ", 0
str_dk_pen_on:    db "PEN:ON", 0
str_dk_pen_off:   db "PEN:--", 0
str_dk_wifi:      db "WiFi:Barnlink", 0
dk_wifi_buf:      times 20 db 0

str_ico_cal:      db "Calendar", 0
str_ico_diag:     db "Diag", 0
str_ico_term:     db "Terminal", 0
str_ico_web:      db "Browser", 0
str_ico_files:    db "Files", 0
str_ico_note:     db "Notepad", 0
str_ico_paint:    db "Paintbrush", 0
str_nt_save:      db "Save", 0
note_filename:    db "notes.txt"
                  times 36 - ($ - note_filename) db 0
str_cal_tl:       db "Tap TOP-LEFT target (Esc to cancel)", 0
str_cal_br:       db "Tap BOTTOM-RIGHT target (Esc to cancel)", 0
str_prog_tip:     db "Alt+Tab cycles windows | Top deck launches", 0
str_clear:        db "Clear", 0

note_default:     db "Welcome to HackOS v0.5 (Cyber 3.11)!", 10, "2915ABG WPA2 + Live WiFi Setup + Web URL Bar.", 10, "Type here with your keyboard...", 10, 0

cpu_brand_str:    times 52 db 0
cpu_feat_str:     times 32 db 0
num_buf:          times 16 db 0
note_buf:         times NOTE_MAX db 0
