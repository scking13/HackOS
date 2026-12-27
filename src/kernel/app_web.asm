; ============================================================================
; HackOS Navigator 95 - Full-Featured Windows 95-Era Web Browser
; ============================================================================
; Modules:
;   src/kernel/app_web.asm    - High-RAM layout, state, init, about:* pages,
;                               bookmarks & HackFS save helpers
;   src/kernel/web_net.asm    - Strict strings, RFC 3986 URL resolver, history,
;                               visited links, 8-slot RAM page cache, cookies,
;                               HTTP/HTTPS/redirect/MIME pipeline, error pages,
;                               inline image fetcher
;   src/kernel/web_render.asm - Hardened HTML 3.2/4.0 renderer, CSS engine,
;                               nested tables, multi-control interactive forms,
;                               anchors, frameset fallback, UTF-8/HTML4 entities,
;                               find-in-page, source/plaintext/image viewers
;   src/kernel/web_ui.asm     - Win95 chrome (menus, 13-button icon toolbar,
;                               animated Throbber, cursor Address Bar + history
;                               dropdown, Links bar, Find bar, Save modal,
;                               3D scrollbar, 4-pane status bar), input handlers
;
; External ABI (preserved for entry.asm, gui.asm, gui_shell.asm,
;               app_files.asm, app_term.asm):
;   web_init, web_navigate_str, web_handle_key, web_handle_click,
;   web_handle_hover, draw_client_web (no pushad, exits popad; ret!),
;   web_extract_title, web_url_buf, web_url_len, web_edit_mode, web_scroll_y
; ============================================================================

; ----------------------------------------------------------------------------
; Dedicated High-RAM Arena (18 MB, identity-mapped, well above GH_BODY_BUF)
; ----------------------------------------------------------------------------
WEB_RAM_BASE        equ 0x01200000
WEB_RAM_END         equ (WEB_RAM_BASE + 0xA1000)

WEB_URL_MAX         equ 512
WEB_HOST_MAX        equ 128
WEB_EDIT_MAX        equ 65536
WEB_MAX_REDIR       equ 8
WEB_MAX_LINKS       equ 1024
WEB_LINK_SZ         equ 24              ; x1, y1, x2, y2, href_ptr, href_len
WEB_HIST_MAX        equ 64
WEB_HIST_SZ         equ 640             ; url(512), title(64), status(48), scroll_y(4), tls(1), view_mode(1), pad(10)
WEB_HIST_URL        equ 0
WEB_HIST_TITLE      equ 512
WEB_HIST_STATUS     equ 576
WEB_HIST_SCROLL     equ 624
WEB_HIST_TLS        equ 628
WEB_HIST_VMODE      equ 629

WEB_CACHE_MAX       equ 8
WEB_CACHE_SLOT_SZ   equ 65536
WEB_CACHE_META_SZ   equ 1024
WEB_CACHE_BODY_MAX  equ (WEB_CACHE_SLOT_SZ - WEB_CACHE_META_SZ) ; 64512
; Cache slot meta offsets:
WC_VALID            equ 0               ; db
WC_TLS              equ 1               ; db
WC_VMODE            equ 2               ; db
WC_CODE             equ 4               ; dd
WC_BLEN             equ 8               ; dd
WC_URL              equ 12              ; 512 B
WC_STATUS           equ 524             ; 48 B
WC_MIME             equ 572             ; 64 B
WC_TITLE            equ 636             ; 64 B
WC_HDRS             equ 700             ; 324 B
WC_BODY             equ 1024

WEB_COOKIE_MAX      equ 16
WEB_COOKIE_SZ       equ 256             ; used(1), secure(1), pad(2), domain(64), path(48), name(48), val(92)
WCK_USED            equ 0
WCK_SECURE          equ 1
WCK_DOMAIN          equ 4
WCK_PATH            equ 68
WCK_NAME            equ 116
WCK_VAL             equ 164

WEB_VIS_MAX         equ 128
WEB_VIS_SZ          equ 32              ; hash32(4), len(4), prefix(24)

WEB_ANC_MAX         equ 128
WEB_ANC_SZ          equ 36              ; y(4), name(32)

WEB_CSS_MAX         equ 64
WEB_CSS_SZ          equ 48              ; kind(1), flags(1), align(1), pad(1), fg(4), bg(4), name(36)
; CSS flags: bit0=display:none, bit1=has_fg, bit2=has_bg, bit3=bold, bit4=align

WEB_MAX_FORMS       equ 8
WEB_FORM_SZ         equ 260             ; method(1), pad(3), action(256)
WF_METHOD           equ 0
WF_ACTION           equ 4

WEB_MAX_CTRLS       equ 16
WEB_CTRL_SZ         equ 256
; Control kinds:
WFC_TEXT            equ 1
WFC_PASSWORD        equ 2
WFC_CHECKBOX        equ 3
WFC_RADIO           equ 4
WFC_SUBMIT          equ 5
WFC_RESET           equ 6
WFC_BUTTON          equ 7
WFC_SELECT          equ 8
WFC_TEXTAREA        equ 9
; Control field offsets:
WFC_KIND            equ 0               ; db
WFC_FORM            equ 1               ; db
WFC_CHK             equ 2               ; db
WFC_DEF_CHK         equ 3               ; db
WFC_X1              equ 4               ; dd
WFC_Y1              equ 8               ; dd
WFC_X2              equ 12              ; dd
WFC_Y2              equ 16              ; dd
WFC_SEL             equ 20              ; dd
WFC_DEF_SEL         equ 24              ; dd
WFC_NAME            equ 28              ; 32 B
WFC_VAL             equ 60              ; 96 B
WFC_DEF_VAL         equ 156             ; 64 B
WFC_LABEL           equ 220             ; 36 B

WEB_MAX_HIDDEN      equ 16
WEB_HIDDEN_SZ       equ 128             ; form_id(4), name(32), val(92)
WH_FORM             equ 0
WH_NAME             equ 4
WH_VAL              equ 36

WEB_MAX_OPTS        equ 32
WEB_OPT_SZ          equ 128             ; ctrl_id(4), val(60), label(64)
WO_CTRL             equ 0
WO_VAL              equ 4
WO_LABEL            equ 64

WEB_FIND_MAX        equ 256
WEB_FIND_SZ         equ 8               ; doc_ptr(4), doc_y(4)

WEB_COL_STACK_MAX   equ 8
WEB_TBL_DEPTH_MAX   equ 4
WEB_TBL_COLS_MAX    equ 8
WEB_LIST_DEPTH_MAX  equ 4

