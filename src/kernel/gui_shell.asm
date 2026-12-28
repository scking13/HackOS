; ============================================================================
; HackOS 95 - Windows 95 + Cyberpunk Desktop Shell (v0.11)
; ============================================================================
; Provides:
;   - 4 wallpapers (Cyber Horizon, Tactical Grid, Scanline Matrix, Solid)
;   - 9 selectable / double-clickable desktop icons
;   - Bottom 30px Win95 taskbar (Start, Quick Launch, dynamic tasks, Tray)
;   - Start Menu w/ vertical HACKOS 95 sidebar + cascading flyouts
;   - Window Menu Bar dropdowns, System Menu, Desktop & Taskbar context menus
;   - Modal dialogs: Display Properties (live CRT), Run..., About, Shut Down
;   - Cascade, Tile, Minimize All / Show Desktop
; ============================================================================

; Menu IDs
MENU_NONE       equ 0
MENU_START      equ 1
MENU_FILE       equ 2
MENU_VIEW       equ 3
MENU_WINDOW     equ 4
MENU_HELP       equ 5
MENU_SYS        equ 6
MENU_DESK_CTX   equ 7
MENU_TASK_CTX   equ 8
MENU_EDIT_CTX   equ 9

; Start submenu IDs
SUB_NONE        equ 0
SUB_PROGRAMS    equ 1
SUB_SETTINGS    equ 2
SUB_PACKAGES    equ 3

; Modal dialog IDs
DLG_NONE        equ 0
DLG_DISPLAY     equ 1
DLG_RUN         equ 2
DLG_ABOUT       equ 3
DLG_SHUTDOWN    equ 4
DLG_OPEN_WITH   equ 5

; Shell geometry constants
TASKBAR_H       equ 30
TRAY_W          equ 196
MENU_ITEM_H     equ 22
MENU_SEP_H      equ 8
START_SIDE_W    equ 26
DESK_ICON_COUNT equ 13
DESK_TILE_W     equ 84
DESK_TILE_H     equ 72

; Menu item struct: dd label_ptr, dd icon_id (-1=none, -2=sep), dd action_id
; action_id == 0 -> separator
ACT_NONE            equ 0
ACT_SUB_PROGRAMS    equ 1
ACT_SUB_SETTINGS    equ 2
ACT_SUB_PACKAGES    equ 3
ACT_OPEN_PKG_BASE   equ 100
ACT_OPEN_PROGMGR    equ 10
ACT_OPEN_CAL        equ 11
ACT_OPEN_DIAG       equ 12
ACT_OPEN_NOTE       equ 13
ACT_OPEN_PAINT      equ 14
ACT_OPEN_TERM       equ 15
ACT_OPEN_WEB        equ 16
ACT_OPEN_FILES      equ 17
ACT_OPEN_GEMINI     equ 18
ACT_OPEN_GH         equ 19
ACT_OPEN_WIFI       equ 20
ACT_OPEN_PEN        equ 21
ACT_CALIBRATE       equ 22
ACT_DLG_DISPLAY     equ 23
ACT_DLG_RUN         equ 24
ACT_DLG_ABOUT       equ 25
ACT_DLG_SHUTDOWN    equ 26
ACT_OPEN_PERF       equ 27
ACT_OPEN_BUTTONS    equ 28
ACT_OPEN_MEDIA      equ 29
ACT_OPEN_DOOM       equ 50
ACT_OPEN_DISKS      equ 51
ACT_SAVE_ALL        equ 30
ACT_CLOSE_ACT       equ 31
ACT_THEME_CYBER     equ 32
ACT_THEME_CLASSIC   equ 33
ACT_THEME_SYNTH     equ 34
ACT_THEME_NEXT      equ 35
ACT_THEME_NEO       equ 36
ACT_CASCADE         equ 36
ACT_TILE            equ 37
ACT_MIN_ALL         equ 38
ACT_MAX_TOGGLE      equ 39
ACT_ALT_TAB         equ 40
ACT_CTX_RESTORE     equ 41
ACT_CTX_MIN         equ 42
ACT_CTX_MAX         equ 43
ACT_CTX_CLOSE       equ 44
ACT_EDIT_CUT        equ 45
ACT_EDIT_COPY       equ 46
ACT_EDIT_PASTE      equ 47
ACT_EDIT_SELALL     equ 48
ACT_EDIT_CLEAR      equ 49

; ============================================================================
; 1. Desktop Wallpaper & HUD Watermark
; ============================================================================
gui_draw_wallpaper:
    pushad
    mov eax, [screen_h]
    sub eax, TASKBAR_H
    mov [wp_work_h], eax

    movzx edx, byte [desktop_wp_id]
    cmp dl, 0
    je .wp_horizon
    cmp dl, 1
    je .wp_grid
    cmp dl, 2
    je .wp_matrix
    jmp .wp_solid

; --- 0: Cyber Horizon (or Atmospheric Carbon dot-grid in Neo-Cyber theme 3) ---
.wp_horizon:
    cmp byte [theme_id], 3
    jne .wp_hor_retro
    ; Calm modern matte vertical carbon gradient + subtle 48px micro-dot grid
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [wp_work_h]
    mov esi, [thm_hor_sky1]
    mov edi, [thm_hor_sky2]
    call gfx_vgradient_rect
    mov ebx, 24
.nd_y:
    cmp ebx, [wp_work_h]
    jge .wp_done
    mov eax, 24
.nd_x:
    cmp eax, [screen_w]
    jge .nd_ny
    push eax
    push ebx
    mov ecx, 2
    mov edx, 2
    mov esi, 0x001E293B
    call gfx_fill_rect
    pop ebx
    pop eax
    add eax, 48
    jmp .nd_x
.nd_ny:
    add ebx, 48
    jmp .nd_y

.wp_hor_retro:
    ; y_hor = wp_work_h * 62 / 100
    mov eax, [wp_work_h]
    imul eax, 62
    xor edx, edx
    mov ecx, 100
    div ecx
    mov [wp_y_hor], eax

    ; Sky vertical gradient
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [wp_y_hor]
    mov esi, [thm_hor_sky1]
    mov edi, [thm_hor_sky2]
    call gfx_vgradient_rect

    ; Subtle star/node dots in upper sky (procedural, deterministic)
    xor ecx, ecx
.star_l:
    cmp ecx, 28
    jae .hor_sun
    ; x = ((ecx * 137 + 41) % screen_w), y = ((ecx * 73 + 17) % (y_hor - 24))
    mov eax, ecx
    imul eax, 137
    add eax, 41
    xor edx, edx
    div dword [screen_w]
    mov ebp, edx                        ; sx
    mov eax, ecx
    imul eax, 73
    add eax, 17
    mov ebx, [wp_y_hor]
    sub ebx, 24
    cmp ebx, 16
    jle .hor_sun
    xor edx, edx
    div ebx
    mov ebx, edx                        ; sy
    mov eax, ebp
    push ecx
    mov ecx, 2
    mov edx, 2
    mov esi, 0x00406888
    cmp byte [theme_id], 2
    jne .st_c
    mov esi, 0x008050A8
.st_c:
    call gfx_fill_rect
    pop ecx
    inc ecx
    jmp .star_l

.hor_sun:
    ; Subtle stylized synthwave horizon sun bands centered at screen_w/2
    mov eax, [screen_w]
    shr eax, 1
    sub eax, 64
    mov ebx, [wp_y_hor]
    sub ebx, 36
    cmp ebx, 8
    jl .hor_floor
    mov ecx, 128
    mov edx, 36
    mov esi, [thm_accent2]
    call gfx_fill_rect
    ; Slice dark sky bands through lower half of sun for retro synth look
    mov ebx, [wp_y_hor]
    sub ebx, 24
    mov ecx, 128
    mov edx, 3
    mov esi, [thm_hor_sky2]
    call gfx_fill_rect
    add ebx, 8
    mov edx, 4
    call gfx_fill_rect
    add ebx, 9
    mov edx, 5
    call gfx_fill_rect

.hor_floor:
    ; Floor vertical gradient below horizon
    xor eax, eax
    mov ebx, [wp_y_hor]
    mov ecx, [screen_w]
    mov edx, [wp_work_h]
    sub edx, ebx
    mov esi, [thm_hor_floor1]
    mov edi, [thm_hor_floor2]
    call gfx_vgradient_rect

    ; 2px glowing horizon bar
    xor eax, eax
    mov ebx, [wp_y_hor]
    mov ecx, [screen_w]
    mov esi, [thm_accent]
    call gfx_hline
    inc ebx
    mov esi, [thm_accent2]
    call gfx_hline

    ; Horizontal receding perspective grid lines (geometrically spaced)
    mov eax, 6                          ; step delta
    mov ebx, [wp_y_hor]
    add ebx, 5
.hg_line:
    cmp ebx, [wp_work_h]
    jge .hg_rays
    push eax
    push ebx
    xor eax, eax
    mov ecx, [screen_w]
    mov esi, [thm_hor_grid]
    call gfx_hline
    pop ebx
    pop eax
    add ebx, eax
    add eax, 4                          ; accelerating perspective spacing
    jmp .hg_line

.hg_rays:
    ; Perspective rays fanning from vanishing point (screen_w/2, y_hor) to bottom edge
    mov ebp, [screen_w]
    shr ebp, 1                          ; vp_x
    mov edi, -6                         ; ray index -6..+6
.ray_l:
    cmp edi, 6
    jg .wp_done
    mov eax, ebp
    mov ebx, [wp_y_hor]
    add ebx, 2
    mov ecx, edi
    imul ecx, 175
    add ecx, ebp                        ; target x at bottom
    mov edx, [wp_work_h]
    dec edx
    mov esi, [thm_hor_grid]
    call gfx_draw_line
    inc edi
    jmp .ray_l

; --- 1: Tactical Grid ---
.wp_grid:
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [wp_work_h]
    mov esi, [thm_desktop]
    call gfx_fill_rect
    mov eax, 32
.tg_v:
    cmp eax, [screen_w]
    jge .tg_h_s
    xor ebx, ebx
    mov edx, [wp_work_h]
    mov esi, [thm_grid_bg]
    call gfx_vline
    add eax, 32
    jmp .tg_v
.tg_h_s:
    mov ebx, 32
.tg_h:
    cmp ebx, [wp_work_h]
    jge .tg_pips
    xor eax, eax
    mov ecx, [screen_w]
    mov esi, [thm_grid_bg]
    call gfx_hline
    add ebx, 32
    jmp .tg_h
.tg_pips:
    ; Bright crosshair pips at 128px intersections
    mov ebx, 128
.tp_y:
    cmp ebx, [wp_work_h]
    jge .wp_done
    mov eax, 128
.tp_x:
    cmp eax, [screen_w]
    jge .tp_ny
    push eax
    push ebx
    sub eax, 3
    mov ecx, 7
    mov esi, [thm_accent]
    call gfx_hline
    pop ebx
    pop eax
    push eax
    push ebx
    sub ebx, 3
    mov edx, 7
    mov esi, [thm_accent]
    call gfx_vline
    pop ebx
    pop eax
    add eax, 128
    jmp .tp_x
.tp_ny:
    add ebx, 128
    jmp .tp_y

; --- 2: Scanline Matrix ---
.wp_matrix:
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [wp_work_h]
    mov esi, [thm_hor_sky1]
    mov edi, [thm_hor_floor2]
    call gfx_vgradient_rect
    ; Subtle vertical telemetry columns on right side
    mov eax, [screen_w]
    sub eax, 240
    xor ecx, ecx
.mx_c:
    cmp ecx, 8
    jae .mx_sl
    push eax
    push ecx
    xor ebx, ebx
    mov edx, [wp_work_h]
    mov esi, [thm_grid_bg]
    call gfx_vline
    pop ecx
    pop eax
    add eax, 28
    inc ecx
    jmp .mx_c
.mx_sl:
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [wp_work_h]
    call gfx_draw_scanlines
    jmp .wp_done

; --- 3: Solid ---
.wp_solid:
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [wp_work_h]
    mov esi, [thm_desktop]
    call gfx_fill_rect

.wp_done:
    ; Optional global CRT scanline pass over desktop
    cmp byte [opt_scanlines], 1
    jne .wp_hud
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [wp_work_h]
    call gfx_draw_scanlines

.wp_hud:
    ; Subtle bottom-right HUD watermark just above taskbar
    cmp byte [theme_id], 1
    je .wp_hud_classic
    cmp byte [theme_id], 3
    je .wp_hud_neo
    mov eax, [screen_w]
    sub eax, 260
    mov ebx, [wp_work_h]
    sub ebx, 40
    mov esi, str_hud_line1
    mov edi, [thm_accent]
    call gfx_draw_string_bold
    add ebx, 18
    mov esi, str_hud_line2
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    popad
    ret
.wp_hud_neo:
    mov eax, [screen_w]
    sub eax, 224
    mov ebx, [wp_work_h]
    sub ebx, 36
    push eax
    push ebx
    mov ecx, 24
    mov edx, 2
    mov esi, [thm_accent]
    call gfx_fill_rect
    pop ebx
    pop eax
    add eax, 32
    sub ebx, 6
    mov esi, str_hud_neo
    mov edi, 0x0064748B
    call gfx_draw_string
    popad
    ret
.wp_hud_classic:
    mov eax, [screen_w]
    sub eax, 200
    mov ebx, [wp_work_h]
    sub ebx, 24
    mov esi, str_hud_classic
    mov edi, 0x00C0E8E8
    call gfx_draw_string
    popad
    ret

; ============================================================================
; 2. Desktop Icons
; ============================================================================
; Computes (EAX=x, EBX=y) for desktop icon index ECX (0..DESK_ICON_COUNT-1)
gui_get_desk_icon_pos:
    push edx
    push ebp
    mov ebp, 6                          ; rows per column on >=600px height
    cmp dword [screen_h], 600
    jge .gdp_ok
    mov ebp, 5
.gdp_ok:
    mov eax, ecx
    xor edx, edx
    div ebp                             ; EAX = col, EDX = row
    imul eax, 88
    add eax, 14
    mov ebx, edx
    imul ebx, 80
    add ebx, 12
    pop ebp
    pop edx
    ret

gui_draw_desktop_icons:
    pushad
    xor ecx, ecx
.di_loop:
    cmp ecx, DESK_ICON_COUNT
    jae .di_done
    call gui_get_desk_icon_pos          ; EAX=tile_x, EBX=tile_y
    mov [sh_x], eax
    mov [sh_y], ebx

    ; Selected state backing & dotted Win95 focus ring
    cmp ecx, [desk_sel_idx]
    jne .di_art
    mov eax, [sh_x]
    add eax, 21
    mov ebx, [sh_y]
    add ebx, 2
    push ecx
    mov ecx, 42
    mov edx, 38
    mov esi, [thm_menu_hl_bg]
    call gfx_fill_rect
    mov esi, [thm_accent]
    call gfx_rect_outline
    pop ecx

