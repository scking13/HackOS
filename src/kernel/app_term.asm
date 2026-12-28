; ============================================================================
; HackOS Kernel - Upgraded Terminal & SSH/SFTP/SCP Shell (v0.11)
; ============================================================================
; Scrollback at TERM_BUF_ADDR: 256 lines x 128 bytes (32 KB)
;   byte 0:      color index (0=wht,1=cyn,2=grn,3=amb,4=red,5=mag,6=blu,7=gry)
;   bytes 1..127: NUL-terminated text
; History at TERM_HIST_ADDR: 16 entries x 128 bytes (2 KB)
; Output redirection buffer at TERM_REDIR_BUF (32 KB)
; ============================================================================

TERM_MAX_LINES      equ 256
TERM_LINE_SZ        equ 128
TERM_IN_MAX         equ 120
TERM_HIST_MAX       equ 16
TERM_HIST_SZ        equ 128
TERM_STATUS_H       equ 22
TERM_REDIR_CAP      equ 32700

; Pending SSH password action codes
TERM_PW_NONE        equ 0
TERM_PW_SSH_SHELL   equ 1
TERM_PW_SSH_EXEC    equ 2
TERM_PW_SCP_PUT     equ 3
TERM_PW_SCP_GET     equ 4
TERM_PW_SFTP_LS     equ 5
TERM_PW_SFTP_GET    equ 6
TERM_PW_SFTP_PUT    equ 7
TERM_PW_SFTP_RM     equ 8

term_init:
    pushad
    mov dword [term_cols], 74
    mov dword [term_rows], 19
    mov byte [term_cur_attr], 0
    mov dword [term_cur_len], 0
    mov dword [term_cur_col], 0
    mov byte [term_esc_state], 0
    mov dword [term_scroll_off], 0
    mov byte [term_in_buf], 0
    mov dword [term_in_len], 0
    mov dword [term_in_cur], 0
    mov byte [term_last_cmd], 0
    mov dword [term_hist_cnt], 0
    mov dword [term_hist_pos], 0
    mov byte [term_pw_mode], 0
    mov byte [term_pw_action], 0
    mov byte [term_redir_active], 0
    mov dword [term_redir_len], 0
    mov byte [term_redir_append], 0

    mov edi, TERM_HIST_ADDR
    xor eax, eax
    mov ecx, (TERM_HIST_MAX * TERM_HIST_SZ) / 4
    rep stosd

    call term_clear
    mov esi, str_tm_ban1
    mov al, 1
    call term_print
    mov esi, str_tm_ban2
    mov al, 2
    call term_print
    mov esi, str_tm_ban3
    mov al, 0
    call term_print
    popad
    ret

term_clear:
    pushad
    mov edi, TERM_BUF_ADDR
    xor eax, eax
    mov ecx, (TERM_MAX_LINES * TERM_LINE_SZ) / 4
    rep stosd
    mov dword [term_line_cnt], 0
    mov dword [term_scroll_off], 0
    mov dword [term_cur_len], 0
    mov dword [term_cur_col], 0
    mov byte [term_cur_line], 0
    popad
    ret

term_set_attr:
    and al, 7
    mov [term_cur_attr], al
    ret

term_scroll_up:
    pushad
    mov eax, [term_line_cnt]
    mov ebx, [term_rows]
    sub eax, ebx
    jle .done
    mov ecx, [term_scroll_off]
    add ecx, 5
    cmp ecx, eax
    jbe .ok
    mov ecx, eax
.ok:
    mov [term_scroll_off], ecx
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

term_scroll_dn:
    pushad
    mov ecx, [term_scroll_off]
    cmp ecx, 5
    jbe .zero
    sub ecx, 5
    mov [term_scroll_off], ecx
    jmp .d
.zero:
    mov dword [term_scroll_off], 0
.d:
    mov byte [gui_full_dirty], 1
    popad
    ret

; Append line ESI with color AL (0..7) to scrollback (and redir buffer if active)
term_print:
    pushad
    ; If redirection active, append line + LF to TERM_REDIR_BUF
    cmp byte [term_redir_active], 1
    jne .no_redir
    push esi
    push eax
    mov edx, [term_redir_len]
    lea edi, [TERM_REDIR_BUF + edx]
.rd_cp:
    lodsb
    test al, al
    jz .rd_nl
    cmp edx, TERM_REDIR_CAP
    jae .rd_end
    mov [edi], al
    inc edi
    inc edx
    jmp .rd_cp
.rd_nl:
    cmp edx, TERM_REDIR_CAP
    jae .rd_end
    mov byte [edi], 10
    inc edx
.rd_end:
    mov [term_redir_len], edx
    pop eax
    pop esi
.no_redir:
    mov ecx, [term_line_cnt]
    cmp ecx, TERM_MAX_LINES
    jb .write
    ; Scroll up by 1 line
    push esi
    push eax
    mov esi, TERM_BUF_ADDR + TERM_LINE_SZ
    mov edi, TERM_BUF_ADDR
    mov ecx, ((TERM_MAX_LINES - 1) * TERM_LINE_SZ) / 4
    rep movsd
    pop eax
    pop esi
    mov ecx, TERM_MAX_LINES - 1
    mov [term_line_cnt], ecx

.write:
    mov edi, ecx
    imul edi, TERM_LINE_SZ
    add edi, TERM_BUF_ADDR
    and al, 7
    mov [edi], al
    inc edi
    mov edx, TERM_LINE_SZ - 2
.cp:
    lodsb
    test al, al
    jz .end
    mov [edi], al
    inc edi
    dec edx
    jnz .cp
.end:
    mov byte [edi], 0
    inc dword [term_line_cnt]
    mov dword [term_scroll_off], 0
    popad
    ret

; Flush current partial streaming line (if non-empty) to scrollback
term_flush_cur:
    pushad
    cmp dword [term_cur_len], 0
    je .d
    mov ecx, [term_cur_len]
    mov byte [term_cur_line + ecx], 0
    mov esi, term_cur_line
    mov al, [term_cur_attr]
    call term_print
    mov dword [term_cur_len], 0
    mov dword [term_cur_col], 0
    mov byte [term_cur_line], 0
.d:
    popad
    ret

; ANSI/VT100 streaming character output (AL = byte)
term_put_char:
    pushad
    mov bl, [term_esc_state]
    cmp bl, 1
    je .esc_after
    cmp bl, 2
    je .esc_csi
    cmp bl, 3
    je .esc_osc
    cmp bl, 4
    je .esc_osc_esc

    ; Normal state
    cmp al, 27                          ; ESC
    je .start_esc
    cmp al, 13                          ; CR -> reset col
    je .do_cr
    cmp al, 10                          ; LF -> flush line
    je .do_lf
    cmp al, 8                           ; BS
    je .do_bs
    cmp al, 9                           ; TAB
    je .do_tab
    cmp al, 7                           ; BEL
    je .do_bel
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done

    ; Printable char at term_cur_col
    mov ecx, [term_cur_col]
    mov edx, [term_cols]
    cmp edx, TERM_LINE_SZ - 2
    jbe .cw_ok
    mov edx, TERM_LINE_SZ - 2
.cw_ok:
    cmp ecx, edx
    jb .store_ch
    ; Wrap line
    call term_flush_cur
    xor ecx, ecx
.store_ch:
    mov [term_cur_line + ecx], al
    inc ecx
    mov [term_cur_col], ecx
    cmp ecx, [term_cur_len]
    jbe .nul_ch
    mov [term_cur_len], ecx
.nul_ch:
    mov edx, [term_cur_len]
    mov byte [term_cur_line + edx], 0
    jmp .done

.do_cr:
    mov dword [term_cur_col], 0
    jmp .done
.do_lf:
    mov ecx, [term_cur_len]
    mov byte [term_cur_line + ecx], 0
    mov esi, term_cur_line
    mov al, [term_cur_attr]
    call term_print
    mov dword [term_cur_len], 0
    mov dword [term_cur_col], 0
    mov byte [term_cur_line], 0
    jmp .done
.do_bs:
    cmp dword [term_cur_col], 0
    je .done
    dec dword [term_cur_col]
    jmp .done
.do_tab:
    mov eax, [term_cur_col]
    add eax, 8
    and eax, ~7
    mov edx, [term_cols]
    cmp eax, edx
    jbe .tb_ok
    mov eax, edx
.tb_ok:
    mov ecx, [term_cur_col]
.tb_l:
    cmp ecx, eax
    jae .tb_d
    mov byte [term_cur_line + ecx], ' '
    inc ecx
    cmp ecx, [term_cur_len]
    jbe .tb_l
    mov [term_cur_len], ecx
    jmp .tb_l
.tb_d:
    mov [term_cur_col], eax
    mov edx, [term_cur_len]
    mov byte [term_cur_line + edx], 0
    jmp .done
.do_bel:
    mov esi, melody_beep
    call sound_play_melody
    jmp .done

.start_esc:
    mov byte [term_esc_state], 1
    jmp .done
.esc_after:
    cmp al, '['
    jne .ea_osc
    mov byte [term_esc_state], 2
    mov dword [term_csi_len], 0
    mov byte [term_csi_buf], 0
    jmp .done
.ea_osc:
    cmp al, ']'
    jne .ea_rst
    mov byte [term_esc_state], 3
    jmp .done
.ea_rst:
    mov byte [term_esc_state], 0
    jmp .done

.esc_osc:
    cmp al, 7                           ; BEL ends OSC
    je .ea_rst
    cmp al, 27
    jne .done
    mov byte [term_esc_state], 4
    jmp .done
.esc_osc_esc:
    mov byte [term_esc_state], 0
    jmp .done

.esc_csi:
    ; Final byte in 0x40..0x7E
    cmp al, 0x40
    jb .csi_acc
    cmp al, 0x7E
    ja .csi_acc
    mov byte [term_esc_state], 0
    mov ecx, [term_csi_len]
    mov byte [term_csi_buf + ecx], 0
    cmp al, 'm'
    je .csi_sgr
    cmp al, 'J'
    je .csi_ed
    cmp al, 'K'
    je .csi_el
    cmp al, 'H'
    je .csi_home
    cmp al, 'C'
    je .csi_right
    cmp al, 'D'
    je .csi_left
    jmp .done
.csi_acc:
    mov ecx, [term_csi_len]
    cmp ecx, 30
    jae .done
    mov [term_csi_buf + ecx], al
    inc ecx
    mov [term_csi_len], ecx
    jmp .done

.csi_ed:
    cmp byte [term_csi_buf], '2'
    jne .done
    call term_clear
    jmp .done
.csi_el:
    mov ecx, [term_cur_col]
    mov [term_cur_len], ecx
    mov byte [term_cur_line + ecx], 0
    jmp .done
.csi_home:
    mov dword [term_cur_col], 0
    jmp .done
.csi_right:
    mov eax, [term_cur_col]
    inc eax
    cmp eax, [term_cols]
    jae .done
    mov [term_cur_col], eax
    jmp .done
.csi_left:
    cmp dword [term_cur_col], 0
    je .done
    dec dword [term_cur_col]
    jmp .done

.csi_sgr:
    ; Parse semicolon-separated SGR numeric params
    mov esi, term_csi_buf
    cmp byte [esi], 0
    jne .sgr_l
    mov byte [term_cur_attr], 0
    jmp .done
.sgr_l:
    xor eax, eax
    xor ebx, ebx
.sgr_d:
    mov cl, [esi]
    cmp cl, '0'
    jb .sgr_apply
    cmp cl, '9'
    ja .sgr_apply
    imul eax, 10
    sub cl, '0'
    movzx ecx, cl
    add eax, ecx
    inc ebx
    inc esi
    jmp .sgr_d
.sgr_apply:
    cmp eax, 0
    jne .sg1
    mov byte [term_cur_attr], 0
    jmp .sg_nx
.sg1:
    cmp eax, 30
    jb .sg_nx
    cmp eax, 37
    jbe .sg_fg
    cmp eax, 90
    jb .sg_nx
    cmp eax, 97
    ja .sg_nx
    sub eax, 60
.sg_fg:
    sub eax, 30
    movzx eax, al
    mov al, [term_ansi_map + eax]
    mov [term_cur_attr], al
.sg_nx:
    cmp byte [esi], ';'
    jne .done
    inc esi
    jmp .sgr_l
.done:
    popad
    ret

; Live repaint during blocking probes / transfers
term_live_flush:
    pushad
    call gui_render_scene
    call gfx_present_full
    popad
    ret

; ----------------------------------------------------------------------------
; Command History Ring (16 x 128 bytes at TERM_HIST_ADDR)
; ----------------------------------------------------------------------------
term_hist_push:
    pushad
    cmp byte [esi], 0
    je .done
    mov ecx, [term_hist_cnt]
    cmp ecx, TERM_HIST_MAX
    jb .put
    ; Shift older entries down
    push esi
    mov esi, TERM_HIST_ADDR + TERM_HIST_SZ
    mov edi, TERM_HIST_ADDR
    mov ecx, ((TERM_HIST_MAX - 1) * TERM_HIST_SZ) / 4
    rep movsd
    pop esi
    mov ecx, TERM_HIST_MAX - 1
    mov [term_hist_cnt], ecx
.put:
    imul edi, ecx, TERM_HIST_SZ
    add edi, TERM_HIST_ADDR
    mov ecx, TERM_IN_MAX
.cp:
    lodsb
    test al, al
    jz .end
    mov [edi], al
    inc edi
    dec ecx
    jnz .cp
.end:
    mov byte [edi], 0
    inc dword [term_hist_cnt]
    mov eax, [term_hist_cnt]
    mov [term_hist_pos], eax
.done:
    popad
    ret

term_hist_load_cur:
    pushad
    mov eax, [term_hist_pos]
    cmp eax, [term_hist_cnt]
    jae .clr
    imul esi, eax, TERM_HIST_SZ
    add esi, TERM_HIST_ADDR
    mov edi, term_in_buf
    xor ecx, ecx
.cp:
    lodsb
    mov [edi], al
    inc edi
    test al, al
    jz .done
    inc ecx
    jmp .cp
.clr:
    mov byte [term_in_buf], 0
    xor ecx, ecx
.done:
    mov [term_in_len], ecx
    mov [term_in_cur], ecx
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; Tab Completion (word 1 = command name, later words = HackFS files / hosts)
; ----------------------------------------------------------------------------
term_tab_complete:
    pushad
    ; Locate start of current word (last space before term_in_cur)
    mov eax, [term_in_len]
    test eax, eax
    jz .done
    mov ebx, eax
.fw:
    test ebx, ebx
    jz .word_start
    cmp byte [term_in_buf + ebx - 1], ' '
    je .word_start
    dec ebx
    jmp .fw
.word_start:
    lea esi, [term_in_buf + ebx]       ; prefix ptr
    mov ecx, eax
    sub ecx, ebx                        ; prefix len
    test ecx, ecx
    jz .done
    mov [tc_pfx_ptr], esi
    mov [tc_pfx_len], ecx
    mov [tc_word_off], ebx

    test ebx, ebx
    jnz .match_files_or_hosts

    ; Match command table names
    mov edx, term_cmd_table
.ct_l:
    mov edi, [edx]
    test edi, edi
    jz .done
    call tc_prefix_ci
    jc .tc_apply
    add edx, 12
    jmp .ct_l

.match_files_or_hosts:
    ; Match HackFS directory entries first
    cmp byte [fs_mounted], 1
    jne .match_hosts
    xor edx, edx
.fs_l:
    cmp edx, FS_MAX_FILES
    jae .match_hosts
    imul edi, edx, FS_ENTRY_SZ
    add edi, FS_DIR_BUF
    cmp byte [edi + FSE_FLAGS], 0
    je .fs_nx
    call tc_prefix_ci
    jc .tc_apply
.fs_nx:
    inc edx
    jmp .fs_l

.match_hosts:
    xor edx, edx
.hs_l:
    cmp edx, SSH_MAX_HOSTS
    jae .done
    imul edi, edx, SSH_HOST_ENTRY_SZ
    add edi, SSH_HOSTS_BUF
    cmp byte [edi], 1
    jne .hs_nx
    inc edi
    call tc_prefix_ci
    jc .tc_apply
.hs_nx:
    inc edx
    jmp .hs_l

.tc_apply:
    ; Replace suffix from tc_word_off with matched EDI
    mov ebx, [tc_word_off]
    lea esi, [edi]
    lea edi, [term_in_buf + ebx]
.acp:
    lodsb
    test al, al
    jz .ad
    cmp ebx, TERM_IN_MAX - 1
    jae .ad
    mov [edi], al
    inc edi
    inc ebx
    jmp .acp
.ad:
    mov byte [edi], 0
    mov [term_in_len], ebx
    mov [term_in_cur], ebx
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Case-insensitive prefix match: [tc_pfx_ptr]/[tc_pfx_len] vs NUL-term EDI -> CF=1
tc_prefix_ci:
    push eax
    push ebx
    push ecx
    push esi
    push edi
    mov esi, [tc_pfx_ptr]
    mov ecx, [tc_pfx_len]
.l:
    test ecx, ecx
    jz .yes
    mov al, [esi]
    mov bl, [edi]
    test bl, bl
    jz .no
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
    jne .no
    inc esi
    inc edi
    dec ecx
    jmp .l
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

; ----------------------------------------------------------------------------
; Mouse Click Handler (Status Bar buttons & Scrollbar)
; ----------------------------------------------------------------------------
term_handle_click:
    pushad
    ; Check bottom status bar (y >= cli_h - TERM_STATUS_H)
    mov ecx, [cli_h]
    sub ecx, TERM_STATUS_H
    cmp ebx, ecx
    jl .chk_scrollbar

    ; Button hitboxes relative to right edge of status bar:
    ;   [Clr]  : [w-48 .. w-4)
    ;   [Dn]   : [w-88 .. w-52)
    ;   [Up]   : [w-128 .. w-92)
    ;   [Disc] : [w-184 .. w-132) (only when SSH active)
    mov edx, [cli_w]
    sub edx, eax                        ; dist from right edge
    cmp edx, 4
    jb .done
    cmp edx, 48
    jbe .btn_clr
    cmp edx, 52
    jb .done
    cmp edx, 88
    jbe .btn_dn
    cmp edx, 92
    jb .done
    cmp edx, 128
    jbe .btn_up
    cmp byte [ssh_tcp_open], 1
    jne .done
    cmp edx, 132
    jb .done
    cmp edx, 184
    jbe .btn_disc
    jmp .done

.btn_clr:
    call term_clear
    mov byte [gui_full_dirty], 1
    jmp .done
.btn_dn:
    call term_scroll_dn
    jmp .done
.btn_up:
    call term_scroll_up
    jmp .done
.btn_disc:
    call ssh_disconnect
    mov esi, str_ssh_closed
    mov al, 3
    call term_print
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_scrollbar:
    mov edx, [cli_w]
    sub edx, 10
    cmp eax, edx
    jl .done
    shr ecx, 1
    cmp ebx, ecx
    jl .btn_up
    jmp .btn_dn
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Keyboard Input Handler (Password Mode, SSH Shell Mode, Local Line Editor)
; ----------------------------------------------------------------------------
term_handle_key:
    pushad
    ; 1. If live SSH interactive shell -> forward straight to SSH
    cmp byte [ssh_state], SSH_ST_SHELL
    jne .chk_pw
    call ssh_shell_send_key
    jmp .done

    ; 2. Masked password prompt mode
.chk_pw:
    cmp byte [term_pw_mode], 1
    je .pw_key

    ; 3. Local shell shortcuts & line editing
    cmp al, 0x03                        ; Ctrl+C -> copy input (or cancel line)
    je .ctrl_c
    cmp al, 0x18                        ; Ctrl+X -> cut input to clipboard
    je .ctrl_x
    cmp al, 0x16                        ; Ctrl+V -> paste clipboard into input
    je .ctrl_v
    cmp al, 0x01                        ; Ctrl+A -> cursor to start
    je .cur_home
    cmp al, 0x0C                        ; Ctrl+L -> clear screen
    je .ctrl_l
    cmp al, 0x15                        ; Ctrl+U -> clear input
    je .ctrl_u
    cmp al, 9                           ; Tab -> autocomplete
    je .tab
    cmp al, 8                           ; Backspace
    je .bs
    cmp al, 0x86                        ; Delete
    je .del
    cmp al, 10                          ; Enter
    je .exec
    cmp al, 0x81                        ; Left Arrow
    je .cur_l
    cmp al, 0x82                        ; Right Arrow
    je .cur_r
    cmp al, 0x89                        ; Home
    je .cur_home
    cmp al, 0x8A                        ; End
    je .cur_end
    cmp al, 0x83                        ; Up Arrow (history prev)
    je .hist_prev
    cmp al, 0x84                        ; Down Arrow (history next)
    je .hist_next
    cmp al, 0x87                        ; Page Up (scrollback up)
    je .pgup
    cmp al, 0x88                        ; Page Down (scrollback down)
    je .pgdn
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done

    ; Insert char at term_in_cur
    mov ecx, [term_in_len]
    cmp ecx, TERM_IN_MAX - 1
    jae .done
    mov ebx, [term_in_cur]
    cmp ebx, ecx
    je .append_ch
    ; Shift tail right by 1
    push eax
    mov edx, ecx
.shr_l:
    mov al, [term_in_buf + edx - 1]
    mov [term_in_buf + edx], al
    dec edx
    cmp edx, ebx
    ja .shr_l
    pop eax
