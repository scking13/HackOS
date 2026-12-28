; ============================================================================
; HackOS Kernel - PCI Bus Enumerator (Config Ports 0xCF8 / 0xCFC)
; ============================================================================
; Stores up to 32 discovered devices at PCI_TABLE_ADDR (0x00614000).
; Entry layout (32 bytes):
;   +0x00 db bus
;   +0x01 db slot
;   +0x02 db func
;   +0x03 db class
;   +0x04 db subclass
;   +0x05 db irq
;   +0x06 dw vendor_id
;   +0x08 dw device_id
;   +0x0A dw pad
;   +0x0C dd bar0
;   +0x10 db bar0_is_io
;   +0x11 db[15] reserved
; ============================================================================

PCI_CFG_ADDR    equ 0xCF8
PCI_CFG_DATA    equ 0xCFC
PCI_MAX_DEVS    equ 32
PCI_ENTRY_SZ    equ 32

PE_BUS          equ 0x00
PE_SLOT         equ 0x01
PE_FUNC         equ 0x02
PE_CLASS        equ 0x03
PE_SUBCLASS     equ 0x04
PE_IRQ          equ 0x05
PE_VENDOR       equ 0x06
PE_DEVICE       equ 0x08
PE_BAR0         equ 0x0C
PE_BAR0_IO      equ 0x10

; Read 32-bit PCI config dword:
; Input:  BL=bus, BH=slot, CL=func, CH=offset (4-byte aligned)
; Output: EAX=dword
pci_read_dword:
    push edx
    mov eax, 0x80000000
    movzx edx, bl
    shl edx, 16
    or eax, edx
    movzx edx, bh
    shl edx, 11
    or eax, edx
    movzx edx, cl
    and edx, 7
    shl edx, 8
    or eax, edx
    movzx edx, ch
    and edx, 0xFC
    or eax, edx
    mov dx, PCI_CFG_ADDR
    out dx, eax
    mov dx, PCI_CFG_DATA
    in eax, dx
    pop edx
    ret

; Write 32-bit PCI config dword:
; Input: BL=bus, BH=slot, CL=func, CH=offset, EAX=value
pci_write_dword:
    push eax
    push edx
    push eax
    mov eax, 0x80000000
    movzx edx, bl
    shl edx, 16
    or eax, edx
    movzx edx, bh
    shl edx, 11
    or eax, edx
    movzx edx, cl
    and edx, 7
    shl edx, 8
    or eax, edx
    movzx edx, ch
    and edx, 0xFC
    or eax, edx
    mov dx, PCI_CFG_ADDR
    out dx, eax
    pop eax
    mov dx, PCI_CFG_DATA
    out dx, eax
    pop edx
    pop eax
    ret

; Write 16-bit PCI config word:
; Input: BL=bus, BH=slot, CL=func, CH=offset, AX=value
pci_write_word:
    push eax
    push edx
    push eax
    mov eax, 0x80000000
    movzx edx, bl
    shl edx, 16
    or eax, edx
    movzx edx, bh
    shl edx, 11
    or eax, edx
    movzx edx, cl
    and edx, 7
    shl edx, 8
    or eax, edx
    movzx edx, ch
    and edx, 0xFC
    or eax, edx
    mov dx, PCI_CFG_ADDR
    out dx, eax
    pop eax
    mov dx, PCI_CFG_DATA
    test ch, 2
    jz .pw_lo
    add dx, 2
.pw_lo:
    out dx, ax
    pop edx
    pop eax
    ret

; Enable Memory Space (bit 1) and Bus Master (bit 2) on PCI device
; Input: BL=bus, BH=slot, CL=func
pci_enable_mem_bm:
    push eax
    push ecx
    mov ch, 0x04
    call pci_read_dword
    or eax, 0x00000006
    call pci_write_dword
    pop ecx
    pop eax
    ret

; Enable I/O Space (bit 0), Memory Space (bit 1), and Bus Master (bit 2)
; Input: BL=bus, BH=slot, CL=func
pci_enable_io_mem_bm:
    push eax
    push ecx
    mov ch, 0x04
    call pci_read_dword
    or eax, 0x00000007
    call pci_write_dword
    pop ecx
    pop eax
    ret

; ----------------------------------------------------------------------------
; pci_scan: enumerates buses 0..7, slots 0..31, functions 0..7
; ----------------------------------------------------------------------------
pci_scan:
    pushad
    mov dword [pci_count], 0
    mov edi, PCI_TABLE_ADDR
    xor eax, eax
    mov ecx, (PCI_MAX_DEVS * PCI_ENTRY_SZ) / 4
    rep stosd

    xor bl, bl                          ; bus 0..7
