; ============================================================================
; HackOS Kernel - Free-List System Heap & HackABI v1 (cdecl) Jump Table
; ============================================================================
; Provides Tier 2-ready dynamic memory allocation (alloc/free/realloc) at
; SYS_HEAP_BASE (0x06000000+) and a versioned cdecl ABI table ("HABI", v1, 40
; entries) passed to every loaded HXA1 and ELF32 package.
; ============================================================================

HEAP_MAGIC_USED equ 0x4B4C4248          ; "HBLK"
HEAP_MAGIC_FREE equ 0x45524648          ; "HFRE"
HEAP_HDR_SZ     equ 16

; ----------------------------------------------------------------------------
; heap_init: initializes doubly-linked first-fit free list at SYS_HEAP_BASE
; ----------------------------------------------------------------------------
heap_init:
    pushad
    mov dword [heap_ready], 0
    mov dword [heap_head], 0
    mov dword [heap_end], 0

    mov eax, [BOOTINFO_ADDR + BI_MEM_KB]
    cmp eax, 1024
    jae .mem_ok
    mov eax, 65536                      ; safe 64 MB fallback
.mem_ok:
    ; Convert KB to bytes, cap at 512 MB (0x20000000)
    cmp eax, 0x00080000
    jbe .cap_ok
    mov eax, 0x00080000
.cap_ok:
    shl eax, 10                         ; end = mem_kb * 1024

    ; Clamp below LFB if mapped above SYS_HEAP_BASE
    mov ebx, [BOOTINFO_ADDR + BI_FB_ADDR]
    cmp ebx, SYS_HEAP_BASE
    jbe .fb_ok
    cmp ebx, eax
    jae .fb_ok
    mov eax, ebx
.fb_ok:
    ; Reserve PMM pool above 16 MB kernel heap (or 25% of remaining RAM if <128 MB)
    cmp eax, 0x08000000                 ; >= 128 MB?
    jb .small_ram
    mov eax, PMM_POOL_BASE              ; kernel heap = 0x06000000..0x06FFFFFF (16 MB)
    jmp .cap_done
.small_ram:
    sub eax, SYS_HEAP_BASE
    shr eax, 2
    add eax, SYS_HEAP_BASE
.cap_done:
    ; Align end down to 16 bytes
    and eax, ~15
    mov ebx, SYS_HEAP_BASE + 0x10000    ; need at least 64 KB
    cmp eax, ebx
    jbe .done

    mov [heap_end], eax
    mov dword [heap_head], SYS_HEAP_BASE
    sub eax, SYS_HEAP_BASE + HEAP_HDR_SZ
    mov edi, SYS_HEAP_BASE
    mov dword [edi + 0], HEAP_MAGIC_FREE
    mov [edi + 4], eax                  ; payload size
    mov dword [edi + 8], 0              ; next
    mov dword [edi + 12], 0             ; prev
    mov dword [heap_ready], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; sys_alloc(u32 size) -> void* (cdecl)
; ----------------------------------------------------------------------------
sys_alloc:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    cmp dword [heap_ready], 1
    jne .fail
    mov eax, [ebp + 8]                  ; requested size
    test eax, eax
    jnz .nz
    mov eax, 16
.nz:
    add eax, 15
    and eax, ~15                        ; align up to 16 B
    mov ebx, eax                        ; ebx = aligned size

    mov esi, [heap_head]
.scan:
    test esi, esi
    jz .fail
    cmp dword [esi + 0], HEAP_MAGIC_FREE
    jne .next
    mov ecx, [esi + 4]                  ; block payload size
    cmp ecx, ebx
    jb .next

    ; Found fit! Split if remainder >= HEAP_HDR_SZ + 16 (32 B)
    mov edx, ecx
    sub edx, ebx
    cmp edx, HEAP_HDR_SZ + 16
    jb .no_split

    lea edi, [esi + HEAP_HDR_SZ]
    add edi, ebx                        ; edi = new free block header
    sub edx, HEAP_HDR_SZ                ; new block payload size
    mov dword [edi + 0], HEAP_MAGIC_FREE
    mov [edi + 4], edx
    mov eax, [esi + 8]                  ; old next
    mov [edi + 8], eax
    mov [edi + 12], esi                 ; prev = cur
    test eax, eax
    jz .no_fix_n
    mov [eax + 12], edi                 ; old_next->prev = new
.no_fix_n:
    mov [esi + 8], edi                  ; cur->next = new
    mov [esi + 4], ebx                  ; cur->size = req

.no_split:
    mov dword [esi + 0], HEAP_MAGIC_USED
    lea eax, [esi + HEAP_HDR_SZ]
    jmp .done

.next:
    mov esi, [esi + 8]
    jmp .scan

.fail:
    xor eax, eax
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; ----------------------------------------------------------------------------
; sys_free(void* ptr) -> void (cdecl)
; ----------------------------------------------------------------------------
sys_free:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    cmp dword [heap_ready], 1
    jne .done
    mov eax, [ebp + 8]
    test eax, eax
    jz .done
    cmp eax, SYS_HEAP_BASE + HEAP_HDR_SZ
    jb .done
    cmp eax, [heap_end]
    jae .done

    lea esi, [eax - HEAP_HDR_SZ]
    cmp dword [esi + 0], HEAP_MAGIC_USED
    jne .done
    mov dword [esi + 0], HEAP_MAGIC_FREE

    ; Coalesce with next block if free
    mov edi, [esi + 8]
    test edi, edi
    jz .chk_prev
    cmp dword [edi + 0], HEAP_MAGIC_FREE
    jne .chk_prev
    mov eax, [edi + 4]
    add eax, HEAP_HDR_SZ
    add [esi + 4], eax
    mov eax, [edi + 8]
    mov [esi + 8], eax
    test eax, eax
    jz .chk_prev
    mov [eax + 12], esi

