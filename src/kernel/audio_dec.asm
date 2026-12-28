; ============================================================================
; HackOS 95 - Unified Pure-Assembly Audio Decoders (v0.13)
; ============================================================================
; Supports 5 audio formats (auto-detected by magic/header):
;   1. WAV PCM (8-bit unsigned / 16-bit signed, mono/stereo)
;   2. WAV IMA-ADPCM (fmt=0x0011, 4:1 compression)
;   3. QOA ("qoaf", Quite OK Audio, 4-tap LMS predictor)
;   4. ProTracker MOD ("M.K." / "4CHN" / "FLT4", 4-channel chiptune tracker)
;   5. MP3 (MPEG-1 Layer III, via src/kernel/mp3.asm)
;
; Output buffer: MEDIA_PCM_BUF (0x02800000, 16 MB circular stereo PCM ring)
; ============================================================================

CODEC_NONE      equ 0
CODEC_WAV       equ 1
CODEC_ADPCM     equ 2
CODEC_QOA       equ 3
CODEC_MOD       equ 4
CODEC_MP3       equ 5
CODEC_AIFF      equ 6

; ----------------------------------------------------------------------------
; audio_probe_mem: content-first container/codec probe (never fooled by ext!)
;   Input:  ESI = buffer, ECX = byte length
;   Output: CF=1, EAX = CODEC_WAV..CODEC_AIFF on playable match
;           CF=0, EAX = 0 and [audio_err_ptr] = diagnostic string otherwise
; ----------------------------------------------------------------------------
audio_probe_mem:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    mov dword [audio_err_ptr], str_ae_unk
    cmp ecx, 12
    jb .no

    ; 1. Explicit unsupported container signatures (checked BEFORE MP3 scan
    ;    to prevent random 0xFF 0xFB sync bytes from causing white noise!)
    mov eax, [esi + 0]
    cmp eax, "fLaC"
    jne .u_ogg
    mov dword [audio_err_ptr], str_ae_flac
    jmp .no
.u_ogg:
    cmp eax, "OggS"
    jne .u_m4a
    mov dword [audio_err_ptr], str_ae_ogg
    jmp .no
.u_m4a:
    cmp dword [esi + 4], "ftyp"
    jne .u_wma
    mov dword [audio_err_ptr], str_ae_m4a
    jmp .no
.u_wma:
    cmp eax, 0x75B22630
    jne .chk_riff
    mov dword [audio_err_ptr], str_ae_wma
    jmp .no

.chk_riff:
    ; 2. "RIFF" ... "WAVE" -> walk chunks to inspect fmt tag
    cmp eax, "RIFF"
    jne .chk_aiff
    cmp dword [esi + 8], "WAVE"
    jne .chk_aiff
    lea edx, [esi + ecx]                ; buffer end
    add esi, 12
.wf_loop:
    lea eax, [esi + 8]
    cmp eax, edx
    ja .wf_bad
    mov ebx, [esi + 0]                  ; chunk id
    mov ecx, [esi + 4]                  ; chunk size
    add esi, 8
    cmp ebx, "fmt "
    je .wf_fmt
    add esi, ecx
    test ecx, 1
    jz .wf_loop
    inc esi
    jmp .wf_loop
.wf_fmt:
    cmp ecx, 16
    jb .wf_bad
    movzx eax, word [esi + 0]           ; wFormatTag
    cmp ax, 0xFFFE                      ; WAVE_FORMAT_EXTENSIBLE
    jne .wf_tag
    cmp ecx, 40
    jb .wf_tag
    movzx eax, word [esi + 24]          ; SubFormat GUID first 16 bits
.wf_tag:
    cmp ax, 1                           ; PCM 8/16/24/32-bit
    je .ret_wav
    cmp ax, 3                           ; IEEE Float 32-bit
    je .ret_wav
    cmp ax, 0x0011                      ; IMA-ADPCM
    je .ret_adpcm
    cmp ax, 0x0055                      ; MP3-in-WAV
    je .ret_mp3
.wf_bad:
    mov dword [audio_err_ptr], str_ae_wavfmt
    jmp .no

.chk_aiff:
    ; 3. "FORM" ... "AIFF" (uncompressed) or "AIFC" (unsupported compressed)
    cmp dword [esi + 0], "FORM"
    jne .chk_qoa
    cmp dword [esi + 8], "AIFF"
    je .ret_aiff
    cmp dword [esi + 8], "AIFC"
    jne .chk_qoa
    mov dword [audio_err_ptr], str_ae_aiff
    jmp .no

.chk_qoa:
    ; 4. "qoaf" (Quite OK Audio)
    cmp dword [esi + 0], "qoaf"
    je .ret_qoa

    ; 5. ProTracker MOD signature at offset 1080
    cmp ecx, 1084
    jb .chk_mp3
    mov eax, [esi + 1080]
    cmp eax, "M.K."
    je .ret_mod
    cmp eax, "M!K!"
    je .ret_mod
    cmp eax, "4CHN"
    je .ret_mod
    cmp eax, "FLT4"
    je .ret_mod

.chk_mp3:
    ; 6. ID3v2 header -> accept immediately (allows 4KB SMB pre-flight with cover art)
    cmp byte [esi + 0], 'I'
    jne .mp3_sync
    cmp byte [esi + 1], 'D'
    jne .mp3_sync
    cmp byte [esi + 2], '3'
    je .ret_mp3
.mp3_sync:
    call mp3_open
    jc .ret_mp3
    cmp byte [mp3_saw_other_mpeg], 1
    jne .no
    mov dword [audio_err_ptr], str_ae_mpeg2
.no:
    xor eax, eax
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret
.ret_wav:
    mov eax, CODEC_WAV
    jmp .yes
.ret_adpcm:
    mov eax, CODEC_ADPCM
    jmp .yes
.ret_qoa:
    mov eax, CODEC_QOA
    jmp .yes
.ret_mod:
    mov eax, CODEC_MOD
    jmp .yes
.ret_mp3:
    mov eax, CODEC_MP3
    jmp .yes
.ret_aiff:
    mov eax, CODEC_AIFF
.yes:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret

; Internal: write ECX stereo frames from MP3_PCM_OUT into circular MEDIA_PCM_BUF
audio_mp3_write_ring:
    pushad
    test ecx, ecx
    jz .done
    mov ebx, ecx                        ; total frames to write
    mov eax, [audio_pcm_wr_frame]
    and eax, MEDIA_PCM_MASK             ; ridx in 0..MEDIA_PCM_FRAMES-1
    mov edx, MEDIA_PCM_FRAMES
    sub edx, eax                        ; space until ring wrap
    cmp edx, ebx
    jbe .w1
    mov edx, ebx                        ; first = min(ECX, FRAMES - ridx)
.w1:
    mov esi, MP3_PCM_OUT
    lea edi, [MEDIA_PCM_BUF + eax*4]
    mov ecx, edx
    rep movsd
    mov ecx, ebx
    sub ecx, edx                        ; rem = total - first
    jz .adv
    mov edi, MEDIA_PCM_BUF
    rep movsd
.adv:
    add [audio_pcm_wr_frame], ebx
    mov eax, [audio_pcm_wr_frame]
    mov [audio_total_frames], eax
.done:
    popad
    ret

; Internal: decode raw MP3 stream ESI (len ECX) into circular MEDIA_PCM_BUF
;   Pre-decodes up to 160 frames (~4.1 s); shorter clips finish linearly!
audio_decode_mp3_buf:
    pushad
    mov [aud_mp3_ptr], esi
    mov [aud_mp3_len], ecx
    call mp3_open
    jnc .fail
    mov dword [audio_codec], CODEC_MP3
    mov eax, [mp3_rate]
    mov [audio_src_rate], eax
    mov eax, [mp3_channels]
    mov [audio_src_ch], eax
    mov dword [audio_pcm_wr_frame], 0
    mov dword [audio_total_frames], 0
    mov byte [audio_mp3_eof], 0
    mov byte [audio_mp3_stream], 1
    mov ebp, 160                        ; pre-decode up to 160 frames (~4.1 s)
.fl:
    test ebp, ebp
    jz .done
    call mp3_decode_frame
    jnc .hit_eof
    mov ecx, [mp3_frame_samples]
    call audio_mp3_write_ring
    dec ebp
    jmp .fl
.hit_eof:
    mov byte [audio_mp3_eof], 1
    mov byte [audio_mp3_stream], 0
.done:
    cmp dword [audio_pcm_wr_frame], 0
    je .fail
    popad
    stc
    ret
.fail:
    mov byte [audio_mp3_stream], 0
    mov byte [audio_mp3_eof], 1
    popad
    clc
    ret

; audio_mp3_pump: decode ahead on-demand into circular MEDIA_PCM_BUF
;   Input: EAX = min_ahead_frames, EDX = max_mp3_frames (0 = unlimited)
audio_mp3_pump:
    pushad
    cmp byte [audio_mp3_stream], 1
    jne .done
    cmp byte [audio_mp3_eof], 1
    je .done
    mov ebx, eax                        ; min_ahead
    mov ebp, edx                        ; max_mp3_frames
.pl:
    mov eax, [audio_pcm_wr_frame]
    sub eax, [audio_play_frame]
    cmp eax, ebx
    jae .done
    cmp eax, MEDIA_PCM_FRAMES - 4096
    jae .done
    call mp3_decode_frame
    jnc .eof
    mov ecx, [mp3_frame_samples]
    call audio_mp3_write_ring
    test ebp, ebp
    jz .pl
    dec ebp
    jnz .pl
    jmp .done
.eof:
    mov byte [audio_mp3_eof], 1
.done:
    popad
    ret

; audio_rewind: resets playback position (re-opens streaming MP3 if needed)
audio_rewind:
    pushad
    cmp dword [audio_codec], CODEC_MP3
    jne .rst
    cmp byte [audio_mp3_stream], 1
    je .reopen
    cmp dword [audio_pcm_wr_frame], MEDIA_PCM_FRAMES
    jbe .rst
.reopen:
    mov esi, [aud_mp3_ptr]
    mov ecx, [aud_mp3_len]
    test esi, esi
    jz .rst
    test ecx, ecx
    jz .rst
    call audio_decode_mp3_buf
.rst:
    mov dword [audio_play_frame], 0
    mov dword [audio_resamp_frac], 0
    popad
    ret

