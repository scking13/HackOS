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

    ; Wire CPU exception vectors 0..31 to diagnostic panic stubs
    mov edi, idt_table
    xor ecx, ecx
.fill_exc:
    mov eax, [isr_exc_table + ecx*4]
    call .set_gate
    add edi, 8
    inc ecx
    cmp ecx, 32
    jb .fill_exc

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

    ; Ring-3 Syscall (int 0x80) and Return (int 0x81) gates (DPL=3, attr 0xEE)
    mov edi, idt_table + (0x80 * 8)
    mov eax, isr_syscall_80
    call .set_gate_user
    mov edi, idt_table + (0x81 * 8)
    mov eax, isr_ring3_ret_81
    call .set_gate_user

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

.set_gate_user:
    push eax
    mov word [edi + 0], ax
    mov word [edi + 2], 0x0008
    mov byte [edi + 4], 0x00
    mov byte [edi + 5], 0xEE            ; Present, DPL=3, 32-bit interrupt gate
    shr eax, 16
    mov word [edi + 6], ax
    pop eax
    ret

isr_default:
    iretd

isr_pic1_spurious:
    push eax
    mov al, 0x0B                        ; OCW3: read ISR
    out PIC1_CMD, al
    in al, PIC1_CMD
    test al, 0x80                       ; IRQ7 actually in-service?
    jz .done
    mov al, 0x20
    out PIC1_CMD, al
.done:
    pop eax
    iretd

isr_pic2_spurious:
    push eax
    mov al, 0x0B                        ; OCW3: read Slave ISR
    out PIC2_CMD, al
    in al, PIC2_CMD
    test al, 0x80                       ; IRQ15 actually in-service?
    jz .eoi_m
    mov al, 0x20
    out PIC2_CMD, al
.eoi_m:
    mov al, 0x20                        ; Always EOI Master IRQ2 cascade
    out PIC1_CMD, al
    pop eax
    iretd

irq0_pit:
    pushad
    push ds
    push es
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    cld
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
    mov byte [blink_dirty], 1

.check_sec:
    inc dword [sec_counter]
    cmp dword [sec_counter], 100
    jb .eoi
    mov dword [sec_counter], 0
    inc dword [uptime_secs]
    mov byte [rtc_dirty], 1

.eoi:
    mov al, 0x20
    out PIC1_CMD, al

    ; Preemptive kernel thread slice (20 ms, ONLY in Ring 0 and unlocked!)
    cmp byte [sched_enabled], 1
    jne .no_preempt
    cmp dword [sched_lock_depth], 0
    jne .no_preempt
    cmp byte [r3_in_user], 0
    jne .no_preempt
    dec dword [sched_slice]
    jnz .no_preempt
    mov dword [sched_slice], 2
    call sched_pick_next
    cmp eax, [sched_cur_tid]
    je .no_preempt
    mov ebx, [sched_cur_tid]
    imul esi, ebx, SCHED_TCB_SZ
    add esi, SCHED_TCB_BASE
    mov [esi + TCB_ESP], esp
    cmp byte [esi + TCB_STATE], TS_RUNNING
    jne .sw_ld
    mov byte [esi + TCB_STATE], TS_READY
.sw_ld:
    imul edi, eax, SCHED_TCB_SZ
    add edi, SCHED_TCB_BASE
    mov byte [edi + TCB_STATE], TS_RUNNING
    inc dword [edi + TCB_SWITCHES]
    inc dword [sched_switches]
    mov [sched_cur_tid], eax
    mov esp, [edi + TCB_ESP]
.no_preempt:
    pop es
    pop ds
    popad
    iretd

; ----------------------------------------------------------------------------
; CPU Exception Stubs (0..31) & Cyberpunk Kernel Panic Screen
; ----------------------------------------------------------------------------
%macro EXC_NOERR 1
isr_exc_%1:
    push dword 0
    push dword %1
    jmp isr_exception_common
%endmacro

%macro EXC_ERR 1
isr_exc_%1:
    push dword %1
    jmp isr_exception_common
%endmacro

