; ============================================================================
; HackOS Kernel - Ring 3 (CPL=3), 32-bit TSS, int 0x80 Syscalls & Fault Guard
; ============================================================================

SEL_KCODE       equ 0x08
SEL_KDATA       equ 0x10
SEL_UCODE       equ 0x1B                ; GDT entry 3 (0x18) | RPL 3
SEL_UDATA       equ 0x23                ; GDT entry 4 (0x20) | RPL 3
SEL_TSS         equ 0x28                ; GDT entry 5 (0x28)

GDT_REL_ADDR    equ (KERNEL_TSS_ADDR + 0x200)
GDT_DESC_ADDR   equ (KERNEL_TSS_ADDR + 0x240)

; Per-process ProcCtx table (9 slots: 0..7 GUI, 8 CLI)
PROC_MAX        equ 9
PROC_SZ         equ 64
PC_ACTIVE       equ 0                   ; db
PC_IS_RING3     equ 1                   ; db
PC_FAULTED      equ 2                   ; db
PC_CLOSE_PEND   equ 3                   ; db
PC_PD_PHYS      equ 4                   ; dd
PC_HEAP_BASE    equ 8                   ; dd
PC_HEAP_BRK     equ 12                  ; dd
PC_HEAP_HEAD    equ 16                  ; dd
PC_STACK_LOW    equ 20                  ; dd
PC_FAULT_VEC    equ 24                  ; dd
PC_FAULT_ERR    equ 28                  ; dd
PC_FAULT_EIP    equ 32                  ; dd
PC_FAULT_CR2    equ 36                  ; dd
PC_USER_ESP     equ 40                  ; dd (saved per-call user ESP for nested safety)

; ----------------------------------------------------------------------------
; gdt_tss_init: installs 6-entry GDT (Ring 0 + Ring 3 + TSS) & loads TR
; ----------------------------------------------------------------------------
gdt_tss_init:
    pushad

    ; Zero 4 KB page holding TSS + GDT
    mov edi, KERNEL_TSS_ADDR
    xor eax, eax
    mov ecx, 1024
    rep stosd

    ; Populate 104-byte 32-bit TSS
    mov dword [KERNEL_TSS_ADDR + 4], KERNEL_STACK   ; ESP0
    mov dword [KERNEL_TSS_ADDR + 8], SEL_KDATA      ; SS0
    mov word  [KERNEL_TSS_ADDR + 102], 104          ; IOPB offset >= limit (blocks all Ring-3 I/O!)

    ; Populate 6-entry GDT at GDT_REL_ADDR
    mov edi, GDT_REL_ADDR
    ; 0x00: Null
    mov dword [edi + 0], 0
    mov dword [edi + 4], 0
    ; 0x08: Ring-0 Code (base 0, limit 4 GB, DPL=0)
    mov dword [edi + 8],  0x0000FFFF
    mov dword [edi + 12], 0x00CF9A00
    ; 0x10: Ring-0 Data (base 0, limit 4 GB, DPL=0)
    mov dword [edi + 16], 0x0000FFFF
    mov dword [edi + 20], 0x00CF9200
    ; 0x18: Ring-3 Code (base 0, limit 4 GB, DPL=3)
    mov dword [edi + 24], 0x0000FFFF
    mov dword [edi + 28], 0x00CFFA00
    ; 0x20: Ring-3 Data (base 0, limit 4 GB, DPL=3)
    mov dword [edi + 32], 0x0000FFFF
    mov dword [edi + 36], 0x00CFF200
    ; 0x28: 32-bit Available TSS (base=KERNEL_TSS_ADDR, limit=103, type=0x89)
    mov eax, KERNEL_TSS_ADDR
    mov word [edi + 40], 103            ; limit[15:0]
    mov [edi + 42], ax                  ; base[15:0]
    shr eax, 16
    mov [edi + 44], al                  ; base[23:16]
    mov byte [edi + 45], 0x89           ; P=1, DPL=0, S=0, type=9 (32-bit TSS avail)
    mov byte [edi + 46], 0x00           ; G=0, limit[19:16]=0
    mov [edi + 47], ah                  ; base[31:24]

    ; GDTR
    mov word  [GDT_DESC_ADDR + 0], (6 * 8) - 1
    mov dword [GDT_DESC_ADDR + 2], GDT_REL_ADDR
    lgdt [GDT_DESC_ADDR]

    ; Reload CS=0x08 and data segments=0x10
    jmp SEL_KCODE:.reload_cs
