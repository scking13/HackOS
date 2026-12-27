; ============================================================================
; HackOS Navigator 95 - Windows 95 Browser Chrome, Menus, Dialogs & Input
; ============================================================================
; CRITICAL: draw_client_web is tail-jumped from gui.asm's draw_window (which
; already executed pushad). Do NOT pushad at entry; MUST end with popad; ret!
; ============================================================================

; Layout Y constants (relative to cli_y)
WB_MENU_H           equ 20
WB_TB_Y             equ 20
WB_TB_H             equ 32
WB_ADDR_Y           equ 52
WB_ADDR_H           equ 26
WB_FAV_Y            equ 78
WB_FAV_H            equ 22
WB_FIND_H           equ 24
WB_CONSOLE_H        equ 124
WB_STATUS_H         equ 20
WB_SB_W             equ 16

; ----------------------------------------------------------------------------
; draw_client_web: EAX=cx, EBX=cy, ECX=cw, EDX=ch
; ----------------------------------------------------------------------------
draw_client_web:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    ; Compute adaptive viewport top & height
    mov eax, WB_ADDR_Y + WB_ADDR_H
    cmp byte [web_show_favbar], 1
    jne .no_fv1
    add eax, WB_FAV_H
.no_fv1:
    mov [wb_find_y_rel], eax
    cmp byte [web_find_open], 1
    jne .no_fn1
    add eax, WB_FIND_H
.no_fn1:
    mov [wb_vp_y_rel], eax

    mov edx, [cli_h]
    sub edx, eax
    cmp byte [web_show_status], 1
    jne .no_st1
    sub edx, WB_STATUS_H
.no_st1:
    cmp byte [web_js_console_open], 1
    jne .no_jsc1
    sub edx, WB_CONSOLE_H
.no_jsc1:
    cmp edx, 40
    jge .vph_ok
    mov edx, 40
.vph_ok:
    mov eax, [cli_x]
    mov [web_vp_x], eax
    mov ebx, [cli_y]
    add ebx, [wb_vp_y_rel]
    mov [web_vp_y], ebx
    mov ecx, [cli_w]
    mov [web_vp_w], ecx
    mov [web_vp_h], edx

    ; 1. Chrome header background (Menu + Toolbar + Address + optional Fav/Find)
    mov eax, [cli_x]
    mov ebx, [cli_y]
    mov ecx, [cli_w]
    mov edx, [wb_vp_y_rel]
    mov esi, [thm_frame]
    call gfx_fill_rect

    ; 2. Browser Menu Strip (y=0..20)
    call web_draw_menu_strip
    mov eax, [cli_x]
    mov ebx, [cli_y]

    ; 3. Standard Win95 Toolbar (y=20..52) + Animated Throbber
    call web_draw_toolbar

    ; 4. Address Bar (y=52..78)
    call web_draw_address_bar

    ; 5. Optional Links/Favorites Bar
    cmp byte [web_show_favbar], 1
    jne .chk_find_bar
    call web_draw_favbar

.chk_find_bar:
    cmp byte [web_find_open], 1
    jne .draw_vp
    call web_draw_find_bar

.draw_vp:
    ; 6. Sunken Document Viewport + Content + Scrollbar
    mov eax, [web_vp_x]
    mov ebx, [web_vp_y]
    mov ecx, [web_vp_w]
    mov edx, [web_vp_h]
    mov esi, [thm_panel_bg]
    cmp byte [web_paper_mode], 1
    jne .vp_fill
    mov esi, COL_WHITE
.vp_fill:
    call gfx_fill_rect
    mov edi, 1
    call gfx_bevel_95

    ; Clip strictly to inner document area (exclude 2px bevel + 16px scrollbar)
    mov eax, [web_vp_x]
    add eax, 2
    mov ebx, [web_vp_y]
    add ebx, 2
    mov ecx, [web_vp_x]
    add ecx, [web_vp_w]
    sub ecx, WB_SB_W + 2
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    sub edx, 2
    call gfx_push_clip

    cmp byte [web_edit_mode], 1
    je .v_src
    cmp byte [web_view_mode], WEB_VIEW_SOURCE
    je .v_src
    cmp byte [web_view_mode], WEB_VIEW_TEXT
    je .v_txt
    cmp byte [web_view_mode], WEB_VIEW_IMAGE
    je .v_img
    cmp byte [web_view_mode], WEB_VIEW_MODERN
    je .v_mod
    call web_render_html
    jmp .v_sb
.v_src:
    call web_render_source
    jmp .v_sb
.v_txt:
    call web_render_plaintext
    jmp .v_sb
.v_img:
    call web_render_direct_image
    jmp .v_sb
.v_mod:
    call web_render_modern
.v_sb:
    ; Restore window client clip rect before drawing scrollbar & overlays
    call gfx_pop_clip
    call web_draw_scrollbar

    ; 6.5 Optional JS Console Drawer
    cmp byte [web_js_console_open], 1
    jne .chk_st_bar
    call web_draw_js_console

.chk_st_bar:
    ; 7. Optional 4-Pane Win95 Status Bar
    cmp byte [web_show_status], 1
    jne .overlays
    call web_draw_status_bar

.overlays:
    ; 8. Floating Overlays (drawn LAST, unclipped!)
    cmp byte [web_active_menu], WEB_MENU_NONE
    je .ov_dd
    call web_draw_popup_menu
.ov_dd:
    cmp byte [web_addr_dd_open], 1
    jne .ov_dlg
    call web_draw_addr_dropdown
.ov_dlg:
    cmp byte [web_save_dlg_open], 1
    jne .ov_alert
    call web_draw_save_dialog
.ov_alert:
    cmp byte [web_js_alert_open], 1
    jne .done
    call web_draw_js_alert
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Menu Strip (y=0..20)
; ----------------------------------------------------------------------------
web_draw_menu_strip:
    pushad
    mov eax, [cli_x]
    mov ebx, [cli_y]
    mov ecx, [cli_w]
    mov edx, WB_MENU_H
    mov esi, [thm_menu_bg]
    call gfx_fill_rect
    add ebx, WB_MENU_H - 1
    mov esi, [thm_bevel_lo]
    call gfx_hline

    ; Tabs: Page(6..46), Edit(48..88), Go(90..118), Favorites(120..198), Tools(200..248), Options(250..314)
    mov eax, 6
    mov ecx, 40
    mov edx, WEB_MENU_PAGE
    mov esi, str_wb_m_page
    call web_draw_mtab
    mov eax, 48
    mov ecx, 40
    mov edx, WEB_MENU_EDIT
    mov esi, str_wb_m_edit
    call web_draw_mtab
    mov eax, 90
    mov ecx, 28
    mov edx, WEB_MENU_GO
    mov esi, str_wb_m_go
    call web_draw_mtab
    mov eax, 120
    mov ecx, 78
    mov edx, WEB_MENU_FAVS
    mov esi, str_wb_m_favs
    call web_draw_mtab
    mov eax, 200
    mov ecx, 48
    mov edx, WEB_MENU_TOOLS
    mov esi, str_wb_m_tools
    call web_draw_mtab
    mov eax, 250
    mov ecx, 64
    mov edx, WEB_MENU_OPTS
    mov esi, str_wb_m_opts
    call web_draw_mtab

    ; Right-side mode pill
    cmp byte [web_offline_mode], 1
    jne .ck_pp
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 68
    mov ebx, [cli_y]
    add ebx, 2
    mov esi, str_wb_pill_off
    mov edi, 0x00FF6040
    call gfx_draw_string
    jmp .d
.ck_pp:
    cmp byte [web_paper_mode], 1
    jne .d
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 56
    mov ebx, [cli_y]
    add ebx, 2
    mov esi, str_wb_pill_ppr
    mov edi, [thm_accent]
    call gfx_draw_string
.d:
    popad
    ret

web_draw_mtab:
    pushad
    add eax, [cli_x]
    mov ebx, [cli_y]
    cmp [web_active_menu], dl
    jne .norm
    push esi
    mov edx, WB_MENU_H - 1
    mov esi, [thm_menu_hl_bg]
    call gfx_fill_rect
    pop esi
    mov edi, [thm_menu_hl_fg]
    jmp .tx
.norm:
    mov edi, [thm_menu_fg]
.tx:
    add eax, 4
    add ebx, 2
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; Standard Win95 Toolbar (y=20..52) + Animated Throbber
; ----------------------------------------------------------------------------
web_draw_toolbar:
    pushad
    ; Top/bottom etched separator
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, WB_TB_Y + WB_TB_H - 1
    mov ecx, [cli_w]
    mov esi, [thm_bevel_lo]
    call gfx_hline

    ; 13 raised Win95 buttons: (x, w, label, enabled)
    mov eax, 4
    mov ecx, 42
    mov esi, str_wb_tb_back
    mov bl, 0
    cmp dword [web_hist_idx], 0
    jle .b0
    mov bl, 1
.b0: call web_draw_tbtn

    mov eax, 48
    mov ecx, 38
    mov esi, str_wb_tb_fwd
    mov bl, 0
    mov edx, [web_hist_idx]
    inc edx
    cmp edx, [web_hist_cnt]
    jae .b1
    mov bl, 1
.b1: call web_draw_tbtn

    mov eax, 88
    mov ecx, 40
    mov esi, str_wb_tb_stop
    mov bl, 1
    call web_draw_tbtn

    mov eax, 130
    mov ecx, 36
    mov esi, str_wb_tb_rel
    mov bl, 1
    call web_draw_tbtn

    mov eax, 168
    mov ecx, 42
    mov esi, str_wb_tb_home
    mov bl, 1
    call web_draw_tbtn

    ; Divider
    mov eax, 214
    call web_draw_tdiv

    mov eax, 220
    mov ecx, 42
    mov esi, str_wb_tb_srch
    mov bl, 1
    call web_draw_tbtn

    mov eax, 264
    mov ecx, 42
    mov esi, str_wb_tb_favs
    mov bl, 1
    call web_draw_tbtn

    mov eax, 308
    mov ecx, 42
    mov esi, str_wb_tb_hist
    mov bl, 1
    call web_draw_tbtn

    ; Divider
    mov eax, 354
    call web_draw_tdiv

    mov eax, 360
    mov ecx, 42
    mov esi, str_wb_tb_find
    mov bl, 1
    call web_draw_tbtn

    mov eax, 404
    mov ecx, 38
    mov esi, str_wb_tb_img1
    cmp byte [web_img_enabled], 1
    je .bi
    mov esi, str_wb_tb_img0
