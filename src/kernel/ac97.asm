; ============================================================================
; HackOS 95 - Intel ICH6 / QEMU AC'97 Hardware Audio Driver (v0.13)
; ============================================================================
; Supports:
;   - IBM ThinkPad X41 Tablet: Intel ICH6 AC'97 (8086:266E)
;   - QEMU (-device AC97):     Intel ICH2 AC'97 (8086:2415)
;   - Generic Intel ICH/ICHx & PCI class 0x04 subclass 0x01 fallback
;
; DMA Memory Layout at AC97_DMA_BASE (0x01400000):
;   +0x0000 .. +0x00FF : 32-entry Buffer Descriptor List (BDL, 8 bytes/entry)
;   +0x1000 .. +0x40FFF: 32 x 8192-byte stereo 16-bit PCM DMA ring buffers
;                        (each buffer = 2048 stereo frames = 4096 int16 samples)
; ============================================================================

AC97_BDL_ENTRIES    equ 32
AC97_BUF_BYTES      equ 8192
AC97_BUF_SAMPLES    equ 4096              ; 16-bit samples (2048 L/R pairs)
AC97_BUF_FRAMES     equ 2048              ; stereo frames per DMA buffer
AC97_RING_BASE      equ (AC97_DMA_BASE + 0x1000)

; NAMBAR (Mixer) Register Offsets (16-bit I/O)
AC97_REG_RESET      equ 0x00
AC97_REG_MASTER_VOL equ 0x02
AC97_REG_AUX_VOL    equ 0x04              ; Headphone / Aux out (X41 speaker routing)
AC97_REG_MONO_VOL   equ 0x06
AC97_REG_PCM_VOL    equ 0x18
AC97_REG_EXT_ID     equ 0x28
AC97_REG_EXT_CTRL   equ 0x2A
AC97_REG_PCM_RATE   equ 0x2C

; NABMBAR (Bus Master) Register Offsets
AC97_PO_BDBAR       equ 0x10              ; 32-bit BDL physical address
AC97_PO_CIV         equ 0x14              ; 8-bit Current Index Value
AC97_PO_LVI         equ 0x15              ; 8-bit Last Valid Index
AC97_PO_SR          equ 0x16              ; 16-bit Status Register
AC97_PO_PICB        equ 0x18              ; 16-bit Position In Current Buffer
AC97_PO_CR          equ 0x1B              ; 8-bit Control Register (bit0=RUN, bit1=RST)
AC97_GLOB_CNT       equ 0x2C              ; 32-bit Global Control
AC97_GLOB_STA       equ 0x30              ; 32-bit Global Status (bit8=Primary Ready)

; ----------------------------------------------------------------------------
; ac97_init: probes PCI table, cold-resets codec, unmutes mixer, builds BDL
; ----------------------------------------------------------------------------
ac97_init:
    pushad
    mov byte [ac97_present], 0
    mov byte [ac97_playing], 0
    mov byte [ac97_ext_sink], 0
    mov byte [ac97_ext_in_cb], 0
    mov dword [ac97_ext_poll_fn], 0
    mov dword [ac97_ext_poll_ctx], 0
    mov byte [ac97_eof_queued], 0
    mov byte [ac97_sys_sound], 0
    mov byte [ac97_muted], 0
    mov byte [ac97_has_vra], 0
    mov dword [ac97_vol], 24            ; default 24/31 (~77%)
    mov dword [ac97_hw_rate], 48000
    mov dword [ac97_lvi], 0
    mov dword [ac97_last_vis_tick], 0
    mov word [ac97_vendor], 0
    mov word [ac97_device], 0
    mov dword [ac97_status_ptr], str_ac97_none

    ; Scan PCI table for Intel AC'97 controller or class 04:01
    mov esi, PCI_TABLE_ADDR
    mov ecx, [pci_count]
    xor edx, edx                        ; fallback candidate ptr
.scan:
    test ecx, ecx
    jz .scan_done
    mov ax, [esi + PE_VENDOR]
    mov bx, [esi + PE_DEVICE]
    cmp ax, 0x8086
    jne .chk_class
    cmp bx, 0x266E                      ; X41 Tablet ICH6
    je .found
    cmp bx, 0x2415                      ; QEMU ICH2
    je .found
    cmp bx, 0x2425
    je .found
    cmp bx, 0x2445
    je .found
    cmp bx, 0x2485
    je .found
    cmp bx, 0x24C5
    je .found
    cmp bx, 0x24D5
    je .found
    cmp bx, 0x25A6
    je .found
