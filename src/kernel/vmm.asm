; ============================================================================
; HackOS Kernel - Physical Memory Manager (PMM) & Hardware Paging (v0.19)
; ============================================================================
; - PMM bitmap at PMM_BITMAP_ADDR (0x00B80000, 32 KB -> covers up to 1 GB RAM)
; - Manages 4 KB physical pages in [pmm_pool_start .. pmm_ram_end)
; - Kernel Page Directory at VMM_KPD_ADDR (0x00BA0000):
;     PDEs   0..127 (0x00000000..0x1FFFFFFF): 4 KB identity PTs (Supervisor RW)
;     PDEs 128..255 (0x20000000..0x3FFFFFFF): 4 MB PSE identity (Supervisor RW)
;     PDEs 256..511 (0x40000000..0x7FFFFFFF): unmapped (per-process Ring-3 VA)
;     PDEs 512..1023(0x80000000..0xFFFFFFFF): 4 MB PSE identity (LFB/PCI MMIO)
; - Enables CR4.PSE (4 MB pages) + CR0.PG | CR0.WP (paging + kernel RO guard)
; ============================================================================

PAGE_SIZE       equ 4096
PTE_P           equ 0x001
PTE_RW          equ 0x002
PTE_US          equ 0x004
PTE_PS          equ 0x080

; ----------------------------------------------------------------------------
; pmm_init: initializes 4 KB page-frame bitmap above Ring-0 kernel heap
; ----------------------------------------------------------------------------
pmm_init:
    pushad
    mov byte [pmm_ready], 0
    mov dword [pmm_total_pages], 0
    mov dword [pmm_free_pages], 0
    mov dword [pmm_alloc_hint], 0

    ; Mark entire 32 KB bitmap as USED (0xFF) first
    mov edi, PMM_BITMAP_ADDR
    mov eax, 0xFFFFFFFF
    mov ecx, 8192                       ; 32768 / 4
    rep stosd

    ; Determine RAM end from BootInfo (cap at 512 MB = 0x20000000)
    mov eax, [BOOTINFO_ADDR + BI_MEM_KB]
    cmp eax, 1024
    jae .mem_ok
    mov eax, 65536                      ; 64 MB fallback
.mem_ok:
    cmp eax, 0x00080000
    jbe .cap_ok
    mov eax, 0x00080000
.cap_ok:
    shl eax, 10                         ; bytes
    ; Clamp below LFB if LFB lies inside physical RAM window
    mov ebx, [BOOTINFO_ADDR + BI_FB_ADDR]
    cmp ebx, SYS_HEAP_BASE
    jbe .fb_ok
    cmp ebx, eax
    jae .fb_ok
    mov eax, ebx
.fb_ok:
    and eax, 0xFFFFF000
    mov [pmm_ram_end], eax

    ; Determine PMM pool start: 0x07000000 when RAM >= 128 MB,
    ; else right after the 25% kernel heap ([heap_end] aligned up to 4 KB)
    mov ebx, PMM_POOL_BASE
    cmp eax, 0x08000000                 ; >= 128 MB?
    jae .ps_ok
    mov ebx, [heap_end]
    add ebx, 4095
    and ebx, 0xFFFFF000
    cmp ebx, SYS_HEAP_BASE + 0x100000
    jae .ps_ok
    mov ebx, SYS_HEAP_BASE + 0x100000
.ps_ok:
    mov [pmm_pool_start], ebx
    mov dword [pmm_min_addr], 0x01800000
    cmp eax, ebx
    jbe .done

    ; Free all 4 KB pages in [pmm_pool_start .. pmm_ram_end)
    mov esi, ebx
    shr esi, 12                         ; first free page index
    mov edi, eax
    shr edi, 12                         ; end page index (exclusive)
    mov [pmm_alloc_hint], esi
    mov ecx, edi
    sub ecx, esi
    mov [pmm_total_pages], ecx
    mov [pmm_free_pages], ecx