.di_art:
    mov eax, [sh_x]
    add eax, 26
    mov ebx, [sh_y]
    add ebx, 5
    call draw_desktop_icon_art

    ; Centered label under icon
    mov esi, [desk_icon_labels + ecx*4]
    call str_len                        ; EAX = len
    mov edx, eax
    shl edx, 3                          ; pixel width
    mov eax, DESK_TILE_W
    sub eax, edx
    sar eax, 1
    add eax, [sh_x]
    mov ebx, [sh_y]
    add ebx, 46

    cmp ecx, [desk_sel_idx]
    je .di_lbl_sel
    ; Unselected: dark contrast pill in cyber themes for crisp legibility over grid
    cmp byte [theme_id], 1
    je .di_lbl_draw
    push eax
    push ebx
    push ecx
    push esi
    sub eax, 3
    sub ebx, 1
    mov ecx, edx
    add ecx, 6
    mov edx, 18
    mov esi, [thm_panel_bg]
    call gfx_fill_rect
    pop esi
    pop ecx
    pop ebx
    pop eax
.di_lbl_draw:
    mov edi, 0x00FFFFFF
    call gfx_draw_string
    jmp .di_nx

.di_lbl_sel:
    push eax
    push ebx
    push ecx
    push esi
    sub eax, 4
    sub ebx, 1
    mov ecx, edx
    add ecx, 8
    mov edx, 18
    mov esi, [thm_menu_hl_bg]
    call gfx_fill_rect
    mov esi, [thm_accent]
    call gfx_draw_dotted_rect
    pop esi
    pop ecx
    pop ebx
    pop eax
    mov edi, [thm_menu_hl_fg]
    call gfx_draw_string

.di_nx:
    inc ecx
    jmp .di_loop
.di_done:
    popad
    ret

; Hit test desktop icon at (EAX=mx, EBX=my) -> CF=1, ECX=icon_idx if hit
gui_hit_desktop_icon:
    push eax
    push ebx
    push edx
    push ebp
    mov ebp, eax                        ; mx
    mov edx, ebx                        ; my
    xor ecx, ecx
.hi_l:
    cmp ecx, DESK_ICON_COUNT
    jae .hi_no
    call gui_get_desk_icon_pos          ; EAX=tx, EBX=ty
    cmp ebp, eax
    jl .hi_nx
    add eax, DESK_TILE_W
    cmp ebp, eax
    jge .hi_nx
    cmp edx, ebx
    jl .hi_nx
    add ebx, DESK_TILE_H
    cmp edx, ebx
    jge .hi_nx
    pop ebp
    pop edx
    pop ebx
    pop eax
    stc
    ret
.hi_nx:
    inc ecx
    jmp .hi_l
.hi_no:
    pop ebp
    pop edx
    pop ebx
    pop eax
    clc
    ret

; Launch desktop icon ECX (0..9)
gui_launch_desktop_icon:
    pushad
    movzx eax, cl
    cmp eax, DESK_ICON_COUNT
    jae .done
    cmp al, 8
    je .open_disp
    movzx edi, byte [desk_icon_targets + eax]
    cmp edi, WIN_GREENHOUSE
    je .open_gh
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret
.open_gh:
    call gh_open_window
    mov byte [gui_full_dirty], 1
    popad
    ret
.open_disp:
    call gui_open_display_dialog
    popad
    ret

; ============================================================================
; 3. Bottom Windows 95 Taskbar
; ============================================================================
draw_taskbar:
    pushad
    mov eax, [screen_h]
    sub eax, TASKBAR_H
    mov [tb_y], eax

    ; Background fill
    xor eax, eax
    mov ebx, [tb_y]
    mov ecx, [screen_w]
    mov edx, TASKBAR_H
    mov esi, [thm_deck_bg]
    call gfx_fill_rect

    ; Top edge (1px hairline in Neo-Cyber, 2px ridge + neon trace in retro themes)
    xor eax, eax
    mov ebx, [tb_y]
    mov ecx, [screen_w]
    cmp byte [theme_id], 3
    jne .tb_top_retro
    mov esi, [thm_bevel_lo]
    call gfx_hline
    jmp .tb_start
.tb_top_retro:
    mov esi, [thm_bevel_hi]
    call gfx_hline
    inc ebx
    mov esi, [thm_bevel_mid_hi]
    call gfx_hline
    ; Neon accent trace in cyber themes
    cmp byte [theme_id], 1
    je .tb_start
    mov ebx, [tb_y]
    mov esi, [thm_accent]
    call gfx_hline

.tb_start:
    ; [Start] button (x=4, y=tb_y+3, w=78, h=24)
    mov eax, 4
    mov ebx, [tb_y]
    add ebx, 3
    mov ecx, 78
    mov edx, 24
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi                        ; raised
    cmp byte [active_menu], MENU_START
    jne .st_bev
    mov edi, 1                          ; sunken when Start Menu is open
.st_bev:
    call gfx_bevel_95

    ; Offset icon + text +1,+1 when pressed
    xor edx, edx
    cmp byte [active_menu], MENU_START
    jne .st_txt
    inc edx
.st_txt:
    mov eax, 10
    add eax, edx
    mov ebx, [tb_y]
    add ebx, 8
    add ebx, edx
    mov ecx, 9                          ; Cyber-95 4-pane flag
    call draw_mini_icon

    mov eax, 29
    add eax, edx
    mov ebx, [tb_y]
    add ebx, 7
    add ebx, edx
    mov esi, str_tb_start
    mov edi, [thm_btn_fg]
    call gfx_draw_string_bold

    ; Etched vertical divider (x=86)
    mov eax, 86
    mov ebx, [tb_y]
    add ebx, 5
    mov edx, 20
    mov esi, [thm_bevel_lo]
    call gfx_vline
    inc eax
    mov esi, [thm_bevel_hi]
    call gfx_vline

    ; Quick Launch Strip: 4 x 22x22 buttons at x=92,116,140,164
    xor ecx, ecx
.ql_l:
    cmp ecx, 4
    jae .ql_div
    mov eax, ecx
    imul eax, 24
    add eax, 92
    mov ebx, [tb_y]
    add ebx, 4
    cmp ecx, [tb_ql_hover]
    jne .ql_ico
    push ecx
    mov ecx, 22
    mov edx, 22
    mov edi, 3                          ; thin raised hover bevel
    call gfx_bevel_95
    pop ecx
.ql_ico:
    push eax
    push ebx
    push ecx
    add eax, 4
    add ebx, 4
    movzx ecx, byte [tb_ql_icons + ecx]
    call draw_mini_icon
    pop ecx
    pop ebx
    pop eax
    inc ecx
    jmp .ql_l

.ql_div:
    mov eax, 192
    mov ebx, [tb_y]
    add ebx, 5
    mov edx, 20
    mov esi, [thm_bevel_lo]
    call gfx_vline
    inc eax
    mov esi, [thm_bevel_hi]
    call gfx_vline

    ; Dynamic Running Tasks Band (x=198 .. tray_x - 8)
    call tb_compute_tasks
    mov eax, [tb_task_cnt]
    test eax, eax
    jz .tb_tray

    movzx ebp, byte [z_order + WIN_COUNT - 1]  ; front window ID
    xor ecx, ecx
.tk_l:
    cmp ecx, [tb_task_cnt]
    jae .tb_tray
    movzx edx, byte [tb_task_ids + ecx] ; window ID
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table

    mov eax, ecx
    mov edi, [tb_task_bw]
    add edi, 4
    imul eax, edi
    add eax, 198
    mov [sh_x], eax
    mov ebx, [tb_y]
    add ebx, 3
    mov [sh_y], ebx

    ; Determine active flag
    mov byte [tb_is_act], 0
    cmp byte [esi + WF_STATE], 1
    jne .tk_bg
    cmp edx, ebp
    jne .tk_bg
    mov byte [tb_is_act], 1
.tk_bg:
    push ecx
    push edx
    push esi
    mov eax, [sh_x]
    mov ebx, [sh_y]
    mov ecx, [tb_task_bw]
    mov edx, 24
    mov esi, [thm_btn_bg]
    cmp byte [theme_id], 3
    jne .tk_bg_retro
    cmp byte [tb_is_act], 1
    je .tk_bg2_go
    mov esi, [thm_deck_bg]
    call gfx_fill_rect
    mov esi, [thm_bevel_lo]
    call gfx_rect_outline
    jmp .tk_no_bar
.tk_bg_retro:
    cmp byte [tb_is_act], 1
    jne .tk_bg2
    mov esi, [thm_panel_bg]
.tk_bg2:
    call gfx_fill_rect
    xor edi, edi
    cmp byte [tb_is_act], 1
    jne .tk_bv
    mov edi, 1
.tk_bv:
    call gfx_bevel_95
    jmp .tk_bar_chk
.tk_bg2_go:
    call gfx_fill_rect
    mov esi, [thm_bevel_hi]
    call gfx_rect_outline
    ; Modern dock bottom 2px centered accent underline on active window
    add eax, 8
    add ebx, 21
    sub ecx, 16
    mov edx, 2
    mov esi, [thm_accent]
    call gfx_fill_rect
    jmp .tk_no_bar
.tk_bar_chk:
    ; Top neon accent bar on active task button
    cmp byte [tb_is_act], 1
    jne .tk_no_bar
    cmp byte [theme_id], 1
    je .tk_no_bar
    add eax, 2
    add ebx, 1
    sub ecx, 4
    mov edx, 2
    mov esi, [thm_accent]
    call gfx_fill_rect
.tk_no_bar:
    pop esi
    pop edx
    pop ecx

    ; Mini icon via APP_DESC
    push ecx
    mov eax, [sh_x]
    add eax, 5
    mov ebx, [sh_y]
    add ebx, 5
    imul ecx, edx, AD_SZ
    mov ecx, [app_descs + ecx + AD_MINI_ICON]
    call draw_mini_icon
    pop ecx

    ; Truncated title
    push ecx
    push esi
    mov esi, [esi + WF_TITLE]
    mov eax, [tb_task_bw]
    sub eax, 26
    cmp eax, 8
    jge .tk_tc
    mov eax, 8
.tk_tc:
    shr eax, 3                          ; max chars
    mov ecx, eax
    mov eax, [sh_x]
    add eax, 23
    mov ebx, [sh_y]
    add ebx, 4
    mov edi, [thm_btn_fg]
    cmp byte [tb_is_act], 1
    jne .tk_t2
    mov edi, [thm_accent]
    cmp byte [theme_id], 1
    jne .tk_tbld
    mov edi, [thm_btn_fg]
.tk_tbld:
    call gfx_draw_string_trunc
    pop esi
    pop ecx
    jmp .tk_nx
.tk_t2:
    call gfx_draw_string_trunc
    pop esi
    pop ecx
.tk_nx:
    inc ecx
    jmp .tk_l

.tb_tray:
    ; Sunken System Tray (right side)
    mov eax, [screen_w]
    sub eax, TRAY_W + 4
    mov [tb_tray_x], eax

    ; Background Async Downloads Pill (shown when async_net_active_cnt > 0)
    mov ecx, [async_net_active_cnt]
    test ecx, ecx
    jz .tb_no_dl
    push eax
    sub eax, 50
    mov ebx, [tb_y]
    add ebx, 5
    push eax
    push ebx
    mov ecx, 46
    mov edx, 20
    mov esi, [thm_panel_bg]
    call gfx_fill_rect
    mov esi, [thm_accent]
    call gfx_rect_outline
    pop ebx
    pop eax
    add eax, 5
    add ebx, 2
    mov esi, str_tb_dl
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 24
    push eax
    mov eax, [async_net_active_cnt]
    cmp eax, 9
    jbe .dl_d1
    mov eax, 9
.dl_d1:
    add al, '0'
    mov [tb_dl_cnt], al
    pop eax
    mov esi, tb_dl_cnt
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop eax
.tb_no_dl:
    mov ebx, [tb_y]
    add ebx, 3
    mov ecx, TRAY_W
    mov edx, 24
    mov esi, [thm_panel_bg]
    cmp byte [theme_id], 1
    jne .tr_fill
    mov esi, [thm_frame]
.tr_fill:
    call gfx_fill_rect
    mov edi, 2                          ; thin sunken
    call gfx_bevel_95

    ; Theme badge ("NEO" / "CYB" / "95 " / "SYN")
    mov eax, [tb_tray_x]
    add eax, 6
    mov ebx, [tb_y]
    add ebx, 7
    mov esi, str_tr_cyb
    cmp byte [theme_id], 3
    jne .tr_t1
    mov esi, str_tr_neo
    jmp .tr_td
.tr_t1:
    cmp byte [theme_id], 1
    jne .tr_t2
    mov esi, str_tr_95
    jmp .tr_td
.tr_t2:
    cmp byte [theme_id], 2
    jne .tr_td
    mov esi, str_tr_syn
.tr_td:
    mov edi, [thm_accent]
    call gfx_draw_string_bold

    ; Pen icon
    mov eax, [tb_tray_x]
    add eax, 40
    mov ebx, [tb_y]
    add ebx, 8
    call draw_tray_pen_icon

    ; Wi-Fi icon
    mov eax, [tb_tray_x]
    add eax, 60
    mov ebx, [tb_y]
    add ebx, 8
    call draw_tray_wifi_icon

    ; Speaker icon
    mov eax, [tb_tray_x]
    add eax, 80
    mov ebx, [tb_y]
    add ebx, 8
    call draw_tray_speaker_icon

    ; Vertical divider before clock
    mov eax, [tb_tray_x]
    add eax, 102
    mov ebx, [tb_y]
    add ebx, 6
    mov edx, 18
    mov esi, [thm_bevel_lo]
    call gfx_vline

    ; Live digital clock HH:MM:SS
    mov eax, [tb_tray_x]
    add eax, 114
    mov ebx, [tb_y]
    add ebx, 7
    mov esi, cal_clock_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    popad
    ret

; Populates tb_task_ids, tb_task_cnt, tb_task_bw
tb_compute_tasks:
    pushad
    xor ecx, ecx                        ; win_id
    xor ebp, ebp                        ; count
.ct_l:
    cmp ecx, WIN_COUNT
    jae .ct_calc
    imul esi, ecx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 0
    je .ct_nx
    mov [tb_task_ids + ebp], cl
    inc ebp
.ct_nx:
    inc ecx
    jmp .ct_l
.ct_calc:
    mov [tb_task_cnt], ebp
    test ebp, ebp
    jz .ct_done
    mov eax, [screen_w]
    sub eax, TRAY_W + 4
    sub eax, 206                        ; avail_w = tray_x - 8 - 198
    cmp eax, 60
    jge .ct_div
    mov eax, 60
.ct_div:
    xor edx, edx
    div ebp
    sub eax, 4
    cmp eax, 148
    jle .ct_min
    mov eax, 148
.ct_min:
    cmp eax, 52
    jge .ct_save
    mov eax, 52
.ct_save:
    mov [tb_task_bw], eax
.ct_done:
    popad
    ret

; Handle left-click on taskbar (EAX=mx, EBX=my)
handle_taskbar_click:
    pushad
    mov edx, [screen_w]
    sub edx, TRAY_W + 4

    ; [Start] button x=4..82
    cmp eax, 4
    jl .ht_done
    cmp eax, 82
    jge .ht_ql
    call gui_toggle_start_menu
    jmp .ht_done