.chk_prev:
    mov edi, [esi + 12]
    test edi, edi
    jz .done
    cmp dword [edi + 0], HEAP_MAGIC_FREE
    jne .done
    mov eax, [esi + 4]
    add eax, HEAP_HDR_SZ
    add [edi + 4], eax
    mov eax, [esi + 8]
    mov [edi + 8], eax
    test eax, eax
    jz .done
    mov [eax + 12], edi

.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; ----------------------------------------------------------------------------
; sys_realloc(void* ptr, u32 new_size) -> void* (cdecl)
; ----------------------------------------------------------------------------
sys_realloc:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov eax, [ebp + 8]                  ; ptr
    mov ecx, [ebp + 12]                 ; new_size
    test eax, eax
    jnz .chk_zero
    push ecx
    call sys_alloc
    add esp, 4
    jmp .done

.chk_zero:
    test ecx, ecx
    jnz .do_re
    push eax
    call sys_free
    add esp, 4
    xor eax, eax
    jmp .done

.do_re:
    cmp eax, SYS_HEAP_BASE + HEAP_HDR_SZ
    jb .fail
    cmp eax, [heap_end]
    jae .fail
    lea esi, [eax - HEAP_HDR_SZ]
    cmp dword [esi + 0], HEAP_MAGIC_USED
    jne .fail
    mov ebx, [esi + 4]                  ; old payload size
    cmp ebx, ecx
    jae .done                           ; already fits!

    ; Allocate new block, copy old bytes, free old block
    push ebx
    push eax
    push ecx
    call sys_alloc
    add esp, 4
    pop esi                             ; old ptr
    pop ecx                             ; old size
    test eax, eax
    jz .done
    push eax
    mov edi, eax
    rep movsb
    push esi
    pop esi
    pop eax
    push eax
    push dword [ebp + 8]
    call sys_free
    add esp, 4
    pop eax
    jmp .done

.fail:
    xor eax, eax
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; ----------------------------------------------------------------------------
; sys_mem_stats(u32* out_used, u32* out_free) -> void (cdecl)
; ----------------------------------------------------------------------------
sys_mem_stats:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    xor eax, eax                        ; used
    xor ebx, ebx                        ; free
    cmp dword [heap_ready], 1
    jne .store
    mov esi, [heap_head]
.l:
    test esi, esi
    jz .store
    cmp dword [esi + 0], HEAP_MAGIC_USED
    jne .cf
    add eax, [esi + 4]
    jmp .nx
.cf:
    cmp dword [esi + 0], HEAP_MAGIC_FREE
    jne .store
    add ebx, [esi + 4]
.nx:
    mov esi, [esi + 8]
    jmp .l

.store:
    mov edi, [ebp + 8]
    test edi, edi
    jz .nf
    mov [edi], eax
.nf:
    mov edi, [ebp + 12]
    test edi, edi
    jz .done
    mov [edi], ebx
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; ============================================================================
; HackABI v1 Jump Table ("HABI", version=1, count=43)
; ============================================================================
align 4
hack_abi_table:
    db "HABI"                           ; +0x00 magic
    dw 3                                ; +0x04 version
    dw 64                               ; +0x06 count
    dd abi_ticks_ms                     ;  0
    dd abi_uptime_sec                   ;  1
    dd abi_rtc_get                      ;  2
    dd abi_sleep_ms                     ;  3
    dd abi_theme_color                  ;  4
    dd abi_screen_info                  ;  5
    dd abi_request_redraw               ;  6
    dd abi_sys_info                     ;  7
    dd sys_alloc                        ;  8
    dd sys_free                         ;  9
    dd sys_realloc                      ; 10
    dd sys_mem_stats                    ; 11
    dd abi_gfx_fill_rect                ; 12
    dd abi_gfx_rect_outline             ; 13
    dd abi_gfx_hline                    ; 14
    dd abi_gfx_vline                    ; 15
    dd abi_gfx_draw_line                ; 16
    dd abi_gfx_draw_string              ; 17
    dd abi_gfx_draw_string_trunc        ; 18
    dd abi_gfx_blit_argb                ; 19
    dd abi_gfx_blit_argb_scaled         ; 20
    dd abi_ui_draw_btn                  ; 21
    dd abi_ui_draw_panel                ; 22
    dd abi_ui_draw_status_bar           ; 23
    dd abi_win_get_client               ; 24
    dd abi_win_set_title                ; 25
    dd abi_win_close                    ; 26
    dd abi_term_print                   ; 27
    dd abi_term_flush                   ; 28
    dd abi_clip_get                     ; 29
    dd abi_clip_set                     ; 30
    dd abi_fs_read                      ; 31
    dd abi_fs_write                     ; 32
    dd abi_fs_delete                    ; 33
    dd abi_fs_stat                      ; 34
    dd abi_fs_list                      ; 35
    dd abi_http_get                     ; 36
    dd abi_sha256                       ; 37
    dd abi_sound_beep                   ; 38
    dd abi_audio_play_mem               ; 39
    dd abi_audio_set_sink               ; 40
    dd abi_audio_pull_pcm               ; 41
    dd abi_audio_ctl                    ; 42
    ; HackABI v2 entries (43..59)
    dd abi_fs_chdir                     ; 43
    dd abi_fs_mkdir                     ; 44
    dd abi_fs_getcwd                    ; 45
    dd abi_fs_rmdir                     ; 46
    dd abi_net_resolve                  ; 47
    dd abi_sock_connect                 ; 48
    dd abi_sock_send                    ; 49
    dd abi_sock_recv                    ; 50
    dd abi_sock_close                   ; 51
    dd abi_http_request                 ; 52
    dd abi_progress_begin               ; 53
    dd abi_progress_update              ; 54
    dd abi_progress_end                 ; 55
    dd abi_ui_draw_progress             ; 56
    dd abi_sched_yield                  ; 57
    dd abi_ui_set_cursor                ; 58
    dd abi_key_is_down                  ; 59
    ; HackABI v3 entries (60..63)
    dd abi_http_async_start             ; 60
    dd abi_http_async_poll              ; 61
    dd abi_http_async_cancel            ; 62
    dd abi_usb_ctl                      ; 63

