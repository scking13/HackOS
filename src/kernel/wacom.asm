; ============================================================================
; HackOS Kernel - WACF004 Wacom ISDV4 Serial Digitizer Driver (v0.3)
; ============================================================================
; - Probes UART ports in ThinkPad X41 Tablet order: 0x0200 (IRQ 5), 0x03F8
;   (COM1/IRQ 4), 0x02F8 (COM2/IRQ 3), 0x03E8 (COM3/IRQ 4).
; - 1-byte RX FIFO trigger (FCR=0x07) + MCR=0x0B (DTR+RTS+OUT2) for low latency.
; - Extended settle/query wait so real WACF004 hardware replies reliably.
; - Exact affine min/max calibration + nearest-pixel rounding (zero truncation
;   drift, zero auto-drift after query/calibration) + 2-point interactive wizard.
; ============================================================================

WACOM_MAX_RAW   equ 11
CAL_MARGIN_PX   equ 64

wacom_init:
    pushad
    mov word [wacom_port], 0
    mov dword [wacom_baud], 19200
    mov byte [wacom_found], 0
    mov byte [wacom_query_ok], 0
    mov dword [wacom_status_ptr], str_wac_none
    mov dword [wacom_idx], 0
    mov dword [wacom_expect_len], 9
    mov dword [pen_max_x], 24576
    mov dword [pen_max_y], 18432
    mov dword [pen_cal_min_x], 0
    mov dword [pen_cal_max_x], 24576
    mov dword [pen_cal_min_y], 0
    mov dword [pen_cal_max_y], 18432
    mov byte [pen_calibrated], 0
    mov byte [pen_cal_mode], 0
    mov dword [pen_max_press], 255
    mov byte [pen_in_prox], 0
    mov byte [pen_buttons], 0
    mov byte [pen_prev_tip], 0
    mov byte [pen_eraser], 0
    mov dword [pen_pressure], 0

    xor ecx, ecx
.probe_loop:
    movzx edx, word [wacom_ports + ecx*2]
    test dx, dx
    jz .not_found
    call uart_probe
    jc .found_uart
    inc ecx
    jmp .probe_loop

.found_uart:
    mov [wacom_port], dx
    mov byte [wacom_found], 1
    mov dword [wacom_status_ptr], str_wac_stream

    mov eax, 19200
    mov bx, 6
    call uart_configure
    call wacom_send_query_wait
    jc .query_success

    mov eax, 38400
    mov bx, 3
    call uart_configure
    call wacom_send_query_wait
    jc .query_success

    ; Fallback: 19200 baud streaming
    mov eax, 19200
    mov bx, 6
    call uart_configure
    jmp .enable_stream

.query_success:
    mov dword [wacom_status_ptr], str_wac_ok

.enable_stream:
    mov dx, [wacom_port]
    mov al, '1'
    call uart_write_byte
    add dx, 1
    mov al, 0x01
    out dx, al

.not_found:
    popad
    ret

wacom_reprobe:
    pushfd
    cli
    call wacom_init
    popfd
    ret

wacom_start_calibrate:
    mov byte [pen_cal_mode], 1
    mov byte [pen_prev_tip], 0
    mov byte [gui_full_dirty], 1
    ret

wacom_reset_cal:
    mov byte [pen_swap_xy], 0
    mov byte [pen_flip_x], 0
    mov byte [pen_flip_y], 0
    mov byte [pen_calibrated], 0
    mov byte [pen_cal_mode], 0
    mov dword [pen_cal_min_x], 0
    mov dword [pen_cal_min_y], 0
    mov eax, [pen_max_x]
    mov [pen_cal_max_x], eax
    mov eax, [pen_max_y]
    mov [pen_cal_max_y], eax
    call fs_save_wacom
    mov byte [gui_full_dirty], 1
    ret

uart_probe:
    push eax
    push edx
    add dx, 7
    mov al, 0xA5
    out dx, al
    out 0x80, al
    in al, dx
    cmp al, 0xA5
    jne .nope
    mov al, 0x5A
    out dx, al
    out 0x80, al
    in al, dx
    cmp al, 0x5A
    jne .nope
    pop edx
    pop eax
    stc
    ret
.nope:
    pop edx
    pop eax
    clc
    ret

