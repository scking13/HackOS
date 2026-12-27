; ============================================================================
; HackOS Kernel - Pure 32-bit x86 TLS 1.3 Client (RFC 8446)
; Cipher Suite: TLS_AES_128_GCM_SHA256 (0x1301) | Key Exchange: X25519 (0x001D)
; ============================================================================
; Reuses aes128_expand_key and aes128_encrypt_block from src/kernel/wpa2.asm.
; ============================================================================

; ============================================================================
; 1. FIPS 180-4 SHA-256
; ============================================================================
; sha256_hash: ESI = msg, ECX = len (bytes), EDI = out32 (32-byte digest)
sha256_hash:
    pushad
    mov [s256_out], edi
    mov [s256_msg], esi
    mov [s256_len], ecx

    ; Initialize H0..H7
    mov esi, sha256_iv
    mov edi, s256_h
    mov ecx, 8
    rep movsd

    mov esi, [s256_msg]
    mov ecx, [s256_len]
.full_blocks:
    cmp ecx, 64
    jb .pad_final
    push ecx
    call sha256_compress
    pop ecx
    add esi, 64
    sub ecx, 64
    jmp .full_blocks

.pad_final:
    ; Copy remaining 0..63 bytes into s256_blk, append 0x80
    mov edi, s256_blk
    push ecx
    xor eax, eax
    mov ecx, 16
    rep stosd
    pop ecx
    mov edi, s256_blk
    push ecx
    rep movsb
    pop ecx
    mov byte [s256_blk + ecx], 0x80
    cmp ecx, 56
    jb .write_bitlen
    ; Need an extra block
    mov esi, s256_blk
    call sha256_compress
    mov edi, s256_blk
    xor eax, eax
    mov ecx, 16
    rep stosd

.write_bitlen:
    mov eax, [s256_len]
    mov edx, eax
    shl eax, 3                          ; low 32 bits of bitlen
    shr edx, 29                         ; high 32 bits of bitlen
    bswap edx
    bswap eax
    mov [s256_blk + 56], edx
    mov [s256_blk + 60], eax
    mov esi, s256_blk
    call sha256_compress

    ; Output H0..H7 big-endian
    mov edi, [s256_out]
    xor ecx, ecx
.out_l:
    mov eax, [s256_h + ecx*4]
    bswap eax
    mov [edi + ecx*4], eax
    inc ecx
    cmp ecx, 8
    jb .out_l

    popad
    ret

; sha256_compress: ESI = pointer to 64-byte block
sha256_compress:
    pushad
    ; Load W[0..15] big-endian
    xor ecx, ecx
.ld_w:
    mov eax, [esi + ecx*4]
    bswap eax
    mov [s256_w + ecx*4], eax
    inc ecx
    cmp ecx, 16
    jb .ld_w

    ; Expand W[16..63]
.ex_w:
    mov eax, [s256_w + (ecx-15)*4]
    mov ebx, eax
    ror eax, 7
    mov edx, ebx
    ror edx, 18
    xor eax, edx
    shr ebx, 3
    xor eax, ebx                        ; s0

    mov edi, [s256_w + (ecx-2)*4]
    mov ebx, edi
    ror edi, 17
    mov edx, ebx
    ror edx, 19
    xor edi, edx
    shr ebx, 10
    xor edi, ebx                        ; s1

    add eax, [s256_w + (ecx-16)*4]
    add eax, [s256_w + (ecx-7)*4]
    add eax, edi
    mov [s256_w + ecx*4], eax
    inc ecx
    cmp ecx, 64
    jb .ex_w

    ; Working vars a..h = H0..H7
    mov esi, s256_h
    mov edi, s256_a
    mov ecx, 8
    rep movsd

    xor ecx, ecx
.rnd:
    ; S1 = rotr(e,6) ^ rotr(e,11) ^ rotr(e,25)
    mov eax, [s256_a + 16]              ; e
    mov ebx, eax
    ror eax, 6
    mov edx, ebx
    ror edx, 11
    xor eax, edx
    ror ebx, 25
    xor eax, ebx
    mov [s256_t1], eax

    ; ch = (e & f) ^ (~e & g)
    mov eax, [s256_a + 16]              ; e
    mov ebx, eax
    and eax, [s256_a + 20]              ; e & f
    not ebx
    and ebx, [s256_a + 24]              ; ~e & g
    xor eax, ebx
    add [s256_t1], eax                  ; S1 + ch
    mov eax, [s256_a + 28]              ; h
    add [s256_t1], eax
    mov eax, [sha256_k + ecx*4]
    add [s256_t1], eax
    mov eax, [s256_w + ecx*4]
    add [s256_t1], eax

    ; S0 = rotr(a,2) ^ rotr(a,13) ^ rotr(a,22)
    mov eax, [s256_a + 0]               ; a
    mov ebx, eax
    ror eax, 2
    mov edx, ebx
    ror edx, 13
    xor eax, edx
    ror ebx, 22
    xor eax, ebx
    mov [s256_t2], eax

    ; maj = (a & b) ^ (a & c) ^ (b & c)
    mov eax, [s256_a + 0]               ; a
    mov ebx, [s256_a + 4]               ; b
    mov edx, [s256_a + 8]               ; c
    mov esi, eax
    and esi, ebx                        ; a & b
    and eax, edx                        ; a & c
    and ebx, edx                        ; b & c
    xor esi, eax
    xor esi, ebx
    add [s256_t2], esi

    ; Shift h=g, g=f, f=e, e=d+t1, d=c, c=b, b=a, a=t1+t2
    mov eax, [s256_a + 24]
    mov [s256_a + 28], eax
    mov eax, [s256_a + 20]
    mov [s256_a + 24], eax
    mov eax, [s256_a + 16]
    mov [s256_a + 20], eax
    mov eax, [s256_a + 12]
    add eax, [s256_t1]
    mov [s256_a + 16], eax
    mov eax, [s256_a + 8]
    mov [s256_a + 12], eax
    mov eax, [s256_a + 4]
    mov [s256_a + 8], eax
    mov eax, [s256_a + 0]
    mov [s256_a + 4], eax
    mov eax, [s256_t1]
    add eax, [s256_t2]
    mov [s256_a + 0], eax

    inc ecx
    cmp ecx, 64
    jb .rnd

    ; H[i] += a[i]
    xor ecx, ecx
.acc:
    mov eax, [s256_a + ecx*4]
    add [s256_h + ecx*4], eax
    inc ecx
    cmp ecx, 8
    jb .acc

    popad
    ret

; ============================================================================
; 2. HMAC-SHA256 & HKDF-SHA256 (RFC 5869 / RFC 8446)
; ============================================================================
; hmac_sha256: ESI=key, EAX=key_len, EDX=msg, ECX=msg_len, EDI=out32
hmac_sha256:
    pushad
    mov [hm2_out], edi
    mov [hm2_msg], edx
    mov [hm2_mlen], ecx
    mov [hm2_key], esi
    mov [hm2_klen], eax

    ; Zero k0 (64 bytes)
    mov edi, hm2_k0
    xor eax, eax
    mov ecx, 16
    rep stosd

    mov eax, [hm2_klen]
    cmp eax, 64
    jbe .k_copy
    mov esi, [hm2_key]
    mov ecx, eax
    mov edi, hm2_k0
    call sha256_hash
    jmp .build_pads
.k_copy:
    test eax, eax
    jz .build_pads
    mov esi, [hm2_key]
    mov edi, hm2_k0
    mov ecx, eax
    rep movsb

.build_pads:
    xor ecx, ecx
.xp:
    mov al, [hm2_k0 + ecx]
    mov bl, al
    xor al, 0x36
    xor bl, 0x5C
    mov [hm2_inner + ecx], al
    mov [hm2_outer + ecx], bl
    inc ecx
    cmp ecx, 64
    jb .xp

    ; Inner hash: SHA256(ipad || msg)
    mov esi, [hm2_msg]
    mov edi, hm2_inner + 64
    mov ecx, [hm2_mlen]
    cmp ecx, 192
    jbe .in_ok
    mov ecx, 192
.in_ok:
    mov edx, ecx
    rep movsb
    mov esi, hm2_inner
    lea ecx, [edx + 64]
    mov edi, hm2_outer + 64
    call sha256_hash

    ; Outer hash: SHA256(opad || inner_digest)
    mov esi, hm2_outer
    mov ecx, 96
    mov edi, [hm2_out]
    call sha256_hash

    popad
    ret

; hkdf_extract: ESI=salt, EAX=salt_len, EDX=ikm, ECX=ikm_len, EDI=prk32
hkdf_extract:
    jmp hmac_sha256

; hkdf_expand_label:
;   ESI=secret32, EDX=label_z (without "tls13 "), EBX=ctx_ptr, ECX=ctx_len,
;   EAX=out_len (<=32), EDI=out
hkdf_expand_label:
    pushad
    mov [hke_sec], esi
    mov [hke_out], edi
    mov [hke_olen], eax
    mov [hke_ctx], ebx
    mov [hke_clen], ecx

    ; Build HkdfLabel in hke_info:
    ;   uint16(out_len) || uint8(6+lbl_len) || "tls13 " || label || uint8(ctx_len) || ctx || 0x01
    mov edi, hke_info
    mov [edi + 0], ah
    mov [edi + 1], al
    add edi, 2
    ; Measure label length
    push esi
    mov esi, edx
    call str_len
    pop esi
    mov ebx, eax                        ; lbl_len
    add al, 6
    mov [edi], al
    inc edi
    mov dword [edi + 0], "tls1"
    mov word [edi + 4], "3 "
    add edi, 6
    mov esi, edx
    mov ecx, ebx
    rep movsb
    mov eax, [hke_clen]
    mov [edi], al
    inc edi
    test eax, eax
    jz .no_ctx
    mov esi, [hke_ctx]
    mov ecx, eax
    rep movsb
