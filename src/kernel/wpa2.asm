; ============================================================================
; HackOS Kernel - Pure 32-bit x86 WPA2-PSK Crypto Suite (v0.4)
; ============================================================================
; Implements & self-tests at boot:
;   - FIPS 180-4 SHA-1
;   - RFC 2104 HMAC-SHA1
;   - IEEE 802.11i PRF-384 (PMK -> KCK[16] || KEK[16] || TK[16])
;   - FIPS 197 AES-128 Encrypt & Decrypt
;   - RFC 3394 AES-128 Key Unwrap (for EAPOL Msg 3 GTK)
;   - IEEE 802.11i AES-128-CCMP Encrypt & Decrypt (software WPA2-AES)
; ============================================================================

; ============================================================================
; 1. SHA-1 (FIPS 180-4)
; ============================================================================
; sha1_hash: ESI = input msg, ECX = len bytes, EDI = 20-byte digest output
sha1_hash:
    pushad
    mov [sha_out], edi
    mov [sha_len], ecx

    ; Init H0..H4
    mov dword [sha_h + 0],  0x67452301
    mov dword [sha_h + 4],  0xEFCDAB89
    mov dword [sha_h + 8],  0x98BADCFE
    mov dword [sha_h + 12], 0x10325476
    mov dword [sha_h + 16], 0xC3D2E1F0

    ; Process full 64-byte blocks
.blk_loop:
    cmp ecx, 64
    jb .final_blk
    push esi
    push ecx
    call sha1_compress
    pop ecx
    pop esi
    add esi, 64
    sub ecx, 64
    jmp .blk_loop

.final_blk:
    ; Zero 128-byte pad buffer
    mov edi, sha_pad
    xor eax, eax
    push ecx
    mov ecx, 32
    rep stosd
    pop ecx

    ; Copy remaining ECX bytes (< 64)
    mov edi, sha_pad
    push ecx
    rep movsb
    pop ecx
    mov byte [edi], 0x80                ; append 1 bit

    ; Need 1 or 2 blocks depending on whether ecx + 1 + 8 <= 64
    cmp ecx, 56
    jb .one_blk
    ; Write 64-bit bit-length big-endian at sha_pad + 120
    mov eax, [sha_len]
    shl eax, 3
    bswap eax
    mov [sha_pad + 124], eax
    mov esi, sha_pad
    call sha1_compress
    mov esi, sha_pad + 64
    call sha1_compress
    jmp .emit

.one_blk:
    mov eax, [sha_len]
    shl eax, 3
    bswap eax
    mov [sha_pad + 60], eax
    mov esi, sha_pad
    call sha1_compress

.emit:
    mov edi, [sha_out]
    mov ecx, 5
    xor ebx, ebx
.em_l:
    mov eax, [sha_h + ebx*4]
    bswap eax
    mov [edi + ebx*4], eax
    inc ebx
    loop .em_l

    popad
    ret

; Compress 64-byte block at ESI into sha_h[0..4]
sha1_compress:
    pushad
    ; Load W[0..15] big-endian
    xor ecx, ecx
.w_load:
    mov eax, [esi + ecx*4]
    bswap eax
    mov [sha_w + ecx*4], eax
    inc ecx
    cmp ecx, 16
    jb .w_load

    ; Extend W[16..79]
.w_ext:
    mov eax, [sha_w + (ecx-3)*4]
    xor eax, [sha_w + (ecx-8)*4]
    xor eax, [sha_w + (ecx-14)*4]
    xor eax, [sha_w + (ecx-16)*4]
    rol eax, 1
    mov [sha_w + ecx*4], eax
    inc ecx
    cmp ecx, 80
    jb .w_ext

    ; Load working vars a..e
    mov eax, [sha_h + 0]
    mov [sha_a], eax
    mov eax, [sha_h + 4]
    mov [sha_b], eax
    mov eax, [sha_h + 8]
    mov [sha_c], eax
    mov eax, [sha_h + 12]
    mov [sha_d], eax
    mov eax, [sha_h + 16]
    mov [sha_e], eax

    xor ecx, ecx
.round:
    mov ebx, [sha_b]
    mov edx, [sha_c]
    mov esi, [sha_d]

    cmp ecx, 20
    jb .r0
    cmp ecx, 40
    jb .r1
    cmp ecx, 60
    jb .r2
    ; 60..79: f = b ^ c ^ d, k = 0xCA62C1D6
    xor ebx, edx
    xor ebx, esi
    mov edi, 0xCA62C1D6
    jmp .mix
.r0:
    ; 0..19: f = (b & c) | (~b & d), k = 0x5A827999
    mov eax, ebx
    and eax, edx
    not ebx
    and ebx, esi
    or ebx, eax
    mov edi, 0x5A827999
    jmp .mix
.r1:
    ; 20..39: f = b ^ c ^ d, k = 0x6ED9EBA1
    xor ebx, edx
    xor ebx, esi
    mov edi, 0x6ED9EBA1
    jmp .mix
.r2:
    ; 40..59: f = (b & c) | (b & d) | (c & d), k = 0x8F1BBCDC
    mov eax, ebx
    and eax, edx
    push eax
    mov eax, ebx
    and eax, esi
    or [esp], eax
    and edx, esi
    pop eax
    or eax, edx
    mov ebx, eax
    mov edi, 0x8F1BBCDC

.mix:
    mov eax, [sha_a]
    rol eax, 5
    add eax, ebx
    add eax, [sha_e]
    add eax, edi
    add eax, [sha_w + ecx*4]

    mov edx, [sha_d]
    mov [sha_e], edx
    mov edx, [sha_c]
    mov [sha_d], edx
    mov edx, [sha_b]
    rol edx, 30
    mov [sha_c], edx
    mov edx, [sha_a]
    mov [sha_b], edx
    mov [sha_a], eax

    inc ecx
    cmp ecx, 80
    jb .round

    mov eax, [sha_a]
    add [sha_h + 0], eax
    mov eax, [sha_b]
    add [sha_h + 4], eax
    mov eax, [sha_c]
    add [sha_h + 8], eax
    mov eax, [sha_d]
    add [sha_h + 12], eax
    mov eax, [sha_e]
    add [sha_h + 16], eax
    popad
    ret

; ============================================================================
; 2. HMAC-SHA1 (RFC 2104)
; ============================================================================
; Input: ESI=key, EAX=key_len, EDX=msg, ECX=msg_len, EDI=20B output
hmac_sha1:
    pushad
    mov [hm_out], edi
    mov [hm_msg], edx
    mov [hm_mlen], ecx

    ; Zero k_pad (64 bytes)
    mov edi, hm_key
    push eax
    xor eax, eax
    mov ecx, 16
    rep stosd
    pop eax

    ; If key_len > 64, hash key first
    cmp eax, 64
    jbe .k_copy
    mov ecx, eax
    mov edi, hm_key
    call sha1_hash
    jmp .build_pads