uart_configure:
    push eax
    push edx
    mov [wacom_baud], eax

    add dx, 1
    xor al, al
    out dx, al                          ; IER = 0

    add dx, 2
    mov al, 0x80
    out dx, al                          ; LCR DLAB = 1

    sub dx, 3
    mov al, bl
    out dx, al                          ; DLL
    inc dx
    mov al, bh
    out dx, al                          ; DLH

    add dx, 2
    mov al, 0x03
    out dx, al                          ; LCR 8N1

    dec dx
    mov al, 0x07
    out dx, al                          ; FCR enable + clear + 1-byte trigger

    add dx, 2
    mov al, 0x0B
    out dx, al                          ; MCR DTR + RTS + OUT2

    pop edx
    pop eax
    ret

uart_write_byte:
    push eax
    push ecx
    push edx
    push eax
    add dx, 5
    mov ecx, 50000
.w:
    in al, dx
    test al, 0x20
    jnz .send
    dec ecx
    jnz .w
.send:
    sub dx, 5
    pop eax
    out dx, al
    pop edx
    pop ecx
    pop eax
    ret

; Extended settle/query wait (~120ms) for real ThinkPad X41 WACF004
wacom_send_query_wait:
    push eax
    push ecx
    push edx
    mov dx, [wacom_port]
    mov al, '0'                         ; ISDV4 Stop
    call uart_write_byte

    mov ecx, 50000
.dly1:
    out 0x80, al
    dec ecx
    jnz .dly1
    call wacom_poll

    mov dword [wacom_idx], 0
    mov byte [wacom_query_ok], 0
    mov dx, [wacom_port]
    mov al, '*'                         ; ISDV4 Query
    call uart_write_byte

    mov ecx, 100000
.wait_q:
    call wacom_poll
    cmp byte [wacom_query_ok], 1
    je .got_q
    out 0x80, al
    dec ecx
    jnz .wait_q
    pop edx
    pop ecx
    pop eax
    clc
    ret
.got_q:
    pop edx
    pop ecx
    pop eax
    stc
    ret

irq_wacom_serial:
    pushad
    push ds
    push es
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    cld
    mov dx, [wacom_port]
    test dx, dx
    jz .eoi

    inc dword [wacom_irq_count]

    push edx
    add dx, 2
    in al, dx
    pop edx

WACOM_RX_SZ     equ 512
WACOM_RX_MASK   equ 511

.drain:
    push edx
    add dx, 5
    in al, dx
    pop edx
    test al, 0x01
    jz .eoi
    in al, dx
    ; Enqueue into 512-byte ring buffer (defer parsing & fs_save_wacom to main_loop)
    mov ecx, [wacom_rx_head]
    lea ebx, [ecx + 1]
    and ebx, WACOM_RX_MASK
    cmp ebx, [wacom_rx_tail]
    je .drain
    mov [wacom_rx_ring + ecx], al
    mov [wacom_rx_head], ebx
    jmp .drain

.eoi:
    mov al, 0x20
    out 0x20, al
    pop es
    pop ds
    popad
    iretd

wacom_poll:
    pushad
    ; 1. Drain IRQ-buffered serial bytes first
.ring_l:
    mov ecx, [wacom_rx_tail]
    cmp ecx, [wacom_rx_head]
    je .uart_l
    mov al, [wacom_rx_ring + ecx]
    inc ecx
    and ecx, WACOM_RX_MASK
    mov [wacom_rx_tail], ecx
    call wacom_feed_byte
    jmp .ring_l

    ; 2. Also drain any pending UART bytes directly (pre-sti query / fallback)
.uart_l:
    mov dx, [wacom_port]
    test dx, dx
    jz .done
.loop:
    push edx
    add dx, 5
    in al, dx
    pop edx
    test al, 0x01
    jz .done
    in al, dx
    call wacom_feed_byte
    jmp .loop
.done:
    popad
    ret

wacom_feed_byte:
    pushad
    test al, 0x80
    jz .not_lead

    mov [wacom_buf + 0], al
    mov dword [wacom_idx], 1
    mov bl, al
    and bl, 0xC0
    cmp bl, 0xC0
    je .is_q
    mov dword [wacom_expect_len], 9
    jmp .done
.is_q:
    mov dword [wacom_expect_len], 11
    jmp .done

