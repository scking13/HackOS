; ============================================================================
; HackOS Kernel - HackFS File Manager App (v0.6)
; ============================================================================
; Client area: 500 x 338
; Features:
;   - Shows ATA drive model, size (MB), and HackFS mount status / file count
;   - [Open] (opens .htm/.html in Cyber Browser, others in Notepad)
;   - [New] creates an empty file with the typed filename
;   - [Del] deletes selected file
;   - [SaveAll] persists wifi.cfg, wacom.cal, calendar.dat, notes.txt
;   - [Refresh] reloads HackFS from disk
;   - [Format] 2-step confirmation ([Format] -> [CONFIRM?])
;   - Clickable file list (10 visible rows x 19px) with [Up]/[Dn] scroll
; ============================================================================

FILES_VISIBLE   equ 10

files_init:
    pushad
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    mov byte [files_in_focus], 0
    mov byte [files_in_buf], 0
    mov dword [files_in_len], 0
    mov byte [files_fmt_arm], 0
    mov dword [files_status_ptr], str_fm_ready
    popad
    ret

files_handle_key:
    pushad
    cmp byte [files_mode], 1
    jne .loc_key
    call files_smb_key
    popad
    ret
.loc_key:
    cmp al, 0x83                        ; Up Arrow
    je .sel_up
    cmp al, 0x84                        ; Down Arrow
    je .sel_dn
    cmp byte [files_in_focus], 1
    jne .done
    cmp al, 0x03
    je .fi_copy
    cmp al, 0x18
    je .fi_cut
    cmp al, 0x16
    je .fi_paste
    cmp al, 8                           ; Backspace
    je .bs
    cmp al, 10                          ; Enter -> create new file
    je .do_new
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    jmp .fi_ins
.fi_copy:
    mov esi, files_in_buf
    call sys_clip_copy_z
    jmp .done
.fi_cut:
    mov esi, files_in_buf
    call sys_clip_copy_z
    mov byte [files_in_buf], 0
    mov dword [files_in_len], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.fi_paste:
    mov edi, files_in_buf
    mov ebx, files_in_len
    mov ecx, 30
    call sys_clip_paste_line
    jmp .done
