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

IMG_MAX_SLOTS       equ 16
IMG_SLOT_PIX_SZ     equ 262144          ; 256 KB (max 65,536 pixels)
IMG_MAX_W           equ 320
IMG_MAX_H           equ 200
IMG_SLOT_SZ         equ 272             ; used(1), ok(1), pad(2), w(4), h(4), pix_ptr(4), url(256)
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
    mov ecx, 254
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
    ; Check "\xFF\xD8" (JPEG SOI)
    cmp word [esi], 0xD8FF
    je .do_jpg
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
    jmp .fail
.do_jpg:
    call img_decode_jpeg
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

; Compute integer downscale step for (EAX=src_w, EBX=src_h) so dst <= img_cap_w x img_cap_h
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
    cmp eax, [img_cap_w]
    ja .inc_s
    mov [img_dst_w], eax
    mov eax, [esp + 8]                  ; src_h
    xor edx, edx
    div ecx
    cmp eax, [img_cap_h]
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
    test eax, eax
    jz .next_c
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
    cmp [inf_bc], ecx
    jae .ib_sub_ok
    mov dword [inf_bc], 0
    jmp .ib_done
.ib_sub_ok:
    sub [inf_bc], ecx
.ib_done:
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
; 4. Pure-Assembly Baseline JPEG Decoder (ChaN TJpgDec / ITU-T T.81)
; ============================================================================
; Supports: SOF0 Baseline Sequential DCT, 8-bit precision, grayscale (1 comp)
;           or YCbCr (3 comp: 4:4:4, 4:2:2, 4:2:0), DQT (8/16-bit), DHT, DRI.
; Workspace inside IMG_WORK_BUF (0x00A00000):
;   +0x0000: jpg_qt[4][64] dwords    (1024 B)
;   +0x0400: jpg_huff[8][512]        (4096 B: mincode[17] dd, maxcode[17] dd, valptr[17] dd, huffval[256] db)
;   +0x1400: jpg_mcu[6][64] dwords   (1536 B: up to 4 Y + 1 Cb + 1 Cr)
;   +0x1A00: jpg_idct_tmp[64] dwords (256 B)
; ============================================================================
JPG_QT_PTR          equ (IMG_WORK_BUF + 0x0000)
JPG_HUFF_PTR        equ (IMG_WORK_BUF + 0x0400)
JPG_MCU_PTR         equ (IMG_WORK_BUF + 0x1400)
JPG_IDCT_TMP        equ (IMG_WORK_BUF + 0x1A00)

img_decode_jpeg:
    pushad
    lea eax, [esi + ecx]
    mov [jpg_end], eax
    mov [jpg_ptr], esi

    ; Reset JPEG state & clear workspace tables (0x1C00 bytes)
    mov edi, IMG_WORK_BUF
    xor eax, eax
    mov ecx, 0x1C00 / 4
    rep stosd
    mov dword [jpg_w], 0
    mov dword [jpg_h], 0
    mov dword [jpg_ncomp], 0
    mov dword [jpg_hmax], 1
    mov dword [jpg_vmax], 1
    mov dword [jpg_rst_int], 0
    mov dword [jpg_bb], 0
    mov dword [jpg_bc], 0
    mov byte [jpg_hit_marker], 0
    mov byte [jpg_got_sof], 0
    mov dword [jpg_dc_pred + 0], 0
    mov dword [jpg_dc_pred + 4], 0
    mov dword [jpg_dc_pred + 8], 0

    ; Verify SOI (FF D8)
    add esi, 2
    mov [jpg_ptr], esi

    ; Marker scan loop
.mk_loop:
    mov esi, [jpg_ptr]
    cmp esi, [jpg_end]
    jae .fail
    lodsb
    cmp al, 0xFF
    jne .mk_loop
.mk_ff:
    cmp esi, [jpg_end]
    jae .fail
    lodsb
    cmp al, 0xFF
    je .mk_ff                           ; skip 0xFF fill bytes
    cmp al, 0x00
    je .mk_loop
    cmp al, 0xD9                        ; EOI
    je .fail
    cmp al, 0xD8                        ; SOI
    je .mk_loop
    mov [jpg_ptr], esi

    ; Segment markers with 2-byte length
    cmp al, 0xDB                        ; DQT
    je .mk_dqt
    cmp al, 0xC0                        ; SOF0 (Baseline DCT)
    je .mk_sof0
    cmp al, 0xC2                        ; SOF2 (Progressive - unsupported)
    je .fail
    cmp al, 0xC4                        ; DHT
    je .mk_dht
    cmp al, 0xDD                        ; DRI
    je .mk_dri
    cmp al, 0xDA                        ; SOS (start of entropy scan)
    je .mk_sos
    ; Skip other marker segment (APP0..15, COM, etc.)
    call jpg_read_be16
    jnc .fail
    cmp eax, 2
    jb .fail
    sub eax, 2
    add [jpg_ptr], eax
    jmp .mk_loop

