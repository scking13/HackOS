; ============================================================================
; HackOS Navigator 95 - Network, URL, Cache, Cookies & Error Engine
; ============================================================================

; ----------------------------------------------------------------------------
; Strict Bounded String & Hashing Helpers
; ----------------------------------------------------------------------------
; web_str_eq_ci: strict full NUL-to-NUL case-insensitive equality (ESI vs EDI)
web_str_eq_ci:
    push eax
    push ebx
    push esi
    push edi
.l:
    mov al, [esi]
    mov bl, [edi]
    cmp al, 'A'
    jb .a_ok
    cmp al, 'Z'
    ja .a_ok
    add al, 32
.a_ok:
    cmp bl, 'A'
    jb .b_ok
    cmp bl, 'Z'
    ja .b_ok
    add bl, 32
.b_ok:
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

; web_str_prefix_ci: CF=1 if ESI starts with NUL-terminated EDI (CI)
web_str_prefix_ci:
    push eax
    push ebx
    push esi
    push edi
.l:
    mov bl, [edi]
    test bl, bl
    jz .yes
    mov al, [esi]
    test al, al
    jz .no
    cmp al, 'A'
    jb .a_ok
    cmp al, 'Z'
    ja .a_ok
    add al, 32
.a_ok:
    cmp bl, 'A'
    jb .b_ok
    cmp bl, 'Z'
    ja .b_ok
    add bl, 32
.b_ok:
    cmp al, bl
    jne .no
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

; web_copy_bounded: copy ESI -> EDI, max ECX bytes total (incl. NUL), advances EDI to NUL
web_copy_bounded:
    push eax
    push ecx
    push esi
    test ecx, ecx
    jz .done
    dec ecx
.l:
    test ecx, ecx
    jz .term
    lodsb
    test al, al
    jz .term
    mov [edi], al
    inc edi
    dec ecx
    jmp .l
.term:
    mov byte [edi], 0
.done:
    pop esi
    pop ecx
    pop eax
    ret

; web_append_bounded: append ESI -> EDI while EDI < EBP, always NUL-terminates
web_append_bounded:
    push eax
    push esi
.l:
    cmp edi, ebp
    jae .term
    lodsb
    test al, al
    jz .term
    mov [edi], al
    inc edi
    jmp .l
.term:
    mov byte [edi], 0
    pop esi
    pop eax
    ret

; web_append_dec: append unsigned EAX decimal at EDI (bounded by EBP)
web_append_dec:
    push eax
    push ecx
    push edx
    push esi
    push edi
    mov edi, web_num_tmp
    call fmt_dec
    pop edi
    mov esi, web_num_tmp
    call web_append_bounded
    pop esi
    pop edx
    pop ecx
    pop eax
    ret

; web_append_ip: append IPv4 EAX (BE) at EDI (bounded by EBP)
web_append_ip:
    push eax
    push esi
    push edi
    mov edi, web_num_tmp
    call net_fmt_ip
    pop edi
    mov esi, web_num_tmp
    call web_append_bounded
    pop esi
    pop eax
    ret

; web_str_hash32: FNV-1a 32-bit hash of NUL-term ESI -> EAX
web_str_hash32:
    push ebx
    push esi
    mov eax, 0x811C9DC5
.l:
    movzx ebx, byte [esi]
    test bl, bl
    jz .done
    cmp bl, 'A'
    jb .ok
    cmp bl, 'Z'
    ja .ok
    add bl, 32
.ok:
    xor eax, ebx
    imul eax, 0x01000193
    inc esi
    jmp .l
.done:
    pop esi
    pop ebx
    ret

; web_progress_ui: EAX = percent (0..100), ESI = status string (or 0)
web_progress_ui:
    pushad
    mov [web_load_pct], eax
    inc dword [web_throb_phase]
    test esi, esi
    jz .flush
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
.flush:
    call term_live_flush
    popad
    ret

; web_check_cancel: polls keyboard for Esc during loading
web_check_cancel:
    push eax
    call kbd_pop_char
    jnc .ok
    cmp al, 27
    jne .ok
    mov byte [web_cancelled], 1
.ok:
    pop eax
    ret

; ----------------------------------------------------------------------------
; Visited Links Ring (128 slots in web_visited_tbl)
; ----------------------------------------------------------------------------
web_visited_add:
    pushad
    cmp byte [esi], 0
    je .done
    push esi
    call web_str_hash32
    mov ebx, eax
    pop esi
    push esi
    call str_len
    mov edx, eax
    pop esi

    ; Check if already present
    xor ecx, ecx
.chk:
    cmp ecx, WEB_VIS_MAX
    jae .ins
    imul edi, ecx, WEB_VIS_SZ
    add edi, web_visited_tbl
    cmp [edi + 0], ebx
    jne .nx
    cmp [edi + 4], edx
    je .done
.nx:
    inc ecx
    jmp .chk

.ins:
    mov ecx, [web_vis_next]
    imul edi, ecx, WEB_VIS_SZ
    add edi, web_visited_tbl
    mov [edi + 0], ebx
    mov [edi + 4], edx
    add edi, 8
    push ecx
    mov ecx, 23
    call web_copy_bounded
    pop ecx
    inc ecx
    cmp ecx, WEB_VIS_MAX
    jb .sv
    xor ecx, ecx
.sv:
    mov [web_vis_next], ecx
.done:
    popad
    ret

; web_visited_check: ESI = url -> CF=1 if visited
web_visited_check:
    push eax
    push ebx
    push ecx
    push edx
    push esi
    push edi
    cmp byte [esi], 0
    je .no
    push esi
    call web_str_hash32
    mov ebx, eax
    pop esi
    call str_len
    mov edx, eax
    xor ecx, ecx
.l:
    cmp ecx, WEB_VIS_MAX
    jae .no
    imul edi, ecx, WEB_VIS_SZ
    add edi, web_visited_tbl
    cmp [edi + 0], ebx
    jne .nx
    cmp [edi + 4], edx
    je .yes
.nx:
    inc ecx
    jmp .l
.yes:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    stc
    ret
.no:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    clc
    ret

; ----------------------------------------------------------------------------
; Session History (64 slots x 640 B in web_hist_buf)
; ----------------------------------------------------------------------------
web_hist_save_scroll:
    push eax
    push edi
    mov eax, [web_hist_idx]
    test eax, eax
    js .done
    cmp eax, [web_hist_cnt]
    jae .done
    imul edi, eax, WEB_HIST_SZ
    add edi, web_hist_buf
    mov eax, [web_scroll_y]
    mov [edi + WEB_HIST_SCROLL], eax
.done:
    pop edi
    pop eax
    ret

web_hist_push:
    pushad
    ; Avoid duplicate consecutive entry with same URL
    mov eax, [web_hist_idx]
    test eax, eax
    js .do_push
    imul edi, eax, WEB_HIST_SZ
    add edi, web_hist_buf
    mov esi, web_url_buf
    call web_str_eq_ci
    jnc .do_push
    ; Update metadata in place
    mov esi, web_page_title
    push edi
    add edi, WEB_HIST_TITLE
    mov ecx, 63
    call web_copy_bounded
    pop edi
    mov esi, http_status_str
    push edi
    add edi, WEB_HIST_STATUS
    mov ecx, 47
    call web_copy_bounded
    pop edi
    mov eax, [web_scroll_y]
    mov [edi + WEB_HIST_SCROLL], eax
    mov al, [web_cur_tls]
    mov [edi + WEB_HIST_TLS], al
    mov al, [web_view_mode]
    mov [edi + WEB_HIST_VMODE], al
    popad
    ret

.do_push:
    mov eax, [web_hist_idx]
    inc eax
    cmp eax, WEB_HIST_MAX
    jb .ok
    ; Shift older entries down by 1
    mov esi, web_hist_buf + WEB_HIST_SZ
    mov edi, web_hist_buf
    mov ecx, ((WEB_HIST_MAX - 1) * WEB_HIST_SZ) / 4
    rep movsd
    mov eax, WEB_HIST_MAX - 1
.ok:
    mov [web_hist_idx], eax
    inc eax
    mov [web_hist_cnt], eax
    dec eax
    imul edi, eax, WEB_HIST_SZ
    add edi, web_hist_buf
    push edi
    mov esi, web_url_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded
    pop edi
    push edi
    add edi, WEB_HIST_TITLE
    mov esi, web_page_title
    mov ecx, 63
    call web_copy_bounded
    pop edi
    push edi
    add edi, WEB_HIST_STATUS
    mov esi, http_status_str
    mov ecx, 47
    call web_copy_bounded
    pop edi
    mov eax, [web_scroll_y]
    mov [edi + WEB_HIST_SCROLL], eax
    mov al, [web_cur_tls]
    mov [edi + WEB_HIST_TLS], al
    mov al, [web_view_mode]
    mov [edi + WEB_HIST_VMODE], al
    popad
    ret

web_hist_go_back:
    pushad
    cmp dword [web_hist_idx], 0
    jle .done
    call web_hist_save_scroll
    dec dword [web_hist_idx]
    mov eax, [web_hist_idx]
    imul esi, eax, WEB_HIST_SZ
    add esi, web_hist_buf
    mov eax, [esi + WEB_HIST_SCROLL]
    push eax
    ; Copy URL out to web_redir_buf BEFORE navigating (web_navigate_keep_hist overwrites web_url_buf)
    mov edi, web_redir_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded
    mov esi, web_redir_buf
    call web_navigate_keep_hist
    pop eax
    mov [web_scroll_y], eax
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

web_hist_go_fwd:
    pushad
    mov ecx, [web_hist_idx]
    inc ecx
    cmp ecx, [web_hist_cnt]
    jae .done
    call web_hist_save_scroll
    mov [web_hist_idx], ecx
    imul esi, ecx, WEB_HIST_SZ
    add esi, web_hist_buf
    mov eax, [esi + WEB_HIST_SCROLL]
    push eax
    mov edi, web_redir_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded
    mov esi, web_redir_buf
    call web_navigate_keep_hist
    pop eax
    mov [web_scroll_y], eax
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; 8-Slot RAM Page Cache (8 x 64 KB at web_page_cache)
; ----------------------------------------------------------------------------
web_cache_clear:
    pushad
    mov edi, web_page_cache
    xor eax, eax
    mov ecx, (WEB_CACHE_MAX * WEB_CACHE_SLOT_SZ) / 4
    rep stosd
    mov dword [web_cache_next], 0
    popad
    ret

; web_cache_lookup: ESI = URL -> CF=1, EDI = slot_ptr
web_cache_lookup:
    push eax
    push ecx
    xor ecx, ecx
.l:
    cmp ecx, WEB_CACHE_MAX
    jae .miss
    mov edi, ecx
    shl edi, 16
    add edi, web_page_cache
    cmp byte [edi + WC_VALID], 1
    jne .nx
    push edi
    add edi, WC_URL
    call web_str_eq_ci
    pop edi
    jc .hit
.nx:
    inc ecx
    jmp .l
.hit:
    pop ecx
    pop eax
    stc
    ret
.miss:
    pop ecx
    pop eax
    clc
    ret

web_cache_store:
    pushad
    mov eax, [html_body_len]
    cmp byte [web_view_mode], WEB_VIEW_HTML
    jne .wc_len_chk
    cmp dword [web_orig_body_len], 0
    je .wc_len_chk
    mov eax, [web_orig_body_len]
.wc_len_chk:
    cmp eax, WEB_CACHE_BODY_MAX
    ja .done
    cmp byte [web_url_buf], 0
    je .done

    ; Update existing slot or allocate next round-robin slot
    mov esi, web_url_buf
    call web_cache_lookup
    jc .write
    mov ecx, [web_cache_next]
    mov edi, ecx
    shl edi, 16
    add edi, web_page_cache
    inc ecx
    cmp ecx, WEB_CACHE_MAX
    jb .nc
    xor ecx, ecx
.nc:
    mov [web_cache_next], ecx