.no_ctx:
    mov byte [edi], 0x01
    inc edi
    sub edi, hke_info
    mov ecx, edi                        ; info_len + 1

    mov esi, [hke_sec]
    mov eax, 32
    mov edx, hke_info
    mov edi, hke_tmp
    call hmac_sha256

    mov esi, hke_tmp
    mov edi, [hke_out]
    mov ecx, [hke_olen]
    rep movsb

    popad
    ret

; derive_secret: ESI=secret32, EDX=label_z, EBX=transcript_hash32, EDI=out32
tls_derive_secret:
    pushad
    mov ecx, 32
    mov eax, 32
    call hkdf_expand_label
    popad
    ret

; ============================================================================
; 3. NIST SP 800-38D AES-128-GCM
; ============================================================================
; gcm_mul_h: multiplies 16-byte big-endian block at ESI by 16-byte H at EDI
; Result stored back into ESI (X = X * H in GF(2^128), poly x^128+x^7+x^2+x+1)
gcm_mul_h:
    pushad
    mov [gm_x_ptr], esi
    mov [gm_h_ptr], edi
    mov edi, gm_z
    xor eax, eax
    mov ecx, 4
    rep stosd
    mov esi, [gm_h_ptr]
    mov edi, gm_v
    mov ecx, 4
    rep movsd

    ; 128 iterations over bits of X (byte 0 bit 7 .. byte 15 bit 0)
    xor ebx, ebx                        ; bit index 0..127
.bit_l:
    mov ecx, ebx
    shr ecx, 3                          ; byte index
    mov edx, ebx
    and edx, 7
    mov eax, 7
    sub eax, edx                        ; bit pos within byte (MSB=7)
    mov esi, [gm_x_ptr]
    movzx edx, byte [esi + ecx]
    bt edx, eax
    jnc .no_xor
    ; Z ^= V
    mov eax, [gm_v + 0]
    xor [gm_z + 0], eax
    mov eax, [gm_v + 4]
    xor [gm_z + 4], eax
    mov eax, [gm_v + 8]
    xor [gm_z + 8], eax
    mov eax, [gm_v + 12]
    xor [gm_z + 12], eax
.no_xor:
    ; Save LSB of V (byte 15 bit 0)
    movzx edx, byte [gm_v + 15]
    and edx, 1
    ; Right-shift 128-bit big-endian V by 1 bit (inc/dec preserve CF!)
    mov esi, gm_v
    mov ecx, 16
    clc
.rs:
    rcr byte [esi], 1
    inc esi
    dec ecx
    jnz .rs
    test edx, edx
    jz .next_b
    xor byte [gm_v + 0], 0xE1
.next_b:
    inc ebx
    cmp ebx, 128
    jb .bit_l

    mov esi, gm_z
    mov edi, [gm_x_ptr]
    mov ecx, 4
    rep movsd
    popad
    ret

; ghash_feed_bytes: feeds ESI (ECX bytes, zero-padded to 16) into gm_acc
ghash_feed_bytes:
    pushad
.blk:
    test ecx, ecx
    jz .done
    mov edi, gm_blk
    xor eax, eax
    mov dword [edi + 0], eax
    mov dword [edi + 4], eax
    mov dword [edi + 8], eax
    mov dword [edi + 12], eax
    mov ebx, ecx
    cmp ebx, 16
    jbe .cp
    mov ebx, 16
.cp:
    push ecx
    mov ecx, ebx
    rep movsb
    pop ecx
    sub ecx, ebx
    ; gm_acc ^= gm_blk; gm_acc *= gm_h
    mov eax, [gm_blk + 0]
    xor [gm_acc + 0], eax
    mov eax, [gm_blk + 4]
    xor [gm_acc + 4], eax
    mov eax, [gm_blk + 8]
    xor [gm_acc + 8], eax
    mov eax, [gm_blk + 12]
    xor [gm_acc + 12], eax
    push esi
    mov esi, gm_acc
    mov edi, gm_h
    call gcm_mul_h
    pop esi
    jmp .blk
.done:
    popad
    ret

; aes128_gcm_crypt:
;   Uses parameter globals: gcm_key, gcm_nonce (12B), gcm_aad, gcm_aad_len,
;   gcm_in, gcm_in_len, gcm_out, gcm_tag (16B), gcm_is_dec (0=enc, 1=dec)
; Output: CF=1 on success (for decrypt, CF=0 if auth tag mismatch!)
aes128_gcm_crypt:
    pushad
    ; 1. Expand AES-128 key & compute H = AES(K, 0^128)
    mov esi, [gcm_key]
    call aes128_expand_key
    mov edi, gm_zero
    xor eax, eax
    mov ecx, 4
    rep stosd
    mov esi, gm_zero
    mov edi, gm_h
    call aes128_encrypt_block

    ; 2. J0 = nonce(12) || 0x00000001
    mov esi, [gcm_nonce]
    mov edi, gm_j0
    mov ecx, 12
    rep movsb
    mov dword [gm_j0 + 12], 0x01000000  ; BE 1

    ; Compute S0 = AES(K, J0)
    mov esi, gm_j0
    mov edi, gm_s0
    call aes128_encrypt_block

    ; 3. Initialize counter CB = inc32(J0) = 2
    mov esi, gm_j0
    mov edi, gm_cb
    mov ecx, 12
    rep movsb
    mov dword [gm_cb_ctr], 2

    ; 4. If decrypt, compute GHASH over AAD || ciphertext BEFORE decrypting
    mov edi, gm_acc
    xor eax, eax
    mov ecx, 4
    rep stosd
    mov esi, [gcm_aad]
    mov ecx, [gcm_aad_len]
    call ghash_feed_bytes

    cmp byte [gcm_is_dec], 1
    jne .gctr_start
    mov esi, [gcm_in]
    mov ecx, [gcm_in_len]
    call ghash_feed_bytes

.gctr_start:
    ; 5. GCTR encrypt/decrypt payload
    mov esi, [gcm_in]
    mov edi, [gcm_out]
    mov ecx, [gcm_in_len]
.gc_l:
    test ecx, ecx
    jz .gc_done
    mov eax, [gm_cb_ctr]
    bswap eax
    mov [gm_cb + 12], eax
    inc dword [gm_cb_ctr]
    push esi
    push edi
    push ecx
    mov esi, gm_cb
    mov edi, gm_ks
    call aes128_encrypt_block
    pop ecx
    pop edi
    pop esi

    mov ebx, ecx
    cmp ebx, 16
    jbe .gc_xor
    mov ebx, 16
.gc_xor:
    xor edx, edx
.gx:
    mov al, [esi + edx]
    xor al, [gm_ks + edx]
    mov [edi + edx], al
    inc edx
    cmp edx, ebx
    jb .gx
    add esi, ebx
    add edi, ebx
    sub ecx, ebx
    jmp .gc_l
.gc_done:

    ; If encrypt, now GHASH ciphertext from gcm_out
    cmp byte [gcm_is_dec], 1
    je .ghash_lens
    mov esi, [gcm_out]
    mov ecx, [gcm_in_len]
    call ghash_feed_bytes

.ghash_lens:
    ; Feed 64-bit BE bit lengths: (aad_len*8) || (in_len*8)
    mov eax, [gcm_aad_len]
    mov edx, eax
    shl eax, 3
    shr edx, 29
    bswap edx
    bswap eax
    mov [gm_lenblk + 0], edx
    mov [gm_lenblk + 4], eax
    mov eax, [gcm_in_len]
    mov edx, eax
    shl eax, 3
    shr edx, 29
    bswap edx
    bswap eax
    mov [gm_lenblk + 8], edx
    mov [gm_lenblk + 12], eax
    mov esi, gm_lenblk
    mov ecx, 16
    call ghash_feed_bytes

    ; tag = gm_acc ^ gm_s0
    xor ecx, ecx
.tx:
    mov eax, [gm_acc + ecx*4]
    xor eax, [gm_s0 + ecx*4]
    mov [gm_calc_tag + ecx*4], eax
    inc ecx
    cmp ecx, 4
    jb .tx

    cmp byte [gcm_is_dec], 1
    je .verify_tag
    mov esi, gm_calc_tag
    mov edi, [gcm_tag]
    mov ecx, 4
    rep movsd
    popad
    stc
    ret

.verify_tag:
    mov esi, gm_calc_tag
    mov edi, [gcm_tag]
    xor edx, edx
    xor ecx, ecx
.vt:
    mov eax, [esi + ecx*4]
    xor eax, [edi + ecx*4]
    or edx, eax
    inc ecx
    cmp ecx, 4
    jb .vt
    test edx, edx
    jnz .bad_tag
    popad
    stc
    ret
.bad_tag:
    popad
    clc
    ret

