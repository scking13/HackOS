; ============================================================================
; HackOS Kernel - Extensible Terminal App (v0.3)
; ============================================================================
; Scrollback at TERM_BUF_ADDR: 32 lines x 64 bytes
;   byte 0:    color index (0=white, 1=cyan, 2=green, 3=amber, 4=red)
;   bytes 1..63: NUL-terminated text
; Extensible commands live in term_cmd_table: { name_ptr, handler_ptr, help_ptr }
; ============================================================================

TERM_MAX_LINES  equ 32
TERM_LINE_SZ    equ 64
TERM_VISIBLE    equ 17
TERM_IN_MAX     equ 52

term_init:
    pushad
    call term_clear
    mov esi, str_tm_ban1
    mov al, 1
    call term_print
    mov esi, str_tm_ban2
    mov al, 2
    call term_print
    mov esi, str_tm_ban3
    mov al, 0
    call term_print
    mov byte [term_in_buf], 0
    mov dword [term_in_len], 0
    mov byte [term_last_cmd], 0
    popad
    ret

term_clear:
    pushad
    mov edi, TERM_BUF_ADDR
    xor eax, eax
    mov ecx, (TERM_MAX_LINES * TERM_LINE_SZ) / 4
    rep stosd
    mov dword [term_line_cnt], 0
    popad
    ret

; Append line ESI with color AL (0..4) to scrollback
term_print:
    pushad
    mov ecx, [term_line_cnt]
    cmp ecx, TERM_MAX_LINES
    jb .write
    ; Scroll up by 1 line
    push esi
    push eax
    mov esi, TERM_BUF_ADDR + TERM_LINE_SZ
    mov edi, TERM_BUF_ADDR
    mov ecx, ((TERM_MAX_LINES - 1) * TERM_LINE_SZ) / 4
    rep movsd
    pop eax
    pop esi
    mov ecx, TERM_MAX_LINES - 1
    mov [term_line_cnt], ecx

.write:
    mov edi, ecx
    imul edi, TERM_LINE_SZ
    add edi, TERM_BUF_ADDR
    mov [edi], al
    inc edi
    mov edx, TERM_LINE_SZ - 2
.cp:
    lodsb
    test al, al
    jz .end
    mov [edi], al
    inc edi
    dec edx
    jnz .cp
.end:
    mov byte [edi], 0
    inc dword [term_line_cnt]
    popad
    ret

; Live repaint during blocking ping probes
term_live_flush:
    pushad
    call gui_render_scene
    call gfx_present_full
    popad
    ret

