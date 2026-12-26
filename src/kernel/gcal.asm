; ============================================================================
; HackOS Kernel - Native TLS 1.3 Gmail / Google Calendar Engine (v2.0)
; ============================================================================
; Supports 3 real-world Google Calendar connection modes:
;   Mode 0: Off (Local only)
;   Mode 1: Google Apps Script 2-Way Bridge (GET/POST w/ 302 -> GET redirect)
;   Mode 2: Direct Google Calendar REST API v3 (OAuth 2.0 refresh_token)
;   Mode 3: Google Calendar Secret/Public iCal (.ics) Feed (Read-only)
;
; Uses dedicated CAL_HTTP_RAW_BUF (256 KB) & CAL_HTTP_BODY_BUF (256 KB) so
; background/manual Calendar syncs never clobber an open Cyber Browser page.
; ============================================================================

GCAL_URL_MAX        equ 384
GCAL_TOK_MAX        equ 128
GCAL_CID_MAX        equ 160
GCAL_CSEC_MAX       equ 96
GCAL_RTOK_MAX       equ 256
GCAL_CALID_MAX      equ 128
GCAL_ATOK_MAX       equ 384
GCAL_PATH_MAX       equ 768

; ----------------------------------------------------------------------------
; gcal_init: set defaults & load optional build-time seed (gcal_seed_cfg)
; ----------------------------------------------------------------------------
gcal_init:
    pushad
    mov byte [gcal_mode], 0
    mov dword [gcal_tz_offset], -5
    mov byte [gcal_url], 0
    mov byte [gcal_token], 0
    mov byte [gcal_cid], 0
    mov byte [gcal_csec], 0
    mov byte [gcal_rtok], 0
    mov byte [gcal_access_tok], 0
    mov dword [gcal_tok_expire], 0
    mov dword [gcal_synced_cnt], 0
    mov byte [gcal_last_ok], 0
    mov byte [gcal_last_sync], 0

    ; Default cal_id = "primary"
    mov esi, str_gc_primary
    mov edi, gcal_cal_id
    call copy_z_adv
    mov byte [edi], 0

    mov esi, str_gc_st_off
    call gcal_set_status

    ; Apply optional build-time seed from gcal_local.cfg
    cmp byte [gcal_seed_cfg], 0
    je .done
    mov esi, gcal_seed_cfg
    call gcal_parse_cfg
    cmp byte [gcal_mode], 0
    je .done
    mov esi, str_gc_st_ready
    call gcal_set_status
.done:
    popad
    ret

; Copy NUL-terminated ESI into gcal_status_buf (max 70 chars)
gcal_set_status:
    pushad
    mov edi, gcal_status_buf
    mov ecx, 70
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
    popad
    ret

; Copy NUL-terminated ESI into EDI, max ECX chars (always NUL-terminates)
gcal_copy_n:
    push eax
    push ecx
    push esi
    push edi
    test ecx, ecx
    jz .done
    dec ecx
.l:
    test ecx, ecx
    jz .end
    lodsb
    test al, al
    jz .end
    mov [edi], al
    inc edi
    dec ecx
    jmp .l
.end:
    mov byte [edi], 0
.done:
    pop edi
    pop esi
    pop ecx
    pop eax
    ret

; Format 2-digit decimal AL (0..99) into EDI (always writes 2 chars + NUL)
gcal_fmt_2d:
    push eax
    push ecx
    push edx
    movzx eax, al
    xor edx, edx
    mov ecx, 10
    div ecx
    add al, '0'
    add dl, '0'
    mov [edi], al
    mov [edi + 1], dl
    mov byte [edi + 2], 0
    pop edx
    pop ecx
    pop eax
    ret

; Parse 2 ASCII digits at ESI -> AL (CF=1 if both digits)
gcal_parse_2d:
    push ebx
    mov al, [esi]
    cmp al, '0'
    jb .no
    cmp al, '9'
    ja .no
    mov bl, [esi + 1]
    cmp bl, '0'
    jb .no
    cmp bl, '9'
    ja .no
    sub al, '0'
    sub bl, '0'
    imul eax, 10
    movzx ebx, bl
    add eax, ebx
    pop ebx
    stc
    ret
.no:
    pop ebx
    clc
    ret

; Parse 4 ASCII digits at ESI -> EAX (CF=1 if valid)
gcal_parse_4d:
    push ebx
    push ecx
    xor eax, eax
    mov ecx, 4
.l:
    mov bl, [esi + ecx - 1]
    cmp bl, '0'
    jb .no
    cmp bl, '9'
    ja .no
    dec ecx
    jnz .l
    mov ecx, 4
    xor ebx, ebx
.p:
    imul eax, 10
    mov bl, [esi]
    sub bl, '0'
    add eax, ebx
    inc esi
    dec ecx
    jnz .p
    pop ecx
    pop ebx
    stc
    ret
.no:
    pop ecx
    pop ebx
    clc
    ret

; Parse signed decimal integer at ESI -> EAX (clamped to optional caller range)
gcal_parse_sint:
    push ebx
    push ecx
    push edx
    xor eax, eax
    xor ebx, ebx                        ; sign (1=neg)
    cmp byte [esi], '-'
    jne .chk_plus
    mov ebx, 1
    inc esi
    jmp .digs
.chk_plus:
    cmp byte [esi], '+'
    jne .digs
    inc esi
.digs:
    mov cl, [esi]
    cmp cl, '0'
    jb .done
    cmp cl, '9'
    ja .done
    imul eax, 10
    sub cl, '0'
    movzx ecx, cl
    add eax, ecx
    inc esi
    jmp .digs
.done:
    test ebx, ebx
    jz .ret
    neg eax
.ret:
    pop edx
    pop ecx
    pop ebx
    ret

; Format signed integer EAX to EDI (advances EDI, NUL-terminates)
gcal_fmt_sint:
    push eax
    test eax, eax
    jns .pos
    mov byte [edi], '-'
    inc edi
    neg eax
.pos:
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    pop eax
    ret

; Format YYYY-MM-DD from EAX=year, EBX=month, ECX=day into EDI (writes 10B + NUL)
gcal_fmt_iso_date:
    pushad
    call fmt_dec
    mov byte [edi + 4], '-'
    add edi, 5
    mov al, bl
    call gcal_fmt_2d
    mov byte [edi + 2], '-'
    add edi, 3
    mov al, cl
    call gcal_fmt_2d
    popad
    ret

; Format HH:MM from BL=hour, CL=min into EDI (writes 5B + NUL)
gcal_fmt_hhmm:
    pushad
    mov al, bl
    call gcal_fmt_2d
    mov byte [edi + 2], ':'
    add edi, 3
    mov al, cl
    call gcal_fmt_2d
    popad
    ret

; Format signed TZ offset "+05:00" / "-05:00" from [gcal_tz_offset] into EDI
gcal_fmt_tz_iso:
    pushad
    mov eax, [gcal_tz_offset]
    test eax, eax
    js .neg
    mov byte [edi], '+'
    jmp .mag
.neg:
    mov byte [edi], '-'
    neg eax
.mag:
    inc edi
    call gcal_fmt_2d
    mov byte [edi + 2], ':'
    mov byte [edi + 3], '0'
    mov byte [edi + 4], '0'
    mov byte [edi + 5], 0
    popad
    ret

; Record current RTC HH:MM into gcal_last_sync
gcal_stamp_sync_time:
    pushad
    mov edi, gcal_last_sync
    mov bl, [rtc_hour]
    mov cl, [rtc_min]
    call gcal_fmt_hhmm
    popad
    ret

; URL-encode NUL-terminated ESI -> EDI (max ECX bytes output), advances EDI
gcal_url_encode:
    push eax
    push ebx
    push edx
    dec ecx
    mov edx, ecx
.l:
    lodsb
    test al, al
    jz .d
    test edx, edx
    jz .d
    ; Unreserved: A-Z a-z 0-9 - _ . ~
    cmp al, 'A'
    jb .chk_dig
    cmp al, 'Z'
    jbe .raw
    cmp al, 'a'
    jb .chk_us
    cmp al, 'z'
    jbe .raw
    cmp al, '~'
    je .raw
    jmp .enc
.chk_us:
    cmp al, '_'
    je .raw
    jmp .enc
.chk_dig:
    cmp al, '0'
    jb .chk_dp
    cmp al, '9'
    jbe .raw
    jmp .enc
.chk_dp:
    cmp al, '-'
    je .raw
    cmp al, '.'
    je .raw
.enc:
    cmp edx, 3
    jb .d
    mov byte [edi], '%'
    mov ah, al
    shr ah, 4
    movzx ebx, ah
    mov bl, [hex_digits + ebx]
    mov [edi + 1], bl
    and al, 0x0F
    movzx ebx, al
    mov bl, [hex_digits + ebx]
    mov [edi + 2], bl
    add edi, 3
    sub edx, 3
    jmp .l
.raw:
    mov [edi], al
    inc edi
    dec edx
    jmp .l
.d:
    mov byte [edi], 0
    pop edx
    pop ebx
    pop eax
    ret

; ----------------------------------------------------------------------------
; Config Serialization & Parsing (KEY=VALUE\n)
; ----------------------------------------------------------------------------
gcal_serialize_cfg:
    push ebx
    push ecx
    push edx
    push esi
    push ebp
    mov ebp, edi

    ; MODE=<0..3>\n
    mov esi, str_gck_mode
    call copy_z_adv
    movzx eax, byte [gcal_mode]
    add al, '0'
    mov [edi], al
    inc edi
    mov byte [edi], 10
    inc edi

    ; TZ=<signed>\n
    mov esi, str_gck_tz
    call copy_z_adv
    mov eax, [gcal_tz_offset]
    call gcal_fmt_sint
    mov byte [edi], 10
    inc edi

    ; CALID=<str>\n
    mov esi, str_gck_calid
    call copy_z_adv
    mov esi, gcal_cal_id
    call copy_z_adv
    mov byte [edi], 10
    inc edi

    ; URL=<str>\n
    mov esi, str_gck_url
    call copy_z_adv
    mov esi, gcal_url
    call copy_z_adv
    mov byte [edi], 10
    inc edi

    ; TOKEN=<str>\n
    mov esi, str_gck_tok
    call copy_z_adv
    mov esi, gcal_token
    call copy_z_adv
    mov byte [edi], 10
    inc edi

    ; CID=<str>\n
    mov esi, str_gck_cid
    call copy_z_adv
    mov esi, gcal_cid
    call copy_z_adv
    mov byte [edi], 10
    inc edi

    ; CSEC=<str>\n
    mov esi, str_gck_csec
    call copy_z_adv
    mov esi, gcal_csec
    call copy_z_adv
    mov byte [edi], 10
    inc edi

    ; RTOK=<str>\n
    mov esi, str_gck_rtok
    call copy_z_adv
    mov esi, gcal_rtok
    call copy_z_adv
    mov byte [edi], 10
    inc edi

    mov byte [edi], 0
    mov eax, edi
    sub eax, ebp

    pop ebp
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; Parse KEY=VALUE lines from NUL-terminated ESI into gcal_* config vars
gcal_parse_cfg:
    pushad