.clr_l:
    cmp esi, edi
    jae .ready
    mov eax, esi
    shr eax, 3                          ; byte index
    mov ecx, esi
    and ecx, 7                          ; bit index
    mov dl, 1
    shl dl, cl
    not dl
    and [PMM_BITMAP_ADDR + eax], dl
    inc esi
    jmp .clr_l

.ready:
    mov byte [pmm_ready], 1
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; pmm_alloc_page: allocates 1 zeroed 4 KB physical page -> CF=1, EAX=phys
; ----------------------------------------------------------------------------
pmm_alloc_page:
    push ebx
    push ecx
    push edx
    push edi
    pushfd
    cli
    cmp byte [pmm_ready], 1
    jne .fail
    cmp dword [pmm_free_pages], 0
    je .fail

    mov ebx, [pmm_alloc_hint]
    mov edx, [pmm_ram_end]
    shr edx, 12                         ; max page index
    mov ecx, edx
    sub ecx, [pmm_pool_start]
    ; Simple scan from hint..end, then pool_start..hint
    mov eax, ebx
    shr eax, 3                          ; start byte offset
    mov ecx, edx
    shr ecx, 3                          ; end byte offset
.scan1:
    cmp eax, ecx
    jae .wrap
    movzx edx, byte [PMM_BITMAP_ADDR + eax]
    cmp dl, 0xFF
    jne .found_byte
    inc eax
    jmp .scan1
.wrap:
    mov eax, [pmm_min_addr]
    shr eax, 15                         ; pool_min byte offset
    mov ecx, [pmm_alloc_hint]
    shr ecx, 3
    inc ecx
.scan2:
    cmp eax, ecx
    jae .fail
    movzx edx, byte [PMM_BITMAP_ADDR + eax]
    cmp dl, 0xFF
    jne .found_byte
    inc eax
    jmp .scan2

.found_byte:
    ; Find first clear bit (0..7)
    xor ecx, ecx
.bit_l:
    bt edx, ecx
    jnc .got_bit
    inc ecx
    cmp ecx, 8
    jb .bit_l
    jmp .fail

.got_bit:
    ; Mark bit used
    mov dl, 1
    shl dl, cl
    or [PMM_BITMAP_ADDR + eax], dl
    ; page_idx = eax * 8 + ecx
    shl eax, 3
    add eax, ecx
    mov [pmm_alloc_hint], eax
    shl eax, 12                         ; physical address
    ; Guard against out-of-range page
    cmp eax, [pmm_min_addr]
    jb .fail
    cmp eax, [pmm_ram_end]
    jae .fail
    dec dword [pmm_free_pages]
    ; Zero page via identity map
    push eax
    mov edi, eax
    xor eax, eax
    mov ecx, 1024
    rep stosd
    pop eax
    popfd
    pop edi
    pop edx
    pop ecx
    pop ebx
    stc
    ret

.fail:
    popfd
    pop edi
    pop edx
    pop ecx
    pop ebx
    xor eax, eax
    clc
    ret

; ----------------------------------------------------------------------------
; pmm_free_page: EAX = 4 KB-aligned physical page address
; ----------------------------------------------------------------------------
pmm_free_page:
    pushfd
    cli
    pushad
    cmp byte [pmm_ready], 1
    jne .done
    test eax, 0xFFF
    jnz .done
    cmp eax, [pmm_min_addr]
    jb .done
    cmp eax, [pmm_ram_end]
    jae .done
    shr eax, 12                         ; page index
    mov ebx, eax
    shr eax, 3                          ; byte offset
    mov ecx, ebx
    and ecx, 7                          ; bit offset
    mov dl, 1
    shl dl, cl
    test [PMM_BITMAP_ADDR + eax], dl
    jz .done                            ; already free (double-free guard)
    not dl
    and [PMM_BITMAP_ADDR + eax], dl
    inc dword [pmm_free_pages]
    cmp ebx, [pmm_alloc_hint]
    jae .done
    mov [pmm_alloc_hint], ebx
