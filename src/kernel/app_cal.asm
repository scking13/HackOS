; ============================================================================
; HackOS Kernel - Full-Screen Smart Cyber Calendar v2.0 + Gmail Sync
; ============================================================================
; Event slot layout at CAL_EVENTS_V2_ADDR (128 slots x 256 B = 32,768 bytes):
;   +0x00 dw year
;   +0x02 db month (1..12)
;   +0x03 db day   (1..31)
;   +0x04 db flags (CEF_USED=1, CEF_ALLDAY=2, CEF_GOOGLE=4, CEF_DIRTY=8)
;   +0x05 db start_hour (0..23)
;   +0x06 db start_min  (0..59)
;   +0x07 db end_hour   (0..23)
;   +0x08 db end_min    (0..59)
;   +0x09 db color_idx  (0..5)
;   +0x0A db[6] pad
;   +0x10 char title[64] (NUL-terminated)
;   +0x50 char loc[48]   (NUL-terminated)
;   +0x80 char gid[96]   (Google Event ID or iCal UID)
;   +0xE0 db[32] reserved
; ============================================================================

CAL_MAX_EVENTS      equ 128
CAL_EVENT_SZ        equ 256
CAL_TITLE_MAX       equ 64
CAL_LOC_MAX         equ 48

CE_YEAR             equ 0x00
CE_MONTH            equ 0x02
CE_DAY              equ 0x03
CE_FLAGS            equ 0x04
CE_SHOUR            equ 0x05
CE_SMIN             equ 0x06
CE_EHOUR            equ 0x07
CE_EMIN             equ 0x08
CE_COLOR            equ 0x09
CE_TITLE            equ 0x10
CE_LOC              equ 0x50
CE_GID              equ 0x80

CEF_USED            equ 1
CEF_ALLDAY          equ 2
CEF_GOOGLE          equ 4
CEF_DIRTY           equ 8

cal_init:
    pushad
    mov edi, CAL_EVENTS_V2_ADDR
    xor eax, eax
    mov ecx, (CAL_MAX_EVENTS * CAL_EVENT_SZ) / 4
    rep stosd

    mov eax, [rtc_year]
    mov [cal_view_year], eax
    mov al, [rtc_month]
    mov [cal_view_month], al
    mov al, [rtc_day]
    mov [cal_sel_day], al

    mov byte [cal_view_mode], 0         ; 0=Month, 1=Week, 2=Day, 3=Gmail Setup
    mov byte [cal_wk_start_hr], 7
    mov dword [cal_list_scroll], 0
    mov dword [cal_sel_ev_idx], -1
    mov byte [cal_edit_mode], 0
    mov byte [cal_focus_field], 1       ; Title focused by default
    mov byte [cal_setup_focus], 0
    mov dword [cal_alarm_ttl], 0
    mov byte [cal_last_alm_min], 0xFF

    ; Seed 2 helpful starter events on today's date
    mov eax, [rtc_year]
    movzx ebx, byte [rtc_month]
    movzx ecx, byte [rtc_day]
    mov esi, str_cal_seed1
    mov edx, (9 << 24) | (0 << 16) | (9 << 8) | 30
    mov bh, 0
    push ebx
    movzx ebx, byte [rtc_month]
    call cal_add_event_timed
    pop ebx

    mov eax, [rtc_year]
    movzx ebx, byte [rtc_month]
    movzx ecx, byte [rtc_day]
    mov esi, str_cal_seed2
    mov edx, (14 << 24) | (0 << 16) | (15 << 8) | 0
    call cal_add_event_timed

    call cal_reset_editor
    popad
    ret

; Add simple all-day event (EAX=year, EBX=month, ECX=day, ESI=title) — used by FS migration
cal_add_event_simple:
    pushad
    mov edi, CAL_EVENTS_V2_ADDR
    mov edx, CAL_MAX_EVENTS
.find:
    test byte [edi + CE_FLAGS], CEF_USED
    jz .found
    add edi, CAL_EVENT_SZ
    dec edx
    jnz .find
    popad
    ret
.found:
    push edi
    push eax
    push ecx
    xor eax, eax
    mov ecx, CAL_EVENT_SZ / 4
    rep stosd
    pop ecx
    pop eax
    pop edi
    mov [edi + CE_YEAR], ax
    mov [edi + CE_MONTH], bl
    mov [edi + CE_DAY], cl
    mov byte [edi + CE_FLAGS], CEF_USED | CEF_ALLDAY
    mov byte [edi + CE_COLOR], 0
    lea edi, [edi + CE_TITLE]
    mov ecx, CAL_TITLE_MAX
    call gcal_copy_n
    popad
    ret

; Add timed event (EAX=year, EBX=month, ECX=day, ESI=title, EDX=(sh<<24)|(sm<<16)|(eh<<8)|em)
cal_add_event_timed:
    pushad
    mov edi, CAL_EVENTS_V2_ADDR
    mov ebp, CAL_MAX_EVENTS
.find:
    test byte [edi + CE_FLAGS], CEF_USED
    jz .found
    add edi, CAL_EVENT_SZ
    dec ebp
    jnz .find
    popad
    ret
.found:
    mov [cal_tmp_y], eax
    mov [cal_tmp_m], bl
    mov [cal_tmp_d], cl
    mov [cal_tmp_times], edx
    push edi
    xor eax, eax
    mov ecx, CAL_EVENT_SZ / 4
    rep stosd
    pop edi
    mov eax, [cal_tmp_y]
    mov [edi + CE_YEAR], ax
    mov al, [cal_tmp_m]
    mov [edi + CE_MONTH], al
    mov al, [cal_tmp_d]
    mov [edi + CE_DAY], al
    mov byte [edi + CE_FLAGS], CEF_USED
    mov eax, [cal_tmp_times]
    mov [edi + CE_EMIN], al
    shr eax, 8
    mov [edi + CE_EHOUR], al
    shr eax, 8
    mov [edi + CE_SMIN], al
    shr eax, 8
    mov [edi + CE_SHOUR], al
    mov byte [edi + CE_COLOR], 0
    lea edi, [edi + CE_TITLE]
    mov ecx, CAL_TITLE_MAX
    call gcal_copy_n
    popad
    ret

; Reset editor fields for a new event
cal_reset_editor:
    pushad
    mov byte [cal_edit_mode], 0
    mov dword [cal_sel_ev_idx], -1
    mov byte [cal_in_title], 0
    mov dword [cal_in_title_len], 0
    mov byte [cal_in_loc], 0
    mov dword [cal_in_loc_len], 0
    mov byte [cal_in_allday], 0
    mov byte [cal_in_color], 0
    mov esi, str_cal_def_st
    mov edi, cal_in_start
    call copy_z_adv
    mov byte [edi], 0
    mov dword [cal_in_start_len], 5
    mov esi, str_cal_def_en
    mov edi, cal_in_end
    call copy_z_adv
    mov byte [edi], 0
    mov dword [cal_in_end_len], 5
    popad
    ret

; Load event slot EAX (0..127) into editor fields
cal_load_ev_to_editor:
    pushad
    mov [cal_sel_ev_idx], eax
    mov byte [cal_edit_mode], 1
    imul esi, eax, CAL_EVENT_SZ
    add esi, CAL_EVENTS_V2_ADDR

    ; Title
    push esi
    add esi, CE_TITLE
    mov edi, cal_in_title
    mov ecx, CAL_TITLE_MAX
    call gcal_copy_n
    mov esi, cal_in_title
    call str_len
    mov [cal_in_title_len], eax
    pop esi

    ; Loc
    push esi
    add esi, CE_LOC
    mov edi, cal_in_loc
    mov ecx, CAL_LOC_MAX
    call gcal_copy_n
    mov esi, cal_in_loc
    call str_len
    mov [cal_in_loc_len], eax
    pop esi

    ; AllDay & Color
    xor al, al
    test byte [esi + CE_FLAGS], CEF_ALLDAY
    jz .na
    mov al, 1
.na:
    mov [cal_in_allday], al
    mov al, [esi + CE_COLOR]
    cmp al, 5
    jbe .co
    xor al, al
.co:
    mov [cal_in_color], al

    ; Start/End HH:MM
    mov edi, cal_in_start
    mov bl, [esi + CE_SHOUR]
    mov cl, [esi + CE_SMIN]
    call gcal_fmt_hhmm
    mov dword [cal_in_start_len], 5

    mov edi, cal_in_end
    mov bl, [esi + CE_EHOUR]
    mov cl, [esi + CE_EMIN]
    call gcal_fmt_hhmm
    mov dword [cal_in_end_len], 5
    popad
    ret

; Parse HH:MM at ESI -> BH=hour (0..23), BL=min (0..59)
cal_parse_hhmm_box:
    push eax
    push esi
    xor ebx, ebx
    call gcal_parse_2d
    jnc .done
    cmp al, 23
    jbe .h_ok
    mov al, 23
.h_ok:
    mov bh, al
    add esi, 2
    cmp byte [esi], ':'
    jne .done
    inc esi
    call gcal_parse_2d
    jnc .done
    cmp al, 59
    jbe .m_ok
    mov al, 59
.m_ok:
    mov bl, al
.done:
    pop esi
    pop eax
    ret

; Submit editor (create new event or update selected event)
cal_submit_editor:
    pushad
    cmp dword [cal_in_title_len], 0
    je .done

    ; Select target slot
    cmp byte [cal_edit_mode], 1
    jne .alloc_new
    mov eax, [cal_sel_ev_idx]
    cmp eax, 0
    jl .alloc_new
    cmp eax, CAL_MAX_EVENTS
    jae .alloc_new
    imul edi, eax, CAL_EVENT_SZ
    add edi, CAL_EVENTS_V2_ADDR
    test byte [edi + CE_FLAGS], CEF_USED
    jnz .fill_slot

.alloc_new:
    mov edi, CAL_EVENTS_V2_ADDR
    mov edx, CAL_MAX_EVENTS
    xor ecx, ecx
.fn_l:
    test byte [edi + CE_FLAGS], CEF_USED
    jz .got_free
    add edi, CAL_EVENT_SZ
    inc ecx
    dec edx
    jnz .fn_l
    jmp .done
.got_free:
    mov [cal_sel_ev_idx], ecx
    mov byte [cal_edit_mode], 0
    push edi
    xor eax, eax
    mov ecx, CAL_EVENT_SZ / 4
    rep stosd
    pop edi

.fill_slot:
    mov eax, [cal_view_year]
    mov [edi + CE_YEAR], ax
    mov al, [cal_view_month]
    mov [edi + CE_MONTH], al
    mov al, [cal_sel_day]
    mov [edi + CE_DAY], al

    ; Preserve CEF_GOOGLE bit if updating existing Google event
    mov al, [edi + CE_FLAGS]
    and al, CEF_GOOGLE
    or al, CEF_USED
    cmp byte [cal_in_allday], 1
    jne .not_ad
    or al, CEF_ALLDAY
.not_ad:
    mov [edi + CE_FLAGS], al
    mov al, [cal_in_color]
    mov [edi + CE_COLOR], al

    mov esi, cal_in_start
    call cal_parse_hhmm_box
    mov [edi + CE_SHOUR], bh
    mov [edi + CE_SMIN], bl

    mov esi, cal_in_end
    call cal_parse_hhmm_box
    mov [edi + CE_EHOUR], bh
    mov [edi + CE_EMIN], bl

    push edi
    mov esi, cal_in_title
    add edi, CE_TITLE
    mov ecx, CAL_TITLE_MAX
    call gcal_copy_n
    pop edi

    push edi
    mov esi, cal_in_loc
    add edi, CE_LOC
    mov ecx, CAL_LOC_MAX
    call gcal_copy_n
    pop edi

    ; Persist locally & push to Gmail if configured
    call fs_save_calendar
    mov esi, edi
    cmp byte [cal_edit_mode], 1
    jne .push_new
    call gcal_on_event_updated
    jmp .after_push
