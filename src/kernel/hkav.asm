; ============================================================================
; HackOS 95 - Barnmedia Live A/V Stream Client (HKAV v1, v0.17.0)
; ============================================================================
; Streams live H.264 Baseline video + MP3 AC'97 audio directly from skserver
; (tools/barnmedia_server.py) over HTTP/1.0 TCP with backpressure, seeking,
; audio-only transcoding, and seamless SMB2 suspend/resume.
;
; High-RAM sub-arenas inside MEDIA_FILE_BUF (0x01800000, 16 MB):
;   +0x000000 : HKAV_MP3_BUF  (256 KB compacted MP3 byte queue)
;   +0x040000 : HKAV_PKT_BUF  (256 KB packet payload staging)
;   +0x080000 : HKAV_HTTP_BUF (64 KB HTTP header / browse scratch)
;   +0x090000 : HKAV_VID_META (128 x 16 B: {len, pts_ms, flags, rsvd})
;   +0x100000 : HKAV_VID_DATA (128 x 65536 B = 8 MB video NAL ring)
; ============================================================================

HKAV_MP3_BUF        equ (MEDIA_FILE_BUF + 0x000000)
HKAV_MP3_CAP        equ 0x40000         ; 256 KB
HKAV_PKT_BUF        equ (MEDIA_FILE_BUF + 0x040000)
HKAV_PKT_CAP        equ 0x40000         ; 256 KB
HKAV_HTTP_BUF       equ (MEDIA_FILE_BUF + 0x080000)
HKAV_HTTP_CAP       equ 0x10000         ; 64 KB
HKAV_VID_META       equ (MEDIA_FILE_BUF + 0x090000)
HKAV_VID_DATA       equ (MEDIA_FILE_BUF + 0x100000)
HKAV_VID_SLOTS      equ 128
HKAV_VID_SLOT_SZ    equ 65536
HKAV_VID_MASK       equ 127

HKAV_PKT_VIDEO      equ 1
HKAV_PKT_AUDIO      equ 2
HKAV_PKT_EOF        equ 3
HKAV_PKT_META       equ 4

; ----------------------------------------------------------------------------
; hkav_init: initializes Barnmedia client defaults
; ----------------------------------------------------------------------------
hkav_init:
    pushad
    mov byte [hkav_active], 0
    mov byte [hkav_playing], 0
    mov byte [hkav_paused], 0
    mov byte [hkav_eof], 1
    mov byte [hkav_has_vid], 0
    mov byte [hkav_has_aud], 0
    mov byte [hkav_audio_only], 0
    mov byte [hkav_ac97_started], 0
    mov byte [hkav_first_vid], 0
    mov byte [barn_host], 0
    mov word [barn_port], 8095
    mov dword [barn_quality_w], 320
    mov dword [barn_fps], 15
    mov dword [hkav_duration_sec], 0
    mov dword [hkav_seek_sec], 0
    mov dword [hkav_cur_ms], 0
    mov dword [hkav_vid_rd], 0
    mov dword [hkav_vid_wr], 0
    mov dword [hkav_vid_cnt], 0
    mov dword [hkav_pkt_state], 0
    mov dword [hkav_pkt_have], 0
    mov byte [hkav_cur_share], 0
    mov byte [hkav_cur_path], 0
    popad
    ret

; ----------------------------------------------------------------------------
; hkav_resolve_host: uses barn_host (or smb_host_clean) -> CF=1, EAX=IPv4
; ----------------------------------------------------------------------------
hkav_resolve_host:
    push esi
    mov esi, barn_host
    cmp byte [esi], 0
    jne .got_h
    mov esi, smb_host_clean
    cmp byte [esi], 0
    jne .got_h
    mov esi, smb_host
    cmp byte [esi], 0
    je .fail
.got_h:
    mov [hkav_host_ptr], esi
    call net_parse_ipv4
    jc .ok
    call net_dns_resolve
    jc .ok
.fail:
    pop esi
    clc
    ret
.ok:
    pop esi
    stc
    ret

; Helper: copy NUL-terminated string ESI -> EDI with URL encoding + '\' -> '/'
hkav_url_encode:
    push eax
    push ebx
.l:
    cmp edi, hkav_req_buf + 476
    jae .done
    lodsb
    test al, al
    jz .done
    cmp al, '\'
    jne .chk_safe
    mov al, '/'
.chk_safe:
    cmp al, ' '
    je .enc
    cmp al, '#'
    je .enc
    cmp al, '%'
    je .enc
    cmp al, '&'
    je .enc
    cmp al, '+'
    je .enc
    cmp al, '?'
    je .enc
    cmp al, '='
    je .enc
    mov [edi], al
    inc edi
    jmp .l
.enc:
    mov byte [edi], '%'
    movzx ebx, al
    shr ebx, 4
    mov bl, [hkav_hex_tab + ebx]
    mov [edi + 1], bl
    movzx ebx, al
    and ebx, 0x0F
    mov bl, [hkav_hex_tab + ebx]
    mov [edi + 2], bl
    add edi, 3
    jmp .l
.done:
    pop ebx
    pop eax
    ret

; Helper: copy basename of ESI into EDI (max ECX-1 bytes, NUL-terminated)
hkav_copy_basename:
    push eax
    push ebx
    push esi
    mov ebx, esi
