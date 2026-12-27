; ============================================================================
; HackOS 95 - HackCalc 95 (ELF32 ET_DYN PIE GUI Evaluation Package)
; ============================================================================
; Programmer / Decimal calculator running concurrently in its own dynamic
; window slot alongside Neon Snake 95. Uses abi->alloc/free, ui_draw_btn,
; ui_draw_panel, ui_draw_status_bar, and abi->clip_set.
; ============================================================================

[bits 32]
%include "sdk/hackos_abi.inc"

; CalcState layout
CS_CUR      equ 0                       ; dd signed 32-bit current value
CS_ACC      equ 4                       ; dd accumulator
CS_OP       equ 8                       ; db (0, '+', '-', '*', '/')
CS_NEW      equ 9                       ; db (1 = start fresh on next digit)
CS_SIZE     equ 16

BTN_W       equ 56
BTN_H       equ 38
BTN_GAP     equ 6
GRID_X      equ 18
GRID_Y      equ 92

section .data
g_abi:      dd 0
g_st:       dd 0

str_hex_p:  db "HEX: 0x", 0
str_st_ok:  db "Keys: 0-9 +-*/ = C", 0
str_st_cp:  db "Copied to clipboard!", 0
str_hdr:    db "ELF32 PIE", 0
str_b_cp:   db "Copy", 0
str_b_neg:  db "+/-", 0

; 16 grid button labels (4 rows x 4 cols)
lbl_7: db "7", 0
lbl_8: db "8", 0
lbl_9: db "9", 0
lbl_d: db "/", 0
lbl_4: db "4", 0
lbl_5: db "5", 0
lbl_6: db "6", 0
lbl_m: db "*", 0
lbl_1: db "1", 0
lbl_2: db "2", 0
lbl_3: db "3", 0
lbl_s: db "-", 0
lbl_c: db "C", 0
lbl_0: db "0", 0
lbl_e: db "=", 0
lbl_p: db "+", 0

btn_labels:
    dd lbl_7, lbl_8, lbl_9, lbl_d
    dd lbl_4, lbl_5, lbl_6, lbl_m
    dd lbl_1, lbl_2, lbl_3, lbl_s
    dd lbl_c, lbl_0, lbl_e, lbl_p

btn_chars:
    db '7','8','9','/'
    db '4','5','6','*'
    db '1','2','3','-'
    db 'C','0','=','+'

dec_buf:    times 20 db 0
hex_buf:    times 16 db 0
op_buf:     db 0, 0
copied_tm:  dd 0

section .text
global app_init

app_init:
    push ebp
    mov ebp, esp
    push esi
    push edi

    mov esi, [ebp + 8]
    mov [g_abi], esi
    mov edi, [ebp + 12]

    push CS_SIZE
    call [esi + ABI_ALLOC]
    add esp, 4
    test eax, eax
    jz .fail
    mov [g_st], eax
    mov dword [eax + CS_CUR], 0
    mov dword [eax + CS_ACC], 0
    mov byte  [eax + CS_OP], 0
    mov byte  [eax + CS_NEW], 1

    mov dword [edi + VT_ON_DRAW],  calc_draw
    mov dword [edi + VT_ON_KEY],   calc_key
    mov dword [edi + VT_ON_CLICK], calc_click
    mov dword [edi + VT_ON_WHEEL], 0
    mov dword [edi + VT_ON_POLL],  0
    mov dword [edi + VT_ON_CLOSE], calc_close
    xor eax, eax
    jmp .done
.fail:
    mov eax, 1
.done:
    pop edi
    pop esi
    pop ebp
    ret

fmt_i32:
    pushad
    mov edi, dec_buf + 18
    mov byte [edi], 0
    xor ebx, ebx
    test eax, eax
    jns .pos
    mov ebx, 1
    neg eax
.pos:
    test eax, eax
    jnz .l
    dec edi
    mov byte [edi], '0'
    jmp .sign
.l:
    test eax, eax
    jz .sign
    xor edx, edx
    mov ecx, 10
    div ecx
    add dl, '0'
    dec edi
    mov [edi], dl
    jmp .l
.sign:
    test ebx, ebx
    jz .cp
    dec edi
    mov byte [edi], '-'
.cp:
    mov esi, edi
    mov edi, dec_buf
.c2:
    lodsb
    stosb
    test al, al
    jnz .c2
    popad
    ret

fmt_hex32:
    pushad
    mov edi, hex_buf
    mov ecx, 8
    mov edx, eax
    xor ebx, ebx                        ; skip leading zeros