; ----------------------------------------------------------------------------
; audio_open_mem: auto-detects (or honors audio_forced_codec) & decodes ESI/ECX
;   Output: CF=1 on success, audio_total_frames / audio_codec / audio_src_rate
;           CF=0 on failure with [audio_err_ptr] pointing at diagnostic string
; ----------------------------------------------------------------------------
audio_open_mem:
    pushad
    mov [aud_in_ptr], esi
    mov [aud_in_len], ecx
    mov dword [audio_codec], CODEC_NONE
    mov dword [audio_src_rate], 48000
    mov dword [audio_src_ch], 2
    mov dword [audio_total_frames], 0
    mov dword [audio_play_frame], 0
    mov dword [audio_pcm_wr_frame], 0
    mov byte [audio_mp3_stream], 0
    mov byte [audio_mp3_eof], 1
    mov dword [audio_resamp_frac], 0
    mov dword [audio_resamp_step], 0x00010000
    mov byte [audio_loop], 0
    mov dword [audio_err_ptr], str_ae_unk

    cmp ecx, 12
    jb .fail

    mov eax, [audio_forced_codec]
    test eax, eax
    jnz .dispatch
    call audio_probe_mem
    jnc .fail

.dispatch:
    cmp eax, CODEC_WAV
    je .do_wav
    cmp eax, CODEC_ADPCM
    je .do_wav
    cmp eax, CODEC_AIFF
    je .do_aiff
    cmp eax, CODEC_QOA
    je .do_qoa
    cmp eax, CODEC_MOD
    je .do_mod
    cmp eax, CODEC_MP3
    je .do_mp3
    jmp .fail

.do_wav:
    call wav_decode_mem
    jc .ok
    jmp .dec_fail
.do_aiff:
    call aiff_decode_mem
    jc .ok
    jmp .dec_fail
.do_qoa:
    call qoa_decode_mem
    jc .ok
    jmp .dec_fail
.do_mod:
    call mod_decode_mem
    jc .ok
    jmp .dec_fail
.do_mp3:
    ; Handle MP3-in-WAV wrapper (RIFF....WAVE fmt=0x0055) via wav_decode_mem
    cmp dword [esi + 0], "RIFF"
    jne .raw_mp3
    cmp dword [esi + 8], "WAVE"
    jne .raw_mp3
    call wav_decode_mem
    jc .ok
    jmp .dec_fail
.raw_mp3:
    call audio_decode_mp3_buf
    jc .ok

.dec_fail:
    cmp dword [audio_err_ptr], str_ae_unk
    jne .fail
    mov dword [audio_err_ptr], str_ae_dec
.fail:
    popad
    clc
    ret

.ok:
    ; Update AC'97 hardware rate if supported, then compute 16.16 resample step
    mov eax, [audio_src_rate]
    call ac97_set_rate
    call audio_update_resamp
    popad
    stc
    ret

; audio_update_resamp: recomputes 16.16 resample step from audio_src_rate & ac97_hw_rate
audio_update_resamp:
    pushad
    mov ecx, [ac97_hw_rate]
    test ecx, ecx
    jz .step_1
    mov eax, [audio_src_rate]
    cmp eax, ecx
    je .step_1
    mov edx, eax
    shl eax, 16
    shr edx, 16
    cmp edx, ecx
    jae .step_1
    div ecx
    test eax, eax
    jnz .step_st
.step_1:
    mov eax, 0x00010000
.step_st:
    mov [audio_resamp_step], eax
    mov dword [audio_resamp_frac], 0
    popad
    ret

; ----------------------------------------------------------------------------
; media_fill_dma_buf: called by ac97.asm to fill EDI with ECX stereo frames
;   Output: CF=1 if filled, CF=0 at EOF
; ----------------------------------------------------------------------------
media_fill_dma_buf:
    pushad
    cmp byte [audio_mp3_stream], 1
    jne .no_pump
    cmp byte [audio_mp3_eof], 0
    jne .no_pump
    mov eax, 8192
    mov edx, 8
    call audio_mp3_pump
.no_pump:
    mov eax, [audio_total_frames]
    test eax, eax
    jz .eof

    mov ebx, [audio_play_frame]
    cmp ebx, eax
    jb .copy
    ; Live HKAV stream jitter guard: output silence without advancing play_frame
    cmp byte [hkav_active], 1
    jne .not_hkav_und
    cmp byte [hkav_eof], 0
    jne .not_hkav_und
    xor eax, eax
    rep stosd
    popad
    stc
    ret
.not_hkav_und:
    cmp byte [audio_loop], 1
    jne .eof
    call audio_rewind
    mov ebx, [audio_play_frame]
    mov dword [audio_resamp_frac], 0

.copy:
    ; Zero destination first (handles short tail cleanly)
    push edi
    push ecx
    xor eax, eax
    rep stosd
    pop ecx
    pop edi

    ; Fast direct copy when source rate matches AC'97 hardware rate (1:1)
    cmp dword [audio_resamp_step], 0x00010000
    jne .resample

    ; frames_to_copy = min(ECX, total_frames - play_frame)
    mov edx, [audio_total_frames]
    sub edx, ebx
    cmp edx, ecx
    jbe .cnt_ok
    mov edx, ecx
.cnt_ok:
    push edi
    push edx
    mov eax, ebx
    and eax, MEDIA_PCM_MASK             ; ridx in 0..MEDIA_PCM_FRAMES-1
    mov ecx, MEDIA_PCM_FRAMES
    sub ecx, eax                        ; frames before ring wrap
    cmp ecx, edx
    jbe .cp_split
    mov ecx, edx
.cp_split:
    lea esi, [MEDIA_PCM_BUF + eax*4]
    push ecx
    rep movsd
    pop eax                             ; first chunk copied
    mov ecx, edx
    sub ecx, eax                        ; remaining after wrap
    jz .cp_done
    mov esi, MEDIA_PCM_BUF
    rep movsd
.cp_done:
    pop edx
    pop edi
    add [audio_play_frame], edx
    jmp .vis_snap

.resample:
    ; Live 16.16 fixed-point linear-interpolation resampler
    push edi
    mov esi, ecx                        ; output frames remaining
.rs_l:
    test esi, esi
    jz .rs_done
    mov ebx, [audio_play_frame]
    cmp ebx, [audio_total_frames]
    jb .rs_ok
    cmp byte [audio_loop], 1
    jne .rs_done
    call audio_rewind
    mov ebx, [audio_play_frame]
    mov dword [audio_resamp_frac], 0
.rs_ok:
    lea edx, [ebx + 1]
    cmp edx, [audio_total_frames]
    jb .rs_n1
    mov edx, ebx
.rs_n1:
    and ebx, MEDIA_PCM_MASK
    and edx, MEDIA_PCM_MASK
    push esi
    ; Left channel: s0 + (((s1 - s0) * frac) >> 16)
    movsx eax, word [MEDIA_PCM_BUF + ebx*4 + 0]
    movsx ecx, word [MEDIA_PCM_BUF + edx*4 + 0]
    sub ecx, eax
    imul ecx, [audio_resamp_frac]
    sar ecx, 16
    add eax, ecx
    mov [edi + 0], ax
    ; Right channel
    movsx eax, word [MEDIA_PCM_BUF + ebx*4 + 2]
    movsx ecx, word [MEDIA_PCM_BUF + edx*4 + 2]
    sub ecx, eax
    imul ecx, [audio_resamp_frac]
    sar ecx, 16
    add eax, ecx
    mov [edi + 2], ax
    add edi, 4
    ; Advance 16.16 phase accumulator
    mov eax, [audio_resamp_frac]
    add eax, [audio_resamp_step]
    mov ecx, eax
    and ecx, 0xFFFF
    mov [audio_resamp_frac], ecx
    shr eax, 16
    add [audio_play_frame], eax
    pop esi
    dec esi
    jmp .rs_l
.rs_done:
    pop edi

.vis_snap:
    ; Snapshot 128 mono samples for live oscilloscope / EQ bars
    ; Guard stride against smaller Bluetooth pull buffers (128..1023 frames)
    mov eax, [esp + 24]                 ; saved ECX = requested frames
    cmp eax, 128
    jb .vis_done
    mov edx, 32                         ; stride 8 stereo frames (32 B)
    cmp eax, 1024
    jae .vis_go
    mov edx, 4                          ; stride 1 stereo frame (4 B)
.vis_go:
    mov esi, edi
    mov edi, media_vis_pcm
    mov ecx, 128
.vis_l:
    movsx eax, word [esi + 0]
    movsx ebx, word [esi + 2]
    add eax, ebx
    sar eax, 1
    mov [edi], ax
    add edi, 2
    add esi, edx
    dec ecx
    jnz .vis_l
.vis_done:

    popad
    stc
    ret
.eof:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; 1 & 2. WAV Decoder (PCM 8/16-bit + IMA-ADPCM fmt=0x0011)
; ----------------------------------------------------------------------------
wav_decode_mem:
    pushad
    mov esi, [aud_in_ptr]
    mov edx, esi
    add edx, [aud_in_len]               ; end ptr
    add esi, 12                         ; skip "RIFF" size "WAVE"

    mov word [wav_fmt], 0
    mov word [wav_ch], 0
    mov dword [wav_rate], 48000
    mov word [wav_bits], 16
    mov word [wav_align], 4
    mov dword [wav_data_ptr], 0
    mov dword [wav_data_len], 0

.chunks:
    lea eax, [esi + 8]
    cmp eax, edx
    ja .ch_done
    mov ebx, [esi + 0]                  ; chunk id
    mov ecx, [esi + 4]                  ; chunk size
    add esi, 8
    cmp ebx, "fmt "
    jne .chk_data
    cmp ecx, 16
    jb .skip
    mov ax, [esi + 0]
    cmp ax, 0xFFFE                      ; WAVE_FORMAT_EXTENSIBLE
    jne .wf_store
    cmp ecx, 40
    jb .wf_store
    mov ax, [esi + 24]                  ; SubFormat GUID first 16 bits
.wf_store:
    mov [wav_fmt], ax
    mov ax, [esi + 2]
    mov [wav_ch], ax
    mov eax, [esi + 4]
    mov [wav_rate], eax
    mov ax, [esi + 12]
    mov [wav_align], ax
    mov ax, [esi + 14]
    mov [wav_bits], ax
    jmp .skip
.chk_data:
    cmp ebx, "data"
    jne .skip
    mov [wav_data_ptr], esi
    mov [wav_data_len], ecx
    jmp .ch_done
.skip:
    add esi, ecx
    test ecx, 1
    jz .chunks
    inc esi
    jmp .chunks

.ch_done:
    mov esi, [wav_data_ptr]
    test esi, esi
    jz .fail
    ; Clamp wav_data_len to remaining input buffer
    mov eax, [aud_in_ptr]
    add eax, [aud_in_len]
    sub eax, esi
    jbe .fail
    cmp [wav_data_len], eax
    jbe .wd_ok
    mov [wav_data_len], eax
.wd_ok:
    mov eax, [wav_rate]
    mov [audio_src_rate], eax
    movzx eax, word [wav_ch]
    mov [audio_src_ch], eax

    cmp word [wav_fmt], 1
    je .dec_pcm
    cmp word [wav_fmt], 3
    je .dec_f32
    cmp word [wav_fmt], 0x11
    je .dec_adpcm
    cmp word [wav_fmt], 0x55
    je .dec_wav_mp3
    mov dword [audio_err_ptr], str_ae_wavfmt
    jmp .fail

