; ============================================================================
; HackOS 95 - Cyberpunk Media Player 95 (v0.13)
; ============================================================================
; Supports:
;   - Intel ICH6 / QEMU AC'97 hardware DMA playback (zero-buzz ring)
;   - 5 native pure-assembly codecs: WAV PCM, IMA-ADPCM, QOA, MOD, MP3
;   - Live dual-mode visualizer (16-bar neon spectrum / glowing oscilloscope)
;   - 1-click built-in demo buttons (also hotkeys 1..5)
;   - HTTP/HTTPS stream URL download & playback (Ctrl+C/X/V + right-click)
;   - HackFS audio file playlist (streaming fs_read_large up to 1 MB)
; ============================================================================

MEDIA_STOPPED       equ 0
MEDIA_PLAYING       equ 1
MEDIA_PAUSED        equ 2
MEDIA_VIS_ROWS      equ 6
MEDIA_URL_MAX       equ 120

media_init:
    pushad
    mov byte [media_state], MEDIA_STOPPED
    mov byte [media_vis_mode], 0        ; 0=spectrum bars, 1=oscilloscope
    mov byte [media_url_focus], 0
    mov byte [media_url_buf], 0
    mov dword [media_url_len], 0
    mov dword [media_sel_idx], 0
    mov dword [media_scroll], 0
    mov dword [media_track_ptr], str_md_none
    mov dword [media_status_ptr], str_md_st_ready
    popad
    ret

media_on_eof:
    mov byte [media_state], MEDIA_STOPPED
    mov dword [media_status_ptr], str_md_st_eof
    mov byte [gui_full_dirty], 1
    ret

; Starts playback for already-decoded MEDIA_PCM_BUF track
media_play_loaded:
    pushad
    mov eax, [audio_total_frames]
    test eax, eax
    jz .fail
    cmp [audio_play_frame], eax
    jb .go
    call audio_rewind
.go:
    mov byte [media_state], MEDIA_PLAYING
    call ac97_start_stream
    mov dword [media_status_ptr], str_md_st_play
    mov byte [gui_full_dirty], 1
    popad
    ret
.fail:
    mov dword [media_status_ptr], str_md_st_err
    mov byte [gui_full_dirty], 1
    popad
    ret

; 1-click demo launchers (EDI = 1..6: Synth/ADPCM/QOA/MOD/MP3/H264)
media_play_demo:
    pushad
    call hkav_stop
    call ac97_stop_stream
    call h264_stop
    mov byte [h264_active], 0
    cmp edi, 1
    jne .d2
    call audio_load_demo_synth
    mov dword [media_track_ptr], str_md_d1
    jmp .go
.d2:
    cmp edi, 2
    jne .d3
    call audio_load_demo_adpcm
    mov dword [media_track_ptr], str_md_d2
    jmp .go
.d3:
    cmp edi, 3
    jne .d4
    call audio_load_demo_qoa
    mov dword [media_track_ptr], str_md_d3
    jmp .go
.d4:
    cmp edi, 4
    jne .d5
    call audio_load_demo_mod
    mov dword [media_track_ptr], str_md_d4
    jmp .go
.d5:
    cmp edi, 5
    jne .d6
    call audio_load_demo_mp3
    mov dword [media_track_ptr], str_md_d5
.go:
    call media_play_loaded
    popad
    ret
.d6:
    mov esi, h264_demo_start
    mov ecx, H264_DEMO_SIZE
    mov edx, str_md_d6
    call media_open_and_play_video
    popad
    ret

; Unified video launcher: stops AC'97, copies title, opens H.264 MP4/Annex-B
;   Input: ESI = buf, ECX = len, EDX = track_name_ptr -> CF=1 on success
media_open_and_play_video:
    pushad
    push esi
    push ecx
    call hkav_stop
    call ac97_stop_stream
    mov byte [audio_mp3_stream], 0
    mov byte [audio_mp3_eof], 1
    cmp edx, media_ext_track
    je .vp_set
    cmp edx, media_url_buf
    je .vp_set
    test edx, edx
    jz .vp_no
    push esi
    push edi
    mov esi, edx
    mov edi, media_ext_track
    mov ecx, 90
.vpn_l:
    lodsb
    mov [edi], al
    test al, al
    jz .vpn_d
    inc edi
    dec ecx
    jnz .vpn_l
    mov byte [edi], 0
.vpn_d:
    pop edi
    pop esi
    mov edx, media_ext_track
.vp_set:
    mov [media_track_ptr], edx
.vp_no:
    pop ecx
    pop esi
    call h264_open_mem
    jnc .vp_err
    call h264_decode_next_frame
    jnc .vp_err
    mov byte [h264_playing], 1
    mov byte [media_state], MEDIA_PLAYING
    mov dword [media_status_ptr], str_md_st_vid
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret
.vp_err:
    call h264_stop
    mov byte [h264_active], 0
    mov byte [media_state], MEDIA_STOPPED
    mov eax, [h264_err_ptr]
    mov [media_status_ptr], eax
    mov byte [gui_full_dirty], 1
    popad
    clc
    ret

; Unified launcher: stops AC'97, copies track title, runs smart codec probe/decode
;   (Auto-routes H.264 MP4/Annex-B to media_open_and_play_video when AUTO!)
;   Input:  ESI = buffer, ECX = len, EDX = track_name_ptr
;   Output: CF=1 if playing, CF=0 on error (with [media_status_ptr] = [audio_err_ptr])
media_open_and_play_mem:
    pushad
    cmp dword [audio_forced_codec], 0
    jne .not_vid
    call h264_probe_mem
    jnc .not_vid
    call media_open_and_play_video
    popad
    ret
