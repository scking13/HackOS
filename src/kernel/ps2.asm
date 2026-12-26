; ============================================================================
; HackOS Kernel - PS/2 Keyboard & TrackPoint/Mouse (i8042, v0.2)
; ============================================================================

PS2_DATA    equ 0x60
PS2_STATUS  equ 0x64
PS2_CMD     equ 0x64

KBD_BUF_SIZE equ 64

ps2_init:
    pushad

    ; Initialize mouse at screen center
    mov eax, [screen_w]
    shr eax, 1
    mov [mouse_x], eax
    mov eax, [screen_h]
    shr eax, 1
    mov [mouse_y], eax

    call ps2_flush

    ; Enable auxiliary PS/2 device (TrackPoint / mouse)
    call ps2_wait_write
    mov al, 0xA8
    out PS2_CMD, al

    ; Read controller command byte
    call ps2_wait_write
    mov al, 0x20
    out PS2_CMD, al
    call ps2_wait_read
    in al, PS2_DATA

    ; Enable IRQ1 (bit 0) and IRQ12 (bit 1); clear clock disable bits 4 & 5
    or al, 0x03
    and al, 0xCF
    mov bl, al

    ; Write controller command byte
    call ps2_wait_write
    mov al, 0x60
    out PS2_CMD, al
    call ps2_wait_write
    mov al, bl
    out PS2_DATA, al

    ; Aux: Set Defaults (0xF6)
    mov al, 0xF6
    call ps2_mouse_write
    call ps2_wait_read
    in al, PS2_DATA

    ; Aux: Enable Data Reporting (0xF4)
    mov al, 0xF4
    call ps2_mouse_write
    call ps2_wait_read
    in al, PS2_DATA

    call ps2_flush
    popad
    ret

ps2_wait_write:
    push ecx
    push eax
    mov ecx, 100000
.loop:
    in al, PS2_STATUS
    test al, 0x02
    jz .done
    dec ecx
    jnz .loop
.done:
    pop eax
    pop ecx
    ret

ps2_wait_read:
    push ecx
    push eax
    mov ecx, 100000
.loop:
    in al, PS2_STATUS
    test al, 0x01
    jnz .done
    dec ecx
    jnz .loop
.done:
    pop eax
    pop ecx
    ret

ps2_flush:
    push ecx
    push eax
    mov ecx, 64
.loop:
    in al, PS2_STATUS
    test al, 0x01
    jz .done
    in al, PS2_DATA
    dec ecx
    jnz .loop
.done:
    pop eax
    pop ecx
    ret

ps2_mouse_write:
    push eax
    call ps2_wait_write
    mov al, 0xD4
    out PS2_CMD, al
    call ps2_wait_write
    pop eax
    out PS2_DATA, al
    ret

; ----------------------------------------------------------------------------
; IRQ 12 - PS/2 Mouse / ThinkPad TrackPoint Handler
; ----------------------------------------------------------------------------
irq12_mouse:
    pushad
    cld
    inc dword [irq_ps2_cnt]

    in al, PS2_STATUS
    and al, 0x21
    cmp al, 0x21
    jne .eoi

    in al, PS2_DATA
    movzx ebx, byte [mouse_cycle]
    cmp bl, 0
    je .byte0
    cmp bl, 1
    je .byte1
    jmp .byte2

.byte0:
    test al, 0x08
    jz .eoi
    mov [mouse_pkt + 0], al
    mov byte [mouse_cycle], 1
    jmp .eoi

.byte1:
    mov [mouse_pkt + 1], al
    mov byte [mouse_cycle], 2
    jmp .eoi

.byte2:
    mov [mouse_pkt + 2], al
    mov byte [mouse_cycle], 0

    mov al, [mouse_pkt + 0]
    test al, 0xC0
    jnz .eoi

    ; Update PS/2 button state & merge with Wacom pen buttons
    and al, 0x07
    mov [ps2_buttons], al
    or al, [pen_buttons]
    mov [mouse_buttons], al

    ; Sign-extend dx
    movzx eax, byte [mouse_pkt + 1]
    test byte [mouse_pkt + 0], 0x10
    jz .dx_pos
    or eax, 0xFFFFFF00
