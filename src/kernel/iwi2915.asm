; ============================================================================
; HackOS Kernel - Intel PRO/Wireless 2915ABG / 2200BG Driver (v0.4)
; ============================================================================
; Follows OpenBSD if_iwi.c / if_iwireg.h register layout & sequences:
;   - Supports 8086:4220 (2200BG), 8086:4223/4224 (2915ABG)
;   - Fixes RF-Kill detection to IWI_CSR_IO (0x0030) bit 16
;   - 3-stage firmware upload (boot -> ucode -> rings -> main) from IWI_FW_DMA
;   - Dual-band 2.4GHz + 5GHz scan -> RSN IE -> Associate -> 4-Way WPA2-PSK
;   - Software AES-128-CCMP data frame encrypt/decrypt bridged to net.asm
; ============================================================================

; CSR Register Offsets
IWI_CSR_INTR            equ 0x0008
IWI_CSR_INTR_MASK       equ 0x000C
IWI_CSR_INDIRECT_ADDR   equ 0x0010
IWI_CSR_INDIRECT_DATA   equ 0x0014
IWI_CSR_AUTOINC_ADDR    equ 0x0018
IWI_CSR_AUTOINC_DATA    equ 0x001C
IWI_CSR_RST             equ 0x0020
IWI_CSR_CTL             equ 0x0024
IWI_CSR_IO              equ 0x0030
IWI_CSR_CMD_BASE        equ 0x0200
IWI_CSR_CMD_SIZE        equ 0x0204
IWI_CSR_TX0_BASE        equ 0x0208
IWI_CSR_TX0_SIZE        equ 0x020C
IWI_CSR_TX1_BASE        equ 0x0210
IWI_CSR_TX1_SIZE        equ 0x0214
IWI_CSR_TX2_BASE        equ 0x0218
IWI_CSR_TX2_SIZE        equ 0x021C
IWI_CSR_TX3_BASE        equ 0x0220
IWI_CSR_TX3_SIZE        equ 0x0224
IWI_CSR_CMD_RIDX        equ 0x0280
IWI_CSR_TX0_RIDX        equ 0x0284
IWI_CSR_RX_RIDX         equ 0x02A0
IWI_CSR_RX_BASE         equ 0x0500
IWI_CSR_CMD_WIDX        equ 0x0F80
IWI_CSR_TX0_WIDX        equ 0x0F84
IWI_CSR_TX1_WIDX        equ 0x0F88
IWI_CSR_TX2_WIDX        equ 0x0F8C
IWI_CSR_TX3_WIDX        equ 0x0F90
IWI_CSR_RX_WIDX         equ 0x0FA0
IWI_CSR_READ_INT        equ 0x0FF4

; Interrupt & Reset flags
IWI_INTR_RX_DONE        equ 0x00000002
IWI_INTR_CMD_DONE       equ 0x00000800
IWI_INTR_TX1_DONE       equ 0x00001000
IWI_INTR_FW_INITED      equ 0x01000000
IWI_INTR_RADIO_OFF      equ 0x04000000
IWI_INTR_FATAL_ERROR    equ 0x40000000

IWI_RST_PRINCETON       equ 0x00000001
IWI_RST_SW_RESET        equ 0x00000080
IWI_RST_MASTER_DISABLED equ 0x00000100
IWI_RST_STOP_MASTER     equ 0x00000200

IWI_CTL_CLOCK_READY     equ 0x00000001
IWI_CTL_ALLOW_STANDBY   equ 0x00000002
IWI_CTL_INIT            equ 0x00000004
IWI_IO_RADIO_ENABLED    equ 0x00010000

IWI_CB_DEFAULT_CTL      equ 0x8CEA0000
IWI_CB_MAXDATALEN       equ 8191
IWI_MEM_EVENT_CTL       equ 0x00300004
IWI_MEM_EEPROM_CTL      equ 0x00300040
IWI_LED_ASSOC           equ 0x00000020
IWI_LED_MASK            equ 0xD9FFFFFB

IWI_CMD_RING_COUNT      equ 16
IWI_TX_RING_COUNT       equ 64
IWI_RX_RING_COUNT       equ 32

IWI_AP_MAX              equ 12
IWI_AP_SZ               equ 44          ; 32B ssid + 6B bssid + 1B chan + 1B rssi + 1B rsn + 3B pad

; Indirect memory helpers (use ESI = iwi_mmio)
iwi_mem_w4:
    mov [esi + IWI_CSR_INDIRECT_ADDR], eax
    mov [esi + IWI_CSR_INDIRECT_DATA], ebx
    ret

iwi_mem_w2:
    mov [esi + IWI_CSR_INDIRECT_ADDR], eax
    mov [esi + IWI_CSR_INDIRECT_DATA], bx
    ret

iwi_mem_w1:
    mov [esi + IWI_CSR_INDIRECT_ADDR], eax
    mov [esi + IWI_CSR_INDIRECT_DATA], bl
    ret

iwi_mem_r4:
    mov [esi + IWI_CSR_INDIRECT_ADDR], eax
    mov eax, [esi + IWI_CSR_INDIRECT_DATA]
    ret

iwi_mem_r1:
    mov [esi + IWI_CSR_INDIRECT_ADDR], eax
    movzx eax, byte [esi + IWI_CSR_INDIRECT_DATA]
    ret

iwi_delay_ms:
    push eax
    push ebx
    mov eax, [pit_ticks]
    add eax, ebx
.w:
    cmp [pit_ticks], eax
    jae .d
    hlt
    jmp .w
.d:
    pop ebx
    pop eax
    ret

iwi_delay_short:
    push ecx
.l:
    out 0x80, al
    dec ecx
    jnz .l
    pop ecx
    ret

iwi_stop_master:
    pushad
    mov esi, [iwi_mmio]
    mov dword [esi + IWI_CSR_INTR_MASK], 0
    mov dword [esi + IWI_CSR_RST], IWI_RST_STOP_MASTER
    mov ecx, 20
.w:
    test dword [esi + IWI_CSR_RST], IWI_RST_MASTER_DISABLED
    jnz .ok
    push ecx
    mov ecx, 20
    call iwi_delay_short
    pop ecx
    dec ecx
    jnz .w
.ok:
    or dword [esi + IWI_CSR_RST], IWI_RST_PRINCETON
    popad
    ret

iwi_reset:
    pushad
    call iwi_stop_master
    mov esi, [iwi_mmio]
    or dword [esi + IWI_CSR_CTL], IWI_CTL_INIT
    mov dword [esi + IWI_CSR_READ_INT], 0x20000000
    mov ecx, 1000
.w_clk:
    test dword [esi + IWI_CSR_CTL], IWI_CTL_CLOCK_READY
    jnz .clk_ok
    push ecx
    mov ecx, 300
    call iwi_delay_short
    pop ecx
    dec ecx
    jnz .w_clk
    popad
    clc
    ret
.clk_ok:
    or dword [esi + IWI_CSR_RST], IWI_RST_SW_RESET
    mov ecx, 50
    call iwi_delay_short
    or dword [esi + IWI_CSR_CTL], IWI_CTL_INIT

    ; Clear NIC SRAM (0xC000 dwords)
    mov dword [esi + IWI_CSR_AUTOINC_ADDR], 0
    mov ecx, 0xC000
.clr:
    mov dword [esi + IWI_CSR_AUTOINC_DATA], 0
    dec ecx
    jnz .clr

    popad
    stc
    ret

; Read 16-bit EEPROM word at AL -> AX (exact OpenBSD bit-banged SPI)
iwi_eeprom_ctl:
    push eax
    push ebx
    mov ebx, eax
    mov eax, IWI_MEM_EEPROM_CTL
    call iwi_mem_w4
    push ecx
    mov ecx, 8
    call iwi_delay_short
    pop ecx
    pop ebx
    pop eax
    ret

iwi_read_prom_word:
    push ebx
    push ecx
    push edx
    push esi
    mov esi, [iwi_mmio]
    movzx edx, al                       ; addr

    xor eax, eax
    call iwi_eeprom_ctl
    mov eax, 0x02                       ; S
    call iwi_eeprom_ctl
    mov eax, 0x03                       ; S | C
    call iwi_eeprom_ctl
    mov eax, 0x02                       ; S
    call iwi_eeprom_ctl

    ; Start bit (1) + READ opcode (10)
    mov eax, 0x06                       ; S | D
    call iwi_eeprom_ctl
    mov eax, 0x07                       ; S | D | C
    call iwi_eeprom_ctl
    mov eax, 0x06                       ; S | D
    call iwi_eeprom_ctl
    mov eax, 0x07                       ; S | D | C
    call iwi_eeprom_ctl
    mov eax, 0x02                       ; S
    call iwi_eeprom_ctl
    mov eax, 0x03                       ; S | C
    call iwi_eeprom_ctl

    ; Address A7..A0
    mov ecx, 7
.ab:
    mov eax, edx
    shr eax, cl
    and eax, 1
    shl eax, 2                          ; D = bit 2
    or eax, 0x02                        ; S
    call iwi_eeprom_ctl
    or eax, 0x01                        ; C
    call iwi_eeprom_ctl
    dec ecx
    jns .ab

    mov eax, 0x02
    call iwi_eeprom_ctl

    ; Read Q15..Q0
    xor ebx, ebx
    mov ecx, 15
.rb:
    mov eax, 0x03
    call iwi_eeprom_ctl
    mov eax, 0x02
    call iwi_eeprom_ctl
    mov eax, IWI_MEM_EEPROM_CTL
    call iwi_mem_r4
    shr eax, 4
    and eax, 1
    shl eax, cl
    or ebx, eax
    dec ecx
    jns .rb

    xor eax, eax
    call iwi_eeprom_ctl
    mov eax, 0x02
    call iwi_eeprom_ctl
    xor eax, eax
    call iwi_eeprom_ctl
    mov eax, 0x01
    call iwi_eeprom_ctl

    mov ax, bx
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; Stage 1 & 3: DMA command-block firmware loader
; Input: ESI = fw image ptr, ECX = size bytes
; ----------------------------------------------------------------------------
iwi_load_firmware:
    pushad
    push esi
    push ecx
    ; Copy firmware section to IWI_FW_STAGE (0x00740000)
    mov edi, IWI_FW_STAGE
    rep movsb
    pop ecx
    pop esi

    mov esi, [iwi_mmio]
    mov eax, 0x3000A0
    mov ebx, 0x27000
    call iwi_mem_w4

    mov dword [esi + IWI_CSR_AUTOINC_ADDR], 0x27000
    mov edi, IWI_FW_STAGE               ; p = virt
    lea edx, [edi + ecx]                ; end
    mov ebp, IWI_FW_STAGE               ; src DMA phys

.blk_loop:
    cmp edi, edx
    jae .blocks_done
    mov eax, [edi + 0]                  ; dst
    mov ebx, [edi + 4]                  ; len
    add edi, 8
    add ebp, 8
    push edi
    add edi, ebx                        ; advance p past payload
    mov [iwi_fw_next_p], edi
    pop edi

    ; Emit DMA command blocks (max 8191 bytes each)
.chunk:
    test ebx, ebx
    jz .next_blk
    mov ecx, ebx
    cmp ecx, IWI_CB_MAXDATALEN
    jbe .c_ok
    mov ecx, IWI_CB_MAXDATALEN
.c_ok:
    push eax
    push ebx
    mov edi, ecx
    or edi, IWI_CB_DEFAULT_CTL          ; ctl
    mov ebx, edi
    xor ebx, ebp                        ; ^ src
    xor ebx, eax                        ; ^ dst = sum
    mov [esi + IWI_CSR_AUTOINC_DATA], edi
    mov [esi + IWI_CSR_AUTOINC_DATA], ebp
    mov [esi + IWI_CSR_AUTOINC_DATA], eax
    mov [esi + IWI_CSR_AUTOINC_DATA], ebx
    pop ebx
    pop eax
    add ebp, ecx
    add eax, ecx
    sub ebx, ecx
    jmp .chunk
.next_blk:
    mov edi, [iwi_fw_next_p]
    jmp .blk_loop

.blocks_done:
    mov eax, [esi + IWI_CSR_AUTOINC_ADDR]
    mov [iwi_fw_sentinel], eax
    mov dword [esi + IWI_CSR_AUTOINC_DATA], 0

    and dword [esi + IWI_CSR_RST], ~(IWI_RST_MASTER_DISABLED | IWI_RST_STOP_MASTER)
    mov eax, 0x3000A4
    mov ebx, 0x540100
    call iwi_mem_w4

    ; Wait until adapter processed all command blocks (0x3000D0 >= sentinel)
    mov ecx, 2000
.w_cb:
    mov eax, 0x3000D0
    call iwi_mem_r4
    cmp eax, [iwi_fw_sentinel]
    jae .cb_ok
    push ecx
    mov ecx, 200
    call iwi_delay_short
    pop ecx
    dec ecx
    jnz .w_cb
    popad
    clc
    ret

.cb_ok:
    mov eax, 0x3000A4
    mov ebx, 0x540C00
    call iwi_mem_w4
    mov dword [esi + IWI_CSR_INTR], 0xFFFFFFFF
    mov dword [esi + IWI_CSR_INTR_MASK], 0
    mov dword [esi + IWI_CSR_RST], 0
    or dword [esi + IWI_CSR_CTL], IWI_CTL_ALLOW_STANDBY

    ; Wait up to 1.5s for IWI_INTR_FW_INITED (0x01000000)
    mov ecx, 1500
