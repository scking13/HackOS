; ============================================================================
; HackOS Kernel - Greenhouse Smart Hub Telemetry Dashboard (v0.11)
; ============================================================================
; Native pure-assembly SCADA dashboard for the Greenhouse Smart Hub API:
;   Default endpoint: http://192.168.1.69/greenhouse/api/status
;   Automatic HTTP 404 fallback between /greenhouse/status <-> /greenhouse/api/status
;
; Uses dedicated 256 KB raw/body buffers (GH_RAW_BUF / GH_BODY_BUF) so it never
; disturbs Cyber Browser's active HTML buffers.
; All decimal sensor values are parsed into signed fixed-point x100 integers.
; ============================================================================

GH_URL_MAX          equ 96
GH_HOST_MAX         equ 64
GH_PATH_MAX         equ 64
GH_HIST_MAX         equ 120
GH_LOG_MAX          equ 4
GH_RO_CNT           equ 8
GH_RO_SZ            equ 28              ; +0 id[6], +6 name[18], +24 on, +25 auto, +26 pending, +27 pad
GH_DI_CNT           equ 8
GH_DI_SZ            equ 36              ; +0 id[6], +6 name[18], +24 status[8], +32 active, +33 fault, +34 pad
GH_LOG_SZ           equ 96              ; +0 level, +1 time[10], +11 msg[84]

; Palette
GH_COL_BG           equ 0x0007111A
GH_COL_BAR          equ 0x000B1724
GH_COL_STRIP        equ 0x000D1C2B
GH_COL_CARD         equ 0x000C1A28
GH_COL_PLOT         equ 0x00060E17
GH_COL_BORDER       equ 0x001E3A52
GH_COL_GRID         equ 0x00132638
GH_COL_EMERALD      equ 0x0022C55E
GH_COL_EMERALD_LT   equ 0x004ADE80
GH_COL_TEAL         equ 0x0014B8A6
GH_COL_CYAN         equ 0x0000F0FF
GH_COL_SKY          equ 0x0038BDF8
GH_COL_BLUE         equ 0x003B82F6
GH_COL_AMBER        equ 0x00FBBF24
GH_COL_RED          equ 0x00EF4444
GH_COL_RED_BG       equ 0x00261016
GH_COL_OK_BG        equ 0x000E2A1E
GH_COL_SLATE        equ 0x0026384A
GH_COL_MUTED        equ 0x007A9BB8
GH_COL_TEXT         equ 0x00E2F0FF
GH_COL_WHITE        equ 0x00FFFFFF

; ----------------------------------------------------------------------------
; gh_init: initialize Greenhouse app state
; ----------------------------------------------------------------------------
gh_init:
    pushad
    mov byte [gh_has_data], 0
    mov byte [gh_edit_url], 0
    mov byte [gh_auto_poll], 1
    mov dword [gh_poll_interval], 5
    mov dword [gh_poll_sec], 0
    mov byte [gh_use_f], 1
    mov byte [gh_unit_override], 0
    mov byte [gh_chart_mode], 0
    mov dword [gh_zone_idx], 0
    mov dword [gh_zone_count], 0
    mov dword [gh_last_bytes], 0
    mov byte [gh_http_ok], 0
    mov dword [gh_hist_cnt], 0
    mov dword [gh_log_cnt], 0
    mov byte [gh_ro_active_cnt], 0
    mov byte [gh_di_fault_cnt], 0

    mov esi, str_gh_st_idle
    mov edi, gh_status_msg
    call gh_copy_z

    ; Default URL = "192.168.1.69/greenhouse/api/status"
    mov esi, str_gh_def_url
    mov edi, gh_url_buf
    xor ecx, ecx
.du:
    lodsb
    mov [edi], al
    inc edi
    test al, al
    jz .du_d
    inc ecx
    jmp .du
.du_d:
    mov [gh_url_len], ecx
    popad
    ret

; ----------------------------------------------------------------------------
; gh_open_window: restore/focus Greenhouse window and auto-fetch on first open
; ----------------------------------------------------------------------------
gh_open_window:
    pushad
    mov edi, WIN_GREENHOUSE
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    cmp byte [gh_has_data], 0
    jne .done
    mov esi, str_gh_st_conn
    mov edi, gh_status_msg
    call gh_copy_z
    call term_live_flush
    call gh_fetch_status
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; gh_tick_1hz: called once per second from entry.asm .rtc_step
; ----------------------------------------------------------------------------
gh_tick_1hz:
    pushad
    cmp byte [ssh_tcp_open], 1
    je .done
    cmp byte [win_table + WIN_GREENHOUSE*WIN_STRUCT_SZ + WF_STATE], 1
    jne .done
    cmp byte [gh_auto_poll], 1
    jne .done
    cmp byte [gh_edit_url], 1
    je .done
    inc dword [gh_poll_sec]
    mov eax, [gh_poll_sec]
    cmp eax, [gh_poll_interval]
    jb .done
    mov dword [gh_poll_sec], 0
    call gh_fetch_status
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; gh_parse_url: parses gh_url_buf -> gh_host_buf, gh_path_buf, gh_port
; ----------------------------------------------------------------------------
gh_parse_url:
    pushad
    mov word [gh_port], 80
    mov esi, gh_url_buf

    ; Skip leading spaces
.sk_sp:
    cmp byte [esi], ' '
    jne .chk_sch
    inc esi
    jmp .sk_sp
.chk_sch:
    ; Strip optional "http://"
    mov edi, str_gh_http_pfx
    call net_prefix_ci
    jnc .read_host
    add esi, 7

.read_host:
    mov edi, gh_host_buf
    mov ecx, GH_HOST_MAX - 1
.rh:
    mov al, [esi]
    test al, al
    jz .host_end_defpath
    cmp al, '/'
    je .host_end_path
    cmp al, ':'
    je .host_port
    cmp al, ' '
    je .host_end_defpath
    mov [edi], al
    inc edi
    inc esi
    dec ecx
    jnz .rh
    jmp .host_end_defpath

.host_port:
    mov byte [edi], 0
    inc esi
    xor eax, eax
.rp:
    mov bl, [esi]
    cmp bl, '0'
    jb .rp_d
    cmp bl, '9'
    ja .rp_d
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .rp
.rp_d:
    test eax, eax
    jz .chk_after_p
    mov [gh_port], ax
.chk_after_p:
    cmp byte [esi], '/'
    je .copy_path
    jmp .def_path

.host_end_defpath:
    mov byte [edi], 0
.def_path:
    mov esi, str_gh_def_path
    mov edi, gh_path_buf
    call gh_copy_z
    popad
    ret

.host_end_path:
    mov byte [edi], 0
.copy_path:
    mov edi, gh_path_buf
    mov ecx, GH_PATH_MAX - 1
.cp:
    mov al, [esi]
    test al, al
    jz .cp_d
    cmp al, ' '
    je .cp_d
    mov [edi], al
    inc edi
    inc esi
    dec ecx
    jnz .cp
.cp_d:
    mov byte [edi], 0
    cmp byte [gh_path_buf], 0
    jne .ok
    mov esi, str_gh_def_path
    mov edi, gh_path_buf
    call gh_copy_z
.ok:
    popad
    ret

; ----------------------------------------------------------------------------
; gh_fetch_status: HTTP GET with automatic 404 fallback
;   /greenhouse/status <-> /greenhouse/api/status
; ----------------------------------------------------------------------------
gh_fetch_status:
    pushad
    mov dword [gh_poll_sec], 0
    call gh_parse_url

    ; Resolve host (IP literal or DNS)
    mov esi, gh_host_buf
    call net_parse_ipv4
    jc .got_ip
    mov esi, gh_host_buf
    call net_dns_resolve
    jc .got_ip
    mov byte [gh_http_ok], 0
    mov dword [gh_poll_interval], 30
    mov esi, str_gh_err_dns
    mov edi, gh_status_msg
    call gh_copy_z
    popad
    clc
    ret

.got_ip:
    mov [gh_ip], eax
    mov byte [gh_did_fallback], 0

.do_req:
    mov dword [http_raw_dst], GH_RAW_BUF
    mov dword [http_body_dst], GH_BODY_BUF
    mov eax, [gh_ip]
    mov [http_req_ip], eax
    mov ax, [gh_port]
    mov [http_req_port], ax
    mov byte [http_req_use_tls], 0
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], gh_host_buf
    mov dword [http_req_path], gh_path_buf
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 300
    call net_http_request
    jnc .net_fail

    ; HTTP 404 automatic fallback check
    cmp dword [http_status_code], 404
    jne .chk_200
    cmp byte [gh_did_fallback], 1
    je .http_err

    ; /greenhouse/status or /greenhouse/status/ -> /greenhouse/api/status
    mov esi, gh_path_buf
    mov edi, str_gh_alt_path
    call gh_str_eq_ci
    jc .fb_to_api
    mov esi, gh_path_buf
    mov edi, str_gh_alt_path_s
    call gh_str_eq_ci
    jc .fb_to_api
    ; /greenhouse/api/status -> /greenhouse/status
    mov esi, gh_path_buf
    mov edi, str_gh_def_path
    call gh_str_eq_ci
    jc .fb_to_alt
    jmp .http_err

.fb_to_api:
    mov byte [gh_did_fallback], 1
    mov esi, str_gh_def_path
    mov edi, gh_path_buf
    call gh_copy_z
    jmp .do_req

.fb_to_alt:
    mov byte [gh_did_fallback], 1
    mov esi, str_gh_alt_path
    mov edi, gh_path_buf
    call gh_copy_z
    jmp .do_req

.chk_200:
    cmp dword [http_status_code], 200
    jne .http_err

    mov eax, [http_last_body_len]
    mov [gh_last_bytes], eax
    mov esi, GH_BODY_BUF
    mov ecx, eax
    call gh_parse_json
    jnc .json_err

    ; Update URL bar if 404 fallback resolved a different working path
    cmp byte [gh_did_fallback], 1
    jne .ok_msg
    mov edi, gh_url_buf
    mov esi, gh_host_buf
    call copy_z_adv
    mov esi, gh_path_buf
    call copy_z_adv
    mov byte [edi], 0
    sub edi, gh_url_buf
    mov [gh_url_len], edi

.ok_msg:
    mov byte [gh_has_data], 1
    mov byte [gh_http_ok], 1
    mov dword [gh_poll_interval], 5

    mov edi, gh_status_msg
    mov esi, str_gh_ok_pfx
    call copy_z_adv
    cmp byte [gh_did_fallback], 1
    jne .om_sz
    mov esi, str_gh_fb_tag
    call copy_z_adv
.om_sz:
    mov eax, [gh_last_bytes]
    call fmt_dec
    call gh_adv_nul
    mov esi, str_gh_b_sp
    call copy_z_adv
    mov esi, gh_host_buf
    call copy_z_adv
    mov esi, gh_path_buf
    call copy_z_adv
    mov byte [edi], 0
    popad
    stc
    ret

.json_err:
    mov byte [gh_http_ok], 0
    mov dword [gh_poll_interval], 15
    mov esi, str_gh_err_json
    mov edi, gh_status_msg
    call gh_copy_z
    popad
    clc
    ret

.http_err:
    mov byte [gh_http_ok], 0
    mov dword [gh_poll_interval], 30
    mov esi, http_status_str
    mov edi, gh_status_msg
    call gh_copy_z
    popad
    clc
    ret

.net_fail:
    mov byte [gh_http_ok], 0
    mov dword [gh_poll_interval], 30
    mov esi, http_status_str
    mov edi, gh_status_msg
    call gh_copy_z
    popad
    clc
    ret

; ============================================================================
; Depth-0 Bounded JSON Parser
; ============================================================================

; gh_json_skip_ws: advances ESI past JSON whitespace within [ESI, EDX)
gh_json_skip_ws:
.l:
    cmp esi, edx
    jae .d
    mov al, [esi]
    cmp al, ' '
    je .n
    cmp al, 9
    je .n
    cmp al, 10
    je .n
    cmp al, 13
    je .n
    jmp .d
.n:
    inc esi
    jmp .l
.d:
    ret

; gh_json_skip_val: advances ESI past one JSON value within [ESI, EDX)
gh_json_skip_val:
    push eax
    push ebx
    push ecx
    call gh_json_skip_ws
    cmp esi, edx
    jae .done
    mov al, [esi]
    cmp al, '"'
    je .skip_str
    cmp al, '{'
    je .skip_nest
    cmp al, '['
    je .skip_nest
.skip_prim:
    cmp esi, edx
    jae .done
    mov al, [esi]
    cmp al, ','
    je .done
    cmp al, '}'
    je .done
    cmp al, ']'
    je .done
    cmp al, ' '
    je .done
    cmp al, 10
    je .done
    cmp al, 13
    je .done
    cmp al, 9
    je .done
    inc esi
    jmp .skip_prim
.skip_str:
    inc esi
.ss_l:
    cmp esi, edx
    jae .done
    mov al, [esi]
    cmp al, '\'
    jne .ss_q
    add esi, 2
    jmp .ss_l
.ss_q:
    inc esi
    cmp al, '"'
    je .done
    jmp .ss_l
.skip_nest:
    xor ecx, ecx                        ; nesting depth
.sn_l:
    cmp esi, edx
    jae .done
    mov al, [esi]
    cmp al, '"'
    je .sn_str
    cmp al, '{'
    je .sn_inc
    cmp al, '['
    je .sn_inc
    cmp al, '}'
    je .sn_dec
    cmp al, ']'
    je .sn_dec
    inc esi
    jmp .sn_l
.sn_str:
    inc esi
.sns_l:
    cmp esi, edx
    jae .done
    mov al, [esi]
    cmp al, '\'
    jne .sns_q
    add esi, 2
    jmp .sns_l
.sns_q:
    inc esi
    cmp al, '"'
    je .sn_l
    jmp .sns_l
.sn_inc:
    inc ecx
    inc esi
    jmp .sn_l
.sn_dec:
    inc esi
    dec ecx
    jnz .sn_l
.done:
    pop ecx
    pop ebx
    pop eax
    ret

; gh_json_find_val: finds key EDI strictly at depth 0 inside object [ESI, EDX)
; Output: CF=1 with ESI pointing at start of value (whitespace skipped)
gh_json_find_val:
    push eax
    push ebx
    push ecx
    push edi
    call gh_json_skip_ws
    cmp esi, edx
    jae .nf
    cmp byte [esi], '{'
    jne .loop_init
    inc esi
.loop_init:
    xor ecx, ecx                        ; brace/bracket depth