; --- System ---
abi_ticks_ms:
    mov eax, [pit_ticks]
    imul eax, 10
    ret

abi_uptime_sec:
    mov eax, [uptime_secs]
    ret

; abi_rtc_get(HackRTC* out)
abi_rtc_get:
    mov edx, [esp + 4]
    test edx, edx
    jz .d
    mov ax, [rtc_year]
    mov [edx + 0], ax
    mov al, [rtc_month]
    mov [edx + 2], al
    mov al, [rtc_day]
    mov [edx + 3], al
    mov al, [rtc_hour]
    mov [edx + 4], al
    mov al, [rtc_min]
    mov [edx + 5], al
    mov al, [rtc_sec]
    mov [edx + 6], al
    mov byte [edx + 7], 0
.d:
    ret

; abi_sleep_ms(u32 ms)
abi_sleep_ms:
    push ebp
    mov ebp, esp
    push ebx
    mov eax, [ebp + 8]
    xor edx, edx
    mov ecx, 10
    div ecx
    test eax, eax
    jnz .go
    mov eax, 1
.go:
    mov ebx, [pit_ticks]
    add ebx, eax
.l:
    call ac97_poll
    call net_poll_idle
    mov eax, [pit_ticks]
    sub eax, ebx
    jns .done
    hlt
    jmp .l
.done:
    pop ebx
    pop ebp
    ret

; abi_theme_color(u32 idx) -> ARGB
abi_theme_color:
    mov eax, [esp + 4]
    cmp eax, 33
    jb .ok
    mov eax, 0x00FFFFFF
    ret
.ok:
    mov eax, [thm_desktop + eax*4]
    ret

; abi_screen_info(int* w, int* h, int* bpp)
abi_screen_info:
    mov ecx, [esp + 4]
    test ecx, ecx
    jz .s1
    mov eax, [screen_w]
    mov [ecx], eax
.s1:
    mov ecx, [esp + 8]
    test ecx, ecx
    jz .s2
    mov eax, [screen_h]
    mov [ecx], eax
.s2:
    mov ecx, [esp + 12]
    test ecx, ecx
    jz .d
    mov eax, [fb_bpp]
    mov [ecx], eax
.d:
    ret

abi_request_redraw:
    push eax
    push esi
    cmp byte [active_menu], MENU_NONE
    jne .rr_full
    cmp byte [active_modal], DLG_NONE
    jne .rr_full
    movzx eax, byte [z_order + WIN_COUNT - 1]
    imul esi, eax, WIN_STRUCT_SZ
    add esi, win_table
    cmp byte [esi + WF_STATE], 1
    jne .rr_full
    call gui_mark_win_dirty
    pop esi
    pop eax
    ret
.rr_full:
    mov byte [gui_full_dirty], 1
    pop esi
    pop eax
    ret

; abi_sys_info(u32 key)
abi_sys_info:
    mov eax, [esp + 4]
    cmp eax, 0
    jne .k1
    mov eax, [BOOTINFO_ADDR + BI_MEM_KB]
    ret
.k1:
    cmp eax, 1
    jne .k2
    mov eax, 2                          ; HackABI v2
    ret
.k2:
    cmp eax, 2
    jne .k3
    call net_has_link
    mov eax, 0
    jnc .ret
    mov eax, 1
.ret:
    ret
.k3:
    cmp eax, 3
    jne .k4
    movzx eax, byte [fs_mounted]
    ret
.k4:
    xor eax, eax
    ret

; --- Graphics & UI ---
abi_gfx_fill_rect:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    mov eax, [ebp + 8]
    mov ebx, [ebp + 12]
    mov ecx, [ebp + 16]
    mov edx, [ebp + 20]
    mov esi, [ebp + 24]
    call gfx_fill_rect
    pop esi
    pop ebx
    pop ebp
    ret

abi_gfx_rect_outline:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    mov eax, [ebp + 8]
    mov ebx, [ebp + 12]
    mov ecx, [ebp + 16]
    mov edx, [ebp + 20]
    mov esi, [ebp + 24]
    call gfx_rect_outline
    pop esi
    pop ebx
    pop ebp
    ret

abi_gfx_hline:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    mov eax, [ebp + 8]
    mov ebx, [ebp + 12]
    mov ecx, [ebp + 16]
    mov esi, [ebp + 20]
    call gfx_hline
    pop esi
    pop ebx
    pop ebp
    ret

abi_gfx_vline:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    mov eax, [ebp + 8]
    mov ebx, [ebp + 12]
    mov edx, [ebp + 16]
    mov esi, [ebp + 20]
    call gfx_vline
    pop esi
    pop ebx
    pop ebp
    ret

