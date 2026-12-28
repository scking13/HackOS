; ============================================================================
; HackOS Kernel - Pure 32-bit x86 SSH-2 Client, SFTP v3 & SCP Engine (v0.11)
; ============================================================================
; Key Exchange : curve25519-sha256, curve25519-sha256@libssh.org
; Ciphers      : aes128-gcm@openssh.com (RFC 5647), aes128-ctr + hmac-sha2-256
; Auth         : password, keyboard-interactive, none (if empty password)
; Subsystems   : Interactive PTY shell, remote exec, SFTP v3, legacy SCP
; Reuses sha256_hash, sha256_compress, sha256_iv, aes128_gcm_crypt,
; x25519_scalarmult, x25519_base9, tls_prng32 (tls.asm) and
; aes128_expand_key, aes128_encrypt_block (wpa2.asm).
; ============================================================================

; SSH-2 Message Numbers (RFC 4253 / 4252 / 4254)
SSH_MSG_DISCONNECT          equ 1
SSH_MSG_IGNORE              equ 2
SSH_MSG_UNIMPLEMENTED       equ 3
SSH_MSG_DEBUG               equ 4
SSH_MSG_SERVICE_REQUEST     equ 5
SSH_MSG_SERVICE_ACCEPT      equ 6
SSH_MSG_EXT_INFO            equ 7
SSH_MSG_KEXINIT             equ 20
SSH_MSG_NEWKEYS             equ 21
SSH_MSG_KEX_ECDH_INIT       equ 30
SSH_MSG_KEX_ECDH_REPLY      equ 31
SSH_MSG_USERAUTH_REQUEST    equ 50
SSH_MSG_USERAUTH_FAILURE    equ 51
SSH_MSG_USERAUTH_SUCCESS    equ 52
SSH_MSG_USERAUTH_BANNER     equ 53
SSH_MSG_USERAUTH_INFO_REQ   equ 60
SSH_MSG_USERAUTH_INFO_RESP  equ 61
SSH_MSG_GLOBAL_REQUEST      equ 80
SSH_MSG_REQUEST_FAILURE     equ 82
SSH_MSG_CHANNEL_OPEN        equ 90
SSH_MSG_CHANNEL_OPEN_CONF   equ 91
SSH_MSG_CHANNEL_OPEN_FAIL   equ 92
SSH_MSG_CHANNEL_WIN_ADJ     equ 93
SSH_MSG_CHANNEL_DATA        equ 94
SSH_MSG_CHANNEL_EXT_DATA    equ 95
SSH_MSG_CHANNEL_EOF         equ 96
SSH_MSG_CHANNEL_CLOSE       equ 97
SSH_MSG_CHANNEL_REQUEST     equ 98
SSH_MSG_CHANNEL_SUCCESS     equ 99
SSH_MSG_CHANNEL_FAILURE     equ 100

; Cipher Modes
SSH_CIPHER_NONE             equ 0
SSH_CIPHER_GCM              equ 1
SSH_CIPHER_CTR              equ 2

; High-level SSH Session States
SSH_ST_IDLE                 equ 0
SSH_ST_SHELL                equ 1
SSH_ST_EXEC                 equ 2
SSH_ST_SFTP                 equ 3
SSH_ST_SCP                  equ 4

; SFTP v3 Packet Types & Flags
SSH_FXP_INIT                equ 1
SSH_FXP_VERSION             equ 2
SSH_FXP_OPEN                equ 3
SSH_FXP_CLOSE               equ 4
SSH_FXP_READ                equ 5
SSH_FXP_WRITE               equ 6
SSH_FXP_OPENDIR             equ 11
SSH_FXP_READDIR             equ 12
SSH_FXP_REMOVE              equ 13
SSH_FXP_STATUS              equ 101
SSH_FXP_HANDLE              equ 102
SSH_FXP_DATA                equ 103
SSH_FXP_NAME                equ 104

SSH_FXF_READ                equ 0x00000001
SSH_FXF_WRITE               equ 0x00000002
SSH_FXF_CREAT               equ 0x00000008
SSH_FXF_TRUNC               equ 0x00000010

; SFTP RX stream reassembly buffer (16 KB at SSH_KEX_BUF + 16384)
SSH_SFTP_BUF                equ (SSH_KEX_BUF + 16384)
SSH_SFTP_BUF_CAP            equ 16384

; Host bookmark table
SSH_MAX_HOSTS               equ 16
SSH_HOST_ENTRY_SZ           equ 96      ; +0 valid(1), +1 alias(23), +24 target(72)

; KEX staging offsets inside SSH_KEX_BUF
SSH_IC_BUF                  equ (SSH_KEX_BUF + 0)       ; max 2048 B
SSH_IS_BUF                  equ (SSH_KEX_BUF + 2048)    ; max 4096 B
SSH_KS_BUF                  equ (SSH_KEX_BUF + 6144)    ; max 4096 B
SSH_SIG_BUF                 equ (SSH_KEX_BUF + 10240)   ; max 2048 B
SSH_MPINT_BUF               equ (SSH_KEX_BUF + 12288)   ; max 64 B
SSH_MSG_STAGE               equ (SSH_TX_BUF + 32768)    ; 32 KB msg staging
SSH_SFTP_TX_BUF             equ (SSH_STATE_BUF + 0)     ; 16 KB SFTP TX buf
SSH_HOSTS_BUF               equ (SSH_STATE_BUF + 16384) ; 4 KB host bookmarks

; ============================================================================
; 1. Initialization & Helper Encoders
; ============================================================================
ssh_init:
    pushad
    mov byte [ssh_tcp_open], 0
    mov byte [ssh_state], SSH_ST_IDLE
    mov byte [ssh_tx_cipher], SSH_CIPHER_NONE
    mov byte [ssh_rx_cipher], SSH_CIPHER_NONE
    mov byte [ssh_ctr_hdr_ready], 0
    mov dword [ssh_tx_seq], 0
    mov dword [ssh_rx_seq], 0
    mov dword [ssh_local_consumed], 0
    mov dword [ssh_remote_win], 0
    mov dword [ssh_remote_maxpkt], 16384
    mov dword [ssh_sftp_len], 0
    mov dword [ssh_sftp_pos], 0
    mov byte [ssh_tilde_armed], 1
    mov dword [ssh_io_timeout], 1000
    mov byte [ssh_port_str], 0
    mov edi, SSH_HOSTS_BUF
    xor eax, eax
    mov ecx, (SSH_MAX_HOSTS * SSH_HOST_ENTRY_SZ) / 4
    rep stosd
    popad
    ret

; Write big-endian uint32 EAX to [EDI], advance EDI by 4
ssh_put_u32:
    bswap eax
    mov [edi], eax
    bswap eax
    add edi, 4
    ret

; Read big-endian uint32 from [ESI] into EAX, advance ESI by 4
ssh_get_u32:
    mov eax, [esi]
    bswap eax
    add esi, 4
    ret

; Write SSH string (u32 len + bytes): ESI=src, ECX=len, EDI=dst (advances EDI)
ssh_put_str_len:
    push eax
    push ecx
    push esi
    mov eax, ecx
    call ssh_put_u32
    test ecx, ecx
    jz .d
    rep movsb
.d:
    pop esi
    pop ecx
    pop eax
    ret

; Write NUL-terminated SSH string: ESI=src_z, EDI=dst (advances EDI)
ssh_put_cstr:
    push eax
    push ecx
    push esi
    call str_len
    mov ecx, eax
    call ssh_put_str_len
    pop esi
    pop ecx
    pop eax
    ret

; ============================================================================
; 2. Streaming SHA-256, Unbounded HMAC-SHA256, AES-128-CTR, GCM IV, mpint
; ============================================================================
sha256_s_init:
    pushad
    mov esi, sha256_iv
    mov edi, s256_h
    mov ecx, 8
    rep movsd
    mov dword [shs_cnt_lo], 0
    mov dword [shs_cnt_hi], 0
    mov dword [shs_buf_len], 0
    popad
    ret

; sha256_s_update: ESI=data, ECX=len
sha256_s_update:
    pushad
    test ecx, ecx
    jz .done
    add [shs_cnt_lo], ecx
    adc dword [shs_cnt_hi], 0

    ; Fill partial buffer first if non-empty
    mov eax, [shs_buf_len]
    test eax, eax
    jz .full
    mov ebx, 64
    sub ebx, eax                        ; remaining space in shs_buf
    cmp ecx, ebx
    jb .only_buf
    push ecx
    lea edi, [shs_buf + eax]
    mov ecx, ebx
    rep movsb
    pop ecx
    sub ecx, ebx
    push esi
    push ecx
    mov esi, shs_buf
    call sha256_compress
    pop ecx
    pop esi
    mov dword [shs_buf_len], 0
.full:
    cmp ecx, 64
    jb .tail
    push ecx
    call sha256_compress
    pop ecx
    add esi, 64
    sub ecx, 64
    jmp .full
.tail:
    test ecx, ecx
    jz .done
    mov edi, shs_buf
    mov [shs_buf_len], ecx
    rep movsb
    jmp .done
.only_buf:
    lea edi, [shs_buf + eax]
    add [shs_buf_len], ecx
    rep movsb
.done:
    popad
    ret

; Helper: feed SSH string (u32 BE len + data) into streaming SHA-256
; ESI=data, ECX=len
sha256_s_update_sshstr:
    pushad
    mov eax, ecx
    bswap eax
    mov [shs_len_tmp], eax
    push esi
    push ecx
    mov esi, shs_len_tmp
    mov ecx, 4
    call sha256_s_update
    pop ecx
    pop esi
    call sha256_s_update
    popad
    ret

; sha256_s_final: EDI=out32
sha256_s_final:
    pushad
    mov [s256_out], edi
    mov ecx, [shs_buf_len]
    lea edi, [shs_buf + ecx]
    mov byte [edi], 0x80
    inc ecx
    ; Zero remaining bytes up to 64
    mov edx, 64
    sub edx, ecx
    jz .chk_extra
    push edi
    inc edi
    xor eax, eax
    push ecx
    mov ecx, edx
    rep stosb
    pop ecx
    pop edi
.chk_extra:
    cmp ecx, 56
    jbe .write_len
    mov esi, shs_buf
    call sha256_compress
    mov edi, shs_buf
    xor eax, eax
    mov ecx, 16
    rep stosd
.write_len:
    mov eax, [shs_cnt_lo]
    mov edx, [shs_cnt_hi]
    shld edx, eax, 3
    shl eax, 3
    bswap edx
    bswap eax
    mov [shs_buf + 56], edx
    mov [shs_buf + 60], eax
    mov esi, shs_buf
    call sha256_compress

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

; ssh_hmac_sha256_big: arbitrary-length HMAC-SHA256
; Input: ESI=key, EAX=key_len, EDX=msg, ECX=msg_len, EDI=out32
ssh_hmac_sha256_big:
    pushad
    mov [hm_b_out], edi
    mov [hm_b_msg], edx
    mov [hm_b_mlen], ecx
    mov [hm_b_key], esi
    mov [hm_b_klen], eax

    ; Zero k0 (64B)
    mov edi, hm_b_k0
    xor eax, eax
    mov ecx, 16
    rep stosd

    mov eax, [hm_b_klen]
    cmp eax, 64
    jbe .kcopy
    mov esi, [hm_b_key]
    mov ecx, eax
    mov edi, hm_b_k0
    call sha256_hash
    jmp .pads
.kcopy:
    test eax, eax
    jz .pads
    mov esi, [hm_b_key]
    mov edi, hm_b_k0
    mov ecx, eax
    rep movsb
.pads:
    xor ecx, ecx
.xp:
    mov al, [hm_b_k0 + ecx]
    mov bl, al
    xor al, 0x36
    xor bl, 0x5C
    mov [hm_b_ipad + ecx], al
    mov [hm_b_opad + ecx], bl
    inc ecx
    cmp ecx, 64
    jb .xp

    ; Inner = SHA256(ipad || msg)
    call sha256_s_init
    mov esi, hm_b_ipad
    mov ecx, 64
    call sha256_s_update
    mov esi, [hm_b_msg]
    mov ecx, [hm_b_mlen]
    call sha256_s_update
    mov edi, hm_b_inner
    call sha256_s_final

    ; Outer = SHA256(opad || inner)
    call sha256_s_init
    mov esi, hm_b_opad
    mov ecx, 64
    call sha256_s_update
    mov esi, hm_b_inner
    mov ecx, 32
    call sha256_s_update
    mov edi, [hm_b_out]
    call sha256_s_final
    popad
    ret

; ssh_hmac_sha256_seq: HMAC-SHA256(key32=ESI, uint32_be(seq=EAX) || data=EDX, len=ECX) -> EDI
ssh_hmac_sha256_seq:
    pushad
    bswap eax
    mov [hm_seq_be], eax
    mov [hm_b_out], edi
    mov [hm_b_msg], edx
    mov [hm_b_mlen], ecx
    mov [hm_b_key], esi

    ; Prepare pads for 32-byte key
    mov edi, hm_b_k0
    xor eax, eax
    mov ecx, 16
    rep stosd
    mov esi, [hm_b_key]
    mov edi, hm_b_k0
    mov ecx, 8
    rep movsd
    xor ecx, ecx
.xp:
    mov al, [hm_b_k0 + ecx]
    mov bl, al
    xor al, 0x36
    xor bl, 0x5C
    mov [hm_b_ipad + ecx], al
    mov [hm_b_opad + ecx], bl
    inc ecx
    cmp ecx, 64
    jb .xp

    ; Inner = SHA256(ipad || seq_be || data)
    call sha256_s_init
    mov esi, hm_b_ipad
    mov ecx, 64
    call sha256_s_update
    mov esi, hm_seq_be
    mov ecx, 4
    call sha256_s_update
    mov esi, [hm_b_msg]
    mov ecx, [hm_b_mlen]
    call sha256_s_update
    mov edi, hm_b_inner
    call sha256_s_final

    ; Outer = SHA256(opad || inner)
    call sha256_s_init
    mov esi, hm_b_opad
    mov ecx, 64
    call sha256_s_update
    mov esi, hm_b_inner
    mov ecx, 32
    call sha256_s_update
    mov edi, [hm_b_out]
    call sha256_s_final
    popad
    ret

