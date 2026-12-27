; ============================================================================
; HackOS 95 - HackDOOM v2.0 (Pure 32-bit x86 Assembly 3D Raycaster)
; ============================================================================
; High-RAM Arena: DOOM_RAM_BASE (0x04000000, 4 MB)
;   +0x000000 : DOOM_FB      (320x200x4 ARGB framebuffer)
;   +0x040000 : DOOM_ZBUF    (320 dd exact 16.16 perpWallDist)
;   +0x041000 : DOOM_SIN     (1024 dd 16.16 fixed-point sin)
;   +0x042000 : DOOM_COS     (1024 dd 16.16 fixed-point cos)
;   +0x043000 : DOOM_FIRE    (320x60x1 animated Doom fire buffer)
;   +0x048000 : DOOM_RLIST   (128 x 16 B sorted sprite render list)
;   +0x080000 : DOOM_TEX     (16 x 64x64x4 procedural wall textures)
;   +0x0C0000 : DOOM_SPR     (48 x 32x32x4 procedural sprites)
;   +0x140000 : DOOM_MAP     (24x24 mutable tile grid)
;   +0x140400 : DOOM_VIS     (24x24 fog-of-war automap mask)
;   +0x140800 : DOOM_DOORS   (24x24 door slide offset 0..64)
;   +0x140C00 : DOOM_DOOR_ST (24x24 door state: 0=closed,1=open,2=hold,3=close)
;   +0x141000 : DOOM_DOOR_TM (24x24 door hold timer)
;   +0x141400 : DOOM_ENTS    (64 x 32 B entity structs)
;   +0x141C00 : DOOM_PROJS   (24 x 24 B projectile structs)
;   +0x142000 : DOOM_PARTS   (32 x 24 B particle structs)
; ============================================================================

DOOM_W          equ 320
DOOM_H          equ 200
DOOM_VIEW_H     equ 168
DOOM_HALF_H     equ 84
DOOM_MAP_W      equ 24
DOOM_MAP_H      equ 24
DOOM_MAX_ENTS   equ 64
DOOM_MAX_PROJS  equ 24
DOOM_MAX_PARTS  equ 32
DOOM_MAX_RLIST  equ 128

DOOM_FB         equ (DOOM_RAM_BASE + 0x000000)
DOOM_ZBUF       equ (DOOM_RAM_BASE + 0x040000)
DOOM_SIN        equ (DOOM_RAM_BASE + 0x041000)
DOOM_COS        equ (DOOM_RAM_BASE + 0x042000)
DOOM_FIRE       equ (DOOM_RAM_BASE + 0x043000)
DOOM_RLIST      equ (DOOM_RAM_BASE + 0x048000)
DOOM_TEX        equ (DOOM_RAM_BASE + 0x080000)
DOOM_SPR        equ (DOOM_RAM_BASE + 0x0C0000)
DOOM_MAP        equ (DOOM_RAM_BASE + 0x140000)
DOOM_VIS        equ (DOOM_RAM_BASE + 0x140400)
DOOM_DOORS      equ (DOOM_RAM_BASE + 0x140800)
DOOM_DOOR_ST    equ (DOOM_RAM_BASE + 0x140C00)
DOOM_DOOR_TM    equ (DOOM_RAM_BASE + 0x141000)
DOOM_ENTS       equ (DOOM_RAM_BASE + 0x141400)
DOOM_PROJS      equ (DOOM_RAM_BASE + 0x141C00)
DOOM_PARTS      equ (DOOM_RAM_BASE + 0x142000)

; Entity struct (32 B)
DE_TYPE         equ 0
DE_STATE        equ 1
DE_HP           equ 2
DE_X            equ 4
DE_Y            equ 8
DE_COOL         equ 12
DE_HURT         equ 16
DE_ANIM         equ 20
DE_DIR          equ 21
DE_ORIG         equ 24

; Projectile struct (24 B)
DP_ACTIVE       equ 0   ; 0=free, 1=plasma(player), 2=rocket(player), 3=fireball(imp), 4=baron_plasma
DP_X            equ 4
DP_Y            equ 8
DP_DX           equ 12
DP_DY           equ 16
DP_LIFE         equ 20

; Particle struct (24 B)
PT_ACTIVE       equ 0   ; 0=free, 1=puff, 2=blood, 3=exp0, 4=exp1
PT_X            equ 4
PT_Y            equ 8
PT_DX           equ 12
PT_DY           equ 16
PT_LIFE         equ 20

; Render list item (16 B)
RL_DIST         equ 0   ; dd squared dist
RL_X            equ 4   ; dd 16.16
RL_Y            equ 8   ; dd 16.16
RL_SPR          equ 12  ; dw sprite slot
RL_FLAGS        equ 14  ; db: bit0=fullbright, bit1=hurt_flash

%include "src/kernel/doom_maps.inc"

; ----------------------------------------------------------------------------
; doom_init: generate trig LUTs, textures, sprites, fire buffer, load E1M1
; ----------------------------------------------------------------------------
doom_init:
    pushad
    call doom_gen_trig
    call doom_gen_textures
    call doom_gen_sprites
    call doom_init_fire
    mov byte [doom_state], 0
    mov byte [doom_level], 0
    mov byte [doom_skill], 1            ; Hurt Me Plenty
    mov byte [doom_sfx_on], 1
    mov byte [doom_bgm_on], 0
    mov byte [doom_mlook], 0
    mov byte [doom_automap], 0
    mov byte [dm_menu_sel], 0
    mov byte [dm_pause_sel], 0
    mov byte [dm_skill_sel], 1
    mov dword [doom_last_tick], 0
    mov dword [dm_bgm_idx], 0
    mov byte [dm_god], 0
    mov byte [dm_full_reset], 1
    xor eax, eax
    call doom_load_level
    popad
    ret

doom_gen_trig:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, 1024
    jae .done
    mov [dm_tmp], ecx
    fild dword [dm_tmp]
    fldpi
    fmulp st1, st0
    fmul dword [dm_two_over_1024]
    fsincos
    fmul dword [dm_65536]
    fistp dword [DOOM_COS + ecx*4]
    fmul dword [dm_65536]
    fistp dword [DOOM_SIN + ecx*4]
    inc ecx
    jmp .l
.done:
    popad
    ret

; Initialize animated Doom fire buffer (320x60)
doom_init_fire:
    pushad
    mov edi, DOOM_FIRE
    xor eax, eax
    mov ecx, (320 * 59) / 4
    rep stosd
    mov al, 31
    mov ecx, 320
    rep stosb
    popad
    ret

doom_step_fire:
    pushad
    mov ecx, 320 * 59
    mov esi, DOOM_FIRE + 320
.fl:
    movzx eax, byte [esi]
    test eax, eax
    jz .put
    ; PRNG step
    mov edx, [dm_rng]
    imul edx, 1103515245
    add edx, 12345
    mov [dm_rng], edx
    shr edx, 16
    mov ebx, edx
    and ebx, 3
    cmp ebx, 1
    jb .c_cool
    xor ebx, ebx
    jmp .c_sub
.c_cool:
    mov ebx, 1
.c_sub:
    sub eax, ebx
    jns .c_ok
    xor eax, eax
.c_ok:
    mov edi, esi
    sub edi, 320
    and edx, 3
    dec edx                             ; -1, 0, 1, 2
    add edi, edx
    cmp edi, DOOM_FIRE
    jb .put
    mov [edi], al
    jmp .nx
.put:
    mov [esi - 320], al
.nx:
    inc esi
    dec ecx
    jnz .fl
    popad
    ret

; ----------------------------------------------------------------------------
; Generate 16 procedural 64x64 ARGB wall textures in DOOM_TEX
; ----------------------------------------------------------------------------
doom_gen_textures:
    pushad
    xor ebp, ebp
.tex_l:
    cmp ebp, 16
    jae .done
    mov edi, ebp
    shl edi, 14
    add edi, DOOM_TEX
    xor ebx, ebx
.ty:
    xor eax, eax
.tx:
    mov edx, eax
    imul edx, 37
    mov ecx, ebx
    imul ecx, 17
    add edx, ecx
    mov ecx, eax
    imul ecx, ebx
    xor edx, ecx
    and edx, 15                         ; subtle grain 0..15

    cmp ebp, 0                          ; 1: STARTAN beige tech panel
    jne .t1
    mov esi, 0x008E8664
    cmp eax, 2
    jb .t0_d
    cmp ebx, 2
    jb .t0_d
    cmp eax, 62
    jae .t0_d
    cmp ebx, 62
    jae .t0_d
    cmp ebx, 31
    je .t0_d
    cmp eax, 31
    je .t0_d
    cmp eax, 4
    je .t0_hi
    cmp ebx, 4
    je .t0_hi
    jmp .add_grain
.t0_hi:
    mov esi, 0x00B4AA80
    jmp .plot
.t0_d:
    mov esi, 0x00464030
    jmp .plot
.t1:
    cmp ebp, 1                          ; 2: TECHWALL riveted steel
    jne .t2
    mov esi, 0x006A727A
    test eax, 15
    jz .t1_d
    test ebx, 31
    jz .t1_d
    cmp eax, 3
    je .t1_rv
    cmp eax, 60
    je .t1_rv
    jmp .add_grain
.t1_rv:
    test ebx, 15
    jz .t1_hi
    jmp .add_grain
.t1_hi:
    mov esi, 0x00B0B8C0
    jmp .plot
.t1_d:
    mov esi, 0x0030363C
    jmp .plot
.t2:
    cmp ebp, 2                          ; 3: STARG3 green stone
    jne .t3
    mov esi, 0x003A5C38
    cmp ebx, 18
    jb .t2_s
    cmp ebx, 46
    jae .t2_s
    test eax, 31
    jz .t2_s
    jmp .add_grain
.t2_s:
    mov esi, 0x00243824
    jmp .add_grain
.t3:
    cmp ebp, 3                          ; 4: COMPBLUE computer bank
    jne .t4
    mov esi, 0x00183058
    test eax, 7
    jz .t3_f
    test ebx, 7
    jz .t3_f
    cmp edx, 11
    jb .add_grain
    mov esi, 0x0000D4FF
    jmp .plot
.t3_f:
    mov esi, 0x00101C34
    jmp .plot
.t4:
    cmp ebp, 4                          ; 5: BRICK red hell brick
    jne .t5
    mov esi, 0x00802820
    test ebx, 15
    jz .t4_m
    mov ecx, eax
    test ebx, 16
    jz .t4_o
    add ecx, 16
.t4_o:
    test ecx, 31
    jz .t4_m
    jmp .add_grain
.t4_m:
    mov esi, 0x00362220
    jmp .plot
.t5:
    cmp ebp, 5                          ; 6: DOOR hazard metal
    jne .t6
    mov esi, 0x00786C58
    cmp eax, 6
    jb .t5_y
    cmp eax, 58
    jae .t5_y
    cmp ebx, 28
    jb .add_grain
    cmp ebx, 36
    jae .add_grain
    mov esi, 0x002A2A24
    jmp .plot
.t5_y:
    mov esi, 0x00E0A820
    mov ecx, eax
    add ecx, ebx
    test ecx, 8
    jz .plot
    mov esi, 0x001C1C14
    jmp .plot
.t6:
    cmp ebp, 6                          ; 7: EXIT switch panel
    jne .t7
    mov esi, 0x00404448
    cmp eax, 16
    jb .add_grain
    cmp eax, 48
    jae .add_grain
    cmp ebx, 12
    jb .add_grain
    cmp ebx, 32
    jae .t6_sw
    mov esi, 0x00E82020
    cmp eax, 20
    jb .t6_fr
    cmp eax, 44
    jae .t6_fr
    jmp .plot
.t6_fr:
    mov esi, 0x00F8E040
    jmp .plot
.t6_sw:
    cmp ebx, 38
    jb .add_grain
    cmp ebx, 54
    jae .add_grain
    mov esi, 0x0020F448
    jmp .plot
.t7:
    cmp ebp, 7                          ; 8: NUKEAGE glowing green
    jne .t8
    mov esi, 0x0020A820
    cmp edx, 10
    jb .add_grain
    mov esi, 0x0058F040
    jmp .plot
.t8:
    cmp ebp, 8                          ; 9: BLUEDOOR locked
    jne .t9
    mov esi, 0x00304880
    cmp eax, 8
    jb .t8_b
    cmp eax, 56
    jae .t8_b
    cmp ebx, 28
    jb .add_grain
    cmp ebx, 36
    jae .add_grain
.t8_b:
    mov esi, 0x002098FF
    jmp .plot
.t9:
    cmp ebp, 9                          ; 10: CRATE wood crate
    jne .t10
    mov esi, 0x00805428
    cmp eax, 5
    jb .t9_b
    cmp ebx, 5
    jb .t9_b
    cmp eax, 59
    jae .t9_b
    cmp ebx, 59
    jae .t9_b
    cmp eax, ebx
    je .t9_b
    mov ecx, eax
    add ecx, ebx
    cmp ecx, 63
    je .t9_b
    jmp .add_grain
.t9_b:
    mov esi, 0x004A2E14
    jmp .plot
.t10:
    cmp ebp, 10                         ; 11: REDDOOR locked
    jne .t11
    mov esi, 0x006A2828
    cmp eax, 8
    jb .t10_b
    cmp eax, 56
    jae .t10_b
    cmp ebx, 28
    jb .add_grain
    cmp ebx, 36
    jae .add_grain
.t10_b:
    mov esi, 0x00FF2828
    jmp .plot
.t11:
    cmp ebp, 11                         ; 12: YELLOWDOOR locked
    jne .t12
    mov esi, 0x00685A20
    cmp eax, 8
    jb .t11_b
    cmp eax, 56
    jae .t11_b
    cmp ebx, 28
    jb .add_grain
    cmp ebx, 36
    jae .add_grain
.t11_b:
    mov esi, 0x00FFE020
    jmp .plot
.t12:
    cmp ebp, 12                         ; 13: SECRET cracked tech wall
    jne .t13
    mov esi, 0x007A7456
    cmp eax, 2
    jb .t12_d
    cmp ebx, 2
    jb .t12_d
    cmp eax, 62
    jae .t12_d
    cmp ebx, 62
    jae .t12_d
    ; Subtle diagonal crack clue
    mov ecx, eax
    sub ecx, ebx
    cmp ecx, 10
    je .t12_c
    cmp ecx, 11
    je .t12_c
    jmp .add_grain
.t12_c:
    mov esi, 0x00242018
    jmp .plot
.t12_d:
    mov esi, 0x00403A2C
    jmp .plot
.t13:
    cmp ebp, 13                         ; 14: EXITPAD glowing floor
    jne .t14
    mov esi, 0x00105060
    cmp eax, 8
    jb .t13_g
    cmp eax, 56
    jae .t13_g
    cmp ebx, 8
    jb .t13_g
    cmp ebx, 56
    jae .t13_g
    jmp .add_grain
.t13_g:
    mov esi, 0x0020F0E0
    jmp .plot
.t14:
    cmp ebp, 14                         ; 15: MARBLE carved boss pillar
    jne .t15
    mov esi, 0x004E6050
    cmp eax, 6
    jb .t14_d
    cmp eax, 58
    jae .t14_d
    cmp ebx, 8
    jb .t14_d
    cmp ebx, 56
    jae .t14_d
    cmp eax, 31
    je .t14_d
    jmp .add_grain
.t14_d:
    mov esi, 0x0028342A
    jmp .plot
.t15:
    ; 16: NUKEPIPE industrial slime wall
    mov esi, 0x004C5450
    cmp ebx, 48
    jae .t15_s
    test eax, 15
    jz .t15_d
    jmp .add_grain
.t15_s:
    mov esi, 0x0030C830
    jmp .add_grain
.t15_d:
    mov esi, 0x00283028
    jmp .plot

.add_grain:
    push eax
    mov eax, edx
    shl eax, 16
    add esi, eax
    mov eax, edx
    shl eax, 8
    add esi, eax
    add esi, edx
    pop eax