.reload_cs:
    mov ax, SEL_KDATA
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax

    ; Load Task Register
    mov ax, SEL_TSS
    ltr ax

    popad
    ret

; ----------------------------------------------------------------------------
; ring3_init: builds read-only user HackABI + int 0x80 stub + int 0x81 page
; ----------------------------------------------------------------------------
ring3_init:
    pushad

    ; Zero ProcCtx table
    mov edi, PROC_TABLE_BASE
    xor eax, eax
    mov ecx, (PROC_MAX * PROC_SZ) / 4
    rep stosd

    ; Zero 4 KB trampoline page
    mov edi, RING3_TRAMP_PHYS
    xor eax, eax
    mov ecx, 1024
    rep stosd

    ; Header: "HABI", version=3, count=64
    mov dword [RING3_TRAMP_PHYS + 0], "HABI"
    mov word  [RING3_TRAMP_PHYS + 4], 3
    mov word  [RING3_TRAMP_PHYS + 6], 64

    ; Populate 64 function pointers & 16-byte syscall stubs at +0x200
    xor ecx, ecx
.st_l:
    cmp ecx, 64
    jae .st_d
    ; Table pointer = USER_ABI_ADDR + 0x200 + ecx * 16
    mov eax, ecx
    shl eax, 4
    add eax, USER_ABI_ADDR + 0x200
    mov [RING3_TRAMP_PHYS + 8 + ecx*4], eax

    ; Stub bytes at RING3_TRAMP_PHYS + 0x200 + ecx * 16
    mov edi, ecx
    shl edi, 4
    add edi, RING3_TRAMP_PHYS + 0x200
    mov byte  [edi + 0], 0xB8           ; mov eax, imm32
    mov dword [edi + 1], ecx
    mov dword [edi + 5], 0x0424548D     ; lea edx, [esp + 4]
    mov word  [edi + 9], 0x80CD         ; int 0x80
    mov byte  [edi + 11], 0xC3          ; ret
    mov dword [edi + 12], 0x90909090    ; nop padding
    inc ecx
    jmp .st_l
.st_d:

    ; Return pad at +0xF00 (USER_RET_TRAMP = 0x7FFFFF00): int 0x81; jmp $
    mov word [RING3_TRAMP_PHYS + 0xF00], 0x81CD
    mov word [RING3_TRAMP_PHYS + 0xF02], 0xFEEB

    mov byte [r3_in_user], 0
    mov dword [r3_active_proc], 0
    mov byte [r3_ready], 1
    popad
    ret

; ============================================================================
; Per-Process Demand-Paged User Heap (active Ring-3 CR3 must be loaded!)
; ============================================================================
; uheap_grow_clean: EBX = proc ptr, EDI = target_brk -> CF=1 ok
uheap_grow_clean:
    pushad
    and edi, 0xFFFFF000
    cmp edi, USER_HEAP_MAX
    ja .fail
.l:
    mov edx, [ebx + PC_HEAP_BRK]
    cmp edx, edi
    jae .ok
    call pmm_alloc_page
    jnc .fail
    mov esi, eax                        ; phys page
    mov eax, [ebx + PC_PD_PHYS]
    mov ecx, (PTE_P | PTE_RW | PTE_US)
    call vmm_map_user_page
    jnc .fail_free
    add dword [ebx + PC_HEAP_BRK], 4096
    jmp .l
.ok:
    popad
    stc
    ret
.fail_free:
    mov eax, esi
    call pmm_free_page
.fail:
    popad
    clc
    ret

; uheap_alloc(u32 size) -> void* (user VA)
uheap_alloc:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    mov ebx, [r3_active_proc]
    test ebx, ebx
    jz .fail
    mov eax, [ebp + 8]
    test eax, eax
    jnz .nz
    mov eax, 16
.nz:
    add eax, 15
    and eax, ~15
    mov [uh_req], eax

    ; Initialize heap with first 64 KB if empty
    cmp dword [ebx + PC_HEAP_HEAD], 0
    jne .scan_start
    mov dword [ebx + PC_HEAP_BASE], USER_HEAP_BASE
    mov dword [ebx + PC_HEAP_BRK], USER_HEAP_BASE
    mov eax, [uh_req]
    add eax, HEAP_HDR_SZ + 0x10000
    and eax, 0xFFFFF000
    lea edi, [USER_HEAP_BASE + eax]
    call uheap_grow_clean
    jnc .fail
    mov edi, USER_HEAP_BASE
    mov [ebx + PC_HEAP_HEAD], edi
    mov eax, [ebx + PC_HEAP_BRK]
    sub eax, USER_HEAP_BASE + HEAP_HDR_SZ
    mov dword [edi + 0], HEAP_MAGIC_FREE
    mov [edi + 4], eax
    mov dword [edi + 8], 0
    mov dword [edi + 12], 0

