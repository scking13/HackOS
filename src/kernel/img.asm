; ============================================================================
; HackOS Kernel - Pure 32-bit x86 Inline Image Decoders & Cache (v0.9)
; ============================================================================
; Formats:
;   - GIF87a / GIF89a (GCT, LCT, GCE transparency, LZW 3..12-bit, interlaced)
;   - BMP (uncompressed 24-bit, 32-bit, 8-bit paletted; top-down & bottom-up)
;   - PNG (8-bit color types 0/2/3/4/6, all 5 filters, RFC 1951 Inflate)
;
; Output pixels are 32-bit ARGB (0x00RRGGBB opaque, 0xFF000000 transparent)
; stored in IMG_CACHE_PIXELS (8 slots x 256 KB, auto-downscaled <= 320x200).
; ============================================================================

IMG_MAX_SLOTS       equ 8
IMG_SLOT_PIX_SZ     equ 262144          ; 256 KB (max 65,536 pixels)
IMG_MAX_W           equ 320
IMG_MAX_H           equ 200
IMG_SLOT_SZ         equ 144             ; used(1), ok(1), pad(2), w(4), h(4), pix_ptr(4), url(128)
IS_USED             equ 0
IS_OK               equ 1
IS_W                equ 4
IS_H                equ 8
IS_PIX              equ 12
IS_URL              equ 16

; Workspace layout inside IMG_WORK_BUF (0x00A00000, 256 KB):
;   GIF LZW: prefix[4096] dw (+0), suffix[4096] db (+8192), stack[4096] db (+12288)
;   PNG    : idat_buf (+0, 128 KB), inflate_out (+131072, 128 KB)
GIF_PREFIX_PTR      equ (IMG_WORK_BUF + 0)
GIF_SUFFIX_PTR      equ (IMG_WORK_BUF + 8192)
GIF_STACK_PTR       equ (IMG_WORK_BUF + 12288)
PNG_IDAT_PTR        equ (IMG_WORK_BUF + 0)
PNG_OUT_PTR         equ (IMG_WORK_BUF + 131072)

; ----------------------------------------------------------------------------
; Image Cache Helpers
; ----------------------------------------------------------------------------
img_cache_clear:
    pushad
    mov edi, img_slots
    xor eax, eax
    mov ecx, (IMG_MAX_SLOTS * IMG_SLOT_SZ) / 4
    rep stosd
    ; Pre-assign pixel buffer addresses
    xor ecx, ecx
.l:
    imul edi, ecx, IMG_SLOT_SZ
    add edi, img_slots
    mov eax, ecx
    shl eax, 18                         ; * 262144 (256 KB)
    add eax, IMG_CACHE_PIXELS
    mov [edi + IS_PIX], eax
    inc ecx
    cmp ecx, IMG_MAX_SLOTS
    jb .l
    popad
    ret

; img_cache_find: ESI = url_z -> CF=1, EDI = slot_ptr
img_cache_find:
    push eax
    push ecx
    xor ecx, ecx
.l:
    cmp ecx, IMG_MAX_SLOTS
    jae .nf
    imul edi, ecx, IMG_SLOT_SZ
    add edi, img_slots
    cmp byte [edi + IS_USED], 1
    jne .nx
    push esi
    push edi
    add edi, IS_URL
    call str_icmp_eq
    pop edi
    pop esi
    jc .found
.nx:
    inc ecx
    jmp .l
.found:
    pop ecx
    pop eax
    stc
    ret
.nf:
    pop ecx
    pop eax
    clc
    ret

; img_cache_alloc: ESI = url_z -> CF=1, EDI = slot_ptr
img_cache_alloc:
    push eax
    push ecx
    xor ecx, ecx
.l:
    cmp ecx, IMG_MAX_SLOTS
    jae .full
    imul edi, ecx, IMG_SLOT_SZ
    add edi, img_slots
    cmp byte [edi + IS_USED], 0
    je .got
    inc ecx
    jmp .l
.got:
    mov byte [edi + IS_USED], 1
    mov byte [edi + IS_OK], 0
    mov dword [edi + IS_W], 0
    mov dword [edi + IS_H], 0
    push esi
    push edi
    add edi, IS_URL
    mov ecx, 126
.cu:
    lodsb
    test al, al
    jz .cud
    mov [edi], al
    inc edi
    dec ecx
    jnz .cu
.cud:
    mov byte [edi], 0
    pop edi
    pop esi
    pop ecx
    pop eax
    stc
    ret
.full:
    pop ecx
    pop eax
    clc
    ret

; img_decode_into_slot: ESI=raw_bytes, ECX=raw_len, EDI=slot_ptr -> CF=1 on OK
img_decode_into_slot:
    pushad
    mov byte [edi + IS_OK], 0
    cmp ecx, 16
    jb .fail
    mov [img_cur_slot], edi

    ; Check "GIF8"
    cmp dword [esi], "GIF8"
    je .do_gif
    ; Check "BM"
    cmp word [esi], "BM"
    je .do_bmp
    ; Check "\x89PNG"
    cmp dword [esi], 0x474E5089
    je .do_png
    jmp .fail

.do_gif:
    call img_decode_gif
    jc .ok
    jmp .fail
.do_bmp:
    call img_decode_bmp
    jc .ok
    jmp .fail
.do_png:
    call img_decode_png
    jc .ok
.fail:
    popad
    clc
    ret
.ok:
    mov edi, [img_cur_slot]
    mov byte [edi + IS_OK], 1
    popad
    stc
    ret

; Compute integer downscale step for (EAX=src_w, EBX=src_h) so dst <= 320x200
; Sets [img_scale], [img_dst_w], [img_dst_h]
img_calc_scale:
    push eax
    push ebx
    push ecx
    push edx
    mov ecx, 1