.not_vid:
    call h264_stop
    mov byte [h264_active], 0
    push esi
    push ecx
    call hkav_stop
    call ac97_stop_stream
    ; Copy track name into media_ext_track unless already pointing at it or url buf
    cmp edx, media_ext_track
    je .set_ptr
    cmp edx, media_url_buf
    je .set_ptr
    test edx, edx
    jz .no_name
    push esi
    push edi
    mov esi, edx
    mov edi, media_ext_track
    mov ecx, 90
.cn_l:
    lodsb
    mov [edi], al
    test al, al
    jz .cn_d
    inc edi
    dec ecx
    jnz .cn_l
    mov byte [edi], 0
.cn_d:
    pop edi
    pop esi
    mov edx, media_ext_track
.set_ptr:
    mov [media_track_ptr], edx
.no_name:
    pop ecx
    pop esi
    call audio_open_mem
    jnc .err
    call media_play_loaded
    popad
    stc
    ret
.err:
    mov byte [media_state], MEDIA_STOPPED
    mov dword [audio_codec], CODEC_NONE
    mov dword [audio_total_frames], 0
    mov dword [audio_play_frame], 0
    mov byte [audio_mp3_stream], 0
    mov byte [audio_mp3_eof], 1
    push edi
    mov edi, media_vis_pcm
    xor eax, eax
    mov ecx, 64
    rep stosd
    pop edi
    mov eax, [audio_err_ptr]
    mov [media_status_ptr], eax
    mov byte [gui_full_dirty], 1
    popad
    clc
    ret

; Cycles forced codec override: AUTO -> WAV -> ADPCM -> QOA -> MOD -> MP3 -> AIFF
media_cycle_codec_mode:
    push eax
    mov eax, [audio_forced_codec]
    inc eax
    cmp eax, 6
    jbe .st
    xor eax, eax
.st:
    mov [audio_forced_codec], eax
    mov byte [gui_full_dirty], 1
    pop eax
    ret

; Load & play a HackFS file (ESI = filename)
media_play_file:
    pushad
    push esi
    mov edi, MEDIA_FILE_BUF
    mov ecx, MEDIA_FILE_MAX
    call fs_read_large
    pop edx                             ; EDX = filename ptr
    jnc .err
    test eax, eax
    jz .err
    mov esi, MEDIA_FILE_BUF
    mov ecx, eax
    call media_open_and_play_mem
    popad
    ret
.err:
    call ac97_stop_stream
    mov byte [media_state], MEDIA_STOPPED
    mov dword [media_status_ptr], str_md_st_fs_err
    mov byte [gui_full_dirty], 1
    popad
    ret

; Download HTTP/HTTPS audio URL in media_url_buf -> MEDIA_FILE_BUF (16 MB) -> stream
media_stream_url:
    pushad
    cmp dword [media_url_len], 8
    jb .bad_url
    call hkav_stop
    call ac97_stop_stream
    mov byte [audio_mp3_stream], 0
    mov byte [audio_mp3_eof], 1
    mov byte [media_state], MEDIA_STOPPED
    mov dword [media_status_ptr], str_md_st_dl
    call term_live_flush

    mov dword [dl_hops], 0
    mov dword [dl_raw_buf], MEDIA_PCM_BUF
.ms_fetch:
    call dl_parse_url
    jnc .bad_url
    mov esi, md_host_buf
    call net_parse_ipv4
    jc .ms_ip_ok
    call net_dns_resolve
    jnc .net_err
.ms_ip_ok:
    mov [http_req_ip], eax
    mov dword [http_raw_dst], MEDIA_PCM_BUF
    mov dword [http_body_dst], MEDIA_FILE_BUF
    mov dword [http_max_len], MEDIA_FILE_MAX - 1
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], md_host_buf
    mov dword [http_req_path], md_path_buf
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 800
    call net_http_request
    jnc .net_err

    mov eax, [http_status_code]
    cmp eax, 301
    je .ms_redir
    cmp eax, 302
    je .ms_redir
    cmp eax, 303
    je .ms_redir
    cmp eax, 307
    je .ms_redir
    cmp eax, 308
    je .ms_redir
    jmp .ms_got

.ms_redir:
    cmp dword [dl_hops], 4
    jae .ms_got
    call dl_extract_location
    jnc .ms_got
    inc dword [dl_hops]
    jmp .ms_fetch

.ms_got:
    mov eax, [http_last_body_len]
    test eax, eax
    jz .net_err
    mov esi, MEDIA_FILE_BUF
    mov ecx, eax
    mov edx, media_url_buf
    call media_open_and_play_mem
    popad
    ret
.bad_url:
    mov dword [media_status_ptr], str_md_st_url_err
    mov byte [gui_full_dirty], 1
    popad
    ret
.net_err:
    mov dword [media_status_ptr], str_md_st_net_err
    mov byte [gui_full_dirty], 1
    popad
    ret
.fmt_err:
    mov dword [media_status_ptr], str_md_st_fmt_err
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; Input Handlers (Keyboard, Wheel, Mouse)
; ----------------------------------------------------------------------------
media_handle_wheel:
    pushad
    add eax, [media_scroll]
    cmp eax, 0
    jge .ok1
    xor eax, eax
.ok1:
    mov [media_scroll], eax
    mov byte [gui_full_dirty], 1
    popad
    ret

media_handle_key:
    pushad
    cmp byte [media_url_focus], 1
    je .url_key

    ; Hotkeys when URL box not focused:
    cmp al, '1'
    jne .k2
    mov edi, 1
    call media_play_demo
    jmp .done
.k2: cmp al, '2'
    jne .k3
    mov edi, 2
    call media_play_demo
    jmp .done
.k3: cmp al, '3'
    jne .k4
    mov edi, 3
    call media_play_demo
    jmp .done
.k4: cmp al, '4'
    jne .k5
    mov edi, 4
    call media_play_demo
    jmp .done
.k5: cmp al, '5'
    jne .k6
    mov edi, 5
    call media_play_demo
    jmp .done
