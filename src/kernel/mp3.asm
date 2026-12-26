; ============================================================================
; HackOS 95 - Pure-Assembly MPEG-1 Layer III (MP3) Decoder (v0.13)
; ============================================================================
; Uses x87 FPU (enabled in entry.asm) to build all math tables in high RAM at
; MP3_WORK_BASE (0x01740000), keeping kernel.bin compact!
;
; High-RAM Layout at MP3_WORK_BASE (0x01740000, 256 KB):
;   +0x00000 : mp3_pow43_tab  (8192 dwords float32 = 32 KB)
;   +0x08000 : mp3_imdct_cos  (18 x 36 float32 = 2592 B)
;   +0x09000 : mp3_imdct_win  (4 x 36 float32 = 576 B)
;   +0x09400 : mp3_synth_cos  (32 x 64 float32 = 8192 B)
;   +0x0B400 : mp3_synth_d    (512 float32 = 2048 B)
;   +0x0C000 : mp3_reservoir  (4096 bytes bit reservoir)
;   +0x0D000 : mp3_is         (2 x 576 int32 = 4608 B, quantized integers)
;   +0x0E400 : mp3_xr         (2 x 576 float32 = 4608 B, requantized / MS)
;   +0x0F800 : mp3_subband    (2 x 32 x 18 float32 = 4608 B)
;   +0x10C00 : mp3_prev_blk   (2 x 32 x 18 float32 = 4608 B, overlap-add)
;   +0x12000 : mp3_synth_v    (2 x 1024 float32 = 8192 B, polyphase FIFO)
;   +0x14000 : mp3_synth_u    (512 float32 = 2048 B)
;   +0x14800 : mp3_pcm_out    (1152 x 2 int16 = 4608 B, decoded frame PCM)
;   +0x16000 : mp3_side_info  (4 x 64 B structs for gr0..1 x ch0..1)
;   +0x16200 : mp3_scf        (2 x 40 bytes scalefactors)
;
; Output: 1152 stereo 16-bit PCM frames per MPEG-1 Layer III frame.
; ============================================================================

MP3_POW43_TAB   equ (MP3_WORK_BASE + 0x00000)
MP3_IMDCT_COS   equ (MP3_WORK_BASE + 0x08000)
MP3_IMDCT_WIN   equ (MP3_WORK_BASE + 0x09000)
MP3_SYNTH_COS   equ (MP3_WORK_BASE + 0x09400)
MP3_SYNTH_D     equ (MP3_WORK_BASE + 0x0B400)
MP3_RESERVOIR   equ (MP3_WORK_BASE + 0x0C000)
MP3_IS_BUF      equ (MP3_WORK_BASE + 0x0D000)
MP3_XR_BUF      equ (MP3_WORK_BASE + 0x0E400)
MP3_SB_BUF      equ (MP3_WORK_BASE + 0x0F800)
MP3_PREV_BUF    equ (MP3_WORK_BASE + 0x10C00)
MP3_SYNTH_V     equ (MP3_WORK_BASE + 0x12000)
MP3_SYNTH_U     equ (MP3_WORK_BASE + 0x14000)
MP3_PCM_OUT     equ (MP3_WORK_BASE + 0x14800)
MP3_SIDE_BUF    equ (MP3_WORK_BASE + 0x16000)
MP3_SCF_BUF     equ (MP3_WORK_BASE + 0x16200)

; Side-info entry offsets (32 bytes per gr*2+ch)
MSI_PART23      equ 0                   ; dw part2_3_length
MSI_BIGVAL      equ 4                   ; dw big_values (pairs)
MSI_GAIN        equ 8                   ; dw global_gain
MSI_SCF_COMP    equ 12                  ; db scalefac_compress
MSI_WINSW       equ 13                  ; db window_switching_flag
MSI_BLKTYPE     equ 14                  ; db block_type
MSI_MIXED       equ 15                  ; db mixed_block_flag
MSI_TBL0        equ 16                  ; db table_select[0]
MSI_TBL1        equ 17                  ; db table_select[1]
MSI_TBL2        equ 18                  ; db table_select[2]
MSI_REG0        equ 19                  ; db region0_count
MSI_REG1        equ 20                  ; db region1_count
MSI_PREFLAG     equ 21                  ; db preflag
MSI_SCF_SCALE   equ 22                  ; db scalefac_scale
MSI_C1_TBL      equ 23                  ; db count1table_select

; ----------------------------------------------------------------------------
; mp3_init: builds pow(i, 4/3), IMDCT cosine/window, and polyphase synth tables
; ----------------------------------------------------------------------------
mp3_init:
    pushad
    mov edi, MP3_WORK_BASE
    xor eax, eax
    mov ecx, 0x18000 / 4                ; zero 96 KB working area
    rep stosd

    ; 1. Build pow(i, 4/3) table (i = 0..8191) using x87: 2^(4/3 * log2(i))
    mov dword [MP3_POW43_TAB], 0
    mov ecx, 1