; ssh_aes128_ctr_crypt: stateful AES-128-CTR (RFC 4344)
; Input: ESI=key16, EDI=ctr16_inout, EBX=buf_inout, ECX=len (multiple of 16 for streaming)
ssh_aes128_ctr_crypt:
    pushad
    mov [ctr_iv_ptr], edi
    mov [ctr_buf_ptr], ebx
    mov [ctr_rem], ecx
    call aes128_expand_key

.blk:
    mov ecx, [ctr_rem]
    test ecx, ecx
    jz .done
    mov esi, [ctr_iv_ptr]
    mov edi, ctr_ks
    call aes128_encrypt_block

    ; Increment 128-bit big-endian counter at ctr_iv_ptr
    mov esi, [ctr_iv_ptr]
    mov ecx, 15
.inc_l:
    inc byte [esi + ecx]
    jnz .inc_d
    dec ecx
    jns .inc_l
.inc_d:
    mov ecx, [ctr_rem]
    cmp ecx, 16
    jbe .xlen_ok
    mov ecx, 16
.xlen_ok:
    mov ebx, [ctr_buf_ptr]
    xor edx, edx
.xl:
    mov al, [ctr_ks + edx]
    xor [ebx + edx], al
    inc edx
    cmp edx, ecx
    jb .xl
    add [ctr_buf_ptr], ecx
    sub [ctr_rem], ecx
    jmp .blk
.done:
    popad
    ret

; ssh_gcm_inc_iv: RFC 5647 §7.1 — increments 64-bit BE counter in bytes [4..11]
; Input: EDI=iv12_ptr
ssh_gcm_inc_iv:
    push eax
    push ecx
    mov ecx, 11
.l:
    inc byte [edi + ecx]
    jnz .done
    dec ecx
    cmp ecx, 4
    jae .l
.done:
    pop ecx
    pop eax
    ret

; ssh_encode_mpint: RFC 4251 mpint encoding of 32-byte big-endian unsigned int
; Input:  ESI=raw32_be, EDI=dst
; Output: EAX=total bytes written (4 + encoded_len), CF=0 if all-zero (invalid DH ss)
ssh_encode_mpint:
    push ebx
    push ecx
    push edx
    push esi
    push edi

    mov ecx, 32
.skip0:
    test ecx, ecx
    jz .zero
    cmp byte [esi], 0
    jne .got_msb
    inc esi
    dec ecx
    jmp .skip0
.got_msb:
    mov edx, ecx                        ; raw significant length
    xor ebx, ebx                        ; extra 0x00 byte flag
    test byte [esi], 0x80
    jz .no_pad
    inc edx
    mov ebx, 1
.no_pad:
    mov eax, edx
    call ssh_put_u32
    test ebx, ebx
    jz .cp
    mov byte [edi], 0
    inc edi
.cp:
    rep movsb
    lea eax, [edx + 4]
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.zero:
    xor eax, eax
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; ============================================================================
; 3. Boot Self-Tests (mpint, GCM IV carry, AES-128-CTR, HMAC-SHA256 > 192B)
; ============================================================================
ssh_selftest:
    pushad
    mov byte [ssh_selftest_ok], 0
    mov byte [ssh_st_step], 1

    ; 1. mpint edge cases
    ; Case A: 0x80.. -> len=33, leading 0x00
    mov edi, ssh_st_tmp
    xor eax, eax
    mov ecx, 8
    rep stosd
    mov byte [ssh_st_tmp + 0], 0x80
    mov esi, ssh_st_tmp
    mov edi, ssh_st_out
    call ssh_encode_mpint
    jnc .done
    cmp eax, 37
    jne .done
    cmp dword [ssh_st_out], 0x21000000  ; BE 33
    jne .done
    cmp byte [ssh_st_out + 4], 0x00
    jne .done
    cmp byte [ssh_st_out + 5], 0x80
    jne .done

    ; Case B: 0x7F.. -> len=32
    mov byte [ssh_st_tmp + 0], 0x7F
    mov esi, ssh_st_tmp
    mov edi, ssh_st_out
    call ssh_encode_mpint
    jnc .done
    cmp eax, 36
    jne .done
    cmp dword [ssh_st_out], 0x20000000  ; BE 32
    jne .done

    ; Case C: 0x00, 0x7F.. -> len=31
    mov byte [ssh_st_tmp + 0], 0x00
    mov byte [ssh_st_tmp + 1], 0x7F
    mov esi, ssh_st_tmp
    mov edi, ssh_st_out
    call ssh_encode_mpint
    jnc .done
    cmp eax, 35
    jne .done
    cmp dword [ssh_st_out], 0x1F000000  ; BE 31
    jne .done

    ; Case D: 0x00, 0x80.. -> len=32 (leading 0x00 kept!)
    mov byte [ssh_st_tmp + 1], 0x80
    mov esi, ssh_st_tmp
    mov edi, ssh_st_out
    call ssh_encode_mpint
    jnc .done
    cmp eax, 36
    jne .done
    cmp dword [ssh_st_out], 0x20000000
    jne .done
    cmp byte [ssh_st_out + 4], 0x00
    jne .done
    cmp byte [ssh_st_out + 5], 0x80
    jne .done

    ; 2. RFC 5647 GCM IV carry across 32-bit boundary
    mov byte [ssh_st_step], 2
    mov dword [ssh_st_tmp + 0], 0x44332211
    mov dword [ssh_st_tmp + 4], 0x00000000
    mov dword [ssh_st_tmp + 8], 0xFFFFFFFF
    mov edi, ssh_st_tmp
    call ssh_gcm_inc_iv
    cmp dword [ssh_st_tmp + 0], 0x44332211
    jne .done
    cmp dword [ssh_st_tmp + 4], 0x01000000  ; BE 1
    jne .done
    cmp dword [ssh_st_tmp + 8], 0x00000000
    jne .done

    ; 3. NIST SP 800-38A F.5.1 AES-128-CTR (64 bytes)
    mov byte [ssh_st_step], 3
    mov esi, ssh_st_ctr_iv
    mov edi, ssh_st_tmp
    mov ecx, 4
    rep movsd
    mov esi, ssh_st_ctr_pt
    mov edi, ssh_st_out
    mov ecx, 16
    rep movsd
    mov esi, ssh_st_ctr_key
    mov edi, ssh_st_tmp
    mov ebx, ssh_st_out
    mov ecx, 64
    call ssh_aes128_ctr_crypt
    mov esi, ssh_st_out
    mov edi, ssh_st_ctr_exp
    mov ecx, 64
    repe cmpsb
    jne .done

    ; 4. Unbounded HMAC-SHA256: RFC 4231 TC2 + 256-byte message (> 192B TLS cap!)
    mov byte [ssh_st_step], 4
    mov esi, st_hmac_key
    mov eax, 4
    mov edx, st_hmac_msg
    mov ecx, 28
    mov edi, ssh_st_out
    call ssh_hmac_sha256_big
    mov esi, ssh_st_out
    mov edi, st_exp_hmac2
    mov ecx, 32
    repe cmpsb
    jne .done

    mov byte [ssh_st_step], 5
    ; Build msg = 0x00..0xFF in SSH_TX_BUF
    xor ecx, ecx
.fill256:
    mov [SSH_TX_BUF + ecx], cl
    inc ecx
    cmp ecx, 256
    jb .fill256
    mov esi, ssh_st_hm_key
    mov eax, 16
    mov edx, SSH_TX_BUF
    mov ecx, 256
    mov edi, ssh_st_out
    call ssh_hmac_sha256_big
    mov esi, ssh_st_out
    mov edi, ssh_st_hm_exp
    mov ecx, 32
    repe cmpsb
    jne .done

    mov byte [ssh_st_step], 6
    mov byte [ssh_selftest_ok], 1
.done:
    popad
    ret

; ============================================================================
; 4. Binary Packet Layer (none, aes128-gcm@openssh.com, aes128-ctr+hmac)
; ============================================================================
; ssh_send_pkt: ESI=payload, ECX=payload_len -> CF=1 on success
ssh_send_pkt:
    pushad
    mov [ssh_pkt_pay], esi
    mov [ssh_pkt_len], ecx

    ; Choose block alignment: 16 for GCM/CTR, 8 for plain
    mov bl, [ssh_tx_cipher]
    cmp bl, SSH_CIPHER_GCM
    je .pad_gcm
    cmp bl, SSH_CIPHER_CTR
    je .pad_ctr

    ; --- Plaintext (block = 8, total = 4 + 1 + len + pad) ---
    mov eax, ecx
    add eax, 5
    mov edx, eax
    and edx, 7
    mov ebp, 8
    sub ebp, edx
    cmp ebp, 4
    jae .pl_ok
    add ebp, 8
.pl_ok:
    mov eax, ecx
    add eax, 1
    add eax, ebp                        ; packet_length
    mov edi, SSH_TX_BUF
    call ssh_put_u32
    mov edx, ebp
    mov [edi], dl
    inc edi
    mov esi, [ssh_pkt_pay]
    mov ecx, [ssh_pkt_len]
    rep movsb
    call .fill_pad
    mov ecx, edi
    sub ecx, SSH_TX_BUF
    mov esi, SSH_TX_BUF
    call tcp_send
    inc dword [ssh_tx_seq]
    popad
    stc
    ret

    ; --- AES-128-GCM@openssh.com (RFC 5647: pkt_len=AAD, 1+len+pad % 16 == 0) ---
.pad_gcm:
    mov eax, ecx
    add eax, 1                          ; pad_len byte + payload
    mov edx, eax
    and edx, 15
    mov ebp, 16
    sub ebp, edx
    cmp ebp, 4
    jae .gm_ok
    add ebp, 16
.gm_ok:
    mov eax, ecx
    add eax, 1
    add eax, ebp                        ; packet_length (multiple of 16)
    mov [ssh_tmp_plen], eax
    mov edi, SSH_TX_BUF
    call ssh_put_u32                    ; AAD = 4-byte BE packet_length
    mov edx, ebp
    mov [edi], dl                       ; padding_length
    inc edi
    mov esi, [ssh_pkt_pay]
    mov ecx, [ssh_pkt_len]
    rep movsb
    call .fill_pad

    ; Encrypt in-place from SSH_TX_BUF+4, length = ssh_tmp_plen, tag at +4+plen
    mov dword [gcm_key], ssh_tx_key
    mov dword [gcm_nonce], ssh_tx_iv
    mov dword [gcm_aad], SSH_TX_BUF
    mov dword [gcm_aad_len], 4
    mov dword [gcm_in], SSH_TX_BUF + 4
    mov eax, [ssh_tmp_plen]
    mov [gcm_in_len], eax
    mov dword [gcm_out], SSH_TX_BUF + 4
    lea edx, [SSH_TX_BUF + 4 + eax]
    mov [gcm_tag], edx
    mov byte [gcm_is_dec], 0
    call aes128_gcm_crypt

    ; Increment RFC 5647 invocation counter
    mov edi, ssh_tx_iv
    call ssh_gcm_inc_iv

    ; Send 4 + plen + 16
    mov esi, SSH_TX_BUF
    mov ecx, [ssh_tmp_plen]
    add ecx, 20
    call tcp_send
    inc dword [ssh_tx_seq]
    popad
    stc
    ret

    ; --- AES-128-CTR + HMAC-SHA2-256 (EtM=NO: HMAC over seq || plaintext_pkt) ---
.pad_ctr:
    mov eax, ecx
    add eax, 5                          ; 4B len + 1B pad_len + payload
    mov edx, eax
    and edx, 15
    mov ebp, 16
    sub ebp, edx
    cmp ebp, 4
    jae .ct_ok
    add ebp, 16
.ct_ok:
    mov eax, ecx
    add eax, 1
    add eax, ebp                        ; packet_length
    mov edi, SSH_TX_BUF
    call ssh_put_u32
    mov edx, ebp
    mov [edi], dl
    inc edi
    mov esi, [ssh_pkt_pay]
    mov ecx, [ssh_pkt_len]
    rep movsb
    call .fill_pad

    mov ecx, edi
    sub ecx, SSH_TX_BUF                 ; total plaintext pkt len (multiple of 16)
    mov [ssh_tmp_plen], ecx

    ; MAC = HMAC-SHA256(ssh_tx_mac, uint32_be(seq) || plaintext_pkt) -> at end
    mov esi, ssh_tx_mac
    mov eax, [ssh_tx_seq]
    mov edx, SSH_TX_BUF
    lea edi, [SSH_TX_BUF + ecx]
    call ssh_hmac_sha256_seq

    ; Encrypt plaintext pkt in-place with stateful AES-128-CTR
    mov esi, ssh_tx_key
    mov edi, ssh_tx_iv
    mov ebx, SSH_TX_BUF
    mov ecx, [ssh_tmp_plen]
    call ssh_aes128_ctr_crypt

    ; Send encrypted pkt + 32B MAC
    mov esi, SSH_TX_BUF
    mov ecx, [ssh_tmp_plen]
    add ecx, 32
    call tcp_send
    inc dword [ssh_tx_seq]
    popad
    stc
    ret

.fill_pad:
    ; Writes EBP pseudo-random padding bytes to EDI
    push eax
    push ecx
    mov ecx, ebp
.fp_l:
    rdtsc
    xor al, cl
    xor al, [pit_ticks]
    mov [edi], al
    inc edi
    dec ecx
    jnz .fp_l
    pop ecx
    pop eax
    ret

; Internal helper: copy ECX bytes from TCP_RX_BUF[tcp_rx_pos] -> EDI, consume
ssh_tcp_consume:
    pushad
    mov esi, TCP_RX_BUF
    add esi, [tcp_rx_pos]
    push ecx
    rep movsb
    pop ecx
    add [tcp_rx_pos], ecx
    mov eax, [tcp_rx_pos]
    cmp eax, [tcp_rx_len]
    jne .d
    mov dword [tcp_rx_pos], 0
    mov dword [tcp_rx_len], 0
