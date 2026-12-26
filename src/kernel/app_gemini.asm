; ============================================================================
; HackOS Kernel - Cyberpunk Gemini AI Assistant (v0.8)
; ============================================================================
; Direct pure-assembly TLS 1.3 client to:
;   POST https://generativelanguage.googleapis.com/v1/interactions
; Default model: gemini-helium (cycles: helium -> 4-neon -> 4-carbon -> 3.5-flash-lite)
; Persists API key in HackFS "gemini.key" and exports logs to "gemini.log".
; ============================================================================

GEM_LOG_MAX         equ 65536
GEM_KEY_MAX         equ 128
GEM_PROMPT_MAX      equ 256
GEM_LINE_SZ         equ 68
GEM_MAX_LINES       equ 200

gem_init:
    pushad
    mov byte [gem_key_mode], 0
    mov byte [gem_key_buf], 0
    mov dword [gem_key_len], 0
    mov byte [gem_prompt_buf], 0
    mov dword [gem_prompt_len], 0
    mov byte [gem_prev_id], 0
    mov dword [gem_model_idx], 0
    mov dword [gem_log_len], 0
    mov dword [gem_scroll], 0
    mov dword [gem_status_ptr], str_gm_st_nokey
    call gem_load_key
    call gem_append_banner
    popad
    ret

gem_append_banner:
    pushad
    mov esi, str_gm_ban1
    mov bl, 2                           ; magenta/system
    call gem_add_text
    mov esi, str_gm_ban2
    mov bl, 1                           ; cyan
    call gem_add_text
    popad
    ret

gem_load_key:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov esi, str_fn_gemkey
    mov edi, gem_key_buf
    mov ecx, GEM_KEY_MAX - 1
    call fs_read_file
    jnc .done
    ; Trim trailing CR/LF/spaces
.tr:
    test eax, eax
    jz .tr_d
    mov dl, [gem_key_buf + eax - 1]
    cmp dl, 13
    je .dec
    cmp dl, 10
    je .dec
    cmp dl, ' '
    je .dec
    jmp .tr_d
.dec:
    dec eax
    jmp .tr
.tr_d:
    mov byte [gem_key_buf + eax], 0
    mov [gem_key_len], eax
    test eax, eax
    jz .done
    mov dword [gem_status_ptr], str_gm_st_ready
.done:
    popad
    ret

gem_save_key:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov esi, str_fn_gemkey
    mov edx, gem_key_buf
    mov ecx, [gem_key_len]
    mov bl, 3                           ; system/config
    call fs_write_file
    mov dword [gem_status_ptr], str_gm_st_keysav
.done:
    popad
    ret

gem_save_log:
    pushad
    cmp byte [fs_mounted], 1
    jne .nofs
    mov esi, str_fn_gemlog
    mov edx, GEMINI_BUF_ADDR
    mov ecx, [gem_log_len]
    mov bl, 1
    call fs_write_file
    mov dword [gem_status_ptr], str_gm_st_logsav
    popad
    ret
.nofs:
    mov dword [gem_status_ptr], str_gm_st_nofs
    popad
    ret

; Appends tagged text ESI (role BL: 0=YOU cyan, 1=GEM magenta, 2=SYS green)
; into GEMINI_BUF_ADDR transcript (non-zero tag 1/2/3, messages separated by 0x1E,
; embedded 0x0A renders as intra-message newline!)
gem_add_text:
    pushad
    mov eax, [gem_log_len]
    cmp eax, GEM_LOG_MAX - 256
    jae .done
    lea edi, [GEMINI_BUF_ADDR + eax]
    inc bl                              ; 0->1 (YOU), 1->2 (GEM), 2->3 (SYS)
    mov [edi], bl
    inc edi
.cp:
    lodsb
    test al, al
    jz .end
    cmp edi, GEMINI_BUF_ADDR + GEM_LOG_MAX - 4
    jae .end
    mov [edi], al
    inc edi
    jmp .cp
.end:
    mov byte [edi], 0x1E                ; ASCII RS message separator
    inc edi
    mov byte [edi], 0
    sub edi, GEMINI_BUF_ADDR
    mov [gem_log_len], edi
    ; Auto-scroll to bottom
    mov dword [gem_scroll], 0
.done:
    popad
    ret

gem_get_model_ptr:
    mov eax, [gem_model_idx]
    cmp eax, 0
    jne .m1
    mov esi, str_gm_mod0
    ret
.m1:
    cmp eax, 1
    jne .m2
    mov esi, str_gm_mod1
    ret
.m2:
    cmp eax, 2
    jne .m3
    mov esi, str_gm_mod2
    ret
.m3:
    mov esi, str_gm_mod3
    ret

; JSON-escape NUL-terminated ESI into EDI
gem_json_escape:
    push eax
.l:
    lodsb
    test al, al
    jz .d
    cmp al, '"'
    je .esc_q
    cmp al, '\'
    je .esc_bs
    cmp al, 10
    je .esc_nl
    cmp al, 13
    je .l
    mov [edi], al
    inc edi
    jmp .l