.dec_wav_mp3:
    mov ecx, [wav_data_len]
    call audio_decode_mp3_buf
    jnc .fail
    popad
    stc
    ret

.dec_f32:
    mov dword [audio_codec], CODEC_WAV
    cmp word [wav_bits], 32
    jne .fail
    mov edi, MEDIA_PCM_BUF
    mov ecx, [wav_data_len]
    xor ebp, ebp
    cmp word [wav_ch], 2
    jne .f32_m
    shr ecx, 3                          ; 8 bytes per stereo frame
.f32_sl:
    test ecx, ecx
    jz .wav_ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .wav_ok
    call .f32_one
    mov [edi + 0], ax
    add esi, 4
    call .f32_one
    mov [edi + 2], ax
    add esi, 4
    add edi, 4
    inc ebp
    dec ecx
    jmp .f32_sl
.f32_m:
    shr ecx, 2                          ; 4 bytes per mono frame
.f32_ml:
    test ecx, ecx
    jz .wav_ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .wav_ok
    call .f32_one
    mov [edi + 0], ax
    mov [edi + 2], ax
    add esi, 4
    add edi, 4
    inc ebp
    dec ecx
    jmp .f32_ml
.f32_one:
    fld dword [esi]
    fmul dword [wav_f32_scale]
    fistp dword [wav_f32_tmp]
    mov eax, [wav_f32_tmp]
    cmp eax, 32767
    jle .f32_lo
    mov eax, 32767
.f32_lo:
    cmp eax, -32768
    jge .f32_r
    mov eax, -32768
.f32_r:
    ret

.dec_pcm:
    mov dword [audio_codec], CODEC_WAV
    mov edi, MEDIA_PCM_BUF
    mov ecx, [wav_data_len]
    xor ebp, ebp                        ; frames written
    cmp word [wav_bits], 24
    je .pcm24
    cmp word [wav_bits], 32
    je .pcm32
    cmp word [wav_bits], 16
    jne .pcm8
    cmp word [wav_ch], 2
    jne .pcm16_m
    ; 16-bit stereo direct copy
    shr ecx, 2
    cmp ecx, MEDIA_PCM_MAX / 4
    jbe .p16s_ok
    mov ecx, MEDIA_PCM_MAX / 4
.p16s_ok:
    mov ebp, ecx
    rep movsd
    jmp .wav_ok
.pcm16_m:
    shr ecx, 1
    cmp ecx, MEDIA_PCM_MAX / 4
    jbe .p16m_l
    mov ecx, MEDIA_PCM_MAX / 4
.p16m_l:
    test ecx, ecx
    jz .wav_ok
    lodsw
    mov [edi + 0], ax
    mov [edi + 2], ax
    add edi, 4
    inc ebp
    dec ecx
    jmp .p16m_l
.pcm8:
    cmp word [wav_ch], 2
    jne .p8_m
    shr ecx, 1
.p8_s:
    test ecx, ecx
    jz .wav_ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .wav_ok
    movzx eax, byte [esi + 0]
    sub eax, 128
    shl eax, 8
    mov [edi + 0], ax
    movzx eax, byte [esi + 1]
    sub eax, 128
    shl eax, 8
    mov [edi + 2], ax
    add esi, 2
    add edi, 4
    inc ebp
    dec ecx
    jmp .p8_s
.p8_m:
    test ecx, ecx
    jz .wav_ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .wav_ok
    lodsb
    movzx eax, al
    sub eax, 128
    shl eax, 8
    mov [edi + 0], ax
    mov [edi + 2], ax
    add edi, 4
    inc ebp
    dec ecx
    jmp .p8_m

.pcm24:
    cmp word [wav_ch], 2
    jne .p24_m
    xor edx, edx
    mov eax, ecx
    mov ebx, 6
    div ebx
    mov ecx, eax
.p24_sl:
    test ecx, ecx
    jz .wav_ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .wav_ok
    mov ax, [esi + 1]                   ; top 16 bits of 24-bit LE L
    mov [edi + 0], ax
    mov ax, [esi + 4]                   ; top 16 bits of 24-bit LE R
    mov [edi + 2], ax
    add esi, 6
    add edi, 4
    inc ebp
    dec ecx
    jmp .p24_sl
.p24_m:
    xor edx, edx
    mov eax, ecx
    mov ebx, 3
    div ebx
    mov ecx, eax
.p24_ml:
    test ecx, ecx
    jz .wav_ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .wav_ok
    mov ax, [esi + 1]
    mov [edi + 0], ax
    mov [edi + 2], ax
    add esi, 3
    add edi, 4
    inc ebp
    dec ecx
    jmp .p24_ml

.pcm32:
    cmp word [wav_ch], 2
    jne .p32_m
    shr ecx, 3
.p32_sl:
    test ecx, ecx
    jz .wav_ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .wav_ok
    mov ax, [esi + 2]                   ; top 16 bits of 32-bit LE L
    mov [edi + 0], ax
    mov ax, [esi + 6]                   ; top 16 bits of 32-bit LE R
    mov [edi + 2], ax
    add esi, 8
    add edi, 4
    inc ebp
    dec ecx
    jmp .p32_sl
.p32_m:
    shr ecx, 2
.p32_ml:
    test ecx, ecx
    jz .wav_ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .wav_ok
    mov ax, [esi + 2]
    mov [edi + 0], ax
    mov [edi + 2], ax
    add esi, 4
    add edi, 4
    inc ebp
    dec ecx
    jmp .p32_ml

.dec_adpcm:
    mov dword [audio_codec], CODEC_ADPCM
    mov edi, MEDIA_PCM_BUF
    mov ecx, [wav_data_len]
    mov dword [adp_pred], 0
    mov dword [adp_idx], 0
    mov dword [adp_pred_r], 0
    mov dword [adp_idx_r], 0
    xor ebp, ebp
    movzx edx, word [wav_align]
    cmp word [wav_ch], 2
    je .adp_st_chk
    cmp edx, 4
    jb .adp_nib
    jmp .adp_blk

.adp_st_chk:
    cmp edx, 8
    jb .adp_nib
.adp_st_blk:
    cmp ecx, 8
    jb .wav_ok
    cmp ebp, (MEDIA_PCM_MAX / 4) - 64
    jae .wav_ok
    ; Left 4-byte block header
    movsx eax, word [esi + 0]
    mov [adp_pred], eax
    movzx eax, byte [esi + 2]
    cmp eax, 88
    jbe .asil
    mov eax, 88
.asil:
    mov [adp_idx], eax
    ; Right 4-byte block header
    movsx eax, word [esi + 4]
    mov [adp_pred_r], eax
    movzx eax, byte [esi + 6]
    cmp eax, 88
    jbe .asir
    mov eax, 88
.asir:
    mov [adp_idx_r], eax
    add esi, 8
    sub ecx, 8
    mov eax, [adp_pred]
    mov [edi + 0], ax
    mov eax, [adp_pred_r]
    mov [edi + 2], ax
    add edi, 4
    inc ebp
    mov ebx, edx
    sub ebx, 8                          ; remaining bytes in block
.adp_st_grp:
    cmp ebx, 8
    jb .adp_st_blk
    cmp ecx, 8
    jb .wav_ok
    cmp ebp, (MEDIA_PCM_MAX / 4) - 8
    jae .wav_ok
    ; 4 bytes (8 nibbles) for Left channel -> edi + k*4 + 0
    push ebx
    push edi
    mov ebx, 4
.as_l:
    mov al, [esi]
    inc esi
    push eax
    and al, 0x0F
    call adpcm_decode_nibble
    mov [edi + 0], ax
    add edi, 4
    pop eax
    shr al, 4
    and al, 0x0F
    call adpcm_decode_nibble
    mov [edi + 0], ax
    add edi, 4
    dec ebx
    jnz .as_l
    pop edi
    ; 4 bytes (8 nibbles) for Right channel -> edi + k*4 + 2
    push edi
    mov ebx, 4
.as_r:
    mov al, [esi]
    inc esi
    push eax
    and al, 0x0F
    call adpcm_decode_nibble_r
    mov [edi + 2], ax
    add edi, 4
    pop eax
    shr al, 4
    and al, 0x0F
    call adpcm_decode_nibble_r
    mov [edi + 2], ax
    add edi, 4
    dec ebx
    jnz .as_r
    pop edi
    pop ebx
    add edi, 32
    add ebp, 8
    sub ecx, 8
    sub ebx, 8
    jmp .adp_st_grp

.adp_blk:
    cmp ecx, 4
    jb .wav_ok
    cmp ebp, (MEDIA_PCM_MAX / 4) - 64
    jae .wav_ok
    movsx eax, word [esi + 0]           ; initial predictor
    mov [adp_pred], eax
    movzx eax, byte [esi + 2]           ; initial step index
    cmp eax, 88
    jbe .ai_ok
    mov eax, 88
.ai_ok:
    mov [adp_idx], eax
    add esi, 4
    sub ecx, 4
    mov eax, [adp_pred]
    mov [edi + 0], ax
    mov [edi + 2], ax
    add edi, 4
    inc ebp
    mov ebx, edx
    sub ebx, 4                          ; data bytes in block
.adp_bn:
    test ebx, ebx
    jz .adp_blk
    test ecx, ecx
    jz .wav_ok
    cmp ebp, (MEDIA_PCM_MAX / 4) - 2
    jae .wav_ok
    mov al, [esi]
    inc esi
    dec ecx
    dec ebx
    push eax
    and al, 0x0F
    call adpcm_decode_nibble
    mov [edi + 0], ax
    mov [edi + 2], ax
    add edi, 4
    inc ebp
    pop eax
    shr al, 4
    and al, 0x0F
    call adpcm_decode_nibble
    mov [edi + 0], ax
    mov [edi + 2], ax
    add edi, 4
    inc ebp
    cmp ebp, MEDIA_PCM_FRAMES - 2
    jae .wav_ok
    jmp .adp_bn

.adp_nib:
    test ecx, ecx
    jz .wav_ok
    cmp ebp, MEDIA_PCM_FRAMES - 2
    jae .wav_ok
    mov al, [esi]
    inc esi
    dec ecx
    push eax
    and al, 0x0F
    call adpcm_decode_nibble
    mov [edi + 0], ax
    mov [edi + 2], ax
    add edi, 4
    inc ebp
    pop eax
    shr al, 4
    call adpcm_decode_nibble
    mov [edi + 0], ax
    mov [edi + 2], ax
    add edi, 4
    inc ebp
    jmp .adp_nib

.wav_ok:
    test ebp, ebp
    jz .fail
    mov [audio_total_frames], ebp
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; IMA-ADPCM nibble decoder: AL = 4-bit nibble -> AX = signed 16-bit PCM sample
adpcm_decode_nibble:
    push ebx
    push ecx
    push edx
    movzx eax, al
    mov ecx, [adp_idx]
    movzx ebx, word [ima_step_tab + ecx*2]
    mov edx, ebx
    shr edx, 3
    test eax, 4
    jz .b1
    add edx, ebx
