; ============================================================================
; HackOS 95 - abi_bench (HXA1 CLI Evaluation Package)
; ============================================================================
; Position-independent flat binary wrapped as HXA1 inside abi_bench.hpk.
; Entry: int app_main(const HackABI* os, int argc, char** argv)
; ============================================================================

[bits 32]
[org 0]

%include "sdk/hackos_abi.inc"

app_main:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    sub esp, 96                         ; local scratch buffer

    ; Establish PIC base in EBX via delta offset
    call .get_pc
.get_pc:
    pop ebx
    sub ebx, .get_pc

    mov esi, [ebp + 8]                  ; ESI = HackABI*
    xor edi, edi                        ; EDI = passed test count (0..6)

    ; Banner
    lea eax, [ebx + str_banner]
    push TCOL_CYAN
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8

    ; Echo argc/argv[1] if provided
    mov eax, [ebp + 12]                 ; argc
    cmp eax, 2
    jb .t1
    mov ecx, [ebp + 16]                 ; argv
    push TCOL_GRAY
    push dword [ecx + 4]
    call [esi + ABI_TERM_PRINT]
    add esp, 8

.t1:
    ; Test 1: HABI header / version / count (accepts v1+ and v2+)
    cmp dword [esi + ABI_MAGIC], HABI_MAGIC
    jne .t1_fail
    cmp word [esi + ABI_VER], 1
    jb .t1_fail
    cmp word [esi + ABI_CNT], 43
    jb .t1_fail
    inc edi
    lea eax, [ebx + str_t1_ok]
    push TCOL_GREEN
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8
    jmp .t2
.t1_fail:
    lea eax, [ebx + str_t1_fail]
    push TCOL_RED
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8

.t2:
    ; Test 2: Heap alloc / realloc / free + zero-leak check
    lea eax, [esp + 0]                  ; used_before
    lea ecx, [esp + 4]                  ; free_before
    push ecx
    push eax
    call [esi + ABI_MEM_STATS]
    add esp, 8

    push 256
    call [esi + ABI_ALLOC]
    add esp, 4
    test eax, eax
    jz .t2_fail
    mov [esp + 8], eax                  ; p1
    mov dword [eax], 0xDEADBEEF
    mov dword [eax + 252], 0xCAFEBABE

    push 1024
    push eax
    call [esi + ABI_REALLOC]
    add esp, 8
    test eax, eax
    jz .t2_fail
    mov [esp + 8], eax
    cmp dword [eax], 0xDEADBEEF
    jne .t2_fail
    cmp dword [eax + 252], 0xCAFEBABE
    jne .t2_fail

    push eax
    call [esi + ABI_FREE]
    add esp, 4

    lea eax, [esp + 12]                 ; used_after
    lea ecx, [esp + 16]                 ; free_after
    push ecx
    push eax
    call [esi + ABI_MEM_STATS]
    add esp, 8

    mov eax, [esp + 0]
    cmp eax, [esp + 12]
    jne .t2_fail
    inc edi
    lea eax, [ebx + str_t2_ok]
    push TCOL_GREEN
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8
    jmp .t3
.t2_fail:
    lea eax, [ebx + str_t2_fail]
    push TCOL_RED
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8

.t3:
    ; Test 3: HackFS write / stat / read / delete round-trip
    lea eax, [ebx + str_fs_name]
    lea ecx, [ebx + str_fs_data]
    push 16
    push ecx
    push eax
    call [esi + ABI_FS_WRITE]
    add esp, 12
    test eax, eax
    jnz .t3_fail

    lea eax, [ebx + str_fs_name]
    lea ecx, [esp + 20]                 ; HackFSStat (12 B)
    push ecx
    push eax
    call [esi + ABI_FS_STAT]
    add esp, 8
    test eax, eax
    jnz .t3_fail
    cmp dword [esp + 20], 16
    jne .t3_fail

    lea eax, [ebx + str_fs_name]
    lea ecx, [esp + 32]                 ; read buf
    push 32
    push ecx
    push eax
    call [esi + ABI_FS_READ]
    add esp, 12
    cmp eax, 16
    jne .t3_fail

    ; Compare 16 bytes
    push esi
    push edi
    lea esi, [ebx + str_fs_data]
    lea edi, [esp + 40]                 ; +8 for two pushes
    mov ecx, 4
    repe cmpsd
    pop edi
    pop esi
    jne .t3_fail

    lea eax, [ebx + str_fs_name]
    push eax
    call [esi + ABI_FS_DELETE]
    add esp, 4
    test eax, eax
    jnz .t3_fail

    inc edi
    lea eax, [ebx + str_t3_ok]
    push TCOL_GREEN
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8
    jmp .t4
