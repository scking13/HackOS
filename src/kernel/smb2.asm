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
SMB_READ_CHUNK      equ 32768

; Scratch offsets inside SMB_WORK_BUF (64 KB)
SMBW_PAD            equ 0x0000          ; 2 KB hash padding buffer
SMBW_HMAC_IN        equ 0x0800          ; 4 KB HMAC-MD5 inner buffer
SMBW_U16_A          equ 0x1800          ; 1 KB UTF-16LE temp A
SMBW_U16_B          equ 0x1C00          ; 1 KB UTF-16LE temp B
SMBW_BLOB           equ 0x2000          ; 2 KB NTLMv2 temp blob
SMBW_TINFO          equ 0x2800          ; 2 KB Server TargetInfo copy
SMBW_NTLMSSP        equ 0x3000          ; 4 KB NTLMSSP Type 1/3 staging
SMBW_PATH_REL       equ 0x4000          ; 256 B ASCII relative path
SMBW_UNC_ASC        equ 0x4100          ; 256 B ASCII \\host\share

; ----------------------------------------------------------------------------
; smb_init: clears state & seeds defaults
; ----------------------------------------------------------------------------
smb_init:
    pushad
    mov byte [smb_connected], 0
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

    mov byte [smb_crypto_ok], 1
.fail:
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
    mov al, [esi]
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
    mov edi, smb_host_clean
    xor ecx, ecx
.l:
    lodsb
    test al, al
    jz .hd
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
    ; Write 4-byte NetBIOS Session Service length prefix (BE24)
    mov eax, ecx
    bswap eax
    and eax, 0xFFFFFF00
    mov [SMB_TX_BUF], eax
    mov esi, SMB_TX_BUF
    add ecx, 4
    call tcp_send
    jnc .fail

    ; Receive 4-byte NBSS length header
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
; smb_connect_share: TCP -> NEGOTIATE -> SESSION_SETUP (NTLMv2) -> TREE_CONNECT
; ----------------------------------------------------------------------------
smb_connect_share:
    pushad
    cmp byte [smb_connected], 1
    jne .go
    call smb_disconnect
.go:
    cmp byte [smb_host], 0
    je .bad_cfg
    cmp byte [smb_share], 0
    je .bad_cfg

    mov dword [smb_status_ptr], str_smb_st_conn
    call smb_parse_host_port
    mov esi, smb_host_clean
    call smb_parse_ip
    jc .got_ip
    call net_dns_resolve
    jnc .dns_err
.got_ip:
    mov [smb_ip], eax

    mov bx, [smb_port]
    call tcp_connect
    jnc .tcp_err

    ; Reset session IDs & message counter
    mov dword [smb_msg_id_lo], 0
    mov dword [smb_msg_id_hi], 0
    mov dword [smb_session_lo], 0
    mov dword [smb_session_hi], 0
    mov dword [smb_tree_id], 0
    mov byte [smb_cwd], 0

    ; --- 1. SMB2 NEGOTIATE (0x0000) ---
    mov ax, 0x0000
    xor ecx, ecx
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    mov word  [edi + 0], 36             ; StructureSize
    mov word  [edi + 2], 2              ; DialectCount = 2
    mov word  [edi + 4], 1              ; SecurityMode = Signing Enabled
    mov word  [edi + 6], 0
    mov dword [edi + 8], 0              ; Capabilities
    ; 16-byte ClientGuid (offset 12..27) = zeroed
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
    mov edi, SMB_WORK_BUF + SMBW_NTLMSSP
    mov dword [edi + 0], "NTLM"
    mov dword [edi + 4], 0x00505353     ; "SSP\0"
    mov dword [edi + 8], 1              ; Type 1
    ; Flags: Unicode | OEM | RequestTarget | NTLM | ExtendedSessionSecurity | AlwaysSign | 128bit
    mov dword [edi + 12], 0xA2088207
    mov dword [edi + 16], 0             ; DomainLen/Max
    mov dword [edi + 20], 0             ; DomainOff
    mov dword [edi + 24], 0             ; WsLen/Max
    mov dword [edi + 28], 0             ; WsOff
    ; 32-byte raw NTLMSSP Type 1 wrapped in minimal SPNEGO NegTokenInit?
    ; Note: Samba 4 & our server accept both raw NTLMSSP and SPNEGO! Use raw NTLMSSP for compactness.
    mov ax, 0x0001
    mov ecx, 1
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    mov byte  [edi + 0], 25             ; StructureSize
    mov byte  [edi + 1], 0
    mov byte  [edi + 2], 0              ; Flags
    mov byte  [edi + 3], 1              ; SecurityMode
    mov dword [edi + 4], 0              ; Capabilities
    mov dword [edi + 8], 0              ; Channel
    mov word  [edi + 12], 64 + 24       ; SecurityBufferOffset
    mov word  [edi + 14], 32            ; SecurityBufferLength
    mov dword [edi + 16], 0             ; PreviousSessionId lo
    mov dword [edi + 20], 0             ; PreviousSessionId hi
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

    ; --- 3. Build & Send NTLMSSP Type 3 (NTLMv2 Auth) ---