.d:
    popad
    ret

; ssh_recv_pkt_nb: non-blocking receive of one complete SSH binary packet
; Output:
;   CF=1: packet ready! AL=msg_type, ESI=payload_ptr, ECX=payload_len
;   CF=0: EAX=0 (need more bytes), EAX=1 (error / EOF / bad MAC)
ssh_recv_pkt_nb:
    push ebx
    push edx
    push edi
    push ebp

    call tcp_poll_rx
    mov eax, [tcp_rx_len]
    sub eax, [tcp_rx_pos]               ; avail bytes

    mov bl, [ssh_rx_cipher]
    cmp bl, SSH_CIPHER_GCM
    je .rx_gcm
    cmp bl, SSH_CIPHER_CTR
    je .rx_ctr

    ; --- Plaintext RX ---
    cmp eax, 4
    jb .need_more
    mov esi, TCP_RX_BUF
    add esi, [tcp_rx_pos]
    mov ecx, [esi]
    bswap ecx                           ; packet_length
    cmp ecx, 5
    jb .bad
    cmp ecx, 35000
    ja .bad
    lea edx, [ecx + 4]
    cmp eax, edx
    jb .need_more
    push ecx
    mov edi, SSH_RX_BUF
    mov ecx, edx
    call ssh_tcp_consume
    pop ecx
    jmp .unpack

    ; --- AES-128-GCM@openssh.com RX ---
.rx_gcm:
    cmp eax, 4
    jb .need_more
    mov esi, TCP_RX_BUF
    add esi, [tcp_rx_pos]
    mov ecx, [esi]
    bswap ecx                           ; packet_length (unencrypted AAD)
    cmp ecx, 16
    jb .bad
    cmp ecx, 35000
    ja .bad
    test ecx, 15
    jnz .bad
    lea edx, [ecx + 20]                 ; 4B len + plen + 16B tag
    cmp eax, edx
    jb .need_more
    mov [ssh_rx_plen], ecx
    mov edi, SSH_RX_BUF
    mov ecx, edx
    call ssh_tcp_consume

    mov dword [gcm_key], ssh_rx_key
    mov dword [gcm_nonce], ssh_rx_iv
    mov dword [gcm_aad], SSH_RX_BUF
    mov dword [gcm_aad_len], 4
    mov dword [gcm_in], SSH_RX_BUF + 4
    mov eax, [ssh_rx_plen]
    mov [gcm_in_len], eax
    mov dword [gcm_out], SSH_RX_BUF + 4
    lea edx, [SSH_RX_BUF + 4 + eax]
    mov [gcm_tag], edx
    mov byte [gcm_is_dec], 1
    call aes128_gcm_crypt
    jnc .bad

    mov edi, ssh_rx_iv
    call ssh_gcm_inc_iv
    mov ecx, [ssh_rx_plen]
    jmp .unpack

    ; --- AES-128-CTR + HMAC-SHA2-256 RX ---
.rx_ctr:
    cmp byte [ssh_ctr_hdr_ready], 1
    je .ctr_body
    cmp eax, 16
    jb .need_more
    mov edi, ssh_ctr_blk0
    mov ecx, 16
    call ssh_tcp_consume
    mov esi, ssh_rx_key
    mov edi, ssh_rx_iv
    mov ebx, ssh_ctr_blk0
    mov ecx, 16
    call ssh_aes128_ctr_crypt

    mov ecx, [ssh_ctr_blk0]
    bswap ecx                           ; packet_length
    cmp ecx, 12
    jb .bad
    cmp ecx, 35000
    ja .bad
    lea edx, [ecx + 4]
    test edx, 15
    jnz .bad
    mov [ssh_rx_plen], ecx
    mov byte [ssh_ctr_hdr_ready], 1
    mov eax, [tcp_rx_len]
    sub eax, [tcp_rx_pos]

.ctr_body:
    mov ecx, [ssh_rx_plen]
    lea edx, [ecx + 4 - 16 + 32]        ; remaining ciphertext + 32B MAC
    cmp eax, edx
    jb .need_more

    ; Copy decrypted first 16 bytes into SSH_RX_BUF
    mov esi, ssh_ctr_blk0
    mov edi, SSH_RX_BUF
    mov ecx, 4
    rep movsd

    ; Consume remaining ciphertext + MAC into SSH_RX_BUF + 16
    mov ecx, [ssh_rx_plen]
    sub ecx, 12                         ; (plen + 4) - 16
    push ecx
    add ecx, 32                         ; + 32B MAC
    mov edi, SSH_RX_BUF + 16
    call ssh_tcp_consume
    pop ecx

    ; Decrypt remaining ciphertext
    test ecx, ecx
    jz .ctr_mac
    push ecx
    mov esi, ssh_rx_key
    mov edi, ssh_rx_iv
    mov ebx, SSH_RX_BUF + 16
    call ssh_aes128_ctr_crypt
    pop ecx

.ctr_mac:
    mov byte [ssh_ctr_hdr_ready], 0
    mov ecx, [ssh_rx_plen]
    add ecx, 4                          ; total plaintext pkt len
    push ecx
    mov esi, ssh_rx_mac
    mov eax, [ssh_rx_seq]
    mov edx, SSH_RX_BUF
    mov edi, ssh_calc_mac
    call ssh_hmac_sha256_seq
    pop ecx

    ; Constant-time compare 32B MAC at SSH_RX_BUF + ecx
    lea esi, [SSH_RX_BUF + ecx]
    mov edi, ssh_calc_mac
    xor edx, edx
    xor ebx, ebx
.mc:
    mov eax, [esi + ebx*4]
    xor eax, [edi + ebx*4]
    or edx, eax
    inc ebx
    cmp ebx, 8
    jb .mc
    test edx, edx
    jnz .bad
    mov ecx, [ssh_rx_plen]

.unpack:
    movzx edx, byte [SSH_RX_BUF + 4]    ; padding_length
    cmp edx, 4
    jb .bad
    cmp edx, ecx
    jae .bad
    sub ecx, edx
    dec ecx                             ; payload_len = plen - pad_len - 1
    cmp ecx, 1
    jb .bad
    inc dword [ssh_rx_seq]
    mov esi, SSH_RX_BUF + 5
    mov al, [esi]
    pop ebp
    pop edi
    pop edx
    pop ebx
    stc
    ret

.need_more:
    cmp byte [tcp_eof], 1
    je .bad
    xor eax, eax
    pop ebp
    pop edi
    pop edx
    pop ebx
    clc
    ret
.bad:
    mov eax, 1
    pop ebp
    pop edi
    pop edx
    pop ebx
    clc
    ret

; ssh_recv_pkt: blocking with timeout EDX ticks -> CF=1 ok (AL=type, ESI=pay, ECX=len)
ssh_recv_pkt:
    push ebp
    push edx
    mov ebp, [pit_ticks]
    add ebp, edx
.l:
    call ssh_recv_pkt_nb
    jc .ok
    test eax, eax
    jnz .fail
    cmp [pit_ticks], ebp
    jae .fail
    hlt
    jmp .l
.ok:
    pop edx
    pop ebp
    stc
    ret
.fail:
    pop edx
    pop ebp
    clc
    ret

; ssh_recv_pkt_filtered: blocks and skips IGNORE/DEBUG/EXT_INFO, replies to GLOBAL_REQUEST
ssh_recv_pkt_filtered:
    push edx
.again:
    call ssh_recv_pkt
    jnc .fail
    cmp al, SSH_MSG_IGNORE
    je .again
    cmp al, SSH_MSG_DEBUG
    je .again
    cmp al, SSH_MSG_EXT_INFO
    je .again
    cmp al, SSH_MSG_GLOBAL_REQUEST
    jne .chk_banner
    call ssh_handle_global_req
    jmp .again
.chk_banner:
    cmp al, SSH_MSG_USERAUTH_BANNER
    jne .ok
    call ssh_print_banner
    jmp .again
.ok:
    pop edx
    stc
    ret
.fail:
    pop edx
    clc
    ret

ssh_handle_global_req:
    pushad
    ; Format: 80, string(req_name), boolean(want_reply)
    cmp ecx, 6
    jb .d
    add esi, 1
    call ssh_get_u32
    lea esi, [esi + eax]
    cmp byte [esi], 0
    je .d
    mov byte [ssh_ctrl_tmp], SSH_MSG_REQUEST_FAILURE
    mov esi, ssh_ctrl_tmp
    mov ecx, 1
    call ssh_send_pkt
.d:
    popad
    ret

ssh_print_banner:
    pushad
    cmp ecx, 5
    jb .d
    add esi, 1
    call ssh_get_u32
    mov ecx, eax
    cmp ecx, 2000
    jbe .pl
    mov ecx, 2000
.pl:
    push ecx
    push esi
    mov al, 3
    call term_set_attr
    pop esi
    pop ecx
.l:
    test ecx, ecx
    jz .end
    lodsb
    call term_put_char
    dec ecx
    jmp .l
.end:
    xor al, al
    call term_set_attr
.d:
    popad
    ret

; ============================================================================
; 5. Version Exchange, KEX (curve25519-sha256), Key Derivation, TOFU
; ============================================================================
; Read a single CRLF/LF line from TCP stream into EDI (max ECX) -> EAX=len (excl CR/LF), CF=1 ok
ssh_read_line:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    mov ebx, edi                        ; start
    lea edx, [edi + ecx - 1]            ; end limit
.l:
    push ebx
    push edx
    mov ecx, 1
    mov edx, [ssh_io_timeout]
    call tcp_recv_exact
    pop edx
    pop ebx
    jnc .fail
    mov al, [edi]
    cmp al, 10                          ; LF
    je .done
    cmp al, 13                          ; CR (skip)
    je .l
    cmp edi, edx
    jae .l
    inc edi
    jmp .l
.done:
    mov byte [edi], 0
    mov eax, edi
    sub eax, ebx
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.fail:
    mov byte [edi], 0
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; RFC 4253 §7.1 name-list negotiation:
;   EDI = client list (comma-sep NUL-term)
;   ESI = server list (non-NUL, length ECX)
; Output: CF=1 if match found, EDX = 0-based index of chosen client algorithm
ssh_pick_algo:
    push eax
    push ebx
    push ecx
    push esi
    push edi
    mov [pa_srv_ptr], esi
    mov [pa_srv_len], ecx
    xor edx, edx                        ; client index

.cli_tok:
    cmp byte [edi], 0
    je .no_match
    ; Measure client token length
    mov ebx, edi
    xor eax, eax
.cm:
    mov cl, [ebx + eax]
    test cl, cl
    jz .cm_d
    cmp cl, ','
    je .cm_d
    inc eax
    jmp .cm
.cm_d:
    mov [pa_tok_len], eax
    mov [pa_tok_ptr], ebx

    ; Search server list for exact match
    push edx
    mov esi, [pa_srv_ptr]
    mov ecx, [pa_srv_len]
.srv_tok:
    test ecx, ecx
    jz .srv_miss
    ; Measure server token
    xor eax, eax
.sm:
    cmp eax, ecx
    jae .sm_d
    cmp byte [esi + eax], ','
    je .sm_d
    inc eax
    jmp .sm
.sm_d:
    cmp eax, [pa_tok_len]
    jne .srv_next
    push ecx
    push esi
    push edi
    mov edi, [pa_tok_ptr]
    mov ecx, eax
    repe cmpsb
    pop edi
    pop esi
    pop ecx
    je .srv_hit
.srv_next:
    add esi, eax
    sub ecx, eax
    test ecx, ecx
    jz .srv_miss
    inc esi                             ; skip ','
    dec ecx
    jmp .srv_tok
.srv_hit:
    pop edx
    pop edi
    pop esi
    pop ecx
    pop ebx
    pop eax
    stc
    ret
.srv_miss:
    pop edx
    inc edx
    mov eax, [pa_tok_len]
    add edi, eax
    cmp byte [edi], ','
    jne .cli_tok
    inc edi
    jmp .cli_tok
.no_match:
    pop edi
    pop esi
    pop ecx
    pop ebx
    pop eax
    clc
    ret

; ssh_connect: EAX=ip_be, BX=port_ho, ESI=host_z, EDI=user_z, EDX=pass_z
; Output: CF=1 on authenticated SSH session channel open!
ssh_connect:
    pushad
    mov [ssh_ip], eax
    mov [ssh_port], bx
    mov [ssh_host_ptr], esi
    mov [ssh_user_ptr], edi
    mov [ssh_pass_ptr], edx

    ; Copy host, user, pass into persistent buffers
    mov edi, ssh_host_buf
    mov esi, [ssh_host_ptr]
    call copy_z_lim64
    mov edi, ssh_user_buf
    mov esi, [ssh_user_ptr]
    call copy_z_lim32
    mov edi, ssh_pass_buf
    mov esi, [ssh_pass_ptr]
    call copy_z_lim64

    ; Reset transport state
    mov byte [ssh_tx_cipher], SSH_CIPHER_NONE
    mov byte [ssh_rx_cipher], SSH_CIPHER_NONE
    mov byte [ssh_ctr_hdr_ready], 0
    mov dword [ssh_tx_seq], 0
    mov dword [ssh_rx_seq], 0
    mov dword [ssh_local_consumed], 0
    mov dword [ssh_sftp_len], 0
    mov dword [ssh_sftp_pos], 0
    mov byte [ssh_state], SSH_ST_IDLE
    mov dword [ssh_io_timeout], 1000
    mov dword [ssh_err_ptr], str_ssh_err_tcp

    ; Format port string for known_hosts / status bar
    mov edi, ssh_port_str
    movzx eax, word [ssh_port]
    call fmt_dec

    mov eax, [ssh_ip]
    mov bx, [ssh_port]
    call tcp_connect
    jnc .fail_no_close
    mov byte [ssh_tcp_open], 1

    ; 1. Send client version banner
    mov esi, str_ssh_vc_crlf
    mov ecx, str_ssh_vc_crlf_end - str_ssh_vc_crlf
    call tcp_send

    ; 2. Read server version banner (skip pre-banner lines until "SSH-")
    mov dword [ssh_err_ptr], str_ssh_err_ver
    mov ebp, 16