.scan:
    cmp esi, edx
    jae .nf
    mov al, [esi]
    cmp al, '"'
    je .chk_key
    cmp al, '{'
    je .inc_d
    cmp al, '['
    je .inc_d
    cmp al, '}'
    je .dec_d
    cmp al, ']'
    je .dec_d
    inc esi
    jmp .scan
.inc_d:
    inc ecx
    inc esi
    jmp .scan
.dec_d:
    test ecx, ecx
    jz .nf                              ; closed target object
    dec ecx
    inc esi
    jmp .scan

.chk_key:
    test ecx, ecx
    jnz .skip_q
    ; At depth 0: compare key at ESI+1 against EDI
    push esi
    push edi
    inc esi
.kc:
    mov bl, [edi]
    test bl, bl
    jz .k_end
    cmp esi, edx
    jae .k_no
    cmp bl, [esi]
    jne .k_no
    inc esi
    inc edi
    jmp .kc
.k_end:
    cmp esi, edx
    jae .k_no
    cmp byte [esi], '"'
    jne .k_no
    inc esi
    call gh_json_skip_ws
    cmp esi, edx
    jae .k_no
    cmp byte [esi], ':'
    jne .k_no
    inc esi
    call gh_json_skip_ws
    pop edi
    add esp, 4                          ; discard saved esi
    pop edi
    pop ecx
    pop ebx
    pop eax
    stc
    ret
.k_no:
    pop edi
    pop esi
.skip_q:
    call gh_json_skip_val
    jmp .scan
.nf:
    pop edi
    pop ecx
    pop ebx
    pop eax
    clc
    ret

; gh_json_read_str: reads JSON string at [ESI, EDX) into EBX (max ECX bytes incl NUL)
; Sanitizes UTF-8 en/em dashes (E2 80 93 / E2 80 94) to '-' and skips bytes >= 0x80
gh_json_read_str:
    push eax
    push ecx
    push edx
    push esi
    push edi
    call gh_json_skip_ws
    cmp esi, edx
    jae .fail
    cmp byte [esi], '"'
    jne .fail
    inc esi
    mov edi, ebx
    dec ecx                             ; reserve NUL
    jle .fail
.l:
    cmp esi, edx
    jae .done
    mov al, [esi]
    cmp al, '"'
    je .done
    cmp al, '\'
    jne .chk_utf8
    inc esi
    cmp esi, edx
    jae .done
    mov al, [esi]
    cmp al, 'n'
    jne .e_r
    mov al, ' '
    jmp .store
.e_r:
    cmp al, 'r'
    jne .e_t
    inc esi
    jmp .l
.e_t:
    cmp al, 't'
    jne .e_u
    mov al, ' '
    jmp .store
.e_u:
    cmp al, 'u'
    jne .store
    add esi, 4
    mov al, '-'
    jmp .store

.chk_utf8:
    cmp al, 0xE2
    jne .chk_hi
    mov eax, edx
    sub eax, esi
    cmp eax, 3
    jb .skip_b
    cmp byte [esi + 1], 0x80
    jne .skip_b
    mov ah, [esi + 2]
    cmp ah, 0x93
    je .is_dash
    cmp ah, 0x94
    je .is_dash
    add esi, 3
    jmp .l
.is_dash:
    add esi, 2
    mov al, '-'
    jmp .store
.chk_hi:
    test al, 0x80
    jz .store
.skip_b:
    inc esi
    jmp .l

.store:
    test ecx, ecx
    jz .adv
    mov [edi], al
    inc edi
    dec ecx
.adv:
    inc esi
    jmp .l
.done:
    mov byte [edi], 0
    pop edi
    pop esi
    pop edx
    pop ecx
    pop eax
    stc
    ret
.fail:
    mov byte [ebx], 0
    pop edi
    pop esi
    pop edx
    pop ecx
    pop eax
    clc
    ret

; gh_json_read_bool: reads true/false at [ESI, EDX) -> CF=1, EAX=0|1
gh_json_read_bool:
    push esi
    call gh_json_skip_ws
    cmp esi, edx
    jae .no
    cmp byte [esi], 't'
    je .tr
    cmp byte [esi], 'f'
    je .fa
.no:
    pop esi
    clc
    ret
.tr:
    xor eax, eax
    mov al, 1
    pop esi
    stc
    ret
.fa:
    xor eax, eax
    pop esi
    stc
    ret

; gh_json_read_int: reads signed integer at [ESI, EDX) -> CF=1, EAX=val
gh_json_read_int:
    push ebx
    push ecx
    push esi
    call gh_json_skip_ws
    cmp esi, edx
    jae .no
    xor ecx, ecx                        ; sign flag
    cmp byte [esi], '-'
    jne .chk_d
    mov ecx, 1
    inc esi
.chk_d:
    cmp esi, edx
    jae .no
    mov bl, [esi]
    cmp bl, '0'
    jb .no
    cmp bl, '9'
    ja .no
    xor eax, eax
.l:
    cmp esi, edx
    jae .end
    mov bl, [esi]
    cmp bl, '0'
    jb .end
    cmp bl, '9'
    ja .end
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .l
.end:
    test ecx, ecx
    jz .ok
    neg eax
.ok:
    pop esi
    pop ecx
    pop ebx
    stc
    ret
.no:
    pop esi
    pop ecx
    pop ebx
    clc
    ret

; gh_json_read_fixed100: reads JSON number -> signed int x 100 (null -> CF=0)
;   22.03 -> 2203, 71.7 -> 7170, 22 -> 2200, -5.5 -> -550, 1.43 -> 143
gh_json_read_fixed100:
    push ebx
    push ecx
    push edi
    push esi
    call gh_json_skip_ws
    cmp esi, edx
    jae .no
    xor edi, edi                        ; sign flag
    cmp byte [esi], '-'
    jne .chk_d
    mov edi, 1
    inc esi
.chk_d:
    cmp esi, edx
    jae .no
    mov bl, [esi]
    cmp bl, '0'
    jb .no
    cmp bl, '9'
    ja .no
    xor eax, eax
.int_l:
    cmp esi, edx
    jae .int_end
    mov bl, [esi]
    cmp bl, '0'
    jb .int_end
    cmp bl, '9'
    ja .int_end
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .int_l
.int_end:
    imul eax, 100
    cmp esi, edx
    jae .apply_sign
    cmp byte [esi], '.'
    jne .apply_sign
    inc esi
    ; Tenths digit
    cmp esi, edx
    jae .apply_sign
    mov bl, [esi]
    cmp bl, '0'
    jb .apply_sign
    cmp bl, '9'
    ja .apply_sign
    sub bl, '0'
    movzx ebx, bl
    imul ebx, 10
    add eax, ebx
    inc esi
    ; Hundredths digit
    cmp esi, edx
    jae .apply_sign
    mov bl, [esi]
    cmp bl, '0'
    jb .apply_sign
    cmp bl, '9'
    ja .apply_sign
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
.apply_sign:
    test edi, edi
    jz .ok
    neg eax
.ok:
    pop esi
    pop edi
    pop ecx
    pop ebx
    stc
    ret
.no:
    pop esi
    pop edi
    pop ecx
    pop ebx
    clc
    ret

; ----------------------------------------------------------------------------
; gh_parse_json: parses GH_BODY_BUF [ESI, ESI+ECX) into telemetry state
; ----------------------------------------------------------------------------
gh_parse_json:
    pushad
    mov [gh_jp_start], esi
    lea edx, [esi + ecx]
    mov [gh_jp_end], edx

    call gh_json_skip_ws
    cmp esi, edx
    jae .fail
    cmp byte [esi], '{'
    jne .fail

    ; Reset per-parse counters
    mov dword [gh_zone_count], 0
    mov dword [gh_hist_cnt], 0
    mov dword [gh_log_cnt], 0
    mov byte [gh_ro_active_cnt], 0
    mov byte [gh_di_fault_cnt], 0
    mov dword [gh_alarm_cnt], 0
    mov byte [gh_alarm_str], 0
    mov byte [gh_z_online], 0
    mov byte [gh_has_trh], 0
    mov byte [gh_has_soil], 0

    ; --- 1. "hub" object ---
    mov esi, [gh_jp_start]
    mov edx, [gh_jp_end]
    mov edi, str_gh_k_hub
    call gh_json_find_val
    jnc .do_zones
    push esi
    call gh_json_skip_val
    mov [gh_sub_end], esi
    pop esi
    mov [gh_sub_start], esi
    mov edx, [gh_sub_end]

    mov edi, str_gh_k_mode
    call gh_json_find_val
    jnc .h_units
    mov ebx, gh_hub_mode
    mov ecx, 16
    call gh_json_read_str
.h_units:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_disp_u
    call gh_json_find_val
    jnc .h_time
    cmp byte [gh_unit_override], 1
    je .h_time
    mov ebx, gh_tmp_str
    mov ecx, 8
    call gh_json_read_str
    jnc .h_time
    cmp byte [gh_tmp_str], 'C'
    je .u_c
    cmp byte [gh_tmp_str], 'c'
    je .u_c
    mov byte [gh_use_f], 1
    jmp .h_time
.u_c:
    mov byte [gh_use_f], 0
.h_time:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_ltime
    call gh_json_find_val
    jnc .h_utot
    mov ebx, gh_hub_time
    mov ecx, 12
    call gh_json_read_str
.h_utot:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_utot
    call gh_json_find_val
    jnc .h_uon
    call gh_json_read_int
    jnc .h_uon
    mov [gh_units_total], eax
.h_uon:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_uon
    call gh_json_find_val
    jnc .do_zones
    call gh_json_read_int
    jnc .do_zones
    mov [gh_units_online], eax

    ; --- 2. "zones" array ---
.do_zones:
    mov esi, [gh_jp_start]
    mov edx, [gh_jp_end]
    mov edi, str_gh_k_zones
    call gh_json_find_val
    jnc .do_logs
    cmp byte [esi], '['
    jne .do_logs
    push esi
    call gh_json_skip_val
    mov [gh_arr_end], esi
    pop esi
    inc esi
    mov [gh_arr_start], esi

    ; Count total zones
    xor ecx, ecx
    mov edx, [gh_arr_end]
.zc_l:
    call gh_json_skip_ws
    cmp esi, edx
    jae .zc_done
    cmp byte [esi], ']'
    je .zc_done
    cmp byte [esi], '{'
    jne .zc_done
    inc ecx
    call gh_json_skip_val
    call gh_json_skip_ws
    cmp esi, edx
    jae .zc_done
    cmp byte [esi], ','
    jne .zc_done
    inc esi
    jmp .zc_l
.zc_done:
    mov [gh_zone_count], ecx
    test ecx, ecx
    jz .do_logs
    cmp [gh_zone_idx], ecx
    jb .zi_ok
    mov dword [gh_zone_idx], 0
.zi_ok:
    ; Locate selected zone [gh_z_start, gh_z_end)
    mov esi, [gh_arr_start]
    mov edx, [gh_arr_end]
    xor ecx, ecx
.zf_l:
    call gh_json_skip_ws
    cmp esi, edx
    jae .do_logs
    cmp byte [esi], '{'
    jne .do_logs
    push esi
    call gh_json_skip_val
    mov [gh_z_end], esi
    pop esi
    mov [gh_z_start], esi
    cmp ecx, [gh_zone_idx]
    je .got_zone
    mov esi, [gh_z_end]
    call gh_json_skip_ws
    cmp esi, edx
    jae .do_logs
    cmp byte [esi], ','
    jne .do_logs
    inc esi
    inc ecx
    jmp .zf_l

.got_zone:
    call gh_parse_active_zone

    ; --- 3. "recent_logs" array ---
.do_logs:
    mov esi, [gh_jp_start]
    mov edx, [gh_jp_end]
    mov edi, str_gh_k_logs
    call gh_json_find_val
    jnc .ok
    cmp byte [esi], '['
    jne .ok
    push esi
    call gh_json_skip_val
    mov [gh_arr_end], esi
    pop esi
    inc esi
    mov [gh_arr_start], esi
    mov edx, [gh_arr_end]

    ; Count total logs
    xor ecx, ecx
.lc_l:
    call gh_json_skip_ws
    cmp esi, edx
    jae .lc_d
    cmp byte [esi], ']'
    je .lc_d
    cmp byte [esi], '{'
    jne .lc_d
    inc ecx
    call gh_json_skip_val
    call gh_json_skip_ws
    cmp esi, edx
    jae .lc_d
    cmp byte [esi], ','
    jne .lc_d
    inc esi
    jmp .lc_l
.lc_d:
    test ecx, ecx
    jz .ok
    xor eax, eax                        ; skip oldest if > GH_LOG_MAX
    cmp ecx, GH_LOG_MAX
    jbe .l_sk_ok
    mov eax, ecx
    sub eax, GH_LOG_MAX
.l_sk_ok:
    mov esi, [gh_arr_start]
.l_sk_l:
    test eax, eax
    jz .l_rd_start
    call gh_json_skip_ws
    call gh_json_skip_val
    call gh_json_skip_ws
    cmp esi, edx
    jae .ok
    cmp byte [esi], ','
    jne .ok
    inc esi
    dec eax
    jmp .l_sk_l

.l_rd_start:
    xor ebp, ebp                        ; stored count
.l_rd_l:
    cmp ebp, GH_LOG_MAX
    jae .ok
    call gh_json_skip_ws
    cmp esi, edx
    jae .ok
    cmp byte [esi], '{'
    jne .ok
    push esi
    call gh_json_skip_val
    mov [gh_item_end], esi
    pop esi
    mov [gh_item_start], esi

    imul edi, ebp, GH_LOG_SZ
    add edi, gh_logs
    mov [gh_cur_ptr], edi
    mov byte [edi + 0], 0
    mov byte [edi + 1], 0
    mov byte [edi + 11], 0

    ; time
    push edx
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_time
    call gh_json_find_val
    jnc .lg_lvl
    mov ebx, [gh_cur_ptr]
    inc ebx
    mov ecx, 10
    call gh_json_read_str
.lg_lvl:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_level
    call gh_json_find_val
    jnc .lg_msg
    mov ebx, gh_tmp_str
    mov ecx, 16
    call gh_json_read_str
    jnc .lg_msg
    mov al, 0
    cmp byte [gh_tmp_str], 's'
    jne .lg_w
    mov al, 1
    jmp .lg_lset
.lg_w:
    cmp byte [gh_tmp_str], 'w'
    jne .lg_e
    mov al, 2
    jmp .lg_lset
.lg_e:
    cmp byte [gh_tmp_str], 'e'
    jne .lg_lset
    mov al, 3
.lg_lset:
    mov edi, [gh_cur_ptr]
    mov [edi + 0], al