.line_l:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, 13
    je .skip_ch
    cmp al, 10
    je .skip_ch
    cmp al, ' '
    je .skip_ch
    cmp al, '#'
    je .skip_ln

    ; Copy one line into gcal_cfg_line
    mov edi, gcal_cfg_line
    mov ecx, 510
.cp_ln:
    lodsb
    test al, al
    jz .ln_end
    cmp al, 13
    je .ln_end
    cmp al, 10
    je .ln_end
    test ecx, ecx
    jz .cp_ln
    mov [edi], al
    inc edi
    dec ecx
    jmp .cp_ln
.ln_end:
    mov byte [edi], 0
    push esi
    mov esi, gcal_cfg_line
    call gcal_apply_cfg_line
    pop esi
    jmp .line_l

.skip_ch:
    inc esi
    jmp .line_l
.skip_ln:
    lodsb
    test al, al
    jz .done
    cmp al, 10
    jne .skip_ln
    jmp .line_l
.done:
    popad
    ret

gcal_apply_cfg_line:
    pushad
    mov edi, str_gck_mode
    call str_prefix_ci
    jnc .chk_tz
    add esi, 5
    mov al, [esi]
    sub al, '0'
    cmp al, 3
    ja .done
    mov [gcal_mode], al
    jmp .done
.chk_tz:
    mov edi, str_gck_tz
    call str_prefix_ci
    jnc .chk_calid
    add esi, 3
    call gcal_parse_sint
    cmp eax, -12
    jl .done
    cmp eax, 14
    jg .done
    mov [gcal_tz_offset], eax
    jmp .done
.chk_calid:
    mov edi, str_gck_calid
    call str_prefix_ci
    jnc .chk_url
    add esi, 6
    mov edi, gcal_cal_id
    mov ecx, GCAL_CALID_MAX
    call gcal_copy_n
    jmp .done
.chk_url:
    mov edi, str_gck_url
    call str_prefix_ci
    jnc .chk_tok
    add esi, 4
    mov edi, gcal_url
    mov ecx, GCAL_URL_MAX
    call gcal_copy_n
    jmp .done
.chk_tok:
    mov edi, str_gck_tok
    call str_prefix_ci
    jnc .chk_cid
    add esi, 6
    mov edi, gcal_token
    mov ecx, GCAL_TOK_MAX
    call gcal_copy_n
    jmp .done
.chk_cid:
    mov edi, str_gck_cid
    call str_prefix_ci
    jnc .chk_csec
    add esi, 4
    mov edi, gcal_cid
    mov ecx, GCAL_CID_MAX
    call gcal_copy_n
    jmp .done
.chk_csec:
    mov edi, str_gck_csec
    call str_prefix_ci
    jnc .chk_rtok
    add esi, 5
    mov edi, gcal_csec
    mov ecx, GCAL_CSEC_MAX
    call gcal_copy_n
    jmp .done
.chk_rtok:
    mov edi, str_gck_rtok
    call str_prefix_ci
    jnc .done
    add esi, 5
    mov edi, gcal_rtok
    mov ecx, GCAL_RTOK_MAX
    call gcal_copy_n
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; gcal_https_fetch: unified HTTP/HTTPS client with 4-hop redirect follower
; Uses dedicated CAL_HTTP_RAW_BUF & CAL_HTTP_BODY_BUF.
; Handles Apps Script POST -> 302 -> GET automatically!
; Inputs:  [gcal_req_method], [gcal_req_url], [gcal_req_hdrs],
;          [gcal_req_body], [gcal_req_body_len], [gcal_req_timeout]
; Outputs: CF=1 on success, EAX=body_len, EBX=http_status_code
; ----------------------------------------------------------------------------
gcal_https_fetch:
    push ecx
    push edx
    push esi
    push edi
    push ebp

    ; Copy initial URL & request params to mutable cur_* vars
    mov esi, [gcal_req_url]
    mov edi, gcal_cur_url
    mov ecx, GCAL_PATH_MAX
    call gcal_copy_n
    mov eax, [gcal_req_method]
    mov [gcal_cur_method], eax
    mov eax, [gcal_req_hdrs]
    mov [gcal_cur_hdrs], eax
    mov eax, [gcal_req_body]
    mov [gcal_cur_body], eax
    mov eax, [gcal_req_body_len]
    mov [gcal_cur_body_len], eax
    mov dword [gcal_hops], 4

.hop_loop:
    ; Parse gcal_cur_url -> tls flag, port, gcal_host_buf, gcal_path_buf
    mov esi, gcal_cur_url
    mov byte [gcal_cur_tls], 0
    mov word [gcal_cur_port], 80
    mov edi, str_gc_https
    call str_prefix_ci
    jnc .chk_http
    mov byte [gcal_cur_tls], 1
    mov word [gcal_cur_port], 443
    add esi, 8
    jmp .parse_host
.chk_http:
    mov edi, str_gc_http
    call str_prefix_ci
    jnc .parse_host
    add esi, 7

.parse_host:
    mov edi, gcal_host_buf
    mov ecx, 126
.hl:
    mov al, [esi]
    test al, al
    jz .h_done
    cmp al, '/'
    je .h_done
    cmp al, ':'
    je .h_done
    cmp al, '?'
    je .h_done
    cmp al, ' '
    je .h_done
    test ecx, ecx
    jz .h_skip
    mov [edi], al
    inc edi
    dec ecx
.h_skip:
    inc esi
    jmp .hl
.h_done:
    mov byte [edi], 0
    cmp byte [gcal_host_buf], 0
    je .err_url

    ; Optional :port
    cmp byte [esi], ':'
    jne .parse_path
    inc esi
    xor eax, eax
.pl:
    mov dl, [esi]
    cmp dl, '0'
    jb .pd
    cmp dl, '9'
    ja .pd
    imul eax, 10
    sub dl, '0'
    movzx edx, dl
    add eax, edx
    inc esi
    jmp .pl
.pd:
    test eax, eax
    jz .parse_path
    mov [gcal_cur_port], ax

.parse_path:
    mov edi, gcal_path_buf
    cmp byte [esi], 0
    je .def_path
    cmp byte [esi], '?'
    jne .cp_path
    mov byte [edi], '/'
    inc edi
.cp_path:
    mov ecx, GCAL_PATH_MAX - 2
.cpl:
    lodsb
    test al, al
    jz .p_done
    cmp al, ' '
    je .p_done
    cmp al, '#'
    je .p_done
    test ecx, ecx
    jz .cpl
    mov [edi], al
    inc edi
    dec ecx
    jmp .cpl
.p_done:
    mov byte [edi], 0
    jmp .resolve
.def_path:
    mov word [gcal_path_buf], 0x002F    ; "/"

.resolve:
    mov esi, gcal_host_buf
    call net_parse_ipv4
    jc .got_ip
    mov esi, gcal_host_buf
    call net_dns_resolve
    jc .got_ip
    mov esi, str_gc_err_dns
    call gcal_set_status
    jmp .fail
.got_ip:
    mov [http_req_ip], eax
    mov ax, [gcal_cur_port]
    mov [http_req_port], ax
    mov al, [gcal_cur_tls]
    mov [http_req_use_tls], al
    mov eax, [gcal_cur_method]
    mov [http_req_method], eax
    mov dword [http_req_host], gcal_host_buf
    mov dword [http_req_path], gcal_path_buf
    mov eax, [gcal_cur_hdrs]
    mov [http_req_hdrs], eax
    mov eax, [gcal_cur_body]
    mov [http_req_body], eax
    mov eax, [gcal_cur_body_len]
    mov [http_req_body_len], eax
    mov eax, [gcal_req_timeout]
    test eax, eax
    jnz .to_ok
    mov eax, 1500
.to_ok:
    mov [http_req_timeout], eax

    ; CRITICAL: always re-set dedicated buffers before EVERY net_http_request!
    mov dword [http_raw_dst], CAL_HTTP_RAW_BUF
    mov dword [http_body_dst], CAL_HTTP_BODY_BUF
    call net_http_request
    jnc .net_fail

    ; Check for redirect 301/302/303/307/308
    mov ebx, [http_status_code]
    cmp ebx, 301
    je .follow_redir
    cmp ebx, 302
    je .follow_redir
    cmp ebx, 303
    je .follow_redir
    cmp ebx, 307
    je .follow_redir
    cmp ebx, 308
    je .follow_redir

    mov eax, [http_last_body_len]
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    stc
    ret

.follow_redir:
    dec dword [gcal_hops]
    jz .err_hops
    call gcal_extract_location
    jnc .err_hops

    ; Apps Script POST -> 302 -> GET: switch to GET on 301/302/303
    mov ebx, [http_status_code]
    cmp ebx, 307
    je .hop_loop
    cmp ebx, 308
    je .hop_loop
    mov dword [gcal_cur_method], str_http_m_get
    mov dword [gcal_cur_hdrs], 0
    mov dword [gcal_cur_body], 0
    mov dword [gcal_cur_body_len], 0
    jmp .hop_loop

.net_fail:
    mov esi, http_status_str
    call gcal_set_status
    jmp .fail
.err_url:
    mov esi, str_gc_err_url
    call gcal_set_status
    jmp .fail
.err_hops:
    mov esi, str_gc_err_redir
    call gcal_set_status
.fail:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    clc
    ret

; Scan CAL_HTTP_RAW_BUF headers for "Location:" -> gcal_cur_url (CF=1 on found)
gcal_extract_location:
    pushad
    mov esi, CAL_HTTP_RAW_BUF
.scan:
    mov al, [esi]
    test al, al
    jz .nf
    cmp dword [esi], 0x0A0D0A0D
    je .nf
    cmp word [esi], 0x0A0A
    je .nf
    mov edi, str_gc_loc_hdr
    call net_prefix_ci
    jnc .next_ln
    add esi, 9
.sk_ws:
    cmp byte [esi], ' '
    je .sw1
    cmp byte [esi], 9
    jne .got_val
.sw1:
    inc esi
    jmp .sk_ws
.got_val:
    ; Relative path starting with '/'? Prefix current scheme://host
    cmp byte [esi], '/'
    jne .abs_val
    push esi
    mov edi, gcal_cur_url
    mov esi, str_gc_http
    cmp byte [gcal_cur_tls], 1
    jne .rs
    mov esi, str_gc_https
