; ============================================================================
; HackOS Kernel Entry Point (v0.4 "2915ABG WPA2 + DHCP + DNS + LIVE WEB")
; ============================================================================

[bits 32]
[org 0x10000]

%include "src/kernel/bootinfo.inc"

kernel_entry:
    cli
    cld
    mov esp, KERNEL_STACK

    ; Snapshot pristine kernel (304 KB) before any globals are mutated (for HDD installer)
    mov esi, KERNEL_LOAD
    mov edi, KERNEL_CLEAN_COPY
    mov ecx, 77824
    rep movsd

    ; Initialize hardware & OS subsystems
    call gfx_init
    call sound_init
    call rtc_read
    call pci_scan
    call wifi_init
    call wpa2_selftest
    call tls_selftest
    call ssh_init
    call ssh_selftest
    call e1000_init
    call net_init
    call idt_init
    call ps2_init
    call wacom_init
    call detect_cpu
    call img_selftest
    call term_init
    call web_init
    call files_init
    call note_init
    call paint_init
    call gui_init
    call gcal_init
    call gcal_selftest
    call fs_init
    call fs_load_all_state
    call ssh_load_hosts
    call gem_init
    call gh_init

    ; Initial render before enabling interrupts
    call gui_render_scene
    call gfx_present_full
    mov byte [gui_full_dirty], 0
    mov byte [gui_cursor_dirty], 0

    sti

    ; Auto-DHCP if wired e1000 present (QEMU), else probe Intel 2915ABG Wi-Fi
    cmp byte [nic_present], 1
    jne .try_wifi
    call net_dhcp_acquire
    cmp byte [dhcp_ok], 1
    jne .play_snd
    cmp byte [gcal_mode], 0
    je .play_snd
    call gcal_sync_current_view
    jmp .play_snd
.try_wifi:
    call iwi_probe_init
    cmp byte [wifi_connected], 1
    jne .play_snd
    call net_dhcp_acquire
    cmp byte [dhcp_ok], 1
    jne .wifi_no_gcal
    cmp byte [gcal_mode], 0
    je .wifi_no_gcal
    call gcal_sync_current_view
.wifi_no_gcal:
    mov byte [gui_full_dirty], 1
    jmp main_loop

.play_snd:
    mov esi, melody_boot
    call sound_play_melody

main_loop:
    call wacom_poll
    cmp byte [ssh_tcp_open], 1
    jne .net_idle
    call ssh_poll
    jmp .after_net
.net_idle:
    call net_poll_idle
.after_net:

    cmp byte [alt_tab_pending], 1
    jne .chk_start_key
    mov byte [alt_tab_pending], 0
    call gui_alt_tab

.chk_start_key:
    cmp byte [start_menu_pending], 1
    jne .chk_alt_f4_key
    mov byte [start_menu_pending], 0
    call gui_toggle_start_menu

.chk_alt_f4_key:
    cmp byte [alt_f4_pending], 1
    jne .chk_run_key
    mov byte [alt_f4_pending], 0
    call gui_close_active_win

.chk_run_key:
    cmp byte [run_dlg_pending], 1
    jne .kbd_drain
    mov byte [run_dlg_pending], 0
    call gui_open_run_dialog

.kbd_drain:
    call kbd_pop_char
    jnc .rtc_step
    call gui_handle_key
    jmp .kbd_drain

.rtc_step:
    cmp byte [rtc_dirty], 1
    jne .mouse_step
    mov byte [rtc_dirty], 0
    call rtc_read
    call gui_refresh_datetime_strings
    call cal_check_reminders
    call gh_tick_1hz
    mov byte [gui_full_dirty], 1

.mouse_step:
    call gui_handle_mouse

    cmp byte [gui_full_dirty], 0
    je .chk_cursor
    mov byte [gui_full_dirty], 0
    mov byte [gui_cursor_dirty], 0
    call gui_render_scene
    call gfx_present_full
    jmp .idle

.chk_cursor:
    cmp byte [gui_cursor_dirty], 0
    je .idle
    mov byte [gui_cursor_dirty], 0
    call gfx_cursor_update

.idle:
    hlt
    jmp main_loop

; Include kernel modules
%include "src/kernel/wifi_pmk.inc"
%include "src/kernel/wpa2.asm"
%include "src/kernel/tls.asm"
%include "src/kernel/rtc.asm"
%include "src/kernel/sound.asm"
%include "src/kernel/pci.asm"
%include "src/kernel/wifi.asm"
%include "src/kernel/iwi2915.asm"
%include "src/kernel/e1000.asm"
%include "src/kernel/net.asm"
%include "src/kernel/ssh.asm"
%include "src/kernel/wacom.asm"
%include "src/kernel/idt.asm"
%include "src/kernel/ps2.asm"
%include "src/kernel/gfx.asm"
%include "src/kernel/gcal_seed.inc"
%include "src/kernel/gcal.asm"
%include "src/kernel/app_cal.asm"
%include "src/kernel/app_diag.asm"
%include "src/kernel/app_term.asm"
%include "src/kernel/img.asm"
%include "src/kernel/app_web.asm"
%include "src/kernel/ata.asm"
%include "src/kernel/fs.asm"
%include "src/kernel/app_files.asm"
%include "src/kernel/app_note.asm"
%include "src/kernel/app_gemini.asm"
%include "src/kernel/app_greenhouse.asm"
%include "src/kernel/hdd_install.asm"
%include "src/kernel/app_paint.asm"
%include "src/kernel/gui.asm"
%include "src/kernel/gui_icons.asm"
%include "src/kernel/gui_shell.asm"
