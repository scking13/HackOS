; ============================================================================
; HackOS Kernel - Rich Cyber Web Browser v0.7 (TLS 1.3 + HTTP/1.1 + HackFS)
; ============================================================================
; Features:
;   - Real TLS 1.3 HTTPS (port 443) + HTTP/1.1 + chunked + file:// + about:*
;   - Up to 4 redirects (301/302/303/307/308), incl. HTTP -> HTTPS upgrades
;   - Toolbar: [<] [>] URL [X] [Go] [*] [Bkm] [HTML/View] [Up] [Dn]
;   - Clickable <a href="..."> links (64 hitboxes, relative URL resolution)
;   - Tables (<table>/<tr>/<th>/<td>), <blockquote>, <pre>/<code>, <img alt>
;   - Inline <form> / <input type="text"> / <input type="submit"> w/ URL-encode
;   - Extended HTML entities (&#NNN;, &apos;, &mdash;, &copy;, &bull;, etc.)
;   - 16-slot Back/Fwd history & HackFS persistent bookmarks.txt
; ============================================================================

WEB_EDIT_MAX        equ 65536
WEB_MAX_LINKS       equ 64
WEB_LINK_SZ         equ 24              ; x1, y1, x2, y2, href_ptr, href_len
WEB_HIST_MAX        equ 16
WEB_HIST_SZ         equ 128

web_init:
    pushad
    mov byte [web_edit_mode], 0
    mov byte [web_url_focus], 1
    mov byte [web_cur_tls], 0
    mov dword [web_scroll_y], 0
    mov dword [web_redir_depth], 0
    mov dword [web_hist_cnt], 0
    mov dword [web_hist_idx], -1
    mov dword [web_link_cnt], 0
    mov byte [web_form_present], 0
    mov byte [web_form_focus], 0
    mov dword [web_form_val_len], 0
    mov byte [web_form_val], 0
    call web_load_home
    popad
    ret

web_hist_push:
    pushad
    mov eax, [web_hist_idx]
    inc eax
    cmp eax, WEB_HIST_MAX
    jb .ok
    ; Shift history down by 1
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

    ; Build interactive HTML bookmarks page into HTML_BODY_BUF
    mov edi, HTML_BODY_BUF
    mov esi, str_bkm_hdr_html
    call copy_z_adv

    ; Try reading bookmarks.txt from HackFS; else use built-in defaults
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
    ; Emit <li><a href="URL">URL</a></li>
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
    mov word [edi], '>"'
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
    ; Optional "|Label"
    mov word [edi], ': '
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
    popad
    ret

web_add_bookmark:
    pushad
    cmp byte [web_url_buf], 0
    je .done
    cmp byte [fs_mounted], 1
    jne .not_mnt
    ; Load existing bookmarks.txt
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

; Navigate to URL string at ESI (supports https://, http://, file://, about:*)
web_navigate_str:
    pushad
    mov dword [web_redir_depth], 0
    mov byte [web_skip_hist], 0
.nav_enter:
.trim_sp:
    cmp byte [esi], ' '
    jne .copy_url
    inc esi
    jmp .trim_sp
.copy_url:
    mov edi, web_url_buf
    mov ecx, 120
.cp:
    lodsb
    test al, al
    jz .cp_d
    cmp al, 13
    je .cp_d
    cmp al, 10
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
    mov byte [web_form_present], 0
    mov byte [web_form_focus], 0
    mov dword [web_form_val_len], 0
    mov byte [web_form_val], 0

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
    ; file://<name> from HackFS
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

    ; Copy clean host (up to '/', ':', or NUL) into web_host_buf
    push esi
    mov edi, web_host_buf
    mov ecx, 46
.hc:
    lodsb
    test al, al
    jz .hc_d
    cmp al, '/'
    je .hc_d
    cmp al, ':'
    je .hc_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .hc
.hc_d:
    mov byte [edi], 0
    pop esi

    ; Advance past host to optional :port and /path
.adv:
    mov al, [esi]
    test al, al
    jz .def_path
    cmp al, ':'
    je .parse_port
    cmp al, '/'
    je .got_path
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
.def_path:
    mov dword [web_path_ptr], str_web_root
    jmp .resolve_ip
.got_path:
    mov [web_path_ptr], esi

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
    mov esi, html_dns_err_doc
    mov edi, HTML_BODY_BUF
    call copy_z_adv
    mov byte [edi], 0
    mov dword [html_body_ptr], HTML_BODY_BUF
    sub edi, HTML_BODY_BUF
    mov [html_body_len], edi
    call web_extract_title
    popad
    ret
.got_ip:
    mov [web_dst_ip], eax

.do_fetch:
    ; Repaint briefly with "Loading..." status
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
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], web_host_buf
    mov eax, [web_path_ptr]
    mov [http_req_path], eax
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 800
    call net_http_request
    jnc .fetch_fail

    ; Follow 301/302/303/307/308 redirects (up to 4 hops)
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

    ; Scan raw HTTP headers in HTML_BUF_ADDR for "Location:"
    mov esi, HTML_BUF_ADDR
.loc_scan:
    cmp byte [esi], 0
    je .render_ok
    cmp dword [esi], 0x0A0D0A0D
    je .render_ok
    cmp word [esi], 0x0A0A
    je .render_ok
    mov edi, str_hdr_loc
    call str_prefix_ci
    jc .got_loc
    inc esi
    jmp .loc_scan

.got_loc:
    add esi, 9
.loc_sp:
    cmp byte [esi], ' '
    jne .loc_val
    inc esi
    jmp .loc_sp
.loc_val:
    ; Protocol-relative "//host/path"
    cmp word [esi], '//'
    jne .chk_rel
    inc dword [web_redir_depth]
    mov edi, web_redir_buf
    push esi
    mov esi, str_web_http
    cmp byte [web_cur_tls], 1
    jne .pr_s
    mov esi, str_web_https
.pr_s:
    call copy_z_adv
    pop esi
    add esi, 2
    jmp .la_cp_go
.chk_rel:
    ; Relative path "/..."
    cmp byte [esi], '/'
    jne .loc_abs
    inc dword [web_redir_depth]
    mov edi, web_redir_buf
    mov ecx, 100
.rl_cp:
    lodsb
    test al, al
    jz .rl_d
    cmp al, 13
    je .rl_d
    cmp al, 10
    je .rl_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .rl_cp
.rl_d:
    mov byte [edi], 0
    mov dword [web_path_ptr], web_redir_buf
    jmp .do_fetch

.loc_abs:
    inc dword [web_redir_depth]
    mov edi, web_redir_buf
.la_cp_go:
    mov ecx, 120
.la_cp:
    lodsb
    test al, al
    jz .la_d
    cmp al, 13
    je .la_d
    cmp al, 10
    je .la_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .la_cp
.la_d:
    mov byte [edi], 0
    mov esi, web_redir_buf
    jmp .nav_enter

.render_ok:
    call web_extract_title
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

; Case-insensitive prefix match: does ESI start with NUL-terminated EDI?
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

; Extract <title>...</title> from [html_body_ptr] -> web_page_title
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
    mov ecx, 32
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

; Case-insensitive tag match: ESI vs NUL-terminated EDI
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

; Extract attribute value (e.g. href="..." or action="..." or name="...")
; ESI = pointer right after tag name (scans until '>'), EDI = attr name (lowercase + '=')
; Output: CF=1 -> EDX = start of value, ECX = len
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
    ; Skip attr name + optional quote
    mov edi, [wb_attr_needle]
    push esi
    mov esi, edi
    call str_len
    pop esi
    add esi, eax
    mov bl, 0                           ; closing delim (0=ws/>)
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

; Submit active inline HTML form via GET ?name=urlencoded(val)
web_submit_form:
    pushad
    mov edi, web_redir_buf
    mov esi, web_form_action
    cmp byte [esi], 0
    jne .have_act
    mov esi, web_url_buf
.have_act:
    ; If relative "/...", prepend scheme://host
    cmp byte [esi], '/'
    jne .abs_act
    push esi
    mov esi, str_web_http
    cmp byte [web_cur_tls], 1
    jne .fs1
    mov esi, str_web_https
.fs1:
    call copy_z_adv
    mov esi, web_host_buf
    call copy_z_adv
    pop esi
.abs_act:
    call copy_z_adv
    mov byte [edi], '?'
    inc edi
    mov esi, web_form_name
    cmp byte [esi], 0
    jne .fn_ok
    mov esi, str_def_q
.fn_ok:
    call copy_z_adv
    mov byte [edi], '='
    inc edi
    ; URL-encode web_form_val
    mov esi, web_form_val
.ue:
    lodsb
    test al, al
    jz .ue_d
    cmp al, ' '
    jne .ue_ch
    mov byte [edi], '+'
    inc edi
    jmp .ue
.ue_ch:
    mov [edi], al
    inc edi
    jmp .ue
.ue_d:
    mov byte [edi], 0
    mov esi, web_redir_buf
    call web_navigate_str
    popad
    ret

; Handle keyboard input when Browser is active
web_handle_key:
    pushad
    cmp byte [web_edit_mode], 1
    je .edit_html

    ; If inline HTML form input is focused, type into it!
    cmp byte [web_form_focus], 1
    jne .not_form
    cmp al, 8
    je .fm_bs
    cmp al, 10
    je .fm_go
    cmp al, 9                           ; Tab returns to URL bar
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
    cmp al, 0x81                        ; Left
    je .sc_up
    cmp al, 0x83                        ; Up
    je .sc_up
    cmp al, 0x82                        ; Right
    je .sc_dn
    cmp al, 0x84                        ; Down
    je .sc_dn
    mov byte [web_url_focus], 1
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
    mov byte [gui_full_dirty], 1
    jmp .done

.edit_url:
    cmp al, 8
    je .url_bs
    cmp al, 10
    je .url_go
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    mov ecx, [web_url_len]
    cmp ecx, 120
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
    mov byte [web_url_focus], 1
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

; Handle client clicks at client-relative (EAX=cx, EBX=cy)
web_handle_click:
    pushad
    ; Toolbar row y in [4..28)
    cmp ebx, 4
    jl .done
    cmp ebx, 28
    jge .chk_viewport

    ; [<] Back x in [4..26)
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
    ; [>] Fwd x in [28..50)
    cmp eax, 28
    jl .done
    cmp eax, 50
    jge .chk_url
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

.chk_url:
    ; URL box x in [54..314)
    cmp eax, 54
    jl .done
    cmp eax, 314
    jge .chk_clr
    mov byte [web_url_focus], 1
    mov byte [web_form_focus], 0
    mov byte [web_edit_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_clr:
    ; [X] x in [316..338)
    cmp eax, 316
    jl .done
    cmp eax, 338
    jge .chk_go
    mov byte [web_url_buf], 0
    mov dword [web_url_len], 0
    mov byte [web_url_focus], 1
    mov byte [web_form_focus], 0
    mov byte [web_edit_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_go:
    ; [Go] x in [342..374)
    cmp eax, 342
    jl .done
    cmp eax, 374
    jge .chk_star
    mov byte [web_url_focus], 1
    mov byte [web_form_focus], 0
    mov esi, web_url_buf
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_star:
    ; [*] Bookmark x in [378..400)
    cmp eax, 378
    jl .done
    cmp eax, 400
    jge .chk_bkm
    call web_add_bookmark
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_bkm:
    ; [Bkm] x in [404..444)
    cmp eax, 404
    jl .done
    cmp eax, 444
    jge .chk_mode
    call web_load_bookmarks
    call web_hist_push
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_mode:
    ; [HTML]/[View] x in [448..498)
    cmp eax, 448
    jl .done
    cmp eax, 498
    jge .chk_up
    xor byte [web_edit_mode], 1
    mov byte [web_url_focus], 1
    mov byte [web_form_focus], 0
    call web_extract_title
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_up:
    ; [Up] x in [502..534)
    cmp eax, 502
    jl .done
    cmp eax, 534
    jge .chk_dn
    cmp dword [web_scroll_y], 36
    jae .u_sub
    mov dword [web_scroll_y], 0
    jmp .u_ok
.u_sub:
    sub dword [web_scroll_y], 36
.u_ok:
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_dn:
    ; [Dn] x in [538..570)
    cmp eax, 538
    jl .done
    cmp eax, 570
    jge .done
    add dword [web_scroll_y], 36
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_viewport:
    ; Convert client-relative (EAX, EBX) to screen coordinates for hitbox checks
    cmp byte [web_edit_mode], 1
    je .done
    add eax, [cli_x]
    add ebx, [cli_y]

    ; Check inline form input box hitbox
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
    jl .chk_links
    cmp eax, [web_fbtn_x2]
    jg .chk_links
    cmp ebx, [web_fbtn_y1]
    jl .chk_links
    cmp ebx, [web_fbtn_y2]
    jg .chk_links
    call web_submit_form
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_links:
    xor ecx, ecx
.lk:
    cmp ecx, [web_link_cnt]
    jae .done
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
    ; Hit! Copy href -> web_redir_buf (resolve relative if needed)
    mov edx, [esi + 16]                 ; href_ptr
    mov ecx, [esi + 20]                 ; href_len
    cmp ecx, 118
    jbe .lh_ok
    mov ecx, 118
.lh_ok:
    mov edi, web_redir_buf
    ; Root-relative "/..."?
    cmp byte [edx], '/'
    jne .lh_cp
    mov esi, str_web_http
    cmp byte [web_cur_tls], 1
    jne .lh_s
    mov esi, str_web_https
.lh_s:
    call copy_z_adv
    mov esi, web_host_buf
    call copy_z_adv
.lh_cp:
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    mov esi, web_redir_buf
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done
.lk_nx:
    inc ecx
    jmp .lk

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

    ; [<] Back & [>] Fwd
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

    ; URL box (x=54..314, w=260)
    mov eax, [cli_x]
    add eax, 54
    mov ebx, [cli_y]
    add ebx, 4
    mov ecx, 260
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
    cmp edx, 30
    jbe .ub_draw
    add esi, edx
    sub esi, 30
    mov edx, 30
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

    ; Toolbar buttons
    mov eax, 316
    mov ebx, 4
    mov ecx, 22
    mov esi, str_wb_clr
    call diag_draw_btn

    mov eax, 342
    mov ebx, 4
    mov ecx, 32
    mov esi, str_wb_go
    call diag_draw_btn

    mov eax, 378
    mov ebx, 4
    mov ecx, 22
    mov esi, str_wb_star
    call diag_draw_btn

    mov eax, 404
    mov ebx, 4
    mov ecx, 40
    mov esi, str_wb_bkm
    call diag_draw_btn

    mov eax, 448
    mov ebx, 4
    mov ecx, 50
    mov esi, str_wb_html
    cmp byte [web_edit_mode], 1
    jne .md_btn
    mov esi, str_wb_view
.md_btn:
    call diag_draw_btn

    mov eax, 502
    mov ebx, 4
    mov ecx, 32
    mov esi, str_wb_up
    call diag_draw_btn

    mov eax, 538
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
    mov esi, web_page_title
    mov edi, COL_BLACK
    call gfx_draw_string

    ; [TLS1.3] lock badge on HTTPS pages
    cmp byte [web_cur_tls], 1
    jne .no_lock
    mov eax, [cli_x]
    add eax, 210
    mov esi, str_wb_tls_badge
    mov edi, 0x00008000
    cmp byte [theme_id], 1
    je .lc_d
    mov edi, 0x00006020
.lc_d:
    call gfx_draw_string
.no_lock:
    mov eax, [cli_x]
    add eax, 286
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
    ; Thumb
    mov eax, [web_scroll_y]
    shr eax, 2
    mov ebx, [web_vp_h]
    sub ebx, 28
    cmp eax, ebx
    jbe .th_ok
    mov eax, ebx
.th_ok:
    mov ebx, [web_vp_y]
    add ebx, eax
    mov eax, [web_vp_x]
    add eax, [web_vp_w]
    sub eax, 8
    mov ecx, 6
    mov edx, 24
    mov esi, [thm_accent]
    call gfx_fill_rect
    popad
    ret

; ----------------------------------------------------------------------------
; web_render_html: Rich pure-assembly HTML parser & renderer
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
    sub eax, 22
    mov [wb_right], eax
    mov eax, [web_vp_y]
    add eax, 8
    sub eax, [web_scroll_y]
    mov [wb_cy], eax

    mov byte [wb_bold], 0
    mov byte [wb_italic], 0
    mov byte [wb_link], 0
    mov byte [wb_code], 0
    mov byte [wb_skip], 0
    mov byte [wb_quote], 0
    mov byte [wb_th], 0
    mov byte [wb_hlevel], 0
    mov byte [wb_last_sp], 1
    mov dword [wb_cur_href], 0
    mov dword [wb_cur_hlen], 0

    mov esi, [html_body_ptr]
    test esi, esi
    jz .done

.loop:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '<'
    je .handle_tag
    cmp byte [wb_skip], 1
    je .next_ch

    cmp al, ' '
    je .ws
    cmp al, 10
    je .pre_nl
    cmp al, 13
    je .next_ch
    cmp al, 9
    je .ws
    cmp al, '&'
    jne .emit
    call web_decode_entity
    jmp .emit

.pre_nl:
    cmp byte [wb_code], 1
    jne .ws
    call web_newline
    jmp .next_ch

.ws:
    cmp byte [wb_last_sp], 1
    je .next_ch
    mov byte [wb_last_sp], 1
    mov al, ' '
    jmp .emit_al

.emit:
    mov byte [wb_last_sp], 0
.emit_al:
    mov edx, [wb_cx]
    add edx, 8
    cmp edx, [wb_right]
    jle .pos_ok
    call web_newline
.pos_ok:
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .adv_x
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    sub edx, 16
    cmp ebx, edx
    jg .adv_x

    push esi
    call web_pick_color
    mov cl, al
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov esi, edi
    call gfx_draw_char
    cmp byte [wb_link], 1
    jne .no_ul
    push ecx
    add ebx, 14
    mov ecx, 8
    call gfx_hline
    pop ecx
    ; Extend current link hitbox right edge
    cmp dword [wb_link_slot], 0
    je .no_ul
    mov esi, [wb_link_slot]
    mov edx, [wb_cx]
    add edx, 8
    cmp edx, [esi + 8]
    jle .no_ul
    mov [esi + 8], edx
.no_ul:
    pop esi

.adv_x:
    add dword [wb_cx], 8
.next_ch:
    inc esi
    jmp .loop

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
    jc .t_skip
    mov edi, str_tg_style
    call tag_match_ci
    jc .t_skip
    mov edi, str_tg_script
    call tag_match_ci
    jc .t_skip
    mov edi, str_tg_h1
    call tag_match_ci
    jc .t_h1
    mov edi, str_tg_h2
    call tag_match_ci
    jc .t_h2
    mov edi, str_tg_h3
    call tag_match_ci
    jc .t_h3
    mov edi, str_tg_p
    call tag_match_ci
    jc .t_block
    mov edi, str_tg_div
    call tag_match_ci
    jc .t_block
    mov edi, str_tg_br
    call tag_match_ci
    jc .t_br
    mov edi, str_tg_hr
    call tag_match_ci
    jc .t_hr
    mov edi, str_tg_li
    call tag_match_ci
    jc .t_li
    mov edi, str_tg_bq
    call tag_match_ci
    jc .t_bq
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
    mov edi, str_tg_img
    call tag_match_ci
    jc .t_img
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
    mov edi, str_tg_a
    call tag_match_ci
    jc .t_link
    mov edi, str_tg_code
    call tag_match_ci
    jc .t_code
    mov edi, str_tg_pre
    call tag_match_ci
    jc .t_code
    jmp .skip_tag_end

.t_skip:
    mov byte [wb_skip], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_skip], 0
    jmp .skip_tag_end
.t_h1:
    call web_newline
    test dl, dl
    jnz .h1_close
    mov byte [wb_hlevel], 1
    jmp .skip_tag_end
.h1_close:
    mov byte [wb_hlevel], 0
    call web_newline
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .h1_pad
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .h1_pad
    mov eax, [wb_left]
    mov ecx, [wb_right]
    sub ecx, eax
    push esi
    mov esi, [thm_accent]
    call gfx_hline
    pop esi
.h1_pad:
    add dword [wb_cy], 6
    jmp .skip_tag_end
.t_h2:
    call web_newline
    mov byte [wb_hlevel], 2
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_hlevel], 0
    jmp .skip_tag_end
.t_h3:
    call web_newline
    mov byte [wb_hlevel], 3
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_hlevel], 0
    jmp .skip_tag_end