.mk_dqt:
    call jpg_read_be16
    jnc .fail
    cmp eax, 2
    jb .fail
    mov edx, [jpg_ptr]
    add edx, eax
    sub edx, 2                          ; segment end
    cmp edx, [jpg_end]
    ja .fail
    mov [jpg_seg_end], edx
.dqt_tbl:
    mov esi, [jpg_ptr]
    cmp esi, [jpg_seg_end]
    jae .mk_loop
    lodsb
    mov [jpg_ptr], esi
    mov bl, al
    shr bl, 4                           ; Pq (0=8-bit, 1=16-bit)
    and al, 0x03                        ; Tq (0..3)
    movzx eax, al
    shl eax, 8                          ; * 256 bytes (64 dwords)
    lea edi, [JPG_QT_PTR + eax]
    xor ecx, ecx
.dqt_val:
    cmp ecx, 64
    jae .dqt_tbl
    test bl, bl
    jnz .dqt_16
    mov esi, [jpg_ptr]
    cmp esi, [jpg_seg_end]
    jae .fail
    movzx eax, byte [esi]
    inc dword [jpg_ptr]
    jmp .dqt_st
.dqt_16:
    call jpg_read_be16
    jnc .fail
.dqt_st:
    mov [edi + ecx*4], eax
    inc ecx
    jmp .dqt_val

.mk_sof0:
    call jpg_read_be16
    jnc .fail
    cmp eax, 8
    jb .fail
    mov esi, [jpg_ptr]
    lea edx, [esi + eax - 2]
    cmp edx, [jpg_end]
    ja .fail
    mov [jpg_seg_end], edx
    ; Precision must be 8
    cmp byte [esi], 8
    jne .fail
    inc esi
    movzx eax, byte [esi]
    shl eax, 8
    movzx ebx, byte [esi + 1]
    or eax, ebx
    mov [jpg_h], eax
    add esi, 2
    movzx eax, byte [esi]
    shl eax, 8
    movzx ebx, byte [esi + 1]
    or eax, ebx
    mov [jpg_w], eax
    add esi, 2
    movzx ecx, byte [esi]
    inc esi
    mov [jpg_ncomp], ecx
    cmp ecx, 1
    je .sof_cok
    cmp ecx, 3
    jne .fail
.sof_cok:
    cmp dword [jpg_w], 0
    je .fail
    cmp dword [jpg_h], 0
    je .fail
    cmp dword [jpg_w], 4096
    ja .fail
    cmp dword [jpg_h], 4096
    ja .fail
    mov dword [jpg_hmax], 1
    mov dword [jpg_vmax], 1
    xor ebx, ebx
.sof_comp:
    cmp ebx, [jpg_ncomp]
    jae .sof_done
    mov al, [esi + 0]                   ; component ID
    mov [jpg_cid + ebx], al
    mov al, [esi + 1]                   ; (H << 4) | V
    mov dl, al
    shr dl, 4
    and al, 0x0F
    cmp dl, 1
    jb .fail
    cmp dl, 2
    ja .fail
    cmp al, 1
    jb .fail
    cmp al, 2
    ja .fail
    mov [jpg_hsamp + ebx], dl
    mov [jpg_vsamp + ebx], al
    movzx edx, dl
    cmp edx, [jpg_hmax]
    jbe .sh_ok
    mov [jpg_hmax], edx
.sh_ok:
    movzx eax, al
    cmp eax, [jpg_vmax]
    jbe .sv_ok
    mov [jpg_vmax], eax
.sv_ok:
    mov al, [esi + 2]                   ; QT selector
    and al, 0x03
    mov [jpg_qt_sel + ebx], al
    add esi, 3
    inc ebx
    jmp .sof_comp
.sof_done:
    mov eax, [jpg_seg_end]
    mov [jpg_ptr], eax
    ; Verify only Y can be subsampled (total blocks <= 6)
    cmp dword [jpg_ncomp], 3
    jne .sof_mcus
    cmp byte [jpg_hsamp + 1], 1
    jne .fail
    cmp byte [jpg_vsamp + 1], 1
    jne .fail
    cmp byte [jpg_hsamp + 2], 1
    jne .fail
    cmp byte [jpg_vsamp + 2], 1
    jne .fail
.sof_mcus:
    mov eax, [jpg_hmax]
    shl eax, 3
    mov [jpg_mcu_w], eax
    mov eax, [jpg_vmax]
    shl eax, 3
    mov [jpg_mcu_h], eax
    mov eax, [jpg_w]
    add eax, [jpg_mcu_w]
    dec eax
    xor edx, edx
    div dword [jpg_mcu_w]
    mov [jpg_mcus_x], eax
    mov eax, [jpg_h]
    add eax, [jpg_mcu_h]
    dec eax
    xor edx, edx
    div dword [jpg_mcu_h]
    mov [jpg_mcus_y], eax
    ; Compute auto-downscale factor <= 320x200
    mov eax, [jpg_w]
    mov ebx, [jpg_h]
    call img_calc_scale
    mov edi, [img_cur_slot]
    mov eax, [img_dst_w]
    mov [edi + IS_W], eax
    mov eax, [img_dst_h]
    mov [edi + IS_H], eax
    mov byte [jpg_got_sof], 1
    jmp .mk_loop