.esc_q:
    mov word [edi], '\"'
    add edi, 2
    jmp .l
.esc_bs:
    mov word [edi], '\\'
    add edi, 2
    jmp .l
.esc_nl:
    mov word [edi], '\n'
    add edi, 2
    jmp .l
.d:
    pop eax
    ret

; Finds JSON string value for key EDI inside haystack ESI; copies unescaped to EBX (max ECX)
; Output: CF=1 on found, EAX = chars written, ESI updated past closing quote
gem_json_get_str:
    push edx
    push ebp
    mov [gem_js_dst], ebx
    mov [gem_js_max], ecx
.scan:
    mov al, [esi]
    test al, al
    jz .nf
    cmp al, '"'
    jne .nx
    ; Compare key at ESI+1 against EDI
    push esi
    push edi
    inc esi
.kc:
    mov al, [edi]
    test al, al
    jz .k_end
    cmp al, [esi]
    jne .k_no
    inc esi
    inc edi
    jmp .kc
.k_end:
    cmp byte [esi], '"'
    jne .k_no
    inc esi
    ; Skip optional whitespace and ':'
.ws1:
    cmp byte [esi], ' '
    je .w1n
    cmp byte [esi], 9
    je .w1n
    cmp byte [esi], 10
    je .w1n
    cmp byte [esi], 13
    je .w1n
    jmp .col
.w1n:
    inc esi
    jmp .ws1
.col:
    cmp byte [esi], ':'
    jne .k_no
    inc esi
.ws2:
    cmp byte [esi], ' '
    je .w2n
    cmp byte [esi], 9
    je .w2n
    cmp byte [esi], 10
    je .w2n
    cmp byte [esi], 13
    je .w2n
    jmp .q2
.w2n:
    inc esi
    jmp .ws2
.q2:
    cmp byte [esi], '"'
    jne .k_no
    ; Found! Pop saved key start, read unescaped string from ESI+1
    inc esi
    pop edi
    add esp, 4                          ; discard saved esi
    mov edx, [gem_js_dst]
    mov ebp, [gem_js_max]
    dec ebp
    xor eax, eax
.vl:
    mov cl, [esi]
    test cl, cl
    jz .v_done
    cmp cl, '"'
    je .v_endq
    cmp cl, '\'
    jne .v_st
    inc esi
    mov cl, [esi]
    cmp cl, 'n'
    jne .e_r
    mov cl, 10
    jmp .v_st
.e_r:
    cmp cl, 'r'
    jne .e_t
    inc esi
    jmp .vl
.e_t:
    cmp cl, 't'
    jne .e_u
    mov cl, ' '
    jmp .v_st
.e_u:
    cmp cl, 'u'
    jne .v_st
    ; Skip \uXXXX -> emit '-'
    add esi, 4
    mov cl, '-'
.v_st:
    cmp eax, ebp
    jae .v_skip
    mov [edx + eax], cl
    inc eax
.v_skip:
    inc esi
    jmp .vl
.v_endq:
    inc esi
.v_done:
    mov byte [edx + eax], 0
    pop ebp
    pop edx
    stc
    ret
.k_no:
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

; Send prompt string at ESI directly to Gemini API over pure-assembly TLS 1.3
gem_send_prompt:
    pushad
    cmp byte [esi], 0
    je .done

    ; Record user message in transcript
    mov bl, 0
    call gem_add_text

    ; Require API key
    cmp dword [gem_key_len], 8
    jae .have_key
    mov esi, str_gm_err_nokey
    mov bl, 2
    call gem_add_text
    mov dword [gem_status_ptr], str_gm_st_nokey
    jmp .done

.have_key:
    mov dword [gem_status_ptr], str_gm_st_think
    call term_live_flush

    ; Build JSON request body in gem_json_req
    push esi
    mov edi, gem_json_req
    mov esi, str_gm_j1
    call copy_z_adv
    call gem_get_model_ptr
    call copy_z_adv
    mov esi, str_gm_j2
    call copy_z_adv
    pop esi
    call gem_json_escape
    mov esi, str_gm_j3
    call copy_z_adv
    ; Optional previous_interaction_id
    cmp byte [gem_prev_id], 0
    je .close_json
    mov esi, str_gm_j_prev
    call copy_z_adv
    mov esi, gem_prev_id
    call copy_z_adv
    mov byte [edi], '"'
    inc edi
