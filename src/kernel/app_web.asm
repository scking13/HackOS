; ============================================================================
; HackOS Kernel - Rich "Crunchy" Cyber Web Browser v0.10
; ============================================================================
; Features:
;   - Native TLS 1.3 HTTPS + HTTP/1.1 chunked + file:// + about:*
;   - Inline pure-assembly image decoders: GIF87a/89a, BMP, PNG, Baseline JPEG
;   - Dillo-inspired two-pass cell-bounded <table> layout + mini CSS parser
;   - Arachne-inspired forms: GET + POST, hidden, password, checkbox, <button>
;   - RFC 3986 512-byte URL resolver, margin collapsing, live hover URL preview
; ============================================================================

WEB_EDIT_MAX        equ 65536
WEB_MAX_LINKS       equ 128
WEB_LINK_SZ         equ 24              ; x1, y1, x2, y2, href_ptr, href_len
WEB_HIST_MAX        equ 16
WEB_HIST_SZ         equ 256
WEB_URL_MAX         equ 512
WEB_HOST_MAX        equ 128
WEB_COL_STACK_MAX   equ 6
WEB_MAX_HIDDEN      equ 4
CSS_MAX_RULES       equ 32
CSS_RULE_SZ         equ 40              ; kind(1), flags(1), pad(2), fg(4), bg(4), name(28)

web_init:
    pushad
    mov byte [web_edit_mode], 0
    mov byte [web_url_focus], 1
    mov byte [web_cur_tls], 0
    mov byte [web_img_enabled], 1
    mov dword [web_img_loaded_cnt], 0
    mov dword [web_scroll_y], 0
    mov dword [web_content_h], 0
    mov dword [web_redir_depth], 0
    mov dword [web_hist_cnt], 0
    mov dword [web_hist_idx], -1
    mov dword [web_link_cnt], 0
    mov dword [web_hover_idx], -1
    mov byte [web_form_present], 0
    mov byte [web_form_focus], 0
    mov byte [web_form_method], 0
    mov byte [web_form_is_pwd], 0
    mov byte [web_fchk_present], 0
    mov byte [web_fchk_val], 0
    mov byte [web_fchk_name], 0
    mov dword [web_form_val_len], 0
    mov byte [web_form_val], 0
    mov dword [web_hidden_cnt], 0
    mov dword [css_rule_cnt], 0
    call img_cache_clear
    call web_load_home
    popad
    ret

web_hist_push:
    pushad
    mov eax, [web_hist_idx]
    inc eax
    cmp eax, WEB_HIST_MAX
    jb .ok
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
    mov esi, web_url_buf
    mov ecx, WEB_HIST_SZ - 1
.cp:
    lodsb
    test al, al
    jz .d
    mov [edi], al
    inc edi
    dec ecx
    jnz .cp
.d:
    mov byte [edi], 0
    popad
    ret

web_load_home:
    pushad
    mov esi, str_web_home_url
    mov edi, web_url_buf
    call copy_z_adv
    mov byte [edi], 0
    mov esi, web_url_buf
    call str_len
    mov [web_url_len], eax
    mov byte [web_cur_tls], 0
    mov esi, html_home_doc
    mov edi, HTML_BODY_BUF
    call copy_z_adv
    mov byte [edi], 0
    mov dword [html_body_ptr], HTML_BODY_BUF
    sub edi, HTML_BODY_BUF
    mov [html_body_len], edi
    mov esi, str_web_local
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    mov dword [web_scroll_y], 0
    call web_extract_title
    call web_parse_css_blocks
    call web_fetch_page_images
    call web_hist_push
    popad
    ret

web_load_bookmarks:
    pushad
    mov esi, str_web_bkm_url
    mov edi, web_url_buf
    call copy_z_adv
    mov byte [edi], 0
    mov esi, web_url_buf
    call str_len
    mov [web_url_len], eax
    mov byte [web_cur_tls], 0

    mov edi, HTML_BODY_BUF
    mov esi, str_bkm_hdr_html
    call copy_z_adv

    mov esi, str_fn_bookmarks
    mov edi, web_bkm_raw
    mov ecx, 4095
    call fs_read_file
    jnc .use_default
    test eax, eax
    jz .use_default
    mov esi, web_bkm_raw
    jmp .parse_lines
.use_default:
    mov esi, str_bkm_default

.parse_lines:
    mov edi, HTML_BODY_BUF
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
.bl:
    mov al, [esi]
    test al, al
    jz .bl_done
    cmp al, 13
    je .bl_sk
    cmp al, 10
    je .bl_sk
    push esi
    mov esi, str_bkm_li_open
    call copy_z_adv
    pop esi
    push esi
.u1:
    lodsb
    test al, al
    jz .u1_d
    cmp al, 13
    je .u1_d
    cmp al, 10
    je .u1_d
    cmp al, '|'
    je .u1_d
    mov [edi], al
    inc edi
    jmp .u1
.u1_d:
    pop esi
    mov byte [edi], '"'
    mov byte [edi + 1], '>'
    add edi, 2
.u2:
    lodsb
    test al, al
    jz .u2_d
    cmp al, 13
    je .u2_d
    cmp al, 10
    je .u2_d
    cmp al, '|'
    je .u2_lbl
    mov [edi], al
    inc edi
    jmp .u2
.u2_lbl:
    mov byte [edi], ' '
    mov byte [edi + 1], '-'
    mov byte [edi + 2], ' '
    add edi, 3
.u2_l2:
    lodsb
    test al, al
    jz .u2_d
    cmp al, 13
    je .u2_d
    cmp al, 10
    je .u2_d
    mov [edi], al
    inc edi
    jmp .u2_l2
.u2_d:
    push esi
    mov esi, str_bkm_li_close
    call copy_z_adv
    pop esi
    jmp .bl
.bl_sk:
    inc esi
    jmp .bl

.bl_done:
    mov esi, str_bkm_ftr_html
    call copy_z_adv
    mov byte [edi], 0
    mov dword [html_body_ptr], HTML_BODY_BUF
    sub edi, HTML_BODY_BUF
    mov [html_body_len], edi
    mov esi, str_web_bkm_st
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    mov dword [web_scroll_y], 0
    call web_extract_title
    call img_cache_clear
    mov dword [web_img_loaded_cnt], 0
    popad
    ret

web_add_bookmark:
    pushad
    cmp byte [web_url_buf], 0
    je .done
    cmp byte [fs_mounted], 1
    jne .not_mnt
    mov byte [web_bkm_raw], 0
    mov esi, str_fn_bookmarks
    mov edi, web_bkm_raw
    mov ecx, 3800
    call fs_read_file
    mov edi, web_bkm_raw
    jc .have_old
    mov esi, str_bkm_default
    call copy_z_adv
    jmp .append
.have_old:
    add edi, eax
.append:
    cmp edi, web_bkm_raw
    je .wr_url
    cmp byte [edi - 1], 10
    je .wr_url
    mov byte [edi], 10
    inc edi
.wr_url:
    mov esi, web_url_buf
    call copy_z_adv
    mov byte [edi], 10
    inc edi
    mov byte [edi], 0
    mov ecx, edi
    sub ecx, web_bkm_raw
    mov esi, str_fn_bookmarks
    mov edx, web_bkm_raw
    mov bl, 1
    call fs_write_file
    mov esi, str_bkm_saved
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    jmp .done
.not_mnt:
    mov esi, str_bkm_nofs
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; RFC 3986 URL Resolver (512-byte buffers) & Navigation
; ----------------------------------------------------------------------------
; Resolves src (ESI, len ECX) relative to current page -> web_res_url (NUL-term)
; Returns empty string (byte [web_res_url] == 0) for javascript:, mailto:, tel:, data:, #
web_resolve_url:
    pushad
    mov edi, web_res_url
    mov byte [edi], 0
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
    jne .len_cap
.lta:
    inc esi
    dec ecx
    jmp .ltrim
.len_cap:
    cmp ecx, WEB_URL_MAX - 2
    jbe .len_ok
    mov ecx, WEB_URL_MAX - 2
.len_ok:
    test ecx, ecx
    jz .done
    ; Ignore bare #fragment links
    cmp byte [esi], '#'
    je .done

    ; Copy raw src into web_res_url, unescaping &amp; -> & and stopping at '#'
    push edi
.un:
    test ecx, ecx
    jz .un_d
    cmp byte [esi], '#'
    je .un_d
    cmp ecx, 5
    jb .un_ch
    cmp dword [esi], 0x706D6126         ; "&amp"
    jne .un_ch
    cmp byte [esi + 4], ';'
    jne .un_ch
    mov byte [edi], '&'
    inc edi
    add esi, 5
    sub ecx, 5
    jmp .un
.un_ch:
    mov al, [esi]
    mov [edi], al
    inc esi
    inc edi
    dec ecx
    jmp .un
.un_d:
    ; Trim trailing whitespace
.rtrim:
    cmp edi, web_res_url
    jbe .un_nul
    mov al, [edi - 1]
    cmp al, ' '
    je .rta
    cmp al, 9
    je .rta
    cmp al, 10
    je .rta
    cmp al, 13
    jne .un_nul
.rta:
    dec edi
    jmp .rtrim