.bi: mov bl, 1
    call web_draw_tbtn

    mov eax, 444
    mov ecx, 38
    mov esi, str_wb_tb_src
    cmp byte [web_view_mode], WEB_VIEW_SOURCE
    jne .bs
    mov esi, str_wb_tb_view
.bs: mov bl, 1
    call web_draw_tbtn

    mov eax, 484
    mov ecx, 42
    mov esi, str_wb_tb_save
    mov bl, 1
    call web_draw_tbtn

    mov eax, 528
    mov ecx, 42
    mov esi, str_wb_tb_info
    mov bl, 1
    call web_draw_tbtn

    mov eax, 572
    mov ecx, 50
    mov esi, str_wb_tb_mod0
    cmp byte [web_modern_mode], 1
    jne .bmod
    mov esi, str_wb_tb_mod1
.bmod: mov bl, 1
    call web_draw_tbtn

    ; 26x26 Animated Win95 Throbber at right edge
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 30
    mov ebx, [cli_y]
    add ebx, WB_TB_Y + 3
    mov ecx, 26
    mov edx, 26
    mov esi, 0x00040E1C
    call gfx_fill_rect
    mov edi, 1
    call gfx_bevel_95
    ; Pulsing cyber globe/orbit
    mov ecx, [web_throb_phase]
    and ecx, 3
    mov esi, [thm_accent]
    cmp byte [web_loading], 1
    jne .th_idle
    mov esi, [thm_accent2]
.th_idle:
    push eax
    push ebx
    add eax, 6
    add ebx, 6
    push ecx
    mov ecx, 14
    mov edx, 14
    call gfx_rect_outline
    pop ecx
    ; Orbiting pixel dot
    shl ecx, 2
    add eax, ecx
    add ebx, 5
    mov ecx, 3
    mov edx, 3
    mov esi, COL_WHITE
    call gfx_fill_rect
    pop ebx
    pop eax

    popad
    ret

web_draw_tbtn:
    ; EAX=rel_x, ECX=w, ESI=label, BL=enabled (1/0)
    pushad
    add eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, WB_TB_Y + 3
    mov edx, 26
    push esi
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    pop esi
    add eax, 5
    add ebx, 5
    mov edi, [thm_btn_fg]
    cmp byte [esp + 16], 0              ; BL saved in pushad
    jne .dt_go
    mov edi, COL_DKGRAY
.dt_go:
    call gfx_draw_string
    popad
    ret

web_draw_tdiv:
    pushad
    add eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, WB_TB_Y + 4
    mov edx, 24
    mov esi, [thm_bevel_lo]
    call gfx_vline
    inc eax
    mov esi, [thm_bevel_hi]
    call gfx_vline
    popad
    ret

; ----------------------------------------------------------------------------
; Address Bar (y=52..78) with true cursor, hscroll, [v] dropdown, [X], [Go]
; ----------------------------------------------------------------------------
web_draw_address_bar:
    pushad
    mov eax, [cli_x]
    add eax, 6
    mov ebx, [cli_y]
    add ebx, WB_ADDR_Y + 5
    mov esi, str_wb_addr_lbl
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    ; Address box width = cli_w - 154 (left=74, right buttons=80)
    mov ecx, [cli_w]
    sub ecx, 154
    cmp ecx, 160
    jge .aw_ok
    mov ecx, 160
.aw_ok:
    mov [wb_addr_w], ecx
    mov eax, [cli_x]
    add eax, 74
    mov ebx, [cli_y]
    add ebx, WB_ADDR_Y + 2
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov edi, 1
    call gfx_bevel_95

    ; Keep cursor visible inside box
    mov edx, ecx
    sub edx, 28
    shr edx, 3                          ; visible char count
    mov [wb_addr_vis_ch], edx
    mov eax, [web_url_cursor]
    cmp eax, [web_url_hscroll]
    jae .hs_ok1
    mov [web_url_hscroll], eax
.hs_ok1:
    mov ebx, [web_url_hscroll]
    add ebx, edx
    cmp eax, ebx
    jbe .hs_ok2
    sub eax, edx
    mov [web_url_hscroll], eax
.hs_ok2:

    ; Protocol badge dot inside left of box
    mov eax, [cli_x]
    add eax, 78
    mov ebx, [cli_y]
    add ebx, WB_ADDR_Y + 7
    mov ecx, 8
    mov edx, 12
    mov esi, 0x008090A0
    cmp byte [web_cur_tls], 1
    jne .dot_c
    mov esi, 0x0000A040
.dot_c:
    call gfx_fill_rect

    ; Draw visible URL slice
    mov eax, [cli_x]
    add eax, 90
    mov ebx, [cli_y]
    add ebx, WB_ADDR_Y + 5
    mov esi, web_url_buf
    add esi, [web_url_hscroll]
    mov ecx, [wb_addr_vis_ch]
    mov edi, COL_BLACK
    call gfx_draw_string_trunc

    ; Blinking insertion caret
    cmp byte [web_url_focus], 1
    jne .ab_btns
    cmp byte [web_find_focus], 1
    je .ab_btns
    cmp dword [web_focus_ctrl], -1
    jne .ab_btns
    cmp byte [web_save_dlg_open], 1
    je .ab_btns
    cmp byte [cursor_blink], 1
    jne .ab_btns
    mov eax, [web_url_cursor]
    sub eax, [web_url_hscroll]
    shl eax, 3
    add eax, [cli_x]
    add eax, 90
    mov ebx, [cli_y]
    add ebx, WB_ADDR_Y + 5
    mov ecx, 2
    mov edx, 16
    mov esi, COL_BLACK
    call gfx_fill_rect

.ab_btns:
    ; [v] dropdown, [X] clear, [Go]
    mov eax, [wb_addr_w]
    add eax, 76
    mov ecx, 20
    mov esi, str_wb_btn_dd
    call web_draw_abtn
    add eax, 22
    mov ecx, 20
    mov esi, str_wb_btn_x
    call web_draw_abtn
    add eax, 22
    mov ecx, 32
    mov esi, str_wb_btn_go
    call web_draw_abtn

    popad
    ret

web_draw_abtn:
    pushad
    add eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, WB_ADDR_Y + 2
    mov edx, 22
    push esi
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    pop esi
    add eax, 6
    add ebx, 3
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; Links / Favorites Bar (y=78..100)
; ----------------------------------------------------------------------------
web_draw_favbar:
    pushad
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, WB_FAV_Y
    mov ecx, [cli_w]
    mov esi, [thm_bevel_hi]
    call gfx_hline
    add ebx, WB_FAV_H - 1
    mov esi, [thm_bevel_lo]
    call gfx_hline

    add eax, 6
    mov ebx, [cli_y]
    add ebx, WB_FAV_Y + 3
    mov esi, str_wb_fv_lbl
    mov edi, [thm_accent]
    call gfx_draw_string

    mov eax, 56
    mov ecx, 42
    mov esi, str_wb_fv0
    call web_draw_fchip
    mov eax, 102
    mov ecx, 72
    mov esi, str_wb_fv1
    call web_draw_fchip
    mov eax, 178
    mov ecx, 66
    mov esi, str_wb_fv2
    call web_draw_fchip
    mov eax, 248
    mov ecx, 38
    mov esi, str_wb_fv3
    call web_draw_fchip
    mov eax, 290
    mov ecx, 66
    mov esi, str_wb_fv4
    call web_draw_fchip
    mov eax, 360
    mov ecx, 50
    mov esi, str_wb_fv5
    call web_draw_fchip
    mov eax, 414
    mov ecx, 50
    mov esi, str_wb_fv6
    call web_draw_fchip
    mov eax, 468
    mov ecx, 42
    mov esi, str_wb_fv7
    call web_draw_fchip
    popad
    ret

web_draw_fchip:
    pushad
    add eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, WB_FAV_Y + 2
    mov edx, 18
    push esi
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    mov edi, 3
    call gfx_bevel_95
    pop esi
    add eax, 5
    add ebx, 1
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; Inline Find-in-Page Bar (conditional, 24px)
; ----------------------------------------------------------------------------
web_draw_find_bar:
    pushad
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, [wb_find_y_rel]
    mov ecx, [cli_w]
    mov edx, WB_FIND_H
    mov esi, [thm_frame]
    call gfx_fill_rect
    add eax, 8
    add ebx, 4
    mov esi, str_wb_fnd_lbl
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 56
    mov ebx, [cli_y]
    add ebx, [wb_find_y_rel]
    add ebx, 1
    mov ecx, 180
    mov edx, 22
    mov esi, web_find_buf
    mov edi, UI_LD_LIGHT
    cmp byte [web_find_focus], 1
    jne .fb_draw
    or edi, UI_LD_FOCUSED
.fb_draw:
    call ui_line_draw

    mov eax, 242
    mov ecx, 44
    mov esi, str_wb_fnd_nxt
    call web_draw_fbtn
    mov eax, 290
    mov ecx, 44
    mov esi, str_wb_fnd_prv
    call web_draw_fbtn
    mov eax, 340
    mov ecx, 24
    mov esi, str_wb_btn_x
    call web_draw_fbtn

    ; Match counter
    mov eax, [cli_x]
    add eax, 376
    mov ebx, [cli_y]
    add ebx, [wb_find_y_rel]
    add ebx, 4
    mov esi, web_num_tmp
    push eax
    mov eax, [web_find_cnt]
    mov edi, web_num_tmp
    call fmt_dec
    pop eax
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 28
    mov esi, str_wb_fnd_hits
    call gfx_draw_string
    popad
    ret

web_draw_fbtn:
    pushad
    add eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, [wb_find_y_rel]
    add ebx, 2
    mov edx, 20
    push esi
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    pop esi
    add eax, 6
    add ebx, 2
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; 16px Authentic Win95 Vertical Scrollbar ([▲], Track, 3D Thumb, [▼])
; ----------------------------------------------------------------------------
web_draw_scrollbar:
    pushad
    mov eax, [web_vp_x]
    add eax, [web_vp_w]
    sub eax, WB_SB_W
    mov ebx, [web_vp_y]
    mov ecx, WB_SB_W
    mov edx, [web_vp_h]
    ; Track
    mov esi, [thm_bevel_mid_hi]
    call gfx_fill_rect
    mov esi, [thm_bevel_lo]
    call gfx_vline

    ; Top arrow button [▲]
    push eax
    push ebx
    mov edx, 16
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 4
    add ebx, 6
    mov esi, [thm_btn_fg]
    mov ecx, 8
    add ebx, 3
    call gfx_hline
    inc eax
    dec ebx
    mov ecx, 6
    call gfx_hline
    inc eax
    dec ebx
    mov ecx, 4
    call gfx_hline
    inc eax
    dec ebx
    mov ecx, 2
    call gfx_hline
    pop ebx
    pop eax

    ; Bottom arrow button [▼]
    push eax
    push ebx
    add ebx, [web_vp_h]
    sub ebx, 16
    mov edx, 16
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 4
    add ebx, 6
    mov esi, [thm_btn_fg]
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
    pop ebx
    pop eax

    ; Proportional 3D thumb inside track
    mov ecx, [web_vp_h]
    sub ecx, 32
    cmp ecx, 20
    jbe .done
    mov [wb_sb_track_h], ecx
    mov edx, [web_content_h]
    cmp edx, [web_vp_h]
    jbe .full_th
    mov eax, ecx
    imul eax, [web_vp_h]
    xor edx, edx
    div dword [web_content_h]
    cmp eax, 20
    jae .th_ok
    mov eax, 20
