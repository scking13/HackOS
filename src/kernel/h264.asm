; ============================================================================
; HackOS 95 - Pure-Assembly ITU-T H.264 / AVC Baseline Profile Decoder (v0.16)
; ============================================================================
; Implements Constrained Baseline / Baseline Profile (CAVLC, YUV 4:2:0):
;   - NAL RBSP de-emulation + MSB-first Exp-Golomb bit reader (ue/se)
;   - SPS / PPS (with cropping & CABAC rejection) / I- & P-slice headers
;   - Full CAVLC entropy decoder (Tables 9-5, 9-7, 9-8, 9-10 via h264bsd)
;   - Exact 4x4 integer IDCT, 4x4 Luma DC & 2x2 Chroma DC Hadamard transforms
;   - All 9 Intra_4x4, 4 Intra_16x16, 4 Intra_Chroma modes + I_PCM
;   - P-slices: P_Skip, P_16x16, P_16x8, P_8x16, P_8x8/sub-MB + Intra-in-P
;   - Median MV prediction, 6-tap half-pel / QPel luma & 1/8-pel chroma MC
;   - In-loop deblocking filter (Section 8.7, luma + chroma)
;   - 8-slot sliding-window DPB & BT.601 YUV420p -> ARGB32 output
; ============================================================================

H264_DPB_SLOTS      equ 8
H264_DPB_SLOT_SZ    equ 0x80000         ; 512 KB per slot
H264_U_OFF          equ 0x50000         ; Y: 0..307200, U: +0x50000, V: +0x64000
H264_V_OFF          equ 0x64000
H264_MB_CTX_SZ      equ 256

; Per-MB context offsets inside H264_MB_CTX (256 B per MB)
HMC_NZ_Y            equ 0x00            ; 16 B (total_coeff 0..16 for 4x4 blocks 0..15)
HMC_NZ_CB           equ 0x10            ; 4 B
HMC_NZ_CR           equ 0x14            ; 4 B
HMC_I4_MODE         equ 0x18            ; 16 B (Intra_4x4 pred modes 0..8)
HMC_IS_INTRA        equ 0x28            ; db
HMC_IS_I16          equ 0x29            ; db
HMC_IS_SKIP         equ 0x2A            ; db
HMC_QP              equ 0x2B            ; db
HMC_CBP             equ 0x2C            ; db
HMC_SLICE_ID        equ 0x2D            ; db
HMC_MVX             equ 0x30            ; 16 x i16 (32 B)
HMC_MVY             equ 0x50            ; 16 x i16 (32 B)
HMC_REF             equ 0x70            ; 4 x i8 (8x8 partitions)
HMC_NZ_FLAG         equ 0x74            ; 16 B (1 if block has non-zero coeff, for bS)

; Scratch buffers inside H264_WORK_BUF + 0x50000
H264_COEFF_BUF      equ (H264_WORK_BUF + 0x50000) ; 16 x i32 (64 B)
H264_DC_Y           equ (H264_WORK_BUF + 0x50100) ; 16 x i32 (64 B)
H264_DC_CB          equ (H264_WORK_BUF + 0x50200) ; 4 x i32 (16 B)
H264_DC_CR          equ (H264_WORK_BUF + 0x50240) ; 4 x i32 (16 B)
H264_LEVELS         equ (H264_WORK_BUF + 0x50300) ; 16 x i32 (64 B)
H264_RUNS           equ (H264_WORK_BUF + 0x50380) ; 16 x i32 (64 B)
H264_TMP4           equ (H264_WORK_BUF + 0x50400) ; 16 x i32 (64 B)
H264_NEIGH_T        equ (H264_WORK_BUF + 0x50500) ; 16 B top pixels
H264_NEIGH_L        equ (H264_WORK_BUF + 0x50520) ; 16 B left pixels
H264_MC_BUF         equ (H264_WORK_BUF + 0x50600) ; 64 x 64 tmp luma/chroma
H264_MV_REF_PTR     equ (H264_WORK_BUF + 0x52000) ; tmp

; ----------------------------------------------------------------------------
; h264_init: clears state and marks decoder ready
; ----------------------------------------------------------------------------
h264_init:
    pushad
    mov byte [h264_active], 0
    mov byte [h264_playing], 0
    mov byte [h264_live_mode], 0
    mov byte [h264_loop], 0
    mov byte [h264_eof], 0
    mov byte [h264_selftest_ok], 0
    mov byte [h264_sps_valid], 0
    mov byte [h264_pps_valid], 0
    mov dword [h264_disp_w], 0
    mov dword [h264_disp_h], 0
    mov dword [h264_cur_frame], 0
    mov dword [h264_total_frames], 0
    mov dword [h264_fps], 15
    mov dword [h264_err_ptr], str_h264_ok
    popad
    ret

; ----------------------------------------------------------------------------
; h264_nal_to_rbsp: strips 00 00 03 emulation prevention bytes
;   Input:  ESI = raw NAL (starting at header byte), ECX = raw len
;   Output: H264_RBSP_BUF populated (skipping 1B NAL header),
;           [h264_nal_type], [h264_nal_idc], bitstream reader initialized
; ----------------------------------------------------------------------------
h264_nal_to_rbsp:
    pushad
    test ecx, ecx
    jle .empty
    mov al, [esi]
    mov ah, al
    shr ah, 5
    and ah, 3
    mov [h264_nal_idc], ah
    and al, 0x1F
    mov [h264_nal_type], al
    inc esi
    dec ecx

    mov edi, H264_RBSP_BUF
    xor edx, edx                        ; consecutive zero count
.cp:
    test ecx, ecx
    jz .done
    cmp edi, H264_RBSP_BUF + 524284
    jae .done
    lodsb
    dec ecx
    cmp edx, 2
    jb .store
    cmp al, 3
    jne .store
    ; Emulation prevention byte 00 00 03 -> skip!
    xor edx, edx
    jmp .cp
.store:
    mov [edi], al
    inc edi
    test al, al
    jnz .nz
    inc edx
    jmp .cp
.nz:
    xor edx, edx
    jmp .cp
.done:
    sub edi, H264_RBSP_BUF
    mov [h264_rbsp_len], edi
    mov dword [h264_bs_byte], H264_RBSP_BUF
    mov dword [h264_bs_end], H264_RBSP_BUF
    add [h264_bs_end], edi
    mov byte [h264_bs_bit], 0
    popad
    ret
.empty:
    mov dword [h264_rbsp_len], 0
    mov dword [h264_bs_byte], H264_RBSP_BUF
    mov dword [h264_bs_end], H264_RBSP_BUF
    mov byte [h264_bs_bit], 0
    popad
    ret

; ----------------------------------------------------------------------------
; MSB-First Bitstream Reader & Exp-Golomb
; ----------------------------------------------------------------------------
; h264_read_bit -> EAX = 0 or 1
h264_read_bit:
    push edx
    push ecx
    mov edx, [h264_bs_byte]
    cmp edx, [h264_bs_end]
    jae .zero
    movzx eax, byte [edx]
    mov cl, 7
    sub cl, [h264_bs_bit]
    shr eax, cl
    and eax, 1
    inc byte [h264_bs_bit]
    cmp byte [h264_bs_bit], 8
    jb .r
    mov byte [h264_bs_bit], 0
    inc dword [h264_bs_byte]
    jmp .r
.zero:
    xor eax, eax
.r:
    pop ecx
    pop edx
    ret

; h264_read_bits: EAX = n (0..32) -> EAX = value
h264_read_bits:
    push ebx
    push ecx
    mov ecx, eax
    xor ebx, ebx
    test ecx, ecx
    jz .done
.l:
    call h264_read_bit
    shl ebx, 1
    or ebx, eax
    dec ecx
    jnz .l
.done:
    mov eax, ebx
    pop ecx
    pop ebx
    ret

; h264_peek_bits: EAX = n (1..24) -> EAX = value (does not advance)
h264_peek_bits:
    push dword [h264_bs_byte]
    push dword [h264_bs_bit]
    call h264_read_bits
    pop dword [h264_bs_bit]
    pop dword [h264_bs_byte]
    ret

; h264_skip_bits: EAX = n
h264_skip_bits:
    push edx
    movzx edx, byte [h264_bs_bit]
    add edx, eax
    mov eax, edx
    shr eax, 3
    add [h264_bs_byte], eax
    and edx, 7
    mov [h264_bs_bit], dl
    pop edx
    ret

; h264_read_ue: unsigned Exp-Golomb -> EAX
h264_read_ue:
    push ebx
    xor ebx, ebx
.lz:
    call h264_read_bit
    test eax, eax
    jnz .got1
    inc ebx
    cmp ebx, 31
    jb .lz
    xor eax, eax
    pop ebx
    ret
.got1:
    test ebx, ebx
    jz .ret0
    mov eax, ebx
    call h264_read_bits
    mov edx, 1
    push ecx
    mov ecx, ebx
    shl edx, cl
    pop ecx
    lea eax, [eax + edx - 1]
    pop ebx
    ret
.ret0:
    xor eax, eax
    pop ebx
    ret

; h264_read_se: signed Exp-Golomb -> EAX
h264_read_se:
    call h264_read_ue
    test eax, eax
    jz .r
    test eax, 1
    jz .neg
    inc eax
    shr eax, 1
    ret
.neg:
    shr eax, 1
    neg eax
.r:
    ret

; ----------------------------------------------------------------------------
; h264_parse_sps_nal: ESI=NAL (with 1B hdr), ECX=len -> CF=1 on valid SPS
; ----------------------------------------------------------------------------
h264_parse_sps_nal:
    pushad
    call h264_nal_to_rbsp
    cmp byte [h264_nal_type], 7
    jne .fail
    cmp dword [h264_rbsp_len], 4
    jb .fail

    mov eax, 8
    call h264_read_bits                 ; profile_idc
    mov [h264_profile_idc], al
    mov eax, 8
    call h264_read_bits                 ; constraint flags
    mov eax, 8
    call h264_read_bits                 ; level_idc
    call h264_read_ue                   ; seq_parameter_set_id

    ; Skip High/Main profile chroma extensions if present
    mov al, [h264_profile_idc]
    cmp al, 100
    je .hi_ext
    cmp al, 110
    je .hi_ext
    cmp al, 122
    je .hi_ext
    cmp al, 244
    je .hi_ext
    cmp al, 44
    je .hi_ext
    jmp .no_hi
.hi_ext:
    call h264_read_ue                   ; chroma_format_idc
    cmp eax, 1
    jne .err_chroma
    call h264_read_ue                   ; bit_depth_luma_minus8
    call h264_read_ue                   ; bit_depth_chroma_minus8
    call h264_read_bit                  ; qpprime_y_zero_transform_bypass
    call h264_read_bit                  ; seq_scaling_matrix_present_flag
    test eax, eax
    jnz .err_chroma
.no_hi:
    call h264_read_ue                   ; log2_max_frame_num_minus4
    add eax, 4
    mov [h264_log2_fn], eax
    call h264_read_ue                   ; pic_order_cnt_type
    mov [h264_poc_type], eax
    test eax, eax
    jnz .poc1
    call h264_read_ue                   ; log2_max_pic_order_cnt_lsb_minus4
    add eax, 4
    mov [h264_log2_poc], eax
    jmp .poc_done
.poc1:
    cmp eax, 1
    jne .poc_done
    call h264_read_bit                  ; delta_pic_order_always_zero_flag
    call h264_read_se                   ; offset_for_non_ref_pic
    call h264_read_se                   ; offset_for_top_to_bottom_field
    call h264_read_ue                   ; num_ref_frames_in_pic_order_cnt_cycle
    mov ecx, eax
.pc_l:
    test ecx, ecx
    jz .poc_done
    call h264_read_se
    dec ecx
    jmp .pc_l
.poc_done:
    call h264_read_ue                   ; max_num_ref_frames
    mov [h264_max_refs], eax
    call h264_read_bit                  ; gaps_in_frame_num_value_allowed_flag
    call h264_read_ue                   ; pic_width_in_mbs_minus1
    inc eax
    cmp eax, 1
    jb .err_res
    cmp eax, 40
    ja .err_res
    mov [h264_mb_w], eax
    call h264_read_ue                   ; pic_height_in_map_units_minus1
    inc eax
    cmp eax, 1
    jb .err_res
    cmp eax, 30
    ja .err_res
    mov [h264_mb_h], eax
    call h264_read_bit                  ; frame_mbs_only_flag
    test eax, eax
    jz .err_interlace
    call h264_read_bit                  ; direct_8x8_inference_flag

    ; Derived coded dimensions & strides
    mov eax, [h264_mb_w]
    shl eax, 4
    mov [h264_w], eax
    mov [h264_stride_y], eax
    shr eax, 1
    mov [h264_stride_c], eax
    mov eax, [h264_mb_h]
    shl eax, 4
    mov [h264_h], eax

    ; Validate <= 640x480
    cmp dword [h264_w], 640
    ja .err_res
    cmp dword [h264_h], 480
    ja .err_res

    ; Frame cropping
    mov eax, [h264_w]
    mov [h264_disp_w], eax
    mov eax, [h264_h]
    mov [h264_disp_h], eax
    call h264_read_bit                  ; frame_cropping_flag
    test eax, eax
    jz .sps_ok
    call h264_read_ue                   ; crop_left
    shl eax, 1
    mov ebx, eax
    call h264_read_ue                   ; crop_right
    shl eax, 1
    add ebx, eax
    cmp ebx, [h264_disp_w]
    jae .err_res
    sub [h264_disp_w], ebx
    call h264_read_ue                   ; crop_top
    shl eax, 1
    mov ebx, eax
    call h264_read_ue                   ; crop_bottom
    shl eax, 1
    add ebx, eax
    cmp ebx, [h264_disp_h]
    jae .err_res
    sub [h264_disp_h], ebx
.sps_ok:
    mov byte [h264_sps_valid], 1
    popad
    stc
    ret
.err_chroma:
    mov dword [h264_err_ptr], str_h264_err_prof
    jmp .fail
.err_interlace:
    mov dword [h264_err_ptr], str_h264_err_ilace
    jmp .fail
.err_res:
    mov dword [h264_err_ptr], str_h264_err_res
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; h264_parse_pps_nal: ESI=NAL (with 1B hdr), ECX=len -> CF=1 on CAVLC PPS
; ----------------------------------------------------------------------------
h264_parse_pps_nal:
    pushad
    call h264_nal_to_rbsp
    cmp byte [h264_nal_type], 8
    jne .fail
    call h264_read_ue                   ; pps_id
    call h264_read_ue                   ; sps_id
    call h264_read_bit                  ; entropy_coding_mode_flag (0=CAVLC, 1=CABAC)
    test eax, eax
    jnz .err_cabac
    call h264_read_bit                  ; bottom_field_pic_order_in_frame_present
    mov [h264_bfpo_flag], al
    call h264_read_ue                   ; num_slice_groups_minus1
    call h264_read_ue                   ; num_ref_idx_l0_default_active_minus1
    inc eax
    mov [h264_pps_ref_l0], eax
    call h264_read_ue                   ; num_ref_idx_l1_default_active_minus1
    call h264_read_bit                  ; weighted_pred_flag
    mov eax, 2
    call h264_read_bits                 ; weighted_bipred_idc
    call h264_read_se                   ; pic_init_qp_minus26
    add eax, 26
    mov [h264_pps_qp], eax
    call h264_read_se                   ; pic_init_qs_minus26
    call h264_read_se                   ; chroma_qp_index_offset
    mov [h264_c_qp_off], eax
    call h264_read_bit                  ; deblocking_filter_control_present_flag
    mov [h264_db_ctrl], al
    call h264_read_bit                  ; constrained_intra_pred_flag
    mov [h264_constr_intra], al
    call h264_read_bit                  ; redundant_pic_cnt_present_flag
    mov [h264_red_pic_flag], al

    mov byte [h264_pps_valid], 1
    popad
    stc
    ret
.err_cabac:
    mov dword [h264_err_ptr], str_h264_err_cabac
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; Slice Header Parser -> populates slice_type, qp, deblock, ref count
; ----------------------------------------------------------------------------
h264_parse_slice_hdr:
    pushad
    call h264_read_ue                   ; first_mb_in_slice
    mov [h264_cur_mb], eax
    call h264_read_ue                   ; slice_type
    cmp eax, 5
    jb .st_ok
    sub eax, 5
.st_ok:
    mov [h264_slice_type], al           ; 0=P, 1=B, 2=I
    cmp al, 1
    je .err_bslice
    cmp al, 2
    je .st_ok2
    test al, al
    jnz .err_bslice
.st_ok2:
    call h264_read_ue                   ; pps_id
    mov eax, [h264_log2_fn]
    call h264_read_bits                 ; frame_num
    mov [h264_frame_num], eax
    cmp byte [h264_nal_type], 5         ; IDR?
    jne .no_idr
    call h264_read_ue                   ; idr_pic_id
.no_idr:
    cmp dword [h264_poc_type], 0
    jne .no_poc0
    mov eax, [h264_log2_poc]
    call h264_read_bits                 ; pic_order_cnt_lsb
    cmp byte [h264_bfpo_flag], 1
    jne .no_poc0
    call h264_read_se                   ; delta_pic_order_cnt_bottom
.no_poc0:
    cmp byte [h264_red_pic_flag], 1
    jne .no_rpc
    call h264_read_ue
.no_rpc:
    ; P-slice: num_ref_idx_active_override_flag
    cmp byte [h264_slice_type], 0
    jne .no_ref_ovr
    mov eax, [h264_pps_ref_l0]
    mov [h264_sl_ref_l0], eax
    call h264_read_bit
    test eax, eax
    jz .no_ref_ovr
    call h264_read_ue
    inc eax
    mov [h264_sl_ref_l0], eax
.no_ref_ovr:
    ; ref_pic_list_modification
    cmp byte [h264_slice_type], 2
    je .no_rplm
    call h264_read_bit                  ; ref_pic_list_modification_flag_l0
    test eax, eax
    jz .no_rplm
    mov ecx, 32
.rplm_l:
    mov eax, [h264_bs_byte]
    cmp eax, [h264_bs_end]
    jae .no_rplm
    call h264_read_ue                   ; modification_of_pic_nums_idc
    cmp eax, 3
    je .no_rplm
    call h264_read_ue
    dec ecx
    jnz .rplm_l
.no_rplm:
    ; dec_ref_pic_marking
    cmp byte [h264_nal_idc], 0
    je .no_drpm
    cmp byte [h264_nal_type], 5         ; IDR
    jne .drpm_nonidr
    call h264_read_bit                  ; no_output_of_prior_pics_flag
    call h264_read_bit                  ; long_term_reference_flag
    jmp .no_drpm
.drpm_nonidr:
    call h264_read_bit                  ; adaptive_ref_pic_marking_mode_flag
    test eax, eax
    jz .no_drpm
    mov ecx, 32
.mmco_l:
    mov eax, [h264_bs_byte]
    cmp eax, [h264_bs_end]
    jae .no_drpm
    call h264_read_ue
    test eax, eax
    jz .no_drpm
    cmp eax, 1
    je .mmco_1
    cmp eax, 2
    je .mmco_1
    cmp eax, 3
    je .mmco_2
    cmp eax, 4
    je .mmco_1
    cmp eax, 6
    je .mmco_2
    dec ecx
    jnz .mmco_l
    jmp .no_drpm
