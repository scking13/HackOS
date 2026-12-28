; ============================================================================
; HackOS Kernel - Fast Dirty-Rect Software Backbuffer Graphics Engine (v0.2)
; ============================================================================
; BACKBUF_ADDR (0x00200000) is kept strictly CURSOR-FREE so moving the pen
; or TrackPoint only restores/draws a 16x24 (~1.5 KB) patch to fb_addr!
; Supports 32bpp, 24bpp, and 16bpp (RGB565) with arbitrary VBE pitch.
; ============================================================================

gfx_init:
    mov eax, [BOOTINFO_ADDR + BI_FB_ADDR]
    mov [fb_addr], eax
    mov eax, [BOOTINFO_ADDR + BI_FB_WIDTH]
    mov [screen_w], eax
    mov eax, [BOOTINFO_ADDR + BI_FB_HEIGHT]
    mov [screen_h], eax
    mov eax, [BOOTINFO_ADDR + BI_FB_PITCH]
    mov [fb_pitch], eax
    mov eax, [BOOTINFO_ADDR + BI_FB_BPP]
    mov [fb_bpp], eax
    mov eax, [BOOTINFO_ADDR + BI_VBE_MODE]
    mov [vbe_mode], eax
    mov eax, [BOOTINFO_ADDR + BI_FONT_ADDR]
    mov [font_addr], eax

    mov eax, [screen_w]
    shl eax, 2
    mov [bb_pitch], eax
    call gfx_reset_clip
    mov dword [gfx_clip_sp], 0
    ret

; ----------------------------------------------------------------------------
; gfx_fill_rect: EAX=x, EBX=y, ECX=w, EDX=h, ESI=color (0x00RRGGBB)
; ----------------------------------------------------------------------------
gfx_fill_rect:
    pushad
    add ecx, eax
    add edx, ebx
    cmp eax, [gfx_clip_x1]
    jge .cy1
    mov eax, [gfx_clip_x1]
.cy1:
    cmp ebx, [gfx_clip_y1]
    jge .cx2
    mov ebx, [gfx_clip_y1]
.cx2:
    cmp ecx, [gfx_clip_x2]
    jle .cy2
    mov ecx, [gfx_clip_x2]
.cy2:
    cmp edx, [gfx_clip_y2]
    jle .ok
    mov edx, [gfx_clip_y2]
.ok:
    sub ecx, eax
    jle .done
    sub edx, ebx
    jle .done

    mov edi, ebx
    imul edi, [bb_pitch]
    lea edi, [edi + eax*4 + BACKBUF_ADDR]

    mov eax, esi
    mov ebx, ecx
    mov esi, [bb_pitch]
.row:
    push edi
    mov ecx, ebx
    rep stosd
    pop edi
    add edi, esi
    dec edx
    jnz .row
.done:
    popad
    ret

gfx_hline:
    push edx
    mov edx, 1
    call gfx_fill_rect
    pop edx
    ret

gfx_vline:
    push ecx
    mov ecx, 1
    call gfx_fill_rect
    pop ecx
    ret

gfx_rect_outline:
    pushad
    call gfx_hline
    call gfx_vline
    push ebx
    add ebx, edx
    dec ebx
    call gfx_hline
    pop ebx
    add eax, ecx
    dec eax
    call gfx_vline
    popad
    ret

; EDI=0 (raised 2px) or EDI=1 (sunken 2px) -> authentic Win95 4-color bevel
gfx_bevel_rect:
    jmp gfx_bevel_95

; ----------------------------------------------------------------------------
; gfx_bevel_95: EAX=x, EBX=y, ECX=w, EDX=h, EDI=mode
;   EDI=0: Raised 2px Win95 bevel
;   EDI=1: Sunken 2px Win95 bevel
;   EDI=2: Thin 1px sunken (status panes, system tray)
;   EDI=3: Thin 1px raised (Quick Launch hover, subtle dividers)
; ----------------------------------------------------------------------------
gfx_bevel_95:
    pushad
    cmp ecx, 2
    jl .b95_done
    cmp edx, 2
    jl .b95_done

    ; Modern Neo-Cyber theme (3): flat 1px hairline borders instead of 2px 4-color ridges
    cmp byte [theme_id], 3
    jne .b95_retro
    mov esi, [thm_bevel_hi]
    cmp edi, 1
    je .b95_ms
    cmp edi, 2
    jne .b95_mo
.b95_ms:
    mov esi, [thm_grid_line]
.b95_mo:
    call gfx_rect_outline
    jmp .b95_done

.b95_retro:
    cmp edi, 2
    je .b95_thin_sunken
    cmp edi, 3
    je .b95_thin_raised
    cmp edi, 1
    je .b95_sunken

    ; EDI=0: Raised 2px
    ; Outer top/left: thm_bevel_hi, Outer bottom/right: thm_bevel_dk
    mov esi, [thm_bevel_hi]
    call gfx_hline
    call gfx_vline
    mov esi, [thm_bevel_dk]
    push ebx
    add ebx, edx
    dec ebx
    call gfx_hline
    pop ebx
    push eax
    add eax, ecx
    dec eax
    call gfx_vline
    pop eax

    cmp ecx, 4
    jl .b95_done
    cmp edx, 4
    jl .b95_done

    ; Inner (x+1,y+1,w-2,h-2): top/left thm_bevel_mid_hi, bot/right thm_bevel_lo
    inc eax
    inc ebx
    sub ecx, 2
    sub edx, 2
    mov esi, [thm_bevel_mid_hi]
    call gfx_hline
    call gfx_vline
    mov esi, [thm_bevel_lo]
    push ebx
    add ebx, edx
    dec ebx
    call gfx_hline
    pop ebx
    add eax, ecx
    dec eax
    call gfx_vline
    jmp .b95_done

.b95_sunken:
    ; EDI=1: Sunken 2px
    ; Outer top/left: thm_bevel_lo, Outer bottom/right: thm_bevel_hi
    mov esi, [thm_bevel_lo]
    call gfx_hline
    call gfx_vline
    mov esi, [thm_bevel_hi]
    push ebx
    add ebx, edx
    dec ebx
    call gfx_hline
    pop ebx
    push eax
    add eax, ecx
    dec eax
    call gfx_vline
    pop eax

    cmp ecx, 4
    jl .b95_done
    cmp edx, 4
    jl .b95_done

    ; Inner top/left: thm_bevel_dk, Inner bottom/right: thm_bevel_mid_hi
    inc eax
    inc ebx
    sub ecx, 2
    sub edx, 2
    mov esi, [thm_bevel_dk]
    call gfx_hline
    call gfx_vline
    mov esi, [thm_bevel_mid_hi]
    push ebx
    add ebx, edx
    dec ebx
    call gfx_hline
    pop ebx
    add eax, ecx
    dec eax
    call gfx_vline
    jmp .b95_done

.b95_thin_sunken:
    mov esi, [thm_bevel_lo]
    mov ebp, [thm_bevel_hi]
    jmp .b95_thin_draw

.b95_thin_raised:
    mov esi, [thm_bevel_hi]
    mov ebp, [thm_bevel_lo]

.b95_thin_draw:
    call gfx_hline
    call gfx_vline
    mov esi, ebp
    push ebx
    add ebx, edx
    dec ebx
    call gfx_hline
    pop ebx
    add eax, ecx
    dec eax
    call gfx_vline

.b95_done:
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_hgradient_rect: horizontal RGB gradient in BACKBUF_ADDR
; Input: EAX=x, EBX=y, ECX=w, EDX=h, ESI=col_left, EDI=col_right
; ----------------------------------------------------------------------------
gfx_hgradient_rect:
    pushad
    cmp ecx, 0
    jle .hg_done
    cmp edx, 0
    jle .hg_done
    cmp ecx, 1
    jne .hg_calc
    ; w == 1: solid fill with col_left
    call gfx_fill_rect
    jmp .hg_done

.hg_calc:
    ; Save original rect and colors
    mov [gr_x], eax
    mov [gr_y], ebx
    mov [gr_w], ecx
    mov [gr_h], edx
    mov [gr_c1], esi
    mov [gr_c2], edi

    ; Compute clipped bounds
    mov ebp, eax
    add ebp, ecx                        ; x2
    mov [gr_x2], ebp
    mov ebp, ebx
    add ebp, edx                        ; y2
    mov [gr_y2], ebp

    mov eax, [gfx_clip_x1]
    cmp [gr_x], eax
    jge .hg_cx1_ok
    mov [gr_cx1], eax
    jmp .hg_cy1
.hg_cx1_ok:
    mov eax, [gr_x]
    mov [gr_cx1], eax
.hg_cy1:
    mov eax, [gfx_clip_y1]
    cmp [gr_y], eax
    jge .hg_cy1_ok
    mov [gr_cy1], eax
    jmp .hg_cx2
.hg_cy1_ok:
    mov eax, [gr_y]
    mov [gr_cy1], eax
.hg_cx2:
    mov eax, [gfx_clip_x2]
    cmp [gr_x2], eax
    jle .hg_cx2_ok
    mov [gr_cx2], eax
    jmp .hg_cy2
.hg_cx2_ok:
    mov eax, [gr_x2]
    mov [gr_cx2], eax
.hg_cy2:
    mov eax, [gfx_clip_y2]
    cmp [gr_y2], eax
    jle .hg_cy2_ok
    mov [gr_cy2], eax
    jmp .hg_chk
