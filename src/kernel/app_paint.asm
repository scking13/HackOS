; ============================================================================
; HackOS Kernel - Paintbrush App (Cyber 3.11 / Classic 3.11)
; ============================================================================
; Full 320x200 32-color indexed canvas with:
;   - 10 tools: Pen, Brush (pressure-sensitive), Eraser, Spray, Fill,
;               Eyedropper, Line, Rect, Ellipse/Circle, Text
;   - 4 brush sizes (1/3/5/9px), Outline/Solid shape toggle
;   - 2x zoom with pan D-pad + responsive 640x400 maximize mode
;   - Alignment grid overlay (non-destructive)
;   - 7-level undo/redo ring buffer (Ctrl+Z / Ctrl+Y)
;   - Clear, Horizontal Flip, Color Invert
;   - Standard 8-bit .BMP save & 8/24/32-bit .BMP load on HackFS
;   - Wacom stylus pressure gauge + eraser-tip auto-switch
; ============================================================================

PAINT_W         equ 320
PAINT_H         equ 200
PAINT_PIXELS    equ (PAINT_W * PAINT_H) ; 64,000 bytes
PAINT_CANV_X    equ 94
PAINT_CANV_Y    equ 34
PAINT_FN_MAX    equ 28
PAINT_TXT_MAX   equ 38

TOOL_PEN        equ 0
TOOL_BRUSH      equ 1
TOOL_ERAS       equ 2
TOOL_SPRAY      equ 3
TOOL_FILL       equ 4
TOOL_PICK       equ 5
TOOL_LINE       equ 6
TOOL_RECT       equ 7
TOOL_CIRC       equ 8
TOOL_TEXT       equ 9

; ----------------------------------------------------------------------------
; paint_init: initializes Paintbrush state, canvas, default filename
; ----------------------------------------------------------------------------
paint_init:
    pushad
    ; Clear canvas to white (palette index 4)
    mov edi, PAINT_BUF_ADDR
    mov eax, 0x04040404
    mov ecx, PAINT_PIXELS / 4
    rep stosd

    mov byte [paint_fg_idx], 0          ; black
    mov byte [paint_bg_idx], 4          ; white
    mov byte [paint_tool], TOOL_PEN
    mov byte [paint_size_idx], 1        ; 3px default
    mov byte [paint_fill_shape], 0      ; outline
    mov byte [paint_zoom], 0
    mov byte [paint_grid], 0
    mov dword [paint_pan_x], 0
    mov dword [paint_pan_y], 0
    mov byte [paint_active], 0
    mov byte [paint_btn_mode], 0
    mov byte [paint_fn_focus], 0
    mov byte [paint_text_active], 0
    mov dword [paint_text_len], 0
    mov byte [paint_text_buf], 0

    mov byte [paint_undo_pos], 0
    mov byte [paint_undo_cnt], 0
    mov byte [paint_redo_cnt], 0

    mov dword [paint_last_x], 0
    mov dword [paint_last_y], 0
    mov dword [paint_rng], 0x5A3C9E17

    ; Default filename: "art.bmp"
    mov esi, str_pt_def_fn
    mov edi, paint_fn_buf
    mov ecx, 7
    rep movsb
    mov byte [edi], 0
    mov dword [paint_fn_len], 7

    mov dword [paint_status_ptr], str_pt_ready
    popad
    ret

; ----------------------------------------------------------------------------
; Viewport Calculation & Coordinate Mapping
; ----------------------------------------------------------------------------
paint_calc_viewport:
    pushad
    mov esi, WIN_PAINT * WIN_STRUCT_SZ + win_table
    mov eax, [esi + WF_W]
    sub eax, WIN_FRAME * 2
    mov [paint_cli_w], eax
    mov ebx, [esi + WF_H]
    sub ebx, WIN_CLIENT_DY + WIN_FRAME
    mov [paint_cli_h], ebx

    ; Available space for canvas (reserves left sidebar + right panel + top/bottom bars)
    mov ecx, eax
    sub ecx, PAINT_CANV_X + 74
    mov edx, ebx
    sub edx, PAINT_CANV_Y + 70

    cmp ecx, 640
    jl .not_max
    cmp edx, 400
    jl .not_max
    ; Full 2x maximized view: entire 320x200 at 640x400
    mov byte [paint_disp_scale], 2
    mov dword [paint_vp_w], 640
    mov dword [paint_vp_h], 400
    mov dword [paint_pan_x], 0
    mov dword [paint_pan_y], 0
    jmp .done

.not_max:
    cmp byte [paint_zoom], 1
    jne .scale_1x
    mov byte [paint_disp_scale], 2
    mov dword [paint_vp_w], 320
    mov dword [paint_vp_h], 200
    ; Clamp pan offsets to [0..160], [0..100]
    cmp dword [paint_pan_x], 0
    jge .px_hi
    mov dword [paint_pan_x], 0
.px_hi:
    cmp dword [paint_pan_x], 160
    jle .py_lo
    mov dword [paint_pan_x], 160
.py_lo:
    cmp dword [paint_pan_y], 0
    jge .py_hi
    mov dword [paint_pan_y], 0
.py_hi:
    cmp dword [paint_pan_y], 100
    jle .done
    mov dword [paint_pan_y], 100
    jmp .done

.scale_1x:
    mov byte [paint_disp_scale], 1
    mov dword [paint_vp_w], 320
    mov dword [paint_vp_h], 200
    mov dword [paint_pan_x], 0
    mov dword [paint_pan_y], 0

.done:
    ; Right panel X = PAINT_CANV_X + vp_w + 8
    mov eax, PAINT_CANV_X
    add eax, [paint_vp_w]
    add eax, 8
    mov [paint_rx], eax
    ; Bottom palette Y = cli_h - 66
    mov eax, [paint_cli_h]
    sub eax, 66
    mov [paint_pal_y], eax
    popad
    ret

; paint_client_to_canvas: EAX=cx, EBX=cy -> CF=1 if inside viewport, EAX=px, EBX=py
paint_client_to_canvas:
    cmp eax, PAINT_CANV_X
    jl .out
    mov ecx, PAINT_CANV_X
    add ecx, [paint_vp_w]
    cmp eax, ecx
    jge .out
    cmp ebx, PAINT_CANV_Y
    jl .out
    mov ecx, PAINT_CANV_Y
    add ecx, [paint_vp_h]
    cmp ebx, ecx
    jge .out

    sub eax, PAINT_CANV_X
    sub ebx, PAINT_CANV_Y
    cmp byte [paint_disp_scale], 2
    jne .s1
    shr eax, 1
    shr ebx, 1
.s1:
    add eax, [paint_pan_x]
    add ebx, [paint_pan_y]
    cmp eax, PAINT_W
    jge .out
    cmp ebx, PAINT_H
    jge .out
    stc
    ret
.out:
    clc
    ret

; paint_client_to_canvas_clamped: EAX=cx, EBX=cy -> EAX=px[0..319], EBX=py[0..199]
paint_client_to_canvas_clamped:
    sub eax, PAINT_CANV_X
    sub ebx, PAINT_CANV_Y
    cmp byte [paint_disp_scale], 2
    jne .s1
    sar eax, 1
    sar ebx, 1
.s1:
    add eax, [paint_pan_x]
    add ebx, [paint_pan_y]
    test eax, eax
    jge .x_hi
    xor eax, eax
.x_hi:
    cmp eax, PAINT_W - 1
    jle .y_lo
    mov eax, PAINT_W - 1
.y_lo:
    test ebx, ebx
    jge .y_hi
    xor ebx, ebx
.y_hi:
    cmp ebx, PAINT_H - 1
    jle .ok
    mov ebx, PAINT_H - 1
.ok:
    ret

; ----------------------------------------------------------------------------
; Undo / Redo Ring Buffer (8 slots x 64 KB = 7 undo levels)
; ----------------------------------------------------------------------------
paint_push_undo:
    pushad
    movzx eax, byte [paint_undo_pos]
    inc eax
    and eax, 7
    mov [paint_undo_pos], al

    shl eax, 16
    lea edi, [PAINT_UNDO_ADDR + eax]
    mov esi, PAINT_BUF_ADDR
    mov ecx, PAINT_PIXELS / 4
    rep movsd

    cmp byte [paint_undo_cnt], 7
    jae .no_inc
    inc byte [paint_undo_cnt]
.no_inc:
    mov byte [paint_redo_cnt], 0
    popad
    ret

paint_restore_undo_top:
    pushad
    movzx eax, byte [paint_undo_pos]
    shl eax, 16
    lea esi, [PAINT_UNDO_ADDR + eax]
    mov edi, PAINT_BUF_ADDR
    mov ecx, PAINT_PIXELS / 4
    rep movsd
    popad
    ret

paint_cancel_undo:
    pushad
    cmp byte [paint_undo_cnt], 0
    je .done
    call paint_restore_undo_top
    movzx eax, byte [paint_undo_pos]
    dec eax
    and eax, 7
    mov [paint_undo_pos], al
    dec byte [paint_undo_cnt]
.done:
    popad
    ret

paint_do_undo:
    pushad
    cmp byte [paint_text_active], 1
    jne .no_txt
    mov byte [paint_text_active], 0
    call paint_restore_undo_top
    movzx eax, byte [paint_undo_pos]
    dec eax
    and eax, 7
    mov [paint_undo_pos], al
    cmp byte [paint_undo_cnt], 0
    je .u_t_d
    dec byte [paint_undo_cnt]
.u_t_d:
    mov dword [paint_status_ptr], str_pt_undo
    mov byte [gui_full_dirty], 1
    popad
    ret
.no_txt:
    cmp byte [paint_undo_cnt], 0
    je .empty
    ; Save current canvas to (pos + 1) & 7 for Redo
    movzx eax, byte [paint_undo_pos]
    mov ebx, eax
    inc ebx
    and ebx, 7
    shl ebx, 16
    lea edi, [PAINT_UNDO_ADDR + ebx]
    mov esi, PAINT_BUF_ADDR
    mov ecx, PAINT_PIXELS / 4
    rep movsd

    ; Restore from pos
    shl eax, 16
    lea esi, [PAINT_UNDO_ADDR + eax]
    mov edi, PAINT_BUF_ADDR
    mov ecx, PAINT_PIXELS / 4
    rep movsd

    movzx eax, byte [paint_undo_pos]
    dec eax
    and eax, 7
    mov [paint_undo_pos], al
    dec byte [paint_undo_cnt]
    inc byte [paint_redo_cnt]
    mov dword [paint_status_ptr], str_pt_undo
    mov byte [gui_full_dirty], 1
    popad
    ret
.empty:
    mov dword [paint_status_ptr], str_pt_no_undo
    mov byte [gui_full_dirty], 1
    popad
    ret

; paint_redo_exec: advances pos, saves current to slot[pos], restores slot[pos+1]
paint_redo_exec:
    pushad
    cmp byte [paint_redo_cnt], 0
    je .empty
    movzx eax, byte [paint_undo_pos]
    inc eax
    and eax, 7
    mov [paint_undo_pos], al
    mov ebx, eax
    shl ebx, 16
    lea edi, [PAINT_UNDO_ADDR + ebx]
    mov esi, PAINT_BUF_ADDR
    mov ecx, PAINT_PIXELS / 4
    rep movsd

    movzx eax, byte [paint_undo_pos]
    inc eax
    and eax, 7
    shl eax, 16
    lea esi, [PAINT_UNDO_ADDR + eax]
    mov edi, PAINT_BUF_ADDR
    mov ecx, PAINT_PIXELS / 4
    rep movsd

    dec byte [paint_redo_cnt]
    inc byte [paint_undo_cnt]
    mov dword [paint_status_ptr], str_pt_redo
    mov byte [gui_full_dirty], 1
    popad
    ret