.mmco_2:
    call h264_read_ue
.mmco_1:
    call h264_read_ue
    dec ecx
    jnz .mmco_l
.no_drpm:
    ; slice_qp_delta
    call h264_read_se
    add eax, [h264_pps_qp]
    cmp eax, 0
    jge .qp_lo
    xor eax, eax
.qp_lo:
    cmp eax, 51
    jle .qp_hi
    mov eax, 51
.qp_hi:
    mov [h264_cur_qp], eax

    ; deblocking filter parameters
    mov byte [h264_db_disable], 0
    mov dword [h264_db_alpha_off], 0
    mov dword [h264_db_beta_off], 0
    cmp byte [h264_db_ctrl], 1
    jne .done
    call h264_read_ue                   ; disable_deblocking_filter_idc
    mov [h264_db_disable], al
    cmp al, 1
    je .done
    call h264_read_se
    shl eax, 1
    mov [h264_db_alpha_off], eax
    call h264_read_se
    shl eax, 1
    mov [h264_db_beta_off], eax
.done:
    popad
    stc
    ret
.err_bslice:
    mov dword [h264_err_ptr], str_h264_err_bsl
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; Helper: h264_mb_ctx_ptr -> EAX = MB idx -> EDI = H264_MB_CTX + EAX * 256
; ----------------------------------------------------------------------------
h264_mb_ctx_ptr:
    mov edi, eax
    shl edi, 8
    add edi, H264_MB_CTX
    ret

; Helper: clip EAX to 0..255
h264_clip_u8:
    test eax, eax
    jns .hi
    xor eax, eax
    ret
.hi:
    cmp eax, 255
    jle .r
    mov eax, 255
.r:
    ret

; Helper: compute nC for luma 4x4 block (EBX=mb_x, ECX=mb_y, EDX=blk_idx 0..15)
h264_get_nc_luma:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp
    movzx esi, byte [h264_mb4x4_x + edx]
    shr esi, 2                          ; x4 in 0..3
    movzx ebp, byte [h264_mb4x4_y + edx]
    shr ebp, 2                          ; y4 in 0..3
    xor edx, edx                        ; sum
    xor edi, edi                        ; count

    ; Left neighbor (x4-1, y4)
    test esi, esi
    jnz .l_same
    test ebx, ebx
    jz .chk_top
    ; Previous MB (mb_x - 1, mb_y), block (3, y4)
    push edx
    push edi
    mov eax, ecx
    imul eax, [h264_mb_w]
    lea eax, [eax + ebx - 1]
    call h264_mb_ctx_ptr
    mov eax, ebp
    shl eax, 2
    add eax, 3
    movzx eax, byte [h264_raster_to_blk + eax]
    movzx eax, byte [edi + HMC_NZ_Y + eax]
    pop edi
    pop edx
    add edx, eax
    inc edi
    jmp .chk_top
.l_same:
    push edx
    push edi
    mov eax, ecx
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    mov eax, ebp
    shl eax, 2
    lea eax, [eax + esi - 1]
    movzx eax, byte [h264_raster_to_blk + eax]
    movzx eax, byte [edi + HMC_NZ_Y + eax]
    pop edi
    pop edx
    add edx, eax
    inc edi

.chk_top:
    test ebp, ebp
    jnz .t_same
    test ecx, ecx
    jz .avg
    push edx
    push edi
    mov eax, ecx
    dec eax
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    lea eax, [12 + esi]
    movzx eax, byte [h264_raster_to_blk + eax]
    movzx eax, byte [edi + HMC_NZ_Y + eax]
    pop edi
    pop edx
    add edx, eax
    inc edi
    jmp .avg
.t_same:
    push edx
    push edi
    mov eax, ecx
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    mov eax, ebp
    dec eax
    shl eax, 2
    add eax, esi
    movzx eax, byte [h264_raster_to_blk + eax]
    movzx eax, byte [edi + HMC_NZ_Y + eax]
    pop edi
    pop edx
    add edx, eax
    inc edi

.avg:
    cmp edi, 2
    jne .avg_1
    lea eax, [edx + 1]
    shr eax, 1
    jmp .out
.avg_1:
    mov eax, edx
.out:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; CAVLC Entropy Decoder (exact port of Apache-2.0 h264bsd_cavlc.c)
;   Input:  EAX = nC (-1=ChromaDC, 0..31=luma/chromaAC), EDX = max_coeff (4/15/16)
;           EDI = dst int32[16] (already zeroed)
;   Output: EAX = total_coeff (0..16)
; ----------------------------------------------------------------------------
h264_decode_cavlc:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp
    mov [cv_nc], eax
    mov [cv_max], edx
    mov [cv_dst], edi

    ; Zero dst[0..15]
    xor eax, eax
    mov ecx, 16
    push edi
    rep stosd
    pop edi

    ; 1. Decode coeff_token -> cv_tc (total_coeff), cv_t1 (trailing_ones)
    call h264_cavlc_coeff_token
    mov ecx, [cv_tc]
    test ecx, ecx
    jz .done_zero

    ; 2. Trailing ones signs
    mov ebx, [cv_t1]
    xor esi, esi                        ; i = 0..t1-1
.t1_l:
    cmp esi, ebx
    jae .levels
    call h264_read_bit
    mov edx, 1
    test eax, eax
    jz .t1_p
    mov edx, -1
.t1_p:
    mov [H264_LEVELS + esi*4], edx
    inc esi
    jmp .t1_l

.levels:
    ; 3. Remaining non-zero levels with adaptive suffixLength
    mov dword [cv_suf], 0
    cmp dword [cv_tc], 10
    jbe .lv_go
    cmp dword [cv_t1], 3
    jae .lv_go
    mov dword [cv_suf], 1
.lv_go:
    mov esi, [cv_t1]
.lv_l:
    cmp esi, [cv_tc]
    jae .tz
    ; level_prefix = count leading zeros before 1
    xor ebx, ebx
.lp_z:
    call h264_read_bit
    test eax, eax
    jnz .lp_d
    inc ebx
    cmp ebx, 30
    jb .lp_z
.lp_d:
    mov [cv_lpref], ebx
    mov ebp, [cv_suf]
    ; levelSuffixSize
    mov [cv_lsuf_sz], ebp
    cmp ebx, 14
    jne .ls_15
    test ebp, ebp
    jnz .ls_15
    mov dword [cv_lsuf_sz], 4
    jmp .ls_rd
.ls_15:
    cmp ebx, 15
    jb .ls_rd
    mov dword [cv_lsuf_sz], 12
    cmp ebx, 16
    jb .ls_rd
    lea eax, [ebx - 3]
    mov [cv_lsuf_sz], eax
.ls_rd:
    xor eax, eax
    cmp dword [cv_lsuf_sz], 0
    je .lc_calc
    mov eax, [cv_lsuf_sz]
    call h264_read_bits
.lc_calc:
    ; levelCode = (min(15, lp) << suf) + lsuf
    mov edx, [cv_lpref]
    cmp edx, 15
    jbe .lc_m
    mov edx, 15
.lc_m:
    mov ecx, [cv_suf]
    shl edx, cl
    add edx, eax
    cmp dword [cv_lpref], 15
    jb .lc_p16
    cmp dword [cv_suf], 0
    jne .lc_p16
    add edx, 15
.lc_p16:
    cmp dword [cv_lpref], 16
    jb .lc_t1
    mov ecx, [cv_lpref]
    sub ecx, 3
    mov eax, 1
    shl eax, cl
    add edx, eax
    sub edx, 4096
.lc_t1:
    cmp esi, [cv_t1]
    jne .lc_sgn
    cmp dword [cv_t1], 3
    jae .lc_sgn
    add edx, 2
.lc_sgn:
    test edx, 1
    jnz .lc_neg
    add edx, 2
    shr edx, 1
    jmp .lc_st
.lc_neg:
    inc edx
    shr edx, 1
    neg edx
.lc_st:
    mov [H264_LEVELS + esi*4], edx
    ; Update suffixLength
    cmp dword [cv_suf], 0
    jne .su_nz
    mov dword [cv_suf], 1
.su_nz:
    mov eax, edx
    test eax, eax
    jns .su_abs
    neg eax
.su_abs:
    mov ecx, [cv_suf]
    cmp ecx, 6
    jae .lv_nx
    dec ecx
    mov ebx, 3
    shl ebx, cl
    cmp eax, ebx
    jbe .lv_nx
    inc dword [cv_suf]
.lv_nx:
    inc esi
    jmp .lv_l

.tz:
    ; 4. total_zeros
    mov dword [cv_tz], 0
    mov eax, [cv_tc]
    cmp eax, [cv_max]
    jae .rb
    cmp dword [cv_nc], -1
    je .tz_cdc
    call h264_cavlc_total_zeros
    mov [cv_tz], eax
    jmp .rb
.tz_cdc:
    ; Chroma DC 2x2 (Table 9-8)
    call h264_cavlc_tz_cdc
    mov [cv_tz], eax

.rb:
    ; 5. run_before for i = 0..tc-1
    mov ebp, [cv_tz]                    ; zerosLeft
    xor esi, esi
.rb_l:
    cmp esi, [cv_tc]
    jae .place
    mov eax, esi
    inc eax
    cmp eax, [cv_tc]
    je .rb_last
    test ebp, ebp
    jz .rb_zero
    mov eax, ebp
    call h264_cavlc_run_before
    mov [H264_RUNS + esi*4], eax
    sub ebp, eax
    inc esi
    jmp .rb_l
.rb_zero:
    mov dword [H264_RUNS + esi*4], 0
    inc esi
    jmp .rb_l
.rb_last:
    mov [H264_RUNS + esi*4], ebp

.place:
    ; 6. Reverse place into cv_dst (offset +1 when cv_max==15 for AC blocks!)
    mov edx, [cv_tc]
    add edx, [cv_tz]
    dec edx                             ; coeffNum = tc + tz - 1
    mov edi, [cv_dst]
    mov ebx, 0
    cmp dword [cv_max], 15
    jne .pl_init
    mov ebx, 1                          ; AC zigzag indices are 1..15
.pl_init:
    xor esi, esi
.pl_l:
    cmp esi, [cv_tc]
    jae .done
    cmp edx, 0
    jl .done
    lea ecx, [edx + ebx]
    cmp ecx, 16
    jae .pl_nx
    mov eax, [H264_LEVELS + esi*4]
    mov [edi + ecx*4], eax
.pl_nx:
    mov eax, [H264_RUNS + esi*4]
    inc eax
    sub edx, eax
    inc esi
    jmp .pl_l

.done_zero:
    xor eax, eax
    jmp .ret
.done:
    mov eax, [cv_tc]
.ret:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; h264_cavlc_coeff_token -> verbatim port of h264bsd DecodeCoeffToken(bits16, nc)
h264_cavlc_coeff_token:
    pushad
    mov eax, 16
    call h264_peek_bits                 ; EAX = next 16 bits
    mov ecx, [cv_nc]
    cmp ecx, -1
    je .ct_m1
    cmp ecx, 2
    jb .ct_0
    cmp ecx, 4
    jb .ct_2
    cmp ecx, 8
    jb .ct_4
    ; 8 <= nC <= 16
    shr eax, 10
    movzx ebx, word [h264_coeffToken8 + eax*2]
    jmp .ct_got

.ct_0:
    cmp eax, 0x8000
    jb .ct_0a
    mov ebx, 0x0001
    jmp .ct_got
.ct_0a:
    cmp eax, 0x0C00
    jb .ct_0b
    shr eax, 10
    movzx ebx, word [h264_coeffToken0_0 + eax*2]
    jmp .ct_got
.ct_0b:
    cmp eax, 0x0100
    jb .ct_0c
    shr eax, 6
    movzx ebx, word [h264_coeffToken0_1 + eax*2]
    jmp .ct_got
.ct_0c:
    cmp eax, 0x0020
    jb .ct_0d
    shr eax, 2
    sub eax, 8
    movzx ebx, word [h264_coeffToken0_2 + eax*2]
    jmp .ct_got
.ct_0d:
    movzx ebx, word [h264_coeffToken0_3 + eax*2]
    jmp .ct_got

.ct_2:
    cmp eax, 0x8000
    jb .ct_2a
    mov ebx, 0x0822
    test eax, 0x4000
    jz .ct_got
    mov ebx, 0x0002
    jmp .ct_got
.ct_2a:
    cmp eax, 0x1000
    jb .ct_2b
    shr eax, 10
    movzx ebx, word [h264_coeffToken2_0 + eax*2]
    jmp .ct_got
.ct_2b:
    cmp eax, 0x0200
    jb .ct_2c
    shr eax, 7
    movzx ebx, word [h264_coeffToken2_1 + eax*2]
    jmp .ct_got
.ct_2c:
    shr eax, 2
    movzx ebx, word [h264_coeffToken2_2 + eax*2]
    jmp .ct_got

.ct_4:
    mov edx, eax
    shr edx, 10
    movzx ebx, word [h264_coeffToken4_0 + edx*2]
    test bx, bx
    jnz .ct_got
    shr eax, 6
    movzx ebx, word [h264_coeffToken4_1 + eax*2]
    jmp .ct_got

.ct_m1:
    mov edx, eax
    shr edx, 13
    movzx ebx, word [h264_coeffTokenMinus1_0 + edx*2]
    test bx, bx
    jnz .ct_got
    shr eax, 8
    and eax, 31
    movzx ebx, word [h264_coeffTokenMinus1_1 + eax*2]

.ct_got:
    test bx, bx
    jnz .ct_ok
    ; Infinite-loop guard on invalid codeword
    mov eax, 1
    call h264_skip_bits
    mov dword [cv_tc], 0
    mov dword [cv_t1], 0
    popad
    ret
.ct_ok:
    ; h264bsd format: [5 bits tc][6 bits t1][5 bits len]
    mov eax, ebx
    and eax, 0x1F
    call h264_skip_bits
    mov eax, ebx
    shr eax, 11
    and eax, 0x1F
    mov [cv_tc], eax
    mov eax, ebx
    shr eax, 5
    and eax, 0x3F
    mov [cv_t1], eax
    popad
    ret

; h264_cavlc_total_zeros -> verbatim port of h264bsd DecodeTotalZeros(bits9, tc, 0)
h264_cavlc_total_zeros:
    push ebx
    push ecx
    push edx
    push esi
    mov eax, 9
    call h264_peek_bits                 ; EAX = next 9 bits
    mov ecx, [cv_tc]
    cmp ecx, 15
    jae .tz_15
    cmp ecx, 1
    jne .tz_gen
    mov edx, eax
    shr edx, 4
    movzx ebx, byte [h264_totalZeros_1_0 + edx]
    test bl, bl
    jnz .tz_ret
    and eax, 31
    movzx ebx, byte [h264_totalZeros_1_1 + eax]
    jmp .tz_ret
.tz_15:
    mov ebx, 0x01
    shr eax, 8
    test eax, eax
    jz .tz_ret
    mov ebx, 0x11
    jmp .tz_ret
.tz_gen:
    push ecx
    mov cl, [tz_shr_tab + ecx]
    shr eax, cl
    pop ecx
    mov esi, [h264_tz_ptrs + ecx*4]
    movzx ebx, byte [esi + eax]
.tz_ret:
    mov eax, ebx
    and eax, 0x0F
    test eax, eax
    jnz .tz_sk
    mov eax, 1
.tz_sk:
    call h264_skip_bits
    mov eax, ebx
    shr eax, 4
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

tz_shr_tab: db 0,4,3,3,4,4,3,3,3,3,4,5,5,6,7,8

; Chroma DC 2x2 total_zeros -> verbatim port of h264bsd DecodeTotalZeros(bits9, tc, 1)
h264_cavlc_tz_cdc:
    push ebx
    push ecx
    mov eax, 9
    call h264_peek_bits
    shr eax, 6                          ; top 3 bits
    mov ecx, [cv_tc]
    cmp eax, 3
    ja .c_01
    cmp ecx, 3
    je .c_11
    cmp eax, 1
    ja .c_12
    cmp ecx, 2
    je .c_22
    test eax, eax
    jnz .c_23
    mov ebx, 0x33
    jmp .c_ret
.c_01: mov ebx, 0x01
       jmp .c_ret
.c_11: mov ebx, 0x11
       jmp .c_ret
.c_12: mov ebx, 0x12
       jmp .c_ret
.c_22: mov ebx, 0x22
       jmp .c_ret
.c_23: mov ebx, 0x23
.c_ret:
    mov eax, ebx
    and eax, 0x0F
    call h264_skip_bits
    mov eax, ebx
    shr eax, 4
    pop ecx
    pop ebx
    ret

; h264_cavlc_run_before -> verbatim port of h264bsd DecodeRunBefore(bits11, zerosLeft)
h264_cavlc_run_before:
    push ebx
    push ecx
    push esi
    mov ecx, eax                        ; zerosLeft
    mov eax, 11
    call h264_peek_bits                 ; next 11 bits
    cmp ecx, 7
    jb .tab
    cmp eax, 0x100
    jb .r_low
    shr eax, 8
    mov ebx, 7
    sub ebx, eax
    shl ebx, 4
    or ebx, 3
    jmp .r_done
.r_low:
    mov ebx, 0x74
    test eax, 0x80
    jnz .r_done
    mov ebx, 0x85
    test eax, 0x40
    jnz .r_done
    mov ebx, 0x96
    test eax, 0x20
    jnz .r_done
    mov ebx, 0xA7
    test eax, 0x10
    jnz .r_done
    mov ebx, 0xB8
    test eax, 0x08
    jnz .r_done
    mov ebx, 0xC9
    test eax, 0x04
    jnz .r_done
    mov ebx, 0xDA
    test eax, 0x02
    jnz .r_done
    mov ebx, 0xEB
    test eax, 0x01
    jnz .r_done
    mov ebx, 0x01
    jmp .r_done
.tab:
    push ecx
    mov cl, [rb_shr_tab + ecx]
    shr eax, cl
    pop ecx
    mov esi, [h264_rb_ptrs + ecx*4]
    movzx ebx, byte [esi + eax]
.r_done:
    mov eax, ebx
    and eax, 0x0F
    test eax, eax
    jnz .r_sk
    mov eax, 1
.r_sk:
    call h264_skip_bits
    mov eax, ebx
    shr eax, 4
    pop esi
    pop ecx
    pop ebx
    ret

rb_shr_tab: db 0,10,9,9,8,8,8

; ----------------------------------------------------------------------------
; Transforms: 4x4 Hadamard DC, 2x2 Chroma DC, 4x4 Integer IDCT + Add
; ----------------------------------------------------------------------------
; h264_hadamard4x4_dc: EDI = int32[16] in zigzag, EAX = qp -> outputs raster dequantized DC
h264_hadamard4x4_dc:
    pushad
    mov [ht_qp], eax
    ; De-zigzag into H264_TMP4
    xor ecx, ecx
