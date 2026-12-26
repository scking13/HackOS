; ============================================================================
; HackOS 95 - Cyberpunk Performance Monitor & Task Manager (v0.12)
; ============================================================================
; High-RAM arena at PERF_RAM_BASE (0x01300000):
;   +0x0000: cpu_hist (60 bytes, 0..100%)
;   +0x0040: ram_hist (60 bytes, 0..100%)
;   +0x0080: irq_hist (60 dwords, total IRQs/sec)
;
; Tabs: 0 = CPU & RAM, 1 = Programs (Task Manager), 2 = System I/O
; ============================================================================

PERF_HIST_LEN       equ 60
PERF_CPU_HIST       equ (PERF_RAM_BASE + 0x0000)
PERF_RAM_HIST       equ (PERF_RAM_BASE + 0x0040)
PERF_IRQ_HIST       equ (PERF_RAM_BASE + 0x0080)
PERF_PROC_VIS       equ 11

; ----------------------------------------------------------------------------
; perf_init: zeroes high-RAM history buffers & snapshots initial RDTSC / IRQs
; ----------------------------------------------------------------------------
perf_init:
    pushad
    mov edi, PERF_RAM_BASE
    xor eax, eax
    mov ecx, 256                        ; 1 KB zeroed
    rep stosd

    mov byte [perf_tab], 0
    mov dword [perf_sel_proc], 0
    mov dword [perf_scroll], 0
    mov dword [perf_cpu_pct], 0
    mov dword [perf_cpu_mhz], 0
    mov dword [perf_ram_used_kb], 11520
    mov dword [perf_ram_pct], 0
    mov dword [perf_open_cnt], 0
    mov dword [perf_idle_acc_lo], 0
    mov dword [perf_idle_acc_hi], 0

    mov eax, [BOOTINFO_ADDR + BI_MEM_KB]
    cmp eax, 4096
    jae .mem_ok
    mov eax, 65536
.mem_ok:
    mov [perf_ram_total_kb], eax

    rdtsc
    mov [perf_prev_tsc_lo], eax
    mov [perf_prev_tsc_hi], edx

    mov eax, [irq_pit_cnt]
    mov [perf_prev_pit], eax
    mov eax, [irq_kbd_cnt]
    mov [perf_prev_kbd], eax
    mov eax, [irq_ps2_cnt]
    mov [perf_prev_ps2], eax
    mov eax, [wacom_irq_count]
    mov [perf_prev_wac], eax

    call perf_compute_ram
    popad
    ret

; ----------------------------------------------------------------------------
; perf_enter_idle / perf_exit_idle: brackets `hlt` in main_loop
; ----------------------------------------------------------------------------
perf_enter_idle:
    push eax
    push edx
    rdtsc
    mov [perf_idle_t0_lo], eax
    mov [perf_idle_t0_hi], edx
    pop edx
    pop eax
    ret

perf_exit_idle:
    push eax
    push edx
    rdtsc
    sub eax, [perf_idle_t0_lo]
    sbb edx, [perf_idle_t0_hi]
    ; Ignore negative wrap anomalies
    test edx, edx
    js .done
    add [perf_idle_acc_lo], eax
    adc [perf_idle_acc_hi], edx
.done:
    pop edx
    pop eax
    ret

; ----------------------------------------------------------------------------
; perf_compute_ram: estimates HackOS active physical RAM footprint in KB
; ----------------------------------------------------------------------------
perf_compute_ram:
    pushad
    ; Fixed OS core allocations (see bootinfo.inc):
    ;   Kernel+BSS (304) + Backbuf (4096) + Net/WiFi/TLS/SSH/FS (2560) +
    ;   ImgCache (2048) + Core Buffers (2048) = ~11,056 KB
    mov ebx, 11056
    xor edx, edx                        ; open window count
    xor ecx, ecx
.l:
    cmp ecx, WIN_COUNT
    jae .done
    imul esi, ecx, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 0
    je .nx
    inc edx
    add ebx, [perf_app_ram_kb + ecx*4]
.nx:
    inc ecx
    jmp .l
.done:
    mov [perf_open_cnt], edx
    mov [perf_ram_used_kb], ebx
    mov ecx, [perf_ram_total_kb]
    cmp ecx, 1
    jae .pct
    mov ecx, 65536
.pct:
    ; pct = (used_kb * 100) / total_kb
    mov eax, ebx
    imul eax, 100
    xor edx, edx
    div ecx
    cmp eax, 100
    jbe .save
    mov eax, 100