.scan:
    lodsb
    test al, al
    jz .got
    cmp al, '/'
    je .sep
    cmp al, '\'
    jne .scan
.sep:
    mov ebx, esi
    jmp .scan
.got:
    mov esi, ebx
    dec ecx
.cp:
    test ecx, ecx
    jz .end
    lodsb
    test al, al
    jz .end
    stosb
    dec ecx
    jmp .cp
.end:
    mov byte [edi], 0
    pop esi
    pop ebx
    pop eax
    ret

; Helper: search substring ESI (NUL-term) in buffer [EDI..EDI+ECX) -> CF=1 if found
hkav_find_substr:
    pushad
    push esi
    call str_len
    mov ebx, eax                        ; needle len
    pop esi
    test ebx, ebx
    jz .yes
    cmp ecx, ebx
    jb .no
    sub ecx, ebx
    inc ecx                             ; attempts
.outer:
    push esi
    push edi
    push ecx
    mov ecx, ebx
    repe cmpsb
    pop ecx
    pop edi
    pop esi
    je .yes
    inc edi
    dec ecx
    jnz .outer
.no:
    popad
    clc
    ret
.yes:
    popad
    stc
    ret

; Helper: read HTTP response headers byte-by-byte from TCP until \r\n\r\n
;   Output: CF=1 if HTTP 200 received, HKAV_HTTP_BUF populated
hkav_read_http_hdr:
    pushad
    mov edi, HKAV_HTTP_BUF
    xor ecx, ecx                        ; total header bytes
    xor edx, edx                        ; match state for \r\n\r\n (0..4)
    mov ebp, [pit_ticks]
    add ebp, 500                        ; 5s timeout
.rl:
    cmp ecx, 2040
    jae .fail
    mov eax, [tcp_rx_len]
    sub eax, [tcp_rx_pos]
    test eax, eax
    jnz .got_byte
    call tcp_poll_rx
    mov eax, [tcp_rx_len]
    sub eax, [tcp_rx_pos]
    test eax, eax
    jnz .got_byte
    cmp byte [tcp_eof], 1
    je .fail
    cmp [pit_ticks], ebp
    jae .fail
    hlt
    jmp .rl
.got_byte:
    mov esi, TCP_RX_BUF
    add esi, [tcp_rx_pos]
    mov al, [esi]
    inc dword [tcp_rx_pos]
    push eax
    mov eax, [tcp_rx_pos]
    cmp eax, [tcp_rx_len]
    jne .nr
    mov dword [tcp_rx_pos], 0
    mov dword [tcp_rx_len], 0
.nr:
    pop eax
    mov [edi + ecx], al
    inc ecx

    ; State machine for \r\n\r\n
    cmp al, 13                          ; CR
    jne .chk_lf
    cmp edx, 0
    je .s1
    cmp edx, 2
    je .s3
    mov edx, 1
    jmp .rl
.s1: mov edx, 1
     jmp .rl
.s3: mov edx, 3
     jmp .rl
.chk_lf:
    cmp al, 10                          ; LF
    jne .rst_s
    cmp edx, 1
    je .s2
    cmp edx, 3
    je .hdr_done
    xor edx, edx
    jmp .rl
.s2: mov edx, 2
     jmp .rl
.rst_s:
    xor edx, edx
    jmp .rl

.hdr_done:
    mov byte [edi + ecx], 0
    ; Verify HTTP status line contains " 200"
    mov esi, str_hkav_200
    mov edi, HKAV_HTTP_BUF
    cmp ecx, 16
    jbe .sc
    mov ecx, 16
.sc:
    call hkav_find_substr
    jnc .fail
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; hkav_ping: checks GET /ping on barn_host:barn_port -> CF=1 if BARNMEDIA OK
; ----------------------------------------------------------------------------
hkav_ping:
    pushad
    call hkav_resolve_host
    jnc .fail
    mov bx, [barn_port]
    call tcp_connect
    jnc .fail

    mov edi, hkav_req_buf
    mov esi, str_hkav_ping_req
    call copy_z_adv
    mov esi, [hkav_host_ptr]
    call copy_z_adv
    mov esi, str_hkav_hdr_end
    call copy_z_adv
    mov ecx, edi
    sub ecx, hkav_req_buf
    mov esi, hkav_req_buf
    call tcp_send
    jnc .cls_fail

    mov edi, HKAV_HTTP_BUF
    mov ecx, 255
    mov edx, 150
    call tcp_recv_some
    mov [HKAV_HTTP_BUF + eax], byte 0
    call tcp_close
    test eax, eax
    jz .fail
    mov ecx, eax
    mov esi, str_hkav_ping_ok
    mov edi, HKAV_HTTP_BUF
    call hkav_find_substr
    jnc .fail
    popad
    stc
    ret
.cls_fail:
    call tcp_close
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; hkav_http_browse: ESI = share (or empty), EDX = rel path (or empty)
;   Fetches /shares or /browse and prints entries to Terminal.
; ----------------------------------------------------------------------------
hkav_http_browse:
    pushad
    push esi
    push edx
    call hkav_resolve_host
    pop edx
    pop esi
    jnc .fail
    push esi
    push edx
    mov bx, [barn_port]
    call tcp_connect
    pop edx
    pop esi
    jnc .fail

    mov edi, hkav_req_buf
    mov ebp, hkav_req_buf + 510
    cmp byte [esi], 0
    jne .do_br
    mov esi, str_hkav_shares_req
    call sys_append_bounded
    jmp .hdr