.write:
    mov byte [edi + WC_VALID], 1
    mov al, [web_cur_tls]
    mov [edi + WC_TLS], al
    mov al, [web_view_mode]
    mov [edi + WC_VMODE], al
    mov eax, [web_last_code]
    mov [edi + WC_CODE], eax
    mov eax, [html_body_len]
    mov [edi + WC_BLEN], eax
    push edi
    add edi, WC_URL
    mov esi, web_url_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded
    pop edi
    push edi
    add edi, WC_STATUS
    mov esi, http_status_str
    mov ecx, 47
    call web_copy_bounded
    pop edi
    push edi
    add edi, WC_MIME
    mov esi, web_mime_buf
    mov ecx, 63
    call web_copy_bounded
    pop edi
    push edi
    add edi, WC_TITLE
    mov esi, web_page_title
    mov ecx, 63
    call web_copy_bounded
    pop edi
    push edi
    add edi, WC_HDRS
    mov esi, web_raw_hdrs_snap
    mov ecx, 323
    call web_copy_bounded
    pop edi
    ; Copy body (prefer pristine pre-script HTML_BODY_BUF when available)
    mov esi, [html_body_ptr]
    mov ecx, [html_body_len]
    cmp byte [web_view_mode], WEB_VIEW_HTML
    jne .wc_cp
    cmp dword [web_orig_body_len], 0
    je .wc_cp
    mov esi, HTML_BODY_BUF
    mov ecx, [web_orig_body_len]
    mov [edi + WC_BLEN], ecx
.wc_cp:
    add edi, WC_BODY
    rep movsb
    mov byte [edi], 0
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; HTTP Cookie Jar (16 slots in web_cookies)
; ----------------------------------------------------------------------------
web_cookies_clear:
    pushad
    mov edi, web_cookies
    xor eax, eax
    mov ecx, (WEB_COOKIE_MAX * WEB_COOKIE_SZ) / 4
    rep stosd
    popad
    ret

; Parse all Set-Cookie: headers from HTML_BUF_ADDR for current [web_host_buf]
web_cookies_parse_headers:
    pushad
    mov esi, HTML_BUF_ADDR
.line:
    mov al, [esi]
    test al, al
    jz .done
    cmp dword [esi], 0x0A0D0A0D
    je .done
    cmp word [esi], 0x0A0A
    je .done
    mov edi, str_web_hdr_setck
    call web_str_prefix_ci
    jnc .next_ln
    add esi, 11
.sk_sp:
    cmp byte [esi], ' '
    je .ssa
    cmp byte [esi], 9
    jne .got_ck
.ssa:
    inc esi
    jmp .sk_sp
.got_ck:
    call web_cookie_store_one
.next_ln:
    lodsb
    test al, al
    jz .done
    cmp al, 10
    jne .next_ln
    jmp .line
.done:
    popad
    ret

web_cookie_store_one:
    ; ESI points at "name=value; attr1; attr2\r\n"
    pushad
    mov edi, web_ck_tmp_name
    mov ecx, 46
.cn:
    lodsb
    test al, al
    jz .fail
    cmp al, 13
    je .fail
    cmp al, 10
    je .fail
    cmp al, ';'
    je .fail
    cmp al, '='
    je .cnd
    cmp ecx, 0
    je .cn
    mov [edi], al
    inc edi
    dec ecx
    jmp .cn
.cnd:
    mov byte [edi], 0
    cmp byte [web_ck_tmp_name], 0
    je .fail
    mov edi, web_ck_tmp_val
    mov ecx, 90
.cv:
    lodsb
    test al, al
    jz .cvd
    cmp al, 13
    je .cvd
    cmp al, 10
    je .cvd
    cmp al, ';'
    je .cvd
    cmp ecx, 0
    je .cv
    mov [edi], al
    inc edi
    dec ecx
    jmp .cv
.cvd:
    mov byte [edi], 0
    ; Default domain = web_host_buf, path = "/", secure = 0, delete = 0
    push esi
    mov esi, web_host_buf
    mov edi, web_ck_tmp_dom
    mov ecx, 63
    call web_copy_bounded
    mov word [web_ck_tmp_path], 0x002F
    mov byte [web_ck_tmp_sec], 0
    mov byte [web_ck_tmp_del], 0
    pop esi
    dec esi
    ; Parse attributes until CR/LF/NUL
.attrs:
    lodsb
    test al, al
    jz .commit
    cmp al, 13
    je .commit
    cmp al, 10
    je .commit
    cmp al, ';'
    je .attrs
    cmp al, ' '
    je .attrs
    dec esi
    mov edi, str_web_ck_dom
    call web_str_prefix_ci
    jnc .chk_p
    add esi, 7
    cmp byte [esi], '.'
    jne .cdm
    inc esi
.cdm:
    mov edi, web_ck_tmp_dom
    mov ecx, 63
.cdl:
    lodsb
    test al, al
    jz .cd_end
    cmp al, 13
    je .cd_end
    cmp al, 10
    je .cd_end
    cmp al, ';'
    je .cd_d
    cmp ecx, 0
    je .cdl
    mov [edi], al
    inc edi
    dec ecx
    jmp .cdl
.cd_end:
    mov byte [edi], 0
    jmp .commit
.cd_d:
    mov byte [edi], 0
    jmp .attrs
.chk_p:
    mov edi, str_web_ck_path
    call web_str_prefix_ci
    jnc .chk_ma
    add esi, 5
    mov edi, web_ck_tmp_path
    mov ecx, 47
.cpl:
    lodsb
    test al, al
    jz .cp_end
    cmp al, 13
    je .cp_end
    cmp al, 10
    je .cp_end
    cmp al, ';'
    je .cp_d
    cmp ecx, 0
    je .cpl
    mov [edi], al
    inc edi
    dec ecx
    jmp .cpl
.cp_end:
    mov byte [edi], 0
    jmp .commit
.cp_d:
    mov byte [edi], 0
    jmp .attrs
.chk_ma:
    mov edi, str_web_ck_maxage
    call web_str_prefix_ci
    jnc .chk_sec
    add esi, 8
    cmp byte [esi], '0'
    jne .sk_attr
    mov byte [web_ck_tmp_del], 1
    jmp .sk_attr
.chk_sec:
    mov edi, str_web_ck_sec
    call web_str_prefix_ci
    jnc .sk_attr
    mov byte [web_ck_tmp_sec], 1
.sk_attr:
    lodsb
    test al, al
    jz .commit
    cmp al, 13
    je .commit
    cmp al, 10
    je .commit
    cmp al, ';'
    je .attrs
    jmp .sk_attr

.commit:
    ; Find existing matching (domain, name) slot or first free slot
    mov ebx, -1
    xor ecx, ecx
.find:
    cmp ecx, WEB_COOKIE_MAX
    jae .use_free
    imul edi, ecx, WEB_COOKIE_SZ
    add edi, web_cookies
    cmp byte [edi + WCK_USED], 1
    jne .note_free
    push edi
    add edi, WCK_DOMAIN
    mov esi, web_ck_tmp_dom
    call web_str_eq_ci
    pop edi
    jnc .fnx
    push edi
    add edi, WCK_NAME
    mov esi, web_ck_tmp_name
    call web_str_eq_ci
    pop edi
    jc .got_slot
    jmp .fnx
.note_free:
    test ebx, ebx
    jns .fnx
    mov ebx, ecx
.fnx:
    inc ecx
    jmp .find

.use_free:
    cmp byte [web_ck_tmp_del], 1
    je .fail
    test ebx, ebx
    js .fail
    imul edi, ebx, WEB_COOKIE_SZ
    add edi, web_cookies
.got_slot:
    cmp byte [web_ck_tmp_del], 1
    jne .write
    mov byte [edi + WCK_USED], 0
    jmp .fail
.write:
    mov byte [edi + WCK_USED], 1
    mov al, [web_ck_tmp_sec]
    mov [edi + WCK_SECURE], al
    push edi
    add edi, WCK_DOMAIN
    mov esi, web_ck_tmp_dom
    mov ecx, 63
    call web_copy_bounded
    pop edi
    push edi
    add edi, WCK_PATH
    mov esi, web_ck_tmp_path
    mov ecx, 47
    call web_copy_bounded
    pop edi
    push edi
    add edi, WCK_NAME
    mov esi, web_ck_tmp_name
    mov ecx, 47
    call web_copy_bounded
    pop edi
    add edi, WCK_VAL
    mov esi, web_ck_tmp_val
    mov ecx, 91
    call web_copy_bounded
.fail:
    popad
    ret

; Build "Cookie: a=b; c=d\r\n" into EDI (bounded by EBP) for current host/path/tls
web_cookies_build_header:
    pushad
    xor ebx, ebx                        ; count matched
    xor ecx, ecx
.l:
    cmp ecx, WEB_COOKIE_MAX
    jae .done
    imul edx, ecx, WEB_COOKIE_SZ
    add edx, web_cookies
    cmp byte [edx + WCK_USED], 1
    jne .nx
    ; Secure check
    cmp byte [edx + WCK_SECURE], 1
    jne .dom_chk
    cmp byte [web_cur_tls], 1
    jne .nx
.dom_chk:
    ; Match domain suffix (case-insensitive)
    mov esi, web_host_buf
    push edi
    lea edi, [edx + WCK_DOMAIN]
    call web_domain_matches
    pop edi
    jnc .nx
    ; Match path prefix
    mov esi, web_path_buf
    push edi
    lea edi, [edx + WCK_PATH]
    call web_str_prefix_ci
    pop edi
    jnc .nx
    ; Emit header prefix or "; " separator
    test ebx, ebx
    jnz .sep
    mov esi, str_web_hdr_ck_pfx
    call web_append_bounded
    jmp .emit
.sep:
    mov esi, str_web_ck_sep
    call web_append_bounded
.emit:
    lea esi, [edx + WCK_NAME]
    call web_append_bounded
    cmp edi, ebp
    jae .done
    mov byte [edi], '='
    inc edi
    lea esi, [edx + WCK_VAL]
    call web_append_bounded
    inc ebx
.nx:
    inc ecx
    jmp .l
.done:
    test ebx, ebx
    jz .out
    cmp edi, ebp
    jae .out
    mov word [edi], 0x0A0D
    add edi, 2
    mov byte [edi], 0
.out:
    mov [web_ck_out_edi], edi
    popad
    mov edi, [web_ck_out_edi]
    ret

; CF=1 if host ESI equals or ends with ".<domain>" EDI
web_domain_matches:
    push eax
    push ebx
    push ecx
    push esi
    push edi
    call web_str_eq_ci
    jc .yes
    push esi
    call str_len
    mov ecx, eax                        ; ECX = host len
    pop esi
    push esi
    mov esi, edi
    call str_len
    mov ebx, eax                        ; EBX = domain len
    pop esi
    cmp ecx, ebx
    jbe .no
    sub ecx, ebx
    add esi, ecx
    cmp byte [esi - 1], '.'
    jne .no
    call web_str_eq_ci
    jc .yes
.no:
    pop edi
    pop esi
    pop ecx
    pop ebx
    pop eax
    clc
    ret
.yes:
    pop edi
    pop esi
    pop ecx
    pop ebx
    pop eax
    stc
    ret

; ----------------------------------------------------------------------------
; RFC 3986 Bounded URL Resolver (uses web_base_url or current URL)
; Input:  ESI = raw href/src, ECX = len
; Output: web_res_url (NUL-term; empty on non-navigable schemes)
;         web_nonnav_kind = 0 (navigable), 1=js, 2=mailto, 3=tel, 4=data
; ----------------------------------------------------------------------------
web_resolve_url:
    pushad
    mov edi, web_res_url
    mov byte [edi], 0
    mov byte [web_nonnav_kind], 0

    ; Trim leading whitespace
.ltrim:
    test ecx, ecx
    jz .done
    mov al, [esi]
    cmp al, ' '
    je .lta
    cmp al, 9
    je .lta
    cmp al, 10
    je .lta
    cmp al, 13
    jne .cap
.lta:
    inc esi
    dec ecx
    jmp .ltrim
.cap:
    cmp ecx, WEB_URL_MAX - 2
    jbe .ok
    mov ecx, WEB_URL_MAX - 2
.ok:
    test ecx, ecx
    jz .done

    ; Copy raw src into web_res_url, unescaping &amp; -> &
    push edi
.un:
    test ecx, ecx
    jz .un_d
    cmp ecx, 5
    jb .un_c
    cmp dword [esi], 0x706D6126         ; "&amp"
    jne .un_c
    cmp byte [esi + 4], ';'
    jne .un_c
    mov byte [edi], '&'
    inc edi
    add esi, 5
    sub ecx, 5
    jmp .un