; High-RAM Buffer Addresses
web_url_buf         equ (WEB_RAM_BASE + 0x00000)
web_redir_buf       equ (WEB_RAM_BASE + 0x00200)
web_res_url         equ (WEB_RAM_BASE + 0x00400)
web_tmp_src         equ (WEB_RAM_BASE + 0x00600)
web_path_buf        equ (WEB_RAM_BASE + 0x00800)
web_base_url        equ (WEB_RAM_BASE + 0x00A00)
web_frag_buf        equ (WEB_RAM_BASE + 0x00C00)
web_host_buf        equ (WEB_RAM_BASE + 0x00C80)
web_home_url        equ (WEB_RAM_BASE + 0x00D00)
web_mime_buf        equ (WEB_RAM_BASE + 0x00E00)
web_enc_buf         equ (WEB_RAM_BASE + 0x00E40)
web_disp_fn         equ (WEB_RAM_BASE + 0x00E60)
web_find_buf        equ (WEB_RAM_BASE + 0x00EA0)
web_save_fn         equ (WEB_RAM_BASE + 0x00EE0)
web_clip_url        equ (WEB_RAM_BASE + 0x00F20)
web_img_host_buf    equ (WEB_RAM_BASE + 0x01120)
web_img_path_buf    equ (WEB_RAM_BASE + 0x011A0)
web_attr_unesc      equ (WEB_RAM_BASE + 0x013A0)
web_req_hdr_buf     equ (WEB_RAM_BASE + 0x01600)
web_form_body       equ (WEB_RAM_BASE + 0x01A00)
web_raw_hdrs_snap   equ (WEB_RAM_BASE + 0x01E00)
web_redir_seen      equ (WEB_RAM_BASE + 0x02600)
web_bkm_raw         equ (WEB_RAM_BASE + 0x03600)
web_css_rules       equ (WEB_RAM_BASE + 0x04600)
web_visited_tbl     equ (WEB_RAM_BASE + 0x05200)
web_anchors         equ (WEB_RAM_BASE + 0x06200)
web_cookies         equ (WEB_RAM_BASE + 0x07400)
web_forms           equ (WEB_RAM_BASE + 0x08400)
web_form_ctrls      equ (WEB_RAM_BASE + 0x08D00)
web_form_hiddens    equ (WEB_RAM_BASE + 0x09D00)
web_select_opts     equ (WEB_RAM_BASE + 0x0A500)
web_links           equ (WEB_RAM_BASE + 0x0C000)
web_hist_buf        equ (WEB_RAM_BASE + 0x12000)
web_page_cache      equ (WEB_RAM_BASE + 0x20000)
web_find_hits       equ (WEB_RAM_BASE + 0xA0000)

; Menu IDs
WEB_MENU_NONE       equ 0
WEB_MENU_PAGE       equ 1
WEB_MENU_EDIT       equ 2
WEB_MENU_GO         equ 3
WEB_MENU_FAVS       equ 4
WEB_MENU_TOOLS      equ 5
WEB_MENU_OPTS       equ 6

; View Modes
WEB_VIEW_HTML       equ 0
WEB_VIEW_SOURCE     equ 1
WEB_VIEW_TEXT       equ 2
WEB_VIEW_IMAGE      equ 3
WEB_VIEW_MODERN     equ 4

; ----------------------------------------------------------------------------
; web_init: called at boot BEFORE fs_init (never touches ATA/HackFS here!)
; ----------------------------------------------------------------------------
web_init:
    pushad
    ; Zero entire high-RAM browser arena (644 KB)
    mov edi, WEB_RAM_BASE
    xor eax, eax
    mov ecx, (WEB_RAM_END - WEB_RAM_BASE) / 4
    rep stosd

    mov byte [web_edit_mode], 0
    mov byte [web_view_mode], WEB_VIEW_HTML
    mov byte [web_src_writable], 0
    mov byte [web_url_focus], 1
    mov byte [web_cur_tls], 0
    mov byte [web_img_enabled], 1
    mov byte [web_show_favbar], 1
    mov byte [web_show_status], 1
    mov byte [web_paper_mode], 0
    mov byte [web_offline_mode], 0
    mov byte [web_text_large], 0
    mov byte [web_bkm_loaded_fs], 0
    mov byte [web_from_cache], 0
    mov byte [web_loading], 0
    mov byte [web_cancelled], 0
    mov byte [web_force_reload], 0
    mov byte [web_find_open], 0
    mov byte [web_find_focus], 0
    mov byte [web_save_dlg_open], 0
    mov byte [web_addr_dd_open], 0
    mov byte [web_js_enabled], 1
    mov byte [web_js_console_open], 0
    mov byte [web_js_console_focus], 0
    mov byte [web_js_alert_open], 0
    mov dword [web_js_repl_len], 0
    mov dword [web_js_console_scroll], 0
    mov dword [web_orig_body_len], 0
    mov byte [web_active_menu], WEB_MENU_NONE
    mov dword [web_sel_dd_ctrl], -1
    mov dword [web_menu_hover], -1
    mov dword [web_addr_dd_hover], -1
    mov dword [web_sel_dd_hover], -1
    mov dword [web_focus_ctrl], -1
    mov dword [web_hover_idx], -1
    mov dword [web_hist_cnt], 0
    mov dword [web_hist_idx], -1
    mov dword [web_scroll_y], 0
    mov dword [web_content_h], 0
    mov dword [web_url_cursor], 0
    mov dword [web_url_hscroll], 0
    mov dword [web_load_pct], 0
    mov dword [web_throb_phase], 0
    mov dword [web_img_loaded_cnt], 0
    mov dword [web_link_cnt], 0
    mov dword [web_anc_cnt], 0
    mov dword [web_css_cnt], 0
    mov dword [web_form_cnt], 0
    mov dword [web_ctrl_cnt], 0
    mov dword [web_hid_cnt], 0
    mov dword [web_opt_cnt], 0
    mov byte [web_form_parsed], 0
    mov dword [web_find_cnt], 0
    mov dword [web_find_cur], 0
    mov dword [web_find_len], 0
    mov dword [web_save_fn_len], 0
    mov dword [web_save_msg_ptr], 0
    mov dword [web_last_ip], 0
    mov word [web_last_port], 80
    mov byte [web_last_proto], 0
    mov dword [web_last_code], 0
    mov dword [web_last_err_kind], 0
    mov dword [web_redir_depth], 0
    mov dword [web_cache_next], 0
    mov dword [web_vis_next], 0

    ; Default home URL = about:home
    mov esi, str_web_home_url
    mov edi, web_home_url
    mov ecx, 255
    call web_copy_bounded

    ; Seed default bookmarks in RAM (lazy-synced with HackFS once mounted)
    mov esi, str_web_bkm_default
    mov edi, web_bkm_raw
    mov ecx, 4095
    call web_copy_bounded

    call img_cache_clear
    call web_load_home
    popad
    ret