.mk_dht:
    call jpg_read_be16
    jnc .fail
    cmp eax, 2
    jb .fail
    mov edx, [jpg_ptr]
    add edx, eax
    sub edx, 2
    cmp edx, [jpg_end]
    ja .fail
    mov [jpg_seg_end], edx
.dht_tbl:
    mov esi, [jpg_ptr]
    cmp esi, [jpg_seg_end]
    jae .mk_loop
    lodsb
    mov [jpg_ptr], esi
    mov bl, al
    shr bl, 4                           ; Tc (0=DC, 1=AC)
    and al, 0x03                        ; Th (0..3)
    cmp bl, 1
    ja .fail
    movzx eax, al
    test bl, bl
    jz .dht_dc
    add eax, 4                          ; AC tables at index 4..7
.dht_dc:
    shl eax, 9                          ; * 512 bytes
    lea edi, [JPG_HUFF_PTR + eax]
    ; Save 16-byte BITS array on stack/var
    mov esi, [jpg_ptr]
    lea edx, [esi + 16]
    cmp edx, [jpg_seg_end]
    ja .fail
    push edi
    mov edi, jpg_bits
    mov ecx, 16
    rep movsb
    pop edi
    mov [jpg_ptr], esi

    ; Build ITU-T T.81 canonical mincode[1..16], maxcode[1..16], valptr[1..16]
    xor eax, eax                        ; code = 0
    xor edx, edx                        ; k = 0 (huffval index)
    mov ecx, 1                          ; bit length i = 1..16
.dht_bl:
    movzx ebx, byte [jpg_bits + ecx - 1]
    test ebx, ebx
    jz .dht_empty
    mov [edi + 136 + ecx*4], edx        ; valptr[i] = k
    mov [edi + 0 + ecx*4], eax          ; mincode[i] = code
    add eax, ebx
    dec eax
    mov [edi + 68 + ecx*4], eax         ; maxcode[i] = code + count - 1
    inc eax
    add edx, ebx
    jmp .dht_next
.dht_empty:
    mov dword [edi + 68 + ecx*4], -1    ; maxcode[i] = -1 (none)
.dht_next:
    shl eax, 1
    inc ecx
    cmp ecx, 16
    jbe .dht_bl

    ; Copy k huffval bytes (cap 256)
    cmp edx, 256
    ja .fail
    mov esi, [jpg_ptr]
    lea ecx, [esi + edx]
    cmp ecx, [jpg_seg_end]
    ja .fail
    push edi
    add edi, 204
    mov ecx, edx
    rep movsb
    pop edi
    mov [jpg_ptr], esi
    jmp .dht_tbl

.mk_dri:
    call jpg_read_be16
    jnc .fail
    cmp eax, 4
    jb .fail
    call jpg_read_be16
    jnc .fail
    mov [jpg_rst_int], eax
    jmp .mk_loop

.mk_sos:
    cmp byte [jpg_got_sof], 1
    jne .fail
    call jpg_read_be16
    jnc .fail
    mov esi, [jpg_ptr]
    lea edx, [esi + eax - 2]
    cmp edx, [jpg_end]
    ja .fail
    mov [jpg_seg_end], edx
    movzx ecx, byte [esi]               ; Ns
    inc esi
    xor ebx, ebx
.sos_c:
    cmp ebx, ecx
    jae .sos_done
    mov al, [esi + 0]                   ; Cs
    mov ah, [esi + 1]                   ; (Td << 4) | Ta
    add esi, 2
    ; Match component ID in jpg_cid[]
    xor edx, edx
.sos_m:
    cmp edx, [jpg_ncomp]
    jae .sos_nx
    cmp [jpg_cid + edx], al
    je .sos_set
    inc edx
    jmp .sos_m
.sos_set:
    push eax
    shr ah, 4
    and ah, 0x03
    mov [jpg_dc_tbl + edx], ah
    pop eax
    and ah, 0x03
    add ah, 4
    mov [jpg_ac_tbl + edx], ah
.sos_nx:
    inc ebx
    jmp .sos_c
.sos_done:
    mov eax, [jpg_seg_end]
    mov [jpg_ptr], eax

    ; Initialize entropy scan
    mov dword [jpg_bb], 0
    mov dword [jpg_bc], 0
    mov byte [jpg_hit_marker], 0
    mov eax, [jpg_rst_int]
    mov [jpg_rst_cnt], eax
    mov dword [jpg_dc_pred + 0], 0
    mov dword [jpg_dc_pred + 4], 0
    mov dword [jpg_dc_pred + 8], 0

    ; Clear output pixel buffer
    mov edi, [img_cur_slot]
    mov edi, [edi + IS_PIX]
    mov eax, [img_dst_w]
    imul eax, [img_dst_h]
    mov ecx, eax
    xor eax, eax
    rep stosd

    ; Decode MCU grid (my = 0..mcus_y-1, mx = 0..mcus_x-1)
    mov dword [jpg_my], 0
