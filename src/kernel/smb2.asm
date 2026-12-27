; ============================================================================
; HackOS 95 - Native SMB2 / Samba LAN Share Client + NTLMv2 Auth (v0.13.5)
; ============================================================================
; Implements:
;   - RFC 1320 MD4, RFC 1321 MD5, RFC 2104 HMAC-MD5 + boot self-test
;   - SPNEGO ASN.1 DER wrapper (NTLMSSP OID 1.3.6.1.4.1.311.2.2.10)
;   - Genuine NTLMv2 authentication (plus Guest/Anonymous)
;   - SMB2.0.2 / 2.1.0 over NetBIOS-TCP (port 445 or host:port):
;       NEGOTIATE, SESSION_SETUP (R1/R2), TREE_CONNECT, CREATE,
;       QUERY_DIRECTORY (FileIdBothDirectoryInformation 0x25),
;       READ (up to 32 KB/chunk), CLOSE, TREE_DISCONNECT, LOGOFF
;
; All large buffers live in high RAM at SMB_RAM_BASE (0x01780000).
; ============================================================================

SMB_MAX_DIR_ENTS    equ 256
SMB_DIR_ENT_SZ      equ 128             ; +0:name[96], +96:sz_lo, +100:sz_hi, +104:attrs, +108:is_dir
SMB_READ_CHUNK      equ 16384
SMB_MAX_HOSTS       equ 32
SMB_HOST_ENT_SZ     equ 64              ; +0:ip, +4:name[32], +36:ip_str[16], +52:flags, +54:port
SMB_MAX_SHARES      equ 64
SMB_SHARE_ENT_SZ    equ 96              ; +0:name[48], +48:comment[40], +88:type
SMB_MAX_CANDS       equ 64
SMB_CAND_ENT_SZ     equ 12              ; +0:ip(4B), +4:mac(6B), +10:flags, +11:pad

; Scratch offsets inside SMB_WORK_BUF (64 KB)
SMBW_PAD            equ 0x0000          ; 2 KB hash padding buffer
SMBW_HMAC_IN        equ 0x0800          ; 4 KB HMAC-MD5 inner buffer
SMBW_U16_A          equ 0x1800          ; 1 KB UTF-16LE temp A
SMBW_U16_B          equ 0x1C00          ; 2 KB UTF-16LE / NTLMv2 temp B
SMBW_BLOB           equ 0x2400          ; 2 KB NTLMv2 temp blob
SMBW_TINFO          equ 0x2C00          ; 2 KB Server TargetInfo copy
SMBW_NTLMSSP        equ 0x3400          ; 4 KB NTLMSSP Type 1/3 staging
SMBW_PATH_REL       equ 0x4400          ; 512 B ASCII relative path
SMBW_UNC_ASC        equ 0x4600          ; 256 B ASCII \\host\share
SMBW_CANDS          equ 0x5000          ; 64 x 12 B ARP/NBNS scan candidates
SMBW_NBNS_TX        equ 0x5400          ; 64 B NBNS query packet
SMBW_RPC_TX         equ 0x5500          ; 512 B DCE/RPC request staging

; ----------------------------------------------------------------------------
; smb_init: clears state & seeds defaults
; ----------------------------------------------------------------------------
smb_init:
    pushad
    mov byte [smb_connected], 0
    mov byte [smb_suspended], 0
    mov byte [smb_crypto_ok], 0
    mov word [smb_dialect], 0
    mov word [smb_port], 445
    mov dword [smb_max_read], SMB_READ_CHUNK
    mov dword [smb_tree_id], 0
    mov dword [smb_session_lo], 0
    mov dword [smb_session_hi], 0
    mov dword [smb_msg_id_lo], 0
    mov dword [smb_msg_id_hi], 0
    mov dword [smb_dir_count], 0
    mov dword [smb_dir_scroll], 0
    mov dword [smb_dir_sel], 0
    mov dword [smb_host_count], 0
    mov dword [smb_host_scroll], 0
    mov dword [smb_host_sel], 0
    mov dword [smb_share_count], 0
    mov dword [smb_share_scroll], 0
    mov dword [smb_share_sel], 0
    mov byte [smb_ui_view], 0
    mov byte [smb_srv_name], 0
    mov byte [smb_cwd], 0
    mov byte [smb_host], 0
    mov byte [smb_share], 0
    mov byte [smb_user], 0
    mov byte [smb_pass], 0
    mov dword [smb_status_ptr], str_smb_st_idle
    mov dword [smb_last_nt], 0
    popad
    ret

; ----------------------------------------------------------------------------
; RFC 1320 MD4 (little-endian): ESI=msg, ECX=len, EDI=out16
; ----------------------------------------------------------------------------
md4_hash:
    pushad
    mov [mh_out], edi
    cmp ecx, 1980
    jbe .len_ok
    mov ecx, 1980
.len_ok:
    ; Copy message + 0x80 + zero pad + 64-bit LE bit length into SMBW_PAD
    mov edi, SMB_WORK_BUF + SMBW_PAD
    push ecx
    rep movsb
    pop ecx
    mov byte [edi], 0x80
    inc edi
    mov eax, ecx
    inc eax                             ; bytes so far
    and eax, 63
    mov edx, 56
    sub edx, eax
    jae .pad_ok
    add edx, 64
.pad_ok:
    push ecx
    mov ecx, edx
    xor eax, eax
    rep stosb
    pop ecx
    mov eax, ecx
    shl eax, 3                          ; bits low
    stosd
    xor eax, eax                        ; bits high
    stosd
    sub edi, SMB_WORK_BUF + SMBW_PAD
    mov [mh_plen], edi

    ; Init state A,B,C,D
    mov dword [mh_a], 0x67452301
    mov dword [mh_b], 0xEFCDAB89
    mov dword [mh_c], 0x98BADCFE
    mov dword [mh_d], 0x10325476

    mov esi, SMB_WORK_BUF + SMBW_PAD
    mov ebp, [mh_plen]
    shr ebp, 6                          ; number of 64-byte blocks
.blk:
    test ebp, ebp
    jz .done
    mov eax, [mh_a]
    mov [mh_aa], eax
    mov eax, [mh_b]
    mov [mh_bb], eax
    mov eax, [mh_c]
    mov [mh_cc], eax
    mov eax, [mh_d]
    mov [mh_dd], eax

    ; Round 1 (16 ops): F(x,y,z) = (x&y)|(~x&z)
    xor ecx, ecx
.r1:
    movzx ebx, byte [md4_idx1 + ecx]
    mov edx, [esi + ebx*4]
    mov eax, [mh_b]
    and eax, [mh_c]
    mov ebx, [mh_b]
    not ebx
    and ebx, [mh_d]
    or eax, ebx
    add eax, [mh_a]
    add eax, edx
    push ecx
    mov cl, [md4_s1 + ecx]
    rol eax, cl
    pop ecx
    call .rot_regs
    inc ecx
    cmp ecx, 16
    jb .r1

    ; Round 2 (16 ops): G(x,y,z) = (x&y)|(x&z)|(y&z) + 0x5A827999
    xor ecx, ecx
.r2:
    movzx ebx, byte [md4_idx2 + ecx]
    mov edx, [esi + ebx*4]
    mov eax, [mh_b]
    and eax, [mh_c]
    mov ebx, [mh_b]
    and ebx, [mh_d]
    or eax, ebx
    mov ebx, [mh_c]
    and ebx, [mh_d]
    or eax, ebx
    add eax, [mh_a]
    add eax, edx
    add eax, 0x5A827999
    push ecx
    mov cl, [md4_s2 + ecx]
    rol eax, cl
    pop ecx
    call .rot_regs
    inc ecx
    cmp ecx, 16
    jb .r2

    ; Round 3 (16 ops): H(x,y,z) = x^y^z + 0x6ED9EBA1
    xor ecx, ecx
.r3:
    movzx ebx, byte [md4_idx3 + ecx]
    mov edx, [esi + ebx*4]
    mov eax, [mh_b]
    xor eax, [mh_c]
    xor eax, [mh_d]
    add eax, [mh_a]
    add eax, edx
    add eax, 0x6ED9EBA1
    push ecx
    mov cl, [md4_s3 + ecx]
    rol eax, cl
    pop ecx
    call .rot_regs
    inc ecx
    cmp ecx, 16
    jb .r3

    mov eax, [mh_aa]
    add [mh_a], eax
    mov eax, [mh_bb]
    add [mh_b], eax
    mov eax, [mh_cc]
    add [mh_c], eax
    mov eax, [mh_dd]
    add [mh_d], eax
    add esi, 64
    dec ebp
    jmp .blk

.rot_regs:
    push ebx
    mov ebx, [mh_d]
    mov [mh_a], ebx
    mov ebx, [mh_c]
    mov [mh_d], ebx
    mov ebx, [mh_b]
    mov [mh_c], ebx
    mov [mh_b], eax
    pop ebx
    ret

.done:
    mov edi, [mh_out]
    mov eax, [mh_a]
    mov [edi + 0], eax
    mov eax, [mh_b]
    mov [edi + 4], eax
    mov eax, [mh_c]
    mov [edi + 8], eax
    mov eax, [mh_d]
    mov [edi + 12], eax
    popad
    ret

; ----------------------------------------------------------------------------
; RFC 1321 MD5 (little-endian): ESI=msg, ECX=len, EDI=out16
; ----------------------------------------------------------------------------
md5_hash:
    pushad
    mov [mh_out], edi
    cmp ecx, 1980
    jbe .len_ok
    mov ecx, 1980
.len_ok:
    mov edi, SMB_WORK_BUF + SMBW_PAD
    push ecx
    rep movsb
    pop ecx
    mov byte [edi], 0x80
    inc edi
    mov eax, ecx
    inc eax
    and eax, 63
    mov edx, 56
    sub edx, eax
    jae .pad_ok
    add edx, 64
.pad_ok:
    push ecx
    mov ecx, edx
    xor eax, eax
    rep stosb
    pop ecx
    mov eax, ecx
    shl eax, 3
    stosd
    xor eax, eax
    stosd
    sub edi, SMB_WORK_BUF + SMBW_PAD
    mov [mh_plen], edi

    mov dword [mh_a], 0x67452301
    mov dword [mh_b], 0xEFCDAB89
    mov dword [mh_c], 0x98BADCFE
    mov dword [mh_d], 0x10325476

    mov esi, SMB_WORK_BUF + SMBW_PAD
    mov ebp, [mh_plen]
    shr ebp, 6
.blk:
    test ebp, ebp
    jz .done
    mov eax, [mh_a]
    mov [mh_aa], eax
    mov eax, [mh_b]
    mov [mh_bb], eax
    mov eax, [mh_c]
    mov [mh_cc], eax
    mov eax, [mh_d]
    mov [mh_dd], eax

    xor ecx, ecx
.step:
    cmp ecx, 16
    jae .s2
    ; F = (B & C) | (~B & D), g = i
    mov eax, [mh_b]
    and eax, [mh_c]
    mov ebx, [mh_b]
    not ebx
    and ebx, [mh_d]
    or eax, ebx
    mov ebx, ecx
    jmp .mix
.s2:
    cmp ecx, 32
    jae .s3
    ; G = (D & B) | (~D & C), g = (5*i + 1) & 15
    mov eax, [mh_d]
    and eax, [mh_b]
    mov ebx, [mh_d]
    not ebx
    and ebx, [mh_c]
    or eax, ebx
    imul ebx, ecx, 5
    inc ebx
    and ebx, 15
    jmp .mix
.s3:
    cmp ecx, 48
    jae .s4
    ; H = B ^ C ^ D, g = (3*i + 5) & 15
    mov eax, [mh_b]
    xor eax, [mh_c]
    xor eax, [mh_d]
    imul ebx, ecx, 3
    add ebx, 5
    and ebx, 15
    jmp .mix
.s4:
    ; I = C ^ (B | ~D), g = (7*i) & 15
    mov eax, [mh_d]
    not eax
    or eax, [mh_b]
    xor eax, [mh_c]
    imul ebx, ecx, 7
    and ebx, 15
.mix:
    add eax, [mh_a]
    add eax, [md5_k + ecx*4]
    add eax, [esi + ebx*4]
    push ecx
    mov cl, [md5_s + ecx]
    rol eax, cl
    pop ecx
    add eax, [mh_b]
    mov ebx, [mh_d]
    mov [mh_a], ebx
    mov ebx, [mh_c]
    mov [mh_d], ebx
    mov ebx, [mh_b]
    mov [mh_c], ebx
    mov [mh_b], eax
    inc ecx
    cmp ecx, 64
    jb .step

    mov eax, [mh_aa]
    add [mh_a], eax
    mov eax, [mh_bb]
    add [mh_b], eax
    mov eax, [mh_cc]
    add [mh_c], eax
    mov eax, [mh_dd]
    add [mh_d], eax
    add esi, 64
    dec ebp
    jmp .blk

.done:
    mov edi, [mh_out]
    mov eax, [mh_a]
    mov [edi + 0], eax
    mov eax, [mh_b]
    mov [edi + 4], eax
    mov eax, [mh_c]
    mov [edi + 8], eax
    mov eax, [mh_d]
    mov [edi + 12], eax
    popad
    ret

; ----------------------------------------------------------------------------
; RFC 2104 HMAC-MD5: ESI=key, EAX=klen, EDX=msg, ECX=mlen, EDI=out16
; ----------------------------------------------------------------------------
hmac_md5:
    pushad
    mov [hm5_out], edi
    mov [hm5_msg], edx
    mov [hm5_mlen], ecx
    mov [hm5_key], esi
    mov [hm5_klen], eax

    ; Zero k0 (64 B)
    mov edi, hm5_k0
    xor eax, eax
    mov ecx, 16
    rep stosd

    cmp dword [hm5_klen], 64
    jbe .cp_key
    mov esi, [hm5_key]
    mov ecx, [hm5_klen]
    mov edi, hm5_k0
    call md5_hash
    jmp .pads
