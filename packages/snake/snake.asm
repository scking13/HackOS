; ============================================================================
; HackOS 95 - Neon Snake 95 (ELF32 ET_DYN PIE GUI Evaluation Package)
; ============================================================================
; Built with `nasm -f elf32` and linked to a true ET_DYN PIE ELF32 by
; tools/mkhpk.py. Exercises dynamic windowing, R_386_RELATIVE relocations,
; abi->alloc/free, on_poll timer loop, keyboard, mouse buttons, theme colors,
; PC speaker beep, and persistent high score (snake.sav) on HackFS.
; ============================================================================

[bits 32]
%include "sdk/hackos_abi.inc"

GRID_W      equ 20
GRID_H      equ 16
CELL_SZ     equ 16
MAX_LEN     equ (GRID_W * GRID_H)

; Allocated GameState struct layout (in SYS_HEAP)
ST_LEN      equ 0                       ; dd snake length
ST_DIR      equ 4                       ; dd (0=R,1=D,2=L,3=U)
ST_NDIR     equ 8                       ; dd next dir
ST_SCORE    equ 12                      ; dd
ST_HI       equ 16                      ; dd
ST_PAUSED   equ 20                      ; db
ST_OVER     equ 21                      ; db
ST_FOOD_X   equ 24                      ; dd
ST_FOOD_Y   equ 28                      ; dd
ST_LAST_MS  equ 32                      ; dd
ST_RNG      equ 36                      ; dd
ST_XS       equ 40                      ; dd[MAX_LEN] (1280 B)
ST_YS       equ (40 + MAX_LEN * 4)      ; dd[MAX_LEN] (1280 B)
ST_SIZE     equ (ST_YS + MAX_LEN * 4)

section .data
g_abi:      dd 0
g_state:    dd 0
str_sav:    db "snake.sav", 0
str_new:    db "New", 0
str_pause:  db "Pause", 0
str_score:  db "SCORE:", 0
str_hi:     db "BEST:", 0
str_over:   db "GAME OVER - Press R / New", 0
str_paus_s: db "PAUSED - Press Space", 0
str_play_s: db "Arrows/WASD move  Space pause", 0
str_hdr:    db "NEON SNAKE 95 (ELF32 PIE)", 0
num_tmp:    times 16 db 0

section .text
global app_init

; int app_init(const HackABI* os, HackAppVTable* vt, u32 slot_id)
app_init:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov esi, [ebp + 8]                  ; HackABI*
    mov [g_abi], esi
    mov edi, [ebp + 12]                 ; HackAppVTable*

    ; Allocate state on kernel heap
    push ST_SIZE
    call [esi + ABI_ALLOC]
    add esp, 4
    test eax, eax
    jz .fail
    mov [g_state], eax

    ; Zero state
    push edi
    mov edi, eax
    xor eax, eax
    mov ecx, ST_SIZE
    rep stosb
    pop edi

    ; Seed RNG with ticks_ms
    call [esi + ABI_TICKS_MS]
    or eax, 0x13579BDF
    mov ebx, [g_state]
    mov [ebx + ST_RNG], eax

    ; Load persisted high score if present
    lea eax, [ebx + ST_HI]
    push 4
    push eax
    push str_sav
    call [esi + ABI_FS_READ]
    add esp, 12
    cmp eax, 4
    je .hi_ok
    mov dword [ebx + ST_HI], 0
.hi_ok:
    call snake_reset

    ; Fill VTable (these symbol addresses emit real R_386_RELATIVE relocs!)
    mov dword [edi + VT_ON_DRAW],  snake_draw
    mov dword [edi + VT_ON_KEY],   snake_key
    mov dword [edi + VT_ON_CLICK], snake_click
    mov dword [edi + VT_ON_WHEEL], 0
    mov dword [edi + VT_ON_POLL],  snake_poll
    mov dword [edi + VT_ON_CLOSE], snake_close

    xor eax, eax
    jmp .done
.fail:
    mov eax, 1
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

