; ============================================================================
; HackOS Kernel - Bare-Metal Network Stack (ARP, IPv4, ICMP, TCP, HTTP/1.0)
; ============================================================================
; All IP addresses are stored in network byte order (big-endian dword in mem,
; e.g., 10.0.2.15 = db 10, 0, 2, 15 = 0x0F02000A in little-endian EAX).
; ============================================================================

net_init:
    mov byte [net_gw_mac_valid], 0
    mov byte [net_lan_arp_valid], 0
    mov word [tcp_ephem_port], 49152
    mov word [ip_id_seq], 0x0100
    mov word [dns_txid], 0x4831
    mov word [dns_sport], 53100
    mov byte [dhcp_ok], 0
    mov byte [dhcp_stage], 0
    call net_dns_cache_flush
    cmp byte [nic_present], 1
    je .qemu_defaults
    ; Honest zeroed IP on real hardware until DHCP succeeds
    mov dword [net_my_ip], 0
    mov dword [net_gw_ip], 0
    mov dword [net_dns_ip], 0
    mov dword [net_mask], 0x00FFFFFF    ; 255.255.255.0
    ret
.qemu_defaults:
    mov dword [net_my_ip], 0x0F02000A   ; 10.0.2.15
    mov dword [net_gw_ip], 0x0202000A   ; 10.0.2.2
    mov dword [net_dns_ip], 0x0302000A  ; 10.0.2.3
    mov dword [net_mask], 0x00FFFFFF    ; 255.255.255.0
    ret

; Unified Ethernet TX/RX bridge (iwi2915 when active, else Intel e1000)
net_tx_frame:
    cmp byte [iwi_active], 1
    je iwi_send_eth
    jmp nic_send

net_rx_frame:
    cmp byte [iwi_active], 1
    je iwi_recv_eth
    jmp nic_recv

; Returns CF=1 if either wired e1000 or Intel 2915ABG Wi-Fi is active
net_has_link:
    cmp byte [nic_present], 1
    je .yes
    cmp byte [iwi_active], 1
    je .yes
    clc
    ret
.yes:
    stc
    ret

; ----------------------------------------------------------------------------
; net_checksum: RFC 1071 16-bit one's complement checksum
; Input:  ESI = buffer, ECX = byte length
; Output: AX = checksum in network byte order (ready to store directly)
; ----------------------------------------------------------------------------
net_checksum:
    push ebx
    push ecx
    push edx
    push esi
    xor eax, eax                        ; 32-bit accumulator
.word_loop:
    cmp ecx, 2
    jb .tail
    movzx ebx, word [esi]               ; native LE load (sum is endian-invariant)
    add eax, ebx
    add esi, 2
    sub ecx, 2
    jmp .word_loop
.tail:
    test ecx, ecx
    jz .fold
    movzx ebx, byte [esi]
    add eax, ebx
.fold:
    mov ebx, eax
    shr ebx, 16
    and eax, 0xFFFF
    add eax, ebx
    mov ebx, eax
    shr ebx, 16
    add eax, ebx
    not ax
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; Helper: swap 16-bit AX (BE <-> LE)
htons:
    xchg al, ah
    ret

; Helper: swap 32-bit EAX (BE <-> LE)
htonl:
    bswap eax
    ret

; ----------------------------------------------------------------------------
; net_parse_ipv4: parses "a.b.c.d", "localhost", or "gateway"
; Input:  ESI = NUL-terminated string
; Output: EAX = IPv4 in network byte order, CF=1 if valid
; ----------------------------------------------------------------------------
net_parse_ipv4:
    push ebx
    push ecx
    push edx
    push esi
    push edi

    ; Check alias "localhost"
    mov edi, str_alias_local
    call str_icmp_eq
    jc .ret_local

    ; Check alias "gateway"
    mov edi, str_alias_gw
    call str_icmp_eq
    jc .ret_gw

    ; Parse 4 decimal octets separated by '.'
    xor ecx, ecx                        ; octet index 0..3
    mov edi, net_tmp_ip
.oct_loop:
    xor eax, eax                        ; accumulator
    xor ebx, ebx                        ; digit count
.dig_loop:
    mov dl, [esi]
    cmp dl, '0'
    jb .end_oct
    cmp dl, '9'
    ja .end_oct
    imul eax, 10
    sub dl, '0'
    movzx edx, dl
    add eax, edx
    cmp eax, 255
    ja .fail
    inc ebx
    inc esi
    jmp .dig_loop
.end_oct:
    test ebx, ebx
    jz .fail
    mov [edi + ecx], al
    inc ecx
    cmp ecx, 4
    je .done_check
    cmp byte [esi], '.'
    jne .fail
    inc esi
    jmp .oct_loop
.done_check:
    mov dl, [esi]
    test dl, dl
    jz .ok
    cmp dl, ' '
    je .ok
    cmp dl, ':'
    je .ok
    cmp dl, '/'
    je .ok
    jmp .fail
.ok:
    mov eax, [net_tmp_ip]
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.ret_local:
    mov eax, 0x0100007F                 ; 127.0.0.1
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.ret_gw:
    mov eax, [net_gw_ip]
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

; Case-insensitive equality for ESI vs NUL-terminated EDI (stops at NUL/space/:/slash)
str_icmp_eq:
    push eax
    push ebx
    push esi
    push edi
.l:
    mov al, [esi]
    mov bl, [edi]
    cmp al, 'A'
    jb .a_ok
    cmp al, 'Z'
    ja .a_ok
    add al, 32
.a_ok:
    cmp bl, 'A'
    jb .b_ok
    cmp bl, 'Z'
    ja .b_ok
    add bl, 32
.b_ok:
    test bl, bl
    jz .end_b
    cmp al, bl
    jne .no
    inc esi
    inc edi
    jmp .l
.end_b:
    test al, al
    jz .yes
    cmp al, ' '
    je .yes
    cmp al, ':'
    je .yes
    cmp al, '/'
    je .yes
.no:
    pop edi
    pop esi
    pop ebx
    pop eax
    clc
    ret
.yes:
    pop edi
    pop esi
    pop ebx
    pop eax
    stc
    ret

; Format network-order IP in EAX as "a.b.c.d" into EDI
net_fmt_ip:
    pushad
    mov [net_tmp_ip], eax
    xor ecx, ecx
.loop:
    movzx eax, byte [net_tmp_ip + ecx]
    call fmt_dec
    push esi
    mov esi, edi
    call str_len
    add edi, eax
    pop esi
    inc ecx
    cmp ecx, 4
    je .done
    mov byte [edi], '.'
    inc edi
    jmp .loop
.done:
    mov byte [edi], 0
    popad
    ret

; Format 6-byte MAC at ESI as "XX:XX:XX:XX:XX:XX" into EDI
net_fmt_mac:
    pushad
    xor ecx, ecx
.loop:
    mov al, [esi + ecx]
    call fmt_hex8_raw
    add edi, 2
    inc ecx
    cmp ecx, 6
    je .done
    mov byte [edi], ':'
    inc edi
    jmp .loop
.done:
    mov byte [edi], 0
    popad
    ret

; ----------------------------------------------------------------------------
; net_handle_arp_req: replies if incoming frame at ESI is ARP request for us
; Uses dedicated arp_reply_buf so NET_TX_BUF is never clobbered mid-flight.
; ----------------------------------------------------------------------------
net_handle_arp_req:
    pushad
    cmp word [esi + 12], 0x0608         ; EtherType ARP (0x0806 BE)
    jne .done
    cmp word [esi + 20], 0x0100         ; op = Request (1 BE)
    jne .done
    mov eax, [esi + 38]                 ; target protocol addr
    cmp eax, [net_my_ip]
    jne .done

    ; Build 42-byte ARP reply in arp_reply_buf
    mov edi, arp_reply_buf
    ; Eth dst = requester src MAC
    push esi
    add esi, 6
    mov ecx, 6
    rep movsb
    pop esi
    ; Eth src = our MAC
    push esi
    mov esi, nic_mac
    mov ecx, 6
    rep movsb
    pop esi
    ; EtherType ARP
    mov word [edi], 0x0608
    add edi, 2
    ; ARP header
    mov word [edi + 0], 0x0100          ; HTYPE = Ethernet
    mov word [edi + 2], 0x0008          ; PTYPE = IPv4
    mov byte [edi + 4], 6               ; HLEN
    mov byte [edi + 5], 4               ; PLEN
    mov word [edi + 6], 0x0200          ; OP = Reply (2 BE)
    ; SHA = our MAC
    push esi
    mov esi, nic_mac
    add edi, 8
    mov ecx, 6
    rep movsb
    pop esi
    ; SPA = our IP
    mov eax, [net_my_ip]
    mov [edi], eax
    add edi, 4
    ; THA = requester SHA
    push esi
    add esi, 22
    mov ecx, 6
    rep movsb
    pop esi
    ; TPA = requester SPA
    mov eax, [esi + 28]
    mov [edi], eax

    mov esi, arp_reply_buf
    mov ecx, 42
    call net_tx_frame
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; net_handle_icmp_req: replies to incoming ICMP Echo Requests for our IP
; Input: ESI = frame ptr, ECX = frame len (uses arp_reply_buf, max 128B)
; ----------------------------------------------------------------------------
net_handle_icmp_req:
    pushad
    cmp ecx, 42
    jb .done
    cmp ecx, 128
    ja .done
    cmp word [esi + 12], 0x0008         ; IPv4
    jne .done
    cmp byte [esi + 23], 1              ; ICMP
    jne .done
    cmp byte [esi + 34], 8              ; Echo Request
    jne .done
    mov eax, [esi + 30]                 ; dst IP
    cmp eax, [net_my_ip]
    jne .done

    ; Copy frame into arp_reply_buf
    push ecx
    mov edi, arp_reply_buf
    rep movsb
    pop ecx

    ; Swap Eth Dst/Src
    mov esi, arp_reply_buf + 6
    mov edi, arp_reply_buf + 0
    push ecx
    mov ecx, 6
    rep movsb
    pop ecx
    mov esi, nic_mac
    mov edi, arp_reply_buf + 6
    push ecx
    mov ecx, 6
    rep movsb
    pop ecx

    ; Swap IPv4 Src/Dst, reset IP checksum
    mov eax, [arp_reply_buf + 26]
    mov ebx, [arp_reply_buf + 30]
    mov [arp_reply_buf + 26], ebx
    mov [arp_reply_buf + 30], eax
    mov word [arp_reply_buf + 24], 0
    push ecx
    mov esi, arp_reply_buf + 14
    mov ecx, 20
    call net_checksum
    mov [arp_reply_buf + 24], ax
    pop ecx

    ; Change ICMP type 8 -> 0 (Echo Reply) & recompute ICMP checksum
    mov byte [arp_reply_buf + 34], 0
    mov word [arp_reply_buf + 36], 0
    push ecx
    mov esi, arp_reply_buf + 34
    sub ecx, 34
    call net_checksum
    mov [arp_reply_buf + 36], ax
    pop ecx

    mov esi, arp_reply_buf
    call net_tx_frame
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; net_poll_idle: non-blocking RX drain for main_loop (prevents RX ring overflow)
; ----------------------------------------------------------------------------
net_poll_idle:
    pushad
    call net_has_link
    jnc .done
    mov ebp, 16                         ; drain up to 16 frames per main_loop tick
.p_l:
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .done
    mov esi, NET_RX_BUF
    call net_handle_arp_req
    call net_handle_icmp_req
    ; Keep SMB2 TCP state honest when idle (handle server FIN/RST & keepalive ACK)
    cmp byte [smb_connected], 1
    jne .p_nx
    cmp ecx, 54
    jb .p_nx
    cmp word [esi + 12], 0x0008         ; IPv4
    jne .p_nx
    cmp byte [esi + 23], 6              ; TCP
    jne .p_nx
    mov eax, [esi + 26]                 ; IP src
    cmp eax, [tcp_dst_ip]
    jne .p_nx
    movzx eax, byte [esi + 14]
    and eax, 0x0F
    shl eax, 2
    lea edi, [esi + 14 + eax]           ; TCP header
    mov ax, [tcp_dst_port]
    xchg al, ah
    cmp word [edi + 0], ax
    jne .p_nx
    mov ax, [tcp_src_port]
    xchg al, ah
    cmp word [edi + 2], ax
    jne .p_nx
    mov dl, [edi + 13]                  ; TCP flags
    test dl, 0x05                       ; FIN | RST
    jz .p_ka
    mov byte [smb_connected], 0
    mov byte [smb_suspended], 1
    jmp .p_nx
.p_ka:
    test dl, 0x10                       ; ACK keepalive?
    jz .p_nx
    movzx eax, byte [esi + 14]
    and eax, 0x0F
    shl eax, 2
    movzx ebx, byte [edi + 12]
    shr ebx, 4
    shl ebx, 2
    movzx edx, word [esi + 16]          ; IPv4 total len (BE)
    xchg dl, dh
    sub edx, eax
    sub edx, ebx                        ; TCP payload len
    cmp edx, 1
    ja .p_nx
    ; Reply with bare ACK (flags = 0x10 in BL!)
    mov eax, [edi + 4]                  ; seq BE
    bswap eax
    add eax, edx
    mov [tcp_ack], eax
    push esi
    lea esi, [NET_RX_BUF + 6]           ; sender MAC
    mov edi, net_dst_mac
    mov ecx, 6
    rep movsb
    pop esi
    mov bl, 0x10                        ; TCP_FLAG_ACK
    xor esi, esi
    xor ecx, ecx
    call tcp_send_pkt
.p_nx:
    dec ebp
    jnz .p_l
.done:
    popad
    ret

; net_send_gw_arp_probe: non-blocking ARP request for gateway (keeps AP & ARP warm)
net_send_gw_arp_probe:
    pushad
    call net_has_link
    jnc .done
    cmp dword [net_my_ip], 0
    je .done
    mov eax, [net_gw_ip]
    test eax, eax
    jz .done
    mov edi, arp_reply_buf
    ; Dst = broadcast
    mov dword [edi + 0], 0xFFFFFFFF
    mov word [edi + 4], 0xFFFF
    add edi, 6
    ; Src = our MAC
    mov esi, nic_mac
    mov ecx, 6
    rep movsb
    mov word [edi], 0x0608              ; ARP
    add edi, 2
    mov word [edi + 0], 0x0100          ; Ethernet
    mov word [edi + 2], 0x0008          ; IPv4
    mov byte [edi + 4], 6
    mov byte [edi + 5], 4
    mov word [edi + 6], 0x0100          ; Request
    add edi, 8
    mov esi, nic_mac
    mov ecx, 6
    rep movsb
    mov eax, [net_my_ip]
    mov [edi], eax
    add edi, 4
    mov dword [edi], 0
    mov word [edi + 4], 0
    add edi, 6
    mov eax, [net_gw_ip]
    mov [edi], eax
    mov esi, arp_reply_buf
    mov ecx, 42
    call net_tx_frame