.save:
    mov [perf_ram_pct], eax
    popad
    ret

; ----------------------------------------------------------------------------
; perf_tick_1hz: computes real CPU%, MHz, IRQ/s, RAM% and updates 60s history
; ----------------------------------------------------------------------------
perf_tick_1hz:
    pushad
    rdtsc
    mov esi, eax                        ; save now_lo
    mov edi, edx                        ; save now_hi

    sub eax, [perf_prev_tsc_lo]
    sbb edx, [perf_prev_tsc_hi]
    mov [perf_prev_tsc_lo], esi
    mov [perf_prev_tsc_hi], edi

    ; Shift total_cyc right 10 bits -> safe 32-bit kilo-cycles
    shrd eax, edx, 10
    mov ecx, eax                        ; ecx = total_kcyc

    ; Shift idle_acc right 10 bits -> idle_kcyc & reset accumulator
    mov eax, [perf_idle_acc_lo]
    mov edx, [perf_idle_acc_hi]
    mov dword [perf_idle_acc_lo], 0
    mov dword [perf_idle_acc_hi], 0
    shrd eax, edx, 10
    mov ebx, eax                        ; ebx = idle_kcyc

    cmp ecx, 100
    jb .skip_cpu

    ; Approximate CPU MHz: total_kcyc * 1024 / 1,000,000 ~= total_kcyc / 977
    push edx
    mov eax, ecx
    xor edx, edx
    mov esi, 977
    div esi
    mov [perf_cpu_mhz], eax
    pop edx

    ; Clamp idle_kcyc <= total_kcyc
    cmp ebx, ecx
    jbe .busy
    mov ebx, ecx
.busy:
    mov eax, ecx
    sub eax, ebx                        ; busy_kcyc
    ; Avoid overflow: if busy_kcyc > 40,000,000 shift both right 8 bits
    cmp ecx, 40000000
    jbe .div_go
    shr eax, 8
    shr ecx, 8
.div_go:
    imul eax, 100
    xor edx, edx
    div ecx
    cmp eax, 100
    jbe .cpu_ok
    mov eax, 100
.cpu_ok:
    mov [perf_cpu_pct], eax

.skip_cpu:
    ; IRQ rates (1 Hz deltas)
    mov eax, [irq_pit_cnt]
    mov ebx, eax
    sub ebx, [perf_prev_pit]
    mov [perf_prev_pit], eax
    mov [perf_pit_hz], ebx
    mov esi, ebx

    mov eax, [irq_kbd_cnt]
    mov ebx, eax
    sub ebx, [perf_prev_kbd]
    mov [perf_prev_kbd], eax
    mov [perf_kbd_hz], ebx
    add esi, ebx

    mov eax, [irq_ps2_cnt]
    mov ebx, eax
    sub ebx, [perf_prev_ps2]
    mov [perf_prev_ps2], eax
    mov [perf_ps2_hz], ebx
    add esi, ebx

    mov eax, [wacom_irq_count]
    mov ebx, eax
    sub ebx, [perf_prev_wac]
    mov [perf_prev_wac], eax
    mov [perf_wac_hz], ebx
    add esi, ebx
    mov [perf_tot_hz], esi

    call perf_compute_ram

    ; Shift cpu_hist left by 1, append perf_cpu_pct
    mov esi, PERF_CPU_HIST + 1
    mov edi, PERF_CPU_HIST
    mov ecx, PERF_HIST_LEN - 1
    rep movsb
    mov al, [perf_cpu_pct]
    mov [PERF_CPU_HIST + PERF_HIST_LEN - 1], al

    ; Shift ram_hist left by 1, append perf_ram_pct
    mov esi, PERF_RAM_HIST + 1
    mov edi, PERF_RAM_HIST
    mov ecx, PERF_HIST_LEN - 1
    rep movsb
    mov al, [perf_ram_pct]
    mov [PERF_RAM_HIST + PERF_HIST_LEN - 1], al

    ; Shift irq_hist left by 1 dword, append perf_tot_hz
    mov esi, PERF_IRQ_HIST + 4
    mov edi, PERF_IRQ_HIST
    mov ecx, PERF_HIST_LEN - 1
    rep movsd
    mov eax, [perf_tot_hz]
    mov [PERF_IRQ_HIST + (PERF_HIST_LEN - 1)*4], eax

    popad
    ret