.scan_start:
    mov esi, [ebx + PC_HEAP_HEAD]
    mov ecx, [uh_req]
    xor edi, edi                        ; last block seen
.scan:
    test esi, esi
    jz .extend
    mov edi, esi
    cmp dword [esi + 0], HEAP_MAGIC_FREE
    jne .nx
    mov edx, [esi + 4]
    cmp edx, ecx
    jb .nx
    ; Split if remainder >= 32
    sub edx, ecx
    cmp edx, HEAP_HDR_SZ + 16
    jb .no_split
    lea eax, [esi + HEAP_HDR_SZ]
    add eax, ecx
    sub edx, HEAP_HDR_SZ
    mov dword [eax + 0], HEAP_MAGIC_FREE
    mov [eax + 4], edx
    mov edx, [esi + 8]
    mov [eax + 8], edx
    mov [eax + 12], esi
    test edx, edx
    jz .no_fix
    mov [edx + 12], eax
.no_fix:
    mov [esi + 8], eax
    mov [esi + 4], ecx
.no_split:
    mov dword [esi + 0], HEAP_MAGIC_USED
    lea eax, [esi + HEAP_HDR_SZ]
    jmp .done
.nx:
    mov esi, [esi + 8]
    jmp .scan

.extend:
    ; Map enough new pages at PC_HEAP_BRK for header + req (+64 KB cushion)
    mov eax, [ebx + PC_HEAP_BRK]
    mov esi, eax                        ; new block header
    add eax, [uh_req]
    add eax, HEAP_HDR_SZ + 0x10000
    and eax, 0xFFFFF000
    push edi
    mov edi, eax
    call uheap_grow_clean
    pop edi
    jnc .fail
    mov eax, [ebx + PC_HEAP_BRK]
    sub eax, esi
    sub eax, HEAP_HDR_SZ
    mov dword [esi + 0], HEAP_MAGIC_FREE
    mov [esi + 4], eax
    mov dword [esi + 8], 0
    mov [esi + 12], edi
    test edi, edi
    jz .scan_start
    mov [edi + 8], esi
    jmp .scan_start

.fail:
    xor eax, eax
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

uheap_free:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    mov ebx, [r3_active_proc]
    test ebx, ebx
    jz .done
    mov eax, [ebp + 8]
    cmp eax, USER_HEAP_BASE + HEAP_HDR_SZ
    jb .done
    cmp eax, [ebx + PC_HEAP_BRK]
    jae .done
    lea esi, [eax - HEAP_HDR_SZ]
    cmp dword [esi + 0], HEAP_MAGIC_USED
    jne .done
    mov dword [esi + 0], HEAP_MAGIC_FREE
    ; Coalesce next
    mov edi, [esi + 8]
    test edi, edi
    jz .chk_prev
    cmp dword [edi + 0], HEAP_MAGIC_FREE
    jne .chk_prev
    mov eax, [edi + 4]
    add eax, HEAP_HDR_SZ
    add [esi + 4], eax
    mov eax, [edi + 8]
    mov [esi + 8], eax
    test eax, eax
    jz .chk_prev
    mov [eax + 12], esi
.chk_prev:
    mov edi, [esi + 12]
    test edi, edi
    jz .done
    cmp dword [edi + 0], HEAP_MAGIC_FREE
    jne .done
    mov eax, [esi + 4]
    add eax, HEAP_HDR_SZ
    add [edi + 4], eax
    mov eax, [esi + 8]
    mov [edi + 8], eax
    test eax, eax
    jz .done
    mov [eax + 12], edi
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

uheap_realloc:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    mov ebx, [r3_active_proc]
    mov eax, [ebp + 8]
    mov ecx, [ebp + 12]
    test eax, eax
    jnz .chk_z
    push ecx
    call uheap_alloc
    add esp, 4
    jmp .done
.chk_z:
    test ecx, ecx
    jnz .do_re
    push eax
    call uheap_free
    add esp, 4
    xor eax, eax
    jmp .done