; ----------------------------------------------------------------------------
; Built-in about:* Page Generators (all bounded against HTML_BODY_BUF+250000)
; ----------------------------------------------------------------------------
web_begin_about:
    ; Sets URL, resets view/form/css state, returns EDI=HTML_BODY_BUF, EBP=end
    call js_clear_all_timers
    mov byte [web_js_alert_open], 0
    mov dword [web_orig_body_len], 0
    mov edi, web_url_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded
    mov esi, web_url_buf
    call str_len
    mov [web_url_len], eax
    mov [web_url_cursor], eax
    mov dword [web_url_hscroll], 0
    mov byte [web_cur_tls], 0
    mov byte [web_last_proto], 0
    mov dword [web_last_ip], 0
    mov word [web_last_port], 0
    mov dword [web_last_code], 200
    mov byte [web_from_cache], 0
    mov byte [web_edit_mode], 0
    mov byte [web_view_mode], WEB_VIEW_HTML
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
    mov esi, str_web_mime_html
    mov edi, web_mime_buf
    mov ecx, 63
    call web_copy_bounded
    mov byte [web_enc_buf], 0
    mov byte [web_disp_fn], 0
    mov edi, HTML_BODY_BUF
    mov ebp, HTML_BODY_BUF + 250000
    ret

web_finish_about:
    ; EDI = write cursor at end of generated HTML, ESI = status label
    mov byte [edi], 0
    sub edi, HTML_BODY_BUF
    mov [html_body_len], edi
    mov dword [html_body_ptr], HTML_BODY_BUF
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
    call web_extract_title
    call web_find_scan
    ret

web_load_home:
    pushad
    mov esi, str_web_home_url
    call web_begin_about
    mov esi, str_web_html_home
    call web_append_bounded
    mov esi, str_web_local_st
    call web_finish_about
    call web_fetch_page_images
    cmp byte [web_skip_hist], 1
    je .nh
    call web_hist_push
.nh:
    popad
    ret

; Lazily read bookmarks.txt from HackFS once mounted
web_sync_bookmarks_fs:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    cmp byte [web_bkm_loaded_fs], 1
    je .done
    mov byte [web_bkm_loaded_fs], 1
    mov esi, str_web_fn_bkm
    mov edi, web_tmp_src
    mov ecx, 511
    call fs_read_file
    jnc .done
    test eax, eax
    jz .done
    ; Full read into web_bkm_raw
    mov esi, str_web_fn_bkm
    mov edi, web_bkm_raw
    mov ecx, 4095
    call fs_read_file
.done:
    popad
    ret

web_load_bookmarks:
    pushad
    call web_sync_bookmarks_fs
    mov esi, str_web_bkm_url
    call web_begin_about
    mov esi, str_web_bkm_hdr
    call web_append_bounded

    mov esi, web_bkm_raw
    xor ebx, ebx                        ; bookmark index
.bl:
    mov al, [esi]
    test al, al
    jz .bl_done
    cmp al, 13
    je .bl_sk
    cmp al, 10
    je .bl_sk

    ; <tr><td><a href="URL">LABEL</a></td><td><a href="about:delbkm?N">[Del]</a></td></tr>
    push esi
    mov esi, str_web_bkm_tr1
    call web_append_bounded
    pop esi
    push esi
.u1:
    lodsb
    test al, al
    jz .u1d
    cmp al, 13
    je .u1d
    cmp al, 10
    je .u1d
    cmp al, '|'
    je .u1d
    cmp edi, ebp
    jae .u1d
    mov [edi], al
    inc edi
    jmp .u1
.u1d:
    pop esi
    push esi
    mov esi, str_web_tag_qgt
    call web_append_bounded
    pop esi
    ; Print label (after '|' if present, else URL)
    push esi
    mov ecx, esi
.find_pipe:
    lodsb
    test al, al
    jz .no_pipe
    cmp al, 13
    je .no_pipe
    cmp al, 10
    je .no_pipe
    cmp al, '|'
    jne .find_pipe
    mov ecx, esi                        ; start of label
.no_pipe:
    mov esi, ecx
.lbl_cp:
    lodsb
    test al, al
    jz .lbl_d
    cmp al, 13
    je .lbl_d
    cmp al, 10
    je .lbl_d
    cmp edi, ebp
    jae .lbl_d
    mov [edi], al
    inc edi
    jmp .lbl_cp
.lbl_d:
    pop esi
    ; Advance esi to end of line
.adv_ln:
    lodsb
    test al, al
    jz .adv_back
    cmp al, 10
    je .adv_done
    jmp .adv_ln
.adv_back:
    dec esi
.adv_done:
    push esi
    mov esi, str_web_bkm_tr2
    call web_append_bounded
    mov eax, ebx
    call web_append_dec
    mov esi, str_web_bkm_tr3
    call web_append_bounded
    pop esi
    inc ebx
    jmp .bl
.bl_sk:
    inc esi
    jmp .bl

.bl_done:
    mov esi, str_web_bkm_ftr
    call web_append_bounded
    mov esi, str_web_bkm_st
    call web_finish_about
    call img_cache_clear
    mov dword [web_img_loaded_cnt], 0
    popad
    ret

web_add_bookmark_pair:
    ; ESI = URL (NUL-term), EDX = title (NUL-term or 0)
    pushad
    call web_sync_bookmarks_fs
    cmp byte [esi], 0
    je .done
    ; Find end of web_bkm_raw
    mov edi, web_bkm_raw
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov ebp, web_bkm_raw + 4088
    cmp edi, ebp
    jae .full
    cmp edi, web_bkm_raw
    je .no_nl
    cmp byte [edi - 1], 10
    je .no_nl
    mov byte [edi], 10
    inc edi
.no_nl:
    call web_append_bounded
    test edx, edx
    jz .end_ln
    cmp byte [edx], 0
    je .end_ln
    cmp edi, ebp
    jae .end_ln
    mov byte [edi], '|'
    inc edi
    push esi
    mov esi, edx
    call web_append_bounded
    pop esi
.end_ln:
    cmp edi, web_bkm_raw + 4094
    jae .term
    mov byte [edi], 10
    inc edi
.term:
    mov byte [edi], 0
    cmp byte [fs_mounted], 1
    jne .ram_only
    mov ecx, edi
    sub ecx, web_bkm_raw
    mov esi, str_web_fn_bkm
    mov edx, web_bkm_raw
    mov bl, 1
    call fs_write_file
    mov esi, str_web_bkm_saved
    jmp .st
.ram_only:
    mov esi, str_web_bkm_ram
    jmp .st
.full:
    mov esi, str_web_bkm_full
.st:
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
.done:
    popad
    ret

web_add_bookmark:
    pushad
    mov esi, web_url_buf
    mov edx, web_page_title
    call web_add_bookmark_pair
    popad
    ret

web_delete_bookmark:
    ; EAX = 0-based bookmark index
    pushad
    call web_sync_bookmarks_fs
    mov ebx, eax
    mov esi, web_bkm_raw
    mov edi, HTML_BODY_BUF + 160000     ; safe scratch inside body buf
    xor ecx, ecx
