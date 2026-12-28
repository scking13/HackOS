; ============================================================================
; HackOS Kernel - 4-Tab System Diagnostics App (v0.2)
; ============================================================================
; Tabs: 0=Overview, 1=Pen/WACF, 2=WiFi/Net, 3=PCI Bus
; ============================================================================

diag_handle_click:
    pushad
    ; Check tab bar (y in [0..26)) - 6 tabs
    cmp ebx, 26
    jge .tab_content
    cmp eax, 87
    jl .tab0
    cmp eax, 173
    jl .tab1
    cmp eax, 259
    jl .tab2
    cmp eax, 337
    jl .tab3
    cmp eax, 415
    jl .tab4
    cmp eax, 500
    jl .tab5
    jmp .done

.tab0: mov byte [diag_tab], 0
       mov byte [btn_learn_mode], 0
       call disk_mgr_disarm
       mov byte [gui_full_dirty], 1
       jmp .done
.tab1: mov byte [diag_tab], 1
       mov byte [btn_learn_mode], 0
       call disk_mgr_disarm
       mov byte [gui_full_dirty], 1
       jmp .done
.tab2: mov byte [diag_tab], 2
       mov byte [btn_learn_mode], 0
       call disk_mgr_disarm
       mov byte [gui_full_dirty], 1
       jmp .done
.tab3: mov byte [diag_tab], 3
       mov byte [btn_learn_mode], 0
       call disk_mgr_disarm
       mov byte [gui_full_dirty], 1
       jmp .done
.tab4: mov byte [diag_tab], 4
       call disk_mgr_disarm
       mov byte [gui_full_dirty], 1
       jmp .done
.tab5: mov byte [diag_tab], 5
       mov byte [btn_learn_mode], 0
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
    cmp byte [diag_tab], 5
    je .clk_disks
    jmp .done
.clk_buttons:
    call diag_buttons_click
    jmp .done
.clk_disks:
    call diag_disks_click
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
    call sound_play_boot_ambient
    jmp .done
.chk_reboot:
    cmp eax, 140
    jl .done
    cmp eax, 224
    jge .chk_disks_btn
    ; Pulse i8042 reset line (0xFE)
    cli
    mov al, 0xFE
    out 0x64, al
    hlt
    jmp .done
.chk_disks_btn:
    cmp eax, 236
    jl .done
    cmp eax, 348
    jge .chk_ota_btn
    mov byte [diag_tab], 5
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_ota_btn:
    cmp eax, 360
    jl .done
    cmp eax, 476
    jge .done
    call ota_do_update
    mov byte [gui_full_dirty], 1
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
    ; Prev/Next buttons docked to bottom: y in [cli_h - 46 .. cli_h - 20)
    mov ecx, [cli_h]
    sub ecx, 46
    cmp ebx, ecx
    jl .done
    add ecx, 26
    cmp ebx, ecx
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
    jge .p_rescan
    mov eax, [pci_page]
    inc eax
    imul eax, 12
    cmp eax, [pci_count]
    jae .done
    inc dword [pci_page]
    mov byte [gui_full_dirty], 1
    jmp .done
.p_rescan:
    cmp eax, 174
    jl .done
    cmp eax, 276
    jge .done
    call usb_rescan_all
    call disk_mgr_scan_all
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

    ; Draw 6 tabs
    mov edi, 0
    mov esi, str_dt_ov
    mov eax, [cli_x]
    add eax, 2
    mov ecx, 84
    call draw_diag_tab

    mov edi, 1
    mov esi, str_dt_pen
    mov eax, [cli_x]
    add eax, 88
    mov ecx, 84
    call draw_diag_tab

    mov edi, 2
    mov esi, str_dt_wifi
    mov eax, [cli_x]
    add eax, 174
    mov ecx, 84
    call draw_diag_tab

    mov edi, 3
    mov esi, str_dt_pci
    mov eax, [cli_x]
    add eax, 260
    mov ecx, 76
    call draw_diag_tab

    mov edi, 4
    mov esi, str_dt_btn
    mov eax, [cli_x]
    add eax, 338
    mov ecx, 76
    call draw_diag_tab

    mov edi, 5
    mov esi, str_dt_dsk
    mov eax, [cli_x]
    add eax, 416
    mov ecx, 82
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
    cmp byte [diag_tab], 5
    je draw_diag_disks
    jmp draw_diag_pci

draw_diag_tab:
    push eax
    push edi
    push ebp
    sub eax, [cli_x]
    movzx ebp, byte [diag_tab]
    cmp ebp, edi
    mov edi, 0
    jne .dt_go
    mov edi, 1