.push_new:
    call gcal_on_event_created
.after_push:
    call cal_reset_editor
    mov esi, melody_alarm
    call sound_play_melody
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Delete selected event (or last event on selected day)
cal_delete_selected:
    pushad
    mov eax, [cal_sel_ev_idx]
    cmp eax, 0
    jl .find_last
    cmp eax, CAL_MAX_EVENTS
    jae .find_last
    imul edi, eax, CAL_EVENT_SZ
    add edi, CAL_EVENTS_V2_ADDR
    test byte [edi + CE_FLAGS], CEF_USED
    jnz .do_del

.find_last:
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    call cal_build_day_list
    cmp dword [cal_day_ev_cnt], 0
    je .done
    mov edx, [cal_day_ev_cnt]
    mov eax, [cal_day_ev_idx + (edx - 1)*4]
    imul edi, eax, CAL_EVENT_SZ
    add edi, CAL_EVENTS_V2_ADDR

.do_del:
    mov esi, edi
    call gcal_on_event_deleted
    mov byte [edi + CE_FLAGS], 0
    call cal_reset_editor
    call fs_save_calendar
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Build sorted list of event slot indices for (EAX=year, EBX=month, ECX=day)
; Stores count in [cal_day_ev_cnt], indices in [cal_day_ev_idx + i*4] (max 32)
cal_build_day_list:
    pushad
    mov dword [cal_day_ev_cnt], 0
    mov edi, CAL_EVENTS_V2_ADDR
    xor edx, edx                        ; slot index 0..127
.scan:
    cmp edx, CAL_MAX_EVENTS
    jae .sort
    test byte [edi + CE_FLAGS], CEF_USED
    jz .nx
    cmp word [edi + CE_YEAR], ax
    jne .nx
    cmp byte [edi + CE_MONTH], bl
    jne .nx
    cmp byte [edi + CE_DAY], cl
    jne .nx
    mov esi, [cal_day_ev_cnt]
    cmp esi, 32
    jae .sort
    mov [cal_day_ev_idx + esi*4], edx
    inc dword [cal_day_ev_cnt]
.nx:
    add edi, CAL_EVENT_SZ
    inc edx
    jmp .scan

.sort:
    ; Insertion sort: all-day first (-1), else start_hour*60 + start_min
    mov ecx, [cal_day_ev_cnt]
    cmp ecx, 2
    jb .done
    mov esi, 1
.outer:
    cmp esi, ecx
    jae .done
    mov eax, [cal_day_ev_idx + esi*4]   ; key slot idx
    push eax
    call cal_ev_sort_key
    mov ebx, eax                        ; key sort value
    pop eax
    mov edi, esi
    dec edi
.inner:
    cmp edi, 0
    jl .place
    push eax
    mov eax, [cal_day_ev_idx + edi*4]
    call cal_ev_sort_key
    mov edx, eax
    pop eax
    cmp edx, ebx
    jle .place
    mov edx, [cal_day_ev_idx + edi*4]
    mov [cal_day_ev_idx + (edi+1)*4], edx
    dec edi
    jmp .inner
.place:
    mov [cal_day_ev_idx + (edi+1)*4], eax
    inc esi
    jmp .outer
.done:
    popad
    ret

; Sort key for slot index EAX -> EAX (-1 if all-day, else hour*60+min)
cal_ev_sort_key:
    push ebx
    push edi
    imul edi, eax, CAL_EVENT_SZ
    add edi, CAL_EVENTS_V2_ADDR
    test byte [edi + CE_FLAGS], CEF_ALLDAY
    jz .timed
    mov eax, -1
    pop edi
    pop ebx
    ret
.timed:
    movzx eax, byte [edi + CE_SHOUR]
    imul eax, 60
    movzx ebx, byte [edi + CE_SMIN]
    add eax, ebx
    pop edi
    pop ebx
    ret

; Check reminders once per second from entry.asm .rtc_step
cal_check_reminders:
    pushad
    cmp dword [cal_alarm_ttl], 0
    je .chk_new
    dec dword [cal_alarm_ttl]
    cmp dword [cal_alarm_ttl], 0
    jne .chk_new
    mov byte [gui_full_dirty], 1
.chk_new:
    cmp byte [rtc_sec], 0
    jne .done
    mov al, [rtc_min]
    cmp al, [cal_last_alm_min]
    je .done
    mov [cal_last_alm_min], al

    mov eax, [rtc_year]
    movzx ebx, byte [rtc_month]
    movzx ecx, byte [rtc_day]
    mov edi, CAL_EVENTS_V2_ADDR
    mov edx, CAL_MAX_EVENTS
.scan:
    push edx
    mov dl, [edi + CE_FLAGS]
    test dl, CEF_USED
    jz .nx_p
    test dl, CEF_ALLDAY
    jnz .nx_p
    cmp word [edi + CE_YEAR], ax
    jne .nx_p
    cmp byte [edi + CE_MONTH], bl
    jne .nx_p
    cmp byte [edi + CE_DAY], cl
    jne .nx_p
    mov dl, [rtc_hour]
    cmp byte [edi + CE_SHOUR], dl
    jne .nx_p
    mov dl, [rtc_min]
    cmp byte [edi + CE_SMIN], dl
    jne .nx_p
    pop edx
    jmp .fire_rem
.nx_p:
    pop edx
    jmp .nx
.fire_rem:
    ; Trigger reminder!
    lea esi, [edi + CE_TITLE]
    mov edi, cal_alarm_text
    mov ecx, 48
    call gcal_copy_n
    mov dword [cal_alarm_ttl], 30
    mov esi, melody_alarm
    call sound_play_melody
    mov byte [gui_full_dirty], 1
    jmp .done
.nx:
    add edi, CAL_EVENT_SZ
    dec edx
    jnz .scan
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Dynamic Responsive Layout Engine (reads directly from win_table!)
; ----------------------------------------------------------------------------
cal_compute_layout:
    pushad
    mov esi, win_table + WIN_CALENDAR * WIN_STRUCT_SZ
    mov eax, [esi + WF_W]
    sub eax, WIN_FRAME * 2
    mov [cal_lay_w], eax
    mov ebx, [esi + WF_H]
    sub ebx, WIN_CLIENT_DY + WIN_FRAME
    mov [cal_lay_h], ebx

    ; Wide (Full-Screen) mode when client width >= 760
    mov byte [cal_is_wide], 0
    cmp eax, 760
    jl .narrow
    mov byte [cal_is_wide], 1
    mov dword [cal_side_w], 272
    mov edx, eax
    sub edx, 278
    mov [cal_side_x], edx
    mov dword [cal_grid_x], 6
    sub edx, 12
    mov [cal_grid_w], edx
    jmp .body
.narrow:
    mov dword [cal_side_w], 204
    mov edx, eax
    sub edx, 208
    mov [cal_side_x], edx
    mov dword [cal_grid_x], 6
    sub edx, 10
    mov [cal_grid_w], edx

.body:
    mov dword [cal_body_y], 36
    mov eax, [cal_lay_h]
    sub eax, 60                         ; 36px toolbar + 24px status bar
    cmp eax, 160
    jge .bh_ok
    mov eax, 160
.bh_ok:
    mov [cal_body_h], eax

    ; Month cell dimensions
    mov eax, [cal_grid_w]
    xor edx, edx
    mov ecx, 7
    div ecx
    mov [cal_cell_w], eax

    mov eax, [cal_body_h]
    sub eax, 22                         ; weekday header
    xor edx, edx
    mov ecx, 6
    div ecx
    mov [cal_cell_h], eax

    ; Week/Day dimensions
    mov dword [cal_wk_gutter], 46
    mov eax, [cal_grid_w]
    sub eax, 46
    xor edx, edx
    mov ecx, 7
    div ecx
    mov [cal_wk_col_w], eax

    mov dword [cal_wk_vis_hrs], 10
    cmp byte [cal_is_wide], 1
    jne .wh
    mov dword [cal_wk_vis_hrs], 14
.wh:
    mov eax, [cal_body_h]
    sub eax, 48                         ; header(24) + all-day strip(24)
    xor edx, edx
    mov ecx, [cal_wk_vis_hrs]
    div ecx
    mov [cal_wk_hour_h], eax

    ; Right toolbar button X coordinates (right-aligned to cal_lay_w!)
    mov eax, [cal_lay_w]
    sub eax, 46
    mov [cal_btn_full_x], eax           ; [Full]/[Norm] w=42
    sub eax, 52
    mov [cal_btn_gmail_x], eax          ; [Gmail] w=48
    sub eax, 46
    mov [cal_btn_sync_x], eax           ; [Sync] w=42

    ; Sidebar editor docked at bottom
    mov eax, 152
    cmp byte [cal_is_wide], 1
    jne .ed_ok
    mov eax, 178
.ed_ok:
    mov [cal_ed_h], eax
    mov ebx, [cal_body_y]
    add ebx, [cal_body_h]
    sub ebx, eax
    mov [cal_ed_y], ebx
    mov ecx, [cal_body_y]
    add ecx, 54                         ; clock card height
    mov [cal_list_y0], ecx
    sub ebx, ecx
    sub ebx, 24                         ; agenda header height
    mov [cal_list_h], ebx

    ; Visible event rows
    mov eax, [cal_list_h]
    mov ecx, 24
    cmp byte [cal_is_wide], 1
    jne .vr
    mov ecx, 36
.vr:
    mov [cal_list_row_h], ecx
    xor edx, edx
    div ecx
    cmp eax, 1
    jge .vr_ok
    mov eax, 1
.vr_ok:
    mov [cal_list_vis], eax
    popad
    ret

; Navigation helpers
cal_prev_period:
    cmp byte [cal_view_mode], 1
    je .wk
    cmp byte [cal_view_mode], 2
    je .dy
    dec byte [cal_view_month]
    cmp byte [cal_view_month], 1
    jge .ok_m
    mov byte [cal_view_month], 12
    dec dword [cal_view_year]
.ok_m:
    mov byte [cal_sel_day], 1
    mov dword [cal_list_scroll], 0
    mov byte [gui_full_dirty], 1
    ret
.wk:
    mov edx, -7
    call cal_step_days
    ret
.dy:
    mov edx, -1
    call cal_step_days
    ret

cal_next_period:
    cmp byte [cal_view_mode], 1
    je .wk
    cmp byte [cal_view_mode], 2
    je .dy
    inc byte [cal_view_month]
    cmp byte [cal_view_month], 12
    jle .ok_m
    mov byte [cal_view_month], 1
    inc dword [cal_view_year]
.ok_m:
    mov byte [cal_sel_day], 1
    mov dword [cal_list_scroll], 0
    mov byte [gui_full_dirty], 1
    ret
.wk:
    mov edx, 7
    call cal_step_days
    ret
.dy:
    mov edx, 1
    call cal_step_days
    ret

cal_step_days:
    pushad
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    call cal_date_add_days
    mov [cal_view_year], eax
    mov [cal_view_month], bl
    mov [cal_sel_day], cl
    mov dword [cal_list_scroll], 0
    mov byte [gui_full_dirty], 1
    popad
    ret

cal_goto_today:
    pushad
    mov eax, [rtc_year]
    mov [cal_view_year], eax
    mov al, [rtc_month]
    mov [cal_view_month], al
    mov al, [rtc_day]
    mov [cal_sel_day], al
    mov dword [cal_list_scroll], 0
    mov byte [gui_full_dirty], 1
    popad
    ret