.dl:
    mov al, [esi]
    test al, al
    jz .dd
    cmp al, 13
    je .ds
    cmp al, 10
    je .ds
    cmp ecx, ebx
    je .skip_ln
.cp_ln:
    lodsb
    test al, al
    jz .dd
    mov [edi], al
    inc edi
    cmp al, 10
    jne .cp_ln
    inc ecx
    jmp .dl
.skip_ln:
    lodsb
    test al, al
    jz .dd
    cmp al, 10
    jne .skip_ln
    inc ecx
    jmp .dl
.ds:
    inc esi
    jmp .dl
.dd:
    mov byte [edi], 0
    mov esi, HTML_BODY_BUF + 160000
    mov edi, web_bkm_raw
    mov ecx, 4095
    call web_copy_bounded
    cmp byte [fs_mounted], 1
    jne .done
    mov esi, web_bkm_raw
    call str_len
    mov ecx, eax
    mov esi, str_web_fn_bkm
    mov edx, web_bkm_raw
    mov bl, 1
    call fs_write_file
.done:
    popad
    ret

web_load_history:
    pushad
    mov esi, str_web_hist_url
    call web_begin_about
    mov esi, str_web_hist_hdr
    call web_append_bounded

    mov ecx, [web_hist_cnt]
    test ecx, ecx
    jz .empty
.hl:
    dec ecx
    imul ebx, ecx, WEB_HIST_SZ
    add ebx, web_hist_buf
    push ecx
    mov esi, str_web_hist_tr1
    call web_append_bounded
    lea esi, [ebx + WEB_HIST_URL]
    call web_append_bounded
    mov esi, str_web_tag_qgt
    call web_append_bounded
    lea esi, [ebx + WEB_HIST_TITLE]
    cmp byte [esi], 0
    jne .ht_ok
    lea esi, [ebx + WEB_HIST_URL]
.ht_ok:
    call web_append_bounded
    mov esi, str_web_hist_tr2
    call web_append_bounded
    lea esi, [ebx + WEB_HIST_STATUS]
    call web_append_bounded
    mov esi, str_web_hist_tr3
    call web_append_bounded
    pop ecx
    test ecx, ecx
    jnz .hl
    jmp .hd
.empty:
    mov esi, str_web_hist_empty
    call web_append_bounded
.hd:
    mov esi, str_web_hist_ftr
    call web_append_bounded
    mov esi, str_web_hist_st
    call web_finish_about
    call img_cache_clear
    mov dword [web_img_loaded_cnt], 0
    popad
    ret

web_load_files:
    pushad
    mov esi, str_web_files_url
    call web_begin_about
    mov esi, str_web_files_hdr
    call web_append_bounded
    cmp byte [fs_mounted], 1
    jne .no_fs

    xor ecx, ecx
    xor ebx, ebx
.fl:
    cmp ecx, FS_MAX_FILES
    jae .fd
    imul edx, ecx, FS_ENTRY_SZ
    add edx, FS_DIR_BUF
    cmp byte [edx + FSE_FLAGS], 0
    je .fnx
    inc ebx
    push ecx
    push edx
    mov esi, str_web_files_tr1
    call web_append_bounded
    pop edx
    push edx
    mov esi, edx
    call web_append_bounded
    mov esi, str_web_tag_qgt
    call web_append_bounded
    pop edx
    push edx
    mov esi, edx
    call web_append_bounded
    mov esi, str_web_files_tr2
    call web_append_bounded
    pop edx
    mov eax, [edx + FSE_SIZE]
    call web_append_dec
    mov esi, str_web_files_tr3
    call web_append_bounded
    pop ecx
.fnx:
    inc ecx
    jmp .fl
.fd:
    test ebx, ebx
    jnz .done
    mov esi, str_web_files_empty
    call web_append_bounded
    jmp .done
.no_fs:
    mov esi, str_web_files_nofs
    call web_append_bounded
.done:
    mov esi, str_web_files_ftr
    call web_append_bounded
    mov esi, str_web_files_st
    call web_finish_about
    call img_cache_clear
    mov dword [web_img_loaded_cnt], 0
    popad
    ret

web_load_cache_page:
    pushad
    mov esi, str_web_cache_url
    call web_begin_about
    mov esi, str_web_cache_hdr
    call web_append_bounded

    ; 1. RAM Page Cache table
    xor ecx, ecx
    xor ebx, ebx
.cl:
    cmp ecx, WEB_CACHE_MAX
    jae .cd
    mov edx, ecx
    shl edx, 16
    add edx, web_page_cache
    cmp byte [edx + WC_VALID], 1
    jne .cnx
    inc ebx
    push ecx
    push edx
    mov esi, str_web_c_tr1
    call web_append_bounded
    pop edx
    push edx
    lea esi, [edx + WC_URL]
    call web_append_bounded
    mov esi, str_web_tag_qgt
    call web_append_bounded
    pop edx
    push edx
    lea esi, [edx + WC_URL]
    call web_append_bounded
    mov esi, str_web_c_tr2
    call web_append_bounded
    pop edx
    mov eax, [edx + WC_BLEN]
    call web_append_dec
    mov esi, str_web_c_tr3
    call web_append_bounded
    pop ecx
.cnx:
    inc ecx
    jmp .cl
.cd:
    test ebx, ebx
    jnz .cookies_sec
    mov esi, str_web_c_none
    call web_append_bounded

.cookies_sec:
    mov esi, str_web_c_ck_hdr
    call web_append_bounded
    xor ecx, ecx
    xor ebx, ebx
.ckl:
    cmp ecx, WEB_COOKIE_MAX
    jae .ckd
    imul edx, ecx, WEB_COOKIE_SZ
    add edx, web_cookies
    cmp byte [edx + WCK_USED], 1
    jne .cknx
    inc ebx
    push ecx
    push edx
    mov esi, str_web_c_r1
    call web_append_bounded
    pop edx
    push edx
    lea esi, [edx + WCK_DOMAIN]
    call web_append_bounded
    mov esi, str_web_c_mid
    call web_append_bounded
    pop edx
    push edx
    lea esi, [edx + WCK_NAME]
    call web_append_bounded
    mov esi, str_web_c_eq
    call web_append_bounded
    pop edx
    lea esi, [edx + WCK_VAL]
    call web_append_bounded
    mov esi, str_web_c_r2
    call web_append_bounded
    pop ecx
.cknx:
    inc ecx
    jmp .ckl
.ckd:
    test ebx, ebx
    jnz .img_sec
    mov esi, str_web_c_none
    call web_append_bounded

.img_sec:
    mov esi, str_web_c_img_hdr
    call web_append_bounded
    xor ecx, ecx
    xor ebx, ebx
