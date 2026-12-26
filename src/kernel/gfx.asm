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
    ret

; ----------------------------------------------------------------------------
; gfx_fill_rect: EAX=x, EBX=y, ECX=w, EDX=h, ESI=color (0x00RRGGBB)
; ----------------------------------------------------------------------------
gfx_fill_rect:
    pushad
    add ecx, eax
    add edx, ebx
    test eax, eax
    jge .cy1
    xor eax, eax
.cy1:
    test ebx, ebx
    jge .cx2
    xor ebx, ebx
.cx2:
    cmp ecx, [screen_w]
    jle .cy2
    mov ecx, [screen_w]
.cy2:
    cmp edx, [screen_h]
    jle .ok
    mov edx, [screen_h]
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

; EDI=0 (raised) or EDI=1 (sunken)
gfx_bevel_rect:
    pushad
    test edi, edi
    jnz .sunken
    mov esi, 0x00FFFFFF
    mov ebp, 0x00607078
    jmp .draw
.sunken:
    mov esi, 0x00607078
    mov ebp, 0x00FFFFFF
.draw:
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
    popad
    ret

; ----------------------------------------------------------------------------
; gfx_draw_char: EAX=x, EBX=y, CL=char, ESI=fg_color
; ----------------------------------------------------------------------------
gfx_draw_char:
    pushad
    cmp eax, [screen_w]
    jge .done
    cmp ebx, [screen_h]
    jge .done
    lea edx, [eax + 8]
    test edx, edx
    jle .done
    lea edx, [ebx + 16]
    test edx, edx
    jle .done

    movzx edx, cl
    shl edx, 4
    add edx, [font_addr]
    mov [char_x], eax
    mov [char_y], ebx
    mov [char_fg], esi
    mov [char_glyph], edx

    xor ecx, ecx
.row_loop:
    mov eax, [char_y]
    add eax, ecx
    test eax, eax
    jl .next_row
    cmp eax, [screen_h]
    jge .done

    mov edi, eax
    imul edi, [bb_pitch]
    add edi, BACKBUF_ADDR

    mov esi, [char_glyph]
    mov al, [esi + ecx]
    test al, al
    jz .next_row

    xor ebx, ebx
.col_loop:
    mov edx, [char_x]
    add edx, ebx
    test edx, edx
    jl .next_col
    cmp edx, [screen_w]
    jge .next_row
    test al, 0x80
    jz .next_col
    push eax
    mov eax, [char_fg]
    mov [edi + edx*4], eax
    pop eax
.next_col:
    shl al, 1
    inc ebx
    cmp ebx, 8
    jb .col_loop
.next_row:
    inc ecx
    cmp ecx, 16
    jb .row_loop
.done:
    popad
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

; ----------------------------------------------------------------------------
; Viewport Clipping & Styled Typography / ARGB Image Blitter (v0.9)
; ----------------------------------------------------------------------------
GFX_ST_BOLD     equ 1
GFX_ST_ITALIC   equ 2
GFX_ST_2X       equ 4
GFX_ST_CLIP     equ 8

; gfx_set_clip: EAX=x1, EBX=y1, ECX=x2, EDX=y2
gfx_set_clip:
    mov [gfx_clip_x1], eax
    mov [gfx_clip_y1], ebx
    mov [gfx_clip_x2], ecx
    mov [gfx_clip_y2], edx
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
; gfx_present_full: blit full cursor-free backbuffer then overlay cursor
; ----------------------------------------------------------------------------
gfx_present_full:
    pushad
    xor eax, eax
    xor ebx, ebx
    mov ecx, [screen_w]
    mov edx, [screen_h]
    mov esi, BACKBUF_ADDR
    mov edi, [bb_pitch]
    call gfx_present_rect
    call gfx_cursor_draw_fb
    mov eax, [mouse_x]
    mov [prev_cur_x], eax
    mov eax, [mouse_y]
    mov [prev_cur_y], eax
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

    mov esi, cursor_bitmap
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

gfx_clip_x1: dd 0
gfx_clip_y1: dd 0
gfx_clip_x2: dd 1024
gfx_clip_y2: dd 768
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

hex_chars:  db "0123456789ABCDEF"

; 16x24 ARGB cursor compositing buffer (1,536 bytes)
cur_patch:  times (16 * 24) dd 0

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
