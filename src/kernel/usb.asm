; ============================================================================
; HackOS Kernel - Shared UHCI/EHCI USB Host Controller & Enumeration (v0.21)
; ============================================================================
; Promotes the proven ICH6-M / PIIX3 UHCI+EHCI driver from btprobe/uhci.c into
; Ring 0 so USB Mass Storage flash drives, USB HID keyboards/mice/gamepads,
; and Bluetooth A2DP dongles coexist cleanly on real ThinkPad X41T & QEMU.
;
; Memory Layout:
;   USB_DMA_BASE   (0x00900000, 64 KB aligned):
;     +0x0000..+0x7FFF: 4 x 8 KB UHCI controller slices
;       +0x0000: Frame list (1024 x 4 = 4096 B)
;       +0x1000: QH_ASYNC (16 B)
;       +0x1010: QH_INTR  (16 B)
;       +0x1020: QH_BULK  (16 B)
;       +0x1100: TD_CTRL  (32 B)
;       +0x1140: TD_BULK  (16 x 32 B = 512 B)
;       +0x1400: CTRL_SETUP (16 B)
;       +0x1440: CTRL_BUF   (1024 B)
;       +0x1840: INTR_TDS   (4 x 32 B = 128 B)
;       +0x1900: INTR_BUFS  (4 x 16 B = 64 B)
;     +0x8000..+0xFFFF: 32 KB USB MSC Bulk DMA bounce buffer
;   USB_STATE_BASE (0x00910000, 16 KB):
;     +0x0000: usb_ctrls (8 x 32 B = 256 B)
;     +0x0200: usb_devs  (8 x 64 B = 512 B)
;     +0x0600: usb_desc_buf (512 B config descriptor scratch)
;     +0x0800: usb_msc_state (4 x 64 B = 256 B)
;     +0x0A00: usb_hid_state (8 x 32 B = 256 B)
; ============================================================================

USB_MAX_CTRLS       equ 8
USB_MAX_UHCI        equ 4
USB_MAX_DEVS        equ 8
USB_SLOT_STRIDE     equ 0x2000

USB_OFF_FL          equ 0x0000
USB_OFF_QH_ASYNC    equ 0x1000
USB_OFF_QH_INTR     equ 0x1010          ; 4 x 16 B (0x1010..0x104F)
USB_OFF_QH_BULK     equ 0x1050
USB_OFF_TD_CTRL     equ 0x1100
USB_OFF_TD_BULK     equ 0x1140
USB_OFF_CTRL_SETUP  equ 0x1400
USB_OFF_CTRL_BUF    equ 0x1440
USB_OFF_INTR_TD     equ 0x1840
USB_OFF_INTR_BUF    equ 0x1900
USB_MSC_BOUNCE      equ (USB_DMA_BASE + 0x8000)

USB_CTRLS_ADDR      equ (USB_STATE_BASE + 0x0000)
USB_DEVS_ADDR       equ (USB_STATE_BASE + 0x0200)
USB_DESC_BUF        equ (USB_STATE_BASE + 0x0600)
USB_MSC_STATE       equ (USB_STATE_BASE + 0x0800)
USB_HID_STATE       equ (USB_STATE_BASE + 0x0A00)

; UHCI registers
UHCI_USBCMD         equ 0x00
UHCI_USBSTS         equ 0x02
UHCI_USBINTR        equ 0x04
UHCI_FRNUM          equ 0x06
UHCI_FRBASEADD      equ 0x08
UHCI_SOFMOD         equ 0x0C
UHCI_PORTSC1        equ 0x10
UHCI_PORTSC2        equ 0x12

; UHCI Link Pointer & TD bits
UHCI_LP_TERM        equ 0x00000001
UHCI_LP_QH          equ 0x00000002
UHCI_TD_ACTIVE      equ 0x00800000
UHCI_TD_STALLED     equ 0x00400000
UHCI_TD_ERR_MASK    equ 0x007E0000
UHCI_TD_LS          equ 0x04000000
UHCI_TD_CERR3       equ 0x18000000
UHCI_TD_SPD         equ 0x20000000

UHCI_PID_OUT        equ 0xE1
UHCI_PID_IN         equ 0x69
UHCI_PID_SETUP      equ 0x2D

; Controller struct (32 bytes)
UC_SZ               equ 32
UC_PRESENT          equ 0x00            ; db
UC_IS_EHCI          equ 0x01            ; db
UC_BUS              equ 0x02            ; db
UC_SLOT             equ 0x03            ; db
UC_FUNC             equ 0x04            ; db
UC_UHCI_SLOT        equ 0x05            ; db (0..3)
UC_N_PORTS          equ 0x06            ; db
UC_RUNNING          equ 0x07            ; db
UC_VID              equ 0x08            ; dw
UC_PID              equ 0x0A            ; dw
UC_IO_BASE          equ 0x0C            ; dw
UC_PORT_MASK        equ 0x0E            ; db (connected bitmask)
UC_BAR0             equ 0x10            ; dd (EHCI MMIO)

; Device kind constants
USB_KIND_UNKNOWN    equ 0
USB_KIND_MSC        equ 1
USB_KIND_HID_KBD    equ 2
USB_KIND_HID_MOUSE  equ 3
USB_KIND_HID_PAD    equ 4
USB_KIND_BT_HCI     equ 5

; Device struct (64 bytes)
UD_SZ               equ 64
UD_PRESENT          equ 0x00            ; db
UD_CTRL_IDX         equ 0x01            ; db
UD_PORT             equ 0x02            ; db (0 or 1)
UD_ADDR             equ 0x03            ; db (1..127)
UD_LOW_SPEED        equ 0x04            ; db
UD_KIND             equ 0x05            ; db (USB_KIND_*)
UD_MPS0             equ 0x06            ; db
UD_CFG_VAL          equ 0x07            ; db
UD_VID              equ 0x08            ; dw
UD_PID              equ 0x0A            ; dw
UD_EP_IN            equ 0x0C            ; db (addr|0x80)
UD_EP_IN_MPS        equ 0x0D            ; db
UD_EP_OUT           equ 0x0E            ; db (addr)
UD_EP_OUT_MPS       equ 0x0F            ; db
UD_EP_INTR          equ 0x10            ; db (addr|0x80)
UD_EP_INTR_MPS      equ 0x11            ; db
UD_DEV_CLASS        equ 0x12            ; db
UD_DEV_SUBCLASS     equ 0x13            ; db
UD_TOG_IN           equ 0x14            ; db
UD_TOG_OUT          equ 0x15            ; db
UD_TOG_INTR         equ 0x16            ; db
UD_INTF_NUM         equ 0x17            ; db
UD_UHCI_SLOT        equ 0x18            ; db (0..3)
UD_DRIVE_SLOT       equ 0x19            ; db (0xFF or ata_drive_table index)
UD_INTR_IDX         equ 0x1A            ; db (0..3 or 0xFF)
UD_INTR_ARMED       equ 0x1B            ; db

