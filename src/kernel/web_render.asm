; ============================================================================
; HackOS Navigator 95 - HTML 3.2/4.0 Renderer, CSS, Tables, Forms & Viewers
; ============================================================================

; ----------------------------------------------------------------------------
; Hardened Tag & Quote-Aware Attribute Engine
; ----------------------------------------------------------------------------
; web_skip_tag_end: advances ESI past closing '>', respecting "..." and '...'
web_skip_tag_end:
    push eax
    push ebx
    xor bl, bl                          ; quote char (0, '"', or "'")
.l:
    mov al, [esi]
    test al, al
    jz .done
    inc esi
    test bl, bl
    jz .noq
    cmp al, bl
    jne .l
    xor bl, bl
    jmp .l
.noq:
    cmp al, '"'
    je .setq
    cmp al, "'"
    je .setq
    cmp al, '>'
    jne .l
    jmp .done
.setq:
    mov bl, al
    jmp .l
.done:
    pop ebx
    pop eax
    ret

; web_tag_match_ci: ESI=tag start (after '<' or '</'), EDI=lowercase tag name
web_tag_match_ci:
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
    jb .aok
    cmp al, 'Z'
    ja .aok
    add al, 32
.aok:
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

; web_get_attr: ESI=inside open tag, EDI=attr name ending in '=' (e.g. "href=")
; Word-boundary checked & quote-aware! Returns CF=1, EDX=val_ptr, ECX=val_len
web_get_attr:
    push eax
    push ebx
    push esi
    push edi
    mov [wb_attr_needle], edi
    mov bh, 0                           ; quote state while scanning
.scan:
    mov al, [esi]
    test al, al
    jz .nf
    test bh, bh
    jz .nq
    cmp al, bh
    jne .nx
    xor bh, bh
    jmp .nx
.nq:
    cmp al, '>'
    je .nf
    cmp al, '"'
    je .sq
    cmp al, "'"
    je .sq
    ; Only match attribute at whitespace boundary!
    mov bl, [esi - 1]
    cmp bl, ' '
    je .try
    cmp bl, 9
    je .try
    cmp bl, 10
    je .try
    cmp bl, 13
    je .try
    cmp bl, '/'
    jne .nx
.try:
    mov edi, [wb_attr_needle]
    call web_str_prefix_ci
    jnc .nx
    ; Advance past needle
    push esi
    mov esi, edi
    call str_len
    pop esi
    add esi, eax
    call web_skip_ows
    mov bl, 0
    cmp byte [esi], '"'
    je .qval
    cmp byte [esi], "'"
    je .qval
    jmp .val
.qval:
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
    cmp al, 10
    je .ok
    cmp al, 13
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
.sq:
    mov bh, al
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

; web_unescape_attr: unescapes EDX (len ECX) into web_attr_unesc (NUL-term)
web_unescape_attr:
    pushad
    mov esi, edx
    mov edi, web_attr_unesc
    mov ebp, web_attr_unesc + WEB_URL_MAX - 1
.l:
    test ecx, ecx
    jle .done
    cmp edi, ebp
    jae .done
    mov al, [esi]
    cmp al, '&'
    jne .st
    push ebx
    mov ebx, esi
    call web_decode_entity
    mov edx, esi
    sub edx, ebx                        ; extra bytes consumed by entity
    pop ebx
    sub ecx, edx
    jle .last
    jmp .st
.last:
    mov [edi], al
    inc edi
    jmp .done
.st:
    mov [edi], al
    inc edi
    inc esi
    dec ecx
    jmp .l
.done:
    mov byte [edi], 0
    popad
    ret

; ----------------------------------------------------------------------------
; Metadata Extraction (called by app_files.asm too — NO network calls!)
; ----------------------------------------------------------------------------
web_extract_title:
    pushad
    mov byte [web_page_title], 0
    mov byte [web_base_url], 0
    mov dword [web_url_cursor], 0
    mov eax, [web_url_len]
    mov [web_url_cursor], eax
    mov byte [web_form_parsed], 0
    mov dword [web_form_cnt], 0
    mov dword [web_ctrl_cnt], 0
    mov dword [web_hid_cnt], 0
    mov dword [web_opt_cnt], 0

    mov esi, [html_body_ptr]
    test esi, esi
    jz .done
.scan:
    mov al, [esi]
    test al, al
    jz .after_scan
    cmp al, '<'
    jne .nx
    inc esi
    mov edi, str_wb_tg_title
    call web_tag_match_ci
    jnc .ck_base
    call web_skip_tag_end
    mov edi, web_page_title
    mov ecx, 40
.cp_t:
    mov al, [esi]
    test al, al
    jz .done_t
    cmp al, '<'
    je .done_t
    cmp al, 10
    je .tsp
    cmp al, 13
    je .tnx
    test al, 0x80
    jz .t_ent
    call web_decode_utf8
    jmp .t_st
.t_ent:
    cmp al, '&'
    jne .t_st
    call web_decode_entity
.t_st:
    mov [edi], al
    inc edi
    dec ecx
    jnz .tnx
    jmp .done_t
.tsp:
    mov byte [edi], ' '
    inc edi
    dec ecx
    jz .done_t
.tnx:
    inc esi
    jmp .cp_t
.done_t:
    mov byte [edi], 0
    jmp .scan

.ck_base:
    mov edi, str_wb_tg_base
    call web_tag_match_ci
    jnc .nx
    mov edi, str_wb_at_href
    call web_get_attr
    jnc .nx
    push esi
    mov esi, edx
    cmp ecx, WEB_URL_MAX - 1
    jbe .bc
    mov ecx, WEB_URL_MAX - 1
.bc:
    mov edi, web_base_url
    rep movsb
    mov byte [edi], 0
    pop esi
.nx:
    inc esi
    jmp .scan

.after_scan:
    call web_parse_css_blocks
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Hardened CSS Parser (strips /* comments */, handles @media { } nesting)
; ----------------------------------------------------------------------------
web_parse_css_blocks:
    pushad
    mov dword [web_css_cnt], 0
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
    mov edi, str_wb_tg_style
    call web_tag_match_ci
    jnc .find_st
    call web_skip_tag_end
    xor edx, edx                        ; brace depth inside <style>
.rule_l:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '<'
    jne .chk_cmt
    cmp byte [esi + 1], '/'
    je .find_st
    inc esi
    jmp .rule_l
.chk_cmt:
    cmp word [esi], '/*'
    jne .skip_ws
    add esi, 2
.sk_c:
    mov al, [esi]
    test al, al
    jz .done
    cmp word [esi], '*/'
    je .sk_ce
    inc esi
    jmp .sk_c
.sk_ce:
    add esi, 2
    jmp .rule_l
.skip_ws:
    cmp al, ' '
    je .swn
    cmp al, 9
    je .swn
    cmp al, 10
    je .swn
    cmp al, 13
    je .swn
    cmp al, '}'
    jne .chk_at
    test edx, edx
    jz .swn
    dec edx
.swn:
    inc esi
    jmp .rule_l
.chk_at:
    ; Skip @media / @import blocks safely
    cmp al, '@'
    jne .got_sel
.sk_at:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '{'
    je .at_b
    cmp al, ';'
    je .swn
    inc esi
    jmp .sk_at
.at_b:
    inc edx
    inc esi
    jmp .rule_l
.got_sel:
    mov byte [wb_css_kind], 1           ; 1=tag, 2=.class, 3=#id
    cmp al, '.'
    jne .ck_id
    mov byte [wb_css_kind], 2
    inc esi
    jmp .cp_sel
.ck_id:
    cmp al, '#'
    jne .cp_sel
    mov byte [wb_css_kind], 3
    inc esi
.cp_sel:
    mov edi, wb_css_name
    mov ecx, 34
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
    cmp al, 10
    je .cs_d
    cmp al, 13
    je .cs_d
    test ecx, ecx
    jz .cs_skip
    mov [edi], al
    inc edi
    dec ecx
.cs_skip:
    inc esi
    jmp .cs_l
.cs_d:
    mov byte [edi], 0
.find_b:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '<'
    je .find_st
    inc esi
    cmp al, '{'
    jne .find_b
    xor bl, bl                          ; flags: bit0=display:none, bit1=has_fg, bit3=bold
    mov dword [wb_css_fg], 0
.dec_l:
    mov al, [esi]
    test al, al
    jz .done
    cmp al, '<'
    je .find_st
    cmp al, '}'
    je .dec_end
    mov edi, str_wb_css_disp
    call web_str_prefix_ci
    jnc .dec_nx
    add esi, 7
.ds_sp:
    mov al, [esi]
    cmp al, ' '
    je .dsa
    cmp al, ':'
    je .dsa
    cmp al, 9
    jne .ds_ck
.dsa:
    inc esi
    jmp .ds_sp
.ds_ck:
    mov edi, str_wb_css_none
    call web_str_prefix_ci
    jnc .dec_nx
    or bl, 1
.dec_nx:
    inc esi
    jmp .dec_l
.dec_end:
    inc esi
    test bl, bl
    jz .rule_l
    mov ecx, [web_css_cnt]
    cmp ecx, WEB_CSS_MAX
    jae .rule_l
    imul edi, ecx, WEB_CSS_SZ
    add edi, web_css_rules
    mov al, [wb_css_kind]
    mov [edi + 0], al
    mov [edi + 1], bl
    mov eax, [wb_css_fg]
    mov [edi + 4], eax
    push esi
    mov esi, wb_css_name
    add edi, 12
    mov ecx, 35
    call web_copy_bounded
    pop esi
    inc dword [web_css_cnt]
    jmp .rule_l
.fnx:
    inc esi
    jmp .find_st
.done:
    popad
    ret

; Exact whitespace-delimited class/id/inline-style display:none checker
web_check_display_none:
    push eax
    push ebx
    push ecx
    push edx
    push esi
    push edi
    ; 1. Inline style="...display:none..."
    mov edi, str_wb_at_style
    call web_get_attr
    jnc .chk_class
    push esi
    mov esi, edx
.is_l:
    test ecx, ecx
    jz .is_no
    mov edi, str_wb_css_disp
    call web_str_prefix_ci
    jnc .is_nx
    add esi, 7
.is_sp:
    mov al, [esi]
    cmp al, ' '
    je .isa
    cmp al, ':'
    je .isa
    cmp al, 9
    jne .is_ck
.isa:
    inc esi
    jmp .is_sp
.is_ck:
    mov edi, str_wb_css_none
    call web_str_prefix_ci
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
    cmp dword [web_css_cnt], 0
    je .no
    mov edi, str_wb_at_class
    call web_get_attr
    jnc .chk_id
    ; Check each whitespace-delimited token against kind==2 rules
    xor ebx, ebx
.cr_l:
    cmp ebx, [web_css_cnt]
    jae .chk_id
    imul eax, ebx, WEB_CSS_SZ
    add eax, web_css_rules
    cmp byte [eax + 0], 2
    jne .cr_nx
    test byte [eax + 1], 1
    jz .cr_nx
    push esi
    push edi
    mov esi, edx
    lea edi, [eax + 12]
    call web_token_list_has
    pop edi
    pop esi
    jc .yes
.cr_nx:
    inc ebx
    jmp .cr_l

.chk_id:
    mov edi, str_wb_at_id
    call web_get_attr
    jnc .no
    xor ebx, ebx
.ir_l:
    cmp ebx, [web_css_cnt]
    jae .no
    imul eax, ebx, WEB_CSS_SZ
    add eax, web_css_rules
    cmp byte [eax + 0], 3
    jne .ir_nx
    test byte [eax + 1], 1
    jz .ir_nx
    push esi
    push edi
    mov esi, edx
    lea edi, [eax + 12]
    call web_token_list_has
    pop edi
    pop esi
    jc .yes
.ir_nx:
    inc ebx
    jmp .ir_l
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

; Exact CI token match in ESI (len ECX) vs NUL-term EDI
web_token_list_has:
    push eax
    push ebx
    push ecx
    push esi
    push edi
.scan:
    test ecx, ecx
    jz .no
    cmp byte [esi], ' '
    je .sp
    cmp byte [esi], 9
    je .sp
    ; Match token
    push esi
    push ecx
    push edi
.ml:
    mov bl, [edi]
    test bl, bl
    jz .mend
    test ecx, ecx
    jz .mfail
    mov al, [esi]
    cmp al, ' '
    je .mfail
    cmp al, 9
    je .mfail
    cmp al, 'A'
    jb .aok
    cmp al, 'Z'
    ja .aok
    add al, 32
.aok:
    cmp bl, 'A'
    jb .bok
    cmp bl, 'Z'
    ja .bok
    add bl, 32
.bok:
    cmp al, bl
    jne .mfail
    inc esi
    inc edi
    dec ecx
    jmp .ml
.mend:
    test ecx, ecx
    jz .myes
    cmp byte [esi], ' '
    je .myes
    cmp byte [esi], 9
    je .myes
.mfail:
    pop edi
    pop ecx
    pop esi
    ; Skip rest of token
.skt:
    test ecx, ecx
    jz .no
    cmp byte [esi], ' '
    je .scan
    cmp byte [esi], 9
    je .scan
    inc esi
    dec ecx
    jmp .skt
.sp:
    inc esi
    dec ecx
    jmp .scan
.myes:
    pop edi
    pop ecx
    pop esi
    pop edi
    pop esi
    pop ecx
    pop ebx
    pop eax
    stc
    ret
.no:
    pop edi
    pop esi
    pop ecx
    pop ebx
    pop eax
    clc
    ret