.mcu_y_l:
    mov eax, [jpg_my]
    cmp eax, [jpg_mcus_y]
    jae .done_ok
    mov dword [jpg_mx], 0
.mcu_x_l:
    mov eax, [jpg_mx]
    cmp eax, [jpg_mcus_x]
    jae .mcu_y_nx

    ; Handle DRI restart interval if enabled
    cmp dword [jpg_rst_int], 0
    je .no_rst
    cmp dword [jpg_rst_cnt], 0
    jne .dec_rst
    call jpg_handle_restart
    mov eax, [jpg_rst_int]
    mov [jpg_rst_cnt], eax
.dec_rst:
    dec dword [jpg_rst_cnt]
.no_rst:

    ; Decode Y blocks (hmax * vmax), then Cb, then Cr
    mov dword [jpg_blk_idx], 0
    mov eax, [jpg_hmax]
    imul eax, [jpg_vmax]
    mov [jpg_y_blks], eax
    xor ecx, ecx
.y_blk_l:
    cmp ecx, [jpg_y_blks]
    jae .cbcr_blks
    push ecx
    mov eax, ecx
    shl eax, 8                          ; * 256 bytes (64 dwords)
    lea edi, [JPG_MCU_PTR + eax]
    mov ebx, 0                          ; component 0 = Y
    call jpg_decode_block
    call jpg_idct_8x8
    pop ecx
    inc ecx
    jmp .y_blk_l

.cbcr_blks:
    cmp dword [jpg_ncomp], 3
    jne .emit_mcu
    ; Cb block -> slot 4
    lea edi, [JPG_MCU_PTR + 4*256]
    mov ebx, 1
    call jpg_decode_block
    call jpg_idct_8x8
    ; Cr block -> slot 5
    lea edi, [JPG_MCU_PTR + 5*256]
    mov ebx, 2
    call jpg_decode_block
    call jpg_idct_8x8

.emit_mcu:
    call jpg_emit_mcu_pixels
    inc dword [jpg_mx]
    jmp .mcu_x_l
.mcu_y_nx:
    inc dword [jpg_my]
    jmp .mcu_y_l

.done_ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; Read big-endian 16-bit word from [jpg_ptr] -> EAX, CF=1
jpg_read_be16:
    push esi
    mov esi, [jpg_ptr]
    lea eax, [esi + 2]
    cmp eax, [jpg_end]
    ja .bad
    movzx eax, byte [esi]
    shl eax, 8
    movzx esi, byte [esi + 1]
    or eax, esi
    add dword [jpg_ptr], 2
    pop esi
    stc
    ret
.bad:
    pop esi
    clc
    ret

; Fetch 1 MSB-first bit from entropy stream -> EAX (0 or 1)
jpg_get_bit:
    cmp dword [jpg_bc], 0
    jne .have
    push esi
    cmp byte [jpg_hit_marker], 1
    je .feed_zero
    mov esi, [jpg_ptr]
    cmp esi, [jpg_end]
    jae .feed_zero
    movzx eax, byte [esi]
    inc esi
    cmp al, 0xFF
    jne .store_b
    cmp esi, [jpg_end]
    jae .mark_hit
    cmp byte [esi], 0x00
    je .unstuff
    ; Hit a marker (e.g. RSTn or EOI): back up to 0xFF
    dec esi
.mark_hit:
    mov byte [jpg_hit_marker], 1
    mov [jpg_ptr], esi
.feed_zero:
    pop esi
    xor eax, eax
    mov dword [jpg_bb], 0
    mov dword [jpg_bc], 7
    ret
.unstuff:
    inc esi                             ; skip stuffed 0x00
.store_b:
    mov [jpg_ptr], esi
    mov [jpg_bb], eax
    mov dword [jpg_bc], 8
    pop esi
.have:
    dec dword [jpg_bc]
    mov eax, [jpg_bb]
    push ecx
    mov ecx, [jpg_bc]
    shr eax, cl
    and eax, 1
    pop ecx
    ret

; Fetch ECX bits (0..16) MSB-first -> EAX
jpg_get_bits:
    push ebx
    push ecx
    xor ebx, ebx
    test ecx, ecx
    jz .done
.l:
    call jpg_get_bit
    shl ebx, 1
    or ebx, eax
    dec ecx
    jnz .l
.done:
    mov eax, ebx
    pop ecx
    pop ebx
    ret

; Canonical ITU-T T.81 Huffman decode from table EDI -> EAX (symbol byte 0..255)
jpg_huff_decode:
    push ebx
    push ecx
    push edx
    xor ebx, ebx                        ; code = 0
    mov ecx, 1                          ; len = 1..16