.b1:
    test eax, 2
    jz .b2
    push ebx
    shr ebx, 1
    add edx, ebx
    pop ebx
.b2:
    test eax, 1
    jz .sgn
    push ebx
    shr ebx, 2
    add edx, ebx
    pop ebx
.sgn:
    mov ebx, [adp_pred]
    test eax, 8
    jz .addp
    sub ebx, edx
    jmp .clamp
.addp:
    add ebx, edx
.clamp:
    cmp ebx, 32767
    jle .clo
    mov ebx, 32767
.clo:
    cmp ebx, -32768
    jge .pok
    mov ebx, -32768
.pok:
    mov [adp_pred], ebx
    movsx edx, byte [ima_idx_tab + eax]
    add ecx, edx
    cmp ecx, 0
    jge .ihi
    xor ecx, ecx
.ihi:
    cmp ecx, 88
    jle .iok
    mov ecx, 88
.iok:
    mov [adp_idx], ecx
    mov eax, ebx
    pop edx
    pop ecx
    pop ebx
    ret

; Right-channel IMA-ADPCM nibble decoder (preserves independent R state)
adpcm_decode_nibble_r:
    push dword [adp_pred]
    push dword [adp_idx]
    push eax
    mov eax, [adp_pred_r]
    mov [adp_pred], eax
    mov eax, [adp_idx_r]
    mov [adp_idx], eax
    pop eax
    call adpcm_decode_nibble
    push eax
    mov eax, [adp_pred]
    mov [adp_pred_r], eax
    mov eax, [adp_idx]
    mov [adp_idx_r], eax
    pop eax
    pop dword [adp_idx]
    pop dword [adp_pred]
    ret

; ----------------------------------------------------------------------------
; 2b. AIFF Decoder ("FORM....AIFF", 8/16/24-bit big-endian PCM, mono/stereo)
; ----------------------------------------------------------------------------
aiff_decode_mem:
    pushad
    mov dword [audio_codec], CODEC_AIFF
    mov esi, [aud_in_ptr]
    mov edx, esi
    add edx, [aud_in_len]
    cmp dword [aud_in_len], 12
    jb .fail
    cmp dword [esi + 0], "FORM"
    jne .fail
    cmp dword [esi + 8], "AIFF"
    jne .fail
    add esi, 12

    mov word [aiff_ch], 0
    mov word [aiff_bits], 0
    mov dword [audio_src_rate], 44100
    mov dword [aiff_data_ptr], 0
    mov dword [aiff_data_len], 0

.chunks:
    lea eax, [esi + 8]
    cmp eax, edx
    ja .ch_done
    mov ebx, [esi + 0]                  ; chunk id
    mov ecx, [esi + 4]                  ; big-endian chunk size
    bswap ecx
    add esi, 8
    cmp ebx, "COMM"
    jne .chk_ssnd
    cmp ecx, 18
    jb .skip
    ; numChannels (BE16 at +0)
    mov ax, [esi + 0]
    xchg al, ah
    mov [aiff_ch], ax
    ; sampleSize (BE16 at +6)
    mov ax, [esi + 6]
    xchg al, ah
    mov [aiff_bits], ax
    ; 80-bit BE IEEE extended sampleRate at +8..+17 -> reverse into aiff_ext_le
    push ecx
    mov ecx, 10
.rev_sr:
    mov al, [esi + 8 + ecx - 1]
    push edx
    mov edx, 10
    sub edx, ecx
    mov [aiff_ext_le + edx], al
    pop edx
    dec ecx
    jnz .rev_sr
    pop ecx
    fld tword [aiff_ext_le]
    fistp dword [audio_src_rate]
    cmp dword [audio_src_rate], 8000
    jb .sr_fb
    cmp dword [audio_src_rate], 48000
    jbe .skip
.sr_fb:
    mov dword [audio_src_rate], 44100
    jmp .skip
.chk_ssnd:
    cmp ebx, "SSND"
    jne .skip
    cmp ecx, 8
    jb .skip
    mov eax, [esi + 0]                  ; BE32 offset
    bswap eax
    push esi
    push ecx
    add esi, 8
    add esi, eax
    sub ecx, 8
    sub ecx, eax
    mov [aiff_data_ptr], esi
    mov [aiff_data_len], ecx
    pop ecx
    pop esi
    jmp .ch_done
.skip:
    add esi, ecx
    test ecx, 1
    jz .chunks
    inc esi
    jmp .chunks

.ch_done:
    mov esi, [aiff_data_ptr]
    test esi, esi
    jz .fail
    mov eax, [aud_in_ptr]
    add eax, [aud_in_len]
    sub eax, esi
    jbe .fail
    cmp [aiff_data_len], eax
    jbe .ad_ok
    mov [aiff_data_len], eax
.ad_ok:
    movzx eax, word [aiff_ch]
    cmp eax, 1
    jb .fail
    cmp eax, 2
    ja .fail
    mov [audio_src_ch], eax
    mov edi, MEDIA_PCM_BUF
    mov ecx, [aiff_data_len]
    xor ebp, ebp

    cmp word [aiff_bits], 16
    je .a16
    cmp word [aiff_bits], 24
    je .a24
    cmp word [aiff_bits], 8
    je .a8
    mov dword [audio_err_ptr], str_ae_aiff
    jmp .fail

.a16:
    cmp word [aiff_ch], 2
    jne .a16_m
    shr ecx, 2
.a16_sl:
    test ecx, ecx
    jz .ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .ok
    mov ax, [esi + 0]
    xchg al, ah
    mov [edi + 0], ax
    mov ax, [esi + 2]
    xchg al, ah
    mov [edi + 2], ax
    add esi, 4
    add edi, 4
    inc ebp
    dec ecx
    jmp .a16_sl
.a16_m:
    shr ecx, 1
.a16_ml:
    test ecx, ecx
    jz .ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .ok
    mov ax, [esi + 0]
    xchg al, ah
    mov [edi + 0], ax
    mov [edi + 2], ax
    add esi, 2
    add edi, 4
    inc ebp
    dec ecx
    jmp .a16_ml

.a24:
    cmp word [aiff_ch], 2
    jne .a24_m
    xor edx, edx
    mov eax, ecx
    mov ebx, 6
    div ebx
    mov ecx, eax
.a24_sl:
    test ecx, ecx
    jz .ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .ok
    mov ah, [esi + 0]
    mov al, [esi + 1]
    mov [edi + 0], ax
    mov ah, [esi + 3]
    mov al, [esi + 4]
    mov [edi + 2], ax
    add esi, 6
    add edi, 4
    inc ebp
    dec ecx
    jmp .a24_sl
.a24_m:
    xor edx, edx
    mov eax, ecx
    mov ebx, 3
    div ebx
    mov ecx, eax
.a24_ml:
    test ecx, ecx
    jz .ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .ok
    mov ah, [esi + 0]
    mov al, [esi + 1]
    mov [edi + 0], ax
    mov [edi + 2], ax
    add esi, 3
    add edi, 4
    inc ebp
    dec ecx
    jmp .a24_ml

.a8:
    cmp word [aiff_ch], 2
    jne .a8_m
    shr ecx, 1
.a8_sl:
    test ecx, ecx
    jz .ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .ok
    mov al, [esi + 0]
    shl ax, 8
    mov [edi + 0], ax
    mov al, [esi + 1]
    shl ax, 8
    mov [edi + 2], ax
    add esi, 2
    add edi, 4
    inc ebp
    dec ecx
    jmp .a8_sl
.a8_m:
    test ecx, ecx
    jz .ok
    cmp ebp, MEDIA_PCM_MAX / 4
    jae .ok
    lodsb
    shl ax, 8
    mov [edi + 0], ax
    mov [edi + 2], ax
    add edi, 4
    inc ebp
    dec ecx
    jmp .a8_m

.ok:
    test ebp, ebp
    jz .fail
    mov [audio_total_frames], ebp
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; 3. QOA Decoder ("qoaf", Quite OK Audio — 4-tap LMS predictor)
; ----------------------------------------------------------------------------
qoa_decode_mem:
    pushad
    mov dword [audio_codec], CODEC_QOA
    mov esi, [aud_in_ptr]
    cmp dword [aud_in_len], 16
    jb .fail
    call qoa_decode_exact
    jnc .fail
    mov [audio_total_frames], eax
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; Exact QOA 64-bit big-endian slice decoder: ESI = file ptr -> CF=1, EAX = frames
qoa_decode_exact:
    pushad
    mov edx, esi
    add edx, [aud_in_len]
    mov [qoa_end], edx
    add esi, 8                          ; skip "qoaf" + total_samples
    mov edi, MEDIA_PCM_BUF
    xor ebp, ebp                        ; total frames written
.qf:
    lea eax, [esi + 8]
    cmp eax, [qoa_end]
    ja .qd_ok
    movzx eax, byte [esi + 0]
    cmp eax, 1
    jb .qd_ok
    cmp eax, 2
    ja .qd_ok
    mov [qoa_ch], eax
    movzx eax, byte [esi + 1]
    shl eax, 16
    movzx ebx, byte [esi + 2]
    shl ebx, 8
    or eax, ebx
    movzx ebx, byte [esi + 3]
    or eax, ebx
    mov [audio_src_rate], eax
    movzx eax, byte [esi + 4]
    shl eax, 8
    movzx ebx, byte [esi + 5]
    or eax, ebx
    mov [qoa_fsamp], eax
    add esi, 8

    ; Load LMS history & weights (int16 BE)
    xor ecx, ecx
.ql_c:
    cmp ecx, [qoa_ch]
    jae .qs
    xor ebx, ebx
.ql_h:
    cmp ebx, 4
    jae .ql_w
    mov al, [esi + 1]
    mov ah, [esi + 0]
    cwde
    push eax
    mov eax, ecx
    shl eax, 4
    lea eax, [eax + ebx*4]
    pop edx
    mov [qoa_hist + eax], edx
    add esi, 2
    inc ebx
    jmp .ql_h
.ql_w:
    xor ebx, ebx
.ql_wl:
    cmp ebx, 4
    jae .ql_cn
    mov al, [esi + 1]
    mov ah, [esi + 0]
    cwde
    push eax
    mov eax, ecx
    shl eax, 4
    lea eax, [eax + ebx*4]
    pop edx
    mov [qoa_wt + eax], edx
    add esi, 2
    inc ebx
    jmp .ql_wl
.ql_cn:
    inc ecx
    jmp .ql_c

.qs:
    xor eax, eax                        ; sample idx in frame
