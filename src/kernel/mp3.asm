; ============================================================================
; HackOS 95 - Full ISO/IEC 11172-3 + MPEG-2/2.5 Layer III (MP3) Decoder (v0.15)
; ============================================================================
; Pure 32-bit x86 NASM + x87 FPU implementation supporting:
;   - MPEG-1, MPEG-2, and MPEG-2.5 Layer III (32..320 kbps, 8..48 kHz)
;   - Mono, Stereo, Joint Stereo (Mid/Side + Intensity Stereo)
;   - Bit reservoir (main_data_begin back-pointers) + stacked ID3v2.4 footers
;   - Exact MPEG-1 scfsi & MPEG-2 scalefactor partitions, preflag, subblock_gain
;   - All 34 ISO Huffman codebooks (tables 0..31 + linbits + count1 32/33)
;   - Long, Start, Short (3x12-pt IMDCT + reorder), Stop, and Mixed blocks
;   - 8-tap alias reduction butterfly + ISO/IEC 11172-3 Annex B.3 512-tap synth
;
; High-RAM Layout at MP3_WORK_BASE (0x01740000, 256 KB):
;   +0x00000 : MP3_POW43_TAB   (8208 float32 = 32,832 B)
;   +0x08100 : MP3_IMDCT_COS36 (18 x 36 float32 = 2,592 B)
;   +0x08C00 : MP3_IMDCT_COS12 (6 x 12 float32 = 288 B)
;   +0x08E00 : MP3_IMDCT_WIN   (4 x 36 float32 = 576 B)
;   +0x09100 : MP3_SYNTH_COS   (32 x 64 float32 = 8,192 B)
;   +0x0B100 : MP3_SYNTH_D     (512 float32 = 2,048 B)
;   +0x0B900 : MP3_RESERVOIR   (4,096 B)
;   +0x0C900 : MP3_MAINDATA    (4,096 B)
;   +0x0D900 : MP3_XR_BUF      (2 x 576 float32 = 4,608 B)
;   +0x0EB00 : MP3_REORD_TMP   (576 float32 = 2,304 B)
;   +0x0F400 : MP3_SB_BUF      (2 x 576 float32 = 4,608 B)
;   +0x10600 : MP3_PREV_BUF    (2 x 576 float32 = 4,608 B)
;   +0x11800 : MP3_SYNTH_V     (2 x 1024 float32 = 8,192 B)
;   +0x13800 : MP3_SYNTH_U     (512 float32 = 2,048 B)
;   +0x14000 : MP3_PCM_OUT     (1152 stereo int16 = 4,608 B)
;   +0x15200 : MP3_SIDE_BUF    (4 x 48 B structs)
;   +0x15400 : MP3_SCF_F       (44 float32 = 176 B)
;   +0x15500 : MP3_ISCF        (48 B)
;   +0x15540 : MP3_IST_POS     (2 x 48 B)
;   +0x15600 : MP3_SHORT_TMP   (36 float32 = 144 B)
; ============================================================================

MP3_POW43_TAB   equ (MP3_WORK_BASE + 0x00000)
MP3_IMDCT_COS36 equ (MP3_WORK_BASE + 0x08100)
MP3_IMDCT_COS12 equ (MP3_WORK_BASE + 0x08C00)
MP3_IMDCT_WIN   equ (MP3_WORK_BASE + 0x08E00)
MP3_SYNTH_COS   equ (MP3_WORK_BASE + 0x09100)
MP3_SYNTH_D     equ (MP3_WORK_BASE + 0x0B100)
MP3_RESERVOIR   equ (MP3_WORK_BASE + 0x0B900)
MP3_MAINDATA    equ (MP3_WORK_BASE + 0x0C900)
MP3_XR_BUF      equ (MP3_WORK_BASE + 0x0D900)
MP3_REORD_TMP   equ (MP3_WORK_BASE + 0x0EB00)
MP3_SB_BUF      equ (MP3_WORK_BASE + 0x0F400)
MP3_PREV_BUF    equ (MP3_WORK_BASE + 0x10600)
MP3_SYNTH_V     equ (MP3_WORK_BASE + 0x11800)
MP3_SYNTH_U     equ (MP3_WORK_BASE + 0x13800)
MP3_PCM_OUT     equ (MP3_WORK_BASE + 0x14000)
MP3_SIDE_BUF    equ (MP3_WORK_BASE + 0x15200)
MP3_SCF_F       equ (MP3_WORK_BASE + 0x15400)
MP3_ISCF        equ (MP3_WORK_BASE + 0x15500)
MP3_IST_POS     equ (MP3_WORK_BASE + 0x15540)
MP3_SHORT_TMP   equ (MP3_WORK_BASE + 0x15600)

; Side-info entry offsets (48 bytes per gr*2+ch)
MSI_PART23      equ 0                   ; dd part2_3_length
MSI_BIGVAL      equ 4                   ; dd big_values (pairs)
MSI_GAIN        equ 8                   ; dd global_gain
MSI_SCF_COMP    equ 12                  ; dw scalefac_compress
MSI_BLKTYPE     equ 14                  ; db block_type (0..3)
MSI_MIXED       equ 15                  ; db mixed_block_flag
MSI_TBL0        equ 16                  ; db table_select[0]
MSI_TBL1        equ 17                  ; db table_select[1]
MSI_TBL2        equ 18                  ; db table_select[2]
MSI_REG0        equ 19                  ; db region_count[0]
MSI_REG1        equ 20                  ; db region_count[1]
MSI_REG2        equ 21                  ; db region_count[2]
MSI_SBG0        equ 22                  ; db subblock_gain[0]
MSI_SBG1        equ 23                  ; db subblock_gain[1]
MSI_SBG2        equ 24                  ; db subblock_gain[2]
MSI_PREFLAG     equ 25                  ; db preflag
MSI_SCF_SCALE   equ 26                  ; db scalefac_scale
MSI_C1_TBL      equ 27                  ; db count1_table
MSI_SCFSI       equ 28                  ; db scfsi
MSI_NLONG       equ 29                  ; db n_long_sfb
MSI_NSHORT      equ 30                  ; db n_short_sfb
MSI_SFBTAB      equ 32                  ; dd sfbtab ptr

; ----------------------------------------------------------------------------
; mp3_init: builds pow4/3, IMDCT cos36/cos12, 4 windows, synth cos & ISO D[512]
; ----------------------------------------------------------------------------
mp3_init:
    pushad
    mov edi, MP3_WORK_BASE
    xor eax, eax
    mov ecx, 0x16000 / 4
    rep stosd

    ; 1. pow(i, 4/3) for i = 0..8207
    mov dword [MP3_POW43_TAB], 0
    mov ecx, 1
.p43_l:
    cmp ecx, 8208
    jae .b_cos36
    mov [mp3_f_i], ecx
    fild dword [mp3_f_i]
    fld dword [mp3_c_four_thirds]
    fxch
    fyl2x
    fld st0
    frndint
    fsub st1, st0
    fxch
    f2xm1
    fld1
    faddp st1, st0
    fscale
    fstp dword [MP3_POW43_TAB + ecx*4]
    fstp st0
    inc ecx
    jmp .p43_l

    ; 2. 18x36 IMDCT cosine table: cos(pi/72 * (2k+19) * (2n+1))
.b_cos36:
    xor ebx, ebx
.c36_n:
    cmp ebx, 18
    jae .b_cos12
    xor ecx, ecx
.c36_k:
    cmp ecx, 36
    jae .c36_nx
    mov eax, ecx
    shl eax, 1
    add eax, 19
    mov edx, ebx
    shl edx, 1
    inc edx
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
    fstp dword [MP3_IMDCT_COS36 + eax*4]
    inc ecx
    jmp .c36_k
.c36_nx:
    inc ebx
    jmp .c36_n

    ; 3. 6x12 IMDCT cosine table: cos(pi/24 * (2k+7) * (2n+1))
.b_cos12:
    xor ebx, ebx
.c12_n:
    cmp ebx, 6
    jae .b_win
    xor ecx, ecx
.c12_k:
    cmp ecx, 12
    jae .c12_nx
    mov eax, ecx
    shl eax, 1
    add eax, 7
    mov edx, ebx
    shl edx, 1
    inc edx
    imul eax, edx
    mov [mp3_f_i], eax
    fild dword [mp3_f_i]
    fldpi
    fmulp st1, st0
    fld dword [mp3_c_24]
    fdivp st1, st0
    fcos
    mov eax, ebx
    imul eax, 12
    add eax, ecx
    fstp dword [MP3_IMDCT_COS12 + eax*4]
    inc ecx
    jmp .c12_k
.c12_nx:
    inc ebx
    jmp .c12_n

    ; 4. All 4 ISO IMDCT window shapes (0=long, 1=start, 2=short12, 3=stop)
.b_win:
    xor ecx, ecx
