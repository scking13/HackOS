; ============================================================================
; HackOS Kernel - Wi-Fi Startup Profile & Hardware Probe
; ============================================================================
; Hardcoded startup profile: barnlink / cedargrove
; Scans discovered PCI devices for ThinkPad X41 Tablet Wi-Fi hardware:
;   - Intel PRO/Wireless 2200BG (8086:4220) / 2915ABG (8086:4223/4224)
;     Reads BAR0 + 0x0024 (IPW_GP_CNTRL) bit 27 for real RF-Kill switch state.
;   - Atheros AR5212/5213 (168C:1014 IBM / 168C:0013)
;     Reads BAR0 + 0x4020 (AR5K_SREV) silicon revision register.
; Note: Full 802.11 + WPA2-PSK association requires card firmware (ipw2200.fw
; or ath5k HAL) + crypto stack. wifi_connected stays 0 until truly associated.
; ============================================================================

wifi_init:
    pushad
    mov byte [wifi_found], 0
    mov byte [wifi_connected], 0
    mov byte [wifi_rf_known], 0
    mov byte [wifi_rf_on], 0
    mov dword [wifi_bar0], 0
    mov word [wifi_vendor], 0
    mov word [wifi_device], 0
    mov byte [wifi_irq], 0
    mov byte [wifi_type], 0             ; 0=none, 1=intel, 2=atheros, 3=other
    mov dword [wifi_hw_reg], 0
    mov dword [wifi_status_ptr], str_wifi_none
    mov byte [eth_found], 0

    mov ecx, [pci_count]
    test ecx, ecx
    jz .done
    mov edi, PCI_TABLE_ADDR
.scan:
    mov ax, [edi + PE_VENDOR]
    mov bx, [edi + PE_DEVICE]

    ; Track wired Ethernet if present
    cmp byte [edi + PE_CLASS], 0x02
    jne .chk_intel
    cmp byte [edi + PE_SUBCLASS], 0x00
    jne .chk_intel
    mov byte [eth_found], 1
    mov [eth_entry_ptr], edi

.chk_intel:
    cmp ax, 0x8086
    jne .chk_ath
    cmp bx, 0x4220
    je .found_intel
    cmp bx, 0x4223
    je .found_intel
    cmp bx, 0x4224
    je .found_intel
    jmp .chk_class

.chk_ath:
    cmp ax, 0x168C
    jne .chk_class
    cmp bx, 0x0013
    je .found_ath
    cmp bx, 0x1014
    je .found_ath

.chk_class:
    cmp byte [edi + PE_CLASS], 0x02
    jne .next
    cmp byte [edi + PE_SUBCLASS], 0x80
    jne .next
    ; Generic wireless controller
    mov byte [wifi_found], 1
    mov byte [wifi_type], 3
    mov [wifi_vendor], ax
    mov [wifi_device], bx
    mov eax, [edi + PE_BAR0]
    mov [wifi_bar0], eax
    mov al, [edi + PE_IRQ]
    mov [wifi_irq], al
    mov dword [wifi_status_ptr], str_wifi_generic
    jmp .next

.found_intel:
    mov byte [wifi_found], 1
    mov byte [wifi_type], 1
    mov [wifi_vendor], ax
    mov [wifi_device], bx
    mov al, [edi + PE_IRQ]
    mov [wifi_irq], al
    mov eax, [edi + PE_BAR0]
    mov [wifi_bar0], eax
    mov dword [wifi_status_ptr], str_wifi_intel
    ; Enable Mem+BusMaster and read IPW_GP_CNTRL (BAR0 + 0x0024) bit 27
    test eax, eax
    jz .next
    push ebx
    push ecx
    mov bl, [edi + PE_BUS]
    mov bh, [edi + PE_SLOT]
    mov cl, [edi + PE_FUNC]
    call pci_enable_mem_bm
    pop ecx
    pop ebx
    mov eax, [edi + PE_BAR0]
    mov eax, [eax + 0x0030]             ; IWI_CSR_IO
    mov [wifi_hw_reg], eax
    mov byte [wifi_rf_known], 1
    test eax, 0x00010000                ; bit 16: 1 = RADIO ON, 0 = HW RF-KILL OFF
    jz .next
    mov byte [wifi_rf_on], 1
    jmp .next