.rs:
    call copy_z_adv
    mov esi, gcal_host_buf
    call copy_z_adv
    pop esi
    jmp .cp_loc
.abs_val:
    mov edi, gcal_cur_url
.cp_loc:
    mov ecx, GCAL_PATH_MAX - 2
.cl:
    lodsb
    test al, al
    jz .cl_d
    cmp al, 13
    je .cl_d
    cmp al, 10
    je .cl_d
    test ecx, ecx
    jz .cl_d
    mov [edi], al
    inc edi
    dec ecx
    jmp .cl
.cl_d:
    mov byte [edi], 0
    popad
    stc
    ret
.next_ln:
    mov al, [esi]
    test al, al
    jz .nf
    inc esi
    cmp al, 10
    jne .next_ln
    jmp .scan
.nf:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; Google Event Window Helper: clear prior CEF_GOOGLE events in [start, end]
; Input: gcal_win_y1/m1/d1 .. gcal_win_y2/m2/d2 (packed YYYYMMDD in EAX/EBX)
; ----------------------------------------------------------------------------
gcal_pack_ymd:
    ; EAX=year, EBX=month, ECX=day -> EAX = y*10000 + m*100 + d
    push ebx
    push ecx
    push edx
    imul eax, 10000
    movzx edx, bl
    imul edx, 100
    add eax, edx
    movzx edx, cl
    add eax, edx
    pop edx
    pop ecx
    pop ebx
    ret

gcal_clear_google_in_window:
    pushad
    mov eax, [gcal_win_s]
    mov ebx, [gcal_win_e]
    mov edi, CAL_EVENTS_V2_ADDR
    mov ecx, CAL_MAX_EVENTS
.l:
    mov dl, [edi + CE_FLAGS]
    test dl, CEF_USED
    jz .nx
    test dl, CEF_GOOGLE
    jz .nx
    push eax
    push ebx
    push ecx
    movzx eax, word [edi + CE_YEAR]
    movzx ebx, byte [edi + CE_MONTH]
    movzx ecx, byte [edi + CE_DAY]
    call gcal_pack_ymd
    mov edx, eax
    pop ecx
    pop ebx
    pop eax
    cmp edx, eax
    jb .nx
    cmp edx, ebx
    ja .nx
    mov byte [edi + CE_FLAGS], 0
.nx:
    add edi, CAL_EVENT_SZ
    dec ecx
    jnz .l
    popad
    ret

; Compute padded sync window around (cal_view_year, cal_view_month):
;   start = 1st of month - 7 days
;   end   = last of month + 7 days
gcal_compute_sync_window:
    pushad
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    mov ecx, 1
    mov edx, -7
    call cal_date_add_days
    mov [gcal_s_y], eax
    mov [gcal_s_m], bl
    mov [gcal_s_d], cl
    call gcal_pack_ymd
    mov [gcal_win_s], eax

    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    call cal_days_in_month
    mov ecx, eax
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    mov edx, 7
    call cal_date_add_days
    mov [gcal_e_y], eax
    mov [gcal_e_m], bl
    mov [gcal_e_d], cl
    call gcal_pack_ymd
    mov [gcal_win_e], eax
    popad
    ret

; Insert event from gcal_tmp_ev into CAL_EVENTS_V2_ADDR (if free slot)
gcal_commit_tmp_ev:
    pushad
    mov edi, CAL_EVENTS_V2_ADDR
    mov edx, CAL_MAX_EVENTS
.find:
    test byte [edi + CE_FLAGS], CEF_USED
    jz .found
    add edi, CAL_EVENT_SZ
    dec edx
    jnz .find
    popad
    clc
    ret
.found:
    mov esi, gcal_tmp_ev
    mov ecx, CAL_EVENT_SZ / 4
    rep movsd
    popad
    stc
    ret

; Clear gcal_tmp_ev (256 B)
gcal_zero_tmp_ev:
    pushad
    mov edi, gcal_tmp_ev
    xor eax, eax
    mov ecx, CAL_EVENT_SZ / 4
    rep stosd
    popad
    ret

; Find next top-level JSON object {...} inside array starting at ESI
; Input:  ESI = pointer inside JSON array
; Output: CF=1 -> ESI = ptr to '{', EDX = ptr past matching '}', EAX = next scan ptr
;         CF=0 -> end of array (']') or NUL
gcal_json_next_obj:
    push ebx
    push ecx
    push edi
.find_open:
    mov al, [esi]
    test al, al
    jz .nf
    cmp al, ']'
    je .nf
    cmp al, '{'
    je .got_open
    inc esi
    jmp .find_open
.got_open:
    mov edi, esi                        ; object start
    inc esi
    mov ecx, 1                          ; brace depth
    xor ebx, ebx                        ; in_string flag
.walk:
    mov al, [esi]
    test al, al
    jz .nf
    test ebx, ebx
    jnz .in_str
    cmp al, '"'
    jne .chk_b1
    mov ebx, 1
    inc esi
    jmp .walk
.chk_b1:
    cmp al, '{'
    jne .chk_b2
    inc ecx
    inc esi
    jmp .walk
.chk_b2:
    cmp al, '}'
    jne .adv
    dec ecx
    inc esi
    test ecx, ecx
    jnz .walk
    ; Found full object [edi .. esi)
    mov edx, esi
    mov eax, esi
    mov esi, edi
    pop edi
    pop ecx
    pop ebx
    stc
    ret
.in_str:
    cmp al, '\'
    jne .chk_q
    inc esi
    cmp byte [esi], 0
    jz .nf
    inc esi
    jmp .walk
.chk_q:
    cmp al, '"'
    jne .adv
    xor ebx, ebx
.adv:
    inc esi
    jmp .walk
.nf:
    pop edi
    pop ecx
    pop ebx
    clc
    ret

; Extract JSON string value for key EDI within bounded object [ESI..EDX)
; Copies unescaped string to EBX (max ECX). CF=1 if found.
gcal_json_obj_str:
    push edx
    push ebp
    mov [gcal_js_end], edx
    mov [gcal_js_dst], ebx
    mov [gcal_js_max], ecx
.scan:
    cmp esi, [gcal_js_end]
    jae .nf
    mov al, [esi]
    test al, al
    jz .nf
    cmp al, '"'
    jne .nx
    push esi
    push edi
    inc esi
.kc:
    mov al, [edi]
    test al, al
    jz .ke
    cmp esi, [gcal_js_end]
    jae .kn
    cmp al, [esi]
    jne .kn
    inc esi
    inc edi
    jmp .kc
.ke:
    cmp esi, [gcal_js_end]
    jae .kn
    cmp byte [esi], '"'
    jne .kn
    inc esi
.w1:
    cmp esi, [gcal_js_end]
    jae .kn
    cmp byte [esi], ' '
    je .w1n
    cmp byte [esi], 9
    je .w1n
    jmp .col
.w1n:
    inc esi
    jmp .w1
.col:
    cmp byte [esi], ':'
    jne .kn
    inc esi
.w2:
    cmp esi, [gcal_js_end]
    jae .kn
    cmp byte [esi], ' '
    je .w2n
    cmp byte [esi], 9
    je .w2n
    jmp .q2
.w2n:
    inc esi
    jmp .w2
.q2:
    cmp byte [esi], '"'
    jne .kn
    inc esi
    pop edi
    add esp, 4
    mov edx, [gcal_js_dst]
    mov ebp, [gcal_js_max]
    dec ebp
    xor eax, eax
.vl:
    cmp esi, [gcal_js_end]
    jae .vd
    mov cl, [esi]
    test cl, cl
    jz .vd
    cmp cl, '"'
    je .vd
    cmp cl, '\'
    jne .vs
    inc esi
    cmp esi, [gcal_js_end]
    jae .vd
    mov cl, [esi]
    cmp cl, 'n'
    jne .er
    mov cl, ' '
    jmp .vs
.er:
    cmp cl, 'r'
    jne .et
    inc esi
    jmp .vl
.et:
    cmp cl, 't'
    jne .eu
    mov cl, ' '
    jmp .vs
.eu:
    cmp cl, 'u'
    jne .vs
    add esi, 4
    mov cl, '-'
.vs:
    cmp eax, ebp
    jae .vk
    mov [edx + eax], cl
    inc eax
.vk:
    inc esi
    jmp .vl
.vd:
    mov byte [edx + eax], 0
    pop ebp
    pop edx
    stc
    ret
.kn:
    pop edi
    pop esi
.nx:
    inc esi
    jmp .scan
.nf:
    pop ebp
    pop edx
    clc
    ret

; Extract JSON integer (signed) for key EDI within [ESI..EDX) -> EAX, CF=1
gcal_json_obj_int:
    push edx
    push esi
    mov [gcal_js_end], edx
.scan:
    cmp esi, [gcal_js_end]
    jae .nf
    mov al, [esi]
    test al, al
    jz .nf
    cmp al, '"'
    jne .nx
    push esi
    push edi
    inc esi
.kc:
    mov al, [edi]
    test al, al
    jz .ke
    cmp al, [esi]
    jne .kn
    inc esi
    inc edi
    jmp .kc
.ke:
    cmp byte [esi], '"'
    jne .kn
    inc esi
.w1:
    cmp byte [esi], ' '
    jne .col
    inc esi
    jmp .w1
.col:
    cmp byte [esi], ':'
    jne .kn
    inc esi
.w2:
    cmp byte [esi], ' '
    jne .num
    inc esi
    jmp .w2
.num:
    call gcal_parse_sint
    pop edi
    add esp, 4
    pop esi
    pop edx
    stc
    ret
.kn:
    pop edi
    pop esi
.nx:
    inc esi
    jmp .scan
.nf:
    pop esi
    pop edx
    clc
    ret

; Find "items" array '[' in JSON at ESI -> ESI pointing right after '[', CF=1
gcal_find_items_array:
    mov edi, str_gc_k_items
    call gem_find_substr
    jnc .nf
.l:
    mov al, [esi]
    test al, al
    jz .nf
    cmp al, '['
    je .ok
    inc esi
    jmp .l
.ok:
    inc esi
    stc
    ret
.nf:
    clc
    ret

; Parse "YYYY-MM-DD" at ESI -> EAX=year, EBX=month, ECX=day (CF=1)
gcal_parse_iso_date:
    push esi
    call gcal_parse_4d
    jnc .no
    mov [gcal_pd_y], eax
    cmp byte [esi], '-'
    jne .no
    inc esi
    call gcal_parse_2d
    jnc .no
    mov [gcal_pd_m], al
    add esi, 2
    cmp byte [esi], '-'
    jne .no
    inc esi
    call gcal_parse_2d
    jnc .no
    movzx ecx, al
    movzx ebx, byte [gcal_pd_m]
    mov eax, [gcal_pd_y]
    pop esi
    stc
    ret