.lg_msg:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_msg
    call gh_json_find_val
    jnc .lg_nx
    mov ebx, [gh_cur_ptr]
    add ebx, 11
    mov ecx, 84
    call gh_json_read_str
.lg_nx:
    pop edx
    inc ebp
    mov [gh_log_cnt], ebp
    mov esi, [gh_item_end]
    call gh_json_skip_ws
    cmp esi, edx
    jae .ok
    cmp byte [esi], ','
    jne .ok
    inc esi
    jmp .l_rd_l

.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; Parses selected zone slice [gh_z_start, gh_z_end)
gh_parse_active_zone:
    pushad
    ; Clear relays & DIs cleanly
    mov edi, gh_relays
    xor eax, eax
    mov ecx, (GH_RO_CNT * GH_RO_SZ) / 4
    rep stosd
    mov edi, gh_dis
    mov ecx, (GH_DI_CNT * GH_DI_SZ) / 4
    rep stosd

    ; Metadata
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_slot
    call gh_json_find_val
    jnc .z_name
    call gh_json_read_int
    jnc .z_name
    mov [gh_z_slot], eax
.z_name:
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_name
    call gh_json_find_val
    jnc .z_ip
    mov ebx, gh_z_name
    mov ecx, 24
    call gh_json_read_str
.z_ip:
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_ip
    call gh_json_find_val
    jnc .z_on
    mov ebx, gh_z_ip
    mov ecx, 20
    call gh_json_read_str
.z_on:
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_online
    call gh_json_find_val
    jnc .z_link
    call gh_json_read_bool
    jnc .z_link
    mov [gh_z_online], al

    ; "link"
.z_link:
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_link
    call gh_json_find_val
    jnc .z_alarms
    push esi
    call gh_json_skip_val
    mov [gh_sub_end], esi
    pop esi
    mov [gh_sub_start], esi
    mov edx, [gh_sub_end]

    mov edi, str_gh_k_type
    call gh_json_find_val
    jnc .lk_rssi
    mov ebx, gh_link_type
    mov ecx, 12
    call gh_json_read_str
.lk_rssi:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_rssi
    call gh_json_find_val
    jnc .lk_lat
    call gh_json_read_int
    jnc .lk_lat
    mov [gh_link_rssi], eax
.lk_lat:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_lat
    call gh_json_find_val
    jnc .lk_age
    call gh_json_read_int
    jnc .lk_age
    mov [gh_link_lat], eax
.lk_age:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_age
    call gh_json_find_val
    jnc .z_alarms
    call gh_json_read_int
    jnc .z_alarms
    mov [gh_link_age], eax

    ; "alarms" array
.z_alarms:
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_alarms
    call gh_json_find_val
    jnc .z_sens
    cmp byte [esi], '['
    jne .z_sens
    push esi
    call gh_json_skip_val
    mov [gh_arr_end], esi
    pop esi
    inc esi
    mov edx, [gh_arr_end]
    mov edi, gh_alarm_str
    mov byte [edi], 0
    xor ecx, ecx
.al_l:
    call gh_json_skip_ws
    cmp esi, edx
    jae .z_sens
    cmp byte [esi], ']'
    je .z_sens
    inc ecx
    mov [gh_alarm_cnt], ecx
    cmp byte [esi], '"'
    jne .al_obj
    push esi
    cmp ecx, 1
    je .al_st1
    mov byte [edi], ' '
    inc edi
.al_st1:
    mov ebx, gh_tmp_str
    mov ecx, 20
    call gh_json_read_str
    pop esi
    push esi
    mov esi, gh_tmp_str
    call copy_z_adv
    mov byte [edi], 0
    pop esi
.al_obj:
    call gh_json_skip_val
    call gh_json_skip_ws
    cmp esi, edx
    jae .z_sens
    cmp byte [esi], ','
    jne .z_sens
    inc esi
    mov ecx, [gh_alarm_cnt]
    cmp ecx, 3
    jb .al_l

    ; "sensors"
.z_sens:
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_sens
    call gh_json_find_val
    jnc .z_sp
    push esi
    call gh_json_skip_val
    mov [gh_sub_end], esi
    pop esi
    mov [gh_sub_start], esi
    mov edx, [gh_sub_end]

    mov edi, str_gh_k_htrh
    call gh_json_find_val
    jnc .sn_hsoil
    call gh_json_read_bool
    jnc .sn_hsoil
    mov [gh_has_trh], al
.sn_hsoil:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_hsoil
    call gh_json_find_val
    jnc .sn_tc
    call gh_json_read_bool
    jnc .sn_tc
    mov [gh_has_soil], al
.sn_tc:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_tc
    call gh_json_find_val
    jnc .sn_tf
    call gh_json_read_fixed100
    jnc .sn_tf
    mov [gh_temp_c], eax
.sn_tf:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_tf
    call gh_json_find_val
    jnc .sn_rh
    call gh_json_read_fixed100
    jnc .sn_rh
    mov [gh_temp_f], eax
.sn_rh:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_rh
    call gh_json_find_val
    jnc .sn_vpd
    call gh_json_read_fixed100
    jnc .sn_vpd
    mov [gh_rh], eax
.sn_vpd:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_vpd
    call gh_json_find_val
    jnc .sn_soil
    call gh_json_read_fixed100
    jnc .sn_soil
    mov [gh_vpd], eax
.sn_soil:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_soil
    call gh_json_find_val
    jnc .z_sp
    call gh_json_read_fixed100
    jnc .z_sp
    mov [gh_soil], eax

    ; "setpoints"
.z_sp:
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_sp
    call gh_json_find_val
    jnc .z_trend
    push esi
    call gh_json_skip_val
    mov [gh_sub_end], esi
    pop esi
    mov [gh_sub_start], esi
    mov edx, [gh_sub_end]

    mov edi, str_gh_k_auto
    call gh_json_find_val
    jnc .sp_lk
    call gh_json_read_bool
    jnc .sp_lk
    mov [gh_sp_auto], al
.sp_lk:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_lock
    call gh_json_find_val
    jnc .sp_cc
    call gh_json_read_bool
    jnc .sp_cc
    mov [gh_sp_lock], al
.sp_cc:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_coolc
    call gh_json_find_val
    jnc .sp_cf
    call gh_json_read_fixed100
    jnc .sp_cf
    mov [gh_sp_cool_c], eax
.sp_cf:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_coolf
    call gh_json_find_val
    jnc .sp_hc
    call gh_json_read_fixed100
    jnc .sp_hc
    mov [gh_sp_cool_f], eax
.sp_hc:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_heatc
    call gh_json_find_val
    jnc .sp_hf
    call gh_json_read_fixed100
    jnc .sp_hf
    mov [gh_sp_heat_c], eax
.sp_hf:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_heatf
    call gh_json_find_val
    jnc .sp_mr
    call gh_json_read_fixed100
    jnc .sp_mr
    mov [gh_sp_heat_f], eax
.sp_mr:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_mistrh
    call gh_json_find_val
    jnc .sp_mh
    call gh_json_read_fixed100
    jnc .sp_mh
    mov [gh_sp_mist_rh], eax
.sp_mh:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_misth
    call gh_json_find_val
    jnc .sp_so
    call gh_json_read_fixed100
    jnc .sp_so
    mov [gh_sp_mist_hyst], eax
.sp_so:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_soilsp
    call gh_json_find_val
    jnc .z_trend
    call gh_json_read_fixed100
    jnc .z_trend
    mov [gh_sp_soil_pct], eax

    ; "trend"
.z_trend:
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_trend
    call gh_json_find_val
    jnc .z_relays
    push esi
    call gh_json_skip_val
    mov [gh_sub_end], esi
    pop esi
    mov [gh_sub_start], esi
    mov edx, [gh_sub_end]

    mov edi, str_gh_k_scnt
    call gh_json_find_val
    jnc .tr_minc
    call gh_json_read_int
    jnc .tr_minc
    mov [gh_tr_cnt], eax
.tr_minc:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_tminc
    call gh_json_find_val
    jnc .tr_maxc
    call gh_json_read_fixed100
    jnc .tr_maxc
    mov [gh_tr_min_c], eax
.tr_maxc:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_tmaxc
    call gh_json_find_val
    jnc .tr_minf
    call gh_json_read_fixed100
    jnc .tr_minf
    mov [gh_tr_max_c], eax
.tr_minf:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_tminf
    call gh_json_find_val
    jnc .tr_maxf
    call gh_json_read_fixed100
    jnc .tr_maxf
    mov [gh_tr_min_f], eax
.tr_maxf:
    mov esi, [gh_sub_start]
    mov edx, [gh_sub_end]
    mov edi, str_gh_k_tmaxf
    call gh_json_find_val
    jnc .z_relays
    call gh_json_read_fixed100
    jnc .z_relays
    mov [gh_tr_max_f], eax

    ; "relays" array (8 channels)
.z_relays:
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_relays
    call gh_json_find_val
    jnc .z_dis
    cmp byte [esi], '['
    jne .z_dis
    push esi
    call gh_json_skip_val
    mov [gh_arr_end], esi
    pop esi
    inc esi
    mov edx, [gh_arr_end]
    xor ebp, ebp
.ro_l:
    cmp ebp, GH_RO_CNT
    jae .z_dis
    call gh_json_skip_ws
    cmp esi, edx
    jae .z_dis
    cmp byte [esi], '{'
    jne .z_dis
    push esi
    call gh_json_skip_val
    mov [gh_item_end], esi
    pop esi
    mov [gh_item_start], esi

    imul edi, ebp, GH_RO_SZ
    add edi, gh_relays
    mov [gh_cur_ptr], edi

    push edx
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_id
    call gh_json_find_val
    jnc .ro_nm
    mov ebx, [gh_cur_ptr]
    mov ecx, 6
    call gh_json_read_str
.ro_nm:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_name
    call gh_json_find_val
    jnc .ro_on
    mov ebx, [gh_cur_ptr]
    add ebx, 6
    mov ecx, 18
    call gh_json_read_str
.ro_on:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_on
    call gh_json_find_val
    jnc .ro_md
    call gh_json_read_bool
    jnc .ro_md
    mov edi, [gh_cur_ptr]
    mov [edi + 24], al
    test al, al
    jz .ro_md
    inc byte [gh_ro_active_cnt]
.ro_md:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_mode
    call gh_json_find_val
    jnc .ro_pd
    mov ebx, gh_tmp_str
    mov ecx, 10
    call gh_json_read_str
    jnc .ro_pd
    cmp byte [gh_tmp_str], 'a'
    jne .ro_pd
    mov edi, [gh_cur_ptr]
    mov byte [edi + 25], 1
.ro_pd:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_pend
    call gh_json_find_val
    jnc .ro_nx
    call gh_json_read_bool
    jnc .ro_nx
    mov edi, [gh_cur_ptr]
    mov [edi + 26], al
.ro_nx:
    pop edx
    inc ebp
    mov esi, [gh_item_end]
    call gh_json_skip_ws
    cmp esi, edx
    jae .z_dis
    cmp byte [esi], ','
    jne .z_dis
    inc esi
    jmp .ro_l

    ; "digital_inputs" array (8 channels)
.z_dis:
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_dis
    call gh_json_find_val
    jnc .z_hist
    cmp byte [esi], '['
    jne .z_hist
    push esi
    call gh_json_skip_val
    mov [gh_arr_end], esi
    pop esi
    inc esi
    mov edx, [gh_arr_end]
    xor ebp, ebp
.di_l:
    cmp ebp, GH_DI_CNT
    jae .z_hist
    call gh_json_skip_ws
    cmp esi, edx
    jae .z_hist
    cmp byte [esi], '{'
    jne .z_hist
    push esi
    call gh_json_skip_val
    mov [gh_item_end], esi
    pop esi
    mov [gh_item_start], esi

    imul edi, ebp, GH_DI_SZ
    add edi, gh_dis
    mov [gh_cur_ptr], edi

    push edx
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_id
    call gh_json_find_val
    jnc .di_nm
    mov ebx, [gh_cur_ptr]
    mov ecx, 6
    call gh_json_read_str
.di_nm:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_name
    call gh_json_find_val
    jnc .di_st
    mov ebx, [gh_cur_ptr]
    add ebx, 6
    mov ecx, 18
    call gh_json_read_str
.di_st:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_status
    call gh_json_find_val
    jnc .di_ac
    mov ebx, [gh_cur_ptr]
    add ebx, 24
    mov ecx, 8
    call gh_json_read_str
.di_ac:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_active
    call gh_json_find_val
    jnc .di_fl
    call gh_json_read_bool
    jnc .di_fl
    mov edi, [gh_cur_ptr]
    mov [edi + 32], al
.di_fl:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_fault
    call gh_json_find_val
    jnc .di_nx
    call gh_json_read_bool
    jnc .di_nx
    mov edi, [gh_cur_ptr]
    mov [edi + 33], al
    test al, al
    jz .di_nx
    inc byte [gh_di_fault_cnt]
.di_nx:
    pop edx
    inc ebp
    mov esi, [gh_item_end]
    call gh_json_skip_ws
    cmp esi, edx
    jae .z_hist
    cmp byte [esi], ','
    jne .z_hist
    inc esi
    jmp .di_l

    ; "history" array (keep latest GH_HIST_MAX=120 samples)
.z_hist:
    mov byte [gh_hist_t0], 0
    mov byte [gh_hist_t1], 0
    mov esi, [gh_z_start]
    mov edx, [gh_z_end]
    mov edi, str_gh_k_hist
    call gh_json_find_val
    jnc .done
    cmp byte [esi], '['
    jne .done
    push esi
    call gh_json_skip_val
    mov [gh_arr_end], esi
    pop esi
    inc esi
    mov [gh_arr_start], esi
    mov edx, [gh_arr_end]

    ; Count elements
    xor ecx, ecx
.hc_l:
    call gh_json_skip_ws
    cmp esi, edx
    jae .hc_d
    cmp byte [esi], ']'
    je .hc_d
    cmp byte [esi], '{'
    jne .hc_d
    inc ecx
    call gh_json_skip_val
    call gh_json_skip_ws
    cmp esi, edx
    jae .hc_d
    cmp byte [esi], ','
    jne .hc_d
    inc esi
    jmp .hc_l
.hc_d:
    test ecx, ecx
    jz .done
    xor eax, eax
    cmp ecx, GH_HIST_MAX
    jbe .h_sk_ok
    mov eax, ecx
    sub eax, GH_HIST_MAX
.h_sk_ok:
    mov esi, [gh_arr_start]