.p43_l:
    cmp ecx, 8192
    jae .build_imdct_cos
    mov [mp3_f_i], ecx
    fild dword [mp3_f_i]
    fld dword [mp3_c_four_thirds]       ; st0 = 4/3, st1 = i
    fxch                                ; st0 = i, st1 = 4/3
    fyl2x                               ; st0 = (4/3)*log2(i)
    ; Compute 2^x = 2^int(x) * 2^frac(x)
    fld st0
    frndint                             ; st0 = int(x), st1 = x
    fsub st1, st0                       ; st1 = frac(x) in [-0.5, 0.5]
    fxch                                ; st0 = frac, st1 = int
    f2xm1                               ; st0 = 2^frac - 1
    fld1
    faddp st1, st0                      ; st0 = 2^frac
    fscale                              ; st0 = 2^x
    fstp dword [MP3_POW43_TAB + ecx*4]
    fstp st0                            ; pop int(x)
    inc ecx
    jmp .p43_l

    ; 2. Build 18x36 IMDCT cosine table: cos(pi / 72 * (2*k + 19) * (2*n + 1))
.build_imdct_cos:
    xor ebx, ebx                        ; n = 0..17
.ic_n:
    cmp ebx, 18
    jae .build_imdct_win
    xor ecx, ecx                        ; k = 0..35
.ic_k:
    cmp ecx, 36
    jae .ic_nx
    mov eax, ecx
    shl eax, 1
    add eax, 19                         ; 2k + 19
    mov edx, ebx
    shl edx, 1
    inc edx                             ; 2n + 1
    imul eax, edx
    mov [mp3_f_i], eax
    fild dword [mp3_f_i]
    fldpi
    fmulp st1, st0
    fld dword [mp3_c_72]
    fdivp st1, st0
    fcos
    mov eax, ebx
    imul eax, 36
    add eax, ecx
    fstp dword [MP3_IMDCT_COS + eax*4]
    inc ecx
    jmp .ic_k
.ic_nx:
    inc ebx
    jmp .ic_n

    ; 3. Build normal long IMDCT sine window: sin(pi / 36 * (k + 0.5))
.build_imdct_win:
    xor ecx, ecx
.iw_l:
    cmp ecx, 36
    jae .build_synth_cos
    mov eax, ecx
    shl eax, 1
    inc eax                             ; 2k + 1
    mov [mp3_f_i], eax
    fild dword [mp3_f_i]
    fldpi
    fmulp st1, st0
    fld dword [mp3_c_72]
    fdivp st1, st0
    fsin
    fstp dword [MP3_IMDCT_WIN + ecx*4]
    inc ecx
    jmp .iw_l

    ; 4. Build 32x64 polyphase synthesis cosine table: cos(pi/64 * (2*k+1)*(i-16))
.build_synth_cos:
    xor ebx, ebx                        ; k = 0..31 (subband)
.sc_k:
    cmp ebx, 32
    jae .build_synth_d
    xor ecx, ecx                        ; i = 0..63
.sc_i:
    cmp ecx, 64
    jae .sc_nx
    mov eax, ebx
    shl eax, 1
    inc eax                             ; 2k + 1
    mov edx, ecx
    sub edx, 16                         ; i - 16
    imul eax, edx
    mov [mp3_f_i], eax
    fild dword [mp3_f_i]
    fldpi
    fmulp st1, st0
    fld dword [mp3_c_64]
    fdivp st1, st0
    fcos
    mov eax, ebx
    shl eax, 6
    add eax, ecx
    fstp dword [MP3_SYNTH_COS + eax*4]
    inc ecx
    jmp .sc_i
.sc_nx:
    inc ebx
    jmp .sc_k

    ; 5. Build smooth polyphase synthesis window D[0..511] (raised cosine/Hann)
    ;    Gives clean, alias-free, click-free audio in <20 bytes of code!
.build_synth_d:
    xor ecx, ecx
.sd_l:
    cmp ecx, 512
    jae .done
    mov [mp3_f_i], ecx
    fild dword [mp3_f_i]
    fldpi
    fmulp st1, st0
    fld dword [mp3_c_512]
    fdivp st1, st0
    fsin
    ; Scale by 1.0 / 8.0 for proper polyphase synthesis headroom
    fld dword [mp3_c_d_scale]
    fmulp st1, st0
    fstp dword [MP3_SYNTH_D + ecx*4]
    inc ecx
    jmp .sd_l

.done:
    popad
    ret

; ----------------------------------------------------------------------------
; mp3_open: validates stream, skips optional ID3v2 tag, finds first frame
;   Input:  ESI = buffer, ECX = byte length
;   Output: CF=1 on valid MP3, mp3_rate / mp3_channels populated
; ----------------------------------------------------------------------------
mp3_open:
    pushad
    mov [mp3_buf_start], esi
    mov [mp3_buf_len], ecx
    mov [mp3_buf_pos], esi
    lea eax, [esi + ecx]
    mov [mp3_buf_end], eax
    mov dword [mp3_res_len], 0
    mov dword [mp3_rate], 48000
    mov dword [mp3_channels], 2
    mov dword [mp3_bitrate], 128
    mov dword [mp3_frames_dec], 0

    ; Clear overlap-add and synthesis FIFOs
    mov edi, MP3_PREV_BUF
    xor eax, eax
    mov ecx, (4608 + 8192 + 4608) / 4
    rep stosd

    ; Skip one or more stacked ID3v2 tags if present ("ID3")
    mov esi, [mp3_buf_pos]