; ----------------------------------------------------------------------------
; usb_init: discovers EHCI/UHCI PCI controllers, hands off EHCI, enumerates ports
; ----------------------------------------------------------------------------
usb_init:
    pushad
    ; Zero DMA slab (64 KB) and state tables (16 KB)
    mov edi, USB_DMA_BASE
    xor eax, eax
    mov ecx, 65536 / 4
    rep stosd
    mov edi, USB_STATE_BASE
    mov ecx, 16384 / 4
    rep stosd

    mov byte [usb_ctrl_cnt], 0
    mov byte [usb_dev_cnt], 0
    mov byte [usb_uhci_slots], 0
    mov byte [usb_next_addr], 1
    mov dword [usb_hp_last_tick], 0

    call usb_msc_init
    call usb_hid_init

    ; Scan PCI_TABLE_ADDR for EHCI first (class 0x0C, subclass 0x03, progif 0x20)
    mov ecx, [pci_count]
    test ecx, ecx
    jz .done
    mov esi, PCI_TABLE_ADDR
.pe_loop:
    cmp byte [esi + PE_CLASS], 0x0C
    jne .pe_nx
    cmp byte [esi + PE_SUBCLASS], 0x03
    jne .pe_nx
    push ecx
    mov bl, [esi + PE_BUS]
    mov bh, [esi + PE_SLOT]
    mov cl, [esi + PE_FUNC]
    mov ch, 0x08
    call pci_read_dword
    pop ecx
    shr eax, 8
    cmp al, 0x20
    jne .pe_nx
    call usb_add_ehci
.pe_nx:
    add esi, PCI_ENTRY_SZ
    dec ecx
    jnz .pe_loop

    ; Now scan for UHCI controllers (class 0x0C, subclass 0x03, progif 0x00)
    mov ecx, [pci_count]
    mov esi, PCI_TABLE_ADDR
.pu_loop:
    cmp byte [esi + PE_CLASS], 0x0C
    jne .pu_nx
    cmp byte [esi + PE_SUBCLASS], 0x03
    jne .pu_nx
    push ecx
    mov bl, [esi + PE_BUS]
    mov bh, [esi + PE_SLOT]
    mov cl, [esi + PE_FUNC]
    mov ch, 0x08
    call pci_read_dword
    pop ecx
    shr eax, 8
    cmp al, 0x00
    jne .pu_nx
    call usb_add_uhci
.pu_nx:
    add esi, PCI_ENTRY_SZ
    dec ecx
    jnz .pu_loop

    ; Enumerate all connected root ports on started UHCI controllers
    call usb_scan_ports
.done:
    popad
    ret

usb_io_delay:
    push eax
    xor al, al
    out 0x80, al
    pop eax
    ret

; usb_sleep_ms: EAX = milliseconds (uses pit_ticks when IF=1, io_delay when IF=0)
usb_sleep_ms:
    pushad
    pushfd
    test dword [esp], 0x00000200        ; IF bit set?
    popfd
    jz .poll_delay
    add eax, 9
    xor edx, edx
    mov ecx, 10
    div ecx
    test eax, eax
    jnz .t_ok
    inc eax
.t_ok:
    add eax, [pit_ticks]
.t_wait:
    cmp [pit_ticks], eax
    jae .done
    hlt
    jmp .t_wait
.poll_delay:
    imul ecx, eax, 1000
    test ecx, ecx
    jz .done
.pd_l:
    call usb_io_delay
    dec ecx
    jnz .pd_l
.done:
    popad
    ret

; EAX = slot (0..3), EBX = offset -> EAX = physical pointer
usb_slot_ptr:
    shl eax, 13                         ; * 0x2000
    add eax, USB_DMA_BASE
    add eax, ebx
    ret

; EAX = usb_dev_idx -> ESI = dev ptr (CF=1 if valid & present)
usb_get_dev:
    cmp eax, USB_MAX_DEVS
    jae .bad
    shl eax, 6                          ; * 64
    lea esi, [USB_DEVS_ADDR + eax]
    cmp byte [esi + UD_PRESENT], 1
    jne .bad
    stc
    ret
.bad:
    clc
    ret

; ESI = PCI entry -> routes EHCI ports to companion UHCI with VBUS power ON
usb_add_ehci:
    pushad
    movzx eax, byte [usb_ctrl_cnt]
    cmp eax, USB_MAX_CTRLS
    jae .d
    shl eax, 5
    lea edi, [USB_CTRLS_ADDR + eax]
    mov byte [edi + UC_PRESENT], 1
    mov byte [edi + UC_IS_EHCI], 1
    mov al, [esi + PE_BUS]
    mov [edi + UC_BUS], al
    mov al, [esi + PE_SLOT]
    mov [edi + UC_SLOT], al
    mov al, [esi + PE_FUNC]
    mov [edi + UC_FUNC], al
    mov ax, [esi + PE_VENDOR]
    mov [edi + UC_VID], ax
    mov ax, [esi + PE_DEVICE]
    mov [edi + UC_PID], ax

    mov bl, [edi + UC_BUS]
    mov bh, [edi + UC_SLOT]
    mov cl, [edi + UC_FUNC]
    call pci_enable_io_mem_bm

    mov ch, 0x10
    call pci_read_dword
    and eax, 0xFFFFFFF0
    mov [edi + UC_BAR0], eax
    test eax, eax
    jz .rec

    mov ebp, eax                        ; ebp = BAR0
    movzx edx, byte [ebp + 0x00]        ; cap_len
    mov eax, [ebp + 0x04]               ; HCSPARAMS
    and eax, 0x0F
    cmp eax, 8
    jbe .np_ok
    mov eax, 8
.np_ok:
    mov [edi + UC_N_PORTS], al

    ; EHCI BIOS handoff (USBLEGSUP @ HCCPARAMS EECP, matching btprobe/uhci.c)
    push edx
    mov eax, [ebp + 0x08]               ; HCCPARAMS
    shr eax, 8
    and eax, 0xFF                       ; eecp
    mov esi, 16                         ; guard max 16 caps
.eh_eecp:
    cmp eax, 0x40
    jb .eh_eecp_d
    test esi, esi
    jz .eh_eecp_d
    dec esi
    push eax
    mov bl, [edi + UC_BUS]
    mov bh, [edi + UC_SLOT]
    mov cl, [edi + UC_FUNC]
    mov ch, al
    call pci_read_dword                 ; EAX = USBLEGSUP
    mov edx, eax
    pop eax
    cmp dl, 0x01                        ; cap_id == 0x01?
    je .eh_got_leg
    shr edx, 8
    and edx, 0xFF                       ; next cap
    cmp edx, eax
    je .eh_eecp_d
    mov eax, edx
    jmp .eh_eecp