; ----------------------------------------------------------------------------
; perf_handle_wheel / perf_handle_key / perf_handle_click
; ----------------------------------------------------------------------------
perf_handle_wheel:
    pushad
    cmp byte [perf_tab], 1
    jne .done
    add eax, [perf_sel_proc]
    cmp eax, 0
    jge .ok1
    xor eax, eax
.ok1:
    cmp eax, WIN_COUNT - 1
    jle .ok2
    mov eax, WIN_COUNT - 1
.ok2:
    mov [perf_sel_proc], eax
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

perf_handle_key:
    pushad
    cmp al, 9                           ; Tab cycles PerfMon tabs
    jne .chk_nav
    movzx eax, byte [perf_tab]
    inc eax
    cmp eax, 3
    jb .t_ok
    xor eax, eax
.t_ok:
    mov [perf_tab], al
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_nav:
    cmp byte [perf_tab], 1
    jne .done
    cmp al, 0x83                        ; Up
    jne .chk_dn
    cmp dword [perf_sel_proc], 0
    je .done
    dec dword [perf_sel_proc]
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_dn:
    cmp al, 0x84                        ; Down
    jne .chk_ent
    cmp dword [perf_sel_proc], WIN_COUNT - 1
    jae .done
    inc dword [perf_sel_proc]
    mov byte [gui_full_dirty], 1
    jmp .done
.chk_ent:
    cmp al, 10                          ; Enter -> Switch To / Launch
    jne .done
    mov edi, [perf_sel_proc]
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

perf_handle_click:
    pushad
    ; Tab bar y in [0..26)
    cmp ebx, 26
    jge .body
    cmp eax, 118
    jl .t0
    cmp eax, 236
    jl .t1
    cmp eax, 354
    jl .t2
    jmp .done
.t0: mov byte [perf_tab], 0
     mov byte [gui_full_dirty], 1
     jmp .done
.t1: mov byte [perf_tab], 1
     mov byte [gui_full_dirty], 1
     jmp .done
.t2: mov byte [perf_tab], 2
     mov byte [gui_full_dirty], 1
     jmp .done

.body:
    cmp byte [perf_tab], 1
    jne .done

    ; Process rows: y in [58..298), 12 rows x 20px
    cmp ebx, 58
    jl .done
    cmp ebx, 298
    jge .proc_btns
    sub ebx, 58
    mov eax, ebx
    xor edx, edx
    mov ecx, 20
    div ecx
    cmp eax, WIN_COUNT
    jae .done
    mov [perf_sel_proc], eax
    mov byte [gui_full_dirty], 1
    jmp .done

.proc_btns:
    ; Buttons row y in [314..340)
    cmp ebx, 314
    jl .done
    cmp ebx, 340
    jge .done
    mov edi, [perf_sel_proc]
    imul esi, edi, WIN_STRUCT_SZ
    add esi, win_table

    ; [Switch To] x=14..116
    cmp eax, 14
    jl .done
    cmp eax, 116
    jge .pb_min
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done
.pb_min:
    ; [Minimize] x=126..218
    cmp eax, 126
    jl .done
    cmp eax, 218
    jge .pb_end
    cmp byte [esi + WF_STATE], 1
    jne .done
    mov byte [esi + WF_STATE], 2
    call gui_promote_next_open
    mov byte [gui_full_dirty], 1
    jmp .done
.pb_end:
    ; [End Task] x=228..320
    cmp eax, 228
    jl .done
    cmp eax, 320
    jge .pb_ln
    mov byte [esi + WF_STATE], 0
    call gui_promote_next_open
    call perf_compute_ram
    mov byte [gui_full_dirty], 1
    jmp .done
.pb_ln:
    ; [Launch] x=330..412
    cmp eax, 330
    jl .done
    cmp eax, 412
    jge .done
    cmp edi, WIN_GREENHOUSE
    je .pb_gh
    call win_restore_and_focus
    call perf_compute_ram
    mov byte [gui_full_dirty], 1
    jmp .done