snake_reset:
    pushad
    mov ebx, [g_state]
    mov dword [ebx + ST_LEN], 4
    mov dword [ebx + ST_DIR], 0
    mov dword [ebx + ST_NDIR], 0
    mov dword [ebx + ST_SCORE], 0
    mov byte [ebx + ST_PAUSED], 0
    mov byte [ebx + ST_OVER], 0
    ; Start near center
    mov dword [ebx + ST_XS + 0], 10
    mov dword [ebx + ST_YS + 0], 8
    mov dword [ebx + ST_XS + 4], 9
    mov dword [ebx + ST_YS + 4], 8
    mov dword [ebx + ST_XS + 8], 8
    mov dword [ebx + ST_YS + 8], 8
    mov dword [ebx + ST_XS + 12], 7
    mov dword [ebx + ST_YS + 12], 8
    call snake_spawn_food
    mov esi, [g_abi]
    call [esi + ABI_TICKS_MS]
    mov [ebx + ST_LAST_MS], eax
    popad
    ret

snake_spawn_food:
    pushad
    mov ebx, [g_state]
    mov eax, [ebx + ST_RNG]
    imul eax, 1664525
    add eax, 1013904223
    mov [ebx + ST_RNG], eax
    shr eax, 8
    xor edx, edx
    mov ecx, GRID_W
    div ecx
    mov [ebx + ST_FOOD_X], edx

    mov eax, [ebx + ST_RNG]
    imul eax, 1664525
    add eax, 1013904223
    mov [ebx + ST_RNG], eax
    shr eax, 8
    xor edx, edx
    mov ecx, GRID_H
    div ecx
    mov [ebx + ST_FOOD_Y], edx
    popad
    ret

; fmt_u32: EAX=val -> num_tmp NUL-term
fmt_u32:
    pushad
    mov edi, num_tmp + 15
    mov byte [edi], 0
    test eax, eax
    jnz .l
    dec edi
    mov byte [edi], '0'
    jmp .cp
.l:
    test eax, eax
    jz .cp
    xor edx, edx
    mov ecx, 10
    div ecx
    add dl, '0'
    dec edi
    mov [edi], dl
    jmp .l
.cp:
    mov esi, edi
    mov edi, num_tmp
.c2:
    lodsb
    stosb
    test al, al
    jnz .c2
    popad
    ret

snake_draw:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov esi, [g_abi]
    mov ebx, [g_state]

    ; Background panel
    push THM_PANEL_BG
    call [esi + ABI_THEME_COLOR]
    add esp, 4
    push eax
    push dword [ebp + 24]               ; ch
    push dword [ebp + 20]               ; cw
    push dword [ebp + 16]               ; cy
    push dword [ebp + 12]               ; cx
    call [esi + ABI_GFX_FILL_RECT]
    add esp, 20

    ; Top toolbar buttons: [New] (12, 8, 60, 24), [Pause] (78, 8, 68, 24)
    push 1
    push str_new
    push 24
    push 60
    push 8
    push 12
    call [esi + ABI_UI_DRAW_BTN]
    add esp, 24

    push 0
    push str_pause
    push 24
    push 68
    push 8
    push 78
    call [esi + ABI_UI_DRAW_BTN]
    add esp, 24

    ; Score & Best readout
    mov eax, [ebp + 12]
    add eax, 160
    mov edi, [ebp + 16]
    add edi, 12
    push 0x0000F0FF
    push str_score
    push edi
    push eax
    call [esi + ABI_GFX_DRAW_STRING]
    add esp, 16

    mov eax, [ebx + ST_SCORE]
    call fmt_u32
    mov eax, [ebp + 12]
    add eax, 212
    push 0x00FFFFFF
    push num_tmp
    push edi
    push eax
    call [esi + ABI_GFX_DRAW_STRING]
    add esp, 16

    mov eax, [ebp + 12]
    add eax, 270
    push 0x00FFB800
    push str_hi
    push edi
    push eax
    call [esi + ABI_GFX_DRAW_STRING]
    add esp, 16

    mov eax, [ebx + ST_HI]
    call fmt_u32
    mov eax, [ebp + 12]
    add eax, 314
    push 0x00FFFFFF
    push num_tmp
    push edi
    push eax
    call [esi + ABI_GFX_DRAW_STRING]
    add esp, 16

    ; Board box centered horizontally at (cx + (cw - 320)/2, cy + 40)
    mov eax, [ebp + 20]                 ; cw
    sub eax, GRID_W * CELL_SZ
    sar eax, 1
    add eax, [ebp + 12]                 ; board_x
    push eax                            ; [esp] = board_x
    mov edi, [ebp + 16]
    add edi, 40                         ; board_y

    push 0x0006101A
    push GRID_H * CELL_SZ
    push GRID_W * CELL_SZ
    push edi
    push eax
    call [esi + ABI_GFX_FILL_RECT]
    add esp, 20

    push 0x0000A8CC
    push GRID_H * CELL_SZ
    push GRID_W * CELL_SZ
    push edi
    push dword [esp + 16]
    call [esi + ABI_GFX_RECT_OUTLINE]
    add esp, 20

    ; Food (magenta square)
    mov eax, [ebx + ST_FOOD_X]
    imul eax, CELL_SZ
    add eax, [esp]
    add eax, 2
    mov ecx, [ebx + ST_FOOD_Y]
    imul ecx, CELL_SZ
    add ecx, edi
    add ecx, 2
    push 0x00FF2090
    push CELL_SZ - 4
    push CELL_SZ - 4
    push ecx
    push eax
    call [esi + ABI_GFX_FILL_RECT]
    add esp, 20

    ; Snake segments
    xor ecx, ecx