.ht_ql:
    ; Quick Launch x=92..188
    cmp eax, 92
    jl .ht_tasks
    cmp eax, 188
    jge .ht_tasks
    sub eax, 92
    push edx
    xor edx, edx
    mov ecx, 24
    div ecx                             ; 0..3
    pop edx
    cmp eax, 0
    jne .ql_1
    call gui_toggle_show_desktop
    jmp .ht_done
.ql_1:
    cmp eax, 1
    jne .ql_2
    mov edi, WIN_WEB
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .ht_done
.ql_2:
    cmp eax, 2
    jne .ql_3
    mov edi, WIN_TERM
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .ht_done
.ql_3:
    mov edi, WIN_GEMINI
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .ht_done

.ht_tasks:
    ; Tray area?
    cmp eax, edx
    jge .ht_tray
    ; Task buttons x=198..tray_x-8
    cmp eax, 198
    jl .ht_done
    call tb_compute_tasks
    cmp dword [tb_task_cnt], 0
    je .ht_done
    sub eax, 198
    mov ecx, [tb_task_bw]
    add ecx, 4
    xor edx, edx
    div ecx
    cmp eax, [tb_task_cnt]
    jae .ht_done
    movzx edi, byte [tb_task_ids + eax]
    imul esi, edi, WIN_STRUCT_SZ
    add esi, win_table
    ; If active & front -> minimize! Else restore & focus!
    movzx ebp, byte [z_order + WIN_COUNT - 1]
    cmp byte [esi + WF_STATE], 1
    jne .tk_open
    cmp edi, ebp
    jne .tk_open
    mov byte [esi + WF_STATE], 2
    call gui_promote_next_open
    mov byte [gui_full_dirty], 1
    jmp .ht_done
.tk_open:
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .ht_done

.ht_tray:
    sub eax, edx                        ; offset inside tray
    ; Theme badge x=0..38
    cmp eax, 38
    jge .tr_pen
    call gui_next_theme
    jmp .ht_done
.tr_pen:
    cmp eax, 58
    jge .tr_wifi
    mov byte [diag_tab], 1
    mov edi, WIN_DIAG
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .ht_done
.tr_wifi:
    cmp eax, 78
    jge .tr_spk
    mov byte [diag_tab], 2
    mov edi, WIN_DIAG
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .ht_done
.tr_spk:
    cmp eax, 102
    jge .tr_clk
    call sound_play_boot_ambient
    jmp .ht_done
.tr_clk:
    mov edi, WIN_CALENDAR
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
.ht_done:
    popad
    ret

; Handle right-click on taskbar (EAX=mx, EBX=my)
handle_taskbar_rclick:
    pushad
    mov edx, [screen_w]
    sub edx, TRAY_W + 4
    cmp eax, edx
    jl .trc_chk_task
    ; Right-click on tray -> open Display Properties
    call gui_open_display_dialog
    popad
    ret
.trc_chk_task:
    cmp eax, 198
    jl .trc_done
    call tb_compute_tasks
    cmp dword [tb_task_cnt], 0
    je .trc_done
    sub eax, 198
    mov ecx, [tb_task_bw]
    add ecx, 4
    xor edx, edx
    div ecx
    cmp eax, [tb_task_cnt]
    jae .trc_done
    movzx edi, byte [tb_task_ids + eax]
    mov eax, edi
    mov [ctx_target_win], al
    ; Open MENU_TASK_CTX right above taskbar
    mov eax, [mouse_x]
    mov ebx, [screen_h]
    sub ebx, TASKBAR_H
    mov edi, MENU_TASK_CTX
    call gui_open_popup_menu
.trc_done:
    popad
    ret

; ============================================================================
; 4. Start Menu, Dropdowns & Context Menus
; ============================================================================
gui_toggle_start_menu:
    pushad
    cmp byte [active_modal], DLG_NONE
    jne .tsm_done
    cmp byte [active_menu], MENU_START
    jne .tsm_open
    call gui_close_menus
    popad
    ret
.tsm_open:
    mov byte [active_menu], MENU_START
    mov byte [active_submenu], SUB_NONE
    mov dword [menu_hover_idx], -1
    mov dword [sub_hover_idx], -1
    mov dword [menu_x], 4
    mov dword [menu_w], 224
    ; Measure height
    mov esi, menu_start_items
    call menu_measure_height            ; EAX = h
    mov [menu_h], eax
    mov ebx, [screen_h]
    sub ebx, TASKBAR_H
    sub ebx, eax
    mov [menu_y], ebx
    mov byte [gui_full_dirty], 1
.tsm_done:
    popad
    ret

gui_close_menus:
    mov byte [active_menu], MENU_NONE
    mov byte [active_submenu], SUB_NONE
    mov dword [menu_hover_idx], -1
    mov dword [sub_hover_idx], -1
    mov byte [gui_full_dirty], 1
    ret

; Open popup menu EDI at (EAX=anchor_x, EBX=anchor_y; for bottom popups EBX is bottom)
gui_open_popup_menu:
    pushad
    push eax
    mov eax, edi
    mov [active_menu], al
    pop eax
    mov byte [active_submenu], SUB_NONE
    mov dword [menu_hover_idx], -1
    mov dword [sub_hover_idx], -1
    call menu_get_table                 ; ESI=items_ptr, ECX=width
    mov [menu_w], ecx
    mov [menu_x], eax
    push eax
    call menu_measure_height            ; EAX = h
    mov [menu_h], eax
    pop eax
    ; Clamp X to screen
    mov edx, [menu_x]
    add edx, [menu_w]
    cmp edx, [screen_w]
    jle .opm_xok
    mov edx, [screen_w]
    sub edx, [menu_w]
    sub edx, 2
    mov [menu_x], edx
.opm_xok:
    ; Clamp Y above taskbar
    mov [menu_y], ebx
    mov edx, ebx
    add edx, [menu_h]
    mov ecx, [screen_h]
    sub ecx, TASKBAR_H
    cmp edx, ecx
    jle .opm_yok
    sub ebx, [menu_h]
    cmp ebx, 2
    jge .opm_sety
    mov ebx, 2
.opm_sety:
    mov [menu_y], ebx
.opm_yok:
    mov byte [gui_full_dirty], 1
    popad
    ret

; Returns ESI=table_ptr, ECX=width for menu ID in EDI
menu_get_table:
    cmp edi, MENU_START
    jne .mg1
    mov esi, menu_start_items
    mov ecx, 224
    ret
.mg1:
    cmp edi, MENU_FILE
    jne .mg2
    mov esi, menu_file_items
    mov ecx, 184
    ret
.mg2:
    cmp edi, MENU_VIEW
    jne .mg3
    mov esi, menu_view_items
    mov ecx, 196
    ret
.mg3:
    cmp edi, MENU_WINDOW
    jne .mg4
    mov esi, menu_win_items
    mov ecx, 196
    ret
.mg4:
    cmp edi, MENU_HELP
    jne .mg5
    mov esi, menu_help_items
    mov ecx, 176
    ret
.mg5:
    cmp edi, MENU_SYS
    je .mg_ctx
    cmp edi, MENU_TASK_CTX
    je .mg_ctx
    cmp edi, MENU_EDIT_CTX
    je .mg_edit
    mov esi, menu_desk_items
    mov ecx, 188
    ret
.mg_ctx:
    mov esi, menu_sys_items
    mov ecx, 136
    ret
.mg_edit:
    mov esi, menu_edit_items
    mov ecx, 156
    ret

; Returns EAX = pixel height for NULL-terminated menu item array ESI
menu_measure_height:
    push ebx
    push esi
    mov eax, 6                          ; top+bottom padding
.mm_l:
    mov ebx, [esi + 0]
    test ebx, ebx
    jz .mm_d
    cmp dword [esi + 4], -2             ; separator
    jne .mm_norm
    add eax, MENU_SEP_H
    jmp .mm_nx
.mm_norm:
    add eax, MENU_ITEM_H
.mm_nx:
    add esi, 12
    jmp .mm_l
.mm_d:
    pop esi
    pop ebx
    ret

gui_draw_menus:
    pushad
    movzx edi, byte [active_menu]
    cmp edi, MENU_NONE
    je .gdm_done

    ; Drop shadow
    cmp byte [opt_shadows], 1
    jne .gdm_box
    mov eax, [menu_x]
    mov ebx, [menu_y]
    mov ecx, [menu_w]
    mov edx, [menu_h]
    call gfx_draw_window_shadow

.gdm_box:
    mov eax, [menu_x]
    mov ebx, [menu_y]
    mov ecx, [menu_w]
    mov edx, [menu_h]
    mov esi, [thm_menu_bg]
    call gfx_fill_rect
    xor edi, edi                        ; raised 2px Win95 bevel
    call gfx_bevel_95

    ; Left vertical gradient cyber sidebar for Start Menu!
    movzx edi, byte [active_menu]
    cmp edi, MENU_START
    jne .gdm_items
    mov eax, [menu_x]
    add eax, 2
    mov ebx, [menu_y]
    add ebx, 2
    mov ecx, START_SIDE_W
    mov edx, [menu_h]
    sub edx, 4
    mov esi, [thm_title_act]
    mov edi, [thm_title_act2]
    call gfx_vgradient_rect
    ; Right edge accent stripe
    add eax, START_SIDE_W
    mov esi, [thm_accent]
    call gfx_vline

    ; Stacked vertical letters "HACKOS" + bold "95"
    mov eax, [menu_x]
    add eax, 11
    mov ebx, [menu_y]
    add ebx, 14
    mov esi, str_side_hackos
.sd_l:
    mov cl, [esi]
    test cl, cl
    jz .sd_95
    push esi
    mov esi, [thm_title_fg]
    call gfx_draw_char
    pop esi
    add ebx, 18
    inc esi
    jmp .sd_l
.sd_95:
    mov eax, [menu_x]
    add eax, 7
    mov ebx, [menu_y]
    add ebx, [menu_h]
    sub ebx, 24
    mov esi, str_side_95
    mov edi, [thm_accent]
    call gfx_draw_string_bold

.gdm_items:
    movzx edi, byte [active_menu]
    call menu_get_table                 ; ESI = items
    mov eax, [menu_x]
    add eax, 3
    mov ecx, [menu_w]
    sub ecx, 6
    cmp byte [active_menu], MENU_START
    jne .gi_go
    add eax, START_SIDE_W + 2
    sub ecx, START_SIDE_W + 2
.gi_go:
    mov ebx, [menu_y]
    add ebx, 3
    mov edx, [menu_hover_idx]
    call menu_draw_item_list

    ; Cascading Start submenu?
    cmp byte [active_menu], MENU_START
    jne .gdm_done
    cmp byte [active_submenu], SUB_NONE
    je .gdm_done
    call gui_draw_submenu
.gdm_done:
    popad
    ret

gui_draw_submenu:
    pushad
    call menu_get_sub_rect              ; EAX=sx, EBX=sy, ECX=sw, EDX=sh, ESI=items
    mov [sub_x], eax
    mov [sub_y], ebx
    mov [sub_w], ecx
    mov [sub_h], edx
    push esi
    cmp byte [opt_shadows], 1
    jne .sb_box
    call gfx_draw_window_shadow
