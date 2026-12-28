; ============================================================================
; HackOS Kernel Entry Point (v0.4 "2915ABG WPA2 + DHCP + DNS + LIVE WEB")
; ============================================================================

[bits 32]
[org 0x00100000]

%include "src/kernel/bootinfo.inc"

kernel_entry:
    cli
    cld
    mov esp, KERNEL_STACK

    ; Enable x87 FPU (clear CR0.EM/TS, set CR0.MP/NE) for MP3 table generation
    mov eax, cr0
    and eax, 0xFFFFFFF3
    or eax, 0x00000022
    mov cr0, eax
    fninit

    ; Zero trailing .bss section relocated to high RAM (KERNEL_BSS_HIGH)
    ; (Pristine on-disk HLZ4 kernel payload already snapshotted at KERNEL_CLEAN_COPY by stage2.asm!)
    xor eax, eax
    mov edi, bss_start
    mov ecx, (bss_end - bss_start + 3) / 4
    rep stosd

    ; Initialize hardware & OS subsystems (with live boot splash!)
    call gfx_init
    call boot_splash_init
    mov eax, 10
    mov esi, str_bs_hw
    call boot_splash_step
    call sound_init
    call rtc_read
    call pci_scan
    mov eax, 25
    mov esi, str_bs_net
    call boot_splash_step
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
    call perf_init
    mov eax, 40
    mov esi, str_bs_vm
    call boot_splash_step
    call heap_init
    call pmm_init
    call vmm_init
    call gdt_tss_init
    call ring3_init
    call vmm_selftest
    call btn_init
    mov eax, 55
    mov esi, str_bs_aud
    call boot_splash_step
    call ac97_init
    call mp3_init
    call audio_selftest
    call h264_init
    call h264_selftest
    call hkav_init
    call media_init
    call smb_init
    call smb_selftest
    call img_selftest
    call term_init
    call js_init
    call js_selftest
    call web_init
    call files_init
    call note_init
    call paint_init
    mov eax, 70
    mov esi, str_bs_fs
    call boot_splash_step
    call gui_init
    call gcal_init
    call gcal_selftest
    call fs_init
    call disk_mgr_init
    call fs_load_all_state
    call ota_init
    mov eax, 85
    mov esi, str_bs_pkg
    call boot_splash_step
    call pkg_init
    call sched_init
    call sched_selftest
    call async_net_init
    call ssh_load_hosts
    call gem_init
    call gh_init
    call doom_init
    mov eax, 95
    mov esi, str_bs_gui
    call boot_splash_step

    ; Initial render before enabling interrupts
    mov byte [boot_splash_done], 1
    call gui_render_scene
    call gfx_present_full
    mov byte [gui_full_dirty], 0
    mov byte [gui_cursor_dirty], 0

    sti

    ; Initialize USB host controllers & enumerate devices with PIT IRQs live
    call usb_init
    cmp byte [usb_dev_cnt], 0
    je .after_usb_init
    mov byte [gui_full_dirty], 1
.after_usb_init:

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
    cmp byte [iwi_present], 1
    jne .no_iwi_want
    mov byte [iwi_want_connect], 1
.no_iwi_want:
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

.play_snd:
    call sound_play_boot_ambient

main_loop:
    call wacom_poll
    call usb_poll
    call ac97_poll
    call h264_poll
    call hkav_poll
    call web_js_poll
    call doom_poll
    call pkg_poll_all
    cmp byte [ssh_tcp_open], 1
    jne .chk_hkav_net
    call ssh_poll
    jmp .after_net
.chk_hkav_net:
    cmp byte [hkav_active], 1
    je .after_net
    cmp byte [async_net_busy], 1
    je .after_net
    call net_poll_idle
.after_net:

    cmp byte [alt_tab_pending], 1
    jne .chk_start_key
    mov byte [alt_tab_pending], 0
    cmp byte [active_modal], DLG_NONE
    jne .chk_start_key
    call gui_alt_tab

.chk_start_key:
    cmp byte [start_menu_pending], 1
    jne .chk_alt_f4_key
    mov byte [start_menu_pending], 0
    cmp byte [active_modal], DLG_NONE
    jne .chk_alt_f4_key
    call gui_toggle_start_menu