.done:
    popad
    ret

net_flush_rx:
    push ecx
    mov ecx, 8
.fl:
    call net_poll_idle
    loop .fl
    pop ecx
    ret

; ----------------------------------------------------------------------------
; net_arp_resolve: resolves target IPv4 (EAX) -> net_dst_mac[6], CF=1 on ok
; ----------------------------------------------------------------------------
net_arp_resolve:
    pushad
    call net_has_link
    jnc .fail
    call net_flush_rx

    ; Determine next hop: if (target & mask) == (my_ip & mask) use target, else gw
    mov ebx, [net_mask]
    mov ecx, eax
    and ecx, ebx
    mov edx, [net_my_ip]
    and edx, ebx
    cmp ecx, edx
    je .use_target
    mov eax, [net_gw_ip]
.use_target:
    mov [arp_query_ip], eax

    ; Check simple cached gateway MAC or 1-slot LAN ARP cache
    cmp eax, [net_gw_ip]
    jne .chk_lan_cache
    cmp byte [net_gw_mac_valid], 1
    jne .send_arp
    mov esi, net_gw_mac
    mov edi, net_dst_mac
    mov ecx, 6
    rep movsb
    popad
    stc
    ret
.chk_lan_cache:
    cmp byte [net_lan_arp_valid], 1
    jne .send_arp
    cmp eax, [net_lan_arp_ip]
    jne .send_arp
    mov esi, net_lan_arp_mac
    mov edi, net_dst_mac
    mov ecx, 6
    rep movsb
    popad
    stc
    ret

.send_arp:
    ; Build 42-byte broadcast ARP request in NET_TX_BUF
    mov edi, NET_TX_BUF
    ; Dst = FF:FF:FF:FF:FF:FF
    mov eax, 0xFFFFFFFF
    mov [edi + 0], eax
    mov word [edi + 4], 0xFFFF
    add edi, 6
    ; Src = our MAC
    mov esi, nic_mac
    mov ecx, 6
    rep movsb
    mov word [edi], 0x0608              ; ARP
    add edi, 2
    mov word [edi + 0], 0x0100          ; Ethernet
    mov word [edi + 2], 0x0008          ; IPv4
    mov byte [edi + 4], 6
    mov byte [edi + 5], 4
    mov word [edi + 6], 0x0100          ; Request (1 BE)
    add edi, 8
    mov esi, nic_mac
    mov ecx, 6
    rep movsb
    mov eax, [net_my_ip]
    mov [edi], eax
    add edi, 4
    xor eax, eax
    mov [edi], eax
    mov word [edi + 4], 0
    add edi, 6
    mov eax, [arp_query_ip]
    mov [edi], eax

    mov esi, NET_TX_BUF
    mov ecx, 42
    call net_tx_frame

    ; Wait up to 100 PIT ticks (1 second) for ARP reply (retry once at +50)
    mov ebp, [pit_ticks]
    add ebp, 100
    mov byte [arp_retried], 0
.wait:
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .chk_time
    cmp ecx, 42
    jb .wait
    mov esi, NET_RX_BUF
    call net_handle_arp_req
    cmp word [esi + 12], 0x0608         ; ARP
    jne .wait
    cmp word [esi + 20], 0x0200         ; Reply (2 BE)
    jne .wait
    mov eax, [esi + 28]                 ; SPA
    cmp eax, [arp_query_ip]
    jne .wait

    ; Save resolved MAC
    add esi, 22
    mov edi, net_dst_mac
    mov ecx, 6
    rep movsb
    cmp eax, [net_gw_ip]
    jne .save_lan
    mov esi, net_dst_mac
    mov edi, net_gw_mac
    mov ecx, 6
    rep movsb
    mov byte [net_gw_mac_valid], 1
    jmp .ok
.save_lan:
    mov [net_lan_arp_ip], eax
    mov esi, net_dst_mac
    mov edi, net_lan_arp_mac
    mov ecx, 6
    rep movsb
    mov byte [net_lan_arp_valid], 1
.ok:
    popad
    stc
    ret

.chk_time:
    mov eax, [pit_ticks]
    cmp eax, ebp
    jae .fail
    cmp byte [arp_retried], 1
    je .arp_hlt
    mov edx, ebp
    sub edx, 50
    cmp eax, edx
    jb .arp_hlt
    mov byte [arp_retried], 1
    mov esi, NET_TX_BUF
    mov ecx, 42
    call net_tx_frame
.arp_hlt:
    call sched_yield
    hlt
    jmp .wait
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; net_ping_once: sends 1 ICMP Echo Request and waits for reply
; Input:  EAX = dst_ip (network order), DX = seq (host order)
; Output: CF=1 on reply (EAX = rtt_ms, BL = ttl); CF=0 on timeout/no NIC
; ----------------------------------------------------------------------------
net_ping_once:
    push ecx
    push edx
    push esi
    push edi
    push ebp

    ; Loopback test (127.x.x.x or our own IP)
    cmp al, 127
    je .loopback
    cmp eax, [net_my_ip]
    je .loopback

    mov byte [ping_err_code], 1
    call net_has_link
    jnc .timeout

    mov [ping_dst_ip], eax
    mov [ping_seq], dx

    ; Resolve MAC
    mov byte [ping_err_code], 2
    call net_arp_resolve
    jnc .timeout
    mov byte [ping_err_code], 3
    call net_flush_rx

    ; Build 74-byte Eth(14) + IPv4(20) + ICMP(40) packet
    mov edi, NET_TX_BUF
    push esi
    mov esi, net_dst_mac
    mov ecx, 6
    rep movsb
    mov esi, nic_mac
    mov ecx, 6
    rep movsb
    pop esi
    mov word [edi], 0x0008              ; IPv4
    add edi, 2

    ; IPv4 header @ NET_TX_BUF + 14 (20 bytes)
    mov byte [edi + 0], 0x45
    mov byte [edi + 1], 0x00
    mov word [edi + 2], 0x3C00          ; total len = 60 (BE)
    mov word [edi + 4], 0x0100          ; id
    mov word [edi + 6], 0x0000          ; frag
    mov byte [edi + 8], 64              ; TTL
    mov byte [edi + 9], 1               ; proto = ICMP
    mov word [edi + 10], 0              ; checksum = 0
    mov eax, [net_my_ip]
    mov [edi + 12], eax
    mov eax, [ping_dst_ip]
    mov [edi + 16], eax

    ; ICMP Echo Request @ NET_TX_BUF + 34 (40 bytes)
    add edi, 20
    mov byte [edi + 0], 8               ; type = Echo Request
    mov byte [edi + 1], 0               ; code = 0
    mov word [edi + 2], 0               ; checksum = 0
    mov word [edi + 4], 0x4F48          ; id = "HO" (0x484F BE)
    mov ax, [ping_seq]
    call htons
    mov [edi + 6], ax                   ; seq (BE)
    ; Payload (32 bytes)
    push edi
    add edi, 8
    mov ecx, 8
    mov eax, 0x4B434148                 ; "HACK"
    rep stosd
    pop edi

    ; ICMP checksum
    mov esi, edi
    mov ecx, 40
    call net_checksum
    mov [edi + 2], ax

    ; IPv4 header checksum
    mov esi, NET_TX_BUF + 14
    mov ecx, 20
    call net_checksum
    mov [NET_TX_BUF + 24], ax

    ; Record start tick & transmit
    mov ebp, [pit_ticks]
    mov esi, NET_TX_BUF
    mov ecx, 74
    call net_tx_frame

    ; Wait up to 150 ticks (1.5 s) for Echo Reply
    mov edx, ebp
    add edx, 150
.wait:
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .chk_time
    mov esi, NET_RX_BUF
    call net_handle_arp_req
    cmp word [esi + 12], 0x0008         ; IPv4
    jne .wait
    cmp byte [esi + 23], 1              ; ICMP
    jne .wait
    cmp byte [esi + 34], 0              ; Echo Reply
    jne .wait
    cmp word [esi + 38], 0x4F48         ; id match
    jne .wait
    mov ax, [ping_seq]
    call htons
    cmp word [esi + 40], ax             ; seq match
    jne .wait

    ; Matched reply!
    mov byte [ping_err_code], 0
    mov eax, [pit_ticks]
    sub eax, ebp
    imul eax, 10                        ; ticks * 10 ms
    movzx ebx, byte [esi + 22]          ; rx TTL
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    stc
    ret

.chk_time:
    cmp [pit_ticks], edx
    jae .timeout
    hlt
    jmp .wait

.loopback:
    xor eax, eax
    mov bl, 64
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    stc
    ret

.timeout:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    clc
    ret

; ----------------------------------------------------------------------------
; TCP Helper: builds and sends a single TCP/IPv4/Ethernet packet
; Input: BL=flags, ESI=payload (or 0), ECX=payload_len
; Uses tcp_dst_ip, tcp_dst_port, tcp_src_port, tcp_seq, tcp_ack
; ----------------------------------------------------------------------------
tcp_send_pkt:
    pushad
    mov [tcp_tmp_flags], bl
    mov [tcp_tmp_pay], esi
    mov [tcp_tmp_len], ecx

    mov edi, NET_TX_BUF
    mov esi, net_dst_mac
    mov ecx, 6
    rep movsb
    mov esi, nic_mac
    mov ecx, 6
    rep movsb
    mov word [edi], 0x0008              ; IPv4
    add edi, 2

    ; IPv4 header @ NET_TX_BUF + 14 (20 bytes)
    mov eax, 40
    add eax, [tcp_tmp_len]              ; total IP len
    mov byte [edi + 0], 0x45
    mov byte [edi + 1], 0x00
    call htons
    mov [edi + 2], ax
    inc word [ip_id_seq]
    mov ax, [ip_id_seq]
    call htons
    mov [edi + 4], ax
    mov word [edi + 6], 0x0000
    mov byte [edi + 8], 64
    mov byte [edi + 9], 6               ; TCP
    mov word [edi + 10], 0
    mov eax, [net_my_ip]
    mov [edi + 12], eax
    mov eax, [tcp_dst_ip]
    mov [edi + 16], eax

    ; TCP header @ NET_TX_BUF + 34 (20 bytes)
    add edi, 20
    mov ax, [tcp_src_port]
    call htons
    mov [edi + 0], ax
    mov ax, [tcp_dst_port]
    call htons
    mov [edi + 2], ax
    mov eax, [tcp_seq]
    bswap eax
    mov [edi + 4], eax
    mov eax, [tcp_ack]
    bswap eax
    mov [edi + 8], eax
    mov byte [edi + 12], 0x50           ; 20-byte header
    mov al, [tcp_tmp_flags]
    mov [edi + 13], al
    ; Dynamic TCP receive window clamped to 16 KB (Wi-Fi RX ring friendly)
    mov eax, [tcp_rx_len]
    sub eax, [tcp_rx_pos]
    mov ebx, TCP_RX_CAP
    sub ebx, eax
    jae .win_ok
    xor ebx, ebx
.win_ok:
    cmp ebx, 16384
    jbe .win_cl
    mov ebx, 16384
.win_cl:
    mov eax, ebx
    call htons
    mov [edi + 14], ax
    mov word [edi + 16], 0              ; checksum = 0
    mov word [edi + 18], 0

    ; Copy payload if any
    mov ecx, [tcp_tmp_len]
    test ecx, ecx
    jz .csum
    push edi
    add edi, 20
    mov esi, [tcp_tmp_pay]
    rep movsb
    pop edi

.csum:
    ; Compute TCP pseudo-header + TCP segment checksum
    ; Build pseudo-header right before TCP? No, accumulate directly!
    mov ecx, 20
    add ecx, [tcp_tmp_len]              ; tcp_len
    xor eax, eax
    ; src_ip (4 bytes)
    movzx ebx, word [net_my_ip + 0]
    add eax, ebx
    movzx ebx, word [net_my_ip + 2]
    add eax, ebx
    ; dst_ip (4 bytes)
    movzx ebx, word [tcp_dst_ip + 0]
    add eax, ebx
    movzx ebx, word [tcp_dst_ip + 2]
    add eax, ebx
    ; proto = 6 (0x0600 BE in LE memory)
    add eax, 0x0600
    ; tcp_len (BE word in LE memory)
    push eax
    mov eax, ecx
    call htons
    movzx ebx, ax
    pop eax
    add eax, ebx

    ; Sum TCP header + payload
    mov esi, edi
    push ecx
.sum_l:
    cmp ecx, 2
    jb .sum_t
    movzx ebx, word [esi]
    add eax, ebx
    add esi, 2
    sub ecx, 2
    jmp .sum_l
.sum_t:
    test ecx, ecx
    jz .sum_f
    movzx ebx, byte [esi]
    add eax, ebx
.sum_f:
    pop ecx
    mov ebx, eax
    shr ebx, 16
    and eax, 0xFFFF
    add eax, ebx
    mov ebx, eax
    shr ebx, 16
    add eax, ebx
    not ax
    mov [edi + 16], ax

    ; IPv4 checksum
    mov esi, NET_TX_BUF + 14
    mov ecx, 20
    call net_checksum
    mov [NET_TX_BUF + 24], ax

    ; Transmit frame (14 + 20 + 20 + payload)
    mov esi, NET_TX_BUF
    mov ecx, 54
    add ecx, [tcp_tmp_len]
    call net_tx_frame
    popad
    ret

; ----------------------------------------------------------------------------
; Streaming TCP Socket API (v0.7 — used by TLS 1.3 & HTTP/1.1)
; ----------------------------------------------------------------------------
TCP_RX_CAP          equ 65536
TCP_MSS             equ 1360

; tcp_connect: EAX=dst_ip_be, BX=dst_port_ho -> CF=1 on ESTABLISHED
tcp_connect:
    pushad
    mov [tcp_dst_ip], eax
    mov [tcp_dst_port], bx
    mov dword [tcp_rx_pos], 0
    mov dword [tcp_rx_len], 0
    mov byte [tcp_eof], 0
    call net_has_link
    jnc .fail
    call net_arp_resolve
    jnc .fail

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
    xor eax, 0x10203040
    mov [tcp_seq], eax
    mov dword [tcp_ack], 0

    mov bl, 0x02                        ; SYN
    xor esi, esi
    xor ecx, ecx
    call tcp_send_pkt
    inc dword [tcp_seq]

    mov ebp, [pit_ticks]
    add ebp, 400
    mov byte [tcp_syn_retried], 0
.wait_sa:
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .sa_t
    mov esi, NET_RX_BUF
    call net_handle_arp_req
    cmp word [esi + 12], 0x0008
    jne .wait_sa
    cmp byte [esi + 23], 6
    jne .wait_sa
    movzx eax, byte [esi + 14]
    and eax, 0x0F
    shl eax, 2
    lea ebx, [esi + 14 + eax]           ; TCP header
    mov ax, [tcp_src_port]
    call htons
    cmp word [ebx + 2], ax
    jne .wait_sa
    mov al, [ebx + 13]
    test al, 0x04                       ; RST?
    jnz .fail
    and al, 0x12                        ; SYN|ACK
    cmp al, 0x12
    jne .wait_sa

    mov eax, [ebx + 4]
    bswap eax
    inc eax
    mov [tcp_ack], eax

    mov bl, 0x10                        ; ACK
    xor esi, esi
    xor ecx, ecx
    call tcp_send_pkt
    popad
    stc
    ret