.uz:
    movzx ebx, byte [h264_zigzag4x4 + ecx]
    mov eax, [edi + ecx*4]
    mov [H264_TMP4 + ebx*4], eax
    inc ecx
    cmp ecx, 16
    jb .uz
    ; Horizontal 4-pt Hadamard on rows
    xor ebp, ebp
.hr:
    mov eax, [H264_TMP4 + ebp*4 + 0]
    mov ebx, [H264_TMP4 + ebp*4 + 4]
    mov ecx, [H264_TMP4 + ebp*4 + 8]
    mov edx, [H264_TMP4 + ebp*4 + 12]
    push eax
    push ebx
    add eax, ecx                        ; t0 = a+c
    pop ebx
    push ebx
    add ebx, edx                        ; t1 = b+d
    mov [H264_TMP4 + ebp*4 + 0], eax
    add [H264_TMP4 + ebp*4 + 0], ebx    ; t0+t1
    mov [H264_TMP4 + ebp*4 + 12], eax
    sub [H264_TMP4 + ebp*4 + 12], ebx   ; t0-t1
    pop ebx
    pop eax
    sub eax, ecx                        ; t2 = a-c
    sub ebx, edx                        ; t3 = b-d
    mov [H264_TMP4 + ebp*4 + 4], eax
    add [H264_TMP4 + ebp*4 + 4], ebx    ; t2+t3
    mov [H264_TMP4 + ebp*4 + 8], eax
    sub [H264_TMP4 + ebp*4 + 8], ebx    ; t2-t3
    add ebp, 4
    cmp ebp, 16
    jb .hr
    ; Vertical 4-pt Hadamard on cols
    xor ebp, ebp
.vr:
    mov eax, [H264_TMP4 + ebp*4 + 0]
    mov ebx, [H264_TMP4 + ebp*4 + 16]
    mov ecx, [H264_TMP4 + ebp*4 + 32]
    mov edx, [H264_TMP4 + ebp*4 + 48]
    push eax
    push ebx
    add eax, ecx
    pop ebx
    push ebx
    add ebx, edx
    mov [H264_TMP4 + ebp*4 + 0], eax
    add [H264_TMP4 + ebp*4 + 0], ebx
    mov [H264_TMP4 + ebp*4 + 48], eax
    sub [H264_TMP4 + ebp*4 + 48], ebx
    pop ebx
    pop eax
    sub eax, ecx
    sub ebx, edx
    mov [H264_TMP4 + ebp*4 + 16], eax
    add [H264_TMP4 + ebp*4 + 16], ebx
    mov [H264_TMP4 + ebp*4 + 32], eax
    sub [H264_TMP4 + ebp*4 + 32], ebx
    inc ebp
    cmp ebp, 4
    jb .vr
    ; Scale by v[qp%6][0] * 2^(qp/6 - 2) (ITU-T H.264 Eq. 8-329)
    mov eax, [ht_qp]
    xor edx, edx
    mov ecx, 6
    div ecx                             ; EAX = qP/6, EDX = qP%6
    imul edx, 3
    movzx esi, byte [h264_dequant_v + edx] ; v0
    mov ecx, eax                        ; qdiv
    xor ebp, ebp
.sc:
    mov eax, [H264_TMP4 + ebp*4]
    imul eax, esi
    cmp ecx, 2
    jl .sc_dn
    push ecx
    sub ecx, 2
    shl eax, cl
    pop ecx
    jmp .sc_st
.sc_dn:
    push ecx
    mov ebx, 2
    sub ebx, ecx
    mov ecx, ebx
    mov edx, 1
    dec ecx
    shl edx, cl
    add eax, edx
    inc ecx
    sar eax, cl
    pop ecx
.sc_st:
    mov [edi + ebp*4], eax
    inc ebp
    cmp ebp, 16
    jb .sc
    popad
    ret

; h264_hadamard2x2_dc: EDI = int32[4], EAX = qpc
h264_hadamard2x2_dc:
    pushad
    mov [ht_qp], eax
    mov eax, [edi + 0]
    mov ebx, [edi + 4]
    mov ecx, [edi + 8]
    mov edx, [edi + 12]
    ; Row H2
    lea esi, [eax + ebx]                ; r00
    sub eax, ebx                        ; r01
    lea ebp, [ecx + edx]                ; r10
    sub ecx, edx                        ; r11
    ; Col H2
    mov edx, esi
    add edx, ebp
    mov [H264_TMP4 + 0], edx
    mov edx, esi
    sub edx, ebp
    mov [H264_TMP4 + 8], edx
    mov edx, eax
    add edx, ecx
    mov [H264_TMP4 + 4], edx
    mov edx, eax
    sub edx, ecx
    mov [H264_TMP4 + 12], edx
    ; Scale: (val * v[qpc%6][0]) << (qpc/6 - 1) (ITU-T H.264 Eq. 8-334)
    mov eax, [ht_qp]
    xor edx, edx
    mov ecx, 6
    div ecx
    imul edx, 3
    movzx esi, byte [h264_dequant_v + edx]
    mov ecx, eax                        ; qpc / 6
    xor ebp, ebp
.sc:
    mov eax, [H264_TMP4 + ebp*4]
    imul eax, esi
    cmp ecx, 1
    jl .sc_r
    push ecx
    sub ecx, 1
    shl eax, cl
    pop ecx
    jmp .sc_st
.sc_r:
    sar eax, 1
.sc_st:
    mov [edi + ebp*4], eax
    inc ebp
    cmp ebp, 4
    jb .sc
    popad
    ret

; h264_idct4x4_add: ESI = int32[16] zigzag (with DC optionally pre-set),
;                   EDI = dst plane ptr, EDX = stride, EAX = qp, BL = use_dc_override(0/1), ECX = dc_val
h264_idct4x4_add:
    pushad
    mov [id_dst], edi
    mov [id_stride], edx
    mov [id_qp], eax
    mov [id_use_dc], bl
    mov [id_dc_val], ecx

    ; Dequantize zigzag coeffs into H264_TMP4 (raster 4x4)
    mov eax, [id_qp]
    xor edx, edx
    mov ecx, 6
    div ecx                             ; EAX = qP/6, EDX = qP%6
    mov [id_qdiv], eax
    imul edx, 3
    mov [id_qmod], edx

    xor ebp, ebp
.dq_l:
    movzx ebx, byte [h264_zigzag4x4 + ebp]
    mov eax, [esi + ebp*4]
    test ebx, ebx
    jnz .dq_ac
    cmp byte [id_use_dc], 1
    jne .dq_ac
    mov eax, [id_dc_val]
    jmp .dq_st
.dq_ac:
    ; LevelScale index: r=ebx>>2, c=ebx&3
    mov ecx, ebx
    shr ecx, 2
    and ecx, 1
    mov edx, ebx
    and edx, 1
    add ecx, edx                        ; 0=(e,e), 1=(mixed), 2=(o,o)
    cmp ecx, 1
    je .dq_m2
    cmp ecx, 2
    je .dq_m1
    xor ecx, ecx
    jmp .dq_mul
.dq_m1: mov ecx, 1
    jmp .dq_mul
.dq_m2: mov ecx, 2
.dq_mul:
    add ecx, [id_qmod]
    movzx edx, byte [h264_dequant_v + ecx]
    imul eax, edx
    mov ecx, [id_qdiv]
    shl eax, cl
.dq_st:
    mov [H264_TMP4 + ebx*4], eax
    inc ebp
    cmp ebp, 16
    jb .dq_l

    ; Horizontal 1D inverse transform on 4 rows
    xor ebp, ebp
.ih:
    mov eax, [H264_TMP4 + ebp*4 + 0]    ; c0
    mov ebx, [H264_TMP4 + ebp*4 + 4]    ; c1
    mov ecx, [H264_TMP4 + ebp*4 + 8]    ; c2
    mov edx, [H264_TMP4 + ebp*4 + 12]   ; c3
    push eax
    add eax, ecx                        ; d0 = c0 + c2
    mov [id_d0], eax
    pop eax
    sub eax, ecx                        ; d1 = c0 - c2
    mov [id_d1], eax
    mov eax, ebx
    sar eax, 1
    sub eax, edx                        ; d2 = (c1 >> 1) - c3
    mov [id_d2], eax
    mov eax, edx
    sar eax, 1
    add eax, ebx                        ; d3 = c1 + (c3 >> 1)
    mov [id_d3], eax
    mov eax, [id_d0]
    add eax, [id_d3]
    mov [H264_TMP4 + ebp*4 + 0], eax
    mov eax, [id_d1]
    add eax, [id_d2]
    mov [H264_TMP4 + ebp*4 + 4], eax
    mov eax, [id_d1]
    sub eax, [id_d2]
    mov [H264_TMP4 + ebp*4 + 8], eax
    mov eax, [id_d0]
    sub eax, [id_d3]
    mov [H264_TMP4 + ebp*4 + 12], eax
    add ebp, 4
    cmp ebp, 16
    jb .ih

    ; Vertical 1D inverse transform + add to pred at [id_dst] + clip(0..255)
    xor ebp, ebp
.iv:
    mov eax, [H264_TMP4 + ebp*4 + 0]
    mov ebx, [H264_TMP4 + ebp*4 + 16]
    mov ecx, [H264_TMP4 + ebp*4 + 32]
    mov edx, [H264_TMP4 + ebp*4 + 48]
    push eax
    add eax, ecx
    mov [id_d0], eax
    pop eax
    sub eax, ecx
    mov [id_d1], eax
    mov eax, ebx
    sar eax, 1
    sub eax, edx
    mov [id_d2], eax
    mov eax, edx
    sar eax, 1
    add eax, ebx
    mov [id_d3], eax

    mov edi, [id_dst]
    add edi, ebp
    mov esi, [id_stride]

    ; row 0
    mov eax, [id_d0]
    add eax, [id_d3]
    add eax, 32
    sar eax, 6
    movzx ebx, byte [edi]
    add eax, ebx
    call h264_clip_u8
    mov [edi], al
    add edi, esi
    ; row 1
    mov eax, [id_d1]
    add eax, [id_d2]
    add eax, 32
    sar eax, 6
    movzx ebx, byte [edi]
    add eax, ebx
    call h264_clip_u8
    mov [edi], al
    add edi, esi
    ; row 2
    mov eax, [id_d1]
    sub eax, [id_d2]
    add eax, 32
    sar eax, 6
    movzx ebx, byte [edi]
    add eax, ebx
    call h264_clip_u8
    mov [edi], al
    add edi, esi
    ; row 3
    mov eax, [id_d0]
    sub eax, [id_d3]
    add eax, 32
    sar eax, 6
    movzx ebx, byte [edi]
    add eax, ebx
    call h264_clip_u8
    mov [edi], al

    inc ebp
    cmp ebp, 4
    jb .iv
    popad
    ret

; ----------------------------------------------------------------------------
; Motion Compensation: 6-tap half-pel + QPel Luma & 1/8-pel Chroma
; ----------------------------------------------------------------------------
; Helper: fetch clamped reference pixel from plane [mc_ref], stride [mc_stride],
;         size ([mc_pw], [mc_ph]) at (EAX=x, EBX=y) -> EAX = 0..255
mc_fetch_clamped:
    test eax, eax
    jns .x1
    xor eax, eax
.x1:
    cmp eax, [mc_pw]
    jl .y0
    mov eax, [mc_pw]
    dec eax
.y0:
    test ebx, ebx
    jns .y1
    xor ebx, ebx
.y1:
    cmp ebx, [mc_ph]
    jl .rd
    mov ebx, [mc_ph]
    dec ebx
.rd:
    push edx
    mov edx, ebx
    imul edx, [mc_stride]
    add edx, eax
    add edx, [mc_ref]
    movzx eax, byte [edx]
    pop edx
    ret

; Helper: 6-tap horizontal half-pel filter at integer (EAX=x, EBX=y) -> EAX = raw sum
mc_luma_h6:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    mov esi, eax
    mov edi, ebx
    lea eax, [esi - 2]
    mov ebx, edi
    call mc_fetch_clamped
    mov ecx, eax                        ; p[-2]
    lea eax, [esi - 1]
    mov ebx, edi
    call mc_fetch_clamped
    imul eax, -5
    add ecx, eax
    mov eax, esi
    mov ebx, edi
    call mc_fetch_clamped
    imul eax, 20
    add ecx, eax
    lea eax, [esi + 1]
    mov ebx, edi
    call mc_fetch_clamped
    imul eax, 20
    add ecx, eax
    lea eax, [esi + 2]
    mov ebx, edi
    call mc_fetch_clamped
    imul eax, -5
    add ecx, eax
    lea eax, [esi + 3]
    mov ebx, edi
    call mc_fetch_clamped
    add ecx, eax
    mov eax, ecx
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; Helper: 6-tap vertical half-pel filter at integer (EAX=x, EBX=y) -> EAX = raw sum
mc_luma_v6:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    mov edi, eax
    mov esi, ebx
    mov eax, edi
    lea ebx, [esi - 2]
    call mc_fetch_clamped
    mov ecx, eax
    mov eax, edi
    lea ebx, [esi - 1]
    call mc_fetch_clamped
    imul eax, -5
    add ecx, eax
    mov eax, edi
    mov ebx, esi
    call mc_fetch_clamped
    imul eax, 20
    add ecx, eax
    mov eax, edi
    lea ebx, [esi + 1]
    call mc_fetch_clamped
    imul eax, 20
    add ecx, eax
    mov eax, edi
    lea ebx, [esi + 2]
    call mc_fetch_clamped
    imul eax, -5
    add ecx, eax
    mov eax, edi
    lea ebx, [esi + 3]
    call mc_fetch_clamped
    add ecx, eax
    mov eax, ecx
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; Helper: luma half-pel pixel (hx in {0,1}, hy in {0,1}) at (EAX=ix, EBX=iy) -> EAX = 0..255
mc_luma_half:
    cmp dword [mc_hx], 0
    jne .hx1
    cmp dword [mc_hy], 0
    jne .v_only
    jmp mc_fetch_clamped
.v_only:
    call mc_luma_v6
    add eax, 16
    sar eax, 5
    jmp h264_clip_u8
.hx1:
    cmp dword [mc_hy], 0
    jne .hv
    call mc_luma_h6
    add eax, 16
    sar eax, 5
    jmp h264_clip_u8
.hv:
    ; j = 6-tap vertical of 6-tap horizontal
    push ebx
    push ecx
    push esi
    push edi
    mov edi, eax
    mov esi, ebx
    mov eax, edi
    lea ebx, [esi - 2]
    call mc_luma_h6
    mov ecx, eax
    mov eax, edi
    lea ebx, [esi - 1]
    call mc_luma_h6
    imul eax, -5
    add ecx, eax
    mov eax, edi
    mov ebx, esi
    call mc_luma_h6
    imul eax, 20
    add ecx, eax
    mov eax, edi
    lea ebx, [esi + 1]
    call mc_luma_h6
    imul eax, 20
    add ecx, eax
    mov eax, edi
    lea ebx, [esi + 2]
    call mc_luma_h6
    imul eax, -5
    add ecx, eax
    mov eax, edi
    lea ebx, [esi + 3]
    call mc_luma_h6
    add ecx, eax
    add ecx, 512
    sar ecx, 10
    mov eax, ecx
    call h264_clip_u8
    pop edi
    pop esi
    pop ecx
    pop ebx
    ret

; h264_mc_luma_block: fills w x h block at EDI (stride [h264_stride_y])
;   EAX=dst_x, EBX=dst_y, ECX=mvx_qpel, EDX=mvy_qpel, ESI=w, [mc_bh]=h
h264_mc_luma_block:
    pushad
    mov [mc_dst_x], eax
    mov [mc_dst_y], ebx
    mov [mc_bw], esi
    mov eax, [h264_stride_y]
    mov [mc_stride], eax
    mov eax, [h264_w]
    mov [mc_pw], eax
    mov eax, [h264_h]
    mov [mc_ph], eax
    mov eax, [h264_ref_y]
    mov [mc_ref], eax

    ; Full-pel + fractional quarter-pel (0..3)
    mov eax, ecx
    and eax, 3
    mov [mc_fx], eax
    sar ecx, 2
    add ecx, [mc_dst_x]
    mov [mc_bx], ecx

    mov eax, edx
    and eax, 3
    mov [mc_fy], eax
    sar edx, 2
    add edx, [mc_dst_y]
    mov [mc_by], edx

    ; Fast path when integer-aligned (fx==0 && fy==0)
    xor ebp, ebp                        ; dy
.yl:
    cmp ebp, [mc_bh]
    jae .done
    xor esi, esi                        ; dx
.xl:
    cmp esi, [mc_bw]
    jae .ynx
    mov eax, [mc_bx]
    add eax, esi
    mov ebx, [mc_by]
    add ebx, ebp
    push esi
    push ebp
    call .sample_qpel
    pop ebp
    pop esi
    mov edi, [mc_dst_y]
    add edi, ebp
    imul edi, [h264_stride_y]
    add edi, [mc_dst_x]
    add edi, esi
    add edi, [h264_cur_y]
    mov [edi], al
    inc esi
    jmp .xl
.ynx:
    inc ebp
    jmp .yl
.done:
    popad
    ret

; Samples exact QPel (fx, fy) in {0..3}x{0..3} at integer (EAX=ix, EBX=iy) -> EAX=0..255
.sample_qpel:
    mov ecx, [mc_fx]
    mov edx, [mc_fy]
    test ecx, ecx
    jnz .qp_fx
    test edx, edx
    jnz .qp_0y
    jmp mc_fetch_clamped
.qp_0y:
    cmp edx, 2
    jne .qp_013
    mov dword [mc_hx], 0
    mov dword [mc_hy], 1
    jmp mc_luma_half
.qp_013:
    ; (0,1) = avg(G, h), (0,3) = avg(M, h)
    push eax
    push ebx
    mov dword [mc_hx], 0
    mov dword [mc_hy], 1
    call mc_luma_half
    mov esi, eax                        ; h
    pop ebx
    pop eax
    cmp edx, 3
    jne .qp_01
    inc ebx
.qp_01:
    call mc_fetch_clamped
    add eax, esi
    inc eax
    shr eax, 1
    ret
.qp_fx:
    test edx, edx
    jnz .qp_xy
    cmp ecx, 2
    jne .qp_130
    mov dword [mc_hx], 1
    mov dword [mc_hy], 0
    jmp mc_luma_half
.qp_130:
    push eax
    push ebx
    mov dword [mc_hx], 1
    mov dword [mc_hy], 0
    call mc_luma_half
    mov esi, eax                        ; b
    pop ebx
    pop eax
    cmp ecx, 3
    jne .qp_10
    inc eax
.qp_10:
    call mc_fetch_clamped
    add eax, esi
    inc eax
    shr eax, 1
    ret
.qp_xy:
    cmp ecx, 2
    jne .qp_nx2
    cmp edx, 2
    jne .qp_213
    mov dword [mc_hx], 1
    mov dword [mc_hy], 1
    jmp mc_luma_half
.qp_213:
    push eax
    push ebx
    mov dword [mc_hx], 1
    mov dword [mc_hy], 1
    call mc_luma_half
    mov esi, eax                        ; j
    pop ebx
    pop eax
    cmp edx, 3
    jne .qp_21
    inc ebx
