; ============================================================================
; HackOS 95 SDK - 32-bit i386 setjmp / longjmp (ELF32 cdecl)
; ============================================================================
[bits 32]
section .text

global setjmp
global longjmp

; int setjmp(jmp_buf env)
setjmp:
    mov eax, [esp + 4]      ; env pointer
    mov ecx, [esp + 0]      ; return EIP
    mov [eax + 0],  ebx
    mov [eax + 4],  esi
    mov [eax + 8],  edi
    mov [eax + 12], ebp
    lea edx, [esp + 4]      ; caller ESP after ret
    mov [eax + 16], edx
    mov [eax + 20], ecx     ; saved EIP
    xor eax, eax
    ret

; void longjmp(jmp_buf env, int val)
longjmp:
    mov edx, [esp + 4]      ; env pointer
    mov eax, [esp + 8]      ; return value
    test eax, eax
    jnz .nz
    mov eax, 1
.nz:
    mov ebx, [edx + 0]
    mov esi, [edx + 4]
    mov edi, [edx + 8]
    mov ebp, [edx + 12]
    mov esp, [edx + 16]
    jmp dword [edx + 20]