.done:
    popad
    popfd
    ret

; ============================================================================
; Hardware Paging (x86 32-bit PD/PT + 4 MB PSE)
; ============================================================================
vmm_init:
    pushad
    mov byte [vmm_enabled], 0

    ; Zero Kernel Page Directory (4 KB)
    mov edi, VMM_KPD_ADDR
    xor eax, eax
    mov ecx, 1024
    rep stosd

    ; Check CPUID PSE support (EDX bit 3)
    mov eax, 1
    cpuid
    test edx, 0x08
    jz .no_pse

    ; Fill PDEs 0..127 (0..512 MB) using 128 x 4 KB page tables at VMM_KPT_BASE
    mov edi, VMM_KPT_BASE
    xor edx, edx                        ; physical address cursor
    xor ecx, ecx                        ; PDE index 0..127
.kpt_outer:
    mov eax, edi
    or eax, (PTE_P | PTE_RW)            ; Supervisor RW, U/S = 0
    mov [VMM_KPD_ADDR + ecx*4], eax
    mov ebx, 1024
.kpt_inner:
    mov eax, edx
    or eax, (PTE_P | PTE_RW)            ; Supervisor RW, U/S = 0
    mov [edi], eax
    add edi, 4
    add edx, 4096
    dec ebx
    jnz .kpt_inner
    inc ecx
    cmp ecx, 128
    jb .kpt_outer

    ; PDEs 128..143 (0x20000000..0x23FFFFFF): 64 MB KVMM via 16 x 4 KB PTs
    mov edi, VMM_KVPT_BASE
    xor eax, eax
    mov ecx, 16 * 1024
    rep stosd
    mov edi, KVMM_BITMAP_ADDR
    mov ecx, 1024
    rep stosd
    mov edi, VMM_KVPT_BASE
    mov ecx, 128
.kvpt_l:
    mov eax, edi
    or eax, (PTE_P | PTE_RW)
    mov [VMM_KPD_ADDR + ecx*4], eax
    add edi, 4096
    inc ecx
    cmp ecx, 144
    jb .kvpt_l

    ; PDEs 144..255 (0x24000000..0x3FFFFFFF): 4 MB PSE Supervisor RW
    mov ecx, 144
    mov edx, 0x24000000
.pse_mid:
    mov eax, edx
    or eax, (PTE_P | PTE_RW | PTE_PS)
    mov [VMM_KPD_ADDR + ecx*4], eax
    add edx, 0x00400000
    inc ecx
    cmp ecx, 256
    jb .pse_mid

    ; PDEs 256..511 (0x40000000..0x7FFFFFFF) stay 0 (Ring-3 user virtual space)

    ; PDEs 512..1023 (0x80000000..0xFFFFFFFF): 4 MB PSE Supervisor RW (LFB + MMIO)
    mov ecx, 512
    mov edx, 0x80000000
.pse_hi:
    mov eax, edx
    or eax, (PTE_P | PTE_RW | PTE_PS)
    mov [VMM_KPD_ADDR + ecx*4], eax
    add edx, 0x00400000
    inc ecx
    cmp ecx, 1024
    jb .pse_hi

    ; Enable CR4.PSE (bit 4)
    mov eax, cr4
    or eax, 0x00000010
    mov cr4, eax

    ; Load CR3 = VMM_KPD_ADDR
    mov eax, VMM_KPD_ADDR
    mov cr3, eax

    ; Enable CR0.PG (bit 31) | CR0.WP (bit 16)
    mov eax, cr0
    or eax, 0x80010000
    mov cr0, eax
    jmp .flush
.flush:
    mov byte [vmm_enabled], 1
    ; Reclaim 48 MB of CPU-only static arenas into PMM as lazy demand-paged memory
    call vmm_reclaim_lazy_arenas