.hg_cy2_ok:
    mov eax, [gr_y2]
    mov [gr_cy2], eax
.hg_chk:
    mov ecx, [gr_cx2]
    sub ecx, [gr_cx1]
    jle .hg_done
    mov edx, [gr_cy2]
    sub edx, [gr_cy1]
    jle .hg_done
    mov [gr_cw], ecx
    mov [gr_ch], edx

    ; 16.16 fixed-point steps across original width - 1
    mov ebx, [gr_w]
    dec ebx                             ; denom > 0

    ; Red
    mov eax, [gr_c1]
    shr eax, 16
    and eax, 0xFF
    shl eax, 16
    mov [gr_r], eax
    mov eax, [gr_c2]
    shr eax, 16
    and eax, 0xFF
    shl eax, 16
    sub eax, [gr_r]
    cdq
    idiv ebx
    mov [gr_dr], eax

    ; Green
    mov eax, [gr_c1]
    shr eax, 8
    and eax, 0xFF
    shl eax, 16
    mov [gr_g], eax
    mov eax, [gr_c2]
    shr eax, 8
    and eax, 0xFF
    shl eax, 16
    sub eax, [gr_g]
    cdq
    idiv ebx
    mov [gr_dg], eax

    ; Blue
    mov eax, [gr_c1]
    and eax, 0xFF
    shl eax, 16
    mov [gr_b], eax
    mov eax, [gr_c2]
    and eax, 0xFF
    shl eax, 16
    sub eax, [gr_b]
    cdq
    idiv ebx
    mov [gr_db], eax

    ; Advance starting color if clipped on the left
    mov ecx, [gr_cx1]
    sub ecx, [gr_x]
    jle .hg_render_row0
    mov eax, [gr_dr]
    imul eax, ecx
    add [gr_r], eax
    mov eax, [gr_dg]
    imul eax, ecx
    add [gr_g], eax
    mov eax, [gr_db]
    imul eax, ecx
    add [gr_b], eax

.hg_render_row0:
    mov edi, [gr_cy1]
    imul edi, [bb_pitch]
    mov eax, [gr_cx1]
    lea edi, [edi + eax*4 + BACKBUF_ADDR]
    mov [gr_row0], edi
    mov ecx, [gr_cw]

.hg_px:
    mov eax, [gr_r]
    shr eax, 16
    and eax, 0xFF
    shl eax, 16
    mov ebx, [gr_g]
    shr ebx, 16
    and ebx, 0xFF
    shl ebx, 8
    or eax, ebx
    mov ebx, [gr_b]
    shr ebx, 16
    and ebx, 0xFF
    or eax, ebx
    mov [edi], eax
    add edi, 4
    mov eax, [gr_dr]
    add [gr_r], eax
    mov eax, [gr_dg]
    add [gr_g], eax
    mov eax, [gr_db]
    add [gr_b], eax
    dec ecx
    jnz .hg_px

    ; Replicate row 0 into remaining clipped rows
    mov edx, [gr_ch]
    dec edx
    jle .hg_done
    mov ebx, [gr_row0]
    add ebx, [bb_pitch]
.hg_copy_row:
    mov esi, [gr_row0]
    mov edi, ebx
    mov ecx, [gr_cw]
    rep movsd
    add ebx, [bb_pitch]
    dec edx
    jnz .hg_copy_row

.hg_done:
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_vgradient_rect: vertical RGB gradient in BACKBUF_ADDR
; Input: EAX=x, EBX=y, ECX=w, EDX=h, ESI=col_top, EDI=col_bottom
; ----------------------------------------------------------------------------
gfx_vgradient_rect:
    pushad
    cmp ecx, 0
    jle .vg_done
    cmp edx, 0
    jle .vg_done
    cmp edx, 1
    jne .vg_calc
    call gfx_fill_rect
    jmp .vg_done

.vg_calc:
    mov [gr_x], eax
    mov [gr_y], ebx
    mov [gr_w], ecx
    mov [gr_h], edx
    mov [gr_c1], esi
    mov [gr_c2], edi

    mov ebp, eax
    add ebp, ecx
    mov [gr_x2], ebp
    mov ebp, ebx
    add ebp, edx
    mov [gr_y2], ebp

    mov eax, [gfx_clip_x1]
    cmp [gr_x], eax
    jge .vg_cx1_ok
    mov [gr_cx1], eax
    jmp .vg_cy1
.vg_cx1_ok:
    mov eax, [gr_x]
    mov [gr_cx1], eax
.vg_cy1:
    mov eax, [gfx_clip_y1]
    cmp [gr_y], eax
    jge .vg_cy1_ok
    mov [gr_cy1], eax
    jmp .vg_cx2
.vg_cy1_ok:
    mov eax, [gr_y]
    mov [gr_cy1], eax
.vg_cx2:
    mov eax, [gfx_clip_x2]
    cmp [gr_x2], eax
    jle .vg_cx2_ok
    mov [gr_cx2], eax
    jmp .vg_cy2
.vg_cx2_ok:
    mov eax, [gr_x2]
    mov [gr_cx2], eax
.vg_cy2:
    mov eax, [gfx_clip_y2]
    cmp [gr_y2], eax
    jle .vg_cy2_ok
    mov [gr_cy2], eax
    jmp .vg_chk
.vg_cy2_ok:
    mov eax, [gr_y2]
    mov [gr_cy2], eax
.vg_chk:
    mov ecx, [gr_cx2]
    sub ecx, [gr_cx1]
    jle .vg_done
    mov edx, [gr_cy2]
    sub edx, [gr_cy1]
    jle .vg_done
    mov [gr_cw], ecx
    mov [gr_ch], edx

    mov ebx, [gr_h]
    dec ebx                             ; denom > 0

    mov eax, [gr_c1]
    shr eax, 16
    and eax, 0xFF
    shl eax, 16
    mov [gr_r], eax
    mov eax, [gr_c2]
    shr eax, 16
    and eax, 0xFF
    shl eax, 16
    sub eax, [gr_r]
    cdq
    idiv ebx
    mov [gr_dr], eax

    mov eax, [gr_c1]
    shr eax, 8
    and eax, 0xFF
    shl eax, 16
    mov [gr_g], eax
    mov eax, [gr_c2]
    shr eax, 8
    and eax, 0xFF
    shl eax, 16
    sub eax, [gr_g]
    cdq
    idiv ebx
    mov [gr_dg], eax

    mov eax, [gr_c1]
    and eax, 0xFF
    shl eax, 16
    mov [gr_b], eax
    mov eax, [gr_c2]
    and eax, 0xFF
    shl eax, 16
    sub eax, [gr_b]
    cdq
    idiv ebx
    mov [gr_db], eax

    mov ecx, [gr_cy1]
    sub ecx, [gr_y]
    jle .vg_draw
    mov eax, [gr_dr]
    imul eax, ecx
    add [gr_r], eax
    mov eax, [gr_dg]
    imul eax, ecx
    add [gr_g], eax
    mov eax, [gr_db]
    imul eax, ecx
    add [gr_b], eax

.vg_draw:
    mov edi, [gr_cy1]
    imul edi, [bb_pitch]
    mov eax, [gr_cx1]
    lea edi, [edi + eax*4 + BACKBUF_ADDR]
    mov edx, [gr_ch]
.vg_row:
    mov eax, [gr_r]
    shr eax, 16
    and eax, 0xFF
    shl eax, 16
    mov ebx, [gr_g]
    shr ebx, 16
    and ebx, 0xFF
    shl ebx, 8
    or eax, ebx
    mov ebx, [gr_b]
    shr ebx, 16
    and ebx, 0xFF
    or eax, ebx

    push edi
    mov ecx, [gr_cw]
    rep stosd
    pop edi
    add edi, [bb_pitch]

    mov eax, [gr_dr]
    add [gr_r], eax
    mov eax, [gr_dg]
    add [gr_g], eax
    mov eax, [gr_db]
    add [gr_b], eax
    dec edx
    jnz .vg_row

.vg_done:
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_shadow_rect: 50% translucent drop shadow in BACKBUF_ADDR
; Input: EAX=x, EBX=y, ECX=w, EDX=h
; ----------------------------------------------------------------------------
gfx_shadow_rect:
    pushad
    add ecx, eax
    add edx, ebx
    test eax, eax
    jge .sh_cy1
    xor eax, eax
.sh_cy1:
    test ebx, ebx
    jge .sh_cx2
    xor ebx, ebx
.sh_cx2:
    cmp ecx, [screen_w]
    jle .sh_cy2
    mov ecx, [screen_w]
.sh_cy2:
    cmp edx, [screen_h]
    jle .sh_ok
    mov edx, [screen_h]
.sh_ok:
    sub ecx, eax
    jle .sh_done
    sub edx, ebx
    jle .sh_done

    mov edi, ebx
    imul edi, [bb_pitch]
    lea edi, [edi + eax*4 + BACKBUF_ADDR]
    mov esi, ecx
.sh_row:
    push edi
    mov ecx, esi
.sh_px:
    mov eax, [edi]
    shr eax, 1
    and eax, 0x007F7F7F
    mov [edi], eax
    add edi, 4
    dec ecx
    jnz .sh_px
    pop edi
    add edi, [bb_pitch]
    dec edx
    jnz .sh_row