.pb_gh:
    call gh_open_window
    call perf_compute_ram
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; draw_client_perf: TAIL-JUMPED from draw_window (NO pushad; ends popad; ret!)
; ----------------------------------------------------------------------------
draw_client_perf:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    mov esi, [thm_panel_bg]
    call gfx_fill_rect

    ; Tab strip background
    mov edx, 26
    mov esi, [thm_btn_bg]
    call gfx_fill_rect

    mov edi, 0
    mov esi, str_pf_t0
    mov eax, [cli_x]
    add eax, 2
    mov ecx, 114
    call perf_draw_tab

    mov edi, 1
    mov esi, str_pf_t1
    mov eax, [cli_x]
    add eax, 120
    mov ecx, 114
    call perf_draw_tab

    mov edi, 2
    mov esi, str_pf_t2
    mov eax, [cli_x]
    add eax, 238
    mov ecx, 114
    call perf_draw_tab

    ; Accent line under tabs
    mov eax, [cli_x]
    mov ebx, [cli_y]
    add ebx, 26
    mov ecx, [cli_w]
    mov esi, [thm_accent]
    call gfx_hline

    cmp byte [perf_tab], 0
    je .draw_cpu_ram
    cmp byte [perf_tab], 1
    je .draw_procs
    jmp .draw_io

; --- Tab 0: CPU & RAM ---
.draw_cpu_ram:
    ; Top-left KPI Card: CPU
    mov eax, [cli_x]
    add eax, 12
    mov ebx, [cli_y]
    add ebx, 36
    mov ecx, 256
    mov edx, 64
    mov esi, 0x00071320
    call gfx_fill_rect
    mov esi, [thm_accent]
    call gfx_rect_outline

    add eax, 10
    add ebx, 6
    mov esi, str_pf_cpu_lbl
    mov edi, [thm_accent]
    call gfx_draw_string_bold
    add eax, 76
    push eax
    mov eax, [perf_cpu_pct]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x0040F090
    call gfx_draw_string_bold
    add eax, 30
    mov esi, str_pf_pct
    call gfx_draw_string_bold

    ; CPU MHz line
    mov eax, [cli_x]
    add eax, 22
    mov ebx, [cli_y]
    add ebx, 62
    push eax
    mov eax, [perf_cpu_mhz]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 44
    mov esi, str_pf_mhz
    call gfx_draw_string
    ; Small CPU progress bar
    mov eax, [cli_x]
    add eax, 22
    mov ebx, [cli_y]
    add ebx, 82
    mov ecx, 232
    mov edx, 10
    mov esi, [perf_cpu_pct]
    mov edi, 0x0000F0FF
    call perf_draw_bar

    ; Top-right KPI Card: RAM
    mov eax, [cli_x]
    add eax, 280
    mov ebx, [cli_y]
    add ebx, 36
    mov ecx, [cli_w]
    sub ecx, 292
    mov edx, 64
    mov esi, 0x00071320
    call gfx_fill_rect
    mov esi, 0x00FF2090
    call gfx_rect_outline

    add eax, 10
    add ebx, 6
    mov esi, str_pf_ram_lbl
    mov edi, 0x00FF2090
    call gfx_draw_string_bold
    add eax, 76
    push eax
    mov eax, [perf_ram_pct]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x00FFB800
    call gfx_draw_string_bold
    add eax, 30
    mov esi, str_pf_pct
    call gfx_draw_string_bold

    ; Used / Total MB
    mov eax, [cli_x]
    add eax, 290
    mov ebx, [cli_y]
    add ebx, 62
    push eax
    mov eax, [perf_ram_used_kb]
    shr eax, 10
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 28
    mov esi, str_pf_slash
    call gfx_draw_string
    add eax, 20
    push eax
    mov eax, [perf_ram_total_kb]
    shr eax, 10
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 38
    mov esi, str_pf_mb
    mov edi, [thm_panel_fg]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 290
    mov ebx, [cli_y]
    add ebx, 82
    mov ecx, [cli_w]
    sub ecx, 312
    mov edx, 10
    mov esi, [perf_ram_pct]
    mov edi, 0x00FF2090
    call perf_draw_bar

    ; 60-Second CPU Waveform Graph
    mov eax, [cli_x]
    add eax, 12
    mov ebx, [cli_y]
    add ebx, 110
    mov esi, str_pf_graph_hdr
    mov edi, [thm_accent]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 12
    mov ebx, [cli_y]
    add ebx, 128
    mov ecx, [cli_w]
    sub ecx, 24
    mov edx, 112
    mov [pf_gx], eax
    mov [pf_gy], ebx
    mov [pf_gw], ecx
    mov [pf_gh], edx
    mov esi, 0x00040B14
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline

    ; Horizontal 25% / 50% / 75% gridlines
    mov eax, [pf_gx]
    inc eax
    mov ecx, [pf_gw]
    sub ecx, 2
    mov esi, 0x00103044
    mov ebx, [pf_gy]
    add ebx, 28
    call gfx_hline
    add ebx, 28
    call gfx_hline
    add ebx, 28
    call gfx_hline

    ; Draw 60 vertical neon bars scaled to graph height (108px)
    xor ebp, ebp