.append_ch:
    mov [term_in_buf + ebx], al
    inc ebx
    inc ecx
    mov byte [term_in_buf + ecx], 0
    mov [term_in_cur], ebx
    mov [term_in_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done

.pw_key:
    cmp al, 27                          ; Esc cancels
    je .pw_cancel
    cmp al, 0x03                        ; Ctrl+C cancels
    je .pw_cancel
    cmp al, 10                          ; Enter launches pending SSH action
    je .pw_submit
    mov edi, term_pw_buf
    mov ebx, term_pw_len
    xor edx, edx
    mov ecx, 63
    mov esi, UI_LF_NOSPACE
    call ui_line_key
    jmp .done
.pw_cancel:
    mov byte [term_pw_mode], 0
    mov byte [term_pw_action], 0
    mov byte [term_pw_buf], 0
    mov dword [term_pw_len], 0
    mov esi, str_tm_cancel
    mov al, 3
    call term_print
    mov byte [gui_full_dirty], 1
    jmp .done
.pw_submit:
    mov byte [term_pw_mode], 0
    mov byte [gui_full_dirty], 1
    call term_live_flush
    call ssh_exec_pending_action
    mov byte [term_pw_buf], 0
    mov dword [term_pw_len], 0
    mov byte [term_pw_action], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.ctrl_c:
    cmp dword [term_in_len], 0
    je .cc_chk_kbd
    mov esi, term_in_buf
    call sys_clip_copy_z
.cc_chk_kbd:
    ; Right-click Edit->Copy invokes 0x03 with kbd_last_mods == 0: do NOT wipe input!
    test byte [kbd_last_mods], KMOD_CTRL
    jz .done
.cc_cancel:
    mov byte [term_in_buf], 0
    mov dword [term_in_len], 0
    mov dword [term_in_cur], 0
    mov esi, str_tm_caret_c
    mov al, 3
    call term_print
    mov byte [gui_full_dirty], 1
    jmp .done
.ctrl_x:
    mov esi, term_in_buf
    call sys_clip_copy_z
    call term_clear_input
    mov byte [gui_full_dirty], 1
    jmp .done
.ctrl_v:
    mov edi, term_in_buf
    mov ebx, term_in_len
    mov edx, term_in_cur
    mov ecx, TERM_IN_MAX - 1
    xor eax, eax
    call sys_clip_paste_at
    jmp .done
.ctrl_l:
    call term_clear
    mov byte [gui_full_dirty], 1
    jmp .done
.ctrl_u:
    call term_clear_input
    mov byte [gui_full_dirty], 1
    jmp .done
.tab:
    call term_tab_complete
    jmp .done
.pgup:
    call term_scroll_up
    jmp .done
.pgdn:
    call term_scroll_dn
    jmp .done
.cur_l:
    cmp dword [term_in_cur], 0
    je .done
    dec dword [term_in_cur]
    mov byte [gui_full_dirty], 1
    jmp .done
.cur_r:
    mov eax, [term_in_cur]
    cmp eax, [term_in_len]
    jae .done
    inc dword [term_in_cur]
    mov byte [gui_full_dirty], 1
    jmp .done
.cur_home:
    mov dword [term_in_cur], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.cur_end:
    mov eax, [term_in_len]
    mov [term_in_cur], eax
    mov byte [gui_full_dirty], 1
    jmp .done
.bs:
    mov ebx, [term_in_cur]
    test ebx, ebx
    jz .done
    mov ecx, [term_in_len]
    dec ebx
    mov [term_in_cur], ebx
    jmp .del_at_ebx
.del:
    mov ebx, [term_in_cur]
    mov ecx, [term_in_len]
    cmp ebx, ecx
    jae .done
.del_at_ebx:
    mov edx, ebx
.shl_l:
    mov al, [term_in_buf + edx + 1]
    mov [term_in_buf + edx], al
    inc edx
    cmp edx, ecx
    jb .shl_l
    dec ecx
    mov [term_in_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done

.hist_prev:
    cmp dword [term_hist_cnt], 0
    je .done
    cmp dword [term_hist_pos], 0
    je .done
    dec dword [term_hist_pos]
    call term_hist_load_cur
    jmp .done
.hist_next:
    mov eax, [term_hist_pos]
    cmp eax, [term_hist_cnt]
    jae .done
    inc eax
    mov [term_hist_pos], eax
    call term_hist_load_cur
    jmp .done

.exec:
    ; Echo prompt + command
    mov edi, term_tmp_line
    mov esi, str_tm_prompt
    call copy_z_adv
    mov esi, term_in_buf
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 1
    call term_print

    cmp dword [term_in_len], 0
    je .clr_in
    mov esi, term_in_buf
    mov edi, term_last_cmd
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_in_buf
    call term_hist_push

    call term_dispatch

.clr_in:
    mov byte [term_in_buf], 0
    mov dword [term_in_len], 0
    mov dword [term_in_cur], 0
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

term_clear_input:
    mov byte [term_in_buf], 0
    mov dword [term_in_len], 0
    mov dword [term_in_cur], 0
    ret

; ----------------------------------------------------------------------------
; Command Dispatcher with Output Redirection (> and >>)
; ----------------------------------------------------------------------------
term_dispatch:
    pushad
    mov byte [term_redir_active], 0
    mov byte [term_redir_append], 0
    mov dword [term_redir_len], 0
    mov byte [term_redir_file], 0

    ; Copy term_in_buf -> term_cmd_work and check for trailing > or >>
    mov esi, term_in_buf
    mov edi, term_cmd_work
    call copy_z_adv
    mov byte [edi], 0

    ; Skip '>' redirection for `js <expr>` so => / > / >= stay inside JS expression!
    mov esi, term_cmd_work
    mov edi, str_js_cmd_pfx
    call web_str_prefix_ci
    jc .no_gt

    ; Scan for '>'
    mov esi, term_cmd_work
.scan_gt:
    mov al, [esi]
    test al, al
    jz .no_gt
    cmp al, '>'
    je .found_gt
    inc esi
    jmp .scan_gt
.found_gt:
    mov byte [esi], 0
    inc esi
    cmp byte [esi], '>'
    jne .gt_ovw
    mov byte [term_redir_append], 1
    inc esi
.gt_ovw:
    cmp byte [esi], ' '
    jne .gt_fn
    inc esi
    jmp .gt_ovw
.gt_fn:
    cmp byte [esi], 0
    je .no_gt
    mov edi, term_redir_file
    mov ecx, 31
.gf_cp:
    lodsb
    test al, al
    jz .gf_d
    cmp al, ' '
    je .gf_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .gf_cp
.gf_d:
    mov byte [edi], 0
    ; Preload existing file if >> append
    cmp byte [term_redir_append], 1
    jne .arm_gt
    cmp byte [fs_mounted], 1
    jne .arm_gt
    mov esi, term_redir_file
    mov edi, TERM_REDIR_BUF
    mov ecx, TERM_REDIR_CAP
    call fs_read_file
    jnc .arm_gt
    mov [term_redir_len], eax
.arm_gt:
    mov byte [term_redir_active], 1
    ; Trim trailing spaces on term_cmd_work
    mov esi, term_cmd_work
    call str_len
.trim_w:
    test eax, eax
    jz .no_gt
    cmp byte [term_cmd_work + eax - 1], ' '
    jne .no_gt
    dec eax
    mov byte [term_cmd_work + eax], 0
    jmp .trim_w

.no_gt:
    mov esi, term_cmd_work
.skip_sp:
    cmp byte [esi], ' '
    jne .got_cmd
    inc esi
    jmp .skip_sp
.got_cmd:
    cmp byte [esi], 0
    je .finish_redir
    mov [term_arg_ptr], esi
.find_sp:
    mov al, [esi]
    test al, al
    jz .no_arg
    cmp al, ' '
    je .got_sp
    inc esi
    jmp .find_sp
.got_sp:
    inc esi
    cmp byte [esi], ' '
    je .got_sp
    mov [term_arg_ptr], esi
    jmp .search
.no_arg:
    mov dword [term_arg_ptr], str_empty

.search:
    mov ebx, term_cmd_table
.tbl_loop:
    mov edi, [ebx + 0]
    test edi, edi
    jz .unknown
    mov esi, term_cmd_work
.sk2:
    cmp byte [esi], ' '
    jne .cmp_start
    inc esi
    jmp .sk2
.cmp_start:
    call str_icmp_eq
    jnc .next_cmd
    mov esi, [term_arg_ptr]
    call [ebx + 4]
    jmp .finish_redir
.next_cmd:
    add ebx, 12
    jmp .tbl_loop

.unknown:
    ; Try executing an installed hpkg package by name before failing
    mov esi, term_cmd_work
.up_sk:
    cmp byte [esi], ' '
    jne .up_cp
    inc esi
    jmp .up_sk
.up_cp:
    mov edi, term_tmp_name
    mov ecx, 23
.up_cl:
    lodsb
    test al, al
    jz .up_cd
    cmp al, ' '
    je .up_cd
    mov [edi], al
    inc edi
    dec ecx
    jnz .up_cl
.up_cd:
    mov byte [edi], 0
    mov esi, term_tmp_name
    mov edi, [term_arg_ptr]
    call pkg_try_exec_cmd
    jc .finish_redir
    mov esi, str_tm_unk
    mov al, 4
    call term_print

.finish_redir:
    cmp byte [term_redir_active], 1
    jne .done
    ; Only flush immediately if we did NOT defer into password prompt!
    cmp byte [term_pw_mode], 1
    je .done
    call term_flush_redir
.done:
    popad
    ret

term_flush_redir:
    pushad
    cmp byte [term_redir_active], 1
    jne .d
    mov byte [term_redir_active], 0
    cmp byte [fs_mounted], 1
    jne .nofs
    mov esi, term_redir_file
    mov edx, TERM_REDIR_BUF
    mov ecx, [term_redir_len]
    mov bl, 1
    call fs_write_file
    jnc .nofs
    jmp .d
.nofs:
    mov esi, str_wr_err
    mov al, 4
    call term_print
.d:
    popad
    ret

; ============================================================================
; SSH / SCP / SFTP / Hosts Commands
; ============================================================================
; Helper: parse target "[user@]host[:port]" from ESI -> ssh_p_user, ssh_p_host, ssh_p_port
; Resolves saved alias from SSH_HOSTS_BUF if present.
ssh_parse_target:
    pushad
    mov byte [ssh_p_user], 0
    mov byte [ssh_p_host], 0
    mov word [ssh_p_port], 22
    ; Check if explicit port override was already set via -p/-P
    cmp word [ssh_opt_port], 0
    je .no_ov
    mov ax, [ssh_opt_port]
    mov [ssh_p_port], ax
.no_ov:
    ; Copy token (stops at NUL, space, or ':') into ssh_p_raw
    mov edi, ssh_p_raw
    mov ecx, 94
.cp_raw:
    lodsb
    test al, al
    jz .cr_d
    cmp al, ' '
    je .cr_d
    mov [edi], al
    inc edi
    dec ecx
    jnz .cp_raw
.cr_d:
    mov byte [edi], 0

    ; Check if token (without '@') matches a saved host alias
    mov esi, ssh_p_raw
    call ssh_lookup_host
    jnc .parse_raw
    mov esi, edi
    mov edi, ssh_p_raw
    call copy_z_lim64

.parse_raw:
    mov esi, ssh_p_raw
    ; Scan for '@'
.fa:
    lodsb
    test al, al
    jz .no_at
    cmp al, '@'
    jne .fa
    ; Found '@' -> user is before '@'
    mov edx, esi
    dec edx
    mov byte [edx], 0
    push esi
    mov esi, ssh_p_raw
    mov edi, ssh_p_user
    call copy_z_lim32
    pop esi
    jmp .parse_hp
.no_at:
    ; Default user = "root"
    mov edi, ssh_p_user
    mov esi, str_ssh_def_user
    call copy_z_lim32
    mov esi, ssh_p_raw
.parse_hp:
    mov edi, ssh_p_host
    mov ecx, 60
.hp_l:
    lodsb
    test al, al
    jz .hp_d
    cmp al, ':'
    je .hp_port
    mov [edi], al
    inc edi
    dec ecx
    jnz .hp_l
.hp_d:
    mov byte [edi], 0
    jmp .done
.hp_port:
    mov byte [edi], 0
    xor eax, eax
.pp:
    mov bl, [esi]
    cmp bl, '0'
    jb .pp_d
    cmp bl, '9'
    ja .pp_d
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .pp
.pp_d:
    test eax, eax
    jz .done
    mov [ssh_p_port], ax
.done:
    popad
    ret

; Helper: read optional "-p <port>" or "-P <port>" from ESI, advance ESI past it
ssh_parse_port_flag:
    mov word [ssh_opt_port], 0
.sk0:
    cmp byte [esi], ' '
    jne .chk
    inc esi
    jmp .sk0
.chk:
    cmp byte [esi], '-'
    jne .done
    mov al, [esi + 1]
    cmp al, 'p'
    je .got_p
    cmp al, 'P'
    jne .done
.got_p:
    cmp byte [esi + 2], ' '
    jne .done
    add esi, 3
.sk1:
    cmp byte [esi], ' '
    jne .num
    inc esi
    jmp .sk1
.num:
    xor eax, eax
.nl:
    mov bl, [esi]
    cmp bl, '0'
    jb .nd
    cmp bl, '9'
    ja .nd
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .nl
.nd:
    mov [ssh_opt_port], ax
.sk2:
    cmp byte [esi], ' '
    jne .done
    inc esi
    jmp .sk2
.done:
    ret

; Helper: copy next whitespace-delimited token from ESI -> EDI (max ECX)
term_next_tok:
    push eax
    push ecx
.sk:
    cmp byte [esi], ' '
    jne .cp
    inc esi
    jmp .sk
.cp:
    lodsb
    test al, al
    jz .end_nul
    cmp al, ' '
    je .end_sp
    test ecx, ecx
    jz .cp
    mov [edi], al
    inc edi
    dec ecx
    jmp .cp
.end_nul:
    dec esi
.end_sp:
    mov byte [edi], 0
    pop ecx
    pop eax
    ret

; Prompt user for password (masked) before executing BL action code
term_arm_password:
    mov [term_pw_action], bl
    mov byte [term_pw_mode], 1
    mov byte [term_pw_buf], 0
    mov dword [term_pw_len], 0
    mov byte [gui_full_dirty], 1
    ret

; Execute queued SSH/SCP/SFTP action after password submitted
ssh_exec_pending_action:
    pushad
    mov esi, ssh_p_host
    call net_parse_ipv4
    jc .got_ip
    mov esi, ssh_p_host
    call net_dns_resolve
    jnc .err_dns
.got_ip:
    mov [ssh_pend_ip], eax
    mov esi, str_ssh_connecting
    mov al, 1
    call term_print
    call term_live_flush

    mov eax, [ssh_pend_ip]
    mov bx, [ssh_p_port]
    mov esi, ssh_p_host
    mov edi, ssh_p_user
    mov edx, term_pw_buf
    call ssh_connect
    jnc .err_conn

    mov al, [term_pw_action]
    cmp al, TERM_PW_SSH_SHELL
    je .do_shell
    cmp al, TERM_PW_SSH_EXEC
    je .do_exec
    cmp al, TERM_PW_SCP_PUT
    je .do_scp_put
    cmp al, TERM_PW_SCP_GET
    je .do_scp_get
    cmp al, TERM_PW_SFTP_LS
    je .do_sftp_ls
    cmp al, TERM_PW_SFTP_GET
    je .do_sftp_get
    cmp al, TERM_PW_SFTP_PUT
    je .do_sftp_put
    cmp al, TERM_PW_SFTP_RM
    je .do_sftp_rm
    call ssh_disconnect
    jmp .done

.do_shell:
    call ssh_start_shell
    jnc .err_conn
    mov esi, str_ssh_sh_ok
    mov al, 2
    call term_print
    jmp .done

.do_exec:
    mov esi, ssh_p_arg1
    call ssh_run_exec
    call term_flush_redir
    jmp .done

.do_scp_put:
    call sftp_open
    jnc .scp_put_fb
    mov esi, ssh_p_arg1
    mov edx, ssh_p_arg2
    call sftp_put
    call ssh_disconnect
    jmp .done
.scp_put_fb:
    mov esi, str_scp_fallback
    mov al, 3
    call term_print
    mov esi, ssh_p_arg1
    mov edx, ssh_p_arg2
    call scp_put_legacy
    call ssh_disconnect
    jmp .done

.do_scp_get:
    call sftp_open
    jnc .scp_get_fb
    mov esi, ssh_p_arg1
    mov edx, ssh_p_arg2
    call sftp_get
    call ssh_disconnect
    jmp .done
.scp_get_fb:
    mov esi, str_scp_fallback
    mov al, 3
    call term_print
    mov esi, ssh_p_arg1
    mov edx, ssh_p_arg2
    call scp_get_legacy
    call ssh_disconnect
    jmp .done

.do_sftp_ls:
    call sftp_open
    jnc .err_sftp
    mov esi, ssh_p_arg1
    call sftp_ls
    call ssh_disconnect
    jmp .done
.do_sftp_get:
    call sftp_open
    jnc .err_sftp
    mov esi, ssh_p_arg1
    mov edx, ssh_p_arg2
    call sftp_get
    call ssh_disconnect
    jmp .done
.do_sftp_put:
    call sftp_open
    jnc .err_sftp
    mov esi, ssh_p_arg1
    mov edx, ssh_p_arg2
    call sftp_put
    call ssh_disconnect
    jmp .done
.do_sftp_rm:
    call sftp_open
    jnc .err_sftp
    mov esi, ssh_p_arg1
    call sftp_rm
    call ssh_disconnect
    jmp .done

.err_dns:
    mov esi, str_ns_fail
    mov al, 4
    call term_print
    jmp .flush_r
.err_sftp:
    call ssh_disconnect
    mov esi, str_sftp_fail
    mov al, 4
    call term_print
    jmp .flush_r
.err_conn:
    mov esi, [ssh_err_ptr]
    mov al, 4
    call term_print
.flush_r:
    call term_flush_redir
.done:
    popad
    ret

cmd_ssh:
    cmp byte [esi], 0
    je .show_status
    call ssh_parse_port_flag
    mov edi, ssh_p_tok1
    mov ecx, 94
    call term_next_tok
    cmp byte [ssh_p_tok1], 0
    je .usage
    ; Copy optional remote command into ssh_p_arg1
    mov edi, ssh_p_arg1
.skc:
    cmp byte [esi], ' '
    jne .cpc
    inc esi
    jmp .skc
.cpc:
    call copy_z_lim120
    push esi
    mov esi, ssh_p_tok1
    call ssh_parse_target
    pop esi
    cmp byte [ssh_p_arg1], 0
    je .arm_sh
    mov bl, TERM_PW_SSH_EXEC
    call term_arm_password
    ret
.arm_sh:
    mov bl, TERM_PW_SSH_SHELL
    call term_arm_password
    ret
.show_status:
    mov esi, str_ssh_st_ok
    mov al, 2
    cmp byte [ssh_selftest_ok], 1
    je .st_p
    mov esi, str_ssh_st_no
    mov al, 4
.st_p:
    call term_print
.usage:
    mov esi, str_ssh_usage
    mov al, 3
    call term_print
    ret

; Split "<target>[:<port>]:<path>" -> ssh_p_tok1 = target, ssh_p_tok2 = path
; Returns CF=1 if ':' found (remote spec)
ssh_split_remote_spec:
    push eax
    push ebx
    push ecx
    push edx
    push esi
    push edi
    mov ebx, esi
.sc:
    lodsb
    test al, al
    jz .local
    cmp al, ':'
    jne .sc
    ; Copy target before ':'
    mov edx, esi
    dec edx
    push esi
    mov esi, ebx
    mov edi, ssh_p_tok1
.ct:
    cmp esi, edx
    jae .ctd
    mov al, [esi]
    mov [edi], al
    inc esi
    inc edi
    jmp .ct
.ctd:
    mov byte [edi], 0
    pop esi
    ; Check optional ":<port>:/path"
    mov edi, ssh_p_tok2
    call copy_z_lim120
    ; If ssh_p_tok2 starts with decimal digits followed by ':', treat as port
    mov esi, ssh_p_tok2
    xor eax, eax
    xor ecx, ecx
.sp_p:
    mov bl, [esi]
    cmp bl, '0'
    jb .sp_end
    cmp bl, '9'
    ja .sp_end
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc ecx
    inc esi
    jmp .sp_p
.sp_end:
    test ecx, ecx
    jz .sp_ok
    cmp byte [esi], ':'
    jne .sp_ok
    cmp word [ssh_opt_port], 0
    jne .sp_shift
    mov [ssh_opt_port], ax
.sp_shift:
    inc esi
    mov edi, ssh_p_tok2
.sp_cp:
    lodsb
    mov [edi], al
    inc edi
    test al, al
    jnz .sp_cp
.sp_ok:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    stc
    ret
.local:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    clc
    ret

cmd_scp:
    call ssh_parse_port_flag
    mov edi, scp_a1
    mov ecx, 94
    call term_next_tok
    mov edi, scp_a2
    mov ecx, 94
    call term_next_tok
    mov edi, scp_a3
    mov ecx, 94
    call term_next_tok

    cmp byte [scp_a1], 0
    je .usage
    cmp byte [scp_a2], 0
    je .usage

    ; Check "scp put <local> <target:remote>"
    mov esi, scp_a1
    mov edi, str_ws_put
    call str_icmp_eq
    jc .do_put_kw
    ; Check "scp get <target:remote> [local]"
    mov esi, scp_a1
    mov edi, str_ws_get
    call str_icmp_eq
    jc .do_get_kw

    ; Auto-detect upload vs download by ':'
    mov esi, scp_a1
    call ssh_split_remote_spec
    jc .auto_get
    mov esi, scp_a2
    call ssh_split_remote_spec
    jc .auto_put
    jmp .usage

.do_put_kw:
    mov esi, scp_a2
    mov edi, ssh_p_arg1
    call copy_z_lim64
    mov esi, scp_a3
    call ssh_split_remote_spec
    jnc .usage
    jmp .arm_put
.do_get_kw:
    mov esi, scp_a2
    call ssh_split_remote_spec
    jnc .usage
    mov esi, scp_a3
    cmp byte [esi], 0
    jne .gk_loc
    mov esi, ssh_p_tok2
    call ssh_basename_to_arg2
    jmp .arm_get
.gk_loc:
    mov edi, ssh_p_arg2
    call copy_z_lim64
    jmp .arm_get

.auto_put:
    mov esi, scp_a1
    mov edi, ssh_p_arg1
    call copy_z_lim64
.arm_put:
    mov esi, ssh_p_tok2
    mov edi, ssh_p_arg2
    call copy_z_lim120
    mov esi, ssh_p_tok1
    call ssh_parse_target
    mov bl, TERM_PW_SCP_PUT
    call term_arm_password
    ret

.auto_get:
    mov esi, scp_a2
    cmp byte [esi], 0
    jne .ag_loc
    mov esi, ssh_p_tok2
    call ssh_basename_to_arg2
    jmp .arm_get
.ag_loc:
    mov edi, ssh_p_arg2
    call copy_z_lim64
.arm_get:
    mov esi, ssh_p_tok2
    mov edi, ssh_p_arg1
    call copy_z_lim120
    mov esi, ssh_p_tok1
    call ssh_parse_target
    mov bl, TERM_PW_SCP_GET
    call term_arm_password
    ret

.usage:
    mov esi, str_scp_usage
    mov al, 3
    call term_print
    ret

ssh_basename_to_arg2:
    pushad
    mov ebx, esi
.f:
    lodsb
    test al, al
    jz .cp
    cmp al, '/'
    jne .f
    mov ebx, esi
    jmp .f
.cp:
    mov esi, ebx
    mov edi, ssh_p_arg2
    call copy_z_lim32
    popad
    ret

cmd_sftp:
    call ssh_parse_port_flag
    mov edi, scp_a1                     ; subcmd: ls/get/put/rm
    mov ecx, 16
    call term_next_tok
    mov edi, scp_a2                     ; target or target:path
    mov ecx, 94
    call term_next_tok
    mov edi, scp_a3                     ; optional local file
    mov ecx, 94
    call term_next_tok

    cmp byte [scp_a1], 0
    je .usage
    cmp byte [scp_a2], 0
    je .usage

    mov esi, scp_a1
    mov edi, str_ws_ls
    call str_icmp_eq
    jc .do_ls
    mov esi, scp_a1
    mov edi, str_ws_get
    call str_icmp_eq
    jc .do_get
    mov esi, scp_a1
    mov edi, str_ws_put
    call str_icmp_eq
    jc .do_put
    mov esi, scp_a1
    mov edi, str_ws_rm
    call str_icmp_eq
    jc .do_rm
    jmp .usage

.do_ls:
    mov esi, scp_a2
    call ssh_split_remote_spec
    jc .ls_hp
    mov esi, scp_a2
    call ssh_parse_target
    mov edi, ssh_p_arg1
    mov byte [edi], '.'
    mov byte [edi + 1], 0
    jmp .ls_go
.ls_hp:
    mov esi, ssh_p_tok1
    call ssh_parse_target
    mov esi, ssh_p_tok2
    mov edi, ssh_p_arg1
    call copy_z_lim120
.ls_go:
    mov bl, TERM_PW_SFTP_LS
    call term_arm_password
    ret
.do_get:
    mov esi, scp_a2
    call ssh_split_remote_spec
    jnc .usage
    mov esi, ssh_p_tok2
    mov edi, ssh_p_arg1
    call copy_z_lim120
    cmp byte [scp_a3], 0
    jne .sg_l
    mov esi, ssh_p_tok2
    call ssh_basename_to_arg2
    jmp .sg_go
.sg_l:
    mov esi, scp_a3
    mov edi, ssh_p_arg2
    call copy_z_lim32
.sg_go:
    mov esi, ssh_p_tok1
    call ssh_parse_target
    mov bl, TERM_PW_SFTP_GET
    call term_arm_password
    ret
.do_put:
    mov esi, scp_a2
    mov edi, ssh_p_arg1
    call copy_z_lim32
    mov esi, scp_a3
    call ssh_split_remote_spec
    jnc .usage
    mov esi, ssh_p_tok2
    mov edi, ssh_p_arg2
    call copy_z_lim120
    mov esi, ssh_p_tok1
    call ssh_parse_target
    mov bl, TERM_PW_SFTP_PUT
    call term_arm_password
    ret
.do_rm:
    mov esi, scp_a2
    call ssh_split_remote_spec
    jnc .usage
    mov esi, ssh_p_tok2
    mov edi, ssh_p_arg1
    call copy_z_lim120
    mov esi, ssh_p_tok1
    call ssh_parse_target
    mov bl, TERM_PW_SFTP_RM
    call term_arm_password
    ret
.usage:
    mov esi, str_sftp_usage
    mov al, 3
    call term_print
    ret

cmd_hosts:
    mov edi, scp_a1
    mov ecx, 16
    call term_next_tok
    cmp byte [scp_a1], 0
    je .list
    push esi
    mov esi, scp_a1
    mov edi, str_ws_ls
    call str_icmp_eq
    pop esi
    jc .list
    push esi
    mov esi, scp_a1
    mov edi, str_ws_add
    call str_icmp_eq
    pop esi
    jc .add
    push esi
    mov esi, scp_a1
    mov edi, str_ws_rm
    call str_icmp_eq
    pop esi
    jc .rm
    mov esi, str_hosts_use
    mov al, 3
    call term_print
    ret
.list:
    xor ecx, ecx
    xor ebx, ebx
.ll:
    cmp ecx, SSH_MAX_HOSTS
    jae .ld
    imul edx, ecx, SSH_HOST_ENTRY_SZ
    add edx, SSH_HOSTS_BUF
    cmp byte [edx], 1
    jne .lnx
    inc ebx
    push ecx
    push ebx
    mov edi, term_tmp_line
    mov byte [edi], ' '
    mov byte [edi + 1], ' '
    add edi, 2
    lea esi, [edx + 1]
    call copy_z_adv
    mov word [edi], ' -'
    mov word [edi + 2], '> '
    add edi, 4
    lea esi, [edx + 24]
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    pop ebx
    pop ecx
.lnx:
    inc ecx
    jmp .ll
.ld:
    test ebx, ebx
    jnz .ret
    mov esi, str_hosts_empty
    mov al, 0
    call term_print
.ret:
    ret
.add:
    mov edi, scp_a2
    mov ecx, 22
    call term_next_tok
    mov edi, scp_a3
    mov ecx, 70
    call term_next_tok
    cmp byte [scp_a2], 0
    je .bad
    cmp byte [scp_a3], 0
    je .bad
    mov esi, scp_a2
    mov edx, scp_a3
    call ssh_add_host_mem
    call ssh_save_hosts
    mov esi, str_hosts_ok
    mov al, 2
    call term_print
    ret
.rm:
    mov edi, scp_a2
    mov ecx, 22
    call term_next_tok
    cmp byte [scp_a2], 0
    je .bad
    mov esi, scp_a2
    call ssh_rm_host
    jnc .nf
    mov esi, str_rm_ok
    mov al, 2
    call term_print
    ret
.nf:
    mov esi, str_cat_nf
    mov al, 4
    call term_print
    ret
.bad:
    mov esi, str_hosts_use
    mov al, 3
    call term_print
    ret

; ============================================================================
; Built-in & Upgraded Local Commands
; ============================================================================
cmd_help:
    ; Optional category: ssh | fs | net | all
    cmp byte [esi], 0
    je .hdr
    mov edi, str_hc_ssh
    call str_icmp_eq
    jc .cat_ssh
    mov edi, str_hc_fs
    call str_icmp_eq
    jc .cat_fs
    mov edi, str_hc_net
    call str_icmp_eq
    jc .cat_net
.hdr:
    mov esi, str_tm_help_hdr
    mov al, 1
    call term_print
    mov esi, str_hsum_1
    xor al, al
    call term_print
    mov esi, str_hsum_2
    xor al, al
    call term_print
    mov esi, str_hsum_3
    xor al, al
    call term_print
    mov esi, str_hsum_4
    xor al, al
    call term_print
    mov esi, str_hsum_5
    mov al, 7
    call term_print
    ret
.cat_ssh:
    mov esi, str_hs_1
    mov al, 1
    call term_print
    mov esi, str_hs_2
    xor al, al
    call term_print
    mov esi, str_hs_3
    xor al, al
    call term_print
    mov esi, str_hs_4
    xor al, al
    call term_print
    ret
.cat_fs:
    mov esi, str_hf_1
    mov al, 1
    call term_print
    mov esi, str_hf_2
    xor al, al
    call term_print
    mov esi, str_hf_3
    xor al, al
    call term_print
    mov esi, str_hf_4
    xor al, al
    call term_print
    ret
.cat_net:
    mov esi, str_hn_1
    mov al, 1
    call term_print
    mov esi, str_hn_2
    xor al, al
    call term_print
    mov esi, str_hn_3
    xor al, al
    call term_print
    ret

cmd_clear:
    call term_clear
    ret
cmd_echo:
    mov al, 0
    call term_print
    ret
cmd_chime:
    mov esi, melody_wifi_ok
    call sound_play_melody
    mov esi, str_tm_chime
    mov al, 2
    call term_print
    ret
cmd_calibrate:
    call wacom_start_calibrate
    ret
cmd_reboot:
    cli
    mov al, 0xFE
    out 0x64, al
    hlt
    ret

cmd_history:
    xor ecx, ecx
.l:
    cmp ecx, [term_hist_cnt]
    jae .d
    push ecx
    mov edi, term_tmp_line
    mov eax, ecx
    inc eax
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov word [edi], ': '
    add edi, 2
    pop ecx
    push ecx
    imul esi, ecx, TERM_HIST_SZ
    add esi, TERM_HIST_ADDR
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    xor al, al
    call term_print
    pop ecx
    inc ecx
    jmp .l
.d:
    ret

cmd_date:
    mov edi, term_tmp_line
    movzx eax, word [rtc_year]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], '-'
    inc edi
    movzx eax, byte [rtc_month]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], '-'
    inc edi
    movzx eax, byte [rtc_day]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], ' '
    inc edi
    movzx eax, byte [rtc_hour]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], ':'
    inc edi
    movzx eax, byte [rtc_min]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], ':'
    inc edi
    movzx eax, byte [rtc_sec]
    call fmt_dec
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    ret