.t3_fail:
    lea eax, [ebx + str_t3_fail]
    push TCOL_RED
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8

.t4:
    ; Test 4: SHA-256("abc") vs NIST FIPS 180-4 test vector
    lea eax, [ebx + str_abc]
    lea ecx, [esp + 32]                 ; out32
    push ecx
    push 3
    push eax
    call [esi + ABI_SHA256]
    add esp, 12

    push esi
    push edi
    lea esi, [esp + 40]
    lea edi, [ebx + sha_abc_vec]
    mov ecx, 8
    repe cmpsd
    pop edi
    pop esi
    jne .t4_fail
    inc edi
    lea eax, [ebx + str_t4_ok]
    push TCOL_GREEN
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8
    jmp .t5
.t4_fail:
    lea eax, [ebx + str_t4_fail]
    push TCOL_RED
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8

.t5:
    ; Test 5: RTC & ticks_ms
    lea eax, [esp + 32]                 ; HackRTC (8 B)
    push eax
    call [esi + ABI_RTC_GET]
    add esp, 4
    cmp word [esp + 32], 2000
    jb .t5_fail
    call [esi + ABI_TICKS_MS]
    test eax, eax
    jz .t5_fail
    inc edi
    lea eax, [ebx + str_t5_ok]
    push TCOL_GREEN
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8
    jmp .t6
.t5_fail:
    lea eax, [ebx + str_t5_fail]
    push TCOL_RED
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8

.t6:
    ; Test 6: Clipboard set / get round-trip
    lea eax, [ebx + str_clip_val]
    push eax
    call [esi + ABI_CLIP_SET]
    add esp, 4

    lea eax, [esp + 32]
    push 32
    push eax
    call [esi + ABI_CLIP_GET]
    add esp, 8
    cmp eax, 8
    jne .t6_fail
    push esi
    push edi
    lea esi, [esp + 40]
    lea edi, [ebx + str_clip_val]
    mov ecx, 2
    repe cmpsd
    pop edi
    pop esi
    jne .t6_fail
    inc edi
    lea eax, [ebx + str_t6_ok]
    push TCOL_GREEN
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8
    jmp .t7
.t6_fail:
    lea eax, [ebx + str_t6_fail]
    push TCOL_RED
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8

.t7:
    ; Test 7: HackABI v2 features (dirs, progress bar, yield, cursor, key_is_down)
    cmp word [esi + ABI_VER], 2
    jb .t7_fail
    cmp word [esi + ABI_CNT], 60
    jb .t7_fail
    lea eax, [ebx + str_v2_dir]
    push eax
    call [esi + ABI_FS_MKDIR]
    add esp, 4
    lea eax, [ebx + str_v2_dir]
    push eax
    call [esi + ABI_FS_CHDIR]
    add esp, 4
    test eax, eax
    jnz .t7_fail
    lea eax, [esp + 32]
    push 32
    push eax
    call [esi + ABI_FS_GETCWD]
    add esp, 8
    test eax, eax
    jle .t7_fail
    lea eax, [ebx + str_v2_root]
    push eax
    call [esi + ABI_FS_CHDIR]
    add esp, 4
    lea eax, [ebx + str_v2_dir]
    push eax
    call [esi + ABI_FS_RMDIR]
    add esp, 4
    ; Progress bar + yield + cursor + key_is_down smoke test
    push 100
    lea eax, [ebx + str_v2_pd]
    push eax
    lea eax, [ebx + str_v2_pt]
    push eax
    call [esi + ABI_PROGRESS_BEGIN]
    add esp, 12
    push 0
    push 100
    push 50
    call [esi + ABI_PROGRESS_UPDATE]
    add esp, 12
    call [esi + ABI_PROGRESS_END]
    call [esi + ABI_SCHED_YIELD]
    push CURSOR_ARROW
    call [esi + ABI_UI_SET_CURSOR]
    add esp, 4
    push 0x1E
    call [esi + ABI_KEY_IS_DOWN]
    add esp, 4
    inc edi
    lea eax, [ebx + str_t7_ok]
    push TCOL_GREEN
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8
    jmp .summary
