; ============================================================================
; HackOS Kernel - Lightweight Preemptive Kernel Thread Scheduler (v0.20)
; ============================================================================
; - Up to 8 kernel threads (TCBs at SCHED_TCB_BASE = 0x00C51000)
; - Thread 0 = main kernel / GUI loop (uses KERNEL_STACK)
; - Worker threads get 16 KB dynamic stacks from vmm_kalloc
; - PIT IRQ0 preempts every 20 ms (2 ticks) ONLY when:
;     sched_enabled == 1, sched_lock_depth == 0, r3_in_user == 0
; ============================================================================

SCHED_MAX_THREADS   equ 8
SCHED_TCB_SZ        equ 64
SCHED_STACK_SZ      equ 16384           ; 16 KB per worker thread

TS_FREE             equ 0
TS_READY            equ 1
TS_RUNNING          equ 2
TS_SLEEPING         equ 3
TS_DEAD             equ 4

TCB_STATE           equ 0               ; db
TCB_ESP             equ 4               ; dd
TCB_STACK_BASE      equ 8               ; dd
TCB_WAKE_TICK       equ 12              ; dd
TCB_SWITCHES        equ 16              ; dd
TCB_NAME            equ 20              ; char[16]

sched_init:
    pushad
    mov edi, SCHED_TCB_BASE
    xor eax, eax
    mov ecx, (SCHED_MAX_THREADS * SCHED_TCB_SZ) / 4
    rep stosd

    ; Thread 0 = main kernel/GUI thread
    mov byte [SCHED_TCB_BASE + TCB_STATE], TS_RUNNING
    mov dword [SCHED_TCB_BASE + TCB_STACK_BASE], KERNEL_STACK - 0x40000
    mov esi, str_thr_main
    mov edi, SCHED_TCB_BASE + TCB_NAME
    mov ecx, 15
    call sys_copy_bounded

    mov dword [sched_cur_tid], 0
    mov dword [sched_slice], 2
    mov dword [sched_lock_depth], 0
    mov dword [sched_switches], 0
    mov byte [sched_enabled], 1
    popad
    ret

sched_lock:
    inc dword [sched_lock_depth]
    ret

sched_unlock:
    cmp dword [sched_lock_depth], 0
    je .ul_d
    dec dword [sched_lock_depth]
.ul_d:
    ret

; sched_spawn: EAX = entry_fn(EBX=arg), EBX = arg, ESI = name -> CF=1, EAX = tid
sched_spawn:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp
    call sched_lock

    mov ebp, eax                        ; entry_fn
    ; Find free TCB slot (1..7)
    mov ecx, 1
.find:
    cmp ecx, SCHED_MAX_THREADS
    jae .fail
    imul edi, ecx, SCHED_TCB_SZ
    add edi, SCHED_TCB_BASE
    cmp byte [edi + TCB_STATE], TS_FREE
    je .got
    inc ecx
    jmp .find

.got:
    push ecx
    push ebx
    push esi
    push edi
    mov eax, SCHED_STACK_SZ
    call vmm_kalloc
    pop edi
    pop esi
    pop ebx
    pop ecx
    jnc .fail

    ; Save stack base
    mov [edi + TCB_STACK_BASE], eax
    mov dword [edi + TCB_SWITCHES], 0
    mov dword [edi + TCB_WAKE_TICK], 0

    ; Copy name
    push edi
    push esi
    add edi, TCB_NAME
    mov ecx, 15
    test esi, esi
    jz .no_nm
    call sys_copy_bounded
    jmp .nm_ok
.no_nm:
    mov byte [edi], 0