cal_toggle_fullscreen:
    pushad
    mov edx, WIN_CALENDAR
    mov esi, win_table + WIN_CALENDAR * WIN_STRUCT_SZ
    call win_toggle_maximize
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; Keyboard Input Handler
; ----------------------------------------------------------------------------
cal_handle_key:
    pushad
    cmp al, 0x85                        ; F11 -> Fullscreen toggle!
    je .do_full
    cmp al, 0x87                        ; PgUp -> Prev month
    je .do_prev
    cmp al, 0x88                        ; PgDn -> Next month
    je .do_next
    cmp al, 27                          ; Esc
    je .do_esc

    cmp byte [cal_view_mode], 3
    je .setup_keys

    cmp al, 9                           ; Tab cycles editor fields
    je .do_tab
    cmp al, 0x86                        ; Delete key
    je .do_del_key
    cmp al, 10                          ; Enter -> submit/save event
    je .do_enter
    cmp al, 8                           ; Backspace
    je .do_bs

    cmp al, 0x81                        ; Left
    je .nav_left
    cmp al, 0x82                        ; Right
    je .nav_right
    cmp al, 0x83                        ; Up
    je .nav_up
    cmp al, 0x84                        ; Down
    je .nav_down

    ; Printable ASCII -> active editor text box
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    call cal_get_ed_buf
    jnc .done
    mov ecx, [edx]
    cmp ecx, ebx
    jae .done
    mov [edi + ecx], al
    inc ecx
    mov byte [edi + ecx], 0
    mov [edx], ecx
    mov byte [gui_full_dirty], 1
    jmp .done

.do_full:
    call cal_toggle_fullscreen
    jmp .done
.do_prev:
    call cal_prev_period
    jmp .done
.do_next:
    call cal_next_period
    jmp .done