.w_init:
    mov eax, [esi + IWI_CSR_INTR]
    test eax, IWI_INTR_FW_INITED
    jnz .fw_ok
    test eax, IWI_INTR_FATAL_ERROR
    jnz .fw_err
    push ecx
    mov ecx, 1000
    call iwi_delay_short
    pop ecx
    dec ecx
    jnz .w_init
.fw_err:
    popad
    clc
    ret
.fw_ok:
    mov [esi + IWI_CSR_INTR], eax
    popad
    stc
    ret

; ----------------------------------------------------------------------------
; Stage 2: Load Microcode (exact OpenBSD iwi_load_ucode)
; Input: ESI = ucode ptr, ECX = size bytes
; ----------------------------------------------------------------------------
iwi_load_ucode:
    pushad
    push esi
    push ecx
    mov esi, [iwi_mmio]
    or dword [esi + IWI_CSR_RST], IWI_RST_STOP_MASTER
    mov ecx, 20
.w_m:
    test dword [esi + IWI_CSR_RST], IWI_RST_MASTER_DISABLED
    jnz .m_ok
    push ecx
    mov ecx, 20
    call iwi_delay_short
    pop ecx
    dec ecx
    jnz .w_m
.m_ok:
    mov eax, 0x3000E0
    mov ebx, 0x80000000
    call iwi_mem_w4
    mov ecx, 8000
    call iwi_delay_short
    and dword [esi + IWI_CSR_RST], ~IWI_RST_PRINCETON
    mov ecx, 8000
    call iwi_delay_short
    mov eax, 0x3000E0
    xor ebx, ebx
    call iwi_mem_w4
    mov ecx, 2000
    call iwi_delay_short
    mov eax, IWI_MEM_EVENT_CTL
    mov ebx, 1
    call iwi_mem_w4
    mov ecx, 2000
    call iwi_delay_short
    mov eax, IWI_MEM_EVENT_CTL
    xor ebx, ebx
    call iwi_mem_w4
    mov ecx, 2000
    call iwi_delay_short
    mov eax, 0x200000
    xor ebx, ebx
    call iwi_mem_w1
    mov eax, 0x200000
    mov ebx, 0x40
    call iwi_mem_w1
    mov ecx, 2000
    call iwi_delay_short

    ; Stream 16-bit ucode words to 0x200010
    pop ecx                             ; size
    pop edi                             ; data ptr
.wl:
    cmp ecx, 2
    jb .w_done
    movzx ebx, word [edi]
    mov eax, 0x200010
    call iwi_mem_w2
    add edi, 2
    sub ecx, 2
    jmp .wl

.w_done:
    mov eax, 0x200000
    xor ebx, ebx
    call iwi_mem_w1
    mov eax, 0x200000
    mov ebx, 0x80
    call iwi_mem_w1

    mov ecx, 200
.poll_u:
    mov eax, 0x200000
    call iwi_mem_r1
    test al, 1
    jnz .u_ok
    push ecx
    mov ecx, 300
    call iwi_delay_short
    pop ecx
    dec ecx
    jnz .poll_u
    popad
    clc
    ret

.u_ok:
    mov ecx, 7
.drain7:
    mov eax, 0x200004
    call iwi_mem_r4
    dec ecx
    jnz .drain7
    mov eax, 0x200000
    xor ebx, ebx
    call iwi_mem_w1
    popad
    stc
    ret

; ----------------------------------------------------------------------------
; Send synchronous firmware command (polls IWI_INTR_CMD_DONE)
; Input: AL = cmd type, ESI = data ptr (or 0), CL = len (<=120)
; ----------------------------------------------------------------------------
iwi_cmd:
    pushad
    mov edx, [iwi_cmd_cur]
    mov edi, edx
    shl edi, 7                          ; * 128
    add edi, IWI_CMD_RING

    push edi
    push eax
    xor eax, eax
    push ecx
    mov ecx, 32
    rep stosd
    pop ecx
    pop eax
    pop edi

    mov byte [edi + 0], 1               ; IWI_HDR_TYPE_COMMAND
    mov byte [edi + 2], 0x04            ; IWI_HDR_FLAG_IRQ
    mov byte [edi + 4], al              ; cmd type
    mov byte [edi + 5], cl              ; data len
    test cl, cl
    jz .kick
    push edi
    add edi, 8
    movzx ecx, cl
    rep movsb
    pop edi

.kick:
    mov esi, [iwi_mmio]
    mov dword [esi + IWI_CSR_INTR], IWI_INTR_CMD_DONE
    inc edx
    and edx, IWI_CMD_RING_COUNT - 1
    mov [iwi_cmd_cur], edx
    mov [esi + IWI_CSR_CMD_WIDX], edx

    mov ecx, 1000
.w_cmd:
    mov eax, [esi + IWI_CSR_INTR]
    test eax, IWI_INTR_CMD_DONE
    jnz .ok
    cmp [esi + IWI_CSR_CMD_RIDX], edx
    je .ok
    test eax, IWI_INTR_FATAL_ERROR
    jnz .err
    push ecx
    mov ecx, 500
    call iwi_delay_short
    pop ecx
    dec ecx
    jnz .w_cmd
.err:
    popad
    clc
    ret
.ok:
    mov dword [esi + IWI_CSR_INTR], IWI_INTR_CMD_DONE
    popad
    stc
    ret

; ----------------------------------------------------------------------------
; Top-level probe & init (called at boot & by [Connect WiFi] button)
; ----------------------------------------------------------------------------
iwi_probe_init:
    pushad
    mov byte [iwi_present], 0
    mov byte [iwi_active], 0
    mov byte [iwi_fw_loaded], 0
    mov byte [iwi_rf_on], 0
    mov byte [iwi_rf_known], 0
    mov dword [iwi_step_ptr], str_iwi_none

    ; Check if Intel 2200BG / 2915ABG present in PCI table
    mov ecx, [pci_count]
    test ecx, ecx
    jz .done
    mov edi, PCI_TABLE_ADDR
.scan_pci:
    cmp word [edi + PE_VENDOR], 0x8086
    jne .nx
    mov ax, [edi + PE_DEVICE]
    cmp ax, 0x4220
    je .found_pci
    cmp ax, 0x4223
    je .found_pci
    cmp ax, 0x4224
    je .found_pci
.nx:
    add edi, PCI_ENTRY_SZ
    dec ecx
    jnz .scan_pci
    jmp .done

.found_pci:
    mov byte [iwi_present], 1
    ; Clear PCI config byte 0x41 (exact OpenBSD iwi_attach)
    push ecx
    mov bl, [edi + PE_BUS]
    mov bh, [edi + PE_SLOT]
    mov cl, [edi + PE_FUNC]
    mov ch, 0x40
    call pci_read_dword
    and eax, 0xFFFF00FF
    call pci_write_dword
    call pci_enable_mem_bm
    pop ecx

    mov esi, [edi + PE_BAR0]
    and esi, 0xFFFFFFF0
    test esi, esi
    jz .done
    mov [iwi_mmio], esi

    ; Read hardware RF-Kill switch from IWI_CSR_IO (0x0030) bit 16!
    mov eax, [esi + IWI_CSR_IO]
    mov [wifi_hw_reg], eax
    mov byte [iwi_rf_known], 1
    mov byte [wifi_rf_known], 1
    test eax, IWI_IO_RADIO_ENABLED
    jz .rf_off
    mov byte [iwi_rf_on], 1
    mov byte [wifi_rf_on], 1
    jmp .chk_fw
.rf_off:
    mov byte [iwi_rf_on], 0
    mov byte [wifi_rf_on], 0
    mov dword [iwi_step_ptr], str_iwi_rfkill
    jmp .done

.chk_fw:
    cmp dword [BOOTINFO_ADDR + BI_FW_SIZE], 1000
    jae .do_reset
    mov dword [iwi_step_ptr], str_iwi_nofw
    jmp .done

.do_reset:
    mov dword [iwi_step_ptr], str_iwi_rst
    call iwi_reset
    jc .read_mac
    mov dword [iwi_step_ptr], str_iwi_rst_err
    jmp .done

.read_mac:
    mov al, 0x21
    call iwi_read_prom_word
    mov [iwi_mac + 0], al
    mov [iwi_mac + 1], ah
    mov al, 0x22
    call iwi_read_prom_word
    mov [iwi_mac + 2], al
    mov [iwi_mac + 3], ah
    mov al, 0x23
    call iwi_read_prom_word
    mov [iwi_mac + 4], al
    mov [iwi_mac + 5], ah
    cmp byte [nic_present], 1
    je .load_boot
    mov esi, iwi_mac
    mov edi, nic_mac
    mov ecx, 6
    rep movsb

.load_boot:
    mov dword [iwi_step_ptr], str_iwi_bootfw
    mov esi, IWI_FW_DMA + 16
    mov ecx, [IWI_FW_DMA + 4]           ; bootsz
    call iwi_load_firmware
    jc .load_uc
    mov dword [iwi_step_ptr], str_iwi_bfw_err
    jmp .done

.load_uc:
    mov dword [iwi_step_ptr], str_iwi_ucode
    mov esi, IWI_FW_DMA + 16
    add esi, [IWI_FW_DMA + 4]
    mov ecx, [IWI_FW_DMA + 8]           ; ucodesz
    call iwi_load_ucode
    jc .setup_rings
    mov dword [iwi_step_ptr], str_iwi_uc_err
    jmp .done

.setup_rings:
    call iwi_stop_master
    mov dword [iwi_cmd_cur], 0
    mov dword [iwi_tx_cur], 0
    mov dword [iwi_rx_cur], 0

    mov esi, [iwi_mmio]
    mov dword [esi + IWI_CSR_CMD_BASE], IWI_CMD_RING
    mov dword [esi + IWI_CSR_CMD_SIZE], IWI_CMD_RING_COUNT
    mov dword [esi + IWI_CSR_CMD_WIDX], 0

    mov dword [esi + IWI_CSR_TX0_BASE], IWI_TX0_RING
    mov dword [esi + IWI_CSR_TX0_SIZE], IWI_TX_RING_COUNT
    mov dword [esi + IWI_CSR_TX0_WIDX], 0
    mov dword [esi + IWI_CSR_TX1_BASE], IWI_TX1_RING
    mov dword [esi + IWI_CSR_TX1_SIZE], IWI_TX_RING_COUNT
    mov dword [esi + IWI_CSR_TX1_WIDX], 0
    mov dword [esi + IWI_CSR_TX2_BASE], IWI_TX2_RING
    mov dword [esi + IWI_CSR_TX2_SIZE], IWI_TX_RING_COUNT
    mov dword [esi + IWI_CSR_TX2_WIDX], 0
    mov dword [esi + IWI_CSR_TX3_BASE], IWI_TX3_RING
    mov dword [esi + IWI_CSR_TX3_SIZE], IWI_TX_RING_COUNT
    mov dword [esi + IWI_CSR_TX3_WIDX], 0

    ; Program 32 RX buffer addresses
    xor ecx, ecx
.rx_r:
    mov eax, ecx
    shl eax, 12                         ; * 4096
    add eax, IWI_RX_BUFS
    mov [esi + IWI_CSR_RX_BASE + ecx*4], eax
    inc ecx
    cmp ecx, IWI_RX_RING_COUNT
    jb .rx_r
    mov dword [esi + IWI_CSR_RX_WIDX], IWI_RX_RING_COUNT - 1

    ; Stage 3: main firmware
    mov dword [iwi_step_ptr], str_iwi_mainfw
    mov esi, IWI_FW_DMA + 16
    add esi, [IWI_FW_DMA + 4]
    add esi, [IWI_FW_DMA + 8]
    mov ecx, [IWI_FW_DMA + 12]          ; mainsz
    call iwi_load_firmware
    jc .fw_ready
    mov dword [iwi_step_ptr], str_iwi_mfw_err
    jmp .done

.fw_ready:
    mov byte [iwi_fw_loaded], 1
    call iwi_configure_and_connect

.done:
    popad
    ret

; Scan-only entry point (for Diagnostics [Scan APs] and Terminal 'wifi scan')
iwi_scan_only:
    pushad
    cmp byte [iwi_fw_loaded], 1
    je .do_scan
    mov byte [iwi_scan_only_mode], 1
    call iwi_probe_init
    mov byte [iwi_scan_only_mode], 0
    popad
    ret
.do_scan:
    call iwi_run_scan
    popad
    ret