.wl_0:
    cmp ecx, 36
    jae .w_12
    mov eax, ecx
    shl eax, 1
    inc eax
    mov [mp3_f_i], eax
    fild dword [mp3_f_i]
    fldpi
    fmulp st1, st0
    fld dword [mp3_c_72]
    fdivp st1, st0
    fsin
    fst dword [MP3_IMDCT_WIN + ecx*4]          ; win[0][k] = long
    fst dword [MP3_IMDCT_WIN + 36*4 + ecx*4]   ; win[1][k] start (patched below)
    fstp dword [MP3_IMDCT_WIN + 36*12 + ecx*4] ; win[3][k] stop (patched below)
    inc ecx
    jmp .wl_0

.w_12:
    ; win[2][0..11] = sin(pi/24 * (2k+1))
    xor ecx, ecx
.wl_2:
    cmp ecx, 12
    jae .w_patch
    mov eax, ecx
    shl eax, 1
    inc eax
    mov [mp3_f_i], eax
    fild dword [mp3_f_i]
    fldpi
    fmulp st1, st0
    fld dword [mp3_c_24]
    fdivp st1, st0
    fsin
    fstp dword [MP3_IMDCT_WIN + 36*8 + ecx*4]
    inc ecx
    jmp .wl_2

.w_patch:
    ; Start window (type 1): [18..23]=1.0, [24..29]=win[2][6..11], [30..35]=0.0
    xor ecx, ecx
.wp_1a:
    cmp ecx, 6
    jae .wp_1b
    mov dword [MP3_IMDCT_WIN + 36*4 + (18+ecx)*4], 0x3F800000
    mov eax, [MP3_IMDCT_WIN + 36*8 + (6+ecx)*4]
    mov [MP3_IMDCT_WIN + 36*4 + (24+ecx)*4], eax
    mov dword [MP3_IMDCT_WIN + 36*4 + (30+ecx)*4], 0
    ; Stop window (type 3): [0..5]=0.0, [6..11]=win[2][0..5], [12..17]=1.0
    mov dword [MP3_IMDCT_WIN + 36*12 + ecx*4], 0
    mov eax, [MP3_IMDCT_WIN + 36*8 + ecx*4]
    mov [MP3_IMDCT_WIN + 36*12 + (6+ecx)*4], eax
    mov dword [MP3_IMDCT_WIN + 36*12 + (12+ecx)*4], 0x3F800000
    inc ecx
    jmp .wp_1a
.wp_1b:

    ; 5. 32x64 polyphase synthesis cosine: cos(pi/64 * (2k+1) * (i-16))
    xor ebx, ebx
.sc_k:
    cmp ebx, 32
    jae .b_d512
    xor ecx, ecx
.sc_i:
    cmp ecx, 64
    jae .sc_nx
    mov eax, ebx
    shl eax, 1
    inc eax
    mov edx, ecx
    sub edx, 16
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

    ; 6. Expand verified ISO/IEC 11172-3 D[0..511] (stored as int16 / 4)
.b_d512:
    xor ecx, ecx
.d_l:
    cmp ecx, 512
    jae .done
    movsx eax, word [mp3_iso_d512 + ecx*2]
    mov [mp3_f_i], eax
    fild dword [mp3_f_i]
    fld dword [mp3_c_d512_scale]
    fmulp st1, st0
    fstp dword [MP3_SYNTH_D + ecx*4]
    inc ecx
    jmp .d_l

.done:
    popad
    ret

; Helper: computes 2^(EAX / 4.0) -> ST(0) (uses x87 f2xm1 + fscale)
mp3_pow2_q2:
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
    fstp st1
    ret

; mp3_stream_reset: ESI = live byte queue base -> resets decoder state cleanly
mp3_stream_reset:
    pushad
    mov [mp3_buf_start], esi
    mov [mp3_buf_pos], esi
    mov [mp3_buf_end], esi
    mov dword [mp3_buf_len], 0
    mov dword [mp3_res_len], 0
    mov dword [mp3_rate], 44100
    mov dword [mp3_channels], 2
    mov dword [mp3_bitrate], 128
    mov dword [mp3_frame_samples], 1152
    mov dword [mp3_frames_dec], 0
    mov edi, MP3_PREV_BUF
    xor eax, eax
    mov ecx, (4608 + 8192 + 2048 + 4608) / 4
    rep stosd
    mov edi, MP3_IST_POS
    mov ecx, 96 / 4
    rep stosd
    popad
    ret

; ----------------------------------------------------------------------------
; mp3_open: validates stream, skips stacked ID3v2 tags + v2.4 footers
;   Input:  ESI = buffer, ECX = byte length
;   Output: CF=1 on valid MPEG-1/2/2.5 Layer III stream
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
    mov dword [mp3_frame_samples], 1152
    mov dword [mp3_frames_dec], 0

    ; Clear overlap-add, synthesis FIFOs, and intensity stereo state
    mov edi, MP3_PREV_BUF
    xor eax, eax
    mov ecx, (4608 + 8192 + 2048 + 4608) / 4
    rep stosd
    mov edi, MP3_IST_POS
    mov ecx, 96 / 4
    rep stosd

    ; Skip stacked ID3v2 tags (including ID3v2.4 footer flag 0x10)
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

; Internal: validates MPEG-1/2/2.5 Layer III header at ESI -> CF=1, EAX=frame_sz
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
    ; Version bits 4:3: 00=MPEG2.5, 01=reserved, 10=MPEG2, 11=MPEG1
    mov al, [esi + 1]
    and al, 0x18
    cmp al, 0x08
    je .bad
    ; Bitrate (1..14) and sample rate (0..2) must be valid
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
    ; Layer bits 2:1: must be 01 (Layer III)
    mov al, [esi + 1]
    and al, 0x06
    cmp al, 0x02
    je .is_l3
    cmp byte [mp3_strict_sync], 1
    jne .bad
    test al, al
    jz .bad
    mov byte [mp3_saw_other_mpeg], 1
    jmp .bad
.is_l3:
    ; Compute exact frame_sz for MPEG-1 (144000*br/sr+pad) vs MPEG-2/2.5 (72000*br/sr+pad)
    mov ecx, ebx
    shr ecx, 4                          ; br_idx 1..14
    test byte [esi + 1], 0x08           ; bit 3 = 1 -> MPEG-1
    jz .m2_sz
    movzx eax, word [mp3_br_m1 + ecx*2]
    imul eax, 144000
    mov ecx, ebx
    shr ecx, 2
    and ecx, 3
    add ecx, 6                          ; raw sr table offset for MPEG-1
    jmp .div_sz
.m2_sz:
    movzx eax, word [mp3_br_m2 + ecx*2]
    imul eax, 72000
    mov ecx, ebx
    shr ecx, 2
    and ecx, 3
    test byte [esi + 1], 0x10           ; bit 4 = 1 -> MPEG-2
    jz .div_sz
    add ecx, 3                          ; raw sr table offset for MPEG-2
.div_sz:
    mov ecx, [mp3_sr_all + ecx*4]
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

; Internal: scans from [mp3_buf_pos] for valid Layer III frame header
mp3_sync_header:
    push eax
    push ebx
    push ecx
    push edx
    push esi
    mov esi, [mp3_buf_pos]
    mov edx, [mp3_buf_end]
    sub edx, 4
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
    mov ecx, eax
    add ecx, esi
    cmp ecx, [mp3_buf_end]
    ja .nx
    cmp byte [mp3_strict_sync], 1
    jne .hdr_ok
    lea ebx, [ecx + 4]
    cmp ebx, [mp3_buf_end]
    ja .hdr_ok
    push esi
    mov esi, ecx
    call mp3_check_hdr_at
    pop esi
    jnc .nx
    ; Also require matching version + sample rate bits on consecutive sync
    mov al, [esi + 1]
    xor al, [ecx + 1]
    test al, 0x1E
    jnz .nx
    mov al, [esi + 2]
    xor al, [ecx + 2]
    test al, 0x0C
    jnz .nx
.hdr_ok:
    mov [mp3_buf_pos], esi
    ; Populate header fields
    mov eax, [esi]
    mov [mp3_hdr_bytes], eax
    mov al, [esi + 1]
    shr al, 3
    and al, 1
    mov [mp3_is_mpeg1], al
    mov dword [mp3_frame_samples], 1152
    test al, al
    jnz .m1_meta
    mov dword [mp3_frame_samples], 576
.m1_meta:
    ; raw_sr = sr_idx + ((bit3 + bit4) * 3) in 0..8
    movzx eax, byte [esi + 1]
    mov ebx, eax
    shr ebx, 3
    and ebx, 1
    shr eax, 4
    and eax, 1
    add eax, ebx
    imul eax, 3
    movzx ebx, byte [esi + 2]
    mov ecx, ebx
    shr ecx, 2
    and ecx, 3
    add eax, ecx
    mov [mp3_raw_sr], eax
    mov edx, [mp3_sr_all + eax*4]
    mov [mp3_rate], edx
    ; sfb table index = raw_sr - (raw_sr != 0) in 0..7
    test eax, eax
    jz .sri_ok
    dec eax