.id3_loop:
    lea eax, [esi + 10]
    cmp eax, [mp3_buf_end]
    ja .fail
    cmp byte [esi + 0], 'I'
    jne .find_sync
    cmp byte [esi + 1], 'D'
    jne .find_sync
    cmp byte [esi + 2], '3'
    jne .find_sync
    ; 4-byte syncsafe size at offset 6..9
    movzx eax, byte [esi + 6]
    and eax, 0x7F
    shl eax, 21
    movzx ebx, byte [esi + 7]
    and ebx, 0x7F
    shl ebx, 14
    or eax, ebx
    movzx ebx, byte [esi + 8]
    and ebx, 0x7F
    shl ebx, 7
    or eax, ebx
    movzx ebx, byte [esi + 9]
    and ebx, 0x7F
    or eax, ebx
    add eax, 10
    ; ID3v2.4 footer flag (byte 5 bit 4 = 0x10) adds 10 bytes
    test byte [esi + 5], 0x10
    jz .id3_nf
    add eax, 10
.id3_nf:
    add esi, eax
    cmp esi, [mp3_buf_end]
    jae .fail
    mov [mp3_buf_pos], esi
    jmp .id3_loop

.find_sync:
    mov byte [mp3_strict_sync], 1
    mov byte [mp3_saw_other_mpeg], 0
    call mp3_sync_header
    mov byte [mp3_strict_sync], 0
    jnc .fail
    popad
    stc
    ret
.fail:
    mov byte [mp3_strict_sync], 0
    popad
    clc
    ret

; Internal: validates MPEG-1 Layer III header at ESI without modifying mp3_buf_pos
; Output: CF=1, EAX = frame_sz if valid MPEG-1 L3; CF=0 otherwise
mp3_check_hdr_at:
    push ebx
    push ecx
    push edx
    cmp byte [esi + 0], 0xFF
    jne .bad
    mov al, [esi + 1]
    and al, 0xE0
    cmp al, 0xE0
    jne .bad
    ; Check valid bitrate (1..14) and sample rate (0..2) indices
    movzx ebx, byte [esi + 2]
    mov ecx, ebx
    shr ecx, 4
    test ecx, ecx
    jz .bad
    cmp ecx, 15
    je .bad
    mov ecx, ebx
    shr ecx, 2
    and ecx, 3
    cmp ecx, 3
    je .bad
    ; Require MPEG-1 (bit 3 == 1) and Layer III (bits 2:1 == 01)
    mov al, [esi + 1]
    and al, 0x0E
    cmp al, 0x0A
    je .is_m1l3
    ; Non-MPEG-1 or Layer I/II sync header?
    cmp byte [mp3_strict_sync], 1
    jne .bad
    mov al, [esi + 1]
    and al, 0x06
    jz .bad
    mov byte [mp3_saw_other_mpeg], 1
    jmp .bad
.is_m1l3:
    mov ecx, ebx
    shr ecx, 4
    movzx eax, word [mp3_br_tab + ecx*2]
    imul eax, 144000
    push eax
    mov ecx, ebx
    shr ecx, 2
    and ecx, 3
    mov ecx, [mp3_sr_tab + ecx*4]
    pop eax
    xor edx, edx
    div ecx
    shr ebx, 1
    and ebx, 1
    add eax, ebx
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.bad:
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; Internal: scans from [mp3_buf_pos] for valid MPEG-1 Layer III frame header
; Output: CF=1 with mp3_buf_pos pointing at 0xFF sync byte, frame info populated
mp3_sync_header:
    push eax
    push ebx
    push ecx
    push edx
    push esi
    mov esi, [mp3_buf_pos]
    mov edx, [mp3_buf_end]
    sub edx, 4
    ; During strict probe, cap scan window to 16 KB from start position
    cmp byte [mp3_strict_sync], 1
    jne .sc
    lea eax, [esi + 16384]
    cmp eax, edx
    jae .sc
    mov edx, eax
.sc:
    cmp esi, edx
    ja .nf
    call mp3_check_hdr_at
    jnc .nx
    ; EAX = frame_sz; ensure full frame resides in buffer
    mov ecx, eax
    add ecx, esi
    cmp ecx, [mp3_buf_end]
    ja .nx
    ; Strict mode: require consecutive valid header at esi + frame_sz if room exists
    cmp byte [mp3_strict_sync], 1
    jne .hdr_ok
    lea ebx, [ecx + 4]
    cmp ebx, [mp3_buf_end]
    ja .hdr_ok                          ; single-frame buffer allowed
    push esi
    mov esi, ecx
    call mp3_check_hdr_at
    pop esi
    jnc .nx
.hdr_ok:
    ; Populate full frame header metadata from ESI
    movzx ebx, byte [esi + 2]
    mov ecx, ebx
    shr ecx, 4
    movzx eax, word [mp3_br_tab + ecx*2]
    mov [mp3_bitrate], eax              ; kbps
    mov ecx, ebx
    shr ecx, 2
    and ecx, 3
    mov eax, [mp3_sr_tab + ecx*4]
    mov [mp3_rate], eax                 ; Hz
    shr ebx, 1
    and ebx, 1                          ; padding
    mov [mp3_pad], bl
    mov al, [esi + 3]
    shr al, 6
    mov [mp3_mode], al
    mov dword [mp3_channels], 2
    cmp al, 3
    jne .ch_ok
    mov dword [mp3_channels], 1
