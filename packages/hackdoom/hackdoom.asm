; ============================================================================
; HackOS 95 - HackDOOM 3D Raycaster (Ring-3 ELF32 Package, HackABI v2)
; ============================================================================
; Evicted from kernel.bin into /APPS/hackdoom.hpk!
; Runs 100% isolated in Ring 3 (CPL=3) with dynamic ABI_ALLOC framebuffer.
; ============================================================================

[bits 32]
default rel

%include "sdk/hackos_abi.inc"

FB_W        equ 320
FB_H        equ 200
MAP_SZ      equ 16

section .text
global app_init

app_init:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov eax, [ebp + 8]                  ; const HackABI*
    mov [g_os], eax
    mov esi, [ebp + 12]                 ; HackAppVTable*
    mov eax, [ebp + 16]                 ; slot_id
    mov [g_slot], eax

    ; Allocate 320x200 ARGB32 framebuffer dynamically via HackABI
    push FB_W * FB_H * 4
    mov eax, [g_os]
    call [eax + ABI_ALLOC]
    add esp, 4
    test eax, eax
    jz .fail
    mov [g_fb], eax

    ; Register vtable callbacks
    mov dword [esi + VT_ON_DRAW],  hd_draw
    mov dword [esi + VT_ON_KEY],   hd_key
    mov dword [esi + VT_ON_CLICK], hd_click
    mov dword [esi + VT_ON_WHEEL], 0
    mov dword [esi + VT_ON_POLL],  hd_poll
    mov dword [esi + VT_ON_CLOSE], hd_close

    ; Initial player state (16.16 fixed point)
    mov dword [px], 0x00028000          ; 2.5
    mov dword [py], 0x00028000          ; 2.5
    mov dword [pangle], 0               ; 0..255
    mov dword [flash_tm], 0
    mov dword [shots], 0
    call hd_render_frame

    ; Set title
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

hd_close:
    push ebp
    mov ebp, esp
    mov eax, [g_fb]
    test eax, eax
    jz .d
    push eax
    mov ecx, [g_os]
    call [ecx + ABI_FREE]
    add esp, 4
    mov dword [g_fb], 0
.d:
    pop ebp
    ret

hd_poll:
    push ebp
    mov ebp, esp
    push ebx
    mov eax, [g_os]
    call [eax + ABI_TICKS_MS]
    mov ebx, eax
    sub eax, [last_ms]
    cmp eax, 33                         ; ~30 FPS cap
    jb .done
    mov [last_ms], ebx

    ; Decay muzzle flash
    cmp dword [flash_tm], 0
    je .chk_keys
    dec dword [flash_tm]

.chk_keys:
    ; Poll held keys via HackABI v2 key_is_down (fallback-safe)
    mov ecx, [g_os]
    cmp word [ecx + ABI_CNT], 60
    jb .render

    ; Turn Left (A=0x1E or Left=0x14B)
    push 0x1E
    call [ecx + ABI_KEY_IS_DOWN]
    add esp, 4
    test eax, eax
    jnz .turn_l
    push 0x14B
    mov ecx, [g_os]
    call [ecx + ABI_KEY_IS_DOWN]
    add esp, 4
    test eax, eax
    jz .chk_r
.turn_l:
    sub dword [pangle], 4
    and dword [pangle], 255
.chk_r:
    ; Turn Right (D=0x20 or Right=0x14D)
    push 0x20
    mov ecx, [g_os]
    call [ecx + ABI_KEY_IS_DOWN]
    add esp, 4
    test eax, eax
    jnz .turn_r
    push 0x14D
    mov ecx, [g_os]
    call [ecx + ABI_KEY_IS_DOWN]
    add esp, 4
    test eax, eax
    jz .chk_f
.turn_r:
    add dword [pangle], 4
    and dword [pangle], 255
.chk_f:
    ; Forward (W=0x11 or Up=0x148)
    push 0x11
    mov ecx, [g_os]
    call [ecx + ABI_KEY_IS_DOWN]
    add esp, 4
    test eax, eax
    jnz .move_f
    push 0x148
    mov ecx, [g_os]
    call [ecx + ABI_KEY_IS_DOWN]
    add esp, 4
    test eax, eax
    jz .chk_b
.move_f:
    mov eax, 1
    call hd_move
.chk_b:
    ; Back (S=0x1F or Down=0x150)
    push 0x1F
    mov ecx, [g_os]
    call [ecx + ABI_KEY_IS_DOWN]
    add esp, 4
    test eax, eax
    jnz .move_b
    push 0x150
    mov ecx, [g_os]
    call [ecx + ABI_KEY_IS_DOWN]
    add esp, 4
    test eax, eax
    jz .render
.move_b:
    mov eax, -1
    call hd_move

.render:
    call hd_render_frame
    mov eax, [g_os]
    call [eax + ABI_REQUEST_REDRAW]
.done:
    pop ebx
    pop ebp
    ret

