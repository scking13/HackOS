; ============================================================================
; HackOS Kernel - USB HID Boot Keyboard, Mouse & Gamepad Driver (v0.21)
; ============================================================================
; Non-blocking Interrupt IN polling over UHCI. Translates HID reports into
; ps2_inject_key / ps2_inject_mouse events so external USB keyboards, mice,
; and gamepads work seamlessly alongside PS/2 & Wacom input.
; ============================================================================

HID_MAX_SLOTS       equ 4
HS_SZ               equ 32
HS_USED             equ 0x00            ; db
HS_DEV_IDX          equ 0x01            ; db
HS_KIND             equ 0x02            ; db (USB_KIND_HID_*)
HS_SLOT             equ 0x03            ; db (UHCI slot 0..3)
HS_PREV_KEYS        equ 0x04            ; 6 bytes (prev keyboard report)
HS_PREV_BTNS        equ 0x0A            ; db (prev mouse/pad buttons)
HS_TD_PTR           equ 0x0C            ; dd
HS_BUF_PTR          equ 0x10            ; dd
HS_QH_PTR           equ 0x14            ; dd

usb_hid_init:
    pushad
    mov edi, USB_HID_STATE
    xor eax, eax
    mov ecx, (HID_MAX_SLOTS * HS_SZ) / 4
    rep stosd
    popad
    ret

; usb_hid_attach: EAX = usb_dev_idx
usb_hid_attach:
    pushad
    movzx eax, al
    mov [uh_dev_idx], al
    call usb_get_dev
    jnc .done
    cmp byte [esi + UD_EP_INTR], 0
    je .done

    ; Allocate HID slot (0..3)
    xor ecx, ecx
.fs:
    cmp ecx, HID_MAX_SLOTS
    jae .done
    mov eax, ecx
    shl eax, 5
    lea edi, [USB_HID_STATE + eax]
    cmp byte [edi + HS_USED], 0
    je .got
    inc ecx
    jmp .fs

.got:
    mov byte [edi + HS_USED], 1
    mov al, [uh_dev_idx]
    mov [edi + HS_DEV_IDX], al
    mov al, [esi + UD_KIND]
    mov [edi + HS_KIND], al
    mov al, [esi + UD_UHCI_SLOT]
    mov [edi + HS_SLOT], al
    mov [esi + UD_INTR_IDX], cl

    ; Compute per-slot QH, TD, and buf pointers inside UHCI slice
    movzx eax, byte [esi + UD_UHCI_SLOT]
    mov ebx, ecx
    shl ebx, 4                          ; * 16
    add ebx, USB_OFF_QH_INTR
    call usb_slot_ptr
    mov [edi + HS_QH_PTR], eax

    movzx eax, byte [esi + UD_UHCI_SLOT]
    mov ebx, ecx
    shl ebx, 5                          ; * 32
    add ebx, USB_OFF_INTR_TD
    call usb_slot_ptr
    mov [edi + HS_TD_PTR], eax

    movzx eax, byte [esi + UD_UHCI_SLOT]
    mov ebx, ecx
    shl ebx, 4                          ; * 16
    add ebx, USB_OFF_INTR_BUF
    call usb_slot_ptr
    mov [edi + HS_BUF_PTR], eax

    ; SET_PROTOCOL(0 = boot) for keyboard & mouse
    cmp byte [esi + UD_KIND], USB_KIND_HID_PAD
    je .arm
    mov dword [uh_setup], 0x00000B21    ; SET_PROTOCOL(boot=0)
    mov dword [uh_setup + 4], 0
    mov al, [esi + UD_INTF_NUM]
    mov [uh_setup + 4], al
    push dword 0
    push dword 0
    push dword 0
    push dword uh_setup
    movzx eax, byte [esi + UD_LOW_SPEED]
    push eax
    movzx eax, byte [esi + UD_MPS0]
    push eax
    movzx eax, byte [esi + UD_ADDR]
    push eax
    movzx eax, byte [esi + UD_UHCI_SLOT]
    push eax
    call usb_control_xfer
    add esp, 32

    ; SET_IDLE(0) for keyboard
    cmp byte [esi + UD_KIND], USB_KIND_HID_KBD
    jne .arm
    mov dword [uh_setup], 0x00000A21    ; SET_IDLE(0)
    mov dword [uh_setup + 4], 0
    mov al, [esi + UD_INTF_NUM]
    mov [uh_setup + 4], al
    push dword 0
    push dword 0
    push dword 0
    push dword uh_setup
    movzx eax, byte [esi + UD_LOW_SPEED]
    push eax
    movzx eax, byte [esi + UD_MPS0]
    push eax
    movzx eax, byte [esi + UD_ADDR]
    push eax
    movzx eax, byte [esi + UD_UHCI_SLOT]
    push eax
    call usb_control_xfer
    add esp, 32