.nm_ok:
    pop esi
    pop edi

    ; Build initial context frame at top of new 16 KB stack
    ; Matches sched_switch pop order: pop es, pop ds, popad, iretd
    mov edx, [edi + TCB_STACK_BASE]
    add edx, SCHED_STACK_SZ
    ; Trampoline return address -> sched_exit (if entry returns)
    sub edx, 4
    mov dword [edx], ebx                ; arg for entry(arg)
    sub edx, 4
    mov dword [edx], sched_exit         ; return address
    ; Fake iretd frame: EFLAGS, CS, EIP
    sub edx, 4
    mov dword [edx], 0x00000202         ; EFLAGS (IF=1)
    sub edx, 4
    mov dword [edx], 0x08               ; CS
    sub edx, 4
    mov dword [edx], ebp                ; EIP = entry_fn
    ; Fake pushad (8 dwords)
    sub edx, 32
    ; Fake push ds, push es
    sub edx, 4
    mov dword [edx], 0x10               ; DS
    sub edx, 4
    mov dword [edx], 0x10               ; ES

    mov [edi + TCB_ESP], edx
    mov byte [edi + TCB_STATE], TS_READY

    ; Return TID
    mov eax, edi
    sub eax, SCHED_TCB_BASE
    xor edx, edx
    mov ecx, SCHED_TCB_SZ
    div ecx
    call sched_unlock
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret

.fail:
    call sched_unlock
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    xor eax, eax
    clc
    ret

; sched_exit: marks current worker thread DEAD and yields forever
sched_exit:
    cli
    mov eax, [sched_cur_tid]
    test eax, eax
    jz .main_halt
    imul edi, eax, SCHED_TCB_SZ
    add edi, SCHED_TCB_BASE
    mov byte [edi + TCB_STATE], TS_DEAD
    sti
.dead_l:
    call sched_yield
    hlt
    jmp .dead_l
.main_halt:
    sti
    hlt
    jmp .main_halt

; sched_reap: frees stacks of DEAD worker threads (safe from thread 0)
sched_reap:
    pushad
    mov ecx, 1
.rp_l:
    cmp ecx, SCHED_MAX_THREADS
    jae .rp_d
    imul edi, ecx, SCHED_TCB_SZ
    add edi, SCHED_TCB_BASE
    cmp byte [edi + TCB_STATE], TS_DEAD
    jne .rp_nx
    push edi
    mov eax, [edi + TCB_STACK_BASE]
    push ecx
    mov ecx, SCHED_STACK_SZ
    call vmm_kfree
    pop ecx
    pop edi
    mov dword [edi + TCB_STACK_BASE], 0
    mov dword [edi + TCB_ESP], 0
    mov byte [edi + TCB_STATE], TS_FREE
.rp_nx:
    inc ecx
    jmp .rp_l
.rp_d:
    popad
    ret

; sched_sleep_ms: EAX = milliseconds
sched_sleep_ms:
    pushad
    cmp dword [sched_cur_tid], 0
    je .main_slp
    xor edx, edx
    mov ecx, 10
    div ecx
    test eax, eax
    jnz .s_ok
    inc eax
.s_ok:
    add eax, [pit_ticks]
    mov ebx, [sched_cur_tid]
    imul edi, ebx, SCHED_TCB_SZ
    add edi, SCHED_TCB_BASE
    mov [edi + TCB_WAKE_TICK], eax
    mov byte [edi + TCB_STATE], TS_SLEEPING
    call sched_yield
    popad
    ret
.main_slp:
    xor edx, edx
    mov ecx, 10
    div ecx
    add eax, [pit_ticks]
.ms_w:
    cmp [pit_ticks], eax
    jae .ms_d
    call sched_yield
    hlt
    jmp .ms_w
.ms_d:
    popad
    ret

; sched_yield: cooperative switch (builds iretd-compatible frame)
sched_yield:
    pushfd
    cli
    cmp byte [sched_enabled], 1
    jne .y_ret
    cmp dword [sched_lock_depth], 0
    jne .y_ret
    cmp byte [r3_in_user], 0
    jne .y_ret

    ; Build exact same frame as irq0_pit: EFLAGS, CS, EIP, pushad, push ds, push es
    ; Note: pushfd already pushed original EFLAGS on the stack above.
    push dword 0x08                     ; CS
    push dword .y_resume                ; EIP
    pushad
    push ds
    push es
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    call sched_pick_next                ; EAX = next_tid (or cur)
    cmp eax, [sched_cur_tid]
    je .y_no_sw
    mov ebx, [sched_cur_tid]
    imul esi, ebx, SCHED_TCB_SZ
    add esi, SCHED_TCB_BASE
    mov [esi + TCB_ESP], esp
    cmp byte [esi + TCB_STATE], TS_RUNNING
    jne .y_ld
    mov byte [esi + TCB_STATE], TS_READY