.sa_t:
    mov eax, [pit_ticks]
    cmp eax, ebp
    jae .fail
    cmp byte [tcp_syn_retried], 1
    je .sa_h
    mov edx, ebp
    sub edx, 200
    cmp eax, edx
    jb .sa_h
    mov byte [tcp_syn_retried], 1
    dec dword [tcp_seq]
    mov bl, 0x02
    xor esi, esi
    xor ecx, ecx
    call tcp_send_pkt
    inc dword [tcp_seq]
.sa_h:
    call ac97_poll
    call sched_yield
    cmp dword [sched_cur_tid], 0
    jne .sa_nh
    hlt
.sa_nh:
    jmp .wait_sa
.fail:
    mov byte [tcp_eof], 1
    popad
    clc
    ret

; tcp_compact_rx: shifts unread bytes in TCP_RX_BUF to offset 0
tcp_compact_rx:
    pushad
    mov eax, [tcp_rx_pos]
    test eax, eax
    jz .done
    mov ecx, [tcp_rx_len]
    sub ecx, eax
    jbe .empty
    lea esi, [TCP_RX_BUF + eax]
    mov edi, TCP_RX_BUF
    push ecx
    rep movsb
    pop ecx
    mov dword [tcp_rx_pos], 0
    mov [tcp_rx_len], ecx
    jmp .done
.empty:
    mov dword [tcp_rx_pos], 0
    mov dword [tcp_rx_len], 0
.done:
    popad
    ret

; tcp_poll_rx: drains available NIC frames into TCP_RX_BUF (non-blocking)
tcp_poll_rx:
    pushad
    mov dword [tcp_poll_cnt], 0
.pl:
    cmp dword [tcp_poll_cnt], 32
    jae .done
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .done
    inc dword [tcp_poll_cnt]

    mov esi, NET_RX_BUF
    call net_handle_arp_req
    call net_handle_icmp_req
    cmp ecx, 34                         ; min Eth(14) + IPv4(20)
    jb .pl
    cmp word [esi + 12], 0x0008
    jne .pl
    cmp byte [esi + 23], 6              ; TCP
    jne .pl
    mov eax, [tcp_dst_ip]
    cmp [esi + 26], eax                 ; source IP matches peer?
    jne .pl

    movzx eax, byte [esi + 14]
    and eax, 0x0F
    shl eax, 2                          ; ip_hdr_len
    cmp eax, 20
    jb .pl
    mov edx, eax
    movzx ebx, word [esi + 16]          ; ip total len (BE)
    xchg bl, bh
    lea eax, [edx + 20]
    cmp ebx, eax                        ; ip_total_len >= ip_hdr_len + 20
    jb .pl
    lea eax, [ebx + 14]
    cmp eax, ecx                        ; 14 + ip_total_len <= frame_len
    ja .pl
    lea eax, [esi + 14 + edx]           ; TCP hdr ptr
    push eax
    mov ax, [tcp_src_port]
    call htons
    pop edx
    cmp word [edx + 2], ax              ; dst port matches our src port?
    jne .pl
    mov ax, [tcp_dst_port]
    call htons
    cmp word [edx + 0], ax              ; src port matches remote port?
    jne .pl

    movzx ecx, byte [edx + 12]
    shr ecx, 4
    shl ecx, 2                          ; tcp_hdr_len
    cmp ecx, 20
    jb .pl
    push edx
    movzx edx, byte [esi + 14]
    and edx, 0x0F
    shl edx, 2
    sub ebx, edx
    pop edx
    sub ebx, ecx                        ; ebx = payload_len
    js .pl
    mov esi, edx                        ; esi = TCP hdr ptr
    mov dl, [esi + 13]                  ; tcp flags

    test ebx, ebx
    jle .chk_ctrl

    ; Check in-order sequence
    mov eax, [esi + 4]
    bswap eax
    cmp eax, [tcp_ack]
    jne .reack

    ; Make space in TCP_RX_BUF if needed
    mov edi, [tcp_rx_len]
    lea eax, [edi + ebx]
    cmp eax, TCP_RX_CAP
    jbe .fit
    call tcp_compact_rx
    mov edi, [tcp_rx_len]
    lea eax, [edi + ebx]
    cmp eax, TCP_RX_CAP
    ja .reack                           ; still full: don't ACK so peer retransmits
.fit:
    push edx
    add edi, TCP_RX_BUF
    lea esi, [esi + ecx]
    mov ecx, ebx
    rep movsb
    add [tcp_rx_len], ebx
    add [tcp_ack], ebx
    pop edx
.reack:
    push edx
    mov bl, 0x10                        ; ACK
    xor esi, esi
    xor ecx, ecx
    call tcp_send_pkt
    pop edx

.chk_ctrl:
    test dl, 0x01                       ; FIN
    jz .chk_rst
    cmp byte [tcp_eof], 1
    je .pl
    inc dword [tcp_ack]
    mov bl, 0x11                        ; FIN|ACK
    xor esi, esi
    xor ecx, ecx
    call tcp_send_pkt
    mov byte [tcp_eof], 1
    jmp .pl
.chk_rst:
    test dl, 0x04                       ; RST
    jz .pl
    mov byte [tcp_eof], 1
    jmp .pl
.done:
    popad
    ret

; tcp_send: ESI=data, ECX=len -> CF=1 on success (splits into <= TCP_MSS segments)
tcp_send:
    pushad
    mov [tcp_snd_ptr], esi
    mov [tcp_snd_rem], ecx
.sl:
    mov ecx, [tcp_snd_rem]
    test ecx, ecx
    jz .ok
    cmp ecx, TCP_MSS
    jbe .s1
    mov ecx, TCP_MSS
.s1:
    mov bl, 0x18                        ; PSH|ACK
    mov esi, [tcp_snd_ptr]
    call tcp_send_pkt
    add [tcp_seq], ecx
    add [tcp_snd_ptr], ecx
    sub [tcp_snd_rem], ecx
    call tcp_poll_rx
    jmp .sl
.ok:
    popad
    stc
    ret

; tcp_recv_exact: EDI=dst, ECX=len, EDX=timeout_ticks -> CF=1 if all ECX bytes read
; Progressively drains TCP_RX_BUF into EDI and resets idle deadline on progress.
tcp_recv_exact:
    pushad
    mov [tcp_rx_to], edx
    mov ebp, [pit_ticks]
    add ebp, edx
.rl:
    test ecx, ecx
    jz .ok
    mov eax, [tcp_rx_len]
    sub eax, [tcp_rx_pos]
    test eax, eax
    jnz .drain
    call tcp_poll_rx
    mov eax, [tcp_rx_len]
    sub eax, [tcp_rx_pos]
    test eax, eax
    jnz .drain
    cmp byte [tcp_eof], 1
    je .fail
    cmp [pit_ticks], ebp
    jae .fail
    call ac97_poll
    call sched_yield
    cmp dword [sched_cur_tid], 0
    jne .rxe_nh
    hlt
.rxe_nh:
    jmp .rl
.drain:
    cmp eax, ecx
    jbe .d_cnt
    mov eax, ecx
.d_cnt:
    mov esi, TCP_RX_BUF
    add esi, [tcp_rx_pos]
    push ecx
    mov ecx, eax
    rep movsb
    pop ecx
    add [tcp_rx_pos], eax
    sub ecx, eax
    mov eax, [tcp_rx_pos]
    cmp eax, [tcp_rx_len]
    jne .d_rst
    mov dword [tcp_rx_pos], 0
    mov dword [tcp_rx_len], 0
.d_rst:
    mov ebp, [pit_ticks]
    add ebp, [tcp_rx_to]
    test ecx, ecx
    jnz .rl
.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; tcp_recv_some: EDI=dst, ECX=max_len, EDX=timeout_ticks -> EAX=bytes_read (0 on EOF/timeout)
tcp_recv_some:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp
    mov ebp, [pit_ticks]
    add ebp, edx
.rl:
    mov eax, [tcp_rx_len]
    sub eax, [tcp_rx_pos]
    test eax, eax
    jnz .have
    call tcp_poll_rx
    mov eax, [tcp_rx_len]
    sub eax, [tcp_rx_pos]
    test eax, eax
    jnz .have
    cmp byte [tcp_eof], 1
    je .zero
    cmp [pit_ticks], ebp
    jae .zero
    call ac97_poll
    call sched_yield
    cmp dword [sched_cur_tid], 0
    jne .rxs_nh
    hlt
.rxs_nh:
    jmp .rl
.have:
    cmp eax, ecx
    jbe .cp
    mov eax, ecx
.cp:
    push eax
    mov ecx, eax
    mov esi, TCP_RX_BUF
    add esi, [tcp_rx_pos]
    rep movsb
    pop eax
    add [tcp_rx_pos], eax
    mov edx, [tcp_rx_pos]
    cmp edx, [tcp_rx_len]
    jne .done
    mov dword [tcp_rx_pos], 0
    mov dword [tcp_rx_len], 0
    jmp .done
.zero:
    xor eax, eax
.done:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

tcp_close:
    pushad
    cmp byte [tcp_eof], 1
    je .done
    mov bl, 0x11                        ; FIN|ACK
    xor esi, esi
    xor ecx, ecx
    call tcp_send_pkt
    mov byte [tcp_eof], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; http_decode_chunked: decodes HTTP/1.1 chunked body ESI -> EDI (max ECX)
; Output: EAX = decoded length (NUL-terminated)
; ----------------------------------------------------------------------------
http_decode_chunked:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp
    mov ebp, edi                        ; start of output
    lea ebx, [edi + ecx - 1]            ; end limit (reserve 1 for NUL)
.next_chunk:
    ; Parse hex chunk size
    xor edx, edx
.hex_l:
    cmp esi, [http_chunk_end]
    jae .done
    lodsb
    test al, al
    jz .done
    cmp al, 13
    je .skip_crlf
    cmp al, 10
    je .got_sz
    cmp al, ';'                         ; chunk extension
    je .skip_ext
    cmp al, '0'
    jb .done
    cmp al, '9'
    jbe .h_dig
    cmp al, 'A'
    jb .done
    cmp al, 'F'
    jbe .h_up
    cmp al, 'a'
    jb .done
    cmp al, 'f'
    jbe .h_lo
    jmp .done
.h_dig:
    sub al, '0'
    jmp .h_acc
.h_up:
    sub al, 'A' - 10
    jmp .h_acc
.h_lo:
    sub al, 'a' - 10
.h_acc:
    shl edx, 4
    movzx eax, al
    or edx, eax
    jmp .hex_l
.skip_ext:
    cmp esi, [http_chunk_end]
    jae .done
    lodsb
    test al, al
    jz .done
    cmp al, 13
    je .skip_crlf
    cmp al, 10
    je .got_sz
    jmp .skip_ext
.skip_crlf:
    cmp esi, [http_chunk_end]
    jae .done
    cmp byte [esi], 10
    jne .got_sz
    inc esi
.got_sz:
    test edx, edx
    jz .done
    ; Copy EDX bytes clamped to EBX and http_chunk_end
.cp_c:
    test edx, edx
    jz .after_c
    cmp esi, [http_chunk_end]
    jae .done
    lodsb
    cmp edi, ebx
    jae .no_store
    mov [edi], al
    inc edi
.no_store:
    dec edx
    jmp .cp_c
.after_c:
    cmp esi, [http_chunk_end]
    jae .done
    cmp byte [esi], 13
    jne .chk_lf
    inc esi
.chk_lf:
    cmp esi, [http_chunk_end]
    jae .done
    cmp byte [esi], 10
    jne .next_chunk
    inc esi
    jmp .next_chunk
.done:
    mov byte [edi], 0
    mov eax, edi
    sub eax, ebp
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

http_chunk_end: dd 0

; ----------------------------------------------------------------------------
; net_http_request: unified HTTP/1.1 & HTTPS (TLS 1.3) GET/POST client
; Uses globals:
;   http_req_ip, http_req_port, http_req_use_tls (0/1),
;   http_req_method (ptr), http_req_host (ptr), http_req_path (ptr),
;   http_req_hdrs (ptr or 0), http_req_body (ptr or 0), http_req_body_len,
;   http_req_timeout (ticks, 0 -> default 600)
; Output: CF=1 on success; populates HTML_BUF_ADDR (raw), HTML_BODY_BUF (decoded),
;         html_body_ptr, html_body_len, http_status_str, http_status_code
; ----------------------------------------------------------------------------
net_http_request:
    pushad
    cmp dword [http_raw_dst], 0
    jne .rd_ok
    mov dword [http_raw_dst], HTML_BUF_ADDR
.rd_ok:
    cmp dword [http_body_dst], 0
    jne .bd_ok
    mov dword [http_body_dst], HTML_BODY_BUF
.bd_ok:
    cmp dword [http_max_len], 0
    jne .ml_ok
    mov dword [http_max_len], 250000
    cmp dword [http_body_dst], HTML_BODY_BUF
    jne .ml_ok
    mov dword [http_max_len], 1040000
.ml_ok:
    mov dword [html_raw_len], 0
    mov dword [http_last_body_len], 0
    mov eax, [http_raw_dst]
    mov byte [eax], 0
    mov eax, [http_body_dst]
    mov byte [eax], 0
    cmp eax, HTML_BODY_BUF
    jne .skip_rst_html
    mov dword [html_body_len], 0
    mov dword [html_body_ptr], HTML_BODY_BUF
.skip_rst_html:
    mov byte [http_status_str], 0
    mov dword [http_status_code], 0
    mov dword [http_is_chunked], 0
    mov byte [http_hdr_done], 0
    mov dword [http_hdr_off], 0
    mov dword [http_clen], -1

    cmp dword [http_req_timeout], 0
    jne .to_ok
    mov dword [http_req_timeout], 600
.to_ok:
    call net_has_link
    jnc .err_no_nic
    cmp byte [ssh_tcp_open], 1
    je .err_ssh_busy
    cmp byte [hkav_active], 1
    je .err_ssh_busy
    cmp byte [smb_connected], 1
    jne .chk_conn_mode
    call smb_suspend_tcp
.chk_conn_mode:

    ; Connect (TLS 1.3 or plain TCP)
    mov eax, [http_req_ip]
    mov bx, [http_req_port]
    cmp byte [http_req_use_tls], 1
    jne .conn_plain
    mov esi, [http_req_host]
    call tls_connect
    jnc .err_tls
    jmp .build_req
.conn_plain:
    call tcp_connect
    jnc .err_conn