.do_br:
    push esi
    push edx
    mov esi, str_hkav_browse_req
    call sys_append_bounded
    pop edx
    pop esi
    call hkav_url_encode
    mov esi, str_hkav_q_path
    call sys_append_bounded
    mov esi, edx
    call hkav_url_encode
    mov esi, str_hkav_http10
    call sys_append_bounded
.hdr:
    mov esi, [hkav_host_ptr]
    call sys_append_bounded
    mov esi, str_hkav_hdr_end
    call sys_append_bounded
    mov byte [edi], 0
    mov ecx, edi
    sub ecx, hkav_req_buf
    mov esi, hkav_req_buf
    call tcp_send
    jnc .cls_fail

    call hkav_read_http_hdr
    jnc .cls_fail

    ; Drain response body into HKAV_HTTP_BUF
    mov edi, HKAV_HTTP_BUF
    mov ecx, HKAV_HTTP_CAP - 1
    mov edx, 200
    call tcp_recv_some
    mov [HKAV_HTTP_BUF + eax], byte 0
    call tcp_close
    test eax, eax
    jz .empty

    ; Print line by line to Terminal (strip \r)
    mov esi, HKAV_HTTP_BUF
.ln_loop:
    cmp byte [esi], 0
    je .ok
    mov edi, term_tmp_line
    mov ecx, 78
.ln_cp:
    lodsb
    test al, al
    jz .ln_flush
    cmp al, 13
    je .ln_cp
    cmp al, 10
    je .ln_flush
    cmp al, 9                           ; tab -> 2 spaces
    jne .ln_ch
    mov byte [edi], ' '
    inc edi
    dec ecx
    jnz .ln_ch2
    jmp .ln_skip
.ln_ch2:
    mov byte [edi], ' '
    inc edi
    dec ecx
    jnz .ln_cp
    jmp .ln_skip
.ln_ch:
    stosb
    dec ecx
    jnz .ln_cp
.ln_skip:
    lodsb
    test al, al
    jz .ln_flush
    cmp al, 10
    jne .ln_skip
.ln_flush:
    mov byte [edi], 0
    push esi
    mov esi, term_tmp_line
    mov al, 1
    call term_print
    pop esi
    dec esi
    cmp byte [esi], 0
    je .ok
    inc esi
    jmp .ln_loop

.empty:
    mov esi, str_hkav_empty
    mov al, 3
    call term_print
.ok:
    popad
    stc
    ret
.cls_fail:
    call tcp_close
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; hkav_stop: closes active live stream TCP socket and resets playback flags
; ----------------------------------------------------------------------------
hkav_stop:
    pushad
    cmp byte [hkav_active], 1
    jne .clear
    call tcp_close
.clear:
    mov byte [hkav_active], 0
    mov byte [hkav_playing], 0
    mov byte [hkav_paused], 0
    mov byte [hkav_eof], 1
    mov byte [hkav_has_vid], 0
    mov byte [hkav_has_aud], 0
    mov byte [hkav_ac97_started], 0
    mov byte [hkav_first_vid], 0
    mov byte [h264_playing], 0
    mov byte [h264_live_mode], 0
    mov dword [hkav_vid_rd], 0
    mov dword [hkav_vid_wr], 0
    mov dword [hkav_vid_cnt], 0
    mov dword [hkav_pkt_state], 0
    mov dword [hkav_pkt_have], 0
    call ac97_stop_stream
    popad
    ret

; ----------------------------------------------------------------------------
; hkav_toggle_pause: pauses/resumes live A/V stream + AC'97 clock
; ----------------------------------------------------------------------------
hkav_toggle_pause:
    pushad
    cmp byte [hkav_active], 1
    jne .done
    cmp byte [hkav_paused], 1
    je .resume
    mov byte [hkav_paused], 1
    mov byte [media_state], MEDIA_PAUSED
    mov eax, [pit_ticks]
    mov [hkav_pause_tick], eax
    call ac97_stop_stream
    mov byte [gui_full_dirty], 1
    popad
    ret
.resume:
    mov byte [hkav_paused], 0
    mov byte [media_state], MEDIA_PLAYING
    mov eax, [pit_ticks]
    sub eax, [hkav_pause_tick]
    add [hkav_start_tick], eax
    cmp byte [hkav_has_aud], 1
    jne .r_d
    cmp byte [hkav_ac97_started], 1
    jne .r_d
    call ac97_start_stream
.r_d:
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; hkav_seek_abs / hkav_seek_rel: reopens live stream at new timestamp
; ----------------------------------------------------------------------------
hkav_seek_abs:
    pushad
    cmp byte [hkav_cur_share], 0
    je .done
    cmp byte [hkav_cur_path], 0
    je .done
    cmp eax, 0
    jge .lo_ok
    xor eax, eax