.sh_done:
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_draw_window_shadow: fast L-strip drop shadow around opaque rect
;   Input: EAX=x, EBX=y, ECX=w, EDX=h (darkens ONLY exposed 4px right/bottom)
; ----------------------------------------------------------------------------
gfx_draw_window_shadow:
    pushad
    ; Right strip: (x+w, y+4, 4, h-4)
    push eax
    push ebx
    push ecx
    push edx
    add eax, ecx
    add ebx, 4
    mov ecx, 4
    sub edx, 4
    jle .ws_bot
    call gfx_shadow_rect
.ws_bot:
    pop edx
    pop ecx
    pop ebx
    pop eax
    ; Bottom strip: (x+4, y+h, w, 4)
    add eax, 4
    add ebx, edx
    mov edx, 4
    call gfx_shadow_rect
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_draw_scanlines: subtle CRT scanlines on odd rows (-25% luminance)
; Input: EAX=x, EBX=y, ECX=w, EDX=h
; ----------------------------------------------------------------------------
gfx_draw_scanlines:
    pushad
    add ecx, eax
    add edx, ebx
    test eax, eax
    jge .sl_cy1
    xor eax, eax
.sl_cy1:
    test ebx, ebx
    jge .sl_cx2
    xor ebx, ebx
.sl_cx2:
    cmp ecx, [screen_w]
    jle .sl_cy2
    mov ecx, [screen_w]
.sl_cy2:
    cmp edx, [screen_h]
    jle .sl_ok
    mov edx, [screen_h]
.sl_ok:
    sub ecx, eax
    jle .sl_done
    sub edx, ebx
    jle .sl_done

    ; Start at first odd row
    test ebx, 1
    jnz .sl_odd_ok
    inc ebx
    dec edx
    jle .sl_done
.sl_odd_ok:
    mov edi, ebx
    imul edi, [bb_pitch]
    lea edi, [edi + eax*4 + BACKBUF_ADDR]
    mov esi, ecx
    mov ebp, [bb_pitch]
    shl ebp, 1                          ; step 2 rows
.sl_row:
    push edi
    mov ecx, esi
.sl_px:
    mov eax, [edi]
    mov ebx, eax
    shr ebx, 2
    and ebx, 0x003F3F3F
    sub eax, ebx
    mov [edi], eax
    add edi, 4
    dec ecx
    jnz .sl_px
    pop edi
    add edi, ebp
    sub edx, 2
    jg .sl_row
.sl_done:
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_draw_dotted_rect: alternating-pixel 1px Win95 focus outline
; Input: EAX=x, EBX=y, ECX=w, EDX=h, ESI=color
; ----------------------------------------------------------------------------
gfx_draw_dotted_rect:
    pushad
    cmp ecx, 1
    jl .dd_done
    cmp edx, 1
    jl .dd_done
    mov [gr_x], eax
    mov [gr_y], ebx
    mov [gr_w], ecx
    mov [gr_h], edx
    mov [gr_c1], esi

    ; Top and bottom edges
    mov ebp, ebx
    add ebp, edx
    dec ebp                             ; y_bot
    xor edi, edi
.dd_h:
    cmp edi, [gr_w]
    jae .dd_v_start
    mov eax, [gr_x]
    add eax, edi
    test eax, eax
    jl .dd_h_nx
    cmp eax, [screen_w]
    jge .dd_v_start
    ; Top
    mov ebx, [gr_y]
    mov ecx, eax
    add ecx, ebx
    test ecx, 1
    jnz .dd_chk_bot
    test ebx, ebx
    jl .dd_chk_bot
    cmp ebx, [screen_h]
    jge .dd_chk_bot
    push edi
    mov edi, ebx
    imul edi, [bb_pitch]
    mov ecx, [gr_c1]
    mov [edi + eax*4 + BACKBUF_ADDR], ecx
    pop edi
.dd_chk_bot:
    mov ebx, ebp
    mov ecx, eax
    add ecx, ebx
    test ecx, 1
    jnz .dd_h_nx
    test ebx, ebx
    jl .dd_h_nx
    cmp ebx, [screen_h]
    jge .dd_h_nx
    push edi
    mov edi, ebx
    imul edi, [bb_pitch]
    mov ecx, [gr_c1]
    mov [edi + eax*4 + BACKBUF_ADDR], ecx
    pop edi
.dd_h_nx:
    inc edi
    jmp .dd_h

.dd_v_start:
    mov ebp, [gr_x]
    add ebp, [gr_w]
    dec ebp                             ; x_right
    mov edi, 1
.dd_v:
    mov ecx, [gr_h]
    dec ecx
    cmp edi, ecx
    jge .dd_done
    mov ebx, [gr_y]
    add ebx, edi
    test ebx, ebx
    jl .dd_v_nx
    cmp ebx, [screen_h]
    jge .dd_done
    ; Left
    mov eax, [gr_x]
    mov ecx, eax
    add ecx, ebx
    test ecx, 1
    jnz .dd_chk_r
    test eax, eax
    jl .dd_chk_r
    cmp eax, [screen_w]
    jge .dd_chk_r
    push edi
    mov edi, ebx
    imul edi, [bb_pitch]
    mov ecx, [gr_c1]
    mov [edi + eax*4 + BACKBUF_ADDR], ecx
    pop edi
.dd_chk_r:
    mov eax, ebp
    mov ecx, eax
    add ecx, ebx
    test ecx, 1
    jnz .dd_v_nx
    test eax, eax
    jl .dd_v_nx
    cmp eax, [screen_w]
    jge .dd_v_nx
    push edi
    mov edi, ebx
    imul edi, [bb_pitch]
    mov ecx, [gr_c1]
    mov [edi + eax*4 + BACKBUF_ADDR], ecx
    pop edi
.dd_v_nx:
    inc edi
    jmp .dd_v

.dd_done:
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_draw_line: integer Bresenham line drawer in BACKBUF_ADDR
; Input: EAX=x0, EBX=y0, ECX=x1, EDX=y1, ESI=color
; ----------------------------------------------------------------------------
gfx_draw_line:
    pushad
    mov [ln_x0], eax
    mov [ln_y0], ebx
    mov [ln_x1], ecx
    mov [ln_y1], edx
    mov [ln_col], esi

    ; dx = abs(x1 - x0), sx = (x0 < x1) ? 1 : -1
    mov eax, ecx
    sub eax, [ln_x0]
    mov dword [ln_sx], 1
    jge .ln_dx_ok
    neg eax
    mov dword [ln_sx], -1
.ln_dx_ok:
    mov [ln_dx], eax

    ; dy = -abs(y1 - y0), sy = (y0 < y1) ? 1 : -1
    mov eax, [ln_y1]
    sub eax, [ln_y0]
    mov dword [ln_sy], 1
    jge .ln_dy_ok
    neg eax
    mov dword [ln_sy], -1
.ln_dy_ok:
    neg eax
    mov [ln_dy], eax

    ; err = dx + dy
    mov eax, [ln_dx]
    add eax, [ln_dy]
    mov [ln_err], eax

    mov eax, [ln_x0]
    mov ebx, [ln_y0]
.ln_loop:
    ; Plot pixel if inside screen
    test eax, eax
    jl .ln_skip
    cmp eax, [screen_w]
    jge .ln_skip
    test ebx, ebx
    jl .ln_skip
    cmp ebx, [screen_h]
    jge .ln_skip
    mov edi, ebx
    imul edi, [bb_pitch]
    mov ecx, [ln_col]
    mov [edi + eax*4 + BACKBUF_ADDR], ecx
.ln_skip:
    cmp eax, [ln_x1]
    jne .ln_step
    cmp ebx, [ln_y1]
    je .ln_done
.ln_step:
    mov ecx, [ln_err]
    shl ecx, 1                          ; e2 = 2 * err
    cmp ecx, [ln_dy]
    jl .ln_chk_y
    mov edx, [ln_dy]
    add [ln_err], edx
    add eax, [ln_sx]
.ln_chk_y:
    cmp ecx, [ln_dx]
    jg .ln_loop
    mov edx, [ln_dx]
    add [ln_err], edx
    add ebx, [ln_sy]
    jmp .ln_loop

.ln_done:
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_draw_char: EAX=x, EBX=y, CL=char, ESI=fg_color (fast clip-aware path)
; ----------------------------------------------------------------------------
gfx_draw_char:
    pushad
    cmp eax, [gfx_clip_x2]
    jge .done
    cmp ebx, [gfx_clip_y2]
    jge .done
    lea edx, [eax + 8]
    cmp edx, [gfx_clip_x1]
    jle .done
    lea edx, [ebx + 16]
    cmp edx, [gfx_clip_y1]
    jle .done

    movzx edx, cl
    cmp byte [ui_font_mode], 1
    jne .classic_glyph
    cmp cl, 0x20
    jb .classic_glyph
    cmp cl, 0x7F
    ja .classic_glyph
    jmp .draw_aa_glyph

.classic_glyph:
    shl edx, 4
    add edx, [font_addr]
    mov [char_x], eax
    mov [char_fg], esi
    mov [char_glyph], edx

    ; Pre-clip row range [start_row .. end_row)
    xor ecx, ecx                        ; start_row = 0
    mov eax, [gfx_clip_y1]
    sub eax, ebx
    jle .sr_ok
    mov ecx, eax
.sr_ok:
    mov edx, 16                         ; end_row = 16
    mov eax, [gfx_clip_y2]
    sub eax, ebx
    cmp eax, edx
    jge .er_ok
    mov edx, eax