.not_lead:
    mov ecx, [wacom_idx]
    test ecx, ecx
    jz .sync_err
    cmp ecx, WACOM_MAX_RAW
    jae .sync_err
    mov [wacom_buf + ecx], al
    inc ecx
    mov [wacom_idx], ecx
    cmp ecx, [wacom_expect_len]
    jb .done

    mov dword [wacom_idx], 0
    cmp dword [wacom_expect_len], 11
    je .parse_query
    jmp .parse_pen

.sync_err:
    inc dword [wacom_err_count]
    mov dword [wacom_idx], 0
    jmp .done

.parse_query:
    movzx eax, byte [wacom_buf + 1]
    and eax, 0x7F
    shl eax, 9
    movzx ebx, byte [wacom_buf + 2]
    and ebx, 0x7F
    shl ebx, 2
    or eax, ebx
    movzx ebx, byte [wacom_buf + 6]
    and ebx, 0x60
    shr ebx, 5
    or eax, ebx
    cmp eax, 100
    jb .q_y
    mov [pen_max_x], eax
    cmp byte [pen_calibrated], 1
    je .q_y
    mov dword [pen_cal_min_x], 0
    mov [pen_cal_max_x], eax
.q_y:
    movzx eax, byte [wacom_buf + 3]
    and eax, 0x7F
    shl eax, 9
    movzx ebx, byte [wacom_buf + 4]
    and ebx, 0x7F
    shl ebx, 2
    or eax, ebx
    movzx ebx, byte [wacom_buf + 6]
    and ebx, 0x18
    shr ebx, 3
    or eax, ebx
    cmp eax, 100
    jb .q_p
    mov [pen_max_y], eax
    cmp byte [pen_calibrated], 1
    je .q_p
    mov dword [pen_cal_min_y], 0
    mov [pen_cal_max_y], eax
.q_p:
    movzx eax, byte [wacom_buf + 5]
    and eax, 0x7F
    movzx ebx, byte [wacom_buf + 6]
    and ebx, 0x07
    shl ebx, 7
    or eax, ebx
    cmp eax, 16
    jb .q_done
    mov [pen_max_press], eax
.q_done:
    mov byte [wacom_query_ok], 1
    mov dword [wacom_status_ptr], str_wac_ok
    jmp .done

.parse_pen:
    mov esi, wacom_buf
    mov edi, wacom_last_raw
    mov ecx, 9
    rep movsb

    inc dword [wacom_pkt_count]
    mov dword [wacom_status_ptr], str_wac_ok

    ; Byte 0 flags
    mov al, [wacom_buf + 0]
    mov [pen_flags], al
    xor bl, bl
    test al, 0x20
    jz .set_prox
    mov bl, 1
.set_prox:
    mov [pen_in_prox], bl

    xor bh, bh
    test al, 0x01
    jz .chk_f1
    or bh, 1
.chk_f1:
    test al, 0x02
    jz .chk_f2
    or bh, 2
.chk_f2:
    mov [pen_buttons], bh
    xor bl, bl
    test al, 0x04
    jz .set_er
    mov bl, 1
.set_er:
    mov [pen_eraser], bl

    ; Decode raw X/Y & pressure (exact Linux wacom_w8001.c)
    movzx eax, byte [wacom_buf + 1]
    and eax, 0x7F
    shl eax, 9
    movzx ebx, byte [wacom_buf + 2]
    and ebx, 0x7F
    shl ebx, 2
    or eax, ebx
    movzx ebx, byte [wacom_buf + 6]
    and ebx, 0x60
    shr ebx, 5
    or eax, ebx
    mov [pen_raw_x], eax

    movzx eax, byte [wacom_buf + 3]
    and eax, 0x7F
    shl eax, 9
    movzx ebx, byte [wacom_buf + 4]
    and ebx, 0x7F
    shl ebx, 2
    or eax, ebx
    movzx ebx, byte [wacom_buf + 6]
    and ebx, 0x18
    shr ebx, 3
    or eax, ebx
    mov [pen_raw_y], eax

    movzx eax, byte [wacom_buf + 5]
    and eax, 0x7F
    movzx ebx, byte [wacom_buf + 6]
    and ebx, 0x07
    shl ebx, 7
    or eax, ebx
    mov [pen_pressure], eax

    ; If calibrating, intercept tip-down edge (0 -> 1)
    mov al, [pen_buttons]
    and al, 1
    mov ah, [pen_prev_tip]
    mov [pen_prev_tip], al

    cmp byte [pen_cal_mode], 0
    je .normal_map
    cmp al, 1
    jne .done
    cmp ah, 0
    jne .done
    call wacom_cal_record_tap
    jmp .done