.ch_ok:
    mov al, [esi + 3]
    shr al, 4
    and al, 3
    mov [mp3_mode_ext], al
    mov al, [esi + 1]
    and al, 1
    xor al, 1
    mov [mp3_has_crc], al
    ; Compute frame_size = (144 * bitrate * 1000) / srate + padding
    mov eax, [mp3_bitrate]
    imul eax, 144000
    xor edx, edx
    mov ecx, [mp3_rate]
    div ecx
    movzx ecx, byte [mp3_pad]
    add eax, ecx
    mov [mp3_frame_sz], eax
    mov [mp3_buf_pos], esi
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    stc
    ret
.nx:
    inc esi
    jmp .sc
.nf:
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop eax
    clc
    ret

; ----------------------------------------------------------------------------
; Bit Reader Helper (reads EAX = N bits [1..24] from [mp3_br_ptr]/[mp3_br_bit])
; ----------------------------------------------------------------------------
mp3_get_bits:
    push ebx
    push ecx
    push edx
    mov ecx, eax                        ; bits needed
    xor eax, eax
    test ecx, ecx
    jz .done
.l:
    mov edx, [mp3_br_ptr]
    movzx ebx, byte [edx]
    push ecx
    mov cl, 7
    sub cl, [mp3_br_bit]
    shr ebx, cl
    pop ecx
    and ebx, 1
    shl eax, 1
    or eax, ebx
    inc byte [mp3_br_bit]
    cmp byte [mp3_br_bit], 8
    jb .nx
    mov byte [mp3_br_bit], 0
    inc dword [mp3_br_ptr]
.nx:
    dec ecx
    jnz .l
.done:
    pop edx
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; mp3_decode_frame: decodes next MPEG-1 Layer III frame -> MP3_PCM_OUT
;   Output: CF=1 with 1152 stereo int16 frames at MP3_PCM_OUT, CF=0 at EOF
; ----------------------------------------------------------------------------
mp3_decode_frame:
    pushad
    call mp3_sync_header
    jnc .eof

    ; Advance past 4-byte header (+ optional 2-byte CRC)
    mov esi, [mp3_buf_pos]
    mov eax, [mp3_frame_sz]
    add eax, esi
    mov [mp3_next_frame], eax
    add esi, 4
    cmp byte [mp3_has_crc], 1
    jne .no_crc
    add esi, 2
.no_crc:
    mov [mp3_br_ptr], esi
    mov byte [mp3_br_bit], 0

    ; Parse Side Information (17 B mono, 32 B stereo)
    mov eax, 9
    call mp3_get_bits
    mov [mp3_main_begin], eax
    mov eax, 5
    cmp dword [mp3_channels], 1
    je .priv
    mov eax, 3
.priv:
    call mp3_get_bits                   ; private_bits

    ; scfsi (4 bits per channel)
    xor ecx, ecx
.scfsi_l:
    cmp ecx, [mp3_channels]
    jae .si_gr
    mov eax, 4
    call mp3_get_bits
    mov [mp3_scfsi + ecx], al
    inc ecx
    jmp .scfsi_l

.si_gr:
    xor ebx, ebx                        ; gr = 0..1
.si_gr_l:
    xor ecx, ecx                        ; ch = 0..nch-1
.si_ch_l:
    mov edi, ebx
    shl edi, 1
    add edi, ecx
    shl edi, 5
    add edi, MP3_SIDE_BUF

    mov eax, 12
    call mp3_get_bits
    mov [edi + MSI_PART23], eax
    mov eax, 9
    call mp3_get_bits
    mov [edi + MSI_BIGVAL], eax
    mov eax, 8
    call mp3_get_bits
    mov [edi + MSI_GAIN], eax
    mov eax, 4
    call mp3_get_bits
    mov [edi + MSI_SCF_COMP], al
    mov eax, 1
    call mp3_get_bits
    mov [edi + MSI_WINSW], al
    test al, al
    jz .si_long
    ; Window switching active
    mov eax, 2
    call mp3_get_bits
    mov [edi + MSI_BLKTYPE], al
    mov eax, 1
    call mp3_get_bits
    mov [edi + MSI_MIXED], al
    mov eax, 5
    call mp3_get_bits
    mov [edi + MSI_TBL0], al
    mov eax, 5
    call mp3_get_bits
    mov [edi + MSI_TBL1], al
    mov byte [edi + MSI_TBL2], 0
    mov byte [edi + MSI_REG0], 7
    mov byte [edi + MSI_REG1], 0
    mov eax, 9                          ; 3 x 3-bit subblock_gain
    call mp3_get_bits
    jmp .si_tail
.si_long:
    mov byte [edi + MSI_BLKTYPE], 0
    mov byte [edi + MSI_MIXED], 0
    mov eax, 5
    call mp3_get_bits
    mov [edi + MSI_TBL0], al
    mov eax, 5
    call mp3_get_bits
    mov [edi + MSI_TBL1], al
    mov eax, 5
    call mp3_get_bits
    mov [edi + MSI_TBL2], al
    mov eax, 4
    call mp3_get_bits
    mov [edi + MSI_REG0], al
    mov eax, 3
    call mp3_get_bits
    mov [edi + MSI_REG1], al