.ver_l:
    mov edi, ssh_vs_buf
    mov ecx, 255
    call ssh_read_line
    jnc .fail
    cmp eax, 8
    jb .ver_nx
    cmp dword [ssh_vs_buf], "SSH-"
    je .ver_ok
.ver_nx:
    dec ebp
    jnz .ver_l
    jmp .fail
.ver_ok:
    mov [ssh_vs_len], eax
    cmp dword [ssh_vs_buf + 4], "2.0-"
    je .ver_v2
    cmp dword [ssh_vs_buf + 4], "1.99"
    jne .fail
.ver_v2:

    ; 3. Build & send SSH_MSG_KEXINIT (I_C saved in SSH_IC_BUF)
    mov dword [ssh_err_ptr], str_ssh_err_kex
    mov edi, SSH_IC_BUF
    mov byte [edi], SSH_MSG_KEXINIT
    inc edi
    ; 16-byte cookie via tls_prng32
    push edi
    mov edi, ssh_cookie_tmp
    call tls_prng32
    pop edi
    mov esi, ssh_cookie_tmp
    mov ecx, 16
    rep movsb
    ; Name lists
    mov esi, str_ssh_kex_list
    call ssh_put_cstr
    mov esi, str_ssh_hk_list
    call ssh_put_cstr
    mov esi, str_ssh_ciph_list
    call ssh_put_cstr
    mov esi, str_ssh_ciph_list
    call ssh_put_cstr
    mov esi, str_ssh_mac_list
    call ssh_put_cstr
    mov esi, str_ssh_mac_list
    call ssh_put_cstr
    mov esi, str_ssh_comp_list
    call ssh_put_cstr
    mov esi, str_ssh_comp_list
    call ssh_put_cstr
    mov esi, str_empty
    call ssh_put_cstr
    mov esi, str_empty
    call ssh_put_cstr
    mov byte [edi], 0                   ; first_kex_packet_follows = FALSE
    inc edi
    xor eax, eax
    call ssh_put_u32                    ; reserved = 0
    mov ecx, edi
    sub ecx, SSH_IC_BUF
    mov [ssh_ic_len], ecx

    mov esi, SSH_IC_BUF
    call ssh_send_pkt

    ; 4. Receive server SSH_MSG_KEXINIT (save I_S in SSH_IS_BUF)
    mov edx, 1000
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_KEXINIT
    jne .fail
    cmp ecx, 4096
    ja .fail
    mov [ssh_is_len], ecx
    mov edi, SSH_IS_BUF
    push ecx
    rep movsb
    pop ecx

    ; Parse server name-lists starting at SSH_IS_BUF + 17
    mov esi, SSH_IS_BUF + 17
    lea ebp, [SSH_IS_BUF + ecx]

    ; kex_algorithms
    call ssh_get_u32
    mov ecx, eax
    lea edx, [esi + ecx]
    cmp edx, ebp
    ja .fail
    mov edi, str_ssh_kex_list
    call ssh_pick_algo
    jnc .fail
    add esi, ecx

    ; server_host_key_algorithms (skip check — TOFU verifies K_S)
    call ssh_get_u32
    add esi, eax
    cmp esi, ebp
    ja .fail

    ; encryption_algorithms_client_to_server
    call ssh_get_u32
    mov ecx, eax
    lea edx, [esi + ecx]
    cmp edx, ebp
    ja .fail
    mov edi, str_ssh_ciph_list
    call ssh_pick_algo
    jnc .fail
    inc edx                             ; 0->1 (GCM), 1->2 (CTR)
    mov [ssh_tx_ciph_pend], dl
    add esi, ecx

    ; encryption_algorithms_server_to_client
    call ssh_get_u32
    mov ecx, eax
    lea edx, [esi + ecx]
    cmp edx, ebp
    ja .fail
    mov edi, str_ssh_ciph_list
    call ssh_pick_algo
    jnc .fail
    inc edx
    mov [ssh_rx_ciph_pend], dl
    add esi, ecx

    ; mac_algorithms_c2s & s2c
    call ssh_get_u32
    mov ecx, eax
    add esi, ecx
    cmp esi, ebp
    ja .fail
    call ssh_get_u32
    mov ecx, eax
    add esi, ecx
    cmp esi, ebp
    ja .fail

    ; comp c2s, s2c, lang c2s, s2c, first_kex_packet_follows
    call ssh_get_u32
    add esi, eax
    call ssh_get_u32
    add esi, eax
    call ssh_get_u32
    add esi, eax
    call ssh_get_u32
    add esi, eax
    mov byte [ssh_skip_guess], 0
    cmp esi, ebp
    jae .no_fkpf
    cmp byte [esi], 0
    je .no_fkpf
    mov byte [ssh_skip_guess], 1
.no_fkpf:

    ; 5. Generate ephemeral X25519 keypair & send SSH_MSG_KEX_ECDH_INIT (30)
    mov edi, ssh_priv
    call tls_prng32
    mov esi, ssh_priv
    mov edx, x25519_base9
    mov edi, ssh_qc
    call x25519_scalarmult

    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_KEX_ECDH_INIT
    inc edi
    mov esi, ssh_qc
    mov ecx, 32
    call ssh_put_str_len
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt

    ; If server sent a wrong guessed packet, skip it once
    cmp byte [ssh_skip_guess], 1
    jne .wait_kex_rep
    mov edx, 300
    call ssh_recv_pkt_filtered

.wait_kex_rep:
    ; 6. Receive SSH_MSG_KEX_ECDH_REPLY (31)
    mov edx, 1000
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_KEX_ECDH_REPLY
    jne .fail
    add esi, 1
    lea ebp, [esi + ecx - 1]

    ; K_S
    call ssh_get_u32
    mov [ssh_ks_len], eax
    cmp eax, 4096
    ja .fail
    mov ecx, eax
    mov edi, SSH_KS_BUF
    rep movsb
    cmp esi, ebp
    ja .fail

    ; Q_S (must be 32 bytes for X25519)
    call ssh_get_u32
    cmp eax, 32
    jne .fail
    mov edi, ssh_qs
    mov ecx, 32
    rep movsb
    cmp esi, ebp
    ja .fail

    ; Shared secret = x25519(ssh_priv, ssh_qs)
    mov esi, ssh_priv
    mov edx, ssh_qs
    mov edi, ssh_raw_ss
    call x25519_scalarmult

    ; Encode mpint(K)
    mov esi, ssh_raw_ss
    mov edi, SSH_MPINT_BUF
    call ssh_encode_mpint
    jnc .fail
    mov [ssh_mpint_len], eax

    ; 7. Exchange Hash H = SHA256(str(V_C) || str(V_S) || str(I_C) || str(I_S)
    ;                             || str(K_S) || str(Q_C) || str(Q_S) || mpint(K))
    call sha256_s_init
    mov esi, str_ssh_vc
    mov ecx, str_ssh_vc_end - str_ssh_vc
    call sha256_s_update_sshstr
    mov esi, ssh_vs_buf
    mov ecx, [ssh_vs_len]
    call sha256_s_update_sshstr
    mov esi, SSH_IC_BUF
    mov ecx, [ssh_ic_len]
    call sha256_s_update_sshstr
    mov esi, SSH_IS_BUF
    mov ecx, [ssh_is_len]
    call sha256_s_update_sshstr
    mov esi, SSH_KS_BUF
    mov ecx, [ssh_ks_len]
    call sha256_s_update_sshstr
    mov esi, ssh_qc
    mov ecx, 32
    call sha256_s_update_sshstr
    mov esi, ssh_qs
    mov ecx, 32
    call sha256_s_update_sshstr
    mov esi, SSH_MPINT_BUF
    mov ecx, [ssh_mpint_len]
    call sha256_s_update
    mov edi, ssh_exch_h
    call sha256_s_final

    ; session_id = H
    mov esi, ssh_exch_h
    mov edi, ssh_sess_id
    mov ecx, 8
    rep movsd

    ; TOFU Host Key Fingerprint (SHA-256 of K_S) — abort on host-key mismatch!
    call ssh_tofu_check
    jnc .fail

    ; 8. Derive keys 'A'..'F'
    mov al, 'A'
    mov edi, ssh_tx_iv
    call ssh_derive_key
    mov al, 'B'
    mov edi, ssh_rx_iv
    call ssh_derive_key
    mov al, 'C'
    mov edi, ssh_tx_key
    call ssh_derive_key
    mov al, 'D'
    mov edi, ssh_rx_key
    call ssh_derive_key
    mov al, 'E'
    mov edi, ssh_tx_mac
    call ssh_derive_key
    mov al, 'F'
    mov edi, ssh_rx_mac
    call ssh_derive_key

    ; 9. Send & receive SSH_MSG_NEWKEYS (21)
    mov byte [ssh_ctrl_tmp], SSH_MSG_NEWKEYS
    mov esi, ssh_ctrl_tmp
    mov ecx, 1
    call ssh_send_pkt

    mov edx, 1000
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_NEWKEYS
    jne .fail

    mov al, [ssh_tx_ciph_pend]
    mov [ssh_tx_cipher], al
    mov al, [ssh_rx_ciph_pend]
    mov [ssh_rx_cipher], al
    mov byte [ssh_ctr_hdr_ready], 0

    ; 10. Request ssh-userauth service
    mov dword [ssh_err_ptr], str_ssh_err_auth
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_SERVICE_REQUEST
    inc edi
    mov esi, str_ssh_userauth
    call ssh_put_cstr
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt

    mov edx, 1000
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_SERVICE_ACCEPT
    jne .fail

    ; 11. User authentication (none if empty, password, then keyboard-interactive)
    call ssh_do_userauth
    jnc .fail

    ; 12. Open session channel 0
    mov dword [ssh_err_ptr], str_ssh_err_chan
    call ssh_open_channel
    jnc .fail

    popad
    stc
    ret

.fail:
    call ssh_disconnect
.fail_no_close:
    popad
    clc
    ret

; ssh_derive_key: AL='A'..'F', EDI=out32 -> SHA256(mpint(K) || H || AL || session_id)
ssh_derive_key:
    pushad
    mov [ssh_kdf_ch], al
    mov [ssh_kdf_out], edi
    call sha256_s_init
    mov esi, SSH_MPINT_BUF
    mov ecx, [ssh_mpint_len]
    call sha256_s_update
    mov esi, ssh_exch_h
    mov ecx, 32
    call sha256_s_update
    mov esi, ssh_kdf_ch
    mov ecx, 1
    call sha256_s_update
    mov esi, ssh_sess_id
    mov ecx, 32
    call sha256_s_update
    mov edi, [ssh_kdf_out]
    call sha256_s_final
    popad
    ret

; TOFU check against HackFS known_hosts ("<host>:<port> <64-hex>\n")
ssh_tofu_check:
    pushad
    mov esi, SSH_KS_BUF
    mov ecx, [ssh_ks_len]
    mov edi, ssh_hk_fp
    call sha256_hash

    ; Format 64-char hex fingerprint
    mov esi, ssh_hk_fp
    mov edi, ssh_hk_hex
    xor ecx, ecx
.hx:
    mov al, [esi + ecx]
    call fmt_hex8_raw
    add edi, 2
    inc ecx
    cmp ecx, 32
    jb .hx
    mov byte [edi], 0

    ; Build key "<host>:<port>"
    mov edi, ssh_kh_key
    mov esi, ssh_host_buf
    call copy_z_adv
    mov byte [edi], ':'
    inc edi
    mov esi, ssh_port_str
    call copy_z_adv
    mov byte [edi], 0

    ; Print short fingerprint prefix
    mov edi, term_tmp_line
    mov esi, str_ssh_fp_pfx
    call copy_z_adv
    mov esi, ssh_hk_hex
    mov ecx, 16
.fpp:
    lodsb
    mov [edi], al
    inc edi
    loop .fpp
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 7
    call term_print

    cmp byte [fs_mounted], 1
    jne .done

    ; Read known_hosts into SSH_XFER_BUF (max 16383)
    mov esi, str_fn_knownhosts
    mov edi, SSH_XFER_BUF
    mov ecx, 16383
    call fs_read_file
    jnc .record_new
    mov [ssh_kh_len], eax

    ; Search for "<host>:<port> " at line starts
    mov esi, SSH_XFER_BUF
    lea ebp, [SSH_XFER_BUF + eax]
.ln:
    cmp esi, ebp
    jae .record_new
    mov edi, ssh_kh_key
    push esi
.cmp_k:
    mov bl, [edi]
    test bl, bl
    jz .cmp_sp
    cmp esi, ebp
    jae .no_ln
    mov al, [esi]
    cmp al, bl
    jne .no_ln
    inc esi
    inc edi
    jmp .cmp_k
.cmp_sp:
    cmp byte [esi], ' '
    jne .no_ln
    inc esi
    ; Compare 64 hex chars
    mov edi, ssh_hk_hex
    mov ecx, 64
    repe cmpsb
    pop eax
    je .verified
    mov esi, str_ssh_hk_chg
    mov al, 4
    call term_print
    popad
    clc
    ret
.no_ln:
    pop esi
.skip_nl:
    cmp esi, ebp
    jae .record_new
    lodsb
    cmp al, 10
    jne .skip_nl
    jmp .ln

.verified:
    mov esi, str_ssh_hk_ok
    mov al, 2
    call term_print
    popad
    stc
    ret

.record_new:
    mov esi, str_ssh_hk_new
    mov al, 1
    call term_print
    ; Append "<host>:<port> <hex>\n"
    mov eax, 0
    mov esi, str_fn_knownhosts
    mov edi, SSH_XFER_BUF
    mov ecx, 16000
    call fs_read_file
    jnc .kh_fresh
    jmp .kh_app
.kh_fresh:
    xor eax, eax