; Configure card, scan 2.4+5GHz for [wifi_ssid], associate, run 4-way WPA2-PSK
iwi_configure_and_connect:
    pushad
    mov dword [iwi_step_ptr], str_iwi_cfg
    mov byte [iwi_active], 0
    mov byte [wifi_connected], 0
    mov byte [iwi_gtk_ok], 0
    mov byte [iwi_rx_data_cnt], 0
    mov byte [iwi_ccmp_ok_cnt], 0
    mov byte [iwi_ccmp_fail_cnt], 0

    ; CMD_SET_MAC_ADDRESS (11)
    mov al, 11
    mov esi, iwi_mac
    mov cl, 6
    call iwi_cmd

    ; CMD_SET_CONFIG (6)
    mov edi, iwi_tmp_buf
    xor eax, eax
    mov ecx, 5
    rep stosd
    mov byte [iwi_tmp_buf + 4], 1       ; multicast_enabled
    mov byte [iwi_tmp_buf + 6], 1       ; disable_unicast_decryption (s/w CCMP!)
    mov byte [iwi_tmp_buf + 8], 1       ; disable_multicast_decryption
    mov byte [iwi_tmp_buf + 11], 1      ; bg_autodetection
    mov byte [iwi_tmp_buf + 15], 30     ; silence_threshold
    mov byte [iwi_tmp_buf + 17], 1      ; allow_mgt
    mov byte [iwi_tmp_buf + 18], 1      ; report_noise
    mov al, 6
    mov esi, iwi_tmp_buf
    mov cl, 20
    call iwi_cmd

    ; CMD_SET_POWER_MODE (17, CAM=0)
    mov dword [iwi_tmp_buf], 0
    mov al, 17
    mov esi, iwi_tmp_buf
    mov cl, 4
    call iwi_cmd

    ; RTS/Frag thresholds (2346)
    mov dword [iwi_tmp_buf], 2346
    mov al, 15
    mov esi, iwi_tmp_buf
    mov cl, 4
    call iwi_cmd
    mov al, 16
    call iwi_cmd

    ; TX Power 11g / 11b
    mov edi, iwi_tmp_buf
    xor eax, eax
    mov ecx, 20
    rep stosd
    mov byte [iwi_tmp_buf + 0], 11
    mov byte [iwi_tmp_buf + 1], 2       ; 11g
    xor ecx, ecx
.tp_g:
    mov al, cl
    inc al
    mov [iwi_tmp_buf + 2 + ecx*2], al
    mov byte [iwi_tmp_buf + 3 + ecx*2], 20
    inc ecx
    cmp ecx, 11
    jb .tp_g
    mov al, 35
    mov esi, iwi_tmp_buf
    mov cl, 76
    call iwi_cmd
    mov byte [iwi_tmp_buf + 1], 1       ; 11b
    mov al, 35
    call iwi_cmd

    ; TX Power 11a + rates (2915ABG only: device != 0x4220, 8 non-DFS 5GHz channels)
    cmp word [wifi_device], 0x4220
    je .skip_11a
    mov edi, iwi_tmp_buf
    xor eax, eax
    mov ecx, 20
    rep stosd
    mov byte [iwi_tmp_buf + 0], 8       ; 8 non-DFS 5GHz channels
    mov byte [iwi_tmp_buf + 1], 0       ; IWI_MODE_11A
    xor ecx, ecx
.tp_a:
    mov al, [iwi_5ghz_chans + ecx]
    mov [iwi_tmp_buf + 2 + ecx*2], al
    mov byte [iwi_tmp_buf + 3 + ecx*2], 20
    inc ecx
    cmp ecx, 8
    jb .tp_a
    mov al, 35
    mov esi, iwi_tmp_buf
    mov cl, 76
    call iwi_cmd
.skip_11a:

    ; Supported rates 11g
    mov esi, iwi_rates_11g
    mov al, 22
    mov cl, 16
    call iwi_cmd

    ; Supported rates 11a (2915ABG only)
    cmp word [wifi_device], 0x4220
    je .skip_11a_r
    mov esi, iwi_rates_11a
    mov al, 22
    mov cl, 16
    call iwi_cmd
.skip_11a_r:

    ; Dynamic ESSID = [wifi_ssid], len = [wifi_ssid_len]
    mov eax, [wifi_ssid_len]
    test eax, eax
    jz .skip_essid
    mov cl, al
    mov al, 8
    mov esi, wifi_ssid
    call iwi_cmd
.skip_essid:

    ; Random seed
    mov eax, [pit_ticks]
    xor eax, 0x5A3C9E17
    mov [iwi_tmp_buf], eax
    mov al, 34
    mov esi, iwi_tmp_buf
    mov cl, 4
    call iwi_cmd

    ; ENABLE (2)
    mov al, 2
    xor esi, esi
    xor cl, cl
    call iwi_cmd

    ; Run dual-band scan
    call iwi_run_scan

    cmp byte [iwi_scan_only_mode], 1
    jne .chk_found
    popad
    ret

.chk_found:
    cmp byte [iwi_found_target], 1
    je .associate
    mov dword [iwi_step_ptr], str_iwi_noap
    popad
    ret

.associate:
    mov dword [iwi_step_ptr], str_iwi_assoc
    mov byte [iwi_cmd_fail_id], 0
    mov byte [iwi_auth_state], 0xFF
    mov byte [iwi_assoc_state], 0xFF
    mov word [iwi_assoc_status], 0
    mov byte [iwi_last_notif], 0

    ; Ensure MAC synced to net stack when no wired e1000
    cmp byte [nic_present], 1
    je .mac_ok
    mov esi, iwi_mac
    mov edi, nic_mac
    mov ecx, 6
    rep movsb
.mac_ok:

    ; Step A: IWI_CMD_SET_CONFIG (6) right before associating (matches Linux/OpenBSD)
    ; Disable allow_mgt & report_noise after scan so nearby AP beacons don't overflow RX ring!
    mov edi, iwi_tmp_buf
    xor eax, eax
    mov ecx, 5
    rep stosd
    mov byte [iwi_tmp_buf + 4], 1       ; multicast_enabled
    mov byte [iwi_tmp_buf + 6], 1       ; disable_unicast_decryption (s/w CCMP!)
    mov byte [iwi_tmp_buf + 8], 1       ; disable_multicast_decryption
    cmp byte [iwi_ap_chan], 14
    ja .cfg_11a
    mov byte [iwi_tmp_buf + 11], 1      ; bg_autodetection = 1 for 2.4 GHz
    mov byte [iwi_tmp_buf + 12], 1      ; enable_cts_to_self for 11g reliability
.cfg_11a:
    mov byte [iwi_tmp_buf + 15], 30     ; silence_threshold
    mov byte [iwi_tmp_buf + 17], 0      ; allow_mgt = 0 during data mode
    mov byte [iwi_tmp_buf + 18], 0      ; report_noise = 0 during data mode
    mov al, 6
    mov esi, iwi_tmp_buf
    mov cl, 20
    call iwi_cmd_chk

    ; Step B: Set ESSID (exact case-sensitive bytes & length)
    mov cl, byte [wifi_ssid_len]
    mov al, 8
    mov esi, wifi_ssid
    call iwi_cmd_chk

    ; Step C: Set negotiated rates (11a if chan > 14, else 11g)
    mov edi, iwi_tmp_buf
    xor eax, eax
    mov ecx, 4
    rep stosd
    cmp byte [iwi_ap_nrates], 0
    je .nr_fallback
    mov byte [iwi_tmp_buf + 0], 2       ; IWI_MODE_11G
    cmp byte [iwi_ap_chan], 14
    jbe .nr_m_ok
    mov byte [iwi_tmp_buf + 0], 0       ; IWI_MODE_11A
.nr_m_ok:
    mov al, [iwi_ap_nrates]
    mov [iwi_tmp_buf + 1], al
    mov byte [iwi_tmp_buf + 2], 0       ; IWI_RATESET_TYPE_NEGOTIATED
    mov esi, iwi_ap_rates
    mov edi, iwi_tmp_buf + 4
    movzx ecx, al
    rep movsb
    jmp .nr_send
.nr_fallback:
    mov esi, iwi_rates_11g
    cmp byte [iwi_ap_chan], 14
    jbe .nr_cp
    mov esi, iwi_rates_11a
.nr_cp:
    mov edi, iwi_tmp_buf
    mov ecx, 16
    rep movsb
    mov byte [iwi_tmp_buf + 2], 0       ; IWI_RATESET_TYPE_NEGOTIATED
.nr_send:
    mov al, 22
    mov esi, iwi_tmp_buf
    mov cl, 16
    call iwi_cmd_chk

    ; Step D: Set sensitivity from AP beacon frame->rssi_dbm (4-byte struct ipw_sensitivity_calib)
    movzx eax, byte [iwi_ap_rssi]
    mov [iwi_tmp_buf], eax
    mov al, 42                          ; IWI_CMD_SET_SENSITIVITY
    mov esi, iwi_tmp_buf
    mov cl, 4
    call iwi_cmd_chk

    ; Step E: If RSN/WPA2 AP, build active RSN IE and send IWI_CMD_SET_OPTIE (31)
    cmp byte [iwi_ap_has_rsn], 1
    jne .build_assoc
    mov esi, iwi_rsn_ie_tpl
    mov edi, iwi_rsn_ie_active
    mov ecx, 22
    rep movsb
    mov eax, [iwi_ap_group_cipher]
    mov [iwi_rsn_ie_active + 4], eax
    mov al, 31                          ; IWI_CMD_SET_OPTIE
    mov esi, iwi_rsn_ie_active
    mov cl, 22
    call iwi_cmd_chk

.build_assoc:
    ; Step F: Build exact 40-byte struct ipw_associate
    mov edi, iwi_tmp_buf
    xor eax, eax
    mov ecx, 10
    rep stosd
    mov al, [iwi_ap_chan]
    mov [iwi_tmp_buf + 0], al           ; chan
    mov byte [iwi_tmp_buf + 1], 0       ; IWI_AUTH_OPEN
    mov byte [iwi_tmp_buf + 2], 0       ; IWI_ASSOC_ASSOCIATE
    cmp byte [iwi_ap_has_rsn], 1
    jne .pol_open
    mov word [iwi_tmp_buf + 4], 2       ; IWI_ASSOC_POLICY_RSN
    jmp .pol_done
.pol_open:
    mov word [iwi_tmp_buf + 4], 0       ; Open AP
.pol_done:
    cmp byte [iwi_ap_chan], 14
    ja .mode_11a
    test word [iwi_ap_capinfo], 0x0020  ; Short preamble (2.4 GHz only)
    jz .no_shpre
    mov byte [iwi_tmp_buf + 6], 4       ; IWI_ASSOC_SHPREAMBLE
.no_shpre:
    mov byte [iwi_tmp_buf + 7], 2       ; IWI_MODE_11G
    jmp .md_ok
.mode_11a:
    mov byte [iwi_tmp_buf + 7], 0       ; IWI_MODE_11A
.md_ok:
    mov esi, iwi_ap_bssid
    mov edi, iwi_tmp_buf + 8
    mov ecx, 6
    rep movsb
    ; Linux ipw2200.h: +14 = assoc_tsf_msw (HIGH 32b), +18 = assoc_tsf_lsw (LOW 32b)!
    mov eax, [iwi_ap_tstamp + 4]
    mov [iwi_tmp_buf + 14], eax         ; assoc_tsf_msw
    mov eax, [iwi_ap_tstamp + 0]
    mov [iwi_tmp_buf + 18], eax         ; assoc_tsf_lsw
    ; Build clean STA capability info (ESS | PRIVACY | SHORT_PREAMBLE | SHORT_SLOTTIME)
    mov ax, 0x0001                      ; WLAN_CAPABILITY_ESS
    cmp byte [iwi_ap_has_rsn], 1
    je .cap_priv
    test word [iwi_ap_capinfo], 0x0010
    jz .cap_no_priv
.cap_priv:
    or ax, 0x0010                       ; WLAN_CAPABILITY_PRIVACY
.cap_no_priv:
    cmp byte [iwi_ap_chan], 14
    ja .cap_done
    test word [iwi_ap_capinfo], 0x0020
    jz .cap_no_sp
    or ax, 0x0020                       ; WLAN_CAPABILITY_SHORT_PREAMBLE
.cap_no_sp:
    test word [iwi_ap_capinfo], 0x0400
    jz .cap_done
    or ax, 0x0400                       ; WLAN_CAPABILITY_SHORT_SLOTTIME
.cap_done:
    mov [iwi_tmp_buf + 22], ax
    mov word [iwi_tmp_buf + 24], 10     ; lintval
    mov ax, [iwi_ap_intval]
    mov [iwi_tmp_buf + 26], ax
    mov esi, iwi_ap_bssid
    mov edi, iwi_tmp_buf + 28
    mov ecx, 6
    rep movsb
    mov al, 21                          ; IWI_CMD_ASSOCIATE
    mov esi, iwi_tmp_buf
    mov cl, 40
    call iwi_cmd_chk

    ; Wait up to 5s for IWI_NOTIF_TYPE_ASSOCIATION (10) -> state 12
    mov byte [iwi_assoc_ok], 0
    mov ebp, [pit_ticks]
    add ebp, 500
.w_assoc:
    call iwi_drain_rx_scan
    cmp byte [iwi_assoc_ok], 1
    je .assoc_done
    cmp [pit_ticks], ebp
    jae .assoc_fail
    push ecx
    mov ecx, 200
    call iwi_delay_short
    pop ecx
    jmp .w_assoc
.assoc_fail:
    mov dword [iwi_step_ptr], str_iwi_assoc_f
    popad
    ret

.assoc_done:
    ; If Open AP (no RSN), skip 4-way handshake!
    cmp byte [iwi_ap_has_rsn], 1
    jne .connected

.eapol_wait:
    mov dword [iwi_step_ptr], str_iwi_eapol
    mov byte [iwi_eapol_stage], 0
    mov byte [iwi_gtk_ok], 0
    ; Wait up to 5s for 4-way handshake to complete (iwi_eapol_stage == 4)
    mov ebp, [pit_ticks]
    add ebp, 500
.w_eap:
    call iwi_drain_eapol
    cmp byte [iwi_eapol_stage], 4
    je .connected
    cmp [pit_ticks], ebp
    jae .eap_fail
    push ecx
    mov ecx, 200
    call iwi_delay_short
    pop ecx
    jmp .w_eap