.l:
    call jpg_get_bit
    shl ebx, 1
    or ebx, eax
    mov edx, [edi + 68 + ecx*4]         ; maxcode[len]
    cmp edx, -1
    je .nx
    cmp ebx, edx
    jg .nx
    sub ebx, [edi + 0 + ecx*4]          ; code - mincode[len]
    add ebx, [edi + 136 + ecx*4]        ; + valptr[len]
    movzx eax, byte [edi + 204 + ebx]   ; huffval[...]
    pop edx
    pop ecx
    pop ebx
    ret
.nx:
    inc ecx
    cmp ecx, 16
    jbe .l
    xor eax, eax
    pop edx
    pop ecx
    pop ebx
    ret

; ITU-T T.81 EXTEND(value=EAX, nbits=ECX) -> signed EAX
jpg_extend:
    test ecx, ecx
    jz .z
    push edx
    mov edx, 1
    push ecx
    dec ecx
    shl edx, cl
    pop ecx
    cmp eax, edx
    jge .pos
    shl edx, 1
    dec edx
    sub eax, edx
.pos:
    pop edx
.z:
    ret

; Handle DRI restart marker (align to FF D0..D7, reset bit buffer & DC predictors)
jpg_handle_restart:
    pushad
    mov esi, [jpg_ptr]
.scan:
    cmp esi, [jpg_end]
    jae .rst_d
    lodsb
    cmp al, 0xFF
    jne .scan
    cmp esi, [jpg_end]
    jae .rst_d
    mov al, [esi]
    cmp al, 0xD0
    jb .scan
    cmp al, 0xD7
    ja .scan
    inc esi
.rst_d:
    mov [jpg_ptr], esi
    mov dword [jpg_bb], 0
    mov dword [jpg_bc], 0
    mov byte [jpg_hit_marker], 0
    mov dword [jpg_dc_pred + 0], 0
    mov dword [jpg_dc_pred + 4], 0
    mov dword [jpg_dc_pred + 8], 0
    popad
    ret

; Decode 1 dequantized 8x8 block: EBX=component (0..2), EDI=block ptr (64 dwords)
jpg_decode_block:
    pushad
    mov [jpg_cur_blk], edi
    mov [jpg_cur_comp], ebx
    ; Zero block
    xor eax, eax
    mov ecx, 64
    rep stosd

    ; Quantization table ptr for this component
    movzx eax, byte [jpg_qt_sel + ebx]
    shl eax, 8
    lea ebp, [JPG_QT_PTR + eax]

    ; DC coefficient
    movzx eax, byte [jpg_dc_tbl + ebx]
    shl eax, 9
    lea edi, [JPG_HUFF_PTR + eax]
    call jpg_huff_decode
    mov ecx, eax
    and ecx, 0x0F
    call jpg_get_bits
    call jpg_extend
    add [jpg_dc_pred + ebx*4], eax
    mov eax, [jpg_dc_pred + ebx*4]
    imul eax, [ebp + 0]
    mov esi, [jpg_cur_blk]
    mov [esi + 0], eax

    ; AC coefficients k = 1..63
    movzx eax, byte [jpg_ac_tbl + ebx]
    shl eax, 9
    lea edi, [JPG_HUFF_PTR + eax]
    mov edx, 1                          ; k
.ac_l:
    cmp edx, 64
    jae .done
    call jpg_huff_decode                ; AL = rs
    test al, al
    jz .done                            ; 0x00 = EOB
    cmp al, 0xF0
    jne .ac_nz
    add edx, 16                         ; ZRL (16 zeros)
    jmp .ac_l
.ac_nz:
    movzx ecx, al
    shr ecx, 4                          ; run of zeros
    add edx, ecx
    cmp edx, 64
    jae .done
    movzx ecx, al
    and ecx, 0x0F                       ; size
    call jpg_get_bits
    call jpg_extend
    imul eax, [ebp + edx*4]             ; dequantize
    movzx ecx, byte [jpg_zigzag + edx]
    mov esi, [jpg_cur_blk]
    mov [esi + ecx*4], eax
    inc edx
    jmp .ac_l
.done:
    popad
    ret

; Exact separable integer 8x8 IDCT in-place on block EDI (64 dwords)
; Pass 1 (rows): tmp[y*8+x] = (sum_u blk[y*8+u] * cos[u*8+x] + 512) >> 10
; Pass 2 (cols): out[y*8+x] = (sum_v tmp[v*8+x] * cos[v*8+y] + 8192) >> 14
jpg_idct_8x8:
    pushad
    mov [jpg_cur_blk], edi
    ; Pass 1: rows
    xor ebp, ebp                        ; y = 0..7
.p1_y:
    xor ebx, ebx                        ; x = 0..7
.p1_x:
    xor eax, eax                        ; sum
    xor ecx, ecx                        ; u = 0..7
.p1_u:
    mov edx, ebp
    shl edx, 3
    add edx, ecx                        ; y*8 + u
    mov esi, [edi + edx*4]              ; blk[y*8+u]
    test esi, esi
    jz .p1_sk
    mov edx, ecx
    shl edx, 3
    add edx, ebx                        ; u*8 + x
    movsx edx, word [jpg_idct_cos + edx*2]
    imul esi, edx
    add eax, esi