.t_block:
    call web_newline
    test dl, dl
    jz .skip_tag_end
    add dword [wb_cy], 4
    jmp .skip_tag_end
.t_br:
    call web_newline
    jmp .skip_tag_end
.t_hr:
    call web_newline
    mov ebx, [wb_cy]
    add ebx, 4
    cmp ebx, [web_vp_y]
    jl .hr_done
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .hr_done
    mov eax, [wb_left]
    mov ecx, [wb_right]
    sub ecx, eax
    push esi
    mov esi, [thm_grid_line]
    call gfx_hline
    pop esi
.hr_done:
    add dword [wb_cy], 12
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
    mov eax, [wb_left]
    add eax, 8
    add ebx, 5
    mov ecx, 5
    mov edx, 5
    mov esi, 0x00FF2090
    call gfx_fill_rect
    pop esi
.li_adv:
    mov eax, [wb_left]
    add eax, 20
    mov [wb_cx], eax
    mov byte [wb_last_sp], 1
    jmp .skip_tag_end
.t_bq:
    call web_newline
    test dl, dl
    jnz .bq_off
    mov byte [wb_quote], 1
    add dword [wb_left], 14
    mov eax, [wb_left]
    mov [wb_cx], eax
    jmp .skip_tag_end
.bq_off:
    cmp byte [wb_quote], 1
    jne .skip_tag_end
    mov byte [wb_quote], 0
    sub dword [wb_left], 14
    mov eax, [wb_left]
    mov [wb_cx], eax
    jmp .skip_tag_end