.dt_go:
    call ui_draw_tab
    pop ebp
    pop edi
    pop eax
    ret

; Helper: draw small labeled button at (cli_x + EAX, cli_y + EBX, ECX x 24, ESI=label)
diag_draw_btn:
    push edx
    push edi
    mov edx, 24
    xor edi, edi
    call ui_draw_btn
    pop edi
    pop edx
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

    ; Compact storage summary line
    add ebx, 28
    push eax
    mov esi, str_do_disk
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 56
    mov edi, dm_line_buf
    movzx eax, byte [ata_drive_count]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_do_d_cnt
    call copy_z_adv
    cmp byte [fs_mounted], 1
    jne .ov_no_mnt
    mov esi, str_do_d_mnt
    call copy_z_adv
    mov al, [fs_mounted_drive]
    call dm_fmt_drive_tag
    mov esi, str_do_d_op
    call copy_z_adv
    mov eax, [ata_size_mb]
    call dm_fmt_size_mb
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_do_d_cl
    call copy_z_adv
    jmp .ov_d_go
.ov_no_mnt:
    mov esi, str_do_d_none
    call copy_z_adv
.ov_d_go:
    mov byte [edi], 0
    pop eax
    push eax
    add eax, 56
    mov esi, dm_line_buf
    mov edi, [thm_accent]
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

    mov eax, 236
    mov ebx, 318
    mov ecx, 112
    mov esi, str_btn_dskmgr
    call diag_draw_btn

    mov eax, 360
    mov ebx, 318
    mov ecx, 116
    mov esi, str_btn_ota
    call diag_draw_btn

    ; Compact OTA Update Status Panel (y=352..412)
    mov eax, 14
    mov ebx, 352
    mov ecx, [cli_w]
    sub ecx, 28
    mov edx, 60
    call ui_draw_panel

    mov eax, [cli_x]
    add eax, 22
    mov ebx, [cli_y]
    add ebx, 357
    mov esi, str_do_osboot
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 72
    mov esi, str_do_osver
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 128
    mov esi, str_do_slot_pri
    mov edi, 0x0050E890
    cmp dword [BOOTINFO_ADDR + BI_BOOT_SLOT], 1
    jne .ov_slot_ok
    mov esi, str_do_slot_bak
    mov edi, 0x00FFB800
.ov_slot_ok:
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 22
    mov ebx, [cli_y]
    add ebx, 375
    mov esi, str_do_ota_url
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 72
    mov esi, ota_url_buf
    mov ecx, [cli_w]
    sub ecx, 124
    shr ecx, 3
    cmp ecx, 20
    jge .ou_ok
    mov ecx, 20
.ou_ok:
    mov edi, [thm_panel_fg]
    call gfx_draw_string_trunc

    mov eax, [cli_x]
    add eax, 22
    mov ebx, [cli_y]
    add ebx, 393
    mov esi, str_do_ota_st
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 72
    mov esi, ota_status_buf
    mov edi, [thm_accent]
    cmp byte [ota_status_lvl], 1
    jne .ost_w
    mov edi, 0x0050E890
    jmp .ost_d
.ost_w:
    cmp byte [ota_status_lvl], 2
    jne .ost_e
    mov edi, 0x00FFB800
    jmp .ost_d
.ost_e:
    cmp byte [ota_status_lvl], 3
    jne .ost_d
    mov edi, 0x00FF5050
.ost_d:
    mov ecx, [cli_w]
    sub ecx, 124
    shr ecx, 3
    cmp ecx, 20
    jge .os_mc_ok
    mov ecx, 20
.os_mc_ok:
    call gfx_draw_string_trunc

    ; v0.21 telemetry below OTA box (USB devs/ctrls, Dirty/Full blits, Async jobs)
    mov edi, dm_line_buf
    mov esi, str_do_usb
    call copy_z_adv
    movzx eax, byte [usb_dev_cnt]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], '/'
    inc edi
    movzx eax, byte [usb_ctrl_cnt]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_do_blit
    call copy_z_adv
    mov eax, [gfx_dirty_blits]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], '/'
    inc edi
    mov eax, [gfx_full_blits]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_do_async
    call copy_z_adv
    mov eax, [async_net_total_done]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 16
    mov ebx, [cli_y]
    add ebx, 422
    mov esi, dm_line_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string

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
    cmp byte [diag_tab], 5
    jne .dhk_wf
    call diag_disks_key
    jmp .done