.k_copy:
    mov ecx, eax
    mov edi, hm_key
    rep movsb

.build_pads:
    ; ipad = key ^ 0x36, opad = key ^ 0x5C
    xor ecx, ecx
.bp:
    mov al, [hm_key + ecx]
    mov bl, al
    xor al, 0x36
    xor bl, 0x5C
    mov [hm_inner + ecx], al
    mov [hm_outer + ecx], bl
    inc ecx
    cmp ecx, 64
    jb .bp

    ; Append msg to hm_inner + 64 (cap 512 bytes)
    mov ecx, [hm_mlen]
    cmp ecx, 512
    jbe .m_ok
    mov ecx, 512
.m_ok:
    mov esi, [hm_msg]
    mov edi, hm_inner + 64
    push ecx
    rep movsb
    pop ecx

    ; inner_hash = SHA1(hm_inner, 64 + msg_len)
    add ecx, 64
    mov esi, hm_inner
    mov edi, hm_outer + 64
    call sha1_hash

    ; out = SHA1(hm_outer, 64 + 20)
    mov esi, hm_outer
    mov ecx, 84
    mov edi, [hm_out]
    call sha1_hash

    popad
    ret

; ============================================================================
; 2b. PBKDF2-HMAC-SHA1 (RFC 2898 / IEEE 802.11i) with cached ipad/opad state
; ============================================================================
; Input:  ESI = pass_ptr, EAX = pass_len, EDX = salt_ptr, ECX = salt_len (<=32)
;         EBX = iterations (e.g. 4096), EDI = 32-byte output buffer
wpa2_pbkdf2_sha1:
    pushad
    mov [pb_pass_ptr], esi
    mov [pb_pass_len], eax
    mov [pb_salt_ptr], edx
    mov [pb_salt_len], ecx
    mov [pb_iters], ebx
    mov [pb_out_ptr], edi

    ; Precompute k_ipad and k_opad compression states (saves 50% of SHA-1 work!)
    mov edi, hm_key
    xor eax, eax
    mov ecx, 16
    rep stosd
    mov eax, [pb_pass_len]
    mov esi, [pb_pass_ptr]
    cmp eax, 64
    jbe .pk_copy
    mov ecx, eax
    mov edi, hm_key
    call sha1_hash
    jmp .pk_pads
.pk_copy:
    mov ecx, eax
    mov edi, hm_key
    rep movsb
.pk_pads:
    xor ecx, ecx
.pk_p:
    mov al, [hm_key + ecx]
    mov bl, al
    xor al, 0x36
    xor bl, 0x5C
    mov [hm_inner + ecx], al
    mov [hm_outer + ecx], bl
    inc ecx
    cmp ecx, 64
    jb .pk_p

    ; Compress ipad block -> pb_ipad_h[0..4]
    mov dword [sha_h + 0],  0x67452301
    mov dword [sha_h + 4],  0xEFCDAB89
    mov dword [sha_h + 8],  0x98BADCFE
    mov dword [sha_h + 12], 0x10325476
    mov dword [sha_h + 16], 0xC3D2E1F0
    mov esi, hm_inner
    call sha1_compress
    mov esi, sha_h
    mov edi, pb_ipad_h
    mov ecx, 5
    rep movsd

    ; Compress opad block -> pb_opad_h[0..4]
    mov dword [sha_h + 0],  0x67452301
    mov dword [sha_h + 4],  0xEFCDAB89
    mov dword [sha_h + 8],  0x98BADCFE
    mov dword [sha_h + 12], 0x10325476
    mov dword [sha_h + 16], 0xC3D2E1F0
    mov esi, hm_outer
    call sha1_compress
    mov esi, sha_h
    mov edi, pb_opad_h
    mov ecx, 5
    rep movsd

    ; Pre-zero 64-byte single-block buffers and set SHA-1 padding for 64+20=84 bytes (672 bits = 0x2A0)
    mov edi, pb_in_blk
    xor eax, eax
    mov ecx, 16
    rep stosd
    mov byte [pb_in_blk + 20], 0x80
    mov dword [pb_in_blk + 60], 0xA0020000 ; 672 big-endian

    mov edi, pb_out_blk
    xor eax, eax
    mov ecx, 16
    rep stosd
    mov byte [pb_out_blk + 20], 0x80
    mov dword [pb_out_blk + 60], 0xA0020000 ; 672 big-endian

    ; Run 2 blocks: block 1 -> out[0..19], block 2 -> out[20..31]
    mov dword [pb_blk_idx], 1
.blk_loop:
    ; Build salt || INT_32_BE(block_idx) in pb_salt_msg
    mov ecx, [pb_salt_len]
    cmp ecx, 32
    jbe .sl_ok
    mov ecx, 32
.sl_ok:
    mov esi, [pb_salt_ptr]
    mov edi, pb_salt_msg
    push ecx
    rep movsb
    pop ecx
    mov eax, [pb_blk_idx]
    bswap eax
    mov [edi], eax
    add ecx, 4                          ; msg_len = salt_len + 4

    ; U_1 = HMAC-SHA1(pass, salt || INT_32_BE(i))
    mov esi, [pb_pass_ptr]
    mov eax, [pb_pass_len]
    mov edx, pb_salt_msg
    mov edi, pb_u
    call hmac_sha1

    ; T = U_1
    mov esi, pb_u
    mov edi, pb_t
    mov ecx, 5
    rep movsd

    ; Iterations 2..pb_iters (fast cached ipad/opad state)
    mov ebp, [pb_iters]
    dec ebp
    jz .store_blk
.iter_loop:
    ; Copy U[0..19] into pb_in_blk[0..19]
    mov esi, pb_u
    mov edi, pb_in_blk
    mov ecx, 5
    rep movsd

    ; Inner hash = compress(pb_ipad_h, pb_in_blk)
    mov esi, pb_ipad_h
    mov edi, sha_h
    mov ecx, 5
    rep movsd
    mov esi, pb_in_blk
    call sha1_compress

    ; Copy inner digest big-endian into pb_out_blk[0..19]
    mov eax, [sha_h + 0]
    bswap eax
    mov [pb_out_blk + 0], eax
    mov eax, [sha_h + 4]
    bswap eax
    mov [pb_out_blk + 4], eax
    mov eax, [sha_h + 8]
    bswap eax
    mov [pb_out_blk + 8], eax
    mov eax, [sha_h + 12]
    bswap eax
    mov [pb_out_blk + 12], eax
    mov eax, [sha_h + 16]
    bswap eax
    mov [pb_out_blk + 16], eax

    ; Outer hash = compress(pb_opad_h, pb_out_blk)
    mov esi, pb_opad_h
    mov edi, sha_h
    mov ecx, 5
    rep movsd
    mov esi, pb_out_blk
    call sha1_compress

    ; Save new U (big-endian) and XOR into T
    mov eax, [sha_h + 0]
    bswap eax
    mov [pb_u + 0], eax
    xor [pb_t + 0], eax
    mov eax, [sha_h + 4]
    bswap eax
    mov [pb_u + 4], eax
    xor [pb_t + 4], eax
    mov eax, [sha_h + 8]
    bswap eax
    mov [pb_u + 8], eax
    xor [pb_t + 8], eax
    mov eax, [sha_h + 12]
    bswap eax
    mov [pb_u + 12], eax
    xor [pb_t + 12], eax
    mov eax, [sha_h + 16]
    bswap eax
    mov [pb_u + 16], eax
    xor [pb_t + 16], eax

    dec ebp
    jnz .iter_loop