.t_tr:
    call web_newline
    test dl, dl
    jz .skip_tag_end
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .skip_tag_end
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .skip_tag_end
    push esi
    mov eax, [wb_left]
    mov ecx, [wb_right]
    sub ecx, eax
    mov esi, [thm_grid_line]
    call gfx_hline
    pop esi
    add dword [wb_cy], 2
    jmp .skip_tag_end
.t_th:
    mov byte [wb_th], 1
    test dl, dl
    jz .cell_sep
    mov byte [wb_th], 0
    jmp .skip_tag_end
.t_td:
    test dl, dl
    jnz .skip_tag_end
.cell_sep:
    push esi
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .cs_adv
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    sub edx, 16
    cmp ebx, edx
    jg .cs_adv
    mov eax, [wb_cx]
    mov cl, '|'
    mov esi, [thm_grid_line]
    call gfx_draw_char
.cs_adv:
    pop esi
    add dword [wb_cx], 12
    mov byte [wb_last_sp], 1
    jmp .skip_tag_end
.t_form:
    test dl, dl
    jnz .skip_tag_end
    mov edi, str_attr_action
    call web_get_attr
    jnc .skip_tag_end
    push esi
    mov esi, edx
    mov edi, web_form_action
    cmp ecx, 90
    jbe .fa_ok
    mov ecx, 90