abi_gfx_draw_line:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    mov eax, [ebp + 8]
    mov ebx, [ebp + 12]
    mov ecx, [ebp + 16]
    mov edx, [ebp + 20]
    mov esi, [ebp + 24]
    call gfx_draw_line
    pop esi
    pop ebx
    pop ebp
    ret

abi_gfx_draw_string:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    mov eax, [ebp + 8]
    mov ebx, [ebp + 12]
    mov esi, [ebp + 16]
    mov edi, [ebp + 20]
    test esi, esi
    jz .d
    call gfx_draw_string
.d:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

abi_gfx_draw_string_trunc:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    mov eax, [ebp + 8]
    mov ebx, [ebp + 12]
    mov esi, [ebp + 16]
    mov edi, [ebp + 20]
    mov ecx, [ebp + 24]
    test esi, esi
    jz .d
    call gfx_draw_string_trunc
.d:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; abi_gfx_blit_argb(dx, dy, w, h, src_argb)
abi_gfx_blit_argb:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    mov eax, [ebp + 8]
    mov ebx, [ebp + 12]
    mov ecx, [ebp + 16]
    mov edx, [ebp + 20]
    mov esi, [ebp + 24]
    test esi, esi
    jz .d
    call gfx_blit_argb_clipped
.d:
    pop esi
    pop ebx
    pop ebp
    ret

; abi_gfx_blit_argb_scaled(src, sw, sh, dx, dy, dw, dh)
abi_gfx_blit_argb_scaled:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    mov esi, [ebp + 8]
    test esi, esi
    jz .d
    mov eax, [ebp + 12]
    mov [gfx_bs_sw], eax
    mov eax, [ebp + 16]
    mov [gfx_bs_sh], eax
    mov eax, [ebp + 20]
    mov ebx, [ebp + 24]
    mov ecx, [ebp + 28]
    mov edx, [ebp + 32]
    call gfx_blit_argb_scaled
.d:
    pop esi
    pop ebx
    pop ebp
    ret

; abi_ui_draw_btn(cx, cy, w, h, label, flags)
abi_ui_draw_btn:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    mov eax, [ebp + 8]
    mov ebx, [ebp + 12]
    mov ecx, [ebp + 16]
    mov edx, [ebp + 20]
    mov esi, [ebp + 24]
    mov edi, [ebp + 28]
    test esi, esi
    jz .d
    call ui_draw_btn
.d:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; abi_ui_draw_panel(cx, cy, w, h)
abi_ui_draw_panel:
    push ebp
    mov ebp, esp
    push ebx
    mov eax, [ebp + 8]
    mov ebx, [ebp + 12]
    mov ecx, [ebp + 16]
    mov edx, [ebp + 20]
    call ui_draw_panel
    pop ebx
    pop ebp
    ret

; abi_ui_draw_status_bar(left_text, right_text)
abi_ui_draw_status_bar:
    push ebp
    mov ebp, esp
    push esi
    push edi
    mov esi, [ebp + 8]
    mov edi, [ebp + 12]
    call ui_draw_status_bar
    pop edi
    pop esi
    pop ebp
    ret

; --- Window ---
; abi_win_get_client(slot_id, *cx, *cy, *cw, *ch)
abi_win_get_client:
    push ebp
    mov ebp, esp
    push esi
    push edi
    mov eax, [ebp + 8]
    cmp eax, APP_SLOT_CNT
    jae .fail
    add eax, WIN_PKG_0
    imul esi, eax, WIN_STRUCT_SZ
    add esi, win_table

    mov edi, [ebp + 12]
    test edi, edi
    jz .c1
    mov eax, [esi + WF_X]
    add eax, WIN_FRAME
    mov [edi], eax
.c1:
    mov edi, [ebp + 16]
    test edi, edi
    jz .c2
    mov eax, [esi + WF_Y]
    add eax, WIN_CLIENT_DY
    mov [edi], eax
.c2:
    mov edi, [ebp + 20]
    test edi, edi
    jz .c3
    mov eax, [esi + WF_W]
    sub eax, WIN_FRAME * 2
    mov [edi], eax
.c3:
    mov edi, [ebp + 24]
    test edi, edi
    jz .ok
    mov eax, [esi + WF_H]
    sub eax, WIN_CLIENT_DY + WIN_FRAME
    mov [edi], eax
.ok:
    xor eax, eax
    jmp .done
.fail:
    mov eax, -1
.done:
    pop edi
    pop esi
    pop ebp
    ret

; abi_win_set_title(slot_id, const char* title)
abi_win_set_title:
    push ebp
    mov ebp, esp
    push esi
    push edi
    mov eax, [ebp + 8]
    cmp eax, APP_SLOT_CNT
    jae .done
    mov esi, [ebp + 12]
    test esi, esi
    jz .done
    call pkg_get_slot_title_ptr         ; EDI = slot title buf
    mov ecx, 39
    call sys_copy_bounded
    mov byte [gui_full_dirty], 1
.done:
    pop edi
    pop esi
    pop ebp
    ret

; abi_win_close(slot_id)
abi_win_close:
    push ebp
    mov ebp, esp
    pushad
    mov eax, [ebp + 8]
    cmp eax, APP_SLOT_CNT
    jae .done
    lea edx, [eax + WIN_PKG_0]
    call gui_close_window
.done:
    popad
    pop ebp
    ret

; --- Terminal & Clipboard ---
; abi_term_print(const char* str, u32 color_idx)
abi_term_print:
    push ebp
    mov ebp, esp
    push esi
    mov esi, [ebp + 8]
    test esi, esi
    jz .d
    mov al, [ebp + 12]
    and al, 7
    call term_print