.chk:
    mov eax, [esp + 12]                 ; src_w
    xor edx, edx
    div ecx
    cmp eax, IMG_MAX_W
    ja .inc_s
    mov [img_dst_w], eax
    mov eax, [esp + 8]                  ; src_h
    xor edx, edx
    div ecx
    cmp eax, IMG_MAX_H
    ja .inc_s
    mov [img_dst_h], eax
    mov [img_scale], ecx
    pop edx
    pop ecx
    pop ebx
    pop eax
    ret
.inc_s:
    inc ecx
    cmp ecx, 16
    jbe .chk
    mov dword [img_scale], 16
    pop edx
    pop ecx
    pop ebx
    pop eax
    ret

; Writes pixel EDX (0x00RRGGBB or 0xFF000000) at logical source coord (EAX=x, EBX=y)
; Auto-downscales by [img_scale]
img_plot_src_px:
    pushad
    mov ecx, [img_scale]
    cmp ecx, 1
    je .direct
    push edx
    xor edx, edx
    div ecx
    mov esi, eax                        ; dst_x
    mov eax, ebx
    xor edx, edx
    div ecx
    mov ebx, eax                        ; dst_y
    mov eax, esi
    pop edx
.direct:
    cmp eax, [img_dst_w]
    jae .done
    cmp ebx, [img_dst_h]
    jae .done
    mov ecx, ebx
    imul ecx, [img_dst_w]
    add ecx, eax
    mov edi, [img_cur_slot]
    mov edi, [edi + IS_PIX]
    mov [edi + ecx*4], edx
.done:
    popad
    ret

; ============================================================================
; 1. GIF87a / GIF89a Decoder
; ============================================================================
img_decode_gif:
    pushad
    lea eax, [esi + ecx]
    mov [gif_end], eax
    mov byte [gif_has_trans], 0
    mov byte [gif_trans_idx], 0
    mov dword [gif_pal_cnt], 0

    ; Skip 6-byte header + read 7-byte Logical Screen Descriptor
    add esi, 6
    movzx eax, word [esi + 0]           ; logical width
    movzx ebx, word [esi + 2]           ; logical height
    mov dl, [esi + 4]                   ; packed fields
    add esi, 7

    ; Global Color Table?
    test dl, 0x80
    jz .blk_loop
    mov cl, dl
    and cl, 7
    inc cl
    mov eax, 1
    shl eax, cl                         ; 2^(N+1)
    mov [gif_pal_cnt], eax
    mov ecx, eax
    mov edi, gif_pal
.gct_l:
    cmp esi, [gif_end]
    jae .fail
    mov al, [esi + 0]                   ; R
    mov ah, [esi + 1]                   ; G
    mov bl, [esi + 2]                   ; B
    shl eax, 8
    mov al, bl                          ; 0x00RRGGBB (WAIT: check order!)
    ; Store explicitly: (R<<16)|(G<<8)|B
    movzx ebx, byte [esi + 0]
    shl ebx, 16
    movzx eax, byte [esi + 1]
    shl eax, 8
    or ebx, eax
    movzx eax, byte [esi + 2]
    or ebx, eax
    mov [edi], ebx
    add esi, 3
    add edi, 4
    dec ecx
    jnz .gct_l

.blk_loop:
    cmp esi, [gif_end]
    jae .fail
    lodsb
    cmp al, 0x3B                        ; Trailer
    je .fail
    cmp al, 0x21                        ; Extension
    je .ext_blk
    cmp al, 0x2C                        ; Image Descriptor!
    je .img_desc
    jmp .fail

.ext_blk:
    cmp esi, [gif_end]
    jae .fail
    lodsb                               ; ext label
    cmp al, 0xF9                        ; Graphic Control Extension
    jne .skip_subs
    cmp byte [esi], 4
    jne .skip_subs
    mov al, [esi + 1]                   ; packed
    test al, 1                          ; transparency flag
    jz .skip_subs
    mov byte [gif_has_trans], 1
    mov al, [esi + 4]
    mov [gif_trans_idx], al
.skip_subs:
    cmp esi, [gif_end]
    jae .fail
    lodsb
    test al, al
    jz .blk_loop
    movzx eax, al
    add esi, eax
    jmp .skip_subs

.img_desc:
    cmp esi, [gif_end]
    jae .fail
    add esi, 4                          ; skip left, top
    movzx eax, word [esi + 0]           ; img_w
    movzx ebx, word [esi + 2]           ; img_h
    mov dl, [esi + 4]                   ; packed
    add esi, 5
    test eax, eax
    jz .fail
    test ebx, ebx
    jz .fail
    mov [gif_w], eax
    mov [gif_h], ebx
    mov byte [gif_interlace], 0
    test dl, 0x40
    jz .no_il
    mov byte [gif_interlace], 1
.no_il:
    call img_calc_scale
    cmp dword [img_dst_w], 0
    je .fail
    cmp dword [img_dst_h], 0
    je .fail

    ; Local Color Table overrides GCT?
    test dl, 0x80
    jz .lzw_start
    mov cl, dl
    and cl, 7
    inc cl
    mov eax, 1
    shl eax, cl
    mov [gif_pal_cnt], eax
    mov ecx, eax
    mov edi, gif_pal
.lct_l:
    cmp esi, [gif_end]
    jae .fail
    movzx ebx, byte [esi + 0]
    shl ebx, 16
    movzx eax, byte [esi + 1]
    shl eax, 8
    or ebx, eax
    movzx eax, byte [esi + 2]
    or ebx, eax
    mov [edi], ebx
    add esi, 3
    add edi, 4
    dec ecx
    jnz .lct_l

