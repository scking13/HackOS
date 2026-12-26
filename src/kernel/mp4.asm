; ============================================================================
; HackOS 95 - Pure-Assembly MP4 (ISOBMFF) & H.264 Annex-B Demuxer (v0.16)
; ============================================================================
; Parses both fast-start & trailing-moov MP4/M4V/MOV files (avc1/avc3 + avcC,
; stts/stsc/stco/co64/stsz) and raw Annex-B .h264/.264 elementary streams.
; Populates MP4_SAMPLE_TAB (131,072 x 8 B: {u32 file_off, u32 byte_len}).
; ============================================================================

MP4_MAX_SAMPLES     equ 131072
MP4_MAX_CHUNKS      equ 32768
MP4_MAX_STSC        equ 4096

; Scratch sub-arenas inside H264_WORK_BUF (512 KB @ 0x03F80000)
MP4_CO_TAB          equ (H264_WORK_BUF + 0x00000)   ; 32768 x 4 B chunk offsets (128 KB)
MP4_STSC_TAB        equ (H264_WORK_BUF + 0x20000)   ; 4096 x 8 B (first_chunk, spc) (32 KB)
MP4_SZ_TAB          equ (H264_WORK_BUF + 0x28000)   ; 32768 x 4 B sample sizes (128 KB)

; ----------------------------------------------------------------------------
; h264_probe_mem: ESI=buf, ECX=len -> CF=1 if MP4 (ftyp) or Annex-B H.264
; ----------------------------------------------------------------------------
h264_probe_mem:
    push eax
    push ebx
    push ecx
    push esi
    cmp ecx, 12
    jb .no

    ; 1. ISOBMFF MP4 / M4V / MOV ("ftyp" at offset +4)
    cmp dword [esi + 4], "ftyp"
    je .yes

    ; 2. Annex-B start code in first 16 bytes with valid SPS/PPS/IDR/SLICE NAL
    mov ebx, ecx
    cmp ebx, 16
    jbe .sc_l
    mov ebx, 16
.sc_l:
    cmp ebx, 4
    jb .no
    cmp byte [esi + 0], 0
    jne .sc_nx
    cmp byte [esi + 1], 0
    jne .sc_nx
    cmp byte [esi + 2], 1
    jne .sc_4
    mov al, [esi + 3]
    jmp .chk_nal
.sc_4:
    cmp byte [esi + 2], 0
    jne .sc_nx
    cmp byte [esi + 3], 1
    jne .sc_nx
    cmp ebx, 5
    jb .no
    mov al, [esi + 4]
.chk_nal:
    test al, 0x80                       ; forbidden_zero_bit must be 0
    jnz .sc_nx
    and al, 0x1F                        ; nal_unit_type
    cmp al, 7                           ; SPS
    je .yes
    cmp al, 8                           ; PPS
    je .yes
    cmp al, 5                           ; IDR
    je .yes
    cmp al, 9                           ; AUD
    je .yes
    cmp al, 1                           ; Non-IDR slice
    je .yes
.sc_nx:
    inc esi
    dec ebx
    jmp .sc_l
.no:
    pop esi
    pop ecx
    pop ebx
    pop eax
    clc
    ret
.yes:
    pop esi
    pop ecx
    pop ebx
    pop eax
    stc
    ret

; Helper: read big-endian u32 at [ESI] -> EAX
mp4_be32:
    mov eax, [esi]
    bswap eax
    ret

; Helper: read big-endian u16 at [ESI] -> EAX
mp4_be16:
    movzx eax, word [esi]
    xchg al, ah
    ret

; Helper: find child box with 4CC EDX in [ESI..EBP)
; Output: CF=1 -> ESI=payload_start, EBP=box_end (clobbers EAX, EBX)
mp4_find_box:
    push ecx
    push esi
.l:
    lea eax, [esi + 8]
    cmp eax, ebp
    ja .nf
    call mp4_be32                       ; box size
    mov ebx, eax
    mov ecx, [esi + 4]                  ; box tag (raw bytes in LE dword)
    cmp ebx, 1
    jne .chk_sz0
    ; 64-bit extended size
    lea eax, [esi + 16]
    cmp eax, ebp
    ja .nf
    mov ebx, [esi + 12]                 ; low 32 bits BE
    bswap ebx
    cmp ebx, 16
    jb .nf
    lea eax, [esi + ebx]
    cmp eax, ebp
    ja .nf
    cmp ecx, edx
    jne .nx
    add esi, 16
    mov ebp, eax
    pop eax                             ; discard old esi
    pop ecx
    stc
    ret