EXC_NOERR 0
EXC_NOERR 1
EXC_NOERR 2
EXC_NOERR 3
EXC_NOERR 4
EXC_NOERR 5
EXC_NOERR 6
EXC_NOERR 7
EXC_ERR   8
EXC_NOERR 9
EXC_ERR   10
EXC_ERR   11
EXC_ERR   12
EXC_ERR   13
EXC_ERR   14
EXC_NOERR 15
EXC_NOERR 16
EXC_ERR   17
EXC_NOERR 18
EXC_NOERR 19
EXC_NOERR 20
EXC_ERR   21
EXC_NOERR 22
EXC_NOERR 23
EXC_NOERR 24
EXC_NOERR 25
EXC_NOERR 26
EXC_NOERR 27
EXC_NOERR 28
EXC_NOERR 29
EXC_NOERR 30
EXC_NOERR 31

isr_exc_table:
%assign _i 0
%rep 32
    dd isr_exc_%+_i
%assign _i _i + 1
%endrep

; Stack frame after pushad:
;   [ebp+0]  EDI   [ebp+4]  ESI   [ebp+8]  EBP   [ebp+12] orig_ESP
;   [ebp+16] EBX   [ebp+20] EDX   [ebp+24] ECX   [ebp+28] EAX
;   [ebp+32] VEC   [ebp+36] ERR   [ebp+40] EIP   [ebp+44] CS   [ebp+48] EFLAGS
isr_exception_common:
    cli
    cld
    pushad
    mov ebp, esp
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax

    ; Check if fault originated in Ring 3 (saved CS RPL == 3)
    test word [ebp + 44], 3
    jnz .check_r3_pf

    ; Ring-0 #PF: check if it hit a lazy demand-paged kernel arena!
    cmp dword [ebp + 32], 14
    jne .kernel_panic
    test dword [ebp + 36], 1
    jnz .kernel_panic
    mov eax, cr2
    call vmm_handle_lazy_pf
    jnc .kernel_panic
    popad
    add esp, 8
    iretd

.check_r3_pf:

    ; Auto-grow Ring-3 stack on not-present #PF inside [USER_STACK_MIN .. PC_STACK_LOW)
    ; Map every page from cr2 & ~0xFFF up to old PC_STACK_LOW so >4 KB prologues never leave gaps.
    cmp dword [ebp + 32], 14            ; #PF
    jne .r3_kill
    test dword [ebp + 36], 1            ; protection violation (present=1)?
    jnz .r3_kill
    mov eax, cr2
    cmp eax, USER_STACK_MIN
    jb .r3_kill
    mov ebx, [r3_active_proc]
    test ebx, ebx
    jz .r3_kill
    cmp eax, [ebx + PC_STACK_LOW]
    jae .r3_kill
    and eax, 0xFFFFF000
    push eax                            ; save target_low
    mov edx, eax                        ; cursor = target_low
.grow_l:
    cmp edx, [ebx + PC_STACK_LOW]
    jae .grow_done
    push edx
    call pmm_alloc_page
    pop edx
    jnc .grow_fail
    mov esi, eax
    mov eax, [ebx + PC_PD_PHYS]
    mov ecx, 0x007                      ; PTE_P | PTE_RW | PTE_US
    push edx
    call vmm_map_user_page
    pop edx
    jnc .grow_fail_free
    add edx, 4096
    jmp .grow_l
.grow_fail_free:
    mov eax, esi
    call pmm_free_page
.grow_fail:
    pop eax                             ; discard target_low
    jmp .r3_kill
.grow_done:
    pop edx                             ; target_low
    mov [ebx + PC_STACK_LOW], edx
    ; Restore Ring-3 data segments & resume faulting instruction
    popad
    add esp, 8                          ; pop VEC and ERR
    push eax
    mov ax, 0x23
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    pop eax
    iretd

.r3_kill:
    jmp ring3_handle_fault

