; ============================================================================
; HackOS 95 - Modern File Explorer with Integrated Samba/SMB2 Sidebar (v0.18)
; ============================================================================
; External ABI preserved:
;   files_init, files_handle_key, files_handle_click, files_handle_wheel,
;   files_clear_input, draw_client_files (no pushad, exits popad; ret!),
;   files_mode, files_get_nth_entry, files_classify_ext, files_open_web_html
; ============================================================================

FM_SIDEBAR_W    equ 158
FM_SB_W         equ 15
FM_ADDR_H       equ 30
FM_RIBBON_H     equ 28
FM_HDR_H        equ 22
FM_ROW_H        equ 22
FM_TILE_W       equ 156
FM_TILE_H       equ 44
FM_TILE_GAP     equ 4
FM_STATUS_H     equ 22
FM_HIST_MAX     equ 16

; Focus targets (files_focus):
;   0=none, 1=smb_host, 2=smb_share, 3=smb_user, 4=smb_pass,
;   5=address bar, 6=search filter, 7=new file name

; ----------------------------------------------------------------------------
; files_init
; ----------------------------------------------------------------------------
files_init:
    pushad
    mov byte [files_mode], 0
    mov byte [files_focus], 0
    mov byte [files_smb_drawer], 0
    mov byte [files_new_bar], 0
    mov byte [files_view_grid], 0
    mov byte [files_cat_filter], 0
    mov byte [files_sort_col], 0
    mov byte [files_sort_desc], 0
    mov byte [files_fmt_arm], 0
    mov byte [files_inst_arm], 0
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    mov dword [files_in_len], 0
    mov byte [files_in_buf], 0
    mov dword [fm_addr_len], 0
    mov byte [fm_addr_buf], 0
    mov dword [fm_search_len], 0
    mov byte [fm_search_buf], 0
    mov dword [fm_disp_cnt], 0
    mov dword [fm_hist_cnt], 0
    mov dword [fm_hist_idx], -1
    mov dword [files_status_ptr], str_fm_ready
    call fm_hist_push
    popad
    ret

; ----------------------------------------------------------------------------
; Layout Geometry Helpers
; ----------------------------------------------------------------------------
; EAX = content_top (below Address Bar + Ribbon + optional Drawer/New bar)
fm_content_top:
    mov eax, FM_ADDR_H + FM_RIBBON_H    ; 58
    cmp byte [files_mode], 1
    jne .loc
    cmp byte [files_smb_drawer], 1
    jne .done
    add eax, 56                         ; 114
    ret
.loc:
    cmp byte [files_new_bar], 1
    jne .done
    add eax, 28                         ; 86
.done:
    ret

; EAX = main pane X (client-relative)
fm_pane_x:
    mov eax, FM_SIDEBAR_W + 1
    ret

; EAX = main pane width (excludes sidebar & scrollbar)
fm_pane_w:
    mov eax, [cli_w]
    sub eax, FM_SIDEBAR_W + 1 + FM_SB_W + 1
    cmp eax, 160
    jge .ok
    mov eax, 160
.ok:
    ret

; EAX = visible row count in Details view (or tile rows in Grid view)
fm_vis_rows:
    push edx
    push ecx
    call fm_content_top
    mov edx, [cli_h]
    sub edx, FM_STATUS_H
    sub edx, eax
    cmp byte [files_view_grid], 1
    je .grid
    sub edx, FM_HDR_H
    cmp edx, FM_ROW_H
    jge .d_ok
    mov edx, FM_ROW_H
.d_ok:
    mov eax, edx
    xor edx, edx
    mov ecx, FM_ROW_H
    div ecx
    pop ecx
    pop edx
    ret
.grid:
    sub edx, 6
    cmp edx, FM_TILE_H + FM_TILE_GAP
    jge .g_ok
    mov edx, FM_TILE_H + FM_TILE_GAP
.g_ok:
    mov eax, edx
    xor edx, edx
    mov ecx, FM_TILE_H + FM_TILE_GAP
    div ecx
    pop ecx
    pop edx
    ret

; EAX = tile columns in Grid view
fm_tile_cols:
    push edx
    push ecx
    call fm_pane_w
    sub eax, 8
    cmp eax, FM_TILE_W
    jge .div
    mov eax, 1
    pop ecx
    pop edx
    ret
.div:
    xor edx, edx
    mov ecx, FM_TILE_W + FM_TILE_GAP
    div ecx
    test eax, eax
    jnz .ok
    mov eax, 1
.ok:
    pop ecx
    pop edx
    ret

; Current active list scroll ptr -> ESI, sel ptr -> EDI, count -> EBX
fm_get_list_ptrs:
    cmp byte [files_mode], 1
    je .smb
    mov esi, files_scroll
    mov edi, files_sel_idx
    mov ebx, [fm_disp_cnt]
    ret
.smb:
    cmp byte [smb_ui_view], 1
    je .h
    cmp byte [smb_ui_view], 2
    je .s
    mov esi, smb_dir_scroll
    mov edi, smb_dir_sel
    mov ebx, [fm_disp_cnt]
    ret
.h:
    mov esi, smb_host_scroll
    mov edi, smb_host_sel
    mov ebx, [fm_disp_cnt]
    ret
.s:
    mov esi, smb_share_scroll
    mov edi, smb_share_sel
    mov ebx, [fm_disp_cnt]
    ret

; ----------------------------------------------------------------------------
; Navigation History Stack (16 entries: mode, smb_ui_view)
; ----------------------------------------------------------------------------
fm_hist_push:
    pushad
    mov eax, [fm_hist_idx]
    ; Skip consecutive identical (mode, view)
    test eax, eax
    js .do_push
    mov dl, [files_mode]
    cmp dl, [fm_hist_mode + eax]
    jne .do_push
    mov dl, [smb_ui_view]
    cmp dl, [fm_hist_view + eax]
    je .done
.do_push:
    inc eax
    cmp eax, FM_HIST_MAX
    jb .ok
    mov ecx, FM_HIST_MAX - 1
    xor ebx, ebx
.sh:
    mov dl, [fm_hist_mode + ebx + 1]
    mov [fm_hist_mode + ebx], dl
    mov dl, [fm_hist_view + ebx + 1]
    mov [fm_hist_view + ebx], dl
    inc ebx
    dec ecx
    jnz .sh
    mov eax, FM_HIST_MAX - 1
.ok:
    mov [fm_hist_idx], eax
    mov dl, [files_mode]
    mov [fm_hist_mode + eax], dl
    mov dl, [smb_ui_view]
    mov [fm_hist_view + eax], dl
    inc eax
    mov [fm_hist_cnt], eax
.done:
    popad
    ret

fm_hist_back:
    pushad
    cmp dword [fm_hist_idx], 0
    jle .done
    dec dword [fm_hist_idx]
    mov eax, [fm_hist_idx]
    mov dl, [fm_hist_mode + eax]
    mov [files_mode], dl
    mov dl, [fm_hist_view + eax]
    mov [smb_ui_view], dl
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

fm_hist_fwd:
    pushad
    mov eax, [fm_hist_idx]
    inc eax
    cmp eax, [fm_hist_cnt]
    jae .done
    mov [fm_hist_idx], eax
    mov dl, [fm_hist_mode + eax]
    mov [files_mode], dl
    mov dl, [fm_hist_view + eax]
    mov [smb_ui_view], dl
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Filtering & Sorting Index Builder (populates fm_disp_idx[0..fm_disp_cnt-1])
; ----------------------------------------------------------------------------
; Returns CF=1 if NUL-term ESI contains case-insensitive substring EDI
fm_str_contains_ci:
    push eax
    push ebx
    push ecx
    push esi
    push edi
    cmp byte [edi], 0
    je .yes
.outer:
    cmp byte [esi], 0
    je .no
    push esi
    push edi
.inner:
    mov bh, [edi]
    test bh, bh
    jz .m_yes
    mov bl, [esi]
    test bl, bl
    jz .m_no
    cmp bl, 'A'
    jb .b1
    cmp bl, 'Z'
    ja .b1
    add bl, 32
.b1:
    cmp bh, 'A'
    jb .b2
    cmp bh, 'Z'
    ja .b2
    add bh, 32
.b2:
    cmp bl, bh
    jne .m_no
    inc esi
    inc edi
    jmp .inner
.m_yes:
    pop edi
    pop esi
    jmp .yes
.m_no:
    pop edi
    pop esi
    inc esi
    jmp .outer
.yes:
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

; Build filtered + sorted list of visible indices into fm_disp_idx (max 64)
fm_rebuild_list:
    pushad
    mov dword [fm_disp_cnt], 0
    cmp byte [files_mode], 1
    je .smb_build

    ; --- Local HackFS ---
    cmp byte [fs_mounted], 1
    jne .done
    xor ecx, ecx                        ; ordinal 0..fs_file_count-1
.loc_l:
    cmp ecx, [fs_file_count]
    jae .sort_loc
    cmp dword [fm_disp_cnt], 64
    jae .sort_loc
    mov eax, ecx
    call files_get_nth_entry
    jnc .loc_nx
    ; Category filter check
    mov al, [files_cat_filter]
    test al, al
    jz .loc_srch
    push eax
    mov esi, edi
    call files_classify_ext
    mov dl, al
    pop eax
    cmp al, 1                           ; Docs & Code (type 0)
    jne .cf2
    cmp dl, 0
    jne .loc_nx
    jmp .loc_srch
.cf2:
    cmp al, 2                           ; Media A/V (type 1 or 5)
    jne .cf3
    cmp dl, 1
    je .loc_srch
    cmp dl, 5
    jne .loc_nx
    jmp .loc_srch
.cf3:
    ; Web & Images (type 2, 3, 4)
    cmp dl, 2
    je .loc_srch
    cmp dl, 3
    je .loc_srch
    cmp dl, 4
    jne .loc_nx
.loc_srch:
    mov esi, edi
    mov edi, fm_search_buf
    call fm_str_contains_ci
    jnc .loc_nx
    mov eax, [fm_disp_cnt]
    mov [fm_disp_idx + eax*4], ecx
    inc dword [fm_disp_cnt]
.loc_nx:
    inc ecx
    jmp .loc_l

.sort_loc:
    ; Simple bubble sort on fm_disp_idx when sort_col != 0 or sort_desc != 0
    mov ebp, [fm_disp_cnt]
    cmp ebp, 2
    jb .done
    dec ebp                             ; outer limit
.sl_o:
    xor ebx, ebx
    xor edx, edx                        ; swapped flag
.sl_i:
    cmp ebx, ebp
    jae .sl_chk
    push ebx
    push edx
    mov eax, [fm_disp_idx + ebx*4]
    call files_get_nth_entry
    mov esi, edi
    mov eax, [fm_disp_idx + ebx*4 + 4]
    call files_get_nth_entry
    call fm_cmp_loc_entries             ; CF=1 if swap needed
    pop edx
    pop ebx
    jnc .sl_ns
    mov eax, [fm_disp_idx + ebx*4]
    mov ecx, [fm_disp_idx + ebx*4 + 4]
    mov [fm_disp_idx + ebx*4], ecx
    mov [fm_disp_idx + ebx*4 + 4], eax
    mov edx, 1
.sl_ns:
    inc ebx
    jmp .sl_i
.sl_chk:
    test edx, edx
    jz .done
    dec ebp
    jnz .sl_o
    jmp .done

    ; --- SMB LAN ---
.smb_build:
    cmp byte [smb_ui_view], 1
    je .sb_hosts
    cmp byte [smb_ui_view], 2
    je .sb_shares
    xor ecx, ecx
.sbf_l:
    cmp ecx, [smb_dir_count]
    jae .sort_smb
    cmp dword [fm_disp_cnt], 64
    jae .sort_smb
    imul esi, ecx, SMB_DIR_ENT_SZ
    add esi, SMB_DIR_TABLE
    mov edi, fm_search_buf
    call fm_str_contains_ci
    jnc .sbf_nx
    mov eax, [fm_disp_cnt]
    mov [fm_disp_idx + eax*4], ecx
    inc dword [fm_disp_cnt]
.sbf_nx:
    inc ecx
    jmp .sbf_l
.sort_smb:
    ; Keep dirs above files when sorting by Name/Size
    mov ebp, [fm_disp_cnt]
    cmp ebp, 2
    jb .done
    dec ebp
.ss_o:
    xor ebx, ebx
    xor edx, edx
.ss_i:
    cmp ebx, ebp
    jae .ss_chk
    push ebx
    push edx
    mov eax, [fm_disp_idx + ebx*4]
    imul esi, eax, SMB_DIR_ENT_SZ
    add esi, SMB_DIR_TABLE
    mov eax, [fm_disp_idx + ebx*4 + 4]
    imul edi, eax, SMB_DIR_ENT_SZ
    add edi, SMB_DIR_TABLE
    call fm_cmp_smb_entries             ; CF=1 if swap
    pop edx
    pop ebx
    jnc .ss_ns
    mov eax, [fm_disp_idx + ebx*4]
    mov ecx, [fm_disp_idx + ebx*4 + 4]
    mov [fm_disp_idx + ebx*4], ecx
    mov [fm_disp_idx + ebx*4 + 4], eax
    mov edx, 1
.ss_ns:
    inc ebx
    jmp .ss_i
.ss_chk:
    test edx, edx
    jz .done
    dec ebp
    jnz .ss_o
    jmp .done

.sb_hosts:
    xor ecx, ecx
.sbh_l:
    cmp ecx, [smb_host_count]
    jae .done
    cmp dword [fm_disp_cnt], 64
    jae .done
    imul esi, ecx, SMB_HOST_ENT_SZ
    add esi, SMB_HOST_TABLE + 36
    mov edi, fm_search_buf
    call fm_str_contains_ci
    jc .sbh_add
    imul esi, ecx, SMB_HOST_ENT_SZ
    add esi, SMB_HOST_TABLE + 4
    call fm_str_contains_ci
    jnc .sbh_nx
.sbh_add:
    mov eax, [fm_disp_cnt]
    mov [fm_disp_idx + eax*4], ecx
    inc dword [fm_disp_cnt]
.sbh_nx:
    inc ecx
    jmp .sbh_l

.sb_shares:
    xor ecx, ecx
.sbs_l:
    cmp ecx, [smb_share_count]
    jae .done
    cmp dword [fm_disp_cnt], 64
    jae .done
    imul esi, ecx, SMB_SHARE_ENT_SZ
    add esi, SMB_SHARE_TABLE
    mov edi, fm_search_buf
    call fm_str_contains_ci
    jnc .sbs_nx
    mov eax, [fm_disp_cnt]
    mov [fm_disp_idx + eax*4], ecx
    inc dword [fm_disp_cnt]
.sbs_nx:
    inc ecx
    jmp .sbs_l
.done:
    popad
    ret

; Compare two HackFS entries ESI, EDI -> CF=1 if should swap
fm_cmp_loc_entries:
    push eax
    push ebx
    push esi
    push edi
    mov al, [files_sort_col]
    cmp al, 2                           ; Size
    je .sz
    cmp al, 1                           ; Type
    je .tp
    call fm_strcmp_ci                   ; EAX <0,0,>0
    jmp .eval