.close_json:
    mov byte [edi], '}'
    inc edi
    mov byte [edi], 0
    sub edi, gem_json_req
    mov [gem_req_len], edi

    ; Build extra HTTP headers: x-goog-api-key + Content-Type
    mov edi, gem_hdr_buf
    mov esi, str_gm_hdr_key
    call copy_z_adv
    mov esi, gem_key_buf
    call copy_z_adv
    mov esi, str_gm_hdr_ct
    call copy_z_adv
    mov byte [edi], 0

    ; DNS resolve generativelanguage.googleapis.com
    mov esi, str_gm_host
    call net_dns_resolve
    jnc .dns_fail

    mov [http_req_ip], eax
    mov word [http_req_port], 443
    mov byte [http_req_use_tls], 1
    mov dword [http_req_method], str_http_m_post
    mov dword [http_req_host], str_gm_host
    mov dword [http_req_path], str_gm_path
    mov dword [http_req_hdrs], gem_hdr_buf
    mov dword [http_req_body], gem_json_req
    mov eax, [gem_req_len]
    mov [http_req_body_len], eax
    mov dword [http_req_timeout], 2500
    call net_http_request
    jnc .net_fail

    ; Non-200 HTTP error? Extract "message"
    cmp dword [http_status_code], 200
    jne .api_err

    ; Extract top-level "id" for multi-turn continuity
    mov esi, HTML_BODY_BUF
    mov edi, str_js_id
    mov ebx, gem_prev_id
    mov ecx, 96
    call gem_json_get_str

    ; Find "model_output" then extract "text"
    mov esi, HTML_BODY_BUF
    mov edi, str_js_model_out
    call gem_find_substr
    jc .got_mo
    mov esi, HTML_BODY_BUF
.got_mo:
    mov edi, str_js_text
    mov ebx, gem_reply_buf
    mov ecx, 4096
    call gem_json_get_str
    jnc .parse_err

    mov esi, gem_reply_buf
    mov bl, 1
    call gem_add_text
    mov dword [gem_status_ptr], str_gm_st_ok
    jmp .done

.api_err:
    mov esi, HTML_BODY_BUF
    mov edi, str_js_msg
    mov ebx, gem_reply_buf
    mov ecx, 512
    call gem_json_get_str
    jc .show_api_err
    mov esi, http_status_str
    mov bl, 2
    call gem_add_text
    jmp .ae_st
.show_api_err:
    mov esi, gem_reply_buf
    mov bl, 2
    call gem_add_text
.ae_st:
    mov dword [gem_status_ptr], http_status_str
    jmp .done

.dns_fail:
    mov esi, str_gm_err_dns
    mov bl, 2
    call gem_add_text
    mov dword [gem_status_ptr], str_gm_err_dns
    jmp .done
.net_fail:
    mov esi, http_status_str
    mov bl, 2
    call gem_add_text
    mov dword [gem_status_ptr], http_status_str
    jmp .done
.parse_err:
    mov esi, str_gm_err_json
    mov bl, 2
    call gem_add_text
    mov dword [gem_status_ptr], str_gm_err_json
.done:
    popad
    ret

; Simple substring search: ESI=haystack, EDI=needle -> CF=1 with ESI pointing after match
gem_find_substr:
    push eax
    push ebx
    push edx
    push edi
.outer:
    cmp byte [esi], 0
    je .nf
    push esi
    push edi
.in:
    mov bl, [edi]
    test bl, bl
    jz .found
    cmp bl, [esi]
    jne .mis
    inc esi
    inc edi
    jmp .in
.found:
    pop edi
    add esp, 4
    pop edi
    pop edx
    pop ebx
    pop eax
    stc
    ret
.mis:
    pop edi
    pop esi
    inc esi
    jmp .outer
.nf:
    pop edi
    pop edx
    pop ebx
    pop eax
    clc
    ret

; ----------------------------------------------------------------------------
; OS-Wide Clipboard Helpers (shared NOTE_CLIP_ADDR = 0x008B0000)
; ----------------------------------------------------------------------------
; gem_do_copy: copies API key (key mode), prompt, last reply, or transcript
gem_do_copy:
    pushad
    cmp byte [gem_key_mode], 1
    jne .prompt_mode
    cmp dword [gem_key_len], 0
    je .empty
    mov esi, gem_key_buf
    call sys_clip_copy_z
    mov dword [gem_status_ptr], str_gm_st_cp_key
    jmp .done
.prompt_mode:
    cmp dword [gem_prompt_len], 0
    je .try_reply
    mov esi, gem_prompt_buf
    call sys_clip_copy_z
    mov dword [gem_status_ptr], str_gm_st_cp_pr
    jmp .done
.try_reply:
    cmp byte [gem_reply_buf], 0
    je .try_all
    mov esi, gem_reply_buf
    call sys_clip_copy_z
    mov dword [gem_status_ptr], str_gm_st_cp_rep
    jmp .done
.try_all:
    cmp dword [gem_log_len], 0
    je .empty
    call gem_copy_transcript
    jmp .done
.empty:
    mov dword [gem_status_ptr], str_gm_st_nocopy
.done:
    mov byte [gui_full_dirty], 1
    popad
    ret

; gem_do_cut: copies active input box to clipboard and clears it
gem_do_cut:
    pushad
    cmp byte [gem_key_mode], 1
    jne .cut_pr
    cmp dword [gem_key_len], 0
    je .done
    mov esi, gem_key_buf
    call sys_clip_copy_z
    mov byte [gem_key_buf], 0
    mov dword [gem_key_len], 0
    mov dword [gem_status_ptr], str_gm_st_cut
    mov byte [gui_full_dirty], 1
    jmp .done