.fi_ins:
    mov ecx, [files_in_len]
    cmp ecx, 30
    jae .done
    mov [files_in_buf + ecx], al
    inc ecx
    mov byte [files_in_buf + ecx], 0
    mov [files_in_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.bs:
    mov ecx, [files_in_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [files_in_buf + ecx], 0
    mov [files_in_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.sel_up:
    cmp dword [files_sel_idx], 0
    je .done
    dec dword [files_sel_idx]
    mov eax, [files_sel_idx]
    cmp eax, [files_scroll]
    jae .su_ok
    mov [files_scroll], eax
.su_ok:
    mov byte [gui_full_dirty], 1
    jmp .done
.sel_dn:
    mov eax, [files_sel_idx]
    inc eax
    cmp eax, [fs_file_count]
    jae .done
    mov [files_sel_idx], eax
    mov ebx, [files_scroll]
    add ebx, FILES_VISIBLE
    cmp eax, ebx
    jb .sd_ok
    inc dword [files_scroll]
.sd_ok:
    mov byte [gui_full_dirty], 1
    jmp .done
.do_new:
    call files_create_new
.done:
    popad
    ret

; Client-relative click handler (EAX=cx, EBX=cy)
files_handle_click:
    pushad
    ; Top-right mode toggle pills: [Local] (x=340..404, y=4..22), [SMB LAN] (x=408..488, y=4..22)
    cmp ebx, 24
    jge .not_mode
    cmp eax, 340
    jl .not_mode
    cmp eax, 404
    jge .m_smb
    mov byte [files_mode], 0
    mov byte [gui_full_dirty], 1
    popad
    ret
.m_smb:
    cmp eax, 488
    jg .not_mode
    mov byte [files_mode], 1
    mov byte [gui_full_dirty], 1
    popad
    ret
.not_mode:
    cmp byte [files_mode], 1
    jne .loc_click
    call files_smb_click
    popad
    ret
.loc_click:
    ; Toolbar row y in [48..72)
    cmp ebx, 48
    jl .done
    cmp ebx, 72
    jge .chk_in_box
    ; [Open] x=10..60
    cmp eax, 10
    jl .done
    cmp eax, 60
    jge .b_new
    mov byte [files_fmt_arm], 0
    call files_open_selected
    mov byte [gui_full_dirty], 1
    jmp .done
.b_new:
    ; [New] x=64..108
    cmp eax, 64
    jl .done
    cmp eax, 108
    jge .b_del
    mov byte [files_fmt_arm], 0
    call files_create_new
    mov byte [gui_full_dirty], 1
    jmp .done
.b_del:
    ; [Del] x=112..152
    cmp eax, 112
    jl .done
    cmp eax, 152
    jge .b_save
    mov byte [files_fmt_arm], 0
    call files_delete_selected
    mov byte [gui_full_dirty], 1
    jmp .done
.b_save:
    ; [SaveAll] x=156..228
    cmp eax, 156
    jl .done
    cmp eax, 228
    jge .b_ref
    mov byte [files_fmt_arm], 0
    cmp byte [fs_mounted], 1
    jne .not_mnt
    call fs_save_all_state
    mov dword [files_status_ptr], str_fm_saved
    mov byte [gui_full_dirty], 1
    jmp .done
.b_ref:
    ; [Refresh] x=232..300
    cmp eax, 232
    jl .done
    cmp eax, 300
    jge .b_fmt
    mov byte [files_fmt_arm], 0
    call fs_init
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    mov dword [files_status_ptr], str_fm_ref
    mov byte [gui_full_dirty], 1
    jmp .done
.b_fmt:
    ; [Format] / [CONFIRM?] x=304..396
    cmp eax, 304
    jl .done
    cmp eax, 396
    jge .b_up
    cmp byte [files_fmt_arm], 1
    je .do_fmt
    mov byte [files_fmt_arm], 1
    mov dword [files_status_ptr], str_fm_arm
    mov byte [gui_full_dirty], 1
    jmp .done
.do_fmt:
    mov byte [files_fmt_arm], 0
    call fs_format
    jnc .fmt_fail
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    mov dword [files_status_ptr], str_fm_fmted
    mov byte [gui_full_dirty], 1
    jmp .done
.fmt_fail:
    mov dword [files_status_ptr], str_fm_fmterr
    mov byte [gui_full_dirty], 1
    jmp .done
.b_up:
    ; [Up] x=416..448
    cmp eax, 416
    jl .done
    cmp eax, 448
    jge .b_dn
    cmp dword [files_scroll], 0
    je .done
    dec dword [files_scroll]
    mov byte [gui_full_dirty], 1
    jmp .done
.b_dn:
    ; [Dn] x=456..488
    cmp eax, 456
    jl .done
    cmp eax, 488
    jge .done
    mov eax, [files_scroll]
    add eax, FILES_VISIBLE
    cmp eax, [fs_file_count]
    jae .done
    inc dword [files_scroll]
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_in_box:
    ; Filename input box y in [78..100), x in [10..310)
    cmp ebx, 78
    jl .done
    cmp ebx, 100
    jge .chk_list
    cmp eax, 10
    jl .done
    cmp eax, 310
    jge .chk_inst_btn
    mov byte [files_in_focus], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_inst_btn:
    ; [InstHDD] / [CONF HDD?] x in [384..486)
    cmp eax, 384
    jl .done
    cmp eax, 486
    jge .done
    cmp byte [files_inst_arm], 1
    je .do_inst_hdd
    mov byte [files_inst_arm], 1
    mov dword [files_status_ptr], str_fm_inst_arm
    mov byte [gui_full_dirty], 1
    jmp .done
.do_inst_hdd:
    mov byte [files_inst_arm], 0
    xor eax, eax
    call hdd_install_to_drive
    mov eax, [hi_status_ptr]
    mov [files_status_ptr], eax
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_list:
    mov byte [files_in_focus], 0
    ; File list rows y in [108..298), 19px per row
    cmp ebx, 108
    jl .done
    cmp ebx, 298
    jge .done
    sub ebx, 108
    mov eax, ebx
    xor edx, edx
    mov ecx, 19
    div ecx
    add eax, [files_scroll]
    cmp eax, [fs_file_count]
    jae .done
    mov [files_sel_idx], eax
    mov byte [files_fmt_arm], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.not_mnt:
    mov dword [files_status_ptr], str_fm_nomnt
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Helper: return EDI = FS_DIR_BUF entry ptr for Nth active file (EAX=index), CF=1
files_get_nth_entry:
    push ecx
    push edx
    cmp byte [fs_mounted], 1
    jne .nf
    mov edx, eax                        ; target ordinal
    xor ecx, ecx                        ; slot
    mov edi, FS_DIR_BUF
.l:
    cmp ecx, FS_MAX_FILES
    jae .nf
    cmp byte [edi + FSE_FLAGS], 0
    je .nx
    test edx, edx
    jz .ok
    dec edx
.nx:
    add edi, FS_ENTRY_SZ
    inc ecx
    jmp .l
.ok:
    pop edx
    pop ecx
    stc
    ret
.nf:
    pop edx
    pop ecx
    clc
    ret

files_create_new:
    pushad
    cmp byte [fs_mounted], 1
    jne .nomnt
    cmp dword [files_in_len], 0
    je .noname
    mov esi, files_in_buf
    mov edx, str_empty
    xor ecx, ecx
    mov bl, 1
    call fs_write_file
    jnc .err
    mov byte [files_in_buf], 0
    mov dword [files_in_len], 0
    mov byte [files_in_focus], 0
    mov dword [files_status_ptr], str_fm_created
    mov byte [gui_full_dirty], 1
    popad
    ret
.nomnt:
    mov dword [files_status_ptr], str_fm_nomnt
    popad
    ret
.noname:
    mov byte [files_in_focus], 1
    mov dword [files_status_ptr], str_fm_type
    popad
    ret
.err:
    mov dword [files_status_ptr], str_fm_err
    popad
    ret

files_delete_selected:
    pushad
    mov eax, [files_sel_idx]
    call files_get_nth_entry
    jnc .err
    mov esi, edi
    call fs_delete_file
    jnc .err
    mov eax, [fs_file_count]
    test eax, eax
    jz .z
    cmp [files_sel_idx], eax
    jb .ok
    dec eax
    mov [files_sel_idx], eax
    jmp .ok
.z:
    mov dword [files_sel_idx], 0
.ok:
    mov dword [files_status_ptr], str_fm_del
    popad
    ret
.err:
    mov dword [files_status_ptr], str_fm_err
    popad
    ret

files_open_selected:
    pushad
    mov eax, [files_sel_idx]
    call files_get_nth_entry
    jnc .err
    mov esi, edi                        ; filename ptr
    ; Check if filename ends with ".htm" or ".html"
    call files_is_html
    jnc .chk_bmp

    ; Open in Cyber Web Browser!
    push esi
    mov edi, HTML_BUF_ADDR
    mov ecx, 60000
    call fs_read_file
    pop esi
    jnc .err
    mov [html_body_ptr], dword HTML_BUF_ADDR
    mov [html_body_len], eax
    ; Set web_url_buf = "file://<name>"
    mov edi, web_url_buf
    mov dword [edi + 0], "file"
    mov word [edi + 4], ":/"
    mov byte [edi + 6], '/'
    add edi, 7
    call copy_z_adv
    mov byte [edi], 0
    push esi
    mov esi, web_url_buf
    call str_len
    mov [web_url_len], eax
    pop esi
    mov esi, str_fm_local_st
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    mov byte [web_edit_mode], 0
    mov dword [web_scroll_y], 0
    call web_extract_title
    mov edi, WIN_WEB
    call win_restore_and_focus
    mov dword [files_status_ptr], str_fm_opened_w
    popad
    ret

.chk_bmp:
    call files_is_bmp
    jnc .open_note
    call paint_load_named
    mov edi, WIN_PAINT
    call win_restore_and_focus
    mov dword [files_status_ptr], str_fm_opened_p
    popad
    ret

.open_note:
    call note_open_file
    jnc .err
    mov edi, WIN_NOTEPAD
    call win_restore_and_focus
    mov dword [files_status_ptr], str_fm_opened_n
    popad
    ret
.err:
    mov dword [files_status_ptr], str_fm_err
    popad
    ret

; Returns CF=1 if filename at ESI ends in ".htm" or ".html" (case-insensitive)
files_is_html:
    push eax
    push esi
    push edi
    call str_len
    cmp eax, 4
    jb .no
    add esi, eax
    sub esi, 4
    mov edi, str_ext_htm
    call str_icmp_exact
    jc .yes
    cmp eax, 5
    jb .no
    dec esi
    mov edi, str_ext_html
    call str_icmp_exact
    jc .yes
.no:
    pop edi
    pop esi
    pop eax
    clc
    ret
.yes:
    pop edi
    pop esi
    pop eax
    stc
    ret

; Returns CF=1 if filename at ESI ends in ".bmp" (case-insensitive)
files_is_bmp:
    push eax
    push esi
    push edi
    call str_len
    cmp eax, 4
    jb .no
    add esi, eax
    sub esi, 4
    mov edi, str_ext_bmp
    call str_icmp_exact
    jc .yes
.no:
    pop edi
    pop esi
    pop eax
    clc
    ret
.yes:
    pop edi
    pop esi
    pop eax
    stc
    ret

; ----------------------------------------------------------------------------
; draw_client_files: EAX=cx, EBX=cy, ECX=cw, EDX=ch
; ----------------------------------------------------------------------------
draw_client_files:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    mov esi, [thm_panel_bg]
    call gfx_fill_rect

    ; Mode switcher pills (top-right): [Local] [SMB LAN]
    mov eax, 340
    mov ebx, 4
    mov ecx, 64
    mov esi, str_fm_m_loc
    call gem_draw_sbtn
    mov eax, 408
    mov ebx, 4
    mov ecx, 80
    mov esi, str_fm_m_smb
    call gem_draw_sbtn

    cmp byte [files_mode], 1
    je draw_files_smb

    ; Drive info banner (y=6..42)
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 6
    mov esi, str_fm_ata
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 40
    mov esi, ata_model_str
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 24
    mov esi, str_fm_fs_m
    mov edi, 0x0050E890
    cmp byte [fs_mounted], 1
    je .fs_hdr_d
    mov esi, str_fm_fs_u
    mov edi, 0x00FFB800
    cmp byte [ata_present], 1
    je .fs_hdr_d
    mov esi, str_fm_fs_n
    mov edi, 0x00FF5050
.fs_hdr_d:
    call gfx_draw_string

    cmp byte [ata_present], 1
    jne .toolbar
    ; Show "<MB> MB | <N> files"
    mov eax, [cli_x]
    add eax, 290
    push eax
    mov eax, [ata_size_mb]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    push eax
    call str_len
    pop edx
    lea eax, [edx + eax*8]
    mov esi, str_fm_mb_sep
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 48
    push eax
    mov eax, [fs_file_count]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x0050E890
    call gfx_draw_string
    push eax
    call str_len
    pop edx
    lea eax, [edx + eax*8]
    mov esi, str_fm_files_s
    mov edi, [thm_panel_fg]
    call gfx_draw_string

.toolbar:
    mov eax, 10
    mov ebx, 48
    mov ecx, 50
    mov esi, str_fm_b_open
    call diag_draw_btn

    mov eax, 64
    mov ebx, 48
    mov ecx, 44
    mov esi, str_fm_b_new
    call diag_draw_btn

    mov eax, 112
    mov ebx, 48
    mov ecx, 40
    mov esi, str_fm_b_del
    call diag_draw_btn

    mov eax, 156
    mov ebx, 48
    mov ecx, 72
    mov esi, str_fm_b_save
    call diag_draw_btn

    mov eax, 232
    mov ebx, 48
    mov ecx, 68
    mov esi, str_fm_b_ref
    call diag_draw_btn

    mov eax, 304
    mov ebx, 48
    mov ecx, 92
    mov esi, str_fm_b_fmt
    cmp byte [files_fmt_arm], 1
    jne .fm_fb
    mov esi, str_fm_b_conf
.fm_fb:
    call diag_draw_btn

    mov eax, 416
    mov ebx, 48
    mov ecx, 32
    mov esi, str_wb_up
    call diag_draw_btn

    mov eax, 456
    mov ebx, 48
    mov ecx, 32
    mov esi, str_wb_dn
    call diag_draw_btn

    ; Filename input box (y=78..100, x=10..310)
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 78
    mov ecx, 300
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    cmp byte [files_in_focus], 1
    jne .fi_out
    mov esi, [thm_accent]
.fi_out:
    call gfx_rect_outline
    add eax, 4
    add ebx, 3
    mov esi, files_in_buf
    mov edi, COL_BLACK
    call gfx_draw_string
    cmp byte [files_in_focus], 1
    jne .fi_lbl
    cmp dword [cur_win_active], 1
    jne .fi_lbl
    cmp byte [cursor_blink], 1
    jne .fi_lbl
    mov edx, [files_in_len]
    lea eax, [eax + edx*8]
    mov ecx, 2
    mov edx, 16
    mov esi, COL_BLACK
    call gfx_fill_rect
.fi_lbl:
    mov eax, [cli_x]
    add eax, 316
    mov ebx, [cli_y]
    add ebx, 81
    mov esi, str_fm_new_hint
    mov edi, 0x007090A0
    call gfx_draw_string

    mov eax, 384
    mov ebx, 76
    mov ecx, 102
    mov esi, str_fm_b_inst
    cmp byte [files_inst_arm], 1
    jne .in_btn_d
    mov esi, str_fm_b_icnf
.in_btn_d:
    call diag_draw_btn

    ; File list box (y=108..298)
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 108
    mov ecx, 478
    mov edx, 192
    mov esi, 0x0007121A
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline

    cmp byte [fs_mounted], 1
    jne .list_empty_msg

    xor ebp, ebp                        ; visible row 0..9
.f_row:
    cmp ebp, FILES_VISIBLE
    jae .status_bar
    mov eax, [files_scroll]
    add eax, ebp
    cmp eax, [fs_file_count]
    jae .status_bar
    push eax
    call files_get_nth_entry
    pop eax
    jnc .status_bar

    ; Row Y position
    mov ebx, ebp
    imul ebx, 19
    add ebx, [cli_y]
    add ebx, 110

    ; Highlight selected row
    cmp eax, [files_sel_idx]
    jne .no_hl
    push eax
    push ebx
    mov eax, [cli_x]
    add eax, 12
    mov ecx, 474
    mov edx, 18
    mov esi, 0x00003B5C
    call gfx_fill_rect
    pop ebx
    pop eax
.no_hl:
    ; Filename
    push edi
    mov eax, [cli_x]
    add eax, 16
    mov esi, edi
    mov edi, 0x00E0F0FF
    call gfx_draw_string
    pop edi

    ; Size (bytes)
    push edi
    mov eax, [edi + FSE_SIZE]
    mov edi, num_buf
    call fmt_dec
    mov eax, [cli_x]
    add eax, 260
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    pop edi

    ; Type tag (SYS / HTM / TXT)
    push edi
    mov esi, str_ft_sys
    mov ecx, 0x00FFB800
    cmp byte [edi + FSE_FLAGS], 3
    je .ft_d
    mov esi, edi
    call files_is_html
    jnc .ft_bmp
    mov esi, str_ft_htm
    mov ecx, 0x0000F0FF
    jmp .ft_d
.ft_bmp:
    mov esi, edi
    call files_is_bmp
    jnc .ft_txt
    mov esi, str_ft_bmp
    mov ecx, 0x00FF2090
    jmp .ft_d
.ft_txt:
    mov esi, str_ft_txt
    mov ecx, 0x0050E890
.ft_d:
    mov eax, [cli_x]
    add eax, 348
    mov edi, ecx
    call gfx_draw_string
    pop edi

    ; Date (YYYY-MM-DD)
    push edi
    mov eax, [edi + FSE_DATE]
    shr eax, 16
    mov edi, num_buf
    call fmt_dec
    mov eax, [cli_x]
    add eax, 396
    mov esi, num_buf
    mov edi, 0x0090A8B8
    call gfx_draw_string
    pop edi

    inc ebp
    jmp .f_row

.list_empty_msg:
    mov eax, [cli_x]
    add eax, 20
    mov ebx, [cli_y]
    add ebx, 130
    mov esi, str_fm_unfmt_msg
    mov edi, 0x00FFB800
    call gfx_draw_string

.status_bar:
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, 22
    mov ecx, [cli_w]
    mov edx, 22
    mov esi, [thm_frame]
    call gfx_fill_rect
    mov edi, 2
    call gfx_bevel_95
    add eax, 8
    add ebx, 3
    mov esi, [files_status_ptr]
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    popad
    ret

; ----------------------------------------------------------------------------
; SMB LAN Share Mode UI & Handlers (inside File Manager)
; ----------------------------------------------------------------------------
files_smb_get_field:
    ; Returns EDI=buf, EBX=max_len for [files_smb_focus] (1..4)
    cmp byte [files_smb_focus], 1
    jne .f2
    mov edi, smb_host
    mov ebx, 62
    ret
.f2: cmp byte [files_smb_focus], 2
    jne .f3
    mov edi, smb_share
    mov ebx, 46
    ret
.f3: cmp byte [files_smb_focus], 3
    jne .f4
    mov edi, smb_user
    mov ebx, 46
    ret
.f4:
    mov edi, smb_pass
    mov ebx, 46
    ret

files_smb_key:
    pushad
    cmp byte [files_smb_focus], 0
    je .nav_only
    cmp al, 27
    jne .k_tab
    mov byte [files_smb_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.k_tab:
    cmp al, 9                           ; Tab cycles Host->Share->User->Pass
    jne .k_ent
    inc byte [files_smb_focus]
    cmp byte [files_smb_focus], 4
    jbe .tab_ok
    mov byte [files_smb_focus], 1
.tab_ok:
    mov byte [gui_full_dirty], 1
    jmp .done
.k_ent:
    cmp al, 10                          ; Enter: smart connect or enum shares
    jne .k_c
    mov byte [files_smb_focus], 0
    call term_live_flush
    cmp byte [smb_share], 0
    jne .k_ent_conn
    cmp byte [smb_host], 0
    je .k_ent_conn
    call smb_enum_shares
    jnc .k_ent_done
    mov byte [smb_ui_view], 2
    jmp .k_ent_done
.k_ent_conn:
    call smb_connect_share
    jnc .k_ent_done
    mov byte [smb_ui_view], 0
.k_ent_done:
    mov byte [gui_full_dirty], 1
    jmp .done
.k_c:
    cmp al, 0x03                        ; Ctrl+C
    jne .k_x
    call files_smb_get_field
    mov esi, edi
    call sys_clip_copy_z
    jmp .done
.k_x:
    cmp al, 0x18                        ; Ctrl+X
    jne .k_v
    call files_smb_get_field
    mov esi, edi
    call sys_clip_copy_z
    mov byte [edi], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.k_v:
    cmp al, 0x16                        ; Ctrl+V
    jne .k_bs
    call files_smb_get_field
    mov esi, edi
    call str_len
    mov [smb_fl_tmp], eax
    mov ecx, ebx
    mov ebx, smb_fl_tmp
    call sys_clip_paste_line
    jmp .done
.k_bs:
    cmp al, 8
    jne .k_ch
    call files_smb_get_field
    mov esi, edi
    call str_len
    test eax, eax
    jz .done
    mov byte [edi + eax - 1], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.k_ch:
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    push eax
    call files_smb_get_field
    mov esi, edi
    call str_len
    mov ecx, eax
    pop eax
    cmp ecx, ebx
    jae .done
    mov [edi + ecx], al
    mov byte [edi + ecx + 1], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.nav_only:
    cmp al, 0x83
    jne .n_dn
    cmp byte [smb_ui_view], 1
    je .nu_host
    cmp byte [smb_ui_view], 2
    je .nu_sh
    cmp dword [smb_dir_sel], 0
    je .done
    dec dword [smb_dir_sel]
    mov byte [gui_full_dirty], 1
    jmp .done
.nu_host:
    cmp dword [smb_host_sel], 0
    je .done
    dec dword [smb_host_sel]
    mov byte [gui_full_dirty], 1
    jmp .done
.nu_sh:
    cmp dword [smb_share_sel], 0
    je .done
    dec dword [smb_share_sel]
    mov byte [gui_full_dirty], 1
    jmp .done
.n_dn:
    cmp al, 0x84
    jne .n_ent
    cmp byte [smb_ui_view], 1
    je .nd_host
    cmp byte [smb_ui_view], 2
    je .nd_sh
    mov eax, [smb_dir_sel]
    inc eax
    cmp eax, [smb_dir_count]
    jae .done
    mov [smb_dir_sel], eax
    mov byte [gui_full_dirty], 1
    jmp .done
.nd_host:
    mov eax, [smb_host_sel]
    inc eax
    cmp eax, [smb_host_count]
    jae .done
    mov [smb_host_sel], eax
    mov byte [gui_full_dirty], 1
    jmp .done
.nd_sh:
    mov eax, [smb_share_sel]
    inc eax
    cmp eax, [smb_share_count]
    jae .done
    mov [smb_share_sel], eax
    mov byte [gui_full_dirty], 1
    jmp .done
.n_ent:
    cmp al, 10
    jne .done
    call files_smb_activate_sel
.done:
    popad
    ret

files_smb_click:
    pushad
    ; Row 1 inputs y in [28..48): Host (x=48..252), Share (x=304..488)
    cmp ebx, 28
    jl .done
    cmp ebx, 48
    jge .r2
    cmp eax, 48
    jl .done
    cmp eax, 252
    jge .c_sh
    mov byte [files_smb_focus], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.c_sh:
    cmp eax, 304
    jl .done
    mov byte [files_smb_focus], 2
    mov byte [gui_full_dirty], 1
    jmp .done
.r2:
    ; Row 2 inputs y in [52..72): User (x=48..252), Pass (x=304..488)
    cmp ebx, 72
    jge .btns
    cmp eax, 48
    jl .done
    cmp eax, 252
    jge .c_pw
    mov byte [files_smb_focus], 3
    mov byte [gui_full_dirty], 1
    jmp .done
.c_pw:
    cmp eax, 304
    jl .done
    mov byte [files_smb_focus], 4
    mov byte [gui_full_dirty], 1
    jmp .done
.btns:
    ; Action buttons row y in [78..102)
    mov byte [files_smb_focus], 0
    cmp ebx, 78
    jl .done
    cmp ebx, 102
    jge .list
    ; [Scan] x=10..58
    cmp eax, 10
    jl .done
    cmp eax, 62
    jge .b_shares
    call term_live_flush
    xor eax, eax
    call smb_scan_lan
    mov byte [smb_ui_view], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.b_shares:
    ; [Shares] x=62..120
    cmp eax, 124
    jge .b_conn
    call term_live_flush
    call smb_enum_shares
    jnc .bsh_d
    mov byte [smb_ui_view], 2
.bsh_d:
    mov byte [gui_full_dirty], 1
    jmp .done
.b_conn:
    ; [Conn] x=124..172 (smart: blank share -> enum shares)
    cmp eax, 176
    jge .b_updir
    call term_live_flush
    cmp byte [smb_share], 0
    jne .bc_go
    cmp byte [smb_host], 0
    je .bc_go
    call smb_enum_shares
    jnc .bc_d
    mov byte [smb_ui_view], 2
    jmp .bc_d
.bc_go:
    call smb_connect_share
    jnc .bc_d
    mov byte [smb_ui_view], 0
.bc_d:
    mov byte [gui_full_dirty], 1
    jmp .done
.b_updir:
    ; [Up] x=176..210
    cmp eax, 214
    jge .b_open
    cmp byte [smb_ui_view], 0
    jne .bu_sh
    cmp byte [smb_cwd], 0
    je .bu_back_sh
    call smb_cd_up
    call smb_list_dir
    mov byte [gui_full_dirty], 1
    jmp .done
.bu_back_sh:
    cmp dword [smb_share_count], 0
    je .done
    mov byte [smb_ui_view], 2
    mov byte [gui_full_dirty], 1
    jmp .done
.bu_sh:
    cmp byte [smb_ui_view], 2
    jne .done
    cmp dword [smb_host_count], 0
    je .done
    mov byte [smb_ui_view], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.b_open:
    ; [Open] x=214..266
    cmp eax, 270
    jge .b_get
    call files_smb_activate_sel
    mov byte [gui_full_dirty], 1
    jmp .done
.b_get:
    ; [->FS] x=270..324
    cmp eax, 328
    jge .b_scfg
    cmp byte [smb_ui_view], 0
    jne .done
    call files_smb_save_local
    mov byte [gui_full_dirty], 1
    jmp .done
.b_scfg:
    ; [Save] x=328..378
    cmp eax, 414
    jge .b_su
    call fs_save_smb
    mov dword [smb_status_ptr], str_smb_st_sav
    mov byte [gui_full_dirty], 1
    jmp .done
.b_su:
    ; Scroll [Up] x=414..448
    cmp eax, 452
    jge .b_sd
    cmp byte [smb_ui_view], 1
    je .su_h
    cmp byte [smb_ui_view], 2
    je .su_s
    cmp dword [smb_dir_scroll], 0
    je .done
    dec dword [smb_dir_scroll]
    mov byte [gui_full_dirty], 1
    jmp .done
.su_h:
    cmp dword [smb_host_scroll], 0
    je .done
    dec dword [smb_host_scroll]
    mov byte [gui_full_dirty], 1
    jmp .done
.su_s:
    cmp dword [smb_share_scroll], 0
    je .done
    dec dword [smb_share_scroll]
    mov byte [gui_full_dirty], 1
    jmp .done
.b_sd:
    ; Scroll [Dn] x=452..486
    cmp byte [smb_ui_view], 1
    je .sd_h
    cmp byte [smb_ui_view], 2
    je .sd_s
    inc dword [smb_dir_scroll]
    mov byte [gui_full_dirty], 1
    jmp .done
.sd_h:
    inc dword [smb_host_scroll]
    mov byte [gui_full_dirty], 1
    jmp .done
.sd_s:
    inc dword [smb_share_scroll]
    mov byte [gui_full_dirty], 1
    jmp .done
.list:
    ; List rows y in [110..300) (10 rows x 19px)
    cmp ebx, 110
    jl .done
    cmp ebx, 300
    jge .done
    sub ebx, 110
    mov eax, ebx
    xor edx, edx
    mov ecx, 19
    div ecx
    cmp byte [smb_ui_view], 1
    je .lc_host
    cmp byte [smb_ui_view], 2
    je .lc_share
    add eax, [smb_dir_scroll]
    cmp eax, [smb_dir_count]
    jae .done
    cmp eax, [smb_dir_sel]
    je .dbl_open
    mov [smb_dir_sel], eax
    mov byte [gui_full_dirty], 1
    jmp .done
.lc_host:
    add eax, [smb_host_scroll]
    cmp eax, [smb_host_count]
    jae .done
    cmp eax, [smb_host_sel]
    je .dbl_open
    mov [smb_host_sel], eax
    call files_smb_select_host
    mov byte [gui_full_dirty], 1
    jmp .done
.lc_share:
    add eax, [smb_share_scroll]
    cmp eax, [smb_share_count]
    jae .done
    cmp eax, [smb_share_sel]
    je .dbl_open
    mov [smb_share_sel], eax
    call files_smb_select_share
    mov byte [gui_full_dirty], 1
    jmp .done
.dbl_open:
    call files_smb_activate_sel
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Copies selected LAN host IP[:port] into smb_host and clears smb_share
files_smb_select_host:
    pushad
    mov eax, [smb_host_sel]
    cmp eax, [smb_host_count]
    jae .done
    imul esi, eax, SMB_HOST_ENT_SZ
    add esi, SMB_HOST_TABLE
    push esi
    add esi, 36                         ; ip_str
    mov edi, smb_host
    call copy_z_adv
    pop esi
    movzx eax, word [esi + 54]          ; port
    cmp eax, 445
    je .term
    test eax, eax
    jz .term
    mov byte [edi], ':'
    inc edi
    call fmt_dec
    jmp .clr_sh
.term:
    mov byte [edi], 0
.clr_sh:
    mov byte [smb_share], 0
.done:
    popad
    ret

; Copies selected share name into smb_share
files_smb_select_share:
    pushad
    mov eax, [smb_share_sel]
    cmp eax, [smb_share_count]
    jae .done
    imul esi, eax, SMB_SHARE_ENT_SZ
    add esi, SMB_SHARE_TABLE
    mov edi, smb_share
    call copy_z_adv
    mov byte [edi], 0
.done:
    popad
    ret

; View-aware activate (Open button / Enter / double-click)
files_smb_activate_sel:
    pushad
    cmp byte [smb_ui_view], 1
    je .act_host
    cmp byte [smb_ui_view], 2
    je .act_share
    call files_smb_open_sel
    popad
    ret
.act_host:
    call files_smb_select_host
    call term_live_flush
    call smb_enum_shares
    jnc .done
    mov byte [smb_ui_view], 2
    jmp .done
.act_share:
    call files_smb_select_share
    call term_live_flush
    call smb_connect_share
    jnc .done
    mov byte [smb_ui_view], 0
.done:
    popad
    ret

; Opens selected SMB entry: dir -> cd+ls, audio -> Media 95, html -> Web, else Notepad
files_smb_open_sel:
    pushad
    mov eax, [smb_dir_sel]
    cmp eax, [smb_dir_count]
    jae .done
    imul esi, eax, SMB_DIR_ENT_SZ
    add esi, SMB_DIR_TABLE
    cmp byte [esi + 108], 1
    jne .is_file
    call smb_cd
    call smb_list_dir
    jmp .done
.is_file:
    push esi
    call smb_build_rel_path
    pop esi
    ; Check audio extension (.mp3/.wav/.qoa/.mod/.adp)
    call files_is_audio
    jc .open_audio
    call files_is_html
    jc .open_html
    ; Default: Notepad (max 64 KB)
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, NOTE_BUF_ADDR
    mov ecx, NOTE_MAX - 1
    call smb_read_file
    jnc .done
    mov byte [NOTE_BUF_ADDR + eax], 0
    mov [note_len], eax
    mov dword [note_cursor], 0
    mov edi, WIN_NOTEPAD
    call win_restore_and_focus
    jmp .done
.open_html:
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, HTML_BODY_BUF
    mov ecx, 262140
    call smb_read_file
    jnc .done
    mov byte [HTML_BODY_BUF + eax], 0
    mov edi, WIN_WEB
    call win_restore_and_focus
    jmp .done
.open_audio:
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, MEDIA_FILE_BUF
    mov ecx, MEDIA_FILE_MAX
    call smb_read_file
    jnc .done
    push eax
    mov esi, MEDIA_FILE_BUF
    pop ecx
    call audio_open_mem
    jnc .done
    call media_play_loaded
    mov edi, WIN_MEDIA
    call win_restore_and_focus
.done:
    popad
    ret

; Downloads selected SMB file -> local HackFS (max 64 KB)
files_smb_save_local:
    pushad
    mov eax, [smb_dir_sel]
    cmp eax, [smb_dir_count]
    jae .done
    imul esi, eax, SMB_DIR_ENT_SZ
    add esi, SMB_DIR_TABLE
    cmp byte [esi + 108], 1
    je .done
    push esi
    call smb_build_rel_path
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, MEDIA_FILE_BUF
    mov ecx, 65536
    call smb_read_file
    pop esi
    jnc .done
    mov edx, MEDIA_FILE_BUF
    mov ecx, eax
    mov bl, 1
    call fs_write_file
    mov dword [smb_status_ptr], str_smb_st_got
.done:
    popad
    ret

; Returns CF=1 if NUL-terminated filename ESI ends in .mp3/.wav/.qoa/.mod/.adp
files_is_audio:
    push eax
    push esi
    call str_len
    cmp eax, 4
    jb .no
    add esi, eax
    sub esi, 4
    mov eax, [esi]
    or eax, 0x20202000                  ; lowercase letters
    cmp eax, ".mp3"
    je .yes
    cmp eax, ".wav"
    je .yes
    cmp eax, ".qoa"
    je .yes
    cmp eax, ".mod"
    je .yes
    cmp eax, ".adp"
    je .yes
.no:
    pop esi
    pop eax
    clc
    ret
.yes:
    pop esi
    pop eax
    stc
    ret

; Draw SMB LAN Share panel (tail-jumped from draw_client_files -> ends popad; ret!)
draw_files_smb:
    ; Dynamic header label showing current view
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 6
    mov esi, str_smb_hdr_f
    cmp byte [smb_ui_view], 1
    jne .hdr_c2
    mov esi, str_smb_hdr_h
    jmp .hdr_d
.hdr_c2:
    cmp byte [smb_ui_view], 2
    jne .hdr_d
    mov esi, str_smb_hdr_s
.hdr_d:
    mov edi, [thm_accent]
    call gfx_draw_string_bold

    ; Row 1: Host + Share
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 31
    mov esi, str_smb_l_host
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    mov eax, 48
    mov ebx, 28
    mov ecx, 204
    mov esi, smb_host
    mov dl, 1
    call .smb_box

    mov eax, [cli_x]
    add eax, 258
    mov ebx, [cli_y]
    add ebx, 31
    mov esi, str_smb_l_sh
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    mov eax, 304
    mov ebx, 28
    mov ecx, 184
    mov esi, smb_share
    mov dl, 2
    call .smb_box

    ; Row 2: User + Pass
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 55
    mov esi, str_smb_l_usr
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    mov eax, 48
    mov ebx, 52
    mov ecx, 204
    mov esi, smb_user
    mov dl, 3
    call .smb_box

    mov eax, [cli_x]
    add eax, 258
    mov ebx, [cli_y]
    add ebx, 55
    mov esi, str_smb_l_pw
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    mov eax, 304
    mov ebx, 52
    mov ecx, 184
    mov esi, smb_mask
    cmp byte [smb_pass], 0
    jne .pw_m
    mov esi, smb_pass
.pw_m:
    mov dl, 4
    call .smb_box

    ; Buttons row (y=78..102)
    mov eax, 10
    mov ebx, 78
    mov ecx, 48
    mov esi, str_smb_b_scan
    call diag_draw_btn
    mov eax, 62
    mov ecx, 58
    mov esi, str_smb_b_sh
    call diag_draw_btn
    mov eax, 124
    mov ecx, 48
    mov esi, str_smb_b_conn
    call diag_draw_btn
    mov eax, 176
    mov ecx, 34
    mov esi, str_smb_b_up
    call diag_draw_btn
    mov eax, 214
    mov ecx, 52
    mov esi, str_smb_b_open
    call diag_draw_btn
    mov eax, 270
    mov ecx, 54
    mov esi, str_smb_b_get
    call diag_draw_btn
    mov eax, 328
    mov ecx, 50
    mov esi, str_smb_b_scfg
    call diag_draw_btn
    mov eax, 414
    mov ecx, 34
    mov esi, str_wb_up
    call diag_draw_btn
    mov eax, 452
    mov ecx, 34
    mov esi, str_wb_dn
    call diag_draw_btn

    ; List box (y=108..300)
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 108
    mov ecx, 478
    mov edx, 192
    mov esi, 0x0007121A
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline

    cmp byte [smb_ui_view], 1
    je .draw_hosts
    cmp byte [smb_ui_view], 2
    je .draw_shares

    ; --- View 0: Files ---
    cmp dword [smb_dir_count], 0
    jne .sd_start
    cmp byte [smb_connected], 1
    je .sd_st
    mov eax, [cli_x]
    add eax, 20
    mov ebx, [cli_y]
    add ebx, 130
    mov esi, str_smb_hint_f
    mov edi, 0x00FFB800
    call gfx_draw_string
    jmp .sd_st
.sd_start:
    xor ebp, ebp
.sd_l:
    cmp ebp, FILES_VISIBLE
    jae .sd_st
    mov eax, [smb_dir_scroll]
    add eax, ebp
    cmp eax, [smb_dir_count]
    jae .sd_st
    imul esi, eax, SMB_DIR_ENT_SZ
    add esi, SMB_DIR_TABLE
    mov ebx, ebp
    imul ebx, 19
    add ebx, [cli_y]
    add ebx, 110
    cmp eax, [smb_dir_sel]
    jne .sd_nh
    push eax
    push ebx
    push esi
    mov eax, [cli_x]
    add eax, 12
    mov ecx, 474
    mov edx, 18
    mov esi, 0x00003B5C
    call gfx_fill_rect
    pop esi
    pop ebx
    pop eax
.sd_nh:
    push esi
    mov eax, [cli_x]
    add eax, 16
    mov edi, 0x00E0F0FF
    cmp byte [esi + 108], 1
    jne .sd_f
    mov edi, 0x0000F0FF
.sd_f:
    mov ecx, 34
    call gfx_draw_string_trunc
    pop esi
    cmp byte [esi + 108], 1
    jne .sd_sz
    mov eax, [cli_x]
    add eax, 330
    mov esi, str_smb_dir_tag
    mov edi, 0x0000F0FF
    call gfx_draw_string
    jmp .sd_nx
.sd_sz:
    mov eax, [esi + 96]
    mov edi, num_buf
    call fmt_dec
    mov eax, [cli_x]
    add eax, 330
    mov esi, num_buf
    mov edi, 0x00A0C0D4
    call gfx_draw_string
.sd_nx:
    inc ebp
    jmp .sd_l

    ; --- View 1: Discovered LAN SMB Servers ---
.draw_hosts:
    cmp dword [smb_host_count], 0
    jne .dh_go
    mov eax, [cli_x]
    add eax, 20
    mov ebx, [cli_y]
    add ebx, 130
    mov esi, str_smb_no_h
    mov edi, 0x00FFB800
    call gfx_draw_string
    jmp .sd_st
.dh_go:
    xor ebp, ebp
.dh_l:
    cmp ebp, FILES_VISIBLE
    jae .sd_st
    mov eax, [smb_host_scroll]
    add eax, ebp
    cmp eax, [smb_host_count]
    jae .sd_st
    imul esi, eax, SMB_HOST_ENT_SZ
    add esi, SMB_HOST_TABLE
    mov ebx, ebp
    imul ebx, 19
    add ebx, [cli_y]
    add ebx, 110
    cmp eax, [smb_host_sel]
    jne .dh_nh
    push eax
    push ebx
    push esi
    mov eax, [cli_x]
    add eax, 12
    mov ecx, 474
    mov edx, 18
    mov esi, 0x00003B5C
    call gfx_fill_rect
    pop esi
    pop ebx
    pop eax
.dh_nh:
    push eax
    push esi
    ; ip_str (+ optional :port)
    lea esi, [esi + 36]
    mov edi, term_tmp_line
    call copy_z_adv
    pop esi
    push esi
    movzx eax, word [esi + 54]
    cmp eax, 445
    je .dh_ipd
    test eax, eax
    jz .dh_ipd
    mov byte [edi], ':'
    inc edi
    call fmt_dec
    jmp .dh_ipp
.dh_ipd:
    mov byte [edi], 0
.dh_ipp:
    mov eax, [cli_x]
    add eax, 16
    mov esi, term_tmp_line
    mov edi, 0x0000F0FF
    mov ecx, 20
    call gfx_draw_string_trunc
    pop esi
    push esi
    add esi, 4
    cmp byte [esi], 0
    jne .dh_nm
    mov esi, str_smb_srv_d
.dh_nm:
    mov eax, [cli_x]
    add eax, 176
    mov edi, 0x00E0F0FF
    mov ecx, 24
    call gfx_draw_string_trunc
    pop esi
    pop eax
    cmp eax, [smb_host_sel]
    jne .dh_nx
    mov eax, [cli_x]
    add eax, 392
    mov esi, str_smb_go_sh
    mov edi, 0x0050E890
    call gfx_draw_string
.dh_nx:
    inc ebp
    jmp .dh_l

    ; --- View 2: Enumerated Shares on Host ---
.draw_shares:
    cmp dword [smb_share_count], 0
    jne .ds_go
    mov eax, [cli_x]
    add eax, 20
    mov ebx, [cli_y]
    add ebx, 130
    mov esi, str_smb_no_s
    mov edi, 0x00FFB800
    call gfx_draw_string
    jmp .sd_st
.ds_go:
    xor ebp, ebp
.ds_l:
    cmp ebp, FILES_VISIBLE
    jae .sd_st
    mov eax, [smb_share_scroll]
    add eax, ebp
    cmp eax, [smb_share_count]
    jae .sd_st
    imul esi, eax, SMB_SHARE_ENT_SZ
    add esi, SMB_SHARE_TABLE
    mov ebx, ebp
    imul ebx, 19
    add ebx, [cli_y]
    add ebx, 110
    cmp eax, [smb_share_sel]
    jne .ds_nh
    push eax
    push ebx
    push esi
    mov eax, [cli_x]
    add eax, 12
    mov ecx, 474
    mov edx, 18
    mov esi, 0x00003B5C
    call gfx_fill_rect
    pop esi
    pop ebx
    pop eax
.ds_nh:
    push esi
    mov edi, 0x0050E890
    cmp dword [esi + 88], 0
    je .ds_nc
    mov edi, 0x008090A0
.ds_nc:
    mov eax, [cli_x]
    add eax, 16
    mov ecx, 20
    call gfx_draw_string_trunc
    pop esi
    push esi
    mov eax, [esi + 88]
    mov esi, str_smb_t_dsk
    mov edi, 0x0000F0FF
    test eax, eax
    jz .ds_tg
    test eax, 0x80000000
    jnz .ds_hid
    cmp eax, 1
    jne .ds_chk_ipc
    mov esi, str_smb_t_prn
    mov edi, 0x0090A0B0
    jmp .ds_tg
.ds_chk_ipc:
    mov esi, str_smb_t_ipc
    mov edi, 0x0090A0B0
    jmp .ds_tg
.ds_hid:
    mov esi, str_smb_t_hid
    mov edi, 0x00FFB800
    and eax, 0x7FFFFFFF
    cmp eax, 3
    jne .ds_tg
    mov esi, str_smb_t_ipc
    mov edi, 0x0090A0B0
.ds_tg:
    mov eax, [cli_x]
    add eax, 184
    call gfx_draw_string
    pop esi
    add esi, 48                         ; comment
    mov eax, [cli_x]
    add eax, 240
    mov edi, 0x00A0C0D4
    mov ecx, 29
    call gfx_draw_string_trunc
    inc ebp
    jmp .ds_l

.sd_st:
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, 22
    mov ecx, [cli_w]
    mov edx, 22
    mov esi, [thm_frame]
    call gfx_fill_rect
    mov edi, 2
    call gfx_bevel_95
    add eax, 8
    add ebx, 3
    mov esi, [smb_status_ptr]
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    popad
    ret

.smb_box:
    pushad
    add eax, [cli_x]
    add ebx, [cli_y]
    mov edi, COL_WHITE
    push esi
    mov esi, edi
    mov edx, 20
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    cmp byte [files_smb_focus], dl
    jne .sb_o
    mov esi, [thm_accent]
.sb_o:
    call gfx_rect_outline
    pop esi
    add eax, 4
    add ebx, 2
    mov edi, COL_BLACK
    mov ecx, 22
    call gfx_draw_string_trunc
    popad
    ret

; ----------------------------------------------------------------------------
; File Manager State & Strings
; ----------------------------------------------------------------------------
files_mode:         db 0                ; 0=Local HackFS, 1=SMB LAN
files_smb_focus:    db 0                ; 1=host,2=share,3=user,4=pass
smb_fl_tmp:         dd 0
smb_mask:           db "********", 0
str_fm_m_loc:       db "Local", 0
str_fm_m_smb:       db "SMB LAN", 0
str_smb_hdr_f:      db "SMB2 LAN [Files]", 0
str_smb_hdr_h:      db "SMB2 LAN [LAN Hosts]", 0
str_smb_hdr_s:      db "SMB2 LAN [Shares]", 0
str_smb_l_host:     db "Host", 0
str_smb_l_sh:       db "Share", 0
str_smb_l_usr:      db "User", 0
str_smb_l_pw:       db "Pass", 0
str_smb_b_scan:     db "Scan", 0
str_smb_b_sh:       db "Shares", 0
str_smb_b_conn:     db "Conn", 0
str_smb_b_up:       db "Up", 0
str_smb_b_open:     db "Open", 0
str_smb_b_get:      db "->FS", 0
str_smb_b_scfg:     db "Save", 0
str_smb_dir_tag:    db "[DIR]", 0
str_smb_t_dsk:      db "[DISK]", 0
str_smb_t_ipc:      db "[IPC]", 0
str_smb_t_prn:      db "[PRN]", 0
str_smb_t_hid:      db "[HID]", 0
str_smb_srv_d:      db "[SMB2 Server]", 0
str_smb_go_sh:      db "[->Shares]", 0
str_smb_hint_f:     db "Click [Scan] for LAN or [Shares] for Host.", 0
str_smb_no_h:       db "No SMB servers found. Check Wi-Fi or Host.", 0
str_smb_no_s:       db "No shares returned (check User/Pass).", 0
str_smb_st_sav:     db "Saved SMB config to HackFS smb.cfg!", 0
str_smb_st_got:     db "Downloaded file to local HackFS!", 0
files_sel_idx:      dd 0
files_scroll:       dd 0
files_in_focus:     db 0
files_fmt_arm:      db 0
files_inst_arm:     db 0
files_in_len:       dd 0
files_in_buf:       times 36 db 0
files_status_ptr:   dd str_fm_ready

str_fm_ata:         db "ATA:", 0
str_fm_fs_m:        db "HackFS: MOUNTED", 0
str_fm_fs_u:        db "HackFS: UNFORMATTED", 0
str_fm_fs_n:        db "HackFS: NO HDD", 0
str_fm_mb_sep:      db " MB | ", 0
str_fm_files_s:     db " files", 0

str_fm_b_open:      db "Open", 0
str_fm_b_new:       db "New", 0
str_fm_b_del:       db "Del", 0
str_fm_b_save:      db "SaveAll", 0
str_fm_b_ref:       db "Refresh", 0
str_fm_b_fmt:       db "Format", 0
str_fm_b_conf:      db "CONFIRM?", 0
str_fm_b_inst:      db "InstHDD", 0
str_fm_b_icnf:      db "CONF HDD?", 0
str_fm_new_hint:    db "+Enter", 0
str_fm_inst_arm:    db "WARN: Click [CONF HDD?] to erase/install HDD0!", 0

str_ft_sys:         db "SYS", 0
str_ft_htm:         db "HTM", 0
str_ft_txt:         db "TXT", 0
str_ft_bmp:         db "BMP", 0
str_ext_htm:        db ".htm", 0
str_ext_html:       db ".html", 0
str_ext_bmp:        db ".bmp", 0

str_fm_unfmt_msg:   db "Click [Format] twice to initialize HackFS v1.", 0
str_fm_ready:       db "Ready. Select a file and click [Open].", 0
str_fm_saved:       db "Saved wifi.cfg, wacom.cal, calendar.dat, notes.txt", 0
str_fm_ref:         db "Refreshed HackFS directory.", 0
str_fm_arm:         db "WARNING: Click [CONFIRM?] to format HackFS!", 0
str_fm_fmted:       db "HackFS formatted! Seeded welcome.txt & index.htm", 0
str_fm_fmterr:      db "ERR: Format failed (no ATA drive?).", 0
str_fm_created:     db "Created file on HackFS.", 0
str_fm_del:         db "Deleted file from HackFS.", 0
str_fm_nomnt:       db "ERR: HackFS not mounted (click Format).", 0
str_fm_type:        db "Type a filename above first.", 0
str_fm_opened_w:    db "Opened HTML file in Cyber Browser.", 0
str_fm_opened_n:    db "Opened file in Notepad.", 0
str_fm_opened_p:    db "Opened BMP image in Paintbrush.", 0
str_fm_local_st:    db "HACKFS LOCAL", 0
str_fm_err:         db "ERR: File operation failed.", 0