.er_ok:
    cmp ecx, edx
    jge .done

    ; Compute initial backbuffer row pointer ONCE, step by bb_pitch each row
    lea eax, [ebx + ecx]
    imul eax, [bb_pitch]
    lea edi, [eax + BACKBUF_ADDR]
    mov ebp, [char_fg]
    push edx                            ; [esp] = end_row
.row_loop:
    mov esi, [char_glyph]
    mov al, [esi + ecx]
    test al, al
    jz .next_row
    mov edx, [char_x]
    mov bl, 8
.col_loop:
    test al, 0x80
    jz .next_col
    cmp edx, [gfx_clip_x1]
    jl .next_col
    cmp edx, [gfx_clip_x2]
    jge .next_row
    mov [edi + edx*4], ebp
.next_col:
    shl al, 1
    inc edx
    dec bl
    jnz .col_loop
.next_row:
    add edi, [bb_pitch]
    inc ecx
    cmp ecx, [esp]
    jb .row_loop
    pop edx
.done:
    popad
    ret

; Fast 4-bit anti-aliased glyph renderer (8x16, packed 2 nibbles/byte)
.draw_aa_glyph:
    sub edx, 0x20
    shl edx, 6                          ; * 64 bytes/glyph
    add edx, font_modern_aa
    mov [char_x], eax
    mov [char_fg], esi
    mov [char_glyph], edx

    ; Pre-clip row range [start_row .. end_row)
    xor ecx, ecx
    mov eax, [gfx_clip_y1]
    sub eax, ebx
    jle .aa_sr_ok
    mov ecx, eax
.aa_sr_ok:
    mov edx, 16
    mov eax, [gfx_clip_y2]
    sub eax, ebx
    cmp eax, edx
    jge .aa_er_ok
    mov edx, eax
.aa_er_ok:
    cmp ecx, edx
    jge .done

    lea eax, [ebx + ecx]
    imul eax, [bb_pitch]
    lea edi, [eax + BACKBUF_ADDR]
    push edx                            ; [esp] = end_row
.aa_row:
    mov esi, [char_glyph]
    lea esi, [esi + ecx*4]              ; 4 bytes per row (8 pixels)
    mov [aa_row_ptr], esi
    mov edx, [char_x]
    xor ebx, ebx                        ; byte index 0..3
.aa_byte:
    mov esi, [aa_row_ptr]
    movzx eax, byte [esi + ebx]
    test eax, eax
    jz .aa_skip2
    ; Pixel 0 (high nibble)
    push eax
    shr eax, 4
    call .aa_put
    pop eax
    inc edx
    ; Pixel 1 (low nibble)
    and eax, 0x0F
    call .aa_put
    inc edx
    jmp .aa_nb
.aa_skip2:
    add edx, 2
.aa_nb:
    inc ebx
    cmp ebx, 4
    jb .aa_byte

    add edi, [bb_pitch]
    inc ecx
    cmp ecx, [esp]
    jb .aa_row
    pop edx
    jmp .done

; EAX = alpha (0..15), EDX = x, EDI = row_ptr, [char_fg] = fg color
.aa_put:
    test eax, eax
    jz .ap_ret
    cmp edx, [gfx_clip_x1]
    jl .ap_ret
    cmp edx, [gfx_clip_x2]
    jge .ap_ret
    cmp eax, 15
    jne .ap_blend
    push ebx
    mov ebx, [char_fg]
    mov [edi + edx*4], ebx
    pop ebx
    ret
.ap_blend:
    push ebx
    push ecx
    push esi
    push edx
    mov [aa_alpha], eax
    mov ebx, [edi + edx*4]              ; dst 0x00RRGGBB
    mov ecx, [char_fg]                  ; src 0x00RRGGBB
    mov esi, 15
    sub esi, eax                        ; inv_a = 15 - a

    ; Red
    push ecx
    push ebx
    shr ecx, 16
    and ecx, 0xFF
    imul ecx, [aa_alpha]
    shr ebx, 16
    and ebx, 0xFF
    imul ebx, esi
    add ecx, ebx
    add ecx, 7
    imul ecx, 0x1111
    shr ecx, 16
    and ecx, 0xFF
    shl ecx, 16
    mov [aa_out], ecx
    pop ebx
    pop ecx

    ; Green
    push ecx
    push ebx
    shr ecx, 8
    and ecx, 0xFF
    imul ecx, [aa_alpha]
    shr ebx, 8
    and ebx, 0xFF
    imul ebx, esi
    add ecx, ebx
    add ecx, 7
    imul ecx, 0x1111
    shr ecx, 16
    and ecx, 0xFF
    shl ecx, 8
    or [aa_out], ecx
    pop ebx
    pop ecx

    ; Blue
    and ecx, 0xFF
    imul ecx, [aa_alpha]
    and ebx, 0xFF
    imul ebx, esi
    add ecx, ebx
    add ecx, 7
    imul ecx, 0x1111
    shr ecx, 16
    and ecx, 0xFF
    or [aa_out], ecx

    pop edx
    mov eax, [aa_out]
    mov [edi + edx*4], eax
    pop esi
    pop ecx
    pop ebx
.ap_ret:
    ret

; EAX=x, EBX=y, ESI=str, EDI=fg
gfx_draw_string:
    pushad
    mov edx, esi
    mov esi, edi
.loop:
    mov cl, [edx]
    test cl, cl
    jz .done
    call gfx_draw_char
    add eax, 8
    inc edx
    jmp .loop
.done:
    popad
    ret

; EAX=x, EBX=y, ESI=str, EDI=fg (crisp faux-bold +1px)
gfx_draw_string_bold:
    pushad
    call gfx_draw_string
    inc eax
    call gfx_draw_string
    popad
    ret

; EAX=x, EBX=y, ESI=str, EDI=fg, ECX=max_chars
; Truncates with ".." if string length exceeds max_chars (when max_chars >= 3)
gfx_draw_string_trunc:
    pushad
    test ecx, ecx
    jle .dt_done
    push eax
    call str_len                        ; EAX = len
    mov edx, eax
    pop eax
    cmp edx, ecx
    jle .dt_full
    ; Needs truncation
    cmp ecx, 3
    jl .dt_raw_n
    sub ecx, 2
    mov ebp, ecx                        ; EBP = chars to draw before ".."
    mov edx, esi
    mov esi, edi
.dt_p:
    mov cl, [edx]
    test cl, cl
    jz .dt_dots
    call gfx_draw_char
    add eax, 8
    inc edx
    dec ebp
    jnz .dt_p
.dt_dots:
    mov esi, edi
    mov cl, '.'
    call gfx_draw_char
    add eax, 8
    call gfx_draw_char
    jmp .dt_done
.dt_raw_n:
    mov ebp, ecx
    mov edx, esi
    mov esi, edi
.dt_rn:
    mov cl, [edx]
    test cl, cl
    jz .dt_done
    call gfx_draw_char
    add eax, 8
    inc edx
    dec ebp
    jnz .dt_rn
    jmp .dt_done
.dt_full:
    call gfx_draw_string
.dt_done:
    popad
    ret

; ----------------------------------------------------------------------------
; Viewport Clipping & Styled Typography / ARGB Image Blitter (v0.9)
; ----------------------------------------------------------------------------
GFX_ST_BOLD     equ 1
GFX_ST_ITALIC   equ 2
GFX_ST_2X       equ 4
GFX_ST_CLIP     equ 8

; gfx_reset_clip: resets active clip rect to full screen
gfx_reset_clip:
    mov dword [gfx_clip_x1], 0
    mov dword [gfx_clip_y1], 0
    push eax
    mov eax, [screen_w]
    mov [gfx_clip_x2], eax
    mov eax, [screen_h]
    mov [gfx_clip_y2], eax
    pop eax
    ret

; gfx_set_clip: EAX=x1, EBX=y1, ECX=x2, EDX=y2 (clamped to screen bounds)
gfx_set_clip:
    push eax
    push ebx
    push ecx
    push edx
    test eax, eax
    jge .x1_ok
    xor eax, eax
.x1_ok:
    test ebx, ebx
    jge .y1_ok
    xor ebx, ebx
.y1_ok:
    cmp ecx, [screen_w]
    jle .x2_ok
    mov ecx, [screen_w]
.x2_ok:
    cmp edx, [screen_h]
    jle .y2_ok
    mov edx, [screen_h]
.y2_ok:
    mov [gfx_clip_x1], eax
    mov [gfx_clip_y1], ebx
    mov [gfx_clip_x2], ecx
    mov [gfx_clip_y2], edx
    pop edx
    pop ecx
    pop ebx
    pop eax
    ret

; gfx_push_clip: saves current clip rect and intersects with (EAX,EBX,ECX,EDX)
gfx_push_clip:
    push eax
    push ebx
    push ecx
    push edx
    push esi
    mov esi, [gfx_clip_sp]
    cmp esi, 4
    jae .pc_skip_save
    shl esi, 4
    push eax
    mov eax, [gfx_clip_x1]
    mov [gfx_clip_stack + esi + 0], eax
    mov eax, [gfx_clip_y1]
    mov [gfx_clip_stack + esi + 4], eax
    mov eax, [gfx_clip_x2]
    mov [gfx_clip_stack + esi + 8], eax
    mov eax, [gfx_clip_y2]
    mov [gfx_clip_stack + esi + 12], eax
    pop eax
    inc dword [gfx_clip_sp]