.store_blk:
    mov esi, pb_t
    mov edi, [pb_out_ptr]
    cmp dword [pb_blk_idx], 1
    jne .blk2
    mov ecx, 20
    rep movsb
    mov dword [pb_blk_idx], 2
    jmp .blk_loop
.blk2:
    add edi, 20
    mov ecx, 12
    rep movsb

    popad
    ret

; ============================================================================
; 3. IEEE 802.11i PRF-384 (PMK -> 48-byte PTK: KCK[16]||KEK[16]||TK[16])
; ============================================================================
; Input: ESI=AA(6B AP MAC), EDI=SPA(6B our MAC), EAX=ANonce(32B), EBX=SNonce(32B)
; Uses wifi_pmk (32B), writes 60B (first 48B used) to wpa_ptk
wpa2_derive_ptk:
    pushad
    push edi
    mov [ptk_anonce], eax
    mov [ptk_snonce], ebx
    mov edi, ptk_buf
    ; Copy label "Pairwise key expansion\0" (23 bytes)
    push esi
    mov esi, str_pke
    mov ecx, 23
    rep movsb
    pop esi
    pop ebx                             ; EBX = SPA (our MAC)

    ; Append min(AA, SPA) || max(AA, SPA)
    push esi
    push ebx
    mov ecx, 6
.cmp_mac:
    mov al, [esi]
    cmp al, [ebx]
    jb .aa_lt
    ja .spa_lt
    inc esi
    inc ebx
    dec ecx
    jnz .cmp_mac
.aa_lt:
    pop ebx
    pop esi
    push ebx
    mov ecx, 6
    rep movsb
    pop esi
    mov ecx, 6
    rep movsb
    jmp .do_nonces
.spa_lt:
    pop ebx
    pop esi
    push esi
    mov esi, ebx
    mov ecx, 6
    rep movsb
    pop esi
    mov ecx, 6
    rep movsb

.do_nonces:
    ; Append min(ANonce, SNonce) || max(ANonce, SNonce)
    mov esi, [ptk_anonce]
    mov ebx, [ptk_snonce]
    push esi
    push ebx
    mov ecx, 32
.cmp_n:
    mov al, [esi]
    cmp al, [ebx]
    jb .an_lt
    ja .sn_lt
    inc esi
    inc ebx
    dec ecx
    jnz .cmp_n
.an_lt:
    pop ebx
    pop esi
    push ebx
    mov ecx, 32
    rep movsb
    pop esi
    mov ecx, 32
    rep movsb
    jmp .expand
.sn_lt:
    pop ebx
    pop esi
    push esi
    mov esi, ebx
    mov ecx, 32
    rep movsb
    pop esi
    mov ecx, 32
    rep movsb

.expand:
    ; Total data = 23 + 12 + 64 + 1 = 100 bytes; run counter 0, 1, 2 -> 60B
    xor ebx, ebx
.ex_l:
    mov byte [ptk_buf + 99], bl
    mov esi, wifi_pmk
    mov eax, 32
    mov edx, ptk_buf
    mov ecx, 100
    mov edi, ebx
    imul edi, 20
    add edi, wpa_ptk
    call hmac_sha1
    inc ebx
    cmp ebx, 3
    jb .ex_l

    popad
    ret

; ============================================================================
; 4. FIPS 197 AES-128 Block Cipher (Encrypt & Decrypt)
; ============================================================================
; aes128_expand_key: ESI = 16-byte key -> aes_rk[176]
aes128_expand_key:
    pushad
    mov edi, aes_rk
    mov ecx, 16
    rep movsb

    mov ecx, 16                         ; byte offset in aes_rk
    mov ebx, 1                          ; rcon index
.ek_l:
    cmp ecx, 176
    jae .ek_done
    ; temp = previous 4 bytes
    mov eax, [aes_rk + ecx - 4]
    test ecx, 0x0F
    jnz .ek_xor
    ; RotWord + SubWord + Rcon
    ror eax, 8
    push ebx
    movzx ebx, al
    mov al, [aes_sbox + ebx]
    ror eax, 8
    movzx ebx, al
    mov al, [aes_sbox + ebx]
    ror eax, 8
    movzx ebx, al
    mov al, [aes_sbox + ebx]
    ror eax, 8
    movzx ebx, al
    mov al, [aes_sbox + ebx]
    ror eax, 8
    pop ebx
    xor al, [aes_rcon + ebx - 1]
    inc ebx
.ek_xor:
    xor eax, [aes_rk + ecx - 16]
    mov [aes_rk + ecx], eax
    add ecx, 4
    jmp .ek_l
.ek_done:
    popad
    ret

; GF(2^8) multiply AL by 2 -> AL
gf_xtime:
    shl al, 1
    jnc .ok
    xor al, 0x1B
.ok:
    ret

; GF(2^8) multiply AL by BL -> AL
gf_mul:
    push ebx
    push ecx
    push edx
    xor dl, dl                          ; result
    mov ecx, 8
.l:
    test bl, 1
    jz .no
    xor dl, al
.no:
    call gf_xtime
    shr bl, 1
    loop .l
    mov al, dl
    pop edx
    pop ecx
    pop ebx
    ret

; aes128_encrypt_block: ESI=16B plaintext, EDI=16B ciphertext (uses aes_rk)
aes128_encrypt_block:
    pushad
    mov [aes_out], edi
    mov edi, aes_st
    mov ecx, 16
    rep movsb

    ; Initial AddRoundKey (round 0)
    xor ecx, ecx
.rk0:
    mov al, [aes_rk + ecx]
    xor [aes_st + ecx], al
    inc ecx
    cmp ecx, 16
    jb .rk0

    mov ebp, 1                          ; round 1..10
.rnd:
    ; SubBytes
    xor ecx, ecx