; ============================================================================
; 4. X25519 (RFC 7748) — 8 x 32-bit limbs mod p = 2^255 - 19
; ============================================================================
; fe_copy: ESI -> EDI (8 dwords)
fe_copy:
    push ecx
    push esi
    push edi
    mov ecx, 8
    rep movsd
    pop edi
    pop esi
    pop ecx
    ret

; fe_add: EDI = (ESI + EDX) mod p (approx, reduces 2^256 carry by *38)
fe_add:
    pushad
    mov eax, [esi + 0]
    add eax, [edx + 0]
    mov [edi + 0], eax
    mov eax, [esi + 4]
    adc eax, [edx + 4]
    mov [edi + 4], eax
    mov eax, [esi + 8]
    adc eax, [edx + 8]
    mov [edi + 8], eax
    mov eax, [esi + 12]
    adc eax, [edx + 12]
    mov [edi + 12], eax
    mov eax, [esi + 16]
    adc eax, [edx + 16]
    mov [edi + 16], eax
    mov eax, [esi + 20]
    adc eax, [edx + 20]
    mov [edi + 20], eax
    mov eax, [esi + 24]
    adc eax, [edx + 24]
    mov [edi + 24], eax
    mov eax, [esi + 28]
    adc eax, [edx + 28]
    mov [edi + 28], eax
    jnc .done
    add dword [edi + 0], 38
    adc dword [edi + 4], 0
    adc dword [edi + 8], 0
    adc dword [edi + 12], 0
    adc dword [edi + 16], 0
    adc dword [edi + 20], 0
    adc dword [edi + 24], 0
    adc dword [edi + 28], 0
    jnc .done
    add dword [edi + 0], 38
.done:
    popad
    ret

; fe_sub: EDI = (ESI - EDX) mod p (uses +2*p bias to avoid borrow)
fe_sub:
    pushad
    mov eax, [esi + 0]
    sub eax, [edx + 0]
    mov [edi + 0], eax
    mov eax, [esi + 4]
    sbb eax, [edx + 4]
    mov [edi + 4], eax
    mov eax, [esi + 8]
    sbb eax, [edx + 8]
    mov [edi + 8], eax
    mov eax, [esi + 12]
    sbb eax, [edx + 12]
    mov [edi + 12], eax
    mov eax, [esi + 16]
    sbb eax, [edx + 16]
    mov [edi + 16], eax
    mov eax, [esi + 20]
    sbb eax, [edx + 20]
    mov [edi + 20], eax
    mov eax, [esi + 24]
    sbb eax, [edx + 24]
    mov [edi + 24], eax
    mov eax, [esi + 28]
    sbb eax, [edx + 28]
    mov [edi + 28], eax
    jnc .done
    sub dword [edi + 0], 38
    sbb dword [edi + 4], 0
    sbb dword [edi + 8], 0
    sbb dword [edi + 12], 0
    sbb dword [edi + 16], 0
    sbb dword [edi + 20], 0
    sbb dword [edi + 24], 0
    sbb dword [edi + 28], 0
    jnc .done
    sub dword [edi + 0], 38
.done:
    popad
    ret

; fe_mul: EDI = (ESI * EDX) mod (2^255 - 19)
fe_mul:
    pushad
    mov [fe_m_a], esi
    mov [fe_m_b], edx
    mov [fe_m_out], edi

    ; Clear 16-dword accumulator fe_prod
    mov edi, fe_prod
    xor eax, eax
    mov ecx, 16
    rep stosd

    ; Schoolbook 8x8 unsigned multiply -> fe_prod[0..15]
    xor esi, esi                        ; i = 0..7
.oi:
    xor ebx, ebx                        ; carry = 0
    xor ecx, ecx                        ; j = 0..7
    mov edi, [fe_m_a]
    mov ebp, [edi + esi*4]              ; a[i]
.ij:
    mov edi, [fe_m_b]
    mov eax, [edi + ecx*4]              ; b[j]
    mul ebp                             ; EDX:EAX = a[i]*b[j]
    add eax, ebx
    adc edx, 0
    lea edi, [esi + ecx]
    add eax, [fe_prod + edi*4]
    adc edx, 0
    mov [fe_prod + edi*4], eax
    mov ebx, edx
    inc ecx
    cmp ecx, 8
    jb .ij
    lea edi, [esi + 8]
    add [fe_prod + edi*4], ebx
    ; Propagate any rare carry upward
    jnc .ni
.pc:
    inc edi
    cmp edi, 16
    jae .ni
    add dword [fe_prod + edi*4], 1
    jc .pc
.ni:
    inc esi
    cmp esi, 8
    jb .oi

    ; Fold upper 8 dwords * 38 into lower 8 dwords
    xor ebx, ebx                        ; carry
    xor ecx, ecx
.fold:
    mov eax, [fe_prod + 32 + ecx*4]
    mov edx, 38
    mul edx                             ; EDX:EAX = hi[i] * 38
    add eax, ebx
    adc edx, 0
    add eax, [fe_prod + ecx*4]
    adc edx, 0
    mov [fe_prod + ecx*4], eax
    mov ebx, edx
    inc ecx
    cmp ecx, 8
    jb .fold

    ; Fold final carry * 38
    mov eax, ebx
    mov edx, 38
    mul edx
    add [fe_prod + 0], eax
    adc [fe_prod + 4], edx
    adc dword [fe_prod + 8], 0
    adc dword [fe_prod + 12], 0
    adc dword [fe_prod + 16], 0
    adc dword [fe_prod + 20], 0
    adc dword [fe_prod + 24], 0
    adc dword [fe_prod + 28], 0
    jnc .out
    add dword [fe_prod + 0], 38
    adc dword [fe_prod + 4], 0
    adc dword [fe_prod + 8], 0
    adc dword [fe_prod + 12], 0
    adc dword [fe_prod + 16], 0
    adc dword [fe_prod + 20], 0
    adc dword [fe_prod + 24], 0
    adc dword [fe_prod + 28], 0
.out:
    mov esi, fe_prod
    mov edi, [fe_m_out]
    mov ecx, 8
    rep movsd
    popad
    ret

; fe_sq: EDI = ESI^2 mod p
fe_sq:
    push edx
    mov edx, esi
    call fe_mul
    pop edx
    ret

; fe_canonical: reduces ESI in-place to canonical [0, p-1] (p = 2^255 - 19)
fe_canonical:
    pushad
    mov [fe_c_ptr], esi
    ; Fold bit 255 twice by * 19
    mov eax, [esi + 28]
    mov ebx, eax
    shr ebx, 31
    and eax, 0x7FFFFFFF
    mov [esi + 28], eax
    imul ebx, 19
    add [esi + 0], ebx
    adc dword [esi + 4], 0
    adc dword [esi + 8], 0
    adc dword [esi + 12], 0
    adc dword [esi + 16], 0
    adc dword [esi + 20], 0
    adc dword [esi + 24], 0
    adc dword [esi + 28], 0

    ; Repeat conditional subtract of p = 2^255 - 19
    mov ebx, 2
.sub_try:
    ; t = x + 19 - 2^255
    mov esi, [fe_c_ptr]
    mov edi, fe_tmp_c
    mov ecx, 8
    rep movsd
    add dword [fe_tmp_c + 0], 19
    adc dword [fe_tmp_c + 4], 0
    adc dword [fe_tmp_c + 8], 0
    adc dword [fe_tmp_c + 12], 0
    adc dword [fe_tmp_c + 16], 0
    adc dword [fe_tmp_c + 20], 0
    adc dword [fe_tmp_c + 24], 0
    adc dword [fe_tmp_c + 28], 0
    mov eax, [fe_tmp_c + 28]
    test eax, 0x80000000
    jz .no_sub
    and dword [fe_tmp_c + 28], 0x7FFFFFFF
    mov esi, fe_tmp_c
    mov edi, [fe_c_ptr]
    mov ecx, 8
    rep movsd
.no_sub:
    dec ebx
    jnz .sub_try
    popad
    ret

; fe_inv: EDI = ESI^(p-2) mod p (p-2 = 2^255 - 21)
fe_inv:
    pushad
    mov [fe_i_out], edi
    ; fe_iz = ESI, fe_ir = 1
    mov edi, fe_iz
    call fe_copy
    mov edi, fe_ir
    xor eax, eax
    mov ecx, 8
    rep stosd
    mov dword [fe_ir + 0], 1

    ; Exponent p-2 bits 254..0 (bits 254..5 are all 1; bits 4..0 = 01011b -> 0xEB)
    ; Actually p-2 = 0x7FFFFFFF...FFFFFFEB
    xor ecx, ecx                        ; bit index 0..254
.inv_l:
    cmp ecx, 255
    jae .inv_done
    ; Check if bit ecx of (p-2) is 1:
    ; bits 0,1,3,5..254 are 1; bits 2,4 are 0
    cmp ecx, 2
    je .skip_mul
    cmp ecx, 4
    je .skip_mul
    mov esi, fe_ir
    mov edx, fe_iz
    mov edi, fe_ir
    call fe_mul
.skip_mul:
    mov esi, fe_iz
    mov edi, fe_iz
    call fe_sq
    inc ecx
    jmp .inv_l
.inv_done:
    mov esi, fe_ir
    mov edi, [fe_i_out]
    call fe_copy
    popad
    ret