.k6: cmp al, '6'
    jne .k_spc
    mov edi, 6
    call media_play_demo
    jmp .done
.k_spc:
    cmp al, ' '
    jne .k_left
    cmp byte [hkav_active], 1
    jne .k_spc_nh
    call hkav_toggle_pause
    jmp .done
.k_spc_nh:
    cmp byte [h264_active], 1
    jne .k_spc_aud
    xor byte [h264_playing], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.k_spc_aud:
    cmp byte [media_state], MEDIA_PLAYING
    jne .k_res
    call ac97_stop_stream
    mov byte [media_state], MEDIA_PAUSED
    mov byte [gui_full_dirty], 1
    jmp .done
.k_res:
    call media_play_loaded
    jmp .done
.k_left:
    cmp al, 0x81                        ; Left arrow -> seek -30s (live stream)
    jne .k_right
    cmp byte [hkav_active], 1
    jne .done
    mov eax, -30
    call hkav_seek_rel
    jmp .done
.k_right:
    cmp al, 0x82                        ; Right arrow -> seek +30s (live stream)
    jne .k_v
    cmp byte [hkav_active], 1
    jne .done
    mov eax, 30
    call hkav_seek_rel
    jmp .done
.k_v:
    cmp al, 'v'
    je .tog_vis
    cmp al, 'V'
    jne .k_m
.tog_vis:
    xor byte [media_vis_mode], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.k_m:
    cmp al, 'm'
    je .tog_mute
    cmp al, 'M'
    jne .k_c
.tog_mute:
    mov al, [ac97_muted]
    xor al, 1
    call ac97_set_mute
    mov byte [gui_full_dirty], 1
    jmp .done
.k_c:
    cmp al, 'c'
    je .cyc_c
    cmp al, 'C'
    jne .done
.cyc_c:
    call media_cycle_codec_mode
    jmp .done

.url_key:
    cmp al, 27
    jne .uk_c
    mov byte [media_url_focus], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.uk_c:
    cmp al, 0x03
    jne .uk_x
    mov esi, media_url_buf
    call sys_clip_copy_z
    jmp .done
.uk_x:
    cmp al, 0x18
    jne .uk_v
    mov esi, media_url_buf
    call sys_clip_copy_z
    mov byte [media_url_buf], 0
    mov dword [media_url_len], 0
    mov byte [gui_full_dirty], 1
    jmp .done
.uk_v:
    cmp al, 0x16
    jne .uk_bs
    mov edi, media_url_buf
    mov ebx, media_url_len
    mov ecx, MEDIA_URL_MAX - 1
    call sys_clip_paste_line
    jmp .done
.uk_bs:
    cmp al, 8
    jne .uk_ent
    mov ecx, [media_url_len]
    test ecx, ecx
    jz .done
    dec ecx
    mov byte [media_url_buf + ecx], 0
    mov [media_url_len], ecx
    mov byte [gui_full_dirty], 1
    jmp .done
.uk_ent:
    cmp al, 10
    jne .uk_ch
    mov byte [media_url_focus], 0
    call media_stream_url
    jmp .done
.uk_ch:
    cmp al, 32
    jb .done
    cmp al, 126
    ja .done
    mov ecx, [media_url_len]
    cmp ecx, MEDIA_URL_MAX - 1
    jae .done
    mov [media_url_buf + ecx], al
    inc ecx
    mov byte [media_url_buf + ecx], 0
    mov [media_url_len], ecx
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

media_get_vis_rows:
    push edx
    mov eax, [cli_h]
    sub eax, 246
    cmp eax, 60
    jge .ok
    mov eax, 60
.ok:
    xor edx, edx
    push ecx
    mov ecx, 20
    div ecx
    pop ecx
    pop edx
    ret

media_handle_click:
    pushad
    mov byte [media_url_focus], 0

    ; Video Mode transport bar: y in [28..50)
    cmp byte [h264_active], 1
    jne .aud_click
    cmp ebx, 28
    jl .done
    cmp ebx, 50
    jge .done
    cmp eax, 10
    jl .done
    cmp eax, 62
    jge .vb_pause
    cmp byte [hkav_active], 1
    jne .vb_pl_off
    cmp byte [hkav_paused], 1
    jne .done
    call hkav_toggle_pause
    jmp .done
.vb_pl_off:
    mov byte [h264_playing], 1
    mov byte [media_state], MEDIA_PLAYING
    mov byte [gui_full_dirty], 1
    jmp .done
.vb_pause:
    cmp eax, 120
    jge .vb_stop
    cmp byte [hkav_active], 1
    jne .vb_pa_off
    call hkav_toggle_pause
    jmp .done
.vb_pa_off:
    mov byte [h264_playing], 0
    mov byte [media_state], MEDIA_PAUSED
    mov byte [gui_full_dirty], 1
    jmp .done
.vb_stop:
    cmp eax, 174
    jge .vb_step
    cmp byte [hkav_active], 1
    jne .vb_st_off
    call hkav_stop
    mov byte [media_state], MEDIA_STOPPED
    mov byte [gui_full_dirty], 1
    jmp .done
.vb_st_off:
    call h264_stop
    call h264_rewind
    call h264_decode_next_frame
    mov byte [media_state], MEDIA_STOPPED
    mov byte [gui_full_dirty], 1
    jmp .done
.vb_step:
    cmp eax, 228
    jge .vb_loop
    cmp byte [hkav_active], 1
    jne .vb_step_off
    mov eax, -30
    call hkav_seek_rel
    jmp .done
.vb_step_off:
    mov byte [h264_playing], 0
    call h264_decode_next_frame
    mov byte [gui_full_dirty], 1
    jmp .done
.vb_loop:
    cmp eax, 284
    jge .vb_aud
    cmp byte [hkav_active], 1
    jne .vb_loop_off
    mov eax, 30
    call hkav_seek_rel
    jmp .done