.dx_pos:
    add eax, [mouse_x]
    cmp eax, 0
    jge .chk_x_max
    xor eax, eax
.chk_x_max:
    mov ecx, [screen_w]
    dec ecx
    cmp eax, ecx
    jle .save_x
    mov eax, ecx
.save_x:
    mov [mouse_x], eax

    ; Sign-extend dy (invert for screen coordinates)
    movzx eax, byte [mouse_pkt + 2]
    test byte [mouse_pkt + 0], 0x20
    jz .dy_pos
    or eax, 0xFFFFFF00
.dy_pos:
    neg eax
    add eax, [mouse_y]
    cmp eax, 0
    jge .chk_y_max
    xor eax, eax
.chk_y_max:
    mov ecx, [screen_h]
    dec ecx
    cmp eax, ecx
    jle .save_y
    mov eax, ecx
.save_y:
    mov [mouse_y], eax

    ; Moving the pointer only requires a fast 16x24 partial cursor blit!
    mov byte [gui_cursor_dirty], 1

.eoi:
    mov al, 0x20
    out PIC2_CMD, al
    out PIC1_CMD, al
    popad
    iretd

; ----------------------------------------------------------------------------
; IRQ 1 - PS/2 Keyboard Handler (Scan Code Set 1 + Alt+Tab + Arrows)
; ----------------------------------------------------------------------------
irq1_keyboard:
    pushad
    cld
    inc dword [irq_kbd_cnt]

    in al, PS2_STATUS
    test al, 0x01
    jz .eoi
    test al, 0x20                       ; AUXB=1 means mouse byte, not keyboard!
    jnz .eoi

    in al, PS2_DATA
    mov [last_scancode], al

    cmp al, 0xE0
    jne .not_e0
    mov byte [kbd_e0], 1
    mov byte [gui_full_dirty], 1
    jmp .eoi

.not_e0:
    cmp byte [kbd_e0], 1
    jne .normal_key
    mov byte [kbd_e0], 0
    ; Right Ctrl make / break
    cmp al, 0x1D
    je .ctrl_down
    cmp al, 0x9D
    je .ctrl_up
    ; Win keys (Left Win = 0x5B, Right Win = 0x5C) toggle Start Menu
    cmp al, 0x5B
    je .win_key
    cmp al, 0x5C
    je .win_key
    ; Extended arrow keys for Calendar month/day navigation
    cmp al, 0x4B                        ; Left Arrow
    jne .chk_right
    mov al, 0x81
    jmp .push_char
.win_key:
    mov byte [start_menu_pending], 1
    mov byte [gui_full_dirty], 1
    jmp .eoi
.chk_right:
    cmp al, 0x4D                        ; Right Arrow
    jne .chk_up
    mov al, 0x82
    jmp .push_char
.chk_up:
    cmp al, 0x48                        ; Up Arrow (Terminal recall / scroll)
    jne .chk_down
    mov al, 0x83
    jmp .push_char
.chk_down:
    cmp al, 0x50                        ; Down Arrow (scroll)
    jne .chk_ext_del
    mov al, 0x84
    jmp .push_char
.chk_ext_del:
    cmp al, 0x53                        ; Delete
    jne .chk_ext_pgup
    mov al, 0x86
    jmp .push_char
.chk_ext_pgup:
    cmp al, 0x49                        ; Page Up
    jne .chk_ext_pgdn
    mov al, 0x87
    jmp .push_char
.chk_ext_pgdn:
    cmp al, 0x51                        ; Page Down
    jne .chk_ext_home
    mov al, 0x88
    jmp .push_char
.chk_ext_home:
    cmp al, 0x47                        ; Home
    jne .chk_ext_end
    mov al, 0x89
    jmp .push_char