.p1_sk:
    inc ecx
    cmp ecx, 8
    jb .p1_u
    add eax, 512
    sar eax, 10
    mov edx, ebp
    shl edx, 3
    add edx, ebx
    mov [JPG_IDCT_TMP + edx*4], eax
    inc ebx
    cmp ebx, 8
    jb .p1_x
    inc ebp
    cmp ebp, 8
    jb .p1_y

    ; Pass 2: cols
    xor ebx, ebx                        ; x = 0..7
.p2_x:
    xor ebp, ebp                        ; y = 0..7
.p2_y:
    xor eax, eax                        ; sum
    xor ecx, ecx                        ; v = 0..7
.p2_v:
    mov edx, ecx
    shl edx, 3
    add edx, ebx                        ; v*8 + x
    mov esi, [JPG_IDCT_TMP + edx*4]
    test esi, esi
    jz .p2_sk
    mov edx, ecx
    shl edx, 3
    add edx, ebp                        ; v*8 + y
    movsx edx, word [jpg_idct_cos + edx*2]
    imul esi, edx
    add eax, esi
.p2_sk:
    inc ecx
    cmp ecx, 8
    jb .p2_v
    add eax, 8192
    sar eax, 14
    mov edx, ebp
    shl edx, 3
    add edx, ebx
    mov [edi + edx*4], eax
    inc ebp
    cmp ebp, 8
    jb .p2_y
    inc ebx
    cmp ebx, 8
    jb .p2_x
    popad
    ret

; Convert current decoded MCU in JPG_MCU_PTR -> scaled ARGB output pixels
jpg_emit_mcu_pixels:
    pushad
    mov edi, [img_cur_slot]
    mov edi, [edi + IS_PIX]
    mov [jpg_pix_base], edi

    xor ebp, ebp                        ; ly = 0..mcu_h-1
.ly_l:
    cmp ebp, [jpg_mcu_h]
    jae .done
    mov eax, [jpg_my]
    imul eax, [jpg_mcu_h]
    add eax, ebp                        ; py
    cmp eax, [jpg_h]
    jae .done
    mov [jpg_py], eax
    ; Check vertical scale step
    xor edx, edx
    div dword [img_scale]
    test edx, edx
    jnz .ly_nx
    mov [jpg_dy], eax

    xor ebx, ebx                        ; lx = 0..mcu_w-1
.lx_l:
    cmp ebx, [jpg_mcu_w]
    jae .ly_nx
    mov eax, [jpg_mx]
    imul eax, [jpg_mcu_w]
    add eax, ebx                        ; px
    cmp eax, [jpg_w]
    jae .ly_nx
    ; Check horizontal scale step
    xor edx, edx
    div dword [img_scale]
    test edx, edx
    jnz .lx_nx
    mov [jpg_dx], eax

    ; Sample Y from sub-block ((ly>>3)*hmax + (lx>>3)) at (ly&7, lx&7)
    mov eax, ebp
    shr eax, 3
    imul eax, [jpg_hmax]
    mov edx, ebx
    shr edx, 3
    add eax, edx
    shl eax, 8
    lea esi, [JPG_MCU_PTR + eax]
    mov eax, ebp
    and eax, 7
    shl eax, 3
    mov edx, ebx
    and edx, 7
    add eax, edx
    mov eax, [esi + eax*4]
    add eax, 128
    call jpg_clamp8
    mov [jpg_yv], eax

    cmp dword [jpg_ncomp], 1
    jne .color_ycbcr
    mov edx, eax
    shl edx, 16
    mov ecx, eax
    shl ecx, 8
    or eax, edx
    or eax, ecx
    jmp .store_px

.color_ycbcr:
    ; Sample Cb/Cr at (lx >> (hmax-1), ly >> (vmax-1))
    mov eax, ebp
    mov ecx, [jpg_vmax]
    dec ecx
    shr eax, cl
    shl eax, 3
    mov edx, ebx
    mov ecx, [jpg_hmax]
    dec ecx
    shr edx, cl
    add eax, edx
    mov esi, [JPG_MCU_PTR + 4*256 + eax*4] ; Cb (signed)
    mov edi, [JPG_MCU_PTR + 5*256 + eax*4] ; Cr (signed)
    mov [jpg_cb], esi
    mov [jpg_cr], edi

    ; R = clamp(Y + ((cr*359 + 128) >> 8))
    mov eax, edi
    imul eax, 359
    add eax, 128
    sar eax, 8
    add eax, [jpg_yv]
    call jpg_clamp8
    mov [jpg_rv], eax

    ; G = clamp(Y - ((cb*88 + cr*183 + 128) >> 8))
    mov eax, [jpg_cb]
    imul eax, 88
    mov edx, [jpg_cr]
    imul edx, 183
    add eax, edx
    add eax, 128
    sar eax, 8
    mov edx, [jpg_yv]
    sub edx, eax
    mov eax, edx
    call jpg_clamp8
    mov [jpg_gv], eax

    ; B = clamp(Y + ((cb*454 + 128) >> 8))
    mov eax, [jpg_cb]
    imul eax, 454
    add eax, 128
    sar eax, 8
    add eax, [jpg_yv]
    call jpg_clamp8
    mov edx, [jpg_rv]
    shl edx, 16
    mov ecx, [jpg_gv]
    shl ecx, 8
    or eax, edx
    or eax, ecx

