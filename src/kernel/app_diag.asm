; ============================================================================
; HackOS Kernel - 4-Tab System Diagnostics App (v0.2)
; ============================================================================
; Tabs: 0=Overview, 1=Pen/WACF, 2=WiFi/Net, 3=PCI Bus
; ============================================================================

diag_handle_click:
    pushad
    ; Check tab bar (y in [0..26)) - 5 tabs
    cmp ebx, 26
    jge .tab_content
    cmp eax, 92
    jl .tab0
    cmp eax, 186
    jl .tab1
    cmp eax, 280
    jl .tab2
    cmp eax, 372
    jl .tab3
    cmp eax, 476
    jl .tab4
    jmp .done

.tab0: mov byte [diag_tab], 0
       mov byte [btn_learn_mode], 0
       mov byte [gui_full_dirty], 1
       jmp .done
.tab1: mov byte [diag_tab], 1
       mov byte [btn_learn_mode], 0
       mov byte [gui_full_dirty], 1
       jmp .done
.tab2: mov byte [diag_tab], 2
       mov byte [btn_learn_mode], 0
       mov byte [gui_full_dirty], 1
       jmp .done
.tab3: mov byte [diag_tab], 3
       mov byte [btn_learn_mode], 0
       mov byte [gui_full_dirty], 1
       jmp .done
.tab4: mov byte [diag_tab], 4
       mov byte [gui_full_dirty], 1
       jmp .done

.tab_content:
    cmp byte [diag_tab], 0
    je .clk_overview
    cmp byte [diag_tab], 1
    je .clk_wacom
    cmp byte [diag_tab], 2
    je .clk_wifi
    cmp byte [diag_tab], 3
    je .clk_pci
    cmp byte [diag_tab], 4
    je .clk_buttons
    jmp .done
.clk_buttons:
    call diag_buttons_click
    jmp .done

.clk_overview:
    ; Buttons row at y in [318..344)
    cmp ebx, 318
    jl .done
    cmp ebx, 344
    jge .done
    cmp eax, 14
    jl .done
    cmp eax, 126
    jge .chk_reboot
    mov esi, melody_boot
    call sound_play_melody
    jmp .done
.chk_reboot:
    cmp eax, 140
    jl .done
    cmp eax, 224
    jge .done
    ; Pulse i8042 reset line (0xFE)
    cli
    mov al, 0xFE
    out 0x64, al
    hlt
    jmp .done

.clk_wacom:
    ; Calibration buttons row at y in [318..344)
    cmp ebx, 318
    jl .done
    cmp ebx, 344
    jge .done
    cmp eax, 10
    jl .done
    cmp eax, 86
    jge .w_cal
    call wacom_reprobe
    mov byte [gui_full_dirty], 1
    jmp .done
.w_cal:
    cmp eax, 92
    jl .done
    cmp eax, 152
    jge .w_swap
    call wacom_start_calibrate
    jmp .done
.w_swap:
    cmp eax, 158
    jl .done
    cmp eax, 224
    jge .w_fx
    xor byte [pen_swap_xy], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.w_fx:
    cmp eax, 230
    jl .done
    cmp eax, 286
    jge .w_fy
    xor byte [pen_flip_x], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.w_fy:
    cmp eax, 292
    jl .done
    cmp eax, 348
    jge .w_rst
    xor byte [pen_flip_y], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.w_rst:
    cmp eax, 354
    jl .done
    cmp eax, 412
    jge .done
    call wacom_reset_cal
    jmp .done

.clk_wifi:
    ; Row 1: SSID box (x=86..346, y=52..74) and [Clr] (x=352..394)
    cmp ebx, 52
    jl .cw_chk_btn
    cmp ebx, 74
    jge .cw_pass
    cmp eax, 86
    jl .done
    cmp eax, 346
    jge .cw_clr_ssid
    mov byte [diag_wf_focus], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.cw_clr_ssid:
    cmp eax, 352
    jl .done
    cmp eax, 394
    jge .done
    mov byte [wifi_ssid], 0
    mov dword [wifi_ssid_len], 0
    mov byte [diag_wf_focus], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.cw_pass:
    ; Row 2: Pass box (x=86..346, y=80..102) and [Show/Hide] (x=352..406)
    cmp ebx, 80
    jl .done
    cmp ebx, 102
    jge .cw_chk_btn
    cmp eax, 86
    jl .done
    cmp eax, 346
    jge .cw_toggle_pw
    mov byte [diag_wf_focus], 2
    mov byte [gui_full_dirty], 1
    jmp .done
.cw_toggle_pw:
    cmp eax, 352
    jl .done
    cmp eax, 406
    jge .done
    xor byte [diag_wf_show_pw], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.cw_chk_btn:
    ; Action buttons row at y in [110..134)
    cmp ebx, 110
    jl .done
    cmp ebx, 134
    jge .cw_ap_list
    mov byte [diag_wf_focus], 0
    cmp eax, 14
    jl .done
    cmp eax, 148
    jge .wf_scan
    call wifi_apply_and_connect
    mov byte [gui_full_dirty], 1
    jmp .done