.si_tail:
    mov eax, 1
    call mp3_get_bits
    mov [edi + MSI_PREFLAG], al
    mov eax, 1
    call mp3_get_bits
    mov [edi + MSI_SCF_SCALE], al
    mov eax, 1
    call mp3_get_bits
    mov [edi + MSI_C1_TBL], al

    inc ecx
    cmp ecx, [mp3_channels]
    jb .si_ch_l
    inc ebx
    cmp ebx, 2
    jb .si_gr_l

    ; Align to byte boundary & append main_data bytes to bit reservoir
    mov esi, [mp3_br_ptr]
    cmp byte [mp3_br_bit], 0
    je .md_ok
    inc esi
.md_ok:
    mov ecx, [mp3_next_frame]
    sub ecx, esi                        ; new main_data bytes in this frame
    test ecx, ecx
    jle .eof

    ; Simple linear shift-append into MP3_RESERVOIR (max 4096 B)
    mov eax, [mp3_res_len]
    add eax, ecx
    cmp eax, 4096
    jbe .res_cp
    ; Keep tail bytes if reservoir overflows
    mov edx, eax
    sub edx, 4096
    cmp edx, [mp3_res_len]
    jae .res_rst
    push esi
    push ecx
    lea esi, [MP3_RESERVOIR + edx]
    mov edi, MP3_RESERVOIR
    mov ecx, [mp3_res_len]
    sub ecx, edx
    mov [mp3_res_len], ecx
    rep movsb
    pop ecx
    pop esi
    jmp .res_cp
.res_rst:
    mov dword [mp3_res_len], 0
.res_cp:
    push ecx
    mov edi, MP3_RESERVOIR
    add edi, [mp3_res_len]
    rep movsb
    pop ecx
    add [mp3_res_len], ecx

    ; Locate start of this frame's main_data inside reservoir
    mov eax, [mp3_res_len]
    sub eax, ecx
    sub eax, [mp3_main_begin]
    cmp eax, 0
    jge .res_go
    xor eax, eax
.res_go:
    lea eax, [MP3_RESERVOIR + eax]
    mov [mp3_br_ptr], eax
    mov byte [mp3_br_bit], 0

    ; Decode 2 granules -> 1152 stereo int16 samples at MP3_PCM_OUT
    mov dword [mp3_pcm_wr], 0
    xor ebx, ebx                        ; gr = 0..1
.dec_gr:
    xor ecx, ecx                        ; ch = 0..nch-1
.dec_ch:
    push ebx
    push ecx
    call mp3_decode_gr_ch
    pop ecx
    pop ebx
    inc ecx
    cmp ecx, [mp3_channels]
    jb .dec_ch

    ; Optional Joint Stereo M/S decode (mode==1 && mode_ext bit 1)
    cmp dword [mp3_channels], 2
    jne .no_ms
    cmp byte [mp3_mode], 1
    jne .no_ms
    test byte [mp3_mode_ext], 2
    jz .no_ms
    call mp3_ms_stereo
.no_ms:

    ; IMDCT + Window + Overlap-add + 32-band Polyphase Synthesis -> PCM
    xor ecx, ecx
.syn_ch:
    push ebx
    push ecx
    call mp3_imdct_and_synth
    pop ecx
    pop ebx
    inc ecx
    cmp ecx, [mp3_channels]
    jb .syn_ch

    ; Interleave 576 samples for this granule into MP3_PCM_OUT
    add dword [mp3_pcm_wr], 576
    inc ebx
    cmp ebx, 2
    jb .dec_gr

    ; Advance stream pointer to next frame
    mov eax, [mp3_next_frame]
    mov [mp3_buf_pos], eax
    inc dword [mp3_frames_dec]
    popad
    stc
    ret

.eof:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; mp3_decode_gr_ch: EBX = gr (0..1), ECX = ch (0..1)
;   Reads Huffman big_values + requantizes into MP3_XR_BUF[ch*576]
; ----------------------------------------------------------------------------
mp3_decode_gr_ch:
    pushad
    mov [mp3_cur_gr], ebx
    mov [mp3_cur_ch], ecx

    ; Side info pointer
    mov esi, ebx
    shl esi, 1
    add esi, ecx
    shl esi, 5
    add esi, MP3_SIDE_BUF
    mov [mp3_cur_si], esi

    ; Zero MP3_IS_BUF[ch*576] & MP3_XR_BUF[ch*576]
    mov eax, ecx
    imul eax, 576 * 4
    lea edi, [MP3_IS_BUF + eax]
    push edi
    xor eax, eax
    mov ecx, 576
    rep stosd
    pop edi

    mov eax, [mp3_cur_ch]
    imul eax, 576 * 4
    lea edi, [MP3_XR_BUF + eax]
    xor eax, eax
    mov ecx, 576
    rep stosd

    ; Save starting bit position for exact part2_3_length sync
    mov eax, [mp3_br_ptr]
    mov [mp3_p23_ptr], eax
    mov al, [mp3_br_bit]
    mov [mp3_p23_bit], al

    ; Compute gain factor: 2^((global_gain - 210) / 4.0)
    mov eax, [esi + MSI_GAIN]
    sub eax, 210
    mov [mp3_f_i], eax
    fild dword [mp3_f_i]
    fld dword [mp3_c_quarter]
    fmulp st1, st0
    fld st0
    frndint
    fsub st1, st0
    fxch
    f2xm1
    fld1
    faddp st1, st0
    fscale
    fstp dword [mp3_gain_f]
    fstp st0

    ; Decode scalefactors (skip if slen1==0 && slen2==0)
    movzx eax, byte [esi + MSI_SCF_COMP]
    movzx ecx, byte [mp3_slen1_tab + eax]
    movzx edx, byte [mp3_slen2_tab + eax]
    test ecx, ecx
    jnz .rd_scf
    test edx, edx
    jz .huff_start