.vb_loop_off:
    xor byte [h264_loop], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.vb_aud:
    cmp eax, 348
    jg .done
    call hkav_stop
    call h264_stop
    mov byte [h264_active], 0
    mov byte [media_state], MEDIA_STOPPED
    mov byte [gui_full_dirty], 1
    jmp .done

.aud_click:
    ; Transport & Volume Row: y in [112..136)
    cmp ebx, 112
    jl .done
    cmp ebx, 136
    jge .chk_demos
    cmp eax, 10
    jl .done
    cmp eax, 66
    jge .tb_pause
    call media_play_loaded
    jmp .done
.tb_pause:
    cmp eax, 128
    jge .tb_stop
    cmp byte [hkav_active], 1
    jne .tb_pa_off
    call hkav_toggle_pause
    jmp .done
.tb_pa_off:
    call ac97_stop_stream
    mov byte [media_state], MEDIA_PAUSED
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_stop:
    cmp eax, 184
    jge .tb_vis
    cmp byte [hkav_active], 1
    jne .tb_st_off
    call hkav_stop
    mov byte [media_state], MEDIA_STOPPED
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_st_off:
    call ac97_stop_stream
    call audio_rewind
    mov byte [media_state], MEDIA_STOPPED
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_vis:
    cmp eax, 240
    jge .tb_mute
    xor byte [media_vis_mode], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_mute:
    cmp eax, 298
    jge .tb_vm
    mov al, [ac97_muted]
    xor al, 1
    call ac97_set_mute
    mov byte [gui_full_dirty], 1
    jmp .done
.tb_vm:
    cmp eax, 310
    jl .done
    cmp eax, 344
    jge .tb_vp
    mov eax, [ac97_vol]
    sub eax, 3
    jns .v_set
    xor eax, eax
    jmp .v_set
.tb_vp:
    cmp eax, 444
    jl .done
    cmp eax, 478
    jge .done
    mov eax, [ac97_vol]
    add eax, 3
.v_set:
    call ac97_set_volume
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_demos:
    ; Demo buttons row + right-aligned [Mode:AUTO] button: y in [142..166)
    cmp ebx, 142
    jl .done
    cmp ebx, 166
    jge .chk_url
    mov ecx, [cli_w]
    sub ecx, 134
    cmp eax, ecx
    jl .dm_chk
    call media_cycle_codec_mode
    jmp .done
.dm_chk:
    cmp eax, 10
    jl .done
    cmp eax, 68
    jge .dm2
    mov edi, 1
    call media_play_demo
    jmp .done
.dm2:
    cmp eax, 128
    jge .dm3
    mov edi, 2
    call media_play_demo
    jmp .done
.dm3:
    cmp eax, 186
    jge .dm4
    mov edi, 3
    call media_play_demo
    jmp .done
.dm4:
    cmp eax, 244
    jge .dm5
    mov edi, 4
    call media_play_demo
    jmp .done
.dm5:
    cmp eax, 302
    jge .dm6
    mov edi, 5
    call media_play_demo
    jmp .done
.dm6:
    cmp eax, 372
    jg .done
    mov edi, 6
    call media_play_demo
    jmp .done

.chk_url:
    ; URL row: y in [172..196)
    cmp ebx, 172
    jl .done
    cmp ebx, 196
    jge .chk_list
    mov ecx, [cli_w]
    sub ecx, 82
    cmp eax, ecx
    jge .do_stream
    mov byte [media_url_focus], 1
    mov byte [gui_full_dirty], 1
    jmp .done
.do_stream:
    call media_stream_url
    jmp .done

.chk_list:
    ; [SMB LAN] quick button on HackFS header bar (y in [198..218), x >= cli_w-88)
    cmp ebx, 198
    jl .done
    cmp ebx, 218
    jge .chk_fs_rows
    mov ecx, [cli_w]
    sub ecx, 88
    cmp eax, ecx
    jl .done
    mov byte [files_mode], 1
    mov edi, WIN_FILES
    call win_restore_and_focus
    mov byte [gui_full_dirty], 1
    jmp .done

.chk_fs_rows:
    ; Dynamic HackFS playlist rows: y in [220 .. cli_h - 26)
    cmp ebx, 220
    jl .done
    mov ecx, [cli_h]
    sub ecx, 26
    cmp ebx, ecx
    jge .done
    sub ebx, 220
    mov eax, ebx
    xor edx, edx
    mov ecx, 20
    div ecx
    add eax, [media_scroll]
    cmp eax, FS_MAX_FILES
    jae .done
    mov [media_sel_idx], eax
    imul esi, eax, FS_ENTRY_SZ
    add esi, FS_DIR_BUF
    cmp byte [esi + FSE_FLAGS], 0
    je .done
    mov [media_track_ptr], esi
    call media_play_file
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; draw_client_media: TAIL-JUMPED from draw_window (NO pushad; ends popad; ret!)
; ----------------------------------------------------------------------------
draw_client_media:
    mov [cli_x], eax
    mov [cli_y], ebx
    mov [cli_w], ecx
    mov [cli_h], edx

    mov esi, [thm_panel_bg]
    call gfx_fill_rect

    cmp byte [h264_active], 1
    je draw_media_video

    ; --- Visualizer Box (x=10, y=8, w=cli_w-20, h=74) ---
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 8
    mov ecx, [cli_w]
    sub ecx, 20
    mov edx, 74
    mov [md_vx], eax
    mov [md_vy], ebx
    mov [md_vw], ecx
    mov [md_vh], edx
    mov esi, 0x00040B14
    call gfx_fill_rect
    mov esi, [thm_accent]
    call gfx_rect_outline

    ; Now-Playing track title inside top of visualizer
    mov eax, [md_vx]
    add eax, 6
    mov ebx, [md_vy]
    add ebx, 3
    mov ecx, [md_vw]
    sub ecx, 12
    shr ecx, 3
    mov esi, [media_track_ptr]
    mov edi, 0x00D0F8FF
    call gfx_draw_string_trunc

    ; Center baseline
    mov eax, [md_vx]
    inc eax
    mov ebx, [md_vy]
    add ebx, 37
    mov ecx, [md_vw]
    sub ecx, 2
    mov esi, 0x00123044
    call gfx_hline

    cmp byte [media_vis_mode], 1
    je .vis_osc

    ; Mode 0: 16-bar Neon Spectrum / Amplitude Meter
    xor ebp, ebp