.arm:
    mov byte [esi + UD_TOG_INTR], 0
    call uh_arm_td
.done:
    popad
    ret

; usb_hid_detach: EAX = usb_dev_idx
usb_hid_detach:
    pushad
    xor ecx, ecx
.dl:
    cmp ecx, HID_MAX_SLOTS
    jae .done
    mov ebx, ecx
    shl ebx, 5
    lea edi, [USB_HID_STATE + ebx]
    cmp byte [edi + HS_USED], 1
    jne .nx
    cmp [edi + HS_DEV_IDX], al
    jne .nx
    mov byte [edi + HS_USED], 0
    mov esi, [edi + HS_QH_PTR]
    test esi, esi
    jz .nx
    mov dword [esi + 4], UHCI_LP_TERM
.nx:
    inc ecx
    jmp .dl
.done:
    popad
    ret

; EDI = hid state ptr, ESI = usb_dev ptr
uh_arm_td:
    pushad
    mov al, UHCI_PID_IN
    mov ah, [esi + UD_ADDR]
    mov bl, [esi + UD_EP_INTR]
    and bl, 0x0F
    mov bh, [esi + UD_TOG_INTR]
    movzx cx, byte [esi + UD_EP_INTR_MPS]
    test cx, cx
    jnz .m_ok
    mov cx, 8
.m_ok:
    cmp cx, 8
    jbe .m_cap
    mov cx, 8
.m_cap:
    call usb_make_token
    mov edx, [edi + HS_TD_PTR]
    mov dword [edx + 0], UHCI_LP_TERM
    mov ecx, UHCI_TD_ACTIVE | UHCI_TD_CERR3 | UHCI_TD_SPD
    cmp byte [esi + UD_LOW_SPEED], 1
    jne .fs
    or ecx, UHCI_TD_LS
.fs:
    mov [edx + 4], ecx
    mov [edx + 8], eax
    mov eax, [edi + HS_BUF_PTR]
    mov [edx + 12], eax
    mov eax, [edi + HS_QH_PTR]
    mov [eax + 4], edx
    popad
    ret

; usb_hid_poll: non-blocking check of all active HID interrupt TDs
usb_hid_poll:
    pushad
    xor ecx, ecx
.pl:
    cmp ecx, HID_MAX_SLOTS
    jae .done
    mov ebx, ecx
    shl ebx, 5
    lea edi, [USB_HID_STATE + ebx]
    cmp byte [edi + HS_USED], 1
    jne .nx
    mov edx, [edi + HS_TD_PTR]
    mov eax, [edx + 4]                  ; td->ctrl
    test eax, UHCI_TD_ACTIVE
    jnz .nx                             ; still waiting

    push ecx
    movzx eax, byte [edi + HS_DEV_IDX]
    call usb_get_dev
    pop ecx
    jnc .nx

    test dword [edx + 4], UHCI_TD_ERR_MASK
    jnz .rearm

    xor byte [esi + UD_TOG_INTR], 1
    push esi
    mov ebp, [edi + HS_BUF_PTR]
    mov al, [edi + HS_KIND]
    cmp al, USB_KIND_HID_KBD
    je .do_kbd
    cmp al, USB_KIND_HID_MOUSE
    je .do_mouse
    jmp .rearm_p