.qs_l:
    cmp eax, [qoa_fsamp]
    jae .qf
    cmp ebp, (MEDIA_PCM_MAX / 4) - 20
    jae .qd_ok
    mov [qoa_spos], eax

    ; Number of valid samples in this slice (<=20)
    mov eax, [qoa_fsamp]
    sub eax, [qoa_spos]
    cmp eax, 20
    jbe .qs_cnt
    mov eax, 20
.qs_cnt:
    mov [qoa_scnt], eax

    xor ecx, ecx                        ; channel 0..qoa_ch-1
.qs_ch:
    cmp ecx, [qoa_ch]
    jae .qs_adv
    lea ebx, [esi + 8]
    cmp ebx, [qoa_end]
    ja .qd_ok
    mov eax, [esi + 0]
    bswap eax
    mov [qoa_hi], eax
    mov eax, [esi + 4]
    bswap eax
    mov [qoa_lo], eax
    add esi, 8

    ; sf_quant = top 4 bits of [qoa_hi]
    mov eax, [qoa_hi]
    shr eax, 28
    mov [qoa_sfq], eax
    ; Shift left 4 bits to align first 3-bit residual at bits 31:29 of qoa_hi
    mov eax, [qoa_hi]
    mov ebx, [qoa_lo]
    shld eax, ebx, 4
    shl ebx, 4
    mov [qoa_hi], eax
    mov [qoa_lo], ebx

    xor ebx, ebx                        ; sample 0..qoa_scnt-1
.qs_smp:
    cmp ebx, [qoa_scnt]
    jae .qs_ch_n
    push ebx
    push ecx

    ; Predict: pred = sum_{i=0..3} (hist[i] * wt[i]) >> 13
    mov eax, ecx
    shl eax, 4
    lea ebx, [qoa_hist + eax]
    lea edx, [qoa_wt + eax]
    mov eax, [ebx + 0]
    imul eax, [edx + 0]
    push eax
    mov eax, [ebx + 4]
    imul eax, [edx + 4]
    add [esp], eax
    mov eax, [ebx + 8]
    imul eax, [edx + 8]
    add [esp], eax
    mov eax, [ebx + 12]
    imul eax, [edx + 12]
    add eax, [esp]
    add esp, 4
    sar eax, 13
    push eax                            ; save predicted

    ; Extract 3-bit qr from bits 31:29 of qoa_hi
    mov ecx, [qoa_hi]
    shr ecx, 29                         ; qr = 0..7
    mov eax, [qoa_hi]
    mov ebx, [qoa_lo]
    shld eax, ebx, 3
    shl ebx, 3
    mov [qoa_hi], eax
    mov [qoa_lo], ebx

    ; Dequantized residual = qoa_dequant_tab[sf_quant*8 + qr]
    mov eax, [qoa_sfq]
    shl eax, 3
    add eax, ecx
    movsx ebx, word [qoa_dequant_tab + eax*2]
    pop eax                             ; predicted
    add eax, ebx                        ; reconstructed sample
    cmp eax, 32767
    jle .qc_lo
    mov eax, 32767
.qc_lo:
    cmp eax, -32768
    jge .qc_ok
    mov eax, -32768
.qc_ok:
    ; Update LMS weights & history (delta = dequant >> 4)
    mov ecx, [esp + 0]                  ; channel
    push eax
    push ebx
    mov edx, ecx
    shl edx, 4
    lea eax, [qoa_wt + edx]             ; weights ptr
    lea ecx, [qoa_hist + edx]           ; history ptr
    sar ebx, 4                          ; delta
    ; Unrolled 4-tap LMS weight update
    push ebp
    mov ebp, 0
.qu_w:
    cmp ebp, 4
    jae .qu_h
    cmp dword [ecx + ebp*4], 0
    jl .qu_neg
    add [eax + ebp*4], ebx
    jmp .qu_nx
.qu_neg:
    sub [eax + ebp*4], ebx
.qu_nx:
    inc ebp
    jmp .qu_w
.qu_h:
    mov edx, [ecx + 4]
    mov [ecx + 0], edx
    mov edx, [ecx + 8]
    mov [ecx + 4], edx
    mov edx, [ecx + 12]
    mov [ecx + 8], edx
    pop ebp
    pop ebx
    pop eax
    mov [ecx + 12], eax

    pop ecx                             ; channel
    pop ebx                             ; sample index in slice
    lea edx, [ebp + ebx]
    cmp dword [qoa_ch], 1
    jne .q_st
    mov [edi + edx*4 + 0], ax
    mov [edi + edx*4 + 2], ax
    jmp .q_sn
.q_st:
    push eax
    shl edx, 2
    lea eax, [edx + ecx*2]
    pop edx
    mov [edi + eax], dx
.q_sn:
    inc ebx
    jmp .qs_smp
.qs_ch_n:
    inc ecx
    jmp .qs_ch
.qs_adv:
    mov eax, [qoa_scnt]
    add ebp, eax
    mov eax, [qoa_spos]
    add eax, [qoa_scnt]
    jmp .qs_l

.qd_ok:
    test ebp, ebp
    jz .qd_fail
    mov [esp + 28], ebp
    popad
    stc
    ret
.qd_fail:
    popad
    xor eax, eax
    clc
    ret

; ----------------------------------------------------------------------------
; 4. ProTracker MOD Decoder ("M.K.", 4-channel fixed-point phase mixer)
; ----------------------------------------------------------------------------
mod_decode_mem:
    pushad
    mov dword [audio_codec], CODEC_MOD
    mov dword [audio_src_rate], 48000
    mov dword [audio_src_ch], 2
    mov esi, [aud_in_ptr]
    cmp dword [aud_in_len], 1084 + 1024
    jb .fail

    ; Parse 31 sample descriptors at offset 20 (30 bytes each)
    xor ecx, ecx
    mov ebx, esi
    add ebx, 20                         ; sample headers
.ms_hdr:
    cmp ecx, 31
    jae .ms_ord
    ; length in words (big-endian at +22)
    movzx eax, byte [ebx + 22]
    shl eax, 8
    movzx edx, byte [ebx + 23]
    or eax, edx
    shl eax, 1                          ; bytes
    mov [mod_s_len + ecx*4], eax
    movzx eax, byte [ebx + 25]          ; volume 0..64
    cmp eax, 64
    jbe .mv_ok
    mov eax, 64
.mv_ok:
    mov [mod_s_vol + ecx*4], eax
    ; repeat start & length (bytes)
    movzx eax, byte [ebx + 26]
    shl eax, 8
    movzx edx, byte [ebx + 27]
    or eax, edx
    shl eax, 1
    mov [mod_s_rep + ecx*4], eax
    movzx eax, byte [ebx + 28]
    shl eax, 8
    movzx edx, byte [ebx + 29]
    or eax, edx
    shl eax, 1
    mov [mod_s_rlen + ecx*4], eax
    add ebx, 30
    inc ecx
    jmp .ms_hdr

.ms_ord:
    ; Song length (offset 950) & max pattern index from order list (offset 952..1079)
    movzx eax, byte [esi + 950]
    test eax, eax
    jnz .mo_ok
    mov eax, 1
.mo_ok:
    mov [mod_song_len], eax
    xor ebx, ebx                        ; max_pat
    xor ecx, ecx
.mp_l:
    cmp ecx, 128
    jae .mp_d
    movzx eax, byte [esi + 952 + ecx]
    cmp eax, ebx
    jbe .mp_nx
    mov ebx, eax
.mp_nx:
    inc ecx
    jmp .mp_l
.mp_d:
    inc ebx                             ; num_patterns
    shl ebx, 10                         ; * 1024 bytes per pattern
    lea eax, [esi + 1084]
    mov [mod_pat_base], eax
    add eax, ebx                        ; sample data starts right after patterns!
    ; Assign sample data pointers
    xor ecx, ecx
.ms_ptr:
    cmp ecx, 31
    jae .mod_reset_ch
    mov [mod_s_ptr + ecx*4], eax
    add eax, [mod_s_len + ecx*4]
    inc ecx
    jmp .ms_ptr

.mod_reset_ch:
    xor ecx, ecx
.mr_l:
    cmp ecx, 4
    jae .mod_render
    mov dword [mod_c_samp + ecx*4], 0
    mov dword [mod_c_pos + ecx*4], 0
    mov dword [mod_c_inc + ecx*4], 0
    mov dword [mod_c_vol + ecx*4], 0
    inc ecx
    jmp .mr_l

.mod_render:
    mov edi, MEDIA_PCM_BUF
    xor ebp, ebp                        ; total stereo frames
    mov dword [mod_ord], 0
    mov dword [mod_row], 0
    mov dword [mod_speed], 6
    mov dword [mod_bpm], 125
    ; samples per row @ 48kHz = 6 * (48000 * 5 / (2 * 125)) = 5760

.row_loop:
    mov eax, [mod_ord]
    cmp eax, [mod_song_len]
    jae .mod_ok
    cmp ebp, (MEDIA_PCM_MAX / 4) - 5760
    jae .mod_ok

    ; Locate row pointer: pat_base + order[ord]*1024 + row*16
    mov esi, [aud_in_ptr]
    movzx eax, byte [esi + 952 + eax]
    shl eax, 10
    add eax, [mod_pat_base]
    mov edx, [mod_row]
    shl edx, 4
    add eax, edx                        ; EAX = row ptr (4 ch x 4 bytes)

    ; Trigger 4 channels
    xor ecx, ecx
.tr_ch:
    cmp ecx, 4
    jae .mix_row
    lea esi, [eax + ecx*4]
    ; sample# = (b0 & 0xF0) | (b2 >> 4)
    movzx ebx, byte [esi + 0]
    and ebx, 0xF0
    movzx edx, byte [esi + 2]
    shr edx, 4
    or ebx, edx
    test ebx, ebx
    jz .tr_per
    dec ebx
    cmp ebx, 31
    jae .tr_per
    mov [mod_c_samp + ecx*4], ebx
    mov edx, [mod_s_vol + ebx*4]
    mov [mod_c_vol + ecx*4], edx
.tr_per:
    ; period = ((b0 & 0x0F) << 8) | b1
    movzx ebx, byte [esi + 0]
    and ebx, 0x0F
    shl ebx, 8
    movzx edx, byte [esi + 1]
    or ebx, edx
    test ebx, ebx
    jz .tr_eff
    ; inc (16.16 fixed point @ 48kHz) = (3546895 * 65536 / 48000) / period
    push eax
    push edx
    mov eax, 4842694
    xor edx, edx
    div ebx
    mov [mod_c_inc + ecx*4], eax
    mov dword [mod_c_pos + ecx*4], 0
    pop edx
    pop eax
.tr_eff:
    mov bl, [esi + 2]
    and bl, 0x0F
    cmp bl, 0x0C                        ; Set Volume
    jne .tr_nx
    movzx edx, byte [esi + 3]
    cmp edx, 64
    jbe .tc_ok
    mov edx, 64
.tc_ok:
    mov [mod_c_vol + ecx*4], edx