cmd_mem:
    mov esi, str_mem_1
    mov al, 1
    call term_print
    mov esi, str_mem_2
    mov al, 2
    cmp byte [ssh_selftest_ok], 1
    je .m2
    mov esi, str_ssh_st_no
    mov al, 4
.m2:
    call term_print
    mov esi, str_tls_st_ok
    mov al, 2
    cmp byte [tls_selftest_ok], 1
    je .m3
    mov esi, str_tls_st_no
    mov al, 4
.m3:
    call term_print
    mov esi, str_wf_c_ok
    mov al, 2
    cmp byte [wpa2_selftest_ok], 1
    je .m4
    mov esi, str_wf_c_no
    mov al, 4
.m4:
    call term_print
    ret

cmd_sysinfo:
    mov esi, cpu_brand_str
    mov al, 1
    call term_print
    mov edi, term_tmp_line
    mov esi, str_si_up2
    call copy_z_adv
    mov eax, [uptime_secs]
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov esi, str_si_sec2
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    xor al, al
    call term_print
    mov esi, [wacom_status_ptr]
    mov al, 2
    call term_print
    ret

cmd_pci:
    mov ecx, [pci_count]
    test ecx, ecx
    jz .d
    xor edx, edx
.l:
    cmp edx, ecx
    jae .d
    cmp edx, 16
    jae .d
    mov ebp, edx
    imul ebp, PCI_ENTRY_SZ
    add ebp, PCI_TABLE_ADDR
    mov edi, term_tmp_line
    mov al, [ebp + PE_BUS]
    call fmt_hex8_raw
    add edi, 2
    mov byte [edi], ':'
    inc edi
    mov al, [ebp + PE_SLOT]
    call fmt_hex8_raw
    add edi, 2
    mov byte [edi], ' '
    inc edi
    movzx eax, word [ebp + PE_VENDOR]
    call fmt_hex16
    add edi, 6
    mov byte [edi], ':'
    inc edi
    movzx eax, word [ebp + PE_DEVICE]
    call fmt_hex16
    add edi, 6
    mov byte [edi], ' '
    inc edi
    push edi
    mov edi, ebp
    call pci_device_name
    pop edi
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    xor al, al
    call term_print
    inc edx
    jmp .l
.d:
    ret

cmd_ifconfig:
    call net_has_link
    jnc .no_nic
    mov esi, str_ifc_wifi
    cmp byte [iwi_active], 1
    je .ifc_hdr
    mov esi, str_ifc_up