.sz:
    mov eax, [esi + FSE_SIZE]
    sub eax, [edi + FSE_SIZE]
    jmp .eval
.tp:
    call files_classify_ext
    mov bl, al
    push esi
    mov esi, edi
    call files_classify_ext
    pop esi
    movzx eax, bl
    movzx ebx, al
    sub eax, ebx
.eval:
    cmp byte [files_sort_desc], 1
    jne .asc
    neg eax
.asc:
    test eax, eax
    jg .swap
    pop edi
    pop esi
    pop ebx
    pop eax
    clc
    ret
.swap:
    pop edi
    pop esi
    pop ebx
    pop eax
    stc
    ret

; Compare two SMB dir entries ESI, EDI (dirs always first!) -> CF=1 if should swap
fm_cmp_smb_entries:
    push eax
    push ebx
    push esi
    push edi
    mov al, [esi + 108]
    mov bl, [edi + 108]
    cmp al, bl
    je .same_kind
    cmp al, 1
    je .no_swap
    jmp .swap
.same_kind:
    mov al, [files_sort_col]
    cmp al, 2                           ; Size
    je .sz
    call fm_strcmp_ci
    jmp .eval
.sz:
    mov eax, [esi + 96]
    sub eax, [edi + 96]
.eval:
    cmp byte [files_sort_desc], 1
    jne .asc
    neg eax
.asc:
    test eax, eax
    jg .swap
.no_swap:
    pop edi
    pop esi
    pop ebx
    pop eax
    clc
    ret
.swap:
    pop edi
    pop esi
    pop ebx
    pop eax
    stc
    ret

; ASCII CI compare ESI vs EDI -> EAX signed (<0, 0, >0)
fm_strcmp_ci:
    push ebx
    push esi
    push edi
.l:
    mov al, [esi]
    mov bl, [edi]
    cmp al, 'A'
    jb .a1
    cmp al, 'Z'
    ja .a1
    add al, 32
.a1:
    cmp bl, 'A'
    jb .b1
    cmp bl, 'Z'
    ja .b1
    add bl, 32
.b1:
    cmp al, bl
    jne .diff
    test al, al
    jz .eq
    inc esi
    inc edi
    jmp .l
.diff:
    movzx eax, al
    movzx ebx, bl
    sub eax, ebx
    pop edi
    pop esi
    pop ebx
    ret
.eq:
    xor eax, eax
    pop edi
    pop esi
    pop ebx
    ret

; Format byte count EAX as human-readable "123 B", "45 KB", "12 MB" into EDI
fmt_human_size:
    pushad
    cmp eax, 1024
    jae .kb
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov word [edi], ' B'
    mov byte [edi + 2], 0
    popad
    ret
.kb:
    cmp eax, 1048576
    jae .mb
    shr eax, 10
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov dword [edi], " KB"
    popad
    ret
.mb:
    shr eax, 20
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov dword [edi], " MB"
    popad
    ret

; Build display string for Address Bar into term_tmp_line
fm_build_addr_display:
    pushad
    mov edi, term_tmp_line
    cmp byte [files_mode], 1
    je .smb
    cmp byte [fs_mounted], 1
    jne .loc_c
    movzx eax, byte [fs_mounted_drive]
    cmp eax, ATA_MAX_DRIVES
    jae .loc_c
    imul esi, eax, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    jne .loc_c
    mov word [edi], 'us'
    mov al, [esi + AD_ROLE]
    add al, '0'
    mov [edi + 2], al
    mov word [edi + 3], ':\'
    mov byte [edi + 5], 0
    popad
    ret
.loc_c:
    mov esi, str_fe_bc_c
    call copy_z_adv
    mov byte [edi], 0
    popad
    ret
.smb:
    cmp byte [smb_ui_view], 1
    je .net_root
    mov esi, str_fe_bc_unc
    call copy_z_adv
    mov esi, smb_host
    call copy_z_adv
    cmp byte [smb_ui_view], 2
    je .done
    cmp byte [smb_share], 0
    je .done
    mov byte [edi], '\'
    inc edi
    mov esi, smb_share
    call copy_z_adv
    cmp byte [smb_cwd], 0
    je .done
    mov byte [edi], '\'
    inc edi
    mov esi, smb_cwd
    call copy_z_adv
.done:
    mov byte [edi], 0
    popad
    ret
.net_root:
    mov esi, str_fe_bc_net
    call copy_z_adv
    mov byte [edi], 0
    popad
    ret

; Parse Address Bar input (C:, \\host, \\host\share) and navigate!
fm_exec_address_bar:
    pushad
    mov esi, fm_addr_buf
    ; Skip leading spaces
.sk:
    cmp byte [esi], ' '
    jne .ck
    inc esi
    jmp .sk
.ck:
    cmp byte [esi], 0
    je .done
    ; Check "C:" / "c:" / "local" / "hackfs"
    mov al, [esi]
    cmp al, 'C'
    je .is_c
    cmp al, 'c'
    je .is_c
    ; Check "\\" UNC path
    cmp word [esi], '\\'
    je .is_unc
    ; Treat bare IP/hostname as SMB host
    jmp .parse_host_only
.is_c:
    cmp byte [esi + 1], ':'
    jne .parse_host_only
    mov byte [files_mode], 0
    mov byte [files_smb_drawer], 0
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    call fm_hist_push
    jmp .done
.is_unc:
    add esi, 2
.parse_host_only:
    mov edi, smb_host
    mov ecx, 62
.ph:
    lodsb
    test al, al
    jz .ph_d
    cmp al, '\'
    je .ph_sh
    cmp al, '/'
    je .ph_sh
    test ecx, ecx
    jz .ph
    mov [edi], al
    inc edi
    dec ecx
    jmp .ph
.ph_d:
    mov byte [edi], 0
    mov byte [smb_share], 0
    mov byte [files_mode], 1
    call term_live_flush
    call smb_enum_shares
    jnc .done
    mov byte [smb_ui_view], 2
    mov byte [files_smb_drawer], 0
    call fm_hist_push
    jmp .done
.ph_sh:
    mov byte [edi], 0
    mov edi, smb_share
    mov ecx, 46
.ps:
    lodsb
    test al, al
    jz .ps_d
    cmp al, '\'
    je .ps_d
    cmp al, '/'
    je .ps_d
    test ecx, ecx
    jz .ps
    mov [edi], al
    inc edi
    dec ecx
    jmp .ps
.ps_d:
    mov byte [edi], 0
    mov byte [files_mode], 1
    call term_live_flush
    cmp byte [smb_share], 0
    jne .ps_conn
    call smb_enum_shares
    jnc .done
    mov byte [smb_ui_view], 2
    mov byte [files_smb_drawer], 0
    call fm_hist_push
    jmp .done
.ps_conn:
    call smb_connect_share
    jnc .done
    mov byte [smb_ui_view], 0
    mov byte [files_smb_drawer], 0
    call fm_hist_push
.done:
    mov byte [files_focus], 0
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; Keyboard Handler
; ----------------------------------------------------------------------------
files_smb_get_field:
    cmp byte [files_focus], 1
    jne .f2
    mov edi, smb_host
    mov ebx, 62
    ret
.f2: cmp byte [files_focus], 2
    jne .f3
    mov edi, smb_share
    mov ebx, 46
    ret
.f3: cmp byte [files_focus], 3
    jne .f4
    mov edi, smb_user
    mov ebx, 46
    ret
.f4:
    mov edi, smb_pass
    mov ebx, 46
    ret

files_handle_key:
    pushad
    movzx edx, byte [files_focus]
    test edx, edx
    jz .nav_key

    ; Esc unfocuses / closes drawer
    cmp al, 27
    jne .chk_tab
    mov byte [files_focus], 0
    mov byte [files_new_bar], 0
    mov byte [files_smb_drawer], 0
    mov byte [gui_full_dirty], 1
    popad
    ret

.chk_tab:
    cmp al, 9                           ; Tab cycles drawer fields 1..4
    jne .chk_ent
    cmp dl, 1
    jb .done
    cmp dl, 4
    ja .done
    inc byte [files_focus]
    cmp byte [files_focus], 4
    jbe .tb_ok
    mov byte [files_focus], 1
.tb_ok:
    mov byte [gui_full_dirty], 1
    popad
    ret

.chk_ent:
    cmp al, 10
    jne .edit_char
    cmp dl, 5
    jne .e_new
    call fm_exec_address_bar
    popad
    ret
.e_new:
    cmp dl, 7
    jne .e_smb
    call files_create_new
    mov byte [files_new_bar], 0
    mov byte [files_focus], 0
    popad
    ret
.e_smb:
    cmp dl, 6
    je .e_unfoc
    mov byte [files_focus], 0
    call term_live_flush
    cmp byte [smb_share], 0
    jne .es_conn
    call smb_enum_shares
    jnc .e_unfoc
    mov byte [smb_ui_view], 2
    mov byte [files_smb_drawer], 0
    call fm_hist_push
    jmp .e_unfoc
.es_conn:
    call smb_connect_share
    jnc .e_unfoc
    mov byte [smb_ui_view], 0
    mov byte [files_smb_drawer], 0
    call fm_hist_push
.e_unfoc:
    mov byte [files_focus], 0
    mov byte [gui_full_dirty], 1
    popad
    ret

.edit_char:
    cmp dl, 5
    jne .ec_s
    mov edi, fm_addr_buf
    mov ebx, fm_addr_len
    xor edx, edx
    mov ecx, 250
    xor esi, esi
    call ui_line_key
    popad
    ret
.ec_s:
    cmp dl, 6
    jne .ec_n
    mov edi, fm_search_buf
    mov ebx, fm_search_len
    xor edx, edx
    mov ecx, 46
    xor esi, esi
    call ui_line_key
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    mov dword [smb_dir_sel], 0
    mov dword [smb_dir_scroll], 0
    popad
    ret
.ec_n:
    cmp dl, 7
    jne .ec_smb
    mov edi, files_in_buf
    mov ebx, files_in_len
    xor edx, edx
    mov ecx, 30
    xor esi, esi
    call ui_line_key
    popad
    ret
.ec_smb:
    call files_smb_get_field
    mov ecx, ebx
    xor ebx, ebx
    xor edx, edx
    xor esi, esi
    call ui_line_key
    popad
    ret

.nav_key:
    cmp al, 0x83                        ; Up
    je .k_up
    cmp al, 0x84                        ; Down
    je .k_dn
    cmp al, 10                          ; Enter
    je .k_open
    cmp al, 8                           ; Backspace -> Up dir
    je .k_parent
    cmp al, 'w'                         ; W -> Open With...
    je .k_with
    cmp al, 'W'
    je .k_with
    jmp .done
.k_with:
    cmp byte [files_mode], 0
    jne .done
    call fm_open_with_selected
    jmp .done

.k_up:
    call fm_get_list_ptrs               ; ESI=scroll, EDI=sel
    cmp dword [edi], 0
    je .done
    dec dword [edi]
    mov eax, [edi]
    cmp eax, [esi]
    jae .ku_ok
    mov [esi], eax
.ku_ok:
    mov byte [gui_full_dirty], 1
    jmp .done

.k_dn:
    call fm_get_list_ptrs               ; ESI=scroll, EDI=sel, EBX=cnt
    mov eax, [edi]
    inc eax
    cmp eax, ebx
    jae .done
    mov [edi], eax
    push eax
    call fm_vis_rows
    mov ecx, eax
    pop eax
    cmp byte [files_view_grid], 1
    jne .kd_chk
    push eax
    call fm_tile_cols
    imul ecx, eax
    pop eax
.kd_chk:
    mov edx, [esi]
    add edx, ecx
    cmp eax, edx
    jb .kd_ok
    inc dword [esi]
.kd_ok:
    mov byte [gui_full_dirty], 1
    jmp .done

.k_open:
    call fm_activate_current
    mov byte [gui_full_dirty], 1
    jmp .done

.k_parent:
    call fm_go_up
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

files_clear_input:
    movzx edx, byte [files_focus]
    cmp dl, 5
    jne .ci6
    mov byte [fm_addr_buf], 0
    mov dword [fm_addr_len], 0
    ret
.ci6:
    cmp dl, 6
    jne .ci7
    mov byte [fm_search_buf], 0
    mov dword [fm_search_len], 0
    ret
.ci7:
    cmp dl, 7
    jne .cis
    mov byte [files_in_buf], 0
    mov dword [files_in_len], 0
    ret
.cis:
    cmp dl, 1
    jb .done
    cmp dl, 4
    ja .done
    call files_smb_get_field
    mov byte [edi], 0
.done:
    ret

; Wheel scrolling (EAX=delta)
files_handle_wheel:
    pushad
    mov ebp, eax
    call fm_rebuild_list
    call fm_vis_rows
    mov ecx, eax
    cmp byte [files_view_grid], 1
    jne .w_go
    call fm_tile_cols
    imul ecx, eax
.w_go:
    call fm_get_list_ptrs               ; ESI=scroll, EBX=count
    mov eax, [esi]
    add eax, ebp
    cmp eax, 0
    jge .lo
    xor eax, eax
.lo:
    sub ebx, ecx
    jns .mx
    xor ebx, ebx
.mx:
    cmp eax, ebx
    jle .st
    mov eax, ebx
.st:
    mov [esi], eax
    mov byte [gui_full_dirty], 1
    popad
    ret

; Go Up one level
fm_go_up:
    pushad
    cmp byte [files_mode], 1
    jne .done
    cmp byte [smb_ui_view], 0
    jne .chk_s
    cmp byte [smb_cwd], 0
    je .to_sh
    call smb_cd_up
    call smb_list_dir
    mov dword [smb_dir_sel], 0
    mov dword [smb_dir_scroll], 0
    jmp .done
.to_sh:
    cmp dword [smb_share_count], 0
    je .to_h
    mov byte [smb_ui_view], 2
    call fm_hist_push
    jmp .done
.chk_s:
    cmp byte [smb_ui_view], 2
    jne .done
.to_h:
    mov byte [smb_ui_view], 1
    call fm_hist_push
.done:
    popad
    ret

; Activate currently selected item (mapped through fm_disp_idx!)
fm_activate_current:
    pushad
    call fm_rebuild_list
    cmp byte [files_mode], 1
    je .smb
    mov eax, [files_sel_idx]
    cmp eax, [fm_disp_cnt]
    jae .done
    mov eax, [fm_disp_idx + eax*4]
    call files_open_ordinal
    popad
    ret
.smb:
    cmp byte [smb_ui_view], 1
    je .act_host
    cmp byte [smb_ui_view], 2
    je .act_share
    mov eax, [smb_dir_sel]
    cmp eax, [fm_disp_cnt]
    jae .done
    mov eax, [fm_disp_idx + eax*4]
    mov [smb_dir_sel], eax
    call files_smb_open_sel
    popad
    ret