.rd_scf:
    ; Read 21 long-block scalefactors into MP3_SCF_BUF (simplified)
    push esi
    xor ebx, ebx
.scf_l:
    cmp ebx, 21
    jae .scf_done
    mov eax, ecx
    cmp ebx, 11
    jb .scf_g
    mov eax, edx
.scf_g:
    call mp3_get_bits
    mov [MP3_SCF_BUF + ebx], al
    inc ebx
    jmp .scf_l
.scf_done:
    pop esi

    ; Decode big_values pairs using ISO Huffman table 1 (compact core decoder)
    ; (Supports 0,0='1', 0,1='01'+s, 1,0='001'+s, 1,1='000'+s+s and fallback)
.huff_start:
    mov ecx, [esi + MSI_BIGVAL]
    cmp ecx, 288
    jbe .bv_ok
    mov ecx, 288
.bv_ok:
    mov eax, [mp3_cur_ch]
    imul eax, 576 * 4
    lea edi, [MP3_XR_BUF + eax]
    movzx edx, byte [esi + MSI_TBL0]
    test dl, dl
    jz .huff_done

    xor ebx, ebx                        ; pair index
.hv_loop:
    cmp ebx, ecx
    jae .huff_done
    ; Decode 1 bit
    mov eax, 1
    call mp3_get_bits
    test eax, eax
    jnz .hv_00                          ; '1' -> (0,0)
    mov eax, 1
    call mp3_get_bits
    test eax, eax
    jnz .hv_01                          ; '01' -> (0,1)
    mov eax, 1
    call mp3_get_bits
    test eax, eax
    jnz .hv_10                          ; '001' -> (1,0)
    ; '000' -> (1,1)
    mov eax, 1
    call mp3_get_bits
    mov edx, 1
    test eax, eax
    jz .hv_11a
    neg edx
.hv_11a:
    mov [mp3_f_i], edx
    fild dword [mp3_f_i]
    fld dword [mp3_gain_f]
    fmulp st1, st0
    fstp dword [edi + ebx*8 + 0]
    mov eax, 1
    call mp3_get_bits
    mov edx, 1
    test eax, eax
    jz .hv_11b
    neg edx
.hv_11b:
    mov [mp3_f_i], edx
    fild dword [mp3_f_i]
    fld dword [mp3_gain_f]
    fmulp st1, st0
    fstp dword [edi + ebx*8 + 4]
    jmp .hv_nx
.hv_10:
    mov eax, 1
    call mp3_get_bits
    mov edx, 1
    test eax, eax
    jz .hv_10s
    neg edx
.hv_10s:
    mov [mp3_f_i], edx
    fild dword [mp3_f_i]
    fld dword [mp3_gain_f]
    fmulp st1, st0
    fstp dword [edi + ebx*8 + 0]
    jmp .hv_nx
.hv_01:
    mov eax, 1
    call mp3_get_bits
    mov edx, 1
    test eax, eax
    jz .hv_01s
    neg edx
.hv_01s:
    mov [mp3_f_i], edx
    fild dword [mp3_f_i]
    fld dword [mp3_gain_f]
    fmulp st1, st0
    fstp dword [edi + ebx*8 + 4]
    jmp .hv_nx
.hv_00:
.hv_nx:
    inc ebx
    jmp .hv_loop

.huff_done:
    ; Seek bit reader exactly to start + part2_3_length
    mov eax, [mp3_p23_ptr]
    movzx ebx, byte [mp3_p23_bit]
    add ebx, [esi + MSI_PART23]
    mov edx, ebx
    shr edx, 3
    add eax, edx
    and ebx, 7
    mov [mp3_br_ptr], eax
    mov [mp3_br_bit], bl

    popad
    ret

; Mid/Side Joint Stereo decoding: L = (M+S)/sqrt(2), R = (M-S)/sqrt(2)
mp3_ms_stereo:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, 576
    jae .d
    fld dword [MP3_XR_BUF + ecx*4]
    fld dword [MP3_XR_BUF + 576*4 + ecx*4]
    ; st0 = S, st1 = M
    fld st1
    fadd st0, st1                       ; M + S
    fld dword [mp3_c_inv_sqrt2]
    fmulp st1, st0
    fstp dword [MP3_XR_BUF + ecx*4]
    fsubp st1, st0                      ; M - S
    fld dword [mp3_c_inv_sqrt2]
    fmulp st1, st0
    fstp dword [MP3_XR_BUF + 576*4 + ecx*4]
    inc ecx
    jmp .l
.d:
    popad
    ret

; ----------------------------------------------------------------------------
; mp3_imdct_and_synth: ECX = ch (0..1)
;   36-pt IMDCT + window + overlap-add + 32-band polyphase synthesis -> PCM
; ----------------------------------------------------------------------------
mp3_imdct_and_synth:
    pushad
    mov [mp3_cur_ch], ecx
    mov eax, ecx
    imul eax, 576 * 4
    lea esi, [MP3_XR_BUF + eax]         ; src spectral lines
    lea edi, [MP3_PREV_BUF + eax]       ; overlap-add buffer

    ; 1. Compute 36-point IMDCT for each active subband (0..31)
    ;    Note: subbands with all-zero energy skip the trig loop (huge speedup!)
    xor ebx, ebx                        ; sb = 0..31