hd_key:
    push ebp
    mov ebp, esp
    mov eax, [ebp + 12]                 ; ch
    cmp eax, KEY_LEFT
    je .tl
    cmp eax, 'a'
    je .tl
    cmp eax, 'A'
    je .tl
    cmp eax, KEY_RIGHT
    je .tr
    cmp eax, 'd'
    je .tr
    cmp eax, 'D'
    je .tr
    cmp eax, KEY_UP
    je .fw
    cmp eax, 'w'
    je .fw
    cmp eax, 'W'
    je .fw
    cmp eax, KEY_DOWN
    je .bk
    cmp eax, 's'
    je .bk
    cmp eax, 'S'
    je .bk
    cmp eax, ' '
    je .fire
    jmp .done
.tl:
    sub dword [pangle], 8
    and dword [pangle], 255
    jmp .upd
.tr:
    add dword [pangle], 8
    and dword [pangle], 255
    jmp .upd
.fw:
    mov eax, 1
    call hd_move
    jmp .upd
.bk:
    mov eax, -1
    call hd_move
    jmp .upd
.fire:
    mov dword [flash_tm], 4
    inc dword [shots]
    push 35
    push 240
    mov ecx, [g_os]
    call [ecx + ABI_SOUND_BEEP]
    add esp, 8
.upd:
    call hd_render_frame
    mov eax, [g_os]
    call [eax + ABI_REQUEST_REDRAW]
.done:
    pop ebp
    ret

hd_click:
    push ebp
    mov ebp, esp
    mov dword [flash_tm], 4
    inc dword [shots]
    push 35
    push 240
    mov ecx, [g_os]
    call [ecx + ABI_SOUND_BEEP]
    add esp, 8
    call hd_render_frame
    mov eax, [g_os]
    call [eax + ABI_REQUEST_REDRAW]
    pop ebp
    ret

; Move forward/back (EAX = +1 / -1) with wall collision
hd_move:
    pushad
    mov ebx, eax
    mov eax, [pangle]
    and eax, 255
    movsx ecx, byte [sin_lut + eax]     ; -127..127
    add eax, 64
    and eax, 255
    movsx edx, byte [sin_lut + eax]     ; cos
    imul ecx, ebx
    imul edx, ebx
    shl ecx, 7                          ; speed
    shl edx, 7

    mov esi, [px]
    add esi, edx
    mov edi, [py]
    add edi, ecx

    ; Bounds & wall check
    mov eax, esi
    shr eax, 16
    mov ebp, edi
    shr ebp, 16
    cmp eax, 1
    jb .done
    cmp eax, MAP_SZ - 1
    jae .done
    cmp ebp, 1
    jb .done
    cmp ebp, MAP_SZ - 1
    jae .done
    imul ebp, MAP_SZ
    add ebp, eax
    cmp byte [world_map + ebp], 0
    jne .done
    mov [px], esi
    mov [py], edi
.done:
    popad
    ret

; Render 320x200 raycasted corridor frame into [g_fb]
hd_render_frame:
    pushad
    mov edi, [g_fb]
    test edi, edi
    jz .done

    ; Ceiling (top half) & Floor (bottom half)
    mov eax, 0x00111622
    mov ecx, (FB_W * FB_H) / 2
    rep stosd
    mov eax, 0x001C1917
    mov ecx, (FB_W * FB_H) / 2
    rep stosd

    ; Cast 320 vertical rays (FOV ~60 deg -> -24..+24 in 0..255 angle units)
    xor ebx, ebx                        ; column x = 0..319
.col_l:
    cmp ebx, FB_W
    jae .hud
    ; ray_angle = pangle + (x - 160) * 48 / 320
    mov eax, ebx
    sub eax, 160
    imul eax, 48
    mov ecx, 320
    cdq
    idiv ecx
    add eax, [pangle]
    and eax, 255
    movsx esi, byte [sin_lut + eax]     ; dy (-127..127)
    add eax, 64
    and eax, 255
    movsx edx, byte [sin_lut + eax]     ; dx (-127..127)
    shl esi, 5                          ; step ~0.05 tile
    shl edx, 5

    mov eax, [px]                       ; rx
    mov ebp, [py]                       ; ry
    mov ecx, 1                          ; dist steps
.march:
    cmp ecx, 240
    jae .col_nx
    add eax, edx
    add ebp, esi
    push eax
    push ebp
    shr eax, 16
    shr ebp, 16
    cmp eax, MAP_SZ
    jae .hit_pop
    cmp ebp, MAP_SZ
    jae .hit_pop
    imul ebp, MAP_SZ
    add ebp, eax
    movzx eax, byte [world_map + ebp]
    test al, al
    jnz .wall_hit
    pop ebp
    pop eax
    inc ecx
    jmp .march

.hit_pop:
    pop ebp
    pop eax
    jmp .col_nx

.wall_hit:
    mov [cur_tile], eax
    pop ebp
    pop eax

    ; Wall height = clamp(2400 / ecx, 2, FB_H)
    push edx
    mov eax, 2400
    xor edx, edx
    div ecx
    pop edx
    cmp eax, 2
    jae .h1
    mov eax, 2
.h1:
    cmp eax, FB_H
    jbe .h2
    mov eax, FB_H