.chk_ext_end:
    cmp al, 0x4F                        ; End
    jne .chk_kp_ent
    mov al, 0x8A
    jmp .push_char
.chk_kp_ent:
    cmp al, 0x1C                        ; Keypad Enter
    jne .chk_kp_sl
    mov al, 10
    jmp .push_char
.chk_kp_sl:
    cmp al, 0x35                        ; Keypad Slash
    jne .eoi
    mov al, '/'
    jmp .push_char

.normal_key:
    cmp al, 0x2A                        ; Left Shift make
    je .shift_down
    cmp al, 0x36                        ; Right Shift make
    je .shift_down
    cmp al, 0xAA                        ; Left Shift break
    je .shift_up
    cmp al, 0xB6                        ; Right Shift break
    je .shift_up
    cmp al, 0x1D                        ; Ctrl make
    je .ctrl_down
    cmp al, 0x9D                        ; Ctrl break
    je .ctrl_up
    cmp al, 0x38                        ; Alt make
    je .alt_down
    cmp al, 0xB8                        ; Alt break
    je .alt_up
    cmp al, 0x3A                        ; Caps Lock make
    je .toggle_caps

    test al, 0x80
    jnz .eoi

    ; Ctrl+Esc toggles Start Menu
    cmp al, 0x01                        ; Esc
    jne .chk_alt_tab
    cmp byte [kbd_ctrl], 1
    jne .chk_alt_tab
    mov byte [start_menu_pending], 1
    mov byte [gui_full_dirty], 1
    jmp .eoi

.chk_alt_tab:
    ; Alt+Tab window cycling
    cmp al, 0x0F                        ; Tab
    jne .chk_alt_f4
    cmp byte [kbd_alt], 1
    jne .chk_alt_f4
    mov byte [alt_tab_pending], 1
    jmp .eoi

.chk_alt_f4:
    ; Alt+F4 closes active window
    cmp al, 0x3E                        ; F4
    jne .chk_alt_r
    cmp byte [kbd_alt], 1
    jne .chk_alt_r
    mov byte [alt_f4_pending], 1
    mov byte [gui_full_dirty], 1
    jmp .eoi

.chk_alt_r:
    ; Alt+R opens Run... dialog
    cmp al, 0x13                        ; 'R'
    jne .chk_table
    cmp byte [kbd_alt], 1
    jne .chk_table
    mov byte [run_dlg_pending], 1
    mov byte [gui_full_dirty], 1
    jmp .eoi

.chk_table:
    cmp al, 0x57                        ; F11 -> fullscreen toggle
    jne .chk_table_rng
    mov al, 0x85
    jmp .push_char
.chk_table_rng:
    cmp al, 0x58
    jae .eoi

    movzx ebx, al
    cmp byte [kbd_shift], 0
    jz .unshifted
    mov al, [scancode_shift + ebx]
    jmp .apply_caps
.unshifted:
    mov al, [scancode_norm + ebx]

.apply_caps:
    test al, al
    jz .mark_dirty
    ; Ctrl modifier mapping (Ctrl+A..Z -> 0x01..0x1A, Ctrl+[ \ ] -> 27..29)
    cmp byte [kbd_ctrl], 1
    jne .no_ctrl
    cmp al, 'a'
    jb .ctrl_up_chk
    cmp al, 'z'
    ja .ctrl_punc
    sub al, 'a' - 1
    jmp .push_char
.ctrl_up_chk:
    cmp al, 'A'
    jb .ctrl_punc
    cmp al, 'Z'
    ja .ctrl_punc
    sub al, 'A' - 1
    jmp .push_char
.ctrl_punc:
    cmp al, '['
    jne .ctrl_bsl
    mov al, 27
    jmp .push_char
.ctrl_bsl:
    cmp al, '\'
    jne .ctrl_rb
    mov al, 28
    jmp .push_char
.ctrl_rb:
    cmp al, ']'
    jne .no_ctrl
    mov al, 29
    jmp .push_char