.pc_skip_save:
    cmp eax, [gfx_clip_x1]
    jge .ix1
    mov eax, [gfx_clip_x1]
.ix1:
    cmp ebx, [gfx_clip_y1]
    jge .iy1
    mov ebx, [gfx_clip_y1]
.iy1:
    cmp ecx, [gfx_clip_x2]
    jle .ix2
    mov ecx, [gfx_clip_x2]
.ix2:
    cmp edx, [gfx_clip_y2]
    jle .iy2
    mov edx, [gfx_clip_y2]
.iy2:
    mov [gfx_clip_x1], eax
    mov [gfx_clip_y1], ebx
    mov [gfx_clip_x2], ecx
    mov [gfx_clip_y2], edx
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    ret

; gfx_pop_clip: restores previous clip rect from clip stack
gfx_pop_clip:
    push eax
    push esi
    mov esi, [gfx_clip_sp]
    test esi, esi
    jz .pp_reset
    dec esi
    mov [gfx_clip_sp], esi
    shl esi, 4
    mov eax, [gfx_clip_stack + esi + 0]
    mov [gfx_clip_x1], eax
    mov eax, [gfx_clip_stack + esi + 4]
    mov [gfx_clip_y1], eax
    mov eax, [gfx_clip_stack + esi + 8]
    mov [gfx_clip_x2], eax
    mov eax, [gfx_clip_stack + esi + 12]
    mov [gfx_clip_y2], eax
    pop esi
    pop eax
    ret
.pp_reset:
    call gfx_reset_clip
    pop esi
    pop eax
    ret

; gfx_draw_char_styled: EAX=x, EBX=y, CL=char, ESI=fg, EDX=style_flags
gfx_draw_char_styled:
    pushad
    mov [st_cx], eax
    mov [st_cy], ebx
    mov [st_fg], esi
    mov [st_flags], edx
    movzx eax, cl
    shl eax, 4
    add eax, [font_addr]
    mov [st_glyph], eax

    ; Active clip bounds
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [screen_h]
    test dword [st_flags], GFX_ST_CLIP
    jz .clip_ok
    cmp eax, [gfx_clip_x1]
    jge .cx1
    mov eax, [gfx_clip_x1]
.cx1:
    cmp ebx, [gfx_clip_y1]
    jge .cy1
    mov ebx, [gfx_clip_y1]
.cy1:
    cmp ecx, [gfx_clip_x2]
    jle .cx2
    mov ecx, [gfx_clip_x2]
.cx2:
    cmp edx, [gfx_clip_y2]
    jle .clip_ok
    mov edx, [gfx_clip_y2]
.clip_ok:
    mov [st_c_x1], eax
    mov [st_c_y1], ebx
    mov [st_c_x2], ecx
    mov [st_c_y2], edx

    ; Scale factor: 1 (8x16) or 2 (16x32)
    mov dword [st_scale], 1
    test dword [st_flags], GFX_ST_2X
    jz .sc_ok
    mov dword [st_scale], 2
.sc_ok:
    xor ebp, ebp                        ; glyph row 0..15
.row_l:
    mov esi, [st_glyph]
    movzx eax, byte [esi + ebp]
    test al, al
    jz .next_r
    mov [st_bits], al

    ; Italic shear offset
    xor eax, eax
    test dword [st_flags], GFX_ST_ITALIC
    jz .it_ok
    cmp ebp, 5
    jae .it_m
    mov eax, 2
    jmp .it_ok
.it_m:
    cmp ebp, 11
    jae .it_ok
    mov eax, 1
.it_ok:
    mov [st_shear], eax

    xor ecx, ecx                        ; glyph col 0..7
    cmp dword [st_scale], 1
    jne .col_l
    ; Fast inline 1x path (eliminates pushad/imul/rep stosd per glyph pixel)
    mov ebx, [st_cy]
    add ebx, ebp
    cmp ebx, [st_c_y1]
    jl .next_r
    cmp ebx, [st_c_y2]
    jge .next_r
    imul ebx, [bb_pitch]
    lea edi, [ebx + BACKBUF_ADDR]
    mov edx, [st_cx]
    add edx, [st_shear]
    mov esi, [st_fg]
    mov bl, 8
.col_1x:
    test byte [st_bits], 0x80
    jz .nx_1x
    cmp edx, [st_c_x1]
    jl .nx_1x_b
    cmp edx, [st_c_x2]
    jge .nx_1x_b
    mov [edi + edx*4], esi
.nx_1x_b:
    test dword [st_flags], GFX_ST_BOLD
    jz .nx_1x
    lea eax, [edx + 1]
    cmp eax, [st_c_x1]
    jl .nx_1x
    cmp eax, [st_c_x2]
    jge .nx_1x
    mov [edi + eax*4], esi
.nx_1x:
    shl byte [st_bits], 1
    inc edx
    dec bl
    jnz .col_1x
    jmp .next_r
.col_l:
    test byte [st_bits], 0x80
    jz .next_c

    ; Pixel coords: px = st_cx + (col * scale) + shear, py = st_cy + (row * scale)
    mov eax, ecx
    mov ebx, ebp
    cmp dword [st_scale], 2
    jne .s1_p
    shl eax, 1
    shl ebx, 1
.s1_p:
    add eax, [st_cx]
    add eax, [st_shear]
    add ebx, [st_cy]

    ; Plot (scale x scale) plus +1px right if BOLD
    mov esi, [st_scale]
    test dword [st_flags], GFX_ST_BOLD
    jz .plot_sz
    inc esi                             ; bold adds 1px horizontal weight
.plot_sz:
    push ecx
    push eax
    push ebx
    mov ecx, esi                        ; width
    mov edx, [st_scale]                 ; height
    call gfx_plot_clipped_box
    pop ebx
    pop eax
    pop ecx

.next_c:
    shl byte [st_bits], 1
    inc ecx
    cmp ecx, 8
    jb .col_l
.next_r:
    inc ebp
    cmp ebp, 16
    jb .row_l
    popad
    ret

; Internal: EAX=x, EBX=y, ECX=w, EDX=h, uses [st_fg] and [st_c_x1..y2]
gfx_plot_clipped_box:
    pushad
    add ecx, eax
    add edx, ebx
    cmp eax, [st_c_x1]
    jge .a
    mov eax, [st_c_x1]
.a:
    cmp ebx, [st_c_y1]
    jge .b
    mov ebx, [st_c_y1]
.b:
    cmp ecx, [st_c_x2]
    jle .c
    mov ecx, [st_c_x2]
.c:
    cmp edx, [st_c_y2]
    jle .d
    mov edx, [st_c_y2]
.d:
    sub ecx, eax
    jle .done
    sub edx, ebx
    jle .done
    mov edi, ebx
    imul edi, [bb_pitch]
    lea edi, [edi + eax*4 + BACKBUF_ADDR]
    mov eax, [st_fg]
    mov esi, [bb_pitch]
.ry:
    push edi
    push ecx
    rep stosd
    pop ecx
    pop edi
    add edi, esi
    dec edx
    jnz .ry
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_blit_argb_clipped: draws 32bpp ARGB image (0xFF000000 = transparent)
; Input: EAX=dst_x, EBX=dst_y, ECX=w, EDX=h, ESI=src_argb_ptr
; Clips strictly against [gfx_clip_x1..x2, gfx_clip_y1..y2] and screen bounds
; ----------------------------------------------------------------------------
gfx_blit_argb_clipped:
    pushad
    mov [bl_src], esi
    mov [bl_w], ecx
    mov [bl_stride], ecx
    shl dword [bl_stride], 2

    ; Effective clip rect
    mov edi, [gfx_clip_x1]
    test edi, edi
    jge .cx1_ok
    xor edi, edi
.cx1_ok:
    mov [bl_cx1], edi
    mov edi, [gfx_clip_y1]
    test edi, edi
    jge .cy1_ok
    xor edi, edi
.cy1_ok:
    mov [bl_cy1], edi
    mov edi, [gfx_clip_x2]
    cmp edi, [screen_w]
    jle .cx2_ok
    mov edi, [screen_w]
.cx2_ok:
    mov [bl_cx2], edi
    mov edi, [gfx_clip_y2]
    cmp edi, [screen_h]
    jle .cy2_ok
    mov edi, [screen_h]
.cy2_ok:
    mov [bl_cy2], edi

    ; Row loop y = 0..h-1
    mov ebp, edx                        ; remaining rows
    xor edx, edx                        ; row index
.ry:
    test ebp, ebp
    jz .done
    mov edi, ebx
    add edi, edx                        ; screen_y
    cmp edi, [bl_cy1]
    jl .next_r
    cmp edi, [bl_cy2]
    jge .done

    ; Compute dst row ptr and src row ptr
    imul edi, [bb_pitch]
    add edi, BACKBUF_ADDR
    push eax
    push edx
    imul edx, [bl_stride]
    mov esi, [bl_src]
    add esi, edx
    xor ecx, ecx                        ; col index
.rx:
    cmp ecx, [bl_w]
    jae .row_end
    mov edx, eax
    add edx, ecx                        ; screen_x
    cmp edx, [bl_cx1]
    jl .next_c
    cmp edx, [bl_cx2]
    jge .row_end
    push eax
    mov eax, [esi + ecx*4]
    cmp eax, 0xFF000000                 ; transparent sentinel
    je .skip_px
    mov [edi + edx*4], eax
.skip_px:
    pop eax
.next_c:
    inc ecx
    jmp .rx