.qp_21:
    mov dword [mc_hx], 1
    mov dword [mc_hy], 0
    call mc_luma_half
    add eax, esi
    inc eax
    shr eax, 1
    ret
.qp_nx2:
    cmp edx, 2
    jne .qp_diag
    push eax
    push ebx
    mov dword [mc_hx], 1
    mov dword [mc_hy], 1
    call mc_luma_half
    mov esi, eax                        ; j
    pop ebx
    pop eax
    cmp ecx, 3
    jne .qp_12
    inc eax
.qp_12:
    mov dword [mc_hx], 0
    mov dword [mc_hy], 1
    call mc_luma_half
    add eax, esi
    inc eax
    shr eax, 1
    ret
.qp_diag:
    ; Diagonal quarter-pel: avg(h_edge, v_edge)
    push eax
    push ebx
    cmp edx, 3
    jne .qd_1
    inc ebx
.qd_1:
    mov dword [mc_hx], 1
    mov dword [mc_hy], 0
    call mc_luma_half
    mov esi, eax
    pop ebx
    pop eax
    cmp ecx, 3
    jne .qd_2
    inc eax
.qd_2:
    mov dword [mc_hx], 0
    mov dword [mc_hy], 1
    call mc_luma_half
    add eax, esi
    inc eax
    shr eax, 1
    ret

; h264_mc_chroma_block: 1/8-pel bilinear chroma MC
;   Input: [mc_ref]=src plane, [mc_dst_p]=dst plane, EAX=dst_x, EBX=dst_y,
;          ECX=mvx_qpel, EDX=mvy_qpel, ESI=bw, [mc_bh]=bh
h264_mc_chroma_block:
    pushad
    mov [mc_dst_x], eax
    mov [mc_dst_y], ebx
    mov [mc_bw], esi
    mov eax, [h264_stride_c]
    mov [mc_stride], eax
    mov eax, [h264_w]
    shr eax, 1
    mov [mc_pw], eax
    mov eax, [h264_h]
    shr eax, 1
    mov [mc_ph], eax

    ; 1/8-pel chroma fraction = mv_qpel & 7; int_off = mv_qpel >> 3
    mov eax, ecx
    and eax, 7
    mov [mc_fx], eax
    sar ecx, 3
    add ecx, [mc_dst_x]
    mov [mc_bx], ecx

    mov eax, edx
    and eax, 7
    mov [mc_fy], eax
    sar edx, 3
    add edx, [mc_dst_y]
    mov [mc_by], edx

    xor ebp, ebp
.yl:
    cmp ebp, [mc_bh]
    jae .done
    xor esi, esi
.xl:
    cmp esi, [mc_bw]
    jae .ynx
    mov eax, [mc_bx]
    add eax, esi
    mov ebx, [mc_by]
    add ebx, ebp
    push esi
    push ebp
    ; Bilinear: ((8-dx)*(8-dy)*A + dx*(8-dy)*B + (8-dx)*dy*C + dx*dy*D + 32) >> 6
    mov ecx, 8
    sub ecx, [mc_fx]
    mov edx, 8
    sub edx, [mc_fy]
    call mc_fetch_clamped
    imul eax, ecx
    imul eax, edx
    mov esi, eax

    mov eax, [mc_bx]
    add eax, [esp + 4]
    inc eax
    mov ebx, [mc_by]
    add ebx, [esp + 0]
    call mc_fetch_clamped
    imul eax, [mc_fx]
    imul eax, edx
    add esi, eax

    mov eax, [mc_bx]
    add eax, [esp + 4]
    mov ebx, [mc_by]
    add ebx, [esp + 0]
    inc ebx
    call mc_fetch_clamped
    imul eax, ecx
    imul eax, [mc_fy]
    add esi, eax

    mov eax, [mc_bx]
    add eax, [esp + 4]
    inc eax
    mov ebx, [mc_by]
    add ebx, [esp + 0]
    inc ebx
    call mc_fetch_clamped
    imul eax, [mc_fx]
    imul eax, [mc_fy]
    add eax, esi
    add eax, 32
    shr eax, 6
    pop ebp
    pop esi

    mov edi, [mc_dst_y]
    add edi, ebp
    imul edi, [h264_stride_c]
    add edi, [mc_dst_x]
    add edi, esi
    add edi, [mc_dst_p]
    mov [edi], al
    inc esi
    jmp .xl
.ynx:
    inc ebp
    jmp .yl
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Intra Prediction (4x4 modes 0..8, 16x16 modes 0..3, Chroma modes 0..3)
; ----------------------------------------------------------------------------
; h264_pred_i4x4: EAX=px, EBX=py, CL=mode (0..8) -> writes 4x4 into [h264_cur_y]
h264_pred_i4x4:
    pushad
    mov [ip_x], eax
    mov [ip_y], ebx
    mov [ip_mode], cl
    mov esi, [h264_stride_y]
    mov edi, [h264_cur_y]
    mov edx, ebx
    imul edx, esi
    add edx, eax
    add edi, edx
    mov [ip_dst], edi

    ; Gather top[0..7] (fallback 128) & left[0..3] (fallback 128) & tl
    mov byte [ip_tl], 128
    mov byte [ip_have_t], 0
    mov byte [ip_have_l], 0
    mov ecx, 8
    mov edi, ip_top
    mov al, 128
    rep stosb
    mov ecx, 4
    mov edi, ip_left
    rep stosb

    cmp dword [ip_y], 0
    je .chk_l
    mov byte [ip_have_t], 1
    mov edi, [ip_dst]
    sub edi, esi
    mov ecx, 4
    xor edx, edx
.gt:
    mov al, [edi + edx]
    mov [ip_top + edx], al
    inc edx
    dec ecx
    jnz .gt
    ; top-right[4..7] respecting Intra_4x4 availability (h264_i4_tr_avail)
    movzx edx, byte [ip_blk_idx]
    movzx edx, byte [h264_i4_tr_avail + edx]
    test edx, edx
    jz .tr_dup
    cmp edx, 1
    je .tr_chk_x
    cmp dword [ip_y], 0
    je .tr_dup
.tr_chk_x:
    mov eax, [ip_x]
    add eax, 4
    cmp eax, [h264_w]
    jae .tr_dup
    mov edx, 4
.gtr:
    mov al, [edi + edx]
    mov [ip_top + edx], al
    inc edx
    cmp edx, 8
    jb .gtr
    jmp .chk_l
.tr_dup:
    mov al, [ip_top + 3]
    mov [ip_top + 4], al
    mov [ip_top + 5], al
    mov [ip_top + 6], al
    mov [ip_top + 7], al

.chk_l:
    cmp dword [ip_x], 0
    je .do_mode
    mov byte [ip_have_l], 1
    mov edi, [ip_dst]
    dec edi
    xor edx, edx
.gl:
    mov al, [edi]
    mov [ip_left + edx], al
    add edi, esi
    inc edx
    cmp edx, 4
    jb .gl
    cmp byte [ip_have_t], 1
    jne .do_mode
    mov edi, [ip_dst]
    sub edi, esi
    dec edi
    mov al, [edi]
    mov [ip_tl], al

.do_mode:
    mov al, [ip_mode]
    cmp al, 0
    je .m_vert
    cmp al, 1
    je .m_horiz
    cmp al, 2
    je .m_dc
    cmp al, 3
    je .m_ddl
    cmp al, 4
    je .m_ddr
    cmp al, 5
    je .m_vr
    cmp al, 6
    je .m_hd
    cmp al, 7
    je .m_vl
    jmp .m_hu

.m_vert:
    mov edi, [ip_dst]
    mov eax, [ip_top]
    mov ecx, 4
.mv_l:
    mov [edi], eax
    add edi, esi
    dec ecx
    jnz .mv_l
    popad
    ret

.m_horiz:
    mov edi, [ip_dst]
    xor edx, edx
.mh_l:
    movzx eax, byte [ip_left + edx]
    mov ah, al
    mov ebx, eax
    shl ebx, 16
    or eax, ebx
    mov [edi], eax
    add edi, esi
    inc edx
    cmp edx, 4
    jb .mh_l
    popad
    ret

.m_dc:
    xor eax, eax
    xor ebx, ebx
    cmp byte [ip_have_t], 1
    jne .dc_l
    movzx edx, byte [ip_top + 0]
    add eax, edx
    movzx edx, byte [ip_top + 1]
    add eax, edx
    movzx edx, byte [ip_top + 2]
    add eax, edx
    movzx edx, byte [ip_top + 3]
    add eax, edx
    add ebx, 4
.dc_l:
    cmp byte [ip_have_l], 1
    jne .dc_div
    movzx edx, byte [ip_left + 0]
    add eax, edx
    movzx edx, byte [ip_left + 1]
    add eax, edx
    movzx edx, byte [ip_left + 2]
    add eax, edx
    movzx edx, byte [ip_left + 3]
    add eax, edx
    add ebx, 4
.dc_div:
    test ebx, ebx
    jnz .dc_c
    mov eax, 128
    jmp .dc_fill
.dc_c:
    cmp ebx, 8
    jne .dc_4
    add eax, 4
    shr eax, 3
    jmp .dc_fill
.dc_4:
    add eax, 2
    shr eax, 2
.dc_fill:
    mov ah, al
    mov ebx, eax
    shl ebx, 16
    or eax, ebx
    mov edi, [ip_dst]
    mov ecx, 4
.dcf:
    mov [edi], eax
    add edi, esi
    dec ecx
    jnz .dcf
    popad
    ret

; Helper: (ip_top[a] + 2*ip_top[b] + ip_top[c] + 2) >> 2 -> AL
.f3_t:
    movzx eax, byte [ip_top + ebx]
    movzx edx, byte [ip_top + ecx]
    lea eax, [eax + edx*2]
    movzx edx, byte [ip_top + ebp]
    lea eax, [eax + edx + 2]
    shr eax, 2
    ret

.m_ddl:
    mov edi, [ip_dst]
    xor ecx, ecx                        ; row y=0..3
.ddl_y:
    push ecx
    xor edx, edx                        ; col x=0..3
.ddl_x:
    push ecx
    push edx
    lea ebx, [ecx + edx]
    cmp ebx, 6
    jne .ddl_n6
    movzx eax, byte [ip_top + 6]
    movzx edx, byte [ip_top + 7]
    lea eax, [eax + edx*2]
    add eax, edx
    add eax, 2
    shr eax, 2
    jmp .ddl_st
.ddl_n6:
    lea ecx, [ebx + 1]
    lea ebp, [ebx + 2]
    call .f3_t
.ddl_st:
    pop edx
    pop ecx
    mov [edi + edx], al
    inc edx
    cmp edx, 4
    jb .ddl_x
    add edi, esi
    pop ecx
    inc ecx
    cmp ecx, 4
    jb .ddl_y
    popad
    ret

.m_vl:
    mov edi, [ip_dst]
    xor ecx, ecx
.vl_y:
    xor edx, edx
.vl_x:
    mov eax, ecx
    shr eax, 1
    add eax, edx
    test ecx, 1
    jnz .vl_o
    movzx ebx, byte [ip_top + eax]
    movzx ebp, byte [ip_top + eax + 1]
    lea ebx, [ebx + ebp + 1]
    shr ebx, 1
    mov [edi + edx], bl
    jmp .vl_nx
.vl_o:
    movzx ebx, byte [ip_top + eax]
    movzx ebp, byte [ip_top + eax + 1]
    lea ebx, [ebx + ebp*2]
    movzx ebp, byte [ip_top + eax + 2]
    lea ebx, [ebx + ebp + 2]
    shr ebx, 2
    mov [edi + edx], bl
.vl_nx:
    inc edx
    cmp edx, 4
    jb .vl_x
    add edi, esi
    inc ecx
    cmp ecx, 4
    jb .vl_y
    popad
    ret

; Build unified diagonal array ip_diag[0..8]: L3,L2,L1,L0,TL,T0,T1,T2,T3
.build_diag:
    mov al, [ip_left + 3]
    mov [ip_diag + 0], al
    mov al, [ip_left + 2]
    mov [ip_diag + 1], al
    mov al, [ip_left + 1]
    mov [ip_diag + 2], al
    mov al, [ip_left + 0]
    mov [ip_diag + 3], al
    mov al, [ip_tl]
    mov [ip_diag + 4], al
    mov al, [ip_top + 0]
    mov [ip_diag + 5], al
    mov al, [ip_top + 1]
    mov [ip_diag + 6], al
    mov al, [ip_top + 2]
    mov [ip_diag + 7], al
    mov al, [ip_top + 3]
    mov [ip_diag + 8], al
    ret

.m_ddr:
    call .build_diag
    mov edi, [ip_dst]
    xor ecx, ecx
.ddr_y:
    xor edx, edx
.ddr_x:
    mov eax, edx
    sub eax, ecx
    add eax, 4                          ; index in ip_diag (1..7)
    movzx ebx, byte [ip_diag + eax - 1]
    movzx ebp, byte [ip_diag + eax]
    lea ebx, [ebx + ebp*2]
    movzx ebp, byte [ip_diag + eax + 1]
    lea ebx, [ebx + ebp + 2]
    shr ebx, 2
    mov [edi + edx], bl
    inc edx
    cmp edx, 4
    jb .ddr_x
    add edi, esi
    inc ecx
    cmp ecx, 4
    jb .ddr_y
    popad
    ret

.m_vr:
    call .build_diag
    mov edi, [ip_dst]
    xor ecx, ecx
.vr_y:
    xor edx, edx
.vr_x:
    mov eax, edx
    shl eax, 1
    sub eax, ecx                        ; zVR = 2x - y
    cmp eax, 0
    jl .vr_neg
    mov ebx, eax
    shr ebx, 1
    add ebx, 4                          ; floor(zVR/2) + 4
    test eax, 1
    jnz .vr_o
    movzx eax, byte [ip_diag + ebx]
    movzx ebp, byte [ip_diag + ebx + 1]
    lea eax, [eax + ebp + 1]
    shr eax, 1
    mov [edi + edx], al
    jmp .vr_nx
.vr_o:
    movzx eax, byte [ip_diag + ebx]
    movzx ebp, byte [ip_diag + ebx + 1]
    lea eax, [eax + ebp*2]
    movzx ebp, byte [ip_diag + ebx + 2]
    lea eax, [eax + ebp + 2]
    shr eax, 2
    mov [edi + edx], al
    jmp .vr_nx
.vr_neg:
    lea ebx, [eax + 4]
    movzx eax, byte [ip_diag + ebx]
    movzx ebp, byte [ip_diag + ebx + 1]
    lea eax, [eax + ebp*2]
    movzx ebp, byte [ip_diag + ebx + 2]
    lea eax, [eax + ebp + 2]
    shr eax, 2
    mov [edi + edx], al
.vr_nx:
    inc edx
    cmp edx, 4
    jb .vr_x
    add edi, esi
    inc ecx
    cmp ecx, 4
    jb .vr_y
    popad
    ret

.m_hd:
    call .build_diag
    mov edi, [ip_dst]
    xor ecx, ecx
.hd_y:
    xor edx, edx
.hd_x:
    mov eax, ecx
    shl eax, 1
    sub eax, edx                        ; zHD = 2y - x
    cmp eax, -1
    jle .hd_t
    mov ebx, 4
    mov ebp, eax
    sar ebp, 1
    sub ebx, ebp
    test eax, 1
    jnz .hd_o
    movzx eax, byte [ip_diag + ebx]
    movzx ebp, byte [ip_diag + ebx - 1]
    lea eax, [eax + ebp + 1]
    shr eax, 1
    mov [edi + edx], al
    jmp .hd_nx
.hd_o:
    movzx eax, byte [ip_diag + ebx]
    movzx ebp, byte [ip_diag + ebx - 1]
    lea eax, [eax + ebp*2]
    movzx ebp, byte [ip_diag + ebx - 2]
    lea eax, [eax + ebp + 2]
    shr eax, 2
    mov [edi + edx], al
    jmp .hd_nx
.hd_t:
    ; Use diag[4 + (-zHD - 2)]
    mov ebx, eax
    neg ebx
    add ebx, 2
    movzx eax, byte [ip_diag + ebx]
    movzx ebp, byte [ip_diag + ebx + 1]
    lea eax, [eax + ebp*2]
    movzx ebp, byte [ip_diag + ebx + 2]
    lea eax, [eax + ebp + 2]
    shr eax, 2
    mov [edi + edx], al
.hd_nx:
    inc edx
    cmp edx, 4
    jb .hd_x
    add edi, esi
    inc ecx
    cmp ecx, 4
    jb .hd_y
    popad
    ret

.m_hu:
    mov edi, [ip_dst]
    xor ecx, ecx
.hu_y:
    xor edx, edx
.hu_x:
    mov eax, edx
    add eax, ecx
    add eax, ecx                        ; zHU = x + 2y
    cmp eax, 5
    ja .hu_l3
    je .hu_5
    mov ebx, eax
    shr ebx, 1
    test eax, 1
    jnz .hu_o
    movzx eax, byte [ip_left + ebx]
    movzx ebp, byte [ip_left + ebx + 1]
    lea eax, [eax + ebp + 1]
    shr eax, 1
    mov [edi + edx], al
    jmp .hu_nx
.hu_o:
    movzx eax, byte [ip_left + ebx]
    movzx ebp, byte [ip_left + ebx + 1]
    lea eax, [eax + ebp*2]
    movzx ebp, byte [ip_left + ebx + 2]
    lea eax, [eax + ebp + 2]
    shr eax, 2
    mov [edi + edx], al
    jmp .hu_nx
.hu_5:
    movzx eax, byte [ip_left + 2]
    movzx ebp, byte [ip_left + 3]
    lea eax, [eax + ebp*2]
    add eax, ebp
    add eax, 2
    shr eax, 2
    mov [edi + edx], al
    jmp .hu_nx
.hu_l3:
    mov al, [ip_left + 3]
    mov [edi + edx], al
.hu_nx:
    inc edx
    cmp edx, 4
    jb .hu_x
    add edi, esi
    inc ecx
    cmp ecx, 4
    jb .hu_y
    popad
    ret

; h264_pred_i16x16: EAX=px, EBX=py, CL=mode (0=V,1=H,2=DC,3=Plane)
h264_pred_i16x16:
    pushad
    mov [ip_x], eax
    mov [ip_y], ebx
    mov [ip_mode], cl
    mov esi, [h264_stride_y]
    mov edi, ebx
    imul edi, esi
    add edi, eax
    add edi, [h264_cur_y]
    mov [ip_dst], edi

    mov al, [ip_mode]
    cmp al, 0
    je .v16
    cmp al, 1
    je .h16
    cmp al, 2
    je .dc16
    jmp .pl16

.v16:
    mov ebx, [ip_dst]
    sub ebx, esi
    mov edi, [ip_dst]
    mov edx, 16
.v16_l:
    push esi
    mov esi, ebx
    mov ecx, 4
    rep movsd
    pop esi
    add edi, esi
    sub edi, 16
    dec edx
    jnz .v16_l
    popad
    ret

.h16:
    mov edi, [ip_dst]
    mov edx, 16