.no_ctrl:
    cmp byte [kbd_caps], 0
    je .push_char
    cmp al, 'a'
    jb .chk_upper
    cmp al, 'z'
    ja .push_char
    sub al, 32
    jmp .push_char
.chk_upper:
    cmp al, 'A'
    jb .push_char
    cmp al, 'Z'
    ja .push_char
    add al, 32

.push_char:
    movzx esi, byte [kbd_head]
    mov edx, esi
    inc edx
    and edx, KBD_BUF_SIZE - 1
    cmp dl, [kbd_tail]
    je .mark_dirty
    mov [kbd_buf + esi], al
    mov [kbd_head], dl

.mark_dirty:
    mov byte [gui_full_dirty], 1
    jmp .eoi

.shift_down:
    mov byte [kbd_shift], 1
    jmp .eoi
.shift_up:
    mov byte [kbd_shift], 0
    jmp .eoi
.ctrl_down:
    mov byte [kbd_ctrl], 1
    jmp .eoi
.ctrl_up:
    mov byte [kbd_ctrl], 0
    jmp .eoi
.alt_down:
    mov byte [kbd_alt], 1
    jmp .eoi
.alt_up:
    mov byte [kbd_alt], 0
    jmp .eoi
.toggle_caps:
    xor byte [kbd_caps], 1
    jmp .eoi

.eoi:
    mov al, 0x20
    out PIC1_CMD, al
    popad
    iretd

; kbd_pop_char: pops ASCII/special byte -> AL (CF=1 if char read)
kbd_pop_char:
    movzx eax, byte [kbd_tail]
    cmp al, [kbd_head]
    je .empty
    mov cl, [kbd_buf + eax]
    inc eax
    and eax, KBD_BUF_SIZE - 1
    mov [kbd_tail], al
    mov al, cl
    stc
    ret
.empty:
    clc
    ret

; State
mouse_x:        dd 512
mouse_y:        dd 384
ps2_buttons:    db 0
mouse_buttons:  db 0
mouse_prev_btn: db 0
mouse_cycle:    db 0
mouse_pkt:      db 0, 0, 0

irq_kbd_cnt:    dd 0
irq_ps2_cnt:    dd 0

last_scancode:  db 0
kbd_e0:         db 0
kbd_shift:      db 0
kbd_ctrl:       db 0
kbd_alt:        db 0
kbd_caps:       db 0
alt_tab_pending: db 0
start_menu_pending: db 0
alt_f4_pending:  db 0
run_dlg_pending: db 0
kbd_head:       db 0
kbd_tail:       db 0
kbd_buf:        times KBD_BUF_SIZE db 0

scancode_norm:
    db 0,   27,  '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', '-', '=', 8,   9
    db 'q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p', '[', ']', 10,  0,   'a', 's'
    db 'd', 'f', 'g', 'h', 'j', 'k', 'l', ';', "'", '`', 0,   '\', 'z', 'x', 'c', 'v'
    db 'b', 'n', 'm', ',', '.', '/', 0,   '*', 0,   ' ', 0,   0,   0,   0,   0,   0
    db 0,   0,   0,   0,   0,   0,   0,   '7', '8', '9', '-', '4', '5', '6', '+', '1'
    db '2', '3', '0', '.', 0,   0,   0,   0

scancode_shift:
    db 0,   27,  '!', '@', '#', '$', '%', '^', '&', '*', '(', ')', '_', '+', 8,   9
    db 'Q', 'W', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P', '{', '}', 10,  0,   'A', 'S'
    db 'D', 'F', 'G', 'H', 'J', 'K', 'L', ':', '"', '~', 0,   '|', 'Z', 'X', 'C', 'V'
    db 'B', 'N', 'M', '<', '>', '?', 0,   '*', 0,   ' ', 0,   0,   0,   0,   0,   0
    db 0,   0,   0,   0,   0,   0,   0,   '7', '8', '9', '-', '4', '5', '6', '+', '1'
    db '2', '3', '0', '.', 0,   0,   0,   0