.th_ok:
    mov [wb_sb_thumb_h], eax
    mov eax, [web_scroll_y]
    mov esi, ecx
    sub esi, [wb_sb_thumb_h]
    imul eax, esi
    mov esi, [web_content_h]
    sub esi, [web_vp_h]
    test esi, esi
    jz .full_th
    xor edx, edx
    div esi
    mov ebx, [web_vp_y]
    add ebx, 16
    add ebx, eax
    mov edx, [wb_sb_thumb_h]
    jmp .draw_th
.full_th:
    mov ebx, [web_vp_y]
    add ebx, 16
    mov edx, [wb_sb_track_h]
.draw_th:
    mov [wb_sb_thumb_y], ebx
    mov eax, [web_vp_x]
    add eax, [web_vp_w]
    sub eax, WB_SB_W
    mov ecx, WB_SB_W
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; 4-Pane Win95 Status Bar (20px bottom)
; ----------------------------------------------------------------------------
web_draw_status_bar:
    pushad
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, WB_STATUS_H
    mov ecx, [cli_w]
    mov edx, WB_STATUS_H
    mov esi, [thm_frame]
    call gfx_fill_rect

    ; Pane widths: P1 = w - 260, P2 = 96, P3 = 82, P4 = 82
    mov edx, [cli_w]
    sub edx, 260
    cmp edx, 120
    jge .p1w
    mov edx, 120
.p1w:
    mov [wb_st_p1w], edx

    ; Pane 1: hover URL preview / page title / status
    push eax
    push ebx
    mov ecx, edx
    sub ecx, 2
    mov edx, WB_STATUS_H - 2
    inc ebx
    mov edi, 2
    call gfx_bevel_95
    add eax, 5
    add ebx, 1
    mov ecx, [wb_st_p1w]
    shr ecx, 3
    sub ecx, 2
    mov edi, [thm_btn_fg]
    mov esi, web_hover_buf
    mov edx, [web_hover_idx]
    test edx, edx
    js .p1_st
    cmp edx, [web_link_cnt]
    jae .p1_st
    imul esi, edx, WEB_LINK_SZ
    add esi, web_links
    push ecx
    push eax
    push ebx
    mov eax, [esi + 16]
    mov ecx, [esi + 20]
    cmp ecx, 68
    jbe .hvcp
    mov ecx, 68
.hvcp:
    mov esi, eax
    mov edi, web_hover_buf
    mov dword [edi], '->  '
    add edi, 4
    rep movsb
    mov byte [edi], 0
    pop ebx
    pop eax
    pop ecx
    mov esi, web_hover_buf
    mov edi, [thm_accent]
    jmp .p1_dr
.p1_st:
    mov esi, http_status_str
.p1_dr:
    call gfx_draw_string_trunc
    pop ebx
    pop eax

    ; Pane 2: Progress meter / CACHE / READY / OFFLINE
    add eax, [wb_st_p1w]
    push eax
    push ebx
    mov ecx, 94
    mov edx, WB_STATUS_H - 2
    inc ebx
    mov edi, 2
    call gfx_bevel_95
    cmp byte [web_loading], 1
    jne .p2_txt
    ; 8-segment blue/cyan Win95 progress bar
    mov ecx, [web_load_pct]
    shr ecx, 4                          ; 0..6
    inc ecx
    cmp ecx, 8
    jbe .p2_sg
    mov ecx, 8
.p2_sg:
    add eax, 4
    add ebx, 3
.p2_l:
    push ecx
    mov ecx, 8
    mov edx, 12
    mov esi, [thm_accent]
    call gfx_fill_rect
    pop ecx
    add eax, 10
    dec ecx
    jnz .p2_l
    jmp .p2_d
.p2_txt:
    add eax, 6
    add ebx, 1
    mov esi, str_wb_p2_rdy
    mov edi, [thm_btn_fg]
    cmp byte [web_from_cache], 1
    jne .p2_off
    mov esi, str_wb_p2_cache
    mov edi, [thm_accent]
    jmp .p2_dr
.p2_off:
    cmp byte [web_offline_mode], 1
    jne .p2_dr
    mov esi, str_wb_p2_off
    mov edi, 0x00FF6040
.p2_dr:
    call gfx_draw_string
.p2_d:
    pop ebx
    pop eax

    ; Pane 3: Security Zone ([TLS1.3] / HTTP / Local / About)
    add eax, 96
    push eax
    push ebx
    mov ecx, 80
    mov edx, WB_STATUS_H - 2
    inc ebx
    mov edi, 2
    call gfx_bevel_95
    add eax, 6
    add ebx, 1
    mov esi, str_wb_z_about
    mov edi, [thm_btn_fg]
    cmp byte [web_last_proto], 1
    jne .z2
    mov esi, str_wb_z_local
    jmp .zd
.z2: cmp byte [web_last_proto], 2
    jne .z3
    mov esi, str_wb_z_http
    jmp .zd
.z3: cmp byte [web_last_proto], 3
    jne .zd
    mov esi, str_wb_z_tls
    mov edi, 0x0000A040
.zd:
    call gfx_draw_string
    pop ebx
    pop eax

    ; Pane 4: IMG:N count
    add eax, 82
    mov ecx, 80
    mov edx, WB_STATUS_H - 2
    inc ebx
    mov edi, 2
    call gfx_bevel_95
    add eax, 6
    add ebx, 1
    mov esi, str_wb_p4_img
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    add eax, 32
    push eax
    mov eax, [web_img_loaded_cnt]
    mov edi, web_num_tmp
    call fmt_dec
    pop eax
    mov esi, web_num_tmp
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    add eax, 20
    mov esi, str_wb_p4_js1
    mov edi, 0x0000A040
    cmp byte [web_js_enabled], 1
    je .p4_jsd
    mov esi, str_wb_p4_js0
    mov edi, COL_DKGRAY