.empty:
    mov dword [paint_status_ptr], str_pt_no_redo
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; Effective Color & Size Helpers
; ----------------------------------------------------------------------------
; Returns active color index in AL
paint_effective_color:
    cmp byte [paint_btn_mode], 2
    je .bg
    cmp byte [pen_eraser], 1
    je .bg
    cmp byte [paint_tool], TOOL_ERAS
    je .bg
    mov al, [paint_fg_idx]
    ret
.bg:
    mov al, [paint_bg_idx]
    ret

; Returns active brush size in ECX
paint_effective_size:
    push eax
    movzx eax, byte [paint_size_idx]
    and eax, 3
    movzx ecx, byte [paint_sizes + eax]
    cmp byte [paint_tool], TOOL_ERAS
    jne .chk_pen
    shl ecx, 1
    cmp ecx, 4
    jae .ok
    mov ecx, 4
    jmp .ok
.chk_pen:
    cmp byte [paint_tool], TOOL_BRUSH
    jne .ok
    cmp byte [pen_in_prox], 1
    jne .ok
    mov eax, [pen_pressure]
    shr eax, 5                          ; 0..7 extra px
    add ecx, eax
    cmp ecx, 13
    jbe .ok
    mov ecx, 13
.ok:
    pop eax
    ret

; ----------------------------------------------------------------------------
; Rasterizers (Strictly Bounds-Checked to 0 <= x < 320, 0 <= y < 200)
; ----------------------------------------------------------------------------
; paint_put_px: EAX=x, EBX=y, DL=col
paint_put_px:
    cmp eax, PAINT_W
    jae .done
    cmp ebx, PAINT_H
    jae .done
    push edi
    mov edi, ebx
    imul edi, PAINT_W
    add edi, eax
    mov [PAINT_BUF_ADDR + edi], dl
    pop edi
.done:
    ret

; paint_stamp: EAX=cx, EBX=cy, ECX=size, DL=col, DH=round_flag (1=round, 0=square)
paint_stamp:
    pushad
    cmp ecx, 1
    ja .multi
    call paint_put_px
    popad
    ret
.multi:
    mov [pt_st_cx], eax
    mov [pt_st_cy], ebx
    mov [pt_st_col], dl
    mov [pt_st_rnd], dh
    mov esi, ecx
    shr esi, 1                          ; r = size >> 1
    mov [pt_st_r], esi
    mov edi, esi
    imul edi, edi
    mov ebp, esi
    shr ebp, 1
    add edi, ebp                        ; r2_lim = r*r + (r>>1)
    mov [pt_st_r2], edi

    mov ebp, esi
    neg ebp                             ; dy = -r
.yl:
    cmp ebp, [pt_st_r]
    jg .done
    mov ecx, [pt_st_r]
    neg ecx                             ; dx = -r
.xl:
    cmp ecx, [pt_st_r]
    jg .yn
    cmp byte [pt_st_rnd], 0
    je .plot
    mov eax, ecx
    imul eax, eax
    mov ebx, ebp
    imul ebx, ebx
    add eax, ebx
    cmp eax, [pt_st_r2]
    jg .xn
.plot:
    mov eax, [pt_st_cx]
    add eax, ecx
    mov ebx, [pt_st_cy]
    add ebx, ebp
    mov dl, [pt_st_col]
    call paint_put_px
.xn:
    inc ecx
    jmp .xl
.yn:
    inc ebp
    jmp .yl
.done:
    popad
    ret

; paint_draw_line: x0=[pt_x0], y0=[pt_y0], x1=[pt_x1], y1=[pt_y1],
;                  ECX=size, DL=col, DH=round_flag
paint_draw_line:
    pushad
    mov [pt_ln_sz], ecx
    mov [pt_ln_col], dl
    mov [pt_ln_rnd], dh

    mov esi, [pt_x0]
    mov edi, [pt_y0]
    mov eax, [pt_x1]
    sub eax, esi
    mov dword [pt_ln_sx], 1
    jns .dx_pos
    neg eax
    mov dword [pt_ln_sx], -1
.dx_pos:
    mov [pt_ln_dx], eax

    mov ebx, [pt_y1]
    sub ebx, edi
    mov dword [pt_ln_sy], 1
    jns .dy_pos
    neg ebx
    mov dword [pt_ln_sy], -1
.dy_pos:
    mov [pt_ln_dy], ebx

    mov ebp, eax
    sub ebp, ebx                        ; err = dx - dy
.loop:
    mov eax, esi
    mov ebx, edi
    mov ecx, [pt_ln_sz]
    mov dl, [pt_ln_col]
    mov dh, [pt_ln_rnd]
    call paint_stamp

    cmp esi, [pt_x1]
    jne .step
    cmp edi, [pt_y1]
    je .done
.step:
    mov eax, ebp
    shl eax, 1                          ; e2 = err * 2
    mov ebx, [pt_ln_dy]
    neg ebx
    cmp eax, ebx
    jle .chk_y
    sub ebp, [pt_ln_dy]
    add esi, [pt_ln_sx]
.chk_y:
    cmp eax, [pt_ln_dx]
    jge .loop
    add ebp, [pt_ln_dx]
    add edi, [pt_ln_sy]
    jmp .loop
.done:
    popad
    ret

; paint_hline_canv: EAX=x0, EBX=x1, ECX=y, DL=col
paint_hline_canv:
    pushad
    cmp ecx, PAINT_H
    jae .done
    cmp eax, ebx
    jle .ord
    xchg eax, ebx
.ord:
    test eax, eax
    jge .x0_ok
    xor eax, eax
.x0_ok:
    cmp ebx, PAINT_W - 1
    jle .x1_ok
    mov ebx, PAINT_W - 1
.x1_ok:
    cmp eax, ebx
    jg .done
    mov edi, ecx
    imul edi, PAINT_W
    add edi, eax
    add edi, PAINT_BUF_ADDR
    mov ecx, ebx
    sub ecx, eax
    inc ecx
    mov al, dl
    rep stosb
.done:
    popad
    ret

; paint_do_rect: x0=[pt_x0], y0=[pt_y0], x1=[pt_x1], y1=[pt_y1],
;                ECX=size, DL=col, [paint_fill_shape]
paint_do_rect:
    pushad
    mov [pt_ln_sz], ecx
    mov [pt_ln_col], dl
    mov eax, [pt_x0]
    mov ebx, [pt_x1]
    cmp eax, ebx
    jle .x_ok
    xchg eax, ebx
.x_ok:
    mov ecx, [pt_y0]
    mov edx, [pt_y1]
    cmp ecx, edx
    jle .y_ok
    xchg ecx, edx
.y_ok:
    cmp byte [paint_fill_shape], 1
    jne .outline
    ; Solid filled rect
.fy:
    cmp ecx, edx
    jg .done
    push edx
    mov dl, [pt_ln_col]
    call paint_hline_canv
    pop edx
    inc ecx
    jmp .fy

.outline:
    ; Save normalized bounds
    mov [pt_rx0], eax
    mov [pt_rx1], ebx
    mov [pt_ry0], ecx
    mov [pt_ry1], edx
    movzx esi, byte [pt_ln_col]
    mov edi, [pt_ln_sz]
    xor dh, dh                          ; square nib

    ; Top edge
    mov eax, [pt_rx0]
    mov [pt_x0], eax
    mov eax, [pt_rx1]
    mov [pt_x1], eax
    mov eax, [pt_ry0]
    mov [pt_y0], eax
    mov [pt_y1], eax
    mov ecx, edi
    mov edx, esi
    xor dh, dh
    call paint_draw_line
    ; Bottom edge
    mov eax, [pt_ry1]
    mov [pt_y0], eax
    mov [pt_y1], eax
    mov ecx, edi
    mov edx, esi
    xor dh, dh
    call paint_draw_line
    ; Left edge
    mov eax, [pt_rx0]
    mov [pt_x0], eax
    mov [pt_x1], eax
    mov eax, [pt_ry0]
    mov [pt_y0], eax
    mov eax, [pt_ry1]
    mov [pt_y1], eax
    mov ecx, edi
    mov edx, esi
    xor dh, dh
    call paint_draw_line
    ; Right edge
    mov eax, [pt_rx1]
    mov [pt_x0], eax
    mov [pt_x1], eax
    mov ecx, edi
    mov edx, esi
    xor dh, dh
    call paint_draw_line
.done:
    popad
    ret

; Helper: plots 4 symmetric ellipse points or 2 filled spans
paint_ellipse_plot4:
    pushad
    cmp byte [paint_fill_shape], 1
    jne .outline
    ; Upper span: (cx - x .. cx + x) at (cy - y)
    mov eax, [pt_el_cx]
    sub eax, [pt_el_x]
    mov ebx, [pt_el_cx]
    add ebx, [pt_el_x]
    mov ecx, [pt_el_cy]
    sub ecx, [pt_el_y]
    mov dl, [pt_ln_col]
    call paint_hline_canv
    ; Lower span: (cx - x .. cx + x) at (cy + y)
    mov ecx, [pt_el_cy]
    add ecx, [pt_el_y]
    call paint_hline_canv
    popad
    ret
.outline:
    mov ecx, [pt_ln_sz]
    mov dl, [pt_ln_col]
    mov dh, 1
    mov eax, [pt_el_cx]
    add eax, [pt_el_x]
    mov ebx, [pt_el_cy]
    add ebx, [pt_el_y]
    call paint_stamp
    mov eax, [pt_el_cx]
    sub eax, [pt_el_x]
    mov ebx, [pt_el_cy]
    add ebx, [pt_el_y]
    call paint_stamp
    mov eax, [pt_el_cx]
    add eax, [pt_el_x]
    mov ebx, [pt_el_cy]
    sub ebx, [pt_el_y]
    call paint_stamp
    mov eax, [pt_el_cx]
    sub eax, [pt_el_x]
    mov ebx, [pt_el_cy]
    sub ebx, [pt_el_y]
    call paint_stamp
    popad
    ret

; paint_do_ellipse: bounding box [pt_x0,pt_y0]..[pt_x1,pt_y1], ECX=size, DL=col
; Uses 64-bit safe FPU-free integer midpoint ellipse (all terms <= 1.03e9 < 2^31)
paint_do_ellipse:
    pushad
    mov [pt_ln_sz], ecx
    mov [pt_ln_col], dl

    mov eax, [pt_x0]
    mov ebx, [pt_x1]
    cmp eax, ebx
    jle .ox
    xchg eax, ebx
.ox:
    mov ecx, [pt_y0]
    mov edx, [pt_y1]
    cmp ecx, edx
    jle .oy
    xchg ecx, edx
.oy:
    mov esi, ebx
    sub esi, eax
    shr esi, 1                          ; rx = (x1 - x0) / 2
    mov edi, edx
    sub edi, ecx
    shr edi, 1                          ; ry = (y1 - y0) / 2

    test esi, esi
    jz .fallback
    test edi, edi
    jz .fallback

    add eax, esi
    mov [pt_el_cx], eax                 ; cx = x0 + rx
    add ecx, edi
    mov [pt_el_cy], ecx                 ; cy = y0 + ry
    mov [pt_el_rx], esi
    mov [pt_el_ry], edi

    ; rx2 = rx*rx, ry2 = ry*ry
    mov eax, esi
    imul eax, eax
    mov [pt_el_rx2], eax
    mov ebx, edi
    imul ebx, ebx
    mov [pt_el_ry2], ebx

    ; Start at (0, ry)
    mov dword [pt_el_x], 0
    mov [pt_el_y], edi

    ; dx = 0, dy = 2 * rx2 * y
    mov dword [pt_el_dx], 0
    mov eax, [pt_el_rx2]
    imul eax, edi
    shl eax, 1
    mov [pt_el_dy], eax

    ; Region 1: d1 = ry2 - rx2*ry + rx2/4
    mov eax, [pt_el_rx2]
    imul eax, edi
    mov ebx, [pt_el_ry2]
    sub ebx, eax
    mov eax, [pt_el_rx2]
    shr eax, 2
    add ebx, eax
    mov [pt_el_d], ebx