.iml:
    cmp ecx, IMG_MAX_SLOTS
    jae .imd
    imul edx, ecx, IMG_SLOT_SZ
    add edx, img_slots
    cmp byte [edx + IS_OK], 1
    jne .imnx
    inc ebx
    push ecx
    push edx
    mov esi, str_web_c_r1
    call web_append_bounded
    pop edx
    push edx
    lea esi, [edx + IS_URL]
    call web_append_bounded
    mov esi, str_web_c_mid
    call web_append_bounded
    pop edx
    push edx
    mov eax, [edx + IS_W]
    call web_append_dec
    cmp edi, ebp
    jae .imx
    mov byte [edi], 'x'
    inc edi
.imx:
    pop edx
    mov eax, [edx + IS_H]
    call web_append_dec
    mov esi, str_web_c_r2
    call web_append_bounded
    pop ecx
.imnx:
    inc ecx
    jmp .iml
.imd:
    test ebx, ebx
    jnz .dns_sec
    mov esi, str_web_c_none
    call web_append_bounded

.dns_sec:
    mov esi, str_web_c_dns_hdr
    call web_append_bounded
    xor ecx, ecx
    xor ebx, ebx
.dnl:
    cmp ecx, DNS_CACHE_MAX
    jae .dnd
    imul edx, ecx, DNS_CACHE_SZ
    add edx, dns_cache
    cmp byte [edx + 0], 1
    jne .dnnx
    inc ebx
    push ecx
    push edx
    mov esi, str_web_c_r1
    call web_append_bounded
    pop edx
    push edx
    lea esi, [edx + 12]
    call web_append_bounded
    mov esi, str_web_c_mid
    call web_append_bounded
    pop edx
    mov eax, [edx + 4]
    call web_append_ip
    mov esi, str_web_c_r2
    call web_append_bounded
    pop ecx
.dnnx:
    inc ecx
    jmp .dnl
.dnd:
    test ebx, ebx
    jnz .done
    mov esi, str_web_c_none
    call web_append_bounded
.done:
    mov esi, str_web_cache_ftr
    call web_append_bounded
    mov esi, str_web_cache_st
    call web_finish_about
    call img_cache_clear
    mov dword [web_img_loaded_cnt], 0
    popad
    ret

web_load_info_page:
    pushad
    ; Snapshot current page metadata before about:info overwrites URL/title
    push edi
    mov esi, web_url_buf
    mov edi, web_tmp_src
    mov ecx, WEB_URL_MAX
    call web_copy_bounded
    mov eax, [html_body_len]
    mov [web_info_len], eax
    mov eax, [web_last_code]
    mov [web_info_code], eax
    mov eax, [web_last_ip]
    mov [web_info_ip], eax
    mov ax, [web_last_port]
    mov [web_info_port], ax
    mov eax, [web_link_cnt]
    mov [web_info_links], eax
    mov eax, [web_img_loaded_cnt]
    mov [web_info_imgs], eax
    mov eax, [web_form_cnt]
    mov [web_info_forms], eax
    mov eax, [web_anc_cnt]
    mov [web_info_ancs], eax
    pop edi

    mov esi, str_web_info_url
    call web_begin_about
    mov esi, str_web_info_1
    call web_append_bounded
    mov esi, web_tmp_src
    call web_append_bounded
    mov esi, str_web_info_2
    call web_append_bounded
    mov eax, [web_info_code]
    call web_append_dec
    mov esi, str_web_info_3
    call web_append_bounded
    mov eax, [web_info_len]
    call web_append_dec
    mov esi, str_web_info_4
    call web_append_bounded
    mov eax, [web_info_ip]
    call web_append_ip
    cmp edi, ebp
    jae .sk_p
    mov byte [edi], ':'
    inc edi
.sk_p:
    movzx eax, word [web_info_port]
    call web_append_dec
    mov esi, str_web_info_5
    call web_append_bounded
    mov eax, [web_info_links]
    call web_append_dec
    mov esi, str_web_info_6
    call web_append_bounded
    mov eax, [web_info_imgs]
    call web_append_dec
    mov esi, str_web_info_7
    call web_append_bounded
    mov eax, [web_info_forms]
    call web_append_dec
    mov esi, str_web_info_8
    call web_append_bounded
    mov eax, [web_info_ancs]
    call web_append_dec
    mov esi, str_web_info_9
    call web_append_bounded
    mov esi, web_raw_hdrs_snap
    cmp byte [esi], 0
    jne .hdrs_ok
    mov esi, str_web_info_nohdrs
.hdrs_ok:
    call web_append_bounded
    mov esi, str_web_info_end
    call web_append_bounded
    mov esi, str_web_info_st
    call web_finish_about
    popad
    ret

web_load_help_page:
    pushad
    mov esi, str_web_help_url
    call web_begin_about
    mov esi, str_web_html_help
    call web_append_bounded
    mov esi, str_web_help_st
    call web_finish_about
    call img_cache_clear
    mov dword [web_img_loaded_cnt], 0
    popad
    ret

web_load_jsdemo:
    pushad
    mov esi, str_web_jsdemo_url
    call web_begin_about
    mov esi, str_web_html_jsdemo
    call web_append_bounded
    mov esi, str_web_jsdemo_st
    call web_finish_about
    call img_cache_clear
    mov dword [web_img_loaded_cnt], 0
    popad
    ret

web_load_console_page:
    pushad
    mov esi, str_web_console_url
    call web_begin_about
    mov esi, str_web_con_hdr
    call web_append_bounded
    xor ecx, ecx
.cl:
    cmp ecx, [js_con_line_cnt]
    jae .cd
    mov eax, [JS_CONSOLE_IDX + ecx*8 + 0]
    lea esi, [JS_CONSOLE_BUF + eax]
    call web_append_bounded
    cmp edi, ebp
    jae .cd
    mov byte [edi], 10
    inc edi
    inc ecx
    jmp .cl
.cd:
    mov esi, str_web_con_ftr
    call web_append_bounded
    mov esi, str_web_con_st
    call web_finish_about
    popad
    ret

; Save current document / raw buffer to HackFS using [web_save_fn]
web_save_page_to_hackfs:
    pushad
    cmp byte [fs_mounted], 1
    jne .no_fs
    cmp byte [web_save_fn], 0
    je .bad_fn
    ; Sanitize filename (strip path slashes, spaces -> '_')
    mov esi, web_save_fn
    mov edi, web_tmp_src
    mov ecx, 30
.san:
    lodsb
    test al, al
    jz .san_d
    cmp al, '/'
    je .san_d
    cmp al, '\'
    je .san_d
    cmp al, ' '
    jne .san_st
    mov al, '_'
.san_st:
    mov [edi], al
    inc edi
    dec ecx
    jnz .san