.d:
    pop esi
    pop ebp
    ret

abi_term_flush:
    call term_live_flush
    ret

; abi_clip_get(char* buf, u32 max_len) -> int len
abi_clip_get:
    push ebp
    mov ebp, esp
    push esi
    push edi
    mov edi, [ebp + 8]
    mov ecx, [ebp + 12]
    test edi, edi
    jz .zero
    test ecx, ecx
    jz .zero
    dec ecx
    mov eax, [note_clip_len]
    cmp eax, ecx
    jbe .ok
    mov eax, ecx
.ok:
    mov esi, NOTE_CLIP_ADDR
    push eax
    mov ecx, eax
    rep movsb
    mov byte [edi], 0
    pop eax
    jmp .done
.zero:
    xor eax, eax
.done:
    pop edi
    pop esi
    pop ebp
    ret

; abi_clip_set(const char* str)
abi_clip_set:
    push ebp
    mov ebp, esp
    push esi
    mov esi, [ebp + 8]
    test esi, esi
    jz .d
    call sys_clip_copy_z
.d:
    pop esi
    pop ebp
    ret

; --- Filesystem ---
; abi_fs_read(const char* name, void* buf, u32 max_len) -> int bytes or -1
abi_fs_read:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov esi, [ebp + 8]
    mov edi, [ebp + 12]
    mov ecx, [ebp + 16]
    test esi, esi
    jz .err
    test edi, edi
    jz .err
    cmp byte [fs_mounted], 1
    jne .err

    cmp ecx, 65536
    ja .large
    call fs_read_file
    jnc .err
    jmp .done

.large:
    ; 512B-aligned buffers read straight from ATA up to MEDIA_FILE_MAX (16 MB)
    test ecx, 511
    jnz .stage
    call fs_read_large
    jnc .err
    jmp .done
.stage:
    ; Stage into PKG_DL_BODY (capped at PKG_DL_BODY_MAX) to avoid 512B sector overrun
    push ecx
    push edi
    mov edi, PKG_DL_BODY
    mov ecx, PKG_DL_BODY_MAX
    call fs_read_large
    pop edi
    pop ecx
    jnc .err
    cmp eax, ecx
    jbe .cp
    mov eax, ecx
.cp:
    push eax
    mov esi, PKG_DL_BODY
    mov ecx, eax
    rep movsb
    pop eax
    jmp .done

.err:
    mov eax, -1
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; abi_fs_write(const char* name, const void* buf, u32 len) -> int 0 or -1
abi_fs_write:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    mov esi, [ebp + 8]
    mov edx, [ebp + 12]
    mov ecx, [ebp + 16]
    test esi, esi
    jz .err
    test edx, edx
    jz .err
    mov bl, 1
    call fs_write_file
    jnc .err
    xor eax, eax
    jmp .done
.err:
    mov eax, -1
.done:
    pop esi
    pop ebx
    pop ebp
    ret

; abi_fs_delete(const char* name) -> int 0 or -1
abi_fs_delete:
    push ebp
    mov ebp, esp
    push esi
    mov esi, [ebp + 8]
    test esi, esi
    jz .err
    call fs_delete_file
    jnc .err
    xor eax, eax
    jmp .done
.err:
    mov eax, -1
.done:
    pop esi
    pop ebp
    ret

; abi_fs_stat(const char* name, HackFSStat* out) -> int 0 or -1
abi_fs_stat:
    push ebp
    mov ebp, esp
    push esi
    push edi
    mov esi, [ebp + 8]
    mov edx, [ebp + 12]
    test esi, esi
    jz .err
    call fs_find_file
    jnc .err
    test edx, edx
    jz .ok
    mov eax, [edi + FSE_SIZE]
    mov [edx + 0], eax
    movzx eax, byte [edi + FSE_FLAGS]
    mov [edx + 4], eax
    mov eax, [edi + FSE_DATE]
    mov [edx + 8], eax
.ok:
    xor eax, eax
    jmp .done
.err:
    mov eax, -1
.done:
    pop edi
    pop esi
    pop ebp
    ret

; abi_fs_list(u32 index, HackFSEntry* out) -> int 0 or -1
abi_fs_list:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    cmp byte [fs_mounted], 1
    jne .err
    mov ebx, [ebp + 8]                  ; target active ordinal
    mov edx, [ebp + 12]                 ; out struct
    test edx, edx
    jz .err

    mov esi, FS_DIR_BUF
    xor ecx, ecx                        ; slot index
    xor eax, eax                        ; active count
.l:
    cmp ecx, FS_MAX_FILES
    jae .err
    cmp byte [esi + FSE_FLAGS], 0
    je .nx
    cmp eax, ebx
    je .found
    inc eax
.nx:
    add esi, FS_ENTRY_SZ
    inc ecx
    jmp .l

.found:
    mov edi, edx
    mov ecx, 31
    call sys_copy_bounded
    mov eax, [esi + FSE_SIZE]
    mov [edx + 32], eax
    movzx eax, byte [esi + FSE_FLAGS]
    mov [edx + 36], eax
    mov eax, [esi + FSE_DATE]
    mov [edx + 40], eax
    xor eax, eax
    jmp .done

.err:
    mov eax, -1
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; --- Network & Crypto & Audio ---
; abi_http_get(const char* url, void* buf, u32 max_len, int* out_status) -> int bytes or -1
abi_http_get:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov esi, [ebp + 8]
    test esi, esi
    jz .err
    cmp byte [async_net_busy], 1
    jne .hg_go
    cmp byte [r3_in_user], 0
    jne .err