.eh_got_leg:
    test edx, (1 << 16)                 ; BIOS owns EHCI?
    jz .eh_clr_smi
    push eax
    mov bl, [edi + UC_BUS]
    mov bh, [edi + UC_SLOT]
    mov cl, [edi + UC_FUNC]
    mov ch, al
    mov eax, edx
    or eax, (1 << 24)                   ; set OS Owned Semaphore
    call pci_write_dword
    pop eax
    push ecx
    mov ecx, 50                         ; wait up to 500 ms
.eh_ow:
    push eax
    push ecx
    mov bl, [edi + UC_BUS]
    mov bh, [edi + UC_SLOT]
    mov cl, [edi + UC_FUNC]
    mov ch, al
    call pci_read_dword
    pop ecx
    mov edx, eax
    pop eax
    test edx, (1 << 16)
    jz .eh_ow_d
    push eax
    mov eax, 10
    call usb_sleep_ms
    pop eax
    dec ecx
    jnz .eh_ow
.eh_ow_d:
    pop ecx
.eh_clr_smi:
    add al, 4                           ; USBLEGCTLSTS
    mov bl, [edi + UC_BUS]
    mov bh, [edi + UC_SLOT]
    mov cl, [edi + UC_FUNC]
    mov ch, al
    xor eax, eax
    call pci_write_dword
.eh_eecp_d:
    pop edx
    lea ebp, [ebp + edx]                ; ebp = op_base

    ; Halt & reset EHCI
    and dword [ebp + 0x00], ~1
    mov ecx, 20000
.eh_h:
    test dword [ebp + 0x04], (1 << 12)
    jnz .eh_hd
    call usb_io_delay
    dec ecx
    jnz .eh_h
.eh_hd:
    or dword [ebp + 0x00], 2
    mov ecx, 20000
.eh_r:
    test dword [ebp + 0x00], 2
    jz .eh_rd
    call usb_io_delay
    dec ecx
    jnz .eh_r
.eh_rd:
    ; Route all ports to companion UHCI & keep 5V VBUS ON
    mov dword [ebp + 0x40], 0
    movzx ecx, byte [edi + UC_N_PORTS]
    xor edx, edx
.eh_p:
    cmp edx, ecx
    jae .eh_pd
    mov dword [ebp + 0x44 + edx*4], (1 << 13) | (1 << 12)
    inc edx
    jmp .eh_p
.eh_pd:
    mov eax, 100
    call usb_sleep_ms
.rec:
    inc byte [usb_ctrl_cnt]
.d:
    popad
    ret

; ESI = PCI entry -> initializes & starts one UHCI controller (up to 4)
usb_add_uhci:
    pushad
    movzx eax, byte [usb_ctrl_cnt]
    cmp eax, USB_MAX_CTRLS
    jae .d
    movzx edx, byte [usb_uhci_slots]
    cmp edx, USB_MAX_UHCI
    jae .d

    ; Read BAR4 (offset 0x20)
    mov bl, [esi + PE_BUS]
    mov bh, [esi + PE_SLOT]
    mov cl, [esi + PE_FUNC]
    mov ch, 0x20
    call pci_read_dword
    test al, 1
    jz .d
    and eax, 0xFFFC
    test ax, ax
    jz .d
    push eax                            ; save io_base

    movzx eax, byte [usb_ctrl_cnt]
    shl eax, 5
    lea edi, [USB_CTRLS_ADDR + eax]
    mov byte [edi + UC_PRESENT], 1
    mov byte [edi + UC_IS_EHCI], 0
    mov al, [esi + PE_BUS]
    mov [edi + UC_BUS], al
    mov al, [esi + PE_SLOT]
    mov [edi + UC_SLOT], al
    mov al, [esi + PE_FUNC]
    mov [edi + UC_FUNC], al
    mov [edi + UC_UHCI_SLOT], dl
    mov byte [edi + UC_N_PORTS], 2
    mov ax, [esi + PE_VENDOR]
    mov [edi + UC_VID], ax
    mov ax, [esi + PE_DEVICE]
    mov [edi + UC_PID], ax
    pop eax
    mov [edi + UC_IO_BASE], ax

    ; Enable IO + Bus Master, disable legacy SMI (0xC0 = 0x8F00)
    mov bl, [edi + UC_BUS]
    mov bh, [edi + UC_SLOT]
    mov cl, [edi + UC_FUNC]
    call pci_enable_io_mem_bm
    mov ch, 0xC0
    mov ax, 0x8F00
    call pci_write_word

    movzx edx, word [edi + UC_IO_BASE]
    ; Global reset 50 ms
    mov ax, 0x0004
    out dx, ax
    mov eax, 50
    call usb_sleep_ms
    xor ax, ax
    out dx, ax
    mov eax, 10
    call usb_sleep_ms

    ; Host controller reset
    mov ax, 0x0002
    out dx, ax
    mov ecx, 20000
.hr_w:
    in ax, dx
    test ax, 2
    jz .hr_d
    call usb_io_delay
    dec ecx
    jnz .hr_w
.hr_d:
    ; Disable interrupts, clear status, reset FRNUM & SOFMOD
    push dx
    add dx, UHCI_USBINTR
    xor ax, ax
    out dx, ax
    pop dx
    push dx
    add dx, UHCI_USBSTS
    mov ax, 0x003F
    out dx, ax
    pop dx
    push dx
    add dx, UHCI_FRNUM
    xor ax, ax
    out dx, ax
    pop dx
    push dx
    add dx, UHCI_SOFMOD
    mov al, 0x40
    out dx, al
    pop dx

    ; Build frame list & QH chain: QH_ASYNC -> QH_INTR0..3 -> QH_BULK -> TERM
    movzx eax, byte [edi + UC_UHCI_SLOT]
    push edx
    push eax
    mov ebx, USB_OFF_QH_INTR
    call usb_slot_ptr
    mov ebp, eax                        ; qh_intr0 ptr
    pop eax
    push eax
    mov ebx, USB_OFF_QH_BULK
    call usb_slot_ptr
    mov esi, eax                        ; qh_bulk ptr
    pop eax
    push eax
    mov ebx, USB_OFF_QH_ASYNC
    call usb_slot_ptr                   ; eax = qh_async ptr
    mov ebx, ebp
    or ebx, UHCI_LP_QH
    mov [eax + 0], ebx
    mov dword [eax + 4], UHCI_LP_TERM
    lea ebx, [ebp + 16]
    or ebx, UHCI_LP_QH
    mov [ebp + 0], ebx
    mov dword [ebp + 4], UHCI_LP_TERM
    lea ebx, [ebp + 32]
    or ebx, UHCI_LP_QH
    mov [ebp + 16], ebx
    mov dword [ebp + 20], UHCI_LP_TERM
    lea ebx, [ebp + 48]
    or ebx, UHCI_LP_QH
    mov [ebp + 32], ebx
    mov dword [ebp + 36], UHCI_LP_TERM
    mov ebx, esi
    or ebx, UHCI_LP_QH
    mov [ebp + 48], ebx
    mov dword [ebp + 52], UHCI_LP_TERM
    mov dword [esi + 0], UHCI_LP_TERM
    mov dword [esi + 4], UHCI_LP_TERM

    mov ebx, eax
    or ebx, UHCI_LP_QH                  ; head = qh_async | QH
    pop eax
    push eax
    push edi
    mov edi, eax
    shl edi, 13
    add edi, USB_DMA_BASE
    push edi                            ; fl base
    mov eax, ebx
    mov ecx, 1024
    rep stosd
    pop ebx                             ; fl base
    pop edi
    pop eax
    pop edx

    ; Program FRBASEADD and start controller (MAXP | CF | RS = 0x00C1)
    push dx
    add dx, UHCI_FRBASEADD
    mov eax, ebx
    out dx, eax
    pop dx
    mov ax, 0x00C1
    out dx, ax
    mov eax, 100
    call usb_sleep_ms

    ; Verify not halted
    push dx
    add dx, UHCI_USBSTS
    in ax, dx
    pop dx
    test ax, 0x0020
    jnz .d
    mov byte [edi + UC_RUNNING], 1
    inc byte [usb_uhci_slots]
    inc byte [usb_ctrl_cnt]