.found_ath:
    mov byte [wifi_found], 1
    mov byte [wifi_type], 2
    mov [wifi_vendor], ax
    mov [wifi_device], bx
    mov al, [edi + PE_IRQ]
    mov [wifi_irq], al
    mov eax, [edi + PE_BAR0]
    mov [wifi_bar0], eax
    mov dword [wifi_status_ptr], str_wifi_ath
    test eax, eax
    jz .next
    push ebx
    push ecx
    mov bl, [edi + PE_BUS]
    mov bh, [edi + PE_SLOT]
    mov cl, [edi + PE_FUNC]
    call pci_enable_mem_bm
    pop ecx
    pop ebx
    mov eax, [edi + PE_BAR0]
    mov eax, [eax + 0x4020]             ; AR5K_SREV
    mov [wifi_hw_reg], eax
    jmp .next

.next:
    add edi, PCI_ENTRY_SZ
    dec ecx
    jnz .scan

.done:
    popad
    ret

; Play the Wi-Fi success chime (also wired to Diagnostics test button)
wifi_test_chime:
    push esi
    mov esi, melody_wifi_ok
    call sound_play_melody
    pop esi
    ret

; Recompute wifi_pmk from current wifi_pass/wifi_ssid using 4096-iter PBKDF2-HMAC-SHA1
wifi_recompute_pmk:
    pushad
    mov esi, wifi_pass
    mov eax, [wifi_pass_len]
    mov edx, wifi_ssid
    mov ecx, [wifi_ssid_len]
    mov ebx, 4096
    mov edi, wifi_pmk
    call wpa2_pbkdf2_sha1
    popad
    ret

; Recompute PMK, reconnect Intel 2915ABG, and run DHCP if associated
wifi_apply_and_connect:
    pushad
    mov byte [iwi_want_connect], 1
    mov dword [iwi_reconn_backoff], 3
    call wifi_recompute_pmk
    call fs_save_wifi
    call iwi_probe_init
    cmp byte [wifi_connected], 1
    jne .done
    call net_dhcp_acquire
.done:
    mov byte [gui_full_dirty], 1
    popad
    ret

; Write '*' * min(wifi_pass_len, 30) into EDI (NUL-terminated)
wifi_format_masked_pass:
    pushad
    mov ecx, [wifi_pass_len]
    cmp ecx, 30
    jbe .len_ok
    mov ecx, 30
.len_ok:
    mov al, '*'
    rep stosb
    mov byte [edi], 0
    popad
    ret

; ----------------------------------------------------------------------------
; Wi-Fi Profile & State (mutable, case-sensitive)
; ----------------------------------------------------------------------------
wifi_ssid:          db "Barnlink"
                    times 36 - ($ - wifi_ssid) db 0
wifi_ssid_len:      dd 8
wifi_pass:          db "cedargrove"
                    times 68 - ($ - wifi_pass) db 0
wifi_pass_len:      dd 10

wifi_found:         db 0
wifi_connected:     db 0
wifi_type:          db 0
wifi_rf_known:      db 0
wifi_rf_on:         db 0
wifi_irq:           db 0
wifi_vendor:        dw 0
wifi_device:        dw 0
wifi_bar0:          dd 0
wifi_hw_reg:        dd 0
wifi_status_ptr:    dd str_wifi_none

eth_found:          db 0
eth_entry_ptr:      dd 0

str_wifi_none:      db "No Wi-Fi PCI card detected", 0
str_wifi_intel:     db "Intel 2200BG: Needs ipw2200.fw + WPA2", 0
str_wifi_ath:       db "Atheros AR5212: Ready for ath5k + WPA2", 0
str_wifi_generic:   db "Wi-Fi card found: Driver needed", 0
