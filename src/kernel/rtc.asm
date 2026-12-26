; ============================================================================
; HackOS Kernel - CMOS Real-Time Clock (RTC) & Gregorian Calendar Math
; ============================================================================

CMOS_ADDR   equ 0x70
CMOS_DATA   equ 0x71

rtc_read_reg:
    out CMOS_ADDR, al
    out 0x80, al
    in al, CMOS_DATA
    ret

; Converts BCD byte in AL to binary byte in AL
bcd_to_bin:
    push ebx
    mov bl, al
    shr bl, 4
    imul ebx, 10
    and al, 0x0F
    add al, bl
    pop ebx
    ret

; ----------------------------------------------------------------------------
; rtc_read: reads CMOS hardware clock safely into rtc_year..rtc_sec
; ----------------------------------------------------------------------------
rtc_read:
    pushad

    ; Wait for Update-In-Progress (Reg 0x0A bit 7) to clear (bounded)
    mov ecx, 100000
.wait_uip:
    mov al, 0x0A
    call rtc_read_reg
    test al, 0x80
    jz .read_regs
    dec ecx
    jnz .wait_uip

.read_regs:
    mov al, 0x00
    call rtc_read_reg
    mov [rtc_sec], al

    mov al, 0x02
    call rtc_read_reg
    mov [rtc_min], al

    mov al, 0x04
    call rtc_read_reg
    mov [rtc_hour], al

    mov al, 0x07
    call rtc_read_reg
    mov [rtc_day], al

    mov al, 0x08
    call rtc_read_reg
    mov [rtc_month], al

    mov al, 0x09
    call rtc_read_reg
    mov [rtc_year_lo], al

    ; Read century register 0x32 (fallback to 20 if out of 19..21)
    mov al, 0x32
    call rtc_read_reg
    mov [rtc_century], al

    ; Read Status Register B to detect BCD vs Binary and 12h vs 24h mode
    mov al, 0x0B
    call rtc_read_reg
    mov bl, al                          ; BL = reg B

    ; Check PM bit on hour before BCD conversion
    mov bh, [rtc_hour]
    and bh, 0x80                        ; BH = 0x80 if PM in 12h mode
    and byte [rtc_hour], 0x7F

    ; Convert BCD -> binary if bit 2 of Reg B is 0
    test bl, 0x04
    jnz .is_bin
    mov al, [rtc_sec]
    call bcd_to_bin
    mov [rtc_sec], al
    mov al, [rtc_min]
    call bcd_to_bin
    mov [rtc_min], al
    mov al, [rtc_hour]
    call bcd_to_bin
    mov [rtc_hour], al
    mov al, [rtc_day]
    call bcd_to_bin
    mov [rtc_day], al
    mov al, [rtc_month]
    call bcd_to_bin
    mov [rtc_month], al
    mov al, [rtc_year_lo]
    call bcd_to_bin
    mov [rtc_year_lo], al
    mov al, [rtc_century]
    call bcd_to_bin
    mov [rtc_century], al

.is_bin:
    ; Convert 12h to 24h if bit 1 of Reg B is 0
    test bl, 0x02
    jnz .hour_ok
    test bh, bh
    jz .chk_12am
    cmp byte [rtc_hour], 12
    je .hour_ok
    add byte [rtc_hour], 12
    jmp .hour_ok
.chk_12am:
    cmp byte [rtc_hour], 12
    jne .hour_ok
    mov byte [rtc_hour], 0

.hour_ok:
    ; Build full 4-digit year
    movzx eax, byte [rtc_century]
    cmp eax, 19
    jb .fix_cent
    cmp eax, 21
    jbe .cent_ok
.fix_cent:
    mov eax, 20
.cent_ok:
    imul eax, 100
    movzx edx, byte [rtc_year_lo]
    add eax, edx
    mov [rtc_year], eax

    ; Sanity clamp month/day in case of uninitialized CMOS
    cmp byte [rtc_month], 1
    jb .fix_m
    cmp byte [rtc_month], 12
    jbe .m_ok
.fix_m:
    mov byte [rtc_month], 1
.m_ok:
    cmp byte [rtc_day], 1
    jb .fix_d
    cmp byte [rtc_day], 31
    jbe .d_ok
.fix_d:
    mov byte [rtc_day], 1
.d_ok:
    popad
    ret

; ----------------------------------------------------------------------------
; cal_days_in_month: EAX=year, EBX=month(1..12) -> EAX=days (28..31)
; ----------------------------------------------------------------------------
cal_days_in_month:
    push ebx
    push ecx
    push edx
    cmp ebx, 1
    jb .ret30
    cmp ebx, 12
    ja .ret30
    movzx ecx, byte [cal_month_days + ebx - 1]
    cmp ebx, 2
    jne .done
    ; Leap year: (y%4==0 && y%100!=0) || (y%400==0)
    push eax
    test eax, 3
    jnz .not_leap
    xor edx, edx
    mov ebx, 100
    div ebx
    test edx, edx
    jnz .is_leap
    pop eax
    push eax
    xor edx, edx
    mov ebx, 400
    div ebx
    test edx, edx
    jnz .not_leap
.is_leap:
    pop eax
    mov ecx, 29
    jmp .done
.not_leap:
    pop eax
.done:
    mov eax, ecx
    pop edx
    pop ecx
    pop ebx
    ret
.ret30:
    mov eax, 30
    pop edx
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; cal_day_of_week: Sakamoto's algorithm
; Input:  EAX=year, EBX=month(1..12), ECX=day(1..31)
; Output: EAX = 0 (Sun) .. 6 (Sat)
; ----------------------------------------------------------------------------
cal_day_of_week:
    push ebx
    push ecx
    push edx
    push esi

    mov esi, eax                        ; ESI = y
    cmp ebx, 3
    jge .no_adj
    dec esi                             ; if m < 3: y--
.no_adj:
    ; acc = y + y/4 - y/100 + y/400 + t[m-1] + d
    mov edi, esi
    mov eax, esi
    shr eax, 2                          ; y/4
    add edi, eax

    mov eax, esi
    xor edx, edx
    mov ebp, 100
    div ebp
    sub edi, eax                        ; - y/100

    mov eax, esi
    xor edx, edx
    mov ebp, 400
    div ebp
    add edi, eax                        ; + y/400

    movzx eax, byte [sakamoto_t + ebx - 1]
    add edi, eax
    add edi, ecx

    mov eax, edi
    xor edx, edx
    mov ebx, 7
    div ebx
    mov eax, edx                        ; remainder 0..6

    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; RTC Data
; ----------------------------------------------------------------------------
rtc_year:       dd 2026
rtc_century:    db 20
rtc_year_lo:    db 26
rtc_month:      db 1
rtc_day:        db 1
rtc_hour:       db 0
rtc_min:        db 0
rtc_sec:        db 0
rtc_dirty:      db 0

cal_month_days: db 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31
sakamoto_t:     db 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4