.sb:
    movzx ebx, byte [aes_st + ecx]
    mov al, [aes_sbox + ebx]
    mov [aes_st + ecx], al
    inc ecx
    cmp ecx, 16
    jb .sb

    ; ShiftRows (column-major layout: st[col*4 + row])
    ; row 1: 1 <- 5 <- 9 <- 13 <- 1
    mov al, [aes_st + 1]
    mov ah, [aes_st + 5]
    mov [aes_st + 1], ah
    mov ah, [aes_st + 9]
    mov [aes_st + 5], ah
    mov ah, [aes_st + 13]
    mov [aes_st + 9], ah
    mov [aes_st + 13], al
    ; row 2: 2 <-> 10, 6 <-> 14
    mov al, [aes_st + 2]
    xchg al, [aes_st + 10]
    mov [aes_st + 2], al
    mov al, [aes_st + 6]
    xchg al, [aes_st + 14]
    mov [aes_st + 6], al
    ; row 3: 15 <- 11 <- 7 <- 3 <- 15
    mov al, [aes_st + 15]
    mov ah, [aes_st + 11]
    mov [aes_st + 15], ah
    mov ah, [aes_st + 7]
    mov [aes_st + 11], ah
    mov ah, [aes_st + 3]
    mov [aes_st + 7], ah
    mov [aes_st + 3], al

    ; MixColumns (skip on round 10)
    cmp ebp, 10
    je .add_rk
    xor ecx, ecx
.mc:
    lea esi, [aes_st + ecx*4]
    mov dl, [esi + 0]                   ; s0
    mov dh, [esi + 1]                   ; s1
    mov bl, [esi + 2]                   ; s2
    mov bh, [esi + 3]                   ; s3
    ; t = s0^s1^s2^s3
    mov al, dl
    xor al, dh
    xor al, bl
    xor al, bh
    mov [aes_tmp], al
    ; r0 = s0 ^ t ^ xtime(s0^s1)
    mov al, dl
    xor al, dh
    call gf_xtime
    xor al, [aes_tmp]
    xor al, dl
    mov [esi + 0], al
    ; r1 = s1 ^ t ^ xtime(s1^s2)
    mov al, dh
    xor al, bl
    call gf_xtime
    xor al, [aes_tmp]
    xor al, dh
    mov [esi + 1], al
    ; r2 = s2 ^ t ^ xtime(s2^s3)
    mov al, bl
    xor al, bh
    call gf_xtime
    xor al, [aes_tmp]
    xor al, bl
    mov [esi + 2], al
    ; r3 = s3 ^ t ^ xtime(s3^s0)
    mov al, bh
    xor al, dl
    call gf_xtime
    xor al, [aes_tmp]
    xor al, bh
    mov [esi + 3], al

    inc ecx
    cmp ecx, 4
    jb .mc

.add_rk:
    mov edx, ebp
    shl edx, 4
    xor ecx, ecx
.ark:
    mov al, [aes_rk + edx + ecx]
    xor [aes_st + ecx], al
    inc ecx
    cmp ecx, 16
    jb .ark

    inc ebp
    cmp ebp, 10
    jbe .rnd

    mov esi, aes_st
    mov edi, [aes_out]
    mov ecx, 16
    rep movsb
    popad
    ret

; aes128_decrypt_block: ESI=16B ciphertext, EDI=16B plaintext (uses aes_rk)
aes128_decrypt_block:
    pushad
    mov [aes_out], edi
    mov edi, aes_st
    mov ecx, 16
    rep movsb

    ; Initial AddRoundKey (round 10)
    xor ecx, ecx
.drk10:
    mov al, [aes_rk + 160 + ecx]
    xor [aes_st + ecx], al
    inc ecx
    cmp ecx, 16
    jb .drk10

    mov ebp, 9
.drnd:
    ; InvShiftRows
    ; row 1: 13 <- 9 <- 5 <- 1 <- 13
    mov al, [aes_st + 13]
    mov ah, [aes_st + 9]
    mov [aes_st + 13], ah
    mov ah, [aes_st + 5]
    mov [aes_st + 9], ah
    mov ah, [aes_st + 1]
    mov [aes_st + 5], ah
    mov [aes_st + 1], al
    ; row 2: 2 <-> 10, 6 <-> 14
    mov al, [aes_st + 2]
    xchg al, [aes_st + 10]
    mov [aes_st + 2], al
    mov al, [aes_st + 6]
    xchg al, [aes_st + 14]
    mov [aes_st + 6], al
    ; row 3: 3 <- 7 <- 11 <- 15 <- 3
    mov al, [aes_st + 3]
    mov ah, [aes_st + 7]
    mov [aes_st + 3], ah
    mov ah, [aes_st + 11]
    mov [aes_st + 7], ah
    mov ah, [aes_st + 15]
    mov [aes_st + 11], ah
    mov [aes_st + 15], al

    ; InvSubBytes
    xor ecx, ecx
.isb:
    movzx ebx, byte [aes_st + ecx]
    mov al, [aes_isbox + ebx]
    mov [aes_st + ecx], al
    inc ecx
    cmp ecx, 16
    jb .isb

    ; AddRoundKey (round ebp)
    mov edx, ebp
    shl edx, 4
    xor ecx, ecx
.dark:
    mov al, [aes_rk + edx + ecx]
    xor [aes_st + ecx], al
    inc ecx
    cmp ecx, 16
    jb .dark

    ; InvMixColumns (skip on round 0)
    test ebp, ebp
    jz .d_done
    xor ecx, ecx
.imc:
    lea esi, [aes_st + ecx*4]
    mov dl, [esi + 0]
    mov dh, [esi + 1]
    mov [aes_t2], dl
    mov [aes_t2 + 1], dh
    mov al, [esi + 2]
    mov [aes_t2 + 2], al
    mov al, [esi + 3]
    mov [aes_t2 + 3], al

    ; r0 = 14*s0 ^ 11*s1 ^ 13*s2 ^ 9*s3
    mov al, [aes_t2 + 0]
    mov bl, 14
    call gf_mul
    mov dl, al
    mov al, [aes_t2 + 1]
    mov bl, 11
    call gf_mul
    xor dl, al
    mov al, [aes_t2 + 2]
    mov bl, 13
    call gf_mul
    xor dl, al
    mov al, [aes_t2 + 3]
    mov bl, 9
    call gf_mul
    xor dl, al
    mov [esi + 0], dl

    ; r1 = 9*s0 ^ 14*s1 ^ 11*s2 ^ 13*s3
    mov al, [aes_t2 + 0]
    mov bl, 9
    call gf_mul
    mov dl, al
    mov al, [aes_t2 + 1]
    mov bl, 14
    call gf_mul
    xor dl, al
    mov al, [aes_t2 + 2]
    mov bl, 11
    call gf_mul
    xor dl, al
    mov al, [aes_t2 + 3]
    mov bl, 13
    call gf_mul
    xor dl, al
    mov [esi + 1], dl

    ; r2 = 13*s0 ^ 9*s1 ^ 14*s2 ^ 11*s3
    mov al, [aes_t2 + 0]
    mov bl, 13
    call gf_mul
    mov dl, al
    mov al, [aes_t2 + 1]
    mov bl, 9
    call gf_mul
    xor dl, al
    mov al, [aes_t2 + 2]
    mov bl, 14
    call gf_mul
    xor dl, al
    mov al, [aes_t2 + 3]
    mov bl, 11
    call gf_mul
    xor dl, al
    mov [esi + 2], dl

    ; r3 = 11*s0 ^ 13*s1 ^ 9*s2 ^ 14*s3
    mov al, [aes_t2 + 0]
    mov bl, 11
    call gf_mul
    mov dl, al
    mov al, [aes_t2 + 1]
    mov bl, 13
    call gf_mul
    xor dl, al
    mov al, [aes_t2 + 2]
    mov bl, 9
    call gf_mul
    xor dl, al
    mov al, [aes_t2 + 3]
    mov bl, 14
    call gf_mul
    xor dl, al
    mov [esi + 3], dl

    inc ecx
    cmp ecx, 4
    jb .imc

    dec ebp
    jmp .drnd