.plot:
    mov [edi], esi
    add edi, 4
    inc eax
    cmp eax, 64
    jb .tx
    inc ebx
    cmp ebx, 64
    jb .ty
    inc ebp
    jmp .tex_l
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Generate 40 procedural 32x32 ARGB sprites in DOOM_SPR (0xFF000000 = transp)
; ----------------------------------------------------------------------------
doom_gen_sprites:
    pushad
    mov edi, DOOM_SPR
    mov eax, 0xFF000000
    mov ecx, 48 * 32 * 32
    rep stosd

    ; 0,1: Zombieman
    mov ebp, 0
    mov esi, 0x00586E48
    mov edx, 0x00D0A07C
    xor ebx, ebx
    call doom_spr_humanoid
    mov ebp, 1
    mov ebx, 1
    call doom_spr_humanoid

    ; 2,3: Shotgun Guy (dark grey/red)
    mov ebp, 2
    mov esi, 0x00383C44
    mov edx, 0x00C89070
    xor ebx, ebx
    call doom_spr_humanoid
    mov ebp, 3
    mov ebx, 1
    call doom_spr_humanoid

    ; 4,5: Imp (spiky brown demon)
    mov ebp, 4
    mov esi, 0x00804224
    mov edx, 0x00A05030
    xor ebx, ebx
    call doom_spr_humanoid
    mov ebp, 5
    mov ebx, 1
    call doom_spr_humanoid

    ; 6,7: Pinky Demon (wide pink brute)
    mov ebp, 6
    mov esi, 0x00C85874
    call doom_spr_pinky
    mov ebp, 7
    mov esi, 0x00E06884
    call doom_spr_pinky

    ; 8,9: Cacodemon (floating red orb + green eye)
    mov ebp, 8
    mov esi, 0x00C81C1C
    call doom_spr_caco
    mov ebp, 9
    mov esi, 0x00E02C20
    call doom_spr_caco

    ; 10,11: Baron of Hell (tall horned boss!)
    mov ebp, 10
    mov esi, 0x008C3028
    call doom_spr_baron
    mov ebp, 11
    mov esi, 0x00A83830
    call doom_spr_baron

    ; 12: Barrel
    mov ebp, 12
    mov eax, 10
    mov ebx, 12
    mov ecx, 12
    mov edx, 18
    mov esi, 0x00505850
    call doom_spr_rect
    mov eax, 11
    mov ebx, 15
    mov ecx, 10
    mov edx, 4
    mov esi, 0x0040E840
    call doom_spr_rect

    ; 13,14: Explosion 0 & 1
    mov ebp, 13
    mov eax, 6
    mov ebx, 6
    mov ecx, 20
    mov edx, 20
    mov esi, 0x00FF5010
    call doom_spr_rect
    mov eax, 10
    mov ebx, 10
    mov ecx, 12
    mov edx, 12
    mov esi, 0x00FFE840
    call doom_spr_rect
    mov ebp, 14
    mov eax, 3
    mov ebx, 4
    mov ecx, 26
    mov edx, 24
    mov esi, 0x00FF8020
    call doom_spr_rect
    mov eax, 8
    mov ebx, 8
    mov ecx, 16
    mov edx, 16
    mov esi, 0x00FFFFFF
    call doom_spr_rect

    ; 15: Stimpack
    mov ebp, 15
    mov eax, 10
    mov ebx, 21
    mov ecx, 12
    mov edx, 9
    mov esi, 0x00F0F0F0
    call doom_spr_rect
    mov eax, 15
    mov ebx, 22
    mov ecx, 2
    mov edx, 7
    mov esi, 0x00E02020
    call doom_spr_rect
    mov eax, 13
    mov ebx, 24
    mov ecx, 6
    mov edx, 3
    call doom_spr_rect

    ; 16: Medkit
    mov ebp, 16
    mov eax, 7
    mov ebx, 18
    mov ecx, 18
    mov edx, 12
    mov esi, 0x00F4F4F4
    call doom_spr_rect
    mov eax, 14
    mov ebx, 20
    mov ecx, 4
    mov edx, 8
    mov esi, 0x00E02020
    call doom_spr_rect
    mov eax, 12
    mov ebx, 22
    mov ecx, 8
    mov edx, 4
    call doom_spr_rect

    ; 17: Green Armor
    mov ebp, 17
    mov eax, 8
    mov ebx, 15
    mov ecx, 16
    mov edx, 15
    mov esi, 0x0024B844
    call doom_spr_rect
    mov eax, 12
    mov ebx, 18
    mov ecx, 8
    mov edx, 6
    mov esi, 0x0050F070
    call doom_spr_rect

    ; 18: Blue Mega-Armor
    mov ebp, 18
    mov eax, 8
    mov ebx, 15
    mov ecx, 16
    mov edx, 15
    mov esi, 0x002070E0
    call doom_spr_rect
    mov eax, 12
    mov ebx, 18
    mov ecx, 8
    mov edx, 6
    mov esi, 0x0060C0FF
    call doom_spr_rect

    ; 19: Soul Sphere
    mov ebp, 19
    mov eax, 8
    mov ebx, 12
    mov ecx, 16
    mov edx, 16
    mov esi, 0x0020A0FF
    call doom_spr_rect
    mov eax, 11
    mov ebx, 15
    mov ecx, 10
    mov edx, 10
    mov esi, 0x00A0F0FF
    call doom_spr_rect

    ; 20: Bullets
    mov ebp, 20
    mov eax, 9
    mov ebx, 21
    mov ecx, 14
    mov edx, 9
    mov esi, 0x00887830
    call doom_spr_rect
    mov eax, 11
    mov ebx, 23
    mov ecx, 10
    mov edx, 3
    mov esi, 0x00FFD840
    call doom_spr_rect

    ; 21: Shells
    mov ebp, 21
    mov eax, 9
    mov ebx, 22
    mov ecx, 14
    mov edx, 8
    mov esi, 0x00C82820
    call doom_spr_rect
    mov eax, 9
    mov ebx, 27
    mov ecx, 14
    mov edx, 3
    mov esi, 0x00E0C040
    call doom_spr_rect

    ; 22: Rockets
    mov ebp, 22
    mov eax, 10
    mov ebx, 20
    mov ecx, 12
    mov edx, 10
    mov esi, 0x00606458
    call doom_spr_rect
    mov eax, 12
    mov ebx, 17
    mov ecx, 8
    mov edx, 4
    mov esi, 0x00D04020
    call doom_spr_rect

    ; 23: Energy Cells
    mov ebp, 23
    mov eax, 10
    mov ebx, 19
    mov ecx, 12
    mov edx, 11
    mov esi, 0x00208090
    call doom_spr_rect
    mov eax, 12
    mov ebx, 21
    mov ecx, 8
    mov edx, 6
    mov esi, 0x0040FFFF
    call doom_spr_rect

    ; 24,25,26: Blue, Red, Yellow Keycards
    mov ebp, 24
    mov esi, 0x002080FF
    call doom_spr_key
    mov ebp, 25
    mov esi, 0x00FF2828
    call doom_spr_key
    mov ebp, 26
    mov esi, 0x00FFE020
    call doom_spr_key

    ; 27: Chainsaw
    mov ebp, 27
    mov eax, 6
    mov ebx, 22
    mov ecx, 20
    mov edx, 6
    mov esi, 0x00D0D4D8
    call doom_spr_rect
    mov eax, 6
    mov ebx, 20
    mov ecx, 7
    mov edx, 8
    mov esi, 0x00E04020
    call doom_spr_rect

    ; 28: Shotgun
    mov ebp, 28
    mov eax, 5
    mov ebx, 22
    mov ecx, 22
    mov edx, 5
    mov esi, 0x00707880
    call doom_spr_rect
    mov eax, 5
    mov ebx, 23
    mov ecx, 8
    mov edx, 4
    mov esi, 0x00804820
    call doom_spr_rect

    ; 29: Chaingun
    mov ebp, 29
    mov eax, 5
    mov ebx, 20
    mov ecx, 22
    mov edx, 7
    mov esi, 0x009098A0
    call doom_spr_rect
    mov eax, 18
    mov ebx, 19
    mov ecx, 9
    mov edx, 3
    mov esi, 0x00404448
    call doom_spr_rect

    ; 30: Rocket Launcher
    mov ebp, 30
    mov eax, 4
    mov ebx, 20
    mov ecx, 24
    mov edx, 7
    mov esi, 0x00586050
    call doom_spr_rect
    mov eax, 12
    mov ebx, 21
    mov ecx, 6
    mov edx, 5
    mov esi, 0x00D0A040
    call doom_spr_rect

    ; 31: Plasma Rifle
    mov ebp, 31
    mov eax, 5
    mov ebx, 20
    mov ecx, 22
    mov edx, 7
    mov esi, 0x003080B0
    call doom_spr_rect
    mov eax, 16
    mov ebx, 21
    mov ecx, 8
    mov edx, 4
    mov esi, 0x0040FFFF
    call doom_spr_rect

    ; 32: Corpse (human)
    mov ebp, 32
    mov eax, 6
    mov ebx, 26
    mov ecx, 20
    mov edx, 5
    mov esi, 0x00881010
    call doom_spr_rect

    ; 33: Corpse (demon)
    mov ebp, 33
    mov eax, 4
    mov ebx, 24
    mov ecx, 24
    mov edx, 7
    mov esi, 0x00981414
    call doom_spr_rect

    ; 34: Plasma Bolt (player cyan)
    mov ebp, 34
    mov eax, 11
    mov ebx, 11
    mov ecx, 10
    mov edx, 10
    mov esi, 0x0000F0FF
    call doom_spr_rect
    mov eax, 13
    mov ebx, 13
    mov ecx, 6
    mov edx, 6
    mov esi, 0x00FFFFFF
    call doom_spr_rect

    ; 35: Rocket (player)
    mov ebp, 35
    mov eax, 10
    mov ebx, 12
    mov ecx, 12
    mov edx, 8
    mov esi, 0x00E04010
    call doom_spr_rect
    mov eax, 13
    mov ebx, 14
    mov ecx, 6
    mov edx, 4
    mov esi, 0x00FFE840
    call doom_spr_rect

    ; 36: Imp Fireball
    mov ebp, 36
    mov eax, 11
    mov ebx, 11
    mov ecx, 10
    mov edx, 10
    mov esi, 0x00FF5010
    call doom_spr_rect
    mov eax, 13
    mov ebx, 13
    mov ecx, 6
    mov edx, 6
    mov esi, 0x00FFE040
    call doom_spr_rect

    ; 37: Baron Green Plasma
    mov ebp, 37
    mov eax, 10
    mov ebx, 10
    mov ecx, 12
    mov edx, 12
    mov esi, 0x0020FF40
    call doom_spr_rect
    mov eax, 13
    mov ebx, 13
    mov ecx, 6
    mov edx, 6
    mov esi, 0x00E0FFE0
    call doom_spr_rect

    ; 38: Bullet Puff
    mov ebp, 38
    mov eax, 13
    mov ebx, 13
    mov ecx, 6
    mov edx, 6
    mov esi, 0x00D8D8C8
    call doom_spr_rect

    ; 39: Blood Splatter
    mov ebp, 39
    mov eax, 11
    mov ebx, 12
    mov ecx, 10
    mov edx, 8
    mov esi, 0x00C01010
    call doom_spr_rect

    popad
    ret

doom_spr_humanoid:
    ; EBP=slot, ESI=body, EDX=head, EBX=frame(0/1)
    pushad
    push edx
    mov edi, ebx
    mov eax, 10
    mov ebx, 10
    mov ecx, 12
    mov edx, 14
    call doom_spr_rect
    ; Legs (alternate Y slightly for walk anim)
    mov eax, 10
    mov ebx, 24
    mov ecx, 4
    mov edx, 7
    call doom_spr_rect
    mov eax, 18
    sub ebx, edi
    call doom_spr_rect
    ; Weapon arm
    mov eax, 21
    mov ebx, 14
    mov ecx, 6
    mov edx, 3
    mov esi, 0x00404448
    call doom_spr_rect
    pop esi                             ; head
    mov eax, 12
    mov ebx, 4
    mov ecx, 8
    mov edx, 6
    call doom_spr_rect
    ; Glowing red eyes
    mov eax, 13
    mov ebx, 6
    mov ecx, 2
    mov edx, 2
    mov esi, 0x00FF2020
    call doom_spr_rect
    mov eax, 17
    call doom_spr_rect
    popad
    ret

doom_spr_pinky:
    pushad
    mov eax, 6
    mov ebx, 10
    mov ecx, 20
    mov edx, 16
    call doom_spr_rect
    mov eax, 7
    mov ebx, 24
    mov ecx, 6
    mov edx, 7
    call doom_spr_rect
    mov eax, 19
    call doom_spr_rect
    mov eax, 11
    mov ebx, 13
    mov ecx, 3
    mov edx, 3
    mov esi, 0x00FFE040
    call doom_spr_rect
    mov eax, 18
    call doom_spr_rect
    popad
    ret

doom_spr_caco:
    pushad
    mov eax, 6
    mov ebx, 6
    mov ecx, 20
    mov edx, 20
    call doom_spr_rect
    mov eax, 12
    mov ebx, 11
    mov ecx, 8
    mov edx, 6
    mov esi, 0x0020E848
    call doom_spr_rect
    mov eax, 14
    mov ebx, 21
    mov ecx, 4
    mov edx, 3
    mov esi, 0x00FFFFFF
    call doom_spr_rect
    popad
    ret

doom_spr_baron:
    pushad
    ; Broad torso
    mov eax, 7
    mov ebx, 8
    mov ecx, 18
    mov edx, 16
    call doom_spr_rect
    ; Goat legs
    mov eax, 8
    mov ebx, 24
    mov ecx, 5
    mov edx, 7
    mov esi, 0x00604028
    call doom_spr_rect
    mov eax, 19
    call doom_spr_rect
    ; Head + Horns
    mov eax, 11
    mov ebx, 3
    mov ecx, 10
    mov edx, 6
    mov esi, 0x00A03828
    call doom_spr_rect
    mov eax, 8
    mov ebx, 1
    mov ecx, 3
    mov edx, 5
    mov esi, 0x00D8D0B0
    call doom_spr_rect
    mov eax, 21
    call doom_spr_rect
    ; Green plasma hands
    mov eax, 4
    mov ebx, 14
    mov ecx, 4
    mov edx, 4
    mov esi, 0x0040FF60
    call doom_spr_rect
    mov eax, 24
    call doom_spr_rect
    popad
    ret

doom_spr_key:
    pushad
    mov eax, 11
    mov ebx, 18
    mov ecx, 10
    mov edx, 12
    call doom_spr_rect
    mov eax, 13
    mov ebx, 20
    mov ecx, 6
    mov edx, 4
    mov esi, 0x00FFFFFF
    call doom_spr_rect
    popad
    ret

doom_spr_rect:
    pushad
    mov edi, ebp
    shl edi, 12
    add edi, DOOM_SPR
    xor ebp, ebp
.ry:
    cmp ebp, edx
    jae .done
    push eax
    push ecx
    push ebx
    add ebx, ebp
    cmp ebx, 32
    jae .sk
    shl ebx, 5
    add ebx, eax
    shl ebx, 2
    add ebx, edi
.rx:
    mov [ebx], esi
    add ebx, 4
    dec ecx
    jnz .rx
.sk:
    pop ebx
    pop ecx
    pop eax
    inc ebp
    jmp .ry
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Level Loader
; ----------------------------------------------------------------------------
doom_load_level:
    pushad
    cmp eax, DOOM_NUM_LEVELS
    jb .lv_ok
    xor eax, eax
.lv_ok:
    mov [doom_level], al

    ; Clear map/vis/doors/ents/projs/parts
    mov edi, DOOM_MAP
    xor eax, eax
    mov ecx, (0x1000 / 4)
    rep stosd

    ; Copy 24x24 map
    movzx eax, byte [doom_level]
    imul esi, eax, 24 * 24
    add esi, doom_maps
    mov edi, DOOM_MAP
    mov ecx, 24 * 24
    rep movsb

    ; Player start pos & angle
    movzx eax, byte [doom_level]
    imul esi, eax, 4
    add esi, doom_pstarts
    movzx ebx, byte [esi + 0]
    shl ebx, 16
    add ebx, 0x8000
    mov [dm_px], ebx
    movzx ebx, byte [esi + 1]
    shl ebx, 16
    add ebx, 0x8000
    mov [dm_py], ebx
    movzx ebx, byte [esi + 2]
    shl ebx, 2
    and ebx, 1023
    mov [dm_ang], ebx

    ; Reset keys & per-level counters
    mov byte [dm_keys], 0
    mov dword [dm_kills], 0
    mov dword [dm_total_enemies], 0
    mov dword [dm_items_got], 0
    mov dword [dm_total_items], 0
    mov dword [dm_secrets_found], 0
    mov dword [dm_total_secrets], 0
    mov dword [dm_level_ticks], 0
    mov dword [dm_flash_red], 0
    mov dword [dm_flash_gold], 0
    mov dword [dm_flash_green], 0
    mov dword [dm_fire_cd], 0
    mov dword [dm_muzzle], 0
    mov dword [dm_bob], 0
    mov dword [dm_shake], 0
    mov dword [dm_msg_timer], 0
    mov dword [dm_nuke_cd], 0
    mov dword [dm_face_timer], 0
    mov byte [dm_face_state], 0
    mov byte [doom_automap], 0

    ; Count secret pushwalls (tile 13) in map
    mov esi, DOOM_MAP
    mov ecx, 24 * 24
.cnt_s:
    cmp byte [esi], 13
    jne .cs_n
    inc dword [dm_total_secrets]
.cs_n:
    inc esi
    dec ecx
    jnz .cnt_s

    ; Full loadout reset on New Game / Death Restart
    cmp byte [dm_full_reset], 1
    jne .keep_gear
    mov dword [dm_hp], 100
    mov dword [dm_armor], 0
    mov byte [dm_armor_type], 0
    mov dword [dm_bullets], 50
    mov dword [dm_shells], 0
    mov dword [dm_rockets], 0
    mov dword [dm_cells], 0
    mov byte [dm_owned], 0x03           ; Fist (bit 0) + Pistol (bit 1)
    mov byte [dm_has_chainsaw], 0
    mov dword [dm_weapon], 2            ; Pistol
    mov dword [dm_ep_kills], 0
    mov dword [dm_ep_secrets], 0
    mov dword [dm_ep_ticks], 0
    mov byte [dm_full_reset], 0
.keep_gear:

    ; Spawn entities from doom_spawns
    movzx eax, byte [doom_level]
    imul esi, eax, DOOM_MAX_SPAWNS * 4
    add esi, doom_spawns
    mov edi, DOOM_ENTS
    xor ecx, ecx