.reg1:
    mov eax, [pt_el_dx]
    cmp eax, [pt_el_dy]
    jge .reg2_init
    call paint_ellipse_plot4
    inc dword [pt_el_x]
    mov eax, [pt_el_ry2]
    shl eax, 1
    add [pt_el_dx], eax
    cmp dword [pt_el_d], 0
    jge .r1_ge
    mov eax, [pt_el_dx]
    add eax, [pt_el_ry2]
    add [pt_el_d], eax
    jmp .reg1
.r1_ge:
    dec dword [pt_el_y]
    mov eax, [pt_el_rx2]
    shl eax, 1
    sub [pt_el_dy], eax
    mov eax, [pt_el_dx]
    sub eax, [pt_el_dy]
    add eax, [pt_el_ry2]
    add [pt_el_d], eax
    jmp .reg1

.reg2_init:
    ; Use simple integer midpoint evaluation for Region 2 (always accurate & overflow-safe)
    ; d2 ≈ ry2*(x*x + x) + rx2*(y-1)^2 - rx2*ry2
    mov eax, [pt_el_x]
    mov ebx, eax
    imul ebx, eax
    add ebx, eax
    imul ebx, [pt_el_ry2]
    mov eax, [pt_el_y]
    dec eax
    imul eax, eax
    imul eax, [pt_el_rx2]
    add ebx, eax
    mov eax, [pt_el_rx2]
    imul eax, [pt_el_ry2]
    sub ebx, eax
    mov [pt_el_d], ebx

.reg2:
    cmp dword [pt_el_y], 0
    jl .done
    call paint_ellipse_plot4
    dec dword [pt_el_y]
    mov eax, [pt_el_rx2]
    shl eax, 1
    sub [pt_el_dy], eax
    cmp dword [pt_el_d], 0
    jle .r2_le
    mov eax, [pt_el_rx2]
    sub eax, [pt_el_dy]
    add [pt_el_d], eax
    jmp .reg2
.r2_le:
    inc dword [pt_el_x]
    mov eax, [pt_el_ry2]
    shl eax, 1
    add [pt_el_dx], eax
    mov eax, [pt_el_dx]
    sub eax, [pt_el_dy]
    add eax, [pt_el_rx2]
    add [pt_el_d], eax
    jmp .reg2

.fallback:
    mov ecx, [pt_ln_sz]
    mov dl, [pt_ln_col]
    call paint_do_rect
.done:
    popad
    ret

; paint_constrain_square: constrains ([pt_x1], [pt_y1]) to square relative to ([pt_x0], [pt_y0])
paint_constrain_square:
    pushad
    mov eax, [pt_x1]
    sub eax, [pt_x0]
    mov ebx, [pt_y1]
    sub ebx, [pt_y0]
    mov ecx, eax
    test ecx, ecx
    jns .ax
    neg ecx
.ax:
    mov edx, ebx
    test edx, edx
    jns .ay
    neg edx
.ay:
    cmp ecx, edx
    jge .use_x
    mov ecx, edx
.use_x:
    ; Apply sign of dx
    test eax, eax
    jns .sx_p
    neg ecx
.sx_p:
    mov eax, [pt_x0]
    add eax, ecx
    mov [pt_x1], eax
    ; Restore |size| for y
    test ecx, ecx
    jns .sy_abs
    neg ecx
.sy_abs:
    test ebx, ebx
    jns .sy_p
    neg ecx
.sy_p:
    mov ebx, [pt_y0]
    add ebx, ecx
    mov [pt_y1], ebx
    popad
    ret

; paint_snap_line: snaps line to H, V, or 45-degree diagonal when Shift held
paint_snap_line:
    pushad
    mov eax, [pt_x1]
    sub eax, [pt_x0]
    mov ebx, [pt_y1]
    sub ebx, [pt_y0]
    mov ecx, eax
    test ecx, ecx
    jns .ax
    neg ecx
.ax:
    mov edx, ebx
    test edx, edx
    jns .ay
    neg edx
.ay:
    ; If dy*2 < dx -> horizontal
    mov esi, edx
    shl esi, 1
    cmp esi, ecx
    jge .chk_v
    mov eax, [pt_y0]
    mov [pt_y1], eax
    popad
    ret
.chk_v:
    ; If dx*2 < dy -> vertical
    mov esi, ecx
    shl esi, 1
    cmp esi, edx
    jge .diag
    mov eax, [pt_x0]
    mov [pt_x1], eax
    popad
    ret
.diag:
    popad
    jmp paint_constrain_square

; paint_do_spray: sprays 14 random dots in radius (size + 5) around (EAX, EBX)
paint_do_spray:
    pushad
    mov [pt_st_cx], eax
    mov [pt_st_cy], ebx
    call paint_effective_color
    mov [pt_st_col], al
    call paint_effective_size
    add ecx, 5                          ; radius
    mov [pt_st_r], ecx
    mov eax, ecx
    imul eax, eax
    mov [pt_st_r2], eax
    mov ebp, ecx
    shl ebp, 1
    inc ebp                             ; diameter = 2*r + 1

    mov esi, 14
.dot:
    ; xorshift32 PRNG mixed with pit_ticks
    mov eax, [paint_rng]
    xor eax, [pit_ticks]
    mov ebx, eax
    shl ebx, 13
    xor eax, ebx
    mov ebx, eax
    shr ebx, 17
    xor eax, ebx
    mov ebx, eax
    shl ebx, 5
    xor eax, ebx
    test eax, eax
    jnz .rng_ok
    mov eax, 0x13579BDF
.rng_ok:
    mov [paint_rng], eax

    xor edx, edx
    div ebp
    sub edx, [pt_st_r]
    mov ecx, edx                        ; rx

    mov eax, [paint_rng]
    ror eax, 11
    xor eax, 0x9E3779B9
    mov [paint_rng], eax
    xor edx, edx
    div ebp
    sub edx, [pt_st_r]                  ; ry

    mov eax, ecx
    imul eax, eax
    mov ebx, edx
    imul ebx, ebx
    add eax, ebx
    cmp eax, [pt_st_r2]
    jg .next

    mov eax, [pt_st_cx]
    add eax, ecx
    mov ebx, [pt_st_cy]
    add ebx, edx
    mov dl, [pt_st_col]
    call paint_put_px
.next:
    dec esi
    jnz .dot
    popad
    ret

; paint_flood_fill: non-recursive scanline flood fill at (EAX=x, EBX=y, DL=fill_col)
paint_flood_fill:
    pushad
    cmp eax, PAINT_W
    jae .done
    cmp ebx, PAINT_H
    jae .done
    mov [pt_ff_new], dl
    mov edi, ebx
    imul edi, PAINT_W
    add edi, eax
    mov cl, [PAINT_BUF_ADDR + edi]
    cmp cl, dl
    je .done                            ; same color: no-op, don't push undo!
    mov [pt_ff_old], cl

    call paint_push_undo

    ; Push seed onto PAINT_FILL_STACK (each entry = dw x, dw y)
    xor ebp, ebp                        ; sp = 0
    mov [PAINT_FILL_STACK + 0], ax
    mov [PAINT_FILL_STACK + 2], bx
    inc ebp

.pop_loop:
    test ebp, ebp
    jz .ok
    dec ebp
    movzx eax, word [PAINT_FILL_STACK + ebp*4 + 0]
    movzx ebx, word [PAINT_FILL_STACK + ebp*4 + 2]

    ; Verify pixel still equals old color
    mov edi, ebx
    imul edi, PAINT_W
    add edi, eax
    mov cl, [PAINT_BUF_ADDR + edi]
    cmp cl, [pt_ff_old]
    jne .pop_loop

    ; Walk left to span start
    mov esi, eax                        ; x_left
.wl:
    test esi, esi
    jz .wl_d
    dec edi
    cmp byte [PAINT_BUF_ADDR + edi], cl
    jne .wl_fix
    dec esi
    jmp .wl
.wl_fix:
    inc edi
.wl_d:
    ; Fill rightwards across span while pushing seeds above & below
    mov byte [pt_ff_abv], 0
    mov byte [pt_ff_bel], 0
    mov ch, [pt_ff_new]
.wr:
    cmp esi, PAINT_W
    jae .pop_loop
    cmp byte [PAINT_BUF_ADDR + edi], cl
    jne .pop_loop
    mov [PAINT_BUF_ADDR + edi], ch

    ; Check pixel above (ebx - 1)
    test ebx, ebx
    jz .chk_bel
    cmp byte [PAINT_BUF_ADDR + edi - PAINT_W], cl
    jne .abv_off
    cmp byte [pt_ff_abv], 0
    jne .chk_bel
    cmp ebp, 16380
    jae .chk_bel
    mov [PAINT_FILL_STACK + ebp*4 + 0], si
    mov dx, bx
    dec dx
    mov [PAINT_FILL_STACK + ebp*4 + 2], dx
    inc ebp
    mov byte [pt_ff_abv], 1
    jmp .chk_bel
.abv_off:
    mov byte [pt_ff_abv], 0

.chk_bel:
    cmp ebx, PAINT_H - 1
    jae .wr_nx
    cmp byte [PAINT_BUF_ADDR + edi + PAINT_W], cl
    jne .bel_off
    cmp byte [pt_ff_bel], 0
    jne .wr_nx
    cmp ebp, 16380
    jae .wr_nx
    mov [PAINT_FILL_STACK + ebp*4 + 0], si
    mov dx, bx
    inc dx
    mov [PAINT_FILL_STACK + ebp*4 + 2], dx
    inc ebp
    mov byte [pt_ff_bel], 1
    jmp .wr_nx
.bel_off:
    mov byte [pt_ff_bel], 0

.wr_nx:
    inc esi
    inc edi
    jmp .wr

.ok:
    mov dword [paint_status_ptr], str_pt_filled
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; paint_render_text: restores undo top and stamps paint_text_buf onto canvas
paint_render_text:
    pushad
    call paint_restore_undo_top
    mov esi, paint_text_buf
    mov ebp, [paint_text_x]
.ch_loop:
    movzx eax, byte [esi]
    test al, al
    jz .done
    shl eax, 4
    add eax, [font_addr]
    mov [pt_tx_glyph], eax
    mov dl, [paint_fg_idx]

    xor ecx, ecx                        ; row 0..15
.row:
    mov eax, [pt_tx_glyph]
    mov bh, [eax + ecx]
    test bh, bh
    jz .nr
    xor edi, edi                        ; col 0..7
.col:
    test bh, 0x80
    jz .nc
    push ebx
    mov eax, ebp
    add eax, edi
    mov ebx, [paint_text_y]
    add ebx, ecx
    call paint_put_px
    pop ebx
.nc:
    shl bh, 1
    inc edi
    cmp edi, 8
    jb .col
.nr:
    inc ecx
    cmp ecx, 16
    jb .row

    add ebp, 8
    inc esi
    jmp .ch_loop
.done:
    popad
    ret

paint_commit_text:
    cmp byte [paint_text_active], 1
    jne .done
    cmp dword [paint_text_len], 0
    jne .keep
    call paint_cancel_undo
    jmp .clr
.keep:
    call paint_render_text
.clr:
    mov byte [paint_text_active], 0
    mov dword [paint_text_len], 0
    mov byte [paint_text_buf], 0
    mov dword [paint_status_ptr], str_pt_ready
    mov byte [gui_full_dirty], 1
.done:
    ret