.no_pse:
    popad
    ret

; ----------------------------------------------------------------------------
; vmm_create_user_pd: allocates a Ring-3 Page Directory cloned from KPD
;   Maps RING3_TRAMP_PHYS read-only/user at USER_ABI_ADDR (0x7FFFF000).
;   Output: CF=1, EAX = pd_phys
; ----------------------------------------------------------------------------
vmm_create_user_pd:
    push ebx
    push ecx
    push esi
    push edi
    cmp byte [vmm_enabled], 1
    jne .fail
    call pmm_alloc_page
    jnc .fail
    mov ebx, eax                        ; ebx = pd_phys

    ; Copy kernel PDEs (0..1023)
    mov esi, VMM_KPD_ADDR
    mov edi, ebx
    mov ecx, 1024
    rep movsd

    ; Map read-only user HackABI / syscall / return trampoline page @ 0x7FFFF000
    mov eax, ebx
    mov edx, USER_ABI_ADDR
    mov esi, RING3_TRAMP_PHYS
    mov ecx, (PTE_P | PTE_US)           ; Read-only + User (NO PTE_RW!)
    call vmm_map_user_page
    jnc .fail_free

    mov eax, ebx
    pop edi
    pop esi
    pop ecx
    pop ebx
    stc
    ret
.fail_free:
    mov eax, ebx
    call vmm_destroy_user_pd
.fail:
    pop edi
    pop esi
    pop ecx
    pop ebx
    xor eax, eax
    clc
    ret

; ----------------------------------------------------------------------------
; vmm_map_user_page:
;   EAX = pd_phys, EDX = vaddr (4KB aligned), ESI = phys (4KB aligned), ECX = flags
;   Output: CF=1 ok
; ----------------------------------------------------------------------------
vmm_map_user_page:
    pushad
    mov [vmu_pd], eax
    mov [vmu_va], edx
    mov [vmu_pa], esi
    mov [vmu_fl], ecx

    ; pdi = (vaddr >> 22)
    mov ebx, edx
    shr ebx, 22
    cmp ebx, 256
    jb .fail
    cmp ebx, 512
    jae .fail

    mov eax, [vmu_pd]
    mov edi, [eax + ebx*4]
    test edi, PTE_P
    jnz .have_pt
    ; Allocate a fresh 4 KB page table
    call pmm_alloc_page
    jnc .fail
    mov edi, eax
    or eax, (PTE_P | PTE_RW | PTE_US)
    mov edx, [vmu_pd]
    mov [edx + ebx*4], eax
    jmp .set_pte
.have_pt:
    and edi, 0xFFFFF000
.set_pte:
    ; pti = (vaddr >> 12) & 0x3FF
    mov ebx, [vmu_va]
    shr ebx, 12
    and ebx, 0x3FF
    mov eax, [vmu_pa]
    or eax, [vmu_fl]
    mov [edi + ebx*4], eax

    ; Flush TLB entry if modifying active CR3
    mov eax, cr3
    cmp eax, [vmu_pd]
    jne .ok
    mov eax, [vmu_va]
    invlpg [eax]
.ok:
    popad
    stc
    ret
.fail:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; vmm_destroy_user_pd: EAX = pd_phys (frees all user pages, PTs, and PD itself)
; ----------------------------------------------------------------------------
vmm_destroy_user_pd:
    pushad
    test eax, eax
    jz .done
    cmp eax, VMM_KPD_ADDR
    je .done
    mov ebx, eax

    ; Switch back to kernel PD if currently active
    mov eax, cr3
    cmp eax, ebx
    jne .walk
    mov eax, VMM_KPD_ADDR
    mov cr3, eax

.walk:
    mov ecx, 256                        ; PDE 256..511 (0x40000000..0x7FFFFFFF)
.pde_l:
    mov esi, [ebx + ecx*4]
    test esi, PTE_P
    jz .pde_nx
    and esi, 0xFFFFF000
    push ecx
    xor edx, edx                        ; PTE 0..1023
