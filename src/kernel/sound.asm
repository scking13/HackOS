; ============================================================================
; HackOS Kernel - Non-Blocking Hardware PC Speaker Chime Engine
; ============================================================================
; Uses PIT Channel 2 (0x43 / 0x42) and System Control Port B (0x61).
; Melodies are arrays of (dw freq_hz, dw duration_ticks) ending with (0, 0).
; freq_hz == 1 denotes a silent rest.
; ============================================================================

sound_init:
    push eax
    in al, 0x61
    and al, 0xFC                        ; mute speaker
    out 0x61, al
    mov dword [sound_ptr], 0
    mov dword [sound_ticks_left], 0
    pop eax
    ret

; Start playing melody at ESI
sound_play_melody:
    push eax
    push esi
    mov [sound_ptr], esi
    call sound_load_note
    pop esi
    pop eax
    ret

; Internal: load note at [sound_ptr]
sound_load_note:
    push eax
    push ebx
    push edx
    push esi

    mov esi, [sound_ptr]
    test esi, esi
    jz .stop

    movzx ebx, word [esi + 0]           ; freq_hz
    movzx eax, word [esi + 2]           ; duration_ticks
    test bx, bx
    jz .stop

    mov [sound_ticks_left], eax
    add dword [sound_ptr], 4

    cmp bx, 1
    je .rest

    ; Program PIT Channel 2 = 1193182 / freq_hz
    mov eax, 1193182
    xor edx, edx
    div ebx
    mov ebx, eax

    mov al, 0xB6                        ; ch 2, lobyte/hibyte, mode 3 square
    out 0x43, al
    mov al, bl
    out 0x42, al
    mov al, bh
    out 0x42, al

    ; Enable speaker gate + data (bits 0 and 1 of port 0x61)
    in al, 0x61
    or al, 0x03
    out 0x61, al
    jmp .done

.rest:
    in al, 0x61
    and al, 0xFC
    out 0x61, al
    jmp .done

.stop:
    in al, 0x61
    and al, 0xFC
    out 0x61, al
    mov dword [sound_ptr], 0
    mov dword [sound_ticks_left], 0

.done:
    pop esi
    pop edx
    pop ebx
    pop eax
    ret

; Called from IRQ0 PIT handler at 100 Hz
sound_tick:
    cmp dword [sound_ticks_left], 0
    je .done
    dec dword [sound_ticks_left]
    jnz .done
    call sound_load_note
.done:
    ret

; ----------------------------------------------------------------------------
; Sound State & Built-in Melodies
; ----------------------------------------------------------------------------
sound_ptr:          dd 0
sound_ticks_left:   dd 0

; Crisp 3-note Cyber 3.11 boot chord (C5 - E5 - G5)
melody_boot:
    dw 523, 7
    dw 659, 7
    dw 784, 12
    dw 0, 0

; Triumphant 4-note Wi-Fi connected chime (E5 - G#5 - B5 - E6)
melody_wifi_ok:
    dw 659, 6
    dw 831, 6
    dw 988, 6
    dw 1319, 14
    dw 0, 0

; Crisp 2-beep reminder / action chime
melody_alarm:
    dw 880, 6
    dw 1, 4
    dw 1175, 10
    dw 0, 0