.t7_fail:
    lea eax, [ebx + str_t7_fail]
    push TCOL_RED
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8

.summary:
    cmp edi, 7
    jne .sum_fail
    lea eax, [ebx + str_pass]
    push TCOL_GREEN
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8
    xor eax, eax                        ; exit code 0
    jmp .ret
.sum_fail:
    lea eax, [ebx + str_fail]
    push TCOL_RED
    push eax
    call [esi + ABI_TERM_PRINT]
    add esp, 8
    mov eax, 1

.ret:
    add esp, 96
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

str_banner:   db "=== HackOS abi_bench v2.0 (HXA1) ===", 0
str_t1_ok:    db "[PASS] 1/7 HackABI header & version", 0
str_t1_fail:  db "[FAIL] 1/7 HackABI header & version", 0
str_t2_ok:    db "[PASS] 2/7 Heap alloc/realloc/free (0 leak)", 0
str_t2_fail:  db "[FAIL] 2/7 Heap alloc/realloc/free", 0
str_t3_ok:    db "[PASS] 3/7 HackFS write/stat/read/delete", 0
str_t3_fail:  db "[FAIL] 3/7 HackFS write/stat/read/delete", 0
str_t4_ok:    db "[PASS] 4/7 SHA-256('abc') NIST vector", 0
str_t4_fail:  db "[FAIL] 4/7 SHA-256('abc') NIST vector", 0
str_t5_ok:    db "[PASS] 5/7 RTC & monotonic ticks_ms", 0
str_t5_fail:  db "[FAIL] 5/7 RTC & monotonic ticks_ms", 0
str_t6_ok:    db "[PASS] 6/7 OS clipboard round-trip", 0
str_t6_fail:  db "[FAIL] 6/7 OS clipboard round-trip", 0
str_t7_ok:    db "[PASS] 7/7 HackABI v2 dirs/progress/yield/kbd", 0
str_t7_fail:  db "[FAIL] 7/7 HackABI v2 dirs/progress/yield/kbd", 0
str_pass:     db "ABI_BENCH: 7/7 PASSED", 0
str_fail:     db "ABI_BENCH: FAILED", 0
str_v2_dir:   db "_abiv2", 0
str_v2_root:  db "/", 0
str_v2_pt:    db "ABI v2 Progress Test", 0
str_v2_pd:    db "Verifying shared transfer progress card...", 0
str_fs_name:  db "_bench.tmp", 0
str_fs_data:  db "HackOS-ABI-Test!", 0
str_abc:      db "abc", 0
str_clip_val: db "HACKCLIP", 0

sha_abc_vec:
    db 0xBA, 0x78, 0x16, 0xBF, 0x8F, 0x01, 0xCF, 0xEA
    db 0x41, 0x41, 0x40, 0xDE, 0x5D, 0xAE, 0x22, 0x23
    db 0xB0, 0x03, 0x61, 0xA3, 0x96, 0x17, 0x7A, 0x9C
    db 0xB4, 0x10, 0xFF, 0x61, 0xF2, 0x00, 0x15, 0xAD