.row_end:
    pop edx
    pop eax
.next_r:
    inc edx
    dec ebp
    jmp .ry
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_present_rect: blit arbitrary 32-bit ARGB source rect to fb_addr
; Input: EAX=dst_x, EBX=dst_y, ECX=w, EDX=h, ESI=src_ptr, EDI=src_stride
; ----------------------------------------------------------------------------
gfx_present_rect:
    pushad
    mov [pr_src], esi
    mov [pr_stride], edi

    ; Clip left
    test eax, eax
    jge .chk_top
    mov ebp, eax
    neg ebp                             ; clip amount
    add ecx, eax                        ; reduce width
    xor eax, eax
    shl ebp, 2
    add [pr_src], ebp
.chk_top:
    test ebx, ebx
    jge .chk_right
    mov ebp, ebx
    neg ebp
    add edx, ebx
    xor ebx, ebx
    imul ebp, [pr_stride]
    add [pr_src], ebp
.chk_right:
    mov ebp, eax
    add ebp, ecx
    cmp ebp, [screen_w]
    jle .chk_bot
    mov ecx, [screen_w]
    sub ecx, eax
.chk_bot:
    mov ebp, ebx
    add ebp, edx
    cmp ebp, [screen_h]
    jle .ready
    mov edx, [screen_h]
    sub edx, ebx
.ready:
    test ecx, ecx
    jle .done
    test edx, edx
    jle .done

    ; Compute dst = fb_addr + y * fb_pitch + x * bytes_per_pixel
    mov edi, ebx
    imul edi, [fb_pitch]
    add edi, [fb_addr]

    mov esi, [pr_src]
    mov [pr_w], ecx
    mov [pr_h], edx

    cmp dword [fb_bpp], 32
    je .bpp32
    cmp dword [fb_bpp], 24
    je .bpp24
    jmp .bpp16

.bpp32:
    lea edi, [edi + eax*4]
.r32:
    push esi
    push edi
    mov ecx, [pr_w]
    rep movsd
    pop edi
    pop esi
    add esi, [pr_stride]
    add edi, [fb_pitch]
    dec dword [pr_h]
    jnz .r32
    jmp .done

.bpp24:
    lea eax, [eax + eax*2]              ; x * 3
    add edi, eax
.r24:
    push esi
    push edi
    mov ecx, [pr_w]
.p24:
    mov eax, [esi]
    mov [edi + 0], al
    shr eax, 8
    mov [edi + 1], al
    shr eax, 8
    mov [edi + 2], al
    add esi, 4
    add edi, 3
    dec ecx
    jnz .p24
    pop edi
    pop esi
    add esi, [pr_stride]
    add edi, [fb_pitch]
    dec dword [pr_h]
    jnz .r24
    jmp .done

.bpp16:
    lea edi, [edi + eax*2]
.r16:
    push esi
    push edi
    mov ecx, [pr_w]
.p16:
    mov eax, [esi]
    mov ebx, eax
    shr eax, 3
    and eax, 0x001F
    mov ebp, ebx
    shr ebp, 5
    and ebp, 0x07E0
    or eax, ebp
    shr ebx, 8
    and ebx, 0xF800
    or eax, ebx
    mov [edi], ax
    add esi, 4
    add edi, 2
    dec ecx
    jnz .p16
    pop edi
    pop esi
    add esi, [pr_stride]
    add edi, [fb_pitch]
    dec dword [pr_h]
    jnz .r16
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Dirty-Rect Compositor Tracking (v0.20)
; ----------------------------------------------------------------------------
gfx_reset_dirty:
    mov byte [gfx_dirty_valid], 0
    mov dword [gfx_dirty_x1], 0x7FFFFFFF
    mov dword [gfx_dirty_y1], 0x7FFFFFFF
    mov dword [gfx_dirty_x2], 0
    mov dword [gfx_dirty_y2], 0
    ret

; gfx_mark_dirty: EAX=x, EBX=y, ECX=w, EDX=h
gfx_mark_dirty:
    pushad
    test ecx, ecx
    jle .md_done
    test edx, edx
    jle .md_done
    add ecx, eax                        ; x2
    add edx, ebx                        ; y2
    test eax, eax
    jge .x1_ok
    xor eax, eax
.x1_ok:
    test ebx, ebx
    jge .y1_ok
    xor ebx, ebx
.y1_ok:
    cmp ecx, [screen_w]
    jle .x2_ok
    mov ecx, [screen_w]
.x2_ok:
    cmp edx, [screen_h]
    jle .y2_ok
    mov edx, [screen_h]
.y2_ok:
    cmp eax, ecx
    jge .md_done
    cmp ebx, edx
    jge .md_done
    cmp byte [gfx_dirty_valid], 1
    je .union
    mov [gfx_dirty_x1], eax
    mov [gfx_dirty_y1], ebx
    mov [gfx_dirty_x2], ecx
    mov [gfx_dirty_y2], edx
    mov byte [gfx_dirty_valid], 1
    jmp .md_done
.union:
    cmp eax, [gfx_dirty_x1]
    jge .u1
    mov [gfx_dirty_x1], eax
.u1:
    cmp ebx, [gfx_dirty_y1]
    jge .u2
    mov [gfx_dirty_y1], ebx
.u2:
    cmp ecx, [gfx_dirty_x2]
    jle .u3
    mov [gfx_dirty_x2], ecx
.u3:
    cmp edx, [gfx_dirty_y2]
    jle .md_done
    mov [gfx_dirty_y2], edx
.md_done:
    popad
    ret

; gfx_present_dirty: blits only the accumulated dirty rect to fb_addr
gfx_present_dirty:
    pushad
    cmp byte [gfx_dirty_valid], 1
    jne .pd_done
    mov eax, [gfx_dirty_x1]
    mov ebx, [gfx_dirty_y1]
    mov ecx, [gfx_dirty_x2]
    sub ecx, eax
    mov edx, [gfx_dirty_y2]
    sub edx, ebx
    cmp ecx, 0
    jle .pd_rst
    cmp edx, 0
    jle .pd_rst
    inc dword [gfx_dirty_blits]
    push eax
    mov eax, ecx
    imul eax, edx
    add [gfx_dirty_pixels], eax
    pop eax
    mov esi, ebx
    imul esi, [bb_pitch]
    lea esi, [esi + eax*4 + BACKBUF_ADDR]
    mov edi, [bb_pitch]
    call gfx_present_rect
    cmp byte [boot_splash_done], 1
    jne .pd_rst
    call gfx_cursor_draw_fb
    mov eax, [mouse_x]
    mov [prev_cur_x], eax
    mov eax, [mouse_y]
    mov [prev_cur_y], eax
.pd_rst:
    call gfx_reset_dirty
.pd_done:
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_present_full: blit full cursor-free backbuffer then overlay cursor
; ----------------------------------------------------------------------------
gfx_present_full:
    pushad
    inc dword [gfx_full_blits]
    mov eax, [screen_w]
    imul eax, [screen_h]
    add [gfx_full_pixels], eax
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [screen_h]
    mov esi, BACKBUF_ADDR
    mov edi, [bb_pitch]
    call gfx_present_rect
    cmp byte [boot_splash_done], 1
    jne .pf_noc
    call gfx_cursor_draw_fb
.pf_noc:
    mov eax, [mouse_x]
    mov [prev_cur_x], eax
    mov eax, [mouse_y]
    mov [prev_cur_y], eax
    call gfx_reset_dirty
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_cursor_update: sub-ms 16x24 restore + redraw (zero full-frame copy!)
; ----------------------------------------------------------------------------
gfx_cursor_update:
    pushad
    ; 1. Restore old 16x24 area from BACKBUF_ADDR -> fb_addr using prev_patch_x/y
    mov eax, [prev_patch_x]
    mov ebx, [prev_patch_y]
    mov [cur_rx], eax
    mov [cur_ry], ebx
    mov ecx, 16
    mov edx, 24
    ; Clamp source start to 0 for BACKBUF pointer calculation
    test eax, eax
    jge .rx_ok
    add ecx, eax
    xor eax, eax
.rx_ok:
    test ebx, ebx
    jge .ry_ok
    add edx, ebx
    xor ebx, ebx
.ry_ok:
    mov esi, ebx
    imul esi, [bb_pitch]
    lea esi, [esi + eax*4 + BACKBUF_ADDR]
    mov edi, [bb_pitch]
    call gfx_present_rect

    ; 2. Draw cursor at new (mouse_x, mouse_y)
    call gfx_cursor_draw_fb
    popad
    ret

; Builds 16x24 cursor patch over BACKBUF copy and blits to fb_addr
; When pen_in_prox == 1, shifts patch origin by (-5, -5) so crosshair center
; pixel (5,5) lands EXACTLY on (mouse_x, mouse_y)!
gfx_cursor_draw_fb:
    pushad
    mov eax, [mouse_x]
    mov ebx, [mouse_y]
    cmp byte [pen_in_prox], 1
    jne .origin_ok
    sub eax, 5
    sub ebx, 5
.origin_ok:
    mov [cur_base_x], eax
    mov [cur_base_y], ebx
    mov [prev_patch_x], eax
    mov [prev_patch_y], ebx

    ; Copy 16x24 background patch from BACKBUF_ADDR -> cur_patch
    xor ecx, ecx                        ; row 0..23