.un_c:
    lodsb
    mov [edi], al
    inc edi
    dec ecx
    jmp .un
.un_d:
    pop ecx
.rtrim:
    cmp edi, web_res_url
    jbe .nul
    mov al, [edi - 1]
    cmp al, ' '
    je .rta
    cmp al, 9
    je .rta
    cmp al, 10
    je .rta
    cmp al, 13
    jne .nul
.rta:
    dec edi
    jmp .rtrim
.nul:
    mov byte [edi], 0
    cmp byte [web_res_url], 0
    je .done

    ; Preserve bare #fragment for intra-page jumps!
    cmp byte [web_res_url], '#'
    je .done

    ; Non-navigable schemes
    mov esi, web_res_url
    mov edi, str_web_sch_js
    call web_str_prefix_ci
    jnc .ck_mail
    mov byte [web_nonnav_kind], 1
    jmp .ret_empty
.ck_mail:
    mov edi, str_web_sch_mail
    call web_str_prefix_ci
    jnc .ck_tel
    mov byte [web_nonnav_kind], 2
    jmp .ret_empty
.ck_tel:
    mov edi, str_web_sch_tel
    call web_str_prefix_ci
    jnc .ck_data
    mov byte [web_nonnav_kind], 3
    jmp .ret_empty
.ck_data:
    mov edi, str_web_sch_data
    call web_str_prefix_ci
    jnc .ck_abs
    mov byte [web_nonnav_kind], 4
    jmp .ret_empty

.ck_abs:
    mov edi, str_web_http
    call web_str_prefix_ci
    jc .done
    mov edi, str_web_https
    call web_str_prefix_ci
    jc .done
    mov edi, str_web_file_pfx
    call web_str_prefix_ci
    jc .done
    mov edi, str_web_about_pfx
    call web_str_prefix_ci
    jc .done

    ; Save relative string into web_tmp_src
    mov esi, web_res_url
    mov edi, web_tmp_src
    mov ecx, WEB_URL_MAX
    call web_copy_bounded

    ; Protocol-relative //host/path
    cmp word [web_tmp_src], '//'
    jne .ck_root
    mov edi, web_res_url
    mov ebp, web_res_url + WEB_URL_MAX - 1
    mov esi, str_web_http
    cmp byte [web_cur_tls], 1
    jne .pr_s
    mov esi, str_web_https
.pr_s:
    call web_append_bounded
    mov esi, web_tmp_src + 2
    call web_append_bounded
    jmp .done

.ck_root:
    ; Root-relative /path
    cmp byte [web_tmp_src], '/'
    jne .ck_q
    mov edi, web_res_url
    mov ebp, web_res_url + WEB_URL_MAX - 1
    mov esi, str_web_http
    cmp byte [web_cur_tls], 1
    jne .rr_s
    mov esi, str_web_https
.rr_s:
    call web_append_bounded
    mov esi, web_host_buf
    call web_append_bounded
    mov esi, web_tmp_src
    call web_append_bounded
    jmp .done

.ck_q:
    ; Query-relative ?foo=bar
    cmp byte [web_tmp_src], '?'
    jne .ck_rel
    mov edi, web_res_url
    mov ebp, web_res_url + WEB_URL_MAX - 1
    mov esi, str_web_http
    cmp byte [web_cur_tls], 1
    jne .qr_s
    mov esi, str_web_https
.qr_s:
    call web_append_bounded
    mov esi, web_host_buf
    call web_append_bounded
    mov esi, web_path_buf
    cmp byte [esi], '/'
    je .qr_p
    mov byte [edi], '/'
    inc edi
    jmp .qr_a
.qr_p:
    cmp edi, ebp
    jae .done
    lodsb
    test al, al
    jz .qr_a
    cmp al, '?'
    je .qr_a
    cmp al, '#'
    je .qr_a
    mov [edi], al
    inc edi
    jmp .qr_p
.qr_a:
    mov esi, web_tmp_src
    call web_append_bounded
    jmp .done