.build_req:
    mov edi, http_req_buf
    mov ebp, http_req_buf + 3040
    mov esi, [http_req_method]
    test esi, esi
    jnz .m_ok
    mov esi, str_http_m_get
.m_ok:
    call sys_append_bounded
    cmp edi, ebp
    jae .end_hdrs
    mov byte [edi], ' '
    inc edi
    mov esi, [http_req_path]
    call sys_append_bounded
    mov esi, str_http_11_host
    call sys_append_bounded
    mov esi, [http_req_host]
    call sys_append_bounded
    mov esi, str_http_11_ua
    call sys_append_bounded
    ; Extra headers (if any — must include trailing CRLF each)
    mov esi, [http_req_hdrs]
    test esi, esi
    jz .chk_clen
    call sys_append_bounded
.chk_clen:
    cmp dword [http_req_body_len], 0
    je .end_hdrs
    mov esi, str_http_clen
    call sys_append_bounded
    cmp edi, http_req_buf + 3052
    jae .end_hdrs
    mov eax, [http_req_body_len]
    call fmt_dec
    mov esi, edi
    call str_len
    add edi, eax
    mov word [edi], 0x0A0D
    add edi, 2
.end_hdrs:
    cmp edi, http_req_buf + 3066
    jae .end_hdrs_nul
    mov word [edi], 0x0A0D
    add edi, 2
.end_hdrs_nul:
    mov byte [edi], 0

    ; Send HTTP headers
    mov esi, http_req_buf
    mov ecx, edi
    sub ecx, http_req_buf
    cmp byte [http_req_use_tls], 1
    jne .tx_h_plain
    call tls_send
    jnc .err_tls_tx
    jmp .tx_body
.tx_h_plain:
    call tcp_send

.tx_body:
    mov ecx, [http_req_body_len]
    test ecx, ecx
    jz .recv_hdrs
    mov esi, [http_req_body]
    cmp byte [http_req_use_tls], 1
    jne .tx_b_plain
    call tls_send
    jnc .err_tls_tx
    jmp .recv_hdrs
.tx_b_plain:
    call tcp_send

.recv_hdrs:
    ; Stream full response into [http_raw_dst] (cap [http_max_len], idle timeout)
    mov dword [html_raw_len], 0
    mov ebp, [pit_ticks]
    add ebp, [http_req_timeout]
.rl:
    mov edx, [http_req_timeout]
    mov eax, [html_raw_len]
    cmp eax, [http_max_len]
    jae .close_conn
    mov ecx, [http_max_len]
    sub ecx, eax
    cmp ecx, 16384
    jbe .rc_sz
    mov ecx, 16384
.rc_sz:
    mov edi, [http_raw_dst]
    add edi, eax
    cmp byte [http_req_use_tls], 1
    jne .rx_plain
    call tls_recv
    jnc .close_conn
    test eax, eax
    jz .close_conn
    add [html_raw_len], eax
    jmp .chk_dl
.rx_plain:
    call tcp_recv_some
    test eax, eax
    jz .close_conn
    add [html_raw_len], eax
.chk_dl:
    ; Live progress bar update if a transfer toast is active (Thread 0 only)
    cmp byte [async_net_busy], 1
    je .no_dl_pb
    cmp dword [sched_cur_tid], 0
    jne .no_dl_pb
    cmp byte [prog_active], 1
    jne .no_dl_pb
    pushad
    mov eax, [html_raw_len]
    mov ebx, [http_clen]
    cmp ebx, -1
    jne .dl_pb_go
    xor ebx, ebx                        ; indeterminate shimmer when chunked/unknown
.dl_pb_go:
    xor esi, esi
    call ui_progress_update
    popad
.no_dl_pb:
    ; Reset idle timeout whenever bytes arrive
    mov ebp, [pit_ticks]
    add ebp, [http_req_timeout]
    ; NUL-terminate current buffer for safe header scanning & fast-close check
    mov eax, [http_raw_dst]
    mov ecx, [html_raw_len]
    mov byte [eax + ecx], 0
    cmp byte [http_hdr_done], 1
    je .chk_body_done

    ; Scan for end of HTTP headers (\r\n\r\n or \n\n)
    mov esi, eax
.hf_l:
    cmp byte [esi], 0
    je .chk_tick
    cmp dword [esi], 0x0A0D0A0D
    jne .hf_ll
    add esi, 4
    jmp .hf_got
.hf_ll:
    cmp word [esi], 0x0A0A
    jne .hf_nx
    add esi, 2
    jmp .hf_got
.hf_nx:
    inc esi
    jmp .hf_l
.hf_got:
    mov byte [http_hdr_done], 1
    mov edx, esi
    sub edx, [http_raw_dst]
    mov [http_hdr_off], edx
    ; Scan header slice for Transfer-Encoding: chunked and Content-Length:
    mov esi, [http_raw_dst]
    push ebp
    mov ebp, [http_raw_dst]
    add ebp, edx                        ; end of headers
.hh_l:
    cmp esi, ebp
    jae .hh_done
    mov edi, str_hdr_te_chunk
    call net_prefix_ci
    jnc .hh_cl
    mov dword [http_is_chunked], 1
    jmp .hh_skip_ln
.hh_cl:
    mov edi, str_hdr_clen_ci
    call net_prefix_ci
    jnc .hh_skip_ln
    add esi, 15
.hh_sp:
    cmp esi, ebp
    jae .hh_done
    cmp byte [esi], ' '
    je .hh_spn
    cmp byte [esi], 9
    jne .hh_num
.hh_spn:
    inc esi
    jmp .hh_sp
.hh_num:
    xor eax, eax
    xor ebx, ebx
.hh_dig:
    cmp esi, ebp
    jae .hh_nd
    mov cl, [esi]
    cmp cl, '0'
    jb .hh_nd
    cmp cl, '9'
    ja .hh_nd
    imul eax, 10
    sub cl, '0'
    movzx ecx, cl
    add eax, ecx
    inc ebx
    inc esi
    jmp .hh_dig
.hh_nd:
    test ebx, ebx
    jz .hh_skip_ln
    mov [http_clen], eax
.hh_skip_ln:
    cmp esi, ebp
    jae .hh_done
    cmp byte [esi], 10
    je .hh_nl
    inc esi
    jmp .hh_skip_ln
.hh_nl:
    inc esi
    jmp .hh_l
.hh_done:
    pop ebp

.chk_body_done:
    mov eax, [html_raw_len]
    sub eax, [http_hdr_off]             ; current body len received
    cmp dword [http_is_chunked], 1
    jne .chk_clen_done
    ; Fast-close chunked response once terminating 0\r\n\r\n arrives
    cmp eax, 5
    jb .chk_tick
    mov esi, [http_raw_dst]
    add esi, [html_raw_len]
    cmp dword [esi - 4], 0x0A0D0A0D     ; "\r\n\r\n"
    jne .chk_tick
    cmp byte [esi - 5], '0'
    jne .chk_tick
    cmp eax, 5
    je .close_conn
    cmp byte [esi - 6], 10              ; "\n0\r\n\r\n"
    je .close_conn
    jmp .chk_tick
.chk_clen_done:
    mov ecx, [http_clen]
    test ecx, ecx
    js .chk_tick
    cmp eax, ecx
    jae .close_conn
.chk_tick:
    cmp [pit_ticks], ebp
    jae .close_conn
    jmp .rl

.close_conn:
    cmp byte [http_req_use_tls], 1
    jne .cl_p
    call tls_close
    jmp .cl_drain
.cl_p:
    call tcp_close
.cl_drain:
    call net_poll_idle                  ; soak immediate FIN/ACK frames
    jmp .parse_resp

.parse_resp:
    mov ecx, [html_raw_len]
    test ecx, ecx
    jz .err_empty
    mov eax, [http_raw_dst]
    mov byte [eax + ecx], 0

    ; Extract status line (max 40 chars) & numeric status code
    mov esi, [http_raw_dst]
    mov edi, http_status_str
    mov ebx, 40
.st_cp:
    lodsb
    test al, al
    jz .st_end
    cmp al, 13
    je .st_end
    cmp al, 10
    je .st_end
    mov [edi], al
    inc edi
    dec ebx
    jnz .st_cp
.st_end:
    mov byte [edi], 0

    ; Parse 3-digit HTTP status code after "HTTP/1.x "
    mov esi, http_status_str
.sc_sp:
    lodsb
    test al, al
    jz .sc_done
    cmp al, ' '
    jne .sc_sp
    xor eax, eax
    mov ecx, 3
.sc_d:
    mov bl, [esi]
    cmp bl, '0'
    jb .sc_done
    cmp bl, '9'
    ja .sc_done
    imul eax, 10
    sub bl, '0'
    movzx ebx, bl
    add eax, ebx
    inc esi
    loop .sc_d
    mov [http_status_code], eax
.sc_done:

    ; Scan headers for end (\r\n\r\n or \n\n) and "Transfer-Encoding: chunked"
    mov esi, [http_raw_dst]
.find_b:
    cmp byte [esi], 0
    je .no_sep
    cmp dword [esi], 0x0A0D0A0D
    jne .chk_ll
    add esi, 4
    jmp .got_b
.chk_ll:
    cmp word [esi], 0x0A0A
    jne .chk_te
    add esi, 2
    jmp .got_b
.chk_te:
    mov edi, str_hdr_te_chunk
    call net_prefix_ci
    jnc .fb_nx
    mov dword [http_is_chunked], 1
.fb_nx:
    inc esi
    jmp .find_b
.no_sep:
    mov esi, [http_raw_dst]
.got_b:
    cmp dword [http_is_chunked], 1
    jne .copy_plain_body
    mov eax, [http_raw_dst]
    add eax, [html_raw_len]
    mov [http_chunk_end], eax
    mov edi, [http_body_dst]
    mov ecx, [http_max_len]
    call http_decode_chunked
    mov [http_last_body_len], eax
    cmp dword [http_body_dst], HTML_BODY_BUF
    jne .ok_ret
    mov [html_body_len], eax
    mov dword [html_body_ptr], HTML_BODY_BUF
    jmp .ok_ret

.copy_plain_body:
    mov eax, [html_raw_len]
    mov edx, esi
    sub edx, [http_raw_dst]
    sub eax, edx
    jb .empty_b
    cmp eax, [http_max_len]
    jbe .cp_ok
    mov eax, [http_max_len]
.cp_ok:
    mov [http_last_body_len], eax
    mov edi, [http_body_dst]
    mov ecx, eax
    rep movsb
    mov byte [edi], 0
    cmp dword [http_body_dst], HTML_BODY_BUF
    jne .ok_ret
    mov [html_body_len], eax
    mov dword [html_body_ptr], HTML_BODY_BUF
    jmp .ok_ret
.empty_b:
    mov dword [http_last_body_len], 0
    mov eax, [http_body_dst]
    mov byte [eax], 0
    cmp dword [http_body_dst], HTML_BODY_BUF
    jne .ok_ret
    mov dword [html_body_len], 0
    mov dword [html_body_ptr], HTML_BODY_BUF
.ok_ret:
    mov dword [http_raw_dst], HTML_BUF_ADDR
    mov dword [http_body_dst], HTML_BODY_BUF
    mov dword [http_max_len], 0
    popad
    mov ecx, [http_last_body_len]
    stc
    ret

.err_no_nic:
    mov esi, str_err_nonic
    jmp .err_set
.err_ssh_busy:
    mov esi, str_err_ssh_busy
    jmp .err_set
.err_conn:
    mov esi, str_err_conn
    jmp .err_set
.err_tls:
    mov esi, str_err_tls_hs
    jmp .err_set
.err_tls_tx:
    call tls_close
    mov esi, str_err_tls_tx
    jmp .err_set
.err_empty:
    mov esi, str_err_empty
.err_set:
    mov dword [http_raw_dst], HTML_BUF_ADDR
    mov dword [http_body_dst], HTML_BODY_BUF
    mov dword [http_max_len], 0
    mov edi, http_status_str
    call copy_z_adv
    mov byte [edi], 0
    popad
    clc
    ret

; Case-insensitive prefix match: ESI=haystack, EDI=needle -> CF=1 if match
net_prefix_ci:
    push eax
    push ebx
    push esi
    push edi
.l:
    mov bl, [edi]
    test bl, bl
    jz .yes
    mov al, [esi]
    cmp al, 'A'
    jb .a_ok
    cmp al, 'Z'
    ja .a_ok
    add al, 32
.a_ok:
    cmp bl, 'A'
    jb .b_ok
    cmp bl, 'Z'
    ja .b_ok
    add bl, 32
.b_ok:
    cmp al, bl
    jne .no
    inc esi
    inc edi
    jmp .l
.yes:
    pop edi
    pop esi
    pop ebx
    pop eax
    stc
    ret
.no:
    pop edi
    pop esi
    pop ebx
    pop eax
    clc
    ret

; ----------------------------------------------------------------------------
; net_http_get: thin wrapper for plain HTTP GET (preserves v0.5/v0.6 callers)
; Input:  EAX = dst_ip (BE), BX = port (HO), ESI = host_str, EDI = path_str
; Output: CF=1 on success (ECX = body_len, html_body_ptr & http_status_str set)
; ----------------------------------------------------------------------------
net_http_get:
    pushad
    mov [http_req_ip], eax
    mov [http_req_port], bx
    mov byte [http_req_use_tls], 0
    mov dword [http_req_method], str_http_m_get
    mov [http_req_host], esi
    mov [http_req_path], edi
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 600
    call net_http_request
    jnc .fail
    popad
    mov ecx, [html_body_len]
    stc
    ret
.fail:
    popad
    clc
    ret

; Copy NUL-terminated string ESI -> EDI (advances EDI, does not write NUL)
copy_z_adv:
    lodsb
    test al, al
    jz .d
    mov [edi], al
    inc edi
    jmp copy_z_adv
.d:
    ret