.bus_loop:
    xor bh, bh                          ; slot 0..31
.slot_loop:
    xor cl, cl                          ; func 0
    mov ch, 0x00
    call pci_read_dword
    cmp ax, 0xFFFF
    je .next_slot

    ; Check header type bit 7 for multi-function device
    mov ch, 0x0C
    call pci_read_dword
    shr eax, 16
    and al, 0x80
    mov byte [pci_max_func], 1
    test al, al
    jz .func_loop
    mov byte [pci_max_func], 8

.func_loop:
    cmp dword [pci_count], PCI_MAX_DEVS
    jae .done
    mov ch, 0x00
    call pci_read_dword
    cmp ax, 0xFFFF
    je .next_func

    ; Compute table entry pointer
    mov esi, [pci_count]
    imul esi, PCI_ENTRY_SZ
    add esi, PCI_TABLE_ADDR

    mov [esi + PE_BUS], bl
    mov [esi + PE_SLOT], bh
    mov [esi + PE_FUNC], cl
    mov [esi + PE_VENDOR], ax
    shr eax, 16
    mov [esi + PE_DEVICE], ax

    ; Class/Subclass (offset 0x08: class=byte 3, subclass=byte 2)
    mov ch, 0x08
    call pci_read_dword
    shr eax, 16
    mov [esi + PE_SUBCLASS], al
    mov [esi + PE_CLASS], ah

    ; BAR0 (offset 0x10)
    mov ch, 0x10
    call pci_read_dword
    test al, 1
    jz .bar_mem
    mov byte [esi + PE_BAR0_IO], 1
    and eax, 0xFFFFFFFC
    jmp .save_bar
.bar_mem:
    mov byte [esi + PE_BAR0_IO], 0
    and eax, 0xFFFFFFF0
.save_bar:
    mov [esi + PE_BAR0], eax

    ; Interrupt Line (offset 0x3C low byte)
    mov ch, 0x3C
    call pci_read_dword
    mov [esi + PE_IRQ], al

    inc dword [pci_count]

.next_func:
    inc cl
    cmp cl, [pci_max_func]
    jb .func_loop

.next_slot:
    inc bh
    cmp bh, 32
    jb .slot_loop

    inc bl
    cmp bl, 8
    jb .bus_loop

.done:
    popad
    ret

; ----------------------------------------------------------------------------
; pci_device_name: returns friendly label in ESI for entry pointed to by EDI
; ----------------------------------------------------------------------------
pci_device_name:
    push eax
    push ebx
    mov ax, [edi + PE_VENDOR]
    mov bx, [edi + PE_DEVICE]

    ; Check specific Vendor:Device IDs (ThinkPad X41 Tablet & QEMU)
    cmp ax, 0x8086
    jne .chk_atheros
    cmp bx, 0x4220
    je .n_2200bg
    cmp bx, 0x4223
    je .n_2915
    cmp bx, 0x4224
    je .n_2915
    cmp bx, 0x2590
    je .n_915gm
    cmp bx, 0x2592
    je .n_gma900
    cmp bx, 0x2641
    je .n_ich6_lpc
    cmp bx, 0x266F
    je .n_ich6_ide
    cmp bx, 0x2658
    je .n_ich6_usb
    cmp bx, 0x2659
    je .n_ich6_usb
    cmp bx, 0x265A
    je .n_ich6_usb
    cmp bx, 0x265B
    je .n_ich6_usb
    cmp bx, 0x265C
    je .n_ich6_ehci
    cmp bx, 0x266E
    je .n_ac97
    cmp bx, 0x2415
    je .n_ac97
    cmp bx, 0x100E
    je .n_e1000
    cmp bx, 0x1237
    je .n_i440fx
    cmp bx, 0x7000
    je .n_piix3
    jmp .by_class

.chk_atheros:
    cmp ax, 0x168C
    jne .chk_bcom
    cmp bx, 0x0013
    je .n_ar5212
    cmp bx, 0x1014
    je .n_ar5212_ibm
    jmp .by_class

.chk_bcom:
    cmp ax, 0x14E4
    jne .chk_ricoh
    cmp bx, 0x167D
    je .n_bcm5751m
    jmp .by_class

.chk_ricoh:
    cmp ax, 0x1180
    je .n_ricoh

.chk_vga_qemu:
    cmp ax, 0x1234
    je .n_qemu_vga
    cmp ax, 0x1013
    je .n_cirrus

