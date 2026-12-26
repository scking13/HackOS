; ============================================================================
; HackOS Kernel - Smart Cyber Calendar App (v0.2)
; ============================================================================
; Event slot layout at CAL_EVENTS_ADDR (64 slots x 64 bytes = 4096 bytes):
;   +0x00 dw year
;   +0x02 db month (1..12)
;   +0x03 db day   (1..31)
;   +0x04 db used  (0=free, 1=used)
;   +0x05 db[3] pad
;   +0x08 char text[56] (NUL-terminated)
; ============================================================================

CAL_MAX_EVENTS  equ 64
CAL_EVENT_SZ    equ 64
CAL_TEXT_MAX    equ 48

cal_init:
    pushad
    ; Clear event table
    mov edi, CAL_EVENTS_ADDR
    xor eax, eax
    mov ecx, (CAL_MAX_EVENTS * CAL_EVENT_SZ) / 4
    rep stosd

    ; Jump view & selection to live CMOS RTC date
    mov eax, [rtc_year]
    mov [cal_view_year], eax
    mov al, [rtc_month]
    mov [cal_view_month], al
    mov al, [rtc_day]
    mov [cal_sel_day], al

    ; Seed 2 helpful starter events on today's date
    mov eax, [rtc_year]
    movzx ebx, byte [rtc_month]
    movzx ecx, byte [rtc_day]
    mov esi, str_cal_seed1
    call cal_add_event_raw

    mov esi, str_cal_seed2
    call cal_add_event_raw

    mov byte [cal_input_buf], 0
    mov dword [cal_input_len], 0
    popad
    ret

; Add event (EAX=year, EBX=month, ECX=day, ESI=NUL-terminated text)
cal_add_event_raw:
    pushad
    mov edi, CAL_EVENTS_ADDR
    mov edx, CAL_MAX_EVENTS
.find_free:
    cmp byte [edi + 4], 0
    je .found
    add edi, CAL_EVENT_SZ
    dec edx
    jnz .find_free
    popad
    ret
.found:
    mov [edi + 0], ax
    mov [edi + 2], bl
    mov [edi + 3], cl
    mov byte [edi + 4], 1
    add edi, 8
    mov ecx, CAL_TEXT_MAX
.cp:
    lodsb
    mov [edi], al
    inc edi
    test al, al
    jz .done
    dec ecx
    jnz .cp
    mov byte [edi - 1], 0
.done:
    popad
    ret

; Check if date (EAX=year, EBX=month, ECX=day) has >= 1 event -> CF=1 if yes
cal_day_has_event:
    push edi
    push edx
    mov edi, CAL_EVENTS_ADDR
    mov edx, CAL_MAX_EVENTS
.loop:
    cmp byte [edi + 4], 1
    jne .next
    cmp word [edi + 0], ax
    jne .next
    cmp byte [edi + 2], bl
    jne .next
    cmp byte [edi + 3], cl
    jne .next
    pop edx
    pop edi
    stc
    ret
.next:
    add edi, CAL_EVENT_SZ
    dec edx
    jnz .loop
    pop edx
    pop edi
    clc
    ret

; Delete the last event matching selected date (cal_view_year/month, cal_sel_day)
cal_delete_last_event:
    pushad
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    xor ebp, ebp                        ; last matching slot pointer
    mov edi, CAL_EVENTS_ADDR
    mov edx, CAL_MAX_EVENTS
.scan:
    cmp byte [edi + 4], 1
    jne .next
    cmp word [edi + 0], ax
    jne .next
    cmp byte [edi + 2], bl
    jne .next
    cmp byte [edi + 3], cl
    jne .next
    mov ebp, edi
.next:
    add edi, CAL_EVENT_SZ
    dec edx
    jnz .scan
    test ebp, ebp
    jz .done
    mov byte [ebp + 4], 0
.done:
    popad
    ret