.do_kbd:
    call uh_handle_kbd
    jmp .rearm_p
.do_mouse:
    call uh_handle_mouse
.rearm_p:
    pop esi
.rearm:
    call uh_arm_td
.nx:
    inc ecx
    jmp .pl
.done:
    popad
    ret

; EBP = 4-byte boot mouse report [btns, dx, dy, wheel]
uh_handle_mouse:
    pushad
    mov al, [ebp + 0]
    and al, 0x07
    movsx ebx, byte [ebp + 1]
    movsx ecx, byte [ebp + 2]
    movsx edx, byte [ebp + 3]
    call ps2_inject_mouse
    popad
    ret

; EBP = 8-byte boot keyboard report [mods, resv, k0..k5], EDI = hid state
uh_handle_kbd:
    pushad
    mov al, [ebp + 0]
    xor ah, ah
    test al, 0x22                       ; LShift | RShift
    jz .m1
    or ah, KMOD_SHIFT
.m1:
    test al, 0x11                       ; LCtrl | RCtrl
    jz .m2
    or ah, KMOD_CTRL
.m2:
    test al, 0x44                       ; LAlt | RAlt
    jz .m3
    or ah, KMOD_ALT
.m3:
    mov [uh_mods], ah

    ; Check each of the 6 keys for newly pressed edges
    xor ecx, ecx
.kl:
    cmp ecx, 6
    jae .save_prev
    mov al, [ebp + 2 + ecx]
    test al, al
    jz .knx
    ; Was it already down in HS_PREV_KEYS?
    push ecx
    xor edx, edx
.chk_p:
    cmp edx, 6
    jae .is_new
    cmp al, [edi + HS_PREV_KEYS + edx]
    je .already
    inc edx
    jmp .chk_p
.is_new:
    pop ecx
    call uh_translate_usage
    test al, al
    jz .knx
    mov ah, [uh_mods]
    call ps2_inject_key
    jmp .knx
.already:
    pop ecx
.knx:
    inc ecx
    jmp .kl

.save_prev:
    push esi
    push edi
    lea esi, [ebp + 2]
    add edi, HS_PREV_KEYS
    mov ecx, 6
    rep movsb
    pop edi
    pop esi
    popad
    ret

; AL = HID usage code, [uh_mods] -> AL = HackOS ASCII/special key (0 = ignore)
uh_translate_usage:
    push ebx
    movzx ebx, al
    cmp ebx, 0x52
    ja .zero
    test byte [uh_mods], KMOD_SHIFT
    jnz .sh
    mov al, [hid_us_norm + ebx]
    pop ebx
    ret
.sh:
    mov al, [hid_us_shift + ebx]
    pop ebx
    ret
.zero:
    xor al, al
    pop ebx
    ret

uh_dev_idx:     db 0
uh_mods:        db 0
uh_setup:       times 8 db 0

hid_us_norm:
    db 0,0,0,0,'a','b','c','d','e','f','g','h','i','j','k','l' ; 00..0F
    db 'm','n','o','p','q','r','s','t','u','v','w','x','y','z','1','2' ; 10..1F
    db '3','4','5','6','7','8','9','0',10,27,8,9,' ','-','=','[' ; 20..2F
    db ']','\',0,';',"'",'`',',','.','/',0,0,0,0,0,0,0 ; 30..3F
    db 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0x82 ; 40..4F (Right=0x82)
    db 0x81,0x84,0x83 ; 50=Left, 51=Down, 52=Up

hid_us_shift:
    db 0,0,0,0,'A','B','C','D','E','F','G','H','I','J','K','L'
    db 'M','N','O','P','Q','R','S','T','U','V','W','X','Y','Z','!','@'
    db '#','$','%','^','&','*','(',')',10,27,8,9,' ','_','+','{'
    db '}','|',0,':','"','~','<','>','?',0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0x82
    db 0x81,0x84,0x83