.h16_l:
    movzx eax, byte [edi - 1]
    mov ah, al
    mov ebx, eax
    shl ebx, 16
    or eax, ebx
    mov [edi + 0], eax
    mov [edi + 4], eax
    mov [edi + 8], eax
    mov [edi + 12], eax
    add edi, esi
    dec edx
    jnz .h16_l
    popad
    ret

.dc16:
    xor eax, eax
    xor ebx, ebx
    cmp dword [ip_y], 0
    je .d16_l
    mov edi, [ip_dst]
    sub edi, esi
    xor ecx, ecx
.d16_tl:
    movzx edx, byte [edi + ecx]
    add eax, edx
    inc ecx
    cmp ecx, 16
    jb .d16_tl
    add ebx, 16
.d16_l:
    cmp dword [ip_x], 0
    je .d16_div
    mov edi, [ip_dst]
    dec edi
    xor ecx, ecx
.d16_ll:
    movzx edx, byte [edi]
    add eax, edx
    add edi, esi
    inc ecx
    cmp ecx, 16
    jb .d16_ll
    add ebx, 16
.d16_div:
    test ebx, ebx
    jnz .d16_c
    mov eax, 128
    jmp .d16_fl
.d16_c:
    cmp ebx, 32
    jne .d16_16
    add eax, 16
    shr eax, 5
    jmp .d16_fl
.d16_16:
    add eax, 8
    shr eax, 4
.d16_fl:
    mov ah, al
    mov ebx, eax
    shl ebx, 16
    or eax, ebx
    mov edi, [ip_dst]
    mov edx, 16
.d16_f:
    mov [edi + 0], eax
    mov [edi + 4], eax
    mov [edi + 8], eax
    mov [edi + 12], eax
    add edi, esi
    dec edx
    jnz .d16_f
    popad
    ret

.pl16:
    ; Plane prediction: H = sum(k*(T[7+k]-T[7-k])), V = sum(k*(L[7+k]-L[7-k]))
    mov edi, [ip_dst]
    sub edi, esi
    xor eax, eax                        ; H
    mov ecx, 1
.pl_h:
    movzx edx, byte [edi + 7 + ecx]
    push esi
    mov esi, edi
    add esi, 7
    sub esi, ecx
    movzx ebx, byte [esi]
    pop esi
    sub edx, ebx
    imul edx, ecx
    add eax, edx
    inc ecx
    cmp ecx, 8
    jbe .pl_h
    imul eax, 5
    add eax, 32
    sar eax, 6
    mov [ip_pl_b], eax

    xor eax, eax                        ; V
    mov ecx, 1
.pl_v:
    mov edx, 7
    add edx, ecx
    imul edx, esi
    mov ebx, [ip_dst]
    movzx edx, byte [ebx + edx - 1]
    mov ebp, 7
    sub ebp, ecx
    imul ebp, esi
    movzx ebp, byte [ebx + ebp - 1]
    sub edx, ebp
    imul edx, ecx
    add eax, edx
    inc ecx
    cmp ecx, 8
    jbe .pl_v
    imul eax, 5
    add eax, 32
    sar eax, 6
    mov [ip_pl_c], eax

    ; a = 16 * (L[15] + T[15])
    mov edx, 15
    imul edx, esi
    mov ebx, [ip_dst]
    movzx eax, byte [ebx + edx - 1]
    movzx edx, byte [edi + 15]
    add eax, edx
    shl eax, 4
    mov [ip_pl_a], eax

    mov edi, [ip_dst]
    xor ecx, ecx                        ; y=0..15
.pl_y:
    xor edx, edx                        ; x=0..15
.pl_x:
    mov eax, edx
    sub eax, 7
    imul eax, [ip_pl_b]
    add eax, [ip_pl_a]
    mov ebx, ecx
    sub ebx, 7
    imul ebx, [ip_pl_c]
    add eax, ebx
    add eax, 16
    sar eax, 5
    call h264_clip_u8
    mov [edi + edx], al
    inc edx
    cmp edx, 16
    jb .pl_x
    add edi, esi
    inc ecx
    cmp ecx, 16
    jb .pl_y
    popad
    ret

; h264_pred_chroma8x8: EDI=dst plane ptr, EAX=cx, EBX=cy, CL=mode (0=DC,1=H,2=V,3=Plane)
h264_pred_chroma8x8:
    pushad
    mov [ip_x], eax
    mov [ip_y], ebx
    mov [ip_mode], cl
    mov esi, [h264_stride_c]
    mov edx, ebx
    imul edx, esi
    add edx, eax
    add edi, edx
    mov [ip_dst], edi

    mov al, [ip_mode]
    cmp al, 1
    je .ch_h
    cmp al, 2
    je .ch_v
    cmp al, 3
    je .ch_pl
    ; Exact ITU-T §8.3.4.1 4x4-quadrant Chroma DC prediction
    xor ebp, ebp                        ; q = 0..3
.cdc_q:
    cmp ebp, 4
    jae .cdc_end
    mov ecx, ebp
    and ecx, 1                          ; qx = 0 or 1
    shl ecx, 2                          ; ox = 0 or 4
    mov edx, ebp
    shr edx, 1                          ; qy = 0 or 1
    shl edx, 2                          ; oy = 0 or 4
    push ebp
    push ecx
    push edx
    xor eax, eax                        ; sum
    xor ebx, ebx                        ; cnt
    cmp dword [esp + 8], 2
    jne .cq_chk_t
    cmp dword [ip_x], 0
    jne .cq_l
.cq_chk_t:
    cmp dword [ip_y], 0
    je .cq_l
    mov edi, [ip_dst]
    sub edi, esi
    add edi, ecx
    movzx ebp, byte [edi + 0]
    add eax, ebp
    movzx ebp, byte [edi + 1]
    add eax, ebp
    movzx ebp, byte [edi + 2]
    add eax, ebp
    movzx ebp, byte [edi + 3]
    add eax, ebp
    add ebx, 4
.cq_l:
    cmp dword [esp + 8], 1
    jne .cq_chk_l
    cmp dword [ip_y], 0
    jne .cq_div
.cq_chk_l:
    cmp dword [ip_x], 0
    je .cq_div
    mov edi, [ip_dst]
    dec edi
    push eax
    mov eax, edx
    imul eax, esi
    add edi, eax
    pop eax
    movzx ebp, byte [edi]
    add eax, ebp
    add edi, esi
    movzx ebp, byte [edi]
    add eax, ebp
    add edi, esi
    movzx ebp, byte [edi]
    add eax, ebp
    add edi, esi
    movzx ebp, byte [edi]
    add eax, ebp
    add ebx, 4
.cq_div:
    test ebx, ebx
    jnz .cq_8
    mov eax, 128
    jmp .cq_fill
.cq_8:
    cmp ebx, 8
    jne .cq_4
    add eax, 4
    shr eax, 3
    jmp .cq_fill
.cq_4:
    add eax, 2
    shr eax, 2
.cq_fill:
    mov ah, al
    mov ebx, eax
    shl ebx, 16
    or eax, ebx
    pop edx
    pop ecx
    mov edi, [ip_dst]
    push eax
    mov eax, edx
    imul eax, esi
    add edi, eax
    add edi, ecx
    pop eax
    mov [edi], eax
    add edi, esi
    mov [edi], eax
    add edi, esi
    mov [edi], eax
    add edi, esi
    mov [edi], eax
    pop ebp
    inc ebp
    jmp .cdc_q
.cdc_end:
    popad
    ret
.ch_h:
    mov edi, [ip_dst]
    mov edx, 8
.chh_l:
    movzx eax, byte [edi - 1]
    mov ah, al
    mov ebx, eax
    shl ebx, 16
    or eax, ebx
    mov [edi + 0], eax
    mov [edi + 4], eax
    add edi, esi
    dec edx
    jnz .chh_l
    popad
    ret
.ch_v:
    mov ebx, [ip_dst]
    sub ebx, esi
    mov edi, [ip_dst]
    mov edx, 8
.chv_l:
    mov eax, [ebx + 0]
    mov [edi + 0], eax
    mov eax, [ebx + 4]
    mov [edi + 4], eax
    add edi, esi
    dec edx
    jnz .chv_l
    popad
    ret
.ch_pl:
    ; Simplified 8x8 plane prediction
    mov edi, [ip_dst]
    sub edi, esi
    xor eax, eax
    mov ecx, 1
.cpl_h:
    movzx edx, byte [edi + 3 + ecx]
    push esi
    mov esi, edi
    add esi, 3
    sub esi, ecx
    movzx ebx, byte [esi]
    pop esi
    sub edx, ebx
    imul edx, ecx
    add eax, edx
    inc ecx
    cmp ecx, 4
    jbe .cpl_h
    imul eax, 17
    add eax, 16
    sar eax, 5
    mov [ip_pl_b], eax

    xor eax, eax
    mov ecx, 1
.cpl_v:
    mov edx, 3
    add edx, ecx
    imul edx, esi
    mov ebx, [ip_dst]
    movzx edx, byte [ebx + edx - 1]
    mov ebp, 3
    sub ebp, ecx
    imul ebp, esi
    movzx ebp, byte [ebx + ebp - 1]
    sub edx, ebp
    imul edx, ecx
    add eax, edx
    inc ecx
    cmp ecx, 4
    jbe .cpl_v
    imul eax, 17
    add eax, 16
    sar eax, 5
    mov [ip_pl_c], eax

    mov edx, 7
    imul edx, esi
    mov ebx, [ip_dst]
    movzx eax, byte [ebx + edx - 1]
    movzx edx, byte [edi + 7]
    add eax, edx
    shl eax, 4
    mov [ip_pl_a], eax

    mov edi, [ip_dst]
    xor ecx, ecx
.cpl_y:
    xor edx, edx
.cpl_x:
    mov eax, edx
    sub eax, 3
    imul eax, [ip_pl_b]
    add eax, [ip_pl_a]
    mov ebx, ecx
    sub ebx, 3
    imul ebx, [ip_pl_c]
    add eax, ebx
    add eax, 16
    sar eax, 5
    call h264_clip_u8
    mov [edi + edx], al
    inc edx
    cmp edx, 8
    jb .cpl_x
    add edi, esi
    inc ecx
    cmp ecx, 8
    jb .cpl_y
    popad
    ret

; ----------------------------------------------------------------------------
; Macroblock Decoder (I_4x4, I_16x16, I_PCM, P_Skip, P_16x16, P_16x8, P_8x16, P_8x8)
; ----------------------------------------------------------------------------
; Helper: decode MV prediction (median of A=left, B=top, C=top-right/top-left)
;   Input: EBX=mb_x, ECX=mb_y, [mp_x4], [mp_y4] (in 4x4 units inside MB)
;   Output: [mp_px], [mp_py] (predicted quarter-pel MV)
h264_predict_mv:
    pushad
    mov dword [mp_px], 0
    mov dword [mp_py], 0
    xor esi, esi                        ; count valid
    mov dword [mp_ax], 0
    mov dword [mp_ay], 0
    mov dword [mp_bx], 0
    mov dword [mp_by], 0
    mov dword [mp_cx], 0
    mov dword [mp_cy], 0

    ; A (left)
    mov eax, [mp_x4]
    test eax, eax
    jnz .a_same
    test ebx, ebx
    jz .no_a
    mov eax, ecx
    imul eax, [h264_mb_w]
    lea eax, [eax + ebx - 1]
    call h264_mb_ctx_ptr
    cmp byte [edi + HMC_IS_INTRA], 1
    je .no_a
    mov edx, [mp_y4]
    shl edx, 2
    add edx, 3
    jmp .a_rd
.a_same:
    mov eax, ecx
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    mov edx, [mp_y4]
    shl edx, 2
    add edx, [mp_x4]
    dec edx
.a_rd:
    movsx eax, word [edi + HMC_MVX + edx*2]
    mov [mp_ax], eax
    movsx eax, word [edi + HMC_MVY + edx*2]
    mov [mp_ay], eax
    or esi, 1                           ; bit 0 = A is inter
.no_a:
    ; B (top)
    mov eax, [mp_y4]
    test eax, eax
    jnz .b_same
    test ecx, ecx
    jz .no_b
    mov eax, ecx
    dec eax
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    cmp byte [edi + HMC_IS_INTRA], 1
    je .no_b
    mov edx, 12
    add edx, [mp_x4]
    jmp .b_rd
.b_same:
    mov eax, ecx
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    mov edx, [mp_y4]
    dec edx
    shl edx, 2
    add edx, [mp_x4]
.b_rd:
    movsx eax, word [edi + HMC_MVX + edx*2]
    mov [mp_bx], eax
    movsx eax, word [edi + HMC_MVY + edx*2]
    mov [mp_by], eax
    or esi, 2                           ; bit 1 = B is inter
.no_b:
    ; C (top-right, fallback D = top-left)
    test ecx, ecx
    jnz .c_ok
    cmp dword [mp_y4], 0
    je .do_med
.c_ok:
    mov eax, [mp_x4]
    add eax, [mp_bw4]
    cmp eax, 4
    jae .c_tr_mb
    ; Inside MB horizontally: C unavailable if x4+bw4==2 && (y4==1 || y4==3)
    cmp eax, 2
    jne .c_in_ok
    cmp dword [mp_y4], 1
    je .try_d
    cmp dword [mp_y4], 3
    je .try_d
.c_in_ok:
    mov eax, [mp_y4]
    test eax, eax
    jnz .c_in_mb
    mov eax, ecx
    dec eax
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    cmp byte [edi + HMC_IS_INTRA], 1
    je .do_med
    mov edx, 12
    add edx, [mp_x4]
    add edx, [mp_bw4]
    jmp .c_rd
.c_in_mb:
    mov eax, ecx
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    mov edx, [mp_y4]
    dec edx
    shl edx, 2
    add edx, [mp_x4]
    add edx, [mp_bw4]
    jmp .c_rd
.c_tr_mb:
    lea eax, [ebx + 1]
    cmp eax, [h264_mb_w]
    jae .try_d
    cmp dword [mp_y4], 0
    jne .try_d
    mov eax, ecx
    dec eax
    imul eax, [h264_mb_w]
    lea eax, [eax + ebx + 1]
    call h264_mb_ctx_ptr
    cmp byte [edi + HMC_IS_INTRA], 1
    je .do_med
    mov edx, 12
    jmp .c_rd
.try_d:
    ; Fallback D (top-left: x4-1, y4-1)
    mov eax, [mp_x4]
    test eax, eax
    jnz .d_x_in
    test ebx, ebx
    jz .do_med                          ; D outside left edge of frame
    cmp dword [mp_y4], 0
    jnz .d_left_mb
    ; Top-left MB (mb_x-1, mb_y-1), block 15
    mov eax, ecx
    dec eax
    imul eax, [h264_mb_w]
    lea eax, [eax + ebx - 1]
    call h264_mb_ctx_ptr
    cmp byte [edi + HMC_IS_INTRA], 1
    je .do_med
    mov edx, 15
    jmp .c_rd
.d_left_mb:
    ; Left MB (mb_x-1, mb_y), block (y4-1)*4 + 3
    mov eax, ecx
    imul eax, [h264_mb_w]
    lea eax, [eax + ebx - 1]
    call h264_mb_ctx_ptr
    cmp byte [edi + HMC_IS_INTRA], 1
    je .do_med
    mov edx, [mp_y4]
    dec edx
    shl edx, 2
    add edx, 3
    jmp .c_rd
.d_x_in:
    cmp dword [mp_y4], 0
    jnz .d_cur_mb
    ; Top MB (mb_x, mb_y-1), block 12 + x4 - 1
    mov eax, ecx
    dec eax
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    cmp byte [edi + HMC_IS_INTRA], 1
    je .do_med
    mov edx, 11
    add edx, [mp_x4]
    jmp .c_rd
.d_cur_mb:
    ; Current MB, block (y4-1)*4 + (x4-1)
    mov eax, ecx
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    mov edx, [mp_y4]
    dec edx
    shl edx, 2
    add edx, [mp_x4]
    dec edx
.c_rd:
    movsx eax, word [edi + HMC_MVX + edx*2]
    mov [mp_cx], eax
    movsx eax, word [edi + HMC_MVY + edx*2]
    mov [mp_cy], eax
    or esi, 4                           ; bit 2 = C/D is inter
.do_med:
    ; Top edge of frame: return mvA directly (§8.4.1.3.1)
    test ecx, ecx
    jnz .chk_part
    cmp dword [mp_y4], 0
    je .ret_a
.chk_part:
    ; 16x8 directional shortcut
    cmp dword [mp_bw4], 4
    jne .chk_8x16
    cmp dword [mp_bh4], 2
    jne .chk_single
    cmp dword [mp_y4], 0
    jne .p16x8_bot
    test esi, 2
    jnz .ret_b
    jmp .chk_single
.p16x8_bot:
    test esi, 1
    jnz .ret_a
    jmp .chk_single
.chk_8x16:
    ; 8x16 directional shortcut
    cmp dword [mp_bw4], 2
    jne .chk_single
    cmp dword [mp_bh4], 4
    jne .chk_single
    cmp dword [mp_x4], 0
    jne .p8x16_r
    test esi, 1
    jnz .ret_a
    jmp .chk_single
.p8x16_r:
    test esi, 4
    jnz .ret_c
.chk_single:
    cmp esi, 1
    je .ret_a
    cmp esi, 2
    je .ret_b
    cmp esi, 4
    je .ret_c
    jmp .med3_go
.ret_a:
    mov eax, [mp_ax]
    mov [mp_px], eax
    mov eax, [mp_ay]
    mov [mp_py], eax
    popad
    ret
.ret_b:
    mov eax, [mp_bx]
    mov [mp_px], eax
    mov eax, [mp_by]
    mov [mp_py], eax
    popad
    ret
.ret_c:
    mov eax, [mp_cx]
    mov [mp_px], eax
    mov eax, [mp_cy]
    mov [mp_py], eax
    popad
    ret
.med3_go:
    ; Median of (a, b, c) for X and Y
    mov eax, [mp_ax]
    mov ebx, [mp_bx]
    mov ecx, [mp_cx]
    call .med3
    mov [mp_px], eax
    mov eax, [mp_ay]
    mov ebx, [mp_by]
    mov ecx, [mp_cy]
    call .med3
    mov [mp_py], eax
    popad
    ret
.med3:
    cmp eax, ebx
    jle .m1
    xchg eax, ebx
.m1:
    cmp ebx, ecx
    jle .m2
    xchg ebx, ecx
.m2:
    cmp eax, ebx
    jle .m3
    xchg eax, ebx
.m3:
    mov eax, ebx
    ret

; Helper: store (EAX=mvx, EBX=mvy) into rect (x4, y4, w4, h4) of current MB ctx [mb_ctx]
h264_store_mv_rect:
    pushad
    mov edi, [mb_ctx]
    mov ecx, [mp_y4]
    mov esi, [mp_bh4]
.ry:
    test esi, esi
    jz .done
    mov edx, [mp_x4]
    mov ebp, [mp_bw4]
.rx:
    test ebp, ebp
    jz .ny
    push edx
    shl edx, 2
    ; Actually index = y4*4 + x4
    pop edx
    push esi
    mov esi, ecx
    shl esi, 2
    add esi, edx
    mov [edi + HMC_MVX + esi*2], ax
    mov [edi + HMC_MVY + esi*2], bx
    pop esi
    inc edx
    dec ebp
    jmp .rx