; fe_cswap: swaps 8-dword elements at ESI and EDI if EBX == 1
fe_cswap:
    push eax
    push ebx
    push ecx
    push edx
    neg ebx                             ; 0 -> 0, 1 -> 0xFFFFFFFF
    xor ecx, ecx
.l:
    mov eax, [esi + ecx*4]
    xor eax, [edi + ecx*4]
    and eax, ebx
    xor [esi + ecx*4], eax
    xor [edi + ecx*4], eax
    inc ecx
    cmp ecx, 8
    jb .l
    pop edx
    pop ecx
    pop ebx
    pop eax
    ret

; x25519_scalarmult: ESI = scalar32, EDX = u32, EDI = out32
x25519_scalarmult:
    pushad
    mov [x2_out], edi

    ; Clamp scalar k
    mov edi, x2_k
    call fe_copy
    and byte [x2_k + 0], 248
    and byte [x2_k + 31], 127
    or  byte [x2_k + 31], 64

    ; x1 = u (clear bit 255)
    mov esi, edx
    mov edi, x2_x1
    call fe_copy
    and byte [x2_x1 + 31], 127

    ; x2 = 1, z2 = 0, x3 = x1, z3 = 1, swap = 0
    mov edi, x2_x2
    xor eax, eax
    mov ecx, 8
    rep stosd
    mov dword [x2_x2 + 0], 1
    mov edi, x2_z2
    mov ecx, 8
    rep stosd
    mov esi, x2_x1
    mov edi, x2_x3
    call fe_copy
    mov edi, x2_z3
    mov ecx, 8
    rep stosd
    mov dword [x2_z3 + 0], 1
    mov dword [x2_swap], 0

    mov ebp, 254                        ; t = 254 .. 0
.lad:
    mov ecx, ebp
    shr ecx, 3
    mov edx, ebp
    and edx, 7
    movzx eax, byte [x2_k + ecx]
    bt eax, edx
    setc al
    movzx eax, al                       ; kt = (k >> t) & 1

    mov ebx, [x2_swap]
    xor ebx, eax
    mov [x2_swap], eax
    mov esi, x2_x2
    mov edi, x2_x3
    call fe_cswap
    mov esi, x2_z2
    mov edi, x2_z3
    call fe_cswap

    ; RFC 7748 Montgomery ladder step:
    ; A  = x2 + z2;  AA = A^2
    mov esi, x2_x2
    mov edx, x2_z2
    mov edi, x2_A
    call fe_add
    mov esi, x2_A
    mov edi, x2_AA
    call fe_sq
    ; B  = x2 - z2;  BB = B^2
    mov esi, x2_x2
    mov edx, x2_z2
    mov edi, x2_B
    call fe_sub
    mov esi, x2_B
    mov edi, x2_BB
    call fe_sq
    ; E  = AA - BB
    mov esi, x2_AA
    mov edx, x2_BB
    mov edi, x2_E
    call fe_sub
    ; C  = x3 + z3;  D = x3 - z3
    mov esi, x2_x3
    mov edx, x2_z3
    mov edi, x2_C
    call fe_add
    mov esi, x2_x3
    mov edx, x2_z3
    mov edi, x2_D
    call fe_sub
    ; DA = D * A;  CB = C * B
    mov esi, x2_D
    mov edx, x2_A
    mov edi, x2_DA
    call fe_mul
    mov esi, x2_C
    mov edx, x2_B
    mov edi, x2_CB
    call fe_mul
    ; x3 = (DA + CB)^2
    mov esi, x2_DA
    mov edx, x2_CB
    mov edi, x2_t1
    call fe_add
    mov esi, x2_t1
    mov edi, x2_x3
    call fe_sq
    ; z3 = x1 * (DA - CB)^2
    mov esi, x2_DA
    mov edx, x2_CB
    mov edi, x2_t1
    call fe_sub
    mov esi, x2_t1
    mov edi, x2_t2
    call fe_sq
    mov esi, x2_x1
    mov edx, x2_t2
    mov edi, x2_z3
    call fe_mul
    ; x2 = AA * BB
    mov esi, x2_AA
    mov edx, x2_BB
    mov edi, x2_x2
    call fe_mul
    ; z2 = E * (AA + a24 * E)
    mov esi, x2_a24
    mov edx, x2_E
    mov edi, x2_t1
    call fe_mul
    mov esi, x2_AA
    mov edx, x2_t1
    mov edi, x2_t2
    call fe_add
    mov esi, x2_E
    mov edx, x2_t2
    mov edi, x2_z2
    call fe_mul

    dec ebp
    jns .lad

    mov ebx, [x2_swap]
    mov esi, x2_x2
    mov edi, x2_x3
    call fe_cswap
    mov esi, x2_z2
    mov edi, x2_z3
    call fe_cswap

    ; out = x2 * z2^(p-2)
    mov esi, x2_z2
    mov edi, x2_t1
    call fe_inv
    mov esi, x2_x2
    mov edx, x2_t1
    mov edi, [x2_out]
    call fe_mul
    mov esi, [x2_out]
    call fe_canonical

    popad
    ret