.dhk_wf:
    cmp byte [diag_tab], 2
    jne .done
    cmp byte [diag_wf_focus], 0
    je .done
    cmp al, 27                          ; Esc unfocuses Wi-Fi fields
    je .esc
    cmp al, 9                           ; Tab toggles SSID <-> Pass
    je .toggle_focus
    cmp al, 10                          ; Enter: SSID->Pass, Pass->Save & Connect
    je .enter
    cmp byte [diag_wf_focus], 2
    je .key_pw
    mov edi, wifi_ssid
    mov ebx, wifi_ssid_len
    xor edx, edx
    mov ecx, 32
    xor esi, esi
    call ui_line_key
    jmp .done
.key_pw:
    mov edi, wifi_pass
    mov ebx, wifi_pass_len
    xor edx, edx
    mov ecx, 63
    xor esi, esi
    call ui_line_key
    jmp .done
.esc:
    mov byte [diag_wf_focus], 0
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

diag_clear_input:
    cmp byte [diag_wf_focus], 1
    jne .dci_pw
    mov byte [wifi_ssid], 0
    mov dword [wifi_ssid_len], 0
    ret
.dci_pw:
    cmp byte [diag_wf_focus], 2
    jne .dci_d
    mov byte [wifi_pass], 0
    mov dword [wifi_pass_len], 0
.dci_d:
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
    mov esi, wifi_pass
    mov edi, UI_LD_LIGHT
    cmp byte [diag_wf_show_pw], 1
    je .pw_no_mask
    or edi, UI_LD_PASSWORD
.pw_no_mask:
    cmp byte [diag_wf_focus], 2
    jne .pw_draw_go
    or edi, UI_LD_FOCUSED
.pw_draw_go:
    call ui_line_draw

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
; Tab 3: PCI Bus & USB Controllers / Devices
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

    ; Starting index = pci_page * 8 (leave bottom 160px for USB panel)
    mov [pci_row_x], eax
    mov [pci_row_y], ebx
    mov edx, [pci_page]
    imul edx, 8
    xor ecx, ecx                        ; rows drawn (max 8)
.row:
    cmp edx, [pci_count]
    jae .rows_done
    cmp ecx, 8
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

    add dword [pci_row_y], 18
    pop edx
    pop ecx
    inc edx
    inc ecx
    jmp .row

.rows_done:
    ; --- USB Controllers & Devices Panel ---
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, 198
    mov eax, [cli_x]
    add eax, 14
    mov ecx, [cli_w]
    sub ecx, 28
    mov esi, [thm_grid_line]
    call gfx_hline
    add ebx, 6
    mov esi, str_du_hdr
    mov edi, [thm_accent]
    call gfx_draw_string
    add ebx, 18
    mov [pci_row_y], ebx

    ; List active controllers (max 2 lines)
    xor ecx, ecx
.uc_l:
    cmp cl, [usb_ctrl_cnt]
    jae .uc_done
    cmp ecx, 2
    jae .uc_done
    push ecx
    mov eax, ecx
    shl eax, 5
    lea ebp, [USB_CTRLS_ADDR + eax]
    mov edi, term_tmp_line
    mov esi, str_du_uhci
    cmp byte [ebp + UC_IS_EHCI], 1
    jne .uc_t
    mov esi, str_du_ehci
.uc_t:
    call copy_z_adv
    mov word [edi], '0'
    mov al, cl
    add [edi], al
    inc edi
    mov byte [edi], ' '
    inc edi
    movzx eax, word [ebp + UC_VID]
    call fmt_hex16
    add edi, 6
    mov byte [edi], ':'
    inc edi
    movzx eax, word [ebp + UC_PID]
    call fmt_hex16
    add edi, 6
    mov byte [edi], ' '
    inc edi
    cmp byte [ebp + UC_IS_EHCI], 1
    je .uc_b0
    mov esi, str_du_io
    call copy_z_adv
    movzx eax, word [ebp + UC_IO_BASE]
    call fmt_hex16
    add edi, 6
    jmp .uc_pr
.uc_b0:
    mov esi, str_du_bar0
    call copy_z_adv
    mov eax, [ebp + UC_BAR0]
    call fmt_hex32
    add edi, 10
.uc_pr:
    mov byte [edi], 0
    mov eax, [pci_row_x]
    mov ebx, [pci_row_y]
    mov esi, term_tmp_line
    mov edi, 0x0050E890
    call gfx_draw_string
    add dword [pci_row_y], 16
    pop ecx
    inc ecx
    jmp .uc_l
.uc_done:

    ; List enumerated USB devices (max 5 lines)
    xor ecx, ecx
    xor edx, edx                        ; drawn count