.store_px:
    mov edx, [jpg_dx]
    cmp edx, [img_dst_w]
    jae .lx_nx
    mov ecx, [jpg_dy]
    cmp ecx, [img_dst_h]
    jae .ly_nx
    imul ecx, [img_dst_w]
    add ecx, edx
    mov edi, [jpg_pix_base]
    mov [edi + ecx*4], eax

.lx_nx:
    inc ebx
    jmp .lx_l
.ly_nx:
    inc ebp
    jmp .ly_l
.done:
    popad
    ret

jpg_clamp8:
    test eax, eax
    jns .hi
    xor eax, eax
    ret
.hi:
    cmp eax, 255
    jbe .ok
    mov eax, 255
.ok:
    ret

; ============================================================================
; 5. Embedded Assets & Boot Self-Test (GIF + PNG + BMP + JPEG)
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

    mov esi, str_ast_jpg
    call img_cache_alloc
    jnc .done
    mov esi, asset_photo_jpg
    mov ecx, asset_photo_jpg_len
    call img_decode_into_slot
    jnc .done
    cmp dword [edi + IS_W], 48
    jne .done
    cmp dword [edi + IS_H], 32
    jne .done

    call img_cache_clear
    mov byte [img_selftest_ok], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; img_decode_jpeg_to_buf: decode Baseline JPEG straight into caller ARGB buffer
;   Input:  ESI=jpg_bytes, ECX=jpg_len, EDI=dst_argb, EAX=max_w, EBX=max_h
;   Output: CF=1 on OK, EAX=out_w, EBX=out_h
; ----------------------------------------------------------------------------
img_decode_jpeg_to_buf:
    pushad
    mov [img_tmp_slot + IS_PIX], edi
    mov dword [img_tmp_slot + IS_W], 0
    mov dword [img_tmp_slot + IS_H], 0
    mov byte [img_tmp_slot + IS_USED], 1
    mov byte [img_tmp_slot + IS_OK], 0
    mov dword [img_cur_slot], img_tmp_slot
    mov [img_cap_w], eax
    mov [img_cap_h], ebx
    call img_decode_jpeg
    mov dword [img_cap_w], IMG_MAX_W
    mov dword [img_cap_h], IMG_MAX_H
    jnc .fail
    mov byte [img_tmp_slot + IS_OK], 1
    popad
    mov eax, [img_tmp_slot + IS_W]
    mov ebx, [img_tmp_slot + IS_H]
    stc
    ret
.fail:
    popad
    xor eax, eax
    xor ebx, ebx
    clc
    ret

; ----------------------------------------------------------------------------
; img_gunzip: RFC 1952 gzip decompressor using img_inflate
;   Input:  ESI=src, ECX=src_len, EDI=dst, EDX=dst_max
;   Output: CF=1 on OK, EAX=out_len
; ----------------------------------------------------------------------------
img_gunzip:
    pushad
    cmp ecx, 18                         ; 10B hdr + 8B trailer minimum
    jb .fail
    cmp byte [esi + 0], 0x1F
    jne .fail
    cmp byte [esi + 1], 0x8B
    jne .fail
    cmp byte [esi + 2], 0x08            ; DEFLATE method
    jne .fail
    mov bl, [esi + 3]                   ; FLG byte
    lea ebp, [esi + ecx - 8]            ; end of compressed stream (before CRC32+ISIZE)
    add esi, 10                         ; skip fixed 10B header
    cmp esi, ebp
    jae .fail

    ; FEXTRA (0x04)
    test bl, 0x04
    jz .chk_fname
    lea eax, [esi + 2]
    cmp eax, ebp
    ja .fail
    movzx eax, word [esi]
    add esi, 2
    add esi, eax
    cmp esi, ebp
    jae .fail

.chk_fname:
    ; FNAME (0x08): NUL-terminated string
    test bl, 0x08
    jz .chk_fcomment
.fn_l:
    cmp esi, ebp
    jae .fail
    lodsb
    test al, al
    jnz .fn_l

.chk_fcomment:
    ; FCOMMENT (0x10): NUL-terminated string
    test bl, 0x10
    jz .chk_fhcrc
.fc_l:
    cmp esi, ebp
    jae .fail
    lodsb
    test al, al
    jnz .fc_l

.chk_fhcrc:
    ; FHCRC (0x02): 2-byte header CRC16
    test bl, 0x02
    jz .inflate_go
    add esi, 2
    cmp esi, ebp
    jae .fail

