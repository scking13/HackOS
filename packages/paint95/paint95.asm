; ============================================================================
; HackOS 95 - Paintbrush 95 (Ring-3 ELF32 Package, HackABI v2)
; ============================================================================
; Evicted from kernel.bin into /APPS/paint95.hpk!
; Runs 100% isolated in Ring 3 (CPL=3) with dynamic ABI_ALLOC canvas.
; ============================================================================

[bits 32]
default rel

%include "sdk/hackos_abi.inc"

CANVAS_W    equ 320
CANVAS_H    equ 200
PAL_COUNT   equ 16

section .text
global app_init

app_init:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov eax, [ebp + 8]
    mov [g_os], eax
    mov esi, [ebp + 12]
    mov eax, [ebp + 16]
    mov [g_slot], eax

    ; Allocate 320x200 ARGB32 canvas dynamically via HackABI
    push CANVAS_W * CANVAS_H * 4
    mov eax, [g_os]
    call [eax + ABI_ALLOC]
    add esp, 4
    test eax, eax
    jz .fail
    mov [g_canvas], eax

    ; Fill canvas with dark slate default
    mov edi, eax
    mov eax, 0x000F172A
    mov ecx, CANVAS_W * CANVAS_H
    rep stosd

    mov dword [cur_color], 0x0038BDF8
    mov dword [brush_sz], 3

    mov dword [esi + VT_ON_DRAW],  pt_draw
    mov dword [esi + VT_ON_KEY],   pt_key
    mov dword [esi + VT_ON_CLICK], pt_click
    mov dword [esi + VT_ON_WHEEL], 0
    mov dword [esi + VT_ON_POLL],  0
    mov dword [esi + VT_ON_CLOSE], pt_close

    lea eax, [str_title]
    push eax
    push dword [g_slot]
    mov eax, [g_os]
    call [eax + ABI_WIN_SET_TITLE]
    add esp, 8

    xor eax, eax
    jmp .done
.fail:
    mov eax, -1
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

pt_close:
    push ebp
    mov ebp, esp
    mov eax, [g_canvas]
    test eax, eax
    jz .d
    push eax
    mov ecx, [g_os]
    call [ecx + ABI_FREE]
    add esp, 4
    mov dword [g_canvas], 0
.d:
    pop ebp
    ret

pt_key:
    push ebp
    mov ebp, esp
    mov eax, [ebp + 12]
    cmp eax, 'c'
    je .clear
    cmp eax, 'C'
    je .clear
    cmp eax, '+'
    je .b_inc
    cmp eax, '-'
    je .b_dec
    jmp .done
.clear:
    mov edi, [g_canvas]
    mov eax, 0x000F172A
    mov ecx, CANVAS_W * CANVAS_H
    rep stosd
    jmp .upd
.b_inc:
    cmp dword [brush_sz], 8
    jae .done
    inc dword [brush_sz]
    jmp .upd
.b_dec:
    cmp dword [brush_sz], 1
    jbe .done
    dec dword [brush_sz]
.upd:
    mov eax, [g_os]
    call [eax + ABI_REQUEST_REDRAW]
.done:
    pop ebp
    ret

pt_click:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    mov eax, [ebp + 12]                 ; rx
    mov ebx, [ebp + 16]                 ; ry
    mov edx, [ebp + 20]                 ; buttons

    ; Toolbar palette row (y = 4..26)
    cmp ebx, 28
    jae .canvas_hit
    cmp eax, 8
    jb .done
    sub eax, 8
    xor edx, edx
    mov ecx, 20
    div ecx
    cmp eax, PAL_COUNT
    jb .pick_col
    ; Clear button at x >= 340
    mov edi, [g_canvas]
    mov eax, 0x000F172A
    mov ecx, CANVAS_W * CANVAS_H
    rep stosd
    jmp .upd
.pick_col:
    mov eax, [palette + eax * 4]
    mov [cur_color], eax
    jmp .upd