.h_sk_l:
    test eax, eax
    jz .h_rd_start
    call gh_json_skip_ws
    call gh_json_skip_val
    call gh_json_skip_ws
    cmp esi, edx
    jae .done
    cmp byte [esi], ','
    jne .done
    inc esi
    dec eax
    jmp .h_sk_l

.h_rd_start:
    xor ebp, ebp
.h_rd_l:
    cmp ebp, GH_HIST_MAX
    jae .done
    call gh_json_skip_ws
    cmp esi, edx
    jae .done
    cmp byte [esi], '{'
    jne .done
    push esi
    call gh_json_skip_val
    mov [gh_item_end], esi
    pop esi
    mov [gh_item_start], esi

    push edx
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_iso
    call gh_json_find_val
    jnc .hs_tc
    mov ebx, gh_tmp_str
    mov ecx, 32
    call gh_json_read_str
    jnc .hs_tc
    ; Extract HH:MM:SS from ISO timestamp "2026-12-26T17:01:31.423Z"
    push esi
    mov esi, gh_tmp_str + 11
    mov edi, gh_hist_t1
    call gh_copy_8
    test ebp, ebp
    jnz .hs_iso_d
    mov esi, gh_tmp_str + 11
    mov edi, gh_hist_t0
    call gh_copy_8
.hs_iso_d:
    pop esi
.hs_tc:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_tc
    call gh_json_find_val
    jnc .hs_tf
    call gh_json_read_fixed100
    jnc .hs_tf
    mov [gh_hist_tc + ebp*4], eax
.hs_tf:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_tf
    call gh_json_find_val
    jnc .hs_rh
    call gh_json_read_fixed100
    jnc .hs_rh
    mov [gh_hist_tf + ebp*4], eax
.hs_rh:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_rh
    call gh_json_find_val
    jnc .hs_vpd
    call gh_json_read_fixed100
    jnc .hs_vpd
    mov [gh_hist_rh + ebp*4], eax
.hs_vpd:
    mov esi, [gh_item_start]
    mov edx, [gh_item_end]
    mov edi, str_gh_k_vpd
    call gh_json_find_val
    jnc .hs_nx
    call gh_json_read_fixed100
    jnc .hs_nx
    mov [gh_hist_vpd + ebp*4], eax
.hs_nx:
    pop edx
    inc ebp
    mov [gh_hist_cnt], ebp
    mov esi, [gh_item_end]
    call gh_json_skip_ws
    cmp esi, edx
    jae .done
    cmp byte [esi], ','
    jne .done
    inc esi
    jmp .h_rd_l

.done:
    popad
    ret

; ============================================================================
; Input Handlers
; ============================================================================

; gh_handle_key: AL = ASCII or arrow key (0x81=left, 0x82=right)
gh_handle_key:
    pushad
    cmp byte [gh_edit_url], 1
    je .edit_url

    cmp al, 'r'
    je .do_ref
    cmp al, 'R'
    je .do_ref
    cmp al, 'u'
    je .do_unit
    cmp al, 'U'
    je .do_unit
    cmp al, 'f'
    je .set_f
    cmp al, 'F'
    je .set_f
    cmp al, 'c'
    je .set_c
    cmp al, 'C'
    je .set_c
    cmp al, 'a'
    je .do_auto
    cmp al, 'A'
    je .do_auto
    cmp al, '1'
    je .ch0
    cmp al, '2'
    je .ch1
    cmp al, '3'
    je .ch2
    cmp al, 0x81
    je .z_prev
    cmp al, 0x82
    je .z_next
    jmp .done

.do_ref:
    mov esi, str_gh_st_conn
    mov edi, gh_status_msg
    call gh_copy_z
    call term_live_flush
    call gh_fetch_status
    mov byte [gui_full_dirty], 1
    jmp .done