.cp_key:
    mov esi, [hm5_key]
    mov edi, hm5_k0
    mov ecx, [hm5_klen]
    rep movsb

.pads:
    ; inner = (k0 ^ 0x36) || msg
    mov edi, SMB_WORK_BUF + SMBW_HMAC_IN
    xor ecx, ecx
.ip:
    mov al, [hm5_k0 + ecx]
    xor al, 0x36
    mov [edi + ecx], al
    inc ecx
    cmp ecx, 64
    jb .ip
    add edi, 64
    mov esi, [hm5_msg]
    mov ecx, [hm5_mlen]
    rep movsb
    mov esi, SMB_WORK_BUF + SMBW_HMAC_IN
    mov ecx, [hm5_mlen]
    add ecx, 64
    mov edi, hm5_inner
    call md5_hash

    ; outer = (k0 ^ 0x5C) || inner(16)
    mov edi, hm5_opad
    xor ecx, ecx
.op:
    mov al, [hm5_k0 + ecx]
    xor al, 0x5C
    mov [edi + ecx], al
    inc ecx
    cmp ecx, 64
    jb .op
    mov esi, hm5_inner
    lea edi, [hm5_opad + 64]
    mov ecx, 16
    rep movsb
    mov esi, hm5_opad
    mov ecx, 80
    mov edi, [hm5_out]
    call md5_hash
    popad
    ret

; ----------------------------------------------------------------------------
; smb_selftest: verifies MD4, MD5, and RFC 2202 HMAC-MD5 at boot
; ----------------------------------------------------------------------------
smb_selftest:
    pushad
    mov byte [smb_crypto_ok], 0

    ; 1. MD4("abc") == a448017a...
    mov esi, str_st_abc
    mov ecx, 3
    mov edi, hm5_inner
    call md4_hash
    cmp dword [hm5_inner + 0], 0x7A0148A4
    jne .fail

    ; 2. MD5("abc") == 90015098...
    mov esi, str_st_abc
    mov ecx, 3
    mov edi, hm5_inner
    call md5_hash
    cmp dword [hm5_inner + 0], 0x98500190
    jne .fail

    ; 3. HMAC-MD5(0x0b*16, "Hi There") == 9294727a...
    ; Note: store key in SMBW_U16_A (NOT hm5_k0, which hmac_md5 zeroes!)
    mov edi, SMB_WORK_BUF + SMBW_U16_A
    mov al, 0x0B
    mov ecx, 16
    rep stosb
    mov esi, SMB_WORK_BUF + SMBW_U16_A
    mov eax, 16
    mov edx, str_st_hithere
    mov ecx, 8
    mov edi, hm5_inner
    call hmac_md5
    cmp dword [hm5_inner + 0], 0x7A729492
    jne .fail

    ; 4. RFC 4231 Test Vector 1: HMAC-SHA256(0x0b*20, "Hi There") == b0344c61...
    mov edi, SMB_WORK_BUF + SMBW_U16_A
    mov al, 0x0B
    mov ecx, 20
    rep stosb
    mov esi, SMB_WORK_BUF + SMBW_U16_A
    mov eax, 20
    mov edx, str_st_hithere
    mov ecx, 8
    mov edi, smb_sig_tmp
    call smb_hmac_sha256
    cmp dword [smb_sig_tmp + 0], 0x614C34B0
    jne .fail

    mov byte [smb_crypto_ok], 1
.fail:
    popad
    ret

; ----------------------------------------------------------------------------
; smb_hmac_sha256: RFC 2104 / RFC 4231 HMAC-SHA256 (up to 4000 B message)
; Input: ESI=key, EAX=klen, EDX=msg, ECX=mlen, EDI=out32
; ----------------------------------------------------------------------------
smb_hmac_sha256:
    pushad
    mov [smb_h2_out], edi
    mov [smb_h2_msg], edx
    mov [smb_h2_mlen], ecx
    mov [smb_h2_key], esi
    mov [smb_h2_klen], eax

    ; Zero smb_h2_k0 (64 B)
    mov edi, smb_h2_k0
    xor eax, eax
    mov ecx, 16
    rep stosd

    cmp dword [smb_h2_klen], 64
    jbe .cp_k
    mov esi, [smb_h2_key]
    mov ecx, [smb_h2_klen]
    mov edi, smb_h2_k0
    call sha256_hash
    jmp .pads
.cp_k:
    mov esi, [smb_h2_key]
    mov edi, smb_h2_k0
    mov ecx, [smb_h2_klen]
    rep movsb

.pads:
    ; inner = (k0 ^ 0x36) || msg
    mov edi, SMB_WORK_BUF + SMBW_HMAC_IN
    xor ecx, ecx
.ip:
    mov al, [smb_h2_k0 + ecx]
    xor al, 0x36
    mov [edi + ecx], al
    inc ecx
    cmp ecx, 64
    jb .ip
    add edi, 64
    mov esi, [smb_h2_msg]
    mov ecx, [smb_h2_mlen]
    cmp ecx, 4000
    jbe .ml_ok
    mov ecx, 4000
.ml_ok:
    push ecx
    rep movsb
    pop ecx
    add ecx, 64
    mov esi, SMB_WORK_BUF + SMBW_HMAC_IN
    mov edi, smb_h2_in
    call sha256_hash

    ; outer = (k0 ^ 0x5C) || inner(32)
    mov edi, smb_h2_opad
    xor ecx, ecx
.op:
    mov al, [smb_h2_k0 + ecx]
    xor al, 0x5C
    mov [edi + ecx], al
    inc ecx
    cmp ecx, 64
    jb .op
    mov esi, smb_h2_in
    lea edi, [smb_h2_opad + 64]
    mov ecx, 32
    rep movsb
    mov esi, smb_h2_opad
    mov ecx, 96
    mov edi, [smb_h2_out]
    call sha256_hash
    popad
    ret

; Returns CF=1, EAX = IPv4 BE if ESI is dotted-quad "a.b.c.d"
smb_parse_ip:
    push ebx
    push ecx
    push edx
    push esi
    xor edx, edx
    xor ebx, ebx
.oct:
    xor eax, eax
    xor ecx, ecx
.dg:
    mov ch, [esi]
    cmp ch, '0'
    jb .end_oct
    cmp ch, '9'
    ja .end_oct
    imul eax, 10
    sub ch, '0'
    push ecx
    movzx ecx, ch
    add eax, ecx
    pop ecx
    inc cl
    inc esi
    jmp .dg
.end_oct:
    test cl, cl
    jz .fail
    cmp eax, 255
    ja .fail
    push ecx
    mov ecx, edx
    shl ecx, 3
    shl eax, cl
    or ebx, eax
    pop ecx
    inc edx
    cmp edx, 4
    je .chk_end
    cmp byte [esi], '.'
    jne .fail
    inc esi
    jmp .oct
.chk_end:
    cmp byte [esi], 0
    jne .fail
    mov eax, ebx
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.fail:
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; ----------------------------------------------------------------------------
; UTF-16LE Conversion Helpers
; ----------------------------------------------------------------------------
; smb_ascii_to_u16: ESI=ascii_z, EDI=dst, BL=uppercase(0|1) -> EAX=byte_len
smb_ascii_to_u16:
    push ecx
    push esi
    push edi
    xor ecx, ecx
.l:
    lodsb
    test al, al
    jz .d
    test bl, bl
    jz .st
    cmp al, 'a'
    jb .st
    cmp al, 'z'
    ja .st
    sub al, 32
.st:
    mov [edi], al
    mov byte [edi + 1], 0
    add edi, 2
    add ecx, 2
    jmp .l
.d:
    mov eax, ecx
    pop edi
    pop esi
    pop ecx
    ret

; smb_u16_to_ascii: ESI=u16, ECX=byte_len, EDI=dst, EDX=max_chars -> NUL-term
; smb_u16_to_ascii: ESI=u16, ECX=byte_len, EDI=dst, EDX=max_chars -> NUL-term
smb_u16_to_ascii:
    pushad
    shr ecx, 1                          ; char count
    dec edx
    xor ebx, ebx
.l:
    test ecx, ecx
    jz .d
    cmp ebx, edx
    jae .d
    mov ax, [esi]
    test ax, ax
    jz .d
    test ah, ah
    jz .asc_chk
    cmp ax, 0x2013                      ; en-dash
    je .dash
    cmp ax, 0x2014                      ; em-dash
    je .dash
    mov al, '?'
    jmp .store
.dash:
    mov al, '-'
    jmp .store
.asc_chk:
    cmp al, 32
    jb .qmark
    cmp al, 126
    jbe .store
.qmark:
    mov al, '?'
.store:
    mov [edi + ebx], al
    add esi, 2
    inc ebx
    dec ecx
    jmp .l
.d:
    mov byte [edi + ebx], 0
    popad
    ret

; ----------------------------------------------------------------------------
; Host[:port] Parser & SMB2 Header / NetBIOS Framing
; ----------------------------------------------------------------------------
smb_parse_host_port:
    pushad
    mov word [smb_port], 445
    mov esi, smb_host
.sk_sp:
    cmp byte [esi], ' '
    jne .sp_ok
    inc esi
    jmp .sk_sp
.sp_ok:
    mov edi, smb_host_clean
    xor ecx, ecx
.l:
    lodsb
    test al, al
    jz .hd
    cmp al, ' '
    je .hd
    cmp al, ':'
    je .port
    cmp ecx, 62
    jae .hd
    mov [edi], al
    inc edi
    inc ecx
    jmp .l
.port:
    mov byte [edi], 0
    xor eax, eax
.pl:
    lodsb
    test al, al
    jz .pd
    cmp al, '0'
    jb .pd
    cmp al, '9'
    ja .pd
    sub al, '0'
    movzx edx, al
    push edx
    mov eax, [smb_port_tmp]
    imul eax, 10
    pop edx
    add eax, edx
    mov [smb_port_tmp], eax
    jmp .pl
.pd:
    mov eax, [smb_port_tmp]
    mov dword [smb_port_tmp], 0
    test eax, eax
    jz .done
    mov [smb_port], ax
    jmp .done
.hd:
    mov byte [edi], 0
.done:
    popad
    ret

; smb_init_hdr: AX = cmd, ECX = CreditCharge (0 or 1)
smb_init_hdr:
    pushad
    mov edi, SMB_TX_BUF + 4             ; leave 4B NetBIOS prefix at +0
    push eax
    push ecx
    xor eax, eax
    mov ecx, 16                         ; 64 bytes
    rep stosd
    pop ecx
    pop eax
    mov edi, SMB_TX_BUF + 4
    mov dword [edi + 0x00], 0x424D53FE  ; 0xFE 'S' 'M' 'B'
    mov word  [edi + 0x04], 64          ; StructureSize
    mov word  [edi + 0x06], cx          ; CreditCharge
    mov word  [edi + 0x0C], ax          ; Command
    mov word  [edi + 0x0E], 31          ; CreditRequest
    mov eax, [smb_msg_id_lo]
    mov [edi + 0x18], eax
    mov eax, [smb_msg_id_hi]
    mov [edi + 0x1C], eax
    add dword [smb_msg_id_lo], 1
    adc dword [smb_msg_id_hi], 0
    mov eax, [smb_tree_id]
    mov [edi + 0x24], eax
    mov eax, [smb_session_lo]
    mov [edi + 0x28], eax
    mov eax, [smb_session_hi]
    mov [edi + 0x2C], eax
    popad
    ret

; smb_xchg: ECX = SMB2 total bytes (excluding 4B NBSS prefix)
;   Output: CF=1 on success, EAX = NTSTATUS, ECX = resp SMB2 bytes
smb_xchg:
    push ebx
    push edx
    push esi
    push edi

    ; MS-SMB2 3.1.4.1 HMAC-SHA256 signing when session signing is active
    cmp byte [smb_signing], 1
    jne .no_sign
    or dword [SMB_TX_BUF + 4 + 16], 0x00000008 ; SMB2_FLAGS_SIGNED
    mov edi, SMB_TX_BUF + 4 + 48
    xor eax, eax
    mov [edi + 0], eax
    mov [edi + 4], eax
    mov [edi + 8], eax
    mov [edi + 12], eax
    mov esi, smb_sess_key
    mov eax, 16
    mov edx, SMB_TX_BUF + 4
    push ecx
    mov edi, smb_sig_tmp
    call smb_hmac_sha256
    pop ecx
    mov esi, smb_sig_tmp
    mov edi, SMB_TX_BUF + 4 + 48
    push ecx
    mov ecx, 16
    rep movsb
    pop ecx
.no_sign:
    ; Write 4-byte NetBIOS Session Service length prefix (BE24)
    mov eax, ecx
    bswap eax
    and eax, 0xFFFFFF00
    mov [SMB_TX_BUF], eax
    mov esi, SMB_TX_BUF
    add ecx, 4
    call tcp_send
    jnc .fail

    ; Receive 4-byte NBSS length header (loop past STATUS_PENDING up to 4x)
    mov dword [smb_pend_tries], 4
.rx_hdr:
    mov edi, SMB_RX_BUF
    mov ecx, 4
    mov edx, 400
    call tcp_recv_exact
    jnc .fail
    mov eax, [SMB_RX_BUF]
    bswap eax
    and eax, 0x00FFFFFF
    cmp eax, 64
    jb .fail
    cmp eax, 65500
    ja .fail
    push eax                            ; save resp SMB2 len
    mov ecx, eax
    mov edi, SMB_RX_BUF
    mov edx, 500
    call tcp_recv_exact
    pop ecx
    jnc .fail
    cmp dword [SMB_RX_BUF], 0x424D53FE
    jne .fail
    mov eax, [SMB_RX_BUF + 0x08]        ; NTSTATUS
    mov [smb_last_nt], eax
    cmp eax, 0x00000103                 ; STATUS_PENDING?
    jne .got_resp
    dec dword [smb_pend_tries]
    jnz .rx_hdr
    jmp .fail
.got_resp:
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
    xor eax, eax
    clc
    ret

; Scans [ESI..ESI+ECX) for "NTLMSSP\0" -> CF=1, ESI=start
smb_find_ntlmssp:
    push eax
    push ecx