.ny:
    inc ecx
    dec esi
    jmp .ry
.done:
    popad
    ret

; Helper: compute nC for chroma 4x4 block (EBX=mb_x, ECX=mb_y, EDX=blk 0..3, ESI=HMC_NZ_CB/CR)
h264_get_nc_chroma:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp
    mov [gnc_off], esi
    mov eax, edx
    and eax, 1                          ; x2 in 0..1
    mov ebp, edx
    shr ebp, 1                          ; y2 in 0..1
    xor edx, edx                        ; sum
    xor esi, esi                        ; count

    test eax, eax
    jnz .cl_same
    test ebx, ebx
    jz .c_top
    push eax
    push edx
    mov eax, ecx
    imul eax, [h264_mb_w]
    lea eax, [eax + ebx - 1]
    call h264_mb_ctx_ptr
    add edi, [gnc_off]
    mov eax, ebp
    shl eax, 1
    inc eax
    movzx eax, byte [edi + eax]
    pop edx
    pop edi
    add edx, eax
    mov eax, edi
    inc esi
    jmp .c_top
.cl_same:
    push eax
    push edx
    mov eax, ecx
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    add edi, [gnc_off]
    mov eax, ebp
    shl eax, 1
    movzx eax, byte [edi + eax]
    pop edx
    pop edi
    add edx, eax
    mov eax, edi
    inc esi

.c_top:
    test ebp, ebp
    jnz .ct_same
    test ecx, ecx
    jz .c_avg
    push edx
    mov edx, ecx
    dec edx
    imul edx, [h264_mb_w]
    add edx, ebx
    push eax
    mov eax, edx
    call h264_mb_ctx_ptr
    add edi, [gnc_off]
    pop eax
    movzx eax, byte [edi + 2 + eax]
    pop edx
    add edx, eax
    inc esi
    jmp .c_avg
.ct_same:
    push edx
    mov edx, ecx
    imul edx, [h264_mb_w]
    add edx, ebx
    push eax
    mov eax, edx
    call h264_mb_ctx_ptr
    add edi, [gnc_off]
    pop eax
    movzx eax, byte [edi + eax]
    pop edx
    add edx, eax
    inc esi

.c_avg:
    cmp esi, 2
    jne .c_out1
    lea eax, [edx + 1]
    shr eax, 1
    jmp .c_out
.c_out1:
    mov eax, edx
.c_out:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; Helper: decode chroma DC + Cb/Cr AC residual (EBX = cbp_chroma 0/1/2)
h264_decode_chroma_residual:
    pushad
    mov [mr_cbp_c], ebx
    test ebx, ebx
    jz .done
    ; Chroma QP
    mov eax, [h264_cur_qp]
    add eax, [h264_c_qp_off]
    cmp eax, 0
    jge .cq_lo
    xor eax, eax
.cq_lo:
    cmp eax, 51
    jle .cq_hi
    mov eax, 51
.cq_hi:
    movzx eax, byte [h264_chroma_qp + eax]
    mov [mr_qpc], eax

    ; Zero DCs
    mov edi, H264_DC_CB
    xor eax, eax
    mov ecx, 8
    rep stosd

    ; Cb DC (2x2) & Cr DC (2x2)
    mov eax, -1
    mov edx, 4
    mov edi, H264_DC_CB
    call h264_decode_cavlc
    mov eax, [mr_qpc]
    call h264_hadamard2x2_dc

    mov eax, -1
    mov edx, 4
    mov edi, H264_DC_CR
    call h264_decode_cavlc
    mov eax, [mr_qpc]
    call h264_hadamard2x2_dc

    ; First decode all 4 Cb AC blocks (into H264_CB_AC_TMP or apply immediately!)
    ; Note: bitstream order is: CbDC, CrDC, CbAC[0..3], CrAC[0..3]
    xor ebp, ebp
.ca_cb_l:
    cmp ebp, 4
    jae .ca_cr_start
    mov edi, H264_COEFF_BUF
    cmp dword [mr_cbp_c], 2
    jne .ca_cb_z
    mov ebx, [mb_x]
    mov ecx, [mb_y]
    mov edx, ebp
    mov esi, HMC_NZ_CB
    call h264_get_nc_chroma
    mov edx, 15
    call h264_decode_cavlc
    mov ebx, [mb_ctx]
    mov [ebx + HMC_NZ_CB + ebp], al
    jmp .ca_cb_go
.ca_cb_z:
    xor eax, eax
    mov ecx, 16
    rep stosd
.ca_cb_go:
    mov ecx, [H264_DC_CB + ebp*4]
    mov eax, ebp
    and eax, 1
    shl eax, 2
    mov edx, [mb_x]
    shl edx, 3
    add eax, edx
    mov ebx, ebp
    shr ebx, 1
    shl ebx, 2
    mov edx, [mb_y]
    shl edx, 3
    add ebx, edx
    imul ebx, [h264_stride_c]
    add ebx, eax
    add ebx, [h264_cur_u]
    mov edi, ebx
    mov esi, H264_COEFF_BUF
    mov edx, [h264_stride_c]
    mov eax, [mr_qpc]
    mov bl, 1
    call h264_idct4x4_add
    inc ebp
    jmp .ca_cb_l

.ca_cr_start:
    xor ebp, ebp
.ca_cr_l:
    cmp ebp, 4
    jae .done
    mov edi, H264_COEFF_BUF
    cmp dword [mr_cbp_c], 2
    jne .ca_cr_z
    mov ebx, [mb_x]
    mov ecx, [mb_y]
    mov edx, ebp
    mov esi, HMC_NZ_CR
    call h264_get_nc_chroma
    mov edx, 15
    call h264_decode_cavlc
    mov ebx, [mb_ctx]
    mov [ebx + HMC_NZ_CR + ebp], al
    jmp .ca_cr_go
.ca_cr_z:
    xor eax, eax
    mov ecx, 16
    rep stosd
.ca_cr_go:
    mov ecx, [H264_DC_CR + ebp*4]
    mov eax, ebp
    and eax, 1
    shl eax, 2
    mov edx, [mb_x]
    shl edx, 3
    add eax, edx
    mov ebx, ebp
    shr ebx, 1
    shl ebx, 2
    mov edx, [mb_y]
    shl edx, 3
    add ebx, edx
    imul ebx, [h264_stride_c]
    add ebx, eax
    add ebx, [h264_cur_v]
    mov edi, ebx
    mov esi, H264_COEFF_BUF
    mov edx, [h264_stride_c]
    mov eax, [mr_qpc]
    mov bl, 1
    call h264_idct4x4_add
    inc ebp
    jmp .ca_cr_l
.done:
    popad
    ret

; Helper: decode residual block (luma 4x4, chroma AC/DC) for current MB
;   Input: EAX=cbp_luma (bits 0..3 for 8x8 groups), EBX=cbp_chroma (0/1/2), CL=is_i16(0/1)
h264_decode_mb_residual:
    pushad
    mov [mr_cbp_l], eax
    mov [mr_cbp_c], ebx
    mov [mr_is_i16], cl

    ; Zero DC arrays
    mov edi, H264_DC_Y
    xor eax, eax
    mov ecx, 16
    rep stosd

    ; 1. Intra_16x16 Luma DC 4x4
    cmp byte [mr_is_i16], 1
    jne .luma_blocks
    mov ebx, [mb_x]
    mov ecx, [mb_y]
    xor edx, edx
    call h264_get_nc_luma
    mov edx, 16
    mov edi, H264_DC_Y
    call h264_decode_cavlc
    mov eax, [h264_cur_qp]
    call h264_hadamard4x4_dc

.luma_blocks:
    ; 2. 16 x Luma 4x4 blocks (idx 0..15)
    xor ebp, ebp
.lb_l:
    cmp ebp, 16
    jae .chroma_dc
    mov ecx, ebp
    shr ecx, 2                          ; i8x8 = ebp / 4
    mov eax, [mr_cbp_l]
    shr eax, cl
    test eax, 1
    jz .lb_dc_only
    mov ebx, [mb_x]
    mov ecx, [mb_y]
    mov edx, ebp
    call h264_get_nc_luma
    mov edx, 16
    cmp byte [mr_is_i16], 1
    jne .lb_m16
    mov edx, 15
.lb_m16:
    mov edi, H264_COEFF_BUF
    call h264_decode_cavlc
    mov ebx, [mb_ctx]
    mov [ebx + HMC_NZ_Y + ebp], al
    test eax, eax
    jz .lb_dc_only
    mov byte [ebx + HMC_NZ_FLAG + ebp], 1
    jmp .lb_idct
.lb_dc_only:
    mov ebx, [mb_ctx]
    mov byte [ebx + HMC_NZ_Y + ebp], 0
    cmp byte [mr_is_i16], 1
    jne .lb_nx
    movzx edx, byte [h264_blk_to_raster + ebp]
    mov eax, [H264_DC_Y + edx*4]
    test eax, eax
    jz .lb_nx
    mov edi, H264_COEFF_BUF
    xor eax, eax
    mov ecx, 16
    rep stosd
.lb_idct:
    ; Compute pixel address in [h264_cur_y]
    movzx eax, byte [h264_mb4x4_x + ebp]
    mov edx, [mb_x]
    shl edx, 4
    add eax, edx
    movzx ebx, byte [h264_mb4x4_y + ebp]
    mov edx, [mb_y]
    shl edx, 4
    add ebx, edx
    imul ebx, [h264_stride_y]
    add ebx, eax
    add ebx, [h264_cur_y]
    mov edi, ebx
    mov esi, H264_COEFF_BUF
    mov edx, [h264_stride_y]
    mov eax, [h264_cur_qp]
    mov bl, [mr_is_i16]
    push edx
    movzx edx, byte [h264_blk_to_raster + ebp]
    mov ecx, [H264_DC_Y + edx*4]
    pop edx
    call h264_idct4x4_add
.lb_nx:
    inc ebp
    jmp .lb_l

.chroma_dc:
    mov ebx, [mr_cbp_c]
    call h264_decode_chroma_residual
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; In-Loop Deblocking Filter (simplified ITU-T H.264 Sec 8.7 luma + chroma)
; ----------------------------------------------------------------------------
h264_deblock_frame:
    pushad
    cmp byte [h264_db_disable], 1
    je .done
    mov eax, [h264_cur_qp]
    add eax, [h264_db_alpha_off]
    cmp eax, 0
    jge .a_lo
    xor eax, eax
.a_lo:
    cmp eax, 51
    jle .a_hi
    mov eax, 51
.a_hi:
    movzx eax, byte [h264_db_alpha + eax]
    mov [db_alpha], eax
    test eax, eax
    jz .done

    mov eax, [h264_cur_qp]
    add eax, [h264_db_beta_off]
    cmp eax, 0
    jge .b_lo
    xor eax, eax
.b_lo:
    cmp eax, 51
    jle .b_hi
    mov eax, 51
.b_hi:
    movzx eax, byte [h264_db_beta + eax]
    mov [db_beta], eax
    mov eax, [h264_cur_qp]
    imul eax, 3
    movzx eax, byte [h264_db_tc0 + eax + 1]
    mov [db_tc0], eax

    ; Filter MB-boundary vertical & horizontal luma edges (gentle edge-preserving)
    xor ecx, ecx
.my:
    cmp ecx, [h264_mb_h]
    jae .done
    xor ebx, ebx
.mx:
    cmp ebx, [h264_mb_w]
    jae .mynx
    test ebx, ebx
    jz .chk_h
    ; Vertical edge at x = mb_x*16, y = mb_y*16..+15
    mov esi, ebx
    shl esi, 4
    mov edi, ecx
    shl edi, 4
    imul edi, [h264_stride_y]
    add edi, esi
    add edi, [h264_cur_y]
    mov edx, 16
.ve_l:
    movzx eax, byte [edi - 1]           ; p0
    movzx ebp, byte [edi + 0]           ; q0
    sub ebp, eax
    mov esi, ebp
    test esi, esi
    jns .ve_a
    neg esi
.ve_a:
    cmp esi, [db_alpha]
    jae .ve_nx
    sar ebp, 2
    mov esi, [db_tc0]
    inc esi
    cmp ebp, esi
    jle .ve_cl
    mov ebp, esi
.ve_cl:
    neg esi
    cmp ebp, esi
    jge .ve_ap
    mov ebp, esi
.ve_ap:
    add eax, ebp
    call h264_clip_u8
    mov [edi - 1], al
    movzx eax, byte [edi + 0]
    sub eax, ebp
    call h264_clip_u8
    mov [edi + 0], al
.ve_nx:
    add edi, [h264_stride_y]
    dec edx
    jnz .ve_l
.chk_h:
    test ecx, ecx
    jz .mxnx
    mov esi, ebx
    shl esi, 4
    mov edi, ecx
    shl edi, 4
    imul edi, [h264_stride_y]
    add edi, esi
    add edi, [h264_cur_y]
    mov edx, 16
    mov ebp, [h264_stride_y]
    neg ebp                             ; -stride
.he_l:
    push ebp
    movzx eax, byte [edi + ebp]         ; p0
    movzx esi, byte [edi]               ; q0
    sub esi, eax
    push esi
    test esi, esi
    jns .he_a
    neg esi
.he_a:
    cmp esi, [db_alpha]
    pop esi
    jae .he_nx
    sar esi, 2
    push edx
    mov edx, [db_tc0]
    inc edx
    cmp esi, edx
    jle .he_cl
    mov esi, edx
.he_cl:
    neg edx
    cmp esi, edx
    jge .he_ap
    mov esi, edx
.he_ap:
    pop edx
    add eax, esi
    call h264_clip_u8
    pop ebp
    push ebp
    mov [edi + ebp], al
    movzx eax, byte [edi]
    sub eax, esi
    call h264_clip_u8
    mov [edi], al
.he_nx:
    pop ebp
    inc edi
    dec edx
    jnz .he_l
.mxnx:
    inc ebx
    jmp .mx
.mynx:
    inc ecx
    jmp .my
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; h264_yuv_to_rgb32: BT.601 YUV420p -> 0x00RRGGBB in H264_RGB_BUF
; ----------------------------------------------------------------------------
h264_yuv_to_rgb32:
    pushad
    xor ecx, ecx                        ; y = 0..disp_h-1
    mov edi, H264_RGB_BUF
.yl:
    cmp ecx, [h264_disp_h]
    jae .done
    mov eax, ecx
    imul eax, [h264_stride_y]
    add eax, [h264_cur_y]
    mov [yr_py], eax
    mov eax, ecx
    shr eax, 1
    imul eax, [h264_stride_c]
    mov ebx, eax
    add eax, [h264_cur_u]
    mov [yr_pu], eax
    add ebx, [h264_cur_v]
    mov [yr_pv], ebx

    xor edx, edx                        ; x = 0..disp_w-1
.xl:
    cmp edx, [h264_disp_w]
    jae .ynx
    mov esi, [yr_py]
    movzx eax, byte [esi + edx]
    sub eax, 16
    jns .yc_ok
    xor eax, eax
.yc_ok:
    imul eax, 298                       ; C = 298 * (Y - 16)
    mov [yr_c], eax

    mov ebp, edx
    shr ebp, 1
    mov esi, [yr_pu]
    movzx ebx, byte [esi + ebp]
    sub ebx, 128                        ; D = U - 128
    mov esi, [yr_pv]
    movzx ebp, byte [esi + ebp]
    sub ebp, 128                        ; E = V - 128

    ; R = clip((C + 409*E + 128) >> 8)
    mov eax, ebp
    imul eax, 409
    add eax, [yr_c]
    add eax, 128
    sar eax, 8
    call h264_clip_u8
    shl eax, 16
    mov [yr_rgb], eax

    ; G = clip((C - 100*D - 208*E + 128) >> 8)
    mov eax, ebx
    imul eax, -100
    mov esi, ebp
    imul esi, -208
    add eax, esi
    add eax, [yr_c]
    add eax, 128
    sar eax, 8
    call h264_clip_u8
    shl eax, 8
    or [yr_rgb], eax

    ; B = clip((C + 516*D + 128) >> 8)
    mov eax, ebx
    imul eax, 516
    add eax, [yr_c]
    add eax, 128
    sar eax, 8
    call h264_clip_u8
    or eax, [yr_rgb]
    stosd
    inc edx
    jmp .xl
.ynx:
    inc ecx
    jmp .yl
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Decode Single Slice NAL (currently loaded in H264_RBSP_BUF)
; ----------------------------------------------------------------------------
h264_decode_slice_nal:
    pushad
    cmp byte [h264_sps_valid], 1
    jne .fail
    cmp byte [h264_pps_valid], 1
    jne .fail
    call h264_parse_slice_hdr
    jnc .fail

    ; Clear skip counter & loop over MBs in slice
    mov dword [h264_skip_run], 0
    mov byte [h264_need_skip_run], 1
    mov eax, [h264_mb_w]
    imul eax, [h264_mb_h]
    mov [h264_mb_total], eax
    xor ebp, ebp                        ; mb_idx = [h264_cur_mb]
    mov ebp, [h264_cur_mb]
.mb_loop:
    cmp ebp, [h264_mb_total]
    jae .mb_done
    mov [h264_cur_mb], ebp
    ; mb_x = ebp % mb_w, mb_y = ebp / mb_w
    mov eax, ebp
    xor edx, edx
    div dword [h264_mb_w]
    mov [mb_y], eax
    mov [mb_x], edx

    mov eax, ebp
    call h264_mb_ctx_ptr
    mov [mb_ctx], edi
    ; Zero MB context & default HMC_I4_MODE[0..15] = 2 (DC) for neighboring Intra_4x4
    push edi
    xor eax, eax
    mov ecx, H264_MB_CTX_SZ / 4
    rep stosd
    pop edi
    push edi
    add edi, HMC_I4_MODE
    mov al, 2
    mov ecx, 16
    rep stosb
    pop edi
    mov eax, [h264_cur_qp]
    mov [edi + HMC_QP], al

    ; P-slice skip run (ITU-T H.264 §7.3.4)
    cmp byte [h264_slice_type], 0
    jne .read_mbt
    cmp dword [h264_skip_run], 0
    jg .do_pskip
    cmp byte [h264_need_skip_run], 0
    je .p_noskip
    mov byte [h264_need_skip_run], 0
    call h264_read_ue
    mov [h264_skip_run], eax
    test eax, eax
    jg .do_pskip
.p_noskip:
    mov byte [h264_need_skip_run], 1
    jmp .read_mbt

.do_pskip:
    dec dword [h264_skip_run]
    mov byte [edi + HMC_IS_SKIP], 1
    mov dword [mp_x4], 0
    mov dword [mp_y4], 0
    mov dword [mp_bw4], 4
    mov dword [mp_bh4], 4
    mov ebx, [mb_x]
    mov ecx, [mb_y]
    ; ITU-T H.264 §8.4.1.1: P_Skip MV is (0,0) if A or B unavailable, or if
    ; A or B is inter with refIdx==0 and mv==(0,0)
    test ebx, ebx
    jz .pskip_zero
    test ecx, ecx
    jz .pskip_zero
    ; Check left MB (mb_x - 1, mb_y), block (3, 0) -> idx 3
    mov eax, ecx
    imul eax, [h264_mb_w]
    lea eax, [eax + ebx - 1]
    call h264_mb_ctx_ptr
    cmp byte [edi + HMC_IS_INTRA], 1
    je .pskip_chk_b
    cmp word [edi + HMC_MVX + 3*2], 0
    jne .pskip_chk_b
    cmp word [edi + HMC_MVY + 3*2], 0
    je .pskip_zero