.lo_ok:
    mov ebx, [hkav_duration_sec]
    cmp ebx, 2
    jbe .go
    sub ebx, 2
    cmp eax, ebx
    jle .go
    mov eax, ebx
.go:
    mov esi, hkav_cur_share
    mov edx, hkav_cur_path
    mov bl, [hkav_audio_only]
    call hkav_open_stream
.done:
    popad
    ret

hkav_seek_rel:
    pushad
    mov ebx, eax                        ; signed delta_sec
    mov eax, [hkav_cur_ms]
    push edx
    xor edx, edx
    mov ecx, 1000
    div ecx
    pop edx
    add eax, [hkav_seek_sec]
    add eax, ebx
    call hkav_seek_abs
    popad
    ret

; ----------------------------------------------------------------------------
; hkav_open_smb_file: BL = audio_only(0/1) -> streams current SMB file
; ----------------------------------------------------------------------------
hkav_open_smb_file:
    push esi
    push edx
    push eax
    mov esi, smb_share
    mov edx, SMB_WORK_BUF + SMBW_PATH_REL
    xor eax, eax
    call hkav_open_stream
    pop eax
    pop edx
    pop esi
    ret

; Helper: append decimal u32 EAX at [EDI], advancing EDI past digits
hkav_append_dec:
    push eax
    push esi
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    pop eax
    ret

; ----------------------------------------------------------------------------
; hkav_open_stream: ESI=share, EDX=rel_path, EAX=start_sec, BL=audio_only(0/1)
;   Output: CF=1 on success (live stream running & pre-buffered)
; ----------------------------------------------------------------------------
hkav_open_stream:
    pushad
    mov [hkav_tmp_share], esi
    mov [hkav_tmp_path], edx
    mov [hkav_tmp_sec], eax
    mov [hkav_tmp_aonly], bl

    ; Stop prior streams and release SMB2 TCP socket cleanly
    call hkav_stop
    call ac97_stop_stream
    call h264_stop
    call smb_suspend_tcp

    ; Copy share & path (safe even if caller passed hkav_cur_share / hkav_cur_path!)
    mov esi, [hkav_tmp_share]
    cmp esi, hkav_cur_share
    je .cp_p
    mov edi, hkav_cur_share
    mov ecx, 46
.cs_l:
    lodsb
    mov [edi], al
    test al, al
    jz .cp_p
    inc edi
    dec ecx
    jnz .cs_l
    mov byte [edi], 0
.cp_p:
    mov esi, [hkav_tmp_path]
    cmp esi, hkav_cur_path
    je .cp_bn
    mov edi, hkav_cur_path
    mov ecx, 254
.cp_l:
    lodsb
    mov [edi], al
    test al, al
    jz .cp_bn
    inc edi
    dec ecx
    jnz .cp_l
    mov byte [edi], 0
.cp_bn:
    mov eax, [hkav_tmp_sec]
    mov [hkav_seek_sec], eax
    mov al, [hkav_tmp_aonly]
    mov [hkav_audio_only], al

    ; Set display track name to basename
    mov esi, hkav_cur_path
    mov edi, media_ext_track
    mov ecx, 90
    call hkav_copy_basename
    mov dword [media_track_ptr], media_ext_track

    ; Resolve host & connect TCP
    call hkav_resolve_host
    jnc .fail
    mov bx, [barn_port]
    call tcp_connect
    jnc .fail

    ; Build URL-encoded GET /stream?share=...&path=...&w=...&fps=...&t=...&mode=...
    mov edi, hkav_req_buf
    mov ebp, hkav_req_buf + 510
    mov esi, str_hkav_strm_req
    call sys_append_bounded
    mov esi, hkav_cur_share
    call hkav_url_encode
    mov esi, str_hkav_q_path
    call sys_append_bounded
    mov esi, hkav_cur_path
    call hkav_url_encode
    mov esi, str_hkav_q_w
    call sys_append_bounded
    mov eax, [barn_quality_w]
    call hkav_append_dec
    mov esi, str_hkav_q_fps
    call sys_append_bounded
    mov eax, [barn_fps]
    call hkav_append_dec
    mov esi, str_hkav_q_t
    call sys_append_bounded
    mov eax, [hkav_seek_sec]
    call hkav_append_dec
    mov esi, str_hkav_q_mode_av
    cmp byte [hkav_audio_only], 1
    jne .md_ok
    mov esi, str_hkav_q_mode_aud
.md_ok:
    call sys_append_bounded
    mov esi, [hkav_host_ptr]
    call sys_append_bounded
    mov esi, str_hkav_hdr_end
    call sys_append_bounded
    mov byte [edi], 0

    mov ecx, edi
    sub ecx, hkav_req_buf
    mov esi, hkav_req_buf
    call tcp_send
    jnc .cls_fail

    ; Read HTTP status + headers