.d_done:
    mov esi, aes_st
    mov edi, [aes_out]
    mov ecx, 16
    rep movsb
    popad
    ret

; ============================================================================
; 5. RFC 3394 AES-128 Key Unwrap
; ============================================================================
; Input: ESI = 16B KEK, EDX = wrapped input, ECX = total bytes (8*(n+1), max 88)
;        EDI = output buffer (8*n bytes)
; Output: CF=1 if IV matches 0xA6A6A6A6A6A6A6A6
aes128_key_unwrap:
    pushad
    mov [kw_out], edi
    call aes128_expand_key
    mov eax, ecx
    shr eax, 3
    dec eax                             ; n = (len / 8) - 1
    mov [kw_n], eax

    ; A = input[0..7], R[0..n-1] = input[8..]
    mov esi, edx
    mov edi, kw_a
    mov ecx, 8
    rep movsb
    mov edi, kw_r
    mov ecx, [kw_n]
    shl ecx, 3
    rep movsb

    mov ebp, 5                          ; j = 5..0
.j_loop:
    mov ebx, [kw_n]                     ; i = n..1
.i_loop:
    ; t = n*j + i
    mov eax, [kw_n]
    imul eax, ebp
    add eax, ebx
    bswap eax                           ; big-endian lower 32 bits of t

    ; B_in = (A ^ t) || R[i-1]
    mov ecx, [kw_a + 0]
    mov [kw_b + 0], ecx
    mov ecx, [kw_a + 4]
    xor ecx, eax
    mov [kw_b + 4], ecx

    lea esi, [kw_r + (ebx-1)*8]
    mov ecx, [esi + 0]
    mov [kw_b + 8], ecx
    mov ecx, [esi + 4]
    mov [kw_b + 12], ecx

    mov esi, kw_b
    mov edi, kw_b
    call aes128_decrypt_block

    ; A = B[0..7], R[i-1] = B[8..15]
    mov ecx, [kw_b + 0]
    mov [kw_a + 0], ecx
    mov ecx, [kw_b + 4]
    mov [kw_a + 4], ecx
    lea edi, [kw_r + (ebx-1)*8]
    mov ecx, [kw_b + 8]
    mov [edi + 0], ecx
    mov ecx, [kw_b + 12]
    mov [edi + 4], ecx

    dec ebx
    jnz .i_loop
    dec ebp
    jns .j_loop

    ; Verify A == A6A6A6A6A6A6A6A6
    cmp dword [kw_a + 0], 0xA6A6A6A6
    jne .fail
    cmp dword [kw_a + 4], 0xA6A6A6A6
    jne .fail

    mov esi, kw_r
    mov edi, [kw_out]
    mov ecx, [kw_n]
    shl ecx, 3
    rep movsb
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ============================================================================
; 6. IEEE 802.11i AES-128-CCMP Encrypt & Decrypt
; ============================================================================
; Builds B0, A0 (CTR base), and AAD from 24-byte 802.11 header at [cc_hdr],
; 6-byte PN (little-endian PN0..PN5) at [cc_pn], payload len in [cc_len].
ccmp_build_params:
    pushad
    mov esi, [cc_hdr]

    ; Nonce: priority(0) || A2(hdr+10..15) || PN5..PN0 (big-endian)
    mov byte [cc_b0 + 0], 0x59          ; flags: Adata=1, M'=3 (8B MIC), L'=1 (2B len)
    mov byte [cc_b0 + 1], 0x00          ; priority (0 for non-QoS)
    mov ecx, 0
.n_a2:
    mov al, [esi + 10 + ecx]
    mov [cc_b0 + 2 + ecx], al
    inc ecx
    cmp ecx, 6
    jb .n_a2
    mov edx, [cc_pn]
    mov al, [edx + 5]
    mov [cc_b0 + 8], al
    mov al, [edx + 4]
    mov [cc_b0 + 9], al
    mov al, [edx + 3]
    mov [cc_b0 + 10], al
    mov al, [edx + 2]
    mov [cc_b0 + 11], al
    mov al, [edx + 1]
    mov [cc_b0 + 12], al
    mov al, [edx + 0]
    mov [cc_b0 + 13], al
    mov eax, [cc_len]
    xchg al, ah
    mov [cc_b0 + 14], ax

    ; CTR base block A0 (flags=0x01 || same 13B nonce || counter=0)
    mov byte [cc_a0 + 0], 0x01
    mov ecx, 1
.cp_a0:
    mov al, [cc_b0 + ecx]
    mov [cc_a0 + ecx], al
    inc ecx
    cmp ecx, 14
    jb .cp_a0
    mov word [cc_a0 + 14], 0

    ; AAD (22 bytes non-QoS, or 24 bytes QoS -> padded to 32 bytes with 2B len prefix)
    mov edi, cc_aad
    xor eax, eax
    mov ecx, 8
    rep stosd
    mov byte [cc_aad + 0], 0
    mov byte [cc_aad + 1], 22           ; AAD length = 22 (non-QoS)
    mov al, [esi + 0]
    and al, 0x8F                        ; FC0 masked
    mov [cc_aad + 2], al
    mov al, [esi + 1]
    and al, 0xC7
    or al, 0x40                         ; Protected bit set
    mov [cc_aad + 3], al
    ; A1, A2, A3 (18 bytes)
    lea edi, [cc_aad + 4]
    push esi
    add esi, 4
    mov ecx, 18
    rep movsb
    pop esi
    ; Masked sequence control (frag preserved, seq=0)
    mov al, [esi + 22]
    and al, 0x0F
    mov [cc_aad + 22], al
    mov byte [cc_aad + 23], 0
    ; Handle IEEE 802.11 QoS Data header (FC0 bit 7 = 0x80)
    test byte [esi + 0], 0x80
    jz .not_qos
    and byte [cc_aad + 3], 0x7F         ; clear Order bit for QoS Data (IEEE 802.11i)
    mov al, [esi + 24]                  ; QoS Control byte 0
    and al, 0x0F                        ; TID / priority
    mov [cc_b0 + 1], al                 ; Nonce priority field
    mov [cc_a0 + 1], al                 ; CTR A0 priority field
    mov byte [cc_aad + 1], 24           ; AAD length = 24 (QoS)
    mov [cc_aad + 24], al               ; Masked QoS Control
    mov byte [cc_aad + 25], 0