.san_d:
    mov byte [edi], 0
    cmp byte [web_tmp_src], 0
    je .bad_fn
    mov ecx, [html_body_len]
    mov edx, [html_body_ptr]
    cmp byte [web_is_download], 1
    jne .sz_src_ok
    mov ecx, [web_dl_raw_len]
    mov edx, HTML_BODY_BUF
.sz_src_ok:
    cmp ecx, FS_MAX_SIZE
    jbe .sz_ok
    mov dword [web_save_msg_ptr], str_web_sv_toobig
    clc
    popad
    ret
.sz_ok:
    mov esi, web_tmp_src
    mov bl, 1
    call fs_write_file
    jnc .err_wr
    mov dword [web_save_msg_ptr], str_web_sv_ok
    mov esi, str_web_sv_ok
    mov edi, http_status_str
    mov ecx, 43
    call web_copy_bounded
    popad
    stc
    ret
.no_fs:
    mov dword [web_save_msg_ptr], str_web_sv_nofs
    popad
    clc
    ret
.bad_fn:
    mov dword [web_save_msg_ptr], str_web_sv_badfn
    popad
    clc
    ret
.err_wr:
    mov dword [web_save_msg_ptr], str_web_sv_err
    popad
    clc
    ret

; Suggest default filename from URL or Content-Disposition into web_save_fn
web_suggest_save_fn:
    pushad
    cmp byte [web_disp_fn], 0
    je .from_url
    mov esi, web_disp_fn
    jmp .cp
.from_url:
    mov esi, web_url_buf
    mov ebx, esi
.scan:
    lodsb
    test al, al
    jz .got
    cmp al, '/'
    jne .chk_q
    mov ebx, esi
    jmp .scan
.chk_q:
    cmp al, '?'
    je .got
    cmp al, '#'
    je .got
    jmp .scan
.got:
    cmp byte [ebx], 0
    je .def
    cmp byte [ebx], '?'
    je .def
    mov esi, ebx
    jmp .cp
.def:
    mov esi, str_web_def_save
.cp:
    mov edi, web_save_fn
    mov ecx, 28
.cl:
    lodsb
    test al, al
    jz .cd
    cmp al, '?'
    je .cd
    cmp al, '#'
    je .cd
    cmp al, ':'
    jne .st
    mov al, '_'
.st:
    mov [edi], al
    inc edi
    dec ecx
    jnz .cl
.cd:
    mov byte [edi], 0
    cmp byte [web_save_fn], 0
    jne .len
    mov esi, str_web_def_save
    mov edi, web_save_fn
    mov ecx, 28
    call web_copy_bounded
.len:
    mov esi, web_save_fn
    call str_len
    mov [web_save_fn_len], eax
    popad
    ret

; ----------------------------------------------------------------------------
; Scalar Browser State (compact — big arrays live at WEB_RAM_BASE!)
; ----------------------------------------------------------------------------
web_edit_mode:      db 0
web_view_mode:      db 0
web_src_writable:   db 0
web_url_focus:      db 1
web_cur_tls:        db 0
web_img_enabled:    db 1
web_show_favbar:    db 1
web_show_status:    db 1
web_paper_mode:     db 0
web_offline_mode:   db 0
web_text_large:     db 0
web_bkm_loaded_fs:  db 0
web_from_cache:     db 0
web_loading:        db 0
web_cancelled:      db 0
web_force_reload:   db 0
web_skip_hist:      db 0
web_req_is_post:    db 0
web_last_proto:     db 0                ; 0=about, 1=file, 2=http, 3=https
web_nonnav_kind:    db 0                ; 1=js, 2=mailto, 3=tel, 4=data
web_find_open:      db 0
web_find_focus:     db 0
web_save_dlg_open:  db 0
web_addr_dd_open:   db 0
web_active_menu:    db 0
web_form_parsed:    db 0
web_is_download:    db 0
web_pending_anchor: db 0
web_js_enabled:     db 1
web_js_console_open: db 0
web_js_console_focus: db 0
web_js_alert_open:  db 0
web_js_repl_len:    dd 0
web_js_console_scroll: dd 0
web_orig_body_len:  dd 0
web_dl_raw_len:     dd 0
web_img_use_tls:    db 0
web_img_port:       dw 80
web_dst_port:       dw 80
web_last_port:      dw 80
web_info_port:      dw 0

web_scroll_y:       dd 0
web_content_h:      dd 0
web_url_len:        dd 0
web_url_cursor:     dd 0
web_url_hscroll:    dd 0
web_redir_depth:    dd 0
web_dst_ip:         dd 0
web_last_ip:        dd 0
web_last_code:      dd 0
web_last_err_kind:  dd 0
web_load_pct:       dd 0
web_throb_phase:    dd 0
web_hist_cnt:       dd 0
web_hist_idx:       dd -1
web_cache_next:     dd 0
web_vis_next:       dd 0
web_link_cnt:       dd 0
web_hover_idx:      dd -1
web_img_loaded_cnt: dd 0
web_anc_cnt:        dd 0
web_css_cnt:        dd 0
web_form_cnt:       dd 0
web_ctrl_cnt:       dd 0
web_hid_cnt:        dd 0
web_opt_cnt:        dd 0
web_focus_ctrl:     dd -1
web_sel_dd_ctrl:    dd -1
web_sel_dd_hover:   dd -1
web_menu_hover:     dd -1
web_addr_dd_hover:  dd -1
web_form_body_len:  dd 0
web_find_len:       dd 0
web_find_cnt:       dd 0
web_find_cur:       dd 0
web_save_fn_len:    dd 0
web_save_msg_ptr:   dd 0
web_vp_x:           dd 0
web_vp_y:           dd 0
web_vp_w:           dd 0
web_vp_h:           dd 0
web_info_len:       dd 0
web_info_code:      dd 0
web_info_ip:        dd 0
web_info_links:     dd 0
web_info_imgs:      dd 0
web_info_forms:     dd 0
web_info_ancs:      dd 0
web_page_title:     times 44 db 0
web_saved_status:   times 44 db 0
web_num_tmp:        times 16 db 0