.seg:
    cmp ecx, [ebx + ST_LEN]
    jae .seg_d
    push ecx
    mov eax, [ebx + ST_XS + ecx*4]
    imul eax, CELL_SZ
    add eax, [esp + 4]                  ; board_x
    inc eax
    mov edx, [ebx + ST_YS + ecx*4]
    imul edx, CELL_SZ
    add edx, edi
    inc edx
    mov ecx, 0x0050E890                 ; body green
    cmp dword [esp], 0
    jne .s_col
    mov ecx, 0x0000F0FF                 ; head cyan
.s_col:
    push ecx
    push CELL_SZ - 2
    push CELL_SZ - 2
    push edx
    push eax
    call [esi + ABI_GFX_FILL_RECT]
    add esp, 20
    pop ecx
    inc ecx
    jmp .seg
.seg_d:
    pop eax                             ; drop board_x

    ; Status bar
    mov eax, str_play_s
    cmp byte [ebx + ST_OVER], 1
    jne .sb_p
    mov eax, str_over
    jmp .sb_go
.sb_p:
    cmp byte [ebx + ST_PAUSED], 1
    jne .sb_go
    mov eax, str_paus_s
.sb_go:
    push str_hdr
    push eax
    call [esi + ABI_UI_DRAW_STATUS_BAR]
    add esp, 8

    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

snake_key:
    push ebp
    mov ebp, esp
    push ebx
    mov ebx, [g_state]
    mov eax, [ebp + 12]                 ; char

    cmp al, KEY_RIGHT
    je .k_r
    cmp al, 'd'
    je .k_r
    cmp al, KEY_DOWN
    je .k_d
    cmp al, 's'
    je .k_d
    cmp al, KEY_LEFT
    je .k_l
    cmp al, 'a'
    je .k_l
    cmp al, KEY_UP
    je .k_u
    cmp al, 'w'
    je .k_u
    cmp al, ' '
    je .k_pause
    cmp al, 'r'
    je .k_rst
    cmp al, 'R'
    je .k_rst
    jmp .done

.k_r:
    cmp dword [ebx + ST_DIR], 2
    je .done
    mov dword [ebx + ST_NDIR], 0
    jmp .done
.k_d:
    cmp dword [ebx + ST_DIR], 3
    je .done
    mov dword [ebx + ST_NDIR], 1
    jmp .done
.k_l:
    cmp dword [ebx + ST_DIR], 0
    je .done
    mov dword [ebx + ST_NDIR], 2
    jmp .done
.k_u:
    cmp dword [ebx + ST_DIR], 1
    je .done
    mov dword [ebx + ST_NDIR], 3
    jmp .done
.k_pause:
    xor byte [ebx + ST_PAUSED], 1
    mov eax, [g_abi]
    call [eax + ABI_REQUEST_REDRAW]
    jmp .done
.k_rst:
    call snake_reset
    mov eax, [g_abi]
    call [eax + ABI_REQUEST_REDRAW]
.done:
    pop ebx
    pop ebp
    ret