.kernel_panic:
    call gfx_reset_clip

    ; Draw panic panel directly into backbuffer and flush
    mov eax, 80
    mov ebx, 120
    mov ecx, 480
    mov edx, 220
    mov esi, 0x00240812
    call gfx_fill_rect
    mov esi, 0x00FF2060
    call gfx_rect_outline
    add eax, 1
    add ebx, 1
    sub ecx, 2
    sub edx, 2
    mov esi, 0x0000F0FF
    call gfx_rect_outline

    ; Title
    mov eax, 98
    mov ebx, 136
    mov esi, str_panic_title
    mov edi, 0x00FF6080
    call gfx_draw_string

    ; Line 1: VEC=XX  ERR=XXXXXXXX  EIP=XXXXXXXX
    mov edi, panic_line
    mov esi, str_p_vec
    call panic_copy_z
    mov eax, [ebp + 32]
    call panic_hex8
    mov esi, str_p_err
    call panic_copy_z
    mov eax, [ebp + 36]
    call panic_hex32
    mov esi, str_p_eip
    call panic_copy_z
    mov eax, [ebp + 40]
    call panic_hex32
    mov byte [edi], 0
    mov eax, 98
    mov ebx, 168
    mov esi, panic_line
    mov edi, 0x0000F0FF
    call gfx_draw_string

    ; Line 2: EAX/EBX/ECX
    mov edi, panic_line
    mov esi, str_p_eax
    call panic_copy_z
    mov eax, [ebp + 28]
    call panic_hex32
    mov esi, str_p_ebx
    call panic_copy_z
    mov eax, [ebp + 16]
    call panic_hex32
    mov esi, str_p_ecx
    call panic_copy_z
    mov eax, [ebp + 24]
    call panic_hex32
    mov byte [edi], 0
    mov eax, 98
    mov ebx, 194
    mov esi, panic_line
    mov edi, 0x00FFFFFF
    call gfx_draw_string

    ; Line 3: EDX/ESI/EDI
    mov edi, panic_line
    mov esi, str_p_edx
    call panic_copy_z
    mov eax, [ebp + 20]
    call panic_hex32
    mov esi, str_p_esi
    call panic_copy_z
    mov eax, [ebp + 4]
    call panic_hex32
    mov esi, str_p_edi
    call panic_copy_z
    mov eax, [ebp + 0]
    call panic_hex32
    mov byte [edi], 0
    mov eax, 98
    mov ebx, 214
    mov esi, panic_line
    mov edi, 0x00FFFFFF
    call gfx_draw_string

    ; Line 4: EBP/ESP/FLG
    mov edi, panic_line
    mov esi, str_p_ebp
    call panic_copy_z
    mov eax, [ebp + 8]
    call panic_hex32
    mov esi, str_p_esp
    call panic_copy_z
    mov eax, [ebp + 12]
    call panic_hex32
    mov esi, str_p_flg
    call panic_copy_z
    mov eax, [ebp + 48]
    call panic_hex32
    mov byte [edi], 0
    mov eax, 98
    mov ebx, 234
    mov esi, panic_line
    mov edi, 0x00FFFFFF
    call gfx_draw_string

    ; Footer
    mov eax, 98
    mov ebx, 286
    mov esi, str_panic_halt
    mov edi, 0x00FFB800
    call gfx_draw_string

    call gfx_present_full
.halt:
    cli
    hlt
    jmp .halt

panic_copy_z:
    lodsb
    test al, al
    jz .d
    mov [edi], al
    inc edi
    jmp panic_copy_z
.d:
    ret

panic_hex8:
    push eax
    push ebx
    mov ebx, eax
    shr ebx, 4
    and ebx, 0x0F
    mov bl, [panic_hexc + ebx]
    mov [edi], bl
    inc edi
    and eax, 0x0F
    mov al, [panic_hexc + eax]
    mov [edi], al
    inc edi
    pop ebx
    pop eax
    ret

panic_hex32:
    push ecx
    push eax
    mov ecx, 4
.l:
    rol eax, 8
    call panic_hex8
    dec ecx
    jnz .l
    pop eax
    pop ecx
    ret

panic_hexc:      db "0123456789ABCDEF"
str_panic_title: db "HACKOS 95 KERNEL PANIC - CPU EXCEPTION", 0
str_p_vec:       db "VEC=", 0
str_p_err:       db "  ERR=", 0
str_p_eip:       db "  EIP=", 0
str_p_eax:       db "EAX=", 0
str_p_ebx:       db "  EBX=", 0
str_p_ecx:       db "  ECX=", 0
str_p_edx:       db "EDX=", 0
str_p_esi:       db "  ESI=", 0
str_p_edi:       db "  EDI=", 0
str_p_ebp:       db "EBP=", 0
str_p_esp:       db "  ESP=", 0
str_p_flg:       db "  FLG=", 0
str_panic_halt:  db "System halted. Press power/reset to reboot.", 0

idt_desc:
    dw (256 * 8) - 1
    dd idt_table

pit_ticks:      dd 0
irq_pit_cnt:    dd 0
uptime_secs:    dd 0
blink_counter:  dd 0
sec_counter:    dd 0
cursor_blink:   db 1
blink_dirty:    db 0