.by_class:
    mov al, [edi + PE_CLASS]
    mov ah, [edi + PE_SUBCLASS]
    cmp ax, 0x8002
    je .n_cls_wifi
    cmp ax, 0x0002
    je .n_cls_eth
    cmp al, 0x03
    je .n_cls_vga
    cmp al, 0x04
    je .n_cls_audio
    cmp al, 0x0C
    je .n_cls_usb
    cmp al, 0x01
    je .n_cls_stor
    cmp al, 0x06
    je .n_cls_bridge
    mov esi, str_pci_other
    jmp .ret

.n_2200bg:      mov esi, str_pci_2200bg
                jmp .ret
.n_2915:        mov esi, str_pci_2915
                jmp .ret
.n_ar5212:      mov esi, str_pci_ar5212
                jmp .ret
.n_ar5212_ibm:  mov esi, str_pci_ar5212_ibm
                jmp .ret
.n_bcm5751m:    mov esi, str_pci_bcm
                jmp .ret
.n_915gm:       mov esi, str_pci_915gm
                jmp .ret
.n_gma900:      mov esi, str_pci_gma900
                jmp .ret
.n_ich6_lpc:    mov esi, str_pci_lpc
                jmp .ret
.n_ich6_ide:    mov esi, str_pci_ide
                jmp .ret
.n_ich6_usb:    mov esi, str_pci_usb
                jmp .ret
.n_ich6_ehci:   mov esi, str_pci_ehci
                jmp .ret
.n_ac97:        mov esi, str_pci_ac97
                jmp .ret
.n_ricoh:       mov esi, str_pci_ricoh
                jmp .ret
.n_e1000:       mov esi, str_pci_e1000
                jmp .ret
.n_i440fx:      mov esi, str_pci_i440fx
                jmp .ret
.n_piix3:       mov esi, str_pci_piix3
                jmp .ret
.n_qemu_vga:    mov esi, str_pci_qemu_vga
                jmp .ret
.n_cirrus:      mov esi, str_pci_cirrus
                jmp .ret
.n_cls_wifi:    mov esi, str_pci_cls_wifi
                jmp .ret
.n_cls_eth:     mov esi, str_pci_cls_eth
                jmp .ret
.n_cls_vga:     mov esi, str_pci_cls_vga
                jmp .ret
.n_cls_audio:   mov esi, str_pci_cls_audio
                jmp .ret
.n_cls_usb:     mov esi, str_pci_cls_usb
                jmp .ret
.n_cls_stor:    mov esi, str_pci_cls_stor
                jmp .ret
.n_cls_bridge:  mov esi, str_pci_cls_bridge
.ret:
    pop ebx
    pop eax
    ret

; Data
pci_count:      dd 0
pci_max_func:   db 1

str_pci_2200bg:     db "Intel PRO/Wireless 2200BG", 0
str_pci_2915:       db "Intel PRO/Wireless 2915ABG", 0
str_pci_ar5212:     db "Atheros AR5212 Wi-Fi", 0
str_pci_ar5212_ibm: db "IBM Atheros AR5212 a/b/g", 0
str_pci_bcm:        db "Broadcom BCM5751M GbE", 0
str_pci_915gm:      db "Intel 915GM Host Bridge", 0
str_pci_gma900:     db "Intel GMA 900 Graphics", 0
str_pci_lpc:        db "Intel ICH6-M LPC Bridge", 0
str_pci_ide:        db "Intel ICH6-M IDE/ATA", 0
str_pci_usb:        db "Intel ICH6-M USB UHCI", 0
str_pci_ehci:       db "Intel ICH6-M USB2 EHCI", 0
str_pci_ac97:       db "Intel ICH6-M AC'97 Audio", 0
str_pci_ricoh:      db "Ricoh CardBus/SD Ctrl", 0
str_pci_e1000:      db "Intel e1000 Ethernet", 0
str_pci_i440fx:     db "Intel i440FX Host Bridge", 0
str_pci_piix3:      db "Intel PIIX3 ISA Bridge", 0
str_pci_qemu_vga:   db "QEMU Bochs VGA", 0
str_pci_cirrus:     db "Cirrus Logic GD5446 VGA", 0
str_pci_cls_wifi:   db "Wireless Network Ctrl", 0
str_pci_cls_eth:    db "Ethernet Controller", 0
str_pci_cls_vga:    db "Display Controller", 0
str_pci_cls_audio:  db "Audio / Multimedia", 0
str_pci_cls_usb:    db "Serial Bus / USB", 0
str_pci_cls_stor:   db "Storage Controller", 0
str_pci_cls_bridge: db "PCI/ISA Bridge", 0
str_pci_other:      db "PCI Device", 0