.d:
    popad
    ret

; usb_reset_port: EDI=ctrl ptr, BL=port (0/1) -> CF=1 enabled (AL=low_speed)
usb_reset_port:
    push ebx
    push ecx
    push edx
    movzx edx, word [edi + UC_IO_BASE]
    add dx, UHCI_PORTSC1
    test bl, 1
    jz .p_ok
    add dx, 2
.p_ok:
    in ax, dx
    test ax, 1
    jz .fail

    ; 1. PR=1 for 50 ms
    mov ax, 0x0200
    out dx, ax
    mov eax, 50
    call usb_sleep_ms

    ; 2. Clear PR and wait only ~50 us (<3 ms to avoid USB Suspend on ICH6-M!)
    xor ax, ax
    out dx, ax
    mov ecx, 50
.d1:
    call usb_io_delay
    dec ecx
    jnz .d1

    ; 3. Clear CSC|PEDC and assert PED=1 immediately
    mov ax, 0x000A
    out dx, ax
    call usb_io_delay
    mov ax, 0x0004
    out dx, ax

    mov ecx, 25
.wait_en:
    push ecx
    mov ecx, 100
.d2:
    call usb_io_delay
    dec ecx
    jnz .d2
    pop ecx
    in ax, dx
    test ax, 0x0004
    jnz .en_ok
    mov ax, 0x0004
    out dx, ax
    dec ecx
    jnz .wait_en
    jmp .fail

.en_ok:
    push ax
    and ax, 0x0004
    or ax, 0x000A
    out dx, ax
    pop ax
    shr ax, 8
    and al, 1                           ; AL = low_speed
    push ax
    mov eax, 20
    call usb_sleep_ms
    pop ax
    pop edx
    pop ecx
    pop ebx
    stc
    ret
.fail:
    pop edx
    pop ecx
    pop ebx
    clc
    ret

; Helper: build TD token -> EAX
; AL=pid, AH=addr, BL=ep, BH=toggle, CX=len (0->0x7FF)
usb_make_token:
    push edx
    movzx edx, cx
    test dx, dx
    jnz .nz
    mov edx, 0x7FF
    jmp .ml_ok
.nz:
    dec edx
.ml_ok:
    shl edx, 21
    movzx ecx, bh
    and ecx, 1
    shl ecx, 19
    or edx, ecx
    movzx ecx, bl
    and ecx, 0x0F
    shl ecx, 15
    or edx, ecx
    movzx ecx, ah
    and ecx, 0x7F
    shl ecx, 8
    or edx, ecx
    movzx ecx, al
    or edx, ecx
    mov eax, edx
    pop edx
    ret

; usb_wait_td: EAX=slot, ESI=td_ptr, EDI=qh_ptr, ECX=timeout_ms -> CF=1, EAX=actlen
usb_wait_td:
    push ebx
    push edx
    mov ebx, [pit_ticks]
    shr ecx, 3                          ; rough /10 ms -> ticks (minimum 5)
    cmp ecx, 5
    jae .to_ok
    mov ecx, 5
.to_ok:
    add ebx, ecx
.wl:
    mov eax, [esi + 4]                  ; td->ctrl
    test eax, UHCI_TD_ACTIVE
    jz .done
    cmp [pit_ticks], ebx
    jae .timeout
    call usb_io_delay
    jmp .wl
.timeout:
    mov dword [edi + 4], UHCI_LP_TERM
    push ecx
    mov ecx, 1500
.td_d:
    call usb_io_delay
    dec ecx
    jnz .td_d
    pop ecx
    pop edx
    pop ebx
    clc
    ret
.done:
    mov dword [edi + 4], UHCI_LP_TERM
    test eax, UHCI_TD_ERR_MASK
    jnz .err
    and eax, 0x7FF
    inc eax
    and eax, 0x7FF                      ; actlen
    pop edx
    pop ebx
    stc
    ret
.err:
    pop edx
    pop ebx
    clc
    ret

; usb_control_xfer:
;   [esp+4]  = slot (u32)
;   [esp+8]  = addr (u32)
;   [esp+12] = mps (u32)
;   [esp+16] = low_speed (u32)
;   [esp+20] = setup8 ptr
;   [esp+24] = data ptr (or 0)
;   [esp+28] = len (u32)
;   [esp+32] = is_in (u32)
; Returns: CF=1, EAX=bytes_transferred (or CF=0 on error)
usb_control_xfer:
    push ebp
    mov ebp, esp
    push ebx
    push ecx
    push edx
    push esi
    push edi

    mov eax, [ebp + 8]                  ; slot
    mov ebx, USB_OFF_QH_ASYNC
    call usb_slot_ptr
    mov [uct_qh], eax
    mov eax, [ebp + 8]
    mov ebx, USB_OFF_TD_CTRL
    call usb_slot_ptr
    mov [uct_td], eax
    mov eax, [ebp + 8]
    mov ebx, USB_OFF_CTRL_SETUP
    call usb_slot_ptr
    mov [uct_setup], eax
    mov eax, [ebp + 8]
    mov ebx, USB_OFF_CTRL_BUF
    call usb_slot_ptr
    mov [uct_buf], eax

    ; Clear sticky UHCI_USBSTS before control transfer
    mov eax, [ebp + 8]
    call usb_clear_slot_sts

    ; Copy 8-byte SETUP packet
    mov esi, [ebp + 24]
    mov edi, [uct_setup]
    movsd
    movsd

    ; 1. SETUP TD (D=0)
    mov eax, UHCI_PID_SETUP
    mov ah, [ebp + 12]                  ; addr
    xor bx, bx                          ; ep=0, toggle=0
    mov cx, 8
    call usb_make_token
    mov esi, [uct_td]
    mov dword [esi + 0], UHCI_LP_TERM
    mov edx, UHCI_TD_ACTIVE | UHCI_TD_CERR3
    cmp dword [ebp + 20], 0
    je .s_fs
    or edx, UHCI_TD_LS