; ----------------------------------------------------------------------------
; Core Strings & Built-In Pages
; ----------------------------------------------------------------------------
str_web_home_url:   db "about:home", 0
str_web_hackos_url: db "about:hackos", 0
str_web_bkm_url:    db "about:bookmarks", 0
str_web_hist_url:   db "about:history", 0
str_web_files_url:  db "about:files", 0
str_web_cache_url:  db "about:cache", 0
str_web_info_url:   db "about:info", 0
str_web_help_url:   db "about:help", 0
str_web_jsdemo_url: db "about:jsdemo", 0
str_web_console_url: db "about:console", 0
str_web_jsdemo_st:  db "JS PLAYGROUND", 0
str_web_con_st:     db "JS CONSOLE", 0
str_web_about_url:  db "about:about", 0
str_web_about_pfx:  db "about:", 0
str_web_file_pfx:   db "file://", 0
str_web_http:       db "http://", 0
str_web_https:      db "https://", 0
str_web_fn_bkm:     db "bookmarks.txt", 0
str_web_def_save:   db "page.htm", 0
str_web_mime_html:  db "text/html", 0
str_web_local_st:   db "LOCAL PORTAL", 0
str_web_bkm_st:     db "FAVORITES", 0
str_web_hist_st:    db "HISTORY", 0
str_web_files_st:   db "LOCAL FILES", 0
str_web_cache_st:   db "CACHE & COOKIES", 0
str_web_info_st:    db "PAGE INFO", 0
str_web_help_st:    db "HELP & SHORTCUTS", 0
str_web_bkm_saved:  db "Saved to Favorites!", 0
str_web_bkm_ram:    db "Saved (RAM only - no HackFS)", 0
str_web_bkm_full:   db "Favorites full (4 KB max)", 0
str_web_sv_ok:      db "Saved to HackFS!", 0
str_web_sv_nofs:    db "HackFS not formatted/mounted", 0
str_web_sv_badfn:   db "Enter a valid filename", 0
str_web_sv_toobig:  db "File exceeds 64 KB HackFS cap", 0
str_web_sv_err:     db "HackFS write failed", 0
str_web_tag_qgt:    db '">', 0

str_web_bkm_default:
    db "http://frogfind.com|FrogFind Search (GIF!)", 10
    db "http://68k.news|68k News Headlines", 10
    db "https://lite.duckduckgo.com/lite/|DuckDuckGo Lite (TLS 1.3)", 10
    db "https://example.com|Example Domain (TLS 1.3)", 10
    db "file://index.htm|HackFS Local Home", 10
    db "about:files|Local Files Directory", 10
    db "about:jsdemo|JavaScript Playground", 10
    db "about:cache|Cache, Cookies & DNS", 10, 0

str_web_html_home:
    db "<html><head><title>HackOS Navigator 95</title></head><body>"
    db '<center><h1><font color="#00F0FF">HackOS</font> Navigator 95</h1></center>'
    db '<center><img src="about:logo.gif" alt="GIF"> <img src="about:badge.png" alt="PNG"> <img src="about:chip.bmp" alt="BMP"> <img src="about:photo.jpg" alt="JPG"></center>'
    db '<center><small>Win95-Era Browser &bull; <b>HTTP/1.1</b> &bull; <b>TLS 1.3</b> &bull; <b>GIF/PNG/BMP/JPEG</b></small></center><hr>'
    db '<form action="http://frogfind.com/" method="GET"><center>Web Search: <input type="text" name="q" value=""> <input type="submit" value="Search!"></center></form>'
    db "<table><tr><th>Destination</th><th>Proto</th><th>Notes</th></tr>"
    db '<tr><td><a href="http://frogfind.com">frogfind.com</a></td><td>HTTP</td><td>Centered + frog GIF</td></tr>'
    db '<tr><td><a href="http://68k.news">68k.news</a></td><td>HTTP</td><td>News + word-wrap</td></tr>'
    db '<tr><td><a href="https://lite.duckduckgo.com/lite/">DDG Lite</a></td><td>TLS 1.3</td><td>Search + POST forms</td></tr>'
    db '<tr><td><a href="https://example.com">example.com</a></td><td>TLS 1.3</td><td>Encrypted HTTPS 200</td></tr>'
    db '<tr><td><a href="about:bookmarks">Favorites</a></td><td>Local</td><td>Add/Delete bookmarks</td></tr>'
    db '<tr><td><a href="about:history">History</a> | <a href="about:files">Files</a></td><td>Local</td><td>Session &amp; HackFS</td></tr>'
    db '<tr><td><a href="about:jsdemo">JS Demo</a> | <a href="about:console">Console</a></td><td>JS</td><td>Live DOM &amp; Timers</td></tr>'
    db '<tr><td><a href="about:cache">Cache</a> | <a href="about:help">Help</a></td><td>Local</td><td>RAM/Cookies/DNS/Keys</td></tr>'
    db "</table>"
    db "<blockquote><b>Tips:</b> <code>Ctrl+L</code> Address &bull; <code>Ctrl+F</code> Find &bull; <code>Ctrl+U</code> Source &bull; <code>Ctrl+S</code> Save &bull; <code>Alt+Left/Right</code> Back/Fwd</blockquote>"
    db "</body></html>", 0

str_web_bkm_hdr:
    db "<html><head><title>Favorites</title></head><body><h1>Favorites</h1><hr><table><tr><th>Site</th><th>Action</th></tr>", 0
str_web_bkm_tr1:    db '<tr><td><a href="', 0
str_web_bkm_tr2:    db '</a></td><td><a href="about:delbkm?', 0
str_web_bkm_tr3:    db '">[Del]</a></td></tr>', 0
str_web_bkm_ftr:
    db '</table><hr><form action="about:addbkm" method="GET"><p>Add URL: <input type="text" name="url" value="http://"> <input type="submit" value="Add"></p></form>'
    db '<p><small>Synced with HackFS <code>bookmarks.txt</code> when mounted.</small></p></body></html>', 0

str_web_hist_hdr:
    db '<html><head><title>History</title></head><body><h1>Browsing History</h1><p><a href="about:clearhist">[Clear History]</a></p><hr><table><tr><th>Page</th><th>Status</th></tr>', 0
str_web_hist_tr1:   db '<tr><td><a href="', 0
str_web_hist_tr2:   db "</a></td><td>", 0
str_web_hist_tr3:   db "</td></tr>", 0
str_web_hist_empty: db "<tr><td>No pages visited yet.</td><td>-</td></tr>", 0
str_web_hist_ftr:   db "</table></body></html>", 0

str_web_files_hdr:
    db "<html><head><title>Local Files</title></head><body><h1>HackFS Local Files</h1><hr><table><tr><th>Filename</th><th>Bytes</th></tr>", 0
str_web_files_tr1:  db '<tr><td><a href="file://', 0
str_web_files_tr2:  db "</a></td><td>", 0
str_web_files_tr3:  db "</td></tr>", 0
str_web_files_empty: db "<tr><td>No files found.</td><td>0</td></tr>", 0
str_web_files_nofs: db "<tr><td>HackFS is not formatted or mounted.</td><td>-</td></tr>", 0
str_web_files_ftr:  db "</table></body></html>", 0

str_web_cache_hdr:
    db "<html><head><title>Cache &amp; Cookies</title></head><body><h1>Cache, Cookies &amp; DNS</h1>"
    db '<p><a href="about:clearcache">[Clear Cache]</a> &bull; <a href="about:clearcookies">[Clear Cookies]</a> &bull; <a href="about:flushdns">[Flush DNS]</a></p><hr>'
    db "<h2>RAM Page Cache</h2><table><tr><th>URL</th><th>Bytes</th></tr>", 0