.after_send:
    call hkav_read_http_hdr
    jnc .cls_fail

    ; Read exact 32-byte HKAV v1 header
    mov edi, hkav_hdr_buf
    mov ecx, 32
    mov edx, 500
    call tcp_recv_exact
    jnc .cls_fail

    cmp dword [hkav_hdr_buf + 0], "HKAV"
    jne .cls_fail
    cmp word [hkav_hdr_buf + 4], 1
    jne .cls_fail

    movzx eax, word [hkav_hdr_buf + 6]  ; flags (bit0=vid, bit1=aud)
    test al, 1
    setnz [hkav_has_vid]
    test al, 2
    setnz [hkav_has_aud]
    mov eax, [hkav_hdr_buf + 28]
    mov [hkav_duration_sec], eax

    ; Initialize video decoder if stream has video
    cmp byte [hkav_has_vid], 1
    jne .no_vid
    mov eax, [hkav_hdr_buf + 8]         ; out_w
    mov ebx, [hkav_hdr_buf + 12]        ; out_h
    mov ecx, [hkav_hdr_buf + 16]        ; fps
    call h264_live_init
    jmp .init_aud
.no_vid:
    mov byte [h264_active], 0
    mov byte [h264_live_mode], 0

.init_aud:
    mov dword [audio_total_frames], 0
    mov dword [audio_play_frame], 0
    mov dword [audio_pcm_wr_frame], 0
    mov byte [audio_mp3_stream], 0
    mov byte [audio_mp3_eof], 1
    mov byte [audio_loop], 0
    mov dword [audio_resamp_frac], 0
    mov dword [audio_resamp_step], 0x00010000
    cmp byte [hkav_has_aud], 1
    jne .init_rings
    mov esi, HKAV_MP3_BUF
    call mp3_stream_reset
    mov dword [audio_codec], CODEC_MP3
    mov eax, [hkav_hdr_buf + 20]        ; audio_rate (44100)
    test eax, eax
    jnz .ar_ok
    mov eax, 44100
.ar_ok:
    mov [audio_src_rate], eax
    mov eax, [hkav_hdr_buf + 24]        ; audio_ch (2)
    test eax, eax
    jnz .ac_ok
    mov eax, 2
.ac_ok:
    mov [audio_src_ch], eax
    mov eax, [audio_src_rate]
    call ac97_set_rate
    call audio_update_resamp

.init_rings:
    mov dword [hkav_vid_rd], 0
    mov dword [hkav_vid_wr], 0
    mov dword [hkav_vid_cnt], 0
    mov dword [hkav_pkt_state], 0
    mov dword [hkav_pkt_have], 0
    mov dword [hkav_cur_ms], 0
    mov byte [hkav_eof], 0
    mov byte [hkav_ac97_started], 0
    mov byte [hkav_first_vid], 0
    mov byte [hkav_active], 1
    mov byte [hkav_playing], 1
    mov byte [hkav_paused], 0
    mov eax, [pit_ticks]
    mov [hkav_start_tick], eax
    mov byte [media_state], MEDIA_PLAYING
    mov dword [media_status_ptr], str_hkav_st_live

    ; Pre-buffer up to 150 ticks (1.5 s) so first frame & audio start immediately
    mov ebp, [pit_ticks]
    add ebp, 150
.pre_l:
    call ac97_poll
    call hkav_poll
    cmp byte [hkav_eof], 1
    je .pre_done
    cmp byte [hkav_has_vid], 1
    jne .pre_chk_a
    cmp byte [hkav_first_vid], 1
    jne .pre_wait
.pre_chk_a:
    cmp byte [hkav_has_aud], 1
    jne .pre_done
    cmp byte [hkav_ac97_started], 1
    je .pre_done
.pre_wait:
    cmp [pit_ticks], ebp
    jae .pre_done
    hlt
    jmp .pre_l
.pre_done:
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret

.cls_fail:
    call tcp_close
.fail:
    mov byte [hkav_active], 0
    mov byte [hkav_playing], 0
    mov byte [hkav_eof], 1
    mov byte [h264_active], 0
    mov byte [h264_live_mode], 0
    mov dword [media_status_ptr], str_hkav_st_err
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; hkav_open_url: ESI = http:// URL, EDX = title_or_null -> CF=1 on success
; ----------------------------------------------------------------------------
hkav_open_url:
    pushad
    push edx
    push esi
    call hkav_stop
    call ac97_stop_stream
    call h264_stop
    call smb_suspend_tcp

    mov byte [hkav_cur_share], 0
    mov byte [hkav_cur_path], 0
    mov byte [hkav_meta_buf], 0
    mov dword [hkav_seek_sec], 0
    mov byte [hkav_audio_only], 1

    pop esi
    pop edx
    test edx, edx
    jz .u_parse
    push esi
    mov esi, edx
    mov edi, media_ext_track
    mov ecx, 89
    call sys_copy_bounded
    mov dword [media_track_ptr], media_ext_track
    pop esi
.u_parse:
    mov edi, PKW_URL
    mov ecx, 511
    call sys_copy_bounded
    call pkg_parse_url
    jnc .u_fail
    cmp byte [http_req_use_tls], 0
    jne .u_fail

    mov esi, PKW_HOST
    mov [hkav_host_ptr], esi
    call net_parse_ipv4
    jc .u_ip
    call net_dns_resolve
    jnc .u_fail