.chk_class:
    cmp byte [esi + PE_CLASS], 0x04
    jne .nx
    cmp byte [esi + PE_SUBCLASS], 0x01
    jne .nx
    test edx, edx
    jnz .nx
    mov edx, esi
.nx:
    add esi, PCI_ENTRY_SZ
    dec ecx
    jmp .scan

.scan_done:
    test edx, edx
    jz .done
    mov esi, edx

.found:
    mov ax, [esi + PE_VENDOR]
    mov [ac97_vendor], ax
    mov ax, [esi + PE_DEVICE]
    mov [ac97_device], ax

    mov bl, [esi + PE_BUS]
    mov bh, [esi + PE_SLOT]
    mov cl, [esi + PE_FUNC]
    call pci_enable_io_mem_bm

    ; Read BAR0 = NAMBAR (mixer I/O), BAR1 = NABMBAR (bus-master I/O)
    mov ch, 0x10
    call pci_read_dword
    and eax, 0x0000FFFC
    mov [ac97_nambar], ax

    mov ch, 0x14
    call pci_read_dword
    and eax, 0x0000FFFC
    mov [ac97_nabmbar], ax

    test ax, ax
    jz .done
    cmp word [ac97_nambar], 0
    je .done

    ; Cold reset primary codec via GLOB_CNT bit 1 (de-assert reset = 0x02)
    mov dx, [ac97_nabmbar]
    add dx, AC97_GLOB_CNT
    mov eax, 0x00000002
    out dx, eax

    ; Poll GLOB_STA bit 8 (Primary Codec Ready) with bounded timeout
    mov dx, [ac97_nabmbar]
    add dx, AC97_GLOB_STA
    mov ecx, 500000
.wait_rdy:
    in eax, dx
    test eax, 0x00000100
    jnz .codec_rdy
    dec ecx
    jnz .wait_rdy
    ; Even if timeout, continue once after short delay for quirky ICH6 hardware
.codec_rdy:
    ; Reset mixer registers
    mov dx, [ac97_nambar]
    add dx, AC97_REG_RESET
    xor ax, ax
    out dx, ax

    ; Unmute Master, Aux/Headphone, Mono, and PCM Out
    mov eax, [ac97_vol]
    call ac97_set_volume

    ; Probe Variable Rate Audio (EXT_ID bit 0)
    mov dx, [ac97_nambar]
    add dx, AC97_REG_EXT_ID
    in ax, dx
    test ax, 0x0001
    jz .no_vra
    mov byte [ac97_has_vra], 1
    mov dx, [ac97_nambar]
    add dx, AC97_REG_EXT_CTRL
    in ax, dx
    or ax, 0x0001
    out dx, ax
.no_vra:
    mov eax, 48000
    call ac97_set_rate

    ; Zero DMA arena (BDL + 32 x 8192 B = 266,240 bytes)
    mov edi, AC97_DMA_BASE
    xor eax, eax
    mov ecx, (0x1000 + AC97_BDL_ENTRIES * AC97_BUF_BYTES) / 4
    rep stosd

    ; Populate 32 BDL descriptors
    mov edi, AC97_DMA_BASE
    mov eax, AC97_RING_BASE
    mov ecx, AC97_BDL_ENTRIES
.bdl_fill:
    mov [edi + 0], eax                  ; buffer physical address
    mov word [edi + 4], AC97_BUF_SAMPLES ; 4096 x 16-bit samples = 8192 bytes
    mov word [edi + 6], 0               ; flags (no IOC/BUP)
    add eax, AC97_BUF_BYTES
    add edi, 8
    dec ecx
    jnz .bdl_fill

    ; Reset PCM Out DMA channel
    call ac97_reset_po

    mov byte [ac97_present], 1
    mov dword [ac97_status_ptr], str_ac97_ok

.done:
    popad
    ret

; Internal: reset PCM Out DMA and reload PO_BDBAR
ac97_reset_po:
    push eax
    push ecx
    push edx
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_CR
    xor al, al                          ; STOP
    out dx, al
    mov al, 0x02                        ; RR (Reset Registers)
    out dx, al
    mov ecx, 50000
.wrst:
    in al, dx
    test al, 0x02
    jz .wrst_ok
    dec ecx
    jnz .wrst