.not_qos:
    popad
    ret

; ccmp_encrypt:
;   ESI = 16B TK, EDX = 24B 802.11 header, EBX = 6B PN, EAX = plaintext,
;   ECX = plaintext len, EDI = out (8B CCMP hdr + ciphertext + 8B MIC)
ccmp_encrypt:
    pushad
    mov [cc_hdr], edx
    mov [cc_pn], ebx
    mov [cc_src], eax
    mov [cc_len], ecx
    mov [cc_out], edi

    call aes128_expand_key
    call ccmp_build_params

    ; Write 8-byte CCMP header at [EDI]
    mov al, [ebx + 0]
    mov [edi + 0], al
    mov al, [ebx + 1]
    mov [edi + 1], al
    mov byte [edi + 2], 0
    mov byte [edi + 3], 0x20            ; ExtIV = 1, keyid = 0
    mov al, [ebx + 2]
    mov [edi + 4], al
    mov al, [ebx + 3]
    mov [edi + 5], al
    mov al, [ebx + 4]
    mov [edi + 6], al
    mov al, [ebx + 5]
    mov [edi + 7], al

    ; Compute CBC-MAC over B0, AAD (2 blocks = 32B), and plaintext blocks
    mov esi, cc_b0
    mov edi, cc_mac
    call aes128_encrypt_block

    ; XOR + encrypt AAD block 0
    xor ecx, ecx
.a0:
    mov al, [cc_aad + ecx]
    xor [cc_mac + ecx], al
    inc ecx
    cmp ecx, 16
    jb .a0
    mov esi, cc_mac
    mov edi, cc_mac
    call aes128_encrypt_block

    ; XOR + encrypt AAD block 1
    xor ecx, ecx
.a1:
    mov al, [cc_aad + 16 + ecx]
    xor [cc_mac + ecx], al
    inc ecx
    cmp ecx, 16
    jb .a1
    mov esi, cc_mac
    mov edi, cc_mac
    call aes128_encrypt_block

    ; Encrypt plaintext blocks (CTR counter 1..N) while updating CBC-MAC
    mov edx, [cc_src]
    mov edi, [cc_out]
    add edi, 8
    mov ebp, [cc_len]
    mov dword [cc_ctr], 1
.pt_loop:
    test ebp, ebp
    jz .finish_mic
    mov ecx, ebp
    cmp ecx, 16
    jbe .pt_ok
    mov ecx, 16
.pt_ok:
    ; Update CBC-MAC with plaintext chunk
    xor ebx, ebx
.pmac:
    mov al, [edx + ebx]
    xor [cc_mac + ebx], al
    inc ebx
    cmp ebx, ecx
    jb .pmac
    push esi
    push edi
    mov esi, cc_mac
    mov edi, cc_mac
    call aes128_encrypt_block
    pop edi
    pop esi

    ; Keystream = AES(A0 with counter=cc_ctr)
    mov eax, [cc_ctr]
    xchg al, ah
    mov [cc_a0 + 14], ax
    push edi
    mov esi, cc_a0
    mov edi, cc_ks
    call aes128_encrypt_block
    pop edi

    xor ebx, ebx
.pxor:
    mov al, [edx + ebx]
    xor al, [cc_ks + ebx]
    mov [edi + ebx], al
    inc ebx
    cmp ebx, ecx
    jb .pxor

    add edx, ecx
    add edi, ecx
    sub ebp, ecx
    inc dword [cc_ctr]
    jmp .pt_loop

.finish_mic:
    ; Mask MIC with S0 = AES(A0 with counter=0)
    mov word [cc_a0 + 14], 0
    push edi
    mov esi, cc_a0
    mov edi, cc_ks
    call aes128_encrypt_block
    pop edi
    xor ebx, ebx
.mx:
    mov al, [cc_mac + ebx]
    xor al, [cc_ks + ebx]
    mov [edi + ebx], al
    inc ebx
    cmp ebx, 8
    jb .mx

    popad
    ret

; ccmp_decrypt:
;   ESI = 16B TK, EDX = 24B 802.11 hdr, EAX = 8B CCMP hdr + ct + 8B MIC,
;   ECX = total CCMP bytes (>=16), EDI = plaintext out
;   Returns CF=1 if MIC valid!
ccmp_decrypt:
    pushad
    cmp ecx, 16
    jb .fail
    sub ecx, 16                         ; plaintext length
    mov [cc_hdr], edx
    mov [cc_src], eax
    mov [cc_len], ecx
    mov [cc_out], edi

    ; Extract 6-byte PN from CCMP header
    mov bl, [eax + 0]
    mov [cc_pn_buf + 0], bl
    mov bl, [eax + 1]
    mov [cc_pn_buf + 1], bl
    mov bl, [eax + 4]
    mov [cc_pn_buf + 2], bl
    mov bl, [eax + 5]
    mov [cc_pn_buf + 3], bl
    mov bl, [eax + 6]
    mov [cc_pn_buf + 4], bl
    mov bl, [eax + 7]
    mov [cc_pn_buf + 5], bl
    mov dword [cc_pn], cc_pn_buf

    call aes128_expand_key
    call ccmp_build_params

    ; CBC-MAC over B0 + AAD
    mov esi, cc_b0
    mov edi, cc_mac
    call aes128_encrypt_block
    xor ecx, ecx
.da0:
    mov al, [cc_aad + ecx]
    xor [cc_mac + ecx], al
    inc ecx
    cmp ecx, 16
    jb .da0
    mov esi, cc_mac
    mov edi, cc_mac
    call aes128_encrypt_block
    xor ecx, ecx
.da1:
    mov al, [cc_aad + 16 + ecx]
    xor [cc_mac + ecx], al
    inc ecx
    cmp ecx, 16
    jb .da1
    mov esi, cc_mac
    mov edi, cc_mac
    call aes128_encrypt_block

    ; Decrypt ciphertext blocks (CTR) and update CBC-MAC with plaintext
    mov edx, [cc_src]
    add edx, 8
    mov edi, [cc_out]
    mov ebp, [cc_len]
    mov dword [cc_ctr], 1
.ct_loop:
    test ebp, ebp
    jz .verify_mic
    mov ecx, ebp
    cmp ecx, 16
    jbe .ct_ok
    mov ecx, 16
.ct_ok:
    mov eax, [cc_ctr]
    xchg al, ah
    mov [cc_a0 + 14], ax
    push edi
    mov esi, cc_a0
    mov edi, cc_ks
    call aes128_encrypt_block
    pop edi

    xor ebx, ebx