.lzw_start:
    cmp esi, [gif_end]
    jae .fail
    lodsb                               ; LZW minimum code size (2..8)
    cmp al, 2
    jb .fail
    cmp al, 8
    ja .fail
    movzx eax, al
    mov [gif_min_cs], eax
    mov ecx, eax
    mov eax, 1
    shl eax, cl
    mov [gif_clear], eax
    inc eax
    mov [gif_eoi], eax
    inc eax
    mov [gif_next_code], eax
    mov eax, [gif_min_cs]
    inc eax
    mov [gif_cs], eax
    mov ecx, eax
    mov eax, 1
    shl eax, cl
    mov [gif_max_code], eax             ; 2^code_size

    ; Clear output buffer with transparent sentinel
    mov edi, [img_cur_slot]
    mov eax, [img_dst_w]
    mov [edi + IS_W], eax
    mov eax, [img_dst_h]
    mov [edi + IS_H], eax
    mov ecx, [img_dst_w]
    imul ecx, [img_dst_h]
    mov edi, [edi + IS_PIX]
    mov eax, 0xFF000000
    rep stosd

    ; Init sub-block bit reader
    mov [gif_ptr], esi
    mov dword [gif_blk_rem], 0
    mov dword [gif_bit_buf], 0
    mov dword [gif_bit_cnt], 0

    ; Init base dictionary entries 0..clear-1
    xor ecx, ecx
.id_l:
    cmp ecx, [gif_clear]
    jae .id_d
    mov [GIF_SUFFIX_PTR + ecx], cl
    mov word [GIF_PREFIX_PTR + ecx*2], 0xFFFF
    inc ecx
    jmp .id_l
.id_d:
    mov dword [gif_px_x], 0
    mov dword [gif_px_y], 0
    mov dword [gif_il_pass], 0
    mov dword [gif_old_code], 0xFFFFFFFF
    mov byte [gif_first_ch], 0

.lzw_loop:
    call gif_get_code
    jnc .lzw_done
    cmp eax, [gif_eoi]
    je .lzw_done
    cmp eax, [gif_clear]
    jne .not_clear
    ; Reset LZW table
    mov ecx, [gif_min_cs]
    inc ecx
    mov [gif_cs], ecx
    mov edx, 1
    shl edx, cl
    mov [gif_max_code], edx
    mov edx, [gif_clear]
    add edx, 2
    mov [gif_next_code], edx
    mov dword [gif_old_code], 0xFFFFFFFF
    jmp .lzw_loop

.not_clear:
    cmp dword [gif_old_code], 0xFFFFFFFF
    jne .have_old
    ; First code after clear -> emit single byte
    cmp eax, [gif_clear]
    jae .lzw_done
    mov [gif_first_ch], al
    mov [gif_old_code], eax
    call gif_emit_idx
    jmp .lzw_loop

.have_old:
    mov ebx, eax                        ; save incoming code
    mov dword [gif_sp], 0               ; stack len
    cmp eax, [gif_next_code]
    jb .in_table
    ja .lzw_done
    ; KwKwK case!
    mov cl, [gif_first_ch]
    mov edi, [gif_sp]
    mov [GIF_STACK_PTR + edi], cl
    inc dword [gif_sp]
    mov eax, [gif_old_code]
.in_table:
    ; Walk prefix chain until eax < clear
    mov ecx, 4096
.walk:
    test ecx, ecx
    jz .lzw_done
    dec ecx
    cmp eax, [gif_clear]
    jb .walk_end
    cmp eax, 4096
    jae .lzw_done
    mov dl, [GIF_SUFFIX_PTR + eax]
    mov edi, [gif_sp]
    cmp edi, 4095
    jae .walk_end
    mov [GIF_STACK_PTR + edi], dl
    inc dword [gif_sp]
    movzx eax, word [GIF_PREFIX_PTR + eax*2]
    jmp .walk
.walk_end:
    mov [gif_first_ch], al
    call gif_emit_idx

    ; Emit stack in reverse
.em_s:
    cmp dword [gif_sp], 0
    je .add_entry
    dec dword [gif_sp]
    mov edi, [gif_sp]
    movzx eax, byte [GIF_STACK_PTR + edi]
    call gif_emit_idx
    jmp .em_s

.add_entry:
    mov edx, [gif_next_code]
    cmp edx, 4096
    jae .upd_old
    mov ax, [gif_old_code]
    mov [GIF_PREFIX_PTR + edx*2], ax
    mov al, [gif_first_ch]
    mov [GIF_SUFFIX_PTR + edx], al
    inc edx
    mov [gif_next_code], edx
    cmp edx, [gif_max_code]
    jb .upd_old
    cmp dword [gif_cs], 12
    jae .upd_old
    inc dword [gif_cs]
    shl dword [gif_max_code], 1
.upd_old:
    mov [gif_old_code], ebx
    jmp .lzw_loop

.lzw_done:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; Reads next [gif_cs]-bit code from GIF sub-blocks -> EAX, CF=1
gif_get_code:
    push ebx
    push ecx
    push edx
    push esi
.fill:
    mov ecx, [gif_bit_cnt]
    cmp ecx, [gif_cs]
    jae .extract
    cmp dword [gif_blk_rem], 0
    jne .rd_b
    mov esi, [gif_ptr]
    cmp esi, [gif_end]
    jae .eof
    movzx eax, byte [esi]
    inc esi
    mov [gif_ptr], esi
    test eax, eax
    jz .eof
    mov [gif_blk_rem], eax
.rd_b:
    mov esi, [gif_ptr]
    cmp esi, [gif_end]
    jae .eof
    movzx eax, byte [esi]
    inc esi
    mov [gif_ptr], esi
    dec dword [gif_blk_rem]
    mov ecx, [gif_bit_cnt]
    shl eax, cl
    or [gif_bit_buf], eax
    add dword [gif_bit_cnt], 8
    jmp .fill
.extract:
    mov ecx, [gif_cs]
    mov ebx, 1
    shl ebx, cl
    dec ebx
    mov eax, [gif_bit_buf]
    and eax, ebx
    shr dword [gif_bit_buf], cl
    sub dword [gif_bit_cnt], ecx
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.eof:
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; Emits palette index AL to (gif_px_x, gif_px_y) and advances cursor
gif_emit_idx:
    pushad
    movzx eax, al
    mov edx, 0xFF000000                 ; transparent default
    cmp byte [gif_has_trans], 1
    jne .opaque
    cmp al, [gif_trans_idx]
    je .plot