.s_fs:
    mov [esi + 4], edx
    mov [esi + 8], eax
    mov eax, [uct_setup]
    mov [esi + 12], eax
    mov edi, [uct_qh]
    mov [edi + 4], esi
    mov ecx, 500
    call usb_wait_td
    jnc .fail

    ; 2. DATA phase (D toggles 1, 0, 1...)
    mov dword [uct_done], 0
    mov byte [uct_tog], 1
    mov eax, [ebp + 16]                 ; mps
    test eax, eax
    jnz .mps_ok
    mov eax, 8
.mps_ok:
    mov [uct_mps], eax

.dat_l:
    mov ecx, [ebp + 32]                 ; total len
    sub ecx, [uct_done]
    jz .status
    cmp ecx, [uct_mps]
    jbe .ch_ok
    mov ecx, [uct_mps]
.ch_ok:
    mov [uct_chunk], ecx
    cmp dword [ebp + 36], 0             ; is_in?
    jne .d_in
    mov esi, [ebp + 28]
    test esi, esi
    jz .d_go
    add esi, [uct_done]
    mov edi, [uct_buf]
    rep movsb
.d_go:
    mov al, UHCI_PID_OUT
    jmp .d_tok
.d_in:
    mov al, UHCI_PID_IN
.d_tok:
    mov ah, [ebp + 12]                  ; addr
    xor bl, bl                          ; ep=0
    mov bh, [uct_tog]
    mov cx, [uct_chunk]
    call usb_make_token
    mov esi, [uct_td]
    mov dword [esi + 0], UHCI_LP_TERM
    mov edx, UHCI_TD_ACTIVE | UHCI_TD_CERR3
    cmp dword [ebp + 20], 0
    je .d_fs
    or edx, UHCI_TD_LS
.d_fs:
    mov [esi + 4], edx
    mov [esi + 8], eax
    mov eax, [uct_buf]
    mov [esi + 12], eax
    mov edi, [uct_qh]
    mov [edi + 4], esi
    mov ecx, 500
    call usb_wait_td
    jnc .fail

    cmp dword [ebp + 36], 0
    je .d_out_adv
    mov ecx, eax                        ; actlen
    cmp dword [ebp + 28], 0
    je .d_in_adv
    test ecx, ecx
    jz .d_in_adv
    mov esi, [uct_buf]
    mov edi, [ebp + 28]
    add edi, [uct_done]
    rep movsb
.d_in_adv:
    add [uct_done], eax
    cmp eax, [uct_chunk]
    jb .status                          ; short packet ends IN phase
    jmp .d_nxt
.d_out_adv:
    mov eax, [uct_chunk]
    add [uct_done], eax
.d_nxt:
    xor byte [uct_tog], 1
    jmp .dat_l

.status:
    ; 3. STATUS phase (opposite dir, 0 bytes, D=1)
    mov al, UHCI_PID_IN
    cmp dword [ebp + 32], 0
    je .st_tok
    cmp dword [ebp + 36], 0
    je .st_tok
    mov al, UHCI_PID_OUT
.st_tok:
    mov ah, [ebp + 12]
    xor bl, bl
    mov bh, 1
    xor cx, cx
    call usb_make_token
    mov esi, [uct_td]
    mov dword [esi + 0], UHCI_LP_TERM
    mov edx, UHCI_TD_ACTIVE | UHCI_TD_CERR3
    cmp dword [ebp + 20], 0
    je .st_fs
    or edx, UHCI_TD_LS
.st_fs:
    mov [esi + 4], edx
    mov [esi + 8], eax
    mov dword [esi + 12], 0
    mov edi, [uct_qh]
    mov [edi + 4], esi
    mov ecx, 500
    call usb_wait_td
    jnc .fail

    mov eax, [uct_done]
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop ebp
    stc
    ret
.fail:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop ebp
    clc
    ret

; usb_bulk_xfer: ESI = usb_dev ptr, EAX = buf_phys, ECX = len, BL = is_in (0/1)
;   Returns CF=1, EAX = bytes transferred
usb_bulk_xfer:
    push ebp
    push ebx
    push ecx
    push edx
    push esi
    push edi

    mov [ubx_dev], esi
    mov [ubx_buf], eax
    mov [ubx_len], ecx
    mov [ubx_in], bl
    mov dword [ubx_done], 0

    movzx eax, byte [esi + UD_UHCI_SLOT]
    mov ebx, USB_OFF_QH_BULK
    call usb_slot_ptr
    mov [ubx_qh], eax
    movzx eax, byte [esi + UD_UHCI_SLOT]
    mov ebx, USB_OFF_TD_BULK
    call usb_slot_ptr
    mov [ubx_td], eax

    ; Clear sticky UHCI_USBSTS before bulk transfer
    movzx eax, byte [esi + UD_UHCI_SLOT]
    call usb_clear_slot_sts

    cmp byte [ubx_in], 0
    je .out_ep
    mov al, [esi + UD_EP_IN]
    and al, 0x0F
    mov [ubx_ep], al
    movzx eax, byte [esi + UD_EP_IN_MPS]
    mov dl, [esi + UD_TOG_IN]
    mov byte [ubx_pid], UHCI_PID_IN
    jmp .ep_ok
.out_ep:
    mov al, [esi + UD_EP_OUT]
    and al, 0x0F
    mov [ubx_ep], al
    movzx eax, byte [esi + UD_EP_OUT_MPS]
    mov dl, [esi + UD_TOG_OUT]
    mov byte [ubx_pid], UHCI_PID_OUT
.ep_ok:
    test eax, eax
    jnz .mps_ok
    mov eax, 64
.mps_ok:
    mov [ubx_mps], eax
    mov [ubx_tog], dl

.bl_loop:
    mov ecx, [ubx_len]
    sub ecx, [ubx_done]
    jz .bl_ok
    cmp ecx, [ubx_mps]
    jbe .ch_ok
    mov ecx, [ubx_mps]
.ch_ok:
    mov [ubx_chunk], ecx
    mov al, [ubx_pid]
    mov esi, [ubx_dev]
    mov ah, [esi + UD_ADDR]
    mov bl, [ubx_ep]
    mov bh, [ubx_tog]
    call usb_make_token

    mov esi, [ubx_td]
    mov dword [esi + 0], UHCI_LP_TERM
    mov edx, UHCI_TD_ACTIVE | UHCI_TD_CERR3
    cmp byte [ubx_in], 1
    jne .no_spd
    or edx, UHCI_TD_SPD
.no_spd:
    mov [esi + 4], edx
    mov [esi + 8], eax
    mov eax, [ubx_buf]
    add eax, [ubx_done]
    mov [esi + 12], eax

    mov edi, [ubx_qh]
    mov [edi + 4], esi
    mov ecx, 1000
    call usb_wait_td
    jnc .bl_fail

    xor byte [ubx_tog], 1
    add [ubx_done], eax
    cmp byte [ubx_in], 1
    jne .bl_loop
    cmp eax, [ubx_chunk]
    jb .bl_ok                           ; short packet ends bulk IN
    jmp .bl_loop