.fa_ok:
    rep movsb
    mov byte [edi], 0
    pop esi
    jmp .skip_tag_end
.t_input:
    test dl, dl
    jnz .skip_tag_end
    ; Check type="submit" vs text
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
    jc .skip_tag_end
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
    call web_newline
    mov byte [web_form_present], 1
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov [web_fbox_x1], eax
    mov [web_fbox_y1], ebx
    lea ecx, [eax + 200]
    mov [web_fbox_x2], ecx
    lea edx, [ebx + 20]
    mov [web_fbox_y2], edx
    cmp ebx, [web_vp_y]
    jl .it_adv
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    sub edx, 22
    cmp ebx, edx
    jg .it_adv
    push esi
    mov ecx, 200
    mov edx, 20
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, [thm_accent]
    cmp byte [web_form_focus], 1
    je .it_o
    mov esi, COL_DKGRAY
.it_o:
    call gfx_rect_outline
    add eax, 4
    add ebx, 2
    mov esi, web_form_val
    mov edi, COL_BLACK
    call gfx_draw_string
    pop esi
.it_adv:
    add dword [wb_cx], 208
    jmp .skip_tag_end
.inp_submit:
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov [web_fbtn_x1], eax
    mov [web_fbtn_y1], ebx
    lea ecx, [eax + 72]
    mov [web_fbtn_x2], ecx
    lea edx, [ebx + 20]
    mov [web_fbtn_y2], edx
    cmp ebx, [web_vp_y]
    jl .is_adv
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    sub edx, 22
    cmp ebx, edx
    jg .is_adv
    push esi
    mov ecx, 72
    mov edx, 20
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    add eax, 10
    add ebx, 2
    mov esi, str_inp_go
    mov edi, COL_BLACK
    call gfx_draw_string
    pop esi