.opaque:
    cmp eax, [gif_pal_cnt]
    jae .plot
    mov edx, [gif_pal + eax*4]
.plot:
    mov eax, [gif_px_x]
    mov ebx, [gif_px_y]
    cmp ebx, [gif_h]
    jae .done
    call img_plot_src_px
    inc dword [gif_px_x]
    mov eax, [gif_px_x]
    cmp eax, [gif_w]
    jb .done
    mov dword [gif_px_x], 0
    cmp byte [gif_interlace], 1
    je .il_step
    inc dword [gif_px_y]
    jmp .done
.il_step:
    mov eax, [gif_il_pass]
    mov ebx, [gif_px_y]
    cmp eax, 0
    jne .p1
    add ebx, 8
    mov [gif_px_y], ebx
    cmp ebx, [gif_h]
    jb .done
    mov dword [gif_il_pass], 1
    mov dword [gif_px_y], 4
    jmp .done
.p1:
    cmp eax, 1
    jne .p2
    add ebx, 8
    mov [gif_px_y], ebx
    cmp ebx, [gif_h]
    jb .done
    mov dword [gif_il_pass], 2
    mov dword [gif_px_y], 2
    jmp .done
.p2:
    cmp eax, 2
    jne .p3
    add ebx, 4
    mov [gif_px_y], ebx
    cmp ebx, [gif_h]
    jb .done
    mov dword [gif_il_pass], 3
    mov dword [gif_px_y], 1
    jmp .done
.p3:
    add dword [gif_px_y], 2
.done:
    popad
    ret

; ============================================================================
; 2. Uncompressed BMP Decoder (24-bit, 32-bit, 8-bit paletted)
; ============================================================================
img_decode_bmp:
    pushad
    cmp ecx, 54
    jb .fail
    mov [bmp_base], esi
    mov eax, [esi + 10]                 ; bfOffBits
    mov [bmp_off], eax
    mov eax, [esi + 18]                 ; biWidth
    mov ebx, [esi + 22]                 ; biHeight (negative = top-down)
    movzx edx, word [esi + 28]          ; biBitCount
    mov [bmp_bpp], edx
    cmp dword [esi + 30], 0             ; must be BI_RGB uncompressed
    jne .fail
    cmp edx, 24
    je .bpp_ok
    cmp edx, 32
    je .bpp_ok
    cmp edx, 8
    je .bpp_ok
    jmp .fail
.bpp_ok:
    mov byte [bmp_topdown], 0
    test ebx, ebx
    jns .h_pos
    neg ebx
    mov byte [bmp_topdown], 1
.h_pos:
    test eax, eax
    jz .fail
    test ebx, ebx
    jz .fail
    mov [bmp_w], eax
    mov [bmp_h], ebx
    call img_calc_scale
    mov edi, [img_cur_slot]
    mov eax, [img_dst_w]
    mov [edi + IS_W], eax
    mov eax, [img_dst_h]
    mov [edi + IS_H], eax

    ; Row stride padded to 4 bytes
    mov eax, [bmp_w]
    mov ecx, [bmp_bpp]
    shr ecx, 3
    imul eax, ecx
    add eax, 3
    and eax, ~3
    mov [bmp_stride], eax

    ; Decode rows
    xor ebp, ebp                        ; y = 0..h-1
.ry:
    cmp ebp, [bmp_h]
    jae .ok
    mov eax, ebp
    cmp byte [bmp_topdown], 1
    je .sr_ok
    mov eax, [bmp_h]
    dec eax
    sub eax, ebp
.sr_ok:
    imul eax, [bmp_stride]
    add eax, [bmp_base]
    add eax, [bmp_off]
    mov esi, eax
    xor ecx, ecx                        ; x = 0..w-1
.rx:
    cmp ecx, [bmp_w]
    jae .ny
    cmp dword [bmp_bpp], 24
    je .p24
    cmp dword [bmp_bpp], 32
    je .p32
    ; 8-bit paletted (palette at bmp_base + 54, BGRA)
    movzx eax, byte [esi + ecx]
    mov ebx, [bmp_base]
    mov edx, [ebx + 54 + eax*4]
    and edx, 0x00FFFFFF
    jmp .pl
.p24:
    lea eax, [ecx + ecx*2]
    movzx edx, byte [esi + eax + 2]
    shl edx, 16
    movzx ebx, byte [esi + eax + 1]
    shl ebx, 8
    or edx, ebx
    movzx ebx, byte [esi + eax + 0]
    or edx, ebx
    jmp .pl
.p32:
    mov edx, [esi + ecx*4]
    and edx, 0x00FFFFFF
.pl:
    mov eax, ecx
    mov ebx, ebp
    call img_plot_src_px
    inc ecx
    jmp .rx
.ny:
    inc ebp
    jmp .ry
.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ============================================================================
; 3. Baseline PNG Decoder + Full RFC 1951 Inflate
; ============================================================================
img_decode_png:
    pushad
    lea eax, [esi + ecx]
    mov [png_end], eax
    add esi, 8                          ; skip 8-byte PNG signature
    mov dword [png_idat_len], 0
    mov dword [png_pal_cnt], 0
    mov byte [png_got_ihdr], 0

.chunks:
    lea eax, [esi + 12]
    cmp eax, [png_end]
    ja .inflate_go
    ; Big-endian length + 4-char type
    mov ecx, [esi + 0]
    bswap ecx
    mov edx, [esi + 4]
    add esi, 8
    lea eax, [esi + ecx + 4]
    cmp eax, [png_end]
    ja .fail

    cmp edx, "IHDR"
    jne .chk_plte
    cmp ecx, 13
    jb .fail
    mov eax, [esi + 0]
    bswap eax
    mov [png_w], eax
    mov eax, [esi + 4]
    bswap eax
    mov [png_h], eax
    cmp byte [esi + 8], 8               ; bit depth 8 only
    jne .fail
    mov al, [esi + 9]                   ; color type 0,2,3,4,6
    mov [png_ctype], al
    cmp byte [esi + 12], 0              ; non-interlaced only
    jne .fail
    mov byte [png_got_ihdr], 1
    jmp .next_c

