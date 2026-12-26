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
; File Manager State & Strings
; ----------------------------------------------------------------------------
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