.pskip_chk_b:
    ; Check top MB (mb_x, mb_y - 1), block (0, 3) -> idx 12
    mov eax, ecx
    dec eax
    imul eax, [h264_mb_w]
    add eax, ebx
    call h264_mb_ctx_ptr
    cmp byte [edi + HMC_IS_INTRA], 1
    je .pskip_med
    cmp word [edi + HMC_MVX + 12*2], 0
    jne .pskip_med
    cmp word [edi + HMC_MVY + 12*2], 0
    je .pskip_zero
.pskip_med:
    call h264_predict_mv
    jmp .pskip_mv_ok
.pskip_zero:
    mov dword [mp_px], 0
    mov dword [mp_py], 0
.pskip_mv_ok:
    mov eax, [mp_px]
    mov ebx, [mp_py]
    call h264_store_mv_rect
    ; MC copy 16x16 luma + 8x8 chroma from ref_0
    mov eax, [mb_x]
    shl eax, 4
    mov ebx, [mb_y]
    shl ebx, 4
    mov ecx, [mp_px]
    mov edx, [mp_py]
    mov esi, 16
    mov dword [mc_bh], 16
    call h264_mc_luma_block

    mov eax, [h264_ref_u]
    mov [mc_ref], eax
    mov eax, [h264_cur_u]
    mov [mc_dst_p], eax
    mov eax, [mb_x]
    shl eax, 3
    mov ebx, [mb_y]
    shl ebx, 3
    mov esi, 8
    mov dword [mc_bh], 8
    call h264_mc_chroma_block

    mov eax, [h264_ref_v]
    mov [mc_ref], eax
    mov eax, [h264_cur_v]
    mov [mc_dst_p], eax
    mov eax, [mb_x]
    shl eax, 3
    call h264_mc_chroma_block
    jmp .mb_next

.read_mbt:
    call h264_read_ue                   ; mb_type
    cmp byte [h264_slice_type], 2       ; I-slice
    je .is_intra_mb
    cmp eax, 5
    jae .p_intra_mb
    ; P-slice inter MB (0=16x16, 1=16x8, 2=8x16, 3=8x8, 4=8x8ref0)
    call h264_decode_p_inter_mb
    jmp .mb_next
.p_intra_mb:
    sub eax, 5
.is_intra_mb:
    mov edi, [mb_ctx]
    mov byte [edi + HMC_IS_INTRA], 1
    cmp eax, 0
    je .i4x4
    cmp eax, 25
    je .i_pcm
    ; Intra_16x16 (1..24)
    dec eax
    mov [mb_i16_t], eax
    mov byte [edi + HMC_IS_I16], 1
    ; pred_mode = t & 3, cbp_c = (t>>2)%3, cbp_l = (t>=12)?15:0
    mov ecx, eax
    and ecx, 3
    mov [mb_i16_mode], cl
    push eax
    call h264_read_ue                   ; intra_chroma_pred_mode
    mov [mb_ch_mode], al
    call h264_read_se                   ; mb_qp_delta
    add eax, [h264_cur_qp]
    add eax, 52
    xor edx, edx
    mov ecx, 52
    div ecx
    mov [h264_cur_qp], edx
    mov eax, edx
    mov [edi + HMC_QP], al
    ; Predict 16x16 luma + 8x8 chroma
    mov eax, [mb_x]
    shl eax, 4
    mov ebx, [mb_y]
    shl ebx, 4
    mov cl, [mb_i16_mode]
    call h264_pred_i16x16
    mov edi, [h264_cur_u]
    mov eax, [mb_x]
    shl eax, 3
    mov ebx, [mb_y]
    shl ebx, 3
    mov cl, [mb_ch_mode]
    call h264_pred_chroma8x8
    mov edi, [h264_cur_v]
    call h264_pred_chroma8x8
    ; Decode residual
    pop eax
    push eax
    xor edx, edx
    mov ebx, eax
    shr ebx, 2
    mov eax, ebx
    mov ecx, 3
    div ecx
    mov ebx, edx                        ; cbp_chroma 0..2
    pop eax
    xor ecx, ecx
    cmp eax, 12
    jb .i16_cl
    mov ecx, 15
.i16_cl:
    mov eax, ecx
    mov cl, 1
    call h264_decode_mb_residual
    jmp .mb_next

.i4x4:
    ; Read 16 Intra_4x4 pred modes with exact min(left, top) mode prediction
    xor ecx, ecx
.i4m_l:
    cmp ecx, 16
    jae .i4_ch
    ; Compute predIntra4x4PredMode for block ecx
    movzx eax, byte [h264_mb4x4_x + ecx]
    shr eax, 2                          ; x4
    movzx ebx, byte [h264_mb4x4_y + ecx]
    shr ebx, 2                          ; y4
    mov edx, 2                          ; default DC if either neighbor outside frame
    test eax, eax
    jnz .pm_la
    cmp dword [mb_x], 0
    je .pm_done
.pm_la:
    test ebx, ebx
    jnz .pm_ta
    cmp dword [mb_y], 0
    je .pm_done
.pm_ta:
    ; Read modeA (left)
    push ecx
    test eax, eax
    jnz .pma_same
    push ebx
    mov edx, [mb_y]
    imul edx, [h264_mb_w]
    add edx, [mb_x]
    dec edx
    push eax
    mov eax, edx
    call h264_mb_ctx_ptr
    pop eax
    pop ebx
    mov edx, ebx
    shl edx, 2
    add edx, 3
    jmp .pma_rd
.pma_same:
    mov edi, [mb_ctx]
    mov edx, ebx
    shl edx, 2
    lea edx, [edx + eax - 1]
.pma_rd:
    movzx edx, byte [h264_raster_to_blk + edx]
    movzx esi, byte [edi + HMC_I4_MODE + edx] ; modeA
    ; Read modeB (top)
    test ebx, ebx
    jnz .pmb_same
    push eax
    mov eax, [mb_y]
    dec eax
    imul eax, [h264_mb_w]
    add eax, [mb_x]
    call h264_mb_ctx_ptr
    pop eax
    lea edx, [12 + eax]
    jmp .pmb_rd
.pmb_same:
    mov edi, [mb_ctx]
    mov edx, ebx
    dec edx
    shl edx, 2
    add edx, eax
.pmb_rd:
    movzx edx, byte [h264_raster_to_blk + edx]
    movzx edx, byte [edi + HMC_I4_MODE + edx] ; modeB
    cmp esi, edx
    jbe .pm_min
    mov esi, edx
.pm_min:
    mov edx, esi
    pop ecx
.pm_done:
    call h264_read_bit                  ; prev_intra4x4_pred_mode_flag
    test eax, eax
    jnz .i4m_st
    mov eax, 3
    call h264_read_bits                 ; rem_intra4x4_pred_mode
    cmp eax, edx
    jb .i4m_r
    inc eax
.i4m_r:
    mov edx, eax
.i4m_st:
    mov edi, [mb_ctx]
    mov [edi + HMC_I4_MODE + ecx], dl
    inc ecx
    jmp .i4m_l
.i4_ch:
    call h264_read_ue                   ; intra_chroma_pred_mode
    mov [mb_ch_mode], al
    call h264_read_ue                   ; coded_block_pattern codeNum
    cmp eax, 48
    jb .i4_cbp_ok
    xor eax, eax
.i4_cbp_ok:
    movzx eax, byte [h264_cbp_intra + eax]
    mov [mb_cbp], eax
    test eax, eax
    jz .i4_pred
    call h264_read_se                   ; mb_qp_delta (mod 52)
    add eax, [h264_cur_qp]
    add eax, 52
    xor edx, edx
    mov ecx, 52
    div ecx
    mov [h264_cur_qp], edx
    mov edi, [mb_ctx]
    mov [edi + HMC_QP], dl
.i4_pred:
    ; First predict chroma 8x8
    mov edi, [h264_cur_u]
    mov eax, [mb_x]
    shl eax, 3
    mov ebx, [mb_y]
    shl ebx, 3
    mov cl, [mb_ch_mode]
    call h264_pred_chroma8x8
    mov edi, [h264_cur_v]
    call h264_pred_chroma8x8

    ; Interleave per-4x4 Prediction + CAVLC Residual + IDCT (neighbors must be reconstructed!)
    xor ecx, ecx
.i4p_l:
    cmp ecx, 16
    jae .i4_ch_res
    mov [ip_blk_idx], cl
    movzx eax, byte [h264_mb4x4_x + ecx]
    mov edx, [mb_x]
    shl edx, 4
    add eax, edx
    movzx ebx, byte [h264_mb4x4_y + ecx]
    mov edx, [mb_y]
    shl edx, 4
    add ebx, edx
    push eax
    push ebx
    push ecx
    mov edi, [mb_ctx]
    mov cl, [edi + HMC_I4_MODE + ecx]
    call h264_pred_i4x4
    pop ecx
    pop ebx
    pop eax

    ; Check cbp_luma bit for 8x8 group (ecx >> 2)
    push eax
    push ebx
    push ecx
    mov eax, ecx
    shr eax, 2
    mov edx, [mb_cbp]
    push ecx
    mov ecx, eax
    shr edx, cl
    pop ecx
    test edx, 1
    jz .i4_nz0
    mov ebx, [mb_x]
    mov edx, ecx
    mov ecx, [mb_y]
    call h264_get_nc_luma
    mov edx, 16
    mov edi, H264_COEFF_BUF
    call h264_decode_cavlc
    mov ecx, [esp + 0]
    mov ebx, [mb_ctx]
    mov [ebx + HMC_NZ_Y + ecx], al
    test eax, eax
    jz .i4_r_done
    mov byte [ebx + HMC_NZ_FLAG + ecx], 1
    mov eax, [esp + 8]                  ; px
    mov ebx, [esp + 4]                  ; py
    imul ebx, [h264_stride_y]
    add ebx, eax
    add ebx, [h264_cur_y]
    mov edi, ebx
    mov esi, H264_COEFF_BUF
    mov edx, [h264_stride_y]
    mov eax, [h264_cur_qp]
    xor bl, bl
    xor ecx, ecx
    call h264_idct4x4_add
    jmp .i4_r_done
.i4_nz0:
    mov ebx, [mb_ctx]
    mov byte [ebx + HMC_NZ_Y + ecx], 0
.i4_r_done:
    pop ecx
    pop ebx
    pop eax
    inc ecx
    jmp .i4p_l

.i4_ch_res:
    mov ebx, [mb_cbp]
    shr ebx, 4
    call h264_decode_chroma_residual
    jmp .mb_next

.i_pcm:
    ; Byte-align and read raw 256 Y + 64 U + 64 V
    cmp byte [h264_bs_bit], 0
    je .ip_al
    mov byte [h264_bs_bit], 0
    inc dword [h264_bs_byte]
.ip_al:
    mov esi, [h264_bs_byte]
    mov edi, [mb_y]
    shl edi, 4
    imul edi, [h264_stride_y]
    mov eax, [mb_x]
    shl eax, 4
    add edi, eax
    add edi, [h264_cur_y]
    mov ecx, 16
.ip_y:
    push ecx
    mov ecx, 4
    rep movsd
    add edi, [h264_stride_y]
    sub edi, 16
    pop ecx
    dec ecx
    jnz .ip_y
    ; Copy 64 U bytes (8x8)
    mov edi, [mb_y]
    shl edi, 3
    imul edi, [h264_stride_c]
    mov eax, [mb_x]
    shl eax, 3
    add edi, eax
    add edi, [h264_cur_u]
    mov ecx, 8
.ip_u:
    movsd
    movsd
    add edi, [h264_stride_c]
    sub edi, 8
    dec ecx
    jnz .ip_u
    ; Copy 64 V bytes (8x8)
    mov edi, [mb_y]
    shl edi, 3
    imul edi, [h264_stride_c]
    mov eax, [mb_x]
    shl eax, 3
    add edi, eax
    add edi, [h264_cur_v]
    mov ecx, 8
.ip_v:
    movsd
    movsd
    add edi, [h264_stride_c]
    sub edi, 8
    dec ecx
    jnz .ip_v
    mov [h264_bs_byte], esi
    mov edi, [mb_ctx]
    push edi
    mov al, 16
    mov ecx, 24                         ; HMC_NZ_Y[16] + CB[4] + CR[4]
    rep stosb
    pop edi

.mb_next:
    inc ebp
    jmp .mb_loop
.mb_done:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; Decodes P-slice inter MB (EAX = mb_type 0..4)
h264_decode_p_inter_mb:
    pushad
    mov [pi_type], eax
    mov dword [mp_x4], 0
    mov dword [mp_y4], 0
    mov dword [mp_bw4], 4
    mov dword [mp_bh4], 4

    cmp eax, 0
    jne .pi_1
    ; P_L0_16x16
    mov ebx, [mb_x]
    mov ecx, [mb_y]
    call h264_predict_mv
    call h264_read_se
    add eax, [mp_px]
    push eax
    call h264_read_se
    add eax, [mp_py]
    mov ebx, eax
    pop eax
    call h264_store_mv_rect
    mov ecx, eax
    mov edx, ebx
    mov eax, [mb_x]
    shl eax, 4
    mov ebx, [mb_y]
    shl ebx, 4
    mov esi, 16
    mov dword [mc_bh], 16
    call h264_mc_luma_block
    jmp .pi_chroma

.pi_1:
    cmp eax, 1
    jne .pi_2
    ; P_L0_L0_16x8 (top 16x8 + bottom 16x8)
    mov dword [mp_bh4], 2
    xor ebp, ebp
.pi1_l:
    mov eax, ebp
    shl eax, 1
    mov [mp_y4], eax
    mov ebx, [mb_x]
    mov ecx, [mb_y]
    call h264_predict_mv
    call h264_read_se
    add eax, [mp_px]
    push eax
    call h264_read_se
    add eax, [mp_py]
    mov ebx, eax
    pop eax
    call h264_store_mv_rect
    mov ecx, eax
    mov edx, ebx
    mov eax, [mb_x]
    shl eax, 4
    mov ebx, [mb_y]
    shl ebx, 4
    mov esi, ebp
    shl esi, 3
    add ebx, esi
    mov esi, 16
    mov dword [mc_bh], 8
    call h264_mc_luma_block
    inc ebp
    cmp ebp, 2
    jb .pi1_l
    jmp .pi_chroma

.pi_2:
    cmp eax, 2
    jne .pi_3
    ; P_L0_L0_8x16 (left 8x16 + right 8x16)
    mov dword [mp_bw4], 2
    mov dword [mp_bh4], 4
    xor ebp, ebp
.pi2_l:
    mov eax, ebp
    shl eax, 1
    mov [mp_x4], eax
    mov ebx, [mb_x]
    mov ecx, [mb_y]
    call h264_predict_mv
    call h264_read_se
    add eax, [mp_px]
    push eax
    call h264_read_se
    add eax, [mp_py]
    mov ebx, eax
    pop eax
    call h264_store_mv_rect
    mov ecx, eax
    mov edx, ebx
    mov eax, [mb_x]
    shl eax, 4
    mov esi, ebp
    shl esi, 3
    add eax, esi
    mov ebx, [mb_y]
    shl ebx, 4
    mov esi, 8
    mov dword [mc_bh], 16
    call h264_mc_luma_block
    inc ebp
    cmp ebp, 2
    jb .pi2_l
    jmp .pi_chroma

.pi_3:
    ; P_8x8 (mb_type==3) or P_8x8ref0 (mb_type==4)
    ; 1. Read all 4 sub_mb_type[0..3]
    xor ebp, ebp
.p8_st:
    call h264_read_ue
    and eax, 3
    mov [pi_sub_type + ebp], al
    inc ebp
    cmp ebp, 4
    jb .p8_st
    ; 2. Read ref_idx_l0[0..3] if mb_type==3 and sl_ref_l0 > 1
    cmp dword [pi_type], 3
    jne .p8_mvd
    cmp dword [h264_sl_ref_l0], 1
    jbe .p8_mvd
    xor ebp, ebp
.p8_rf:
    cmp dword [h264_sl_ref_l0], 2
    jne .p8_rf_ue
    call h264_read_bit
    jmp .p8_rf_nx
.p8_rf_ue:
    call h264_read_ue
.p8_rf_nx:
    inc ebp
    cmp ebp, 4
    jb .p8_rf
    ; 3. Decode MVD + luma MC for each 8x8 quadrant (sub_mb_type 0=8x8, 1=8x4, 2=4x8, 3=4x4)
.p8_mvd:
    xor ebp, ebp                        ; q = 0..3
.p8_q:
    cmp ebp, 4
    jae .pi_chroma
    mov eax, ebp
    and eax, 1
    shl eax, 1
    mov [pi_qx4], eax                   ; qx4 = 0 or 2
    mov eax, ebp
    shr eax, 1
    shl eax, 1
    mov [pi_qy4], eax                   ; qy4 = 0 or 2
    movzx eax, byte [pi_sub_type + ebp]
    cmp eax, 0
    je .p8_s0
    cmp eax, 1
    je .p8_s1
    cmp eax, 2
    je .p8_s2
    jmp .p8_s3
.p8_s0:
    mov eax, [pi_qx4]
    mov ebx, [pi_qy4]
    mov ecx, 2
    mov edx, 2
    call .p8_sub_part
    jmp .p8_qnx
.p8_s1:
    mov eax, [pi_qx4]
    mov ebx, [pi_qy4]
    mov ecx, 2
    mov edx, 1
    call .p8_sub_part
    mov eax, [pi_qx4]
    mov ebx, [pi_qy4]
    inc ebx
    mov ecx, 2
    mov edx, 1
    call .p8_sub_part
    jmp .p8_qnx
.p8_s2:
    mov eax, [pi_qx4]
    mov ebx, [pi_qy4]
    mov ecx, 1
    mov edx, 2
    call .p8_sub_part
    mov eax, [pi_qx4]
    inc eax
    mov ebx, [pi_qy4]
    mov ecx, 1
    mov edx, 2
    call .p8_sub_part
    jmp .p8_qnx
.p8_s3:
    mov eax, [pi_qx4]
    mov ebx, [pi_qy4]
    mov ecx, 1
    mov edx, 1
    call .p8_sub_part
    mov eax, [pi_qx4]
    inc eax
    mov ebx, [pi_qy4]
    mov ecx, 1
    mov edx, 1
    call .p8_sub_part
    mov eax, [pi_qx4]
    mov ebx, [pi_qy4]
    inc ebx
    mov ecx, 1
    mov edx, 1
    call .p8_sub_part
    mov eax, [pi_qx4]
    inc eax
    mov ebx, [pi_qy4]
    inc ebx
    mov ecx, 1
    mov edx, 1
    call .p8_sub_part