.u_ip:
    mov bx, [http_req_port]
    call tcp_connect
    jnc .u_fail

    mov edi, hkav_req_buf
    mov ebp, hkav_req_buf + 510
    mov esi, str_hkav_get_p
    call sys_append_bounded
    mov esi, PKW_PATH
    call sys_append_bounded
    mov esi, str_hkav_http10
    call sys_append_bounded
    mov esi, PKW_HOST
    call sys_append_bounded
    mov esi, str_hkav_hdr_end
    call sys_append_bounded
    mov byte [edi], 0

    mov ecx, edi
    sub ecx, hkav_req_buf
    mov esi, hkav_req_buf
    call tcp_send
    jnc .u_cls
    jmp hkav_open_stream.after_send
.u_cls:
    call tcp_close
.u_fail:
    mov byte [hkav_active], 0
    mov byte [hkav_playing], 0
    mov byte [hkav_eof], 1
    mov dword [media_status_ptr], str_hkav_st_err
    popad
    clc
    ret

; Internal: compact HKAV_MP3_BUF so unread bytes start at offset 0
hkav_mp3_compact:
    pushad
    mov eax, [mp3_buf_pos]
    sub eax, HKAV_MP3_BUF
    test eax, eax
    jle .done
    mov ecx, [mp3_buf_end]
    sub ecx, [mp3_buf_pos]
    jbe .empty
    mov esi, [mp3_buf_pos]
    mov edi, HKAV_MP3_BUF
    push ecx
    rep movsb
    pop ecx
    mov dword [mp3_buf_pos], HKAV_MP3_BUF
    lea eax, [HKAV_MP3_BUF + ecx]
    mov [mp3_buf_end], eax
    mov [mp3_buf_len], ecx
    jmp .done
.empty:
    mov dword [mp3_buf_pos], HKAV_MP3_BUF
    mov dword [mp3_buf_end], HKAV_MP3_BUF
    mov dword [mp3_buf_len], 0
.done:
    popad
    ret

; Internal: copy available bytes from TCP_RX_BUF into [EDI], max ECX -> EAX copied
hkav_rx_take:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    mov eax, [tcp_rx_len]
    sub eax, [tcp_rx_pos]
    test eax, eax
    jz .zero
    cmp eax, ecx
    jbe .ok
    mov eax, ecx
.ok:
    mov esi, TCP_RX_BUF
    add esi, [tcp_rx_pos]
    push eax
    mov ecx, eax
    rep movsb
    pop eax
    add [tcp_rx_pos], eax
    mov edx, [tcp_rx_pos]
    cmp edx, [tcp_rx_len]
    jne .done
    mov dword [tcp_rx_pos], 0
    mov dword [tcp_rx_len], 0
    jmp .done
.zero:
    xor eax, eax
.done:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; hkav_poll: non-blocking 4-phase live A/V pump called from main_loop
; ----------------------------------------------------------------------------
hkav_poll:
    cmp byte [hkav_active], 1
    je .chk_pause
    ret
.chk_pause:
    cmp byte [hkav_paused], 0
    je .run
    ret
.run:
    pushad

    ; --- Phase 1: Drain up to 16 packets from TCP_RX_BUF with backpressure ---
    cmp byte [hkav_eof], 1
    je .phase2
    call tcp_poll_rx
    mov ebp, 16
.p1_loop:
    test ebp, ebp
    jz .phase2
    cmp dword [hkav_vid_cnt], 96
    jae .phase2
    mov eax, [mp3_buf_end]
    sub eax, [mp3_buf_pos]
    cmp eax, 196608                     ; 192 KB MP3 queue cap
    jae .phase2

    cmp dword [hkav_pkt_state], 0
    jne .p1_pay
    ; Reading 12-byte packet header
    mov edi, hkav_pkt_hdr
    add edi, [hkav_pkt_have]
    mov ecx, 12
    sub ecx, [hkav_pkt_have]
    call hkav_rx_take
    add [hkav_pkt_have], eax
    cmp dword [hkav_pkt_have], 12
    jb .p1_chk_eof
    mov dword [hkav_pkt_state], 1
    mov dword [hkav_pkt_have], 0
    mov eax, [hkav_pkt_hdr + 8]         ; payload len
    cmp eax, HKAV_PKT_CAP
    jbe .p1_len_ok
    mov byte [hkav_eof], 1              ; corrupt/oversized packet -> abort cleanly
    jmp .phase2
.p1_len_ok:
    mov [hkav_pkt_need], eax
    test eax, eax
    jz .p1_dispatch

.p1_pay:
    mov edi, HKAV_PKT_BUF
    add edi, [hkav_pkt_have]
    mov ecx, [hkav_pkt_need]
    sub ecx, [hkav_pkt_have]
    call hkav_rx_take
    add [hkav_pkt_have], eax
    mov eax, [hkav_pkt_have]
    cmp eax, [hkav_pkt_need]
    jb .p1_chk_eof

.p1_dispatch:
    mov dword [hkav_pkt_state], 0
    mov dword [hkav_pkt_have], 0
    movzx eax, byte [hkav_pkt_hdr + 0]  ; pkt_type
    cmp eax, HKAV_PKT_VIDEO
    je .disp_vid
    cmp eax, HKAV_PKT_AUDIO
    je .disp_aud
    cmp eax, HKAV_PKT_META
    je .disp_meta
    cmp eax, HKAV_PKT_EOF
    jne .p1_nx
    mov byte [hkav_eof], 1
    jmp .phase2

