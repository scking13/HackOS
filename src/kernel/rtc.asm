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
    sub esp, 8                          ; snapshot buffer for double-read consistency
    mov ebp, 16                         ; bounded retry count

.retry:
    call .wait_uip
    ; Snapshot read
    mov al, 0x00
    call rtc_read_reg
    mov [esp + 0], al
    mov al, 0x02
    call rtc_read_reg
    mov [esp + 1], al
    mov al, 0x04
    call rtc_read_reg
    mov [esp + 2], al
    mov al, 0x07
    call rtc_read_reg
    mov [esp + 3], al
    mov al, 0x08
    call rtc_read_reg
    mov [esp + 4], al
    mov al, 0x09
    call rtc_read_reg
    mov [esp + 5], al

    call .wait_uip
    jmp .read_regs
.wait_uip:
    mov ecx, 100000
.wu_l:
    mov al, 0x0A
    call rtc_read_reg
    test al, 0x80
    jz .wu_d
    dec ecx
    jnz .wu_l
.wu_d:
    ret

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

    ; Verify consistency across the 6 core time registers
    mov al, [rtc_sec]
    cmp al, [esp + 0]
    jne .mismatch
    mov al, [rtc_min]
    cmp al, [esp + 1]
    jne .mismatch
    mov al, [rtc_hour]
    cmp al, [esp + 2]
    jne .mismatch
    mov al, [rtc_day]
    cmp al, [esp + 3]
    jne .mismatch
    mov al, [rtc_month]
    cmp al, [esp + 4]
    jne .mismatch
    mov al, [rtc_year_lo]
    cmp al, [esp + 5]
    je .consistent
.mismatch:
    dec ebp
    jnz .retry
.consistent:
    add esp, 8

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
    push edi
    push ebp

    cmp ebx, 1
    jb .bad_m
    cmp ebx, 12
    jbe .m_ok
.bad_m:
    mov ebx, 1
.m_ok:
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

    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; cal_date_add_days: add signed day delta to Gregorian date
; Input:  EAX=year, EBX=month(1..12), ECX=day(1..31), EDX=signed delta_days
; Output: EAX=new_year, EBX=new_month, ECX=new_day (EDX,ESI,EDI,EBP preserved)
; ----------------------------------------------------------------------------
cal_date_add_days:
    push edx
    push esi
    push edi
    push ebp
    mov esi, edx
    test esi, esi
    jz .done
    jg .pos_loop
.neg_loop:
    dec ecx
    cmp ecx, 1
    jge .neg_next
    dec ebx
    cmp ebx, 1
    jge .neg_day
    mov ebx, 12
    dec eax
.neg_day:
    push eax
    call cal_days_in_month
    mov ecx, eax
    pop eax
.neg_next:
    inc esi
    jnz .neg_loop
    jmp .done
.pos_loop:
    push eax
    call cal_days_in_month
    mov ebp, eax
    pop eax
    inc ecx
    cmp ecx, ebp
    jle .pos_next
    mov ecx, 1
    inc ebx
    cmp ebx, 12
    jle .pos_next
    mov ebx, 1
    inc eax
.pos_next:
    dec esi
    jnz .pos_loop
.done:
    pop ebp
    pop edi
    pop esi
    pop edx
    ret

; ----------------------------------------------------------------------------
; cal_utc_to_local: convert UTC date/hour to local using signed hour offset
; Input:  EAX=year, EBX=month, ECX=day, DL=hour(0..23), ESI=tz_offset(-12..+14)
; Output: EAX=year, EBX=month, ECX=day, DL=local_hour(0..23)
; ----------------------------------------------------------------------------
cal_utc_to_local:
    push esi
    movzx edx, dl
    add edx, esi
    test edx, edx
    jge .chk_hi
    add edx, 24
    push edx
    mov edx, -1
    call cal_date_add_days
    pop edx
    jmp .done
.chk_hi:
    cmp edx, 24
    jl .done
    sub edx, 24
    push edx
    mov edx, 1
    call cal_date_add_days
    pop edx
.done:
    pop esi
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