.sp_l:
    cmp ecx, DOOM_MAX_SPAWNS
    jae .sp_done
    movzx eax, byte [esi + 0]
    test al, al
    jz .sp_nx
    mov [edi + DE_TYPE], al
    mov [edi + DE_ORIG], al
    mov byte [edi + DE_STATE], 0
    movzx ebx, byte [esi + 1]
    shl ebx, 16
    add ebx, 0x8000
    mov [edi + DE_X], ebx
    movzx ebx, byte [esi + 2]
    shl ebx, 16
    add ebx, 0x8000
    mov [edi + DE_Y], ebx
    mov dword [edi + DE_COOL], 15
    mov dword [edi + DE_HURT], 0

    ; Stats by entity type
    cmp al, 6
    ja .sp_not_en
    ; Enemy HP scaled by skill (0=0.75x, 1=1x, 2=1.35x)
    mov edx, 30
    cmp al, 2
    jne .hp3
    mov edx, 40
    jmp .hp_sc
.hp3:
    cmp al, 3
    jne .hp4
    mov edx, 60
    jmp .hp_sc
.hp4:
    cmp al, 4
    jne .hp5
    mov edx, 90
    jmp .hp_sc
.hp5:
    cmp al, 5
    jne .hp6
    mov edx, 160
    jmp .hp_sc
.hp6:
    cmp al, 6
    jne .hp_sc
    mov edx, 380
.hp_sc:
    cmp byte [doom_skill], 0
    jne .sk2
    shr edx, 1
    add edx, 15
    jmp .hp_st
.sk2:
    cmp byte [doom_skill], 2
    jne .hp_st
    add edx, 20
.hp_st:
    mov [edi + DE_HP], dx
    inc dword [dm_total_enemies]
    jmp .sp_adv
.sp_not_en:
    cmp al, 7                           ; Barrel
    jne .sp_item
    mov word [edi + DE_HP], 20
    jmp .sp_adv
.sp_item:
    inc dword [dm_total_items]
.sp_adv:
    add edi, 32
.sp_nx:
    add esi, 4
    inc ecx
    jmp .sp_l
.sp_done:
    popad
    ret

; ----------------------------------------------------------------------------
; Audio Helpers (PC Speaker only!)
; ----------------------------------------------------------------------------
doom_sfx:
    cmp byte [doom_sfx_on], 1
    jne .done
    call sound_play_melody
.done:
    ret

doom_set_msg:
    ; ESI = string ptr
    mov [dm_msg_ptr], esi
    mov dword [dm_msg_timer], 75
    ret

; ----------------------------------------------------------------------------
; doom_poll: called from main_loop (~33 Hz when WIN_DOOM is open)
; ----------------------------------------------------------------------------
doom_poll:
    pushad
    cmp byte [win_table + WIN_DOOM*WIN_STRUCT_SZ + WF_STATE], 1
    jne .done
    mov eax, [pit_ticks]
    sub eax, [doom_last_tick]
    cmp eax, 3
    jb .done
    mov eax, [pit_ticks]
    mov [doom_last_tick], eax

    ; BGM sequencer when enabled & speaker idle
    cmp byte [doom_bgm_on], 1
    jne .no_bgm
    cmp dword [sound_ticks_left], 0
    jne .no_bgm
    mov esi, [dm_bgm_idx]
    lea esi, [doom_bgm_seq + esi*4]
    cmp word [esi], 0
    jne .bgm_go
    mov dword [dm_bgm_idx], 0
    mov esi, doom_bgm_seq
.bgm_go:
    push dword [dm_bgm_idx]
    mov [sound_ptr], esi
    call sound_load_note
    pop eax
    inc eax
    cmp eax, 16
    jb .bgm_s
    xor eax, eax
.bgm_s:
    mov [dm_bgm_idx], eax
.no_bgm:

    cmp byte [doom_state], 0
    jne .chk_play
    call doom_step_fire
    jmp .render
.chk_play:
    cmp byte [doom_state], 1
    jne .render
    call doom_tick_game
.render:
    call doom_render_frame
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

doom_on_close_hook:
    ret

; ----------------------------------------------------------------------------
; Mouse Wheel Weapon Cycling (hooked from gui.asm app_descs)
; ----------------------------------------------------------------------------
doom_handle_wheel:
    pushad
    cmp byte [doom_state], 1
    jne .done
    mov ecx, 1                          ; +down = next weapon
    test eax, eax
    jns .go
    mov ecx, -1                         ; -up = prev weapon
.go:
    mov eax, [dm_weapon]
    mov ebx, 6
.try:
    add eax, ecx
    cmp eax, 1
    jge .c_hi
    mov eax, 6
.c_hi:
    cmp eax, 6
    jle .c_own
    mov eax, 1
.c_own:
    push ecx
    mov ecx, eax
    dec ecx
    mov edx, 1
    shl edx, cl
    pop ecx
    test [dm_owned], dl
    jnz .pick
    dec ebx
    jnz .try
    jmp .done
.pick:
    mov [dm_weapon], eax
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Keyboard Input & Cheat Buffer
; ----------------------------------------------------------------------------
doom_handle_key:
    pushad
    ; Feed ASCII letters into rolling 5-char cheat buffer
    cmp al, 'a'
    jb .chk_state
    cmp al, 'z'
    ja .chk_state
    mov bl, [dm_cheat + 1]
    mov [dm_cheat + 0], bl
    mov bl, [dm_cheat + 2]
    mov [dm_cheat + 1], bl
    mov bl, [dm_cheat + 3]
    mov [dm_cheat + 2], bl
    mov bl, [dm_cheat + 4]
    mov [dm_cheat + 3], bl
    mov [dm_cheat + 4], al
    cmp dword [dm_cheat], 'iddq'
    jne .chk_idkfa
    cmp byte [dm_cheat + 4], 'd'
    jne .chk_idkfa
    xor byte [dm_god], 1
    mov dword [dm_flash_gold], 6
    mov esi, str_msg_god
    call doom_set_msg
    jmp .chk_state
.chk_idkfa:
    cmp dword [dm_cheat], 'idkf'
    jne .chk_state
    cmp byte [dm_cheat + 4], 'a'
    jne .chk_state
    mov byte [dm_owned], 0x3F
    mov byte [dm_has_chainsaw], 1
    mov byte [dm_keys], 0x07
    mov dword [dm_bullets], 200
    mov dword [dm_shells], 50
    mov dword [dm_rockets], 50
    mov dword [dm_cells], 200
    mov dword [dm_armor], 200
    mov byte [dm_armor_type], 2
    mov dword [dm_flash_gold], 8
    mov esi, str_msg_kfa
    call doom_set_msg

.chk_state:
    movzx ebx, byte [doom_state]
    cmp ebx, 0
    je .k_title
    cmp ebx, 6
    je .k_skill
    cmp ebx, 7
    je .k_help
    cmp ebx, 5
    je .k_pause
    cmp ebx, 2
    je .k_inter
    cmp ebx, 3
    je .k_dead
    cmp ebx, 4
    je .k_win
    jmp .k_play

.k_title:
    cmp al, 0x83                        ; Up
    je .tm_u
    cmp al, 0x84                        ; Down
    je .tm_d
    cmp al, 10                          ; Enter
    je .tm_sel
    cmp al, 32
    je .tm_sel
    jmp .done
.tm_u:
    dec byte [dm_menu_sel]
    and byte [dm_menu_sel], 3
    jmp .done
.tm_d:
    inc byte [dm_menu_sel]
    and byte [dm_menu_sel], 3
    jmp .done
.tm_sel:
    movzx ecx, byte [dm_menu_sel]
    cmp ecx, 0
    je .to_skill
    cmp ecx, 1
    je .to_help
    cmp ecx, 2
    je .tog_sfx
    xor byte [doom_bgm_on], 1
    jmp .done
.to_skill:
    mov byte [doom_state], 6
    jmp .done
.to_help:
    mov byte [doom_state], 7
    jmp .done

.k_skill:
    cmp al, 27
    je .to_title
    cmp al, 0x83
    je .sk_u
    cmp al, 0x84
    je .sk_d
    cmp al, 10
    je .sk_go
    jmp .done
.sk_u:
    cmp byte [dm_skill_sel], 0
    je .done
    dec byte [dm_skill_sel]
    jmp .done
.sk_d:
    cmp byte [dm_skill_sel], 2
    jae .done
    inc byte [dm_skill_sel]
    jmp .done
.sk_go:
    mov cl, [dm_skill_sel]
    mov [doom_skill], cl
    mov byte [dm_full_reset], 1
    xor eax, eax
    call doom_load_level
    mov byte [doom_state], 1
    mov esi, doom_mel_riff
    call doom_sfx
    jmp .done

.k_help:
    cmp al, 27
    je .to_title
    cmp al, 10
    je .to_title
    cmp al, 32
    je .to_title
    jmp .done
.to_title:
    mov byte [doom_state], 0
    jmp .done

.k_pause:
    cmp al, 27
    je .resume
    cmp al, 0x83
    je .pm_u
    cmp al, 0x84
    je .pm_d
    cmp al, 10
    je .pm_sel
    jmp .done
.pm_u:
    cmp byte [dm_pause_sel], 0
    je .done
    dec byte [dm_pause_sel]
    jmp .done
.pm_d:
    cmp byte [dm_pause_sel], 5
    jae .done
    inc byte [dm_pause_sel]
    jmp .done
.pm_sel:
    movzx ecx, byte [dm_pause_sel]
    cmp ecx, 0
    je .resume
    cmp ecx, 1
    je .restart_lv
    cmp ecx, 2
    je .tog_sfx
    cmp ecx, 3
    je .tog_bgm
    cmp ecx, 4
    je .tog_mlook
    mov byte [doom_state], 0
    jmp .done
.resume:
    mov byte [doom_state], 1
    jmp .done

.k_inter:
    cmp al, 10
    je .next_lv
    cmp al, 32
    je .next_lv
    jmp .done
.next_lv:
    movzx eax, byte [doom_level]
    inc eax
    cmp eax, DOOM_NUM_LEVELS
    jae .to_win
    mov byte [dm_full_reset], 0
    call doom_load_level
    mov byte [doom_state], 1
    jmp .done
.to_win:
    mov byte [doom_state], 4
    jmp .done

.k_dead:
    cmp al, 10
    je .restart_lv
    cmp al, 'r'
    je .restart_lv
    cmp al, 'R'
    je .restart_lv
    cmp al, 27
    je .to_title
    jmp .done

.k_win:
    cmp al, 10
    je .to_title
    cmp al, 27
    je .to_title
    jmp .done

.k_play:
    cmp al, 27
    je .to_pause
    cmp al, 9                           ; Tab automap
    je .tog_map
    cmp al, 'e'
    je .do_use
    cmp al, 'E'
    je .do_use
    cmp al, 'f'
    je .do_use
    cmp al, 'F'
    je .do_use
    cmp al, 'm'
    je .tog_sfx
    cmp al, 'M'
    je .tog_sfx
    cmp al, 'b'
    je .tog_bgm
    cmp al, 'B'
    je .tog_bgm
    cmp al, 'l'
    je .tog_mlook
    cmp al, 'L'
    je .tog_mlook
    cmp al, 'r'
    je .restart_lv
    cmp al, 'R'
    je .restart_lv
    cmp al, '1'
    jb .done
    cmp al, '6'
    ja .done
    sub al, '1'
    movzx ecx, al
    mov edx, 1
    shl edx, cl
    test [dm_owned], dl
    jz .done
    inc ecx
    mov [dm_weapon], ecx
    jmp .done

.to_pause:
    mov byte [doom_state], 5
    mov byte [dm_pause_sel], 0
    jmp .done
.restart_lv:
    mov byte [dm_full_reset], 1
    movzx eax, byte [doom_level]
    call doom_load_level
    mov byte [doom_state], 1
    jmp .done
.tog_map:
    xor byte [doom_automap], 1
    jmp .done
.tog_sfx:
    xor byte [doom_sfx_on], 1
    jmp .done
.tog_bgm:
    xor byte [doom_bgm_on], 1
    jmp .done
.tog_mlook:
    xor byte [doom_mlook], 1
    jmp .done
.do_use:
    call doom_try_use
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Mouse Click Handler (EAX=cli_rel_x, EBX=cli_rel_y)
; ----------------------------------------------------------------------------
doom_handle_click:
    pushad
    ; Scale to 320x200
    mov ecx, [cli_w]
    test ecx, ecx
    jz .done
    imul eax, DOOM_W
    xor edx, edx
    div ecx
    mov ebp, eax                        ; fx
    mov ecx, [cli_h]
    test ecx, ecx
    jz .done
    mov eax, ebx
    imul eax, DOOM_H
    xor edx, edx
    div ecx
    mov edi, eax                        ; fy

    cmp byte [doom_state], 0
    je .c_title
    cmp byte [doom_state], 6
    je .c_skill
    cmp byte [doom_state], 7
    je .c_back
    cmp byte [doom_state], 5
    je .c_pause
    cmp byte [doom_state], 1
    je .c_fire
    cmp byte [doom_state], 2
    je .c_next
    cmp byte [doom_state], 3
    je .c_rst
    cmp byte [doom_state], 4
    je .c_back
    jmp .done
.c_title:
    cmp edi, 80
    jb .done
    sub edi, 80
    shr edi, 4
    cmp edi, 3
    ja .done
    mov eax, edi
    mov [dm_menu_sel], al
    mov al, 10
    call doom_handle_key
    jmp .done
.c_skill:
    cmp edi, 72
    jb .done
    sub edi, 72
    mov eax, edi
    xor edx, edx
    mov ecx, 24
    div ecx
    cmp eax, 2
    ja .done
    mov [dm_skill_sel], al
    mov al, 10
    call doom_handle_key
    jmp .done
.c_pause:
    cmp edi, 52
    jb .done
    sub edi, 52
    shr edi, 4
    cmp edi, 5
    ja .done
    mov eax, edi
    mov [dm_pause_sel], al
    mov al, 10
    call doom_handle_key
    jmp .done
.c_back:
    mov byte [doom_state], 0
    jmp .done
.c_fire:
    call doom_try_fire
    jmp .done
.c_next:
    mov al, 10
    call doom_handle_key
    jmp .done
.c_rst:
    mov al, 'r'
    call doom_handle_key
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Simulation Tick
; ----------------------------------------------------------------------------
doom_tick_game:
    pushad
    inc dword [dm_level_ticks]
    inc dword [dm_ep_ticks]

    ; Timers
    cmp dword [dm_flash_red], 0
    je .t1
    dec dword [dm_flash_red]
.t1:
    cmp dword [dm_flash_gold], 0
    je .t2
    dec dword [dm_flash_gold]
.t2:
    cmp dword [dm_flash_green], 0
    je .t3
    dec dword [dm_flash_green]
.t3:
    cmp dword [dm_fire_cd], 0
    je .t4
    dec dword [dm_fire_cd]
.t4:
    cmp dword [dm_muzzle], 0
    je .t5
    dec dword [dm_muzzle]
.t5:
    cmp dword [dm_shake], 0
    je .t6
    dec dword [dm_shake]
.t6:
    cmp dword [dm_msg_timer], 0
    je .t7
    dec dword [dm_msg_timer]
.t7:
    cmp dword [dm_face_timer], 0
    je .t8
    dec dword [dm_face_timer]
    jnz .t8
    mov byte [dm_face_state], 0
.t8:
    call doom_update_doors

    ; Focus guard: ONLY read real-time held keys when WIN_DOOM is frontmost!
    cmp byte [z_order + WIN_COUNT - 1], WIN_DOOM
    jne .after_in

    ; Optional Mouse Look (horizontal delta)
    cmp byte [doom_mlook], 1
    jne .no_ml
    mov eax, [mouse_x]
    mov ebx, eax
    sub ebx, [dm_prev_mx]
    mov [dm_prev_mx], eax
    imul ebx, 2
    add [dm_ang], ebx
    and dword [dm_ang], 1023
.no_ml:

    ; Sprint
    mov ebp, 0x00001800
    cmp byte [kbd_down + 0x2A], 1
    je .sprint
    cmp byte [kbd_down + 0x36], 1
    jne .turn
.sprint:
    mov ebp, 0x00002800

.turn:
    ; Turn Left (Q=0x10 or E0 Left=0x4B), Turn Right (C=0x2E or E0 Right=0x4D)
    cmp byte [kbd_e0_down + 0x4B], 1
    je .tl
    cmp byte [kbd_down + 0x10], 1
    jne .chk_tr
.tl:
    sub dword [dm_ang], 14
    and dword [dm_ang], 1023
.chk_tr:
    cmp byte [kbd_e0_down + 0x4D], 1
    je .tr
    cmp byte [kbd_down + 0x2E], 1
    jne .fwd_back
.tr:
    add dword [dm_ang], 14
    and dword [dm_ang], 1023

.fwd_back:
    mov ecx, [dm_ang]
    mov eax, [DOOM_COS + ecx*4]
    imul ebp
    shrd eax, edx, 16
    mov [dm_fdx], eax
    mov eax, [DOOM_SIN + ecx*4]
    imul ebp
    shrd eax, edx, 16
    mov [dm_fdy], eax

    cmp byte [kbd_down + 0x11], 1       ; W
    je .go_fwd
    cmp byte [kbd_e0_down + 0x48], 1    ; Up
    jne .chk_back
.go_fwd:
    mov eax, [dm_fdx]
    mov ebx, [dm_fdy]
    call doom_try_move
    inc dword [dm_bob]
.chk_back:
    cmp byte [kbd_down + 0x1F], 1       ; S
    je .go_back
    cmp byte [kbd_e0_down + 0x50], 1    ; Down
    jne .chk_strafe