.no:
    pop esi
    clc
    ret

; ----------------------------------------------------------------------------
; Mode 1: Google Apps Script 2-Way Bridge
; ----------------------------------------------------------------------------
gcal_build_bridge_url:
    ; EDI = dst, ESI = action ("list"/"create"/"update"/"delete")
    push esi
    mov esi, gcal_url
    call copy_z_adv
    mov byte [edi], '?'
    inc edi
    mov esi, str_gc_q_tok
    call copy_z_adv
    mov esi, gcal_token
    mov ecx, 160
    call gcal_url_encode
    mov esi, str_gc_q_act
    call copy_z_adv
    pop esi
    call copy_z_adv
    ret

gcal_bridge_sync:
    pushad
    cmp byte [gcal_url], 0
    je .no_url
    call gcal_compute_sync_window

    ; Build GET <url>?token=<tok>&action=list&start=YYYY-MM-DD&end=YYYY-MM-DD
    mov edi, gcal_req_url_buf
    mov esi, str_gc_act_list
    call gcal_build_bridge_url
    mov esi, str_gc_q_start
    call copy_z_adv
    mov eax, [gcal_s_y]
    movzx ebx, byte [gcal_s_m]
    movzx ecx, byte [gcal_s_d]
    call gcal_fmt_iso_date
    add edi, 10
    mov esi, str_gc_q_end
    call copy_z_adv
    mov eax, [gcal_e_y]
    movzx ebx, byte [gcal_e_m]
    movzx ecx, byte [gcal_e_d]
    call gcal_fmt_iso_date
    add edi, 10
    mov byte [edi], 0

    mov dword [gcal_req_method], str_http_m_get
    mov dword [gcal_req_url], gcal_req_url_buf
    mov dword [gcal_req_hdrs], 0
    mov dword [gcal_req_body], 0
    mov dword [gcal_req_body_len], 0
    mov dword [gcal_req_timeout], 2000
    call gcal_https_fetch
    jnc .fail

    cmp ebx, 200
    jne .bad_http
    call gcal_stamp_sync_time
    mov esi, CAL_HTTP_BODY_BUF
    call gcal_parse_bridge_json
    jnc .bad_json
    mov byte [gcal_last_ok], 1
    call fs_save_calendar
    popad
    stc
    ret

.no_url:
    mov esi, str_gc_err_url
    call gcal_set_status
    popad
    clc
    ret
.bad_http:
    mov esi, http_status_str
    call gcal_set_status
    popad
    clc
    ret
.bad_json:
    mov esi, str_gc_err_json
    call gcal_set_status
.fail:
    mov byte [gcal_last_ok], 0
    popad
    clc
    ret

; Parse Bridge JSON at ESI -> updates CAL_EVENTS_V2_ADDR & gcal_synced_cnt
gcal_parse_bridge_json:
    pushad
    mov [gcal_p_base], esi

    ; Optional timezone auto-update if "tz" is present
    mov edi, str_gc_k_tz
    push esi
    mov esi, [gcal_p_base]
    call str_len
    lea edx, [esi + eax]
    pop esi
    call gcal_json_obj_int
    jnc .no_tz
    cmp eax, -12
    jl .no_tz
    cmp eax, 14
    jg .no_tz
    mov [gcal_tz_offset], eax
.no_tz:
    mov esi, [gcal_p_base]
    call gcal_find_items_array
    jnc .fail

    call gcal_clear_google_in_window
    mov dword [gcal_synced_cnt], 0

.item_loop:
    call gcal_json_next_obj
    jnc .done
    ; ESI = obj_start, EDX = obj_end, EAX = next scan ptr
    push eax
    call gcal_zero_tmp_ev
    mov byte [gcal_tmp_ev + CE_FLAGS], CEF_USED | CEF_GOOGLE

    ; Start date "s": "YYYY-MM-DD"
    push esi
    mov edi, str_gc_k_s
    mov ebx, gcal_field_tmp
    mov ecx, 32
    call gcal_json_obj_str
    pop esi
    jnc .skip_item
    push esi
    mov esi, gcal_field_tmp
    call gcal_parse_iso_date
    pop esi
    jnc .skip_item
    mov [gcal_tmp_ev + CE_YEAR], ax
    mov [gcal_tmp_ev + CE_MONTH], bl
    mov [gcal_tmp_ev + CE_DAY], cl

    ; All-day "a": 0/1
    push esi
    mov edi, str_gc_k_a
    call gcal_json_obj_int
    pop esi
    jnc .chk_t
    test eax, eax
    jz .chk_t
    or byte [gcal_tmp_ev + CE_FLAGS], CEF_ALLDAY

.chk_t:
    ; Start time "t": "HH:MM"
    push esi
    mov edi, str_gc_k_t
    mov ebx, gcal_field_tmp
    mov ecx, 16
    call gcal_json_obj_str
    pop esi
    jnc .chk_e
    push esi
    mov esi, gcal_field_tmp
    call gcal_parse_2d
    jnc .t_end
    mov [gcal_tmp_ev + CE_SHOUR], al
    cmp byte [esi + 2], ':'
    jne .t_end
    add esi, 3
    call gcal_parse_2d
    jnc .t_end
    mov [gcal_tmp_ev + CE_SMIN], al
.t_end:
    pop esi

.chk_e:
    ; End time "e": "HH:MM"
    push esi
    mov edi, str_gc_k_e
    mov ebx, gcal_field_tmp
    mov ecx, 16
    call gcal_json_obj_str
    pop esi
    jnc .chk_c
    push esi
    mov esi, gcal_field_tmp
    call gcal_parse_2d
    jnc .e_end
    mov [gcal_tmp_ev + CE_EHOUR], al
    cmp byte [esi + 2], ':'
    jne .e_end
    add esi, 3
    call gcal_parse_2d
    jnc .e_end
    mov [gcal_tmp_ev + CE_EMIN], al
.e_end:
    pop esi

.chk_c:
    ; Color "c": 0..5 (preserve EDX = obj_end!)
    push esi
    mov edi, str_gc_k_c
    call gcal_json_obj_int
    pop esi
    jnc .chk_id
    push edx
    xor edx, edx
    mov ecx, 6
    test eax, eax
    jns .c_mod
    xor eax, eax
.c_mod:
    div ecx
    mov [gcal_tmp_ev + CE_COLOR], dl
    pop edx

.chk_id:
    push esi
    mov edi, str_gc_k_id
    mov ebx, gcal_tmp_ev + CE_GID
    mov ecx, 96
    call gcal_json_obj_str
    pop esi

    push esi
    mov edi, str_gc_k_n
    mov ebx, gcal_tmp_ev + CE_TITLE
    mov ecx, 64
    call gcal_json_obj_str
    pop esi

    push esi
    mov edi, str_gc_k_l
    mov ebx, gcal_tmp_ev + CE_LOC
    mov ecx, 48
    call gcal_json_obj_str
    pop esi

    call gcal_commit_tmp_ev
    jnc .skip_item
    inc dword [gcal_synced_cnt]

.skip_item:
    pop esi                             ; next scan ptr
    jmp .item_loop

.done:
    call gcal_fmt_synced_status
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; Build Bridge JSON body for event at ESI (EDI = dst, BL = include_id)
gcal_build_bridge_json:
    push ebx
    push ecx
    push edx
    push ebp
    mov ebp, esi
    mov byte [edi], '{'
    inc edi
    test bl, bl
    jz .no_id
    mov esi, str_gc_bj_id
    call copy_z_adv
    lea esi, [ebp + CE_GID]
    call gem_json_escape
    mov word [edi], '",'
    add edi, 2
.no_id:
    mov esi, str_gc_bj_s
    call copy_z_adv
    movzx eax, word [ebp + CE_YEAR]
    movzx ebx, byte [ebp + CE_MONTH]
    movzx ecx, byte [ebp + CE_DAY]
    call gcal_fmt_iso_date
    add edi, 10
    mov esi, str_gc_bj_t
    call copy_z_adv
    mov bl, [ebp + CE_SHOUR]
    mov cl, [ebp + CE_SMIN]
    call gcal_fmt_hhmm
    add edi, 5
    mov esi, str_gc_bj_e
    call copy_z_adv
    mov bl, [ebp + CE_EHOUR]
    mov cl, [ebp + CE_EMIN]
    call gcal_fmt_hhmm
    add edi, 5
    mov esi, str_gc_bj_a
    call copy_z_adv
    mov al, '0'
    test byte [ebp + CE_FLAGS], CEF_ALLDAY
    jz .a_ok
    mov al, '1'
.a_ok:
    mov [edi], al
    inc edi
    mov esi, str_gc_bj_c
    call copy_z_adv
    movzx eax, byte [ebp + CE_COLOR]
    add al, '0'
    mov [edi], al
    inc edi
    mov esi, str_gc_bj_n
    call copy_z_adv
    lea esi, [ebp + CE_TITLE]
    call gem_json_escape
    mov esi, str_gc_bj_l
    call copy_z_adv
    lea esi, [ebp + CE_LOC]
    call gem_json_escape
    mov word [edi], '"}'
    add edi, 2
    mov byte [edi], 0
    pop ebp
    pop edx
    pop ecx
    pop ebx
    ret

; Create / Update / Delete via Bridge (ESI = slot_ptr)
gcal_bridge_push:
    ; AL = 1 (create), 2 (update), 3 (delete)
    pushad
    mov ebp, esi
    mov [gcal_push_op], al
    cmp byte [gcal_url], 0
    je .fail

    mov edi, gcal_req_url_buf
    mov esi, str_gc_act_create
    cmp al, 1
    je .url_ok
    mov esi, str_gc_act_update
    cmp al, 2
    je .url_ok
    mov esi, str_gc_act_del
.url_ok:
    call gcal_build_bridge_url
    mov byte [edi], 0

    mov edi, gcal_json_buf
    cmp byte [gcal_push_op], 3
    jne .not_del
    mov esi, str_gc_dj_id
    call copy_z_adv
    lea esi, [ebp + CE_GID]
    call gem_json_escape
    mov word [edi], '"}'
    add edi, 2
    mov byte [edi], 0
    jmp .send
.not_del:
    mov esi, ebp
    xor bl, bl
    cmp byte [gcal_push_op], 2
    jne .bj
    mov bl, 1
.bj:
    call gcal_build_bridge_json