.disp_meta:
    mov ecx, [hkav_pkt_need]
    cmp ecx, 255
    jbe .dm_len
    mov ecx, 255
.dm_len:
    mov esi, HKAV_PKT_BUF
    mov edi, hkav_meta_buf
    rep movsb
    mov byte [edi], 0
    ; Copy title prefix before first '\t' into media_ext_track
    mov esi, hkav_meta_buf
    mov edi, media_ext_track
    mov ecx, 89
.dm_t:
    test ecx, ecx
    jz .dm_td
    lodsb
    test al, al
    jz .dm_td
    cmp al, 9
    je .dm_td
    stosb
    dec ecx
    jmp .dm_t
.dm_td:
    mov byte [edi], 0
    mov dword [media_track_ptr], media_ext_track
    mov byte [gui_full_dirty], 1
    jmp .p1_nx

.disp_vid:
    mov eax, [hkav_pkt_need]
    cmp eax, HKAV_VID_SLOT_SZ
    ja .p1_nx
    cmp dword [hkav_vid_cnt], HKAV_VID_SLOTS
    jae .p1_nx
    mov ebx, [hkav_vid_wr]
    ; Copy NAL payload to HKAV_VID_DATA + ebx * 65536
    mov edi, ebx
    shl edi, 16
    add edi, HKAV_VID_DATA
    mov esi, HKAV_PKT_BUF
    mov ecx, eax
    rep movsb
    ; Write meta descriptor
    shl ebx, 4
    add ebx, HKAV_VID_META
    mov [ebx + 0], eax                  ; len
    mov eax, [hkav_pkt_hdr + 4]
    mov [ebx + 4], eax                  ; pts_ms
    movzx eax, byte [hkav_pkt_hdr + 1]
    mov [ebx + 8], eax                  ; flags
    mov dword [ebx + 12], 0
    inc dword [hkav_vid_wr]
    and dword [hkav_vid_wr], HKAV_VID_MASK
    inc dword [hkav_vid_cnt]
    jmp .p1_nx

.disp_aud:
    mov eax, [hkav_pkt_need]
    test eax, eax
    jz .p1_nx
    ; Ensure room at tail of HKAV_MP3_BUF
    mov ebx, [mp3_buf_end]
    sub ebx, HKAV_MP3_BUF
    add ebx, eax
    cmp ebx, HKAV_MP3_CAP
    jbe .aud_fit
    call hkav_mp3_compact
    mov ebx, [mp3_buf_end]
    sub ebx, HKAV_MP3_BUF
    add ebx, eax
    cmp ebx, HKAV_MP3_CAP
    ja .p1_nx                           ; drop only if queue completely full
.aud_fit:
    mov esi, HKAV_PKT_BUF
    mov edi, [mp3_buf_end]
    mov ecx, eax
    rep movsb
    add [mp3_buf_end], eax
    mov eax, [mp3_buf_end]
    sub eax, [mp3_buf_pos]
    mov [mp3_buf_len], eax
.p1_nx:
    dec ebp
    jmp .p1_loop

.p1_chk_eof:
    cmp byte [tcp_eof], 1
    jne .phase2
    mov byte [hkav_eof], 1

    ; --- Phase 2: Decode up to 6 queued MP3 frames into MEDIA_PCM_BUF ---
.phase2:
    cmp byte [hkav_has_aud], 1
    jne .phase3
    mov ebp, 6
.p2_l:
    test ebp, ebp
    jz .p2_start_chk
    mov eax, [audio_pcm_wr_frame]
    sub eax, [audio_play_frame]
    cmp eax, 88200                      ; ~2.0 s PCM cushion max
    jae .p2_start_chk
    mov eax, [mp3_buf_end]
    sub eax, [mp3_buf_pos]
    cmp eax, 1600                       ; need safe full MP3 frame unless EOF
    jae .p2_dec
    cmp byte [hkav_eof], 1
    jne .p2_start_chk
    cmp eax, 64
    jb .p2_start_chk
.p2_dec:
    call mp3_decode_frame
    jnc .p2_start_chk
    mov ecx, [mp3_frame_samples]
    call audio_mp3_write_ring
    dec ebp
    jmp .p2_l

.p2_start_chk:
    cmp byte [hkav_ac97_started], 1
    je .phase3
    cmp dword [audio_pcm_wr_frame], 22050   ; 0.5 s pre-buffer
    jae .p2_go
    cmp byte [hkav_eof], 1
    jne .phase3
    cmp dword [audio_pcm_wr_frame], 0
    je .phase3
.p2_go:
    mov byte [hkav_ac97_started], 1
    call ac97_start_stream

    ; --- Phase 3: Compute A/V sync clock & decode up to 2 video slices ---
.phase3:
    ; Compute clock_ms in EAX
    cmp byte [hkav_has_aud], 1
    jne .clk_pit
    cmp byte [ac97_present], 1
    je .clk_aud_ok
    cmp byte [ac97_ext_sink], 1
    jne .clk_pit
.clk_aud_ok:
    cmp byte [hkav_ac97_started], 1
    jne .clk_pit
    mov eax, [audio_play_frame]
    mov ecx, 1000
    mul ecx
    mov ecx, [audio_src_rate]
    test ecx, ecx
    jnz .clk_div
    mov ecx, 44100