; Handle keyboard char in AL
term_handle_key:
    pushad
    cmp al, 8                           ; Backspace
    je .bs
    cmp al, 10                          ; Enter
    je .exec
    cmp al, 0x83                        ; Up Arrow -> recall last command
    je .recall
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done

    mov ecx, [term_in_len]
    cmp ecx, TERM_IN_MAX - 1
    jae .done
    mov [term_in_buf + ecx], al
    inc ecx
    mov byte [term_in_buf + ecx], 0
    mov [term_in_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done

.bs:
    mov ecx, [term_in_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [term_in_buf + ecx], 0
    mov [term_in_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done

.recall:
    mov esi, term_last_cmd
    mov edi, term_in_buf
    xor ecx, ecx
.rc:
    lodsb
    mov [edi], al
    inc edi
    test al, al
    jz .rc_done
    inc ecx
    jmp .rc
.rc_done:
    mov [term_in_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done

.exec:
    ; Echo prompt + command
    mov edi, term_tmp_line
    mov esi, str_tm_prompt
    call copy_z_adv
    mov esi, term_in_buf
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 1
    call term_print

    ; Save last non-empty command
    cmp dword [term_in_len], 0
    je .clr_in
    mov esi, term_in_buf
    mov edi, term_last_cmd
    call copy_z_adv
    mov byte [edi], 0

    call term_dispatch

.clr_in:
    mov byte [term_in_buf], 0
    mov dword [term_in_len], 0
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Match command word against extensible term_cmd_table
term_dispatch:
    pushad
    mov esi, term_in_buf
.skip_sp:
    cmp byte [esi], ' '
    jne .got_cmd
    inc esi
    jmp .skip_sp
.got_cmd:
    cmp byte [esi], 0
    je .done

    ; Split arg pointer
    mov [term_arg_ptr], esi
.find_sp:
    mov al, [esi]
    test al, al
    jz .no_arg
    cmp al, ' '
    je .got_sp
    inc esi
    jmp .find_sp
.got_sp:
    inc esi
    cmp byte [esi], ' '
    je .got_sp
    mov [term_arg_ptr], esi
    jmp .search
.no_arg:
    mov dword [term_arg_ptr], str_empty

.search:
    mov ebx, term_cmd_table
.tbl_loop:
    mov edi, [ebx + 0]                  ; name_ptr
    test edi, edi
    jz .unknown
    mov esi, term_in_buf
.sk2:
    cmp byte [esi], ' '
    jne .cmp_start
    inc esi
    jmp .sk2
.cmp_start:
    call str_icmp_eq
    jnc .next_cmd
    ; Found! Call handler
    mov esi, [term_arg_ptr]
    call [ebx + 4]
    jmp .done
.next_cmd:
    add ebx, 12
    jmp .tbl_loop

.unknown:
    mov esi, str_tm_unk
    mov al, 4
    call term_print
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Built-in Terminal Commands
; ----------------------------------------------------------------------------
cmd_help:
    mov esi, str_tm_help_hdr
    mov al, 1
    call term_print
    mov ebx, term_cmd_table
.l:
    cmp dword [ebx + 0], 0
    je .d
    mov edi, term_tmp_line
    mov byte [edi], ' '
    mov byte [edi + 1], ' '
    add edi, 2
    mov esi, [ebx + 0]
    call copy_z_adv
    mov byte [edi], ' '
    mov byte [edi + 1], '-'
    mov byte [edi + 2], ' '
    add edi, 3
    mov esi, [ebx + 8]
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    xor al, al
    call term_print
    add ebx, 12
    jmp .l
.d:
    ret

cmd_clear:
    call term_clear
    ret

cmd_echo:
    mov al, 0
    call term_print
    ret

cmd_chime:
    mov esi, melody_wifi_ok
    call sound_play_melody
    mov esi, str_tm_chime
    mov al, 2
    call term_print
    ret

cmd_calibrate:
    call wacom_start_calibrate
    ret

cmd_reboot:
    cli
    mov al, 0xFE
    out 0x64, al
    hlt
    ret

cmd_sysinfo:
    mov esi, cpu_brand_str
    mov al, 1
    call term_print
    mov edi, term_tmp_line
    mov esi, str_si_up2
    call copy_z_adv
    mov eax, [uptime_secs]
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov esi, str_si_sec2
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    xor al, al
    call term_print
    mov esi, [wacom_status_ptr]
    mov al, 2
    call term_print
    ret

cmd_pci:
    mov ecx, [pci_count]
    test ecx, ecx
    jz .d
    xor edx, edx
.l:
    cmp edx, ecx
    jae .d
    cmp edx, 12
    jae .d
    mov ebp, edx
    imul ebp, PCI_ENTRY_SZ
    add ebp, PCI_TABLE_ADDR
    mov edi, term_tmp_line
    mov al, [ebp + PE_BUS]
    call fmt_hex8_raw
    add edi, 2
    mov byte [edi], ':'
    inc edi
    mov al, [ebp + PE_SLOT]
    call fmt_hex8_raw
    add edi, 2
    mov byte [edi], ' '
    inc edi
    movzx eax, word [ebp + PE_VENDOR]
    call fmt_hex16
    add edi, 6
    mov byte [edi], ':'
    inc edi
    movzx eax, word [ebp + PE_DEVICE]
    call fmt_hex16
    add edi, 6
    mov byte [edi], ' '
    inc edi
    push edi
    mov edi, ebp
    call pci_device_name
    pop edi
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    xor al, al
    call term_print
    inc edx
    jmp .l
.d:
    ret

cmd_ifconfig:
    call net_has_link
    jnc .no_nic
    mov esi, str_ifc_wifi
    cmp byte [iwi_active], 1
    je .ifc_hdr
    mov esi, str_ifc_up
.ifc_hdr:
    mov al, 2
    call term_print

    mov edi, term_tmp_line
    mov esi, str_ifc_mac
    call copy_z_adv
    mov esi, nic_mac
    call net_fmt_mac
    mov esi, term_tmp_line
    xor al, al
    call term_print

    mov edi, term_tmp_line
    mov esi, str_ifc_ip
    call copy_z_adv
    mov eax, [net_my_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 1
    call term_print

    mov edi, term_tmp_line
    mov esi, str_ifc_gw
    call copy_z_adv
    mov eax, [net_gw_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    xor al, al
    call term_print

    mov edi, term_tmp_line
    mov esi, str_ifc_mask
    call copy_z_adv
    mov eax, [net_mask]
    call net_fmt_ip
    mov esi, term_tmp_line
    xor al, al
    call term_print

    mov edi, term_tmp_line
    mov esi, str_ifc_dns
    call copy_z_adv
    mov eax, [net_dns_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    xor al, al
    call term_print

    mov esi, str_ifc_dh_ok
    cmp byte [dhcp_ok], 1
    je .ifc_dh
    mov esi, str_ifc_dh_no
.ifc_dh:
    mov al, 3
    call term_print

    mov edi, term_tmp_line
    mov esi, str_ifc_txrx
    call copy_z_adv
    mov eax, [nic_tx_cnt]
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov esi, str_ifc_rx
    call copy_z_adv
    mov eax, [nic_rx_cnt]
    call fmt_dec
    mov esi, term_tmp_line
    xor al, al
    call term_print
    ret
.no_nic:
    mov esi, str_ifc_none
    mov al, 4
    call term_print
    ret

cmd_arp:
    mov eax, [net_gw_ip]
    call net_arp_resolve
    jnc .fail
    mov edi, term_tmp_line
    mov eax, [net_gw_ip]
    call net_fmt_ip
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_arp_is
    call copy_z_adv
    mov esi, net_dst_mac
    call net_fmt_mac
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ret
.fail:
    mov esi, str_err_arp
    mov al, 4
    call term_print
    ret

cmd_ping:
    cmp byte [esi], 0
    jne .have_arg
    mov esi, str_ping_usage
    mov al, 3
    call term_print
    ret
.have_arg:
    call net_parse_ipv4
    jc .ip_ok
    push esi
    call net_dns_resolve
    pop esi
    jc .ip_ok
    ; Distinguish DNS failure (contains letter) from malformed IPv4
    push esi
.chk_alpha:
    mov al, [esi]
    test al, al
    jz .bad_ip
    cmp al, 'A'
    jb .ca_nx
    cmp al, 'z'
    ja .ca_nx
    pop esi
    mov esi, str_ping_dnsf
    mov al, 4
    call term_print
    ret
.ca_nx:
    inc esi
    jmp .chk_alpha
.bad_ip:
    pop esi
    mov esi, str_ping_bad
    mov al, 4
    call term_print
    ret
.ip_ok:
    mov [ping_target], eax
    mov dword [ping_recv_cnt], 0

    ; Header: "PING x.x.x.x: 32 bytes"
    mov edi, term_tmp_line
    mov esi, str_ping_hdr
    call copy_z_adv
    mov eax, [ping_target]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    call term_live_flush

    ; Send 4 ICMP Echo probes
    mov dx, 1
.probe:
    push dx
    mov eax, [ping_target]
    call net_ping_once
    jnc .tout

    ; Reply received! EAX=rtt_ms, BL=ttl
    inc dword [ping_recv_cnt]
    push eax
    push ebx
    mov edi, term_tmp_line
    mov esi, str_ping_rep
    call copy_z_adv
    mov eax, [ping_target]
    call net_fmt_ip
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ping_seq
    call copy_z_adv
    movzx eax, word [esp + 8]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ping_ttl
    call copy_z_adv
    pop ebx
    movzx eax, bl
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ping_t
    call copy_z_adv
    pop eax
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ping_ms
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    jmp .next

.tout:
    mov esi, str_ping_tout
    cmp byte [ping_err_code], 2
    jne .t_pr
    mov esi, str_ping_arpt
.t_pr:
    mov al, 4
    call term_print
.next:
    call term_live_flush
    pop dx
    inc dx
    cmp dx, 4
    jbe .probe

    ; Summary line: "4 sent, X recv"
    mov edi, term_tmp_line
    mov esi, str_ping_sum1
    call copy_z_adv
    mov eax, [ping_recv_cnt]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ping_sum2
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 3
    call term_print
    ret

cmd_wifi:
    ; Subcommands: (empty)=status, set <ssid> <pass>, scan, connect
    cmp byte [esi], 0
    je .status

    mov edi, str_ws_set
    call str_icmp_eq
    jc .do_set
    mov edi, str_ws_scan
    call str_icmp_eq
    jc .do_scan
    mov edi, str_ws_conn
    call str_icmp_eq
    jc .do_conn

    mov esi, str_wf_usage
    mov al, 3
    call term_print
    ret

.do_set:
    ; Advance past "set "
    add esi, 3
.sk_s1:
    cmp byte [esi], ' '
    jne .read_ssid
    inc esi
    jmp .sk_s1
.read_ssid:
    cmp byte [esi], 0
    je .set_usage
    mov edi, wifi_ssid
    xor ecx, ecx
.cp_ss:
    mov al, [esi]
    test al, al
    jz .set_usage
    cmp al, ' '
    je .ss_end
    cmp ecx, 32
    jae .ss_skip
    mov [edi], al
    inc edi
    inc ecx
.ss_skip:
    inc esi
    jmp .cp_ss
.ss_end:
    mov byte [edi], 0
    mov [wifi_ssid_len], ecx
    ; Advance past spaces to password (allows spaces inside password!)
.sk_s2:
    cmp byte [esi], ' '
    jne .read_pw
    inc esi
    jmp .sk_s2
.read_pw:
    cmp byte [esi], 0
    je .set_usage
    mov edi, wifi_pass
    xor ecx, ecx
.cp_pw:
    mov al, [esi]
    test al, al
    jz .pw_end
    cmp ecx, 63
    jae .pw_end
    mov [edi], al
    inc edi
    inc ecx
    inc esi
    jmp .cp_pw
.pw_end:
    mov byte [edi], 0
    mov [wifi_pass_len], ecx

    mov esi, str_wf_pbkdf
    mov al, 1
    call term_print
    call term_live_flush
    call wifi_apply_and_connect
    jmp .status

.set_usage:
    mov esi, str_wf_usage
    mov al, 3
    call term_print
    ret

.do_scan:
    mov esi, str_wf_scn
    mov al, 1
    call term_print
    call term_live_flush
    call pci_scan
    call wifi_init
    call iwi_scan_only
    movzx ecx, byte [iwi_ap_count]
    test ecx, ecx
    jnz .list_aps
    mov esi, str_wf_noap
    mov al, 3
    call term_print
    ret
.list_aps:
    xor edx, edx
.al:
    cmp edx, ecx
    jae .al_done
    mov esi, edx
    imul esi, IWI_AP_SZ
    add esi, iwi_ap_list
    push esi
    mov edi, term_tmp_line
    mov byte [edi], ' '
    mov byte [edi + 1], ' '
    add edi, 2
    call copy_z_adv
    mov byte [edi], ' '
    mov byte [edi + 1], 'c'
    mov byte [edi + 2], 'h'
    mov byte [edi + 3], '='
    add edi, 4
    pop esi
    push esi
    movzx eax, byte [esi + 38]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], ' '
    inc edi
    pop esi
    cmp byte [esi + 40], 1
    je .al_wpa
    mov esi, str_ap_open
    jmp .al_sec
.al_wpa:
    mov esi, str_ap_wpa2
.al_sec:
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    inc edx
    jmp .al
.al_done:
    ret

.do_conn:
    mov esi, str_wf_conn
    mov al, 1
    call term_print
    call term_live_flush
    call wifi_apply_and_connect

.status:
    mov edi, term_tmp_line
    mov esi, str_wf_ssid_l
    call copy_z_adv
    mov esi, wifi_ssid
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    mov esi, [iwi_step_ptr]
    mov al, 1
    call term_print
    call iwi_format_dbg_line
    mov esi, iwi_dbg_buf
    mov al, 0
    call term_print
    mov edi, term_tmp_line
    mov esi, str_wf_fw
    call copy_z_adv
    mov eax, [BOOTINFO_ADDR + BI_FW_SIZE]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_wf_bytes
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    xor al, al
    call term_print
    mov esi, str_wf_rf_ok
    cmp byte [iwi_rf_on], 1
    je .wf_r
    mov esi, str_wf_rf_no
.wf_r:
    mov al, 3
    call term_print
    mov esi, str_wf_c_ok
    cmp byte [wpa2_selftest_ok], 1
    je .wf_c
    mov esi, str_wf_c_no
.wf_c:
    mov al, 2
    call term_print
    ret

cmd_dhcp:
    mov esi, str_dhcp_run
    mov al, 1
    call term_print
    call term_live_flush
    call net_dhcp_acquire
    jnc .dh_fail
    mov edi, term_tmp_line
    mov esi, str_ifc_ip
    call copy_z_adv
    mov eax, [net_my_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    mov edi, term_tmp_line
    mov esi, str_dns_lbl
    call copy_z_adv
    mov eax, [net_dns_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ret
.dh_fail:
    mov esi, str_dhcp_fail
    mov al, 4
    call term_print
    ret

cmd_nslookup:
    cmp byte [esi], 0
    jne .ns_go
    mov esi, str_ns_usage
    mov al, 3
    call term_print
    ret
.ns_go:
    call net_dns_resolve
    jnc .ns_fail
    mov edi, term_tmp_line
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ret
.ns_fail:
    mov esi, str_ns_fail
    mov al, 4
    call term_print
    ret

cmd_dns:
    cmp byte [esi], 0
    je .dns_list
    mov edi, str_dns_flush
    call str_icmp_eq
    jnc .dns_query
    call net_dns_cache_flush
    mov esi, str_dns_flushed
    mov al, 2
    call term_print
    ret

.dns_list:
    mov edi, term_tmp_line
    mov esi, str_dns_srv_lbl
    call copy_z_adv
    mov eax, [net_dns_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 1
    call term_print

    xor ecx, ecx
    xor ebx, ebx
.dl_l:
    cmp ecx, DNS_CACHE_MAX
    jae .dl_end
    imul edx, ecx, DNS_CACHE_SZ
    add edx, dns_cache
    cmp byte [edx + 0], 1
    jne .dl_nx
    inc ebx
    push ecx
    push ebx
    mov edi, term_tmp_line
    mov byte [edi], ' '
    mov byte [edi + 1], ' '
    add edi, 2
    lea esi, [edx + 12]
    call copy_z_adv
    mov byte [edi], ' '
    mov byte [edi + 1], '='
    mov byte [edi + 2], ' '
    add edi, 3
    mov eax, [edx + 4]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    pop ebx
    pop ecx
.dl_nx:
    inc ecx
    jmp .dl_l
.dl_end:
    test ebx, ebx
    jnz .dl_ret
    mov esi, str_dns_empty
    mov al, 0
    call term_print
.dl_ret:
    ret

.dns_query:
    call net_dns_resolve
    jnc .dq_fail
    mov edi, term_tmp_line
    call net_fmt_ip
    push esi
    mov esi, term_tmp_line
    call str_len
    add edi, eax
    mov esi, str_dns_tag_live
    cmp byte [dns_last_cached], 1
    jne .dq_t
    mov esi, str_dns_tag_cache
.dq_t:
    call copy_z_adv
    mov byte [edi], 0
    pop esi
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ret
.dq_fail:
    mov edi, term_tmp_line
    mov esi, str_dns_err_pfx
    call copy_z_adv
    movzx eax, byte [dns_last_err]
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dns_rc_lbl
    call copy_z_adv
    movzx eax, byte [dns_last_rcode]
    call fmt_dec
    pop esi
    mov esi, term_tmp_line
    mov al, 4
    call term_print
    ret

cmd_browse:
    cmp byte [esi], 0
    je .open_only
    call web_navigate_str
.open_only:
    mov edi, WIN_WEB
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    ret

; ----------------------------------------------------------------------------
; HackFS Disk & File Commands (v0.6)
; ----------------------------------------------------------------------------
cmd_diskinfo:
    mov edi, term_tmp_line
    mov esi, str_dk_ata_l
    call copy_z_adv
    mov esi, ata_model_str
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 1
    call term_print

    mov edi, term_tmp_line
    mov esi, str_dk_sz_l
    call copy_z_adv
    mov eax, [ata_size_mb]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dk_mb_l
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    xor al, al
    call term_print

    mov esi, str_dk_mnt_y
    mov al, 2
    cmp byte [fs_mounted], 1
    je .di_d
    mov esi, str_dk_mnt_n
    mov al, 3
.di_d:
    call term_print
    ret

cmd_format:
    mov edi, str_fmt_yes
    call str_icmp_eq
    jc .do_fmt
    mov esi, str_fmt_warn
    mov al, 3
    call term_print
    ret
.do_fmt:
    call fs_format
    jnc .fmt_e
    mov esi, str_fmt_ok
    mov al, 2
    call term_print
    ret
.fmt_e:
    mov esi, str_fmt_err
    mov al, 4
    call term_print
    ret

cmd_ls:
    cmp byte [fs_mounted], 1
    jne .ls_nm
    mov eax, [fs_file_count]
    test eax, eax
    jnz .ls_go
    mov esi, str_ls_empty
    mov al, 3
    call term_print
    ret
.ls_go:
    xor edx, edx
.ls_l:
    cmp edx, FS_MAX_FILES
    jae .ls_d
    mov edi, edx
    imul edi, FS_ENTRY_SZ
    add edi, FS_DIR_BUF
    cmp byte [edi + FSE_FLAGS], 0
    je .ls_nx
    push edx
    push edi
    mov esi, edi
    mov edi, term_tmp_line
    mov byte [edi], ' '
    inc edi
    call copy_z_adv
    mov byte [edi], ' '
    mov byte [edi + 1], '('
    add edi, 2
    pop esi
    push esi
    mov eax, [esi + FSE_SIZE]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], 'B'
    mov byte [edi + 1], ')'
    mov byte [edi + 2], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    pop edi
    pop edx
.ls_nx:
    inc edx
    jmp .ls_l
.ls_d:
    ret
.ls_nm:
    mov esi, str_dk_mnt_n
    mov al, 3
    call term_print
    ret

cmd_cat:
    cmp byte [esi], 0
    jne .cat_go
    mov esi, str_cat_use
    mov al, 3
    call term_print
    ret
.cat_go:
    mov edi, FS_IO_BUF
    mov ecx, 255
    call fs_read_file
    jnc .cat_nf
    ; Print up to 6 lines splitting on CR/LF
    mov esi, FS_IO_BUF
.cat_l:
    mov edi, term_tmp_line
    xor ecx, ecx
.cat_c:
    lodsb
    test al, al
    jz .cat_flush
    cmp al, 13
    je .cat_c
    cmp al, 10
    je .cat_flush
    cmp ecx, 58
    jae .cat_flush
    mov [edi], al
    inc edi
    inc ecx
    jmp .cat_c
.cat_flush:
    mov byte [edi], 0
    test ecx, ecx
    jz .cat_chk
    push esi
    push eax
    mov esi, term_tmp_line
    xor al, al
    call term_print
    pop eax
    pop esi
.cat_chk:
    test al, al
    jnz .cat_l
    ret
.cat_nf:
    mov esi, str_cat_nf
    mov al, 4
    call term_print
    ret

cmd_write:
    ; Parse "<filename> <text>"
    cmp byte [esi], 0
    je .wr_use
    mov edi, term_tmp_name
    xor ecx, ecx
.wr_n:
    mov al, [esi]
    test al, al
    jz .wr_use
    cmp al, ' '
    je .wr_nd
    cmp ecx, 31
    jae .wr_ns
    mov [edi], al
    inc edi
    inc ecx
.wr_ns:
    inc esi
    jmp .wr_n
.wr_nd:
    mov byte [edi], 0
.wr_sp:
    cmp byte [esi], ' '
    jne .wr_go
    inc esi
    jmp .wr_sp
.wr_go:
    mov edx, esi
    call str_len
    mov ecx, eax
    mov esi, term_tmp_name
    mov bl, 1
    call fs_write_file
    jnc .wr_err
    mov esi, str_wr_ok
    mov al, 2
    call term_print
    ret
.wr_use:
    mov esi, str_wr_use
    mov al, 3
    call term_print
    ret
.wr_err:
    mov esi, str_wr_err
    mov al, 4
    call term_print
    ret

cmd_rm:
    cmp byte [esi], 0
    jne .rm_go
    mov esi, str_rm_use
    mov al, 3
    call term_print
    ret
.rm_go:
    call fs_delete_file
    jnc .rm_err
    mov esi, str_rm_ok
    mov al, 2
    call term_print
    ret
.rm_err:
    mov esi, str_cat_nf
    mov al, 4
    call term_print
    ret

cmd_save:
    cmp byte [fs_mounted], 1
    jne .sv_nm
    call fs_save_all_state
    mov esi, str_sv_ok
    mov al, 2
    call term_print
    ret
.sv_nm:
    mov esi, str_dk_mnt_n
    mov al, 3
    call term_print
    ret

cmd_install:
    ; Check args: empty -> list drives & warn
    cmp byte [esi], 0
    je .list_drives
    ; Check "YES" (drive 0)
    mov edi, str_fmt_yes
    call str_icmp_eq
    jc .inst_0
    ; Check "<digit> YES"
    mov al, [esi]
    cmp al, '0'
    jb .list_drives
    cmp al, '2'
    ja .list_drives
    sub al, '0'
    movzx ebx, al
    inc esi
    cmp byte [esi], ' '
    jne .list_drives
.sp:
    inc esi
    cmp byte [esi], ' '
    je .sp
    mov edi, str_fmt_yes
    call str_icmp_eq
    jnc .list_drives
    mov eax, ebx
    jmp .do_inst
.inst_0:
    xor eax, eax
.do_inst:
    push eax
    mov esi, str_inst_start
    mov al, 1
    call term_print
    call term_live_flush
    pop eax
    call hdd_install_to_drive
    jnc .inst_err
    mov esi, [hi_status_ptr]
    mov al, 2
    call term_print
    ret
.inst_err:
    mov esi, [hi_status_ptr]
    mov al, 4
    call term_print
    ret

.list_drives:
    mov esi, str_inst_hdr
    mov al, 1
    call term_print
    cmp byte [ata_drive_count], 0
    jne .ld_lp
    mov esi, str_hi_nodrv
    mov al, 4
    call term_print
    ret
.ld_lp:
    xor ecx, ecx
.ld_i:
    movzx eax, byte [ata_drive_count]
    cmp ecx, eax
    jae .ld_warn
    imul ebx, ecx, ATA_DRV_SZ
    add ebx, ata_drive_table
    ; Format "  <idx>: <model> (<MB> MB)" in term_tmp_line
    mov edi, term_tmp_line
    mov byte [edi + 0], ' '
    mov byte [edi + 1], ' '
    mov al, cl
    add al, '0'
    mov [edi + 2], al
    mov word [edi + 3], ': '
    add edi, 5
    push esi
    lea esi, [ebx + 16]
    call copy_z_adv
    mov word [edi], ' ('
    add edi, 2
    mov eax, [ebx + 12]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov dword [edi], ' MB)'
    mov byte [edi + 4], 0
    pop esi
    push esi
    push ecx
    mov esi, term_tmp_line
    mov al, 0
    call term_print
    pop ecx
    pop esi
    inc ecx
    jmp .ld_i
.ld_warn:
    mov esi, str_inst_warn
    mov al, 3
    call term_print
    ret

cmd_gemini:
    cmp byte [esi], 0
    jne .g_arg
    mov edi, WIN_GEMINI
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    ret
.g_arg:
    mov edi, str_gs_key
    call str_prefix_ci
    jc .g_key
    mov edi, str_gs_mod
    call str_prefix_ci
    jc .g_mod
    mov edi, str_gs_ask
    call str_prefix_ci
    jc .g_ask
    mov esi, str_gm_usage
    mov al, 3
    call term_print
    ret
.g_key:
    add esi, 4
    mov edi, gem_key_buf
    xor ecx, ecx
.gk_cp:
    lodsb
    test al, al
    jz .gk_d
    cmp al, ' '
    je .gk_d
    cmp ecx, GEM_KEY_MAX - 1
    jae .gk_d
    mov [edi], al
    inc edi
    inc ecx
    jmp .gk_cp
.gk_d:
    mov byte [edi], 0
    mov [gem_key_len], ecx
    call gem_save_key
    mov esi, str_gm_st_keysav
    mov al, 2
    call term_print
    ret
.g_mod:
    add esi, 6
    mov al, [esi]
    sub al, '0'
    cmp al, 3
    ja .gm_bad
    movzx eax, al
    mov [gem_model_idx], eax
    call gem_get_model_ptr
    mov al, 2
    call term_print
    ret
.gm_bad:
    mov esi, str_gm_usage
    mov al, 3
    call term_print
    ret
.g_ask:
    add esi, 4
    call gem_send_prompt
    mov esi, gem_reply_buf
    mov al, 1
    call term_print
    ret

cmd_tls:
    push esi
    cmp byte [tls_selftest_ok], 1
    jne .t_fail
    mov esi, str_tls_st_ok
    mov al, 2
    call term_print
    pop esi
    jmp .t_chk_arg
.t_fail:
    mov esi, str_tls_st_no
    mov al, 4
    call term_print
    movzx eax, byte [tls_st_step]
    mov edi, num_buf
    call fmt_dec
    mov esi, num_buf
    mov al, 3
    call term_print
    pop esi
    ret
.t_chk_arg:
    cmp byte [esi], 0
    jne .t_probe
    ret
.t_probe:
    mov edi, term_tmp_name
    mov ecx, 60
.t_cp:
    lodsb
    test al, al
    jz .t_cpd
    cmp al, '/'
    je .t_cpd
    cmp al, ' '
    je .t_cpd
    mov [edi], al
    inc edi
    dec ecx
    jnz .t_cp
.t_cpd:
    mov byte [edi], 0
    mov esi, str_tls_probing
    mov al, 1
    call term_print
    call term_live_flush

    mov esi, term_tmp_name
    call net_parse_ipv4
    jc .t_got_ip
    mov esi, term_tmp_name
    call net_dns_resolve
    jnc .t_dnsf
.t_got_ip:
    mov [http_req_ip], eax
    mov word [http_req_port], 443
    mov byte [http_req_use_tls], 1
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], term_tmp_name
    mov dword [http_req_path], str_tls_root
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 800
    call net_http_request
    jnc .t_hsf
    mov esi, http_status_str
    mov al, 2
    call term_print
    ret
.t_dnsf:
    mov esi, str_ns_fail
    mov al, 4
    call term_print
    ret
.t_hsf:
    mov esi, str_tls_hs_err
    mov al, 4
    call term_print
    mov eax, [tls_last_err]
    mov edi, num_buf
    call fmt_dec
    mov esi, num_buf
    mov al, 3
    call term_print
    ret

; ----------------------------------------------------------------------------
; draw_client_term: EAX=cx, EBX=cy, ECX=cw, EDX=ch
; ----------------------------------------------------------------------------
draw_client_term:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    ; Deep retro console background
    mov esi, 0x0007121A
    call gfx_fill_rect

    ; Compute start line index for bottom TERM_VISIBLE lines
    mov eax, [term_line_cnt]
    xor edx, edx
    cmp eax, TERM_VISIBLE
    jbe .start_ok
    mov edx, eax
    sub edx, TERM_VISIBLE
.start_ok:
    mov ebx, [cli_y]
    add ebx, 6
    mov ecx, edx
.line_loop:
    cmp ecx, [term_line_cnt]
    jae .draw_prompt
    push ecx
    mov esi, ecx
    imul esi, TERM_LINE_SZ
    add esi, TERM_BUF_ADDR
    movzx edi, byte [esi]
    cmp edi, 4
    jbe .col_ok
    xor edi, edi
.col_ok:
    mov edi, [term_colors + edi*4]
    inc esi
    mov eax, [cli_x]
    add eax, 8
    call gfx_draw_string
    add ebx, 18
    pop ecx
    inc ecx
    jmp .line_loop

.draw_prompt:
    mov eax, [cli_x]
    add eax, 8
    mov esi, str_tm_prompt
    mov edi, 0x0000F0FF
    call gfx_draw_string
    add eax, 80
    mov esi, term_in_buf
    mov edi, 0x00FFFFFF
    call gfx_draw_string

    ; Blinking cursor
    cmp dword [cur_win_active], 1
    jne .done
    cmp byte [cursor_blink], 1
    jne .done
    mov esi, term_in_buf
    call str_len
    lea eax, [eax*8]
    add eax, [cli_x]
    add eax, 88
    mov ecx, 8
    mov edx, 16
    mov esi, 0x0000F0FF
    call gfx_fill_rect
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Terminal Data & Extensible Command Dispatch Table
; ----------------------------------------------------------------------------
term_line_cnt:  dd 0
term_in_len:    dd 0
term_arg_ptr:   dd 0
ping_target:    dd 0
ping_recv_cnt:  dd 0

term_in_buf:    times 64 db 0
term_last_cmd:  times 64 db 0
term_tmp_line:  times 96 db 0
term_tmp_name:  times 68 db 0

term_colors:
    dd 0x00E0F0FF                       ; 0: white
    dd 0x0000F0FF                       ; 1: cyan
    dd 0x0050E890                       ; 2: green
    dd 0x00FFB800                       ; 3: amber
    dd 0x00FF5050                       ; 4: red

term_cmd_table:
    dd str_c_help,   cmd_help,      str_h_help
    dd str_c_ping,   cmd_ping,      str_h_ping
    dd str_c_ifc,    cmd_ifconfig,  str_h_ifc
    dd str_c_wifi,   cmd_wifi,      str_h_wifi
    dd str_c_tls,    cmd_tls,       str_h_tls
    dd str_c_gem,    cmd_gemini,    str_h_gem
    dd str_c_inst,   cmd_install,   str_h_inst
    dd str_c_dhcp,   cmd_dhcp,      str_h_dhcp
    dd str_c_ns,     cmd_nslookup,  str_h_ns
    dd str_c_dns,    cmd_dns,       str_h_dns
    dd str_c_arp,    cmd_arp,       str_h_arp
    dd str_c_browse, cmd_browse,    str_h_browse
    dd str_c_disk,   cmd_diskinfo,  str_h_disk
    dd str_c_fmt,    cmd_format,    str_h_fmt
    dd str_c_ls,     cmd_ls,        str_h_ls
    dd str_c_cat,    cmd_cat,       str_h_cat
    dd str_c_write,  cmd_write,     str_h_write
    dd str_c_rm,     cmd_rm,        str_h_rm
    dd str_c_save,   cmd_save,      str_h_save
    dd str_c_cal,    cmd_calibrate, str_h_cal
    dd str_c_sys,    cmd_sysinfo,   str_h_sys
    dd str_c_pci,    cmd_pci,       str_h_pci
    dd str_c_echo,   cmd_echo,      str_h_echo
    dd str_c_chime,  cmd_chime,     str_h_chime
    dd str_c_cls,    cmd_clear,     str_h_cls
    dd str_c_reb,    cmd_reboot,    str_h_reb
    dd 0, 0, 0

str_c_help:     db "help", 0
str_h_help:     db "list commands", 0
str_c_ping:     db "ping", 0
str_h_ping:     db "<ip|gateway|localhost>", 0
str_c_ifc:      db "ifconfig", 0
str_h_ifc:      db "show NIC & IP", 0
str_c_wifi:     db "wifi", 0
str_h_wifi:     db "[set <ssid> <pass>|scan|connect]", 0
str_c_tls:      db "tls", 0
str_h_tls:      db "[host] TLS 1.3 test", 0
str_tls_st_ok:  db "TLS13: X25519+SHA256+GCM PASS", 0
str_tls_st_no:  db "TLS13: SELF-TEST FAIL", 0
str_tls_probing: db "TLS 1.3 handshake -> port 443...", 0
str_tls_hs_err: db "TLS handshake failed, err code:", 0
str_tls_root:   db "/", 0
str_ws_set:     db "set", 0
str_ws_scan:    db "scan", 0
str_ws_conn:    db "connect", 0
str_wf_usage:   db "Usage: wifi [set <ssid> <pass>|scan|connect]", 0
str_wf_pbkdf:   db "Deriving WPA2 PMK (PBKDF2 x4096)...", 0
str_wf_scn:     db "Scanning 2.4+5GHz Wi-Fi APs...", 0
str_wf_noap:    db "No APs found (check X41 hardware).", 0
str_wf_conn:    db "Connecting Wi-Fi...", 0
str_wf_ssid_l:  db "  SSID: ", 0
str_ifc_wifi:   db "iwi2915: UP (WPA2-AES)", 0
str_c_dhcp:     db "dhcp", 0
str_h_dhcp:     db "request IP via DHCP", 0
str_c_ns:       db "nslookup", 0
str_h_ns:       db "<host> resolve DNS", 0
str_c_dns:      db "dns", 0
str_h_dns:      db "[flush|<host>] cache", 0
str_dns_flush:  db "flush", 0
str_dns_flushed: db "DNS cache flushed.", 0
str_dns_srv_lbl: db "DNS server: ", 0
str_dns_empty:  db "  (cache empty)", 0
str_dns_tag_cache: db " (cached)", 0
str_dns_tag_live:  db " (live)", 0
str_dns_err_pfx:   db "DNS fail err=", 0
str_dns_rc_lbl:    db " rcode=", 0
str_wf_fw:      db "  FW ipw2200-bss.fw: ", 0
str_wf_bytes:   db " bytes", 0
str_wf_rf_ok:   db "  RF Switch: RADIO ON", 0
str_wf_rf_no:   db "  RF Switch: OFF (Fn+F5)", 0
str_wf_c_ok:    db "  Crypto: PBKDF2+SHA1+AES+CCMP PASS", 0
str_wf_c_no:    db "  Crypto: FAIL", 0
str_dhcp_run:   db "Sending DHCPDISCOVER...", 0
str_dhcp_fail:  db "DHCP failed (using static IP).", 0
str_dns_lbl:    db "  DNS: ", 0
str_ns_usage:   db "Usage: nslookup <domain>", 0
str_ns_fail:    db "DNS lookup failed.", 0
str_c_arp:      db "arp", 0
str_h_arp:      db "resolve gateway MAC", 0
str_c_browse:   db "browse", 0
str_h_browse:   db "<url> open Web Browser", 0
str_c_disk:     db "diskinfo", 0
str_h_disk:     db "ATA HDD & HackFS info", 0
str_c_fmt:      db "format", 0
str_h_fmt:      db "YES - format HackFS v1", 0
str_c_ls:       db "ls", 0
str_h_ls:       db "list HackFS files", 0
str_c_cat:      db "cat", 0
str_h_cat:      db "<file> print file", 0
str_c_write:    db "write", 0
str_h_write:    db "<file> <text> save file", 0
str_c_rm:       db "rm", 0
str_h_rm:       db "<file> delete file", 0
str_c_save:     db "save", 0
str_h_save:     db "save WiFi/Cal/Notes", 0
str_dk_ata_l:   db "  ATA : ", 0
str_dk_sz_l:    db "  Size: ", 0
str_dk_mb_l:    db " MB", 0
str_dk_mnt_y:   db "  HackFS: MOUNTED", 0
str_dk_mnt_n:   db "  HackFS: UNFORMATTED (run 'format YES')", 0
str_fmt_yes:    db "YES", 0
str_fmt_warn:   db "Type 'format YES' to initialize HackFS v1.", 0
str_fmt_ok:     db "HackFS v1 formatted & state saved!", 0
str_fmt_err:    db "Format failed (no ATA HDD?).", 0
str_ls_empty:   db "(no files)", 0
str_cat_use:    db "Usage: cat <filename>", 0
str_cat_nf:     db "File not found.", 0
str_wr_use:     db "Usage: write <filename> <text>", 0
str_wr_ok:      db "File written to HackFS.", 0
str_wr_err:     db "Write failed (HackFS mounted?).", 0
str_rm_use:     db "Usage: rm <filename>", 0
str_rm_ok:      db "File deleted.", 0
str_sv_ok:      db "Saved WiFi, Wacom, Calendar & Notes!", 0
str_c_cal:      db "calibrate", 0
str_h_cal:      db "2-point Wacom cal", 0
str_c_sys:      db "sysinfo", 0
str_h_sys:      db "CPU & hardware status", 0
str_c_pci:      db "pci", 0
str_h_pci:      db "list PCI devices", 0
str_c_echo:     db "echo", 0
str_h_echo:     db "<text> print text", 0
str_c_chime:    db "chime", 0
str_h_chime:    db "play speaker chime", 0
str_c_cls:      db "clear", 0
str_h_cls:      db "clear screen", 0
str_c_reb:      db "reboot", 0
str_h_reb:      db "restart machine", 0

str_tm_ban1:    db "HackOS Shell v0.10 // TLS 1.3 + DNS Cache + JPEG", 0
str_c_gem:      db "gemini", 0
str_h_gem:      db "[key <k>|model <0-3>|ask <p>]", 0
str_c_inst:     db "install", 0
str_h_inst:     db "[idx] YES - install to HDD", 0
str_gs_key:     db "key ", 0
str_gs_mod:     db "model ", 0
str_gs_ask:     db "ask ", 0
str_gm_usage:   db "Usage: gemini [key <k>|model <0-3>|ask <p>]", 0
str_inst_hdr:   db "Detected ATA/IDE Drives:", 0
str_inst_warn:  db "WARNING: Erases HDD! Run 'install [idx] YES'", 0
str_inst_start: db "Installing HackOS + verifying read-back...", 0
str_tm_ban2:    db "Intel e1000 + ICMP Ping + HTTP/1.0 Ready", 0
str_tm_ban3:    db "Type 'help' for commands.", 0
str_tm_prompt:  db "hackos:/$ ", 0
str_tm_unk:     db "Unknown command. Type 'help'.", 0
str_tm_help_hdr: db "Registered Commands:", 0
str_tm_chime:   db "Chime played.", 0
str_empty:      db 0
str_si_up2:     db "Uptime: ", 0
str_si_sec2:    db " sec", 0

str_ifc_up:     db "e1000: UP (Intel 8086:100E)", 0
str_ifc_none:   db "e1000: Not found (loopback only)", 0
str_ifc_mac:    db "  MAC: ", 0
str_ifc_ip:     db "  IP : ", 0
str_ifc_gw:     db "  GW : ", 0
str_ifc_mask:   db "  MSK: ", 0
str_ifc_dns:    db "  DNS: ", 0
str_ifc_dh_ok:  db "  DHCP: OK", 0
str_ifc_dh_no:  db "  DHCP: NO (run 'dhcp')", 0
str_ifc_txrx:   db "  TX : ", 0
str_ifc_rx:     db "  RX : ", 0
str_arp_is:     db " is at ", 0

str_ping_usage: db "Usage: ping <ip|gateway|localhost>", 0
str_ping_bad:   db "Invalid IPv4 address.", 0
str_ping_dnsf:  db "DNS lookup failed (try 'dhcp' or IP).", 0
str_ping_hdr:   db "PING ", 0
str_ping_rep:   db "Reply from ", 0
str_ping_seq:   db " seq=", 0
str_ping_ttl:   db " ttl=", 0
str_ping_t:     db " time=", 0
str_ping_ms:    db "ms", 0
str_ping_tout:  db "Request timed out.", 0
str_ping_arpt:  db "ARP timeout (check gateway / ifconfig).", 0
str_ping_sum1:  db "--- 4 sent, ", 0
str_ping_sum2:  db " received ---", 0