.do_re:
    test ebx, ebx
    jz .fail
    cmp eax, USER_HEAP_BASE + HEAP_HDR_SZ
    jb .fail
    cmp eax, [ebx + PC_HEAP_BRK]
    jae .fail
    lea esi, [eax - HEAP_HDR_SZ]
    cmp dword [esi + 0], HEAP_MAGIC_USED
    jne .fail
    mov edx, [esi + 4]
    cmp edx, ecx
    jae .done
    push edx
    push ecx
    call uheap_alloc
    add esp, 4
    pop ecx
    test eax, eax
    jz .done
    push eax
    mov edi, eax
    mov esi, [ebp + 8]
    rep movsb
    push dword [ebp + 8]
    call uheap_free
    add esp, 4
    pop eax
    jmp .done
.fail:
    xor eax, eax
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

uheap_stats:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    xor eax, eax
    xor ecx, ecx
    mov ebx, [r3_active_proc]
    test ebx, ebx
    jz .st
    mov esi, [ebx + PC_HEAP_HEAD]
.l:
    test esi, esi
    jz .st
    cmp dword [esi + 0], HEAP_MAGIC_USED
    jne .cf
    add eax, [esi + 4]
    jmp .nx
.cf:
    cmp dword [esi + 0], HEAP_MAGIC_FREE
    jne .st
    add ecx, [esi + 4]
.nx:
    mov esi, [esi + 8]
    jmp .l
.st:
    mov edi, [ebp + 8]
    test edi, edi
    jz .nf
    cmp edi, USER_VIRT_BASE
    jb .nf
    cmp edi, USER_ABI_ADDR
    jae .nf
    mov [edi], eax
.nf:
    mov edi, [ebp + 12]
    test edi, edi
    jz .done
    cmp edi, USER_VIRT_BASE
    jb .done
    cmp edi, USER_ABI_ADDR
    jae .done
    mov [edi], ecx
.done:
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; ============================================================================
; int 0x80 Syscall Dispatcher (DPL=3)
;   EAX = syscall index (0..42), EDX = user args pointer (&arg0)
; ============================================================================
isr_syscall_80:
    pushad
    push ds
    push es
    cld

    mov bx, SEL_KDATA
    mov ds, bx
    mov es, bx
    mov fs, bx
    mov gs, bx
    sti

    ; Stack after pushad + push ds + push es:
    ;   [esp+0]=es, [esp+4]=ds, [esp+8]=edi, [esp+12]=esi, [esp+16]=ebp,
    ;   [esp+20]=orig_esp, [esp+24]=ebx, [esp+28]=edx, [esp+32]=ecx, [esp+36]=eax
    cmp eax, 64
    jae .ret_err

    ; Validate EDX user args pointer is inside user VA window
    cmp edx, USER_VIRT_BASE
    jb .ret_err
    cmp edx, USER_ABI_ADDR - 28
    jae .ret_err

    ; Special: abi_win_close (26) defers teardown until after ring3_call returns
    cmp eax, 26
    jne .chk_sink
    mov ebx, [r3_active_proc]
    test ebx, ebx
    jz .ret_zero
    mov byte [ebx + PC_CLOSE_PEND], 1
    jmp .ret_zero

.chk_sink:
    ; Special: audio_set_sink (40) requires Ring-0 KMOD callback
    cmp eax, 40
    je .ret_err

    ; Route heap syscalls (8..11) to per-process uheap_*
    cmp eax, 8
    jb .dispatch
    cmp eax, 11
    ja .dispatch
    sub eax, 8
    mov ebx, [r3_r3_heap_tbl + eax*4]
    jmp .invoke

.dispatch:
    ; Validate every pointer arg flagged in r3_ptr_mask_tbl[eax] (0..42)
    movzx esi, byte [r3_ptr_mask_tbl + eax]
    test esi, esi
    jz .d_ok
    xor ecx, ecx
.pv_l:
    cmp ecx, 7
    jae .d_ok
    bt esi, ecx
    jnc .pv_nx
    mov edi, [edx + ecx*4]
    test edi, edi
    jz .pv_nx
    cmp edi, USER_VIRT_BASE
    jb .ret_err
    cmp edi, USER_ABI_ADDR
    jae .ret_err
.pv_nx:
    inc ecx
    jmp .pv_l