.y_ld:
    imul edi, eax, SCHED_TCB_SZ
    add edi, SCHED_TCB_BASE
    mov byte [edi + TCB_STATE], TS_RUNNING
    inc dword [edi + TCB_SWITCHES]
    inc dword [sched_switches]
    mov [sched_cur_tid], eax
    mov dword [sched_slice], 2
    mov esp, [edi + TCB_ESP]
.y_no_sw:
    pop es
    pop ds
    popad
    iretd
.y_resume:
    ret
.y_ret:
    popfd
    ret

; sched_pick_next: wakes sleepers & returns next READY tid (or cur) in EAX
sched_pick_next:
    push ebx
    push ecx
    push edx
    push esi
    mov edx, [pit_ticks]
    ; Wake any sleeping threads whose deadline arrived
    xor ecx, ecx
.wk_l:
    cmp ecx, SCHED_MAX_THREADS
    jae .wk_d
    imul esi, ecx, SCHED_TCB_SZ
    add esi, SCHED_TCB_BASE
    cmp byte [esi + TCB_STATE], TS_SLEEPING
    jne .wk_nx
    cmp edx, [esi + TCB_WAKE_TICK]
    jb .wk_nx
    mov byte [esi + TCB_STATE], TS_READY
.wk_nx:
    inc ecx
    jmp .wk_l
.wk_d:
    ; Round-robin scan from (cur + 1)
    mov ebx, [sched_cur_tid]
    mov ecx, 1
.rr_l:
    cmp ecx, SCHED_MAX_THREADS
    jae .stay
    mov eax, ebx
    add eax, ecx
    xor edx, edx
    push ebx
    mov ebx, SCHED_MAX_THREADS
    div ebx
    pop ebx
    mov eax, edx
    imul esi, eax, SCHED_TCB_SZ
    add esi, SCHED_TCB_BASE
    cmp byte [esi + TCB_STATE], TS_READY
    je .found
    inc ecx
    jmp .rr_l
.stay:
    mov eax, [sched_cur_tid]
.found:
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; sched_selftest: spawns 2 counter threads, waits briefly, verifies both ran
sched_selftest:
    pushad
    mov byte [sched_st_ok], 0
    mov dword [sched_st_a], 0
    mov dword [sched_st_b], 0
    mov ebx, [pmm_free_pages]

    mov eax, sched_st_worker
    mov ebx, sched_st_a
    mov esi, str_thr_ta
    call sched_spawn
    jnc .st_fail
    mov eax, sched_st_worker
    mov ebx, sched_st_b
    mov esi, str_thr_tb
    call sched_spawn
    jnc .st_fail

    ; Give PIT preemption / cooperative yield up to 40 iterations
    mov ecx, 40
.st_w:
    cmp dword [sched_st_a], 3
    jb .st_y
    cmp dword [sched_st_b], 3
    jae .st_done_w
.st_y:
    call sched_yield
    dec ecx
    jnz .st_w
.st_done_w:
    ; Let workers finish and reap them
    mov ecx, 20
.st_rw:
    call sched_yield
    call sched_reap
    dec ecx
    jnz .st_rw

    cmp dword [sched_st_a], 3
    jb .st_fail
    cmp dword [sched_st_b], 3
    jb .st_fail
    mov byte [sched_st_ok], 1
.st_fail:
    popad
    ret

sched_st_worker:
    mov esi, [esp + 4]
    mov ecx, 5
.wl:
    inc dword [esi]
    push ecx
    push esi
    call sched_yield
    pop esi
    pop ecx
    dec ecx
    jnz .wl
    ret

; Scheduler globals
sched_enabled:    db 0
sched_st_ok:      db 0
sched_cur_tid:    dd 0
sched_slice:      dd 2
sched_lock_depth: dd 0
sched_switches:   dd 0
sched_st_a:       dd 0
sched_st_b:       dd 0
str_thr_main:     db "kernel_gui", 0
str_thr_ta:       db "st_worker_a", 0
str_thr_tb:       db "st_worker_b", 0