str_web_c_tr1:      db '<tr><td><a href="', 0
str_web_c_tr2:      db "</a></td><td>", 0
str_web_c_tr3:      db "</td></tr>", 0
str_web_c_none:     db "<tr><td>(empty)</td><td>-</td></tr>", 0
str_web_c_ck_hdr:   db "</table><h2>HTTP Cookies</h2><table><tr><th>Domain</th><th>Cookie</th></tr>", 0
str_web_c_img_hdr:  db "</table><h2>Image Cache</h2><table><tr><th>Source</th><th>Size</th></tr>", 0
str_web_c_dns_hdr:  db "</table><h2>DNS Cache</h2><table><tr><th>Host</th><th>IP</th></tr>", 0
str_web_c_r1:       db "<tr><td>", 0
str_web_c_mid:      db "</td><td>", 0
str_web_c_eq:       db "=", 0
str_web_c_r2:       db "</td></tr>", 0
str_web_cache_ftr:  db "</table></body></html>", 0

str_web_info_1:     db "<html><head><title>Page Info</title></head><body><h1>Page Properties</h1><hr><table><tr><th>Field</th><th>Value</th></tr><tr><td>URL</td><td>", 0
str_web_info_2:     db "</td></tr><tr><td>HTTP Code</td><td>", 0
str_web_info_3:     db "</td></tr><tr><td>Body Size</td><td>", 0
str_web_info_4:     db " bytes</td></tr><tr><td>Remote IP</td><td>", 0
str_web_info_5:     db "</td></tr><tr><td>Links</td><td>", 0
str_web_info_6:     db "</td></tr><tr><td>Images</td><td>", 0
str_web_info_7:     db "</td></tr><tr><td>Forms</td><td>", 0
str_web_info_8:     db "</td></tr><tr><td>Anchors</td><td>", 0
str_web_info_9:     db "</td></tr></table><h2>Response Headers</h2><pre>", 0
str_web_info_nohdrs: db "(local page - no HTTP headers)", 0
str_web_info_end:   db "</pre></body></html>", 0

str_web_html_help:
    db "<html><head><title>Navigator Help</title></head><body><h1>HackOS Navigator 95 Help</h1><hr>"
    db "<h2>Keyboard Shortcuts</h2><table><tr><th>Key</th><th>Action</th></tr>"
    db "<tr><td><code>Ctrl+L</code></td><td>Focus Address Bar</td></tr>"
    db "<tr><td><code>Ctrl+R</code></td><td>Force Reload (bypass cache)</td></tr>"
    db "<tr><td><code>Alt+Left/Right</code></td><td>Back / Forward</td></tr>"
    db "<tr><td><code>Ctrl+F / Ctrl+G</code></td><td>Find in Page / Next Match</td></tr>"
    db "<tr><td><code>Ctrl+D</code></td><td>Add to Favorites</td></tr>"
    db "<tr><td><code>Ctrl+H</code></td><td>View History</td></tr>"
    db "<tr><td><code>Ctrl+U</code></td><td>View / Edit HTML Source</td></tr>"
    db "<tr><td><code>Ctrl+S</code></td><td>Save Page to HackFS</td></tr>"
    db "<tr><td><code>Esc</code></td><td>Close Menu / Stop Load</td></tr>"
    db "<tr><td><code>Up/Dn/PgUp/PgDn</code></td><td>Scroll Document</td></tr>"
    db "</table><h2>Built-in Pages</h2>"
    db "<ul><li><code>about:home</code> - Portal &amp; search</li>"
    db "<li><code>about:bookmarks</code> - Manage Favorites</li>"
    db "<li><code>about:history</code> - Session history</li>"
    db "<li><code>about:files</code> - Browse HackFS</li>"
    db "<li><code>about:cache</code> - RAM/Cookie/Img/DNS inspector</li>"
    db "<li><code>about:jsdemo</code> - Interactive JS Playground</li>"
    db "<li><code>about:console</code> - JS Console log viewer</li>"
    db "<li><code>about:info</code> - Current page headers &amp; stats</li></ul>"
    db "</body></html>", 0

str_web_con_hdr:
    db "<html><head><title>JS Console</title></head><body><h1>JavaScript Console Log</h1><hr><pre>", 0
str_web_con_ftr:
    db '</pre><p><a href="about:jsdemo">[JS Demo]</a></p></body></html>', 0

str_web_html_jsdemo:
    db "<html><head><title>JS Playground</title></head><body>"
    db '<h1><font color="#00F0FF">HackOS</font> JavaScript Playground</h1><hr>'
    db "<script>document.write('<p><b>document.write:</b> HackOS JS Engine is LIVE!</p>');</script>"
    db '<p>Live Clock: <b id="clk">--:--:--</b></p>'
    db '<p>Click Counter: <b id="cnt">0</b> '
    db '<button type="button" onclick="c++;document.getElementById(', "'cnt'", ').innerHTML=c;">Increment</button> '
    db '<button type="button" onclick="c=0;document.getElementById(', "'cnt'", ').innerHTML=0;">Reset</button> '
    db '<button type="button" onclick="alert(', "'Hello from HackOS JS!'", ');">Alert!</button></p>'
    db '<p>Calculator: <input id="expr" type="text" value="6*7"> '
    db '<button type="button" onclick="document.getElementById(', "'res'", ').innerHTML=eval(document.getElementById(', "'expr'", ').value);">Eval</button> '
    db 'Result: <b id="res">?</b></p>'
    db '<p>DOM Box: <b id="box">Visible text</b> '
    db '<button type="button" onclick="vis=!vis;document.getElementById(', "'box'", ').style.display=vis?', "'inline'", ':', "'none'", ';">Toggle</button></p>'
    db '<div id="items"><b>Items:</b></div>'
    db '<p><button type="button" onclick="n++;var el=document.createElement(', "'div'", ');el.textContent=', "'Item #'", '+n;document.getElementById(', "'items'", ').appendChild(el);">Add Item</button></p>'
    db "<script>"
    db "var c=0,n=0,vis=true;"
    db "function tick(){var d=new Date();document.getElementById('clk').innerHTML=d.toString();}"
    db "tick();setInterval(tick,1000);"
    db "</script>"
    db '<hr><p><small>Tip: Press <code>Ctrl+J</code> to open the interactive JS Console drawer.</small></p>'
    db "</body></html>", 0

; Legacy compatibility alias for other modules (e.g. gcal.asm)
str_prefix_ci:
    jmp web_str_prefix_ci

; Include browser submodules
%include "src/kernel/web_net.asm"
%include "src/kernel/web_render.asm"
%include "src/kernel/web_ui.asm"
%include "src/kernel/web_js.asm"
%include "src/kernel/web_js_dom.asm"