; ----------------------------------------------------------------------------
; UDP Send & DHCP Client + DNS Resolver (v0.4)
; ----------------------------------------------------------------------------
; udp_send: EAX=dst_ip(BE), BX=src_port(HO), DX=dst_port(HO),
;           ESI=payload, ECX=payload_len, EDI=dst_mac (6B)
udp_send:
    pushad
    mov [udp_dst_ip], eax
    mov [udp_src_p], bx
    mov [udp_dst_p], dx
    mov [udp_pay_ptr], esi
    mov [udp_pay_len], ecx

    push edi
    mov edi, NET_TX_BUF
    pop esi
    mov ecx, 6
    rep movsb                           ; dst MAC
    mov esi, nic_mac
    mov ecx, 6
    rep movsb                           ; src MAC
    mov word [edi], 0x0008              ; IPv4
    add edi, 2

    ; IPv4 header @ NET_TX_BUF + 14 (20B)
    mov eax, 28
    add eax, [udp_pay_len]
    mov byte [edi + 0], 0x45
    mov byte [edi + 1], 0x00
    call htons
    mov [edi + 2], ax
    inc word [ip_id_seq]
    mov ax, [ip_id_seq]
    call htons
    mov [edi + 4], ax
    mov word [edi + 6], 0x0000
    mov byte [edi + 8], 64
    mov byte [edi + 9], 17              ; UDP
    mov word [edi + 10], 0
    mov eax, [net_my_ip]
    mov [edi + 12], eax
    mov eax, [udp_dst_ip]
    mov [edi + 16], eax

    ; UDP header @ NET_TX_BUF + 34 (8B)
    add edi, 20
    mov ax, [udp_src_p]
    call htons
    mov [edi + 0], ax
    mov ax, [udp_dst_p]
    call htons
    mov [edi + 2], ax
    mov eax, 8
    add eax, [udp_pay_len]
    call htons
    mov [edi + 4], ax
    mov word [edi + 6], 0               ; checksum placeholder

    ; Copy payload
    add edi, 8
    mov esi, [udp_pay_ptr]
    mov ecx, [udp_pay_len]
    rep movsb

    ; Compute real RFC 768 UDP pseudo-header + header + payload checksum
    mov ecx, 8
    add ecx, [udp_pay_len]              ; udp_len
    xor eax, eax
    movzx ebx, word [net_my_ip + 0]
    add eax, ebx
    movzx ebx, word [net_my_ip + 2]
    add eax, ebx
    movzx ebx, word [udp_dst_ip + 0]
    add eax, ebx
    movzx ebx, word [udp_dst_ip + 2]
    add eax, ebx
    add eax, 0x1100                     ; proto = 17 (UDP) BE in LE mem
    push eax
    mov eax, ecx
    call htons
    movzx ebx, ax
    pop eax
    add eax, ebx
    mov esi, NET_TX_BUF + 34
    push ecx
.us_l:
    cmp ecx, 2
    jb .us_t
    movzx ebx, word [esi]
    add eax, ebx
    add esi, 2
    sub ecx, 2
    jmp .us_l
.us_t:
    test ecx, ecx
    jz .us_f
    movzx ebx, byte [esi]
    add eax, ebx
.us_f:
    pop ecx
    mov ebx, eax
    shr ebx, 16
    and eax, 0xFFFF
    add eax, ebx
    mov ebx, eax
    shr ebx, 16
    add eax, ebx
    not ax
    test ax, ax
    jnz .us_ok
    mov ax, 0xFFFF                      ; RFC 768: 0x0000 -> 0xFFFF
.us_ok:
    mov [NET_TX_BUF + 40], ax

    ; IPv4 checksum
    mov esi, NET_TX_BUF + 14
    mov ecx, 20
    call net_checksum
    mov [NET_TX_BUF + 24], ax

    mov esi, NET_TX_BUF
    mov ecx, 42
    add ecx, [udp_pay_len]
    call net_tx_frame
    popad
    ret

; ----------------------------------------------------------------------------
; net_dhcp_acquire: DHCPDISCOVER -> DHCPOFFER -> DHCPREQUEST -> DHCPACK
; Retries twice (attempt 0 = unicast flags, attempt 1 = broadcast flags).
; Returns CF=1 on success (sets net_my_ip, net_mask, net_gw_ip, net_dns_ip)
; ----------------------------------------------------------------------------
net_dhcp_acquire:
    pushad
    mov byte [dhcp_ok], 0
    mov byte [dhcp_stage], 0
    call net_has_link
    jnc .fail_no_link
    jmp .have_nic
.fail_no_link:
    popad
    clc
    ret
.have_nic:
    ; Temporarily set src IP = 0.0.0.0 for broadcast DHCP
    mov eax, [net_my_ip]
    mov [dhcp_saved_ip], eax
    mov dword [net_my_ip], 0
    mov byte [dhcp_attempt], 0

.try_attempt:
    ; Build full 300-byte RFC 2131 DHCPDISCOVER in dhcp_buf
    mov edi, dhcp_buf
    xor eax, eax
    mov ecx, 80
    rep stosd
    mov byte [dhcp_buf + 0], 1          ; BOOTREQUEST
    mov byte [dhcp_buf + 1], 1          ; Ethernet
    mov byte [dhcp_buf + 2], 6          ; hlen
    mov dword [dhcp_buf + 4], 0x4B434148 ; xid = "HACK"
    ; attempt 0: flags=0x0000 (unicast), attempt 1: flags=0x8000 BE (broadcast)
    cmp byte [dhcp_attempt], 1
    jne .fl_ok
    mov word [dhcp_buf + 10], 0x0080
.fl_ok:
    mov esi, nic_mac
    mov edi, dhcp_buf + 28
    mov ecx, 6
    rep movsb
    ; Magic cookie 99.130.83.99 (BE)
    mov dword [dhcp_buf + 236], 0x63538263
    ; Opt 53 = DHCPDISCOVER (1), Opt 55 = Req List (1,3,6), Opt 255 = End
    mov byte [dhcp_buf + 240], 53
    mov byte [dhcp_buf + 241], 1
    mov byte [dhcp_buf + 242], 1
    mov byte [dhcp_buf + 243], 55
    mov byte [dhcp_buf + 244], 3
    mov byte [dhcp_buf + 245], 1
    mov byte [dhcp_buf + 246], 3
    mov byte [dhcp_buf + 247], 6
    mov byte [dhcp_buf + 248], 255

    mov byte [dhcp_stage], 1
    mov eax, 0xFFFFFFFF
    mov bx, 68
    mov dx, 67
    mov esi, dhcp_buf
    mov ecx, 300
    mov edi, bcast_mac
    call udp_send

    ; Wait up to 2.5s for DHCPOFFER
    mov ebp, [pit_ticks]
    add ebp, 250
.wait_off:
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .off_t
    cmp ecx, 282
    jb .wait_off
    mov esi, NET_RX_BUF
    cmp word [esi + 12], 0x0008
    jne .wait_off
    cmp byte [esi + 23], 17             ; UDP
    jne .wait_off
    cmp word [esi + 36], 0x4400         ; dst port 68 (BE)
    jne .wait_off
    cmp byte [esi + 42], 2              ; BOOTREPLY
    jne .wait_off
    cmp dword [esi + 46], 0x4B434148    ; xid match
    jne .wait_off

    ; Capture offered IP (yiaddr @ 58), server IP (esi+26), & server MAC (esi+6)
    mov byte [dhcp_stage], 2
    mov eax, [esi + 58]
    mov [dhcp_offered_ip], eax
    mov eax, [esi + 26]
    mov [dhcp_srv_ip], eax
    mov dword [dhcp_off_mask], 0
    mov dword [dhcp_off_gw], 0
    mov dword [dhcp_off_dns], 0
    push ecx
    push esi
    add esi, 6
    mov edi, dhcp_srv_mac
    mov ecx, 6
    rep movsb
    pop esi
    pop ecx

    ; Walk DHCPOFFER options (1=mask, 3=gw, 6=dns, 54=server id)
    push ecx
    push esi
    sub ecx, 282
    add esi, 282
.off_opt_l:
    test ecx, ecx
    jz .off_opt_done
    mov al, [esi]
    cmp al, 255
    je .off_opt_done
    cmp al, 0
    je .off_opt_pad
    cmp ecx, 2
    jb .off_opt_done
    movzx edx, byte [esi + 1]
    cmp al, 1                           ; Subnet Mask
    jne .oo_gw
    cmp edx, 4
    jb .off_opt_nx
    mov eax, [esi + 2]
    mov [dhcp_off_mask], eax
    jmp .off_opt_nx
.oo_gw:
    cmp al, 3                           ; Router / Gateway
    jne .oo_dns
    cmp edx, 4
    jb .off_opt_nx
    mov eax, [esi + 2]
    mov [dhcp_off_gw], eax
    jmp .off_opt_nx
.oo_dns:
    cmp al, 6                           ; DNS Server
    jne .oo_54
    cmp edx, 4
    jb .off_opt_nx
    mov eax, [esi + 2]
    mov [dhcp_off_dns], eax
    jmp .off_opt_nx
.oo_54:
    cmp al, 54                          ; DHCP Server Identifier
    jne .off_opt_nx
    cmp edx, 4
    jb .off_opt_nx
    mov eax, [esi + 2]
    mov [dhcp_srv_ip], eax
.off_opt_nx:
    lea esi, [esi + edx + 2]
    sub ecx, edx
    sub ecx, 2
    jns .off_opt_l
    jmp .off_opt_done
.off_opt_pad:
    inc esi
    dec ecx
    jmp .off_opt_l
.off_opt_done:
    pop esi
    pop ecx

    ; Build 300-byte DHCPREQUEST (opt 53=3, opt 50=req IP, opt 54=srv IP, opt 55=PRL)
    mov byte [dhcp_buf + 242], 3
    mov edi, dhcp_buf + 243
    mov byte [edi + 0], 50              ; Requested IP
    mov byte [edi + 1], 4
    mov eax, [dhcp_offered_ip]
    mov [edi + 2], eax
    add edi, 6
    cmp dword [dhcp_srv_ip], 0
    je .req_prl
    mov byte [edi + 0], 54              ; Server Identifier
    mov byte [edi + 1], 4
    mov eax, [dhcp_srv_ip]
    mov [edi + 2], eax
    add edi, 6
.req_prl:
    mov byte [edi + 0], 55              ; Parameter Request List (1, 3, 6)
    mov byte [edi + 1], 3
    mov byte [edi + 2], 1               ; Subnet Mask
    mov byte [edi + 3], 3               ; Router / Gateway
    mov byte [edi + 4], 6               ; DNS Server
    mov byte [edi + 5], 255             ; End
.req_send:
    mov eax, 0xFFFFFFFF
    mov bx, 68
    mov dx, 67
    mov esi, dhcp_buf
    mov ecx, 300
    mov edi, bcast_mac
    call udp_send

    ; Wait up to 2.5s for DHCPACK
    mov ebp, [pit_ticks]
    add ebp, 250
.wait_ack:
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .ack_t
    cmp ecx, 282
    jb .wait_ack
    mov esi, NET_RX_BUF
    cmp word [esi + 12], 0x0008
    jne .wait_ack
    cmp byte [esi + 23], 17
    jne .wait_ack
    cmp word [esi + 36], 0x4400
    jne .wait_ack
    cmp byte [esi + 42], 2
    jne .wait_ack
    cmp dword [esi + 46], 0x4B434148
    jne .wait_ack

    ; Parse DHCPACK options bounded by actual packet length, verifying Option 53 == 5 (DHCPACK)
    sub ecx, 282
    push esi
    add esi, 42 + 240                   ; options start
    xor bl, bl                          ; Option 53 message type (5=ACK, 6=NAK)
    push ecx
    mov edx, [dhcp_off_mask]
    mov eax, [dhcp_off_gw]
    mov [net_gw_ip], eax
    mov eax, [dhcp_off_dns]
    mov [net_dns_ip], eax
    test edx, edx
    jz .sk_om
    mov [net_mask], edx
.sk_om:
    pop ecx
    mov dword [dhcp_lease_secs], 3600
.opt_l:
    test ecx, ecx
    jz .opt_end
    mov al, [esi]
    cmp al, 255
    je .opt_end
    cmp al, 0
    je .opt_pad
    cmp ecx, 2
    jb .opt_end
    movzx edx, byte [esi + 1]
    cmp al, 53                          ; DHCP Message Type
    jne .o_mask
    cmp edx, 1
    jb .o_nx
    mov bl, [esi + 2]
    jmp .o_nx
.o_mask:
    cmp al, 1                           ; Subnet Mask
    jne .o_gw
    cmp edx, 4
    jb .o_nx
    mov eax, [esi + 2]
    mov [net_mask], eax
    jmp .o_nx
.o_gw:
    cmp al, 3                           ; Router / Gateway
    jne .o_dns
    cmp edx, 4
    jb .o_nx
    mov eax, [esi + 2]
    mov [net_gw_ip], eax
    jmp .o_nx
.o_dns:
    cmp al, 6                           ; DNS Server
    jne .o_lease
    cmp edx, 4
    jb .o_nx
    mov eax, [esi + 2]
    mov [net_dns_ip], eax
    jmp .o_nx
.o_lease:
    cmp al, 51                          ; IP Address Lease Time (BE u32 sec)
    jne .o_nx
    cmp edx, 4
    jb .o_nx
    mov eax, [esi + 2]
    bswap eax
    cmp eax, 60
    jae .o_l_ok
    mov eax, 60
.o_l_ok:
    mov [dhcp_lease_secs], eax
.o_nx:
    lea esi, [esi + edx + 2]
    sub ecx, edx
    sub ecx, 2
    jns .opt_l
    jmp .opt_end
.opt_pad:
    inc esi
    dec ecx
    jmp .opt_l
.opt_end:
    pop esi
    cmp bl, 5                           ; DHCPACK required!
    jne .wait_ack
    mov eax, [esi + 58]
    mov [net_my_ip], eax

.ack_done:
    ; Fallbacks if router omitted Option 3 (gw) or Option 6 (dns)
    cmp dword [net_gw_ip], 0
    jne .gw_set
    mov eax, [dhcp_srv_ip]
    mov [net_gw_ip], eax
.gw_set:
    cmp dword [net_dns_ip], 0
    jne .dns_set
    mov eax, [net_gw_ip]
    mov [net_dns_ip], eax
.dns_set:
    mov byte [dhcp_ok], 1
    mov byte [dhcp_stage], 3
    mov eax, [uptime_secs]
    mov [dhcp_acquired_sec], eax
    mov byte [net_gw_mac_valid], 0
    mov byte [net_lan_arp_valid], 0
    ; Pre-seed gateway MAC if DHCP server IS the gateway!
    mov eax, [net_gw_ip]
    test eax, eax
    jz .no_gw_seed
    cmp eax, [dhcp_srv_ip]
    jne .no_gw_seed
    mov esi, dhcp_srv_mac
    mov edi, net_gw_mac
    mov ecx, 6
    rep movsb
    mov byte [net_gw_mac_valid], 1
.no_gw_seed:
    popad
    stc
    ret

.off_t:
    cmp [pit_ticks], ebp
    jae .next_attempt
    hlt
    jmp .wait_off
.ack_t:
    cmp [pit_ticks], ebp
    jae .next_attempt
    hlt
    jmp .wait_ack
.next_attempt:
    inc byte [dhcp_attempt]
    cmp byte [dhcp_attempt], 2
    jb .try_attempt
.fail:
    mov eax, [dhcp_saved_ip]
    mov [net_my_ip], eax
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; DNS Cache (16 entries, 5-minute TTL)
; Entry layout (DNS_CACHE_SZ = 80 bytes):
;   +0: valid (1B)   +4: ip (4B BE)   +8: tick (4B)   +12: host (68B NUL-term)
; ----------------------------------------------------------------------------
DNS_CACHE_MAX       equ 16
DNS_CACHE_SZ        equ 80
DNS_TTL_TICKS       equ 30000           ; ~5 minutes @ 100 Hz