.d_ok:
    mov ebx, [hack_abi_table + 8 + eax*4]

.invoke:
    ; Copy 7 cdecl arguments from user stack & call handler
    push dword [edx + 24]
    push dword [edx + 20]
    push dword [edx + 16]
    push dword [edx + 12]
    push dword [edx + 8]
    push dword [edx + 4]
    push dword [edx + 0]
    call ebx
    add esp, 28
    mov [esp + 36], eax                 ; write return EAX into saved frame
    jmp .out

.ret_zero:
    mov dword [esp + 36], 0
    jmp .out
.ret_err:
    mov dword [esp + 36], -1
.out:
    pop es
    pop ds
    mov ax, ds
    mov fs, ax
    mov gs, ax
    popad
    iretd

; Per-syscall arg pointer validation bitmask (syscalls 0..59, bits 0..6)
r3_ptr_mask_tbl:
    db 0, 0, (1<<0), 0, 0, 0x07, 0, 0              ;  0..7
    db 0, 0, 0, 0, 0, 0, 0, 0                      ;  8..15
    db 0, (1<<2), (1<<2), (1<<4), (1<<0), (1<<4), 0, 0x03 ; 16..23
    db 0x1E, (1<<1), 0, (1<<0), 0, (1<<0), (1<<0), 0x03   ; 24..31
    db 0x03, (1<<0), 0x03, (1<<1), 0x0B, 0x05, 0, (1<<0)  ; 32..39
    db 0, (1<<0), (1<<2)                           ; 40..42
    ; HackABI v2 (43..59)
    db (1<<0), (1<<0), (1<<0), (1<<0)              ; 43..46 fs_chdir/mkdir/getcwd/rmdir
    db 0x03, 0, (1<<1), (1<<1), 0                  ; 47..51 net_resolve, sock_*
    db 0x03                                        ; 52     http_request(req, resp)
    db 0x03, (1<<2), 0, (1<<6)                     ; 53..56 progress_*, ui_draw_progress
    db 0, 0, 0                                     ; 57..59 sched_yield, cursor, key_is_down
    ; HackABI v3 (60..63)
    db (1<<0), (1<<1), 0, (1<<1)                   ; 60..63 http_async_start/poll/cancel, usb_ctl

r3_r3_heap_tbl:
    dd uheap_alloc
    dd uheap_free
    dd uheap_realloc
    dd uheap_stats

; ============================================================================
; int 0x81 Ring-3 Return Gate (invoked by USER_RET_TRAMP = 0x7FFFF400)
; ============================================================================
isr_ring3_ret_81:
    cli
    mov bx, SEL_KDATA
    mov ds, bx
    mov es, bx
    mov fs, bx
    mov gs, bx
    mov ss, bx

    mov [r3_last_ret], eax
    mov eax, VMM_KPD_ADDR
    mov cr3, eax
    mov byte [r3_in_user], 0

    mov esp, [r3_ret_esp]
    mov eax, [r3_last_ret]
    popad
    mov eax, [r3_last_ret]
    sti
    stc
    ret

; ============================================================================
; ring3_call: transitions CPU from Ring 0 -> Ring 3 and waits for return/fault
;   Input:  EAX = ProcCtx*, EBX = entry_va, ECX = argc (0..5), ESI = &args[0]
;   Output: CF=1, EAX = Ring-3 return value; CF=0 on CPU fault (r3_fault_*)
; ============================================================================
ring3_call:
    pushad
    mov [r3_ret_esp], esp
    mov [KERNEL_TSS_ADDR + 4], esp      ; TSS.ESP0 = safe kernel stack right here!
    mov [r3_active_proc], eax
    mov byte [r3_in_user], 1
    mov byte [eax + PC_FAULTED], 0
    mov byte [eax + PC_CLOSE_PEND], 0

    ; Save args locally before switching CR3
    mov [r3_c_entry], ebx
    mov [r3_c_argc], ecx
    test ecx, ecx
    jz .no_args
    mov edi, r3_c_args
    rep movsd
.no_args:

    ; Switch CR3 to process Page Directory
    mov eax, [eax + PC_PD_PHYS]
    mov cr3, eax

    ; Build cdecl stack frame at USER_STACK_TOP - 1024
    ; (keeps top 1 KB above ESP safe for HackAppVTable / argv[])
    mov edi, USER_STACK_TOP - 1024
    mov dword [edi + 0], USER_RET_TRAMP ; return address -> int 0x81
    mov ecx, [r3_c_argc]
    xor edx, edx