.un_nul:
    mov byte [edi], 0
    pop edi
    cmp byte [edi], 0
    je .done

    ; Ignore non-navigable schemes: javascript:, mailto:, tel:, data:
    mov esi, web_res_url
    mov edi, str_sch_js
    call str_prefix_ci
    jc .ret_empty
    mov edi, str_sch_mailto
    call str_prefix_ci
    jc .ret_empty
    mov edi, str_sch_tel
    call str_prefix_ci
    jc .ret_empty
    mov edi, str_sch_data
    call str_prefix_ci
    jc .ret_empty

    ; Already absolute (http://, https://, file://, about:)
    mov edi, str_web_http
    call str_prefix_ci
    jc .done
    mov edi, str_web_https
    call str_prefix_ci
    jc .done
    mov edi, str_web_file_pfx
    call str_prefix_ci
    jc .done
    mov edi, str_web_about_pfx
    call str_prefix_ci
    jc .done

    ; Save raw relative string into web_tmp_src
    mov esi, web_res_url
    mov edi, web_tmp_src
    call copy_z_adv
    mov byte [edi], 0

    ; Protocol-relative "//host/path"
    cmp word [web_tmp_src], '//'
    jne .chk_rootrel
    mov edi, web_res_url
    mov esi, str_web_http
    cmp byte [web_cur_tls], 1
    jne .pr_s
    mov esi, str_web_https
.pr_s:
    call copy_z_adv
    mov esi, web_tmp_src + 2
    call copy_z_adv
    mov byte [edi], 0
    jmp .done

.chk_rootrel:
    ; Root-relative "/path"
    cmp byte [web_tmp_src], '/'
    jne .chk_queryrel
    mov edi, web_res_url
    mov esi, str_web_http
    cmp byte [web_cur_tls], 1
    jne .rr_s
    mov esi, str_web_https
.rr_s:
    call copy_z_adv
    mov esi, web_host_buf
    call copy_z_adv
    mov esi, web_tmp_src
    call copy_z_adv
    mov byte [edi], 0
    jmp .done

.chk_queryrel:
    ; Query-relative "?q=..." -> scheme://host + current_path_no_query + ?q=...
    cmp byte [web_tmp_src], '?'
    jne .chk_rel
    mov edi, web_res_url
    mov esi, str_web_http
    cmp byte [web_cur_tls], 1
    jne .qr_s
    mov esi, str_web_https
.qr_s:
    call copy_z_adv
    mov esi, web_host_buf
    call copy_z_adv
    mov esi, web_path_buf
    cmp byte [esi], '/'
    je .qr_pc
    mov byte [edi], '/'
    inc edi
    jmp .qr_q
.qr_pc:
    lodsb
    test al, al
    jz .qr_q
    cmp al, '?'
    je .qr_q
    cmp al, '#'
    je .qr_q
    mov [edi], al
    inc edi
    jmp .qr_pc
.qr_q:
    mov esi, web_tmp_src
    call copy_z_adv
    mov byte [edi], 0
    jmp .done

.chk_rel:
    ; Directory-relative path (handles ./ and ../ against current URL directory)
    mov edi, web_res_url
    mov esi, str_web_http
    cmp byte [web_cur_tls], 1
    jne .rl_s
    mov esi, str_web_https
.rl_s:
    call copy_z_adv
    mov esi, web_host_buf
    call copy_z_adv
    mov byte [edi], '/'
    inc edi
    ; Remember start of path portion in web_res_url
    mov ebp, edi
    ; Copy current web_path_buf directory up to last '/' (before '?' or '#')
    mov esi, web_path_buf
    cmp byte [esi], '/'
    jne .rl_app
    inc esi
    mov ebx, edi                        ; last slash position + 1
.rl_dir:
    lodsb
    test al, al
    jz .rl_dir_end
    cmp al, '?'
    je .rl_dir_end
    cmp al, '#'
    je .rl_dir_end
    mov [edi], al
    inc edi
    cmp al, '/'
    jne .rl_dir
    mov ebx, edi
    jmp .rl_dir
.rl_dir_end:
    mov edi, ebx
.rl_app:
    mov esi, web_tmp_src
.rl_norm:
    ; Skip leading "./"
    cmp word [esi], './'
    jne .rl_dotdot
    add esi, 2
    jmp .rl_norm
.rl_dotdot:
    ; Handle leading "../"
    cmp word [esi], '..'
    jne .rl_copy_rest
    cmp byte [esi + 2], '/'
    jne .rl_copy_rest
    add esi, 3
    cmp edi, ebp
    jbe .rl_norm
    dec edi
.rl_back:
    cmp edi, ebp
    jbe .rl_norm
    cmp byte [edi - 1], '/'
    je .rl_norm
    dec edi
    jmp .rl_back
.rl_copy_rest:
    mov ecx, web_res_url + WEB_URL_MAX - 1
    sub ecx, edi
    jbe .rl_nul
.rl_cr:
    lodsb
    test al, al
    jz .rl_nul
    mov [edi], al
    inc edi
    dec ecx
    jnz .rl_cr
.rl_nul:
    mov byte [edi], 0
    jmp .done

.ret_empty:
    mov byte [web_res_url], 0
.done:
    popad
    ret

; Navigate to URL string at ESI (GET)
web_navigate_str:
    pushad
    mov dword [web_redir_depth], 0
    mov byte [web_skip_hist], 0
    mov byte [web_req_is_post], 0
.nav_enter:
.trim_sp:
    cmp byte [esi], ' '
    jne .chk_empty
    inc esi
    jmp .trim_sp
.chk_empty:
    cmp byte [esi], 0
    jne .copy_url
    popad
    ret
.copy_url:
    mov edi, web_url_buf
    mov ecx, WEB_URL_MAX - 2
.cp:
    lodsb
    test al, al
    jz .cp_d
    cmp al, 13
    je .cp_d
    cmp al, 10
    je .cp_d
    cmp al, '#'
    je .cp_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .cp
.cp_d:
    mov byte [edi], 0
    mov esi, web_url_buf
    call str_len
    mov [web_url_len], eax

    mov byte [web_edit_mode], 0
    mov dword [web_scroll_y], 0
    mov dword [web_hover_idx], -1
    mov byte [web_form_present], 0
    mov byte [web_form_focus], 0
    mov byte [web_form_method], 0
    mov byte [web_form_is_pwd], 0
    mov byte [web_fchk_present], 0
    mov byte [web_fchk_val], 0
    mov byte [web_fchk_name], 0
    mov dword [web_form_val_len], 0
    mov byte [web_form_val], 0
    mov dword [web_hidden_cnt], 0
    mov dword [css_rule_cnt], 0

    ; about:hackos
    mov esi, web_url_buf
    mov edi, str_web_home_url
    call str_icmp_eq
    jnc .chk_bkm
    call web_load_home
    popad
    ret

.chk_bkm:
    ; about:bookmarks
    mov esi, web_url_buf
    mov edi, str_web_bkm_url
    call str_icmp_eq
    jnc .chk_file
    call web_load_bookmarks
    cmp byte [web_skip_hist], 1
    je .bkm_nh
    call web_hist_push
.bkm_nh:
    popad
    ret

.chk_file:
    mov esi, web_url_buf
    mov edi, str_web_file_pfx
    call str_prefix_ci
    jnc .chk_https
    add esi, 7
    mov edi, HTML_BODY_BUF
    mov ecx, WEB_EDIT_MAX - 1
    call fs_read_file
    jnc .fetch_fail
    mov byte [web_cur_tls], 0
    mov [html_body_len], eax
    mov dword [html_body_ptr], HTML_BODY_BUF
    mov esi, str_web_hackfs_st
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    call web_extract_title
    call web_parse_css_blocks
    call web_fetch_page_images
    cmp byte [web_skip_hist], 1
    je .fl_nh
    call web_hist_push
.fl_nh:
    popad
    ret

.chk_https:
    mov byte [web_cur_tls], 0
    mov word [web_dst_port], 80
    mov esi, web_url_buf
    mov edi, str_web_https
    call str_prefix_ci
    jnc .chk_http
    mov byte [web_cur_tls], 1
    mov word [web_dst_port], 443
    add esi, 8
    jmp .no_scheme

.chk_http:
    mov edi, str_web_http
    call str_prefix_ci
    jnc .no_scheme
    add esi, 7

.no_scheme:
    mov [web_host_ptr], esi
    push esi
    mov edi, web_host_buf
    mov ecx, WEB_HOST_MAX - 2
.hc:
    lodsb
    test al, al
    jz .hc_d
    cmp al, '/'
    je .hc_d
    cmp al, ':'
    je .hc_d
    cmp al, '?'
    je .hc_d
    cmp al, '#'
    je .hc_d
    cmp al, ' '
    je .hc_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .hc
.hc_d:
    mov byte [edi], 0
    pop esi

.adv:
    mov al, [esi]
    test al, al
    jz .def_path
    cmp al, ':'
    je .parse_port
    cmp al, '/'
    je .got_path
    cmp al, '?'
    je .got_qpath
    cmp al, '#'
    je .def_path
    inc esi
    jmp .adv
.parse_port:
    inc esi
    xor eax, eax
.p_dig:
    mov dl, [esi]
    cmp dl, '0'
    jb .p_done
    cmp dl, '9'
    ja .p_done
    imul eax, 10
    sub dl, '0'
    movzx edx, dl
    add eax, edx
    inc esi
    jmp .p_dig
.p_done:
    test eax, eax
    jz .chk_slash
    mov [web_dst_port], ax
.chk_slash:
    cmp byte [esi], '/'
    je .got_path
    cmp byte [esi], '?'
    je .got_qpath
.def_path:
    mov word [web_path_buf], 0x002F   ; "/"
    mov dword [web_path_ptr], web_path_buf
    jmp .resolve_ip
.got_qpath:
    mov edi, web_path_buf
    mov byte [edi], '/'
    inc edi
    mov ecx, WEB_URL_MAX - 3
    jmp .gp_cp
.got_path:
    mov edi, web_path_buf
    mov ecx, WEB_URL_MAX - 2
.gp_cp:
    lodsb
    test al, al
    jz .gp_d
    cmp al, '#'
    je .gp_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .gp_cp
.gp_d:
    mov byte [edi], 0
    mov dword [web_path_ptr], web_path_buf

.resolve_ip:
    mov esi, web_host_buf
    call net_parse_ipv4
    jc .got_ip
    mov esi, web_host_buf
    call net_dns_resolve
    jc .got_ip
    mov esi, str_web_dnsfail
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    call web_build_dns_err_html
    call web_extract_title
    popad
    ret
.got_ip:
    mov [web_dst_ip], eax

.do_fetch:
    mov esi, str_web_loading
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    call term_live_flush

    mov eax, [web_dst_ip]
    mov [http_req_ip], eax
    mov ax, [web_dst_port]
    mov [http_req_port], ax
    mov al, [web_cur_tls]
    mov [http_req_use_tls], al
    cmp byte [web_req_is_post], 1
    jne .req_get
    mov dword [http_req_method], str_http_m_post
    mov dword [http_req_hdrs], str_hdr_form_ct
    mov dword [http_req_body], web_form_body
    mov eax, [web_form_body_len]
    mov [http_req_body_len], eax
    jmp .req_go
.req_get:
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
.req_go:
    mov dword [http_req_host], web_host_buf
    mov eax, [web_path_ptr]
    mov [http_req_path], eax
    mov dword [http_req_timeout], 800
    mov dword [http_raw_dst], HTML_BUF_ADDR
    mov dword [http_body_dst], HTML_BODY_BUF
    call net_http_request
    jnc .fetch_fail

    ; Follow 301/302/303/307/308 redirects (up to 4 hops, always GET after redirect)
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
    jmp .render_ok

.try_redir:
    cmp dword [web_redir_depth], 4
    jae .render_ok
    ; Strict start-of-line Location: header scanner!
    mov esi, HTML_BUF_ADDR
.loc_line:
    cmp byte [esi], 0
    je .render_ok
    cmp dword [esi], 0x0A0D0A0D
    je .render_ok
    cmp word [esi], 0x0A0A
    je .render_ok
    mov edi, str_hdr_loc
    call str_prefix_ci
    jc .got_loc
.loc_skip:
    lodsb
    test al, al
    jz .render_ok
    cmp al, 10
    jne .loc_skip
    jmp .loc_line
.got_loc:
    add esi, 9
.loc_sp:
    cmp byte [esi], ' '
    je .loc_spn
    cmp byte [esi], 9
    jne .loc_val
.loc_spn:
    inc esi
    jmp .loc_sp
.loc_val:
    ; Measure length to CR/LF/NUL
    mov edx, esi
    xor ecx, ecx
.loc_len:
    mov al, [edx]
    test al, al
    jz .loc_res
    cmp al, 13
    je .loc_res
    cmp al, 10
    je .loc_res
    inc edx
    inc ecx
    cmp ecx, WEB_URL_MAX - 2
    jb .loc_len
.loc_res:
    test ecx, ecx
    jz .render_ok
    inc dword [web_redir_depth]
    call web_resolve_url                ; resolves abs, //, /, ? and relative!
    cmp byte [web_res_url], 0
    je .render_ok
    mov esi, web_res_url
    mov edi, web_redir_buf
    call copy_z_adv
    mov byte [edi], 0
    mov byte [web_req_is_post], 0
    mov esi, web_redir_buf
    jmp .nav_enter

.render_ok:
    mov esi, http_status_str
    mov edi, web_saved_status
    call copy_z_adv
    mov byte [edi], 0

    call web_extract_title
    call web_parse_css_blocks
    call web_fetch_page_images

    mov esi, web_saved_status
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0

    cmp byte [web_skip_hist], 1
    je .ro_nh
    call web_hist_push
.ro_nh:
    popad
    ret

.fetch_fail:
    mov esi, html_err_doc
    mov edi, HTML_BODY_BUF
    call copy_z_adv
    mov byte [edi], 0
    mov dword [html_body_ptr], HTML_BODY_BUF
    sub edi, HTML_BODY_BUF
    mov [html_body_len], edi
    call web_extract_title
    popad
    ret

; Build rich diagnostic DNS error HTML showing exact host, DNS IP, client IP, err & rcode
web_build_dns_err_html:
    pushad
    mov edi, HTML_BODY_BUF
    mov esi, str_dnse_1
    call copy_z_adv
    mov esi, web_host_buf
    call copy_z_adv
    mov esi, str_dnse_2
    call copy_z_adv
    mov eax, [net_dns_ip]
    call net_fmt_ip
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dnse_3
    call copy_z_adv
    mov eax, [net_my_ip]
    call net_fmt_ip
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dnse_4
    call copy_z_adv
    movzx eax, byte [dns_last_err]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dnse_5
    call copy_z_adv
    movzx eax, byte [dns_last_rcode]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dnse_6
    call copy_z_adv
    mov byte [edi], 0
    mov dword [html_body_ptr], HTML_BODY_BUF
    sub edi, HTML_BODY_BUF
    mov [html_body_len], edi
    popad
    ret

; ----------------------------------------------------------------------------
; Automatic Post-Load Inline Image Fetcher (uses IMG_RAW_BUF / IMG_BODY_BUF)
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
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '<'
    jne .next
    inc esi
    ; Skip comments
    cmp byte [esi], '!'
    je .next
    mov edi, str_tg_img
    call tag_match_ci
    jnc .next
    ; Found <img> — extract src="..."
    mov edi, str_attr_src
    call web_get_attr
    jnc .next
    push esi
    mov esi, edx
    call web_resolve_url
    pop esi
    cmp byte [web_res_url], 0
    je .next
    ; Already cached?
    push esi
    mov esi, web_res_url
    call img_cache_find
    pop esi
    jc .next
    ; Load & decode into a new slot
    push esi
    call web_load_single_image
    pop esi
.next:
    inc esi
    jmp .scan
.done:
    popad
    ret

; Fetches and decodes [web_res_url] into cache
web_load_single_image:
    pushad
    ; 1. Built-in assets: about:logo.gif, about:badge.png, about:chip.bmp
    mov esi, web_res_url
    mov edi, str_ast_gif
    call str_icmp_eq
    jnc .chk_png
    mov esi, web_res_url
    call img_cache_alloc
    jnc .done
    mov esi, asset_logo_gif
    mov ecx, asset_logo_gif_len
    call img_decode_into_slot
    jnc .done
    inc dword [web_img_loaded_cnt]
    jmp .done

.chk_png:
    mov esi, web_res_url
    mov edi, str_ast_png
    call str_icmp_eq
    jnc .chk_bmp
    mov esi, web_res_url
    call img_cache_alloc
    jnc .done
    mov esi, asset_badge_png
    mov ecx, asset_badge_png_len
    call img_decode_into_slot
    jnc .done
    inc dword [web_img_loaded_cnt]
    jmp .done

.chk_bmp:
    mov esi, web_res_url
    mov edi, str_ast_bmp
    call str_icmp_eq
    jnc .chk_jpg
    mov esi, web_res_url
    call img_cache_alloc
    jnc .done
    mov esi, asset_chip_bmp
    mov ecx, asset_chip_bmp_len
    call img_decode_into_slot
    jnc .done
    inc dword [web_img_loaded_cnt]
    jmp .done

.chk_jpg:
    mov esi, web_res_url
    mov edi, str_ast_jpg
    call str_icmp_eq
    jnc .chk_file
    mov esi, web_res_url
    call img_cache_alloc
    jnc .done
    mov esi, asset_photo_jpg
    mov ecx, asset_photo_jpg_len
    call img_decode_into_slot
    jnc .done
    inc dword [web_img_loaded_cnt]
    jmp .done

.chk_file:
    mov esi, web_res_url
    mov edi, str_web_file_pfx
    call str_prefix_ci
    jnc .chk_net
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

.chk_net:
    ; Parse http:// or https:// into img_host_buf + img_path_ptr
    mov byte [img_use_tls], 0
    mov word [img_port], 80
    mov esi, web_res_url
    mov edi, str_web_https
    call str_prefix_ci
    jnc .cn_http
    mov byte [img_use_tls], 1
    mov word [img_port], 443
    add esi, 8
    jmp .cn_host
.cn_http:
    mov edi, str_web_http
    call str_prefix_ci
    jnc .done
    add esi, 7
.cn_host:
    mov edi, img_host_buf
    mov ecx, WEB_HOST_MAX - 2
.ih:
    lodsb
    test al, al
    jz .ih_d
    cmp al, '/'
    je .ih_d
    cmp al, ':'
    je .ih_d
    cmp al, '?'
    je .ih_d
    cmp al, '#'
    je .ih_d
    cmp al, ' '
    je .ih_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .ih
.ih_d:
    mov byte [edi], 0
    dec esi
    cmp byte [esi], '/'
    je .ih_path
    cmp byte [esi], '?'
    je .ih_qpath
    mov word [img_path_buf], 0x002F
    mov esi, img_path_buf
    jmp .ih_path_ok
.ih_qpath:
    mov edi, img_path_buf
    mov byte [edi], '/'
    inc edi
    mov ecx, WEB_URL_MAX - 3
    jmp .ih_pcp
.ih_path:
    mov edi, img_path_buf
    mov ecx, WEB_URL_MAX - 2
.ih_pcp:
    lodsb
    test al, al
    jz .ih_pd
    cmp al, '#'
    je .ih_pd
    mov [edi], al
    inc edi
    dec ecx
    jnz .ih_pcp
.ih_pd:
    mov byte [edi], 0
    mov esi, img_path_buf
.ih_path_ok:
    mov [img_path_ptr], esi

    ; Quick DNS / IP resolve
    mov esi, img_host_buf
    call net_parse_ipv4
    jc .ih_ip
    call net_dns_resolve
    jnc .done
.ih_ip:
    mov [http_req_ip], eax
    mov ax, [img_port]
    mov [http_req_port], ax
    mov al, [img_use_tls]
    mov [http_req_use_tls], al
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], img_host_buf
    mov eax, [img_path_ptr]
    mov [http_req_path], eax
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 450
    mov dword [http_raw_dst], IMG_RAW_BUF
    mov dword [http_body_dst], IMG_BODY_BUF
    call net_http_request
    jnc .done
    cmp dword [http_status_code], 200
    jne .done

    mov esi, web_res_url
    call img_cache_alloc
    jnc .done
    mov esi, IMG_BODY_BUF
    mov ecx, [http_last_body_len]
    call img_decode_into_slot
    jnc .done
    inc dword [web_img_loaded_cnt]
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; String & Attribute Helpers
; ----------------------------------------------------------------------------
str_prefix_ci:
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

web_extract_title:
    pushad
    mov byte [web_page_title], 0
    mov esi, [html_body_ptr]
    test esi, esi
    jz .done
.scan:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '<'
    jne .next
    inc esi
    mov edi, str_tag_title
    call tag_match_ci
    jnc .next
.skip_gt:
    mov al, [esi]
    test al, al
    jz .done
    inc esi
    cmp al, '>'
    jne .skip_gt
    mov edi, web_page_title
    mov ecx, 28
.cp_t:
    mov al, [esi]
    test al, al
    jz .done_t
    cmp al, '<'
    je .done_t
    cmp al, 10
    je .t_sp
    cmp al, 13
    je .t_next
    mov [edi], al
    inc edi
    dec ecx
    jnz .t_next
    jmp .done_t
.t_sp:
    mov byte [edi], ' '
    inc edi
    dec ecx
    jz .done_t
.t_next:
    inc esi
    jmp .cp_t
.done_t:
    mov byte [edi], 0
    jmp .done
.next:
    inc esi
    jmp .scan
.done:
    popad
    ret

tag_match_ci:
    push eax
    push ebx
    push esi
    push edi
.l:
    mov al, [esi]
    mov bl, [edi]
    test bl, bl
    jz .end_t
    cmp al, 'A'
    jb .a_ok
    cmp al, 'Z'
    ja .a_ok
    add al, 32
.a_ok:
    cmp al, bl
    jne .no
    inc esi
    inc edi
    jmp .l
.end_t:
    mov al, [esi]
    test al, al
    jz .yes
    cmp al, '>'
    je .yes
    cmp al, ' '
    je .yes
    cmp al, '/'
    je .yes
    cmp al, 9
    je .yes
    cmp al, 10
    je .yes
    cmp al, 13
    je .yes
.no:
    pop edi
    pop esi
    pop ebx
    pop eax
    clc
    ret
.yes:
    pop edi
    pop esi
    pop ebx
    pop eax
    stc
    ret

web_get_attr:
    push eax
    push ebx
    push esi
    push edi
    mov [wb_attr_needle], edi
.scan:
    mov al, [esi]
    test al, al
    jz .nf
    cmp al, '>'
    je .nf
    mov edi, [wb_attr_needle]
    call str_prefix_ci
    jnc .nx
    mov edi, [wb_attr_needle]
    push esi
    mov esi, edi
    call str_len
    pop esi
    add esi, eax
    mov bl, 0
    cmp byte [esi], '"'
    je .q
    cmp byte [esi], "'"
    je .q
    jmp .val
.q:
    mov bl, [esi]
    inc esi
.val:
    mov edx, esi
    xor ecx, ecx
.vl:
    mov al, [esi]
    test al, al
    jz .ok
    test bl, bl
    jz .ws_end
    cmp al, bl
    je .ok
    jmp .vc
.ws_end:
    cmp al, ' '
    je .ok
    cmp al, '>'
    je .ok
    cmp al, 9
    je .ok
.vc:
    inc esi
    inc ecx
    jmp .vl
.ok:
    pop edi
    pop esi
    pop ebx
    pop eax
    stc
    ret
.nx:
    inc esi
    jmp .scan
.nf:
    pop edi
    pop esi
    pop ebx
    pop eax
    clc
    ret