.chk_alt_f4_key:
    cmp byte [alt_f4_pending], 1
    jne .chk_run_key
    mov byte [alt_f4_pending], 0
    call gui_close_active_win

.chk_run_key:
    cmp byte [run_dlg_pending], 1
    jne .chk_perf_key
    mov byte [run_dlg_pending], 0
    cmp byte [active_modal], DLG_NONE
    jne .chk_perf_key
    call gui_open_run_dialog

.chk_perf_key:
    cmp byte [perf_open_pending], 1
    jne .chk_btn_action
    mov byte [perf_open_pending], 0
    cmp byte [active_modal], DLG_NONE
    jne .chk_btn_action
    mov edi, WIN_PERFMON
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1

.chk_btn_action:
    call btn_poll_pending

.kbd_drain:
    call kbd_pop_char
    jnc .rtc_step
    call gui_handle_key
    jmp .kbd_drain

.rtc_step:
    cmp byte [blink_dirty], 1
    jne .rtc_chk
    mov byte [blink_dirty], 0
    movzx eax, byte [z_order + WIN_COUNT - 1]
    call gui_mark_win_dirty
.rtc_chk:
    cmp byte [rtc_dirty], 1
    jne .mouse_step
    mov byte [rtc_dirty], 0
    call rtc_read
    call gui_refresh_datetime_strings
    call cal_check_reminders
    call gh_tick_1hz
    call perf_tick_1hz
    call iwi_tick_1hz
    call gui_mark_taskbar_dirty
    mov eax, WIN_PERFMON
    call gui_mark_win_dirty
    mov eax, WIN_GREENHOUSE
    call gui_mark_win_dirty
    mov eax, WIN_DIAG
    call gui_mark_win_dirty

.mouse_step:
    call gui_handle_mouse

    cmp byte [gui_full_dirty], 0
    jne .do_full_render
    cmp byte [gui_dirty_flag], 0
    jne .do_dirty_render
    jmp .chk_cursor

.do_full_render:
    mov byte [gui_full_dirty], 0
    mov byte [gui_dirty_flag], 0
    mov byte [gui_cursor_dirty], 0
    call gui_render_scene
    call gfx_present_full
    jmp .idle

.do_dirty_render:
    mov byte [gui_cursor_dirty], 0
    call gui_render_scene
    mov byte [gui_dirty_flag], 0
    call gfx_present_dirty
    jmp .idle

.chk_cursor:
    cmp byte [gui_cursor_dirty], 0
    je .idle
    mov byte [gui_cursor_dirty], 0
    call gfx_cursor_update

.idle:
    cmp dword [async_net_active_cnt], 0
    je .do_hlt
    call sched_yield
    jmp main_loop
.do_hlt:
    call perf_enter_idle
    hlt
    call perf_exit_idle
    jmp main_loop

; Include kernel modules
%include "src/kernel/wifi_pmk.inc"
%include "src/kernel/wpa2.asm"
%include "src/kernel/tls.asm"
%include "src/kernel/rtc.asm"
%include "src/kernel/sound.asm"
%include "src/kernel/ac97.asm"
%include "src/kernel/mp3.asm"
%include "src/kernel/audio_dec.asm"
%include "src/kernel/mp4.asm"
%include "src/kernel/h264.asm"
%include "src/kernel/hkav.asm"
%include "src/kernel/app_media.asm"
%include "src/kernel/pci.asm"
%include "src/kernel/wifi.asm"
%include "src/kernel/iwi2915.asm"
%include "src/kernel/e1000.asm"
%include "src/kernel/net.asm"
%include "src/kernel/smb2.asm"
%include "src/kernel/ssh.asm"
%include "src/kernel/wacom.asm"
%include "src/kernel/idt.asm"
%include "src/kernel/ps2.asm"
%include "src/kernel/gfx.asm"
%include "src/kernel/gcal_seed.inc"
%include "src/kernel/gcal.asm"
%include "src/kernel/app_cal.asm"
%include "src/kernel/app_diag.asm"
%include "src/kernel/buttons.asm"
%include "src/kernel/app_perf.asm"
%include "src/kernel/app_term.asm"
%include "src/kernel/img.asm"
%include "src/kernel/app_web.asm"
%include "src/kernel/ata.asm"
%include "src/kernel/usb.asm"
%include "src/kernel/usb_msc.asm"
%include "src/kernel/usb_hid.asm"
%include "src/kernel/fs.asm"
%include "src/kernel/app_files.asm"
%include "src/kernel/app_note.asm"
%include "src/kernel/app_gemini.asm"
%include "src/kernel/app_greenhouse.asm"
%include "src/kernel/hdd_install.asm"
%include "src/kernel/disk_mgr.asm"
%include "src/kernel/sysapps_shim.asm"
%include "src/kernel/abi.asm"
%include "src/kernel/vmm.asm"
%include "src/kernel/ring3.asm"
%include "src/kernel/sched.asm"
%include "src/kernel/async_net.asm"
%include "src/kernel/pkg.asm"
%include "src/kernel/ota.asm"
%include "src/kernel/ui_kit.asm"
%include "src/kernel/ui_progress.asm"
%include "src/kernel/boot_splash.asm"
%include "src/kernel/gui.asm"
%include "src/kernel/gui_icons.asm"
%include "src/kernel/gui_shell.asm"
text_end:

; ============================================================================
; Trailing Zero-Initialized BSS (not stored in kernel.bin on disk!)
; Zeroed once at the top of kernel_entry before KERNEL_CLEAN_COPY snapshot.
; ============================================================================
[absolute KERNEL_BSS_HIGH]
bss_start:
idt_table:          resq 256

gem_hdr_buf:        resb 256
gem_json_req:       resb 1024
gem_reply_buf:      resb 4096

dns_cache:          resb (DNS_CACHE_MAX * DNS_CACHE_SZ)
dhcp_buf:           resb 320
dns_buf:            resb 256
http_req_buf:       resb 3072

img_slots:          resb (IMG_MAX_SLOTS * IMG_SLOT_SZ)
gif_pal:            resd 256
inf_all_lens:       resb 320
inf_ll_lens:        resb 288
inf_ll_codes:       resw 288

iwi_ap_list:        resb (IWI_AP_MAX * IWI_AP_SZ)
iwi_llc_buf:        resb 1600
iwi_ccmp_buf:       resb 1632

fs_gcal_buf:        resb 2048

gcal_url:           resb GCAL_URL_MAX
gcal_token:         resb GCAL_TOK_MAX
gcal_cid:           resb GCAL_CID_MAX
gcal_csec:          resb GCAL_CSEC_MAX
gcal_rtok:          resb GCAL_RTOK_MAX
gcal_cal_id:        resb GCAL_CALID_MAX
gcal_access_tok:    resb GCAL_ATOK_MAX
gcal_cur_url:       resb GCAL_PATH_MAX
gcal_req_url_buf:   resb GCAL_PATH_MAX
gcal_path_buf:      resb GCAL_PATH_MAX
gcal_hdr_buf:       resb 512
gcal_json_buf:      resb 1536
gcal_cfg_line:      resb 512
gcal_tmp_ev:        resb 256

cur_patch:          resd (16 * 24)

gh_relays:          resb (GH_RO_CNT * GH_RO_SZ)
gh_dis:             resb (GH_DI_CNT * GH_DI_SZ)
gh_hist_tc:         resd GH_HIST_MAX
gh_hist_tf:         resd GH_HIST_MAX
gh_hist_rh:         resd GH_HIST_MAX
gh_hist_vpd:        resd GH_HIST_MAX
gh_logs:            resb (GH_LOG_MAX * GH_LOG_SZ)
gh_url_buf:         resb GH_URL_MAX
gh_host_buf:        resb GH_HOST_MAX
gh_path_buf:        resb GH_PATH_MAX
gh_status_msg:      resb 224

sha_w:              resd 80
hm_inner:           resb 576
ata_id_buf:         resb 512
s256_w:             resd 64
hm2_inner:          resb 256
ssh_vs_buf:         resb 260
scp_cmd_buf:        resb 256