.pa_l:
    cmp edx, ecx
    jae .pa_d
    mov eax, [r3_c_args + edx*4]
    mov [edi + 4 + edx*4], eax
    inc edx
    jmp .pa_l
.pa_d:

    ; Switch data segments to Ring 3 and iretd!
    push dword SEL_UDATA                ; SS
    push edi                            ; ESP
    push dword 0x00000202               ; EFLAGS (IF=1)
    push dword SEL_UCODE                ; CS
    push dword [r3_c_entry]             ; EIP
    mov ax, SEL_UDATA
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    iretd

; Called from isr_exception_common when (CS & 3) == 3 and unrecoverable fault
ring3_handle_fault:
    ; [ebp+32]=VEC, [ebp+36]=ERR, [ebp+40]=EIP, [r3_tmp_cr2]=CR2
    mov eax, [ebp + 32]
    mov [r3_fault_vec], eax
    mov eax, [ebp + 36]
    mov [r3_fault_err], eax
    mov eax, [ebp + 40]
    mov [r3_fault_eip], eax
    mov eax, cr2
    mov [r3_fault_cr2], eax

    mov ebx, [r3_active_proc]
    test ebx, ebx
    jz .sw
    mov byte [ebx + PC_FAULTED], 1
    mov eax, [r3_fault_vec]
    mov [ebx + PC_FAULT_VEC], eax
    mov eax, [r3_fault_err]
    mov [ebx + PC_FAULT_ERR], eax
    mov eax, [r3_fault_eip]
    mov [ebx + PC_FAULT_EIP], eax
    mov eax, [r3_fault_cr2]
    mov [ebx + PC_FAULT_CR2], eax

.sw:
    mov eax, VMM_KPD_ADDR
    mov cr3, eax
    mov byte [r3_in_user], 0
    mov esp, [r3_ret_esp]
    popad
    xor eax, eax
    sti
    clc
    ret

; ============================================================================
; ring3_run_selftest: 3 bare-metal CPL=3 verification tests (called by r3test)
;   Prints results to Terminal and returns CF=1 if 3/3 passed.
; ============================================================================
ring3_run_selftest:
    pushad
    mov eax, [pmm_free_pages]
    mov [r3_st_base_free], eax
    xor edi, edi                        ; pass count

    ; Allocate temporary ProcCtx slot APP_SLOT_CNT (8)
    mov ebp, PROC_TABLE_BASE + (APP_SLOT_CNT * PROC_SZ)
    call vmm_create_user_pd
    jnc .e_pd
    mov [ebp + PC_PD_PHYS], eax
    mov byte [ebp + PC_ACTIVE], 1
    mov byte [ebp + PC_IS_RING3], 1
    mov dword [ebp + PC_HEAP_HEAD], 0
    mov dword [ebp + PC_HEAP_BASE], USER_HEAP_BASE
    mov dword [ebp + PC_HEAP_BRK], USER_HEAP_BASE
    mov dword [ebp + PC_STACK_LOW], USER_STACK_INIT

    ; Map 1 code page at USER_VIRT_BASE (P|RW|US while copying, then copy stubs)
    call pmm_alloc_page
    jnc .cleanup_fail
    mov esi, eax                        ; code_phys
    push esi
    mov edi, esi
    mov esi, r3_test_code
    mov ecx, r3_test_code_end - r3_test_code
    rep movsb
    pop esi
    mov eax, [ebp + PC_PD_PHYS]
    mov edx, USER_VIRT_BASE
    mov ecx, (PTE_P | PTE_RW | PTE_US)
    call vmm_map_user_page
    jnc .cleanup_fail

    ; Map 1 stack page at USER_STACK_TOP & ~0xFFF
    call pmm_alloc_page
    jnc .cleanup_fail
    mov esi, eax
    mov eax, [ebp + PC_PD_PHYS]
    mov edx, USER_STACK_TOP & 0xFFFFF000
    mov ecx, (PTE_P | PTE_RW | PTE_US)
    call vmm_map_user_page
    jnc .cleanup_fail
    xor edi, edi                        ; reset pass count

    ; Test 1: valid Ring-3 int 0x80 syscall (abi->uptime_sec)
    mov eax, ebp
    mov ebx, USER_VIRT_BASE + (r3_t1_ok - r3_test_code)
    xor ecx, ecx
    call ring3_call
    jnc .t1_fail
    inc edi
    mov esi, str_r3_t1_ok
    mov al, 2
    call term_print
    jmp .t2