.cut_pr:
    cmp dword [gem_prompt_len], 0
    je .done
    mov esi, gem_prompt_buf
    call sys_clip_copy_z
    mov byte [gem_prompt_buf], 0
    mov dword [gem_prompt_len], 0
    mov dword [gem_status_ptr], str_gm_st_cut
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; gem_do_paste:
;   Key mode:    appends printable non-whitespace ASCII (33..126)
;   Prompt mode: appends printable ASCII (32..126), turning '\n' into ' '
gem_do_paste:
    pushad
    mov edx, [note_clip_len]
    test edx, edx
    jz .emp
    mov esi, NOTE_CLIP_ADDR
    cmp byte [gem_key_mode], 1
    jne .paste_pr

    ; Key mode: skip spaces/tabs/CR/LF so pasted API keys stay clean
    mov edi, gem_key_buf
    mov eax, [gem_key_len]
    mov ecx, GEM_KEY_MAX - 1
.kp_l:
    test edx, edx
    jz .kp_d
    cmp eax, ecx
    jae .kp_d
    mov bl, [esi]
    inc esi
    dec edx
    cmp bl, 33
    jb .kp_l
    cmp bl, 126
    ja .kp_l
    mov [edi + eax], bl
    inc eax
    jmp .kp_l
.kp_d:
    mov byte [edi + eax], 0
    mov [gem_key_len], eax
    mov dword [gem_status_ptr], str_gm_st_pasted
    mov byte [gui_full_dirty], 1
    popad
    ret

.paste_pr:
    mov edi, gem_prompt_buf
    mov eax, [gem_prompt_len]
    mov ecx, GEM_PROMPT_MAX - 1
.pp_l:
    test edx, edx
    jz .pp_d
    cmp eax, ecx
    jae .pp_d
    mov bl, [esi]
    inc esi
    dec edx
    cmp bl, 13
    je .pp_l
    cmp bl, 10
    jne .pp_chk
    ; Convert newline to space (avoid duplicate leading/consecutive space)
    test eax, eax
    jz .pp_l
    cmp byte [edi + eax - 1], ' '
    je .pp_l
    mov bl, ' '
    jmp .pp_store
.pp_chk:
    cmp bl, 9
    jne .pp_rng
    mov bl, ' '
    jmp .pp_store
.pp_rng:
    cmp bl, 32
    jb .pp_l
    cmp bl, 126
    ja .pp_l
.pp_store:
    mov [edi + eax], bl
    inc eax
    jmp .pp_l
.pp_d:
    mov byte [edi + eax], 0
    mov [gem_prompt_len], eax
    mov dword [gem_status_ptr], str_gm_st_pasted
    mov byte [gui_full_dirty], 1
    popad
    ret

.emp:
    mov dword [gem_status_ptr], str_gm_st_empclip
    mov byte [gui_full_dirty], 1
    popad
    ret

; gem_copy_transcript: decodes GEMINI_BUF_ADDR into plain text at NOTE_CLIP_ADDR
gem_copy_transcript:
    pushad
    mov esi, GEMINI_BUF_ADDR
    mov edi, NOTE_CLIP_ADDR
    xor ecx, ecx                        ; bytes written
.ct_msg:
    mov bl, [esi]
    test bl, bl
    jz .ct_done
    inc esi
    push esi
    mov esi, str_gm_txt_you
    cmp bl, 1
    je .ct_pfx
    mov esi, str_gm_txt_gem
    cmp bl, 2
    je .ct_pfx
    mov esi, str_gm_txt_sys
.ct_pfx:
    lodsb
    test al, al
    jz .ct_pfx_d
    cmp ecx, NOTE_MAX - 2
    jae .ct_pfx_d
    mov [edi], al
    inc edi
    inc ecx
    jmp .ct_pfx
.ct_pfx_d:
    pop esi
.ct_ch:
    mov al, [esi]
    test al, al
    jz .ct_done
    inc esi
    cmp al, 0x1E
    je .ct_nl
    cmp ecx, NOTE_MAX - 2
    jae .ct_ch
    mov [edi], al
    inc edi
    inc ecx
    jmp .ct_ch
.ct_nl:
    cmp ecx, NOTE_MAX - 2
    jae .ct_msg
    mov byte [edi], 10
    inc edi
    inc ecx
    jmp .ct_msg
.ct_done:
    mov byte [edi], 0
    mov [note_clip_len], ecx
    test ecx, ecx
    jz .ct_empty
    mov dword [gem_status_ptr], str_gm_st_cp_all
    jmp .ct_ret
.ct_empty:
    mov dword [gem_status_ptr], str_gm_st_nocopy
.ct_ret:
    mov byte [gui_full_dirty], 1
    popad
    ret