.eap_fail:
    mov dword [iwi_step_ptr], str_iwi_eap_f
    popad
    ret

.connected:
    ; Post-EAPOL settling delay (250ms) so AP installs pairwise key before DHCP
    cmp byte [iwi_ap_has_rsn], 1
    jne .conn_now
    push ebx
    mov ebx, 25
    call iwi_delay_ms
    pop ebx
.conn_now:
    mov byte [wifi_connected], 1
    mov byte [iwi_active], 1
    mov dword [iwi_tx_stall_cnt], 0
    mov eax, [uptime_secs]
    mov [iwi_last_rx_sec], eax
    mov [iwi_last_tx_sec], eax
    mov dword [iwi_step_ptr], str_iwi_conn
    ; Turn on ThinkPad Wi-Fi LED
    mov esi, [iwi_mmio]
    mov eax, IWI_MEM_EVENT_CTL
    call iwi_mem_r4
    and eax, IWI_LED_MASK
    or eax, IWI_LED_ASSOC
    mov ebx, eax
    mov eax, IWI_MEM_EVENT_CTL
    call iwi_mem_w4
    popad
    ret

; Wrapper around iwi_cmd that records the first failing opcode in iwi_cmd_fail_id
iwi_cmd_chk:
    push eax
    call iwi_cmd
    jc .ok
    cmp byte [iwi_cmd_fail_id], 0
    jne .ok
    pop eax
    mov [iwi_cmd_fail_id], al
    ret
.ok:
    pop eax
    ret

; Run dual-band (2.4 GHz + 5 GHz on 2915ABG) scan to fill iwi_ap_list & find [wifi_ssid]
iwi_run_scan:
    pushad
    mov dword [iwi_step_ptr], str_iwi_scan
    mov byte [iwi_ap_count], 0
    mov byte [iwi_found_target], 0
    mov byte [iwi_found_direct], 0
    mov byte [iwi_scan_done], 0
    mov byte [iwi_ap_has_rsn], 0
    mov byte [iwi_ap_nrates], 0
    mov byte [iwi_assoc_ok], 0
    mov byte [iwi_eapol_stage], 0

    mov edi, iwi_tmp_buf
    xor eax, eax
    mov ecx, 24
    rep stosd

    ; Pack channels starting at iwi_tmp_buf + 4
    lea edi, [iwi_tmp_buf + 4]
    ; 2.4 GHz ch 1..11
    mov byte [edi], 0x4B                ; IWI_CHAN_2GHZ(0x40) | 11
    inc edi
    xor ecx, ecx
.sc_ch:
    mov al, cl
    inc al
    mov [edi + ecx], al
    inc ecx
    cmp ecx, 11
    jb .sc_ch
    add edi, 11

    ; 5 GHz non-DFS channels (2915ABG only: 8 channels)
    cmp word [wifi_device], 0x4220
    je .sc_types
    mov byte [edi], 0x08                ; IWI_CHAN_5GHZ(0x00) | 8
    inc edi
    mov esi, iwi_5ghz_chans
    mov ecx, 8
    rep movsb

.sc_types:
    ; type[27] = 0x44 (BDIRECTED) if ssid_len > 0 else 0x33 (BROADCAST)
    mov al, 0x44
    cmp dword [wifi_ssid_len], 0
    jne .st_go
    mov al, 0x33
.st_go:
    mov edi, iwi_tmp_buf + 58
    mov ecx, 27
    rep stosb
    mov word [iwi_tmp_buf + 92], 60     ; broadcast dwell 60ms
    mov word [iwi_tmp_buf + 94], 60     ; bdirected dwell 60ms
    mov al, 26                          ; IWI_CMD_SCAN
    mov esi, iwi_tmp_buf
    mov cl, 96
    call iwi_cmd

    ; Drain RX ring for Beacons/ProbeResp up to 3.5s until SCAN_COMPLETE
    mov ebp, [pit_ticks]
    add ebp, 350
.scan_wait:
    call iwi_drain_rx_scan
    cmp byte [iwi_scan_done], 1
    je .done
    cmp [pit_ticks], ebp
    jae .done
    push ecx
    mov ecx, 200
    call iwi_delay_short
    pop ecx
    jmp .scan_wait
.done:
    cmp byte [iwi_scan_only_mode], 1
    jne .ret
    mov dword [iwi_step_ptr], str_iwi_scandone
.ret:
    popad
    ret

; Drain RX ring during scan/association (populates iwi_ap_list & matches [wifi_ssid])
iwi_drain_rx_scan:
    pushad
    mov esi, [iwi_mmio]
    mov ebx, [esi + IWI_CSR_RX_RIDX]
    mov dword [iwi_rx_consumed], 0
.loop:
    mov eax, [iwi_rx_cur]
    cmp eax, ebx
    je .done
    cmp dword [iwi_rx_consumed], IWI_RX_RING_COUNT
    jae .done
    mov [iwi_rx_slot], eax
    shl eax, 12
    add eax, IWI_RX_BUFS
    mov [iwi_rx_pkt], eax

    mov dl, [eax + 0]                   ; hdr->type
    cmp dl, 3                           ; IWI_HDR_TYPE_NOTIF
    je .notif
    cmp dl, 9                           ; IWI_HDR_TYPE_FRAME
    je .frame
    jmp .adv

.notif:
    mov cl, [eax + 12]                  ; notif->type
    cmp cl, 13                          ; SCAN_COMPLETE
    jne .chk_auth
    mov byte [iwi_scan_done], 1
    jmp .adv
.chk_auth:
    cmp cl, 12                          ; SCAN_CHANNEL (ignore for last_notif)
    je .adv
    mov [iwi_last_notif], cl
    cmp cl, 11                          ; IWI_NOTIF_TYPE_AUTHENTICATION
    jne .chk_as
    mov dl, [eax + 16]
    mov [iwi_auth_state], dl
    jmp .adv
.chk_as:
    cmp cl, 10                          ; IWI_NOTIF_TYPE_ASSOCIATION
    jne .adv
    mov dl, [eax + 16]                  ; assoc->state
    mov [iwi_assoc_state], dl
    cmp dl, 12                          ; IWI_ASSOCIATED
    je .as_ok
    mov dx, [eax + 43]                  ; assoc response status code (if present)
    mov [iwi_assoc_status], dx
    jmp .adv
.as_ok:
    mov byte [iwi_assoc_ok], 1
    ; Advance this slot, update RX_WIDX, and return IMMEDIATELY
    ; so EAPOL Msg 1/4 in the next slot is left intact for iwi_drain_eapol!
    call iwi_rx_advance_one
    popad
    ret

.frame:
    ; Frame starts at eax + 28 (4B iwi_hdr + 24B iwi_frame)
    mov edi, eax
    add edi, 28
    mov cl, [edi + 0]
    cmp cl, 0x80                        ; Beacon
    je .parse_bcn
    cmp cl, 0x50                        ; Probe Resp
    je .parse_bcn
    jmp .adv

.parse_bcn:
    ; Reset per-beacon scratch fields (never clobber iwi_ap_* on non-matching APs!)
    mov byte [bcn_ssid_len], 0
    mov byte [bcn_ssid], 0
    mov byte [bcn_has_rsn], 0
    mov byte [bcn_nrates], 0
    mov dword [bcn_group_cipher], 0x04AC0F00
    mov cl, [eax + 12]                  ; iwi_frame.chan (channel radio was tuned to)
    mov [bcn_rx_chan], cl
    mov [bcn_chan], cl
    mov cl, [eax + 17]                  ; iwi_frame.rssi_dbm (Linux ipw2200.h offset 13+4=17!)
    mov [bcn_rssi], cl

    push edi
    movzx ecx, word [eax + 26]          ; frame->len
    cmp ecx, 40
    jb .bcn_end
    add ecx, edi                        ; end ptr
    lea esi, [edi + 36]                 ; first IE
.ie_l:
    cmp esi, ecx
    jae .bcn_after_ies
    mov dl, [esi + 0]                   ; tag
    movzx eax, byte [esi + 1]           ; len
    lea ebp, [esi + eax + 2]
    cmp ebp, ecx
    ja .bcn_after_ies

    cmp dl, 0                           ; SSID IE
    jne .ie_rates
    cmp eax, 32
    jbe .ssid_l_ok
    mov eax, 32
.ssid_l_ok:
    mov [bcn_ssid_len], al
    push ecx
    push esi
    push edi
    mov ecx, eax
    add esi, 2
    mov edi, bcn_ssid
    rep movsb
    mov byte [edi], 0
    pop edi
    pop esi
    pop ecx
    jmp .ie_nx

.ie_rates:
    cmp dl, 1                           ; Supported Rates
    je .parse_rates
    cmp dl, 50                          ; Extended Supported Rates
    jne .ie_ds
.parse_rates:
    push ebx
    push ecx
    push esi
    push edi
    push ebp
    mov ecx, eax                        ; IE len
    add esi, 2
.rt_l:
    test ecx, ecx
    jz .rt_done
    mov al, [esi]
    inc esi
    dec ecx
    ; Filter out 11n/ac/ax BSS membership selectors (keep only valid 11a/b/g rates)
    mov bl, al
    and bl, 0x7F
    cmp bl, 2
    je .rt_valid
    cmp bl, 4
    je .rt_valid
    cmp bl, 11
    je .rt_valid
    cmp bl, 22
    je .rt_valid
    cmp bl, 12
    je .rt_valid
    cmp bl, 18
    je .rt_valid
    cmp bl, 24
    je .rt_valid
    cmp bl, 36
    je .rt_valid
    cmp bl, 48
    je .rt_valid
    cmp bl, 72
    je .rt_valid
    cmp bl, 96
    je .rt_valid
    cmp bl, 108
    je .rt_valid
    jmp .rt_l
.rt_valid:
    movzx edx, byte [bcn_nrates]
    cmp edx, 12
    jae .rt_done
    ; Deduplicate rate value (ignoring basic bit)
    xor edi, edi
.rt_dup:
    cmp edi, edx
    jae .rt_add
    mov ah, [bcn_rates + edi]
    and ah, 0x7F
    cmp ah, bl
    je .rt_l
    inc edi
    jmp .rt_dup
.rt_add:
    mov [bcn_rates + edx], al
    inc byte [bcn_nrates]
    jmp .rt_l
.rt_done:
    pop ebp
    pop edi
    pop esi
    pop ecx
    pop ebx
    jmp .ie_nx

.ie_ds:
    cmp dl, 3                           ; DS Parameter Set (authoritative AP channel!)
    jne .ie_rsn
    cmp eax, 1
    jb .ie_nx
    mov dl, [esi + 2]
    mov [bcn_chan], dl
    jmp .ie_nx

.ie_rsn:
    cmp dl, 48                          ; RSN IE (WPA2)
    jne .ie_nx
    cmp eax, 6
    jb .ie_nx
    mov byte [bcn_has_rsn], 1
    mov edx, [esi + 4]                  ; group cipher suite (4B)
    mov [bcn_group_cipher], edx
.ie_nx:
    mov esi, ebp
    jmp .ie_l

.bcn_after_ies:
    pop edi
    ; Record into iwi_ap_list if non-empty SSID
    cmp byte [bcn_ssid_len], 0
    je .adv
    call iwi_record_ap

    ; Exact case-sensitive match against [wifi_ssid] / [wifi_ssid_len]
    movzx eax, byte [bcn_ssid_len]
    cmp eax, [wifi_ssid_len]
    jne .adv
    push esi
    push edi
    mov esi, bcn_ssid
    mov edi, wifi_ssid
    mov ecx, eax
    repe cmpsb
    pop edi
    pop esi
    jne .adv

    ; Smart direct-channel & 2.4GHz-preferred selection
    mov dl, 0
    mov al, [bcn_chan]
    cmp al, [bcn_rx_chan]
    jne .not_dir
    mov dl, 1
.not_dir:
    cmp byte [iwi_found_target], 0
    je .take_ap
    cmp byte [iwi_found_direct], 0
    jne .have_dir
    cmp dl, 1
    je .take_ap
    jmp .adv
.have_dir:
    cmp dl, 1
    jne .adv
    ; Both direct: prefer 2.4 GHz (<=14) over 5 GHz (>14)
    cmp byte [bcn_chan], 14
    ja .chk_same_band
    cmp byte [iwi_ap_chan], 14
    ja .take_ap
    jmp .cmp_rssi
.chk_same_band:
    cmp byte [iwi_ap_chan], 14
    jbe .adv
.cmp_rssi:
    mov al, [bcn_rssi]
    cmp al, [iwi_ap_rssi]
    jbe .adv

.take_ap:
    ; Matched target SSID! Copy ALL beacon parameters into iwi_ap_*
    mov byte [iwi_found_target], 1
    mov [iwi_found_direct], dl
    push edi
    lea esi, [edi + 16]
    mov edi, iwi_ap_bssid
    mov ecx, 6
    rep movsb
    pop edi
    push edi
    lea esi, [edi + 24]
    mov edi, iwi_ap_tstamp
    mov ecx, 8
    rep movsb
    pop edi
    mov ax, [edi + 32]
    mov [iwi_ap_intval], ax
    mov ax, [edi + 34]
    mov [iwi_ap_capinfo], ax
    mov al, [bcn_chan]
    test al, al
    jnz .ch_ok
    mov al, 1