.act_host:
    mov eax, [smb_host_sel]
    cmp eax, [fm_disp_cnt]
    jae .done
    mov eax, [fm_disp_idx + eax*4]
    mov [smb_host_sel], eax
    call files_smb_select_host
    call term_live_flush
    call smb_enum_shares
    jnc .done
    mov byte [smb_ui_view], 2
    mov byte [files_smb_drawer], 0
    call fm_hist_push
    jmp .done
.act_share:
    mov eax, [smb_share_sel]
    cmp eax, [fm_disp_cnt]
    jae .done
    mov eax, [fm_disp_idx + eax*4]
    mov [smb_share_sel], eax
    call files_smb_select_share
    call term_live_flush
    call smb_connect_share
    jnc .done
    mov byte [smb_ui_view], 0
    mov byte [files_smb_drawer], 0
    call fm_hist_push
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Mouse Click Handler (EAX=cx, EBX=cy)
; ----------------------------------------------------------------------------
files_handle_click:
    pushad
    call fm_rebuild_list

    ; --- Row 1: Navigation, Address Bar & Search Box (y=0..30) ---
    cmp ebx, FM_ADDR_H
    jge .chk_ribbon
    cmp eax, 30
    jge .r1_fwd
    call fm_hist_back
    jmp .done
.r1_fwd:
    cmp eax, 56
    jge .r1_up
    call fm_hist_fwd
    jmp .done
.r1_up:
    cmp eax, 82
    jge .r1_ref
    call fm_go_up
    mov byte [gui_full_dirty], 1
    jmp .done
.r1_ref:
    cmp eax, 108
    jge .r1_addr
    cmp byte [files_mode], 1
    je .ref_smb
    call fs_init
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    mov dword [files_status_ptr], str_fm_ref
    jmp .r1_ok
.ref_smb:
    cmp byte [smb_ui_view], 0
    jne .r1_ok
    call term_live_flush
    call smb_list_dir
.r1_ok:
    mov byte [gui_full_dirty], 1
    jmp .done
.r1_addr:
    mov ecx, [cli_w]
    sub ecx, 160
    cmp eax, ecx
    jge .r1_srch
    cmp eax, 114
    jl .done
    call fm_build_addr_display
    mov esi, term_tmp_line
    mov edi, fm_addr_buf
    mov ecx, 248
    call sys_copy_bounded
    mov esi, fm_addr_buf
    call str_len
    mov [fm_addr_len], eax
    mov byte [files_focus], 5
    mov byte [gui_full_dirty], 1
    jmp .done
.r1_srch:
    mov byte [files_focus], 6
    mov byte [gui_full_dirty], 1
    jmp .done

    ; --- Row 2: Context Command Ribbon (y=30..58) ---
.chk_ribbon:
    cmp ebx, FM_ADDR_H + FM_RIBBON_H
    jge .chk_drawer
    mov byte [files_focus], 0
    ; Right-aligned [List|Grid] toggle: x = cli_w - 96 .. cli_w - 8
    mov ecx, [cli_w]
    sub ecx, 96
    cmp eax, ecx
    jl .rib_left
    add ecx, 44
    cmp eax, ecx
    jge .rib_grid
    mov byte [files_view_grid], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.rib_grid:
    mov byte [files_view_grid], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.rib_left:
    cmp byte [files_mode], 1
    je .rib_smb
    ; Local Ribbon: [+New] 8..60, [Open] 64..114, [Del] 118..158,
    ;               [SaveAll] 162..230, [Format] 234..316, [InstHDD] 320..412
    cmp eax, 8
    jl .done
    cmp eax, 60
    jge .rl_open
    xor byte [files_new_bar], 1
    cmp byte [files_new_bar], 1
    jne .rl_nf
    mov byte [files_focus], 7
.rl_nf:
    mov byte [gui_full_dirty], 1
    jmp .done
.rl_open:
    cmp eax, 114
    jge .rl_del
    mov byte [files_fmt_arm], 0
    call fm_activate_current
    mov byte [gui_full_dirty], 1
    jmp .done
.rl_del:
    cmp eax, 158
    jge .rl_save
    mov byte [files_fmt_arm], 0
    mov eax, [files_sel_idx]
    cmp eax, [fm_disp_cnt]
    jae .done
    mov eax, [fm_disp_idx + eax*4]
    mov [files_sel_idx], eax
    call files_delete_selected
    mov dword [files_sel_idx], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.rl_save:
    cmp eax, 230
    jge .rl_fmt
    mov byte [files_fmt_arm], 0
    cmp byte [fs_mounted], 1
    jne .rl_nm
    call fs_save_all_state
    mov dword [files_status_ptr], str_fm_saved
    mov byte [gui_full_dirty], 1
    jmp .done
.rl_nm:
    mov dword [files_status_ptr], str_fm_nomnt
    mov byte [gui_full_dirty], 1
    jmp .done
.rl_fmt:
    cmp eax, 316
    jge .rl_inst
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
.rl_inst:
    cmp eax, 412
    jge .rl_with
    cmp byte [files_inst_arm], 1
    je .do_inst
    mov byte [files_inst_arm], 1
    mov dword [files_status_ptr], str_fm_inst_arm
    mov byte [gui_full_dirty], 1
    jmp .done
.rl_with:
    cmp eax, 464
    jg .done
    call fm_open_with_selected
    jmp .done
.do_inst:
    mov byte [files_inst_arm], 0
    xor eax, eax
    call hdd_install_to_drive
    mov eax, [hi_status_ptr]
    mov [files_status_ptr], eax
    mov byte [gui_full_dirty], 1
    jmp .done

.rib_smb:
    ; SMB Ribbon: [Scan LAN] 8..84, [Connect...] 88..178, [Shares] 182..242,
    ;             [Open] 246..298, [->HackFS] 302..382
    cmp eax, 8
    jl .done
    cmp eax, 84
    jge .rs_conn
    call term_live_flush
    xor eax, eax
    call smb_scan_lan
    mov byte [smb_ui_view], 1
    call fm_hist_push
    mov byte [gui_full_dirty], 1
    jmp .done
.rs_conn:
    cmp eax, 178
    jge .rs_sh
    xor byte [files_smb_drawer], 1
    cmp byte [files_smb_drawer], 1
    jne .rs_cd
    mov byte [files_focus], 1
.rs_cd:
    mov byte [gui_full_dirty], 1
    jmp .done
.rs_sh:
    cmp eax, 242
    jge .rs_open
    call term_live_flush
    call smb_enum_shares
    jnc .rs_shd
    mov byte [smb_ui_view], 2
    mov byte [files_smb_drawer], 0
    call fm_hist_push
.rs_shd:
    mov byte [gui_full_dirty], 1
    jmp .done
.rs_open:
    cmp eax, 298
    jge .rs_get
    call fm_activate_current
    mov byte [gui_full_dirty], 1
    jmp .done
.rs_get:
    cmp eax, 382
    jg .done
    cmp byte [smb_ui_view], 0
    jne .done
    mov eax, [smb_dir_sel]
    cmp eax, [fm_disp_cnt]
    jae .done
    mov eax, [fm_disp_idx + eax*4]
    mov [smb_dir_sel], eax
    call files_smb_save_local
    mov byte [gui_full_dirty], 1
    jmp .done

    ; --- Optional Collapsible Drawer / Inline New File Bar ---
.chk_drawer:
    mov edx, eax                        ; save client-relative mouse X
    call fm_content_top
    cmp ebx, eax
    mov eax, edx                        ; restore mouse X without affecting flags
    jge .chk_body
    cmp byte [files_mode], 1
    je .drw_smb_click
    ; Inline New File bar (y=58..86): input x=62..cli_w-132, [Create] cli_w-126..cli_w-56, [X] cli_w-50..cli_w-12
    mov ecx, [cli_w]
    sub ecx, 132
    cmp eax, ecx
    jge .nb_cr
    cmp eax, 62
    jl .done
    mov byte [files_focus], 7
    mov byte [gui_full_dirty], 1
    jmp .done