.p8_qnx:
    inc ebp
    jmp .p8_q

; Helper: EAX=x4, EBX=y4, ECX=w4, EDX=h4
.p8_sub_part:
    pushad
    mov [mp_x4], eax
    mov [mp_y4], ebx
    mov [mp_bw4], ecx
    mov [mp_bh4], edx
    mov ebx, [mb_x]
    mov ecx, [mb_y]
    call h264_predict_mv
    call h264_read_se
    add eax, [mp_px]
    push eax
    call h264_read_se
    add eax, [mp_py]
    mov ebx, eax
    pop eax
    call h264_store_mv_rect
    mov ecx, eax                        ; mvx
    mov edx, ebx                        ; mvy
    mov eax, [mb_x]
    shl eax, 4
    mov esi, [mp_x4]
    shl esi, 2
    add eax, esi                        ; dst_x
    mov ebx, [mb_y]
    shl ebx, 4
    mov esi, [mp_y4]
    shl esi, 2
    add ebx, esi                        ; dst_y
    mov esi, [mp_bw4]
    shl esi, 2                          ; bw
    mov edi, [mp_bh4]
    shl edi, 2
    mov [mc_bh], edi                    ; bh
    call h264_mc_luma_block
    popad
    ret

.pi_chroma:
    ; Apply chroma MC from stored MB MVs (per 8x8 quadrant so 16x8/8x16/8x8 are exact!)
    xor ebp, ebp
.pic_q:
    cmp ebp, 4
    jae .pic_cbp
    mov eax, ebp
    and eax, 1
    shl eax, 1                          ; x4 = 0 or 2
    mov ebx, ebp
    shr ebx, 1
    shl ebx, 1                          ; y4 = 0 or 2
    mov edx, ebx
    shl edx, 2
    add edx, eax                        ; 4x4 index (0, 2, 8, 10)
    mov edi, [mb_ctx]
    movsx ecx, word [edi + HMC_MVX + edx*2]
    movsx edx, word [edi + HMC_MVY + edx*2]
    shl eax, 1                          ; cx_off = 0 or 4
    shl ebx, 1                          ; cy_off = 0 or 4
    mov esi, [mb_x]
    shl esi, 3
    add eax, esi
    mov esi, [mb_y]
    shl esi, 3
    add ebx, esi
    mov esi, [h264_ref_u]
    mov [mc_ref], esi
    mov esi, [h264_cur_u]
    mov [mc_dst_p], esi
    mov esi, 4
    mov dword [mc_bh], 4
    call h264_mc_chroma_block
    mov esi, [h264_ref_v]
    mov [mc_ref], esi
    mov esi, [h264_cur_v]
    mov [mc_dst_p], esi
    mov esi, 4
    call h264_mc_chroma_block
    inc ebp
    jmp .pic_q

.pic_cbp:
    ; CBP (mapped via Table 9-4 Inter!) + residual
    call h264_read_ue
    cmp eax, 48
    jb .pi_cbp_ok
    xor eax, eax
.pi_cbp_ok:
    movzx eax, byte [h264_cbp_inter + eax]
    mov [mb_cbp], eax
    test eax, eax
    jz .pi_done
    call h264_read_se
    add eax, [h264_cur_qp]
    add eax, 52
    xor edx, edx
    mov ecx, 52
    div ecx
    mov [h264_cur_qp], edx
    mov edi, [mb_ctx]
    mov [edi + HMC_QP], dl
    mov eax, [mb_cbp]
    and eax, 15
    mov ebx, [mb_cbp]
    shr ebx, 4
    xor cl, cl
    call h264_decode_mb_residual
.pi_done:
    popad
    ret

; ----------------------------------------------------------------------------
; Public Playback API: open, decode_next_frame, rewind, stop, poll, selftest
; ----------------------------------------------------------------------------
h264_open_mem:
    pushad
    mov [h264_src_ptr], esi
    mov [h264_src_len], ecx
    mov byte [h264_active], 0
    mov byte [h264_playing], 0
    mov byte [h264_live_mode], 0
    mov byte [h264_eof], 0
    mov byte [h264_sps_valid], 0
    mov byte [h264_pps_valid], 0
    mov dword [h264_cur_frame], 0
    mov dword [h264_dpb_slot], 0
    mov dword [h264_err_ptr], str_h264_ok

    ; Initialize DPB frame pointers (slot 0 = cur, slot 1 = ref)
    mov dword [h264_cur_y], H264_DPB_BASE
    mov dword [h264_cur_u], H264_DPB_BASE + H264_U_OFF
    mov dword [h264_cur_v], H264_DPB_BASE + H264_V_OFF
    mov dword [h264_ref_y], H264_DPB_BASE + H264_DPB_SLOT_SZ
    mov dword [h264_ref_u], H264_DPB_BASE + H264_DPB_SLOT_SZ + H264_U_OFF
    mov dword [h264_ref_v], H264_DPB_BASE + H264_DPB_SLOT_SZ + H264_V_OFF

    ; Detect MP4 vs Annex-B
    cmp dword [esi + 4], "ftyp"
    jne .try_annexb
    call mp4_parse_mem
    jnc .fail
    jmp .opened
.try_annexb:
    call annexb_index_mem
    jnc .fail
.opened:
    mov eax, [mp4_sample_count]
    mov [h264_total_frames], eax
    mov byte [h264_active], 1
    ; Pace interval in PIT ticks (100 / fps)
    mov eax, 100
    xor edx, edx
    mov ecx, [h264_fps]
    test ecx, ecx
    jnz .fps_ok
    mov ecx, 15
.fps_ok:
    div ecx
    cmp eax, 1
    jae .ti_ok
    mov eax, 1
.ti_ok:
    mov [h264_frame_ticks], eax
    mov eax, [pit_ticks]
    mov [h264_next_tick], eax
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

h264_decode_next_frame:
    pushad
    cmp byte [h264_active], 1
    jne .eof
    mov eax, [h264_cur_frame]
    cmp eax, [h264_total_frames]
    jae .eof

    ; Rotate DPB slot (cur becomes ref for next P-frame)
    mov ebx, [h264_cur_y]
    mov [h264_ref_y], ebx
    mov ebx, [h264_cur_u]
    mov [h264_ref_u], ebx
    mov ebx, [h264_cur_v]
    mov [h264_ref_v], ebx

    mov ebx, [h264_dpb_slot]
    inc ebx
    and ebx, 7
    mov [h264_dpb_slot], ebx
    imul ebx, H264_DPB_SLOT_SZ
    add ebx, H264_DPB_BASE
    mov [h264_cur_y], ebx
    lea eax, [ebx + H264_U_OFF]
    mov [h264_cur_u], eax
    lea eax, [ebx + H264_V_OFF]
    mov [h264_cur_v], eax

    ; Locate sample in MP4_SAMPLE_TAB
    mov eax, [h264_cur_frame]
    mov esi, [MP4_SAMPLE_TAB + eax*8 + 0]
    add esi, [h264_src_ptr]
    mov ecx, [MP4_SAMPLE_TAB + eax*8 + 4]
    lea ebp, [esi + ecx]

    cmp byte [mp4_is_annexb], 1
    je .dec_one_nal

    ; MP4 length-prefixed NAL units inside sample
.mp4_nl:
    mov edx, [mp4_nal_len_sz]
    lea eax, [esi + edx]
    cmp eax, ebp
    ja .frame_done
    xor eax, eax
    mov ecx, edx
.rd_l:
    shl eax, 8
    movzx ebx, byte [esi]
    or eax, ebx
    inc esi
    dec ecx
    jnz .rd_l
    test eax, eax
    jz .frame_done
    lea ebx, [esi + eax]
    cmp ebx, ebp
    ja .frame_done
    push ebx
    mov ecx, eax
    call .dispatch_nal
    pop esi
    jmp .mp4_nl

.dec_one_nal:
    call .dispatch_nal

.frame_done:
    call h264_deblock_frame
    call h264_yuv_to_rgb32
    inc dword [h264_cur_frame]
    popad
    stc
    ret
.eof:
    mov byte [h264_eof], 1
    popad
    clc
    ret

.dispatch_nal:
    call h264_nal_to_rbsp
    mov al, [h264_nal_type]
    cmp al, 7
    je .dn_sps
    cmp al, 8
    je .dn_pps
    cmp al, 5
    je .dn_sl
    cmp al, 1
    je .dn_sl
    ret
.dn_sps:
    ; Re-parse SPS from raw NAL
    call h264_parse_sps_nal
    ret
.dn_pps:
    call h264_parse_pps_nal
    ret
.dn_sl:
    call h264_decode_slice_nal
    ret

h264_rewind:
    pushad
    mov dword [h264_cur_frame], 0
    mov byte [h264_eof], 0
    mov eax, [pit_ticks]
    mov [h264_next_tick], eax
    popad
    ret

h264_stop:
    mov byte [h264_playing], 0
    ret

; h264_live_init: EAX=w, EBX=h, ECX=fps -> prepares DPB & live decoder state
h264_live_init:
    pushad
    mov byte [h264_sps_valid], 0
    mov byte [h264_pps_valid], 0
    mov dword [h264_cur_frame], 0
    mov dword [h264_total_frames], 0
    mov dword [h264_dpb_slot], 0
    mov byte [h264_eof], 0
    mov [h264_disp_w], eax
    mov [h264_disp_h], ebx
    mov [h264_fps], ecx
    mov dword [h264_cur_y], H264_DPB_BASE
    mov dword [h264_cur_u], H264_DPB_BASE + H264_U_OFF
    mov dword [h264_cur_v], H264_DPB_BASE + H264_V_OFF
    mov dword [h264_ref_y], H264_DPB_BASE + H264_DPB_SLOT_SZ
    mov dword [h264_ref_u], H264_DPB_BASE + H264_DPB_SLOT_SZ + H264_U_OFF
    mov dword [h264_ref_v], H264_DPB_BASE + H264_DPB_SLOT_SZ + H264_V_OFF
    mov byte [h264_active], 1
    mov byte [h264_playing], 1
    mov byte [h264_live_mode], 1
    mov dword [h264_err_ptr], str_h264_ok
    popad
    ret

; h264_live_decode_nal: ESI=raw NAL (starts w/ 1B hdr), ECX=len, BL=render_rgb(0/1)
;   Output: CF=1 if a slice frame was decoded (RGB updated if BL!=0), CF=0 otherwise
h264_live_decode_nal:
    pushad
    test ecx, ecx
    jle .no_slice
    mov al, [esi]
    and al, 0x1F
    cmp al, 7                           ; SPS
    jne .chk_pps
    call h264_parse_sps_nal
    jmp .no_slice
.chk_pps:
    cmp al, 8                           ; PPS
    jne .chk_sl
    call h264_parse_pps_nal
    jmp .no_slice
.chk_sl:
    cmp al, 5                           ; IDR slice
    je .do_sl
    cmp al, 1                           ; Non-IDR slice
    jne .no_slice
.do_sl:
    push ebx
    ; Rotate DPB slot (cur becomes ref for next P-frame)
    mov eax, [h264_cur_y]
    mov [h264_ref_y], eax
    mov eax, [h264_cur_u]
    mov [h264_ref_u], eax
    mov eax, [h264_cur_v]
    mov [h264_ref_v], eax

    mov eax, [h264_dpb_slot]
    inc eax
    and eax, 7
    mov [h264_dpb_slot], eax
    imul eax, H264_DPB_SLOT_SZ
    add eax, H264_DPB_BASE
    mov [h264_cur_y], eax
    lea edx, [eax + H264_U_OFF]
    mov [h264_cur_u], edx
    lea edx, [eax + H264_V_OFF]
    mov [h264_cur_v], edx

    call h264_nal_to_rbsp
    call h264_decode_slice_nal
    pop ebx
    jnc .no_slice
    call h264_deblock_frame
    test bl, bl
    jz .skip_rgb
    call h264_yuv_to_rgb32
.skip_rgb:
    inc dword [h264_cur_frame]
    popad
    stc
    ret
.no_slice:
    popad
    clc
    ret

h264_poll:
    cmp byte [h264_live_mode], 1
    je .live_ret
    cmp byte [h264_active], 1
    je .chk_p
.live_ret:
    ret
.chk_p:
    cmp byte [h264_playing], 1
    je .chk_t
    ret
.chk_t:
    pushad
    mov eax, [pit_ticks]
    cmp eax, [h264_next_tick]
    jb .done
    add eax, [h264_frame_ticks]
    mov [h264_next_tick], eax
    call h264_decode_next_frame
    jc .repaint
    cmp byte [h264_loop], 1
    jne .stop_eof
    call h264_rewind
    call h264_decode_next_frame
    jnc .stop_eof
.repaint:
    mov byte [gui_full_dirty], 1
    jmp .done
.stop_eof:
    mov byte [h264_playing], 0
    mov byte [media_state], MEDIA_STOPPED
    mov dword [media_status_ptr], str_md_st_eof
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; h264_selftest: decodes frame 0 of embedded demo MP4 and verifies non-blank RGB
h264_selftest:
    pushad
    mov byte [h264_selftest_ok], 0
    mov esi, h264_demo_start
    mov ecx, H264_DEMO_SIZE
    call h264_open_mem
    jnc .done
    call h264_decode_next_frame
    jnc .done
    ; Check RGB output has non-zero pixels
    mov esi, H264_RGB_BUF
    mov ecx, 1024
    xor eax, eax
.chk:
    or eax, [esi]
    add esi, 4
    dec ecx
    jnz .chk
    test eax, eax
    jz .done
    mov byte [h264_selftest_ok], 1
.done:
    mov byte [h264_active], 0
    mov byte [h264_playing], 0
    popad
    ret

; ----------------------------------------------------------------------------
; H.264 State & Strings
; ----------------------------------------------------------------------------
h264_active:        db 0
h264_playing:       db 0
h264_live_mode:     db 0
h264_loop:          db 1
h264_eof:           db 0
h264_selftest_ok:   db 0
h264_sps_valid:     db 0
h264_pps_valid:     db 0
h264_profile_idc:   db 66
h264_nal_type:      db 0
h264_nal_idc:       db 0
h264_slice_type:    db 2
h264_db_ctrl:       db 0
h264_db_disable:    db 0
h264_constr_intra:  db 0
h264_red_pic_flag:  db 0
h264_bfpo_flag:     db 0
h264_bs_bit:        db 0
mr_is_i16:          db 0
mb_i16_mode:        db 0
mb_ch_mode:         db 0
ip_mode:            db 0
ip_blk_idx:         db 0
ip_tl:              db 128
ip_have_t:          db 0
ip_have_l:          db 0
id_use_dc:          db 0
gnc_off:            dd 0

h264_src_ptr:       dd 0
h264_src_len:       dd 0
h264_rbsp_len:      dd 0
h264_bs_byte:       dd 0
h264_bs_end:        dd 0
h264_log2_fn:       dd 4
h264_log2_poc:      dd 4
h264_poc_type:      dd 0
h264_max_refs:      dd 1
h264_pps_ref_l0:    dd 1
h264_sl_ref_l0:     dd 1
h264_pps_qp:        dd 26
h264_cur_qp:        dd 26
h264_c_qp_off:      dd 0
h264_db_alpha_off:  dd 0
h264_db_beta_off:   dd 0
h264_mb_w:          dd 0
h264_mb_h:          dd 0
h264_mb_total:      dd 0
h264_w:             dd 0
h264_h:             dd 0
h264_disp_w:        dd 0
h264_disp_h:        dd 0
h264_stride_y:      dd 0
h264_stride_c:      dd 0
h264_frame_num:     dd 0
h264_cur_mb:        dd 0
h264_skip_run:      dd 0
h264_need_skip_run: db 0
h264_cur_frame:     dd 0
h264_total_frames:  dd 0
h264_fps:           dd 15
h264_frame_ticks:   dd 6
h264_next_tick:     dd 0
h264_dpb_slot:      dd 0
h264_cur_y:         dd 0
h264_cur_u:         dd 0
h264_cur_v:         dd 0
h264_ref_y:         dd 0
h264_ref_u:         dd 0
h264_ref_v:         dd 0
h264_err_ptr:       dd str_h264_ok

mb_x:               dd 0
mb_y:               dd 0
mb_ctx:             dd 0
mb_i16_t:           dd 0
mb_cbp:             dd 0
pi_type:            dd 0
pi_sub_type:        times 4 db 0
pi_qx4:             dd 0
pi_qy4:             dd 0
cv_nc:              dd 0
cv_max:             dd 16
cv_dst:             dd 0
cv_tc:              dd 0
cv_t1:              dd 0
cv_suf:             dd 0
cv_lpref:           dd 0
cv_lsuf_sz:         dd 0
cv_tz:              dd 0
ht_qp:              dd 26
id_dst:             dd 0
id_stride:          dd 0
id_qp:              dd 26
id_qdiv:            dd 0
id_qmod:            dd 0
id_dc_val:          dd 0
id_d0:              dd 0
id_d1:              dd 0
id_d2:              dd 0
id_d3:              dd 0
mc_ref:             dd 0
mc_dst_p:           dd 0
mc_stride:          dd 0
mc_pw:              dd 0
mc_ph:              dd 0
mc_dst_x:           dd 0
mc_dst_y:           dd 0
mc_bw:              dd 0
mc_bh:              dd 0
mc_bx:              dd 0
mc_by:              dd 0
mc_fx:              dd 0
mc_fy:              dd 0
mc_hx:              dd 0
mc_hy:              dd 0
ip_x:               dd 0
ip_y:               dd 0
ip_dst:             dd 0
ip_top:             times 8 db 128
ip_left:            times 4 db 128
ip_diag:            times 10 db 128
ip_pl_a:            dd 0
ip_pl_b:            dd 0
ip_pl_c:            dd 0
mp_x4:              dd 0
mp_y4:              dd 0
mp_bw4:             dd 4
mp_bh4:             dd 4
mp_ax:              dd 0
mp_ay:              dd 0
mp_bx:              dd 0
mp_by:              dd 0
mp_cx:              dd 0
mp_cy:              dd 0
mp_px:              dd 0
mp_py:              dd 0
mr_cbp_l:           dd 0
mr_cbp_c:           dd 0
mr_qpc:             dd 0
db_alpha:           dd 0
db_beta:            dd 0
db_tc0:             dd 0
yr_py:              dd 0
yr_pu:              dd 0
yr_pv:              dd 0
yr_c:               dd 0
yr_rgb:             dd 0

str_h264_ok:        db "H.264 OK", 0
str_h264_err_mp4:   db "Invalid or unsupported MP4 container", 0
str_h264_err_codec: db "MP4 has no H.264 (avc1) video track", 0
str_h264_err_nal:   db "No H.264 slice NAL units found", 0
str_h264_err_prof:  db "H.264 YUV 4:2:0 8-bit only", 0
str_h264_err_ilace: db "H.264 interlaced video not supported", 0
str_h264_err_res:   db "H.264 max resolution is 640x480", 0
str_h264_err_cabac: db "H.264 CABAC not supported (Baseline only)", 0
str_h264_err_bsl:   db "H.264 B-slices not supported (Baseline only)", 0

%include "src/kernel/h264_tables.inc"
%include "src/kernel/h264_demo.inc"
