; ============================================================================
; HackOS Kernel - Non-Blocking Async HTTP/TLS Worker Pipeline (v0.21)
; ============================================================================
; Offloads blocking HTTP/HTTPS requests onto a dedicated kernel worker thread
; ("net-worker") so the GUI loop stays responsive at full FPS and NetSurf can
; download HTML, CSS, JS, and images concurrently.
;
; Job table lives at ASYNC_NET_BASE (0x00C54000, 8 x 1024 B = 8 KB).
; ============================================================================

ASYNC_HTTP_MAX      equ 8
AHJ_SZ              equ 1024

AHJ_FREE            equ 0
AHJ_QUEUED          equ 1
AHJ_RUNNING         equ 2
AHJ_DONE            equ 3
AHJ_ERROR           equ 4
AHJ_CANCELLED       equ 5

; Per-job layout (1024 bytes)
AHJ_STATE           equ 0x00            ; db
AHJ_STATUS          equ 0x04            ; dd HTTP status code
AHJ_FLAGS           equ 0x08            ; dd req flags
AHJ_BODY_PTR        equ 0x0C            ; dd KVMM body buffer (1 MB)
AHJ_BODY_CAP        equ 0x10            ; dd
AHJ_BODY_LEN        equ 0x14            ; dd
AHJ_HDRS_PTR        equ 0x18            ; dd KVMM resp headers buffer (16 KB)
AHJ_HDRS_LEN        equ 0x1C            ; dd
AHJ_REQ_BODY_PTR    equ 0x20            ; dd KVMM req body copy (optional)
AHJ_REQ_BODY_LEN    equ 0x24            ; dd
AHJ_METHOD          equ 0x28            ; char[12]
AHJ_CTYPE           equ 0x34            ; char[64]
AHJ_LOCATION        equ 0x74            ; char[256]
AHJ_URL             equ 0x174           ; char[512]
AHJ_REQ_HDRS        equ 0x374           ; char[128]

ASYNC_BODY_CAP      equ 0x00100000      ; 1 MB response body per job
ASYNC_HDRS_CAP      equ 16384           ; 16 KB response headers per job

async_net_init:
    pushad
    mov edi, ASYNC_NET_BASE
    xor eax, eax
    mov ecx, (ASYNC_HTTP_MAX * AHJ_SZ) / 4
    rep stosd
    mov byte [async_net_busy], 0
    mov dword [async_net_active_cnt], 0
    mov dword [async_net_total_done], 0
    mov dword [async_net_worker_tid], 0

    mov eax, async_net_worker
    xor ebx, ebx
    mov esi, str_thr_netw
    call sched_spawn
    jnc .done
    mov [async_net_worker_tid], eax
.done:
    popad
    ret