.send:
    mov esi, gcal_json_buf
    call str_len
    mov [gcal_req_body_len], eax
    mov dword [gcal_req_method], str_http_m_post
    mov dword [gcal_req_url], gcal_req_url_buf
    mov dword [gcal_req_hdrs], str_gc_hdr_json
    mov dword [gcal_req_body], gcal_json_buf
    mov dword [gcal_req_timeout], 2000
    call gcal_https_fetch
    jnc .fail

    ; Extract returned "id" on create
    cmp byte [gcal_push_op], 1
    jne .ok_msg
    mov esi, CAL_HTTP_BODY_BUF
    mov edi, str_gc_k_id
    lea ebx, [ebp + CE_GID]
    mov ecx, 96
    call gem_json_get_str
    jnc .ok_msg
    or byte [ebp + CE_FLAGS], CEF_GOOGLE
    call fs_save_calendar
.ok_msg:
    mov esi, str_gc_st_pushed
    call gcal_set_status
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; Mode 2: Direct Google Calendar REST API v3 (OAuth 2.0)
; ----------------------------------------------------------------------------
gcal_oauth_ensure_token:
    pushad
    cmp byte [gcal_cid], 0
    je .fail
    cmp byte [gcal_rtok], 0
    je .fail
    cmp byte [gcal_access_tok], 0
    je .refresh
    mov eax, [pit_ticks]
    cmp eax, [gcal_tok_expire]
    jb .ok

.refresh:
    ; Build x-www-form-urlencoded body
    mov edi, gcal_json_buf
    mov esi, str_gc_oa_cid
    call copy_z_adv
    mov esi, gcal_cid
    mov ecx, 256
    call gcal_url_encode
    mov esi, str_gc_oa_csec
    call copy_z_adv
    mov esi, gcal_csec
    mov ecx, 160
    call gcal_url_encode
    mov esi, str_gc_oa_rtok
    call copy_z_adv
    mov esi, gcal_rtok
    mov ecx, 512
    call gcal_url_encode
    mov esi, str_gc_oa_gt
    call copy_z_adv
    mov byte [edi], 0

    sub edi, gcal_json_buf
    mov [gcal_req_body_len], edi
    mov dword [gcal_req_method], str_http_m_post
    mov dword [gcal_req_url], str_gc_oauth_url
    mov dword [gcal_req_hdrs], str_gc_hdr_form
    mov dword [gcal_req_body], gcal_json_buf
    mov dword [gcal_req_timeout], 2000
    call gcal_https_fetch
    jnc .fail

    cmp ebx, 200
    jne .tok_err
    mov esi, CAL_HTTP_BODY_BUF
    mov edi, str_gc_k_atok
    mov ebx, gcal_access_tok
    mov ecx, GCAL_ATOK_MAX
    call gem_json_get_str
    jnc .tok_err
    mov eax, [pit_ticks]
    add eax, 300000                     ; ~50 min cache
    mov [gcal_tok_expire], eax
.ok:
    popad
    stc
    ret
.tok_err:
    mov esi, str_gc_err_tok
    call gcal_set_status
.fail:
    popad
    clc
    ret

gcal_oauth_build_auth_hdr:
    ; EDI = dst, BL = include_json_ct (0/1)
    push esi
    mov esi, str_gc_hdr_auth
    call copy_z_adv
    mov esi, gcal_access_tok
    call copy_z_adv
    mov word [edi], 0x0A0D
    add edi, 2
    test bl, bl
    jz .end
    mov esi, str_gc_hdr_json
    call copy_z_adv
.end:
    mov byte [edi], 0
    pop esi
    ret

gcal_oauth_sync:
    pushad
    mov byte [gcal_oa_retried], 0
.attempt:
    call gcal_oauth_ensure_token
    jnc .fail
    call gcal_compute_sync_window

    ; Build auth header
    mov edi, gcal_hdr_buf
    xor bl, bl
    call gcal_oauth_build_auth_hdr

    ; Build GET https://www.googleapis.com/calendar/v3/calendars/<cal_id>/events?...
    mov edi, gcal_req_url_buf
    mov esi, str_gc_v3_base
    call copy_z_adv
    mov esi, gcal_cal_id
    mov ecx, 160
    call gcal_url_encode
    mov esi, str_gc_v3_list_q1
    call copy_z_adv
    mov eax, [gcal_s_y]
    movzx ebx, byte [gcal_s_m]
    movzx ecx, byte [gcal_s_d]
    call gcal_fmt_iso_date
    add edi, 10
    mov esi, str_gc_v3_tmin_suf
    call copy_z_adv
    mov eax, [gcal_e_y]
    movzx ebx, byte [gcal_e_m]
    movzx ecx, byte [gcal_e_d]
    call gcal_fmt_iso_date
    add edi, 10
    mov esi, str_gc_v3_tmax_suf
    call copy_z_adv
    mov byte [edi], 0

    mov dword [gcal_req_method], str_http_m_get
    mov dword [gcal_req_url], gcal_req_url_buf
    mov dword [gcal_req_hdrs], gcal_hdr_buf
    mov dword [gcal_req_body], 0
    mov dword [gcal_req_body_len], 0
    mov dword [gcal_req_timeout], 2000
    call gcal_https_fetch
    jnc .fail

    cmp ebx, 401
    jne .not_401
    cmp byte [gcal_oa_retried], 1
    je .bad_http
    mov byte [gcal_oa_retried], 1
    mov byte [gcal_access_tok], 0
    jmp .attempt
.not_401:
    cmp ebx, 200
    jne .bad_http
    call gcal_stamp_sync_time
    mov esi, CAL_HTTP_BODY_BUF
    call gcal_parse_v3_json
    jnc .bad_json
    mov byte [gcal_last_ok], 1
    call fs_save_calendar
    popad
    stc
    ret
.bad_http:
    mov esi, http_status_str
    call gcal_set_status
    popad
    clc
    ret
.bad_json:
    mov esi, str_gc_err_json
    call gcal_set_status
.fail:
    mov byte [gcal_last_ok], 0
    popad
    clc
    ret

; Parse Google Calendar API v3 JSON response at ESI
gcal_parse_v3_json:
    pushad
    call gcal_find_items_array
    jnc .fail
    call gcal_clear_google_in_window
    mov dword [gcal_synced_cnt], 0

.item_l:
    call gcal_json_next_obj
    jnc .done
    push eax
    call gcal_zero_tmp_ev
    mov byte [gcal_tmp_ev + CE_FLAGS], CEF_USED | CEF_GOOGLE

    ; id, summary, location
    push esi
    mov edi, str_gc_k_id
    mov ebx, gcal_tmp_ev + CE_GID
    mov ecx, 96
    call gcal_json_obj_str
    pop esi

    push esi
    mov edi, str_gc_k_summary
    mov ebx, gcal_tmp_ev + CE_TITLE
    mov ecx, 64
    call gcal_json_obj_str
    pop esi

    push esi
    mov edi, str_gc_k_loc
    mov ebx, gcal_tmp_ev + CE_LOC
    mov ecx, 48
    call gcal_json_obj_str
    pop esi

    ; colorId (1..11) -> 0..5
    push esi
    mov edi, str_gc_k_colorid
    mov ebx, gcal_field_tmp
    mov ecx, 8
    call gcal_json_obj_str
    pop esi
    jnc .parse_start
    push esi
    mov esi, gcal_field_tmp
    call gcal_parse_sint
    pop esi
    dec eax
    test eax, eax
    jns .c_m
    xor eax, eax
.c_m:
    push edx
    xor edx, edx
    mov ecx, 6
    div ecx
    mov [gcal_tmp_ev + CE_COLOR], dl
    pop edx

.parse_start:
    push esi
    push edx
    mov edi, str_gc_k_start
    call gcal_find_subobj
    jnc .no_start
    ; Try "date" first (all-day)
    push esi
    mov edi, str_gc_k_date
    mov ebx, gcal_field_tmp
    mov ecx, 32
    call gcal_json_obj_str
    pop esi
    jnc .try_st_dt
    or byte [gcal_tmp_ev + CE_FLAGS], CEF_ALLDAY
    push esi
    mov esi, gcal_field_tmp
    call gcal_parse_iso_date
    pop esi
    jnc .no_start
    mov [gcal_tmp_ev + CE_YEAR], ax
    mov [gcal_tmp_ev + CE_MONTH], bl
    mov [gcal_tmp_ev + CE_DAY], cl
    jmp .start_ok
.try_st_dt:
    mov edi, str_gc_k_dt
    mov ebx, gcal_field_tmp
    mov ecx, 40
    call gcal_json_obj_str
    jnc .no_start
    call gcal_parse_rfc3339_start
.start_ok:
    pop edx
    pop esi

    ; Parse "end" sub-object for timed events
    test byte [gcal_tmp_ev + CE_FLAGS], CEF_ALLDAY
    jnz .commit
    push esi
    push edx
    mov edi, str_gc_k_end
    call gcal_find_subobj
    jnc .end_done
    mov edi, str_gc_k_dt
    mov ebx, gcal_field_tmp
    mov ecx, 40
    call gcal_json_obj_str
    jnc .end_done
    call gcal_parse_rfc3339_end
.end_done:
    pop edx
    pop esi

.commit:
    cmp word [gcal_tmp_ev + CE_YEAR], 0
    je .next
    call gcal_commit_tmp_ev
    jnc .next
    inc dword [gcal_synced_cnt]
.next:
    pop esi
    jmp .item_l

.no_start:
    pop edx
    pop esi
    pop esi
    jmp .item_l
.done:
    call gcal_fmt_synced_status
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; Find "key":{...} inside [ESI..EDX) -> CF=1 with ESI=sub_start, EDX=sub_end
gcal_find_subobj:
    push eax
    push ebx
    mov [gcal_js_end], edx
.l:
    cmp esi, [gcal_js_end]
    jae .nf
    cmp byte [esi], '"'
    jne .nx
    push esi
    push edi
    inc esi
.kc:
    mov al, [edi]
    test al, al
    jz .ke
    cmp al, [esi]
    jne .kn
    inc esi
    inc edi
    jmp .kc
.ke:
    cmp byte [esi], '"'
    jne .kn
    inc esi
.fbr:
    cmp esi, [gcal_js_end]
    jae .kn
    mov al, [esi]
    cmp al, '{'
    je .got
    cmp al, ' '
    je .fb1
    cmp al, ':'
    je .fb1
    cmp al, 9
    je .fb1
    jmp .kn
.fb1:
    inc esi
    jmp .fbr
.got:
    pop edi
    add esp, 4
    call gcal_json_next_obj
    jnc .nf
    pop ebx
    pop eax
    stc
    ret
.kn:
    pop edi
    pop esi
.nx:
    inc esi
    jmp .l