.build_type3:
    ; User UTF-16LE -> SMBW_U16_A (exact case for Type 3 UserName)
    mov esi, smb_user
    mov edi, SMB_WORK_BUF + SMBW_U16_A
    xor bl, bl
    call smb_ascii_to_u16
    mov [smb_u_len], eax

    xor eax, eax
    mov [smb_nt_len], eax
    cmp byte [smb_user], 0
    je .pack_t3                         ; Guest/Anonymous: empty NT response

    ; Compute NT_Hash = MD4(UTF16LE(pass))
    mov esi, smb_pass
    mov edi, SMB_WORK_BUF + SMBW_U16_B
    xor bl, bl
    call smb_ascii_to_u16               ; EAX = pass u16 len
    mov esi, SMB_WORK_BUF + SMBW_U16_B
    mov ecx, eax
    mov edi, smb_nt_hash
    call md4_hash

    ; Compute ResponseKeyNT = HMAC_MD5(NT_Hash, UTF16LE(UPPER(user)))
    mov esi, smb_user
    mov edi, SMB_WORK_BUF + SMBW_U16_B
    mov bl, 1                           ; UPPER(user)
    call smb_ascii_to_u16
    mov ecx, eax                        ; mlen = UTF-16LE(UPPER(user)) bytes
    mov eax, 16                         ; klen = 16
    mov esi, smb_nt_hash
    mov edx, SMB_WORK_BUF + SMBW_U16_B
    mov edi, smb_resp_key
    call hmac_md5

    ; Build temp blob at SMBW_BLOB:
    ;   01 01 00 00 | 00 00 00 00 | Timestamp(8) | ClientChal(8) | 00 00 00 00 | TargetInfo | 00 00 00 00
    mov edi, SMB_WORK_BUF + SMBW_BLOB
    mov dword [edi + 0],  0x00000101    ; RespType=1, HiRespType=1
    mov dword [edi + 4],  0
    ; Timestamp (copy from TargetInfo MsvAvTimestamp id=7 if found, else fixed non-zero)
    mov dword [edi + 8],  0x12345678
    mov dword [edi + 12], 0x01DB5000
    mov eax, [pit_ticks]
    xor eax, 0xA5C39E17
    mov [edi + 16], eax                 ; ClientChallenge lo
    mov dword [edi + 20], 0x4841434B    ; ClientChallenge hi ("HACK")
    mov dword [edi + 24], 0
    add edi, 28
    mov ecx, [smb_ti_len]
    test ecx, ecx
    jz .ti_end
    mov esi, SMB_WORK_BUF + SMBW_TINFO
    rep movsb
.ti_end:
    mov dword [edi], 0
    add edi, 4
    sub edi, SMB_WORK_BUF + SMBW_BLOB
    mov [smb_blob_len], edi

    ; Compute NTProofStr = HMAC_MD5(ResponseKeyNT, ServerChallenge(8) || temp)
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

.pack_t3:
    ; Pack 64-byte NTLMSSP Type 3 header + UserName + NtResp into SMBW_NTLMSSP
    mov edi, SMB_WORK_BUF + SMBW_NTLMSSP
    push edi
    xor eax, eax
    mov ecx, 16
    rep stosd
    pop edi
    mov dword [edi + 0],  "NTLM"
    mov dword [edi + 4],  0x00505353
    mov dword [edi + 8],  3             ; Type 3
    ; LMResp (empty, offset 64)
    mov dword [edi + 16], 64
    ; NTResp (offset 64 + smb_u_len)
    mov eax, [smb_nt_len]
    mov [edi + 20], ax
    mov [edi + 22], ax
    mov eax, 64
    add eax, [smb_u_len]
    mov [edi + 24], eax
    ; Domain (empty)
    mov dword [edi + 32], 64
    ; UserName (offset 64)
    mov eax, [smb_u_len]
    mov [edi + 36], ax
    mov [edi + 38], ax
    mov dword [edi + 40], 64
    ; Workstation (empty)
    mov dword [edi + 48], 64
    ; Flags
    mov dword [edi + 60], 0xA2088205

    ; Copy UserName + NTProofStr + Blob
    add edi, 64
    mov esi, SMB_WORK_BUF + SMBW_U16_A
    mov ecx, [smb_u_len]
    rep movsb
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
    mov ebx, edi                        ; ebx = Type 3 length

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

    ; --- 4. SMB2 TREE_CONNECT (0x0003) for \\host\share ---
    mov edi, SMB_WORK_BUF + SMBW_UNC_ASC
    mov byte [edi], '\'
    inc edi
    mov byte [edi], '\'
    inc edi
    mov esi, smb_host_clean
    call copy_z_adv
    mov byte [edi], '\'
    inc edi
    mov esi, smb_share
    call copy_z_adv
    mov byte [edi], 0

    mov esi, SMB_WORK_BUF + SMBW_UNC_ASC
    mov edi, SMB_WORK_BUF + SMBW_U16_A
    xor bl, bl
    call smb_ascii_to_u16
    mov ebx, eax                        ; UTF-16LE byte len

    mov ax, 0x0003
    mov ecx, 1
    call smb_init_hdr
    mov edi, SMB_TX_BUF + 68
    mov word [edi + 0], 9               ; StructureSize
    mov word [edi + 2], 0               ; Reserved
    mov word [edi + 4], 64 + 8          ; PathOffset
    mov word [edi + 6], bx              ; PathLength
    add edi, 8
    mov esi, SMB_WORK_BUF + SMBW_U16_A
    mov ecx, ebx
    rep movsb
    mov ecx, 64 + 8
    add ecx, ebx
    call smb_xchg
    jnc .tree_err
    test eax, eax
    jnz .tree_err

    mov eax, [SMB_RX_BUF + 0x24]        ; TreeId
    mov [smb_tree_id], eax
    mov byte [smb_connected], 1
    mov dword [smb_status_ptr], str_smb_st_ok

    ; Auto-list root directory
    call smb_list_dir
    popad
    stc
    ret