; ----------------------------------------------------------------------------
; Color Parsing (Full 16 HTML 3.2/VGA Named Colors + #RRGGBB + #RGB)
; ----------------------------------------------------------------------------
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
    mov edi, str_wb_c_black
    call web_str_prefix_ci
    mov eax, 0x00000000
    jc .lift
    mov edi, str_wb_c_navy
    call web_str_prefix_ci
    mov eax, 0x00000080
    jc .lift
    mov edi, str_wb_c_green
    call web_str_prefix_ci
    mov eax, 0x00008000
    jc .lift
    mov edi, str_wb_c_teal
    call web_str_prefix_ci
    mov eax, 0x00008080
    jc .lift
    mov edi, str_wb_c_maroon
    call web_str_prefix_ci
    mov eax, 0x00800000
    jc .lift
    mov edi, str_wb_c_purple
    call web_str_prefix_ci
    mov eax, 0x00800080
    jc .lift
    mov edi, str_wb_c_olive
    call web_str_prefix_ci
    mov eax, 0x00808000
    jc .lift
    mov edi, str_wb_c_silver
    call web_str_prefix_ci
    mov eax, 0x00C0C0C0
    jc .ok
    mov edi, str_wb_c_gray
    call web_str_prefix_ci
    mov eax, 0x0090A0B0
    jc .ok
    mov edi, str_wb_c_red
    call web_str_prefix_ci
    mov eax, 0x00E84040
    jc .ok
    mov edi, str_wb_c_lime
    call web_str_prefix_ci
    mov eax, 0x0040E870
    jc .ok
    mov edi, str_wb_c_yellow
    call web_str_prefix_ci
    mov eax, 0x00FFE040
    jc .ok
    mov edi, str_wb_c_blue
    call web_str_prefix_ci
    mov eax, 0x0040A0FF
    jc .ok
    mov edi, str_wb_c_cyan
    call web_str_prefix_ci
    mov eax, 0x0000F0FF
    jc .ok
    mov edi, str_wb_c_magenta
    call web_str_prefix_ci
    mov eax, 0x00FF40C0
    jc .ok
    mov edi, str_wb_c_orange
    call web_str_prefix_ci
    mov eax, 0x00FFA030
    jc .ok
    mov edi, str_wb_c_white
    call web_str_prefix_ci
    mov eax, 0x00FFFFFF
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
    mov bl, [esi]
    push eax
    mov al, bl
    call web_hex_nib_al
    mov bl, al
    pop eax
    jnc .fail
    movzx ebx, bl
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
    shl eax, 8
    mov bl, [esi]
    push eax
    mov al, bl
    call web_hex_nib_al
    mov bl, al
    pop eax
    jnc .fail
    movzx ebx, bl
    mov edx, ebx
    shl edx, 4
    or edx, ebx
    or eax, edx
    inc esi
    dec ecx
    jnz .h3
.lift:
    cmp byte [theme_id], 1
    je .ok
    cmp byte [web_paper_mode], 1
    je .ok
    ; On dark Cyber themes, brighten dark colors for legibility
    mov ebx, eax
    shr ebx, 16
    and ebx, 0xFF
    mov edx, eax
    shr edx, 8
    and edx, 0xFF
    mov ecx, eax
    and ecx, 0xFF
    mov esi, ebx
    add esi, edx
    add esi, ecx
    cmp esi, 64
    jae .lm
    mov eax, 0x00C8E8FF
    jmp .ok
.lm:
    cmp esi, 200
    jae .ok
    add ebx, 48
    cmp ebx, 255
    jbe .rk
    mov ebx, 255
.rk:
    add edx, 90
    cmp edx, 255
    jbe .gk
    mov edx, 255
.gk:
    add ecx, 48
    cmp ecx, 255
    jbe .bk
    mov ecx, 255
.bk:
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

web_col_push:
    push ebx
    mov ebx, [wb_col_sp]
    cmp ebx, WEB_COL_STACK_MAX
    jae .d
    mov [wb_col_stack + ebx*4], eax
    inc dword [wb_col_sp]
.d:
    pop ebx
    ret

web_col_pop:
    cmp dword [wb_col_sp], 0
    je .d
    dec dword [wb_col_sp]
.d:
    ret

; ----------------------------------------------------------------------------
; Find-in-Page Scanner
; ----------------------------------------------------------------------------
web_find_scan:
    pushad
    mov dword [web_find_cnt], 0
    mov dword [web_find_cur], 0
    cmp dword [web_find_len], 0
    je .done
    mov esi, [html_body_ptr]
    test esi, esi
    jz .done
.l:
    cmp byte [esi], 0
    je .done
    cmp dword [web_find_cnt], WEB_FIND_MAX
    jae .done
    ; Skip HTML tags when in HTML mode
    cmp byte [web_view_mode], WEB_VIEW_HTML
    jne .chk
    cmp byte [esi], '<'
    jne .chk
    call web_skip_tag_end
    jmp .l
.chk:
    mov edi, web_find_buf
    call web_str_prefix_ci
    jnc .nx
    mov ecx, [web_find_cnt]
    mov [web_find_hits + ecx*8 + 0], esi
    mov dword [web_find_hits + ecx*8 + 4], 0
    inc dword [web_find_cnt]
.nx:
    inc esi
    jmp .l
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Main HTML Layout & Renderer
; ----------------------------------------------------------------------------
web_render_html:
    pushad
    mov dword [web_link_cnt], 0
    mov dword [web_anc_cnt], 0
    mov dword [wb_cur_form], 0
    mov dword [wb_ctrl_cur_idx], 0
    mov dword [wb_hid_cur_idx], 0

    mov eax, [web_vp_x]
    add eax, 10
    mov [wb_left], eax
    mov [wb_cx], eax
    mov eax, [web_vp_x]
    add eax, [web_vp_w]
    sub eax, 24                         ; leave room for 16px scrollbar
    mov [wb_right], eax
    mov eax, [web_vp_y]
    add eax, 8
    mov [wb_start_y], eax
    sub eax, [web_scroll_y]
    mov [wb_cy], eax

    ; Reset style counters
    mov byte [wb_bold], 0
    mov byte [wb_italic], 0
    mov byte [wb_under], 0
    mov byte [wb_strike], 0
    mov byte [wb_mark], 0
    mov byte [wb_small], 0
    mov byte [wb_big], 0
    mov byte [wb_code], 0
    mov byte [wb_pre], 0
    mov byte [wb_quote], 0
    mov byte [wb_th], 0
    mov byte [wb_hlevel], 0
    mov byte [wb_fsize], 0
    mov byte [wb_link], 0
    mov byte [wb_link_vis], 0
    mov byte [wb_in_head], 0
    mov byte [wb_in_style], 0
    mov byte [wb_in_script], 0
    mov byte [wb_in_select], 0
    mov dword [wb_cur_select_ctrl], -1
    mov byte [wb_in_textarea], 0
    mov byte [wb_center], 0
    mov byte [wb_line_centered], 0
    mov byte [wb_last_sp], 1
    mov byte [wb_at_line_start], 1
    mov dword [wb_line_h], 18
    mov dword [wb_col_sp], 0
    mov dword [wb_hide_depth], 0
    mov dword [wb_list_sp], 0
    mov dword [wb_tbl_sp], 0
    mov dword [wb_in_cell], 0
    mov dword [wb_link_slot], 0
    mov dword [wb_cur_href], 0
    mov dword [wb_cur_hlen], 0
    mov dword [wb_page_fg], 0
    mov dword [wb_page_link], 0
    mov dword [wb_page_bg], 0
    mov eax, [wb_left]
    mov [wb_tbl_outer_l], eax
    mov eax, [wb_right]
    mov [wb_tbl_outer_r], eax

    ; If Paper Mode on a Cyber theme, fill viewport white
    cmp byte [web_paper_mode], 1
    jne .start_parse
    cmp byte [theme_id], 1
    je .start_parse
    mov eax, [web_vp_x]
    mov ebx, [web_vp_y]
    mov ecx, [web_vp_w]
    sub ecx, 16
    mov edx, [web_vp_h]
    mov esi, COL_WHITE
    call gfx_fill_rect

.start_parse:
    mov byte [wb_in_noscript], 0
    mov dword [js_hitbox_cnt], 0
    mov esi, [html_body_ptr]
    test esi, esi
    jz .done

.loop:
    mov al, [esi]
    test al, al
    jz .done

    ; Skip HTML comment <!-- ... -->
    cmp byte [wb_in_script], 1
    jne .chk_html_cmt
    ; Inside <script>: ONLY look for </script (so '<' in JS code never breaks HTML!)
    cmp al, '<'
    jne .next_ch
    cmp byte [esi + 1], '/'
    jne .next_ch
    push esi
    add esi, 2
    mov edi, str_wb_tg_script
    call web_tag_match_ci
    pop esi
    jnc .next_ch
    mov byte [wb_in_script], 0
    add esi, 2
    jmp .skip_end

.chk_html_cmt:
    cmp al, '<'
    jne .not_tag
    cmp byte [esi + 1], '!'
    jne .chk_stray_lt
    cmp byte [esi + 2], '-'
    jne .chk_stray_lt
    cmp byte [esi + 3], '-'
    jne .chk_stray_lt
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

.chk_stray_lt:
    ; Stray '<' followed by space/digit/=/</NUL renders literally!
    mov ah, [esi + 1]
    test ah, ah
    jz .not_tag
    cmp ah, ' '
    je .not_tag
    cmp ah, '<'
    je .not_tag
    cmp ah, '='
    je .not_tag
    cmp ah, '0'
    jb .handle_tag
    cmp ah, '9'
    jbe .not_tag
    jmp .handle_tag

.not_tag:
    cmp byte [wb_in_head], 0
    jne .next_ch
    cmp byte [wb_in_style], 0
    jne .next_ch
    cmp byte [wb_in_script], 0
    jne .next_ch
    cmp byte [wb_in_noscript], 0
    jne .next_ch
    cmp byte [wb_in_select], 0
    jne .next_ch
    cmp byte [wb_in_textarea], 0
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

    ; Record Find-in-page match doc Y for auto-scroll
    cmp dword [web_find_cnt], 0
    je .no_fhit
    push eax
    push ebx
    mov ebx, [web_find_cur]
    cmp ebx, [web_find_cnt]
    jae .fh_pop
    cmp esi, [web_find_hits + ebx*8 + 0]
    jne .fh_pop
    mov eax, [wb_cy]
    sub eax, [wb_start_y]
    add eax, [web_scroll_y]
    mov [web_find_hits + ebx*8 + 4], eax
.fh_pop:
    pop ebx
    pop eax
.no_fhit:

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
    cmp byte [wb_last_sp], 1
    jne .no_wrap
    cmp byte [wb_pre], 1
    je .no_wrap
    mov ecx, [wb_cx]
    cmp ecx, [wb_left]
    jle .no_wrap
    push eax
    call web_measure_word_px
    mov edx, eax
    pop eax
    add edx, [wb_cx]
    cmp edx, [wb_right]
    jle .no_wrap
    call web_newline
.no_wrap:
    mov byte [wb_last_sp], 0
    mov byte [wb_at_line_start], 0
.emit_al:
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
    call web_char_metrics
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
    mov edx, [wb_cy]
    add edx, [wb_line_h]
    cmp edx, [web_vp_y]
    jl .skip_draw
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp [wb_cy], edx
    jge .skip_draw

    ; Blockquote left accent bar
    cmp byte [wb_quote], 0
    je .no_bq
    push eax
    mov eax, [wb_left]
    sub eax, 10
    mov ebx, [wb_cy]
    mov ecx, 3
    mov edx, [wb_line_h]
    mov esi, [thm_accent]
    call gfx_fill_rect
    pop eax
.no_bq:

    ; Highlight <mark> or Find match or <code> pill
    mov byte [wb_in_fhl], 0
    cmp byte [wb_mark], 1
    jne .ck_fhl
    push eax
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov ecx, [wb_char_adv]
    mov edx, 16
    mov esi, 0x00FFD040
    call gfx_fill_rect
    pop eax
    jmp .pick_c
.ck_fhl:
    call web_is_in_find_match
    jnc .ck_cdbg
    mov byte [wb_in_fhl], 1
    push eax
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov ecx, [wb_char_adv]
    mov edx, 16
    mov esi, 0x00FFFF40
    test dl, dl
    jz .fhl_go
    mov esi, 0x00FFA020
.fhl_go:
    call gfx_fill_rect
    pop eax
    jmp .pick_c
.ck_cdbg:
    cmp byte [wb_code], 0
    je .pick_c
    cmp byte [theme_id], 1
    je .pick_c
    cmp byte [web_paper_mode], 1
    je .pick_c
    push eax
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov ecx, [wb_char_adv]
    mov edx, 16
    mov esi, 0x000A1B24
    call gfx_fill_rect
    pop eax

.pick_c:
    call web_pick_style_color
    mov cl, al
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov esi, edi
    call gfx_draw_char_styled

    ; Underline (<a> or <u>)
    cmp byte [wb_link], 1
    je .do_ul
    cmp byte [wb_under], 0
    je .ck_st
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
.ck_st:
    cmp byte [wb_strike], 0
    je .ck_lbox
    push eax
    push ebx
    add ebx, 8
    mov ecx, [wb_char_adv]
    call gfx_hline
    pop ebx
    pop eax
.ck_lbox:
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
    xor dl, dl                          ; dl = 1 if closing tag </...>
    cmp byte [esi], '/'
    jne .tag_open
    mov dl, 1
    inc esi
.tag_open:
    ; HTML5 omitted </head> recovery: <body> always exits head/style/script
    mov edi, str_wb_tg_body
    call web_tag_match_ci
    jnc .to_head
    test dl, dl
    jnz .to_head
    mov byte [wb_in_head], 0
    mov byte [wb_in_style], 0
    mov byte [wb_in_script], 0
    jmp .t_body
.to_head:
    mov edi, str_wb_tg_head
    call web_tag_match_ci
    jc .t_head
    mov edi, str_wb_tg_style
    call web_tag_match_ci
    jc .t_style
    mov edi, str_wb_tg_script
    call web_tag_match_ci
    jc .t_script
    mov edi, str_wb_tg_noscript
    call web_tag_match_ci
    jc .t_noscript
    ; Skip raw modern tags whose inner markup would dump XML/garbage as text
    mov edi, str_wb_tg_svg
    call web_tag_match_ci
    jc .t_noscript_always
    mov edi, str_wb_tg_template
    call web_tag_match_ci
    jc .t_noscript_always
    mov edi, str_wb_tg_canvas
    call web_tag_match_ci
    jc .t_noscript_always
    cmp byte [wb_in_head], 0
    jne .skip_end
    cmp byte [wb_in_style], 0
    jne .skip_end
    cmp byte [wb_in_script], 0
    jne .skip_end

    ; Close <select> or <textarea> cleanly
    cmp byte [wb_in_select], 1
    jne .ck_ta
    mov edi, str_wb_tg_select
    call web_tag_match_ci
    jc .sel_close
    test dl, dl
    jnz .skip_end
    mov edi, str_wb_tg_option
    call web_tag_match_ci
    jnc .skip_end
    call web_handle_option_tag
    jmp .skip_end
.sel_close:
    test dl, dl
    jz .skip_end
    mov byte [wb_in_select], 0
    jmp .skip_end
.ck_ta:
    cmp byte [wb_in_textarea], 1
    jne .ck_hide
    mov edi, str_wb_tg_textarea
    call web_tag_match_ci
    jnc .skip_end
    test dl, dl
    jz .skip_end
    mov byte [wb_in_textarea], 0
    jmp .skip_end

.ck_hide:
    cmp dword [wb_hide_depth], 0
    je .not_hidden
    test dl, dl
    jz .h_open
    dec dword [wb_hide_depth]
    jmp .skip_end
.h_open:
    mov edi, str_wb_tg_br
    call web_tag_match_ci
    jc .skip_end
    mov edi, str_wb_tg_hr
    call web_tag_match_ci
    jc .skip_end
    mov edi, str_wb_tg_img
    call web_tag_match_ci
    jc .skip_end
    mov edi, str_wb_tg_input
    call web_tag_match_ci
    jc .skip_end
    inc dword [wb_hide_depth]
    jmp .skip_end

.not_hidden:
    test dl, dl
    jnz .dispatch
    ; Record element id="..." anchor for #fragment jumps
    mov edi, str_wb_at_id
    call web_get_attr
    jnc .chk_dn
    call web_record_anchor
.chk_dn:
    xor dl, dl                          ; web_get_attr(id=) clobbered DL!
    call web_check_display_none
    jnc .dispatch
    mov dword [wb_hide_depth], 1
    jmp .skip_end

.dispatch:
    mov edi, str_wb_tg_body
    call web_tag_match_ci
    jc .t_body
    mov edi, str_wb_tg_h1
    call web_tag_match_ci
    jc .t_h1
    mov edi, str_wb_tg_h2
    call web_tag_match_ci
    jc .t_h2
    mov edi, str_wb_tg_h3
    call web_tag_match_ci
    jc .t_h3
    mov edi, str_wb_tg_h4
    call web_tag_match_ci
    jc .t_h3
    mov edi, str_wb_tg_h5
    call web_tag_match_ci
    jc .t_h3
    mov edi, str_wb_tg_h6
    call web_tag_match_ci
    jc .t_h3
    mov edi, str_wb_tg_p
    call web_tag_match_ci
    jc .t_block
    mov edi, str_wb_tg_div
    call web_tag_match_ci
    jc .t_block
    mov edi, str_wb_tg_section
    call web_tag_match_ci
    jc .t_block
    mov edi, str_wb_tg_article
    call web_tag_match_ci
    jc .t_block
    mov edi, str_wb_tg_header
    call web_tag_match_ci
    jc .t_block
    mov edi, str_wb_tg_footer
    call web_tag_match_ci
    jc .t_block
    mov edi, str_wb_tg_nav
    call web_tag_match_ci
    jc .t_block
    mov edi, str_wb_tg_center
    call web_tag_match_ci
    jc .t_center
    mov edi, str_wb_tg_br
    call web_tag_match_ci
    jc .t_br
    mov edi, str_wb_tg_hr
    call web_tag_match_ci
    jc .t_hr
    mov edi, str_wb_tg_ul
    call web_tag_match_ci
    jc .t_ul
    mov edi, str_wb_tg_ol
    call web_tag_match_ci
    jc .t_ol
    mov edi, str_wb_tg_li
    call web_tag_match_ci
    jc .t_li
    mov edi, str_wb_tg_dt
    call web_tag_match_ci
    jc .t_dt
    mov edi, str_wb_tg_dd
    call web_tag_match_ci
    jc .t_dd
    mov edi, str_wb_tg_bq
    call web_tag_match_ci
    jc .t_bq
    mov edi, str_wb_tg_table
    call web_tag_match_ci
    jc .t_table
    mov edi, str_wb_tg_tr
    call web_tag_match_ci
    jc .t_tr
    mov edi, str_wb_tg_th
    call web_tag_match_ci
    jc .t_th
    mov edi, str_wb_tg_td
    call web_tag_match_ci
    jc .t_td
    mov edi, str_wb_tg_frame
    call web_tag_match_ci
    jc .t_frame
    mov edi, str_wb_tg_form
    call web_tag_match_ci
    jc .t_form
    mov edi, str_wb_tg_input
    call web_tag_match_ci
    jc .t_input
    mov edi, str_wb_tg_button
    call web_tag_match_ci
    jc .t_button
    mov edi, str_wb_tg_select
    call web_tag_match_ci
    jc .t_select
    mov edi, str_wb_tg_textarea
    call web_tag_match_ci
    jc .t_textarea
    mov edi, str_wb_tg_img
    call web_tag_match_ci
    jc .t_img
    mov edi, str_wb_tg_font
    call web_tag_match_ci
    jc .t_font
    mov edi, str_wb_tg_b
    call web_tag_match_ci
    jc .t_bold
    mov edi, str_wb_tg_strong
    call web_tag_match_ci
    jc .t_bold
    mov edi, str_wb_tg_i
    call web_tag_match_ci
    jc .t_italic
    mov edi, str_wb_tg_em
    call web_tag_match_ci
    jc .t_italic
    mov edi, str_wb_tg_u
    call web_tag_match_ci
    jc .t_under
    mov edi, str_wb_tg_s
    call web_tag_match_ci
    jc .t_strike
    mov edi, str_wb_tg_del
    call web_tag_match_ci
    jc .t_strike
    mov edi, str_wb_tg_strike
    call web_tag_match_ci
    jc .t_strike
    mov edi, str_wb_tg_mark
    call web_tag_match_ci
    jc .t_mark
    mov edi, str_wb_tg_small
    call web_tag_match_ci
    jc .t_small
    mov edi, str_wb_tg_big
    call web_tag_match_ci
    jc .t_big
    mov edi, str_wb_tg_a
    call web_tag_match_ci
    jc .t_link
    mov edi, str_wb_tg_code
    call web_tag_match_ci
    jc .t_code
    mov edi, str_wb_tg_tt
    call web_tag_match_ci
    jc .t_code
    mov edi, str_wb_tg_kbd
    call web_tag_match_ci
    jc .t_code
    mov edi, str_wb_tg_pre
    call web_tag_match_ci
    jc .t_pre
    jmp .skip_end

.t_head:
    mov byte [wb_in_head], 1
    test dl, dl
    jz .skip_end
    mov byte [wb_in_head], 0
    jmp .skip_end
.t_style:
    mov byte [wb_in_style], 1
    test dl, dl
    jz .skip_end
    mov byte [wb_in_style], 0
    jmp .skip_end
.t_script:
    mov byte [wb_in_script], 1
    test dl, dl
    jz .skip_end
    mov byte [wb_in_script], 0
    jmp .skip_end
.t_noscript:
    cmp byte [web_js_enabled], 1
    jne .skip_end
.t_noscript_always:
    mov byte [wb_in_noscript], 1
    test dl, dl
    jz .skip_end
    mov byte [wb_in_noscript], 0
    jmp .skip_end

.t_body:
    test dl, dl
    jnz .skip_end
    mov edi, str_wb_at_bgcolor
    call web_get_attr
    jnc .bd_fg
    call web_parse_color
    jnc .bd_fg
    mov [wb_page_bg], eax
    cmp byte [web_paper_mode], 1
    je .bd_fill
    cmp byte [theme_id], 1
    jne .bd_fg
.bd_fill:
    pushad
    mov eax, [web_vp_x]
    mov ebx, [web_vp_y]
    mov ecx, [web_vp_w]
    sub ecx, 16
    mov edx, [web_vp_h]
    mov esi, [wb_page_bg]
    call gfx_fill_rect
    popad
.bd_fg:
    mov edi, str_wb_at_text
    call web_get_attr
    jnc .bd_l
    call web_parse_color
    jnc .bd_l
    mov [wb_page_fg], eax
.bd_l:
    mov edi, str_wb_at_link
    call web_get_attr
    jnc .skip_end
    call web_parse_color
    jnc .skip_end
    mov [wb_page_link], eax
    jmp .skip_end

.t_center:
    call web_newline
    test dl, dl
    jnz .c_off
    inc byte [wb_center]
    jmp .skip_end
.c_off:
    cmp byte [wb_center], 0
    je .skip_end
    dec byte [wb_center]
    jmp .skip_end

.t_h1:
    call web_newline
    test dl, dl
    jnz .h1_c
    mov byte [wb_hlevel], 1
    mov dword [wb_line_h], 36
    jmp .skip_end
.h1_c:
    mov byte [wb_hlevel], 0
    call web_newline
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .h1p
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .h1p
    push esi
    mov eax, [wb_left]
    mov ecx, [wb_right]
    sub ecx, eax
    mov esi, [thm_accent]
    call gfx_hline
    pop esi
.h1p:
    add dword [wb_cy], 6
    jmp .skip_end

.t_h2:
    call web_newline
    test dl, dl
    jnz .h2_c
    mov byte [wb_hlevel], 2
    mov dword [wb_line_h], 22
    jmp .skip_end
.h2_c:
    mov byte [wb_hlevel], 0
    call web_newline
    jmp .skip_end

.t_h3:
    call web_newline
    test dl, dl
    jnz .h3_c
    mov byte [wb_hlevel], 3
    mov dword [wb_line_h], 20
    jmp .skip_end
.h3_c:
    mov byte [wb_hlevel], 0
    call web_newline
    jmp .skip_end

.t_block:
    call web_newline
    test dl, dl
    jz .skip_end
    add dword [wb_cy], 4
    jmp .skip_end

.t_br:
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
    jmp .skip_end

.t_hr:
    call web_newline
    mov ebx, [wb_cy]
    add ebx, 4
    cmp ebx, [web_vp_y]
    jl .hrd
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .hrd
    push esi
    mov eax, [wb_left]
    mov ecx, [wb_right]
    sub ecx, eax
    mov esi, [thm_bevel_lo]
    call gfx_hline
    inc ebx
    mov esi, [thm_bevel_hi]
    call gfx_hline
    pop esi
.hrd:
    add dword [wb_cy], 12
    jmp .skip_end

.t_ul:
    call web_newline
    test dl, dl
    jnz .ul_pop
    mov eax, [wb_list_sp]
    cmp eax, WEB_LIST_DEPTH_MAX
    jae .skip_end
    mov dword [wb_list_num + eax*4], 0
    inc dword [wb_list_sp]
    jmp .skip_end
.ul_pop:
    cmp dword [wb_list_sp], 0
    je .skip_end
    dec dword [wb_list_sp]
    jmp .skip_end

.t_ol:
    call web_newline
    test dl, dl
    jnz .ul_pop
    mov eax, [wb_list_sp]
    cmp eax, WEB_LIST_DEPTH_MAX
    jae .skip_end
    mov dword [wb_list_num + eax*4], 1
    inc dword [wb_list_sp]
    jmp .skip_end

.t_li:
    test dl, dl
    jnz .skip_end
    call web_newline
    xor ecx, ecx
    mov ebx, [wb_cy]
    mov eax, [wb_list_sp]
    test eax, eax
    jz .li_def_b
    dec eax
    mov ecx, eax
    imul ecx, 16
    mov edx, [wb_list_num + eax*4]
    test edx, edx
    jnz .li_ord
.li_def_b:
    cmp ebx, [web_vp_y]
    jl .li_adv
    mov edi, [web_vp_y]
    add edi, [web_vp_h]
    cmp ebx, edi
    jge .li_adv
    push esi
    mov eax, [wb_left]
    add eax, ecx
    add eax, 8
    add ebx, 5
    mov ecx, 5
    mov edx, 5
    mov esi, [thm_accent2]
    call gfx_fill_rect
    pop esi
    jmp .li_adv
.li_ord:
    cmp ebx, [web_vp_y]
    jl .li_inc
    mov edi, [web_vp_y]
    add edi, [web_vp_h]
    cmp ebx, edi
    jge .li_inc
    push esi
    push eax
    push ecx
    mov eax, edx
    mov edi, web_num_tmp
    call fmt_dec
    pop ecx
    mov eax, [wb_left]
    add eax, ecx
    add eax, 2
    mov esi, web_num_tmp
    mov edi, [thm_accent]
    call gfx_draw_string
    pop eax
    pop esi
.li_inc:
    inc dword [wb_list_num + eax*4]
.li_adv:
    mov eax, [wb_list_sp]
    test eax, eax
    jz .lia1
    dec eax
.lia1:
    imul eax, 16
    add eax, [wb_left]
    add eax, 24
    mov [wb_cx], eax
    mov byte [wb_last_sp], 1
    jmp .skip_end

.t_dt:
    call web_newline
    mov byte [wb_bold], 1
    test dl, dl
    jz .skip_end
    mov byte [wb_bold], 0
    jmp .skip_end
.t_dd:
    call web_newline
    mov eax, [wb_left]
    add eax, 24
    mov [wb_cx], eax
    jmp .skip_end

.t_bq:
    call web_newline
    test dl, dl
    jnz .bq_off
    inc byte [wb_quote]
    add dword [wb_left], 16
    mov eax, [wb_left]
    mov [wb_cx], eax
    jmp .skip_end
.bq_off:
    cmp byte [wb_quote], 0
    je .skip_end
    dec byte [wb_quote]
    sub dword [wb_left], 16
    mov eax, [wb_left]
    mov [wb_cx], eax
    jmp .skip_end

; --- Nested Tables (stack depth 4, up to 8 columns) ---
.t_table:
    call web_newline
    test dl, dl
    jnz .tb_off
    cmp dword [wb_tbl_sp], WEB_TBL_DEPTH_MAX
    jae .skip_end
    cmp dword [wb_tbl_sp], 0
    je .tb_push
    call web_table_push_state
.tb_push:
    inc dword [wb_tbl_sp]
    mov byte [wb_in_cell], 0
    mov eax, [wb_left]
    mov [wb_tbl_outer_l], eax
    mov eax, [wb_right]
    mov [wb_tbl_outer_r], eax
    call web_calc_table_cols
    jmp .skip_end
.tb_off:
    cmp dword [wb_tbl_sp], 0
    je .skip_end
    call web_table_close_row
    dec dword [wb_tbl_sp]
    cmp dword [wb_tbl_sp], 0
    je .tb_root_done
    call web_table_pop_state
    jmp .skip_end
.tb_root_done:
    mov eax, [wb_tbl_outer_l]
    mov [wb_left], eax
    mov [wb_cx], eax
    mov eax, [wb_tbl_outer_r]
    mov [wb_right], eax
    mov byte [wb_in_cell], 0
    add dword [wb_cy], 4
    mov byte [wb_at_line_start], 1
    jmp .skip_end

.t_tr:
    cmp dword [wb_tbl_sp], 0
    je .skip_end
    test dl, dl
    jnz .tr_c
    cmp byte [wb_in_cell], 1
    jne .tr_s
    call web_table_close_row
.tr_s:
    mov eax, [wb_cy]
    mov [wb_row_top_y], eax
    add eax, 18
    mov [wb_row_max_y], eax
    mov dword [wb_tbl_col], 0
    jmp .skip_end
.tr_c:
    call web_table_close_row
    jmp .skip_end

.t_th:
    test dl, dl
    jnz .th_c
    mov byte [wb_th], 1
    jmp .cell_open
.th_c:
    mov byte [wb_th], 0
    jmp .skip_end
.t_td:
    test dl, dl
    jnz .skip_end
.cell_open:
    cmp dword [wb_tbl_sp], 0
    je .skip_end
    cmp byte [wb_in_cell], 1
    jne .cs_np
    mov eax, [wb_cy]
    add eax, [wb_line_h]
    cmp eax, [wb_row_max_y]
    jbe .cs_np
    mov [wb_row_max_y], eax
.cs_np:
    mov eax, [wb_tbl_col]
    cmp eax, WEB_TBL_COLS_MAX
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
    ; Header shade for <th>
    cmp byte [wb_th], 1
    jne .cs_adv
    cmp edx, [web_vp_y]
    jl .cs_adv
    push esi
    mov esi, [web_vp_y]
    add esi, [web_vp_h]
    cmp edx, esi
    pop esi
    jge .cs_adv
    push esi
    mov eax, ebx
    mov ebx, edx
    mov edx, 20
    mov esi, 0x00102838
    cmp byte [theme_id], 1
    je .th_l
    cmp byte [web_paper_mode], 1
    jne .th_bg
.th_l:
    mov esi, 0x00D8E4F0
.th_bg:
    call gfx_fill_rect
    pop esi
.cs_adv:
    inc dword [wb_tbl_col]
.cs_nx:
    mov byte [wb_last_sp], 1
    jmp .skip_end

; Frameset fallback: render clickable frame link card
.t_frame:
    test dl, dl
    jnz .skip_end
    mov edi, str_wb_at_src
    call web_get_attr
    jnc .skip_end
    call web_newline
    push esi
    mov [wb_cur_href], edx
    mov [wb_cur_hlen], ecx
    mov byte [wb_link], 1
    call web_alloc_link_slot
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    mov esi, str_wb_frame_lbl
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 64
    mov edi, web_attr_unesc
    mov ecx, [wb_cur_hlen]
    cmp ecx, 48
    jbe .fr_cp
    mov ecx, 48
.fr_cp:
    push esi
    mov esi, [wb_cur_href]
    rep movsb
    mov byte [edi], 0
    pop esi
    mov esi, web_attr_unesc
    mov edi, 0x0040C0FF
    call gfx_draw_string
    mov byte [wb_link], 0
    mov dword [wb_link_slot], 0
    pop esi
    call web_newline
    jmp .skip_end

; Inline style tags (nesting-counted!)
.t_font:
    test dl, dl
    jnz .font_c
    mov edi, str_wb_at_color
    call web_get_attr
    jnc .f_sz
    call web_parse_color
    jnc .f_sz
    call web_col_push
.f_sz:
    mov edi, str_wb_at_size
    call web_get_attr
    jnc .skip_end
    cmp byte [edx], '6'
    jb .skip_end
    mov byte [wb_fsize], 2
    mov dword [wb_line_h], 36
    jmp .skip_end
.font_c:
    call web_col_pop
    mov byte [wb_fsize], 0
    jmp .skip_end

.t_bold:
    test dl, dl
    jnz .b_d
    inc byte [wb_bold]
    jmp .skip_end
.b_d: cmp byte [wb_bold], 0
    je .skip_end
    dec byte [wb_bold]
    jmp .skip_end

.t_italic:
    test dl, dl
    jnz .i_d
    inc byte [wb_italic]
    jmp .skip_end
.i_d: cmp byte [wb_italic], 0
    je .skip_end
    dec byte [wb_italic]
    jmp .skip_end

.t_under:
    test dl, dl
    jnz .u_d
    inc byte [wb_under]
    jmp .skip_end
.u_d: cmp byte [wb_under], 0
    je .skip_end
    dec byte [wb_under]
    jmp .skip_end

.t_strike:
    test dl, dl
    jnz .s_d
    inc byte [wb_strike]
    jmp .skip_end
.s_d: cmp byte [wb_strike], 0
    je .skip_end
    dec byte [wb_strike]
    jmp .skip_end

.t_mark:
    mov byte [wb_mark], 1
    test dl, dl
    jz .skip_end
    mov byte [wb_mark], 0
    jmp .skip_end
.t_small:
    mov byte [wb_small], 1
    test dl, dl
    jz .skip_end
    mov byte [wb_small], 0
    jmp .skip_end
.t_big:
    mov byte [wb_big], 1
    test dl, dl
    jz .skip_end
    mov byte [wb_big], 0
    jmp .skip_end
.t_code:
    test dl, dl
    jnz .cd_d
    inc byte [wb_code]
    jmp .skip_end
.cd_d: cmp byte [wb_code], 0
    je .skip_end
    dec byte [wb_code]
    jmp .skip_end
.t_pre:
    call web_newline
    test dl, dl
    jnz .pr_d
    mov byte [wb_pre], 1
    inc byte [wb_code]
    jmp .skip_end
.pr_d:
    mov byte [wb_pre], 0
    cmp byte [wb_code], 0
    je .skip_end
    dec byte [wb_code]
    jmp .skip_end

.t_link:
    test dl, dl
    jnz .link_c
    ; Record <a name="..."> anchor
    mov edi, str_wb_at_name
    call web_get_attr
    jnc .lk_href
    call web_record_anchor
.lk_href:
    mov edi, str_wb_at_href
    call web_get_attr
    jnc .skip_end
    mov byte [wb_link], 1
    mov [wb_cur_href], edx
    mov [wb_cur_hlen], ecx
    ; Check if visited (purple tint!)
    mov byte [wb_link_vis], 0
    push esi
    mov esi, edx
    call web_resolve_url
    cmp byte [web_res_url], 0
    je .lk_nv
    mov esi, web_res_url
    call web_visited_check
    jnc .lk_nv
    mov byte [wb_link_vis], 1
.lk_nv:
    pop esi
    call web_alloc_link_slot
    jmp .skip_end
.link_c:
    mov byte [wb_link], 0
    mov byte [wb_link_vis], 0
    mov dword [wb_link_slot], 0
    jmp .skip_end

; --- Multi-Control Interactive Forms ---
.t_form:
    test dl, dl
    jnz .skip_end
    mov eax, [web_form_cnt]
    cmp eax, WEB_MAX_FORMS
    jae .skip_end
    mov [wb_cur_form], eax
    cmp byte [web_form_parsed], 1
    je .fm_inc
    imul edi, eax, WEB_FORM_SZ
    add edi, web_forms
    mov byte [edi + WF_METHOD], 0
    mov byte [edi + WF_ACTION], 0
    push esi
    mov edi, str_wb_at_action
    call web_get_attr
    jnc .fm_m
    push edi
    mov edi, [wb_cur_form]
    imul edi, WEB_FORM_SZ
    add edi, web_forms + WF_ACTION
    cmp ecx, 254
    jbe .fac
    mov ecx, 254
.fac:
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    pop edi
.fm_m:
    pop esi
    push esi
    mov edi, str_wb_at_method
    call web_get_attr
    jnc .fm_pd
    mov esi, edx
    mov edi, str_wb_v_post
    call web_str_prefix_ci
    jnc .fm_pd
    mov edi, [wb_cur_form]
    imul edi, WEB_FORM_SZ
    add edi, web_forms
    mov byte [edi + WF_METHOD], 1
.fm_pd:
    pop esi
.fm_inc:
    inc dword [web_form_cnt]
    jmp .skip_end

.t_input:
    test dl, dl
    jnz .skip_end
    call web_handle_input_tag
    jmp .skip_end

.t_button:
    test dl, dl
    jnz .skip_end
    call web_handle_button_tag
    ; Skip inner text up to </button> so button label isn't rendered twice!
    call web_skip_tag_end
.sk_btn_end:
    mov al, [esi]
    test al, al
    jz .loop
    cmp al, '<'
    jne .sk_bnx
    cmp byte [esi + 1], '/'
    jne .sk_bnx
    push esi
    add esi, 2
    mov edi, str_wb_tg_button
    call web_tag_match_ci
    pop esi
    jnc .sk_bnx
    add esi, 2
    jmp .skip_end
.sk_bnx:
    inc esi
    jmp .sk_btn_end

.t_select:
    test dl, dl
    jnz .skip_end
    mov eax, [wb_ctrl_cur_idx]
    mov [wb_cur_select_ctrl], eax
    call web_handle_select_tag
    mov byte [wb_in_select], 1
    jmp .skip_end

.t_textarea:
    test dl, dl
    jnz .skip_end
    call web_handle_textarea_tag
    mov byte [wb_in_textarea], 1
    jmp .skip_end

; --- Inline Image ---
.t_img:
    test dl, dl
    jnz .skip_end
    mov edi, str_wb_at_src
    call web_get_attr
    jnc .img_ph
    push esi
    mov esi, edx
    call web_resolve_url
    mov esi, web_res_url
    call img_cache_find
    pop esi
    jnc .img_ph
    cmp byte [edi + IS_OK], 1
    jne .img_ph

    push esi
    mov ecx, [edi + IS_W]
    mov edx, [edi + IS_H]
    mov esi, [edi + IS_PIX]
    mov eax, [wb_cx]
    add eax, ecx
    cmp eax, [wb_right]
    jle .im_fit
    call web_newline
.im_fit:
    cmp byte [wb_center], 0
    je .im_drw
    cmp byte [wb_line_centered], 1
    je .im_drw
    mov eax, [wb_cx]
    cmp eax, [wb_left]
    jne .im_drw
    mov byte [wb_line_centered], 1
    mov eax, [wb_right]
    sub eax, [wb_left]
    sub eax, ecx
    jle .im_drw
    shr eax, 1
    add eax, [wb_left]
    mov [wb_cx], eax
.im_drw:
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    call gfx_blit_argb_clipped
    ; Expand enclosing <a> hitbox to cover clickable image!
    cmp byte [wb_link], 1
    jne .im_lh
    cmp dword [wb_link_slot], 0
    je .im_lh
    mov edi, [wb_link_slot]
    lea eax, [eax + ecx]
    cmp eax, [edi + 8]
    jle .im_hy
    mov [edi + 8], eax
.im_hy:
    lea ebx, [ebx + edx]
    cmp ebx, [edi + 12]
    jle .im_lh
    mov [edi + 12], ebx
.im_lh:
    lea eax, [edx + 4]
    cmp eax, [wb_line_h]
    jbe .im_adv
    mov [wb_line_h], eax
.im_adv:
    add [wb_cx], ecx
    add dword [wb_cx], 6
    pop esi
    jmp .skip_end

.img_ph:
    ; Win95 broken/alt image placeholder box with unescaped alt="..."
    push esi
    mov edi, str_wb_at_alt
    call web_get_attr
    mov eax, 64
    jnc .ph_noalt
    call web_unescape_attr
    push edx
    mov esi, web_attr_unesc
    call str_len
    lea eax, [eax*8 + 22]
    cmp eax, 180
    jbe .ph_w
    mov eax, 180
.ph_w:
    pop edx
    jmp .ph_draw
.ph_noalt:
    mov byte [web_attr_unesc], 0
.ph_draw:
    mov [wb_ph_w], eax
    mov ecx, eax
    mov eax, [wb_cx]
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .ph_adv
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp ebx, edx
    jge .ph_adv
    mov edx, 20
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov edi, 2
    call gfx_bevel_95
    ; Tiny retro 3-color icon
    add eax, 4
    add ebx, 5
    mov ecx, 10
    mov edx, 10
    mov esi, 0x00C00000
    call gfx_fill_rect
    add eax, 2
    add ebx, 2
    mov ecx, 6
    mov edx, 6
    mov esi, 0x0000A000
    call gfx_fill_rect
    add eax, 12
    sub ebx, 4
    mov esi, web_attr_unesc
    cmp byte [esi], 0
    jne .ph_txt
    mov esi, str_wb_img_lbl
.ph_txt:
    mov edi, COL_BLACK
    call gfx_draw_string
.ph_adv:
    mov ecx, [wb_ph_w]
    add ecx, 6
    add [wb_cx], ecx
    pop esi
    jmp .skip_end

.skip_end:
    call web_skip_tag_end
    jmp .loop

.done:
    mov byte [web_form_parsed], 1
    mov eax, [wb_cy]
    add eax, [wb_line_h]
    sub eax, [wb_start_y]
    add eax, [web_scroll_y]
    mov [web_content_h], eax
    ; Execute pending #fragment anchor scroll now that web_anchors is populated
    cmp byte [web_pending_anchor], 1
    jne .done_ret
    mov byte [web_pending_anchor], 0
    mov eax, [web_scroll_y]
    mov esi, web_frag_buf
    call web_scroll_to_anchor
    cmp eax, [web_scroll_y]
    je .done_ret
    mov byte [gui_full_dirty], 1
.done_ret:
    popad
    ret

; ----------------------------------------------------------------------------
; Form Control Layout, Edit, Reset & Submit
; ----------------------------------------------------------------------------
web_handle_input_tag:
    pushad
    mov ebx, WFC_TEXT
    mov edi, str_wb_at_type
    call web_get_attr
    jnc .got_kind
    push esi
    mov esi, edx
    mov edi, str_wb_v_hidden
    call web_str_prefix_ci
    jc .k_hid
    mov edi, str_wb_v_pwd
    call web_str_prefix_ci
    jc .k_pwd
    mov edi, str_wb_v_chk
    call web_str_prefix_ci
    jc .k_chk
    mov edi, str_wb_v_rad
    call web_str_prefix_ci
    jc .k_rad
    mov edi, str_wb_v_sub
    call web_str_prefix_ci
    jc .k_sub
    mov edi, str_wb_v_rst
    call web_str_prefix_ci
    jc .k_rst
    mov edi, str_wb_v_btn
    call web_str_prefix_ci
    jc .k_btn
    pop esi
    jmp .got_kind
.k_hid:
    pop esi
    cmp byte [web_form_parsed], 1
    je .done
    mov eax, [wb_hid_cur_idx]
    cmp eax, WEB_MAX_HIDDEN
    jae .done
    imul edi, eax, WEB_HIDDEN_SZ
    add edi, web_form_hiddens
    mov edx, [wb_cur_form]
    mov [edi + WH_FORM], edx
    push edi
    mov edi, str_wb_at_name
    call web_get_attr
    pop edi
    jnc .done
    push edi
    add edi, WH_NAME
    cmp ecx, 30
    jbe .hn
    mov ecx, 30
.hn:
    push esi
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    pop esi
    pop edi
    push edi
    mov edi, str_wb_at_value
    call web_get_attr
    pop edi
    jnc .hinc
    add edi, WH_VAL
    cmp ecx, 90
    jbe .hv
    mov ecx, 90
.hv:
    push esi
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    pop esi
.hinc:
    inc dword [wb_hid_cur_idx]
    inc dword [web_hid_cnt]
    jmp .done
.k_pwd: pop esi
    mov ebx, WFC_PASSWORD
    jmp .got_kind
.k_chk: pop esi
    mov ebx, WFC_CHECKBOX
    jmp .got_kind
.k_rad: pop esi
    mov ebx, WFC_RADIO
    jmp .got_kind
.k_sub: pop esi
    mov ebx, WFC_SUBMIT
    jmp .got_kind
.k_rst: pop esi
    mov ebx, WFC_RESET
    jmp .got_kind
.k_btn: pop esi
    mov ebx, WFC_BUTTON

.got_kind:
    ; Clear WFC_VAL on first parse pass for <input> so stale labels never leak
    cmp byte [web_form_parsed], 1
    je .gi_draw
    mov eax, [wb_ctrl_cur_idx]
    cmp eax, WEB_MAX_CTRLS
    jae .gi_draw
    imul edi, eax, WEB_CTRL_SZ
    add edi, web_form_ctrls
    mov byte [edi + WFC_VAL], 0
.gi_draw:
    call web_alloc_and_draw_ctrl
.done:
    popad
    ret

web_handle_option_tag:
    pushad
    cmp byte [web_form_parsed], 1
    je .done
    mov eax, [web_opt_cnt]
    cmp eax, WEB_MAX_OPTS
    jae .done
    mov ebx, [wb_cur_select_ctrl]
    imul edi, eax, WEB_OPT_SZ
    add edi, web_select_opts
    mov [edi + WO_CTRL], ebx
    mov byte [edi + WO_VAL], 0
    mov byte [edi + WO_LABEL], 0
    ; Extract optional value="..."
    push edi
    push esi
    mov edi, str_wb_at_value
    call web_get_attr
    pop esi
    pop edi
    jnc .get_lbl
    push esi
    push edi
    add edi, WO_VAL
    cmp ecx, 58
    jbe .vc
    mov ecx, 58
.vc:
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    pop edi
    pop esi
.get_lbl:
    call web_skip_tag_end
    push edi
    add edi, WO_LABEL
    mov ecx, 62
.lc:
    mov al, [esi]
    test al, al
    jz .ld
    cmp al, '<'
    je .ld
    cmp al, 10
    je .lsk
    cmp al, 13
    je .lsk
    test ecx, ecx
    jz .lsk
    mov [edi], al
    inc edi
    dec ecx
.lsk:
    inc esi
    jmp .lc
.ld:
    mov byte [edi], 0
    pop edi
    ; Default value = label if value attr omitted
    cmp byte [edi + WO_VAL], 0
    jne .seed_sel
    push esi
    push edi
    lea esi, [edi + WO_LABEL]
    add edi, WO_VAL
    mov ecx, 59
    call web_copy_bounded
    pop edi
    pop esi
.seed_sel:
    ; Seed parent select's WFC_VAL if empty
    imul edx, ebx, WEB_CTRL_SZ
    add edx, web_form_ctrls
    cmp byte [edx + WFC_VAL], 0
    jne .inc
    lea esi, [edi + WO_VAL]
    lea edi, [edx + WFC_VAL]
    mov ecx, 63
    call web_copy_bounded
.inc:
    inc dword [web_opt_cnt]
.done:
    popad
    ret

web_handle_button_tag:
    pushad
    mov ebx, WFC_SUBMIT
    push esi
    mov edi, str_wb_at_type
    call web_get_attr
    jnc .bt_def
    mov esi, edx
    mov edi, str_wb_v_btn
    call web_str_prefix_ci
    jc .bt_btn
    mov edi, str_wb_v_rst
    call web_str_prefix_ci
    jc .bt_rst
    jmp .bt_def
.bt_btn:
    mov ebx, WFC_BUTTON
    jmp .bt_def
.bt_rst:
    mov ebx, WFC_RESET
.bt_def:
    pop esi
    ; Extract inner text up to </button> into WFC_VAL before drawing!
    mov eax, [wb_ctrl_cur_idx]
    cmp eax, WEB_MAX_CTRLS
    jae .bt_done
    push eax
    push esi
    call web_skip_tag_end
    imul edi, eax, WEB_CTRL_SZ
    add edi, web_form_ctrls + WFC_VAL
    cmp byte [web_form_parsed], 1
    je .bt_sk_lbl
    mov ecx, 60
.bt_lc:
    mov al, [esi]
    test al, al
    jz .bt_ld
    cmp al, '<'
    je .bt_ld
    cmp al, 10
    je .bt_lx
    cmp al, 13
    je .bt_lx
    test ecx, ecx
    jz .bt_lx
    mov [edi], al
    inc edi
    dec ecx
.bt_lx:
    inc esi
    jmp .bt_lc
.bt_ld:
    mov byte [edi], 0
.bt_sk_lbl:
    pop esi
    pop eax
    ; Allocate & draw (preserve pre-extracted label if value= absent!)
    call web_alloc_and_draw_ctrl
.bt_done:
    popad
    ret

web_handle_select_tag:
    pushad
    mov ebx, WFC_SELECT
    call web_alloc_and_draw_ctrl
    popad
    ret

web_handle_textarea_tag:
    pushad
    mov ebx, WFC_TEXTAREA
    call web_alloc_and_draw_ctrl
    popad
    ret

web_alloc_and_draw_ctrl:
    ; EBX = WFC_* kind, ESI = inside open tag
    pushad
    mov eax, [wb_ctrl_cur_idx]
    cmp eax, WEB_MAX_CTRLS
    jae .done
    imul edi, eax, WEB_CTRL_SZ
    add edi, web_form_ctrls

    ; Seed defaults only on first parse pass!
    cmp byte [web_form_parsed], 1
    je .draw
    mov [edi + WFC_KIND], bl
    mov dl, [wb_cur_form]
    mov [edi + WFC_FORM], dl
    mov byte [edi + WFC_CHK], 0
    mov byte [edi + WFC_DEF_CHK], 0
    mov dword [edi + WFC_SEL], 0
    mov dword [edi + WFC_DEF_SEL], 0
    mov byte [edi + WFC_NAME], 0
    cmp bl, WFC_BUTTON
    je .skip_val_clr
    cmp bl, WFC_SUBMIT
    je .skip_val_clr
    cmp bl, WFC_RESET
    je .skip_val_clr
    mov byte [edi + WFC_VAL], 0
.skip_val_clr:
    mov byte [edi + WFC_DEF_VAL], 0
    mov byte [edi + WFC_LABEL], 0
    ; name=
    push edi
    mov edi, str_wb_at_name
    call web_get_attr
    pop edi
    jnc .s_val
    push esi
    push edi
    add edi, WFC_NAME
    cmp ecx, 30
    jbe .nm
    mov ecx, 30
.nm:
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    pop edi
    pop esi
.s_val:
    ; value=
    push edi
    mov edi, str_wb_at_value
    call web_get_attr
    pop edi
    jnc .s_chk
    push esi
    push edi
    add edi, WFC_VAL
    cmp ecx, 62
    jbe .vl
    mov ecx, 62
.vl:
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    pop edi
    pop esi
    push edi
    push esi
    lea esi, [edi + WFC_VAL]
    add edi, WFC_DEF_VAL
    mov ecx, 63
    call web_copy_bounded
    pop esi
    pop edi
.s_chk:
    ; Scan open tag attributes up to '>' for word-boundary "checked"
    push esi
    push eax
    push ebx
    xor bh, bh
.ck_l:
    mov al, [esi]
    test al, al
    jz .ck_done
    test bh, bh
    jz .ck_nq
    cmp al, bh
    jne .ck_nx
    xor bh, bh
    jmp .ck_nx
.ck_nq:
    cmp al, '>'
    je .ck_done
    cmp al, '"'
    je .ck_sq
    cmp al, "'"
    je .ck_sq
    mov bl, [esi - 1]
    cmp bl, ' '
    je .ck_try
    cmp bl, 9
    je .ck_try
    cmp bl, 10
    je .ck_try
    cmp bl, 13
    jne .ck_nx
.ck_try:
    push edi
    mov edi, str_wb_at_checked
    call web_str_prefix_ci
    pop edi
    jnc .ck_nx
    mov byte [edi + WFC_CHK], 1
    mov byte [edi + WFC_DEF_CHK], 1
    jmp .ck_done
.ck_sq:
    mov bh, al
.ck_nx:
    inc esi
    jmp .ck_l
.ck_done:
    pop ebx
    pop eax
    pop esi
    inc dword [web_ctrl_cnt]

.draw:
    ; Compute & save screen hitbox, then draw control
    movzx ebx, byte [edi + WFC_KIND]
    mov eax, [wb_cx]
    mov edx, [wb_cy]
    mov [edi + WFC_X1], eax
    mov [edi + WFC_Y1], edx

    cmp ebx, WFC_TEXT
    je .d_text
    cmp ebx, WFC_PASSWORD
    je .d_text
    cmp ebx, WFC_TEXTAREA
    je .d_text
    cmp ebx, WFC_CHECKBOX
    je .d_chk
    cmp ebx, WFC_RADIO
    je .d_rad
    cmp ebx, WFC_SELECT
    je .d_sel
    jmp .d_btn

.d_text:
    lea ecx, [eax + 188]
    mov [edi + WFC_X2], ecx
    lea ecx, [edx + 22]
    mov [edi + WFC_Y2], ecx
    cmp edx, [web_vp_y]
    jl .adv_text
    mov ecx, [web_vp_y]
    add ecx, [web_vp_h]
    cmp edx, ecx
    jge .adv_text
    pushad
    mov ebx, edx
    mov ecx, 188
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    push edi
    mov edi, 1
    call gfx_bevel_95
    pop edi
    add eax, 4
    add ebx, 3
    cmp byte [edi + WFC_KIND], WFC_PASSWORD
    je .d_pwd
    lea esi, [edi + WFC_VAL]
    jmp .d_ts
.d_pwd:
    push edi
    lea esi, [edi + WFC_VAL]
    call str_len
    cmp eax, 21
    jbe .pl
    mov eax, 21
.pl:
    mov ecx, eax
    mov edi, wb_pwd_buf
    mov al, '*'
    rep stosb
    mov byte [edi], 0
    pop edi
    mov esi, wb_pwd_buf
.d_ts:
    mov edi, COL_BLACK
    call gfx_draw_string
    popad
.adv_text:
    add dword [wb_cx], 196
    cmp dword [wb_line_h], 26
    jae .inc_ci
    mov dword [wb_line_h], 26
    jmp .inc_ci

.d_chk:
    lea ecx, [eax + 24]
    mov [edi + WFC_X2], ecx
    lea ecx, [edx + 18]
    mov [edi + WFC_Y2], ecx
    cmp edx, [web_vp_y]
    jl .adv_sm
    pushad
    mov ebx, edx
    mov esi, str_wb_chk0
    cmp byte [edi + WFC_CHK], 1
    jne .dc1
    mov esi, str_wb_chk1
.dc1:
    mov edi, [thm_accent]
    call gfx_draw_string
    popad
    jmp .adv_sm

.d_rad:
    lea ecx, [eax + 24]
    mov [edi + WFC_X2], ecx
    lea ecx, [edx + 18]
    mov [edi + WFC_Y2], ecx
    cmp edx, [web_vp_y]
    jl .adv_sm
    pushad
    mov ebx, edx
    mov esi, str_wb_rad0
    cmp byte [edi + WFC_CHK], 1
    jne .dr1
    mov esi, str_wb_rad1
.dr1:
    mov edi, [thm_accent]
    call gfx_draw_string
    popad
.adv_sm:
    add dword [wb_cx], 28
    jmp .inc_ci

.d_sel:
    lea ecx, [eax + 116]
    mov [edi + WFC_X2], ecx
    lea ecx, [edx + 22]
    mov [edi + WFC_Y2], ecx
    cmp edx, [web_vp_y]
    jl .adv_sel
    pushad
    mov ebx, edx
    mov ecx, 116
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    push edi
    mov edi, 1
    call gfx_bevel_95
    pop edi
    add eax, 4
    add ebx, 3
    lea esi, [edi + WFC_VAL]
    cmp byte [esi], 0
    jne .ds1
    mov esi, str_wb_sel_def
.ds1:
    mov edi, COL_BLACK
    call gfx_draw_string
    popad
.adv_sel:
    add dword [wb_cx], 122
    jmp .inc_ci

.d_btn:
    lea esi, [edi + WFC_VAL]
    cmp byte [esi], 0
    jne .bl_ok
    mov esi, str_wb_btn_sub
    cmp ebx, WFC_RESET
    jne .bl_ok
    mov esi, str_wb_btn_rst
.bl_ok:
    call str_len
    lea ecx, [eax*8 + 20]
    mov [wb_btn_w], ecx
    lea eax, [eax*8 + 20]
    add eax, [wb_cx]
    mov [edi + WFC_X2], eax
    lea eax, [edx + 22]
    mov [edi + WFC_Y2], eax
    cmp edx, [web_vp_y]
    jl .adv_btn
    mov eax, [web_vp_y]
    add eax, [web_vp_h]
    cmp edx, eax
    jge .adv_btn
    pushad
    mov eax, [wb_cx]
    mov ebx, edx
    mov ecx, [wb_btn_w]
    mov edx, 22
    push esi
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    pop esi
    add eax, 10
    add ebx, 3
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    popad
.adv_btn:
    mov ecx, [wb_btn_w]
    add ecx, 8
    add [wb_cx], ecx
    cmp dword [wb_line_h], 26
    jae .inc_ci
    mov dword [wb_line_h], 26

.inc_ci:
    inc dword [wb_ctrl_cur_idx]
.done:
    popad
    ret

; Submit form EAX (0..web_form_cnt-1)
web_submit_form:
    pushad
    mov ebx, eax                        ; target form_id
    mov edi, web_form_body
    mov ebp, web_form_body + 1000
    xor edx, edx                        ; param count

    ; 1. Hidden fields belonging to form_id
    xor ecx, ecx
.hl:
    cmp ecx, [web_hid_cnt]
    jae .ctrls
    imul esi, ecx, WEB_HIDDEN_SZ
    add esi, web_form_hiddens
    cmp [esi + WH_FORM], ebx
    jne .hnx
    test edx, edx
    jz .hs
    mov byte [edi], '&'
    inc edi
.hs:
    push esi
    add esi, WH_NAME
    call web_urlencode_bounded
    pop esi
    cmp edi, ebp
    jae .body_d
    mov byte [edi], '='
    inc edi
    add esi, WH_VAL
    call web_urlencode_bounded
    inc edx
.hnx:
    inc ecx
    jmp .hl

.ctrls:
    xor ecx, ecx
.cl:
    cmp ecx, [web_ctrl_cnt]
    jae .body_d
    imul esi, ecx, WEB_CTRL_SZ
    add esi, web_form_ctrls
    movzx eax, byte [esi + WFC_FORM]
    cmp eax, ebx
    jne .cnx
    cmp byte [esi + WFC_NAME], 0
    je .cnx
    mov al, [esi + WFC_KIND]
    cmp al, WFC_SUBMIT
    je .cnx
    cmp al, WFC_RESET
    je .cnx
    cmp al, WFC_CHECKBOX
    je .c_chk
    cmp al, WFC_RADIO
    je .c_chk
    jmp .c_emit
.c_chk:
    cmp byte [esi + WFC_CHK], 1
    jne .cnx
.c_emit:
    test edx, edx
    jz .cs
    mov byte [edi], '&'
    inc edi
.cs:
    push esi
    add esi, WFC_NAME
    call web_urlencode_bounded
    pop esi
    cmp edi, ebp
    jae .body_d
    mov byte [edi], '='
    inc edi
    add esi, WFC_VAL
    call web_urlencode_bounded
    inc edx
.cnx:
    inc ecx
    jmp .cl

.body_d:
    mov byte [edi], 0
    sub edi, web_form_body
    mov [web_form_body_len], edi

    imul esi, ebx, WEB_FORM_SZ
    add esi, web_forms
    mov al, [esi + WF_METHOD]
    mov [wb_sub_method], al
    lea esi, [esi + WF_ACTION]
    cmp byte [esi], 0
    jne .ha
    mov esi, web_url_buf
.ha:
    call str_len
    mov ecx, eax
    call web_resolve_url
    cmp byte [web_res_url], 0
    je .done

    cmp byte [wb_sub_method], 1
    je .do_post
    ; GET: append ? or & + web_form_body
    mov esi, web_res_url
    mov edi, web_redir_buf
    mov ebp, web_redir_buf + WEB_URL_MAX - 1
    xor dl, dl
.ac:
    cmp edi, ebp
    jae .gn
    lodsb
    test al, al
    jz .ad
    cmp al, '?'
    jne .as
    mov dl, 1
.as:
    mov [edi], al
    inc edi
    jmp .ac
.ad:
    mov byte [edi], '?'
    test dl, dl
    jz .so
    mov byte [edi], '&'
.so:
    inc edi
    mov esi, web_form_body
    call web_append_bounded
.gn:
    mov byte [edi], 0
    mov esi, web_redir_buf
    call web_navigate_str
    jmp .done
.do_post:
    mov esi, web_res_url
    mov edi, web_redir_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded
    mov esi, web_redir_buf
    call web_navigate_post
.done:
    popad
    ret

; Reset controls of form EAX to defaults
web_reset_form:
    pushad
    mov ebx, eax
    xor ecx, ecx
.l:
    cmp ecx, [web_ctrl_cnt]
    jae .done
    imul edi, ecx, WEB_CTRL_SZ
    add edi, web_form_ctrls
    movzx eax, byte [edi + WFC_FORM]
    cmp eax, ebx
    jne .nx
    mov al, [edi + WFC_DEF_CHK]
    mov [edi + WFC_CHK], al
    push edi
    lea esi, [edi + WFC_DEF_VAL]
    add edi, WFC_VAL
    mov ecx, 63
    call web_copy_bounded
    pop edi
.nx:
    inc ecx
    jmp .l
.done:
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; Additional Viewers: Source, Plain Text, Direct Image
; ----------------------------------------------------------------------------
web_render_source:
    pushad
    mov eax, [web_vp_x]
    mov ebx, [web_vp_y]
    mov ecx, [web_vp_w]
    sub ecx, 16
    mov edx, 22
    mov esi, [thm_frame]
    call gfx_fill_rect
    mov edi, 2
    call gfx_bevel_95
    add eax, 6
    add ebx, 3
    mov esi, str_wb_src_hdr
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    mov eax, [web_vp_x]
    add eax, 4
    mov ebx, [web_vp_y]
    add ebx, 24
    sub ebx, [web_scroll_y]
    mov [wb_cy], ebx
    mov dword [wb_line_num], 1
    mov esi, [html_body_ptr]
    test esi, esi
    jz .done
.line_l:
    cmp byte [esi], 0
    je .done
    mov ebx, [wb_cy]
    add ebx, 16
    cmp ebx, [web_vp_y]
    jl .sk_line
    mov edx, [web_vp_y]
    add edx, [web_vp_h]
    cmp [wb_cy], edx
    jge .sk_line
    ; Draw line number
    push esi
    mov eax, [wb_line_num]
    mov edi, web_num_tmp
    call fmt_dec
    mov eax, [web_vp_x]
    add eax, 4
    mov ebx, [wb_cy]
    mov esi, web_num_tmp
    mov edi, [thm_accent]
    call gfx_draw_string
    pop esi
.sk_line:
    mov eax, [web_vp_x]
    add eax, 44
    mov [wb_cx], eax
    mov edx, [web_vp_x]
    add edx, [web_vp_w]
    sub edx, 28
.ch_l:
    mov al, [esi]
    test al, al
    jz .end_l
    cmp al, 10
    je .nl
    cmp al, 13
    je .cn
    cmp [wb_cx], edx
    jge .cn
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .ca
    push esi
    mov cl, al
    mov eax, [wb_cx]
    mov esi, [thm_panel_fg]
    cmp cl, '<'
    je .tc
    cmp cl, '>'
    jne .td
.tc: mov esi, [thm_accent]
.td:
    call gfx_draw_char
    pop esi
.ca:
    add dword [wb_cx], 8
.cn:
    inc esi
    jmp .ch_l
.nl:
    inc esi
.end_l:
    inc dword [wb_line_num]
    add dword [wb_cy], 16
    jmp .line_l
.done:
    mov eax, [wb_line_num]
    imul eax, 16
    add eax, 32
    mov [web_content_h], eax
    popad
    ret

web_render_plaintext:
    pushad
    mov eax, [web_vp_x]
    add eax, 8
    mov [wb_cx], eax
    mov ebx, [web_vp_y]
    add ebx, 8
    sub ebx, [web_scroll_y]
    mov [wb_cy], ebx
    mov edx, [web_vp_x]
    add edx, [web_vp_w]
    sub edx, 24
    mov esi, [html_body_ptr]
    test esi, esi
    jz .done
.l:
    lodsb
    test al, al
    jz .done
    cmp al, 10
    je .nl
    cmp al, 13
    je .l
    cmp [wb_cx], edx
    jl .dr
    call web_pt_nl
.dr:
    mov ebx, [wb_cy]
    cmp ebx, [web_vp_y]
    jl .ad
    push esi
    mov esi, [web_vp_y]
    add esi, [web_vp_h]
    cmp ebx, esi
    pop esi
    jge .ad
    push esi
    mov cl, al
    mov eax, [wb_cx]
    mov esi, [thm_panel_fg]
    call gfx_draw_char
    pop esi
.ad:
    add dword [wb_cx], 8
    jmp .l
.nl:
    call web_pt_nl
    jmp .l
.done:
    mov eax, [wb_cy]
    sub eax, [web_vp_y]
    add eax, [web_scroll_y]
    add eax, 32
    mov [web_content_h], eax
    popad
    ret
web_pt_nl:
    mov eax, [web_vp_x]
    add eax, 8
    mov [wb_cx], eax
    add dword [wb_cy], 16
    ret

web_render_modern:
    pushad
    cmp dword [web_mod_w], 0
    jle .done
    cmp dword [web_mod_h], 0
    jle .done
    mov esi, WEB_MODERN_FRAME
    mov eax, [web_vp_x]
    add eax, 2
    mov ebx, [web_vp_y]
    add ebx, 2
    mov ecx, [web_mod_w]
    mov edx, [web_mod_h]
    call gfx_blit_argb_clipped
.done:
    popad
    ret

str_wb_tg_svg:      db "svg", 0
str_wb_tg_template: db "template", 0
str_wb_tg_canvas:   db "canvas", 0

web_render_direct_image:
    pushad
    mov edi, img_slots
    cmp byte [edi + IS_OK], 1
    jne .done
    mov ecx, [edi + IS_W]
    mov edx, [edi + IS_H]
    mov esi, [edi + IS_PIX]
    mov eax, [web_vp_w]
    sub eax, 16
    sub eax, ecx
    jle .x0
    shr eax, 1
    jmp .xp
.x0: xor eax, eax
.xp:
    add eax, [web_vp_x]
    mov ebx, [web_vp_y]
    add ebx, 16
    call gfx_blit_argb_clipped
    lea eax, [edx + 40]
    mov [web_content_h], eax
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Renderer Helpers: Newline, Anchors, Tables, Metrics, Style, UTF-8, Entities
; ----------------------------------------------------------------------------
web_record_anchor:
    pushad
    mov eax, [web_anc_cnt]
    cmp eax, WEB_ANC_MAX
    jae .d
    imul edi, eax, WEB_ANC_SZ
    add edi, web_anchors
    mov ebx, [wb_cy]
    sub ebx, [wb_start_y]
    add ebx, [web_scroll_y]
    mov [edi + 0], ebx
    add edi, 4
    cmp ecx, 30
    jbe .cp
    mov ecx, 30
.cp:
    mov esi, edx
    rep movsb
    mov byte [edi], 0
    inc dword [web_anc_cnt]
.d:
    popad
    ret

web_is_in_find_match:
    ; Sets CF=1 (DL=1 if active match, 0 otherwise) if ESI is inside a hit
    cmp dword [web_find_cnt], 0
    je .no
    push eax
    push ebx
    push ecx
    xor ecx, ecx
.l:
    cmp ecx, [web_find_cnt]
    jae .no_p
    mov eax, [web_find_hits + ecx*8 + 0]
    cmp esi, eax
    jb .nx
    add eax, [web_find_len]
    cmp esi, eax
    jae .nx
    xor dl, dl
    cmp ecx, [web_find_cur]
    jne .ok
    mov dl, 1
.ok:
    pop ecx
    pop ebx
    pop eax
    stc
    ret
.nx:
    inc ecx
    jmp .l
.no_p:
    pop ecx
    pop ebx
    pop eax
.no:
    clc
    ret

web_newline:
    push eax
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
    cmp byte [wb_link], 1
    jne .d
    call web_alloc_link_slot
.d:
    pop eax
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
    add ebx, 16
    mov [edi + 12], ebx
    mov ebx, [wb_cx]
    add ebx, 16
    mov [edi + 8], ebx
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

web_table_push_state:
    pushad
    mov eax, [wb_tbl_sp]
    dec eax
    imul edi, eax, 16
    add edi, wb_tbl_stk
    mov ebx, [wb_tbl_outer_l]
    mov [edi + 0], ebx
    mov ebx, [wb_tbl_outer_r]
    mov [edi + 4], ebx
    mov ebx, [wb_row_top_y]
    mov [edi + 8], ebx
    mov ebx, [wb_row_max_y]
    mov [edi + 12], ebx
    popad
    ret

web_table_pop_state:
    pushad
    mov eax, [wb_tbl_sp]
    dec eax
    imul edi, eax, 16
    add edi, wb_tbl_stk
    mov ebx, [edi + 0]
    mov [wb_tbl_outer_l], ebx
    mov [wb_left], ebx
    mov [wb_cx], ebx
    mov ebx, [edi + 4]
    mov [wb_tbl_outer_r], ebx
    mov [wb_right], ebx
    mov ebx, [edi + 8]
    mov [wb_row_top_y], ebx
    mov ebx, [edi + 12]
    mov [wb_row_max_y], ebx
    popad
    ret

web_table_close_row:
    pushad
    mov eax, [wb_cy]
    add eax, [wb_line_h]
    cmp eax, [wb_row_max_y]
    jbe .rmok
    mov [wb_row_max_y], eax
.rmok:
    mov esi, [wb_row_top_y]
    mov edi, [wb_row_max_y]
    add edi, 2
    cmp edi, [web_vp_y]
    jl .nodiv
    mov eax, [web_vp_y]
    add eax, [web_vp_h]
    cmp esi, eax
    jge .nodiv
    mov ecx, 1
.vd:
    cmp ecx, [wb_tbl_cols]
    jae .hd
    mov eax, [wb_tbl_x + ecx*4]
    mov ebx, esi
    mov edx, edi
    sub edx, esi
    push esi
    mov esi, [thm_grid_line]
    call gfx_vline
    pop esi
    inc ecx
    jmp .vd
.hd:
    mov eax, [wb_tbl_outer_l]
    mov ebx, edi
    mov ecx, [wb_tbl_outer_r]
    sub ecx, eax
    mov esi, [thm_grid_line]
    call gfx_hline
.nodiv:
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

web_calc_table_cols:
    pushad
    xor eax, eax
    mov ecx, WEB_TBL_COLS_MAX
    mov edi, wb_tbl_maxc
    rep stosd
    mov dword [wb_tbl_cols], 0
    xor ecx, ecx
    xor ebp, ebp
    xor bh, bh
    xor edx, edx
.sc:
    mov al, [esi]
    test al, al
    jz .lay
    cmp al, '<'
    jne .nl
    inc esi
    cmp byte [esi], '/'
    jne .ot
    inc esi
    mov edi, str_wb_tg_table
    call web_tag_match_ci
    jc .lay
    mov edi, str_wb_tg_tr
    call web_tag_match_ci
    jc .er
    mov edi, str_wb_tg_td
    call web_tag_match_ci
    jc .ec
    mov edi, str_wb_tg_th
    call web_tag_match_ci
    jc .ec
    jmp .sk
.ot:
    mov edi, str_wb_tg_tr
    call web_tag_match_ci
    jc .sr
    mov edi, str_wb_tg_td
    call web_tag_match_ci
    jc .sd
    mov edi, str_wb_tg_th
    call web_tag_match_ci
    jc .sd
    jmp .sk
.sr: xor ecx, ecx
    jmp .sk
.er: inc ebp
    cmp ebp, 24
    jae .lay
    jmp .sk
.sd: mov bh, 1
    xor edx, edx
    jmp .sk
.ec: cmp ecx, WEB_TBL_COLS_MAX
    jae .ecd
    cmp edx, [wb_tbl_maxc + ecx*4]
    jbe .eci
    mov [wb_tbl_maxc + ecx*4], edx
.eci: inc ecx
    cmp ecx, [wb_tbl_cols]
    jbe .ecd
    mov [wb_tbl_cols], ecx
.ecd: xor bh, bh
    xor edx, edx
.sk: call web_skip_tag_end
    jmp .sc
.nl: cmp bh, 1
    jne .nx
    cmp al, 10
    je .nx
    cmp al, 13
    je .nx
    inc edx
.nx: inc esi
    jmp .sc

.lay:
    mov ecx, [wb_tbl_cols]
    test ecx, ecx
    jnz .cok
    mov ecx, 2
    mov [wb_tbl_cols], ecx
.cok:
    xor eax, eax
    xor ebx, ebx
.wt: cmp ebx, ecx
    jae .aw
    mov edx, [wb_tbl_maxc + ebx*4]
    cmp edx, 6
    jae .wl
    mov edx, 6
.wl: cmp edx, 40
    jbe .wh
    mov edx, 40
.wh: mov [wb_tbl_maxc + ebx*4], edx
    add eax, edx
    inc ebx
    jmp .wt
.aw:
    mov [wb_tbl_wsum], eax
    mov ebp, [wb_tbl_outer_r]
    sub ebp, [wb_tbl_outer_l]
    mov edi, [wb_tbl_outer_l]
    xor ebx, ebx
.al: cmp ebx, ecx
    jae .done
    mov [wb_tbl_x + ebx*4], edi
    mov eax, [wb_tbl_maxc + ebx*4]
    imul eax, ebp
    xor edx, edx
    div dword [wb_tbl_wsum]
    cmp eax, 44
    jae .am
    mov eax, 44
.am: mov [wb_tbl_w + ebx*4], eax
    add edi, eax
    inc ebx
    jmp .al
.done:
    popad
    ret

web_char_metrics:
    mov ebx, 8
    mov edx, 18
    cmp byte [wb_hlevel], 1
    je .big
    cmp byte [wb_fsize], 2
    je .big
    cmp byte [wb_big], 1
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

web_measure_word_px:
    push ebx
    push ecx
    push edx
    push esi
    call web_char_metrics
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

web_center_current_line:
    pushad
    call web_char_metrics
    xor ecx, ecx
    mov dl, 0
.sc:
    mov al, [esi]
    test al, al
    jz .ca
    cmp al, '<'
    jne .nt
    mov dl, 1
    cmp byte [esi + 1], '/'
    je .cb
    cmp word [esi + 1], 'br'
    je .ca
    ; Account for inline <input> width inside <center> so forms stay centered on 1 line
    push esi
    push edi
    inc esi
    mov edi, str_wb_tg_input
    call web_tag_match_ci
    pop edi
    pop esi
    jnc .nx
    add ecx, 18
    jmp .nx
.cb:
    cmp byte [esi + 2], 'c'
    je .ca
    cmp byte [esi + 2], 'h'
    je .ca
    cmp byte [esi + 2], 'p'
    je .ca
    jmp .nx
.nt:
    cmp dl, 1
    jne .vi
    cmp al, '>'
    jne .nx
    xor dl, dl
    jmp .nx
.vi:
    cmp al, 10
    je .nx
    cmp al, 13
    je .nx
    inc ecx
    cmp ecx, 72
    jae .ca
.nx:
    inc esi
    jmp .sc
.ca:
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

web_pick_style_color:
    mov edx, GFX_ST_CLIP
    cmp byte [wb_bold], 0
    je .ni
    or edx, GFX_ST_BOLD
.ni:
    cmp byte [wb_italic], 0
    je .nh
    or edx, GFX_ST_ITALIC
.nh:
    cmp byte [wb_hlevel], 1
    je .t2x
    cmp byte [wb_fsize], 2
    je .t2x
    cmp byte [wb_big], 1
    je .t2x
    cmp byte [wb_hlevel], 2
    je .tb
    cmp byte [wb_hlevel], 3
    je .tb
    jmp .cp
.t2x: or edx, GFX_ST_2X | GFX_ST_BOLD
    jmp .cp
.tb: or edx, GFX_ST_BOLD
.cp:
    mov [wb_cur_flags], edx
    cmp dword [wb_col_sp], 0
    je .dc
    push ebx
    mov ebx, [wb_col_sp]
    mov edi, [wb_col_stack + (ebx-1)*4]
    pop ebx
    ret
.dc:
    cmp byte [wb_mark], 1
    jne .c_fhl
    mov edi, COL_BLACK
    ret
.c_fhl:
    cmp byte [wb_in_fhl], 1
    jne .c1
    mov edi, COL_BLACK
    ret
.c1:
    cmp byte [wb_link], 1
    jne .c2
    cmp byte [wb_link_vis], 1
    je .cv
    mov edi, 0x0040C0FF
    cmp byte [theme_id], 1
    je .cbl
    cmp byte [web_paper_mode], 1
    jne .ret
.cbl: mov edi, 0x000000EE
    ret
.cv: mov edi, 0x00C080FF
    cmp byte [theme_id], 1
    je .cvp
    cmp byte [web_paper_mode], 1
    jne .ret
.cvp: mov edi, 0x00551A8B
    ret
.c2:
    cmp byte [wb_hlevel], 1
    jne .c3
    mov edi, [thm_accent]
    cmp byte [web_paper_mode], 1
    jne .ret
    mov edi, 0x00000080
    ret
.c3:
    cmp byte [wb_hlevel], 2
    jne .c4
    mov edi, 0x00FFB800
    cmp byte [theme_id], 1
    je .c3l
    cmp byte [web_paper_mode], 1
    jne .ret
.c3l: mov edi, 0x000000C0
    ret
.c4:
    cmp byte [wb_hlevel], 3
    jne .c5
    mov edi, 0x0050E890
    cmp byte [theme_id], 1
    je .c4l
    cmp byte [web_paper_mode], 1
    jne .ret
.c4l: mov edi, 0x00008000
    ret
.c5:
    cmp byte [wb_th], 1
    jne .c6
    mov edi, [thm_accent]
    cmp byte [web_paper_mode], 1
    jne .ret
    mov edi, COL_NAVY
    ret
.c6:
    cmp byte [wb_code], 0
    je .c7
    mov edi, 0x0050E890
    cmp byte [theme_id], 1
    je .c6l
    cmp byte [web_paper_mode], 1
    jne .ret
.c6l: mov edi, 0x00006000
    ret
.c7:
    cmp byte [web_paper_mode], 1
    je .def_blk
    mov edi, [thm_panel_fg]
.ret:
    ret
.def_blk:
    mov edi, COL_BLACK
    ret

; Null-safe UTF-8 decoder (never reads past NUL!)
web_decode_utf8:
    cmp al, 0xC2
    jne .u_c3
    mov bl, [esi + 1]
    test bl, bl
    jz .unk
    inc esi
    cmp bl, 0xA0
    je .sp
    cmp bl, 0xA9
    je .cp
    cmp bl, 0xAE
    je .rg
    cmp bl, 0xB7
    je .dt
    mov al, ' '
    ret
.sp: mov al, ' '
    ret
.cp: mov al, 'C'
    ret
.rg: mov al, 'R'
    ret
.dt: mov al, '*'
    ret
.u_c3:
    cmp al, 0xC3
    jne .u_e2
    cmp byte [esi + 1], 0
    je .unk
    inc esi
    mov al, 'e'
    ret
.u_e2:
    cmp al, 0xE2
    jne .unk
    cmp byte [esi + 1], 0
    je .unk
    cmp byte [esi + 2], 0
    je .unk
    cmp byte [esi + 1], 0x80
    jne .e2_sk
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
.e2_sk:
    add esi, 2
    mov al, '-'
    ret
.unk:
    mov al, '?'
    ret

; Full HTML4 Entity Decoder
web_decode_entity:
    push edi
    mov edi, str_wb_e_amp
    call web_str_prefix_ci
    jnc .e1
    add esi, 4
    mov al, '&'
    jmp .ret
.e1: mov edi, str_wb_e_lt
    call web_str_prefix_ci
    jnc .e2
    add esi, 3
    mov al, '<'
    jmp .ret
.e2: mov edi, str_wb_e_gt
    call web_str_prefix_ci
    jnc .e3
    add esi, 3
    mov al, '>'
    jmp .ret
.e3: mov edi, str_wb_e_quot
    call web_str_prefix_ci
    jnc .e4
    add esi, 5
    mov al, '"'
    jmp .ret
.e4: mov edi, str_wb_e_apos
    call web_str_prefix_ci
    jnc .e5
    add esi, 5
    mov al, "'"
    jmp .ret
.e5: mov edi, str_wb_e_nbsp
    call web_str_prefix_ci
    jnc .e6
    add esi, 5
    mov al, ' '
    jmp .ret
.e6: mov edi, str_wb_e_mdash
    call web_str_prefix_ci
    jnc .e7
    add esi, 6
    mov al, '-'
    jmp .ret
.e7: mov edi, str_wb_e_ndash
    call web_str_prefix_ci
    jnc .e8
    add esi, 6
    mov al, '-'
    jmp .ret
.e8: mov edi, str_wb_e_bull
    call web_str_prefix_ci
    jnc .e9
    add esi, 5
    mov al, '*'
    jmp .ret
.e9: mov edi, str_wb_e_copy
    call web_str_prefix_ci
    jnc .e10
    add esi, 5
    mov al, 'C'
    jmp .ret
.e10: mov edi, str_wb_e_reg
    call web_str_prefix_ci
    jnc .e11
    add esi, 4
    mov al, 'R'
    jmp .ret
.e11: mov edi, str_wb_e_hellip
    call web_str_prefix_ci
    jnc .e12
    add esi, 7
    mov al, '.'
    jmp .ret
.e12: mov edi, str_wb_e_rsquo
    call web_str_prefix_ci
    jnc .e13
    add esi, 6
    mov al, "'"
    jmp .ret
.e13: mov edi, str_wb_e_lsquo
    call web_str_prefix_ci
    jnc .e14
    add esi, 6
    mov al, "'"
    jmp .ret
.e14: mov edi, str_wb_e_rdquo
    call web_str_prefix_ci
    jnc .e15
    add esi, 6
    mov al, '"'
    jmp .ret
.e15: mov edi, str_wb_e_ldquo
    call web_str_prefix_ci
    jnc .e_num
    add esi, 6
    mov al, '"'
    jmp .ret
.e_num:
    cmp byte [esi + 1], '#'
    jne .def
    push ebx
    push edx
    mov edx, esi
    add edx, 2
    xor eax, eax
    cmp byte [edx], 'x'
    je .hx
    cmp byte [edx], 'X'
    je .hx
.dl:
    mov bl, [edx]
    cmp bl, ';'
    je .nd
    cmp bl, '0'
    jb .nf
    cmp bl, '9'
    ja .nf
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc edx
    jmp .dl
.hx:
    inc edx
.hl:
    mov bl, [edx]
    cmp bl, ';'
    je .nd
    push eax
    mov al, bl
    call web_hex_nib_al
    mov bl, al
    pop eax
    jnc .nf
    shl eax, 4
    movzx ebx, bl
    or eax, ebx
    inc edx
    jmp .hl
.nd:
    mov esi, edx
    cmp eax, 126
    jbe .ok
    mov eax, '-'
.ok:
    pop edx
    pop ebx
    jmp .ret
.nf:
    pop edx
    pop ebx
.def:
    mov al, '&'
.ret:
    pop edi
    ret

; ----------------------------------------------------------------------------
; Renderer State & Tables
; ----------------------------------------------------------------------------
wb_attr_needle:     dd 0
wb_css_fg:          dd 0
wb_css_kind:        db 0
wb_css_name:        times 36 db 0
wb_left:            dd 0
wb_right:           dd 0
wb_cx:              dd 0
wb_cy:              dd 0
wb_start_y:         dd 0
wb_line_h:          dd 18
wb_char_adv:        dd 8
wb_cur_flags:       dd 0
wb_btn_w:           dd 72
wb_ph_w:            dd 64
wb_line_num:        dd 1
wb_link_slot:       dd 0
wb_cur_href:        dd 0
wb_cur_hlen:        dd 0
wb_col_sp:          dd 0
wb_col_stack:       times WEB_COL_STACK_MAX dd 0
wb_list_sp:         dd 0
wb_list_num:        times WEB_LIST_DEPTH_MAX dd 0
wb_tbl_sp:          dd 0
wb_tbl_cols:        dd 0
wb_tbl_col:         dd 0
wb_tbl_outer_l:     dd 0
wb_tbl_outer_r:     dd 0
wb_row_top_y:       dd 0
wb_row_max_y:       dd 0
wb_tbl_wsum:        dd 1
wb_tbl_maxc:        times WEB_TBL_COLS_MAX dd 0
wb_tbl_w:           times WEB_TBL_COLS_MAX dd 0
wb_tbl_x:           times WEB_TBL_COLS_MAX dd 0
wb_tbl_stk:         times (WEB_TBL_DEPTH_MAX * 4) dd 0
wb_hide_depth:      dd 0
wb_page_fg:         dd 0
wb_page_link:       dd 0
wb_page_bg:         dd 0
wb_cur_form:        dd 0
wb_cur_select_ctrl: dd 0
wb_ctrl_cur_idx:    dd 0
wb_hid_cur_idx:     dd 0
wb_pwd_buf:         times 28 db 0

wb_bold:            db 0
wb_in_fhl:          db 0
wb_italic:          db 0
wb_under:           db 0
wb_strike:          db 0
wb_mark:            db 0
wb_small:           db 0
wb_big:             db 0
wb_code:            db 0
wb_pre:             db 0
wb_quote:           db 0
wb_th:              db 0
wb_hlevel:          db 0
wb_fsize:           db 0
wb_link:            db 0
wb_link_vis:        db 0
wb_in_head:         db 0
wb_in_style:        db 0
wb_in_script:       db 0
wb_in_noscript:     db 0
wb_in_select:       db 0
wb_in_textarea:     db 0
wb_center:          db 0
wb_line_centered:   db 0
wb_last_sp:         db 1
wb_at_line_start:   db 1
wb_in_cell:         db 0
wb_sub_method:      db 0

str_wb_tg_title:    db "title", 0
str_wb_tg_base:     db "base", 0
str_wb_tg_head:     db "head", 0
str_wb_tg_style:    db "style", 0
str_wb_tg_script:   db "script", 0
str_wb_tg_noscript: db "noscript", 0
str_wb_tg_body:     db "body", 0
str_wb_tg_h1:       db "h1", 0
str_wb_tg_h2:       db "h2", 0
str_wb_tg_h3:       db "h3", 0
str_wb_tg_h4:       db "h4", 0
str_wb_tg_h5:       db "h5", 0
str_wb_tg_h6:       db "h6", 0
str_wb_tg_p:        db "p", 0
str_wb_tg_div:      db "div", 0
str_wb_tg_section:  db "section", 0
str_wb_tg_article:  db "article", 0
str_wb_tg_header:   db "header", 0
str_wb_tg_footer:   db "footer", 0
str_wb_tg_nav:      db "nav", 0
str_wb_tg_center:   db "center", 0
str_wb_tg_br:       db "br", 0
str_wb_tg_hr:       db "hr", 0
str_wb_tg_ul:       db "ul", 0
str_wb_tg_ol:       db "ol", 0
str_wb_tg_li:       db "li", 0
str_wb_tg_dt:       db "dt", 0
str_wb_tg_dd:       db "dd", 0
str_wb_tg_bq:       db "blockquote", 0
str_wb_tg_table:    db "table", 0
str_wb_tg_tr:       db "tr", 0
str_wb_tg_th:       db "th", 0
str_wb_tg_td:       db "td", 0
str_wb_tg_frame:    db "frame", 0
str_wb_tg_form:     db "form", 0
str_wb_tg_input:    db "input", 0
str_wb_tg_button:   db "button", 0
str_wb_tg_select:   db "select", 0
str_wb_tg_option:   db "option", 0
str_wb_tg_textarea: db "textarea", 0
str_wb_tg_img:      db "img", 0
str_wb_tg_font:     db "font", 0
str_wb_tg_b:        db "b", 0
str_wb_tg_strong:   db "strong", 0
str_wb_tg_i:        db "i", 0
str_wb_tg_em:       db "em", 0
str_wb_tg_u:        db "u", 0
str_wb_tg_s:        db "s", 0
str_wb_tg_del:      db "del", 0
str_wb_tg_strike:   db "strike", 0
str_wb_tg_mark:     db "mark", 0
str_wb_tg_small:    db "small", 0
str_wb_tg_big:      db "big", 0
str_wb_tg_a:        db "a", 0
str_wb_tg_code:     db "code", 0
str_wb_tg_tt:       db "tt", 0
str_wb_tg_kbd:      db "kbd", 0
str_wb_tg_pre:      db "pre", 0

str_wb_at_href:     db "href=", 0
str_wb_at_src:      db "src=", 0
str_wb_at_alt:      db "alt=", 0
str_wb_at_action:   db "action=", 0
str_wb_at_method:   db "method=", 0
str_wb_at_type:     db "type=", 0
str_wb_at_name:     db "name=", 0
str_wb_at_value:    db "value=", 0
str_wb_at_checked:  db "checked", 0
str_wb_at_color:    db "color=", 0
str_wb_at_size:     db "size=", 0
str_wb_at_style:    db "style=", 0
str_wb_at_class:    db "class=", 0
str_wb_at_id:       db "id=", 0
str_wb_at_bgcolor:  db "bgcolor=", 0
str_wb_at_text:     db "text=", 0
str_wb_at_link:     db "link=", 0

str_wb_v_post:      db "post", 0
str_wb_v_hidden:    db "hidden", 0
str_wb_v_pwd:       db "password", 0
str_wb_v_chk:       db "checkbox", 0
str_wb_v_rad:       db "radio", 0
str_wb_v_sub:       db "submit", 0
str_wb_v_rst:       db "reset", 0
str_wb_v_btn:       db "button", 0

str_wb_css_disp:    db "display", 0
str_wb_css_none:    db "none", 0

str_wb_c_black:     db "black", 0
str_wb_c_navy:      db "navy", 0
str_wb_c_green:     db "green", 0
str_wb_c_teal:      db "teal", 0
str_wb_c_maroon:    db "maroon", 0
str_wb_c_purple:    db "purple", 0
str_wb_c_olive:     db "olive", 0
str_wb_c_silver:    db "silver", 0
str_wb_c_gray:      db "gray", 0
str_wb_c_red:       db "red", 0
str_wb_c_lime:      db "lime", 0
str_wb_c_yellow:    db "yellow", 0
str_wb_c_blue:      db "blue", 0
str_wb_c_cyan:      db "cyan", 0
str_wb_c_magenta:   db "magenta", 0
str_wb_c_orange:    db "orange", 0
str_wb_c_white:     db "white", 0

str_wb_e_amp:       db "&amp;", 0
str_wb_e_lt:        db "&lt;", 0
str_wb_e_gt:        db "&gt;", 0
str_wb_e_quot:      db "&quot;", 0
str_wb_e_apos:      db "&apos;", 0
str_wb_e_nbsp:      db "&nbsp;", 0
str_wb_e_mdash:     db "&mdash;", 0
str_wb_e_ndash:     db "&ndash;", 0
str_wb_e_bull:      db "&bull;", 0
str_wb_e_copy:      db "&copy;", 0
str_wb_e_reg:       db "&reg;", 0
str_wb_e_hellip:    db "&hellip;", 0
str_wb_e_rsquo:     db "&rsquo;", 0
str_wb_e_lsquo:     db "&lsquo;", 0
str_wb_e_rdquo:     db "&rdquo;", 0
str_wb_e_ldquo:     db "&ldquo;", 0

str_wb_chk0:        db "[ ]", 0
str_wb_chk1:        db "[x]", 0
str_wb_rad0:        db "( )", 0
str_wb_rad1:        db "(*)", 0
str_wb_sel_def:     db "Option v", 0
str_wb_btn_sub:     db "Submit", 0
str_wb_btn_rst:     db "Reset", 0
str_wb_img_lbl:     db "IMG", 0
str_wb_frame_lbl:   db "Frame: ", 0
str_wb_src_hdr:     db "HTML SOURCE VIEWER  |  Press Esc or click [Src] to return", 0