.is_adv:
    add dword [wb_cx], 80
    jmp .skip_tag_end
.t_img:
    mov edi, str_attr_alt
    call web_get_attr
    jnc .skip_tag_end
    push esi
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .im_d
    mov esi, [web_vp_y]
    add esi, [web_vp_h]
    sub esi, 16
    cmp ebx, esi
    jg .im_d
    mov esi, str_img_pfx
    mov edi, 0x00FFB800
    call gfx_draw_string
.im_d:
    add dword [wb_cx], 48
    pop esi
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
.t_link:
    test dl, dl
    jnz .link_close
    mov byte [wb_link], 1
    mov dword [wb_link_slot], 0
    mov edi, str_attr_href
    call web_get_attr
    jnc .skip_tag_end
    ; Record clickable link hitbox
    mov eax, [web_link_cnt]
    cmp eax, WEB_MAX_LINKS
    jae .skip_tag_end
    imul edi, eax, WEB_LINK_SZ
    add edi, web_links
    mov ebx, [wb_cx]
    mov [edi + 0], ebx
    mov ebx, [wb_cy]
    mov [edi + 4], ebx
    mov ebx, [wb_cx]
    add ebx, 48
    mov [edi + 8], ebx
    mov ebx, [wb_cy]
    add ebx, 16
    mov [edi + 12], ebx
    mov [edi + 16], edx
    mov [edi + 20], ecx
    mov [wb_link_slot], edi
    inc dword [web_link_cnt]
    jmp .skip_tag_end