.hg_wait:
    cmp byte [async_net_busy], 1
    jne .hg_go
    call sched_yield
    hlt
    jmp .hg_wait
.hg_go:
    call pkg_http_fetch                 ; CF=1, EAX=body_len in [pkg_dl_body_ptr], [http_status_code]
    jnc .err

    mov ebx, [ebp + 20]                 ; out_status
    test ebx, ebx
    jz .no_st
    mov ecx, [http_status_code]
    mov [ebx], ecx
.no_st:
    mov edi, [ebp + 12]                 ; buf
    mov ecx, [ebp + 16]                 ; max_len
    test edi, edi
    jz .done_free
    cmp eax, ecx
    jbe .cp
    mov eax, ecx
.cp:
    push eax
    mov esi, [pkg_dl_body_ptr]
    mov ecx, eax
    rep movsb
    pop eax
.done_free:
    call pkg_dl_free_bufs
    jmp .done

.err:
    mov eax, -1
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; abi_sha256(const void* data, u32 len, u8 out32[32])
abi_sha256:
    push ebp
    mov ebp, esp
    push esi
    push edi
    mov esi, [ebp + 8]
    mov ecx, [ebp + 12]
    mov edi, [ebp + 16]
    test edi, edi
    jz .d
    call sha256_hash
.d:
    pop edi
    pop esi
    pop ebp
    ret

; abi_sound_beep(u32 freq_hz, u32 dur_ms)
abi_sound_beep:
    push ebp
    mov ebp, esp
    push esi
    mov eax, [ebp + 8]
    mov ecx, [ebp + 12]
    cmp eax, 20
    jb .d
    mov [abi_beep_mel + 0], ax
    mov eax, ecx
    xor edx, edx
    mov ecx, 10
    div ecx
    test eax, eax
    jnz .t_ok
    mov eax, 1
.t_ok:
    mov [abi_beep_mel + 2], ax
    mov dword [abi_beep_mel + 4], 0
    mov esi, abi_beep_mel
    call sound_play_melody
.d:
    pop esi
    pop ebp
    ret

; abi_audio_play_mem(const void* buf, u32 len) -> int 0 or -1
abi_audio_play_mem:
    push ebp
    mov ebp, esp
    push esi
    mov esi, [ebp + 8]
    mov ecx, [ebp + 12]
    test esi, esi
    jz .err
    test ecx, ecx
    jz .err
    xor edx, edx
    call media_open_and_play_mem
    jnc .err
    xor eax, eax
    jmp .done
.err:
    mov eax, -1
.done:
    pop esi
    pop ebp
    ret

; abi_audio_set_sink(u32 rate_hz, HackAudioPollFn poll_fn, void* ctx) -> int
abi_audio_set_sink:
    push ebp
    mov ebp, esp
    push ebx
    mov eax, [ebp + 8]
    mov ebx, [ebp + 12]
    mov ecx, [ebp + 16]
    call ac97_set_ext_sink
    xor eax, eax
    pop ebx
    pop ebp
    ret

; abi_audio_pull_pcm(int16_t* dst_stereo, u32 frames) -> int frames_written
abi_audio_pull_pcm:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov edi, [ebp + 8]                  ; dst_stereo
    mov ecx, [ebp + 12]                 ; frames
    test edi, edi
    jz .zero
    test ecx, ecx
    jz .zero
    cmp ecx, 2048
    ja .zero
    cmp byte [ac97_playing], 1
    jne .zero

    call media_fill_dma_buf
    jc .filled

    ; EOF handling matches ac97_poll .eof
    call ac97_stop_stream
    cmp byte [ac97_sys_sound], 1
    jne .eof_m
    mov byte [ac97_sys_sound], 0
    mov dword [audio_total_frames], 0
    mov dword [audio_play_frame], 0
    jmp .zero
.eof_m:
    call media_on_eof
.zero:
    xor eax, eax
    jmp .done

.filled:
    mov eax, ecx                        ; return frames_written
    cmp byte [ac97_muted], 1
    je .mute_it
    mov ebx, [ac97_vol]
    test ebx, ebx
    jz .mute_it
    cmp ebx, 31
    jae .done                           ; full volume: skip scaling
    inc ebx                             ; scale = (vol + 1) / 32
    lea ecx, [eax * 2]                  ; int16 samples (L+R)
.vol_l:
    movsx edx, word [edi]
    imul edx, ebx
    sar edx, 5
    mov [edi], dx
    add edi, 2
    dec ecx
    jnz .vol_l
    jmp .done
.mute_it:
    push eax
    xor eax, eax
    rep stosd
    pop eax
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; abi_audio_ctl(u32 cmd, u32 arg1, void* arg2) -> int
abi_audio_ctl:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi

    mov eax, [ebp + 8]                  ; cmd
    mov ebx, [ebp + 12]                 ; arg1
    mov edi, [ebp + 16]                 ; arg2

    cmp eax, 0                          ; AUDIO_CTL_STOP
    je .stop
    cmp eax, 1                          ; AUDIO_CTL_PAUSE
    je .pause
    cmp eax, 2                          ; AUDIO_CTL_GET_STATUS
    je .status
    cmp eax, 3                          ; AUDIO_CTL_SET_VOL
    je .set_vol
    cmp eax, 4                          ; AUDIO_CTL_STREAM_HKAV
    je .stream_hkav
    cmp eax, 5                          ; AUDIO_CTL_GET_BARN_HOST
    je .get_barn
    cmp eax, 6                          ; AUDIO_CTL_GET_META
    je .get_meta
    mov eax, -1
    jmp .done