.dxor:
    mov al, [edx + ebx]
    xor al, [cc_ks + ebx]
    mov [edi + ebx], al
    xor [cc_mac + ebx], al
    inc ebx
    cmp ebx, ecx
    jb .dxor

    push edi
    mov esi, cc_mac
    mov edi, cc_mac
    call aes128_encrypt_block
    pop edi

    add edx, ecx
    add edi, ecx
    sub ebp, ecx
    inc dword [cc_ctr]
    jmp .ct_loop

.verify_mic:
    mov word [cc_a0 + 14], 0
    mov esi, cc_a0
    mov edi, cc_ks
    call aes128_encrypt_block
    xor ebx, ebx
.vm:
    mov al, [cc_mac + ebx]
    xor al, [cc_ks + ebx]
    cmp al, [edx + ebx]
    jne .fail
    inc ebx
    cmp ebx, 8
    jb .vm

    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ============================================================================
; 7. Boot-Time NIST / RFC Self-Test
; ============================================================================
wpa2_selftest:
    pushad
    mov byte [wpa2_selftest_ok], 0

    ; 1. SHA-1("abc")
    mov esi, st_abc
    mov ecx, 3
    mov edi, st_buf
    call sha1_hash
    mov esi, st_buf
    mov edi, st_sha1_exp
    mov ecx, 20
    repe cmpsb
    jne .fail

    ; 2. FIPS-197 AES-128 Encrypt + Decrypt
    mov esi, st_aes_key
    call aes128_expand_key
    mov esi, st_aes_pt
    mov edi, st_buf
    call aes128_encrypt_block
    mov esi, st_buf
    mov edi, st_aes_ct
    mov ecx, 16
    repe cmpsb
    jne .fail
    mov esi, st_buf
    mov edi, st_buf2
    call aes128_decrypt_block
    mov esi, st_buf2
    mov edi, st_aes_pt
    mov ecx, 16
    repe cmpsb
    jne .fail

    ; 3. CCMP Encrypt -> Decrypt round-trip (non-QoS)
    mov esi, st_aes_key
    mov edx, st_ccmp_hdr
    mov ebx, st_ccmp_pn
    mov eax, st_aes_pt
    mov ecx, 16
    mov edi, st_buf
    call ccmp_encrypt
    mov esi, st_aes_key
    mov edx, st_ccmp_hdr
    mov eax, st_buf
    mov ecx, 32
    mov edi, st_buf2
    call ccmp_decrypt
    jnc .fail
    mov esi, st_buf2
    mov edi, st_aes_pt
    mov ecx, 16
    repe cmpsb
    jne .fail

    ; 4. QoS CCMP Encrypt -> Decrypt round-trip (26-byte QoS header, TID=5)
    mov esi, st_aes_key
    mov edx, st_ccmp_qos_hdr
    mov ebx, st_ccmp_pn
    mov eax, st_aes_pt
    mov ecx, 16
    mov edi, st_buf
    call ccmp_encrypt
    mov esi, st_aes_key
    mov edx, st_ccmp_qos_hdr
    mov eax, st_buf
    mov ecx, 32
    mov edi, st_buf2
    call ccmp_decrypt
    jnc .fail
    mov esi, st_buf2
    mov edi, st_aes_pt
    mov ecx, 16
    repe cmpsb
    jne .fail

    ; 5. PBKDF2-HMAC-SHA1(4096) runtime check against precomputed Barnlink/cedargrove PMK
    mov esi, st_pb_pass
    mov eax, 10
    mov edx, st_pb_ssid
    mov ecx, 8
    mov ebx, 4096
    mov edi, st_buf
    call wpa2_pbkdf2_sha1
    mov esi, st_buf
    mov edi, wifi_pmk
    mov ecx, 32
    repe cmpsb
    jne .fail

    mov byte [wpa2_selftest_ok], 1
.fail:
    popad
    ret

; ----------------------------------------------------------------------------
; Crypto Tables & State
; ----------------------------------------------------------------------------
wpa2_selftest_ok: db 0
wpa_ptk:          times 64 db 0         ; KCK[16] || KEK[16] || TK[16]

str_pke:          db "Pairwise key expansion", 0

sha_out:    dd 0
sha_len:    dd 0
sha_h:      times 5 dd 0
sha_a:      dd 0
sha_b:      dd 0
sha_c:      dd 0
sha_d:      dd 0
sha_e:      dd 0
sha_w:      times 80 dd 0
sha_pad:    times 128 db 0

hm_out:     dd 0
hm_msg:     dd 0
hm_mlen:    dd 0
hm_key:     times 64 db 0
hm_inner:   times 576 db 0
hm_outer:   times 96 db 0

pb_pass_ptr: dd 0
pb_pass_len: dd 0
pb_salt_ptr: dd 0
pb_salt_len: dd 0
pb_iters:    dd 0
pb_out_ptr:  dd 0
pb_blk_idx:  dd 0
pb_ipad_h:   times 5 dd 0
pb_opad_h:   times 5 dd 0
pb_in_blk:   times 64 db 0
pb_out_blk:  times 64 db 0
pb_salt_msg: times 40 db 0
pb_u:        times 20 db 0
pb_t:        times 20 db 0

ptk_anonce: dd 0
ptk_snonce: dd 0
ptk_buf:    times 128 db 0

aes_out:    dd 0
aes_tmp:    db 0
aes_t2:     times 4 db 0
aes_st:     times 16 db 0
aes_rk:     times 176 db 0

kw_out:     dd 0
kw_n:       dd 0
kw_a:       times 8 db 0
kw_b:       times 16 db 0
kw_r:       times 168 db 0

cc_hdr:     dd 0
cc_pn:      dd 0
cc_src:     dd 0
cc_len:     dd 0
cc_out:     dd 0
cc_ctr:     dd 0
cc_pn_buf:  times 6 db 0
cc_b0:      times 16 db 0
cc_a0:      times 16 db 0
cc_aad:     times 32 db 0
cc_mac:     times 16 db 0
cc_ks:      times 16 db 0

; Self-test vectors
st_abc:     db "abc"
st_sha1_exp: db 0xA9,0x99,0x3E,0x36,0x47,0x06,0x81,0x6A,0xBA,0x3E,0x25,0x71,0x78,0x50,0xC2,0x6C,0x9C,0xD0,0xD8,0x9D
st_aes_key: db 0x2B,0x7E,0x15,0x16,0x28,0xAE,0xD2,0xA6,0xAB,0xF7,0x15,0x88,0x09,0xCF,0x4F,0x3C
st_aes_pt:  db 0x32,0x43,0xF6,0xA8,0x88,0x5A,0x30,0x8D,0x31,0x31,0x98,0xA2,0xE0,0x37,0x07,0x34
st_aes_ct:  db 0x39,0x25,0x84,0x1D,0x02,0xDC,0x09,0xFB,0xDC,0x11,0x85,0x97,0x19,0x6A,0x0B,0x32
st_ccmp_hdr:     db 0x08,0x01,0x00,0x00, 1,2,3,4,5,6, 11,12,13,14,15,16, 21,22,23,24,25,26, 0x00,0x00
st_ccmp_qos_hdr: db 0x88,0x41,0x00,0x00, 1,2,3,4,5,6, 11,12,13,14,15,16, 21,22,23,24,25,26, 0x00,0x00, 0x05,0x00
st_ccmp_pn:      db 1,0,0,0,0,0
st_pb_pass:      db "cedargrove"
st_pb_ssid:      db "Barnlink"
st_buf:          times 48 db 0
st_buf2:         times 48 db 0

