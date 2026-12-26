; ============================================================================
; HackOS Kernel - Proof-of-Concept Cyber HTML Web Browser (v0.3)
; ============================================================================
; Features:
;   - Address bar (clickable) + [Go] + [Home] + [HTML]/[View] toggle + [Up]/[Dn]
;   - Real HTTP/1.0 GET fetch over bare-metal TCP/IP (http://<ip>[:port][/path])
;   - Built-in showcase HTML page (about:hackos)
;   - Direct Raw HTML Editor mode ([HTML]) -> edit tags live & click [View]!
;   - Pure-assembly HTML parser supporting h1/h2/h3, p/div/br, hr, li,
;     b/strong, i/em, a (underlined), code/pre, title extraction, script/style
;     skip, and &amp; / &lt; / &gt; / &quot; / &nbsp; entity decoding.
; ============================================================================

WEB_EDIT_MAX    equ 4096

web_init:
    pushad
    mov byte [web_edit_mode], 0
    mov byte [web_url_focus], 1
    mov dword [web_scroll_y], 0
    mov dword [web_redir_depth], 0
    call web_load_home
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

    mov esi, html_home_doc
    mov edi, HTML_BUF_ADDR
    call copy_z_adv
    mov byte [edi], 0
    mov [html_body_ptr], dword HTML_BUF_ADDR
    sub edi, HTML_BUF_ADDR
    mov [html_body_len], edi

    mov esi, str_web_local
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    mov dword [web_scroll_y], 0
    call web_extract_title
    popad
    ret

; Navigate to URL string at ESI (supports http:// redirects & https:// notice)
web_navigate_str:
    pushad
    mov dword [web_redir_depth], 0
.nav_enter:
    ; Trim leading spaces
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

    ; Check "about:hackos"
    mov esi, web_url_buf
    mov edi, str_web_home_url
    call str_icmp_eq
    jnc .chk_https
    call web_load_home
    popad
    ret

.chk_https:
    ; Case-insensitive check for "https://"
    mov esi, web_url_buf
    mov edi, str_web_https
    call str_prefix_ci
    jnc .chk_http
    mov esi, html_https_doc
    mov edi, HTML_BUF_ADDR
    call copy_z_adv
    mov byte [edi], 0
    mov [html_body_ptr], dword HTML_BUF_ADDR
    sub edi, HTML_BUF_ADDR
    mov [html_body_len], edi
    mov esi, str_web_https_st
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    call web_extract_title
    popad
    ret

.chk_http:
    ; Strip optional "http://" prefix (case-insensitive)
    mov esi, web_url_buf
    mov edi, str_web_http
    call str_prefix_ci
    jnc .no_scheme
    add esi, 7
.no_scheme:
    ; Save host start for HTTP Host header
    mov [web_host_ptr], esi

    ; Parse IPv4 address; if not an IPv4 literal, resolve via UDP DNS!
    call net_parse_ipv4
    jc .got_ip
    push esi
    call net_dns_resolve
    pop esi
    jc .got_ip
    mov esi, str_web_dnsfail
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    mov esi, html_dns_err_doc
    mov edi, HTML_BUF_ADDR
    call copy_z_adv
    mov byte [edi], 0
    mov [html_body_ptr], dword HTML_BUF_ADDR
    sub edi, HTML_BUF_ADDR
    mov [html_body_len], edi
    call web_extract_title
    popad
    ret
.got_ip:
    mov [web_dst_ip], eax
    mov word [web_dst_port], 80

    ; Advance past IP/host to optional :port and /path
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
    jmp .do_fetch
.got_path:
    mov [web_path_ptr], esi

.do_fetch:
    ; Copy clean host string (up to '/')
    mov esi, [web_host_ptr]
    mov edi, web_host_buf
    mov ecx, 44
.hc:
    lodsb
    test al, al
    jz .hc_d
    cmp al, '/'
    je .hc_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .hc
.hc_d:
    mov byte [edi], 0

    mov eax, [web_dst_ip]
    mov bx, [web_dst_port]
    mov esi, web_host_buf
    mov edi, [web_path_ptr]
    call net_http_get
    jnc .fetch_fail

    ; Check HTTP 3xx redirect (e.g. "HTTP/1.0 302 ...")
    cmp byte [http_status_str + 9], '3'
    jne .render_ok
    cmp dword [web_redir_depth], 2
    jae .render_ok

    ; Scan raw HTTP headers in HTML_BUF_ADDR for "Location:" (case-insensitive)
    mov esi, HTML_BUF_ADDR
.loc_scan:
    cmp byte [esi], 0
    je .render_ok
    cmp dword [esi], 0x0A0D0A0D         ; "\r\n\r\n"
    je .render_ok
    cmp word [esi], 0x0A0A              ; "\n\n"
    je .render_ok
    mov edi, str_hdr_loc
    call str_prefix_ci
    jc .got_loc
    inc esi
    jmp .loc_scan

.got_loc:
    add esi, 9                          ; skip "Location:"
.loc_sp:
    cmp byte [esi], ' '
    jne .loc_val
    inc esi
    jmp .loc_sp
.loc_val:
    ; Relative path redirect (starts with '/')?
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
    ; Copy Location URL to web_redir_buf and follow
    mov edi, web_redir_buf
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
    inc dword [web_redir_depth]
    mov esi, web_redir_buf
    jmp .nav_enter

.render_ok:
    call web_extract_title
    popad
    ret

.fetch_fail:
    mov esi, html_err_doc
    mov edi, HTML_BUF_ADDR
    call copy_z_adv
    mov byte [edi], 0
    mov [html_body_ptr], dword HTML_BUF_ADDR
    sub edi, HTML_BUF_ADDR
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
    ; Skip to '>'
.skip_gt:
    mov al, [esi]
    test al, al
    jz .done
    inc esi
    cmp al, '>'
    jne .skip_gt
    ; Copy title text until '<'
    mov edi, web_page_title
    mov ecx, 32
.cp_t:
    mov al, [esi]
    test al, al
    jz .done_t
    cmp al, '<'
    je .done_t
    mov [edi], al
    inc edi
    inc esi
    dec ecx
    jnz .cp_t
.done_t:
    mov byte [edi], 0
    jmp .done
.next:
    inc esi
    jmp .scan
.done:
    popad
    ret

; Case-insensitive tag match: ESI vs NUL-terminated EDI; ends on >, /, space, NUL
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

; Handle keyboard input when Browser is active
web_handle_key:
    pushad
    cmp byte [web_edit_mode], 1
    je .edit_html
    ; Scroll shortcuts always work in View mode
    cmp al, 0x81                        ; Left
    je .sc_up
    cmp al, 0x83                        ; Up
    je .sc_up
    cmp al, 0x82                        ; Right
    je .sc_dn
    cmp al, 0x84                        ; Down
    je .sc_dn
    ; Any printable key, Backspace, or Enter edits & submits the URL bar directly!
    mov byte [web_url_focus], 1
    jmp .edit_url
.sc_up:
    cmp dword [web_scroll_y], 0
    je .done
    sub dword [web_scroll_y], 36
    jns .sc_ok
    mov dword [web_scroll_y], 0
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
    jge .done
    ; URL box x in [6..266)
    cmp eax, 6
    jl .done
    cmp eax, 266
    jge .chk_clr
    mov byte [web_url_focus], 1
    mov byte [web_edit_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_clr:
    ; [X] clear URL button x in [268..290)
    cmp eax, 268
    jl .done
    cmp eax, 290
    jge .chk_go
    mov byte [web_url_buf], 0
    mov dword [web_url_len], 0
    mov byte [web_url_focus], 1
    mov byte [web_edit_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_go:
    cmp eax, 294
    jl .done
    cmp eax, 328
    jge .chk_home
    mov byte [web_url_focus], 1
    mov esi, web_url_buf
    call web_navigate_str
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_home:
    cmp eax, 332
    jl .done
    cmp eax, 378
    jge .chk_mode
    mov byte [web_url_focus], 1
    mov byte [web_edit_mode], 0
    call web_load_home
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_mode:
    cmp eax, 382
    jl .done
    cmp eax, 432
    jge .chk_up
    xor byte [web_edit_mode], 1
    mov byte [web_url_focus], 1
    call web_extract_title
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_up:
    cmp eax, 436
    jl .done
    cmp eax, 468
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
    cmp eax, 472
    jl .done
    cmp eax, 504
    jge .done
    add dword [web_scroll_y], 36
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

    ; URL box (x=6..266, w=260) with neon-cyan focus outline & blinking caret
    mov eax, [cli_x]
    add eax, 6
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
    cmp byte [web_url_focus], 1
    jne .ub_txt
    cmp dword [cur_win_active], 1
    jne .ub_txt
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
.ub_txt:
    ; Horizontal scroll so rightmost 30 chars & caret stay visible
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
    ; Blinking vertical caret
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
    mov eax, 268
    mov ebx, 4
    mov ecx, 22
    mov esi, str_wb_clr
    call diag_draw_btn

    mov eax, 294
    mov ebx, 4
    mov ecx, 34
    mov esi, str_wb_go
    call diag_draw_btn

    mov eax, 332
    mov ebx, 4
    mov ecx, 46
    mov esi, str_wb_home
    call diag_draw_btn

    mov eax, 382
    mov ebx, 4
    mov ecx, 50
    mov esi, str_wb_html
    cmp byte [web_edit_mode], 1
    jne .md_btn
    mov esi, str_wb_view
.md_btn:
    call diag_draw_btn

    mov eax, 436
    mov ebx, 4
    mov ecx, 32
    mov esi, str_wb_up
    call diag_draw_btn

    mov eax, 472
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

    ; Render either raw HTML editor or parsed HTML view
    cmp byte [web_edit_mode], 1
    je .draw_raw_editor
    call web_render_html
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
    sub edx, 16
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
    ; Bottom status bar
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

    mov eax, [cli_x]
    add eax, 240
    mov esi, http_status_str
    mov edi, [thm_accent]
    cmp byte [theme_id], 1
    jne .st_col
    mov edi, COL_NAVY
.st_col:
    call gfx_draw_string

    popad
    ret

; ----------------------------------------------------------------------------
; web_render_html: pure-assembly HTML parser & renderer inside viewport
; ----------------------------------------------------------------------------
web_render_html:
    pushad
    mov eax, [web_vp_x]
    add eax, 10
    mov [wb_left], eax
    mov [wb_cx], eax
    mov eax, [web_vp_x]
    add eax, [web_vp_w]
    sub eax, 14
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
    mov byte [wb_hlevel], 0
    mov byte [wb_last_sp], 1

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

    ; Collapse whitespace
    cmp al, ' '
    je .ws
    cmp al, 10
    je .ws
    cmp al, 13
    je .ws
    cmp al, 9
    je .ws

    ; Entity decode (&amp; &lt; &gt; &quot; &nbsp;)
    cmp al, '&'
    jne .emit
    call web_decode_entity
    jmp .emit

.ws:
    cmp byte [wb_last_sp], 1
    je .next_ch
    mov byte [wb_last_sp], 1
    mov al, ' '
    jmp .emit_al

.emit:
    mov byte [wb_last_sp], 0
.emit_al:
    ; Word wrap if cx + 8 > right
    mov edx, [wb_cx]
    add edx, 8
    cmp edx, [wb_right]
    jle .pos_ok
    call web_newline
.pos_ok:
    ; Draw only if vertically inside viewport
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .adv_x
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    sub edx, 16
    cmp ebx, edx
    jg .adv_x

    ; Select foreground color by active HTML tag style
    push esi
    call web_pick_color
    mov cl, al
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov esi, edi
    call gfx_draw_char

    ; Underline for <a> links or <h1>
    cmp byte [wb_link], 1
    jne .no_ul
    push ecx
    add ebx, 14
    mov ecx, 8
    call gfx_hline
    pop ecx
.no_ul:
    pop esi

.adv_x:
    add dword [wb_cx], 8
.next_ch:
    inc esi
    jmp .loop

.handle_tag:
    inc esi
    xor dl, dl                          ; dl = 1 if closing tag
    cmp byte [esi], '/'
    jne .tag_open
    mov dl, 1
    inc esi
.tag_open:
    ; Match tag name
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
    ; Draw H1 underline rule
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
    add dword [wb_cy], 6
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
    mov byte [wb_link], 1
    test dl, dl
    jz .skip_tag_end
    mov byte [wb_link], 0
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
    jne .c_link
    mov edi, 0x0050E890
    cmp byte [theme_id], 1
    jne .ret
    mov edi, 0x00008000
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

; Decodes &amp; &lt; &gt; &quot; &nbsp; starting at ESI (advances ESI past ';')
web_decode_entity:
    cmp dword [esi], 0x706D6126         ; "&amp"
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
    cmp dword [esi], 0x6F757126         ; "&quo"
    jne .e_nb
    cmp word [esi + 4], 0x3B74          ; "t;"
    jne .e_nb
    add esi, 5
    mov al, '"'
    ret
.e_nb:
    cmp dword [esi], 0x73626E26         ; "&nbs"
    jne .e_def
    cmp word [esi + 4], 0x3B70          ; "p;"
    jne .e_def
    add esi, 5
    mov al, ' '
    ret
.e_def:
    mov al, '&'
    ret

; ----------------------------------------------------------------------------
; Browser State, Tags & Built-in Pages
; ----------------------------------------------------------------------------
web_edit_mode:  db 0
web_url_focus:  db 1
web_scroll_y:   dd 0
web_redir_depth: dd 0
web_url_len:    dd 0
web_dst_ip:     dd 0
web_dst_port:   dw 80
web_host_ptr:   dd 0
web_path_ptr:   dd 0

web_vp_x:       dd 0
web_vp_y:       dd 0
web_vp_w:       dd 0
web_vp_h:       dd 0
wb_left:        dd 0
wb_right:       dd 0
wb_cx:          dd 0
wb_cy:          dd 0
wb_bold:        db 0
wb_italic:      db 0
wb_link:        db 0
wb_code:        db 0
wb_skip:        db 0
wb_hlevel:      db 0
wb_last_sp:     db 1

web_url_buf:    times 128 db 0
web_redir_buf:  times 128 db 0
web_host_buf:   times 48 db 0
web_page_title: times 40 db 0

str_web_home_url: db "about:hackos", 0
str_web_local:    db "LOCAL HTML", 0
str_web_root:     db "/", 0
str_web_http:     db "http://", 0
str_web_https:    db "https://", 0
str_hdr_loc:      db "location:", 0
str_web_https_st: db "HTTPS redirect (HTTP only)", 0
str_web_badurl:   db "ERR: Bad URL", 0
str_web_dnsfail:  db "ERR: DNS lookup failed", 0

str_wb_clr:     db "X", 0

str_wb_go:      db "Go", 0
str_wb_home:    db "Home", 0
str_wb_html:    db "HTML", 0
str_wb_view:    db "View", 0
str_wb_up:      db "Up", 0
str_wb_dn:      db "Dn", 0

str_tag_title:  db "title", 0
str_tg_head:    db "head", 0
str_tg_style:   db "style", 0
str_tg_script:  db "script", 0
str_tg_h1:      db "h1", 0
str_tg_h2:      db "h2", 0
str_tg_h3:      db "h3", 0
str_tg_p:       db "p", 0
str_tg_div:     db "div", 0
str_tg_br:      db "br", 0
str_tg_hr:      db "hr", 0
str_tg_li:      db "li", 0
str_tg_b:       db "b", 0
str_tg_strong:  db "strong", 0
str_tg_i:       db "i", 0
str_tg_em:      db "em", 0
str_tg_a:       db "a", 0
str_tg_code:    db "code", 0
str_tg_pre:     db "pre", 0

html_home_doc:
    db "<html><head><title>HackOS Web</title></head><body>"
    db "<h1>HackOS Cyber Browser v0.5</h1>"
    db "<p>Just <b>type any URL</b> above and press <b>Enter</b> (click <b>X</b> to clear).</p>"
    db "<hr><h2>Plain-HTTP Retro Sites</h2><ul>"
    db "<li><a>http://frogfind.com</a> - search engine</li>"
    db "<li><a>http://68k.news</a> - news headlines</li>"
    db "<li><a>http://neverssl.com</a> - captive portal test</li>"
    db "<li><code>http://10.0.2.2:8089/</code> (QEMU host)</li>"
    db "</ul><p>Click <b>HTML</b> above to edit tags live!</p>"
    db "</body></html>", 0

html_https_doc:
    db "<html><head><title>HTTPS Not Supported</title></head><body>"
    db "<h1>HTTPS (TLS) Not Supported</h1><hr>"
    db "<p>HackOS v0.5 supports plain <code>http://</code> only (no TLS yet).</p>"
    db "<p>Try a retro plain-HTTP site:</p><ul>"
    db "<li><a>http://frogfind.com</a></li>"
    db "<li><a>http://68k.news</a></li>"
    db "<li><a>http://neverssl.com</a></li></ul>"
    db "</body></html>", 0

html_err_doc:
    db "<html><head><title>Fetch Error</title></head><body>"
    db "<h1>Connection Failed</h1><hr>"
    db "<p>Could not fetch the requested page. Check <code>ifconfig</code> in Terminal.</p>"
    db "</body></html>", 0

html_dns_err_doc:
    db "<html><head><title>DNS Error</title></head><body>"
    db "<h1>DNS Lookup Failed</h1><hr>"
    db "<p>Could not resolve hostname. Check <code>ifconfig</code> or run <code>dhcp</code> in Terminal.</p>"
    db "<p>You can also try a numeric IPv4 address directly.</p>"
    db "</body></html>", 0