.sri_ok:
    mov [mp3_sr_idx], eax
    ; bitrate & frame_sz
    mov ecx, ebx
    shr ecx, 4
    cmp byte [mp3_is_mpeg1], 1
    jne .br_m2
    movzx eax, word [mp3_br_m1 + ecx*2]
    mov [mp3_bitrate], eax
    imul eax, 144000
    jmp .fsz_div
.br_m2:
    movzx eax, word [mp3_br_m2 + ecx*2]
    mov [mp3_bitrate], eax
    imul eax, 72000
.fsz_div:
    xor edx, edx
    div dword [mp3_rate]
    shr ebx, 1
    and ebx, 1
    add eax, ebx
    mov [mp3_frame_sz], eax
    ; mode, mode_ext, channels, crc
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
; Bit Reader (LSB-MSB byte order)
; ----------------------------------------------------------------------------
mp3_get_bits:
    push ebx
    push ecx
    push edx
    mov ecx, eax
    xor eax, eax
    test ecx, ecx
    jz .done
.l:
    mov edx, [mp3_br_ptr]
    cmp edx, [mp3_br_end]
    jae .zbit
    movzx ebx, byte [edx]
    push ecx
    mov cl, 7
    sub cl, [mp3_br_bit]
    shr ebx, cl
    pop ecx
    and ebx, 1
    jmp .sh
.zbit:
    xor ebx, ebx
.sh:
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

; Peek EAX = N bits (1..16) without advancing bit pointer
mp3_peek_bits:
    push dword [mp3_br_ptr]
    push dword [mp3_br_bit]
    call mp3_get_bits
    pop dword [mp3_br_bit]
    pop dword [mp3_br_ptr]
    ret

; Flush EAX = N bits forward
mp3_flush_bits:
    push edx
    movzx edx, byte [mp3_br_bit]
    add edx, eax
    mov eax, edx
    shr eax, 3
    add [mp3_br_ptr], eax
    and edx, 7
    mov [mp3_br_bit], dl
    pop edx
    ret

; Return current bit position relative to [mp3_md_base] in EAX
mp3_bs_pos:
    mov eax, [mp3_br_ptr]
    sub eax, [mp3_md_base]
    shl eax, 3
    movzx edx, byte [mp3_br_bit]
    add eax, edx
    ret

; ----------------------------------------------------------------------------
; mp3_decode_frame: decodes next frame -> MP3_PCM_OUT ([mp3_frame_samples] st)
; ----------------------------------------------------------------------------
mp3_decode_frame:
    pushad
    call mp3_sync_header
    jnc .eof

    mov esi, [mp3_buf_pos]
    mov eax, [mp3_frame_sz]
    add eax, esi
    mov [mp3_next_frame], eax
    add esi, 4
    cmp byte [mp3_has_crc], 1
    jne .ncrc
    add esi, 2
.ncrc:
    mov [mp3_br_ptr], esi
    mov byte [mp3_br_bit], 0
    mov eax, [mp3_next_frame]
    mov [mp3_br_end], eax

    ; --- Parse Side Information (exact port of minimp3 L3_read_side_info) ---
    mov dword [mp3_scfsi_all], 0
    mov dword [mp3_gr_cnt], 1
    mov eax, [mp3_channels]
    cmp byte [mp3_is_mpeg1], 1
    jne .si_m2
    mov dword [mp3_gr_cnt], 2
    shl eax, 1                          ; gr_ch_cnt = 2 * nch
    mov [mp3_si_cnt], eax
    mov eax, 9
    call mp3_get_bits
    mov [mp3_main_begin], eax
    mov eax, [mp3_si_cnt]
    add eax, 7
    call mp3_get_bits                   ; private_bits + scfsi
    mov [mp3_scfsi_all], eax
    jmp .si_loop_init
.si_m2:
    mov [mp3_si_cnt], eax
    add eax, 8
    call mp3_get_bits
    mov ecx, [mp3_channels]
    shr eax, cl                         ; main_data_begin (8 bits)
    mov [mp3_main_begin], eax

.si_loop_init:
    mov edi, MP3_SIDE_BUF
    xor ecx, ecx                        ; idx = 0..si_cnt-1
.si_l:
    cmp ecx, [mp3_si_cnt]
    jae .si_done
    cmp dword [mp3_channels], 1
    jne .sc_sh_ok
    shl dword [mp3_scfsi_all], 4
.sc_sh_ok:
    mov eax, 12
    call mp3_get_bits
    mov [edi + MSI_PART23], eax
    mov eax, 9
    call mp3_get_bits
    cmp eax, 288
    ja .bad_frame
    mov [edi + MSI_BIGVAL], eax
    mov eax, 8
    call mp3_get_bits
    mov [edi + MSI_GAIN], eax
    mov eax, 4
    cmp byte [mp3_is_mpeg1], 1
    je .sc_b
    mov eax, 9
.sc_b:
    call mp3_get_bits
    mov [edi + MSI_SCF_COMP], ax

    ; Default long sfbtab
    mov eax, [mp3_sr_idx]
    imul eax, 23
    add eax, mp3_scf_long
    mov [edi + MSI_SFBTAB], eax
    mov byte [edi + MSI_NLONG], 22
    mov byte [edi + MSI_NSHORT], 0

    mov eax, 1
    call mp3_get_bits
    test eax, eax
    jz .si_long

    ; Window switching == 1
    mov eax, 2
    call mp3_get_bits
    test eax, eax
    jz .bad_frame
    mov [edi + MSI_BLKTYPE], al
    mov eax, 1
    call mp3_get_bits
    mov [edi + MSI_MIXED], al
    mov byte [edi + MSI_REG0], 7
    mov byte [edi + MSI_REG1], 255
    mov byte [edi + MSI_REG2], 255
    cmp byte [edi + MSI_BLKTYPE], 2
    jne .si_sw_tbl
    and dword [mp3_scfsi_all], 0x0F0F
    cmp byte [edi + MSI_MIXED], 0
    jne .si_mixed
    mov byte [edi + MSI_REG0], 8
    mov eax, [mp3_sr_idx]
    imul eax, 40
    add eax, mp3_scf_short
    mov [edi + MSI_SFBTAB], eax
    mov byte [edi + MSI_NLONG], 0
    mov byte [edi + MSI_NSHORT], 39
    jmp .si_sw_tbl
.si_mixed:
    mov eax, [mp3_sr_idx]
    imul eax, 40
    add eax, mp3_scf_mixed
    mov [edi + MSI_SFBTAB], eax
    mov byte [edi + MSI_NLONG], 8
    cmp byte [mp3_is_mpeg1], 1
    je .mx_nl
    mov byte [edi + MSI_NLONG], 6
.mx_nl:
    mov byte [edi + MSI_NSHORT], 30
.si_sw_tbl:
    mov eax, 10
    call mp3_get_bits
    shl eax, 5
    mov [mp3_tmp_tbl], eax
    mov eax, 3
    call mp3_get_bits
    mov [edi + MSI_SBG0], al
    mov eax, 3
    call mp3_get_bits
    mov [edi + MSI_SBG1], al
    mov eax, 3
    call mp3_get_bits
    mov [edi + MSI_SBG2], al
    jmp .si_tbl_store

.si_long:
    mov byte [edi + MSI_BLKTYPE], 0
    mov byte [edi + MSI_MIXED], 0
    mov eax, 15
    call mp3_get_bits
    mov [mp3_tmp_tbl], eax
    mov eax, 4
    call mp3_get_bits
    mov [edi + MSI_REG0], al
    mov eax, 3
    call mp3_get_bits
    mov [edi + MSI_REG1], al
    mov byte [edi + MSI_REG2], 255

.si_tbl_store:
    mov eax, [mp3_tmp_tbl]
    mov edx, eax
    shr edx, 10
    mov [edi + MSI_TBL0], dl
    mov edx, eax
    shr edx, 5
    and edx, 31
    mov [edi + MSI_TBL1], dl
    and eax, 31
    mov [edi + MSI_TBL2], al

    ; preflag (MPEG-1 reads 1 bit; MPEG-2 = scalefac_compress >= 500)
    cmp byte [mp3_is_mpeg1], 1
    jne .pf_m2
    mov eax, 1
    call mp3_get_bits
    mov [edi + MSI_PREFLAG], al
    jmp .pf_done
.pf_m2:
    xor al, al
    cmp word [edi + MSI_SCF_COMP], 500
    jb .pf_st
    mov al, 1
.pf_st:
    mov [edi + MSI_PREFLAG], al
.pf_done:
    mov eax, 1
    call mp3_get_bits
    mov [edi + MSI_SCF_SCALE], al
    mov eax, 1
    call mp3_get_bits
    mov [edi + MSI_C1_TBL], al
    mov eax, [mp3_scfsi_all]
    shr eax, 12
    and eax, 15
    mov [edi + MSI_SCFSI], al
    shl dword [mp3_scfsi_all], 4

    add edi, 48
    inc ecx
    jmp .si_l