.tr_nx:
    inc ecx
    jmp .tr_ch

.mix_row:
    ; Mix 5760 stereo frames for this row (~120 ms @ 125 BPM, speed 6)
    mov ebx, 5760
.ms_f:
    test ebx, ebx
    jz .next_row
    xor esi, esi                        ; L acc
    xor edx, edx                        ; R acc
    xor ecx, ecx                        ; ch 0..3
.mx_c:
    cmp ecx, 4
    jae .mx_st
    mov eax, [mod_c_inc + ecx*4]
    test eax, eax
    jz .mx_cn
    push ebx
    push edx
    push esi
    mov ebx, [mod_c_samp + ecx*4]
    mov edx, [mod_c_pos + ecx*4]
    shr edx, 16                         ; integer sample index
    cmp edx, [mod_s_len + ebx*4]
    jb .mx_rd
    ; Loop if rlen > 2
    cmp dword [mod_s_rlen + ebx*4], 2
    jbe .mx_stop
    mov edx, [mod_s_rep + ebx*4]
    shl edx, 16
    mov [mod_c_pos + ecx*4], edx
    shr edx, 16
    jmp .mx_rd
.mx_stop:
    mov dword [mod_c_inc + ecx*4], 0
    pop esi
    pop edx
    pop ebx
    jmp .mx_cn
.mx_rd:
    mov esi, [mod_s_ptr + ebx*4]
    movsx eax, byte [esi + edx]         ; -128..127
    imul eax, [mod_c_vol + ecx*4]       ; * (0..64)
    shl eax, 1                          ; boost to comfortable level
    ; Advance phase
    mov edx, [mod_c_inc + ecx*4]
    add [mod_c_pos + ecx*4], edx
    pop esi
    pop edx
    pop ebx
    ; Pan L/R/R/L (authentic Amiga Paula stereo!)
    cmp ecx, 0
    je .pan_l
    cmp ecx, 3
    je .pan_l
    add edx, eax
    jmp .mx_cn
.pan_l:
    add esi, eax
.mx_cn:
    inc ecx
    jmp .mx_c
.mx_st:
    ; Clamp L (ESI) and R (EDX) to int16
    cmp esi, 32767
    jle .ml_lo
    mov esi, 32767
.ml_lo:
    cmp esi, -32768
    jge .ml_ok
    mov esi, -32768
.ml_ok:
    cmp edx, 32767
    jle .mr_lo
    mov edx, 32767
.mr_lo:
    cmp edx, -32768
    jge .mr_ok
    mov edx, -32768
.mr_ok:
    mov [edi + 0], si
    mov [edi + 2], dx
    add edi, 4
    inc ebp
    dec ebx
    jmp .ms_f

.next_row:
    inc dword [mod_row]
    cmp dword [mod_row], 64
    jb .row_loop
    mov dword [mod_row], 0
    inc dword [mod_ord]
    jmp .row_loop

.mod_ok:
    test ebp, ebp
    jz .fail
    mov [audio_total_frames], ebp
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; Built-in 1-Click Demo Generators (zero external files required!)
; ----------------------------------------------------------------------------
; 1. Synth WAV: 3-second 48 kHz stereo cyberpunk arpeggio directly into MEDIA_PCM_BUF
audio_load_demo_synth:
    pushad
    mov dword [audio_codec], CODEC_WAV
    mov dword [audio_src_rate], 48000
    mov dword [audio_src_ch], 2
    mov dword [audio_play_frame], 0
    mov byte [audio_loop], 1
    mov byte [audio_mp3_stream], 0
    mov byte [audio_mp3_eof], 1
    mov dword [audio_resamp_step], 0x00010000
    mov dword [audio_resamp_frac], 0
    mov edi, MEDIA_PCM_BUF
    mov ecx, 48000 * 3                  ; 144,000 stereo frames (3.0 sec)
    mov [audio_total_frames], ecx
    xor ebx, ebx                        ; frame counter
    xor esi, esi                        ; L phase
    xor edx, edx                        ; R phase
.l:
    test ecx, ecx
    jz .d
    ; Step arpeggio every 12000 frames (0.25s)
    mov eax, ebx
    push ecx
    push edx
    xor edx, edx
    mov ecx, 12000
    div ecx                             ; EAX = note index
    and eax, 7
    mov eax, [demo_arp_inc + eax*4]
    pop edx
    pop ecx
    add esi, eax
    add edx, eax
    add edx, eax                        ; octave shimmer on R? Keep subtle detune
    sub edx, eax
    add edx, 18000
    ; Triangle/saw wave from top 16 bits of phase
    mov eax, esi
    sar eax, 17
    mov [edi + 0], ax
    mov eax, edx
    sar eax, 17
    mov [edi + 2], ax
    add edi, 4
    inc ebx
    dec ecx
    jmp .l
.d:
    mov eax, 48000
    call ac97_set_rate
    popad
    ret

; ----------------------------------------------------------------------------
; sound_play_boot_ambient:
;   Windows 95 / Brian Eno-inspired 4.0-second 48 kHz stereo ambient synth
;   played via AC'97 DMA. Falls back silently if AC'97 hardware is absent.
; ----------------------------------------------------------------------------
BOOT_SND_FRAMES equ 192000              ; 4.0 s @ 48 kHz
BOOT_SND_MIX    equ (MEDIA_PCM_BUF + 0x100000) ; 192,000 x 8 B stereo int32
BOOT_SND_SINLUT equ (MEDIA_PCM_BUF + 0x280000) ; 1,024 x 2 B int16 sine table
BOOT_SND_VOICES equ 12

sound_play_boot_ambient:
    pushad
    cmp byte [ac97_present], 1
    je .bs_hw_ok
    cmp byte [ac97_ext_sink], 1
    jne .bs_ret
.bs_hw_ok:
    cmp byte [media_state], MEDIA_PLAYING
    je .bs_ret
    cmp byte [hkav_active], 1
    je .bs_ret

    call ac97_stop_stream
    mov eax, 48000
    call ac97_set_rate
    mov dword [audio_codec], CODEC_NONE
    mov dword [audio_src_rate], 48000
    mov dword [audio_src_ch], 2
    mov dword [audio_resamp_step], 0x00010000
    mov dword [audio_resamp_frac], 0
    mov byte [audio_mp3_stream], 0
    mov byte [audio_mp3_eof], 1
    mov byte [audio_loop], 0
    mov dword [audio_play_frame], 0
    mov dword [audio_total_frames], BOOT_SND_FRAMES

    push ebp
    mov ebp, esp
    sub esp, 48
    ; [ebp-4]  = voice ptr
    ; [ebp-8]  = voice count remaining
    ; [ebp-12] = p1 (32-bit phase)
    ; [ebp-16] = p2 (32-bit detuned phase)
    ; [ebp-20] = t (0..dur-1)
    ; [ebp-24] = dur
    ; [ebp-28] = inc
    ; [ebp-32] = attack
    ; [ebp-36] = mix ptr / lpL
    ; [ebp-40] = lpR
    ; [ebp-44] = tmp

    ; 1. Build 1024-entry int16 sine LUT using x87 FPU
    mov edi, BOOT_SND_SINLUT
    xor ecx, ecx
.sin_l:
    cmp ecx, 1024
    jae .sin_d
    mov [ebp-44], ecx
    fldpi
    fadd st0, st0                       ; 2 * pi
    fimul dword [ebp-44]                ; 2 * pi * k
    fld dword [boot_snd_1024]
    fdivp st1, st0                      ; 2 * pi * k / 1024
    fsin
    fld dword [boot_snd_32767]
    fmulp st1, st0
    fistp dword [ebp-44]
    mov eax, [ebp-44]
    cmp eax, 32767
    jle .sc_lo
    mov eax, 32767
.sc_lo:
    cmp eax, -32767
    jge .sc_ok
    mov eax, -32767
.sc_ok:
    mov [edi + ecx*2], ax
    inc ecx
    jmp .sin_l
.sin_d:

    ; 2. Zero stereo int32 mix accumulator (192,000 x 2 dwords = 384,000 dwords)
    mov edi, BOOT_SND_MIX
    xor eax, eax
    mov ecx, BOOT_SND_FRAMES * 2
    rep stosd

    ; 3. Render 12 overlapping polyphonic voices
    mov dword [ebp-4], boot_snd_voices
    mov dword [ebp-8], BOOT_SND_VOICES
.v_loop:
    cmp dword [ebp-8], 0
    je .reverb
    mov esi, [ebp-4]
    mov eax, [esi + 0]                  ; start_frame
    shl eax, 3
    add eax, BOOT_SND_MIX
    mov [ebp-36], eax                   ; mix cursor
    mov eax, [esi + 4]                  ; dur_frames
    mov [ebp-24], eax
    mov eax, [esi + 8]                  ; phase_inc
    mov [ebp-28], eax
    mov eax, [esi + 12]                 ; attack_frames
    mov [ebp-32], eax
    mov dword [ebp-12], 0               ; p1 = 0
    mov dword [ebp-16], 0               ; p2 = 0
    mov dword [ebp-20], 0               ; t = 0
    mov ebx, [esi + 0]                  ; current frame index

.s_loop:
    cmp ebx, BOOT_SND_FRAMES
    jae .v_next
    mov eax, [ebp-20]
    cmp eax, [ebp-24]
    jae .v_next

    ; Envelope (0..16384): linear attack, quadratic decay
    cmp eax, [ebp-32]
    jae .env_dec
    mov ecx, [ebp-32]
    test ecx, ecx
    jnz .ea_ok
    mov ecx, 1
.ea_ok:
    shl eax, 14
    xor edx, edx
    div ecx
    jmp .env_ok
.env_dec:
    mov ecx, [ebp-24]
    sub ecx, eax                        ; dur - t
    mov eax, ecx
    shl eax, 14
    mov ecx, [ebp-24]
    sub ecx, [ebp-32]                   ; dur - attack
    test ecx, ecx
    jnz .ed_ok
    mov ecx, 1
.ed_ok:
    xor edx, edx
    div ecx                             ; rem in 0..16384
    imul eax, eax
    shr eax, 14                         ; env = (rem * rem) >> 14
.env_ok:
    mov edi, eax                        ; EDI = env (0..16384)

    ; Oscillator synthesis
    mov esi, [ebp-4]
    mov eax, [ebp-28]                   ; inc
    add [ebp-12], eax                   ; p1 += inc
    cmp byte [esi + 20], 0
    jne .timbre_bell

    ; Timbre 0: Warm detuned analog pad + subtle 2nd harmonic
    mov ecx, eax
    shr ecx, 8                          ; ~0.39% detune
    add eax, ecx
    add [ebp-16], eax                   ; p2 += inc + (inc >> 8)
    mov eax, [ebp-12]
    shr eax, 22
    movsx edx, word [BOOT_SND_SINLUT + eax*2]
    mov eax, [ebp-16]
    shr eax, 22
    movsx ecx, word [BOOT_SND_SINLUT + eax*2]
    add edx, ecx                        ; sin(p1) + sin(p2)
    mov eax, [ebp-12]
    shl eax, 1
    shr eax, 22
    movsx ecx, word [BOOT_SND_SINLUT + eax*2]
    sar ecx, 2
    add edx, ecx
    sar edx, 1
    jmp .osc_ok