.copy_r:
    mov eax, [cur_base_y]
    add eax, ecx
    test eax, eax
    jl .skip_row
    cmp eax, [screen_h]
    jae .skip_row
    mov esi, eax
    imul esi, [bb_pitch]
    add esi, BACKBUF_ADDR
    mov edi, ecx
    shl edi, 6                          ; row * 64 bytes (16 * 4)
    add edi, cur_patch

    xor ebx, ebx                        ; col 0..15
.copy_c:
    mov eax, [cur_base_x]
    add eax, ebx
    test eax, eax
    jl .copy_zero
    cmp eax, [screen_w]
    jae .copy_zero
    mov eax, [esi + eax*4]
    mov [edi + ebx*4], eax
    jmp .next_c
.copy_zero:
    mov dword [edi + ebx*4], 0
.next_c:
    inc ebx
    cmp ebx, 16
    jb .copy_c
.skip_row:
    inc ecx
    cmp ecx, 24
    jb .copy_r

    ; Overlay cursor bitmap onto cur_patch (crosshair if pen_in_prox == 1)
    cmp byte [pen_in_prox], 1
    je .draw_pen_reticle

    movzx eax, byte [ui_cursor_shape]
    cmp eax, 1
    je .cur_hand
    cmp eax, 2
    je .cur_ibeam
    cmp eax, 3
    je .cur_wait
    mov esi, cursor_bitmap
    jmp .cur_draw_bmp
.cur_hand:
    mov esi, cursor_hand_bmp
    jmp .cur_draw_bmp
.cur_ibeam:
    mov esi, cursor_ibeam_bmp
    jmp .cur_draw_bmp
.cur_wait:
    mov esi, cursor_wait_bmp
.cur_draw_bmp:
    xor ecx, ecx                        ; row 0..18
.ov_r:
    mov edi, ecx
    shl edi, 6
    add edi, cur_patch
    xor ebx, ebx                        ; col 0..11
.ov_c:
    mov dl, [esi + ebx]
    test dl, dl
    jz .ov_next
    cmp dl, 1
    je .ov_blk
    mov dword [edi + ebx*4], 0x00FFFFFF
    jmp .ov_next
.ov_blk:
    mov dword [edi + ebx*4], 0x00000000
.ov_next:
    inc ebx
    cmp ebx, 12
    jb .ov_c
    add esi, 12
    inc ecx
    cmp ecx, 19
    jb .ov_r
    jmp .blit

.draw_pen_reticle:
    ; Crisp neon-cyan crosshair reticle (11x11 at top-left of patch)
    mov ecx, 0
.ret_h:
    mov dword [cur_patch + 5*64 + ecx*4], 0x0000F0FF
    inc ecx
    cmp ecx, 11
    jb .ret_h
    mov ecx, 0
.ret_v:
    mov edi, ecx
    shl edi, 6
    mov dword [cur_patch + edi + 5*4], 0x0000F0FF
    inc ecx
    cmp ecx, 11
    jb .ret_v
    mov dword [cur_patch + 5*64 + 5*4], 0x00FFFFFF

.blit:
    mov eax, [cur_base_x]
    mov ebx, [cur_base_y]
    mov ecx, 16
    mov edx, 24
    mov esi, cur_patch
    mov edi, 64
    call gfx_present_rect
    popad
    ret

; ----------------------------------------------------------------------------
; Number & String Formatting Helpers
; ----------------------------------------------------------------------------
fmt_dec:
    pushad
    mov ebx, 10
    xor ecx, ecx
    test eax, eax
    jnz .div_loop
    mov byte [edi], '0'
    mov byte [edi + 1], 0
    popad
    ret
.div_loop:
    xor edx, edx
    div ebx
    add dl, '0'
    push edx
    inc ecx
    test eax, eax
    jnz .div_loop
.write:
    pop eax
    mov [edi], al
    inc edi
    dec ecx
    jnz .write
    mov byte [edi], 0
    popad
    ret

; fmt_dec2: formats 0..99 in AL as 2-digit zero-padded string "07" into EDI
fmt_dec2:
    pushad
    movzx eax, al
    xor edx, edx
    mov ebx, 10
    div ebx
    add al, '0'
    add dl, '0'
    mov [edi + 0], al
    mov [edi + 1], dl
    mov byte [edi + 2], 0
    popad
    ret

fmt_hex32:
    pushad
    mov byte [edi + 0], '0'
    mov byte [edi + 1], 'x'
    add edi, 2
    mov ecx, 8
.n:
    rol eax, 4
    mov ebx, eax
    and ebx, 0x0F
    mov bl, [hex_chars + ebx]
    mov [edi], bl
    inc edi
    dec ecx
    jnz .n
    mov byte [edi], 0
    popad
    ret

fmt_hex16:
    pushad
    mov byte [edi + 0], '0'
    mov byte [edi + 1], 'x'
    add edi, 2
    mov ecx, 4
.n:
    rol ax, 4
    movzx ebx, ax
    and ebx, 0x0F
    mov bl, [hex_chars + ebx]
    mov [edi], bl
    inc edi
    dec ecx
    jnz .n
    mov byte [edi], 0
    popad
    ret

fmt_hex8:
    pushad
    mov byte [edi + 0], '0'
    mov byte [edi + 1], 'x'
    movzx ebx, al
    mov edx, ebx
    shr edx, 4
    mov dl, [hex_chars + edx]
    mov [edi + 2], dl
    and ebx, 0x0F
    mov bl, [hex_chars + ebx]
    mov [edi + 3], bl
    mov byte [edi + 4], 0
    popad
    ret

; Raw 2-hex-digit byte without "0x" prefix (for compact hex packet dumps)
fmt_hex8_raw:
    pushad
    movzx ebx, al
    mov edx, ebx
    shr edx, 4
    mov dl, [hex_chars + edx]
    mov [edi + 0], dl
    and ebx, 0x0F
    mov bl, [hex_chars + ebx]
    mov [edi + 1], bl
    mov byte [edi + 2], 0
    popad
    ret

str_len:
    push esi
    xor eax, eax
.l:
    cmp byte [esi], 0
    je .d
    inc esi
    inc eax
    jmp .l
.d:
    pop esi
    ret

; ----------------------------------------------------------------------------
; Graphics Data
; ----------------------------------------------------------------------------
fb_addr:    dd 0
screen_w:   dd 1024
screen_h:   dd 768
fb_pitch:   dd 4096
bb_pitch:   dd 4096
fb_bpp:     dd 32
vbe_mode:   dd 0
font_addr:  dd FONT_ADDR
ui_font_mode: db 1
aa_row_ptr: dd 0
aa_alpha:   dd 0
aa_out:     dd 0
%include "src/kernel/font_modern_aa.inc"

char_x:     dd 0
char_y:     dd 0
char_fg:    dd 0
char_glyph: dd 0
cur_base_x: dd 0
cur_base_y: dd 0
prev_cur_x:   dd 512
prev_cur_y:   dd 384
prev_patch_x: dd 512
prev_patch_y: dd 384
cur_rx:       dd 0
cur_ry:       dd 0

pr_src:     dd 0
pr_stride:  dd 0
pr_w:       dd 0
pr_h:       dd 0

gfx_clip_x1:    dd 0
gfx_clip_y1:    dd 0
gfx_clip_x2:    dd 1024
gfx_clip_y2:    dd 768
gfx_clip_sp:    dd 0
gfx_clip_stack: times 16 dd 0
st_cx:       dd 0
st_cy:       dd 0
st_fg:       dd 0
st_flags:    dd 0
st_glyph:    dd 0
st_scale:    dd 1
st_shear:    dd 0
st_bits:     db 0
st_c_x1:     dd 0
st_c_y1:     dd 0
st_c_x2:     dd 1024
st_c_y2:     dd 768
bl_src:      dd 0
bl_w:        dd 0
bl_stride:   dd 0
bl_cx1:      dd 0
bl_cy1:      dd 0
bl_cx2:      dd 1024
bl_cy2:      dd 768

gr_x:        dd 0
gr_y:        dd 0
gr_w:        dd 0
gr_h:        dd 0
gr_x2:       dd 0
gr_y2:       dd 0
gr_cx1:      dd 0
gr_cy1:      dd 0
gr_cx2:      dd 0
gr_cy2:      dd 0
gr_cw:       dd 0
gr_ch:       dd 0
gr_c1:       dd 0
gr_c2:       dd 0
gr_r:        dd 0
gr_g:        dd 0
gr_b:        dd 0
gr_dr:       dd 0
gr_dg:       dd 0
gr_db:       dd 0
gr_row0:     dd 0

ln_x0:       dd 0
ln_y0:       dd 0
ln_x1:       dd 0
ln_y1:       dd 0
ln_dx:       dd 0
ln_dy:       dd 0
ln_sx:       dd 0
ln_sy:       dd 0
ln_err:      dd 0
ln_col:      dd 0