.si_done:
    ; Byte-align after side info -> frame_main_data
    mov esi, [mp3_br_ptr]
    cmp byte [mp3_br_bit], 0
    je .md_al
    inc esi
.md_al:
    mov ecx, [mp3_next_frame]
    sub ecx, esi                        ; frame_bytes
    test ecx, ecx
    jle .bad_frame
    mov [mp3_f_md_ptr], esi
    mov [mp3_f_md_len], ecx

    ; Assemble MP3_MAINDATA = reservoir_tail[main_data_begin] + frame_main_data
    mov eax, [mp3_main_begin]
    mov ebx, [mp3_res_len]
    mov [mp3_have_res], 1
    cmp eax, ebx
    jbe .md_copy
    mov byte [mp3_have_res], 0
    mov eax, ebx                        ; bytes_have = min(res_len, main_data_begin)
.md_copy:
    ; Copy bytes_have from end of MP3_RESERVOIR
    push eax
    mov edi, MP3_MAINDATA
    mov esi, MP3_RESERVOIR
    add esi, ebx
    sub esi, eax
    mov ecx, eax
    rep movsb
    ; Append frame_main_data
    mov esi, [mp3_f_md_ptr]
    mov ecx, [mp3_f_md_len]
    rep movsb
    pop eax
    add eax, [mp3_f_md_len]             ; total maindata bytes
    mov [mp3_md_len], eax
    mov dword [mp3_md_base], MP3_MAINDATA
    mov dword [mp3_br_ptr], MP3_MAINDATA
    mov byte [mp3_br_bit], 0
    lea edx, [MP3_MAINDATA + eax]
    mov [mp3_br_end], edx

    ; If reservoir didn't have enough bytes yet, save tail & output silent frame
    cmp byte [mp3_have_res], 1
    je .decode_grs
    mov edi, MP3_PCM_OUT
    xor eax, eax
    mov ecx, [mp3_frame_samples]
    rep stosd
    jmp .save_res

.decode_grs:
    mov dword [mp3_pcm_wr], 0
    xor ebx, ebx                        ; gr = 0..gr_cnt-1
.gr_l:
    cmp ebx, [mp3_gr_cnt]
    jae .save_res
    ; Clear XR buffer for both channels
    mov edi, MP3_XR_BUF
    xor eax, eax
    mov ecx, 576 * 2
    rep stosd

    ; Decode scalefactors + Huffman for each channel
    xor ecx, ecx
.ch_dec_l:
    cmp ecx, [mp3_channels]
    jae .ch_dec_d
    push ebx
    push ecx
    call mp3_decode_gr_ch
    pop ecx
    pop ebx
    inc ecx
    jmp .ch_dec_l
.ch_dec_d:
    ; Stereo processing (Intensity Stereo or M/S Stereo)
    cmp dword [mp3_channels], 2
    jne .st_done
    cmp byte [mp3_mode], 1
    jne .st_done
    test byte [mp3_mode_ext], 1
    jz .chk_ms
    push ebx
    call mp3_intensity_stereo
    pop ebx
    jmp .st_done
.chk_ms:
    test byte [mp3_mode_ext], 2
    jz .st_done
    call mp3_ms_stereo
.st_done:
    ; Per-channel reorder, antialias, IMDCT (36/12-pt), sign flip, polyphase synth
    xor ecx, ecx
.ch_syn_l:
    cmp ecx, [mp3_channels]
    jae .ch_syn_d
    push ebx
    push ecx
    call mp3_imdct_and_synth
    pop ecx
    pop ebx
    inc ecx
    jmp .ch_syn_l
.ch_syn_d:
    add dword [mp3_pcm_wr], 576
    inc ebx
    jmp .gr_l

.save_res:
    ; Save remaining maindata tail (up to 511 B) into MP3_RESERVOIR
    call mp3_bs_pos
    add eax, 7
    shr eax, 3                          ; byte pos
    mov ecx, [mp3_md_len]
    sub ecx, eax                        ; remains
    cmp ecx, 0
    jle .res_zero
    cmp ecx, 511
    jbe .res_cp_s
    add eax, ecx
    sub eax, 511
    mov ecx, 511
.res_cp_s:
    lea esi, [MP3_MAINDATA + eax]
    mov edi, MP3_RESERVOIR
    mov [mp3_res_len], ecx
    rep movsb
    jmp .adv_ok
.res_zero:
    mov dword [mp3_res_len], 0
.adv_ok:
    mov eax, [mp3_next_frame]
    mov [mp3_buf_pos], eax
    inc dword [mp3_frames_dec]
    popad
    stc
    ret

.bad_frame:
    ; Skip bad frame and output silence to keep stream advancing cleanly
    mov eax, [mp3_next_frame]
    mov [mp3_buf_pos], eax
    mov edi, MP3_PCM_OUT
    xor eax, eax
    mov ecx, [mp3_frame_samples]
    rep stosd
    popad
    stc
    ret
.eof:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; mp3_decode_gr_ch: EBX = gr, ECX = ch -> scalefactors + Huffman into MP3_XR_BUF
; ----------------------------------------------------------------------------
mp3_decode_gr_ch:
    pushad
    mov [mp3_cur_gr], ebx
    mov [mp3_cur_ch], ecx
    mov eax, ebx
    imul eax, [mp3_channels]
    add eax, ecx
    imul eax, 48
    add eax, MP3_SIDE_BUF
    mov [mp3_cur_si], eax

    call mp3_bs_pos
    mov esi, [mp3_cur_si]
    add eax, [esi + MSI_PART23]
    mov [mp3_p23_limit], eax

    call mp3_decode_scalefactors
    call mp3_decode_huffman

    ; Seek bit position strictly to layer3gr_limit
    mov eax, [mp3_p23_limit]
    mov edx, eax
    shr edx, 3
    add edx, [mp3_md_base]
    mov [mp3_br_ptr], edx
    and eax, 7
    mov [mp3_br_bit], al
    popad
    ret

; ----------------------------------------------------------------------------
; mp3_decode_scalefactors: exact port of minimp3 L3_decode_scalefactors
; ----------------------------------------------------------------------------
mp3_decode_scalefactors:
    pushad
    mov esi, [mp3_cur_si]
    ; partition index = !!n_short_sfb + !n_long_sfb (0=long, 1=mixed, 2=short)
    xor eax, eax
    cmp byte [esi + MSI_NSHORT], 0
    je .p1
    inc eax
.p1:
    cmp byte [esi + MSI_NLONG], 0
    jne .p2
    inc eax
.p2:
    imul eax, 28
    add eax, mp3_scf_part
    mov [mp3_part_ptr], eax

    movzx ebp, byte [esi + MSI_SCFSI]
    cmp byte [mp3_is_mpeg1], 1
    jne .scf_m2

    ; MPEG-1 scalefactor bit widths
    movzx eax, word [esi + MSI_SCF_COMP]
    movzx eax, byte [mp3_scfc_m1 + eax]
    mov edx, eax
    shr edx, 2
    mov [mp3_scf_sz + 0], dl
    mov [mp3_scf_sz + 1], dl
    and eax, 3
    mov [mp3_scf_sz + 2], al
    mov [mp3_scf_sz + 3], al
    jmp .rd_scf

.scf_m2:
    ; MPEG-2 / MPEG-2.5 scalefactor bit widths (exact port of g_mod loop)
    xor edi, edi                        ; ist = (mode==1 && mode_ext&1 && ch==1)
    cmp byte [mp3_mode], 1
    jne .m2_ist
    test byte [mp3_mode_ext], 1
    jz .m2_ist
    cmp dword [mp3_cur_ch], 1
    jne .m2_ist
    inc edi
.m2_ist:
    movzx eax, word [esi + MSI_SCF_COMP]
    mov ecx, edi
    shr eax, cl                         ; sfc = scf_comp >> ist
    mov ecx, edi
    imul ecx, 12                        ; k = ist * 12
.m2_k:
    mov dword [mp3_m2_prod], 1
    push ecx
    mov ebx, 3
.m2_i:
    push eax
    xor edx, edx
    div dword [mp3_m2_prod]
    movzx ecx, byte [mp3_scfc_m2_mod + ecx + ebx]
    xor edx, edx
    div ecx
    mov [mp3_scf_sz + ebx], dl
    pop eax
    pop edx                             ; peek k
    push edx
    movzx ecx, byte [mp3_scfc_m2_mod + edx + ebx]
    imul ecx, [mp3_m2_prod]
    mov [mp3_m2_prod], ecx
    mov ecx, edx
    dec ebx
    jns .m2_i
    pop ecx
    sub eax, [mp3_m2_prod]
    js .m2_done
    add ecx, 4
    jmp .m2_k
.m2_done:
    add [mp3_part_ptr], ecx
    mov ebp, -16

.rd_scf:
    ; Read 4 scalefactor bands into MP3_ISCF & MP3_IST_POS[ch]
    mov eax, [mp3_cur_ch]
    imul eax, 48
    add eax, MP3_IST_POS
    mov [mp3_ist_ptr], eax
    mov dword [mp3_iscf_ptr], MP3_ISCF
    xor ebx, ebx                        ; i = 0..3