.vb_l:
    cmp ebp, 16
    jae .info_row
    ; Sample magnitude from media_vis_pcm[ebp*8]
    mov eax, ebp
    shl eax, 3
    movsx eax, word [media_vis_pcm + eax*2]
    test eax, eax
    jns .vb_abs
    neg eax
.vb_abs:
    ; Scale 0..32768 -> 2..66 px
    shr eax, 9
    cmp eax, 66
    jbe .vb_cl
    mov eax, 66
.vb_cl:
    cmp eax, 2
    jae .vb_h
    mov eax, 2
.vb_h:
    mov [md_bh], eax
    mov eax, [md_vw]
    sub eax, 16
    imul eax, ebp
    push edx
    xor edx, edx
    mov ecx, 16
    div ecx
    pop edx
    add eax, [md_vx]
    add eax, 8
    mov ebx, [md_vy]
    add ebx, 71
    sub ebx, [md_bh]
    ; Dynamic bar width: max(12, ((md_vw - 16) / 16) - 4)
    push eax
    push edx
    mov eax, [md_vw]
    sub eax, 16
    shr eax, 4
    sub eax, 4
    cmp eax, 12
    jge .vb_w_ok
    mov eax, 12
.vb_w_ok:
    mov ecx, eax
    pop edx
    pop eax
    mov edx, [md_bh]
    mov esi, 0x0000A8C8
    cmp edx, 48
    jb .vb_col
    mov esi, 0x00FF2090
.vb_col:
    call gfx_fill_rect
    mov edx, 2
    mov esi, 0x0040F0FF
    call gfx_fill_rect
    inc ebp
    jmp .vb_l

.vis_osc:
    ; Mode 1: Glowing Cyan Oscilloscope Trace
    xor ebp, ebp
.vo_l:
    cmp ebp, 127
    jae .info_row
    movsx eax, word [media_vis_pcm + ebp*2]
    sar eax, 10                         ; -32..32
    mov ebx, [md_vy]
    add ebx, 37
    sub ebx, eax
    mov eax, [md_vw]
    sub eax, 10
    imul eax, ebp
    push edx
    xor edx, edx
    mov ecx, 128
    div ecx
    pop edx
    add eax, [md_vx]
    add eax, 5
    mov ecx, 3
    mov edx, 2
    mov esi, 0x0040F090
    call gfx_fill_rect
    inc ebp
    jmp .vo_l

    ; --- Telemetry / Codec Info Row (y=88) ---
.info_row:
    mov eax, [cli_x]
    add eax, 12
    mov ebx, [cli_y]
    add ebx, 88
    mov esi, [ac97_status_ptr]
    mov edi, 0x0040F090
    cmp byte [ac97_present], 1
    je .hw_c
    mov edi, 0x00FFB800
.hw_c:
    call gfx_draw_string_bold

    add eax, 84
    mov esi, str_md_codec_lbl
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 48
    mov edx, [audio_codec]
    cmp edx, 6
    jbe .cd_ok
    xor edx, edx
.cd_ok:
    mov esi, [media_codec_names + edx*4]
    mov edi, 0x0000F0FF
    call gfx_draw_string_bold

    add eax, 48
    push eax
    mov eax, [audio_src_rate]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 44
    mov esi, str_md_hz
    call gfx_draw_string
    add eax, 20
    mov esi, str_md_2ch
    cmp dword [audio_src_ch], 1
    jne .ch_d
    mov esi, str_md_1ch
.ch_d:
    mov edi, 0x0080C8E0
    call gfx_draw_string

    ; Resample indicator when source rate != AC'97 hardware rate
    cmp dword [audio_resamp_step], 0x00010000
    je .pb_start
    add eax, 28
    mov esi, str_md_rs
    mov edi, 0x00FFB800
    call gfx_draw_string

.pb_start:
    ; Progress bar (x=376..cli_w-12)
    mov eax, [cli_x]
    add eax, 376
    mov ebx, [cli_y]
    add ebx, 90
    mov ecx, [cli_w]
    sub ecx, 388
    mov edx, 10
    xor esi, esi
    push eax
    push edx
    cmp byte [hkav_active], 1
    jne .pb_chk_mp3
    mov edi, [hkav_duration_sec]
    test edi, edi
    jz .pb_zero
    mov eax, [hkav_cur_ms]
    xor edx, edx
    mov ecx, 1000
    div ecx
    add eax, [hkav_seek_sec]
    jmp .pb_div
.pb_chk_mp3:
    cmp byte [audio_mp3_stream], 1
    jne .pb_frames
    mov edi, [mp3_buf_len]
    test edi, edi
    jz .pb_zero
    mov eax, [mp3_buf_pos]
    sub eax, [mp3_buf_start]
    jmp .pb_div
.pb_frames:
    mov edi, [audio_total_frames]
    test edi, edi
    jz .pb_zero
    mov eax, [audio_play_frame]
.pb_div:
    mov ecx, 100
    mul ecx
    div edi
    cmp eax, 100
    jbe .pb_st
    mov eax, 100
.pb_st:
    mov esi, eax
.pb_zero:
    pop edx
    pop eax