.bl_ok:
    mov esi, [ubx_dev]
    mov al, [ubx_tog]
    cmp byte [ubx_in], 1
    jne .st_o
    mov [esi + UD_TOG_IN], al
    jmp .st_d
.st_o:
    mov [esi + UD_TOG_OUT], al
.st_d:
    mov eax, [ubx_done]
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop ebp
    stc
    ret
.bl_fail:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    pop ebp
    clc
    ret

; usb_scan_ports: checks all UHCI root ports & enumerates newly connected devices
usb_scan_ports:
    pushad
    xor ecx, ecx
.ctrl_l:
    cmp cl, [usb_ctrl_cnt]
    jae .done
    mov eax, ecx
    shl eax, 5
    lea edi, [USB_CTRLS_ADDR + eax]
    cmp byte [edi + UC_IS_EHCI], 1
    je .ctrl_nx
    cmp byte [edi + UC_RUNNING], 1
    jne .ctrl_nx

    xor ebx, ebx
.port_l:
    cmp ebx, 2
    jae .ctrl_nx
    movzx edx, word [edi + UC_IO_BASE]
    add dx, UHCI_PORTSC1
    test bl, 1
    jz .ps_ok
    add dx, 2
.ps_ok:
    in ax, dx
    mov dl, 1
    shl dl, cl
    push ecx
    mov cl, bl
    mov dl, 1
    shl dl, cl
    pop ecx
    test ax, 1
    jz .disconnected

    ; Port connected: already enumerated?
    test [edi + UC_PORT_MASK], dl
    jnz .port_nx
    or [edi + UC_PORT_MASK], dl
    call usb_enumerate_port
    jmp .port_nx

.disconnected:
    test [edi + UC_PORT_MASK], dl
    jz .port_nx
    not dl
    and [edi + UC_PORT_MASK], dl
    call usb_detach_port

.port_nx:
    inc ebx
    jmp .port_l
.ctrl_nx:
    inc ecx
    jmp .ctrl_l
.done:
    popad
    ret

; CL = ctrl_idx, BL = port, EDI = ctrl ptr
usb_enumerate_port:
    pushad
    ; Find free device slot
    xor esi, esi
.fd:
    cmp esi, USB_MAX_DEVS
    jae .done
    mov eax, esi
    shl eax, 6
    lea ebp, [USB_DEVS_ADDR + eax]
    cmp byte [ebp + UD_PRESENT], 0
    je .got_slot
    inc esi
    jmp .fd

.got_slot:
    push esi                            ; save dev_idx
    call usb_reset_port
    pop esi
    jnc .done
    mov [ue_ls], al
    mov eax, esi
    mov [ue_idx], al

    ; Zero device slot
    push edi
    push ecx
    mov edi, ebp
    xor eax, eax
    mov ecx, UD_SZ / 4
    rep stosd
    pop ecx
    pop edi

    mov [ebp + UD_CTRL_IDX], cl
    mov [ebp + UD_PORT], bl
    mov al, [edi + UC_UHCI_SLOT]
    mov [ebp + UD_UHCI_SLOT], al
    mov al, [ue_ls]
    mov [ebp + UD_LOW_SPEED], al
    mov byte [ebp + UD_MPS0], 8
    mov byte [ebp + UD_DRIVE_SLOT], 0xFF
    mov byte [ebp + UD_INTR_IDX], 0xFF

    ; 1. GET_DESCRIPTOR(DEVICE, 8 bytes) at addr 0
    mov dword [ue_setup], 0x01000680
    mov dword [ue_setup + 4], 0x00080000
    push dword 1                        ; is_in
    push dword 8                        ; len
    push dword USB_DESC_BUF
    push dword ue_setup
    movzx eax, byte [ue_ls]
    push eax
    push dword 8
    push dword 0                        ; addr 0
    movzx eax, byte [edi + UC_UHCI_SLOT]
    push eax
    call usb_control_xfer
    lea esp, [esp + 32]
    jc .got_d8
    ; Fallback for real FS USB 2.0 devices: fresh reset + 64-byte MPS GET_DESC(18)
    cmp byte [ue_ls], 0
    jne .done
    call usb_reset_port
    jnc .done
    mov [ue_ls], al
    mov dword [ue_setup], 0x01000680
    mov dword [ue_setup + 4], 0x00120000
    push dword 1
    push dword 18
    push dword USB_DESC_BUF
    push dword ue_setup
    movzx eax, byte [ue_ls]
    push eax
    push dword 64
    push dword 0
    movzx eax, byte [edi + UC_UHCI_SLOT]
    push eax
    call usb_control_xfer
    lea esp, [esp + 32]
    jnc .done
.got_d8:
    mov al, [USB_DESC_BUF + 7]
    cmp al, 8
    je .mps_set
    cmp al, 16
    je .mps_set
    cmp al, 32
    je .mps_set
    cmp al, 64
    je .mps_set
    mov al, 8
.mps_set:
    mov [ebp + UD_MPS0], al
.mps_d:
    ; Windows-style clean port reset right before SET_ADDRESS (vital on ICH6-M!)
    call usb_reset_port
    jnc .done
    mov [ue_ls], al

    ; 2. SET_ADDRESS(usb_next_addr)
    movzx edx, byte [usb_next_addr]
    inc byte [usb_next_addr]
    cmp byte [usb_next_addr], 120
    jb .na_ok
    mov byte [usb_next_addr], 1
.na_ok:
    mov dword [ue_setup], 0x00000500
    mov [ue_setup + 2], dl
    mov dword [ue_setup + 4], 0
    push dword 0
    push dword 0
    push dword 0
    push dword ue_setup
    movzx eax, byte [ue_ls]
    push eax
    movzx eax, byte [ebp + UD_MPS0]
    push eax
    push dword 0
    movzx eax, byte [edi + UC_UHCI_SLOT]
    push eax
    call usb_control_xfer
    lea esp, [esp + 32]
    jnc .done
    mov [ebp + UD_ADDR], dl
    mov eax, 10
    call usb_sleep_ms

    ; 3. GET_DESCRIPTOR(DEVICE, 18 bytes)
    mov dword [ue_setup], 0x01000680
    mov dword [ue_setup + 4], 0x00120000
    push dword 1
    push dword 18
    push dword USB_DESC_BUF
    push dword ue_setup
    movzx eax, byte [ue_ls]
    push eax
    movzx eax, byte [ebp + UD_MPS0]
    push eax
    movzx eax, byte [ebp + UD_ADDR]
    push eax
    movzx eax, byte [edi + UC_UHCI_SLOT]
    push eax
    call usb_control_xfer
    lea esp, [esp + 32]
    jnc .done
    mov al, [USB_DESC_BUF + 4]
    mov [ebp + UD_DEV_CLASS], al
    mov al, [USB_DESC_BUF + 5]
    mov [ebp + UD_DEV_SUBCLASS], al
    mov ax, [USB_DESC_BUF + 8]
    mov [ebp + UD_VID], ax
    mov ax, [USB_DESC_BUF + 10]
    mov [ebp + UD_PID], ax

    ; 4. GET_DESCRIPTOR(CONFIG, 9 bytes -> full len capped at 255)
    mov dword [ue_setup], 0x02000680
    mov dword [ue_setup + 4], 0x00090000
    push dword 1
    push dword 9
    push dword USB_DESC_BUF
    push dword ue_setup
    movzx eax, byte [ue_ls]
    push eax
    movzx eax, byte [ebp + UD_MPS0]
    push eax
    movzx eax, byte [ebp + UD_ADDR]
    push eax
    movzx eax, byte [edi + UC_UHCI_SLOT]
    push eax
    call usb_control_xfer
    lea esp, [esp + 32]
    jnc .done
    movzx ecx, word [USB_DESC_BUF + 2]
    cmp ecx, 255
    jbe .cl_ok
    mov ecx, 255