.chk_sz0:
    test ebx, ebx
    jnz .chk_norm
    mov eax, ebp                        ; size 0 = extends to end
    jmp .cmp_tag
.chk_norm:
    cmp ebx, 8
    jb .nf
    lea eax, [esi + ebx]
    cmp eax, ebp
    ja .nf
.cmp_tag:
    cmp ecx, edx
    jne .nx
    add esi, 8
    mov ebp, eax
    pop eax
    pop ecx
    stc
    ret
.nx:
    mov esi, eax
    jmp .l
.nf:
    pop esi
    pop ecx
    clc
    ret

; ----------------------------------------------------------------------------
; mp4_parse_mem: ESI=buf, ECX=len -> CF=1 on valid H.264/avc1 video track
; ----------------------------------------------------------------------------
mp4_parse_mem:
    pushad
    mov [mp4_base], esi
    mov [mp4_len], ecx
    lea eax, [esi + ecx]
    mov [mp4_end], eax
    mov dword [mp4_sample_count], 0
    mov dword [mp4_nal_len_sz], 4
    mov byte [mp4_is_annexb], 0
    mov dword [h264_fps], 15
    mov byte [mp4_got_video], 0

    ; Find top-level "moov"
    mov ebp, [mp4_end]
    mov edx, "moov"
    call mp4_find_box
    jnc .err_no_moov
    mov [mp4_moov_s], esi
    mov [mp4_moov_e], ebp

    ; Walk each "trak" inside "moov"
    mov [mp4_trak_cur], esi
.trak_loop:
    mov esi, [mp4_trak_cur]
    mov ebp, [mp4_moov_e]
    mov edx, "trak"
    call mp4_find_box
    jnc .trak_done
    mov [mp4_trak_cur], ebp             ; next trak start

    ; mdia
    mov edx, "mdia"
    call mp4_find_box
    jnc .trak_loop
    mov [mp4_mdia_s], esi
    mov [mp4_mdia_e], ebp

    ; Optional mdhd -> timescale
    mov dword [mp4_timescale], 15000
    mov edx, "mdhd"
    call mp4_find_box
    jnc .no_mdhd
    mov al, [esi + 0]                   ; version
    cmp al, 1
    jne .mdhd_v0
    lea eax, [esi + 24]
    cmp eax, ebp
    ja .no_mdhd
    push esi
    add esi, 20
    call mp4_be32
    pop esi
    jmp .mdhd_st
.mdhd_v0:
    lea eax, [esi + 16]
    cmp eax, ebp
    ja .no_mdhd
    push esi
    add esi, 12
    call mp4_be32
    pop esi
.mdhd_st:
    test eax, eax
    jz .no_mdhd
    mov [mp4_timescale], eax
.no_mdhd:

    ; minf -> stbl
    mov esi, [mp4_mdia_s]
    mov ebp, [mp4_mdia_e]
    mov edx, "minf"
    call mp4_find_box
    jnc .trak_loop
    mov edx, "stbl"
    call mp4_find_box
    jnc .trak_loop
    mov [mp4_stbl_s], esi
    mov [mp4_stbl_e], ebp

    ; stsd -> look for avc1 / avc3
    mov edx, "stsd"
    call mp4_find_box
    jnc .trak_loop
    add esi, 8                          ; skip version/flags(4) + entry_count(4)
    cmp esi, ebp
    jae .trak_loop
    mov [mp4_stsd_s], esi
    mov [mp4_stsd_e], ebp
    mov edx, "avc1"
    call mp4_find_box
    jc .got_avc
    mov esi, [mp4_stsd_s]
    mov ebp, [mp4_stsd_e]
    mov edx, "avc3"
    call mp4_find_box
    jnc .trak_loop