net_dns_cache_flush:
    pushad
    mov edi, dns_cache
    xor eax, eax
    mov ecx, (DNS_CACHE_MAX * DNS_CACHE_SZ) / 4
    rep stosd
    mov dword [dns_cache_next], 0
    popad
    ret

; net_dns_cache_lookup: ESI=hostname (NUL-term) -> EAX=IPv4(BE), CF=1 on hit
net_dns_cache_lookup:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    xor ecx, ecx
.l:
    cmp ecx, DNS_CACHE_MAX
    jae .miss
    imul edi, ecx, DNS_CACHE_SZ
    add edi, dns_cache
    cmp byte [edi + 0], 1
    jne .nx
    ; Check TTL expiration
    mov eax, [pit_ticks]
    sub eax, [edi + 8]
    cmp eax, DNS_TTL_TICKS
    jae .expire
    ; Exact case-insensitive host match
    push esi
    push edi
    add edi, 12
    call dns_host_eq_ci
    pop edi
    pop esi
    jc .hit
.nx:
    inc ecx
    jmp .l
.expire:
    mov byte [edi + 0], 0
    jmp .nx
.hit:
    mov eax, [edi + 4]
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.miss:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; net_dns_cache_store: ESI=hostname (NUL-term), EAX=IPv4(BE)
net_dns_cache_store:
    pushad
    mov [dns_tmp_ip], eax
    mov [dns_tmp_host], esi
    cmp byte [esi], 0
    je .done

    ; Update existing entry if present
    xor ecx, ecx
.find:
    cmp ecx, DNS_CACHE_MAX
    jae .alloc_new
    imul edi, ecx, DNS_CACHE_SZ
    add edi, dns_cache
    cmp byte [edi + 0], 1
    jne .fnx
    push esi
    push edi
    add edi, 12
    call dns_host_eq_ci
    pop edi
    pop esi
    jc .write
.fnx:
    inc ecx
    jmp .find

.alloc_new:
    mov ecx, [dns_cache_next]
    imul edi, ecx, DNS_CACHE_SZ
    add edi, dns_cache
    inc ecx
    cmp ecx, DNS_CACHE_MAX
    jb .an_ok
    xor ecx, ecx
.an_ok:
    mov [dns_cache_next], ecx

.write:
    mov byte [edi + 0], 1
    mov eax, [dns_tmp_ip]
    mov [edi + 4], eax
    mov eax, [pit_ticks]
    mov [edi + 8], eax
    add edi, 12
    mov esi, [dns_tmp_host]
    mov ecx, 66
.cp:
    lodsb
    test al, al
    jz .cpd
    cmp al, '/'
    je .cpd
    cmp al, ':'
    je .cpd
    cmp al, '?'
    je .cpd
    cmp al, '#'
    je .cpd
    cmp al, ' '
    je .cpd
    mov [edi], al
    inc edi
    dec ecx
    jnz .cp
.cpd:
    mov byte [edi], 0
.done:
    popad
    ret