.g_loop:
    cmp ebp, PERF_HIST_LEN
    jae .g_done
    movzx edx, byte [PERF_CPU_HIST + ebp]
    cmp edx, 100
    jbe .g_clamp
    mov edx, 100
.g_clamp:
    ; bar_h = edx * 106 / 100
    imul eax, edx, 106
    push edx
    xor edx, edx
    mov ecx, 100
    div ecx
    pop edx
    test eax, eax
    jnz .g_nz
    mov eax, 1
.g_nz:
    mov [pf_bh], eax
    ; bar_x = pf_gx + 4 + (ebp * (pf_gw - 8)) / 60
    mov eax, [pf_gw]
    sub eax, 8
    imul eax, ebp
    push edx
    xor edx, edx
    mov ecx, PERF_HIST_LEN
    div ecx
    pop edx
    add eax, [pf_gx]
    add eax, 4
    mov ebx, [pf_gy]
    add ebx, [pf_gh]
    sub ebx, 2
    sub ebx, [pf_bh]
    mov ecx, 6
    mov edx, [pf_bh]
    mov esi, 0x0000A8C8
    cmp edx, 75
    jb .g_col
    mov esi, 0x00FF2090
.g_col:
    call gfx_fill_rect
    ; Bright top cap pixel
    mov edx, 2
    mov esi, 0x0040F0FF
    call gfx_fill_rect
    inc ebp
    jmp .g_loop
.g_done:

    ; Memory Breakdown Box (y=252..374)
    mov eax, [cli_x]
    add eax, 12
    mov ebx, [cli_y]
    add ebx, 252
    mov esi, str_pf_mem_hdr
    mov edi, [thm_accent]
    call gfx_draw_string

    mov eax, [cli_x]
    add eax, 12
    mov ebx, [cli_y]
    add ebx, 270
    mov ecx, [cli_w]
    sub ecx, 24
    mov edx, 106
    mov esi, 0x00071320
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline

    add eax, 10
    add ebx, 6
    mov esi, str_pf_m1
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add ebx, 19
    mov esi, str_pf_m2
    call gfx_draw_string
    add ebx, 19
    mov esi, str_pf_m3
    call gfx_draw_string
    add ebx, 19
    mov esi, str_pf_m4
    call gfx_draw_string
    add ebx, 19
    mov esi, str_pf_m5
    mov edi, 0x0040F090
    call gfx_draw_string
    add eax, 180
    push eax
    mov eax, [perf_ram_total_kb]
    sub eax, [perf_ram_used_kb]
    jns .fr_ok
    xor eax, eax
.fr_ok:
    shr eax, 10
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    call gfx_draw_string
    add eax, 38
    mov esi, str_pf_mb
    call gfx_draw_string

    popad
    ret

; --- Tab 1: Programs (Task Manager) ---
.draw_procs:
    mov eax, [cli_x]
    add eax, 12
    mov ebx, [cli_y]
    add ebx, 36
    mov ecx, [cli_w]
    sub ecx, 24
    mov edx, 20
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    add eax, 6
    add ebx, 2
    mov esi, str_pf_phdr
    mov edi, [thm_accent]
    call gfx_draw_string

    movzx ebp, byte [z_order + WIN_COUNT - 1]
    xor ecx, ecx
.pl:
    cmp ecx, WIN_COUNT
    jae .p_btns
    push ecx
    mov eax, [cli_x]
    add eax, 12
    mov ebx, ecx
    imul ebx, 20
    add ebx, 58
    add ebx, [cli_y]
    mov [pf_ry], ebx
    mov edx, ecx
    mov ecx, [cli_w]
    sub ecx, 24

    mov esi, [thm_cell_dim]
    test edx, 1
    jz .p_bg
    mov esi, [thm_cell_bg]
.p_bg:
    cmp edx, [perf_sel_proc]
    jne .p_fill
    mov esi, [thm_menu_hl_bg]