.nb_cr:
    add ecx, 76
    cmp eax, ecx
    jge .nb_cls
    call files_create_new
    mov byte [files_new_bar], 0
    mov byte [files_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.nb_cls:
    mov byte [files_new_bar], 0
    mov byte [files_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.drw_smb_click:
    ; SMB drawer (y=58..114):
    ;   Row1 y=62..82: Host (52..half-4), Share (half+48..cli_w-102), [Connect] (cli_w-96..cli_w-12)
    ;   Row2 y=86..106: User (52..half-4), Pass (half+48..cli_w-102), [Save] (cli_w-96..cli_w-38), [X] (cli_w-34..cli_w-12)
    mov ecx, [cli_w]
    sub ecx, 102
    mov ebp, ecx
    shr ebp, 1
    cmp ebx, 85
    jge .drw_r2
    cmp eax, ecx
    jge .drw_conn_btn
    cmp eax, 52
    jl .done
    cmp eax, ebp
    jge .drw_sh
    mov byte [files_focus], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.drw_sh:
    mov byte [files_focus], 2
    mov byte [gui_full_dirty], 1
    jmp .done
.drw_conn_btn:
    mov byte [files_focus], 0
    call term_live_flush
    cmp byte [smb_share], 0
    jne .dc_go
    call smb_enum_shares
    jnc .dc_d
    mov byte [smb_ui_view], 2
    mov byte [files_smb_drawer], 0
    call fm_hist_push
    jmp .dc_d
.dc_go:
    call smb_connect_share
    jnc .dc_d
    mov byte [smb_ui_view], 0
    mov byte [files_smb_drawer], 0
    call fm_hist_push
.dc_d:
    mov byte [gui_full_dirty], 1
    jmp .done
.drw_r2:
    mov ecx, [cli_w]
    sub ecx, 102
    cmp eax, ecx
    jge .drw_sav_btn
    cmp eax, 52
    jl .done
    cmp eax, ebp
    jge .drw_pw
    mov byte [files_focus], 3
    mov byte [gui_full_dirty], 1
    jmp .done
.drw_pw:
    mov byte [files_focus], 4
    mov byte [gui_full_dirty], 1
    jmp .done
.drw_sav_btn:
    mov ecx, [cli_w]
    sub ecx, 36
    cmp eax, ecx
    jge .drw_x
    call fs_save_smb
    mov dword [smb_status_ptr], str_smb_st_sav
    mov byte [gui_full_dirty], 1
    jmp .done
.drw_x:
    mov byte [files_smb_drawer], 0
    mov byte [files_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done

    ; --- Main Split Body (below content_top, above status bar) ---
.chk_body:
    mov ecx, [cli_h]
    sub ecx, FM_STATUS_H
    cmp ebx, ecx
    jge .done
    mov byte [files_focus], 0

    push eax
    call fm_content_top
    sub ebx, eax                        ; ebx = rel_y inside body
    pop eax                             ; restore client-relative mouse X

    ; Left Navigation Sidebar?
    cmp eax, FM_SIDEBAR_W
    jge .chk_scrollbar
    call fm_sidebar_click
    jmp .done

.chk_scrollbar:
    mov ecx, [cli_w]
    sub ecx, FM_SB_W
    cmp eax, ecx
    jl .chk_main_pane
    ; Click scrollbar track: top half scrolls up, bottom half scrolls down
    mov edx, [cli_h]
    sub edx, FM_STATUS_H
    call fm_content_top
    sub edx, eax
    shr edx, 1
    cmp ebx, edx
    jl .sb_up
    mov eax, 3
    call files_handle_wheel
    jmp .done
.sb_up:
    mov eax, -3
    call files_handle_wheel
    jmp .done

.chk_main_pane:
    sub eax, FM_SIDEBAR_W + 1           ; eax = pane_x
    cmp byte [files_view_grid], 1
    je .click_grid

    ; Details view: column headers at rel_y in [0..FM_HDR_H)
    cmp ebx, FM_HDR_H
    jge .click_rows
    call fm_pane_w
    mov ecx, eax                        ; pane_w
    mov eax, [mouse_x]
    sub eax, [cli_x]
    sub eax, FM_SIDEBAR_W + 1
    sub ecx, 180
    cmp eax, ecx
    jge .hdr_sz
    sub ecx, 72
    cmp eax, ecx
    jge .hdr_tp
    mov dl, 0                           ; Name
    jmp .toggle_sort
.hdr_tp:
    mov dl, 1                           ; Type
    jmp .toggle_sort
.hdr_sz:
    mov dl, 2                           ; Size
.toggle_sort:
    cmp [files_sort_col], dl
    jne .ts_new
    xor byte [files_sort_desc], 1
    jmp .ts_d
.ts_new:
    mov [files_sort_col], dl
    mov byte [files_sort_desc], 0
.ts_d:
    mov byte [gui_full_dirty], 1
    jmp .done

.click_rows:
    sub ebx, FM_HDR_H
    mov eax, ebx
    xor edx, edx
    mov ecx, FM_ROW_H
    div ecx
    call fm_get_list_ptrs               ; ESI=scroll, EDI=sel, EBX=cnt
    add eax, [esi]
    cmp eax, ebx
    jae .done
    mov [edi], eax
    push ebx
    push ecx
    push esi
    mov ebx, [mouse_x]
    mov ecx, [mouse_y]
    mov esi, files_dbl_state
    call ui_is_dblclick
    pop esi
    pop ecx
    pop ebx
    jnc .row_sel
    call fm_activate_current
.row_sel:
    mov byte [gui_full_dirty], 1
    jmp .done

.click_grid:
    ; Grid tile hit test
    sub ebx, 4
    jl .done
    push eax
    call fm_tile_cols
    mov ebp, eax                        ; cols
    pop eax
    sub eax, 4
    jl .done
    xor edx, edx
    mov ecx, FM_TILE_W + FM_TILE_GAP
    div ecx                             ; col
    cmp eax, ebp
    jae .done
    push eax                            ; save col
    mov eax, ebx
    xor edx, edx
    mov ecx, FM_TILE_H + FM_TILE_GAP
    div ecx                             ; row
    imul eax, ebp
    pop ecx
    add eax, ecx                        ; tile idx on screen
    call fm_get_list_ptrs
    add eax, [esi]
    cmp eax, ebx
    jae .done
    mov [edi], eax
    push ebx
    push ecx
    push esi
    mov ebx, [mouse_x]
    mov ecx, [mouse_y]
    mov esi, files_dbl_state
    call ui_is_dblclick
    pop esi
    pop ecx
    pop ebx
    jnc .row_sel
    call fm_activate_current
    jmp .row_sel

.done:
    popad
    ret

; Left Navigation Sidebar Click (EBX = rel_y below content_top)
fm_sidebar_click:
    pushad
    ; THIS PC items:
    ;   Header: 4..20
    ;   HackFS (C:): 22..42
    ;   All Files: 44..62
    ;   Docs & Code: 64..82
    ;   Media (A/V): 84..102
    ;   Web & Images: 104..122
    cmp ebx, 22
    jl .done
    cmp ebx, 42
    jge .c_f0
    cmp byte [fs_mounted_drive], 0
    je .c_hd0_ok
    xor eax, eax
    call disk_mgr_mount_drive
.c_hd0_ok:
    mov byte [files_mode], 0
    mov byte [files_cat_filter], 0
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    call fm_hist_push
    mov byte [gui_full_dirty], 1
    jmp .done
.c_f0:
    cmp ebx, 62
    jge .c_f1
    mov byte [files_mode], 0
    mov byte [files_cat_filter], 0
    jmp .cat_done
.c_f1:
    cmp ebx, 82
    jge .c_f2
    mov byte [files_mode], 0
    mov byte [files_cat_filter], 1
    jmp .cat_done
.c_f2:
    cmp ebx, 102
    jge .c_f3
    mov byte [files_mode], 0
    mov byte [files_cat_filter], 2
    jmp .cat_done
.c_f3:
    cmp ebx, 122
    jge .c_usb
    mov byte [files_mode], 0
    mov byte [files_cat_filter], 3
.cat_done:
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.c_usb:
    ; USB DRIVES section: header 126..142, drives 144..204 (up to 3 x 20px), Rescan 204..222
    cmp ebx, 144
    jl .done
    cmp ebx, 204
    jge .c_usb_rescan
    sub ebx, 144
    mov eax, ebx
    xor edx, edx
    mov ecx, 20
    div ecx                             ; eax = usb ordinal (0..2)
    mov edx, eax
    xor ecx, ecx
    xor edi, edi
.fu_l:
    movzx eax, byte [ata_drive_count]
    cmp ecx, eax
    jae .done
    imul esi, ecx, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    jne .fu_nx
    cmp edi, edx
    je .fu_hit
    inc edi
.fu_nx:
    inc ecx
    jmp .fu_l
.fu_hit:
    mov eax, ecx
    call disk_mgr_mount_drive
    mov byte [files_mode], 0
    mov byte [files_cat_filter], 0
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    mov dword [files_status_ptr], str_fm_usb_mnt
    call fm_hist_push
    mov byte [gui_full_dirty], 1
    jmp .done
.c_usb_rescan:
    cmp ebx, 222
    jge .c_net
    call usb_rescan_all
    call disk_mgr_scan_all
    mov dword [files_status_ptr], str_fm_usb_rsc
    mov byte [gui_full_dirty], 1
    jmp .done

.c_net:
    ; NETWORK (SMB) items shifted down by 96px (starts at rel_y = 244):
    ;   244..264: Discover LAN
    ;   266..286: Saved server (if smb_host != 0)
    ;   288..328: Discovered hosts (up to 2 x 20px)
    ;   330..410: Disk shares tree (up to 4 x 20px)
    ;   412..436: + Add / Creds...
    sub ebx, 96
    cmp ebx, 148
    jl .done
    cmp ebx, 168
    jge .c_saved
    mov byte [files_mode], 1
    mov byte [smb_ui_view], 1
    call term_live_flush
    xor eax, eax
    call smb_scan_lan
    call fm_hist_push
    mov byte [gui_full_dirty], 1
    jmp .done
.c_saved:
    cmp ebx, 190
    jge .c_hosts
    cmp byte [smb_host], 0
    je .open_drw
    mov byte [files_mode], 1
    call term_live_flush
    cmp byte [smb_share], 0
    jne .cs_conn
    call smb_enum_shares
    jnc .done
    mov byte [smb_ui_view], 2
    call fm_hist_push
    jmp .done
.cs_conn:
    call smb_connect_share
    jnc .done
    mov byte [smb_ui_view], 0
    call fm_hist_push
    mov byte [gui_full_dirty], 1
    jmp .done
.c_hosts:
    cmp ebx, 232
    jge .c_shares
    sub ebx, 192
    mov eax, ebx
    xor edx, edx
    mov ecx, 20
    div ecx
    cmp eax, [smb_host_count]
    jae .done
    mov [smb_host_sel], eax
    call files_smb_select_host
    mov byte [files_mode], 1
    call term_live_flush
    call smb_enum_shares
    jnc .done
    mov byte [smb_ui_view], 2
    call fm_hist_push
    mov byte [gui_full_dirty], 1
    jmp .done
.c_shares:
    cmp ebx, 314
    jge .open_drw
    sub ebx, 234
    mov eax, ebx
    xor edx, edx
    mov ecx, 20
    div ecx
    cmp eax, [smb_share_count]
    jae .done
    mov [smb_share_sel], eax
    call files_smb_select_share
    mov byte [files_mode], 1
    call term_live_flush
    call smb_connect_share
    jnc .done
    mov byte [smb_ui_view], 0
    call fm_hist_push
    mov byte [gui_full_dirty], 1
    jmp .done
.open_drw:
    mov byte [files_mode], 1
    xor byte [files_smb_drawer], 1
    cmp byte [files_smb_drawer], 1
    jne .od_ok
    mov byte [files_focus], 1
.od_ok:
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; File Operations (HackFS & SMB2)
; ----------------------------------------------------------------------------
files_get_nth_entry:
    push ecx
    push edx
    cmp byte [fs_mounted], 1
    jne .nf
    mov edx, eax
    xor ecx, ecx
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
    mov dword [files_status_ptr], str_fm_created
    mov byte [gui_full_dirty], 1
    popad
    ret
.nomnt:
    mov dword [files_status_ptr], str_fm_nomnt
    popad
    ret
.noname:
    mov byte [files_focus], 7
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
    mov dword [files_status_ptr], str_fm_del
    popad
    ret
.err:
    mov dword [files_status_ptr], str_fm_err
    popad
    ret

; files_classify_ext: ESI = filename -> AL = type code
;   0=Text, 1=Audio, 2=HTML, 3=BMP, 4=WebImg(GIF/PNG/JPG/JPEG), 5=Video, 6=Bin
files_classify_ext:
    push ebx
    push ecx
    push esi
    push edi
    mov edi, esi
    xor ebx, ebx
.fd:
    lodsb
    test al, al
    jz .got
    cmp al, '.'
    jne .fd
    mov ebx, esi
    jmp .fd
.got:
    test ebx, ebx
    jz .ret_txt
    mov esi, ebx
    mov edi, files_ext_tmp
    mov ecx, 5
.lc:
    lodsb
    test al, al
    jz .lcd
    cmp al, 'A'
    jb .st
    cmp al, 'Z'
    ja .st
    add al, 32
.st:
    mov [edi], al
    inc edi
    dec ecx
    jnz .lc
.lcd:
    mov byte [edi], 0
    mov esi, files_ext_tmp
    mov edi, files_ext_tbl
.tl:
    mov bl, [edi]
    cmp bl, 0xFF
    je .ret_txt
    inc edi
    call str_icmp_exact
    jc .match
.sk:
    cmp byte [edi], 0
    je .sk_d
    inc edi
    jmp .sk
.sk_d:
    inc edi
    jmp .tl
.match:
    mov al, bl
    pop edi
    pop esi
    pop ecx
    pop ebx
    ret
.ret_txt:
    xor al, al
    pop edi
    pop esi
    pop ecx
    pop ebx
    ret

files_ext_tmp: times 8 db 0
files_ext_tbl:
    db 1, "mp3", 0, 1, "wav", 0, 1, "qoa", 0, 1, "mod", 0, 1, "adp", 0
    db 1, "aif", 0, 1, "aiff", 0, 1, "flac", 0, 1, "ogg", 0, 1, "opus", 0
    db 1, "m4a", 0, 1, "m4b", 0, 1, "aac", 0, 1, "wma", 0, 1, "mp2", 0
    db 2, "htm", 0, 2, "html", 0
    db 3, "bmp", 0
    db 4, "gif", 0, 4, "png", 0, 4, "jpg", 0, 4, "jpeg", 0
    db 5, "mp4", 0, 5, "mkv", 0, 5, "avi", 0, 5, "mov", 0, 5, "m4v", 0
    db 5, "webm", 0, 5, "mpg", 0, 5, "mpeg", 0, 5, "h264", 0, 5, "264", 0
    db 5, "flv", 0, 5, "ts", 0, 5, "wmv", 0
    db 6, "zip", 0, 6, "iso", 0, 6, "bin", 0, 6, "exe", 0, 6, "pdf", 0
    db 6, "tar", 0, 6, "gz", 0, 6, "7z", 0, 6, "rar", 0, 6, "img", 0
    db 10, "hpk", 0
    db 11, "gb", 0, 11, "gbc", 0
    db 0xFF

files_open_web_html:
    pushad
    mov byte [HTML_BODY_BUF + eax], 0
    mov dword [html_body_ptr], HTML_BODY_BUF
    mov [html_body_len], eax
    mov edi, web_url_buf
    call copy_z_adv
    mov byte [edi], 0
    sub edi, web_url_buf
    mov [web_url_len], edi
    mov esi, str_fm_local_st
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    mov byte [web_edit_mode], 0
    mov dword [web_scroll_y], 0
    call web_extract_title
    call web_js_on_page_loaded
    mov edi, WIN_WEB
    call win_restore_and_focus
    popad
    ret

files_open_web_image:
    pushad
    push esi
    push eax
    call img_cache_clear
    mov esi, str_fm_localimg_u
    call img_cache_alloc
    pop ecx
    jnc .fail_pop
    mov esi, IMG_BODY_BUF
    call img_decode_into_slot
    jnc .fail_pop
    pop esi
    mov edi, HTML_BODY_BUF
    push esi
    mov esi, str_fm_img_h1
    call copy_z_adv
    pop esi
    push esi
    call copy_z_adv
    mov esi, str_fm_img_h2
    call copy_z_adv
    pop esi
    push esi
    call copy_z_adv
    mov esi, str_fm_img_h3
    call copy_z_adv
    mov byte [edi], 0
    sub edi, HTML_BODY_BUF
    mov eax, edi
    pop esi
    mov byte [web_img_enabled], 1
    call files_open_web_html
    popad
    stc
    ret
.fail_pop:
    pop esi
    popad
    clc
    ret

files_open_ordinal:
    pushad
    call files_get_nth_entry
    jnc fow_open_err
    mov esi, edi
    ; Local FAT32 directory? Navigate into it via fs_cd!
    cmp byte [edi + FSE_FLAGS], FSE_FLAG_DIR
    jne .not_fat_dir
    call fs_cd
    mov dword [files_sel_idx], 0
    mov dword [files_scroll], 0
    mov byte [gui_full_dirty], 1
    popad
    ret
.not_fat_dir:
    ; Check user-configured default program (assoc.cfg) first!
    push esi
    call assoc_extract_ext
    mov esi, ow_ext
    call assoc_lookup
    pop esi
    jnc .builtin_route
    call files_open_with_handler
    popad
    ret
.builtin_route:
    call files_classify_ext
    cmp al, 1
    je fow_open_audio
    cmp al, 2
    je fow_open_html
    cmp al, 3
    je fow_open_bmp
    cmp al, 4
    je fow_open_webimg
    cmp al, 5
    je fow_open_vid
    cmp al, 6
    je fow_open_bin
    cmp al, 10
    je fow_open_hpk
    cmp al, 11
    je .open_gb
    jmp fow_open_note
.open_gb:
    mov edi, str_pkg_pgb
    call files_open_with_handler
    popad
    ret
fow_open_hpk:
    call pkg_install_and_launch_fs
    jnc .open_hpk_err
    mov dword [files_status_ptr], str_fm_opened_pkg
    popad
    ret
.open_hpk_err:
    mov eax, [pkg_err_ptr]
    mov [files_status_ptr], eax
    popad
    ret
fow_open_audio:
    push esi
    mov edi, MEDIA_FILE_BUF
    mov ecx, MEDIA_FILE_MAX
    call fs_read_large
    pop edx
    jnc fow_open_err
    mov esi, MEDIA_FILE_BUF
    mov ecx, eax
    call media_open_and_play_mem
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    jnc .open_audio_err
    mov dword [files_status_ptr], str_fm_opened_a
    popad
    ret
.open_audio_err:
    mov eax, [audio_err_ptr]
    mov [files_status_ptr], eax
    popad
    ret
fow_open_html:
    push esi
    mov edi, HTML_BODY_BUF
    mov ecx, 260000
    call fs_read_large
    pop esi
    jnc fow_open_err
    call files_open_web_html
    mov dword [files_status_ptr], str_fm_opened_w
    popad
    ret
fow_open_bmp:
    call paint_load_named
    mov edi, WIN_PAINT
    call win_restore_and_focus
    mov dword [files_status_ptr], str_fm_opened_p
    popad
    ret
fow_open_webimg:
    push esi
    mov edi, IMG_BODY_BUF
    mov ecx, 260000
    call fs_read_large
    pop esi
    jnc fow_open_err
    call files_open_web_image
    jnc fow_open_err
    mov dword [files_status_ptr], str_fm_opened_i
    popad
    ret
fow_open_vid:
    push esi
    mov edi, MEDIA_FILE_BUF
    mov ecx, MEDIA_FILE_MAX
    call fs_read_large
    pop edx
    jnc fow_open_err
    mov esi, MEDIA_FILE_BUF
    mov ecx, eax
    call media_open_and_play_video
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    jnc .open_vid_err
    mov dword [files_status_ptr], str_md_st_vid
    popad
    ret
.open_vid_err:
    mov eax, [h264_err_ptr]
    mov [files_status_ptr], eax
    popad
    ret
fow_open_bin:
    mov dword [files_status_ptr], str_smb_st_bin
    popad
    ret
fow_open_note:
    call note_open_file
    jnc fow_open_err
    mov edi, WIN_NOTEPAD
    call win_restore_and_focus
    mov dword [files_status_ptr], str_fm_opened_n
    popad
    ret
.err:
fow_open_err:
    mov dword [files_status_ptr], str_fm_err
    popad
    ret

files_smb_select_host:
    pushad
    mov eax, [smb_host_sel]
    cmp eax, [smb_host_count]
    jae .done
    imul esi, eax, SMB_HOST_ENT_SZ
    add esi, SMB_HOST_TABLE
    push esi
    add esi, 36
    mov edi, smb_host
    call copy_z_adv
    pop esi
    movzx eax, word [esi + 54]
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

files_smb_open_sel:
    pushad
    mov eax, [smb_dir_sel]
    cmp eax, [smb_dir_count]
    jae .done
    imul esi, eax, SMB_DIR_ENT_SZ
    add esi, SMB_DIR_TABLE
    cmp byte [esi + 108], 1
    jne .is_file
    call smb_cd_and_list
    mov dword [smb_dir_sel], 0
    mov dword [smb_dir_scroll], 0
    jmp .done
.is_file:
    mov [smb_open_name], esi
    call smb_build_rel_path
    mov esi, [smb_open_name]
    call files_classify_ext
    cmp al, 1
    je .open_audio
    cmp al, 2
    je .open_html
    cmp al, 3
    je .open_bmp
    cmp al, 4
    je .open_webimg
    cmp al, 5
    je .open_vid
    cmp al, 6
    je .open_bin
    cmp al, 11
    je .open_gb_smb
    mov dword [smb_status_ptr], str_smb_st_ld
    call term_live_flush
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, NOTE_BUF_ADDR
    mov ecx, NOTE_MAX - 1
    call smb_read_file
    jnc .rd_err
    mov byte [NOTE_BUF_ADDR + eax], 0
    mov [note_len], eax
    mov dword [note_cursor], 0
    mov dword [note_scroll_line], 0
    mov dword [note_scroll_col], 0
    mov dword [note_sel_anchor], NOTE_NO_ANCHOR
    mov byte [note_dirty], 0
    mov esi, [smb_open_name]
    mov edi, note_filename
    call copy_z_adv
    mov byte [edi], 0
    sub edi, note_filename
    mov [note_fn_len], edi
    call note_update_title
    mov dword [smb_status_ptr], str_smb_st_txt
    mov edi, WIN_NOTEPAD
    call win_restore_and_focus
    jmp .done
.open_html:
    mov dword [smb_status_ptr], str_smb_st_ld
    call term_live_flush
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, HTML_BODY_BUF
    mov ecx, 260000
    call smb_read_file
    jnc .rd_err
    mov esi, [smb_open_name]
    call files_open_web_html
    mov dword [smb_status_ptr], str_smb_st_web
    jmp .done
.open_bmp:
    mov dword [smb_status_ptr], str_smb_st_ld
    call term_live_flush
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, PAINT_BMP_BUF
    mov ecx, 131072
    call smb_read_file
    jnc .rd_err
    mov esi, [smb_open_name]
    call paint_load_bmp_mem
    mov dword [smb_status_ptr], str_smb_st_bmp
    mov edi, WIN_PAINT
    call win_restore_and_focus
    jmp .done
.open_webimg:
    mov dword [smb_status_ptr], str_smb_st_ld
    call term_live_flush
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, IMG_BODY_BUF
    mov ecx, 260000
    call smb_read_file
    jnc .rd_err
    mov esi, [smb_open_name]
    call files_open_web_image
    jnc .rd_err
    mov dword [smb_status_ptr], str_smb_st_web
    jmp .done
.open_audio:
    mov dword [smb_status_ptr], str_smb_st_ld
    call term_live_flush
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, MEDIA_FILE_BUF
    mov ecx, 4096
    call smb_read_file
    jnc .rd_err
    mov [smb_aud_len], eax
    cmp dword [audio_forced_codec], 0
    jne .aud_full_chk
    mov esi, MEDIA_FILE_BUF
    mov ecx, eax
    call audio_probe_mem
    jc .aud_full_chk
    mov bl, 1
    call hkav_open_smb_file
    jnc .aud_unsup_err
    mov dword [smb_status_ptr], str_hkav_st_live
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    jmp .done
.aud_unsup_err:
    call smb_ensure_connected
    call ac97_stop_stream
    mov byte [media_state], MEDIA_STOPPED
    mov dword [audio_codec], CODEC_NONE
    mov eax, [audio_err_ptr]
    mov [media_status_ptr], eax
    mov [smb_status_ptr], eax
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    jmp .done
.aud_full_chk:
    cmp dword [smb_cur_eof_hi], 0
    jne .aud_try_live
    cmp dword [smb_cur_eof_lo], MEDIA_FILE_MAX
    jbe .aud_chk_4k
.aud_try_live:
    mov bl, 1
    call hkav_open_smb_file
    jnc .aud_live_fb
    mov dword [smb_status_ptr], str_hkav_st_live
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    jmp .done
.aud_live_fb:
    call smb_ensure_connected
.aud_chk_4k:
    cmp dword [smb_cur_eof_lo], 4096
    jbe .aud_play_go
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, MEDIA_FILE_BUF
    mov ecx, MEDIA_FILE_MAX
    call smb_read_file
    jnc .rd_err
    mov [smb_aud_len], eax
.aud_play_go:
    mov esi, MEDIA_FILE_BUF
    mov ecx, [smb_aud_len]
    mov edx, [smb_open_name]
    call media_open_and_play_mem
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    jnc .aud_err
    mov dword [smb_status_ptr], str_smb_st_aud
    jmp .done
.aud_err:
    mov eax, [audio_err_ptr]
    mov [smb_status_ptr], eax
    jmp .done
.open_vid:
    mov dword [smb_status_ptr], str_smb_st_ld
    call term_live_flush
    mov bl, 0
    call hkav_open_smb_file
    jnc .vid_direct_fb
    mov dword [smb_status_ptr], str_hkav_st_live
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    jmp .done
.vid_direct_fb:
    call smb_ensure_connected
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, MEDIA_FILE_BUF
    mov ecx, 4096
    call smb_read_file
    jnc .rd_err
    mov [smb_aud_len], eax
    mov esi, MEDIA_FILE_BUF
    mov ecx, eax
    call h264_probe_mem
    jnc .vid_unsup
    cmp dword [smb_cur_eof_lo], 4096
    jbe .vid_play
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, MEDIA_FILE_BUF
    mov ecx, MEDIA_FILE_MAX
    call smb_read_file
    jnc .rd_err
    mov [smb_aud_len], eax
.vid_play:
    mov esi, MEDIA_FILE_BUF
    mov ecx, [smb_aud_len]
    mov edx, [smb_open_name]
    call media_open_and_play_video
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    jnc .vid_err
    mov dword [smb_status_ptr], str_md_st_vid
    jmp .done
.vid_err:
    mov eax, [h264_err_ptr]
    mov [smb_status_ptr], eax
    jmp .done
.vid_unsup:
    mov dword [smb_status_ptr], str_smb_st_vid
    jmp .done
.open_bin:
    mov dword [smb_status_ptr], str_smb_st_bin
    jmp .done
.open_gb_smb:
    mov dword [smb_status_ptr], str_fm_gb_smb
    jmp .done
.rd_err:
    mov dword [smb_status_ptr], str_smb_st_rerr
.done:
    popad
    ret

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
    mov ecx, MEDIA_FILE_MAX
    call smb_read_file
    pop esi
    jnc .err
    call fm_trunc_keep_ext
    mov edx, MEDIA_FILE_BUF
    mov ecx, eax
    mov bl, 1
    call fs_write_large
    jnc .err
    mov dword [smb_status_ptr], str_smb_st_got
    popad
    ret
.err:
    mov dword [smb_status_ptr], str_fm_err
.done:
    popad
    ret

; fm_trunc_keep_ext: truncates ESI to <=31 chars preserving file extension (.gb, .gbc, etc.)
; Output: ESI = assoc_ho_name (NUL-terminated, <=31 bytes)
fm_trunc_keep_ext:
    push eax
    push ebx
    push ecx
    push edx
    push edi
    push esi
    call str_len                        ; eax = total len
    cmp eax, 31
    jbe .copy_all
    ; Find last '.' in [esi .. esi+eax-1]
    mov ecx, eax                        ; total len
    lea edx, [esi + ecx - 1]            ; end ptr
    mov ebx, edx
.find_dot:
    cmp ebx, esi
    jb .copy_all
    cmp byte [ebx], '.'
    je .got_dot
    dec ebx
    jmp .find_dot
.got_dot:
    lea edx, [esi + ecx]                ; one past end
    sub edx, ebx                        ; ext_len (including '.')
    cmp edx, 2
    jb .copy_all
    cmp edx, 8
    ja .copy_all
    ; Copy base up to (31 - ext_len) bytes
    mov ecx, 31
    sub ecx, edx
    mov edi, assoc_ho_name
.cp_base:
    test ecx, ecx
    jz .trim_base
    lodsb
    mov [edi], al
    inc edi
    dec ecx
    jmp .cp_base
.trim_base:
    cmp edi, assoc_ho_name
    jbe .cp_ext
    cmp byte [edi - 1], ' '
    je .tb_dec
    cmp byte [edi - 1], '.'
    jne .cp_ext
.tb_dec:
    dec edi
    jmp .trim_base
.cp_ext:
    mov esi, ebx
.ce_l:
    lodsb
    mov [edi], al
    inc edi
    test al, al
    jnz .ce_l
    jmp .done_ext
.copy_all:
    mov esi, [esp]
    mov edi, assoc_ho_name
    mov ecx, 31
    call sys_copy_bounded
.done_ext:
    add esp, 4                          ; discard saved original esi
    mov esi, assoc_ho_name
    pop edi
    pop edx
    pop ecx
    pop ebx
    pop eax
    ret

; ----------------------------------------------------------------------------
; Procedural 12x12 File Explorer Icon Drawer
;   EAX=screen_x, EBX=screen_y, CL=kind:
;   0=text, 1=audio, 2=html, 3/4=image, 5=video, 6=bin, 7=folder, 8=host, 9=share
; ----------------------------------------------------------------------------
fm_draw_item_icon:
    pushad
    cmp cl, 7
    je .folder
    cmp cl, 8
    je .host
    cmp cl, 9
    je .share
    cmp cl, 10
    je .pkg
    cmp cl, 11
    je .pkg
    cmp cl, 1
    je .audio
    cmp cl, 5
    je .video
    cmp cl, 3
    je .image
    cmp cl, 4
    je .image
    cmp cl, 2
    je .html
    ; Default document
    add eax, 2
    mov ecx, 8
    mov edx, 11
    mov esi, 0x00DCE8F0
    call gfx_fill_rect
    mov esi, 0x00406078
    call gfx_rect_outline
    add eax, 2
    add ebx, 3
    mov ecx, 4
    mov esi, 0x005080A0
    call gfx_hline
    add ebx, 3
    call gfx_hline
    popad
    ret
.pkg:
    mov ecx, 19
    call draw_mini_icon
    popad
    ret
.folder:
    add eax, 1
    mov ecx, 5
    mov edx, 2
    mov esi, 0x00F0C040
    call gfx_fill_rect
    add ebx, 2
    mov ecx, 11
    mov edx, 8
    call gfx_fill_rect
    mov esi, 0x00A87810
    call gfx_rect_outline
    popad
    ret
.host:
    add eax, 1
    mov ecx, 10
    mov edx, 8
    mov esi, 0x00183858
    call gfx_fill_rect
    mov esi, [thm_accent]
    call gfx_rect_outline
    add eax, 3
    add ebx, 8
    mov ecx, 4
    mov edx, 2
    mov esi, 0x0080A8C0
    call gfx_fill_rect
    popad
    ret
.share:
    add eax, 1
    add ebx, 2
    mov ecx, 10
    mov edx, 7
    mov esi, 0x00145850
    call gfx_fill_rect
    mov esi, 0x0050E890
    call gfx_rect_outline
    add eax, 2
    add ebx, 2
    mov ecx, 2
    mov edx, 2
    call gfx_fill_rect
    popad
    ret
.audio:
    add eax, 2
    add ebx, 2
    mov ecx, 8
    mov edx, 8
    mov esi, 0x00106080
    call gfx_fill_rect
    mov esi, 0x0040F0FF
    call gfx_rect_outline
    add eax, 2
    add ebx, 2
    mov ecx, 4
    mov edx, 4
    mov esi, 0x0040F0FF
    call gfx_fill_rect
    popad
    ret
.video:
    add eax, 1
    add ebx, 1
    mov ecx, 10
    mov edx, 9
    mov esi, 0x00501850
    call gfx_fill_rect
    mov esi, 0x00FF2090
    call gfx_rect_outline
    add eax, 3
    add ebx, 2
    mov ecx, 4
    mov edx, 5
    mov esi, 0x00FF80C0
    call gfx_fill_rect
    popad
    ret
.image:
    add eax, 1
    add ebx, 1
    mov ecx, 10
    mov edx, 9
    mov esi, 0x00381848
    call gfx_fill_rect
    mov esi, 0x00FF80D0
    call gfx_rect_outline
    add eax, 2
    add ebx, 2
    mov ecx, 3
    mov edx, 3
    mov esi, 0x00FFE040
    call gfx_fill_rect
    popad
    ret
.html:
    add eax, 1
    add ebx, 1
    mov ecx, 10
    mov edx, 9
    mov esi, 0x00083858
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    call gfx_rect_outline
    popad
    ret

; ----------------------------------------------------------------------------
; draw_client_files: Modern File Explorer renderer
;   Tail-jumped from gui.asm (already pushad'd) -> MUST end popad; ret!
; ----------------------------------------------------------------------------
draw_client_files:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    call fm_rebuild_list

    ; Background fill
    mov esi, [thm_panel_bg]
    call gfx_fill_rect

    ; === Row 1: Navigation + Address Bar + Search Box (y=0..30) ===
    mov eax, [cli_x]
    mov ebx, [cli_y]
    mov ecx, [cli_w]
    mov edx, FM_ADDR_H
    mov esi, [thm_frame]
    call gfx_fill_rect
    add ebx, FM_ADDR_H - 1
    mov esi, [thm_bevel_lo]
    call gfx_hline

    mov eax, 6
    mov ebx, 4
    mov ecx, 22
    mov edx, 22
    mov esi, str_fe_b_back
    xor edi, edi
    call ui_draw_btn
    mov eax, 31
    mov esi, str_fe_b_fwd
    call ui_draw_btn
    mov eax, 56
    mov esi, str_fe_b_up
    call ui_draw_btn
    mov eax, 81
    mov esi, str_fe_b_ref
    call ui_draw_btn

    ; Address Bar
    mov eax, [cli_x]
    add eax, 112
    mov ebx, [cli_y]
    add ebx, 4
    mov ecx, [cli_w]
    sub ecx, 272
    cmp ecx, 100
    jge .ab_ok
    mov ecx, 100
.ab_ok:
    mov edx, 22
    cmp byte [files_focus], 5
    jne .ab_disp
    mov esi, fm_addr_buf
    mov edi, UI_LD_LIGHT | UI_LD_FOCUSED
    call ui_line_draw
    jmp .draw_search
.ab_disp:
    call fm_build_addr_display
    mov esi, term_tmp_line
    mov edi, UI_LD_LIGHT
    call ui_line_draw

.draw_search:
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 152
    mov ebx, [cli_y]
    add ebx, 4
    mov ecx, 146
    mov edx, 22
    mov esi, fm_search_buf
    mov edi, UI_LD_LIGHT
    cmp byte [files_focus], 6
    jne .sr_draw
    or edi, UI_LD_FOCUSED
.sr_draw:
    call ui_line_draw
    cmp byte [fm_search_buf], 0
    jne .draw_ribbon
    cmp byte [files_focus], 6
    je .draw_ribbon
    add eax, 6
    add ebx, 3
    mov esi, str_fe_srch_ph
    mov edi, 0x00808890
    call gfx_draw_string

    ; === Row 2: Context Command Ribbon (y=30..58) ===
.draw_ribbon:
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, FM_ADDR_H
    mov ecx, [cli_w]
    mov edx, FM_RIBBON_H
    mov esi, [thm_menu_bg]
    call gfx_fill_rect
    add ebx, FM_RIBBON_H - 1
    mov esi, [thm_bevel_lo]
    call gfx_hline

    cmp byte [files_mode], 1
    je .rb_smb
    mov eax, 8
    mov ebx, 32
    mov ecx, 50
    mov edx, 22
    mov esi, str_fe_r_new
    xor edi, edi
    cmp byte [files_new_bar], 1
    jne .rn1
    mov edi, 1
.rn1: call ui_draw_btn
    mov eax, 62
    mov ecx, 48
    mov esi, str_fm_b_open
    xor edi, edi
    call ui_draw_btn
    mov eax, 114
    mov ecx, 40
    mov esi, str_fm_b_del
    call ui_draw_btn
    mov eax, 158
    mov ecx, 68
    mov esi, str_fm_b_save
    call ui_draw_btn
    mov eax, 230
    mov ecx, 82
    mov esi, str_fm_b_fmt
    cmp byte [files_fmt_arm], 1
    jne .rfm
    mov esi, str_fm_b_conf
    mov edi, 2
.rfm: call ui_draw_btn
    mov eax, 316
    mov ecx, 92
    mov esi, str_fm_b_inst
    xor edi, edi
    cmp byte [files_inst_arm], 1
    jne .rin
    mov esi, str_fm_b_icnf
    mov edi, 2
.rin: call ui_draw_btn
    mov eax, 412
    mov ecx, 48
    mov esi, str_fm_b_with
    xor edi, edi
    call ui_draw_btn
    jmp .rb_view_tog

.rb_smb:
    mov eax, 8
    mov ebx, 32
    mov ecx, 74
    mov edx, 22
    mov esi, str_fe_r_scan
    xor edi, edi
    call ui_draw_btn
    mov eax, 86
    mov ecx, 88
    mov esi, str_fe_r_conn
    xor edi, edi
    cmp byte [files_smb_drawer], 1
    jne .rcn
    mov edi, 1
.rcn: call ui_draw_btn
    mov eax, 178
    mov ecx, 60
    mov esi, str_smb_b_sh
    xor edi, edi
    call ui_draw_btn
    mov eax, 242
    mov ecx, 52
    mov esi, str_fm_b_open
    call ui_draw_btn
    mov eax, 298
    mov ecx, 80
    mov esi, str_fe_r_get
    call ui_draw_btn

.rb_view_tog:
    mov eax, [cli_w]
    sub eax, 96
    mov ebx, 32
    mov ecx, 42
    mov edx, 22
    mov esi, str_fe_v_lst
    xor edi, edi
    cmp byte [files_view_grid], 0
    jne .vl1
    mov edi, 1
.vl1: call ui_draw_btn
    mov eax, [cli_w]
    sub eax, 50
    mov esi, str_fe_v_grd
    xor edi, edi
    cmp byte [files_view_grid], 1
    jne .vg1
    mov edi, 1
.vg1: call ui_draw_btn

    ; === Optional Collapsible Drawer / Inline New Bar ===
    call fm_content_top
    mov [fm_top_cache], eax
    cmp byte [files_mode], 1
    je .drw_smb
    cmp byte [files_new_bar], 1
    jne .draw_sidebar
    ; Local inline +New file bar (y=58..86)
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, 58
    mov ecx, [cli_w]
    mov edx, 28
    mov esi, [thm_frame]
    call gfx_fill_rect
    add eax, 10
    add ebx, 6
    mov esi, str_fe_new_l
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    mov eax, [cli_x]
    add eax, 62
    mov ebx, [cli_y]
    add ebx, 61
    mov ecx, [cli_w]
    sub ecx, 198
    mov edx, 22
    mov esi, files_in_buf
    mov edi, UI_LD_LIGHT
    cmp byte [files_focus], 7
    jne .nb_f
    or edi, UI_LD_FOCUSED
.nb_f: call ui_line_draw
    mov eax, [cli_w]
    sub eax, 128
    mov ebx, 61
    mov ecx, 68
    mov edx, 22
    mov esi, str_fe_b_cr
    xor edi, edi
    call ui_draw_btn
    mov eax, [cli_w]
    sub eax, 54
    mov ecx, 42
    mov esi, str_fe_b_x
    call ui_draw_btn
    jmp .draw_sidebar

.drw_smb:
    cmp byte [files_smb_drawer], 1
    jne .draw_sidebar
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, 58
    mov ecx, [cli_w]
    mov edx, 56
    mov esi, [thm_frame]
    call gfx_fill_rect
    add ebx, 55
    mov esi, [thm_bevel_lo]
    call gfx_hline
    ; Split inputs
    mov eax, [cli_w]
    sub eax, 102
    shr eax, 1
    mov [fm_half], eax
    ; Row 1: Host + Share + [Connect]
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 64
    mov esi, str_smb_l_host
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    mov eax, 52
    mov ebx, 62
    mov ecx, [fm_half]
    sub ecx, 56
    mov esi, smb_host
    mov dl, 1
    call fm_draw_smb_box
    mov eax, [cli_x]
    add eax, [fm_half]
    add eax, 4
    mov ebx, [cli_y]
    add ebx, 64
    mov esi, str_smb_l_sh
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    mov eax, [fm_half]
    add eax, 48
    mov ebx, 62
    mov ecx, [cli_w]
    sub ecx, 102
    sub ecx, eax
    mov esi, smb_share
    mov dl, 2
    call fm_draw_smb_box
    mov eax, [cli_w]
    sub eax, 94
    mov ebx, 62
    mov ecx, 82
    mov edx, 22
    mov esi, str_fe_b_conn
    xor edi, edi
    call ui_draw_btn
    ; Row 2: User + Pass + [Save] + [X]
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 88
    mov esi, str_smb_l_usr
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    mov eax, 52
    mov ebx, 86
    mov ecx, [fm_half]
    sub ecx, 56
    mov esi, smb_user
    mov dl, 3
    call fm_draw_smb_box
    mov eax, [cli_x]
    add eax, [fm_half]
    add eax, 4
    mov ebx, [cli_y]
    add ebx, 88
    mov esi, str_smb_l_pw
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    mov eax, [fm_half]
    add eax, 48
    mov ebx, 86
    mov ecx, [cli_w]
    sub ecx, 102
    sub ecx, eax
    mov esi, smb_pass
    mov dl, 4
    call fm_draw_smb_box
    mov eax, [cli_w]
    sub eax, 94
    mov ebx, 86
    mov ecx, 54
    mov edx, 22
    mov esi, str_smb_b_scfg
    xor edi, edi
    call ui_draw_btn
    mov eax, [cli_w]
    sub eax, 36
    mov ecx, 24
    mov esi, str_fe_b_x
    call ui_draw_btn

    ; === Left Navigation Sidebar ===
.draw_sidebar:
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    mov ecx, FM_SIDEBAR_W
    mov edx, [cli_h]
    sub edx, [fm_top_cache]
    sub edx, FM_STATUS_H
    mov esi, [thm_cell_dim]
    call gfx_fill_rect
    ; Right etched divider
    add eax, FM_SIDEBAR_W
    mov esi, [thm_grid_line]
    call gfx_vline

    ; Section 1: THIS PC
    mov eax, [cli_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 6
    mov esi, str_fe_sec_pc
    mov edi, [thm_accent]
    call gfx_draw_string

    ; HackFS (C:)
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 24
    cmp byte [files_mode], 0
    jne .sb_c_nh
    cmp byte [files_cat_filter], 0
    jne .sb_c_nh
    cmp byte [fs_mounted_drive], 0
    jne .sb_c_nh
    call fm_draw_sb_hl
.sb_c_nh:
    mov eax, [cli_x]
    add eax, 10
    mov ecx, 9
    push ebx
    add ebx, 4
    mov cl, 9
    call fm_draw_item_icon
    pop ebx
    add eax, 18
    add ebx, 2
    mov esi, str_fe_sb_c
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; Category filters
    mov edx, 1
    mov esi, str_fe_sb_all
    mov ebx, 44
    call fm_draw_sb_cat
    mov edx, 2
    mov esi, str_fe_sb_doc
    mov ebx, 64
    call fm_draw_sb_cat
    mov edx, 3
    mov esi, str_fe_sb_med
    mov ebx, 84
    call fm_draw_sb_cat
    mov edx, 4
    mov esi, str_fe_sb_web
    mov ebx, 104
    call fm_draw_sb_cat

    ; Section 2: USB DRIVES (rel_y = 126..222)
    mov eax, [cli_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 126
    mov esi, str_fe_sec_usb
    mov edi, [thm_accent]
    call gfx_draw_string

    xor ecx, ecx
    xor ebp, ebp                        ; USB row count (max 3)
.sbu_l:
    movzx eax, byte [ata_drive_count]
    cmp ecx, eax
    jae .sbu_end
    cmp ebp, 3
    jae .sbu_end
    imul esi, ecx, ATA_DRV_SZ
    add esi, ata_drive_table
    cmp byte [esi + AD_TYPE], ATA_TYPE_USB_MSC
    jne .sbu_nx
    mov ebx, ebp
    imul ebx, 20
    add ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 144
    cmp byte [files_mode], 0
    jne .sbu_nh
    movzx eax, byte [fs_mounted_drive]
    cmp eax, ecx
    jne .sbu_nh
    call fm_draw_sb_hl
.sbu_nh:
    push ecx
    push ebp
    push esi
    mov edi, term_tmp_line
    mov word [edi], 'us'
    mov al, [esi + AD_ROLE]
    add al, '0'
    mov [edi + 2], al
    mov word [edi + 3], ' ('
    add edi, 5
    mov eax, [esi + AD_SIZE_MB]
    call dm_fmt_size_mb
    mov esi, edi
    call str_len
    add edi, eax
    mov word [edi], ')'
    mov eax, [cli_x]
    add eax, 10
    push ebx
    add ebx, 4
    mov cl, 9
    call fm_draw_item_icon
    pop ebx
    add eax, 18
    add ebx, 2
    mov esi, term_tmp_line
    mov edi, 0x0050E890
    mov ecx, 16
    call gfx_draw_string_trunc
    pop esi
    pop ebp
    pop ecx
    inc ebp
.sbu_nx:
    inc ecx
    jmp .sbu_l
.sbu_end:
    test ebp, ebp
    jnz .sbu_rsc
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 146
    mov esi, str_fe_sb_nousb
    mov edi, 0x008090A0
    call gfx_draw_string
.sbu_rsc:
    mov eax, [cli_x]
    add eax, 12
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 206
    mov esi, str_fe_sb_rusb
    mov edi, [thm_accent]
    call gfx_draw_string

    ; Section 3: NETWORK (SMB) (shifted down by +96px -> rel_y = 226)
    mov eax, [cli_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 226
    mov esi, str_fe_sec_net
    mov edi, [thm_accent]
    call gfx_draw_string

    ; Discover LAN
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 244
    cmp byte [files_mode], 1
    jne .sb_d_nh
    cmp byte [smb_ui_view], 1
    jne .sb_d_nh
    call fm_draw_sb_hl
.sb_d_nh:
    mov eax, [cli_x]
    add eax, 10
    push ebx
    add ebx, 4
    mov cl, 8
    call fm_draw_item_icon
    pop ebx
    add eax, 18
    add ebx, 2
    mov esi, str_fe_sb_scan
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; Saved Server shortcut
    cmp byte [smb_host], 0
    je .sb_hosts
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 266
    mov eax, [cli_x]
    add eax, 14
    push ebx
    add ebx, 4
    mov cl, 8
    call fm_draw_item_icon
    pop ebx
    add eax, 16
    add ebx, 2
    mov esi, smb_host
    mov edi, 0x0050E890
    mov ecx, 15
    call gfx_draw_string_trunc

.sb_hosts:
    xor ebp, ebp
.sbh_l:
    cmp ebp, 2
    jae .sb_shares
    cmp ebp, [smb_host_count]
    jae .sb_shares
    mov ebx, ebp
    imul ebx, 20
    add ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 288
    imul esi, ebp, SMB_HOST_ENT_SZ
    add esi, SMB_HOST_TABLE
    mov eax, [cli_x]
    add eax, 14
    push ebx
    add ebx, 4
    mov cl, 8
    call fm_draw_item_icon
    pop ebx
    add eax, 16
    add ebx, 2
    push esi
    add esi, 4
    cmp byte [esi], 0
    jne .sh_nm
    pop esi
    push esi
    add esi, 36
.sh_nm:
    mov edi, [thm_panel_fg]
    mov ecx, 15
    call gfx_draw_string_trunc
    pop esi
    inc ebp
    jmp .sbh_l

.sb_shares:
    xor ebp, ebp
.sbs_l:
    cmp ebp, 4
    jae .sb_add
    cmp ebp, [smb_share_count]
    jae .sb_add
    mov ebx, ebp
    imul ebx, 20
    add ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 330
    imul esi, ebp, SMB_SHARE_ENT_SZ
    add esi, SMB_SHARE_TABLE
    mov eax, [cli_x]
    add eax, 20
    push ebx
    add ebx, 4
    mov cl, 9
    call fm_draw_item_icon
    pop ebx
    add eax, 16
    add ebx, 2
    mov edi, 0x0000F0FF
    mov ecx, 14
    call gfx_draw_string_trunc
    inc ebp
    jmp .sbs_l

.sb_add:
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 414
    mov esi, str_fe_sb_add
    mov edi, [thm_accent]
    call gfx_draw_string

    ; === Main Content Pane ===
    cmp byte [files_view_grid], 1
    je .draw_grid

    ; Details Column Header Bar
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 1
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    call fm_pane_w
    mov ecx, eax
    mov edx, FM_HDR_H
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 1
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    add ebx, FM_HDR_H - 1
    mov esi, [thm_bevel_lo]
    call gfx_hline
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 3
    add eax, 24
    mov esi, str_fe_h_name
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    call fm_pane_w
    mov ecx, eax
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 1
    add eax, ecx
    sub eax, 244
    mov esi, str_fe_h_type
    call gfx_draw_string
    add eax, 72
    mov esi, str_fe_h_size
    call gfx_draw_string
    add eax, 84
    mov esi, str_fe_h_date
    call gfx_draw_string

    ; Rows
    call fm_vis_rows
    mov [fm_vis_cache], eax
    call fm_get_list_ptrs               ; ESI=scroll, EDI=sel, EBX=cnt
    mov [fm_cur_scroll_p], esi
    mov [fm_cur_sel_p], edi

    cmp dword [fm_disp_cnt], 0
    jne .rows_go
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 20
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 40
    mov esi, str_fe_empty
    cmp byte [files_mode], 0
    jne .em_d
    cmp byte [fs_mounted], 1
    je .em_d
    mov esi, str_fm_unfmt_msg
.em_d:
    mov edi, 0x00FFB800
    call gfx_draw_string
    jmp .draw_scrollbar

.rows_go:
    xor ebp, ebp
.row_l:
    cmp ebp, [fm_vis_cache]
    jae .draw_scrollbar
    mov eax, [fm_cur_scroll_p]
    mov eax, [eax]
    add eax, ebp
    cmp eax, [fm_disp_cnt]
    jae .draw_scrollbar
    mov [fm_row_ord], eax
    mov ebx, ebp
    imul ebx, FM_ROW_H
    add ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, FM_HDR_H

    ; Highlight selected
    mov ecx, [fm_cur_sel_p]
    cmp eax, [ecx]
    jne .rn_hl
    push ebx
    call fm_pane_w
    mov ecx, eax
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 1
    mov edx, FM_ROW_H - 1
    mov esi, [thm_menu_hl_bg]
    call gfx_fill_rect
    pop ebx
.rn_hl:
    mov eax, [fm_row_ord]
    mov edx, [fm_disp_idx + eax*4]      ; underlying entry idx
    cmp byte [files_mode], 1
    je .row_smb

    ; Local HackFS row
    mov eax, edx
    call files_get_nth_entry
    jnc .row_nx
    mov [fm_cur_ent], edi               ; preserve FS_DIR_BUF entry ptr across helpers!
    mov esi, edi
    call files_classify_ext
    mov cl, al
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 8
    push ebx
    add ebx, 5
    call fm_draw_item_icon
    pop ebx
    ; Name
    push ecx
    call fm_pane_w
    sub eax, 280
    cmp eax, 80
    jge .ln_ok
    mov eax, 80
.ln_ok:
    shr eax, 3
    mov ecx, eax
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 25
    add ebx, 3
    mov esi, [fm_cur_ent]
    mov edi, [thm_panel_fg]
    call gfx_draw_string_trunc
    sub ebx, 3
    pop ecx
    ; Type label
    call fm_type_label                  ; ESI=label, EDI=color
    push esi
    push edi
    call fm_pane_w
    mov edx, eax
    pop edi
    pop esi
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 1
    add eax, edx
    sub eax, 244
    add ebx, 3
    call gfx_draw_string
    ; Human size
    mov edi, [fm_cur_ent]
    mov eax, [edi + FSE_SIZE]
    mov edi, num_buf
    call fmt_human_size
    call fm_pane_w
    add eax, [cli_x]
    add eax, FM_SIDEBAR_W + 1
    sub eax, 172
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    ; Date year
    mov edi, [fm_cur_ent]
    mov eax, [edi + FSE_DATE]
    shr eax, 16
    mov edi, num_buf
    call fmt_dec
    call fm_pane_w
    add eax, [cli_x]
    add eax, FM_SIDEBAR_W + 1
    sub eax, 88
    mov esi, num_buf
    mov edi, 0x0090A8B8
    call gfx_draw_string
    jmp .row_nx

.row_smb:
    cmp byte [smb_ui_view], 1
    je .rs_host
    cmp byte [smb_ui_view], 2
    je .rs_share
    ; SMB File/Dir row
    imul esi, edx, SMB_DIR_ENT_SZ
    add esi, SMB_DIR_TABLE
    push esi
    mov cl, 7
    cmp byte [esi + 108], 1
    je .rs_ic
    call files_classify_ext
    mov cl, al
.rs_ic:
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 8
    push ebx
    add ebx, 5
    call fm_draw_item_icon
    pop ebx
    pop esi
    push esi
    push ecx
    call fm_pane_w
    sub eax, 280
    cmp eax, 80
    jge .sn_ok
    mov eax, 80
.sn_ok:
    shr eax, 3
    mov ecx, eax
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 25
    add ebx, 3
    mov edi, [thm_panel_fg]
    cmp byte [esi + 108], 1
    jne .sn_d
    mov edi, [thm_accent]
.sn_d:
    call gfx_draw_string_trunc
    pop ecx
    pop esi
    cmp byte [esi + 108], 1
    jne .sn_sz
    push esi
    call fm_pane_w
    add eax, [cli_x]
    add eax, FM_SIDEBAR_W + 1
    sub eax, 244
    mov esi, str_fe_t_dir
    mov edi, 0x00F0C040
    call gfx_draw_string
    pop esi
    jmp .row_nx
.sn_sz:
    push esi
    call fm_type_label
    push esi
    push edi
    call fm_pane_w
    mov edx, eax
    pop edi
    pop esi
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 1
    add eax, edx
    sub eax, 244
    call gfx_draw_string
    pop esi
    mov eax, [esi + 96]
    mov edi, num_buf
    call fmt_human_size
    call fm_pane_w
    add eax, [cli_x]
    add eax, FM_SIDEBAR_W + 1
    sub eax, 172
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    jmp .row_nx

.rs_host:
    imul esi, edx, SMB_HOST_ENT_SZ
    add esi, SMB_HOST_TABLE
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 8
    push ebx
    add ebx, 5
    mov cl, 8
    call fm_draw_item_icon
    pop ebx
    add eax, 17
    add ebx, 3
    push esi
    add esi, 36
    mov edi, [thm_accent]
    call gfx_draw_string
    pop esi
    add eax, 160
    add esi, 4
    cmp byte [esi], 0
    jne .rsh_nm
    mov esi, str_smb_srv_d
.rsh_nm:
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    jmp .row_nx

.rs_share:
    imul esi, edx, SMB_SHARE_ENT_SZ
    add esi, SMB_SHARE_TABLE
    mov eax, [cli_x]
    add eax, FM_SIDEBAR_W + 8
    push ebx
    add ebx, 5
    mov cl, 9
    call fm_draw_item_icon
    pop ebx
    add eax, 17
    add ebx, 3
    mov edi, 0x0050E890
    cmp dword [esi + 88], 0
    je .rss_c
    mov edi, 0x008090A0
.rss_c:
    mov ecx, 20
    call gfx_draw_string_trunc
    push esi
    call fm_pane_w
    add eax, [cli_x]
    add eax, FM_SIDEBAR_W + 1
    sub eax, 244
    mov esi, str_smb_t_dsk
    mov edi, [thm_accent]
    call gfx_draw_string
    pop esi

.row_nx:
    inc ebp
    jmp .row_l

    ; --- Grid / Tile View ---
.draw_grid:
    call fm_tile_cols
    mov [fm_cols_cache], eax
    call fm_vis_rows
    mov [fm_vis_cache], eax
    call fm_get_list_ptrs
    mov [fm_cur_scroll_p], esi
    mov [fm_cur_sel_p], edi
    mov ecx, [fm_vis_cache]
    imul ecx, [fm_cols_cache]
    xor ebp, ebp
.gr_l:
    cmp ebp, ecx
    jae .draw_scrollbar
    mov eax, [fm_cur_scroll_p]
    mov eax, [eax]
    add eax, ebp
    cmp eax, [fm_disp_cnt]
    jae .draw_scrollbar
    push ecx
    push eax
    mov eax, ebp
    xor edx, edx
    div dword [fm_cols_cache]           ; eax=row, edx=col
    imul edx, FM_TILE_W + FM_TILE_GAP
    add edx, [cli_x]
    add edx, FM_SIDEBAR_W + 5
    imul eax, FM_TILE_H + FM_TILE_GAP
    add eax, [cli_y]
    add eax, [fm_top_cache]
    add eax, 5
    mov ebx, eax                        ; tile_y
    mov eax, edx                        ; tile_x
    pop edx                             ; ord
    push edx
    mov ecx, [fm_cur_sel_p]
    cmp edx, [ecx]
    jne .gr_bg
    mov ecx, FM_TILE_W
    mov edx, FM_TILE_H
    mov esi, [thm_menu_hl_bg]
    call gfx_fill_rect
    mov esi, [thm_accent]
    call gfx_rect_outline
    jmp .gr_ic
.gr_bg:
    mov ecx, FM_TILE_W
    mov edx, FM_TILE_H
    mov esi, [thm_cell_bg]
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline
.gr_ic:
    pop edx
    mov edx, [fm_disp_idx + edx*4]
    push eax
    push ebx
    cmp byte [files_mode], 1
    je .gr_smb
    mov eax, edx
    call files_get_nth_entry
    mov esi, edi
    call files_classify_ext
    mov cl, al
    pop ebx
    pop eax
    push eax
    push ebx
    add eax, 6
    add ebx, 14
    call fm_draw_item_icon
    pop ebx
    pop eax
    add eax, 24
    add ebx, 6
    mov esi, edi
    mov edi, [thm_panel_fg]
    mov ecx, 15
    call gfx_draw_string_trunc
    add ebx, 16
    push eax
    mov eax, [esi + FSE_SIZE]
    mov edi, num_buf
    call fmt_human_size
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    jmp .gr_nx
.gr_smb:
    cmp byte [smb_ui_view], 1
    je .gr_h
    cmp byte [smb_ui_view], 2
    je .gr_s
    imul esi, edx, SMB_DIR_ENT_SZ
    add esi, SMB_DIR_TABLE
    mov cl, 7
    cmp byte [esi + 108], 1
    je .gr_si
    call files_classify_ext
    mov cl, al
.gr_si:
    pop ebx
    pop eax
    push eax
    push ebx
    add eax, 6
    add ebx, 14
    call fm_draw_item_icon
    pop ebx
    pop eax
    add eax, 24
    add ebx, 14
    mov edi, [thm_panel_fg]
    mov ecx, 15
    call gfx_draw_string_trunc
    jmp .gr_nx
.gr_h:
    imul esi, edx, SMB_HOST_ENT_SZ
    add esi, SMB_HOST_TABLE + 36
    pop ebx
    pop eax
    push eax
    push ebx
    add eax, 6
    add ebx, 14
    mov cl, 8
    call fm_draw_item_icon
    pop ebx
    pop eax
    add eax, 24
    add ebx, 14
    mov edi, [thm_accent]
    mov ecx, 15
    call gfx_draw_string_trunc
    jmp .gr_nx
.gr_s:
    imul esi, edx, SMB_SHARE_ENT_SZ
    add esi, SMB_SHARE_TABLE
    pop ebx
    pop eax
    push eax
    push ebx
    add eax, 6
    add ebx, 14
    mov cl, 9
    call fm_draw_item_icon
    pop ebx
    pop eax
    add eax, 24
    add ebx, 14
    mov edi, 0x0050E890
    mov ecx, 15
    call gfx_draw_string_trunc
.gr_nx:
    pop ecx
    inc ebp
    jmp .gr_l

    ; === Proportional Scrollbar ===
.draw_scrollbar:
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, FM_SB_W
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    mov ecx, FM_SB_W
    mov edx, [cli_h]
    sub edx, [fm_top_cache]
    sub edx, FM_STATUS_H
    mov esi, [thm_frame]
    call gfx_fill_rect
    mov edi, 1
    call gfx_bevel_95
    ; Thumb
    call fm_get_list_ptrs               ; ESI=scroll, EBX=cnt
    cmp ebx, 1
    jbe .draw_status
    mov ebp, [esi]                      ; scroll
    push eax
    push ebx
    mov eax, edx
    sub eax, 4
    push edx
    mov ecx, [fm_vis_cache]
    cmp ecx, ebx
    jbe .th_ok
    mov ecx, ebx
.th_ok:
    imul eax, ecx
    xor edx, edx
    div ebx
    cmp eax, 20
    jae .th_min
    mov eax, 20
.th_min:
    mov ecx, eax                        ; thumb_h
    pop edx
    pop ebx
    ; thumb_y = (track_h - thumb_h) * scroll / max(1, cnt - vis)
    mov eax, edx
    sub eax, 4
    sub eax, ecx
    imul eax, ebp
    push ecx
    mov ecx, ebx
    sub ecx, [fm_vis_cache]
    cmp ecx, 1
    jge .ty_div
    mov ecx, 1
.ty_div:
    xor edx, edx
    div ecx
    pop edx                             ; thumb_h
    mov ebx, [cli_y]
    add ebx, [fm_top_cache]
    add ebx, 2
    add ebx, eax
    pop eax
    add eax, 2
    mov ecx, FM_SB_W - 4
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95

    ; === Bottom Status Bar ===
.draw_status:
    mov edi, term_tmp_line
    mov eax, [fm_disp_cnt]
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov esi, str_fe_items
    call copy_z_adv
    mov esi, [files_status_ptr]
    cmp byte [files_mode], 1
    jne .st_go
    mov esi, [smb_status_ptr]
.st_go:
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov edi, str_fe_rt_loc
    cmp byte [files_mode], 1
    jne .st_draw
    mov edi, str_fe_rt_smb
.st_draw:
    call ui_draw_status_bar
    popad
    ret

; Helpers for draw_client_files
fm_draw_sb_hl:
    pushad
    mov eax, [cli_x]
    add eax, 2
    mov ecx, FM_SIDEBAR_W - 4
    mov edx, 19
    mov esi, [thm_menu_hl_bg]
    call gfx_fill_rect
    popad
    ret

fm_draw_sb_cat:
    ; EDX=1..4 (cat_filter+1), ESI=label, EBX=rel_y
    pushad
    add ebx, [cli_y]
    add ebx, [fm_top_cache]
    dec edx
    cmp byte [files_mode], 0
    jne .nh
    cmp byte [files_cat_filter], dl
    jne .nh
    call fm_draw_sb_hl
.nh:
    mov eax, [cli_x]
    add eax, 22
    add ebx, 2
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    popad
    ret

fm_draw_smb_box:
    ; EAX=rel_x, EBX=rel_y, ECX=w, ESI=buf, DL=focus_id
    pushad
    add eax, [cli_x]
    add ebx, [cli_y]
    mov edi, UI_LD_LIGHT
    cmp dl, 4
    jne .np
    or edi, UI_LD_PASSWORD
.np:
    cmp byte [files_focus], dl
    jne .nf
    or edi, UI_LD_FOCUSED
.nf:
    mov edx, 20
    call ui_line_draw
    popad
    ret

; CL = type code -> ESI=label, EDI=color
fm_type_label:
    cmp cl, 1
    jne .t2
    mov esi, str_fe_t_aud
    mov edi, 0x0040F0FF
    ret
.t2:
    cmp cl, 2
    jne .t3
    mov esi, str_fe_t_htm
    mov edi, 0x0000F0FF
    ret
.t3:
    cmp cl, 3
    je .ti
    cmp cl, 4
    jne .t5
.ti:
    mov esi, str_fe_t_img
    mov edi, 0x00FF80D0
    ret
.t5:
    cmp cl, 5
    jne .t6
    mov esi, str_fe_t_vid
    mov edi, 0x00FF2090
    ret
.t6:
    cmp cl, 6
    jne .t11
    mov esi, str_fe_t_bin
    mov edi, 0x00FFB800
    ret
.t11:
    cmp cl, 11
    jne .t0
    mov esi, str_fe_t_gb
    mov edi, 0x0050FF80
    ret
.t0:
    mov esi, str_fe_t_txt
    mov edi, 0x0050E890
    ret

; ----------------------------------------------------------------------------
; File Explorer State & Strings
; ----------------------------------------------------------------------------
files_mode:         db 0                ; 0=Local HackFS, 1=SMB LAN
files_focus:        db 0
files_smb_drawer:   db 0
files_new_bar:      db 0
files_view_grid:    db 0
files_cat_filter:   db 0
files_sort_col:     db 0
files_sort_desc:    db 0
files_fmt_arm:      db 0
files_inst_arm:     db 0
files_sel_idx:      dd 0
files_scroll:       dd 0
files_in_len:       dd 0
files_in_buf:       times 36 db 0
files_status_ptr:   dd str_fm_ready
files_dbl_state:    dd -1, 0, 0, 0

fm_addr_len:        dd 0
fm_addr_buf:        times 256 db 0
fm_search_len:      dd 0
fm_search_buf:      times 52 db 0
fm_disp_cnt:        dd 0
fm_disp_idx:        times 64 dd 0
fm_hist_cnt:        dd 0
fm_hist_idx:        dd -1
fm_hist_mode:       times FM_HIST_MAX db 0
fm_hist_view:       times FM_HIST_MAX db 0
fm_top_cache:       dd 58
fm_vis_cache:       dd 12
fm_cols_cache:      dd 3
fm_half:            dd 300
fm_cur_scroll_p:    dd files_scroll
fm_cur_sel_p:       dd files_sel_idx
fm_cur_ent:         dd 0
fm_row_ord:         dd 0
smb_open_name:      dd 0
smb_aud_len:        dd 0

str_fe_b_back:      db "<", 0
str_fe_b_fwd:       db ">", 0
str_fe_b_up:        db "^", 0
str_fe_b_ref:       db "R", 0
str_fe_srch_ph:     db "Search...", 0
str_fe_r_new:       db "+New", 0
str_fe_r_scan:      db "Scan LAN", 0
str_fe_r_conn:      db "Connect...", 0
str_fe_r_get:       db "->HackFS", 0
str_fe_v_lst:       db "List", 0
str_fe_v_grd:       db "Grid", 0
str_fe_new_l:       db "Name:", 0
str_fe_b_cr:        db "Create", 0
str_fe_b_conn:      db "Connect", 0
str_fe_b_x:         db "X", 0

str_fe_sec_pc:      db "THIS PC", 0
str_fe_sb_c:        db "HackFS (C:)", 0
str_fe_sb_all:      db "All Files", 0
str_fe_sb_doc:      db "Docs & Code", 0
str_fe_sb_med:      db "Media (A/V)", 0
str_fe_sb_web:      db "Web & Imgs", 0
str_fe_sec_usb:     db "USB DRIVES", 0
str_fe_sb_nousb:    db "(No USB)", 0
str_fe_sb_rusb:     db "Rescan USB", 0
str_fm_usb_mnt:     db "Mounted USB drive.", 0
str_fm_usb_rsc:     db "USB scan complete.", 0
str_fe_sec_net:     db "NETWORK (SMB)", 0
str_fe_sb_scan:     db "Discover LAN", 0
str_fe_sb_add:      db "+ Add / Creds...", 0

str_fe_h_name:      db "Name", 0
str_fe_h_type:      db "Type", 0
str_fe_h_size:      db "Size", 0
str_fe_h_date:      db "Date", 0
str_fe_t_dir:       db "Folder", 0
str_fe_t_aud:       db "Audio", 0
str_fe_t_vid:       db "Video", 0
str_fe_t_img:       db "Image", 0
str_fe_t_htm:       db "HTML", 0
str_fe_t_txt:       db "Text", 0
str_fe_t_bin:       db "Binary", 0
str_fe_t_gb:        db "GB ROM", 0
str_pkg_pgb:        db "peanutgb", 0
str_fm_b_with:      db "With", 0
str_fm_opened_gb:   db "Launched Peanut-GB.", 0
str_fm_opened_pkg_h: db "Launched package.", 0
str_fm_need_pgb:    db "Run: hpkg install peanutgb", 0
str_fm_gb_smb:      db "Click ->HackFS to play .gb", 0
str_fn_assoc:       db "/assoc.cfg", 0
str_ow_h_notepad:   db "notepad", 0
str_ow_h_browser:   db "browser", 0
str_ow_h_paint:     db "paint", 0
str_ow_h_media:     db "media", 0
str_ow_h_hpkg:      db "hpkg", 0
str_ow_assoc_saved: db "Default program saved.", 0
str_ow_assoc_clr:   db "Default program cleared.", 0
str_ow_handoff_ext: db ".rom", 0

; ----------------------------------------------------------------------------
; File Association Store (assoc.cfg) & Open With Handler Dispatcher
; ----------------------------------------------------------------------------
ASSOC_MAX       equ 16
ASSOC_ENT_SZ    equ 32                  ; [0..7]=ext, [8..31]=handler

; Extract lowercase extension (no dot) from ESI into ow_ext
assoc_extract_ext:
    pushad
    xor ebx, ebx
.f:
    lodsb
    test al, al
    jz .got
    cmp al, '.'
    jne .f
    mov ebx, esi
    jmp .f
.got:
    mov edi, ow_ext
    test ebx, ebx
    jz .nul
    mov esi, ebx
    mov ecx, 7
.lc:
    lodsb
    test al, al
    jz .nul
    cmp al, 'A'
    jb .st
    cmp al, 'Z'
    ja .st
    add al, 32
.st:
    mov [edi], al
    inc edi
    dec ecx
    jnz .lc
.nul:
    mov byte [edi], 0
    popad
    ret

; Load assoc.cfg from HackFS into assoc_tbl
assoc_load:
    pushad
    mov edi, assoc_tbl
    xor eax, eax
    mov ecx, (ASSOC_MAX * ASSOC_ENT_SZ) / 4
    rep stosd
    cmp byte [fs_mounted], 1
    jne .done
    mov esi, str_fn_assoc
    mov edi, assoc_io_buf
    mov ecx, 511
    call fs_read_file
    jnc .done
    mov byte [assoc_io_buf + eax], 0
    mov esi, assoc_io_buf
    xor ebx, ebx                        ; slot index
.line:
    cmp ebx, ASSOC_MAX
    jae .done
    cmp byte [esi], 0
    je .done
    cmp byte [esi], 10
    je .sk_ch
    cmp byte [esi], 13
    je .sk_ch
    cmp byte [esi], ' '
    je .sk_ch
    imul edi, ebx, ASSOC_ENT_SZ
    add edi, assoc_tbl
    push edi
    mov ecx, 7
.rd_e:
    lodsb
    test al, al
    jz .eof_pop
    cmp al, 10
    je .eol_pop
    cmp al, '='
    je .got_eq
    cmp al, 'A'
    jb .re_st
    cmp al, 'Z'
    ja .re_st
    add al, 32
.re_st:
    test ecx, ecx
    jz .rd_e
    mov [edi], al
    inc edi
    dec ecx
    jmp .rd_e
.got_eq:
    mov byte [edi], 0
    pop edi
    add edi, 8
    mov ecx, 23
.rd_h:
    lodsb
    test al, al
    jz .hd
    cmp al, 10
    je .hd
    cmp al, 13
    je .rd_h
    test ecx, ecx
    jz .rd_h
    mov [edi], al
    inc edi
    dec ecx
    jmp .rd_h
.hd:
    mov byte [edi], 0
    inc ebx
    jmp .line
.eol_pop:
    pop edi
    mov byte [edi], 0
    jmp .line
.eof_pop:
    pop edi
    mov byte [edi], 0
    jmp .done
.sk_ch:
    inc esi
    jmp .line
.done:
    popad
    ret

; Save assoc_tbl back to assoc.cfg on HackFS
assoc_save:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov edi, assoc_io_buf
    xor ebx, ebx
.l:
    cmp ebx, ASSOC_MAX
    jae .wr
    imul esi, ebx, ASSOC_ENT_SZ
    add esi, assoc_tbl
    cmp byte [esi], 0
    je .nx
    call copy_z_adv
    mov byte [edi], '='
    inc edi
    imul esi, ebx, ASSOC_ENT_SZ
    add esi, assoc_tbl + 8
    call copy_z_adv
    mov byte [edi], 10
    inc edi
.nx:
    inc ebx
    jmp .l
.wr:
    mov byte [edi], 0
    sub edi, assoc_io_buf
    mov ecx, edi
    mov esi, str_fn_assoc
    mov edx, assoc_io_buf
    mov bl, 3
    call fs_write_file
.done:
    popad
    ret

; Lookup extension ESI -> CF=1, EDI=&handler[0], EAX=slot
assoc_lookup:
    push ebx
    push ecx
    push esi
    cmp byte [esi], 0
    je .nf
    xor ecx, ecx
.l:
    cmp ecx, ASSOC_MAX
    jae .nf
    imul edi, ecx, ASSOC_ENT_SZ
    add edi, assoc_tbl
    cmp byte [edi], 0
    je .nx
    call str_icmp_exact
    jc .found
.nx:
    inc ecx
    jmp .l
.found:
    mov eax, ecx
    add edi, 8
    pop esi
    pop ecx
    pop ebx
    stc
    ret
.nf:
    pop esi
    pop ecx
    pop ebx
    clc
    ret

; Set ext=ESI, handler=EDI -> saves assoc.cfg
assoc_set:
    pushad
    cmp byte [esi], 0
    je .done
    push edi
    call assoc_lookup
    pop edx                             ; edx = handler
    jc .update
    ; Find free slot
    xor ecx, ecx
.fs:
    cmp ecx, ASSOC_MAX
    jae .done
    imul edi, ecx, ASSOC_ENT_SZ
    add edi, assoc_tbl
    cmp byte [edi], 0
    je .store
    inc ecx
    jmp .fs
.update:
    imul edi, eax, ASSOC_ENT_SZ
    add edi, assoc_tbl
.store:
    push edi
    mov ecx, 7
    call sys_copy_bounded
    pop edi
    add edi, 8
    mov esi, edx
    mov ecx, 23
    call sys_copy_bounded
    call assoc_save
.done:
    popad
    ret

; Clear association for ext=ESI -> saves assoc.cfg
assoc_clear:
    pushad
    call assoc_lookup
    jnc .done
    imul edi, eax, ASSOC_ENT_SZ
    add edi, assoc_tbl
    mov byte [edi], 0
    mov byte [edi + 8], 0
    call assoc_save
.done:
    popad
    ret

; Trigger Open With dialog for selected local HackFS item
fm_open_with_selected:
    pushad
    call fm_rebuild_list
    mov eax, [files_sel_idx]
    cmp eax, [fm_disp_cnt]
    jae .done
    mov eax, [fm_disp_idx + eax*4]
    call files_get_nth_entry
    jnc .done
    mov esi, edi
    call gui_open_with_dialog
.done:
    popad
    ret

; Route file ESI directly using handler name EDI (shares fow_open_* with files_open_ordinal)
files_open_with_handler:
    pushad
    mov [fow_file], esi
    mov [fow_hdl], edi

    mov esi, edi
    mov edi, str_ow_h_notepad
    call str_icmp_exact
    mov esi, [fow_file]
    jc fow_open_note
    mov esi, [fow_hdl]
    mov edi, str_ow_h_browser
    call str_icmp_exact
    jnc .chk_paint
    mov esi, [fow_file]
    call files_classify_ext
    cmp al, 4
    je fow_open_webimg
    jmp fow_open_html
.chk_paint:
    mov esi, [fow_hdl]
    mov edi, str_ow_h_paint
    call str_icmp_exact
    mov esi, [fow_file]
    jc fow_open_bmp
    mov esi, [fow_hdl]
    mov edi, str_ow_h_media
    call str_icmp_exact
    jnc .chk_hpkg
    mov esi, [fow_file]
    call files_classify_ext
    cmp al, 5
    je fow_open_vid
    jmp fow_open_audio
.chk_hpkg:
    mov esi, [fow_hdl]
    mov edi, str_ow_h_hpkg
    call str_icmp_exact
    mov esi, [fow_file]
    jc fow_open_hpk

    ; Check package exists BEFORE writing <pkg>.rom handoff (avoid orphan .rom!)
    mov esi, [fow_hdl]
    call pkg_find_db
    jnc .pkg_missing
    push eax                            ; save db_idx
    mov esi, [fow_hdl]
    mov edi, assoc_ho_name
    call copy_z_adv
    mov esi, str_ow_handoff_ext
    call copy_z_adv
    mov byte [edi], 0

    mov esi, [fow_file]
    call str_len
    mov ecx, eax
    mov edx, [fow_file]
    mov esi, assoc_ho_name
    mov bl, 3
    call fs_write_file

    pop eax
    call pkg_launch_by_db_idx
    mov dword [files_status_ptr], str_fm_opened_pkg_h
    popad
    ret
.pkg_missing:
    mov dword [files_status_ptr], str_fm_need_pgb
    popad
    ret

fow_file:           dd 0
fow_hdl:            dd 0

str_fe_bc_c:        db "This PC > HackFS (C:)", 0
str_fe_bc_net:      db "Network", 0
str_fe_bc_unc:      db "\\", 0
str_fe_items:       db " items | ", 0
str_fe_empty:       db "No matching items.", 0
str_fe_rt_loc:      db "HackFS v1", 0
str_fe_rt_smb:      db "SMB2 LAN", 0

str_smb_l_host:     db "Host", 0
str_smb_l_sh:       db "Share", 0
str_smb_l_usr:      db "User", 0
str_smb_l_pw:       db "Pass", 0
str_smb_b_sh:       db "Shares", 0
str_smb_b_scfg:     db "Save", 0
str_smb_t_dsk:      db "Disk", 0
str_smb_t_prn:      db "[PRN]", 0
str_smb_t_ipc:      db "[IPC]", 0
str_smb_t_hid:      db "[HID]", 0
str_smb_no_s:       db "No shares returned.", 0
str_smb_srv_d:      db "[SMB2 Server]", 0
str_smb_st_sav:     db "Saved SMB config to smb.cfg!", 0
str_smb_st_got:     db "Copied file to HackFS!", 0

str_fm_b_open:      db "Open", 0
str_fm_b_del:       db "Del", 0
str_fm_b_save:      db "SaveAll", 0
str_fm_b_fmt:       db "Format", 0
str_fm_b_conf:      db "CONFIRM?", 0
str_fm_b_inst:      db "InstHDD", 0
str_fm_b_icnf:      db "CONF HDD?", 0
str_fm_inst_arm:    db "WARN: Click [CONF HDD?] to install!", 0
str_fm_unfmt_msg:   db "Click [Format] twice to init HackFS.", 0
str_fm_ready:       db "Ready.", 0
str_fm_saved:       db "Saved OS configs to HackFS.", 0
str_fm_ref:         db "Refreshed.", 0
str_fm_arm:         db "Click [CONFIRM?] to format HackFS!", 0
str_fm_fmted:       db "HackFS formatted!", 0
str_fm_fmterr:      db "ERR: Format failed.", 0
str_fm_created:     db "Created file.", 0
str_fm_del:         db "Deleted file.", 0
str_fm_nomnt:       db "ERR: HackFS not mounted.", 0
str_fm_type:        db "Type a filename first.", 0
str_fm_opened_w:    db "Opened in Browser.", 0
str_fm_opened_pkg:  db "Installed .hpk package!", 0
str_fm_opened_n:    db "Opened in Notepad.", 0
str_fm_opened_p:    db "Opened in Paintbrush.", 0
str_fm_opened_a:    db "Playing in Media 95.", 0
str_fm_opened_i:    db "Opened image in Browser.", 0
str_fm_local_st:    db "HACKFS LOCAL", 0
str_fm_err:         db "ERR: File op failed.", 0
str_fm_localimg_u:  db "about:localimg", 0
str_fm_img_h1:      db "<html><head><title>", 0
str_fm_img_h2:      db "</title></head><body><h3>", 0
str_fm_img_h3:      db "</h3><p><img src=", 34, "about:localimg", 34, "></p></body></html>", 0