; ----------------------------------------------------------------------------
; gfx_blit_argb_scaled: blits 0x00RRGGBB source buffer scaled to dst rect
;   Input: ESI=src, EAX=dst_x, EBX=dst_y, ECX=dst_w, EDX=dst_h
;          [gfx_bs_sw]=src_w, [gfx_bs_sh]=src_h
; ----------------------------------------------------------------------------
gfx_blit_argb_scaled:
    pushad
    mov [gfx_bs_src], esi
    mov [gfx_bs_dx], eax
    mov [gfx_bs_dy], ebx
    mov [gfx_bs_dw], ecx
    mov [gfx_bs_dh], edx
    cmp dword [gfx_bs_sw], 0
    jle .done
    cmp dword [gfx_bs_sh], 0
    jle .done
    test ecx, ecx
    jle .done
    test edx, edx
    jle .done

    ; Compute 16.16 fixed-point step_x = (src_w << 16) / dst_w, step_y = (src_h << 16) / dst_h
    mov eax, [gfx_bs_sw]
    xor edx, edx
    shld edx, eax, 16
    shl eax, 16
    div dword [gfx_bs_dw]
    mov [gfx_bs_sx], eax

    mov eax, [gfx_bs_sh]
    xor edx, edx
    shld edx, eax, 16
    shl eax, 16
    div dword [gfx_bs_dh]
    mov [gfx_bs_sy], eax

    xor ebp, ebp                        ; cur_y = 0
    mov dword [gfx_bs_yf], 0            ; src_y (16.16)
.row:
    cmp ebp, [gfx_bs_dh]
    jae .done
    mov ebx, [gfx_bs_dy]
    add ebx, ebp
    cmp ebx, [gfx_clip_y1]
    jl .next_row
    cmp ebx, [gfx_clip_y2]
    jge .done

    ; Compute src row pointer
    mov eax, [gfx_bs_yf]
    shr eax, 16
    cmp eax, [gfx_bs_sh]
    jb .sy_ok
    mov eax, [gfx_bs_sh]
    dec eax
.sy_ok:
    imul eax, [gfx_bs_sw]
    shl eax, 2
    add eax, [gfx_bs_src]
    mov [gfx_bs_sr], eax

    ; Compute dst row start
    mov edi, ebx
    imul edi, [bb_pitch]
    add edi, BACKBUF_ADDR
    mov eax, [gfx_bs_dx]
    lea edi, [edi + eax*4]

    ; Fast 1:1 row copy when src_w == dst_w and fully in-bounds
    mov eax, [gfx_bs_sw]
    cmp eax, [gfx_bs_dw]
    jne .scale_row
    mov eax, [gfx_bs_dx]
    cmp eax, [gfx_clip_x1]
    jl .scale_row
    add eax, [gfx_bs_dw]
    cmp eax, [gfx_clip_x2]
    jg .scale_row
    mov esi, [gfx_bs_sr]
    mov ecx, [gfx_bs_dw]
    rep movsd
    jmp .next_row

.scale_row:
    mov esi, [gfx_bs_sr]
    xor edx, edx                        ; src_x (16.16)
    xor ecx, ecx                        ; col
.col:
    cmp ecx, [gfx_bs_dw]
    jae .next_row
    mov eax, [gfx_bs_dx]
    add eax, ecx
    cmp eax, [gfx_clip_x1]
    jl .c_nx
    cmp eax, [gfx_clip_x2]
    jge .next_row
    mov eax, edx
    shr eax, 16
    mov eax, [esi + eax*4]
    mov [edi + ecx*4], eax
.c_nx:
    add edx, [gfx_bs_sx]
    inc ecx
    jmp .col

.next_row:
    mov eax, [gfx_bs_sy]
    add [gfx_bs_yf], eax
    inc ebp
    jmp .row
.done:
    popad
    ret

gfx_bs_src: dd 0
gfx_bs_sw:  dd 0
gfx_bs_sh:  dd 0
gfx_bs_dx:  dd 0
gfx_bs_dy:  dd 0
gfx_bs_dw:  dd 0
gfx_bs_dh:  dd 0
gfx_bs_sx:  dd 0
gfx_bs_sy:  dd 0
gfx_bs_yf:  dd 0
gfx_bs_sr:  dd 0

hex_chars:  db "0123456789ABCDEF"

; Classic Windows 3.11 Arrow Cursor (0=transparent, 1=black, 2=white)
cursor_bitmap:
    db 1,0,0,0,0,0,0,0,0,0,0,0
    db 1,1,0,0,0,0,0,0,0,0,0,0
    db 1,2,1,0,0,0,0,0,0,0,0,0
    db 1,2,2,1,0,0,0,0,0,0,0,0
    db 1,2,2,2,1,0,0,0,0,0,0,0
    db 1,2,2,2,2,1,0,0,0,0,0,0
    db 1,2,2,2,2,2,1,0,0,0,0,0
    db 1,2,2,2,2,2,2,1,0,0,0,0
    db 1,2,2,2,2,2,2,2,1,0,0,0
    db 1,2,2,2,2,2,2,2,2,1,0,0
    db 1,2,2,2,2,2,2,2,2,2,1,0
    db 1,2,2,2,2,2,2,1,1,1,1,1
    db 1,2,2,2,1,2,2,1,0,0,0,0
    db 1,2,2,1,0,1,2,2,1,0,0,0
    db 1,2,1,0,0,1,2,2,1,0,0,0
    db 1,1,0,0,0,0,1,2,2,1,0,0
    db 1,0,0,0,0,0,1,2,2,1,0,0
    db 0,0,0,0,0,0,0,1,2,1,0,0
    db 0,0,0,0,0,0,0,1,1,0,0,0

; Hand link cursor (12x19)
cursor_hand_bmp:
    db 0,0,0,1,1,0,0,0,0,0,0,0
    db 0,0,1,2,2,1,0,0,0,0,0,0
    db 0,0,1,2,2,1,0,0,0,0,0,0
    db 0,0,1,2,2,1,0,0,0,0,0,0
    db 0,0,1,2,2,1,1,1,0,0,0,0
    db 0,0,1,2,2,1,2,2,1,1,0,0
    db 0,0,1,2,2,2,2,2,1,2,1,0
    db 1,1,1,2,2,2,2,2,2,2,1,0
    db 1,2,2,2,2,2,2,2,2,2,2,1
    db 1,2,2,2,2,2,2,2,2,2,2,1
    db 0,1,2,2,2,2,2,2,2,2,2,1
    db 0,1,2,2,2,2,2,2,2,2,2,1
    db 0,0,1,2,2,2,2,2,2,2,1,0
    db 0,0,1,2,2,2,2,2,2,2,1,0
    db 0,0,0,1,2,2,2,2,2,1,0,0
    db 0,0,0,1,2,2,2,2,2,1,0,0
    db 0,0,0,0,1,1,1,1,1,0,0,0
    db 0,0,0,0,0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0,0,0,0,0

; I-beam text cursor (12x19)
cursor_ibeam_bmp:
    db 0,1,1,1,0,0,0,1,1,1,0,0
    db 0,0,0,0,1,0,1,0,0,0,0,0
    db 0,0,0,0,0,1,0,0,0,0,0,0
    db 0,0,0,0,0,2,0,0,0,0,0,0
    db 0,0,0,0,0,1,0,0,0,0,0,0
    db 0,0,0,0,0,2,0,0,0,0,0,0
    db 0,0,0,0,0,1,0,0,0,0,0,0
    db 0,0,0,0,0,2,0,0,0,0,0,0
    db 0,0,0,0,0,1,0,0,0,0,0,0
    db 0,0,0,0,0,2,0,0,0,0,0,0
    db 0,0,0,0,0,1,0,0,0,0,0,0
    db 0,0,0,0,0,2,0,0,0,0,0,0
    db 0,0,0,0,0,1,0,0,0,0,0,0
    db 0,0,0,0,0,2,0,0,0,0,0,0
    db 0,0,0,0,0,1,0,0,0,0,0,0
    db 0,0,0,0,0,2,0,0,0,0,0,0
    db 0,0,0,0,0,1,0,0,0,0,0,0
    db 0,0,0,0,1,0,1,0,0,0,0,0
    db 0,1,1,1,0,0,0,1,1,1,0,0

; Hourglass wait cursor (12x19)
cursor_wait_bmp:
    db 1,1,1,1,1,1,1,1,1,1,1,0
    db 1,2,2,2,2,2,2,2,2,2,1,0
    db 0,1,2,2,2,2,2,2,2,1,0,0
    db 0,1,2,1,2,1,2,1,2,1,0,0
    db 0,0,1,2,1,2,1,2,1,0,0,0
    db 0,0,1,2,2,1,2,2,1,0,0,0
    db 0,0,0,1,2,2,2,1,0,0,0,0
    db 0,0,0,0,1,2,1,0,0,0,0,0
    db 0,0,0,0,1,1,1,0,0,0,0,0
    db 0,0,0,0,1,2,1,0,0,0,0,0
    db 0,0,0,1,2,1,2,1,0,0,0,0
    db 0,0,1,2,2,2,2,2,1,0,0,0
    db 0,0,1,2,2,1,2,2,1,0,0,0
    db 0,1,2,2,1,2,1,2,2,1,0,0
    db 0,1,2,1,2,1,2,1,2,1,0,0
    db 0,1,1,2,1,2,1,2,1,1,0,0
    db 1,2,2,2,2,2,2,2,2,2,1,0
    db 1,1,1,1,1,1,1,1,1,1,1,0
    db 0,0,0,0,0,0,0,0,0,0,0,0

gfx_dirty_valid:  db 0
gfx_dirty_x1:     dd 0
gfx_dirty_y1:     dd 0
gfx_dirty_x2:     dd 0
gfx_dirty_y2:     dd 0
gfx_dirty_blits:  dd 0
gfx_full_blits:   dd 0
gfx_dirty_pixels: dd 0
gfx_full_pixels:  dd 0
ui_cursor_shape:  db 0
boot_splash_done: db 0