.normal_map:
    ; Combine with PS/2 buttons atomically against IRQ12
    pushfd
    cli
    mov al, [ps2_buttons]
    or al, [pen_buttons]
    mov [mouse_buttons], al
    popfd
    ; Do not snap cursor to (0,0) when stylus lifts out of proximity
    cmp byte [pen_in_prox], 1
    jne .done

    ; Stop auto-drifting max once query succeeded or calibrated
    cmp byte [wacom_query_ok], 1
    je .map_affine
    cmp byte [pen_calibrated], 1
    je .map_affine
    mov eax, [pen_raw_x]
    cmp eax, [pen_max_x]
    jbe .dr_y
    mov [pen_max_x], eax
    mov [pen_cal_max_x], eax
.dr_y:
    mov eax, [pen_raw_y]
    cmp eax, [pen_max_y]
    jbe .map_affine
    mov [pen_max_y], eax
    mov [pen_cal_max_y], eax

.map_affine:
    ; Load raw (eax, ebx) and calibration bounds
    mov eax, [pen_raw_x]
    mov ebx, [pen_raw_y]
    mov ecx, [pen_cal_min_x]
    mov edx, [pen_cal_max_x]
    mov esi, [pen_cal_min_y]
    mov edi, [pen_cal_max_y]

    ; Swap axes first if enabled
    cmp byte [pen_swap_xy], 1
    jne .no_swap
    xchg eax, ebx
    xchg ecx, esi
    xchg edx, edi
.no_swap:
    ; --- Map X: EAX in [ECX..EDX] -> [0..screen_w-1] rounded ---
    push ebx
    push esi
    push edi
    ; Clamp X
    cmp eax, ecx
    jae .cx_lo
    mov eax, ecx
.cx_lo:
    cmp eax, edx
    jbe .cx_hi
    mov eax, edx
.cx_hi:
    mov ebp, edx
    sub ebp, ecx                        ; span_x
    test ebp, ebp
    jnz .sx_span
    mov ebp, 1
.sx_span:
    cmp byte [pen_flip_x], 1
    jne .x_norm
    neg eax
    add eax, edx                        ; edx - clamped
    jmp .x_scale
.x_norm:
    sub eax, ecx                        ; clamped - ecx
.x_scale:
    mov ecx, [screen_w]
    dec ecx
    mul ecx                             ; EDX:EAX = val * (screen_w - 1)
    mov ebx, ebp
    shr ebx, 1                          ; + span / 2 (nearest-pixel rounding!)
    add eax, ebx
    adc edx, 0
    div ebp
    cmp eax, [screen_w]
    jb .x_out
    mov eax, [screen_w]
    dec eax
.x_out:
    mov [mouse_x], eax
    pop edi
    pop esi
    pop ebx

    ; --- Map Y: EBX in [ESI..EDI] -> [0..screen_h-1] rounded ---
    mov eax, ebx
    cmp eax, esi
    jae .cy_lo
    mov eax, esi
.cy_lo:
    cmp eax, edi
    jbe .cy_hi
    mov eax, edi
.cy_hi:
    mov ebp, edi
    sub ebp, esi                        ; span_y
    test ebp, ebp
    jnz .sy_span
    mov ebp, 1
.sy_span:
    cmp byte [pen_flip_y], 1
    jne .y_norm
    neg eax
    add eax, edi
    jmp .y_scale
.y_norm:
    sub eax, esi
.y_scale:
    mov ecx, [screen_h]
    dec ecx
    mul ecx
    mov ebx, ebp
    shr ebx, 1
    add eax, ebx
    adc edx, 0
    div ebp
    cmp eax, [screen_h]
    jb .y_out
    mov eax, [screen_h]
    dec eax
.y_out:
    mov [mouse_y], eax

    mov byte [gui_cursor_dirty], 1

.done:
    popad
    ret

; Records tap during 2-point interactive calibration (TL @ 64,64; BR @ w-64,h-64)
wacom_cal_record_tap:
    pushad
    cmp byte [pen_cal_mode], 1
    jne .step2
    mov eax, [pen_raw_x]
    mov [cal_pt1_x], eax
    mov eax, [pen_raw_y]
    mov [cal_pt1_y], eax
    mov byte [pen_cal_mode], 2
    mov esi, melody_alarm
    call sound_play_melody
    mov byte [gui_full_dirty], 1
    popad
    ret