.timbre_bell:
    ; Timbre 1: Crystalline FM glass bell (brightness decays with env)
    mov eax, [ebp-12]
    shl eax, 1
    shr eax, 22
    movsx ecx, word [BOOT_SND_SINLUT + eax*2]
    imul ecx, edi
    sar ecx, 15                         ; mod = (sin(p1*2) * env) >> 15
    shl ecx, 16
    add ecx, [ebp-12]
    shr ecx, 22
    movsx edx, word [BOOT_SND_SINLUT + ecx*2]
    mov eax, [ebp-12]
    imul eax, 3
    shr eax, 22
    movsx ecx, word [BOOT_SND_SINLUT + eax*2]
    imul ecx, edi
    sar ecx, 16
    add edx, ecx                        ; + decaying 3rd harmonic sparkle

.osc_ok:
    ; amp = (s * env) >> 14
    imul edx, edi
    sar edx, 14
    ; Stereo pan & accumulate
    mov edi, [ebp-36]
    movsx ecx, word [esi + 16]          ; gain_l
    mov eax, edx
    imul eax, ecx
    sar eax, 14
    add [edi + 0], eax
    movsx ecx, word [esi + 18]          ; gain_r
    mov eax, edx
    imul eax, ecx
    sar eax, 14
    add [edi + 4], eax

    add dword [ebp-36], 8
    inc dword [ebp-20]
    inc ebx
    jmp .s_loop

.v_next:
    add dword [ebp-4], 24
    dec dword [ebp-8]
    jmp .v_loop

.reverb:
    ; 4. Cross-coupled stereo hall shimmer reverb + fade-out + soft clamp
    mov dword [ebp-36], 0               ; lpL
    mov dword [ebp-40], 0               ; lpR
    xor ebx, ebx                        ; frame index i = 0..191999
    mov esi, BOOT_SND_MIX
    mov edi, MEDIA_PCM_BUF

.rv_l:
    cmp ebx, BOOT_SND_FRAMES
    jae .rv_done

    ; wetL = (i>=2203 ? MIX[i-2203].R : 0)*3/8 + (i>=4799 ? MIX[i-4799].L : 0)*5/16
    xor ecx, ecx
    cmp ebx, 2203
    jb .wl2
    mov eax, [esi - 2203*8 + 4]
    lea eax, [eax + eax*2]
    sar eax, 3
    add ecx, eax
.wl2:
    cmp ebx, 4799
    jb .wl_d
    mov eax, [esi - 4799*8 + 0]
    lea eax, [eax + eax*4]
    sar eax, 4
    add ecx, eax
.wl_d:
    add ecx, [ebp-36]
    sar ecx, 1
    mov [ebp-36], ecx                   ; lpL = (lpL + wetL) >> 1

    ; wetR = (i>=2657 ? MIX[i-2657].L : 0)*3/8 + (i>=5413 ? MIX[i-5413].R : 0)*5/16
    xor edx, edx
    cmp ebx, 2657
    jb .wr2
    mov eax, [esi - 2657*8 + 0]
    lea eax, [eax + eax*2]
    sar eax, 3
    add edx, eax
.wr2:
    cmp ebx, 5413
    jb .wr_d
    mov eax, [esi - 5413*8 + 4]
    lea eax, [eax + eax*4]
    sar eax, 4
    add edx, eax
.wr_d:
    add edx, [ebp-40]
    sar edx, 1
    mov [ebp-40], edx                   ; lpR = (lpR + wetR) >> 1

    mov eax, [esi + 0]
    add eax, ecx                        ; L += lpL
    mov [esi + 0], eax
    mov ecx, [esi + 4]
    add ecx, edx                        ; R += lpR
    mov [esi + 4], ecx

    ; Smooth master fade-out on final 19,200 frames (0.4 s)
    cmp ebx, BOOT_SND_FRAMES - 19200
    jb .rv_clamp
    mov edx, BOOT_SND_FRAMES
    sub edx, ebx                        ; rem = 19200..1
    push ecx
    imul eax, edx
    mov ecx, 19200
    cdq
    idiv ecx
    pop ecx
    push eax
    mov eax, ecx
    mov ecx, BOOT_SND_FRAMES
    sub ecx, ebx
    imul eax, ecx
    mov ecx, 19200
    cdq
    idiv ecx
    mov ecx, eax
    pop eax

.rv_clamp:
    cmp eax, 30000
    jle .cl_l1
    mov eax, 30000
.cl_l1:
    cmp eax, -30000
    jge .cl_l2
    mov eax, -30000
.cl_l2:
    cmp ecx, 30000
    jle .cl_r1
    mov ecx, 30000
.cl_r1:
    cmp ecx, -30000
    jge .cl_r2
    mov ecx, -30000
.cl_r2:
    mov [edi + 0], ax
    mov [edi + 2], cx

    add esi, 8
    add edi, 4
    inc ebx
    jmp .rv_l

.rv_done:
    mov esp, ebp
    pop ebp

    mov byte [ac97_sys_sound], 1
    call ac97_start_stream
.bs_ret:
    popad
    ret

align 4
boot_snd_1024:      dd 1024.0
boot_snd_32767:     dd 32767.0
; 12 voices (24 B each): start, dur, phase_inc, attack, gainL(dw), gainR(dw), timbre(db), pad(3B)
boot_snd_voices:
    dd     0, 163200,  6959636, 16800
    dw  2600,  2600
    db 0, 0, 0, 0
    dd     0, 163200, 10427822, 21600
    dw  2100,  2400
    db 0, 0, 0, 0
    dd  2400,  67200, 27839441,   720
    dw  2800,  1900
    db 1, 0, 0, 0
    dd 10560,  69600, 41711290,   720
    dw  1800,  2700
    db 1, 0, 0, 0
    dd 20160,  79200, 18580208,  9600
    dw  2300,  1900
    db 0, 0, 0, 0
    dd 21600,  72000, 31248571,   720
    dw  2400,  2100
    db 1, 0, 0, 0
    dd 32640,  76800, 46819617,   720
    dw  1600,  2700
    db 1, 0, 0, 0
    dd 44160,  81600, 55678047,   600
    dw  2200,  2600
    db 1, 0, 0, 0
    dd 56640, 111360, 17537783, 12000
    dw  1900,  2400
    db 0, 0, 0, 0
    dd 57600, 110400, 26276252, 14400
    dw  2400,  1900
    db 0, 0, 0, 0
    dd 58560,  96000, 62497143,   960
    dw  2500,  1700
    db 1, 0, 0, 0
    dd 68160, 105600, 70150238,   960
    dw  1800,  2500
    db 1, 0, 0, 0

; 2. IMA-ADPCM Demo: builds a real WAV fmt=0x11 stream & decodes through wav_decode_mem
audio_load_demo_adpcm:
    pushad
    mov edi, MEDIA_FILE_BUF
    mov dword [edi + 0],  "RIFF"
    mov dword [edi + 4],  36 + 1024
    mov dword [edi + 8],  "WAVE"
    mov dword [edi + 12], "fmt "
    mov dword [edi + 16], 16
    mov word  [edi + 20], 0x0011        ; IMA-ADPCM
    mov word  [edi + 22], 1             ; Mono
    mov dword [edi + 24], 48000
    mov dword [edi + 28], 24000
    mov word  [edi + 32], 256           ; block align
    mov word  [edi + 34], 4             ; 4 bits/sample
    mov dword [edi + 36], "data"
    mov dword [edi + 40], 1024
    add edi, 44
    ; Build 4 x 256-byte ADPCM blocks with alternating square-wave nibbles
    mov ecx, 4
.ab:
    mov word [edi + 0], 0
    mov byte [edi + 2], 42              ; brisk step index
    mov byte [edi + 3], 0
    add edi, 4
    mov ebx, 252
.an:
    mov al, 0x33                        ; positive impulse
    test ebx, 4
    jz .an_st
    mov al, 0xBB                        ; negative impulse
.an_st:
    mov [edi], al
    inc edi
    dec ebx
    jnz .an
    dec ecx
    jnz .ab

    mov esi, MEDIA_FILE_BUF
    mov ecx, 44 + 1024
    call audio_open_mem
    mov byte [audio_loop], 1
    popad
    ret

; 3. QOA Demo: builds a valid "qoaf" file & decodes through qoa_decode_exact
audio_load_demo_qoa:
    pushad
    mov edi, MEDIA_FILE_BUF
    mov dword [edi + 0], "qoaf"
    mov dword [edi + 4], 0x00000100     ; 256 samples BE
    ; Frame header: 1ch, 48000Hz (0x00BB80), 200 samples (0x00C8), fsize=104
    mov byte [edi + 8],  1
    mov byte [edi + 9],  0x00
    mov byte [edi + 10], 0xBB
    mov byte [edi + 11], 0x80
    mov byte [edi + 12], 0x00
    mov byte [edi + 13], 0xC8
    mov byte [edi + 14], 0x00
    mov byte [edi + 15], 104
    add edi, 16
    ; Zero LMS state (16 bytes)
    xor eax, eax
    mov ecx, 4
    rep stosd
    ; 10 slices x 8 bytes = 80 bytes (alternating high-energy scale factor 12)
    mov ecx, 10
.qs:
    mov dword [edi + 0], 0x924924C0
    mov dword [edi + 4], 0x49249249
    test ecx, 1
    jz .qs_n
    mov dword [edi + 0], 0xDB6DB6C0
.qs_n:
    add edi, 8
    dec ecx
    jnz .qs

    mov esi, MEDIA_FILE_BUF
    mov ecx, 16 + 16 + 80
    call audio_open_mem
    mov byte [audio_loop], 1
    popad
    ret

; 4. ProTracker MOD Demo: builds a real valid "M.K." 4-channel chiptune MOD in RAM
audio_load_demo_mod:
    pushad
    mov edi, MEDIA_FILE_BUF
    xor eax, eax
    mov ecx, 4096 / 4
    rep stosd

    ; Song title
    mov esi, str_mod_title
    mov edi, MEDIA_FILE_BUF
    call copy_z_adv
    ; Sample 1 header (offset 20): 64-byte looping sawtooth wave, volume 64
    mov edi, MEDIA_FILE_BUF + 20
    mov byte [edi + 22], 0
    mov byte [edi + 23], 32             ; 32 words = 64 bytes
    mov byte [edi + 25], 64             ; volume = 64
    mov byte [edi + 26], 0
    mov byte [edi + 27], 0              ; loop start = 0
    mov byte [edi + 28], 0
    mov byte [edi + 29], 32             ; loop len = 32 words (64 bytes)
    ; Song length = 1, order[0] = 0, sig = "M.K."
    mov byte [MEDIA_FILE_BUF + 950], 1
    mov byte [MEDIA_FILE_BUF + 952], 0
    mov dword [MEDIA_FILE_BUF + 1080], "M.K."

    ; Populate 64-row pattern (4 channels, alternating bass + arp)
    mov edi, MEDIA_FILE_BUF + 1084
    xor ecx, ecx