.wrst_ok:
    ; Clear sticky status bits (LVBCI | BCIS | FIFOE)
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_SR
    mov ax, 0x001C
    out dx, ax
    ; Program BDL base address
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_BDBAR
    mov eax, AC97_DMA_BASE
    out dx, eax
    pop edx
    pop ecx
    pop eax
    ret

; ----------------------------------------------------------------------------
; ac97_set_volume: EAX = 0..31 (0=quietest, 31=loudest)
; ----------------------------------------------------------------------------
ac97_set_volume:
    pushad
    cmp eax, 31
    jbe .v_ok
    mov eax, 31
.v_ok:
    mov [ac97_vol], eax
    cmp word [ac97_nambar], 0
    je .done

    ; Convert 0..31 -> AC'97 attenuation 31..0
    mov ebx, 31
    sub ebx, eax
    mov ah, bl
    mov al, bl                          ; AX = (atten << 8) | atten
    cmp byte [ac97_muted], 1
    jne .wr
    or ax, 0x8000                       ; bit 15 = MUTE
.wr:
    mov dx, [ac97_nambar]
    add dx, AC97_REG_MASTER_VOL
    out dx, ax
    mov dx, [ac97_nambar]
    add dx, AC97_REG_AUX_VOL            ; ThinkPad X41 speaker/headphone path
    out dx, ax
    mov dx, [ac97_nambar]
    add dx, AC97_REG_PCM_VOL
    out dx, ax
    ; Mono out (5-bit attenuation in low byte)
    and ax, 0x801F
    mov dx, [ac97_nambar]
    add dx, AC97_REG_MONO_VOL
    out dx, ax
.done:
    popad
    ret

; ac97_set_mute: AL = 0 (unmute) or 1 (mute)
ac97_set_mute:
    push eax
    and al, 1
    mov [ac97_muted], al
    mov eax, [ac97_vol]
    call ac97_set_volume
    pop eax
    ret

; ac97_set_rate: EAX = target Hz (e.g. 48000, 44100, 32000, 22050)
ac97_set_rate:
    pushad
    cmp byte [ac97_ext_sink], 1
    jne .hw_rate
    mov eax, [ac97_ext_rate]
    mov [ac97_hw_rate], eax
    popad
    ret
.hw_rate:
    cmp eax, 8000
    jae .r_hi
    mov eax, 48000
.r_hi:
    cmp eax, 48000
    jbe .r_go
    mov eax, 48000
.r_go:
    cmp byte [ac97_has_vra], 1
    jne .fixed48
    cmp word [ac97_nambar], 0
    je .fixed48
    mov dx, [ac97_nambar]
    add dx, AC97_REG_PCM_RATE
    out dx, ax
    in ax, dx
    movzx eax, ax
    cmp eax, 8000
    jae .store
.fixed48:
    mov eax, 48000
.store:
    mov [ac97_hw_rate], eax
    popad
    ret

; ac97_set_ext_sink: EAX = rate_hz (0=disable), EBX = poll_fn, ECX = ctx
ac97_set_ext_sink:
    pushad
    movzx edx, byte [ac97_playing]      ; save was_playing
    test eax, eax
    jz .disable

    ; Clamp rate_hz to 8000..48000 (default 44100)
    cmp eax, 8000
    jb .def_rate
    cmp eax, 48000
    jbe .rate_ok
.def_rate:
    mov eax, 44100
.rate_ok:
    ; Stop AC'97 hardware DMA if currently active & switching from HW
    cmp byte [ac97_present], 1
    jne .set_fields
    cmp byte [ac97_ext_sink], 0
    jne .set_fields
    push eax
    push edx
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_CR
    xor al, al
    out dx, al
    call ac97_reset_po
    pop edx
    pop eax
.set_fields:
    mov byte [ac97_ext_sink], 1
    mov [ac97_ext_rate], eax
    mov [ac97_hw_rate], eax
    mov [ac97_ext_poll_fn], ebx
    mov [ac97_ext_poll_ctx], ecx
    mov dword [ac97_status_ptr], str_ac97_bt
    call audio_update_resamp
    mov [ac97_playing], dl
    mov byte [gui_full_dirty], 1
    popad
    ret

.disable:
    mov byte [ac97_ext_sink], 0
    mov dword [ac97_ext_poll_fn], 0
    mov dword [ac97_ext_poll_ctx], 0
    mov dword [ac97_status_ptr], str_ac97_none
    cmp byte [ac97_present], 1
    jne .dis_rate
    mov dword [ac97_status_ptr], str_ac97_ok