.kh_app:
    lea edi, [SSH_XFER_BUF + eax]
    mov esi, ssh_kh_key
    call copy_z_adv
    mov byte [edi], ' '
    inc edi
    mov esi, ssh_hk_hex
    call copy_z_adv
    mov byte [edi], 10
    inc edi
    mov byte [edi], 0
    mov ecx, edi
    sub ecx, SSH_XFER_BUF
    mov esi, str_fn_knownhosts
    mov edx, SSH_XFER_BUF
    mov bl, 3
    call fs_write_file
.done:
    popad
    stc
    ret

; ============================================================================
; 6. Authentication & Session Channel
; ============================================================================
ssh_do_userauth:
    pushad
    mov byte [ssh_tried_ki], 0

    ; If password empty, try "none" first
    cmp byte [ssh_pass_buf], 0
    jne .try_pass
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_USERAUTH_REQUEST
    inc edi
    mov esi, ssh_user_buf
    call ssh_put_cstr
    mov esi, str_ssh_conn
    call ssh_put_cstr
    mov esi, str_ssh_none
    call ssh_put_cstr
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt
    mov edx, 1000
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_USERAUTH_SUCCESS
    je .ok

.try_pass:
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_USERAUTH_REQUEST
    inc edi
    mov esi, ssh_user_buf
    call ssh_put_cstr
    mov esi, str_ssh_conn
    call ssh_put_cstr
    mov esi, str_ssh_password
    call ssh_put_cstr
    mov byte [edi], 0                   ; FALSE (not password change)
    inc edi
    mov esi, ssh_pass_buf
    call ssh_put_cstr
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt

    mov edx, 1000
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_USERAUTH_SUCCESS
    je .ok
    cmp al, SSH_MSG_USERAUTH_FAILURE
    jne .fail

    ; Check if keyboard-interactive is offered in failure name-list
    add esi, 1
    call ssh_get_u32
    mov ecx, eax
    mov edi, str_ssh_ki
    call ssh_pick_algo
    jnc .fail

.try_ki:
    cmp byte [ssh_tried_ki], 1
    je .fail
    mov byte [ssh_tried_ki], 1

    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_USERAUTH_REQUEST
    inc edi
    mov esi, ssh_user_buf
    call ssh_put_cstr
    mov esi, str_ssh_conn
    call ssh_put_cstr
    mov esi, str_ssh_ki
    call ssh_put_cstr
    mov esi, str_empty
    call ssh_put_cstr
    mov esi, str_empty
    call ssh_put_cstr
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt

    mov dword [ssh_ki_rounds], 8
.ki_loop:
    dec dword [ssh_ki_rounds]
    js .fail
    mov edx, 1000
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_USERAUTH_SUCCESS
    je .ok
    cmp al, SSH_MSG_USERAUTH_FAILURE
    je .fail
    cmp al, SSH_MSG_USERAUTH_INFO_REQ
    jne .fail

    ; Skip name, instruction, lang_tag -> read num_prompts
    add esi, 1
    call ssh_get_u32
    add esi, eax
    call ssh_get_u32
    add esi, eax
    call ssh_get_u32
    add esi, eax
    call ssh_get_u32                    ; num_prompts
    cmp eax, 8
    ja .fail
    mov ebp, eax

    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_USERAUTH_INFO_RESP
    inc edi
    mov eax, ebp
    call ssh_put_u32
.ki_r:
    test ebp, ebp
    jz .ki_tx
    mov esi, ssh_pass_buf
    call ssh_put_cstr
    dec ebp
    jmp .ki_r
.ki_tx:
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt
    jmp .ki_loop

.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

ssh_ki_rounds: dd 0

; ssh_open_channel: opens session channel 0
ssh_open_channel:
    pushad
    mov dword [ssh_local_consumed], 0
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_CHANNEL_OPEN
    inc edi
    mov esi, str_ssh_session
    call ssh_put_cstr
    xor eax, eax                        ; sender channel = 0
    call ssh_put_u32
    mov eax, 0x00100000                 ; initial window = 1 MB
    call ssh_put_u32
    mov eax, 16384                      ; max packet = 16 KB
    call ssh_put_u32
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt

.wait_oc:
    mov edx, 1000
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_CHANNEL_OPEN_CONF
    jne .chk_fail
    add esi, 5                          ; skip msg + recipient_chan
    call ssh_get_u32
    mov [ssh_remote_chan], eax
    call ssh_get_u32
    mov [ssh_remote_win], eax
    call ssh_get_u32
    cmp eax, 16384
    jbe .mp_ok
    mov eax, 16384
.mp_ok:
    mov [ssh_remote_maxpkt], eax
    popad
    stc
    ret
.chk_fail:
    cmp al, SSH_MSG_CHANNEL_OPEN_FAIL
    je .fail
    jmp .wait_oc
.fail:
    popad
    clc
    ret

; Send CHANNEL_WINDOW_ADJUST for consumed bytes
ssh_send_win_adj:
    pushad
    mov eax, [ssh_local_consumed]
    cmp eax, 65536
    jb .d
    mov [ssh_adj_tmp], eax
    mov dword [ssh_local_consumed], 0
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_CHANNEL_WIN_ADJ
    inc edi
    mov eax, [ssh_remote_chan]
    call ssh_put_u32
    mov eax, [ssh_adj_tmp]
    call ssh_put_u32
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt
.d:
    popad
    ret

; ssh_channel_send_data: ESI=data, ECX=len (chunks to remote_maxpkt, honors window)
ssh_channel_send_data:
    pushad
    mov [ssh_cd_ptr], esi
    mov [ssh_cd_rem], ecx
.l:
    mov ecx, [ssh_cd_rem]
    test ecx, ecx
    jz .ok
    ; Limit chunk to min(rem, remote_maxpkt, 16384)
    mov eax, [ssh_remote_maxpkt]
    cmp eax, 16384
    jbe .mp1
    mov eax, 16384
.mp1:
    cmp ecx, eax
    jbe .c_ok
    mov ecx, eax
.c_ok:
    ; Wait if remote window is 0
    cmp dword [ssh_remote_win], 0
    jne .w_ok
    mov edx, 500
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_CHANNEL_WIN_ADJ
    jne .l
    add esi, 5
    call ssh_get_u32
    add [ssh_remote_win], eax
    jmp .l
.w_ok:
    cmp ecx, [ssh_remote_win]
    jbe .w_fit
    mov ecx, [ssh_remote_win]
.w_fit:
    push ecx
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_CHANNEL_DATA
    inc edi
    mov eax, [ssh_remote_chan]
    call ssh_put_u32
    mov esi, [ssh_cd_ptr]
    call ssh_put_str_len
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt
    pop ecx
    sub [ssh_remote_win], ecx
    add [ssh_cd_ptr], ecx
    sub [ssh_cd_rem], ecx
    jmp .l
.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

ssh_disconnect:
    pushad
    cmp byte [ssh_tcp_open], 1
    jne .skip_pkt
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_DISCONNECT
    inc edi
    mov eax, 11                         ; SSH_DISCONNECT_BY_APPLICATION
    call ssh_put_u32
    mov esi, str_ssh_bye
    call ssh_put_cstr
    mov esi, str_empty
    call ssh_put_cstr
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt
    call tcp_close
.skip_pkt:
    mov byte [ssh_tcp_open], 0
    mov byte [ssh_state], SSH_ST_IDLE
    mov byte [ssh_tx_cipher], SSH_CIPHER_NONE
    mov byte [ssh_rx_cipher], SSH_CIPHER_NONE
    mov byte [ssh_ctr_hdr_ready], 0
    mov dword [ssh_sftp_len], 0
    mov dword [ssh_sftp_pos], 0
    mov byte [gui_full_dirty], 1
    popad
    ret

; ============================================================================
; 7. Interactive PTY Shell & Remote Exec
; ============================================================================
ssh_start_shell:
    pushad
    ; 1. pty-req ("xterm", term_cols, term_rows, 0, 0, "\x00")
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_CHANNEL_REQUEST
    inc edi
    mov eax, [ssh_remote_chan]
    call ssh_put_u32
    mov esi, str_ssh_pty
    call ssh_put_cstr
    mov byte [edi], 1                   ; want_reply = TRUE
    inc edi
    mov esi, str_ssh_xterm
    call ssh_put_cstr
    mov eax, [term_cols]
    test eax, eax
    jnz .c_ok
    mov eax, 76
.c_ok:
    call ssh_put_u32
    mov eax, [term_rows]
    test eax, eax
    jnz .r_ok
    mov eax, 20
.r_ok:
    call ssh_put_u32
    xor eax, eax
    call ssh_put_u32                    ; pixel width
    call ssh_put_u32                    ; pixel height
    mov eax, 1
    call ssh_put_u32                    ; modes len = 1
    mov byte [edi], 0                   ; TTY_OP_END
    inc edi
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt

    mov edx, 500
    call ssh_recv_pkt_filtered
    jnc .fail

    ; 2. shell request
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_CHANNEL_REQUEST
    inc edi
    mov eax, [ssh_remote_chan]
    call ssh_put_u32
    mov esi, str_ssh_shell
    call ssh_put_cstr
    mov byte [edi], 1                   ; want_reply = TRUE
    inc edi
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt

    mov edx, 500
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_CHANNEL_SUCCESS
    jne .fail

    mov byte [ssh_state], SSH_ST_SHELL
    mov byte [ssh_tilde_armed], 1
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret
.fail:
    call ssh_disconnect
    popad
    clc
    ret

; ssh_poll: non-blocking poll called from main_loop when ssh_tcp_open == 1
ssh_poll:
    pushad
    cmp byte [ssh_tcp_open], 1
    jne .done
    cmp byte [ssh_state], SSH_ST_SHELL
    jne .just_tcp

    mov ebp, 8
.l:
    call ssh_recv_pkt_nb
    jc .got_pkt
    test eax, eax
    jnz .closed
    jmp .chk_eof

.got_pkt:
    cmp al, SSH_MSG_CHANNEL_DATA
    je .ch_data
    cmp al, SSH_MSG_CHANNEL_EXT_DATA
    je .ch_ext
    cmp al, SSH_MSG_CHANNEL_WIN_ADJ
    je .ch_win
    cmp al, SSH_MSG_GLOBAL_REQUEST
    je .g_req
    cmp al, SSH_MSG_CHANNEL_REQUEST
    je .ch_req
    cmp al, SSH_MSG_CHANNEL_EOF
    je .closed
    cmp al, SSH_MSG_CHANNEL_CLOSE
    je .closed
    cmp al, SSH_MSG_DISCONNECT
    je .closed
    jmp .next

.ch_data:
    add esi, 5
    call ssh_get_u32
    jmp .emit
.ch_ext:
    add esi, 9
    call ssh_get_u32
.emit:
    mov ecx, eax
    add [ssh_local_consumed], eax
.em_l:
    test ecx, ecx
    jz .em_d
    lodsb
    call term_put_char
    dec ecx
    jmp .em_l
.em_d:
    call ssh_send_win_adj
    mov byte [gui_full_dirty], 1
    jmp .next

.ch_win:
    add esi, 5
    call ssh_get_u32
    add [ssh_remote_win], eax
    jmp .next

.g_req:
    call ssh_handle_global_req
    jmp .next

.ch_req:
    ; Reply CHANNEL_SUCCESS if want_reply != 0
    add esi, 5
    call ssh_get_u32
    add esi, eax
    cmp byte [esi], 0
    je .next
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_CHANNEL_SUCCESS
    inc edi
    mov eax, [ssh_remote_chan]
    call ssh_put_u32
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt
.next:
    dec ebp
    jnz .l
.chk_eof:
    cmp byte [tcp_eof], 1
    jne .done
.closed:
    call ssh_disconnect
    xor al, al
    call term_set_attr
    mov esi, str_ssh_closed
    mov al, 3
    call term_print
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret
.just_tcp:
    call tcp_poll_rx
    popad
    ret

; ssh_shell_send_key: AL=key code from ps2.asm
ssh_shell_send_key:
    pushad
    cmp byte [ssh_state], SSH_ST_SHELL
    jne .done

    ; Local scrollback keys
    cmp al, 0x87                        ; Page Up
    jne .chk_pgdn
    call term_scroll_up
    jmp .done
.chk_pgdn:
    cmp al, 0x88                        ; Page Down
    jne .chk_esc_seq
    call term_scroll_dn
    jmp .done

.chk_esc_seq:
    ; Check ~. escape sequence after Enter
    cmp byte [ssh_tilde_armed], 2
    jne .chk_tilde
    mov byte [ssh_tilde_armed], 0
    cmp al, '.'
    jne .chk_normal
    call ssh_disconnect
    mov esi, str_ssh_closed
    mov al, 3
    call term_print
    jmp .done
.chk_tilde:
    cmp byte [ssh_tilde_armed], 1
    jne .chk_normal
    cmp al, '~'
    jne .not_tilde
    mov byte [ssh_tilde_armed], 2
    jmp .done
.not_tilde:
    mov byte [ssh_tilde_armed], 0

.chk_normal:
    cmp al, 10                          ; Enter -> CR + arm ~.
    jne .chk_bs
    mov byte [ssh_tilde_armed], 1
    mov byte [ssh_key_buf], 0x0D
    mov esi, ssh_key_buf
    mov ecx, 1
    call ssh_channel_send_data
    jmp .done
.chk_bs:
    cmp al, 8                           ; Backspace -> DEL (0x7F)
    jne .chk_arr
    mov byte [ssh_key_buf], 0x7F
    mov esi, ssh_key_buf
    mov ecx, 1
    call ssh_channel_send_data
    jmp .done
.chk_arr:
    cmp al, 0x81                        ; Left
    jne .c_r
    mov esi, str_esc_left
    mov ecx, 3
    call ssh_channel_send_data
    jmp .done
.c_r:
    cmp al, 0x82                        ; Right
    jne .c_u
    mov esi, str_esc_right
    mov ecx, 3
    call ssh_channel_send_data
    jmp .done
.c_u:
    cmp al, 0x83                        ; Up
    jne .c_d
    mov esi, str_esc_up
    mov ecx, 3
    call ssh_channel_send_data
    jmp .done
.c_d:
    cmp al, 0x84                        ; Down
    jne .c_h
    mov esi, str_esc_down
    mov ecx, 3
    call ssh_channel_send_data
    jmp .done