.l:
    rol edx, 4
    mov al, dl
    and al, 0x0F
    test al, al
    jnz .emit
    test ebx, ebx
    jnz .emit
    cmp ecx, 1
    jne .nx
.emit:
    mov ebx, 1
    cmp al, 10
    jb .dig
    add al, 'A' - 10
    jmp .st
.dig:
    add al, '0'
.st:
    stosb
.nx:
    dec ecx
    jnz .l
    mov byte [edi], 0
    popad
    ret

calc_draw:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov esi, [g_abi]
    mov ebx, [g_st]

    ; Fill background
    push THM_FRAME
    call [esi + ABI_THEME_COLOR]
    add esp, 4
    push eax
    push dword [ebp + 24]
    push dword [ebp + 20]
    push dword [ebp + 16]
    push dword [ebp + 12]
    call [esi + ABI_GFX_FILL_RECT]
    add esp, 20

    ; Display panel (18, 12, 242, 68)
    push 68
    push 242
    push 12
    push 18
    call [esi + ABI_UI_DRAW_PANEL]
    add esp, 16

    ; Decimal readout
    mov eax, [ebx + CS_CUR]
    call fmt_i32
    mov eax, [ebp + 12]
    add eax, 28
    mov edi, [ebp + 16]
    add edi, 24
    push 0x0000F0FF
    push dec_buf
    push edi
    push eax
    call [esi + ABI_GFX_DRAW_STRING]
    add esp, 16

    ; Active operator badge
    mov al, [ebx + CS_OP]
    mov [op_buf], al
    test al, al
    jz .no_op
    mov eax, [ebp + 12]
    add eax, 236
    push 0x00FFB800
    push op_buf
    push edi
    push eax
    call [esi + ABI_GFX_DRAW_STRING]
    add esp, 16
.no_op:

    ; Hex readout
    mov eax, [ebp + 12]
    add eax, 28
    mov edi, [ebp + 16]
    add edi, 52
    push 0x0088A8C0
    push str_hex_p
    push edi
    push eax
    call [esi + ABI_GFX_DRAW_STRING]
    add esp, 16

    mov eax, [ebx + CS_CUR]
    call fmt_hex32
    mov eax, [ebp + 12]
    add eax, 84
    push 0x0050E890
    push hex_buf
    push edi
    push eax
    call [esi + ABI_GFX_DRAW_STRING]
    add esp, 16

    ; 4x4 button grid
    xor ecx, ecx                        ; idx 0..15
.bl:
    cmp ecx, 16
    jae .extra_btns
    push ecx
    mov eax, ecx
    xor edx, edx
    mov edi, 4
    div edi                             ; eax=row, edx=col
    imul edx, BTN_W + BTN_GAP
    add edx, GRID_X                     ; bx
    imul eax, BTN_H + BTN_GAP
    add eax, GRID_Y                     ; by
    mov edi, [btn_labels + ecx*4]
    xor ecx, ecx
    cmp byte [btn_chars + 0], 0         ; flags=0
    push ecx
    push edi
    push BTN_H
    push BTN_W
    push eax
    push edx
    call [esi + ABI_UI_DRAW_BTN]
    add esp, 24
    pop ecx
    inc ecx
    jmp .bl

.extra_btns:
    ; Row 5: [+/-] and [Copy]
    mov eax, GRID_Y + 4 * (BTN_H + BTN_GAP)
    push 0
    push str_b_neg
    push 28
    push 118
    push eax
    push GRID_X
    call [esi + ABI_UI_DRAW_BTN]
    add esp, 24

    mov eax, GRID_Y + 4 * (BTN_H + BTN_GAP)
    push 1
    push str_b_cp
    push 28
    push 118
    push eax
    push GRID_X + 124
    call [esi + ABI_UI_DRAW_BTN]
    add esp, 24

    ; Status bar
    mov eax, str_st_ok
    cmp dword [copied_tm], 1
    jne .sb
    mov eax, str_st_cp
.sb:
    push str_hdr
    push eax
    call [esi + ABI_UI_DRAW_STATUS_BAR]
    add esp, 8

    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

calc_apply_op:
    pushad
    mov ebx, [g_st]
    mov al, [ebx + CS_OP]
    test al, al
    jz .done
    mov ecx, [ebx + CS_ACC]
    mov edx, [ebx + CS_CUR]
    cmp al, '+'
    jne .o1
    add ecx, edx
    jmp .save
.o1:
    cmp al, '-'
    jne .o2
    sub ecx, edx
    jmp .save
.o2:
    cmp al, '*'
    jne .o3
    imul ecx, edx
    jmp .save