.go_back:
    mov eax, [dm_fdx]
    neg eax
    mov ebx, [dm_fdy]
    neg ebx
    call doom_try_move
    inc dword [dm_bob]

.chk_strafe:
    cmp byte [kbd_down + 0x1E], 1       ; A
    jne .chk_sd
    mov eax, [dm_fdy]
    mov ebx, [dm_fdx]
    neg ebx
    call doom_try_move
.chk_sd:
    cmp byte [kbd_down + 0x20], 1       ; D
    jne .chk_fire
    mov eax, [dm_fdy]
    neg eax
    mov ebx, [dm_fdx]
    call doom_try_move

.chk_fire:
    cmp byte [kbd_down + 0x39], 1       ; Space
    je .do_f
    cmp byte [kbd_down + 0x1D], 1       ; Ctrl
    jne .after_in
.do_f:
    call doom_try_fire

.after_in:
    call doom_check_nukeage
    call doom_update_pickups
    call doom_update_projs
    call doom_update_parts
    call doom_update_enemies
    popad
    ret

; Periodic damage while standing on tile 8 (Nukeage)
doom_check_nukeage:
    pushad
    mov eax, [dm_px]
    shr eax, 16
    mov ebx, [dm_py]
    shr ebx, 16
    imul ebx, DOOM_MAP_W
    add ebx, eax
    cmp byte [DOOM_MAP + ebx], 8
    jne .done
    cmp dword [dm_nuke_cd], 0
    je .hurt
    dec dword [dm_nuke_cd]
    jmp .done
.hurt:
    mov dword [dm_nuke_cd], 30
    mov dword [dm_flash_green], 6
    mov esi, str_msg_nuke
    call doom_set_msg
    mov eax, 4
    call doom_damage_player
.done:
    popad
    ret

; Animate doors: open 0->64, hold 120 ticks, auto-close when clear
doom_update_doors:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, 24 * 24
    jae .done
    mov al, [DOOM_DOOR_ST + ecx]
    test al, al
    jz .nx
    cmp al, 1                           ; opening
    jne .st2
    add byte [DOOM_DOORS + ecx], 4
    cmp byte [DOOM_DOORS + ecx], 64
    jb .nx
    mov byte [DOOM_DOORS + ecx], 64
    mov byte [DOOM_DOOR_ST + ecx], 2
    mov byte [DOOM_DOOR_TM + ecx], 120
    jmp .nx
.st2:
    cmp al, 2                           ; holding open
    jne .st3
    dec byte [DOOM_DOOR_TM + ecx]
    jnz .nx
    ; Don't auto-close if player is on door tile
    mov eax, [dm_py]
    shr eax, 16
    imul eax, DOOM_MAP_W
    mov ebx, [dm_px]
    shr ebx, 16
    add eax, ebx
    cmp eax, ecx
    je .rehold
    ; Don't auto-close secret pushwalls (tile 13)
    cmp byte [DOOM_MAP + ecx], 13
    je .nx
    mov byte [DOOM_DOOR_ST + ecx], 3
    jmp .nx
.rehold:
    mov byte [DOOM_DOOR_TM + ecx], 20
    jmp .nx
.st3:
    sub byte [DOOM_DOORS + ecx], 4
    jns .nx
    mov byte [DOOM_DOORS + ecx], 0
    mov byte [DOOM_DOOR_ST + ecx], 0
.nx:
    inc ecx
    jmp .l
.done:
    popad
    ret

doom_try_move:
    pushad
    mov esi, [dm_px]
    add esi, eax
    mov edi, [dm_py]
    call doom_is_solid
    jc .mv_y
    mov [dm_px], esi
.mv_y:
    mov esi, [dm_px]
    mov edi, [dm_py]
    add edi, ebx
    call doom_is_solid
    jc .done
    mov [dm_py], edi
.done:
    popad
    ret

doom_is_solid:
    push eax
    push ebx
    mov eax, esi
    shr eax, 16
    mov ebx, edi
    shr ebx, 16
    cmp eax, DOOM_MAP_W
    jae .sol
    cmp ebx, DOOM_MAP_H
    jae .sol
    imul ebx, DOOM_MAP_W
    add ebx, eax
    mov al, [DOOM_MAP + ebx]
    test al, al
    jz .free
    cmp al, 8                           ; Nukeage
    je .free
    cmp al, 14                          ; Exit pad
    je .free
    cmp al, 6
    je .chk_d
    cmp al, 9
    je .chk_d
    cmp al, 11
    je .chk_d
    cmp al, 12
    je .chk_d
    cmp al, 13
    je .chk_d
    jmp .sol
.chk_d:
    cmp byte [DOOM_DOORS + ebx], 52
    jae .free
.sol:
    pop ebx
    pop eax
    stc
    ret
.free:
    pop ebx
    pop eax
    clc
    ret

; Line-of-sight check between (EAX,EBX) and (ECX,EDX) 16.16 -> CF=0 clear, CF=1 blocked
doom_has_los:
    pushad
    sub ecx, eax
    sub edx, ebx
    sar ecx, 4                          ; 16 steps
    sar edx, 4
    mov ebp, 15
.l:
    add eax, ecx
    add ebx, edx
    mov esi, eax
    mov edi, ebx
    call doom_is_solid
    jc .blk
    dec ebp
    jnz .l
    popad
    clc
    ret
.blk:
    popad
    stc
    ret

doom_try_use:
    pushad
    mov ecx, [dm_ang]
    mov eax, [DOOM_COS + ecx*4]
    mov ebx, [dm_px]
    add ebx, eax
    shr ebx, 16
    mov eax, [DOOM_SIN + ecx*4]
    mov edx, [dm_py]
    add edx, eax
    shr edx, 16
    cmp ebx, DOOM_MAP_W
    jae .done
    cmp edx, DOOM_MAP_H
    jae .done
    imul edx, DOOM_MAP_W
    add edx, ebx
    mov al, [DOOM_MAP + edx]
    cmp al, 6
    je .open_d
    cmp al, 9
    jne .ck_r
    test byte [dm_keys], 1
    jnz .open_d
    mov esi, str_msg_bkey
    call doom_set_msg
    jmp .done
.ck_r:
    cmp al, 11
    jne .ck_y
    test byte [dm_keys], 2
    jnz .open_d
    mov esi, str_msg_rkey
    call doom_set_msg
    jmp .done
.ck_y:
    cmp al, 12
    jne .ck_s
    test byte [dm_keys], 4
    jnz .open_d
    mov esi, str_msg_ykey
    call doom_set_msg
    jmp .done
.ck_s:
    cmp al, 13                          ; Secret pushwall!
    jne .ck_ex
    cmp byte [DOOM_DOOR_ST + edx], 0
    jne .done
    mov byte [DOOM_DOOR_ST + edx], 1
    inc dword [dm_secrets_found]
    inc dword [dm_ep_secrets]
    mov dword [dm_flash_gold], 5
    mov esi, str_msg_secret
    call doom_set_msg
    mov esi, doom_mel_door
    call doom_sfx
    jmp .done
.open_d:
    mov byte [DOOM_DOOR_ST + edx], 1
    mov esi, doom_mel_door
    call doom_sfx
    jmp .done
.ck_ex:
    cmp al, 7                           ; Exit switch!
    jne .done
    mov byte [doom_state], 2
    mov esi, doom_mel_exit
    call doom_sfx
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Damage Player (EAX = raw damage, respects God Mode & Armor Type)
; ----------------------------------------------------------------------------
doom_damage_player:
    pushad
    cmp byte [dm_god], 1
    je .done
    cmp byte [doom_skill], 0
    jne .s_ok
    shr eax, 1
    test eax, eax
    jnz .s_ok
    mov eax, 1
.s_ok:
    mov ebx, [dm_armor]
    test ebx, ebx
    jz .no_arm
    mov ecx, eax
    cmp byte [dm_armor_type], 2
    je .mega
    shr ecx, 1                          ; Green ~33-50% approx
    jmp .ab
.mega:
    shr ecx, 1
.ab:
    cmp ecx, ebx
    jbe .ab_ok
    mov ecx, ebx
.ab_ok:
    sub [dm_armor], ecx
    sub eax, ecx
.no_arm:
    sub [dm_hp], eax
    mov dword [dm_flash_red], 5
    mov byte [dm_face_state], 2
    mov dword [dm_face_timer], 15
    cmp dword [dm_hp], 0
    jg .done
    mov dword [dm_hp], 0
    mov byte [doom_state], 3            ; DEAD
    mov esi, doom_mel_die
    call doom_sfx
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Firing & Weapons (1..6)
; ----------------------------------------------------------------------------
doom_try_fire:
    pushad
    cmp dword [dm_fire_cd], 0
    jne .done
    mov eax, [dm_weapon]
    cmp eax, 1                          ; Fist / Chainsaw
    je .f_melee
    cmp eax, 2                          ; Pistol
    je .f_pistol
    cmp eax, 3                          ; Shotgun
    je .f_shot
    cmp eax, 4                          ; Chaingun
    je .f_chain
    cmp eax, 5                          ; Rocket Launcher
    je .f_rocket
    jmp .f_plasma                       ; 6: Plasma Rifle

.f_melee:
    mov dword [dm_fire_cd], 9
    mov edx, 28
    cmp byte [dm_has_chainsaw], 1
    jne .m_go
    mov dword [dm_fire_cd], 4
    mov edx, 38
    mov esi, doom_mel_saw
    call doom_sfx
.m_go:
    mov ebp, 0x0001C000                 ; range 1.75 tiles
    xor ecx, ecx
    call doom_hitscan
    jmp .done

.f_pistol:
    cmp dword [dm_bullets], 0
    jle .no_ammo
    dec dword [dm_bullets]
    mov dword [dm_fire_cd], 8
    mov dword [dm_muzzle], 3
    mov esi, doom_mel_pistol
    call doom_sfx
    mov edx, 22
    mov ebp, 0x000C0000
    xor ecx, ecx
    call doom_hitscan
    jmp .done

.f_shot:
    cmp dword [dm_shells], 0
    jle .no_ammo
    dec dword [dm_shells]
    mov dword [dm_fire_cd], 18
    mov dword [dm_muzzle], 4
    mov esi, doom_mel_shot
    call doom_sfx
    ; 5-pellet spread
    mov edx, 16
    mov ebp, 0x000A0000
    mov ecx, -24
    call doom_hitscan
    mov ecx, -12
    call doom_hitscan
    xor ecx, ecx
    call doom_hitscan
    mov ecx, 12
    call doom_hitscan
    mov ecx, 24
    call doom_hitscan
    jmp .done

.f_chain:
    cmp dword [dm_bullets], 0
    jle .no_ammo
    dec dword [dm_bullets]
    mov dword [dm_fire_cd], 3
    mov dword [dm_muzzle], 2
    mov esi, doom_mel_pistol
    call doom_sfx
    mov edx, 18
    mov ebp, 0x000C0000
    xor ecx, ecx
    call doom_hitscan
    jmp .done

.f_rocket:
    cmp dword [dm_rockets], 0
    jle .no_ammo
    dec dword [dm_rockets]
    mov dword [dm_fire_cd], 16
    mov dword [dm_muzzle], 4
    mov dword [dm_shake], 2
    mov esi, doom_mel_rocket
    call doom_sfx
    mov al, 2                           ; player rocket
    call doom_spawn_player_proj
    jmp .done

.f_plasma:
    cmp dword [dm_cells], 0
    jle .no_ammo
    dec dword [dm_cells]
    mov dword [dm_fire_cd], 4
    mov dword [dm_muzzle], 2
    mov esi, doom_mel_plasma
    call doom_sfx
    mov al, 1                           ; player plasma
    call doom_spawn_player_proj
    jmp .done

.no_ammo:
    mov dword [dm_weapon], 1            ; auto-switch to Fist/Chainsaw
.done:
    popad
    ret

; Wall-occluded Hitscan (EDX=damage, EBP=max_range_16_16, ECX=angle_offset)
doom_hitscan:
    pushad
    mov [dm_hs_dmg], edx
    mov [dm_hs_rng], ebp
    mov eax, [dm_ang]
    add eax, ecx
    and eax, 1023
    mov [dm_hs_ang], eax
    mov esi, [dm_px]
    mov edi, [dm_py]
    mov eax, [DOOM_COS + eax*4]
    sar eax, 3                          ; 1/8 tile step
    mov [dm_hs_dx], eax
    mov eax, [dm_hs_ang]
    mov eax, [DOOM_SIN + eax*4]
    sar eax, 3
    mov [dm_hs_dy], eax

    xor ebp, ebp                        ; step count
.march:
    add esi, [dm_hs_dx]
    add edi, [dm_hs_dy]
    add ebp, 0x00002000
    cmp ebp, [dm_hs_rng]
    ja .done
    ; Hit wall?
    call doom_is_solid
    jnc .chk_ents
    mov al, 1                           ; bullet puff
    call doom_spawn_part
    jmp .done
.chk_ents:
    xor ecx, ecx
.el:
    cmp ecx, DOOM_MAX_ENTS
    jae .march
    imul ebx, ecx, 32
    add ebx, DOOM_ENTS
    mov al, [ebx + DE_TYPE]
    cmp al, 1
    jb .enx
    cmp al, 7
    ja .enx
    mov eax, [ebx + DE_X]
    sub eax, esi
    jns .axp
    neg eax
.axp:
    cmp eax, 0x00007000
    ja .enx
    mov eax, [ebx + DE_Y]
    sub eax, edi
    jns .ayp
    neg eax
.ayp:
    cmp eax, 0x00007000
    ja .enx
    ; Hit entity EBX!
    mov edx, [dm_hs_dmg]
    call doom_damage_ent
    mov al, 2                           ; blood splatter
    call doom_spawn_part
    jmp .done
.enx:
    inc ecx
    jmp .el
.done:
    popad
    ret

; Damage Entity (EBX = entity ptr, EDX = dmg)
doom_damage_ent:
    pushad
    mov ax, [ebx + DE_HP]
    sub ax, dx
    mov [ebx + DE_HP], ax
    mov dword [ebx + DE_HURT], 5
    mov byte [ebx + DE_STATE], 1
    test ax, ax
    jg .done
    mov al, [ebx + DE_TYPE]
    cmp al, 7                           ; Barrel explosion!
    je .explode_barrel
    cmp al, 2                           ; Shotgun Guy drops Shotgun!
    jne .die_norm
    mov byte [ebx + DE_TYPE], 21        ; Shotgun pickup!
    inc dword [dm_kills]
    inc dword [dm_ep_kills]
    mov esi, doom_mel_die
    call doom_sfx
    jmp .done
.die_norm:
    cmp al, 4
    jae .big_corpse
    mov byte [ebx + DE_TYPE], 25
    jmp .cnt_k
.big_corpse:
    mov byte [ebx + DE_TYPE], 26
.cnt_k:
    inc dword [dm_kills]
    inc dword [dm_ep_kills]
    mov esi, doom_mel_die
    call doom_sfx
    jmp .done
.explode_barrel:
    mov byte [ebx + DE_TYPE], 0
    mov esi, [ebx + DE_X]
    mov edi, [ebx + DE_Y]
    call doom_do_explosion
.done:
    popad
    ret

; Splash damage explosion at (ESI, EDI)
doom_do_explosion:
    pushad
    mov dword [dm_shake], 6
    mov al, 3                           ; explosion particle
    call doom_spawn_part
    mov esi, doom_mel_boom
    call doom_sfx
    popad
    pushad
    xor ecx, ecx
.l:
    cmp ecx, DOOM_MAX_ENTS
    jae .chk_pl
    imul ebx, ecx, 32
    add ebx, DOOM_ENTS
    mov al, [ebx + DE_TYPE]
    cmp al, 1
    jb .nx
    cmp al, 7
    ja .nx
    mov eax, [ebx + DE_X]
    sub eax, esi
    jns .xp
    neg eax
.xp:
    mov edx, [ebx + DE_Y]
    sub edx, edi
    jns .yp
    neg edx
.yp:
    add eax, edx
    cmp eax, 0x00028000                 ; 2.5 tile blast radius
    ja .nx
    mov edx, 90
    call doom_damage_ent
.nx:
    inc ecx
    jmp .l
.chk_pl:
    mov eax, [dm_px]
    sub eax, esi
    jns .pxp
    neg eax
.pxp:
    mov edx, [dm_py]
    sub edx, edi
    jns .pyp
    neg edx
.pyp:
    add eax, edx
    cmp eax, 0x00020000
    ja .done
    mov eax, 18
    call doom_damage_player
.done:
    popad
    ret

doom_spawn_part:
    ; AL=type, ESI=x, EDI=y
    pushad
    xor ecx, ecx
.l:
    cmp ecx, DOOM_MAX_PARTS
    jae .done
    imul ebx, ecx, 24
    add ebx, DOOM_PARTS
    cmp byte [ebx + PT_ACTIVE], 0
    je .got
    inc ecx
    jmp .l
.got:
    mov [ebx + PT_ACTIVE], al
    mov [ebx + PT_X], esi
    mov [ebx + PT_Y], edi
    mov dword [ebx + PT_DX], 0
    mov dword [ebx + PT_DY], 0
    mov dword [ebx + PT_LIFE], 10
    cmp al, 3
    jne .done
    mov dword [ebx + PT_LIFE], 14
.done:
    popad
    ret

doom_spawn_player_proj:
    ; AL=type (1=plasma, 2=rocket)
    pushad
    xor ecx, ecx