.chk_plte:
    cmp edx, "PLTE"
    jne .chk_idat
    mov eax, ecx
    xor edx, edx
    mov ebx, 3
    div ebx
    cmp eax, 256
    jbe .pl_ok
    mov eax, 256
.pl_ok:
    mov [png_pal_cnt], eax
    push esi
    push ecx
    mov edi, gif_pal
    mov ecx, eax
.pl_l:
    movzx ebx, byte [esi + 0]
    shl ebx, 16
    movzx eax, byte [esi + 1]
    shl eax, 8
    or ebx, eax
    movzx eax, byte [esi + 2]
    or ebx, eax
    mov [edi], ebx
    add esi, 3
    add edi, 4
    dec ecx
    jnz .pl_l
    pop ecx
    pop esi
    jmp .next_c

.chk_idat:
    cmp edx, "IDAT"
    jne .chk_iend
    mov eax, [png_idat_len]
    lea ebx, [eax + ecx]
    cmp ebx, 130000
    ja .fail
    push esi
    push ecx
    lea edi, [PNG_IDAT_PTR + eax]
    rep movsb
    pop ecx
    pop esi
    mov [png_idat_len], ebx
    jmp .next_c

.chk_iend:
    cmp edx, "IEND"
    je .inflate_go

.next_c:
    lea esi, [esi + ecx + 4]            ; skip data + CRC
    jmp .chunks

.inflate_go:
    cmp byte [png_got_ihdr], 1
    jne .fail
    cmp dword [png_idat_len], 6
    jb .fail

    ; Skip 2-byte zlib header (CMF + FLG)
    mov esi, PNG_IDAT_PTR + 2
    mov ecx, [png_idat_len]
    sub ecx, 6                          ; skip 2B header + 4B adler32
    mov edi, PNG_OUT_PTR
    mov edx, 130000
    call img_inflate
    jnc .fail

    ; Determine bytes per pixel (bpp_by)
    mov al, [png_ctype]
    mov ecx, 1
    cmp al, 0
    je .bpp_d
    cmp al, 3
    je .bpp_d
    mov ecx, 2
    cmp al, 4
    je .bpp_d
    mov ecx, 3
    cmp al, 2
    je .bpp_d
    mov ecx, 4
    cmp al, 6
    je .bpp_d
    jmp .fail
.bpp_d:
    mov [png_bpp], ecx
    mov eax, [png_w]
    imul eax, ecx
    mov [png_stride], eax

    mov eax, [png_w]
    mov ebx, [png_h]
    call img_calc_scale
    mov edi, [img_cur_slot]
    mov eax, [img_dst_w]
    mov [edi + IS_W], eax
    mov eax, [img_dst_h]
    mov [edi + IS_H], eax

    ; Unfilter scanlines in-place inside PNG_OUT_PTR and emit ARGB pixels
    mov esi, PNG_OUT_PTR
    xor ebp, ebp                        ; row y = 0..h-1
.uf_row:
    cmp ebp, [png_h]
    jae .ok
    movzx edx, byte [esi]               ; filter byte 0..4
    inc esi
    mov [png_row_ptr], esi
    mov ecx, [png_stride]
    xor eax, eax                        ; byte index i
.uf_b:
    cmp eax, ecx
    jae .uf_emit
    movzx ebx, byte [esi + eax]         ; x
    cmp edx, 0
    je .uf_done_b
    ; Compute left (a), up (b), up-left (c)
    push edx
    xor edi, edi                        ; a = 0
    cmp eax, [png_bpp]
    jb .a_ok
    push eax
    sub eax, [png_bpp]
    movzx edi, byte [esi + eax]
    pop eax
.a_ok:
    mov [png_fa], edi
    mov dword [png_fb], 0
    mov dword [png_fc], 0
    test ebp, ebp
    jz .bc_ok
    push esi
    sub esi, [png_stride]
    dec esi                             ; previous row (skip filter byte)
    movzx edi, byte [esi + eax]
    mov [png_fb], edi
    cmp eax, [png_bpp]
    jb .c_ok
    push eax
    sub eax, [png_bpp]
    movzx edi, byte [esi + eax]
    mov [png_fc], edi
    pop eax
.c_ok:
    pop esi
.bc_ok:
    pop edx
    cmp edx, 1
    je .f_sub
    cmp edx, 2
    je .f_up
    cmp edx, 3
    je .f_avg
    ; Paeth predictor
    push eax
    push ebx
    mov eax, [png_fa]
    add eax, [png_fb]
    sub eax, [png_fc]                   ; p
    mov ecx, eax
    sub ecx, [png_fa]
    jns .pa1
    neg ecx
.pa1:
    mov edi, eax
    sub edi, [png_fb]
    jns .pb1
    neg edi
.pb1:
    sub eax, [png_fc]
    jns .pc1
    neg eax
.pc1:
    cmp ecx, edi
    jg .p_bc
    cmp ecx, eax
    jg .p_c
    mov ebx, [png_fa]
    jmp .p_add
.p_bc:
    cmp edi, eax
    jg .p_c
    mov ebx, [png_fb]
    jmp .p_add
.p_c:
    mov ebx, [png_fc]
.p_add:
    mov ecx, ebx
    pop ebx
    pop eax
    add ebx, ecx
    mov ecx, [png_stride]
    jmp .uf_st
.f_sub:
    add ebx, [png_fa]
    jmp .uf_st
.f_up:
    add ebx, [png_fb]
    jmp .uf_st