; ----------------------------------------------------------------------------
; Canvas Actions: Clear, Flip, Invert
; ----------------------------------------------------------------------------
paint_action_clear:
    pushad
    call paint_commit_text
    call paint_push_undo
    mov edi, PAINT_BUF_ADDR
    mov al, [paint_bg_idx]
    mov ecx, PAINT_PIXELS
    rep stosb
    mov dword [paint_status_ptr], str_pt_cleared
    mov byte [gui_full_dirty], 1
    popad
    ret

paint_action_flip:
    pushad
    call paint_commit_text
    call paint_push_undo
    xor ecx, ecx                        ; row 0..199
.row:
    mov esi, ecx
    imul esi, PAINT_W
    add esi, PAINT_BUF_ADDR
    lea edi, [esi + PAINT_W - 1]
    mov edx, PAINT_W / 2
.col:
    mov al, [esi]
    mov ah, [edi]
    mov [esi], ah
    mov [edi], al
    inc esi
    dec edi
    dec edx
    jnz .col
    inc ecx
    cmp ecx, PAINT_H
    jb .row
    mov dword [paint_status_ptr], str_pt_flipped
    mov byte [gui_full_dirty], 1
    popad
    ret

paint_action_invert:
    pushad
    call paint_commit_text
    call paint_push_undo
    ; Build 32-byte inverted palette LUT
    xor ecx, ecx
.blut:
    mov eax, [paint_palette + ecx*4]
    xor eax, 0x00FFFFFF
    call paint_nearest_color
    mov [paint_bmp_lut + ecx], al
    inc ecx
    cmp ecx, 32
    jb .blut
    ; Remap canvas
    mov esi, PAINT_BUF_ADDR
    mov ecx, PAINT_PIXELS
.mp:
    movzx eax, byte [esi]
    and eax, 31
    mov al, [paint_bmp_lut + eax]
    mov [esi], al
    inc esi
    dec ecx
    jnz .mp
    mov dword [paint_status_ptr], str_pt_inverted
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; Nearest Color Quantizer (EAX=0x00RRGGBB -> AL=0..31)
; ----------------------------------------------------------------------------
paint_nearest_color:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp
    mov [pt_nc_rgb], eax
    mov dword [pt_nc_best_d], 0x7FFFFFFF
    xor ebp, ebp                        ; best index
    xor ecx, ecx
.loop:
    mov edx, [paint_palette + ecx*4]
    ; R diff
    mov eax, [pt_nc_rgb]
    shr eax, 16
    and eax, 0xFF
    mov ebx, edx
    shr ebx, 16
    and ebx, 0xFF
    sub eax, ebx
    imul eax, eax
    mov esi, eax
    ; G diff
    mov eax, [pt_nc_rgb]
    shr eax, 8
    and eax, 0xFF
    mov ebx, edx
    shr ebx, 8
    and ebx, 0xFF
    sub eax, ebx
    imul eax, eax
    add esi, eax
    ; B diff
    mov eax, [pt_nc_rgb]
    and eax, 0xFF
    mov ebx, edx
    and ebx, 0xFF
    sub eax, ebx
    imul eax, eax
    add esi, eax

    cmp esi, [pt_nc_best_d]
    jae .nx
    mov [pt_nc_best_d], esi
    mov ebp, ecx
    test esi, esi
    jz .exact
.nx:
    inc ecx
    cmp ecx, 32
    jb .loop
.exact:
    mov eax, ebp
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; Standard 8-bit BMP Save & 8/24/32-bit BMP Load (HackFS)
; ----------------------------------------------------------------------------
paint_save_file:
    pushad
    call paint_commit_text
    cmp byte [fs_mounted], 1
    jne .nofs
    cmp dword [paint_fn_len], 0
    jne .fn_ok
    mov esi, str_pt_def_fn
    mov edi, paint_fn_buf
    mov ecx, 7
    rep movsb
    mov byte [edi], 0
    mov dword [paint_fn_len], 7
.fn_ok:
    ; Zero header + 256-entry palette (1078 bytes)
    mov edi, PAINT_BMP_BUF
    xor eax, eax
    mov ecx, 1080 / 4
    rep stosd

    ; BITMAPFILEHEADER (14 bytes)
    mov edi, PAINT_BMP_BUF
    mov word  [edi + 0], "BM"
    mov dword [edi + 2], 65078          ; 1078 + 64000
    mov dword [edi + 10], 1078          ; bfOffBits

    ; BITMAPINFOHEADER (40 bytes)
    mov dword [edi + 14], 40            ; biSize
    mov dword [edi + 18], PAINT_W       ; 320
    mov dword [edi + 22], PAINT_H       ; 200 (bottom-up)
    mov word  [edi + 26], 1             ; biPlanes
    mov word  [edi + 28], 8             ; biBitCount
    mov dword [edi + 30], 0             ; BI_RGB
    mov dword [edi + 34], PAINT_PIXELS  ; biSizeImage
    mov dword [edi + 38], 2835          ; 72 dpi
    mov dword [edi + 42], 2835
    mov dword [edi + 46], 0
    mov dword [edi + 50], 32

    ; Copy 32-color palette (x86 LE 0x00RRGGBB == BMP BGRA!)
    mov esi, paint_palette
    lea edi, [PAINT_BMP_BUF + 54]
    mov ecx, 32
    rep movsd

    ; Write rows bottom-up (199 down to 0)
    lea edi, [PAINT_BMP_BUF + 1078]
    mov edx, PAINT_H - 1
.srow:
    mov esi, edx
    imul esi, PAINT_W
    add esi, PAINT_BUF_ADDR
    mov ecx, PAINT_W / 4
    rep movsd
    dec edx
    jns .srow

    mov esi, paint_fn_buf
    mov edx, PAINT_BMP_BUF
    mov ecx, 65078
    mov bl, 1
    call fs_write_file
    jnc .werr
    mov dword [paint_status_ptr], str_pt_saved
    mov byte [gui_full_dirty], 1
    popad
    ret
.nofs:
    mov dword [paint_status_ptr], str_pt_nofs
    mov byte [gui_full_dirty], 1
    popad
    ret
.werr:
    mov dword [paint_status_ptr], str_pt_save_err
    mov byte [gui_full_dirty], 1
    popad
    ret

; paint_load_named: ESI = NUL-terminated filename
paint_load_named:
    pushad
    mov edi, paint_fn_buf
    xor ecx, ecx
.cp:
    lodsb
    test al, al
    jz .cpd
    cmp ecx, PAINT_FN_MAX
    jae .cpd
    mov [edi], al
    inc edi
    inc ecx
    jmp .cp
.cpd:
    mov byte [edi], 0
    mov [paint_fn_len], ecx
    call paint_load_file
    popad
    ret

; paint_load_bmp_mem: EAX = len of BMP in PAINT_BMP_BUF, ESI = optional filename ptr (or 0)
paint_load_bmp_mem:
    pushad
    push esi
    push eax
    call paint_commit_text
    pop eax
    pop esi
    test esi, esi
    jz .plm_chk
    push eax
    mov edi, paint_fn_buf
    xor ecx, ecx
.plm_cp:
    lodsb
    test al, al
    jz .plm_cpd
    cmp ecx, PAINT_FN_MAX
    jae .plm_cpd
    mov [edi], al
    inc edi
    inc ecx
    jmp .plm_cp
.plm_cpd:
    mov byte [edi], 0
    mov [paint_fn_len], ecx
    pop eax
.plm_chk:
    cmp eax, 54
    jb paint_load_file.bad
    jmp paint_load_file.have_bmp

paint_load_file:
    pushad
    call paint_commit_text
    cmp byte [fs_mounted], 1
    jne .nofs
    cmp dword [paint_fn_len], 0
    je .bad

    mov esi, paint_fn_buf
    mov edi, PAINT_BMP_BUF
    mov ecx, 65536
    call fs_read_file
    jnc .notfound
    cmp eax, 54
    jb .bad
.have_bmp:
    mov [pt_ld_len], eax

    ; Validate BMP header
    mov esi, PAINT_BMP_BUF
    cmp word [esi + 0], "BM"
    jne .bad
    cmp dword [esi + 30], 0             ; BI_RGB uncompressed
    jne .bad
    mov eax, [esi + 10]                 ; bfOffBits
    mov [pt_ld_off], eax
    mov eax, [esi + 18]                 ; biWidth
    mov ebx, [esi + 22]                 ; biHeight
    movzx edx, word [esi + 28]          ; biBitCount
    mov [pt_ld_bpp], edx
    cmp edx, 8
    je .bpp_ok
    cmp edx, 24
    je .bpp_ok
    cmp edx, 32
    je .bpp_ok
    jmp .bad
.bpp_ok:
    test eax, eax
    jle .bad
    test ebx, ebx
    jz .bad
    mov byte [pt_ld_td], 0
    jns .h_ok
    neg ebx
    mov byte [pt_ld_td], 1
.h_ok:
    mov [pt_ld_w], eax
    mov [pt_ld_h], ebx

    ; Stride padded to 4 bytes
    mov ecx, edx
    shr ecx, 3
    imul eax, ecx
    add eax, 3
    and eax, ~3
    mov [pt_ld_stride], eax

    ; For 8-bit BMP, build 256-entry LUT -> paint_palette
    cmp dword [pt_ld_bpp], 8
    jne .lut_done
    mov ecx, [pt_ld_off]
    sub ecx, 54
    shr ecx, 2                          ; palette entry count
    cmp ecx, 256
    jbe .pc_ok
    mov ecx, 256
.pc_ok:
    mov [pt_ld_pcnt], ecx
    xor ebx, ebx
.blut:
    cmp ebx, 256
    jae .lut_done
    cmp ebx, [pt_ld_pcnt]
    jae .lut_zero
    mov eax, [PAINT_BMP_BUF + 54 + ebx*4]
    and eax, 0x00FFFFFF
    call paint_nearest_color
    mov [paint_bmp_lut + ebx], al
    jmp .bl_n
.lut_zero:
    mov byte [paint_bmp_lut + ebx], 0
.bl_n:
    inc ebx
    jmp .blut
.lut_done:

    call paint_push_undo
    ; Clear canvas to bg
    mov edi, PAINT_BUF_ADDR
    mov al, [paint_bg_idx]
    mov ecx, PAINT_PIXELS
    rep stosb

    ; Clamp dimensions to 320x200
    mov eax, [pt_ld_w]
    cmp eax, PAINT_W
    jle .cw_ok
    mov eax, PAINT_W
.cw_ok:
    mov [pt_ld_cw], eax
    mov eax, [pt_ld_h]
    cmp eax, PAINT_H
    jle .ch_ok
    mov eax, PAINT_H
.ch_ok:
    mov [pt_ld_ch], eax

    xor ebp, ebp                        ; dst y = 0..ch-1
.ry:
    cmp ebp, [pt_ld_ch]
    jae .loaded_ok
    mov eax, ebp
    cmp byte [pt_ld_td], 1
    je .sy_ok
    mov eax, [pt_ld_h]
    dec eax
    sub eax, ebp
.sy_ok:
    imul eax, [pt_ld_stride]
    add eax, [pt_ld_off]
    add eax, PAINT_BMP_BUF
    mov esi, eax
    mov edi, ebp
    imul edi, PAINT_W
    add edi, PAINT_BUF_ADDR

    xor ecx, ecx                        ; dst x = 0..cw-1
.rx:
    cmp ecx, [pt_ld_cw]
    jae .ny
    cmp dword [pt_ld_bpp], 8
    je .p8
    cmp dword [pt_ld_bpp], 24
    je .p24
    mov eax, [esi + ecx*4]
    and eax, 0x00FFFFFF
    call paint_nearest_color
    mov [edi + ecx], al
    jmp .nx
.p8:
    movzx eax, byte [esi + ecx]
    mov al, [paint_bmp_lut + eax]
    mov [edi + ecx], al
    jmp .nx