.ifc_hdr:
    mov al, 2
    call term_print
    mov edi, term_tmp_line
    mov esi, str_ifc_mac
    call copy_z_adv
    mov esi, nic_mac
    call net_fmt_mac
    mov esi, term_tmp_line
    xor al, al
    call term_print
    mov edi, term_tmp_line
    mov esi, str_ifc_ip
    call copy_z_adv
    mov eax, [net_my_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    mov edi, term_tmp_line
    mov esi, str_ifc_gw
    call copy_z_adv
    mov eax, [net_gw_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    xor al, al
    call term_print
    mov edi, term_tmp_line
    mov esi, str_ifc_mask
    call copy_z_adv
    mov eax, [net_mask]
    call net_fmt_ip
    mov esi, term_tmp_line
    xor al, al
    call term_print
    mov edi, term_tmp_line
    mov esi, str_ifc_dns
    call copy_z_adv
    mov eax, [net_dns_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    xor al, al
    call term_print
    mov esi, str_ifc_dh_ok
    cmp byte [dhcp_ok], 1
    je .ifc_dh
    mov esi, str_ifc_dh_no
.ifc_dh:
    mov al, 3
    call term_print
    mov edi, term_tmp_line
    mov esi, str_ifc_txrx
    call copy_z_adv
    mov eax, [nic_tx_cnt]
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov esi, str_ifc_rx
    call copy_z_adv
    mov eax, [nic_rx_cnt]
    call fmt_dec
    mov esi, term_tmp_line
    xor al, al
    call term_print
    ret
.no_nic:
    mov esi, str_ifc_none
    mov al, 4
    call term_print
    ret

cmd_arp:
    mov eax, [net_gw_ip]
    call net_arp_resolve
    jnc .fail
    mov edi, term_tmp_line
    mov eax, [net_gw_ip]
    call net_fmt_ip
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_arp_is
    call copy_z_adv
    mov esi, net_dst_mac
    call net_fmt_mac
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ret
.fail:
    mov esi, str_err_arp
    mov al, 4
    call term_print
    ret

cmd_ping:
    cmp byte [esi], 0
    jne .have_arg
    mov esi, str_ping_usage
    mov al, 3
    call term_print
    ret
.have_arg:
    call net_parse_ipv4
    jc .ip_ok
    push esi
    call net_dns_resolve
    pop esi
    jc .ip_ok
    push esi
.chk_alpha:
    mov al, [esi]
    test al, al
    jz .bad_ip
    cmp al, 'A'
    jb .ca_nx
    cmp al, 'z'
    ja .ca_nx
    pop esi
    mov esi, str_ping_dnsf
    mov al, 4
    call term_print
    ret
.ca_nx:
    inc esi
    jmp .chk_alpha
.bad_ip:
    pop esi
    mov esi, str_ping_bad
    mov al, 4
    call term_print
    ret
.ip_ok:
    mov [ping_target], eax
    mov dword [ping_recv_cnt], 0
    mov edi, term_tmp_line
    mov esi, str_ping_hdr
    call copy_z_adv
    mov eax, [ping_target]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    call term_live_flush

    mov dx, 1
.probe:
    push edx
    mov eax, [ping_target]
    call net_ping_once
    jnc .tout
    inc dword [ping_recv_cnt]
    push eax
    push ebx
    mov edi, term_tmp_line
    mov esi, str_ping_rep
    call copy_z_adv
    mov eax, [ping_target]
    call net_fmt_ip
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ping_seq
    call copy_z_adv
    movzx eax, word [esp + 8]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ping_ttl
    call copy_z_adv
    pop ebx
    movzx eax, bl
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ping_t
    call copy_z_adv
    pop eax
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ping_ms
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    jmp .next
.tout:
    mov esi, str_ping_tout
    cmp byte [ping_err_code], 2
    jne .t_pr
    mov esi, str_ping_arpt
.t_pr:
    mov al, 4
    call term_print
.next:
    call term_live_flush
    pop edx
    inc dx
    cmp dx, 4
    jbe .probe
    mov edi, term_tmp_line
    mov esi, str_ping_sum1
    call copy_z_adv
    mov eax, [ping_recv_cnt]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ping_sum2
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 3
    call term_print
    ret

cmd_wifi:
    cmp byte [esi], 0
    je .status
    mov edi, str_ws_set
    call str_icmp_eq
    jc .do_set
    mov edi, str_ws_scan
    call str_icmp_eq
    jc .do_scan
    mov edi, str_ws_conn
    call str_icmp_eq
    jc .do_conn
    mov esi, str_wf_usage
    mov al, 3
    call term_print
    ret
.do_set:
    add esi, 3
.sk_s1:
    cmp byte [esi], ' '
    jne .read_ssid
    inc esi
    jmp .sk_s1
.read_ssid:
    cmp byte [esi], 0
    je .set_usage
    mov edi, wifi_ssid
    xor ecx, ecx
.cp_ss:
    mov al, [esi]
    test al, al
    jz .set_usage
    cmp al, ' '
    je .ss_end
    cmp ecx, 32
    jae .ss_skip
    mov [edi], al
    inc edi
    inc ecx
.ss_skip:
    inc esi
    jmp .cp_ss
.ss_end:
    mov byte [edi], 0
    mov [wifi_ssid_len], ecx
.sk_s2:
    cmp byte [esi], ' '
    jne .read_pw
    inc esi
    jmp .sk_s2
.read_pw:
    cmp byte [esi], 0
    je .set_usage
    mov edi, wifi_pass
    xor ecx, ecx
.cp_pw:
    mov al, [esi]
    test al, al
    jz .pw_end
    cmp ecx, 63
    jae .pw_end
    mov [edi], al
    inc edi
    inc ecx
    inc esi
    jmp .cp_pw
.pw_end:
    mov byte [edi], 0
    mov [wifi_pass_len], ecx
    mov esi, str_wf_pbkdf
    mov al, 1
    call term_print
    call term_live_flush
    call wifi_apply_and_connect
    jmp .status
.set_usage:
    mov esi, str_wf_usage
    mov al, 3
    call term_print
    ret
.do_scan:
    mov esi, str_wf_scn
    mov al, 1
    call term_print
    call term_live_flush
    call pci_scan
    call wifi_init
    call iwi_scan_only
    movzx ecx, byte [iwi_ap_count]
    test ecx, ecx
    jnz .list_aps
    mov esi, str_wf_noap
    mov al, 3
    call term_print
    ret
.list_aps:
    xor edx, edx
.al:
    cmp edx, ecx
    jae .al_done
    mov esi, edx
    imul esi, IWI_AP_SZ
    add esi, iwi_ap_list
    push esi
    mov edi, term_tmp_line
    mov byte [edi], ' '
    mov byte [edi + 1], ' '
    add edi, 2
    call copy_z_adv
    mov byte [edi], ' '
    mov byte [edi + 1], 'c'
    mov byte [edi + 2], 'h'
    mov byte [edi + 3], '='
    add edi, 4
    pop esi
    push esi
    movzx eax, byte [esi + 38]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], ' '
    inc edi
    pop esi
    cmp byte [esi + 40], 1
    je .al_wpa
    mov esi, str_ap_open
    jmp .al_sec
.al_wpa:
    mov esi, str_ap_wpa2
.al_sec:
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    inc edx
    jmp .al
.al_done:
    ret
.do_conn:
    mov esi, str_wf_conn
    mov al, 1
    call term_print
    call term_live_flush
    call wifi_apply_and_connect
.status:
    mov edi, term_tmp_line
    mov esi, str_wf_ssid_l
    call copy_z_adv
    mov esi, wifi_ssid
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    mov esi, [iwi_step_ptr]
    mov al, 1
    call term_print
    call iwi_format_dbg_line
    mov esi, iwi_dbg_buf
    mov al, 0
    call term_print
    mov edi, term_tmp_line
    mov esi, str_wf_fw
    call copy_z_adv
    mov eax, [BOOTINFO_ADDR + BI_FW_SIZE]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_wf_bytes
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    xor al, al
    call term_print
    mov esi, str_wf_rf_ok
    cmp byte [iwi_rf_on], 1
    je .wf_r
    mov esi, str_wf_rf_no
.wf_r:
    mov al, 3
    call term_print
    mov esi, str_wf_c_ok
    cmp byte [wpa2_selftest_ok], 1
    je .wf_c
    mov esi, str_wf_c_no
.wf_c:
    mov al, 2
    call term_print
    ret

cmd_dhcp:
    mov esi, str_dhcp_run
    mov al, 1
    call term_print
    call term_live_flush
    call net_dhcp_acquire
    jnc .dh_fail
    mov edi, term_tmp_line
    mov esi, str_ifc_ip
    call copy_z_adv
    mov eax, [net_my_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    mov edi, term_tmp_line
    mov esi, str_dns_lbl
    call copy_z_adv
    mov eax, [net_dns_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ret
.dh_fail:
    mov esi, str_dhcp_fail
    mov al, 4
    call term_print
    ret

cmd_nslookup:
    cmp byte [esi], 0
    jne .ns_go
    mov esi, str_ns_usage
    mov al, 3
    call term_print
    ret
.ns_go:
    call net_dns_resolve
    jnc .ns_fail
    mov edi, term_tmp_line
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ret
.ns_fail:
    mov esi, str_ns_fail
    mov al, 4
    call term_print
    ret

cmd_dns:
    cmp byte [esi], 0
    je .dns_list
    mov edi, str_dns_flush
    call str_icmp_eq
    jnc .dns_query
    call net_dns_cache_flush
    mov esi, str_dns_flushed
    mov al, 2
    call term_print
    ret
.dns_list:
    mov edi, term_tmp_line
    mov esi, str_dns_srv_lbl
    call copy_z_adv
    mov eax, [net_dns_ip]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    xor ecx, ecx
    xor ebx, ebx
.dl_l:
    cmp ecx, DNS_CACHE_MAX
    jae .dl_end
    imul edx, ecx, DNS_CACHE_SZ
    add edx, dns_cache
    cmp byte [edx + 0], 1
    jne .dl_nx
    inc ebx
    push ecx
    push ebx
    mov edi, term_tmp_line
    mov byte [edi], ' '
    mov byte [edi + 1], ' '
    add edi, 2
    lea esi, [edx + 12]
    call copy_z_adv
    mov byte [edi], ' '
    mov byte [edi + 1], '='
    mov byte [edi + 2], ' '
    add edi, 3
    mov eax, [edx + 4]
    call net_fmt_ip
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    pop ebx
    pop ecx
.dl_nx:
    inc ecx
    jmp .dl_l
.dl_end:
    test ebx, ebx
    jnz .dl_ret
    mov esi, str_dns_empty
    mov al, 0
    call term_print
.dl_ret:
    ret
.dns_query:
    call net_dns_resolve
    jnc .dq_fail
    mov edi, term_tmp_line
    call net_fmt_ip
    push esi
    mov esi, term_tmp_line
    call str_len
    add edi, eax
    mov esi, str_dns_tag_live
    cmp byte [dns_last_cached], 1
    jne .dq_t
    mov esi, str_dns_tag_cache
.dq_t:
    call copy_z_adv
    mov byte [edi], 0
    pop esi
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ret
.dq_fail:
    mov edi, term_tmp_line
    mov esi, str_dns_err_pfx
    call copy_z_adv
    movzx eax, byte [dns_last_err]
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_dns_rc_lbl
    call copy_z_adv
    movzx eax, byte [dns_last_rcode]
    call fmt_dec
    pop esi
    mov esi, term_tmp_line
    mov al, 4
    call term_print
    ret

cmd_browse:
    cmp byte [esi], 0
    je .open_only
    call web_navigate_str
.open_only:
    mov edi, WIN_WEB
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    ret

cmd_js:
    cmp byte [esi], 0
    je .usage
    mov edi, str_js_cmd_test
    call web_str_eq_ci
    jc .run_test
    ; Evaluate expression via JS engine and print result
    call js_eval_z
    cmp dword [js_err_flag], 0
    jne .err
    mov esi, js_last_result
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    mov al, 2
    call term_print
    ret
.err:
    mov esi, js_err_msg
    mov al, 4
    call term_print
    ret
.run_test:
    call js_selftest
    ; Count passed bits in js_selftest_mask
    mov eax, [js_selftest_mask]
    xor ecx, ecx
    xor ebx, ebx
.cnt:
    test eax, 1
    jz .c0
    inc ecx
.c0: shr eax, 1
    inc ebx
    cmp ebx, 12
    jb .cnt
    mov edi, term_tmp_line
    mov esi, str_js_st_pass
    cmp byte [js_selftest_ok], 1
    je .st_cp
    mov esi, str_js_st_fail
.st_cp:
    call copy_z_adv
    mov eax, ecx
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    mov esi, str_js_st_of12
    call copy_z_adv
    mov eax, [js_selftest_mask]
    call fmt_hex16
    mov byte [edi + 6], ')'
    mov byte [edi + 7], 0
    mov esi, term_tmp_line
    mov al, 2
    cmp byte [js_selftest_ok], 1
    je .st_pr
    mov al, 4
.st_pr:
    call term_print
    ret
.usage:
    mov esi, str_js_usage
    mov al, 1
    call term_print
    ret

str_js_cmd_test: db "test", 0
str_js_cmd_pfx:  db "js ", 0
str_js_st_pass:  db "JS selftest: PASS (", 0
str_js_st_fail:  db "JS selftest: FAIL (", 0
str_js_st_of12:  db "/12, mask=", 0
str_js_usage:    db "Usage: js test | js <expression>", 0

cmd_paint:
    cmp byte [esi], 0
    je .open_only
    call paint_load_named
.open_only:
    mov edi, WIN_PAINT
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    ret

cmd_edit:
    cmp byte [esi], 0
    je .ed_open_only
    call note_open_file
    jc .ed_open_only
    call note_new_named
.ed_open_only:
    mov edi, WIN_NOTEPAD
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    mov esi, str_edit_ok
    mov al, 2
    call term_print
    ret

; ----------------------------------------------------------------------------
; HackFS Disk & File Commands (upgraded for v0.11)
; ----------------------------------------------------------------------------
cmd_diskinfo:
    call disk_mgr_term_list
    ret

cmd_mount:
    ; Accept "usb0".."usb3" or "us0".."us3" or numeric slot "0".."7"
    cmp dword [esi], 'usb0'
    je .m_usb
    cmp byte [esi], 'u'
    jne .m_num
    cmp byte [esi + 1], 's'
    jne .m_num
    mov al, [esi + 2]
    cmp al, 'b'
    jne .m_us_n
    mov al, [esi + 3]
.m_us_n:
    sub al, '0'
    cmp al, 3
    ja .m_usage
    mov bl, al
    xor ecx, ecx
.m_uf:
    movzx edx, byte [ata_drive_count]
    cmp ecx, edx
    jae .m_usage
    imul edi, ecx, ATA_DRV_SZ
    add edi, ata_drive_table
    cmp byte [edi + AD_TYPE], ATA_TYPE_USB_MSC
    jne .m_unx
    cmp [edi + AD_ROLE], bl
    jne .m_unx
    mov eax, ecx
    jmp .m_go
.m_unx:
    inc ecx
    jmp .m_uf
.m_usb:
    mov al, '0'
    jmp .m_us_n
.m_num:
    mov al, [esi]
    cmp al, '0'
    jb .m_usage
    cmp al, '7'
    ja .m_usage
    sub al, '0'
    movzx eax, al
.m_go:
    call disk_mgr_mount_drive
    pushfd
    mov esi, dm_status_buf
    popfd
    mov al, 2
    jc .m_pr
    mov al, 4
.m_pr:
    call term_print
    ret
.m_usage:
    mov esi, str_mnt_usage
    mov al, 3
    call term_print
    ret

cmd_lsusb:
    pushad
    mov esi, str_lsusb_hdr
    mov al, 3
    call term_print
    movzx ecx, byte [usb_ctrl_cnt]
    test ecx, ecx
    jz .lu_none
    xor ebx, ebx
.lu_cl:
    cmp bl, [usb_ctrl_cnt]
    jae .lu_devs
    mov eax, ebx
    shl eax, 5
    lea ebp, [USB_CTRLS_ADDR + eax]
    mov edi, term_tmp_line
    mov esi, str_lu_uhci
    cmp byte [ebp + UC_IS_EHCI], 1
    jne .lu_ct
    mov esi, str_lu_ehci
.lu_ct:
    call copy_z_adv
    movzx eax, word [ebp + UC_VID]
    call lu_hex16_adv
    mov byte [edi], ':'
    inc edi
    movzx eax, word [ebp + UC_PID]
    call lu_hex16_adv
    mov word [edi], ' @'
    add edi, 2
    mov byte [edi], ' '
    inc edi
    movzx eax, byte [ebp + UC_BUS]
    call lu_dec_adv
    mov byte [edi], ':'
    inc edi
    movzx eax, byte [ebp + UC_SLOT]
    call lu_dec_adv
    mov byte [edi], '.'
    inc edi
    movzx eax, byte [ebp + UC_FUNC]
    call lu_dec_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    inc ebx
    jmp .lu_cl

.lu_devs:
    movzx ecx, byte [usb_dev_cnt]
    test ecx, ecx
    jz .lu_nodev
    xor ebx, ebx
.lu_dl:
    cmp ebx, USB_MAX_DEVS
    jae .lu_done
    mov eax, ebx
    call usb_get_dev
    jnc .lu_dnx
    mov ebp, esi
    mov edi, term_tmp_line
    mov esi, str_lu_dev
    call copy_z_adv
    mov eax, ebx
    call lu_dec_adv
    mov word [edi], ': '
    add edi, 2
    movzx eax, word [ebp + UD_VID]
    call lu_hex16_adv
    mov byte [edi], ':'
    inc edi
    movzx eax, word [ebp + UD_PID]
    call lu_hex16_adv
    mov byte [edi], ' '
    inc edi
    mov esi, str_lu_fs
    cmp byte [ebp + UD_LOW_SPEED], 1
    jne .lu_sp
    mov esi, str_lu_ls
.lu_sp:
    call copy_z_adv
    movzx eax, byte [ebp + UD_KIND]
    mov esi, str_lu_unk
    cmp al, USB_KIND_MSC
    jne .k2
    mov esi, str_lu_msc
    jmp .kp
.k2:
    cmp al, USB_KIND_HID_KBD
    jne .k3
    mov esi, str_lu_kbd
    jmp .kp
.k3:
    cmp al, USB_KIND_HID_MOUSE
    jne .k4
    mov esi, str_lu_mou
    jmp .kp
.k4:
    cmp al, USB_KIND_HID_PAD
    jne .k5
    mov esi, str_lu_pad
    jmp .kp
.k5:
    cmp al, USB_KIND_BT_HCI
    jne .kp
    mov esi, str_lu_bt
.kp:
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
.lu_dnx:
    inc ebx
    jmp .lu_dl

.lu_nodev:
    mov esi, str_lu_nodev
    mov al, 1
    call term_print
    jmp .lu_done
.lu_none:
    mov esi, str_lu_none
    mov al, 4
    call term_print
.lu_done:
    popad
    ret

lu_hex16_adv:
    push eax
    push ebx
    push ecx
    mov ecx, 4
.lh_l:
    rol ax, 4
    movzx ebx, ax
    and ebx, 0x0F
    mov bl, [hex_chars + ebx]
    mov [edi], bl
    inc edi
    dec ecx
    jnz .lh_l
    pop ecx
    pop ebx
    pop eax
    ret

lu_dec_adv:
    call fmt_dec
.ld_a:
    cmp byte [edi], 0
    je .ld_d
    inc edi
    jmp .ld_a
.ld_d:
    ret

str_c_lsusb:    db "lsusb", 0
str_h_lsusb:    db "List USB controllers & devices", 0
str_lsusb_hdr:  db "USB Bus (UHCI/EHCI):", 0
str_lu_uhci:    db "  UHCI ", 0
str_lu_ehci:    db "  EHCI ", 0
str_lu_dev:     db "  Dev ", 0
str_lu_fs:      db "FS ", 0
str_lu_ls:      db "LS ", 0
str_lu_unk:     db "Unknown", 0
str_lu_msc:     db "Mass Storage (BOT/SCSI)", 0
str_lu_kbd:     db "HID Keyboard", 0
str_lu_mou:     db "HID Mouse", 0
str_lu_pad:     db "HID Gamepad", 0
str_lu_bt:      db "Bluetooth HCI", 0
str_lu_nodev:   db "  (no USB devices attached)", 0
str_lu_none:    db "  (no USB host controllers found)", 0

cmd_ota:
    call ota_cmd_term
    ret

cmd_cd:
    cmp byte [esi], 0
    je cmd_pwd
    call fs_cd
    jnc .cd_err
    jmp cmd_pwd
.cd_err:
    mov esi, str_cd_err
    mov al, 4
    call term_print
    ret

cmd_pwd:
    mov edi, term_tmp_line
    mov ecx, 100
    call fs_get_cwd
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    ret

cmd_mkdir:
    cmp byte [esi], 0
    je .mk_use
    call fs_mkdir
    jnc .mk_err
    mov esi, str_mk_ok
    mov al, 2
    call term_print
    ret
.mk_use:
    mov esi, str_mk_use
    mov al, 3
    call term_print
    ret
.mk_err:
    mov esi, str_mk_err
    mov al, 4
    call term_print
    ret

cmd_archinfo:
    mov esi, str_ai_hdr
    mov al, 1
    call term_print
    mov esi, str_ai_fs
    mov al, 2
    call term_print
    ; Paging CR0.PG status
    mov eax, cr0
    test eax, 0x80000000
    jz .ai_nopg
    mov esi, str_ai_pg_on
    mov al, 2
    jmp .ai_p1
.ai_nopg:
    mov esi, str_ai_pg_off
    mov al, 3
.ai_p1:
    call term_print
    ; PMM free / total KB
    mov edi, term_tmp_line
    mov esi, str_ai_pmm
    call copy_z_adv
    mov eax, [pmm_free_pages]
    shl eax, 2                          ; * 4 KB
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], '/'
    inc edi
    mov eax, [pmm_total_pages]
    shl eax, 2
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ai_kb
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    xor al, al
    call term_print
    mov esi, str_ai_r3
    mov al, 2
    cmp byte [r3_ready], 1
    je .ai_r3p
    mov esi, str_ai_r3off
    mov al, 3
.ai_r3p:
    call term_print
    ; Reclaimed lazy arenas KB
    mov edi, term_tmp_line
    mov esi, str_ai_rec
    call copy_z_adv
    mov eax, [pmm_reclaimed_pages]
    shl eax, 2
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ai_rkb
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ; ATA DMA / LBA48 status
    mov edi, term_tmp_line
    mov esi, str_ai_ata
    call copy_z_adv
    mov esi, str_ai_on
    cmp byte [ata_dma_active], 1
    je .ai_d1
    mov esi, str_ai_pio
.ai_d1:
    call copy_z_adv
    mov esi, str_ai_l48
    call copy_z_adv
    mov esi, str_ai_on
    cmp byte [ata_lba48_active], 1
    je .ai_l1
    mov esi, str_ai_off
.ai_l1:
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ; Scheduler & HackABI v2 status
    mov esi, str_ai_sch
    mov al, 2
    call term_print
    ret

cmd_threads:
    mov esi, str_thr_hdr
    mov al, 1
    call term_print
    xor ecx, ecx
.tl:
    cmp ecx, SCHED_MAX_THREADS
    jae .td
    imul esi, ecx, SCHED_TCB_SZ
    add esi, SCHED_TCB_BASE
    cmp byte [esi + TCB_STATE], TS_FREE
    je .tnx
    push ecx
    push esi
    mov edi, term_tmp_line
    mov byte [edi], ' '
    inc edi
    mov eax, ecx
    call fmt_dec
    mov esi, term_tmp_line
    call str_len
    lea edi, [term_tmp_line + eax]
    mov esi, str_thr_sep
    call copy_z_adv
    pop esi
    push esi
    add esi, TCB_NAME
    call copy_z_adv
    mov esi, str_thr_sw
    call copy_z_adv
    pop esi
    push esi
    mov eax, [esi + TCB_SWITCHES]
    call fmt_dec
    mov esi, term_tmp_line
    xor al, al
    call term_print
    pop esi
    pop ecx
.tnx:
    inc ecx
    jmp .tl
.td:
    mov edi, term_tmp_line
    mov esi, str_thr_st
    call copy_z_adv
    mov esi, str_ai_pass
    cmp byte [sched_st_ok], 1
    je .tp
    mov esi, str_ai_fail
.tp:
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ret

cmd_r3test:
    mov esi, str_r3t_run
    mov al, 1
    call term_print
    call ring3_run_selftest
    jnc .r3t_f
    mov esi, str_r3t_ok
    mov al, 2
    call term_print
    ret
.r3t_f:
    mov esi, str_r3t_bad
    mov al, 4
    call term_print
    ret

str_dk_f32_p: db "  FAT32 Part LBA: ", 0
str_dk_f32_f: db "  Free: ", 0
str_dk_f32_c: db " KB  Items: ", 0
str_dk_cwd_l: db "  CWD: ", 0
str_cd_err:   db "cd: directory not found", 0
str_mk_ok:    db "Directory created.", 0
str_mk_use:   db "Usage: mkdir <dir>", 0
str_mk_err:   db "mkdir: failed (exists or invalid)", 0
str_ai_hdr:   db "=== HackOS ", HACKOS_VERSION, " Architecture ===", 0
str_ai_fs:    db "  Filesystem : FAT32 + VFAT LFN (bootable /BOOT/*)", 0
str_ai_pg_on: db "  Paging     : ON (CR0.PG=1, WP=1, PSE=1)", 0
str_ai_pg_off:db "  Paging     : OFF", 0
str_ai_pmm:   db "  PMM Pool   : ", 0
str_ai_kb:    db " KB free", 0
str_ai_r3:    db "  Ring 3     : ACTIVE (CPL=3, TSS IOPB blocked, int 0x80)", 0
str_ai_r3off: db "  Ring 3     : OFF", 0
str_ai_rec:   db "  Lazy Reclaim: ", 0
str_ai_rkb:   db " KB (CPU-only arenas demand-paged)", 0
str_ai_ata:   db "  ATA I/O    : DMA=", 0
str_ai_l48:   db "  LBA48=", 0
str_ai_on:    db "ON", 0
str_ai_pio:   db "PIO", 0
str_ai_off:   db "OFF", 0
str_ai_sch:   db "  ABI/Sched  : HackABI v2 (60 entries) + Preemptive PIT", 0
str_thr_hdr:  db "=== Preemptive Kernel Threads ===", 0
str_thr_sep:  db " : ", 0
str_thr_sw:   db "  switches=", 0
str_thr_st:   db "  Selftest: ", 0
str_ai_pass:  db "PASSED", 0
str_ai_fail:  db "FAILED", 0
str_c_thr:    db "threads", 0
str_h_thr:    db "List preemptive kernel threads", 0
str_r3t_run:  db "Running Ring-3 hardware isolation tests...", 0
str_r3t_ok:   db "R3TEST: 3/3 PASSED (0 leaked pages)", 0
str_r3t_bad:  db "R3TEST: FAILED", 0
str_c_cd:     db "cd", 0
str_c_pwd:    db "pwd", 0
str_c_mkdir:  db "mkdir", 0
str_c_arch:   db "archinfo", 0
str_c_r3t:    db "r3test", 0
str_h_cd:     db "Change FAT32 directory", 0
str_h_pwd:    db "Print working directory", 0
str_h_mkdir:  db "Create FAT32 directory", 0
str_h_arch:   db "Show FAT32/Paging/Ring-3 status", 0
str_h_r3t:    db "Test Ring-3 syscall/#PF/#GP guard", 0

cmd_format:
    mov edi, str_fmt_yes
    call str_icmp_eq
    jc .do_fmt
    mov esi, str_fmt_warn
    mov al, 3
    call term_print
    ret
.do_fmt:
    call fs_format
    jnc .fmt_e
    mov esi, str_fmt_ok
    mov al, 2
    call term_print
    ret
.fmt_e:
    mov esi, str_fmt_err
    mov al, 4
    call term_print
    ret

cmd_ls:
    cmp byte [fs_mounted], 1
    jne .ls_nm
    mov eax, [fs_file_count]
    test eax, eax
    jnz .ls_go
    mov esi, str_ls_empty
    mov al, 3
    call term_print
    ret
.ls_go:
    xor edx, edx
.ls_l:
    cmp edx, FS_MAX_FILES
    jae .ls_d
    mov edi, edx
    imul edi, FS_ENTRY_SZ
    add edi, FS_DIR_BUF
    cmp byte [edi + FSE_FLAGS], 0
    je .ls_nx
    push edx
    push edi
    mov esi, edi
    mov edi, term_tmp_line
    mov byte [edi], ' '
    inc edi
    call copy_z_adv
    pop esi
    push esi
    cmp byte [esi + FSE_FLAGS], FSE_FLAG_DIR
    jne .ls_file
    mov dword [edi], " <DI"
    mov word [edi + 4], "R>"
    mov byte [edi + 6], 0
    mov esi, term_tmp_line
    mov al, 1
    jmp .ls_pr
.ls_file:
    mov byte [edi], ' '
    mov byte [edi + 1], '('
    add edi, 2
    mov eax, [esi + FSE_SIZE]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], 'B'
    mov byte [edi + 1], ')'
    mov byte [edi + 2], 0
    mov esi, term_tmp_line
    mov al, 2
.ls_pr:
    call term_print
    pop edi
    pop edx
.ls_nx:
    inc edx
    jmp .ls_l
.ls_d:
    ret
.ls_nm:
    mov esi, str_dk_mnt_n
    mov al, 3
    call term_print
    ret

; Upgraded cat: reads up to 64 KB and wraps cleanly into 256-line scrollback
cmd_cat:
    cmp byte [esi], 0
    jne .cat_go
    mov esi, str_cat_use
    mov al, 3
    call term_print
    ret
.cat_go:
    mov edi, FS_IO_BUF
    mov ecx, FS_MAX_SIZE - 1
    call fs_read_file
    jnc .cat_nf
    mov esi, FS_IO_BUF
    mov ecx, eax
    mov edx, [term_cols]
    cmp edx, TERM_LINE_SZ - 2
    jbe .cw
    mov edx, TERM_LINE_SZ - 2
.cw:
.cat_l:
    mov edi, term_tmp_line
    xor ebx, ebx
.cat_c:
    test ecx, ecx
    jz .cat_flush
    lodsb
    dec ecx
    cmp al, 13
    je .cat_c
    cmp al, 10
    je .cat_flush
    mov [edi], al
    inc edi
    inc ebx
    cmp ebx, edx
    jb .cat_c
.cat_flush:
    mov byte [edi], 0
    push esi
    push ecx
    push edx
    mov esi, term_tmp_line
    xor al, al
    call term_print
    pop edx
    pop ecx
    pop esi
    test ecx, ecx
    jnz .cat_l
    ret
.cat_nf:
    mov esi, str_cat_nf
    mov al, 4
    call term_print
    ret

cmd_write:
    cmp byte [esi], 0
    je .wr_use
    mov edi, term_tmp_name
    xor ecx, ecx
.wr_n:
    mov al, [esi]
    test al, al
    jz .wr_use
    cmp al, ' '
    je .wr_nd
    cmp ecx, 31
    jae .wr_ns
    mov [edi], al
    inc edi
    inc ecx
.wr_ns:
    inc esi
    jmp .wr_n
.wr_nd:
    mov byte [edi], 0
.wr_sp:
    cmp byte [esi], ' '
    jne .wr_go
    inc esi
    jmp .wr_sp
.wr_go:
    mov edx, esi
    call str_len
    mov ecx, eax
    mov esi, term_tmp_name
    mov bl, 1
    call fs_write_file
    jnc .wr_err
    mov esi, str_wr_ok
    mov al, 2
    call term_print
    ret
.wr_use:
    mov esi, str_wr_use
    mov al, 3
    call term_print
    ret
.wr_err:
    mov esi, str_wr_err
    mov al, 4
    call term_print
    ret

cmd_append:
    mov edi, term_tmp_name
    mov ecx, 31
    call term_next_tok
    cmp byte [term_tmp_name], 0
    je .ap_use
.ap_sp:
    cmp byte [esi], ' '
    jne .ap_go
    inc esi
    jmp .ap_sp
.ap_go:
    push esi
    mov esi, term_tmp_name
    mov edi, SSH_XFER_BUF
    mov ecx, FS_MAX_SIZE - 512
    call fs_read_file
    jc .ap_had
    xor eax, eax
.ap_had:
    pop esi
    lea edi, [SSH_XFER_BUF + eax]
    call copy_z_adv
    mov byte [edi], 10
    inc edi
    mov ecx, edi
    sub ecx, SSH_XFER_BUF
    mov esi, term_tmp_name
    mov edx, SSH_XFER_BUF
    mov bl, 1
    call fs_write_file
    jnc .ap_err
    mov esi, str_wr_ok
    mov al, 2
    call term_print
    ret
.ap_use:
    mov esi, str_ap_use
    mov al, 3
    call term_print
    ret
.ap_err:
    mov esi, str_wr_err
    mov al, 4
    call term_print
    ret

cmd_touch:
    mov edi, term_tmp_name
    mov ecx, 31
    call term_next_tok
    cmp byte [term_tmp_name], 0
    je .tu_use
    mov esi, term_tmp_name
    call fs_find_file
    jc .tu_ok
    mov esi, term_tmp_name
    mov edx, str_empty
    xor ecx, ecx
    mov bl, 1
    call fs_write_file
    jnc .tu_err
.tu_ok:
    mov esi, str_wr_ok
    mov al, 2
    call term_print
    ret
.tu_use:
    mov esi, str_tu_use
    mov al, 3
    call term_print
    ret
.tu_err:
    mov esi, str_wr_err
    mov al, 4
    call term_print
    ret

cmd_cp:
    mov edi, scp_a1
    mov ecx, 31
    call term_next_tok
    mov edi, scp_a2
    mov ecx, 31
    call term_next_tok
    cmp byte [scp_a1], 0
    je .cp_use
    cmp byte [scp_a2], 0
    je .cp_use
    mov esi, scp_a1
    mov edi, SSH_XFER_BUF
    mov ecx, FS_MAX_SIZE
    call fs_read_file
    jnc .cp_nf
    mov ecx, eax
    mov esi, scp_a2
    mov edx, SSH_XFER_BUF
    mov bl, 1
    call fs_write_file
    jnc .cp_err
    mov esi, str_cp_ok
    mov al, 2
    call term_print
    ret
.cp_use:
    mov esi, str_cp_use
    mov al, 3
    call term_print
    ret
.cp_nf:
    mov esi, str_cat_nf
    mov al, 4
    call term_print
    ret
.cp_err:
    mov esi, str_wr_err
    mov al, 4
    call term_print
    ret

cmd_mv:
    mov edi, scp_a1
    mov ecx, 31
    call term_next_tok
    mov edi, scp_a2
    mov ecx, 31
    call term_next_tok
    cmp byte [scp_a1], 0
    je .mv_use
    cmp byte [scp_a2], 0
    je .mv_use
    ; No-op if source and destination are the same filename (case-insensitive)
    mov esi, scp_a1
    mov edi, scp_a2
    call str_icmp_eq
    jnc .mv_do
    mov esi, str_mv_ok
    mov al, 2
    call term_print
    ret
.mv_do:
    mov esi, scp_a1
    mov edi, SSH_XFER_BUF
    mov ecx, FS_MAX_SIZE
    call fs_read_file
    jnc .mv_nf
    mov ecx, eax
    mov esi, scp_a2
    mov edx, SSH_XFER_BUF
    mov bl, 1
    call fs_write_file
    jnc .mv_err
    mov esi, scp_a1
    call fs_delete_file
    mov esi, str_mv_ok
    mov al, 2
    call term_print
    ret
.mv_use:
    mov esi, str_mv_use
    mov al, 3
    call term_print
    ret
.mv_nf:
    mov esi, str_cat_nf
    mov al, 4
    call term_print
    ret
.mv_err:
    mov esi, str_wr_err
    mov al, 4
    call term_print
    ret

cmd_stat:
    mov edi, term_tmp_name
    mov ecx, 31
    call term_next_tok
    cmp byte [term_tmp_name], 0
    je .st_use
    mov esi, term_tmp_name
    call fs_find_file
    jnc .st_nf
    push edi
    mov esi, term_tmp_name
    mov edi, SSH_XFER_BUF
    mov ecx, FS_MAX_SIZE
    call fs_read_file
    pop edi
    mov [st_f_sz], eax
    mov eax, [edi + FSE_START]
    mov [st_f_lba], eax

    mov edi, term_tmp_line
    mov esi, str_st_sz
    call copy_z_adv
    mov eax, [st_f_sz]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_st_lba
    call copy_z_adv
    mov eax, [st_f_lba]
    call fmt_dec
    mov esi, term_tmp_line
    mov al, 1
    call term_print

    mov ecx, [st_f_sz]
    call ssh_print_xfer_sum
    ret
.st_use:
    mov esi, str_st_use
    mov al, 3
    call term_print
    ret
.st_nf:
    mov esi, str_cat_nf
    mov al, 4
    call term_print
    ret

cmd_sha256:
    mov edi, term_tmp_name
    mov ecx, 31
    call term_next_tok
    cmp byte [term_tmp_name], 0
    je .sh_use
    mov esi, term_tmp_name
    mov edi, SSH_XFER_BUF
    mov ecx, FS_MAX_SIZE
    call fs_read_file
    jnc .sh_nf
    mov esi, SSH_XFER_BUF
    mov ecx, eax
    mov edi, ssh_hk_fp
    call sha256_hash
    mov esi, ssh_hk_fp
    mov edi, term_tmp_line
    xor ecx, ecx
.hx:
    mov al, [esi + ecx]
    call fmt_hex8_raw
    add edi, 2
    inc ecx
    cmp ecx, 32
    jb .hx
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    ret
.sh_use:
    mov esi, str_sh_use
    mov al, 3
    call term_print
    ret
.sh_nf:
    mov esi, str_cat_nf
    mov al, 4
    call term_print
    ret

cmd_hexdump:
    mov edi, term_tmp_name
    mov ecx, 31
    call term_next_tok
    cmp byte [term_tmp_name], 0
    je .hd_use
    ; Optional decimal offset
    xor eax, eax
.hd_o:
    mov bl, [esi]
    cmp bl, ' '
    jne .hd_n
    inc esi
    jmp .hd_o
.hd_n:
    mov bl, [esi]
    cmp bl, '0'
    jb .hd_od
    cmp bl, '9'
    ja .hd_od
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .hd_n
.hd_od:
    mov [hd_off], eax
    mov esi, term_tmp_name
    mov edi, SSH_XFER_BUF
    mov ecx, FS_MAX_SIZE
    call fs_read_file
    jnc .hd_nf
    mov [hd_sz], eax
    mov edx, [hd_off]
    mov ebp, 8                          ; 8 lines x 16 bytes = 128 bytes
.row:
    cmp edx, [hd_sz]
    jae .done
    mov edi, term_tmp_line
    mov eax, edx
    call fmt_hex16
    add edi, 6
    mov byte [edi], ' '
    inc edi
    ; 16 hex bytes (cap 12 for 64-col friendliness)
    xor ecx, ecx
.hx:
    lea eax, [edx + ecx]
    cmp eax, [hd_sz]
    jae .hxp
    mov al, [SSH_XFER_BUF + eax]
    call fmt_hex8_raw
    add edi, 2
    mov byte [edi], ' '
    inc edi
    jmp .hxn
.hxp:
    mov word [edi], '  '
    mov byte [edi + 2], ' '
    add edi, 3
.hxn:
    inc ecx
    cmp ecx, 16
    jb .hx
    mov byte [edi], '|'
    inc edi
    xor ecx, ecx
.asc:
    lea eax, [edx + ecx]
    cmp eax, [hd_sz]
    jae .ascd
    mov al, [SSH_XFER_BUF + eax]
    cmp al, 32
    jb .dot
    cmp al, 126
    ja .dot
    jmp .put
.dot:
    mov al, '.'
.put:
    mov [edi], al
    inc edi
    inc ecx
    cmp ecx, 16
    jb .asc
.ascd:
    mov byte [edi], 0
    push edx
    push ebp
    mov esi, term_tmp_line
    xor al, al
    call term_print
    pop ebp
    pop edx
    add edx, 16
    dec ebp
    jnz .row
.done:
    ret
.hd_use:
    mov esi, str_hd_use
    mov al, 3
    call term_print
    ret
.hd_nf:
    mov esi, str_cat_nf
    mov al, 4
    call term_print
    ret

cmd_rm:
    cmp byte [esi], 0
    jne .rm_go
    mov esi, str_rm_use
    mov al, 3
    call term_print
    ret
.rm_go:
    call fs_delete_file
    jnc .rm_err
    mov esi, str_rm_ok
    mov al, 2
    call term_print
    ret
.rm_err:
    mov esi, str_cat_nf
    mov al, 4
    call term_print
    ret

cmd_save:
    cmp byte [fs_mounted], 1
    jne .sv_nm
    call fs_save_all_state
    mov esi, str_sv_ok
    mov al, 2
    call term_print
    ret
.sv_nm:
    mov esi, str_dk_mnt_n
    mov al, 3
    call term_print
    ret

cmd_install:
    cmp byte [esi], 0
    je .list_drives
    mov edi, str_fmt_yes
    call str_icmp_eq
    jc .inst_0
    mov al, [esi]
    cmp al, '0'
    jb .list_drives
    cmp al, '3'
    ja .list_drives
    sub al, '0'
    movzx ebx, al
    inc esi
    cmp byte [esi], ' '
    jne .list_drives
.sp:
    inc esi
    cmp byte [esi], ' '
    je .sp
    mov edi, str_fmt_yes
    call str_icmp_eq
    jnc .list_drives
    mov eax, ebx
    jmp .do_inst
.inst_0:
    xor eax, eax
.do_inst:
    push eax
    mov esi, str_inst_start
    mov al, 1
    call term_print
    call term_live_flush
    pop eax
    call hdd_install_to_drive
    jnc .inst_err
    mov esi, [hi_status_ptr]
    mov al, 2
    call term_print
    ret
.inst_err:
    mov esi, [hi_status_ptr]
    mov al, 4
    call term_print
    ret
.list_drives:
    mov esi, str_inst_hdr
    mov al, 1
    call term_print
    cmp byte [ata_drive_count], 0
    jne .ld_lp
    mov esi, str_hi_nodrv
    mov al, 4
    call term_print
    ret
.ld_lp:
    xor ecx, ecx
.ld_i:
    movzx eax, byte [ata_drive_count]
    cmp ecx, eax
    jae .ld_warn
    imul ebx, ecx, ATA_DRV_SZ
    add ebx, ata_drive_table
    mov edi, term_tmp_line
    mov byte [edi + 0], ' '
    mov byte [edi + 1], ' '
    mov al, cl
    add al, '0'
    mov [edi + 2], al
    mov word [edi + 3], ': '
    add edi, 5
    push esi
    lea esi, [ebx + 16]
    call copy_z_adv
    mov word [edi], ' ('
    add edi, 2
    cmp byte [ebx + AD_TYPE], ATA_TYPE_ATAPI
    jne .ld_hdd_sz
    mov esi, str_dm_opt_sz
    call copy_z_adv
    jmp .ld_sz_d
.ld_hdd_sz:
    mov eax, [ebx + 12]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov dword [edi], ' MB)'
    mov byte [edi + 4], 0
    jmp .ld_pr
.ld_sz_d:
    mov word [edi], ')'
    mov byte [edi + 1], 0
.ld_pr:
    pop esi
    push esi
    push ecx
    mov esi, term_tmp_line
    mov al, 0
    call term_print
    pop ecx
    pop esi
    inc ecx
    jmp .ld_i
.ld_warn:
    mov esi, str_inst_warn
    mov al, 3
    call term_print
    ret

cmd_greenhouse:
    cmp byte [esi], 0
    je .gh_open
    mov edi, gh_url_buf
    xor ecx, ecx
.gh_cp:
    lodsb
    test al, al
    jz .gh_cpd
    cmp al, ' '
    je .gh_cpd
    cmp ecx, GH_URL_MAX - 1
    jae .gh_cpd
    mov [edi], al
    inc edi
    inc ecx
    jmp .gh_cp
.gh_cpd:
    mov byte [edi], 0
    mov [gh_url_len], ecx
    mov edi, WIN_GREENHOUSE
    call win_restore_and_focus
    call term_live_flush
    call gh_fetch_status
    jmp .gh_stat
.gh_open:
    call gh_open_window
.gh_stat:
    mov esi, gh_status_msg
    mov al, 2
    cmp byte [gh_http_ok], 1
    je .gh_pr
    mov al, 3
.gh_pr:
    call term_print
    mov byte [gui_full_dirty], 1
    ret

cmd_gcal:
    cmp byte [esi], 0
    je .gc_status

    mov edi, str_gc_s_sync
    call str_icmp_eq
    jc .gc_sync
    mov edi, str_gc_s_demo
    call str_icmp_eq
    jc .gc_demo
    mov edi, str_gc_s_save
    call str_icmp_eq
    jc .gc_save
    mov edi, str_gc_s_mode
    call str_prefix_ci
    jc .gc_mode
    mov edi, str_gc_s_url
    call str_prefix_ci
    jc .gc_url
    mov edi, str_gc_s_tok
    call str_prefix_ci
    jc .gc_tok
    mov edi, str_gc_s_tz
    call str_prefix_ci
    jc .gc_tz
    mov esi, str_gc_cli_us
    mov al, 3
    call term_print
    ret

.gc_sync:
    call gcal_sync_current_view
    mov esi, gcal_status_buf
    mov al, 2
    call term_print
    ret
.gc_demo:
    call gcal_load_demo_ics
    mov esi, gcal_status_buf
    mov al, 2
    call term_print
    ret
.gc_save:
    call fs_save_gcal
    mov esi, str_gc_cli_sv
    mov al, 2
    call term_print
    ret
.gc_mode:
    add esi, 5
    mov edi, str_gc_m_off
    call str_icmp_eq
    jnc .gm1
    mov byte [gcal_mode], 0
    jmp .gc_status
.gm1:
    mov edi, str_gc_m_br
    call str_icmp_eq
    jnc .gm2
    mov byte [gcal_mode], 1
    jmp .gc_status
.gm2:
    mov edi, str_gc_m_oa
    call str_icmp_eq
    jnc .gm3
    mov byte [gcal_mode], 2
    jmp .gc_status
.gm3:
    mov edi, str_gc_m_ics
    call str_icmp_eq
    jnc .gc_usage
    mov byte [gcal_mode], 3
    jmp .gc_status
.gc_url:
    add esi, 4
    mov edi, gcal_url
    mov ecx, GCAL_URL_MAX
    call gcal_copy_n
    jmp .gc_status
.gc_tok:
    add esi, 6
    mov edi, gcal_token
    mov ecx, GCAL_TOK_MAX
    call gcal_copy_n
    jmp .gc_status
.gc_tz:
    add esi, 3
    call gcal_parse_sint
    mov [gcal_tz_offset], eax
    jmp .gc_status
.gc_usage:
    mov esi, str_gc_cli_us
    mov al, 3
    call term_print
    ret
.gc_status:
    mov esi, str_gc_cli_st
    mov al, 2
    cmp byte [gcal_selftest_ok], 1
    je .gs_d
    mov esi, str_gc_cli_sf
    mov al, 4
.gs_d:
    call term_print
    mov edi, term_tmp_line
    mov esi, str_gc_cli_m
    call copy_z_adv
    movzx eax, byte [gcal_mode]
    add al, '0'
    mov [edi], al
    mov byte [edi + 1], 0
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    mov edi, term_tmp_line
    mov esi, str_gc_cli_tz
    call copy_z_adv
    mov eax, [gcal_tz_offset]
    call gcal_fmt_sint
    mov esi, term_tmp_line
    xor al, al
    call term_print
    mov esi, gcal_status_buf
    mov al, 2
    call term_print
    ret

cmd_gemini:
    cmp byte [esi], 0
    jne .g_arg
    mov edi, WIN_GEMINI
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    ret
.g_arg:
    mov edi, str_gs_key
    call str_prefix_ci
    jc .g_key
    mov edi, str_gs_mod
    call str_prefix_ci
    jc .g_mod
    mov edi, str_gs_ask
    call str_prefix_ci
    jc .g_ask
    mov esi, str_gm_usage
    mov al, 3
    call term_print
    ret
.g_key:
    add esi, 4
    mov edi, gem_key_buf
    xor ecx, ecx
.gk_cp:
    lodsb
    test al, al
    jz .gk_d
    cmp al, ' '
    je .gk_d
    cmp ecx, GEM_KEY_MAX - 1
    jae .gk_d
    mov [edi], al
    inc edi
    inc ecx
    jmp .gk_cp
.gk_d:
    mov byte [edi], 0
    mov [gem_key_len], ecx
    call gem_save_key
    mov esi, str_gm_st_keysav
    mov al, 2
    call term_print
    ret
.g_mod:
    add esi, 6
    mov al, [esi]
    sub al, '0'
    cmp al, 3
    ja .gm_bad
    movzx eax, al
    mov [gem_model_idx], eax
    call gem_get_model_ptr
    mov al, 2
    call term_print
    ret
.gm_bad:
    mov esi, str_gm_usage
    mov al, 3
    call term_print
    ret
.g_ask:
    add esi, 4
    call gem_send_prompt
    mov esi, gem_reply_buf
    mov al, 1
    call term_print
    ret

cmd_tls:
    push esi
    cmp byte [tls_selftest_ok], 1
    jne .t_fail
    mov esi, str_tls_st_ok
    mov al, 2
    call term_print
    pop esi
    jmp .t_chk_arg
.t_fail:
    mov esi, str_tls_st_no
    mov al, 4
    call term_print
    movzx eax, byte [tls_st_step]
    mov edi, num_buf
    call fmt_dec
    mov esi, num_buf
    mov al, 3
    call term_print
    pop esi
    ret
.t_chk_arg:
    cmp byte [esi], 0
    jne .t_probe
    ret
.t_probe:
    mov edi, term_tmp_name
    mov ecx, 60
.t_cp:
    lodsb
    test al, al
    jz .t_cpd
    cmp al, '/'
    je .t_cpd
    cmp al, ' '
    je .t_cpd
    mov [edi], al
    inc edi
    dec ecx
    jnz .t_cp
.t_cpd:
    mov byte [edi], 0
    mov esi, str_tls_probing
    mov al, 1
    call term_print
    call term_live_flush
    mov esi, term_tmp_name
    call net_parse_ipv4
    jc .t_got_ip
    mov esi, term_tmp_name
    call net_dns_resolve
    jnc .t_dnsf
.t_got_ip:
    mov [http_req_ip], eax
    mov word [http_req_port], 443
    mov byte [http_req_use_tls], 1
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], term_tmp_name
    mov dword [http_req_path], str_tls_root
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 800
    call net_http_request
    jnc .t_hsf
    mov esi, http_status_str
    mov al, 2
    call term_print
    ret
.t_dnsf:
    mov esi, str_ns_fail
    mov al, 4
    call term_print
    ret
.t_hsf:
    mov esi, str_tls_hs_err
    mov al, 4
    call term_print
    mov eax, [tls_last_err]
    mov edi, num_buf
    call fmt_dec
    mov esi, num_buf
    mov al, 3
    call term_print
    ret

; Execute a command string directly (used by GUI Run dialog)
term_exec_string:
    pushad
    mov edi, term_in_buf
    xor ecx, ecx
.es_cp:
    lodsb
    test al, al
    jz .es_d
    cmp ecx, TERM_IN_MAX - 1
    jae .es_d
    mov [edi], al
    inc edi
    inc ecx
    jmp .es_cp
.es_d:
    mov byte [edi], 0
    mov [term_in_len], ecx
    mov [term_in_cur], ecx
    test ecx, ecx
    jz .es_done
    mov edi, term_tmp_line
    mov esi, str_tm_prompt
    call copy_z_adv
    mov esi, term_in_buf
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    mov esi, term_in_buf
    call term_hist_push
    call term_dispatch
    mov byte [term_in_buf], 0
    mov dword [term_in_len], 0
    mov dword [term_in_cur], 0
.es_done:
    mov byte [gui_full_dirty], 1
    popad
    ret

copy_z_lim120:
    push eax
    push ecx
    mov ecx, 119
.l:
    lodsb
    test al, al
    jz .d
    mov [edi], al
    inc edi
    dec ecx
    jnz .l
.d:
    mov byte [edi], 0
    pop ecx
    pop eax
    ret

; ============================================================================
; draw_client_term: EAX=cx, EBX=cy, ECX=cw, EDX=ch
; ============================================================================
draw_client_term:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    ; Dynamic cols/rows from window size
    mov edi, ecx
    sub edi, 20
    shr edi, 3
    cmp edi, 20
    jae .c_ok
    mov edi, 20
.c_ok:
    cmp edi, 120
    jbe .c_cap
    mov edi, 120
.c_cap:
    mov [term_cols], edi

    mov edi, edx
    sub edi, TERM_STATUS_H + 10
    mov eax, edi
    xor edx, edx
    mov esi, 17
    div esi
    dec eax                             ; reserve 1 row for live prompt / partial line
    cmp eax, 6
    jae .r_ok
    mov eax, 6
.r_ok:
    mov [term_rows], eax

    ; Background fill
    mov eax, [cli_x]
    mov ebx, [cli_y]
    mov ecx, [cli_w]
    mov edx, [cli_h]
    mov esi, 0x0007121A
    call gfx_fill_rect

    ; Compute visible slice [start_idx .. end_idx)
    mov eax, [term_line_cnt]
    sub eax, [term_scroll_off]
    jns .end_ok
    xor eax, eax
.end_ok:
    mov [td_end_idx], eax
    mov edx, eax
    sub edx, [term_rows]
    jns .st_ok
    xor edx, edx
.st_ok:
    mov ebx, [cli_y]
    add ebx, 4
    mov ecx, edx
.line_loop:
    cmp ecx, [td_end_idx]
    jae .draw_live
    push ecx
    mov esi, ecx
    imul esi, TERM_LINE_SZ
    add esi, TERM_BUF_ADDR
    movzx edi, byte [esi]
    and edi, 7
    push dword [term_colors + edi*4]
    inc esi
    mov ecx, [term_cols]
    cmp ecx, 126
    jbe .dl_c1
    mov ecx, 126
.dl_c1:
    mov edi, term_draw_line
.dl_cp1:
    test ecx, ecx
    jz .dl_e1
    lodsb
    test al, al
    jz .dl_e1
    mov [edi], al
    inc edi
    dec ecx
    jmp .dl_cp1
.dl_e1:
    mov byte [edi], 0
    pop edi
    mov esi, term_draw_line
    mov eax, [cli_x]
    add eax, 6
    call gfx_draw_string
    add ebx, 17
    pop ecx
    inc ecx
    jmp .line_loop

.draw_live:
    ; Skip live prompt if scrolled up into history? Still show bottom line
    cmp byte [ssh_state], SSH_ST_SHELL
    je .draw_ssh_cur
    cmp byte [term_pw_mode], 1
    je .draw_pw_prompt

    ; Normal local prompt with cursor & horizontal scrolling
    mov eax, [cli_x]
    add eax, 6
    mov esi, str_tm_prompt
    mov edi, 0x0000F0FF
    call gfx_draw_string
    add eax, 80

    ; Visible chars in input line
    mov ecx, [term_cols]
    sub ecx, 11
    cmp ecx, 10
    jae .ic_ok
    mov ecx, 10
.ic_ok:
    mov edx, [term_in_cur]
    xor esi, esi                        ; input view offset
    cmp edx, ecx
    jb .vo_ok
    mov esi, edx
    sub esi, ecx
    inc esi
.vo_ok:
    push esi
    lea esi, [term_in_buf + esi]
    mov edi, term_draw_line
    mov ecx, [term_cols]
    sub ecx, 11
    cmp ecx, 126
    jbe .in_c1
    mov ecx, 126
.in_c1:
    test ecx, ecx
    jle .in_e1
.in_cp1:
    lodsb
    test al, al
    jz .in_e1
    mov [edi], al
    inc edi
    dec ecx
    jnz .in_cp1
.in_e1:
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 86
    mov esi, term_draw_line
    mov edi, 0x00FFFFFF
    call gfx_draw_string
    pop esi

    cmp dword [cur_win_active], 1
    jne .draw_scrollbar
    cmp byte [cursor_blink], 1
    jne .draw_scrollbar
    mov edx, [term_in_cur]
    sub edx, esi
    lea eax, [eax + edx*8]
    mov ecx, 8
    mov edx, 15
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    jmp .draw_scrollbar

.draw_ssh_cur:
    mov esi, term_cur_line
    mov edi, term_draw_line
    mov ecx, [term_cols]
    cmp ecx, 126
    jbe .sc_c1
    mov ecx, 126
.sc_c1:
    test ecx, ecx
    jz .sc_e1
.sc_cp1:
    lodsb
    test al, al
    jz .sc_e1
    mov [edi], al
    inc edi
    dec ecx
    jnz .sc_cp1
.sc_e1:
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 6
    movzx edi, byte [term_cur_attr]
    and edi, 7
    mov edi, [term_colors + edi*4]
    mov esi, term_draw_line
    call gfx_draw_string
    cmp dword [cur_win_active], 1
    jne .draw_scrollbar
    cmp byte [cursor_blink], 1
    jne .draw_scrollbar
    mov edx, [term_cur_col]
    lea eax, [eax + edx*8]
    mov ecx, 8
    mov edx, 15
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    jmp .draw_scrollbar

.draw_pw_prompt:
    mov edi, term_tmp_line
    mov esi, str_pw_pfx
    call copy_z_adv
    mov esi, ssh_p_user
    call copy_z_adv
    mov byte [edi], '@'
    inc edi
    mov esi, ssh_p_host
    call copy_z_adv
    mov word [edi], ': '
    mov byte [edi + 2], 0
    mov eax, [cli_x]
    add eax, 6
    mov esi, term_tmp_line
    mov edi, 0x00FFB800
    call gfx_draw_string
    push eax
    mov esi, term_tmp_line
    call str_len
    pop edx
    lea eax, [edx + eax*8]
    ; Draw masked '*' for each entered password char
    mov ecx, [term_pw_len]
    test ecx, ecx
    jz .pw_cur
    push eax
    mov edi, term_pw_stars
    cmp ecx, 48
    jbe .ps_ok
    mov ecx, 48
.ps_ok:
    mov al, '*'
    rep stosb
    mov byte [edi], 0
    pop eax
    mov esi, term_pw_stars
    mov edi, 0x00FFFFFF
    call gfx_draw_string
.pw_cur:
    cmp dword [cur_win_active], 1
    jne .draw_scrollbar
    cmp byte [cursor_blink], 1
    jne .draw_scrollbar
    mov ecx, [term_pw_len]
    lea eax, [eax + ecx*8]
    mov ecx, 8
    mov edx, 15
    mov esi, 0x00FFB800
    call gfx_fill_rect

.draw_scrollbar:
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 8
    mov ebx, [cli_y]
    mov ecx, 8
    mov edx, [cli_h]
    sub edx, TERM_STATUS_H
    mov esi, 0x000E2434
    call gfx_fill_rect

    ; Scroll thumb
    mov ecx, [term_line_cnt]
    cmp ecx, [term_rows]
    jbe .draw_status
    mov ebp, edx
    shr ebp, 2
    cmp ebp, 14
    jae .th_ok
    mov ebp, 14
.th_ok:
    mov ebx, [term_line_cnt]
    sub ebx, [term_rows]                ; max_scroll (> 0)
    jle .draw_status
    mov eax, ebx
    sub eax, [term_scroll_off]          ; pos = max_scroll - scroll_off
    jns .tp_ok
    xor eax, eax
.tp_ok:
    mov esi, edx                        ; track_h
    sub esi, ebp                        ; rng = track_h - thumb_h
    jns .tr_ok
    xor esi, esi
.tr_ok:
    push edx
    imul eax, esi                       ; pos * rng
    xor edx, edx
    div ebx                             ; (pos * rng) / max_scroll
    pop edx
    mov ebx, [cli_y]
    add ebx, eax
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 7
    mov ecx, 6
    mov edx, ebp
    mov esi, 0x0000A8C8
    call gfx_fill_rect

.draw_status:
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, TERM_STATUS_H
    mov ecx, [cli_w]
    mov edx, TERM_STATUS_H
    mov esi, 0x000C2030
    call gfx_fill_rect
    mov esi, 0x00244860
    call gfx_hline

    ; Left status text
    mov edi, term_tmp_line
    cmp byte [ssh_tcp_open], 1
    jne .st_local
    mov esi, str_sb_ssh
    call copy_z_adv
    mov esi, ssh_user_buf
    call copy_z_adv
    mov byte [edi], '@'
    inc edi
    mov esi, ssh_host_buf
    call copy_z_adv
    mov esi, str_sb_gcm
    cmp byte [ssh_tx_cipher], SSH_CIPHER_GCM
    je .st_c
    mov esi, str_sb_ctr
.st_c:
    call copy_z_adv
    jmp .st_scr
.st_local:
    mov esi, str_sb_local
    call copy_z_adv
    cmp byte [fs_mounted], 1
    jne .st_scr
    mov esi, str_sb_fs
    call copy_z_adv
.st_scr:
    cmp dword [term_scroll_off], 0
    je .st_end
    mov word [edi], ' -'
    add edi, 2
    mov eax, [term_scroll_off]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
.st_end:
    mov byte [edi], 0
    mov eax, [cli_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, TERM_STATUS_H - 3
    mov esi, term_tmp_line
    mov edi, 0x0000F0FF
    cmp byte [ssh_tcp_open], 1
    jne .st_col
    mov edi, 0x0050E890
.st_col:
    call gfx_draw_string

    ; Right status bar buttons: [Up] [Dn] [Clr] and [Disc] when SSH active
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 48
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, TERM_STATUS_H - 2
    mov ecx, 44
    mov edx, 18
    mov esi, str_tbtn_clr
    call draw_term_btn

    sub eax, 40
    mov ecx, 36
    mov esi, str_btn_dn
    call draw_term_btn

    sub eax, 40
    mov ecx, 36
    mov esi, str_btn_up
    call draw_term_btn

    cmp byte [ssh_tcp_open], 1
    jne .done
    sub eax, 56
    mov ecx, 52
    mov esi, str_btn_disc
    call draw_term_btn
.done:
    popad
    ret

draw_term_btn:
    pushad
    push esi
    mov esi, 0x00183448
    call gfx_fill_rect
    mov esi, 0x0000A8C8
    call gfx_rect_outline
    pop esi
    add eax, 6
    add ebx, 1
    mov edi, 0x00E0F0FF
    call gfx_draw_string
    popad
    ret

; ============================================================================
; Terminal State & Command Table
; ============================================================================
term_cols:          dd 74
term_rows:          dd 19
term_line_cnt:      dd 0
term_scroll_off:    dd 0
term_in_len:        dd 0
term_in_cur:        dd 0
term_arg_ptr:       dd 0
term_hist_cnt:      dd 0
term_hist_pos:      dd 0
term_cur_len:       dd 0
term_cur_col:       dd 0
term_cur_attr:      db 0
term_esc_state:     db 0
term_csi_len:       dd 0
term_pw_mode:       db 0
term_pw_action:     db 0
term_pw_len:        dd 0
term_redir_active:  db 0
term_redir_append:  db 0
term_redir_len:     dd 0
td_end_idx:         dd 0
tc_pfx_ptr:         dd 0
tc_pfx_len:         dd 0
tc_word_off:        dd 0
st_f_sz:            dd 0
st_f_lba:           dd 0
hd_off:             dd 0
hd_sz:              dd 0
ssh_pend_ip:        dd 0
ssh_opt_port:       dw 0
ssh_p_port:         dw 22
ping_target:        dd 0
ping_recv_cnt:      dd 0

term_csi_buf:       times 32 db 0
term_redir_file:    times 36 db 0
term_pw_stars:      times 52 db 0
ssh_p_user:         times 36 db 0

; 8-color ANSI SGR -> HackOS palette map (blk,red,grn,yel,blu,mag,cyn,wht)
term_ansi_map:      db 7, 4, 2, 3, 6, 5, 1, 0

term_colors:
    dd 0x00E0F0FF                       ; 0: white
    dd 0x0000F0FF                       ; 1: cyan
    dd 0x0050E890                       ; 2: green
    dd 0x00FFB800                       ; 3: amber
    dd 0x00FF5050                       ; 4: red
    dd 0x00E070FF                       ; 5: magenta
    dd 0x005599FF                       ; 6: blue
    dd 0x008899AA                       ; 7: gray

term_cmd_table:
    dd str_c_help,    cmd_help,      str_h_help
    dd str_c_hpkg,    cmd_hpkg,      str_h_hpkg
    dd str_c_smb,     cmd_smb,       str_h_smb
    dd str_c_barn,    cmd_barn,      str_h_barn
    dd str_c_doom,    cmd_doom,      str_h_doom
    dd str_c_wget,    cmd_wget,      str_h_wget
    dd str_c_curl,    cmd_curl,      str_h_curl
    dd str_c_ssh,     cmd_ssh,       str_h_ssh
    dd str_c_scp,     cmd_scp,       str_h_scp
    dd str_c_sftp,    cmd_sftp,      str_h_sftp
    dd str_c_hosts,   cmd_hosts,     str_h_hosts
    dd str_c_ping,    cmd_ping,      str_h_ping
    dd str_c_ifc,     cmd_ifconfig,  str_h_ifc
    dd str_c_wifi,    cmd_wifi,      str_h_wifi
    dd str_c_tls,     cmd_tls,       str_h_tls
    dd str_c_gem,     cmd_gemini,    str_h_gem
    dd str_c_gcal,    cmd_gcal,      str_h_gcal
    dd str_c_gh,      cmd_greenhouse, str_h_gh
    dd str_c_inst,    cmd_install,   str_h_inst
    dd str_c_dhcp,    cmd_dhcp,      str_h_dhcp
    dd str_c_ns,      cmd_nslookup,  str_h_ns
    dd str_c_dns,     cmd_dns,       str_h_dns
    dd str_c_arp,     cmd_arp,       str_h_arp
    dd str_c_browse,  cmd_browse,    str_h_browse
    dd str_c_js,      cmd_js,        str_h_js
    dd str_c_paint,   cmd_paint,     str_h_paint
    dd str_c_edit,    cmd_edit,      str_h_edit
    dd str_c_disk,    cmd_diskinfo,  str_h_disk
    dd str_c_lsblk,   cmd_diskinfo,  str_h_lsblk
    dd str_c_lsusb,   cmd_lsusb,     str_h_lsusb
    dd str_c_mount,   cmd_mount,     str_h_mount
    dd str_c_ota,     cmd_ota,       str_h_ota
    dd str_c_fmt,     cmd_format,    str_h_fmt
    dd str_c_ls,      cmd_ls,        str_h_ls
    dd str_c_cd,      cmd_cd,        str_h_cd
    dd str_c_pwd,     cmd_pwd,       str_h_pwd
    dd str_c_mkdir,   cmd_mkdir,     str_h_mkdir
    dd str_c_arch,    cmd_archinfo,  str_h_arch
    dd str_c_thr,     cmd_threads,   str_h_thr
    dd str_c_r3t,     cmd_r3test,    str_h_r3t
    dd str_c_cat,     cmd_cat,       str_h_cat
    dd str_c_write,   cmd_write,     str_h_write
    dd str_c_append,  cmd_append,    str_h_append
    dd str_c_touch,   cmd_touch,     str_h_touch
    dd str_c_cp,      cmd_cp,        str_h_cp
    dd str_c_mv,      cmd_mv,        str_h_mv
    dd str_c_rm,      cmd_rm,        str_h_rm
    dd str_c_stat,    cmd_stat,      str_h_stat
    dd str_c_sha256,  cmd_sha256,    str_h_sha256
    dd str_c_hex,     cmd_hexdump,   str_h_hex
    dd str_c_save,    cmd_save,      str_h_save
    dd str_c_hist,    cmd_history,   str_h_hist
    dd str_c_date,    cmd_date,      str_h_date
    dd str_c_mem,     cmd_mem,       str_h_mem
    dd str_c_cal,     cmd_calibrate, str_h_cal
    dd str_c_sys,     cmd_sysinfo,   str_h_sys
    dd str_c_pci,     cmd_pci,       str_h_pci
    dd str_c_echo,    cmd_echo,      str_h_echo
    dd str_c_chime,   cmd_chime,     str_h_chime
    dd str_c_cls,     cmd_clear,     str_h_cls
    dd str_c_reb,     cmd_reboot,    str_h_reb
    dd 0, 0, 0

; Command names & short help
str_c_smb:      db "smb", 0
str_h_smb:      db "SMB2/Samba share (status|connect|ls|cd|play|get)", 0
str_c_hpkg:     db "hpkg", 0
str_h_hpkg:     db "Direct package manager (repo|update|install|list|run)", 0
str_c_barn:     db "barn", 0
str_h_barn:     db "Barnmedia stream (host|ls|play|audio|seek|q|stop)", 0
str_c_doom:     db "doom", 0
str_h_doom:     db "Launch HackDOOM 3D raycaster", 0
cmd_doom:
    mov edi, WIN_DOOM
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    ret
str_c_js:       db "js", 0
str_h_js:       db "JavaScript engine (test | <expr>)", 0

; Helper: read next space-delimited token (or "..." / '...') from [ESI] -> EDI (max ECX)
smb_tok:
    push eax
    push ebx
    push ecx
    push edi
.sk:
    mov al, [esi]
    cmp al, ' '
    jne .chk_q
    inc esi
    jmp .sk
.chk_q:
    xor bl, bl
    cmp al, '"'
    je .open_q
    cmp al, 39                          ; single quote '
    jne .cp
.open_q:
    mov bl, al
    inc esi
.cp:
    mov al, [esi]
    test al, al
    jz .end
    test bl, bl
    jz .cp_sp
    cmp al, bl
    jne .cp_st
    inc esi
    jmp .end
.cp_sp:
    cmp al, ' '
    je .end
.cp_st:
    test ecx, ecx
    jz .cp_skip
    mov [edi], al
    inc edi
    dec ecx
.cp_skip:
    inc esi
    jmp .cp
.end:
    mov byte [edi], 0
    pop edi
    pop ecx
    pop ebx
    pop eax
    ret

; ----------------------------------------------------------------------------
; cmd_barn: Barnmedia live A/V stream CLI (host|ls|play|audio|seek|q|stop)
; ----------------------------------------------------------------------------
; Helper: parse decimal ASCII at ESI -> EAX
barn_parse_u32:
    push ebx
    push edx
    xor eax, eax
.l:
    movzx ebx, byte [esi]
    sub bl, '0'
    cmp bl, 9
    ja .d
    imul eax, 10
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .l
.d:
    pop edx
    pop ebx
    ret

cmd_barn:
    pushad
    mov [smb_cli_arg], esi
    cmp byte [esi], 0
    je .status
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok

    mov esi, smb_cli_tok
    mov edi, str_bn_host
    call str_icmp_eq
    jc .do_host
    mov edi, str_bn_ls
    call str_icmp_eq
    jc .do_ls
    mov edi, str_bn_play
    call str_icmp_eq
    jc .do_play
    mov edi, str_bn_audio
    call str_icmp_eq
    jc .do_audio
    mov edi, str_bn_seek
    call str_icmp_eq
    jc .do_seek
    mov edi, str_bn_q
    call str_icmp_eq
    jc .do_q
    mov edi, str_bn_stop
    call str_icmp_eq
    jc .do_stop
.status:
    mov esi, str_bn_st_hdr
    mov al, 1
    call term_print
    mov esi, barn_host
    cmp byte [esi], 0
    jne .st_h
    mov esi, smb_host_clean
.st_h:
    mov al, 0
    call term_print
    mov eax, [barn_quality_w]
    mov edi, num_buf
    call fmt_dec
    mov esi, num_buf
    mov al, 2
    call term_print
    popad
    ret

.do_host:
    mov esi, [smb_cli_arg]
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok
    mov edi, barn_host
    mov ecx, 62
    call smb_tok
    ; Parse optional :port
    mov word [barn_port], 8095
    mov esi, barn_host
.hp_l:
    lodsb
    test al, al
    jz .hp_ping
    cmp al, ':'
    jne .hp_l
    mov byte [esi - 1], 0
    call barn_parse_u32
    test eax, eax
    jz .hp_ping
    mov [barn_port], ax
.hp_ping:
    call hkav_ping
    jnc .ping_fail
    mov esi, str_hkav_ping_ok
    mov al, 2
    call term_print
    popad
    ret
.ping_fail:
    mov esi, str_bn_err_ping
    mov al, 4
    call term_print
    popad
    ret

.do_ls:
    mov esi, [smb_cli_arg]
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok
    mov edi, shs_buf                    ; share
    mov ecx, 46
    call smb_tok
    mov edi, term_tmp_name              ; rel path
    mov ecx, 66
    call smb_tok
    mov esi, shs_buf
    mov edx, term_tmp_name
    call hkav_http_browse
    jnc .ls_err
    popad
    ret
.ls_err:
    mov esi, str_hkav_st_err
    mov al, 4
    call term_print
    popad
    ret

.do_play:
    xor bl, bl
    jmp .play_common
.do_audio:
    mov bl, 1
.play_common:
    push ebx
    mov esi, [smb_cli_arg]
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok                        ; skip play/audio
    mov edi, shs_buf                    ; share
    mov ecx, 46
    call smb_tok
    mov edi, smb_cli_tok                ; path
    mov ecx, 94
    call smb_tok
    push esi
    mov edi, term_tmp_name              ; optional start_sec
    mov ecx, 16
    call smb_tok
    mov esi, term_tmp_name
    xor eax, eax
    cmp byte [esi], 0
    je .pc_go
    call barn_parse_u32
.pc_go:
    pop esi
    pop ebx
    mov esi, shs_buf
    mov edx, smb_cli_tok
    call hkav_open_stream
    jnc .pc_err
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    mov esi, str_hkav_st_live
    mov al, 2
    call term_print
    mov byte [gui_full_dirty], 1
    popad
    ret
.pc_err:
    mov esi, str_hkav_st_err
    mov al, 4
    call term_print
    popad
    ret

.do_seek:
    mov esi, [smb_cli_arg]
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok
    mov edi, smb_cli_tok
    mov ecx, 16
    call smb_tok
    mov esi, smb_cli_tok
    call barn_parse_u32
    call hkav_seek_abs
    popad
    ret

.do_q:
    mov esi, [smb_cli_arg]
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok
    mov edi, smb_cli_tok
    mov ecx, 16
    call smb_tok
    mov esi, smb_cli_tok
    call barn_parse_u32
    cmp eax, 360
    je .q_360
    mov dword [barn_quality_w], 320
    mov esi, str_bn_q240
    jmp .q_pr
.q_360:
    mov dword [barn_quality_w], 480
    mov esi, str_bn_q360
.q_pr:
    mov al, 2
    call term_print
    popad
    ret

.do_stop:
    call hkav_stop
    mov esi, str_bn_stopped
    mov al, 1
    call term_print
    popad
    ret

str_bn_host:     db "host", 0
str_bn_ls:       db "ls", 0
str_bn_play:     db "play", 0
str_bn_audio:    db "audio", 0
str_bn_seek:     db "seek", 0
str_bn_q:        db "q", 0
str_bn_stop:     db "stop", 0
str_bn_st_hdr:   db "Barnmedia server (host/width):", 0
str_bn_err_ping: db "Barnmedia server unreachable.", 0
str_bn_q240:     db "Quality set: 320x240", 0
str_bn_q360:     db "Quality set: 480x360", 0
str_bn_stopped:  db "Stream stopped.", 0

cmd_smb:
    pushad
    mov [smb_cli_arg], esi
    cmp byte [esi], 0
    je .status

    ; Extract subcommand token into smb_cli_tok
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok

    ; "status"
    mov esi, smb_cli_tok
    mov edi, str_smbc_stat
    call str_icmp_eq
    jc .status

    ; "scan [port]"
    mov edi, str_smbc_scan
    call str_icmp_eq
    jc .scan

    ; "shares [host[:port]] [user] [pass]"
    mov edi, str_smbc_shares
    call str_icmp_eq
    jc .shares

    ; "connect <host[:port]> <share> [user] [pass]"
    mov edi, str_smbc_conn
    call str_icmp_eq
    jc .connect

    ; "ls"
    mov edi, str_smbc_ls
    call str_icmp_eq
    jc .list

    ; "cd <dir>"
    mov edi, str_smbc_cd
    call str_icmp_eq
    jc .cd

    ; "play <file>"
    mov edi, str_smbc_play
    call str_icmp_eq
    jc .play

    ; "get <remote> [local]"
    mov edi, str_smbc_get
    call str_icmp_eq
    jc .get

.status:
    mov esi, str_smbc_hdr
    mov al, 1
    call term_print
    mov esi, str_smbc_cr_ok
    mov al, 2
    cmp byte [smb_crypto_ok], 1
    je .st_cr
    mov esi, str_smbc_cr_no
    mov al, 4
.st_cr:
    call term_print
    mov esi, [smb_status_ptr]
    mov al, 0
    call term_print
    mov esi, str_smbc_usage
    mov al, 3
    call term_print
    popad
    ret

.scan:
    mov esi, [smb_cli_arg]
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok                        ; skip "scan"
    mov edi, smb_cli_tok
    mov ecx, 15
    call smb_tok                        ; optional port
    xor eax, eax
    cmp byte [smb_cli_tok], 0
    je .sc_go
    mov esi, smb_cli_tok
.sc_pd:
    mov bl, [esi]
    cmp bl, '0'
    jb .sc_go
    cmp bl, '9'
    ja .sc_go
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .sc_pd
.sc_go:
    push eax
    mov esi, str_smbc_scanning
    mov al, 3
    call term_print
    call term_live_flush
    pop eax
    call smb_scan_lan
    jnc .sc_err
    cmp dword [smb_host_count], 0
    je .sc_none
    xor ecx, ecx
.sc_l:
    cmp ecx, [smb_host_count]
    jae .done
    cmp ecx, 24
    jae .done
    imul esi, ecx, SMB_HOST_ENT_SZ
    add esi, SMB_HOST_TABLE
    push esi
    mov edi, term_tmp_line
    mov byte [edi], ' '
    mov byte [edi + 1], ' '
    add edi, 2
    add esi, 36                         ; ip_str
    call copy_z_adv
    pop esi
    push esi
    movzx eax, word [esi + 54]          ; port
    cmp eax, 445
    je .sc_np
    test eax, eax
    jz .sc_np
    mov byte [edi], ':'
    inc edi
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
.sc_np:
    mov byte [edi], ' '
    mov byte [edi + 1], ' '
    add edi, 2
    pop esi
    add esi, 4                          ; name
    cmp byte [esi], 0
    je .sc_def
    call copy_z_adv
    jmp .sc_p
.sc_def:
    mov esi, str_smb_srv_d
    call copy_z_adv
.sc_p:
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    inc ecx
    jmp .sc_l
.sc_none:
    mov esi, str_smb_st_sc0
    mov al, 3
    call term_print
    jmp .done
.sc_err:
    mov esi, [smb_status_ptr]
    mov al, 4
    call term_print
    jmp .done

.shares:
    mov esi, [smb_cli_arg]
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok                        ; skip "shares"
    mov edi, smb_cli_tok
    mov ecx, 62
    call smb_tok                        ; optional host[:port]
    cmp byte [smb_cli_tok], 0
    je .sh_run
    push esi
    mov esi, smb_cli_tok
    mov edi, smb_host
    call copy_z_adv
    mov byte [edi], 0
    pop esi
    mov edi, smb_cli_tok
    mov ecx, 46
    call smb_tok                        ; optional user
    cmp byte [smb_cli_tok], 0
    je .sh_run
    push esi
    mov esi, smb_cli_tok
    mov edi, smb_user
    call copy_z_adv
    mov byte [edi], 0
    pop esi
    mov edi, smb_cli_tok
    mov ecx, 46
    call smb_tok                        ; optional pass
    mov esi, smb_cli_tok
    mov edi, smb_pass
    call copy_z_adv
    mov byte [edi], 0
.sh_run:
    mov esi, str_smbc_enum
    mov al, 3
    call term_print
    call term_live_flush
    call smb_enum_shares
    jnc .sh_err
    cmp dword [smb_share_count], 0
    je .sh_none
    xor ecx, ecx
.sh_l:
    cmp ecx, [smb_share_count]
    jae .done
    cmp ecx, 24
    jae .done
    imul esi, ecx, SMB_SHARE_ENT_SZ
    add esi, SMB_SHARE_TABLE
    mov edi, term_tmp_line
    mov byte [edi], ' '
    mov byte [edi + 1], ' '
    add edi, 2
    mov eax, [esi + 88]                 ; type
    push esi
    mov esi, str_smb_t_dsk
    mov bl, 2
    test eax, eax
    jz .sh_tg
    test eax, 0x80000000
    jnz .sh_hid
    cmp eax, 1
    jne .sh_ip
    mov esi, str_smb_t_prn
    mov bl, 0
    jmp .sh_tg
.sh_ip:
    mov esi, str_smb_t_ipc
    mov bl, 0
    jmp .sh_tg
.sh_hid:
    mov esi, str_smb_t_hid
    mov bl, 3
    and eax, 0x7FFFFFFF
    cmp eax, 3
    jne .sh_tg
    mov esi, str_smb_t_ipc
    mov bl, 0
.sh_tg:
    call copy_z_adv
    mov byte [edi], ' '
    inc edi
    pop esi
    push esi
    call copy_z_adv
    pop esi
    cmp byte [esi + 48], 0
    je .sh_end
    mov byte [edi], ' '
    mov byte [edi + 1], '-'
    mov byte [edi + 2], ' '
    add edi, 3
    add esi, 48
    call copy_z_adv
.sh_end:
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, bl
    call term_print
    inc ecx
    jmp .sh_l
.sh_none:
    mov esi, str_smb_no_s
    mov al, 3
    call term_print
    jmp .done
.sh_err:
    mov esi, [smb_status_ptr]
    mov al, 4
    call term_print
    jmp .done

.connect:
    mov esi, [smb_cli_arg]
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok                        ; skip "connect"
    mov edi, smb_host
    mov ecx, 62
    call smb_tok
    mov edi, smb_share
    mov ecx, 46
    call smb_tok
    mov edi, smb_user
    mov ecx, 46
    call smb_tok
    mov edi, smb_pass
    mov ecx, 46
    call smb_tok
    mov esi, str_smb_st_conn
    mov al, 3
    call term_print
    call term_live_flush
    call smb_connect_share
    jnc .conn_fail
    mov esi, str_smbc_auth_ok
    mov al, 2
    call term_print
    jmp .list_show
.conn_fail:
    mov esi, [smb_status_ptr]
    mov al, 4
    call term_print
    popad
    ret

.cd:
    mov esi, [smb_cli_arg]
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok
    mov edi, smb_cli_tok
    mov ecx, 60
    call smb_tok
    cmp byte [smb_cli_tok], 0
    je .list_show
    mov esi, smb_cli_tok
    call smb_cd_and_list
    jmp .list_show

.list:
    call smb_list_dir
.list_show:
    cmp byte [smb_connected], 1
    jne .not_conn
    xor ecx, ecx
.ls_l:
    cmp ecx, [smb_dir_count]
    jae .done
    cmp ecx, 24
    jae .done
    imul esi, ecx, SMB_DIR_ENT_SZ
    add esi, SMB_DIR_TABLE
    mov edi, term_tmp_line
    cmp byte [esi + 108], 1
    jne .ls_f
    push esi
    mov esi, str_smbc_dirp
    call copy_z_adv
    pop esi
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    jmp .ls_nx
.ls_f:
    push esi
    mov esi, str_smbc_filp
    call copy_z_adv
    pop esi
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 0
    call term_print
.ls_nx:
    inc ecx
    jmp .ls_l

.play:
    mov esi, [smb_cli_arg]
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok
    mov edi, smb_cli_tok
    mov ecx, 90
    call smb_tok
    cmp byte [smb_cli_tok], 0
    je .done
    mov esi, smb_cli_tok
    call smb_build_rel_path
    ; Auto-upgrade videos / unsupported audio to live Barnmedia HKAV stream!
    mov esi, smb_cli_tok
    call files_classify_ext
    cmp al, 5
    jne .pl_not_vid
    mov bl, 0
    call hkav_open_smb_file
    jnc .pl_direct
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    mov esi, str_hkav_st_live
    mov al, 2
    call term_print
    mov byte [gui_full_dirty], 1
    popad
    ret
.pl_not_vid:
    cmp al, 1
    jne .pl_direct
    ; Probe first 4 KB: if unsupported codec (FLAC/M4B/M4A/Opus/Ogg), stream live audio
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, MEDIA_FILE_BUF
    mov ecx, 4096
    call smb_read_file
    jnc .io_err
    mov esi, MEDIA_FILE_BUF
    mov ecx, eax
    push eax
    call audio_probe_mem
    pop eax
    jc .pl_direct_sz
    mov bl, 1
    call hkav_open_smb_file
    jnc .pl_direct_err
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    mov esi, str_hkav_st_live
    mov al, 2
    call term_print
    mov byte [gui_full_dirty], 1
    popad
    ret
.pl_direct_sz:
    cmp dword [smb_cur_eof_hi], 0
    jne .pl_aud_live
    cmp dword [smb_cur_eof_lo], MEDIA_FILE_MAX
    jbe .pl_direct
.pl_aud_live:
    mov bl, 1
    call hkav_open_smb_file
    jnc .pl_direct
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    mov esi, str_hkav_st_live
    mov al, 2
    call term_print
    mov byte [gui_full_dirty], 1
    popad
    ret
.pl_direct_err:
    call smb_ensure_connected
    jmp .play_err
.pl_direct:
    call smb_ensure_connected
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, MEDIA_FILE_BUF
    mov ecx, MEDIA_FILE_MAX
    call smb_read_file
    jnc .io_err
    mov esi, MEDIA_FILE_BUF
    mov ecx, eax
    mov edx, smb_cli_tok
    call media_open_and_play_mem
    jnc .play_err
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    mov esi, str_smbc_playing
    mov al, 2
    call term_print
    mov byte [gui_full_dirty], 1
    popad
    ret
.play_err:
    mov esi, [audio_err_ptr]
    mov al, 1
    call term_print
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    popad
    ret

.get:
    mov esi, [smb_cli_arg]
    mov edi, smb_cli_tok
    mov ecx, 31
    call smb_tok
    mov edi, smb_cli_tok
    mov ecx, 90
    call smb_tok
    cmp byte [smb_cli_tok], 0
    je .done
    mov esi, smb_cli_tok
    call smb_build_rel_path
    mov esi, SMB_WORK_BUF + SMBW_PATH_REL
    mov edi, MEDIA_FILE_BUF
    mov ecx, MEDIA_FILE_MAX
    call smb_read_file
    jnc .io_err
    mov esi, smb_cli_tok
    mov edx, MEDIA_FILE_BUF
    mov ecx, eax
    mov bl, 1
    call fs_write_large
    jnc .fs_err
    mov esi, str_smb_st_got
    mov al, 2
    call term_print
    popad
    ret
.fs_err:
    mov esi, str_dl_fserr
    mov al, 4
    call term_print
    popad
    ret

.not_conn:
    mov esi, str_smb_st_idle
    mov al, 4
    call term_print
    jmp .done
.io_err:
    mov esi, str_smbc_ioerr
    mov al, 4
    call term_print
    jmp .done
.fmt_err:
    mov esi, str_md_st_fmt_err
    mov al, 4
    call term_print
.done:
    popad
    ret

smb_cli_arg:    dd 0
str_smbc_stat:  db "status", 0
str_smbc_scan:  db "scan", 0
str_smbc_shares: db "shares", 0
str_smbc_conn:  db "connect", 0
str_smbc_ls:    db "ls", 0
str_smbc_cd:    db "cd", 0
str_smbc_play:  db "play", 0
str_smbc_get:   db "get", 0
str_smbc_hdr:   db "SMB2 / Samba LAN Client (NTLMv2)", 0
str_smbc_usage: db "Usage: smb scan|shares|connect|ls|cd|play|get", 0
str_smbc_scanning: db "Scanning LAN for SMB/Samba servers...", 0
str_smbc_enum:  db "Enumerating SMB shares via IPC$/srvsvc...", 0
str_smbc_cr_ok: db "Crypto: MD4/MD5/HMAC-MD5 PASS", 0
str_smbc_cr_no: db "Crypto: SELF-TEST FAIL", 0
str_smbc_auth_ok: db "SMB2 AUTH OK! Share mounted.", 0
str_smbc_dirp:  db "[DIR] ", 0
str_smbc_filp:  db "      ", 0
str_smbc_playing: db "Streaming SMB2 audio via AC'97!", 0
str_smbc_ioerr: db "ERR: SMB2 read failed.", 0

; ----------------------------------------------------------------------------
; wget / curl — Terminal HTTP/HTTPS URL Downloader (v0.14.2)
;   wget <url> [filename]
;   curl [-o file | -i | -p | -b] <url>
; Supports http:// & https:// (TLS 1.3), custom :port, 3xx redirects (4 hops),
; HackFS save (<=64 KB), direct Media Player playback (-p), & Browser open (-b).
; Uses existing high-RAM buffers (HTML_BUF_ADDR / HTML_BODY_BUF, 250 KB cap).
; ----------------------------------------------------------------------------
cmd_wget:
    pushad
    mov [dl_arg_ptr], esi
    mov byte [dl_mode], 1               ; 1 = save to HackFS
    mov byte [dl_out_name], 0
    mov byte [media_url_buf], 0

    mov esi, [dl_arg_ptr]
    mov edi, media_url_buf
    mov ecx, 120
    call smb_tok
    mov [dl_arg_ptr], esi
    cmp byte [media_url_buf], 0
    jne .got_url
    mov esi, str_wget_usage
    mov al, 3
    call term_print
    popad
    ret
.got_url:
    ; Optional second arg: output filename
    mov esi, [dl_arg_ptr]
    mov edi, dl_out_name
    mov ecx, 31
    call smb_tok
    jmp dl_run

cmd_curl:
    pushad
    mov [dl_arg_ptr], esi
    mov byte [dl_mode], 0               ; 0=print, 1=save, 2=info, 3=play, 4=browse
    mov byte [dl_out_name], 0
    mov byte [media_url_buf], 0
.opt_l:
    mov esi, [dl_arg_ptr]
    mov edi, smb_cli_tok
    mov ecx, 94
    call smb_tok
    mov [dl_arg_ptr], esi
    cmp byte [smb_cli_tok], 0
    je .usage
    cmp byte [smb_cli_tok], '-'
    jne .is_url
    mov al, [smb_cli_tok + 1]
    cmp al, 'o'
    jne .f_i
    mov byte [dl_mode], 1
    mov esi, [dl_arg_ptr]
    mov edi, dl_out_name
    mov ecx, 31
    call smb_tok
    mov [dl_arg_ptr], esi
    jmp .opt_l
.f_i:
    cmp al, 'i'
    jne .f_p
    mov byte [dl_mode], 2
    jmp .opt_l
.f_p:
    cmp al, 'p'
    jne .f_b
    mov byte [dl_mode], 3
    jmp .opt_l
.f_b:
    cmp al, 'b'
    jne .usage
    mov byte [dl_mode], 4
    jmp .opt_l
.is_url:
    mov esi, smb_cli_tok
    mov edi, media_url_buf
    call copy_z_adv
    mov byte [edi], 0
    jmp dl_run
.usage:
    mov esi, str_curl_usage
    mov al, 3
    call term_print
    popad
    ret

; Shared downloader execution (tail-jumped from cmd_wget/cmd_curl -> pushad active)
dl_run:
    mov dword [dl_hops], 0
    ; Derive default filename if mode=save and none given
    cmp byte [dl_mode], 1
    jne .do_fetch
    cmp byte [dl_out_name], 0
    jne .do_fetch
    call dl_derive_name

.do_fetch:
    mov esi, str_dl_fetching
    mov edi, term_tmp_line
    call copy_z_adv
    mov esi, media_url_buf
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    call term_live_flush

    ; Parse URL in media_url_buf -> http_req_use_tls, http_req_port, md_host_buf, md_path_buf
    call dl_parse_url
    jnc .bad_url

    ; Parse literal IPv4 first; fall back to DNS for hostnames
    mov esi, md_host_buf
    call net_parse_ipv4
    jc .ip_ok
    call net_dns_resolve
    jnc .dns_err
.ip_ok:
    mov [http_req_ip], eax

    ; Route large downloads (wget/curl -o/curl -p) into 16 MB MEDIA_* buffers
    cmp byte [dl_mode], 1
    je .use_big_buf
    cmp byte [dl_mode], 3
    je .use_big_buf
    mov dword [dl_raw_buf], HTML_BUF_ADDR
    mov dword [dl_body_buf], HTML_BODY_BUF
    mov dword [dl_max_len], 250000
    jmp .buf_ready
.use_big_buf:
    call ac97_stop_stream
    mov byte [audio_mp3_stream], 0
    mov byte [audio_mp3_eof], 1
    mov byte [media_state], MEDIA_STOPPED
    mov dword [dl_raw_buf], MEDIA_PCM_BUF
    mov dword [dl_body_buf], MEDIA_FILE_BUF
    mov dword [dl_max_len], MEDIA_FILE_MAX - 1
.buf_ready:
    ; Configure net_http_request
    mov eax, [dl_raw_buf]
    mov [http_raw_dst], eax
    mov eax, [dl_body_buf]
    mov [http_body_dst], eax
    mov eax, [dl_max_len]
    mov [http_max_len], eax
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], md_host_buf
    mov dword [http_req_path], md_path_buf
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 800
    call net_http_request
    jnc .net_err

    ; Follow 301/302/303/307/308 redirects (max 4 hops)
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
    jmp .got_resp

.try_redir:
    cmp dword [dl_hops], 4
    jae .got_resp
    call dl_extract_location
    jnc .got_resp
    inc dword [dl_hops]
    jmp .do_fetch

.got_resp:
    ; Print "HTTP <code> - <bytes> bytes"
    mov edi, term_tmp_line
    mov esi, str_dl_http
    call copy_z_adv
    mov eax, [http_status_code]
    call fmt_dec
    call dl_adv_edi
    mov esi, str_dl_dash
    call copy_z_adv
    mov eax, [http_last_body_len]
    call fmt_dec
    call dl_adv_edi
    mov esi, str_dl_bytes
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    cmp dword [http_status_code], 400
    jb .pr_st
    mov al, 4
.pr_st:
    call term_print

    mov eax, [http_last_body_len]
    mov bl, [dl_mode]
    cmp bl, 1
    je .save_fs
    cmp bl, 3
    je .play_media
    cmp bl, 4
    je .open_web

    ; Mode 0 (curl) / Mode 2 (curl -i): print body preview (up to 20 lines)
    test bl, bl
    jz .pr_body
    ; Print response status line if -i
    mov esi, http_status_str
    mov al, 7
    call term_print
.pr_body:
    call dl_print_preview
    popad
    ret

.save_fs:
    test eax, eax
    jz .empty_err
    mov ecx, eax
    mov esi, dl_out_name
    mov edx, [dl_body_buf]
    mov bl, 1
    call fs_write_large
    jnc .fs_err
    mov edi, term_tmp_line
    mov esi, str_dl_saved
    call copy_z_adv
    mov esi, dl_out_name
    call copy_z_adv
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    popad
    ret

.play_media:
    test eax, eax
    jz .empty_err
    mov esi, [dl_body_buf]
    mov ecx, eax
    mov edx, media_url_buf
    call media_open_and_play_mem
    pushfd
    mov edi, WIN_MEDIA
    call win_restore_and_focus
    popfd
    jnc .play_err
    mov esi, str_dl_playing
    mov al, 2
    call term_print
    popad
    ret
.play_err:
    mov esi, [audio_err_ptr]
    mov al, 4
    call term_print
    popad
    ret

.open_web:
    test eax, eax
    jz .empty_err
    mov esi, media_url_buf
    call files_open_web_html
    mov esi, str_dl_opened
    mov al, 2
    call term_print
    popad
    ret

.bad_url:
    mov esi, str_dl_badurl
    jmp .err_out
.dns_err:
    mov esi, str_dl_dnserr
    jmp .err_out
.net_err:
    mov esi, str_dl_neterr
    jmp .err_out
.empty_err:
    mov esi, str_dl_empty
    jmp .err_out
.fs_err:
    mov esi, str_dl_fserr
.err_out:
    mov al, 4
    call term_print
    popad
    ret

; Helper: advance EDI to NUL terminator
dl_adv_edi:
    cmp byte [edi], 0
    je .d
    inc edi
    jmp dl_adv_edi
.d: ret

; Helper: parse media_url_buf -> http_req_use_tls, http_req_port, md_host_buf, md_path_buf
dl_parse_url:
    pushad
    mov esi, media_url_buf
    mov byte [http_req_use_tls], 0
    mov word [http_req_port], 80
    cmp dword [esi], "http"
    jne .bad
    add esi, 4
    cmp byte [esi], 's'
    jne .no_tls
    inc esi
    mov byte [http_req_use_tls], 1
    mov word [http_req_port], 443
.no_tls:
    cmp byte [esi], ':'
    jne .bad
    inc esi
    cmp word [esi], "//"
    jne .bad
    add esi, 2
    mov edi, md_host_buf
    xor ecx, ecx
.hl:
    mov al, [esi]
    test al, al
    jz .hd
    cmp al, '/'
    je .hd
    cmp al, ':'
    je .port
    cmp al, '?'
    je .hd
    cmp ecx, 62
    jae .hd
    mov [edi], al
    inc edi
    inc esi
    inc ecx
    jmp .hl
.port:
    inc esi
    xor eax, eax
.pl:
    mov bl, [esi]
    cmp bl, '0'
    jb .pd
    cmp bl, '9'
    ja .pd
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .pl
.pd:
    test eax, eax
    jz .hd
    mov [http_req_port], ax
.hd:
    mov byte [edi], 0
    cmp byte [md_host_buf], 0
    je .bad
    mov edi, md_path_buf
    cmp byte [esi], '/'
    je .cp_p
    mov byte [edi], '/'
    inc edi
    cmp byte [esi], '?'
    jne .p_end
.cp_p:
    xor ecx, ecx
.cpl:
    mov al, [esi]
    test al, al
    jz .p_end
    cmp al, '#'
    je .p_end
    cmp ecx, 120
    jae .p_end
    mov [edi], al
    inc edi
    inc esi
    inc ecx
    jmp .cpl
.p_end:
    mov byte [edi], 0
    popad
    stc
    ret
.bad:
    popad
    clc
    ret

; Helper: derive HackFS filename from last '/' segment of media_url_buf
dl_derive_name:
    pushad
    mov esi, media_url_buf
    xor ebx, ebx                        ; last '/' after scheme://
    ; Skip scheme://
    mov ecx, 8
.sk:
    cmp byte [esi], 0
    je .chk
    cmp word [esi], "//"
    je .got_ss
    inc esi
    dec ecx
    jnz .sk
    jmp .chk
.got_ss:
    add esi, 2
.fd:
    lodsb
    test al, al
    jz .chk
    cmp al, '?'
    je .chk
    cmp al, '#'
    je .chk
    cmp al, '/'
    jne .fd
    mov ebx, esi
    jmp .fd
.chk:
    test ebx, ebx
    jz .def_n
    cmp byte [ebx], 0
    je .def_n
    cmp byte [ebx], '?'
    je .def_n
    mov esi, ebx
    mov edi, dl_out_name
    mov ecx, 30
.cp:
    lodsb
    test al, al
    jz .cd
    cmp al, '?'
    je .cd
    cmp al, '#'
    je .cd
    mov [edi], al
    inc edi
    dec ecx
    jnz .cp
.cd:
    mov byte [edi], 0
    cmp byte [dl_out_name], 0
    jne .done
.def_n:
    mov esi, str_dl_defname
    mov edi, dl_out_name
    call copy_z_adv
    mov byte [edi], 0
.done:
    popad
    ret

; Helper: scan HTTP headers in [dl_raw_buf][0..http_hdr_off) for Location:
dl_extract_location:
    pushad
    mov esi, [dl_raw_buf]
    mov ebp, esi
    add ebp, [http_hdr_off]
.ln:
    cmp esi, ebp
    jae .no
    mov edi, str_hdr_loc_ci
    call net_prefix_ci
    jc .got
.sk:
    cmp esi, ebp
    jae .no
    cmp byte [esi], 10
    je .nl
    inc esi
    jmp .sk
.nl:
    inc esi
    jmp .ln
.got:
    add esi, 9                          ; skip "location:"
.sp:
    cmp byte [esi], ' '
    je .spn
    cmp byte [esi], 9
    jne .val
.spn:
    inc esi
    jmp .sp
.val:
    cmp byte [esi], '/'
    je .rel
    cmp dword [esi], "http"
    jne .no
    mov edi, media_url_buf
    mov ecx, 120
.cpa:
    lodsb
    cmp al, 13
    je .end
    cmp al, 10
    je .end
    test al, al
    jz .end
    mov [edi], al
    inc edi
    dec ecx
    jnz .cpa
    jmp .end
.rel:
    ; Build scheme://host + relative path
    push esi
    mov edi, media_url_buf
    mov esi, str_dl_http_p
    cmp byte [http_req_use_tls], 1
    jne .rs
    mov esi, str_dl_https_p
.rs:
    call copy_z_adv
    mov esi, md_host_buf
    call copy_z_adv
    ; Preserve non-default port on relative Location: redirects
    movzx eax, word [http_req_port]
    cmp byte [http_req_use_tls], 1
    jne .rp_http
    cmp eax, 443
    je .rp_no
    jmp .rp_add
.rp_http:
    cmp eax, 80
    je .rp_no
.rp_add:
    mov byte [edi], ':'
    inc edi
    call fmt_dec
    call dl_adv_edi
.rp_no:
    pop esi
    mov ecx, 60
.cpr:
    lodsb
    cmp al, 13
    je .end
    cmp al, 10
    je .end
    test al, al
    jz .end
    mov [edi], al
    inc edi
    dec ecx
    jnz .cpr
.end:
    mov byte [edi], 0
    popad
    stc
    ret
.no:
    popad
    clc
    ret

; Helper: print up to 20 lines of HTML_BODY_BUF text preview to Terminal
dl_print_preview:
    pushad
    mov esi, HTML_BODY_BUF
    mov ecx, [http_last_body_len]
    cmp ecx, 1600
    jbe .len_ok
    mov ecx, 1600
.len_ok:
    xor ebx, ebx                        ; lines printed
.lp:
    test ecx, ecx
    jz .done
    cmp ebx, 20
    jae .more
    mov edi, term_tmp_line
    xor edx, edx
.ch:
    test ecx, ecx
    jz .fl
    mov al, [esi]
    inc esi
    dec ecx
    cmp al, 13
    je .ch
    cmp al, 10
    je .fl
    cmp al, 32
    jb .ch
    cmp al, 126
    ja .ch
    mov [edi], al
    inc edi
    inc edx
    cmp edx, 74
    jb .ch
.fl:
    mov byte [edi], 0
    push esi
    push ecx
    push ebx
    mov esi, term_tmp_line
    xor al, al
    call term_print
    pop ebx
    pop ecx
    pop esi
    inc ebx
    jmp .lp
.more:
    mov esi, str_dl_more
    mov al, 7
    call term_print
.done:
    popad
    ret

dl_arg_ptr:      dd 0
dl_hops:         dd 0
dl_raw_buf:      dd HTML_BUF_ADDR
dl_body_buf:     dd HTML_BODY_BUF
dl_max_len:      dd 250000
dl_mode:         db 0
dl_out_name:     times 36 db 0
str_c_wget:      db "wget", 0
str_h_wget:      db "<url> [file]", 0
str_c_curl:      db "curl", 0
str_h_curl:      db "[-o f|-p|-b|-i] <url>", 0
str_wget_usage:  db "Usage: wget <http://|https://url> [filename]", 0
str_curl_usage:  db "Usage: curl [-o file|-i|-p|-b] <url>", 0
str_dl_fetching: db "GET ", 0
str_dl_http:     db "HTTP ", 0
str_dl_dash:     db " - ", 0
str_dl_bytes:    db " B", 0
str_dl_saved:    db "Saved: ", 0
str_dl_trunc:    db "Note: clamped to 64KB HackFS limit.", 0
str_dl_playing:  db "Playing in Media Player 95!", 0
str_dl_opened:   db "Opened in Cyber Browser!", 0
str_dl_badurl:   db "ERR: Use http:// or https:// URL.", 0
str_dl_dnserr:   db "ERR: DNS lookup failed.", 0
str_dl_neterr:   db "ERR: HTTP/TLS request failed.", 0
str_dl_empty:    db "ERR: Empty response body.", 0
str_dl_fserr:    db "ERR: HackFS write failed (unmounted/full).", 0
str_dl_more:     db "... (use -o <file> or -b to view all)", 0
str_dl_defname:  db "download.bin", 0
str_hdr_loc_ci:  db "location:", 0
str_dl_http_p:   db "http://", 0
str_dl_https_p:  db "https://", 0

str_c_help:     db "help", 0
str_h_help:     db "[ssh|fs|net]", 0
str_c_ssh:      db "ssh", 0
str_h_ssh:      db "[-p port] user@host [cmd]", 0
str_c_scp:      db "scp", 0
str_h_scp:      db "copy files over SSH", 0
str_c_sftp:     db "sftp", 0
str_h_sftp:     db "ls/get/put/rm remote", 0
str_c_hosts:    db "hosts", 0
str_h_hosts:    db "SSH bookmarks", 0
str_c_ping:     db "ping", 0
str_h_ping:     db "<ip|host>", 0
str_c_ifc:      db "ifconfig", 0
str_h_ifc:      db "NIC & IP", 0
str_c_wifi:     db "wifi", 0
str_h_wifi:     db "[set|scan|connect]", 0
str_c_tls:      db "tls", 0
str_h_tls:      db "[host] TLS 1.3 test", 0
str_c_gem:      db "gemini", 0
str_h_gem:      db "Gemini AI", 0
str_c_gcal:     db "gcal", 0
str_h_gcal:     db "Gmail Calendar", 0
str_gc_s_sync:  db "sync", 0
str_gc_s_demo:  db "demo", 0
str_gc_s_save:  db "save", 0
str_gc_s_mode:  db "mode ", 0
str_gc_s_url:   db "url ", 0
str_gc_s_tok:   db "token ", 0
str_gc_s_tz:    db "tz ", 0
str_gc_m_off:   db "off", 0
str_gc_m_br:    db "bridge", 0
str_gc_m_oa:    db "oauth", 0
str_gc_m_ics:   db "ics", 0
str_gc_cli_st:  db "Self-test: PASS", 0
str_gc_cli_sf:  db "Self-test: FAIL", 0
str_gc_cli_m:   db "Mode (0=Off,1=Br,2=OA,3=ICS): ", 0
str_gc_cli_tz:  db "TZ offset: ", 0
str_gc_cli_sv:  db "Saved gcal.cfg to HackFS.", 0
str_gc_cli_us:  db "Usage: gcal [sync|demo|mode <off|bridge|oauth|ics>|url|token|tz|save]", 0
str_c_gh:       db "greenhouse", 0
str_h_gh:       db "Greenhouse Hub", 0
str_c_inst:     db "install", 0
str_h_inst:     db "[idx] YES", 0
str_c_dhcp:     db "dhcp", 0
str_h_dhcp:     db "request IP", 0
str_c_ns:       db "nslookup", 0
str_h_ns:       db "<domain>", 0
str_c_dns:      db "dns", 0
str_h_dns:      db "[flush|host]", 0
str_c_arp:      db "arp", 0
str_h_arp:      db "gateway MAC", 0
str_c_browse:   db "browse", 0
str_h_browse:   db "<url>", 0
str_c_paint:    db "paint", 0
str_h_paint:    db "[file.bmp] Paint", 0
str_c_edit:     db "edit", 0
str_h_edit:     db "[file] Notepad", 0
str_edit_ok:    db "Opened in Notepad.", 0
str_c_disk:     db "diskinfo", 0
str_c_lsblk:    db "lsblk", 0
str_h_lsblk:    db "List all connected storage drives", 0
str_c_mount:    db "mount", 0
str_h_mount:    db "Mount FAT32 drive (mount <0..3>)", 0
str_mnt_usage:  db "Usage: mount <0..3>", 0
str_c_ota:      db "ota", 0
str_h_ota:      db "Over-the-air OS updater (status|url|check|update|rollback)", 0
str_h_disk:     db "ATA/HackFS", 0
str_c_fmt:      db "format", 0
str_h_fmt:      db "YES", 0
str_c_ls:       db "ls", 0
str_h_ls:       db "list files", 0
str_c_cat:      db "cat", 0
str_h_cat:      db "<file>", 0
str_c_write:    db "write", 0
str_h_write:    db "<file> <text>", 0
str_c_append:   db "append", 0
str_h_append:   db "<file> <text>", 0
str_c_touch:    db "touch", 0
str_h_touch:    db "<file>", 0
str_c_cp:       db "cp", 0
str_h_cp:       db "<src> <dst>", 0
str_c_mv:       db "mv", 0
str_h_mv:       db "<src> <dst>", 0
str_c_rm:       db "rm", 0
str_h_rm:       db "<file>", 0
str_c_stat:     db "stat", 0
str_h_stat:     db "<file>", 0
str_c_sha256:   db "sha256", 0
str_h_sha256:   db "<file>", 0
str_c_hex:      db "hexdump", 0
str_h_hex:      db "<file> [off]", 0
str_c_save:     db "save", 0
str_h_save:     db "save OS state", 0
str_c_hist:     db "history", 0
str_h_hist:     db "command history", 0
str_c_date:     db "date", 0
str_h_date:     db "RTC date/time", 0
str_c_mem:      db "mem", 0
str_h_mem:      db "buffers & self-tests", 0
str_c_cal:      db "calibrate", 0
str_h_cal:      db "Wacom cal", 0
str_c_sys:      db "sysinfo", 0
str_h_sys:      db "CPU & uptime", 0
str_c_pci:      db "pci", 0
str_h_pci:      db "PCI devices", 0
str_c_echo:     db "echo", 0
str_h_echo:     db "<text>", 0
str_c_chime:    db "chime", 0
str_h_chime:    db "speaker test", 0
str_c_cls:      db "clear", 0
str_h_cls:      db "clear screen", 0
str_c_reb:      db "reboot", 0
str_h_reb:      db "restart", 0

str_hc_ssh:     db "ssh", 0
str_hc_fs:      db "fs", 0
str_hc_net:     db "net", 0
str_hsum_1:     db "  SSH : ssh scp sftp hosts (try 'help ssh')", 0
str_hsum_2:     db "  FS  : ls cat write append cp mv rm stat sha256 hexdump", 0
str_hsum_3:     db "  Net : ifconfig ping dhcp arp dns nslookup wifi tls", 0
str_hsum_4:     db "  Sys : sysinfo mem date pci history browse gemini clear", 0
str_hsum_5:     db "  Tip : Tab=complete PgUp/Dn=scroll > / >> =save", 0
str_hs_1:       db "SSH / SCP / SFTP Commands:", 0
str_hs_2:       db "  ssh [-p port] [user@]host[:port] [cmd]", 0
str_hs_3:       db "  scp [-P port] <local> <user@host:remote>", 0
str_hs_4:       db "  sftp [-P port] <ls|get|put|rm> ...  | hosts add/rm/ls", 0
str_hf_1:       db "HackFS Commands:", 0
str_hf_2:       db "  ls  cat <f>  write <f> <t>  append <f> <t>  touch <f>", 0
str_hf_3:       db "  cp <s> <d>  mv <s> <d>  rm <f>  stat <f>  sha256 <f>", 0
str_hf_4:       db "  hexdump <f> [off]  diskinfo  format YES  save", 0
str_hn_1:       db "Network Commands:", 0
str_hn_2:       db "  ifconfig  dhcp  arp  ping <ip|host>  nslookup <host>", 0
str_hn_3:       db "  dns [flush|host]  wifi [set|scan|connect]  tls [host]", 0

str_ssh_def_user:   db "root", 0
str_ssh_connecting: db "Connecting SSH-2...", 0
str_ssh_sh_ok:      db "SSH connected (~. or exit to disconnect).", 0
str_ssh_st_ok:      db "SSH2: X25519+GCM+CTR+HMAC+mpint PASS", 0
str_ssh_st_no:      db "SSH2: SELF-TEST FAIL", 0
str_ssh_usage:      db "Usage: ssh [-p port] [user@]host[:port] [cmd]", 0
str_scp_usage:      db "Usage: scp [-P port] <src> <dst> (use host:path)", 0
str_sftp_usage:     db "Usage: sftp [-P port] <ls|get|put|rm> ...", 0
str_sftp_fail:      db "SFTP subsystem failed.", 0
str_scp_fallback:   db "SFTP unavailable, using legacy SCP...", 0
str_hosts_use:      db "Usage: hosts [ls | add <alias> <user@host[:port]> | rm <alias>]", 0
str_hosts_empty:    db "(no saved SSH hosts)", 0
str_hosts_ok:       db "Host bookmark saved.", 0
str_ws_put:         db "put", 0
str_ws_get:         db "get", 0
str_ws_ls:          db "ls", 0
str_ws_rm:          db "rm", 0
str_ws_add:         db "add", 0

str_pw_pfx:     db "Password for ", 0
str_tm_cancel:  db "^C (cancelled)", 0
str_tm_caret_c: db "^C", 0
str_sb_local:   db "LOCAL", 0
str_sb_fs:      db " | HackFS", 0
str_sb_ssh:     db "SSH: ", 0
str_sb_gcm:     db " [GCM]", 0
str_sb_ctr:     db " [CTR]", 0
str_btn_up:     db "Up", 0
str_btn_dn:     db "Dn", 0
str_tbtn_clr:   db "Clr", 0
str_btn_disc:   db "Disc", 0

str_mem_1:      db "Buffers: Term 32KB (256x128) | SSH TX/RX/Xfer 64KB ea", 0
str_mem_2:      db "SSH2: X25519+GCM+CTR+HMAC+mpint PASS", 0
str_ap_use:     db "Usage: append <file> <text>", 0
str_tu_use:     db "Usage: touch <file>", 0
str_cp_use:     db "Usage: cp <src> <dst>", 0
str_mv_use:     db "Usage: mv <src> <dst>", 0
str_cp_ok:      db "File copied.", 0
str_mv_ok:      db "File moved.", 0
str_st_use:     db "Usage: stat <file>", 0
str_st_sz:      db "  Size: ", 0
str_st_lba:     db " B  LBA: ", 0
str_sh_use:     db "Usage: sha256 <file>", 0
str_hd_use:     db "Usage: hexdump <file> [offset]", 0

str_tls_st_ok:  db "TLS13: X25519+SHA256+GCM PASS", 0
str_tls_st_no:  db "TLS13: SELF-TEST FAIL", 0
str_tls_probing: db "TLS 1.3 handshake -> port 443...", 0
str_tls_hs_err: db "TLS handshake failed, err code:", 0
str_tls_root:   db "/", 0
str_ws_set:     db "set", 0
str_ws_scan:    db "scan", 0
str_ws_conn:    db "connect", 0
str_wf_usage:   db "Usage: wifi [set <ssid> <pass>|scan|connect]", 0
str_wf_pbkdf:   db "Deriving WPA2 PMK (PBKDF2 x4096)...", 0
str_wf_scn:     db "Scanning 2.4+5GHz Wi-Fi APs...", 0
str_wf_noap:    db "No APs found (check X41 hardware).", 0
str_wf_conn:    db "Connecting Wi-Fi...", 0
str_wf_ssid_l:  db "  SSID: ", 0
str_ifc_wifi:   db "iwi2915: UP (WPA2-AES)", 0
str_dns_flush:  db "flush", 0
str_dns_flushed: db "DNS cache flushed.", 0
str_dns_srv_lbl: db "DNS server: ", 0
str_dns_empty:  db "  (cache empty)", 0
str_dns_tag_cache: db " (cached)", 0
str_dns_tag_live:  db " (live)", 0
str_dns_err_pfx:   db "DNS fail err=", 0
str_dns_rc_lbl:    db " rcode=", 0
str_wf_fw:      db "  FW ipw2200-bss.fw: ", 0
str_wf_bytes:   db " bytes", 0
str_wf_rf_ok:   db "  RF Switch: RADIO ON", 0
str_wf_rf_no:   db "  RF Switch: OFF (Fn+F5)", 0
str_wf_c_ok:    db "  Crypto: PBKDF2+SHA1+AES+CCMP PASS", 0
str_wf_c_no:    db "  Crypto: FAIL", 0
str_dhcp_run:   db "Sending DHCPDISCOVER...", 0
str_dhcp_fail:  db "DHCP failed (using static IP).", 0
str_dns_lbl:    db "  DNS: ", 0
str_ns_usage:   db "Usage: nslookup <domain>", 0
str_ns_fail:    db "DNS lookup failed.", 0
str_dk_ata_l:   db "  ATA : ", 0
str_dk_sz_l:    db "  Size: ", 0
str_dk_mb_l:    db " MB", 0
str_dk_mnt_y:   db "  HackFS: MOUNTED", 0
str_dk_mnt_n:   db "  HackFS: UNFORMATTED (run 'format YES')", 0
str_fmt_yes:    db "YES", 0
str_fmt_warn:   db "Type 'format YES' to initialize HackFS v1.", 0
str_fmt_ok:     db "HackFS v1 formatted & state saved!", 0
str_fmt_err:    db "Format failed (no ATA HDD?).", 0
str_ls_empty:   db "(no files)", 0
str_cat_use:    db "Usage: cat <filename>", 0
str_cat_nf:     db "File not found.", 0
str_wr_use:     db "Usage: write <filename> <text>", 0
str_wr_ok:      db "File written to HackFS.", 0
str_wr_err:     db "Write failed (HackFS mounted?).", 0
str_rm_use:     db "Usage: rm <filename>", 0
str_rm_ok:      db "File deleted.", 0
str_sv_ok:      db "Saved WiFi, Wacom, Calendar & Notes!", 0
str_gs_key:     db "key ", 0
str_gs_mod:     db "model ", 0
str_gs_ask:     db "ask ", 0
str_gm_usage:   db "Usage: gemini [key <k>|model <0-3>|ask <p>]", 0
str_inst_hdr:   db "Detected ATA/IDE Drives:", 0
str_inst_warn:  db "WARNING: Erases HDD! Run 'install [idx] YES'", 0
str_inst_start: db "Installing HackOS + verifying read-back...", 0

str_tm_ban1:    db "HackOS Shell ", HACKOS_VERSION, " // FAT32 + Ring 3 + SSH-2", 0
str_tm_ban2:    db "256-line scrollback | History | Tab | > / >>", 0
str_tm_ban3:    db "Type 'help' (or 'help ssh', 'help fs').", 0
str_tm_prompt:  db "hackos:/$ ", 0
str_tm_unk:     db "Unknown command. Type 'help'.", 0
str_tm_help_hdr: db "Command Categories:", 0
str_tm_chime:   db "Chime played.", 0
str_empty:      db 0
str_si_up2:     db "Uptime: ", 0
str_si_sec2:    db " sec", 0
str_ifc_up:     db "e1000: UP (Intel 8086:100E)", 0
str_ifc_none:   db "e1000: Not found (loopback only)", 0
str_ifc_mac:    db "  MAC: ", 0
str_ifc_ip:     db "  IP : ", 0
str_ifc_gw:     db "  GW : ", 0
str_ifc_mask:   db "  MSK: ", 0
str_ifc_dns:    db "  DNS: ", 0
str_ifc_dh_ok:  db "  DHCP: OK", 0
str_ifc_dh_no:  db "  DHCP: NO (run 'dhcp')", 0
str_ifc_txrx:   db "  TX : ", 0
str_ifc_rx:     db "  RX : ", 0
str_arp_is:     db " is at ", 0
str_ping_usage: db "Usage: ping <ip|gateway|localhost>", 0
str_ping_bad:   db "Invalid IPv4 address.", 0
str_ping_dnsf:  db "DNS lookup failed (try 'dhcp' or IP).", 0
str_ping_hdr:   db "PING ", 0
str_ping_rep:   db "Reply from ", 0
str_ping_seq:   db " seq=", 0
str_ping_ttl:   db " ttl=", 0
str_ping_t:     db " time=", 0
str_ping_ms:    db "ms", 0
str_ping_tout:  db "Request timed out.", 0
str_ping_arpt:  db "ARP timeout (check gateway / ifconfig).", 0
str_ping_sum1:  db "--- 4 sent, ", 0
str_ping_sum2:  db " received ---", 0

melody_beep:    dw 880, 5, 0, 0