.f_avg:
    mov edi, [png_fa]
    add edi, [png_fb]
    shr edi, 1
    add ebx, edi
.uf_st:
    mov [esi + eax], bl
.uf_done_b:
    inc eax
    jmp .uf_b

.uf_emit:
    ; Convert unfiltered row -> ARGB pixels
    xor ecx, ecx
.em_x:
    cmp ecx, [png_w]
    jae .uf_next
    mov al, [png_ctype]
    cmp al, 6                           ; RGBA
    je .ct6
    cmp al, 2                           ; RGB
    je .ct2
    cmp al, 3                           ; PLTE
    je .ct3
    cmp al, 4                           ; Gray+Alpha
    je .ct4
    ; ct0: Gray
    movzx eax, byte [esi + ecx]
    mov edx, eax
    shl edx, 8
    or edx, eax
    shl edx, 8
    or edx, eax
    jmp .em_plot
.ct3:
    movzx eax, byte [esi + ecx]
    mov edx, [gif_pal + eax*4]
    jmp .em_plot
.ct4:
    movzx eax, byte [esi + ecx*2 + 1]   ; alpha
    cmp eax, 128
    jb .em_tr
    movzx eax, byte [esi + ecx*2 + 0]
    mov edx, eax
    shl edx, 8
    or edx, eax
    shl edx, 8
    or edx, eax
    jmp .em_plot
.ct2:
    lea eax, [ecx + ecx*2]
    movzx edx, byte [esi + eax + 0]
    shl edx, 16
    movzx ebx, byte [esi + eax + 1]
    shl ebx, 8
    or edx, ebx
    movzx ebx, byte [esi + eax + 2]
    or edx, ebx
    jmp .em_plot
.ct6:
    movzx eax, byte [esi + ecx*4 + 3]   ; alpha
    cmp eax, 128
    jb .em_tr
    movzx edx, byte [esi + ecx*4 + 0]
    shl edx, 16
    movzx ebx, byte [esi + ecx*4 + 1]
    shl ebx, 8
    or edx, ebx
    movzx ebx, byte [esi + ecx*4 + 2]
    or edx, ebx
    jmp .em_plot
.em_tr:
    mov edx, 0xFF000000
.em_plot:
    mov eax, ecx
    mov ebx, ebp
    call img_plot_src_px
    inc ecx
    jmp .em_x

.uf_next:
    add esi, [png_stride]
    inc ebp
    jmp .uf_row

.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ============================================================================
; 4. RFC 1951 Deflate Inflate (Stored + Fixed Huffman + Dynamic Huffman)
; ============================================================================
; img_inflate: ESI=src, ECX=src_len, EDI=dst, EDX=dst_max -> CF=1, EAX=out_len
img_inflate:
    pushad
    mov [inf_src], esi
    lea eax, [esi + ecx]
    mov [inf_src_end], eax
    mov [inf_dst], edi
    mov [inf_dst_start], edi
    lea eax, [edi + edx]
    mov [inf_dst_end], eax
    mov dword [inf_bb], 0
    mov dword [inf_bc], 0

.blk:
    mov ecx, 1
    call inf_bits
    mov [inf_bfinal], eax
    mov ecx, 2
    call inf_bits
    cmp eax, 0
    je .stored
    cmp eax, 1
    je .fixed
    cmp eax, 2
    je .dynamic
    jmp .fail

.stored:
    ; Align to byte boundary
    mov ecx, [inf_bc]
    and ecx, 7
    call inf_bits
    mov ecx, 16
    call inf_bits
    mov ebx, eax                        ; LEN
    mov ecx, 16
    call inf_bits                       ; NLEN (ignored)
    mov ecx, ebx
.st_cp:
    test ecx, ecx
    jz .blk_done
    mov edi, [inf_dst]
    cmp edi, [inf_dst_end]
    jae .fail
    mov esi, [inf_src]
    cmp esi, [inf_src_end]
    jae .fail
    mov al, [esi]
    mov [edi], al
    inc dword [inf_src]
    inc dword [inf_dst]
    dec ecx
    jmp .st_cp

.fixed:
    ; Build RFC 1951 fixed literal/length lengths (0..287)
    mov edi, inf_ll_lens
    mov ecx, 144
    mov al, 8
    rep stosb
    mov ecx, 112
    mov al, 9
    rep stosb
    mov ecx, 24
    mov al, 7
    rep stosb
    mov ecx, 8
    mov al, 8
    rep stosb
    ; Fixed distance lengths (0..31): all 5
    mov edi, inf_d_lens
    mov ecx, 32
    mov al, 5
    rep stosb
    mov dword [inf_hlit], 288
    mov dword [inf_hdist], 32
    jmp .build_trees

.dynamic:
    mov ecx, 5
    call inf_bits
    add eax, 257
    mov [inf_hlit], eax
    mov ecx, 5
    call inf_bits
    inc eax
    mov [inf_hdist], eax
    mov ecx, 4
    call inf_bits
    add eax, 4
    mov [inf_hclen], eax

    ; Clear code-length table (19 entries)
    mov edi, inf_cl_lens
    xor eax, eax
    mov ecx, 19
    rep stosb
    xor ebp, ebp
.cl_rd:
    cmp ebp, [inf_hclen]
    jae .cl_build
    mov ecx, 3
    call inf_bits
    movzx edx, byte [inf_cl_order + ebp]
    mov [inf_cl_lens + edx], al
    inc ebp
    jmp .cl_rd
.cl_build:
    mov esi, inf_cl_lens
    mov ecx, 19
    mov edi, inf_cl_codes
    call inf_build_canon

    ; Decode (hlit + hdist) code lengths
    mov eax, [inf_hlit]
    add eax, [inf_hdist]
    mov [inf_tot_lens], eax
    mov dword [inf_li], 0