.p_fill:
    push edx
    mov edx, 19
    call gfx_fill_rect
    pop edx

    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    push esi
    ; Name
    mov esi, [esi + WF_TITLE]
    mov eax, [cli_x]
    add eax, 18
    mov ebx, [pf_ry]
    add ebx, 2
    mov edi, [thm_panel_fg]
    push ecx
    mov ecx, 22
    call gfx_draw_string_trunc
    pop ecx
    pop esi

    ; State badge
    mov eax, [cli_x]
    add eax, 218
    mov ebx, [pf_ry]
    add ebx, 2
    mov al, [esi + WF_STATE]
    cmp al, 0
    je .ps_cls
    cmp al, 2
    je .ps_min
    cmp edx, ebp
    je .ps_act
    mov esi, str_pf_st_opn
    mov edi, 0x0000F0FF
    jmp .ps_drw
.ps_act:
    mov esi, str_pf_st_act
    mov edi, 0x0040F090
    jmp .ps_drw
.ps_min:
    mov esi, str_pf_st_min
    mov edi, 0x00FFB800
    jmp .ps_drw
.ps_cls:
    mov esi, str_pf_st_cls
    mov edi, 0x00607888
.ps_drw:
    mov eax, [cli_x]
    add eax, 218
    call gfx_draw_string

    ; Est. RAM KB
    mov eax, [perf_app_ram_kb + edx*4]
    mov edi, num_buf
    call fmt_dec
    mov eax, [cli_x]
    add eax, 310
    mov ebx, [pf_ry]
    add ebx, 2
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 42
    mov esi, str_pf_kb
    call gfx_draw_string

    ; Window size WxH
    imul esi, edx, WIN_STRUCT_SZ
    add esi, win_table
    push esi
    mov eax, [esi + WF_W]
    mov edi, num_buf
    call fmt_dec
    mov eax, [cli_x]
    add eax, 398
    mov ebx, [pf_ry]
    add ebx, 2
    mov esi, num_buf
    mov edi, 0x00A0C0D4
    call gfx_draw_string
    add eax, 28
    mov cl, 'x'
    call gfx_draw_char
    pop esi
    mov eax, [esi + WF_H]
    mov edi, num_buf
    call fmt_dec
    mov eax, [cli_x]
    add eax, 438
    mov ebx, [pf_ry]
    add ebx, 2
    mov esi, num_buf
    call gfx_draw_string

    pop ecx
    inc ecx
    jmp .pl

.p_btns:
    mov eax, 14
    mov ebx, 314
    mov ecx, 102
    mov esi, str_pf_b_sw
    call perf_draw_btn
    mov eax, 126
    mov ebx, 314
    mov ecx, 92
    mov esi, str_pf_b_min
    call perf_draw_btn
    mov eax, 228
    mov ebx, 314
    mov ecx, 92
    mov esi, str_pf_b_end
    call perf_draw_btn
    mov eax, 330
    mov ebx, 314
    mov ecx, 82
    mov esi, str_pf_b_ln
    call perf_draw_btn

    ; Summary footer
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 352
    mov esi, str_pf_open_lbl
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 112
    push eax
    mov eax, [perf_open_cnt]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x0040F090
    call gfx_draw_string

    popad
    ret

; --- Tab 2: System I/O ---
.draw_io:
    mov eax, [cli_x]
    add eax, 14
    mov ebx, [cli_y]
    add ebx, 40
    mov esi, str_pf_io_irq
    mov edi, [thm_accent]
    call gfx_draw_string_bold

    add ebx, 24
    mov esi, str_pf_i_pit
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    push eax
    add eax, 110
    push eax
    mov eax, [perf_pit_hz]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x0040F090
    call gfx_draw_string
    add eax, 48
    mov esi, str_pf_hz
    call gfx_draw_string
    add eax, 64
    mov esi, str_pf_i_kbd
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 90
    push eax
    mov eax, [perf_kbd_hz]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x0000F0FF
    call gfx_draw_string
    add eax, 40
    mov esi, str_pf_hz
    call gfx_draw_string
    pop eax

    add ebx, 22
    push eax
    mov esi, str_pf_i_ps2
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 110
    push eax
    mov eax, [perf_ps2_hz]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x0000F0FF
    call gfx_draw_string
    add eax, 48
    mov esi, str_pf_hz
    call gfx_draw_string
    add eax, 64
    mov esi, str_pf_i_wac
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 90
    push eax
    mov eax, [perf_wac_hz]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x00FF2090
    call gfx_draw_string
    add eax, 40
    mov esi, str_pf_hz
    call gfx_draw_string
    pop eax

    ; Network section
    add ebx, 32
    mov esi, str_pf_io_net
    mov edi, [thm_accent]
    call gfx_draw_string_bold
    add ebx, 24
    push eax
    mov esi, str_pf_n_ip
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 90
    push eax
    mov eax, [net_my_ip]
    mov edi, num_buf
    call net_fmt_ip
    pop eax
    mov esi, num_buf
    mov edi, 0x0040F090
    call gfx_draw_string
    add eax, 150
    mov esi, str_pf_n_link
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 60
    mov esi, str_pf_lk_off
    mov edi, 0x00FF5050
    cmp byte [wifi_connected], 1
    jne .n_e1k
    mov esi, str_pf_lk_wf
    mov edi, 0x0040F090
    jmp .n_drw