.pb_d:
    mov edi, 0x00FF2090
    call perf_draw_bar

    ; --- Transport & Volume Row (y=112..136) ---
    mov eax, 10
    mov ebx, 112
    mov ecx, 56
    mov esi, str_md_b_play
    call media_draw_btn
    mov eax, 70
    mov ecx, 58
    mov esi, str_md_b_pause
    call media_draw_btn
    mov eax, 132
    mov ecx, 52
    mov esi, str_md_b_stop
    call media_draw_btn
    mov eax, 188
    mov ecx, 52
    mov esi, str_md_b_vis
    call media_draw_btn
    mov eax, 244
    mov ecx, 54
    mov esi, str_md_b_mute
    cmp byte [ac97_muted], 1
    jne .mt_d
    mov esi, str_md_b_unm
.mt_d:
    call media_draw_btn
    mov eax, 310
    mov ecx, 34
    mov esi, str_md_b_vm
    call media_draw_btn
    ; Volume bar
    mov eax, [cli_x]
    add eax, 350
    mov ebx, [cli_y]
    add ebx, 118
    mov ecx, 88
    mov edx, 12
    mov esi, [ac97_vol]
    imul esi, 100
    push eax
    push edx
    mov eax, esi
    xor edx, edx
    push ecx
    mov ecx, 31
    div ecx
    pop ecx
    mov esi, eax
    pop edx
    pop eax
    mov edi, 0x0040F090
    call perf_draw_bar
    mov eax, 444
    mov ebx, 112
    mov ecx, 34
    mov esi, str_md_b_vp
    call media_draw_btn

    ; --- Built-in 6-Codec Demo Bar + Right-Aligned [Mode:AUTO] (y=142..166) ---
    mov eax, 10
    mov ebx, 142
    mov ecx, 56
    mov esi, str_md_d1_b
    call media_draw_btn
    mov eax, 70
    mov ecx, 56
    mov esi, str_md_d2_b
    call media_draw_btn
    mov eax, 130
    mov ecx, 54
    mov esi, str_md_d3_b
    call media_draw_btn
    mov eax, 188
    mov ecx, 54
    mov esi, str_md_d4_b
    call media_draw_btn
    mov eax, 246
    mov ecx, 54
    mov esi, str_md_d5_b
    call media_draw_btn
    mov eax, 304
    mov ecx, 66
    mov esi, str_md_d6_b
    call media_draw_btn

    ; Codec selection mode pill (accent-outlined in AUTO mode)
    mov edx, [audio_forced_codec]
    cmp edx, 6
    jbe .cm_ok
    xor edx, edx
.cm_ok:
    mov esi, [media_mode_names + edx*4]
    xor edi, edi
    test edx, edx
    jnz .cm_fl
    mov edi, 1
.cm_fl:
    mov eax, [cli_w]
    sub eax, 134
    mov ebx, 142
    mov ecx, 124
    mov edx, 24
    call ui_draw_btn

    ; --- Stream URL Bar (y=172..196) ---
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 172
    mov ecx, [cli_w]
    sub ecx, 96
    mov edx, 24
    mov esi, 0x000B1624
    call gfx_fill_rect
    mov esi, [thm_grid_line]
    cmp byte [media_url_focus], 1
    jne .ub_o
    mov esi, [thm_accent]
.ub_o:
    call gfx_rect_outline
    add eax, 6
    add ebx, 4
    mov esi, media_url_buf
    mov edi, [thm_panel_fg]
    cmp byte [media_url_buf], 0
    jne .ub_t
    mov esi, str_md_url_hint
    mov edi, 0x00608090
.ub_t:
    call gfx_draw_string
    mov eax, [cli_w]
    sub eax, 82
    mov ebx, 172
    mov ecx, 72
    mov esi, str_md_b_stream
    call media_draw_btn

    ; --- HackFS Audio Files Header (y=202) ---
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 202
    mov esi, str_md_fs_hdr
    mov edi, [thm_accent]
    call gfx_draw_string

    mov eax, [cli_w]
    sub eax, 84
    mov ebx, 199
    mov ecx, 74
    mov esi, str_md_b_smb
    call gem_draw_sbtn

    ; Dynamic HackFS rows (y=220 .. cli_h - 26)
    call media_get_vis_rows
    mov [md_vis_rows], eax
    xor ecx, ecx
.fl:
    cmp ecx, [md_vis_rows]
    jae .st_bar
    mov edx, ecx
    add edx, [media_scroll]
    cmp edx, FS_MAX_FILES
    jae .st_bar
    push ecx
    push edx
    imul esi, edx, FS_ENTRY_SZ
    add esi, FS_DIR_BUF
    mov eax, [cli_x]
    add eax, 10
    mov ebx, ecx
    imul ebx, 20
    add ebx, 220
    add ebx, [cli_y]
    mov [md_ry], ebx
    push esi
    mov ecx, [cli_w]
    sub ecx, 20
    mov esi, [thm_cell_dim]
    test edx, 1
    jz .fr_bg
    mov esi, [thm_cell_bg]
.fr_bg:
    cmp edx, [media_sel_idx]
    jne .fr_fl
    mov esi, [thm_menu_hl_bg]
.fr_fl:
    push edx
    mov edx, 19
    call gfx_fill_rect
    pop edx
    pop esi
    cmp byte [esi + FSE_FLAGS], 0
    je .fr_nx
    add eax, 6
    add ebx, 1
    mov edi, [thm_panel_fg]
    push ecx
    mov ecx, [cli_w]
    sub ecx, 120
    cmp ecx, 120
    jge .fn_w
    mov ecx, 120
.fn_w:
    shr ecx, 3
    call gfx_draw_string_trunc
    pop ecx
    mov eax, [esi + FSE_SIZE]
    mov edi, num_buf
    call fmt_dec
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 96
    mov ebx, [md_ry]
    add ebx, 1
    mov esi, num_buf
    mov edi, 0x00A0C0D4
    call gfx_draw_string
    add eax, 64
    mov esi, str_md_b_lbl
    call gfx_draw_string
