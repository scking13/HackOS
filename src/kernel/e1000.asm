; ============================================================================
; HackOS Kernel - Intel e1000 (8086:100E) Polling NIC Driver (v0.3)
; ============================================================================
; DMA Layout at NET_DMA_ADDR (0x00620000):
;   0x00620000 - 0x006200FF : 16 RX descriptors (16 bytes each)
;   0x00620400 - 0x0062047F :  8 TX descriptors (16 bytes each)
;   0x00621000 - 0x00628FFF : 16 RX buffers (2048 bytes each)
;   0x00629000 - 0x0062CFFF :  8 TX buffers (2048 bytes each)
; ============================================================================

E1000_RX_DESC   equ 0x00620000
E1000_TX_DESC   equ 0x00620400
E1000_RX_BUFS   equ 0x00621000
E1000_TX_BUFS   equ 0x00629000

E1000_NUM_RX    equ 16
E1000_NUM_TX    equ 8

; MMIO Register Offsets
E1000_CTRL      equ 0x0000
E1000_STATUS    equ 0x0008
E1000_IMC       equ 0x00D8
E1000_RCTL      equ 0x0100
E1000_TCTL      equ 0x0400
E1000_TIPG      equ 0x0410
E1000_RDBAL     equ 0x2800
E1000_RDBAH     equ 0x2804
E1000_RDLEN     equ 0x2808
E1000_RDH       equ 0x2810
E1000_RDT       equ 0x2818
E1000_TDBAL     equ 0x3800
E1000_TDBAH     equ 0x3804
E1000_TDLEN     equ 0x3808
E1000_TDH       equ 0x3810
E1000_TDT       equ 0x3818
E1000_MTA       equ 0x5200
E1000_RAL0      equ 0x5400
E1000_RAH0      equ 0x5404

e1000_init:
    pushad
    mov byte [nic_present], 0
    mov dword [e1000_mmio], 0
    mov dword [nic_tx_cnt], 0
    mov dword [nic_rx_cnt], 0
    mov dword [e1000_rx_cur], 0
    mov dword [e1000_tx_cur], 0

    ; Search PCI table for Intel e1000 (8086:100E / 100F / 10D3)
    mov ecx, [pci_count]
    test ecx, ecx
    jz .done
    mov edi, PCI_TABLE_ADDR
.scan:
    cmp word [edi + PE_VENDOR], 0x8086
    jne .next
    mov ax, [edi + PE_DEVICE]
    cmp ax, 0x100E
    je .found
    cmp ax, 0x100F
    je .found
    cmp ax, 0x10D3
    je .found
.next:
    add edi, PCI_ENTRY_SZ
    dec ecx
    jnz .scan
    jmp .done

.found:
    ; Enable PCI Memory Space + Bus Master
    mov bl, [edi + PE_BUS]
    mov bh, [edi + PE_SLOT]
    mov cl, [edi + PE_FUNC]
    call pci_enable_mem_bm

    mov esi, [edi + PE_BAR0]
    and esi, 0xFFFFFFF0
    test esi, esi
    jz .done
    mov [e1000_mmio], esi

    ; 1. Software Reset
    mov dword [esi + E1000_CTRL], 0x04000000
    mov ecx, 100000
.dly:
    out 0x80, al
    dec ecx
    jnz .dly

    ; 2. Set Link Up (SLU = bit 6) & disable all NIC interrupts
    mov dword [esi + E1000_CTRL], 0x00000040
    mov dword [esi + E1000_IMC], 0xFFFFFFFF

    ; 3. Read MAC from RAL0 / RAH0 (fallback 52:54:00:12:34:56 if zero)
    mov eax, [esi + E1000_RAL0]
    mov ebx, [esi + E1000_RAH0]
    test eax, eax
    jnz .mac_ok
    test bx, bx
    jnz .mac_ok
    mov eax, 0x12005452                 ; 52:54:00:12
    mov ebx, 0x80005634                 ; 34:56 | AV
    mov [esi + E1000_RAL0], eax
    mov [esi + E1000_RAH0], ebx
.mac_ok:
    mov [nic_mac + 0], al
    shr eax, 8
    mov [nic_mac + 1], al
    shr eax, 8
    mov [nic_mac + 2], al
    shr eax, 8
    mov [nic_mac + 3], al
    mov [nic_mac + 4], bl
    mov [nic_mac + 5], bh

    ; 4. Clear Multicast Table Array (128 dwords)
    lea edi, [esi + E1000_MTA]
    xor eax, eax
    mov ecx, 128
    rep stosd

    ; 5. Setup 16 RX Descriptors
    mov edi, E1000_RX_DESC
    mov ebx, E1000_RX_BUFS
    mov ecx, E1000_NUM_RX