.link_close:
    mov byte [wb_link], 0
    mov dword [wb_link_slot], 0
    jmp .skip_tag_end
.t_code:
    mov byte [wb_code], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_code], 0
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
    popad
    ret

web_newline:
    push eax
    mov eax, [wb_left]
    cmp [wb_cx], eax
    je .done
    mov [wb_cx], eax
    add dword [wb_cy], 18
    mov byte [wb_last_sp], 1
.done:
    pop eax
    ret

web_pick_color:
    cmp byte [wb_hlevel], 1
    jne .c2
    mov edi, [thm_accent]
    ret
.c2:
    cmp byte [wb_hlevel], 2
    jne .c3
    mov edi, 0x00FFB800
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x000000C0
    ret
.c3:
    cmp byte [wb_hlevel], 3
    jne .c_th
    mov edi, 0x0050E890
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x00008000
    ret
.c_th:
    cmp byte [wb_th], 1
    jne .c_link
    mov edi, [thm_accent]
    ret
.c_link:
    cmp byte [wb_link], 1
    jne .c_code
    mov edi, 0x0040C0FF
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x000000EE
    ret
.c_code:
    cmp byte [wb_code], 1
    jne .c_bold
    mov edi, 0x0050E890
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x00006000
    ret
.c_bold:
    cmp byte [wb_bold], 1
    jne .c_it
    mov edi, 0x00FFFFFF
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x00800000
    ret