.l:
    cmp ecx, 8
    jb .nf
    cmp dword [esi + 0], "NTLM"
    jne .nx
    cmp dword [esi + 4], 0x00505353     ; "SSP\0"
    je .ok
.nx:
    inc esi
    dec ecx
    jmp .l
.ok:
    pop ecx
    pop eax
    stc
    ret
.nf:
    pop ecx
    pop eax
    clc
    ret

; ----------------------------------------------------------------------------
; smb_open_session: Smart orchestrator supporting NTLMv2, No-Pass User/Guest,
;   and MS-NLMP Anonymous auth with automatic fallback on auth failure.
;   Output: CF=1 on authenticated SMB2 session
; ----------------------------------------------------------------------------
smb_open_session:
    pushad
    cmp byte [smb_pass], 0
    je .empty_pass
    ; Password provided -> standard NTLMv2
    xor al, al
    call smb_open_session_mode
    jc .ok
    jmp .fail

.empty_pass:
    cmp byte [smb_user], 0
    je .both_empty
    ; User provided, empty password:
    ;   1) No-password user (Samba guest ok / null pass)
    mov al, 1
    call smb_open_session_mode
    jc .ok
    cmp byte [smb_last_stage], 4
    jne .fail
    ;   2) NTLMv2 with MD4("")
    xor al, al
    call smb_open_session_mode
    jc .ok
    cmp byte [smb_last_stage], 4
    jne .fail
    ;   3) MS-NLMP Anonymous
    mov al, 2
    call smb_open_session_mode
    jc .ok
    jmp .fail

.both_empty:
    ; Blank user & blank password:
    ;   1) MS-NLMP Anonymous
    mov al, 2
    call smb_open_session_mode
    jc .ok
    cmp byte [smb_last_stage], 4
    jne .fail
    ;   2) "Guest" + empty password
    mov al, 1
    call smb_open_session_mode
    jc .ok
    jmp .fail

.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; smb_open_session_mode: AL = 0 (NTLMv2), 1 (User/Guest No-Pass), 2 (Anonymous)
;   Also extracts MsvAvNbComputerName (AvId=1) & MsvAvTimestamp (AvId=7).
;   Sets smb_last_stage: 1=dns, 2=tcp, 3=neg, 4=auth, 0=ok
; ----------------------------------------------------------------------------
smb_open_session_mode:
    pushad
    mov [smb_auth_mode], al
    mov byte [smb_last_stage], 1
    call smb_parse_host_port
    mov esi, smb_host_clean
    call smb_parse_ip
    jc .got_ip
    call net_dns_resolve
    jnc .dns_err
.got_ip:
    mov [smb_ip], eax

    mov byte [smb_last_stage], 2
    mov bx, [smb_port]
    call tcp_connect
    jnc .tcp_err

    ; Reset session IDs & message counter
    mov dword [smb_msg_id_lo], 0
    mov dword [smb_msg_id_hi], 0
    mov dword [smb_session_lo], 0
    mov dword [smb_session_hi], 0
    mov dword [smb_tree_id], 0
    mov byte [smb_signing], 0
    mov byte [smb_have_sess_key], 0
    mov word [smb_srv_sec_mode], 0
    mov word [smb_sess_flags], 0
    mov byte [smb_srv_name], 0
    mov dword [smb_srv_ts + 0], 0x12345678
    mov dword [smb_srv_ts + 4], 0x01DB5000

    ; --- 1. SMB2 NEGOTIATE (0x0000) ---
    mov byte [smb_last_stage], 3
    mov ax, 0x0000
    xor ecx, ecx
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    mov word  [edi + 0], 36             ; StructureSize
    mov word  [edi + 2], 2              ; DialectCount = 2
    mov word  [edi + 4], 1              ; SecurityMode = Signing Enabled
    mov word  [edi + 6], 0
    mov dword [edi + 8], 0              ; Capabilities
    mov dword [edi + 12], 0x4B434148
    mov dword [edi + 16], 0x3539534F
    mov dword [edi + 20], 0
    mov dword [edi + 24], 0
    mov dword [edi + 28], 0
    mov dword [edi + 32], 0
    mov word  [edi + 36], 0x0202        ; SMB 2.0.2
    mov word  [edi + 38], 0x0210        ; SMB 2.1.0
    mov ecx, 64 + 40
    call smb_xchg
    jnc .neg_err
    test eax, eax
    jnz .neg_err
    mov ax, [SMB_RX_BUF + 64 + 2]        ; SecurityMode (bit0=Enabled, bit1=Required)
    mov [smb_srv_sec_mode], ax
    mov ax, [SMB_RX_BUF + 64 + 4]
    mov [smb_dialect], ax
    mov eax, [SMB_RX_BUF + 64 + 32]     ; MaxReadSize
    cmp eax, SMB_READ_CHUNK
    jbe .mr_ok
    mov eax, SMB_READ_CHUNK
.mr_ok:
    test eax, eax
    jnz .mr_st
    mov eax, SMB_READ_CHUNK
.mr_st:
    mov [smb_max_read], eax

    ; --- 2. SMB2 SESSION_SETUP Round 1 (NTLMSSP Type 1 Negotiate) ---
    mov byte [smb_last_stage], 4
    mov edi, SMB_WORK_BUF + SMBW_NTLMSSP
    mov dword [edi + 0], "NTLM"
    mov dword [edi + 4], 0x00505353     ; "SSP\0"
    mov dword [edi + 8], 1              ; Type 1
    ; No VERSION (0x02000000) & no KEY_EXCH (0x40000000) so ExportedSessionKey == SessionBaseKey
    mov dword [edi + 12], 0xA0088217
    mov dword [edi + 16], 0
    mov dword [edi + 20], 0
    mov dword [edi + 24], 0
    mov dword [edi + 28], 0
    mov ax, 0x0001
    mov ecx, 1
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    mov byte  [edi + 0], 25
    mov byte  [edi + 1], 0
    mov byte  [edi + 2], 0
    mov byte  [edi + 3], 1
    mov dword [edi + 4], 0
    mov dword [edi + 8], 0
    mov word  [edi + 12], 64 + 24
    mov word  [edi + 14], 32
    mov dword [edi + 16], 0
    mov dword [edi + 20], 0
    push esi
    mov esi, SMB_WORK_BUF + SMBW_NTLMSSP
    add edi, 24
    mov ecx, 32
    rep movsb
    pop esi
    mov ecx, 64 + 24 + 32
    call smb_xchg
    jnc .auth_err
    cmp eax, 0xC0000016                 ; STATUS_MORE_PROCESSING_REQUIRED
    jne .auth_err

    ; Capture SessionId
    mov eax, [SMB_RX_BUF + 0x28]
    mov [smb_session_lo], eax
    mov eax, [SMB_RX_BUF + 0x2C]
    mov [smb_session_hi], eax

    ; Locate NTLMSSP Type 2 Challenge in SecurityBuffer
    movzx esi, word [SMB_RX_BUF + 64 + 4]
    add esi, SMB_RX_BUF
    movzx ecx, word [SMB_RX_BUF + 64 + 6]
    call smb_find_ntlmssp
    jnc .auth_err
    ; Save 8-byte ServerChallenge (offset +24)
    push esi
    add esi, 24
    mov edi, smb_srv_chal
    mov ecx, 8
    rep movsb
    pop esi
    ; Save TargetInfo (offset +40: len u16, maxlen u16, off u32)
    movzx ecx, word [esi + 40]
    cmp ecx, 1024
    jbe .ti_ok
    mov ecx, 1024
.ti_ok:
    mov [smb_ti_len], ecx
    test ecx, ecx
    jz .build_type3
    mov eax, [esi + 44]                 ; TargetInfoBufferOffset
    add esi, eax
    mov edi, SMB_WORK_BUF + SMBW_TINFO
    rep movsb

    ; Parse AV_PAIR list for MsvAvNbComputerName (AvId = 1)
    mov esi, SMB_WORK_BUF + SMBW_TINFO
    mov edx, esi
    add edx, [smb_ti_len]
.av_loop:
    lea eax, [esi + 4]
    cmp eax, edx
    ja .build_type3
    movzx eax, word [esi + 0]           ; AvId
    movzx ecx, word [esi + 2]           ; AvLen
    add esi, 4
    test eax, eax                       ; MsvAvEOL (0)
    jz .build_type3
    lea ebx, [esi + ecx]
    cmp ebx, edx
    ja .build_type3
    cmp eax, 1                          ; MsvAvNbComputerName
    jne .av_chk_ts
    mov edi, smb_srv_name
    push edx
    mov edx, 31
    call smb_u16_to_ascii
    pop edx
    call smb_backfill_host_name
    jmp .av_next
.av_chk_ts:
    cmp eax, 7                          ; MsvAvTimestamp
    jne .av_next
    cmp ecx, 8
    jne .av_next
    mov eax, [esi + 0]
    mov [smb_srv_ts + 0], eax
    mov eax, [esi + 4]
    mov [smb_srv_ts + 4], eax
.av_next:
    add esi, ecx
    jmp .av_loop

    ; --- 3. Build & Send NTLMSSP Type 3 (mode 0=NTLMv2, 1=NoPass/Guest, 2=Anon) ---
.build_type3:
    mov dword [smb_lm_len], 0
    mov dword [smb_nt_len], 0
    mov dword [smb_u_len], 0
    mov dword [smb_t3_flags], 0x00088205

    cmp byte [smb_auth_mode], 2
    jne .t3_user
    ; Mode 2: MS-NLMP Anonymous (User="", LMResp=1B 0x00, NTResp=0B, ANONYMOUS flag)
    mov dword [smb_lm_len], 1
    mov dword [smb_t3_flags], 0x00080A05
    jmp .pack_t3

.t3_user:
    mov esi, smb_user
    cmp byte [smb_auth_mode], 3
    je .t3_use_guest
    cmp byte [smb_auth_mode], 4
    je .t3_use_guest
    cmp byte [esi], 0
    jne .t3_u_ok
.t3_use_guest:
    mov esi, str_smb_guest              ; Mode 1 (blank user), 3, 4 -> "Guest"
.t3_u_ok:
    mov [smb_u_ptr], esi                ; Save active username for ResponseKeyNT
    mov edi, SMB_WORK_BUF + SMBW_U16_A
    xor bl, bl
    call smb_ascii_to_u16
    mov [smb_u_len], eax

    cmp byte [smb_auth_mode], 1
    je .pack_t3                         ; Mode 1: empty LMResp & empty NTResp
    cmp byte [smb_auth_mode], 3
    je .pack_t3                         ; Mode 3: Guest empty LMResp & empty NTResp

    ; Mode 0 / 4: sign-capable flags (128 | 56 | SIGN | ALWAYS_SIGN | ESS)
    mov dword [smb_t3_flags], 0xA0088215

    ; Mode 0 / 4: NT_Hash = MD4(UTF16LE(pass)) (mode 4 forces empty password "")
    mov esi, smb_pass
    cmp byte [smb_auth_mode], 4
    jne .t3_pw_ok
    mov esi, str_smb_empty
.t3_pw_ok:
    mov edi, SMB_WORK_BUF + SMBW_U16_B
    xor bl, bl
    call smb_ascii_to_u16
    mov esi, SMB_WORK_BUF + SMBW_U16_B
    mov ecx, eax
    mov edi, smb_nt_hash
    call md4_hash

    ; ResponseKeyNT = HMAC_MD5(NT_Hash, UTF16LE(UPPER(active_user)))
    mov esi, [smb_u_ptr]
    mov edi, SMB_WORK_BUF + SMBW_U16_B
    mov bl, 1
    call smb_ascii_to_u16
    mov ecx, eax
    mov eax, 16
    mov esi, smb_nt_hash
    mov edx, SMB_WORK_BUF + SMBW_U16_B
    mov edi, smb_resp_key
    call hmac_md5

    ; Build temp blob at SMBW_BLOB (uses server MsvAvTimestamp!)
    mov edi, SMB_WORK_BUF + SMBW_BLOB
    mov dword [edi + 0],  0x00000101
    mov dword [edi + 4],  0
    mov eax, [smb_srv_ts + 0]
    mov [edi + 8], eax
    mov eax, [smb_srv_ts + 4]
    mov [edi + 12], eax
    mov eax, [pit_ticks]
    xor eax, 0xA5C39E17
    mov [edi + 16], eax
    mov dword [edi + 20], 0x4841434B
    mov dword [edi + 24], 0
    add edi, 28
    mov ecx, [smb_ti_len]
    cmp ecx, 1024
    jbe .ti_sz_ok
    mov ecx, 1024
.ti_sz_ok:
    test ecx, ecx
    jz .ti_end
    mov esi, SMB_WORK_BUF + SMBW_TINFO
    rep movsb
.ti_end:
    mov dword [edi], 0
    add edi, 4
    sub edi, SMB_WORK_BUF + SMBW_BLOB
    mov [smb_blob_len], edi

    ; NTProofStr = HMAC_MD5(ResponseKeyNT, ServerChallenge(8) || temp)
    mov esi, smb_srv_chal
    mov edi, SMB_WORK_BUF + SMBW_U16_B
    mov ecx, 8
    rep movsb
    mov esi, SMB_WORK_BUF + SMBW_BLOB
    mov ecx, [smb_blob_len]
    rep movsb
    mov esi, smb_resp_key
    mov eax, 16
    mov edx, SMB_WORK_BUF + SMBW_U16_B
    mov ecx, [smb_blob_len]
    add ecx, 8
    mov edi, smb_nt_proof
    call hmac_md5

    mov eax, [smb_blob_len]
    add eax, 16
    mov [smb_nt_len], eax

    ; MS-NLMP 3.3.2: SessionBaseKey = HMAC_MD5(ResponseKeyNT, NTProofStr)
    mov esi, smb_resp_key
    mov eax, 16
    mov edx, smb_nt_proof
    mov ecx, 16
    mov edi, smb_sess_key
    call hmac_md5
    mov byte [smb_have_sess_key], 1