.stop:
    call hkav_stop
    call ac97_stop_stream
    mov byte [media_state], MEDIA_STOPPED
    mov byte [gui_full_dirty], 1
    xor eax, eax
    jmp .done

.pause:
    cmp byte [hkav_active], 1
    jne .p_norm
    cmp ebx, 2
    je .p_hk_tog
    cmp bl, [hkav_paused]
    je .p_ret
.p_hk_tog:
    call hkav_toggle_pause
    jmp .p_ret
.p_norm:
    cmp ebx, 2
    jne .p_set
    cmp byte [media_state], MEDIA_PLAYING
    je .p_do_pause
    cmp byte [media_state], MEDIA_PAUSED
    je .p_do_resume
    jmp .p_ret
.p_set:
    cmp ebx, 1
    je .p_do_pause
.p_do_resume:
    cmp byte [media_state], MEDIA_PAUSED
    jne .p_ret
    mov byte [media_state], MEDIA_PLAYING
    call ac97_start_stream
    mov byte [gui_full_dirty], 1
    jmp .p_ret
.p_do_pause:
    cmp byte [media_state], MEDIA_PLAYING
    jne .p_ret
    mov byte [media_state], MEDIA_PAUSED
    call ac97_stop_stream
    mov byte [gui_full_dirty], 1
.p_ret:
    movzx eax, byte [media_state]
    jmp .done

.status:
    test ebx, ebx
    jnz .st1
    movzx eax, byte [media_state]
    jmp .done
.st1:
    cmp ebx, 1
    jne .st2
    cmp byte [hkav_active], 1
    jne .st1_norm
    mov eax, [hkav_cur_ms]
    jmp .done
.st1_norm:
    mov ecx, [audio_src_rate]
    test ecx, ecx
    jz .st_zero
    mov eax, [audio_play_frame]
    mov ebx, 1000
    mul ebx
    div ecx
    jmp .done
.st2:
    cmp ebx, 2
    jne .st3
    cmp byte [hkav_active], 1
    jne .st2_norm
    mov eax, [hkav_duration_sec]
    jmp .done
.st2_norm:
    mov ecx, [audio_src_rate]
    test ecx, ecx
    jz .st_zero
    mov eax, [audio_total_frames]
    xor edx, edx
    div ecx
    jmp .done
.st3:
    cmp ebx, 3
    jne .st_zero
    ; bit0=ac97_present, bit1=ac97_ext_sink, bit2=ac97_muted, bit3=hkav_active
    ; bits8..15=ac97_vol, bits16..31=ac97_hw_rate/100
    mov eax, [ac97_hw_rate]
    xor edx, edx
    mov ecx, 100
    div ecx
    shl eax, 16
    mov ecx, [ac97_vol]
    and ecx, 0xFF
    shl ecx, 8
    or eax, ecx
    cmp byte [ac97_present], 1
    jne .st3_1
    or eax, 1
.st3_1:
    cmp byte [ac97_ext_sink], 1
    jne .st3_2
    or eax, 2
.st3_2:
    cmp byte [ac97_muted], 1
    jne .st3_3
    or eax, 4
.st3_3:
    cmp byte [hkav_active], 1
    jne .done
    or eax, 8
    jmp .done
.st_zero:
    xor eax, eax
    jmp .done

.set_vol:
    cmp ebx, 0x100
    jne .sv_num
    mov al, [ac97_muted]
    xor al, 1
    call ac97_set_mute
    jmp .sv_ret
.sv_num:
    cmp ebx, 31
    jbe .sv_ok
    mov ebx, 31
.sv_ok:
    mov eax, ebx
    call ac97_set_volume
.sv_ret:
    mov byte [gui_full_dirty], 1
    mov eax, [ac97_vol]
    jmp .done

.stream_hkav:
    test edi, edi
    jz .err
    mov esi, [edi + 0]                  ; req->url
    test esi, esi
    jz .err
    mov edx, [edi + 4]                  ; req->title
    call hkav_open_url
    jnc .err
    xor eax, eax
    jmp .done

.get_barn:
    test edi, edi
    jz .st_zero
    cmp ebx, 8
    jb .st_zero
    mov esi, barn_host
    cmp byte [esi], 0
    jne .gb_cp
    mov esi, smb_host_clean
    cmp byte [esi], 0
    je .st_zero
.gb_cp:
    push edi
    lea ecx, [ebx - 7]
    call sys_copy_bounded
    ; Advance to NUL, append ':' + decimal barn_port
    pop edi
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], ':'
    inc edi
    movzx eax, word [barn_port]
    call fmt_dec
    mov esi, [ebp + 16]
    call str_len
    jmp .done

.get_meta:
    test edi, edi
    jz .st_zero
    test ebx, ebx
    jz .st_zero
    mov esi, hkav_meta_buf
    lea ecx, [ebx - 1]
    call sys_copy_bounded
    mov esi, edi
    call str_len
    jmp .done

.err:
    mov eax, -1
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; ============================================================================
; HackABI v2 Handlers (entries 43..59)
; ============================================================================
abi_fs_chdir:
    mov esi, [esp + 4]
    test esi, esi
    jz .err
    call fs_cd
    jnc .err
    xor eax, eax
    ret
.err:
    mov eax, -1
    ret

abi_fs_mkdir:
    mov esi, [esp + 4]
    test esi, esi
    jz .err
    call fs_mkdir
    jnc .err
    xor eax, eax
    ret
.err:
    mov eax, -1
    ret