.cl_ok:
    mov dword [ue_setup], 0x02000680
    mov word [ue_setup + 4], 0
    mov [ue_setup + 6], cx
    push dword 1
    push ecx
    push dword USB_DESC_BUF
    push dword ue_setup
    movzx eax, byte [ue_ls]
    push eax
    movzx eax, byte [ebp + UD_MPS0]
    push eax
    movzx eax, byte [ebp + UD_ADDR]
    push eax
    movzx eax, byte [edi + UC_UHCI_SLOT]
    push eax
    call usb_control_xfer
    lea esp, [esp + 32]
    jnc .done
    call usb_parse_config

    ; 5. SET_CONFIGURATION(cfg_val)
    mov dword [ue_setup], 0x00000900
    movzx eax, byte [ebp + UD_CFG_VAL]
    test al, al
    jnz .cv_ok
    mov al, 1
    mov [ebp + UD_CFG_VAL], al
.cv_ok:
    mov [ue_setup + 2], al
    mov dword [ue_setup + 4], 0
    push dword 0
    push dword 0
    push dword 0
    push dword ue_setup
    movzx eax, byte [ue_ls]
    push eax
    movzx eax, byte [ebp + UD_MPS0]
    push eax
    movzx eax, byte [ebp + UD_ADDR]
    push eax
    movzx eax, byte [edi + UC_UHCI_SLOT]
    push eax
    call usb_control_xfer
    lea esp, [esp + 32]
    jnc .done

    mov byte [ebp + UD_PRESENT], 1
    inc byte [usb_dev_cnt]

    ; Attach class driver
    mov ah, [ebp + UD_KIND]
    cmp ah, USB_KIND_MSC
    jne .chk_hid
    movzx eax, byte [ue_idx]
    call usb_msc_attach
    jmp .done
.chk_hid:
    cmp ah, USB_KIND_HID_KBD
    je .att_hid
    cmp ah, USB_KIND_HID_MOUSE
    je .att_hid
    cmp ah, USB_KIND_HID_PAD
    je .att_hid
    jmp .done
.att_hid:
    movzx eax, byte [ue_idx]
    call usb_hid_attach
.done:
    popad
    ret

; EBP = dev ptr, EAX = config len in USB_DESC_BUF
usb_parse_config:
    pushad
    mov esi, USB_DESC_BUF
    lea edx, [esi + eax]
    mov al, [esi + 5]
    mov [ebp + UD_CFG_VAL], al
    mov byte [up_matched_intf], 0xFF
    mov byte [up_cur_intf], 0xFF
.pc_l:
    lea eax, [esi + 2]
    cmp eax, edx
    ja .pc_d
    movzx ebx, byte [esi]               ; dlen
    cmp ebx, 2
    jb .pc_d
    lea eax, [esi + ebx]
    cmp eax, edx
    ja .pc_d
    mov al, [esi + 1]                   ; dtype
    cmp al, 4                           ; INTERFACE
    jne .pc_ep
    cmp ebx, 9
    jb .pc_nx
    mov al, [esi + 2]
    mov [up_cur_intf], al
    ; If we already matched a primary class interface, don't let later interfaces clobber it
    cmp byte [up_matched_intf], 0xFF
    jne .pc_nx
    mov al, [esi + 5]                   ; class
    mov ah, [esi + 6]                   ; subclass
    mov cl, [esi + 7]                   ; protocol
    cmp al, 0x08                        ; Mass Storage
    jne .c_hid
    cmp ah, 0x06                        ; SCSI transparent
    jne .c_hid
    cmp cl, 0x50                        ; Bulk-Only Transport
    jne .c_hid
    mov byte [ebp + UD_KIND], USB_KIND_MSC
    mov al, [up_cur_intf]
    mov [up_matched_intf], al
    mov [ebp + UD_INTF_NUM], al
    jmp .pc_nx
.c_hid:
    cmp al, 0x03                        ; HID
    jne .c_bt
    cmp ah, 0x01                        ; Boot interface
    jne .c_pad
    cmp cl, 0x01                        ; Keyboard
    jne .c_mou
    mov byte [ebp + UD_KIND], USB_KIND_HID_KBD
    mov al, [up_cur_intf]
    mov [up_matched_intf], al
    mov [ebp + UD_INTF_NUM], al
    jmp .pc_nx
.c_mou:
    cmp cl, 0x02                        ; Mouse
    jne .c_pad
    mov byte [ebp + UD_KIND], USB_KIND_HID_MOUSE
    mov al, [up_cur_intf]
    mov [up_matched_intf], al
    mov [ebp + UD_INTF_NUM], al
    jmp .pc_nx
.c_pad:
    mov byte [ebp + UD_KIND], USB_KIND_HID_PAD
    mov al, [up_cur_intf]
    mov [up_matched_intf], al
    mov [ebp + UD_INTF_NUM], al
    jmp .pc_nx
.c_bt:
    cmp al, 0xE0
    jne .pc_nx
    cmp ah, 0x01
    jne .pc_nx
    cmp cl, 0x01
    jne .pc_nx
    mov byte [ebp + UD_KIND], USB_KIND_BT_HCI
    mov al, [up_cur_intf]
    mov [up_matched_intf], al
    mov [ebp + UD_INTF_NUM], al
    jmp .pc_nx

.pc_ep:
    cmp al, 5                           ; ENDPOINT
    jne .pc_nx
    cmp ebx, 7
    jb .pc_nx
    ; Only attach endpoints belonging to the matched interface (when matched)
    cmp byte [up_matched_intf], 0xFF
    je .pc_nx
    mov al, [up_cur_intf]
    cmp al, [up_matched_intf]
    jne .pc_nx
    mov al, [esi + 2]                   ; ep addr
    mov ah, [esi + 3]                   ; attr
    and ah, 3
    movzx ecx, word [esi + 4]           ; 16-bit wMaxPacketSize
    and ecx, 0x07FF
    cmp ecx, 64
    jbe .ep_mps_ok
    mov ecx, 64                         ; clamp to UHCI Full-Speed max