.l:
    cmp ecx, DOOM_MAX_PROJS
    jae .done
    imul edi, ecx, 24
    add edi, DOOM_PROJS
    cmp byte [edi + DP_ACTIVE], 0
    je .got
    inc ecx
    jmp .l
.got:
    mov [edi + DP_ACTIVE], al
    mov eax, [dm_px]
    mov [edi + DP_X], eax
    mov eax, [dm_py]
    mov [edi + DP_Y], eax
    mov ecx, [dm_ang]
    mov eax, [DOOM_COS + ecx*4]
    sar eax, 2
    mov [edi + DP_DX], eax
    mov eax, [DOOM_SIN + ecx*4]
    sar eax, 2
    mov [edi + DP_DY], eax
    mov dword [edi + DP_LIFE], 48
.done:
    popad
    ret

doom_spawn_enemy_proj:
    ; AL=type (3=imp fireball, 4=baron plasma), EBX=enemy ptr
    pushad
    xor ecx, ecx
.l:
    cmp ecx, DOOM_MAX_PROJS
    jae .done
    imul edi, ecx, 24
    add edi, DOOM_PROJS
    cmp byte [edi + DP_ACTIVE], 0
    je .got
    inc ecx
    jmp .l
.got:
    mov [edi + DP_ACTIVE], al
    mov eax, [ebx + DE_X]
    mov [edi + DP_X], eax
    mov eax, [ebx + DE_Y]
    mov [edi + DP_Y], eax
    mov eax, [dm_px]
    sub eax, [ebx + DE_X]
    sar eax, 4
    mov [edi + DP_DX], eax
    mov eax, [dm_py]
    sub eax, [ebx + DE_Y]
    sar eax, 4
    mov [edi + DP_DY], eax
    mov dword [edi + DP_LIFE], 45
.done:
    popad
    ret

doom_update_projs:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, DOOM_MAX_PROJS
    jae .done
    imul edi, ecx, 24
    add edi, DOOM_PROJS
    mov al, [edi + DP_ACTIVE]
    test al, al
    jz .nx
    mov esi, [edi + DP_X]
    add esi, [edi + DP_DX]
    mov [edi + DP_X], esi
    mov ebx, [edi + DP_Y]
    add ebx, [edi + DP_DY]
    mov [edi + DP_Y], ebx
    dec dword [edi + DP_LIFE]
    jz .kill
    ; Wall check
    push edi
    mov edi, ebx
    call doom_is_solid
    pop edi
    jc .hit_wall
    ; Player proj vs enemies
    cmp al, 2
    ja .vs_player
    push ecx
    xor ecx, ecx
.el:
    cmp ecx, DOOM_MAX_ENTS
    jae .el_d
    imul ebp, ecx, 32
    add ebp, DOOM_ENTS
    mov ah, [ebp + DE_TYPE]
    cmp ah, 1
    jb .enx
    cmp ah, 7
    ja .enx
    mov edx, [ebp + DE_X]
    sub edx, esi
    jns .xp
    neg edx
.xp:
    cmp edx, 0x00008000
    ja .enx
    mov edx, [ebp + DE_Y]
    sub edx, ebx
    jns .yp
    neg edx
.yp:
    cmp edx, 0x00008000
    ja .enx
    ; Hit!
    pop ecx
    cmp al, 2
    je .rocket_boom
    push ebx
    mov ebx, ebp
    mov edx, 28
    call doom_damage_ent
    pop ebx
    mov byte [edi + DP_ACTIVE], 0
    jmp .nx
.enx:
    inc ecx
    jmp .el
.el_d:
    pop ecx
    jmp .nx
.vs_player:
    mov edx, [dm_px]
    sub edx, esi
    jns .pxp
    neg edx
.pxp:
    cmp edx, 0x00008000
    ja .nx
    mov edx, [dm_py]
    sub edx, ebx
    jns .pyp
    neg edx
.pyp:
    cmp edx, 0x00008000
    ja .nx
    mov byte [edi + DP_ACTIVE], 0
    mov edx, 10
    cmp al, 4
    jne .dp_go
    mov edx, 18
.dp_go:
    mov eax, edx
    call doom_damage_player
    jmp .nx
.hit_wall:
    cmp al, 2
    je .rocket_boom
    mov byte [edi + DP_ACTIVE], 0
    jmp .nx
.rocket_boom:
    mov byte [edi + DP_ACTIVE], 0
    mov edi, ebx
    call doom_do_explosion
    jmp .nx
.kill:
    mov byte [edi + DP_ACTIVE], 0
.nx:
    inc ecx
    jmp .l
.done:
    popad
    ret

doom_update_parts:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, DOOM_MAX_PARTS
    jae .done
    imul ebx, ecx, 24
    add ebx, DOOM_PARTS
    cmp byte [ebx + PT_ACTIVE], 0
    je .nx
    dec dword [ebx + PT_LIFE]
    jnz .nx
    mov byte [ebx + PT_ACTIVE], 0
.nx:
    inc ecx
    jmp .l
.done:
    popad
    ret

doom_update_pickups:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, DOOM_MAX_ENTS
    jae .done
    imul esi, ecx, 32
    add esi, DOOM_ENTS
    mov al, [esi + DE_TYPE]
    cmp al, 8
    jb .nx
    cmp al, 24
    ja .nx
    mov ebx, [esi + DE_X]
    sub ebx, [dm_px]
    jns .bxp
    neg ebx
.bxp:
    cmp ebx, 0x0000B000
    ja .nx
    mov ebx, [esi + DE_Y]
    sub ebx, [dm_py]
    jns .byp
    neg ebx
.byp:
    cmp ebx, 0x0000B000
    ja .nx

    ; Picked up!
    mov byte [esi + DE_TYPE], 0
    inc dword [dm_items_got]
    mov dword [dm_flash_gold], 4
    mov byte [dm_face_state], 1
    mov dword [dm_face_timer], 15
    mov esi, doom_mel_pick
    call doom_sfx

    cmp al, 8
    je .pk_stim
    cmp al, 9
    je .pk_med
    cmp al, 10
    je .pk_garm
    cmp al, 11
    je .pk_marm
    cmp al, 12
    je .pk_soul
    cmp al, 13
    je .pk_bul
    cmp al, 14
    je .pk_shl
    cmp al, 15
    je .pk_rkt
    cmp al, 16
    je .pk_cel
    cmp al, 17
    je .pk_bk
    cmp al, 18
    je .pk_rk
    cmp al, 19
    je .pk_yk
    cmp al, 20
    je .pk_saw
    cmp al, 21
    je .pk_shot
    cmp al, 22
    je .pk_chain
    cmp al, 23
    je .pk_rl
    jmp .pk_plas

.pk_stim:
    add dword [dm_hp], 15
    mov esi, str_msg_stim
    jmp .cap_hp
.pk_med:
    add dword [dm_hp], 30
    mov esi, str_msg_med
.cap_hp:
    cmp dword [dm_hp], 100
    jbe .pm
    mov dword [dm_hp], 100
    jmp .pm
.pk_garm:
    mov dword [dm_armor], 100
    mov byte [dm_armor_type], 1
    mov esi, str_msg_arm
    jmp .pm
.pk_marm:
    mov dword [dm_armor], 200
    mov byte [dm_armor_type], 2
    mov esi, str_msg_arm
    jmp .pm
.pk_soul:
    add dword [dm_hp], 100
    cmp dword [dm_hp], 200
    jbe .ps_m
    mov dword [dm_hp], 200
.ps_m:
    mov esi, str_msg_soul
    jmp .pm
.pk_bul:
    add dword [dm_bullets], 20
    mov esi, str_msg_ammo
    jmp .pm
.pk_shl:
    add dword [dm_shells], 8
    mov esi, str_msg_ammo
    jmp .pm
.pk_rkt:
    add dword [dm_rockets], 5
    mov esi, str_msg_ammo
    jmp .pm
.pk_cel:
    add dword [dm_cells], 25
    mov esi, str_msg_ammo
    jmp .pm
.pk_bk:
    or byte [dm_keys], 1
    mov esi, str_msg_gotbk
    jmp .pm
.pk_rk:
    or byte [dm_keys], 2
    mov esi, str_msg_gotrk
    jmp .pm
.pk_yk:
    or byte [dm_keys], 4
    mov esi, str_msg_gotyk
    jmp .pm
.pk_saw:
    mov byte [dm_has_chainsaw], 1
    mov dword [dm_weapon], 1
    mov esi, str_msg_saw
    jmp .pm
.pk_shot:
    or byte [dm_owned], 0x04
    add dword [dm_shells], 8
    mov dword [dm_weapon], 3
    mov esi, str_msg_shot
    jmp .pm
.pk_chain:
    or byte [dm_owned], 0x08
    add dword [dm_bullets], 20
    mov dword [dm_weapon], 4
    mov esi, str_msg_chain
    jmp .pm
.pk_rl:
    or byte [dm_owned], 0x10
    add dword [dm_rockets], 5
    mov dword [dm_weapon], 5
    mov esi, str_msg_rl
    jmp .pm
.pk_plas:
    or byte [dm_owned], 0x20
    add dword [dm_cells], 30
    mov dword [dm_weapon], 6
    mov esi, str_msg_plas
.pm:
    call doom_set_msg
.nx:
    inc ecx
    jmp .l
.done:
    popad
    ret

doom_update_enemies:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, DOOM_MAX_ENTS
    jae .done
    imul ebx, ecx, 32
    add ebx, DOOM_ENTS
    mov al, [ebx + DE_TYPE]
    cmp al, 1
    jb .nx
    cmp al, 6
    ja .nx
    inc byte [ebx + DE_ANIM]
    cmp dword [ebx + DE_HURT], 0
    je .c1
    dec dword [ebx + DE_HURT]
.c1:
    cmp dword [ebx + DE_COOL], 0
    je .ai
    dec dword [ebx + DE_COOL]
.ai:
    mov eax, [dm_px]
    sub eax, [ebx + DE_X]
    mov edx, [dm_py]
    sub edx, [ebx + DE_Y]
    ; Manhattan distance
    mov esi, eax
    test esi, esi
    jns .xp
    neg esi
.xp:
    mov edi, edx
    test edi, edi
    jns .yp
    neg edi
.yp:
    add esi, edi                        ; dist
    cmp esi, 0x00090000                 ; aggro within 9 tiles
    ja .nx

    ; Move toward player with solid wall sliding if > 1.4 tiles away
    cmp esi, 0x00016000
    jbe .atk
    sar eax, 7
    sar edx, 7
    push esi
    push edi
    mov esi, [ebx + DE_X]
    add esi, eax
    mov edi, [ebx + DE_Y]
    call doom_is_solid
    jc .mv_y
    mov [ebx + DE_X], esi
.mv_y:
    mov esi, [ebx + DE_X]
    mov edi, [ebx + DE_Y]
    add edi, edx
    call doom_is_solid
    jc .mv_d
    mov [ebx + DE_Y], edi
.mv_d:
    pop edi
    pop esi

.atk:
    cmp dword [ebx + DE_COOL], 0
    jne .nx
    mov al, [ebx + DE_TYPE]
    cmp al, 3                           ; Imp fireball
    je .a_imp
    cmp al, 6                           ; Baron plasma
    je .a_baron
    cmp al, 5                           ; Cacodemon fireball
    je .a_imp
    ; Melee / close hitscan
    cmp esi, 0x00028000
    ja .nx
    mov dword [ebx + DE_COOL], 38
    mov eax, 6
    call doom_damage_player
    jmp .nx
.a_imp:
    mov dword [ebx + DE_COOL], 50
    mov al, 3
    call doom_spawn_enemy_proj
    jmp .nx
.a_baron:
    mov dword [ebx + DE_COOL], 42
    mov al, 4
    call doom_spawn_enemy_proj
.nx:
    inc ecx
    jmp .l
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; 320x200 Renderer (Exact-DDA + Z-Buffered Sprites + Weapon + Status Bar)
; ----------------------------------------------------------------------------
doom_render_frame:
    pushad
    movzx eax, byte [doom_state]
    cmp eax, 0
    je doom_render_title
    cmp eax, 6
    je doom_render_skill
    cmp eax, 7
    je doom_render_help
    cmp eax, 2
    je doom_render_inter
    cmp eax, 4
    je doom_render_win
    cmp byte [doom_automap], 1
    je doom_render_automap

    ; 1. Compute camera direction & plane vectors
    mov ecx, [dm_ang]
    mov eax, [DOOM_COS + ecx*4]
    mov [dm_dirX], eax
    mov ebx, [DOOM_SIN + ecx*4]
    mov [dm_dirY], ebx
    ; planeX = -dirY * 2 / 3, planeY = dirX * 2 / 3
    mov eax, ebx
    neg eax
    shl eax, 1
    cdq
    mov esi, 3
    idiv esi
    mov [dm_planeX], eax
    mov eax, [dm_dirX]
    shl eax, 1
    cdq
    idiv esi
    mov [dm_planeY], eax

    ; Subtle view-bob
    mov eax, [dm_bob]
    and eax, 7
    cmp eax, 4
    jbe .bob_ok
    neg eax
    add eax, 8
.bob_ok:
    mov [dm_bob_y], eax

    ; 2. Draw sky/ceiling & floor depth gradient
    mov edi, DOOM_FB
    xor ebx, ebx
.bg_y:
    cmp ebx, DOOM_VIEW_H
    jae .rays
    cmp ebx, DOOM_HALF_H
    jae .bg_fl
    mov eax, ebx
    shr eax, 3
    mov esi, 0x00181C28
    imul eax, 0x00020203
    add esi, eax
    jmp .bg_go
.bg_fl:
    mov eax, ebx
    sub eax, DOOM_HALF_H
    shr eax, 3
    mov esi, 0x0024201C
    imul eax, 0x00030302
    add esi, eax
.bg_go:
    mov eax, esi
    mov ecx, DOOM_W
    rep stosd
    inc ebx
    jmp .bg_y

    ; 3. Exact-DDA Wall Raycaster (320 columns)
.rays:
    xor ebp, ebp
.col_l:
    cmp ebp, DOOM_W
    jae .after_rays

    ; cameraX = ((2*x - 320) << 16) / 320
    mov eax, ebp
    shl eax, 1
    sub eax, 320
    shl eax, 16
    cdq
    mov ecx, 320
    idiv ecx
    mov [dm_camX], eax

    ; rayDirX = dirX + (planeX * camX >> 16)
    imul dword [dm_planeX]
    shrd eax, edx, 16
    add eax, [dm_dirX]
    mov [dm_rDirX], eax

    ; rayDirY = dirY + (planeY * camX >> 16)
    mov eax, [dm_camX]
    imul dword [dm_planeY]
    shrd eax, edx, 16
    add eax, [dm_dirY]
    mov [dm_rDirY], eax

    ; mapX, mapY
    mov eax, [dm_px]
    shr eax, 16
    mov [dm_mapX], eax
    mov eax, [dm_py]
    shr eax, 16
    mov [dm_mapY], eax

    ; deltaDistX = abs(0x100000000 / rDirX)
    mov ebx, [dm_rDirX]
    test ebx, ebx
    jns .dx_p
    neg ebx
.dx_p:
    cmp ebx, 16
    jae .dx_div
    mov dword [dm_dDistX], 0x10000000
    jmp .dy_c
.dx_div:
    mov edx, 1
    xor eax, eax
    div ebx
    mov [dm_dDistX], eax

.dy_c:
    mov ebx, [dm_rDirY]
    test ebx, ebx
    jns .dy_p
    neg ebx
.dy_p:
    cmp ebx, 16
    jae .dy_div
    mov dword [dm_dDistY], 0x10000000
    jmp .step_init
.dy_div:
    mov edx, 1
    xor eax, eax
    div ebx
    mov [dm_dDistY], eax

.step_init:
    cmp dword [dm_rDirX], 0
    jge .sx_pos
    mov dword [dm_stepX], -1
    mov eax, [dm_px]
    and eax, 0xFFFF
    mul dword [dm_dDistX]
    shrd eax, edx, 16
    mov [dm_sDistX], eax
    jmp .sy_i
.sx_pos:
    mov dword [dm_stepX], 1
    mov eax, 0x10000
    mov ebx, [dm_px]
    and ebx, 0xFFFF
    sub eax, ebx
    mul dword [dm_dDistX]
    shrd eax, edx, 16
    mov [dm_sDistX], eax

.sy_i:
    cmp dword [dm_rDirY], 0
    jge .sy_pos
    mov dword [dm_stepY], -1
    mov eax, [dm_py]
    and eax, 0xFFFF
    mul dword [dm_dDistY]
    shrd eax, edx, 16
    mov [dm_sDistY], eax
    jmp .dda
.sy_pos:
    mov dword [dm_stepY], 1
    mov eax, 0x10000
    mov ebx, [dm_py]
    and ebx, 0xFFFF
    sub eax, ebx
    mul dword [dm_dDistY]
    shrd eax, edx, 16
    mov [dm_sDistY], eax

.dda:
    mov ecx, 40                         ; max steps
.dda_l:
    mov eax, [dm_sDistX]
    cmp eax, [dm_sDistY]
    jae .dda_y
    add eax, [dm_dDistX]
    mov [dm_sDistX], eax
    mov eax, [dm_stepX]
    add [dm_mapX], eax
    mov byte [dm_side], 0
    jmp .dda_chk
.dda_y:
    mov eax, [dm_sDistY]
    add eax, [dm_dDistY]
    mov [dm_sDistY], eax
    mov eax, [dm_stepY]
    add [dm_mapY], eax
    mov byte [dm_side], 1