.rs_i:
    cmp ebx, 4
    jae .rs_done
    mov eax, [mp3_part_ptr]
    movzx ecx, byte [eax + ebx]         ; cnt
    test ecx, ecx
    jz .rs_done
    test ebp, 8
    jz .rs_read
    ; Copy from ist_pos (scfsi reuse)
    push esi
    mov esi, [mp3_ist_ptr]
    mov edi, [mp3_iscf_ptr]
    rep movsb
    pop esi
    movzx ecx, byte [eax + ebx]
    jmp .rs_adv
.rs_read:
    movzx edx, byte [mp3_scf_sz + ebx]  ; bits
    test edx, edx
    jnz .rs_bits
    push edi
    mov edi, [mp3_iscf_ptr]
    xor eax, eax
    push ecx
    rep stosb
    pop ecx
    mov edi, [mp3_ist_ptr]
    push ecx
    rep stosb
    pop ecx
    pop edi
    jmp .rs_adv
.rs_bits:
    push ecx
    mov edi, -1                         ; max_scf = -1 unless scfsi < 0
    test ebp, ebp
    jns .rs_bmax
    mov edi, 1
    push ecx
    mov cl, dl
    shl edi, cl
    pop ecx
    dec edi
.rs_bmax:
    xor eax, eax                        ; k = 0..cnt-1
    mov [mp3_tmp_k], eax
.rs_kl:
    cmp [mp3_tmp_k], ecx
    jae .rs_kd
    push ecx
    mov eax, edx
    call mp3_get_bits
    mov ecx, [mp3_tmp_k]
    push edx
    mov edx, [mp3_iscf_ptr]
    mov [edx + ecx], al
    mov edx, [mp3_ist_ptr]
    cmp eax, edi
    jne .rs_st_i
    mov al, 0xFF
.rs_st_i:
    mov [edx + ecx], al
    pop edx
    pop ecx
    inc dword [mp3_tmp_k]
    jmp .rs_kl
.rs_kd:
    pop ecx
.rs_adv:
    add [mp3_iscf_ptr], ecx
    add [mp3_ist_ptr], ecx
    shl ebp, 1
    inc ebx
    jmp .rs_i
.rs_done:
    mov eax, [mp3_iscf_ptr]
    mov word [eax], 0
    mov byte [eax + 2], 0

    ; Apply subblock_gain (short/mixed) OR preflag (long)
    movzx ecx, byte [esi + MSI_SCF_SCALE]
    inc ecx                             ; scf_shift = scalefac_scale + 1
    mov [mp3_scf_shift], ecx
    movzx edx, byte [esi + MSI_NSHORT]
    test edx, edx
    jz .chk_pre
    movzx eax, byte [esi + MSI_NLONG]
    mov ebx, 3
    sub ebx, ecx                        ; sh = 3 - scf_shift
    push ecx
    mov ecx, ebx
    xor edi, edi
.sbg_l:
    cmp edi, edx
    jae .sbg_d
    push ebx
    movzx ebx, byte [esi + MSI_SBG0]
    shl ebx, cl
    add [MP3_ISCF + eax + edi + 0], bl
    movzx ebx, byte [esi + MSI_SBG1]
    shl ebx, cl
    add [MP3_ISCF + eax + edi + 1], bl
    movzx ebx, byte [esi + MSI_SBG2]
    shl ebx, cl
    add [MP3_ISCF + eax + edi + 2], bl
    pop ebx
    add edi, 3
    jmp .sbg_l
.sbg_d:
    pop ecx
    jmp .calc_scf

.chk_pre:
    cmp byte [esi + MSI_PREFLAG], 0
    je .calc_scf
    xor ebx, ebx
.pre_l:
    cmp ebx, 10
    jae .calc_scf
    mov al, [mp3_preamp + ebx]
    add [MP3_ISCF + 11 + ebx], al
    inc ebx
    jmp .pre_l

.calc_scf:
    ; scf[i] = 2^((global_gain - 210 - (is_ms?2:0) - (iscf[i] << scf_shift)) / 4.0)
    mov eax, [esi + MSI_GAIN]
    sub eax, 210
    cmp byte [mp3_mode], 1
    jne .g_ok
    test byte [mp3_mode_ext], 2
    jz .g_ok
    sub eax, 2                          ; M/S stereo 1/sqrt(2) compensation
.g_ok:
    mov [mp3_gain_exp], eax
    movzx edx, byte [esi + MSI_NLONG]
    movzx ebx, byte [esi + MSI_NSHORT]
    add edx, ebx
    xor ebx, ebx
.cs_l:
    cmp ebx, edx
    jae .cs_d
    movzx eax, byte [MP3_ISCF + ebx]
    mov ecx, [mp3_scf_shift]
    shl eax, cl
    mov ecx, [mp3_gain_exp]
    sub ecx, eax
    mov eax, ecx
    call mp3_pow2_q2
    fstp dword [MP3_SCF_F + ebx*4]
    inc ebx
    jmp .cs_l
.cs_d:
    popad
    ret

; ----------------------------------------------------------------------------
; mp3_decode_huffman: exact port of minimp3 L3_huffman (all 34 tables + count1)
; ----------------------------------------------------------------------------
mp3_decode_huffman:
    pushad
    mov esi, [mp3_cur_si]
    mov eax, [mp3_cur_ch]
    imul eax, 576 * 4
    lea edi, [MP3_XR_BUF + eax]
    mov [mp3_dst_ptr], edi
    lea eax, [edi + 576*4]
    mov [mp3_dst_end], eax

    mov eax, [esi + MSI_SFBTAB]
    mov [mp3_sfb_ptr], eax
    mov dword [mp3_scf_ptr], MP3_SCF_F
    mov eax, [esi + MSI_BIGVAL]
    mov [mp3_bv_left], eax
    mov dword [mp3_ireg], 0
    mov dword [mp3_one_f], 0

    ; --- Big values (up to 3 regions) ---
.reg_l:
    cmp dword [mp3_bv_left], 0
    jle .count1_init
    call mp3_bs_pos
    cmp eax, [mp3_p23_limit]
    jg .count1_init
    mov ebx, [mp3_ireg]
    cmp ebx, 3
    jae .count1_init
    inc dword [mp3_ireg]
    movzx eax, byte [esi + MSI_TBL0 + ebx]
    movzx ecx, byte [esi + MSI_REG0 + ebx]
    mov [mp3_reg_cnt], ecx
    movzx ecx, byte [mp3_linbits + eax]
    mov [mp3_cur_linb], ecx
    movzx eax, word [mp3_tabindex + eax*2]
    shl eax, 1
    add eax, mp3_huff_tabs
    mov [mp3_cb_ptr], eax

.sfb_l:
    mov eax, [mp3_sfb_ptr]
    movzx ecx, byte [eax]
    inc dword [mp3_sfb_ptr]
    shr ecx, 1                          ; np = *sfb++ / 2
    mov [mp3_np], ecx
    mov eax, [mp3_scf_ptr]
    mov eax, [eax]
    add dword [mp3_scf_ptr], 4
    mov [mp3_one_f], eax

    mov ebx, ecx
    cmp ebx, [mp3_bv_left]
    jbe .pair_go
    mov ebx, [mp3_bv_left]
.pair_go:
    test ebx, ebx
    jz .sfb_nx
.pair_l:
    push ebx
    call mp3_bs_pos
    cmp eax, [mp3_p23_limit]
    jg .pair_brk

    ; Multi-level 5-bit-first Huffman lookup (matches minimp3 exactly)
    mov eax, 5
    mov [mp3_hw], eax
    call mp3_peek_bits
    mov edx, [mp3_cb_ptr]
    movsx ebx, word [edx + eax*2]
.h_tr:
    test ebx, ebx
    jns .h_leaf
    mov eax, [mp3_hw]
    call mp3_flush_bits
    mov eax, ebx
    and eax, 7
    mov [mp3_hw], eax
    sar ebx, 3
    call mp3_peek_bits
    sub eax, ebx
    mov edx, [mp3_cb_ptr]
    movsx ebx, word [edx + eax*2]
    jmp .h_tr
.h_leaf:
    mov eax, ebx
    sar eax, 8
    call mp3_flush_bits

    ; Decode 2 values (low nibble, then high nibble)
    mov ecx, 2
.hv_2:
    push ecx
    push ebx
    mov eax, ebx
    and eax, 0x0F                       ; lsb
    cmp eax, 15
    jne .hv_nolin
    mov ecx, [mp3_cur_linb]
    test ecx, ecx
    jz .hv_nolin
    push eax
    mov eax, ecx
    call mp3_get_bits
    pop ecx
    add eax, ecx
.hv_nolin:
    cmp eax, 8207
    jbe .hv_cl
    mov eax, 8207