.h2:
    mov [col_h], eax

    ; Pick neon-cyber wall color from tile type with distance shade
    mov eax, 0x0038BDF8
    cmp dword [cur_tile], 2
    jne .wc1
    mov eax, 0x00F43F5E
.wc1:
    cmp dword [cur_tile], 3
    jne .wc2
    mov eax, 0x0022C55E
.wc2:
    cmp dword [cur_tile], 4
    jne .wc3
    mov eax, 0x00F59E0B
.wc3:
    ; Darken far walls
    cmp ecx, 90
    jb .wc_ok
    shr eax, 1
    and eax, 0x007F7F7F
.wc_ok:
    mov [col_c], eax

    ; Draw centered vertical strip
    mov eax, FB_H
    sub eax, [col_h]
    shr eax, 1                          ; y0
    mov edx, [col_h]                    ; h
    imul edi, eax, FB_W * 4
    lea edi, [edi + ebx * 4]
    add edi, [g_fb]
    mov eax, [col_c]
.strip:
    mov [edi], eax
    add edi, FB_W * 4
    dec edx
    jnz .strip

.col_nx:
    inc ebx
    jmp .col_l

.hud:
    ; Muzzle flash crosshair box
    cmp dword [flash_tm], 0
    je .done
    mov edi, [g_fb]
    add edi, (96 * FB_W + 156) * 4
    mov edx, 8
.fl_r:
    mov ecx, 8
.fl_c:
    mov dword [edi + ecx*4], 0x00FFE066
    dec ecx
    jnz .fl_c
    add edi, FB_W * 4
    dec edx
    jnz .fl_r
.done:
    popad
    ret

hd_draw:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov ebx, [ebp + 12]                 ; cx
    mov ecx, [ebp + 16]                 ; cy
    mov esi, [ebp + 20]                 ; cw
    mov edi, [ebp + 24]                 ; ch

    ; Scaled blit of 320x200 Ring-3 framebuffer into window client area
    mov eax, [g_fb]
    test eax, eax
    jz .done
    push edi                            ; dh
    push esi                            ; dw
    push ecx                            ; dy
    push ebx                            ; dx
    push FB_H                           ; sh
    push FB_W                           ; sw
    push eax                            ; src
    mov edx, [g_os]
    call [edx + ABI_GFX_BLIT_SCALED]
    add esp, 28

    ; HUD caption
    push 0x0038BDF8
    lea eax, [str_hud]
    push eax
    add ecx, 6
    push ecx
    add ebx, 8
    push ebx
    mov edx, [g_os]
    call [edx + ABI_GFX_DRAW_STRING]
    add esp, 16
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

section .data
str_title: db "HackDOOM 95 (Ring 3)", 0
str_hud:   db "WASD/Arrows: Move  Space/Click: Fire  [Ring-3 ELF]", 0

; 16x16 Cyberpunk Arena Map (1=Cyan, 2=Crimson, 3=Green, 4=Amber)
world_map:
    db 1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    db 1,0,0,0,0,0,0,2,0,0,0,0,0,0,0,1
    db 1,0,0,0,0,0,0,2,0,0,4,4,0,0,0,1
    db 1,0,0,3,3,0,0,0,0,0,4,0,0,0,0,1
    db 1,0,0,3,0,0,0,0,0,0,0,0,0,2,0,1
    db 1,0,0,0,0,0,2,2,2,0,0,0,0,2,0,1
    db 1,0,0,0,0,0,2,0,0,0,0,3,0,0,0,1
    db 1,2,0,0,0,0,0,0,0,0,0,3,0,0,0,1
    db 1,2,0,4,0,0,0,0,0,0,0,0,0,4,0,1
    db 1,0,0,4,0,0,0,3,3,0,0,0,0,4,0,1
    db 1,0,0,0,0,0,0,0,0,0,2,0,0,0,0,1
    db 1,0,3,0,0,4,0,0,0,0,2,2,0,0,0,1
    db 1,0,3,0,0,4,0,0,0,0,0,0,0,3,0,1
    db 1,0,0,0,0,0,0,2,0,0,0,0,0,3,0,1
    db 1,0,0,0,0,0,0,2,0,0,0,0,0,0,0,1
    db 1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1

; 256-entry signed byte sine table (-127..127)
sin_lut:
%assign _i 0
%rep 256
    %assign _ang _i
    ; Integer triangle-wave-smoothed sine approx for pure NASM
    %if _ang < 64
        %assign _v ((_ang * 127) / 64)
    %elif _ang < 128
        %assign _v (((128 - _ang) * 127) / 64)
    %elif _ang < 192
        %assign _v (-((_ang - 128) * 127) / 64)
    %else
        %assign _v (-((256 - _ang) * 127) / 64)
    %endif
    db (_v & 0xFF)
%assign _i _i + 1
%endrep

section .bss
g_os:     resd 1
g_slot:   resd 1
g_fb:     resd 1
px:       resd 1
py:       resd 1
pangle:   resd 1
last_ms:  resd 1
flash_tm: resd 1
shots:    resd 1
cur_tile: resd 1
col_h:    resd 1
col_c:    resd 1