.dda_chk:
    mov eax, [dm_mapX]
    mov ebx, [dm_mapY]
    cmp eax, DOOM_MAP_W
    jae .no_hit
    cmp ebx, DOOM_MAP_H
    jae .no_hit
    imul ebx, DOOM_MAP_W
    add ebx, eax
    mov byte [DOOM_VIS + ebx], 1
    mov al, [DOOM_MAP + ebx]
    test al, al
    jz .dda_nx
    cmp al, 8                           ; Nukeage floor only
    je .dda_nx
    cmp al, 14                          ; Exit pad floor only
    je .dda_nx
    cmp al, 6
    je .dda_door
    cmp al, 9
    je .dda_door
    cmp al, 11
    je .dda_door
    cmp al, 12
    je .dda_door
    cmp al, 13
    je .dda_door
    jmp .hit
.dda_door:
    mov dl, [DOOM_DOORS + ebx]
    cmp dl, 60
    jae .dda_nx
    mov [dm_door_off], dl
    jmp .hit
.dda_nx:
    dec ecx
    jnz .dda_l
    jmp .no_hit

.hit:
    mov [dm_hit_tile], al
    cmp byte [dm_side], 0
    jne .pw_y
    mov eax, [dm_sDistX]
    sub eax, [dm_dDistX]
    jmp .pw_ok
.pw_y:
    mov eax, [dm_sDistY]
    sub eax, [dm_dDistY]
.pw_ok:
    cmp eax, 0x00001000
    jae .pw_st
    mov eax, 0x00001000
.pw_st:
    mov [dm_perp], eax
    mov [DOOM_ZBUF + ebp*4], eax

    ; lineHeight = (DOOM_VIEW_H << 16) / perp
    mov ebx, eax
    mov eax, DOOM_VIEW_H << 16
    xor edx, edx
    div ebx
    mov [dm_line_h], eax
    mov ecx, eax
    shr eax, 1
    mov edx, DOOM_HALF_H
    add edx, [dm_bob_y]
    sub edx, eax
    mov [dm_draw_s], edx                ; unclamped top_y

    ; Exact wallX fractional texture coordinate
    cmp byte [dm_side], 0
    jne .wx_y
    mov eax, [dm_perp]
    imul dword [dm_rDirY]
    shrd eax, edx, 16
    add eax, [dm_py]
    jmp .wx_ok
.wx_y:
    mov eax, [dm_perp]
    imul dword [dm_rDirX]
    shrd eax, edx, 16
    add eax, [dm_px]
.wx_ok:
    and eax, 0xFFFF
    shr eax, 10
    and eax, 63
    mov [dm_tex_x], eax

    ; Texture base
    movzx eax, byte [dm_hit_tile]
    dec eax
    cmp eax, 15
    jbe .tx_ok
    xor eax, eax
.tx_ok:
    shl eax, 14
    add eax, DOOM_TEX
    mov [dm_tex_ptr], eax

    ; Compute brightness shade (0..255): closer = brighter, side==1 darker
    mov eax, [dm_perp]
    shr eax, 13                         ; ~0..128
    mov esi, 255
    sub esi, eax
    cmp byte [dm_side], 1
    jne .sh_m
    imul esi, 3
    shr esi, 2
.sh_m:
    cmp dword [dm_muzzle], 0
    je .sh_c
    add esi, 48
.sh_c:
    cmp esi, 50
    jge .sh_c2
    mov esi, 50
.sh_c2:
    cmp esi, 255
    jbe .sh_ok
    mov esi, 255
.sh_ok:
    mov [dm_shade], esi

    ; Clamp drawStart / drawEnd to 0..DOOM_VIEW_H-1
    mov esi, [dm_draw_s]
    mov edi, esi
    add edi, [dm_line_h]
    cmp esi, 0
    jge .ds_ok
    xor esi, esi
.ds_ok:
    cmp edi, DOOM_VIEW_H
    jbe .de_ok
    mov edi, DOOM_VIEW_H
.de_ok:
    mov [dm_draw_e], edi

    ; Draw textured vertical wall strip
    push ebp
    mov ebx, esi
.wy_l:
    cmp ebx, [dm_draw_e]
    jae .wy_d
    mov eax, ebx
    sub eax, [dm_draw_s]
    shl eax, 6
    xor edx, edx
    div dword [dm_line_h]
    and eax, 63
    shl eax, 6
    add eax, [dm_tex_x]
    mov ecx, [dm_tex_ptr]
    mov eax, [ecx + eax*4]
    ; Apply distance/face shading
    mov ecx, [dm_shade]
    call doom_shade_px
    push ebx
    imul ebx, DOOM_W
    add ebx, ebp
    mov [DOOM_FB + ebx*4], eax
    pop ebx
    inc ebx
    jmp .wy_l
.wy_d:
    pop ebp
    jmp .col_nx

.no_hit:
    mov dword [DOOM_ZBUF + ebp*4], 0x7FFFFFFF
.col_nx:
    inc ebp
    jmp .col_l

.after_rays:
    ; 4. Floor highlight hint for Nukeage (tile 8) & ExitPad (tile 14)
    call doom_render_floor_fx
    ; 5. Z-Buffered Sprites, Projectiles & Particles
    call doom_render_sprites
    ; 6. Weapon, Crosshair, HUD Message, Status Bar, Flashes
    call doom_draw_weapon
    call doom_draw_crosshair
    call doom_draw_hud_msg
    call doom_draw_statusbar
    call doom_apply_flashes
    cmp byte [doom_state], 5
    jne .chk_dead_ov
    call doom_draw_pause_ov
.chk_dead_ov:
    cmp byte [doom_state], 3
    jne .r_done
    call doom_draw_dead_ov
.r_done:
    popad
    ret

; Fast floor FX pass for visible Nukeage/ExitPad under player feet
doom_render_floor_fx:
    pushad
    mov eax, [dm_px]
    shr eax, 16
    mov ebx, [dm_py]
    shr ebx, 16
    imul ebx, DOOM_MAP_W
    add ebx, eax
    mov al, [DOOM_MAP + ebx]
    cmp al, 8
    jne .chk_ep
    ; Subtle green toxic floor glow along bottom
    mov edi, DOOM_FB + (148 * DOOM_W * 4)
    mov ecx, DOOM_W * 20
.gl:
    or dword [edi], 0x00004800
    add edi, 4
    dec ecx
    jnz .gl
    jmp .done
.chk_ep:
    cmp al, 14
    jne .done
    mov edi, DOOM_FB + (148 * DOOM_W * 4)
    mov ecx, DOOM_W * 20
.cl:
    or dword [edi], 0x00004050
    add edi, 4
    dec ecx
    jnz .cl
.done:
    popad
    ret

; Scale RGB channels of EAX by ECX (0..255)
doom_shade_px:
    push ebx
    push edx
    mov ebx, eax
    and ebx, 0xFF
    imul ebx, ecx
    shr ebx, 8
    mov edx, eax
    shr edx, 8
    and edx, 0xFF
    imul edx, ecx
    shr edx, 8
    shl edx, 8
    or ebx, edx
    mov edx, eax
    shr edx, 16
    and edx, 0xFF
    imul edx, ecx
    shr edx, 8
    shl edx, 16
    or ebx, edx
    mov eax, ebx
    pop edx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; Z-Buffered Billboard Sprite, Projectile & Particle Renderer
; ----------------------------------------------------------------------------
doom_render_sprites:
    pushad
    xor ebp, ebp                        ; render list count

    ; Collect entities
    xor ecx, ecx
.ce_l:
    cmp ecx, DOOM_MAX_ENTS
    jae .cp_start
    cmp ebp, DOOM_MAX_RLIST
    jae .sort
    imul esi, ecx, 32
    add esi, DOOM_ENTS
    movzx eax, byte [esi + DE_TYPE]
    test eax, eax
    jz .ce_nx
    ; Map DE_TYPE -> sprite slot
    xor ebx, ebx                        ; flags
    cmp eax, 6
    ja .ce_not_en
    ; Enemies 1..6 -> slots (type-1)*2 + anim_frame
    dec eax
    shl eax, 1
    test byte [esi + DE_ANIM], 8
    jz .ce_f0
    inc eax
.ce_f0:
    jmp .ce_add
.ce_not_en:
    cmp eax, 7                          ; Barrel
    jne .ce_pk
    mov eax, 12
    jmp .ce_add
.ce_pk:
    cmp eax, 24
    ja .ce_corpse
    add eax, 7                          ; 8->15 (Stimpack) .. 24->31 (Plasma)
    cmp eax, 19                         ; SoulSphere fullbright
    je .ce_fb
    cmp eax, 24                         ; Keys fullbright
    jb .ce_add
    cmp eax, 26
    ja .ce_add
.ce_fb:
    or bl, 1
    jmp .ce_add
.ce_corpse:
    add eax, 7                          ; 25->32, 26->33
.ce_add:
    cmp dword [esi + DE_HURT], 0
    je .ce_nh
    or bl, 2
.ce_nh:
    push ecx
    push eax
    push ebx
    mov eax, [esi + DE_X]
    mov ebx, [esi + DE_Y]
    pop edx
    pop ecx
    call doom_rlist_push
    pop ecx
.ce_nx:
    inc ecx
    jmp .ce_l

    ; Collect projectiles
.cp_start:
    xor ecx, ecx
.cp_l:
    cmp ecx, DOOM_MAX_PROJS
    jae .pt_start
    cmp ebp, DOOM_MAX_RLIST
    jae .sort
    imul esi, ecx, 24
    add esi, DOOM_PROJS
    movzx eax, byte [esi + DP_ACTIVE]
    test eax, eax
    jz .cp_nx
    add eax, 33                         ; 1->34, 2->35, 3->36, 4->37
    push ecx
    mov ecx, eax
    mov eax, [esi + DP_X]
    mov ebx, [esi + DP_Y]
    mov edx, 1                          ; full-bright
    call doom_rlist_push
    pop ecx
.cp_nx:
    inc ecx
    jmp .cp_l

    ; Collect particles
.pt_start:
    xor ecx, ecx
.pt_l:
    cmp ecx, DOOM_MAX_PARTS
    jae .sort
    cmp ebp, DOOM_MAX_RLIST
    jae .sort
    imul esi, ecx, 24
    add esi, DOOM_PARTS
    movzx eax, byte [esi + PT_ACTIVE]
    test eax, eax
    jz .pt_nx
    mov edx, 0
    cmp al, 1
    jne .pt_2
    mov eax, 38
    jmp .pt_go
.pt_2:
    cmp al, 2
    jne .pt_3
    mov eax, 39
    jmp .pt_go
.pt_3:
    mov eax, 13
    mov edx, 1
    cmp dword [esi + PT_LIFE], 7
    ja .pt_go
    mov eax, 14
.pt_go:
    push ecx
    mov ecx, eax
    mov eax, [esi + PT_X]
    mov ebx, [esi + PT_Y]
    call doom_rlist_push
    pop ecx
.pt_nx:
    inc ecx
    jmp .pt_l

    ; Insertion sort back-to-front (largest dist first)
.sort:
    cmp ebp, 2
    jb .draw_all
    mov ecx, 1
.si:
    cmp ecx, ebp
    jae .draw_all
    mov edx, ecx
.sj:
    test edx, edx
    jz .si_n
    imul esi, edx, 16
    add esi, DOOM_RLIST
    mov eax, [esi + RL_DIST]
    cmp eax, [esi - 16 + RL_DIST]
    jbe .si_n
    ; Swap 16 bytes
    push ecx
    mov ecx, 4
.sw:
    mov eax, [esi]
    xchg eax, [esi - 16]
    mov [esi], eax
    add esi, 4
    dec ecx
    jnz .sw
    pop ecx
    dec edx
    jmp .sj
.si_n:
    inc ecx
    jmp .si

    ; Compute invDet = 1 / (planeX*dirY - dirX*planeY)
.draw_all:
    mov eax, [dm_planeX]
    imul dword [dm_dirY]
    shrd eax, edx, 16
    mov ebx, eax
    mov eax, [dm_dirX]
    imul dword [dm_planeY]
    shrd eax, edx, 16
    sub ebx, eax                        ; det (16.16)
    test ebx, ebx
    jz .done
    mov [dm_det], ebx

    ; Draw each sprite
    xor ecx, ecx
.ds_l:
    cmp ecx, ebp
    jae .done
    push ecx
    push ebp
    imul esi, ecx, 16
    add esi, DOOM_RLIST
    mov eax, [esi + RL_X]
    sub eax, [dm_px]
    mov [dm_sp_x], eax
    mov eax, [esi + RL_Y]
    sub eax, [dm_py]
    mov [dm_sp_y], eax
    movzx eax, word [esi + RL_SPR]
    shl eax, 12                         ; * 4096
    add eax, DOOM_SPR
    mov [dm_sp_ptr], eax
    mov al, [esi + RL_FLAGS]
    mov [dm_sp_flg], al

    ; transformX = (dirY*sx - dirX*sy) / det
    mov eax, [dm_dirY]
    imul dword [dm_sp_x]
    shrd eax, edx, 16
    mov ebx, eax
    mov eax, [dm_dirX]
    imul dword [dm_sp_y]
    shrd eax, edx, 16
    sub ebx, eax
    mov eax, ebx
    mov edx, ebx
    sar edx, 31
    shld edx, eax, 16
    shl eax, 16
    idiv dword [dm_det]
    mov [dm_tr_x], eax

    ; transformY = (-planeY*sx + planeX*sy) / det
    mov eax, [dm_planeX]
    imul dword [dm_sp_y]
    shrd eax, edx, 16
    mov ebx, eax
    mov eax, [dm_planeY]
    imul dword [dm_sp_x]
    shrd eax, edx, 16
    sub ebx, eax
    mov eax, ebx
    mov edx, ebx
    sar edx, 31
    shld edx, eax, 16
    shl eax, 16
    idiv dword [dm_det]
    mov [dm_tr_y], eax
    cmp eax, 0x00003000                 ; near clip
    jl .ds_nx

    ; screenX = 160 * (1 + transformX / transformY)
    mov eax, [dm_tr_x]
    test eax, eax
    jns .tx_abs
    neg eax
.tx_abs:
    mov ebx, [dm_tr_y]
    shl ebx, 2
    cmp eax, ebx
    jae .ds_nx
    mov eax, [dm_tr_x]
    mov edx, eax
    sar edx, 31
    shld edx, eax, 16
    shl eax, 16
    idiv dword [dm_tr_y]
    add eax, 0x00010000
    imul eax, 160
    shr eax, 16
    mov [dm_sc_x], eax

    ; sprSize = abs((DOOM_VIEW_H << 16) / transformY)
    mov eax, DOOM_VIEW_H << 16
    xor edx, edx
    div dword [dm_tr_y]
    cmp eax, 2
    jb .ds_nx
    cmp eax, 260
    jbe .sz_ok
    mov eax, 260
.sz_ok:
    mov [dm_sp_sz], eax

    ; drawStartX..drawEndX
    mov ebx, eax
    shr ebx, 1
    mov eax, [dm_sc_x]
    sub eax, ebx
    mov [dm_sx0], eax
    mov [dm_sx_raw], eax
    add eax, [dm_sp_sz]
    mov [dm_sx1], eax

    mov eax, DOOM_HALF_H
    add eax, [dm_bob_y]
    sub eax, ebx
    mov [dm_sy0], eax
    mov [dm_sy_raw], eax
    add eax, [dm_sp_sz]
    mov [dm_sy1], eax

    ; Clamp X
    cmp dword [dm_sx0], 0
    jge .cx0
    mov dword [dm_sx0], 0
.cx0:
    cmp dword [dm_sx1], DOOM_W
    jbe .cx1
    mov dword [dm_sx1], DOOM_W
.cx1:
    ; Clamp Y
    cmp dword [dm_sy0], 0
    jge .cy0
    mov dword [dm_sy0], 0
.cy0:
    cmp dword [dm_sy1], DOOM_VIEW_H
    jbe .cy1
    mov dword [dm_sy1], DOOM_VIEW_H
.cy1:

    ; Loop vertical stripes with Z-buffer clip
    mov esi, [dm_sx0]
.str_l:
    cmp esi, [dm_sx1]
    jge .ds_nx
    mov eax, [dm_tr_y]
    cmp eax, [DOOM_ZBUF + esi*4]
    jge .str_nx
    ; texX = ((stripe - sx_raw) * 32) / sp_sz
    mov eax, esi
    sub eax, [dm_sx_raw]
    shl eax, 5
    xor edx, edx
    div dword [dm_sp_sz]
    and eax, 31
    mov [dm_stx], eax

    mov edi, [dm_sy0]
.pix_l:
    cmp edi, [dm_sy1]
    jge .str_nx
    mov eax, edi
    sub eax, [dm_sy_raw]
    shl eax, 5
    xor edx, edx
    div dword [dm_sp_sz]
    and eax, 31
    shl eax, 5
    add eax, [dm_stx]
    mov ebx, [dm_sp_ptr]
    mov eax, [ebx + eax*4]
    cmp eax, 0xFF000000                 ; transparent
    je .pix_nx
    test byte [dm_sp_flg], 2            ; hurt flash
    jz .no_hf
    or eax, 0x00F08080
    jmp .plot_sp
.no_hf:
    test byte [dm_sp_flg], 1            ; fullbright
    jnz .plot_sp
    mov ecx, [dm_tr_y]
    shr ecx, 13
    mov edx, 255
    sub edx, ecx
    cmp edx, 64
    jge .sd_ok
    mov edx, 64