.ch_ok:
    mov [iwi_ap_chan], al
    mov al, [bcn_rssi]
    mov [iwi_ap_rssi], al
    mov al, [bcn_has_rsn]
    mov [iwi_ap_has_rsn], al
    mov eax, [bcn_group_cipher]
    mov [iwi_ap_group_cipher], eax
    mov al, [bcn_nrates]
    mov [iwi_ap_nrates], al
    push edi
    mov esi, bcn_rates
    mov edi, iwi_ap_rates
    mov ecx, 12
    rep movsb
    pop edi
    jmp .adv

.bcn_end:
    pop edi

.adv:
    call iwi_rx_advance_one
    jmp .loop

.done:
    popad
    ret

; Refresh current RX slot base address, advance iwi_rx_cur, and kick RX_WIDX
iwi_rx_advance_one:
    push eax
    push edx
    push esi
    mov esi, [iwi_mmio]
    mov eax, [iwi_rx_cur]
    push eax
    shl eax, 12
    add eax, IWI_RX_BUFS
    pop edx
    mov [esi + IWI_CSR_RX_BASE + edx*4], eax
    mov [esi + IWI_CSR_RX_WIDX], edx
    inc edx
    and edx, IWI_RX_RING_COUNT - 1
    mov [iwi_rx_cur], edx
    inc dword [iwi_rx_consumed]
    pop esi
    pop edx
    pop eax
    ret

; Record unique AP from bcn_* & EDI(802.11 hdr) into iwi_ap_list
iwi_record_ap:
    pushad
    movzx ecx, byte [iwi_ap_count]
    xor ebx, ebx
.dup_chk:
    cmp ebx, ecx
    jae .insert
    mov esi, ebx
    imul esi, IWI_AP_SZ
    add esi, iwi_ap_list
    push esi
    push edi
    mov edi, bcn_ssid
    push ecx
    mov ecx, 32
    repe cmpsb
    pop ecx
    pop edi
    pop esi
    je .update_existing
    inc ebx
    jmp .dup_chk

.insert:
    cmp ecx, IWI_AP_MAX
    jae .done
    mov esi, ecx
    imul esi, IWI_AP_SZ
    add esi, iwi_ap_list
    inc byte [iwi_ap_count]
    jmp .write_entry

.update_existing:
.write_entry:
    push edi
    push esi
    mov edi, esi
    mov esi, bcn_ssid
    mov ecx, 32
    rep movsb
    pop esi
    pop edi
    push esi
    add esi, 32
    push edi
    add edi, 16                         ; BSSID
    mov ecx, 6
    xchg esi, edi
    rep movsb
    pop edi
    pop esi
    mov al, [bcn_chan]
    mov [esi + 38], al
    mov al, [bcn_rssi]
    mov [esi + 39], al
    mov al, [bcn_has_rsn]
    mov [esi + 40], al
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Transmit raw 802.11 frame via TX0 ring (OpenBSD iwi_tx_start layout)
; Input: ESI = 24B 802.11 header, EDX = payload ptr, ECX = payload len (<=1600)
; ----------------------------------------------------------------------------
iwi_tx_80211:
    pushad
    cmp ecx, 1600
    jbe .len_ok
    mov ecx, 1600
.len_ok:
    mov [iwi_tx_len], ecx
    mov eax, [iwi_tx_cur]
    mov [iwi_tx_slot], eax

    ; Copy payload to TX data buffer (IWI_TX_BUFS + slot * 2048)
    mov edi, eax
    shl edi, 11                         ; * 2048
    add edi, IWI_TX_BUFS
    mov [iwi_tx_buf_phys], edi
    push esi
    mov esi, edx
    rep movsb
    pop esi

    ; Zero 128-byte iwi_tx_desc
    mov edi, [iwi_tx_slot]
    shl edi, 7                          ; * 128
    add edi, IWI_TX0_RING
    mov ebx, edi
    xor eax, eax
    mov ecx, 32
    rep stosd

    ; Copy 24B 802.11 header to desc->wh (offset +48)
    lea edi, [ebx + 48]
    mov ecx, 6
    rep movsd

    ; Populate iwi_tx_desc header & metadata
    mov byte [ebx + 0], 0               ; IWI_HDR_TYPE_DATA
    mov byte [ebx + 2], 0x04            ; IWI_HDR_FLAG_IRQ
    mov byte [ebx + 8], 0               ; station = 0
    mov byte [ebx + 12], 0x0B           ; IWI_DATA_CMD_TX
    mov ax, [iwi_tx_len]
    mov [ebx + 14], ax                  ; desc->len
    mov al, 0x20                        ; IWI_DATA_FLAG_NO_WEP
    cmp byte [iwi_ap_chan], 14
    ja .tx_no_sp
    test word [iwi_ap_capinfo], 0x0020
    jz .tx_no_sp
    or al, 0x04                         ; IWI_DATA_FLAG_SHPREAMBLE
.tx_no_sp:
    test byte [ebx + 52], 0x01          ; Addr1 multicast bit?
    jnz .tx_fl_ok
    or al, 0x80                         ; IWI_DATA_FLAG_NEED_ACK (unicast)
.tx_fl_ok:
    mov [ebx + 17], al
    mov dword [ebx + 88], 1             ; nseg = 1
    mov eax, [iwi_tx_buf_phys]
    mov [ebx + 92], eax                 ; seg_addr[0]
    mov ax, [iwi_tx_len]
    mov [ebx + 116], ax                 ; seg_len[0]

    ; Advance TX0 write index & kick hardware
    mov eax, [iwi_tx_slot]
    inc eax
    and eax, IWI_TX_RING_COUNT - 1
    mov [iwi_tx_cur], eax
    mov esi, [iwi_mmio]
    mov [esi + IWI_CSR_TX0_WIDX], eax

    ; Wait up to ~150ms for TX0 read index to catch up
    mov ebp, [pit_ticks]
    add ebp, 15
.w_tx:
    cmp [esi + IWI_CSR_TX0_RIDX], eax
    je .tx_ok
    cmp [pit_ticks], ebp
    jae .tx_stall
    push ecx
    mov ecx, 100
    call iwi_delay_short
    pop ecx
    jmp .w_tx
.tx_ok:
    mov dword [iwi_tx_stall_cnt], 0
    mov eax, [uptime_secs]
    mov [iwi_last_tx_sec], eax
    popad
    ret
.tx_stall:
    inc dword [iwi_tx_stall_cnt]
    mov eax, [uptime_secs]
    mov [iwi_last_tx_sec], eax
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; 4-Way WPA2-PSK EAPOL-Key Handshake (Msg 1 -> Msg 2, Msg 3 -> Msg 4)
; ----------------------------------------------------------------------------
iwi_drain_eapol:
    pushad
    mov esi, [iwi_mmio]
    mov ebx, [esi + IWI_CSR_RX_RIDX]
    mov dword [iwi_rx_consumed], 0
.loop:
    mov eax, [iwi_rx_cur]
    cmp eax, ebx
    je .done
    cmp dword [iwi_rx_consumed], IWI_RX_RING_COUNT
    jae .done
    shl eax, 12
    add eax, IWI_RX_BUFS
    cmp byte [eax + 0], 9               ; IWI_HDR_TYPE_FRAME
    jne .adv

    movzx ecx, word [eax + 26]          ; frame->len
    cmp ecx, 24 + 8 + 99                ; min Data + LLC + EAPOL-Key
    jb .adv
    lea edi, [eax + 28]                 ; 802.11 header
    ; Require Data frame (FC0 & 0x0C == 0x08), not Null (FC0 & 0x40 == 0), FromDS=1, unencrypted
    mov dl, [edi + 0]
    mov dh, dl
    and dl, 0x0C
    cmp dl, 0x08
    jne .adv
    test dh, 0x40
    jnz .adv
    mov dl, [edi + 1]
    mov al, dl
    and al, 0x03
    cmp al, 0x02                        ; FromDS=1, ToDS=0
    jne .adv
    test dl, 0x40                       ; must be unencrypted for EAPOL
    jnz .adv

    ; Header length: 26 if QoS (FC0 & 0x80), else 24
    mov esi, 24
    test dh, 0x80
    jz .hl_ok
    mov esi, 26
.hl_ok:
    add edi, esi                        ; LLC/SNAP pointer
    ; Check AA AA 03 00 00 00 88 8E
    cmp dword [edi + 0], 0x0003AAAA
    jne .adv
    cmp dword [edi + 4], 0x8E880000
    jne .adv

    add edi, 8                          ; EAPOL-Key start
    cmp byte [edi + 1], 3               ; type = EAPOL-Key
    jne .adv
    cmp byte [edi + 4], 2               ; descriptor = RSN (WPA2)
    jne .adv

    mov ax, [edi + 5]                   ; Key Info (BE)
    xchg al, ah                         ; host order
    mov [eap_key_info], ax

    mov dx, ax
    and dx, 0x01C8                      ; Pairwise(0x0008)|Install(0x0040)|Ack(0x0080)|MIC(0x0100)
    cmp dx, 0x0088                      ; Msg 1/4: Pairwise + Ack, no MIC
    je .msg1
    cmp dx, 0x01C8                      ; Msg 3/4: Pairwise + Install + Ack + MIC
    je .msg3
    jmp .adv

.msg1:
    mov dword [iwi_step_ptr], str_iwi_eap_m1
    ; Echo AP's EAPOL protocol version (fallback 2)
    mov al, [edi + 0]
    test al, al
    jnz .ev_ok
    mov al, 2
.ev_ok:
    mov [eap_ver], al
    ; Copy 8B Replay Counter & 32B ANonce
    push edi
    lea esi, [edi + 9]
    mov edi, eap_replay
    mov ecx, 8
    rep movsb
    pop edi
    push edi
    lea esi, [edi + 17]
    mov edi, eap_anonce
    mov ecx, 32
    rep movsb
    pop edi

    ; Generate 32B SNonce from rdtsc + pit_ticks via SHA-1
    rdtsc
    mov [eap_seed + 0], eax
    mov [eap_seed + 4], edx
    mov eax, [pit_ticks]
    mov [eap_seed + 8], eax
    mov dword [eap_seed + 12], 0x4841434B
    mov esi, eap_seed
    mov ecx, 16
    mov edi, eap_snonce
    call sha1_hash
    inc dword [eap_seed + 12]
    mov esi, eap_seed
    mov ecx, 16
    mov edi, eap_hash_tmp
    call sha1_hash
    mov esi, eap_hash_tmp
    mov edi, eap_snonce + 20
    mov ecx, 12
    rep movsb

    ; Derive PTK = KCK[0..15] || KEK[16..31] || TK[32..47]
    mov esi, iwi_ap_bssid
    mov edi, iwi_mac
    mov eax, eap_anonce
    mov ebx, eap_snonce
    call wpa2_derive_ptk

    ; Build 121-byte EAPOL Msg 2/4 in eap_tx_buf
    mov edi, eap_tx_buf
    xor eax, eax
    mov ecx, 32
    rep stosd
    mov al, [eap_ver]
    mov [eap_tx_buf + 0], al            ; echo AP 802.1X version
    mov byte [eap_tx_buf + 1], 3        ; EAPOL-Key
    mov word [eap_tx_buf + 2], 0x7500   ; body len = 117 (BE)
    mov byte [eap_tx_buf + 4], 2        ; RSN Key Descriptor
    mov word [eap_tx_buf + 5], 0x0A01   ; KeyInfo = 0x010A (BE): ver2+Pairwise+MIC
    mov word [eap_tx_buf + 7], 0x0000   ; KeyLen = 0 (IEEE 802.11i Msg 2/4)
    mov esi, eap_replay
    mov edi, eap_tx_buf + 9
    mov ecx, 8
    rep movsb
    mov esi, eap_snonce
    mov edi, eap_tx_buf + 17
    mov ecx, 32
    rep movsb
    mov word [eap_tx_buf + 97], 0x1600  ; KeyDataLen = 22 (BE)
    mov esi, iwi_rsn_ie_active
    mov edi, eap_tx_buf + 99
    mov ecx, 22
    rep movsb

    ; Compute MIC = HMAC-SHA1(KCK, eap_tx_buf, 121)[0..15]
    mov esi, wpa_ptk
    mov eax, 16
    mov edx, eap_tx_buf
    mov ecx, 121
    mov edi, eap_hash_tmp
    call hmac_sha1
    mov esi, eap_hash_tmp
    mov edi, eap_tx_buf + 81
    mov ecx, 16
    rep movsb

    ; Wrap LLC/SNAP + EAPOL Msg 2/4 and TX unencrypted
    mov ecx, 121
    call iwi_tx_eapol_frame
    mov byte [iwi_eapol_stage], 2
    mov dword [iwi_step_ptr], str_iwi_eap_m2
    jmp .adv

.msg3:
    mov dword [iwi_step_ptr], str_iwi_eap_m3
    push edi
    lea esi, [edi + 9]
    mov edi, eap_replay
    mov ecx, 8
    rep movsb
    pop edi

    ; Extract Key Data Len (BE) & unwrap GTK if Encrypted Key Data (0x1000)
    movzx ecx, word [edi + 97]
    xchg cl, ch
    test word [eap_key_info], 0x1000
    jz .build_m4
    cmp ecx, 24
    jb .build_m4
    cmp ecx, 168
    ja .build_m4
    test ecx, 7
    jnz .build_m4
    push edi
    lea edx, [edi + 99]
    mov esi, wpa_ptk + 16               ; KEK
    mov edi, eap_kd_plain
    call aes128_key_unwrap
    pop edi
    jnc .build_m4

    ; Scan KDE TLVs for GTK: DD <len>=22 00 0F AC 01 <keyid> 00 <GTK[16]>
    mov esi, eap_kd_plain
    sub ecx, 8                          ; unwrapped length
    lea ebp, [esi + ecx]