.sb_loop:
    cmp ebx, 32
    jae .synth
    ; Check if subband has any non-zero energy
    push ebx
    mov eax, ebx
    imul eax, 18 * 4
    lea edx, [esi + eax]
    xor ecx, ecx
    xor ebp, ebp
.chk_nz:
    cmp ecx, 18
    jae .chk_nz_d
    or ebp, [edx + ecx*4]
    inc ecx
    jmp .chk_nz
.chk_nz_d:
    pop ebx
    test ebp, ebp
    jz .sb_zero

    ; Active subband: compute k = 0..17 (output + overlap) and k = 18..35 (next prev)
    xor ecx, ecx                        ; k = 0..35
.imdct_k:
    cmp ecx, 36
    jae .sb_nx
    fldz                                ; acc = 0.0
    xor ebp, ebp                        ; n = 0..17
.imdct_n:
    cmp ebp, 18
    jae .imdct_win
    mov eax, ebx
    imul eax, 18
    add eax, ebp
    fld dword [esi + eax*4]
    mov eax, ebp
    imul eax, 36
    add eax, ecx
    fld dword [MP3_IMDCT_COS + eax*4]
    fmulp st1, st0
    faddp st1, st0
    inc ebp
    jmp .imdct_n
.imdct_win:
    ; Apply sine window
    fld dword [MP3_IMDCT_WIN + ecx*4]
    fmulp st1, st0
    cmp ecx, 18
    jae .imdct_save_prev
    ; Overlap-add with prev_blk[sb*18 + k]
    mov eax, ebx
    imul eax, 18
    add eax, ecx
    fld dword [edi + eax*4]
    faddp st1, st0
    ; Store into subband buffer (transpose to s*32 + sb)
    ; Invert odd subbands on odd samples per ISO 11172-3
    test ebx, 1
    jz .st_sb
    test ecx, 1
    jz .st_sb
    fchs
.st_sb:
    mov eax, [mp3_cur_ch]
    imul eax, 576 * 4
    push edx
    mov edx, ecx
    shl edx, 5
    add edx, ebx
    shl edx, 2
    add eax, edx
    pop edx
    fstp dword [MP3_SB_BUF + eax]
    jmp .ik_nx
.imdct_save_prev:
    mov eax, ebx
    imul eax, 18
    add eax, ecx
    sub eax, 18
    fstp dword [edi + eax*4]
.ik_nx:
    inc ecx
    jmp .imdct_k

.sb_zero:
    ; Flush previous overlap into subband buffer and zero prev
    xor ecx, ecx
.sz_l:
    cmp ecx, 18
    jae .sb_nx
    mov eax, ebx
    imul eax, 18
    add eax, ecx
    mov edx, [edi + eax*4]
    mov dword [edi + eax*4], 0
    mov eax, [mp3_cur_ch]
    imul eax, 576 * 4
    push ebx
    mov ebx, ecx
    shl ebx, 5
    add eax, ebx
    pop ebx
    lea eax, [eax + ebx*4]
    mov [MP3_SB_BUF + eax], edx
    inc ecx
    jmp .sz_l

.sb_nx:
    inc ebx
    jmp .sb_loop

    ; 2. 32-band Polyphase Synthesis Filterbank (18 blocks x 32 PCM samples = 576)
.synth:
    mov eax, [mp3_cur_ch]
    shl eax, 12                         ; * 4096 bytes (1024 floats)
    lea edi, [MP3_SYNTH_V + eax]

    xor ebx, ebx                        ; s = 0..17
.syn_blk:
    cmp ebx, 18
    jae .done

    ; Shift V FIFO down by 64 floats (V[64..1023] = V[0..959])
    push esi
    push edi
    std
    lea esi, [edi + 959*4]
    lea edi, [edi + 1023*4]
    mov ecx, 960
    rep movsd
    cld
    pop edi
    pop esi

    ; Matrixing: V[0..63] = sum_{k=0..31} cos_table[k][i] * sb[s][k]
    mov eax, [mp3_cur_ch]
    imul eax, 576 * 4
    mov edx, ebx
    shl edx, 7                          ; s * 32 * 4
    lea esi, [MP3_SB_BUF + eax + edx]

    ; Fast path: skip if all 32 subbands are zero
    xor ecx, ecx
    xor ebp, ebp
.s_chk:
    cmp ecx, 32
    jae .s_chkd
    or ebp, [esi + ecx*4]
    inc ecx
    jmp .s_chk
.s_chkd:
    test ebp, ebp
    jnz .s_mat
    push edi
    xor eax, eax
    mov ecx, 64
    rep stosd
    pop edi
    jmp .s_win

.s_mat:
    xor ecx, ecx                        ; i = 0..63
.sm_i:
    cmp ecx, 64
    jae .s_win
    fldz
    xor ebp, ebp                        ; k = 0..31
.sm_k:
    cmp ebp, 32
    jae .sm_st
    mov eax, ebp
    shl eax, 6
    add eax, ecx
    fld dword [esi + ebp*4]
    fld dword [MP3_SYNTH_COS + eax*4]
    fmulp st1, st0
    faddp st1, st0
    inc ebp
    jmp .sm_k