.sd_ok:
    mov ecx, edx
    call doom_shade_px
.plot_sp:
    push edi
    imul edi, DOOM_W
    add edi, esi
    mov [DOOM_FB + edi*4], eax
    pop edi
.pix_nx:
    inc edi
    jmp .pix_l
.str_nx:
    inc esi
    jmp .str_l
.ds_nx:
    pop ebp
    pop ecx
    inc ecx
    jmp .ds_l
.done:
    popad
    ret

doom_rlist_push:
    ; EAX=x, EBX=y, ECX=spr_id, EDX=flags, EBP=count
    push esi
    push edi
    imul edi, ebp, 16
    add edi, DOOM_RLIST
    mov [edi + RL_X], eax
    mov [edi + RL_Y], ebx
    mov [edi + RL_SPR], cx
    mov [edi + RL_FLAGS], dl
    ; distSq approx = |dx|^2 + |dy|^2 (shifted to avoid overflow)
    sub eax, [dm_px]
    sar eax, 8
    imul eax, eax
    sub ebx, [dm_py]
    sar ebx, 8
    imul ebx, ebx
    add eax, ebx
    mov [edi + RL_DIST], eax
    inc ebp
    pop edi
    pop esi
    ret

; ----------------------------------------------------------------------------
; Menus, Title Screen (with Animated Fire!), Intermission, Victory, Automap
; ----------------------------------------------------------------------------
doom_render_title:
    mov edi, DOOM_FB
    mov eax, 0x00140606
    mov ecx, DOOM_W * DOOM_H
    rep stosd
    ; Draw rising Doom fire at bottom (y=140..199)
    mov esi, DOOM_FIRE
    mov edi, DOOM_FB + (140 * DOOM_W * 4)
    mov ecx, 320 * 60
.fl:
    movzx eax, byte [esi]
    mov eax, [doom_fire_pal + eax*4]
    mov [edi], eax
    inc esi
    add edi, 4
    dec ecx
    jnz .fl

    ; Bold crimson logo banner
    mov eax, 36
    mov ebx, 18
    mov ecx, 248
    mov edx, 44
    mov esi, 0x00881414
    call doom_fb_rect
    mov eax, 40
    mov ebx, 22
    mov ecx, 240
    mov edx, 36
    mov esi, 0x00E04810
    call doom_fb_rect
    mov eax, 108
    mov ebx, 32
    mov esi, str_dm_banner
    mov edi, 0x00FFE840
    call doom_fb_str

    ; Menu items (y=80, 96, 112, 128)
    mov eax, 116
    mov ebx, 80
    mov esi, str_tm_0
    mov edi, 0x00C0C0C0
    cmp byte [dm_menu_sel], 0
    jne .tm1
    mov edi, 0x00FFE040
.tm1:
    call doom_fb_str
    mov ebx, 96
    mov esi, str_tm_1
    mov edi, 0x00C0C0C0
    cmp byte [dm_menu_sel], 1
    jne .tm2
    mov edi, 0x00FFE040
.tm2:
    call doom_fb_str
    mov ebx, 112
    mov esi, str_tm_2
    cmp byte [doom_sfx_on], 1
    je .tm2_s
    mov esi, str_tm_2off
.tm2_s:
    mov edi, 0x00C0C0C0
    cmp byte [dm_menu_sel], 2
    jne .tm3
    mov edi, 0x00FFE040
.tm3:
    call doom_fb_str
    mov ebx, 128
    mov esi, str_tm_3
    cmp byte [doom_bgm_on], 1
    je .tm3_s
    mov esi, str_tm_3off
.tm3_s:
    mov edi, 0x00C0C0C0
    cmp byte [dm_menu_sel], 3
    jne .tm4
    mov edi, 0x00FFE040
.tm4:
    call doom_fb_str
    popad
    ret

doom_render_skill:
    mov edi, DOOM_FB
    mov eax, 0x00180808
    mov ecx, DOOM_W * DOOM_H
    rep stosd
    mov eax, 92
    mov ebx, 32
    mov esi, str_sk_title
    mov edi, 0x00FFE040
    call doom_fb_str
    mov eax, 56
    mov ebx, 76
    mov esi, str_sk_0
    mov edi, 0x00C0C0C0
    cmp byte [dm_skill_sel], 0
    jne .s1
    mov edi, 0x00FFE040
.s1:
    call doom_fb_str
    mov ebx, 100
    mov esi, str_sk_1
    mov edi, 0x00C0C0C0
    cmp byte [dm_skill_sel], 1
    jne .s2
    mov edi, 0x00FFE040
.s2:
    call doom_fb_str
    mov ebx, 124
    mov esi, str_sk_2
    mov edi, 0x00C0C0C0
    cmp byte [dm_skill_sel], 2
    jne .s3
    mov edi, 0x00FFE040
.s3:
    call doom_fb_str
    popad
    ret

doom_render_help:
    mov edi, DOOM_FB
    mov eax, 0x0010141C
    mov ecx, DOOM_W * DOOM_H
    rep stosd
    mov eax, 96
    mov ebx, 20
    mov esi, str_hl_t
    mov edi, 0x00FFE040
    call doom_fb_str
    mov eax, 24
    mov ebx, 50
    mov esi, str_hl_1
    mov edi, 0x00E0E0E0
    call doom_fb_str
    mov ebx, 70
    mov esi, str_hl_2
    call doom_fb_str
    mov ebx, 90
    mov esi, str_hl_3
    call doom_fb_str
    mov ebx, 110
    mov esi, str_hl_4
    call doom_fb_str
    mov ebx, 130
    mov esi, str_hl_5
    call doom_fb_str
    mov ebx, 166
    mov esi, str_hl_back
    mov edi, 0x00FFE040
    call doom_fb_str
    popad
    ret

doom_render_inter:
    mov edi, DOOM_FB
    mov eax, 0x00141010
    mov ecx, DOOM_W * DOOM_H
    rep stosd
    movzx eax, byte [doom_level]
    mov esi, [doom_level_names + eax*4]
    mov eax, 76
    mov ebx, 24
    mov edi, 0x00FFE040
    call doom_fb_str
    mov eax, 108
    mov ebx, 46
    mov esi, str_in_fin
    mov edi, 0x00FFFFFF
    call doom_fb_str
    mov eax, 68
    mov ebx, 78
    mov esi, str_in_k
    mov edi, 0x00E06040
    call doom_fb_str
    mov eax, [dm_kills]
    mov edi, num_buf
    call fmt_dec
    mov eax, 164
    mov ebx, 78
    mov esi, num_buf
    mov edi, 0x00FFE040
    call doom_fb_str
    mov eax, 68
    mov ebx, 100
    mov esi, str_in_s
    mov edi, 0x0040E060
    call doom_fb_str
    mov eax, [dm_secrets_found]
    mov edi, num_buf
    call fmt_dec
    mov eax, 164
    mov ebx, 100
    mov esi, num_buf
    mov edi, 0x00FFE040
    call doom_fb_str
    mov eax, 68
    mov ebx, 122
    mov esi, str_in_i
    mov edi, 0x0060C0FF
    call doom_fb_str
    mov eax, [dm_items_got]
    mov edi, num_buf
    call fmt_dec
    mov eax, 164
    mov ebx, 122
    mov esi, num_buf
    mov edi, 0x00FFE040
    call doom_fb_str
    mov eax, 84
    mov ebx, 164
    mov esi, str_in_cont
    mov edi, 0x00FFFFFF
    call doom_fb_str
    popad
    ret

doom_render_win:
    mov edi, DOOM_FB
    mov eax, 0x00102010
    mov ecx, DOOM_W * DOOM_H
    rep stosd
    mov eax, 52
    mov ebx, 40
    mov esi, str_win_t
    mov edi, 0x00FFE040
    call doom_fb_str
    mov eax, 80
    mov ebx, 88
    mov esi, str_win_k
    mov edi, 0x00FFFFFF
    call doom_fb_str
    mov eax, [dm_ep_kills]
    mov edi, num_buf
    call fmt_dec
    mov eax, 180
    mov ebx, 88
    mov esi, num_buf
    mov edi, 0x00FFE040
    call doom_fb_str
    mov eax, 80
    mov ebx, 112
    mov esi, str_win_s
    mov edi, 0x00FFFFFF
    call doom_fb_str
    mov eax, [dm_ep_secrets]
    mov edi, num_buf
    call fmt_dec
    mov eax, 180
    mov ebx, 112
    mov esi, num_buf
    mov edi, 0x00FFE040
    call doom_fb_str
    mov eax, 76
    mov ebx, 158
    mov esi, str_win_menu
    mov edi, 0x0040E060
    call doom_fb_str
    popad
    ret

doom_draw_pause_ov:
    pushad
    mov eax, 80
    mov ebx, 32
    mov ecx, 160
    mov edx, 120
    mov esi, 0x00202028
    call doom_fb_rect
    mov eax, 136
    mov ebx, 36
    mov esi, str_pm_t
    mov edi, 0x00FFE040
    call doom_fb_str
    mov ecx, 0
.pl:
    cmp ecx, 6
    jae .done
    mov esi, [doom_pm_strs + ecx*4]
    mov edi, 0x00C0C0C0
    movzx eax, byte [dm_pause_sel]
    cmp eax, ecx
    jne .pc
    mov edi, 0x00FFE040
.pc:
    mov eax, 96
    mov ebx, ecx
    shl ebx, 4
    add ebx, 56
    call doom_fb_str
    inc ecx
    jmp .pl
.done:
    popad
    ret

doom_draw_dead_ov:
    pushad
    mov edi, DOOM_FB
    mov ecx, DOOM_W * DOOM_VIEW_H
.dl:
    or dword [edi], 0x00700000
    add edi, 4
    dec ecx
    jnz .dl
    mov eax, 128
    mov ebx, 68
    mov esi, str_dead_t
    mov edi, 0x00FFFFFF
    call doom_fb_str
    mov eax, 56
    mov ebx, 96
    mov esi, str_dead_r
    mov edi, 0x00FFE040
    call doom_fb_str
    popad
    ret

; Upgraded Fog-of-War Automap (Tab)
doom_render_automap:
    mov edi, DOOM_FB
    mov eax, 0x00080C08
    mov ecx, DOOM_W * DOOM_VIEW_H
    rep stosd
    xor ebx, ebx
.ay:
    cmp ebx, DOOM_MAP_H
    jae .a_pl
    xor eax, eax
.ax:
    cmp eax, DOOM_MAP_W
    jae .ay_n
    mov ecx, ebx
    imul ecx, DOOM_MAP_W
    add ecx, eax
    cmp byte [DOOM_VIS + ecx], 0
    je .ax_n
    mov dl, [DOOM_MAP + ecx]
    test dl, dl
    jz .ax_n
    mov esi, 0x0028C048                 ; normal wall
    cmp dl, 6
    je .am_yd
    cmp dl, 9
    je .am_bd
    cmp dl, 11
    je .am_rd
    cmp dl, 12
    je .am_yd
    cmp dl, 8
    je .am_nk
    cmp dl, 7
    je .am_ex
    cmp dl, 14
    je .am_ex
    jmp .am_dr
.am_yd:
    mov esi, 0x00FFE020
    jmp .am_dr
.am_bd:
    mov esi, 0x002090FF
    jmp .am_dr
.am_rd:
    mov esi, 0x00FF2828
    jmp .am_dr
.am_nk:
    mov esi, 0x0020A820
    jmp .am_dr
.am_ex:
    mov esi, 0x00FFFFFF
.am_dr:
    push eax
    push ebx
    imul eax, 6
    add eax, 88
    imul ebx, 6
    add ebx, 18
    mov ecx, 5
    mov edx, 5
    call doom_fb_rect
    pop ebx
    pop eax
.ax_n:
    inc eax
    jmp .ax
.ay_n:
    inc ebx
    jmp .ay
.a_pl:
    mov eax, [dm_px]
    shr eax, 16
    imul eax, 6
    add eax, 88
    mov ebx, [dm_py]
    shr ebx, 16
    imul ebx, 6
    add ebx, 18
    mov ecx, 4
    mov edx, 4
    mov esi, 0x00FFFFFF
    call doom_fb_rect
    ; Header
    movzx eax, byte [doom_level]
    mov esi, [doom_level_names + eax*4]
    mov eax, 12
    mov ebx, 2
    mov edi, 0x00FFE040
    call doom_fb_str
    call doom_draw_statusbar
    popad
    ret

; ----------------------------------------------------------------------------
; Weapon Viewmodel, Crosshair, HUD Message, Animated Status Bar
; ----------------------------------------------------------------------------
doom_draw_weapon:
    pushad
    mov eax, [dm_bob]
    and eax, 7
    mov ebx, 118
    add ebx, eax
    mov eax, 146
    cmp dword [dm_muzzle], 0
    je .gun
    push eax
    push ebx
    add eax, 2
    sub ebx, 20
    mov ecx, 24
    mov edx, 20
    mov esi, 0x00FF8010
    call doom_fb_rect
    add eax, 5
    add ebx, 4
    mov ecx, 14
    mov edx, 12
    mov esi, 0x00FFE840
    call doom_fb_rect
    pop ebx
    pop eax
.gun:
    mov ecx, [dm_weapon]
    cmp ecx, 1
    je .w1
    cmp ecx, 3
    je .w3
    cmp ecx, 4
    je .w4
    cmp ecx, 5
    je .w5
    cmp ecx, 6
    je .w6
    ; Pistol (2): layered slide + barrel + grip + highlight
    mov eax, 146
    mov ecx, 28
    mov edx, 52
    mov esi, 0x00303438
    call doom_fb_rect
    mov eax, 150
    mov ecx, 20
    mov edx, 48
    mov esi, 0x00606870
    call doom_fb_rect
    mov eax, 154
    mov ecx, 12
    mov edx, 20
    mov esi, 0x009098A0
    call doom_fb_rect
    mov eax, 158
    add ebx, 2
    mov ecx, 4
    mov edx, 6
    mov esi, 0x00FFE040                 ; front sight dot
    call doom_fb_rect
    jmp .done
.w1:
    ; Fist / Chainsaw
    mov eax, 134
    mov ecx, 52
    mov edx, 44
    mov esi, 0x00C89870
    cmp byte [dm_has_chainsaw], 1
    jne .w1d
    mov esi, 0x00C83020
    call doom_fb_rect
    mov eax, 150
    sub ebx, 14
    mov ecx, 20
    mov edx, 22
    mov esi, 0x00D0D4D8
.w1d:
    call doom_fb_rect
    jmp .done
.w3:
    ; Shotgun: steel double barrel + wood pump
    mov eax, 142
    mov ecx, 36
    mov edx, 54
    mov esi, 0x00404850
    call doom_fb_rect
    mov eax, 146
    mov ecx, 12
    mov edx, 46
    mov esi, 0x00788088
    call doom_fb_rect
    mov eax, 162
    call doom_fb_rect
    mov eax, 146
    add ebx, 28
    mov ecx, 28
    mov edx, 16
    mov esi, 0x00884820
    call doom_fb_rect
    jmp .done
.w4:
    ; Chaingun: wide twin spinning barrels
    mov eax, 132
    mov ecx, 56
    mov edx, 52
    mov esi, 0x00383C40
    call doom_fb_rect
    mov eax, 138
    mov ecx, 10
    mov edx, 48
    mov esi, 0x00808890
    call doom_fb_rect
    mov eax, 155
    call doom_fb_rect
    mov eax, 172
    call doom_fb_rect
    jmp .done
.w5:
    ; Rocket Launcher: olive tube + hazard band
    mov eax, 136
    mov ecx, 48
    mov edx, 54
    mov esi, 0x00485440
    call doom_fb_rect
    mov eax, 140
    mov ecx, 40
    mov edx, 10
    mov esi, 0x00D0A030
    call doom_fb_rect
    jmp .done
.w6:
    ; Plasma Rifle: cyan energy coils
    mov eax, 136
    mov ecx, 48
    mov edx, 52
    mov esi, 0x00246088
    call doom_fb_rect
    mov eax, 146
    add ebx, 6
    mov ecx, 28
    mov edx, 14
    mov esi, 0x0040FFFF
    call doom_fb_rect
.done:
    popad
    ret

doom_draw_crosshair:
    pushad
    mov eax, 156
    mov ebx, 82
    mov ecx, 9
    mov edx, 4
    mov esi, 0x00101010
    call doom_fb_rect
    mov eax, 158
    mov ebx, 80
    mov ecx, 4
    mov edx, 9
    call doom_fb_rect
    mov eax, 157
    mov ebx, 83
    mov ecx, 7
    mov edx, 2
    mov esi, 0x00FFE840
    call doom_fb_rect
    mov eax, 159
    mov ebx, 81
    mov ecx, 2
    mov edx, 7
    call doom_fb_rect
    popad
    ret

doom_draw_hud_msg:
    pushad
    cmp dword [dm_msg_timer], 0
    je .done
    mov esi, [dm_msg_ptr]
    test esi, esi
    jz .done
    mov eax, 8
    mov ebx, 4
    mov edi, 0x00FFE040
    call doom_fb_str
.done:
    popad
    ret

doom_draw_statusbar:
    pushad
    mov eax, 0
    mov ebx, DOOM_VIEW_H
    mov ecx, DOOM_W
    mov edx, 32
    mov esi, 0x00505458
    call doom_fb_rect
    mov eax, 0
    mov ebx, DOOM_VIEW_H
    mov ecx, DOOM_W
    mov edx, 2
    mov esi, 0x00909498
    call doom_fb_rect

    ; Current weapon ammo
    mov eax, [dm_bullets]
    cmp dword [dm_weapon], 3
    jne .am5
    mov eax, [dm_shells]
    jmp .am_go