.n_e1k:
    cmp byte [nic_present], 1
    jne .n_drw
    mov esi, str_pf_lk_e1k
    mov edi, 0x0040F090
.n_drw:
    call gfx_draw_string
    pop eax

    add ebx, 22
    push eax
    mov esi, str_pf_n_gw
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 90
    push eax
    mov eax, [net_gw_ip]
    mov edi, num_buf
    call net_fmt_ip
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    pop eax

    ; Storage & Uptime
    add ebx, 32
    mov esi, str_pf_io_fs
    mov edi, [thm_accent]
    call gfx_draw_string_bold
    add ebx, 24
    push eax
    mov esi, str_pf_f_cnt
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 130
    push eax
    mov eax, [fs_file_count]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x0040F090
    call gfx_draw_string
    add eax, 70
    mov esi, str_pf_f_up
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 70
    push eax
    mov eax, [uptime_secs]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_accent]
    call gfx_draw_string
    add eax, 44
    mov esi, str_pf_sec
    call gfx_draw_string
    pop eax

    add ebx, 24
    mov esi, str_pf_kern
    mov edi, 0x00A0C0D4
    call gfx_draw_string

    add ebx, 26
    mov esi, str_pf_sc_hint
    mov edi, 0x00FFB800
    call gfx_draw_string

    popad
    ret

; ----------------------------------------------------------------------------
; Drawing Helpers
; ----------------------------------------------------------------------------
perf_draw_tab:
    pushad
    mov ebx, [cli_y]
    add ebx, 3
    mov edx, 23
    push esi
    movzx ebp, byte [perf_tab]
    cmp ebp, edi
    jne .ina
    mov esi, [thm_panel_bg]
    call gfx_fill_rect
    mov esi, [thm_accent]
    call gfx_rect_outline
    push edx
    mov edx, 2
    call gfx_fill_rect
    pop edx
    mov edi, [thm_accent]
    jmp .txt
.ina:
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    push edi
    xor edi, edi
    call gfx_bevel_rect
    pop edi
    mov edi, [thm_btn_fg]
.txt:
    pop esi
    add eax, 10
    add ebx, 4
    call gfx_draw_string
    popad
    ret

perf_draw_btn:
    pushad
    add eax, [cli_x]
    add ebx, [cli_y]
    mov edx, 24
    push esi
    mov esi, [thm_btn_bg]
    call gfx_fill_rect
    xor edi, edi
    call gfx_bevel_rect
    pop esi
    add eax, 10
    add ebx, 4
    mov edi, [thm_btn_fg]
    call gfx_draw_string
    popad
    ret

; EAX=x, EBX=y, ECX=w, EDX=h, ESI=pct(0..100), EDI=fill_color
perf_draw_bar:
    pushad
    push edi
    push esi
    mov esi, 0x00102030
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    call gfx_rect_outline
    pop esi
    pop edi
    cmp esi, 100
    jbe .ok
    mov esi, 100
.ok:
    sub ecx, 2
    imul ecx, esi
    push eax
    push edx
    mov eax, ecx
    xor edx, edx
    mov ecx, 100
    div ecx
    mov ecx, eax
    pop edx
    pop eax
    test ecx, ecx
    jz .done
    inc eax
    inc ebx
    sub edx, 2
    mov esi, edi
    call gfx_fill_rect
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; PerfMon State & Tables
; ----------------------------------------------------------------------------
perf_tab:           db 0
perf_sel_proc:      dd 0
perf_scroll:        dd 0
perf_cpu_pct:       dd 0
perf_cpu_mhz:       dd 0
perf_ram_total_kb:  dd 65536
perf_ram_used_kb:   dd 11520
perf_ram_pct:       dd 0
perf_open_cnt:      dd 0

perf_prev_tsc_lo:   dd 0
perf_prev_tsc_hi:   dd 0
perf_idle_t0_lo:    dd 0
perf_idle_t0_hi:    dd 0
perf_idle_acc_lo:   dd 0
perf_idle_acc_hi:   dd 0