.clk_div:
    div ecx
    jmp .clk_ok
.clk_pit:
    mov eax, [pit_ticks]
    sub eax, [hkav_start_tick]
    imul eax, 10
.clk_ok:
    mov [hkav_cur_ms], eax

    cmp byte [hkav_has_vid], 1
    jne .phase4
    mov ebp, 2                          ; max 2 video slices per tick
.p3_l:
    test ebp, ebp
    jz .phase4
    cmp dword [hkav_vid_cnt], 0
    je .phase4
    mov ebx, [hkav_vid_rd]
    mov esi, ebx
    shl esi, 16
    add esi, HKAV_VID_DATA
    mov edi, ebx
    shl edi, 4
    add edi, HKAV_VID_META
    mov ecx, [edi + 0]                  ; len
    mov edx, [edi + 4]                  ; pts_ms

    ; Always dispatch SPS/PPS immediately regardless of clock
    test ecx, ecx
    jz .p3_pop
    mov al, [esi]
    and al, 0x1F
    cmp al, 7
    je .p3_cfg
    cmp al, 8
    je .p3_cfg

    ; Wait for PTS if first frame already shown
    cmp byte [hkav_first_vid], 0
    je .p3_slice
    cmp [hkav_cur_ms], edx
    jb .phase4

.p3_slice:
    ; Skip YUV->RGB32 if >250ms behind and another frame is queued
    mov bl, 1
    cmp dword [hkav_vid_cnt], 1
    jbe .p3_go
    mov eax, edx
    add eax, 250
    cmp [hkav_cur_ms], eax
    jbe .p3_go
    xor bl, bl
.p3_go:
    call h264_live_decode_nal
    jnc .p3_pop
    mov byte [hkav_first_vid], 1
    test bl, bl
    jz .p3_pop
    mov byte [gui_full_dirty], 1
    dec ebp
    jmp .p3_pop
.p3_cfg:
    xor bl, bl
    call h264_live_decode_nal
.p3_pop:
    inc dword [hkav_vid_rd]
    and dword [hkav_vid_rd], HKAV_VID_MASK
    dec dword [hkav_vid_cnt]
    jmp .p3_l

    ; --- Phase 4: Clean EOF detection ---
.phase4:
    cmp byte [hkav_eof], 1
    jne .done
    cmp dword [hkav_vid_cnt], 0
    jne .done
    cmp byte [hkav_has_aud], 1
    jne .do_eof
    cmp byte [ac97_playing], 1
    je .done
.do_eof:
    call hkav_stop
    mov byte [media_state], MEDIA_STOPPED
    mov dword [media_status_ptr], str_md_st_eof
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; State & Strings
; ----------------------------------------------------------------------------
hkav_active:        db 0
hkav_playing:       db 0
hkav_paused:        db 0
hkav_eof:           db 1
hkav_has_vid:       db 0
hkav_has_aud:       db 0
hkav_audio_only:    db 0
hkav_ac97_started:  db 0
hkav_first_vid:     db 0
hkav_tmp_aonly:     db 0

barn_port:          dw 8095
barn_quality_w:     dd 320
barn_fps:           dd 15
hkav_host_ptr:      dd barn_host
hkav_tmp_share:     dd 0
hkav_tmp_path:      dd 0
hkav_tmp_sec:       dd 0
hkav_duration_sec:  dd 0
hkav_seek_sec:      dd 0
hkav_cur_ms:        dd 0
hkav_start_tick:    dd 0
hkav_pause_tick:    dd 0
hkav_vid_rd:        dd 0
hkav_vid_wr:        dd 0
hkav_vid_cnt:       dd 0
hkav_pkt_state:     dd 0
hkav_pkt_have:      dd 0
hkav_pkt_need:      dd 0
hkav_pkt_hdr:       times 12 db 0
hkav_hdr_buf:       times 32 db 0
hkav_hex_tab:       db "0123456789ABCDEF"

str_hkav_ping_req:  db "GET /ping HTTP/1.0", 13, 10, "Host: ", 0
str_hkav_shares_req: db "GET /shares HTTP/1.0", 13, 10, "Host: ", 0
str_hkav_browse_req: db "GET /browse?share=", 0
str_hkav_strm_req:  db "GET /stream?share=", 0
str_hkav_get_p:     db "GET ", 0
str_hkav_q_path:    db "&path=", 0
str_hkav_q_w:       db "&w=", 0
str_hkav_q_fps:     db "&fps=", 0
str_hkav_q_t:       db "&t=", 0
str_hkav_q_mode_av: db "&mode=av HTTP/1.0", 13, 10, "Host: ", 0
str_hkav_q_mode_aud: db "&mode=audio HTTP/1.0", 13, 10, "Host: ", 0
str_hkav_http10:    db " HTTP/1.0", 13, 10, "Host: ", 0
str_hkav_hdr_end:   db 13, 10, "Connection: close", 13, 10, 13, 10, 0
str_hkav_200:       db " 200", 0
str_hkav_ping_ok:   db "BARNMEDIA OK", 0
str_hkav_empty:     db "(empty)", 0
str_hkav_st_live:   db "Streaming live from Barnmedia...", 0
str_hkav_st_err:    db "Barnmedia stream failed.", 0