.dl_loop:
    mov eax, [inf_li]
    cmp eax, [inf_tot_lens]
    jae .split_lens
    mov esi, inf_cl_lens
    mov edi, inf_cl_codes
    mov ecx, 19
    call inf_decode_sym
    jnc .fail
    cmp eax, 16
    jb .dl_lit
    je .dl_rep16
    cmp eax, 17
    je .dl_rep17
    ; 18: repeat 0 (11..138)
    mov ecx, 7
    call inf_bits
    add eax, 11
    xor bl, bl
    jmp .dl_fill
.dl_rep17:
    mov ecx, 3
    call inf_bits
    add eax, 3
    xor bl, bl
    jmp .dl_fill
.dl_rep16:
    mov ecx, 2
    call inf_bits
    add eax, 3
    mov edx, [inf_li]
    test edx, edx
    jz .fail
    mov bl, [inf_all_lens + edx - 1]
.dl_fill:
    mov ecx, eax
    mov edx, [inf_li]
.df_l:
    test ecx, ecx
    jz .dl_loop
    cmp edx, 320
    jae .fail
    mov [inf_all_lens + edx], bl
    inc edx
    mov [inf_li], edx
    dec ecx
    jmp .df_l
.dl_lit:
    mov edx, [inf_li]
    mov [inf_all_lens + edx], al
    inc dword [inf_li]
    jmp .dl_loop

.split_lens:
    mov esi, inf_all_lens
    mov edi, inf_ll_lens
    mov ecx, [inf_hlit]
    rep movsb
    mov esi, inf_all_lens
    add esi, [inf_hlit]
    mov edi, inf_d_lens
    mov ecx, [inf_hdist]
    rep movsb

.build_trees:
    mov esi, inf_ll_lens
    mov ecx, [inf_hlit]
    mov edi, inf_ll_codes
    call inf_build_canon
    mov esi, inf_d_lens
    mov ecx, [inf_hdist]
    mov edi, inf_d_codes
    call inf_build_canon

.sym_loop:
    mov esi, inf_ll_lens
    mov edi, inf_ll_codes
    mov ecx, [inf_hlit]
    call inf_decode_sym
    jnc .fail
    cmp eax, 256
    je .blk_done
    jb .emit_lit
    ; Length symbol 257..285
    sub eax, 257
    cmp eax, 29
    jae .fail
    movzx ebx, word [inf_len_base + eax*2]
    movzx ecx, byte [inf_len_ext + eax]
    test ecx, ecx
    jz .got_len
    call inf_bits
    add ebx, eax
.got_len:
    push ebx                            ; match length
    mov esi, inf_d_lens
    mov edi, inf_d_codes
    mov ecx, [inf_hdist]
    call inf_decode_sym
    pop ebx
    jnc .fail
    cmp eax, 30
    jae .fail
    movzx edx, word [inf_dist_base + eax*2]
    movzx ecx, byte [inf_dist_ext + eax]
    test ecx, ecx
    jz .got_dist
    call inf_bits
    add edx, eax
.got_dist:
    ; LZ77 copy: ebx bytes from (inf_dst - edx)
    mov ecx, ebx
.lz_cp:
    mov edi, [inf_dst]
    cmp edi, [inf_dst_end]
    jae .fail
    mov esi, edi
    sub esi, edx
    cmp esi, [inf_dst_start]
    jb .fail
    mov al, [esi]
    mov [edi], al
    inc dword [inf_dst]
    dec ecx
    jnz .lz_cp
    jmp .sym_loop

.emit_lit:
    mov edi, [inf_dst]
    cmp edi, [inf_dst_end]
    jae .fail
    mov [edi], al
    inc dword [inf_dst]
    jmp .sym_loop

.blk_done:
    cmp dword [inf_bfinal], 1
    jne .blk
    mov eax, [inf_dst]
    sub eax, [inf_dst_start]
    mov [inf_out_len], eax
    popad
    mov eax, [inf_out_len]
    stc
    ret
.fail:
    popad
    clc
    ret

; Reads ECX bits (LSB-first) -> EAX
inf_bits:
    push ecx
    push edx
    push esi
.f:
    cmp [inf_bc], ecx
    jae .e
    mov esi, [inf_src]
    cmp esi, [inf_src_end]
    jae .e
    movzx eax, byte [esi]
    inc dword [inf_src]
    push ecx
    mov ecx, [inf_bc]
    shl eax, cl
    or [inf_bb], eax
    add dword [inf_bc], 8
    pop ecx
    jmp .f
.e:
    mov edx, 1
    shl edx, cl
    dec edx
    mov eax, [inf_bb]
    and eax, edx
    shr dword [inf_bb], cl
    sub [inf_bc], ecx
    pop esi
    pop edx
    pop ecx
    ret

; Builds canonical MSB-first Huffman codes from lengths[ECX] at ESI -> codes[ECX] (dw) at EDI
inf_build_canon:
    pushad
    mov [hbc_lens], esi
    mov [hbc_codes], edi
    mov [hbc_n], ecx
    ; Zero bl_count[0..15]
    mov edi, hbc_cnt
    xor eax, eax
    mov ecx, 16
    rep stosw
    ; Count lengths
    mov esi, [hbc_lens]
    xor ecx, ecx
.cl:
    cmp ecx, [hbc_n]
    jae .nc
    movzx eax, byte [esi + ecx]
    test eax, eax
    jz .cl_n
    cmp eax, 15
    ja .cl_n
    inc word [hbc_cnt + eax*2]
.cl_n:
    inc ecx
    jmp .cl
.nc:
    ; next_code[bits] = (code + bl_count[bits-1]) << 1
    xor eax, eax
    mov ecx, 1
.ncl:
    cmp ecx, 16
    jae .assign
    movzx edx, word [hbc_cnt + (ecx-1)*2]
    add eax, edx
    shl eax, 1
    mov [hbc_next + ecx*2], ax
    inc ecx
    jmp .ncl
.assign:
    mov esi, [hbc_lens]
    mov edi, [hbc_codes]
    xor ecx, ecx