.ck_rel:
    ; Relative path against base (web_base_url if set, else scheme://host + path)
    mov edi, web_res_url
    mov ebp, web_res_url + WEB_URL_MAX - 1
    mov esi, str_web_http
    cmp byte [web_cur_tls], 1
    jne .rl_s
    mov esi, str_web_https
.rl_s:
    call web_append_bounded
    mov esi, web_host_buf
    call web_append_bounded
    cmp edi, ebp
    jae .done
    mov byte [edi], '/'
    inc edi
    mov edx, edi                        ; path start floor
    mov esi, web_path_buf
    cmp byte [esi], '/'
    jne .rl_norm
    inc esi
    mov ebx, edi
.rl_dir:
    cmp edi, ebp
    jae .rl_end
    lodsb
    test al, al
    jz .rl_end
    cmp al, '?'
    je .rl_end
    cmp al, '#'
    je .rl_end
    mov [edi], al
    inc edi
    cmp al, '/'
    jne .rl_dir
    mov ebx, edi
    jmp .rl_dir
.rl_end:
    mov edi, ebx
.rl_norm:
    mov esi, web_tmp_src
.rl_lp:
    cmp word [esi], './'
    jne .rl_dd
    add esi, 2
    jmp .rl_lp
.rl_dd:
    cmp word [esi], '..'
    jne .rl_app
    cmp byte [esi + 2], '/'
    jne .rl_app
    add esi, 3
    cmp edi, edx
    jbe .rl_lp
    dec edi
.rl_bk:
    cmp edi, edx
    jbe .rl_lp
    cmp byte [edi - 1], '/'
    je .rl_lp
    dec edi
    jmp .rl_bk
.rl_app:
    call web_append_bounded
    jmp .done

.ret_empty:
    mov byte [web_res_url], 0
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Bulletproof Navigation Pipeline
; ----------------------------------------------------------------------------
web_navigate_keep_hist:
    pushad
    mov dword [web_redir_depth], 0
    mov byte [web_req_is_post], 0
    mov byte [web_skip_hist], 1
    call web_navigate_core
    popad
    ret

web_navigate_post:
    pushad
    mov dword [web_redir_depth], 0
    mov byte [web_skip_hist], 0
    mov byte [web_req_is_post], 1
    mov byte [web_force_reload], 1
    call web_navigate_core
    popad
    ret

web_navigate_str:
    pushad
    mov dword [web_redir_depth], 0
    mov byte [web_skip_hist], 0
    mov byte [web_req_is_post], 0
    call web_navigate_core
    popad
    ret

web_navigate_core:
    pushad
.nav_enter:
    ; Reset per-navigation state
    call js_clear_all_timers
    mov byte [web_js_alert_open], 0
    mov byte [web_cancelled], 0
    mov byte [web_is_download], 0
    mov byte [web_pending_anchor], 0
    mov byte [web_active_menu], WEB_MENU_NONE
    mov byte [web_addr_dd_open], 0
    mov dword [web_sel_dd_ctrl], -1
    mov dword [web_hover_idx], -1
    mov dword [web_focus_ctrl], -1
    mov byte [web_frag_buf], 0

    ; Trim leading whitespace
.ltrim:
    cmp byte [esi], ' '
    je .lta
    cmp byte [esi], 9
    jne .chk_empty
.lta:
    inc esi
    jmp .ltrim
.chk_empty:
    cmp byte [esi], 0
    jne .chk_frag_only
    popad
    ret

.chk_frag_only:
    ; Bare #fragment intra-page scroll (no network reload!)
    cmp byte [esi], '#'
    jne .save_prev_scroll
    inc esi
    call web_scroll_to_anchor
    popad
    ret

.save_prev_scroll:
    cmp byte [web_skip_hist], 1
    je .copy_raw
    call web_hist_save_scroll

.copy_raw:
    ; Check if smart search query (no "://", no "about:", no "file:", contains space)
    mov edi, str_web_http
    call web_str_prefix_ci
    jc .norm_copy
    mov edi, str_web_https
    call web_str_prefix_ci
    jc .norm_copy
    mov edi, str_web_about_pfx
    call web_str_prefix_ci
    jc .norm_copy
    mov edi, str_web_file_pfx
    call web_str_prefix_ci
    jc .norm_copy
    ; Does it contain "://" (e.g. ftp://)?
    push esi
.chk_sch:
    lodsb
    test al, al
    jz .no_sch
    cmp al, ':'
    jne .chk_sch
    cmp word [esi], '//'
    jne .chk_sch
    pop esi
    jmp .norm_copy
.no_sch:
    pop esi
    ; Contains space? -> FrogFind search!
    push esi
.chk_sp:
    lodsb
    test al, al
    jz .no_sp
    cmp al, ' '
    jne .chk_sp
    pop esi
    mov edi, web_url_buf
    mov ebp, web_url_buf + WEB_URL_MAX - 1
    push esi
    mov esi, str_web_search_pfx
    call web_append_bounded
    pop esi
    call web_urlencode_bounded
    mov byte [edi], 0
    jmp .url_ready
.no_sp:
    pop esi
    ; Bare domain like "example.com" -> prepend "http://"
    mov edi, web_url_buf
    mov ebp, web_url_buf + WEB_URL_MAX - 1
    push esi
    mov esi, str_web_http
    call web_append_bounded
    pop esi
    call web_append_bounded
    jmp .url_ready

.norm_copy:
    mov edi, web_url_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded

.url_ready:
    ; Split #fragment into web_frag_buf & trim trailing whitespace
    mov esi, web_url_buf
.sp_fr:
    lodsb
    test al, al
    jz .sp_done
    cmp al, '#'
    jne .sp_fr
    mov byte [esi - 1], 0
    mov edi, web_frag_buf
    mov ecx, 127
    call web_copy_bounded
.sp_done:
    mov esi, web_url_buf
    call str_len
    mov [web_url_len], eax
    mov [web_url_cursor], eax
    mov dword [web_url_hscroll], 0

    ; Clear redirect loop ring on fresh top-level navigation
    cmp dword [web_redir_depth], 0
    jne .chk_about
    mov edi, web_redir_seen
    xor eax, eax
    mov ecx, (WEB_MAX_REDIR * WEB_URL_MAX) / 4
    rep stosd

    ; 1. Record current URL in redir_seen[depth]
.chk_about:
    mov eax, [web_redir_depth]
    cmp eax, WEB_MAX_REDIR
    jae .err_redir_loop
    imul edi, eax, WEB_URL_MAX
    add edi, web_redir_seen
    mov esi, web_url_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded

    ; 2. about:* routes
    mov esi, web_url_buf
    mov edi, str_web_about_pfx
    call web_str_prefix_ci
    jnc .chk_js
    call web_dispatch_about
    popad
    ret

.chk_js:
    ; 2.5 javascript: URL execution (do NOT wipe current page!)
    mov esi, web_url_buf
    mov edi, str_web_sch_js
    call web_str_prefix_ci
    jnc .chk_file
    add esi, 11
    call js_eval_url
    popad
    ret

.chk_file:
    ; 3. file://<name>
    mov esi, web_url_buf
    mov edi, str_web_file_pfx
    call web_str_prefix_ci
    jnc .chk_scheme
    add esi, 7
    call web_open_local_file
    popad
    ret

.chk_scheme:
    ; 4. Validate http:// or https://
    mov byte [web_cur_tls], 0
    mov byte [web_last_proto], 2
    mov word [web_dst_port], 80
    mov esi, web_url_buf
    mov edi, str_web_https
    call web_str_prefix_ci
    jnc .ck_http
    mov byte [web_cur_tls], 1
    mov byte [web_last_proto], 3
    mov word [web_dst_port], 443
    add esi, 8
    jmp .parse_authority
.ck_http:
    mov edi, str_web_http
    call web_str_prefix_ci
    jnc .err_bad_proto
    add esi, 7

.parse_authority:
    ; If [Modern] bridge mode is enabled, route through headless Chromium / Reader bridge!
    cmp byte [web_modern_mode], 1
    jne .native_auth
    cmp byte [web_req_is_post], 1
    je .native_auth
    call web_modern_nav
    jc .mod_done
    ; If bridge failed/unreachable, fall back cleanly to Native engine
.native_auth:
    ; Strip optional user:pass@ prefix before host
    mov ebx, esi
.sk_at:
    lodsb
    test al, al
    jz .at_done
    cmp al, '/'
    je .at_done
    cmp al, '?'
    je .at_done
    cmp al, '@'
    jne .sk_at
    mov ebx, esi
.at_done:
    mov esi, ebx
    ; Extract host into web_host_buf
    mov edi, web_host_buf
    mov ecx, WEB_HOST_MAX - 2
.hc:
    lodsb
    test al, al
    jz .hcd
    cmp al, '/'
    je .hcd
    cmp al, ':'
    je .hcd
    cmp al, '?'
    je .hcd
    cmp al, ' '
    je .hcd
    test ecx, ecx
    jz .hc
    mov [edi], al
    inc edi
    dec ecx
    jmp .hc
.hcd:
    mov byte [edi], 0
    cmp byte [web_host_buf], 0
    je .err_bad_url
    dec esi
    ; Optional :port validation (1..65535)
    cmp byte [esi], ':'
    jne .parse_path
    inc esi
    xor eax, eax
    xor ecx, ecx
.pd:
    mov dl, [esi]
    test dl, dl
    jz .p_chk
    cmp dl, '/'
    je .p_chk
    cmp dl, '?'
    je .p_chk
    cmp dl, '0'
    jb .err_bad_port
    cmp dl, '9'
    ja .err_bad_port
    imul eax, 10
    sub dl, '0'
    movzx edx, dl
    add eax, edx
    inc ecx
    inc esi
    cmp eax, 65535
    ja .err_bad_port
    jmp .pd
.p_chk:
    test ecx, ecx
    jz .err_bad_port
    test eax, eax
    jz .err_bad_port
    mov [web_dst_port], ax

.parse_path:
    cmp byte [esi], '/'
    je .got_p
    cmp byte [esi], '?'
    je .got_qp
    mov word [web_path_buf], 0x002F
    jmp .chk_cache
.got_qp:
    mov edi, web_path_buf
    mov byte [edi], '/'
    inc edi
    mov ebp, web_path_buf + WEB_URL_MAX - 1
    call web_append_bounded
    jmp .chk_cache
.got_p:
    mov edi, web_path_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded

.chk_cache:
    ; 5. RAM Page Cache lookup (unless force_reload or POST)
    cmp byte [web_force_reload], 1
    je .chk_offline
    cmp byte [web_req_is_post], 1
    je .chk_offline
    mov esi, web_url_buf
    call web_cache_lookup
    jnc .chk_offline
    call web_restore_from_cache
    popad
    ret

.chk_offline:
    cmp byte [web_offline_mode], 1
    je .err_offline

    ; 6. Pre-flight network checks
    mov byte [web_loading], 1
    mov byte [web_from_cache], 0
    mov eax, 15
    mov esi, str_web_st_dns
    call web_progress_ui

    call net_has_link
    jnc .err_nolink
    cmp dword [net_my_ip], 0
    je .err_noip
    cmp byte [ssh_tcp_open], 1
    je .err_ssh_busy

    ; 7. DNS resolution
    mov esi, web_host_buf
    call net_parse_ipv4
    jc .got_ip
    mov esi, web_host_buf
    call net_dns_resolve
    jc .got_ip
    mov byte [web_loading], 0
    call web_err_dns
    popad
    ret
.got_ip:
    mov [web_dst_ip], eax
    mov [web_last_ip], eax
    mov ax, [web_dst_port]
    mov [web_last_port], ax

    ; Check Esc cancel
    call web_check_cancel
    cmp byte [web_cancelled], 1
    je .err_stopped

    ; 8. Build extra request headers (Accept, Cookie, Referer, Content-Type)
    mov edi, web_req_hdr_buf
    mov ebp, web_req_hdr_buf + 1000
    mov esi, str_web_hdr_accept
    call web_append_bounded
    call web_cookies_build_header
    cmp byte [web_req_is_post], 1
    jne .hdrs_done
    mov esi, str_web_hdr_form_ct
    call web_append_bounded
.hdrs_done:
    mov byte [edi], 0

    mov eax, 45
    mov esi, str_web_st_conn
    call web_progress_ui

    ; 9. Issue HTTP/HTTPS request via net.asm
    mov eax, [web_dst_ip]
    mov [http_req_ip], eax
    mov ax, [web_dst_port]
    mov [http_req_port], ax
    mov al, [web_cur_tls]
    mov [http_req_use_tls], al
    cmp byte [web_req_is_post], 1
    jne .req_get
    mov dword [http_req_method], str_http_m_post
    mov dword [http_req_body], web_form_body
    mov eax, [web_form_body_len]
    mov [http_req_body_len], eax
    jmp .req_go
.req_get:
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
.req_go:
    mov dword [http_req_host], web_host_buf
    mov dword [http_req_path], web_path_buf
    mov dword [http_req_hdrs], web_req_hdr_buf
    mov dword [http_req_timeout], 800
    mov dword [http_raw_dst], HTML_BUF_ADDR
    mov dword [http_body_dst], HTML_BODY_BUF
    call net_http_request
    jnc .err_fetch

    ; 10. Parse response headers (snapshot, Set-Cookie, Content-Type, Content-Encoding, Content-Disposition)
    mov eax, [http_status_code]
    mov [web_last_code], eax
    call web_parse_resp_headers
    call web_cookies_parse_headers

    ; 11. Follow 301/302/303/307/308 redirects (up to WEB_MAX_REDIR=8 with loop check!)
    mov eax, [http_status_code]
    cmp eax, 301
    je .try_redir
    cmp eax, 302
    je .try_redir
    cmp eax, 303
    je .try_redir
    cmp eax, 307
    je .try_redir
    cmp eax, 308
    je .try_redir
    jmp .dispatch_body

.try_redir:
    cmp dword [web_redir_depth], WEB_MAX_REDIR - 1
    jae .err_redir_loop
    call web_find_location_hdr
    jnc .dispatch_body
    call web_resolve_url
    cmp byte [web_res_url], 0
    je .dispatch_body
    ; Loop detection against web_redir_seen[0..depth]
    xor ecx, ecx
.rl_chk:
    cmp ecx, [web_redir_depth]
    ja .rl_ok
    imul edi, ecx, WEB_URL_MAX
    add edi, web_redir_seen
    mov esi, web_res_url
    call web_str_eq_ci
    jc .err_redir_loop
    inc ecx
    jmp .rl_chk
.rl_ok:
    call web_check_cancel
    cmp byte [web_cancelled], 1
    je .err_stopped
    inc dword [web_redir_depth]
    ; 307/308 preserve POST; 301/302/303 convert to GET
    mov eax, [http_status_code]
    cmp eax, 307
    je .rd_keep_m
    cmp eax, 308
    je .rd_keep_m
    mov byte [web_req_is_post], 0
.rd_keep_m:
    mov esi, web_res_url
    mov edi, web_redir_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded
    mov esi, web_redir_buf
    jmp .nav_enter

.dispatch_body:
    ; Reset view & parser state for new response
    mov dword [web_scroll_y], 0
    mov dword [web_hover_idx], -1
    mov dword [web_focus_ctrl], -1
    mov dword [web_sel_dd_ctrl], -1
    mov byte [web_edit_mode], 0
    mov byte [web_src_writable], 0
    mov byte [web_form_parsed], 0
    mov dword [web_form_cnt], 0
    mov dword [web_ctrl_cnt], 0
    mov dword [web_hid_cnt], 0
    mov dword [web_opt_cnt], 0
    mov byte [web_base_url], 0

    ; Check gzip / deflate encoding or gzip magic 0x1F 0x8B -> real decompression!
    mov esi, web_enc_buf
    mov edi, str_web_gzip
    call web_str_prefix_ci
    jc .do_gunzip
    mov edi, str_web_deflate
    call web_str_prefix_ci
    jc .do_inflate_zlib
    cmp dword [html_body_len], 2
    jb .chk_http_err
    mov eax, [html_body_ptr]
    cmp word [eax], 0x8B1F
    jne .chk_http_err

.do_gunzip:
    mov ecx, [html_body_len]
    cmp ecx, 1040000
    jbe .gz_sz_ok
    mov ecx, 1040000
.gz_sz_ok:
    mov esi, [html_body_ptr]
    mov edi, WEB_MODERN_IMG_RAW
    push ecx
    rep movsb
    pop ecx
    mov esi, WEB_MODERN_IMG_RAW
    mov edi, HTML_BODY_BUF
    mov edx, 1040000
    call img_gunzip
    jnc .err_gzip
    mov byte [HTML_BODY_BUF + eax], 0
    mov [html_body_len], eax
    mov dword [html_body_ptr], HTML_BODY_BUF
    jmp .chk_http_err

.do_inflate_zlib:
    mov ecx, [html_body_len]
    cmp ecx, 1040000
    jbe .df_sz_ok
    mov ecx, 1040000
.df_sz_ok:
    mov esi, [html_body_ptr]
    mov edi, WEB_MODERN_IMG_RAW
    push ecx
    rep movsb
    pop ecx
    mov esi, WEB_MODERN_IMG_RAW
    mov edi, HTML_BODY_BUF
    mov edx, 1040000
    call img_inflate_zlib
    jnc .err_gzip
    mov byte [HTML_BODY_BUF + eax], 0
    mov [html_body_len], eax
    mov dword [html_body_ptr], HTML_BODY_BUF
    jmp .chk_http_err

.chk_http_err:
    ; HTTP >= 400 with empty body -> friendly Win95 error page
    cmp dword [http_status_code], 400
    jb .chk_img_mime
    cmp dword [html_body_len], 16
    jae .chk_img_mime
    call web_err_http_code
    mov byte [web_loading], 0
    mov dword [web_load_pct], 100
    popad
    ret

.chk_img_mime:
    ; image/* or image magic -> Direct Image Viewer
    mov esi, web_mime_buf
    mov edi, str_web_img_pfx_m
    call web_str_prefix_ci
    jc .as_image
    cmp dword [html_body_len], 16
    jb .chk_txt_mime
    mov eax, [html_body_ptr]
    cmp dword [eax], "GIF8"
    je .as_image
    cmp word [eax], "BM"
    je .as_image
    cmp dword [eax], 0x474E5089
    je .as_image
    cmp word [eax], 0xD8FF
    je .as_image
    jmp .chk_txt_mime

.as_image:
    call img_cache_clear
    mov esi, web_url_buf
    call img_cache_alloc
    jnc .as_download
    mov esi, [html_body_ptr]
    mov ecx, [html_body_len]
    call img_decode_into_slot
    jnc .as_download
    mov dword [web_img_loaded_cnt], 1
    mov byte [web_view_mode], WEB_VIEW_IMAGE
    jmp .finalize_ok

.chk_txt_mime:
    mov esi, web_mime_buf
    mov edi, str_web_mime_txt
    call web_str_prefix_ci
    jc .as_text
    mov edi, str_web_mime_json
    call web_str_prefix_ci
    jc .as_text
    mov edi, str_web_mime_css
    call web_str_prefix_ci
    jc .as_text
    mov edi, str_web_mime_xml
    call web_str_prefix_ci
    jc .as_text
    mov edi, str_web_mime_js
    call web_str_prefix_ci
    jc .as_text
    ; Unknown non-HTML binary MIME?
    cmp byte [web_mime_buf], 0
    je .as_html
    mov edi, str_web_mime_html
    call web_str_prefix_ci
    jc .as_html
    mov edi, str_web_mime_xhtml
    call web_str_prefix_ci
    jc .as_html
    jmp .as_download

.as_text:
    mov byte [web_view_mode], WEB_VIEW_TEXT
    jmp .finalize_ok

.as_download:
    mov byte [web_view_mode], WEB_VIEW_HTML
    call web_build_download_page
    jmp .finalize_ok

.as_html:
    mov byte [web_view_mode], WEB_VIEW_HTML
    mov esi, http_status_str
    mov edi, web_saved_status
    mov ecx, 43
    call web_copy_bounded
    mov eax, 70
    mov esi, str_web_st_parse
    call web_progress_ui
    call web_extract_title
    call web_js_on_page_loaded
    call web_fetch_page_images
    mov esi, web_saved_status
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded

.finalize_ok:
    mov byte [web_loading], 0
    mov dword [web_load_pct], 100
    call web_cache_store
    mov esi, web_url_buf
    call web_visited_add
    call web_find_scan
    cmp byte [web_skip_hist], 1
    je .skip_h
    call web_hist_push
.skip_h:
    ; Queue #fragment anchor jump after next render pass populates web_anchors
    cmp byte [web_frag_buf], 0
    je .done_ok
    mov byte [web_pending_anchor], 1
.done_ok:
    popad
    ret
.mod_done:
    mov byte [web_loading], 0
    mov dword [web_load_pct], 100
    cmp byte [web_skip_hist], 1
    je .mod_done_ret
    call web_hist_push
.mod_done_ret:
    mov byte [gui_full_dirty], 1
    popad
    ret

; --- Error Page Dispatchers ---
.err_bad_proto:
    call web_err_simple_proto
    popad
    ret
.err_bad_url:
    mov esi, str_web_em_badurl
    call web_err_generic
    popad
    ret
.err_bad_port:
    mov esi, str_web_em_badport
    call web_err_generic
    popad
    ret
.err_redir_loop:
    mov byte [web_loading], 0
    mov esi, str_web_em_redir
    call web_err_generic
    popad
    ret
.err_offline:
    mov byte [web_loading], 0
    call web_err_offline
    popad
    ret
.err_nolink:
    mov byte [web_loading], 0
    mov esi, str_web_em_nolink
    call web_err_generic
    popad
    ret
.err_noip:
    mov byte [web_loading], 0
    mov esi, str_web_em_noip
    call web_err_generic
    popad
    ret
.err_ssh_busy:
    mov byte [web_loading], 0
    mov esi, str_web_em_ssh
    call web_err_generic
    popad
    ret
.err_stopped:
    mov byte [web_loading], 0
    mov dword [web_load_pct], 0
    mov esi, str_web_st_stopped
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
    popad
    ret
.err_fetch:
    mov byte [web_loading], 0
    call web_err_fetch
    popad
    ret
.err_gzip:
    mov byte [web_loading], 0
    mov esi, str_web_em_gzip
    call web_err_generic
    popad
    ret

; Dispatch built-in about:* routes (including interactive action routes)
web_dispatch_about:
    pushad
    mov esi, web_url_buf
    mov edi, str_web_home_url
    call web_str_eq_ci
    jc .go_home
    mov edi, str_web_hackos_url
    call web_str_eq_ci
    jc .go_home
    mov edi, str_web_bkm_url
    call web_str_eq_ci
    jc .go_bkm
    mov edi, str_web_hist_url
    call web_str_eq_ci
    jc .go_hist
    mov edi, str_web_files_url
    call web_str_eq_ci
    jc .go_files
    mov edi, str_web_cache_url
    call web_str_eq_ci
    jc .go_cache
    mov edi, str_web_info_url
    call web_str_eq_ci
    jc .go_info
    mov edi, str_web_jsdemo_url
    call web_str_eq_ci
    jc .go_jsdemo
    mov edi, str_web_console_url
    call web_str_eq_ci
    jc .go_console
    mov edi, str_web_help_url
    call web_str_eq_ci
    jc .go_help
    mov edi, str_web_about_url
    call web_str_eq_ci
    jc .go_help

    ; Action routes:
    mov edi, str_web_act_delbkm
    call web_str_prefix_ci
    jc .act_delbkm
    mov edi, str_web_act_addbkm
    call web_str_prefix_ci
    jc .act_addbkm
    mov edi, str_web_act_clrh
    call web_str_eq_ci
    jc .act_clrh
    mov edi, str_web_act_clrc
    call web_str_eq_ci
    jc .act_clrc
    mov edi, str_web_act_clrck
    call web_str_eq_ci
    jc .act_clrck
    mov edi, str_web_act_fdns
    call web_str_eq_ci
    jc .act_fdns
    mov edi, str_web_act_off0
    call web_str_eq_ci
    jc .act_off0
    mov edi, str_web_act_savedlg
    call web_str_eq_ci
    jc .act_savedlg

    ; Unknown about:* -> home
.go_home:
    call web_load_home
    popad
    ret
.go_bkm:
    call web_load_bookmarks
    jmp .hp
.go_hist:
    call web_load_history
    jmp .hp
.go_files:
    call web_load_files
    jmp .hp
.go_cache:
    call web_load_cache_page
    jmp .hp
.go_info:
    call web_load_info_page
    jmp .hp
.go_jsdemo:
    call web_load_jsdemo
    call web_js_on_page_loaded
    jmp .hp
.go_console:
    call web_load_console_page
    jmp .hp
.go_help:
    call web_load_help_page
.hp:
    cmp byte [web_skip_hist], 1
    je .done
    call web_hist_push
    jmp .done

.act_delbkm:
    add esi, 13                         ; skip "about:delbkm?"
    xor eax, eax
.db_l:
    mov bl, [esi]
    cmp bl, '0'
    jb .db_go
    cmp bl, '9'
    ja .db_go
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .db_l
.db_go:
    call web_delete_bookmark
    call web_load_bookmarks
    jmp .done

.act_addbkm:
    ; Parse "about:addbkm?url=<encoded>"
    add esi, 13
    mov edi, str_web_q_url
    call web_str_prefix_ci
    jnc .go_bkm
    add esi, 4
    mov edi, web_tmp_src
    mov ecx, WEB_URL_MAX - 1
    call web_urldecode_bounded
    mov esi, web_tmp_src
    xor edx, edx
    call web_add_bookmark_pair
    call web_load_bookmarks
    jmp .done

.act_clrh:
    mov dword [web_hist_cnt], 0
    mov dword [web_hist_idx], -1
    call web_load_history
    jmp .done
.act_clrc:
    call web_cache_clear
    call web_load_cache_page
    jmp .done
.act_clrck:
    call web_cookies_clear
    call web_load_cache_page
    jmp .done
.act_fdns:
    call net_dns_cache_flush
    call web_load_cache_page
    jmp .done
.act_off0:
    mov byte [web_offline_mode], 0
    call web_load_home
    jmp .done
.act_savedlg:
    call web_suggest_save_fn
    mov byte [web_save_dlg_open], 1
    mov dword [web_save_msg_ptr], 0
.done:
    popad
    ret

; Open local HackFS file (ESI = filename after "file://")
web_open_local_file:
    pushad
    mov byte [web_cur_tls], 0
    mov byte [web_last_proto], 1
    mov dword [web_last_ip], 0
    mov word [web_last_port], 0
    mov byte [web_from_cache], 0
    mov byte [web_edit_mode], 0
    mov byte [web_src_writable], 0
    mov dword [web_scroll_y], 0
    mov dword [web_hover_idx], -1
    mov dword [web_focus_ctrl], -1
    mov dword [web_sel_dd_ctrl], -1
    mov byte [web_form_parsed], 0
    mov dword [web_form_cnt], 0
    mov dword [web_ctrl_cnt], 0
    mov dword [web_hid_cnt], 0
    mov dword [web_opt_cnt], 0
    mov byte [web_base_url], 0
    mov byte [web_raw_hdrs_snap], 0

    cmp byte [fs_mounted], 1
    jne .nofs
    mov edi, HTML_BODY_BUF
    mov ecx, 250000
    call fs_read_file
    jnc .notfound
    mov [html_body_len], eax
    mov dword [html_body_ptr], HTML_BODY_BUF
    mov dword [web_last_code], 200
    mov edi, http_status_str
    push esi
    mov esi, str_web_st_hackfs
    mov ecx, 43
    call web_copy_bounded
    pop esi

    ; Check image magic
    cmp eax, 16
    jb .chk_txt
    cmp dword [HTML_BODY_BUF], "GIF8"
    je .lf_img
    cmp word [HTML_BODY_BUF], "BM"
    je .lf_img
    cmp dword [HTML_BODY_BUF], 0x474E5089
    je .lf_img
    cmp word [HTML_BODY_BUF], 0xD8FF
    je .lf_img
    jmp .chk_txt
.lf_img:
    call img_cache_clear
    mov esi, web_url_buf
    call img_cache_alloc
    jnc .lf_html
    mov esi, HTML_BODY_BUF
    mov ecx, [html_body_len]
    call img_decode_into_slot
    jnc .lf_html
    mov dword [web_img_loaded_cnt], 1
    mov byte [web_view_mode], WEB_VIEW_IMAGE
    jmp .done_ok
.chk_txt:
    ; If filename ends in .txt / .log / .cfg / .inc / .asm -> plaintext viewer
    mov ecx, esi
.ext_l:
    lodsb
    test al, al
    jz .ext_end
    cmp al, '.'
    jne .ext_l
    mov ecx, esi
    jmp .ext_l
.ext_end:
    mov esi, ecx
    mov edi, str_web_ext_htm
    call web_str_prefix_ci
    jc .lf_html
    mov byte [web_view_mode], WEB_VIEW_TEXT
    jmp .done_ok
.lf_html:
    mov byte [web_view_mode], WEB_VIEW_HTML
    call web_extract_title
    call web_js_on_page_loaded
    call web_fetch_page_images
.done_ok:
    cmp byte [web_skip_hist], 1
    je .done
    call web_hist_push
    jmp .done
.nofs:
    mov esi, str_web_em_nofs
    call web_err_generic
    jmp .done
.notfound:
    mov esi, str_web_em_nofile
    call web_err_generic
.done:
    popad
    ret

; Restore cached slot EDI into active browser state
web_restore_from_cache:
    pushad
    mov al, [edi + WC_TLS]
    mov [web_cur_tls], al
    mov byte [web_last_proto], 2
    cmp al, 1
    jne .rc_pr
    mov byte [web_last_proto], 3
.rc_pr:
    mov al, [edi + WC_VMODE]
    mov [web_view_mode], al
    mov eax, [edi + WC_CODE]
    mov [web_last_code], eax
    mov eax, [edi + WC_BLEN]
    mov [html_body_len], eax
    mov dword [html_body_ptr], HTML_BODY_BUF
    push edi
    lea esi, [edi + WC_STATUS]
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
    pop edi
    push edi
    lea esi, [edi + WC_MIME]
    mov edi, web_mime_buf
    mov ecx, 63
    call web_copy_bounded
    pop edi
    push edi
    lea esi, [edi + WC_TITLE]
    mov edi, web_page_title
    mov ecx, 43
    call web_copy_bounded
    pop edi
    push edi
    lea esi, [edi + WC_HDRS]
    mov edi, web_raw_hdrs_snap
    mov ecx, 323
    call web_copy_bounded
    pop edi
    lea esi, [edi + WC_BODY]
    mov edi, HTML_BODY_BUF
    mov ecx, [html_body_len]
    rep movsb
    mov byte [edi], 0

    mov byte [web_from_cache], 1
    mov byte [web_edit_mode], 0
    mov dword [web_scroll_y], 0
    mov dword [web_hover_idx], -1
    mov dword [web_focus_ctrl], -1
    mov dword [web_sel_dd_ctrl], -1
    mov byte [web_form_parsed], 0
    mov dword [web_form_cnt], 0
    mov dword [web_ctrl_cnt], 0
    mov dword [web_hid_cnt], 0
    mov dword [web_opt_cnt], 0
    mov esi, http_status_str
    mov edi, web_saved_status
    mov ecx, 43
    call web_copy_bounded
    call web_extract_title
    call web_js_on_page_loaded
    call web_fetch_page_images
    mov esi, web_saved_status
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
    call web_find_scan
    cmp byte [web_skip_hist], 1
    je .done
    call web_hist_push
.done:
    popad
    ret

; Parse response headers from HTML_BUF_ADDR
web_parse_resp_headers:
    pushad
    mov byte [web_mime_buf], 0
    mov byte [web_enc_buf], 0
    mov byte [web_disp_fn], 0
    ; Snapshot first 2047 B of headers
    mov esi, HTML_BUF_ADDR
    mov edi, web_raw_hdrs_snap
    mov ecx, 2047
.sn:
    test ecx, ecx
    jz .sn_d
    lodsb
    test al, al
    jz .sn_d
    cmp dword [esi - 1], 0x0A0D0A0D
    je .sn_d
    cmp word [esi - 1], 0x0A0A
    je .sn_d
    mov [edi], al
    inc edi
    dec ecx
    jmp .sn
.sn_d:
    mov byte [edi], 0

    ; Walk lines for Content-Type:, Content-Encoding:, Content-Disposition:
    mov esi, web_raw_hdrs_snap
.ln:
    cmp byte [esi], 0
    je .done
    mov edi, str_web_hdr_ct
    call web_str_prefix_ci
    jnc .ck_ce
    add esi, 13
    call web_skip_ows
    mov edi, web_mime_buf
    mov ecx, 62
.ct_cp:
    lodsb
    test al, al
    jz .ct_d
    cmp al, ';'
    je .ct_d
    cmp al, 13
    je .ct_d
    cmp al, 10
    je .ct_d
    cmp al, ' '
    je .ct_d
    test ecx, ecx
    jz .ct_cp
    mov [edi], al
    inc edi
    dec ecx
    jmp .ct_cp
.ct_d:
    mov byte [edi], 0
    jmp .next_ln

.ck_ce:
    mov edi, str_web_hdr_ce
    call web_str_prefix_ci
    jnc .ck_cd
    add esi, 17
    call web_skip_ows
    mov edi, web_enc_buf
    mov ecx, 30
.ce_cp:
    lodsb
    test al, al
    jz .ce_d
    cmp al, 13
    je .ce_d
    cmp al, 10
    je .ce_d
    cmp al, ' '
    je .ce_d
    test ecx, ecx
    jz .ce_cp
    mov [edi], al
    inc edi
    dec ecx
    jmp .ce_cp
.ce_d:
    mov byte [edi], 0
    jmp .next_ln

.ck_cd:
    mov edi, str_web_hdr_cd
    call web_str_prefix_ci
    jnc .next_ln
    add esi, 20
.cd_sc:
    lodsb
    test al, al
    jz .next_ln
    cmp al, 10
    je .ln
    dec esi
    mov edi, str_web_cd_fn
    call web_str_prefix_ci
    jnc .cd_adv
    add esi, 9
    cmp byte [esi], '"'
    jne .cd_cp
    inc esi
.cd_cp:
    mov edi, web_disp_fn
    mov ecx, 62
.cdc:
    lodsb
    test al, al
    jz .cd_d
    cmp al, '"'
    je .cd_d
    cmp al, ';'
    je .cd_d
    cmp al, 13
    je .cd_d
    cmp al, 10
    je .cd_d
    test ecx, ecx
    jz .cdc
    mov [edi], al
    inc edi
    dec ecx
    jmp .cdc
.cd_d:
    mov byte [edi], 0
    jmp .next_ln
.cd_adv:
    inc esi
    jmp .cd_sc

.next_ln:
    lodsb
    test al, al
    jz .done
    cmp al, 10
    jne .next_ln
    jmp .ln
.done:
    popad
    ret

web_skip_ows:
    cmp byte [esi], ' '
    je .a
    cmp byte [esi], 9
    je .a
    ret
.a:
    inc esi
    jmp web_skip_ows

; Strict start-of-line Location: header finder -> ESI=val, ECX=len, CF=1
web_find_location_hdr:
    push eax
    push edx
    push edi
    mov esi, HTML_BUF_ADDR
.ln:
    cmp byte [esi], 0
    je .nf
    cmp dword [esi], 0x0A0D0A0D
    je .nf
    cmp word [esi], 0x0A0A
    je .nf
    mov edi, str_web_hdr_loc
    call web_str_prefix_ci
    jc .got
.sk:
    lodsb
    test al, al
    jz .nf
    cmp al, 10
    jne .sk
    jmp .ln
.got:
    add esi, 9
    call web_skip_ows
    mov edx, esi
    xor ecx, ecx
.ml:
    mov al, [edx]
    test al, al
    jz .ok
    cmp al, 13
    je .ok
    cmp al, 10
    je .ok
    inc edx
    inc ecx
    cmp ecx, WEB_URL_MAX - 2
    jb .ml
.ok:
    test ecx, ecx
    jz .nf
    pop edi
    pop edx
    pop eax
    stc
    ret
.nf:
    pop edi
    pop edx
    pop eax
    clc
    ret

; ----------------------------------------------------------------------------
; URL Encode / Decode Helpers (strictly bounded)
; ----------------------------------------------------------------------------
web_urlencode_bounded:
    push eax
    push ecx
.l:
    cmp edi, ebp
    jae .d
    lodsb
    test al, al
    jz .d
    cmp al, ' '
    jne .chk
    mov byte [edi], '+'
    inc edi
    jmp .l
.chk:
    cmp al, '&'
    je .esc
    cmp al, '='
    je .esc
    cmp al, '?'
    je .esc
    cmp al, '%'
    je .esc
    cmp al, '#'
    je .esc
    cmp al, '/'
    je .esc
    cmp al, '+'
    je .esc
    cmp al, ':'
    je .esc
    mov [edi], al
    inc edi
    jmp .l
.esc:
    lea ecx, [edi + 3]
    cmp ecx, ebp
    ja .d
    mov byte [edi], '%'
    inc edi
    call fmt_hex8_raw
    add edi, 2
    jmp .l
.d:
    mov byte [edi], 0
    pop ecx
    pop eax
    ret

web_urldecode_bounded:
    push eax
    push ebx
    push ecx
.l:
    test ecx, ecx
    jz .d
    lodsb
    test al, al
    jz .d
    cmp al, '&'
    je .d
    cmp al, '+'
    jne .chk_p
    mov byte [edi], ' '
    inc edi
    dec ecx
    jmp .l
.chk_p:
    cmp al, '%'
    jne .st
    mov al, [esi]
    call web_hex_nib_al
    jnc .lit_p
    mov bl, al
    shl bl, 4
    mov al, [esi + 1]
    call web_hex_nib_al
    jnc .lit_p
    or al, bl
    add esi, 2
    jmp .st
.lit_p:
    mov al, '%'
.st:
    mov [edi], al
    inc edi
    dec ecx
    jmp .l
.d:
    mov byte [edi], 0
    pop ecx
    pop ebx
    pop eax
    ret

web_hex_nib_al:
    cmp al, '0'
    jb .bad
    cmp al, '9'
    jbe .dig
    cmp al, 'A'
    jb .bad
    cmp al, 'F'
    jbe .up
    cmp al, 'a'
    jb .bad
    cmp al, 'f'
    jbe .lo
.bad:
    clc
    ret
.dig: sub al, '0'
    stc
    ret
.up: sub al, 'A' - 10
    stc
    ret
.lo: sub al, 'a' - 10
    stc
    ret

; ----------------------------------------------------------------------------
; Rich Win95 Diagnostic Error Pages
; ----------------------------------------------------------------------------
web_err_generic:
    ; ESI = short error message string
    pushad
    push esi
    mov edi, HTML_BODY_BUF
    mov ebp, HTML_BODY_BUF + 250000
    mov esi, str_web_ep_hdr
    call web_append_bounded
    pop esi
    call web_append_bounded
    mov esi, str_web_ep_u
    call web_append_bounded
    mov esi, web_url_buf
    call web_append_bounded
    mov esi, str_web_ep_ftr
    call web_append_bounded
    mov esi, str_web_st_err
    call web_finish_about_keep_url
    popad
    ret

web_finish_about_keep_url:
    mov byte [edi], 0
    sub edi, HTML_BODY_BUF
    mov [html_body_len], edi
    mov dword [html_body_ptr], HTML_BODY_BUF
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
    mov byte [web_view_mode], WEB_VIEW_HTML
    call web_extract_title
    ret

web_err_simple_proto:
    pushad
    mov esi, str_web_em_proto
    call web_err_generic
    popad
    ret

web_err_offline:
    pushad
    mov edi, HTML_BODY_BUF
    mov ebp, HTML_BODY_BUF + 250000
    mov esi, str_web_ep_off
    call web_append_bounded
    mov esi, str_web_st_offline
    call web_finish_about_keep_url
    popad
    ret

web_err_dns:
    pushad
    mov edi, HTML_BODY_BUF
    mov ebp, HTML_BODY_BUF + 250000
    mov esi, str_web_dnse_1
    call web_append_bounded
    mov esi, web_host_buf
    call web_append_bounded
    mov esi, str_web_dnse_2
    call web_append_bounded
    mov eax, [net_dns_ip]
    call web_append_ip
    mov esi, str_web_dnse_3
    call web_append_bounded
    mov eax, [net_my_ip]
    call web_append_ip
    mov esi, str_web_dnse_4
    call web_append_bounded
    movzx eax, byte [dns_last_err]
    call web_append_dec
    mov esi, str_web_dnse_5
    call web_append_bounded
    movzx eax, byte [dns_last_rcode]
    call web_append_dec
    mov esi, str_web_dnse_6
    call web_append_bounded
    mov esi, web_host_buf
    call web_append_bounded
    mov esi, str_web_dnse_7
    call web_append_bounded
    mov esi, str_web_st_dnsfail
    call web_finish_about_keep_url
    popad
    ret

web_err_fetch:
    pushad
    mov edi, HTML_BODY_BUF
    mov ebp, HTML_BODY_BUF + 250000
    mov esi, str_web_ep_hdr
    call web_append_bounded
    mov esi, http_status_str
    cmp byte [esi], 0
    jne .msg_ok
    mov esi, str_web_em_conn
.msg_ok:
    call web_append_bounded
    mov esi, str_web_ep_u
    call web_append_bounded
    mov esi, web_url_buf
    call web_append_bounded
    ; If HTTPS failed, offer one-click Plain HTTP fallback!
    cmp byte [web_cur_tls], 1
    jne .no_http_fb
    mov esi, str_web_ep_tryhttp1
    call web_append_bounded
    mov esi, web_host_buf
    call web_append_bounded
    mov esi, web_path_buf
    call web_append_bounded
    mov esi, str_web_ep_tryhttp2
    call web_append_bounded
.no_http_fb:
    mov esi, str_web_ep_ftr
    call web_append_bounded
    mov esi, http_status_str
    call web_finish_about_keep_url
    popad
    ret

web_err_http_code:
    pushad
    mov edi, HTML_BODY_BUF
    mov ebp, HTML_BODY_BUF + 250000
    mov esi, str_web_ep_code1
    call web_append_bounded
    mov eax, [http_status_code]
    call web_append_dec
    mov esi, str_web_ep_code2
    call web_append_bounded
    mov esi, web_url_buf
    call web_append_bounded
    mov esi, str_web_ep_ftr
    call web_append_bounded
    mov esi, http_status_str
    call web_finish_about_keep_url
    popad
    ret

web_build_download_page:
    pushad
    mov byte [web_is_download], 1
    mov eax, [html_body_len]
    mov [web_dl_raw_len], eax
    mov edi, HTML_BODY_BUF + 160000
    mov ebp, HTML_BODY_BUF + 249000
    mov esi, str_web_dl_1
    call web_append_bounded
    mov esi, web_mime_buf
    call web_append_bounded
    mov esi, str_web_dl_2
    call web_append_bounded
    mov eax, [web_dl_raw_len]
    call web_append_dec
    mov esi, str_web_dl_3
    call web_append_bounded
    mov byte [edi], 0
    mov dword [html_body_ptr], HTML_BODY_BUF + 160000
    popad
    ret

; ----------------------------------------------------------------------------
; Inline Image Fetcher (fixed :port parsing + up to 3 redirects + progress!)
; ----------------------------------------------------------------------------
web_fetch_page_images:
    pushad
    call img_cache_clear
    mov dword [web_img_loaded_cnt], 0
    cmp byte [web_img_enabled], 1
    jne .done
    mov esi, [html_body_ptr]
    test esi, esi
    jz .done
.scan:
    cmp dword [web_img_loaded_cnt], IMG_MAX_SLOTS
    jae .done
    call web_check_cancel
    cmp byte [web_cancelled], 1
    je .done
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '<'
    jne .nx
    inc esi
    cmp byte [esi], '!'
    je .nx
    mov edi, str_wb_tg_img
    call web_tag_match_ci
    jnc .nx
    mov edi, str_wb_at_src
    call web_get_attr
    jnc .nx
    push esi
    mov esi, edx
    call web_resolve_url
    pop esi
    cmp byte [web_res_url], 0
    je .nx
    push esi
    mov esi, web_res_url
    call img_cache_find
    pop esi
    jc .nx
    push esi
    call web_load_single_image
    pop esi
.nx:
    inc esi
    jmp .scan
.done:
    popad
    ret

web_load_single_image:
    pushad
    ; Built-in native test assets
    mov esi, web_res_url
    mov edi, str_ast_gif
    call web_str_eq_ci
    jnc .ck_png
    mov esi, web_res_url
    call img_cache_alloc
    jnc .done
    mov esi, asset_logo_gif
    mov ecx, asset_logo_gif_len
    call img_decode_into_slot
    jnc .done
    inc dword [web_img_loaded_cnt]
    jmp .done
.ck_png:
    mov edi, str_ast_png
    call web_str_eq_ci
    jnc .ck_bmp
    mov esi, web_res_url
    call img_cache_alloc
    jnc .done
    mov esi, asset_badge_png
    mov ecx, asset_badge_png_len
    call img_decode_into_slot
    jnc .done
    inc dword [web_img_loaded_cnt]
    jmp .done
.ck_bmp:
    mov edi, str_ast_bmp
    call web_str_eq_ci
    jnc .ck_jpg
    mov esi, web_res_url
    call img_cache_alloc
    jnc .done
    mov esi, asset_chip_bmp
    mov ecx, asset_chip_bmp_len
    call img_decode_into_slot
    jnc .done
    inc dword [web_img_loaded_cnt]
    jmp .done
.ck_jpg:
    mov edi, str_ast_jpg
    call web_str_eq_ci
    jnc .ck_file
    mov esi, web_res_url
    call img_cache_alloc
    jnc .done
    mov esi, asset_photo_jpg
    mov ecx, asset_photo_jpg_len
    call img_decode_into_slot
    jnc .done
    inc dword [web_img_loaded_cnt]
    jmp .done
.ck_file:
    mov edi, str_web_file_pfx
    call web_str_prefix_ci
    jnc .ck_net
    add esi, 7
    mov edi, IMG_BODY_BUF
    mov ecx, 250000
    call fs_read_file
    jnc .done
    mov ecx, eax
    mov esi, web_res_url
    call img_cache_alloc
    jnc .done
    mov esi, IMG_BODY_BUF
    call img_decode_into_slot
    jnc .done
    inc dword [web_img_loaded_cnt]
    jmp .done

.ck_net:
    cmp byte [web_offline_mode], 1
    je .done
    mov dword [web_img_redir_cnt], 0
.img_hop:
    mov byte [web_img_use_tls], 0
    mov word [web_img_port], 80
    mov esi, web_res_url
    mov edi, str_web_https
    call web_str_prefix_ci
    jnc .cn_http
    mov byte [web_img_use_tls], 1
    mov word [web_img_port], 443
    add esi, 8
    jmp .cn_host
.cn_http:
    mov edi, str_web_http
    call web_str_prefix_ci
    jnc .done
    add esi, 7
.cn_host:
    mov edi, web_img_host_buf
    mov ecx, WEB_HOST_MAX - 2
.ih:
    lodsb
    test al, al
    jz .ihd
    cmp al, '/'
    je .ihd
    cmp al, ':'
    je .ihd
    cmp al, '?'
    je .ihd
    cmp al, '#'
    je .ihd
    cmp al, ' '
    je .ihd
    test ecx, ecx
    jz .ih
    mov [edi], al
    inc edi
    dec ecx
    jmp .ih
.ihd:
    mov byte [edi], 0
    dec esi
    ; Parse optional :port!
    cmp byte [esi], ':'
    jne .ih_path
    inc esi
    xor eax, eax
.ip_d:
    mov dl, [esi]
    cmp dl, '0'
    jb .ip_ok
    cmp dl, '9'
    ja .ip_ok
    imul eax, 10
    sub dl, '0'
    movzx edx, dl
    add eax, edx
    inc esi
    jmp .ip_d
.ip_ok:
    test eax, eax
    jz .ih_path
    cmp eax, 65535
    ja .done
    mov [web_img_port], ax
.ih_path:
    cmp byte [esi], '/'
    je .ip_go
    cmp byte [esi], '?'
    je .ip_qp
    mov word [web_img_path_buf], 0x002F
    jmp .ip_dns
.ip_qp:
    mov edi, web_img_path_buf
    mov byte [edi], '/'
    inc edi
    mov ebp, web_img_path_buf + WEB_URL_MAX - 1
    call web_append_bounded
    jmp .ip_dns
.ip_go:
    mov edi, web_img_path_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded
.ip_dns:
    mov esi, web_img_host_buf
    call net_parse_ipv4
    jc .ih_ip
    call net_dns_resolve
    jnc .done
.ih_ip:
    mov [http_req_ip], eax
    mov ax, [web_img_port]
    mov [http_req_port], ax
    mov al, [web_img_use_tls]
    mov [http_req_use_tls], al
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], web_img_host_buf
    mov dword [http_req_path], web_img_path_buf
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 450
    mov dword [http_raw_dst], IMG_RAW_BUF
    mov dword [http_body_dst], IMG_BODY_BUF
    call net_http_request
    jnc .done
    ; Follow up to 3 image redirects (301/302/303/307/308)
    mov eax, [http_status_code]
    cmp eax, 301
    je .img_try_redir
    cmp eax, 302
    je .img_try_redir
    cmp eax, 303
    je .img_try_redir
    cmp eax, 307
    je .img_try_redir
    cmp eax, 308
    je .img_try_redir
    cmp eax, 200
    jne .done
    mov esi, web_res_url
    call img_cache_alloc
    jnc .done
    mov esi, IMG_BODY_BUF
    mov ecx, [http_last_body_len]
    call img_decode_into_slot
    jnc .done
    inc dword [web_img_loaded_cnt]
    jmp .done

.img_try_redir:
    cmp dword [web_img_redir_cnt], 3
    jae .done
    inc dword [web_img_redir_cnt]
    ; Find Location: header in IMG_RAW_BUF
    mov esi, IMG_RAW_BUF
.il_ln:
    cmp byte [esi], 0
    je .done
    cmp dword [esi], 0x0A0D0A0D
    je .done
    cmp word [esi], 0x0A0A
    je .done
    mov edi, str_web_hdr_loc
    call web_str_prefix_ci
    jc .il_got
.il_sk:
    lodsb
    test al, al
    jz .done
    cmp al, 10
    jne .il_sk
    jmp .il_ln
.il_got:
    add esi, 9
    call web_skip_ows
    mov edx, esi
    xor ecx, ecx
.il_ml:
    mov al, [edx]
    test al, al
    jz .il_ok
    cmp al, 13
    je .il_ok
    cmp al, 10
    je .il_ok
    inc edx
    inc ecx
    cmp ecx, WEB_URL_MAX - 2
    jb .il_ml
.il_ok:
    test ecx, ecx
    jz .done
    call web_resolve_url
    cmp byte [web_res_url], 0
    je .done
    jmp .img_hop
.done:
    popad
    ret

; Scroll viewport to anchor name at ESI
web_scroll_to_anchor:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, [web_anc_cnt]
    jae .done
    imul edi, ecx, WEB_ANC_SZ
    add edi, web_anchors
    push edi
    add edi, 4
    call web_str_eq_ci
    pop edi
    jc .hit
    inc ecx
    jmp .l
.hit:
    mov eax, [edi + 0]
    mov [web_scroll_y], eax
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; web_net.asm State & Strings
; ----------------------------------------------------------------------------
web_ck_out_edi:     dd 0
web_img_redir_cnt:  dd 0
web_ck_tmp_sec:     db 0
web_ck_tmp_del:     db 0
web_ck_tmp_name:    times 48 db 0
web_ck_tmp_path:    times 48 db 0

str_web_sch_js:     db "javascript:", 0
str_web_sch_mail:   db "mailto:", 0
str_web_sch_tel:    db "tel:", 0
str_web_sch_data:   db "data:", 0
str_web_search_pfx: db "http://frogfind.com/?q=", 0
str_web_hdr_accept: db "Accept: text/html,text/plain,image/*,*/*;q=0.5", 13, 10, 0
str_web_hdr_form_ct: db "Content-Type: application/x-www-form-urlencoded", 13, 10, 0
str_web_hdr_ck_pfx: db "Cookie: ", 0
str_web_hdr_setck:  db "set-cookie:", 0
str_web_hdr_loc:    db "location:", 0
str_web_hdr_ct:     db "content-type:", 0
str_web_hdr_ce:     db "content-encoding:", 0
str_web_hdr_cd:     db "content-disposition:", 0
str_web_cd_fn:      db "filename=", 0
str_web_ck_dom:     db "domain=", 0
str_web_ck_path:    db "path=", 0
str_web_ck_maxage:  db "max-age=", 0
str_web_ck_sec:     db "secure", 0
str_web_ck_sep:     db "; ", 0
str_web_gzip:       db "gzip", 0
str_web_deflate:    db "deflate", 0
str_web_img_pfx_m:  db "image/", 0
str_web_mime_txt:   db "text/plain", 0
str_web_mime_json:  db "application/json", 0
str_web_mime_css:   db "text/css", 0
str_web_mime_xml:   db "text/xml", 0
str_web_mime_js:    db "text/javascript", 0
str_web_mime_xhtml: db "application/xhtml", 0
str_web_ext_htm:    db "htm", 0
str_web_act_delbkm: db "about:delbkm?", 0
str_web_act_addbkm: db "about:addbkm?", 0
str_web_act_clrh:   db "about:clearhist", 0
str_web_act_clrc:   db "about:clearcache", 0
str_web_act_clrck:  db "about:clearcookies", 0
str_web_act_fdns:   db "about:flushdns", 0
str_web_act_off0:   db "about:offline_off", 0
str_web_act_savedlg: db "about:savedlg", 0
str_web_q_url:      db "url=", 0

str_web_st_dns:     db "Looking up host...", 0
str_web_st_conn:    db "Connecting...", 0
str_web_st_parse:   db "Rendering page...", 0
str_web_st_hackfs:  db "HACKFS LOCAL", 0
str_web_st_stopped: db "Stopped by user", 0
str_web_st_err:     db "Navigation Error", 0
str_web_st_offline: db "OFFLINE MODE", 0
str_web_st_dnsfail: db "ERR: DNS lookup failed", 0

str_web_em_proto:   db "Unsupported URL scheme (only http, https, file, about are supported).", 0
str_web_em_badurl:  db "Malformed URL: missing hostname.", 0
str_web_em_badport: db "Invalid port number (must be 1..65535).", 0
str_web_em_redir:   db "Too many redirects or redirect loop detected.", 0
str_web_em_nolink:  db "No active network link (check Wi-Fi or Ethernet).", 0
str_web_em_noip:    db "No IP address assigned. Run dhcp in Terminal.", 0
str_web_em_ssh:     db "TCP socket busy (close active SSH session first).", 0
str_web_em_conn:    db "Connection failed or server did not respond.", 0
str_web_em_gzip:    db "Server sent gzip-compressed data (unsupported). Save raw file via File > Save.", 0
str_web_em_nofs:    db "HackFS is not formatted or mounted.", 0
str_web_em_nofile:  db "Local file not found on HackFS.", 0

str_web_ep_hdr:     db "<html><head><title>Page Error</title></head><body><h1>Cannot Display Page</h1><hr><p><b>Reason:</b> ", 0
str_web_ep_u:       db "</p><p><b>URL:</b> <code>", 0
str_web_ep_tryhttp1: db '</code></p><p><a href="http://', 0
str_web_ep_tryhttp2: db '">[Try Plain HTTP Instead]</a></p>', 0
str_web_ep_ftr:     db '</code></p><hr><p><a href="about:home">[Home]</a> &bull; <a href="about:bookmarks">[Favorites]</a> &bull; <a href="about:files">[Local Files]</a></p></body></html>', 0
str_web_ep_off:     db '<html><head><title>Offline</title></head><body><h1>Work Offline Mode</h1><hr><p>This page is not in the RAM cache.</p><p><a href="about:offline_off">[Go Online]</a> &bull; <a href="about:cache">[View Cache]</a></p></body></html>', 0
str_web_ep_code1:   db "<html><head><title>HTTP Error</title></head><body><h1>HTTP Error ", 0
str_web_ep_code2:   db "</h1><hr><p>The server returned an error response for <code>", 0
str_web_dl_1:       db "<html><head><title>Download File</title></head><body><h1>File Download</h1><hr><p>Content-Type: <b>", 0
str_web_dl_2:       db "</b><br>Size: <b>", 0
str_web_dl_3:       db ' bytes</b></p><p><a href="about:savedlg">[Save to HackFS...]</a></p></body></html>', 0

str_web_dnse_1:     db "<html><head><title>DNS Error</title></head><body><h1>DNS Lookup Failed</h1><hr><p>Host: <b>", 0
str_web_dnse_2:     db "</b><br>DNS Server: <code>", 0
str_web_dnse_3:     db "</code> | Client IP: <code>", 0
str_web_dnse_4:     db "</code><br>Error Code: <code>", 0
str_web_dnse_5:     db "</code> | RCODE: <code>", 0
str_web_dnse_6:     db '</code></p><p><a href="http://frogfind.com/?q=', 0
str_web_dnse_7:     db '">[Search FrogFind]</a> &bull; <a href="about:cache">[Inspect DNS Cache]</a></p></body></html>', 0

; ----------------------------------------------------------------------------
; [Modern] Bridge Client (Chromium HKWB v1 / Reader Fallback on port 8095)
; ----------------------------------------------------------------------------
web_modern_toggle:
    pushad
    cmp byte [web_modern_mode], 1
    je .turn_off
    call web_modern_ping
    jnc .no_srv
    mov byte [web_modern_mode], 1
    mov esi, str_wm_st_on
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
    mov byte [gui_full_dirty], 1
    popad
    ret
.no_srv:
    mov byte [web_modern_mode], 0
    mov esi, str_wm_st_nosrv
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
    mov byte [gui_full_dirty], 1
    popad
    ret
.turn_off:
    mov byte [web_modern_mode], 0
    mov byte [web_view_mode], WEB_VIEW_HTML
    mov esi, str_wm_st_off
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
    mov byte [gui_full_dirty], 1
    popad
    ret

; Resolve bridge server IP: barn_host -> smb_host -> QEMU 10.0.2.2 fallback
web_modern_resolve_ip:
    call hkav_resolve_host
    jc .ok
    cmp byte [nic_present], 1
    jne .fail
    mov eax, 0x0202000A                 ; 10.0.2.2 (QEMU host loopback)
    stc
    ret
.ok:
    stc
    ret
.fail:
    clc
    ret

; GET /web/ping -> sets web_modern_engine (1=playwright, 2=reader), CF=1 if reachable
web_modern_ping:
    pushad
    call web_modern_resolve_ip
    jnc .fail
    mov [http_req_ip], eax
    mov ax, [barn_port]
    mov [http_req_port], ax
    mov byte [http_req_use_tls], 0
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], str_wm_host_hdr
    mov dword [http_req_path], str_wm_p_ping
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 200
    mov dword [http_raw_dst], WEB_CSS_EXT_BUF
    mov dword [http_body_dst], WEB_CSS_EXT_BUF + 65536
    mov dword [http_max_len], 4096
    call net_http_request
    jnc .fail
    mov esi, str_wm_eng_pw
    mov edi, WEB_CSS_EXT_BUF + 65536
    mov ecx, [http_last_body_len]
    call hkav_find_substr
    jc .is_pw
    mov byte [web_modern_engine], 2
    popad
    stc
    ret
.is_pw:
    mov byte [web_modern_engine], 1
    popad
    stc
    ret
.fail:
    mov byte [web_modern_engine], 0
    popad
    clc
    ret

; Fetch /web/nav|click|scroll|key|back|fwd|reload path (EDI=path) -> HKWB or Reader
web_modern_fetch:
    pushad
    call web_modern_resolve_ip
    jnc .fail
    mov [http_req_ip], eax
    mov ax, [barn_port]
    mov [http_req_port], ax
    mov byte [http_req_use_tls], 0
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], str_wm_host_hdr
    mov [http_req_path], edi
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 1200
    cmp byte [web_modern_engine], 1
    jne .reader_mode
    mov dword [http_raw_dst], HTML_BUF_ADDR
    mov dword [http_body_dst], WEB_MODERN_IMG_RAW
    mov dword [http_max_len], 1040000
    call net_http_request
    jnc .fail
    ; Parse HKWB v1 header: <4s "HKWB", u16 code, u16 w, u16 h, u16 tlen, u16 ulen, u32 jlen, u32 sy, u32 doch>
    mov esi, WEB_MODERN_IMG_RAW
    cmp dword [http_last_body_len], 26
    jb .fail
    cmp dword [esi], "HKWB"
    jne .fail
    movzx eax, word [esi + 4]
    mov [web_last_code], eax
    movzx eax, word [esi + 6]
    mov [web_mod_w], eax
    movzx eax, word [esi + 8]
    mov [web_mod_h], eax
    movzx ebx, word [esi + 10]          ; title_len
    movzx ecx, word [esi + 12]          ; url_len
    mov edx, [esi + 14]                 ; jpg_len
    mov eax, [esi + 18]
    mov [web_mod_scroll_y], eax
    mov [web_scroll_y], eax
    mov eax, [esi + 22]
    mov [web_mod_doc_h], eax
    mov [web_content_h], eax
    ; Copy title & url
    push ecx
    push edx
    lea esi, [WEB_MODERN_IMG_RAW + 26]
    mov edi, web_page_title
    mov eax, ebx
    cmp eax, 62
    jbe .tl_ok
    mov eax, 62