; Reclaimed v0.14.0 high-RAM .bss buffers (~3.5 KB saved from kernel.bin)
smb_host:           resb 64
smb_host_clean:     resb 64
smb_share:          resb 48
smb_user:           resb 48
smb_pass:           resb 48
smb_cwd:            resb 256
smb_diag_line:      resb 64
smb_err_buf:        resb 32
smb_srv_name:       resb 32
hm5_k0:             resb 64
hm5_opad:           resb 80
smb_h2_k0:          resb 64
smb_h2_opad:        resb 96
media_vis_pcm:      resw 128
media_url_buf:      resb 124
md_host_buf:        resb 64
md_path_buf:        resb 128
media_ext_track:    resb 96
paint_bmp_lut:      resb 256
arp_reply_buf:      resb 128
fs_cfg_buf:         resb 256
note_tmp_line:      resb 128
term_in_buf:        resb 128
term_cmd_work:      resb 128
term_last_cmd:      resb 128
term_cur_line:      resb 128
term_tmp_line:      resb 128
term_draw_line:     resb 128
ssh_p_tok2:         resb 128
ssh_p_arg1:         resb 128
ssh_p_arg2:         resb 128

; Reclaimed v0.15.0 high-RAM .bss buffers (~5.6 KB saved from kernel.bin)
wpa_ptk:            resb 64
wpa_ptk_new:        resb 64
sha_pad:            resb 128
hm_key:             resb 64
hm_outer:           resb 96
pb_in_blk:          resb 64
pb_out_blk:         resb 64
ptk_buf:            resb 128
aes_rk:             resb 176
kw_r:               resb 168
eap_tx_buf:         resb 144
eap_kd_plain:       resb 176
iwi_tmp_buf:        resb 128
s256_blk:           resb 64
hm2_k0:             resb 64
hm2_outer:          resb 96
hke_info:           resb 128
st_gcm_ct_out:      resb 64
st_gcm_pt_dec:      resb 64
mod_s_len:          resd 31
mod_s_vol:          resd 31
mod_s_rep:          resd 31
mod_s_rlen:         resd 31
mod_s_ptr:          resd 31
term_tmp_name:      resb 68
term_pw_buf:        resb 68
ssh_p_raw:          resb 100
ssh_p_host:         resb 68
ssh_p_tok1:         resb 100
scp_a1:             resb 100
scp_a2:             resb 100
scp_a3:             resb 100
smb_cli_tok:        resb 96
shs_buf:            resb 64
hm_b_k0:            resb 64
hm_b_ipad:          resb 64
hm_b_opad:          resb 64
ssh_hk_hex:         resb 68
ssh_kh_key:         resb 80
ssh_host_buf:       resb 68
ssh_pass_buf:       resb 68
sf_handle:          resb 68
ssh_hb_target:      resb 72
ssh_st_out:         resb 80
gcal_status_buf:    resb 72
gcal_host_buf:      resb 128
gcal_field_tmp:     resb 64
cal_day_ev_idx:     resd 32
cal_in_title:       resb 64
cal_pill_buf:       resb 72
gem_prev_id:        resb 100
gh_alarm_str:       resb 64
gh_line_buf:        resb 96
web_ck_tmp_val:     resb 92
web_ck_tmp_dom:     resb 64
web_hover_buf:      resb 80
note_status_buf:    resb 80
note_find_buf:      resb 64
note_repl_buf:      resb 64
run_in_buf:         resb 68
panic_line:         resb 64
wacom_rx_ring:      resb 512
barn_host:          resb 64
hkav_cur_share:     resb 48
hkav_cur_path:      resb 256
hkav_req_buf:       resb 512
hkav_meta_buf:      resb 256
kbd_down:           resb 128
kbd_e0_down:        resb 128
assoc_tbl:          resb (16 * 32)
assoc_io_buf:       resb 512
assoc_ho_name:      resb 32
ow_file_buf:        resb 32
ow_ext:             resb 8
ow_names:           resd 12
ow_labels:          resd 12
bss_end:

%if (text_end - kernel_entry) > 1048576
    %error "Kernel code+data exceeds 1 MB (1048576 B) RAM ceiling!"
%endif
%if (bss_end - bss_start) > 65536
    %error "High-RAM .bss exceeds 64 KB KERNEL_BSS_HIGH arena!"
%endif