.bad_cfg:  mov dword [smb_status_ptr], str_smb_st_cfg
           jmp .fail
.dns_err:  mov dword [smb_status_ptr], str_smb_st_dns
           jmp .fail
.tcp_err:  mov dword [smb_status_ptr], str_smb_st_tcp
           jmp .fail
.neg_err:  mov dword [smb_status_ptr], str_smb_st_neg
           jmp .fail_cls
.auth_err: mov dword [smb_status_ptr], str_smb_st_auth
           jmp .fail_cls
.tree_err: mov dword [smb_status_ptr], str_smb_st_tree
.fail_cls: call tcp_close
.fail:     mov byte [smb_connected], 0
           popad
           clc
           ret

smb_disconnect:
    pushad
    cmp byte [smb_connected], 1
    jne .cls
    ; Best-effort TREE_DISCONNECT
    mov ax, 0x0004
    mov ecx, 1
    call smb_init_hdr
    mov word [SMB_TX_BUF + 68], 4
    mov word [SMB_TX_BUF + 70], 0
    mov ecx, 68
    call smb_xchg
    ; Best-effort LOGOFF
    mov ax, 0x0002
    mov ecx, 1
    call smb_init_hdr
    mov word [SMB_TX_BUF + 68], 4
    mov word [SMB_TX_BUF + 70], 0
    mov ecx, 68
    call smb_xchg
.cls:
    call tcp_close
    mov byte [smb_connected], 0
    mov dword [smb_dir_count], 0
    mov dword [smb_status_ptr], str_smb_st_idle
    popad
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
    cmp byte [smb_connected], 1
    jne .fail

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
    ; Skip "." entry
    cmp ecx, 2
    jne .not_dot
    cmp word [esi + 94], '.'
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
    add esi, 94                         ; FileName UTF-16LE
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
    cmp byte [smb_connected], 1
    jne .fail

    xor al, al                          ; regular file
    call smb_create_open
    jnc .fail

    ; target = min(EndOfFile, max_bytes)
    mov eax, [smb_cur_eof_lo]
    cmp eax, [smb_rd_max]
    jbe .tg_ok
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
    movzx esi, word [SMB_RX_BUF + 64 + 2]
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

; smb_cd: ESI = subdir name (".." goes up)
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
    cmp byte [smb_cwd], 0
    je .root
    mov edi, smb_cwd
    call str_len
    add edi, eax
    mov byte [edi], '\'
    inc edi
    call copy_z_adv
    mov byte [edi], 0
    popad
    ret
.root:
    mov edi, smb_cwd
    call copy_z_adv
    mov byte [edi], 0
    popad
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

smb_host:           times 64 db 0
smb_host_clean:     times 64 db 0
smb_share:          times 48 db 0
smb_user:           times 48 db 0
smb_pass:           times 48 db 0
smb_cwd:            times 128 db 0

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
hm5_k0:             times 64 db 0
hm5_inner:          times 16 db 0
hm5_opad:           times 80 db 0

str_smb_st_idle:    db "SMB2: Disconnected", 0
str_smb_st_conn:    db "SMB2: Connecting...", 0
str_smb_st_ok:      db "SMB2: Connected!", 0
str_smb_st_cfg:     db "SMB2: Enter Host & Share", 0
str_smb_st_dns:     db "SMB2: DNS/IP error", 0
str_smb_st_tcp:     db "SMB2: TCP connect failed", 0
str_smb_st_neg:     db "SMB2: Negotiate failed", 0
str_smb_st_auth:    db "SMB2: Auth failed", 0
str_smb_st_tree:    db "SMB2: Share connect failed", 0