.c_h:
    cmp al, 0x89                        ; Home
    jne .c_e
    mov esi, str_esc_home
    mov ecx, 3
    call ssh_channel_send_data
    jmp .done
.c_e:
    cmp al, 0x8A                        ; End
    jne .c_del
    mov esi, str_esc_end
    mov ecx, 3
    call ssh_channel_send_data
    jmp .done
.c_del:
    cmp al, 0x86                        ; Delete
    jne .c_raw
    mov esi, str_esc_del
    mov ecx, 4
    call ssh_channel_send_data
    jmp .done
.c_raw:
    cmp al, 0x80
    jae .done
    mov [ssh_key_buf], al
    mov esi, ssh_key_buf
    mov ecx, 1
    call ssh_channel_send_data
.done:
    popad
    ret

; ssh_run_exec: ESI=remote command string (streams output to term_put_char)
ssh_run_exec:
    pushad
    mov [ssh_cmd_ptr], esi
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_CHANNEL_REQUEST
    inc edi
    mov eax, [ssh_remote_chan]
    call ssh_put_u32
    mov esi, str_ssh_exec
    call ssh_put_cstr
    mov byte [edi], 1                   ; want_reply
    inc edi
    mov esi, [ssh_cmd_ptr]
    call ssh_put_cstr
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt

    mov byte [ssh_state], SSH_ST_EXEC
    mov dword [ssh_last_flush], 0
.rx_l:
    ; Allow Ctrl+C abort
    call kbd_pop_char
    jnc .no_k
    cmp al, 0x03
    je .done_close
.no_k:
    mov edx, 400
    call ssh_recv_pkt_filtered
    jnc .done_close
    cmp al, SSH_MSG_CHANNEL_DATA
    je .cd
    cmp al, SSH_MSG_CHANNEL_EXT_DATA
    je .ce
    cmp al, SSH_MSG_CHANNEL_EOF
    je .done_close
    cmp al, SSH_MSG_CHANNEL_CLOSE
    je .done_close
    cmp al, SSH_MSG_DISCONNECT
    je .done_close
    jmp .rx_l
.cd:
    add esi, 5
    call ssh_get_u32
    jmp .em
.ce:
    add esi, 9
    call ssh_get_u32
.em:
    mov ecx, eax
    add [ssh_local_consumed], eax
.eml:
    test ecx, ecx
    jz .emd
    lodsb
    call term_put_char
    dec ecx
    jmp .eml
.emd:
    call ssh_send_win_adj
    mov eax, [pit_ticks]
    sub eax, [ssh_last_flush]
    cmp eax, 8
    jb .rx_l
    mov eax, [pit_ticks]
    mov [ssh_last_flush], eax
    call term_live_flush
    jmp .rx_l

.done_close:
    call term_flush_cur
    xor al, al
    call term_set_attr
    call ssh_disconnect
    popad
    stc
    ret

; ============================================================================
; 8. SFTP v3 Subsystem & Legacy SCP Fallback
; ============================================================================
; Helper: read ECX bytes from SFTP stream buffer (refilling via CHANNEL_DATA)
sftp_stream_read:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    mov [sf_rd_dst], edi
    mov [sf_rd_rem], ecx
.l:
    mov ecx, [sf_rd_rem]
    test ecx, ecx
    jz .ok
    mov eax, [ssh_sftp_len]
    sub eax, [ssh_sftp_pos]
    test eax, eax
    jz .refill
    cmp eax, ecx
    jbe .take
    mov eax, ecx
.take:
    push eax
    mov esi, SSH_SFTP_BUF
    add esi, [ssh_sftp_pos]
    mov edi, [sf_rd_dst]
    mov ecx, eax
    rep movsb
    pop eax
    add [ssh_sftp_pos], eax
    add [sf_rd_dst], eax
    sub [sf_rd_rem], eax
    mov eax, [ssh_sftp_pos]
    cmp eax, [ssh_sftp_len]
    jne .l
    mov dword [ssh_sftp_pos], 0
    mov dword [ssh_sftp_len], 0
    jmp .l
.refill:
    mov edx, 1000
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_CHANNEL_DATA
    je .got_cd
    cmp al, SSH_MSG_CHANNEL_WIN_ADJ
    je .got_wa
    cmp al, SSH_MSG_CHANNEL_REQUEST
    je .refill
    cmp al, SSH_MSG_CHANNEL_EOF
    je .fail
    cmp al, SSH_MSG_CHANNEL_CLOSE
    je .fail
    jmp .refill
.got_wa:
    add esi, 5
    call ssh_get_u32
    add [ssh_remote_win], eax
    jmp .refill
.got_cd:
    add esi, 5
    call ssh_get_u32
    mov ecx, eax
    add [ssh_local_consumed], eax
    cmp ecx, SSH_SFTP_BUF_CAP
    jbe .cp_sf
    mov ecx, SSH_SFTP_BUF_CAP
.cp_sf:
    mov edi, SSH_SFTP_BUF
    mov [ssh_sftp_len], ecx
    mov dword [ssh_sftp_pos], 0
    rep movsb
    call ssh_send_win_adj
    jmp .l
.ok:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.fail:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; Send SFTP packet: ESI=body (starts with FXP type), ECX=body_len
sftp_send_pkt:
    pushad
    mov eax, ecx
    bswap eax
    mov [sf_len_be], eax
    push esi
    push ecx
    mov esi, sf_len_be
    mov ecx, 4
    call ssh_channel_send_data
    pop ecx
    pop esi
    jnc .fail
    call ssh_channel_send_data
    jnc .fail
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; Recv SFTP packet into SSH_TX_BUF (wait — use SSH_KEX_BUF + 12352? Use separate 12KB or SSH_TX_BUF carefully!)
; NOTE: ssh_send_pkt uses SSH_TX_BUF, so sftp_recv_pkt writes into SSH_RX_BUF+36000 (safe! upper 28KB of 64KB SSH_RX_BUF)
SSH_SFTP_PKT_BUF equ (SSH_RX_BUF + 36864)
sftp_recv_pkt:
    push ebx
    push edx
    push edi
    mov edi, sf_len_be
    mov ecx, 4
    call sftp_stream_read
    jnc .fail
    mov ecx, [sf_len_be]
    bswap ecx
    cmp ecx, 1
    jb .fail
    cmp ecx, 24000
    ja .fail
    push ecx
    mov edi, SSH_SFTP_PKT_BUF
    call sftp_stream_read
    pop ecx
    jnc .fail
    mov esi, SSH_SFTP_PKT_BUF
    mov al, [esi]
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

; sftp_open: starts SFTP v3 subsystem on current open channel -> CF=1 on ok
sftp_open:
    pushad
    mov dword [ssh_sftp_len], 0
    mov dword [ssh_sftp_pos], 0
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_CHANNEL_REQUEST
    inc edi
    mov eax, [ssh_remote_chan]
    call ssh_put_u32
    mov esi, str_ssh_subsys
    call ssh_put_cstr
    mov byte [edi], 1
    inc edi
    mov esi, str_ssh_sftp
    call ssh_put_cstr
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt

.wait_sub:
    mov edx, 600
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_CHANNEL_SUCCESS
    je .send_init
    cmp al, SSH_MSG_CHANNEL_FAILURE
    je .fail
    jmp .wait_sub

.send_init:
    mov byte [SSH_SFTP_TX_BUF + 0], SSH_FXP_INIT
    mov dword [SSH_SFTP_TX_BUF + 1], 0x03000000 ; version 3 BE
    mov esi, SSH_SFTP_TX_BUF
    mov ecx, 5
    call sftp_send_pkt
    jnc .fail

    call sftp_recv_pkt
    jnc .fail
    cmp al, SSH_FXP_VERSION
    jne .fail
    mov dword [sf_req_id], 1
    mov byte [ssh_state], SSH_ST_SFTP
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; Helper: read FXP_STATUS code -> EAX (CF=1 if status == 0 OK)
sftp_expect_ok:
    call sftp_recv_pkt
    jnc .fail
    cmp al, SSH_FXP_STATUS
    jne .fail
    add esi, 5                          ; skip type + id
    call ssh_get_u32
    test eax, eax
    jnz .fail
    stc
    ret
.fail:
    clc
    ret

; sftp_close_handle: uses sf_handle / sf_handle_len
sftp_close_handle:
    pushad
    mov edi, SSH_SFTP_TX_BUF
    mov byte [edi], SSH_FXP_CLOSE
    inc edi
    mov eax, [sf_req_id]
    inc dword [sf_req_id]
    call ssh_put_u32
    mov esi, sf_handle
    mov ecx, [sf_handle_len]
    call ssh_put_str_len
    mov esi, SSH_SFTP_TX_BUF
    mov ecx, edi
    sub ecx, SSH_SFTP_TX_BUF
    call sftp_send_pkt
    call sftp_expect_ok
    popad
    ret

; Print "  <N>B sha256:<16 hex>" summary line
ssh_print_xfer_sum:
    pushad
    mov [sf_sum_sz], ecx
    mov esi, SSH_XFER_BUF
    mov edi, ssh_hk_fp
    call sha256_hash

    mov edi, term_tmp_line
    mov byte [edi], ' '
    mov byte [edi + 1], ' '
    add edi, 2
    mov eax, [sf_sum_sz]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov esi, str_ssh_sum_mid
    call copy_z_adv
    mov esi, ssh_hk_fp
    xor ecx, ecx
.hx:
    mov al, [esi + ecx]
    call fmt_hex8_raw
    add edi, 2
    inc ecx
    cmp ecx, 8
    jb .hx
    mov byte [edi], 0
    mov esi, term_tmp_line
    mov al, 2
    call term_print
    popad
    ret

; sftp_put: ESI=local_hackfs_file, EDX=remote_path -> CF=1 on success
sftp_put:
    pushad
    mov [sf_rem_path], edx
    ; Read local file into SSH_XFER_BUF
    mov edi, SSH_XFER_BUF
    mov ecx, FS_MAX_SIZE
    call fs_read_file
    jnc .err_local
    mov [sf_xfer_len], eax

    ; FXP_OPEN(remote_path, WRITE|CREAT|TRUNC, attrs=0)
    mov edi, SSH_SFTP_TX_BUF
    mov byte [edi], SSH_FXP_OPEN
    inc edi
    mov eax, [sf_req_id]
    inc dword [sf_req_id]
    call ssh_put_u32
    mov esi, [sf_rem_path]
    call ssh_put_cstr
    mov eax, SSH_FXF_WRITE | SSH_FXF_CREAT | SSH_FXF_TRUNC
    call ssh_put_u32
    xor eax, eax                        ; attrs flags = 0
    call ssh_put_u32
    mov esi, SSH_SFTP_TX_BUF
    mov ecx, edi
    sub ecx, SSH_SFTP_TX_BUF
    call sftp_send_pkt
    jnc .fail

    call sftp_recv_pkt
    jnc .fail
    cmp al, SSH_FXP_HANDLE
    jne .fail
    add esi, 5
    call ssh_get_u32
    cmp eax, 64
    ja .fail
    mov [sf_handle_len], eax
    mov ecx, eax
    mov edi, sf_handle
    rep movsb

    ; Write in 8192-byte chunks
    mov dword [sf_off], 0
.wl:
    mov eax, [sf_xfer_len]
    sub eax, [sf_off]
    test eax, eax
    jz .wdone
    cmp eax, 8192
    jbe .wch
    mov eax, 8192
.wch:
    push eax
    mov edi, SSH_SFTP_TX_BUF
    mov byte [edi], SSH_FXP_WRITE
    inc edi
    mov eax, [sf_req_id]
    inc dword [sf_req_id]
    call ssh_put_u32
    mov esi, sf_handle
    mov ecx, [sf_handle_len]
    call ssh_put_str_len
    xor eax, eax                        ; offset high
    call ssh_put_u32
    mov eax, [sf_off]                   ; offset low
    call ssh_put_u32
    pop ecx
    push ecx
    mov esi, SSH_XFER_BUF
    add esi, [sf_off]
    call ssh_put_str_len
    mov esi, SSH_SFTP_TX_BUF
    mov ecx, edi
    sub ecx, SSH_SFTP_TX_BUF
    call sftp_send_pkt
    pop eax
    jnc .fail_close
    push eax
    call sftp_expect_ok
    pop eax
    jnc .fail_close
    add [sf_off], eax
    jmp .wl

.wdone:
    call sftp_close_handle
    mov esi, str_ssh_up_ok
    mov al, 2
    call term_print
    mov ecx, [sf_xfer_len]
    call ssh_print_xfer_sum
    popad
    stc
    ret
.fail_close:
    call sftp_close_handle
.fail:
    mov esi, str_ssh_xfer_err
    mov al, 4
    call term_print
    popad
    clc
    ret
.err_local:
    mov esi, str_cat_nf
    mov al, 4
    call term_print
    popad
    clc
    ret

; sftp_get: ESI=remote_path, EDX=local_hackfs_file -> CF=1 on success
sftp_get:
    pushad
    mov [sf_rem_path], esi
    mov [sf_loc_file], edx

    ; FXP_OPEN(remote_path, READ, attrs=0)
    mov edi, SSH_SFTP_TX_BUF
    mov byte [edi], SSH_FXP_OPEN
    inc edi
    mov eax, [sf_req_id]
    inc dword [sf_req_id]
    call ssh_put_u32
    mov esi, [sf_rem_path]
    call ssh_put_cstr
    mov eax, SSH_FXF_READ
    call ssh_put_u32
    xor eax, eax
    call ssh_put_u32
    mov esi, SSH_SFTP_TX_BUF
    mov ecx, edi
    sub ecx, SSH_SFTP_TX_BUF
    call sftp_send_pkt
    jnc .fail

    call sftp_recv_pkt
    jnc .fail
    cmp al, SSH_FXP_HANDLE
    jne .fail
    add esi, 5
    call ssh_get_u32
    cmp eax, 64
    ja .fail
    mov [sf_handle_len], eax
    mov ecx, eax
    mov edi, sf_handle
    rep movsb

    mov dword [sf_off], 0