.tl_ok:
    mov ecx, eax
    rep movsb
    mov byte [edi], 0
    pop edx
    pop ecx
    push edx
    lea esi, [WEB_MODERN_IMG_RAW + 26 + ebx]
    mov edi, web_url_buf
    mov eax, ecx
    cmp eax, WEB_URL_MAX - 2
    jbe .ul_ok
    mov eax, WEB_URL_MAX - 2
.ul_ok:
    push eax
    mov ecx, eax
    rep movsb
    mov byte [edi], 0
    pop eax
    mov [web_url_len], eax
    mov [web_url_cursor], eax
    pop edx
    ; Decode JPEG into WEB_MODERN_FRAME at full viewport resolution!
    lea esi, [WEB_MODERN_IMG_RAW + 26 + ebx + ecx]
    mov ecx, edx
    mov edi, WEB_MODERN_FRAME
    mov eax, [web_mod_w]
    mov ebx, [web_mod_h]
    call img_decode_jpeg_to_buf
    jnc .fail
    mov [web_mod_w], eax
    mov [web_mod_h], ebx
    mov byte [web_view_mode], WEB_VIEW_MODERN
    mov esi, str_wm_st_live
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret

.reader_mode:
    mov dword [http_raw_dst], HTML_BUF_ADDR
    mov dword [http_body_dst], HTML_BODY_BUF
    mov dword [http_max_len], 1040000
    call net_http_request
    jnc .fail
    mov eax, [http_last_body_len]
    mov [html_body_len], eax
    mov byte [HTML_BODY_BUF + eax], 0
    mov dword [html_body_ptr], HTML_BODY_BUF
    mov byte [web_view_mode], WEB_VIEW_HTML
    call web_extract_title
    call web_fetch_page_images
    mov esi, str_wm_st_rdr
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