.hv_cl:
    mov edi, [mp3_dst_ptr]
    cmp edi, [mp3_dst_end]
    jae .hv_skip
    test eax, eax
    jz .hv_zero
    fld dword [MP3_POW43_TAB + eax*4]
    fld dword [mp3_one_f]
    fmulp st1, st0
    mov eax, 1
    call mp3_get_bits
    test eax, eax
    jz .hv_st
    fchs
.hv_st:
    fstp dword [edi]
    jmp .hv_skip
.hv_zero:
    mov dword [edi], 0
.hv_skip:
    add dword [mp3_dst_ptr], 4
    pop ebx
    shr ebx, 4
    pop ecx
    dec ecx
    jnz .hv_2

    pop ebx
    dec ebx
    jnz .pair_l
    jmp .sfb_nx
.pair_brk:
    pop ebx
.sfb_nx:
    mov eax, [mp3_np]
    sub [mp3_bv_left], eax
    cmp dword [mp3_bv_left], 0
    jle .count1_init
    dec dword [mp3_reg_cnt]
    jns .sfb_l
    jmp .reg_l

    ; --- Count1 quads (tables 32 / 33) ---
.count1_init:
    mov eax, 1
    sub eax, [mp3_bv_left]
    mov [mp3_np], eax
    mov ebx, mp3_tab32
    cmp byte [esi + MSI_C1_TBL], 0
    je .c1_cb
    mov ebx, mp3_tab33
.c1_cb:
    mov [mp3_cb_ptr], ebx
.c1_l:
    mov eax, [mp3_dst_ptr]
    cmp eax, [mp3_dst_end]
    jae .done
    mov eax, 4
    call mp3_peek_bits
    mov ebx, [mp3_cb_ptr]
    movzx edx, byte [ebx + eax]
    test dl, 8
    jnz .c1_fl
    ; Secondary tab32 lookup: do NOT flush 4 bits first (leaf & 7 is total len)
    push edx
    mov eax, edx
    and eax, 3                          ; extra bits (e.g. 1..2)
    add eax, 4                          ; peek 4 + extra bits
    call mp3_peek_bits
    pop edx
    push ecx
    mov cl, dl
    and cl, 3
    mov ebx, 1
    shl ebx, cl
    dec ebx                             ; mask = (1 << extra) - 1
    pop ecx
    and eax, ebx
    shr edx, 3
    add edx, eax
    mov ebx, [mp3_cb_ptr]
    movzx edx, byte [ebx + edx]
.c1_fl:
    mov eax, edx
    and eax, 7
    call mp3_flush_bits
    call mp3_bs_pos
    cmp eax, [mp3_p23_limit]
    jg .done

    ; Reload scalefactor helper for pair 0..1, then 2..3
    dec dword [mp3_np]
    jnz .c1_01
    mov eax, [mp3_sfb_ptr]
    movzx eax, byte [eax]
    inc dword [mp3_sfb_ptr]
    shr eax, 1
    test eax, eax
    jz .done
    mov [mp3_np], eax
    mov eax, [mp3_scf_ptr]
    mov eax, [eax]
    add dword [mp3_scf_ptr], 4
    mov [mp3_one_f], eax
.c1_01:
    mov ecx, 0
    call .c1_emit
    mov ecx, 1
    call .c1_emit

    dec dword [mp3_np]
    jnz .c1_23
    mov eax, [mp3_sfb_ptr]
    movzx eax, byte [eax]
    inc dword [mp3_sfb_ptr]
    shr eax, 1
    test eax, eax
    jz .done
    mov [mp3_np], eax
    mov eax, [mp3_scf_ptr]
    mov eax, [eax]
    add dword [mp3_scf_ptr], 4
    mov [mp3_one_f], eax
.c1_23:
    mov ecx, 2
    call .c1_emit
    mov ecx, 3
    call .c1_emit

    add dword [mp3_dst_ptr], 16
    jmp .c1_l

.c1_emit:
    push edx
    mov eax, 128
    shr eax, cl
    test edx, eax
    jz .c1e_d
    mov edi, [mp3_dst_ptr]
    lea edi, [edi + ecx*4]
    cmp edi, [mp3_dst_end]
    jae .c1e_d
    mov eax, 1
    call mp3_get_bits
    mov edx, [mp3_one_f]
    test eax, eax
    jz .c1e_st
    xor edx, 0x80000000
.c1e_st:
    mov [edi], edx
.c1e_d:
    pop edx
    ret

.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Stereo Processing: Mid/Side & Intensity Stereo
; ----------------------------------------------------------------------------
mp3_ms_stereo:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, 576
    jae .d
    fld dword [MP3_XR_BUF + ecx*4]
    fld dword [MP3_XR_BUF + 576*4 + ecx*4]
    fld st1
    fadd st0, st1                       ; M + S (1/sqrt(2) already in gain_exp!)
    fstp dword [MP3_XR_BUF + ecx*4]
    fsubp st1, st0                      ; M - S
    fstp dword [MP3_XR_BUF + 576*4 + ecx*4]
    inc ecx
    jmp .l
.d:
    popad
    ret

mp3_intensity_stereo:
    pushad
    ; EBX = gr; gr_info = side_buf[gr*2 + 0]
    mov eax, ebx
    shl eax, 1
    imul eax, 48
    add eax, MP3_SIDE_BUF
    mov esi, eax
    movzx edi, byte [esi + MSI_NLONG]
    movzx edx, byte [esi + MSI_NSHORT]
    add edi, edx                        ; n_sfb
    mov [mp3_is_nsfb], edi
    mov eax, [esi + MSI_SFBTAB]
    mov [mp3_is_sfb], eax

    ; Find max non-zero right-channel band per window
    mov dword [mp3_max_b + 0], -1
    mov dword [mp3_max_b + 4], -1
    mov dword [mp3_max_b + 8], -1
    mov edx, MP3_XR_BUF + 576*4
    xor ecx, ecx
.tb_l:
    cmp ecx, edi
    jae .tb_d
    mov eax, [mp3_is_sfb]
    movzx ebx, byte [eax + ecx]         ; band len
    push ecx
    xor eax, eax
.tb_k:
    cmp eax, ebx
    jae .tb_nx
    cmp dword [edx + eax*4], 0
    jne .tb_hit
    inc eax
    jmp .tb_k
.tb_hit:
    mov eax, ecx
    push edx
    xor edx, edx
    mov ecx, 3
    div ecx
    pop edx
    pop ecx
    mov [mp3_max_b + eax*4], ecx
    jmp .tb_adv
.tb_nx:
    pop ecx
.tb_adv:
    lea edx, [edx + ebx*4]
    inc ecx
    jmp .tb_l
.tb_d:
    cmp byte [esi + MSI_NLONG], 0
    je .is_def
    mov eax, [mp3_max_b + 0]
    cmp eax, [mp3_max_b + 4]
    jge .m1
    mov eax, [mp3_max_b + 4]
.m1:
    cmp eax, [mp3_max_b + 8]
    jge .m2
    mov eax, [mp3_max_b + 8]
.m2:
    mov [mp3_max_b + 0], eax
    mov [mp3_max_b + 4], eax
    mov [mp3_max_b + 8], eax
.is_def:
    ; Propagate top-band intensity position (exact port of minimp3 L3_intensity_stereo)
    push esi
    mov edi, 1
    cmp byte [esi + MSI_NSHORT], 0
    je .is_mb_ok
    mov edi, 3
.is_mb_ok:
    movzx eax, byte [esi + MSI_NLONG]
    movzx edx, byte [esi + MSI_NSHORT]
    add eax, edx                        ; n_sfb
    sub eax, edi                        ; base = n_sfb - max_blocks
    mov dl, 3
    cmp byte [mp3_is_mpeg1], 1
    je .is_dp_ok
    xor dl, dl
.is_dp_ok:
    xor ecx, ecx
.is_prop_l:
    cmp ecx, edi
    jae .is_prop_d
    push eax
    add eax, ecx                        ; itop
    push eax
    sub eax, edi                        ; prev = itop - max_blocks
    js .is_use_def
    cmp [mp3_max_b + ecx*4], eax
    jge .is_use_def
    mov al, [MP3_IST_POS + 48 + eax]
    jmp .is_st_top
.is_use_def:
    mov al, dl
.is_st_top:
    pop ebx                             ; itop
    mov [MP3_IST_POS + 48 + ebx], al
    pop eax
    inc ecx
    jmp .is_prop_l
.is_prop_d:
    pop esi
    ; Save mpeg2_sh = gr[1].scalefac_compress & 1
    movzx eax, word [esi + 48 + MSI_SCF_COMP]
    and eax, 1
    mov [mp3_is_m2sh], eax

    ; Process each band: intensity pan if i > max_band && ipos < max_pos
    mov eax, 7
    cmp byte [mp3_is_mpeg1], 1
    je .is_mp
    mov eax, 64
.is_mp:
    mov [mp3_is_maxp], eax
    mov edi, MP3_XR_BUF
    xor ecx, ecx