perf_prev_pit:      dd 0
perf_prev_kbd:      dd 0
perf_prev_ps2:      dd 0
perf_prev_wac:      dd 0
perf_pit_hz:        dd 0
perf_kbd_hz:        dd 0
perf_ps2_hz:        dd 0
perf_wac_hz:        dd 0
perf_tot_hz:        dd 0

pf_gx:              dd 0
pf_gy:              dd 0
pf_gw:              dd 0
pf_gh:              dd 0
pf_bh:              dd 0
pf_ry:              dd 0

; Estimated dedicated arena RAM (KB) per window ID (0..10)
perf_app_ram_kb:
    dd 64       ; 0: App Hub
    dd 544      ; 1: Cyber Calendar (events + HTTP arenas)
    dd 128      ; 2: System Diagnostics
    dd 192      ; 3: Notepad (text + clip + undo)
    dd 704      ; 4: Paintbrush (canvas + undo + BMP)
    dd 96       ; 5: Terminal + SSH scrollback
    dd 1156     ; 6: Cyber Browser (HTML + arena)
    dd 96       ; 7: File Manager
    dd 128      ; 8: Gemini AI Neural Link
    dd 512      ; 9: Greenhouse Telemetry
    dd 64       ; 10: Performance Monitor
    dd 3584     ; 11: Media Player 95 (DMA + file/PCM/MP3 arenas)

str_pf_t0:       db "CPU & RAM", 0
str_pf_t1:       db "Programs", 0
str_pf_t2:       db "System I/O", 0
str_pf_cpu_lbl:  db "CPU:", 0
str_pf_ram_lbl:  db "RAM:", 0
str_pf_pct:      db "%", 0
str_pf_mhz:      db "MHz", 0
str_pf_slash:    db "/", 0
str_pf_mb:       db "MB", 0
str_pf_kb:       db "KB", 0
str_pf_graph_hdr: db "CPU UTILIZATION HISTORY (60s LIVE RDTSC)", 0
str_pf_mem_hdr:  db "PHYSICAL MEMORY ALLOCATION MAP", 0
str_pf_m1:       db "Kernel + BSS (0x10000):     304 KB max", 0
str_pf_m2:       db "32-bit Video Backbuffer:   4096 KB", 0
str_pf_m3:       db "Net/WiFi/TLS1.3/SSH/FS:    2560 KB", 0
str_pf_m4:       db "Image Cache (8 slots):     2048 KB", 0
str_pf_m5:       db "Free Usable RAM:", 0

str_pf_phdr:     db "APPLICATION              STATE      RAM      GEOMETRY", 0
str_pf_st_act:   db "ACTIVE", 0
str_pf_st_opn:   db "OPEN  ", 0
str_pf_st_min:   db "MIN   ", 0
str_pf_st_cls:   db "CLOSED", 0
str_pf_b_sw:     db "Switch To", 0
str_pf_b_min:    db "Minimize", 0
str_pf_b_end:    db "End Task", 0
str_pf_b_ln:     db "Launch", 0
str_pf_open_lbl: db "Running Apps:", 0

str_pf_io_irq:   db "LIVE HARDWARE IRQ RATES (1 Hz)", 0
str_pf_i_pit:    db "PIT Timer:", 0
str_pf_i_kbd:    db "Keyboard:", 0
str_pf_i_ps2:    db "PS2 Mouse:", 0
str_pf_i_wac:    db "Wacom Pen:", 0
str_pf_hz:       db "Hz", 0
str_pf_io_net:   db "NETWORK INTERFACE & LINK", 0
str_pf_n_ip:     db "IP Addr:", 0
str_pf_n_gw:     db "Gateway:", 0
str_pf_n_link:   db "Link:", 0
str_pf_lk_wf:    db "WiFi 2915ABG", 0
str_pf_lk_e1k:   db "Intel e1000", 0
str_pf_lk_off:   db "Offline", 0
str_pf_io_fs:    db "STORAGE & UPTIME", 0
str_pf_f_cnt:    db "HackFS Files:", 0
str_pf_f_up:     db "Uptime:", 0
str_pf_sec:      db "s", 0
str_pf_kern:     db "PerfMon & Buttons arenas mapped at 0x01300000+", 0
str_pf_sc_hint:  db "Shortcut: Ctrl+Shift+Esc opens Perf Monitor", 0