.dis_rate:
    mov eax, [audio_src_rate]
    call ac97_set_rate
    call audio_update_resamp
    test dl, dl
    jz .dis_dirty
    call ac97_start_stream
.dis_dirty:
    mov byte [gui_full_dirty], 1
    popad
    ret

; ----------------------------------------------------------------------------
; ac97_start_stream: resets DMA, pre-fills 16 buffers (683 ms), starts playback
; ----------------------------------------------------------------------------
ac97_start_stream:
    pushad
    mov byte [ac97_eof_queued], 0
    cmp byte [ac97_ext_sink], 1
    jne .hw_start
    mov byte [ac97_playing], 1
    popad
    ret
.hw_start:
    cmp byte [ac97_present], 1
    jne .done

    call ac97_reset_po
    ; Zero ring so stale samples never leak
    mov edi, AC97_RING_BASE
    xor eax, eax
    mov ecx, (AC97_BDL_ENTRIES * AC97_BUF_BYTES) / 4
    rep stosd

    ; Pre-fill first 16 buffers (683 ms cushion at 48 kHz / 743 ms at 44.1 kHz)
    xor ebx, ebx
.pre:
    cmp ebx, 16
    jae .start_dma
    mov edi, ebx
    shl edi, 13                         ; * 8192
    add edi, AC97_RING_BASE
    mov ecx, AC97_BUF_FRAMES
    push ebx
    call media_fill_dma_buf             ; CF=1 if filled, CF=0 if EOF
    pop ebx
    jnc .pre_eof
    inc ebx
    jmp .pre

.pre_eof:
    test ebx, ebx
    jz .done
    mov byte [ac97_eof_queued], 1
.start_dma:
    dec ebx                             ; last valid index (0..15)
    mov [ac97_lvi], ebx
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_LVI
    mov al, bl
    out dx, al

    ; Start Bus Master DMA (RUN = 0x01)
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_CR
    mov al, 0x01
    out dx, al
    mov byte [ac97_playing], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; ac97_stop_stream: stops DMA cleanly and zeroes ring buffer
; ----------------------------------------------------------------------------
ac97_stop_stream:
    pushad
    mov byte [ac97_playing], 0
    mov byte [ac97_eof_queued], 0
    cmp byte [ac97_ext_sink], 1
    je .done
    cmp byte [ac97_present], 1
    jne .done
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_CR
    xor al, al
    out dx, al
    call ac97_reset_po
    mov edi, AC97_RING_BASE
    xor eax, eax
    mov ecx, (AC97_BDL_ENTRIES * AC97_BUF_BYTES) / 4
    rep stosd
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; ac97_poll: keeps 16 DMA buffers queued, recovers DCH underruns, drains EOF
; ----------------------------------------------------------------------------
ac97_poll:
    cmp byte [ac97_ext_sink], 1
    je .ext_mode
    cmp byte [ac97_present], 1
    je .chk_play
    ret
.ext_mode:
    pushad
    cmp byte [ac97_playing], 1
    jne .ext_cb
    mov eax, 131072
    mov edx, 2
    call audio_mp3_pump
.ext_cb:
    cmp byte [ac97_ext_in_cb], 0
    jne .ext_vis
    mov edi, [ac97_ext_poll_fn]
    test edi, edi
    jz .ext_vis
    mov byte [ac97_ext_in_cb], 1
    mov eax, [pit_ticks]
    imul eax, 10
    push eax
    push dword [ac97_ext_poll_ctx]
    call edi
    add esp, 8
    mov byte [ac97_ext_in_cb], 0
.ext_vis:
    cmp byte [ac97_playing], 1
    je .check_vis
    jmp .done
.chk_play:
    cmp byte [ac97_playing], 1
    je .run
    ret
.run:
    pushad
    ; Read Current Index Value (PO_CIV) and Status Register (PO_SR)
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_CIV
    in al, dx
    movzx ebx, al
    and ebx, 31

    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_SR
    in ax, dx

    ; If EOF was already queued, wait for final DMA buffers to drain cleanly
    cmp byte [ac97_eof_queued], 1
    jne .chk_underrun
    test ax, 0x0001                     ; DCH halted -> done!
    jnz .eof
    test ax, 0x0002                     ; CELV -> check PICB == 0
    jz .check_vis
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_PICB
    in ax, dx
    test ax, ax
    jz .eof
    jmp .check_vis