web_modern_nav:
    pushad
    mov edi, web_mod_path
    mov esi, str_wm_p_nav
    cmp byte [web_modern_engine], 1
    je .go_p
    mov esi, str_wm_p_rdr
.go_p:
    call copy_z_adv
    mov esi, web_url_buf
    call hkav_url_encode
    mov esi, str_wm_q_w
    call copy_z_adv
    mov eax, [web_vp_w]
    sub eax, WB_SB_W + 4
    cmp eax, 320
    jge .w_ok
    mov eax, 640
.w_ok:
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov esi, str_wm_q_h
    call copy_z_adv
    mov eax, [web_vp_h]
    sub eax, 4
    cmp eax, 200
    jge .h_ok
    mov eax, 360
.h_ok:
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov byte [edi], 0
    mov edi, web_mod_path
    call web_modern_fetch
    jnc .fail
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

web_modern_click:
    ; EAX = vp_rel_x, EBX = vp_rel_y
    pushad
    cmp byte [web_modern_engine], 1
    jne .done
    test eax, eax
    jns .x_pos
    xor eax, eax
.x_pos:
    test ebx, ebx
    jns .y_pos
    xor ebx, ebx
.y_pos:
    push eax
    mov edi, web_mod_path
    mov esi, str_wm_p_clk
    call copy_z_adv
    pop eax
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov esi, str_wm_q_y
    call copy_z_adv
    mov eax, ebx
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov esi, str_wm_q_w
    call copy_z_adv
    mov eax, [web_mod_w]
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov esi, str_wm_q_h
    call copy_z_adv
    mov eax, [web_mod_h]
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov byte [edi], 0
    mov edi, web_mod_path
    call web_modern_fetch