.pte_l:
    mov eax, [esi + edx*4]
    test eax, PTE_P
    jz .pte_nx
    and eax, 0xFFFFF000
    ; Never free the shared Ring-3 trampoline page!
    cmp eax, RING3_TRAMP_PHYS
    je .pte_nx
    call pmm_free_page
.pte_nx:
    inc edx
    cmp edx, 1024
    jb .pte_l
    pop ecx
    ; Free page table itself
    mov eax, esi
    call pmm_free_page
    mov dword [ebx + ecx*4], 0
.pde_nx:
    inc ecx
    cmp ecx, 512
    jb .pde_l

    ; Free page directory page itself
    mov eax, ebx
    call pmm_free_page
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; vmm_selftest: verifies PMM alloc/free + user PD map/unmap with 0 page leaks
; ----------------------------------------------------------------------------
vmm_selftest:
    pushad
    mov byte [vmm_st_ok], 0
    cmp byte [vmm_enabled], 1
    jne .done
    cmp byte [pmm_ready], 1
    jne .done

    mov ebx, [pmm_free_pages]
    call vmm_create_user_pd
    jnc .fail
    mov ebp, eax                        ; pd_phys
    call pmm_alloc_page
    jnc .fail_pd
    mov esi, eax                        ; data_phys
    mov eax, ebp
    mov edx, USER_VIRT_BASE
    mov ecx, (PTE_P | PTE_RW | PTE_US)
    call vmm_map_user_page
    jnc .fail_free
    mov eax, ebp
    call vmm_destroy_user_pd
    cmp ebx, [pmm_free_pages]
    jne .fail
    mov byte [vmm_st_ok], 1
    jmp .done
.fail_free:
    mov eax, esi
    call pmm_free_page
.fail_pd:
    mov eax, ebp
    call vmm_destroy_user_pd
.fail:
.done:
    popad
    ret

; ============================================================================
; Dynamic Kernel Virtual Allocator (KVMM: 0x20000000..0x23FFFFFF, 64 MB)
; & Lazy Demand-Paged Kernel Arenas (48 MB reclaimed to PMM)
; ============================================================================
; Table of lazy CPU-only arenas: (start_va, size_bytes) — NEVER include DMA!
vmm_lazy_arenas:
    dd MEDIA_FILE_BUF, 0x01000000       ; 16 MB (0x01800000..0x027FFFFF)
    dd H264_RAM_BASE,  0x00800000       ;  8 MB (0x03800000..0x03FFFFFF)
    dd DOOM_RAM_BASE,  0x00400000       ;  4 MB (0x04000000..0x043FFFFF)
    dd HTML_BUF_ADDR,  0x00A00000       ; 10 MB (0x04400000..0x04DFFFFF)
    dd APP_SLOTS_BASE, 0x00A00000       ; 10 MB (0x05200000..0x05BFFFFF)
    dd 0, 0

; Reclaim all lazy arenas into PMM at boot (unmaps PTEs & marks frames free)
vmm_reclaim_lazy_arenas:
    pushad
    mov dword [pmm_reclaimed_pages], 0
    mov esi, vmm_lazy_arenas
.ar_l:
    mov eax, [esi + 0]
    test eax, eax
    jz .ar_d
    mov ecx, [esi + 4]
    call vmm_reclaim_range
    add esi, 8
    jmp .ar_l
.ar_d:
    ; Flush TLB once
    mov eax, cr3
    mov cr3, eax
    popad
    ret

; EAX = start_va (4KB aligned, < 512 MB), ECX = size_bytes
vmm_reclaim_range:
    pushad
    mov ebx, eax
    shr ecx, 12                         ; page count