.step2:
    mov eax, [pen_raw_x]
    mov [cal_pt2_x], eax
    mov eax, [pen_raw_y]
    mov [cal_pt2_y], eax

    ; Calibrate X axis (extrapolate from 64 .. screen_w-64)
    mov eax, [cal_pt1_x]
    mov ebx, [cal_pt2_x]
    cmp eax, ebx
    jbe .cx_pos
    xchg eax, ebx
    mov byte [pen_flip_x], 1
    jmp .cx_calc
.cx_pos:
    mov byte [pen_flip_x], 0
.cx_calc:
    ; span = ebx - eax, margin = (64 * span) / (screen_w - 128)
    mov ecx, ebx
    sub ecx, eax
    cmp ecx, 200
    jb .cx_skip
    push eax
    push ebx
    mov eax, ecx
    mov edx, CAL_MARGIN_PX
    mul edx
    mov ecx, [screen_w]
    sub ecx, CAL_MARGIN_PX * 2
    div ecx                             ; EAX = margin
    mov ecx, eax
    pop ebx
    pop eax
    sub eax, ecx
    jns .cx_min_ok
    xor eax, eax
.cx_min_ok:
    add ebx, ecx
    mov [pen_cal_min_x], eax
    mov [pen_cal_max_x], ebx
.cx_skip:

    ; Calibrate Y axis (extrapolate from 64 .. screen_h-64)
    mov eax, [cal_pt1_y]
    mov ebx, [cal_pt2_y]
    cmp eax, ebx
    jbe .cy_pos
    xchg eax, ebx
    mov byte [pen_flip_y], 1
    jmp .cy_calc
.cy_pos:
    mov byte [pen_flip_y], 0
.cy_calc:
    mov ecx, ebx
    sub ecx, eax
    cmp ecx, 200
    jb .cy_skip
    push eax
    push ebx
    mov eax, ecx
    mov edx, CAL_MARGIN_PX
    mul edx
    mov ecx, [screen_h]
    sub ecx, CAL_MARGIN_PX * 2
    div ecx
    mov ecx, eax
    pop ebx
    pop eax
    sub eax, ecx
    jns .cy_min_ok
    xor eax, eax
.cy_min_ok:
    add ebx, ecx
    mov [pen_cal_min_y], eax
    mov [pen_cal_max_y], ebx
.cy_skip:

    mov byte [pen_calibrated], 1
    mov byte [pen_cal_mode], 0
    call fs_save_wacom
    mov esi, melody_wifi_ok
    call sound_play_melody
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; Wacom State
; ----------------------------------------------------------------------------
wacom_ports:        dw 0x0200, 0x03F8, 0x02F8, 0x03E8, 0
wacom_port:         dw 0
wacom_baud:         dd 19200
wacom_found:        db 0
wacom_query_ok:     db 0
wacom_status_ptr:   dd str_wac_none
wacom_idx:          dd 0
wacom_expect_len:   dd 9
wacom_buf:          times WACOM_MAX_RAW db 0
wacom_last_raw:     times 9 db 0
wacom_rx_head:      dd 0
wacom_rx_tail:      dd 0

wacom_irq_count:    dd 0
wacom_pkt_count:    dd 0
wacom_err_count:    dd 0

pen_in_prox:        db 0
pen_flags:          db 0
pen_buttons:        db 0
pen_prev_tip:       db 0
pen_eraser:         db 0
pen_swap_xy:        db 0
pen_flip_x:         db 0
pen_flip_y:         db 0
pen_calibrated:     db 0
pen_cal_mode:       db 0                ; 0=off, 1=wait TL, 2=wait BR

pen_raw_x:          dd 0
pen_raw_y:          dd 0
pen_max_x:          dd 24576
pen_max_y:          dd 18432
pen_cal_min_x:      dd 0
pen_cal_max_x:      dd 24576
pen_cal_min_y:      dd 0
pen_cal_max_y:      dd 18432
cal_pt1_x:          dd 0
cal_pt1_y:          dd 0
cal_pt2_x:          dd 0
cal_pt2_y:          dd 0
pen_pressure:       dd 0
pen_max_press:      dd 255

str_wac_none:       db "NO UART DETECTED", 0
str_wac_stream:     db "STREAMING (19200)", 0
str_wac_ok:         db "QUERY OK / LIVE", 0