.fr_nx:
    pop edx
    pop ecx
    inc ecx
    jmp .fl

    ; --- Bottom Status Bar & 5-Codec Self-Test Badge ---
.st_bar:
    mov esi, [media_status_ptr]
    xor edi, edi
    call ui_draw_status_bar

    ; Right-side 7-codec self-test badge (cleared from resize grip)
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 278
    mov ebx, [cli_y]
    add ebx, [cli_h]
    sub ebx, 19
    mov esi, str_md_st_hdr
    mov edi, 0x0080A0B8
    call gfx_draw_string
    add eax, 28
    mov esi, str_md_st_w
    test byte [audio_selftest_mask], 1
    call media_st_pill
    add eax, 32
    mov esi, str_md_st_a
    test byte [audio_selftest_mask], 2
    call media_st_pill
    add eax, 32
    mov esi, str_md_st_q
    test byte [audio_selftest_mask], 4
    call media_st_pill
    add eax, 32
    mov esi, str_md_st_m
    test byte [audio_selftest_mask], 8
    call media_st_pill
    add eax, 32
    mov esi, str_md_st_p
    test byte [audio_selftest_mask], 16
    call media_st_pill
    add eax, 32
    mov esi, str_md_st_f
    test byte [audio_selftest_mask], 32
    call media_st_pill
    add eax, 32
    mov esi, str_md_st_v
    test byte [h264_selftest_ok], 1
    call media_st_pill

    popad
    ret

; ----------------------------------------------------------------------------
; draw_media_video: H.264 Video Mode viewport (tail-jumped from draw_client_media)
; ----------------------------------------------------------------------------
draw_media_video:
    ; Top telemetry row (y=8): track title + WxH + frame progress
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 8
    mov ecx, 24
    mov esi, [media_track_ptr]
    mov edi, 0x0000F0FF
    call gfx_draw_string_trunc

    ; Progress bar (x=210..cli_w-12, y=10, h=10)
    mov eax, [cli_x]
    add eax, 210
    mov ebx, [cli_y]
    add ebx, 10
    mov ecx, [cli_w]
    sub ecx, 222
    mov edx, 10
    xor esi, esi
    cmp byte [hkav_active], 1
    jne .vp_off_pb
    mov edi, [hkav_duration_sec]
    test edi, edi
    jz .vp_d
    push eax
    push edx
    mov eax, [hkav_cur_ms]
    xor edx, edx
    mov ecx, 1000
    div ecx
    add eax, [hkav_seek_sec]
    jmp .vp_calc
.vp_off_pb:
    mov edi, [h264_total_frames]
    test edi, edi
    jz .vp_d
    push eax
    push edx
    mov eax, [h264_cur_frame]
.vp_calc:
    mov ecx, 100
    mul ecx
    div edi
    cmp eax, 100
    jbe .vp_ok
    mov eax, 100
.vp_ok:
    mov esi, eax
    pop edx
    pop eax
    mov ecx, [cli_w]
    sub ecx, 222
.vp_d:
    mov edi, 0x00FF2090
    call perf_draw_bar

    ; Video transport buttons (y=28..50)
    mov eax, 10
    mov ebx, 28
    mov ecx, 48
    mov edx, 22
    mov esi, str_md_b_play
    xor edi, edi
    call ui_draw_btn
    mov eax, 62
    mov ecx, 54
    mov esi, str_md_b_pause
    call ui_draw_btn
    mov eax, 120
    mov ecx, 50
    mov esi, str_md_b_stop
    call ui_draw_btn
    mov eax, 174
    mov ecx, 50
    mov esi, str_md_b_step
    cmp byte [hkav_active], 1
    jne .vb_l3
    mov esi, str_md_b_m30
.vb_l3:
    call ui_draw_btn
    mov eax, 228
    mov ecx, 52
    mov esi, str_md_b_loop
    xor edi, edi
    cmp byte [hkav_active], 1
    jne .vb_l4
    mov esi, str_md_b_p30
    jmp .lp_n
.vb_l4:
    cmp byte [h264_loop], 1
    jne .lp_n
    mov edi, 1
.lp_n:
    call ui_draw_btn
    mov eax, 284
    mov ecx, 60
    mov esi, str_md_b_aud
    xor edi, edi
    call ui_draw_btn

    ; Resolution / frame counter right-aligned
    mov eax, [cli_x]
    add eax, [cli_w]
    sub eax, 172
    mov ebx, [cli_y]
    add ebx, 31
    push eax
    mov eax, [h264_disp_w]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, 0x0040F090
    call gfx_draw_string
    add eax, 26
    mov esi, str_md_vx
    call gfx_draw_string
    add eax, 10
    push eax
    mov eax, [h264_disp_h]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    call gfx_draw_string
    add eax, 32
    push eax
    mov eax, [h264_cur_frame]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    mov edi, [thm_panel_fg]
    call gfx_draw_string
    add eax, 26
    mov esi, str_md_vsl
    call gfx_draw_string
    add eax, 10
    push eax
    mov eax, [h264_total_frames]
    mov edi, num_buf
    call fmt_dec
    pop eax
    mov esi, num_buf
    call gfx_draw_string

    ; Video Viewport box (x=10, y=54, w=cli_w-20, h=cli_h-80)
    mov eax, [cli_x]
    add eax, 10
    mov ebx, [cli_y]
    add ebx, 54
    mov ecx, [cli_w]
    sub ecx, 20
    mov edx, [cli_h]
    sub edx, 80
    mov [md_vx], eax
    mov [md_vy], ebx
    mov [md_vw], ecx
    mov [md_vh], edx
    mov esi, 0x00020508
    call gfx_fill_rect
    mov esi, [thm_accent]
    call gfx_rect_outline

    ; Blit H264_RGB_BUF scaled to viewport interior (aspect-preserving letterbox)
    cmp dword [h264_disp_w], 0
    je .vst
    cmp dword [h264_disp_h], 0
    je .vst
    mov eax, [h264_disp_w]
    mov [gfx_bs_sw], eax
    mov eax, [h264_disp_h]
    mov [gfx_bs_sh], eax
    mov esi, H264_RGB_BUF
    mov eax, [md_vx]
    inc eax
    mov ebx, [md_vy]
    inc ebx
    mov ecx, [md_vw]
    sub ecx, 2
    mov edx, [md_vh]
    sub edx, 2
    call gfx_blit_argb_scaled