; Free all KVMM buffers attached to job slot EDI (under caller's control)
async_free_job_bufs:
    pushad
    mov eax, [edi + AHJ_BODY_PTR]
    test eax, eax
    jz .nb
    mov ecx, [edi + AHJ_BODY_CAP]
    test ecx, ecx
    jz .nb
    call vmm_kfree
.nb:
    mov eax, [edi + AHJ_HDRS_PTR]
    test eax, eax
    jz .nh
    mov ecx, ASYNC_HDRS_CAP
    call vmm_kfree
.nh:
    mov eax, [edi + AHJ_REQ_BODY_PTR]
    test eax, eax
    jz .nrb
    mov ecx, [edi + AHJ_REQ_BODY_LEN]
    test ecx, ecx
    jz .nrb
    call vmm_kfree
.nrb:
    xor eax, eax
    mov [edi + AHJ_BODY_PTR], eax
    mov [edi + AHJ_BODY_CAP], eax
    mov [edi + AHJ_BODY_LEN], eax
    mov [edi + AHJ_HDRS_PTR], eax
    mov [edi + AHJ_HDRS_LEN], eax
    mov [edi + AHJ_REQ_BODY_PTR], eax
    mov [edi + AHJ_REQ_BODY_LEN], eax
    popad
    ret

; async_http_start: ESI = HackHttpReq* -> EAX = job_id (0..7) or -1
async_http_start:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp

    test esi, esi
    jz .fail
    mov eax, [esi + 4]                  ; req->url
    test eax, eax
    jz .fail

    call sched_lock
    mov ebp, esi                        ; ebp = HackHttpReq*

    ; Find free job slot
    xor ecx, ecx
.find:
    cmp ecx, ASYNC_HTTP_MAX
    jae .fail_ul
    imul edi, ecx, AHJ_SZ
    add edi, ASYNC_NET_BASE
    cmp byte [edi + AHJ_STATE], AHJ_FREE
    je .got
    inc ecx
    jmp .find

.got:
    push ecx
    ; Zero slot header
    push edi
    xor eax, eax
    mov ecx, AHJ_SZ / 4
    rep stosd
    pop edi
    pop ecx

    ; Copy method (default "GET")
    mov esi, [ebp + 0]
    test esi, esi
    jnz .m_ok
    mov esi, str_http_m_get
.m_ok:
    push edi
    push ecx
    add edi, AHJ_METHOD
    mov ecx, 11
    call sys_copy_bounded
    pop ecx
    pop edi

    ; Copy URL
    mov esi, [ebp + 4]
    push edi
    push ecx
    add edi, AHJ_URL
    mov ecx, 511
    call sys_copy_bounded
    pop ecx
    pop edi

    ; Copy optional request headers
    mov esi, [ebp + 8]
    test esi, esi
    jz .no_rh
    push edi
    push ecx
    add edi, AHJ_REQ_HDRS
    mov ecx, 127
    call sys_copy_bounded
    pop ecx
    pop edi
.no_rh:
    ; Copy optional request body into KVMM
    mov edx, [ebp + 16]                 ; req_body_len
    mov esi, [ebp + 12]                 ; req_body
    test edx, edx
    jz .no_rb
    test esi, esi
    jz .no_rb
    cmp edx, 65536
    ja .fail_ul
    push ecx
    push edi
    push esi
    mov eax, edx
    call vmm_kalloc
    pop esi
    pop edi
    pop ecx
    jnc .fail_ul
    mov [edi + AHJ_REQ_BODY_PTR], eax
    mov [edi + AHJ_REQ_BODY_LEN], edx
    push esi
    push edi
    push ecx
    mov edi, eax
    mov ecx, edx
    rep movsb
    pop ecx
    pop edi
    pop esi
.no_rb:
    ; Always force HTTP_F_NO_PROGRESS (bit 1) on worker thread
    mov eax, [ebp + 20]
    or eax, 2
    mov [edi + AHJ_FLAGS], eax
    mov byte [edi + AHJ_STATE], AHJ_QUEUED
    inc dword [async_net_active_cnt]
    call sched_unlock
    call gui_mark_taskbar_dirty

    mov eax, ecx
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

.fail_ul:
    call sched_unlock
.fail:
    mov eax, -1
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; async_http_poll: EAX = job_id, EDI = HackHttpResp*
;   Returns: EAX = 0 (pending), 1 (done, copied into resp & freed), -1 (error/invalid)
async_http_poll:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    push ebp

    cmp eax, ASYNC_HTTP_MAX
    jae .err
    test edi, edi
    jz .err
    mov ebp, edi                        ; ebp = caller HackHttpResp*
    imul esi, eax, AHJ_SZ
    add esi, ASYNC_NET_BASE             ; esi = job slot

    mov al, [esi + AHJ_STATE]
    cmp al, AHJ_FREE
    je .err
    cmp al, AHJ_QUEUED
    je .pending
    cmp al, AHJ_RUNNING
    je .pending
    cmp al, AHJ_CANCELLED
    je .pending
    cmp al, AHJ_ERROR
    je .done_err

    ; AHJ_DONE: copy status, body, content_type, location, resp_headers
    mov eax, [esi + AHJ_STATUS]
    mov [ebp + 0], eax

    ; Copy body (clamped to caller's body_cap)
    mov ecx, [esi + AHJ_BODY_LEN]
    mov edx, [ebp + 8]                  ; caller resp->body_cap
    cmp ecx, edx
    jbe .bc_ok
    mov ecx, edx
.bc_ok:
    mov [ebp + 12], ecx                 ; caller resp->body_len
    mov eax, [ebp + 4]                  ; caller resp->body_buf
    test eax, eax
    jz .cp_ct
    test ecx, ecx
    jz .cp_ct
    cmp dword [esi + AHJ_BODY_PTR], 0
    je .cp_ct
    push esi
    push edi
    push ecx
    mov esi, [esi + AHJ_BODY_PTR]
    mov edi, eax
    rep movsb
    pop ecx
    pop edi
    pop esi
.cp_ct:
    ; Copy content_type[64]
    push esi
    push edi
    add esi, AHJ_CTYPE
    lea edi, [ebp + 16]
    mov ecx, 63
    call sys_copy_bounded
    pop edi
    pop esi

    ; Copy location[256]
    push esi
    push edi
    add esi, AHJ_LOCATION
    lea edi, [ebp + 80]
    mov ecx, 255
    call sys_copy_bounded
    pop edi
    pop esi

    ; Copy response headers if caller requested
    mov eax, [ebp + 336]                ; caller resp->resp_headers_buf
    mov edx, [ebp + 340]                ; caller resp->resp_headers_cap
    mov dword [ebp + 344], 0
    test eax, eax
    jz .free_ok
    cmp edx, 2
    jb .free_ok
    cmp dword [esi + AHJ_HDRS_PTR], 0
    je .free_ok
    mov ecx, [esi + AHJ_HDRS_LEN]
    dec edx
    cmp ecx, edx
    jbe .hc_ok
    mov ecx, edx
.hc_ok:
    mov [ebp + 344], ecx
    push esi
    push edi
    push ecx
    mov esi, [esi + AHJ_HDRS_PTR]
    mov edi, eax
    rep movsb
    mov byte [edi], 0
    pop ecx
    pop edi
    pop esi

.free_ok:
    call sched_lock
    mov edi, esi
    call async_free_job_bufs
    mov byte [edi + AHJ_STATE], AHJ_FREE
    call sched_unlock
    mov eax, 1
    jmp .ret

.done_err:
    call sched_lock
    mov edi, esi
    call async_free_job_bufs
    mov byte [edi + AHJ_STATE], AHJ_FREE
    call sched_unlock
    mov eax, -1
    jmp .ret

.pending:
    xor eax, eax
    jmp .ret

.err:
    mov eax, -1
.ret:
    pop ebp
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

; async_http_cancel: EAX = job_id -> EAX = 0
async_http_cancel:
    push edi
    cmp eax, ASYNC_HTTP_MAX
    jae .c_done
    imul edi, eax, AHJ_SZ
    add edi, ASYNC_NET_BASE
    call sched_lock
    mov al, [edi + AHJ_STATE]
    cmp al, AHJ_FREE
    je .c_ul
    cmp al, AHJ_RUNNING
    je .c_mark
    cmp al, AHJ_QUEUED
    jne .c_free
    cmp dword [async_net_active_cnt], 0
    je .c_free
    dec dword [async_net_active_cnt]
.c_free:
    call async_free_job_bufs
    mov byte [edi + AHJ_STATE], AHJ_FREE
    call gui_mark_taskbar_dirty
    jmp .c_ul
.c_mark:
    mov byte [edi + AHJ_STATE], AHJ_CANCELLED
.c_ul:
    call sched_unlock
.c_done:
    xor eax, eax
    pop edi
    ret

; Persistent kernel worker thread (runs at Thread TID 1+)
async_net_worker:
    ; Reserve stack space for HackHttpReq (24 B) + HackHttpResp (348 B) = 384 B
    sub esp, 400
.w_loop:
    ; Scan for a queued job
    xor ecx, ecx
.scan:
    cmp ecx, ASYNC_HTTP_MAX
    jae .sleep
    imul edi, ecx, AHJ_SZ
    add edi, ASYNC_NET_BASE
    cmp byte [edi + AHJ_STATE], AHJ_QUEUED
    je .run_job
    inc ecx
    jmp .scan

.sleep:
    mov eax, 20
    call sched_sleep_ms
    jmp .w_loop

.run_job:
    call sched_lock
    cmp byte [edi + AHJ_STATE], AHJ_QUEUED
    jne .ul_skip
    mov byte [edi + AHJ_STATE], AHJ_RUNNING
    mov byte [async_net_busy], 1
    call sched_unlock

    ; Allocate response body (1 MB) and headers (16 KB) via KVMM
    push edi
    mov eax, ASYNC_BODY_CAP
    call vmm_kalloc
    pop edi
    jnc .job_err_nolock
    mov [edi + AHJ_BODY_PTR], eax
    mov dword [edi + AHJ_BODY_CAP], ASYNC_BODY_CAP

    push edi
    mov eax, ASYNC_HDRS_CAP
    call vmm_kalloc
    pop edi
    jnc .job_err_nolock
    mov [edi + AHJ_HDRS_PTR], eax

    ; Populate HackHttpReq at [esp + 0]
    lea esi, [esp]
    lea eax, [edi + AHJ_METHOD]
    mov [esi + 0], eax
    lea eax, [edi + AHJ_URL]
    mov [esi + 4], eax
    xor eax, eax
    cmp byte [edi + AHJ_REQ_HDRS], 0
    je .rh_z
    lea eax, [edi + AHJ_REQ_HDRS]
.rh_z:
    mov [esi + 8], eax
    mov eax, [edi + AHJ_REQ_BODY_PTR]
    mov [esi + 12], eax
    mov eax, [edi + AHJ_REQ_BODY_LEN]
    mov [esi + 16], eax
    mov eax, [edi + AHJ_FLAGS]
    or eax, 2
    mov [esi + 20], eax

    ; Zero & populate HackHttpResp at [esp + 32]
    push edi
    lea edi, [esp + 36]
    xor eax, eax
    mov ecx, 348 / 4
    rep stosd
    pop edi
    lea ebp, [esp + 32]
    mov eax, [edi + AHJ_BODY_PTR]
    mov [ebp + 4], eax
    mov eax, [edi + AHJ_BODY_CAP]
    mov [ebp + 8], eax
    mov eax, [edi + AHJ_HDRS_PTR]
    mov [ebp + 336], eax
    mov dword [ebp + 340], ASYNC_HDRS_CAP

    ; Execute blocking HTTP/TLS fetch off the GUI thread!
    push edi
    mov esi, esp
    add esi, 4
    mov edi, ebp
    call net_http_request_v2
    pop edi
    mov ebx, eax                        ; rc (-1 on error, else body_len)

    call sched_lock
    mov byte [async_net_busy], 0
    cmp dword [async_net_active_cnt], 0
    je .ac_ok
    dec dword [async_net_active_cnt]
.ac_ok:
    cmp byte [edi + AHJ_STATE], AHJ_CANCELLED
    jne .save_res
    call async_free_job_bufs
    mov byte [edi + AHJ_STATE], AHJ_FREE
    call sched_unlock
    call gui_mark_taskbar_dirty
    jmp .w_loop

.save_res:
    test ebx, ebx
    js .mark_err
    mov eax, [ebp + 0]
    mov [edi + AHJ_STATUS], eax
    mov eax, [ebp + 12]
    mov [edi + AHJ_BODY_LEN], eax
    mov eax, [ebp + 344]
    mov [edi + AHJ_HDRS_LEN], eax
    push edi
    lea esi, [ebp + 16]
    add edi, AHJ_CTYPE
    mov ecx, 63
    call sys_copy_bounded
    pop edi
    push edi
    lea esi, [ebp + 80]
    add edi, AHJ_LOCATION
    mov ecx, 255
    call sys_copy_bounded
    pop edi
    mov byte [edi + AHJ_STATE], AHJ_DONE
    inc dword [async_net_total_done]
    call sched_unlock
    call gui_mark_taskbar_dirty
    jmp .w_loop

.mark_err:
    mov byte [edi + AHJ_STATE], AHJ_ERROR
    call sched_unlock
    call gui_mark_taskbar_dirty
    jmp .w_loop

.job_err_nolock:
    call sched_lock
    mov byte [async_net_busy], 0
    cmp dword [async_net_active_cnt], 0
    je .ac2
    dec dword [async_net_active_cnt]
.ac2:
    call async_free_job_bufs
    mov byte [edi + AHJ_STATE], AHJ_ERROR
    call sched_unlock
    call gui_mark_taskbar_dirty
    jmp .w_loop

.ul_skip:
    call sched_unlock
    jmp .w_loop

async_net_busy:       db 0
async_net_active_cnt: dd 0
async_net_total_done: dd 0
async_net_worker_tid: dd 0
str_thr_netw:         db "net-worker", 0