.got_avc:
    ; Skip 78-byte VisualSampleEntry fixed fields -> child boxes (avcC)
    add esi, 78
    cmp esi, ebp
    jae .trak_loop
    mov edx, "avcC"
    call mp4_find_box
    jnc .trak_loop

    ; Parse avcC: [4]=lenSizeMinusOne, [5]=numSPS|0xE0, SPS..., numPPS, PPS...
    lea eax, [esi + 7]
    cmp eax, ebp
    ja .trak_loop
    movzx eax, byte [esi + 4]
    and eax, 3
    inc eax
    mov [mp4_nal_len_sz], eax

    movzx ecx, byte [esi + 5]
    and ecx, 0x1F                       ; numSPS
    add esi, 6
    mov [mp4_avcc_end], ebp
.sps_l:
    test ecx, ecx
    jz .sps_d
    lea eax, [esi + 2]
    cmp eax, [mp4_avcc_end]
    ja .err_bad
    call mp4_be16                       ; sps_len
    add esi, 2
    lea ebx, [esi + eax]
    cmp ebx, [mp4_avcc_end]
    ja .err_bad
    push ecx
    push ebx
    mov ecx, eax
    call h264_parse_sps_nal
    pop ebx
    pop ecx
    jnc .err_sps
    mov esi, ebx
    dec ecx
    jmp .sps_l
.sps_d:
    cmp esi, [mp4_avcc_end]
    jae .err_bad
    movzx ecx, byte [esi]               ; numPPS
    inc esi
.pps_l:
    test ecx, ecx
    jz .pps_d
    lea eax, [esi + 2]
    cmp eax, [mp4_avcc_end]
    ja .err_bad
    call mp4_be16                       ; pps_len
    add esi, 2
    lea ebx, [esi + eax]
    cmp ebx, [mp4_avcc_end]
    ja .err_bad
    push ecx
    push ebx
    mov ecx, eax
    call h264_parse_pps_nal
    pop ebx
    pop ecx
    jnc .err_pps
    mov esi, ebx
    dec ecx
    jmp .pps_l
.pps_d:
    mov byte [mp4_got_video], 1

    ; Optional stts -> compute FPS
    mov esi, [mp4_stbl_s]
    mov ebp, [mp4_stbl_e]
    mov edx, "stts"
    call mp4_find_box
    jnc .no_stts
    lea eax, [esi + 16]
    cmp eax, ebp
    ja .no_stts
    add esi, 12                         ; skip ver/flags(4)+count(4)+sample_count(4)
    call mp4_be32                       ; sample_delta
    test eax, eax
    jz .no_stts
    mov ebx, eax
    mov eax, [mp4_timescale]
    xor edx, edx
    div ebx
    cmp eax, 1
    jae .fps_lo
    mov eax, 1
.fps_lo:
    cmp eax, 60
    jbe .fps_hi
    mov eax, 60
.fps_hi:
    mov [h264_fps], eax
.no_stts:

    ; Parse stsz (sample sizes)
    mov dword [mp4_sz_cnt], 0
    mov dword [mp4_sz_const], 0
    mov esi, [mp4_stbl_s]
    mov ebp, [mp4_stbl_e]
    mov edx, "stsz"
    call mp4_find_box
    jnc .err_bad
    add esi, 4                          ; skip ver/flags
    call mp4_be32
    mov [mp4_sz_const], eax
    add esi, 4
    call mp4_be32
    cmp eax, MP4_MAX_CHUNKS
    jbe .sz_cl
    mov eax, MP4_MAX_CHUNKS
.sz_cl:
    mov [mp4_sz_cnt], eax
    add esi, 4
    cmp dword [mp4_sz_const], 0
    jne .sz_done
    mov ecx, [mp4_sz_cnt]
    mov edi, MP4_SZ_TAB
.sz_l:
    test ecx, ecx
    jz .sz_done
    call mp4_be32
    stosd
    add esi, 4
    dec ecx
    jmp .sz_l
.sz_done:

    ; Parse stco (or co64) chunk offsets
    mov dword [mp4_co_cnt], 0
    mov esi, [mp4_stbl_s]
    mov ebp, [mp4_stbl_e]
    mov edx, "stco"
    call mp4_find_box
    jnc .try_co64
    add esi, 4
    call mp4_be32
    cmp eax, MP4_MAX_CHUNKS
    jbe .co_cl
    mov eax, MP4_MAX_CHUNKS