.pack_t3:
    mov edi, SMB_WORK_BUF + SMBW_NTLMSSP
    push edi
    xor eax, eax
    mov ecx, 16
    rep stosd
    pop edi
    mov dword [edi + 0],  "NTLM"
    mov dword [edi + 4],  0x00505353
    mov dword [edi + 8],  3
    ; LMResp (0B normally, or 1B 0x00 for Anonymous at offset 64 + u_len)
    mov eax, [smb_lm_len]
    mov [edi + 12], ax
    mov [edi + 14], ax
    mov eax, 64
    add eax, [smb_u_len]
    mov [edi + 16], eax
    ; NTResp (offset 64 + u_len + lm_len)
    mov eax, [smb_nt_len]
    mov [edi + 20], ax
    mov [edi + 22], ax
    mov eax, 64
    add eax, [smb_u_len]
    add eax, [smb_lm_len]
    mov [edi + 24], eax
    mov dword [edi + 32], 64
    mov eax, [smb_u_len]
    mov [edi + 36], ax
    mov [edi + 38], ax
    mov dword [edi + 40], 64
    mov dword [edi + 48], 64
    mov eax, [smb_t3_flags]
    mov [edi + 60], eax

    add edi, 64
    mov ecx, [smb_u_len]
    test ecx, ecx
    jz .pk_lm
    mov esi, SMB_WORK_BUF + SMBW_U16_A
    rep movsb
.pk_lm:
    mov ecx, [smb_lm_len]
    test ecx, ecx
    jz .pk_nt
    mov byte [edi], 0                   ; MS-NLMP Anonymous 1-byte LM response
    inc edi
.pk_nt:
    mov ecx, [smb_nt_len]
    test ecx, ecx
    jz .t3_send
    mov esi, smb_nt_proof
    mov ecx, 16
    rep movsb
    mov esi, SMB_WORK_BUF + SMBW_BLOB
    mov ecx, [smb_blob_len]
    rep movsb

.t3_send:
    sub edi, SMB_WORK_BUF + SMBW_NTLMSSP
    mov ebx, edi

    mov ax, 0x0001
    mov ecx, 1
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    mov byte  [edi + 0], 25
    mov byte  [edi + 1], 0
    mov byte  [edi + 2], 0
    mov byte  [edi + 3], 1
    mov dword [edi + 4], 0
    mov dword [edi + 8], 0
    mov word  [edi + 12], 64 + 24
    mov word  [edi + 14], bx
    mov dword [edi + 16], 0
    mov dword [edi + 20], 0
    add edi, 24
    mov esi, SMB_WORK_BUF + SMBW_NTLMSSP
    mov ecx, ebx
    rep movsb
    mov ecx, 64 + 24
    add ecx, ebx
    call smb_xchg
    jnc .auth_err
    test eax, eax
    jnz .auth_err

    ; Re-capture final SessionId & SessionFlags from Round 2 response
    mov eax, [SMB_RX_BUF + 0x28]
    mov [smb_session_lo], eax
    mov eax, [SMB_RX_BUF + 0x2C]
    mov [smb_session_hi], eax
    mov ax, [SMB_RX_BUF + 64 + 2]        ; SessionFlags (bit0=GUEST, bit1=NULL)
    mov [smb_sess_flags], ax

    ; Enable SMB2 HMAC-SHA256 signing for non-Guest, non-Null NTLMv2 sessions
    mov byte [smb_signing], 0
    cmp byte [smb_have_sess_key], 1
    jne .sig_skip
    test ax, 0x0003
    jnz .sig_skip
    test word [smb_srv_sec_mode], 0x0003
    jnz .sig_on
    test dword [SMB_RX_BUF + 16], 0x00000008
    jz .sig_skip
.sig_on:
    mov byte [smb_signing], 1
.sig_skip:
    mov byte [smb_last_stage], 0
    popad
    stc
    ret

.dns_err:  mov dword [smb_status_ptr], str_smb_st_dns
           jmp .fail
.tcp_err:  mov dword [smb_status_ptr], str_smb_st_tcp
           jmp .fail
.neg_err:  mov esi, str_smb_pfx_neg
           call smb_set_nt_err
           jmp .fail_cls
.auth_err: mov esi, str_smb_pfx_auth
           call smb_set_nt_err
.fail_cls: call tcp_close
.fail:     popad
           clc
           ret

; Formats ESI prefix + 8-hex-digit [smb_last_nt] into smb_err_buf -> smb_status_ptr
smb_set_nt_err:
    pushad
    mov edi, smb_err_buf
    call copy_z_adv
    mov eax, [smb_last_nt]
    mov ecx, 4
.hx:
    rol eax, 8
    call fmt_hex8_raw
    add edi, 2
    loop .hx
    mov byte [edi], 0
    mov dword [smb_status_ptr], smb_err_buf
    popad
    ret

; Copies smb_srv_name into matching SMB_HOST_TABLE entry if its name is empty
smb_backfill_host_name:
    pushad
    cmp byte [smb_srv_name], 0
    je .done
    xor ecx, ecx
.l:
    cmp ecx, [smb_host_count]
    jae .done
    imul edi, ecx, SMB_HOST_ENT_SZ
    add edi, SMB_HOST_TABLE
    mov eax, [edi + 0]
    cmp eax, [smb_ip]
    jne .nx
    cmp byte [edi + 4], 0
    jne .done
    mov esi, smb_srv_name
    add edi, 4
    call copy_z_adv
    mov byte [edi], 0
    jmp .done
.nx:
    inc ecx
    jmp .l
.done:
    popad
    ret

; smb_tree_connect_name: ESI = NUL-terminated share name -> CF=1, sets smb_tree_id
smb_tree_connect_name:
    pushad
.skip_sl:
    mov al, [esi]
    cmp al, '\'
    je .sk_inc
    cmp al, '/'
    je .sk_inc
    cmp al, ' '
    jne .sl_ok
.sk_inc:
    inc esi
    jmp .skip_sl
.sl_ok:
    push esi
    mov edi, SMB_WORK_BUF + SMBW_UNC_ASC
    mov byte [edi], '\'
    inc edi
    mov byte [edi], '\'
    inc edi
    mov esi, smb_host_clean
    call copy_z_adv
    mov byte [edi], '\'
    inc edi
    pop esi
    call copy_z_adv
.tr_sp:
    cmp edi, SMB_WORK_BUF + SMBW_UNC_ASC
    jbe .tr_d
    cmp byte [edi - 1], ' '
    jne .tr_d
    dec edi
    jmp .tr_sp
.tr_d:
    mov byte [edi], 0

    mov esi, SMB_WORK_BUF + SMBW_UNC_ASC
    mov edi, SMB_WORK_BUF + SMBW_U16_A
    xor bl, bl
    call smb_ascii_to_u16
    mov ebx, eax

    mov ax, 0x0003                      ; SMB2 TREE_CONNECT
    mov ecx, 1
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    mov word [edi + 0], 9
    mov word [edi + 2], 0
    mov word [edi + 4], 64 + 8
    mov word [edi + 6], bx
    add edi, 8
    mov esi, SMB_WORK_BUF + SMBW_U16_A
    mov ecx, ebx
    rep movsb
    mov ecx, 64 + 8
    add ecx, ebx
    call smb_xchg
    jnc .fail
    test eax, eax
    jnz .fail
    mov eax, [SMB_RX_BUF + 0x24]
    mov [smb_tree_id], eax
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; smb_close_session_only: best-effort TREE_DISCONNECT + LOGOFF + tcp_close
smb_close_session_only:
    pushad
    cmp dword [smb_tree_id], 0
    je .logoff
    mov ax, 0x0004
    mov ecx, 1
    call smb_init_hdr
    mov word [SMB_TX_BUF + 68], 4
    mov word [SMB_TX_BUF + 70], 0
    mov ecx, 68
    call smb_xchg
    mov dword [smb_tree_id], 0
.logoff:
    mov ax, 0x0002
    mov ecx, 1
    call smb_init_hdr
    mov word [SMB_TX_BUF + 68], 4
    mov word [SMB_TX_BUF + 70], 0
    mov ecx, 68
    call smb_xchg
    call tcp_close
    mov byte [smb_signing], 0
    mov byte [smb_have_sess_key], 0
    popad
    ret

; ----------------------------------------------------------------------------
; smb_connect_with_tree: ESI = share name -> CF=1 when SESSION + TREE succeed
;   Retries alternate auth modes on SESSION_SETUP failure (stage 4) OR
;   TREE_CONNECT failure (stage 5) unless STATUS_BAD_NETWORK_NAME (0xC00000CC).
;   Populates smb_diag_line with per-attempt trace when all modes fail.
; ----------------------------------------------------------------------------
smb_connect_with_tree:
    pushad
    mov [smb_target_sh], esi
    mov byte [smb_diag_line], 0
    mov dword [smb_diag_pos], 0

    cmp byte [smb_pass], 0
    je .ep_seq
    ; Password provided -> single NTLMv2 attempt
    xor al, al
    call .try_one
    jc .ok
    jmp .fail

.ep_seq:
    cmp byte [smb_user], 0
    je .blank_seq
    ; User + empty password: [0 (NTLMv2 "" + signing), 1 (nopass), 3 (Guest), 2 (Anon)]
    mov esi, smb_seq_user_ep
    jmp .run_seq

.blank_seq:
    ; Blank user & pass: [1 (Guest nopass), 2 (Anon), 4 (Guest NTLMv2 "")]
    mov esi, smb_seq_blank

.run_seq:
    lodsb
    cmp al, 0xFF
    je .seq_exhausted
    mov [smb_cur_mode], al
    call .try_one
    jc .ok
    call .diag_append
    cmp byte [smb_last_stage], 4
    je .run_seq
    cmp byte [smb_last_stage], 5
    jne .fail
    cmp dword [smb_last_nt], 0xC00000CC ; STATUS_BAD_NETWORK_NAME -> don't retry
    je .fail
    jmp .run_seq

.seq_exhausted:
    cmp dword [smb_diag_pos], 0
    je .fail
    mov dword [smb_status_ptr], smb_diag_line
.fail:
    popad
    clc
    ret
.ok:
    popad
    stc
    ret

; Appends "dXXXX sXX" (once) + " m:AXXXX" or " m:TXXXXfXX" into smb_diag_line
.diag_append:
    pushad
    mov edi, smb_diag_line
    add edi, [smb_diag_pos]
    cmp dword [smb_diag_pos], 0
    jne .da_item
    cmp byte [smb_last_stage], 4
    jb .da_done
    mov byte [edi + 0], 'd'
    inc edi
    movzx eax, word [smb_dialect]
    xchg al, ah
    call fmt_hex8_raw
    add edi, 2
    movzx eax, word [smb_dialect]
    call fmt_hex8_raw
    add edi, 2
    mov byte [edi + 0], ' '
    mov byte [edi + 1], 's'
    add edi, 2
    mov ax, [smb_srv_sec_mode]
    call fmt_hex8_raw
    add edi, 2
.da_item:
    mov eax, edi
    sub eax, smb_diag_line
    cmp eax, 50
    jae .da_done
    mov byte [edi], ' '
    inc edi
    mov al, [smb_cur_mode]
    add al, '0'
    mov [edi], al
    mov byte [edi + 1], ':'
    add edi, 2
    cmp byte [smb_last_stage], 5
    je .da_tree
    mov byte [edi], 'A'
    jmp .da_nt
.da_tree:
    mov byte [edi], 'T'
.da_nt:
    inc edi
    mov eax, [smb_last_nt]
    shr eax, 8
    call fmt_hex8_raw
    add edi, 2
    mov eax, [smb_last_nt]
    call fmt_hex8_raw
    add edi, 2
    cmp byte [smb_last_stage], 5
    jne .da_end
    mov byte [edi], 'f'
    inc edi
    mov ax, [smb_sess_flags]
    call fmt_hex8_raw
    add edi, 2
.da_end:
    mov byte [edi], 0
    sub edi, smb_diag_line
    mov [smb_diag_pos], edi
.da_done:
    popad
    ret

; Helper: AL = auth mode -> CF=1 if both SESSION_SETUP & TREE_CONNECT succeed
.try_one:
    push esi
    call smb_open_session_mode
    jnc .t1_fail
    mov esi, [smb_target_sh]
    call smb_tree_connect_name
    jc .t1_ok
    mov byte [smb_last_stage], 5
    push dword [smb_last_nt]
    push esi
    mov esi, str_smb_pfx_tree
    call smb_set_nt_err
    pop esi
    call smb_close_session_only
    pop dword [smb_last_nt]
.t1_fail:
    pop esi
    clc
    ret
.t1_ok:
    mov byte [smb_last_stage], 0
    pop esi
    stc
    ret

; ----------------------------------------------------------------------------
; smb_connect_share: open session + TREE_CONNECT \\host\share -> list root
; ----------------------------------------------------------------------------
smb_connect_share:
    pushad
    call hkav_stop
    cmp byte [smb_connected], 1
    jne .go
    call smb_disconnect
.go:
    cmp byte [smb_host], 0
    je .bad_cfg
    cmp byte [smb_share], 0
    je .bad_cfg

    mov dword [smb_status_ptr], str_smb_st_conn
    mov esi, smb_share
    call smb_connect_with_tree
    jnc .fail

    mov byte [smb_connected], 1
    mov byte [smb_suspended], 0
    mov byte [smb_cwd], 0
    mov byte [smb_ui_view], 0
    mov dword [smb_status_ptr], str_smb_st_ok

    ; Auto-list root directory
    call smb_list_dir
    popad
    stc
    ret

.bad_cfg:  mov dword [smb_status_ptr], str_smb_st_cfg
.fail:     mov byte [smb_connected], 0
           popad
           clc
           ret

; smb_suspend_tcp: releases TCP socket for live HKAV streaming while preserving smb_cwd/listing
smb_suspend_tcp:
    pushad
    cmp byte [smb_connected], 1
    jne .done
    call smb_close_session_only
    mov byte [smb_connected], 0
    mov byte [smb_suspended], 1