.rr_l:
    test ecx, ecx
    jz .rr_d
    cmp ebx, [pmm_ram_end]
    jae .rr_d
    mov edx, ebx
    shr edx, 12                         ; page index = PTE index in VMM_KPT_BASE
    mov dword [VMM_KPT_BASE + edx*4], 0 ; unmap
    ; Mark bit FREE in PMM bitmap
    mov eax, edx
    shr eax, 3
    push ecx
    mov ecx, edx
    and ecx, 7
    mov dl, 1
    shl dl, cl
    test [PMM_BITMAP_ADDR + eax], dl
    jz .already_f
    not dl
    and [PMM_BITMAP_ADDR + eax], dl
    inc dword [pmm_total_pages]
    inc dword [pmm_free_pages]
    inc dword [pmm_reclaimed_pages]
.already_f:
    pop ecx
    add ebx, 4096
    dec ecx
    jmp .rr_l
.rr_d:
    popad
    ret

; vmm_arena_release: EAX = start_va, ECX = size_bytes
; Unmaps any present PTEs and returns physical pages to PMM.
vmm_arena_release:
    pushad
    cmp byte [vmm_enabled], 1
    jne .rel_d
    mov ebx, eax
    and ebx, 0xFFFFF000
    add ecx, 4095
    shr ecx, 12
.rel_l:
    test ecx, ecx
    jz .rel_d
    cmp ebx, 0x20000000
    jae .rel_d
    mov edx, ebx
    shr edx, 12
    mov eax, [VMM_KPT_BASE + edx*4]
    test eax, PTE_P
    jz .rel_nx
    mov dword [VMM_KPT_BASE + edx*4], 0
    invlpg [ebx]
    and eax, 0xFFFFF000
    call pmm_free_page
.rel_nx:
    add ebx, 4096
    dec ecx
    jmp .rel_l
.rel_d:
    popad
    ret

; vmm_handle_lazy_pf: EAX = faulting CR2 -> CF=1 if demand-paged, CF=0 if fatal
vmm_handle_lazy_pf:
    pushad
    cmp byte [vmm_enabled], 1
    jne .lpf_no
    mov ebx, eax
    mov esi, vmm_lazy_arenas
.lpf_chk:
    mov ecx, [esi + 0]
    test ecx, ecx
    jz .lpf_no
    cmp ebx, ecx
    jb .lpf_nx
    add ecx, [esi + 4]
    cmp ebx, ecx
    jb .lpf_hit
.lpf_nx:
    add esi, 8
    jmp .lpf_chk
.lpf_hit:
    and ebx, 0xFFFFF000
    call pmm_alloc_page
    jnc .lpf_no
    or eax, (PTE_P | PTE_RW)
    mov edx, ebx
    shr edx, 12
    mov [VMM_KPT_BASE + edx*4], eax
    invlpg [ebx]
    popad
    stc
    ret
.lpf_no:
    popad
    clc
    ret

; vmm_kalloc: EAX = size in bytes -> CF=1, EAX = KVMM virtual address
vmm_kalloc:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    call sched_lock
    cmp byte [vmm_enabled], 1
    jne .ka_fail
    test eax, eax
    jz .ka_fail
    add eax, 4095
    shr eax, 12                         ; pages needed
    mov ebx, eax                        ; ebx = need
    cmp ebx, KVMM_PAGES
    jae .ka_fail

    ; First-fit contiguous run in KVMM_BITMAP_ADDR
    xor esi, esi                        ; run start
    xor ecx, ecx                        ; run length
    xor edx, edx                        ; cursor page
.ka_scan:
    cmp edx, KVMM_PAGES
    jae .ka_fail
    mov eax, edx
    shr eax, 3
    push ecx
    mov ecx, edx
    and ecx, 7
    bt word [KVMM_BITMAP_ADDR + eax], cx
    pop ecx
    jc .ka_busy
    test ecx, ecx
    jnz .ka_inc
    mov esi, edx
.ka_inc:
    inc ecx
    cmp ecx, ebx
    jae .ka_found
    inc edx
    jmp .ka_scan
