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

    ; Snapshot pristine kernel (256 KB) before any globals are mutated (for HDD installer)
    mov esi, KERNEL_LOAD
    mov edi, KERNEL_CLEAN_COPY
    mov ecx, 65536
    rep movsd

    ; Initialize hardware & OS subsystems
    call gfx_init
    call sound_init
    call rtc_read
    call pci_scan
    call wifi_init
    call wpa2_selftest
    call tls_selftest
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
    call gui_init
    call fs_init
    call fs_load_all_state
    call gem_init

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
    jmp .play_snd
.try_wifi:
    call iwi_probe_init
    cmp byte [wifi_connected], 1
    jne .play_snd
    call net_dhcp_acquire
    mov byte [gui_full_dirty], 1
    jmp main_loop

.play_snd:
    mov esi, melody_boot
    call sound_play_melody

main_loop:
    call wacom_poll
    call net_poll_idle

    cmp byte [alt_tab_pending], 1
    jne .kbd_drain
    mov byte [alt_tab_pending], 0
    call gui_alt_tab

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
%include "src/kernel/wacom.asm"
%include "src/kernel/idt.asm"
%include "src/kernel/ps2.asm"
%include "src/kernel/gfx.asm"
%include "src/kernel/app_cal.asm"
%include "src/kernel/app_diag.asm"
%include "src/kernel/app_term.asm"
%include "src/kernel/img.asm"
%include "src/kernel/app_web.asm"
%include "src/kernel/ata.asm"
%include "src/kernel/fs.asm"
%include "src/kernel/app_files.asm"
%include "src/kernel/app_gemini.asm"
%include "src/kernel/hdd_install.asm"
%include "src/kernel/gui.asm"