.done:
    popad
    ret

; smb_ensure_connected: transparently re-connects a suspended SMB2 session
smb_ensure_connected:
    cmp byte [smb_connected], 1
    jne .chk_sus
    stc
    ret
.chk_sus:
    cmp byte [smb_suspended], 1
    jne .no
    cmp byte [smb_host], 0
    je .no
    cmp byte [smb_share], 0
    je .no
    pushad
    call hkav_stop
    mov esi, smb_share
    call smb_connect_with_tree
    jnc .r_fail
    mov byte [smb_connected], 1
    mov byte [smb_suspended], 0
    popad
    stc
    ret
.r_fail:
    popad
.no:
    clc
    ret

smb_disconnect:
    pushad
    cmp byte [smb_connected], 1
    jne .cls
    call smb_close_session_only
    jmp .rst
.cls:
    call tcp_close
.rst:
    mov byte [smb_connected], 0
    mov byte [smb_suspended], 0
    mov dword [smb_dir_count], 0
    mov dword [smb_status_ptr], str_smb_st_idle
    popad
    ret

; ----------------------------------------------------------------------------
; LAN Discovery: ARP Sweep + NetBIOS-NS (UDP 137) + Fast TCP Port Probe
; ----------------------------------------------------------------------------
; smb_add_cand: EAX = IPv4 BE, ESI = MAC6 (deduplicates, skips 0 and my_ip)
smb_add_cand:
    pushad
    test eax, eax
    jz .done
    cmp eax, [net_my_ip]
    je .done
    mov ecx, [smb_cand_count]
    xor ebx, ebx
.dup:
    cmp ebx, ecx
    jae .ins
    imul edi, ebx, SMB_CAND_ENT_SZ
    add edi, SMB_WORK_BUF + SMBW_CANDS
    cmp [edi + 0], eax
    je .done
    inc ebx
    jmp .dup
.ins:
    cmp ecx, SMB_MAX_CANDS
    jae .done
    imul edi, ecx, SMB_CAND_ENT_SZ
    add edi, SMB_WORK_BUF + SMBW_CANDS
    mov [edi + 0], eax
    push esi
    add edi, 4
    mov ecx, 6
    rep movsb
    pop esi
    mov word [edi], 0
    inc dword [smb_cand_count]
.done:
    popad
    ret

; smb_nbns_send: EAX=dst_ip_be, EDI=dst_mac6, CL=flags_lo (0x10 bcast, 0x00 unicast)
smb_nbns_send:
    pushad
    push eax
    push edi
    push ecx
    mov edi, SMB_WORK_BUF + SMBW_NBNS_TX
    push edi
    xor eax, eax
    mov ecx, 16                         ; 64 bytes
    rep stosd
    pop edi
    mov word [edi + 0], 0x4F48          ; TxID "HO"
    pop ecx
    mov byte [edi + 2], 0x00            ; Flags hi
    mov byte [edi + 3], cl              ; Flags lo (0x10=Bcast, 0x00=Unicast)
    mov word [edi + 4], 0x0100          ; QDCOUNT = 1 (BE)
    ; Question name: 0x20, 'C', 'K', 30 x 'A', 0x00
    mov byte [edi + 12], 0x20
    mov byte [edi + 13], 'C'
    mov byte [edi + 14], 'K'
    push edi
    add edi, 15
    mov al, 'A'
    mov ecx, 30
    rep stosb
    pop edi
    mov byte [edi + 45], 0x00
    mov word [edi + 46], 0x2100         ; QTYPE = NBSTAT (0x0021 BE)
    mov word [edi + 48], 0x0100         ; QCLASS = IN (0x0001 BE)

    pop edi                             ; dst_mac6
    pop eax                             ; dst_ip_be
    mov bx, 13700                       ; src port
    mov dx, 137                         ; dst port
    mov esi, SMB_WORK_BUF + SMBW_NBNS_TX
    mov ecx, 50
    call udp_send
    popad
    ret

; smb_tcp_probe_fast: EAX=ip_be, BX=port_ho, ESI=mac6 -> CF=1 if SYN|ACK
smb_tcp_probe_fast:
    pushad
    mov [tcp_dst_ip], eax
    mov [tcp_dst_port], bx
    mov edi, net_dst_mac
    mov ecx, 6
    rep movsb

    inc word [tcp_ephem_port]
    mov ax, [tcp_ephem_port]
    cmp ax, 49152
    jae .p_ok
    mov ax, 49152
    mov [tcp_ephem_port], ax
.p_ok:
    mov [tcp_src_port], ax
    mov eax, [pit_ticks]
    shl eax, 16
    xor eax, 0x51A2B3C4
    mov [tcp_seq], eax
    mov dword [tcp_ack], 0

    mov bl, 0x02                        ; SYN
    xor esi, esi
    xor ecx, ecx
    call tcp_send_pkt
    inc dword [tcp_seq]

    mov ebp, [pit_ticks]
    add ebp, 30                         ; 300 ms fast timeout
.wait:
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .chk_t
    mov esi, NET_RX_BUF
    call net_handle_arp_req
    cmp word [esi + 12], 0x0008         ; IPv4
    jne .wait
    cmp byte [esi + 23], 6              ; TCP
    jne .wait
    mov eax, [esi + 26]                 ; src IP
    cmp eax, [tcp_dst_ip]
    jne .wait
    movzx eax, byte [esi + 14]
    and eax, 0x0F
    shl eax, 2
    lea ebx, [esi + 14 + eax]           ; TCP header
    mov ax, [tcp_dst_port]
    call htons
    cmp word [ebx + 0], ax
    jne .wait
    mov ax, [tcp_src_port]
    call htons
    cmp word [ebx + 2], ax
    jne .wait
    mov al, [ebx + 13]
    test al, 0x04                       ; RST -> closed immediately
    jnz .closed
    and al, 0x12                        ; SYN|ACK -> open!
    cmp al, 0x12
    jne .wait

    ; Cleanly close half-open probe with RST
    mov bl, 0x04
    xor esi, esi
    xor ecx, ecx
    call tcp_send_pkt
    mov byte [tcp_eof], 1
    popad
    stc
    ret

.chk_t:
    cmp [pit_ticks], ebp
    jae .closed
    hlt
    jmp .wait
.closed:
    mov byte [tcp_eof], 1
    popad
    clc
    ret

; smb_nbns_lookup_host: EDI=host entry in SMB_HOST_TABLE, ESI=mac6
smb_nbns_lookup_host:
    pushad
    mov [smb_nl_ent], edi
    mov eax, [edi + 0]                  ; host IP BE
    mov [smb_nl_ip], eax
    push edi
    mov edi, esi                        ; dst_mac6
    mov cl, 0x00                        ; unicast
    call smb_nbns_send
    pop edi

    mov ebp, [pit_ticks]
    add ebp, 20                         ; 200 ms timeout
.wait:
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .chk_t
    mov esi, NET_RX_BUF
    call net_handle_arp_req
    cmp ecx, 60
    jb .wait
    cmp word [esi + 12], 0x0008         ; IPv4
    jne .wait
    cmp byte [esi + 23], 17             ; UDP
    jne .wait
    mov eax, [esi + 26]
    cmp eax, [smb_nl_ip]
    jne .wait
    cmp word [esi + 34], 0x8900         ; src port 137 (BE)
    jne .wait
    cmp word [esi + 36], 0x8435         ; dst port 13700 (0x3584 BE)
    jne .wait

    ; Parse NBSTAT answer starting at UDP payload (esi + 42)
    lea edx, [esi + ecx]                ; frame end
    add esi, 42                         ; DNS/NBNS header (12B)
    movzx eax, word [esi + 6]           ; ANCOUNT (BE)
    test ax, ax
    jz .done
    add esi, 12                         ; skip header -> Question or Answer
    ; Skip QNAME if QDCOUNT != 0
    cmp word [NET_RX_BUF + 42 + 4], 0
    je .skip_aname
.sk_qn:
    cmp esi, edx
    jae .done
    movzx eax, byte [esi]
    test al, al
    jz .sk_qn_end
    and al, 0xC0
    cmp al, 0xC0
    je .sk_qn_ptr
    movzx eax, byte [esi]
    lea esi, [esi + eax + 1]
    jmp .sk_qn
.sk_qn_ptr:
    add esi, 2
    jmp .sk_qtype
.sk_qn_end:
    inc esi
.sk_qtype:
    add esi, 4                          ; QTYPE + QCLASS
.skip_aname:
    cmp esi, edx
    jae .done
    movzx eax, byte [esi]
    test al, al
    jz .sk_an_end
    and al, 0xC0
    cmp al, 0xC0
    je .sk_an_ptr
    movzx eax, byte [esi]
    lea esi, [esi + eax + 1]
    jmp .skip_aname
.sk_an_ptr:
    add esi, 2
    jmp .an_hdr
.sk_an_end:
    inc esi
.an_hdr:
    lea eax, [esi + 11]
    cmp eax, edx
    ja .done
    cmp word [esi + 0], 0x2100          ; Type = NBSTAT (0x0021 BE)
    jne .done
    movzx ecx, byte [esi + 10]          ; NUMBER_OF_NAMES
    add esi, 11                         ; array of 18-byte entries
.nm_l:
    test ecx, ecx
    jz .done
    lea eax, [esi + 18]
    cmp eax, edx
    ja .done
    mov al, [esi + 16]                  ; flags hi byte (bit7 = group flag)
    test al, 0x80
    jnz .nm_nx                          ; skip group name
    mov al, [esi + 15]                  ; suffix
    cmp al, 0x20                        ; File Server Service
    je .nm_take
    cmp al, 0x00                        ; Workstation Service
    je .nm_take
.nm_nx:
    add esi, 18
    dec ecx
    jmp .nm_l
.nm_take:
    mov edi, [smb_nl_ent]
    add edi, 4
    push ecx
    mov ecx, 15
    rep movsb
    pop ecx
    ; Trim trailing spaces
    mov edi, [smb_nl_ent]
    add edi, 4
    mov ebx, 15
.tr_l:
    test ebx, ebx
    jz .tr_d
    cmp byte [edi + ebx - 1], ' '
    jne .tr_d
    dec ebx
    jmp .tr_l
.tr_d:
    mov byte [edi + ebx], 0
    mov edi, [smb_nl_ent]
    or byte [edi + 52], 0x02            ; nbns_name_ok
    jmp .done

.chk_t:
    cmp [pit_ticks], ebp
    jae .done
    hlt
    jmp .wait
.done:
    popad
    ret

; smb_scan_lan: AX = explicit port (0 = 445 + custom smb_port if configured)
; Output: CF=1 on success (populates SMB_HOST_TABLE & smb_host_count)
smb_scan_lan:
    pushad
    mov [smb_scan_req_port], ax
    call net_has_link
    jnc .no_ip
    cmp dword [net_my_ip], 0
    je .no_ip

    mov dword [smb_host_count], 0
    mov dword [smb_host_sel], 0
    mov dword [smb_host_scroll], 0
    mov dword [smb_cand_count], 0
    mov dword [smb_status_ptr], str_smb_st_scan
    mov word [smb_scan_alt_port], 0

    ; 1. Seed gateway IP
    mov eax, [net_gw_ip]
    test eax, eax
    jz .seed_host
    call net_arp_resolve
    jnc .seed_host
    mov esi, net_dst_mac
    call smb_add_cand

.seed_host:
    ; 2. Seed currently typed smb_host (if dotted IP)
    cmp byte [smb_host], 0
    je .nbns_bc
    call smb_parse_host_port
    mov ax, [smb_port]
    cmp ax, 445
    je .sh_ip
    mov [smb_scan_alt_port], ax
.sh_ip:
    mov esi, smb_host_clean
    call smb_parse_ip
    jnc .nbns_bc
    call net_arp_resolve
    jnc .nbns_bc
    mov esi, net_dst_mac
    call smb_add_cand

.nbns_bc:
    ; 3. Broadcast NBNS wildcard query on active subnet
    mov eax, [net_mask]
    mov ebx, [net_my_ip]
    and ebx, eax
    not eax
    or eax, ebx                         ; subnet broadcast IP
    mov edi, bcast_mac
    mov cl, 0x10                        ; broadcast flag
    call smb_nbns_send

    ; 4. Fast paced /24 ARP sweep (batches of 16, 10-tick drain)
    mov eax, [net_my_ip]
    and eax, 0x00FFFFFF                 ; /24 prefix (BE)
    mov [smb_scan_pfx], eax
    mov dword [smb_scan_h], 1
    mov dword [smb_scan_batch], 0
.arp_loop:
    mov ecx, [smb_scan_h]
    cmp ecx, 254
    ja .arp_final_drain
    cmp cl, [net_my_ip + 3]             ; skip our own host octet
    je .arp_next

    ; Build 42-byte ARP request in NET_TX_BUF
    mov edi, NET_TX_BUF
    mov dword [edi + 0], 0xFFFFFFFF
    mov word  [edi + 4], 0xFFFF
    add edi, 6
    mov esi, nic_mac
    push ecx
    mov ecx, 6
    rep movsb
    pop ecx
    mov word [edi], 0x0608              ; ARP
    add edi, 2
    mov word [edi + 0], 0x0100          ; Ethernet
    mov word [edi + 2], 0x0008          ; IPv4
    mov byte [edi + 4], 6
    mov byte [edi + 5], 4
    mov word [edi + 6], 0x0100          ; Request
    add edi, 8
    mov esi, nic_mac
    push ecx
    mov ecx, 6
    rep movsb
    pop ecx
    mov eax, [net_my_ip]
    mov [edi], eax
    add edi, 4
    mov dword [edi], 0
    mov word  [edi + 4], 0
    add edi, 6
    mov eax, ecx
    shl eax, 24
    or eax, [smb_scan_pfx]
    mov [edi], eax

    mov esi, NET_TX_BUF
    mov ecx, 42
    call net_tx_frame

    inc dword [smb_scan_batch]
    cmp dword [smb_scan_batch], 16
    jb .arp_next
    mov dword [smb_scan_batch], 0
    call .drain_replies