abi_fs_getcwd:
    push ebx
    push esi
    push edi
    mov edi, [esp + 16]
    mov ecx, [esp + 20]
    test edi, edi
    jz .err
    cmp ecx, 2
    jb .err
    call fs_get_cwd                     ; ESI = CWD string
    dec ecx
    call sys_copy_bounded
    mov esi, edi
    call str_len
    pop edi
    pop esi
    pop ebx
    ret
.err:
    pop edi
    pop esi
    pop ebx
    mov eax, -1
    ret

abi_fs_rmdir:
    mov esi, [esp + 4]
    test esi, esi
    jz .err
    call fs_delete_file
    jnc .err
    xor eax, eax
    ret
.err:
    mov eax, -1
    ret

abi_net_resolve:
    push ebx
    push esi
    push edi
    mov esi, [esp + 16]
    mov edi, [esp + 20]
    test esi, esi
    jz .err
    test edi, edi
    jz .err
    call net_parse_ipv4
    jc .ok
    call net_dns_resolve
    jnc .err
.ok:
    mov [edi], eax
    pop edi
    pop esi
    pop ebx
    xor eax, eax
    ret
.err:
    pop edi
    pop esi
    pop ebx
    mov eax, -1
    ret

abi_sock_connect:
    push ebx
    mov eax, [esp + 8]                  ; ip_be
    mov ebx, [esp + 12]                 ; port
    call tcp_sock_connect
    jc .ok
    mov eax, -1
.ok:
    pop ebx
    ret

abi_sock_send:
    push ebx
    push esi
    mov eax, [esp + 12]                 ; fd
    mov esi, [esp + 16]                 ; buf
    mov ecx, [esp + 20]                 ; len
    call tcp_sock_send
    jc .ok
    mov eax, -1
.ok:
    pop esi
    pop ebx
    ret

abi_sock_recv:
    push ebx
    push edi
    mov eax, [esp + 12]                 ; fd
    mov edi, [esp + 16]                 ; buf
    mov ecx, [esp + 20]                 ; max_len
    mov edx, [esp + 24]                 ; timeout_ms
    call tcp_sock_recv
    pop edi
    pop ebx
    ret

abi_sock_close:
    mov eax, [esp + 4]
    call tcp_sock_close
    xor eax, eax
    ret

abi_http_request:
    push esi
    push edi
    mov esi, [esp + 12]                 ; HackHttpReq*
    mov edi, [esp + 16]                 ; HackHttpResp*
    test esi, esi
    jz .err
    test edi, edi
    jz .err
    cmp byte [r3_in_user], 0
    je .wait_an
    cmp byte [async_net_busy], 1
    je .err
    jmp .go_hr2
.wait_an:
    cmp byte [async_net_busy], 1
    jne .go_hr2
    call sched_yield
    hlt
    jmp .wait_an
.go_hr2:
    call net_http_request_v2
    pop edi
    pop esi
    ret
.err:
    pop edi
    pop esi
    mov eax, -1
    ret

abi_progress_begin:
    push esi
    push edi
    mov esi, [esp + 12]                 ; title
    mov edi, [esp + 16]                 ; detail
    mov eax, [esp + 20]                 ; total
    call ui_progress_begin
    pop edi
    pop esi
    ret

abi_progress_update:
    push ebx
    push esi
    mov eax, [esp + 12]                 ; cur
    mov ebx, [esp + 16]                 ; total
    mov esi, [esp + 20]                 ; detail
    call ui_progress_update
    pop esi
    pop ebx
    ret

abi_progress_end:
    call ui_progress_end
    ret

abi_ui_draw_progress:
    push ebx
    push esi
    push edi
    mov eax, [esp + 16]                 ; x
    mov ebx, [esp + 20]                 ; y
    mov ecx, [esp + 24]                 ; w
    mov edx, [esp + 28]                 ; h
    mov esi, [esp + 32]                 ; cur
    mov edi, [esp + 36]                 ; total
    push eax
    mov eax, [esp + 44]                 ; label
    mov [ui_prog_label_arg], eax
    pop eax
    call ui_draw_progress
    pop edi
    pop esi
    pop ebx
    ret

abi_sched_yield:
    call sched_yield
    ret

abi_ui_set_cursor:
    mov eax, [esp + 4]
    cmp eax, 3
    jbe .ok
    xor eax, eax
.ok:
    mov [ui_cursor_shape], al
    ret

abi_key_is_down:
    mov eax, [esp + 4]
    test eax, 0x100
    jnz .ext
    and eax, 0x7F
    movzx eax, byte [kbd_down + eax]
    ret
.ext:
    and eax, 0x7F
    movzx eax, byte [kbd_e0_down + eax]
    ret

; ============================================================================
; HackABI v3 Handlers (entries 60..63)
; ============================================================================
abi_http_async_start:
    push esi
    mov esi, [esp + 8]
    call async_http_start
    pop esi
    ret

abi_http_async_poll:
    push edi
    mov eax, [esp + 8]
    mov edi, [esp + 12]
    call async_http_poll
    pop edi
    ret

abi_http_async_cancel:
    mov eax, [esp + 4]
    call async_http_cancel
    ret

abi_usb_ctl:
    push ebx
    mov eax, [esp + 8]                  ; op
    mov ebx, [esp + 12]                 ; arg
    call usb_ctl_dispatch
    pop ebx
    ret

; --- Heap & ABI State ---
heap_ready:     dd 0
heap_head:      dd 0
heap_end:       dd 0
abi_beep_mel:   dw 0, 0, 0, 0