.o3:
    cmp al, '/'
    jne .done
    test edx, edx
    jz .save0
    mov eax, ecx
    mov ecx, edx
    cdq
    idiv ecx
    mov ecx, eax
    jmp .save
.save0:
    xor ecx, ecx
.save:
    mov [ebx + CS_CUR], ecx
    mov [ebx + CS_ACC], ecx
    mov byte [ebx + CS_OP], 0
.done:
    popad
    ret

calc_press_char:
    pushad
    mov ebx, [g_st]
    mov dword [copied_tm], 0

    cmp al, '0'
    jb .chk_op
    cmp al, '9'
    ja .chk_op
    sub al, '0'
    movzx edx, al
    cmp byte [ebx + CS_NEW], 1
    jne .append
    mov [ebx + CS_CUR], edx
    mov byte [ebx + CS_NEW], 0
    jmp .redraw
.append:
    mov eax, [ebx + CS_CUR]
    imul eax, 10
    add eax, edx
    mov [ebx + CS_CUR], eax
    jmp .redraw

.chk_op:
    cmp al, '+'
    je .set_op
    cmp al, '-'
    je .set_op
    cmp al, '*'
    je .set_op
    cmp al, '/'
    je .set_op
    cmp al, '='
    je .do_eq
    cmp al, KEY_ENTER
    je .do_eq
    cmp al, 'c'
    je .do_clr
    cmp al, 'C'
    je .do_clr
    cmp al, KEY_ESC
    je .do_clr
    cmp al, KEY_BS
    je .do_bs
    jmp .done

.set_op:
    push eax
    call calc_apply_op
    mov eax, [ebx + CS_CUR]
    mov [ebx + CS_ACC], eax
    pop eax
    mov [ebx + CS_OP], al
    mov byte [ebx + CS_NEW], 1
    jmp .redraw

.do_eq:
    call calc_apply_op
    mov byte [ebx + CS_NEW], 1
    jmp .redraw

.do_clr:
    mov dword [ebx + CS_CUR], 0
    mov dword [ebx + CS_ACC], 0
    mov byte [ebx + CS_OP], 0
    mov byte [ebx + CS_NEW], 1
    jmp .redraw

.do_bs:
    mov eax, [ebx + CS_CUR]
    cdq
    mov ecx, 10
    idiv ecx
    mov [ebx + CS_CUR], eax
    jmp .redraw

.redraw:
    mov esi, [g_abi]
    call [esi + ABI_REQUEST_REDRAW]
.done:
    popad
    ret

calc_key:
    push ebp
    mov ebp, esp
    mov eax, [ebp + 12]
    call calc_press_char
    pop ebp
    ret

calc_click:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov eax, [ebp + 12]                 ; rx
    mov ecx, [ebp + 16]                 ; ry
    mov ebx, [g_st]
    mov esi, [g_abi]

    ; Extra row 5: y in [GRID_Y + 4*44 .. +28]
    mov edx, GRID_Y + 4 * (BTN_H + BTN_GAP)
    cmp ecx, edx
    jl .grid
    add edx, 28
    cmp ecx, edx
    jg .done
    cmp eax, GRID_X
    jl .done
    cmp eax, GRID_X + 118
    jg .chk_cp
    neg dword [ebx + CS_CUR]
    call [esi + ABI_REQUEST_REDRAW]
    jmp .done
.chk_cp:
    cmp eax, GRID_X + 124
    jl .done
    cmp eax, GRID_X + 242
    jg .done
    mov eax, [ebx + CS_CUR]
    call fmt_i32
    push dec_buf
    call [esi + ABI_CLIP_SET]
    add esp, 4
    mov dword [copied_tm], 1
    call [esi + ABI_REQUEST_REDRAW]
    jmp .done

.grid:
    sub eax, GRID_X
    jl .done
    sub ecx, GRID_Y
    jl .done
    push eax
    mov eax, ecx
    xor edx, edx
    mov edi, BTN_H + BTN_GAP
    div edi
    cmp eax, 4
    jae .pop_done
    mov ecx, eax                        ; row
    pop eax
    xor edx, edx
    mov edi, BTN_W + BTN_GAP
    div edi
    cmp eax, 4
    jae .done
    imul ecx, 4
    add ecx, eax
    mov al, [btn_chars + ecx]
    call calc_press_char
    jmp .done
.pop_done:
    pop eax
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

calc_close:
    push ebp
    mov ebp, esp
    push esi
    mov esi, [g_abi]
    mov eax, [g_st]
    test eax, eax
    jz .d
    push eax
    call [esi + ABI_FREE]
    add esp, 4
    mov dword [g_st], 0
.d:
    pop esi
    pop ebp
    ret