; Handle keyboard input when Gemini AI window is active
gem_handle_key:
    pushad
    cmp byte [gem_key_mode], 1
    je .edit_key

    ; OS-wide Clipboard: Ctrl+C / Ctrl+X / Ctrl+V / Ctrl+A
    cmp al, 0x03
    je .do_copy
    cmp al, 0x18
    je .do_cut
    cmp al, 0x16
    je .do_paste
    cmp al, 0x01
    je .do_cpall
    cmp al, 8
    je .pr_bs
    cmp al, 10
    je .pr_send
    cmp al, 0x83                        ; Up scroll
    je .sc_up
    cmp al, 0x84                        ; Down scroll
    je .sc_dn
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    jmp .pr_ins
.do_copy:
    call gem_do_copy
    jmp .done
.do_cut:
    call gem_do_cut
    jmp .done
.do_paste:
    call gem_do_paste
    jmp .done
.do_cpall:
    call gem_copy_transcript
    jmp .done
.pr_ins:
    mov ecx, [gem_prompt_len]
    cmp ecx, GEM_PROMPT_MAX - 1
    jae .done
    mov [gem_prompt_buf + ecx], al
    inc ecx
    mov byte [gem_prompt_buf + ecx], 0
    mov [gem_prompt_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.pr_bs:
    mov ecx, [gem_prompt_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [gem_prompt_buf + ecx], 0
    mov [gem_prompt_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.pr_send:
    cmp dword [gem_prompt_len], 0
    je .done
    mov esi, gem_prompt_buf
    call gem_send_prompt
    mov byte [gem_prompt_buf], 0
    mov dword [gem_prompt_len], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.sc_up:
    add dword [gem_scroll], 36
    mov byte [gui_full_dirty], 1
    jmp .done
.sc_dn:
    cmp dword [gem_scroll], 36
    jae .sd_sub
    mov dword [gem_scroll], 0
    jmp .sd_ok
.sd_sub:
    sub dword [gem_scroll], 36
.sd_ok:
    mov byte [gui_full_dirty], 1
    jmp .done

.edit_key:
    cmp al, 27                          ; Esc exits key edit mode
    je .k_esc
    cmp al, 0x03
    je .do_copy
    cmp al, 0x18
    je .do_cut
    cmp al, 0x16
    je .do_paste
    cmp al, 0x01
    je .do_cpall
    cmp al, 8
    je .k_bs
    cmp al, 10
    je .k_save
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    jmp .k_ins
.k_esc:
    mov byte [gem_key_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.k_ins:
    mov ecx, [gem_key_len]
    cmp ecx, GEM_KEY_MAX - 1
    jae .done
    mov [gem_key_buf + ecx], al
    inc ecx
    mov byte [gem_key_buf + ecx], 0
    mov [gem_key_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.k_bs:
    mov ecx, [gem_key_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [gem_key_buf + ecx], 0
    mov [gem_key_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.k_save:
    call gem_save_key
    mov byte [gem_key_mode], 0
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Handle client clicks at client-relative (EAX=cx, EBX=cy)
gem_handle_click:
    pushad
    ; Top HUD buttons row y in [6..28)
    cmp ebx, 6
    jl .done
    cmp ebx, 28
    jge .chk_status_btns

    ; [Model] cycle x in [186..348)
    cmp eax, 186
    jl .done
    cmp eax, 348
    jge .chk_key
    inc dword [gem_model_idx]
    and dword [gem_model_idx], 3
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_key:
    ; [Key] x in [352..392)
    cmp eax, 352
    jl .done
    cmp eax, 392
    jge .chk_new
    xor byte [gem_key_mode], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_new:
    ; [New] x in [396..436)
    cmp eax, 396
    jl .done
    cmp eax, 436
    jge .chk_save
    mov byte [gem_prev_id], 0
    mov dword [gem_log_len], 0
    mov byte [GEMINI_BUF_ADDR], 0
    call gem_append_banner
    mov dword [gem_status_ptr], str_gm_st_new
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_save:
    ; [Save] x in [440..486)
    cmp eax, 440
    jl .done
    cmp eax, 486
    jge .chk_up
    call gem_save_log
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_up:
    cmp eax, 490
    jl .done
    cmp eax, 522
    jge .chk_dn
    add dword [gem_scroll], 36
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_dn:
    cmp eax, 526
    jl .done
    cmp eax, 558
    jge .done
    cmp dword [gem_scroll], 36
    jae .gd_s
    mov dword [gem_scroll], 0
    jmp .gd_o
.gd_s:
    sub dword [gem_scroll], 36
.gd_o:
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_status_btns:
    ; Status strip clipboard buttons y in [35..55): [Copy] [Paste] [CpAll]
    cmp ebx, 35
    jl .done
    cmp ebx, 55
    jge .chk_bottom
    mov ecx, [cli_w]
    sub ecx, 170                        ; [Copy] left edge
    cmp eax, ecx
    jl .done
    add ecx, 48                         ; [Copy] right edge
    cmp eax, ecx
    jl .sb_copy
    add ecx, 4                          ; [Paste] left edge
    cmp eax, ecx
    jl .done
    add ecx, 54                         ; [Paste] right edge
    cmp eax, ecx
    jl .sb_paste
    add ecx, 4                          ; [CpAll] left edge
    cmp eax, ecx
    jl .done
    add ecx, 54                         ; [CpAll] right edge
    cmp eax, ecx
    jge .done
    call gem_copy_transcript
    jmp .done
.sb_copy:
    call gem_do_copy
    jmp .done
.sb_paste:
    call gem_do_paste
    jmp .done

.chk_bottom:
    ; Bottom [SEND]/[SAVE] button y >= [cli_h] - 34, anchored to cli_w - 76
    mov edx, [cli_h]
    sub edx, 34
    cmp ebx, edx
    jl .done
    mov ecx, [cli_w]
    sub ecx, 76
    cmp eax, ecx
    jl .done
    cmp byte [gem_key_mode], 1
    je .save_k_btn
    cmp dword [gem_prompt_len], 0
    je .done
    mov esi, gem_prompt_buf
    call gem_send_prompt
    mov byte [gem_prompt_buf], 0
    mov dword [gem_prompt_len], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.save_k_btn:
    call gem_save_key
    mov byte [gem_key_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; draw_client_gemini: Cyberpunk Obsidian + Neon Cyan/Magenta Neural HUD
; ----------------------------------------------------------------------------
draw_client_gemini:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    ; Deep void background
    mov esi, 0x00050B12
    call gfx_fill_rect

    ; Top HUD header bar
    mov edx, 34
    mov esi, 0x000B1320
    call gfx_fill_rect
    add ebx, 33
    mov esi, 0x00FF2090                   ; neon magenta accent rule
    call gfx_hline

    ; Title glyph
    mov eax, [cli_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, 9
    mov esi, str_gm_hud_title
    mov edi, 0x0000F0FF
    call gfx_draw_string

    ; [Model] button (call gem_get_model_ptr FIRST because it overwrites EAX!)
    call gem_get_model_ptr
    mov eax, 186
    mov ebx, 6
    mov ecx, 162
    call diag_draw_btn

    mov eax, 352
    mov ebx, 6
    mov ecx, 40
    mov esi, str_gm_b_key
    call diag_draw_btn

    mov eax, 396
    mov ebx, 6
    mov ecx, 40
    mov esi, str_gm_b_new
    call diag_draw_btn

    mov eax, 440
    mov ebx, 6
    mov ecx, 46
    mov esi, str_gm_b_save
    call diag_draw_btn

    mov eax, 490
    mov ebx, 6
    mov ecx, 32
    mov esi, str_wb_up
    call diag_draw_btn

    mov eax, 526
    mov ebx, 6
    mov ecx, 32
    mov esi, str_wb_dn
    call diag_draw_btn

    ; Status strip (y=35..55) with right-aligned [Copy] [Paste] [CpAll] buttons
    mov eax, [cli_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, 37
    mov esi, str_gm_led
    mov edi, 0x0050E890
    cmp dword [gem_key_len], 8
    jae .ld_d
    mov edi, 0x00FFB800
.ld_d:
    call gfx_draw_string
    add eax, 16
    mov ecx, [cli_w]
    sub ecx, 200
    cmp ecx, 64
    jge .st_w_ok
    mov ecx, 64
.st_w_ok:
    shr ecx, 3
    mov esi, [gem_status_ptr]
    mov edi, 0x00A0C8E0
    call gfx_draw_string_trunc

    ; Compact clipboard action buttons on status strip
    mov eax, [cli_w]
    sub eax, 170
    mov ebx, 35
    mov ecx, 48
    mov esi, str_gm_b_copy
    call gem_draw_sbtn

    mov eax, [cli_w]
    sub eax, 118
    mov ebx, 35
    mov ecx, 54
    mov esi, str_gm_b_paste
    call gem_draw_sbtn

    mov eax, [cli_w]
    sub eax, 60
    mov ebx, 35
    mov ecx, 54
    mov esi, str_gm_b_cpall
    call gem_draw_sbtn

    ; Subtle scanline grid in chat viewport
    mov eax, [cli_x]
    add eax, 6
    mov ebx, [cli_y]
    add ebx, 56
    mov ecx, [cli_w]
    sub ecx, 12
    mov edx, [cli_h]
    sub edx, 94
    mov esi, 0x0007101B
    call gfx_fill_rect
    mov esi, 0x00103850
    call gfx_rect_outline

    ; Render wrapped transcript lines from GEMINI_BUF_ADDR
    mov esi, GEMINI_BUF_ADDR
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 64
    mov [gm_top_y], ebx
    sub ebx, [gem_scroll]
    mov [gm_draw_y], ebx
    mov edx, [cli_y]
    add edx, [cli_h]
    sub edx, 44
    mov [gm_bot_y], edx
    mov dword [gm_code_on], 0

.msg_loop:
    mov bl, [esi]
    test bl, bl
    jz .prompt_bar
    inc esi
    ; Pick role color + prefix (1=YOU cyan, 2=GEM neon magenta, 3=SYS green)
    mov edi, 0x0000F0FF
    mov edx, str_gm_pfx_you
    cmp bl, 1
    je .pfx_ok
    mov edi, 0x00FF70C8
    mov edx, str_gm_pfx_gem
    cmp bl, 2
    je .pfx_ok
    mov edi, 0x0050E890
    mov edx, str_gm_pfx_sys
.pfx_ok:
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [gm_draw_y]
    cmp ebx, [gm_bot_y]
    jge .skip_msg_rest
    cmp ebx, [gm_top_y]
    jl .pfx_skip_draw
    push esi
    mov esi, edx
    call gfx_draw_string
    pop esi
.pfx_skip_draw:
    add eax, 48
.ch_loop:
    mov cl, [esi]
    test cl, cl
    jz .msg_done
    inc esi
    cmp cl, 0x1E                        ; message separator (RS)
    je .msg_end
    cmp cl, 10                          ; intra-message newline
    je .ch_nl
    cmp cl, '`'
    jne .ch_draw
    xor dword [gm_code_on], 1
    jmp .ch_loop
.ch_nl:
    mov eax, [cli_x]
    add eax, 62
    add dword [gm_draw_y], 16
    jmp .ch_loop
.ch_draw:
    mov edx, [cli_x]
    add edx, [cli_w]
    sub edx, 22
    cmp eax, edx
    jl .ch_ok
    mov eax, [cli_x]
    add eax, 62
    add dword [gm_draw_y], 16
.ch_ok:
    mov ebx, [gm_draw_y]
    cmp ebx, [gm_top_y]
    jl .ch_adv
    cmp ebx, [gm_bot_y]
    jge .ch_loop
    push esi
    mov esi, edi
    cmp dword [gm_code_on], 1
    jne .c_reg
    mov esi, 0x0050E890
.c_reg:
    call gfx_draw_char
    pop esi
.ch_adv:
    add eax, 8
    jmp .ch_loop
.msg_end:
    add dword [gm_draw_y], 18
    jmp .msg_loop
.skip_msg_rest:
    lodsb
    test al, al
    jz .msg_done
    cmp al, 0x1E
    jne .skip_msg_rest
    jmp .msg_loop
.msg_done:

.prompt_bar:
    ; Bottom prompt / API key input bar
    mov eax, [cli_x]
    add eax, 6
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, 32
    mov ecx, [cli_w]
    sub ecx, 86
    mov edx, 24
    mov esi, 0x000B1624
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    cmp byte [gem_key_mode], 1
    jne .pb_o
    mov esi, 0x00FF2090
.pb_o:
    call gfx_rect_outline

    add eax, 6
    add ebx, 4
    cmp byte [gem_key_mode], 1
    je .draw_key_in
    mov esi, str_gm_pr_pfx
    mov edi, 0x00FF2090
    call gfx_draw_string
    add eax, 16
    mov esi, gem_prompt_buf
    mov edx, [gem_prompt_len]
    cmp edx, 56
    jbe .pi_d
    add esi, edx
    sub esi, 56
    mov edx, 56
.pi_d:
    mov edi, 0x00E0F0FF
    call gfx_draw_string
    cmp dword [cur_win_active], 1
    jne .send_btn
    cmp byte [cursor_blink], 1
    jne .send_btn
    lea eax, [eax + edx*8]
    mov ecx, 2
    mov edx, 16
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    jmp .send_btn

.draw_key_in:
    mov esi, str_gm_key_pfx
    mov edi, 0x00FF2090
    call gfx_draw_string
    add eax, 64
    mov esi, gem_key_buf
    mov edx, [gem_key_len]
    cmp edx, 48
    jbe .ki_d
    add esi, edx
    sub esi, 48
    mov edx, 48
.ki_d:
    mov edi, 0x0050E890
    call gfx_draw_string
    cmp dword [cur_win_active], 1
    jne .send_btn
    cmp byte [cursor_blink], 1
    jne .send_btn
    lea eax, [eax + edx*8]
    mov ecx, 2
    mov edx, 16
    mov esi, 0x00FF2090
    call gfx_fill_rect

.send_btn:
    mov eax, [cli_w]
    sub eax, 76
    mov ebx, [cli_h]
    sub ebx, 32
    mov ecx, 68
    mov esi, str_gm_b_send
    cmp byte [gem_key_mode], 1
    jne .sb_d
    mov esi, str_gm_b_svk
.sb_d:
    call diag_draw_btn
    popad
    ret

; Compact 19px-tall status-strip button (client-relative EAX=x, EBX=y, ECX=w, ESI=label)
gem_draw_sbtn:
    pushad
    add eax, [cli_x]
    add ebx, [cli_y]
    mov edx, 19
    push esi
    mov esi, 0x00132436
    call gfx_fill_rect
    mov esi, 0x0000A8C8
    call gfx_rect_outline
    pop esi
    add eax, 6
    add ebx, 2
    mov edi, 0x00E0F8FF
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; Gemini AI State & Strings
; ----------------------------------------------------------------------------
gem_key_mode:       db 0
gem_key_len:        dd 0
gem_prompt_len:     dd 0
gem_model_idx:      dd 0
gem_log_len:        dd 0
gem_scroll:         dd 0
gem_req_len:        dd 0
gem_status_ptr:     dd str_gm_st_nokey
gem_js_dst:         dd 0
gem_js_max:         dd 0
gm_top_y:           dd 0
gm_bot_y:           dd 0
gm_draw_y:          dd 0
gm_code_on:         dd 0

gem_key_buf:        times GEM_KEY_MAX db 0
gem_prompt_buf:     times GEM_PROMPT_MAX db 0
gem_prev_id:        times 100 db 0

str_fn_gemkey:      db "gemini.key", 0
str_fn_gemlog:      db "gemini.log", 0
str_gm_host:        db "generativelanguage.googleapis.com", 0
str_gm_path:        db "/v1/interactions", 0
str_gm_hdr_key:     db "x-goog-api-key: ", 0
str_gm_hdr_ct:      db 13, 10, "Content-Type: application/json", 13, 10, 0

str_gm_j1:          db '{"model":"', 0
str_gm_j2:          db '","input":"', 0
str_gm_j3:          db '","system_instruction":"You are GEMINI-OS, a concise cyberpunk AI assistant running natively in 32-bit x86 assembly on HackOS on an IBM ThinkPad X41 Tablet. Reply clearly in plain text."', 0
str_gm_j_prev:      db ',"previous_interaction_id":"', 0

str_js_id:          db "id", 0
str_js_model_out:   db "outputs", 0
str_js_text:        db "text", 0
str_js_msg:         db "message", 0

str_gm_mod0:        db "gemini-helium", 0
str_gm_mod1:        db "gemini-4-neon", 0
str_gm_mod2:        db "gemini-4-carbon", 0
str_gm_mod3:        db "gemini-3.5-flash-lite", 0

str_gm_hud_title:   db "GEMINI // NEURAL LINK", 0
str_gm_led:         db 0x07, " ", 0
str_gm_b_key:       db "Key", 0
str_gm_b_new:       db "New", 0
str_gm_b_save:      db "Save", 0
str_gm_b_send:      db "SEND", 0
str_gm_b_svk:       db "SAVE", 0
str_gm_b_copy:      db "Copy", 0
str_gm_b_paste:     db "Paste", 0
str_gm_b_cpall:     db "CpAll", 0
str_gm_pr_pfx:      db "> ", 0
str_gm_key_pfx:     db "API KEY:", 0
str_gm_pfx_you:     db "YOU > ", 0
str_gm_pfx_gem:     db "GEM > ", 0
str_gm_pfx_sys:     db "SYS > ", 0
str_gm_txt_you:     db "YOU: ", 0
str_gm_txt_gem:     db "GEM: ", 0
str_gm_txt_sys:     db "SYS: ", 0

str_gm_ban1:        db "NEURAL LINK INITIALIZED // TLS 1.3 NATIVE X25519+AES-128-GCM", 0
str_gm_ban2:        db "Click [Key] + [Paste]/Ctrl+V for API key. Right-click for Cut/Copy/Paste.", 0
str_gm_st_nokey:    db "NO API KEY - click [Key] or run 'gemini key <AIza...>'", 0
str_gm_st_ready:    db "ONLINE // TLS 1.3 READY", 0
str_gm_st_think:    db "TRANSMITTING OVER TLS 1.3...", 0
str_gm_st_ok:       db "RESPONSE OK // TLS 1.3", 0
str_gm_st_new:      db "NEW SESSION STARTED", 0
str_gm_st_keysav:   db "API key saved to HackFS gemini.key", 0
str_gm_st_logsav:   db "Transcript exported to gemini.log", 0
str_gm_st_nofs:     db "Format HackFS to save key/log", 0
str_gm_st_cp_key:   db "Copied API key to clipboard", 0
str_gm_st_cp_pr:    db "Copied prompt to clipboard", 0
str_gm_st_cp_rep:   db "Copied last reply to clipboard", 0
str_gm_st_cp_all:   db "Copied transcript to clipboard", 0
str_gm_st_cut:      db "Cut to clipboard", 0
str_gm_st_pasted:   db "Pasted from clipboard", 0
str_gm_st_empclip:  db "Clipboard is empty", 0
str_gm_st_nocopy:   db "Nothing to copy", 0
str_gm_err_nokey:   db "Set an API key first ([Key] or 'gemini key <key>').", 0
str_gm_err_dns:     db "DNS lookup failed for generativelanguage.googleapis.com", 0
str_gm_err_json:    db "Could not parse Gemini JSON response.", 0