.nf:
    pop ebx
    pop eax
    clc
    ret

; Parse gcal_field_tmp ("YYYY-MM-DDTHH:MM:SS[Z|±...]") into gcal_tmp_ev start
gcal_parse_rfc3339_start:
    pushad
    mov esi, gcal_field_tmp
    call gcal_parse_iso_date
    jnc .d
    mov [gcal_p_y], eax
    mov [gcal_p_m], bl
    mov [gcal_p_d], cl
    xor edx, edx
    xor ebx, ebx
    cmp byte [esi + 10], 'T'
    jne .st
    push esi
    add esi, 11
    call gcal_parse_2d
    pop esi
    jnc .st
    mov dl, al
    cmp byte [esi + 13], ':'
    jne .chk_z
    push esi
    add esi, 14
    call gcal_parse_2d
    pop esi
    jnc .chk_z
    mov bl, al
.chk_z:
    mov eax, [gcal_p_y]
    push ebx
    movzx ebx, byte [gcal_p_m]
    movzx ecx, byte [gcal_p_d]
    cmp byte [esi + 19], 'Z'
    jne .no_z
    push esi
    mov esi, [gcal_tz_offset]
    call cal_utc_to_local
    pop esi
.no_z:
    mov [gcal_tmp_ev + CE_YEAR], ax
    mov [gcal_tmp_ev + CE_MONTH], bl
    mov [gcal_tmp_ev + CE_DAY], cl
    mov [gcal_tmp_ev + CE_SHOUR], dl
    pop ebx
    mov [gcal_tmp_ev + CE_SMIN], bl
    jmp .d
.st:
    mov eax, [gcal_p_y]
    mov [gcal_tmp_ev + CE_YEAR], ax
    mov al, [gcal_p_m]
    mov [gcal_tmp_ev + CE_MONTH], al
    mov al, [gcal_p_d]
    mov [gcal_tmp_ev + CE_DAY], al
.d:
    popad
    ret

gcal_parse_rfc3339_end:
    pushad
    mov esi, gcal_field_tmp
    call gcal_parse_iso_date
    jnc .d
    cmp byte [esi + 10], 'T'
    jne .d
    push eax
    push ebx
    push ecx
    push esi
    add esi, 11
    call gcal_parse_2d
    pop esi
    jnc .pop_d
    mov dl, al
    xor edi, edi
    cmp byte [esi + 13], ':'
    jne .chk_z
    push esi
    add esi, 14
    call gcal_parse_2d
    pop esi
    jnc .chk_z
    movzx edi, al
.chk_z:
    pop ecx
    pop ebx
    pop eax
    cmp byte [esi + 19], 'Z'
    jne .no_z
    push esi
    mov esi, [gcal_tz_offset]
    call cal_utc_to_local
    pop esi
.no_z:
    mov [gcal_tmp_ev + CE_EHOUR], dl
    mov eax, edi
    mov [gcal_tmp_ev + CE_EMIN], al
    popad
    ret
.pop_d:
    add esp, 12
.d:
    popad
    ret

; Build Google Calendar API v3 event JSON for slot EBP into EDI
gcal_build_v3_json:
    pushad
    mov esi, str_gc_v3_j1
    call copy_z_adv
    lea esi, [ebp + CE_TITLE]
    call gem_json_escape
    mov esi, str_gc_v3_j2
    call copy_z_adv
    lea esi, [ebp + CE_LOC]
    call gem_json_escape

    test byte [ebp + CE_FLAGS], CEF_ALLDAY
    jz .timed

    ; All-day: end.date MUST be exclusive (+1 day)
    mov esi, str_gc_v3_sd
    call copy_z_adv
    movzx eax, word [ebp + CE_YEAR]
    movzx ebx, byte [ebp + CE_MONTH]
    movzx ecx, byte [ebp + CE_DAY]
    call gcal_fmt_iso_date
    add edi, 10
    mov esi, str_gc_v3_ed
    call copy_z_adv
    movzx eax, word [ebp + CE_YEAR]
    movzx ebx, byte [ebp + CE_MONTH]
    movzx ecx, byte [ebp + CE_DAY]
    mov edx, 1
    call cal_date_add_days
    call gcal_fmt_iso_date
    add edi, 10
    mov esi, str_gc_v3_close
    call copy_z_adv
    jmp .end

.timed:
    mov esi, str_gc_v3_sdt
    call copy_z_adv
    movzx eax, word [ebp + CE_YEAR]
    movzx ebx, byte [ebp + CE_MONTH]
    movzx ecx, byte [ebp + CE_DAY]
    call gcal_fmt_iso_date
    add edi, 10
    mov byte [edi], 'T'
    inc edi
    mov bl, [ebp + CE_SHOUR]
    mov cl, [ebp + CE_SMIN]
    call gcal_fmt_hhmm
    add edi, 5
    mov dword [edi], ':00'
    add edi, 3
    call gcal_fmt_tz_iso
    add edi, 6

    mov esi, str_gc_v3_edt
    call copy_z_adv
    movzx eax, word [ebp + CE_YEAR]
    movzx ebx, byte [ebp + CE_MONTH]
    movzx ecx, byte [ebp + CE_DAY]
    call gcal_fmt_iso_date
    add edi, 10
    mov byte [edi], 'T'
    inc edi
    mov bl, [ebp + CE_EHOUR]
    mov cl, [ebp + CE_EMIN]
    call gcal_fmt_hhmm
    add edi, 5
    mov dword [edi], ':00'
    add edi, 3
    call gcal_fmt_tz_iso
    add edi, 6
    mov esi, str_gc_v3_close
    call copy_z_adv
.end:
    mov byte [edi], 0
    popad
    ret

; Push Create(1) / Update(2) / Delete(3) via Google Calendar API v3 (ESI=slot)
gcal_oauth_push:
    pushad
    mov ebp, esi
    mov [gcal_push_op], al
    call gcal_oauth_ensure_token
    jnc .fail

    ; URL: https://www.googleapis.com/calendar/v3/calendars/<cal_id>/events[/<gid>]
    mov edi, gcal_req_url_buf
    mov esi, str_gc_v3_base
    call copy_z_adv
    mov esi, gcal_cal_id
    mov ecx, 160
    call gcal_url_encode
    mov esi, str_gc_v3_ev_sfx
    call copy_z_adv
    cmp byte [gcal_push_op], 1
    je .u_done
    mov byte [edi], '/'
    inc edi
    lea esi, [ebp + CE_GID]
    mov ecx, 160
    call gcal_url_encode
.u_done:
    mov byte [edi], 0

    cmp byte [gcal_push_op], 3
    je .do_del
    mov edi, gcal_hdr_buf
    mov bl, 1
    call gcal_oauth_build_auth_hdr
    mov edi, gcal_json_buf
    call gcal_build_v3_json
    mov esi, gcal_json_buf
    call str_len
    mov [gcal_req_body_len], eax
    mov dword [gcal_req_body], gcal_json_buf
    mov dword [gcal_req_method], str_http_m_post
    cmp byte [gcal_push_op], 2
    jne .send
    mov dword [gcal_req_method], str_http_m_patch
    jmp .send
.do_del:
    mov edi, gcal_hdr_buf
    xor bl, bl
    call gcal_oauth_build_auth_hdr
    mov dword [gcal_req_method], str_http_m_del
    mov dword [gcal_req_body], 0
    mov dword [gcal_req_body_len], 0
.send:
    mov dword [gcal_req_url], gcal_req_url_buf
    mov dword [gcal_req_hdrs], gcal_hdr_buf
    mov dword [gcal_req_timeout], 2000
    call gcal_https_fetch
    jnc .fail

    cmp byte [gcal_push_op], 1
    jne .ok_msg
    mov esi, CAL_HTTP_BODY_BUF
    mov edi, str_gc_k_id
    lea ebx, [ebp + CE_GID]
    mov ecx, 96
    call gem_json_get_str
    jnc .ok_msg
    or byte [ebp + CE_FLAGS], CEF_GOOGLE
    call fs_save_calendar
.ok_msg:
    mov esi, str_gc_st_pushed
    call gcal_set_status
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; Mode 3: Google Calendar Secret/Public iCal (.ics) Feed (Read-Only)
; ----------------------------------------------------------------------------
gcal_ics_sync:
    pushad
    cmp byte [gcal_url], 0
    je .no_url
    mov dword [gcal_req_method], str_http_m_get
    mov dword [gcal_req_url], gcal_url
    mov dword [gcal_req_hdrs], 0
    mov dword [gcal_req_body], 0
    mov dword [gcal_req_body_len], 0
    mov dword [gcal_req_timeout], 3500
    call gcal_https_fetch
    jnc .fail

    cmp ebx, 200
    jne .bad_http
    call gcal_stamp_sync_time
    call gcal_parse_ics_buf
    mov byte [gcal_last_ok], 1
    call fs_save_calendar
    popad
    stc
    ret
.no_url:
    mov esi, str_gc_err_url
    call gcal_set_status
    popad
    clc
    ret
.bad_http:
    mov esi, http_status_str
    call gcal_set_status
    popad
    clc
    ret
.fail:
    mov byte [gcal_last_ok], 0
    popad
    clc
    ret

; In-place RFC 5545 line unfolding: collapse CRLF/LF followed by space/tab
gcal_ics_unfold:
    pushad
    mov esi, CAL_HTTP_BODY_BUF
    mov edi, CAL_HTTP_BODY_BUF
.l:
    lodsb
    test al, al
    jz .end
    cmp al, 13
    jne .chk_lf
    cmp byte [esi], 10
    jne .store
    cmp byte [esi + 1], ' '
    je .skip2
    cmp byte [esi + 1], 9
    je .skip2
    jmp .store
.chk_lf:
    cmp al, 10
    jne .store
    cmp byte [esi], ' '
    je .skip1
    cmp byte [esi], 9
    je .skip1
.store:
    stosb
    jmp .l
.skip2:
    add esi, 2
    jmp .l
.skip1:
    inc esi
    jmp .l
.end:
    mov byte [edi], 0
    popad
    ret

; Unescape iCal text (\, \; \\ \n \N) from ESI -> EDI (max ECX)
gcal_ics_unescape:
    push eax
    push ecx
    dec ecx
.l:
    test ecx, ecx
    jz .d
    lodsb
    test al, al
    jz .d
    cmp al, 13
    je .d
    cmp al, 10
    je .d
    cmp al, '\'
    jne .st
    lodsb
    test al, al
    jz .d
    cmp al, 'n'
    je .sp
    cmp al, 'N'
    je .sp
    jmp .st
.sp:
    mov al, ' '
.st:
    stosb
    dec ecx
    jmp .l