.al:
    cmp ecx, [hbc_n]
    jae .done
    movzx eax, byte [esi + ecx]
    test eax, eax
    jz .az
    movzx edx, word [hbc_next + eax*2]
    mov [edi + ecx*2], dx
    inc word [hbc_next + eax*2]
    jmp .an
.az:
    mov word [edi + ecx*2], 0
.an:
    inc ecx
    jmp .al
.done:
    popad
    ret

; Decodes one Huffman symbol using lengths[ECX] at ESI & codes[ECX] (dw) at EDI -> EAX, CF=1
inf_decode_sym:
    push ebx
    push ecx
    push edx
    push ebp
    mov [ids_lens], esi
    mov [ids_codes], edi
    mov [ids_n], ecx
    xor ebx, ebx                        ; accumulated MSB-first code
    mov ebp, 1                          ; bit length 1..15
.bl:
    cmp ebp, 15
    ja .fail
    mov ecx, 1
    call inf_bits
    shl ebx, 1
    or ebx, eax
    xor ecx, ecx                        ; symbol index
    mov esi, [ids_lens]
    mov edi, [ids_codes]
.sl:
    cmp ecx, [ids_n]
    jae .next_len
    movzx eax, byte [esi + ecx]
    cmp eax, ebp
    jne .sn
    movzx eax, word [edi + ecx*2]
    cmp eax, ebx
    je .found
.sn:
    inc ecx
    jmp .sl
.next_len:
    inc ebp
    jmp .bl
.found:
    mov eax, ecx
    pop ebp
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.fail:
    pop ebp
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; ============================================================================
; 5. Embedded Assets & Boot Self-Test (GIF + PNG + BMP)
; ============================================================================
%include "src/kernel/img_assets.inc"

img_selftest:
    pushad
    mov byte [img_selftest_ok], 0
    call img_cache_clear

    mov esi, str_ast_gif
    call img_cache_alloc
    jnc .done
    mov esi, asset_logo_gif
    mov ecx, asset_logo_gif_len
    call img_decode_into_slot
    jnc .done
    cmp dword [edi + IS_W], 24
    jne .done

    mov esi, str_ast_png
    call img_cache_alloc
    jnc .done
    mov esi, asset_badge_png
    mov ecx, asset_badge_png_len
    call img_decode_into_slot
    jnc .done
    cmp dword [edi + IS_W], 16
    jne .done

    mov esi, str_ast_bmp
    call img_cache_alloc
    jnc .done
    mov esi, asset_chip_bmp
    mov ecx, asset_chip_bmp_len
    call img_decode_into_slot
    jnc .done
    cmp dword [edi + IS_W], 16
    jne .done

    call img_cache_clear
    mov byte [img_selftest_ok], 1
.done:
    popad
    ret

; ============================================================================
; Image State & RFC 1951 Tables
; ============================================================================
img_selftest_ok:    db 0
img_cur_slot:       dd 0
img_scale:          dd 1
img_dst_w:          dd 0
img_dst_h:          dd 0
img_slots:          times (IMG_MAX_SLOTS * IMG_SLOT_SZ) db 0

str_ast_gif:        db "about:logo.gif", 0
str_ast_png:        db "about:badge.png", 0
str_ast_bmp:        db "about:chip.bmp", 0

gif_end:            dd 0
gif_ptr:            dd 0
gif_blk_rem:        dd 0
gif_bit_buf:        dd 0
gif_bit_cnt:        dd 0
gif_w:              dd 0
gif_h:              dd 0
gif_min_cs:         dd 0
gif_clear:          dd 0
gif_eoi:            dd 0
gif_next_code:      dd 0
gif_cs:             dd 0
gif_max_code:       dd 0
gif_old_code:       dd 0
gif_sp:             dd 0
gif_px_x:           dd 0
gif_px_y:           dd 0
gif_il_pass:        dd 0
gif_pal_cnt:        dd 0
gif_has_trans:      db 0
gif_trans_idx:      db 0
gif_interlace:      db 0
gif_first_ch:       db 0
gif_pal:            times 256 dd 0

bmp_base:           dd 0
bmp_off:            dd 0
bmp_w:              dd 0
bmp_h:              dd 0
bmp_bpp:            dd 0
bmp_stride:         dd 0
bmp_topdown:        db 0

png_end:            dd 0
png_idat_len:       dd 0
png_pal_cnt:        dd 0
png_w:              dd 0
png_h:              dd 0
png_bpp:            dd 0
png_stride:         dd 0
png_row_ptr:        dd 0
png_fa:             dd 0
png_fb:             dd 0
png_fc:             dd 0
png_ctype:          db 0
png_got_ihdr:       db 0

inf_src:            dd 0
inf_src_end:        dd 0
inf_dst:            dd 0
inf_dst_start:      dd 0
inf_dst_end:        dd 0
inf_out_len:        dd 0
inf_bb:             dd 0
inf_bc:             dd 0
inf_bfinal:         dd 0
inf_hlit:           dd 0
inf_hdist:          dd 0
inf_hclen:          dd 0
inf_tot_lens:       dd 0
inf_li:             dd 0
hbc_lens:           dd 0
hbc_codes:          dd 0
hbc_n:              dd 0
ids_lens:           dd 0
ids_codes:          dd 0
ids_n:              dd 0

hbc_cnt:            times 16 dw 0
hbc_next:           times 16 dw 0
inf_cl_lens:        times 19 db 0
inf_cl_codes:       times 19 dw 0
inf_all_lens:       times 320 db 0
inf_ll_lens:        times 288 db 0
inf_ll_codes:       times 288 dw 0
inf_d_lens:         times 32 db 0
inf_d_codes:        times 32 dw 0

inf_cl_order:       db 16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15
inf_len_base:       dw 3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258
inf_len_ext:        db 0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0
inf_dist_base:      dw 1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577
inf_dist_ext:       db 0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13