.p24:
    lea edx, [ecx + ecx*2]
    movzx eax, byte [esi + edx + 2]
    shl eax, 16
    movzx ebx, byte [esi + edx + 1]
    shl ebx, 8
    or eax, ebx
    movzx ebx, byte [esi + edx + 0]
    or eax, ebx
    call paint_nearest_color
    mov [edi + ecx], al
.nx:
    inc ecx
    jmp .rx
.ny:
    inc ebp
    jmp .ry

.loaded_ok:
    mov dword [paint_pan_x], 0
    mov dword [paint_pan_y], 0
    mov dword [paint_status_ptr], str_pt_loaded
    mov byte [gui_full_dirty], 1
    popad
    ret
.nofs:
    mov dword [paint_status_ptr], str_pt_nofs
    mov byte [gui_full_dirty], 1
    popad
    ret
.notfound:
    mov dword [paint_status_ptr], str_pt_notfound
    mov byte [gui_full_dirty], 1
    popad
    ret
.bad:
    mov dword [paint_status_ptr], str_pt_badbmp
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; Input Handlers
; ----------------------------------------------------------------------------
paint_handle_key:
    pushad
    ; Text tool active: capture typed characters
    cmp byte [paint_text_active], 1
    jne .not_text
    cmp al, 27                          ; Esc cancels text
    jne .tx_ent
    call paint_cancel_undo
    mov byte [paint_text_active], 0
    mov dword [paint_text_len], 0
    mov byte [paint_text_buf], 0
    mov dword [paint_status_ptr], str_pt_ready
    mov byte [gui_full_dirty], 1
    popad
    ret
.tx_ent:
    cmp al, 10                          ; Enter commits text
    jne .tx_bs
    call paint_commit_text
    popad
    ret