; Handle keyboard input when Calendar is active window
cal_handle_key:
    pushad
    cmp al, 0x81                        ; Left Arrow -> prev month
    je .prev_month
    cmp al, 0x82                        ; Right Arrow -> next month
    je .next_month
    cmp al, 8                           ; Backspace
    je .bs
    cmp al, 10                          ; Enter -> add event
    je .submit
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done

    mov ecx, [cal_input_len]
    cmp ecx, CAL_TEXT_MAX - 1
    jae .done
    mov [cal_input_buf + ecx], al
    inc ecx
    mov byte [cal_input_buf + ecx], 0
    mov [cal_input_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done

.bs:
    mov ecx, [cal_input_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [cal_input_buf + ecx], 0
    mov [cal_input_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done

.submit:
    cmp dword [cal_input_len], 0
    je .done
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    mov esi, cal_input_buf
    call cal_add_event_raw
    call fs_save_calendar
    mov byte [cal_input_buf], 0
    mov dword [cal_input_len], 0
    mov esi, melody_alarm
    call sound_play_melody
    mov byte [gui_full_dirty], 1
    jmp .done

.prev_month:
    call cal_prev_month
    jmp .done
.next_month:
    call cal_next_month
.done:
    popad
    ret

cal_prev_month:
    dec byte [cal_view_month]
    cmp byte [cal_view_month], 1
    jge .ok
    mov byte [cal_view_month], 12
    dec dword [cal_view_year]
.ok:
    mov byte [cal_sel_day], 1
    mov byte [gui_full_dirty], 1
    ret

cal_next_month:
    inc byte [cal_view_month]
    cmp byte [cal_view_month], 12
    jle .ok
    mov byte [cal_view_month], 1
    inc dword [cal_view_year]
.ok:
    mov byte [cal_sel_day], 1
    mov byte [gui_full_dirty], 1
    ret

; Handle client click at client-relative (EAX=cx, EBX=cy)
cal_handle_click:
    pushad

    ; Header row: y in [8..32)
    cmp ebx, 8
    jl .chk_grid
    cmp ebx, 32
    jge .chk_grid
    ; [<] button: x in [10..38)
    cmp eax, 10
    jl .done
    cmp eax, 38
    jge .chk_next
    call cal_prev_month
    jmp .done
.chk_next:
    ; [>] button: x in [210..238)
    cmp eax, 210
    jl .done
    cmp eax, 238
    jge .chk_today
    call cal_next_month
    jmp .done
.chk_today:
    ; [Today] button: x in [242..294)
    cmp eax, 242
    jl .done
    cmp eax, 294
    jge .done
    mov eax, [rtc_year]
    mov [cal_view_year], eax
    mov al, [rtc_month]
    mov [cal_view_month], al
    mov al, [rtc_day]
    mov [cal_sel_day], al
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_grid:
    ; Day grid: x in [10..290), y in [60..264) -> 7x6 cells of 40x34
    cmp eax, 10
    jl .done
    cmp eax, 290
    jge .chk_agenda_btns
    cmp ebx, 60
    jl .done
    cmp ebx, 264
    jge .done

    ; col = (eax - 10) / 40, row = (ebx - 60) / 34
    push eax
    push ebx
    sub eax, 10
    xor edx, edx
    mov ecx, 40
    div ecx
    mov esi, eax                        ; col 0..6
    pop ebx
    pop eax
    sub ebx, 60
    xor edx, edx
    mov ecx, 34
    div ecx
    imul eax, 7
    add eax, esi                        ; cell index 0..41
    push eax

    ; Compute first weekday & days in month
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    mov ecx, 1
    call cal_day_of_week                ; EAX = first_dow
    mov edi, eax
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    call cal_days_in_month              ; EAX = max_days
    mov ecx, eax
    pop eax

    sub eax, edi
    inc eax                             ; day number
    cmp eax, 1
    jl .done
    cmp eax, ecx
    jg .done
    mov [cal_sel_day], al
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_agenda_btns:
    ; Right agenda buttons: y in [306..330)
    cmp ebx, 306
    jl .done
    cmp ebx, 330
    jge .done
    ; [+Add]: x in [306..362)
    cmp eax, 306
    jl .done
    cmp eax, 362
    jge .chk_del
    mov al, 10
    call cal_handle_key
    jmp .done
.chk_del:
    ; [Del]: x in [368..416)
    cmp eax, 368
    jl .done
    cmp eax, 416
    jge .chk_chime
    call cal_delete_last_event
    call fs_save_calendar
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_chime:
    ; [Chime]: x in [422..486)
    cmp eax, 422
    jl .done
    cmp eax, 486
    jge .done
    mov esi, melody_alarm
    call sound_play_melody

.done:
    popad
    ret

; ----------------------------------------------------------------------------
; draw_client_calendar: EAX=cx, EBX=cy, ECX=cw, EDX=ch
; ----------------------------------------------------------------------------
draw_client_calendar:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    ; Fill dark-cyber or classic light panel background
    mov esi, [thm_panel_bg]
    call gfx_fill_rect

    ; --- Header controls ---
    ; [<] button
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 8
    mov ecx, 28
    mov edx, 22
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    add eax, 10
    add ebx, 3
    mov esi, str_cal_lt
    mov edi, COL_BLACK
    call gfx_draw_string

    ; Month YYYY title
    mov eax, [cli_x]
    add eax, 56
    mov ebx, [cli_y]
    add ebx, 11
    movzx edx, byte [cal_view_month]
    mov esi, [cal_month_names + (edx-1)*4]
    mov edi, [thm_accent]
    call gfx_draw_string
    push eax
    call str_len
    pop edx
    lea eax, [edx + eax*8 + 8]
    push eax
    mov eax, [cal_view_year]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; [>] button
    mov eax, [cli_x]
    add eax, 210
    mov ebx, [cli_y]
    add ebx, 8
    mov ecx, 28
    mov edx, 22
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    add eax, 10
    add ebx, 3
    mov esi, str_cal_gt
    mov edi, COL_BLACK
    call gfx_draw_string

    ; [Today] button
    mov eax, [cli_x]
    add eax, 242
    mov ebx, [cli_y]
    add ebx, 8
    mov ecx, 52
    mov edx, 22
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    add eax, 6
    add ebx, 3
    mov esi, str_cal_today
    mov edi, COL_BLACK
    call gfx_draw_string

    ; Weekday header row
    mov eax, [cli_x]
    add eax, 22
    mov ebx, [cli_y]
    add ebx, 40
    mov esi, str_cal_dow
    mov edi, [thm_accent]
    call gfx_draw_string

    ; Compute first_dow & days_in_month
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    mov ecx, 1
    call cal_day_of_week
    mov [cal_first_dow], eax
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    call cal_days_in_month
    mov [cal_max_days], eax

    ; Draw 7x6 day cells
    xor ecx, ecx                        ; cell index 0..41
.cell_loop:
    mov eax, ecx
    xor edx, edx
    mov ebx, 7
    div ebx                             ; EAX = row (0..5), EDX = col (0..6)

    ; Cell pixel coords
    imul edx, 40
    add edx, [cli_x]
    add edx, 10                         ; cell X
    imul eax, 34
    add eax, [cli_y]
    add eax, 60                         ; cell Y
    mov [cal_cell_x], edx
    mov [cal_cell_y], eax

    ; Day number = cell_idx - first_dow + 1
    mov eax, ecx
    sub eax, [cal_first_dow]
    inc eax
    mov [cal_cell_day], eax

    ; Draw cell background
    push ecx
    mov eax, [cal_cell_x]
    mov ebx, [cal_cell_y]
    mov ecx, 38
    mov edx, 32

    ; Check if valid day in month
    mov esi, [cal_cell_day]
    cmp esi, 1
    jl .cell_empty
    cmp esi, [cal_max_days]
    jg .cell_empty

    ; Determine highlight: Selected / Today / Normal
    mov esi, [thm_cell_bg]
    mov edi, [thm_panel_fg]

    mov ebp, [cal_view_year]
    cmp ebp, [rtc_year]
    jne .chk_sel
    movzx ebp, byte [cal_view_month]
    cmp ebp, [rtc_month]
    jne .chk_sel
    push eax
    mov eax, [cal_cell_day]
    cmp al, [rtc_day]
    pop eax
    jne .chk_sel
    mov esi, [thm_today_bg]             ; Today highlight
    mov edi, COL_BLACK

.chk_sel:
    push eax
    mov eax, [cal_cell_day]
    cmp al, [cal_sel_day]
    pop eax
    jne .paint_cell
    mov esi, [thm_sel_bg]               ; Selected day highlight
    mov edi, COL_BLACK

.paint_cell:
    push edi
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline
    pop edi

    ; Draw day number centered inside cell
    push edi
    mov eax, [cal_cell_day]
    mov edi, num_buf
    call fmt_dec
    pop edi
    mov eax, [cal_cell_x]
    add eax, 10
    mov ebx, [cal_cell_y]
    add ebx, 4
    mov esi, num_buf
    call gfx_draw_string

    ; Draw event indicator dot if this day has an event
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    mov ecx, [cal_cell_day]
    call cal_day_has_event
    jnc .cell_done
    mov eax, [cal_cell_x]
    add eax, 14
    mov ebx, [cal_cell_y]
    add ebx, 23
    mov ecx, 10
    mov edx, 5
    mov esi, 0x00FF2090                 ; neon magenta event marker
    call gfx_fill_rect
    jmp .cell_done

.cell_empty:
    mov esi, [thm_cell_dim]
    call gfx_fill_rect
.cell_done:
    pop ecx
    inc ecx
    cmp ecx, 42
    jb .cell_loop

    ; --- Digital Cyber RTC Clock Box below grid ---
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 276
    mov ecx, 278
    mov edx, 64
    mov esi, 0x0007121A
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    call gfx_rect_outline

    ; Format "HH:MM:SS"
    mov edi, cal_clock_buf
    mov al, [rtc_hour]
    call fmt_dec2
    mov byte [edi + 2], ':'
    add edi, 3
    mov al, [rtc_min]
    call fmt_dec2
    mov byte [edi + 2], ':'
    add edi, 3
    mov al, [rtc_sec]
    call fmt_dec2
    mov eax, [cli_x]
    add eax, 24
    mov ebx, [cli_y]
    add ebx, 286
    mov esi, cal_clock_buf
    mov edi, 0x0000F0FF
    call gfx_draw_string

    ; Date beside clock: YYYY-MM-DD
    mov edi, cal_date_buf
    mov eax, [rtc_year]
    call fmt_dec
    mov byte [edi + 4], '-'
    add edi, 5
    mov al, [rtc_month]
    call fmt_dec2
    mov byte [edi + 2], '-'
    add edi, 3
    mov al, [rtc_day]
    call fmt_dec2
    mov eax, [cli_x]
    add eax, 120
    mov ebx, [cli_y]
    add ebx, 286
    mov esi, cal_date_buf
    mov edi, 0x00B8C6D0
    call gfx_draw_string

    ; Mini status strip inside clock box
    mov eax, [cli_x]
    add eax, 24
    mov ebx, [cli_y]
    add ebx, 312
    mov esi, str_cal_strip
    mov edi, 0x0050E890
    call gfx_draw_string

    ; --- Right Agenda Panel ---
    mov eax, [cli_x]
    add eax, 300
    mov ebx, [cli_y]
    add ebx, 8
    mov edx, 332
    mov esi, [thm_grid_line]
    call gfx_vline

    ; Agenda Header: "AGENDA YYYY-MM-DD"
    mov eax, [cli_x]
    add eax, 308
    mov ebx, [cli_y]
    add ebx, 11
    mov esi, str_cal_agenda
    mov edi, [thm_accent]
    call gfx_draw_string

    mov edi, cal_date_buf
    mov eax, [cal_view_year]
    call fmt_dec
    mov byte [edi + 4], '-'
    add edi, 5
    mov al, [cal_view_month]
    call fmt_dec2
    mov byte [edi + 2], '-'
    add edi, 3
    mov al, [cal_sel_day]
    call fmt_dec2
    mov eax, [cli_x]
    add eax, 368
    mov ebx, [cli_y]
    add ebx, 11
    mov esi, cal_date_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; List events matching selected date
    mov eax, [cli_x]
    add eax, 308
    mov ebx, [cli_y]
    add ebx, 38
    mov [cal_list_x], eax
    mov [cal_list_y], ebx
    mov dword [cal_shown], 0

    mov edi, CAL_EVENTS_ADDR
    mov ecx, CAL_MAX_EVENTS
.ev_loop:
    cmp dword [cal_shown], 9
    jae .ev_done
    cmp byte [edi + 4], 1
    jne .ev_next
    mov eax, [cal_view_year]
    cmp word [edi + 0], ax
    jne .ev_next
    mov al, [cal_view_month]
    cmp byte [edi + 2], al
    jne .ev_next
    mov al, [cal_sel_day]
    cmp byte [edi + 3], al
    jne .ev_next

    ; Draw bullet + event text (truncated to 20 chars for crisp fit)
    push ecx
    push edi
    mov eax, [cal_list_x]
    mov ebx, [cal_list_y]
    mov ecx, 6
    mov edx, 6
    add ebx, 5
    mov esi, 0x00FF2090
    call gfx_fill_rect

    mov eax, [cal_list_x]
    add eax, 10
    mov ebx, [cal_list_y]
    add edi, 8
    mov esi, edi
    mov ecx, 21
.ev_ch:
    push ecx
    mov cl, [esi]
    test cl, cl
    jz .ev_ch_end
    push esi
    mov esi, [thm_panel_fg]
    call gfx_draw_char
    pop esi
    add eax, 8
    inc esi
    pop ecx
    loop .ev_ch
    jmp .ev_ch_done
.ev_ch_end:
    pop ecx
.ev_ch_done:
    add dword [cal_list_y], 22
    inc dword [cal_shown]
    pop edi
    pop ecx
.ev_next:
    add edi, CAL_EVENT_SZ
    dec ecx
    jnz .ev_loop
.ev_done:

    cmp dword [cal_shown], 0
    jne .draw_input
    mov eax, [cal_list_x]
    mov ebx, [cal_list_y]
    mov esi, str_cal_none
    mov edi, 0x00708090
    call gfx_draw_string

    ; Quick-Add text input box
.draw_input:
    mov eax, [cli_x]
    add eax, 306
    mov ebx, [cli_y]
    add ebx, 276
    mov ecx, 180
    mov edx, 24
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    call gfx_rect_outline

    add eax, 6
    add ebx, 4
    mov esi, cal_input_buf
    mov edi, COL_BLACK
    call gfx_draw_string

    ; Blinking caret when Calendar is active
    cmp dword [cur_win_active], 1
    jne .draw_btns
    cmp byte [cursor_blink], 1
    jne .draw_btns
    mov esi, cal_input_buf
    call str_len
    lea eax, [eax*8]
    add eax, [cli_x]
    add eax, 312
    mov ebx, [cli_y]
    add ebx, 280
    mov ecx, 2
    mov edx, 16
    mov esi, COL_BLACK
    call gfx_fill_rect

.draw_btns:
    ; [+Add]
    mov eax, [cli_x]
    add eax, 306
    mov ebx, [cli_y]
    add ebx, 306
    mov ecx, 56
    mov edx, 24
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    add eax, 12
    add ebx, 4
    mov esi, str_cal_add
    mov edi, COL_BLACK
    call gfx_draw_string

    ; [Del]
    mov eax, [cli_x]
    add eax, 368
    mov ebx, [cli_y]
    add ebx, 306
    mov ecx, 48
    mov edx, 24
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    add eax, 12
    add ebx, 4
    mov esi, str_cal_del
    mov edi, COL_BLACK
    call gfx_draw_string

    ; [Chime]
    mov eax, [cli_x]
    add eax, 422
    mov ebx, [cli_y]
    add ebx, 306
    mov ecx, 64
    mov edx, 24
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    add eax, 12
    add ebx, 4
    mov esi, str_cal_chime
    mov edi, COL_BLACK
    call gfx_draw_string

    ; Bottom tip
    mov eax, [cli_x]
    add eax, 12
    mov ebx, [cli_y]
    add ebx, 354
    mov esi, str_cal_tip
    mov edi, 0x007090A0
    call gfx_draw_string

    popad
    ret

; ----------------------------------------------------------------------------
; Calendar State & Strings
; ----------------------------------------------------------------------------
cal_view_year:  dd 2026
cal_view_month: db 1
cal_sel_day:    db 1
cal_first_dow:  dd 0
cal_max_days:   dd 31
cal_cell_x:     dd 0
cal_cell_y:     dd 0
cal_cell_day:   dd 0
cal_list_x:     dd 0
cal_list_y:     dd 0
cal_shown:      dd 0

cal_input_len:  dd 0
cal_input_buf:  times 56 db 0
cal_clock_buf:  times 12 db 0
cal_date_buf:   times 16 db 0

cal_month_names:
    dd str_m1, str_m2, str_m3, str_m4, str_m5, str_m6
    dd str_m7, str_m8, str_m9, str_m10, str_m11, str_m12

str_m1:  db "JANUARY", 0
str_m2:  db "FEBRUARY", 0
str_m3:  db "MARCH", 0
str_m4:  db "APRIL", 0
str_m5:  db "MAY", 0
str_m6:  db "JUNE", 0
str_m7:  db "JULY", 0
str_m8:  db "AUGUST", 0
str_m9:  db "SEPTEMBER", 0
str_m10: db "OCTOBER", 0
str_m11: db "NOVEMBER", 0
str_m12: db "DECEMBER", 0

str_cal_lt:     db "<", 0
str_cal_gt:     db ">", 0
str_cal_today:  db "Today", 0
str_cal_dow:    db "SU   MO   TU   WE   TH   FR   SA", 0
str_cal_agenda: db "AGENDA", 0
str_cal_none:   db "(no events)", 0
str_cal_add:    db "+Add", 0
str_cal_del:    db "Del", 0
str_cal_chime:  db "Chime", 0
str_cal_strip:  db "RTC:LIVE | WACF:RDY | X41", 0
str_cal_tip:    db "Click day | Arrows=Month | Type+Enter to add", 0

str_cal_seed1:  db "09:00 Boot Check OK", 0
str_cal_seed2:  db "14:00 Test WACF004", 0