.t1_fail:
    mov esi, str_r3_t1_fail
    mov al, 4
    call term_print

.t2:
    ; Test 2: Ring-3 write to kernel 0x00100000 -> MUST fault with VEC=14 (#PF)
    mov eax, ebp
    mov ebx, USER_VIRT_BASE + (r3_t2_pf - r3_test_code)
    xor ecx, ecx
    call ring3_call
    jc .t2_fail
    cmp dword [r3_fault_vec], 14
    jne .t2_fail
    inc edi
    mov esi, str_r3_t2_ok
    mov al, 2
    call term_print
    jmp .t3
.t2_fail:
    mov esi, str_r3_t2_fail
    mov al, 4
    call term_print

.t3:
    ; Test 3: Ring-3 `cli` -> MUST fault with VEC=13 (#GP)
    mov eax, ebp
    mov ebx, USER_VIRT_BASE + (r3_t3_gp - r3_test_code)
    xor ecx, ecx
    call ring3_call
    jc .t3_fail
    cmp dword [r3_fault_vec], 13
    jne .t3_fail
    inc edi
    mov esi, str_r3_t3_ok
    mov al, 2
    call term_print
    jmp .done_cleanup
.t3_fail:
    mov esi, str_r3_t3_fail
    mov al, 4
    call term_print

.done_cleanup:
    mov eax, [ebp + PC_PD_PHYS]
    call vmm_destroy_user_pd
    mov dword [ebp + PC_PD_PHYS], 0
    mov byte [ebp + PC_ACTIVE], 0
    mov eax, [r3_st_base_free]
    cmp eax, [pmm_free_pages]
    jne .leak
    cmp edi, 3
    jne .e_pd
    mov esi, str_r3_leak_ok
    mov al, 2
    call term_print
    popad
    stc
    ret
.leak:
    mov esi, str_r3_leak_fail
    mov al, 4
    call term_print
    popad
    clc
    ret
.cleanup_fail:
    mov eax, [ebp + PC_PD_PHYS]
    call vmm_destroy_user_pd
    mov dword [ebp + PC_PD_PHYS], 0
    mov byte [ebp + PC_ACTIVE], 0
.e_pd:
    popad
    clc
    ret

; Tiny position-independent Ring-3 test stubs copied to USER_VIRT_BASE
r3_test_code:
r3_t1_ok:
    mov eax, USER_ABI_ADDR
    call [eax + 8 + 1*4]                ; abi->uptime_sec() via int 0x80
    ret
r3_t2_pf:
    mov eax, 0x00100000                 ; kernel text (U/S=0)!
    mov dword [eax], 0xDEADBEEF         ; MUST trigger #PF (VEC=14)
    ret
r3_t3_gp:
    cli                                 ; privileged instr in CPL=3 -> #GP (VEC=13)
    ret
r3_test_code_end:

; Ring-3 Globals
r3_ready:       db 0
r3_in_user:     db 0
r3_active_proc: dd 0
r3_ret_esp:     dd 0
r3_last_ret:    dd 0
r3_c_entry:     dd 0
r3_c_argc:      dd 0
r3_c_args:      times 8 dd 0
r3_fault_vec:   dd 0
r3_fault_err:   dd 0
r3_fault_eip:   dd 0
r3_fault_cr2:   dd 0
r3_st_base_free: dd 0
uh_req:          dd 0

str_r3_leak_ok:  db "[R3 MEM] PASS: 0 PMM pages leaked after Ring-3 faults", 0
str_r3_leak_fail:db "[R3 MEM] FAIL: PMM page leak detected!", 0

str_r3_t1_ok:   db "[R3 1/3] PASS: CPL=3 int 0x80 syscall returned OK", 0
str_r3_t1_fail: db "[R3 1/3] FAIL: CPL=3 syscall did not return OK", 0
str_r3_t2_ok:   db "[R3 2/3] PASS: Kernel write caught as #PF (VEC=14)", 0
str_r3_t2_fail: db "[R3 2/3] FAIL: Kernel write not isolated!", 0
str_r3_t3_ok:   db "[R3 3/3] PASS: Privileged 'cli' caught as #GP (VEC=13)", 0
str_r3_t3_fail: db "[R3 3/3] FAIL: Privileged 'cli' not isolated!", 0