.ka_busy:
    xor ecx, ecx
    inc edx
    jmp .ka_scan

.ka_found:
    ; Mark bits used & allocate/map backing PMM pages
    mov [ka_start], esi
    mov [ka_count], ebx
    xor ecx, ecx
.ka_map:
    cmp ecx, [ka_count]
    jae .ka_ok
    call pmm_alloc_page
    jnc .ka_rollback
    mov edx, [ka_start]
    add edx, ecx                        ; kvmm page idx
    ; Mark bitmap bit used
    push eax
    push edx
    mov eax, edx
    shr eax, 3
    push ecx
    mov ecx, edx
    and ecx, 7
    mov dl, 1
    shl dl, cl
    or byte [KVMM_BITMAP_ADDR + eax], dl
    pop ecx
    pop edx
    pop eax
    ; Map in VMM_KVPT_BASE
    or eax, (PTE_P | PTE_RW)
    mov [VMM_KVPT_BASE + edx*4], eax
    mov eax, edx
    shl eax, 12
    add eax, KVMM_BASE
    invlpg [eax]
    inc ecx
    jmp .ka_map

.ka_rollback:
    ; Free ecx pages already mapped
    push ecx
    mov eax, [ka_start]
    shl eax, 12
    add eax, KVMM_BASE
    pop ecx
    shl ecx, 12
    call vmm_kfree
.ka_fail:
    call sched_unlock
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    xor eax, eax
    clc
    ret

.ka_ok:
    call sched_unlock
    mov eax, [ka_start]
    shl eax, 12
    add eax, KVMM_BASE
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    stc
    ret

; vmm_kfree: EAX = KVMM virtual address, ECX = size in bytes
vmm_kfree:
    pushad
    call sched_lock
    cmp byte [vmm_enabled], 1
    jne .kf_d
    cmp eax, KVMM_BASE
    jb .kf_d
    cmp eax, KVMM_BASE + (KVMM_PAGES * 4096)
    jae .kf_d
    test eax, 0xFFF
    jnz .kf_d
    test ecx, ecx
    jz .kf_d
    sub eax, KVMM_BASE
    shr eax, 12                         ; start page idx
    add ecx, 4095
    shr ecx, 12                         ; page count
.kf_l:
    test ecx, ecx
    jz .kf_d
    cmp eax, KVMM_PAGES
    jae .kf_d
    mov ebx, eax
    ; Clear bitmap bit
    push eax
    shr eax, 3
    push ecx
    mov ecx, ebx
    and ecx, 7
    mov dl, 1
    shl dl, cl
    not dl
    and byte [KVMM_BITMAP_ADDR + eax], dl
    pop ecx
    pop eax
    ; Unmap & free physical frame
    mov esi, [VMM_KVPT_BASE + ebx*4]
    mov dword [VMM_KVPT_BASE + ebx*4], 0
    push eax
    mov eax, ebx
    shl eax, 12
    add eax, KVMM_BASE
    invlpg [eax]
    pop eax
    test esi, PTE_P
    jz .kf_nx
    push eax
    mov eax, esi
    and eax, 0xFFFFF000
    call pmm_free_page
    pop eax
.kf_nx:
    inc eax
    dec ecx
    jmp .kf_l
.kf_d:
    call sched_unlock
    popad
    ret

; PMM / VMM Globals
pmm_ready:          db 0
vmm_enabled:        db 0
vmm_st_ok:          db 0
pmm_min_addr:       dd 0x01800000
pmm_pool_start:     dd 0
pmm_ram_end:        dd 0
pmm_total_pages:    dd 0
pmm_free_pages:     dd 0
pmm_reclaimed_pages:dd 0
pmm_alloc_hint:     dd 0
ka_start:           dd 0
ka_count:           dd 0

vmu_pd:          dd 0
vmu_va:          dd 0
vmu_pa:          dd 0
vmu_fl:          dd 0