.mp:
    cmp ecx, 64
    jae .ms
    ; Channel 0: Bass note every 4 rows
    test ecx, 3
    jnz .m_arp
    mov eax, ecx
    shr eax, 2
    and eax, 3
    movzx edx, word [demo_mod_bass + eax*2]
    mov al, dh
    and al, 0x0F
    or al, 0x00                         ; sample 1 hi=0
    mov [edi + 0], al
    mov [edi + 1], dl
    mov byte [edi + 2], 0x10            ; sample 1 lo=1
    mov byte [edi + 3], 0x00
.m_arp:
    ; Channel 1: Fast arpeggio note every row
    mov eax, ecx
    and eax, 7
    movzx edx, word [demo_mod_arp + eax*2]
    mov al, dh
    and al, 0x0F
    mov [edi + 4], al
    mov [edi + 5], dl
    mov byte [edi + 6], 0x10
    mov byte [edi + 7], 0x00
    add edi, 16
    inc ecx
    jmp .mp

.ms:
    ; Write 64-byte sawtooth sample right after pattern (offset 2108)
    mov edi, MEDIA_FILE_BUF + 1084 + 1024
    xor ecx, ecx
.mw:
    cmp ecx, 64
    jae .mgo
    mov eax, ecx
    shl eax, 2
    sub eax, 128
    mov [edi + ecx], al
    inc ecx
    jmp .mw
.mgo:
    mov esi, MEDIA_FILE_BUF
    mov ecx, 1084 + 1024 + 64
    call audio_open_mem
    mov byte [audio_loop], 1
    popad
    ret

; 5. MP3 Demo: decodes embedded real MPEG-1 Layer III stream (mp3_demo.inc)
audio_load_demo_mp3:
    pushad
    mov esi, mp3_demo_start
    mov ecx, MP3_DEMO_SIZE
    call audio_open_mem
    mov byte [audio_loop], 1
    popad
    ret

; ----------------------------------------------------------------------------
; audio_selftest: tests all 5 decoders at boot -> sets audio_selftest_mask
;   bit 0=WAV, bit 1=ADPCM, bit 2=QOA, bit 3=MOD, bit 4=MP3
; ----------------------------------------------------------------------------
audio_selftest:
    pushad
    mov byte [audio_selftest_mask], 0

    call audio_load_demo_synth
    cmp dword [audio_total_frames], 0
    je .t1
    or byte [audio_selftest_mask], 1
.t1:
    call audio_load_demo_adpcm
    cmp dword [audio_total_frames], 0
    je .t2
    or byte [audio_selftest_mask], 2
.t2:
    call audio_load_demo_qoa
    cmp dword [audio_total_frames], 0
    je .t3
    or byte [audio_selftest_mask], 4
.t3:
    call audio_load_demo_mod
    cmp dword [audio_total_frames], 0
    je .t4
    or byte [audio_selftest_mask], 8
.t4:
    call audio_load_demo_mp3
    cmp dword [audio_total_frames], 0
    je .t5
    or byte [audio_selftest_mask], 16
.t5:
    ; Smoke test AIFF decoder (bit 5 = 32): tiny valid 44.1 kHz mono 16-bit AIFF
    mov edi, MEDIA_FILE_BUF
    mov dword [edi + 0],  "FORM"
    mov eax, 4 + 8 + 18 + 8 + 8 + 64
    bswap eax
    mov [edi + 4], eax
    mov dword [edi + 8],  "AIFF"
    mov dword [edi + 12], "COMM"
    mov eax, 18
    bswap eax
    mov [edi + 16], eax
    mov word  [edi + 20], 0x0100        ; 1 ch BE
    mov dword [edi + 22], 0x20000000    ; 32 frames BE
    mov word  [edi + 26], 0x1000        ; 16-bit BE
    ; 44100.0 as 80-bit BE IEEE extended: 0x400E AC44 0000 0000 0000
    mov word  [edi + 28], 0x0E40
    mov word  [edi + 30], 0x44AC
    mov dword [edi + 32], 0
    mov word  [edi + 36], 0
    mov dword [edi + 38], "SSND"
    mov eax, 8 + 64
    bswap eax
    mov [edi + 42], eax
    mov dword [edi + 46], 0
    mov dword [edi + 50], 0
    mov esi, MEDIA_FILE_BUF
    mov ecx, 54 + 64
    call audio_open_mem
    jnc .done
    cmp dword [audio_codec], CODEC_AIFF
    jne .done
    cmp dword [audio_total_frames], 0
    je .done
    or byte [audio_selftest_mask], 32
.done:
    ; Reset playback cleanly after self-test
    mov dword [audio_total_frames], 0
    mov dword [audio_play_frame], 0
    mov dword [audio_pcm_wr_frame], 0
    mov byte [audio_mp3_stream], 0
    mov byte [audio_mp3_eof], 1
    mov dword [audio_codec], CODEC_NONE
    mov byte [audio_loop], 0
    mov dword [audio_src_rate], 48000
    mov dword [audio_src_ch], 2
    mov dword [audio_resamp_step], 0x00010000
    mov dword [audio_resamp_frac], 0
    mov eax, 48000
    call ac97_set_rate
    popad
    ret

; ----------------------------------------------------------------------------
; Audio Decoder Tables & State
; ----------------------------------------------------------------------------
ima_step_tab:
    dw 7,8,9,10,11,12,13,14,16,17,19,21,23,25,28,31
    dw 34,37,41,45,50,55,60,66,73,80,88,97,107,118,130,143
    dw 157,173,190,209,230,253,279,307,337,371,408,449,494,544,598,658
    dw 724,796,876,963,1060,1166,1282,1411,1552,1707,1878,2066,2272,2499,2749,3024
    dw 3327,3660,4026,4428,4871,5358,5894,6484,7132,7845,8630,9493,10442,11487,12635,13899
    dw 15289,16818,18500,20350,22385,24623,27086,29794,32767

ima_idx_tab:
    db -1,-1,-1,-1,2,4,6,8,-1,-1,-1,-1,2,4,6,8

; QOA dequantization table (16 scale factors x 8 residuals)
qoa_dequant_tab:
    dw   1,  -1,   3,  -3,   5,  -5,   7,  -7
    dw   5,  -5,  18, -18,  32, -32,  49, -49
    dw  16, -16,  53, -53,  95, -95, 147,-147
    dw  34, -34, 113,-113, 203,-203, 315,-315
    dw  63, -63, 210,-210, 378,-378, 588,-588
    dw 104,-104, 345,-345, 621,-621, 966,-966
    dw 158,-158, 528,-528, 950,-950,1477,-1477
    dw 228,-228, 760,-760,1368,-1368,2128,-2128
    dw 316,-316,1053,-1053,1895,-1895,2947,-2947
    dw 422,-422,1405,-1405,2529,-2529,3934,-3934
    dw 548,-548,1828,-1828,3290,-3290,5117,-5117
    dw 696,-696,2320,-2320,4176,-4176,6496,-6496
    dw 868,-868,2893,-2893,5207,-5207,8099,-8099
    dw 1064,-1064,3548,-3548,6386,-6386,9933,-9933
    dw 1286,-1286,4288,-4288,7718,-7718,12005,-12005
    dw 1536,-1536,5120,-5120,9216,-9216,14336,-14336

; Demo arpeggio phase increments (48 kHz 32-bit phase acc)
demo_arp_inc:
    dd 23456248, 29553013, 35144510, 46912496
    dd 35144510, 29553013, 26328640, 23456248
demo_mod_bass:  dw 856, 762, 679, 641
demo_mod_arp:   dw 428, 339, 285, 214, 285, 339, 381, 428
str_mod_title:  db "HackOS Cyber Chip", 0

audio_codec:         dd CODEC_NONE
audio_src_rate:      dd 48000
audio_src_ch:        dd 2
audio_total_frames:  dd 0
audio_play_frame:    dd 0
audio_pcm_wr_frame:  dd 0
audio_mp3_stream:    db 0
audio_mp3_eof:       db 1
aud_mp3_ptr:         dd 0
aud_mp3_len:         dd 0
audio_loop:          db 0
audio_selftest_mask: db 0
audio_forced_codec:  dd 0
audio_err_ptr:       dd str_ae_unk
audio_resamp_step:   dd 0x00010000
audio_resamp_frac:   dd 0

str_ae_flac:         db "FLAC detected (codec not installed)", 0
str_ae_ogg:          db "Ogg/Opus detected (codec not installed)", 0
str_ae_m4a:          db "M4A/AAC detected (codec not installed)", 0
str_ae_wma:          db "WMA/ASF detected (codec not installed)", 0
str_ae_mpeg2:        db "Layer I/II audio (Layer III only)", 0
str_ae_wavfmt:       db "Unsupported WAV codec tag", 0
str_ae_aiff:         db "Unsupported AIFF compression", 0
str_ae_unk:          db "Unsupported or invalid audio format", 0
str_ae_dec:          db "Audio decode failed (corrupt/empty)", 0

aud_in_ptr:          dd 0
aud_in_len:          dd 0
wav_fmt:             dw 0
wav_ch:              dw 0
wav_rate:            dd 48000
wav_bits:            dw 16
wav_align:           dw 4
wav_data_ptr:        dd 0
wav_data_len:        dd 0
wav_f32_scale:       dd 0x46FFFE00      ; 32767.0
wav_f32_tmp:         dd 0
adp_pred:            dd 0
adp_idx:             dd 0
adp_pred_r:          dd 0
adp_idx_r:           dd 0
aiff_ch:             dw 0
aiff_bits:           dw 0
aiff_data_ptr:       dd 0
aiff_data_len:       dd 0
aiff_ext_le:         times 10 db 0

qoa_ch:              dd 1
qoa_end:             dd 0
qoa_fsamp:           dd 0
qoa_spos:            dd 0
qoa_scnt:            dd 0
qoa_sfq:             dd 0
qoa_hi:              dd 0
qoa_lo:              dd 0
qoa_hist:            times 8 dd 0
qoa_wt:              times 8 dd 0

mod_song_len:        dd 1
mod_pat_base:        dd 0
mod_ord:             dd 0
mod_row:             dd 0
mod_speed:           dd 6
mod_bpm:             dd 125
mod_c_samp:          times 4 dd 0
mod_c_pos:           times 4 dd 0
mod_c_inc:           times 4 dd 0
mod_c_vol:           times 4 dd 0