.d:
    mov byte [edi], 0
    pop ecx
    pop eax
    ret

; Parse "YYYYMMDD[THHMM[SS][Z]]" at ESI -> sets start(BL=0) or end(BL=1) in gcal_tmp_ev
gcal_ics_parse_dt:
    pushad
    mov [gcal_dt_is_end], bl
    ; Skip property params up to ':'
.fc:
    lodsb
    test al, al
    jz .done
    cmp al, 10
    je .done
    cmp al, ':'
    jne .fc

    call gcal_parse_4d
    jnc .done
    mov [gcal_p_y], eax
    call gcal_parse_2d
    jnc .done
    mov [gcal_p_m], al
    add esi, 2
    call gcal_parse_2d
    jnc .done
    mov [gcal_p_d], al
    add esi, 2

    cmp byte [esi], 'T'
    jne .allday
    inc esi
    call gcal_parse_2d
    jnc .done
    mov dl, al
    add esi, 2
    call gcal_parse_2d
    jnc .done
    mov [gcal_p_min], al
    add esi, 2
    ; Check optional seconds + Z
    cmp byte [esi], 'Z'
    je .do_utc
    cmp byte [esi + 2], 'Z'
    jne .store_timed
.do_utc:
    mov eax, [gcal_p_y]
    movzx ebx, byte [gcal_p_m]
    movzx ecx, byte [gcal_p_d]
    push esi
    mov esi, [gcal_tz_offset]
    call cal_utc_to_local
    pop esi
    mov [gcal_p_y], eax
    mov [gcal_p_m], bl
    mov [gcal_p_d], cl
.store_timed:
    cmp byte [gcal_dt_is_end], 1
    je .st_e
    mov eax, [gcal_p_y]
    mov [gcal_tmp_ev + CE_YEAR], ax
    mov al, [gcal_p_m]
    mov [gcal_tmp_ev + CE_MONTH], al
    mov al, [gcal_p_d]
    mov [gcal_tmp_ev + CE_DAY], al
    mov [gcal_tmp_ev + CE_SHOUR], dl
    mov al, [gcal_p_min]
    mov [gcal_tmp_ev + CE_SMIN], al
    jmp .done
.st_e:
    mov [gcal_tmp_ev + CE_EHOUR], dl
    mov al, [gcal_p_min]
    mov [gcal_tmp_ev + CE_EMIN], al
    jmp .done
.allday:
    cmp byte [gcal_dt_is_end], 1
    je .done
    or byte [gcal_tmp_ev + CE_FLAGS], CEF_ALLDAY
    mov eax, [gcal_p_y]
    mov [gcal_tmp_ev + CE_YEAR], ax
    mov al, [gcal_p_m]
    mov [gcal_tmp_ev + CE_MONTH], al
    mov al, [gcal_p_d]
    mov [gcal_tmp_ev + CE_DAY], al
.done:
    popad
    ret

; Parse unfolded iCal feed at CAL_HTTP_BODY_BUF into CAL_EVENTS_V2_ADDR
gcal_parse_ics_buf:
    pushad
    call gcal_ics_unfold

    ; Keep events within [prev_month .. next_month] of cal_view_year/month
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    mov ecx, 1
    mov edx, -35
    call cal_date_add_days
    call gcal_pack_ymd
    mov [gcal_win_s], eax
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    mov ecx, 28
    mov edx, 35
    call cal_date_add_days
    call gcal_pack_ymd
    mov [gcal_win_e], eax

    ; Clear ALL prior CEF_GOOGLE events for iCal full-feed sync
    mov edi, CAL_EVENTS_V2_ADDR
    mov ecx, CAL_MAX_EVENTS
.clr_g:
    test byte [edi + CE_FLAGS], CEF_GOOGLE
    jz .cg_nx
    mov byte [edi + CE_FLAGS], 0
.cg_nx:
    add edi, CAL_EVENT_SZ
    dec ecx
    jnz .clr_g

    mov dword [gcal_synced_cnt], 0
    mov byte [gcal_in_vevent], 0
    mov esi, CAL_HTTP_BODY_BUF

.line_l:
    cmp byte [esi], 0
    je .done
    mov edi, str_ics_begin
    call str_prefix_ci
    jnc .chk_end
    mov byte [gcal_in_vevent], 1
    call gcal_zero_tmp_ev
    mov byte [gcal_tmp_ev + CE_FLAGS], CEF_USED | CEF_GOOGLE
    mov byte [gcal_tmp_ev + CE_COLOR], 2 ; green for iCal/Google
    jmp .next_ln
.chk_end:
    mov edi, str_ics_end
    call str_prefix_ci
    jnc .in_ev
    cmp byte [gcal_in_vevent], 1
    jne .next_ln
    mov byte [gcal_in_vevent], 0
    ; Filter to [gcal_win_s .. gcal_win_e]
    movzx eax, word [gcal_tmp_ev + CE_YEAR]
    test eax, eax
    jz .next_ln
    movzx ebx, byte [gcal_tmp_ev + CE_MONTH]
    movzx ecx, byte [gcal_tmp_ev + CE_DAY]
    call gcal_pack_ymd
    cmp eax, [gcal_win_s]
    jb .next_ln
    cmp eax, [gcal_win_e]
    ja .next_ln
    ; Ensure default end hour = start+1 for timed events if missing
    test byte [gcal_tmp_ev + CE_FLAGS], CEF_ALLDAY
    jnz .commit_ics
    cmp byte [gcal_tmp_ev + CE_EHOUR], 0
    jne .commit_ics
    cmp byte [gcal_tmp_ev + CE_EMIN], 0
    jne .commit_ics
    mov al, [gcal_tmp_ev + CE_SHOUR]
    inc al
    cmp al, 23
    jbe .eh_ok
    mov al, 23
.eh_ok:
    mov [gcal_tmp_ev + CE_EHOUR], al
.commit_ics:
    call gcal_commit_tmp_ev
    jnc .next_ln
    inc dword [gcal_synced_cnt]
    jmp .next_ln
.in_ev:
    cmp byte [gcal_in_vevent], 1
    jne .next_ln
    mov edi, str_ics_dts
    call str_prefix_ci
    jnc .chk_dte
    xor bl, bl
    call gcal_ics_parse_dt
    jmp .next_ln
.chk_dte:
    mov edi, str_ics_dte
    call str_prefix_ci
    jnc .chk_sum
    mov bl, 1
    call gcal_ics_parse_dt
    jmp .next_ln
.chk_sum:
    mov edi, str_ics_sum
    call str_prefix_ci
    jnc .chk_loc
    push esi
    add esi, 7
    cmp byte [esi], ':'
    je .sum_go
    cmp byte [esi], ';'
    jne .sum_pop
.sum_fc:
    lodsb
    test al, al
    jz .sum_pop
    cmp al, 10
    je .sum_pop
    cmp al, ':'
    jne .sum_fc
    jmp .sum_go_val
.sum_go:
    inc esi
.sum_go_val:
    mov edi, gcal_tmp_ev + CE_TITLE
    mov ecx, 64
    call gcal_ics_unescape
.sum_pop:
    pop esi
    jmp .next_ln
.chk_loc:
    mov edi, str_ics_loc
    call str_prefix_ci
    jnc .chk_uid
    push esi
    add esi, 8
    cmp byte [esi], ':'
    je .loc_go
    cmp byte [esi], ';'
    jne .loc_pop
.loc_fc:
    lodsb
    test al, al
    jz .loc_pop
    cmp al, 10
    je .loc_pop
    cmp al, ':'
    jne .loc_fc
    jmp .loc_go_val
.loc_go:
    inc esi
.loc_go_val:
    mov edi, gcal_tmp_ev + CE_LOC
    mov ecx, 48
    call gcal_ics_unescape
.loc_pop:
    pop esi
    jmp .next_ln
.chk_uid:
    mov edi, str_ics_uid
    call str_prefix_ci
    jnc .next_ln
    push esi
    add esi, 3
    cmp byte [esi], ':'
    je .uid_go
    cmp byte [esi], ';'
    jne .uid_pop
.uid_fc:
    lodsb
    test al, al
    jz .uid_pop
    cmp al, 10
    je .uid_pop
    cmp al, ':'
    jne .uid_fc
    jmp .uid_go_val
.uid_go:
    inc esi
.uid_go_val:
    mov edi, gcal_tmp_ev + CE_GID
    mov ecx, 96
    call gcal_ics_unescape
.uid_pop:
    pop esi
.next_ln:
    lodsb
    test al, al
    jz .done
    cmp al, 10
    jne .next_ln
    jmp .line_l
.done:
    call gcal_fmt_synced_status
    popad
    ret

; Format "Gmail: Synced N @ HH:MM" into gcal_status_buf
gcal_fmt_synced_status:
    pushad
    mov edi, gcal_status_buf
    mov esi, str_gc_st_sync1
    call copy_z_adv
    mov eax, [gcal_synced_cnt]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_gc_st_sync2
    call copy_z_adv
    mov esi, gcal_last_sync
    call copy_z_adv
    mov byte [edi], 0
    popad
    ret

; ----------------------------------------------------------------------------
; Unified Public Dispatchers
; ----------------------------------------------------------------------------
gcal_sync_current_view:
    pushad
    cmp byte [gcal_mode], 0
    je .off
    mov esi, str_gc_st_syncing
    call gcal_set_status
    call term_live_flush

    cmp byte [gcal_mode], 1
    je .m1
    cmp byte [gcal_mode], 2
    je .m2
    call gcal_ics_sync
    jmp .done
.m1:
    call gcal_bridge_sync
    jmp .done
.m2:
    call gcal_oauth_sync
    jmp .done
.off:
    mov esi, str_gc_st_off
    call gcal_set_status
.done:
    mov byte [gui_full_dirty], 1
    popad
    ret

; ESI = event slot pointer
gcal_on_event_created:
    pushad
    cmp byte [gcal_mode], 1
    je .m1
    cmp byte [gcal_mode], 2
    je .m2
    popad
    ret
.m1:
    mov al, 1
    call gcal_bridge_push
    popad
    ret
.m2:
    mov al, 1
    call gcal_oauth_push
    popad
    ret

gcal_on_event_updated:
    pushad
    test byte [esi + CE_FLAGS], CEF_GOOGLE
    jz .done
    cmp byte [gcal_mode], 1
    je .m1
    cmp byte [gcal_mode], 2
    je .m2
.done:
    popad
    ret
.m1:
    mov al, 2
    call gcal_bridge_push
    popad
    ret
.m2:
    mov al, 2
    call gcal_oauth_push
    popad
    ret