.inflate_go:
    mov ecx, ebp
    sub ecx, esi                        ; deflate payload length
    call img_inflate
    jnc .fail
    mov [img_gz_out_len], eax
    popad
    mov eax, [img_gz_out_len]
    stc
    ret
.fail:
    popad
    xor eax, eax
    clc
    ret

; ----------------------------------------------------------------------------
; img_inflate_zlib: RFC 1950 zlib stream decompressor (Content-Encoding: deflate)
;   Input:  ESI=src, ECX=src_len, EDI=dst, EDX=dst_max
;   Output: CF=1 on OK, EAX=out_len
; ----------------------------------------------------------------------------
img_inflate_zlib:
    pushad
    cmp ecx, 6
    jb .fail
    ; Check optional 2-byte zlib header (CMF low nibble == 8, (CMF*256+FLG)%31 == 0)
    mov al, [esi + 0]
    and al, 0x0F
    cmp al, 8
    jne .raw_deflate
    movzx eax, byte [esi + 0]
    shl eax, 8
    movzx ebx, byte [esi + 1]
    or eax, ebx
    push edx
    xor edx, edx
    mov ebx, 31
    div ebx
    test edx, edx
    pop edx
    jnz .raw_deflate
    add esi, 2
    sub ecx, 6                          ; strip 2B hdr + 4B adler32
.raw_deflate:
    call img_inflate
    jnc .fail
    mov [img_gz_out_len], eax
    popad
    mov eax, [img_gz_out_len]
    stc
    ret
.fail:
    popad
    xor eax, eax
    clc
    ret

; ============================================================================
; Image State & RFC 1951 Tables
; ============================================================================
img_selftest_ok:    db 0
img_cur_slot:       dd 0
img_scale:          dd 1
img_dst_w:          dd 0
img_dst_h:          dd 0
img_cap_w:          dd IMG_MAX_W
img_cap_h:          dd IMG_MAX_H
img_gz_out_len:     dd 0
img_tmp_slot:       times IMG_SLOT_SZ db 0

str_ast_gif:        db "about:logo.gif", 0
str_ast_png:        db "about:badge.png", 0
str_ast_bmp:        db "about:chip.bmp", 0
str_ast_jpg:        db "about:photo.jpg", 0

jpg_end:            dd 0
jpg_ptr:            dd 0
jpg_seg_end:        dd 0
jpg_w:              dd 0
jpg_h:              dd 0
jpg_ncomp:          dd 0
jpg_hmax:           dd 1
jpg_vmax:           dd 1
jpg_mcu_w:          dd 8
jpg_mcu_h:          dd 8
jpg_mcus_x:         dd 0
jpg_mcus_y:         dd 0
jpg_rst_int:        dd 0
jpg_rst_cnt:        dd 0
jpg_bb:             dd 0
jpg_bc:             dd 0
jpg_mx:             dd 0
jpg_my:             dd 0
jpg_blk_idx:        dd 0
jpg_y_blks:         dd 1
jpg_cur_blk:        dd 0
jpg_cur_comp:       dd 0
jpg_pix_base:       dd 0
jpg_py:             dd 0
jpg_dy:             dd 0
jpg_dx:             dd 0
jpg_yv:             dd 0
jpg_cb:             dd 0
jpg_cr:             dd 0
jpg_rv:             dd 0
jpg_gv:             dd 0
jpg_got_sof:        db 0
jpg_hit_marker:     db 0
jpg_cid:            times 4 db 0
jpg_hsamp:          times 4 db 1
jpg_vsamp:          times 4 db 1
jpg_qt_sel:         times 4 db 0
jpg_dc_tbl:         times 4 db 0
jpg_ac_tbl:         times 4 db 4
jpg_dc_pred:        times 4 dd 0
jpg_bits:           times 16 db 0
jpg_zigzag:
    db  0, 1, 8,16, 9, 2, 3,10,17,24,32,25,18,11, 4, 5
    db 12,19,26,33,40,48,41,34,27,20,13, 6, 7,14,21,28
    db 35,42,49,56,57,50,43,36,29,22,15,23,30,37,44,51
    db 58,59,52,45,38,31,39,46,53,60,61,54,47,55,62,63
jpg_idct_cos:
    dw 1448,1448,1448,1448,1448,1448,1448,1448
    dw 2009,1703,1138,400,-400,-1138,-1703,-2009
    dw 1892,784,-784,-1892,-1892,-784,784,1892
    dw 1703,-400,-2009,-1138,1138,2009,400,-1703
    dw 1448,-1448,-1448,1448,1448,-1448,-1448,1448
    dw 1138,-2009,400,1703,-1703,-400,2009,-1138
    dw 784,-1892,1892,-784,-784,1892,-1892,784
    dw 400,-1138,1703,-2009,2009,-1703,1138,-400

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
inf_d_lens:         times 32 db 0
inf_d_codes:        times 32 dw 0

inf_cl_order:       db 16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15
inf_len_base:       dw 3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258
inf_len_ext:        db 0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0
inf_dist_base:      dw 1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577
inf_dist_ext:       db 0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13