.done:
    popad
    ret

web_modern_scroll:
    ; EAX = signed wheel delta
    pushad
    cmp byte [web_modern_engine], 1
    jne .done
    imul eax, 120
    push eax
    mov edi, web_mod_path
    mov esi, str_wm_p_scr
    call copy_z_adv
    pop eax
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
    mov byte [edi], 0
    mov edi, web_mod_path
    call web_modern_fetch
.done:
    popad
    ret

; web_modern_key: AL = HackOS ASCII/special key -> /web/key?k= or ?text=
web_modern_key:
    pushad
    cmp byte [web_modern_engine], 1
    jne .done
    mov edi, web_mod_path
    cmp al, 10
    jne .k_bs
    mov esi, str_wm_pk_ent
    jmp .k_copy
.k_bs:
    cmp al, 8
    jne .k_tab
    mov esi, str_wm_pk_bs
    jmp .k_copy
.k_tab:
    cmp al, 9
    jne .k_esc
    mov esi, str_wm_pk_tab
    jmp .k_copy
.k_esc:
    cmp al, 27
    jne .k_ch
    mov esi, str_wm_pk_esc
    jmp .k_copy
.k_ch:
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    mov [web_mod_kch], al
    mov byte [web_mod_kch + 1], 0
    mov esi, str_wm_p_txt
    call copy_z_adv
    mov esi, web_mod_kch
    call hkav_url_encode
    mov byte [edi], 0
    jmp .k_go