.do_unit:
    mov byte [gh_unit_override], 1
    xor byte [gh_use_f], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.set_f:
    mov byte [gh_unit_override], 1
    mov byte [gh_use_f], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.set_c:
    mov byte [gh_unit_override], 1
    mov byte [gh_use_f], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.do_auto:
    xor byte [gh_auto_poll], 1
    mov dword [gh_poll_sec], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.ch0:
    mov byte [gh_chart_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.ch1:
    mov byte [gh_chart_mode], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.ch2:
    mov byte [gh_chart_mode], 2
    mov byte [gui_full_dirty], 1
    jmp .done
.z_prev:
    cmp dword [gh_zone_count], 2
    jb .done
    cmp dword [gh_zone_idx], 0
    jne .zp_d
    mov eax, [gh_zone_count]
    dec eax
    mov [gh_zone_idx], eax
    jmp .zp_re
.zp_d:
    dec dword [gh_zone_idx]
.zp_re:
    call gh_reparse_cached
    mov byte [gui_full_dirty], 1
    jmp .done
.z_next:
    cmp dword [gh_zone_count], 2
    jb .done
    mov eax, [gh_zone_idx]
    inc eax
    cmp eax, [gh_zone_count]
    jb .zn_s
    xor eax, eax
.zn_s:
    mov [gh_zone_idx], eax
    call gh_reparse_cached
    mov byte [gui_full_dirty], 1
    jmp .done

.edit_url:
    cmp al, 27                          ; Esc cancels
    jne .eu_bs
    mov byte [gh_edit_url], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.eu_bs:
    cmp al, 8
    jne .eu_ent
    mov ecx, [gh_url_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [gh_url_buf + ecx], 0
    mov [gh_url_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.eu_ent:
    cmp al, 10
    jne .eu_ch
    mov byte [gh_edit_url], 0
    mov esi, str_gh_st_conn
    mov edi, gh_status_msg
    call gh_copy_z
    call term_live_flush
    call gh_fetch_status
    mov byte [gui_full_dirty], 1
    jmp .done
.eu_ch:
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    mov ecx, [gh_url_len]
    cmp ecx, GH_URL_MAX - 1
    jae .done
    mov [gh_url_buf + ecx], al
    inc ecx
    mov byte [gh_url_buf + ecx], 0
    mov [gh_url_len], ecx
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

gh_reparse_cached:
    cmp dword [gh_last_bytes], 0
    je .d
    mov esi, GH_BODY_BUF
    mov ecx, [gh_last_bytes]
    call gh_parse_json
.d:
    ret

; gh_handle_click: client-relative EAX=x, EBX=y
gh_handle_click:
    pushad
    ; Top control bar (y in [6..30))
    cmp ebx, 6
    jl .unfocus
    cmp ebx, 30
    jge .chk_strip

    ; URL edit box x in [120..500)
    cmp eax, 120
    jl .unfocus
    cmp eax, 500
    jge .chk_ref
    mov byte [gh_edit_url], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_ref:
    cmp eax, 506
    jl .unfocus
    cmp eax, 580
    jge .chk_auto
    mov byte [gh_edit_url], 0
    mov esi, str_gh_st_conn
    mov edi, gh_status_msg
    call gh_copy_z
    call term_live_flush
    call gh_fetch_status
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_auto:
    cmp eax, 586
    jl .unfocus
    cmp eax, 668
    jge .chk_unit
    mov byte [gh_edit_url], 0
    xor byte [gh_auto_poll], 1
    mov dword [gh_poll_sec], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_unit:
    cmp eax, 674
    jl .unfocus
    cmp eax, 740
    jge .unfocus
    mov byte [gh_edit_url], 0
    mov byte [gh_unit_override], 1
    xor byte [gh_use_f], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_strip:
    ; Zone switcher [<] [>] when gh_zone_count > 1 (y in [41..65))
    cmp ebx, 41
    jl .unfocus
    cmp ebx, 65
    jge .chk_chart
    cmp dword [gh_zone_count], 2
    jb .unfocus
    cmp eax, 210
    jl .unfocus
    cmp eax, 232
    jge .cz_gt
    cmp dword [gh_zone_idx], 0
    jne .cz_p
    mov eax, [gh_zone_count]
    dec eax
    mov [gh_zone_idx], eax
    jmp .cz_do
.cz_p:
    dec dword [gh_zone_idx]
.cz_do:
    call gh_reparse_cached
    mov byte [gui_full_dirty], 1
    jmp .done
.cz_gt:
    cmp eax, 236
    jl .unfocus
    cmp eax, 258
    jge .unfocus
    mov eax, [gh_zone_idx]
    inc eax
    cmp eax, [gh_zone_count]
    jb .cz_ns
    xor eax, eax
.cz_ns:
    mov [gh_zone_idx], eax
    call gh_reparse_cached
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_chart:
    ; Chart tabs y in [214..238)
    cmp ebx, 214
    jl .unfocus
    cmp ebx, 238
    jge .unfocus
    mov byte [gh_edit_url], 0
    cmp eax, 196
    jl .done
    cmp eax, 256
    jge .cc1
    mov byte [gh_chart_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.cc1:
    cmp eax, 262
    jl .done
    cmp eax, 318
    jge .cc2
    mov byte [gh_chart_mode], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.cc2:
    cmp eax, 324
    jl .done
    cmp eax, 380
    jge .done
    mov byte [gh_chart_mode], 2
    mov byte [gui_full_dirty], 1
    jmp .done

.unfocus:
    cmp byte [gh_edit_url], 0
    je .done
    mov byte [gh_edit_url], 0
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ============================================================================
; Formatting & Drawing Helpers
; ============================================================================

gh_copy_z:
    lodsb
    mov [edi], al
    inc edi
    test al, al
    jnz gh_copy_z
    ret

gh_copy_8:
    push ecx
    mov ecx, 8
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
    pop ecx
    ret

gh_adv_nul:
.l:
    cmp byte [edi], 0
    je .d
    inc edi
    jmp .l
.d:
    ret

; Case-insensitive exact match ESI vs EDI -> CF=1
gh_str_eq_ci:
    push eax
    push ebx
    push esi
    push edi
.l:
    mov al, [esi]
    mov bl, [edi]
    cmp al, 'A'
    jb .a
    cmp al, 'Z'
    ja .a
    add al, 32
.a:
    cmp bl, 'A'
    jb .b
    cmp bl, 'Z'
    ja .b
    add bl, 32
.b:
    cmp al, bl
    jne .no
    test al, al
    jz .yes
    inc esi
    inc edi
    jmp .l
.yes:
    pop edi
    pop esi
    pop ebx
    pop eax
    stc
    ret
.no:
    pop edi
    pop esi
    pop ebx
    pop eax
    clc
    ret

; gh_fmt_fixed0: signed EAX (x100) -> rounded integer string at EDI
gh_fmt_fixed0:
    pushad
    test eax, eax
    jns .pos
    mov byte [edi], '-'
    inc edi
    neg eax
.pos:
    add eax, 50
    xor edx, edx
    mov ebx, 100
    div ebx
    call fmt_dec
    popad
    ret

; gh_fmt_fixed1: signed EAX (x100) -> rounded "XX.X" string at EDI
gh_fmt_fixed1:
    pushad
    test eax, eax
    jns .pos
    mov byte [edi], '-'
    inc edi
    neg eax
.pos:
    add eax, 5
    xor edx, edx
    mov ebx, 10
    div ebx                             ; EAX = rounded tenths
    xor edx, edx
    div ebx                             ; EAX = int, EDX = tenth
    call fmt_dec
    call gh_adv_nul
    mov byte [edi], '.'
    inc edi
    add dl, '0'
    mov [edi], dl
    mov byte [edi + 1], 0
    popad
    ret

; gh_fmt_fixed2: signed EAX (x100) -> "X.XX" string at EDI
gh_fmt_fixed2:
    pushad
    test eax, eax
    jns .pos
    mov byte [edi], '-'
    inc edi
    neg eax
.pos:
    xor edx, edx
    mov ebx, 100
    div ebx
    call fmt_dec
    call gh_adv_nul
    mov byte [edi], '.'
    inc edi
    mov al, dl
    call fmt_dec2
    popad
    ret

; gh_draw_str_clip: EAX=x, EBX=y, ESI=str, EDI=fg, ECX=max_chars
gh_draw_str_clip:
    pushad
    mov edx, esi
    mov esi, edi
.l:
    test ecx, ecx
    jz .d
    push ecx
    mov cl, [edx]
    test cl, cl
    jz .d2
    call gfx_draw_char
    add eax, 8
    inc edx
    pop ecx
    dec ecx
    jmp .l
.d2:
    pop ecx
.d:
    popad
    ret

; gh_draw_str_2x: bold 16x32 string (narrower dot advance for crisp readouts)
; EAX=x, EBX=y, ESI=str, EDI=fg
gh_draw_str_2x:
    pushad
    mov ebp, esi
    mov esi, edi
.l:
    mov cl, [ebp]
    test cl, cl
    jz .d
    mov edx, GFX_ST_2X | GFX_ST_BOLD
    call gfx_draw_char_styled
    cmp cl, '.'
    jne .norm
    add eax, 11
    jmp .nx
.norm:
    add eax, 18
.nx:
    inc ebp
    jmp .l
.d:
    popad
    ret

; gh_draw_pill: EAX=abs_x, EBX=abs_y, ECX=w, EDX=h, ESI=bg, EDI=fg, EBP=str
gh_draw_pill:
    pushad
    call gfx_fill_rect
    mov esi, edi
    ; Center vertically for 16px font (h-16)/2
    mov esi, edx
    sub esi, 16
    sar esi, 1
    add ebx, esi
    ; Center horizontally using str_len
    push eax
    mov esi, ebp
    call str_len
    shl eax, 3
    sub ecx, eax
    sar ecx, 1
    pop eax
    add eax, ecx
    mov esi, ebp
    call gfx_draw_string
    popad
    ret

; Draw thick line from (gh_lx0, gh_ly0) to (gh_lx1, gh_ly1) in color gh_lcol
gh_draw_line_2px:
    pushad
    mov eax, [gh_lx0]
    mov ebx, [gh_ly0]
    mov ecx, [gh_lx1]
    mov edx, [gh_ly1]
    mov ebp, ecx
    sub ebp, eax                        ; dx
    test ebp, ebp
    jle .vert_only
    ; Step x from lx0..lx1 (at most ~7px per segment)
    xor esi, esi
.xl:
    cmp esi, ebp
    jg .done
    ; py = ly0 + (ly1 - ly0) * i / dx
    mov eax, [gh_ly1]
    sub eax, [gh_ly0]
    imul eax, esi
    cdq
    idiv ebp
    mov ebx, [gh_ly0]
    add ebx, eax
    mov eax, [gh_lx0]
    add eax, esi
    push esi
    mov ecx, 2
    mov edx, 2
    mov esi, [gh_lcol]
    call gfx_fill_rect
    pop esi
    inc esi
    jmp .xl
.vert_only:
    mov ecx, 2
    mov edx, 2
    mov esi, [gh_lcol]
    call gfx_fill_rect
.done:
    popad
    ret

; ============================================================================
; Main Renderer: draw_client_greenhouse
; Note: jumped to from draw_window (already did pushad). Must end with popad/ret.
; ============================================================================
draw_client_greenhouse:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    ; 1. Deep obsidian background
    mov esi, GH_COL_BG
    call gfx_fill_rect

    ; 2. Top Control Bar (y=0..36)
    mov edx, 36
    mov esi, GH_COL_BAR
    call gfx_fill_rect
    add ebx, 35
    mov esi, GH_COL_EMERALD
    call gfx_hline

    ; Mini greenhouse emblem (green house roof + stem)
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 10
    mov ecx, 16
    mov edx, 16
    mov esi, GH_COL_OK_BG
    call gfx_fill_rect
    mov esi, GH_COL_EMERALD_LT
    call gfx_rect_outline
    add eax, 6
    add ebx, 4
    mov ecx, 4
    mov edx, 8
    mov esi, GH_COL_EMERALD_LT
    call gfx_fill_rect

    mov eax, [cli_x]
    add eax, 32
    mov ebx, [cli_y]
    add ebx, 10
    mov esi, str_gh_hdr_lbl
    mov edi, GH_COL_EMERALD_LT
    call gfx_draw_string

    ; Editable URL box (x=120..500, y=6..30)
    mov eax, [cli_x]
    add eax, 120
    mov ebx, [cli_y]
    add ebx, 6
    mov ecx, 380
    mov edx, 24
    mov esi, GH_COL_PLOT
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    cmp byte [gh_edit_url], 1
    jne .ub_o
    mov esi, GH_COL_CYAN
.ub_o:
    call gfx_rect_outline
    add eax, 6
    add ebx, 4
    mov esi, gh_url_buf
    mov edx, [gh_url_len]
    cmp edx, 45
    jbe .ub_t
    add esi, edx
    sub esi, 45
    mov edx, 45
.ub_t:
    mov edi, GH_COL_TEXT
    call gfx_draw_string
    cmp byte [gh_edit_url], 1
    jne .ub_btns
    cmp dword [cur_win_active], 1
    jne .ub_btns
    cmp byte [cursor_blink], 1
    jne .ub_btns
    lea eax, [eax + edx*8]
    mov ecx, 2
    mov edx, 16
    mov esi, GH_COL_CYAN
    call gfx_fill_rect

.ub_btns:
    ; [Refresh] (506, w=74)
    mov eax, 506
    mov ebx, 6
    mov ecx, 74
    mov esi, str_gh_b_ref
    call diag_draw_btn

    ; [Auto:5s] / [Auto:--] (586, w=82)
    mov eax, 586
    mov ebx, 6
    mov ecx, 82
    mov esi, str_gh_b_auto_on
    cmp byte [gh_auto_poll], 1
    je .ab_d
    mov esi, str_gh_b_auto_off
.ab_d:
    call diag_draw_btn

    ; [Unit:F] / [Unit:C] (674, w=66)
    mov eax, 674
    mov ebx, 6
    mov ecx, 66
    mov esi, str_gh_b_uf
    cmp byte [gh_use_f], 1
    je .uf_d
    mov esi, str_gh_b_uc
.uf_d:
    call diag_draw_btn

    ; 3. Zone & Hub Status Strip (y=36..68)
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, 36
    mov ecx, [cli_w]
    mov edx, 32
    mov esi, GH_COL_STRIP
    call gfx_fill_rect
    add ebx, 31
    mov esi, GH_COL_BORDER
    call gfx_hline

    ; Status pill
    mov eax, [cli_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, 42
    mov ecx, 66
    mov edx, 20
    cmp byte [gh_has_data], 1
    jne .st_nodata
    cmp byte [gh_z_online], 1
    jne .st_off
    mov esi, GH_COL_EMERALD
    mov edi, 0x0004140A
    mov ebp, str_gh_p_online
    jmp .st_draw
.st_off:
    mov esi, GH_COL_RED
    mov edi, GH_COL_WHITE
    mov ebp, str_gh_p_offline
    jmp .st_draw
.st_nodata:
    mov esi, GH_COL_AMBER
    mov edi, 0x00181202
    mov ebp, str_gh_p_nodata
.st_draw:
    call gh_draw_pill

    ; If no data yet, draw centered empty / status panel and skip gauges
    cmp byte [gh_has_data], 1
    je .draw_live
    call gh_draw_empty_state
    call gh_draw_logs_footer
    popad
    ret

.draw_live:
    ; Zone name + slot
    mov edi, gh_line_buf
    mov esi, str_gh_zone_pfx
    call copy_z_adv
    mov esi, gh_z_name
    call copy_z_adv
    mov esi, str_gh_slot_pfx
    call copy_z_adv
    mov eax, [gh_z_slot]
    call fmt_dec
    call gh_adv_nul
    mov byte [edi], ')'
    mov byte [edi + 1], 0

    mov eax, [cli_x]
    add eax, 82
    mov ebx, [cli_y]
    add ebx, 44
    mov esi, gh_line_buf
    mov edi, GH_COL_WHITE
    mov ecx, 24
    call gh_draw_str_clip

    ; Zone switcher [<] [>] if multiple zones
    cmp dword [gh_zone_count], 2
    jb .draw_link
    mov eax, 210
    mov ebx, 41
    mov ecx, 22
    mov esi, str_gh_lt
    call diag_draw_btn
    mov eax, 236
    mov ebx, 41
    mov ecx, 22
    mov esi, str_gh_gt
    call diag_draw_btn

.draw_link:
    ; Link line: "192.168.1.225  WIFI -77dBm  72ms"
    mov edi, gh_line_buf
    mov esi, gh_z_ip
    call copy_z_adv
    mov byte [edi], ' '
    inc edi
    mov esi, gh_link_type
    call copy_z_adv
    mov byte [edi], ' '
    inc edi
    mov eax, [gh_link_rssi]
    test eax, eax
    jns .lk_rp
    mov byte [edi], '-'
    inc edi
    neg eax
.lk_rp:
    call fmt_dec
    call gh_adv_nul
    mov esi, str_gh_dbm_sp
    call copy_z_adv
    mov eax, [gh_link_lat]
    call fmt_dec
    call gh_adv_nul
    mov esi, str_gh_ms
    call copy_z_adv
    mov byte [edi], 0

    mov eax, [cli_x]
    add eax, 266
    mov ebx, [cli_y]
    add ebx, 44
    mov esi, gh_line_buf
    mov edi, GH_COL_MUTED
    mov ecx, 34
    call gh_draw_str_clip

    ; Hub summary: "1/1 17:05:19"
    mov edi, gh_line_buf
    mov eax, [gh_units_online]
    call fmt_dec
    call gh_adv_nul
    mov byte [edi], '/'
    inc edi
    mov eax, [gh_units_total]
    call fmt_dec
    call gh_adv_nul
    mov byte [edi], ' '
    inc edi
    mov esi, gh_hub_time
    call copy_z_adv
    mov byte [edi], 0

    mov eax, [cli_x]
    add eax, 548
    mov ebx, [cli_y]
    add ebx, 44
    mov esi, gh_line_buf
    mov edi, GH_COL_SKY
    call gfx_draw_string

    ; Right-aligned Alarm badge
    mov eax, [cli_x]
    add eax, 682
    mov ebx, [cli_y]
    add ebx, 42
    mov ecx, 102
    mov edx, 20
    cmp dword [gh_alarm_cnt], 0
    jne .al_bad
    mov esi, GH_COL_OK_BG
    mov edi, GH_COL_EMERALD_LT
    mov ebp, str_gh_p_noalm
    jmp .al_drw
.al_bad:
    mov esi, GH_COL_RED
    mov edi, GH_COL_WHITE
    mov ebp, str_gh_p_alarm
.al_drw:
    call gh_draw_pill

    ; 4. Hero Environment Cards Row (y=74..204, h=130)
    call gh_draw_card_temp
    call gh_draw_card_rh
    call gh_draw_card_vpd

    ; 5. Live Trend Sparkline Chart (y=212..338, h=126)
    call gh_draw_trend_chart

    ; 6. Hardware I/O Dual Matrix (y=346..518, h=172)
    call gh_draw_relays_panel
    call gh_draw_dis_panel

    ; 7. Recent Logs & Footer (y=524..608, h=84)
    call gh_draw_logs_footer

    popad
    ret

; ----------------------------------------------------------------------------
; Empty / Connecting / Error card
; ----------------------------------------------------------------------------
gh_draw_empty_state:
    pushad
    mov eax, [cli_x]
    add eax, 80
    mov ebx, [cli_y]
    add ebx, 150
    mov ecx, 634
    mov edx, 160
    mov esi, GH_COL_CARD
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    call gfx_rect_outline

    add eax, 28
    add ebx, 30
    mov esi, str_gh_emp_title
    mov edi, GH_COL_EMERALD_LT
    call gfx_draw_string

    add ebx, 34
    mov esi, gh_status_msg
    mov edi, GH_COL_AMBER
    mov ecx, 68
    call gh_draw_str_clip

    add ebx, 34
    mov esi, str_gh_emp_tip1
    mov edi, GH_COL_TEXT
    call gfx_draw_string

    add ebx, 24
    mov esi, str_gh_emp_tip2
    mov edi, GH_COL_MUTED
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; Card 1: Temperature (x=8..258, w=250, y=74..204, h=130)
; ----------------------------------------------------------------------------
gh_draw_card_temp:
    pushad
    mov eax, [cli_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, 74
    mov ecx, 250
    mov edx, 130
    mov esi, GH_COL_CARD
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    call gfx_rect_outline

    ; Header
    add eax, 10
    add ebx, 8
    mov esi, str_gh_c_temp
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    ; Select live / setpoint values according to gh_use_f
    cmp byte [gh_use_f], 1
    jne .use_c
    mov eax, [gh_temp_f]
    mov [gh_g_val], eax
    mov eax, [gh_sp_heat_f]
    mov [gh_g_lo], eax
    mov eax, [gh_sp_cool_f]
    mov [gh_g_hi], eax
    mov dword [gh_g_pad], 1500          ; +-15.0 F
    jmp .eval_zone
.use_c:
    mov eax, [gh_temp_c]
    mov [gh_g_val], eax
    mov eax, [gh_sp_heat_c]
    mov [gh_g_lo], eax
    mov eax, [gh_sp_cool_c]
    mov [gh_g_hi], eax
    mov dword [gh_g_pad], 1000          ; +-10.0 C

.eval_zone:
    mov eax, [gh_g_val]
    cmp eax, [gh_g_lo]
    jge .chk_hot
    mov dword [gh_g_col], GH_COL_SKY
    mov ebp, str_gh_p_cold
    mov esi, 0x000E2A48
    jmp .draw_t_pill
.chk_hot:
    cmp eax, [gh_g_hi]
    jle .is_opt
    mov dword [gh_g_col], GH_COL_RED
    mov ebp, str_gh_p_hot
    mov esi, GH_COL_RED_BG
    jmp .draw_t_pill
.is_opt:
    mov dword [gh_g_col], GH_COL_EMERALD_LT
    mov ebp, str_gh_p_opt
    mov esi, GH_COL_OK_BG

.draw_t_pill:
    mov eax, [cli_x]
    add eax, 180
    mov ebx, [cli_y]
    add ebx, 80
    mov ecx, 68
    mov edx, 18
    mov edi, [gh_g_col]
    call gh_draw_pill

    ; Big 2x bold temperature readout
    mov eax, [gh_g_val]
    mov edi, gh_line_buf
    call gh_fmt_fixed1
    call gh_adv_nul
    mov byte [edi], 0xF8                ; CP437 degree symbol
    inc edi
    mov byte [edi], 'F'
    cmp byte [gh_use_f], 1
    je .tu_ok
    mov byte [edi], 'C'
.tu_ok:
    mov byte [edi + 1], 0

    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 108
    mov esi, gh_line_buf
    mov edi, [gh_g_col]
    call gh_draw_str_2x

    ; Secondary unit readout (smaller)
    mov eax, [gh_temp_c]
    mov dl, 'C'
    cmp byte [gh_use_f], 1
    je .sec_ok
    mov eax, [gh_temp_f]
    mov dl, 'F'
.sec_ok:
    mov edi, gh_line_buf
    call gh_fmt_fixed1
    call gh_adv_nul
    mov byte [edi], 0xF8
    mov [edi + 1], dl
    mov byte [edi + 2], 0
    mov eax, [cli_x]
    add eax, 152
    mov ebx, [cli_y]
    add ebx, 120
    mov esi, gh_line_buf
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    ; 3-segment thermal gauge bar (x=cli_x+20, y=cli_y+152, w=226, h=12)
    ; Scale: [lo - pad, hi + pad]
    mov eax, [gh_g_lo]
    sub eax, [gh_g_pad]
    mov [gh_g_min], eax
    mov eax, [gh_g_hi]
    add eax, [gh_g_pad]
    mov [gh_g_max], eax

    ; Segment 1: Cold (Blue)
    mov eax, [cli_x]
    add eax, 20
    mov ebx, [cli_y]
    add ebx, 154
    mov ecx, 226
    mov edx, 10
    mov esi, GH_COL_BLUE
    call gfx_fill_rect

    ; Compute pixel x offsets of lo and hi within [0..226]
    mov eax, [gh_g_lo]
    call gh_scale_226
    mov [gh_px1], eax
    mov eax, [gh_g_hi]
    call gh_scale_226
    mov [gh_px2], eax

    ; Segment 2: Optimal (Emerald)
    mov eax, [cli_x]
    add eax, 20
    add eax, [gh_px1]
    mov ecx, [gh_px2]
    sub ecx, [gh_px1]
    test ecx, ecx
    jle .t_seg3
    mov ebx, [cli_y]
    add ebx, 154
    mov edx, 10
    mov esi, GH_COL_EMERALD
    call gfx_fill_rect

.t_seg3:
    ; Segment 3: Hot (Red)
    mov eax, [cli_x]
    add eax, 20
    add eax, [gh_px2]
    mov ecx, 226
    sub ecx, [gh_px2]
    test ecx, ecx
    jle .t_needle
    mov ebx, [cli_y]
    add ebx, 154
    mov edx, 10
    mov esi, GH_COL_RED
    call gfx_fill_rect

.t_needle:
    mov eax, [gh_g_val]
    call gh_scale_226
    add eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 149
    mov ecx, 4
    mov edx, 20
    mov esi, GH_COL_WHITE
    call gfx_fill_rect

    ; Setpoint labels
    mov edi, gh_line_buf
    mov esi, str_gh_heat_l
    call copy_z_adv
    mov eax, [gh_g_lo]
    call gh_fmt_fixed0
    call gh_adv_nul
    mov byte [edi], 0xF8
    mov byte [edi + 1], 0
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [cli_y]
    add ebx, 178
    mov esi, gh_line_buf
    mov edi, GH_COL_SKY
    call gfx_draw_string

    mov edi, gh_line_buf
    mov esi, str_gh_cool_l
    call copy_z_adv
    mov eax, [gh_g_hi]
    call gh_fmt_fixed0
    call gh_adv_nul
    mov byte [edi], 0xF8
    mov byte [edi + 1], 0
    mov eax, [cli_x]
    add eax, 160
    mov ebx, [cli_y]
    add ebx, 178
    mov esi, gh_line_buf
    mov edi, GH_COL_RED
    call gfx_draw_string

    popad
    ret

; Scales EAX within [gh_g_min, gh_g_max] -> 0..226
gh_scale_226:
    push ebx
    push edx
    mov ebx, [gh_g_max]
    sub ebx, [gh_g_min]
    cmp ebx, 1
    jge .ok
    mov ebx, 1
.ok:
    sub eax, [gh_g_min]
    test eax, eax
    jns .c_hi
    xor eax, eax
    jmp .d
.c_hi:
    cmp eax, ebx
    jle .mul
    mov eax, 226
    jmp .d
.mul:
    imul eax, 226
    xor edx, edx
    div ebx
.d:
    pop edx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; Card 2: Humidity & Soil (x=266..516, w=250, y=74..204, h=130)
; ----------------------------------------------------------------------------
gh_draw_card_rh:
    pushad
    mov eax, [cli_x]
    add eax, 266
    mov ebx, [cli_y]
    add ebx, 74
    mov ecx, 250
    mov edx, 130
    mov esi, GH_COL_CARD
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    call gfx_rect_outline

    add eax, 10
    add ebx, 8
    mov esi, str_gh_c_rh
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    ; Status pill: DRY/MIST if RH < mist_on_rh
    mov eax, [gh_rh]
    cmp eax, [gh_sp_mist_rh]
    jge .rh_ok
    mov dword [gh_g_col], GH_COL_AMBER
    mov esi, 0x002B1F0A
    mov ebp, str_gh_p_mist
    jmp .rh_pill
.rh_ok:
    mov dword [gh_g_col], GH_COL_SKY
    mov esi, 0x000A2438
    mov ebp, str_gh_p_ok
.rh_pill:
    mov eax, [cli_x]
    add eax, 444
    mov ebx, [cli_y]
    add ebx, 80
    mov ecx, 62
    mov edx, 18
    mov edi, [gh_g_col]
    call gh_draw_pill

    ; 2x Bold RH value
    mov eax, [gh_rh]
    mov edi, gh_line_buf
    call gh_fmt_fixed1
    call gh_adv_nul
    mov byte [edi], '%'
    mov byte [edi + 1], 0
    mov eax, [cli_x]
    add eax, 276
    mov ebx, [cli_y]
    add ebx, 108
    mov esi, gh_line_buf
    mov edi, GH_COL_SKY
    call gh_draw_str_2x

    ; 0..100% Humidity Bar
    mov eax, [cli_x]
    add eax, 278
    mov ebx, [cli_y]
    add ebx, 148
    mov ecx, 226
    mov edx, 10
    mov esi, GH_COL_PLOT
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    call gfx_rect_outline

    mov eax, [gh_rh]
    mov dword [gh_g_min], 0
    mov dword [gh_g_max], 10000
    call gh_scale_226
    mov ecx, eax
    mov eax, [cli_x]
    add eax, 278
    mov ebx, [cli_y]
    add ebx, 149
    mov edx, 8
    mov esi, GH_COL_SKY
    call gfx_fill_rect

    ; Mist setpoint amber tick
    mov eax, [gh_sp_mist_rh]
    call gh_scale_226
    add eax, [cli_x]
    add eax, 277
    mov ebx, [cli_y]
    add ebx, 144
    mov ecx, 3
    mov edx, 18
    mov esi, GH_COL_AMBER
    call gfx_fill_rect

    ; Caption: "Mist < 55%  (hyst 6%)"
    mov edi, gh_line_buf
    mov esi, str_gh_mist_l
    call copy_z_adv
    mov eax, [gh_sp_mist_rh]
    call gh_fmt_fixed0
    call gh_adv_nul
    mov esi, str_gh_hyst_l
    call copy_z_adv
    mov eax, [gh_sp_mist_hyst]
    call gh_fmt_fixed0
    call gh_adv_nul
    mov word [edi], 0x2925              ; "%)"
    mov byte [edi + 2], 0
    mov eax, [cli_x]
    add eax, 278
    mov ebx, [cli_y]
    add ebx, 165
    mov esi, gh_line_buf
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    ; Soil probe row
    mov eax, [cli_x]
    add eax, 278
    mov ebx, [cli_y]
    add ebx, 182
    cmp byte [gh_has_soil], 1
    je .soil_on
    mov esi, str_gh_soil_no
    mov edi, GH_COL_MUTED
    call gfx_draw_string
    popad
    ret
.soil_on:
    mov edi, gh_line_buf
    mov esi, str_gh_soil_l
    call copy_z_adv
    mov eax, [gh_soil]
    call gh_fmt_fixed0
    call gh_adv_nul
    mov byte [edi], '%'
    mov byte [edi + 1], 0
    mov esi, gh_line_buf
    mov edi, GH_COL_EMERALD_LT
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; Card 3: VPD & Climate (x=524..786, w=262, y=74..204, h=130)
; ----------------------------------------------------------------------------
gh_draw_card_vpd:
    pushad
    mov eax, [cli_x]
    add eax, 524
    mov ebx, [cli_y]
    add ebx, 74
    mov ecx, 262
    mov edx, 130
    mov esi, GH_COL_CARD
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    call gfx_rect_outline

    add eax, 10
    add ebx, 8
    mov esi, str_gh_c_vpd
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    ; Grower VPD band classification (x100 kPa)
    mov eax, [gh_vpd]
    cmp eax, 40
    jge .v1
    mov dword [gh_g_col], GH_COL_BLUE
    mov esi, 0x000E203C
    mov ebp, str_gh_v_hum
    jmp .v_pill
.v1:
    cmp eax, 80
    jge .v2
    mov dword [gh_g_col], GH_COL_TEAL
    mov esi, 0x000C282A
    mov ebp, str_gh_v_prop
    jmp .v_pill
.v2:
    cmp eax, 126
    jge .v3
    mov dword [gh_g_col], GH_COL_EMERALD_LT
    mov esi, GH_COL_OK_BG
    mov ebp, str_gh_p_opt
    jmp .v_pill
.v3:
    cmp eax, 161
    jge .v4
    mov dword [gh_g_col], GH_COL_AMBER
    mov esi, 0x002B1F0A
    mov ebp, str_gh_v_warm
    jmp .v_pill
.v4:
    mov dword [gh_g_col], GH_COL_RED
    mov esi, GH_COL_RED_BG
    mov ebp, str_gh_v_strs
.v_pill:
    mov eax, [cli_x]
    add eax, 694
    mov ebx, [cli_y]
    add ebx, 80
    mov ecx, 82
    mov edx, 18
    mov edi, [gh_g_col]
    call gh_draw_pill

    ; 2x Bold VPD readout
    mov eax, [gh_vpd]
    mov edi, gh_line_buf
    call gh_fmt_fixed2
    mov eax, [cli_x]
    add eax, 536
    mov ebx, [cli_y]
    add ebx, 108
    mov esi, gh_line_buf
    mov edi, [gh_g_col]
    call gh_draw_str_2x

    add eax, 76
    add ebx, 14
    mov esi, str_gh_kpa
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    ; 5-band VPD spectrum bar (x=cli_x+536, y=cli_y+148, w=238, h=10)
    ; 0.00..2.00 kPa -> 5 segments: 48 + 47 + 54 + 42 + 47 = 238
    mov eax, [cli_x]
    add eax, 536
    mov ebx, [cli_y]
    add ebx, 148
    mov edx, 10

    mov ecx, 48
    mov esi, GH_COL_BLUE
    call gfx_fill_rect
    add eax, 48
    mov ecx, 47
    mov esi, GH_COL_TEAL
    call gfx_fill_rect
    add eax, 47
    mov ecx, 54
    mov esi, GH_COL_EMERALD
    call gfx_fill_rect
    add eax, 54
    mov ecx, 42
    mov esi, GH_COL_AMBER
    call gfx_fill_rect
    add eax, 42
    mov ecx, 47
    mov esi, GH_COL_RED
    call gfx_fill_rect

    ; Needle at vpd / 200 * 238
    mov eax, [gh_vpd]
    test eax, eax
    jns .vn_hi
    xor eax, eax
    jmp .vn_ok
.vn_hi:
    cmp eax, 200
    jle .vn_m
    mov eax, 234
    jmp .vn_ok
.vn_m:
    imul eax, 234
    xor edx, edx
    mov ebx, 200
    div ebx
.vn_ok:
    add eax, [cli_x]
    add eax, 536
    mov ebx, [cli_y]
    add ebx, 144
    mov ecx, 4
    mov edx, 18
    mov esi, GH_COL_WHITE
    call gfx_fill_rect

    ; AUTO & DI3 LOCK pills
    mov eax, [cli_x]
    add eax, 536
    mov ebx, [cli_y]
    add ebx, 174
    mov ecx, 84
    mov edx, 20
    cmp byte [gh_sp_auto], 1
    jne .au_off
    mov esi, GH_COL_OK_BG
    mov edi, GH_COL_EMERALD_LT
    mov ebp, str_gh_p_autoon
    jmp .au_dr
.au_off:
    mov esi, GH_COL_SLATE
    mov edi, GH_COL_MUTED
    mov ebp, str_gh_p_autooff
.au_dr:
    call gh_draw_pill

    mov eax, [cli_x]
    add eax, 628
    mov ebx, [cli_y]
    add ebx, 174
    mov ecx, 84
    mov edx, 20
    cmp byte [gh_sp_lock], 1
    jne .lk_off
    mov esi, 0x000A2438
    mov edi, GH_COL_CYAN
    mov ebp, str_gh_p_lockon
    jmp .lk_dr
.lk_off:
    mov esi, GH_COL_SLATE
    mov edi, GH_COL_MUTED
    mov ebp, str_gh_p_lockoff
.lk_dr:
    call gh_draw_pill

    popad
    ret

; ----------------------------------------------------------------------------
; Live Trend Sparkline Chart (x=8..786, w=778, y=212..338, h=126)
; ----------------------------------------------------------------------------
gh_draw_trend_chart:
    pushad
    mov eax, [cli_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, 212
    mov ecx, 778
    mov edx, 126
    mov esi, 0x000A1622
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    call gfx_rect_outline

    ; Header label + tabs
    add eax, 10
    add ebx, 6
    mov esi, str_gh_tr_hdr
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    ; Sample count
    mov edi, gh_line_buf
    mov byte [edi], '('
    inc edi
    mov eax, [gh_hist_cnt]
    call fmt_dec
    call gh_adv_nul
    mov esi, str_gh_pts_end
    call copy_z_adv
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 104
    mov ebx, [cli_y]
    add ebx, 218
    mov esi, gh_line_buf
    mov edi, GH_COL_SKY
    call gfx_draw_string

    ; 3 clickable tabs
    mov edi, 0
    mov esi, str_gh_tb_temp
    mov eax, 196
    mov ecx, 60
    call gh_draw_chart_tab

    mov edi, 1
    mov esi, str_gh_tb_rh
    mov eax, 262
    mov ecx, 56
    call gh_draw_chart_tab

    mov edi, 2
    mov esi, str_gh_tb_vpd
    mov eax, 324
    mov ecx, 56
    call gh_draw_chart_tab

    ; Plot box (x=cli_x+68, y=cli_y+242, w=704, h=74)
    mov eax, [cli_x]
    add eax, 68
    mov ebx, [cli_y]
    add ebx, 242
    mov ecx, 704
    mov edx, 74
    mov esi, GH_COL_PLOT
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    call gfx_rect_outline

    ; 3 horizontal gridlines
    add ebx, 18
    mov esi, GH_COL_GRID
    call gfx_hline
    add ebx, 19
    call gfx_hline
    add ebx, 19
    call gfx_hline

    ; Choose metric array & styling
    cmp byte [gh_chart_mode], 1
    je .cm_rh
    cmp byte [gh_chart_mode], 2
    je .cm_vpd
    ; Temp
    mov eax, gh_hist_tf
    cmp byte [gh_use_f], 1
    je .cm_t_ok
    mov eax, gh_hist_tc
.cm_t_ok:
    mov [gh_c_arr], eax
    mov dword [gh_c_col], GH_COL_CYAN
    mov dword [gh_c_fill], 0x000C2936
    mov dword [gh_c_minspan], 100       ; >= 1.0 deg
    jmp .cm_scan
.cm_rh:
    mov dword [gh_c_arr], gh_hist_rh
    mov dword [gh_c_col], GH_COL_SKY
    mov dword [gh_c_fill], 0x000C213A
    mov dword [gh_c_minspan], 200       ; >= 2.0 %
    jmp .cm_scan
.cm_vpd:
    mov dword [gh_c_arr], gh_hist_vpd
    mov dword [gh_c_col], GH_COL_AMBER
    mov dword [gh_c_fill], 0x00241D0B
    mov dword [gh_c_minspan], 20        ; >= 0.20 kPa

.cm_scan:
    mov ecx, [gh_hist_cnt]
    test ecx, ecx
    jz .no_hist

    mov esi, [gh_c_arr]
    mov eax, [esi]
    mov ebx, eax
    mov edx, 1
.mm_l:
    cmp edx, ecx
    jae .mm_done
    mov edi, [esi + edx*4]
    cmp edi, eax
    jge .mm_hi
    mov eax, edi
.mm_hi:
    cmp edi, ebx
    jle .mm_nx
    mov ebx, edi
.mm_nx:
    inc edx
    jmp .mm_l
.mm_done:
    mov [gh_c_rmin], eax
    mov [gh_c_rmax], ebx

    ; Pad range to minspan
    mov edx, ebx
    sub edx, eax
    cmp edx, [gh_c_minspan]
    jge .pad_ok
    mov edi, [gh_c_minspan]
    sub edi, edx
    sar edi, 1
    sub eax, edi
    add ebx, edi
.pad_ok:
    mov [gh_c_ymin], eax
    mov [gh_c_ymax], ebx
    mov edx, ebx
    sub edx, eax
    cmp edx, 1
    jge .sp_ok
    mov edx, 1
.sp_ok:
    mov [gh_c_span], edx

    ; Draw right-aligned Min / Max / Now summary
    mov edi, gh_line_buf
    mov esi, str_gh_min_l
    call copy_z_adv
    mov eax, [gh_c_rmin]
    call gh_fmt_chart_val
    call gh_adv_nul
    mov esi, str_gh_max_l
    call copy_z_adv
    mov eax, [gh_c_rmax]
    call gh_fmt_chart_val
    call gh_adv_nul
    mov esi, str_gh_now_l
    call copy_z_adv
    mov esi, [gh_c_arr]
    mov ecx, [gh_hist_cnt]
    mov eax, [esi + ecx*4 - 4]
    call gh_fmt_chart_val
    mov eax, [cli_x]
    add eax, 412
    mov ebx, [cli_y]
    add ebx, 218
    mov esi, gh_line_buf
    mov edi, [gh_c_col]
    call gfx_draw_string

    ; Draw Y-axis labels (top, mid, bot)
    mov eax, [gh_c_ymax]
    mov edi, gh_line_buf
    call gh_fmt_chart_val
    mov eax, [cli_x]
    add eax, 16
    mov ebx, [cli_y]
    add ebx, 240
    mov esi, gh_line_buf
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    mov eax, [gh_c_ymin]
    add eax, [gh_c_ymax]
    sar eax, 1
    mov edi, gh_line_buf
    call gh_fmt_chart_val
    mov eax, [cli_x]
    add eax, 16
    mov ebx, [cli_y]
    add ebx, 272
    mov esi, gh_line_buf
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    mov eax, [gh_c_ymin]
    mov edi, gh_line_buf
    call gh_fmt_chart_val
    mov eax, [cli_x]
    add eax, 16
    mov ebx, [cli_y]
    add ebx, 302
    mov esi, gh_line_buf
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    ; Plot samples across w=700, h=66 (top=cli_y+246, bot=cli_y+312)
    mov dword [gh_prev_valid], 0
    xor ecx, ecx
.pl_l:
    cmp ecx, [gh_hist_cnt]
    jae .pl_done

    ; Compute px
    mov eax, [cli_x]
    add eax, 70
    cmp dword [gh_hist_cnt], 1
    jbe .px_ok
    push eax
    mov eax, ecx
    imul eax, 700
    mov ebx, [gh_hist_cnt]
    dec ebx
    xor edx, edx
    div ebx
    pop ebx
    add eax, ebx
.px_ok:
    mov [gh_lx1], eax

    ; Compute py = (cli_y + 312) - ((val - ymin) * 66 / span)
    mov esi, [gh_c_arr]
    mov eax, [esi + ecx*4]
    sub eax, [gh_c_ymin]
    imul eax, 66
    cdq
    idiv dword [gh_c_span]
    mov ebx, [cli_y]
    add ebx, 312
    sub ebx, eax
    mov [gh_ly1], ebx

    ; Subtle shaded area vertical bar from py down to bottom (cli_y + 315)
    push ecx
    mov eax, [gh_lx1]
    mov ebx, [gh_ly1]
    mov ecx, 4
    mov edx, [cli_y]
    add edx, 315
    sub edx, ebx
    test edx, edx
    jle .no_fill
    mov esi, [gh_c_fill]
    call gfx_fill_rect
.no_fill:
    pop ecx

    ; Connect segment
    cmp dword [gh_prev_valid], 1
    jne .set_prev
    mov eax, [gh_c_col]
    mov [gh_lcol], eax
    call gh_draw_line_2px
.set_prev:
    mov eax, [gh_lx1]
    mov [gh_lx0], eax
    mov eax, [gh_ly1]
    mov [gh_ly0], eax
    mov dword [gh_prev_valid], 1

    inc ecx
    jmp .pl_l
.pl_done:
    ; Bright dot on latest sample
    mov eax, [gh_lx0]
    sub eax, 2
    mov ebx, [gh_ly0]
    sub ebx, 2
    mov ecx, 5
    mov edx, 5
    mov esi, GH_COL_WHITE
    call gfx_fill_rect

    ; X-axis timestamps
    mov eax, [cli_x]
    add eax, 68
    mov ebx, [cli_y]
    add ebx, 320
    mov esi, gh_hist_t0
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 360
    mov esi, str_gh_hist_lbl
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 706
    mov esi, gh_hist_t1
    mov edi, GH_COL_MUTED
    call gfx_draw_string
.no_hist:
    popad
    ret

gh_fmt_chart_val:
    cmp byte [gh_chart_mode], 2
    je gh_fmt_fixed2
    jmp gh_fmt_fixed1

; Draws chart tab (client-rel EAX=x, ECX=w, EDI=mode, ESI=label)
gh_draw_chart_tab:
    pushad
    add eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, 215
    mov edx, 22
    push esi
    movzx ebp, byte [gh_chart_mode]
    cmp ebp, edi
    jne .inact
    mov esi, 0x00133044
    call gfx_fill_rect
    mov esi, GH_COL_CYAN
    call gfx_rect_outline
    mov edi, GH_COL_CYAN
    jmp .txt
.inact:
    mov esi, GH_COL_BAR
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    call gfx_rect_outline
    mov edi, GH_COL_MUTED
.txt:
    pop esi
    add eax, 6
    add ebx, 3
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; 8RO Relay Outputs Matrix (x=8..392, w=384, y=346..518, h=172)
; ----------------------------------------------------------------------------
gh_draw_relays_panel:
    pushad
    mov eax, [cli_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, 346
    mov ecx, 384
    mov edx, 172
    mov esi, GH_COL_CARD
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    call gfx_rect_outline

    add eax, 10
    add ebx, 6
    mov esi, str_gh_ro_hdr
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    ; Right badge "N/8 ACTIVE"
    mov edi, gh_line_buf
    movzx eax, byte [gh_ro_active_cnt]
    call fmt_dec
    call gh_adv_nul
    mov esi, str_gh_ro_act
    call copy_z_adv
    mov byte [edi], 0

    mov eax, [cli_x]
    add eax, 286
    mov ebx, [cli_y]
    add ebx, 351
    mov ecx, 96
    mov edx, 18
    mov esi, GH_COL_SLATE
    mov edi, GH_COL_MUTED
    cmp byte [gh_ro_active_cnt], 0
    je .rb_dr
    mov esi, GH_COL_OK_BG
    mov edi, GH_COL_EMERALD_LT
.rb_dr:
    mov ebp, gh_line_buf
    call gh_draw_pill

    ; 2 cols x 4 rows
    xor ebp, ebp
.ro_loop:
    cmp ebp, GH_RO_CNT
    jae .ro_done
    imul esi, ebp, GH_RO_SZ
    add esi, gh_relays
    mov [gh_cur_ptr], esi

    ; col = ebp & 1, row = ebp >> 1
    mov eax, ebp
    and eax, 1
    imul eax, 186
    add eax, [cli_x]
    add eax, 18
    mov ebx, ebp
    shr ebx, 1
    imul ebx, 34
    add ebx, [cli_y]
    add ebx, 375
    mov [gh_tx], eax
    mov [gh_ty], ebx

    ; Tile bg + border
    mov ecx, 178
    mov edx, 30
    mov esi, 0x000F2030
    mov edi, GH_COL_BORDER
    mov ebx, [gh_cur_ptr]
    cmp byte [ebx + 24], 1              ; on?
    jne .ro_t_dr
    mov esi, GH_COL_OK_BG
    mov edi, GH_COL_EMERALD
.ro_t_dr:
    mov ebx, [gh_ty]
    call gfx_fill_rect
    mov esi, edi
    call gfx_rect_outline

    ; LED strip
    add eax, 4
    add ebx, 5
    mov ecx, 7
    mov edx, 20
    mov edi, [gh_cur_ptr]
    mov esi, GH_COL_SLATE
    cmp byte [edi + 24], 1
    jne .ro_led_p
    mov esi, GH_COL_EMERALD
    jmp .ro_led_d
.ro_led_p:
    cmp byte [edi + 26], 1
    jne .ro_led_d
    mov esi, GH_COL_AMBER
.ro_led_d:
    call gfx_fill_rect

    ; Name: "RO1" + short name
    mov eax, [gh_tx]
    add eax, 14
    mov ebx, [gh_ty]
    add ebx, 7
    mov esi, [gh_cur_ptr]
    add esi, 6
    mov edi, GH_COL_TEXT
    mov ecx, 12
    call gh_draw_str_clip

    ; ON/OFF pill
    mov eax, [gh_tx]
    add eax, 122
    mov ebx, [gh_ty]
    add ebx, 6
    mov ecx, 34
    mov edx, 18
    mov esi, [gh_cur_ptr]
    cmp byte [esi + 24], 1
    jne .ro_off
    mov esi, GH_COL_EMERALD
    mov edi, 0x0004140A
    mov ebp, str_gh_on
    jmp .ro_st_d
.ro_off:
    mov esi, GH_COL_SLATE
    mov edi, GH_COL_MUTED
    mov ebp, str_gh_off
.ro_st_d:
    call gh_draw_pill

    ; Mode char ('A' or 'M')
    mov eax, [gh_tx]
    add eax, 162
    mov ebx, [gh_ty]
    add ebx, 7
    mov edx, [gh_cur_ptr]
    mov cl, 'M'
    mov esi, GH_COL_MUTED
    cmp byte [edx + 25], 1
    jne .ro_md_d
    mov cl, 'A'
    mov esi, GH_COL_CYAN
.ro_md_d:
    call gfx_draw_char

    ; Restore loop index EBP (clobbered by pill)
    mov eax, [gh_cur_ptr]
    sub eax, gh_relays
    xor edx, edx
    mov ecx, GH_RO_SZ
    div ecx
    mov ebp, eax
    inc ebp
    jmp .ro_loop

.ro_done:
    popad
    ret

; ----------------------------------------------------------------------------
; 8DI Digital Inputs Matrix (x=400..786, w=386, y=346..518, h=172)
; ----------------------------------------------------------------------------
gh_draw_dis_panel:
    pushad
    mov eax, [cli_x]
    add eax, 400
    mov ebx, [cli_y]
    add ebx, 346
    mov ecx, 386
    mov edx, 172
    mov esi, GH_COL_CARD
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    call gfx_rect_outline

    add eax, 10
    add ebx, 6
    mov esi, str_gh_di_hdr
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    ; Right badge "N FAULTS" or "ALL OK"
    mov eax, [cli_x]
    add eax, 678
    mov ebx, [cli_y]
    add ebx, 351
    mov ecx, 98
    mov edx, 18
    cmp byte [gh_di_fault_cnt], 0
    jne .di_has_flt
    mov esi, GH_COL_OK_BG
    mov edi, GH_COL_EMERALD_LT
    mov ebp, str_gh_di_allok
    jmp .di_hb_d
.di_has_flt:
    mov edi, gh_line_buf
    movzx eax, byte [gh_di_fault_cnt]
    call fmt_dec
    call gh_adv_nul
    mov esi, str_gh_di_flt
    call copy_z_adv
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 678
    mov esi, GH_COL_RED_BG
    mov edi, GH_COL_RED
    mov ebp, gh_line_buf
.di_hb_d:
    call gh_draw_pill

    ; 2 cols x 4 rows
    xor ebp, ebp
.di_loop:
    cmp ebp, GH_DI_CNT
    jae .di_done
    imul esi, ebp, GH_DI_SZ
    add esi, gh_dis
    mov [gh_cur_ptr], esi

    mov eax, ebp
    and eax, 1
    imul eax, 187
    add eax, [cli_x]
    add eax, 410
    mov ebx, ebp
    shr ebx, 1
    imul ebx, 34
    add ebx, [cli_y]
    add ebx, 375
    mov [gh_tx], eax
    mov [gh_ty], ebx

    ; Determine tile bg/border: fault=red, OK=green, else slate
    mov ecx, 179
    mov edx, 30
    mov edi, [gh_cur_ptr]
    cmp byte [edi + 33], 1              ; fault?
    jne .di_chk_ok
    mov esi, GH_COL_RED_BG
    mov edi, GH_COL_RED
    jmp .di_t_dr
.di_chk_ok:
    cmp word [edi + 24], 0x4B4F         ; "OK"
    jne .di_norm
    mov esi, GH_COL_OK_BG
    mov edi, GH_COL_EMERALD
    jmp .di_t_dr
.di_norm:
    mov esi, 0x000F2030
    mov edi, GH_COL_BORDER
.di_t_dr:
    call gfx_fill_rect
    mov esi, edi
    call gfx_rect_outline

    ; Name
    mov eax, [gh_tx]
    add eax, 6
    mov ebx, [gh_ty]
    add ebx, 7
    mov esi, [gh_cur_ptr]
    add esi, 6
    mov edi, GH_COL_TEXT
    mov ecx, 14
    call gh_draw_str_clip

    ; Status badge
    mov eax, [gh_tx]
    add eax, 127
    mov ebx, [gh_ty]
    add ebx, 6
    mov ecx, 46
    mov edx, 18
    mov esi, [gh_cur_ptr]
    cmp byte [esi + 33], 1
    jne .di_sb_chk
    mov ebp, esi
    add ebp, 24
    mov esi, GH_COL_RED
    mov edi, GH_COL_WHITE
    jmp .di_sb_d
.di_sb_chk:
    cmp word [esi + 24], 0x4B4F
    jne .di_sb_idle
    mov ebp, esi
    add ebp, 24
    mov esi, GH_COL_EMERALD
    mov edi, 0x0004140A
    jmp .di_sb_d
.di_sb_idle:
    mov ebp, esi
    add ebp, 24
    mov esi, GH_COL_SLATE
    mov edi, GH_COL_SKY
.di_sb_d:
    call gh_draw_pill

    ; Restore loop index EBP
    mov eax, [gh_cur_ptr]
    sub eax, gh_dis
    xor edx, edx
    mov ecx, GH_DI_SZ
    div ecx
    mov ebp, eax
    inc ebp
    jmp .di_loop

.di_done:
    popad
    ret

; ----------------------------------------------------------------------------
; Recent Hub Logs & Shortcut Footer (x=8..786, w=778, y=524..608, h=84)
; ----------------------------------------------------------------------------
gh_draw_logs_footer:
    pushad
    mov eax, [cli_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, 524
    mov ecx, 778
    mov edx, 84
    mov esi, GH_COL_BAR
    call gfx_fill_rect
    mov esi, GH_COL_BORDER
    call gfx_rect_outline

    add eax, 8
    add ebx, 4
    mov esi, str_gh_lg_hdr
    mov edi, GH_COL_MUTED
    call gfx_draw_string

    ; Status message on right side of header
    mov eax, [cli_x]
    add eax, 160
    mov ebx, [cli_y]
    add ebx, 528
    mov esi, gh_status_msg
    mov edi, GH_COL_EMERALD_LT
    cmp byte [gh_http_ok], 1
    je .sm_c
    mov edi, GH_COL_AMBER
.sm_c:
    mov ecx, 76
    call gh_draw_str_clip

    ; Up to 3 newest logs (reverse order)
    mov ecx, [gh_log_cnt]
    test ecx, ecx
    jz .footer_keys
    xor edx, edx                        ; displayed row 0..2
.lg_l:
    cmp edx, 3
    jae .footer_keys
    test ecx, ecx
    jz .footer_keys
    dec ecx
    imul esi, ecx, GH_LOG_SZ
    add esi, gh_logs

    push ecx
    push edx
    mov eax, [cli_x]
    add eax, 16
    mov ebx, edx
    imul ebx, 15
    add ebx, [cli_y]
    add ebx, 545

    ; Time
    push esi
    add esi, 1
    mov edi, GH_COL_MUTED
    call gfx_draw_string
    pop esi

    ; Level tag
    movzx edi, byte [esi + 0]
    add eax, 72
    push esi
    cmp edi, 1
    je .lv_ok
    cmp edi, 2
    je .lv_w
    cmp edi, 3
    je .lv_e
    mov esi, str_gh_lv_i
    mov edi, GH_COL_SKY
    jmp .lv_d
.lv_ok:
    mov esi, str_gh_lv_ok
    mov edi, GH_COL_EMERALD_LT
    jmp .lv_d
.lv_w:
    mov esi, str_gh_lv_w
    mov edi, GH_COL_AMBER
    jmp .lv_d
.lv_e:
    mov esi, str_gh_lv_e
    mov edi, GH_COL_RED
.lv_d:
    call gfx_draw_string
    pop esi

    ; Message
    add eax, 56
    add esi, 11
    mov edi, GH_COL_TEXT
    mov ecx, 76
    call gh_draw_str_clip

    pop edx
    pop ecx
    inc edx
    jmp .lg_l

.footer_keys:
    mov eax, [cli_x]
    add eax, 16
    mov ebx, [cli_y]
    add ebx, 591
    mov esi, str_gh_keys_tip
    mov edi, GH_COL_MUTED
    call gfx_draw_string
    popad
    ret

; ============================================================================
; Data & Strings
; ============================================================================
gh_has_data:        db 0
gh_edit_url:        db 0
gh_auto_poll:       db 1
gh_use_f:           db 1
gh_unit_override:   db 0
gh_chart_mode:      db 0
gh_http_ok:         db 0
gh_did_fallback:    db 0

gh_poll_interval:   dd 5
gh_poll_sec:        dd 0
gh_url_len:         dd 0
gh_ip:              dd 0
gh_port:            dw 80
gh_last_bytes:      dd 0
gh_zone_idx:        dd 0
gh_zone_count:      dd 0

; Parsed hub
gh_hub_mode:        times 16 db 0
gh_hub_time:        times 12 db 0
gh_units_total:     dd 0
gh_units_online:    dd 0

; Parsed active zone
gh_z_slot:          dd 0
gh_z_name:          times 24 db 0
gh_z_ip:            times 20 db 0
gh_z_online:        db 0
gh_z_autonomous:    db 0
gh_link_type:       times 12 db 0
gh_link_rssi:       dd 0
gh_link_lat:        dd 0
gh_link_age:        dd 0
gh_alarm_cnt:       dd 0
gh_alarm_str:       times 64 db 0

; Sensors & setpoints (fixed-point x100)
gh_has_trh:         db 0
gh_has_soil:        db 0
gh_temp_c:          dd 0
gh_temp_f:          dd 0
gh_rh:              dd 0
gh_vpd:             dd 0
gh_soil:            dd 0

gh_sp_auto:         db 0
gh_sp_lock:         db 0
gh_sp_cool_c:       dd 0
gh_sp_cool_f:       dd 0
gh_sp_heat_c:       dd 0
gh_sp_heat_f:       dd 0
gh_sp_mist_rh:      dd 0
gh_sp_mist_hyst:    dd 0
gh_sp_soil_pct:     dd 0

gh_tr_cnt:          dd 0
gh_tr_min_c:        dd 0
gh_tr_max_c:        dd 0
gh_tr_min_f:        dd 0
gh_tr_max_f:        dd 0

gh_ro_active_cnt:   db 0
gh_di_fault_cnt:    db 0
gh_relays:          times (GH_RO_CNT * GH_RO_SZ) db 0
gh_dis:             times (GH_DI_CNT * GH_DI_SZ) db 0

gh_hist_cnt:        dd 0
gh_hist_tc:         times GH_HIST_MAX dd 0
gh_hist_tf:         times GH_HIST_MAX dd 0
gh_hist_rh:         times GH_HIST_MAX dd 0
gh_hist_vpd:        times GH_HIST_MAX dd 0
gh_hist_t0:         times 10 db 0
gh_hist_t1:         times 10 db 0

gh_log_cnt:         dd 0
gh_logs:            times (GH_LOG_MAX * GH_LOG_SZ) db 0

; Scratch variables
gh_jp_start:        dd 0
gh_jp_end:          dd 0
gh_sub_start:       dd 0
gh_sub_end:         dd 0
gh_arr_start:       dd 0
gh_arr_end:         dd 0
gh_z_start:         dd 0
gh_z_end:           dd 0
gh_item_start:      dd 0
gh_item_end:        dd 0
gh_cur_ptr:         dd 0

gh_g_val:           dd 0
gh_g_lo:            dd 0
gh_g_hi:            dd 0
gh_g_pad:           dd 0
gh_g_min:           dd 0
gh_g_max:           dd 0
gh_g_col:           dd 0
gh_px1:             dd 0
gh_px2:             dd 0

gh_c_arr:           dd 0
gh_c_col:           dd 0
gh_c_fill:          dd 0
gh_c_minspan:       dd 0
gh_c_rmin:          dd 0
gh_c_rmax:          dd 0
gh_c_ymin:          dd 0
gh_c_ymax:          dd 0
gh_c_span:          dd 0
gh_lx0:             dd 0
gh_ly0:             dd 0
gh_lx1:             dd 0
gh_ly1:             dd 0
gh_lcol:            dd 0
gh_prev_valid:      dd 0
gh_tx:              dd 0
gh_ty:              dd 0

gh_url_buf:         times GH_URL_MAX db 0
gh_host_buf:        times GH_HOST_MAX db 0
gh_path_buf:        times GH_PATH_MAX db 0
gh_status_msg:      times 224 db 0
gh_line_buf:        times 96 db 0
gh_tmp_str:         times 40 db 0

; Strings
str_gh_def_url:     db "192.168.1.69/greenhouse/api/status", 0
str_gh_def_path:    db "/greenhouse/api/status", 0
str_gh_alt_path:    db "/greenhouse/status", 0
str_gh_alt_path_s:  db "/greenhouse/status/", 0
str_gh_http_pfx:    db "http://", 0

str_gh_hdr_lbl:     db "GREENHOUSE", 0
str_gh_b_ref:       db "Refresh", 0
str_gh_b_auto_on:   db "Auto:5s ", 0
str_gh_b_auto_off:  db "Auto:-- ", 0
str_gh_b_uf:        db "Unit:F", 0
str_gh_b_uc:        db "Unit:C", 0
str_gh_lt:          db "<", 0
str_gh_gt:          db ">", 0

str_gh_p_online:    db "ONLINE", 0
str_gh_p_offline:   db "OFFLINE", 0
str_gh_p_nodata:    db "NO DATA", 0
str_gh_p_noalm:     db "NO ALARMS", 0
str_gh_p_alarm:     db "ALARM!", 0
str_gh_p_cold:      db "COLD", 0
str_gh_p_hot:       db "HOT", 0
str_gh_p_opt:       db "OPTIMAL", 0
str_gh_p_mist:      db "MIST", 0
str_gh_p_ok:        db "OK", 0
str_gh_v_hum:       db "HUMID", 0
str_gh_v_prop:      db "PROPAG", 0
str_gh_v_warm:      db "WARM/DRY", 0
str_gh_v_strs:      db "STRESS", 0
str_gh_p_autoon:    db "AUTO:ON", 0
str_gh_p_autooff:   db "AUTO:OFF", 0
str_gh_p_lockon:    db "LOCK:ON", 0
str_gh_p_lockoff:   db "LOCK:OFF", 0

str_gh_zone_pfx:    db "Zone: ", 0
str_gh_slot_pfx:    db " (S", 0
str_gh_dbm_sp:      db "dBm ", 0
str_gh_ms:          db "ms", 0

str_gh_c_temp:      db "TEMPERATURE", 0
str_gh_c_rh:        db "HUMIDITY & SOIL", 0
str_gh_c_vpd:       db "VPD & CLIMATE", 0
str_gh_heat_l:      db "Heat<", 0
str_gh_cool_l:      db "Cool>", 0
str_gh_mist_l:      db "Mist<", 0
str_gh_hyst_l:      db "% hyst ", 0
str_gh_soil_no:     db "Soil: No Probe", 0
str_gh_soil_l:      db "Soil: ", 0
str_gh_kpa:         db "kPa", 0

str_gh_tr_hdr:      db "LIVE TREND", 0
str_gh_pts_end:     db " pts)", 0
str_gh_tb_temp:     db "1:Temp", 0
str_gh_tb_rh:       db "2:RH%", 0
str_gh_tb_vpd:      db "3:VPD", 0
str_gh_min_l:       db "Min:", 0
str_gh_max_l:       db " Max:", 0
str_gh_now_l:       db " Now:", 0
str_gh_hist_lbl:    db "History Window", 0

str_gh_ro_hdr:      db "8RO RELAY OUTPUTS", 0
str_gh_ro_act:      db "/8 ON", 0
str_gh_on:          db "ON", 0
str_gh_off:         db "OFF", 0
str_gh_di_hdr:      db "8DI DIGITAL INPUTS", 0
str_gh_di_allok:    db "ALL OK", 0
str_gh_di_flt:      db " FAULTS", 0

str_gh_lg_hdr:      db "RECENT HUB LOGS", 0
str_gh_lv_i:        db "[INFO]", 0
str_gh_lv_ok:       db "[OK]  ", 0
str_gh_lv_w:        db "[WARN]", 0
str_gh_lv_e:        db "[ERR] ", 0
str_gh_keys_tip:    db "[R] Refresh  [U] F/C  [A] Auto-Poll  [1/2/3] Chart  [</>] Zone", 0

str_gh_st_idle:     db "Ready - click [Refresh] to poll hub", 0
str_gh_st_conn:     db "Fetching telemetry...", 0
str_gh_ok_pfx:      db "HTTP 200 OK - ", 0
str_gh_fb_tag:      db "(404->api) ", 0
str_gh_b_sp:        db " B  ", 0
str_gh_err_dns:     db "ERR: Host lookup failed", 0
str_gh_err_json:    db "ERR: Invalid greenhouse JSON", 0
str_gh_emp_title:   db "Greenhouse Smart Hub Telemetry", 0
str_gh_emp_tip1:    db "Click [Refresh] or press [R] to fetch live status.", 0
str_gh_emp_tip2:    db "Edit endpoint bar above and press Enter to change host/path.", 0

; JSON keys
str_gh_k_hub:       db "hub", 0
str_gh_k_zones:     db "zones", 0
str_gh_k_logs:      db "recent_logs", 0
str_gh_k_mode:      db "mode", 0
str_gh_k_disp_u:    db "display_units", 0
str_gh_k_ltime:     db "local_time", 0
str_gh_k_utot:      db "units_total", 0
str_gh_k_uon:       db "units_online", 0
str_gh_k_slot:      db "slot", 0
str_gh_k_name:      db "name", 0
str_gh_k_ip:        db "ip", 0
str_gh_k_online:    db "online", 0
str_gh_k_link:      db "link", 0
str_gh_k_type:      db "type", 0
str_gh_k_rssi:      db "rssi_dbm", 0
str_gh_k_lat:       db "poll_latency_ms", 0
str_gh_k_age:       db "last_seen_age_s", 0
str_gh_k_alarms:    db "alarms", 0
str_gh_k_sens:      db "sensors", 0
str_gh_k_htrh:      db "has_temp_rh", 0
str_gh_k_hsoil:     db "has_soil", 0
str_gh_k_tc:        db "temp_c", 0
str_gh_k_tf:        db "temp_f", 0
str_gh_k_rh:        db "humidity_rh", 0
str_gh_k_vpd:       db "vpd_kpa", 0
str_gh_k_soil:      db "soil_pct", 0
str_gh_k_sp:        db "setpoints", 0
str_gh_k_auto:      db "auto_enabled", 0
str_gh_k_lock:      db "use_tank_interlock", 0
str_gh_k_coolc:     db "cool_on_c", 0
str_gh_k_coolf:     db "cool_on_f", 0
str_gh_k_heatc:     db "heat_on_c", 0
str_gh_k_heatf:     db "heat_on_f", 0
str_gh_k_mistrh:    db "mist_on_rh", 0
str_gh_k_misth:     db "mist_hyst_rh", 0
str_gh_k_soilsp:    db "soil_on_pct", 0
str_gh_k_trend:     db "trend", 0
str_gh_k_scnt:      db "sample_count", 0
str_gh_k_tminc:     db "temp_min_c", 0
str_gh_k_tmaxc:     db "temp_max_c", 0
str_gh_k_tminf:     db "temp_min_f", 0
str_gh_k_tmaxf:     db "temp_max_f", 0
str_gh_k_relays:    db "relays", 0
str_gh_k_dis:       db "digital_inputs", 0
str_gh_k_hist:      db "history", 0
str_gh_k_id:        db "id", 0
str_gh_k_on:        db "on", 0
str_gh_k_pend:      db "pending", 0
str_gh_k_status:    db "status", 0
str_gh_k_active:    db "active", 0
str_gh_k_fault:     db "fault", 0
str_gh_k_iso:       db "iso", 0
str_gh_k_time:      db "time", 0
str_gh_k_level:     db "level", 0
str_gh_k_msg:       db "message", 0