; Parse HTML color (#RRGGBB, #RGB, or common name) from EDX (len ECX) -> EAX (0x00RRGGBB), CF=1
web_parse_color:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    test ecx, ecx
    jz .fail
    mov esi, edx
    cmp byte [esi], '#'
    je .hex
    ; Named colors
    mov edi, str_col_green
    call str_prefix_ci
    mov eax, 0x00008000
    jc .lift
    mov edi, str_col_lime
    call str_prefix_ci
    mov eax, 0x0040E870
    jc .ok
    mov edi, str_col_red
    call str_prefix_ci
    mov eax, 0x00E84040
    jc .ok
    mov edi, str_col_blue
    call str_prefix_ci
    mov eax, 0x0040A0FF
    jc .ok
    mov edi, str_col_yellow
    call str_prefix_ci
    mov eax, 0x00FFE040
    jc .ok
    mov edi, str_col_cyan
    call str_prefix_ci
    mov eax, 0x0000F0FF
    jc .ok
    mov edi, str_col_magenta
    call str_prefix_ci
    mov eax, 0x00FF40C0
    jc .ok
    mov edi, str_col_orange
    call str_prefix_ci
    mov eax, 0x00FFA030
    jc .ok
    mov edi, str_col_white
    call str_prefix_ci
    mov eax, 0x00FFFFFF
    jc .ok
    mov edi, str_col_gray
    call str_prefix_ci
    mov eax, 0x0090A0B0
    jc .ok
    jmp .fail

.hex:
    inc esi
    dec ecx
    cmp ecx, 6
    jb .try3
    xor eax, eax
    mov ecx, 6
.h6:
    shl eax, 4
    call web_hex_nib
    jnc .fail
    or eax, ebx
    inc esi
    dec ecx
    jnz .h6
    jmp .lift
.try3:
    cmp ecx, 3
    jb .fail
    xor eax, eax
    mov ecx, 3
.h3:
    call web_hex_nib
    jnc .fail
    shl eax, 8
    mov edx, ebx
    shl edx, 4
    or edx, ebx
    or eax, edx
    inc esi
    dec ecx
    jnz .h3

.lift:
    ; On dark Cyber theme, boost very dark colors so e.g. #008000 Frog green pops!
    cmp byte [theme_id], 0
    jne .ok
    mov ebx, eax
    shr ebx, 16
    and ebx, 0xFF                       ; R
    mov edx, eax
    shr edx, 8
    and edx, 0xFF                       ; G
    mov ecx, eax
    and ecx, 0xFF                       ; B
    mov esi, ebx
    add esi, edx
    add esi, ecx
    cmp esi, 64
    jae .lift_mid
    ; Very dark / black text (e.g. #000000) -> bright readable ice-white on dark Cyber theme
    mov eax, 0x00C8E8FF
    jmp .ok
.lift_mid:
    cmp esi, 200
    jae .ok
    ; Lift brightness gently
    add ebx, 48
    cmp ebx, 255
    jbe .r_ok
    mov ebx, 255
.r_ok:
    add edx, 90
    cmp edx, 255
    jbe .g_ok
    mov edx, 255
.g_ok:
    add ecx, 48
    cmp ecx, 255
    jbe .b_ok
    mov ecx, 255
.b_ok:
    shl ebx, 16
    shl edx, 8
    mov eax, ebx
    or eax, edx
    or eax, ecx
.ok:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.fail:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

web_hex_nib:
    mov bl, [esi]
    cmp bl, '0'
    jb .bad
    cmp bl, '9'
    jbe .d
    cmp bl, 'A'
    jb .bad
    cmp bl, 'F'
    jbe .u
    cmp bl, 'a'
    jb .bad
    cmp bl, 'f'
    jbe .lo
.bad:
    clc
    ret
.d:
    sub bl, '0'
    movzx ebx, bl
    stc
    ret
.u:
    sub bl, 'A' - 10
    movzx ebx, bl
    stc
    ret
.lo:
    sub bl, 'a' - 10
    movzx ebx, bl
    stc
    ret

web_col_push:
    push ebx
    mov ebx, [wb_col_sp]
    cmp ebx, WEB_COL_STACK_MAX
    jae .done
    mov [wb_col_stack + ebx*4], eax
    inc dword [wb_col_sp]
.done:
    pop ebx
    ret

web_col_pop:
    cmp dword [wb_col_sp], 0
    je .done
    dec dword [wb_col_sp]
.done:
    ret

; Append URL-encoded string ESI -> EDI (cap EBX = end ptr)
web_urlencode_adv:
    push eax
    push ecx
.l:
    cmp edi, ebx
    jae .done
    lodsb
    test al, al
    jz .done
    cmp al, ' '
    jne .chk_sp
    mov byte [edi], '+'
    inc edi
    jmp .l
.chk_sp:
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
    mov [edi], al
    inc edi
    jmp .l
.esc:
    lea ecx, [edi + 3]
    cmp ecx, ebx
    ja .done
    mov byte [edi], '%'
    inc edi
    call fmt_hex8_raw
    add edi, 2
    jmp .l
.done:
    pop ecx
    pop eax
    ret

; Submit active inline HTML form via GET or POST (with hidden params + checkbox!)
web_submit_form:
    pushad
    ; 1. Build application/x-www-form-urlencoded body in web_form_body
    mov edi, web_form_body
    mov ebx, web_form_body + 500
    xor ebp, ebp                        ; param count written

    ; Hidden inputs
    xor ecx, ecx
.hid_l:
    cmp ecx, [web_hidden_cnt]
    jae .chk_cb
    test ebp, ebp
    jz .hid_sep_ok
    cmp edi, ebx
    jae .chk_cb
    mov byte [edi], '&'
    inc edi
.hid_sep_ok:
    mov esi, ecx
    shl esi, 5                          ; * 32
    add esi, web_hidden_names
    call web_urlencode_adv
    cmp edi, ebx
    jae .chk_cb
    mov byte [edi], '='
    inc edi
    mov esi, ecx
    shl esi, 6                          ; * 64
    add esi, web_hidden_vals
    call web_urlencode_adv
    inc ebp
    inc ecx
    jmp .hid_l

.chk_cb:
    ; Optional checkbox if checked
    cmp byte [web_fchk_present], 1
    jne .main_inp
    cmp byte [web_fchk_val], 1
    jne .main_inp
    cmp byte [web_fchk_name], 0
    je .main_inp
    test ebp, ebp
    jz .cb_sep_ok
    cmp edi, ebx
    jae .main_inp
    mov byte [edi], '&'
    inc edi
.cb_sep_ok:
    mov esi, web_fchk_name
    call web_urlencode_adv
    mov esi, str_eq_on
    call copy_z_adv
    inc ebp

.main_inp:
    test ebp, ebp
    jz .mi_sep_ok
    cmp edi, ebx
    jae .body_done
    mov byte [edi], '&'
    inc edi
.mi_sep_ok:
    mov esi, web_form_name
    cmp byte [esi], 0
    jne .fn_ok
    mov esi, str_def_q
.fn_ok:
    call web_urlencode_adv
    cmp edi, ebx
    jae .body_done
    mov byte [edi], '='
    inc edi
    mov esi, web_form_val
    call web_urlencode_adv
.body_done:
    mov byte [edi], 0
    sub edi, web_form_body
    mov [web_form_body_len], edi

    ; 2. Resolve form action URL against current page
    mov esi, web_form_action
    cmp byte [esi], 0
    jne .have_act
    mov esi, web_url_buf
.have_act:
    call str_len
    mov ecx, eax
    call web_resolve_url
    cmp byte [web_res_url], 0
    je .done

    ; 3. Dispatch POST vs GET
    cmp byte [web_form_method], 1
    je .do_post

    ; GET: append '?' (or '&' if action already has '?') + web_form_body
    mov esi, web_res_url
    mov edi, web_redir_buf
    xor dl, dl
.act_cp:
    lodsb
    test al, al
    jz .act_d
    cmp al, '?'
    jne .act_st
    mov dl, 1
.act_st:
    mov [edi], al
    inc edi
    jmp .act_cp
.act_d:
    mov byte [edi], '?'
    test dl, dl
    jz .sep_ok
    mov byte [edi], '&'
.sep_ok:
    inc edi
    mov esi, web_form_body
    mov ecx, web_redir_buf + WEB_URL_MAX - 1
    sub ecx, edi
    jbe .g_nul
.g_cp:
    lodsb
    test al, al
    jz .g_nul
    mov [edi], al
    inc edi
    dec ecx
    jnz .g_cp
.g_nul:
    mov byte [edi], 0
    mov esi, web_redir_buf
    call web_navigate_str
    jmp .done

.do_post:
    mov esi, web_res_url
    mov edi, web_redir_buf
    call copy_z_adv
    mov byte [edi], 0
    mov byte [web_req_is_post], 1
    mov dword [web_redir_depth], 0
    mov byte [web_skip_hist], 0
    mov esi, web_redir_buf
    call web_navigate_post
.done:
    popad
    ret

web_navigate_post:
    pushad
    mov dword [web_redir_depth], 0
    mov byte [web_skip_hist], 0
    mov byte [web_req_is_post], 1
    call web_navigate_str.nav_enter
    mov byte [web_req_is_post], 0
    popad
    ret

; ----------------------------------------------------------------------------
; Input Handlers: Keyboard, Click, Hover
; ----------------------------------------------------------------------------
web_handle_key:
    pushad
    cmp byte [web_edit_mode], 1
    je .edit_html

    cmp byte [web_form_focus], 1
    jne .not_form
    cmp al, 8
    je .fm_bs
    cmp al, 10
    je .fm_go
    cmp al, 9
    je .fm_tab
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    mov ecx, [web_form_val_len]
    cmp ecx, 60
    jae .done
    mov [web_form_val + ecx], al
    inc ecx
    mov byte [web_form_val + ecx], 0
    mov [web_form_val_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.fm_bs:
    mov ecx, [web_form_val_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [web_form_val + ecx], 0
    mov [web_form_val_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.fm_go:
    call web_submit_form
    mov byte [gui_full_dirty], 1
    jmp .done
.fm_tab:
    mov byte [web_form_focus], 0
    mov byte [web_url_focus], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.not_form:
    cmp al, 0x83                        ; Up
    je .sc_up
    cmp al, 0x84                        ; Down
    je .sc_dn
    cmp byte [web_url_focus], 0
    jne .edit_url
    cmp al, ' '
    je .pg_dn
    jmp .edit_url
.sc_up:
    cmp dword [web_scroll_y], 36
    jae .su2
    mov dword [web_scroll_y], 0
    jmp .sc_ok
.su2:
    sub dword [web_scroll_y], 36
.sc_ok:
    mov byte [gui_full_dirty], 1
    jmp .done
.sc_dn:
    add dword [web_scroll_y], 36
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
    jmp .done
.pg_dn:
    mov eax, [web_vp_h]
    sub eax, 36
    add [web_scroll_y], eax
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
    jmp .done

.edit_url:
    mov byte [web_url_focus], 1
    cmp al, 8
    je .url_bs
    cmp al, 10
    je .url_go
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    mov ecx, [web_url_len]
    cmp ecx, WEB_URL_MAX - 2
    jae .done
    mov [web_url_buf + ecx], al
    inc ecx
    mov byte [web_url_buf + ecx], 0
    mov [web_url_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.url_bs:
    mov ecx, [web_url_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [web_url_buf + ecx], 0
    mov [web_url_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.url_go:
    mov esi, web_url_buf
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done

.edit_html:
    cmp al, 8
    je .h_bs
    cmp al, 10
    je .h_ins
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
.h_ins:
    mov ecx, [html_body_len]
    cmp ecx, WEB_EDIT_MAX - 1
    jae .done
    mov edi, [html_body_ptr]
    mov [edi + ecx], al
    inc ecx
    mov byte [edi + ecx], 0
    mov [html_body_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.h_bs:
    mov ecx, [html_body_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov edi, [html_body_ptr]
    mov byte [edi + ecx], 0
    mov [html_body_len], ecx
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

web_clamp_scroll:
    push eax
    mov eax, [web_content_h]
    sub eax, [web_vp_h]
    add eax, 24
    test eax, eax
    jns .max_ok
    xor eax, eax
.max_ok:
    cmp [web_scroll_y], eax
    jbe .done
    mov [web_scroll_y], eax
.done:
    pop eax
    ret

; Client-relative click (EAX=cx, EBX=cy)
web_handle_click:
    pushad
    cmp ebx, 4
    jl .done
    cmp ebx, 28
    jge .chk_viewport

    ; [<] Back (4..26)
    cmp eax, 4
    jl .done
    cmp eax, 26
    jge .chk_fwd
    cmp dword [web_hist_idx], 0
    jle .done
    dec dword [web_hist_idx]
    mov eax, [web_hist_idx]
    imul esi, eax, WEB_HIST_SZ
    add esi, web_hist_buf
    mov byte [web_skip_hist], 1
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_fwd:
    ; [>] Fwd (28..50)
    cmp eax, 28
    jl .done
    cmp eax, 50
    jge .chk_rel
    mov ecx, [web_hist_idx]
    inc ecx
    cmp ecx, [web_hist_cnt]
    jae .done
    mov [web_hist_idx], ecx
    imul esi, ecx, WEB_HIST_SZ
    add esi, web_hist_buf
    mov byte [web_skip_hist], 1
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_rel:
    ; [R] Reload (52..74)
    cmp eax, 52
    jl .done
    cmp eax, 74
    jge .chk_url
    mov byte [web_skip_hist], 1
    mov esi, web_url_buf
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_url:
    ; URL box (78..366)
    cmp eax, 78
    jl .done
    cmp eax, 366
    jge .chk_clr
    mov byte [web_url_focus], 1
    mov byte [web_form_focus], 0
    mov byte [web_edit_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_clr:
    ; [X] (368..390)
    cmp eax, 368
    jl .done
    cmp eax, 390
    jge .chk_go
    mov byte [web_url_buf], 0
    mov dword [web_url_len], 0
    mov byte [web_url_focus], 1
    mov byte [web_form_focus], 0
    mov byte [web_edit_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_go:
    ; [Go] (394..426)
    cmp eax, 394
    jl .done
    cmp eax, 426
    jge .chk_star
    mov byte [web_url_focus], 1
    mov byte [web_form_focus], 0
    mov esi, web_url_buf
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_star:
    ; [*] Bookmark (430..452)
    cmp eax, 430
    jl .done
    cmp eax, 452
    jge .chk_bkm
    call web_add_bookmark
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_bkm:
    ; [Bkm] (456..496)
    cmp eax, 456
    jl .done
    cmp eax, 496
    jge .chk_img
    call web_load_bookmarks
    call web_hist_push
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_img:
    ; [Img]/[NoI] (500..538)
    cmp eax, 500
    jl .done
    cmp eax, 538
    jge .chk_mode
    xor byte [web_img_enabled], 1
    cmp byte [web_img_enabled], 1
    jne .img_off
    call web_fetch_page_images
    jmp .img_tg_d
.img_off:
    call img_cache_clear
    mov dword [web_img_loaded_cnt], 0
.img_tg_d:
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_mode:
    ; [HTML]/[View] (542..590)
    cmp eax, 542
    jl .done
    cmp eax, 590
    jge .chk_up
    xor byte [web_edit_mode], 1
    mov byte [web_url_focus], 1
    mov byte [web_form_focus], 0
    call web_extract_title
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_up:
    ; [Up] (594..626)
    cmp eax, 594
    jl .done
    cmp eax, 626
    jge .chk_dn
    cmp dword [web_scroll_y], 48
    jae .u_sub
    mov dword [web_scroll_y], 0
    jmp .u_ok
.u_sub:
    sub dword [web_scroll_y], 48
.u_ok:
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_dn:
    ; [Dn] (630..662)
    cmp eax, 630
    jl .done
    cmp eax, 662
    jge .done
    add dword [web_scroll_y], 48
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_viewport:
    cmp byte [web_edit_mode], 1
    je .done
    add eax, [cli_x]
    add ebx, [cli_y]

    ; Scrollbar track click?
    mov edx, [web_vp_x]
    add edx, [web_vp_w]
    sub edx, 12
    cmp eax, edx
    jl .chk_form
    mov edx, [web_vp_y]
    add edx, 32
    cmp ebx, edx
    jl .sb_pgup
    add dword [web_scroll_y], 120
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
    jmp .done
.sb_pgup:
    cmp dword [web_scroll_y], 120
    jae .spu
    mov dword [web_scroll_y], 0
    jmp .spu_d
.spu:
    sub dword [web_scroll_y], 120
.spu_d:
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_form:
    cmp byte [web_form_present], 1
    jne .chk_links
    cmp eax, [web_fbox_x1]
    jl .chk_fbtn
    cmp eax, [web_fbox_x2]
    jg .chk_fbtn
    cmp ebx, [web_fbox_y1]
    jl .chk_fbtn
    cmp ebx, [web_fbox_y2]
    jg .chk_fbtn
    mov byte [web_form_focus], 1
    mov byte [web_url_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_fbtn:
    cmp eax, [web_fbtn_x1]
    jl .chk_fchk
    cmp eax, [web_fbtn_x2]
    jg .chk_fchk
    cmp ebx, [web_fbtn_y1]
    jl .chk_fchk
    cmp ebx, [web_fbtn_y2]
    jg .chk_fchk
    call web_submit_form
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_fchk:
    cmp byte [web_fchk_present], 1
    jne .chk_links
    cmp eax, [web_fchk_x1]
    jl .chk_links
    cmp eax, [web_fchk_x2]
    jg .chk_links
    cmp ebx, [web_fchk_y1]
    jl .chk_links
    cmp ebx, [web_fchk_y2]
    jg .chk_links
    xor byte [web_fchk_val], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_links:
    xor ecx, ecx
.lk:
    cmp ecx, [web_link_cnt]
    jae .vp_unfocus
    imul esi, ecx, WEB_LINK_SZ
    add esi, web_links
    cmp eax, [esi + 0]
    jl .lk_nx
    cmp eax, [esi + 8]
    jg .lk_nx
    cmp ebx, [esi + 4]
    jl .lk_nx
    cmp ebx, [esi + 12]
    jg .lk_nx
    ; Hit! Resolve href and navigate (ignore empty/javascript:/mailto:/#)
    push esi
    mov edx, [esi + 16]
    mov ecx, [esi + 20]
    mov esi, edx
    call web_resolve_url
    pop esi
    cmp byte [web_res_url], 0
    je .done
    mov esi, web_res_url
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done
.lk_nx:
    inc ecx
    jmp .lk
.vp_unfocus:
    mov byte [web_url_focus], 0
    mov byte [web_form_focus], 0
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Live hover URL preview: EAX=screen_x, EBX=screen_y
web_handle_hover:
    pushad
    mov edx, -1
    cmp byte [web_edit_mode], 1
    je .cmp_old
    xor ecx, ecx
.hl:
    cmp ecx, [web_link_cnt]
    jae .cmp_old
    imul esi, ecx, WEB_LINK_SZ
    add esi, web_links
    cmp eax, [esi + 0]
    jl .hnx
    cmp eax, [esi + 8]
    jg .hnx
    cmp ebx, [esi + 4]
    jl .hnx
    cmp ebx, [esi + 12]
    jg .hnx
    mov edx, ecx
    jmp .cmp_old
.hnx:
    inc ecx
    jmp .hl
.cmp_old:
    cmp edx, [web_hover_idx]
    je .done
    mov [web_hover_idx], edx
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; draw_client_web: EAX=cx, EBX=cy, ECX=cw, EDX=ch
; ----------------------------------------------------------------------------
draw_client_web:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    ; Toolbar background
    mov edx, 32
    mov esi, [thm_frame]
    call gfx_fill_rect

    mov eax, 4
    mov ebx, 4
    mov ecx, 22
    mov esi, str_wb_back
    call diag_draw_btn

    mov eax, 28
    mov ebx, 4
    mov ecx, 22
    mov esi, str_wb_fwd
    call diag_draw_btn

    mov eax, 52
    mov ebx, 4
    mov ecx, 22
    mov esi, str_wb_rel
    call diag_draw_btn

    ; URL box (x=78..366, w=288)
    mov eax, [cli_x]
    add eax, 78
    mov ebx, [cli_y]
    add ebx, 4
    mov ecx, 288
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    cmp byte [web_url_focus], 1
    jne .ub_out
    cmp dword [cur_win_active], 1
    jne .ub_out
    mov esi, [thm_accent]
.ub_out:
    call gfx_rect_outline
    add eax, 4
    add ebx, 3
    mov esi, web_url_buf
    mov edx, [web_url_len]
    cmp edx, 34
    jbe .ub_draw
    add esi, edx
    sub esi, 34
    mov edx, 34
.ub_draw:
    mov edi, COL_BLACK
    call gfx_draw_string
    cmp byte [web_url_focus], 1
    jne .ub_noc
    cmp byte [web_edit_mode], 0
    jne .ub_noc
    cmp dword [cur_win_active], 1
    jne .ub_noc
    cmp byte [cursor_blink], 1
    jne .ub_noc
    lea eax, [eax + edx*8]
    mov ecx, 2
    mov edx, 16
    mov esi, COL_BLACK
    call gfx_fill_rect
.ub_noc:

    mov eax, 368
    mov ebx, 4
    mov ecx, 22
    mov esi, str_wb_clr
    call diag_draw_btn

    mov eax, 394
    mov ebx, 4
    mov ecx, 32
    mov esi, str_wb_go
    call diag_draw_btn

    mov eax, 430
    mov ebx, 4
    mov ecx, 22
    mov esi, str_wb_star
    call diag_draw_btn

    mov eax, 456
    mov ebx, 4
    mov ecx, 40
    mov esi, str_wb_bkm
    call diag_draw_btn

    mov eax, 500
    mov ebx, 4
    mov ecx, 38
    mov esi, str_wb_img_on
    cmp byte [web_img_enabled], 1
    je .ig_b
    mov esi, str_wb_img_off
.ig_b:
    call diag_draw_btn

    mov eax, 542
    mov ebx, 4
    mov ecx, 48
    mov esi, str_wb_html
    cmp byte [web_edit_mode], 1
    jne .md_btn
    mov esi, str_wb_view
.md_btn:
    call diag_draw_btn

    mov eax, 594
    mov ebx, 4
    mov ecx, 32
    mov esi, str_wb_up
    call diag_draw_btn

    mov eax, 630
    mov ebx, 4
    mov ecx, 32
    mov esi, str_wb_dn
    call diag_draw_btn

    ; Viewport background
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, 32
    mov ecx, [cli_w]
    mov edx, [cli_h]
    sub edx, 52
    mov [web_vp_x], eax
    mov [web_vp_y], ebx
    mov [web_vp_w], ecx
    mov [web_vp_h], edx
    mov esi, [thm_panel_bg]
    call gfx_fill_rect

    ; Set viewport clip rect for crunchy scaled text & ARGB image blits!
    mov eax, [web_vp_x]
    mov ebx, [web_vp_y]
    mov ecx, [web_vp_x]
    add ecx, [web_vp_w]
    sub ecx, 12
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    call gfx_set_clip

    cmp byte [web_edit_mode], 1
    je .draw_raw_editor
    call web_render_html
    call web_draw_scrollbar
    jmp .draw_status

.draw_raw_editor:
    mov eax, [web_vp_x]
    add eax, 8
    mov ebx, [web_vp_y]
    add ebx, 6
    mov [wb_cx], eax
    mov [wb_cy], ebx
    mov esi, [html_body_ptr]
    mov edx, [web_vp_x]
    add edx, [web_vp_w]
    sub edx, 20
.ed_loop:
    mov al, [esi]
    test al, al
    jz .draw_status
    cmp al, 10
    je .ed_nl
    cmp al, 13
    je .ed_next
    push esi
    movzx ecx, al
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov esi, [web_vp_y]
    add esi, [web_vp_h]
    sub esi, 16
    cmp ebx, esi
    pop esi
    ja .draw_status
    push esi
    mov esi, 0x0050E890
    cmp byte [theme_id], 1
    jne .ed_col
    mov esi, COL_BLACK
.ed_col:
    call gfx_draw_char
    pop esi
    add dword [wb_cx], 8
    cmp [wb_cx], edx
    jl .ed_next
.ed_nl:
    mov eax, [web_vp_x]
    add eax, 8
    mov [wb_cx], eax
    add dword [wb_cy], 16
.ed_next:
    inc esi
    jmp .ed_loop

.draw_status:
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, 20
    mov ecx, [cli_w]
    mov edx, 20
    mov esi, [thm_frame]
    call gfx_fill_rect
    mov esi, COL_BLACK
    call gfx_hline

    add eax, 6
    add ebx, 2
    ; Show hovered link URL preview if hovering over a link!
    mov ecx, [web_hover_idx]
    test ecx, ecx
    js .st_title
    cmp ecx, [web_link_cnt]
    jae .st_title
    imul esi, ecx, WEB_LINK_SZ
    add esi, web_links
    mov edx, [esi + 16]
    mov ecx, [esi + 20]
    cmp ecx, 28
    jbe .hv_ok
    mov ecx, 28
.hv_ok:
    mov edi, web_hover_buf
    mov byte [edi], '-'
    mov byte [edi + 1], '>'
    mov byte [edi + 2], ' '
    add edi, 3
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    mov esi, web_hover_buf
    mov edi, COL_NAVY
    call gfx_draw_string
    jmp .st_after_t
.st_title:
    mov esi, web_page_title
    mov edi, COL_BLACK
    call gfx_draw_string
.st_after_t:

    ; Image count badge (e.g. IMG:3)
    cmp dword [web_img_loaded_cnt], 0
    je .no_ic
    mov eax, [cli_x]
    add eax, 240
    mov esi, str_wb_img_pfx
    mov edi, 0x00004080
    call gfx_draw_string
    add eax, 32
    push eax
    mov eax, [web_img_loaded_cnt]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x00004080
    call gfx_draw_string
.no_ic:
    cmp byte [web_cur_tls], 1
    jne .no_lock
    mov eax, [cli_x]
    add eax, 296
    mov esi, str_wb_tls_badge
    mov edi, 0x00006020
    call gfx_draw_string
.no_lock:
    mov eax, [cli_x]
    add eax, 372
    mov esi, http_status_str
    mov edi, COL_NAVY
    call gfx_draw_string

    popad
    ret

web_draw_scrollbar:
    pushad
    mov eax, [web_vp_x]
    add eax, [web_vp_w]
    sub eax, 10
    mov ebx, [web_vp_y]
    mov ecx, 10
    mov edx, [web_vp_h]
    mov esi, 0x000D1B28
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_vline

    ; Proportional thumb
    mov ecx, [web_vp_h]
    mov edx, [web_content_h]
    cmp edx, ecx
    jbe .full_thumb
    ; thumb_h = max(20, vp_h * vp_h / content_h)
    mov eax, ecx
    imul eax, ecx
    xor edx, edx
    div dword [web_content_h]
    cmp eax, 20
    jae .th_min
    mov eax, 20
.th_min:
    mov [wb_thumb_h], eax
    ; thumb_y = vp_y + scroll_y * (vp_h - thumb_h) / (content_h - vp_h)
    mov eax, [web_scroll_y]
    mov ebx, ecx
    sub ebx, [wb_thumb_h]
    imul eax, ebx
    mov ebx, [web_content_h]
    sub ebx, ecx
    test ebx, ebx
    jz .full_thumb
    xor edx, edx
    div ebx
    mov ebx, [web_vp_y]
    add ebx, eax
    mov edx, [wb_thumb_h]
    jmp .draw_th
.full_thumb:
    mov ebx, [web_vp_y]
    mov edx, [web_vp_h]
.draw_th:
    mov eax, [web_vp_x]
    add eax, [web_vp_w]
    sub eax, 8
    mov ecx, 6
    mov esi, [thm_accent]
    call gfx_fill_rect
    popad
    ret

; ----------------------------------------------------------------------------
; web_render_html: Rich Crunchy Pure-Assembly HTML Layout & Renderer (v0.9)
; ----------------------------------------------------------------------------
web_render_html:
    pushad
    mov dword [web_link_cnt], 0
    mov eax, [web_vp_x]
    add eax, 10
    mov [wb_left], eax
    mov [wb_cx], eax
    mov eax, [web_vp_x]
    add eax, [web_vp_w]
    sub eax, 20
    mov [wb_right], eax
    mov eax, [web_vp_y]
    add eax, 8
    mov [wb_start_y], eax
    sub eax, [web_scroll_y]
    mov [wb_cy], eax

    mov byte [wb_bold], 0
    mov byte [wb_italic], 0
    mov byte [wb_under], 0
    mov byte [wb_strike], 0
    mov byte [wb_mark], 0
    mov byte [wb_small], 0
    mov byte [wb_link], 0
    mov byte [wb_code], 0
    mov byte [wb_pre], 0
    mov byte [wb_quote], 0
    mov byte [wb_th], 0
    mov byte [wb_hlevel], 0
    mov byte [wb_fsize], 0
    mov byte [wb_in_head], 0
    mov byte [wb_in_style], 0
    mov byte [wb_in_script], 0
    mov byte [wb_center], 0
    mov byte [wb_in_table], 0
    mov byte [wb_in_cell], 0
    mov dword [wb_ol_num], 0
    mov dword [wb_tbl_cols], 0
    mov dword [wb_tbl_col], 0
    mov dword [wb_col_sp], 0
    mov dword [wb_hide_depth], 0
    mov dword [wb_page_fg], 0
    mov dword [wb_page_link], 0
    mov byte [wb_last_sp], 1
    mov byte [wb_at_line_start], 1
    mov dword [wb_line_h], 18
    mov dword [wb_link_slot], 0
    mov dword [wb_cur_href], 0
    mov dword [wb_cur_hlen], 0
    mov byte [wb_line_centered], 0
    mov eax, [wb_left]
    mov [wb_tbl_outer_l], eax
    mov eax, [wb_right]
    mov [wb_tbl_outer_r], eax

    mov esi, [html_body_ptr]
    test esi, esi
    jz .done

.loop:
    mov al, [esi]
    test al, al
    jz .done

    ; HTML comment <!-- ... -->
    cmp al, '<'
    jne .not_tag
    cmp byte [esi + 1], '!'
    jne .handle_tag
    cmp byte [esi + 2], '-'
    jne .handle_tag
    cmp byte [esi + 3], '-'
    jne .handle_tag
    add esi, 4
.sk_cmt:
    cmp byte [esi], 0
    je .done
    cmp byte [esi], '-'
    jne .sk_cn
    cmp byte [esi + 1], '-'
    jne .sk_cn
    cmp byte [esi + 2], '>'
    jne .sk_cn
    add esi, 3
    jmp .loop
.sk_cn:
    inc esi
    jmp .sk_cmt

.not_tag:
    ; Skip inside head/style/script or display:none element
    cmp byte [wb_in_head], 0
    jne .next_ch
    cmp byte [wb_in_style], 0
    jne .next_ch
    cmp byte [wb_in_script], 0
    jne .next_ch
    cmp dword [wb_hide_depth], 0
    jne .next_ch

    cmp al, ' '
    je .ws
    cmp al, 10
    je .pre_nl
    cmp al, 13
    je .next_ch
    cmp al, 9
    je .ws

    ; UTF-8 multi-byte transliteration (zero mojibake!)
    test al, 0x80
    jz .chk_ent
    call web_decode_utf8
    jmp .emit

.chk_ent:
    cmp al, '&'
    jne .emit
    call web_decode_entity
    jmp .emit

.pre_nl:
    cmp byte [wb_pre], 1
    jne .ws
    call web_newline
    jmp .next_ch

.ws:
    cmp byte [wb_pre], 1
    je .emit_sp
    cmp byte [wb_last_sp], 1
    je .next_ch
.emit_sp:
    mov byte [wb_last_sp], 1
    mov al, ' '
    jmp .emit_al

.emit:
    ; Word-boundary wrap check when starting a new word
    cmp byte [wb_last_sp], 1
    jne .no_wrap_chk
    cmp byte [wb_pre], 1
    je .no_wrap_chk
    mov ecx, [wb_cx]
    cmp ecx, [wb_left]
    jle .no_wrap_chk
    push eax
    call web_measure_word_px            ; EAX = word width in px
    mov edx, eax
    pop eax
    add edx, [wb_cx]
    cmp edx, [wb_right]
    jle .no_wrap_chk
    call web_newline
.no_wrap_chk:
    mov byte [wb_last_sp], 0
    mov byte [wb_at_line_start], 0
.emit_al:
    ; Center new line if wb_center > 0 and not yet centered
    cmp byte [wb_center], 0
    je .chk_adv
    cmp byte [wb_line_centered], 1
    je .chk_adv
    mov ecx, [wb_cx]
    cmp ecx, [wb_left]
    jne .chk_adv
    mov byte [wb_line_centered], 1
    call web_center_current_line

.chk_adv:
    ; Determine char advance & line height (16px for 2X H1 / big font, 8px normal)
    call web_char_metrics               ; EBX = char_adv, EDX = line_h
    cmp edx, [wb_line_h]
    jbe .lh_ok
    mov [wb_line_h], edx
.lh_ok:
    mov edx, [wb_cx]
    add edx, ebx
    cmp edx, [wb_right]
    jle .pos_ok
    call web_newline
    call web_char_metrics
.pos_ok:
    push esi
    push eax
    push ebx
    ; Check vertical visibility (skip draw if completely outside viewport)
    mov edx, [wb_cy]
    add edx, [wb_line_h]
    cmp edx, [web_vp_y]
    jl .skip_draw
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp [wb_cy], edx
    jge .skip_draw

    ; Optional blockquote accent bar & subtle tinted background
    cmp byte [wb_quote], 0
    je .no_bq_bg
    push eax
    mov eax, [wb_left]
    sub eax, 10
    mov ebx, [wb_cy]
    mov ecx, 3
    mov edx, [wb_line_h]
    mov esi, [thm_accent]
    call gfx_fill_rect
    pop eax
.no_bq_bg:

    ; Optional <mark> or <code> pill background
    cmp byte [wb_mark], 1
    jne .chk_cd_bg
    push eax
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov ecx, [wb_char_adv]
    mov edx, 16
    mov esi, 0x00FFD040
    call gfx_fill_rect
    pop eax
    jmp .pick_c
.chk_cd_bg:
    cmp byte [wb_code], 1
    jne .pick_c
    cmp byte [theme_id], 0
    jne .pick_c
    push eax
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov ecx, [wb_char_adv]
    mov edx, 16
    mov esi, 0x000A1B24
    call gfx_fill_rect
    pop eax

.pick_c:
    call web_pick_style_color           ; EDI = fg, EDX = GFX_ST_* flags
    mov cl, al
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov esi, edi
    call gfx_draw_char_styled

    ; Underline (<a> or <u>)
    cmp byte [wb_link], 1
    je .do_ul
    cmp byte [wb_under], 1
    jne .chk_st
.do_ul:
    push eax
    push ebx
    add ebx, 15
    test dword [wb_cur_flags], GFX_ST_2X
    jz .ul1
    add ebx, 15
.ul1:
    mov ecx, [wb_char_adv]
    call gfx_hline
    pop ebx
    pop eax
.chk_st:
    ; Strikethrough (<s>/<del>/<strike>)
    cmp byte [wb_strike], 1
    jne .chk_lhbox
    push eax
    push ebx
    add ebx, 8
    mov ecx, [wb_char_adv]
    call gfx_hline
    pop ebx
    pop eax
.chk_lhbox:
    ; Extend active link hitbox right edge
    cmp byte [wb_link], 1
    jne .skip_draw
    cmp dword [wb_link_slot], 0
    je .skip_draw
    mov esi, [wb_link_slot]
    mov edx, [wb_cx]
    add edx, [wb_char_adv]
    cmp edx, [esi + 8]
    jle .skip_draw
    mov [esi + 8], edx

.skip_draw:
    pop ebx
    pop eax
    pop esi
    add [wb_cx], ebx
.next_ch:
    inc esi
    jmp .loop

; ----------------------------------------------------------------------------
; Tag Dispatch
; ----------------------------------------------------------------------------
.handle_tag:
    inc esi
    xor dl, dl
    cmp byte [esi], '/'
    jne .tag_open
    mov dl, 1
    inc esi
.tag_open:
    mov edi, str_tg_head
    call tag_match_ci
    jc .t_head
    mov edi, str_tg_style
    call tag_match_ci
    jc .t_style
    mov edi, str_tg_script
    call tag_match_ci
    jc .t_script
    cmp byte [wb_in_head], 0
    jne .skip_tag_end
    cmp byte [wb_in_style], 0
    jne .skip_tag_end
    cmp byte [wb_in_script], 0
    jne .skip_tag_end

    ; Track display:none nesting depth if currently hidden
    cmp dword [wb_hide_depth], 0
    je .not_hidden_tag
    test dl, dl
    jz .h_open
    dec dword [wb_hide_depth]
    jmp .skip_tag_end
.h_open:
    ; Void tags don't increment hide depth
    mov edi, str_tg_br
    call tag_match_ci
    jc .skip_tag_end
    mov edi, str_tg_hr
    call tag_match_ci
    jc .skip_tag_end
    mov edi, str_tg_img
    call tag_match_ci
    jc .skip_tag_end
    mov edi, str_tg_input
    call tag_match_ci
    jc .skip_tag_end
    inc dword [wb_hide_depth]
    jmp .skip_tag_end
.not_hidden_tag:

    ; Check inline style="display:none" or matching CSS rule display:none on open tags
    test dl, dl
    jnz .dispatch_tag
    call web_check_display_none
    jnc .dispatch_tag
    mov dword [wb_hide_depth], 1
    jmp .skip_tag_end

.dispatch_tag:
    mov edi, str_tg_body
    call tag_match_ci
    jc .t_body
    mov edi, str_tg_h1
    call tag_match_ci
    jc .t_h1
    mov edi, str_tg_h2
    call tag_match_ci
    jc .t_h2
    mov edi, str_tg_h3
    call tag_match_ci
    jc .t_h3
    mov edi, str_tg_h4
    call tag_match_ci
    jc .t_h3
    mov edi, str_tg_p
    call tag_match_ci
    jc .t_block
    mov edi, str_tg_div
    call tag_match_ci
    jc .t_block
    mov edi, str_tg_center
    call tag_match_ci
    jc .t_center
    mov edi, str_tg_br
    call tag_match_ci
    jc .t_br
    mov edi, str_tg_hr
    call tag_match_ci
    jc .t_hr
    mov edi, str_tg_ul
    call tag_match_ci
    jc .t_ul
    mov edi, str_tg_ol
    call tag_match_ci
    jc .t_ol
    mov edi, str_tg_li
    call tag_match_ci
    jc .t_li
    mov edi, str_tg_bq
    call tag_match_ci
    jc .t_bq
    mov edi, str_tg_table
    call tag_match_ci
    jc .t_table
    mov edi, str_tg_tr
    call tag_match_ci
    jc .t_tr
    mov edi, str_tg_th
    call tag_match_ci
    jc .t_th
    mov edi, str_tg_td
    call tag_match_ci
    jc .t_td
    mov edi, str_tg_form
    call tag_match_ci
    jc .t_form
    mov edi, str_tg_input
    call tag_match_ci
    jc .t_input
    mov edi, str_tg_button
    call tag_match_ci
    jc .t_button
    mov edi, str_tg_img
    call tag_match_ci
    jc .t_img
    mov edi, str_tg_font
    call tag_match_ci
    jc .t_font
    mov edi, str_tg_b
    call tag_match_ci
    jc .t_bold
    mov edi, str_tg_strong
    call tag_match_ci
    jc .t_bold
    mov edi, str_tg_i
    call tag_match_ci
    jc .t_italic
    mov edi, str_tg_em
    call tag_match_ci
    jc .t_italic
    mov edi, str_tg_u
    call tag_match_ci
    jc .t_under
    mov edi, str_tg_s
    call tag_match_ci
    jc .t_strike
    mov edi, str_tg_del
    call tag_match_ci
    jc .t_strike
    mov edi, str_tg_mark
    call tag_match_ci
    jc .t_mark
    mov edi, str_tg_small
    call tag_match_ci
    jc .t_small
    mov edi, str_tg_a
    call tag_match_ci
    jc .t_link
    mov edi, str_tg_code
    call tag_match_ci
    jc .t_code
    mov edi, str_tg_pre
    call tag_match_ci
    jc .t_pre
    jmp .skip_tag_end

.t_head:
    mov byte [wb_in_head], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_in_head], 0
    jmp .skip_tag_end
.t_style:
    mov byte [wb_in_style], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_in_style], 0
    jmp .skip_tag_end
.t_script:
    mov byte [wb_in_script], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_in_script], 0
    jmp .skip_tag_end

.t_body:
    test dl, dl
    jnz .skip_tag_end
    mov edi, str_attr_text
    call web_get_attr
    jnc .bd_lnk
    call web_parse_color
    jnc .bd_lnk
    mov [wb_page_fg], eax
.bd_lnk:
    mov edi, str_attr_link
    call web_get_attr
    jnc .skip_tag_end
    call web_parse_color
    jnc .skip_tag_end
    mov [wb_page_link], eax
    jmp .skip_tag_end

.t_center:
    call web_newline
    test dl, dl
    jnz .c_off
    inc byte [wb_center]
    jmp .skip_tag_end
.c_off:
    cmp byte [wb_center], 0
    je .skip_tag_end
    dec byte [wb_center]
    jmp .skip_tag_end

.t_h1:
    call web_newline
    test dl, dl
    jnz .h1_close
    mov byte [wb_hlevel], 1
    mov dword [wb_line_h], 36
    jmp .skip_tag_end
.h1_close:
    mov byte [wb_hlevel], 0
    call web_newline
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .h1_p
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .h1_p
    push esi
    mov eax, [wb_left]
    mov ecx, [wb_right]
    sub ecx, eax
    mov esi, [thm_accent]
    call gfx_hline
    pop esi
.h1_p:
    add dword [wb_cy], 6
    jmp .skip_tag_end

.t_h2:
    call web_newline
    test dl, dl
    jnz .h2_c
    mov byte [wb_hlevel], 2
    mov dword [wb_line_h], 22
    jmp .skip_tag_end
.h2_c:
    mov byte [wb_hlevel], 0
    call web_newline
    jmp .skip_tag_end

.t_h3:
    call web_newline
    test dl, dl
    jnz .h3_c
    mov byte [wb_hlevel], 3
    mov dword [wb_line_h], 20
    jmp .skip_tag_end
.h3_c:
    mov byte [wb_hlevel], 0
    call web_newline
    jmp .skip_tag_end

.t_block:
    call web_newline
    test dl, dl
    jz .skip_tag_end
    add dword [wb_cy], 4
    jmp .skip_tag_end

.t_br:
    ; Explicit <br> always advances vertically even on an empty line
    push eax
    mov eax, [wb_left]
    mov [wb_cx], eax
    mov eax, [wb_line_h]
    add [wb_cy], eax
    mov dword [wb_line_h], 18
    mov byte [wb_last_sp], 1
    mov byte [wb_at_line_start], 1
    mov byte [wb_line_centered], 0
    pop eax
    jmp .skip_tag_end

.t_hr:
    call web_newline
    mov ebx, [wb_cy]
    add ebx, 4
    cmp ebx, [web_vp_y]
    jl .hr_d
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .hr_d
    push esi
    mov eax, [wb_left]
    mov ecx, [wb_right]
    sub ecx, eax
    mov esi, [thm_grid_line]
    call gfx_hline
    pop esi
.hr_d:
    add dword [wb_cy], 12
    jmp .skip_tag_end

.t_ul:
    call web_newline
    mov dword [wb_ol_num], 0
    jmp .skip_tag_end
.t_ol:
    call web_newline
    test dl, dl
    jnz .ol_off
    mov dword [wb_ol_num], 1
    jmp .skip_tag_end
.ol_off:
    mov dword [wb_ol_num], 0
    jmp .skip_tag_end

.t_li:
    test dl, dl
    jnz .skip_tag_end
    call web_newline
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .li_adv
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    sub edx, 16
    cmp ebx, edx
    jg .li_adv
    push esi
    cmp dword [wb_ol_num], 0
    jne .li_num
    mov eax, [wb_left]
    add eax, 8
    add ebx, 5
    mov ecx, 5
    mov edx, 5
    mov esi, 0x00FF2090
    call gfx_fill_rect
    pop esi
    jmp .li_adv
.li_num:
    mov eax, [wb_ol_num]
    mov edi, num_buf
    call fmt_dec
    mov eax, [wb_left]
    add eax, 4
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    inc dword [wb_ol_num]
    pop esi
.li_adv:
    mov eax, [wb_left]
    add eax, 24
    mov [wb_cx], eax
    mov byte [wb_last_sp], 1
    jmp .skip_tag_end

.t_bq:
    call web_newline
    test dl, dl
    jnz .bq_off
    inc byte [wb_quote]
    add dword [wb_left], 16
    mov eax, [wb_left]
    mov [wb_cx], eax
    jmp .skip_tag_end
.bq_off:
    cmp byte [wb_quote], 0
    je .skip_tag_end
    dec byte [wb_quote]
    sub dword [wb_left], 16
    mov eax, [wb_left]
    mov [wb_cx], eax
    jmp .skip_tag_end

.t_table:
    call web_newline
    test dl, dl
    jnz .tb_off
    cmp byte [wb_in_table], 1
    je .skip_tag_end
    mov byte [wb_in_table], 1
    mov byte [wb_in_cell], 0
    mov dword [wb_tbl_row_idx], 0
    mov eax, [wb_left]
    mov [wb_tbl_outer_l], eax
    mov eax, [wb_right]
    mov [wb_tbl_outer_r], eax
    call web_calc_table_cols
    jmp .skip_tag_end
.tb_off:
    cmp byte [wb_in_table], 0
    je .skip_tag_end
    call web_table_close_row
    mov eax, [wb_tbl_outer_l]
    mov [wb_left], eax
    mov [wb_cx], eax
    mov eax, [wb_tbl_outer_r]
    mov [wb_right], eax
    mov byte [wb_in_table], 0
    mov byte [wb_in_cell], 0
    add dword [wb_cy], 4
    mov byte [wb_at_line_start], 1
    jmp .skip_tag_end

.t_tr:
    cmp byte [wb_in_table], 1
    jne .skip_tag_end
    test dl, dl
    jnz .tr_close
    ; Auto-close previous row if </tr> was omitted
    cmp byte [wb_in_cell], 1
    jne .tr_start
    call web_table_close_row
.tr_start:
    mov eax, [wb_cy]
    mov [wb_row_top_y], eax
    add eax, 18
    mov [wb_row_max_y], eax
    mov dword [wb_tbl_col], 0
    inc dword [wb_tbl_row_idx]
    jmp .skip_tag_end
.tr_close:
    call web_table_close_row
    jmp .skip_tag_end

.t_th:
    test dl, dl
    jnz .th_off
    mov byte [wb_th], 1
    jmp .cell_snap
.th_off:
    mov byte [wb_th], 0
    jmp .skip_tag_end
.t_td:
    test dl, dl
    jnz .skip_tag_end
.cell_snap:
    cmp byte [wb_in_table], 1
    jne .skip_tag_end
    ; Finalize previous cell's height before switching to next column
    cmp byte [wb_in_cell], 1
    jne .cs_no_prev
    mov eax, [wb_cy]
    add eax, [wb_line_h]
    cmp eax, [wb_row_max_y]
    jbe .cs_no_prev
    mov [wb_row_max_y], eax
.cs_no_prev:
    mov eax, [wb_tbl_col]
    cmp eax, 6
    jae .cs_nx
    mov ebx, [wb_tbl_x + eax*4]
    mov ecx, [wb_tbl_w + eax*4]
    lea edx, [ebx + 4]
    mov [wb_left], edx
    mov [wb_cx], edx
    lea edx, [ebx + ecx - 4]
    cmp edx, [wb_left]
    ja .cs_rok
    mov edx, [wb_left]
    add edx, 24
.cs_rok:
    mov [wb_right], edx
    mov edx, [wb_row_top_y]
    mov [wb_cy], edx
    mov dword [wb_line_h], 18
    mov byte [wb_in_cell], 1
    mov byte [wb_at_line_start], 1
    ; Draw subtle tinted header bar for <th> cells
    cmp byte [wb_th], 1
    jne .cs_pad
    cmp edx, [web_vp_y]
    jl .cs_pad
    push esi
    mov esi, [web_vp_y]
    add esi, [web_vp_h]
    cmp edx, esi
    pop esi
    jge .cs_pad
    push esi
    mov eax, ebx
    mov ebx, edx
    mov edx, 20
    mov esi, 0x00102838
    cmp byte [theme_id], 1
    jne .th_bg
    mov esi, 0x00D8E4F0
.th_bg:
    call gfx_fill_rect
    pop esi
.cs_pad:
    inc dword [wb_tbl_col]
.cs_nx:
    mov byte [wb_last_sp], 1
    jmp .skip_tag_end

.t_font:
    test dl, dl
    jnz .font_close
    mov edi, str_attr_color
    call web_get_attr
    jnc .f_sz
    call web_parse_color
    jnc .f_sz
    call web_col_push
.f_sz:
    mov edi, str_attr_size
    call web_get_attr
    jnc .skip_tag_end
    mov al, [edx]
    cmp al, '6'
    jb .skip_tag_end
    mov byte [wb_fsize], 2
    mov dword [wb_line_h], 36
    jmp .skip_tag_end
.font_close:
    call web_col_pop
    mov byte [wb_fsize], 0
    jmp .skip_tag_end

.t_bold:
    mov byte [wb_bold], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_bold], 0
    jmp .skip_tag_end
.t_italic:
    mov byte [wb_italic], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_italic], 0
    jmp .skip_tag_end
.t_under:
    mov byte [wb_under], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_under], 0
    jmp .skip_tag_end
.t_strike:
    mov byte [wb_strike], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_strike], 0
    jmp .skip_tag_end
.t_mark:
    mov byte [wb_mark], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_mark], 0
    jmp .skip_tag_end
.t_small:
    mov byte [wb_small], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_small], 0
    jmp .skip_tag_end
.t_code:
    mov byte [wb_code], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_code], 0
    jmp .skip_tag_end
.t_pre:
    call web_newline
    test dl, dl
    jnz .pr_off
    mov byte [wb_pre], 1
    mov byte [wb_code], 1
    jmp .skip_tag_end
.pr_off:
    mov byte [wb_pre], 0
    mov byte [wb_code], 0
    jmp .skip_tag_end

.t_link:
    test dl, dl
    jnz .link_close
    mov byte [wb_link], 1
    mov dword [wb_link_slot], 0
    mov edi, str_attr_href
    call web_get_attr
    jnc .skip_tag_end
    mov [wb_cur_href], edx
    mov [wb_cur_hlen], ecx
    call web_alloc_link_slot
    jmp .skip_tag_end
.link_close:
    mov byte [wb_link], 0
    mov dword [wb_link_slot], 0
    jmp .skip_tag_end

.t_form:
    test dl, dl
    jnz .skip_tag_end
    mov byte [web_form_method], 0
    mov dword [web_hidden_cnt], 0
    mov byte [web_form_is_pwd], 0
    mov byte [web_fchk_present], 0
    mov byte [web_form_action], 0
    mov edi, str_attr_action
    call web_get_attr
    jnc .fm_meth
    push esi
    mov esi, edx
    mov edi, web_form_action
    cmp ecx, 250
    jbe .fa_ok
    mov ecx, 250
.fa_ok:
    rep movsb
    mov byte [edi], 0
    pop esi
.fm_meth:
    mov edi, str_attr_method
    call web_get_attr
    jnc .skip_tag_end
    push esi
    mov esi, edx
    mov edi, str_val_post
    call str_prefix_ci
    pop esi
    jnc .skip_tag_end
    mov byte [web_form_method], 1
    jmp .skip_tag_end

.t_input:
    test dl, dl
    jnz .skip_tag_end
    mov byte [web_cur_inp_pwd], 0
    mov edi, str_attr_type
    call web_get_attr
    jnc .inp_text
    push esi
    mov esi, edx
    mov edi, str_val_submit
    call str_prefix_ci
    pop esi
    jc .inp_submit
    push esi
    mov esi, edx
    mov edi, str_val_hidden
    call str_prefix_ci
    pop esi
    jc .inp_hidden
    push esi
    mov esi, edx
    mov edi, str_val_password
    call str_prefix_ci
    pop esi
    jc .inp_pwd
    push esi
    mov esi, edx
    mov edi, str_val_checkbox
    call str_prefix_ci
    pop esi
    jc .inp_checkbox
    jmp .inp_text

.inp_hidden:
    mov eax, [web_hidden_cnt]
    cmp eax, WEB_MAX_HIDDEN
    jae .skip_tag_end
    push esi
    push eax
    mov edi, str_attr_name
    call web_get_attr
    pop eax
    jnc .ih_pop
    mov edi, eax
    shl edi, 5
    add edi, web_hidden_names
    cmp ecx, 30
    jbe .ihn_ok
    mov ecx, 30
.ihn_ok:
    push eax
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    pop eax
    pop esi
    push esi
    push eax
    mov edi, str_attr_value
    call web_get_attr
    pop eax
    jnc .ih_nov
    mov edi, eax
    shl edi, 6
    add edi, web_hidden_vals
    cmp ecx, 62
    jbe .ihv_ok
    mov ecx, 62
.ihv_ok:
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    jmp .ih_inc
.ih_nov:
    mov edi, eax
    shl edi, 6
    add edi, web_hidden_vals
    mov byte [edi], 0
.ih_inc:
    inc dword [web_hidden_cnt]
.ih_pop:
    pop esi
    jmp .skip_tag_end

.inp_checkbox:
    mov byte [web_fchk_present], 1
    mov edi, str_attr_name
    call web_get_attr
    jnc .cb_draw
    push esi
    mov esi, edx
    mov edi, web_fchk_name
    cmp ecx, 24
    jbe .cbn_ok
    mov ecx, 24
.cbn_ok:
    rep movsb
    mov byte [edi], 0
    pop esi
.cb_draw:
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov [web_fchk_x1], eax
    mov [web_fchk_y1], ebx
    lea edx, [eax + 24]
    mov [web_fchk_x2], edx
    lea edx, [ebx + 18]
    mov [web_fchk_y2], edx
    cmp ebx, [web_vp_y]
    jl .cb_adv
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .cb_adv
    push esi
    mov esi, str_chk_off
    cmp byte [web_fchk_val], 1
    jne .cb_s
    mov esi, str_chk_on
.cb_s:
    mov edi, [thm_accent]
    call gfx_draw_string
    pop esi
.cb_adv:
    add dword [wb_cx], 28
    jmp .skip_tag_end

.inp_pwd:
    mov byte [web_form_is_pwd], 1
.inp_text:
    mov edi, str_attr_name
    call web_get_attr
    jnc .inp_draw
    push esi
    mov esi, edx
    mov edi, web_form_name
    cmp ecx, 24
    jbe .fn_cp
    mov ecx, 24
.fn_cp:
    rep movsb
    mov byte [edi], 0
    pop esi
.inp_draw:
    mov byte [web_form_present], 1
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov [web_fbox_x1], eax
    mov [web_fbox_y1], ebx
    lea ecx, [eax + 200]
    mov [web_fbox_x2], ecx
    lea edx, [ebx + 22]
    mov [web_fbox_y2], edx
    cmp ebx, [web_vp_y]
    jl .it_adv
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .it_adv
    push esi
    mov ecx, 200
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, [thm_accent]
    cmp byte [web_form_focus], 1
    je .it_o
    mov esi, COL_DKGRAY
.it_o:
    call gfx_rect_outline
    add eax, 4
    add ebx, 3
    cmp byte [web_form_is_pwd], 1
    jne .it_plain
    mov ecx, [web_form_val_len]
    cmp ecx, 23
    jbe .pw_l
    mov ecx, 23
.pw_l:
    push edi
    mov edi, web_pwd_mask
    push ecx
    mov al, '*'
    rep stosb
    mov byte [edi], 0
    pop ecx
    pop edi
    mov esi, web_pwd_mask
    jmp .it_str
.it_plain:
    mov esi, web_form_val
.it_str:
    mov edi, COL_BLACK
    call gfx_draw_string
    pop esi
.it_adv:
    add dword [wb_cx], 208
    cmp dword [wb_line_h], 26
    jae .skip_tag_end
    mov dword [wb_line_h], 26
    jmp .skip_tag_end

.t_button:
    test dl, dl
    jnz .skip_tag_end
    ; Extract inner text of <button>Label</button> into web_sub_lbl
    push esi
.bt_gt:
    mov al, [esi]
    test al, al
    jz .bt_def
    inc esi
    cmp al, '>'
    jne .bt_gt
    mov edi, web_sub_lbl
    mov ecx, 20
.bt_cp:
    mov al, [esi]
    test al, al
    jz .bt_d
    cmp al, '<'
    je .bt_d
    mov [edi], al
    inc esi
    inc edi
    dec ecx
    jnz .bt_cp
.bt_d:
    mov byte [edi], 0
    cmp byte [web_sub_lbl], 0
    jne .bt_ok
.bt_def:
    mov esi, str_inp_go
    mov edi, web_sub_lbl
    call copy_z_adv
    mov byte [edi], 0
.bt_ok:
    mov esi, web_sub_lbl
    call str_len
    pop esi
    jmp .sub_draw_btn

.inp_submit:
    ; Use real value="..." label if present!
    push esi
    mov edi, str_attr_value
    call web_get_attr
    jnc .sub_def
    mov edi, web_sub_lbl
    cmp ecx, 20
    jbe .sl_ok
    mov ecx, 20
.sl_ok:
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    jmp .sub_sz
.sub_def:
    mov esi, str_inp_go
    mov edi, web_sub_lbl
    call copy_z_adv
    mov byte [edi], 0
.sub_sz:
    mov esi, web_sub_lbl
    call str_len
    pop esi
.sub_draw_btn:
    lea ecx, [eax*8 + 20]              ; button width
    mov [wb_btn_w], ecx
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov [web_fbtn_x1], eax
    mov [web_fbtn_y1], ebx
    lea edx, [eax + ecx]
    mov [web_fbtn_x2], edx
    lea edx, [ebx + 22]
    mov [web_fbtn_y2], edx
    cmp ebx, [web_vp_y]
    jl .is_adv
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .is_adv
    push esi
    mov edx, 22
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    add eax, 10
    add ebx, 3
    mov esi, web_sub_lbl
    mov edi, COL_BLACK
    call gfx_draw_string
    pop esi
.is_adv:
    mov ecx, [wb_btn_w]
    add ecx, 8
    add [wb_cx], ecx
    cmp dword [wb_line_h], 26
    jae .skip_tag_end
    mov dword [wb_line_h], 26
    jmp .skip_tag_end

.t_img:
    test dl, dl
    jnz .skip_tag_end
    ; Look up src="..." in image cache
    mov edi, str_attr_src
    call web_get_attr
    jnc .img_alt_card
    push esi
    mov esi, edx
    call web_resolve_url
    mov esi, web_res_url
    call img_cache_find
    pop esi
    jnc .img_alt_card
    cmp byte [edi + IS_OK], 1
    jne .img_alt_card

    ; Decoded image! Blit it with clipping
    push esi
    mov ecx, [edi + IS_W]
    mov edx, [edi + IS_H]
    mov esi, [edi + IS_PIX]
    ; Wrap to new line if doesn't fit remaining row width
    mov eax, [wb_cx]
    add eax, ecx
    cmp eax, [wb_right]
    jle .im_fit
    call web_newline
.im_fit:
    cmp byte [wb_center], 0
    je .im_draw
    cmp byte [wb_line_centered], 1
    je .im_draw
    mov eax, [wb_cx]
    cmp eax, [wb_left]
    jne .im_draw
    mov byte [wb_line_centered], 1
    mov eax, [wb_right]
    sub eax, [wb_left]
    sub eax, ecx
    jle .im_draw
    shr eax, 1
    add eax, [wb_left]
    mov [wb_cx], eax
.im_draw:
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    call gfx_blit_argb_clipped
    ; Update line height if taller than current line
    lea eax, [edx + 4]
    cmp eax, [wb_line_h]
    jbe .im_lh
    mov [wb_line_h], eax
.im_lh:
    add [wb_cx], ecx
    add dword [wb_cx], 6
    pop esi
    jmp .skip_tag_end

.img_alt_card:
    push esi
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .ia_adv
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .ia_adv
    mov ecx, 64
    mov edx, 18
    mov esi, 0x00102030
    call gfx_fill_rect
    mov esi, 0x00FFB800
    call gfx_rect_outline
    add eax, 4
    add ebx, 1
    mov esi, str_img_pfx
    mov edi, 0x00FFB800
    call gfx_draw_string
.ia_adv:
    pop esi
    add dword [wb_cx], 70
    jmp .skip_tag_end

.skip_tag_end:
    mov al, [esi]
    test al, al
    jz .done
    inc esi
    cmp al, '>'
    jne .skip_tag_end
    jmp .loop

.done:
    mov eax, [wb_cy]
    add eax, [wb_line_h]
    sub eax, [wb_start_y]
    add eax, [web_scroll_y]
    mov [web_content_h], eax
    popad
    ret

; ----------------------------------------------------------------------------
; Layout & Typography Helpers
; ----------------------------------------------------------------------------
web_newline:
    push eax
    ; Margin collapsing: skip advancing if already at an empty line start
    mov eax, [wb_cx]
    cmp eax, [wb_left]
    jne .adv
    cmp byte [wb_at_line_start], 1
    je .d
.adv:
    mov eax, [wb_left]
    mov [wb_cx], eax
    mov eax, [wb_line_h]
    add [wb_cy], eax
    mov dword [wb_line_h], 18
    mov byte [wb_last_sp], 1
    mov byte [wb_at_line_start], 1
    mov byte [wb_line_centered], 0
    ; Continue active <a> hitbox on new line
    cmp byte [wb_link], 1
    jne .d
    call web_alloc_link_slot
.d:
    pop eax
    ret

; Finalize active table row: compute max cell Y, draw full-height dividers, restore bounds
web_table_close_row:
    pushad
    mov eax, [wb_cy]
    add eax, [wb_line_h]
    cmp eax, [wb_row_max_y]
    jbe .rm_ok
    mov [wb_row_max_y], eax
.rm_ok:
    mov esi, [wb_row_top_y]
    mov edi, [wb_row_max_y]
    add edi, 2                          ; bottom Y of row
    ; Draw vertical dividers between columns if row is visible
    cmp edi, [web_vp_y]
    jl .no_div
    mov eax, [web_vp_y]
    add eax, [web_vp_h]
    cmp esi, eax
    jge .no_div
    mov ecx, 1
.vd_l:
    cmp ecx, [wb_tbl_cols]
    jae .h_div
    mov eax, [wb_tbl_x + ecx*4]
    mov ebx, esi
    mov edx, edi
    sub edx, esi
    push esi
    mov esi, [thm_grid_line]
    call gfx_vline
    pop esi
    inc ecx
    jmp .vd_l
.h_div:
    mov eax, [wb_tbl_outer_l]
    mov ebx, edi
    mov ecx, [wb_tbl_outer_r]
    sub ecx, eax
    mov esi, [thm_grid_line]
    call gfx_hline
.no_div:
    mov [wb_cy], edi
    mov dword [wb_line_h], 18
    mov eax, [wb_tbl_outer_l]
    mov [wb_left], eax
    mov [wb_cx], eax
    mov eax, [wb_tbl_outer_r]
    mov [wb_right], eax
    mov byte [wb_in_cell], 0
    mov byte [wb_at_line_start], 1
    mov byte [wb_th], 0
    popad
    ret

; Dillo-style mini CSS parser: scans <style>...</style> for simple selector { display:none } rules
web_parse_css_blocks:
    pushad
    mov dword [css_rule_cnt], 0
    mov esi, [html_body_ptr]
    test esi, esi
    jz .done
.find_st:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '<'
    jne .fnx
    inc esi
    mov edi, str_tg_style
    call tag_match_ci
    jnc .find_st
.skip_gt:
    lodsb
    test al, al
    jz .done
    cmp al, '>'
    jne .skip_gt
    ; Parse rules inside <style> until </style>
.rule_l:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '<'
    jne .skip_ws
    cmp byte [esi + 1], '/'
    je .find_st
    inc esi
    jmp .rule_l
.skip_ws:
    cmp al, ' '
    je .sw_n
    cmp al, 9
    je .sw_n
    cmp al, 10
    je .sw_n
    cmp al, 13
    jne .got_sel
.sw_n:
    inc esi
    jmp .rule_l
.got_sel:
    ; Selector kind: '.' = class (2), '#' = id (3), else tag (1)
    mov byte [css_tmp_kind], 1
    cmp al, '.'
    jne .chk_id
    mov byte [css_tmp_kind], 2
    inc esi
    jmp .cp_sel
.chk_id:
    cmp al, '#'
    jne .cp_sel
    mov byte [css_tmp_kind], 3
    inc esi
.cp_sel:
    mov edi, css_tmp_name
    mov ecx, 26
.cs_l:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '{'
    je .cs_d
    cmp al, ' '
    je .cs_d
    cmp al, ','
    je .cs_d
    cmp al, ':'
    je .cs_d
    mov [edi], al
    inc esi
    inc edi
    dec ecx
    jnz .cs_l
.cs_d:
    mov byte [edi], 0
.find_brace:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '<'
    je .find_st
    inc esi
    cmp al, '{'
    jne .find_brace
    ; Scan declaration block for "display:none" / "display: none"
    xor bl, bl                          ; flags
.dec_l:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '<'
    je .find_st
    cmp al, '}'
    je .dec_end
    mov edi, str_css_disp
    call str_prefix_ci
    jnc .dec_nx
    add esi, 7
.ds_sp:
    mov al, [esi]
    cmp al, ' '
    je .ds_a
    cmp al, ':'
    je .ds_a
    cmp al, 9
    jne .ds_chk
.ds_a:
    inc esi
    jmp .ds_sp
.ds_chk:
    mov edi, str_css_none
    call str_prefix_ci
    jnc .dec_nx
    or bl, 1                            ; bit 0 = display:none
.dec_nx:
    inc esi
    jmp .dec_l
.dec_end:
    inc esi
    test bl, bl
    jz .rule_l
    mov ecx, [css_rule_cnt]
    cmp ecx, CSS_MAX_RULES
    jae .rule_l
    imul edi, ecx, CSS_RULE_SZ
    add edi, css_rules
    mov al, [css_tmp_kind]
    mov [edi + 0], al
    mov [edi + 1], bl
    push esi
    mov esi, css_tmp_name
    add edi, 12
    call copy_z_adv
    mov byte [edi], 0
    pop esi
    inc dword [css_rule_cnt]
    jmp .rule_l
.fnx:
    inc esi
    jmp .find_st
.done:
    popad
    ret

; Check if current open tag at ESI has inline style="display:none" or matches a CSS display:none rule
web_check_display_none:
    push eax
    push ebx
    push ecx
    push edx
    push esi
    push edi
    ; 1. Inline style="...display:none..."
    mov edi, str_attr_style
    call web_get_attr
    jnc .chk_class
    push esi
    mov esi, edx
.is_l:
    test ecx, ecx
    jz .is_no
    mov edi, str_css_disp
    call str_prefix_ci
    jnc .is_nx
    add esi, 7
.is_sp:
    mov al, [esi]
    cmp al, ' '
    je .is_sa
    cmp al, ':'
    je .is_sa
    jmp .is_ch
.is_sa:
    inc esi
    jmp .is_sp
.is_ch:
    mov edi, str_css_none
    call str_prefix_ci
    pop esi
    jc .yes
    jmp .chk_class
.is_nx:
    inc esi
    dec ecx
    jmp .is_l
.is_no:
    pop esi

.chk_class:
    ; 2. Match class="..." against parsed CSS rules (kind == 2)
    cmp dword [css_rule_cnt], 0
    je .no
    mov edi, str_attr_class
    call web_get_attr
    jnc .no
    xor ebx, ebx
.cr_l:
    cmp ebx, [css_rule_cnt]
    jae .no
    imul eax, ebx, CSS_RULE_SZ
    add eax, css_rules
    cmp byte [eax + 0], 2
    jne .cr_nx
    test byte [eax + 1], 1
    jz .cr_nx
    push esi
    push edi
    mov esi, edx
    lea edi, [eax + 12]
    call str_prefix_ci
    pop edi
    pop esi
    jc .yes
.cr_nx:
    inc ebx
    jmp .cr_l
.no:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    clc
    ret
.yes:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    stc
    ret

web_alloc_link_slot:
    push eax
    push ebx
    push edi
    mov eax, [web_link_cnt]
    cmp eax, WEB_MAX_LINKS
    jae .full
    imul edi, eax, WEB_LINK_SZ
    add edi, web_links
    mov ebx, [wb_cx]
    mov [edi + 0], ebx
    mov ebx, [wb_cy]
    mov [edi + 4], ebx
    mov ebx, [wb_cx]
    add ebx, 16
    mov [edi + 8], ebx
    mov ebx, [wb_cy]
    add ebx, 16
    mov [edi + 12], ebx
    mov ebx, [wb_cur_href]
    mov [edi + 16], ebx
    mov ebx, [wb_cur_hlen]
    mov [edi + 20], ebx
    mov [wb_link_slot], edi
    inc dword [web_link_cnt]
.full:
    pop edi
    pop ebx
    pop eax
    ret

; Returns EBX = char_adv (8 or 16), EDX = line_h (18 or 36)
web_char_metrics:
    mov ebx, 8
    mov edx, 18
    cmp byte [wb_hlevel], 1
    je .big
    cmp byte [wb_fsize], 2
    je .big
    cmp byte [wb_hlevel], 2
    je .h2
    jmp .out
.big:
    mov ebx, 16
    mov edx, 36
    jmp .out
.h2:
    mov edx, 22
.out:
    mov [wb_char_adv], ebx
    ret

; Peeks ahead from ESI to measure next word width in pixels -> EAX
web_measure_word_px:
    push ebx
    push ecx
    push edx
    push esi
    call web_char_metrics               ; EBX = char_adv
    xor ecx, ecx
.l:
    mov al, [esi]
    test al, al
    jz .d
    cmp al, ' '
    je .d
    cmp al, 10
    je .d
    cmp al, 13
    je .d
    cmp al, '<'
    je .d
    inc ecx
    cmp ecx, 60
    jae .d
    inc esi
    jmp .l
.d:
    mov eax, ecx
    imul eax, ebx
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; Centers [wb_cx] on current line by peeking visible chars up to <br>/</center>/<h*>/EOS
web_center_current_line:
    pushad
    call web_char_metrics               ; EBX = char_adv
    xor ecx, ecx                        ; visible char count
    mov dl, 0                           ; inside tag flag
.scan:
    mov al, [esi]
    test al, al
    jz .calc
    cmp al, '<'
    jne .not_lt
    mov dl, 1
    ; Check closing block / break
    cmp byte [esi + 1], '/'
    je .chk_blk
    cmp word [esi + 1], 'br'
    je .calc
    jmp .nx
.chk_blk:
    cmp byte [esi + 2], 'c'             ; </center>
    je .calc
    cmp byte [esi + 2], 'h'             ; </h1..>
    je .calc
    cmp byte [esi + 2], 'p'             ; </p>
    je .calc
    jmp .nx
.not_lt:
    cmp dl, 1
    jne .vis
    cmp al, '>'
    jne .nx
    xor dl, dl
    jmp .nx
.vis:
    cmp al, 10
    je .nx
    cmp al, 13
    je .nx
    inc ecx
    cmp ecx, 72
    jae .calc
.nx:
    inc esi
    jmp .scan
.calc:
    imul ecx, ebx
    mov eax, [wb_right]
    sub eax, [wb_left]
    sub eax, ecx
    jle .done
    shr eax, 1
    add eax, [wb_left]
    mov [wb_cx], eax
.done:
    popad
    ret

; Dillo-style two-pass table column auto-width measurement
; Scans up to 16 rows in current <table>...</table> -> fills wb_tbl_w[0..5] & wb_tbl_x[0..5]
web_calc_table_cols:
    pushad
    xor eax, eax
    mov ecx, 6
    mov edi, wb_tbl_maxc
    rep stosd
    mov dword [wb_tbl_cols], 0
    xor ecx, ecx                        ; current col in row
    xor ebp, ebp                        ; rows scanned
    xor bl, bl                          ; inside tag flag
    xor bh, bh                          ; inside cell flag
    xor edx, edx                        ; current cell char count
.scan:
    mov al, [esi]
    test al, al
    jz .layout
    cmp al, '<'
    jne .not_lt
    inc esi
    cmp byte [esi], '/'
    jne .open_t
    inc esi
    mov edi, str_tg_table
    call tag_match_ci
    jc .layout
    mov edi, str_tg_tr
    call tag_match_ci
    jc .end_row
    mov edi, str_tg_td
    call tag_match_ci
    jc .end_cell
    mov edi, str_tg_th
    call tag_match_ci
    jc .end_cell
    jmp .sk_gt
.open_t:
    mov edi, str_tg_tr
    call tag_match_ci
    jc .start_row
    mov edi, str_tg_td
    call tag_match_ci
    jc .start_cell
    mov edi, str_tg_th
    call tag_match_ci
    jc .start_cell
    jmp .sk_gt
.start_row:
    xor ecx, ecx
    jmp .sk_gt
.end_row:
    inc ebp
    cmp ebp, 16
    jae .layout
    jmp .sk_gt
.start_cell:
    mov bh, 1
    xor edx, edx
    jmp .sk_gt
.end_cell:
    cmp ecx, 6
    jae .ec_d
    cmp edx, [wb_tbl_maxc + ecx*4]
    jbe .ec_i
    mov [wb_tbl_maxc + ecx*4], edx
.ec_i:
    inc ecx
    cmp ecx, [wb_tbl_cols]
    jbe .ec_d
    mov [wb_tbl_cols], ecx
.ec_d:
    xor bh, bh
    xor edx, edx
.sk_gt:
    mov al, [esi]
    test al, al
    jz .layout
    inc esi
    cmp al, '>'
    jne .sk_gt
    jmp .scan
.not_lt:
    cmp bh, 1
    jne .nx
    cmp al, 10
    je .nx
    cmp al, 13
    je .nx
    inc edx
.nx:
    inc esi
    jmp .scan

.layout:
    mov ecx, [wb_tbl_cols]
    test ecx, ecx
    jnz .c_ok
    mov ecx, 3
    mov [wb_tbl_cols], ecx
.c_ok:
    ; Clamp each column weight to [6..40] chars & sum weights
    xor eax, eax                        ; total weight
    xor ebx, ebx
.wt_l:
    cmp ebx, ecx
    jae .alloc_w
    mov edx, [wb_tbl_maxc + ebx*4]
    cmp edx, 6
    jae .w_lo
    mov edx, 6
.w_lo:
    cmp edx, 40
    jbe .w_hi
    mov edx, 40
.w_hi:
    mov [wb_tbl_maxc + ebx*4], edx
    add eax, edx
    inc ebx
    jmp .wt_l

.alloc_w:
    mov [wb_tbl_wsum], eax
    mov ebp, [wb_tbl_outer_r]
    sub ebp, [wb_tbl_outer_l]           ; total available width px
    mov edi, [wb_tbl_outer_l]           ; current x cursor
    xor ebx, ebx
.aw_l:
    cmp ebx, ecx
    jae .done
    mov [wb_tbl_x + ebx*4], edi
    mov eax, [wb_tbl_maxc + ebx*4]
    imul eax, ebp
    xor edx, edx
    div dword [wb_tbl_wsum]
    cmp eax, 48                         ; min col width 48px
    jae .aw_min
    mov eax, 48
.aw_min:
    mov [wb_tbl_w + ebx*4], eax
    add edi, eax
    inc ebx
    jmp .aw_l
.done:
    popad
    ret

; Returns EDI = fg_color, EDX = GFX_ST_* flags
web_pick_style_color:
    mov edx, GFX_ST_CLIP
    cmp byte [wb_bold], 1
    jne .ni
    or edx, GFX_ST_BOLD
.ni:
    cmp byte [wb_italic], 1
    jne .nh
    or edx, GFX_ST_ITALIC
.nh:
    cmp byte [wb_hlevel], 1
    jne .chk_fs
    or edx, GFX_ST_2X | GFX_ST_BOLD
    jmp .col_pick
.chk_fs:
    cmp byte [wb_fsize], 2
    jne .nh2
    or edx, GFX_ST_2X | GFX_ST_BOLD
    jmp .col_pick
.nh2:
    cmp byte [wb_hlevel], 2
    jne .nh3
    or edx, GFX_ST_BOLD
    jmp .col_pick
.nh3:
    cmp byte [wb_hlevel], 3
    jne .col_pick
    or edx, GFX_ST_BOLD
.col_pick:
    mov [wb_cur_flags], edx

    ; Explicit <font color> stack overrides defaults!
    cmp dword [wb_col_sp], 0
    je .def_cols
    push ebx
    mov ebx, [wb_col_sp]
    mov edi, [wb_col_stack + (ebx-1)*4]
    pop ebx
    ret

.def_cols:
    cmp byte [wb_mark], 1
    jne .dc1
    mov edi, COL_BLACK
    ret
.dc1:
    cmp byte [wb_hlevel], 1
    jne .dc2
    mov edi, [thm_accent]
    ret
.dc2:
    cmp byte [wb_hlevel], 2
    jne .dc3
    mov edi, 0x00FFB800
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x000000C0
    ret
.dc3:
    cmp byte [wb_hlevel], 3
    jne .dc_th
    mov edi, 0x0050E890
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x00008000
    ret
.dc_th:
    cmp byte [wb_th], 1
    jne .dc_link
    mov edi, [thm_accent]
    ret
.dc_link:
    cmp byte [wb_link], 1
    jne .dc_code
    mov edi, 0x0040C0FF
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x000000EE
    ret
.dc_code:
    cmp byte [wb_code], 1
    jne .dc_bold
    mov edi, 0x0050E890
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x00006000
    ret
.dc_bold:
    cmp byte [wb_bold], 1
    jne .dc_it
    mov edi, 0x00FFFFFF
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x00800000
    ret
.dc_it:
    cmp byte [wb_italic], 1
    jne .dc_sm
    mov edi, 0x00A0D8F0
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x00404060
    ret
.dc_sm:
    cmp byte [wb_small], 1
    jne .dc_def
    mov edi, 0x0090B0C8
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x00505050
    ret
.dc_def:
    mov edi, [thm_panel_fg]
.ret:
    ret

; UTF-8 -> ASCII/CP437 transliterator (advances ESI past trailing bytes)
web_decode_utf8:
    cmp al, 0xC2
    jne .u_c3
    mov bl, [esi + 1]
    inc esi
    cmp bl, 0xA0
    je .sp
    cmp bl, 0xA9
    je .cp
    mov al, ' '
    ret
.sp:
    mov al, ' '
    ret
.cp:
    mov al, 'C'
    ret
.u_c3:
    cmp al, 0xC3
    jne .u_e2
    inc esi
    mov al, 'e'
    ret
.u_e2:
    cmp al, 0xE2
    jne .u_skip
    cmp byte [esi + 1], 0x80
    jne .u_e2_sk
    mov bl, [esi + 2]
    add esi, 2
    cmp bl, 0x98
    je .sq
    cmp bl, 0x99
    je .sq
    cmp bl, 0x9C
    je .dq
    cmp bl, 0x9D
    je .dq
    cmp bl, 0x93
    je .ds
    cmp bl, 0x94
    je .ds
    cmp bl, 0xA2
    je .bl
    mov al, '-'
    ret
.sq: mov al, "'"
    ret
.dq: mov al, '"'
    ret
.ds: mov al, '-'
    ret
.bl: mov al, '*'
    ret
.u_e2_sk:
    add esi, 2
    mov al, '-'
    ret
.u_skip:
    mov al, '?'
    ret

; Extended HTML entity decoder (handles &#NNN;, &#xNN;, &apos;, &mdash;, &rsquo;, etc.)
web_decode_entity:
    cmp dword [esi], 0x706D6126         ; "&amp;"
    jne .e_lt
    cmp byte [esi + 4], ';'
    jne .e_lt
    add esi, 4
    mov al, '&'
    ret
.e_lt:
    cmp dword [esi], 0x3B746C26         ; "&lt;"
    jne .e_gt
    add esi, 3
    mov al, '<'
    ret
.e_gt:
    cmp dword [esi], 0x3B746726         ; "&gt;"
    jne .e_qt
    add esi, 3
    mov al, '>'
    ret
.e_qt:
    cmp dword [esi], 0x6F757126         ; "&quot;"
    jne .e_ap
    cmp word [esi + 4], 0x3B74
    jne .e_ap
    add esi, 5
    mov al, '"'
    ret
.e_ap:
    cmp dword [esi], 0x6F706126         ; "&apos;"
    jne .e_nb
    cmp word [esi + 4], 0x3B73
    jne .e_nb
    add esi, 5
    mov al, "'"
    ret
.e_nb:
    cmp dword [esi], 0x73626E26         ; "&nbsp;"
    jne .e_num
    cmp word [esi + 4], 0x3B70
    jne .e_num
    add esi, 5
    mov al, ' '
    ret
.e_num:
    cmp byte [esi + 1], '#'
    jne .e_named
    push ebx
    push edx
    mov edx, esi
    add edx, 2
    xor eax, eax
    cmp byte [edx], 'x'
    je .nx_hex
    cmp byte [edx], 'X'
    je .nx_hex
.nl:
    mov bl, [edx]
    cmp bl, ';'
    je .nd
    cmp bl, '0'
    jb .n_fail
    cmp bl, '9'
    ja .n_fail
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc edx
    jmp .nl
.nx_hex:
    inc edx
.nhl:
    mov bl, [edx]
    cmp bl, ';'
    je .nd
    shl eax, 4
    cmp bl, '0'
    jb .n_fail
    cmp bl, '9'
    jbe .nhd
    cmp bl, 'A'
    jb .n_fail
    cmp bl, 'F'
    jbe .nhu
    cmp bl, 'a'
    jb .n_fail
    cmp bl, 'f'
    jbe .nhlo
    jmp .n_fail
.nhd: sub bl, '0'
    jmp .nha
.nhu: sub bl, 'A' - 10
    jmp .nha
.nhlo: sub bl, 'a' - 10
.nha:
    movzx ebx, bl
    or eax, ebx
    inc edx
    jmp .nhl
.nd:
    mov esi, edx
    cmp eax, 126
    jbe .n_ok
    cmp eax, 160
    jne .n_sq
    mov eax, ' '
    jmp .n_ok
.n_sq:
    cmp eax, 8216
    je .n_ap
    cmp eax, 8217
    je .n_ap
    cmp eax, 8220
    je .n_dq
    cmp eax, 8221
    je .n_dq
    mov eax, '-'
    jmp .n_ok
.n_ap:
    mov eax, "'"
    jmp .n_ok
.n_dq:
    mov eax, '"'
.n_ok:
    pop edx
    pop ebx
    ret
.n_fail:
    pop edx
    pop ebx
.e_named:
    mov edi, str_ent_mdash
    call str_prefix_ci
    jnc .en2
    add esi, 6
    mov al, '-'
    ret
.en2:
    mov edi, str_ent_ndash
    call str_prefix_ci
    jnc .en3
    add esi, 6
    mov al, '-'
    ret
.en3:
    mov edi, str_ent_copy
    call str_prefix_ci
    jnc .en4
    add esi, 5
    mov al, 'C'
    ret
.en4:
    mov edi, str_ent_bull
    call str_prefix_ci
    jnc .en5
    add esi, 5
    mov al, '*'
    ret
.en5:
    mov edi, str_ent_rsquo
    call str_prefix_ci
    jnc .en6
    add esi, 6
    mov al, "'"
    ret
.en6:
    mov edi, str_ent_lsquo
    call str_prefix_ci
    jnc .e_def
    add esi, 6
    mov al, "'"
    ret
.e_def:
    mov al, '&'
    ret

; ----------------------------------------------------------------------------
; Browser State, Tags & Showcase Page
; ----------------------------------------------------------------------------
web_edit_mode:      db 0
web_url_focus:      db 1
web_cur_tls:        db 0
web_img_enabled:    db 1
web_skip_hist:      db 0
web_scroll_y:       dd 0
web_content_h:      dd 0
web_redir_depth:    dd 0
web_url_len:        dd 0
web_dst_ip:         dd 0
web_dst_port:       dw 80
web_host_ptr:       dd 0
web_path_ptr:       dd 0
web_hist_cnt:       dd 0
web_hist_idx:       dd -1
web_link_cnt:       dd 0
web_hover_idx:      dd -1
web_img_loaded_cnt: dd 0
img_use_tls:        db 0
img_port:           dw 80
img_path_ptr:       dd 0
img_host_buf:       times WEB_HOST_MAX db 0
img_path_buf:       times WEB_URL_MAX db 0

wb_link_slot:       dd 0
wb_attr_needle:     dd 0
wb_thumb_h:         dd 24
wb_btn_w:           dd 72
wb_char_adv:        dd 8
wb_line_h:          dd 18
wb_start_y:         dd 0
wb_cur_flags:       dd 0
wb_ol_num:          dd 0
wb_tbl_cols:        dd 0
wb_tbl_col:         dd 0
wb_tbl_row_idx:     dd 0
wb_tbl_outer_l:     dd 0
wb_tbl_outer_r:     dd 0
wb_row_top_y:       dd 0
wb_row_max_y:       dd 0
wb_tbl_wsum:        dd 1
wb_tbl_maxc:        times 6 dd 0
wb_tbl_w:           times 6 dd 0
wb_tbl_x:           times 6 dd 0
wb_in_cell:         db 0
wb_at_line_start:   db 1
wb_col_sp:          dd 0
wb_col_stack:       times WEB_COL_STACK_MAX dd 0
wb_hide_depth:      dd 0
wb_page_fg:         dd 0
wb_page_link:       dd 0
css_rule_cnt:       dd 0
css_tmp_kind:       db 0
css_tmp_name:       times 32 db 0
css_rules:          times (CSS_MAX_RULES * CSS_RULE_SZ) db 0

web_hidden_cnt:     dd 0
web_hidden_names:   times (WEB_MAX_HIDDEN * 32) db 0
web_hidden_vals:    times (WEB_MAX_HIDDEN * 64) db 0
web_form_present:   db 0
web_form_focus:     db 0
web_form_method:    db 0
web_req_is_post:    db 0
web_form_is_pwd:    db 0
web_cur_inp_pwd:    db 0
web_fchk_present:   db 0
web_fchk_val:       db 0
web_fchk_name:      times 28 db 0
web_fchk_x1:        dd 0
web_fchk_y1:        dd 0
web_fchk_x2:        dd 0
web_fchk_y2:        dd 0
web_form_val_len:   dd 0
web_form_body_len:  dd 0
web_fbox_x1:        dd 0
web_fbox_y1:        dd 0
web_fbox_x2:        dd 0
web_fbox_y2:        dd 0
web_fbtn_x1:        dd 0
web_fbtn_y1:        dd 0
web_fbtn_x2:        dd 0
web_fbtn_y2:        dd 0
web_form_action:    times 256 db 0
web_form_name:      times 28 db 0
web_form_val:       times 64 db 0
web_form_body:      times 512 db 0
web_pwd_mask:       times 28 db 0
web_sub_lbl:        times 24 db 0
web_hover_buf:      times 36 db 0

web_vp_x:           dd 0
web_vp_y:           dd 0
web_vp_w:           dd 0
web_vp_h:           dd 0
wb_left:            dd 0
wb_right:           dd 0
wb_cx:              dd 0
wb_cy:              dd 0
wb_bold:            db 0
wb_italic:          db 0
wb_under:           db 0
wb_strike:          db 0
wb_mark:            db 0
wb_small:           db 0
wb_link:            db 0
wb_code:            db 0
wb_pre:             db 0
wb_in_head:         db 0
wb_in_style:        db 0
wb_in_script:       db 0
wb_center:          db 0
wb_line_centered:   db 0
wb_in_table:        db 0
wb_quote:           db 0
wb_th:              db 0
wb_hlevel:          db 0
wb_fsize:           db 0
wb_last_sp:         db 1
wb_cur_href:        dd 0
wb_cur_hlen:        dd 0

web_url_buf:        times WEB_URL_MAX db 0
web_redir_buf:      times WEB_URL_MAX db 0
web_res_url:        times WEB_URL_MAX db 0
web_tmp_src:        times WEB_URL_MAX db 0
web_path_buf:       times WEB_URL_MAX db 0
web_host_buf:       times WEB_HOST_MAX db 0
web_page_title:     times 40 db 0
web_saved_status:   times 44 db 0
web_hist_buf:       times (WEB_HIST_MAX * WEB_HIST_SZ) db 0
web_links:          times (WEB_MAX_LINKS * WEB_LINK_SZ) db 0
web_bkm_raw:        times 4096 db 0

str_sch_js:         db "javascript:", 0
str_sch_mailto:     db "mailto:", 0
str_sch_tel:        db "tel:", 0
str_sch_data:       db "data:", 0
str_hdr_form_ct:    db "Content-Type: application/x-www-form-urlencoded", 13, 10, 0
str_eq_on:          db "=on", 0
str_chk_off:        db "[ ]", 0
str_chk_on:         db "[x]", 0
str_css_disp:       db "display", 0
str_css_none:       db "none", 0
str_tg_body:        db "body", 0
str_tg_button:      db "button", 0
str_attr_method:    db "method=", 0
str_attr_style:     db "style=", 0
str_attr_class:     db "class=", 0
str_attr_text:      db "text=", 0
str_attr_link:      db "link=", 0
str_val_post:       db "post", 0
str_val_password:   db "password", 0
str_val_checkbox:   db "checkbox", 0

str_dnse_1:         db "<html><head><title>DNS Error</title></head><body><h1>DNS Lookup Failed</h1><hr><p>Host: <b>", 0
str_dnse_2:         db "</b><br>DNS Server: <code>", 0
str_dnse_3:         db "</code> | Client IP: <code>", 0
str_dnse_4:         db "</code><br>Stage/Err: <code>", 0
str_dnse_5:         db "</code> | RCODE: <code>", 0
str_dnse_6:         db "</code></p><p>Try <code>dns</code> or <code>dhcp</code> in Terminal.</p></body></html>", 0

str_web_home_url:   db "about:hackos", 0
str_web_bkm_url:    db "about:bookmarks", 0
str_web_about_pfx:  db "about:", 0
str_web_file_pfx:   db "file://", 0
str_web_local:      db "LOCAL HTML", 0
str_web_bkm_st:     db "BOOKMARKS", 0
str_web_hackfs_st:  db "HACKFS LOCAL", 0
str_web_loading:    db "Loading...", 0
str_web_root:       db "/", 0
str_web_http:       db "http://", 0
str_web_https:      db "https://", 0
str_hdr_loc:        db "location:", 0
str_web_dnsfail:    db "ERR: DNS lookup failed", 0
str_wb_tls_badge:   db "[TLS1.3]", 0
str_wb_img_pfx:     db "IMG:", 0
str_fn_bookmarks:   db "bookmarks.txt", 0
str_bkm_saved:      db "Bookmark saved!", 0
str_bkm_nofs:       db "Format HackFS to save", 0
str_def_q:          db "q", 0
str_inp_go:         db "Submit", 0
str_img_pfx:        db "[IMG]", 0

str_wb_back:        db "<", 0
str_wb_fwd:         db ">", 0
str_wb_rel:         db "R", 0
str_wb_clr:         db "X", 0
str_wb_go:          db "Go", 0
str_wb_star:        db "*", 0
str_wb_bkm:         db "Bkm", 0
str_wb_img_on:      db "Img", 0
str_wb_img_off:     db "NoI", 0
str_wb_html:        db "HTML", 0
str_wb_view:        db "View", 0
str_wb_up:          db "Up", 0
str_wb_dn:          db "Dn", 0

str_tag_title:      db "title", 0
str_tg_head:        db "head", 0
str_tg_style:       db "style", 0
str_tg_script:      db "script", 0
str_tg_h1:          db "h1", 0
str_tg_h2:          db "h2", 0
str_tg_h3:          db "h3", 0
str_tg_h4:          db "h4", 0
str_tg_p:           db "p", 0
str_tg_div:         db "div", 0
str_tg_center:      db "center", 0
str_tg_br:          db "br", 0
str_tg_hr:          db "hr", 0
str_tg_ul:          db "ul", 0
str_tg_ol:          db "ol", 0
str_tg_li:          db "li", 0
str_tg_bq:          db "blockquote", 0
str_tg_table:       db "table", 0
str_tg_tr:          db "tr", 0
str_tg_th:          db "th", 0
str_tg_td:          db "td", 0
str_tg_form:        db "form", 0
str_tg_input:       db "input", 0
str_tg_img:         db "img", 0
str_tg_font:        db "font", 0
str_tg_b:           db "b", 0
str_tg_strong:      db "strong", 0
str_tg_i:           db "i", 0
str_tg_em:          db "em", 0
str_tg_u:           db "u", 0
str_tg_s:           db "s", 0
str_tg_del:         db "del", 0
str_tg_mark:        db "mark", 0
str_tg_small:       db "small", 0
str_tg_a:           db "a", 0
str_tg_code:        db "code", 0
str_tg_pre:         db "pre", 0

str_attr_href:      db "href=", 0
str_attr_src:       db "src=", 0
str_attr_action:    db "action=", 0
str_attr_type:      db "type=", 0
str_attr_name:      db "name=", 0
str_attr_value:     db "value=", 0
str_attr_color:     db "color=", 0
str_attr_size:      db "size=", 0
str_val_submit:     db "submit", 0
str_val_hidden:     db "hidden", 0

str_col_green:      db "green", 0
str_col_lime:       db "lime", 0
str_col_red:        db "red", 0
str_col_blue:       db "blue", 0
str_col_yellow:     db "yellow", 0
str_col_cyan:       db "cyan", 0
str_col_magenta:    db "magenta", 0
str_col_orange:     db "orange", 0
str_col_white:      db "white", 0
str_col_gray:       db "gray", 0

str_ent_mdash:      db "&mdash;", 0
str_ent_ndash:      db "&ndash;", 0
str_ent_copy:       db "&copy;", 0
str_ent_bull:       db "&bull;", 0
str_ent_rsquo:      db "&rsquo;", 0
str_ent_lsquo:      db "&lsquo;", 0

str_bkm_hdr_html:
    db "<html><head><title>Bookmarks</title></head><body>"
    db "<h1>Saved Bookmarks</h1><ul>", 0
str_bkm_li_open:    db '<li><a href="', 0
str_bkm_li_close:   db "</a></li>", 0
str_bkm_ftr_html:
    db "</ul><hr><p>Click <b>*</b> on any page to save to <code>bookmarks.txt</code>.</p></body></html>", 0
str_bkm_default:
    db "http://frogfind.com|FrogFind Search (GIF!)", 10
    db "http://68k.news|68k News Headlines", 10
    db "https://lite.duckduckgo.com/lite/|DuckDuckGo Lite (TLS 1.3)", 10
    db "https://example.com|Example Domain (TLS 1.3)", 10
    db "file://index.htm|HackFS Local Home", 10, 0

html_home_doc:
    db "<html><head><title>HackOS Web v0.10</title></head><body>"
    db '<center><h1><font color="#00F0FF">HackOS</font> Browser v0.10</h1></center>'
    db '<center><img src="about:logo.gif" alt="GIF"> <img src="about:badge.png" alt="PNG"> <img src="about:chip.bmp" alt="BMP"> <img src="about:photo.jpg" alt="JPG"></center>'
    db '<center><small>Decoded natively: <b>GIF89a</b> &bull; <b>PNG</b> &bull; <b>BMP</b> &bull; <b>Baseline JPEG</b></small></center>'
    db "<hr>"
    db "<p>Dillo-style tables &amp; CSS + Arachne forms + 16-entry DNS cache!</p>"
    db "<table><tr><th>Site</th><th>Proto</th><th>Highlights</th></tr>"
    db '<tr><td><a href="http://frogfind.com">frogfind.com</a></td><td>HTTP</td><td>Centered + live GIF logo!</td></tr>'
    db '<tr><td><a href="http://68k.news">68k.news</a></td><td>HTTP</td><td>Word-wrap + clean UTF-8</td></tr>'
    db '<tr><td><a href="https://lite.duckduckgo.com/lite/">DDG Lite</a></td><td>TLS 1.3</td><td>Search + POST + tables</td></tr>'
    db '<tr><td><a href="https://example.com">example.com</a></td><td>TLS 1.3</td><td>Encrypted HTTPS 200 OK</td></tr>'
    db '<tr><td><a href="file://index.htm">index.htm</a></td><td>HackFS</td><td>Local editable HTML page</td></tr>'
    db "</table>"
    db '<form action="http://frogfind.com/"><center>Search: <input type="text" name="q"> <input type="submit" value="Ribbbit!"></center></form>'
    db "<blockquote><b>Tip:</b> Hover any link to preview URL. Run <code>dns</code> in Terminal to inspect cache!</blockquote>"
    db "</body></html>", 0

html_err_doc:
    db "<html><head><title>Fetch Error</title></head><body>"
    db "<h1>Connection Failed</h1><hr>"
    db "<p>Could not fetch the requested page. Check <code>ifconfig</code> or <code>tls</code> in Terminal.</p>"
    db "</body></html>", 0

html_dns_err_doc:
    db "<html><head><title>DNS Error</title></head><body>"
    db "<h1>DNS Lookup Failed</h1><hr>"
    db "<p>Could not resolve hostname. Check <code>ifconfig</code> or run <code>dhcp</code> in Terminal.</p>"
    db "</body></html>", 0