.arp_next:
    inc dword [smb_scan_h]
    jmp .arp_loop

.arp_final_drain:
    call .drain_replies

    ; 5. Probe each live candidate on TCP port 445 (or requested port)
    mov dword [smb_scan_idx], 0
.probe_loop:
    mov ecx, [smb_scan_idx]
    cmp ecx, [smb_cand_count]
    jae .scan_done
    cmp dword [smb_host_count], SMB_MAX_HOSTS
    jae .scan_done

    imul esi, ecx, SMB_CAND_ENT_SZ
    add esi, SMB_WORK_BUF + SMBW_CANDS
    mov eax, [esi + 0]                  ; candidate IP BE
    lea edx, [esi + 4]                  ; candidate MAC6

    mov bx, [smb_scan_req_port]
    test bx, bx
    jnz .do_probe
    mov bx, 445
.do_probe:
    push esi
    mov esi, edx
    call smb_tcp_probe_fast
    pop esi
    jc .add_host
    ; If explicit port was 0 and smb_host had custom port != 445, probe that too
    cmp word [smb_scan_req_port], 0
    jne .probe_next
    mov bx, [smb_scan_alt_port]
    test bx, bx
    jz .probe_next
    push esi
    mov esi, edx
    call smb_tcp_probe_fast
    pop esi
    jnc .probe_next

.add_host:
    mov edi, [smb_host_count]
    imul edi, SMB_HOST_ENT_SZ
    add edi, SMB_HOST_TABLE
    push edi
    push eax
    xor eax, eax
    mov ecx, SMB_HOST_ENT_SZ / 4
    rep stosd
    pop eax
    pop edi
    mov [edi + 0], eax                  ; IP BE
    mov byte [edi + 52], 0x01           ; smb_port_open
    mov [edi + 54], bx                  ; port HO
    push edi
    add edi, 36
    call net_fmt_ip
    pop edi
    ; Unicast NBNS Node Status lookup for friendly server name
    push esi
    lea esi, [esi + 4]
    call smb_nbns_lookup_host
    pop esi
    inc dword [smb_host_count]

.probe_next:
    inc dword [smb_scan_idx]
    jmp .probe_loop

.scan_done:
    mov dword [smb_status_ptr], str_smb_st_scok
    cmp dword [smb_host_count], 0
    jne .sc_ret
    mov dword [smb_status_ptr], str_smb_st_sc0
.sc_ret:
    popad
    stc
    ret

.no_ip:
    mov dword [smb_status_ptr], str_smb_st_noip
    popad
    clc
    ret

; Helper sub-routine: drain ARP replies & NBNS responses for 10 PIT ticks (~100 ms)
.drain_replies:
    pushad
    mov ebp, [pit_ticks]
    add ebp, 10
.dr_l:
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .dr_t
    cmp ecx, 42
    jb .dr_l
    mov esi, NET_RX_BUF
    call net_handle_arp_req
    cmp word [esi + 12], 0x0608         ; ARP
    jne .dr_udp
    cmp word [esi + 20], 0x0200         ; Reply
    jne .dr_l
    mov eax, [esi + 28]                 ; SPA
    add esi, 22                         ; SHA
    call smb_add_cand
    jmp .dr_l
.dr_udp:
    cmp word [esi + 12], 0x0008         ; IPv4
    jne .dr_l
    cmp byte [esi + 23], 17             ; UDP
    jne .dr_l
    cmp word [esi + 34], 0x8900         ; src port 137 (BE)
    jne .dr_l
    cmp word [esi + 36], 0x8435         ; dst port 13700 (BE)
    jne .dr_l
    mov eax, [esi + 26]                 ; src IP
    add esi, 6                          ; src MAC
    call smb_add_cand
    jmp .dr_l
.dr_t:
    cmp [pit_ticks], ebp
    jae .dr_done
    hlt
    jmp .dr_l
.dr_done:
    popad
    ret

; ----------------------------------------------------------------------------
; Automatic Share Enumeration: IPC$ + srvsvc + DCE/RPC NetrShareEnum (Opnum 15)
; ----------------------------------------------------------------------------
; smb_ioctl_transceive: ESI=in_pdu, ECX=in_len -> CF=1, ESI=out_pdu, ECX=out_len
smb_ioctl_transceive:
    push ebx
    push edx
    push edi
    push esi
    push ecx

    mov ax, 0x000B                      ; SMB2 IOCTL
    mov ecx, 1
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    push edi
    xor eax, eax
    mov ecx, 14                         ; 56 bytes
    rep stosd
    pop edi
    pop ecx                             ; in_len
    pop esi                             ; in_pdu
    mov word  [edi + 0], 57             ; StructureSize
    mov dword [edi + 4], 0x0011C017     ; FSCTL_PIPE_TRANSCEIVE
    push esi
    push ecx
    add edi, 8
    mov esi, smb_cur_fid
    mov ecx, 16
    rep movsb
    pop ecx
    pop esi
    mov edi, SMB_TX_BUF + 68
    mov dword [edi + 24], 64 + 56       ; InputOffset
    mov dword [edi + 28], ecx           ; InputCount
    mov dword [edi + 44], 16384         ; MaxOutputResponse
    mov dword [edi + 48], 1             ; SMB2_0_IOCTL_IS_FSCTL = 1
    push ecx
    add edi, 56
    rep movsb
    pop ecx
    add ecx, 64 + 56
    call smb_xchg
    jnc .fail
    test eax, eax
    jz .ok_nt
    cmp eax, 0x80000005                 ; STATUS_BUFFER_OVERFLOW (more data)
    jne .fail
.ok_nt:
    mov eax, [SMB_RX_BUF + 64 + 32]     ; OutputOffset
    mov ecx, [SMB_RX_BUF + 64 + 36]     ; OutputCount
    cmp eax, 64
    jb .fail
    cmp ecx, 16
    jb .fail
    lea esi, [SMB_RX_BUF + eax]
    pop edi
    pop edx
    pop ebx
    stc
    ret
.fail:
    pop edi
    pop edx
    pop ebx
    clc
    ret

; smb_enum_shares: connects to \\host\IPC$, binds srvsvc, runs NetrShareEnum(1)
; Output: CF=1 on success (populates SMB_SHARE_TABLE & smb_share_count)
smb_enum_shares:
    pushad
    call hkav_stop
    cmp byte [smb_connected], 1
    jne .go
    call smb_disconnect
.go:
    cmp byte [smb_host], 0
    je .no_host

    mov dword [smb_share_count], 0
    mov dword [smb_share_sel], 0
    mov dword [smb_share_scroll], 0
    mov dword [smb_status_ptr], str_smb_st_enum

    mov esi, str_smb_ipc
    call smb_connect_with_tree
    jnc .fail

    ; --- SMB2 CREATE named pipe "srvsvc" ---
    mov esi, str_smb_srvsvc
    mov edi, SMB_WORK_BUF + SMBW_U16_A
    xor bl, bl
    call smb_ascii_to_u16
    mov ebx, eax                        ; 12 bytes

    mov ax, 0x0005
    mov ecx, 1
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    push edi
    xor eax, eax
    mov ecx, 14
    rep stosd
    pop edi
    mov word  [edi + 0], 57
    mov dword [edi + 4], 2              ; Impersonation
    mov dword [edi + 24], 0x0012019F    ; Pipe RW access
    mov dword [edi + 32], 3             ; ShareAccess R|W
    mov dword [edi + 36], 1             ; FILE_OPEN
    mov dword [edi + 40], 0x00000040    ; FILE_NON_DIRECTORY_FILE
    mov word  [edi + 44], 64 + 56
    mov word  [edi + 46], bx
    add edi, 56
    mov esi, SMB_WORK_BUF + SMBW_U16_A
    mov ecx, ebx
    rep movsb
    mov ecx, 64 + 56
    add ecx, ebx
    call smb_xchg
    jnc .pipe_err
    test eax, eax
    jnz .pipe_err

    mov esi, SMB_RX_BUF + 64 + 64
    mov edi, smb_cur_fid
    mov ecx, 16
    rep movsb

    ; --- DCE/RPC Bind SRVSVC v3.0 ---
    mov esi, rpc_bind_srvsvc
    mov ecx, 72
    call smb_ioctl_transceive
    jnc .rpc_err
    cmp byte [esi + 0], 5               ; rpc_vers = 5
    jne .rpc_err
    cmp byte [esi + 2], 12              ; PTYPE = BindAck (12)
    jne .rpc_err

    ; --- Build DCE/RPC Request: NetrShareEnum (Opnum 15, Level 1) ---
    mov edi, SMB_WORK_BUF + SMBW_UNC_ASC
    mov byte [edi], '\'
    inc edi
    mov byte [edi], '\'
    inc edi
    mov esi, smb_host_clean
    call copy_z_adv
    mov byte [edi], 0

    mov esi, SMB_WORK_BUF + SMBW_UNC_ASC
    call str_len
    inc eax                             ; include NUL terminator
    mov [smb_rpc_chars], eax

    ; Header placeholder (24 bytes) at SMBW_RPC_TX
    mov edi, SMB_WORK_BUF + SMBW_RPC_TX
    mov byte  [edi + 0], 5              ; rpc_vers
    mov byte  [edi + 1], 0              ; rpc_vers_minor
    mov byte  [edi + 2], 0              ; PTYPE = Request (0)
    mov byte  [edi + 3], 0x03           ; PFC_FIRST_FRAG | PFC_LAST_FRAG
    mov dword [edi + 4], 0x00000010     ; LE NDR data rep
    mov word  [edi + 10], 0             ; auth_len
    mov dword [edi + 12], 2             ; call_id = 2
    mov word  [edi + 20], 0             ; p_cont_id = 0
    mov word  [edi + 22], 15            ; opnum = NetrShareEnum (15)
    add edi, 24

    ; NDR Stub: ServerName unique ptr + conformant varying UTF-16LE string
    mov dword [edi + 0], 0x00020000     ; referent ID
    mov eax, [smb_rpc_chars]
    mov [edi + 4], eax                  ; max_count
    mov dword [edi + 8], 0              ; offset
    mov [edi + 12], eax                 ; actual_count
    add edi, 16
    mov esi, SMB_WORK_BUF + SMBW_UNC_ASC
    xor bl, bl
    call smb_ascii_to_u16               ; EAX = non-NUL byte len
    add edi, eax
    mov word [edi], 0                   ; NUL UTF-16LE char
    add edi, 2
    ; Pad to 4-byte boundary
    mov eax, edi
    sub eax, SMB_WORK_BUF + SMBW_RPC_TX + 24
    test eax, 3
    jz .sn_aligned
    mov word [edi], 0
    add edi, 2
.sn_aligned:
    ; InfoStruct (Level 1, Switch 1, Container ptr -> EntriesRead=0, Buffer=NULL)
    mov dword [edi + 0],  1             ; Level = 1
    mov dword [edi + 4],  1             ; Switch = 1
    mov dword [edi + 8],  0x00020004    ; Container ptr
    mov dword [edi + 12], 0             ; EntriesRead = 0
    mov dword [edi + 16], 0             ; Buffer = NULL
    ; PreferedMaximumLength = 0xFFFFFFFF
    mov dword [edi + 20], 0xFFFFFFFF
    ; ResumeHandle unique ptr -> 0
    mov dword [edi + 24], 0x00020008
    mov dword [edi + 28], 0
    add edi, 32

    ; Back-patch frag_len and alloc_hint
    mov ecx, edi
    sub ecx, SMB_WORK_BUF + SMBW_RPC_TX ; total frag len
    mov eax, ecx
    sub eax, 24                         ; stub len
    mov [SMB_WORK_BUF + SMBW_RPC_TX + 8], cx
    mov [SMB_WORK_BUF + SMBW_RPC_TX + 16], eax

    mov esi, SMB_WORK_BUF + SMBW_RPC_TX
    call smb_ioctl_transceive
    jnc .rpc_err
    cmp ecx, 48
    jb .rpc_err
    cmp byte [esi + 0], 5
    jne .rpc_err
    cmp byte [esi + 2], 2               ; PTYPE = Response (2)
    jne .rpc_err

    ; --- Parse NDR SHARE_INFO_1 response ---
    lea edx, [esi + ecx]                ; stub_end
    add esi, 24                         ; stub = resp + 24
    mov eax, [esi + 12]                 ; EntriesRead
    cmp dword [esi + 16], 0             ; BufferPtr != NULL
    je .enum_done
    test eax, eax
    jz .enum_done
    cmp eax, SMB_MAX_SHARES
    jbe .n_ok
    mov eax, SMB_MAX_SHARES
.n_ok:
    mov [smb_enum_n], eax
    lea ebx, [esi + 24]                 ; arr = SHARE_INFO_1[N] (after Level,Switch,ContPtr,Entries,BufPtr,MaxCnt)
    imul eax, 12
    lea esi, [ebx + eax]                ; str_ptr (deferred strings)
    cmp esi, edx
    ja .rpc_err

    mov [smb_enum_arr], ebx
    mov [smb_enum_str], esi
    mov [smb_enum_end], edx
    mov dword [smb_enum_i], 0
.sh_loop:
    mov eax, [smb_enum_i]
    cmp eax, [smb_enum_n]
    jae .sort_shares

    ; Zero destination 96-byte slot
    imul edi, eax, SMB_SHARE_ENT_SZ
    add edi, SMB_SHARE_TABLE
    push edi
    xor eax, eax
    mov ecx, SMB_SHARE_ENT_SZ / 4
    rep stosd
    pop edi

    mov ebx, [smb_enum_arr]
    mov eax, [ebx + 4]                  ; shi1_type
    mov [edi + 88], eax
    mov edx, [smb_enum_end]
    mov esi, [smb_enum_str]

    ; Share name string
    cmp dword [ebx + 0], 0
    je .sh_rem
    lea eax, [esi + 12]
    cmp eax, edx
    ja .sort_shares
    mov ecx, [esi + 8]                  ; actual_count (UTF-16 chars)
    shl ecx, 1                          ; byte len
    add esi, 12
    mov eax, edx
    sub eax, esi
    cmp ecx, eax
    jbe .nm_cl
    mov ecx, eax