.rl:
    mov eax, FS_MAX_SIZE
    sub eax, [sf_off]
    test eax, eax
    jz .rtrunc
    cmp eax, 8192
    jbe .rch
    mov eax, 8192
.rch:
    push eax
    mov edi, SSH_SFTP_TX_BUF
    mov byte [edi], SSH_FXP_READ
    inc edi
    mov eax, [sf_req_id]
    inc dword [sf_req_id]
    call ssh_put_u32
    mov esi, sf_handle
    mov ecx, [sf_handle_len]
    call ssh_put_str_len
    xor eax, eax                        ; offset hi
    call ssh_put_u32
    mov eax, [sf_off]                   ; offset lo
    call ssh_put_u32
    pop eax
    call ssh_put_u32                    ; read len
    mov esi, SSH_SFTP_TX_BUF
    mov ecx, edi
    sub ecx, SSH_SFTP_TX_BUF
    call sftp_send_pkt
    jnc .fail_close

    call sftp_recv_pkt
    jnc .fail_close
    cmp al, SSH_FXP_STATUS
    je .r_status
    cmp al, SSH_FXP_DATA
    jne .fail_close
    add esi, 5
    call ssh_get_u32
    test eax, eax
    jz .rdone
    cmp eax, 16384
    ja .fail_close
    mov ecx, FS_MAX_SIZE
    sub ecx, [sf_off]
    jbe .rtrunc
    cmp eax, ecx
    jbe .sf_fit
    mov edi, SSH_XFER_BUF
    add edi, [sf_off]
    add [sf_off], ecx
    rep movsb
    jmp .rtrunc
.sf_fit:
    mov ecx, eax
    mov edi, SSH_XFER_BUF
    add edi, [sf_off]
    add [sf_off], eax
    rep movsb
    jmp .rl

.r_status:
    add esi, 5
    call ssh_get_u32
    cmp eax, 1                          ; SSH_FX_EOF
    jne .fail_close
    jmp .rdone
.rtrunc:
    mov esi, str_ssh_trunc
    mov al, 3
    call term_print
.rdone:
    call sftp_close_handle
    ; Save to HackFS
    mov esi, [sf_loc_file]
    mov edx, SSH_XFER_BUF
    mov ecx, [sf_off]
    mov bl, 1
    call fs_write_file
    jnc .fail
    mov esi, str_ssh_dn_ok
    mov al, 2
    call term_print
    mov ecx, [sf_off]
    call ssh_print_xfer_sum
    popad
    stc
    ret
.fail_close:
    call sftp_close_handle
.fail:
    mov esi, str_ssh_xfer_err
    mov al, 4
    call term_print
    popad
    clc
    ret

; sftp_ls: ESI=remote_dir -> CF=1 on success
sftp_ls:
    pushad
    mov [sf_rem_path], esi
    mov edi, SSH_SFTP_TX_BUF
    mov byte [edi], SSH_FXP_OPENDIR
    inc edi
    mov eax, [sf_req_id]
    inc dword [sf_req_id]
    call ssh_put_u32
    mov esi, [sf_rem_path]
    call ssh_put_cstr
    mov esi, SSH_SFTP_TX_BUF
    mov ecx, edi
    sub ecx, SSH_SFTP_TX_BUF
    call sftp_send_pkt
    jnc .fail

    call sftp_recv_pkt
    jnc .fail
    cmp al, SSH_FXP_HANDLE
    jne .fail
    add esi, 5
    call ssh_get_u32
    cmp eax, 64
    ja .fail
    mov [sf_handle_len], eax
    mov ecx, eax
    mov edi, sf_handle
    rep movsb

.rd_l:
    mov edi, SSH_SFTP_TX_BUF
    mov byte [edi], SSH_FXP_READDIR
    inc edi
    mov eax, [sf_req_id]
    inc dword [sf_req_id]
    call ssh_put_u32
    mov esi, sf_handle
    mov ecx, [sf_handle_len]
    call ssh_put_str_len
    mov esi, SSH_SFTP_TX_BUF
    mov ecx, edi
    sub ecx, SSH_SFTP_TX_BUF
    call sftp_send_pkt
    jnc .done_close

    call sftp_recv_pkt
    jnc .done_close
    cmp al, SSH_FXP_STATUS
    je .done_close
    cmp al, SSH_FXP_NAME
    jne .done_close

    add esi, 5
    call ssh_get_u32                    ; count
    mov ebp, eax
.nl:
    test ebp, ebp
    jz .rd_l
    ; filename (skip, print longname)
    call ssh_get_u32
    add esi, eax
    ; longname
    call ssh_get_u32
    mov ecx, eax
    mov edi, term_tmp_line
    cmp ecx, 90
    jbe .lc
    mov ecx, 90
.lc:
    push eax
    push ecx
    rep movsb
    pop ecx
    pop eax
    sub eax, ecx
    add esi, eax
    mov byte [edi], 0
    push esi
    push ebp
    mov esi, term_tmp_line
    mov al, 0
    call term_print
    pop ebp
    pop esi
    ; skip attrs (flags + conditional fields)
    call ssh_get_u32
    mov edx, eax
    test edx, 1                         ; SIZE (u64)
    jz .a2
    add esi, 8
.a2:
    test edx, 2                         ; UIDGID
    jz .a3
    add esi, 8
.a3:
    test edx, 4                         ; PERMS
    jz .a4
    add esi, 4
.a4:
    test edx, 8                         ; ACMODTIME
    jz .a5
    add esi, 8
.a5:
    test edx, 0x80000000                ; EXTENDED
    jz .an
    call ssh_get_u32
.exl:
    test eax, eax
    jz .an
    push eax
    call ssh_get_u32
    add esi, eax
    call ssh_get_u32
    add esi, eax
    pop eax
    dec eax
    jmp .exl
.an:
    dec ebp
    jmp .nl

.done_close:
    call sftp_close_handle
    popad
    stc
    ret
.fail:
    mov esi, str_ssh_xfer_err
    mov al, 4
    call term_print
    popad
    clc
    ret

; sftp_rm: ESI=remote_path -> CF=1 on success
sftp_rm:
    pushad
    mov edi, SSH_SFTP_TX_BUF
    mov byte [edi], SSH_FXP_REMOVE
    inc edi
    mov eax, [sf_req_id]
    inc dword [sf_req_id]
    call ssh_put_u32
    call ssh_put_cstr
    mov esi, SSH_SFTP_TX_BUF
    mov ecx, edi
    sub ecx, SSH_SFTP_TX_BUF
    call sftp_send_pkt
    jnc .fail
    call sftp_expect_ok
    jnc .fail
    mov esi, str_rm_ok
    mov al, 2
    call term_print
    popad
    stc
    ret
.fail:
    mov esi, str_ssh_xfer_err
    mov al, 4
    call term_print
    popad
    clc
    ret

; Legacy SCP helpers (used when server rejects subsystem "sftp")
; Read 1 byte from channel data stream
scp_read_byte:
    push edi
    push ecx
    mov edi, scp_ch_tmp
    mov ecx, 1
    call sftp_stream_read
    pop ecx
    pop edi
    jnc .fail
    mov al, [scp_ch_tmp]
    stc
    ret
.fail:
    clc
    ret

scp_send_zero:
    pushad
    mov byte [scp_ch_tmp], 0
    mov esi, scp_ch_tmp
    mov ecx, 1
    call ssh_channel_send_data
    popad
    ret

; scp_put_legacy: ESI=local_file, EDX=remote_path (on freshly opened channel)
scp_put_legacy:
    pushad
    mov [sf_loc_file], esi
    mov [sf_rem_path], edx
    mov dword [ssh_sftp_len], 0
    mov dword [ssh_sftp_pos], 0

    mov edi, SSH_XFER_BUF
    mov ecx, FS_MAX_SIZE
    call fs_read_file
    jnc .fail
    mov [sf_xfer_len], eax

    ; Build "scp -t <remote_path>"
    mov edi, scp_cmd_buf
    mov esi, str_scp_t
    call copy_z_adv
    mov esi, [sf_rem_path]
    call copy_z_adv
    mov byte [edi], 0

    ; Send exec request
    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_CHANNEL_REQUEST
    inc edi
    mov eax, [ssh_remote_chan]
    call ssh_put_u32
    mov esi, str_ssh_exec
    call ssh_put_cstr
    mov byte [edi], 1
    inc edi
    mov esi, scp_cmd_buf
    call ssh_put_cstr
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt
    mov edx, 600
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_CHANNEL_SUCCESS
    jne .fail

    call scp_read_byte
    jnc .fail
    test al, al
    jnz .fail

    ; Send "C0644 <size> <basename>\n"
    mov edi, scp_cmd_buf
    mov esi, str_scp_c0644
    call copy_z_adv
    mov eax, [sf_xfer_len]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov byte [edi], ' '
    inc edi
    mov esi, [sf_loc_file]
    call copy_z_adv
    mov byte [edi], 10
    inc edi
    mov byte [edi], 0
    mov ecx, edi
    sub ecx, scp_cmd_buf
    mov esi, scp_cmd_buf
    call ssh_channel_send_data

    call scp_read_byte
    jnc .fail
    test al, al
    jnz .fail

    ; Send file bytes + trailing 0x00
    mov esi, SSH_XFER_BUF
    mov ecx, [sf_xfer_len]
    test ecx, ecx
    jz .tx0
    call ssh_channel_send_data
.tx0:
    call scp_send_zero
    call scp_read_byte
    jnc .fail
    test al, al
    jnz .fail

    mov esi, str_ssh_up_ok
    mov al, 2
    call term_print
    mov ecx, [sf_xfer_len]
    call ssh_print_xfer_sum
    popad
    stc
    ret
.fail:
    mov esi, str_ssh_xfer_err
    mov al, 4
    call term_print
    popad
    clc
    ret

; scp_get_legacy: ESI=remote_path, EDX=local_file (on freshly opened channel)
scp_get_legacy:
    pushad
    mov [sf_rem_path], esi
    mov [sf_loc_file], edx
    mov dword [ssh_sftp_len], 0
    mov dword [ssh_sftp_pos], 0

    mov edi, scp_cmd_buf
    mov esi, str_scp_f
    call copy_z_adv
    mov esi, [sf_rem_path]
    call copy_z_adv
    mov byte [edi], 0

    mov edi, SSH_MSG_STAGE
    mov byte [edi], SSH_MSG_CHANNEL_REQUEST
    inc edi
    mov eax, [ssh_remote_chan]
    call ssh_put_u32
    mov esi, str_ssh_exec
    call ssh_put_cstr
    mov byte [edi], 1
    inc edi
    mov esi, scp_cmd_buf
    call ssh_put_cstr
    mov esi, SSH_MSG_STAGE
    mov ecx, edi
    sub ecx, SSH_MSG_STAGE
    call ssh_send_pkt
    mov edx, 600
    call ssh_recv_pkt_filtered
    jnc .fail
    cmp al, SSH_MSG_CHANNEL_SUCCESS
    jne .fail

    call scp_send_zero

    ; Read header "C<mode> <size> <name>\n"
    mov edi, scp_cmd_buf
    mov ecx, 120
.hl:
    call scp_read_byte
    jnc .fail
    cmp al, 10
    je .hd
    mov [edi], al
    inc edi
    dec ecx
    jnz .hl
.hd:
    mov byte [edi], 0
    cmp byte [scp_cmd_buf], 'C'
    jne .fail
    ; Skip mode to first space
    mov esi, scp_cmd_buf + 1
.skm:
    lodsb
    test al, al
    jz .fail
    cmp al, ' '
    jne .skm
    ; Parse decimal file size
    xor eax, eax
.psz:
    mov bl, [esi]
    cmp bl, '0'
    jb .pzd
    cmp bl, '9'
    ja .pzd
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    jmp .psz
.pzd:
    cmp eax, FS_MAX_SIZE
    ja .fail
    mov [sf_xfer_len], eax
    call scp_send_zero

    ; Read exact file bytes
    mov edi, SSH_XFER_BUF
    mov ecx, [sf_xfer_len]
    test ecx, ecx
    jz .rx0
    call sftp_stream_read
    jnc .fail
.rx0:
    call scp_read_byte
    jnc .fail
    call scp_send_zero

    mov esi, [sf_loc_file]
    mov edx, SSH_XFER_BUF
    mov ecx, [sf_xfer_len]
    mov bl, 1
    call fs_write_file
    jnc .fail

    mov esi, str_ssh_dn_ok
    mov al, 2
    call term_print
    mov ecx, [sf_xfer_len]
    call ssh_print_xfer_sum
    popad
    stc
    ret
.fail:
    mov esi, str_ssh_xfer_err
    mov al, 4
    call term_print
    popad
    clc
    ret

; ============================================================================
; 9. Persistent Host Bookmarks ("ssh_hosts.cfg" in HackFS)
; ============================================================================
ssh_load_hosts:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov esi, str_fn_sshhosts
    mov edi, SSH_XFER_BUF
    mov ecx, 2048
    call fs_read_file
    jnc .done
    mov esi, SSH_XFER_BUF
    lea ebp, [SSH_XFER_BUF + eax]
.ln:
    cmp esi, ebp
    jae .done
    cmp byte [esi], 10
    je .sk1
    cmp byte [esi], 13
    je .sk1
    ; Parse "<alias> <target>"
    mov edi, ssh_hb_alias
    mov ecx, 22
.pa:
    cmp esi, ebp
    jae .done
    lodsb
    cmp al, ' '
    je .pad
    cmp al, 10
    je .ln
    test ecx, ecx
    jz .pa
    mov [edi], al
    inc edi
    dec ecx
    jmp .pa
.pad:
    mov byte [edi], 0
    mov edi, ssh_hb_target
    mov ecx, 70
.pt:
    cmp esi, ebp
    jae .ptd
    lodsb
    cmp al, 10
    je .ptd
    cmp al, 13
    je .pt
    test ecx, ecx
    jz .pt
    mov [edi], al
    inc edi
    dec ecx
    jmp .pt