snake_click:
    push ebp
    mov ebp, esp
    push ebx
    mov eax, [ebp + 12]                 ; rx
    mov ecx, [ebp + 16]                 ; ry
    cmp ecx, 8
    jl .done
    cmp ecx, 32
    jg .done
    ; [New] button: x=12..72
    cmp eax, 12
    jl .done
    cmp eax, 72
    jg .c_pause
    call snake_reset
    mov eax, [g_abi]
    call [eax + ABI_REQUEST_REDRAW]
    jmp .done
.c_pause:
    cmp eax, 78
    jl .done
    cmp eax, 146
    jg .done
    mov ebx, [g_state]
    xor byte [ebx + ST_PAUSED], 1
    mov eax, [g_abi]
    call [eax + ABI_REQUEST_REDRAW]
.done:
    pop ebx
    pop ebp
    ret

snake_poll:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    mov ebx, [g_state]
    mov esi, [g_abi]
    cmp byte [ebx + ST_PAUSED], 1
    je .done
    cmp byte [ebx + ST_OVER], 1
    je .done

    mov eax, [ebp + 12]                 ; ticks_ms
    mov ecx, eax
    sub ecx, [ebx + ST_LAST_MS]
    cmp ecx, 140
    jb .done
    mov [ebx + ST_LAST_MS], eax

    ; Advance snake
    mov eax, [ebx + ST_NDIR]
    mov [ebx + ST_DIR], eax

    mov ecx, [ebx + ST_LEN]
    dec ecx
.shift:
    test ecx, ecx
    jz .head
    mov eax, [ebx + ST_XS + ecx*4 - 4]
    mov [ebx + ST_XS + ecx*4], eax
    mov eax, [ebx + ST_YS + ecx*4 - 4]
    mov [ebx + ST_YS + ecx*4], eax
    dec ecx
    jmp .shift

.head:
    mov eax, [ebx + ST_DIR]
    cmp eax, 0
    jne .d1
    inc dword [ebx + ST_XS]
    jmp .bounds
.d1:
    cmp eax, 1
    jne .d2
    inc dword [ebx + ST_YS]
    jmp .bounds
.d2:
    cmp eax, 2
    jne .d3
    dec dword [ebx + ST_XS]
    jmp .bounds
.d3:
    dec dword [ebx + ST_YS]

.bounds:
    mov eax, [ebx + ST_XS]
    cmp eax, 0
    jl .game_over
    cmp eax, GRID_W
    jge .game_over
    mov eax, [ebx + ST_YS]
    cmp eax, 0
    jl .game_over
    cmp eax, GRID_H
    jge .game_over

    ; Check food collision
    mov eax, [ebx + ST_XS]
    cmp eax, [ebx + ST_FOOD_X]
    jne .redraw
    mov eax, [ebx + ST_YS]
    cmp eax, [ebx + ST_FOOD_Y]
    jne .redraw

    ; Grow & score!
    cmp dword [ebx + ST_LEN], MAX_LEN - 1
    jae .sc
    inc dword [ebx + ST_LEN]
.sc:
    add dword [ebx + ST_SCORE], 10
    mov eax, [ebx + ST_SCORE]
    cmp eax, [ebx + ST_HI]
    jbe .beep
    mov [ebx + ST_HI], eax
    lea eax, [ebx + ST_HI]
    push 4
    push eax
    push str_sav
    call [esi + ABI_FS_WRITE]
    add esp, 12
.beep:
    push 50
    push 880
    call [esi + ABI_SOUND_BEEP]
    add esp, 8
    call snake_spawn_food
    jmp .redraw

.game_over:
    mov byte [ebx + ST_OVER], 1
    push 120
    push 220
    call [esi + ABI_SOUND_BEEP]
    add esp, 8

.redraw:
    call [esi + ABI_REQUEST_REDRAW]
.done:
    pop esi
    pop ebx
    pop ebp
    ret

snake_close:
    push ebp
    mov ebp, esp
    push esi
    mov esi, [g_abi]
    mov eax, [g_state]
    test eax, eax
    jz .d
    push eax
    call [esi + ABI_FREE]
    add esp, 4
    mov dword [g_state], 0
.d:
    pop esi
    pop ebp
    ret