.nm_cl:
    push edi
    push edx
    mov edx, 47
    call smb_u16_to_ascii
    pop edx
    pop edi
    add ecx, 3
    and ecx, ~3
    add esi, ecx

.sh_rem:
    ; Share comment string
    cmp dword [ebx + 8], 0
    je .sh_next
    lea eax, [esi + 12]
    cmp eax, edx
    ja .sort_shares
    mov ecx, [esi + 8]                  ; actual_count
    shl ecx, 1
    add esi, 12
    mov eax, edx
    sub eax, esi
    cmp ecx, eax
    jbe .rm_cl
    mov ecx, eax
.rm_cl:
    push edi
    push edx
    add edi, 48
    mov edx, 39
    call smb_u16_to_ascii
    pop edx
    pop edi
    add ecx, 3
    and ecx, ~3
    add esi, ecx

.sh_next:
    mov [smb_enum_str], esi
    add dword [smb_enum_arr], 12
    inc dword [smb_share_count]
    inc dword [smb_enum_i]
    jmp .sh_loop

.sort_shares:
    ; Stable bubble sort: regular DISK shares (type == 0) float to top
    mov eax, [smb_share_count]
    cmp eax, 2
    jb .enum_done
    mov dword [smb_enum_i], 0
.so_outer:
    mov eax, [smb_enum_i]
    inc eax
    cmp eax, [smb_share_count]
    jae .enum_done
    xor ecx, ecx
    mov ebx, [smb_share_count]
    dec ebx
    sub ebx, [smb_enum_i]
.so_inner:
    cmp ecx, ebx
    jae .so_onx
    imul esi, ecx, SMB_SHARE_ENT_SZ
    add esi, SMB_SHARE_TABLE
    lea edi, [esi + SMB_SHARE_ENT_SZ]
    cmp dword [esi + 88], 0             ; left is already DISK?
    je .so_inx
    cmp dword [edi + 88], 0             ; right is DISK?
    jne .so_inx
    ; Swap 96 bytes (24 dwords)
    push ecx
    mov ecx, SMB_SHARE_ENT_SZ / 4
.so_sw:
    mov eax, [esi]
    mov edx, [edi]
    mov [esi], edx
    mov [edi], eax
    add esi, 4
    add edi, 4
    loop .so_sw
    pop ecx
.so_inx:
    inc ecx
    jmp .so_inner
.so_onx:
    inc dword [smb_enum_i]
    jmp .so_outer

.enum_done:
    call smb_close_fid
    call smb_close_session_only
    mov byte [smb_connected], 0
    mov dword [smb_status_ptr], str_smb_st_shok
    popad
    stc
    ret

.no_host:  mov dword [smb_status_ptr], str_smb_st_nohost
           jmp .fail
.tree_err: mov dword [smb_status_ptr], str_smb_st_ipc
           call smb_close_session_only
           jmp .fail
.pipe_err: mov esi, str_smb_pfx_pipe
           call smb_set_nt_err
           call smb_close_session_only
           jmp .fail
.rpc_err:  call smb_close_fid
           call smb_close_session_only
           mov dword [smb_status_ptr], str_smb_st_rpc
.fail:     mov byte [smb_connected], 0
           popad
           clc
           ret

; ----------------------------------------------------------------------------
; smb_create_open: ESI = ASCII rel path, AL = is_dir(0|1)
;   Output: CF=1, smb_cur_fid(16B) & smb_cur_eof(lo/hi) populated
; ----------------------------------------------------------------------------
smb_create_open:
    pushad
    mov [smb_tmp_isdir], al
    mov edi, SMB_WORK_BUF + SMBW_U16_A
    xor bl, bl
    call smb_ascii_to_u16
    mov ebx, eax                        ; NameLength (0 = share root)

    mov ax, 0x0005                      ; SMB2 CREATE
    mov ecx, 1
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    push edi
    xor eax, eax
    mov ecx, 14                         ; 56 bytes
    rep stosd
    pop edi
    mov word  [edi + 0], 57             ; StructureSize
    mov byte  [edi + 3], 0              ; RequestedOplockLevel
    mov dword [edi + 4], 2              ; ImpersonationLevel = Impersonation
    mov dword [edi + 24], 0x00120089    ; FILE_READ_DATA|READ_EA|READ_ATTR|SYNC
    mov dword [edi + 32], 0x00000007    ; ShareAccess R|W|D
    mov dword [edi + 36], 1             ; CreateDisposition = FILE_OPEN
    mov dword [edi + 40], 0x00000040    ; FILE_NON_DIRECTORY_FILE
    cmp byte [smb_tmp_isdir], 1
    jne .no_dir
    mov dword [edi + 24], 0x00100081    ; FILE_LIST_DIRECTORY|READ_ATTR|SYNC
    mov dword [edi + 40], 0x00000001    ; FILE_DIRECTORY_FILE
.no_dir:
    mov word  [edi + 44], 64 + 56       ; NameOffset
    mov word  [edi + 46], bx            ; NameLength
    test ebx, ebx
    jz .send_cr
    push esi
    add edi, 56
    mov esi, SMB_WORK_BUF + SMBW_U16_A
    mov ecx, ebx
    rep movsb
    pop esi
.send_cr:
    mov ecx, 64 + 56
    add ecx, ebx
    test ebx, ebx
    jnz .sc_go
    mov ecx, 64 + 57                    ; SMB2 requires >=1 byte buffer even if empty
.sc_go:
    call smb_xchg
    jnc .fail
    test eax, eax
    jnz .fail
    ; Copy 16-byte FileId (resp+64+64) and EndOfFile (resp+64+48)
    mov esi, SMB_RX_BUF + 64 + 64
    mov edi, smb_cur_fid
    mov ecx, 16
    rep movsb
    mov eax, [SMB_RX_BUF + 64 + 48]
    mov [smb_cur_eof_lo], eax
    mov eax, [SMB_RX_BUF + 64 + 52]
    mov [smb_cur_eof_hi], eax
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

smb_close_fid:
    pushad
    mov ax, 0x0006                      ; SMB2 CLOSE
    mov ecx, 1
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    mov word  [edi + 0], 24             ; StructureSize
    mov word  [edi + 2], 0              ; Flags
    mov dword [edi + 4], 0
    add edi, 8
    mov esi, smb_cur_fid
    mov ecx, 16
    rep movsb
    mov ecx, 64 + 24
    call smb_xchg
    popad
    ret

; ----------------------------------------------------------------------------
; smb_list_dir: queries smb_cwd -> populates SMB_DIR_TABLE & smb_dir_count
; ----------------------------------------------------------------------------
smb_list_dir:
    pushad
    mov dword [smb_dir_count], 0
    mov dword [smb_dir_scroll], 0
    mov dword [smb_dir_sel], 0
    call smb_ensure_connected
    jnc .fail

    mov esi, smb_cwd
    mov al, 1                           ; directory
    call smb_create_open
    jnc .fail

    ; First QUERY_DIRECTORY (restart flag=1)
    mov byte [smb_qd_flags], 0x01
.qd_loop:
    mov ax, 0x000E                      ; SMB2 QUERY_DIRECTORY
    mov ecx, 1
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    mov word  [edi + 0], 33             ; StructureSize
    mov byte  [edi + 2], 0x25           ; FileIdBothDirectoryInformation
    mov al, [smb_qd_flags]
    mov byte  [edi + 3], al             ; Flags (restart on first call)
    mov dword [edi + 4], 0              ; FileIndex
    push edi
    add edi, 8
    mov esi, smb_cur_fid
    mov ecx, 16
    rep movsb
    pop edi
    mov word  [edi + 24], 64 + 32       ; FileNameOffset
    mov word  [edi + 26], 2             ; FileNameLength ("*" UTF-16LE)
    mov dword [edi + 28], SMB_READ_CHUNK ; OutputBufferLength
    mov word  [edi + 32], 0x002A        ; "*"
    mov ecx, 64 + 34
    call smb_xchg
    jnc .qd_close
    cmp eax, 0x80000006                 ; STATUS_NO_MORE_FILES
    je .qd_close
    test eax, eax
    jnz .qd_close
    mov byte [smb_qd_flags], 0

    ; Parse FileIdBothDirectoryInformation entries
    movzx esi, word [SMB_RX_BUF + 64 + 2]
    add esi, SMB_RX_BUF
    mov ecx, [SMB_RX_BUF + 64 + 4]      ; OutputBufferLength
    lea edx, [esi + ecx]                ; end ptr
.ent_l:
    cmp esi, edx
    jae .qd_loop
    cmp dword [smb_dir_count], SMB_MAX_DIR_ENTS
    jae .qd_close
    push esi
    push edx
    mov eax, [esi + 0]                  ; NextEntryOffset
    mov [smb_tmp_next], eax
    mov ecx, [esi + 60]                 ; FileNameLength (bytes)
    cmp ecx, 190
    jbe .fn_ok
    mov ecx, 190
.fn_ok:
    ; Skip "." entry (MS-FSCC 2.4.17 FileIdBothDirectoryInformation: FileName @ +104)
    cmp ecx, 2
    jne .not_dot
    cmp word [esi + 104], '.'
    je .ent_nx
.not_dot:
    mov edi, [smb_dir_count]
    imul edi, SMB_DIR_ENT_SZ
    add edi, SMB_DIR_TABLE
    push edi
    xor eax, eax
    mov eax, [esi + 40]                 ; EndOfFile lo
    mov [edi + 96], eax
    mov eax, [esi + 44]                 ; EndOfFile hi
    mov [edi + 100], eax
    mov eax, [esi + 56]                 ; FileAttributes
    mov [edi + 104], eax
    mov byte [edi + 108], 0
    test eax, 0x10                      ; FILE_ATTRIBUTE_DIRECTORY
    jz .not_dir
    mov byte [edi + 108], 1
.not_dir:
    add esi, 104                        ; FileName UTF-16LE (after Reserved2+FileId)
    pop edi
    mov edx, 95
    call smb_u16_to_ascii
    inc dword [smb_dir_count]
.ent_nx:
    pop edx
    pop esi
    mov eax, [smb_tmp_next]
    test eax, eax
    jz .qd_loop
    add esi, eax
    jmp .ent_l

.qd_close:
    call smb_close_fid
    ; Stable bubble sort: ".." first, then [DIR] entries, then files
    mov eax, [smb_dir_count]
    cmp eax, 2
    jb .ld_done
    mov dword [smb_enum_i], 0
.ld_so_o:
    mov eax, [smb_enum_i]
    inc eax
    cmp eax, [smb_dir_count]
    jae .ld_done
    xor ecx, ecx
    mov ebx, [smb_dir_count]
    dec ebx
    sub ebx, [smb_enum_i]
.ld_so_i:
    cmp ecx, ebx
    jae .ld_so_nx
    imul esi, ecx, SMB_DIR_ENT_SZ
    add esi, SMB_DIR_TABLE
    lea edi, [esi + SMB_DIR_ENT_SZ]
    ; Compute rank: 0 = "..", 1 = dir, 2 = file
    mov al, 2
    cmp byte [esi + 108], 1
    jne .rk_l
    mov al, 1
    cmp word [esi + 0], '..'
    jne .rk_l
    cmp byte [esi + 2], 0
    jne .rk_l
    xor al, al
.rk_l:
    mov ah, 2
    cmp byte [edi + 108], 1
    jne .rk_r
    mov ah, 1
    cmp word [edi + 0], '..'
    jne .rk_r
    cmp byte [edi + 2], 0
    jne .rk_r
    xor ah, ah
.rk_r:
    cmp al, ah
    jbe .ld_so_inc
    push ecx
    mov ecx, SMB_DIR_ENT_SZ / 4
.ld_sw:
    mov eax, [esi]
    mov edx, [edi]
    mov [esi], edx
    mov [edi], eax
    add esi, 4
    add edi, 4
    loop .ld_sw
    pop ecx
.ld_so_inc:
    inc ecx
    jmp .ld_so_i
.ld_so_nx:
    inc dword [smb_enum_i]
    jmp .ld_so_o
.ld_done:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; smb_read_file: ESI = rel path, EDI = dst, ECX = max_bytes -> CF=1, EAX = read
; ----------------------------------------------------------------------------
smb_read_file:
    pushad
    mov [smb_rd_dst], edi
    mov [smb_rd_max], ecx
    mov dword [smb_rd_total], 0
    call smb_ensure_connected
    jnc .fail

    xor al, al                          ; regular file
    call smb_create_open
    jnc .fail

    ; target = min(EndOfFile, max_bytes)
    cmp dword [smb_cur_eof_hi], 0
    jne .tg_max
    mov eax, [smb_cur_eof_lo]
    cmp eax, [smb_rd_max]
    jbe .tg_ok
.tg_max:
    mov eax, [smb_rd_max]
.tg_ok:
    mov [smb_rd_target], eax

.rd_loop:
    mov eax, [smb_rd_total]
    cmp eax, [smb_rd_target]
    jae .rd_done
    mov ebx, [smb_rd_target]
    sub ebx, eax
    cmp ebx, [smb_max_read]
    jbe .cl_ok
    mov ebx, [smb_max_read]