.co_cl:
    mov [mp4_co_cnt], eax
    add esi, 4
    mov ecx, eax
    mov edi, MP4_CO_TAB
.co_l:
    test ecx, ecx
    jz .co_done
    call mp4_be32
    stosd
    add esi, 4
    dec ecx
    jmp .co_l
.try_co64:
    mov esi, [mp4_stbl_s]
    mov ebp, [mp4_stbl_e]
    mov edx, "co64"
    call mp4_find_box
    jnc .err_bad
    add esi, 4
    call mp4_be32
    cmp eax, MP4_MAX_CHUNKS
    jbe .c64_cl
    mov eax, MP4_MAX_CHUNKS
.c64_cl:
    mov [mp4_co_cnt], eax
    add esi, 4
    mov ecx, eax
    mov edi, MP4_CO_TAB
.c64_l:
    test ecx, ecx
    jz .co_done
    add esi, 4                          ; skip upper 32 bits (files < 4 GB)
    call mp4_be32
    stosd
    add esi, 4
    dec ecx
    jmp .c64_l
.co_done:

    ; Parse stsc (sample-to-chunk runs)
    mov dword [mp4_stsc_cnt], 0
    mov esi, [mp4_stbl_s]
    mov ebp, [mp4_stbl_e]
    mov edx, "stsc"
    call mp4_find_box
    jnc .err_bad
    add esi, 4
    call mp4_be32
    cmp eax, MP4_MAX_STSC
    jbe .sc_cl
    mov eax, MP4_MAX_STSC
.sc_cl:
    mov [mp4_stsc_cnt], eax
    add esi, 4
    mov ecx, eax
    mov edi, MP4_STSC_TAB
.sc_l:
    test ecx, ecx
    jz .build_tab
    call mp4_be32                       ; first_chunk (1-based)
    stosd
    add esi, 4
    call mp4_be32                       ; samples_per_chunk
    stosd
    add esi, 8                          ; skip sample_desc_idx
    dec ecx
    jmp .sc_l

    ; Build flat MP4_SAMPLE_TAB[{u32 file_off, u32 byte_len}]
.build_tab:
    xor ebx, ebx                        ; sample_idx = 0
    xor edx, edx                        ; chunk_idx = 0 (0-based)
    xor ebp, ebp                        ; stsc_idx = 0
    mov edi, MP4_SAMPLE_TAB
.ch_loop:
    cmp edx, [mp4_co_cnt]
    jae .built
    cmp ebx, [mp4_sz_cnt]
    jae .built
    ; Advance stsc_idx if next entry starts at chunk_idx+1
    mov eax, ebp
    inc eax
    cmp eax, [mp4_stsc_cnt]
    jae .sc_cur
    mov ecx, [MP4_STSC_TAB + eax*8]     ; next first_chunk (1-based)
    lea esi, [edx + 1]
    cmp esi, ecx
    jb .sc_cur
    mov ebp, eax
.sc_cur:
    mov ecx, [MP4_STSC_TAB + ebp*8 + 4] ; samples_per_chunk
    mov esi, [MP4_CO_TAB + edx*4]       ; file offset for this chunk
.s_in_ch:
    test ecx, ecx
    jz .next_ch
    cmp ebx, [mp4_sz_cnt]
    jae .built
    cmp ebx, MP4_MAX_SAMPLES
    jae .built
    mov eax, [mp4_sz_const]
    test eax, eax
    jnz .got_sz
    mov eax, [MP4_SZ_TAB + ebx*4]
.got_sz:
    mov [edi + 0], esi                  ; file offset
    mov [edi + 4], eax                  ; sample size
    add esi, eax
    add edi, 8
    inc ebx
    dec ecx
    jmp .s_in_ch
.next_ch:
    inc edx
    jmp .ch_loop

.built:
    mov [mp4_sample_count], ebx
    test ebx, ebx
    jz .err_bad
    popad
    stc
    ret

.trak_done:
    cmp byte [mp4_got_video], 1
    je .err_bad
    mov dword [h264_err_ptr], str_h264_err_codec
    jmp .fail
.err_no_moov:
    mov dword [h264_err_ptr], str_h264_err_mp4
    jmp .fail
.err_sps:
    jmp .fail