.k_copy:
    call copy_z_adv
    mov byte [edi], 0
.k_go:
    mov edi, web_mod_path
    call web_modern_fetch
.done:
    popad
    ret

; web_modern_hist: AL = 0 (back), 1 (fwd), 2 (reload)
web_modern_hist:
    pushad
    cmp byte [web_modern_engine], 1
    jne .fail
    mov edi, str_wm_p_back
    cmp al, 0
    je .go
    mov edi, str_wm_p_fwd
    cmp al, 1
    je .go
    mov edi, str_wm_p_rel
.go:
    call web_modern_fetch
    jnc .fail
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

web_modern_mode:    db 0
web_modern_engine:  db 0
web_mod_kch:        db 0, 0
web_mod_w:          dd 0
web_mod_h:          dd 0
web_mod_scroll_y:   dd 0
web_mod_doc_h:      dd 0
web_mod_path:       times 600 db 0
str_wm_host_hdr:    db "hackos-bridge", 0
str_wm_p_ping:      db "/web/ping", 0
str_wm_p_nav:       db "/web/nav?url=", 0
str_wm_p_rdr:       db "/web/reader?url=", 0
str_wm_p_clk:       db "/web/click?x=", 0
str_wm_p_scr:       db "/web/scroll?dy=", 0
str_wm_p_txt:       db "/web/key?text=", 0
str_wm_pk_ent:      db "/web/key?k=Enter", 0
str_wm_pk_bs:       db "/web/key?k=Backspace", 0
str_wm_pk_tab:      db "/web/key?k=Tab", 0
str_wm_pk_esc:      db "/web/key?k=Escape", 0
str_wm_p_back:      db "/web/back", 0
str_wm_p_fwd:       db "/web/fwd", 0
str_wm_p_rel:       db "/web/reload", 0
str_wm_q_y:         db "&y=", 0
str_wm_q_w:         db "&w=", 0
str_wm_q_h:         db "&h=", 0
str_wm_eng_pw:      db "engine=playwright", 0
str_wm_st_on:       db "MODERN ENGINE ON", 0
str_wm_st_off:      db "NATIVE ENGINE", 0
str_wm_st_live:     db "MODERN [CHROMIUM]", 0
str_wm_st_rdr:      db "MODERN [READER]", 0
str_wm_st_nosrv:    db "ERR: No bridge (set barn host)", 0