.sb_box:
    mov esi, [thm_menu_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    pop esi
    add eax, 3
    add ebx, 3
    sub ecx, 6
    mov edx, [sub_hover_idx]
    call menu_draw_item_list
    popad
    ret

menu_get_sub_rect:
    mov esi, menu_prog_items
    mov ecx, 192
    mov ebx, [menu_y]
    add ebx, 3
    cmp byte [active_submenu], SUB_PACKAGES
    jne .msr_chk_set
    mov esi, PKM_ITEMS
    mov ecx, 200
    mov ebx, [menu_y]
    add ebx, 3 + MENU_ITEM_H
    jmp .msr_m
.msr_chk_set:
    cmp byte [active_submenu], SUB_SETTINGS
    jne .msr_m
    mov esi, menu_set_items
    mov ecx, 200
    mov ebx, [menu_y]
    add ebx, 3 + 6 * MENU_ITEM_H + MENU_SEP_H
.msr_m:
    call menu_measure_height            ; EAX = h
    mov edx, eax
    mov eax, [menu_x]
    add eax, [menu_w]
    sub eax, 2
    ; Clamp bottom above taskbar
    push eax
    mov eax, ebx
    add eax, edx
    push ecx
    mov ecx, [screen_h]
    sub ecx, TASKBAR_H
    cmp eax, ecx
    pop ecx
    jle .msr_ok
    mov ebx, [screen_h]
    sub ebx, TASKBAR_H
    sub ebx, edx
.msr_ok:
    pop eax
    ret

; Draws menu item list ESI at (EAX=x, EBX=y, ECX=w), hovered index EDX
menu_draw_item_list:
    pushad
    mov [ml_x], eax
    mov [ml_w], ecx
    mov [ml_hov], edx
    xor ebp, ebp                        ; item index
.mil_l:
    mov edi, [esi + 0]
    test edi, edi
    jz .mil_done
    mov eax, [esi + 4]                  ; icon_id
    cmp eax, -2
    jne .mil_item
    ; Separator
    mov eax, [ml_x]
    add eax, 4
    add ebx, 3
    mov ecx, [ml_w]
    sub ecx, 8
    push esi
    mov esi, [thm_bevel_lo]
    call gfx_hline
    inc ebx
    mov esi, [thm_bevel_hi]
    call gfx_hline
    pop esi
    add ebx, MENU_SEP_H - 4
    inc ebp
    add esi, 12
    jmp .mil_l

.mil_item:
    mov [ml_cur_y], ebx
    mov edi, [thm_menu_fg]
    cmp ebp, [ml_hov]
    jne .mil_ico
    push esi
    mov eax, [ml_x]
    mov ecx, [ml_w]
    mov edx, MENU_ITEM_H
    mov esi, [thm_menu_hl_bg]
    call gfx_fill_rect
    pop esi
    mov edi, [thm_menu_hl_fg]

.mil_ico:
    push esi
    push edi
    mov ecx, [esi + 4]
    cmp ecx, 0
    jl .mil_noico
    mov eax, [ml_x]
    add eax, 5
    mov ebx, [ml_cur_y]
    add ebx, 4
    call draw_mini_icon
.mil_noico:
    pop edi
    pop esi

    ; Label text
    push esi
    mov eax, [ml_x]
    add eax, 26
    mov ebx, [ml_cur_y]
    add ebx, 3
    mov esi, [esi + 0]
    call gfx_draw_string
    pop esi

    ; Submenu arrow '>' for ACT_SUB_PROGRAMS / ACT_SUB_PACKAGES / ACT_SUB_SETTINGS
    mov eax, [esi + 8]
    cmp eax, ACT_SUB_PROGRAMS
    je .mil_arr
    cmp eax, ACT_SUB_PACKAGES
    je .mil_arr
    cmp eax, ACT_SUB_SETTINGS
    jne .mil_nx
.mil_arr:
    mov eax, [ml_x]
    add eax, [ml_w]
    sub eax, 14
    mov ebx, [ml_cur_y]
    add ebx, 3
    mov cl, '>'
    push esi
    mov esi, edi
    call gfx_draw_char
    pop esi

.mil_nx:
    mov ebx, [ml_cur_y]
    add ebx, MENU_ITEM_H
    inc ebp
    add esi, 12
    jmp .mil_l

.mil_done:
    popad
    ret

; Hit-test item list ESI at (EAX=mx, EBX=my) inside rect (sh_x, sh_y, sh_w) -> ECX=idx (-1 if none), EAX=action_id
menu_hit_list:
    push ebx
    push edx
    push ebp
    push esi
    mov edx, ebx                        ; my
    mov ebx, [sh_y]
    add ebx, 3
    xor ebp, ebp
.mhl_l:
    cmp dword [esi + 0], 0
    je .mhl_none
    cmp dword [esi + 4], -2
    jne .mhl_it
    add ebx, MENU_SEP_H
    inc ebp
    add esi, 12
    jmp .mhl_l
.mhl_it:
    cmp edx, ebx
    jl .mhl_nx
    add ebx, MENU_ITEM_H
    cmp edx, ebx
    jge .mhl_nx2
    mov ecx, ebp
    mov eax, [esi + 8]
    pop esi
    pop ebp
    pop edx
    pop ebx
    ret
.mhl_nx:
    add ebx, MENU_ITEM_H
.mhl_nx2:
    inc ebp
    add esi, 12
    jmp .mhl_l
.mhl_none:
    mov ecx, -1
    xor eax, eax
    pop esi
    pop ebp
    pop edx
    pop ebx
    ret

; Update hover state for open menus / Quick Launch (sets gui_full_dirty only on change!)
gui_update_hover:
    pushad
    mov eax, [mouse_x]
    mov ebx, [mouse_y]

    ; 1. Quick launch hover when over taskbar
    mov edx, -1
    mov ecx, [screen_h]
    sub ecx, TASKBAR_H
    cmp ebx, ecx
    jl .uh_ql_set
    cmp eax, 92
    jl .uh_ql_set
    cmp eax, 188
    jge .uh_ql_set
    push eax
    sub eax, 92
    push edx
    xor edx, edx
    mov ecx, 24
    div ecx
    mov ecx, eax
    pop edx
    pop eax
    mov edx, ecx
.uh_ql_set:
    cmp edx, [tb_ql_hover]
    je .uh_menu
    mov [tb_ql_hover], edx
    mov byte [gui_full_dirty], 1

.uh_menu:
    cmp byte [active_menu], MENU_NONE
    je .uh_done

    ; Submenu hover check first
    cmp byte [active_menu], MENU_START
    jne .uh_main
    cmp byte [active_submenu], SUB_NONE
    je .uh_main
    push eax
    push ebx
    call menu_get_sub_rect              ; EAX=sx, EBX=sy, ECX=sw, EDX=sh, ESI=items
    mov [sh_x], eax
    mov [sh_y], ebx
    mov [sh_w], ecx
    mov [sh_h], edx
    pop ebx
    pop eax
    cmp eax, [sh_x]
    jl .uh_main
    mov ecx, [sh_x]
    add ecx, [sh_w]
    cmp eax, ecx
    jge .uh_main
    cmp ebx, [sh_y]
    jl .uh_main
    mov ecx, [sh_y]
    add ecx, [sh_h]
    cmp ebx, ecx
    jge .uh_main
    call menu_hit_list                  ; ECX=idx
    cmp ecx, [sub_hover_idx]
    je .uh_done
    mov [sub_hover_idx], ecx
    mov byte [gui_full_dirty], 1
    jmp .uh_done

.uh_main:
    cmp eax, [menu_x]
    jl .uh_clear_m
    mov ecx, [menu_x]
    add ecx, [menu_w]
    cmp eax, ecx
    jge .uh_clear_m
    cmp ebx, [menu_y]
    jl .uh_clear_m
    mov ecx, [menu_y]
    add ecx, [menu_h]
    cmp ebx, ecx
    jge .uh_clear_m

    movzx edi, byte [active_menu]
    call menu_get_table
    mov ecx, [menu_y]
    mov [sh_y], ecx
    call menu_hit_list                  ; ECX=idx, EAX=action_id
    cmp ecx, [menu_hover_idx]
    je .uh_done
    mov [menu_hover_idx], ecx
    mov byte [gui_full_dirty], 1
    ; Auto-open Start submenus on hover
    cmp byte [active_menu], MENU_START
    jne .uh_done
    mov dword [sub_hover_idx], -1
    cmp eax, ACT_SUB_PROGRAMS
    jne .uh_spkg
    mov byte [active_submenu], SUB_PROGRAMS
    jmp .uh_done
.uh_spkg:
    cmp eax, ACT_SUB_PACKAGES
    jne .uh_s2
    mov byte [active_submenu], SUB_PACKAGES
    jmp .uh_done
.uh_s2:
    cmp eax, ACT_SUB_SETTINGS
    jne .uh_s0
    mov byte [active_submenu], SUB_SETTINGS
    jmp .uh_done
.uh_s0:
    mov byte [active_submenu], SUB_NONE
    jmp .uh_done

.uh_clear_m:
    cmp dword [menu_hover_idx], -1
    je .uh_done
    mov dword [menu_hover_idx], -1
    mov byte [gui_full_dirty], 1
.uh_done:
    popad
    ret

; Handle click when active_menu != MENU_NONE (EAX=mx, EBX=my) -> CF=1 if consumed
gui_handle_menu_click:
    pushad
    ; 1. Clicking submenu?
    cmp byte [active_menu], MENU_START
    jne .hmc_main
    cmp byte [active_submenu], SUB_NONE
    je .hmc_main
    push eax
    push ebx
    call menu_get_sub_rect
    mov [sh_x], eax
    mov [sh_y], ebx
    mov [sh_w], ecx
    mov [sh_h], edx
    pop ebx
    pop eax
    cmp eax, [sh_x]
    jl .hmc_main
    mov ecx, [sh_x]
    add ecx, [sh_w]
    cmp eax, ecx
    jge .hmc_main
    cmp ebx, [sh_y]
    jl .hmc_main
    mov ecx, [sh_y]
    add ecx, [sh_h]
    cmp ebx, ecx
    jge .hmc_main
    call menu_hit_list                  ; EAX=action_id
    test eax, eax
    jz .hmc_consumed
    call gui_close_menus
    call gui_exec_menu_action
    jmp .hmc_consumed

.hmc_main:
    cmp eax, [menu_x]
    jl .hmc_outside
    mov ecx, [menu_x]
    add ecx, [menu_w]
    cmp eax, ecx
    jge .hmc_outside
    cmp ebx, [menu_y]
    jl .hmc_outside
    mov ecx, [menu_y]
    add ecx, [menu_h]
    cmp ebx, ecx
    jge .hmc_outside
    movzx edi, byte [active_menu]
    call menu_get_table
    mov ecx, [menu_y]
    mov [sh_y], ecx
    call menu_hit_list                  ; EAX=action_id
    cmp eax, ACT_SUB_PROGRAMS
    jne .hmc_spkg
    mov byte [active_submenu], SUB_PROGRAMS
    mov byte [gui_full_dirty], 1
    jmp .hmc_consumed
.hmc_spkg:
    cmp eax, ACT_SUB_PACKAGES
    jne .hmc_s2
    mov byte [active_submenu], SUB_PACKAGES
    mov byte [gui_full_dirty], 1
    jmp .hmc_consumed
.hmc_s2:
    cmp eax, ACT_SUB_SETTINGS
    jne .hmc_go
    mov byte [active_submenu], SUB_SETTINGS
    mov byte [gui_full_dirty], 1
    jmp .hmc_consumed
.hmc_go:
    test eax, eax
    jz .hmc_consumed
    call gui_close_menus
    call gui_exec_menu_action
    jmp .hmc_consumed

.hmc_outside:
    ; Dismiss menu! If user clicked [Start] while MENU_START was open, swallow click so it won't reopen!
    movzx edx, byte [active_menu]
    call gui_close_menus
    cmp dl, MENU_START
    jne .hmc_not_swallow
    mov ecx, [screen_h]
    sub ecx, TASKBAR_H
    cmp ebx, ecx
    jl .hmc_not_swallow
    cmp eax, 82
    jg .hmc_not_swallow
    jmp .hmc_consumed
.hmc_not_swallow:
    popad
    clc
    ret
.hmc_consumed:
    popad
    stc
    ret

; Execute action ID in EAX
gui_exec_menu_action:
    pushad
    cmp eax, ACT_OPEN_PROGMGR
    je .a_pm
    cmp eax, ACT_OPEN_CAL
    je .a_cal
    cmp eax, ACT_OPEN_DIAG
    je .a_diag
    cmp eax, ACT_OPEN_NOTE
    je .a_note
    cmp eax, ACT_OPEN_PAINT
    je .a_paint
    cmp eax, ACT_OPEN_TERM
    je .a_term
    cmp eax, ACT_OPEN_WEB
    je .a_web
    cmp eax, ACT_OPEN_FILES
    je .a_files
    cmp eax, ACT_OPEN_GEMINI
    je .a_gem
    cmp eax, ACT_OPEN_GH
    je .a_gh
    cmp eax, ACT_OPEN_WIFI
    je .a_wifi
    cmp eax, ACT_OPEN_PEN
    je .a_pen
    cmp eax, ACT_OPEN_PERF
    je .a_perf
    cmp eax, ACT_OPEN_MEDIA
    je .a_media
    cmp eax, ACT_OPEN_DOOM
    je .a_doom
    cmp eax, ACT_OPEN_BUTTONS
    je .a_buttons
    cmp eax, ACT_OPEN_DISKS
    je .a_disks
    cmp eax, ACT_CALIBRATE
    je .a_calib
    cmp eax, ACT_DLG_DISPLAY
    je .a_disp
    cmp eax, ACT_DLG_RUN
    je .a_run
    cmp eax, ACT_DLG_ABOUT
    je .a_about
    cmp eax, ACT_DLG_SHUTDOWN
    je .a_shut
    cmp eax, ACT_SAVE_ALL
    je .a_save
    cmp eax, ACT_CLOSE_ACT
    je .a_close_act
    cmp eax, ACT_THEME_CYBER
    je .a_th0
    cmp eax, ACT_THEME_CLASSIC
    je .a_th1
    cmp eax, ACT_THEME_SYNTH
    je .a_th2
    cmp eax, ACT_THEME_NEO
    je .a_th3
    cmp eax, ACT_THEME_NEXT
    je .a_thn
    cmp eax, ACT_CASCADE
    je .a_casc
    cmp eax, ACT_TILE
    je .a_tile
    cmp eax, ACT_MIN_ALL
    je .a_mina
    cmp eax, ACT_MAX_TOGGLE
    je .a_maxt
    cmp eax, ACT_ALT_TAB
    je .a_atab
    cmp eax, ACT_CTX_RESTORE
    je .a_crest
    cmp eax, ACT_CTX_MIN
    je .a_cmin
    cmp eax, ACT_CTX_MAX
    je .a_cmax
    cmp eax, ACT_CTX_CLOSE
    je .a_ccls
    cmp eax, ACT_EDIT_CUT
    je .a_ecut
    cmp eax, ACT_EDIT_COPY
    je .a_ecopy
    cmp eax, ACT_EDIT_PASTE
    je .a_epaste
    cmp eax, ACT_EDIT_SELALL
    je .a_esel
    cmp eax, ACT_EDIT_CLEAR
    je .a_eclr
    cmp eax, ACT_OPEN_PKG_BASE
    jb .a_done
    cmp eax, ACT_OPEN_PKG_BASE + 32
    jae .a_done
    sub eax, ACT_OPEN_PKG_BASE
    call pkg_launch_by_db_idx
    popad
    ret

.a_pm:    mov edi, WIN_PROGMGR
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_cal:   mov edi, WIN_CALENDAR
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_diag:  mov byte [diag_tab], 0
          mov edi, WIN_DIAG
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_note:  mov edi, WIN_NOTEPAD
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_paint: mov edi, WIN_PAINT
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_term:  mov edi, WIN_TERM
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_web:   mov edi, WIN_WEB
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_files: mov edi, WIN_FILES
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_gem:   mov edi, WIN_GEMINI
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_gh:    call gh_open_window
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_wifi:  mov byte [diag_tab], 2
          mov edi, WIN_DIAG
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_pen:   mov byte [diag_tab], 1
          mov edi, WIN_DIAG
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_perf:  mov edi, WIN_PERFMON
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_media: mov edi, WIN_MEDIA
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_doom:  mov edi, WIN_DOOM
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_buttons:
          mov byte [diag_tab], 4
          mov edi, WIN_DIAG
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_disks:
          mov byte [diag_tab], 5
          mov edi, WIN_DIAG
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_ecut:  mov byte [kbd_last_mods], 0
          mov al, 0x18                  ; Ctrl+X
          call gui_handle_key
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_ecopy: mov byte [kbd_last_mods], 0
          mov al, 0x03                  ; Ctrl+C
          call gui_handle_key
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_epaste: mov byte [kbd_last_mods], 0
          mov al, 0x16                 ; Ctrl+V
          call gui_handle_key
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_esel:  mov al, 0x01                  ; Ctrl+A
          call gui_handle_key
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_eclr:  call gui_clear_active_input
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_calib: call wacom_start_calibrate
          popad
          ret
.a_disp:  call gui_open_display_dialog
          popad
          ret
.a_run:   call gui_open_run_dialog
          popad
          ret
.a_about: mov byte [active_modal], DLG_ABOUT
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_shut:  mov byte [active_modal], DLG_SHUTDOWN
          mov byte [shut_radio_idx], 0
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_save:  call fs_save_all_state
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_close_act:
          call gui_close_active_win
          popad
          ret
.a_th0:   mov byte [theme_id], 0
          cmp byte [desktop_wp_id], 3
          jne .th_ap
          mov byte [desktop_wp_id], 0
          jmp .th_ap
.a_th1:   mov byte [theme_id], 1
          mov byte [desktop_wp_id], 3
          jmp .th_ap
.a_th2:   mov byte [theme_id], 2
          cmp byte [desktop_wp_id], 3
          jne .th_ap
          mov byte [desktop_wp_id], 0
          jmp .th_ap
.a_th3:   mov byte [theme_id], 3
          cmp byte [desktop_wp_id], 3
          jne .th_ap
          mov byte [desktop_wp_id], 0
.th_ap:   call gui_apply_theme
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_thn:   call gui_next_theme
          popad
          ret
.a_casc:  call gui_cascade_windows
          popad
          ret
.a_tile:  call gui_tile_windows
          popad
          ret
.a_mina:  call gui_minimize_all
          popad
          ret
.a_maxt:  movzx edx, byte [z_order + WIN_COUNT - 1]
          imul esi, edx, WIN_STRUCT_SZ
          add esi, win_table
          cmp byte [esi + WF_STATE], 1
          jne .a_done
          call win_toggle_maximize
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_atab:  call gui_alt_tab
          popad
          ret
.a_crest: movzx edi, byte [ctx_target_win]
          call win_restore_and_focus
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_cmin:  movzx edx, byte [ctx_target_win]
          imul esi, edx, WIN_STRUCT_SZ
          add esi, win_table
          mov byte [esi + WF_STATE], 2
          call gui_promote_next_open
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_cmax:  movzx edx, byte [ctx_target_win]
          mov edi, edx
          call win_restore_and_focus
          imul esi, edx, WIN_STRUCT_SZ
          add esi, win_table
          call win_toggle_maximize
          mov byte [gui_full_dirty], 1
          popad
          ret
.a_ccls:  movzx edx, byte [ctx_target_win]
          call gui_close_window
.a_done:  popad
          ret

gui_next_theme:
    pushad
    inc byte [theme_id]
    cmp byte [theme_id], 3
    jbe .nt_wp
    mov byte [theme_id], 0
.nt_wp:
    cmp byte [theme_id], 1
    jne .nt_cyb
    mov byte [desktop_wp_id], 3         ; Classic 95 -> classic solid teal
    jmp .nt_go
.nt_cyb:
    cmp byte [desktop_wp_id], 3
    jne .nt_go
    mov byte [desktop_wp_id], 0         ; Cyber/Synth -> Cyber Horizon
.nt_go:
    call gui_apply_theme
    mov byte [gui_full_dirty], 1
    popad
    ret

; ============================================================================
; 5. Window Management Helpers
; ============================================================================
gui_promote_next_open:
    pushad
    mov ecx, WIN_COUNT - 1
.po_l:
    movzx eax, byte [z_order + ecx]
    imul esi, eax, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    je .po_found
    dec ecx
    jns .po_l
    popad
    ret
.po_found:
    call win_bring_to_front
    popad
    ret

gui_close_active_win:
    pushad
    cmp byte [active_modal], DLG_NONE
    je .ca_menu
    cmp byte [active_modal], DLG_DISPLAY
    jne .ca_m_clr
    call dlg_display_cancel
    popad
    ret
.ca_m_clr:
    mov byte [active_modal], DLG_NONE
    mov byte [gui_full_dirty], 1
    popad
    ret
.ca_menu:
    cmp byte [active_menu], MENU_NONE
    je .ca_win
    call gui_close_menus
    popad
    ret
.ca_win:
    movzx edx, byte [z_order + WIN_COUNT - 1]
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .ca_done
    call gui_close_window
.ca_done:
    popad
    ret

gui_minimize_all:
    pushad
    xor ecx, ecx
.ma_l:
    cmp ecx, WIN_COUNT
    jae .ma_done
    imul esi, ecx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .ma_nx
    mov byte [esi + WF_STATE], 2
.ma_nx:
    inc ecx
    jmp .ma_l
.ma_done:
    mov byte [gui_full_dirty], 1
    popad
    ret

gui_toggle_show_desktop:
    pushad
    ; Count currently open windows
    xor ecx, ecx
    xor eax, eax
    xor ebx, ebx                        ; new mask
.sd_cnt:
    cmp ecx, WIN_COUNT
    jae .sd_act
    imul esi, ecx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .sd_cnx
    inc eax
    bts ebx, ecx
.sd_cnx:
    inc ecx
    jmp .sd_cnt
.sd_act:
    test eax, eax
    jz .sd_restore
    ; Save mask and minimize all
    mov [show_desk_mask], ebx
    call gui_minimize_all
    popad
    ret
.sd_restore:
    mov ebx, [show_desk_mask]
    xor ecx, ecx
.sd_rl:
    cmp ecx, WIN_COUNT
    jae .sd_done
    bt ebx, ecx
    jnc .sd_rnx
    imul esi, ecx, WIN_STRUCT_SZ
    add esi, win_table
    mov byte [esi + WF_STATE], 1
.sd_rnx:
    inc ecx
    jmp .sd_rl
.sd_done:
    mov byte [gui_full_dirty], 1
    popad
    ret

gui_cascade_windows:
    pushad
    mov eax, 196
    mov ebx, 16
    xor ecx, ecx
.cw_l:
    cmp ecx, WIN_COUNT
    jae .cw_done
    movzx edx, byte [z_order + ecx]
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .cw_nx
    mov byte [esi + WF_MAXED], 0
    mov [esi + WF_X], eax
    mov [esi + WF_Y], ebx
    ; Clamp cascaded window inside desktop bounds
    mov edi, [screen_w]
    sub edi, [esi + WF_W]
    cmp edi, 0
    jge .cw_xm
    xor edi, edi
.cw_xm:
    cmp eax, edi
    jle .cw_y
    mov [esi + WF_X], edi
.cw_y:
    mov edi, [screen_h]
    sub edi, TASKBAR_H
    sub edi, [esi + WF_H]
    cmp edi, 0
    jge .cw_ym
    xor edi, edi
.cw_ym:
    cmp ebx, edi
    jle .cw_st
    mov [esi + WF_Y], edi
.cw_st:
    add eax, 28
    add ebx, 28
    mov edi, [screen_h]
    sub edi, TASKBAR_H + 140
    cmp ebx, edi
    jl .cw_nx
    mov eax, 196
    mov ebx, 16
.cw_nx:
    inc ecx
    jmp .cw_l
.cw_done:
    mov byte [gui_full_dirty], 1
    popad
    ret

gui_tile_windows:
    pushad
    ; Count open windows
    xor ecx, ecx
    xor ebp, ebp
.tw_cnt:
    cmp ecx, WIN_COUNT
    jae .tw_go
    imul esi, ecx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .tw_cnx
    inc ebp
.tw_cnx:
    inc ecx
    jmp .tw_cnt
.tw_go:
    test ebp, ebp
    jz .tw_done
    ; Usable area: x=196..screen_w-8 (or 8 if >2 windows), y=8..screen_h-TASKBAR_H-8
    mov eax, 196
    cmp ebp, 2
    jbe .tw_xok
    mov eax, 8
.tw_xok:
    mov [sh_x], eax
    mov ebx, [screen_w]
    sub ebx, 8
    sub ebx, eax                        ; total_w
    mov eax, ebx
    xor edx, edx
    div ebp                             ; tile_w
    mov [sh_w], eax
    mov edx, [screen_h]
    sub edx, TASKBAR_H + 16             ; tile_h
    mov [sh_h], edx

    xor ecx, ecx
    mov edi, [sh_x]
.tw_set:
    cmp ecx, WIN_COUNT
    jae .tw_done
    imul esi, ecx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .tw_snx
    mov byte [esi + WF_MAXED], 0
    mov [esi + WF_X], edi
    mov dword [esi + WF_Y], 8
    mov eax, [sh_w]
    sub eax, 4
    push edi
    imul edi, ecx, AD_SZ
    cmp eax, [app_descs + edi + AD_MIN_W]
    jge .tw_wok
    mov eax, [app_descs + edi + AD_MIN_W]
.tw_wok:
    mov [esi + WF_W], eax
    mov eax, [sh_h]
    cmp eax, [app_descs + edi + AD_MIN_H]
    jge .tw_hok
    mov eax, [app_descs + edi + AD_MIN_H]
.tw_hok:
    pop edi
    mov [esi + WF_H], eax
    add edi, [sh_w]
.tw_snx:
    inc ecx
    jmp .tw_set
.tw_done:
    mov byte [gui_full_dirty], 1
    popad
    ret

; ============================================================================
; 6. Modal Dialogs (Display Properties, Run..., About, Shut Down)
; ============================================================================
gui_open_display_dialog:
    pushad
    call gui_close_menus
    mov al, [theme_id]
    mov [dlg_orig_theme], al
    mov al, [desktop_wp_id]
    mov [dlg_orig_wp], al
    mov al, [opt_shadows]
    mov [dlg_orig_shad], al
    mov al, [opt_scanlines]
    mov [dlg_orig_scan], al
    mov byte [active_modal], DLG_DISPLAY
    mov byte [gui_full_dirty], 1
    popad
    ret

gui_open_run_dialog:
    pushad
    call gui_close_menus
    mov byte [run_in_buf], 0
    mov dword [run_in_len], 0
    mov byte [active_modal], DLG_RUN
    mov byte [gui_full_dirty], 1
    popad
    ret

gui_draw_modal:
    pushad
    movzx eax, byte [active_modal]
    cmp al, DLG_NONE
    je .gdm_exit
    cmp al, DLG_DISPLAY
    je gui_dlg_display
    cmp al, DLG_RUN
    je gui_dlg_run
    cmp al, DLG_ABOUT
    je gui_dlg_about
    cmp al, DLG_SHUTDOWN
    je gui_dlg_shut
    cmp al, DLG_OPEN_WITH
    je gui_dlg_open_with
.gdm_exit:
    popad
    ret

; Helper: draw centered Win95 modal frame (ECX=w, EDX=h, ESI=title) -> sets dlg_x, dlg_y, dlg_w, dlg_h
dlg_draw_frame:
    pushad
    mov eax, [screen_w]
    sub eax, ecx
    shr eax, 1
    mov ebx, [screen_h]
    sub ebx, TASKBAR_H
    sub ebx, edx
    shr ebx, 1
    mov [dlg_x], eax
    mov [dlg_y], ebx
    mov [dlg_w], ecx
    mov [dlg_h], edx

    ; Shadow
    cmp byte [opt_shadows], 1
    jne .df_bg
    call gfx_draw_window_shadow
.df_bg:
    push esi
    mov esi, [thm_frame]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    cmp byte [theme_id], 1
    je .df_tb
    mov esi, [thm_accent]
    cmp byte [theme_id], 3
    jne .df_ol
    mov esi, 0x002D4B68
.df_ol:
    call gfx_rect_outline
.df_tb:
    ; Gradient titlebar
    add eax, 4
    add ebx, 4
    sub ecx, 8
    mov edx, 22
    mov esi, [thm_title_act]
    mov edi, [thm_title_act2]
    call gfx_hgradient_rect
    cmp byte [theme_id], 3
    jne .df_t_txt
    push ebx
    sub ebx, 4
    mov esi, [thm_accent]
    call gfx_hline
    inc ebx
    call gfx_hline
    pop ebx
.df_t_txt:
    pop esi
    add eax, 8
    add ebx, 3
    mov edi, [thm_title_fg]
    call gfx_draw_string_bold
    ; Close [X] button
    mov eax, [dlg_x]
    add eax, [dlg_w]
    sub eax, 24
    mov ebx, [dlg_y]
    add ebx, 7
    mov ecx, 18
    mov edx, 16
    cmp byte [theme_id], 3
    je .df_cb_neo
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    mov esi, [thm_btn_fg]
    jmp .df_cb_x
.df_cb_neo:
    mov esi, [thm_accent2]
.df_cb_x:
    add eax, 5
    add ebx, 4
    push eax
    push ebx
    mov ecx, eax
    add ecx, 7
    mov edx, ebx
    add edx, 7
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
    popad
    ret

; Helper: draw dialog button at (dlg_x+EAX, dlg_y+EBX, w=ECX, h=24, ESI=label, EDI=selected(0/1))
dlg_draw_btn:
    pushad
    add eax, [dlg_x]
    add ebx, [dlg_y]
    mov edx, 24
    push esi
    push edi
    mov esi, [thm_btn_bg]
    cmp edi, 1
    jne .db_f
    mov esi, [thm_menu_hl_bg]
.db_f:
    call gfx_fill_rect
    xor edi, edi
    cmp dword [esp], 1
    jne .db_bv
    mov edi, 1
.db_bv:
    call gfx_bevel_95
    pop edi
    pop esi
    add eax, 10
    add ebx, 4
    push edi
    mov edi, [thm_btn_fg]
    cmp dword [esp], 1
    jne .db_t
    mov edi, [thm_menu_hl_fg]
.db_t:
    call gfx_draw_string
    pop edi
    popad
    ret

; --- Modal 1: Display Properties ---
gui_dlg_display:
    mov ecx, 440
    mov edx, 384
    mov esi, str_dlg_disp_t
    call dlg_draw_frame

    ; Mini CRT Monitor Preview centered near top
    mov eax, [dlg_x]
    add eax, 140
    mov ebx, [dlg_y]
    add ebx, 38
    mov ecx, 160
    mov edx, 110
    mov esi, 0x00263A4E
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    ; Preview screen inside monitor
    add eax, 8
    add ebx, 8
    mov ecx, 144
    mov edx, 86
    mov esi, [thm_desktop]
    call gfx_fill_rect
    cmp byte [desktop_wp_id], 3
    je .dp_mini_win
    ; Horizon gradient preview
    push edx
    mov edx, 52
    mov esi, [thm_hor_sky1]
    mov edi, [thm_hor_sky2]
    call gfx_vgradient_rect
    add ebx, 52
    mov edx, 34
    mov esi, [thm_hor_floor1]
    mov edi, [thm_hor_floor2]
    call gfx_vgradient_rect
    mov esi, [thm_accent]
    call gfx_hline
    sub ebx, 52
    pop edx
.dp_mini_win:
    ; Mini window inside preview
    add eax, 24
    add ebx, 16
    mov ecx, 96
    mov edx, 52
    mov esi, [thm_frame]
    call gfx_fill_rect
    mov esi, [thm_bevel_hi]
    call gfx_rect_outline
    add eax, 2
    add ebx, 2
    mov ecx, 92
    mov edx, 10
    mov esi, [thm_title_act]
    mov edi, [thm_title_act2]
    call gfx_hgradient_rect
    ; Mini taskbar inside preview
    mov eax, [dlg_x]
    add eax, 148
    mov ebx, [dlg_y]
    add ebx, 124
    mov ecx, 144
    mov edx, 10
    mov esi, [thm_frame]
    call gfx_fill_rect
    ; Monitor stand
    mov eax, [dlg_x]
    add eax, 190
    mov ebx, [dlg_y]
    add ebx, 148
    mov ecx, 60
    mov edx, 10
    mov esi, 0x00263A4E
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95

    ; Scheme label + 4 buttons (Neo-Cyber, Cyber 95, Classic 95, Neon Synth)
    mov eax, [dlg_x]
    add eax, 20
    mov ebx, [dlg_y]
    add ebx, 174
    mov esi, str_dp_scheme
    mov edi, [thm_btn_fg]
    call gfx_draw_string_bold

    mov eax, 20
    mov ebx, 198
    mov ecx, 94
    mov esi, str_dp_s3
    xor edi, edi
    cmp byte [theme_id], 3
    jne .ds3
    mov edi, 1
.ds3:
    call dlg_draw_btn

    mov eax, 122
    mov ebx, 198
    mov ecx, 94
    mov esi, str_dp_s0
    xor edi, edi
    cmp byte [theme_id], 0
    jne .ds0
    mov edi, 1
.ds0:
    call dlg_draw_btn

    mov eax, 224
    mov ebx, 198
    mov ecx, 94
    mov esi, str_dp_s1
    xor edi, edi
    cmp byte [theme_id], 1
    jne .ds1
    mov edi, 1
.ds1:
    call dlg_draw_btn

    mov eax, 326
    mov ebx, 198
    mov ecx, 94
    mov esi, str_dp_s2
    xor edi, edi
    cmp byte [theme_id], 2
    jne .ds2
    mov edi, 1
.ds2:
    call dlg_draw_btn

    ; Wallpaper label + 4 buttons
    mov eax, [dlg_x]
    add eax, 20
    mov ebx, [dlg_y]
    add ebx, 236
    mov esi, str_dp_wp
    mov edi, [thm_btn_fg]
    call gfx_draw_string_bold

    mov eax, 20
    mov ebx, 258
    mov ecx, 92
    mov esi, str_dp_w0
    xor edi, edi
    cmp byte [desktop_wp_id], 0
    jne .dw0
    mov edi, 1
.dw0:
    call dlg_draw_btn

    mov eax, 120
    mov ebx, 258
    mov ecx, 92
    mov esi, str_dp_w1
    xor edi, edi
    cmp byte [desktop_wp_id], 1
    jne .dw1
    mov edi, 1
.dw1:
    call dlg_draw_btn

    mov eax, 220
    mov ebx, 258
    mov ecx, 92
    mov esi, str_dp_w2
    xor edi, edi
    cmp byte [desktop_wp_id], 2
    jne .dw2
    mov edi, 1
.dw2:
    call dlg_draw_btn

    mov eax, 320
    mov ebx, 258
    mov ecx, 96
    mov esi, str_dp_w3
    xor edi, edi
    cmp byte [desktop_wp_id], 3
    jne .dw3
    mov edi, 1
.dw3:
    call dlg_draw_btn

    ; Checkboxes: Drop Shadows, CRT Scanlines
    mov eax, [dlg_x]
    add eax, 20
    mov ebx, [dlg_y]
    add ebx, 298
    mov esi, str_dp_chk_off
    cmp byte [opt_shadows], 1
    jne .dcs
    mov esi, str_dp_chk_on
.dcs:
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 32
    mov esi, str_dp_shad
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    mov eax, [dlg_x]
    add eax, 20
    mov ebx, [dlg_y]
    add ebx, 320
    mov esi, str_dp_chk_off
    cmp byte [opt_scanlines], 1
    jne .dcsc
    mov esi, str_dp_chk_on
.dcsc:
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 32
    mov esi, str_dp_scan
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    ; Font toggle (right of checkboxes)
    mov eax, [dlg_x]
    add eax, 224
    mov ebx, [dlg_y]
    add ebx, 294
    mov esi, str_dp_font
    mov edi, [thm_btn_fg]
    call gfx_draw_string_bold

    mov eax, 224
    mov ebx, 314
    mov ecx, 92
    mov esi, str_dp_f1
    xor edi, edi
    cmp byte [ui_font_mode], 1
    jne .df1
    mov edi, 1
.df1:
    call dlg_draw_btn

    mov eax, 324
    mov ebx, 314
    mov ecx, 92
    mov esi, str_dp_f0
    xor edi, edi
    cmp byte [ui_font_mode], 0
    jne .df0
    mov edi, 1
.df0:
    call dlg_draw_btn

    ; [OK] [Apply] [Cancel]
    mov eax, 152
    mov ebx, 348
    mov ecx, 84
    mov esi, str_btn_ok
    xor edi, edi
    call dlg_draw_btn

    mov eax, 244
    mov ebx, 348
    mov ecx, 84
    mov esi, str_btn_apply
    xor edi, edi
    call dlg_draw_btn

    mov eax, 336
    mov ebx, 348
    mov ecx, 84
    mov esi, str_btn_cancel
    xor edi, edi
    call dlg_draw_btn
    popad
    ret

; --- Modal 2: Run Command ---
gui_dlg_run:
    mov ecx, 420
    mov edx, 178
    mov esi, str_dlg_run_t
    call dlg_draw_frame

    mov eax, [dlg_x]
    add eax, 18
    mov ebx, [dlg_y]
    add ebx, 46
    mov ecx, 12
    call draw_mini_icon
    add eax, 24
    sub ebx, 1
    mov esi, str_run_prompt
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    ; Sunken text input via unified ui_line_draw (auto tail-scroll + clip!)
    mov eax, [dlg_x]
    add eax, 18
    mov ebx, [dlg_y]
    add ebx, 78
    mov ecx, 384
    mov edx, 26
    mov esi, run_in_buf
    mov edi, UI_LD_FOCUSED | UI_LD_LIGHT
    call ui_line_draw

.dr_hint:
    mov eax, [dlg_x]
    add eax, 18
    mov ebx, [dlg_y]
    add ebx, 114
    mov esi, str_run_hint
    mov edi, [thm_accent]
    call gfx_draw_string

    mov eax, 232
    mov ebx, 140
    mov ecx, 84
    mov esi, str_btn_ok
    xor edi, edi
    call dlg_draw_btn
    mov eax, 322
    mov ebx, 140
    mov ecx, 84
    mov esi, str_btn_cancel
    xor edi, edi
    call dlg_draw_btn
    popad
    ret

; --- Modal 3: About HackOS 95 ---
gui_dlg_about:
    mov ecx, 444
    mov edx, 318
    mov esi, str_dlg_abt_t
    call dlg_draw_frame

    ; Banner
    mov eax, [dlg_x]
    add eax, 16
    mov ebx, [dlg_y]
    add ebx, 40
    mov ecx, 412
    mov edx, 48
    mov esi, [thm_title_act]
    mov edi, [thm_title_act2]
    call gfx_hgradient_rect
    add eax, 14
    add ebx, 16
    mov ecx, 10
    call draw_mini_icon
    add eax, 24
    sub ebx, 6
    mov esi, str_abt_hdr
    mov edi, [thm_title_fg]
    call gfx_draw_string_bold
    add ebx, 18
    mov esi, str_abt_sub
    mov edi, [thm_accent]
    call gfx_draw_string

    ; Live system stats
    mov eax, [dlg_x]
    add eax, 20
    mov ebx, [dlg_y]
    add ebx, 102
    mov esi, str_abt_cpu
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    add ebx, 18
    mov esi, cpu_brand_str
    mov edi, [thm_accent]
    call gfx_draw_string

    add ebx, 24
    mov esi, str_abt_vid
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    push eax
    add eax, 64
    push eax
    mov eax, [screen_w]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 40
    push eax
    mov eax, 120
    sub eax, 120
    pop eax
    add eax, 16
    push eax
    mov eax, [screen_h]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 48
    push eax
    mov eax, [fb_bpp]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    pop eax

    add ebx, 22
    mov esi, str_abt_net
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    add ebx, 20
    mov esi, str_abt_fs
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    add ebx, 20
    mov esi, str_abt_kern
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    add ebx, 22
    mov esi, str_abt_tls
    mov edi, 0x0040F090
    call gfx_draw_string

    mov eax, 180
    mov ebx, 278
    mov ecx, 84
    mov esi, str_btn_ok
    xor edi, edi
    call dlg_draw_btn
    popad
    ret

gui_open_with_dialog:
    pushad
    call gui_close_menus
    mov edi, ow_file_buf
    mov ecx, 31
    call sys_copy_bounded
    mov esi, ow_file_buf
    call assoc_extract_ext

    ; Build handler list: 5 built-ins + installed GUI hpkg packages
    mov dword [ow_hdl_cnt], 0
    mov edi, ow_names
    mov dword [edi + 0],  str_ow_h_notepad
    mov dword [edi + 4],  str_ow_h_browser
    mov dword [edi + 8],  str_ow_h_paint
    mov dword [edi + 12], str_ow_h_media
    mov dword [edi + 16], str_ow_h_hpkg
    mov edi, ow_labels
    mov dword [edi + 0],  str_ow_l0
    mov dword [edi + 4],  str_ow_l1
    mov dword [edi + 8],  str_ow_l2
    mov dword [edi + 12], str_ow_l3
    mov dword [edi + 16], str_ow_l4
    mov dword [ow_hdl_cnt], 5

    xor ecx, ecx
.pk_l:
    cmp ecx, PKG_DB_MAX
    jae .pk_done
    cmp dword [ow_hdl_cnt], 12
    jae .pk_done
    imul esi, ecx, PKG_DB_SZ
    add esi, PKG_DB_BUF
    cmp byte [esi + PDB_USED], 1
    jne .pk_nx
    test byte [esi + PDB_FLAGS], HPK_F_GUI
    jz .pk_nx
    mov edx, [ow_hdl_cnt]
    lea eax, [esi + PDB_NAME]
    mov [ow_names + edx*4], eax
    lea eax, [esi + PDB_TITLE]
    mov [ow_labels + edx*4], eax
    inc dword [ow_hdl_cnt]
.pk_nx:
    inc ecx
    jmp .pk_l
.pk_done:
    ; Pre-select current default association if any
    mov dword [ow_sel_idx], 0
    mov esi, ow_ext
    call assoc_lookup
    jnc .ow_open
    xor ecx, ecx
.ow_sel_l:
    cmp ecx, [ow_hdl_cnt]
    jae .ow_open
    mov esi, [ow_names + ecx*4]
    call str_icmp_exact
    jnc .ow_sel_nx
    mov [ow_sel_idx], ecx
    jmp .ow_open
.ow_sel_nx:
    inc ecx
    jmp .ow_sel_l
.ow_open:
    mov byte [active_modal], DLG_OPEN_WITH
    mov byte [gui_full_dirty], 1
    popad
    ret

ow_exec_once:
    pushad
    mov byte [active_modal], DLG_NONE
    mov eax, [ow_sel_idx]
    cmp eax, [ow_hdl_cnt]
    jae .done
    mov esi, ow_file_buf
    mov edi, [ow_names + eax*4]
    call files_open_with_handler
.done:
    mov byte [gui_full_dirty], 1
    popad
    ret

ow_exec_set:
    pushad
    mov byte [active_modal], DLG_NONE
    mov eax, [ow_sel_idx]
    cmp eax, [ow_hdl_cnt]
    jae .done
    mov esi, ow_ext
    mov edi, [ow_names + eax*4]
    call assoc_set
    mov dword [files_status_ptr], str_ow_assoc_saved
    mov esi, ow_file_buf
    mov edi, [ow_names + eax*4]
    call files_open_with_handler
.done:
    mov byte [gui_full_dirty], 1
    popad
    ret

gui_dlg_open_with:
    mov ecx, 380
    mov edx, 316
    mov esi, str_ow_title
    call dlg_draw_frame

    ; File header
    mov eax, [dlg_x]
    add eax, 16
    mov ebx, [dlg_y]
    add ebx, 36
    mov esi, str_ow_hdr
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    add eax, 48
    mov esi, ow_file_buf
    mov edi, [thm_accent]
    mov ecx, 36
    call gfx_draw_string_trunc

    ; List box background
    mov eax, [dlg_x]
    add eax, 16
    mov ebx, [dlg_y]
    add ebx, 58
    mov ecx, 348
    mov edx, 206
    mov esi, [thm_panel_bg]
    call gfx_fill_rect
    mov esi, [thm_bevel_lo]
    call gfx_rect_outline

    xor ecx, ecx
.ow_rl:
    cmp ecx, [ow_hdl_cnt]
    jae .ow_btns
    mov eax, [dlg_x]
    add eax, 18
    mov ebx, ecx
    imul ebx, 17
    add ebx, [dlg_y]
    add ebx, 60
    cmp ecx, [ow_sel_idx]
    jne .ow_nhl
    push ecx
    mov ecx, 344
    mov edx, 16
    mov esi, [thm_menu_hl_bg]
    call gfx_fill_rect
    pop ecx
.ow_nhl:
    push ecx
    mov esi, [ow_labels + ecx*4]
    mov edi, [thm_panel_fg]
    cmp ecx, [ow_sel_idx]
    jne .ow_tc
    mov edi, [thm_menu_hl_fg]
.ow_tc:
    add eax, 6
    mov ecx, 32
    call gfx_draw_string_trunc
    pop ecx
    inc ecx
    jmp .ow_rl

.ow_btns:
    mov eax, 16
    mov ebx, 276
    mov ecx, 74
    mov esi, str_ow_b_once
    xor edi, edi
    call dlg_draw_btn
    mov eax, 96
    mov ecx, 98
    mov esi, str_ow_b_def
    mov edi, 1
    call dlg_draw_btn
    mov eax, 200
    mov ecx, 74
    mov esi, str_ow_b_clr
    xor edi, edi
    call dlg_draw_btn
    mov eax, 280
    mov ecx, 84
    mov esi, str_btn_cancel
    xor edi, edi
    call dlg_draw_btn
    popad
    ret

mc_open_with:
    cmp ebx, 58
    jl .mc_done
    cmp ebx, 264
    jge .mc_ow_btn
    sub ebx, 60
    jl .mc_done
    push eax
    mov eax, ebx
    xor edx, edx
    mov ecx, 17
    div ecx
    mov ecx, eax
    pop eax
    cmp ecx, [ow_hdl_cnt]
    jae .mc_done
    mov [ow_sel_idx], ecx
    mov byte [gui_full_dirty], 1
    popad
    ret
.mc_ow_btn:
    cmp ebx, 276
    jl .mc_done
    cmp ebx, 300
    jge .mc_done
    cmp eax, 16
    jl .mc_done
    cmp eax, 364
    jge .mc_done
    cmp eax, 90
    jge .mo1
    call ow_exec_once
    popad
    ret
.mo1:
    cmp eax, 194
    jge .mo2
    call ow_exec_set
    popad
    ret
.mo2:
    cmp eax, 274
    jge .mo3
    mov esi, ow_ext
    call assoc_clear
    mov dword [files_status_ptr], str_ow_assoc_clr
    mov byte [active_modal], DLG_NONE
    mov byte [gui_full_dirty], 1
    popad
    ret
.mo3:
    mov byte [active_modal], DLG_NONE
    mov byte [gui_full_dirty], 1
.mc_done:
    popad
    ret

ow_hdl_cnt:     dd 0
ow_sel_idx:     dd 0
str_ow_title:   db "Open With...", 0
str_ow_hdr:     db "File:", 0
str_ow_l0:      db "Notepad", 0
str_ow_l1:      db "Browser", 0
str_ow_l2:      db "Paintbrush", 0
str_ow_l3:      db "Media 95", 0
str_ow_l4:      db "Pkg Install", 0
str_ow_b_once:  db "Once", 0
str_ow_b_def:   db "Default", 0
str_ow_b_clr:   db "Clear", 0

; --- Modal 4: Shut Down HackOS ---
gui_dlg_shut:
    mov ecx, 392
    mov edx, 214
    mov esi, str_dlg_shut_t
    call dlg_draw_frame

    mov eax, [dlg_x]
    add eax, 18
    mov ebx, [dlg_y]
    add ebx, 48
    mov ecx, 13
    call draw_mini_icon
    add eax, 24
    sub ebx, 1
    mov esi, str_sh_prompt
    mov edi, [thm_btn_fg]
    call gfx_draw_string_bold

    ; 3 radio options
    mov eax, [dlg_x]
    add eax, 30
    mov ebx, [dlg_y]
    add ebx, 82
    mov esi, str_sh_r_off
    cmp byte [shut_radio_idx], 0
    jne .sr0
    mov esi, str_sh_r_on
.sr0:
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 30
    mov esi, str_sh_opt0
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    mov eax, [dlg_x]
    add eax, 30
    mov ebx, [dlg_y]
    add ebx, 108
    mov esi, str_sh_r_off
    cmp byte [shut_radio_idx], 1
    jne .sr1
    mov esi, str_sh_r_on
.sr1:
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 30
    mov esi, str_sh_opt1
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    mov eax, [dlg_x]
    add eax, 30
    mov ebx, [dlg_y]
    add ebx, 134
    mov esi, str_sh_r_off
    cmp byte [shut_radio_idx], 2
    jne .sr2
    mov esi, str_sh_r_on
.sr2:
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 30
    mov esi, str_sh_opt2
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    mov eax, 200
    mov ebx, 174
    mov ecx, 84
    mov esi, str_btn_ok
    xor edi, edi
    call dlg_draw_btn
    mov eax, 292
    mov ebx, 174
    mov ecx, 84
    mov esi, str_btn_cancel
    xor edi, edi
    call dlg_draw_btn
    popad
    ret

; Modal keyboard handler (AL = char)
gui_modal_key:
    pushad
    cmp al, 27                          ; Esc cancels any modal
    jne .mk_ent
    cmp byte [active_modal], DLG_DISPLAY
    jne .mk_close
    call dlg_display_cancel
    popad
    ret
.mk_close:
    mov byte [active_modal], DLG_NONE
    mov byte [gui_full_dirty], 1
    popad
    ret

.mk_ent:
    cmp al, 10                          ; Enter confirms
    jne .mk_run_type
    cmp byte [active_modal], DLG_RUN
    jne .mk_e_disp
    call dlg_run_execute
    popad
    ret
.mk_e_disp:
    cmp byte [active_modal], DLG_DISPLAY
    jne .mk_e_shut
    call fs_save_ui
    mov byte [active_modal], DLG_NONE
    mov byte [gui_full_dirty], 1
    popad
    ret
.mk_e_shut:
    cmp byte [active_modal], DLG_SHUTDOWN
    jne .mk_e_ow
    call dlg_shutdown_exec
    popad
    ret
.mk_e_ow:
    cmp byte [active_modal], DLG_OPEN_WITH
    jne .mk_close
    call ow_exec_set
    popad
    ret

.mk_run_type:
    cmp byte [active_modal], DLG_OPEN_WITH
    jne .mk_chk_run
    cmp al, 0x83                        ; Up
    jne .mk_ow_dn
    cmp dword [ow_sel_idx], 0
    je .mk_done
    dec dword [ow_sel_idx]
    mov byte [gui_full_dirty], 1
    popad
    ret
.mk_ow_dn:
    cmp al, 0x84                        ; Down
    jne .mk_done
    mov eax, [ow_sel_idx]
    inc eax
    cmp eax, [ow_hdl_cnt]
    jae .mk_done
    mov [ow_sel_idx], eax
    mov byte [gui_full_dirty], 1
    popad
    ret
.mk_chk_run:
    cmp byte [active_modal], DLG_RUN
    jne .mk_done
    mov edi, run_in_buf
    mov ebx, run_in_len
    xor edx, edx
    mov ecx, 60
    xor esi, esi
    call ui_line_key
.mk_done:
    popad
    ret

; Modal mouse click handler (EAX=mx, EBX=my)
gui_modal_click:
    pushad
    sub eax, [dlg_x]
    sub ebx, [dlg_y]
    test eax, eax
    jl .mc_done
    test ebx, ebx
    jl .mc_done
    cmp eax, [dlg_w]
    jge .mc_done
    cmp ebx, [dlg_h]
    jge .mc_done

    ; Titlebar [X] close button
    cmp ebx, 26
    jge .mc_body
    mov ecx, [dlg_w]
    sub ecx, 26
    cmp eax, ecx
    jl .mc_done
    cmp byte [active_modal], DLG_DISPLAY
    jne .mc_cls
    call dlg_display_cancel
    popad
    ret
.mc_cls:
    mov byte [active_modal], DLG_NONE
    mov byte [gui_full_dirty], 1
    popad
    ret

.mc_body:
    movzx edx, byte [active_modal]
    cmp dl, DLG_DISPLAY
    je .mc_disp
    cmp dl, DLG_RUN
    je .mc_run
    cmp dl, DLG_ABOUT
    je .mc_about
    cmp dl, DLG_SHUTDOWN
    je .mc_shut
    cmp dl, DLG_OPEN_WITH
    je mc_open_with
.mc_done:
    popad
    ret

.mc_disp:
    ; Scheme row y=198..222 (Neo-Cyber, Cyber 95, Classic 95, Neon Synth)
    cmp ebx, 198
    jl .md_wp
    cmp ebx, 222
    jge .md_wp
    cmp eax, 118
    jge .mds0
    mov byte [theme_id], 3
    call gui_apply_theme
    mov byte [gui_full_dirty], 1
    popad
    ret
.mds0:
    cmp eax, 220
    jge .mds1
    mov byte [theme_id], 0
    call gui_apply_theme
    mov byte [gui_full_dirty], 1
    popad
    ret
.mds1:
    cmp eax, 322
    jge .mds2
    mov byte [theme_id], 1
    call gui_apply_theme
    mov byte [gui_full_dirty], 1
    popad
    ret
.mds2:
    mov byte [theme_id], 2
    call gui_apply_theme
    mov byte [gui_full_dirty], 1
    popad
    ret

.md_wp:
    ; Wallpaper row y=258..282
    cmp ebx, 258
    jl .md_chk
    cmp ebx, 282
    jge .md_chk
    cmp eax, 112
    jge .mdw1
    mov byte [desktop_wp_id], 0
    mov byte [gui_full_dirty], 1
    popad
    ret
.mdw1:
    cmp eax, 212
    jge .mdw2
    mov byte [desktop_wp_id], 1
    mov byte [gui_full_dirty], 1
    popad
    ret
.mdw2:
    cmp eax, 312
    jge .mdw3
    mov byte [desktop_wp_id], 2
    mov byte [gui_full_dirty], 1
    popad
    ret
.mdw3:
    mov byte [desktop_wp_id], 3
    mov byte [gui_full_dirty], 1
    popad
    ret

.md_chk:
    ; Font buttons right side (x=224..416, y=314..338)
    cmp ebx, 314
    jl .md_chk_l
    cmp ebx, 338
    jge .md_chk_l
    cmp eax, 224
    jl .md_chk_l
    cmp eax, 316
    jge .mdf_0
    mov byte [ui_font_mode], 1
    mov byte [gui_full_dirty], 1
    popad
    ret
.mdf_0:
    cmp eax, 416
    jge .md_chk_l
    mov byte [ui_font_mode], 0
    mov byte [gui_full_dirty], 1
    popad
    ret
.md_chk_l:
    cmp ebx, 294
    jl .md_btns
    cmp ebx, 316
    jge .md_chk2
    cmp eax, 210
    jge .md_btns
    xor byte [opt_shadows], 1
    mov byte [gui_full_dirty], 1
    popad
    ret
.md_chk2:
    cmp ebx, 338
    jge .md_btns
    cmp eax, 210
    jge .md_btns
    xor byte [opt_scanlines], 1
    mov byte [gui_full_dirty], 1
    popad
    ret

.md_btns:
    cmp ebx, 348
    jl .mc_done
    cmp ebx, 372
    jge .mc_done
    cmp eax, 152
    jl .mc_done
    cmp eax, 236
    jge .mdb_app
    call fs_save_ui
    mov byte [active_modal], DLG_NONE
    mov byte [gui_full_dirty], 1
    popad
    ret
.mdb_app:
    cmp eax, 328
    jge .mdb_can
    call fs_save_ui
    mov byte [gui_full_dirty], 1
    popad
    ret
.mdb_can:
    call dlg_display_cancel
    popad
    ret

.mc_run:
    cmp ebx, 140
    jl .mc_done
    cmp ebx, 164
    jge .mc_done
    cmp eax, 232
    jl .mc_done
    cmp eax, 316
    jge .mcr_can
    call dlg_run_execute
    popad
    ret
.mcr_can:
    mov byte [active_modal], DLG_NONE
    mov byte [gui_full_dirty], 1
    popad
    ret

.mc_about:
    cmp ebx, 278
    jl .mc_done
    cmp ebx, 302
    jge .mc_done
    mov byte [active_modal], DLG_NONE
    mov byte [gui_full_dirty], 1
    popad
    ret

.mc_shut:
    cmp ebx, 80
    jl .mc_done
    cmp ebx, 104
    jge .mcs1
    mov byte [shut_radio_idx], 0
    mov byte [gui_full_dirty], 1
    popad
    ret
.mcs1:
    cmp ebx, 130
    jge .mcs2
    mov byte [shut_radio_idx], 1
    mov byte [gui_full_dirty], 1
    popad
    ret
.mcs2:
    cmp ebx, 156
    jge .mcs_btn
    mov byte [shut_radio_idx], 2
    mov byte [gui_full_dirty], 1
    popad
    ret
.mcs_btn:
    cmp ebx, 174
    jl .mc_done
    cmp ebx, 198
    jge .mc_done
    cmp eax, 200
    jl .mc_done
    cmp eax, 284
    jge .mcs_can
    call dlg_shutdown_exec
    popad
    ret
.mcs_can:
    mov byte [active_modal], DLG_NONE
    mov byte [gui_full_dirty], 1
    popad
    ret

dlg_display_cancel:
    mov al, [dlg_orig_theme]
    mov [theme_id], al
    mov al, [dlg_orig_wp]
    mov [desktop_wp_id], al
    mov al, [dlg_orig_shad]
    mov [opt_shadows], al
    mov al, [dlg_orig_scan]
    mov [opt_scanlines], al
    call gui_apply_theme
    mov byte [active_modal], DLG_NONE
    mov byte [gui_full_dirty], 1
    ret

dlg_shutdown_exec:
    mov byte [active_modal], DLG_NONE
    cmp byte [shut_radio_idx], 0
    jne .dse_1
    ; Hardware reboot via i8042 reset line
    cli
    mov al, 0xFE
    out 0x64, al
    hlt
.dse_1:
    cmp byte [shut_radio_idx], 1
    jne .dse_2
    ; Close all windows cleanly via gui_close_window lifecycle hook
    xor edx, edx
.dse_cl:
    cmp edx, WIN_COUNT
    jae .dse_done
    call gui_close_window
    inc edx
    jmp .dse_cl
.dse_2:
    call sound_play_boot_ambient
.dse_done:
    mov byte [gui_full_dirty], 1
    ret

; Run... dispatcher: URLs -> Browser, app aliases -> windows, else Terminal
dlg_run_execute:
    pushad
    mov byte [active_modal], DLG_NONE
    cmp byte [run_in_buf], 0
    je .re_done

    ; URL prefix check: "http://", "https://", "about:"
    mov esi, run_in_buf
    cmp dword [esi], "http"
    je .re_url
    cmp dword [esi], "abou"
    jne .re_chk_al
    cmp word [esi + 4], "t:"
    je .re_url
.re_chk_al:

    ; App aliases
    mov edi, str_al_term
    call run_str_eq
    jc .re_term
    mov edi, str_al_cmd
    call run_str_eq
    jc .re_term
    mov edi, str_al_web
    call run_str_eq
    jc .re_web
    mov edi, str_al_gem
    call run_str_eq
    jc .re_gem
    mov edi, str_al_gemini
    call run_str_eq
    jc .re_gem
    mov edi, str_al_gh
    call run_str_eq
    jc .re_gh
    mov edi, str_al_greenhouse
    call run_str_eq
    jc .re_gh
    mov edi, str_al_files
    call run_str_eq
    jc .re_files
    mov edi, str_al_cal
    call run_str_eq
    jc .re_cal
    mov edi, str_al_diag
    call run_str_eq
    jc .re_diag
    mov edi, str_al_note
    call run_str_eq
    jc .re_note
    mov edi, str_al_paint
    call run_str_eq
    jc .re_paint
    mov edi, str_al_disp
    call run_str_eq
    jc .re_disp
    mov edi, str_al_abt
    call run_str_eq
    jc .re_abt
    mov edi, str_al_perf
    call run_str_eq
    jc .re_perf
    mov edi, str_al_top
    call run_str_eq
    jc .re_perf
    mov edi, str_al_taskmgr
    call run_str_eq
    jc .re_perf
    mov edi, str_al_buttons
    call run_str_eq
    jc .re_buttons
    mov edi, str_al_keys
    call run_str_eq
    jc .re_buttons
    mov edi, str_al_disk
    call run_str_eq
    jc .re_disks
    mov edi, str_al_disks
    call run_str_eq
    jc .re_disks
    mov edi, str_al_diskmgr
    call run_str_eq
    jc .re_disks
    mov edi, str_al_media
    call run_str_eq
    jc .re_media
    mov edi, str_al_mp3
    call run_str_eq
    jc .re_media
    mov edi, str_al_play
    call run_str_eq
    jc .re_media
    mov edi, str_al_music
    call run_str_eq
    jc .re_media
    mov edi, str_al_audio
    call run_str_eq
    jc .re_media
    mov edi, str_al_smb
    call run_str_eq
    jc .re_smb
    mov edi, str_al_doom
    call run_str_eq
    jc .re_doom

    ; Default: execute in Terminal
    mov edi, WIN_TERM
    call win_restore_and_focus
    mov esi, run_in_buf
    call term_exec_string
    jmp .re_done

.re_url:
    mov edi, WIN_WEB
    call win_restore_and_focus
    mov esi, run_in_buf
    call web_navigate_str
    jmp .re_done
.re_term: mov edi, WIN_TERM
          jmp .re_open
.re_web:  mov edi, WIN_WEB
          jmp .re_open
.re_gem:  mov edi, WIN_GEMINI
          jmp .re_open
.re_gh:   call gh_open_window
          jmp .re_done
.re_files: mov edi, WIN_FILES
           jmp .re_open
.re_cal:  mov edi, WIN_CALENDAR
          jmp .re_open
.re_diag: mov edi, WIN_DIAG
          jmp .re_open
.re_note: mov edi, WIN_NOTEPAD
          jmp .re_open
.re_paint: mov edi, WIN_PAINT
.re_open: call win_restore_and_focus
          jmp .re_done
.re_disp: call gui_open_display_dialog
          jmp .re_done
.re_abt:  mov byte [active_modal], DLG_ABOUT
.re_done:
    mov byte [gui_full_dirty], 1
    popad
    ret
.re_perf: mov edi, WIN_PERFMON
          jmp .re_open
.re_media:
          mov edi, WIN_MEDIA
          jmp .re_open
.re_doom:
          mov edi, WIN_DOOM
          jmp .re_open
.re_smb:
          mov byte [files_mode], 1
          mov edi, WIN_FILES
          jmp .re_open
.re_buttons:
          mov byte [diag_tab], 4
          mov edi, WIN_DIAG
          jmp .re_open
.re_disks:
          mov byte [diag_tab], 5
          mov edi, WIN_DIAG
          jmp .re_open

; Clears active focused input field for Edit context menu -> Clear Field via APP_DESC
gui_clear_active_input:
    pushad
    movzx edx, byte [z_order + WIN_COUNT - 1]
    imul ebx, edx, AD_SZ
    mov ebx, [app_descs + ebx + AD_ON_CLEAR]
    test ebx, ebx
    jz .cl_d
    call ebx
    mov byte [gui_full_dirty], 1
.cl_d:
    popad
    ret

; Case-insensitive exact compare ESI vs EDI -> CF=1 if equal (delegates to ui_kit)
run_str_eq:
    jmp sys_str_eq_ci

; ============================================================================
; Shell State, Menu Tables & Strings
; ============================================================================
desktop_wp_id:      db 0                ; 0=Horizon, 1=Grid, 2=Matrix, 3=Solid
opt_shadows:        db 1
opt_scanlines:      db 0
desk_sel_idx:       dd -1

active_menu:        db MENU_NONE
active_submenu:     db SUB_NONE
active_modal:       db DLG_NONE
ctx_target_win:     db 0
shut_radio_idx:     db 0
show_desk_mask:     dd 0

menu_x:             dd 0
menu_y:             dd 0
menu_w:             dd 0
menu_h:             dd 0
menu_hover_idx:     dd -1
sub_hover_idx:      dd -1
sub_x:              dd 0
sub_y:              dd 0
sub_w:              dd 0
sub_h:              dd 0

tb_y:               dd 738
tb_tray_x:          dd 824
tb_ql_hover:        dd -1
tb_task_cnt:        dd 0
tb_task_bw:         dd 120
tb_is_act:          db 0
tb_task_ids:        times WIN_COUNT db 0
tb_ql_icons:        db 10, 6, 5, 8      ; ShowDesk, Web, Term, Gemini

dlg_x:              dd 0
dlg_y:              dd 0
dlg_w:              dd 0
dlg_h:              dd 0
dlg_orig_theme:     db 0
dlg_orig_wp:        db 0
dlg_orig_shad:      db 1
dlg_orig_scan:      db 0

run_in_len:         dd 0

wp_work_h:          dd 738
wp_y_hor:           dd 456
sh_x:               dd 0
sh_y:               dd 0
sh_w:               dd 0
sh_h:               dd 0
ml_x:               dd 0
ml_w:               dd 0
ml_hov:             dd -1
ml_cur_y:           dd 0

desk_icon_targets:
    db WIN_DIAG, WIN_WEB, WIN_GEMINI, WIN_TERM, WIN_FILES, WIN_CALENDAR, WIN_NOTEPAD, WIN_PAINT, 0xFF, WIN_GREENHOUSE, WIN_PERFMON, WIN_MEDIA, WIN_DOOM

desk_icon_labels:
    dd str_di_0, str_di_1, str_di_2, str_di_3, str_di_4, str_di_5, str_di_6, str_di_7, str_di_8, str_di_9, str_di_10, str_di_11, str_di_12

str_di_0: db "My X41T", 0
str_di_1: db "Cyber Web", 0
str_di_2: db "Gemini AI", 0
str_di_3: db "Terminal", 0
str_di_4: db "HackFS", 0
str_di_5: db "Calendar", 0
str_di_6: db "Notepad", 0
str_di_7: db "Paint", 0
str_di_8: db "Display", 0
str_di_9: db "Greenhouse", 0
str_di_10: db "Perf Mon", 0
str_di_11: db "Media 95", 0
str_di_12: db "HackDOOM", 0

; Menu tables (label_ptr, icon_id, action_id; icon_id=-2 -> separator)
menu_start_items:
    dd str_ms_prog,  0,  ACT_SUB_PROGRAMS
    dd str_ms_pkgs, 19,  ACT_SUB_PACKAGES
    dd str_ms_web,   6,  ACT_OPEN_WEB
    dd str_ms_gem,   8,  ACT_OPEN_GEMINI
    dd str_ms_gh,    15, ACT_OPEN_GH
    dd str_ms_term,  5,  ACT_OPEN_TERM
    dd str_ms_files, 7,  ACT_OPEN_FILES
    dd str_ms_perf,  16, ACT_OPEN_PERF
    dd str_ms_media, 17, ACT_OPEN_MEDIA
    dd str_ms_doom,  18, ACT_OPEN_DOOM
    dd str_sep,     -2,  ACT_NONE
    dd str_ms_set,  11,  ACT_SUB_SETTINGS
    dd str_ms_run,  12,  ACT_DLG_RUN
    dd str_ms_abt,  14,  ACT_DLG_ABOUT
    dd str_sep,     -2,  ACT_NONE
    dd str_ms_shut, 13,  ACT_DLG_SHUTDOWN
    dd 0, 0, 0

menu_prog_items:
    dd str_ms_web,   6, ACT_OPEN_WEB
    dd str_ms_gem,   8, ACT_OPEN_GEMINI
    dd str_ms_gh,    15, ACT_OPEN_GH
    dd str_ms_term,  5, ACT_OPEN_TERM
    dd str_ms_files, 7, ACT_OPEN_FILES
    dd str_mp_cal,   1, ACT_OPEN_CAL
    dd str_mp_note,  3, ACT_OPEN_NOTE
    dd str_mp_paint, 4, ACT_OPEN_PAINT
    dd str_mp_diag,  2, ACT_OPEN_DIAG
    dd str_ms_perf,  16, ACT_OPEN_PERF
    dd str_ms_media, 17, ACT_OPEN_MEDIA
    dd str_ms_doom,  18, ACT_OPEN_DOOM
    dd str_mp_hub,   0, ACT_OPEN_PROGMGR
    dd 0, 0, 0

menu_set_items:
    dd str_st_disp,  11, ACT_DLG_DISPLAY
    dd str_st_disks,  2, ACT_OPEN_DISKS
    dd str_st_btn,    2, ACT_OPEN_BUTTONS
    dd str_st_wifi,   2, ACT_OPEN_WIFI
    dd str_st_pen,    2, ACT_OPEN_PEN
    dd str_st_cal,    2, ACT_CALIBRATE
    dd 0, 0, 0

menu_file_items:
    dd str_mf_save,  7, ACT_SAVE_ALL
    dd str_mf_open,  7, ACT_OPEN_FILES
    dd str_mf_run,  12, ACT_DLG_RUN
    dd str_sep,     -2, ACT_NONE
    dd str_mf_close,13, ACT_CLOSE_ACT
    dd 0, 0, 0

menu_view_items:
    dd str_mv_t3,   11, ACT_THEME_NEO
    dd str_mv_t0,   11, ACT_THEME_CYBER
    dd str_mv_t1,   11, ACT_THEME_CLASSIC
    dd str_mv_t2,   11, ACT_THEME_SYNTH
    dd str_sep,     -2, ACT_NONE
    dd str_st_disp, 11, ACT_DLG_DISPLAY
    dd str_st_cal,   2, ACT_CALIBRATE
    dd 0, 0, 0

menu_win_items:
    dd str_mw_casc, 10, ACT_CASCADE
    dd str_mw_tile, 10, ACT_TILE
    dd str_mw_mina, 10, ACT_MIN_ALL
    dd str_sep,     -2, ACT_NONE
    dd str_mw_max,  10, ACT_MAX_TOGGLE
    dd str_mw_next, 12, ACT_ALT_TAB
    dd 0, 0, 0

menu_help_items:
    dd str_ms_abt,  14, ACT_DLG_ABOUT
    dd 0, 0, 0

menu_sys_items:
    dd str_ctx_rest,-1, ACT_CTX_RESTORE
    dd str_ctx_min, -1, ACT_CTX_MIN
    dd str_ctx_max, -1, ACT_CTX_MAX
    dd str_sep,     -2, ACT_NONE
    dd str_ctx_cls, -1, ACT_CTX_CLOSE
    dd 0, 0, 0

menu_desk_items:
    dd str_ms_term,  5, ACT_OPEN_TERM
    dd str_ms_web,   6, ACT_OPEN_WEB
    dd str_ms_gem,   8, ACT_OPEN_GEMINI
    dd str_ms_gh,    15, ACT_OPEN_GH
    dd str_ms_perf,  16, ACT_OPEN_PERF
    dd str_ms_media, 17, ACT_OPEN_MEDIA
    dd str_ms_doom,  18, ACT_OPEN_DOOM
    dd str_sep,     -2, ACT_NONE
    dd str_mw_casc, 10, ACT_CASCADE
    dd str_mw_tile, 10, ACT_TILE
    dd str_mw_mina, 10, ACT_MIN_ALL
    dd str_sep,     -2, ACT_NONE
    dd str_dk_nt,   11, ACT_THEME_NEXT
    dd str_st_disp, 11, ACT_DLG_DISPLAY
    dd 0, 0, 0

menu_edit_items:
    dd str_ed_cut,   -1, ACT_EDIT_CUT
    dd str_ed_copy,  -1, ACT_EDIT_COPY
    dd str_ed_paste, -1, ACT_EDIT_PASTE
    dd str_ed_all,   -1, ACT_EDIT_SELALL
    dd str_sep,      -2, ACT_NONE
    dd str_ed_clr,   -1, ACT_EDIT_CLEAR
    dd 0, 0, 0

; Shell strings
str_hud_line1:      db "HackOS 95 // CYBER ED. ", HACKOS_VERSION, 0
str_hud_line2:      db "IBM X41T // 32-BIT x86 ASM", 0
str_hud_classic:    db "HackOS 95 ", HACKOS_VERSION, " / X41T", 0
str_tb_start:       db "Start", 0
str_hud_neo:        db "HackOS ", HACKOS_VERSION, " // NEO", 0
str_tr_neo:         db "NEO", 0
str_tr_cyb:         db "CYB", 0
str_tr_95:          db "95 ", 0
str_tr_syn:         db "SYN", 0
str_tb_dl:          db "DL:", 0
tb_dl_cnt:          db "0", 0
str_side_hackos:    db "HACKOS", 0
str_side_95:        db "95", 0
str_sep:            db "-", 0

str_ms_prog:        db "Programs", 0
str_ms_pkgs:        db "Packages", 0
str_ms_web:         db "Cyber Browser", 0
str_ms_gem:         db "Gemini AI Link", 0
str_ms_gh:          db "Greenhouse Hub", 0
str_ms_term:        db "Terminal Shell", 0
str_ms_files:       db "File Manager", 0
str_ms_perf:        db "Perf Monitor", 0
str_ms_media:       db "Media Player 95", 0
str_ms_doom:        db "HackDOOM", 0
str_ms_set:         db "Settings", 0
str_ms_run:         db "Run...", 0
str_ms_abt:         db "About HackOS 95...", 0
str_ms_shut:        db "Shut Down...", 0

str_mp_cal:         db "Cyber Calendar", 0
str_mp_note:        db "Notepad", 0
str_mp_paint:       db "Paintbrush", 0
str_mp_diag:        db "System Diagnostics", 0
str_mp_hub:         db "App Hub", 0

str_st_disp:        db "Display Properties..", 0
str_st_disks:       db "Disk Management...", 0
str_st_btn:         db "Hardware Buttons...", 0
str_st_wifi:        db "Wi-Fi & Network", 0
str_st_pen:         db "Wacom Pen Setup", 0
str_st_cal:         db "Calibrate Stylus", 0

str_mf_save:        db "Save All (FAT32)", 0
str_mf_open:        db "Open File Manager", 0
str_mf_run:         db "Run Command...", 0
str_mf_close:       db "Close Window", 0

str_mv_t0:          db "Theme: Cyber 95", 0
str_mv_t1:          db "Theme: Classic 95", 0
str_mv_t2:          db "Theme: Neon Synth", 0

str_mw_casc:        db "Cascade Windows", 0
str_mw_tile:        db "Tile Windows", 0
str_mw_mina:        db "Minimize All", 0
str_mw_max:         db "Maximize / Restore", 0
str_mw_next:        db "Next Window", 0

str_ctx_rest:       db "Restore", 0
str_ctx_min:        db "Minimize", 0
str_ctx_max:        db "Maximize", 0
str_ctx_cls:        db "Close", 0
str_dk_nt:          db "Next Theme", 0
str_ed_cut:         db "Cut     (Ctrl+X)", 0
str_ed_copy:        db "Copy    (Ctrl+C)", 0
str_ed_paste:       db "Paste   (Ctrl+V)", 0
str_ed_all:         db "Select All", 0
str_ed_clr:         db "Clear Field", 0

str_dlg_disp_t:     db "Display Properties", 0
str_dp_scheme:      db "Color Scheme:", 0
str_mv_t3:          db "Neo-Cyber (Modern)", 0
str_dp_s0:          db "Cyber 95", 0
str_dp_s1:          db "Classic 95", 0
str_dp_s2:          db "Neon Synth", 0
str_dp_s3:          db "Neo-Cyber", 0
str_dp_font:        db "Font", 0
str_dp_f1:          db "Modern AA", 0
str_dp_f0:          db "VGA 8x16", 0
str_dp_wp:          db "Desktop Wallpaper:", 0
str_dp_w0:          db "Horizon", 0
str_dp_w1:          db "Grid", 0
str_dp_w2:          db "Matrix", 0
str_dp_w3:          db "Solid", 0
str_dp_chk_on:      db "[X]", 0
str_dp_chk_off:     db "[ ]", 0
str_dp_shad:        db "Window Drop Shadows", 0
str_dp_scan:        db "Desktop CRT Scanlines", 0

str_dlg_run_t:      db "Run Command", 0
str_run_prompt:     db "Type an app name, URL, or command:", 0
str_run_hint:       db "Try: http://frogfind.com, term, gemini, display", 0

str_dlg_abt_t:      db "About HackOS 95", 0
str_abt_hdr:        db "HackOS 95 ", HACKOS_VERSION, " // Cyber Edition", 0
str_abt_sub:        db "Bare-Metal 32-Bit x86 OS for ThinkPad X41T", 0
str_abt_cpu:        db "Processor:", 0
str_abt_vid:        db "Video:         x      x     bpp", 0
str_abt_net:        db "Network: Intel 2915ABG WPA2 / e1000 DHCP+DNS", 0
str_abt_fs:         db "Storage: ATA/IDE FAT32 + VFAT LFN Disk", 0
str_abt_kern:       db "Kernel:  ", HACKOS_VERSION, " (Paging+R3+KVMM+DMA)", 0
str_abt_tls:        db "Security: Native TLS 1.3 + Gemini AI Link", 0

str_dlg_shut_t:     db "Shut Down HackOS", 0
str_sh_prompt:      db "What do you want the computer to do?", 0
str_sh_r_on:        db "(o)", 0
str_sh_r_off:       db "( )", 0
str_sh_opt0:        db "Restart the computer (HW Reset)", 0
str_sh_opt1:        db "Close all open windows", 0
str_sh_opt2:        db "Play Cyber 95 chime & return", 0

str_btn_ok:         db "OK", 0
str_btn_apply:      db "Apply", 0
str_btn_cancel:     db "Cancel", 0

str_al_term:        db "term", 0
str_al_cmd:         db "cmd", 0
str_al_web:         db "web", 0
str_al_gem:         db "gem", 0
str_al_gemini:      db "gemini", 0
str_al_gh:          db "gh", 0
str_al_greenhouse:  db "greenhouse", 0
str_al_files:       db "files", 0
str_al_cal:         db "cal", 0
str_al_diag:        db "diag", 0
str_al_note:        db "note", 0
str_al_paint:       db "paint", 0
str_al_disp:        db "display", 0
str_al_abt:         db "about", 0
str_al_perf:        db "perf", 0
str_al_top:         db "top", 0
str_al_taskmgr:     db "taskmgr", 0
str_al_buttons:     db "buttons", 0
str_al_keys:        db "keys", 0
str_al_disk:        db "disk", 0
str_al_disks:       db "disks", 0
str_al_diskmgr:     db "diskmgr", 0
str_al_media:       db "media", 0
str_al_mp3:         db "mp3", 0
str_al_play:        db "play", 0
str_al_music:       db "music", 0
str_al_audio:       db "audio", 0
str_al_smb:         db "smb", 0
str_al_doom:        db "doom", 0