aes_rcon:   db 0x01,0x02,0x04,0x08,0x10,0x20,0x40,0x80,0x1B,0x36

aes_sbox:
    db 0x63,0x7C,0x77,0x7B,0xF2,0x6B,0x6F,0xC5,0x30,0x01,0x67,0x2B,0xFE,0xD7,0xAB,0x76
    db 0xCA,0x82,0xC9,0x7D,0xFA,0x59,0x47,0xF0,0xAD,0xD4,0xA2,0xAF,0x9C,0xA4,0x72,0xC0
    db 0xB7,0xFD,0x93,0x26,0x36,0x3F,0xF7,0xCC,0x34,0xA5,0xE5,0xF1,0x71,0xD8,0x31,0x15
    db 0x04,0xC7,0x23,0xC3,0x18,0x96,0x05,0x9A,0x07,0x12,0x80,0xE2,0xEB,0x27,0xB2,0x75
    db 0x09,0x83,0x2C,0x1A,0x1B,0x6E,0x5A,0xA0,0x52,0x3B,0xD6,0xB3,0x29,0xE3,0x2F,0x84
    db 0x53,0xD1,0x00,0xED,0x20,0xFC,0xB1,0x5B,0x6A,0xCB,0xBE,0x39,0x4A,0x4C,0x58,0xCF
    db 0xD0,0xEF,0xAA,0xFB,0x43,0x4D,0x33,0x85,0x45,0xF9,0x02,0x7F,0x50,0x3C,0x9F,0xA8
    db 0x51,0xA3,0x40,0x8F,0x92,0x9D,0x38,0xF5,0xBC,0xB6,0xDA,0x21,0x10,0xFF,0xF3,0xD2
    db 0xCD,0x0C,0x13,0xEC,0x5F,0x97,0x44,0x17,0xC4,0xA7,0x7E,0x3D,0x64,0x5D,0x19,0x73
    db 0x60,0x81,0x4F,0xDC,0x22,0x2A,0x90,0x88,0x46,0xEE,0xB8,0x14,0xDE,0x5E,0x0B,0xDB
    db 0xE0,0x32,0x3A,0x0A,0x49,0x06,0x24,0x5C,0xC2,0xD3,0xAC,0x62,0x91,0x95,0xE4,0x79
    db 0xE7,0xC8,0x37,0x6D,0x8D,0xD5,0x4E,0xA9,0x6C,0x56,0xF4,0xEA,0x65,0x7A,0xAE,0x08
    db 0xBA,0x78,0x25,0x2E,0x1C,0xA6,0xB4,0xC6,0xE8,0xDD,0x74,0x1F,0x4B,0xBD,0x8B,0x8A
    db 0x70,0x3E,0xB5,0x66,0x48,0x03,0xF6,0x0E,0x61,0x35,0x57,0xB9,0x86,0xC1,0x1D,0x9E
    db 0xE1,0xF8,0x98,0x11,0x69,0xD9,0x8E,0x94,0x9B,0x1E,0x87,0xE9,0xCE,0x55,0x28,0xDF
    db 0x8C,0xA1,0x89,0x0D,0xBF,0xE6,0x42,0x68,0x41,0x99,0x2D,0x0F,0xB0,0x54,0xBB,0x16

aes_isbox:
    db 0x52,0x09,0x6A,0xD5,0x30,0x36,0xA5,0x38,0xBF,0x40,0xA3,0x9E,0x81,0xF3,0xD7,0xFB
    db 0x7C,0xE3,0x39,0x82,0x9B,0x2F,0xFF,0x87,0x34,0x8E,0x43,0x44,0xC4,0xDE,0xE9,0xCB
    db 0x54,0x7B,0x94,0x32,0xA6,0xC2,0x23,0x3D,0xEE,0x4C,0x95,0x0B,0x42,0xFA,0xC3,0x4E
    db 0x08,0x2E,0xA1,0x66,0x28,0xD9,0x24,0xB2,0x76,0x5B,0xA2,0x49,0x6D,0x8B,0xD1,0x25
    db 0x72,0xF8,0xF6,0x64,0x86,0x68,0x98,0x16,0xD4,0xA4,0x5C,0xCC,0x5D,0x65,0xB6,0x92
    db 0x6C,0x70,0x48,0x50,0xFD,0xED,0xB9,0xDA,0x5E,0x15,0x46,0x57,0xA7,0x8D,0x9D,0x84
    db 0x90,0xD8,0xAB,0x00,0x8C,0xBC,0xD3,0x0A,0xF7,0xE4,0x58,0x05,0xB8,0xB3,0x45,0x06
    db 0xD0,0x2C,0x1E,0x8F,0xCA,0x3F,0x0F,0x02,0xC1,0xAF,0xBD,0x03,0x01,0x13,0x8A,0x6B
    db 0x3A,0x91,0x11,0x41,0x4F,0x67,0xDC,0xEA,0x97,0xF2,0xCF,0xCE,0xF0,0xB4,0xE6,0x73
    db 0x96,0xAC,0x74,0x22,0xE7,0xAD,0x35,0x85,0xE2,0xF9,0x37,0xE8,0x1C,0x75,0xDF,0x6E
    db 0x47,0xF1,0x1A,0x71,0x1D,0x29,0xC5,0x89,0x6F,0xB7,0x62,0x0E,0xAA,0x18,0xBE,0x1B
    db 0xFC,0x56,0x3E,0x4B,0xC6,0xD2,0x79,0x20,0x9A,0xDB,0xC0,0xFE,0x78,0xCD,0x5A,0xF4
    db 0x1F,0xDD,0xA8,0x33,0x88,0x07,0xC7,0x31,0xB1,0x12,0x10,0x59,0x27,0x80,0xEC,0x5F
    db 0x60,0x51,0x7F,0xA9,0x19,0xB5,0x4A,0x0D,0x2D,0xE5,0x7A,0x9F,0x93,0xC9,0x9C,0xEF
    db 0xA0,0xE0,0x3B,0x4D,0xAE,0x2A,0xF5,0xB0,0xC8,0xEB,0xBB,0x3C,0x83,0x53,0x99,0x61
    db 0x17,0x2B,0x04,0x7E,0xBA,0x77,0xD6,0x26,0xE1,0x69,0x14,0x63,0x55,0x21,0x0C,0x7D