.tx_bs:
    cmp al, 8
    jne .tx_ch
    mov ecx, [paint_text_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [paint_text_buf + ecx], 0
    mov [paint_text_len], ecx
    call paint_render_text
    mov byte [gui_full_dirty], 1
    popad
    ret
.tx_ch:
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    mov ecx, [paint_text_len]
    cmp ecx, PAINT_TXT_MAX - 1
    jae .done
    mov [paint_text_buf + ecx], al
    inc ecx
    mov byte [paint_text_buf + ecx], 0
    mov [paint_text_len], ecx
    call paint_render_text
    mov byte [gui_full_dirty], 1
    popad
    ret

.not_text:
    ; Filename box focused
    cmp byte [paint_fn_focus], 1
    jne .shortcuts
    cmp al, 27
    jne .fn_ent
    mov byte [paint_fn_focus], 0
    mov byte [gui_full_dirty], 1
    popad
    ret
.fn_ent:
    cmp al, 10
    jne .fn_bs
    mov byte [paint_fn_focus], 0
    call paint_save_file
    popad
    ret
.fn_bs:
    cmp al, 8
    jne .fn_ch
    mov ecx, [paint_fn_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [paint_fn_buf + ecx], 0
    mov [paint_fn_len], ecx
    mov byte [gui_full_dirty], 1
    popad
    ret
.fn_ch:
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    mov ecx, [paint_fn_len]
    cmp ecx, PAINT_FN_MAX
    jae .done
    mov [paint_fn_buf + ecx], al
    inc ecx
    mov byte [paint_fn_buf + ecx], 0
    mov [paint_fn_len], ecx
    mov byte [gui_full_dirty], 1
    popad
    ret

.shortcuts:
    cmp al, 27                          ; Esc cancels active drag
    jne .sc_z
    cmp byte [paint_active], 1
    jne .done
    call paint_cancel_undo
    mov byte [paint_active], 0
    mov byte [paint_btn_mode], 0
    mov byte [gui_full_dirty], 1
    popad
    ret
.sc_z:
    cmp al, 0x1A                        ; Ctrl+Z -> Undo
    jne .sc_y
    call paint_do_undo
    popad
    ret
.sc_y:
    cmp al, 0x19                        ; Ctrl+Y -> Redo
    jne .sc_s
    call paint_redo_exec
    popad
    ret
.sc_s:
    cmp al, 0x13                        ; Ctrl+S -> Save
    jne .sc_o
    call paint_save_file
    popad
    ret
.sc_o:
    cmp al, 0x0F                        ; Ctrl+O -> Load
    jne .sc_sz14
    call paint_load_file
    popad
    ret
.sc_sz14:
    cmp al, '1'
    jb .sc_brk
    cmp al, '4'
    ja .sc_brk
    sub al, '1'
    mov [paint_size_idx], al
    mov byte [gui_full_dirty], 1
    popad
    ret
.sc_brk:
    cmp al, '['
    jne .sc_rbrk
    cmp byte [paint_size_idx], 0
    je .done
    dec byte [paint_size_idx]
    mov byte [gui_full_dirty], 1
    popad
    ret
.sc_rbrk:
    cmp al, ']'
    jne .sc_swap
    cmp byte [paint_size_idx], 3
    jae .done
    inc byte [paint_size_idx]
    mov byte [gui_full_dirty], 1
    popad
    ret
.sc_swap:
    cmp al, 'x'
    je .do_swap
    cmp al, 'X'
    jne .sc_zoom
.do_swap:
    mov dl, [paint_fg_idx]
    mov dh, [paint_bg_idx]
    mov [paint_fg_idx], dh
    mov [paint_bg_idx], dl
    mov byte [gui_full_dirty], 1
    popad
    ret
.sc_zoom:
    cmp al, 'z'
    je .do_zoom
    cmp al, 'Z'
    jne .sc_grid
.do_zoom:
    xor byte [paint_zoom], 1
    call paint_calc_viewport
    mov byte [gui_full_dirty], 1
    popad
    ret
.sc_grid:
    cmp al, 'g'
    je .do_grid
    cmp al, 'G'
    jne .sc_left
.do_grid:
    xor byte [paint_grid], 1
    mov byte [gui_full_dirty], 1
    popad
    ret
.sc_left:
    cmp al, 0x81
    jne .sc_right
    sub dword [paint_pan_x], 16
    call paint_calc_viewport
    mov byte [gui_full_dirty], 1
    popad
    ret
.sc_right:
    cmp al, 0x82
    jne .sc_up
    add dword [paint_pan_x], 16
    call paint_calc_viewport
    mov byte [gui_full_dirty], 1
    popad
    ret
.sc_up:
    cmp al, 0x83
    jne .sc_dn
    sub dword [paint_pan_y], 16
    call paint_calc_viewport
    mov byte [gui_full_dirty], 1
    popad
    ret
.sc_dn:
    cmp al, 0x84
    jne .done
    add dword [paint_pan_y], 16
    call paint_calc_viewport
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; paint_handle_click: EAX=cx, EBX=cy (client-relative left click)
paint_handle_click:
    pushad
    mov [pt_clk_x], eax
    mov [pt_clk_y], ebx
    call paint_calc_viewport

    ; --- 1. Top Bar (y in [0..30)) ---
    cmp ebx, 30
    jge .not_top
    call paint_commit_text
    mov byte [paint_fn_focus], 0
    ; Filename box x in [6..126)
    cmp eax, 6
    jl .done
    cmp eax, 126
    jge .tb_load
    mov byte [paint_fn_focus], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_load:
    cmp eax, 130
    jl .done
    cmp eax, 176
    jge .tb_save
    call paint_load_file
    jmp .done
.tb_save:
    cmp eax, 180
    jl .done
    cmp eax, 226
    jge .tb_undo
    call paint_save_file
    jmp .done
.tb_undo:
    cmp eax, 232
    jl .done
    cmp eax, 278
    jge .tb_redo
    call paint_do_undo
    jmp .done
.tb_redo:
    cmp eax, 282
    jl .done
    cmp eax, 328
    jge .tb_clr
    call paint_redo_exec
    jmp .done
.tb_clr:
    cmp eax, 334
    jl .done
    cmp eax, 372
    jge .tb_flip
    call paint_action_clear
    jmp .done
.tb_flip:
    cmp eax, 376
    jl .done
    cmp eax, 422
    jge .tb_inv
    call paint_action_flip
    jmp .done
.tb_inv:
    cmp eax, 426
    jl .done
    cmp eax, 464
    jge .done
    call paint_action_invert
    jmp .done

.not_top:
    mov byte [paint_fn_focus], 0

    ; --- 2. Bottom Palette Bar (y in [pal_y .. pal_y+42)) ---
    mov ecx, [paint_pal_y]
    cmp ebx, ecx
    jl .chk_sidebar
    add ecx, 42
    cmp ebx, ecx
    jge .done
    ; Swap FG/BG box (x in [6..46))
    cmp eax, 6
    jl .done
    cmp eax, 46
    jge .pal_grid_l
    mov dl, [paint_fg_idx]
    mov dh, [paint_bg_idx]
    mov [paint_fg_idx], dh
    mov [paint_bg_idx], dl
    mov byte [gui_full_dirty], 1
    jmp .done
.pal_grid_l:
    call paint_hit_palette
    jnc .done
    mov [paint_fg_idx], al
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_sidebar:
    ; --- 3. Left Sidebar (x in [6..84)) ---
    cmp eax, 6
    jl .chk_right
    cmp eax, 84
    jge .chk_right
    ; Tool grid: y in [34..154), 5 rows x 24px, 2 cols
    cmp ebx, 34
    jl .done
    cmp ebx, 154
    jge .sb_sizes
    call paint_commit_text
    sub ebx, 34
    push eax
    mov eax, ebx
    xor edx, edx
    mov ecx, 24
    div ecx                             ; EAX = row 0..4
    mov edi, eax
    pop eax
    shl edi, 1
    cmp eax, 46
    jl .tl_c0
    inc edi
.tl_c0:
    mov eax, edi
    mov [paint_tool], al
    mov byte [gui_full_dirty], 1
    jmp .done

.sb_sizes:
    ; 4 brush sizes y in [158..178)
    cmp ebx, 158
    jl .done
    cmp ebx, 178
    jge .sb_shape
    sub eax, 6
    xor edx, edx
    mov ecx, 20
    div ecx
    cmp eax, 4
    jae .done
    mov [paint_size_idx], al
    mov byte [gui_full_dirty], 1
    jmp .done

.sb_shape:
    ; [Out] / [Sol] y in [184..204)
    cmp ebx, 184
    jl .done
    cmp ebx, 204
    jge .sb_zoom
    cmp eax, 46
    jge .sh_sol
    mov byte [paint_fill_shape], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.sh_sol:
    mov byte [paint_fill_shape], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.sb_zoom:
    ; [1x/2x] / [Grd] y in [210..230)
    cmp ebx, 210
    jl .done
    cmp ebx, 230
    jge .done
    cmp eax, 46
    jge .sb_grd
    xor byte [paint_zoom], 1
    call paint_calc_viewport
    mov byte [gui_full_dirty], 1
    jmp .done
.sb_grd:
    xor byte [paint_grid], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_right:
    ; --- 4. Right Panel Pan D-Pad ---
    mov ecx, [paint_rx]
    cmp eax, ecx
    jl .chk_canvas
    add ecx, 58
    cmp eax, ecx
    jge .chk_canvas
    sub eax, [paint_rx]
    ; Up: (20..38, 160..178)
    cmp ebx, 160
    jl .done
    cmp ebx, 178
    jge .rp_mid
    cmp eax, 20
    jl .done
    cmp eax, 38
    jge .done
    sub dword [paint_pan_y], 16
    call paint_calc_viewport
    mov byte [gui_full_dirty], 1
    jmp .done
.rp_mid:
    cmp ebx, 182
    jl .done
    cmp ebx, 200
    jge .rp_dn
    cmp eax, 18
    jge .rp_r
    sub dword [paint_pan_x], 16
    call paint_calc_viewport
    mov byte [gui_full_dirty], 1
    jmp .done
.rp_r:
    cmp eax, 40
    jl .done
    add dword [paint_pan_x], 16
    call paint_calc_viewport
    mov byte [gui_full_dirty], 1
    jmp .done
.rp_dn:
    cmp ebx, 204
    jl .done
    cmp ebx, 222
    jge .done
    cmp eax, 20
    jl .done
    cmp eax, 38
    jge .done
    add dword [paint_pan_y], 16
    call paint_calc_viewport
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_canvas:
    ; --- 5. Canvas Hit ---
    mov eax, [pt_clk_x]
    mov ebx, [pt_clk_y]
    call paint_client_to_canvas
    jnc .done
    mov byte [paint_btn_mode], 1
    call paint_tool_down

.done:
    popad
    ret

; paint_handle_rclick: EAX=cx, EBX=cy (client-relative right click)
paint_handle_rclick:
    pushad
    mov [pt_clk_x], eax
    mov [pt_clk_y], ebx
    call paint_calc_viewport
    mov byte [paint_fn_focus], 0

    ; Palette right-click sets BG color
    mov ecx, [paint_pal_y]
    cmp ebx, ecx
    jl .chk_canv
    add ecx, 42
    cmp ebx, ecx
    jge .done
    call paint_hit_palette
    jnc .done
    mov [paint_bg_idx], al
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_canv:
    mov eax, [pt_clk_x]
    mov ebx, [pt_clk_y]
    call paint_client_to_canvas
    jnc .done
    mov byte [paint_btn_mode], 2
    call paint_tool_down
.done:
    popad
    ret

; Helper: EAX=cx, EBX=cy -> CF=1, AL=palette index (0..31)
paint_hit_palette:
    cmp eax, 52
    jl .no
    cmp eax, 52 + 16 * 27
    jge .no
    sub eax, 52
    xor edx, edx
    mov ecx, 27
    div ecx                             ; EAX = col 0..15
    cmp eax, 16
    jae .no
    sub ebx, [paint_pal_y]
    cmp ebx, 21
    jl .r0
    add eax, 16
.r0:
    stc
    ret
.no:
    clc
    ret

; paint_tool_down: EAX=px, EBX=py (canvas coords)
paint_tool_down:
    pushad
    mov [paint_last_x], eax
    mov [paint_last_y], ebx
    mov [pt_x0], eax
    mov [pt_y0], ebx
    mov [pt_x1], eax
    mov [pt_y1], ebx
    mov [paint_prev_x], eax
    mov [paint_prev_y], ebx

    movzx ecx, byte [paint_tool]
    cmp ecx, TOOL_TEXT
    jne .not_txt
    call paint_commit_text
    ; Clamp X so at least 1 char fits
    cmp eax, PAINT_W - 8
    jle .tx_x_ok
    mov eax, PAINT_W - 8
.tx_x_ok:
    cmp ebx, PAINT_H - 16
    jle .tx_y_ok
    mov ebx, PAINT_H - 16
.tx_y_ok:
    mov [paint_text_x], eax
    mov [paint_text_y], ebx
    mov dword [paint_text_len], 0
    mov byte [paint_text_buf], 0
    mov byte [paint_text_active], 1
    call paint_push_undo
    mov dword [paint_status_ptr], str_pt_txthint
    mov byte [gui_full_dirty], 1
    popad
    ret

.not_txt:
    call paint_commit_text
    cmp ecx, TOOL_PICK
    jne .not_pick
    mov edi, ebx
    imul edi, PAINT_W
    add edi, eax
    mov al, [PAINT_BUF_ADDR + edi]
    cmp byte [paint_btn_mode], 2
    je .pk_bg
    mov [paint_fg_idx], al
    jmp .pk_d
.pk_bg:
    mov [paint_bg_idx], al
.pk_d:
    mov dword [paint_status_ptr], str_pt_picked
    mov byte [gui_full_dirty], 1
    popad
    ret

.not_pick:
    cmp ecx, TOOL_FILL
    jne .not_fill
    push eax
    call paint_effective_color
    mov dl, al
    pop eax
    call paint_flood_fill
    popad
    ret

.not_fill:
    call paint_push_undo
    mov byte [paint_active], 1

    cmp ecx, TOOL_SPRAY
    jne .stamp_start
    call paint_do_spray
    mov byte [gui_full_dirty], 1
    popad
    ret

.stamp_start:
    cmp ecx, TOOL_RECT
    je .rect_start
    cmp ecx, TOOL_CIRC
    je .circ_start
    ; Pen / Brush / Eraser / Line initial stamp
    push eax
    call paint_effective_color
    mov dl, al
    pop eax
    call paint_effective_size
    mov dh, 1
    cmp byte [paint_tool], TOOL_ERAS
    jne .rn_ok
    xor dh, dh
.rn_ok:
    call paint_stamp
    mov byte [gui_full_dirty], 1
    popad
    ret

.rect_start:
    push eax
    call paint_effective_color
    mov dl, al
    pop eax
    call paint_effective_size
    call paint_do_rect
    mov byte [gui_full_dirty], 1
    popad
    ret

.circ_start:
    push eax
    call paint_effective_color
    mov dl, al
    pop eax
    call paint_effective_size
    call paint_do_ellipse
    mov byte [gui_full_dirty], 1
    popad
    ret

; paint_handle_drag: uses global mouse_x/y and WIN_PAINT origin
paint_handle_drag:
    pushad
    cmp byte [paint_active], 1
    jne .done
    call paint_calc_viewport

    mov esi, WIN_PAINT * WIN_STRUCT_SZ + win_table
    mov eax, [mouse_x]
    sub eax, [esi + WF_X]
    sub eax, WIN_FRAME
    mov ebx, [mouse_y]
    sub ebx, [esi + WF_Y]
    sub ebx, WIN_CLIENT_DY
    call paint_client_to_canvas_clamped
    mov [paint_last_x], eax
    mov [paint_last_y], ebx

    movzx ecx, byte [paint_tool]
    cmp ecx, TOOL_SPRAY
    je .dr_spray
    cmp ecx, TOOL_LINE
    je .dr_line
    cmp ecx, TOOL_RECT
    je .dr_rect
    cmp ecx, TOOL_CIRC
    je .dr_circ

    ; Freehand: Pen / Brush / Eraser
    mov [pt_x1], eax
    mov [pt_y1], ebx
    mov ecx, [paint_prev_x]
    mov [pt_x0], ecx
    mov edx, [paint_prev_y]
    mov [pt_y0], edx
    mov [paint_prev_x], eax
    mov [paint_prev_y], ebx

    call paint_effective_color
    mov dl, al
    call paint_effective_size
    mov dh, 1
    cmp byte [paint_tool], TOOL_ERAS
    jne .fh_go
    xor dh, dh
.fh_go:
    call paint_draw_line
    mov byte [gui_full_dirty], 1
    jmp .done

.dr_spray:
    call paint_do_spray
    mov byte [gui_full_dirty], 1
    jmp .done

.dr_line:
    mov [pt_x1], eax
    mov [pt_y1], ebx
    cmp byte [kbd_shift], 1
    jne .dl_go
    call paint_snap_line
.dl_go:
    call paint_restore_undo_top
    call paint_effective_color
    mov dl, al
    call paint_effective_size
    mov dh, 1
    call paint_draw_line
    mov byte [gui_full_dirty], 1
    jmp .done

.dr_rect:
    mov [pt_x1], eax
    mov [pt_y1], ebx
    cmp byte [kbd_shift], 1
    jne .dr_go
    call paint_constrain_square
.dr_go:
    call paint_restore_undo_top
    call paint_effective_color
    mov dl, al
    call paint_effective_size
    call paint_do_rect
    mov byte [gui_full_dirty], 1
    jmp .done

.dr_circ:
    mov [pt_x1], eax
    mov [pt_y1], ebx
    cmp byte [kbd_shift], 1
    jne .dc_go
    call paint_constrain_square
.dc_go:
    call paint_restore_undo_top
    call paint_effective_color
    mov dl, al
    call paint_effective_size
    call paint_do_ellipse
    mov byte [gui_full_dirty], 1

.done:
    popad
    ret

paint_handle_mouseup:
    mov byte [paint_active], 0
    mov byte [paint_btn_mode], 0
    ret

; ----------------------------------------------------------------------------
; Rendering Helper: Centered Button
; EAX=cx, EBX=cy, ECX=w, EDX=h, ESI=label, EDI=active_flag
; ----------------------------------------------------------------------------
paint_draw_btn:
    pushad
    add eax, [cli_x]
    add ebx, [cli_y]
    mov [pt_btn_act], edi
    push esi
    test edi, edi
    jnz .act_fill
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_95
    jmp .txt
.act_fill:
    mov esi, [thm_title_act]
    cmp byte [theme_id], 1
    jne .af_go
    mov esi, 0x00E0E0E0
.af_go:
    call gfx_fill_rect
    mov edi, 1
    call gfx_bevel_95
    mov esi, [thm_accent]
    call gfx_rect_outline
.txt:
    pop esi
    test esi, esi
    jz .done
    push eax
    call str_len
    mov edi, eax
    pop eax
    shl edi, 3
    sub ecx, edi
    shr ecx, 1
    add eax, ecx
    sub edx, 16
    shr edx, 1
    add ebx, edx
    mov edi, [thm_btn_fg]
    cmp dword [pt_btn_act], 1
    jne .t_go
    mov edi, [thm_title_fg]
    cmp byte [theme_id], 1
    jne .t_go
    mov edi, COL_BLACK
.t_go:
    call gfx_draw_string
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; draw_client_paint: EAX=cx, EBX=cy, ECX=cw, EDX=ch
; NOTE: Entered via `je` from draw_window (NO pushad at entry, ends popad/ret)
; ----------------------------------------------------------------------------
draw_client_paint:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx
    call paint_calc_viewport

    ; Fill client background
    mov esi, [thm_frame]
    call gfx_fill_rect

    ; --- 1. Top Bar (y=0..29) ---
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, 29
    mov ecx, [cli_w]
    mov esi, [thm_bevel_lo]
    call gfx_hline

    ; Filename box (x=6..126, y=4..26)
    mov eax, [cli_x]
    add eax, 6
    mov ebx, [cli_y]
    add ebx, 4
    mov ecx, 120
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    cmp byte [paint_fn_focus], 1
    jne .fn_brd
    mov esi, [thm_accent]
.fn_brd:
    call gfx_rect_outline
    add eax, 4
    add ebx, 3
    ; Show up to last 14 chars of filename
    mov esi, paint_fn_buf
    mov ecx, [paint_fn_len]
    cmp ecx, 14
    jbe .fn_sh
    lea esi, [paint_fn_buf + ecx - 14]
    mov ecx, 14
.fn_sh:
    mov edi, COL_BLACK
    call gfx_draw_string
    cmp byte [paint_fn_focus], 1
    jne .top_btns
    cmp dword [cur_win_active], 1
    jne .top_btns
    cmp byte [cursor_blink], 1
    jne .top_btns
    lea eax, [eax + ecx*8]
    mov ecx, 2
    mov edx, 16
    mov esi, COL_BLACK
    call gfx_fill_rect

.top_btns:
    mov eax, 130
    mov ebx, 3
    mov ecx, 46
    mov edx, 24
    mov esi, str_pt_load
    xor edi, edi
    call paint_draw_btn

    mov eax, 180
    mov esi, str_pt_save
    call paint_draw_btn

    mov eax, 232
    mov esi, str_pt_b_undo
    call paint_draw_btn

    mov eax, 282
    mov esi, str_pt_b_redo
    call paint_draw_btn

    mov eax, 334
    mov ecx, 38
    mov esi, str_pt_clr
    call paint_draw_btn

    mov eax, 376
    mov ecx, 46
    mov esi, str_pt_flip
    call paint_draw_btn

    mov eax, 426
    mov ecx, 38
    mov esi, str_pt_inv
    call paint_draw_btn

    ; --- 2. Left Sidebar: 10 Tools (2x5) ---
    xor ecx, ecx
.tl_loop:
    mov eax, ecx
    and eax, 1
    imul eax, 40
    add eax, 6
    mov ebx, ecx
    shr ebx, 1
    imul ebx, 24
    add ebx, 34
    push ecx
    mov esi, [pt_tool_labels + ecx*4]
    xor edi, edi
    cmp cl, [paint_tool]
    jne .tl_d
    mov edi, 1
.tl_d:
    mov ecx, 38
    mov edx, 22
    call paint_draw_btn
    pop ecx
    inc ecx
    cmp ecx, 10
    jb .tl_loop

    ; 4 Brush size buttons (y=158..178)
    xor ecx, ecx
.sz_loop:
    push ecx
    mov eax, ecx
    imul eax, 20
    add eax, 6
    mov ebx, 158
    xor edi, edi
    cmp cl, [paint_size_idx]
    jne .sz_b
    mov edi, 1
.sz_b:
    push eax
    push ebx
    push edi
    mov ecx, 18
    mov edx, 20
    xor esi, esi
    call paint_draw_btn
    pop edi
    pop ebx
    pop eax
    ; Draw centered dot inside button
    mov ecx, [esp]
    movzx edx, byte [pt_dot_ui + ecx]
    add eax, [cli_x]
    add ebx, [cli_y]
    mov ecx, 18
    sub ecx, edx
    shr ecx, 1
    add eax, ecx
    mov ecx, 20
    sub ecx, edx
    shr ecx, 1
    add ebx, ecx
    mov ecx, edx
    mov esi, [thm_btn_fg]
    test edi, edi
    jz .sz_dot
    mov esi, [thm_title_fg]
    cmp byte [theme_id], 1
    jne .sz_dot
    mov esi, COL_BLACK
.sz_dot:
    call gfx_fill_rect
    pop ecx
    inc ecx
    cmp ecx, 4
    jb .sz_loop

    ; [Out] / [Sol] (y=184..204)
    mov eax, 6
    mov ebx, 184
    mov ecx, 38
    mov edx, 20
    mov esi, str_pt_out
    xor edi, edi
    cmp byte [paint_fill_shape], 0
    jne .os1
    mov edi, 1
.os1:
    call paint_draw_btn

    mov eax, 46
    mov esi, str_pt_sol
    xor edi, edi
    cmp byte [paint_fill_shape], 1
    jne .os2
    mov edi, 1
.os2:
    call paint_draw_btn

    ; [1x/2x] / [Grd] (y=210..230)
    mov eax, 6
    mov ebx, 210
    mov ecx, 38
    mov edx, 20
    mov esi, str_pt_1x
    xor edi, edi
    cmp byte [paint_zoom], 1
    jne .zm_d
    mov esi, str_pt_2x
    mov edi, 1
.zm_d:
    call paint_draw_btn

    mov eax, 46
    mov esi, str_pt_grd
    xor edi, edi
    cmp byte [paint_grid], 1
    jne .gr_d
    mov edi, 1
.gr_d:
    call paint_draw_btn

    ; --- 3. Canvas Viewport ---
    mov eax, [cli_x]
    add eax, PAINT_CANV_X - 1
    mov ebx, [cli_y]
    add ebx, PAINT_CANV_Y - 1
    mov ecx, [paint_vp_w]
    add ecx, 2
    mov edx, [paint_vp_h]
    add edx, 2
    mov edi, 1
    call gfx_bevel_95

    inc eax
    inc ebx
    mov [pt_blit_x], eax
    mov [pt_blit_y], ebx

    cmp byte [paint_disp_scale], 2
    je .blit_2x

    ; 1x fast blit (320 x 200)
    mov esi, PAINT_BUF_ADDR
    xor edx, edx                        ; row 0..199
.b1_r:
    mov ecx, [pt_blit_y]
    add ecx, edx
    test ecx, ecx
    jl .b1_nr
    cmp ecx, [screen_h]
    jge .blit_done
    imul edi, ecx, 1
    imul edi, [bb_pitch]
    add edi, BACKBUF_ADDR
    xor ecx, ecx                        ; col 0..319
.b1_c:
    mov eax, [pt_blit_x]
    add eax, ecx
    test eax, eax
    jl .b1_nc
    cmp eax, [screen_w]
    jge .b1_nr
    movzx ebp, byte [esi + ecx]
    and ebp, 31
    mov ebp, [paint_palette + ebp*4]
    mov [edi + eax*4], ebp
.b1_nc:
    inc ecx
    cmp ecx, PAINT_W
    jb .b1_c
.b1_nr:
    add esi, PAINT_W
    inc edx
    cmp edx, PAINT_H
    jb .b1_r
    jmp .blit_done

.blit_2x:
    ; 2x scaled blit
    mov eax, [paint_vp_w]
    shr eax, 1
    mov [pt_b2_cw], eax
    mov eax, [paint_vp_h]
    shr eax, 1
    mov [pt_b2_ch], eax

    xor edx, edx                        ; src row offset 0..ch-1
.b2_r:
    cmp edx, [pt_b2_ch]
    jae .blit_done
    mov esi, [paint_pan_y]
    add esi, edx
    imul esi, PAINT_W
    add esi, [paint_pan_x]
    add esi, PAINT_BUF_ADDR

    mov ecx, edx
    shl ecx, 1
    add ecx, [pt_blit_y]                ; screen_y0
    mov [pt_b2_sy], ecx

    xor ecx, ecx                        ; src col offset 0..cw-1
.b2_c:
    cmp ecx, [pt_b2_cw]
    jae .b2_nr
    movzx ebp, byte [esi + ecx]
    and ebp, 31
    mov ebp, [paint_palette + ebp*4]

    mov eax, ecx
    shl eax, 1
    add eax, [pt_blit_x]                ; screen_x0
    ; Plot 2x2 pixel block with bounds check
    mov ebx, [pt_b2_sy]
    test ebx, ebx
    jl .b2_y1
    cmp ebx, [screen_h]
    jge .b2_nc
    mov edi, ebx
    imul edi, [bb_pitch]
    add edi, BACKBUF_ADDR
    test eax, eax
    jl .b2_x1_0
    cmp eax, [screen_w]
    jge .b2_x1_0
    mov [edi + eax*4], ebp
.b2_x1_0:
    inc eax
    test eax, eax
    jl .b2_y1
    cmp eax, [screen_w]
    jge .b2_y1
    mov [edi + eax*4], ebp
.b2_y1:
    mov eax, ecx
    shl eax, 1
    add eax, [pt_blit_x]
    mov ebx, [pt_b2_sy]
    inc ebx
    test ebx, ebx
    jl .b2_nc
    cmp ebx, [screen_h]
    jge .b2_nc
    mov edi, ebx
    imul edi, [bb_pitch]
    add edi, BACKBUF_ADDR
    test eax, eax
    jl .b2_x1_1
    cmp eax, [screen_w]
    jge .b2_x1_1
    mov [edi + eax*4], ebp
.b2_x1_1:
    inc eax
    test eax, eax
    jl .b2_nc
    cmp eax, [screen_w]
    jge .b2_nc
    mov [edi + eax*4], ebp
.b2_nc:
    inc ecx
    jmp .b2_c
.b2_nr:
    inc edx
    jmp .b2_r

.blit_done:
    ; Optional non-destructive alignment grid overlay (8px step)
    cmp byte [paint_grid], 1
    jne .no_grid
    mov eax, 8
.gv:
    cmp eax, [paint_vp_w]
    jge .gh_s
    push eax
    add eax, [pt_blit_x]
    mov ebx, [pt_blit_y]
    mov edx, [paint_vp_h]
    mov esi, 0x00B8C8D4
    call gfx_vline
    pop eax
    add eax, 8
    jmp .gv
.gh_s:
    mov ebx, 8
.gh:
    cmp ebx, [paint_vp_h]
    jge .no_grid
    push ebx
    mov eax, [pt_blit_x]
    add ebx, [pt_blit_y]
    mov ecx, [paint_vp_w]
    mov esi, 0x00B8C8D4
    call gfx_hline
    pop ebx
    add ebx, 8
    jmp .gh
.no_grid:

    ; Text caret overlay
    cmp byte [paint_text_active], 1
    jne .right_panel
    cmp dword [cur_win_active], 1
    jne .right_panel
    cmp byte [cursor_blink], 1
    jne .right_panel
    mov eax, [paint_text_len]
    shl eax, 3
    add eax, [paint_text_x]
    sub eax, [paint_pan_x]
    mov ebx, [paint_text_y]
    sub ebx, [paint_pan_y]
    mov edx, 16
    cmp byte [paint_disp_scale], 2
    jne .tc_go
    shl eax, 1
    shl ebx, 1
    shl edx, 1
.tc_go:
    add eax, [pt_blit_x]
    add ebx, [pt_blit_y]
    mov ecx, 2
    mov esi, 0x00FF2090
    call gfx_fill_rect

.right_panel:
    ; --- 4. Right Panel ---
    ; Nib Preview Box (rx, 34, 58 x 52)
    mov eax, [cli_x]
    add eax, [paint_rx]
    mov ebx, [cli_y]
    add ebx, 34
    mov ecx, 58
    mov edx, 52
    movzx esi, byte [paint_bg_idx]
    mov esi, [paint_palette + esi*4]
    call gfx_fill_rect
    mov edi, 1
    call gfx_bevel_95

    ; Draw centered nib preview in FG color
    call paint_effective_size
    cmp ecx, 28
    jbe .pv_sz_ok
    mov ecx, 28
.pv_sz_ok:
    mov eax, [cli_x]
    add eax, [paint_rx]
    mov edx, 58
    sub edx, ecx
    shr edx, 1
    add eax, edx
    mov ebx, [cli_y]
    add ebx, 34
    mov edx, 52
    sub edx, ecx
    shr edx, 1
    add ebx, edx
    mov edx, ecx
    movzx esi, byte [paint_fg_idx]
    mov esi, [paint_palette + esi*4]
    call gfx_fill_rect

    ; Wacom Pen Pressure Gauge (rx, 94, 58 x 58)
    mov eax, [cli_x]
    add eax, [paint_rx]
    mov ebx, [cli_y]
    add ebx, 94
    mov ecx, 58
    mov edx, 58
    mov esi, 0x000B1620
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline
    add eax, 16
    add ebx, 4
    mov esi, str_pt_pen_lbl
    mov edi, 0x0000F0FF
    cmp byte [pen_eraser], 1
    jne .pl_col
    mov esi, str_pt_ers_lbl
    mov edi, 0x00FF2090
.pl_col:
    call gfx_draw_string

    ; Pressure bar (width 0..50)
    mov eax, [cli_x]
    add eax, [paint_rx]
    add eax, 4
    mov ebx, [cli_y]
    add ebx, 118
    mov ecx, 50
    mov edx, 12
    mov esi, 0x00182C3C
    call gfx_fill_rect
    mov ecx, [pen_pressure]
    cmp ecx, 255
    jbe .pr_cl
    mov ecx, 255
.pr_cl:
    imul ecx, 50
    shr ecx, 8
    test ecx, ecx
    jz .pr_num
    mov esi, 0x0000F0FF
    cmp byte [pen_eraser], 1
    jne .pr_fc
    mov esi, 0x00FF2090
.pr_fc:
    call gfx_fill_rect
.pr_num:
    mov eax, [pen_pressure]
    mov edi, pt_num_buf
    call fmt_dec
    mov eax, [cli_x]
    add eax, [paint_rx]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 134
    mov esi, pt_num_buf
    mov edi, 0x00E0F0FF
    call gfx_draw_string

    ; 2x Pan D-Pad (rx, 160..222)
    mov eax, [paint_rx]
    add eax, 20
    mov ebx, 160
    mov ecx, 18
    mov edx, 18
    mov esi, str_pt_up
    xor edi, edi
    call paint_draw_btn

    mov eax, [paint_rx]
    mov ebx, 182
    mov esi, str_pt_lt
    call paint_draw_btn

    mov eax, [paint_rx]
    add eax, 20
    mov esi, str_pt_1x
    cmp byte [paint_disp_scale], 2
    jne .dp_z
    mov esi, str_pt_2x
.dp_z:
    mov edi, 0
    cmp byte [paint_disp_scale], 2
    jne .dp_zd
    mov edi, 1
.dp_zd:
    call paint_draw_btn

    mov eax, [paint_rx]
    add eax, 40
    mov esi, str_pt_gt
    xor edi, edi
    call paint_draw_btn

    mov eax, [paint_rx]
    add eax, 20
    mov ebx, 204
    mov esi, str_pt_dn
    call paint_draw_btn

    ; --- 5. Bottom Palette Bar ---
    ; FG/BG overlapping swatch box (x=6..46, y=pal_y..pal_y+40)
    mov eax, [cli_x]
    add eax, 6
    mov ebx, [cli_y]
    add ebx, [paint_pal_y]
    mov ecx, 40
    mov edx, 40
    mov esi, [thm_frame]
    call gfx_fill_rect
    mov edi, 1
    call gfx_bevel_95

    ; BG swatch
    push eax
    push ebx
    add eax, 16
    add ebx, 16
    mov ecx, 20
    mov edx, 20
    movzx esi, byte [paint_bg_idx]
    mov esi, [paint_palette + esi*4]
    call gfx_fill_rect
    mov esi, COL_BLACK
    call gfx_rect_outline
    pop ebx
    pop eax

    ; FG swatch on top
    add eax, 4
    add ebx, 4
    mov ecx, 20
    mov edx, 20
    movzx esi, byte [paint_fg_idx]
    mov esi, [paint_palette + esi*4]
    call gfx_fill_rect
    mov esi, COL_WHITE
    call gfx_rect_outline
    dec eax
    dec ebx
    add ecx, 2
    add edx, 2
    mov esi, COL_BLACK
    call gfx_rect_outline

    ; 32-color grid (16 cols x 2 rows)
    xor ecx, ecx
.pal_loop:
    mov eax, ecx
    and eax, 15
    imul eax, 27
    add eax, 52
    add eax, [cli_x]
    mov ebx, ecx
    shr ebx, 4
    imul ebx, 21
    add ebx, [paint_pal_y]
    add ebx, [cli_y]
    push ecx
    mov esi, [paint_palette + ecx*4]
    mov ecx, 25
    mov edx, 19
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    call gfx_rect_outline
    pop ecx
    cmp cl, [paint_fg_idx]
    jne .p_chk_bg
    push ecx
    mov ecx, 25
    mov edx, 19
    mov esi, COL_BLACK
    call gfx_rect_outline
    inc eax
    inc ebx
    sub ecx, 2
    sub edx, 2
    mov esi, COL_WHITE
    call gfx_rect_outline
    pop ecx
.p_chk_bg:
    cmp cl, [paint_bg_idx]
    jne .p_nx
    push ecx
    add eax, 19
    add ebx, 13
    mov ecx, 5
    mov edx, 5
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_BLACK
    call gfx_rect_outline
    pop ecx
.p_nx:
    inc ecx
    cmp ecx, 32
    jb .pal_loop

    ; --- 6. Bottom Status Bar ---
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, 20
    mov ecx, [cli_w]
    mov edx, 20
    mov esi, [thm_frame]
    call gfx_fill_rect
    mov esi, [thm_bevel_lo]
    call gfx_hline

    add eax, 6
    add ebx, 2
    mov esi, [paint_status_ptr]
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    ; Right telemetry: "<Tool> <X>,<Y> Z:<1|2>x U:<n>"
    mov edi, pt_tel_buf
    movzx eax, byte [paint_tool]
    mov esi, [pt_tool_labels + eax*4]
    call copy_z_adv
    mov byte [edi], ' '
    inc edi
    mov eax, [paint_last_x]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], ','
    inc edi
    mov eax, [paint_last_y]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov dword [edi], " Z:1"
    cmp byte [paint_disp_scale], 2
    jne .t_z
    mov byte [edi + 3], '2'
.t_z:
    add edi, 4
    mov dword [edi], "x U:"
    add edi, 4
    movzx eax, byte [paint_undo_cnt]
    call fmt_dec
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 200
    mov esi, pt_tel_buf
    mov edi, [thm_btn_fg]
    call gfx_draw_string

    popad
    ret

; ----------------------------------------------------------------------------
; Data & 32-Color Palette (x86 LE 0x00RRGGBB == BMP BGRA RGBQUAD)
; ----------------------------------------------------------------------------
paint_palette:
    ; Row 0 (0..15)
    dd 0x00000000, 0x00404040, 0x00808080, 0x00C0C0C0
    dd 0x00FFFFFF, 0x00C00000, 0x00FF4040, 0x00FF8000
    dd 0x00FFFF00, 0x0080FF00, 0x0000A000, 0x00008080
    dd 0x0000F0FF, 0x000060FF, 0x000000C0, 0x008000C0
    ; Row 1 (16..31)
    dd 0x00600000, 0x00804000, 0x00C08040, 0x00FFD0A0
    dd 0x00FFA0C0, 0x00FF2090, 0x00800080, 0x00002B4D
    dd 0x00004080, 0x0080D0FF, 0x00004020, 0x0050E890
    dd 0x00A0FFB0, 0x00FFF0A0, 0x00A060FF, 0x000A1620

paint_sizes:        db 1, 3, 5, 9
pt_dot_ui:          db 2, 4, 6, 10

paint_fg_idx:       db 0
paint_bg_idx:       db 4
paint_tool:         db 0
paint_size_idx:     db 1
paint_fill_shape:   db 0
paint_zoom:         db 0
paint_grid:         db 0
paint_disp_scale:   db 1
paint_active:       db 0
paint_btn_mode:     db 0
paint_fn_focus:     db 0
paint_text_active:  db 0
paint_undo_pos:     db 0
paint_undo_cnt:     db 0
paint_redo_cnt:     db 0

paint_pan_x:        dd 0
paint_pan_y:        dd 0
paint_vp_w:         dd 320
paint_vp_h:         dd 200
paint_cli_w:        dd 490
paint_cli_h:        dd 312
paint_rx:           dd 422
paint_pal_y:        dd 246
paint_last_x:       dd 0
paint_last_y:       dd 0
paint_prev_x:       dd 0
paint_prev_y:       dd 0
paint_text_x:       dd 0
paint_text_y:       dd 0
paint_text_len:     dd 0
paint_fn_len:       dd 7
paint_rng:          dd 0x5A3C9E17
paint_status_ptr:   dd str_pt_ready

pt_clk_x:           dd 0
pt_clk_y:           dd 0
pt_btn_act:         dd 0
pt_blit_x:          dd 0
pt_blit_y:          dd 0
pt_b2_cw:           dd 0
pt_b2_ch:           dd 0
pt_b2_sy:           dd 0

pt_st_cx:           dd 0
pt_st_cy:           dd 0
pt_st_r:            dd 0
pt_st_r2:           dd 0
pt_st_col:          db 0
pt_st_rnd:          db 0

pt_x0:              dd 0
pt_y0:              dd 0
pt_x1:              dd 0
pt_y1:              dd 0
pt_ln_dx:           dd 0
pt_ln_dy:           dd 0
pt_ln_sx:           dd 0
pt_ln_sy:           dd 0
pt_ln_sz:           dd 1
pt_ln_col:          db 0
pt_ln_rnd:          db 1
pt_rx0:             dd 0
pt_rx1:             dd 0
pt_ry0:             dd 0
pt_ry1:             dd 0

pt_el_cx:           dd 0
pt_el_cy:           dd 0
pt_el_rx:           dd 0
pt_el_ry:           dd 0
pt_el_rx2:          dd 0
pt_el_ry2:          dd 0
pt_el_x:            dd 0
pt_el_y:            dd 0
pt_el_dx:           dd 0
pt_el_dy:           dd 0
pt_el_d:            dd 0

pt_ff_old:          db 0
pt_ff_new:          db 0
pt_ff_abv:          db 0
pt_ff_bel:          db 0
pt_tx_glyph:        dd 0

pt_nc_rgb:          dd 0
pt_nc_best_d:       dd 0

pt_ld_len:          dd 0
pt_ld_off:          dd 0
pt_ld_bpp:          dd 0
pt_ld_w:            dd 0
pt_ld_h:            dd 0
pt_ld_cw:           dd 0
pt_ld_ch:           dd 0
pt_ld_stride:       dd 0
pt_ld_pcnt:         dd 0
pt_ld_td:           db 0

paint_fn_buf:       times (PAINT_FN_MAX + 4) db 0
paint_text_buf:     times (PAINT_TXT_MAX + 4) db 0
pt_num_buf:         times 16 db 0
pt_tel_buf:         times 48 db 0

pt_tool_labels:
    dd str_pt_t0, str_pt_t1, str_pt_t2, str_pt_t3, str_pt_t4
    dd str_pt_t5, str_pt_t6, str_pt_t7, str_pt_t8, str_pt_t9

str_pt_t0:          db "Pen", 0
str_pt_t1:          db "Brs", 0
str_pt_t2:          db "Ers", 0
str_pt_t3:          db "Spr", 0
str_pt_t4:          db "Fil", 0
str_pt_t5:          db "Pik", 0
str_pt_t6:          db "Lin", 0
str_pt_t7:          db "Rec", 0
str_pt_t8:          db "Cir", 0
str_pt_t9:          db "Txt", 0

str_pt_load:        db "Load", 0
str_pt_save:        db "Save", 0
str_pt_b_undo:      db "Undo", 0
str_pt_b_redo:      db "Redo", 0
str_pt_clr:         db "Clr", 0
str_pt_flip:        db "Flip", 0
str_pt_inv:         db "Inv", 0
str_pt_out:         db "Out", 0
str_pt_sol:         db "Sol", 0
str_pt_1x:          db "1x", 0
str_pt_2x:          db "2x", 0
str_pt_grd:         db "Grd", 0
str_pt_up:          db "^", 0
str_pt_dn:          db "v", 0
str_pt_lt:          db "<", 0
str_pt_gt:          db ">", 0
str_pt_pen_lbl:     db "PEN", 0
str_pt_ers_lbl:     db "ERS", 0
str_pt_def_fn:      db "art.bmp", 0

str_pt_ready:       db "Ready (R-click=BG)", 0
str_pt_undo:        db "Undo", 0
str_pt_redo:        db "Redo", 0
str_pt_no_undo:     db "Nothing to undo", 0
str_pt_no_redo:     db "Nothing to redo", 0
str_pt_cleared:     db "Cleared canvas", 0
str_pt_flipped:     db "Flipped horizontally", 0
str_pt_inverted:    db "Inverted colors", 0
str_pt_filled:      db "Filled region", 0
str_pt_picked:      db "Picked color", 0
str_pt_txthint:     db "Text: type + Enter (Esc)", 0
str_pt_saved:       db "Saved BMP to HackFS!", 0
str_pt_loaded:      db "Loaded BMP from HackFS!", 0
str_pt_nofs:        db "ERR: Format HackFS in Files", 0
str_pt_save_err:    db "ERR: HackFS write failed", 0
str_pt_notfound:    db "ERR: File not found", 0
str_pt_badbmp:      db "ERR: Unsupported BMP", 0