.kde_l:
    cmp esi, ebp
    jae .build_m4
    mov dl, [esi + 0]
    cmp dl, 0xDD
    jne .kde_nx
    movzx eax, byte [esi + 1]
    cmp eax, 22
    jb .kde_nx
    cmp dword [esi + 2], 0x01AC0F00     ; OUI 00:0F:AC type 1 (GTK)
    jne .kde_nx
    mov al, [esi + 6]
    and al, 0x03
    mov [wpa_gtk_id], al
    push esi
    add esi, 8
    mov edi, wpa_gtk
    mov ecx, 16
    rep movsb
    pop esi
    mov byte [iwi_gtk_ok], 1
    jmp .build_m4
.kde_nx:
    cmp dl, 0xDD
    je .kde_adv
    inc esi
    jmp .kde_l
.kde_adv:
    movzx eax, byte [esi + 1]
    lea esi, [esi + eax + 2]
    jmp .kde_l

.build_m4:
    ; Build 99-byte EAPOL Msg 4/4 in eap_tx_buf
    mov edi, eap_tx_buf
    xor eax, eax
    mov ecx, 26
    rep stosd
    mov al, [eap_ver]
    mov [eap_tx_buf + 0], al
    mov byte [eap_tx_buf + 1], 3
    mov word [eap_tx_buf + 2], 0x5F00   ; body len = 95 (BE)
    mov byte [eap_tx_buf + 4], 2
    mov word [eap_tx_buf + 5], 0x0A03   ; KeyInfo = 0x030A (BE): ver2+Pairwise+MIC+Secure
    mov esi, eap_replay
    mov edi, eap_tx_buf + 9
    mov ecx, 8
    rep movsb

    ; Compute MIC = HMAC-SHA1(KCK, eap_tx_buf, 99)[0..15]
    mov esi, wpa_ptk
    mov eax, 16
    mov edx, eap_tx_buf
    mov ecx, 99
    mov edi, eap_hash_tmp
    call hmac_sha1
    mov esi, eap_hash_tmp
    mov edi, eap_tx_buf + 81
    mov ecx, 16
    rep movsb

    mov ecx, 99
    call iwi_tx_eapol_frame

    ; Initialize CCMP TX packet number = 1
    mov dword [iwi_tx_pn + 0], 1
    mov word [iwi_tx_pn + 4], 0
    mov word [iwi_tx_seq], 0
    mov byte [iwi_eapol_stage], 4

.adv:
    call iwi_rx_advance_one
    cmp byte [iwi_eapol_stage], 4
    je .done
    mov esi, [iwi_mmio]
    mov ebx, [esi + IWI_CSR_RX_RIDX]
    jmp .loop

.done:
    popad
    ret

; Helper: wrap eap_tx_buf (ECX bytes) in 802.11 ToDS Data + LLC/SNAP 0x888E and TX
iwi_tx_eapol_frame:
    pushad
    push ecx
    ; Build 24B 802.11 ToDS unencrypted Data header
    mov edi, iwi_tx_hdr
    xor eax, eax
    mov ecx, 6
    rep stosd
    mov byte [iwi_tx_hdr + 0], 0x08     ; Data
    mov byte [iwi_tx_hdr + 1], 0x01     ; ToDS=1 (unencrypted)
    mov esi, iwi_ap_bssid
    mov edi, iwi_tx_hdr + 4             ; A1 = BSSID
    mov ecx, 6
    rep movsb
    mov esi, iwi_mac
    mov edi, iwi_tx_hdr + 10            ; A2 = our MAC
    mov ecx, 6
    rep movsb
    mov esi, iwi_ap_bssid
    mov edi, iwi_tx_hdr + 16            ; A3 = BSSID
    mov ecx, 6
    rep movsb
    mov ax, [iwi_tx_seq]
    shl ax, 4
    mov [iwi_tx_hdr + 22], ax
    inc word [iwi_tx_seq]

    ; LLC/SNAP + EAPOL body
    mov dword [iwi_llc_buf + 0], 0x0003AAAA
    mov dword [iwi_llc_buf + 4], 0x8E880000
    pop ecx
    push ecx
    mov esi, eap_tx_buf
    mov edi, iwi_llc_buf + 8
    rep movsb
    pop ecx
    add ecx, 8
    mov esi, iwi_tx_hdr
    mov edx, iwi_llc_buf
    call iwi_tx_80211
    popad
    ret

; ----------------------------------------------------------------------------
; Ethernet <-> 802.11 + LLC/SNAP + Software AES-128-CCMP Bridge (net.asm)
; ----------------------------------------------------------------------------
; iwi_send_eth: ESI = Ethernet frame (14B hdr + payload), ECX = length
iwi_send_eth:
    pushad
    cmp byte [iwi_active], 1
    jne .done
    cmp ecx, 14
    jb .done
    cmp ecx, 1514
    ja .done

    ; Build 24B 802.11 ToDS Data header
    mov edi, iwi_tx_hdr
    xor eax, eax
    push ecx
    mov ecx, 6
    rep stosd
    pop ecx
    mov byte [iwi_tx_hdr + 0], 0x08     ; Data
    mov byte [iwi_tx_hdr + 1], 0x01     ; ToDS=1
    cmp byte [iwi_ap_has_rsn], 1
    jne .no_prot
    or byte [iwi_tx_hdr + 1], 0x40      ; Protected=1
.no_prot:
    push esi
    push ecx
    mov esi, iwi_ap_bssid
    mov edi, iwi_tx_hdr + 4             ; A1 = BSSID
    mov ecx, 6
    rep movsb
    mov esi, iwi_mac
    mov edi, iwi_tx_hdr + 10            ; A2 = our MAC
    mov ecx, 6
    rep movsb
    pop ecx
    pop esi
    push esi
    push ecx
    mov edi, iwi_tx_hdr + 16            ; A3 = Eth Dst
    mov ecx, 6
    rep movsb
    pop ecx
    pop esi
    mov ax, [iwi_tx_seq]
    shl ax, 4
    mov [iwi_tx_hdr + 22], ax
    inc word [iwi_tx_seq]

    ; Build LLC/SNAP (8B) + Eth payload into iwi_llc_buf
    mov dword [iwi_llc_buf + 0], 0x0003AAAA
    mov word [iwi_llc_buf + 4], 0x0000
    mov ax, [esi + 12]                  ; EtherType (BE)
    mov [iwi_llc_buf + 6], ax
    sub ecx, 14                         ; payload len
    push ecx
    add esi, 14
    mov edi, iwi_llc_buf + 8
    rep movsb
    pop ecx
    add ecx, 8                          ; llc_len

    cmp byte [iwi_ap_has_rsn], 1
    jne .tx_plain

    ; Encrypt with AES-128-CCMP using TK (wpa_ptk + 32)
    push ecx
    mov esi, wpa_ptk + 32
    mov edx, iwi_tx_hdr
    mov ebx, iwi_tx_pn
    mov eax, iwi_llc_buf
    mov edi, iwi_ccmp_buf
    call ccmp_encrypt
    ; Increment 48-bit little-endian PN
    inc dword [iwi_tx_pn + 0]
    jnz .pn_ok
    inc word [iwi_tx_pn + 4]
.pn_ok:
    pop ecx
    add ecx, 16                         ; +8B CCMP hdr +8B MIC
    mov esi, iwi_tx_hdr
    mov edx, iwi_ccmp_buf
    call iwi_tx_80211
    inc dword [nic_tx_cnt]
    popad
    ret

.tx_plain:
    mov esi, iwi_tx_hdr
    mov edx, iwi_llc_buf
    call iwi_tx_80211
    inc dword [nic_tx_cnt]
.done:
    popad
    ret

; iwi_recv_eth: EDI = output Ethernet buffer -> returns ECX = len (or 0)
iwi_recv_eth:
    push eax
    push ebx
    push edx
    push esi
    push edi
    push ebp
    mov [iwi_rx_out], edi
    cmp byte [iwi_active], 1
    jne .none

    mov esi, [iwi_mmio]
    ; Check hardware fatal error / radio-off interrupts immediately
    mov eax, [esi + IWI_CSR_INTR]
    test eax, IWI_INTR_FATAL_ERROR
    jz .chk_rf_int
    mov dword [esi + IWI_CSR_INTR], IWI_INTR_FATAL_ERROR
    inc dword [iwi_fatal_cnt]
    mov byte [wifi_connected], 0
    mov byte [iwi_active], 0
    mov dword [iwi_step_ptr], str_iwi_fatal
    jmp .none
.chk_rf_int:
    test eax, IWI_INTR_RADIO_OFF
    jz .rx_go
    mov dword [esi + IWI_CSR_INTR], IWI_INTR_RADIO_OFF
    mov byte [iwi_rf_on], 0
    mov byte [wifi_rf_on], 0
    mov byte [wifi_connected], 0
    mov byte [iwi_active], 0
    mov dword [iwi_step_ptr], str_iwi_rfkill
    jmp .none
.rx_go:
    mov ebx, [esi + IWI_CSR_RX_RIDX]
    mov dword [iwi_rx_consumed], 0
.loop:
    mov eax, [iwi_rx_cur]
    cmp eax, ebx
    je .none
    cmp dword [iwi_rx_consumed], IWI_RX_RING_COUNT
    jae .none
    shl eax, 12
    add eax, IWI_RX_BUFS

    mov dl, [eax + 0]
    cmp dl, 3                           ; NOTIF
    jne .chk_frm
    mov cl, [eax + 12]
    cmp cl, 10                          ; ASSOCIATION
    jne .chk_bcn_notif
    mov dl, [eax + 16]
    mov [iwi_assoc_state], dl
    cmp dl, 12                          ; anything other than IWI_ASSOCIATED (12) = lost link
    je .adv
    mov byte [wifi_connected], 0
    mov byte [iwi_active], 0
    mov dword [iwi_step_ptr], str_iwi_deassoc
    jmp .adv
.chk_bcn_notif:
    cmp cl, 17                          ; IWI_NOTIF_TYPE_BEACON_STATE
    jne .adv
    cmp dword [eax + 16], 1             ; BEACON_MISSED?
    jne .adv
    cmp dword [eax + 20], 16            ; >= 16 consecutive missed beacons?
    jb .adv
    mov byte [wifi_connected], 0
    mov byte [iwi_active], 0
    mov dword [iwi_step_ptr], str_iwi_bcn_lost
    jmp .adv

.chk_frm:
    cmp dl, 9                           ; IWI_HDR_TYPE_FRAME
    jne .adv
    movzx ecx, word [eax + 26]          ; frame->len
    lea edx, [eax + 28]                 ; 802.11 header ptr
    mov al, [edx + 0]
    mov ah, al
    and al, 0x0C
    cmp al, 0x08                        ; Data frame
    jne .adv
    test ah, 0x40                       ; skip Null Data
    jnz .adv
    mov al, [edx + 1]
    mov ebp, eax                        ; save FC0/FC1
    and al, 0x03
    cmp al, 0x02                        ; FromDS=1, ToDS=0
    jne .adv

    ; Header length: 26 if QoS (FC0 & 0x80), else 24
    mov esi, 24
    test ah, 0x80
    jz .hl_ok
    mov esi, 26
.hl_ok:
    cmp ecx, esi
    jbe .adv
    sub ecx, esi                        ; body len after 802.11 hdr
    lea eax, [edx + esi]                ; body ptr

    inc byte [iwi_rx_data_cnt]
    ; Encrypted?
    test byte [edx + 1], 0x40
    jz .rx_plain
    cmp ecx, 24                         ; 8B CCMP + 8B LLC + 8B MIC min
    jb .adv
    cmp ecx, 1580                       ; cap against 1600 B iwi_llc_buf
    ja .adv
    push esi
    mov esi, wpa_ptk + 32               ; pairwise TK
    test byte [edx + 4], 0x01           ; Addr1 multicast/broadcast -> use GTK
    jz .k_ok
    mov esi, wpa_gtk
.k_ok:
    mov edi, iwi_llc_buf
    push ecx
    push edx
    call ccmp_decrypt                   ; ESI=key, EDX=wh, EAX=ccmp, ECX=len, EDI=out
    pop edx
    pop ecx
    pop esi
    jc .ccmp_ok
    inc byte [iwi_ccmp_fail_cnt]
    jmp .adv                            ; MIC failed
.ccmp_ok:
    inc byte [iwi_ccmp_ok_cnt]
    mov byte [iwi_rx_was_enc], 1
    sub ecx, 16                         ; plaintext length (LLC + payload)
    jmp .check_llc

.rx_plain:
    cmp ecx, 8
    jb .adv
    cmp ecx, 1520
    ja .adv
    push ecx
    push edx
    mov esi, eax
    mov edi, iwi_llc_buf
    rep movsb
    pop edx
    pop ecx
    mov byte [iwi_rx_was_enc], 0
    cmp byte [iwi_ap_has_rsn], 1
    jne .check_llc
    ; On RSN links, permit ONLY unencrypted EAPOL (0x888E) for PTK rekey handshakes
    cmp dword [iwi_llc_buf + 0], 0x0003AAAA
    jne .adv
    cmp dword [iwi_llc_buf + 4], 0x8E880000
    jne .adv