gcal_on_event_deleted:
    pushad
    test byte [esi + CE_FLAGS], CEF_GOOGLE
    jz .done
    cmp byte [gcal_mode], 1
    je .m1
    cmp byte [gcal_mode], 2
    je .m2
.done:
    popad
    ret
.m1:
    mov al, 3
    call gcal_bridge_push
    popad
    ret
.m2:
    mov al, 3
    call gcal_oauth_push
    popad
    ret

gcal_load_demo_ics:
    pushad
    mov byte [gcal_mode], 3
    mov esi, str_gc_demo_ics_url
    mov edi, gcal_url
    mov ecx, GCAL_URL_MAX
    call gcal_copy_n
    call gcal_sync_current_view
    popad
    ret

; ----------------------------------------------------------------------------
; gcal_selftest: quick boot check for date math, TZ conversion, JSON & iCal
; ----------------------------------------------------------------------------
gcal_selftest:
    pushad
    mov byte [gcal_selftest_ok], 0

    ; 1. Leap year: 2024-02-28 + 1 == 2024-02-29
    mov eax, 2024
    mov ebx, 2
    mov ecx, 28
    mov edx, 1
    call cal_date_add_days
    cmp eax, 2024
    jne .done
    cmp ebx, 2
    jne .done
    cmp ecx, 29
    jne .done

    ; 2. Year rollover: 2026-12-31 + 1 == 2027-01-01
    mov eax, 2026
    mov ebx, 12
    mov ecx, 31
    mov edx, 1
    call cal_date_add_days
    cmp eax, 2027
    jne .done
    cmp ebx, 1
    jne .done
    cmp ecx, 1
    jne .done

    ; 3. Negative rollover: 2026-01-01 - 1 == 2025-12-31
    mov eax, 2026
    mov ebx, 1
    mov ecx, 1
    mov edx, -1
    call cal_date_add_days
    cmp eax, 2025
    jne .done
    cmp ebx, 12
    jne .done
    cmp ecx, 31
    jne .done

    ; 4. UTC -> Local midnight rollover: 2026-12-26 02:00 UTC + (-5) == 2026-12-25 21:00
    mov eax, 2026
    mov ebx, 12
    mov ecx, 26
    mov dl, 2
    mov esi, -5
    call cal_utc_to_local
    cmp eax, 2026
    jne .done
    cmp ebx, 12
    jne .done
    cmp ecx, 25
    jne .done
    cmp dl, 21
    jne .done

    ; 5. JSON parser smoke test (using gcal_json_buf)
    mov esi, str_gc_st_sample
    mov edi, str_gc_k_id
    mov ebx, gcal_field_tmp
    mov ecx, 32
    call gem_json_get_str
    jnc .done
    cmp word [gcal_field_tmp], 'ok'
    jne .done

    mov byte [gcal_selftest_ok], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; State & Strings
; ----------------------------------------------------------------------------
gcal_mode:          db 0                ; 0=Off, 1=Bridge, 2=OAuth, 3=iCal
gcal_tz_offset:     dd -5
gcal_url:           times GCAL_URL_MAX db 0
gcal_token:         times GCAL_TOK_MAX db 0
gcal_cid:           times GCAL_CID_MAX db 0
gcal_csec:          times GCAL_CSEC_MAX db 0
gcal_rtok:          times GCAL_RTOK_MAX db 0
gcal_cal_id:        times GCAL_CALID_MAX db 0
gcal_access_tok:    times GCAL_ATOK_MAX db 0
gcal_tok_expire:    dd 0
gcal_synced_cnt:    dd 0
gcal_last_ok:       db 0
gcal_selftest_ok:   db 0
gcal_last_sync:     times 12 db 0
gcal_status_buf:    times 72 db 0

gcal_req_method:    dd 0
gcal_req_url:       dd 0
gcal_req_hdrs:      dd 0
gcal_req_body:      dd 0
gcal_req_body_len:  dd 0
gcal_req_timeout:   dd 2000

gcal_cur_method:    dd 0
gcal_cur_hdrs:      dd 0
gcal_cur_body:      dd 0
gcal_cur_body_len:  dd 0
gcal_cur_tls:       db 0
gcal_cur_port:      dw 443
gcal_hops:          dd 0
gcal_oa_retried:    db 0
gcal_push_op:       db 0
gcal_in_vevent:     db 0
gcal_dt_is_end:     db 0

gcal_win_s:         dd 0
gcal_win_e:         dd 0
gcal_s_y:           dd 0
gcal_s_m:           db 0
gcal_s_d:           db 0
gcal_e_y:           dd 0
gcal_e_m:           db 0
gcal_e_d:           db 0

gcal_p_base:        dd 0
gcal_p_y:           dd 0
gcal_p_m:           db 0
gcal_p_d:           db 0
gcal_p_min:         db 0
gcal_pd_y:          dd 0
gcal_pd_m:          db 0
gcal_js_end:        dd 0
gcal_js_dst:        dd 0
gcal_js_max:        dd 0

gcal_cur_url:       times GCAL_PATH_MAX db 0
gcal_req_url_buf:   times GCAL_PATH_MAX db 0
gcal_host_buf:      times 128 db 0
gcal_path_buf:      times GCAL_PATH_MAX db 0
gcal_hdr_buf:       times 512 db 0
gcal_json_buf:      times 1536 db 0
gcal_cfg_line:      times 512 db 0
gcal_field_tmp:     times 64 db 0
gcal_tmp_ev:        times 256 db 0

hex_digits:         db "0123456789ABCDEF", 0
str_gc_primary:     db "primary", 0
str_gc_https:       db "https://", 0
str_gc_http:        db "http://", 0
str_gc_loc_hdr:     db "location:", 0
str_gc_oauth_url:   db "https://oauth2.googleapis.com/token", 0
str_gc_v3_base:     db "https://www.googleapis.com/calendar/v3/calendars/", 0
str_gc_v3_ev_sfx:   db "/events", 0
str_gc_v3_list_q1:  db "/events?singleEvents=true&orderBy=startTime&maxResults=100&timeMin=", 0
str_gc_v3_tmin_suf: db "T00%3A00%3A00Z&timeMax=", 0
str_gc_v3_tmax_suf: db "T23%3A59%3A59Z&fields=items(id,summary,location,colorId,start,end)", 0
str_gc_demo_ics_url: db "https://calendar.google.com/calendar/ical/en.usa%23holiday%40group.v.calendar.google.com/public/basic.ics", 0

str_gc_hdr_json:    db "Content-Type: application/json", 13, 10, 0
str_gc_hdr_form:    db "Content-Type: application/x-www-form-urlencoded", 13, 10, 0
str_gc_hdr_auth:    db "Authorization: Bearer ", 0

str_gc_q_tok:       db "token=", 0
str_gc_q_act:       db "&action=", 0
str_gc_q_start:     db "&start=", 0
str_gc_q_end:       db "&end=", 0
str_gc_act_list:    db "list", 0
str_gc_act_create:  db "create", 0
str_gc_act_update:  db "update", 0
str_gc_act_del:     db "delete", 0

str_gc_oa_cid:      db "client_id=", 0
str_gc_oa_csec:     db "&client_secret=", 0
str_gc_oa_rtok:     db "&refresh_token=", 0
str_gc_oa_gt:       db "&grant_type=refresh_token", 0

str_gc_bj_id:       db '"id":"', 0
str_gc_bj_s:        db '"s":"', 0
str_gc_bj_t:        db '","t":"', 0
str_gc_bj_e:        db '","e":"', 0
str_gc_bj_a:        db '","a":', 0
str_gc_bj_c:        db ',"c":', 0
str_gc_bj_n:        db ',"n":"', 0
str_gc_bj_l:        db '","l":"', 0
str_gc_dj_id:       db '{"id":"', 0

str_gc_v3_j1:       db '{"summary":"', 0
str_gc_v3_j2:       db '","location":"', 0
str_gc_v3_sd:       db '","start":{"date":"', 0
str_gc_v3_ed:       db '"},"end":{"date":"', 0
str_gc_v3_sdt:      db '","start":{"dateTime":"', 0
str_gc_v3_edt:      db '"},"end":{"dateTime":"', 0
str_gc_v3_close:    db '"}}', 0

str_gc_k_items:     db '"items"', 0
str_gc_k_tz:        db "tz", 0
str_gc_k_s:         db "s", 0
str_gc_k_t:         db "t", 0
str_gc_k_e:         db "e", 0
str_gc_k_a:         db "a", 0
str_gc_k_c:         db "c", 0
str_gc_k_id:        db "id", 0
str_gc_k_n:         db "n", 0
str_gc_k_l:         db "l", 0
str_gc_k_atok:      db "access_token", 0
str_gc_k_summary:   db "summary", 0
str_gc_k_loc:       db "location", 0
str_gc_k_colorid:   db "colorId", 0
str_gc_k_start:     db "start", 0
str_gc_k_end:       db "end", 0
str_gc_k_date:      db "date", 0
str_gc_k_dt:        db "dateTime", 0

str_ics_begin:      db "BEGIN:VEVENT", 0
str_ics_end:        db "END:VEVENT", 0
str_ics_dts:        db "DTSTART", 0
str_ics_dte:        db "DTEND", 0
str_ics_sum:        db "SUMMARY", 0
str_ics_loc:        db "LOCATION", 0
str_ics_uid:        db "UID", 0

str_gck_mode:       db "MODE=", 0
str_gck_tz:         db "TZ=", 0
str_gck_calid:      db "CALID=", 0
str_gck_url:        db "URL=", 0
str_gck_tok:        db "TOKEN=", 0
str_gck_cid:        db "CID=", 0
str_gck_csec:       db "CSEC=", 0
str_gck_rtok:       db "RTOK=", 0

str_gc_st_off:      db "Gmail: Local only (click [Gmail] to link)", 0
str_gc_st_ready:    db "Gmail: Ready (click [Sync])", 0
str_gc_st_syncing:  db "Gmail: Syncing over TLS 1.3...", 0
str_gc_st_sync1:    db "Gmail: Synced ", 0
str_gc_st_sync2:    db " events @ ", 0
str_gc_st_pushed:   db "Gmail: Pushed change OK", 0
str_gc_err_url:     db "Gmail ERR: Invalid/missing URL", 0
str_gc_err_dns:     db "Gmail ERR: DNS lookup failed", 0
str_gc_err_redir:   db "Gmail ERR: Redirect failed", 0
str_gc_err_json:    db "Gmail ERR: Bad JSON response", 0
str_gc_err_tok:     db "Gmail ERR: OAuth token failed", 0
str_gc_st_sample:   db '{"id":"ok"}', 0

str_wb_up:          db "^", 0
str_wb_dn:          db "v", 0