.ep_mps_ok:
    cmp ah, 2                           ; Bulk
    jne .ep_intr
    test al, 0x80
    jz .ep_bo
    mov [ebp + UD_EP_IN], al
    mov [ebp + UD_EP_IN_MPS], cl
    jmp .pc_nx
.ep_bo:
    mov [ebp + UD_EP_OUT], al
    mov [ebp + UD_EP_OUT_MPS], cl
    jmp .pc_nx
.ep_intr:
    cmp ah, 3                           ; Interrupt IN
    jne .pc_nx
    test al, 0x80
    jz .pc_nx
    mov [ebp + UD_EP_INTR], al
    mov [ebp + UD_EP_INTR_MPS], cl
.pc_nx:
    add esi, ebx
    jmp .pc_l
.pc_d:
    ; Fallback known BT VID:PID
    cmp byte [ebp + UD_KIND], USB_KIND_UNKNOWN
    jne .pc_out
    cmp word [ebp + UD_VID], 0x0A12
    jne .chk_brcm
    cmp word [ebp + UD_PID], 0x0001
    jne .chk_brcm
    mov byte [ebp + UD_KIND], USB_KIND_BT_HCI
    jmp .pc_out
.chk_brcm:
    cmp word [ebp + UD_VID], 0x0A5C
    jne .pc_out
    cmp word [ebp + UD_PID], 0x201E
    jne .pc_out
    mov byte [ebp + UD_KIND], USB_KIND_BT_HCI
.pc_out:
    popad
    ret

; CL = ctrl_idx, BL = port
usb_detach_port:
    pushad
    xor esi, esi
.dl:
    cmp esi, USB_MAX_DEVS
    jae .done
    mov eax, esi
    shl eax, 6
    lea ebp, [USB_DEVS_ADDR + eax]
    cmp byte [ebp + UD_PRESENT], 1
    jne .dnx
    cmp [ebp + UD_CTRL_IDX], cl
    jne .dnx
    cmp [ebp + UD_PORT], bl
    jne .dnx
    cmp byte [ebp + UD_KIND], USB_KIND_MSC
    jne .det_hid
    mov eax, esi
    call usb_msc_detach
    jmp .det_clr
.det_hid:
    mov eax, esi
    call usb_hid_detach
.det_clr:
    mov byte [ebp + UD_PRESENT], 0
    cmp byte [usb_dev_cnt], 0
    je .dnx
    dec byte [usb_dev_cnt]
.dnx:
    inc esi
    jmp .dl
.done:
    popad
    ret

; usb_poll: called from main_loop (fast HID poll every loop, hotplug every 500 ms)
usb_poll:
    pushad
    cmp byte [usb_ctrl_cnt], 0
    je .done
    call usb_hid_poll
    mov eax, [pit_ticks]
    mov ebx, eax
    sub ebx, [usb_hp_last_tick]
    cmp ebx, 50
    jb .done
    mov [usb_hp_last_tick], eax
    call usb_scan_ports
.done:
    popad
    ret

; EAX = uhci_slot -> clears sticky UHCI_USBSTS (0x003F)
usb_clear_slot_sts:
    push eax
    push ecx
    push edx
    push esi
    mov bl, al
    xor ecx, ecx
.l:
    cmp cl, [usb_ctrl_cnt]
    jae .d
    mov eax, ecx
    shl eax, 5
    lea esi, [USB_CTRLS_ADDR + eax]
    cmp byte [esi + UC_IS_EHCI], 1
    je .nx
    cmp [esi + UC_UHCI_SLOT], bl
    jne .nx
    movzx edx, word [esi + UC_IO_BASE]
    test dx, dx
    jz .d
    add dx, UHCI_USBSTS
    mov ax, 0x003F
    out dx, ax
    jmp .d
.nx:
    inc ecx
    jmp .l
.d:
    pop esi
    pop edx
    pop ecx
    pop eax
    ret

; usb_rescan_all: re-registers existing USB MSC drives after ata_init & scans for new devices
usb_rescan_all:
    pushad
    cmp byte [usb_ctrl_cnt], 0
    je .done
    xor ecx, ecx
.re_l:
    cmp ecx, USB_MAX_DEVS
    jae .do_scan
    mov eax, ecx
    shl eax, 6
    lea esi, [USB_DEVS_ADDR + eax]
    cmp byte [esi + UD_PRESENT], 1
    jne .re_nx
    cmp byte [esi + UD_KIND], USB_KIND_MSC
    jne .re_nx
    mov byte [esi + UD_DRIVE_SLOT], 0xFF
    mov eax, ecx
    call usb_msc_attach
.re_nx:
    inc ecx
    jmp .re_l
.do_scan:
    call usb_scan_ports
.done:
    popad
    ret

; Shared Ring-3/Kernel USB Control ABI (HackABI v3 entry 63)
; EAX = op, EBX = arg
usb_ctl_dispatch:
    push esi
    push edi
    push ecx
    cmp eax, 0                          ; USB_CTL_COUNTS
    jne .op1
    movzx eax, byte [usb_ctrl_cnt]
    movzx ecx, byte [usb_dev_cnt]
    shl ecx, 16
    or eax, ecx
    jmp .ret
.op1:
    cmp eax, 1                          ; USB_CTL_GET_DEV (EBX = buf; first byte = dev_idx)
    jne .op4
    test ebx, ebx
    jz .err
    movzx eax, byte [ebx]
    call usb_get_dev
    jnc .err
    mov edi, ebx
    mov ecx, 20                         ; copy first 20 bytes matching HackUsbDevInfo
    rep movsb
    xor eax, eax
    jmp .ret
.op4:
    cmp eax, 4                          ; USB_CTL_RESCAN
    jne .err
    call usb_scan_ports
    movzx eax, byte [usb_dev_cnt]
    jmp .ret
.err:
    mov eax, -1
.ret:
    pop ecx
    pop edi
    pop esi
    ret

; USB Core State
usb_ctrl_cnt:       db 0
usb_dev_cnt:        db 0
usb_uhci_slots:     db 0
usb_next_addr:      db 1
usb_hp_last_tick:   dd 0
up_matched_intf:    db 0xFF
up_cur_intf:        db 0xFF
ue_ls:              db 0
ue_idx:             db 0
ue_setup:           times 8 db 0

uct_qh:             dd 0
uct_td:             dd 0
uct_setup:          dd 0
uct_buf:            dd 0
uct_done:           dd 0
uct_mps:            dd 0
uct_chunk:          dd 0
uct_tog:            db 0

ubx_dev:            dd 0
ubx_qh:             dd 0
ubx_td:             dd 0
ubx_buf:            dd 0
ubx_len:            dd 0
ubx_done:           dd 0
ubx_mps:            dd 0
ubx_chunk:          dd 0
ubx_in:             db 0
ubx_ep:             db 0
ubx_pid:            db 0
ubx_tog:            db 0