.sp_l:
    mov eax, [mp3_is_sfb]
    movzx ebx, byte [eax + ecx]
    test ebx, ebx
    jz .sp_d
    movzx edx, byte [MP3_IST_POS + 48 + ecx]
    push ecx
    push edx
    mov eax, ecx
    xor edx, edx
    push ebx
    mov ebx, 3
    div ebx
    pop ebx
    mov eax, [mp3_max_b + edx*4]
    pop edx
    pop ecx
    cmp ecx, eax
    jle .sp_ms
    cmp edx, [mp3_is_maxp]
    jae .sp_ms
    ; Intensity stereo panning (MPEG-1 table or MPEG-2 power-of-2)
    cmp byte [mp3_is_mpeg1], 1
    jne .sp_m2
    fld dword [mp3_pan + edx*8 + 0]     ; kl
    fld dword [mp3_pan + edx*8 + 4]     ; kr
    jmp .sp_scale
.sp_m2:
    fld1                                ; kl = 1.0
    mov eax, edx
    inc eax
    shr eax, 1
    push ecx
    mov ecx, [mp3_is_m2sh]
    shl eax, cl
    pop ecx
    call mp3_pow2_q2                    ; st0 = kr, st1 = kl
    test edx, 1
    jz .sp_scale
    fxch                                ; swap kl/kr if ipos odd
.sp_scale:
    test byte [mp3_mode_ext], 2
    jz .sp_pgo
    fld dword [mp3_c_sqrt2]
    fmul st2, st0
    fmulp st1, st0
.sp_pgo:
    xor eax, eax
.sp_pk:
    cmp eax, ebx
    jae .sp_pd
    fld dword [edi + eax*4]
    fld st0
    fmul st0, st2                       ; kr * L
    fstp dword [edi + 576*4 + eax*4]
    fmul st0, st2                       ; kl * L
    fstp dword [edi + eax*4]
    inc eax
    jmp .sp_pk
.sp_pd:
    fstp st0
    fstp st0
    jmp .sp_adv
.sp_ms:
    test byte [mp3_mode_ext], 2
    jz .sp_adv
    xor eax, eax
.sp_mk:
    cmp eax, ebx
    jae .sp_adv
    fld dword [edi + eax*4]
    fld dword [edi + 576*4 + eax*4]
    fld st1
    fadd st0, st1
    fstp dword [edi + eax*4]
    fsubp st1, st0
    fstp dword [edi + 576*4 + eax*4]
    inc eax
    jmp .sp_mk
.sp_adv:
    lea edi, [edi + ebx*4]
    inc ecx
    jmp .sp_l
.sp_d:
    popad
    ret

; ----------------------------------------------------------------------------
; mp3_imdct_and_synth: reorder, antialias, 36/12-pt IMDCT, sign flip, synth
;   Input: EBX = gr, ECX = ch
; ----------------------------------------------------------------------------
mp3_imdct_and_synth:
    pushad
    mov [mp3_cur_gr], ebx
    mov [mp3_cur_ch], ecx
    mov eax, ebx
    imul eax, [mp3_channels]
    add eax, ecx
    imul eax, 48
    add eax, MP3_SIDE_BUF
    mov [mp3_cur_si], eax
    mov esi, eax

    ; n_long_bands = mixed ? (2 << (raw_sr == 2)) : 0
    xor eax, eax
    cmp byte [esi + MSI_MIXED], 0
    je .nlb_d
    mov eax, 2
    cmp dword [mp3_raw_sr], 2
    jne .nlb_d
    shl eax, 1
.nlb_d:
    mov [mp3_n_long_b], eax

    ; Default aa_bands = 31; short/mixed -> n_long_bands - 1
    mov dword [mp3_aa_bands], 31
    cmp byte [esi + MSI_NSHORT], 0
    je .do_aa
    dec eax
    mov [mp3_aa_bands], eax

    ; --- Short-block reorder into MP3_REORD_TMP then copy back ---
    mov eax, [mp3_cur_ch]
    imul eax, 576 * 4
    add eax, MP3_XR_BUF
    mov ebx, [mp3_n_long_b]
    imul ebx, 18 * 4
    add eax, ebx                        ; src = grbuf + n_long_bands*18
    push eax
    mov edi, MP3_REORD_TMP
    movzx edx, byte [esi + MSI_NLONG]
    add edx, [esi + MSI_SFBTAB]         ; sfb = sfbtab + n_long_sfb
.ro_l:
    movzx ecx, byte [edx]
    test ecx, ecx
    jz .ro_cp
    add edx, 3
    xor ebx, ebx
.ro_i:
    cmp ebx, ecx
    jae .ro_adv
    mov ebp, [eax + 0]
    mov [edi + 0], ebp
    lea ebp, [eax + ecx*4]
    mov ebp, [ebp]
    mov [edi + 4], ebp
    lea ebp, [eax + ecx*8]
    mov ebp, [ebp]
    mov [edi + 8], ebp
    add eax, 4
    add edi, 12
    inc ebx
    jmp .ro_i
.ro_adv:
    lea eax, [eax + ecx*8]
    jmp .ro_l
.ro_cp:
    pop eax
    mov ecx, edi
    sub ecx, MP3_REORD_TMP
    shr ecx, 2
    mov edi, eax
    mov esi, MP3_REORD_TMP
    rep movsd

    ; --- Alias reduction (8-tap butterfly) ---
.do_aa:
    mov edx, [mp3_aa_bands]
    cmp edx, 0
    jle .imdct_start
    mov eax, [mp3_cur_ch]
    imul eax, 576 * 4
    lea esi, [MP3_XR_BUF + eax]
.aa_b:
    xor ecx, ecx
.aa_i:
    cmp ecx, 8
    jae .aa_nx
    mov eax, 17
    sub eax, ecx
    fld dword [esi + 18*4 + ecx*4]      ; u
    fld dword [esi + eax*4]             ; d
    ; u' = u*cs - d*ca
    fld st1
    fmul dword [mp3_aa_cs + ecx*4]
    fld st1
    fmul dword [mp3_aa_ca + ecx*4]
    fsubp st1, st0
    fstp dword [esi + 18*4 + ecx*4]
    ; d' = u*ca + d*cs
    fxch
    fmul dword [mp3_aa_ca + ecx*4]
    fxch
    fmul dword [mp3_aa_cs + ecx*4]
    faddp st1, st0
    fstp dword [esi + eax*4]
    inc ecx
    jmp .aa_i
.aa_nx:
    add esi, 18 * 4
    dec edx
    jnz .aa_b

    ; --- IMDCT (36-pt long/start/stop or 3x12-pt short) + overlap-add ---
.imdct_start:
    mov eax, [mp3_cur_ch]
    imul eax, 576 * 4
    lea esi, [MP3_XR_BUF + eax]
    lea edi, [MP3_PREV_BUF + eax]
    mov [mp3_cur_xr], esi
    mov [mp3_cur_prev], edi

    xor ebx, ebx                        ; sb = 0..31
.sb_l:
    cmp ebx, 32
    jae .synth
    ; Check zero energy fast-path
    mov eax, ebx
    imul eax, 18 * 4
    lea edx, [esi + eax]
    xor ecx, ecx
    xor ebp, ebp
.nz_l:
    cmp ecx, 18
    jae .nz_d
    or ebp, [edx + ecx*4]
    inc ecx
    jmp .nz_l
.nz_d:
    test ebp, ebp
    jz .sb_zero

    ; Choose block type: 0 (long) if sb < n_long_bands else side_info.block_type
    push esi
    mov esi, [mp3_cur_si]
    movzx eax, byte [esi + MSI_BLKTYPE]
    pop esi
    cmp ebx, [mp3_n_long_b]
    jae .bt_ok
    xor eax, eax
.bt_ok:
    cmp eax, 2
    je .do_short12

    ; 36-point IMDCT with window MP3_IMDCT_WIN[eax]
    imul eax, 36 * 4
    add eax, MP3_IMDCT_WIN
    mov [mp3_win_ptr], eax
    xor ecx, ecx                        ; k = 0..35
.i36_k:
    cmp ecx, 36
    jae .sb_nx
    fldz
    xor ebp, ebp                        ; n = 0..17
.i36_n:
    cmp ebp, 18
    jae .i36_w
    mov eax, ebx
    imul eax, 18
    add eax, ebp
    fld dword [esi + eax*4]
    mov eax, ebp
    imul eax, 36
    add eax, ecx
    fld dword [MP3_IMDCT_COS36 + eax*4]
    fmulp st1, st0
    faddp st1, st0
    inc ebp
    jmp .i36_n
.i36_w:
    mov eax, [mp3_win_ptr]
    fld dword [eax + ecx*4]
    fmulp st1, st0
    call .store_imdct_sample
    inc ecx
    jmp .i36_k

