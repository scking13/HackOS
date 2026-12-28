; ============================================================================
; HackOS v0.20 - Thin Kernel Trampoline for Evicted Ring-3 System Apps
; ============================================================================
; Replaces statically linked app_doom.asm (99.6 KB) and app_paint.asm (69.3 KB)
; inside kernel.bin by launching /APPS/hackdoom.hpk & /APPS/paint95.hpk in
; isolated Ring-3 Page Directories via pkg_launch_sysapp!
; ============================================================================

doom_init:
doom_poll:
doom_on_close_hook:
doom_handle_key:
doom_handle_click:
doom_handle_wheel:
paint_init:
paint_handle_key:
paint_handle_click:
paint_handle_drag:
paint_handle_mouseup:
paint_handle_rclick:
    ret

draw_client_doom:
    mov esi, str_sysapp_doom
    call pkg_launch_sysapp
    mov edx, WIN_DOOM
    call gui_close_window
    popad
    ret

draw_client_paint:
    mov esi, str_sysapp_paint
    call pkg_launch_sysapp
    mov edx, WIN_PAINT
    call gui_close_window
    popad
    ret

paint_load_named:
    push esi
    mov esi, str_sysapp_paint
    call pkg_launch_sysapp
    pop esi
    ret

paint_load_bmp_mem:
    push esi
    mov esi, str_sysapp_paint
    call pkg_launch_sysapp
    pop esi
    ret

paint_active:    db 0
paint_btn_mode:  db 0
str_sysapp_doom: db "/APPS/hackdoom.hpk", 0
str_sysapp_paint:db "/APPS/paint95.hpk", 0