.ud_l:
    cmp ecx, USB_MAX_DEVS
    jae .ud_done
    cmp edx, 5
    jae .ud_done
    mov eax, ecx
    shl eax, 6
    lea ebp, [USB_DEVS_ADDR + eax]
    cmp byte [ebp + UD_PRESENT], 1
    jne .ud_nx
    push ecx
    push edx
    mov edi, term_tmp_line
    mov byte [edi], '#'
    inc edi
    mov al, cl
    add al, '0'
    mov [edi], al
    inc edi
    mov dword [edi], ' U0 '
    mov al, [ebp + UD_UHCI_SLOT]
    add [edi + 2], al
    add edi, 4
    mov word [edi], 'P0'
    mov al, [ebp + UD_PORT]
    add [edi + 1], al
    add edi, 2
    mov dword [edi], ' FS '
    cmp byte [ebp + UD_LOW_SPEED], 1
    jne .ud_sp
    mov byte [edi + 1], 'L'
.ud_sp:
    add edi, 4
    movzx eax, word [ebp + UD_VID]
    call fmt_hex16
    add edi, 6
    mov byte [edi], ':'
    inc edi
    movzx eax, word [ebp + UD_PID]
    call fmt_hex16
    add edi, 6
    mov byte [edi], ' '
    inc edi
    mov al, [ebp + UD_KIND]
    cmp al, USB_KIND_MSC
    jne .uk1
    mov esi, str_du_msc
    jmp .uk_go
.uk1: cmp al, USB_KIND_HID_KBD
    jne .uk2
    mov esi, str_du_kbd
    jmp .uk_go
.uk2: cmp al, USB_KIND_HID_MOUSE
    jne .uk3
    mov esi, str_du_mou
    jmp .uk_go
.uk3: cmp al, USB_KIND_HID_PAD
    jne .uk4
    mov esi, str_du_pad
    jmp .uk_go
.uk4: cmp al, USB_KIND_BT_HCI
    jne .uk_unk
    mov esi, str_du_bt
    jmp .uk_go
.uk_unk:
    mov esi, str_du_unk
.uk_go:
    call copy_z_adv
    mov byte [edi], 0
    mov eax, [pci_row_x]
    mov ebx, [pci_row_y]
    mov esi, term_tmp_line
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add dword [pci_row_y], 16
    pop edx
    pop ecx
    inc edx
.ud_nx:
    inc ecx
    jmp .ud_l
.ud_done:
    test edx, edx
    jnz .usb_btns
    mov eax, [pci_row_x]
    mov ebx, [pci_row_y]
    mov esi, str_du_none
    mov edi, 0x008090A0
    call gfx_draw_string

.usb_btns:
    mov ebx, [cli_h]
    sub ebx, 46
    mov eax, 14
    mov ecx, 70
    mov esi, str_btn_prev
    call diag_draw_btn

    mov eax, 94
    mov ecx, 70
    mov esi, str_btn_next
    call diag_draw_btn

    mov eax, 174
    mov ecx, 102
    mov esi, str_btn_rusb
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
str_dt_pci:     db "PCI/USB", 0
str_du_hdr:     db "USB CONTROLLERS & DEVICES", 0
str_du_uhci:    db "UHCI", 0
str_du_ehci:    db "EHCI", 0
str_du_io:      db "IO=", 0
str_du_bar0:    db "BAR0=", 0
str_du_msc:     db "Mass Storage", 0
str_du_kbd:     db "HID Keyboard", 0
str_du_mou:     db "HID Mouse", 0
str_du_pad:     db "HID Gamepad", 0
str_du_bt:      db "BT HCI", 0
str_du_unk:     db "USB/Hub", 0
str_du_none:    db "(No USB devices enumerated - click Rescan USB)", 0
str_btn_rusb:   db "Rescan USB", 0
str_dt_btn:     db "Buttons", 0
str_dt_dsk:     db "Disks", 0
str_do_disk:    db "Disks:", 0
str_do_usb:     db "USB: ", 0
str_do_blit:    db "  Blit(D/F): ", 0
str_do_async:   db "  Async: ", 0
str_do_d_cnt:   db " connected  |  ", 0
str_do_d_mnt:   db "Mounted ", 0
str_do_d_op:    db " (", 0
str_do_d_cl:    db " FAT32)", 0
str_do_d_none:  db "No volume mounted", 0
str_btn_dskmgr:  db "Disk Manager", 0
str_btn_ota:     db "OTA Update", 0
str_do_osboot:   db "OS Boot:", 0
str_do_osver:    db "HackOS ", HACKOS_VERSION, 0
str_do_slot_pri: db "[Primary]", 0
str_do_slot_bak: db "[FALLBACK .BAK]", 0
str_do_ota_url:  db "OTA URL:", 0
str_do_ota_st:   db "OTA:", 0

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

str_btn_chime:  db "Boot Sound", 0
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