; Exact case-insensitive match: ESI (stops at NUL/space/:/?/#/slash) vs EDI (NUL-term)
dns_host_eq_ci:
    push eax
    push ebx
    push esi
    push edi
.l:
    mov al, [esi]
    mov bl, [edi]
    cmp al, 'A'
    jb .a_ok
    cmp al, 'Z'
    ja .a_ok
    add al, 32
.a_ok:
    cmp bl, 'A'
    jb .b_ok
    cmp bl, 'Z'
    ja .b_ok
    add bl, 32
.b_ok:
    test bl, bl
    jz .end_b
    cmp al, bl
    jne .no
    inc esi
    inc edi
    jmp .l
.end_b:
    test al, al
    jz .yes
    cmp al, ' '
    je .yes
    cmp al, ':'
    je .yes
    cmp al, '/'
    je .yes
    cmp al, '?'
    je .yes
    cmp al, '#'
    je .yes
.no:
    pop edi
    pop esi
    pop ebx
    pop eax
    clc
    ret
.yes:
    pop edi
    pop esi
    pop ebx
    pop eax
    stc
    ret

; ----------------------------------------------------------------------------
; net_dns_resolve: Bulletproof UDP DNS Type-A resolver
;   - 16-entry cache with 5-minute TTL
;   - Fresh TXID + rotating ephemeral UDP source port per query
;   - Strict IP dst / UDP dst_port / DNS ID / QR==1 / RCODE==0 validation
;   - 3 UDP retries per server (700ms each) + fallback primary -> 8.8.8.8 -> 1.1.1.1
;   - ALWAYS restores [net_dns_ip] to original primary server
;   - Full bounds checks on QNAME and Answer RR walking
; Input:  ESI = hostname (NUL-terminated)
; Output: EAX = IPv4 (network order), CF=1 on success
;         On failure: CF=0, [dns_last_err] = 1(no link), 2(no IP), 3(ARP), 4(timeout),
;                     5(RCODE/no A), 6(empty host)
; ----------------------------------------------------------------------------
net_dns_resolve:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp

    mov byte [dns_last_err], 0
    mov byte [dns_last_rcode], 0
    mov byte [dns_last_cached], 0

    call net_has_link
    jnc .err_nolink
    cmp dword [net_my_ip], 0
    je .err_noip
    cmp byte [esi], 0
    je .err_empty

    ; Check 16-entry cache first!
    call net_dns_cache_lookup
    jc .cache_hit

    cmp dword [net_dns_ip], 0
    jne .dns_save
    mov dword [net_dns_ip], 0x08080808  ; default 8.8.8.8
.dns_save:
    mov [dns_saved_host], esi
    mov eax, [net_dns_ip]
    mov [dns_saved_srv], eax

    ; 1. Try primary DNS server
    call .dns_try_server
    jc .dns_ret_ok

    ; 2. Fallback to 8.8.8.8 (if different)
    cmp dword [dns_saved_srv], 0x08080808
    je .try_cf
    mov dword [net_dns_ip], 0x08080808
    mov esi, [dns_saved_host]
    call .dns_try_server
    jc .dns_ret_ok

.try_cf:
    ; 3. Fallback to 1.1.1.1 (if different)
    cmp dword [dns_saved_srv], 0x01010101
    je .dns_restore_fail
    mov dword [net_dns_ip], 0x01010101
    mov esi, [dns_saved_host]
    call .dns_try_server
    jc .dns_ret_ok

.dns_restore_fail:
    mov eax, [dns_saved_srv]
    mov [net_dns_ip], eax
    jmp .dns_fail

.cache_hit:
    mov byte [dns_last_cached], 1
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret

.dns_ret_ok:
    ; Store resolved IP in cache and ALWAYS restore primary net_dns_ip!
    push eax
    mov esi, [dns_saved_host]
    call net_dns_cache_store
    mov eax, [dns_saved_srv]
    mov [net_dns_ip], eax
    pop eax
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret

.dns_try_server:
    mov eax, [net_dns_ip]
    mov [dns_last_srv], eax

    ; Resolve DNS server MAC (or gateway)
    call net_arp_resolve
    jc .arp_ok
    mov byte [dns_last_err], 3
    clc
    ret
.arp_ok:
    ; Drain any stale RX packets before transmitting query
    call net_flush_rx

    ; Generate unique TXID and rotating ephemeral UDP src port (53000..60000)
    inc word [dns_txid]
    mov ax, [dns_txid]
    xor ax, [pit_ticks]
    test ax, ax
    jnz .tx_nz
    mov ax, 0x4831
.tx_nz:
    mov [dns_txid], ax
    inc word [dns_sport]
    cmp word [dns_sport], 60000
    jb .sp_ok
    mov word [dns_sport], 53000
.sp_ok:

    ; Build DNS query in dns_buf
    mov edi, dns_buf
    xor eax, eax
    mov ecx, 64
    rep stosd
    mov ax, [dns_txid]
    mov [dns_buf + 0], ax               ; Unique TXID
    mov word [dns_buf + 2], 0x0001      ; Flags: RD=1 (BE)
    mov word [dns_buf + 4], 0x0100      ; QDCOUNT = 1 (BE)

    ; Encode QNAME labels (stops at NUL, '/', ':', '?', '#', space; cap 63/label, 220 total)
    mov edi, dns_buf + 12
    mov ebp, dns_buf + 12 + 220
.lbl:
    cmp edi, ebp
    jae .qname_done
    push edi
    inc edi
    xor ecx, ecx
.lch:
    mov al, [esi]
    test al, al
    jz .lbl_end
    cmp al, '.'
    je .lbl_end
    cmp al, '/'
    je .lbl_end
    cmp al, ':'
    je .lbl_end
    cmp al, '?'
    je .lbl_end
    cmp al, '#'
    je .lbl_end
    cmp al, ' '
    je .lbl_end
    cmp ecx, 63
    jae .lbl_end
    cmp edi, ebp
    jae .lbl_end
    mov [edi], al
    inc edi
    inc esi
    inc ecx
    jmp .lch
.lbl_end:
    pop edx
    mov [edx], cl
    test ecx, ecx
    jz .qname_zero
    mov al, [esi]
    cmp al, '.'
    jne .qname_done
    inc esi
    jmp .lbl
.qname_zero:
    mov edi, edx
.qname_done:
    mov byte [edi], 0
    inc edi
    mov word [edi + 0], 0x0100          ; QTYPE = A (1 BE)
    mov word [edi + 2], 0x0100          ; QCLASS = IN (1 BE)
    add edi, 4
    sub edi, dns_buf
    mov [dns_q_len], edi                ; save query len for retries

    ; 3 UDP retry attempts (700ms timeout per attempt)
    mov byte [dns_try_cnt], 0
    mov byte [dns_last_err], 4          ; default timeout
.retry_loop:
    mov eax, [net_dns_ip]
    mov bx, [dns_sport]
    mov dx, 53
    mov esi, dns_buf
    mov ecx, [dns_q_len]
    mov edi, net_dst_mac
    call udp_send

    mov ebp, [pit_ticks]
    add ebp, 70                         ; 700ms wait per attempt
.wait_dns:
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .dt
    mov esi, NET_RX_BUF
    call net_handle_arp_req
    call net_handle_icmp_req
    cmp ecx, 54                         ; min Eth(14)+IP(20)+UDP(8)+DNS(12)
    jb .wait_dns
    cmp word [esi + 12], 0x0008         ; IPv4
    jne .wait_dns
    cmp byte [esi + 23], 17             ; UDP
    jne .wait_dns
    mov eax, [esi + 30]                 ; IPv4 dst_ip
    cmp eax, [net_my_ip]
    jne .wait_dns
    lea edx, [esi + ecx]
    mov [dns_pkt_end], edx

    ; Variable IPv4 header length (IHL * 4)
    movzx eax, byte [esi + 14]
    and eax, 0x0F
    shl eax, 2
    lea esi, [esi + 14 + eax]           ; UDP header ptr
    lea eax, [esi + 20]
    cmp eax, [dns_pkt_end]
    ja .wait_dns
    cmp word [esi + 0], 0x3500          ; src port == 53 (BE)
    jne .wait_dns
    mov ax, [dns_sport]
    call htons
    cmp word [esi + 2], ax              ; dst port == dns_sport (BE)
    jne .wait_dns

    add esi, 8                          ; DNS header ptr
    mov ax, [dns_txid]
    cmp word [esi + 0], ax              ; TXID match
    jne .wait_dns
    test byte [esi + 2], 0x80           ; QR == 1 (response)?
    jz .wait_dns

    ; Check RCODE (byte esi+3 low nibble) & ANCOUNT (esi+6 BE)
    mov al, [esi + 3]
    and al, 0x0F
    mov [dns_last_rcode], al
    test al, al
    jnz .dto_rcode_fail
    movzx edx, word [esi + 6]
    xchg dl, dh                         ; ANCOUNT
    test edx, edx
    jz .dto_rcode_fail

    ; Save QDCOUNT (esi+4 BE) & skip 12B DNS header
    movzx ecx, word [esi + 4]
    xchg cl, ch
    lea esi, [esi + 12]
.skip_q_cnt:
    test ecx, ecx
    jz .ans_l
.skip_q:
    cmp esi, [dns_pkt_end]
    jae .wait_dns
    mov al, [esi]
    test al, al
    jz .skip_q_end
    mov ah, al
    and ah, 0xC0
    cmp ah, 0xC0
    je .skip_q_ptr
    movzx eax, al
    lea esi, [esi + eax + 1]
    jmp .skip_q
.skip_q_ptr:
    add esi, 2
    jmp .skip_q_f
.skip_q_end:
    inc esi
.skip_q_f:
    add esi, 4                          ; QTYPE + QCLASS
    dec ecx
    jmp .skip_q_cnt

    ; Walk answers for Type A (1) RDLEN=4
.ans_l:
    test edx, edx
    jz .dto_rcode_fail
.an_skip:
    cmp esi, [dns_pkt_end]
    jae .dto_rcode_fail
    mov al, [esi]
    test al, al
    jz .an_end1
    mov ah, al
    and ah, 0xC0
    cmp ah, 0xC0
    je .an_ptr
    movzx eax, al
    lea esi, [esi + eax + 1]
    jmp .an_skip
.an_ptr:
    add esi, 2
    jmp .an_fields
.an_end1:
    inc esi
.an_fields:
    lea eax, [esi + 10]
    cmp eax, [dns_pkt_end]
    ja .dto_rcode_fail
    mov ax, [esi + 0]                   ; TYPE
    movzx ecx, word [esi + 8]           ; RDLEN (BE)
    xchg cl, ch
    add esi, 10
    lea ebx, [esi + ecx]
    cmp ebx, [dns_pkt_end]
    ja .dto_rcode_fail
    cmp ax, 0x0100                      ; Type A (1 BE)?
    jne .an_next
    cmp ecx, 4
    jne .an_next
    mov eax, [esi]                      ; Resolved IPv4 (BE)!
    mov byte [dns_last_err], 0
    stc
    ret
.an_next:
    add esi, ecx
    dec edx
    jmp .ans_l

.dt:
    cmp [pit_ticks], ebp
    jb .dt_hlt
    inc byte [dns_try_cnt]
    cmp byte [dns_try_cnt], 3
    jb .retry_loop
    clc
    ret
.dt_hlt:
    call sched_yield
    hlt
    jmp .wait_dns

.dto_rcode_fail:
    mov byte [dns_last_err], 5
    clc
    ret

.err_nolink:
    mov byte [dns_last_err], 1
    jmp .dns_fail
.err_noip:
    mov byte [dns_last_err], 2
    jmp .dns_fail
.err_empty:
    mov byte [dns_last_err], 6
.dns_fail:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; ----------------------------------------------------------------------------
; Network Config & State
; ----------------------------------------------------------------------------
net_my_ip:          db 10, 0, 2, 15     ; QEMU SLIRP guest IP
net_gw_ip:          db 10, 0, 2, 2      ; QEMU SLIRP gateway
net_mask:           db 255, 255, 255, 0
net_dns_ip:         db 10, 0, 2, 3      ; QEMU SLIRP DNS
dhcp_ok:            db 0
dhcp_stage:         db 0
dhcp_attempt:       db 0
dhcp_lease_secs:    dd 3600
dhcp_acquired_sec:  dd 0
arp_retried:        db 0
tcp_syn_retried:    db 0
ping_err_code:      db 0
dns_saved_host:     dd 0
dns_saved_srv:      dd 0
dns_last_srv:       dd 0
dns_tmp_ip:         dd 0
dns_tmp_host:       dd 0
dns_pkt_end:        dd 0
dns_q_len:          dd 0
dns_cache_next:     dd 0
dns_txid:           dw 0x4831
dns_sport:          dw 53100
ip_id_seq:          dw 0x0100
dns_last_err:       db 0
dns_last_rcode:     db 0
dns_last_cached:    db 0
dns_try_cnt:        db 0
net_lan_arp_ip:     dd 0
net_lan_arp_mac:    times 6 db 0
net_lan_arp_valid:  db 0
dhcp_saved_ip:      dd 0
dhcp_offered_ip:    dd 0
dhcp_srv_ip:        dd 0
dhcp_off_mask:      dd 0
dhcp_off_gw:        dd 0
dhcp_off_dns:       dd 0
dhcp_srv_mac:       times 6 db 0
bcast_mac:          db 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF
udp_dst_ip:         dd 0
udp_src_p:          dw 0
udp_dst_p:          dw 0
udp_pay_ptr:        dd 0
udp_pay_len:        dd 0
net_tmp_ip:         dd 0
arp_query_ip:       dd 0
net_dst_mac:        db 0, 0, 0, 0, 0, 0
net_gw_mac:         db 0, 0, 0, 0, 0, 0
net_gw_mac_valid:   db 0

ping_dst_ip:        dd 0
ping_seq:           dw 0

tcp_dst_ip:         dd 0
tcp_dst_port:       dw 80
tcp_src_port:       dw 49152
tcp_ephem_port:     dw 49152
tcp_seq:            dd 0
tcp_ack:            dd 0
tcp_tmp_flags:      db 0
tcp_tmp_pay:        dd 0
tcp_tmp_len:        dd 0

http_host_ptr:      dd 0
http_path_ptr:      dd 0
http_idle_dl:       dd 0
html_raw_len:       dd 0
html_body_ptr:      dd HTML_BUF_ADDR
html_body_len:      dd 0
http_status_str:    times 44 db 0

tcp_rx_pos:         dd 0
tcp_rx_len:         dd 0
tcp_rx_to:          dd 0
tcp_eof:            db 0
tcp_poll_cnt:       dd 0
tcp_snd_ptr:        dd 0
tcp_snd_rem:        dd 0

http_req_ip:        dd 0
http_req_port:      dw 80
http_req_use_tls:   db 0
http_req_method:    dd 0
http_req_host:      dd 0
http_req_path:      dd 0
http_req_hdrs:      dd 0
http_req_body:      dd 0
http_req_body_len:  dd 0
http_req_timeout:   dd 600
http_status_code:   dd 0
http_is_chunked:    dd 0
http_raw_dst:       dd HTML_BUF_ADDR
http_body_dst:      dd HTML_BODY_BUF
http_max_len:       dd 0
http_last_body_len: dd 0
http_hdr_done:      db 0
http_hdr_off:       dd 0
http_clen:          dd -1

str_alias_local:    db "localhost", 0
str_alias_gw:       db "gateway", 0
str_http_m_get:     db "GET", 0
str_http_m_post:    db "POST", 0
str_http_m_put:     db "PUT", 0
str_http_m_patch:   db "PATCH", 0
str_http_m_del:     db "DELETE", 0
str_http_11_host:   db " HTTP/1.1", 13, 10, "Host: ", 0
str_http_11_ua:     db 13, 10, "User-Agent: Mozilla/5.0 (X11; Linux i686) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36", 13, 10, "Accept-Encoding: gzip, deflate, identity", 13, 10, "Accept-Language: en-US,en;q=0.9", 13, 10, "Connection: close", 13, 10, 0
str_http_clen:      db "Content-Length: ", 0
str_hdr_te_chunk:   db "transfer-encoding: chunked", 0
str_hdr_clen_ci:    db "content-length:", 0

str_err_nonic:      db "ERR: No active NIC/WiFi", 0
str_err_ssh_busy:   db "ERR: Close active SSH session first", 0
str_err_arp:        db "ERR: ARP timeout", 0
str_err_conn:       db "ERR: Connect failed", 0
str_err_tls_hs:     db "ERR: TLS 1.3 handshake failed", 0
str_err_tls_tx:     db "ERR: TLS 1.3 send failed", 0
str_err_empty:      db "ERR: Empty response", 0

; ============================================================================
; Multi-Socket TCP API (v0.20 — Sockets 1..7 at TCP_SOCK_TABLE = 0x00C52000)
; Socket 0 stays mapped to legacy tcp_* globals / TCP_RX_BUF.
; ============================================================================
TCP_MAX_SOCKS       equ 8
TCB_SZ              equ 64
TCB_STATE           equ 0               ; db (0=closed, 1=open)
TCB_EOF             equ 1               ; db
TCB_DST_PORT        equ 2               ; dw
TCB_SRC_PORT        equ 4               ; dw
TCB_DST_IP          equ 8               ; dd
TCB_SEQ             equ 12              ; dd
TCB_ACK             equ 16              ; dd
TCB_RX_BUF          equ 20              ; dd (64 KB from vmm_kalloc)
TCB_RX_POS          equ 24              ; dd
TCB_RX_LEN          equ 28              ; dd
TCB_LAST_TICK       equ 32              ; dd

; Helper: EAX = fd (1..7) -> ESI = TCB ptr (CF=1 valid)
ms_get_tcb:
    cmp eax, 1
    jb .bad
    cmp eax, TCP_MAX_SOCKS
    jae .bad
    imul esi, eax, TCB_SZ
    add esi, TCP_SOCK_TABLE
    stc
    ret
.bad:
    xor esi, esi
    clc
    ret

; Send raw TCP packet for multi-socket TCB ESI: BL=flags, EDI=payload, ECX=len
ms_send_pkt:
    pushad
    mov [ms_sp_tcb], esi
    mov [ms_sp_flags], bl
    mov [ms_sp_data], edi
    mov [ms_sp_len], ecx
    ; Reuse existing tcp_send_pkt by swapping active globals temporarily
    push dword [tcp_dst_ip]
    push word  [tcp_dst_port]
    push word  [tcp_src_port]
    push dword [tcp_seq]
    push dword [tcp_ack]
    mov eax, [esi + TCB_DST_IP]
    mov [tcp_dst_ip], eax
    mov ax, [esi + TCB_DST_PORT]
    mov [tcp_dst_port], ax
    mov ax, [esi + TCB_SRC_PORT]
    mov [tcp_src_port], ax
    mov eax, [esi + TCB_SEQ]
    mov [tcp_seq], eax
    mov eax, [esi + TCB_ACK]
    mov [tcp_ack], eax
    mov bl, [ms_sp_flags]
    mov esi, [ms_sp_data]
    mov ecx, [ms_sp_len]
    call tcp_send_pkt
    pop dword [tcp_ack]
    pop dword [tcp_seq]
    pop word  [tcp_src_port]
    pop word  [tcp_dst_port]
    pop dword [tcp_dst_ip]
    popad
    ret

; tcp_sock_connect: EAX = dst_ip_be, BX = dst_port_ho -> CF=1, EAX = fd (1..7)
tcp_sock_connect:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp
    mov [ms_c_ip], eax
    mov [ms_c_port], bx

    call net_has_link
    jnc .fail

    ; Find free socket slot (1..7)
    mov ecx, 1
.find:
    cmp ecx, TCP_MAX_SOCKS
    jae .fail
    imul edi, ecx, TCB_SZ
    add edi, TCP_SOCK_TABLE
    cmp byte [edi + TCB_STATE], 0
    je .got
    inc ecx
    jmp .find
.got:
    mov [ms_c_fd], ecx
    mov [ms_c_tcb], edi

    ; Allocate 64 KB RX buffer dynamically from KVMM
    mov eax, 65536
    call vmm_kalloc
    jnc .fail
    mov edi, [ms_c_tcb]
    mov [edi + TCB_RX_BUF], eax
    mov dword [edi + TCB_RX_POS], 0
    mov dword [edi + TCB_RX_LEN], 0
    mov byte [edi + TCB_EOF], 0
    mov eax, [ms_c_ip]
    mov [edi + TCB_DST_IP], eax
    mov ax, [ms_c_port]
    mov [edi + TCB_DST_PORT], ax

    ; ARP resolve peer
    mov eax, [ms_c_ip]
    call net_arp_resolve
    jnc .fail_free

    ; Pick ephemeral source port
    inc word [tcp_ephem_port]
    mov ax, [tcp_ephem_port]
    cmp ax, 49152
    jae .ep_ok
    mov ax, 49152
    mov [tcp_ephem_port], ax
.ep_ok:
    mov [edi + TCB_SRC_PORT], ax
    mov eax, [pit_ticks]
    shl eax, 16
    xor eax, 0x44332211
    add eax, [ms_c_fd]
    mov [edi + TCB_SEQ], eax
    mov dword [edi + TCB_ACK], 0

    ; Send SYN
    mov esi, edi
    mov bl, 0x02
    xor edi, edi
    xor ecx, ecx
    call ms_send_pkt
    mov esi, [ms_c_tcb]
    inc dword [esi + TCB_SEQ]

    ; Wait for SYN|ACK (up to 4s)
    mov ebp, [pit_ticks]
    add ebp, 400
.w_sa:
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .sa_idle
    mov esi, NET_RX_BUF
    call net_handle_arp_req
    cmp word [esi + 12], 0x0008
    jne .w_sa
    cmp byte [esi + 23], 6
    jne .w_sa
    movzx eax, byte [esi + 14]
    and eax, 0x0F
    shl eax, 2
    lea ebx, [esi + 14 + eax]
    mov esi, [ms_c_tcb]
    mov ax, [esi + TCB_SRC_PORT]
    call htons
    cmp word [ebx + 2], ax
    jne .w_sa
    mov al, [ebx + 13]
    test al, 0x04
    jnz .fail_free
    and al, 0x12
    cmp al, 0x12
    jne .w_sa
    mov eax, [ebx + 4]
    bswap eax
    inc eax
    mov [esi + TCB_ACK], eax
    mov byte [esi + TCB_STATE], 1
    mov eax, [pit_ticks]
    mov [esi + TCB_LAST_TICK], eax
    mov bl, 0x10
    xor edi, edi
    xor ecx, ecx
    call ms_send_pkt

    mov eax, [ms_c_fd]
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret

.sa_idle:
    cmp [pit_ticks], ebp
    jae .fail_free
    call sched_yield
    hlt
    jmp .w_sa

.fail_free:
    mov edi, [ms_c_tcb]
    mov eax, [edi + TCB_RX_BUF]
    mov ecx, 65536
    call vmm_kfree
    mov dword [edi + TCB_RX_BUF], 0
    mov byte [edi + TCB_STATE], 0
.fail:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    xor eax, eax
    clc
    ret

; ms_poll_rx: polls incoming frames for socket TCB ESI
ms_poll_rx:
    pushad
    mov [ms_pr_tcb], esi
    mov dword [ms_pr_cnt], 0
.pl:
    cmp dword [ms_pr_cnt], 32
    jae .done
    mov edi, NET_RX_BUF
    call net_rx_frame
    test ecx, ecx
    jz .done
    inc dword [ms_pr_cnt]
    mov esi, NET_RX_BUF
    call net_handle_arp_req
    call net_handle_icmp_req
    cmp ecx, 34
    jb .pl
    cmp word [esi + 12], 0x0008
    jne .pl
    cmp byte [esi + 23], 6
    jne .pl
    mov ebp, [ms_pr_tcb]
    mov eax, [ebp + TCB_DST_IP]
    cmp [esi + 26], eax
    jne .pl
    movzx eax, byte [esi + 14]
    and eax, 0x0F
    shl eax, 2
    mov edx, eax                        ; ip_hdr_len
    movzx ebx, word [esi + 16]
    xchg bl, bh                         ; ip_tot_len
    lea edi, [esi + 14 + edx]           ; TCP hdr ptr
    mov ax, [ebp + TCB_SRC_PORT]
    call htons
    cmp word [edi + 2], ax
    jne .pl
    movzx eax, byte [edi + 12]
    shr eax, 4
    shl eax, 2                          ; tcp_hdr_len
    sub ebx, edx
    sub ebx, eax                        ; payload_len
    jle .chk_f
    mov edx, [edi + 4]
    bswap edx
    cmp edx, [ebp + TCB_ACK]
    jne .ack_only
    mov edx, [ebp + TCB_RX_LEN]
    lea ecx, [edx + ebx]
    cmp ecx, 65536
    ja .ack_only
    push esi
    push edi
    lea esi, [edi + eax]
    mov edi, [ebp + TCB_RX_BUF]
    add edi, edx
    mov ecx, ebx
    rep movsb
    pop edi
    pop esi
    add [ebp + TCB_RX_LEN], ebx
    add [ebp + TCB_ACK], ebx
.ack_only:
    mov dl, [edi + 13]
    push edx
    mov esi, ebp
    mov bl, 0x10
    xor edi, edi
    xor ecx, ecx
    call ms_send_pkt
    pop edx
    jmp .chk_fr
.chk_f:
    mov dl, [edi + 13]
.chk_fr:
    test dl, 0x01                       ; FIN
    jz .chk_rst
    cmp byte [ebp + TCB_EOF], 1
    je .pl
    inc dword [ebp + TCB_ACK]
    mov esi, ebp
    mov bl, 0x11
    xor edi, edi
    xor ecx, ecx
    call ms_send_pkt
    mov byte [ebp + TCB_EOF], 1
    jmp .pl
.chk_rst:
    test dl, 0x04                       ; RST
    jz .pl
    mov byte [ebp + TCB_EOF], 1
    jmp .pl
.done:
    popad
    ret

; tcp_sock_send: EAX=fd, ESI=buf, ECX=len -> CF=1, EAX=bytes_sent
tcp_sock_send:
    push ebx
    push edx
    push esi
    push edi
    push ebp
    mov [ms_s_ptr], esi
    mov [ms_s_rem], ecx
    mov [ms_s_tot], ecx
    call ms_get_tcb
    jnc .err
    cmp byte [esi + TCB_STATE], 1
    jne .err
    mov ebp, esi
.sl:
    mov ecx, [ms_s_rem]
    test ecx, ecx
    jz .ok
    cmp ecx, TCP_MSS
    jbe .s1
    mov ecx, TCP_MSS
.s1:
    mov esi, ebp
    mov bl, 0x18
    mov edi, [ms_s_ptr]
    call ms_send_pkt
    add [ebp + TCB_SEQ], ecx
    add [ms_s_ptr], ecx
    sub [ms_s_rem], ecx
    mov esi, ebp
    call ms_poll_rx
    jmp .sl
.ok:
    mov eax, [ms_s_tot]
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ebx
    stc
    ret
.err:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ebx
    mov eax, -1
    clc
    ret

; tcp_sock_recv: EAX=fd, EDI=buf, ECX=max_len, EDX=timeout_ms -> EAX=bytes (0 EOF, -1 err)
tcp_sock_recv:
    push ebx
    push esi
    push edi
    push ebp
    mov [ms_r_dst], edi
    mov [ms_r_max], ecx
    call ms_get_tcb
    jnc .err
    cmp byte [esi + TCB_STATE], 1
    jne .err
    mov ebp, esi
    ; Convert timeout_ms to PIT ticks (10 ms/tick)
    mov eax, edx
    xor edx, edx
    mov ebx, 10
    div ebx
    test eax, eax
    jnz .to_ok
    inc eax
.to_ok:
    add eax, [pit_ticks]
    mov [ms_r_end], eax
.rl:
    mov esi, ebp
    call ms_poll_rx
    mov eax, [ebp + TCB_RX_LEN]
    sub eax, [ebp + TCB_RX_POS]
    test eax, eax
    jnz .copy
    cmp byte [ebp + TCB_EOF], 1
    je .eof
    mov eax, [pit_ticks]
    cmp eax, [ms_r_end]
    jae .eof
    call sched_yield
    hlt
    jmp .rl
.copy:
    cmp eax, [ms_r_max]
    jbe .c_ok
    mov eax, [ms_r_max]
.c_ok:
    push eax
    mov esi, [ebp + TCB_RX_BUF]
    add esi, [ebp + TCB_RX_POS]
    mov edi, [ms_r_dst]
    mov ecx, eax
    rep movsb
    pop eax
    add [ebp + TCB_RX_POS], eax
    ; Reset buffer cursors if fully drained
    mov ecx, [ebp + TCB_RX_POS]
    cmp ecx, [ebp + TCB_RX_LEN]
    jne .ret
    mov dword [ebp + TCB_RX_POS], 0
    mov dword [ebp + TCB_RX_LEN], 0
.ret:
    pop ebp
    pop edi
    pop esi
    pop ebx
    ret
.eof:
    xor eax, eax
    jmp .ret
.err:
    mov eax, -1
    jmp .ret

; tcp_sock_close: EAX = fd (1..7)
tcp_sock_close:
    pushad
    call ms_get_tcb
    jnc .d
    cmp byte [esi + TCB_STATE], 0
    je .d
    cmp byte [esi + TCB_EOF], 1
    je .free
    mov bl, 0x11                        ; FIN|ACK
    xor edi, edi
    xor ecx, ecx
    call ms_send_pkt
.free:
    mov eax, [esi + TCB_RX_BUF]
    test eax, eax
    jz .clr
    mov ecx, 65536
    call vmm_kfree
    mov dword [esi + TCB_RX_BUF], 0
.clr:
    mov byte [esi + TCB_STATE], 0
    mov byte [esi + TCB_EOF], 1
.d:
    popad
    ret

; ============================================================================
; net_http_request_v2: ESI = HackHttpReq*, EDI = HackHttpResp* -> EAX = body_len or -1
; ============================================================================
net_http_request_v2:
    pushad
    mov [hr2_req], esi
    mov [hr2_resp], edi
    mov dword [edi + 0], 0              ; resp->status
    mov dword [edi + 12], 0             ; resp->body_len
    mov byte [edi + 16], 0              ; resp->content_type[0]
    mov byte [edi + 80], 0              ; resp->location[0]
    mov dword [edi + 344], 0            ; resp->resp_headers_len

    mov eax, [esi + 4]                  ; req->url
    test eax, eax
    jz .err
    mov esi, eax
    mov edi, PKW_URL
    mov ecx, 511
    call sys_copy_bounded

    ; Optional progress toast unless HTTP_F_NO_PROGRESS (bit 1)
    mov esi, [hr2_req]
    test dword [esi + 20], 2
    jnz .no_pb
    mov esi, str_hr2_prog
    mov edi, PKW_URL
    xor eax, eax
    call ui_progress_begin
.no_pb:
    mov dword [hr2_hops], 0

.loop:
    call pkg_parse_url
    jnc .err_p
    mov esi, PKW_HOST
    call net_parse_ipv4
    jc .ip_ok
    call net_dns_resolve
    jnc .err_p
.ip_ok:
    mov [http_req_ip], eax

    ; Dynamic raw staging buffer (1 MB via vmm_kalloc)
    mov eax, 0x00100000
    call vmm_kalloc
    jnc .err_p
    mov [hr2_raw], eax

    mov [http_raw_dst], eax
    mov edi, [hr2_resp]
    mov eax, [edi + 4]                  ; resp->body_buf
    mov [http_body_dst], eax
    mov eax, [edi + 8]                  ; resp->body_cap
    mov [http_max_len], eax

    mov esi, [hr2_req]
    mov eax, [esi + 0]                  ; req->method
    test eax, eax
    jnz .m_ok
    mov eax, str_http_m_get
.m_ok:
    mov [http_req_method], eax
    mov dword [http_req_host], PKW_HOST
    mov dword [http_req_path], PKW_PATH
    mov eax, [esi + 8]                  ; req->req_headers
    mov [http_req_hdrs], eax
    mov eax, [esi + 12]                 ; req->req_body
    mov [http_req_body], eax
    mov eax, [esi + 16]                 ; req->req_body_len
    mov [http_req_body_len], eax
    mov dword [http_req_timeout], 800
    call net_http_request
    jnc .free_err

    mov edi, [hr2_resp]
    mov eax, [http_status_code]
    mov [edi + 0], eax                  ; resp->status
    mov ecx, [http_last_body_len]
    mov [edi + 12], ecx                 ; resp->body_len
    mov byte [edi + 16], 0              ; clear per-hop content_type
    mov byte [edi + 80], 0              ; clear per-hop location
    mov dword [edi + 344], 0            ; clear per-hop resp_headers_len

    ; Locate end of HTTP headers (\r\n\r\n or \n\n) inside [hr2_raw]
    mov esi, [hr2_raw]
    mov ecx, [html_raw_len]
    cmp ecx, 16384
    jbe .hlen_ok
    mov ecx, 16384
.hlen_ok:
    lea ebx, [esi + ecx]                ; ebx = header scan limit
.find_he:
    cmp esi, ebx
    jae .got_he
    cmp dword [esi], 0x0A0D0A0D
    je .got_he
    cmp word [esi], 0x0A0A
    je .got_he
    inc esi
    jmp .find_he
.got_he:
    mov edx, esi
    sub edx, [hr2_raw]                  ; edx = hdr_len
    mov [hr2_hdr_len], edx

    ; Copy raw headers to resp->resp_headers_buf if requested
    mov edi, [hr2_resp]
    mov eax, [edi + 336]                ; resp->resp_headers_buf
    test eax, eax
    jz .hdr_parse
    mov ecx, [edi + 340]                ; resp->resp_headers_cap
    cmp ecx, 2
    jb .hdr_parse
    dec ecx
    cmp edx, ecx
    jbe .hcp_len
    mov edx, ecx
.hcp_len:
    mov [edi + 344], edx                ; resp->resp_headers_len
    mov esi, [hr2_raw]
    mov edi, eax
    mov ecx, edx
    rep movsb
    mov byte [edi], 0

.hdr_parse:
    ; Scan each header line in [hr2_raw]..[hr2_raw]+[hr2_hdr_len]
    mov esi, [hr2_raw]
    mov ebx, esi
    add ebx, [hr2_hdr_len]
.hp_ln:
    cmp esi, ebx
    jae .hp_done
    cmp byte [esi], 10
    jne .hp_nx
    inc esi
    cmp esi, ebx
    jae .hp_done
    ; Match Content-Type:
    push esi
    mov edi, str_hr2_ct
    call net_prefix_ci
    pop esi
    jnc .hp_chk_loc
    add esi, 13
.hp_ct_sp:
    cmp esi, ebx
    jae .hp_done
    cmp byte [esi], ' '
    je .hp_ct_sk
    cmp byte [esi], 9
    jne .hp_ct_cp
.hp_ct_sk:
    inc esi
    jmp .hp_ct_sp
.hp_ct_cp:
    mov edi, [hr2_resp]
    add edi, 16                         ; resp->content_type
    mov ecx, 63
.hp_ct_l:
    cmp esi, ebx
    jae .hp_ct_e
    lodsb
    cmp al, 13
    je .hp_ct_e
    cmp al, 10
    je .hp_ct_e
    test al, al
    jz .hp_ct_e
    mov [edi], al
    inc edi
    dec ecx
    jnz .hp_ct_l
.hp_ct_e:
    mov byte [edi], 0
    jmp .hp_ln

.hp_chk_loc:
    push esi
    mov edi, str_hr2_loc
    call net_prefix_ci
    pop esi
    jnc .hp_ln
    add esi, 9
.hp_lc_sp:
    cmp esi, ebx
    jae .hp_done
    cmp byte [esi], ' '
    je .hp_lc_sk
    cmp byte [esi], 9
    jne .hp_lc_cp
.hp_lc_sk:
    inc esi
    jmp .hp_lc_sp
.hp_lc_cp:
    mov edi, [hr2_resp]
    add edi, 80                         ; resp->location
    mov ecx, 255
.hp_lc_l:
    cmp esi, ebx
    jae .hp_lc_e
    lodsb
    cmp al, 13
    je .hp_lc_e
    cmp al, 10
    je .hp_lc_e
    test al, al
    jz .hp_lc_e
    mov [edi], al
    inc edi
    dec ecx
    jnz .hp_lc_l
.hp_lc_e:
    mov byte [edi], 0
    jmp .hp_ln

.hp_nx:
    inc esi
    jmp .hp_ln
.hp_done:

    ; Follow redirects unless HTTP_F_NO_REDIRECT (bit 0)
    mov edi, [hr2_resp]
    mov eax, [edi + 0]                  ; resp->status
    mov esi, [hr2_req]
    test dword [esi + 20], 1
    jnz .chk_gzip
    cmp dword [hr2_hops], 4
    jae .chk_gzip
    cmp eax, 301
    je .redir
    cmp eax, 302
    je .redir
    cmp eax, 303
    je .redir
    cmp eax, 307
    je .redir
    cmp eax, 308
    je .redir

.chk_gzip:
    ; Auto-decompress gzip body (0x1F 0x8B) using [hr2_raw] as scratch
    mov edi, [hr2_resp]
    mov ecx, [edi + 12]                 ; resp->body_len
    cmp ecx, 18
    jb .done_free
    mov esi, [edi + 4]                  ; resp->body_buf
    test esi, esi
    jz .done_free
    cmp word [esi], 0x8B1F
    jne .done_free
    mov edi, [hr2_raw]
    mov edx, 0x000FFFFF
    call img_gunzip
    jnc .done_free
    ; Clamp EAX to resp->body_cap and copy back into resp->body_buf
    mov ebx, [hr2_resp]
    mov ecx, [ebx + 8]                  ; resp->body_cap
    cmp eax, ecx
    jbe .gz_fit
    mov eax, ecx
.gz_fit:
    mov [ebx + 12], eax                 ; resp->body_len
    push eax
    mov esi, [hr2_raw]
    mov edi, [ebx + 4]                  ; resp->body_buf
    mov ecx, eax
    rep movsb
    pop eax
    cmp eax, [ebx + 8]
    jae .done_free
    mov byte [edi], 0

.done_free:
    mov eax, [hr2_raw]
    mov ecx, 0x00100000
    call vmm_kfree

    mov edi, [hr2_resp]
    mov eax, [edi + 12]                 ; return resp->body_len
    push eax
    mov esi, [hr2_req]
    test dword [esi + 20], 2
    jnz .ret_ok
    call ui_progress_end
.ret_ok:
    pop eax
    mov [esp + 28], eax
    popad
    ret

.redir:
    ; Resolve resp->location ([hr2_resp]+80) into PKW_URL
    mov esi, [hr2_resp]
    add esi, 80
    cmp byte [esi], 0
    je .chk_gzip
    cmp dword [esi], "http"
    je .r_abs
    cmp word [esi], "//"
    je .r_proto
    cmp byte [esi], '/'
    jne .chk_gzip
    ; Root-relative /path -> scheme://host + path
    mov edi, PKW_URL
    mov ebp, PKW_URL + 510
    push esi
    mov esi, str_pkg_http_p
    cmp byte [http_req_use_tls], 1
    jne .r_sc
    mov esi, str_pkg_https_p
.r_sc:
    call sys_append_bounded
    mov esi, PKW_HOST
    call sys_append_bounded
    pop esi
    call sys_append_bounded
    mov byte [edi], 0
    jmp .r_go
.r_proto:
    mov edi, PKW_URL
    mov ebp, PKW_URL + 510
    push esi
    mov esi, str_hr2_http
    cmp byte [http_req_use_tls], 1
    jne .rp_sc
    mov esi, str_hr2_https
.rp_sc:
    call sys_append_bounded
    pop esi
    call sys_append_bounded
    mov byte [edi], 0
    jmp .r_go
.r_abs:
    mov edi, PKW_URL
    mov ecx, 511
    call sys_copy_bounded
.r_go:
    mov eax, [hr2_raw]
    mov ecx, 0x00100000
    call vmm_kfree
    inc dword [hr2_hops]
    jmp .loop

.free_err:
    mov eax, [hr2_raw]
    mov ecx, 0x00100000
    call vmm_kfree
.err_p:
    mov esi, [hr2_req]
    test dword [esi + 20], 2
    jnz .err
    call ui_progress_end
.err:
    mov dword [esp + 28], -1
    popad
    ret

ms_sp_tcb:      dd 0
ms_sp_flags:    db 0
ms_sp_data:     dd 0
ms_sp_len:      dd 0
ms_c_ip:        dd 0
ms_c_port:      dw 0
ms_c_fd:        dd 0
ms_c_tcb:       dd 0
ms_pr_tcb:      dd 0
ms_pr_cnt:      dd 0
ms_s_ptr:       dd 0
ms_s_rem:       dd 0
ms_s_tot:       dd 0
ms_r_dst:       dd 0
ms_r_max:       dd 0
ms_r_end:       dd 0
hr2_req:        dd 0
hr2_resp:       dd 0
hr2_raw:        dd 0
hr2_hops:       dd 0
hr2_hdr_len:    dd 0
str_hr2_prog:   db "Fetching URL...", 0
str_hr2_ct:     db "content-type:", 0
str_hr2_loc:    db "location:", 0
str_hr2_http:   db "http:", 0
str_hr2_https:  db "https:", 0