; ============================================================================
; 5. RFC 8446 TLS 1.3 Client State Machine (TLS_AES_128_GCM_SHA256)
; ============================================================================
; PRNG helper: forward-secret SHA-256 CTR-DRBG mixing RDTSC, PIT, RTC, input & state -> EDI (32B)
tls_prng32:
    pushad
    mov [tp_out], edi
    rdtsc
    xor [tp_seed + 0], eax
    xor [tp_seed + 4], edx
    mov eax, [pit_ticks]
    xor [tp_seed + 8], eax
    mov eax, [rtc_sec]
    xor [tp_seed + 12], eax
    mov eax, [mouse_x]
    xor [tp_seed + 16], eax
    mov eax, [mouse_y]
    xor [tp_seed + 20], eax
    mov eax, [irq_kbd_cnt]
    xor [tp_seed + 24], eax
    inc dword [tp_ctr]
    mov eax, [tp_ctr]
    add [tp_seed + 28], eax
    ; Ratchet state: seed = SHA256(seed)
    mov esi, tp_seed
    mov ecx, 32
    mov edi, tp_seed
    call sha256_hash
    ; Output with domain separation: out = SHA256(seed ^ ctr)
    mov eax, [tp_ctr]
    xor [tp_seed + 28], eax
    mov esi, tp_seed
    mov ecx, 32
    mov edi, [tp_out]
    call sha256_hash
    ; Forward-secrecy ratchet: seed = SHA256(seed || ctr')
    inc dword [tp_ctr]
    mov eax, [tp_ctr]
    xor [tp_seed + 24], eax
    mov esi, tp_seed
    mov ecx, 32
    mov edi, tp_seed
    call sha256_hash
    popad
    ret

; Appends ESI (ECX bytes) to TLS_TRANSCRIPT
tls_tr_append:
    pushad
    mov eax, [tls_tr_len]
    lea ebx, [eax + ecx]
    cmp ebx, 32760
    ja .done
    lea edi, [TLS_TRANSCRIPT + eax]
    rep movsb
    mov [tls_tr_len], ebx
.done:
    popad
    ret

; Computes SHA-256 of current TLS_TRANSCRIPT -> EDI (32B)
tls_tr_hash:
    push esi
    push ecx
    mov esi, TLS_TRANSCRIPT
    mov ecx, [tls_tr_len]
    call sha256_hash
    pop ecx
    pop esi
    ret

; Builds 12-byte TLS 1.3 record nonce = iv(12) XOR (0^4 || uint64_be(seq)) -> EDI
tls_make_nonce:
    pushad
    mov ecx, 12
    rep movsb
    sub edi, 12
    mov eax, [tls_seq_tmp]
    bswap eax
    xor [edi + 8], eax
    mov eax, [tls_seq_tmp + 4]
    bswap eax
    xor [edi + 4], eax
    popad
    ret

; Reads one TLS record header + body into TLS_REC_BUF (skips 0x14 CCS records)
; Output: CF=1, AL=rec_type, ECX=rec_len (payload at TLS_REC_BUF+5)
tls_read_record:
    push ebx
    push edx
    push esi
    push edi
.again:
    mov edi, TLS_REC_BUF
    mov ecx, 5
    mov edx, [tls_io_timeout]
    call tcp_recv_exact
    jnc .fail
    movzx eax, word [TLS_REC_BUF + 3]
    xchg al, ah                         ; record payload length
    cmp eax, 16640
    ja .fail
    push eax
    mov ecx, eax
    mov edi, TLS_REC_BUF + 5
    mov edx, [tls_io_timeout]
    call tcp_recv_exact
    pop ecx
    jnc .fail
    mov al, [TLS_REC_BUF + 0]
    cmp al, 0x14                        ; ignore ChangeCipherSpec
    je .again
    pop edi
    pop esi
    pop edx
    pop ebx
    stc
    ret
.fail:
    pop edi
    pop esi
    pop edx
    pop ebx
    clc
    ret

; Decrypts record currently in TLS_REC_BUF (ECX=rec_len) using active RX key/iv
; Output: CF=1, AL=inner_type, ECX=plain_len (at TLS_DEC_BUF)
tls_decrypt_record:
    push ebx
    push edx
    push esi
    push edi
    cmp ecx, 17                         ; min 1B inner type + 16B GCM tag
    jb .fail
    sub ecx, 16                         ; ciphertext len (incl. inner type & zeros)
    mov [tls_pt_len], ecx

    ; Build nonce from tls_rx_iv + tls_rx_seq
    mov eax, [tls_rx_seq]
    mov [tls_seq_tmp], eax
    mov eax, [tls_rx_seq + 4]
    mov [tls_seq_tmp + 4], eax
    mov esi, tls_rx_iv
    mov edi, tls_nonce_buf
    call tls_make_nonce

    mov dword [gcm_key], tls_rx_key
    mov dword [gcm_nonce], tls_nonce_buf
    mov dword [gcm_aad], TLS_REC_BUF    ; 5B outer header
    mov dword [gcm_aad_len], 5
    mov dword [gcm_in], TLS_REC_BUF + 5
    mov [gcm_in_len], ecx
    mov dword [gcm_out], TLS_DEC_BUF
    lea eax, [TLS_REC_BUF + 5 + ecx]
    mov [gcm_tag], eax
    mov byte [gcm_is_dec], 1
    call aes128_gcm_crypt
    jnc .fail

    ; Increment RX sequence number
    add dword [tls_rx_seq], 1
    adc dword [tls_rx_seq + 4], 0

    ; Strip trailing zero padding to find inner ContentType
    mov ecx, [tls_pt_len]
.strip:
    test ecx, ecx
    jz .fail
    dec ecx
    mov al, [TLS_DEC_BUF + ecx]
    test al, al
    jz .strip

    pop edi
    pop esi
    pop edx
    pop ebx
    stc
    ret
.fail:
    pop edi
    pop esi
    pop edx
    pop ebx
    clc
    ret

; Encrypts plaintext ESI (ECX bytes) with inner type BL using active TX key/iv
; Sends complete TLS 1.3 0x17 record over tcp_send -> CF=1 on success
tls_send_encrypted:
    pushad
    mov [tls_tx_in], esi
    mov [tls_tx_in_len], ecx
    mov [tls_tx_ctype], bl

    ; Stage plaintext || inner_type in dedicated TLS_TX_BUF (never clobbers TLS_DEC_BUF!)
    mov edi, TLS_TX_BUF
    rep movsb
    mov al, [tls_tx_ctype]
    mov [edi], al
    mov ecx, [tls_tx_in_len]
    inc ecx                             ; +1 for inner content type

    ; Outer header: 17 03 03 <len+16 BE>
    mov byte [TLS_ENC_BUF + 0], 0x17
    mov byte [TLS_ENC_BUF + 1], 0x03
    mov byte [TLS_ENC_BUF + 2], 0x03
    mov eax, ecx
    add eax, 16
    mov [TLS_ENC_BUF + 3], ah
    mov [TLS_ENC_BUF + 4], al

    ; Nonce
    mov eax, [tls_tx_seq]
    mov [tls_seq_tmp], eax
    mov eax, [tls_tx_seq + 4]
    mov [tls_seq_tmp + 4], eax
    mov esi, tls_tx_iv
    mov edi, tls_nonce_buf
    call tls_make_nonce

    mov dword [gcm_key], tls_tx_key
    mov dword [gcm_nonce], tls_nonce_buf
    mov dword [gcm_aad], TLS_ENC_BUF
    mov dword [gcm_aad_len], 5
    mov dword [gcm_in], TLS_TX_BUF
    mov [gcm_in_len], ecx
    mov dword [gcm_out], TLS_ENC_BUF + 5
    lea eax, [TLS_ENC_BUF + 5 + ecx]
    mov [gcm_tag], eax
    mov byte [gcm_is_dec], 0
    call aes128_gcm_crypt

    add dword [tls_tx_seq], 1
    adc dword [tls_tx_seq + 4], 0

    mov esi, TLS_ENC_BUF
    add ecx, 5 + 16
    call tcp_send
    popad
    stc
    ret

; Helper: write uint16 BE in AX to EDI, advance EDI by 2
tls_put_u16:
    mov [edi], ah
    mov [edi + 1], al
    add edi, 2
    ret

; tls_connect: EAX=ip_be, BX=port_ho, ESI=sni_host_z -> CF=1 on TLS 1.3 ready
tls_connect:
    pushad
    mov byte [tls_active], 0
    mov [tls_sni_ptr], esi
    mov dword [tls_tr_len], 0
    mov dword [tls_rem_len], 0
    mov dword [tls_rem_pos], 0
    mov dword [tls_hs_len], 0
    mov dword [tls_last_err], 0
    mov dword [tls_rx_seq], 0
    mov dword [tls_rx_seq + 4], 0
    mov dword [tls_tx_seq], 0
    mov dword [tls_tx_seq + 4], 0
    mov dword [tls_io_timeout], 1000

    call tcp_connect
    jnc .err_tcp

    ; Generate ephemeral random & X25519 keypair
    mov edi, tls_client_rand
    call tls_prng32
    mov edi, tls_client_sid
    call tls_prng32
    mov edi, tls_client_priv
    call tls_prng32
    mov esi, tls_client_priv
    mov edx, x25519_base9
    mov edi, tls_client_pub
    call x25519_scalarmult

    ; Build ClientHello handshake message at TLS_REC_BUF + 5
    mov edi, TLS_REC_BUF + 5
    mov byte [edi], 0x01                ; ClientHello
    inc edi
    mov [tls_ch_len_ptr], edi
    add edi, 3                          ; 3-byte length placeholder
    mov ax, 0x0303                      ; legacy_version TLS 1.2
    call tls_put_u16
    mov esi, tls_client_rand
    mov ecx, 32
    rep movsb
    mov byte [edi], 32                  ; legacy_session_id len = 32
    inc edi
    mov esi, tls_client_sid
    mov ecx, 32
    rep movsb
    mov ax, 0x0002                      ; cipher_suites len = 2
    call tls_put_u16
    mov ax, 0x1301                      ; TLS_AES_128_GCM_SHA256
    call tls_put_u16
    mov byte [edi], 1                   ; compression_methods len = 1
    mov byte [edi + 1], 0               ; null
    add edi, 2

    ; Extensions length placeholder
    mov [tls_ext_len_ptr], edi
    add edi, 2

    ; Ext 1: server_name (SNI 0x0000)
    mov esi, [tls_sni_ptr]
    test esi, esi
    jz .ext_sv
    call str_len
    test eax, eax
    jz .ext_sv
    mov ebx, eax                        ; host_len
    mov ax, 0x0000
    call tls_put_u16
    lea eax, [ebx + 5]
    call tls_put_u16
    lea eax, [ebx + 3]
    call tls_put_u16
    mov byte [edi], 0x00                ; host_name
    inc edi
    mov eax, ebx
    call tls_put_u16
    mov ecx, ebx
    rep movsb

.ext_sv:
    ; Ext 2: supported_versions (0x002B) = TLS 1.3 (0x0304)
    mov ax, 0x002B
    call tls_put_u16
    mov ax, 0x0003
    call tls_put_u16
    mov byte [edi], 0x02
    inc edi
    mov ax, 0x0304
    call tls_put_u16

    ; Ext 3: supported_groups (0x000A) = x25519 (0x001D)
    mov ax, 0x000A
    call tls_put_u16
    mov ax, 0x0004
    call tls_put_u16
    mov ax, 0x0002
    call tls_put_u16
    mov ax, 0x001D
    call tls_put_u16

    ; Ext 4: key_share (0x0033) = x25519 + 32B client_pub
    mov ax, 0x0033
    call tls_put_u16
    mov ax, 38
    call tls_put_u16
    mov ax, 36
    call tls_put_u16
    mov ax, 0x001D
    call tls_put_u16
    mov ax, 32
    call tls_put_u16
    mov esi, tls_client_pub
    mov ecx, 32
    rep movsb

    ; Ext 5: signature_algorithms (0x000D)
    mov ax, 0x000D
    call tls_put_u16
    mov ax, 14
    call tls_put_u16
    mov ax, 12
    call tls_put_u16
    mov ax, 0x0403                      ; ecdsa_secp256r1_sha256
    call tls_put_u16
    mov ax, 0x0804                      ; rsa_pss_rsae_sha256
    call tls_put_u16
    mov ax, 0x0401                      ; rsa_pkcs1_sha256
    call tls_put_u16
    mov ax, 0x0503                      ; ecdsa_secp384r1_sha384
    call tls_put_u16
    mov ax, 0x0805                      ; rsa_pss_rsae_sha384
    call tls_put_u16
    mov ax, 0x0807                      ; ed25519
    call tls_put_u16

    ; Ext 6: ALPN (0x0010) = "http/1.1"
    mov ax, 0x0010
    call tls_put_u16
    mov ax, 11
    call tls_put_u16
    mov ax, 9
    call tls_put_u16
    mov byte [edi], 8
    inc edi
    mov dword [edi + 0], "http"
    mov dword [edi + 4], "/1.1"
    add edi, 8

    ; Patch extensions length
    mov eax, edi
    sub eax, [tls_ext_len_ptr]
    sub eax, 2
    mov ebx, [tls_ext_len_ptr]
    mov [ebx], ah
    mov [ebx + 1], al

    ; Patch ClientHello 24-bit body length
    mov eax, edi
    sub eax, [tls_ch_len_ptr]
    sub eax, 3
    mov ebx, [tls_ch_len_ptr]
    mov byte [ebx + 0], 0
    mov [ebx + 1], ah
    mov [ebx + 2], al

    ; Append ClientHello handshake msg to transcript
    mov ecx, edi
    sub ecx, TLS_REC_BUF + 5
    mov esi, TLS_REC_BUF + 5
    call tls_tr_append

    ; Wrap outer TLS record header: 16 03 01 <len BE>
    mov byte [TLS_REC_BUF + 0], 0x16
    mov byte [TLS_REC_BUF + 1], 0x03
    mov byte [TLS_REC_BUF + 2], 0x01
    mov [TLS_REC_BUF + 3], ch
    mov [TLS_REC_BUF + 4], cl
    add ecx, 5
    mov esi, TLS_REC_BUF
    call tcp_send
    jnc .err_tcp

    ; Receive ServerHello (type 0x16, msg 0x02)
    call tls_read_record
    jnc .err_sh
    cmp al, 0x16
    jne .err_alert
    cmp byte [TLS_REC_BUF + 5], 0x02
    jne .err_sh

    ; Append ServerHello to transcript
    mov esi, TLS_REC_BUF + 5
    call tls_tr_append

    ; Parse ServerHello: skip hdr(4)+ver(2)+rand(32)=38, sid_len(1)+sid
    lea esi, [TLS_REC_BUF + 5 + 38]
    movzx eax, byte [esi]
    lea esi, [esi + 1 + eax]
    ; Verify cipher suite 0x1301
    cmp word [esi], 0x0113
    jne .err_sh
    add esi, 3                          ; skip cipher(2) + compression(1)
    movzx ecx, word [esi]
    xchg cl, ch                         ; extensions total length
    add esi, 2
    lea edx, [esi + ecx]                ; end of ServerHello extensions
    mov byte [tls_got_srv_pub], 0
.sh_ext:
    cmp esi, edx
    jae .sh_ext_done
    mov ax, [esi]
    xchg al, ah                         ; ext type
    movzx ecx, word [esi + 2]
    xchg cl, ch                         ; ext len
    add esi, 4
    cmp ax, 0x0033                      ; key_share
    jne .sh_ext_nx
    cmp ecx, 36
    jb .sh_ext_nx
    cmp word [esi], 0x1D00              ; x25519 (BE 0x001D)
    jne .sh_ext_nx
    push esi
    push ecx
    add esi, 4
    mov edi, tls_server_pub
    mov ecx, 32
    rep movsb
    pop ecx
    pop esi
    mov byte [tls_got_srv_pub], 1
.sh_ext_nx:
    add esi, ecx
    jmp .sh_ext
.sh_ext_done:
    cmp byte [tls_got_srv_pub], 1
    jne .err_sh

    ; Compute X25519 shared secret = x25519(client_priv, server_pub)
    mov esi, tls_client_priv
    mov edx, tls_server_pub
    mov edi, tls_shared
    call x25519_scalarmult

    ; RFC 7748 Section 6.1: reject all-zero shared secret (low-order curve point)
    xor eax, eax
    mov ecx, 8
    mov esi, tls_shared
.x25519_zchk:
    or eax, [esi]
    add esi, 4
    dec ecx
    jnz .x25519_zchk
    test eax, eax
    jz .err_sh

    ; Derive TLS 1.3 Handshake Traffic Secrets (RFC 8446 Section 7.1)
    ; empty_hash = SHA256("")
    mov esi, tls_zero32
    xor ecx, ecx
    mov edi, tls_empty_hash
    call sha256_hash

    ; early_secret = HKDF-Extract(0^32, 0^32)
    mov esi, tls_zero32
    mov eax, 32
    mov edx, tls_zero32
    mov ecx, 32
    mov edi, tls_early_sec
    call hkdf_extract

    ; derived = Derive-Secret(early_secret, "derived", "")
    mov esi, tls_early_sec
    mov edx, str_tls_derived
    mov ebx, tls_empty_hash
    mov edi, tls_derived
    call tls_derive_secret

    ; handshake_secret = HKDF-Extract(derived, shared_secret)
    mov esi, tls_derived
    mov eax, 32
    mov edx, tls_shared
    mov ecx, 32
    mov edi, tls_hs_sec
    call hkdf_extract

    ; th = SHA256(ClientHello || ServerHello)
    mov edi, tls_th
    call tls_tr_hash

    ; c_hs_secret, s_hs_secret
    mov esi, tls_hs_sec
    mov edx, str_tls_chs
    mov ebx, tls_th
    mov edi, tls_c_hs_sec
    call tls_derive_secret

    mov esi, tls_hs_sec
    mov edx, str_tls_shs
    mov ebx, tls_th
    mov edi, tls_s_hs_sec
    call tls_derive_secret

    ; Install handshake traffic keys: TX = c_hs, RX = s_hs
    mov esi, tls_c_hs_sec
    mov edx, str_tls_key
    xor ebx, ebx
    xor ecx, ecx
    mov eax, 16
    mov edi, tls_tx_key
    call hkdf_expand_label

    mov esi, tls_c_hs_sec
    mov edx, str_tls_iv
    xor ebx, ebx
    xor ecx, ecx
    mov eax, 12
    mov edi, tls_tx_iv
    call hkdf_expand_label

    mov esi, tls_s_hs_sec
    mov edx, str_tls_key
    xor ebx, ebx
    xor ecx, ecx
    mov eax, 16
    mov edi, tls_rx_key
    call hkdf_expand_label

    mov esi, tls_s_hs_sec
    mov edx, str_tls_iv
    xor ebx, ebx
    xor ecx, ecx
    mov eax, 12
    mov edi, tls_rx_iv
    call hkdf_expand_label

    mov dword [tls_rx_seq], 0
    mov dword [tls_rx_seq + 4], 0
    mov dword [tls_tx_seq], 0
    mov dword [tls_tx_seq + 4], 0
    mov dword [tls_io_timeout], 1000

    ; Read & decrypt server handshake flight until Finished (0x14)
    mov dword [tls_hs_len], 0
.hs_rec_loop:
    call tls_read_record
    jnc .err_hs
    cmp al, 0x17
    jne .err_alert
    call tls_decrypt_record
    jnc .err_dec
    cmp al, 0x16                        ; handshake
    jne .err_alert

    ; Append decrypted bytes to TLS_HS_BUF
    mov eax, [tls_hs_len]
    lea ebx, [eax + ecx]
    cmp ebx, 32760
    ja .err_hs
    mov esi, TLS_DEC_BUF
    lea edi, [TLS_HS_BUF + eax]
    rep movsb
    mov [tls_hs_len], ebx

    ; Parse complete handshake messages from TLS_HS_BUF
.hs_parse:
    cmp dword [tls_hs_len], 4
    jb .hs_rec_loop
    movzx eax, byte [TLS_HS_BUF + 1]
    shl eax, 16
    movzx ebx, byte [TLS_HS_BUF + 2]
    shl ebx, 8
    or eax, ebx
    movzx ebx, byte [TLS_HS_BUF + 3]
    or eax, ebx                         ; msg body len
    lea edx, [eax + 4]                  ; total msg len
    cmp [tls_hs_len], edx
    jb .hs_rec_loop

    mov bl, [TLS_HS_BUF + 0]            ; msg type
    cmp bl, 0x14                        ; Finished?
    je .got_srv_fin

    ; EE/Cert/CertVerify/CertReq -> append raw message to transcript
    mov esi, TLS_HS_BUF
    mov ecx, edx
    call tls_tr_append

    ; Consume message from TLS_HS_BUF
    mov ecx, [tls_hs_len]
    sub ecx, edx
    mov [tls_hs_len], ecx
    test ecx, ecx
    jz .hs_parse
    lea esi, [TLS_HS_BUF + edx]
    mov edi, TLS_HS_BUF
    rep movsb
    jmp .hs_parse

.got_srv_fin:
    ; Verify Server Finished HMAC-SHA256(s_fin_key, SHA256(transcript))
    mov edi, tls_th
    call tls_tr_hash
    mov esi, tls_s_hs_sec
    mov edx, str_tls_fin
    xor ebx, ebx
    xor ecx, ecx
    mov eax, 32
    mov edi, tls_fin_key
    call hkdf_expand_label
    mov esi, tls_fin_key
    mov eax, 32
    mov edx, tls_th
    mov ecx, 32
    mov edi, tls_calc_fin
    call hmac_sha256

    ; Compare 32-byte verify_data
    mov esi, tls_calc_fin
    mov edi, TLS_HS_BUF + 4
    xor edx, edx
    xor ecx, ecx
.vf:
    mov eax, [esi + ecx*4]
    xor eax, [edi + ecx*4]
    or edx, eax
    inc ecx
    cmp ecx, 8
    jb .vf
    test edx, edx
    jnz .err_fin

    ; Append Server Finished (36 bytes) to transcript
    mov esi, TLS_HS_BUF
    mov ecx, 36
    call tls_tr_append

    ; Compute transcript hash for Application Traffic Secrets
    mov edi, tls_th
    call tls_tr_hash

    ; derived2 = Derive-Secret(hs_secret, "derived", "")
    mov esi, tls_hs_sec
    mov edx, str_tls_derived
    mov ebx, tls_empty_hash
    mov edi, tls_derived
    call tls_derive_secret

    ; master_secret = HKDF-Extract(derived2, 0^32)
    mov esi, tls_derived
    mov eax, 32
    mov edx, tls_zero32
    mov ecx, 32
    mov edi, tls_master_sec
    call hkdf_extract

    ; c_ap_secret, s_ap_secret
    mov esi, tls_master_sec
    mov edx, str_tls_cap
    mov ebx, tls_th
    mov edi, tls_c_ap_sec
    call tls_derive_secret

    mov esi, tls_master_sec
    mov edx, str_tls_sap
    mov ebx, tls_th
    mov edi, tls_s_ap_sec
    call tls_derive_secret

    ; Send client ChangeCipherSpec (middlebox compat)
    mov esi, tls_ccs_rec
    mov ecx, 6
    call tcp_send

    ; Compute & send Client Finished (encrypted with c_hs_key/iv, seq=0)
    mov esi, tls_c_hs_sec
    mov edx, str_tls_fin
    xor ebx, ebx
    xor ecx, ecx
    mov eax, 32
    mov edi, tls_fin_key
    call hkdf_expand_label
    mov esi, tls_fin_key
    mov eax, 32
    mov edx, tls_th
    mov ecx, 32
    mov edi, tls_cfin_msg + 4
    call hmac_sha256
    mov dword [tls_cfin_msg + 0], 0x20000014 ; type=20, len=32 (BE)
    mov esi, tls_cfin_msg
    mov ecx, 36
    mov bl, 0x16
    call tls_send_encrypted

    ; Switch active TX/RX keys to Application Traffic Keys
    mov esi, tls_c_ap_sec
    mov edx, str_tls_key
    xor ebx, ebx
    xor ecx, ecx
    mov eax, 16
    mov edi, tls_tx_key
    call hkdf_expand_label
    mov esi, tls_c_ap_sec
    mov edx, str_tls_iv
    xor ebx, ebx
    xor ecx, ecx
    mov eax, 12
    mov edi, tls_tx_iv
    call hkdf_expand_label

    mov esi, tls_s_ap_sec
    mov edx, str_tls_key
    xor ebx, ebx
    xor ecx, ecx
    mov eax, 16
    mov edi, tls_rx_key
    call hkdf_expand_label
    mov esi, tls_s_ap_sec
    mov edx, str_tls_iv
    xor ebx, ebx
    xor ecx, ecx
    mov eax, 12
    mov edi, tls_rx_iv
    call hkdf_expand_label

    mov dword [tls_rx_seq], 0
    mov dword [tls_rx_seq + 4], 0
    mov dword [tls_tx_seq], 0
    mov dword [tls_tx_seq + 4], 0
    mov dword [tls_io_timeout], 1000
    mov byte [tls_active], 1

    popad
    stc
    ret

.err_tcp:   mov dword [tls_last_err], 1
    jmp .fail
.err_sh:    mov dword [tls_last_err], 2
    jmp .fail
.err_hs:    mov dword [tls_last_err], 3
    jmp .fail
.err_dec:   mov dword [tls_last_err], 4
    jmp .fail
.err_fin:   mov dword [tls_last_err], 5
    jmp .fail
.err_alert: mov dword [tls_last_err], 6
.fail:
    call tcp_close
    popad
    clc
    ret

; tls_send: ESI=plain, ECX=len -> CF=1 on success (chunks <= 16000 bytes)
tls_send:
    pushad
    cmp byte [tls_active], 1
    jne .fail
    mov [tls_usr_ptr], esi
    mov [tls_usr_rem], ecx
.l:
    mov ecx, [tls_usr_rem]
    test ecx, ecx
    jz .ok
    cmp ecx, 14000
    jbe .s1
    mov ecx, 14000
.s1:
    mov esi, [tls_usr_ptr]
    mov bl, 0x17                        ; application_data
    call tls_send_encrypted
    add [tls_usr_ptr], ecx
    sub [tls_usr_rem], ecx
    jmp .l
.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; tls_recv: EDI=dst, ECX=max_len, EDX=timeout_ticks -> EAX=bytes, CF=1 ok / CF=0 EOF
tls_recv:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    mov [tls_rx_max], ecx
    mov [tls_io_timeout], edx
    cmp byte [tls_active], 1
    jne .eof

    ; Serve buffered remainder from previous large record first
    mov eax, [tls_rem_len]
    sub eax, [tls_rem_pos]
    test eax, eax
    jnz .serve_rem

.next_rec:
    call tls_read_record
    jnc .eof
    cmp al, 0x17
    jne .eof
    call tls_decrypt_record
    jnc .eof
    cmp al, 0x16                        ; post-handshake NewSessionTicket — skip!
    je .next_rec
    cmp al, 0x15                        ; alert (close_notify etc.)
    je .eof
    cmp al, 0x17                        ; application_data
    jne .eof
    mov [tls_rem_len], ecx
    mov dword [tls_rem_pos], 0
    mov eax, ecx
    test eax, eax
    jz .next_rec

.serve_rem:
    mov ecx, [tls_rx_max]
    cmp eax, ecx
    jbe .cp
    mov eax, ecx
.cp:
    push eax
    mov esi, TLS_DEC_BUF
    add esi, [tls_rem_pos]
    mov ecx, eax
    rep movsb
    pop eax
    add [tls_rem_pos], eax
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret

.eof:
    xor eax, eax
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

tls_close:
    pushad
    cmp byte [tls_active], 1
    jne .tc
    mov esi, tls_close_alert
    mov ecx, 2
    mov bl, 0x15
    call tls_send_encrypted
.tc:
    mov byte [tls_active], 0
    call tcp_close
    popad
    ret

; ============================================================================
; 6. Boot Self-Tests (SHA-256 + HMAC-SHA256 + AES-128-GCM + X25519)
; ============================================================================
tls_selftest:
    pushad
    mov byte [tls_selftest_ok], 0
    mov byte [tls_st_step], 1

    ; 1. SHA-256("abc")
    mov esi, tls_st_abc
    mov ecx, 3
    mov edi, st_out
    call sha256_hash
    mov esi, st_out
    mov edi, st_exp_sha256_abc
    mov ecx, 32
    repe cmpsb
    jne .done

    ; 2. HMAC-SHA256 RFC 4231 TC2 ("Jefe", "what do ya want for nothing?")
    mov byte [tls_st_step], 2
    mov esi, st_hmac_key
    mov eax, 4
    mov edx, st_hmac_msg
    mov ecx, 28
    mov edi, st_out
    call hmac_sha256
    mov esi, st_out
    mov edi, st_exp_hmac2
    mov ecx, 32
    repe cmpsb
    jne .done

    ; 3. AES-128-GCM NIST SP 800-38D Test Case 4 (60B pt, 20B aad)
    mov byte [tls_st_step], 3
    mov dword [gcm_key], st_gcm_key
    mov dword [gcm_nonce], st_gcm_iv
    mov dword [gcm_aad], st_gcm_aad
    mov dword [gcm_aad_len], 20
    mov dword [gcm_in], st_gcm_pt
    mov dword [gcm_in_len], 60
    mov dword [gcm_out], st_gcm_ct_out
    mov dword [gcm_tag], st_gcm_tag_out
    mov byte [gcm_is_dec], 0
    call aes128_gcm_crypt
    jnc .done
    mov esi, st_gcm_tag_out
    mov edi, st_gcm_exp_tag
    mov ecx, 16
    repe cmpsb
    jne .done
    ; Round-trip decrypt
    mov byte [tls_st_step], 4
    mov dword [gcm_in], st_gcm_ct_out
    mov dword [gcm_out], st_gcm_pt_dec
    mov byte [gcm_is_dec], 1
    call aes128_gcm_crypt
    jnc .done
    mov esi, st_gcm_pt_dec
    mov edi, st_gcm_pt
    mov ecx, 60
    repe cmpsb
    jne .done

    ; 4. X25519 RFC 7748 Section 6.1 (Alice priv * Bob pub == shared secret)
    mov byte [tls_st_step], 5
    mov esi, st_x2_apriv
    mov edx, x25519_base9
    mov edi, st_out
    call x25519_scalarmult
    mov esi, st_out
    mov edi, st_x2_apub
    mov ecx, 32
    repe cmpsb
    jne .done

    mov byte [tls_st_step], 6
    mov esi, st_x2_apriv
    mov edx, st_x2_bpub
    mov edi, st_out
    call x25519_scalarmult
    mov esi, st_out
    mov edi, st_x2_exp_ss
    mov ecx, 32
    repe cmpsb
    jne .done

    mov byte [tls_st_step], 7
    mov byte [tls_selftest_ok], 1
.done:
    popad
    ret

; ============================================================================
; Constants & State
; ============================================================================
align 4
sha256_iv:
    dd 0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A
    dd 0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19

sha256_k:
    dd 0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5
    dd 0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3, 0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174
    dd 0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA
    dd 0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7, 0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967
    dd 0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13, 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85
    dd 0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070
    dd 0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3
    dd 0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208, 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2

x25519_base9:   dd 9, 0, 0, 0, 0, 0, 0, 0
x2_a24:         dd 121665, 0, 0, 0, 0, 0, 0, 0
tls_zero32:     times 32 db 0
tls_ccs_rec:    db 0x14, 0x03, 0x03, 0x00, 0x01, 0x01
tls_close_alert: db 0x01, 0x00

str_tls_derived: db "derived", 0
str_tls_chs:     db "c hs traffic", 0
str_tls_shs:     db "s hs traffic", 0
str_tls_cap:     db "c ap traffic", 0
str_tls_sap:     db "s ap traffic", 0
str_tls_key:     db "key", 0
str_tls_iv:      db "iv", 0
str_tls_fin:     db "finished", 0

; Test vectors
tls_st_abc:          db "abc"
st_exp_sha256_abc:
    db 0xBA,0x78,0x16,0xBF,0x8F,0x01,0xCF,0xEA,0x41,0x41,0x40,0xDE,0x5D,0xAE,0x22,0x23
    db 0xB0,0x03,0x61,0xA3,0x96,0x17,0x7A,0x9C,0xB4,0x10,0xFF,0x61,0xF2,0x00,0x15,0xAD
st_hmac_key:     db "Jefe"
st_hmac_msg:     db "what do ya want for nothing?"
st_exp_hmac2:
    db 0x5B,0xDC,0xC1,0x46,0xBF,0x60,0x75,0x4E,0x6A,0x04,0x24,0x26,0x08,0x95,0x75,0xC7
    db 0x5A,0x00,0x3F,0x08,0x9D,0x27,0x39,0x83,0x9D,0xEC,0x58,0xB9,0x64,0xEC,0x38,0x43
st_gcm_key:
    db 0xFE,0xFF,0xE9,0x92,0x86,0x65,0x73,0x1C,0x6D,0x6A,0x8F,0x94,0x67,0x30,0x83,0x08
st_gcm_iv:
    db 0xCA,0xFE,0xBA,0xBE,0xFA,0xCE,0xDB,0xAD,0xDE,0xCA,0xF8,0x88
st_gcm_aad:
    db 0xFE,0xED,0xFA,0xCE,0xDE,0xAD,0xBE,0xEF,0xFE,0xED,0xFA,0xCE,0xDE,0xAD,0xBE,0xEF
    db 0xAB,0xAD,0xDA,0xD2
st_gcm_pt:
    db 0xD9,0x31,0x32,0x25,0xF8,0x84,0x06,0xE5,0xA5,0x59,0x09,0xC5,0xAF,0xF5,0x26,0x9A
    db 0x86,0xA7,0xA9,0x53,0x15,0x34,0xF7,0xDA,0x2E,0x4C,0x30,0x3D,0x8A,0x31,0x8A,0x72
    db 0x1C,0x3C,0x0C,0x95,0x95,0x68,0x09,0x53,0x2F,0xCF,0x0E,0x24,0x49,0xA6,0xB5,0x25
    db 0xB1,0x6A,0xED,0xF5,0xAA,0x0D,0xE6,0x57,0xBA,0x63,0x7B,0x39
st_gcm_exp_tag:
    db 0x5B,0xC9,0x4F,0xBC,0x32,0x21,0xA5,0xDB,0x94,0xFA,0xE9,0x5A,0xE7,0x12,0x1A,0x47
st_x2_apriv:
    db 0x77,0x07,0x6D,0x0A,0x73,0x18,0xA5,0x7D,0x3C,0x16,0xC1,0x72,0x51,0xB2,0x66,0x45
    db 0xDF,0x4C,0x2F,0x87,0xEB,0xC0,0x99,0x2A,0xB1,0x77,0xFB,0xA5,0x1D,0xB9,0x2C,0x2A
st_x2_apub:
    db 0x85,0x20,0xF0,0x09,0x89,0x30,0xA7,0x54,0x74,0x8B,0x7D,0xDC,0xB4,0x3E,0xF7,0x5A
    db 0x0D,0xBF,0x3A,0x0D,0x26,0x38,0x1A,0xF4,0xEB,0xA4,0xA9,0x8E,0xAA,0x9B,0x4E,0x6A
st_x2_bpub:
    db 0xDE,0x9E,0xDB,0x7D,0x7B,0x7D,0xC1,0xB4,0xD3,0x5B,0x61,0xC2,0xEC,0xE4,0x35,0x37
    db 0x3F,0x83,0x43,0xC8,0x5B,0x78,0x67,0x4D,0xAD,0xFC,0x7E,0x14,0x6F,0x88,0x2B,0x4F
st_x2_exp_ss:
    db 0x4A,0x5D,0x9D,0x5B,0xA4,0xCE,0x2D,0xE1,0x72,0x8E,0x3B,0xF4,0x80,0x35,0x0F,0x25
    db 0xE0,0x7E,0x21,0xC9,0x47,0xD1,0x9E,0x33,0x76,0xF0,0x9B,0x3C,0x1E,0x16,0x17,0x42

; Runtime scratch & state
tls_selftest_ok:    db 0
tls_st_step:        db 0
tls_rx_max:         dd 0
tls_io_timeout:     dd 1000
tls_active:         db 0
tls_got_srv_pub:    db 0
tls_last_err:       dd 0
tls_tr_len:         dd 0
tls_hs_len:         dd 0
tls_pt_len:         dd 0
tls_rem_len:        dd 0
tls_rem_pos:        dd 0
tls_sni_ptr:        dd 0
tls_ch_len_ptr:     dd 0
tls_ext_len_ptr:    dd 0
tls_tx_in:          dd 0
tls_tx_in_len:      dd 0
tls_tx_ctype:       db 0
tls_usr_ptr:        dd 0
tls_usr_rem:        dd 0
tls_seq_tmp:        dq 0
tls_rx_seq:         dq 0
tls_tx_seq:         dq 0
tls_tx_key:         times 16 db 0
tls_tx_iv:          times 12 db 0
tls_rx_key:         times 16 db 0
tls_rx_iv:          times 12 db 0
tls_nonce_buf:      times 12 db 0
tls_client_rand:    times 32 db 0
tls_client_sid:     times 32 db 0
tls_client_priv:    times 32 db 0
tls_client_pub:     times 32 db 0
tls_server_pub:     times 32 db 0
tls_shared:         times 32 db 0
tls_empty_hash:     times 32 db 0
tls_early_sec:      times 32 db 0
tls_derived:        times 32 db 0
tls_hs_sec:         times 32 db 0
tls_master_sec:     times 32 db 0
tls_th:             times 32 db 0
tls_c_hs_sec:       times 32 db 0
tls_s_hs_sec:       times 32 db 0
tls_c_ap_sec:       times 32 db 0
tls_s_ap_sec:       times 32 db 0
tls_fin_key:        times 32 db 0
tls_calc_fin:       times 32 db 0
tls_cfin_msg:       times 36 db 0

s256_out:           dd 0
s256_msg:           dd 0
s256_len:           dd 0
s256_h:             times 8 dd 0
s256_a:             times 8 dd 0
s256_t1:            dd 0
s256_t2:            dd 0

hm2_out:            dd 0
hm2_msg:            dd 0
hm2_mlen:           dd 0
hm2_key:            dd 0
hm2_klen:           dd 0

hke_sec:            dd 0
hke_out:            dd 0
hke_olen:           dd 0
hke_ctx:            dd 0
hke_clen:           dd 0
hke_tmp:            times 32 db 0

gm_x_ptr:           dd 0
gm_h_ptr:           dd 0
gm_z:               times 16 db 0
gm_v:               times 16 db 0
gm_h:               times 16 db 0
gm_zero:            times 16 db 0
gm_j0:              times 16 db 0
gm_s0:              times 16 db 0
gm_cb:              times 16 db 0
gm_cb_ctr:          dd 0
gm_ks:              times 16 db 0
gm_blk:             times 16 db 0
gm_acc:             times 16 db 0
gm_lenblk:          times 16 db 0
gm_calc_tag:        times 16 db 0

gcm_key:            dd 0
gcm_nonce:          dd 0
gcm_aad:            dd 0
gcm_aad_len:        dd 0
gcm_in:             dd 0
gcm_in_len:         dd 0
gcm_out:            dd 0
gcm_tag:            dd 0
gcm_is_dec:         db 0

fe_m_a:             dd 0
fe_m_b:             dd 0
fe_m_out:           dd 0
fe_prod:            times 16 dd 0
fe_c_ptr:           dd 0
fe_tmp_c:           times 8 dd 0
fe_i_out:           dd 0
fe_iz:              times 8 dd 0
fe_ir:              times 8 dd 0

x2_out:             dd 0
x2_swap:            dd 0
x2_k:               times 8 dd 0
x2_x1:              times 8 dd 0
x2_x2:              times 8 dd 0
x2_z2:              times 8 dd 0
x2_x3:              times 8 dd 0
x2_z3:              times 8 dd 0
x2_A:               times 8 dd 0
x2_AA:              times 8 dd 0
x2_B:               times 8 dd 0
x2_BB:              times 8 dd 0
x2_E:               times 8 dd 0
x2_C:               times 8 dd 0
x2_D:               times 8 dd 0
x2_DA:              times 8 dd 0
x2_CB:              times 8 dd 0
x2_t1:              times 8 dd 0
x2_t2:              times 8 dd 0

tp_out:             dd 0
tp_ctr:             dd 1
tp_seed:            times 32 db 0

st_out:             times 32 db 0
st_gcm_tag_out:     times 16 db 0