.cl_ok:
    mov ax, 0x0008                      ; SMB2 READ
    mov ecx, 1
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    mov word  [edi + 0], 49             ; StructureSize
    mov byte  [edi + 2], 0              ; Padding
    mov byte  [edi + 3], 0              ; Reserved
    mov dword [edi + 4], ebx            ; Length
    mov eax, [smb_rd_total]
    mov dword [edi + 8], eax            ; Offset lo
    mov dword [edi + 12], 0             ; Offset hi
    push edi
    add edi, 16
    mov esi, smb_cur_fid
    mov ecx, 16
    rep movsb
    pop edi
    mov dword [edi + 32], 0             ; MinimumCount
    mov dword [edi + 36], 0             ; Channel
    mov dword [edi + 40], 0             ; RemainingBytes
    mov word  [edi + 44], 0
    mov word  [edi + 46], 0
    mov byte  [edi + 48], 0
    mov ecx, 64 + 49
    call smb_xchg
    jnc .rd_err
    cmp eax, 0xC0000011                 ; STATUS_END_OF_FILE
    je .rd_done
    test eax, eax
    jnz .rd_err

    mov ecx, [SMB_RX_BUF + 64 + 4]      ; DataLength
    test ecx, ecx
    jz .rd_done
    movzx esi, byte [SMB_RX_BUF + 64 + 2] ; DataOffset
    cmp esi, 64
    jb .rd_err
    cmp esi, 65536
    jae .rd_err
    mov eax, 65536
    sub eax, esi
    cmp ecx, eax
    jbe .dl_rx_ok
    mov ecx, eax
.dl_rx_ok:
    mov eax, [smb_rd_max]
    sub eax, [smb_rd_total]
    jbe .rd_done
    cmp ecx, eax
    jbe .dl_dst_ok
    mov ecx, eax
.dl_dst_ok:
    add esi, SMB_RX_BUF
    mov edi, [smb_rd_dst]
    add edi, [smb_rd_total]
    push ecx
    rep movsb
    pop ecx
    add [smb_rd_total], ecx
    jmp .rd_loop

.rd_done:
    call smb_close_fid
    mov eax, [smb_rd_total]
    mov [esp + 28], eax
    popad
    stc
    ret
.rd_err:
    call smb_close_fid
.fail:
    popad
    xor eax, eax
    clc
    ret

; ----------------------------------------------------------------------------
; Directory Navigation Helpers
; ----------------------------------------------------------------------------
; smb_build_rel_path: ESI = filename -> EDI = SMBW_PATH_REL ("cwd\filename")
smb_build_rel_path:
    pushad
    mov edi, SMB_WORK_BUF + SMBW_PATH_REL
    cmp byte [smb_cwd], 0
    je .cp_name
    push esi
    mov esi, smb_cwd
    call copy_z_adv
    mov byte [edi], '\'
    inc edi
    pop esi
.cp_name:
    call copy_z_adv
    mov byte [edi], 0
    popad
    ret

smb_cd_up:
    pushad
    mov esi, smb_cwd
    call str_len
    test eax, eax
    jz .done
.bk:
    dec eax
    js .clr
    cmp byte [smb_cwd + eax], '\'
    jne .bk
    mov byte [smb_cwd + eax], 0
    jmp .done
.clr:
    mov byte [smb_cwd], 0
.done:
    popad
    ret

; smb_cd: ESI = subdir name (".." goes up) — safe bounds up to 255 B
smb_cd:
    pushad
    cmp byte [esi], '.'
    jne .down
    cmp byte [esi + 1], '.'
    jne .down
    cmp byte [esi + 2], 0
    jne .down
    call smb_cd_up
    popad
    ret
.down:
    cmp byte [esi], 0
    je .done
    cmp byte [smb_cwd], 0
    je .root
    ; Measure cwd_len (EBX) and sub_len (EAX)
    push esi
    mov esi, smb_cwd
    call str_len
    mov ebx, eax                        ; cwd_len
    pop esi
    call str_len                        ; sub_len
    lea ecx, [ebx + eax + 2]
    cmp ecx, 255
    jae .done
    lea edi, [smb_cwd + ebx]
    mov byte [edi], '\'
    inc edi
    call copy_z_adv
    mov byte [edi], 0
    popad
    ret
.root:
    call str_len
    cmp eax, 255
    jae .done
    mov edi, smb_cwd
    call copy_z_adv
    mov byte [edi], 0
.done:
    popad
    ret

; smb_cd_and_list: ESI = subdir name -> CF=1 on success, rolls back on failure
smb_cd_and_list:
    pushad
    cmp byte [esi], '.'
    jne .descend
    cmp byte [esi + 1], '.'
    jne .descend
    cmp byte [esi + 2], 0
    jne .descend
    call smb_cd_up
    call smb_list_dir
    jnc .err_up
    mov dword [smb_status_ptr], str_smb_st_ok
    popad
    stc
    ret
.descend:
    call smb_cd
    call smb_list_dir
    jc .ok
    ; Roll back failed descend and restore previous listing
    call smb_cd_up
    call smb_list_dir
.err_up:
    mov dword [smb_status_ptr], str_smb_st_direrr
    popad
    clc
    ret
.ok:
    mov dword [smb_status_ptr], str_smb_st_ok
    popad
    stc
    ret

; ----------------------------------------------------------------------------
; Crypto Tables & State
; ----------------------------------------------------------------------------
md4_idx1: db 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
md4_s1:   db 3,7,11,19,3,7,11,19,3,7,11,19,3,7,11,19
md4_idx2: db 0,4,8,12,1,5,9,13,2,6,10,14,3,7,11,15
md4_s2:   db 3,5,9,13,3,5,9,13,3,5,9,13,3,5,9,13
md4_idx3: db 0,8,4,12,2,10,6,14,1,9,5,13,3,11,7,15
md4_s3:   db 3,9,11,15,3,9,11,15,3,9,11,15,3,9,11,15

md5_s:
    db 7,12,17,22,7,12,17,22,7,12,17,22,7,12,17,22
    db 5,9,14,20,5,9,14,20,5,9,14,20,5,9,14,20
    db 4,11,16,23,4,11,16,23,4,11,16,23,4,11,16,23
    db 6,10,15,21,6,10,15,21,6,10,15,21,6,10,15,21

md5_k:
    dd 0xd76aa478,0xe8c7b756,0x242070db,0xc1bdceee,0xf57c0faf,0x4787c62a,0xa8304613,0xfd469501
    dd 0x698098d8,0x8b44f7af,0xffff5bb1,0x895cd7be,0x6b901122,0xfd987193,0xa679438e,0x49b40821
    dd 0xf61e2562,0xc040b340,0x265e5a51,0xe9b6c7aa,0xd62f105d,0x02441453,0xd8a1e681,0xe7d3fbc8
    dd 0x21e1cde6,0xc33707d6,0xf4d50d87,0x455a14ed,0xa9e3e905,0xfcefa3f8,0x676f02d9,0x8d2a4c8a
    dd 0xfffa3942,0x8771f681,0x6d9d6122,0xfde5380c,0xa4beea44,0x4bdecfa9,0xf6bb4b60,0xbebfbc70
    dd 0x289b7ec6,0xeaa127fa,0xd4ef3085,0x04881d05,0xd9d4d039,0xe6db99e5,0x1fa27cf8,0xc4ac5665
    dd 0xf4292244,0x432aff97,0xab9423a7,0xfc93a039,0x655b59c3,0x8f0ccc92,0xffeff47d,0x85845dd1
    dd 0x6fa87e4f,0xfe2ce6e0,0xa3014314,0x4e0811a1,0xf7537e82,0xbd3af235,0x2ad7d2bb,0xeb86d391

str_st_abc:     db "abc", 0
str_st_hithere: db "Hi There", 0

smb_connected:      db 0
smb_suspended:      db 0
smb_crypto_ok:      db 0
smb_dialect:        dw 0
smb_port:           dw 445
smb_port_tmp:       dd 0
smb_ip:             dd 0
smb_max_read:       dd SMB_READ_CHUNK
smb_tree_id:        dd 0
smb_session_lo:     dd 0
smb_session_hi:     dd 0
smb_msg_id_lo:      dd 0
smb_msg_id_hi:      dd 0
smb_dir_count:      dd 0
smb_dir_scroll:     dd 0
smb_dir_sel:        dd 0
smb_last_nt:        dd 0
smb_status_ptr:     dd str_smb_st_idle

smb_tmp_isdir:      db 0
smb_qd_flags:       db 1
smb_tmp_next:       dd 0
smb_rd_dst:         dd 0
smb_rd_max:         dd 0
smb_rd_total:       dd 0
smb_rd_target:      dd 0

smb_ti_len:         dd 0
smb_u_len:          dd 0
smb_nt_len:         dd 0
smb_blob_len:       dd 0
smb_srv_chal:       times 8 db 0
smb_nt_hash:        times 16 db 0
smb_resp_key:       times 16 db 0
smb_nt_proof:       times 16 db 0
smb_cur_fid:        times 16 db 0
smb_cur_eof_lo:     dd 0
smb_cur_eof_hi:     dd 0

mh_out:             dd 0
mh_plen:            dd 0
mh_a:               dd 0
mh_b:               dd 0
mh_c:               dd 0
mh_d:               dd 0
mh_aa:              dd 0
mh_bb:              dd 0
mh_cc:              dd 0
mh_dd:              dd 0

hm5_out:            dd 0
hm5_msg:            dd 0
hm5_mlen:           dd 0
hm5_key:            dd 0
hm5_klen:           dd 0
hm5_inner:          times 16 db 0

str_smb_st_idle:    db "SMB2: Disconnected", 0
str_smb_st_conn:    db "SMB2: Connecting...", 0
str_smb_st_ok:      db "SMB2: Connected!", 0
str_smb_st_cfg:     db "SMB2: Enter Host & Share", 0
str_smb_st_dns:     db "SMB2: DNS/IP error", 0
str_smb_st_tcp:     db "SMB2: TCP connect failed", 0
str_smb_st_neg:     db "SMB2: Negotiate failed", 0
str_smb_st_auth:    db "SMB2: Auth failed", 0
str_smb_st_tree:    db "SMB2: Share connect failed", 0
str_smb_st_noip:    db "SMB2: No LAN link / IP", 0
str_smb_st_scan:    db "SMB2: Scanning LAN...", 0
str_smb_st_scok:    db "SMB2: Scan done! Click host.", 0
str_smb_st_sc0:     db "SMB2: No SMB servers found.", 0
str_smb_st_nohost:  db "SMB2: Enter or scan a Host", 0
str_smb_st_enum:    db "SMB2: Enumerating shares...", 0
str_smb_st_ipc:     db "SMB2: IPC$ connect failed", 0
str_smb_st_pipe:    db "SMB2: srvsvc pipe failed", 0
str_smb_st_rpc:     db "SMB2: SRVSVC RPC failed", 0
str_smb_st_shok:    db "SMB2: Shares ready! Click one.", 0
str_smb_st_direrr:  db "SMB2: Cannot open directory.", 0
str_smb_st_ld:      db "SMB2: Reading file...", 0
str_smb_st_aud:     db "SMB2: Playing in Media Player 95!", 0
str_smb_st_web:     db "SMB2: Opened in Cyber Browser!", 0
str_smb_st_bmp:     db "SMB2: Opened BMP in Paintbrush!", 0
str_smb_st_txt:     db "SMB2: Opened in Notepad!", 0
str_smb_st_vid:     db "Video format not yet supported (v0.15).", 0
str_smb_st_bin:     db "Binary file (use ->FS to save).", 0
str_smb_st_rerr:    db "SMB2: Failed to read file.", 0
str_smb_ipc:        db "IPC$", 0
str_smb_srvsvc:     db "srvsvc", 0
str_smb_guest:      db "Guest", 0
str_smb_empty:      db 0
str_smb_pfx_auth:   db "SMB2: Auth err ", 0
str_smb_pfx_neg:    db "SMB2: Neg err ", 0
str_smb_pfx_tree:   db "SMB2: Tree err ", 0
str_smb_pfx_pipe:   db "SMB2: Pipe err ", 0
smb_seq_blank:      db 1, 2, 4, 0xFF
smb_seq_user_ep:    db 0, 1, 3, 2, 0xFF

smb_signing:        db 0
smb_have_sess_key:  db 0
smb_srv_sec_mode:   dw 0
smb_sess_flags:     dw 0
smb_cur_mode:       db 0
smb_diag_pos:       dd 0
smb_sess_key:       times 16 db 0
smb_sig_tmp:        times 32 db 0
smb_h2_out:         dd 0
smb_h2_msg:         dd 0
smb_h2_mlen:        dd 0
smb_h2_key:         dd 0
smb_h2_klen:        dd 0
smb_h2_in:          times 32 db 0

smb_auth_mode:      db 0
smb_last_stage:     db 0
smb_u_ptr:          dd 0
smb_target_sh:      dd 0
smb_lm_len:         dd 0
smb_t3_flags:       dd 0
smb_srv_ts:         dd 0x12345678, 0x01DB5000

; 72-byte DCE/RPC Bind PDU for SRVSVC 4b324fc8-1670-01d3-1278-5a47bf6ee188 v3.0
rpc_bind_srvsvc:
    db 5, 0, 11, 0x03, 0x10, 0, 0, 0
    dw 72, 0
    dd 1
    dw 4280, 4280
    dd 0
    db 1, 0, 0, 0
    dw 0
    db 1, 0
    dd 0x4B324FC8
    dw 0x1670, 0x01D3
    db 0x12, 0x78, 0x5A, 0x47, 0xBF, 0x6E, 0xE1, 0x88
    dd 3
    dd 0x8A885D04
    dw 0x1CEB, 0x11C9
    db 0x9F, 0xE8, 0x08, 0x00, 0x2B, 0x10, 0x48, 0x60
    dd 2

smb_ui_view:        db 0
smb_pend_tries:     dd 0
smb_host_count:     dd 0
smb_host_scroll:    dd 0
smb_host_sel:       dd 0
smb_share_count:    dd 0
smb_share_scroll:   dd 0
smb_share_sel:      dd 0
smb_cand_count:     dd 0
smb_scan_req_port:  dw 0
smb_scan_alt_port:  dw 0
smb_scan_pfx:       dd 0
smb_scan_h:         dd 0
smb_scan_batch:     dd 0
smb_scan_idx:       dd 0
smb_nl_ent:         dd 0
smb_nl_ip:          dd 0
smb_rpc_chars:      dd 0
smb_enum_n:         dd 0
smb_enum_i:         dd 0
smb_enum_arr:       dd 0
smb_enum_str:       dd 0
smb_enum_end:       dd 0