.wf_scan:
    cmp eax, 154
    jl .done
    cmp eax, 242
    jge .wf_dhcp
    call pci_scan
    call wifi_init
    call iwi_scan_only
    mov byte [gui_full_dirty], 1
    jmp .done
.wf_dhcp:
    cmp eax, 248
    jl .done
    cmp eax, 304
    jge .wf_chime
    call net_dhcp_acquire
    mov byte [gui_full_dirty], 1
    jmp .done
.wf_chime:
    cmp eax, 310
    jl .done
    cmp eax, 374
    jge .done
    call wifi_test_chime
    jmp .done

.cw_ap_list:
    ; Clickable nearby AP rows: y in [266..366), 5 rows x 20px
    cmp ebx, 266
    jl .wf_unfocus
    cmp ebx, 366
    jge .wf_unfocus
    sub ebx, 266
    mov eax, ebx
    xor edx, edx
    mov ecx, 20
    div ecx                             ; EAX = row index 0..4
    movzx ecx, byte [iwi_ap_count]
    cmp eax, ecx
    jae .wf_unfocus
    ; Copy selected AP SSID -> wifi_ssid and focus Password box
    imul esi, eax, IWI_AP_SZ
    add esi, iwi_ap_list
    mov edi, wifi_ssid
    xor ecx, ecx
.ap_cp:
    lodsb
    mov [edi], al
    inc edi
    test al, al
    jz .ap_cp_d
    inc ecx
    cmp ecx, 32
    jb .ap_cp
    mov byte [edi], 0
.ap_cp_d:
    mov [wifi_ssid_len], ecx
    mov byte [diag_wf_focus], 2
    mov byte [gui_full_dirty], 1
    jmp .done