.do_esc:
    cmp byte [cal_view_mode], 3
    jne .esc_ed
    mov byte [cal_view_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.esc_ed:
    cmp byte [cal_edit_mode], 1
    je .esc_rst
    mov byte [cal_focus_field], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.esc_rst:
    call cal_reset_editor
    mov byte [cal_focus_field], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.do_tab:
    inc byte [cal_focus_field]
    cmp byte [cal_focus_field], 4
    jbe .tab_ok
    mov byte [cal_focus_field], 1
.tab_ok:
    mov byte [gui_full_dirty], 1
    jmp .done
.do_del_key:
    cmp byte [cal_focus_field], 0
    jne .done
    call cal_delete_selected
    jmp .done
.do_enter:
    call cal_submit_editor
    jmp .done
.do_bs:
    call cal_get_ed_buf
    jnc .done
    mov ecx, [edx]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [edi + ecx], 0
    mov [edx], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.nav_left:
    mov edx, -1
    call cal_step_days
    jmp .done
.nav_right:
    mov edx, 1
    call cal_step_days
    jmp .done
.nav_up:
    cmp byte [cal_view_mode], 0
    je .up_wk
    cmp byte [cal_wk_start_hr], 0
    je .done
    dec byte [cal_wk_start_hr]
    mov byte [gui_full_dirty], 1
    jmp .done
.up_wk:
    mov edx, -7
    call cal_step_days
    jmp .done
.nav_down:
    cmp byte [cal_view_mode], 0
    je .dn_wk
    mov al, 24
    sub al, [cal_wk_vis_hrs]
    cmp [cal_wk_start_hr], al
    jae .done
    inc byte [cal_wk_start_hr]
    mov byte [gui_full_dirty], 1
    jmp .done
.dn_wk:
    mov edx, 7
    call cal_step_days
    jmp .done

.setup_keys:
    cmp al, 9                           ; Tab
    je .sk_tab
    cmp al, 10                          ; Enter -> Save gcal.cfg
    je .sk_save
    cmp al, 8                           ; Backspace
    je .sk_bs
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    call cal_get_setup_buf
    jnc .done
    push eax
    mov esi, edi
    call str_len
    mov ecx, eax
    pop eax
    cmp ecx, ebx
    jae .done
    mov [edi + ecx], al
    mov byte [edi + ecx + 1], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.sk_bs:
    call cal_get_setup_buf
    jnc .done
    mov esi, edi
    call str_len
    test eax, eax
    jz .done
    mov byte [edi + eax - 1], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.sk_tab:
    inc byte [cal_setup_focus]
    cmp byte [cal_setup_focus], 3
    jbe .sk_t_ok
    mov byte [cal_setup_focus], 0
.sk_t_ok:
    mov byte [gui_full_dirty], 1
    jmp .done
.sk_save:
    call fs_save_gcal
    mov esi, str_cal_cfg_saved
    call gcal_set_status
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Return EDI=buf, EDX=len_ptr, EBX=max_len for [cal_focus_field] (CF=1 valid, preserves EAX!)
cal_get_ed_buf:
    push eax
    mov al, [cal_focus_field]
    cmp al, 1
    jne .f2
    mov edi, cal_in_title
    mov edx, cal_in_title_len
    mov ebx, CAL_TITLE_MAX - 1
    pop eax
    stc
    ret
.f2:
    cmp al, 2
    jne .f3
    mov edi, cal_in_start
    mov edx, cal_in_start_len
    mov ebx, 5
    pop eax
    stc
    ret
.f3:
    cmp al, 3
    jne .f4
    mov edi, cal_in_end
    mov edx, cal_in_end_len
    mov ebx, 5
    pop eax
    stc
    ret
.f4:
    cmp al, 4
    jne .no
    mov edi, cal_in_loc
    mov edx, cal_in_loc_len
    mov ebx, CAL_LOC_MAX - 1
    pop eax
    stc
    ret
.no:
    pop eax
    clc
    ret

; Return EDI=buf, EBX=max_len for [cal_setup_focus] & [gcal_mode] (preserves EAX!)
cal_get_setup_buf:
    push eax
    mov al, [gcal_mode]
    mov ah, [cal_setup_focus]
    cmp al, 1
    je .m1
    cmp al, 2
    je .m2
    cmp al, 3
    je .m3
    pop eax
    clc
    ret
.m1:
    cmp ah, 0
    jne .m1_1
    mov edi, gcal_url
    mov ebx, GCAL_URL_MAX - 1
    pop eax
    stc
    ret
.m1_1:
    mov edi, gcal_token
    mov ebx, GCAL_TOK_MAX - 1
    pop eax
    stc
    ret
.m2:
    cmp ah, 0
    jne .m2_1
    mov edi, gcal_cid
    mov ebx, GCAL_CID_MAX - 1
    pop eax
    stc
    ret
.m2_1:
    cmp ah, 1
    jne .m2_2
    mov edi, gcal_csec
    mov ebx, GCAL_CSEC_MAX - 1
    pop eax
    stc
    ret
.m2_2:
    cmp ah, 2
    jne .m2_3
    mov edi, gcal_rtok
    mov ebx, GCAL_RTOK_MAX - 1
    pop eax
    stc
    ret
.m2_3:
    mov edi, gcal_cal_id
    mov ebx, GCAL_CALID_MAX - 1
    pop eax
    stc
    ret
.m3:
    mov edi, gcal_url
    mov ebx, GCAL_URL_MAX - 1
    pop eax
    stc
    ret

; ----------------------------------------------------------------------------
; Mouse Click Handler (EAX=client_x, EBX=client_y)
; ----------------------------------------------------------------------------
cal_handle_click:
    pushad
    call cal_compute_layout

    ; 1. Toolbar row y in [0..34)
    cmp ebx, 34
    jge .not_toolbar
    ; [<] x in [6..30)
    cmp eax, 6
    jl .done
    cmp eax, 30
    jge .tb_gt
    call cal_prev_period
    jmp .done
.tb_gt:
    ; [>] x in [32..56)
    cmp eax, 32
    jl .done
    cmp eax, 56
    jge .tb_today
    call cal_next_period
    jmp .done
.tb_today:
    ; [Today] x in [58..108)
    cmp eax, 58
    jl .done
    cmp eax, 108
    jge .tb_right
    call cal_goto_today
    jmp .done
.tb_right:
    ; Right-aligned buttons
    cmp eax, [cal_btn_full_x]
    jl .tb_gmail
    mov edx, [cal_btn_full_x]
    add edx, 42
    cmp eax, edx
    jge .done
    call cal_toggle_fullscreen
    jmp .done
.tb_gmail:
    cmp eax, [cal_btn_gmail_x]
    jl .tb_sync
    mov edx, [cal_btn_gmail_x]
    add edx, 48
    cmp eax, edx
    jge .done
    cmp byte [cal_view_mode], 3
    je .gm_off
    mov byte [cal_view_mode], 3
    jmp .gm_ok
.gm_off:
    mov byte [cal_view_mode], 0
.gm_ok:
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_sync:
    cmp eax, [cal_btn_sync_x]
    jl .tb_views
    mov edx, [cal_btn_sync_x]
    add edx, 42
    cmp eax, edx
    jge .done
    call gcal_sync_current_view
    jmp .done
.tb_views:
    ; View tabs: placed differently in wide vs narrow mode
    mov ecx, 114
    mov edx, 28
    cmp byte [cal_is_wide], 1
    jne .tv_go
    mov ecx, 270
    mov edx, 52
.tv_go:
    ; Month
    cmp eax, ecx
    jl .done
    lea esi, [ecx + edx]
    cmp eax, esi
    jge .tv_wk
    mov byte [cal_view_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.tv_wk:
    lea ecx, [esi + 3]
    lea esi, [ecx + edx]
    cmp eax, ecx
    jl .done
    cmp eax, esi
    jge .tv_dy
    mov byte [cal_view_mode], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.tv_dy:
    lea ecx, [esi + 3]
    lea esi, [ecx + edx]
    cmp eax, ecx
    jl .done
    cmp eax, esi
    jge .done
    mov byte [cal_view_mode], 2
    mov byte [gui_full_dirty], 1
    jmp .done

.not_toolbar:
    ; Gmail Setup full-canvas clicks
    cmp byte [cal_view_mode], 3
    je cal_click_gmail_setup

    ; Sidebar clicks? x >= cal_side_x
    cmp eax, [cal_side_x]
    jge cal_click_sidebar

    ; Main canvas clicks
    cmp byte [cal_view_mode], 0
    je cal_click_month
    cmp byte [cal_view_mode], 1
    je cal_click_week
    jmp cal_click_day

.done:
    popad
    ret

; Month grid click
cal_click_month:
    mov ecx, [cal_body_y]
    add ecx, 22
    cmp ebx, ecx
    jl .done
    sub eax, [cal_grid_x]
    jl .done
    push ebx
    xor edx, edx
    mov ecx, [cal_cell_w]
    div ecx
    cmp eax, 6
    ja .pop_done
    mov esi, eax                        ; col 0..6
    pop ebx
    sub ebx, [cal_body_y]
    sub ebx, 22
    xor edx, edx
    mov ecx, [cal_cell_h]
    mov eax, ebx
    div ecx
    cmp eax, 5
    ja .done
    imul eax, 7
    add eax, esi                        ; cell index 0..41
    push eax

    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    mov ecx, 1
    call cal_day_of_week
    mov edi, eax                        ; first_dow
    pop eax
    sub eax, edi
    inc eax                             ; day offset from 1st of month
    mov edx, eax
    dec edx
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    mov ecx, 1
    call cal_date_add_days
    mov [cal_view_year], eax
    mov [cal_view_month], bl
    mov [cal_sel_day], cl
    mov dword [cal_list_scroll], 0
    mov byte [cal_focus_field], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.pop_done:
    pop ebx
.done:
    popad
    ret

; Week grid click
cal_click_week:
    mov ecx, [cal_body_y]
    cmp ebx, ecx
    jl .done
    ; Time gutter scroll buttons?
    mov esi, [cal_grid_x]
    add esi, [cal_wk_gutter]
    cmp eax, esi
    jge .chk_cols
    cmp ebx, [cal_body_y]
    jl .done
    mov edx, [cal_body_y]
    add edx, 24
    cmp ebx, edx
    jge .g_dn
    cmp byte [cal_wk_start_hr], 0
    je .done
    dec byte [cal_wk_start_hr]
    mov byte [gui_full_dirty], 1
    jmp .done
.g_dn:
    mov al, 24
    sub al, [cal_wk_vis_hrs]
    cmp [cal_wk_start_hr], al
    jae .done
    inc byte [cal_wk_start_hr]
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_cols:
    sub eax, esi
    xor edx, edx
    mov ecx, [cal_wk_col_w]
    div ecx
    cmp eax, 6
    ja .done
    mov edi, eax                        ; day col 0..6
    push ebx
    ; Move selection to that weekday of current week
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    call cal_day_of_week                ; EAX = current dow 0..6
    sub edi, eax
    mov edx, edi
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    call cal_date_add_days
    mov [cal_view_year], eax
    mov [cal_view_month], bl
    mov [cal_sel_day], cl
    pop ebx

    ; If clicked in hourly grid, pre-fill editor Start/End hour
    mov edx, [cal_body_y]
    add edx, 48
    cmp ebx, edx
    jl .wk_done
    sub ebx, edx
    mov eax, ebx
    xor edx, edx
    mov ecx, [cal_wk_hour_h]
    div ecx
    movzx edx, byte [cal_wk_start_hr]
    add eax, edx
    cmp eax, 23
    jbe .h_ok
    mov eax, 23
.h_ok:
    mov edi, cal_in_start
    mov bl, al
    xor cl, cl
    call gcal_fmt_hhmm
    mov dword [cal_in_start_len], 5
    cmp al, 23
    jae .eh_ok
    inc al
.eh_ok:
    mov edi, cal_in_end
    mov bl, al
    xor cl, cl
    call gcal_fmt_hhmm
    mov dword [cal_in_end_len], 5
    mov byte [cal_in_allday], 0
    mov byte [cal_focus_field], 1
.wk_done:
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Day grid click
cal_click_day:
    ; Gutter scroll arrows?
    mov esi, [cal_grid_x]
    add esi, 46
    cmp eax, esi
    jge .cd_body
    mov edx, [cal_body_y]
    cmp ebx, edx
    jl .done
    add edx, 24
    cmp ebx, edx
    jge .cd_g_dn
    cmp byte [cal_wk_start_hr], 0
    je .done
    dec byte [cal_wk_start_hr]
    mov byte [gui_full_dirty], 1
    jmp .done
.cd_g_dn:
    mov al, 24
    sub al, [cal_wk_vis_hrs]
    cmp [cal_wk_start_hr], al
    jae .done
    inc byte [cal_wk_start_hr]
    mov byte [gui_full_dirty], 1
    jmp .done
.cd_body:
    mov edx, [cal_body_y]
    add edx, 48
    cmp ebx, edx
    jl .done
    sub ebx, edx
    mov eax, ebx
    xor edx, edx
    mov ecx, [cal_wk_hour_h]
    div ecx
    movzx edx, byte [cal_wk_start_hr]
    add eax, edx
    cmp eax, 23
    jbe .h_ok
    mov eax, 23
.h_ok:
    mov edi, cal_in_start
    mov bl, al
    xor cl, cl
    call gcal_fmt_hhmm
    mov dword [cal_in_start_len], 5
    cmp al, 23
    jae .eh_ok
    inc al
.eh_ok:
    mov edi, cal_in_end
    mov bl, al
    xor cl, cl
    call gcal_fmt_hhmm
    mov dword [cal_in_end_len], 5
    mov byte [cal_in_allday], 0
    mov byte [cal_focus_field], 1
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Right Sidebar click (agenda items + editor fields + buttons)
cal_click_sidebar:
    ; Relative to sidebar left
    sub eax, [cal_side_x]

    ; Event list rows? (rows start below "AGENDA" header at cal_list_y0 + 18)
    mov ecx, [cal_list_y0]
    add ecx, 18
    cmp ebx, ecx
    jl .done
    cmp ebx, [cal_ed_y]
    jge .chk_editor

    sub ebx, ecx
    mov eax, ebx
    xor edx, edx
    mov ecx, [cal_list_row_h]
    div ecx
    add eax, [cal_list_scroll]
    mov esi, eax
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    call cal_build_day_list
    cmp esi, [cal_day_ev_cnt]
    jae .done
    mov eax, [cal_day_ev_idx + esi*4]
    call cal_load_ev_to_editor
    mov byte [cal_focus_field], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_editor:
    sub ebx, [cal_ed_y]
    ; Row 0 (y in [0..22)): [+New] button on right
    cmp ebx, 22
    jge .ed_title
    mov edx, [cal_side_w]
    sub edx, 52
    cmp eax, edx
    jl .done
    call cal_reset_editor
    mov byte [cal_focus_field], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.ed_title:
    ; Title input box y in [22..46)
    cmp ebx, 46
    jge .ed_times
    mov byte [cal_focus_field], 1
    mov byte [gui_full_dirty], 1
    jmp .done

.ed_times:
    ; Start/End/AllDay y in [50..74)
    cmp ebx, 74
    jge .ed_loc_sw
    cmp eax, 58
    jl .f_st
    cmp eax, 118
    jl .f_en
    xor byte [cal_in_allday], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.f_st:
    mov byte [cal_focus_field], 2
    mov byte [gui_full_dirty], 1
    jmp .done
.f_en:
    mov byte [cal_focus_field], 3
    mov byte [gui_full_dirty], 1
    jmp .done

.ed_loc_sw:
    ; Wide mode has Location box at [78..102), Swatches at [108..128), Btns at [136..162)
    ; Narrow mode has Swatches at [78..98), Btns at [106..132)
    cmp byte [cal_is_wide], 1
    jne .narrow_sw
    cmp ebx, 102
    jge .wide_sw
    mov byte [cal_focus_field], 4
    mov byte [gui_full_dirty], 1
    jmp .done
.wide_sw:
    cmp ebx, 132
    jge .ed_btns
    jmp .pick_swatch
.narrow_sw:
    cmp ebx, 102
    jge .ed_btns

.pick_swatch:
    cmp eax, 6
    jl .done
    sub eax, 6
    xor edx, edx
    mov ecx, 24
    div ecx
    cmp eax, 5
    ja .done
    mov [cal_in_color], al
    mov byte [gui_full_dirty], 1
    jmp .done

.ed_btns:
    ; [+Add/Save] x in [6..66), [Del] x in [72..120), [Chime] x in [126..182)
    cmp eax, 6
    jl .done
    cmp eax, 66
    jge .b_del
    call cal_submit_editor
    jmp .done
.b_del:
    cmp eax, 72
    jl .done
    cmp eax, 120
    jge .b_chime
    call cal_delete_selected
    jmp .done
.b_chime:
    cmp eax, 126
    jl .done
    cmp eax, 182
    jge .done
    mov esi, melody_alarm
    call sound_play_melody
.done:
    popad
    ret

; Gmail Setup full-canvas click handler
cal_click_gmail_setup:
    ; Mode buttons row: y in [58..84)
    cmp ebx, 58
    jl .done
    cmp ebx, 84
    jge .chk_tz
    cmp eax, 14
    jl .done
    cmp eax, 74
    jge .m1
    mov byte [gcal_mode], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.m1:
    cmp eax, 80
    jl .done
    cmp eax, 192
    jge .m2
    mov byte [gcal_mode], 1
    mov byte [cal_setup_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.m2:
    cmp eax, 198
    jl .done
    cmp eax, 304
    jge .m3
    mov byte [gcal_mode], 2
    mov byte [cal_setup_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.m3:
    cmp eax, 310
    jl .done
    cmp eax, 410
    jge .done
    mov byte [gcal_mode], 3
    mov byte [cal_setup_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_tz:
    ; Timezone row y in [94..120)
    cmp ebx, 120
    jge .chk_fields
    cmp eax, 110
    jl .done
    cmp eax, 136
    jge .tz_p
    cmp dword [gcal_tz_offset], -12
    jle .done
    dec dword [gcal_tz_offset]
    mov byte [gui_full_dirty], 1
    jmp .done
.tz_p:
    cmp eax, 210
    jl .done
    cmp eax, 236
    jge .done
    cmp dword [gcal_tz_offset], 14
    jge .done
    inc dword [gcal_tz_offset]
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_fields:
    ; Input fields start at y=132, pitch 46px (field 0..3)
    cmp ebx, 316
    jge .chk_acts
    sub ebx, 132
    mov eax, ebx
    xor edx, edx
    mov ecx, 46
    div ecx
    cmp eax, 3
    ja .done
    mov [cal_setup_focus], al
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_acts:
    ; Action buttons row: y in [326..354)
    cmp ebx, 326
    jl .done
    cmp ebx, 354
    jge .done
    ; [Save] [Sync Now] [Demo ICS] [Clear] [Back]
    cmp eax, 14
    jl .done
    cmp eax, 76
    jge .a_sync
    call fs_save_gcal
    mov esi, str_cal_cfg_saved
    call gcal_set_status
    mov byte [gui_full_dirty], 1
    jmp .done
.a_sync:
    cmp eax, 82
    jl .done
    cmp eax, 168
    jge .a_demo
    call gcal_sync_current_view
    jmp .done
.a_demo:
    cmp eax, 174
    jl .done
    cmp eax, 260
    jge .a_clr
    call gcal_load_demo_ics
    jmp .done
.a_clr:
    cmp eax, 266
    jl .done
    cmp eax, 326
    jge .a_back
    call cal_get_setup_buf
    jnc .done
    mov byte [edi], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.a_back:
    cmp eax, 332
    jl .done
    cmp eax, 396
    jge .done
    mov byte [cal_view_mode], 0
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; Draw blinking 2x16 text caret at (EAX=text_x, EBX=text_y, ESI=str, ECX=max_vis_chars)
cal_draw_caret:
    pushad
    cmp dword [cur_win_active], 1
    jne .d
    cmp byte [cursor_blink], 1
    jne .d
    push eax
    call str_len
    cmp eax, ecx
    jbe .ok
    mov eax, ecx
.ok:
    shl eax, 3
    pop edx
    add eax, edx
    mov ecx, 2
    mov edx, 16
    mov esi, COL_BLACK
    call gfx_fill_rect
.d:
    popad
    ret

; Draw string ESI at (EAX, EBX), color EDI, truncated to max ECX chars
    ; Save/restore EBP as string pointer inside cal_draw_str_clip (never clobber ECX!)
cal_draw_str_clip:
    pushad
    test ecx, ecx
    jz .d
    mov edx, ecx
    mov ebp, esi
    mov esi, edi
.l:
    mov cl, [ebp]
    test cl, cl
    jz .d
    call gfx_draw_char
    add eax, 8
    inc ebp
    dec edx
    jnz .l
.d:
    popad
    ret

; Draw small bevel button at client-rel (EAX, EBX), width ECX, height 24, ESI=label, EDX=highlight(0/1)
cal_draw_btn:
    pushad
    add eax, [cli_x]
    add ebx, [cli_y]
    push esi
    push edx
    mov edx, 24
    mov esi, [thm_btn_bg]
    cmp dword [esp], 1
    jne .bg_ok
    mov esi, [thm_today_bg]
.bg_ok:
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    pop edx
    pop esi
    add eax, 6
    add ebx, 4
    mov edi, [thm_btn_fg]
    cmp edx, 1
    jne .fg_ok
    mov edi, COL_BLACK
.fg_ok:
    call gfx_draw_string
    popad
    ret

; ----------------------------------------------------------------------------
; draw_client_calendar: main renderer (EAX=cx, EBX=cy, ECX=cw, EDX=ch)
; ----------------------------------------------------------------------------
draw_client_calendar:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx
    call cal_compute_layout

    ; Fill panel background
    mov esi, [thm_panel_bg]
    call gfx_fill_rect

    call cal_draw_toolbar
    call cal_draw_statusbar

    cmp byte [cal_view_mode], 3
    je .draw_gm
    call cal_draw_sidebar
    cmp byte [cal_view_mode], 0
    je .draw_mo
    cmp byte [cal_view_mode], 1
    je .draw_wk
    call cal_draw_day_view
    popad
    ret
.draw_mo:
    call cal_draw_month_view
    popad
    ret
.draw_wk:
    call cal_draw_week_view
    popad
    ret
.draw_gm:
    call cal_draw_gmail_setup
    popad
    ret

; --- Top Toolbar ---
cal_draw_toolbar:
    pushad
    mov eax, [cli_x]
    mov ebx, [cli_y]
    mov ecx, [cal_lay_w]
    mov edx, 34
    mov esi, [thm_deck_bg]
    call gfx_fill_rect
    add ebx, 33
    mov esi, [thm_grid_line]
    call gfx_hline

    ; [<] [>] [Today]
    mov eax, 6
    mov ebx, 5
    mov ecx, 24
    mov esi, str_cal_lt
    xor edx, edx
    call cal_draw_btn

    mov eax, 32
    mov ebx, 5
    mov ecx, 24
    mov esi, str_cal_gt
    xor edx, edx
    call cal_draw_btn

    mov eax, 58
    mov ebx, 5
    mov ecx, 50
    mov esi, str_cal_today
    xor edx, edx
    call cal_draw_btn

    ; Month YYYY title (shown in wide mode right next to Today)
    cmp byte [cal_is_wide], 1
    jne .tb_views
    mov eax, [cli_x]
    add eax, 118
    mov ebx, [cli_y]
    add ebx, 9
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

.tb_views:
    mov eax, 114
    mov ecx, 28
    mov esi, str_cal_mo_s
    mov edx, str_cal_wk_s
    mov edi, str_cal_dy_s
    cmp byte [cal_is_wide], 1
    jne .tv_d
    mov eax, 270
    mov ecx, 52
    mov esi, str_cal_mo_l
    mov edx, str_cal_wk_l
    mov edi, str_cal_dy_l
.tv_d:
    push edx
    push edi
    mov ebx, 5
    xor edx, edx
    cmp byte [cal_view_mode], 0
    jne .vm0
    mov edx, 1
.vm0:
    call cal_draw_btn
    pop edi
    pop esi                             ; wk label
    add eax, ecx
    add eax, 3
    push edi
    xor edx, edx
    cmp byte [cal_view_mode], 1
    jne .vm1
    mov edx, 1
.vm1:
    call cal_draw_btn
    pop esi                             ; dy label
    add eax, ecx
    add eax, 3
    xor edx, edx
    cmp byte [cal_view_mode], 2
    jne .vm2
    mov edx, 1
.vm2:
    call cal_draw_btn

    ; Right-aligned [Sync] [Gmail] [Full]/[Norm]
    mov eax, [cal_btn_sync_x]
    mov ebx, 5
    mov ecx, 42
    mov esi, str_cal_sync
    xor edx, edx
    call cal_draw_btn

    mov eax, [cal_btn_gmail_x]
    mov ebx, 5
    mov ecx, 48
    mov esi, str_cal_gmail
    xor edx, edx
    cmp byte [gcal_mode], 0
    je .gm_h
    mov edx, 1
.gm_h:
    call cal_draw_btn

    mov eax, [cal_btn_full_x]
    mov ebx, 5
    mov ecx, 42
    mov esi, str_cal_full
    cmp byte [win_table + WIN_CALENDAR * WIN_STRUCT_SZ + WF_MAXED], 1
    jne .fl_d
    mov esi, str_cal_norm
.fl_d:
    xor edx, edx
    call cal_draw_btn
    popad
    ret

; --- Bottom Status Bar (shows reminder alert if active, else Gmail status + month) ---
cal_draw_statusbar:
    pushad
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, [cal_lay_h]
    sub ebx, 22
    mov ecx, [cal_lay_w]
    mov edx, 22
    mov esi, [thm_deck_bg]
    cmp dword [cal_alarm_ttl], 0
    je .bg_ok
    mov esi, 0x00801050
.bg_ok:
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_hline

    add eax, 8
    add ebx, 3
    cmp dword [cal_alarm_ttl], 0
    je .norm_st
    mov esi, str_cal_alarm_pfx
    mov edi, 0x00FFFF00
    call gfx_draw_string
    add eax, 64
    mov esi, cal_alarm_text
    mov edi, 0x00FFFFFF
    call gfx_draw_string
    jmp .done

.norm_st:
    mov esi, gcal_status_buf
    mov edi, 0x0050E890
    cmp byte [gcal_mode], 0
    jne .st_c
    mov edi, 0x0090A8B8
.st_c:
    mov ecx, 56
    cmp byte [cal_is_wide], 1
    jne .st_d
    mov ecx, 88
.st_d:
    call cal_draw_str_clip

    ; Compact mode shows current month/year on right side of status bar
    cmp byte [cal_is_wide], 1
    je .done
    mov eax, [cli_x]
    add eax, [cal_lay_w]
    sub eax, 118
    movzx edx, byte [cal_view_month]
    mov esi, [cal_month_names + (edx-1)*4]
    mov edi, [thm_accent]
    mov ecx, 9
    call cal_draw_str_clip
    add eax, 76
    push eax
    mov eax, [cal_view_year]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
.done:
    popad
    ret

; --- Month View (Full-screen event pills!) ---
cal_draw_month_view:
    pushad
    ; Weekday headers
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    add ebx, 3
    xor ecx, ecx
.dow_l:
    mov eax, ecx
    imul eax, [cal_cell_w]
    add eax, [cli_x]
    add eax, [cal_grid_x]
    mov edx, [cal_cell_w]
    sub edx, 24
    shr edx, 1
    add eax, edx
    mov esi, [cal_dow_ptrs + ecx*4]
    mov edi, [thm_accent]
    call gfx_draw_string
    inc ecx
    cmp ecx, 7
    jb .dow_l

    ; Compute first weekday of month
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    mov ecx, 1
    call cal_day_of_week
    mov [cal_first_dow], eax

    xor ecx, ecx                        ; cell 0..41
.cell_l:
    push ecx
    mov eax, ecx
    xor edx, edx
    mov ebx, 7
    div ebx                             ; EAX=row, EDX=col
    imul edx, [cal_cell_w]
    add edx, [cli_x]
    add edx, [cal_grid_x]
    mov [cal_cell_x], edx
    imul eax, [cal_cell_h]
    add eax, [cli_y]
    add eax, [cal_body_y]
    add eax, 22
    mov [cal_cell_y], eax

    ; Date of this cell = (year, month, 1) + (cell - first_dow)
    mov edx, ecx
    sub edx, [cal_first_dow]
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    mov ecx, 1
    call cal_date_add_days
    mov [cal_cd_y], eax
    mov [cal_cd_m], bl
    mov [cal_cd_d], cl

    ; In current month?
    mov esi, [thm_cell_dim]
    mov edi, 0x00708090
    cmp bl, [cal_view_month]
    jne .bg_ready
    mov esi, [thm_cell_bg]
    mov edi, [thm_panel_fg]
    ; Today?
    cmp eax, [rtc_year]
    jne .bg_ready
    cmp bl, [rtc_month]
    jne .bg_ready
    cmp cl, [rtc_day]
    jne .bg_ready
    mov esi, [thm_today_bg]
    mov edi, COL_BLACK
.bg_ready:
    mov eax, [cal_cell_x]
    mov ebx, [cal_cell_y]
    mov ecx, [cal_cell_w]
    dec ecx
    mov edx, [cal_cell_h]
    dec edx
    push edi
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    ; Highlight selected day with 2px amber border
    mov ebp, [cal_cd_y]
    cmp ebp, [cal_view_year]
    jne .out_d
    mov al, [cal_cd_m]
    cmp al, [cal_view_month]
    jne .out_d
    mov al, [cal_cd_d]
    cmp al, [cal_sel_day]
    jne .out_d
    mov eax, [cal_cell_x]
    mov esi, [thm_sel_bg]
    call gfx_rect_outline
    inc eax
    inc ebx
    sub ecx, 2
    sub edx, 2
    call gfx_rect_outline
    jmp .num_d
.out_d:
    mov eax, [cal_cell_x]
    call gfx_rect_outline
.num_d:
    pop edi
    movzx eax, byte [cal_cd_d]
    push edi
    mov edi, num_buf
    call fmt_dec
    pop edi
    mov eax, [cal_cell_x]
    add eax, 5
    mov ebx, [cal_cell_y]
    add ebx, 3
    mov esi, num_buf
    call gfx_draw_string

    ; Build sorted events for this cell
    mov eax, [cal_cd_y]
    movzx ebx, byte [cal_cd_m]
    movzx ecx, byte [cal_cd_d]
    call cal_build_day_list
    cmp dword [cal_day_ev_cnt], 0
    je .cell_next

    ; Wide mode: render up to 4 event pills with title text!
    cmp byte [cal_is_wide], 1
    jne .draw_dots
    mov ebx, [cal_cell_y]
    add ebx, 21
    xor esi, esi
.pill_l:
    cmp esi, [cal_day_ev_cnt]
    jae .cell_next
    cmp esi, 4
    jae .draw_more
    push esi
    mov edi, [cal_day_ev_idx + esi*4]
    imul edi, CAL_EVENT_SZ
    add edi, CAL_EVENTS_V2_ADDR
    movzx edx, byte [edi + CE_COLOR]
    cmp edx, 5
    jbe .pc_ok
    xor edx, edx
.pc_ok:
    mov eax, [cal_cell_x]
    add eax, 3
    mov ecx, [cal_cell_w]
    sub ecx, 7
    push edi
    push ebx
    mov edx, [cal_ev_colors + edx*4]
    mov esi, edx
    mov edx, 17
    call gfx_fill_rect
    pop ebx
    pop edi
    ; Label inside pill: timed events show "HH:MM Title"
    add eax, 3
    mov ecx, [cal_cell_w]
    sub ecx, 8
    shr ecx, 3                          ; max chars
    test byte [edi + CE_FLAGS], CEF_ALLDAY
    jnz .pill_allday
    push eax
    push ebx
    push ecx
    push edi
    mov esi, edi
    mov edi, cal_pill_buf
    mov bl, [esi + CE_SHOUR]
    mov cl, [esi + CE_SMIN]
    call gcal_fmt_hhmm
    mov byte [edi + 5], ' '
    add edi, 6
    add esi, CE_TITLE
    mov ecx, 48
    call gcal_copy_n
    pop edi
    pop ecx
    pop ebx
    pop eax
    mov esi, cal_pill_buf
    jmp .pill_txt
.pill_allday:
    lea esi, [edi + CE_TITLE]
.pill_txt:
    mov edi, COL_BLACK
    call cal_draw_str_clip
    add ebx, 19
    pop esi
    inc esi
    jmp .pill_l
.draw_more:
    mov eax, [cal_cell_x]
    add eax, 6
    mov esi, str_cal_more
    mov edi, [thm_accent]
    call gfx_draw_string
    jmp .cell_next

.draw_dots:
    ; Compact mode: colored indicator bars near bottom of cell
    mov eax, [cal_cell_x]
    add eax, 5
    mov ebx, [cal_cell_y]
    add ebx, [cal_cell_h]
    sub ebx, 11
    xor esi, esi
.dot_l:
    cmp esi, [cal_day_ev_cnt]
    jae .cell_next
    cmp esi, 3
    jae .cell_next
    push esi
    mov edi, [cal_day_ev_idx + esi*4]
    imul edi, CAL_EVENT_SZ
    add edi, CAL_EVENTS_V2_ADDR
    movzx edx, byte [edi + CE_COLOR]
    mov esi, [cal_ev_colors + edx*4]
    mov ecx, 8
    mov edx, 6
    call gfx_fill_rect
    add eax, 10
    pop esi
    inc esi
    jmp .dot_l

.cell_next:
    pop ecx
    inc ecx
    cmp ecx, 42
    jb .cell_l
    popad
    ret

; --- Week View (7 columns + scrollable hourly grid + current-time line) ---
cal_draw_week_view:
    pushad
    ; Compute Sunday of current week
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    call cal_day_of_week
    neg eax
    mov edx, eax
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    call cal_date_add_days
    mov [cal_wk_sun_y], eax
    mov [cal_wk_sun_m], bl
    mov [cal_wk_sun_d], cl

    ; Gutter scroll arrows
    mov eax, [cli_x]
    add eax, [cal_grid_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    add ebx, 4
    mov esi, str_cal_up
    mov edi, [thm_accent]
    call gfx_draw_string
    add ebx, 24
    mov esi, str_cal_dn
    call gfx_draw_string

    ; Hour grid lines & labels
    xor ecx, ecx
.hr_l:
    cmp ecx, [cal_wk_vis_hrs]
    jae .cols_start
    mov eax, ecx
    imul eax, [cal_wk_hour_h]
    add eax, [cli_y]
    add eax, [cal_body_y]
    add eax, 48
    mov ebx, eax
    mov eax, [cli_x]
    add eax, [cal_grid_x]
    push ecx
    movzx edx, byte [cal_wk_start_hr]
    add edx, ecx
    mov edi, cal_tmp_hhmm
    push ebx
    mov bl, dl
    xor cl, cl
    call gcal_fmt_hhmm
    pop ebx
    mov esi, cal_tmp_hhmm
    mov edi, 0x0080A0B8
    call gfx_draw_string
    add eax, [cal_wk_gutter]
    mov ecx, [cal_grid_w]
    sub ecx, [cal_wk_gutter]
    mov esi, [thm_grid_line]
    call gfx_hline
    pop ecx
    inc ecx
    jmp .hr_l

.cols_start:
    xor ecx, ecx                        ; day col 0..6
.col_l:
    push ecx
    mov edx, ecx
    mov eax, [cal_wk_sun_y]
    movzx ebx, byte [cal_wk_sun_m]
    movzx ecx, byte [cal_wk_sun_d]
    call cal_date_add_days
    mov [cal_cd_y], eax
    mov [cal_cd_m], bl
    mov [cal_cd_d], cl
    pop ecx
    push ecx

    mov eax, ecx
    imul eax, [cal_wk_col_w]
    add eax, [cli_x]
    add eax, [cal_grid_x]
    add eax, [cal_wk_gutter]
    mov [cal_cell_x], eax

    ; Column header
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    mov ecx, [cal_wk_col_w]
    dec ecx
    mov edx, 23
    mov esi, [thm_cell_bg]
    mov edi, [thm_panel_fg]
    mov ebp, [cal_cd_y]
    cmp ebp, [rtc_year]
    jne .ch_d
    mov al, [cal_cd_m]
    cmp al, [rtc_month]
    jne .ch_d
    mov al, [cal_cd_d]
    cmp al, [rtc_day]
    jne .ch_d
    mov esi, [thm_today_bg]
    mov edi, COL_BLACK
.ch_d:
    mov eax, [cal_cell_x]
    push edi
    call gfx_fill_rect
    ; Outline selected day's column header
    mov ebp, [cal_cd_y]
    cmp ebp, [cal_view_year]
    jne .ch_no_sel
    mov al, [cal_cd_m]
    cmp al, [cal_view_month]
    jne .ch_no_sel
    mov al, [cal_cd_d]
    cmp al, [cal_sel_day]
    jne .ch_no_sel
    mov eax, [cal_cell_x]
    mov esi, [thm_sel_bg]
    call gfx_rect_outline
.ch_no_sel:
    pop edi
    mov eax, [cal_cell_x]
    add eax, 4
    add ebx, 4
    pop ecx
    push ecx
    mov esi, [cal_dow_ptrs + ecx*4]
    call gfx_draw_string
    add eax, 18
    push edi
    movzx eax, byte [cal_cd_d]
    mov edi, num_buf
    call fmt_dec
    pop edi
    mov eax, [cal_cell_x]
    add eax, 24
    mov esi, num_buf
    call gfx_draw_string

    ; Column vertical border
    mov eax, [cal_cell_x]
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    mov edx, [cal_body_h]
    mov esi, [thm_grid_line]
    call gfx_vline

    ; Draw events in this day column
    mov eax, [cal_cd_y]
    movzx ebx, byte [cal_cd_m]
    movzx ecx, byte [cal_cd_d]
    call cal_build_day_list
    xor esi, esi
.we_l:
    cmp esi, [cal_day_ev_cnt]
    jae .we_done
    push esi
    mov edi, [cal_day_ev_idx + esi*4]
    imul edi, CAL_EVENT_SZ
    add edi, CAL_EVENTS_V2_ADDR
    movzx edx, byte [edi + CE_COLOR]
    mov edx, [cal_ev_colors + edx*4]
    test byte [edi + CE_FLAGS], CEF_ALLDAY
    jz .we_timed
    ; All-day strip
    mov eax, [cal_cell_x]
    add eax, 2
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    add ebx, 25
    mov ecx, [cal_wk_col_w]
    sub ecx, 5
    push edi
    mov esi, edx
    mov edx, 20
    call gfx_fill_rect
    pop edi
    add eax, 2
    add ebx, 2
    shr ecx, 3
    lea esi, [edi + CE_TITLE]
    mov edi, COL_BLACK
    call cal_draw_str_clip
    jmp .we_nx
.we_timed:
    movzx eax, byte [edi + CE_SHOUR]
    movzx ecx, byte [cal_wk_start_hr]
    sub eax, ecx
    jl .we_nx
    cmp eax, [cal_wk_vis_hrs]
    jge .we_nx
    imul eax, [cal_wk_hour_h]
    add eax, [cli_y]
    add eax, [cal_body_y]
    add eax, 48
    mov ebx, eax
    mov eax, [cal_cell_x]
    add eax, 2
    mov ecx, [cal_wk_col_w]
    sub ecx, 5
    push edi
    mov esi, edx
    mov edx, [cal_wk_hour_h]
    dec edx
    call gfx_fill_rect
    pop edi
    add eax, 2
    add ebx, 2
    shr ecx, 3
    lea esi, [edi + CE_TITLE]
    mov edi, COL_BLACK
    call cal_draw_str_clip
.we_nx:
    pop esi
    inc esi
    jmp .we_l
.we_done:
    ; Current-time neon-magenta indicator line across Today's column
    mov eax, [cal_cd_y]
    cmp eax, [rtc_year]
    jne .wk_no_now
    mov al, [cal_cd_m]
    cmp al, [rtc_month]
    jne .wk_no_now
    mov al, [cal_cd_d]
    cmp al, [rtc_day]
    jne .wk_no_now
    movzx eax, byte [rtc_hour]
    movzx ebx, byte [cal_wk_start_hr]
    sub eax, ebx
    jl .wk_no_now
    cmp eax, [cal_wk_vis_hrs]
    jge .wk_no_now
    imul eax, [cal_wk_hour_h]
    push eax
    movzx eax, byte [rtc_min]
    imul eax, [cal_wk_hour_h]
    xor edx, edx
    mov ecx, 60
    div ecx
    pop edx
    add eax, edx
    add eax, [cli_y]
    add eax, [cal_body_y]
    add eax, 48
    mov ebx, eax
    mov eax, [cal_cell_x]
    mov ecx, [cal_wk_col_w]
    mov edx, 2
    mov esi, 0x00FF2090
    call gfx_fill_rect
.wk_no_now:
    pop ecx
    inc ecx
    cmp ecx, 7
    jb .col_l
    popad
    ret

; --- Day / Schedule View ---
cal_draw_day_view:
    pushad
    mov eax, [cli_x]
    add eax, [cal_grid_x]
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    mov ecx, [cal_grid_w]
    mov edx, 24
    mov esi, [thm_cell_bg]
    call gfx_fill_rect
    add eax, 8
    add ebx, 4
    mov esi, str_cal_up
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 16
    mov esi, str_cal_dn
    call gfx_draw_string
    add eax, 24
    mov esi, str_cal_day_hdr
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 108
    mov edi, cal_tmp_date
    push eax
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    call gcal_fmt_iso_date
    pop eax
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    add ebx, 4
    mov esi, cal_tmp_date
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; Hour grid
    xor ecx, ecx
.dh_l:
    cmp ecx, [cal_wk_vis_hrs]
    jae .dh_evs
    mov eax, ecx
    imul eax, [cal_wk_hour_h]
    add eax, [cli_y]
    add eax, [cal_body_y]
    add eax, 48
    mov ebx, eax
    mov eax, [cli_x]
    add eax, [cal_grid_x]
    push ecx
    movzx edx, byte [cal_wk_start_hr]
    add edx, ecx
    mov edi, cal_tmp_hhmm
    push ebx
    mov bl, dl
    xor cl, cl
    call gcal_fmt_hhmm
    pop ebx
    mov esi, cal_tmp_hhmm
    mov edi, 0x0080A0B8
    call gfx_draw_string
    add eax, 48
    mov ecx, [cal_grid_w]
    sub ecx, 50
    mov esi, [thm_grid_line]
    call gfx_hline
    pop ecx
    inc ecx
    jmp .dh_l

.dh_evs:
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    call cal_build_day_list
    xor esi, esi
.de_l:
    cmp esi, [cal_day_ev_cnt]
    jae .done
    push esi
    mov edi, [cal_day_ev_idx + esi*4]
    imul edi, CAL_EVENT_SZ
    add edi, CAL_EVENTS_V2_ADDR
    movzx edx, byte [edi + CE_COLOR]
    mov edx, [cal_ev_colors + edx*4]
    test byte [edi + CE_FLAGS], CEF_ALLDAY
    jz .de_t
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    add ebx, 25
    jmp .de_draw
.de_t:
    movzx eax, byte [edi + CE_SHOUR]
    movzx ecx, byte [cal_wk_start_hr]
    sub eax, ecx
    jl .de_nx
    cmp eax, [cal_wk_vis_hrs]
    jge .de_nx
    imul eax, [cal_wk_hour_h]
    add eax, [cli_y]
    add eax, [cal_body_y]
    add eax, 48
    mov ebx, eax
.de_draw:
    mov eax, [cli_x]
    add eax, [cal_grid_x]
    add eax, 50
    mov ecx, [cal_grid_w]
    sub ecx, 54
    push edi
    mov esi, edx
    mov edx, 22
    call gfx_fill_rect
    pop edi
    add eax, 6
    add ebx, 3
    lea esi, [edi + CE_TITLE]
    mov edi, COL_BLACK
    call gfx_draw_string
.de_nx:
    pop esi
    inc esi
    jmp .de_l
.done:
    ; Current-time neon-magenta indicator line when viewing Today
    mov eax, [cal_view_year]
    cmp eax, [rtc_year]
    jne .dy_no_now
    mov al, [cal_view_month]
    cmp al, [rtc_month]
    jne .dy_no_now
    mov al, [cal_sel_day]
    cmp al, [rtc_day]
    jne .dy_no_now
    movzx eax, byte [rtc_hour]
    movzx ebx, byte [cal_wk_start_hr]
    sub eax, ebx
    jl .dy_no_now
    cmp eax, [cal_wk_vis_hrs]
    jge .dy_no_now
    imul eax, [cal_wk_hour_h]
    push eax
    movzx eax, byte [rtc_min]
    imul eax, [cal_wk_hour_h]
    xor edx, edx
    mov ecx, 60
    div ecx
    pop edx
    add eax, edx
    add eax, [cli_y]
    add eax, [cal_body_y]
    add eax, 48
    mov ebx, eax
    mov eax, [cli_x]
    add eax, [cal_grid_x]
    add eax, 48
    mov ecx, [cal_grid_w]
    sub ecx, 50
    mov edx, 2
    mov esi, 0x00FF2090
    call gfx_fill_rect
.dy_no_now:
    popad
    ret

; --- Right Sidebar (Clock Card + Sorted Agenda + Full Event Editor) ---
cal_draw_sidebar:
    pushad
    ; Vertical divider
    mov eax, [cli_x]
    add eax, [cal_side_x]
    sub eax, 3
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    mov edx, [cal_body_h]
    mov esi, [thm_grid_line]
    call gfx_vline

    ; Clock card
    mov eax, [cli_x]
    add eax, [cal_side_x]
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    mov ecx, [cal_side_w]
    mov edx, 48
    mov esi, 0x0007121A
    call gfx_fill_rect
    mov esi, [thm_accent]
    call gfx_rect_outline

    add eax, 8
    add ebx, 6
    mov esi, cal_clock_buf
    mov edi, 0x0000F0FF
    call gfx_draw_string
    add eax, 76
    mov esi, cal_date_buf
    mov edi, 0x00E0F0FF
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, [cal_side_x]
    add eax, 8
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    add ebx, 26
    mov esi, str_cal_sel_lbl
    mov edi, 0x00FFB800
    call gfx_draw_string
    add eax, 40
    push eax
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    mov edi, cal_tmp_date
    call gcal_fmt_iso_date
    pop eax
    mov ebx, [cli_y]
    add ebx, [cal_body_y]
    add ebx, 26
    mov esi, cal_tmp_date
    mov edi, 0x0050E890
    call gfx_draw_string

    ; Event list rows
    mov eax, [cal_view_year]
    movzx ebx, byte [cal_view_month]
    movzx ecx, byte [cal_sel_day]
    call cal_build_day_list

    mov eax, [cli_x]
    add eax, [cal_side_x]
    mov ebx, [cli_y]
    add ebx, [cal_list_y0]
    add ebx, 2
    mov esi, str_cal_agenda
    mov edi, [thm_accent]
    call gfx_draw_string

    cmp dword [cal_day_ev_cnt], 0
    jne .ev_list
    add ebx, 22
    mov esi, str_cal_none
    mov edi, 0x00708090
    call gfx_draw_string
    jmp .draw_ed

.ev_list:
    mov ecx, [cal_list_scroll]
    xor esi, esi
.el_l:
    cmp esi, [cal_list_vis]
    jae .draw_ed
    cmp ecx, [cal_day_ev_cnt]
    jae .draw_ed
    push ecx
    push esi
    mov edi, [cal_day_ev_idx + ecx*4]
    mov [cal_tmp_slot], edi
    imul edi, CAL_EVENT_SZ
    add edi, CAL_EVENTS_V2_ADDR

    mov eax, [cli_x]
    add eax, [cal_side_x]
    mov ebx, esi
    imul ebx, [cal_list_row_h]
    add ebx, [cli_y]
    add ebx, [cal_list_y0]
    add ebx, 18
    mov ecx, [cal_side_w]
    mov edx, [cal_list_row_h]
    sub edx, 3
    push esi
    push edi
    mov esi, [thm_cell_bg]
    mov ebp, [cal_tmp_slot]
    cmp ebp, [cal_sel_ev_idx]
    jne .row_bg
    mov esi, 0x00244A68
.row_bg:
    call gfx_fill_rect
    pop edi
    pop esi
    ; Color bar
    push edi
    movzx edx, byte [edi + CE_COLOR]
    mov esi, [cal_ev_colors + edx*4]
    mov ecx, 5
    mov edx, [cal_list_row_h]
    sub edx, 3
    call gfx_fill_rect
    pop edi
    ; Line 1: [G]/[L] + time (wide mode) + Title
    add eax, 8
    add ebx, 2
    push eax
    push ebx
    push edi
    mov esi, str_cal_tag_l
    test byte [edi + CE_FLAGS], CEF_GOOGLE
    jz .tg_d
    mov esi, str_cal_tag_g
.tg_d:
    mov edi, 0x0050E890
    call gfx_draw_string
    pop edi
    add eax, 26
    cmp byte [cal_is_wide], 1
    jne .row_narrow
    ; Wide mode: prefix time or ALLDAY
    test byte [edi + CE_FLAGS], CEF_ALLDAY
    jnz .row_ad
    push edi
    push eax
    push ebx
    mov esi, edi
    mov edi, cal_pill_buf
    mov bl, [esi + CE_SHOUR]
    mov cl, [esi + CE_SMIN]
    call gcal_fmt_hhmm
    mov byte [edi + 5], '-'
    add edi, 6
    mov bl, [esi + CE_EHOUR]
    mov cl, [esi + CE_EMIN]
    call gcal_fmt_hhmm
    mov byte [edi + 5], ' '
    add edi, 6
    add esi, CE_TITLE
    mov ecx, 42
    call gcal_copy_n
    pop ebx
    pop eax
    pop edi
    mov esi, cal_pill_buf
    jmp .row_t1
.row_ad:
    lea esi, [edi + CE_TITLE]
.row_t1:
    push edi
    mov edi, [thm_panel_fg]
    mov ecx, [cal_side_w]
    sub ecx, 38
    shr ecx, 3
    call cal_draw_str_clip
    pop edi
    ; Line 2: Location if present
    cmp byte [edi + CE_LOC], 0
    je .row_end
    add ebx, 16
    lea esi, [edi + CE_LOC]
    mov edi, 0x0080A8C0
    call cal_draw_str_clip
    jmp .row_end
.row_narrow:
    lea esi, [edi + CE_TITLE]
    mov edi, [thm_panel_fg]
    mov ecx, [cal_side_w]
    sub ecx, 38
    shr ecx, 3
    call cal_draw_str_clip
.row_end:
    pop ebx
    pop eax
    pop esi
    pop ecx
    inc esi
    inc ecx
    jmp .el_l

    ; --- Editor Panel ---
.draw_ed:
    mov eax, [cli_x]
    add eax, [cal_side_x]
    mov ebx, [cli_y]
    add ebx, [cal_ed_y]
    mov ecx, [cal_side_w]
    mov edx, [cal_ed_h]
    mov esi, [thm_deck_bg]
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline

    add eax, 6
    add ebx, 4
    mov esi, str_cal_ed_new
    cmp byte [cal_edit_mode], 1
    jne .eh_d
    mov esi, str_cal_ed_edit
.eh_d:
    mov edi, [thm_accent]
    call gfx_draw_string

    mov eax, [cal_side_x]
    add eax, [cal_side_w]
    sub eax, 50
    mov ebx, [cal_ed_y]
    add ebx, 1
    mov ecx, 46
    mov esi, str_cal_new_btn
    xor edx, edx
    call cal_draw_btn

    ; Title box (y=24)
    mov eax, [cli_x]
    add eax, [cal_side_x]
    add eax, 6
    mov ebx, [cli_y]
    add ebx, [cal_ed_y]
    add ebx, 25
    mov ecx, [cal_side_w]
    sub ecx, 12
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    cmp byte [cal_focus_field], 1
    jne .tb_o
    mov esi, [thm_accent]
.tb_o:
    call gfx_rect_outline
    add eax, 4
    add ebx, 3
    mov esi, cal_in_title
    mov edi, COL_BLACK
    push ecx
    sub ecx, 8
    shr ecx, 3
    call cal_draw_str_clip
    cmp byte [cal_focus_field], 1
    jne .tb_nc
    call cal_draw_caret
.tb_nc:
    pop ecx

    ; Start / End / AllDay (y=52)
    mov eax, [cli_x]
    add eax, [cal_side_x]
    add eax, 6
    mov ebx, [cli_y]
    add ebx, [cal_ed_y]
    add ebx, 52
    mov ecx, 50
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    cmp byte [cal_focus_field], 2
    jne .sb_o
    mov esi, [thm_accent]
.sb_o:
    call gfx_rect_outline
    add eax, 4
    add ebx, 3
    mov esi, cal_in_start
    mov edi, COL_BLACK
    call gfx_draw_string
    cmp byte [cal_focus_field], 2
    jne .sb_nc
    mov ecx, 5
    call cal_draw_caret
.sb_nc:

    mov eax, [cli_x]
    add eax, [cal_side_x]
    add eax, 62
    mov ebx, [cli_y]
    add ebx, [cal_ed_y]
    add ebx, 52
    mov ecx, 50
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    cmp byte [cal_focus_field], 3
    jne .eb_o
    mov esi, [thm_accent]
.eb_o:
    call gfx_rect_outline
    add eax, 4
    add ebx, 3
    mov esi, cal_in_end
    mov edi, COL_BLACK
    call gfx_draw_string
    cmp byte [cal_focus_field], 3
    jne .eb_nc
    mov ecx, 5
    call cal_draw_caret
.eb_nc:

    mov eax, [cli_x]
    add eax, [cal_side_x]
    add eax, 118
    mov ebx, [cli_y]
    add ebx, [cal_ed_y]
    add ebx, 55
    mov esi, str_cal_ad_off
    cmp byte [cal_in_allday], 1
    jne .ad_d
    mov esi, str_cal_ad_on
.ad_d:
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    ; Location box (wide mode only)
    mov ebx, [cal_ed_y]
    add ebx, 80
    cmp byte [cal_is_wide], 1
    jne .swatches
    push ebx
    mov eax, [cli_x]
    add eax, [cal_side_x]
    add eax, 6
    add ebx, [cli_y]
    mov ecx, [cal_side_w]
    sub ecx, 12
    mov edx, 22
    mov esi, COL_WHITE
    call gfx_fill_rect
    mov esi, COL_DKGRAY
    cmp byte [cal_focus_field], 4
    jne .lb_o
    mov esi, [thm_accent]
.lb_o:
    call gfx_rect_outline
    add eax, 4
    add ebx, 3
    mov esi, cal_in_loc
    mov edi, COL_BLACK
    call gfx_draw_string
    cmp byte [cal_focus_field], 4
    jne .lb_nc
    push ecx
    sub ecx, 8
    shr ecx, 3
    call cal_draw_caret
    pop ecx
.lb_nc:
    pop ebx
    add ebx, 30

.swatches:
    push ebx
    mov eax, [cli_x]
    add eax, [cal_side_x]
    add eax, 6
    add ebx, [cli_y]
    xor ecx, ecx
.sw_l:
    push ecx
    mov esi, [cal_ev_colors + ecx*4]
    mov ecx, 20
    mov edx, 16
    call gfx_fill_rect
    pop ecx
    push ecx
    cmp cl, [cal_in_color]
    jne .sw_n
    mov esi, COL_WHITE
    mov ecx, 20
    mov edx, 16
    call gfx_rect_outline
.sw_n:
    pop ecx
    add eax, 24
    inc ecx
    cmp ecx, 6
    jb .sw_l
    pop ebx

    ; Action buttons [+Add/Save] [Del] [Chime]
    add ebx, 28
    mov eax, [cal_side_x]
    add eax, 6
    mov ecx, 60
    mov esi, str_cal_add
    cmp byte [cal_edit_mode], 1
    jne .ab_d
    mov esi, str_cal_save
.ab_d:
    xor edx, edx
    call cal_draw_btn

    add eax, 66
    mov ecx, 48
    mov esi, str_cal_del
    call cal_draw_btn

    add eax, 54
    mov ecx, 56
    mov esi, str_cal_chime
    call cal_draw_btn
    popad
    ret

; --- Gmail / Google Calendar Setup Overlay ---
cal_draw_gmail_setup:
    pushad
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 40
    mov esi, str_gm_cal_hdr
    mov edi, [thm_accent]
    call gfx_draw_string

    ; Mode buttons row (y=58)
    mov eax, 14
    mov ebx, 58
    mov ecx, 60
    mov esi, str_gm_m0
    xor edx, edx
    cmp byte [gcal_mode], 0
    jne .m0
    mov edx, 1
.m0:
    call cal_draw_btn

    mov eax, 80
    mov ecx, 112
    mov esi, str_gm_m1
    xor edx, edx
    cmp byte [gcal_mode], 1
    jne .m1
    mov edx, 1
.m1:
    call cal_draw_btn

    mov eax, 198
    mov ecx, 106
    mov esi, str_gm_m2
    xor edx, edx
    cmp byte [gcal_mode], 2
    jne .m2
    mov edx, 1
.m2:
    call cal_draw_btn

    mov eax, 310
    mov ecx, 100
    mov esi, str_gm_m3
    xor edx, edx
    cmp byte [gcal_mode], 3
    jne .m3
    mov edx, 1
.m3:
    call cal_draw_btn

    ; Timezone row (y=94)
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 98
    mov esi, str_gm_tz_lbl
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, 110
    mov ebx, 94
    mov ecx, 26
    mov esi, str_cal_lt
    xor edx, edx
    call cal_draw_btn

    mov edi, cal_tz_buf
    mov word [edi], 'UT'
    mov word [edi + 2], 'C+'
    mov eax, [gcal_tz_offset]
    test eax, eax
    jns .tz_pos
    mov byte [edi + 3], '-'
    neg eax
.tz_pos:
    add edi, 4
    call fmt_dec
    mov eax, [cli_x]
    add eax, 144
    mov ebx, [cli_y]
    add ebx, 98
    mov esi, cal_tz_buf
    mov edi, [thm_accent]
    call gfx_draw_string

    mov eax, 210
    mov ebx, 94
    mov ecx, 26
    mov esi, str_cal_gt
    xor edx, edx
    call cal_draw_btn

    ; Fields based on gcal_mode
    mov ecx, [cal_lay_w]
    sub ecx, 32
    cmp byte [gcal_mode], 1
    je .df_m1
    cmp byte [gcal_mode], 2
    je .df_m2
    cmp byte [gcal_mode], 3
    je .df_m3
    jmp .acts

.df_m1:
    mov ebx, 132
    mov esi, str_gm_f_url
    mov edx, gcal_url
    mov edi, 0
    call cal_draw_setup_field
    mov ebx, 178
    mov esi, str_gm_f_tok
    mov edx, gcal_token
    mov edi, 1
    call cal_draw_setup_field
    jmp .acts
.df_m2:
    mov ebx, 132
    mov esi, str_gm_f_cid
    mov edx, gcal_cid
    mov edi, 0
    call cal_draw_setup_field
    mov ebx, 178
    mov esi, str_gm_f_csec
    mov edx, gcal_csec
    mov edi, 1
    call cal_draw_setup_field
    mov ebx, 224
    mov esi, str_gm_f_rtok
    mov edx, gcal_rtok
    mov edi, 2
    call cal_draw_setup_field
    mov ebx, 270
    mov esi, str_gm_f_calid
    mov edx, gcal_cal_id
    mov edi, 3
    call cal_draw_setup_field
    jmp .acts
.df_m3:
    mov ebx, 132
    mov esi, str_gm_f_ics
    mov edx, gcal_url
    mov edi, 0
    call cal_draw_setup_field

.acts:
    mov ebx, 326
    mov eax, 14
    mov ecx, 62
    mov esi, str_cal_save
    xor edx, edx
    call cal_draw_btn

    mov eax, 82
    mov ecx, 86
    mov esi, str_gm_b_sync
    xor edx, edx
    call cal_draw_btn

    mov eax, 174
    mov ecx, 86
    mov esi, str_gm_b_demo
    xor edx, edx
    call cal_draw_btn

    mov eax, 266
    mov ecx, 60
    mov esi, str_gm_b_clr
    xor edx, edx
    call cal_draw_btn

    mov eax, 332
    mov ecx, 64
    mov esi, str_gm_b_back
    xor edx, edx
    call cal_draw_btn

    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 368
    mov esi, str_gm_hint
    mov edi, 0x0080A8C0
    call gfx_draw_string
    popad
    ret

; Draw labeled input box in Gmail Setup: EBX=y, ESI=label, EDX=buf, EDI=field_idx
cal_draw_setup_field:
    pushad
    push edx
    push edi
    mov eax, [cli_x]
    add eax, 14
    add ebx, [cli_y]
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add ebx, 18
    mov ecx, [cal_lay_w]
    sub ecx, 28
    mov edx, 24
    mov esi, COL_WHITE
    call gfx_fill_rect
    pop edi
    mov esi, COL_DKGRAY
    movzx edx, byte [cal_setup_focus]
    cmp edx, edi
    jne .fo
    mov esi, [thm_accent]
.fo:
    call gfx_rect_outline
    pop esi                             ; buf ptr
    add eax, 4
    add ebx, 4
    sub ecx, 8
    shr ecx, 3
    push edi
    mov edi, COL_BLACK
    call cal_draw_str_clip
    pop edi
    movzx edx, byte [cal_setup_focus]
    cmp edx, edi
    jne .no_sc
    call cal_draw_caret
.no_sc:
    popad
    ret

; ----------------------------------------------------------------------------
; Calendar State & Strings
; ----------------------------------------------------------------------------
cal_view_year:      dd 2026
cal_view_month:     db 12
cal_sel_day:        db 26
cal_view_mode:      db 0                ; 0=Month, 1=Week, 2=Day, 3=Gmail Setup
cal_wk_start_hr:    db 7
cal_first_dow:      dd 0
cal_cell_x:         dd 0
cal_cell_y:         dd 0
cal_cd_y:           dd 0
cal_cd_m:           db 0
cal_cd_d:           db 0
cal_wk_sun_y:       dd 0
cal_wk_sun_m:       db 0
cal_wk_sun_d:       db 0
cal_tmp_y:          dd 0
cal_tmp_m:          db 0
cal_tmp_d:          db 0
cal_tmp_times:      dd 0
cal_tmp_slot:       dd 0

; Layout cache (recomputed in cal_compute_layout)
cal_lay_w:          dd 500
cal_lay_h:          dd 418
cal_is_wide:        db 0
cal_side_x:         dd 292
cal_side_w:         dd 204
cal_grid_x:         dd 6
cal_grid_w:         dd 282
cal_body_y:         dd 36
cal_body_h:         dd 358
cal_cell_w:         dd 40
cal_cell_h:         dd 56
cal_wk_gutter:      dd 46
cal_wk_col_w:       dd 33
cal_wk_vis_hrs:     dd 10
cal_wk_hour_h:      dd 31
cal_btn_sync_x:     dd 350
cal_btn_gmail_x:    dd 396
cal_btn_full_x:     dd 450
cal_ed_y:           dd 242
cal_ed_h:           dd 152
cal_list_y0:        dd 90
cal_list_h:         dd 128
cal_list_row_h:     dd 24
cal_list_vis:       dd 5

; Selection, Editor & Reminders
cal_day_ev_cnt:     dd 0
cal_day_ev_idx:     times 32 dd 0
cal_list_scroll:    dd 0
cal_sel_ev_idx:     dd -1
cal_edit_mode:      db 0
cal_focus_field:    db 1
cal_setup_focus:    db 0
cal_in_allday:      db 0
cal_in_color:       db 0
cal_in_title_len:   dd 0
cal_in_title:       times 64 db 0
cal_in_loc_len:     dd 0
cal_in_loc:         times 48 db 0
cal_in_start_len:   dd 5
cal_in_start:       times 8 db 0
cal_in_end_len:     dd 5
cal_in_end:         times 8 db 0

cal_alarm_ttl:      dd 0
cal_last_alm_min:   db 0xFF
cal_alarm_text:     times 56 db 0

cal_clock_buf:      times 12 db 0
cal_date_buf:       times 16 db 0
cal_tmp_date:       times 16 db 0
cal_tmp_hhmm:       times 8 db 0
cal_tz_buf:         times 12 db 0
cal_pill_buf:       times 72 db 0

cal_ev_colors:
    dd 0x0000D8F0                       ; 0: Cyan
    dd 0x00FF50A8                       ; 1: Magenta
    dd 0x0050E890                       ; 2: Green
    dd 0x00FFC020                       ; 3: Amber
    dd 0x0070A8FF                       ; 4: Blue
    dd 0x00FF7860                       ; 5: Coral

cal_month_names:
    dd str_m1, str_m2, str_m3, str_m4, str_m5, str_m6
    dd str_m7, str_m8, str_m9, str_m10, str_m11, str_m12
cal_dow_ptrs:
    dd str_dw0, str_dw1, str_dw2, str_dw3, str_dw4, str_dw5, str_dw6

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

str_dw0: db "SU", 0
str_dw1: db "MO", 0
str_dw2: db "TU", 0
str_dw3: db "WE", 0
str_dw4: db "TH", 0
str_dw5: db "FR", 0
str_dw6: db "SA", 0

str_cal_lt:         db "<", 0
str_cal_gt:         db ">", 0
str_cal_up:         db "^", 0
str_cal_dn:         db "v", 0
str_cal_today:      db "Today", 0
str_cal_mo_s:       db "Mo", 0
str_cal_wk_s:       db "Wk", 0
str_cal_dy_s:       db "Dy", 0
str_cal_mo_l:       db "Month", 0
str_cal_wk_l:       db "Week", 0
str_cal_dy_l:       db "Day", 0
str_cal_sync:       db "Sync", 0
str_cal_gmail:      db "Gmail", 0
str_cal_full:       db "Full", 0
str_cal_norm:       db "Norm", 0
str_cal_agenda:     db "AGENDA", 0
str_cal_sel_lbl:    db "SEL:", 0
str_cal_day_hdr:    db "DAY SCHEDULE", 0
str_cal_none:       db "(no events)", 0
str_cal_more:       db "+more", 0
str_cal_tag_g:      db "[G]", 0
str_cal_tag_l:      db "[L]", 0
str_cal_ed_new:     db "NEW EVENT", 0
str_cal_ed_edit:    db "EDIT EVENT", 0
str_cal_new_btn:    db "+New", 0
str_cal_add:        db "+Add", 0
str_cal_save:       db "Save", 0
str_cal_del:        db "Del", 0
str_cal_chime:      db "Chime", 0
str_cal_ad_off:     db "[ ] AllDay", 0
str_cal_ad_on:      db "[x] AllDay", 0
str_cal_alarm_pfx:  db "REMIND: ", 0
str_cal_def_st:     db "09:00", 0
str_cal_def_en:     db "10:00", 0
str_cal_seed1:      db "Boot Check OK", 0
str_cal_seed2:      db "Test WACF004", 0
str_cal_cfg_saved:  db "Gmail config saved to HackFS gcal.cfg", 0

str_gm_cal_hdr:     db "GMAIL / GOOGLE CALENDAR SYNC SETUP (TLS 1.3)", 0
str_gm_m0:          db "Off", 0
str_gm_m1:          db "Bridge 2-Way", 0
str_gm_m2:          db "OAuth 2-Way", 0
str_gm_m3:          db "iCal .ics", 0
str_gm_tz_lbl:      db "Timezone:", 0
str_gm_f_url:       db "Apps Script Web App URL:", 0
str_gm_f_tok:       db "Bridge Secret Token:", 0
str_gm_f_cid:       db "OAuth 2.0 Client ID:", 0
str_gm_f_csec:      db "OAuth 2.0 Client Secret:", 0
str_gm_f_rtok:      db "OAuth 2.0 Refresh Token:", 0
str_gm_f_calid:     db "Calendar ID (default: primary):", 0
str_gm_f_ics:       db "Secret/Public iCal Feed URL (.ics):", 0
str_gm_b_sync:      db "Sync Now", 0
str_gm_b_demo:      db "Demo ICS", 0
str_gm_b_clr:       db "Clear", 0
str_gm_b_back:      db "Back", 0
str_gm_hint:        db "Tip: Run scripts\\setup_gcal.ps1 on Windows for zero-typing setup.", 0