.vst:
    mov esi, [media_status_ptr]
    xor edi, edi
    call ui_draw_status_bar
    popad
    ret

media_st_pill:
    mov edi, 0x0040F090
    jnz .sp_d
    mov edi, 0x00FF5050
.sp_d:
    call gfx_draw_string
    ret

media_draw_btn:
    push edx
    push edi
    mov edx, 24
    xor edi, edi
    call ui_draw_btn
    pop edi
    pop edx
    ret

md_vis_rows:        dd 6

; ----------------------------------------------------------------------------
; State & Strings
; ----------------------------------------------------------------------------
media_state:        db MEDIA_STOPPED
media_vis_mode:     db 0
media_url_focus:    db 0
media_url_len:      dd 0
media_sel_idx:      dd 0
media_scroll:       dd 0
media_track_ptr:    dd str_md_none
media_status_ptr:   dd str_md_st_ready

md_vx:              dd 0
md_vy:              dd 0
md_vw:              dd 0
md_vh:              dd 0
md_bh:              dd 0
md_ry:              dd 0

media_codec_names:
    dd str_cn_none, str_cn_wav, str_cn_adp, str_cn_qoa, str_cn_mod, str_cn_mp3, str_cn_aif
media_mode_names:
    dd str_cm_auto, str_cm_wav, str_cm_adp, str_cm_qoa, str_cm_mod, str_cm_mp3, str_cm_aif
str_cn_none:        db "---", 0
str_cn_wav:         db "WAV", 0
str_cn_adp:         db "ADPCM", 0
str_cn_qoa:         db "QOA", 0
str_cn_mod:         db "MOD", 0
str_cn_mp3:         db "MP3", 0
str_cn_aif:         db "AIFF", 0
str_cm_auto:        db "Codec: AUTO", 0
str_cm_wav:         db "Codec: WAV", 0
str_cm_adp:         db "Codec: ADP", 0
str_cm_qoa:         db "Codec: QOA", 0
str_cm_mod:         db "Codec: MOD", 0
str_cm_mp3:         db "Codec: MP3", 0
str_cm_aif:         db "Codec: AIFF", 0

str_md_none:        db "(No track)", 0
str_md_codec_lbl:   db "Codec:", 0
str_md_hz:          db "Hz", 0
str_md_1ch:         db "1ch", 0
str_md_2ch:         db "2ch", 0
str_md_rs:          db "RS", 0
str_md_b_play:      db "Play", 0
str_md_b_pause:     db "Pause", 0
str_md_b_stop:      db "Stop", 0
str_md_b_vis:       db "Vis", 0
str_md_b_mute:      db "Mute", 0
str_md_b_unm:       db "Unmt", 0
str_md_b_vm:        db "V-", 0
str_md_b_vp:        db "V+", 0
str_md_d1_b:        db "1:WAV", 0
str_md_d2_b:        db "2:ADP", 0
str_md_d3_b:        db "3:QOA", 0
str_md_d4_b:        db "4:MOD", 0
str_md_d5_b:        db "5:MP3", 0
str_md_d6_b:        db "6:H264", 0
str_md_b_step:      db "Step", 0
str_md_b_loop:      db "Loop", 0
str_md_b_m30:       db "-30s", 0
str_md_b_p30:       db "+30s", 0
str_md_b_aud:       db "Audio", 0
str_md_vx:          db "x", 0
str_md_vsl:         db "/", 0
str_md_d1:          db "Demo: Cyber Synth WAV", 0
str_md_d2:          db "Demo: IMA-ADPCM Test", 0
str_md_d3:          db "Demo: QOA LMS Test", 0
str_md_d4:          db "Demo: ProTracker MOD", 0
str_md_d5:          db "Demo: MPEG-1 Layer III", 0
str_md_d6:          db "Demo: H.264 Baseline MP4", 0
str_md_st_vid:      db "Playing H.264 Baseline video...", 0
str_md_st_v:        db "264", 0
str_md_url_hint:    db "http://host/track.mp3 (or .wav/.qoa/.mod)", 0
str_md_b_stream:    db "Stream", 0
str_md_b_smb:       db "SMB LAN", 0
str_md_fs_hdr:      db "HACKFS AUDIO FILES (CLICK TO PLAY)", 0
str_md_b_lbl:       db "B", 0

str_md_st_ready:    db "Press 1-6 for codec demos.", 0
str_md_st_play:     db "Playing via AC'97 DMA...", 0
str_md_st_eof:      db "Playback finished.", 0
str_md_st_err:      db "No decoded audio loaded.", 0
str_md_st_fs_err:   db "HackFS read failed.", 0
str_md_st_fmt_err:  db "Unsupported audio format.", 0
str_md_st_dl:       db "Downloading stream...", 0
str_md_st_url_err:  db "Enter valid http:// or https:// URL.", 0
str_md_st_net_err:  db "Stream download failed.", 0
str_md_st_hdr:      db "ST:", 0
str_md_st_w:        db "WAV", 0
str_md_st_a:        db "ADP", 0
str_md_st_q:        db "QOA", 0
str_md_st_m:        db "MOD", 0
str_md_st_p:        db "MP3", 0
str_md_st_f:        db "AIF", 0