.err_pps:
    jmp .fail
.err_bad:
    mov dword [h264_err_ptr], str_h264_err_mp4
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; annexb_index_mem: ESI=buf, ECX=len -> CF=1, populates MP4_SAMPLE_TAB w/ NALs
; ----------------------------------------------------------------------------
annexb_index_mem:
    pushad
    mov [mp4_base], esi
    mov [mp4_len], ecx
    lea eax, [esi + ecx]
    mov [mp4_end], eax
    mov dword [mp4_sample_count], 0
    mov byte [mp4_is_annexb], 1
    mov dword [h264_fps], 15

    mov ebx, esi                        ; scan ptr
    mov ebp, eax                        ; end
    mov edi, MP4_SAMPLE_TAB
    xor edx, edx                        ; prev_nal_start (0 if none)
.scan:
    lea eax, [ebx + 3]
    cmp eax, ebp
    ja .flush_last
    cmp byte [ebx + 0], 0
    jne .nx
    cmp byte [ebx + 1], 0
    jne .nx
    cmp byte [ebx + 2], 1
    jne .chk4
    mov eax, 3
    jmp .found_sc
.chk4:
    lea eax, [ebx + 4]
    cmp eax, ebp
    ja .flush_last
    cmp byte [ebx + 2], 0
    jne .nx
    cmp byte [ebx + 3], 1
    jne .nx
    mov eax, 4
.found_sc:
    ; Close previous NAL if active
    test edx, edx
    jz .open_new
    push eax
    push ebx
    mov ecx, ebx
    sub ecx, edx
    call .record_nal
    pop ebx
    pop eax
.open_new:
    lea edx, [ebx + eax]
    mov ebx, edx
    jmp .scan
.nx:
    inc ebx
    jmp .scan

.flush_last:
    test edx, edx
    jz .done
    mov ecx, ebp
    sub ecx, edx
    call .record_nal
.done:
    cmp dword [mp4_sample_count], 0
    je .fail
    popad
    stc
    ret
.fail:
    mov dword [h264_err_ptr], str_h264_err_nal
    popad
    clc
    ret

; Internal: EDX=nal_start, ECX=nal_len (parses SPS/PPS immediately, indexes slices)
.record_nal:
    test ecx, ecx
    jle .rn_d
    mov al, [edx]
    and al, 0x1F
    cmp al, 7                           ; SPS
    jne .rn_pps
    push edx
    push ecx
    push edi
    mov esi, edx
    call h264_parse_sps_nal
    pop edi
    pop ecx
    pop edx
    ret
.rn_pps:
    cmp al, 8                           ; PPS
    jne .rn_sl
    push edx
    push ecx
    push edi
    mov esi, edx
    call h264_parse_pps_nal
    pop edi
    pop ecx
    pop edx
    ret
.rn_sl:
    cmp al, 1                           ; Non-IDR slice
    je .rn_add
    cmp al, 5                           ; IDR slice
    jne .rn_d
.rn_add:
    cmp dword [mp4_sample_count], MP4_MAX_SAMPLES
    jae .rn_d
    mov eax, edx
    sub eax, [mp4_base]
    mov [edi + 0], eax
    mov [edi + 4], ecx
    add edi, 8
    inc dword [mp4_sample_count]
.rn_d:
    ret

; ----------------------------------------------------------------------------
; MP4 / Annex-B Demuxer State
; ----------------------------------------------------------------------------
mp4_base:           dd 0
mp4_len:            dd 0
mp4_end:            dd 0
mp4_moov_s:         dd 0
mp4_moov_e:         dd 0
mp4_trak_cur:       dd 0
mp4_mdia_s:         dd 0
mp4_mdia_e:         dd 0
mp4_stbl_s:         dd 0
mp4_stbl_e:         dd 0
mp4_stsd_s:         dd 0
mp4_stsd_e:         dd 0
mp4_avcc_end:       dd 0
mp4_timescale:      dd 15000
mp4_nal_len_sz:     dd 4
mp4_sz_const:       dd 0
mp4_sz_cnt:         dd 0
mp4_co_cnt:         dd 0
mp4_stsc_cnt:       dd 0
mp4_sample_count:   dd 0
mp4_got_video:      db 0
mp4_is_annexb:      db 0