.check_llc:
    cmp ecx, 8
    jb .adv
    cmp dword [iwi_llc_buf + 0], 0x0003AAAA
    jne .adv
    cmp word [iwi_llc_buf + 4], 0x0000
    jne .adv

    ; Refresh RX watchdog timestamp on any valid LLC frame
    push eax
    mov eax, [uptime_secs]
    mov [iwi_last_rx_sec], eax
    pop eax

    ; Handle post-association EAPOL Group Key & Pairwise PTK Rekey cleanly
    cmp word [iwi_llc_buf + 6], 0x8E88  ; EAPOL 0x888E (BE)
    jne .not_eapol_rx
    call iwi_handle_eapol_rekey
    jmp .adv
.not_eapol_rx:

    ; Build Ethernet frame into [iwi_rx_out]
    mov edi, [iwi_rx_out]
    ; Eth Dst = wh.Addr1 (edx+4)
    push ecx
    push edx
    lea esi, [edx + 4]
    mov ecx, 6
    rep movsb
    pop edx
    pop ecx
    ; Eth Src = wh.Addr3 (edx+16)
    push ecx
    lea esi, [edx + 16]
    mov ecx, 6
    rep movsb
    pop ecx
    ; EtherType = iwi_llc_buf[6..7]
    mov ax, [iwi_llc_buf + 6]
    mov [edi], ax
    add edi, 2
    ; Payload
    sub ecx, 8
    push ecx
    mov esi, iwi_llc_buf + 8
    rep movsb
    pop ecx
    add ecx, 14                         ; total Ethernet frame length
    inc dword [nic_rx_cnt]
    call iwi_rx_advance_one
    jmp .ret_ok

.adv:
    call iwi_rx_advance_one
    jmp .loop

.none:
    xor ecx, ecx
.ret_ok:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ebx
    pop eax
    ret

; Handle post-association EAPOL-Key handshakes:
;   - Group Key Handshake Msg 1/2 (GTK rotation)
;   - Pairwise PTK Rekey Msg 1/4 -> Msg 2/4 and Msg 3/4 -> Msg 4/4 (using wpa_ptk_new)
iwi_handle_eapol_rekey:
    pushad
    cmp byte [iwi_ap_has_rsn], 1
    jne .done
    cmp ecx, 8 + 99
    jb .done
    lea edi, [iwi_llc_buf + 8]          ; EAPOL start
    cmp byte [edi + 1], 3               ; EAPOL-Key
    jne .done
    cmp byte [edi + 4], 2               ; RSN Key Descriptor
    jne .done
    mov ax, [edi + 5]                   ; Key Info (BE)
    xchg al, ah
    mov [eap_key_info], ax
    ; Echo AP protocol version (fallback 2) & replay counter
    mov bl, [edi + 0]
    test bl, bl
    jnz .gv_ok
    mov bl, 2
.gv_ok:
    mov [eap_ver], bl
    ; Save key descriptor version bits (low 3 bits, default 2)
    mov bx, ax
    and bx, 0x0007
    test bx, bx
    jnz .kdv_ok
    mov bx, 2
.kdv_ok:
    mov [eap_kd_ver], bx

    push edi
    lea esi, [edi + 9]
    mov edi, eap_replay
    mov ecx, 8
    rep movsb
    pop edi

    ; Classify Group vs Pairwise rekey
    test ax, 0x0008                     ; Pairwise bit?
    jnz .pairwise_rekey

    ; --- Case 1: Group Key Msg 1/2 (Ack|MIC|Secure|Enc = 0x1380) ---
    and ax, 0x1380
    cmp ax, 0x1380
    jne .done
    movzx ecx, word [edi + 97]
    xchg cl, ch
    cmp ecx, 24
    jb .done
    cmp ecx, 168
    ja .done
    test ecx, 7
    jnz .done
    push edi
    lea edx, [edi + 99]
    mov esi, wpa_ptk + 16
    mov edi, eap_kd_plain
    call aes128_key_unwrap
    pop edi
    jnc .done
    call iwi_extract_gtk_from_kde
    ; Build 99-byte Group Key Msg 2/2 (KeyInfo = kdv | MIC(0x0100) | Secure(0x0200))
    mov edi, eap_tx_buf
    xor eax, eax
    mov ecx, 26
    rep stosd
    mov al, [eap_ver]
    mov [eap_tx_buf + 0], al
    mov byte [eap_tx_buf + 1], 3
    mov word [eap_tx_buf + 2], 0x5F00
    mov byte [eap_tx_buf + 4], 2
    mov ax, [eap_kd_ver]
    or ax, 0x0300
    xchg al, ah
    mov [eap_tx_buf + 5], ax
    mov esi, eap_replay
    mov edi, eap_tx_buf + 9
    mov ecx, 8
    rep movsb
    mov esi, wpa_ptk
    mov eax, 16
    mov edx, eap_tx_buf
    mov ecx, 99
    mov edi, eap_hash_tmp
    call hmac_sha1
    mov esi, eap_hash_tmp
    mov edi, eap_tx_buf + 81
    mov ecx, 16
    rep movsb
    mov ecx, 99
    call iwi_tx_eapol_encrypted
    inc dword [iwi_rekey_cnt]
    jmp .done

.pairwise_rekey:
    mov dx, ax
    and dx, 0x01C8                      ; Pairwise|Install|Ack|MIC
    cmp dx, 0x0088                      ; PTK Rekey Msg 1/4
    je .ptk_m1
    cmp dx, 0x01C8                      ; PTK Rekey Msg 3/4
    je .ptk_m3
    jmp .done

.ptk_m1:
    ; Save ANonce from incoming EAPOL Msg 1/4
    push edi
    lea esi, [edi + 17]
    mov edi, eap_anonce
    mov ecx, 32
    rep movsb
    pop edi
    ; Generate fresh SNonce
    rdtsc
    mov [eap_seed + 0], eax
    mov [eap_seed + 4], edx
    mov eax, [pit_ticks]
    mov [eap_seed + 8], eax
    mov dword [eap_seed + 12], 0x524B4559
    mov esi, eap_seed
    mov ecx, 16
    mov edi, eap_snonce
    call sha1_hash
    inc dword [eap_seed + 12]
    mov esi, eap_seed
    mov ecx, 16
    mov edi, eap_hash_tmp
    call sha1_hash
    mov esi, eap_hash_tmp
    mov edi, eap_snonce + 20
    mov ecx, 12
    rep movsb

    ; Preserve active wpa_ptk while deriving candidate into wpa_ptk_new!
    push esi
    push edi
    mov esi, wpa_ptk
    mov edi, eap_ptk_save
    mov ecx, 16
    rep movsd
    pop edi
    pop esi
    mov esi, iwi_ap_bssid
    mov edi, iwi_mac
    mov eax, eap_anonce
    mov ebx, eap_snonce
    call wpa2_derive_ptk                ; writes new PTK to wpa_ptk
    mov esi, wpa_ptk
    mov edi, wpa_ptk_new
    mov ecx, 16
    rep movsd
    mov esi, eap_ptk_save
    mov edi, wpa_ptk
    mov ecx, 16
    rep movsd

    ; Build 121-byte Msg 2/4 signed with wpa_ptk_new KCK
    mov edi, eap_tx_buf
    xor eax, eax
    mov ecx, 32
    rep stosd
    mov al, [eap_ver]
    mov [eap_tx_buf + 0], al
    mov byte [eap_tx_buf + 1], 3
    mov word [eap_tx_buf + 2], 0x7500
    mov byte [eap_tx_buf + 4], 2
    mov ax, [eap_kd_ver]
    or ax, 0x0108                       ; Pairwise | MIC
    xchg al, ah
    mov [eap_tx_buf + 5], ax
    mov esi, eap_replay
    mov edi, eap_tx_buf + 9
    mov ecx, 8
    rep movsb
    mov esi, eap_snonce
    mov edi, eap_tx_buf + 17
    mov ecx, 32
    rep movsb
    mov word [eap_tx_buf + 97], 0x1600
    mov esi, iwi_rsn_ie_active
    mov edi, eap_tx_buf + 99
    mov ecx, 22
    rep movsb
    mov esi, wpa_ptk_new
    mov eax, 16
    mov edx, eap_tx_buf
    mov ecx, 121
    mov edi, eap_hash_tmp
    call hmac_sha1
    mov esi, eap_hash_tmp
    mov edi, eap_tx_buf + 81
    mov ecx, 16
    rep movsb
    mov ecx, 121
    cmp byte [iwi_rx_was_enc], 1
    jne .tx_m2_plain
    call iwi_tx_eapol_encrypted
    jmp .done
.tx_m2_plain:
    call iwi_tx_eapol_frame
    jmp .done

.ptk_m3:
    ; Unwrap GTK (if encrypted KDE present) using wpa_ptk_new KEK
    movzx ecx, word [edi + 97]
    xchg cl, ch
    test word [eap_key_info], 0x1000
    jz .m3_send
    cmp ecx, 24
    jb .m3_send
    cmp ecx, 168
    ja .m3_send
    test ecx, 7
    jnz .m3_send
    push edi
    lea edx, [edi + 99]
    mov esi, wpa_ptk_new + 16
    mov edi, eap_kd_plain
    call aes128_key_unwrap
    pop edi
    jnc .m3_send
    call iwi_extract_gtk_from_kde

.m3_send:
    ; Build 99-byte Msg 4/4 signed with wpa_ptk_new KCK
    mov edi, eap_tx_buf
    xor eax, eax
    mov ecx, 26
    rep stosd
    mov al, [eap_ver]
    mov [eap_tx_buf + 0], al
    mov byte [eap_tx_buf + 1], 3
    mov word [eap_tx_buf + 2], 0x5F00
    mov byte [eap_tx_buf + 4], 2
    mov ax, [eap_kd_ver]
    or ax, 0x0308                       ; Pairwise | MIC | Secure
    xchg al, ah
    mov [eap_tx_buf + 5], ax
    mov esi, eap_replay
    mov edi, eap_tx_buf + 9
    mov ecx, 8
    rep movsb
    mov esi, wpa_ptk_new
    mov eax, 16
    mov edx, eap_tx_buf
    mov ecx, 99
    mov edi, eap_hash_tmp
    call hmac_sha1
    mov esi, eap_hash_tmp
    mov edi, eap_tx_buf + 81
    mov ecx, 16
    rep movsb
    ; Transmit Msg 4/4 under CURRENT TK before swapping in wpa_ptk_new!
    mov ecx, 99
    cmp byte [iwi_rx_was_enc], 1
    jne .tx_m4_plain
    call iwi_tx_eapol_encrypted
    jmp .m3_install
.tx_m4_plain:
    call iwi_tx_eapol_frame
.m3_install:
    mov esi, wpa_ptk_new
    mov edi, wpa_ptk
    mov ecx, 12                         ; 48 bytes (KCK + KEK + TK)
    rep movsd
    mov dword [iwi_tx_pn + 0], 1
    mov word [iwi_tx_pn + 4], 0
    mov word [iwi_tx_seq], 0
    inc dword [iwi_rekey_cnt]
.done:
    popad
    ret

; Helper: scan unwrapped eap_kd_plain (ECX = wrapped len) for GTK KDE
iwi_extract_gtk_from_kde:
    pushad
    mov esi, eap_kd_plain
    sub ecx, 8
    lea ebp, [esi + ecx]
.gk_l:
    cmp esi, ebp
    jae .done
    mov dl, [esi + 0]
    cmp dl, 0xDD
    jne .gk_nx
    movzx eax, byte [esi + 1]
    cmp eax, 22
    jb .gk_nx
    cmp dword [esi + 2], 0x01AC0F00
    jne .gk_nx
    mov al, [esi + 6]
    and al, 0x03
    mov [wpa_gtk_id], al
    push esi
    add esi, 8
    mov edi, wpa_gtk
    mov ecx, 16
    rep movsb
    pop esi
    mov byte [iwi_gtk_ok], 1
    jmp .done
.gk_nx:
    cmp dl, 0xDD
    je .gk_adv
    inc esi
    jmp .gk_l
.gk_adv:
    movzx eax, byte [esi + 1]
    lea esi, [esi + eax + 2]
    jmp .gk_l
.done:
    popad
    ret

; Helper: send eap_tx_buf (ECX bytes) encrypted with active TK (wpa_ptk + 32)
iwi_tx_eapol_encrypted:
    pushad
    push ecx
    mov edi, iwi_tx_hdr
    xor eax, eax
    mov ecx, 6
    rep stosd
    mov byte [iwi_tx_hdr + 0], 0x08
    mov byte [iwi_tx_hdr + 1], 0x41     ; ToDS=1 | Protected=1
    mov esi, iwi_ap_bssid
    mov edi, iwi_tx_hdr + 4
    mov ecx, 6
    rep movsb
    mov esi, iwi_mac
    mov edi, iwi_tx_hdr + 10
    mov ecx, 6
    rep movsb
    mov esi, iwi_ap_bssid
    mov edi, iwi_tx_hdr + 16
    mov ecx, 6
    rep movsb
    mov ax, [iwi_tx_seq]
    shl ax, 4
    mov [iwi_tx_hdr + 22], ax
    inc word [iwi_tx_seq]

    mov dword [iwi_llc_buf + 0], 0x0003AAAA
    mov dword [iwi_llc_buf + 4], 0x8E880000
    pop ecx
    push ecx
    mov esi, eap_tx_buf
    mov edi, iwi_llc_buf + 8
    rep movsb
    pop ecx
    add ecx, 8                          ; LLC + EAPOL body
    push ecx
    mov esi, wpa_ptk + 32
    mov edx, iwi_tx_hdr
    mov ebx, iwi_tx_pn
    mov eax, iwi_llc_buf
    mov edi, iwi_ccmp_buf
    call ccmp_encrypt
    inc dword [iwi_tx_pn + 0]
    jnz .gpn_ok
    inc word [iwi_tx_pn + 4]