.p4_jsd:
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; Floating Overlays: Pull-Down Menus, Address Dropdown, Save Modal
; ----------------------------------------------------------------------------
web_draw_popup_menu:
    pushad
    call web_get_menu_info              ; EAX=rel_x, ESI=table_ptr, ECX=count
    mov [wb_mn_cnt], ecx
    mov [wb_mn_ptr], esi
    add eax, [cli_x]
    mov [wb_mn_x], eax
    mov ebx, [cli_y]
    add ebx, WB_MENU_H
    mov [wb_mn_y], ebx
    mov edx, ecx
    imul edx, 22
    add edx, 6
    mov [wb_mn_h], edx
    mov ecx, 176
    ; Shadow + beveled menu frame
    call gfx_draw_window_shadow
    mov esi, [thm_menu_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95

    xor ecx, ecx
.ml:
    cmp ecx, [wb_mn_cnt]
    jae .done
    mov esi, [wb_mn_ptr]
    mov esi, [esi + ecx*4]
    mov eax, [wb_mn_x]
    add eax, 3
    mov ebx, [wb_mn_y]
    add ebx, 3
    imul edx, ecx, 22
    add ebx, edx
    cmp ecx, [web_menu_hover]
    jne .nm
    push ecx
    push esi
    mov ecx, 170
    mov edx, 20
    mov esi, [thm_menu_hl_bg]
    call gfx_fill_rect
    pop esi
    pop ecx
    mov edi, [thm_menu_hl_fg]
    jmp .dt
.nm:
    mov edi, [thm_menu_fg]
.dt:
    add eax, 6
    add ebx, 2
    call gfx_draw_string
    inc ecx
    jmp .ml
.done:
    popad
    ret

web_get_menu_info:
    mov al, [web_active_menu]
    cmp al, WEB_MENU_PAGE
    jne .m2
    mov eax, 6
    mov esi, wb_menu_page_tbl
    mov ecx, 5
    ret
.m2: cmp al, WEB_MENU_EDIT
    jne .m3
    mov eax, 48
    mov esi, wb_menu_edit_tbl
    mov ecx, 3
    ret
.m3: cmp al, WEB_MENU_GO
    jne .m4
    mov eax, 90
    mov esi, wb_menu_go_tbl
    mov ecx, 5
    ret
.m4: cmp al, WEB_MENU_FAVS
    jne .m5
    mov eax, 120
    mov esi, wb_menu_favs_tbl
    mov ecx, 3
    ret
.m5: cmp al, WEB_MENU_TOOLS
    jne .m6
    mov eax, 200
    mov esi, wb_menu_tools_tbl
    mov ecx, 6
    ret
.m6:
    mov eax, 250
    mov esi, wb_menu_opts_tbl
    mov ecx, 5
    ret

web_draw_addr_dropdown:
    pushad
    mov eax, [cli_x]
    add eax, 74
    mov ebx, [cli_y]
    add ebx, WB_ADDR_Y + WB_ADDR_H
    mov ecx, [wb_addr_w]
    mov edx, [web_hist_cnt]
    cmp edx, 8
    jbe .cnt_ok
    mov edx, 8
.cnt_ok:
    mov [wb_dd_cnt], edx
    test edx, edx
    jz .done
    imul edx, 20
    add edx, 4
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_BLACK
    call gfx_rect_outline

    xor ecx, ecx
.l:
    cmp ecx, [wb_dd_cnt]
    jae .done
    mov esi, [web_hist_cnt]
    dec esi
    sub esi, ecx
    imul esi, WEB_HIST_SZ
    add esi, web_hist_buf
    push eax
    push ebx
    add eax, 4
    imul edx, ecx, 20
    add ebx, edx
    add ebx, 2
    push ecx
    mov ecx, [wb_addr_vis_ch]
    mov edi, COL_BLACK
    call gfx_draw_string_trunc
    pop ecx
    pop ebx
    pop eax
    inc ecx
    jmp .l
.done:
    popad
    ret

web_draw_save_dialog:
    pushad
    mov eax, [cli_w]
    sub eax, 300
    shr eax, 1
    add eax, [cli_x]
    mov [wb_dlg_x], eax
    mov ebx, [cli_h]
    sub ebx, 128
    shr ebx, 1
    add ebx, [cli_y]
    mov [wb_dlg_y], ebx
    mov ecx, 300
    mov edx, 128
    call gfx_draw_window_shadow
    mov esi, [thm_frame]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95

    ; Titlebar
    push eax
    push ebx
    add eax, 3
    add ebx, 3
    mov ecx, 294
    mov edx, 20
    mov esi, [thm_title_act]
    mov edi, [thm_title_act2]
    call gfx_hgradient_rect
    add eax, 6
    add ebx, 2
    mov esi, str_wb_sv_title
    mov edi, [thm_title_fg]
    call gfx_draw_string
    pop ebx
    pop eax

    add eax, 14
    add ebx, 32
    mov esi, str_wb_sv_lbl
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    ; Filename box (unified ui_line_draw with clip + caret)
    add ebx, 20
    mov ecx, 272
    mov edx, 22
    mov esi, web_save_fn
    mov edi, UI_LD_LIGHT | UI_LD_FOCUSED
    call ui_line_draw

    ; Optional message
    cmp dword [web_save_msg_ptr], 0
    je .btns
    mov eax, [wb_dlg_x]
    add eax, 14
    mov ebx, [wb_dlg_y]
    add ebx, 78
    mov esi, [web_save_msg_ptr]
    mov edi, [thm_accent]
    call gfx_draw_string

.btns:
    ; [Save] & [Cancel]
    mov eax, [wb_dlg_x]
    add eax, 70
    mov ebx, [wb_dlg_y]
    add ebx, 96
    mov ecx, 72
    mov edx, 22
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 18
    add ebx, 3
    mov esi, str_wb_tb_save
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    mov eax, [wb_dlg_x]
    add eax, 158
    mov ebx, [wb_dlg_y]
    add ebx, 96
    mov ecx, 72
    mov edx, 22
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 12
    add ebx, 3
    mov esi, str_wb_sv_cancel
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; Input Handlers: web_handle_click, web_handle_hover, web_handle_key
; ----------------------------------------------------------------------------
web_handle_click:
    ; EAX = client-relative X, EBX = client-relative Y
    pushad
    ; 0. JS Alert Modal?
    cmp byte [web_js_alert_open], 1
    jne .chk_save_modal
    add eax, [cli_x]
    add ebx, [cli_y]
    mov byte [web_js_alert_open], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_save_modal:
    ; 1. Save Dialog modal?
    cmp byte [web_save_dlg_open], 1
    jne .chk_menu_open
    add eax, [cli_x]
    add ebx, [cli_y]
    mov ecx, [wb_dlg_x]
    add ecx, 70
    mov edx, [wb_dlg_y]
    add edx, 96
    cmp ebx, edx
    jl .done
    add edx, 22
    cmp ebx, edx
    jg .done
    cmp eax, ecx
    jl .done
    add ecx, 72
    cmp eax, ecx
    jg .sv_chk_can
    call web_save_page_to_hackfs
    jnc .sv_stay
    mov byte [web_save_dlg_open], 0
.sv_stay:
    mov byte [gui_full_dirty], 1
    jmp .done
.sv_chk_can:
    mov ecx, [wb_dlg_x]
    add ecx, 158
    cmp eax, ecx
    jl .done
    add ecx, 72
    cmp eax, ecx
    jg .done
    mov byte [web_save_dlg_open], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_menu_open:
    cmp byte [web_active_menu], WEB_MENU_NONE
    je .chk_addr_dd
    ; Inside open menu?
    mov ecx, [wb_mn_x]
    sub ecx, [cli_x]
    mov edx, [wb_mn_y]
    sub edx, [cli_y]
    cmp eax, ecx
    jl .close_menu
    add ecx, 176
    cmp eax, ecx
    jg .close_menu
    cmp ebx, edx
    jl .close_menu
    add edx, [wb_mn_h]
    cmp ebx, edx
    jg .close_menu
    sub ebx, WB_MENU_H + 3
    js .close_menu
    push eax
    mov eax, ebx
    xor edx, edx
    mov ecx, 22
    div ecx
    mov ecx, eax
    pop eax
    call web_exec_menu_item
    mov byte [web_active_menu], WEB_MENU_NONE
    mov byte [gui_full_dirty], 1
    jmp .done
.close_menu:
    mov byte [web_active_menu], WEB_MENU_NONE
    mov byte [gui_full_dirty], 1
    cmp ebx, WB_MENU_H
    jge .done

.chk_addr_dd:
    cmp byte [web_addr_dd_open], 1
    jne .chk_menu_strip
    mov edx, WB_ADDR_Y + WB_ADDR_H
    cmp ebx, edx
    jl .close_dd
    mov ecx, [wb_dd_cnt]
    imul ecx, 20
    add edx, ecx
    cmp ebx, edx
    jg .close_dd
    cmp eax, 74
    jl .close_dd
    mov ecx, [wb_addr_w]
    add ecx, 74
    cmp eax, ecx
    jg .close_dd
    sub ebx, WB_ADDR_Y + WB_ADDR_H
    mov eax, ebx
    xor edx, edx
    mov ecx, 20
    div ecx
    mov esi, [web_hist_cnt]
    dec esi
    sub esi, eax
    js .close_dd
    imul esi, WEB_HIST_SZ
    add esi, web_hist_buf
    mov byte [web_addr_dd_open], 0
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done
.close_dd:
    mov byte [web_addr_dd_open], 0
    mov byte [gui_full_dirty], 1

.chk_menu_strip:
    cmp ebx, WB_MENU_H
    jge .chk_toolbar
    mov dl, WEB_MENU_PAGE
    cmp eax, 46
    jle .open_m
    mov dl, WEB_MENU_EDIT
    cmp eax, 88
    jle .open_m
    mov dl, WEB_MENU_GO
    cmp eax, 118
    jle .open_m
    mov dl, WEB_MENU_FAVS
    cmp eax, 198
    jle .open_m
    mov dl, WEB_MENU_TOOLS
    cmp eax, 248
    jle .open_m
    mov dl, WEB_MENU_OPTS
    cmp eax, 314
    jle .open_m
    jmp .done
.open_m:
    mov [web_active_menu], dl
    mov dword [web_menu_hover], -1
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_toolbar:
    cmp ebx, WB_TB_Y + WB_TB_H
    jge .chk_addr_bar
    ; Throbber click -> home
    mov ecx, [cli_w]
    sub ecx, 32
    cmp eax, ecx
    jge .tb_home
    cmp eax, 46
    jle .tb_back
    cmp eax, 86
    jle .tb_fwd
    cmp eax, 128
    jle .tb_stop
    cmp eax, 166
    jle .tb_rel
    cmp eax, 210
    jle .tb_home
    cmp eax, 262
    jle .tb_srch
    cmp eax, 306
    jle .tb_favs
    cmp eax, 350
    jle .tb_hist
    cmp eax, 402
    jle .tb_find
    cmp eax, 442
    jle .tb_img
    cmp eax, 482
    jle .tb_src
    cmp eax, 526
    jle .tb_save
    cmp eax, 570
    jle .tb_info
    cmp eax, 624
    jle .tb_mod
    jmp .done
.tb_back:
    cmp byte [web_view_mode], WEB_VIEW_MODERN
    jne .tbb_nat
    xor al, al
    call web_modern_hist
    jmp .done
.tbb_nat:
    call web_hist_go_back
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_fwd:
    cmp byte [web_view_mode], WEB_VIEW_MODERN
    jne .tbf_nat
    mov al, 1
    call web_modern_hist
    jmp .done
.tbf_nat:
    call web_hist_go_fwd
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_stop: mov byte [web_cancelled], 1
    mov byte [web_loading], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_rel:
    cmp byte [web_view_mode], WEB_VIEW_MODERN
    jne .tbr_nat
    mov al, 2
    call web_modern_hist
    jmp .done
.tbr_nat:
    call web_reload_current
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_home: mov esi, web_home_url
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_srch: mov esi, str_web_bkm_srch_u
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_favs: mov esi, str_web_bkm_url
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_hist: mov esi, str_web_hist_url
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_find: xor byte [web_find_open], 1
    mov al, [web_find_open]
    mov [web_find_focus], al
    mov byte [web_url_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_img: xor byte [web_img_enabled], 1
    cmp byte [web_img_enabled], 1
    jne .tbi0
    call web_fetch_page_images
    jmp .tbid
.tbi0: call img_cache_clear
    mov dword [web_img_loaded_cnt], 0
.tbid: mov byte [gui_full_dirty], 1
    jmp .done
.tb_src:
    cmp byte [web_view_mode], WEB_VIEW_SOURCE
    je .tbs0
    mov byte [web_view_mode], WEB_VIEW_SOURCE
    jmp .tbsd
.tbs0: mov byte [web_view_mode], WEB_VIEW_HTML
.tbsd: mov dword [web_scroll_y], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_save: call web_suggest_save_fn
    mov byte [web_save_dlg_open], 1
    mov dword [web_save_msg_ptr], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_info: mov esi, str_web_info_url
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_mod:
    call web_modern_toggle
    jmp .done
    jmp .done

.chk_addr_bar:
    cmp ebx, WB_ADDR_Y + WB_ADDR_H
    jge .chk_favbar
    mov ecx, [wb_addr_w]
    add ecx, 74
    cmp eax, 74
    jl .done
    cmp eax, ecx
    jge .ab_right
    ; Focus Address Bar & place cursor at clicked character
    mov byte [web_url_focus], 1
    mov byte [web_find_focus], 0
    mov dword [web_focus_ctrl], -1
    sub eax, 90
    jge .ab_cx
    xor eax, eax
.ab_cx:
    shr eax, 3
    add eax, [web_url_hscroll]
    cmp eax, [web_url_len]
    jbe .ab_cs
    mov eax, [web_url_len]
.ab_cs:
    mov [web_url_cursor], eax
    mov byte [gui_full_dirty], 1
    jmp .done
.ab_right:
    add ecx, 22
    cmp eax, ecx
    jge .ab_clr
    xor byte [web_addr_dd_open], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.ab_clr:
    add ecx, 22
    cmp eax, ecx
    jge .ab_go
    mov byte [web_url_buf], 0
    mov dword [web_url_len], 0
    mov dword [web_url_cursor], 0
    mov dword [web_url_hscroll], 0
    mov byte [web_url_focus], 1
    mov byte [web_find_focus], 0
    mov dword [web_focus_ctrl], -1
    mov byte [gui_full_dirty], 1
    jmp .done
.ab_go:
    mov esi, web_url_buf
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_favbar:
    cmp byte [web_show_favbar], 1
    jne .chk_find_bar
    cmp ebx, WB_FAV_Y + WB_FAV_H
    jge .chk_find_bar
    cmp eax, 56
    jl .done
    cmp eax, 100
    jle .fv0
    cmp eax, 176
    jle .fv1
    cmp eax, 246
    jle .fv2
    cmp eax, 288
    jle .fv3
    cmp eax, 358
    jle .fv4
    cmp eax, 412
    jle .fv5
    cmp eax, 466
    jle .fv6
    cmp eax, 512
    jle .fv7
    jmp .done
.fv0: mov esi, str_web_home_url
    jmp .fvgo
.fv1: mov esi, str_wb_fv1_u
    jmp .fvgo
.fv2: mov esi, str_wb_fv2_u
    jmp .fvgo
.fv3: mov esi, str_wb_fv3_u
    jmp .fvgo
.fv4: mov esi, str_wb_fv4_u
    jmp .fvgo
.fv5: mov esi, str_web_files_url
    jmp .fvgo
.fv6: mov esi, str_web_cache_url
    jmp .fvgo
.fv7: mov esi, str_web_help_url
.fvgo:
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_find_bar:
    cmp byte [web_find_open], 1
    jne .chk_viewport
    mov edx, [wb_find_y_rel]
    add edx, WB_FIND_H
    cmp ebx, edx
    jge .chk_viewport
    cmp eax, 240
    jge .fb_nxt
    mov byte [web_find_focus], 1
    mov byte [web_url_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.fb_nxt:
    cmp eax, 288
    jge .fb_prv
    call web_find_next
    jmp .done
.fb_prv:
    cmp eax, 336
    jge .fb_x
    call web_find_prev
    jmp .done
.fb_x:
    mov byte [web_find_open], 0
    mov byte [web_find_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_viewport:
    ; Check JS Console drawer clicks (below viewport)
    cmp byte [web_js_console_open], 1
    jne .vp_real
    mov edx, [web_vp_y]
    sub edx, [cli_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jl .vp_real
    mov ecx, edx
    add ecx, WB_CONSOLE_H
    cmp ebx, ecx
    jge .vp_real
    sub ebx, edx                        ; EBX = drawer-relative Y
    cmp ebx, 20
    jge .jsc_body
    ; Header buttons: [Clr] at w-76..w-40, [X] at w-36..w-4
    mov ecx, [cli_w]
    sub ecx, 36
    cmp eax, ecx
    jl .jsc_clr
    mov byte [web_js_console_open], 0
    mov byte [web_js_console_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.jsc_clr:
    sub ecx, 40
    cmp eax, ecx
    jl .done
    call js_console_clear
    mov byte [gui_full_dirty], 1
    jmp .done
.jsc_body:
    cmp ebx, WB_CONSOLE_H - 26
    jl .done
    mov ecx, [cli_w]
    sub ecx, 48
    cmp eax, ecx
    jge .jsc_run
    mov byte [web_js_console_focus], 1
    mov byte [web_url_focus], 0
    mov byte [web_find_focus], 0
    mov dword [web_focus_ctrl], -1
    mov byte [gui_full_dirty], 1
    jmp .done
.jsc_run:
    call web_js_repl_exec
    mov byte [gui_full_dirty], 1
    jmp .done

.vp_real:
    ; Convert to screen coordinates for scrollbar / form controls / links
    add eax, [cli_x]
    add ebx, [cli_y]

    ; Scrollbar hit?
    mov edx, [web_vp_x]
    add edx, [web_vp_w]
    sub edx, WB_SB_W
    cmp eax, edx
    jl .chk_mod_vp
    mov edx, [web_vp_y]
    add edx, 16
    cmp ebx, edx
    jl .sb_up
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    sub edx, 16
    cmp ebx, edx
    jge .sb_dn
    cmp ebx, [wb_sb_thumb_y]
    jl .sb_pu
    add dword [web_scroll_y], 160
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_mod_vp:
    cmp byte [web_view_mode], WEB_VIEW_MODERN
    jne .chk_ctrls
    sub eax, [web_vp_x]
    sub eax, 2
    sub ebx, [web_vp_y]
    sub ebx, 2
    call web_modern_click
    jmp .done
.sb_up:
    cmp dword [web_scroll_y], 36
    jae .su2
    mov dword [web_scroll_y], 0
    jmp .sud
.su2: sub dword [web_scroll_y], 36
.sud: mov byte [gui_full_dirty], 1
    jmp .done
.sb_dn:
    add dword [web_scroll_y], 36
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
    jmp .done
.sb_pu:
    cmp dword [web_scroll_y], 160
    jae .sp2
    mov dword [web_scroll_y], 0
    jmp .sud
.sp2: sub dword [web_scroll_y], 160
    jmp .sud

.chk_ctrls:
    xor ecx, ecx
.cl:
    cmp ecx, [web_ctrl_cnt]
    jae .chk_links
    imul esi, ecx, WEB_CTRL_SZ
    add esi, web_form_ctrls
    cmp eax, [esi + WFC_X1]
    jl .cnx
    cmp eax, [esi + WFC_X2]
    jg .cnx
    cmp ebx, [esi + WFC_Y1]
    jl .cnx
    cmp ebx, [esi + WFC_Y2]
    jg .cnx
    movzx edx, byte [esi + WFC_KIND]
    cmp edx, WFC_SUBMIT
    je .c_sub
    cmp edx, WFC_BUTTON
    je .c_btn
    cmp edx, WFC_RESET
    je .c_rst
    cmp edx, WFC_CHECKBOX
    je .c_chk
    cmp edx, WFC_RADIO
    je .c_rad
    cmp edx, WFC_SELECT
    je .c_sel
    mov [web_focus_ctrl], ecx
    mov byte [web_url_focus], 0
    mov byte [web_find_focus], 0
    mov byte [web_js_console_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.c_btn:
    mov eax, ecx
    call js_dispatch_ctrl_click
    mov byte [gui_full_dirty], 1
    jmp .done
.c_sel:
    call web_cycle_select_opt
    mov eax, ecx
    call js_dispatch_ctrl_change
    mov byte [gui_full_dirty], 1
    jmp .done
.c_sub:
    mov eax, ecx
    call js_dispatch_ctrl_click
    jc .c_sub_d
    movzx eax, byte [esi + WFC_FORM]
    call js_dispatch_form_submit
    jc .c_sub_d
    call web_submit_form
.c_sub_d:
    mov byte [gui_full_dirty], 1
    jmp .done
.c_rst:
    movzx eax, byte [esi + WFC_FORM]
    call web_reset_form
    jmp .done
.c_chk:
    xor byte [esi + WFC_CHK], 1
    mov eax, ecx
    call js_dispatch_ctrl_change
    mov byte [gui_full_dirty], 1
    jmp .done
.c_rad:
    ; Clear sibling radio buttons with same form_id & name
    pushad
    mov bh, [esi + WFC_FORM]
    lea edx, [esi + WFC_NAME]
    xor ecx, ecx
.rd_l:
    cmp ecx, [web_ctrl_cnt]
    jae .rd_d
    imul edi, ecx, WEB_CTRL_SZ
    add edi, web_form_ctrls
    cmp byte [edi + WFC_KIND], WFC_RADIO
    jne .rd_nx
    cmp byte [edi + WFC_FORM], bh
    jne .rd_nx
    push esi
    push edi
    mov esi, edx
    add edi, WFC_NAME
    call web_str_eq_ci
    pop edi
    pop esi
    jnc .rd_nx
    mov byte [edi + WFC_CHK], 0
.rd_nx:
    inc ecx
    jmp .rd_l
.rd_d:
    popad
    mov byte [esi + WFC_CHK], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.cnx:
    inc ecx
    jmp .cl

.chk_links:
    xor ecx, ecx
.ll:
    cmp ecx, [web_link_cnt]
    jae .vp_blur
    imul esi, ecx, WEB_LINK_SZ
    add esi, web_links
    cmp eax, [esi + 0]
    jl .lnx
    cmp eax, [esi + 8]
    jg .lnx
    cmp ebx, [esi + 4]
    jl .lnx
    cmp ebx, [esi + 12]
    jg .lnx
    mov edx, [esi + 16]
    mov ecx, [esi + 20]
    mov esi, edx
    call web_resolve_url
    cmp byte [web_nonnav_kind], 1
    jne .lnk_nav
    mov esi, edx
    add esi, 11
    call js_eval_url
    mov byte [gui_full_dirty], 1
    jmp .done
.lnk_nav:
    cmp byte [web_res_url], 0
    je .done
    mov esi, web_res_url
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done
.lnx:
    inc ecx
    jmp .ll
.vp_blur:
    call js_dispatch_dom_click
    jc .done
    mov byte [web_url_focus], 0
    mov byte [web_find_focus], 0
    mov byte [web_js_console_focus], 0
    mov dword [web_focus_ctrl], -1
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

web_exec_menu_item:
    ; ECX = 0-based index in [web_active_menu]
    mov al, [web_active_menu]
    cmp al, WEB_MENU_PAGE
    je .mp
    cmp al, WEB_MENU_EDIT
    je .me
    cmp al, WEB_MENU_GO
    je .mg
    cmp al, WEB_MENU_FAVS
    je .mf
    cmp al, WEB_MENU_TOOLS
    je .mt
    jmp .mo
.mp:
    cmp ecx, 0
    jne .mp1
    mov esi, web_home_url
    call web_navigate_str
    ret
.mp1: cmp ecx, 1
    jne .mp2
    call web_suggest_save_fn
    mov byte [web_save_dlg_open], 1
    mov dword [web_save_msg_ptr], 0
    ret
.mp2: cmp ecx, 2
    jne .mp3
    mov byte [web_view_mode], WEB_VIEW_SOURCE
    ret
.mp3: cmp ecx, 3
    jne .mp4
    mov esi, str_web_info_url
    call web_navigate_str
    ret
.mp4:
    call web_reload_current
    ret
.me:
    cmp ecx, 0
    jne .me1
    mov esi, web_url_buf
    mov esi, web_url_buf
    call sys_clip_copy_z
    ret
.me1: cmp ecx, 1
    jne .me2
    mov edi, web_url_buf
    mov ebx, web_url_len
    mov edx, web_url_cursor
    mov ecx, WEB_URL_MAX - 1
    xor eax, eax
    call sys_clip_paste_at
    mov byte [web_url_focus], 1
    ret
.me2:
    mov byte [web_find_open], 1
    mov byte [web_find_focus], 1
    mov byte [web_url_focus], 0
    ret
.mg:
    cmp ecx, 0
    jne .mg1
    call web_hist_go_back
    ret
.mg1: cmp ecx, 1
    jne .mg2
    call web_hist_go_fwd
    ret
.mg2: cmp ecx, 2
    jne .mg3
    mov esi, web_home_url
    call web_navigate_str
    ret
.mg3: cmp ecx, 3
    jne .mg4
    mov esi, str_web_hist_url
    call web_navigate_str
    ret
.mg4:
    mov esi, str_web_files_url
    call web_navigate_str
    ret
.mf:
    cmp ecx, 0
    jne .mf1
    call web_add_bookmark
    ret
.mf1: cmp ecx, 1
    jne .mf2
    mov esi, str_web_bkm_url
    call web_navigate_str
    ret
.mf2:
    mov esi, web_url_buf
    mov edi, web_home_url
    mov ecx, 255
    call web_copy_bounded
    ret
.mt:
    cmp ecx, 0
    jne .mt1
    mov esi, str_web_cache_url
    call web_navigate_str
    ret
.mt1: cmp ecx, 1
    jne .mt2
    call web_cache_clear
    ret
.mt2: cmp ecx, 2
    jne .mt3
    call web_cookies_clear
    ret
.mt3:
    cmp ecx, 3
    jne .mt4
    call net_dns_cache_flush
    ret
.mt4:
    cmp ecx, 4
    jne .mt5
    xor byte [web_js_console_open], 1
    mov al, [web_js_console_open]
    mov [web_js_console_focus], al
    ret
.mt5:
    mov esi, str_web_jsdemo_url
    call web_navigate_str
    ret
.mo:
    cmp ecx, 0
    jne .mo1
    xor byte [web_img_enabled], 1
    ret
.mo1: cmp ecx, 1
    jne .mo2
    xor byte [web_paper_mode], 1
    ret
.mo2: cmp ecx, 2
    jne .mo3
    xor byte [web_show_favbar], 1
    ret
.mo3: cmp ecx, 3
    jne .mo4
    xor byte [web_offline_mode], 1
    ret
.mo4:
    xor byte [web_js_enabled], 1
.ret:
    ret

web_handle_hover:
    pushad
    ; Hover inside open menu?
    cmp byte [web_active_menu], WEB_MENU_NONE
    je .hv_link
    mov ecx, [wb_mn_x]
    cmp eax, ecx
    jl .hv_m_no
    add ecx, 176
    cmp eax, ecx
    jg .hv_m_no
    mov ecx, [wb_mn_y]
    cmp ebx, ecx
    jl .hv_m_no
    add ecx, [wb_mn_h]
    cmp ebx, ecx
    jg .hv_m_no
    sub ebx, [wb_mn_y]
    sub ebx, 3
    js .hv_m_no
    push eax
    mov eax, ebx
    xor edx, edx
    mov ecx, 22
    div ecx
    mov edx, eax
    pop eax
    cmp edx, [web_menu_hover]
    je .done
    mov [web_menu_hover], edx
    mov byte [gui_full_dirty], 1
    jmp .done
.hv_m_no:
    cmp dword [web_menu_hover], -1
    je .done
    mov dword [web_menu_hover], -1
    mov byte [gui_full_dirty], 1
    jmp .done

.hv_link:
    mov edx, -1
    cmp byte [web_view_mode], WEB_VIEW_HTML
    jne .cmp
    xor ecx, ecx
.l:
    cmp ecx, [web_link_cnt]
    jae .cmp
    imul esi, ecx, WEB_LINK_SZ
    add esi, web_links
    cmp eax, [esi + 0]
    jl .nx
    cmp eax, [esi + 8]
    jg .nx
    cmp ebx, [esi + 4]
    jl .nx
    cmp ebx, [esi + 12]
    jg .nx
    mov edx, ecx
    jmp .cmp
.nx:
    inc ecx
    jmp .l
.cmp:
    cmp edx, [web_hover_idx]
    je .done
    mov [web_hover_idx], edx
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

web_reload_current:
    pushad
    mov esi, web_url_buf
    mov edi, web_redir_buf
    mov ecx, WEB_URL_MAX - 1
    call web_copy_bounded
    mov byte [web_force_reload], 1
    mov esi, web_redir_buf
    call web_navigate_keep_hist
    mov byte [web_force_reload], 0
    popad
    ret

web_handle_key:
    pushad
    ; 0. JS Alert modal input
    cmp byte [web_js_alert_open], 1
    jne .chk_save_k
    cmp al, 10
    je .al_ok
    cmp al, 27
    je .al_ok
    cmp al, ' '
    jne .done
.al_ok:
    mov byte [web_js_alert_open], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_save_k:
    ; 1. Save Dialog input
    cmp byte [web_save_dlg_open], 1
    jne .chk_esc
    cmp al, 27
    je .sv_esc
    cmp al, 10
    je .sv_go
    mov edi, web_save_fn
    mov ebx, web_save_fn_len
    xor edx, edx
    mov ecx, 28
    xor esi, esi
    call ui_line_key
    jmp .done
.sv_go:
    call web_save_page_to_hackfs
    jnc .sv_stay
    mov byte [web_save_dlg_open], 0
.sv_stay:
    mov byte [gui_full_dirty], 1
    jmp .done
.sv_esc:
    mov byte [web_save_dlg_open], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_esc:
    cmp al, 27
    jne .chk_shortcuts
    mov byte [web_active_menu], WEB_MENU_NONE
    mov byte [web_addr_dd_open], 0
    mov byte [web_find_open], 0
    mov byte [web_find_focus], 0
    mov byte [web_js_console_focus], 0
    mov byte [web_cancelled], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_shortcuts:
    cmp byte [kbd_alt], 1
    jne .chk_ctrl
    cmp al, 0x81                        ; Alt+Left = Back
    je .sc_back
    cmp al, 0x82                        ; Alt+Right = Forward
    je .sc_fwd
    jmp .chk_find_focus
.sc_back: call web_hist_go_back
    jmp .done
.sc_fwd: call web_hist_go_fwd
    jmp .done

.chk_ctrl:
    ; OS-wide Clipboard control codes (PS/2 maps Ctrl+C/X/V -> 0x03/0x18/0x16)
    cmp al, 0x03                        ; Ctrl+C
    je .sc_copy
    cmp al, 0x18                        ; Ctrl+X
    je .sc_cut
    cmp al, 0x16                        ; Ctrl+V
    je .sc_paste
    cmp byte [kbd_ctrl], 1
    jne .chk_find_focus
    cmp al, 0x0A                        ; Ctrl+J
    je .sc_jsc
    cmp al, 0x0C                        ; Ctrl+L
    je .sc_addr
    cmp al, 0x06                        ; Ctrl+F
    je .sc_find
    cmp al, 0x12                        ; Ctrl+R
    je .sc_rel
    cmp al, 0x15                        ; Ctrl+U
    je .sc_src
    cmp al, 0x13                        ; Ctrl+S
    je .sc_save
    cmp al, 0x04                        ; Ctrl+D
    je .sc_fav
    cmp al, 0x08                        ; Ctrl+H
    je .sc_hist
    cmp al, 0x07                        ; Ctrl+G
    je .sc_fnxt
    jmp .chk_find_focus
.sc_copy:
.sc_cut:
.sc_paste:
    ; Route clipboard to the ACTUALLY focused browser field!
    cmp byte [web_js_console_focus], 1
    je .jsc_key
    cmp byte [web_find_focus], 1
    je .fn_key
    cmp dword [web_focus_ctrl], 0
    jge .cf_key_disp
    ; Default: Address Bar
    mov edi, web_url_buf
    mov ebx, web_url_len
    mov edx, web_url_cursor
    mov ecx, WEB_URL_MAX - 1
    xor esi, esi
    call ui_line_key
    cmp al, 0x16
    jne .sc_clip_d
    mov byte [web_url_focus], 1
.sc_clip_d:
    jmp .done
.cf_key_disp:
    mov ecx, [web_focus_ctrl]
    cmp ecx, [web_ctrl_cnt]
    jae .done
    imul edi, ecx, WEB_CTRL_SZ
    add edi, web_form_ctrls
    lea edi, [edi + WFC_VAL]
    xor ebx, ebx
    xor edx, edx
    mov ecx, 90
    xor esi, esi
    call ui_line_key
    jmp .done
.sc_addr: mov byte [web_url_focus], 1
    mov byte [web_find_focus], 0
    mov dword [web_focus_ctrl], -1
    mov byte [gui_full_dirty], 1
    jmp .done
.sc_rel: call web_reload_current
    mov byte [gui_full_dirty], 1
    jmp .done
.sc_find: mov byte [web_find_open], 1
    mov byte [web_find_focus], 1
    mov byte [web_url_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.sc_fnxt: call web_find_next
    jmp .done
.sc_fav: call web_add_bookmark
    mov byte [gui_full_dirty], 1
    jmp .done
.sc_hist: mov esi, str_web_hist_url
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done
.sc_src:
    cmp byte [web_view_mode], WEB_VIEW_SOURCE
    je .sc_src0
    mov byte [web_view_mode], WEB_VIEW_SOURCE
    jmp .sc_srcd
.sc_src0: mov byte [web_view_mode], WEB_VIEW_HTML
.sc_srcd: mov dword [web_scroll_y], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.sc_jsc:
    xor byte [web_js_console_open], 1
    mov al, [web_js_console_open]
    mov [web_js_console_focus], al
    mov byte [web_url_focus], 0
    mov byte [web_find_focus], 0
    mov dword [web_focus_ctrl], -1
    mov byte [gui_full_dirty], 1
    jmp .done
.sc_save: call web_suggest_save_fn
    mov byte [web_save_dlg_open], 1
    mov dword [web_save_msg_ptr], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_find_focus:
    cmp byte [web_js_console_focus], 1
    jne .chk_find_f2
    cmp al, 10
    je .jsc_k_run
.jsc_key:
    mov edi, JS_REPL_BUF
    mov ebx, web_js_repl_len
    xor edx, edx
    mov ecx, 240
    xor esi, esi
    call ui_line_key
    jmp .done
.jsc_k_run:
    call web_js_repl_exec
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_find_f2:
    cmp byte [web_find_focus], 1
    jne .chk_ctrl_focus
    cmp al, 10
    je .fn_go
.fn_key:
    mov edi, web_find_buf
    mov ebx, web_find_len
    xor edx, edx
    mov ecx, 60
    xor esi, esi
    call ui_line_key
    jnc .done
    cmp ah, 1
    jne .done
    call web_find_scan
    jmp .done
.fn_go:
    call web_find_next
    jmp .done

.chk_ctrl_focus:
    cmp byte [web_view_mode], WEB_VIEW_MODERN
    jne .cf_nat
    call web_modern_key
    jmp .done
.cf_nat:
    mov ecx, [web_focus_ctrl]
    test ecx, ecx
    js .chk_nav_keys
    cmp ecx, [web_ctrl_cnt]
    jae .chk_nav_keys
    imul edi, ecx, WEB_CTRL_SZ
    add edi, web_form_ctrls
    cmp al, 10
    je .cf_sub
    cmp al, 9                           ; Tab cycles to next form control
    je .cf_tab
    cmp al, 8
    je .cf_bs
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    mov bl, al                          ; save typed character before str_len!
    push edi
    lea esi, [edi + WFC_VAL]
    call str_len
    pop edi
    cmp eax, 92
    jae .done
    mov [edi + WFC_VAL + eax], bl
    mov byte [edi + WFC_VAL + eax + 1], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.cf_tab:
    mov eax, [web_focus_ctrl]
    inc eax
    cmp eax, [web_ctrl_cnt]
    jb .cft_ok
    xor eax, eax
.cft_ok:
    mov [web_focus_ctrl], eax
    mov byte [gui_full_dirty], 1
    jmp .done
.cf_bs:
    push edi
    lea esi, [edi + WFC_VAL]
    call str_len
    pop edi
    test eax, eax
    jz .done
    mov byte [edi + WFC_VAL + eax - 1], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.cf_sub:
    movzx eax, byte [edi + WFC_FORM]
    call web_submit_form
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_nav_keys:
    cmp al, 0x83                        ; Up Arrow
    je .k_up
    cmp al, 0x84                        ; Down Arrow
    je .k_dn
    cmp al, 0x87                        ; Page Up
    je .k_pu
    cmp al, 0x88                        ; Page Down
    je .k_pd
    cmp byte [web_url_focus], 1
    je .edit_url
    cmp al, ' '
    je .k_pd
    cmp al, 8
    je .sc_back
    jmp .done
.k_up: cmp dword [web_scroll_y], 36
    jae .ku2
    mov dword [web_scroll_y], 0
    jmp .kd
.ku2: sub dword [web_scroll_y], 36
    jmp .kd
.k_dn: add dword [web_scroll_y], 36
    call web_clamp_scroll
    jmp .kd
.k_pu: cmp dword [web_scroll_y], 180
    jae .kp2
    mov dword [web_scroll_y], 0
    jmp .kd
.kp2: sub dword [web_scroll_y], 180
    jmp .kd
.k_pd: add dword [web_scroll_y], 180
    call web_clamp_scroll
.kd: mov byte [gui_full_dirty], 1
    jmp .done

.edit_url:
    cmp al, 0x81                        ; Left
    je .uc_l
    cmp al, 0x82                        ; Right
    je .uc_r
    cmp al, 0x86                        ; Delete
    je .uc_del
    cmp al, 8                           ; Backspace
    je .uc_bs
    cmp al, 10                          ; Enter
    je .uc_go
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    mov ecx, [web_url_len]
    cmp ecx, WEB_URL_MAX - 2
    jae .done
    ; Insert char at [web_url_cursor]
    mov ebx, [web_url_cursor]
    mov esi, web_url_buf
.ins_sh:
    cmp ecx, ebx
    jle .ins_st
    mov dl, [esi + ecx - 1]
    mov [esi + ecx], dl
    dec ecx
    jmp .ins_sh
.ins_st:
    mov [esi + ebx], al
    inc dword [web_url_len]
    mov edx, [web_url_len]
    mov byte [esi + edx], 0
    inc dword [web_url_cursor]
    mov byte [gui_full_dirty], 1
    jmp .done
.uc_l:
    cmp dword [web_url_cursor], 0
    je .done
    dec dword [web_url_cursor]
    mov byte [gui_full_dirty], 1
    jmp .done
.uc_r:
    mov eax, [web_url_cursor]
    cmp eax, [web_url_len]
    jae .done
    inc dword [web_url_cursor]
    mov byte [gui_full_dirty], 1
    jmp .done
.uc_bs:
    cmp dword [web_url_cursor], 0
    je .done
    dec dword [web_url_cursor]
.uc_del:
    mov ebx, [web_url_cursor]
    mov ecx, [web_url_len]
    cmp ebx, ecx
    jae .done
    mov esi, web_url_buf
.del_sh:
    cmp ebx, ecx
    jae .del_d
    mov dl, [esi + ebx + 1]
    mov [esi + ebx], dl
    inc ebx
    jmp .del_sh
.del_d:
    dec dword [web_url_len]
    mov byte [gui_full_dirty], 1
    jmp .done
.uc_go:
    mov esi, web_url_buf
    call web_navigate_str
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

web_cycle_select_opt:
    ; ECX = ctrl index, ESI = ctrl ptr
    pushad
    mov ebx, [esi + WFC_SEL]
    inc ebx
    xor edx, edx                        ; match counter
    xor eax, eax                        ; opt index
    mov ebp, -1                         ; first matching opt ptr
.l:
    cmp eax, [web_opt_cnt]
    jae .wrap
    imul edi, eax, WEB_OPT_SZ
    add edi, web_select_opts
    cmp [edi + WO_CTRL], ecx
    jne .nx
    cmp ebp, -1
    jne .nm
    mov ebp, edi
.nm:
    cmp edx, ebx
    je .pick
    inc edx
.nx:
    inc eax
    jmp .l
.wrap:
    cmp ebp, -1
    je .done
    xor ebx, ebx
    mov edi, ebp
.pick:
    mov [esi + WFC_SEL], ebx
    lea eax, [edi + WO_VAL]
    push esi
    lea edi, [esi + WFC_VAL]
    mov esi, eax
    mov ecx, 63
    call web_copy_bounded
    pop esi
.done:
    popad
    ret

web_find_next:
    cmp dword [web_find_cnt], 0
    je .d
    inc dword [web_find_cur]
    mov eax, [web_find_cur]
    cmp eax, [web_find_cnt]
    jb .ok
    mov dword [web_find_cur], 0
.ok:
    mov eax, [web_find_cur]
    mov eax, [web_find_hits + eax*8 + 4]
    mov [web_scroll_y], eax
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
.d: ret

web_find_prev:
    cmp dword [web_find_cnt], 0
    je .d
    cmp dword [web_find_cur], 0
    ja .dec
    mov eax, [web_find_cnt]
    mov [web_find_cur], eax
.dec:
    dec dword [web_find_cur]
    mov eax, [web_find_cur]
    mov eax, [web_find_hits + eax*8 + 4]
    mov [web_scroll_y], eax
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
.d: ret

web_clamp_scroll:
    push eax
    mov eax, [web_content_h]
    sub eax, [web_vp_h]
    add eax, 24
    test eax, eax
    jns .ok
    xor eax, eax
.ok:
    cmp [web_scroll_y], eax
    jbe .d
    mov [web_scroll_y], eax
.d:
    pop eax
    ret

; ----------------------------------------------------------------------------
; UI State & Labels
; ----------------------------------------------------------------------------
wb_find_y_rel:      dd 100
wb_vp_y_rel:        dd 100
wb_addr_w:          dd 480
wb_addr_vis_ch:     dd 54
wb_sb_track_h:      dd 100
wb_sb_thumb_h:      dd 32
wb_sb_thumb_y:      dd 0
wb_st_p1w:          dd 300
wb_mn_cnt:          dd 0
wb_mn_ptr:          dd 0
wb_mn_x:            dd 0
wb_mn_y:            dd 0
wb_mn_h:            dd 0
wb_dd_cnt:          dd 0
wb_dlg_x:           dd 0
wb_dlg_y:           dd 0

str_wb_m_page:      db "Page", 0
str_wb_m_edit:      db "Edit", 0
str_wb_m_go:        db "Go", 0
str_wb_m_favs:      db "Favorites", 0
str_wb_m_tools:     db "Tools", 0
str_wb_m_opts:      db "Options", 0
str_wb_pill_off:    db "OFFLINE", 0
str_wb_pill_ppr:    db "PAPER", 0

str_wb_tb_back:     db "Back", 0
str_wb_tb_fwd:      db "Fwd", 0
str_wb_tb_stop:     db "Stop", 0
str_wb_tb_rel:      db "Rel", 0
str_wb_tb_home:     db "Home", 0
str_wb_tb_srch:     db "Srch", 0
str_wb_tb_favs:     db "Favs", 0
str_wb_tb_hist:     db "Hist", 0
str_wb_tb_find:     db "Find", 0
str_wb_tb_img1:     db "Img", 0
str_wb_tb_img0:     db "NoI", 0
str_wb_tb_src:      db "Src", 0
str_wb_tb_view:     db "Web", 0
str_wb_tb_save:     db "Save", 0
str_wb_tb_info:     db "Info", 0
str_wb_tb_mod0:     db "Mod", 0
str_wb_tb_mod1:     db "MOD*", 0

str_wb_addr_lbl:    db "Address:", 0
str_wb_btn_dd:      db "v", 0
str_wb_btn_x:       db "X", 0
str_wb_btn_go:      db "Go", 0

str_wb_fv_lbl:      db "Links:", 0
str_wb_fv0:         db "Home", 0
str_wb_fv1:         db "FrogFind", 0
str_wb_fv2:         db "68kNews", 0
str_wb_fv3:         db "DDG", 0
str_wb_fv4:         db "Example", 0
str_wb_fv5:         db "Files", 0
str_wb_fv6:         db "Cache", 0
str_wb_fv7:         db "Help", 0
str_web_bkm_srch_u: db "http://frogfind.com", 0
str_wb_fv1_u:       db "http://frogfind.com", 0
str_wb_fv2_u:       db "http://68k.news", 0
str_wb_fv3_u:       db "https://lite.duckduckgo.com/lite/", 0
str_wb_fv4_u:       db "https://example.com", 0

str_wb_fnd_lbl:     db "Find:", 0
str_wb_fnd_nxt:     db "Next", 0
str_wb_fnd_prv:     db "Prev", 0
str_wb_fnd_hits:    db " hits", 0

str_wb_p2_rdy:      db "READY", 0
str_wb_p2_cache:    db "CACHE", 0
str_wb_p2_off:      db "OFFLINE", 0
str_wb_z_about:     db "About", 0
str_wb_z_local:     db "Local", 0
str_wb_z_http:      db "HTTP", 0
str_wb_z_tls:       db "[TLS1.3]", 0
str_wb_p4_img:      db "IMG:", 0
str_wb_p4_js1:      db "JS", 0
str_wb_p4_js0:      db "--", 0
str_wb_jsc_hdr:     db "JS Console (^J)", 0
str_wb_jsc_clr:     db "Clr", 0
str_wb_jsc_run:     db "Run", 0
str_wb_al_title:    db "JavaScript Alert", 0
str_wb_al_ok:       db "OK", 0

str_wb_sv_title:    db "Save Page As... (HackFS)", 0
str_wb_sv_lbl:      db "Filename:", 0
str_wb_sv_cancel:   db "Cancel", 0

; Pull-down menu string tables
wb_menu_page_tbl:   dd str_wb_mp0, str_wb_mp1, str_wb_mp2, str_wb_mp3, str_wb_mp4
wb_menu_edit_tbl:   dd str_wb_me0, str_wb_me1, str_wb_me2
wb_menu_go_tbl:     dd str_wb_mg0, str_wb_mg1, str_wb_mg2, str_wb_mg3, str_wb_mg4
wb_menu_favs_tbl:   dd str_wb_mf0, str_wb_mf1, str_wb_mf2
wb_menu_tools_tbl:  dd str_wb_mt0, str_wb_mt1, str_wb_mt2, str_wb_mt3, str_wb_mt4, str_wb_mt5
wb_menu_opts_tbl:   dd str_wb_mo0, str_wb_mo1, str_wb_mo2, str_wb_mo3, str_wb_mo4

str_wb_mp0:         db "Home Page", 0
str_wb_mp1:         db "Save Page As...  ^S", 0
str_wb_mp2:         db "View Source      ^U", 0
str_wb_mp3:         db "Page Info", 0
str_wb_mp4:         db "Force Reload     ^R", 0
str_wb_me0:         db "Copy URL", 0
str_wb_me1:         db "Paste URL", 0
str_wb_me2:         db "Find in Page...  ^F", 0
str_wb_mg0:         db "Back        Alt+Left", 0
str_wb_mg1:         db "Forward    Alt+Right", 0
str_wb_mg2:         db "Home", 0
str_wb_mg3:         db "History          ^H", 0
str_wb_mg4:         db "Local Files", 0
str_wb_mf0:         db "Add Favorite     ^D", 0
str_wb_mf1:         db "Manage Favorites", 0
str_wb_mf2:         db "Set Current as Home", 0
str_wb_mt0:         db "Cache / Cookies / DNS", 0
str_wb_mt1:         db "Clear RAM Cache", 0
str_wb_mt2:         db "Clear Cookies", 0
str_wb_mt3:         db "Flush DNS Cache", 0
str_wb_mt4:         db "JS Console       ^J", 0
str_wb_mt5:         db "JS Playground", 0
str_wb_mo0:         db "Toggle Images", 0
str_wb_mo1:         db "Toggle Paper Mode", 0
str_wb_mo2:         db "Toggle Links Bar", 0
str_wb_mo3:         db "Toggle Work Offline", 0
str_wb_mo4:         db "Toggle JavaScript", 0

; ----------------------------------------------------------------------------
; JS Console Drawer & Win95 Alert Modal
; ----------------------------------------------------------------------------
web_js_repl_exec:
    pushad
    cmp dword [web_js_repl_len], 0
    je .d
    mov edi, js_str_tmp_buf
    mov word [edi], '> '
    add edi, 2
    mov esi, JS_REPL_BUF
    mov ecx, 240
    call web_copy_bounded
    mov esi, js_str_tmp_buf
    mov al, 3
    call js_console_log_z
    mov esi, JS_REPL_BUF
    call js_eval_z
    cmp dword [js_err_flag], 0
    jne .clr
    mov esi, js_last_result
    call js_val_to_str
    mov edi, js_str_tmp_buf
    mov dword [edi], '=>  '
    add edi, 3
    lea esi, [eax + JS_STR_DATA]
    mov ecx, 240
    call web_copy_bounded
    mov esi, js_str_tmp_buf
    xor al, al
    call js_console_log_z
.clr:
    mov byte [JS_REPL_BUF], 0
    mov dword [web_js_repl_len], 0
    call js_run_pending_nav
.d: popad
    ret

web_draw_js_console:
    pushad
    mov eax, [web_vp_x]
    mov ebx, [web_vp_y]
    add ebx, [web_vp_h]
    mov ecx, [web_vp_w]
    mov edx, WB_CONSOLE_H
    mov esi, [thm_frame]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95

    ; Header strip
    push eax
    push ebx
    mov edx, 20
    mov esi, [thm_title_act]
    mov edi, [thm_title_act2]
    call gfx_hgradient_rect
    add eax, 6
    add ebx, 2
    mov esi, str_wb_jsc_hdr
    mov edi, [thm_title_fg]
    call gfx_draw_string
    ; [Clr] & [X]
    mov eax, [web_vp_x]
    add eax, [web_vp_w]
    sub eax, 76
    mov ebx, [web_vp_y]
    add ebx, [web_vp_h]
    add ebx, 2
    mov ecx, 36
    mov edx, 16
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 6
    mov esi, str_wb_jsc_clr
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    mov eax, [web_vp_x]
    add eax, [web_vp_w]
    sub eax, 36
    mov ecx, 30
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 10
    mov esi, str_wb_btn_x
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    pop ebx
    pop eax

    ; Log area (4 lines)
    push eax
    push ebx
    add eax, 4
    add ebx, 22
    sub ecx, 8
    mov edx, 72
    mov esi, 0x00081018
    call gfx_fill_rect
    mov edi, 1
    call gfx_bevel_95
    ; Draw last 4 console lines
    mov ecx, [js_con_line_cnt]
    mov edx, 0
    cmp ecx, 4
    jbe .sc_ok
    mov edx, ecx
    sub edx, 4
.sc_ok:
    mov edi, ebx
    add edi, 4
.ll:
    cmp edx, ecx
    jae .ld
    push eax
    push ebx
    push ecx
    push edx
    mov esi, [JS_CONSOLE_IDX + edx*8 + 0]
    mov ebx, [JS_CONSOLE_IDX + edx*8 + 4]
    lea esi, [JS_CONSOLE_BUF + esi]
    mov eax, [web_vp_x]
    add eax, 10
    mov ebp, 0x00D8F4FF
    cmp ebx, 1
    jne .c2
    mov ebp, 0x00FFE040
    jmp .cd
.c2: cmp ebx, 2
    jne .c3
    mov ebp, 0x00FF6060
    jmp .cd
.c3: cmp ebx, 3
    jne .cd
    mov ebp, 0x0060D0FF
.cd:
    mov ebx, edi
    mov ecx, [web_vp_w]
    shr ecx, 3
    sub ecx, 3
    push edi
    mov edi, ebp
    call gfx_draw_string_trunc
    pop edi
    pop edx
    pop ecx
    pop ebx
    pop eax
    add edi, 16
    inc edx
    jmp .ll
.ld:
    pop ebx
    pop eax

    ; REPL input bar via unified ui_line_draw (clipped + tail-scroll + caret!)
    add eax, 4
    add ebx, WB_CONSOLE_H - 26
    mov ecx, [web_vp_w]
    sub ecx, 56
    mov edx, 22
    mov esi, JS_REPL_BUF
    mov edi, UI_LD_LIGHT
    cmp byte [web_js_console_focus], 1
    jne .jr_draw
    or edi, UI_LD_FOCUSED
.jr_draw:
    call ui_line_draw
    ; [Run] button
    mov eax, [web_vp_x]
    add eax, [web_vp_w]
    sub eax, 48
    mov ebx, [web_vp_y]
    add ebx, [web_vp_h]
    add ebx, WB_CONSOLE_H - 26
    mov ecx, 42
    mov edx, 22
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 9
    add ebx, 3
    mov esi, str_wb_jsc_run
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    popad
    ret

web_clear_input:
    cmp byte [web_save_dlg_open], 1
    jne .wci_jsc
    mov byte [web_save_fn], 0
    mov dword [web_save_fn_len], 0
    ret
.wci_jsc:
    cmp byte [web_js_console_focus], 1
    jne .wci_fnd
    mov byte [JS_REPL_BUF], 0
    mov dword [web_js_repl_len], 0
    ret
.wci_fnd:
    cmp byte [web_find_focus], 1
    jne .wci_ctrl
    mov byte [web_find_buf], 0
    mov dword [web_find_len], 0
    ret
.wci_ctrl:
    mov ecx, [web_focus_ctrl]
    test ecx, ecx
    js .wci_url
    cmp ecx, [web_ctrl_cnt]
    jae .wci_url
    imul edi, ecx, WEB_CTRL_SZ
    add edi, web_form_ctrls
    mov byte [edi + WFC_VAL], 0
    ret
.wci_url:
    mov byte [web_url_buf], 0
    mov dword [web_url_len], 0
    mov dword [web_url_cursor], 0
    mov dword [web_url_hscroll], 0
    ret

web_draw_js_alert:
    pushad
    mov eax, [cli_w]
    sub eax, 320
    shr eax, 1
    add eax, [cli_x]
    mov ebx, [cli_h]
    sub ebx, 112
    shr ebx, 1
    add ebx, [cli_y]
    mov ecx, 320
    mov edx, 112
    call gfx_draw_window_shadow
    mov esi, [thm_frame]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    push eax
    push ebx
    add eax, 3
    add ebx, 3
    mov ecx, 314
    mov edx, 20
    mov esi, [thm_title_act]
    mov edi, [thm_title_act2]
    call gfx_hgradient_rect
    add eax, 6
    add ebx, 2
    mov esi, str_wb_al_title
    mov edi, [thm_title_fg]
    call gfx_draw_string
    pop ebx
    pop eax
    push eax
    push ebx
    add eax, 14
    add ebx, 36
    mov esi, JS_ALERT_BUF
    mov ecx, 36
    mov edi, [thm_btn_fg]
    call gfx_draw_string_trunc
    pop ebx
    pop eax
    add eax, 124
    add ebx, 76
    mov ecx, 72
    mov edx, 24
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    add eax, 28
    add ebx, 4
    mov esi, str_wb_al_ok
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    popad
    ret