.wf_unfocus:
    mov byte [diag_wf_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.clk_pci:
    ; Prev/Next buttons at y in [318..344)
    cmp ebx, 318
    jl .done
    cmp ebx, 344
    jge .done
    cmp eax, 14
    jl .done
    cmp eax, 84
    jge .p_next
    cmp dword [pci_page], 0
    je .done
    dec dword [pci_page]
    mov byte [gui_full_dirty], 1
    jmp .done
.p_next:
    cmp eax, 94
    jl .done
    cmp eax, 164
    jge .done
    mov eax, [pci_page]
    inc eax
    imul eax, 12
    cmp eax, [pci_count]
    jae .done
    inc dword [pci_page]
    mov byte [gui_full_dirty], 1

.done:
    popad
    ret

; ----------------------------------------------------------------------------
; draw_client_diag: EAX=cx, EBX=cy, ECX=cw, EDX=ch
; ----------------------------------------------------------------------------
draw_client_diag:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    mov esi, [thm_panel_bg]
    call gfx_fill_rect

    ; Draw tab strip background
    mov edx, 26
    mov esi, [thm_btn_bg]
    call gfx_fill_rect

    ; Draw 5 tabs
    mov edi, 0
    mov esi, str_dt_ov
    mov eax, [cli_x]
    add eax, 2
    mov ecx, 88
    call draw_diag_tab

    mov edi, 1
    mov esi, str_dt_pen
    mov eax, [cli_x]
    add eax, 94
    mov ecx, 90
    call draw_diag_tab

    mov edi, 2
    mov esi, str_dt_wifi
    mov eax, [cli_x]
    add eax, 188
    mov ecx, 90
    call draw_diag_tab

    mov edi, 3
    mov esi, str_dt_pci
    mov eax, [cli_x]
    add eax, 282
    mov ecx, 88
    call draw_diag_tab

    mov edi, 4
    mov esi, str_dt_btn
    mov eax, [cli_x]
    add eax, 374
    mov ecx, 100
    call draw_diag_tab

    ; Horizontal separator under tabs
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, 26
    mov ecx, [cli_w]
    mov esi, [thm_accent]
    call gfx_hline

    ; Dispatch selected tab
    cmp byte [diag_tab], 0
    je draw_diag_overview
    cmp byte [diag_tab], 1
    je draw_diag_wacom
    cmp byte [diag_tab], 2
    je draw_diag_wifi
    cmp byte [diag_tab], 4
    je draw_diag_buttons
    jmp draw_diag_pci

draw_diag_tab:
    pushad
    mov ebx, [cli_y]
    add ebx, 3
    mov edx, 23
    push esi
    movzx ebp, byte [diag_tab]
    cmp ebp, edi
    jne .inactive
    mov esi, [thm_panel_bg]
    call gfx_fill_rect
    mov esi, [thm_accent]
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
    push edi
    xor edi, edi
    call gfx_bevel_rect
    pop edi
    mov edi, [thm_btn_fg]
.txt:
    pop esi
    add eax, 10
    add ebx, 4
    call gfx_draw_string
    popad
    ret

; Helper: draw small labeled button at (cli_x + EAX, cli_y + EBX, ECX x 24, ESI=label)
diag_draw_btn:
    pushad
    add eax, [cli_x]
    add ebx, [cli_y]
    mov edx, 24
    push esi
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    pop esi
    add eax, 8
    add ebx, 4
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; Tab 0: Overview
; ----------------------------------------------------------------------------
draw_diag_overview:
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 40

    mov esi, str_do_hdr
    mov edi, [thm_accent]
    call gfx_draw_string

    add ebx, 24
    mov esi, str_do_cpu
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add ebx, 18
    mov esi, cpu_brand_str
    mov edi, [thm_accent]
    call gfx_draw_string

    add ebx, 24
    mov esi, str_do_feat
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 88
    mov esi, cpu_feat_str
    mov edi, 0x0050E890
    call gfx_draw_string
    pop eax

    ; Display line
    add ebx, 22
    mov esi, str_do_disp
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 88
    push eax
    mov eax, [screen_w]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    call str_len
    pop edx
    lea eax, [edx + eax*8]
    mov esi, str_do_x
    call gfx_draw_string
    add eax, 24
    push eax
    mov eax, [screen_h]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    call str_len
    pop edx
    lea eax, [edx + eax*8]
    mov esi, str_do_at
    call gfx_draw_string
    add eax, 24
    push eax
    mov eax, [fb_bpp]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    call str_len
    pop edx
    lea eax, [edx + eax*8]
    mov esi, str_do_bpp
    call gfx_draw_string
    pop eax

    ; FB + VBE + Pitch
    add ebx, 22
    mov esi, str_do_fb
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 88
    push eax
    mov eax, [fb_addr]
    mov edi, num_buf
    call fmt_hex32
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 96
    mov esi, str_do_vbe
    call gfx_draw_string
    add eax, 40
    push eax
    mov eax, [vbe_mode]
    mov edi, num_buf
    call fmt_hex16
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop eax

    ; RTC Date/Time
    add ebx, 22
    mov esi, str_do_rtc
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 88
    mov esi, cal_date_buf
    call gfx_draw_string
    add eax, 88
    mov esi, cal_clock_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    pop eax

    ; Uptime + PCI count
    add ebx, 22
    mov esi, str_do_up
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 88
    push eax
    mov eax, [uptime_secs]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    call str_len
    pop edx
    lea eax, [edx + eax*8]
    mov esi, str_do_sec
    call gfx_draw_string
    add eax, 56
    mov esi, str_do_pci
    call gfx_draw_string
    add eax, 40
    push eax
    mov eax, [pci_count]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop eax

    ; IRQ counters
    add ebx, 26
    mov esi, str_do_irqs
    mov edi, [thm_accent]
    call gfx_draw_string
    add ebx, 20
    push eax
    mov esi, str_do_pit
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 40
    push eax
    mov eax, [irq_pit_cnt]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 64
    mov esi, str_do_kbd
    call gfx_draw_string
    add eax, 40
    push eax
    mov eax, [irq_kbd_cnt]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop eax

    add ebx, 20
    push eax
    mov esi, str_do_ps2
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 40
    push eax
    mov eax, [irq_ps2_cnt]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 64
    mov esi, str_do_pen
    call gfx_draw_string
    add eax, 40
    push eax
    mov eax, [wacom_irq_count]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop eax

    ; Action buttons
    mov eax, 14
    mov ebx, 318
    mov ecx, 112
    mov esi, str_btn_chime
    call diag_draw_btn

    mov eax, 140
    mov ebx, 318
    mov ecx, 84
    mov esi, str_btn_reboot
    call diag_draw_btn

    popad
    ret

; ----------------------------------------------------------------------------
; Tab 1: Pen / WACF004 Live Diagnostics & Calibration
; ----------------------------------------------------------------------------
draw_diag_wacom:
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 40

    mov esi, str_dw_hdr
    mov edi, [thm_accent]
    call gfx_draw_string

    ; Status
    add ebx, 24
    mov esi, str_dw_stat
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 80
    mov esi, [wacom_status_ptr]
    mov edi, 0x0050E890
    cmp byte [wacom_found], 1
    je .ws_col
    mov edi, 0x00FF5050
.ws_col:
    call gfx_draw_string
    pop eax

    ; Port + Baud
    add ebx, 22
    mov esi, str_dw_port
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 80
    push eax
    movzx eax, word [wacom_port]
    mov edi, num_buf
    call fmt_hex16
    pop eax
    mov esi, num_buf
    call gfx_draw_string
    add eax, 72
    mov esi, str_dw_baud
    call gfx_draw_string
    add eax, 48
    push eax
    mov eax, [wacom_baud]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    call gfx_draw_string
    pop eax

    ; IRQ / Pkts / Errs
    add ebx, 22
    push eax
    mov esi, str_dw_irq
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 40
    push eax
    mov eax, [wacom_irq_count]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    call gfx_draw_string
    add eax, 64
    mov esi, str_dw_pkt
    call gfx_draw_string
    add eax, 48
    push eax
    mov eax, [wacom_pkt_count]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    call gfx_draw_string
    add eax, 64
    mov esi, str_dw_err
    call gfx_draw_string
    add eax, 40
    push eax
    mov eax, [wacom_err_count]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    call gfx_draw_string
    pop eax

    ; Live 9-byte raw hex packet
    add ebx, 24
    mov esi, str_dw_raw
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add ebx, 18
    push eax
    xor ecx, ecx
.hx_loop:
    push eax
    mov al, [wacom_last_raw + ecx]
    mov edi, num_buf
    call fmt_hex8_raw
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 24
    inc ecx
    cmp ecx, 9
    jb .hx_loop
    pop eax

    ; Raw X / Y & Max X / Y
    add ebx, 24
    push eax
    mov esi, str_dw_rxy
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 80
    push eax
    mov eax, [pen_raw_x]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    call gfx_draw_string
    add eax, 56
    push eax
    mov eax, [pen_raw_y]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    call gfx_draw_string
    pop eax

    add ebx, 20
    push eax
    mov esi, str_dw_mxy
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 80
    push eax
    mov eax, [pen_max_x]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    call gfx_draw_string
    add eax, 56
    push eax
    mov eax, [pen_max_y]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    call gfx_draw_string
    pop eax

    ; Flags: RDY / TIP / F1 / ERS
    add ebx, 22
    push eax
    mov esi, str_dw_flg
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 80
    mov edi, 0x0050E890
    cmp byte [pen_in_prox], 1
    je .f_rdy
    mov edi, 0x00708090
.f_rdy:
    mov esi, str_fl_rdy
    call gfx_draw_string
    add eax, 40
    mov edi, 0x00FF2090
    test byte [pen_buttons], 1
    jnz .f_tip
    mov edi, 0x00708090
.f_tip:
    mov esi, str_fl_tip
    call gfx_draw_string
    add eax, 40
    mov edi, 0x00FFFF00
    test byte [pen_buttons], 2
    jnz .f_f1
    mov edi, 0x00708090
.f_f1:
    mov esi, str_fl_f1
    call gfx_draw_string
    add eax, 40
    mov edi, 0x0000F0FF
    cmp byte [pen_eraser], 1
    je .f_er
    mov edi, 0x00708090
.f_er:
    mov esi, str_fl_ers
    call gfx_draw_string
    pop eax

    ; Visual Pressure Bar
    add ebx, 24
    mov esi, str_dw_press
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 80
    mov ecx, 200
    mov edx, 16
    mov esi, 0x0007121A
    call gfx_fill_rect
    mov esi, [thm_accent]
    call gfx_rect_outline

    ; Fill bar width = pen_pressure * 196 / pen_max_press
    push eax
    push ebx
    mov eax, [pen_pressure]
    mov ecx, 196
    mul ecx
    mov ecx, [pen_max_press]
    test ecx, ecx
    jnz .p_div
    mov ecx, 255
.p_div:
    div ecx
    cmp eax, 196
    jbe .p_ok
    mov eax, 196
.p_ok:
    mov ecx, eax
    pop ebx
    pop eax
    test ecx, ecx
    jz .p_num
    push eax
    push ebx
    add eax, 2
    add ebx, 2
    mov edx, 12
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    pop ebx
    pop eax
.p_num:
    add eax, 210
    push eax
    mov eax, [pen_pressure]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    pop eax

    ; Calibration buttons row
    mov eax, 10
    mov ebx, 318
    mov ecx, 76
    mov esi, str_btn_reprobe
    call diag_draw_btn

    mov eax, 92
    mov ebx, 318
    mov ecx, 60
    mov esi, str_btn_calib
    call diag_draw_btn

    mov eax, 158
    mov ebx, 318
    mov ecx, 66
    mov esi, str_btn_swap
    call diag_draw_btn

    mov eax, 230
    mov ebx, 318
    mov ecx, 56
    mov esi, str_btn_fx
    call diag_draw_btn

    mov eax, 292
    mov ebx, 318
    mov ecx, 56
    mov esi, str_btn_fy
    call diag_draw_btn

    mov eax, 354
    mov ebx, 318
    mov ecx, 58
    mov esi, str_btn_rst
    call diag_draw_btn

    popad
    ret

; ----------------------------------------------------------------------------
; diag_handle_key: editable SSID & Password inputs on Tab 2 (WiFi/Net)
; ----------------------------------------------------------------------------
diag_handle_key:
    pushad
    cmp byte [diag_tab], 2
    jne .done
    cmp byte [diag_wf_focus], 0
    je .done

    ; OS-wide Clipboard: Ctrl+C (0x03), Ctrl+X (0x18), Ctrl+V (0x16)
    cmp al, 0x03
    je .clip_copy
    cmp al, 0x18
    je .clip_cut
    cmp al, 0x16
    je .clip_paste

    cmp al, 9                           ; Tab toggles SSID <-> Pass
    je .toggle_focus
    cmp al, 10                          ; Enter: SSID->Pass, Pass->Save & Connect
    je .enter
    cmp al, 8                           ; Backspace
    je .bs
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    jmp .diag_ins_char

.clip_copy:
    mov esi, wifi_ssid
    cmp byte [diag_wf_focus], 2
    jne .cc_go
    mov esi, wifi_pass
.cc_go:
    call sys_clip_copy_z
    jmp .done

.clip_cut:
    cmp byte [diag_wf_focus], 2
    je .cx_pw
    mov esi, wifi_ssid
    call sys_clip_copy_z
    mov byte [wifi_ssid], 0
    mov dword [wifi_ssid_len], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.cx_pw:
    mov esi, wifi_pass
    call sys_clip_copy_z
    mov byte [wifi_pass], 0
    mov dword [wifi_pass_len], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.clip_paste:
    cmp byte [diag_wf_focus], 2
    je .cp_pw
    mov edi, wifi_ssid
    mov ebx, wifi_ssid_len
    mov ecx, 32
    call sys_clip_paste_line
    jmp .done
.cp_pw:
    mov edi, wifi_pass
    mov ebx, wifi_pass_len
    mov ecx, 63
    call sys_clip_paste_line
    jmp .done

.diag_ins_char:

    cmp byte [diag_wf_focus], 1
    jne .app_pw
    mov ecx, [wifi_ssid_len]
    cmp ecx, 32
    jae .done
    mov [wifi_ssid + ecx], al
    inc ecx
    mov byte [wifi_ssid + ecx], 0
    mov [wifi_ssid_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.app_pw:
    mov ecx, [wifi_pass_len]
    cmp ecx, 63
    jae .done
    mov [wifi_pass + ecx], al
    inc ecx
    mov byte [wifi_pass + ecx], 0
    mov [wifi_pass_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done

.bs:
    cmp byte [diag_wf_focus], 1
    jne .bs_pw
    mov ecx, [wifi_ssid_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [wifi_ssid + ecx], 0
    mov [wifi_ssid_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.bs_pw:
    mov ecx, [wifi_pass_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [wifi_pass + ecx], 0
    mov [wifi_pass_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done

.toggle_focus:
    cmp byte [diag_wf_focus], 1
    je .to_pw
    mov byte [diag_wf_focus], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.to_pw:
    mov byte [diag_wf_focus], 2
    mov byte [gui_full_dirty], 1
    jmp .done

.enter:
    cmp byte [diag_wf_focus], 1
    je .to_pw
    mov byte [diag_wf_focus], 0
    call wifi_apply_and_connect
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Tab 2: Wi-Fi Setup & 2915ABG Diagnostics (Interactive)
; ----------------------------------------------------------------------------
draw_diag_wifi:
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 34

    mov esi, str_df_hdr
    mov edi, [thm_accent]
    call gfx_draw_string

    ; SSID row (y=52..74)
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 55
    mov esi, str_df_ssid
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 86
    mov ebx, [cli_y]
    add ebx, 52
    mov ecx, 260
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    cmp byte [diag_wf_focus], 1
    jne .ss_out
    mov esi, [thm_accent]
.ss_out:
    call gfx_rect_outline
    cmp byte [diag_wf_focus], 1
    jne .ss_txt
    push eax
    push ebx
    push ecx
    push edx
    inc eax
    inc ebx
    sub ecx, 2
    sub edx, 2
    mov esi, [thm_accent]
    call gfx_rect_outline
    pop edx
    pop ecx
    pop ebx
    pop eax
.ss_txt:
    push eax
    push ebx
    add eax, 4
    add ebx, 3
    mov esi, wifi_ssid
    mov edi, COL_BLACK
    call gfx_draw_string
    ; Caret
    cmp byte [diag_wf_focus], 1
    jne .ss_noc
    cmp dword [cur_win_active], 1
    jne .ss_noc
    cmp byte [cursor_blink], 1
    jne .ss_noc
    mov edx, [wifi_ssid_len]
    cmp edx, 31
    jbe .ss_cl
    mov edx, 31
.ss_cl:
    lea eax, [eax + edx*8]
    mov ecx, 2
    mov edx, 16
    mov esi, COL_BLACK
    call gfx_fill_rect
.ss_noc:
    pop ebx
    pop eax

    mov eax, 352
    mov ebx, 51
    mov ecx, 42
    mov esi, str_btn_clr
    call diag_draw_btn

    ; Password row (y=80..102)
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 83
    mov esi, str_df_pass
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 86
    mov ebx, [cli_y]
    add ebx, 80
    mov ecx, 260
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    cmp byte [diag_wf_focus], 2
    jne .pw_out
    mov esi, [thm_accent]
.pw_out:
    call gfx_rect_outline
    cmp byte [diag_wf_focus], 2
    jne .pw_txt
    push eax
    push ebx
    push ecx
    push edx
    inc eax
    inc ebx
    sub ecx, 2
    sub edx, 2
    mov esi, [thm_accent]
    call gfx_rect_outline
    pop edx
    pop ecx
    pop ebx
    pop eax
.pw_txt:
    push eax
    push ebx
    add eax, 4
    add ebx, 3
    cmp byte [diag_wf_show_pw], 1
    je .pw_plain
    mov edi, diag_pw_mask_buf
    call wifi_format_masked_pass
    mov esi, diag_pw_mask_buf
    jmp .pw_draw
.pw_plain:
    mov esi, wifi_pass
.pw_draw:
    mov edi, COL_BLACK
    call gfx_draw_string
    ; Caret
    cmp byte [diag_wf_focus], 2
    jne .pw_noc
    cmp dword [cur_win_active], 1
    jne .pw_noc
    cmp byte [cursor_blink], 1
    jne .pw_noc
    mov edx, [wifi_pass_len]
    cmp edx, 30
    jbe .pw_cl
    mov edx, 30
.pw_cl:
    lea eax, [eax + edx*8]
    mov ecx, 2
    mov edx, 16
    mov esi, COL_BLACK
    call gfx_fill_rect
.pw_noc:
    pop ebx
    pop eax

    mov eax, 352
    mov ebx, 79
    mov ecx, 54
    mov esi, str_btn_show
    cmp byte [diag_wf_show_pw], 1
    jne .pw_btn
    mov esi, str_btn_hide
.pw_btn:
    call diag_draw_btn

    ; Action buttons row (y=110..134)
    mov eax, 14
    mov ebx, 110
    mov ecx, 134
    mov esi, str_btn_save_conn
    call diag_draw_btn

    mov eax, 154
    mov ebx, 110
    mov ecx, 88
    mov esi, str_btn_scan_ap
    call diag_draw_btn

    mov eax, 248
    mov ebx, 110
    mov ecx, 56
    mov esi, str_btn_dhcp
    call diag_draw_btn

    mov eax, 310
    mov ebx, 110
    mov ecx, 64
    mov esi, str_btn_chime_s
    call diag_draw_btn

    ; Divider
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 142
    mov ecx, [cli_w]
    sub ecx, 28
    mov esi, [thm_grid_line]
    call gfx_hline

    ; Status lines (y=148..236, 18px spacing)
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 148

    mov esi, str_df_chime
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 84
    mov esi, str_df_fw_ok
    mov edi, 0x0050E890
    cmp dword [BOOTINFO_ADDR + BI_FW_SIZE], 1000
    jae .fw_st_d
    mov esi, str_df_fw_no
    mov edi, 0x00FF5050
.fw_st_d:
    call gfx_draw_string
    pop eax

    add ebx, 18
    mov esi, str_df_crypto
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 84
    mov esi, str_df_cr_ok
    mov edi, 0x0050E890
    cmp byte [wpa2_selftest_ok], 1
    je .cr_st_d
    mov esi, str_df_cr_no
    mov edi, 0x00FF5050
.cr_st_d:
    call gfx_draw_string
    add eax, 210
    mov esi, str_df_tls_ok
    mov edi, 0x0050E890
    cmp byte [tls_selftest_ok], 1
    je .tls_st_d
    mov esi, str_df_tls_no
    mov edi, 0x00FF5050
.tls_st_d:
    call gfx_draw_string
    pop eax

    add ebx, 18
    mov esi, str_df_stage
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 84
    mov esi, [iwi_step_ptr]
    mov edi, 0x0000F0FF
    call gfx_draw_string
    pop eax

    add ebx, 18
    mov esi, str_df_pcirf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 84
    cmp byte [wifi_found], 1
    je .have_wf_hw
    mov esi, [wifi_status_ptr]
    mov edi, 0x00FF5050
    call gfx_draw_string
    jmp .wf_hw_done
.have_wf_hw:
    push eax
    movzx eax, word [wifi_vendor]
    mov edi, num_buf
    call fmt_hex16
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 48
    mov cl, ':'
    mov esi, [thm_panel_fg]
    call gfx_draw_char
    add eax, 8
    push eax
    movzx eax, word [wifi_device]
    mov edi, num_buf
    call fmt_hex16
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 64
    cmp byte [wifi_rf_known], 1
    jne .wf_hw_done
    mov esi, str_df_rf_on
    mov edi, 0x0050E890
    cmp byte [wifi_rf_on], 1
    je .rf_d2
    mov esi, str_df_rf_off
    mov edi, 0x00FF5050
.rf_d2:
    call gfx_draw_string
.wf_hw_done:
    pop eax

    ; IP / GW / active link row
    add ebx, 18
    mov esi, str_df_iplink
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 84
    push eax
    mov eax, [net_my_ip]
    mov edi, num_buf
    call net_fmt_ip
    pop eax
    mov esi, num_buf
    mov edi, 0x0050E890
    call gfx_draw_string
    add eax, 128
    mov esi, str_df_gw_p
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 24
    push eax
    mov eax, [net_gw_ip]
    mov edi, num_buf
    call net_fmt_ip
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    pop eax

    ; Nearby APs section (y=246..366)
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 246
    mov esi, str_df_ap_hdr
    mov edi, [thm_accent]
    call gfx_draw_string

    mov ebx, [cli_y]
    add ebx, 266
    movzx ecx, byte [iwi_ap_count]
    test ecx, ecx
    jnz .draw_aps
    mov eax, [cli_x]
    add eax, 14
    mov esi, str_df_no_aps
    mov edi, 0x007090A0
    call gfx_draw_string
    jmp .wf_hint

.draw_aps:
    cmp ecx, 5
    jbe .ap_cnt_ok
    mov ecx, 5
.ap_cnt_ok:
    xor edx, edx
.ap_row:
    cmp edx, ecx
    jae .wf_hint
    push ecx
    push edx
    mov esi, edx
    imul esi, IWI_AP_SZ
    add esi, iwi_ap_list
    mov eax, [cli_x]
    add eax, 14
    push esi
    mov edi, 0x00E0F0FF
    call gfx_draw_string
    pop esi
    add eax, 268
    push eax
    movzx eax, byte [esi + 38]          ; chan
    mov edi, num_buf
    call fmt_dec
    pop eax
    push esi
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    pop esi
    add eax, 40
    mov edi, 0x0050E890
    cmp byte [esi + 40], 1              ; RSN
    je .ap_wpa
    mov esi, str_ap_open
    mov edi, 0x00FFB800
    jmp .ap_sec_d
.ap_wpa:
    mov esi, str_ap_wpa2
.ap_sec_d:
    call gfx_draw_string
    add ebx, 20
    pop edx
    pop ecx
    inc edx
    jmp .ap_row

.wf_hint:
    ; Live compact association telemetry (y=366)
    call iwi_format_dbg_line
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 366
    mov esi, iwi_dbg_buf
    mov edi, 0x0000F0FF
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 386
    mov esi, str_df_case_hint
    mov edi, 0x007090A0
    call gfx_draw_string

    popad
    ret

; ----------------------------------------------------------------------------
; Tab 3: PCI Bus Enumerator Table
; ----------------------------------------------------------------------------
draw_diag_pci:
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 36

    mov esi, str_dp_hdr
    mov edi, [thm_accent]
    call gfx_draw_string

    add ebx, 20
    mov ecx, [cli_w]
    sub ecx, 28
    mov esi, [thm_grid_line]
    call gfx_hline
    add ebx, 4

    ; Starting index = pci_page * 12
    mov [pci_row_x], eax
    mov [pci_row_y], ebx
    mov edx, [pci_page]
    imul edx, 12
    xor ecx, ecx                        ; rows drawn (max 12)
.row:
    cmp edx, [pci_count]
    jae .rows_done
    cmp ecx, 12
    jae .rows_done

    push ecx
    push edx
    mov ebp, edx
    imul ebp, PCI_ENTRY_SZ
    add ebp, PCI_TABLE_ADDR

    ; Format "BB:SS"
    mov al, [ebp + PE_BUS]
    mov edi, num_buf
    call fmt_hex8_raw
    mov eax, [pci_row_x]
    mov ebx, [pci_row_y]
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    add eax, 16
    mov cl, ':'
    mov esi, [thm_panel_fg]
    call gfx_draw_char

    mov al, [ebp + PE_SLOT]
    mov edi, num_buf
    call fmt_hex8_raw
    mov eax, [pci_row_x]
    add eax, 24
    mov ebx, [pci_row_y]
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; Vendor:Device
    movzx eax, word [ebp + PE_VENDOR]
    mov edi, num_buf
    call fmt_hex16
    mov eax, [pci_row_x]
    add eax, 52
    mov ebx, [pci_row_y]
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string

    movzx eax, word [ebp + PE_DEVICE]
    mov edi, num_buf
    call fmt_hex16
    mov eax, [pci_row_x]
    add eax, 108
    mov ebx, [pci_row_y]
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string

    ; Device friendly name
    mov edi, ebp
    call pci_device_name
    mov eax, [pci_row_x]
    add eax, 168
    mov ebx, [pci_row_y]
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    add dword [pci_row_y], 20
    pop edx
    pop ecx
    inc edx
    inc ecx
    jmp .row

.rows_done:
    mov eax, 14
    mov ebx, 318
    mov ecx, 70
    mov esi, str_btn_prev
    call diag_draw_btn

    mov eax, 94
    mov ebx, 318
    mov ecx, 70
    mov esi, str_btn_next
    call diag_draw_btn

    popad
    ret

; ----------------------------------------------------------------------------
; Diagnostics State & Strings
; ----------------------------------------------------------------------------
diag_tab:       db 0
diag_wf_focus:  db 0
diag_wf_show_pw: db 0
diag_pw_mask_buf: times 36 db 0
pci_page:       dd 0
pci_row_x:      dd 0
pci_row_y:      dd 0

str_dt_ov:      db "Overview", 0
str_dt_pen:     db "Pen/WACF", 0
str_dt_wifi:    db "WiFi/Net", 0
str_dt_pci:     db "PCI Bus", 0
str_dt_btn:     db "Buttons", 0

str_do_hdr:     db "SYSTEM OVERVIEW (LIVE)", 0
str_do_cpu:     db "Processor (CPUID):", 0
str_do_feat:    db "Features:", 0
str_do_disp:    db "Display:", 0
str_do_x:       db " x ", 0
str_do_at:      db " @ ", 0
str_do_bpp:     db "bpp", 0
str_do_fb:      db "FB Addr:", 0
str_do_vbe:     db "VBE:", 0
str_do_rtc:     db "CMOS RTC:", 0
str_do_up:      db "Uptime:", 0
str_do_sec:     db " sec", 0
str_do_pci:     db "PCI:", 0
str_do_irqs:    db "HARDWARE IRQ COUNTERS", 0
str_do_pit:     db "PIT:", 0
str_do_kbd:     db "KBD:", 0
str_do_ps2:     db "PS2:", 0
str_do_pen:     db "PEN:", 0

str_dw_hdr:     db "WACF004 / ISDV4 SERIAL DIGITIZER", 0
str_dw_stat:    db "Status:", 0
str_dw_port:    db "UART:", 0
str_dw_baud:    db "Baud:", 0
str_dw_irq:     db "IRQ:", 0
str_dw_pkt:     db "Pkts:", 0
str_dw_err:     db "Err:", 0
str_dw_raw:     db "Last 9-Byte Raw Packet (Hex):", 0
str_dw_rxy:     db "Raw X/Y:", 0
str_dw_mxy:     db "Max X/Y:", 0
str_dw_flg:     db "Flags:", 0
str_fl_rdy:     db "RDY", 0
str_fl_tip:     db "TIP", 0
str_fl_f1:      db "F1", 0
str_fl_ers:     db "ERS", 0
str_dw_press:   db "Press:", 0

str_df_hdr:      db "WI-FI SETUP & 2915ABG DRIVER", 0
str_df_ssid:     db "SSID:", 0
str_df_pass:     db "Pass:", 0
str_df_chime:    db "Firmware:", 0
str_df_fw_ok:    db "v3.0 OK (191 KB packed)", 0
str_df_fw_no:    db "MISSING ipw2200-bss.fw", 0
str_df_crypto:   db "WPA2:", 0
str_df_cr_ok:    db "PBKDF2+SHA1+AES+CCMP PASS", 0
str_df_cr_no:    db "SELF-TEST FAIL", 0
str_df_tls_ok:   db "TLS1.3:PASS", 0
str_df_tls_no:   db "TLS1.3:FAIL", 0
str_df_stage:    db "2915ABG:", 0
str_df_pcirf:    db "PCI/RF:", 0
str_df_iplink:   db "IP/GW:", 0
str_df_gw_p:     db "gw:", 0
str_lk_wifi:     db "(WiFi)", 0
str_lk_e1k:      db "(e1000)", 0
str_lk_none:     db "(None)", 0
str_df_ap_hdr:   db "NEARBY WI-FI APs (CLICK TO SELECT)", 0
str_df_no_aps:   db "Click [Scan APs] or run 'wifi scan' on X41.", 0
str_ap_wpa2:     db "WPA2", 0
str_ap_open:     db "OPEN", 0
str_df_case_hint: db "Note: SSID is case-sensitive (e.g. Barnlink).", 0
str_btn_clr:     db "Clr", 0
str_btn_show:    db "Show", 0
str_btn_hide:    db "Hide", 0
str_btn_save_conn: db "Save & Connect", 0
str_btn_scan_ap: db "Scan APs", 0
str_btn_dhcp:    db "DHCP", 0
str_btn_chime_s: db "Chime", 0
str_btn_connwf:  db "Connect WiFi", 0
str_df_on:      db "ENABLED (PC Speaker)", 0
str_df_hw:      db "DETECTED WI-FI HARDWARE", 0
str_df_id:      db "PCI ID:", 0
str_df_bar0:    db "BAR0:", 0
str_df_irq:     db "IRQ:", 0
str_df_rf:      db "RF Switch:", 0
str_df_rf_on:   db "RADIO ON", 0
str_df_rf_off:  db "HW RF-KILL OFF", 0
str_df_reg:     db "HW SREV:", 0
str_df_hint:    db "Run on X41 Tablet to probe Wi-Fi.", 0
str_df_eth:     db "WIRED ETHERNET", 0
str_df_eth_none: db "No Ethernet controller found", 0

str_dp_hdr:     db "B:S    VEND   DEV    DEVICE", 0

str_btn_chime:  db "Test Chime", 0
str_btn_reboot: db "Reboot", 0
str_btn_reprobe: db "ReProbe", 0
str_btn_calib:   db "Calib", 0
str_df_e1k_up:   db "Intel e1000: UP (10.0.2.15)", 0
str_btn_swap:   db "SwapXY", 0
str_btn_fx:     db "FlipX", 0
str_btn_fy:     db "FlipY", 0
str_btn_rst:    db "Reset", 0
str_btn_rescan: db "Re-Scan", 0
str_btn_prev:   db "Prev", 0
str_btn_next:   db "Next", 0