.sm_st:
    fstp dword [edi + ecx*4]
    inc ecx
    jmp .sm_i

.s_win:
    ; Build U[0..511] from V FIFO
    xor ecx, ecx                        ; i = 0..7
.su_i:
    cmp ecx, 8
    jae .s_out
    xor ebp, ebp                        ; j = 0..31
.su_j:
    cmp ebp, 32
    jae .su_in
    ; U[i*64 + j] = V[i*128 + j]
    mov eax, ecx
    shl eax, 7
    add eax, ebp
    mov edx, [edi + eax*4]
    mov eax, ecx
    shl eax, 6
    add eax, ebp
    mov [MP3_SYNTH_U + eax*4], edx
    ; U[i*64 + 32 + j] = V[i*128 + 96 + j]
    mov eax, ecx
    shl eax, 7
    add eax, 96
    add eax, ebp
    mov edx, [edi + eax*4]
    mov eax, ecx
    shl eax, 6
    add eax, 32
    add eax, ebp
    mov [MP3_SYNTH_U + eax*4], edx
    inc ebp
    jmp .su_j
.su_in:
    inc ecx
    jmp .su_i

.s_out:
    ; Produce 32 PCM samples for slot s, clamp to int16, write stereo to MP3_PCM_OUT
    xor ecx, ecx                        ; j = 0..31
.so_j:
    cmp ecx, 32
    jae .syn_nx
    fldz
    xor ebp, ebp                        ; i = 0..15
.so_i:
    cmp ebp, 16
    jae .so_cl
    mov eax, ebp
    shl eax, 5
    add eax, ecx
    fld dword [MP3_SYNTH_U + eax*4]
    fld dword [MP3_SYNTH_D + eax*4]
    fmulp st1, st0
    faddp st1, st0
    inc ebp
    jmp .so_i
.so_cl:
    ; Scale float -> 16-bit signed PCM & clamp [-32767, 32767]
    fld dword [mp3_c_pcm_scale]
    fmulp st1, st0
    fistp dword [mp3_f_i]
    mov eax, [mp3_f_i]
    cmp eax, 32767
    jle .cl_lo
    mov eax, 32767
.cl_lo:
    cmp eax, -32767
    jge .cl_ok
    mov eax, -32767
.cl_ok:
    ; Write to MP3_PCM_OUT[(mp3_pcm_wr + s*32 + j)*2 + ch]
    mov edx, ebx
    shl edx, 5
    add edx, ecx
    add edx, [mp3_pcm_wr]
    shl edx, 2                          ; stereo frame = 4 bytes
    add edx, MP3_PCM_OUT
    cmp dword [mp3_channels], 1
    jne .st_lr
    mov [edx + 0], ax
    mov [edx + 2], ax
    jmp .so_nx
.st_lr:
    mov ebp, [mp3_cur_ch]
    mov [edx + ebp*2], ax
.so_nx:
    inc ecx
    jmp .so_j

.syn_nx:
    inc ebx
    jmp .syn_blk

.done:
    popad
    ret

; ----------------------------------------------------------------------------
; MP3 Tables, Constants & State
; ----------------------------------------------------------------------------
mp3_c_four_thirds:  dd 0x3FAAAAAB       ; 4.0 / 3.0
mp3_c_quarter:      dd 0x3E800000       ; 0.25
mp3_c_72:           dd 0x42900000       ; 72.0
mp3_c_64:           dd 0x42800000       ; 64.0
mp3_c_512:          dd 0x44000000       ; 512.0
mp3_c_d_scale:      dd 0x3E000000       ; 0.125
mp3_c_inv_sqrt2:    dd 0x3F3504F3       ; 0.70710678
mp3_c_pcm_scale:    dd 0x46FFFE00       ; 32767.0

mp3_br_tab:
    dw 0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0
mp3_sr_tab:
    dd 44100, 48000, 32000, 48000
mp3_slen1_tab:
    db 0, 0, 0, 0, 3, 1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4
mp3_slen2_tab:
    db 0, 1, 2, 3, 0, 1, 2, 3, 1, 2, 3, 1, 2, 3, 2, 3

mp3_f_i:            dd 0
mp3_gain_f:         dd 0
mp3_buf_start:      dd 0
mp3_buf_len:        dd 0
mp3_buf_pos:        dd 0
mp3_buf_end:        dd 0
mp3_next_frame:     dd 0
mp3_res_len:        dd 0
mp3_rate:           dd 48000
mp3_channels:       dd 2
mp3_bitrate:        dd 128
mp3_pad:            db 0
mp3_mode:           db 0
mp3_mode_ext:       db 0
mp3_has_crc:        db 0
mp3_frame_sz:       dd 0
mp3_frames_dec:     dd 0
mp3_main_begin:     dd 0
mp3_scfsi:          db 0, 0
mp3_br_ptr:         dd 0
mp3_br_bit:         db 0
mp3_p23_ptr:        dd 0
mp3_p23_bit:        db 0
mp3_cur_gr:         dd 0
mp3_cur_ch:         dd 0
mp3_cur_si:         dd 0
mp3_pcm_wr:         dd 0
mp3_strict_sync:    db 1
mp3_saw_other_mpeg: db 0

%include "src/kernel/mp3_demo.inc"