.do_short12:
    ; 3 overlapped 12-point IMDCTs accumulated into MP3_SHORT_TMP[0..35]
    push edi
    mov edi, MP3_SHORT_TMP
    xor eax, eax
    mov ecx, 36
    rep stosd
    pop edi
    mov eax, ebx
    imul eax, 18 * 4
    lea edx, [esi + eax]                ; X[0..17]

    xor ebp, ebp                        ; w = 0..2
.s12_w:
    cmp ebp, 3
    jae .s12_ov
    xor ecx, ecx                        ; k = 0..11
.s12_k:
    cmp ecx, 12
    jae .s12_wn
    fldz
    push ebp
    push ecx
    xor eax, eax                        ; n = 0..5
.s12_n:
    cmp eax, 6
    jae .s12_nd
    push eax
    imul eax, 3
    add eax, ebp                        ; n*3 + w
    fld dword [edx + eax*4]
    pop eax
    push eax
    imul eax, 12
    add eax, ecx
    fld dword [MP3_IMDCT_COS12 + eax*4]
    pop eax
    fmulp st1, st0
    faddp st1, st0
    inc eax
    jmp .s12_n
.s12_nd:
    pop ecx
    pop ebp
    fld dword [MP3_IMDCT_WIN + 36*8 + ecx*4]
    fmulp st1, st0
    ; accumulate at 6 + w*6 + k
    mov eax, ebp
    imul eax, 6
    add eax, 6
    add eax, ecx
    fadd dword [MP3_SHORT_TMP + eax*4]
    fstp dword [MP3_SHORT_TMP + eax*4]
    inc ecx
    jmp .s12_k
.s12_wn:
    inc ebp
    jmp .s12_w
.s12_ov:
    xor ecx, ecx
.s12_st:
    cmp ecx, 36
    jae .sb_nx
    fld dword [MP3_SHORT_TMP + ecx*4]
    call .store_imdct_sample
    inc ecx
    jmp .s12_st

.store_imdct_sample:
    cmp ecx, 18
    jae .st_prev
    mov eax, ebx
    imul eax, 18
    add eax, ecx
    fld dword [edi + eax*4]
    faddp st1, st0
    ; Frequency inversion: odd subband AND odd sample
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
    ret
.st_prev:
    mov eax, ebx
    imul eax, 18
    add eax, ecx
    sub eax, 18
    fstp dword [edi + eax*4]
    ret

.sb_zero:
    xor ecx, ecx
.sz_l:
    cmp ecx, 18
    jae .sb_nx
    mov eax, ebx
    imul eax, 18
    add eax, ecx
    mov edx, [edi + eax*4]
    mov dword [edi + eax*4], 0
    ; Apply frequency inversion to flushed overlap samples too!
    test ebx, 1
    jz .sz_st
    test ecx, 1
    jz .sz_st
    xor edx, 0x80000000
.sz_st:
    mov eax, [mp3_cur_ch]
    imul eax, 576 * 4
    push ebx
    mov ebx, ecx
    shl ebx, 7                          ; ecx * 32 * 4 bytes per time slot!
    add eax, ebx
    pop ebx
    lea eax, [eax + ebx*4]
    mov [MP3_SB_BUF + eax], edx
    inc ecx
    jmp .sz_l

.sb_nx:
    inc ebx
    jmp .sb_l

    ; --- 32-band Polyphase Synthesis Filterbank (ISO/IEC 11172-3 D[0..511]) ---
.synth:
    mov eax, [mp3_cur_ch]
    shl eax, 12
    lea edi, [MP3_SYNTH_V + eax]
    xor ebx, ebx
.syn_blk:
    cmp ebx, 18
    jae .done
    ; Shift V FIFO down 64 floats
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

    mov eax, [mp3_cur_ch]
    imul eax, 576 * 4
    mov edx, ebx
    shl edx, 7
    lea esi, [MP3_SB_BUF + eax + edx]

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
    xor ecx, ecx
.sm_i:
    cmp ecx, 64
    jae .s_win
    fldz
    xor ebp, ebp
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
    xor ecx, ecx
.su_i:
    cmp ecx, 8
    jae .s_out
    xor ebp, ebp
.su_j:
    cmp ebp, 32
    jae .su_in
    mov eax, ecx
    shl eax, 7
    add eax, ebp
    mov edx, [edi + eax*4]
    mov eax, ecx
    shl eax, 6
    add eax, ebp
    mov [MP3_SYNTH_U + eax*4], edx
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
    xor ecx, ecx
.so_j:
    cmp ecx, 32
    jae .syn_nx
    fldz
    xor ebp, ebp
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
    fld dword [mp3_c_pcm_scale]
    fmulp st1, st0
    fistp dword [mp3_f_i]
    mov eax, [mp3_f_i]
    cmp eax, 32767
    jle .cl_lo
    mov eax, 32767
.cl_lo:
    cmp eax, -32768
    jge .cl_ok
    mov eax, -32768
.cl_ok:
    mov edx, ebx
    shl edx, 5
    add edx, ecx
    add edx, [mp3_pcm_wr]
    shl edx, 2
    add edx, MP3_PCM_OUT
    cmp dword [mp3_channels], 1
    jne .wr_st
    mov [edx + 0], ax                   ; mono -> write both L & R!
    mov [edx + 2], ax
    jmp .so_nx
.wr_st:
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
; MP3 Constants, Bitrate/Sample-Rate Tables & State
; ----------------------------------------------------------------------------
mp3_c_four_thirds:  dd 0x3FAAAAAB       ; 4.0 / 3.0
mp3_c_quarter:      dd 0x3E800000       ; 0.25
mp3_c_72:           dd 0x42900000       ; 72.0
mp3_c_24:           dd 0x41C00000       ; 24.0
mp3_c_64:           dd 0x42800000       ; 64.0
mp3_c_sqrt2:        dd 0x3FB504F3       ; 1.41421356
mp3_c_d512_scale:   dd 0x38800000       ; 4.0 / 65536.0
mp3_c_pcm_scale:    dd 0x46FFFE00       ; 32767.0

mp3_br_m1:  dw 0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0
mp3_br_m2:  dw 0,  8, 16, 24, 32, 40, 48, 56,  64,  80,  96, 112, 128, 144, 160, 0
mp3_sr_all: dd 11025, 12000, 8000, 22050, 24000, 16000, 44100, 48000, 32000

mp3_f_i:            dd 0
mp3_buf_start:      dd 0
mp3_buf_len:        dd 0
mp3_buf_pos:        dd 0
mp3_buf_end:        dd 0
mp3_next_frame:     dd 0
mp3_res_len:        dd 0
mp3_md_base:        dd 0
mp3_md_len:         dd 0
mp3_f_md_ptr:       dd 0
mp3_f_md_len:       dd 0
mp3_hdr_bytes:      dd 0
mp3_is_mpeg1:       db 1
mp3_raw_sr:         dd 7
mp3_sr_idx:         dd 6
mp3_rate:           dd 48000
mp3_channels:       dd 2
mp3_bitrate:        dd 128
mp3_frame_samples:  dd 1152
mp3_frame_sz:       dd 0
mp3_frames_dec:     dd 0
mp3_mode:           db 0
mp3_mode_ext:       db 0
mp3_has_crc:        db 0
mp3_strict_sync:    db 1
mp3_saw_other_mpeg: db 0
mp3_main_begin:     dd 0
mp3_have_res:       db 0
mp3_scfsi_all:      dd 0
mp3_gr_cnt:         dd 2
mp3_si_cnt:         dd 4
mp3_tmp_tbl:        dd 0
mp3_tmp_k:          dd 0
mp3_m2_prod:        dd 1
mp3_part_ptr:       dd 0
mp3_ist_ptr:        dd 0
mp3_iscf_ptr:       dd 0
mp3_scf_sz:         db 0, 0, 0, 0
mp3_scf_shift:      dd 1
mp3_gain_exp:       dd 0
mp3_br_ptr:         dd 0
mp3_br_bit:         db 0
mp3_br_end:         dd 0
mp3_p23_limit:      dd 0
mp3_cur_gr:         dd 0
mp3_cur_ch:         dd 0
mp3_cur_si:         dd 0
mp3_cur_xr:         dd 0
mp3_cur_prev:       dd 0
mp3_dst_ptr:        dd 0
mp3_dst_end:        dd 0
mp3_sfb_ptr:        dd 0
mp3_scf_ptr:        dd 0
mp3_bv_left:        dd 0
mp3_ireg:           dd 0
mp3_reg_cnt:        dd 0
mp3_cur_linb:       dd 0
mp3_cb_ptr:         dd 0
mp3_np:             dd 0
mp3_hw:             dd 5
mp3_one_f:          dd 0
mp3_is_nsfb:        dd 0
mp3_is_sfb:         dd 0
mp3_is_maxp:        dd 7
mp3_is_m2sh:        dd 0
mp3_max_b:          dd -1, -1, -1
mp3_n_long_b:       dd 0
mp3_aa_bands:       dd 31
mp3_win_ptr:        dd 0
mp3_pcm_wr:         dd 0

%include "src/kernel/mp3_tables.inc"
%include "src/kernel/mp3_demo.inc"