.chk_underrun:
    test ax, 0x0001                     ; DCH halted (DMA underrun)
    jnz .recover_halt
    ; queued = (lvi - civ) & 31
    mov eax, [ac97_lvi]
    sub eax, ebx
    and eax, 31
    cmp eax, 28                         ; wrapped past LVI just before PO_SR read
    jae .recover_halt
    cmp eax, 16
    jae .pump_bg
    mov ebp, 16
    sub ebp, eax
    mov byte [ac97_need_run], 0
    mov byte [ac97_filled_any], 0
    jmp .fill_loop

.recover_halt:
    ; Clear sticky PO_SR bits & resync LVI so (lvi + 1) & 31 == CIV
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_SR
    mov ax, 0x001C
    out dx, ax
    mov eax, ebx
    dec eax
    and eax, 31
    mov [ac97_lvi], eax
    mov ebp, 16
    mov byte [ac97_need_run], 1
    mov byte [ac97_filled_any], 0

.fill_loop:
    ; Fill next buffer: idx = (lvi + 1) & 31
    mov eax, [ac97_lvi]
    inc eax
    and eax, 31
    mov [ac97_tmp_idx], eax
    shl eax, 13                         ; * 8192
    lea edi, [AC97_RING_BASE + eax]
    mov ecx, AC97_BUF_FRAMES
    call media_fill_dma_buf
    jnc .fill_eof

    ; Advance LVI and commit to hardware
    mov eax, [ac97_tmp_idx]
    mov [ac97_lvi], eax
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_LVI
    out dx, al
    mov byte [ac97_filled_any], 1

    cmp byte [ac97_need_run], 1
    jne .fl_next
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_SR
    mov ax, 0x001C
    out dx, ax
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_CR
    mov al, 0x01
    out dx, al
    mov byte [ac97_need_run], 0
.fl_next:
    dec ebp
    jnz .fill_loop
    jmp .pump_bg

.fill_eof:
    mov byte [ac97_eof_queued], 1
    cmp byte [ac97_need_run], 1
    jne .check_vis
    cmp byte [ac97_filled_any], 0
    je .eof
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_SR
    mov ax, 0x001C
    out dx, ax
    mov dx, [ac97_nabmbar]
    add dx, AC97_PO_CR
    mov al, 0x01
    out dx, al
    mov byte [ac97_need_run], 0
    jmp .check_vis

.eof:
    call ac97_stop_stream
    cmp byte [ac97_sys_sound], 1
    jne .eof_media
    mov byte [ac97_sys_sound], 0
    mov dword [audio_total_frames], 0
    mov dword [audio_play_frame], 0
    popad
    ret
.eof_media:
    call media_on_eof
    popad
    ret

.pump_bg:
    ; Keep ~3 s decoded ahead in circular MP3 PCM ring (max 2 frames/poll)
    mov eax, 131072
    mov edx, 2
    call audio_mp3_pump

.check_vis:
    ; Repaint visualizer ~15 Hz (every 6 PIT ticks) while WIN_MEDIA is open
    cmp byte [win_table + WIN_MEDIA*WIN_STRUCT_SZ + WF_STATE], 1
    jne .done
    mov eax, [pit_ticks]
    mov ecx, eax
    sub ecx, [ac97_last_vis_tick]
    cmp ecx, 6
    jb .done
    mov [ac97_last_vis_tick], eax
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; AC'97 State & Strings
; ----------------------------------------------------------------------------
ac97_present:       db 0
ac97_playing:       db 0
ac97_eof_queued:    db 0
ac97_sys_sound:     db 0
ac97_ext_sink:      db 0
ac97_ext_in_cb:     db 0
ac97_need_run:      db 0
ac97_filled_any:    db 0
ac97_muted:         db 0
ac97_has_vra:       db 0
ac97_vendor:        dw 0
ac97_device:        dw 0
ac97_nambar:        dw 0
ac97_nabmbar:       dw 0
ac97_vol:           dd 24
ac97_hw_rate:       dd 48000
ac97_ext_rate:      dd 44100
ac97_ext_poll_fn:   dd 0
ac97_ext_poll_ctx:  dd 0
ac97_lvi:           dd 0
ac97_tmp_idx:       dd 0
ac97_last_vis_tick: dd 0
ac97_status_ptr:    dd str_ac97_none

str_ac97_ok:        db "AC'97 OK", 0
str_ac97_bt:        db "BT A2DP", 0
str_ac97_none:      db "NO AC97", 0