.ptd:
    mov byte [edi], 0
    cmp byte [ssh_hb_alias], 0
    je .ln
    cmp byte [ssh_hb_target], 0
    je .ln
    push esi
    push ebp
    mov esi, ssh_hb_alias
    mov edx, ssh_hb_target
    call ssh_add_host_mem
    pop ebp
    pop esi
    jmp .ln
.sk1:
    inc esi
    jmp .ln
.done:
    popad
    ret

ssh_save_hosts:
    pushad
    cmp byte [fs_mounted], 1
    jne .done
    mov edi, SSH_XFER_BUF
    xor ecx, ecx
.l:
    cmp ecx, SSH_MAX_HOSTS
    jae .wr
    imul ebx, ecx, SSH_HOST_ENTRY_SZ
    add ebx, SSH_HOSTS_BUF
    cmp byte [ebx], 1
    jne .nx
    lea esi, [ebx + 1]
    call copy_z_adv
    mov byte [edi], ' '
    inc edi
    lea esi, [ebx + 24]
    call copy_z_adv
    mov byte [edi], 10
    inc edi
.nx:
    inc ecx
    jmp .l
.wr:
    mov byte [edi], 0
    mov ecx, edi
    sub ecx, SSH_XFER_BUF
    mov esi, str_fn_sshhosts
    mov edx, SSH_XFER_BUF
    mov bl, 3
    call fs_write_file
.done:
    popad
    ret

ssh_add_host_mem:
    pushad
    ; Update existing if alias matches
    xor ecx, ecx
.f:
    cmp ecx, SSH_MAX_HOSTS
    jae .new
    imul ebx, ecx, SSH_HOST_ENTRY_SZ
    add ebx, SSH_HOSTS_BUF
    cmp byte [ebx], 1
    jne .fnx
    push esi
    lea edi, [ebx + 1]
    call str_icmp_exact
    pop esi
    jc .put
.fnx:
    inc ecx
    jmp .f
.new:
    xor ecx, ecx
.fs:
    cmp ecx, SSH_MAX_HOSTS
    jae .done
    imul ebx, ecx, SSH_HOST_ENTRY_SZ
    add ebx, SSH_HOSTS_BUF
    cmp byte [ebx], 0
    je .put
    inc ecx
    jmp .fs
.put:
    mov byte [ebx], 1
    lea edi, [ebx + 1]
    push esi
    push edx
    mov ecx, 22
.cp1:
    lodsb
    test al, al
    jz .c1d
    mov [edi], al
    inc edi
    dec ecx
    jnz .cp1
.c1d:
    mov byte [edi], 0
    pop edx
    pop esi
    mov esi, edx
    lea edi, [ebx + 24]
    mov ecx, 70
.cp2:
    lodsb
    test al, al
    jz .c2d
    mov [edi], al
    inc edi
    dec ecx
    jnz .cp2
.c2d:
    mov byte [edi], 0
.done:
    popad
    ret

; ssh_lookup_host: ESI=alias -> EDI=target_ptr (CF=1 if found)
ssh_lookup_host:
    push ebx
    push ecx
    xor ecx, ecx
.l:
    cmp ecx, SSH_MAX_HOSTS
    jae .miss
    imul ebx, ecx, SSH_HOST_ENTRY_SZ
    add ebx, SSH_HOSTS_BUF
    cmp byte [ebx], 1
    jne .nx
    lea edi, [ebx + 1]
    call str_icmp_exact
    jnc .nx
    lea edi, [ebx + 24]
    pop ecx
    pop ebx
    stc
    ret
.nx:
    inc ecx
    jmp .l
.miss:
    pop ecx
    pop ebx
    clc
    ret

ssh_rm_host:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, SSH_MAX_HOSTS
    jae .done
    imul ebx, ecx, SSH_HOST_ENTRY_SZ
    add ebx, SSH_HOSTS_BUF
    cmp byte [ebx], 1
    jne .nx
    lea edi, [ebx + 1]
    call str_icmp_exact
    jnc .nx
    mov byte [ebx], 0
    call ssh_save_hosts
    popad
    stc
    ret
.nx:
    inc ecx
    jmp .l
.done:
    popad
    clc
    ret

; String copy helpers with length cap
copy_z_lim32:
    push eax
    push ecx
    mov ecx, 31
.l:
    lodsb
    test al, al
    jz .d
    mov [edi], al
    inc edi
    dec ecx
    jnz .l
.d:
    mov byte [edi], 0
    pop ecx
    pop eax
    ret

copy_z_lim64:
    push eax
    push ecx
    mov ecx, 63
.l:
    lodsb
    test al, al
    jz .d
    mov [edi], al
    inc edi
    dec ecx
    jnz .l
.d:
    mov byte [edi], 0
    pop ecx
    pop eax
    ret

; ============================================================================
; SSH-2 Constants, Self-Test Vectors & State
; ============================================================================
str_ssh_vc:         db "SSH-2.0-HackOS_0.11"
str_ssh_vc_end:
str_ssh_vc_crlf:    db "SSH-2.0-HackOS_0.11", 13, 10
str_ssh_vc_crlf_end:

str_ssh_kex_list:   db "curve25519-sha256,curve25519-sha256@libssh.org", 0
str_ssh_hk_list:    db "ssh-ed25519,ecdsa-sha2-nistp256,rsa-sha2-256,rsa-sha2-512,ssh-rsa", 0
str_ssh_ciph_list:  db "aes128-gcm@openssh.com,aes128-ctr", 0
str_ssh_mac_list:   db "hmac-sha2-256", 0
str_ssh_comp_list:  db "none", 0

str_ssh_userauth:   db "ssh-userauth", 0
str_ssh_conn:       db "ssh-connection", 0
str_ssh_none:       db "none", 0
str_ssh_password:   db "password", 0
str_ssh_ki:         db "keyboard-interactive", 0
str_ssh_session:    db "session", 0
str_ssh_pty:        db "pty-req", 0
str_ssh_xterm:      db "xterm", 0
str_ssh_shell:      db "shell", 0
str_ssh_exec:       db "exec", 0
str_ssh_subsys:     db "subsystem", 0
str_ssh_sftp:       db "sftp", 0
str_ssh_bye:        db "bye", 0

str_scp_t:          db "scp -t ", 0
str_scp_f:          db "scp -f ", 0
str_scp_c0644:      db "C0644 ", 0

str_esc_left:       db 27, "[D"
str_esc_right:      db 27, "[C"
str_esc_up:         db 27, "[A"
str_esc_down:       db 27, "[B"
str_esc_home:       db 27, "[H"
str_esc_end:        db 27, "[F"
str_esc_del:        db 27, "[3~"

str_fn_knownhosts:  db "/known_hosts", 0
str_fn_sshhosts:    db "/ssh_hosts.cfg", 0

str_ssh_err_tcp:    db "SSH: TCP connect failed", 0
str_ssh_err_ver:    db "SSH: Version exchange failed", 0
str_ssh_err_kex:    db "SSH: Key exchange failed", 0
str_ssh_err_auth:   db "SSH: Authentication failed", 0
str_ssh_err_chan:   db "SSH: Channel open failed", 0
str_ssh_closed:     db "SSH session closed.", 0
str_ssh_fp_pfx:     db "Host SHA256:", 0
str_ssh_hk_ok:      db "Host key verified (known_hosts).", 0
str_ssh_hk_new:     db "New host key recorded (TOFU).", 0
str_ssh_hk_chg:     db "WARNING: HOST KEY CHANGED!", 0
str_ssh_up_ok:      db "Upload complete!", 0
str_ssh_dn_ok:      db "Download complete!", 0
str_ssh_xfer_err:   db "Transfer failed.", 0
str_ssh_trunc:      db "Warning: file truncated at 64KB.", 0
str_ssh_sum_mid:    db " B  sha256:", 0

; Boot self-test vectors
ssh_st_ctr_key: db 0x2B,0x7E,0x15,0x16,0x28,0xAE,0xD2,0xA6,0xAB,0xF7,0x15,0x88,0x09,0xCF,0x4F,0x3C
ssh_st_ctr_iv:  db 0xF0,0xF1,0xF2,0xF3,0xF4,0xF5,0xF6,0xF7,0xF8,0xF9,0xFA,0xFB,0xFC,0xFD,0xFE,0xFF
ssh_st_ctr_pt:
    db 0x6B,0xC1,0xBE,0xE2,0x2E,0x40,0x9F,0x96,0xE9,0x3D,0x7E,0x11,0x73,0x93,0x17,0x2A
    db 0xAE,0x2D,0x8A,0x57,0x1E,0x03,0xAC,0x9C,0x9E,0xB7,0x6F,0xAC,0x45,0xAF,0x8E,0x51
    db 0x30,0xC8,0x1C,0x46,0xA3,0x5C,0xE4,0x11,0xE5,0xFB,0xC1,0x19,0x1A,0x0A,0x52,0xEF
    db 0xF6,0x9F,0x24,0x45,0xDF,0x4F,0x9B,0x17,0xAD,0x2B,0x41,0x7B,0xE6,0x6C,0x37,0x10
ssh_st_ctr_exp:
    db 0x87,0x4D,0x61,0x91,0xB6,0x20,0xE3,0x26,0x1B,0xEF,0x68,0x64,0x99,0x0D,0xB6,0xCE
    db 0x98,0x06,0xF6,0x6B,0x79,0x70,0xFD,0xFF,0x86,0x17,0x18,0x7B,0xB9,0xFF,0xFD,0xFF
    db 0x5A,0xE4,0xDF,0x3E,0xDB,0xD5,0xD3,0x5E,0x5B,0x4F,0x09,0x02,0x0D,0xB0,0x3E,0xAB
    db 0x1E,0x03,0x1D,0xDA,0x2F,0xBE,0x03,0xD1,0x79,0x21,0x70,0xA0,0xF3,0x00,0x9C,0xEE
ssh_st_hm_key:  db "HackOS-SSH2-HMAC"
ssh_st_hm_exp:
    db 0x93,0xC8,0xC7,0x11,0x8C,0x0A,0xFE,0xEA,0xD1,0xED,0x0E,0xA1,0xFF,0xD7,0x63,0x92
    db 0xD0,0x2C,0x48,0x35,0x5B,0x0F,0x95,0x09,0x71,0x57,0xAE,0x03,0x3E,0x0B,0xA5,0xCA

; Runtime state
ssh_selftest_ok:    db 0
ssh_st_step:        db 0
ssh_tcp_open:       db 0
ssh_state:          db 0
ssh_tx_cipher:      db 0
ssh_rx_cipher:      db 0
ssh_tx_ciph_pend:   db 0
ssh_rx_ciph_pend:   db 0
ssh_skip_guess:     db 0
ssh_ctr_hdr_ready:  db 0
ssh_tried_ki:       db 0
ssh_tilde_armed:    db 1
ssh_kdf_ch:         db 0
scp_ch_tmp:         db 0
ssh_key_buf:        db 0
ssh_ctrl_tmp:       db 0

ssh_ip:             dd 0
ssh_port:           dw 22
ssh_host_ptr:       dd 0
ssh_user_ptr:       dd 0
ssh_pass_ptr:       dd 0
ssh_err_ptr:        dd str_ssh_err_tcp
ssh_io_timeout:     dd 1000
ssh_tx_seq:         dd 0
ssh_rx_seq:         dd 0
ssh_pkt_pay:        dd 0
ssh_pkt_len:        dd 0
ssh_tmp_plen:       dd 0
ssh_rx_plen:        dd 0
ssh_vs_len:         dd 0
ssh_ic_len:         dd 0
ssh_is_len:         dd 0
ssh_ks_len:         dd 0
ssh_mpint_len:      dd 0
ssh_kh_len:         dd 0
ssh_kdf_out:        dd 0
ssh_remote_chan:    dd 0
ssh_remote_win:     dd 0
ssh_remote_maxpkt:  dd 16384
ssh_local_consumed: dd 0
ssh_adj_tmp:        dd 0
ssh_cd_ptr:         dd 0
ssh_cd_rem:         dd 0
ssh_cmd_ptr:        dd 0
ssh_last_flush:     dd 0
ssh_sftp_len:       dd 0
ssh_sftp_pos:       dd 0

sf_req_id:          dd 1
sf_len_be:          dd 0
sf_rd_dst:          dd 0
sf_rd_rem:          dd 0
sf_handle_len:      dd 0
sf_rem_path:        dd 0
sf_loc_file:        dd 0
sf_xfer_len:        dd 0
sf_off:             dd 0
sf_sum_sz:          dd 0

pa_srv_ptr:         dd 0
pa_srv_len:         dd 0
pa_tok_ptr:         dd 0
pa_tok_len:         dd 0

shs_cnt_lo:         dd 0
shs_cnt_hi:         dd 0
shs_buf_len:        dd 0
shs_len_tmp:        dd 0

hm_b_out:           dd 0
hm_b_msg:           dd 0
hm_b_mlen:          dd 0
hm_b_key:           dd 0
hm_b_klen:          dd 0
hm_seq_be:          dd 0
hm_b_inner:         times 32 db 0

ctr_iv_ptr:         dd 0
ctr_buf_ptr:        dd 0
ctr_rem:            dd 0
ctr_ks:             times 16 db 0

ssh_tx_key:         times 32 db 0
ssh_rx_key:         times 32 db 0
ssh_tx_iv:          times 32 db 0
ssh_rx_iv:          times 32 db 0
ssh_tx_mac:         times 32 db 0
ssh_rx_mac:         times 32 db 0
ssh_calc_mac:       times 32 db 0
ssh_ctr_blk0:       times 16 db 0
ssh_cookie_tmp:     times 32 db 0
ssh_priv:           times 32 db 0
ssh_qc:             times 32 db 0
ssh_qs:             times 32 db 0
ssh_raw_ss:         times 32 db 0
ssh_exch_h:         times 32 db 0
ssh_sess_id:        times 32 db 0
ssh_hk_fp:          times 32 db 0
ssh_user_buf:       times 36 db 0
ssh_port_str:       times 8 db 0
ssh_hb_alias:       times 24 db 0

ssh_st_tmp:         times 48 db 0