.am5:
    cmp dword [dm_weapon], 5
    jne .am6
    mov eax, [dm_rockets]
    jmp .am_go
.am6:
    cmp dword [dm_weapon], 6
    jne .am_go
    mov eax, [dm_cells]
.am_go:
    mov edi, num_buf
    call fmt_dec
    mov eax, 8
    mov ebx, 172
    mov esi, str_dm_ammo
    mov edi, 0x00D0D4D8
    call doom_fb_str
    mov eax, 8
    mov ebx, 184
    mov esi, num_buf
    mov edi, 0x00FF4020
    call doom_fb_str

    ; HEALTH
    mov eax, 62
    mov ebx, 172
    mov esi, str_dm_hlth
    mov edi, 0x00D0D4D8
    call doom_fb_str
    mov eax, [dm_hp]
    mov edi, num_buf
    call fmt_dec
    mov eax, 62
    mov ebx, 184
    mov esi, num_buf
    mov edi, 0x00FF4020
    call doom_fb_str

    ; ARMS 1..6 indicator
    mov eax, 118
    mov ebx, 172
    mov esi, str_dm_arms
    mov edi, 0x00D0D4D8
    call doom_fb_str
    xor ecx, ecx
.ar_l:
    cmp ecx, 6
    jae .face
    push ecx
    mov eax, ecx
    imul eax, 6
    add eax, 112
    mov ebx, 188
    mov edx, 1
    shl edx, cl
    mov esi, 0x00404448
    test [dm_owned], dl
    jz .ar_d
    mov esi, 0x00E0C040
.ar_d:
    push eax
    mov ecx, 5
    mov edx, 7
    call doom_fb_rect
    pop eax
    pop ecx
    inc ecx
    jmp .ar_l

    ; Animated Doomguy Face (x=152..176, y=172..196)
.face:
    mov eax, 152
    mov ebx, 172
    mov ecx, 24
    mov edx, 24
    mov esi, 0x00D8A078
    cmp dword [dm_hp], 25
    ja .f_ok
    mov esi, 0x00C07060                 ; bloody low HP
.f_ok:
    call doom_fb_rect
    ; Eyes (gold if God Mode!)
    mov esi, 0x00202020
    cmp byte [dm_god], 1
    jne .fe_go
    mov esi, 0x00FFE820
.fe_go:
    mov eax, 156
    mov ebx, 179
    mov ecx, 4
    mov edx, 3
    call doom_fb_rect
    mov eax, 168
    call doom_fb_rect
    ; Mouth (grin/grimace/flat)
    mov eax, 159
    mov ebx, 188
    mov ecx, 10
    mov edx, 3
    mov esi, 0x00402018
    cmp byte [dm_face_state], 1
    jne .fm2
    mov esi, 0x00FFFFFF                 ; grin on pickup
.fm2:
    call doom_fb_rect

    ; ARMOR
    mov eax, 186
    mov ebx, 172
    mov esi, str_dm_armr
    mov edi, 0x00D0D4D8
    call doom_fb_str
    mov eax, [dm_armor]
    mov edi, num_buf
    call fmt_dec
    mov eax, 186
    mov ebx, 184
    mov esi, num_buf
    mov edi, 0x0040E060
    cmp byte [dm_armor_type], 2
    jne .ar_c
    mov edi, 0x0040C0FF
.ar_c:
    call doom_fb_str

    ; Keys (mini Blue/Red/Yellow icons)
    test byte [dm_keys], 1
    jz .k2
    mov eax, 236
    mov ebx, 174
    mov ecx, 8
    mov edx, 6
    mov esi, 0x002080FF
    call doom_fb_rect
.k2:
    test byte [dm_keys], 2
    jz .k3
    mov eax, 236
    mov ebx, 182
    mov ecx, 8
    mov edx, 6
    mov esi, 0x00FF2828
    call doom_fb_rect
.k3:
    test byte [dm_keys], 4
    jz .lv_s
    mov eax, 236
    mov ebx, 190
    mov ecx, 8
    mov edx, 6
    mov esi, 0x00FFE020
    call doom_fb_rect

    ; Level / Kills
.lv_s:
    movzx eax, byte [doom_level]
    mov esi, [doom_level_short + eax*4]
    mov eax, 256
    mov ebx, 172
    mov edi, 0x00FFE040
    call doom_fb_str
    mov eax, [dm_kills]
    mov edi, num_buf
    call fmt_dec
    mov eax, 256
    mov ebx, 184
    mov esi, num_buf
    mov edi, 0x00FFE040
    call doom_fb_str
    popad
    ret

doom_apply_flashes:
    pushad
    cmp dword [dm_flash_red], 0
    je .fg
    mov edi, DOOM_FB
    mov ecx, DOOM_W * DOOM_VIEW_H
.rl:
    or dword [edi], 0x00500000
    add edi, 4
    dec ecx
    jnz .rl
.fg:
    cmp dword [dm_flash_gold], 0
    je .fgr
    mov edi, DOOM_FB
    mov ecx, DOOM_W * DOOM_VIEW_H
.gl:
    or dword [edi], 0x00302800
    add edi, 4
    dec ecx
    jnz .gl
.fgr:
    cmp dword [dm_flash_green], 0
    je .done
    mov edi, DOOM_FB
    mov ecx, DOOM_W * DOOM_VIEW_H
.grl:
    or dword [edi], 0x00004000
    add edi, 4
    dec ecx
    jnz .grl
.done:
    popad
    ret

doom_fb_rect:
    pushad
    xor ebp, ebp
.ry:
    cmp ebp, edx
    jae .done
    push eax
    push ecx
    push ebx
    add ebx, ebp
    cmp ebx, DOOM_H
    jae .r_skip
    imul ebx, DOOM_W
    add ebx, eax
    shl ebx, 2
    add ebx, DOOM_FB
.rx:
    mov [ebx], esi
    add ebx, 4
    dec ecx
    jnz .rx
.r_skip:
    pop ebx
    pop ecx
    pop eax
    inc ebp
    jmp .ry
.done:
    popad
    ret

doom_fb_str:
    pushad
.ch:
    push eax
    lodsb
    test al, al
    jz .done_pop
    push esi
    movzx esi, al
    shl esi, 4
    add esi, [font_addr]
    pop edx
    pop eax
    push edx
    xor ecx, ecx
.gy:
    cmp ecx, 16
    jae .g_nx
    mov dl, [esi + ecx]
    push eax
    push ebx
    add ebx, ecx
    cmp ebx, DOOM_H
    jae .gy_sk
    imul ebx, DOOM_W
    add ebx, eax
    shl ebx, 2
    add ebx, DOOM_FB
    push ecx
    mov ecx, 8
.gx:
    test dl, 0x80
    jz .gp_sk
    mov [ebx], edi
.gp_sk:
    shl dl, 1
    add ebx, 4
    dec ecx
    jnz .gx
    pop ecx
.gy_sk:
    pop ebx
    pop eax
    inc ecx
    jmp .gy
.g_nx:
    pop esi
    add eax, 8
    jmp .ch
.done_pop:
    pop eax
    popad
    ret

; ----------------------------------------------------------------------------
; draw_client_doom: tail-jumped from gui.asm (already pushad'd) -> popad; ret!
; ----------------------------------------------------------------------------
draw_client_doom:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx
    mov dword [gfx_bs_sw], DOOM_W
    mov dword [gfx_bs_sh], DOOM_H
    mov esi, DOOM_FB
    call gfx_blit_argb_scaled
    popad
    ret

; ----------------------------------------------------------------------------
; Doom Fire 32-entry Palette (black -> crimson -> orange -> yellow -> white)
; ----------------------------------------------------------------------------
doom_fire_pal:
    dd 0x00140606,0x00240808,0x00340C08,0x00481008,0x005C1408,0x00701808,0x00842008,0x00982808
    dd 0x00AC3008,0x00C03C0C,0x00D0480C,0x00E05410,0x00EC6414,0x00F47418,0x00F8841C,0x00FC9420
    dd 0x00FCA428,0x00FCB430,0x00FCC438,0x00FCD444,0x00FCE050,0x00FCE860,0x00FCF070,0x00FCF484
    dd 0x00FCF898,0x00FCFCA8,0x00FCFCBC,0x00FCFCCE,0x00FCFCDE,0x00FCFCED,0x00FFFFFF,0x00FFFFFF

; ----------------------------------------------------------------------------
; PC Speaker SFX & Looping E1M1 "At Doom's Gate" Riff Sequencer
; ----------------------------------------------------------------------------
doom_mel_riff:   dw 82, 3, 1, 1, 82, 3, 165, 3, 82, 3, 147, 3, 0, 0
doom_mel_pistol: dw 180, 2, 90, 2, 0, 0
doom_mel_shot:   dw 130, 3, 55, 4, 0, 0
doom_mel_saw:    dw 110, 2, 125, 2, 0, 0
doom_mel_rocket: dw 90, 4, 45, 5, 0, 0
doom_mel_plasma: dw 880, 2, 440, 2, 0, 0
doom_mel_boom:   dw 80, 4, 55, 5, 40, 6, 0, 0
doom_mel_door:   dw 120, 5, 155, 4, 0, 0
doom_mel_die:    dw 220, 3, 110, 5, 0, 0
doom_mel_pick:   dw 523, 2, 784, 3, 0, 0
doom_mel_exit:   dw 330, 4, 440, 4, 659, 6, 0, 0
doom_bgm_seq:
    dw 82,4, 82,4, 165,4, 82,4, 82,4, 147,4, 82,4, 82,4
    dw 131,4, 82,4, 82,4, 117,4, 82,4, 82,4, 123,4, 131,4
    dw 0,0

; ----------------------------------------------------------------------------
; State & Strings
; ----------------------------------------------------------------------------
doom_state:         db 0
doom_level:         db 0
doom_skill:         db 1
doom_sfx_on:        db 1
doom_bgm_on:        db 0
doom_mlook:         db 0
doom_automap:       db 0
dm_menu_sel:        db 0
dm_pause_sel:       db 0
dm_skill_sel:       db 1
dm_god:             db 0
dm_full_reset:      db 1
dm_keys:            db 0
dm_owned:           db 0x03
dm_has_chainsaw:    db 0
dm_armor_type:      db 0
dm_face_state:      db 0
dm_hit_tile:        db 1
dm_side:            db 0
dm_door_off:        db 0
dm_sp_flg:          db 0
dm_cheat:           times 5 db 0

doom_last_tick:     dd 0
dm_bgm_idx:         dd 0
dm_rng:             dd 0x13579BDF
dm_px:              dd 0
dm_py:              dd 0
dm_ang:             dd 0
dm_prev_mx:         dd 512
dm_hp:              dd 100
dm_armor:           dd 0
dm_bullets:         dd 50
dm_shells:          dd 0
dm_rockets:         dd 0
dm_cells:           dd 0
dm_weapon:          dd 2
dm_kills:           dd 0
dm_total_enemies:   dd 0
dm_items_got:       dd 0
dm_total_items:     dd 0
dm_secrets_found:   dd 0
dm_total_secrets:   dd 0
dm_level_ticks:     dd 0
dm_ep_kills:        dd 0
dm_ep_secrets:      dd 0
dm_ep_ticks:        dd 0
dm_flash_red:       dd 0
dm_flash_gold:      dd 0
dm_flash_green:     dd 0
dm_fire_cd:         dd 0
dm_muzzle:          dd 0
dm_bob:             dd 0
dm_bob_y:           dd 0
dm_shake:           dd 0
dm_nuke_cd:         dd 0
dm_face_timer:      dd 0
dm_msg_ptr:         dd 0
dm_msg_timer:       dd 0
dm_fdx:             dd 0
dm_fdy:             dd 0
dm_dirX:            dd 0
dm_dirY:            dd 0
dm_planeX:          dd 0
dm_planeY:          dd 0
dm_camX:            dd 0
dm_rDirX:           dd 0
dm_rDirY:           dd 0
dm_dDistX:          dd 0
dm_dDistY:          dd 0
dm_sDistX:          dd 0
dm_sDistY:          dd 0
dm_mapX:            dd 0
dm_mapY:            dd 0
dm_stepX:           dd 0
dm_stepY:           dd 0
dm_perp:            dd 0
dm_line_h:          dd 0
dm_draw_s:          dd 0
dm_draw_e:          dd 0
dm_tex_ptr:         dd 0
dm_tex_x:           dd 0
dm_shade:           dd 0
dm_det:             dd 0
dm_sp_x:            dd 0
dm_sp_y:            dd 0
dm_sp_ptr:          dd 0
dm_tr_x:            dd 0
dm_tr_y:            dd 0
dm_sc_x:            dd 0
dm_sp_sz:           dd 0
dm_sx0:             dd 0
dm_sx1:             dd 0
dm_sx_raw:          dd 0
dm_sy0:             dd 0
dm_sy1:             dd 0
dm_sy_raw:          dd 0
dm_stx:             dd 0
dm_hs_dmg:          dd 0
dm_hs_rng:          dd 0
dm_hs_ang:          dd 0
dm_hs_dx:           dd 0
dm_hs_dy:           dd 0
dm_tmp:             dd 0
dm_two_over_1024:   dd 0.001953125
dm_65536:           dd 65536.0

str_dm_banner:      db "HACKDOOM v2.0", 0
str_tm_0:           db "NEW GAME", 0
str_tm_1:           db "CONTROLS", 0
str_tm_2:           db "SFX: ON", 0
str_tm_2off:        db "SFX: OFF", 0
str_tm_3:           db "MUSIC: ON", 0
str_tm_3off:        db "MUSIC: OFF", 0
str_sk_title:       db "SELECT SKILL", 0
str_sk_0:           db "I'M TOO YOUNG TO DIE", 0
str_sk_1:           db "HURT ME PLENTY", 0
str_sk_2:           db "ULTRA-VIOLENCE", 0
str_hl_t:           db "CONTROLS", 0
str_hl_1:           db "WASD / Arrows : Move & Strafe", 0
str_hl_2:           db "Q/C or L/R    : Turn (L=MLook)", 0
str_hl_3:           db "Space/Ctrl/Clk: Fire Weapon", 0
str_hl_4:           db "E/F: Use  1-6/Wheel: Weapons", 0
str_hl_5:           db "Tab: Map  M:SFX B:BGM Esc:Menu", 0
str_hl_back:        db "PRESS ENTER TO RETURN", 0
str_pm_t:           db "PAUSED", 0
doom_pm_strs:       dd str_pm_0, str_pm_1, str_pm_2, str_pm_3, str_pm_4, str_pm_5
str_pm_0:           db "RESUME", 0
str_pm_1:           db "RESTART LEVEL", 0
str_pm_2:           db "TOGGLE SFX", 0
str_pm_3:           db "TOGGLE MUSIC", 0
str_pm_4:           db "TOGGLE MLOOK", 0
str_pm_5:           db "MAIN MENU", 0
str_in_fin:         db "FINISHED!", 0
str_in_k:           db "KILLS:", 0
str_in_s:           db "SECRETS:", 0
str_in_i:           db "ITEMS:", 0
str_in_cont:        db "ENTER: NEXT LEVEL", 0
str_win_t:          db "KNEE-DEEP IN THE HACK!", 0
str_win_k:          db "TOTAL KILLS:", 0
str_win_s:          db "TOTAL SECRETS:", 0
str_win_menu:       db "ENTER: MAIN MENU", 0
str_dead_t:         db "YOU DIED", 0
str_dead_r:         db "PRESS R / ENTER TO RESTART", 0
str_dm_ammo:        db "AMMO", 0
str_dm_hlth:        db "HLTH", 0
str_dm_arms:        db "ARMS", 0
str_dm_armr:        db "ARMR", 0
str_msg_secret:     db "A SECRET IS REVEALED!", 0
str_msg_bkey:       db "BLUE KEYCARD REQUIRED!", 0
str_msg_rkey:       db "RED KEYCARD REQUIRED!", 0
str_msg_ykey:       db "YELLOW KEYCARD REQUIRED!", 0
str_msg_gotbk:      db "PICKED UP BLUE KEYCARD!", 0
str_msg_gotrk:      db "PICKED UP RED KEYCARD!", 0
str_msg_gotyk:      db "PICKED UP YELLOW KEYCARD!", 0
str_msg_stim:       db "PICKED UP A STIMPACK!", 0
str_msg_med:        db "PICKED UP A MEDIKIT!", 0
str_msg_arm:        db "PICKED UP ARMOR!", 0
str_msg_soul:       db "SUPERCHARGE!", 0
str_msg_ammo:       db "PICKED UP AMMO!", 0
str_msg_saw:        db "A CHAINSAW! FIND SOME MEAT!", 0
str_msg_shot:       db "YOU GOT THE SHOTGUN!", 0
str_msg_chain:      db "YOU GOT THE CHAINGUN!", 0
str_msg_rl:         db "YOU GOT THE ROCKET LAUNCHER!", 0
str_msg_plas:       db "YOU GOT THE PLASMA RIFLE!", 0
str_msg_nuke:       db "TOXIC WASTE! MOVE!", 0
str_msg_god:        db "DEGREELESSNESS MODE!", 0
str_msg_kfa:        db "VERY HAPPY AMMO ADDED!", 0
