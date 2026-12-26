; ============================================================================
; HackOS Kernel - IDT, 8259 PIC Remap, and 100 Hz PIT Timer (v0.2)
; ============================================================================

PIC1_CMD    equ 0x20
PIC1_DATA   equ 0x21
PIC2_CMD    equ 0xA0
PIC2_DATA   equ 0xA1

idt_init:
    pushad

    ; Fill all 256 IDT entries with safe default ISR
    mov edi, idt_table
    mov ecx, 256
    mov eax, isr_default
.fill:
    call .set_gate
    add edi, 8
    loop .fill

    ; Override hardware IRQs we handle
    mov edi, idt_table + (0x20 * 8)     ; IRQ 0: PIT timer
    mov eax, irq0_pit
    call .set_gate

    mov edi, idt_table + (0x21 * 8)     ; IRQ 1: PS/2 keyboard
    mov eax, irq1_keyboard
    call .set_gate

    mov edi, idt_table + (0x23 * 8)     ; IRQ 3: COM2 (Wacom fallback)
    mov eax, irq_wacom_serial
    call .set_gate

    mov edi, idt_table + (0x24 * 8)     ; IRQ 4: COM1 / COM3 (Wacom / QEMU test)
    mov eax, irq_wacom_serial
    call .set_gate

    mov edi, idt_table + (0x25 * 8)     ; IRQ 5: X41 Tablet WACF004 (0x0200)
    mov eax, irq_wacom_serial
    call .set_gate

    mov edi, idt_table + (0x2C * 8)     ; IRQ 12: PS/2 mouse / TrackPoint
    mov eax, irq12_mouse
    call .set_gate

    ; Spurious IRQ guards
    mov edi, idt_table + (0x27 * 8)     ; IRQ 7
    mov eax, isr_pic1_spurious
    call .set_gate
    mov edi, idt_table + (0x2F * 8)     ; IRQ 15
    mov eax, isr_pic2_spurious
    call .set_gate

    ; Remap 8259 PIC: Master -> 0x20..0x27, Slave -> 0x28..0x2F
    mov al, 0x11
    out PIC1_CMD, al
    out 0x80, al
    out PIC2_CMD, al
    out 0x80, al

    mov al, 0x20
    out PIC1_DATA, al
    out 0x80, al
    mov al, 0x28
    out PIC2_DATA, al
    out 0x80, al

    mov al, 0x04
    out PIC1_DATA, al
    out 0x80, al
    mov al, 0x02
    out PIC2_DATA, al
    out 0x80, al

    mov al, 0x01
    out PIC1_DATA, al
    out 0x80, al
    out PIC2_DATA, al
    out 0x80, al

    ; Unmask:
    ;   Master: IRQ0(PIT), IRQ1(KBD), IRQ2(Cascade), IRQ3, IRQ4, IRQ5 => 0xC0
    ;   Slave:  IRQ12 (PS/2 Aux / TrackPoint)                          => 0xEF
    mov al, 0xC0
    out PIC1_DATA, al
    out 0x80, al
    mov al, 0xEF
    out PIC2_DATA, al
    out 0x80, al

    ; Program PIT Channel 0 to 100 Hz (1193182 / 100 = 11932 = 0x2E9C)
    mov al, 0x36
    out 0x43, al
    out 0x80, al
    mov al, 0x9C
    out 0x40, al
    out 0x80, al
    mov al, 0x2E
    out 0x40, al
    out 0x80, al

    lidt [idt_desc]
    popad
    ret

; Helper: write 32-bit interrupt gate (selector 0x08, attr 0x8E)
.set_gate:
    push eax
    mov word [edi + 0], ax
    mov word [edi + 2], 0x0008
    mov byte [edi + 4], 0x00
    mov byte [edi + 5], 0x8E
    shr eax, 16
    mov word [edi + 6], ax
    pop eax
    ret

isr_default:
    iretd

isr_pic1_spurious:
    push eax
    mov al, 0x20
    out PIC1_CMD, al
    pop eax
    iretd

isr_pic2_spurious:
    push eax
    mov al, 0x20
    out PIC2_CMD, al
    out PIC1_CMD, al
    pop eax
    iretd

irq0_pit:
    pushad
    inc dword [pit_ticks]
    inc dword [irq_pit_cnt]

    ; Advance non-blocking PC speaker chime engine
    call sound_tick

    ; Toggle cursor blink every 50 ticks (0.5 s)
    inc dword [blink_counter]
    cmp dword [blink_counter], 50
    jb .check_sec
    mov dword [blink_counter], 0
    xor byte [cursor_blink], 1
    mov byte [gui_full_dirty], 1

.check_sec:
    inc dword [sec_counter]
    cmp dword [sec_counter], 100
    jb .eoi
    mov dword [sec_counter], 0
    inc dword [uptime_secs]
    mov byte [rtc_dirty], 1
    mov byte [gui_full_dirty], 1

.eoi:
    mov al, 0x20
    out PIC1_CMD, al
    popad
    iretd

align 8
idt_table:
    times 256 dq 0

idt_desc:
    dw (256 * 8) - 1
    dd idt_table

pit_ticks:      dd 0
irq_pit_cnt:    dd 0
uptime_secs:    dd 0
blink_counter:  dd 0
sec_counter:    dd 0
cursor_blink:   db 1