.canvas_hit:
    ; Map relative click onto 320x200 canvas starting at (8, 32)
    sub eax, 8
    sub ebx, 32
    test eax, eax
    js .done
    test ebx, ebx
    js .done
    cmp eax, CANVAS_W
    jae .done
    cmp ebx, CANVAS_H
    jae .done
    mov esi, [cur_color]
    test edx, BTN_RIGHT
    jz .draw_dot
    mov esi, 0x000F172A                 ; right-click erases
.draw_dot:
    call pt_stamp
.upd:
    mov eax, [g_os]
    call [eax + ABI_REQUEST_REDRAW]
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; EAX = x, EBX = y, ESI = color
pt_stamp:
    pushad
    mov ebp, [brush_sz]
    xor ecx, ecx
.ry:
    cmp ecx, ebp
    jae .done
    mov edi, ebx
    add edi, ecx
    cmp edi, CANVAS_H
    jae .ny
    imul edi, CANVAS_W * 4
    add edi, [g_canvas]
    xor edx, edx
.rx:
    cmp edx, ebp
    jae .ny
    push eax
    add eax, edx
    cmp eax, CANVAS_W
    jae .nx
    mov [edi + eax * 4], esi
.nx:
    pop eax
    inc edx
    jmp .rx
.ny:
    inc ecx
    jmp .ry
.done:
    popad
    ret

pt_draw:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov ebx, [ebp + 12]                 ; cx
    mov ecx, [ebp + 16]                 ; cy

    ; Toolbar background
    push 0x001E293B
    push 30
    push dword [ebp + 20]
    push ecx
    push ebx
    mov eax, [g_os]
    call [eax + ABI_GFX_FILL_RECT]
    add esp, 20

    ; 16 color swatches
    xor esi, esi
.pal_l:
    cmp esi, PAL_COUNT
    jae .pal_d
    push dword [palette + esi * 4]
    push 18
    push 18
    lea eax, [ecx + 6]
    push eax
    imul eax, esi, 20
    lea eax, [ebx + eax + 8]
    push eax
    mov edx, [g_os]
    call [edx + ABI_GFX_FILL_RECT]
    add esp, 20
    inc esi
    jmp .pal_l
.pal_d:

    ; Clear button
    push 0
    lea eax, [str_clr]
    push eax
    push 20
    push 52
    lea eax, [ecx + 5]
    push eax
    lea eax, [ebx + 338]
    push eax
    mov edx, [g_os]
    call [edx + ABI_UI_DRAW_BTN]
    add esp, 24

    ; Blit 320x200 Ring-3 canvas
    push dword [g_canvas]
    push CANVAS_H
    push CANVAS_W
    lea eax, [ecx + 32]
    push eax
    lea eax, [ebx + 8]
    push eax
    mov edx, [g_os]
    call [edx + ABI_GFX_BLIT_ARGB]
    add esp, 20

    ; Footer hint
    push 0x0094A3B8
    lea eax, [str_hint]
    push eax
    lea eax, [ecx + 240]
    push eax
    lea eax, [ebx + 8]
    push eax
    mov edx, [g_os]
    call [edx + ABI_GFX_DRAW_STRING]
    add esp, 16

    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

section .data
str_title: db "Paintbrush 95 (Ring 3)", 0
str_clr:   db "Clear", 0
str_hint:  db "LMB: Paint  RMB: Erase  +/-: Brush  C: Clear  [Ring-3 ELF]", 0

palette:
    dd 0x00000000, 0x00FFFFFF, 0x00EF4444, 0x00F97316
    dd 0x00F59E0B, 0x00EAB308, 0x0022C55E, 0x0010B981
    dd 0x0006B6D4, 0x0038BDF8, 0x003B82F6, 0x006366F1
    dd 0x008B5CF6, 0x00EC4899, 0x0064748B, 0x000F172A

section .bss
g_os:      resd 1
g_slot:    resd 1
g_canvas:  resd 1
cur_color: resd 1
brush_sz:  resd 1