.c_it:
    cmp byte [wb_italic], 1
    jne .c_def
    mov edi, 0x00A0D8F0
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x00404060
    ret
.c_def:
    mov edi, [thm_panel_fg]
.ret:
    ret

; Extended HTML entity decoder (handles &#NNN;, &apos;, &mdash;, &copy;, &bull;, etc.)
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
.nd:
    mov esi, edx
    cmp eax, 126
    jbe .n_ok
    mov eax, '-'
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
    jnc .e_def
    add esi, 5
    mov al, '*'
    ret
.e_def:
    mov al, '&'
    ret

; ----------------------------------------------------------------------------
; Browser State, Tags & Built-in Pages
; ----------------------------------------------------------------------------
web_edit_mode:      db 0
web_url_focus:      db 1
web_cur_tls:        db 0
web_skip_hist:      db 0
web_scroll_y:       dd 0
web_redir_depth:    dd 0
web_url_len:        dd 0
web_dst_ip:         dd 0
web_dst_port:       dw 80
web_host_ptr:       dd 0
web_path_ptr:       dd 0
web_hist_cnt:       dd 0
web_hist_idx:       dd -1
web_link_cnt:       dd 0
wb_link_slot:       dd 0
wb_attr_needle:     dd 0

web_form_present:   db 0
web_form_focus:     db 0
web_form_val_len:   dd 0
web_fbox_x1:        dd 0
web_fbox_y1:        dd 0
web_fbox_x2:        dd 0
web_fbox_y2:        dd 0
web_fbtn_x1:        dd 0
web_fbtn_y1:        dd 0
web_fbtn_x2:        dd 0
web_fbtn_y2:        dd 0
web_form_action:    times 96 db 0
web_form_name:      times 28 db 0
web_form_val:       times 64 db 0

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
wb_link:            db 0
wb_code:            db 0
wb_skip:            db 0
wb_quote:           db 0
wb_th:              db 0
wb_hlevel:          db 0
wb_last_sp:         db 1
wb_cur_href:        dd 0
wb_cur_hlen:        dd 0

web_url_buf:        times 128 db 0
web_redir_buf:      times 128 db 0
web_host_buf:       times 48 db 0
web_page_title:     times 40 db 0
web_hist_buf:       times (WEB_HIST_MAX * WEB_HIST_SZ) db 0
web_links:          times (WEB_MAX_LINKS * WEB_LINK_SZ) db 0
web_bkm_raw:        times 4096 db 0

str_web_home_url:   db "about:hackos", 0
str_web_bkm_url:    db "about:bookmarks", 0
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
str_fn_bookmarks:   db "bookmarks.txt", 0
str_bkm_saved:      db "Bookmark saved!", 0
str_bkm_nofs:       db "Format HackFS to save", 0
str_def_q:          db "q", 0
str_inp_go:         db "Submit", 0
str_img_pfx:        db "[IMG]", 0

str_wb_back:        db "<", 0
str_wb_fwd:         db ">", 0
str_wb_clr:         db "X", 0
str_wb_go:          db "Go", 0
str_wb_star:        db "*", 0
str_wb_bkm:         db "Bkm", 0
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
str_tg_p:           db "p", 0
str_tg_div:         db "div", 0
str_tg_br:          db "br", 0
str_tg_hr:          db "hr", 0
str_tg_li:          db "li", 0
str_tg_bq:          db "blockquote", 0
str_tg_tr:          db "tr", 0
str_tg_th:          db "th", 0
str_tg_td:          db "td", 0
str_tg_form:        db "form", 0
str_tg_input:       db "input", 0
str_tg_img:         db "img", 0
str_tg_b:           db "b", 0
str_tg_strong:      db "strong", 0
str_tg_i:           db "i", 0
str_tg_em:          db "em", 0
str_tg_a:           db "a", 0
str_tg_code:        db "code", 0
str_tg_pre:         db "pre", 0

str_attr_href:      db "href=", 0
str_attr_action:    db "action=", 0
str_attr_type:      db "type=", 0
str_attr_name:      db "name=", 0
str_attr_alt:       db "alt=", 0
str_val_submit:     db "submit", 0
str_val_hidden:     db "hidden", 0

str_ent_mdash:      db "&mdash;", 0
str_ent_ndash:      db "&ndash;", 0
str_ent_copy:       db "&copy;", 0
str_ent_bull:       db "&bull;", 0

str_bkm_hdr_html:
    db "<html><head><title>Bookmarks</title></head><body>"
    db "<h1>Saved Bookmarks</h1><hr><ul>", 0
str_bkm_li_open:    db '<li><a href="', 0
str_bkm_li_close:   db "</a></li>", 0
str_bkm_ftr_html:
    db "</ul><hr><p>Click <b>*</b> on any page to add it to <code>bookmarks.txt</code>.</p></body></html>", 0
str_bkm_default:
    db "https://example.com|Example Domain (TLS 1.3)", 10
    db "https://lite.duckduckgo.com/lite/|DuckDuckGo Lite", 10
    db "http://frogfind.com|FrogFind Search", 10
    db "http://68k.news|68k News", 10
    db "file://index.htm|HackFS Local Home", 10, 0

html_home_doc:
    db "<html><head><title>HackOS Web v0.7</title></head><body>"
    db "<h1>HackOS Rich Browser v0.7 // TLS 1.3</h1><hr>"
    db "<p>Native <b>TLS 1.3</b> (X25519 + SHA-256 + AES-128-GCM) &amp; clickable links!</p>"
    db "<table><tr><th>Site</th><th>Proto</th><th>Description</th></tr>"
    db '<tr><td><a href="https://example.com">example.com</a></td><td>HTTPS</td><td>Live TLS 1.3 test</td></tr>'
    db '<tr><td><a href="http://frogfind.com">frogfind.com</a></td><td>HTTP</td><td>Retro search engine</td></tr>'
    db '<tr><td><a href="http://68k.news">68k.news</a></td><td>HTTP</td><td>Compact news headlines</td></tr>'
    db '<tr><td><a href="file://index.htm">index.htm</a></td><td>HackFS</td><td>Local editable page</td></tr>'
    db "</table>"
    db '<form action="http://frogfind.com/"><p>Quick Search: '
    db '<input type="text" name="q"> <input type="submit" value="Search"></p></form>'
    db "<blockquote>Click <b>Bkm</b> for bookmarks, <b>*</b> to save, or <b>HTML</b> to edit!</blockquote>"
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