.rx_init:
    mov [edi + 0], ebx                  ; buffer addr low
    mov dword [edi + 4], 0              ; buffer addr high
    mov dword [edi + 8], 0
    mov dword [edi + 12], 0
    add edi, 16
    add ebx, 2048
    dec ecx
    jnz .rx_init

    mov dword [esi + E1000_RDBAL], E1000_RX_DESC
    mov dword [esi + E1000_RDBAH], 0
    mov dword [esi + E1000_RDLEN], E1000_NUM_RX * 16
    mov dword [esi + E1000_RDH], 0
    mov dword [esi + E1000_RDT], E1000_NUM_RX - 1
    ; RCTL: EN(2)|UPE(8)|MPE(10)|BAM(8000)|BSIZE=2048(0)|SECRC(04000000) (SBP=0 drops bad frames)
    mov dword [esi + E1000_RCTL], 0x0400801A

    ; 6. Setup 8 TX Descriptors
    mov edi, E1000_TX_DESC
    mov ebx, E1000_TX_BUFS
    mov ecx, E1000_NUM_TX
.tx_init:
    mov [edi + 0], ebx
    mov dword [edi + 4], 0
    mov dword [edi + 8], 0
    mov dword [edi + 12], 0
    add edi, 16
    add ebx, 2048
    dec ecx
    jnz .tx_init

    mov dword [esi + E1000_TDBAL], E1000_TX_DESC
    mov dword [esi + E1000_TDBAH], 0
    mov dword [esi + E1000_TDLEN], E1000_NUM_TX * 16
    mov dword [esi + E1000_TDH], 0
    mov dword [esi + E1000_TDT], 0
    ; TCTL: EN|PSP|CT=0x0F|COLD=0x40|RTLC
    mov dword [esi + E1000_TCTL], 0x010400FA
    mov dword [esi + E1000_TIPG], 0x0060200A

    mov byte [nic_present], 1

.done:
    popad
    ret

; ----------------------------------------------------------------------------
; nic_send: transmit raw Ethernet frame
; Input: ESI = frame buffer, ECX = frame length (bytes, max 1518)
; ----------------------------------------------------------------------------
nic_send:
    pushad
    cmp byte [nic_present], 1
    jne .done
    cmp ecx, 1518
    ja .done

    mov ebx, [e1000_tx_cur]
    mov edi, ebx
    shl edi, 11                         ; * 2048
    add edi, E1000_TX_BUFS

    push ecx
    rep movsb
    pop ecx

    ; Descriptor pointer
    mov edx, ebx
    shl edx, 4                          ; * 16
    add edx, E1000_TX_DESC
    mov word [edx + 8], cx              ; length
    mov byte [edx + 10], 0              ; cso
    mov byte [edx + 11], 0x0B           ; cmd: EOP(1)|IFCS(2)|RS(8)
    mov dword [edx + 12], 0             ; status = 0

    ; Advance TDT
    inc ebx
    and ebx, E1000_NUM_TX - 1
    mov [e1000_tx_cur], ebx
    mov esi, [e1000_mmio]
    mov [esi + E1000_TDT], ebx

    ; Bounded wait for DD (Descriptor Done, bit 0 of status byte +12)
    mov ecx, 200000
.wait_dd:
    test byte [edx + 12], 1
    jnz .sent
    dec ecx
    jnz .wait_dd
.sent:
    inc dword [nic_tx_cnt]
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; nic_recv: non-blocking receive of next Ethernet frame
; Input:  EDI = destination buffer (at least 1600 bytes)
; Output: ECX = frame length (0 if no frame available)
; ----------------------------------------------------------------------------
nic_recv:
    push eax
    push ebx
    push edx
    push esi
    push edi

    xor ecx, ecx
    cmp byte [nic_present], 1
    jne .done

    mov ebx, [e1000_rx_cur]
    mov edx, ebx
    shl edx, 4
    add edx, E1000_RX_DESC

    test byte [edx + 12], 1             ; DD bit set?
    jz .done

    movzx ecx, word [edx + 8]           ; frame length
    cmp ecx, 1600
    jbe .len_ok
    mov ecx, 1600
.len_ok:
    mov esi, ebx
    shl esi, 11
    add esi, E1000_RX_BUFS
    push ecx
    rep movsb
    pop ecx

    ; Return descriptor to hardware
    mov byte [edx + 12], 0
    mov esi, [e1000_mmio]
    mov [esi + E1000_RDT], ebx

    inc ebx
    and ebx, E1000_NUM_RX - 1
    mov [e1000_rx_cur], ebx
    inc dword [nic_rx_cnt]

.done:
    pop edi
    pop esi
    pop edx
    pop ebx
    pop eax
    ret

; Data
nic_present:    db 0
e1000_mmio:     dd 0
e1000_rx_cur:   dd 0
e1000_tx_cur:   dd 0
nic_tx_cnt:     dd 0
nic_rx_cnt:     dd 0
nic_mac:        db 0, 0, 0, 0, 0, 0