.gpn_ok:
    pop ecx
    add ecx, 16                         ; +8B CCMP hdr +8B MIC
    mov esi, iwi_tx_hdr
    mov edx, iwi_ccmp_buf
    call iwi_tx_80211
    popad
    ret

; ----------------------------------------------------------------------------
; iwi_tick_1hz: Self-healing Wi-Fi watchdog, idle keepalive, DHCP renew & reconnect
; ----------------------------------------------------------------------------
iwi_tick_1hz:
    pushad
    cmp byte [iwi_present], 1
    jne .done
    cmp byte [nic_present], 1
    je .done

    ; Poll live RF-Kill hardware switch
    mov esi, [iwi_mmio]
    test esi, esi
    jz .done
    mov eax, [esi + IWI_CSR_IO]
    mov [wifi_hw_reg], eax
    test eax, IWI_IO_RADIO_ENABLED
    jnz .rf_is_on
    mov byte [iwi_rf_on], 0
    mov byte [wifi_rf_on], 0
    cmp byte [iwi_active], 1
    jne .done
    mov byte [iwi_active], 0
    mov byte [wifi_connected], 0
    mov dword [iwi_step_ptr], str_iwi_rfkill
    jmp .done
.rf_is_on:
    mov byte [iwi_rf_on], 1
    mov byte [wifi_rf_on], 1

    cmp byte [async_net_busy], 1
    jne .no_an_busy
    mov eax, [uptime_secs]
    mov [iwi_last_rx_sec], eax
    mov [iwi_last_tx_sec], eax
    jmp .done
.no_an_busy:

    cmp byte [iwi_active], 1
    jne .try_reconn

    ; --- Connected Watchdog ---
    cmp dword [iwi_tx_stall_cnt], 3
    jae .drop_link
    mov eax, [uptime_secs]
    sub eax, [iwi_last_rx_sec]
    cmp eax, 65
    jae .drop_link

    ; Idle keepalive: send ARP probe every 20s of TX silence (when no active stream/SSH)
    cmp byte [ssh_tcp_open], 1
    je .done
    cmp byte [hkav_active], 1
    je .done
    mov eax, [uptime_secs]
    sub eax, [iwi_last_tx_sec]
    cmp eax, 20
    jb .chk_dhcp_renew
    call net_send_gw_arp_probe
    mov eax, [uptime_secs]
    mov [iwi_last_tx_sec], eax
    jmp .done

.chk_dhcp_renew:
    cmp byte [dhcp_ok], 1
    jne .done
    mov eax, [dhcp_lease_secs]
    shr eax, 1                          ; T1 = lease / 2
    cmp eax, 300
    jae .t1_ok
    mov eax, 300
.t1_ok:
    mov ebx, [uptime_secs]
    sub ebx, [dhcp_acquired_sec]
    cmp ebx, eax
    jb .done
    call net_dhcp_acquire
    jmp .done

.drop_link:
    mov byte [iwi_active], 0
    mov byte [wifi_connected], 0
    mov dword [iwi_step_ptr], str_iwi_reconn
    mov dword [iwi_reconn_next_sec], 0
    jmp .done

.try_reconn:
    cmp byte [iwi_want_connect], 1
    jne .done
    cmp byte [active_modal], DLG_NONE
    jne .done
    cmp byte [pen_cal_mode], 0
    jne .done
    mov eax, [uptime_secs]
    cmp eax, [iwi_reconn_next_sec]
    jb .done
    mov dword [iwi_step_ptr], str_iwi_reconn
    call iwi_probe_init
    cmp byte [wifi_connected], 1
    jne .rc_fail
    call net_dhcp_acquire
    mov dword [iwi_reconn_backoff], 3
    mov dword [iwi_tx_stall_cnt], 0
    mov eax, [uptime_secs]
    mov [iwi_last_rx_sec], eax
    mov [iwi_last_tx_sec], eax
    inc dword [iwi_reconn_cnt]
    mov byte [gui_full_dirty], 1
    jmp .done
.rc_fail:
    mov eax, [iwi_reconn_backoff]
    shl eax, 1
    cmp eax, 30
    jbe .bo_ok
    mov eax, 30
.bo_ok:
    mov [iwi_reconn_backoff], eax
    add eax, [uptime_secs]
    mov [iwi_reconn_next_sec], eax
.done:
    popad
    ret

; Format compact live association + EAPOL + DHCP + CCMP telemetry (46 chars)
; "ch:06 au:09 as:0C eap:4 gtk:1 dh:3 ok:00 er:00"
iwi_format_dbg_line:
    pushad
    mov edi, iwi_dbg_buf
    mov dword [edi], "ch:"
    add edi, 3
    mov al, [iwi_ap_chan]
    call fmt_hex8_raw
    add edi, 2
    mov dword [edi], " au:"
    add edi, 4
    mov al, [iwi_auth_state]
    call fmt_hex8_raw
    add edi, 2
    mov dword [edi], " as:"
    add edi, 4
    mov al, [iwi_assoc_state]
    call fmt_hex8_raw
    add edi, 2
    mov dword [edi], " eap"
    add edi, 4
    mov byte [edi], ':'
    inc edi
    mov al, [iwi_eapol_stage]
    add al, '0'
    mov [edi], al
    inc edi
    mov dword [edi], " gtk"
    add edi, 4
    mov byte [edi], ':'
    inc edi
    mov al, [iwi_gtk_ok]
    add al, '0'
    mov [edi], al
    inc edi
    mov dword [edi], " dh:"
    add edi, 4
    mov al, [dhcp_stage]
    add al, '0'
    mov [edi], al
    inc edi
    mov dword [edi], " ok:"
    add edi, 4
    mov al, [iwi_ccmp_ok_cnt]
    call fmt_hex8_raw
    add edi, 2
    mov dword [edi], " er:"
    add edi, 4
    mov al, [iwi_ccmp_fail_cnt]
    call fmt_hex8_raw
    add edi, 2
    mov dword [edi], " rc:"
    add edi, 4
    mov al, byte [iwi_reconn_cnt]
    call fmt_hex8_raw
    add edi, 2
    mov dword [edi], " rk:"
    add edi, 4
    mov al, byte [iwi_rekey_cnt]
    call fmt_hex8_raw
    add edi, 2
    mov byte [edi], 0
    popad
    ret

; ----------------------------------------------------------------------------
; iwi2915 State & Strings
; ----------------------------------------------------------------------------
iwi_present:        db 0
iwi_active:         db 0
iwi_fw_loaded:      db 0
iwi_rf_known:       db 0
iwi_rf_on:          db 0
iwi_scan_only_mode: db 0
iwi_scan_done:      db 0
iwi_found_target:   db 0
iwi_found_direct:   db 0
iwi_assoc_ok:       db 0
iwi_eapol_stage:    db 0
iwi_ap_count:       db 0
iwi_ap_chan:        db 1
iwi_ap_rssi:        db 60
iwi_ap_has_rsn:     db 0
iwi_ap_nrates:      db 0
iwi_ap_rates:       times 12 db 0
iwi_ap_intval:      dw 100
iwi_ap_capinfo:     dw 0x0411
iwi_ap_group_cipher: dd 0x04AC0F00      ; default CCMP 00:0F:AC:04
iwi_ap_bssid:       times 6 db 0
iwi_ap_tstamp:      times 8 db 0
iwi_mac:            times 6 db 0

iwi_cmd_fail_id:    db 0
iwi_auth_state:     db 0xFF
iwi_assoc_state:    db 0xFF
iwi_assoc_status:   dw 0
iwi_last_notif:     db 0
iwi_gtk_ok:         db 0
iwi_rx_data_cnt:    db 0
iwi_ccmp_ok_cnt:    db 0
iwi_ccmp_fail_cnt:  db 0
eap_ver:            db 2
eap_kd_ver:         dw 2
iwi_rx_was_enc:     db 0
iwi_want_connect:   db 0
iwi_last_rx_sec:    dd 0
iwi_last_tx_sec:    dd 0
iwi_tx_stall_cnt:   dd 0
iwi_fatal_cnt:      dd 0
iwi_reconn_cnt:     dd 0
iwi_rekey_cnt:      dd 0
iwi_reconn_backoff: dd 3
iwi_reconn_next_sec: dd 0
eap_ptk_save:       times 64 db 0
iwi_dbg_buf:        times 64 db 0

bcn_ssid_len:       db 0
bcn_rx_chan:        db 0
bcn_chan:           db 0
bcn_rssi:           db 0
bcn_has_rsn:        db 0
bcn_nrates:         db 0
bcn_rates:          times 12 db 0
bcn_group_cipher:   dd 0x04AC0F00
bcn_ssid:           times 36 db 0

iwi_mmio:           dd 0
iwi_cmd_cur:        dd 0
iwi_tx_cur:         dd 0
iwi_rx_cur:         dd 0
iwi_rx_slot:        dd 0
iwi_rx_pkt:         dd 0
iwi_rx_consumed:    dd 0
iwi_rx_out:         dd 0
iwi_tx_slot:        dd 0
iwi_tx_len:         dd 0
iwi_tx_buf_phys:    dd 0
iwi_tx_seq:         dw 0
iwi_tx_pn:          db 1,0,0,0,0,0
iwi_fw_next_p:      dd 0
iwi_fw_sentinel:    dd 0
iwi_step_ptr:       dd str_iwi_none

eap_key_info:       dw 0
eap_replay:         times 8 db 0
eap_anonce:         times 32 db 0
eap_snonce:         times 32 db 0
eap_seed:           times 16 db 0
eap_hash_tmp:       times 20 db 0
wpa_gtk:            times 16 db 0
wpa_gtk_id:         db 0

iwi_tx_hdr:         times 32 db 0
iwi_rsn_ie_active:  times 22 db 0

iwi_5ghz_chans:
    db 36, 40, 44, 48, 149, 153, 157, 161

iwi_rates_11g:
    db 2, 12, 1, 0
    db 0x82,0x84,0x8B,0x96,0x24,0x30,0x48,0x6C,0x0C,0x12,0x18,0x60

iwi_rates_11a:
    db 0, 8, 1, 0
    db 0x8C,0x12,0x98,0x24,0xB0,0x48,0x60,0x6C,0x00,0x00,0x00,0x00

iwi_rsn_ie_tpl:
    db 48, 20, 1, 0
    db 0x00, 0x0F, 0xAC, 0x04           ; group cipher (replaced from AP beacon)
    db 1, 0, 0x00, 0x0F, 0xAC, 0x04     ; pairwise CCMP
    db 1, 0, 0x00, 0x0F, 0xAC, 0x02     ; AKM PSK
    db 0, 0                             ; RSN caps

str_iwi_none:       db "No 2200BG/2915ABG card", 0
str_iwi_rfkill:     db "RF-KILL OFF (press Fn+F5)", 0
str_iwi_nofw:       db "Missing ipw2200-bss.fw", 0
str_iwi_rst:        db "Resetting hardware...", 0
str_iwi_rst_err:    db "ERR: Hardware reset timeout", 0
str_iwi_bootfw:     db "Loading boot firmware...", 0
str_iwi_bfw_err:    db "ERR: Boot FW init failed", 0
str_iwi_ucode:      db "Loading microcode...", 0
str_iwi_uc_err:     db "ERR: Microcode init failed", 0
str_iwi_mainfw:     db "Loading main firmware...", 0
str_iwi_mfw_err:    db "ERR: Main FW init failed", 0
str_iwi_cfg:        db "Configuring radio...", 0
str_iwi_scan:       db "Scanning 2.4+5GHz APs...", 0
str_iwi_scandone:   db "Scan complete.", 0
str_iwi_noap:       db "FW OK: SSID not in range", 0
str_iwi_assoc:      db "Associating (WPA2-RSN)...", 0
str_iwi_assoc_f:    db "ERR: Assoc timed out", 0
str_iwi_eapol:      db "WPA2 4-way handshake...", 0
str_iwi_eap_m1:     db "WPA2 EAPOL M1 -> M2...", 0
str_iwi_eap_m2:     db "WPA2 EAPOL M2 sent...", 0
str_iwi_eap_m3:     db "WPA2 EAPOL M3 -> M4...", 0
str_iwi_eap_f:      db "ERR: EAPOL timed out", 0
str_iwi_deassoc:    db "Deassociated from AP", 0
str_iwi_fatal:      db "ERR: Fatal card IRQ, resetting", 0
str_iwi_bcn_lost:   db "Lost AP beacons, reconnecting", 0
str_iwi_reconn:     db "Auto-reconnecting Wi-Fi...", 0
str_iwi_conn:       db "CONNECTED (WPA2-AES)", 0
