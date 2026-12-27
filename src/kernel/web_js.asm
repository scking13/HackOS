; ============================================================================
; HackOS Navigator 95 - Pure 32-bit x86 JavaScript Engine (Core Runtime)
; ============================================================================
; All pools, heaps, tables, and scalar runtime state live in high RAM at
; JS_RAM_BASE (0x01500000..0x016FFFFF, 2 MB) to keep kernel.bin & .bss tiny.
; ============================================================================

; ----------------------------------------------------------------------------
; High-RAM Arena Layout
; ----------------------------------------------------------------------------
JS_STR_POOL         equ (JS_RAM_BASE + 0x000000) ; 128 KB immutable string pool
JS_STR_POOL_SZ      equ 0x020000
JS_OBJ_POOL         equ (JS_RAM_BASE + 0x020000) ; 2048 x 64 B object headers
JS_OBJ_MAX          equ 2048
JS_OBJ_SZ           equ 64
JS_PROP_POOL        equ (JS_RAM_BASE + 0x040000) ; 8192 x 32 B properties
JS_PROP_MAX         equ 8192
JS_PROP_SZ          equ 32
JS_ENV_POOL         equ (JS_RAM_BASE + 0x080000) ; 512 x 16 B envs
JS_ENV_MAX          equ 512
JS_ENV_SZ           equ 16
JS_VAR_POOL         equ (JS_RAM_BASE + 0x082000) ; 3840 x 32 B var bindings
JS_VAR_MAX          equ 3840
JS_VAR_SZ           equ 32
JS_FN_POOL          equ (JS_RAM_BASE + 0x0A0000) ; 512 x 128 B user functions
JS_FN_MAX           equ 512
JS_FN_SZ            equ 128
JS_CONSOLE_BUF      equ (JS_RAM_BASE + 0x0B0000) ; text (+0..+0xDFFF)
JS_CONSOLE_TXT_SZ   equ 0x00E000
JS_CONSOLE_IDX      equ (JS_RAM_BASE + 0x0BE000) ; 512 x 8 B (offset, level)
JS_CONSOLE_MAX_LN   equ 512
JS_REPL_BUF         equ (JS_RAM_BASE + 0x0BF000) ; 256 B
JS_ALERT_BUF        equ (JS_RAM_BASE + 0x0BF100) ; 512 B
JS_DOM_HTML_BUF     equ (JS_RAM_BASE + 0x0C0000) ; 256 KB mutable HTML
JS_DOM_HTML_MAX     equ 228000
JS_DOM_SCRATCH      equ (JS_RAM_BASE + 0x100000) ; splice scratch
JS_DOC_WRITE_BUF    equ (JS_RAM_BASE + 0x138000) ; 32 KB document.write buf
JS_DOC_WRITE_MAX    equ 32760
JS_EXT_SRC_BUF      equ (JS_RAM_BASE + 0x140000) ; 256 KB persistent JS src
JS_EXT_SRC_MAX      equ 0x03F800
JS_TIMER_POOL       equ (JS_RAM_BASE + 0x180000) ; 32 x 256 B timers
JS_TIMER_MAX        equ 32
JS_TIMER_SZ         equ 256
JS_EVT_POOL         equ (JS_RAM_BASE + 0x182000) ; 128 x 64 B listeners
JS_EVT_MAX          equ 128
JS_EVT_SZ           equ 64
JS_HITBOX_POOL      equ (JS_RAM_BASE + 0x184000) ; 64 x 24 B click hitboxes
JS_HITBOX_MAX       equ 64
JS_HITBOX_SZ        equ 24
JS_STORAGE_POOL     equ (JS_RAM_BASE + 0x185000) ; 64 x 256 B localStorage
JS_STORAGE_MAX      equ 64
JS_STORAGE_SZ       equ 256
JS_EVAL_STACK       equ (JS_RAM_BASE + 0x190000) ; 2048 x 16 B value stack
JS_EVAL_STACK_MAX   equ 2048
JS_STATE_BASE       equ (JS_RAM_BASE + 0x198000) ; scalar engine state
JS_DOM_NODES        equ (JS_RAM_BASE + 0x1A0000) ; 512 x 128 B DOM nodes
JS_DOM_MAX          equ 512
JS_DOM_SZ           equ 128
JS_SCRATCH_MISC     equ (JS_RAM_BASE + 0x1C0000) ; 256 KB scratch

; Tagged Value (16 bytes): +0 type(dd), +4 aux(dd), +8 payload(8 B)
JV_TYPE             equ 0
JV_AUX              equ 4
JV_DATA             equ 8
JV_HI               equ 12

JST_UNDEF           equ 0
JST_NULL            equ 1
JST_BOOL            equ 2
JST_NUM             equ 3
JST_STR             equ 4
JST_OBJ             equ 5
JST_FUNC            equ 6
JST_NATIVE          equ 7

; Object kinds
JSOK_PLAIN          equ 0
JSOK_ARRAY          equ 1
JSOK_DOM            equ 2
JSOK_STYLE          equ 3
JSOK_DOC            equ 4
JSOK_LOC            equ 5
JSOK_GLOBAL         equ 6
JSOK_CLASSLIST      equ 7
JSOK_STORAGE        equ 8
JSOK_DATE           equ 9
JSOK_HIST           equ 10
JSOK_NAV            equ 11

; Object struct offsets (64 B)
JO_KIND             equ 0
JO_HEAD_PROP        equ 4
JO_PROTO            equ 8
JO_ARR_LEN          equ 12
JO_DOM_IDX          equ 16
JO_DOM_ID_HASH      equ 20
JO_DOM_ID_STR       equ 24               ; 32 B
JO_FLAGS            equ 56
JO_EXTRA            equ 60               ; e.g. Date ms / ctrl_idx / etc.

; Property struct offsets (32 B)
JP_KEY              equ 0                ; JS_STR*
JP_NEXT             equ 4                ; prop index (-1 = end)
JP_VAL              equ 8                ; 16 B JS_VAL
JP_HASH             equ 24               ; key fnv hash
JP_FLAGS            equ 28

; Env struct offsets (16 B)
JE_PARENT           equ 0                ; -1 = root
JE_HEAD_VAR         equ 4                ; var index (-1 = empty)
JE_IS_FUNC          equ 8                ; 1 = function scope
JE_THIS_OBJ         equ 12               ; 16B? no, obj id or -1 (type in JE_FLAGS)

; Var struct offsets (32 B)
JR_NAME             equ 0                ; JS_STR*
JR_NEXT             equ 4
JR_VAL              equ 8                ; 16 B JS_VAL
JR_HASH             equ 24
JR_FLAGS            equ 28               ; bit0 = const

; Function struct offsets (128 B)
JF_BODY_PTR         equ 0
JF_BODY_LEN         equ 4
JF_PARAMS_PTR       equ 8
JF_PARAMS_LEN       equ 12
JF_ENV_ID           equ 16
JF_FLAGS            equ 20               ; bit0 = arrow expr body
JF_NAME             equ 24               ; 48 B

; String header (8 B + bytes + NUL, padded to 4 B)
JS_STR_LEN          equ 0
JS_STR_HASH         equ 4
JS_STR_DATA         equ 8

; Execution signals
JS_SIG_NONE         equ 0
JS_SIG_RETURN       equ 1
JS_SIG_BREAK        equ 2
JS_SIG_CONT         equ 3
JS_SIG_THROW        equ 4
JS_SIG_ABORT        equ 5

; Safety limits
JS_MAX_STEPS        equ 50000
JS_MAX_EXPR_DEPTH   equ 48
JS_MAX_CALL_DEPTH   equ 32

; Token types
JT_EOF              equ 0
JT_NUM              equ 1
JT_STR              equ 2
JT_IDENT            equ 3
JT_KW               equ 4
JT_PUNCT            equ 5
JT_TMPL             equ 6                ; template literal start/chunk

; Punctuation IDs (1..60)
JPUNC_LPAREN        equ 1
JPUNC_RPAREN        equ 2
JPUNC_LBRACE        equ 3
JPUNC_RBRACE        equ 4
JPUNC_LBRACK        equ 5
JPUNC_RBRACK        equ 6
JPUNC_SEMI          equ 7
JPUNC_COMMA         equ 8
JPUNC_DOT           equ 9
JPUNC_COLON         equ 10
JPUNC_QMARK         equ 11
JPUNC_PLUS          equ 12
JPUNC_MINUS         equ 13
JPUNC_STAR          equ 14
JPUNC_SLASH         equ 15
JPUNC_PCT           equ 16
JPUNC_BANG          equ 17
JPUNC_TILDE         equ 18
JPUNC_AMP           equ 19
JPUNC_PIPE          equ 20
JPUNC_CARET         equ 21
JPUNC_LT            equ 22
JPUNC_GT            equ 23
JPUNC_EQ            equ 24
JPUNC_PLUSPLUS      equ 25
JPUNC_MINUSMINUS    equ 26
JPUNC_STARSTAR      equ 27
JPUNC_EQEQ          equ 28
JPUNC_BANGEQ        equ 29
JPUNC_EQEQEQ        equ 30
JPUNC_BANGEQEQ      equ 31
JPUNC_LE            equ 32
JPUNC_GE            equ 33
JPUNC_ANDAND        equ 34
JPUNC_OROR          equ 35
JPUNC_QQ            equ 36
JPUNC_SHL           equ 37
JPUNC_SHR           equ 38
JPUNC_USHR          equ 39
JPUNC_PLUSEQ        equ 40
JPUNC_MINUSEQ       equ 41
JPUNC_STAREQ        equ 42
JPUNC_SLASHEQ       equ 43
JPUNC_PCTEQ         equ 44
JPUNC_AMPEQ         equ 45
JPUNC_PIPEEQ        equ 46
JPUNC_CARETEQ       equ 47
JPUNC_ARROW         equ 48

; Keyword IDs (1..30)
JKW_VAR             equ 1
JKW_LET             equ 2
JKW_CONST           equ 3
JKW_FUNCTION        equ 4
JKW_RETURN          equ 5
JKW_IF              equ 6
JKW_ELSE            equ 7
JKW_WHILE           equ 8
JKW_DO              equ 9
JKW_FOR             equ 10
JKW_IN              equ 11
JKW_OF              equ 12
JKW_SWITCH          equ 13
JKW_CASE            equ 14
JKW_DEFAULT         equ 15
JKW_BREAK           equ 16
JKW_CONTINUE        equ 17
JKW_TRY             equ 18
JKW_CATCH           equ 19
JKW_FINALLY         equ 20
JKW_THROW           equ 21
JKW_NEW             equ 22
JKW_THIS            equ 23
JKW_TRUE            equ 24
JKW_FALSE           equ 25
JKW_NULL            equ 26
JKW_UNDEFINED       equ 27
JKW_TYPEOF          equ 28
JKW_VOID            equ 29
JKW_DELETE          equ 30
JKW_INSTANCEOF      equ 31

; ----------------------------------------------------------------------------
; Scalar Runtime State inside JS_STATE_BASE (0x01698000)
; ----------------------------------------------------------------------------
js_str_cursor       equ (JS_STATE_BASE + 0x000)
js_obj_cnt          equ (JS_STATE_BASE + 0x004)
js_prop_cnt         equ (JS_STATE_BASE + 0x008)
js_env_cnt          equ (JS_STATE_BASE + 0x00C)
js_var_cnt          equ (JS_STATE_BASE + 0x010)
js_fn_cnt           equ (JS_STATE_BASE + 0x014)
js_ext_src_cursor   equ (JS_STATE_BASE + 0x018)
js_cur_env          equ (JS_STATE_BASE + 0x01C)
js_sp               equ (JS_STATE_BASE + 0x020)
js_steps            equ (JS_STATE_BASE + 0x024)
js_expr_depth       equ (JS_STATE_BASE + 0x028)
js_call_depth       equ (JS_STATE_BASE + 0x02C)
js_sig              equ (JS_STATE_BASE + 0x030)
js_err_flag         equ (JS_STATE_BASE + 0x034)
js_xorshift_seed    equ (JS_STATE_BASE + 0x038)
js_skip_exec        equ (JS_STATE_BASE + 0x03C)
js_lex_src          equ (JS_STATE_BASE + 0x040)
js_lex_end          equ (JS_STATE_BASE + 0x044)
js_lex_pos          equ (JS_STATE_BASE + 0x048)
js_lex_had_nl       equ (JS_STATE_BASE + 0x04C)
js_tok_type         equ (JS_STATE_BASE + 0x050)
js_tok_id           equ (JS_STATE_BASE + 0x054)
js_tok_ptr          equ (JS_STATE_BASE + 0x058)
js_tok_len          equ (JS_STATE_BASE + 0x05C)
js_tok_val_lo       equ (JS_STATE_BASE + 0x060)
js_tok_val_hi       equ (JS_STATE_BASE + 0x064)
js_tok_str_ptr      equ (JS_STATE_BASE + 0x068)
js_tok_had_nl       equ (JS_STATE_BASE + 0x06C)
js_global_obj       equ (JS_STATE_BASE + 0x070)
js_doc_obj          equ (JS_STATE_BASE + 0x074)
js_loc_obj          equ (JS_STATE_BASE + 0x078)
js_hist_obj         equ (JS_STATE_BASE + 0x07C)
js_nav_obj          equ (JS_STATE_BASE + 0x080)
js_stor_obj         equ (JS_STATE_BASE + 0x084)
js_math_obj         equ (JS_STATE_BASE + 0x088)
js_json_obj         equ (JS_STATE_BASE + 0x08C)
js_console_obj      equ (JS_STATE_BASE + 0x090)
js_date_ctor        equ (JS_STATE_BASE + 0x094)
js_array_ctor       equ (JS_STATE_BASE + 0x098)
js_obj_ctor         equ (JS_STATE_BASE + 0x09C)
js_str_ctor         equ (JS_STATE_BASE + 0x0A0)
js_num_ctor         equ (JS_STATE_BASE + 0x0A4)
js_bool_ctor        equ (JS_STATE_BASE + 0x0A8)
js_con_txt_len      equ (JS_STATE_BASE + 0x0AC)
js_con_line_cnt     equ (JS_STATE_BASE + 0x0B0)
js_doc_write_len    equ (JS_STATE_BASE + 0x0B4)
js_doc_ready        equ (JS_STATE_BASE + 0x0B8)
js_dom_node_cnt     equ (JS_STATE_BASE + 0x0BC)
js_active_timers    equ (JS_STATE_BASE + 0x0C0)
js_next_timer_id    equ (JS_STATE_BASE + 0x0C4)
js_evt_cnt          equ (JS_STATE_BASE + 0x0C8)
js_hitbox_cnt       equ (JS_STATE_BASE + 0x0CC)
js_pend_nav_kind    equ (JS_STATE_BASE + 0x0D0) ; 0=none, 1=url, 2=reload, 3=back, 4=fwd
js_json_depth       equ (JS_STATE_BASE + 0x0D4)
js_cur_this         equ (JS_STATE_BASE + 0x0E0) ; 16 B
js_last_result      equ (JS_STATE_BASE + 0x0F0) ; 16 B
js_ret_val          equ (JS_STATE_BASE + 0x100) ; 16 B
js_throw_val        equ (JS_STATE_BASE + 0x110) ; 16 B
js_tmp_val1         equ (JS_STATE_BASE + 0x120) ; 16 B
js_tmp_val2         equ (JS_STATE_BASE + 0x130) ; 16 B
js_fpu_cw_old       equ (JS_STATE_BASE + 0x140)
js_fpu_cw_tmp       equ (JS_STATE_BASE + 0x144)
js_fpu_dbl_tmp      equ (JS_STATE_BASE + 0x148) ; 8 B
js_fpu_i64_tmp      equ (JS_STATE_BASE + 0x150) ; 8 B
js_call_argc        equ (JS_STATE_BASE + 0x158)
js_call_argv        equ (JS_STATE_BASE + 0x15C) ; ptr to argv[0]
js_in_dom_write     equ (JS_STATE_BASE + 0x160)
js_obj_prop_tmp     equ (JS_STATE_BASE + 0x164)
js_for_lhs_is_var   equ (JS_STATE_BASE + 0x168)
js_err_msg          equ (JS_STATE_BASE + 0x200) ; 256 B
js_pend_nav_url     equ (JS_STATE_BASE + 0x300) ; 512 B
js_num_fmt_buf      equ (JS_STATE_BASE + 0x500) ; 64 B
js_str_tmp_buf      equ (JS_STATE_BASE + 0x540) ; 1024 B
js_tmpl_depth       equ (JS_STATE_BASE + 0x940)
js_saved_lex        equ (JS_STATE_BASE + 0x950) ; saved lexer frames (for loops/funcs)

; ----------------------------------------------------------------------------
; Initialization & Reset
; ----------------------------------------------------------------------------
js_init:
    pushad
    fninit
    mov edi, JS_RAM_BASE
    xor eax, eax
    mov ecx, (JS_RAM_END - JS_RAM_BASE) / 4
    rep stosd
    mov dword [js_xorshift_seed], 0x5A73C91D
    mov dword [js_next_timer_id], 1
    call js_reset_runtime
    popad
    ret

; Preserves JS_STORAGE_POOL (localStorage) across page navigations!
js_reset_runtime:
    pushad
    ; Zero pools before JS_STORAGE_POOL
    mov edi, JS_RAM_BASE
    xor eax, eax
    mov ecx, (JS_STORAGE_POOL - JS_RAM_BASE) / 4
    rep stosd
    ; Zero pools after JS_STORAGE_POOL
    mov edi, JS_EVAL_STACK
    mov ecx, (JS_RAM_END - JS_EVAL_STACK) / 4
    rep stosd

    mov dword [js_str_cursor], JS_STR_POOL
    mov dword [js_ext_src_cursor], JS_EXT_SRC_BUF
    mov dword [js_next_timer_id], 1
    mov dword [js_cur_env], -1
    mov dword [js_sp], 0
    mov dword [js_steps], 0
    mov dword [js_expr_depth], 0
    mov dword [js_call_depth], 0
    mov dword [js_sig], JS_SIG_NONE
    mov dword [js_err_flag], 0
    mov dword [js_skip_exec], 0
    mov dword [js_doc_write_len], 0
    mov dword [js_doc_ready], 0
    mov dword [js_pend_nav_kind], 0
    mov dword [js_dom_node_cnt], 0
    mov dword [js_active_timers], 0
    mov dword [js_evt_cnt], 0
    mov dword [js_hitbox_cnt], 0
    mov dword [js_con_txt_len], 0
    mov dword [js_con_line_cnt], 0
    mov byte [js_err_msg], 0
    mov dword [js_last_result + JV_TYPE], JST_UNDEF
    mov dword [js_cur_this + JV_TYPE], JST_UNDEF
    cmp dword [js_xorshift_seed], 0
    jne .seed_ok
    mov dword [js_xorshift_seed], 0x5A73C91D
.seed_ok:
    ; Env 0 = global scope (is_func=1, parent=-1)
    mov eax, -1
    mov ebx, 1
    call js_env_push
    mov [js_cur_env], eax

    ; Create window/global object (obj 0)
    mov eax, JSOK_GLOBAL
    call js_obj_new
    mov [js_global_obj], eax
    mov [js_cur_this + JV_DATA], eax
    mov dword [js_cur_this + JV_TYPE], JST_OBJ
    mov [JS_ENV_POOL + JE_THIS_OBJ], eax

    ; Register global aliases: window, self, globalThis
    mov esi, str_js_window
    mov ebx, [js_global_obj]
    call js_global_set_obj
    mov esi, str_js_self
    call js_global_set_obj
    mov esi, str_js_globalthis
    call js_global_set_obj

    ; Built-in namespace objects
    mov eax, JSOK_PLAIN
    call js_obj_new
    mov [js_console_obj], eax
    mov ebx, eax
    mov esi, str_js_console
    call js_global_set_obj
    call js_register_console_builtins

    mov eax, JSOK_PLAIN
    call js_obj_new
    mov [js_math_obj], eax
    mov ebx, eax
    mov esi, str_js_math
    call js_global_set_obj
    call js_register_math_builtins

    mov eax, JSOK_PLAIN
    call js_obj_new
    mov [js_json_obj], eax
    mov ebx, eax
    mov esi, str_js_json
    call js_global_set_obj
    mov eax, [js_json_obj]
    mov esi, str_js_parse
    mov edx, jsn_json_parse
    call js_obj_set_native
    mov esi, str_js_stringify
    mov edx, jsn_json_stringify
    call js_obj_set_native

    call js_register_global_builtins
    call js_dom_init_globals
    popad
    ret

js_global_set_obj:
    ; ESI = name (NUL-term), EBX = obj_id
    pushad
    mov eax, [js_global_obj]
    push ebx
    call js_str_new_z
    mov ecx, eax                        ; key JS_STR*
    pop ebx
    mov dword [js_tmp_val1 + JV_TYPE], JST_OBJ
    mov dword [js_tmp_val1 + JV_AUX], 0
    mov [js_tmp_val1 + JV_DATA], ebx
    mov dword [js_tmp_val1 + JV_HI], 0
    mov edx, js_tmp_val1
    mov eax, [js_global_obj]
    call js_obj_set
    ; Also bind in global env 0
    mov eax, 0
    mov edx, js_tmp_val1
    xor ebx, ebx
    call js_var_decl_str
    popad
    ret

js_obj_set_native:
    ; EAX = obj_id, ESI = name, EDX = native handler addr
    pushad
    push eax
    push edx
    call js_str_new_z
    mov ecx, eax
    pop edx
    pop eax
    mov dword [js_tmp_val1 + JV_TYPE], JST_NATIVE
    mov dword [js_tmp_val1 + JV_AUX], 0
    mov [js_tmp_val1 + JV_DATA], edx
    mov dword [js_tmp_val1 + JV_HI], 0
    mov edx, js_tmp_val1
    call js_obj_set
    popad
    ret

js_global_set_native:
    ; ESI = name, EDX = handler
    pushad
    push edx
    call js_str_new_z
    mov ecx, eax
    pop edx
    mov dword [js_tmp_val1 + JV_TYPE], JST_NATIVE
    mov dword [js_tmp_val1 + JV_AUX], 0
    mov [js_tmp_val1 + JV_DATA], edx
    mov dword [js_tmp_val1 + JV_HI], 0
    mov eax, [js_global_obj]
    mov edx, js_tmp_val1
    call js_obj_set
    mov eax, 0
    mov edx, js_tmp_val1
    xor ebx, ebx
    call js_var_decl_str
    popad
    ret

js_register_console_builtins:
    pushad
    mov eax, [js_console_obj]
    mov esi, str_js_log
    mov edx, jsn_console_log
    call js_obj_set_native
    mov esi, str_js_warn
    mov edx, jsn_console_warn
    call js_obj_set_native
    mov esi, str_js_error
    mov edx, jsn_console_error
    call js_obj_set_native
    mov esi, str_js_info
    mov edx, jsn_console_log
    call js_obj_set_native
    mov esi, str_js_clear
    mov edx, jsn_console_clear
    call js_obj_set_native
    popad
    ret

js_register_math_builtins:
    pushad
    mov eax, [js_math_obj]
    ; Constants
    mov esi, str_js_pi
    mov ebx, js_const_pi
    call js_obj_set_dbl_ptr
    mov esi, str_js_e
    mov ebx, js_const_e
    call js_obj_set_dbl_ptr
    mov esi, str_js_sqrt2
    mov ebx, js_const_sqrt2
    call js_obj_set_dbl_ptr
    mov esi, str_js_ln2
    mov ebx, js_const_ln2
    call js_obj_set_dbl_ptr
    ; Methods
    mov esi, str_js_abs
    mov edx, jsn_math_abs
    call js_obj_set_native
    mov esi, str_js_floor
    mov edx, jsn_math_floor
    call js_obj_set_native
    mov esi, str_js_ceil
    mov edx, jsn_math_ceil
    call js_obj_set_native
    mov esi, str_js_round
    mov edx, jsn_math_round
    call js_obj_set_native
    mov esi, str_js_trunc
    mov edx, jsn_math_trunc
    call js_obj_set_native
    mov esi, str_js_sqrt
    mov edx, jsn_math_sqrt
    call js_obj_set_native
    mov esi, str_js_pow
    mov edx, jsn_math_pow
    call js_obj_set_native
    mov esi, str_js_min
    mov edx, jsn_math_min
    call js_obj_set_native
    mov esi, str_js_max
    mov edx, jsn_math_max
    call js_obj_set_native
    mov esi, str_js_sin
    mov edx, jsn_math_sin
    call js_obj_set_native
    mov esi, str_js_cos
    mov edx, jsn_math_cos
    call js_obj_set_native
    mov esi, str_js_tan
    mov edx, jsn_math_tan
    call js_obj_set_native
    mov esi, str_js_random
    mov edx, jsn_math_random
    call js_obj_set_native
    mov esi, str_js_sign
    mov edx, jsn_math_sign
    call js_obj_set_native
    popad
    ret

js_obj_set_dbl_ptr:
    ; EAX = obj_id, ESI = key, EBX = ptr to qword double
    pushad
    push eax
    push ebx
    call js_str_new_z
    mov ecx, eax
    pop ebx
    pop eax
    mov dword [js_tmp_val1 + JV_TYPE], JST_NUM
    mov dword [js_tmp_val1 + JV_AUX], 0
    mov edx, [ebx]
    mov [js_tmp_val1 + JV_DATA], edx
    mov edx, [ebx + 4]
    mov [js_tmp_val1 + JV_HI], edx
    mov edx, js_tmp_val1
    call js_obj_set
    popad
    ret

js_register_global_builtins:
    pushad
    mov esi, str_js_parseint
    mov edx, jsn_parse_int
    call js_global_set_native
    mov esi, str_js_parsefloat
    mov edx, jsn_parse_float
    call js_global_set_native
    mov esi, str_js_isnan
    mov edx, jsn_is_nan
    call js_global_set_native
    mov esi, str_js_isfinite
    mov edx, jsn_is_finite
    call js_global_set_native
    mov esi, str_js_number
    mov edx, jsn_number
    call js_global_set_native
    mov esi, str_js_string
    mov edx, jsn_string
    call js_global_set_native
    mov esi, str_js_boolean
    mov edx, jsn_boolean
    call js_global_set_native
    mov esi, str_js_eval
    mov edx, jsn_eval
    call js_global_set_native
    mov esi, str_js_encuri
    mov edx, jsn_encode_uri
    call js_global_set_native
    mov esi, str_js_decuri
    mov edx, jsn_decode_uri
    call js_global_set_native

    ; Array object with isArray
    mov eax, JSOK_PLAIN
    call js_obj_new
    mov [js_array_ctor], eax
    mov esi, str_js_isarray
    mov edx, jsn_array_isarray
    call js_obj_set_native
    mov ebx, [js_array_ctor]
    mov esi, str_js_array
    call js_global_set_obj

    ; Object object with keys / values / assign
    mov eax, JSOK_PLAIN
    call js_obj_new
    mov [js_obj_ctor], eax
    mov esi, str_js_keys
    mov edx, jsn_obj_keys
    call js_obj_set_native
    mov esi, str_js_values
    mov edx, jsn_obj_values
    call js_obj_set_native
    mov esi, str_js_assign
    mov edx, jsn_obj_assign
    call js_obj_set_native
    mov ebx, [js_obj_ctor]
    mov esi, str_js_object
    call js_global_set_obj

    ; String.fromCharCode
    mov eax, JSOK_PLAIN
    call js_obj_new
    mov [js_str_ctor], eax
    mov esi, str_js_fromcharcode
    mov edx, jsn_str_fromcharcode
    call js_obj_set_native

    ; Date object with now()
    mov eax, JSOK_PLAIN
    call js_obj_new
    mov [js_date_ctor], eax
    mov esi, str_js_now
    mov edx, jsn_date_now
    call js_obj_set_native
    mov ebx, [js_date_ctor]
    mov esi, str_js_date
    call js_global_set_obj

    ; NaN / Infinity globals
    mov esi, str_js_nan
    mov ebx, js_const_nan
    mov eax, [js_global_obj]
    call js_obj_set_dbl_ptr
    push eax
    mov eax, 0
    mov esi, str_js_nan
    call js_str_new_z
    mov ecx, eax
    mov eax, 0
    mov edx, js_tmp_val1
    xor ebx, ebx
    call js_var_decl_str
    pop eax

    mov esi, str_js_inf
    mov ebx, js_const_inf
    mov eax, [js_global_obj]
    call js_obj_set_dbl_ptr
    mov esi, str_js_inf
    call js_str_new_z
    mov ecx, eax
    mov eax, 0
    mov edx, js_tmp_val1
    xor ebx, ebx
    call js_var_decl_str
    popad
    ret

; ----------------------------------------------------------------------------
; Console Output Buffer (JS_CONSOLE_BUF)
; ----------------------------------------------------------------------------
js_console_clear:
    mov dword [js_con_txt_len], 0
    mov dword [js_con_line_cnt], 0
    mov byte [JS_CONSOLE_BUF], 0
    ret

; js_console_log_buf: ESI = text, ECX = len, AL = level (0=log,1=warn,2=err,3=info/cmd)
js_console_log_buf:
    pushad
    mov bl, al
    cmp dword [js_con_line_cnt], JS_CONSOLE_MAX_LN
    jb .idx_ok
    ; Wrap/clear half when full
    call js_console_clear
.idx_ok:
    mov eax, [js_con_txt_len]
    lea edx, [eax + ecx + 2]
    cmp edx, JS_CONSOLE_TXT_SZ
    jbe .fit
    call js_console_clear
    xor eax, eax
    cmp ecx, JS_CONSOLE_TXT_SZ - 4
    jbe .fit
    mov ecx, JS_CONSOLE_TXT_SZ - 4
.fit:
    mov edx, [js_con_line_cnt]
    mov [JS_CONSOLE_IDX + edx*8 + 0], eax
    movzx edi, bl
    mov [JS_CONSOLE_IDX + edx*8 + 4], edi
    inc dword [js_con_line_cnt]
    lea edi, [JS_CONSOLE_BUF + eax]
    rep movsb
    mov byte [edi], 0
    inc edi
    sub edi, JS_CONSOLE_BUF
    mov [js_con_txt_len], edi
    popad
    ret

js_console_log_z:
    ; ESI = NUL-term, AL = level
    pushad
    push eax
    call str_len
    mov ecx, eax
    pop eax
    call js_console_log_buf
    popad
    ret

; ----------------------------------------------------------------------------
; FNV-1a Hash & Immutable String Pool
; ----------------------------------------------------------------------------
js_hash_bytes:
    ; ESI = ptr, ECX = len -> EAX = hash
    push ebx
    push ecx
    push esi
    mov eax, 0x811C9DC5
.l:
    test ecx, ecx
    jz .d
    movzx ebx, byte [esi]
    xor eax, ebx
    imul eax, 0x01000193
    inc esi
    dec ecx
    jmp .l
.d:
    pop esi
    pop ecx
    pop ebx
    ret

; js_str_new: ESI = bytes, ECX = len -> EAX = JS_STR*
js_str_new:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    ; Cap single string at 4096 bytes
    cmp ecx, 4096
    jbe .len_ok
    mov ecx, 4096
.len_ok:
    mov eax, [js_str_cursor]
    lea edx, [eax + ecx + 12]
    and edx, ~3
    cmp edx, JS_STR_POOL + JS_STR_POOL_SZ
    jbe .alloc
    ; Pool full: return empty string at start
    mov eax, JS_STR_POOL
    mov dword [eax + JS_STR_LEN], 0
    mov dword [eax + JS_STR_HASH], 0x811C9DC5
    mov byte [eax + JS_STR_DATA], 0
    jmp .done
.alloc:
    mov [js_str_cursor], edx
    mov [eax + JS_STR_LEN], ecx
    push eax
    call js_hash_bytes
    mov ebx, eax
    pop eax
    mov [eax + JS_STR_HASH], ebx
    lea edi, [eax + JS_STR_DATA]
    rep movsb
    mov byte [edi], 0
.done:
    pop edi
    pop esi
    pop edx
    pop ecx
    pop ebx
    ret

js_str_new_z:
    ; ESI = NUL-term -> EAX = JS_STR*
    push ecx
    call str_len
    mov ecx, eax
    call js_str_new
    pop ecx
    ret

js_str_concat:
    ; EAX = JS_STR* a, EBX = JS_STR* b -> EAX = JS_STR*
    push ecx
    push edx
    push esi
    push edi
    mov ecx, [eax + JS_STR_LEN]
    mov edx, [ebx + JS_STR_LEN]
    add ecx, edx
    cmp ecx, 4096
    jbe .ok
    mov ecx, 4096
.ok:
    push eax
    mov eax, [js_str_cursor]
    lea edi, [eax + ecx + 12]
    and edi, ~3
    cmp edi, JS_STR_POOL + JS_STR_POOL_SZ
    jbe .alloc
    pop eax
    jmp .done
.alloc:
    mov [js_str_cursor], edi
    pop esi                             ; a
    mov edx, eax                        ; new str*
    push ecx
    lea edi, [edx + JS_STR_DATA]
    mov ecx, [esi + JS_STR_LEN]
    cmp ecx, 4096
    jbe .ca
    mov ecx, 4096
.ca:
    push ecx
    add esi, JS_STR_DATA
    rep movsb
    pop eax                             ; a_copied
    mov ecx, [ebx + JS_STR_LEN]
    mov esi, 4096
    sub esi, eax
    cmp ecx, esi
    jbe .cb
    mov ecx, esi
.cb:
    lea esi, [ebx + JS_STR_DATA]
    rep movsb
    mov byte [edi], 0
    pop ecx
    mov [edx + JS_STR_LEN], ecx
    lea esi, [edx + JS_STR_DATA]
    call js_hash_bytes
    mov [edx + JS_STR_HASH], eax
    mov eax, edx
.done:
    pop edi
    pop esi
    pop edx
    pop ecx
    ret

js_str_eq:
    ; EAX = JS_STR* a, EBX = JS_STR* b -> CF=1 if equal
    cmp eax, ebx
    je .yes
    push ecx
    push esi
    push edi
    mov ecx, [eax + JS_STR_LEN]
    cmp ecx, [ebx + JS_STR_LEN]
    jne .no
    mov ecx, [eax + JS_STR_HASH]
    cmp ecx, [ebx + JS_STR_HASH]
    jne .no
    mov ecx, [eax + JS_STR_LEN]
    lea esi, [eax + JS_STR_DATA]
    lea edi, [ebx + JS_STR_DATA]
    repe cmpsb
    jne .no
    pop edi
    pop esi
    pop ecx
.yes:
    stc
    ret
.no:
    pop edi
    pop esi
    pop ecx
    clc
    ret

; ----------------------------------------------------------------------------
; Value Copy & Type Coercion Helpers
; ----------------------------------------------------------------------------
js_val_copy:
    ; ESI = src JS_VAL*, EDI = dst JS_VAL*
    push eax
    mov eax, [esi + 0]
    mov [edi + 0], eax
    mov eax, [esi + 4]
    mov [edi + 4], eax
    mov eax, [esi + 8]
    mov [edi + 8], eax
    mov eax, [esi + 12]
    mov [edi + 12], eax
    pop eax
    ret

js_push_val:
    ; ESI = JS_VAL*
    push eax
    push edi
    mov eax, [js_sp]
    cmp eax, JS_EVAL_STACK_MAX
    jae .ovf
    shl eax, 4
    lea edi, [JS_EVAL_STACK + eax]
    call js_val_copy
    inc dword [js_sp]
    pop edi
    pop eax
    ret
.ovf:
    pop edi
    pop eax
    mov esi, str_js_err_stk
    call js_throw_str_z
    ret

js_pop_val:
    ; EDI = dst JS_VAL*
    push eax
    push esi
    mov eax, [js_sp]
    test eax, eax
    jz .und
    dec eax
    mov [js_sp], eax
    shl eax, 4
    lea esi, [JS_EVAL_STACK + eax]
    call js_val_copy
    pop esi
    pop eax
    ret
.und:
    mov dword [edi + JV_TYPE], JST_UNDEF
    mov dword [edi + JV_AUX], 0
    mov dword [edi + JV_DATA], 0
    mov dword [edi + JV_HI], 0
    pop esi
    pop eax
    ret

js_val_to_bool:
    ; ESI = JS_VAL* -> AL = 0 or 1
    push ebx
    mov eax, [esi + JV_TYPE]
    cmp eax, JST_UNDEF
    je .f
    cmp eax, JST_NULL
    je .f
    cmp eax, JST_BOOL
    jne .ck_num
    mov eax, [esi + JV_DATA]
    test eax, eax
    jz .f
    jmp .t
.ck_num:
    cmp eax, JST_NUM
    jne .ck_str
    ; false if 0, -0, or NaN
    fld qword [esi + JV_DATA]
    fldz
    fucomip st1
    fstp st0
    jp .f
    je .f
    jmp .t
.ck_str:
    cmp eax, JST_STR
    jne .t                              ; obj, func, native are truthy
    mov ebx, [esi + JV_DATA]
    cmp dword [ebx + JS_STR_LEN], 0
    je .f
.t:
    mov al, 1
    pop ebx
    ret
.f:
    xor al, al
    pop ebx
    ret

; NaN-safe double compare: st0 vs st1 -> CF/ZF/PF via fucomip; cleans both!
; js_val_to_num: ESI = JS_VAL*, leaves IEEE-754 double in ST(0)
js_val_to_num:
    push eax
    push ebx
    mov eax, [esi + JV_TYPE]
    cmp eax, JST_NUM
    jne .n_bool
    fld qword [esi + JV_DATA]
    jmp .d
.n_bool:
    cmp eax, JST_BOOL
    jne .n_null
    cmp dword [esi + JV_DATA], 0
    je .zero
    fld1
    jmp .d
.n_null:
    cmp eax, JST_NULL
    je .zero
    cmp eax, JST_STR
    jne .nan
    push esi
    mov esi, [esi + JV_DATA]
    add esi, JS_STR_DATA
    call js_str_to_num
    pop esi
    jmp .d
.zero:
    fldz
    jmp .d
.nan:
    fld qword [js_const_nan]
.d:
    pop ebx
    pop eax
    ret

js_val_to_int32:
    ; ESI = JS_VAL* -> EAX = signed 32-bit int (NaN/Inf -> 0)
    call js_val_to_num
    sub esp, 8
    fst qword [esp]
    ; Check NaN / Inf: exp == 0x7FF
    mov eax, [esp + 4]
    and eax, 0x7FF00000
    cmp eax, 0x7FF00000
    je .zero
    ; Truncate toward zero using CW
    fstcw [js_fpu_cw_old]
    mov ax, [js_fpu_cw_old]
    or ax, 0x0C00
    mov [js_fpu_cw_tmp], ax
    fldcw [js_fpu_cw_tmp]
    fistp qword [js_fpu_i64_tmp]
    fldcw [js_fpu_cw_old]
    add esp, 8
    mov eax, [js_fpu_i64_tmp]
    ret
.zero:
    fstp st0
    add esp, 8
    xor eax, eax
    ret

; x87 rounding helper: BL = RC bits (0x04=floor, 0x08=ceil, 0x0C=trunc)
js_fpu_round_mode:
    fstcw [js_fpu_cw_old]
    mov ax, [js_fpu_cw_old]
    and ax, 0xF3FF
    movzx dx, bl
    shl dx, 8
    or ax, dx
    mov [js_fpu_cw_tmp], ax
    fldcw [js_fpu_cw_tmp]
    frndint
    fldcw [js_fpu_cw_old]
    ret

; js_str_to_num: ESI = NUL-term string -> ST(0) double (NaN if invalid)
js_str_to_num:
    pushad
    ; Skip whitespace
.ws:
    mov al, [esi]
    cmp al, ' '
    je .wsa
    cmp al, 9
    je .wsa
    cmp al, 10
    je .wsa
    cmp al, 13
    jne .chk_empty
.wsa: inc esi
    jmp .ws
.chk_empty:
    test al, al
    jz .ret_zero
    ; Optional sign
    mov ch, 0                           ; neg flag
    cmp al, '-'
    jne .ck_p
    mov ch, 1
    inc esi
    jmp .ck_hex
.ck_p:
    cmp al, '+'
    jne .ck_hex
    inc esi
.ck_hex:
    cmp byte [esi], '0'
    jne .dec
    mov al, [esi + 1]
    cmp al, 'x'
    je .hex
    cmp al, 'X'
    je .hex
    jmp .dec
.hex:
    add esi, 2
    fldz
    xor ebx, ebx
.hl:
    mov al, [esi]
    call js_hex_nib
    jnc .hd
    fimul dword [js_i_16]
    mov [js_fpu_i64_tmp], eax
    fiadd dword [js_fpu_i64_tmp]
    inc ebx
    inc esi
    jmp .hl
.hd:
    test ebx, ebx
    jz .pop_nan
    jmp .apply_sign

.dec:
    ; Check "Infinity"
    mov edi, str_js_inf
    call web_str_prefix_ci
    jnc .dec_num
    fld qword [js_const_inf]
    jmp .apply_sign
.dec_num:
    fldz
    xor ebx, ebx                        ; digit count
.il:
    mov al, [esi]
    cmp al, '0'
    jb .frac
    cmp al, '9'
    ja .frac
    fimul dword [js_i_10]
    sub al, '0'
    movzx eax, al
    mov [js_fpu_i64_tmp], eax
    fiadd dword [js_fpu_i64_tmp]
    inc ebx
    inc esi
    jmp .il
.frac:
    cmp byte [esi], '.'
    jne .exp
    inc esi
    fld1                                ; divisor
.fl:
    mov al, [esi]
    cmp al, '0'
    jb .fl_done
    cmp al, '9'
    ja .fl_done
    fimul dword [js_i_10]               ; div *= 10
    sub al, '0'
    movzx eax, al
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    fdiv st0, st1
    faddp st2, st0
    inc ebx
    inc esi
    jmp .fl
.fl_done:
    fstp st0                            ; pop divisor
.exp:
    test ebx, ebx
    jz .pop_nan
    mov al, [esi]
    cmp al, 'e'
    je .do_exp
    cmp al, 'E'
    jne .apply_sign
.do_exp:
    inc esi
    mov cl, 0
    cmp byte [esi], '-'
    jne .ep
    mov cl, 1
    inc esi
    jmp .ed
.ep:
    cmp byte [esi], '+'
    jne .ed
    inc esi
.ed:
    xor edx, edx
.edl:
    mov al, [esi]
    cmp al, '0'
    jb .ed_go
    cmp al, '9'
    ja .ed_go
    imul edx, 10
    sub al, '0'
    movzx eax, al
    add edx, eax
    inc esi
    cmp edx, 300
    jbe .edl
.ed_go:
    fld qword [js_const_10]
.emul:
    test edx, edx
    jz .emul_d
    test cl, cl
    jz .epos
    fdiv st1, st0
    jmp .enx
.epos:
    fmul st1, st0
.enx:
    dec edx
    jmp .emul
.emul_d:
    fstp st0
.apply_sign:
    test ch, ch
    jz .out
    fchs
.out:
    popad
    ret
.ret_zero:
    fldz
    popad
    ret
.pop_nan:
    fstp st0
    fld qword [js_const_nan]
    popad
    ret

js_hex_nib:
    cmp al, '0'
    jb .no
    cmp al, '9'
    jbe .d
    cmp al, 'A'
    jb .no
    cmp al, 'F'
    jbe .u
    cmp al, 'a'
    jb .no
    cmp al, 'f'
    jbe .l
.no: clc
    ret
.d: sub al, '0'
    movzx eax, al
    stc
    ret
.u: sub al, 'A' - 10
    movzx eax, al
    stc
    ret
.l: sub al, 'a' - 10
    movzx eax, al
    stc
    ret

; js_num_to_str: ST(0) double (consumed!) -> EAX = JS_STR*
js_num_to_str:
    pushad
    fstp qword [js_fpu_dbl_tmp]
    mov eax, [js_fpu_dbl_tmp + 4]
    mov edx, eax
    and edx, 0x7FF00000
    cmp edx, 0x7FF00000
    jne .finite
    ; NaN vs Infinity
    mov edx, eax
    and edx, 0x000FFFFF
    or edx, [js_fpu_dbl_tmp]
    jz .is_inf
    mov esi, str_js_nan
    call js_str_new_z
    mov [esp + 28], eax
    popad
    ret
.is_inf:
    mov esi, str_js_inf
    test eax, 0x80000000
    jz .inf_s
    mov esi, str_js_ninf
.inf_s:
    call js_str_new_z
    mov [esp + 28], eax
    popad
    ret
.finite:
    mov edi, js_num_fmt_buf
    fld qword [js_fpu_dbl_tmp]
    ftst
    fstsw ax
    sahf
    jne .nonzero
    fstp st0
    mov word [edi], '0'
    jmp .emit
.nonzero:
    ; Sign
    test dword [js_fpu_dbl_tmp + 4], 0x80000000
    jz .pos
    mov byte [edi], '-'
    inc edi
    fchs
.pos:
    ; Check if very large (> 2e9): use integer-ish scientific or 64-bit
    fld dword [js_f32_2e9]
    fucomip st1
    ja .normal_range
    ; Large number: integer part via 64-bit trunc
    fistp qword [js_fpu_i64_tmp]
    mov eax, [js_fpu_i64_tmp]
    mov edx, [js_fpu_i64_tmp + 4]
    test edx, edx
    jz .fmt_u32
    ; Simple fallback: divide by 1e9
    push edi
    mov esi, str_js_big
    call str_len
    pop edi
    mov esi, str_js_big
    call copy_z_adv
    jmp .emit
.normal_range:
    ; Integer part (trunc)
    fstcw [js_fpu_cw_old]
    mov ax, [js_fpu_cw_old]
    or ax, 0x0C00
    mov [js_fpu_cw_tmp], ax
    fldcw [js_fpu_cw_tmp]
    fld st0
    frndint
    fldcw [js_fpu_cw_old]
    fist dword [js_fpu_i64_tmp]
    fsubp st1, st0                      ; ST(0) = fractional part
    push edi
    mov eax, [js_fpu_i64_tmp]
    call fmt_dec
    mov esi, edi
    call str_len
    pop edi
    add edi, eax
    ; Fractional part: multiply by 1,000,000 and round
    fimul dword [js_i_1000000]
    fistp dword [js_fpu_i64_tmp]
    mov eax, [js_fpu_i64_tmp]
    test eax, eax
    jz .emit
    cmp eax, 1000000
    jb .frac_ok
    ; Carry into integer part (re-format with int+1)
    mov eax, [js_fpu_dbl_tmp + 4]
    fld qword [js_fpu_dbl_tmp]
    fabs
    fld1
    faddp st1, st0
    fldcw [js_fpu_cw_tmp]
    fistp dword [js_fpu_i64_tmp]
    fldcw [js_fpu_cw_old]
    mov edi, js_num_fmt_buf
    test eax, 0x80000000
    jz .cc_p
    mov byte [edi], '-'
    inc edi
.cc_p:
    mov eax, [js_fpu_i64_tmp]
    call fmt_dec
    jmp .emit
.frac_ok:
    mov byte [edi], '.'
    inc edi
    ; Format 6 digits zero-padded
    mov ecx, 6
    mov ebx, 100000
.fd:
    xor edx, edx
    div ebx
    add al, '0'
    mov [edi], al
    inc edi
    mov eax, edx
    push eax
    mov eax, ebx
    xor edx, edx
    mov ebx, 10
    div ebx
    mov ebx, eax
    pop eax
    dec ecx
    jnz .fd
    ; Trim trailing '0's
.trim0:
    cmp byte [edi - 1], '0'
    jne .trim_dot
    dec edi
    jmp .trim0
.trim_dot:
    cmp byte [edi - 1], '.'
    jne .term
    dec edi
.term:
    mov byte [edi], 0
    jmp .emit
.fmt_u32:
    call fmt_dec
.emit:
    mov esi, js_num_fmt_buf
    call js_str_new_z
    mov [esp + 28], eax
    popad
    ret

; js_val_to_str: ESI = JS_VAL* -> EAX = JS_STR*
js_val_to_str:
    push ebx
    push ecx
    push esi
    mov eax, [esi + JV_TYPE]
    cmp eax, JST_STR
    jne .v_num
    mov eax, [esi + JV_DATA]
    jmp .d
.v_num:
    cmp eax, JST_NUM
    jne .v_bool
    fld qword [esi + JV_DATA]
    call js_num_to_str
    jmp .d
.v_bool:
    cmp eax, JST_BOOL
    jne .v_null
    mov esi, str_js_false
    cmp dword [esi + JV_DATA], 0
    je .bs
    mov esi, str_js_true
.bs:
    ; wait: esi was overwritten above! fix cleanly:
    pop esi
    push esi
    mov eax, [esi + JV_DATA]
    mov esi, str_js_false
    test eax, eax
    jz .bs2
    mov esi, str_js_true
.bs2:
    call js_str_new_z
    jmp .d
.v_null:
    cmp eax, JST_NULL
    jne .v_undef
    mov esi, str_js_null
    call js_str_new_z
    jmp .d
.v_undef:
    cmp eax, JST_UNDEF
    jne .v_obj
    mov esi, str_js_undef
    call js_str_new_z
    jmp .d
.v_obj:
    cmp eax, JST_OBJ
    jne .v_fn
    mov ebx, [esi + JV_DATA]
    imul ecx, ebx, JS_OBJ_SZ
    add ecx, JS_OBJ_POOL
    cmp dword [ecx + JO_KIND], JSOK_ARRAY
    jne .v_obj_p
    ; Array -> join(",")
    push edx
    mov eax, ebx
    mov esi, str_js_comma
    call js_str_new_z
    mov ebx, eax
    pop edx
    call js_array_join_str
    jmp .d
.v_obj_p:
    mov esi, str_js_obj_str
    call js_str_new_z
    jmp .d
.v_fn:
    mov esi, str_js_fn_str
    call js_str_new_z
.d:
    pop esi
    pop ecx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; Object, Property, Environment & Variable Store
; ----------------------------------------------------------------------------
js_obj_new:
    ; EAX = JSOK_* kind -> EAX = obj_id
    push ebx
    push edi
    mov ebx, [js_obj_cnt]
    cmp ebx, JS_OBJ_MAX
    jb .ok
    xor eax, eax
    pop edi
    pop ebx
    ret
.ok:
    inc dword [js_obj_cnt]
    imul edi, ebx, JS_OBJ_SZ
    add edi, JS_OBJ_POOL
    mov [edi + JO_KIND], eax
    mov dword [edi + JO_HEAD_PROP], -1
    mov dword [edi + JO_PROTO], -1
    mov dword [edi + JO_ARR_LEN], 0
    mov dword [edi + JO_DOM_IDX], -1
    mov dword [edi + JO_DOM_ID_HASH], 0
    mov byte [edi + JO_DOM_ID_STR], 0
    mov dword [edi + JO_FLAGS], 0
    mov dword [edi + JO_EXTRA], 0
    mov eax, ebx
    pop edi
    pop ebx
    ret

; js_obj_get: EAX = obj_id, ECX = key JS_STR*, EDI = out JS_VAL* -> CF=1 if found
js_obj_get:
    pushad
    mov ebx, eax
    ; Check dynamic DOM/Global/Array properties first
    imul esi, ebx, JS_OBJ_SZ
    add esi, JS_OBJ_POOL
    mov edx, [esi + JO_KIND]
    cmp edx, JSOK_ARRAY
    jne .chk_dom
    ; "length"?
    push esi
    lea esi, [ecx + JS_STR_DATA]
    push edi
    mov edi, str_js_length
    call web_str_eq_ci
    pop edi
    pop esi
    jnc .walk
    fild dword [esi + JO_ARR_LEN]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    mov dword [edi + JV_AUX], 0
    popad
    stc
    ret
.chk_dom:
    cmp edx, JSOK_DOM
    je .do_dom
    cmp edx, JSOK_STYLE
    je .do_dom
    cmp edx, JSOK_DOC
    je .do_dom
    cmp edx, JSOK_LOC
    je .do_dom
    cmp edx, JSOK_HIST
    je .do_dom
    cmp edx, JSOK_NAV
    je .do_dom
    cmp edx, JSOK_CLASSLIST
    je .do_dom
    cmp edx, JSOK_STORAGE
    je .do_dom
    cmp edx, JSOK_GLOBAL
    je .do_dom
    cmp edx, JSOK_DATE
    je .do_dom
    jmp .walk
.do_dom:
    mov eax, ebx
    call js_dom_obj_get
    jnc .walk
    popad
    stc
    ret
.walk:
    ; Walk property linked list (+ proto chain)
    xor edx, edx                        ; depth guard
.proto_l:
    cmp ebx, -1
    je .not_found
    cmp ebx, JS_OBJ_MAX
    jae .not_found
    cmp edx, 8
    jae .not_found
    inc edx
    imul esi, ebx, JS_OBJ_SZ
    add esi, JS_OBJ_POOL
    push esi
    mov esi, [esi + JO_HEAD_PROP]
.prop_l:
    cmp esi, -1
    je .next_proto
    imul eax, esi, JS_PROP_SZ
    add eax, JS_PROP_POOL
    push ebx
    mov ebx, [eax + JP_HASH]
    cmp ebx, [ecx + JS_STR_HASH]
    pop ebx
    jne .pnx
    push eax
    push ebx
    mov eax, [eax + JP_KEY]
    mov ebx, ecx
    call js_str_eq
    pop ebx
    pop eax
    jnc .pnx
    lea esi, [eax + JP_VAL]
    call js_val_copy
    pop esi
    popad
    stc
    ret
.pnx:
    mov esi, [eax + JP_NEXT]
    jmp .prop_l
.next_proto:
    pop esi
    mov ebx, [esi + JO_PROTO]
    jmp .proto_l
.not_found:
    mov dword [edi + JV_TYPE], JST_UNDEF
    mov dword [edi + JV_AUX], 0
    mov dword [edi + JV_DATA], 0
    mov dword [edi + JV_HI], 0
    popad
    clc
    ret

; js_obj_set: EAX = obj_id, ECX = key JS_STR*, EDX = JS_VAL*
js_obj_set:
    pushad
    mov ebx, eax
    cmp ebx, JS_OBJ_MAX
    jae .done
    imul esi, ebx, JS_OBJ_SZ
    add esi, JS_OBJ_POOL
    mov eax, [esi + JO_KIND]
    cmp eax, JSOK_DOM
    je .try_dom
    cmp eax, JSOK_STYLE
    je .try_dom
    cmp eax, JSOK_DOC
    je .try_dom
    cmp eax, JSOK_LOC
    je .try_dom
    cmp eax, JSOK_GLOBAL
    je .try_dom
    jmp .store
.try_dom:
    mov eax, ebx
    call js_dom_obj_set
    jc .done
.store:
    ; Update arr_len if JSOK_ARRAY and key is non-negative integer
    imul esi, ebx, JS_OBJ_SZ
    add esi, JS_OBJ_POOL
    cmp dword [esi + JO_KIND], JSOK_ARRAY
    jne .find_prop
    push esi
    lea esi, [ecx + JS_STR_DATA]
    call js_parse_arr_idx
    pop esi
    jnc .find_prop
    inc eax
    cmp eax, [esi + JO_ARR_LEN]
    jbe .find_prop
    mov [esi + JO_ARR_LEN], eax
.find_prop:
    mov edi, [esi + JO_HEAD_PROP]
.fl:
    cmp edi, -1
    je .add_new
    imul eax, edi, JS_PROP_SZ
    add eax, JS_PROP_POOL
    push ebx
    mov ebx, [eax + JP_HASH]
    cmp ebx, [ecx + JS_STR_HASH]
    pop ebx
    jne .fnx
    push eax
    push ebx
    mov eax, [eax + JP_KEY]
    mov ebx, ecx
    call js_str_eq
    pop ebx
    pop eax
    jnc .fnx
    mov esi, edx
    lea edi, [eax + JP_VAL]
    call js_val_copy
    jmp .done
.fnx:
    mov edi, [eax + JP_NEXT]
    jmp .fl
.add_new:
    mov edi, [js_prop_cnt]
    cmp edi, JS_PROP_MAX
    jae .done
    inc dword [js_prop_cnt]
    imul eax, edi, JS_PROP_SZ
    add eax, JS_PROP_POOL
    mov [eax + JP_KEY], ecx
    mov ebx, [ecx + JS_STR_HASH]
    mov [eax + JP_HASH], ebx
    mov dword [eax + JP_FLAGS], 0
    mov ebx, [esi + JO_HEAD_PROP]
    mov [eax + JP_NEXT], ebx
    mov [esi + JO_HEAD_PROP], edi
    push esi
    mov esi, edx
    lea edi, [eax + JP_VAL]
    call js_val_copy
    pop esi
.done:
    popad
    ret

js_parse_arr_idx:
    ; ESI = NUL-term -> CF=1, EAX = idx (preserves ECX, EDX, ESI)
    push ecx
    push edx
    push esi
    xor eax, eax
    xor ecx, ecx
.l:
    mov dl, [esi]
    test dl, dl
    jz .end
    cmp dl, '0'
    jb .no
    cmp dl, '9'
    ja .no
    imul eax, 10
    sub dl, '0'
    movzx edx, dl
    add eax, edx
    inc esi
    inc ecx
    cmp ecx, 7
    jb .l
    jmp .no
.end:
    test ecx, ecx
    jz .no
    pop esi
    pop edx
    pop ecx
    stc
    ret
.no:
    pop esi
    pop edx
    pop ecx
    clc
    ret

js_obj_del:
    ; EAX = obj_id, ECX = key JS_STR*
    pushad
    imul esi, eax, JS_OBJ_SZ
    add esi, JS_OBJ_POOL
    mov edi, [esi + JO_HEAD_PROP]
    mov ebx, -1                         ; prev
.l:
    cmp edi, -1
    je .d
    imul eax, edi, JS_PROP_SZ
    add eax, JS_PROP_POOL
    push ebx
    mov ebx, [eax + JP_HASH]
    cmp ebx, [ecx + JS_STR_HASH]
    pop ebx
    jne .nx
    push eax
    push ebx
    mov eax, [eax + JP_KEY]
    mov ebx, ecx
    call js_str_eq
    pop ebx
    pop eax
    jnc .nx
    mov edx, [eax + JP_NEXT]
    cmp ebx, -1
    je .hd
    imul ebx, JS_PROP_SZ
    add ebx, JS_PROP_POOL
    mov [ebx + JP_NEXT], edx
    jmp .d
.hd:
    mov [esi + JO_HEAD_PROP], edx
    jmp .d
.nx:
    mov ebx, edi
    mov edi, [eax + JP_NEXT]
    jmp .l
.d:
    popad
    ret

js_env_push:
    ; EAX = parent env_id, EBX = is_func (0/1) -> EAX = new env_id
    push ecx
    push edi
    mov ecx, [js_env_cnt]
    cmp ecx, JS_ENV_MAX
    jb .ok
    mov eax, [js_cur_env]
    pop edi
    pop ecx
    ret
.ok:
    inc dword [js_env_cnt]
    imul edi, ecx, JS_ENV_SZ
    add edi, JS_ENV_POOL
    mov [edi + JE_PARENT], eax
    mov dword [edi + JE_HEAD_VAR], -1
    mov [edi + JE_IS_FUNC], ebx
    mov eax, [js_global_obj]
    mov [edi + JE_THIS_OBJ], eax
    mov eax, ecx
    pop edi
    pop ecx
    ret

; js_var_decl_str: EAX = env_id, ECX = name JS_STR*, EDX = JS_VAL*, BL = flags (bit0=const)
js_var_decl_str:
    pushad
    mov esi, eax
    imul esi, JS_ENV_SZ
    add esi, JS_ENV_POOL
    mov edi, [esi + JE_HEAD_VAR]
.fl:
    cmp edi, -1
    je .new
    imul eax, edi, JS_VAR_SZ
    add eax, JS_VAR_POOL
    push ebx
    mov ebx, [eax + JR_HASH]
    cmp ebx, [ecx + JS_STR_HASH]
    pop ebx
    jne .nx
    push eax
    push ebx
    mov eax, [eax + JR_NAME]
    mov ebx, ecx
    call js_str_eq
    pop ebx
    pop eax
    jnc .nx
    ; Update existing binding
    push esi
    mov esi, edx
    lea edi, [eax + JR_VAL]
    call js_val_copy
    pop esi
    jmp .done
.nx:
    mov edi, [eax + JR_NEXT]
    jmp .fl
.new:
    mov edi, [js_var_cnt]
    cmp edi, JS_VAR_MAX
    jae .done
    inc dword [js_var_cnt]
    imul eax, edi, JS_VAR_SZ
    add eax, JS_VAR_POOL
    mov [eax + JR_NAME], ecx
    movzx ebx, bl
    mov [eax + JR_FLAGS], ebx
    mov ebx, [ecx + JS_STR_HASH]
    mov [eax + JR_HASH], ebx
    mov ebx, [esi + JE_HEAD_VAR]
    mov [eax + JR_NEXT], ebx
    mov [esi + JE_HEAD_VAR], edi
    mov esi, edx
    lea edi, [eax + JR_VAL]
    call js_val_copy
.done:
    popad
    ret

js_find_func_env:
    ; EAX = env_id -> EAX = enclosing function scope env_id
    push esi
.l:
    cmp eax, 0
    jle .r0
    imul esi, eax, JS_ENV_SZ
    add esi, JS_ENV_POOL
    cmp dword [esi + JE_IS_FUNC], 1
    je .d
    mov eax, [esi + JE_PARENT]
    jmp .l
.r0:
    xor eax, eax
.d:
    pop esi
    ret

; js_var_get: ECX = name JS_STR*, EDI = out JS_VAL* -> CF=1 if found
js_var_get:
    pushad
    mov ebx, [js_cur_env]
.el:
    cmp ebx, -1
    je .try_glob
    imul esi, ebx, JS_ENV_SZ
    add esi, JS_ENV_POOL
    mov eax, [esi + JE_HEAD_VAR]
.vl:
    cmp eax, -1
    je .enx
    imul edx, eax, JS_VAR_SZ
    add edx, JS_VAR_POOL
    push ebx
    mov ebx, [edx + JR_HASH]
    cmp ebx, [ecx + JS_STR_HASH]
    pop ebx
    jne .vnx
    push eax
    push ebx
    mov eax, [edx + JR_NAME]
    mov ebx, ecx
    call js_str_eq
    pop ebx
    pop eax
    jnc .vnx
    lea esi, [edx + JR_VAL]
    call js_val_copy
    popad
    stc
    ret
.vnx:
    mov eax, [edx + JR_NEXT]
    jmp .vl
.enx:
    mov ebx, [esi + JE_PARENT]
    jmp .el
.try_glob:
    mov eax, [js_global_obj]
    call js_obj_get
    jnc .nf
    popad
    stc
    ret
.nf:
    mov dword [edi + JV_TYPE], JST_UNDEF
    mov dword [edi + JV_DATA], 0
    popad
    clc
    ret

; js_var_set: ECX = name JS_STR*, EDX = JS_VAL*
js_var_set:
    pushad
    mov ebx, [js_cur_env]
.el:
    cmp ebx, -1
    je .set_glob
    imul esi, ebx, JS_ENV_SZ
    add esi, JS_ENV_POOL
    mov eax, [esi + JE_HEAD_VAR]
.vl:
    cmp eax, -1
    je .enx
    imul edi, eax, JS_VAR_SZ
    add edi, JS_VAR_POOL
    push ebx
    mov ebx, [edi + JR_HASH]
    cmp ebx, [ecx + JS_STR_HASH]
    pop ebx
    jne .vnx
    push eax
    push ebx
    mov eax, [edi + JR_NAME]
    mov ebx, ecx
    call js_str_eq
    pop ebx
    pop eax
    jnc .vnx
    mov esi, edx
    add edi, JR_VAL
    call js_val_copy
    jmp .d
.vnx:
    mov eax, [edi + JR_NEXT]
    jmp .vl
.enx:
    mov ebx, [esi + JE_PARENT]
    jmp .el
.set_glob:
    mov eax, [js_global_obj]
    call js_obj_set
.d:
    popad
    ret

; ----------------------------------------------------------------------------
; Lexer (with ASI newline tracking, comments, strings, numbers, operators)
; ----------------------------------------------------------------------------
js_lex_next:
    pushad
    mov esi, [js_lex_pos]
    mov edx, [js_lex_end]
    mov dword [js_tok_had_nl], 0
.ws:
    cmp esi, edx
    jae .eof
    mov al, [esi]
    cmp al, ' '
    je .wsa
    cmp al, 9
    je .wsa
    cmp al, 13
    je .nl
    cmp al, 10
    je .nl
    cmp al, '/'
    jne .chk_html_cmt
    cmp byte [esi + 1], '/'
    je .line_cmt
    cmp byte [esi + 1], '*'
    je .blk_cmt
    jmp .tok
.chk_html_cmt:
    cmp al, '<'
    jne .tok
    cmp byte [esi + 1], '!'
    jne .tok
    cmp byte [esi + 2], '-'
    jne .tok
    cmp byte [esi + 3], '-'
    jne .tok
.line_cmt:
    add esi, 2
.lcl:
    cmp esi, edx
    jae .eof
    mov al, [esi]
    inc esi
    cmp al, 10
    je .nl_done
    cmp al, 13
    je .nl_done
    jmp .lcl
.blk_cmt:
    add esi, 2
.bcl:
    cmp esi, edx
    jae .eof
    cmp byte [esi], '*'
    jne .bcn
    cmp byte [esi + 1], '/'
    jne .bcn
    add esi, 2
    jmp .ws
.bcn:
    cmp byte [esi], 10
    jne .bcn2
    mov dword [js_tok_had_nl], 1
.bcn2:
    inc esi
    jmp .bcl
.nl:
    mov dword [js_tok_had_nl], 1
.wsa:
    inc esi
    jmp .ws
.nl_done:
    mov dword [js_tok_had_nl], 1
    jmp .ws

.eof:
    mov [js_lex_pos], esi
    mov dword [js_tok_type], JT_EOF
    mov dword [js_tok_id], 0
    popad
    ret

.tok:
    mov [js_tok_ptr], esi
    mov al, [esi]
    ; String literal
    cmp al, '"'
    je .string
    cmp al, "'"
    je .string
    ; Template literal
    cmp al, '`'
    je .string
    ; Number
    cmp al, '0'
    jb .chk_id
    cmp al, '9'
    jbe .number
.chk_id:
    ; Identifier / keyword
    cmp al, '_'
    je .ident
    cmp al, '$'
    je .ident
    cmp al, 'A'
    jb .punct
    cmp al, 'Z'
    jbe .ident
    cmp al, 'a'
    jb .punct
    cmp al, 'z'
    jbe .ident
    jmp .punct

.string:
    mov bl, al                          ; quote char
    inc esi
    mov edi, js_str_tmp_buf
    xor ecx, ecx
.sl:
    cmp esi, edx
    jae .sd
    mov al, [esi]
    inc esi
    cmp al, bl
    je .sd
    cmp al, '\'
    jne .sst
    cmp esi, edx
    jae .sd
    mov al, [esi]
    inc esi
    cmp al, 'n'
    jne .e1
    mov al, 10
    jmp .sst
.e1: cmp al, 'r'
    jne .e2
    mov al, 13
    jmp .sst
.e2: cmp al, 't'
    jne .e3
    mov al, 9
    jmp .sst
.e3: cmp al, '0'
    jne .sst
    xor al, al
.sst:
    cmp ecx, 1020
    jae .sl
    mov [edi], al
    inc edi
    inc ecx
    jmp .sl
.sd:
    mov [js_lex_pos], esi
    mov esi, js_str_tmp_buf
    call js_str_new
    mov [js_tok_str_ptr], eax
    mov dword [js_tok_type], JT_STR
    mov dword [js_tok_id], 0
    popad
    ret

.number:
    mov edi, esi
    ; Consume integer/hex/float/exp
    cmp byte [esi], '0'
    jne .ndec
    mov al, [esi + 1]
    cmp al, 'x'
    je .nhex
    cmp al, 'X'
    je .nhex
    jmp .ndec
.nhex:
    add esi, 2
.nhl:
    cmp esi, edx
    jae .nend
    mov al, [esi]
    call js_hex_nib
    jnc .nend
    inc esi
    jmp .nhl
.ndec:
    cmp esi, edx
    jae .nend
    mov al, [esi]
    cmp al, '0'
    jb .ndot
    cmp al, '9'
    ja .ndot
    inc esi
    jmp .ndec
.ndot:
    cmp byte [esi], '.'
    jne .nexp
    inc esi
.nfl:
    cmp esi, edx
    jae .nend
    mov al, [esi]
    cmp al, '0'
    jb .nexp
    cmp al, '9'
    ja .nexp
    inc esi
    jmp .nfl
.nexp:
    mov al, [esi]
    cmp al, 'e'
    je .ne1
    cmp al, 'E'
    jne .nend
.ne1:
    inc esi
    cmp byte [esi], '+'
    je .ne2
    cmp byte [esi], '-'
    jne .ne3
.ne2: inc esi
.ne3:
    cmp esi, edx
    jae .nend
    mov al, [esi]
    cmp al, '0'
    jb .nend
    cmp al, '9'
    ja .nend
    inc esi
    jmp .ne3
.nend:
    mov [js_lex_pos], esi
    mov ecx, esi
    sub ecx, edi
    cmp ecx, 60
    jbe .ncp
    mov ecx, 60
.ncp:
    mov esi, edi
    mov edi, js_num_fmt_buf
    rep movsb
    mov byte [edi], 0
    mov esi, js_num_fmt_buf
    call js_str_to_num
    fstp qword [js_tok_val_lo]
    mov dword [js_tok_type], JT_NUM
    mov dword [js_tok_id], 0
    popad
    ret

.ident:
    mov edi, esi
.idl:
    cmp esi, edx
    jae .idd
    mov al, [esi]
    cmp al, '_'
    je .ida
    cmp al, '$'
    je .ida
    cmp al, '0'
    jb .idd
    cmp al, '9'
    jbe .ida
    cmp al, 'A'
    jb .idd
    cmp al, 'Z'
    jbe .ida
    cmp al, 'a'
    jb .idd
    cmp al, 'z'
    jbe .ida
    jmp .idd
.ida:
    inc esi
    jmp .idl
.idd:
    mov [js_lex_pos], esi
    mov ecx, esi
    sub ecx, edi
    mov [js_tok_ptr], edi
    mov [js_tok_len], ecx
    ; Check keyword table
    call js_lookup_kw
    test eax, eax
    jz .is_id
    mov dword [js_tok_type], JT_KW
    mov [js_tok_id], eax
    popad
    ret
.is_id:
    mov dword [js_tok_type], JT_IDENT
    mov dword [js_tok_id], 0
    popad
    ret

.punct:
    ; 3-char operators: === !== >>>
    mov al, [esi]
    mov ah, [esi + 1]
    mov bl, [esi + 2]
    cmp al, '='
    jne .p3_1
    cmp ah, '='
    jne .p2_eq
    cmp bl, '='
    jne .p2_ee
    add esi, 3
    mov eax, JPUNC_EQEQEQ
    jmp .p_done
.p3_1:
    cmp al, '!'
    jne .p3_2
    cmp ah, '='
    jne .p1
    cmp bl, '='
    jne .p2_ne
    add esi, 3
    mov eax, JPUNC_BANGEQEQ
    jmp .p_done
.p3_2:
    cmp al, '>'
    jne .p2
    cmp ah, '>'
    jne .p2_ge
    cmp bl, '>'
    jne .p2_shr
    add esi, 3
    mov eax, JPUNC_USHR
    jmp .p_done
.p2_eq:
    cmp ah, '>'
    jne .p1
    add esi, 2
    mov eax, JPUNC_ARROW
    jmp .p_done
.p2_ee:
    add esi, 2
    mov eax, JPUNC_EQEQ
    jmp .p_done
.p2_ne:
    add esi, 2
    mov eax, JPUNC_BANGEQ
    jmp .p_done
.p2_ge:
    cmp ah, '='
    jne .p1
    add esi, 2
    mov eax, JPUNC_GE
    jmp .p_done
.p2_shr:
    add esi, 2
    mov eax, JPUNC_SHR
    jmp .p_done
.p2:
    ; 2-char operators
    cmp al, '+'
    jne .q1
    cmp ah, '+'
    jne .q1a
    add esi, 2
    mov eax, JPUNC_PLUSPLUS
    jmp .p_done
.q1a: cmp ah, '='
    jne .p1
    add esi, 2
    mov eax, JPUNC_PLUSEQ
    jmp .p_done
.q1: cmp al, '-'
    jne .q2
    cmp ah, '-'
    jne .q2a
    add esi, 2
    mov eax, JPUNC_MINUSMINUS
    jmp .p_done
.q2a: cmp ah, '='
    jne .p1
    add esi, 2
    mov eax, JPUNC_MINUSEQ
    jmp .p_done
.q2: cmp al, '*'
    jne .q3
    cmp ah, '*'
    jne .q3a
    add esi, 2
    mov eax, JPUNC_STARSTAR
    jmp .p_done
.q3a: cmp ah, '='
    jne .p1
    add esi, 2
    mov eax, JPUNC_STAREQ
    jmp .p_done
.q3: cmp al, '/'
    jne .q4
    cmp ah, '='
    jne .p1
    add esi, 2
    mov eax, JPUNC_SLASHEQ
    jmp .p_done
.q4: cmp al, '%'
    jne .q5
    cmp ah, '='
    jne .p1
    add esi, 2
    mov eax, JPUNC_PCTEQ
    jmp .p_done
.q5: cmp al, '&'
    jne .q6
    cmp ah, '&'
    jne .q5a
    add esi, 2
    mov eax, JPUNC_ANDAND
    jmp .p_done
.q5a: cmp ah, '='
    jne .p1
    add esi, 2
    mov eax, JPUNC_AMPEQ
    jmp .p_done
.q6: cmp al, '|'
    jne .q7
    cmp ah, '|'
    jne .q6a
    add esi, 2
    mov eax, JPUNC_OROR
    jmp .p_done
.q6a: cmp ah, '='
    jne .p1
    add esi, 2
    mov eax, JPUNC_PIPEEQ
    jmp .p_done
.q7: cmp al, '^'
    jne .q8
    cmp ah, '='
    jne .p1
    add esi, 2
    mov eax, JPUNC_CARETEQ
    jmp .p_done
.q8: cmp al, '<'
    jne .q9
    cmp ah, '<'
    jne .q8a
    add esi, 2
    mov eax, JPUNC_SHL
    jmp .p_done
.q8a: cmp ah, '='
    jne .p1
    add esi, 2
    mov eax, JPUNC_LE
    jmp .p_done
.q9: cmp al, '?'
    jne .p1
    cmp ah, '?'
    jne .p1
    add esi, 2
    mov eax, JPUNC_QQ
    jmp .p_done
.p1:
    inc esi
    mov edi, js_p1_table
.p1l:
    mov ah, [edi]
    test ah, ah
    jz .p_unk
    cmp al, ah
    je .p1m
    add edi, 2
    jmp .p1l
.p1m:
    movzx eax, byte [edi + 1]
    jmp .p_done
.p_unk:
    xor eax, eax
.p_done:
    mov [js_lex_pos], esi
    mov dword [js_tok_type], JT_PUNCT
    mov [js_tok_id], eax
    popad
    ret

; Keyword lookup: EDI = start, ECX = len -> EAX = JKW_* or 0
js_lookup_kw:
    push ebx
    push edx
    push esi
    push edi
    mov esi, js_kw_table
.l:
    movzx eax, byte [esi]
    test eax, eax
    jz .none
    movzx ebx, byte [esi + 1]           ; kw len
    cmp ebx, ecx
    jne .nx
    push esi
    push edi
    push ecx
    add esi, 2
    repe cmpsb
    pop ecx
    pop edi
    pop esi
    je .hit
.nx:
    lea esi, [esi + ebx + 2]
    jmp .l
.hit:
    pop edi
    pop esi
    pop edx
    pop ebx
    ret
.none:
    xor eax, eax
    pop edi
    pop esi
    pop edx
    pop ebx
    ret

; ----------------------------------------------------------------------------
; Lexer State Save / Restore (on caller stack? no, in explicit regs/frame)
; ----------------------------------------------------------------------------
; Each saved lexer state = 48 bytes (12 dwords)
js_lex_save:
    ; EDI = 48-byte buffer
    push eax
    push ecx
    push esi
    push edi
    mov esi, js_lex_src
    mov ecx, 12
    rep movsd
    pop edi
    pop esi
    pop ecx
    pop eax
    ret

js_lex_restore:
    ; ESI = 48-byte buffer
    push eax
    push ecx
    push esi
    push edi
    mov edi, js_lex_src
    mov ecx, 12
    rep movsd
    pop edi
    pop esi
    pop ecx
    pop eax
    ret

; Step budget & error helpers
js_step_tick:
    inc dword [js_steps]
    cmp dword [js_steps], JS_MAX_STEPS
    jbe .ok
    mov esi, str_js_err_steps
    call js_throw_str_z
    mov dword [js_sig], JS_SIG_ABORT
    stc
    ret
.ok:
    clc
    ret

js_throw_str_z:
    ; ESI = NUL-term error message
    cmp dword [js_skip_exec], 0
    jne .skip_t
    pushad
    mov dword [js_err_flag], 1
    mov edi, js_err_msg
    mov ecx, 250
    call web_copy_bounded
    call js_str_new_z
    mov dword [js_throw_val + JV_TYPE], JST_STR
    mov dword [js_throw_val + JV_AUX], 0
    mov [js_throw_val + JV_DATA], eax
    mov dword [js_throw_val + JV_HI], 0
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    mov dword [js_sig], JS_SIG_THROW
.d:
    popad
.skip_t:
    ret

; ----------------------------------------------------------------------------
; Public Evaluation Entry Points
; ----------------------------------------------------------------------------
; js_eval_buf: ESI = src, ECX = len -> evaluates, stores result in js_last_result
; Copies src into JS_EXT_SRC_BUF so closures outlive transient buffers!
js_eval_buf:
    pushad
    test ecx, ecx
    jz .empty
    ; Copy to persistent JS_EXT_SRC_BUF if outside JS_RAM_BASE..JS_RAM_END
    cmp esi, JS_DOM_HTML_BUF
    jb .copy
    cmp esi, JS_EXT_SRC_BUF + JS_EXT_SRC_MAX
    jb .no_copy
.copy:
    mov eax, [js_ext_src_cursor]
    lea edx, [eax + ecx + 4]
    cmp edx, JS_EXT_SRC_BUF + JS_EXT_SRC_MAX
    jbe .c_ok
    ; Wrap if full (rare)
    mov eax, JS_EXT_SRC_BUF
    lea edx, [eax + ecx + 4]
.c_ok:
    mov [js_ext_src_cursor], edx
    mov edi, eax
    push eax
    rep movsb
    mov byte [edi], 0
    pop esi
    sub edi, esi
    mov ecx, edi
.no_copy:
    mov [js_lex_src], esi
    mov [js_lex_pos], esi
    lea eax, [esi + ecx]
    mov [js_lex_end], eax
    cmp dword [js_eval_nested], 0
    jne .keep_limits
    mov dword [js_steps], 0
    mov dword [js_expr_depth], 0
    mov dword [js_call_depth], 0
.keep_limits:
    mov dword [js_sig], JS_SIG_NONE
    mov dword [js_err_flag], 0
    mov dword [js_skip_exec], 0
    mov dword [js_last_result + JV_TYPE], JST_UNDEF
    mov dword [js_last_result + JV_DATA], 0
    call js_lex_next
    call js_hoist_block_funcs
    call js_exec_stmt_list_eof
    ; If unhandled throw/abort, log error to console
    cmp dword [js_sig], JS_SIG_THROW
    je .log_err
    cmp dword [js_sig], JS_SIG_ABORT
    je .log_err
    cmp dword [js_sig], JS_SIG_RETURN
    jne .done
    mov esi, js_ret_val
    mov edi, js_last_result
    call js_val_copy
    mov dword [js_sig], JS_SIG_NONE
    jmp .done
.log_err:
    mov esi, js_throw_val
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    mov al, 2
    call js_console_log_z
    mov dword [js_err_flag], 1
    mov edi, js_err_msg
    mov ecx, 250
    call web_copy_bounded
    mov dword [js_sig], JS_SIG_NONE
    jmp .done
.empty:
    mov dword [js_last_result + JV_TYPE], JST_UNDEF
.done:
    popad
    ret

js_eval_z:
    ; ESI = NUL-term JS source
    pushad
    call str_len
    mov ecx, eax
    call js_eval_buf
    popad
    ret

; ----------------------------------------------------------------------------
; Function Declaration Hoisting (scans current block/program for `function name`)
; ----------------------------------------------------------------------------
js_hoist_block_funcs:
    pushad
    sub esp, 48
    mov edi, esp
    call js_lex_save
.l:
    cmp dword [js_tok_type], JT_EOF
    je .done
    cmp dword [js_tok_type], JT_PUNCT
    jne .ck_fn
    cmp dword [js_tok_id], JPUNC_RBRACE
    je .done
    cmp dword [js_tok_id], JPUNC_LBRACE
    jne .nx
    call js_skip_balanced_brace
    jmp .l
.ck_fn:
    cmp dword [js_tok_type], JT_KW
    jne .nx
    cmp dword [js_tok_id], JKW_FUNCTION
    jne .nx
    call js_lex_next
    cmp dword [js_tok_type], JT_IDENT
    jne .l
    call js_parse_func_def
    jmp .l
.nx:
    call js_lex_next
    jmp .l
.done:
    mov esi, esp
    call js_lex_restore
    add esp, 48
    popad
    ret

; Skip from current '{' to after matching '}'
js_skip_balanced_brace:
    push eax
    xor eax, eax
.l:
    cmp dword [js_tok_type], JT_EOF
    je .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .nx
    cmp dword [js_tok_id], JPUNC_LBRACE
    jne .c1
    inc eax
    jmp .nx
.c1:
    cmp dword [js_tok_id], JPUNC_RBRACE
    jne .nx
    dec eax
    call js_lex_next
    test eax, eax
    jz .d
    jmp .l
.nx:
    call js_lex_next
    jmp .l
.d:
    pop eax
    ret

; ----------------------------------------------------------------------------
; Statement Execution
; ----------------------------------------------------------------------------
js_exec_stmt_list_eof:
    pushad
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_EOF
    je .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .go
    cmp dword [js_tok_id], JPUNC_RBRACE
    je .d
.go:
    push dword [js_lex_pos]
    push dword [js_tok_ptr]
    call js_exec_stmt
    pop ebx
    pop eax
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_EOF
    je .d
    cmp eax, [js_lex_pos]
    jne .l
    cmp ebx, [js_tok_ptr]
    jne .l
    mov esi, str_js_err_syn
    call js_throw_str_z
    jmp .d
.d:
    popad
    ret

js_exec_stmt:
    pushad
    cmp dword [js_sig], JS_SIG_NONE
    jne .done
    call js_step_tick
    jc .done

    ; Empty statement ';'
    cmp dword [js_tok_type], JT_PUNCT
    jne .chk_kw
    cmp dword [js_tok_id], JPUNC_SEMI
    jne .chk_blk
    call js_lex_next
    jmp .done
.chk_blk:
    cmp dword [js_tok_id], JPUNC_LBRACE
    jne .expr_stmt
    call js_lex_next
    ; Push lexical block scope
    mov eax, [js_cur_env]
    push eax
    xor ebx, ebx
    call js_env_push
    mov [js_cur_env], eax
    call js_exec_stmt_list_eof
    cmp dword [js_tok_type], JT_PUNCT
    jne .blk_pop
    cmp dword [js_tok_id], JPUNC_RBRACE
    jne .blk_pop
    call js_lex_next
.blk_pop:
    pop eax
    mov [js_cur_env], eax
    jmp .done

.chk_kw:
    cmp dword [js_tok_type], JT_KW
    jne .expr_stmt
    mov eax, [js_tok_id]
    cmp eax, JKW_VAR
    je .st_var
    cmp eax, JKW_LET
    je .st_let
    cmp eax, JKW_CONST
    je .st_const
    cmp eax, JKW_FUNCTION
    je .st_func
    cmp eax, JKW_RETURN
    je .st_return
    cmp eax, JKW_IF
    je .st_if
    cmp eax, JKW_WHILE
    je .st_while
    cmp eax, JKW_DO
    je .st_do
    cmp eax, JKW_FOR
    je .st_for
    cmp eax, JKW_SWITCH
    je .st_switch
    cmp eax, JKW_BREAK
    je .st_break
    cmp eax, JKW_CONTINUE
    je .st_cont
    cmp eax, JKW_TRY
    je .st_try
    cmp eax, JKW_THROW
    je .st_throw
    jmp .expr_stmt

.st_var:
    call js_lex_next
    mov eax, [js_cur_env]
    call js_find_func_env
    xor bl, bl
    call js_exec_var_decls
    call js_consume_semi
    jmp .done
.st_let:
    call js_lex_next
    mov eax, [js_cur_env]
    xor bl, bl
    call js_exec_var_decls
    call js_consume_semi
    jmp .done
.st_const:
    call js_lex_next
    mov eax, [js_cur_env]
    mov bl, 1
    call js_exec_var_decls
    call js_consume_semi
    jmp .done

.st_func:
    ; Already hoisted; just skip definition
    call js_lex_next
    call js_parse_func_def
    jmp .done

.st_return:
    call js_lex_next
    mov dword [js_ret_val + JV_TYPE], JST_UNDEF
    mov dword [js_ret_val + JV_DATA], 0
    cmp dword [js_tok_had_nl], 1
    je .ret_set
    cmp dword [js_tok_type], JT_EOF
    je .ret_set
    cmp dword [js_tok_type], JT_PUNCT
    jne .ret_ev
    cmp dword [js_tok_id], JPUNC_SEMI
    je .ret_eat
    cmp dword [js_tok_id], JPUNC_RBRACE
    je .ret_set
.ret_ev:
    sub esp, 16
    mov edi, esp
    call js_eval_expr
    mov esi, esp
    mov edi, js_ret_val
    call js_val_copy
    add esp, 16
.ret_eat:
    call js_consume_semi
.ret_set:
    cmp dword [js_sig], JS_SIG_NONE
    jne .done
    mov dword [js_sig], JS_SIG_RETURN
    jmp .done

.st_break:
    call js_lex_next
    call js_consume_semi
    mov dword [js_sig], JS_SIG_BREAK
    jmp .done
.st_cont:
    call js_lex_next
    call js_consume_semi
    mov dword [js_sig], JS_SIG_CONT
    jmp .done

.st_throw:
    call js_lex_next
    mov edi, js_throw_val
    call js_eval_expr
    call js_consume_semi
    mov dword [js_sig], JS_SIG_THROW
    jmp .done

.st_if:
    call js_lex_next
    call js_expect_lparen
    sub esp, 16
    mov edi, esp
    call js_eval_expr
    call js_expect_rparen
    mov esi, esp
    call js_val_to_bool
    add esp, 16
    test al, al
    jz .if_false
    call js_exec_stmt
    cmp dword [js_tok_type], JT_KW
    jne .done
    cmp dword [js_tok_id], JKW_ELSE
    jne .done
    call js_lex_next
    call js_skip_stmt
    jmp .done
.if_false:
    call js_skip_stmt
    cmp dword [js_tok_type], JT_KW
    jne .done
    cmp dword [js_tok_id], JKW_ELSE
    jne .done
    call js_lex_next
    call js_exec_stmt
    jmp .done

.st_while:
    call js_lex_next
    sub esp, 48
    mov edi, esp
    call js_lex_save
.wl_l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .wl_end
    call js_step_tick
    jc .wl_end
    mov esi, esp
    call js_lex_restore
    call js_expect_lparen
    sub esp, 16
    mov edi, esp
    call js_eval_expr
    call js_expect_rparen
    mov esi, esp
    call js_val_to_bool
    add esp, 16
    test al, al
    jz .wl_skip
    call js_exec_stmt
    cmp dword [js_sig], JS_SIG_BREAK
    jne .wl_ckc
    mov dword [js_sig], JS_SIG_NONE
    jmp .wl_skip
.wl_ckc:
    cmp dword [js_sig], JS_SIG_CONT
    jne .wl_l
    mov dword [js_sig], JS_SIG_NONE
    jmp .wl_l
.wl_skip:
    mov esi, esp
    call js_lex_restore
    call js_skip_paren
    call js_skip_stmt
.wl_end:
    add esp, 48
    jmp .done

.st_do:
    call js_lex_next
    sub esp, 48
    mov edi, esp
    call js_lex_save
.do_l:
    mov esi, esp
    call js_lex_restore
    call js_exec_stmt
    cmp dword [js_sig], JS_SIG_BREAK
    je .do_brk
    cmp dword [js_sig], JS_SIG_CONT
    jne .do_ck_sig
    mov dword [js_sig], JS_SIG_NONE
    ; skip body to 'while'
    mov esi, esp
    call js_lex_restore
    call js_skip_stmt
.do_ck_sig:
    cmp dword [js_sig], JS_SIG_NONE
    jne .do_end
    cmp dword [js_tok_type], JT_KW
    jne .do_end
    cmp dword [js_tok_id], JKW_WHILE
    jne .do_end
    call js_lex_next
    call js_expect_lparen
    sub esp, 16
    mov edi, esp
    call js_eval_expr
    call js_expect_rparen
    mov esi, esp
    call js_val_to_bool
    add esp, 16
    call js_consume_semi
    test al, al
    jnz .do_l
    jmp .do_end
.do_brk:
    mov dword [js_sig], JS_SIG_NONE
    mov esi, esp
    call js_lex_restore
    call js_skip_stmt
    call js_lex_next
    call js_skip_paren
    call js_consume_semi
.do_end:
    add esp, 48
    jmp .done

.st_for:
    call js_exec_for
    jmp .done

.st_switch:
    call js_exec_switch
    jmp .done

.st_try:
    call js_lex_next
    call js_exec_stmt
    ; Check catch
    cmp dword [js_tok_type], JT_KW
    jne .try_fin
    cmp dword [js_tok_id], JKW_CATCH
    jne .try_fin
    call js_lex_next
    cmp dword [js_sig], JS_SIG_THROW
    jne .try_skip_c
    mov dword [js_sig], JS_SIG_NONE
    mov dword [js_err_flag], 0
    ; Optional (err)
    mov eax, [js_cur_env]
    push eax
    xor ebx, ebx
    call js_env_push
    mov [js_cur_env], eax
    cmp dword [js_tok_type], JT_PUNCT
    jne .try_cb
    cmp dword [js_tok_id], JPUNC_LPAREN
    jne .try_cb
    call js_lex_next
    cmp dword [js_tok_type], JT_IDENT
    jne .try_cp
    mov esi, [js_tok_ptr]
    mov ecx, [js_tok_len]
    call js_str_new
    mov ecx, eax
    mov eax, [js_cur_env]
    mov edx, js_throw_val
    xor bl, bl
    call js_var_decl_str
    call js_lex_next
.try_cp:
    call js_expect_rparen
.try_cb:
    call js_exec_stmt
    pop eax
    mov [js_cur_env], eax
    jmp .try_fin
.try_skip_c:
    cmp dword [js_tok_type], JT_PUNCT
    jne .tsc2
    cmp dword [js_tok_id], JPUNC_LPAREN
    jne .tsc2
    call js_skip_paren
.tsc2:
    call js_skip_stmt
.try_fin:
    cmp dword [js_tok_type], JT_KW
    jne .done
    cmp dword [js_tok_id], JKW_FINALLY
    jne .done
    call js_lex_next
    push dword [js_sig]
    mov dword [js_sig], JS_SIG_NONE
    call js_exec_stmt
    pop eax
    cmp dword [js_sig], JS_SIG_NONE
    jne .done
    mov [js_sig], eax
    jmp .done

.expr_stmt:
    mov edi, js_last_result
    call js_eval_expr
    call js_consume_semi
.done:
    popad
    ret

js_exec_var_decls:
    ; EAX = target env_id, BL = flags
    pushad
    mov [js_var_decl_env], eax
    mov [js_var_decl_flg], bl
.l:
    cmp dword [js_tok_type], JT_IDENT
    jne .d
    mov esi, [js_tok_ptr]
    mov ecx, [js_tok_len]
    call js_str_new
    push eax                            ; name JS_STR*
    call js_lex_next
    sub esp, 16
    mov dword [esp + JV_TYPE], JST_UNDEF
    mov dword [esp + JV_DATA], 0
    cmp dword [js_tok_type], JT_PUNCT
    jne .bind
    cmp dword [js_tok_id], JPUNC_EQ
    jne .bind
    call js_lex_next
    mov edi, esp
    call js_eval_assign
.bind:
    mov edx, esp
    mov ecx, [esp + 16]
    mov eax, [js_var_decl_env]
    mov bl, [js_var_decl_flg]
    call js_var_decl_str
    add esp, 20
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_COMMA
    jne .d
    call js_lex_next
    jmp .l
.d:
    popad
    ret

js_var_decl_env     equ (JS_STATE_BASE + 0xA00)
js_var_decl_flg     equ (JS_STATE_BASE + 0xA04)

; for (init; cond; upd) body  OR  for (var/let k in obj)  OR  for (var/let v of arr)
js_exec_for:
    pushad
    call js_lex_next
    call js_expect_lparen
    ; Push lexical scope for `let`/`const`
    mov eax, [js_cur_env]
    push eax
    xor ebx, ebx
    call js_env_push
    mov [js_cur_env], eax

    ; Save start after '(' to detect for-in / for-of
    sub esp, 48
    mov edi, esp
    call js_lex_save
    xor ecx, ecx                        ; 0=classic, 1=in, 2=of
    mov bl, 0                           ; had decl?
    mov eax, [js_tok_type]
    cmp eax, JT_KW
    jne .ck_in_id
    mov edx, [js_tok_id]
    cmp edx, JKW_VAR
    je .fi_d
    cmp edx, JKW_LET
    je .fi_d
    cmp edx, JKW_CONST
    je .fi_d
    jmp .classic
.fi_d:
    mov bl, 1
    call js_lex_next
.ck_in_id:
    cmp dword [js_tok_type], JT_IDENT
    jne .classic
    push dword [js_tok_ptr]
    push dword [js_tok_len]
    call js_lex_next
    cmp dword [js_tok_type], JT_KW
    jne .not_inout
    cmp dword [js_tok_id], JKW_IN
    je .is_in
    cmp dword [js_tok_id], JKW_OF
    je .is_of
.not_inout:
    add esp, 8
    jmp .classic
.is_in:
    mov ecx, 1
    jmp .do_inout
.is_of:
    mov ecx, 2
.do_inout:
    pop edx                             ; var name len
    pop esi                             ; var name ptr
    push ecx
    mov ecx, edx
    call js_str_new
    mov ebp, eax                        ; var name JS_STR*
    call js_lex_next
    sub esp, 16
    mov edi, esp
    call js_eval_expr                   ; target obj/arr
    call js_expect_rparen
    ; Save body start
    sub esp, 48
    mov edi, esp
    call js_lex_save
    mov ecx, [esp + 64]                 ; 1=in, 2=of
    cmp ecx, 2
    je .for_of
    ; for..in: iterate property keys of object
    lea esi, [esp + 48]
    cmp dword [esi + JV_TYPE], JST_OBJ
    jne .io_done
    mov eax, [esi + JV_DATA]
    imul esi, eax, JS_OBJ_SZ
    add esi, JS_OBJ_POOL
    mov edi, [esi + JO_HEAD_PROP]
.fin_l:
    cmp edi, -1
    je .io_done
    imul eax, edi, JS_PROP_SZ
    add eax, JS_PROP_POOL
    push edi
    push dword [eax + JP_NEXT]
    mov eax, [eax + JP_KEY]
    mov dword [js_tmp_val1 + JV_TYPE], JST_STR
    mov [js_tmp_val1 + JV_DATA], eax
    mov eax, [js_cur_env]
    mov ecx, ebp
    mov edx, js_tmp_val1
    xor bl, bl
    call js_var_decl_str
    mov esi, esp
    add esi, 8
    call js_lex_restore
    call js_exec_stmt
    pop edi
    add esp, 4
    cmp dword [js_sig], JS_SIG_BREAK
    je .io_brk
    cmp dword [js_sig], JS_SIG_CONT
    jne .fin_ck
    mov dword [js_sig], JS_SIG_NONE
.fin_ck:
    cmp dword [js_sig], JS_SIG_NONE
    jne .io_done
    jmp .fin_l
.for_of:
    lea esi, [esp + 48]
    cmp dword [esi + JV_TYPE], JST_OBJ
    jne .io_done
    mov eax, [esi + JV_DATA]
    imul ebx, eax, JS_OBJ_SZ
    add ebx, JS_OBJ_POOL
    cmp dword [ebx + JO_KIND], JSOK_ARRAY
    jne .io_done
    xor edx, edx                        ; index
.fof_l:
    cmp edx, [ebx + JO_ARR_LEN]
    jae .io_done
    push edx
    push eax
    push ebx
    mov eax, edx
    mov edi, js_num_fmt_buf
    call fmt_dec
    mov esi, js_num_fmt_buf
    call js_str_new_z
    mov ecx, eax
    mov eax, [esp + 4]
    mov edi, js_tmp_val1
    call js_obj_get
    mov eax, [js_cur_env]
    mov ecx, ebp
    mov edx, js_tmp_val1
    xor bl, bl
    call js_var_decl_str
    mov esi, esp
    add esi, 12
    call js_lex_restore
    call js_exec_stmt
    pop ebx
    pop eax
    pop edx
    inc edx
    cmp dword [js_sig], JS_SIG_BREAK
    je .io_brk
    cmp dword [js_sig], JS_SIG_CONT
    jne .fof_ck
    mov dword [js_sig], JS_SIG_NONE
.fof_ck:
    cmp dword [js_sig], JS_SIG_NONE
    jne .io_done
    jmp .fof_l
.io_brk:
    mov dword [js_sig], JS_SIG_NONE
.io_done:
    mov esi, esp
    call js_lex_restore
    call js_skip_stmt
    add esp, 68                         ; 48 body + 16 val + 4 kind
    jmp .for_pop

.classic:
    mov esi, esp
    call js_lex_restore
    ; 1. Init
    cmp dword [js_tok_type], JT_PUNCT
    jne .cl_in
    cmp dword [js_tok_id], JPUNC_SEMI
    je .cl_semi1
.cl_in:
    cmp dword [js_tok_type], JT_KW
    jne .cl_ie
    mov eax, [js_tok_id]
    cmp eax, JKW_VAR
    je .cl_v
    cmp eax, JKW_LET
    je .cl_lt
    cmp eax, JKW_CONST
    je .cl_co
    jmp .cl_ie
.cl_v:
    call js_lex_next
    mov eax, [js_cur_env]
    call js_find_func_env
    xor bl, bl
    call js_exec_var_decls
    jmp .cl_semi1
.cl_lt:
    call js_lex_next
    mov eax, [js_cur_env]
    xor bl, bl
    call js_exec_var_decls
    jmp .cl_semi1
.cl_co:
    call js_lex_next
    mov eax, [js_cur_env]
    mov bl, 1
    call js_exec_var_decls
    jmp .cl_semi1
.cl_ie:
    mov edi, js_tmp_val1
    call js_eval_expr
.cl_semi1:
    call js_expect_semi
    ; Save cond, upd, body lexers on stack (3 x 48 = 144 B)
    sub esp, 144
    lea edi, [esp + 0]                  ; cond
    call js_lex_save
    ; Skip cond to ';'
    call js_skip_to_semi
    lea edi, [esp + 48]                 ; upd
    call js_lex_save
    call js_skip_paren_inner
    lea edi, [esp + 96]                 ; body
    call js_lex_save
.cl_loop:
    cmp dword [js_sig], JS_SIG_NONE
    jne .cl_end
    call js_step_tick
    jc .cl_end
    ; Eval cond (if non-empty)
    lea esi, [esp + 0]
    call js_lex_restore
    cmp dword [js_tok_type], JT_PUNCT
    jne .cl_ec
    cmp dword [js_tok_id], JPUNC_SEMI
    je .cl_body
.cl_ec:
    sub esp, 16
    mov edi, esp
    call js_eval_expr
    mov esi, esp
    call js_val_to_bool
    add esp, 16
    test al, al
    jz .cl_end
.cl_body:
    lea esi, [esp + 96]
    call js_lex_restore
    call js_exec_stmt
    cmp dword [js_sig], JS_SIG_BREAK
    jne .cl_ckc
    mov dword [js_sig], JS_SIG_NONE
    jmp .cl_end
.cl_ckc:
    cmp dword [js_sig], JS_SIG_CONT
    jne .cl_upd
    mov dword [js_sig], JS_SIG_NONE
.cl_upd:
    cmp dword [js_sig], JS_SIG_NONE
    jne .cl_end
    lea esi, [esp + 48]
    call js_lex_restore
    cmp dword [js_tok_type], JT_PUNCT
    jne .cl_eu
    cmp dword [js_tok_id], JPUNC_RPAREN
    je .cl_loop
.cl_eu:
    mov edi, js_tmp_val1
    call js_eval_expr
    jmp .cl_loop
.cl_end:
    lea esi, [esp + 96]
    call js_lex_restore
    call js_skip_stmt
    add esp, 144
.for_pop:
    add esp, 48
    pop eax
    mov [js_cur_env], eax
    popad
    ret

js_exec_switch:
    pushad
    call js_lex_next
    call js_expect_lparen
    sub esp, 16
    mov edi, esp
    call js_eval_expr
    call js_expect_rparen
    call js_expect_lbrace
    xor bl, bl                          ; matched flag
.sw_l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .sw_end
    cmp dword [js_tok_type], JT_EOF
    je .sw_end
    cmp dword [js_tok_type], JT_PUNCT
    jne .sw_kw
    cmp dword [js_tok_id], JPUNC_RBRACE
    je .sw_end
.sw_kw:
    cmp dword [js_tok_type], JT_KW
    jne .sw_st
    cmp dword [js_tok_id], JKW_CASE
    je .sw_case
    cmp dword [js_tok_id], JKW_DEFAULT
    je .sw_def
.sw_st:
    test bl, bl
    jz .sw_sk
    call js_exec_stmt
    cmp dword [js_sig], JS_SIG_BREAK
    jne .sw_l
    mov dword [js_sig], JS_SIG_NONE
    jmp .sw_skip_rest
.sw_sk:
    call js_skip_stmt
    jmp .sw_l
.sw_case:
    call js_lex_next
    sub esp, 16
    mov edi, esp
    call js_eval_expr
    call js_expect_colon
    test bl, bl
    jnz .sw_c_pop
    lea esi, [esp + 16]
    mov edi, esp
    call js_vals_strict_eq
    jnc .sw_c_pop
    mov bl, 1
.sw_c_pop:
    add esp, 16
    jmp .sw_l
.sw_def:
    call js_lex_next
    call js_expect_colon
    mov bl, 1
    jmp .sw_l
.sw_skip_rest:
    call js_skip_to_rbrace
.sw_end:
    cmp dword [js_tok_type], JT_PUNCT
    jne .sw_out
    cmp dword [js_tok_id], JPUNC_RBRACE
    jne .sw_out
    call js_lex_next
.sw_out:
    add esp, 16
    popad
    ret

; Skip helpers
js_skip_stmt:
    push eax
    push ebx
    cmp dword [js_tok_type], JT_EOF
    je .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .sk_kw
    cmp dword [js_tok_id], JPUNC_LBRACE
    jne .sk_semi
    call js_skip_balanced_brace
    jmp .d
.sk_semi:
    cmp dword [js_tok_id], JPUNC_SEMI
    jne .sk_expr
    call js_lex_next
    jmp .d
.sk_kw:
    cmp dword [js_tok_type], JT_KW
    jne .sk_expr
    mov eax, [js_tok_id]
    cmp eax, JKW_IF
    je .sk_if
    cmp eax, JKW_WHILE
    je .sk_lp
    cmp eax, JKW_FOR
    je .sk_lp
    cmp eax, JKW_SWITCH
    je .sk_lp
    cmp eax, JKW_DO
    je .sk_do
    cmp eax, JKW_TRY
    je .sk_try
    cmp eax, JKW_FUNCTION
    je .sk_fn
    jmp .sk_expr
.sk_if:
    call js_lex_next
    call js_skip_paren
    call js_skip_stmt
    cmp dword [js_tok_type], JT_KW
    jne .d
    cmp dword [js_tok_id], JKW_ELSE
    jne .d
    call js_lex_next
    call js_skip_stmt
    jmp .d
.sk_lp:
    call js_lex_next
    call js_skip_paren
    call js_skip_stmt
    jmp .d
.sk_do:
    call js_lex_next
    call js_skip_stmt
    cmp dword [js_tok_type], JT_KW
    jne .d
    cmp dword [js_tok_id], JKW_WHILE
    jne .d
    call js_lex_next
    call js_skip_paren
    call js_consume_semi
    jmp .d
.sk_try:
    call js_lex_next
    call js_skip_stmt
    cmp dword [js_tok_type], JT_KW
    jne .d
    cmp dword [js_tok_id], JKW_CATCH
    jne .sk_fin
    call js_lex_next
    cmp dword [js_tok_type], JT_PUNCT
    jne .sk_tc
    cmp dword [js_tok_id], JPUNC_LPAREN
    jne .sk_tc
    call js_skip_paren
.sk_tc:
    call js_skip_stmt
.sk_fin:
    cmp dword [js_tok_type], JT_KW
    jne .d
    cmp dword [js_tok_id], JKW_FINALLY
    jne .d
    call js_lex_next
    call js_skip_stmt
    jmp .d
.sk_fn:
    call js_lex_next
    cmp dword [js_tok_type], JT_IDENT
    jne .sk_fnp
    call js_lex_next
.sk_fnp:
    call js_skip_paren
    call js_skip_balanced_brace
    jmp .d
.sk_expr:
    ; Skip until ';' or '}' or top-level newline
    xor eax, eax
.el:
    cmp dword [js_tok_type], JT_EOF
    je .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .enx
    mov ebx, [js_tok_id]
    cmp ebx, JPUNC_LPAREN
    je .einc
    cmp ebx, JPUNC_LBRACK
    je .einc
    cmp ebx, JPUNC_LBRACE
    je .einc
    cmp ebx, JPUNC_RPAREN
    je .edec
    cmp ebx, JPUNC_RBRACK
    je .edec
    cmp ebx, JPUNC_RBRACE
    je .erb
    cmp ebx, JPUNC_SEMI
    jne .enx
    test eax, eax
    jnz .enx
    call js_lex_next
    jmp .d
.erb:
    test eax, eax
    jz .d
.edec:
    test eax, eax
    jz .enx
    dec eax
    jmp .enx
.einc:
    inc eax
.enx:
    call js_lex_next
    test eax, eax
    jnz .el
    cmp dword [js_tok_had_nl], 1
    jne .el
.d:
    pop ebx
    pop eax
    ret

js_skip_paren:
    push eax
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_LPAREN
    jne .d
    xor eax, eax
.l:
    cmp dword [js_tok_type], JT_EOF
    je .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .nx
    cmp dword [js_tok_id], JPUNC_LPAREN
    jne .c1
    inc eax
    jmp .nx
.c1:
    cmp dword [js_tok_id], JPUNC_RPAREN
    jne .nx
    dec eax
    call js_lex_next
    test eax, eax
    jz .d
    jmp .l
.nx:
    call js_lex_next
    jmp .l
.d:
    pop eax
    ret

js_skip_paren_inner:
    push eax
    xor eax, eax
.l:
    cmp dword [js_tok_type], JT_EOF
    je .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .nx
    cmp dword [js_tok_id], JPUNC_LPAREN
    jne .c1
    inc eax
    jmp .nx
.c1:
    cmp dword [js_tok_id], JPUNC_RPAREN
    jne .nx
    test eax, eax
    jz .rp
    dec eax
    jmp .nx
.rp:
    call js_lex_next
    jmp .d
.nx:
    call js_lex_next
    jmp .l
.d:
    pop eax
    ret

js_skip_to_semi:
    push eax
    xor eax, eax
.l:
    cmp dword [js_tok_type], JT_EOF
    je .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .nx
    cmp dword [js_tok_id], JPUNC_LPAREN
    je .inc
    cmp dword [js_tok_id], JPUNC_RPAREN
    je .dec
    cmp dword [js_tok_id], JPUNC_SEMI
    jne .nx
    test eax, eax
    jnz .nx
    call js_lex_next
    jmp .d
.inc: inc eax
    jmp .nx
.dec: test eax, eax
    jz .nx
    dec eax
.nx: call js_lex_next
    jmp .l
.d: pop eax
    ret

js_skip_to_rbrace:
    push eax
    xor eax, eax
.l:
    cmp dword [js_tok_type], JT_EOF
    je .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .nx
    cmp dword [js_tok_id], JPUNC_LBRACE
    je .inc
    cmp dword [js_tok_id], JPUNC_RBRACE
    jne .nx
    test eax, eax
    jz .d
    dec eax
    jmp .nx
.inc: inc eax
.nx: call js_lex_next
    jmp .l
.d: pop eax
    ret

js_consume_semi:
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_SEMI
    jne .d
    call js_lex_next
.d: ret

js_expect_lparen:
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_LPAREN
    jne .d
    call js_lex_next
.d: ret
js_expect_rparen:
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_RPAREN
    jne .d
    call js_lex_next
.d: ret
js_expect_lbrace:
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_LBRACE
    jne .d
    call js_lex_next
.d: ret
js_expect_semi:
    jmp js_consume_semi
js_expect_colon:
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_COLON
    jne .d
    call js_lex_next
.d: ret

; Parse function definition AFTER 'function' keyword (or optional name)
; Returns EAX = fn_id; also binds in enclosing function env if named
js_parse_func_def:
    pushad
    mov ebx, [js_fn_cnt]
    cmp ebx, JS_FN_MAX
    jae .skip_only
    inc dword [js_fn_cnt]
    imul edi, ebx, JS_FN_SZ
    add edi, JS_FN_POOL
    mov dword [edi + JF_FLAGS], 0
    mov byte [edi + JF_NAME], 0
    mov eax, [js_cur_env]
    mov [edi + JF_ENV_ID], eax
    ; Optional name
    xor ebp, ebp                        ; name JS_STR*
    cmp dword [js_tok_type], JT_IDENT
    jne .params
    mov esi, [js_tok_ptr]
    mov ecx, [js_tok_len]
    call js_str_new
    mov ebp, eax
    push edi
    push esi
    add edi, JF_NAME
    mov esi, [js_tok_ptr]
    mov ecx, [js_tok_len]
    cmp ecx, 46
    jbe .ncp
    mov ecx, 46
.ncp:
    rep movsb
    mov byte [edi], 0
    pop esi
    pop edi
    call js_lex_next
.params:
    call js_expect_lparen
    mov eax, [js_tok_ptr]
    cmp dword [js_tok_type], JT_PUNCT
    jne .p_ok
    cmp dword [js_tok_id], JPUNC_RPAREN
    jne .p_ok
    mov [edi + JF_PARAMS_PTR], eax
    mov dword [edi + JF_PARAMS_LEN], 0
    call js_lex_next
    jmp .body
.p_ok:
    mov [edi + JF_PARAMS_PTR], eax
    call js_skip_paren_inner
    mov ecx, [js_lex_pos]
    sub ecx, eax
    mov [edi + JF_PARAMS_LEN], ecx
.body:
    cmp dword [js_tok_type], JT_PUNCT
    jne .done_bind
    cmp dword [js_tok_id], JPUNC_LBRACE
    jne .done_bind
    mov eax, [js_tok_ptr]
    inc eax
    mov [edi + JF_BODY_PTR], eax
    call js_skip_balanced_brace
    mov ecx, [js_lex_pos]
    sub ecx, eax
    dec ecx
    jns .bl_ok
    xor ecx, ecx
.bl_ok:
    mov [edi + JF_BODY_LEN], ecx
.done_bind:
    test ebp, ebp
    jz .ret_id
    mov dword [js_tmp_val1 + JV_TYPE], JST_FUNC
    mov dword [js_tmp_val1 + JV_AUX], 0
    mov [js_tmp_val1 + JV_DATA], ebx
    mov dword [js_tmp_val1 + JV_HI], 0
    mov eax, [js_cur_env]
    call js_find_func_env
    mov ecx, ebp
    mov edx, js_tmp_val1
    xor bl, bl
    call js_var_decl_str
.ret_id:
    mov [esp + 28], ebx
    popad
    ret
.skip_only:
    cmp dword [js_tok_type], JT_IDENT
    jne .sp2
    call js_lex_next
.sp2:
    call js_skip_paren
    call js_skip_balanced_brace
    xor eax, eax
    mov [esp + 28], eax
    popad
    ret

; ----------------------------------------------------------------------------
; Expression Evaluator (standard JS precedence)
; All functions take EDI = destination JS_VAL*
; ----------------------------------------------------------------------------
js_eval_expr:
    pushad
    inc dword [js_expr_depth]
    cmp dword [js_expr_depth], JS_MAX_EXPR_DEPTH
    jbe .ok
    mov esi, str_js_err_depth
    call js_throw_str_z
    jmp .out
.ok:
    call js_eval_assign
.cl:
    cmp dword [js_sig], JS_SIG_NONE
    jne .out
    cmp dword [js_tok_type], JT_PUNCT
    jne .out
    cmp dword [js_tok_id], JPUNC_COMMA
    jne .out
    call js_lex_next
    call js_eval_assign
    jmp .cl
.out:
    dec dword [js_expr_depth]
    popad
    ret

; Assignment & Arrow functions
; Clean assignment & arrow function evaluator (uses EBP frame for zero stack ambiguity)
js_eval_assign:
    pushad
    push ebp
    mov ebp, esp
    sub esp, 128
    ; [ebp-4]   = dst EDI
    ; [ebp-52]  = saved lexer 1 (start of LHS)
    ; [ebp-100] = saved lexer 2 (at assign op)
    ; [ebp-104] = assign op id
    ; [ebp-108] = lval kind (1=var, 2=prop, 0=none)
    ; [ebp-112] = lval obj_id
    ; [ebp-116] = lval key JS_STR*
    ; [ebp-120] = params_ptr / temp
    ; [ebp-124] = params_len / temp
    mov [ebp-4], edi

    ; 1. Arrow function: ident => ...
    cmp dword [js_tok_type], JT_IDENT
    jne .try_paren_arrow
    lea edi, [ebp-52]
    call js_lex_save
    mov eax, [js_tok_ptr]
    mov [ebp-120], eax
    mov ecx, [js_tok_len]
    mov [ebp-124], ecx
    call js_lex_next
    cmp dword [js_tok_type], JT_PUNCT
    jne .not_ia
    cmp dword [js_tok_id], JPUNC_ARROW
    jne .not_ia
    mov eax, [ebp-120]
    mov ecx, [ebp-124]
    mov edi, [ebp-4]
    call js_parse_arrow_fn
    jmp .ret
.not_ia:
    lea esi, [ebp-52]
    call js_lex_restore
    jmp .try_lhs

.try_paren_arrow:
    cmp dword [js_tok_type], JT_PUNCT
    jne .try_lhs
    cmp dword [js_tok_id], JPUNC_LPAREN
    jne .try_lhs
    lea edi, [ebp-52]
    call js_lex_save
    mov eax, [js_tok_ptr]
    inc eax
    mov [ebp-120], eax
    call js_skip_paren
    cmp dword [js_tok_type], JT_PUNCT
    jne .not_pa
    cmp dword [js_tok_id], JPUNC_ARROW
    jne .not_pa
    mov ecx, [js_lex_pos]
    sub ecx, eax
    mov [ebp-124], ecx
    ; Compute params len accurately as (rparen - (lparen+1))
    lea esi, [ebp-52]
    call js_lex_restore
    call js_skip_paren_len              ; returns EAX = inner_ptr, ECX = inner_len
    mov edi, [ebp-4]
    call js_parse_arrow_fn
    jmp .ret
.not_pa:
    lea esi, [ebp-52]
    call js_lex_restore

.try_lhs:
    lea edi, [ebp-52]
    call js_lex_save
    mov edi, [ebp-4]
    call js_eval_ternary
    cmp dword [js_sig], JS_SIG_NONE
    jne .ret
    cmp dword [js_tok_type], JT_PUNCT
    jne .ret
    mov eax, [js_tok_id]
    cmp eax, JPUNC_EQ
    je .is_as
    cmp eax, JPUNC_PLUSEQ
    je .is_as
    cmp eax, JPUNC_MINUSEQ
    je .is_as
    cmp eax, JPUNC_STAREQ
    je .is_as
    cmp eax, JPUNC_SLASHEQ
    je .is_as
    cmp eax, JPUNC_PCTEQ
    je .is_as
    cmp eax, JPUNC_AMPEQ
    je .is_as
    cmp eax, JPUNC_PIPEEQ
    je .is_as
    cmp eax, JPUNC_CARETEQ
    je .is_as
    jmp .ret

.is_as:
    mov [ebp-104], eax
    lea edi, [ebp-100]
    call js_lex_save
    ; Re-parse LHS target from saved start
    lea esi, [ebp-52]
    call js_lex_restore
    call js_capture_lvalue              ; ECX=kind, EAX=obj, EBX=key_str
    mov [ebp-108], ecx
    mov [ebp-112], eax
    mov [ebp-116], ebx
    ; Restore to assignment op and advance past it
    lea esi, [ebp-100]
    call js_lex_restore
    call js_lex_next
    ; Evaluate RHS into stack temp
    sub esp, 16
    mov edi, esp
    call js_eval_assign
    cmp dword [js_sig], JS_SIG_NONE
    jne .as_pop
    mov eax, [ebp-104]
    cmp eax, JPUNC_EQ
    je .as_write
    ; Compound assign: apply op to ([ebp-4], [esp]) -> [esp]
    mov esi, [ebp-4]
    mov edi, esp
    call js_apply_compound_op
.as_write:
    mov ecx, [ebp-108]
    mov eax, [ebp-112]
    mov ebx, [ebp-116]
    mov edx, esp
    call js_write_lvalue
    ; Result of assignment expression is RHS value
    mov esi, esp
    mov edi, [ebp-4]
    call js_val_copy
.as_pop:
    add esp, 16
.ret:
    mov esp, ebp
    pop ebp
    popad
    ret

; Skips from current '(' to matching ')', returns EAX = inner_ptr, ECX = inner_len
js_skip_paren_len:
    push ebx
    mov eax, [js_tok_ptr]
    inc eax
    xor ebx, ebx
.l:
    cmp dword [js_tok_type], JT_EOF
    je .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .nx
    cmp dword [js_tok_id], JPUNC_LPAREN
    jne .c1
    inc ebx
    jmp .nx
.c1:
    cmp dword [js_tok_id], JPUNC_RPAREN
    jne .nx
    dec ebx
    jnz .nx
    mov ecx, [js_tok_ptr]
    sub ecx, eax
    call js_lex_next
    pop ebx
    ret
.nx:
    call js_lex_next
    jmp .l
.d:
    xor ecx, ecx
    pop ebx
    ret

; Apply compound assignment op EAX to LHS=ESI, RHS=EDI, storing result at EDI
js_apply_compound_op:
    pushad
    cmp eax, JPUNC_PLUSEQ
    je .add
    cmp eax, JPUNC_MINUSEQ
    je .sub
    cmp eax, JPUNC_STAREQ
    je .mul
    cmp eax, JPUNC_SLASHEQ
    je .div
    cmp eax, JPUNC_PCTEQ
    je .mod
    cmp eax, JPUNC_AMPEQ
    je .and
    cmp eax, JPUNC_PIPEEQ
    je .or
    cmp eax, JPUNC_CARETEQ
    je .xor
    jmp .d
.add:
    call js_add_vals
    jmp .d
.sub:
    call js_val_to_num
    push esi
    mov esi, edi
    call js_val_to_num
    pop esi
    fsubp st1, st0
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .d
.mul:
    call js_val_to_num
    push esi
    mov esi, edi
    call js_val_to_num
    pop esi
    fmulp st1, st0
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .d
.div:
    call js_val_to_num
    push esi
    mov esi, edi
    call js_val_to_num
    pop esi
    fdivp st1, st0
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .d
.mod:
    call js_val_to_num
    push esi
    mov esi, edi
    call js_val_to_num
    pop esi
    fxch st1
.fmod_l:
    fprem
    fstsw ax
    sahf
    jp .fmod_l
    fstp st1
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .d
.and:
    call js_val_to_int32
    mov ebx, eax
    mov esi, edi
    call js_val_to_int32
    and eax, ebx
    jmp .int_out
.or:
    call js_val_to_int32
    mov ebx, eax
    mov esi, edi
    call js_val_to_int32
    or eax, ebx
    jmp .int_out
.xor:
    call js_val_to_int32
    mov ebx, eax
    mov esi, edi
    call js_val_to_int32
    xor eax, ebx
.int_out:
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
.d:
    popad
    ret

; Capture lvalue starting at current token -> ECX=kind (0=none, 1=var, 2=prop), EAX=obj_id, EBX=key JS_STR*
js_capture_lvalue:
    push ebp
    mov ebp, esp
    sub esp, 32
    ; [ebp-4]  = kind
    ; [ebp-8]  = obj_id
    ; [ebp-12] = key_str
    mov dword [ebp-4], 0
    mov dword [ebp-8], 0
    mov dword [ebp-12], 0
    cmp dword [js_tok_type], JT_IDENT
    jne .chk_this
    mov esi, [js_tok_ptr]
    mov ecx, [js_tok_len]
    call js_str_new
    mov [ebp-12], eax
    mov dword [ebp-4], 1
    call js_lex_next
    jmp .chain
.chk_this:
    cmp dword [js_tok_type], JT_KW
    jne .done
    cmp dword [js_tok_id], JKW_THIS
    jne .done
    call js_lex_next
    cmp dword [js_cur_this + JV_TYPE], JST_OBJ
    jne .done
    mov eax, [js_cur_this + JV_DATA]
    mov [ebp-8], eax
    mov dword [ebp-4], 3                ; base obj ready
.chain:
    cmp dword [js_tok_type], JT_PUNCT
    jne .done
    mov eax, [js_tok_id]
    cmp eax, JPUNC_DOT
    je .dot
    cmp eax, JPUNC_LBRACK
    je .brk
    cmp eax, JPUNC_LPAREN
    je .call
    jmp .done
.call:
    ; Resolve current lvalue as callee, parse args, invoke, continue chain if result is JST_OBJ
    sub esp, 32                         ; [esp+0]=callee(16), [esp+16]=this(16)
    mov dword [esp+16+JV_TYPE], JST_OBJ
    mov eax, [js_global_obj]
    mov [esp+16+JV_DATA], eax
    cmp dword [ebp-4], 1
    jne .c_p
    mov ecx, [ebp-12]
    mov edi, esp
    call js_var_get
    jmp .c_args
.c_p:
    cmp dword [ebp-4], 2
    jne .c_bad
    mov eax, [ebp-8]
    mov [esp+16+JV_DATA], eax
    mov ecx, [ebp-12]
    mov edi, esp
    call js_obj_get
.c_args:
    call js_lex_next                    ; skip '('
    mov ebx, [js_sp]
    xor ecx, ecx
.cal:
    cmp dword [js_tok_type], JT_PUNCT
    jne .cae
    cmp dword [js_tok_id], JPUNC_RPAREN
    je .cac
.cae:
    sub esp, 16
    mov edi, esp
    call js_eval_assign
    mov esi, esp
    call js_push_val
    add esp, 16
    inc ecx
    cmp dword [js_tok_type], JT_PUNCT
    jne .cac
    cmp dword [js_tok_id], JPUNC_COMMA
    jne .cac
    call js_lex_next
    jmp .cal
.cac:
    call js_expect_rparen
    mov esi, esp                        ; callee
    lea edx, [esp+16]                   ; this
    push ebx
    shl ebx, 4
    lea eax, [JS_EVAL_STACK + ebx]
    mov edi, esp
    add edi, 4                          ; overwrite callee slot with result
    call js_call_value
    pop ebx
    mov [js_sp], ebx
    mov eax, [esp + JV_TYPE]
    mov ebx, [esp + JV_DATA]
    add esp, 32
    cmp eax, JST_OBJ
    jne .bad
    mov [ebp-8], ebx
    mov dword [ebp-4], 3
    jmp .chain
.c_bad:
    add esp, 32
    jmp .bad
.dot:
    ; Resolve previous target to object
    call .resolve_base_obj
    jc .d_ok
    jmp .done
.d_ok:
    mov [ebp-8], eax
    call js_lex_next
    cmp dword [js_tok_type], JT_IDENT
    je .d_id
    cmp dword [js_tok_type], JT_KW
    jne .bad
.d_id:
    mov esi, [js_tok_ptr]
    mov ecx, [js_tok_len]
    call js_str_new
    mov [ebp-12], eax
    mov dword [ebp-4], 2
    call js_lex_next
    jmp .chain
.brk:
    call .resolve_base_obj
    jnc .bad
    mov [ebp-8], eax
    call js_lex_next
    sub esp, 16
    mov edi, esp
    call js_eval_expr
    mov esi, esp
    call js_val_to_str
    add esp, 16
    mov [ebp-12], eax
    mov dword [ebp-4], 2
    cmp dword [js_tok_type], JT_PUNCT
    jne .chain
    cmp dword [js_tok_id], JPUNC_RBRACK
    jne .chain
    call js_lex_next
    jmp .chain
.bad:
    mov dword [ebp-4], 0
.done:
    mov ecx, [ebp-4]
    cmp ecx, 3
    jne .ret_ok
    xor ecx, ecx
.ret_ok:
    mov eax, [ebp-8]
    mov ebx, [ebp-12]
    mov esp, ebp
    pop ebp
    ret
.resolve_base_obj:
    cmp dword [ebp-4], 3
    jne .rb1
    mov eax, [ebp-8]
    stc
    ret
.rb1:
    cmp dword [ebp-4], 1
    jne .rb2
    mov ecx, [ebp-12]
    mov edi, js_tmp_val2
    call js_var_get
    jmp .rb_chk
.rb2:
    cmp dword [ebp-4], 2
    jne .rb_no
    mov eax, [ebp-8]
    mov ecx, [ebp-12]
    mov edi, js_tmp_val2
    call js_obj_get
.rb_chk:
    cmp dword [js_tmp_val2 + JV_TYPE], JST_OBJ
    jne .rb_no
    mov eax, [js_tmp_val2 + JV_DATA]
    stc
    ret
.rb_no:
    clc
    ret

; Write EDX (JS_VAL*) to lvalue ECX=kind, EAX=obj_id, EBX=key JS_STR*
js_write_lvalue:
    cmp dword [js_skip_exec], 0
    jne .sk_w
    cmp ecx, 1
    je .var
    cmp ecx, 2
    je .prop
.sk_w:
    ret
.var:
    mov ecx, ebx
    call js_var_set
    ret
.prop:
    mov ecx, ebx
    call js_obj_set
    ret

; Clean arrow parser: EAX = params_ptr, ECX = params_len, current tok = '=>', EDI = dst JS_VAL*
js_parse_arrow_fn:
    pushad
    push eax
    push ecx
    call js_lex_next                    ; skip '=>'
    mov ebx, [js_fn_cnt]
    cmp ebx, JS_FN_MAX
    jae .skip
    inc dword [js_fn_cnt]
    imul esi, ebx, JS_FN_SZ
    add esi, JS_FN_POOL
    pop ecx
    pop eax
    mov [esi + JF_PARAMS_PTR], eax
    mov [esi + JF_PARAMS_LEN], ecx
    mov eax, [js_cur_env]
    mov [esi + JF_ENV_ID], eax
    mov byte [esi + JF_NAME], 0
    cmp dword [js_tok_type], JT_PUNCT
    jne .expr_b
    cmp dword [js_tok_id], JPUNC_LBRACE
    jne .expr_b
    mov dword [esi + JF_FLAGS], 0
    mov eax, [js_tok_ptr]
    inc eax
    mov [esi + JF_BODY_PTR], eax
    call js_skip_balanced_brace
    mov ecx, [js_lex_pos]
    sub ecx, eax
    dec ecx
    jns .bl
    xor ecx, ecx
.bl:
    mov [esi + JF_BODY_LEN], ecx
    jmp .out
.expr_b:
    mov dword [esi + JF_FLAGS], 1       ; arrow expression body
    mov eax, [js_tok_ptr]
    mov [esi + JF_BODY_PTR], eax
    call js_skip_arrow_expr
    mov ecx, [js_tok_ptr]
    sub ecx, eax
    mov [esi + JF_BODY_LEN], ecx
.out:
    mov dword [edi + JV_TYPE], JST_FUNC
    mov dword [edi + JV_AUX], 0
    mov [edi + JV_DATA], ebx
    mov dword [edi + JV_HI], 0
    popad
    ret
.skip:
    add esp, 8
    mov dword [edi + JV_TYPE], JST_UNDEF
    popad
    ret

; Skip arrow expression body (stops at ',' ';' ')' ']' '}' at depth 0)
js_skip_arrow_expr:
    push eax
    push ebx
    xor eax, eax
.l:
    cmp dword [js_tok_type], JT_EOF
    je .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .nx
    mov ebx, [js_tok_id]
    cmp ebx, JPUNC_LPAREN
    je .i
    cmp ebx, JPUNC_LBRACK
    je .i
    cmp ebx, JPUNC_LBRACE
    je .i
    cmp ebx, JPUNC_RPAREN
    je .c
    cmp ebx, JPUNC_RBRACK
    je .c
    cmp ebx, JPUNC_RBRACE
    je .c
    cmp ebx, JPUNC_COMMA
    je .z
    cmp ebx, JPUNC_SEMI
    je .z
    jmp .nx
.i: inc eax
    jmp .nx
.c: test eax, eax
    jz .d
    dec eax
    jmp .nx
.z: test eax, eax
    jz .d
.nx: call js_lex_next
    jmp .l
.d: pop ebx
    pop eax
    ret

; Ternary ? :
js_eval_ternary:
    pushad
    call js_eval_nullish
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_QMARK
    jne .d
    mov esi, edi
    call js_val_to_bool
    push eax
    call js_lex_next
    pop eax
    test al, al
    jz .f
    call js_eval_assign
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_COLON
    jne .d
    call js_lex_next
    sub esp, 16
    push edi
    inc dword [js_skip_exec]
    lea edi, [esp + 4]
    call js_eval_assign
    dec dword [js_skip_exec]
    pop edi
    add esp, 16
    jmp .d
.f:
    sub esp, 16
    push edi
    inc dword [js_skip_exec]
    lea edi, [esp + 4]
    call js_eval_assign
    dec dword [js_skip_exec]
    pop edi
    add esp, 16
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_COLON
    jne .d
    call js_lex_next
    call js_eval_assign
.d:
    popad
    ret

js_eval_nullish:
    pushad
    call js_eval_or
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_QQ
    jne .d
    call js_lex_next
    mov eax, [edi + JV_TYPE]
    cmp eax, JST_NULL
    je .rhs
    cmp eax, JST_UNDEF
    je .rhs
    sub esp, 16
    push edi
    inc dword [js_skip_exec]
    lea edi, [esp + 4]
    call js_eval_or
    dec dword [js_skip_exec]
    pop edi
    add esp, 16
    jmp .l
.rhs:
    call js_eval_or
    jmp .l
.d:
    popad
    ret

js_eval_or:
    pushad
    call js_eval_and
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_OROR
    jne .d
    call js_lex_next
    mov esi, edi
    call js_val_to_bool
    test al, al
    jnz .sk
    call js_eval_and
    jmp .l
.sk:
    sub esp, 16
    push edi
    inc dword [js_skip_exec]
    lea edi, [esp + 4]
    call js_eval_and
    dec dword [js_skip_exec]
    pop edi
    add esp, 16
    jmp .l
.d:
    popad
    ret

js_eval_and:
    pushad
    call js_eval_bitor
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_ANDAND
    jne .d
    call js_lex_next
    mov esi, edi
    call js_val_to_bool
    test al, al
    jz .sk
    call js_eval_bitor
    jmp .l
.sk:
    sub esp, 16
    push edi
    inc dword [js_skip_exec]
    lea edi, [esp + 4]
    call js_eval_bitor
    dec dword [js_skip_exec]
    pop edi
    add esp, 16
    jmp .l
.d:
    popad
    ret

js_eval_bitor:
    push ebp
    mov ebp, esp
    sub esp, 24
    mov [ebp-4], edi
    call js_eval_bitxor
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_PIPE
    jne .d
    call js_lex_next
    mov esi, [ebp-4]
    call js_val_to_int32
    mov [ebp-8], eax
    lea edi, [ebp-24]
    call js_eval_bitxor
    lea esi, [ebp-24]
    call js_val_to_int32
    or eax, [ebp-8]
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    mov edi, [ebp-4]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .l
.d:
    mov esp, ebp
    pop ebp
    ret

js_eval_bitxor:
    push ebp
    mov ebp, esp
    sub esp, 24
    mov [ebp-4], edi
    call js_eval_bitand
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_CARET
    jne .d
    call js_lex_next
    mov esi, [ebp-4]
    call js_val_to_int32
    mov [ebp-8], eax
    lea edi, [ebp-24]
    call js_eval_bitand
    lea esi, [ebp-24]
    call js_val_to_int32
    xor eax, [ebp-8]
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    mov edi, [ebp-4]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .l
.d:
    mov esp, ebp
    pop ebp
    ret

js_eval_bitand:
    push ebp
    mov ebp, esp
    sub esp, 24
    mov [ebp-4], edi
    call js_eval_eq
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    cmp dword [js_tok_id], JPUNC_AMP
    jne .d
    call js_lex_next
    mov esi, [ebp-4]
    call js_val_to_int32
    mov [ebp-8], eax
    lea edi, [ebp-24]
    call js_eval_eq
    lea esi, [ebp-24]
    call js_val_to_int32
    and eax, [ebp-8]
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    mov edi, [ebp-4]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .l
.d:
    mov esp, ebp
    pop ebp
    ret

js_eval_eq:
    push ebp
    mov ebp, esp
    sub esp, 24
    mov [ebp-4], edi
    call js_eval_rel
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    mov eax, [js_tok_id]
    cmp eax, JPUNC_EQEQ
    je .go
    cmp eax, JPUNC_BANGEQ
    je .go
    cmp eax, JPUNC_EQEQEQ
    je .go
    cmp eax, JPUNC_BANGEQEQ
    je .go
    jmp .d
.go:
    mov [ebp-8], eax
    call js_lex_next
    lea edi, [ebp-24]
    call js_eval_rel
    mov esi, [ebp-4]
    lea edi, [ebp-24]
    mov eax, [ebp-8]
    cmp eax, JPUNC_EQEQEQ
    je .seq
    cmp eax, JPUNC_BANGEQEQ
    je .sne
    call js_vals_loose_eq
    setc al
    cmp dword [ebp-8], JPUNC_BANGEQ
    jne .st
    xor al, 1
    jmp .st
.seq:
    call js_vals_strict_eq
    setc al
    jmp .st
.sne:
    call js_vals_strict_eq
    setnc al
.st:
    movzx eax, al
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], eax
    jmp .l
.d:
    mov esp, ebp
    pop ebp
    ret

; Strict equality: ESI vs EDI -> CF=1 if equal
js_vals_strict_eq:
    pushad
    mov eax, [esi + JV_TYPE]
    cmp eax, [edi + JV_TYPE]
    jne .no
    cmp eax, JST_UNDEF
    je .yes
    cmp eax, JST_NULL
    je .yes
    cmp eax, JST_BOOL
    je .dw
    cmp eax, JST_OBJ
    je .dw
    cmp eax, JST_FUNC
    je .dw
    cmp eax, JST_NATIVE
    je .dw
    cmp eax, JST_STR
    jne .num
    mov eax, [esi + JV_DATA]
    mov ebx, [edi + JV_DATA]
    call js_str_eq
    jc .yes
    jmp .no
.dw:
    mov eax, [esi + JV_DATA]
    cmp eax, [edi + JV_DATA]
    je .yes
    jmp .no
.num:
    fld qword [esi + JV_DATA]
    fld qword [edi + JV_DATA]
    fucomip st1
    fstp st0
    jp .no                              ; NaN != NaN!
    je .yes
.no:
    popad
    clc
    ret
.yes:
    popad
    stc
    ret

; Loose equality (==): null==undefined, num==str, bool->num
js_vals_loose_eq:
    pushad
    mov eax, [esi + JV_TYPE]
    mov ebx, [edi + JV_TYPE]
    cmp eax, ebx
    je .same
    cmp eax, JST_NULL
    jne .c1
    cmp ebx, JST_UNDEF
    je .yes
.c1:
    cmp eax, JST_UNDEF
    jne .c2
    cmp ebx, JST_NULL
    je .yes
.c2:
    ; Compare as numbers if either is num/bool
    cmp eax, JST_NUM
    je .as_num
    cmp ebx, JST_NUM
    je .as_num
    cmp eax, JST_BOOL
    je .as_num
    cmp ebx, JST_BOOL
    je .as_num
    jmp .no
.as_num:
    call js_val_to_num
    push esi
    mov esi, edi
    call js_val_to_num
    pop esi
    fucomip st1
    fstp st0
    jp .no
    je .yes
    jmp .no
.same:
    call js_vals_strict_eq
    jc .yes
.no:
    popad
    clc
    ret
.yes:
    popad
    stc
    ret

js_eval_rel:
    push ebp
    mov ebp, esp
    sub esp, 24
    mov [ebp-4], edi
    call js_eval_shift
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .chk_in
    mov eax, [js_tok_id]
    cmp eax, JPUNC_LT
    je .go
    cmp eax, JPUNC_LE
    je .go
    cmp eax, JPUNC_GT
    je .go
    cmp eax, JPUNC_GE
    je .go
    jmp .d
.chk_in:
    cmp dword [js_tok_type], JT_KW
    jne .d
    cmp dword [js_tok_id], JKW_IN
    jne .d
    mov eax, 99                         ; 'in'
.go:
    mov [ebp-8], eax
    call js_lex_next
    lea edi, [ebp-24]
    call js_eval_shift
    mov esi, [ebp-4]
    lea edi, [ebp-24]
    cmp dword [ebp-8], 99
    jne .cmp_op
    ; key in obj
    xor eax, eax
    cmp dword [edi + JV_TYPE], JST_OBJ
    jne .st
    call js_val_to_str
    mov ecx, eax
    mov eax, [edi + JV_DATA]
    push edi
    mov edi, js_tmp_val1
    call js_obj_get
    pop edi
    setc al
    movzx eax, al
    jmp .st
.cmp_op:
    ; String vs numeric compare
    cmp dword [esi + JV_TYPE], JST_STR
    jne .num_cmp
    cmp dword [edi + JV_TYPE], JST_STR
    jne .num_cmp
    mov eax, [esi + JV_DATA]
    mov ebx, [edi + JV_DATA]
    push esi
    push edi
    lea esi, [eax + JS_STR_DATA]
    lea edi, [ebx + JS_STR_DATA]
.scl:
    mov cl, [esi]
    mov ch, [edi]
    cmp cl, ch
    jne .scd
    test cl, cl
    jz .scd
    inc esi
    inc edi
    jmp .scl
.scd:
    pop edi
    pop esi
    movzx ecx, cl
    movzx edx, ch
    cmp ecx, edx
    mov eax, [ebp-8]
    jl .s_lt
    je .s_eq
    cmp eax, JPUNC_GT
    je .ret_t
    cmp eax, JPUNC_GE
    je .ret_t
    jmp .ret_f
.s_lt:
    cmp eax, JPUNC_LT
    je .ret_t
    cmp eax, JPUNC_LE
    je .ret_t
    jmp .ret_f
.s_eq:
    cmp eax, JPUNC_LE
    je .ret_t
    cmp eax, JPUNC_GE
    je .ret_t
    jmp .ret_f
.num_cmp:
    call js_val_to_num                  ; ST(1) = LHS
    push esi
    mov esi, edi
    call js_val_to_num                  ; ST(0) = RHS
    pop esi
    fxch st1                            ; ST(0)=LHS, ST(1)=RHS
    fucomip st1                         ; compare LHS vs RHS
    fstp st0
    jp .ret_f                           ; NaN always false!
    mov eax, [ebp-8]
    jb .n_lt
    je .n_eq
    cmp eax, JPUNC_GT
    je .ret_t
    cmp eax, JPUNC_GE
    je .ret_t
    jmp .ret_f
.n_lt:
    cmp eax, JPUNC_LT
    je .ret_t
    cmp eax, JPUNC_LE
    je .ret_t
    jmp .ret_f
.n_eq:
    cmp eax, JPUNC_LE
    je .ret_t
    cmp eax, JPUNC_GE
    je .ret_t
.ret_f:
    xor eax, eax
    jmp .st
.ret_t:
    mov eax, 1
.st:
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], eax
    jmp .l
.d:
    mov esp, ebp
    pop ebp
    ret

js_eval_shift:
    push ebp
    mov ebp, esp
    sub esp, 32
    mov [ebp-4], edi
    call js_eval_add
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    mov eax, [js_tok_id]
    cmp eax, JPUNC_SHL
    je .go
    cmp eax, JPUNC_SHR
    je .go
    cmp eax, JPUNC_USHR
    je .go
    jmp .d
.go:
    mov [ebp-8], eax
    call js_lex_next
    mov esi, [ebp-4]
    call js_val_to_int32
    mov [ebp-12], eax
    lea edi, [ebp-28]
    call js_eval_add
    lea esi, [ebp-28]
    call js_val_to_int32
    mov ecx, eax
    and ecx, 31
    mov eax, [ebp-12]
    cmp dword [ebp-8], JPUNC_SHL
    jne .c1
    shl eax, cl
    jmp .st
.c1:
    cmp dword [ebp-8], JPUNC_SHR
    jne .c2
    sar eax, cl
    jmp .st
.c2:
    shr eax, cl
.st:
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    mov edi, [ebp-4]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .l
.d:
    mov esp, ebp
    pop ebp
    ret

js_add_vals:
    ; LHS = ESI, RHS = EDI -> result stored at EDI
    pushad
    cmp dword [esi + JV_TYPE], JST_STR
    je .str
    cmp dword [edi + JV_TYPE], JST_STR
    je .str
    call js_val_to_num
    push esi
    mov esi, edi
    call js_val_to_num
    pop esi
    faddp st1, st0
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    popad
    ret
.str:
    call js_val_to_str
    mov ebx, eax
    push esi
    mov esi, edi
    call js_val_to_str
    pop esi
    xchg eax, ebx
    call js_str_concat
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    popad
    ret

js_eval_add:
    push ebp
    mov ebp, esp
    sub esp, 24
    mov [ebp-4], edi
    call js_eval_mul
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    mov eax, [js_tok_id]
    cmp eax, JPUNC_PLUS
    je .go
    cmp eax, JPUNC_MINUS
    je .go
    jmp .d
.go:
    mov [ebp-8], eax
    call js_lex_next
    lea edi, [ebp-24]
    call js_eval_mul
    mov esi, [ebp-4]
    lea edi, [ebp-24]
    cmp dword [ebp-8], JPUNC_PLUS
    jne .sub
    call js_add_vals
    jmp .cp
.sub:
    call js_val_to_num
    push esi
    mov esi, edi
    call js_val_to_num
    pop esi
    fsubp st1, st0
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
.cp:
    lea esi, [ebp-24]
    mov edi, [ebp-4]
    call js_val_copy
    jmp .l
.d:
    mov esp, ebp
    pop ebp
    ret

js_eval_mul:
    push ebp
    mov ebp, esp
    sub esp, 24
    mov [ebp-4], edi
    call js_eval_unary
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    mov eax, [js_tok_id]
    cmp eax, JPUNC_STAR
    je .go
    cmp eax, JPUNC_SLASH
    je .go
    cmp eax, JPUNC_PCT
    je .go
    cmp eax, JPUNC_STARSTAR
    je .go
    jmp .d
.go:
    mov [ebp-8], eax
    call js_lex_next
    lea edi, [ebp-24]
    call js_eval_unary
    mov esi, [ebp-4]
    call js_val_to_num
    lea esi, [ebp-24]
    call js_val_to_num
    mov eax, [ebp-8]
    cmp eax, JPUNC_STAR
    jne .c1
    fmulp st1, st0
    jmp .st
.c1:
    cmp eax, JPUNC_SLASH
    jne .c2
    fdivp st1, st0
    jmp .st
.c2:
    cmp eax, JPUNC_PCT
    jne .c3
    fxch st1
.pml:
    fprem
    fstsw ax
    sahf
    jp .pml
    fstp st1
    jmp .st
.c3:
    call js_fpu_pow
.st:
    mov edi, [ebp-4]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .l
.d:
    mov esp, ebp
    pop ebp
    ret

; x87 pow(ST(1)=base, ST(0)=exp) -> ST(0)=result (pops both)
js_fpu_pow:
    ; Check integer exponent first for negative bases!
    sub esp, 16
    fst qword [esp]
    fld st1
    ftst
    fstsw ax
    sahf
    fstp st0
    ja .pos_base
    ; Non-positive base: use integer loop if small int exp
    fist dword [esp+8]
    fild dword [esp+8]
    fucomip st1
    jp .nan
    jne .nan
    fstp st0
    mov eax, [esp+8]
    test eax, eax
    jns .ipow
    neg eax
    mov ecx, 1
    jmp .ipl_go
.ipow:
    xor ecx, ecx
.ipl_go:
    fld1
.ipl:
    test eax, eax
    jz .ipd
    fmul st0, st1
    dec eax
    jmp .ipl
.ipd:
    fstp st1
    test ecx, ecx
    jz .out
    fld1
    fdivrp st1, st0
    jmp .out
.pos_base:
    ; 2^(exp * log2(base))
    fxch st1
    fyl2x
    fld st0
    frndint
    fsub st1, st0
    fxch st1
    f2xm1
    fld1
    faddp st1, st0
    fscale
    fstp st1
    jmp .out
.nan:
    fstp st0
    fstp st0
    fld qword [js_const_nan]
.out:
    add esp, 16
    ret

js_eval_unary:
    push ebp
    mov ebp, esp
    sub esp, 64
    mov [ebp-4], edi
    cmp dword [js_tok_type], JT_PUNCT
    jne .chk_kw
    mov eax, [js_tok_id]
    cmp eax, JPUNC_BANG
    je .u_not
    cmp eax, JPUNC_TILDE
    je .u_bnot
    cmp eax, JPUNC_MINUS
    je .u_neg
    cmp eax, JPUNC_PLUS
    je .u_pos
    cmp eax, JPUNC_PLUSPLUS
    je .u_pre
    cmp eax, JPUNC_MINUSMINUS
    je .u_pre
    jmp .post
.chk_kw:
    cmp dword [js_tok_type], JT_KW
    jne .post
    mov eax, [js_tok_id]
    cmp eax, JKW_TYPEOF
    je .u_typeof
    cmp eax, JKW_VOID
    je .u_void
    cmp eax, JKW_DELETE
    je .u_del
    jmp .post
.u_not:
    call js_lex_next
    call js_eval_unary
    mov esi, [ebp-4]
    call js_val_to_bool
    xor al, 1
    movzx eax, al
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], eax
    jmp .d
.u_bnot:
    call js_lex_next
    call js_eval_unary
    mov esi, [ebp-4]
    call js_val_to_int32
    not eax
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    mov edi, [ebp-4]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .d
.u_neg:
    call js_lex_next
    call js_eval_unary
    mov esi, [ebp-4]
    call js_val_to_num
    fchs
    mov edi, [ebp-4]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .d
.u_pos:
    call js_lex_next
    call js_eval_unary
    mov esi, [ebp-4]
    call js_val_to_num
    mov edi, [ebp-4]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .d
.u_pre:
    mov [ebp-8], eax
    call js_lex_next
    lea edi, [ebp-56]
    call js_lex_save
    mov edi, [ebp-4]
    call js_eval_unary
    mov esi, [ebp-4]
    call js_val_to_num
    cmp dword [ebp-8], JPUNC_PLUSPLUS
    jne .pm
    fld1
    faddp st1, st0
    jmp .ps
.pm:
    fld1
    fsubp st1, st0
.ps:
    mov edi, [ebp-4]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ; Write back
    lea edi, [ebp-56]
    ; Save current pos? Restore target & write
    lea esi, [ebp-56]
    call js_lex_restore
    call js_capture_lvalue
    mov edx, [ebp-4]
    call js_write_lvalue
    jmp .d
.u_typeof:
    call js_lex_next
    call js_eval_unary
    mov esi, [ebp-4]
    mov eax, [esi + JV_TYPE]
    mov esi, str_js_ty_undef
    cmp eax, JST_UNDEF
    je .ts
    mov esi, str_js_ty_obj
    cmp eax, JST_NULL
    je .ts
    cmp eax, JST_OBJ
    je .ts
    mov esi, str_js_ty_bool
    cmp eax, JST_BOOL
    je .ts
    mov esi, str_js_ty_num
    cmp eax, JST_NUM
    je .ts
    mov esi, str_js_ty_str
    cmp eax, JST_STR
    je .ts
    mov esi, str_js_ty_fn
.ts:
    call js_str_new_z
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    jmp .d
.u_void:
    call js_lex_next
    call js_eval_unary
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_UNDEF
    jmp .d
.u_del:
    call js_lex_next
    call js_capture_lvalue
    cmp ecx, 2
    jne .del_t
    mov ecx, ebx
    call js_obj_del
.del_t:
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_BOOL
    mov dword [edi + JV_DATA], 1
    jmp .d
.post:
    mov edi, [ebp-4]
    call js_eval_postfix
.d:
    mov esp, ebp
    pop ebp
    ret

; Postfix: primary followed by .prop, [expr], (args), ++, --
js_eval_postfix:
    push ebp
    mov ebp, esp
    sub esp, 128
    ; [ebp-4]   = dst EDI
    ; [ebp-20]  = receiver `this` JS_VAL (16 B)
    ; [ebp-68]  = saved start lexer (for ++ / --)
    ; [ebp-116] = saved end lexer
    ; [ebp-120] = saved op
    mov [ebp-4], edi
    ; Default `this` = global
    mov dword [ebp-20 + JV_TYPE], JST_OBJ
    mov eax, [js_global_obj]
    mov [ebp-20 + JV_DATA], eax
    lea edi, [ebp-68]
    call js_lex_save
    mov edi, [ebp-4]
    call js_eval_primary
.l:
    cmp dword [js_sig], JS_SIG_NONE
    jne .d
    cmp dword [js_tok_type], JT_PUNCT
    jne .d
    mov eax, [js_tok_id]
    cmp eax, JPUNC_DOT
    je .dot
    cmp eax, JPUNC_LBRACK
    je .brk
    cmp eax, JPUNC_LPAREN
    je .call
    cmp eax, JPUNC_PLUSPLUS
    je .incdec
    cmp eax, JPUNC_MINUSMINUS
    je .incdec
    jmp .d
.dot:
    call js_lex_next
    cmp dword [js_tok_type], JT_IDENT
    je .d_ok
    cmp dword [js_tok_type], JT_KW
    jne .d
.d_ok:
    mov esi, [js_tok_ptr]
    mov ecx, [js_tok_len]
    call js_str_new
    mov ecx, eax                        ; key JS_STR*
    call js_lex_next
    ; Save current val as receiver `this`
    mov esi, [ebp-4]
    lea edi, [ebp-20]
    call js_val_copy
    ; Dispatch property access on object or string
    call js_get_member
    jmp .l
.brk:
    call js_lex_next
    sub esp, 16
    mov edi, esp
    call js_eval_expr
    cmp dword [js_tok_type], JT_PUNCT
    jne .b_no
    cmp dword [js_tok_id], JPUNC_RBRACK
    jne .b_no
    call js_lex_next
.b_no:
    mov esi, esp
    call js_val_to_str
    mov ecx, eax
    add esp, 16
    mov esi, [ebp-4]
    lea edi, [ebp-20]
    call js_val_copy
    call js_get_member
    jmp .l
.call:
    call js_lex_next
    ; Parse argument list onto JS_EVAL_STACK
    mov ebx, [js_sp]                    ; base sp = argv start
    xor ecx, ecx                        ; argc
.al:
    cmp dword [js_tok_type], JT_PUNCT
    jne .ae
    cmp dword [js_tok_id], JPUNC_RPAREN
    je .ac
.ae:
    sub esp, 16
    mov edi, esp
    call js_eval_assign
    mov esi, esp
    call js_push_val
    add esp, 16
    inc ecx
    cmp dword [js_tok_type], JT_PUNCT
    jne .ac
    cmp dword [js_tok_id], JPUNC_COMMA
    jne .ac
    call js_lex_next
    jmp .al
.ac:
    call js_expect_rparen
    ; Call [ebp-4] with this=[ebp-20], argv=&JS_EVAL_STACK[ebx*16], argc=ECX
    mov esi, [ebp-4]
    lea edx, [ebp-20]
    push ebx
    shl ebx, 4
    lea eax, [JS_EVAL_STACK + ebx]
    mov edi, [ebp-4]
    call js_call_value
    pop ebx
    mov [js_sp], ebx                    ; pop args
    ; Reset receiver to global after call
    mov dword [ebp-20 + JV_TYPE], JST_OBJ
    mov eax, [js_global_obj]
    mov [ebp-20 + JV_DATA], eax
    jmp .l
.incdec:
    mov [ebp-120], eax
    call js_lex_next
    lea edi, [ebp-116]
    call js_lex_save
    ; Old value stays in [ebp-4]; compute new value in js_tmp_val1
    mov esi, [ebp-4]
    call js_val_to_num
    fst qword [esi + JV_DATA]
    mov dword [esi + JV_TYPE], JST_NUM
    cmp dword [ebp-120], JPUNC_PLUSPLUS
    jne .id_m
    fld1
    faddp st1, st0
    jmp .id_s
.id_m:
    fld1
    fsubp st1, st0
.id_s:
    fstp qword [js_tmp_val1 + JV_DATA]
    mov dword [js_tmp_val1 + JV_TYPE], JST_NUM
    ; Write back using saved start lexer
    lea esi, [ebp-68]
    call js_lex_restore
    call js_capture_lvalue
    mov edx, js_tmp_val1
    call js_write_lvalue
    lea esi, [ebp-116]
    call js_lex_restore
    jmp .d
.d:
    mov esp, ebp
    pop ebp
    ret

; js_get_member: [ebp-20]=base val, ECX=key JS_STR*, [ebp-4]=dst JS_VAL*
js_get_member:
    pushad
    mov esi, [ebp-20]
    mov eax, [ebp-20 + JV_TYPE]
    mov edi, [ebp-4]
    cmp eax, JST_OBJ
    je .obj
    cmp eax, JST_STR
    je .str
    cmp eax, JST_NUM
    je .num
    mov dword [edi + JV_TYPE], JST_UNDEF
    popad
    ret
.obj:
    mov eax, [ebp-20 + JV_DATA]
    call js_obj_get
    jc .d
    ; Check Array prototype methods if JSOK_ARRAY
    imul ebx, eax, JS_OBJ_SZ
    add ebx, JS_OBJ_POOL
    cmp dword [ebx + JO_KIND], JSOK_ARRAY
    jne .d
    lea esi, [ecx + JS_STR_DATA]
    call js_lookup_array_method
    jnc .d
    mov dword [edi + JV_TYPE], JST_NATIVE
    mov [edi + JV_DATA], eax
    jmp .d
.str:
    lea esi, [ecx + JS_STR_DATA]
    mov ebx, [ebp-20 + JV_DATA]
    ; .length?
    push edi
    mov edi, str_js_length
    call web_str_eq_ci
    pop edi
    jnc .s_idx
    fild dword [ebx + JS_STR_LEN]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .d
.s_idx:
    call js_parse_arr_idx
    jnc .s_meth
    cmp eax, [ebx + JS_STR_LEN]
    jae .s_und
    lea esi, [ebx + JS_STR_DATA + eax]
    mov ecx, 1
    call js_str_new
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    jmp .d
.s_und:
    mov dword [edi + JV_TYPE], JST_UNDEF
    jmp .d
.s_meth:
    call js_lookup_str_method
    jnc .d
    mov dword [edi + JV_TYPE], JST_NATIVE
    mov [edi + JV_DATA], eax
    jmp .d
.num:
    lea esi, [ecx + JS_STR_DATA]
    push edi
    mov edi, str_js_tofixed
    call web_str_eq_ci
    pop edi
    jnc .n_ts
    mov dword [edi + JV_TYPE], JST_NATIVE
    mov dword [edi + JV_DATA], jsn_num_tofixed
    jmp .d
.n_ts:
    push edi
    mov edi, str_js_tostring
    call web_str_eq_ci
    pop edi
    jnc .d
    mov dword [edi + JV_TYPE], JST_NATIVE
    mov dword [edi + JV_DATA], jsn_val_tostring
.d:
    popad
    ret

; Primary expressions
js_eval_primary:
    push ebp
    mov ebp, esp
    sub esp, 24
    mov [ebp-4], edi
    mov eax, [js_tok_type]
    cmp eax, JT_NUM
    je .p_num
    cmp eax, JT_STR
    je .p_str
    cmp eax, JT_IDENT
    je .p_id
    cmp eax, JT_KW
    je .p_kw
    cmp eax, JT_PUNCT
    je .p_punct
.p_undef:
    mov dword [edi + JV_TYPE], JST_UNDEF
    mov dword [edi + JV_DATA], 0
    mov esp, ebp
    pop ebp
    ret
.p_num:
    mov eax, [js_tok_val_lo]
    mov [edi + JV_DATA], eax
    mov eax, [js_tok_val_hi]
    mov [edi + JV_HI], eax
    mov dword [edi + JV_TYPE], JST_NUM
    call js_lex_next
    jmp .out
.p_str:
    mov eax, [js_tok_str_ptr]
    mov [edi + JV_DATA], eax
    mov dword [edi + JV_TYPE], JST_STR
    call js_lex_next
    jmp .out
.p_id:
    mov esi, [js_tok_ptr]
    mov ecx, [js_tok_len]
    call js_str_new
    mov ecx, eax
    call js_lex_next
    mov edi, [ebp-4]
    call js_var_get
    jmp .out
.p_kw:
    mov eax, [js_tok_id]
    cmp eax, JKW_TRUE
    je .k_true
    cmp eax, JKW_FALSE
    je .k_false
    cmp eax, JKW_NULL
    je .k_null
    cmp eax, JKW_UNDEFINED
    je .k_undef
    cmp eax, JKW_THIS
    je .k_this
    cmp eax, JKW_FUNCTION
    je .k_fn
    cmp eax, JKW_NEW
    je .k_new
    jmp .p_undef
.k_true:
    mov dword [edi + JV_TYPE], JST_BOOL
    mov dword [edi + JV_DATA], 1
    call js_lex_next
    jmp .out
.k_false:
    mov dword [edi + JV_TYPE], JST_BOOL
    mov dword [edi + JV_DATA], 0
    call js_lex_next
    jmp .out
.k_null:
    mov dword [edi + JV_TYPE], JST_NULL
    mov dword [edi + JV_DATA], 0
    call js_lex_next
    jmp .out
.k_undef:
    mov dword [edi + JV_TYPE], JST_UNDEF
    mov dword [edi + JV_DATA], 0
    call js_lex_next
    jmp .out
.k_this:
    mov esi, js_cur_this
    call js_val_copy
    call js_lex_next
    jmp .out
.k_fn:
    call js_lex_next
    call js_parse_func_def
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_FUNC
    mov [edi + JV_DATA], eax
    jmp .out
.k_new:
    call js_lex_next
    ; Support `new Date()`, `new Array(...)`, `new Object()`
    cmp dword [js_tok_type], JT_IDENT
    jne .p_undef
    mov esi, [js_tok_ptr]
    mov ecx, [js_tok_len]
    call js_str_new
    mov ebx, eax
    call js_lex_next
    ; Skip optional (...)
    cmp dword [js_tok_type], JT_PUNCT
    jne .new_go
    cmp dword [js_tok_id], JPUNC_LPAREN
    jne .new_go
    call js_skip_paren
.new_go:
    cmp dword [js_skip_exec], 0
    jne .p_undef
    lea esi, [ebx + JS_STR_DATA]
    mov edi, str_js_date
    call web_str_eq_ci
    jnc .new_arr
    call js_dom_new_date
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_OBJ
    mov [edi + JV_DATA], eax
    jmp .out
.new_arr:
    mov edi, str_js_array
    call web_str_eq_ci
    mov eax, JSOK_ARRAY
    jc .new_mk
    mov eax, JSOK_PLAIN
.new_mk:
    call js_obj_new
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_OBJ
    mov [edi + JV_DATA], eax
    jmp .out
.p_punct:
    mov eax, [js_tok_id]
    cmp eax, JPUNC_LPAREN
    je .p_paren
    cmp eax, JPUNC_LBRACK
    je .p_arr
    cmp eax, JPUNC_LBRACE
    je .p_obj
    jmp .p_undef
.p_paren:
    call js_lex_next
    mov edi, [ebp-4]
    call js_eval_expr
    call js_expect_rparen
    jmp .out
.p_arr:
    call js_lex_next
    mov eax, JSOK_ARRAY
    call js_obj_new
    mov [ebp-8], eax
    xor ebx, ebx
.ar_l:
    cmp dword [js_tok_type], JT_EOF
    je .ar_d
    cmp dword [js_tok_type], JT_PUNCT
    jne .ar_e
    cmp dword [js_tok_id], JPUNC_RBRACK
    je .ar_end
.ar_e:
    sub esp, 16
    mov edi, esp
    call js_eval_assign
    mov eax, ebx
    mov edi, js_num_fmt_buf
    call fmt_dec
    mov esi, js_num_fmt_buf
    call js_str_new_z
    mov ecx, eax
    mov eax, [ebp-8]
    mov edx, esp
    call js_obj_set
    add esp, 16
    inc ebx
    cmp dword [js_tok_type], JT_PUNCT
    jne .ar_d
    cmp dword [js_tok_id], JPUNC_COMMA
    je .ar_c
    cmp dword [js_tok_id], JPUNC_RBRACK
    je .ar_end
    jmp .ar_d
.ar_c:
    call js_lex_next
    jmp .ar_l
.ar_end:
    call js_lex_next
.ar_d:
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_OBJ
    mov eax, [ebp-8]
    mov [edi + JV_DATA], eax
    jmp .out
.p_obj:
    call js_lex_next
    mov eax, JSOK_PLAIN
    call js_obj_new
    mov [ebp-8], eax
.ob_l:
    cmp dword [js_tok_type], JT_EOF
    je .ob_d
    cmp dword [js_tok_type], JT_PUNCT
    jne .ob_k
    cmp dword [js_tok_id], JPUNC_RBRACE
    je .ob_end
.ob_k:
    cmp dword [js_tok_type], JT_STR
    je .ob_ks
    cmp dword [js_tok_type], JT_IDENT
    je .ob_ki
    cmp dword [js_tok_type], JT_KW
    je .ob_ki
    jmp .ob_d
.ob_ks:
    mov eax, [js_tok_str_ptr]
    jmp .ob_kn
.ob_ki:
    mov esi, [js_tok_ptr]
    mov ecx, [js_tok_len]
    call js_str_new
.ob_kn:
    mov [ebp-12], eax
    call js_lex_next
    cmp dword [js_tok_type], JT_PUNCT
    jne .ob_sh
    cmp dword [js_tok_id], JPUNC_COLON
    jne .ob_sh
    call js_lex_next
    sub esp, 16
    mov edi, esp
    call js_eval_assign
    mov eax, [ebp-8]
    mov ecx, [ebp-12]
    mov edx, esp
    call js_obj_set
    add esp, 16
    jmp .ob_nx
.ob_sh:
    ; ES6 shorthand { x }
    mov ecx, [ebp-12]
    mov edi, js_tmp_val1
    call js_var_get
    mov eax, [ebp-8]
    mov edx, js_tmp_val1
    call js_obj_set
.ob_nx:
    cmp dword [js_tok_type], JT_PUNCT
    jne .ob_d
    cmp dword [js_tok_id], JPUNC_COMMA
    je .ob_c
    cmp dword [js_tok_id], JPUNC_RBRACE
    je .ob_end
    jmp .ob_d
.ob_c:
    call js_lex_next
    jmp .ob_l
.ob_end:
    call js_lex_next
.ob_d:
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_OBJ
    mov eax, [ebp-8]
    mov [edi + JV_DATA], eax
.out:
    mov esp, ebp
    pop ebp
    ret

; ----------------------------------------------------------------------------
; Function Call Dispatcher (User JS functions + Native C-ABI-like handlers)
; ESI = callee JS_VAL*, EDX = this JS_VAL*, EAX = argv*, ECX = argc, EDI = dst JS_VAL*
; ----------------------------------------------------------------------------
js_call_value:
    cmp dword [js_skip_exec], 0
    je .cv_run
    mov dword [edi + JV_TYPE], JST_UNDEF
    mov dword [edi + JV_DATA], 0
    ret
.cv_run:
    pushad
    push ebp
    mov ebp, esp
    sub esp, 80
    ; [ebp-4]  = dst EDI
    ; [ebp-8]  = saved env
    ; [ebp-12] = saved sig
    ; [ebp-60] = saved lexer (48 B)
    ; [ebp-76] = saved cur_this (16 B)
    mov [ebp-4], edi
    inc dword [js_call_depth]
    cmp dword [js_call_depth], JS_MAX_CALL_DEPTH
    jbe .ok
    mov esi, str_js_err_depth
    call js_throw_str_z
    jmp .done_dec
.ok:
    mov ebx, [esi + JV_TYPE]
    cmp ebx, JST_NATIVE
    je .do_native
    cmp ebx, JST_FUNC
    je .do_func
    mov dword [edi + JV_TYPE], JST_UNDEF
    jmp .done_dec
.do_native:
    mov ebx, [esi + JV_DATA]            ; handler addr
    push dword [js_call_argc]
    push dword [js_call_argv]
    mov [js_call_argv], eax
    mov [js_call_argc], ecx
    mov esi, edx                        ; this JS_VAL*
    mov edi, [ebp-4]                    ; dst JS_VAL*
    mov dword [edi + JV_TYPE], JST_UNDEF
    mov dword [edi + JV_DATA], 0
    push ebp
    call ebx
    pop ebp
    pop dword [js_call_argv]
    pop dword [js_call_argc]
    jmp .done_dec
.do_func:
    push eax                            ; argv
    push ecx                            ; argc
    mov ebx, [esi + JV_DATA]            ; fn_id
    imul ebx, JS_FN_SZ
    add ebx, JS_FN_POOL
    ; Save lexer, env, this, sig
    lea edi, [ebp-60]
    call js_lex_save
    mov eax, [js_cur_env]
    mov [ebp-8], eax
    mov esi, js_cur_this
    lea edi, [ebp-76]
    call js_val_copy
    mov eax, [js_sig]
    mov [ebp-12], eax
    mov dword [js_sig], JS_SIG_NONE
    ; Set this
    mov esi, edx
    mov edi, js_cur_this
    call js_val_copy
    ; Create new function scope chained to closure env!
    push ebx
    mov eax, [ebx + JF_ENV_ID]
    mov ebx, 1
    call js_env_push
    mov [js_cur_env], eax
    pop ebx
    ; Bind parameters from argv
    pop ecx                             ; argc
    pop eax                             ; argv
    call js_bind_params
    ; Run function body
    mov esi, [ebx + JF_BODY_PTR]
    mov [js_lex_src], esi
    mov [js_lex_pos], esi
    add esi, [ebx + JF_BODY_LEN]
    mov [js_lex_end], esi
    call js_lex_next
    test dword [ebx + JF_FLAGS], 1
    jnz .arrow_expr
    call js_hoist_block_funcs
    call js_exec_stmt_list_eof
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_UNDEF
    mov dword [edi + JV_DATA], 0
    cmp dword [js_sig], JS_SIG_RETURN
    jne .fn_restore
    mov esi, js_ret_val
    call js_val_copy
    mov dword [js_sig], JS_SIG_NONE
    jmp .fn_restore
.arrow_expr:
    mov edi, [ebp-4]
    call js_eval_assign
.fn_restore:
    cmp dword [js_sig], JS_SIG_NONE
    jne .keep_sig
    mov eax, [ebp-12]
    mov [js_sig], eax
.keep_sig:
    lea esi, [ebp-76]
    mov edi, js_cur_this
    call js_val_copy
    mov eax, [ebp-8]
    mov [js_cur_env], eax
    lea esi, [ebp-60]
    call js_lex_restore
.done_dec:
    dec dword [js_call_depth]
    mov esp, ebp
    pop ebp
    popad
    ret

; Bind comma-separated parameter names of JF EBX to argv EAX (argc ECX)
js_bp_argv          equ (JS_STATE_BASE + 0xA08)
js_bp_argc          equ (JS_STATE_BASE + 0xA0C)
js_bind_params:
    pushad
    mov [js_bp_argv], eax
    mov [js_bp_argc], ecx
    mov esi, [ebx + JF_PARAMS_PTR]
    mov edx, esi
    add edx, [ebx + JF_PARAMS_LEN]
    xor edi, edi                        ; param index
.l:
    cmp esi, edx
    jae .d
    mov al, [esi]
    cmp al, ' '
    je .sp
    cmp al, 9
    je .sp
    cmp al, ','
    je .sp
    cmp al, 10
    je .sp
    cmp al, 13
    je .sp
    mov ebp, esi
.id:
    cmp esi, edx
    jae .idd
    mov al, [esi]
    cmp al, ','
    je .idd
    cmp al, ' '
    je .idd
    cmp al, 9
    je .idd
    cmp al, '='
    je .idd
    cmp al, ')'
    je .idd
    inc esi
    jmp .id
.idd:
    push esi
    mov ecx, esi
    sub ecx, ebp
    mov esi, ebp
    call js_str_new
    mov ecx, eax                        ; param name JS_STR*
    pop esi
    mov dword [js_tmp_val1 + JV_TYPE], JST_UNDEF
    mov dword [js_tmp_val1 + JV_DATA], 0
    mov dword [js_tmp_val1 + JV_HI], 0
    cmp edi, [js_bp_argc]
    jae .bind
    push esi
    push edi
    shl edi, 4
    add edi, [js_bp_argv]
    mov esi, edi
    mov edi, js_tmp_val1
    call js_val_copy
    pop edi
    pop esi
.bind:
    push edx
    mov eax, [js_cur_env]
    mov edx, js_tmp_val1
    xor bl, bl
    call js_var_decl_str
    pop edx
    inc edi
.skc:
    cmp esi, edx
    jae .d
    cmp byte [esi], ','
    je .sp
    inc esi
    jmp .skc
.sp:
    inc esi
    jmp .l
.d:
    popad
    ret


; ----------------------------------------------------------------------------
; Standard Library Native Builtins
; ABI for jsn_*: ESI = this JS_VAL*, EDI = dst JS_VAL*
;                [js_call_argv], [js_call_argc]
; ----------------------------------------------------------------------------
js_get_arg:
    ; EAX = arg index -> CF=1, ESI = JS_VAL* (else CF=0, ESI -> undef)
    cmp eax, [js_call_argc]
    jae .no
    shl eax, 4
    add eax, [js_call_argv]
    mov esi, eax
    stc
    ret
.no:
    mov dword [js_tmp_val2 + JV_TYPE], JST_UNDEF
    mov dword [js_tmp_val2 + JV_DATA], 0
    mov esi, js_tmp_val2
    clc
    ret

; --- console ---
jsn_console_emit:
    ; BL = level (0=log,1=warn,2=err)
    pushad
    mov edi, js_str_tmp_buf
    mov ebp, js_str_tmp_buf + 1000
    xor ecx, ecx
.l:
    cmp ecx, [js_call_argc]
    jae .out
    test ecx, ecx
    jz .no_sp
    cmp edi, ebp
    jae .out
    mov byte [edi], ' '
    inc edi
.no_sp:
    mov eax, ecx
    call js_get_arg
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    call web_append_bounded
    inc ecx
    jmp .l
.out:
    mov byte [edi], 0
    mov esi, js_str_tmp_buf
    mov al, bl
    call js_console_log_z
    popad
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_console_log:   mov bl, 0
                   jmp jsn_console_emit
jsn_console_warn:  mov bl, 1
                   jmp jsn_console_emit
jsn_console_error: mov bl, 2
                   jmp jsn_console_emit
jsn_console_clear: call js_console_clear
                   mov dword [edi + JV_TYPE], JST_UNDEF
                   ret

; --- Globals ---
jsn_parse_int:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    call js_str_to_num
    mov bl, 0x0C                        ; trunc
    call js_fpu_round_mode
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret

jsn_parse_float:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    call js_str_to_num
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret

jsn_is_nan:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    fstp qword [js_fpu_dbl_tmp]
    mov eax, [js_fpu_dbl_tmp + 4]
    mov edx, eax
    and edx, 0x7FF00000
    xor ebx, ebx
    cmp edx, 0x7FF00000
    jne .out
    and eax, 0x000FFFFF
    or eax, [js_fpu_dbl_tmp]
    jz .out
    mov ebx, 1
.out:
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], ebx
    ret

jsn_is_finite:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    fstp qword [js_fpu_dbl_tmp]
    mov eax, [js_fpu_dbl_tmp + 4]
    and eax, 0x7FF00000
    xor ebx, ebx
    cmp eax, 0x7FF00000
    je .out
    mov ebx, 1
.out:
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], ebx
    ret

jsn_number:
    xor eax, eax
    call js_get_arg
    jnc .z
    call js_val_to_num
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
.z:
    mov dword [edi + JV_TYPE], JST_NUM
    mov dword [edi + JV_DATA], 0
    mov dword [edi + JV_HI], 0
    ret

jsn_string:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_boolean:
    xor eax, eax
    call js_get_arg
    call js_val_to_bool
    movzx eax, al
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], eax
    ret

jsn_eval:
    cmp dword [js_eval_nested], 8
    jae .u
    xor eax, eax
    call js_get_arg
    jnc .u
    call js_val_to_str
    push edi
    sub esp, 48
    mov edi, esp
    call js_lex_save
    lea esi, [eax + JS_STR_DATA]
    mov ecx, [eax + JS_STR_LEN]
    inc dword [js_eval_nested]
    call js_eval_buf
    dec dword [js_eval_nested]
    mov esi, esp
    call js_lex_restore
    add esp, 48
    pop edi
    mov esi, js_last_result
    call js_val_copy
    ret
.u:
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

js_eval_nested: dd 0

jsn_encode_uri:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    push edi
    lea esi, [eax + JS_STR_DATA]
    mov edi, js_str_tmp_buf
    mov ebp, js_str_tmp_buf + 1000
    call web_urlencode_bounded
    mov esi, js_str_tmp_buf
    call js_str_new_z
    pop edi
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_decode_uri:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    push edi
    lea esi, [eax + JS_STR_DATA]
    mov edi, js_str_tmp_buf
    mov ecx, 1000
    call web_urldecode_bounded
    mov esi, js_str_tmp_buf
    call js_str_new_z
    pop edi
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_val_tostring:
    call js_val_to_str
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_num_tofixed:
    push esi
    xor eax, eax
    call js_get_arg
    call js_val_to_int32
    mov ecx, eax
    cmp ecx, 6
    jbe .fc
    mov ecx, 6
.fc:
    test ecx, ecx
    jns .fc2
    xor ecx, ecx
.fc2:
    pop esi
    call js_val_to_num
    call js_num_to_str
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

; --- Math ---
jsn_math_abs:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    fabs
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_floor:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    mov bl, 0x04
    call js_fpu_round_mode
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_ceil:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    mov bl, 0x08
    call js_fpu_round_mode
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_trunc:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    mov bl, 0x0C
    call js_fpu_round_mode
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_round:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    fld dword [js_f32_half]
    faddp st1, st0
    mov bl, 0x04
    call js_fpu_round_mode
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_sqrt:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    fsqrt
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_pow:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    mov eax, 1
    call js_get_arg
    call js_val_to_num
    call js_fpu_pow
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_sin:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    fsin
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_cos:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    fcos
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_tan:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    fptan
    fstp st0
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_sign:
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    ftst
    fstsw ax
    sahf
    fstp st0
    jp .nan
    ja .pos
    jb .neg
    fldz
    jmp .st
.pos: fld1
    jmp .st
.neg: fld1
    fchs
    jmp .st
.nan: fld qword [js_const_nan]
.st:
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_random:
    mov eax, [js_xorshift_seed]
    xor eax, [pit_ticks]
    mov edx, eax
    shl edx, 13
    xor eax, edx
    mov edx, eax
    shr edx, 17
    xor eax, edx
    mov edx, eax
    shl edx, 5
    xor eax, edx
    test eax, eax
    jnz .s_ok
    mov eax, 0x5A73C91D
.s_ok:
    mov [js_xorshift_seed], eax
    and eax, 0x7FFFFFFF
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    fidiv dword [js_i_2g]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_min:
    cmp dword [js_call_argc], 0
    je .inf
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    mov ecx, 1
.l:
    cmp ecx, [js_call_argc]
    jae .st
    mov eax, ecx
    call js_get_arg
    call js_val_to_num
    fucomi st1
    jb .take
    fstp st0
    jmp .nx
.take:
    fstp st1
.nx:
    inc ecx
    jmp .l
.inf:
    fld qword [js_const_inf]
.st:
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
jsn_math_max:
    cmp dword [js_call_argc], 0
    je .ninf
    xor eax, eax
    call js_get_arg
    call js_val_to_num
    mov ecx, 1
.l:
    cmp ecx, [js_call_argc]
    jae .st
    mov eax, ecx
    call js_get_arg
    call js_val_to_num
    fucomi st1
    ja .take
    fstp st0
    jmp .nx
.take:
    fstp st1
.nx:
    inc ecx
    jmp .l
.ninf:
    fld qword [js_const_inf]
    fchs
.st:
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret

; --- String Methods ---
js_lookup_str_method:
    ; ESI = method name NUL-term -> CF=1, EAX = handler
    push edi
    mov edi, str_js_sm_upper
    call web_str_eq_ci
    mov eax, jsn_str_upper
    jc .y
    mov edi, str_js_sm_lower
    call web_str_eq_ci
    mov eax, jsn_str_lower
    jc .y
    mov edi, str_js_sm_trim
    call web_str_eq_ci
    mov eax, jsn_str_trim
    jc .y
    mov edi, str_js_sm_charat
    call web_str_eq_ci
    mov eax, jsn_str_charat
    jc .y
    mov edi, str_js_sm_idxof
    call web_str_eq_ci
    mov eax, jsn_str_indexof
    jc .y
    mov edi, str_js_sm_incl
    call web_str_eq_ci
    mov eax, jsn_str_includes
    jc .y
    mov edi, str_js_sm_sw
    call web_str_eq_ci
    mov eax, jsn_str_startswith
    jc .y
    mov edi, str_js_sm_ew
    call web_str_eq_ci
    mov eax, jsn_str_endswith
    jc .y
    mov edi, str_js_sm_slice
    call web_str_eq_ci
    mov eax, jsn_str_slice
    jc .y
    mov edi, str_js_sm_substr
    call web_str_eq_ci
    mov eax, jsn_str_slice
    jc .y
    mov edi, str_js_sm_split
    call web_str_eq_ci
    mov eax, jsn_str_split
    jc .y
    mov edi, str_js_sm_repl
    call web_str_eq_ci
    mov eax, jsn_str_replace
    jc .y
    mov edi, str_js_sm_rep
    call web_str_eq_ci
    mov eax, jsn_str_repeat
    jc .y
    mov edi, str_js_tostring
    call web_str_eq_ci
    mov eax, jsn_val_tostring
    jc .y
    pop edi
    clc
    ret
.y: pop edi
    stc
    ret

jsn_str_upper:
    mov ebx, [esi + JV_DATA]
    push edi
    mov ecx, [ebx + JS_STR_LEN]
    lea esi, [ebx + JS_STR_DATA]
    mov edi, js_str_tmp_buf
    push ecx
.l: test ecx, ecx
    jz .d
    lodsb
    cmp al, 'a'
    jb .s
    cmp al, 'z'
    ja .s
    sub al, 32
.s: stosb
    dec ecx
    jmp .l
.d: pop ecx
    mov esi, js_str_tmp_buf
    call js_str_new
    pop edi
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_str_lower:
    mov ebx, [esi + JV_DATA]
    push edi
    mov ecx, [ebx + JS_STR_LEN]
    lea esi, [ebx + JS_STR_DATA]
    mov edi, js_str_tmp_buf
    push ecx
.l: test ecx, ecx
    jz .d
    lodsb
    cmp al, 'A'
    jb .s
    cmp al, 'Z'
    ja .s
    add al, 32
.s: stosb
    dec ecx
    jmp .l
.d: pop ecx
    mov esi, js_str_tmp_buf
    call js_str_new
    pop edi
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_str_trim:
    mov ebx, [esi + JV_DATA]
    lea esi, [ebx + JS_STR_DATA]
    mov ecx, [ebx + JS_STR_LEN]
.lt:
    test ecx, ecx
    jz .d
    mov al, [esi]
    cmp al, ' '
    je .la
    cmp al, 9
    je .la
    cmp al, 10
    je .la
    cmp al, 13
    jne .rt
.la: inc esi
    dec ecx
    jmp .lt
.rt:
    test ecx, ecx
    jz .d
    mov al, [esi + ecx - 1]
    cmp al, ' '
    je .ra
    cmp al, 9
    je .ra
    cmp al, 10
    je .ra
    cmp al, 13
    jne .d
.ra: dec ecx
    jmp .rt
.d:
    call js_str_new
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_str_charat:
    mov ebx, [esi + JV_DATA]
    xor eax, eax
    call js_get_arg
    call js_val_to_int32
    test eax, eax
    js .empty
    cmp eax, [ebx + JS_STR_LEN]
    jae .empty
    lea esi, [ebx + JS_STR_DATA + eax]
    mov ecx, 1
    jmp .mk
.empty:
    mov esi, str_js_empty
    xor ecx, ecx
.mk:
    call js_str_new
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_str_indexof:
    mov ebx, [esi + JV_DATA]
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    mov ecx, eax                        ; needle JS_STR*
    lea esi, [ebx + JS_STR_DATA]
    push edi
    lea edi, [ecx + JS_STR_DATA]
    call js_find_substr                 ; returns EAX = index or -1
    pop edi
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret

jsn_str_includes:
    call jsn_str_indexof
    mov eax, 1
    test dword [js_fpu_i64_tmp], 0x80000000
    jz .ok
    xor eax, eax
.ok:
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], eax
    ret

jsn_str_startswith:
    mov ebx, [esi + JV_DATA]
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    push edi
    lea esi, [ebx + JS_STR_DATA]
    lea edi, [eax + JS_STR_DATA]
    mov ecx, [eax + JS_STR_LEN]
    repe cmpsb
    pop edi
    mov eax, 0
    jne .st
    mov eax, 1
.st:
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], eax
    ret

jsn_str_endswith:
    mov ebx, [esi + JV_DATA]
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    mov ecx, [eax + JS_STR_LEN]
    mov edx, [ebx + JS_STR_LEN]
    cmp ecx, edx
    ja .no
    sub edx, ecx
    push edi
    lea esi, [ebx + JS_STR_DATA + edx]
    lea edi, [eax + JS_STR_DATA]
    repe cmpsb
    pop edi
    jne .no
    mov eax, 1
    jmp .st
.no: xor eax, eax
.st:
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], eax
    ret

jsn_str_slice:
    mov ebx, [esi + JV_DATA]
    mov edx, [ebx + JS_STR_LEN]
    xor eax, eax
    call js_get_arg
    call js_val_to_int32
    test eax, eax
    jns .s_ok
    add eax, edx
    test eax, eax
    jns .s_ok
    xor eax, eax
.s_ok:
    cmp eax, edx
    jbe .s_ok2
    mov eax, edx
.s_ok2:
    push eax                            ; start
    push edx                            ; len
    mov eax, 1
    call js_get_arg
    pop edx
    jc .got_end
    mov ecx, edx
    jmp .e_ok2
.got_end:
    call js_val_to_int32
    mov ecx, eax
    test ecx, ecx
    jns .e_ok
    add ecx, edx
    test ecx, ecx
    jns .e_ok
    xor ecx, ecx
.e_ok:
    cmp ecx, edx
    jbe .e_ok2
    mov ecx, edx
.e_ok2:
    pop eax                             ; start
    sub ecx, eax
    jns .mk
    xor ecx, ecx
.mk:
    lea esi, [ebx + JS_STR_DATA + eax]
    call js_str_new
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_str_split:
    mov ebx, [esi + JV_DATA]            ; haystack
    xor eax, eax
    call js_get_arg
    push edi
    call js_val_to_str
    mov edx, eax                        ; sep JS_STR*
    mov eax, JSOK_ARRAY
    call js_obj_new
    mov ebp, eax                        ; result array
    lea esi, [ebx + JS_STR_DATA]
    mov ecx, [ebx + JS_STR_LEN]
    push ecx
    xor ebx, ebx                        ; arr index
    cmp dword [edx + JS_STR_LEN], 0
    je .by_char
.spl_l:
    cmp ebx, 1024
    jae .done
    push edi
    lea edi, [edx + JS_STR_DATA]
    call js_find_substr
    pop edi
    cmp eax, -1
    je .last
    push esi
    push ecx
    push edx
    push eax
    mov ecx, eax
    call js_str_new
    call .push_str
    pop eax
    pop edx
    pop ecx
    pop esi
    add eax, [edx + JS_STR_LEN]
    add esi, eax
    jmp .spl_l
.last:
    call js_str_new_z
    call .push_str
    jmp .done
.by_char:
    pop ecx
    push ecx
.bcl:
    test ecx, ecx
    jz .done
    push ecx
    mov ecx, 1
    call js_str_new
    call .push_str
    pop ecx
    inc esi
    dec ecx
    jmp .bcl
.done:
    add esp, 4
    pop edi
    mov dword [edi + JV_TYPE], JST_OBJ
    mov [edi + JV_DATA], ebp
    ret
.push_str:
    mov dword [js_tmp_val1 + JV_TYPE], JST_STR
    mov [js_tmp_val1 + JV_DATA], eax
    push eax
    mov eax, ebx
    mov edi, js_num_fmt_buf
    call fmt_dec
    mov esi, js_num_fmt_buf
    call js_str_new_z
    mov ecx, eax
    mov eax, ebp
    mov edx, js_tmp_val1
    call js_obj_set
    pop eax
    inc ebx
    ret

jsn_str_replace:
    mov ebx, [esi + JV_DATA]
    push edi
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    push eax                            ; needle
    mov eax, 1
    call js_get_arg
    call js_val_to_str
    pop ecx                             ; needle
    push eax                            ; repl
    lea esi, [ebx + JS_STR_DATA]
    lea edi, [ecx + JS_STR_DATA]
    call js_find_substr
    pop edx                             ; repl
    cmp eax, -1
    je .no_hit
    ; Copy prefix + repl + suffix (capped to 1000 B inside js_str_tmp_buf)
    mov edi, js_str_tmp_buf
    push ecx
    mov ecx, eax
    cmp ecx, 1000
    jbe .pr_ok
    mov ecx, 1000
.pr_ok:
    lea esi, [ebx + JS_STR_DATA]
    rep movsb
    pop ecx
    push esi
    lea esi, [edx + JS_STR_DATA]
    mov ebp, js_str_tmp_buf + 1000
    call web_append_bounded
    pop esi
    add esi, [ecx + JS_STR_LEN]
    call web_append_bounded
    mov byte [edi], 0
    mov esi, js_str_tmp_buf
    call js_str_new_z
    mov ebx, eax
.no_hit:
    pop edi
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], ebx
    ret

jsn_str_repeat:
    mov ebx, [esi + JV_DATA]
    xor eax, eax
    call js_get_arg
    call js_val_to_int32
    mov ecx, eax
    test ecx, ecx
    js .zero
    push edi
    mov edi, js_str_tmp_buf
    mov ebp, js_str_tmp_buf + 1000
.rl:
    test ecx, ecx
    jz .rd
    lea esi, [ebx + JS_STR_DATA]
    call web_append_bounded
    cmp edi, ebp
    jae .rd
    dec ecx
    jmp .rl
.rd:
    mov byte [edi], 0
    mov esi, js_str_tmp_buf
    call js_str_new_z
    pop edi
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret
.zero:
    mov esi, str_js_empty
    call js_str_new_z
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_str_fromcharcode:
    xor eax, eax
    call js_get_arg
    call js_val_to_int32
    mov [js_str_tmp_buf], al
    mov byte [js_str_tmp_buf + 1], 0
    mov esi, js_str_tmp_buf
    mov ecx, 1
    call js_str_new
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

; Substring finder: ESI = haystack (NUL), EDI = needle (NUL) -> EAX = index or -1
js_find_substr:
    push ebx
    push ecx
    push esi
    push edi
    cmp byte [edi], 0
    je .zero
    mov ebx, esi
.ol:
    cmp byte [esi], 0
    je .nf
    push esi
    push edi
.il:
    mov al, [edi]
    test al, al
    jz .hit
    cmp [esi], al
    jne .mis
    inc esi
    inc edi
    jmp .il
.mis:
    pop edi
    pop esi
    inc esi
    jmp .ol
.hit:
    pop edi
    pop esi
    mov eax, esi
    sub eax, ebx
    jmp .d
.zero:
    xor eax, eax
    jmp .d
.nf:
    mov eax, -1
.d:
    pop edi
    pop esi
    pop ecx
    pop ebx
    ret

; --- Array Methods ---
js_lookup_array_method:
    push edi
    mov edi, str_js_am_push
    call web_str_eq_ci
    mov eax, jsn_arr_push
    jc .y
    mov edi, str_js_am_pop
    call web_str_eq_ci
    mov eax, jsn_arr_pop
    jc .y
    mov edi, str_js_am_join
    call web_str_eq_ci
    mov eax, jsn_arr_join
    jc .y
    mov edi, str_js_am_map
    call web_str_eq_ci
    mov eax, jsn_arr_map
    jc .y
    mov edi, str_js_am_filter
    call web_str_eq_ci
    mov eax, jsn_arr_filter
    jc .y
    mov edi, str_js_am_reduce
    call web_str_eq_ci
    mov eax, jsn_arr_reduce
    jc .y
    mov edi, str_js_am_foreach
    call web_str_eq_ci
    mov eax, jsn_arr_foreach
    jc .y
    mov edi, str_js_am_idxof
    call web_str_eq_ci
    mov eax, jsn_arr_indexof
    jc .y
    mov edi, str_js_am_incl
    call web_str_eq_ci
    mov eax, jsn_arr_includes
    jc .y
    mov edi, str_js_am_rev
    call web_str_eq_ci
    mov eax, jsn_arr_reverse
    jc .y
    mov edi, str_js_sm_slice
    call web_str_eq_ci
    mov eax, jsn_arr_slice
    jc .y
    mov edi, str_js_tostring
    call web_str_eq_ci
    mov eax, jsn_val_tostring
    jc .y
    pop edi
    clc
    ret
.y: pop edi
    stc
    ret

js_arr_key_str:
    ; EAX = index -> EAX = JS_STR*
    push esi
    push edi
    mov edi, js_num_fmt_buf
    call fmt_dec
    mov esi, js_num_fmt_buf
    call js_str_new_z
    pop edi
    pop esi
    ret

jsn_arr_push:
    mov ebx, [esi + JV_DATA]
    imul edx, ebx, JS_OBJ_SZ
    add edx, JS_OBJ_POOL
    xor ecx, ecx
.l:
    cmp ecx, [js_call_argc]
    jae .d
    mov eax, ecx
    call js_get_arg
    mov eax, [edx + JO_ARR_LEN]
    call js_arr_key_str
    push ecx
    push edx
    mov ecx, eax
    mov eax, ebx
    mov edx, esi
    call js_obj_set
    pop edx
    pop ecx
    inc ecx
    jmp .l
.d:
    fild dword [edx + JO_ARR_LEN]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret

jsn_arr_pop:
    mov ebx, [esi + JV_DATA]
    imul edx, ebx, JS_OBJ_SZ
    add edx, JS_OBJ_POOL
    cmp dword [edx + JO_ARR_LEN], 0
    je .u
    dec dword [edx + JO_ARR_LEN]
    mov eax, [edx + JO_ARR_LEN]
    call js_arr_key_str
    mov ecx, eax
    mov eax, ebx
    call js_obj_get
    ret
.u:
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

js_array_join_str:
    ; EAX = arr obj_id, EBX = sep JS_STR* -> EAX = JS_STR*
    pushad
    mov ebp, eax
    imul edx, ebp, JS_OBJ_SZ
    add edx, JS_OBJ_POOL
    mov edi, js_str_tmp_buf
    xor ecx, ecx
.l:
    cmp ecx, [edx + JO_ARR_LEN]
    jae .d
    test ecx, ecx
    jz .ns
    push esi
    push ecx
    lea esi, [ebx + JS_STR_DATA]
    push ebp
    mov ebp, js_str_tmp_buf + 1000
    call web_append_bounded
    pop ebp
    pop ecx
    pop esi
.ns:
    mov eax, ecx
    call js_arr_key_str
    push ecx
    push edx
    mov ecx, eax
    mov eax, ebp
    push edi
    mov edi, js_tmp_val1
    call js_obj_get
    pop edi
    mov esi, js_tmp_val1
    cmp dword [esi + JV_TYPE], JST_UNDEF
    je .sk
    cmp dword [esi + JV_TYPE], JST_NULL
    je .sk
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    push ebp
    mov ebp, js_str_tmp_buf + 1000
    call web_append_bounded
    pop ebp
.sk:
    pop edx
    pop ecx
    inc ecx
    jmp .l
.d:
    mov byte [edi], 0
    mov esi, js_str_tmp_buf
    call js_str_new_z
    mov [esp + 28], eax
    popad
    ret

jsn_arr_join:
    mov ebp, [esi + JV_DATA]
    xor eax, eax
    call js_get_arg
    jc .hs
    mov esi, str_js_comma
    call js_str_new_z
    mov ebx, eax
    jmp .go
.hs:
    call js_val_to_str
    mov ebx, eax
.go:
    mov eax, ebp
    call js_array_join_str
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_arr_map:
    push ebp
    mov ebp, esp
    sub esp, 64
    mov [ebp-4], edi
    mov eax, [esi + JV_DATA]
    mov [ebp-8], eax                    ; src arr id
    imul edx, eax, JS_OBJ_SZ
    add edx, JS_OBJ_POOL
    mov eax, [edx + JO_ARR_LEN]
    mov [ebp-12], eax                   ; len
    xor eax, eax
    call js_get_arg
    lea edi, [ebp-28]
    call js_val_copy                    ; callback
    mov eax, JSOK_ARRAY
    call js_obj_new
    mov [ebp-32], eax                   ; dst arr id
    xor ebx, ebx
.l:
    cmp ebx, [ebp-12]
    jae .d
    mov eax, ebx
    call js_arr_key_str
    mov ecx, eax
    mov eax, [ebp-8]
    lea edi, [ebp-48]                   ; elem
    call js_obj_get
    ; Call cb(elem)
    lea esi, [ebp-48]
    call js_push_val
    mov eax, [js_sp]
    dec eax
    shl eax, 4
    add eax, JS_EVAL_STACK
    lea esi, [ebp-28]
    mov edx, js_cur_this
    mov ecx, 1
    lea edi, [ebp-48]
    call js_call_value
    dec dword [js_sp]
    mov eax, ebx
    call js_arr_key_str
    mov ecx, eax
    mov eax, [ebp-32]
    lea edx, [ebp-48]
    call js_obj_set
    inc ebx
    jmp .l
.d:
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_OBJ
    mov eax, [ebp-32]
    mov [edi + JV_DATA], eax
    mov esp, ebp
    pop ebp
    ret

jsn_arr_filter:
    push ebp
    mov ebp, esp
    sub esp, 64
    mov [ebp-4], edi
    mov eax, [esi + JV_DATA]
    mov [ebp-8], eax
    imul edx, eax, JS_OBJ_SZ
    add edx, JS_OBJ_POOL
    mov eax, [edx + JO_ARR_LEN]
    mov [ebp-12], eax
    xor eax, eax
    call js_get_arg
    lea edi, [ebp-28]
    call js_val_copy
    mov eax, JSOK_ARRAY
    call js_obj_new
    mov [ebp-32], eax
    mov dword [ebp-36], 0               ; out idx
    xor ebx, ebx
.l:
    cmp ebx, [ebp-12]
    jae .d
    mov eax, ebx
    call js_arr_key_str
    mov ecx, eax
    mov eax, [ebp-8]
    lea edi, [ebp-52]                   ; elem
    call js_obj_get
    lea esi, [ebp-52]
    call js_push_val
    mov eax, [js_sp]
    dec eax
    shl eax, 4
    add eax, JS_EVAL_STACK
    lea esi, [ebp-28]
    mov edx, js_cur_this
    mov ecx, 1
    mov edi, js_tmp_val1
    call js_call_value
    dec dword [js_sp]
    mov esi, js_tmp_val1
    call js_val_to_bool
    test al, al
    jz .nx
    mov eax, [ebp-36]
    call js_arr_key_str
    mov ecx, eax
    mov eax, [ebp-32]
    lea edx, [ebp-52]
    call js_obj_set
    inc dword [ebp-36]
.nx:
    inc ebx
    jmp .l
.d:
    mov edi, [ebp-4]
    mov dword [edi + JV_TYPE], JST_OBJ
    mov eax, [ebp-32]
    mov [edi + JV_DATA], eax
    mov esp, ebp
    pop ebp
    ret

jsn_arr_reduce:
    push ebp
    mov ebp, esp
    sub esp, 64
    mov [ebp-4], edi
    mov eax, [esi + JV_DATA]
    mov [ebp-8], eax
    imul edx, eax, JS_OBJ_SZ
    add edx, JS_OBJ_POOL
    mov eax, [edx + JO_ARR_LEN]
    mov [ebp-12], eax
    xor eax, eax
    call js_get_arg
    lea edi, [ebp-28]
    call js_val_copy                    ; cb
    mov eax, 1
    call js_get_arg
    jc .has_init
    ; start at elem 0
    xor eax, eax
    call js_arr_key_str
    mov ecx, eax
    mov eax, [ebp-8]
    lea edi, [ebp-44]
    call js_obj_get
    mov ebx, 1
    jmp .l
.has_init:
    lea edi, [ebp-44]
    call js_val_copy                    ; acc
    xor ebx, ebx
.l:
    cmp ebx, [ebp-12]
    jae .d
    mov eax, ebx
    call js_arr_key_str
    mov ecx, eax
    mov eax, [ebp-8]
    lea edi, [ebp-60]                   ; elem
    call js_obj_get
    lea esi, [ebp-44]
    call js_push_val
    lea esi, [ebp-60]
    call js_push_val
    mov eax, [js_sp]
    sub eax, 2
    shl eax, 4
    add eax, JS_EVAL_STACK
    lea esi, [ebp-28]
    mov edx, js_cur_this
    mov ecx, 2
    lea edi, [ebp-44]
    call js_call_value
    sub dword [js_sp], 2
    inc ebx
    jmp .l
.d:
    lea esi, [ebp-44]
    mov edi, [ebp-4]
    call js_val_copy
    mov esp, ebp
    pop ebp
    ret

jsn_arr_foreach:
    call jsn_arr_map
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_arr_indexof:
    mov ebx, [esi + JV_DATA]
    imul edx, ebx, JS_OBJ_SZ
    add edx, JS_OBJ_POOL
    xor eax, eax
    call js_get_arg
    mov ebp, esi                        ; target
    xor ecx, ecx
.l:
    cmp ecx, [edx + JO_ARR_LEN]
    jae .nf
    mov eax, ecx
    call js_arr_key_str
    push ecx
    push edx
    mov ecx, eax
    mov eax, ebx
    push edi
    mov edi, js_tmp_val1
    call js_obj_get
    pop edi
    mov esi, js_tmp_val1
    push edi
    mov edi, ebp
    call js_vals_strict_eq
    pop edi
    pop edx
    pop ecx
    jc .hit
    inc ecx
    jmp .l
.nf: mov ecx, -1
.hit:
    mov [js_fpu_i64_tmp], ecx
    fild dword [js_fpu_i64_tmp]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret

jsn_arr_includes:
    call jsn_arr_indexof
    mov eax, 1
    test dword [js_fpu_i64_tmp], 0x80000000
    jz .ok
    xor eax, eax
.ok:
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], eax
    ret

jsn_arr_reverse:
    mov ebx, [esi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_OBJ
    mov [edi + JV_DATA], ebx
    imul edx, ebx, JS_OBJ_SZ
    add edx, JS_OBJ_POOL
    mov ecx, [edx + JO_ARR_LEN]
    cmp ecx, 2
    jb .d
    xor eax, eax                        ; lo
    dec ecx                             ; hi
.l:
    cmp eax, ecx
    jae .d
    push eax
    push ecx
    push edx
    sub esp, 32
    call js_arr_key_str
    push eax
    mov ecx, eax
    mov eax, ebx
    lea edi, [esp+4]
    call js_obj_get
    mov eax, [esp+4+32]
    call js_arr_key_str
    push eax
    mov ecx, eax
    mov eax, ebx
    lea edi, [esp+24]
    call js_obj_get
    ; Swap
    pop ecx                             ; hi key
    mov eax, ebx
    lea edx, [esp+4]
    call js_obj_set
    pop ecx                             ; lo key
    mov eax, ebx
    lea edx, [esp+16]
    call js_obj_set
    add esp, 32
    pop edx
    pop ecx
    pop eax
    inc eax
    dec ecx
    jmp .l
.d: ret

jsn_arr_slice:
    mov ebx, [esi + JV_DATA]
    imul edx, ebx, JS_OBJ_SZ
    add edx, JS_OBJ_POOL
    mov ebp, [edx + JO_ARR_LEN]
    push edi
    mov eax, JSOK_ARRAY
    call js_obj_new
    mov ecx, eax                        ; dst arr
    xor eax, eax
    call js_get_arg
    call js_val_to_int32
    test eax, eax
    jns .s_ok
    add eax, ebp
    jns .s_ok
    xor eax, eax
.s_ok:
    push eax                            ; start
    mov eax, 1
    call js_get_arg
    jc .he
    mov eax, ebp
    jmp .e_ok
.he: call js_val_to_int32
.e_ok:
    cmp eax, ebp
    jbe .e_ok2
    mov eax, ebp
.e_ok2:
    mov edx, eax                        ; end
    pop eax                             ; start
    xor esi, esi                        ; out idx
.l:
    cmp eax, edx
    jae .d
    push eax
    push ecx
    push edx
    push esi
    call js_arr_key_str
    mov ecx, eax
    mov eax, ebx
    mov edi, js_tmp_val1
    call js_obj_get
    pop esi
    push esi
    mov eax, esi
    call js_arr_key_str
    mov ecx, eax
    mov eax, [esp+8]
    mov edx, js_tmp_val1
    call js_obj_set
    pop esi
    pop edx
    pop ecx
    pop eax
    inc eax
    inc esi
    jmp .l
.d:
    pop edi
    mov dword [edi + JV_TYPE], JST_OBJ
    mov [edi + JV_DATA], ecx
    ret

jsn_array_isarray:
    xor eax, eax
    call js_get_arg
    xor ebx, ebx
    cmp dword [esi + JV_TYPE], JST_OBJ
    jne .d
    mov eax, [esi + JV_DATA]
    imul eax, JS_OBJ_SZ
    add eax, JS_OBJ_POOL
    cmp dword [eax + JO_KIND], JSOK_ARRAY
    jne .d
    mov ebx, 1
.d:
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], ebx
    ret

; --- Object Methods ---
jsn_obj_keys:
    xor eax, eax
    call js_get_arg
    push edi
    mov eax, JSOK_ARRAY
    call js_obj_new
    mov ebp, eax                        ; out arr
    cmp dword [esi + JV_TYPE], JST_OBJ
    jne .d
    mov eax, [esi + JV_DATA]
    imul esi, eax, JS_OBJ_SZ
    add esi, JS_OBJ_POOL
    mov edi, [esi + JO_HEAD_PROP]
    xor ebx, ebx
.l:
    cmp edi, -1
    je .d
    imul eax, edi, JS_PROP_SZ
    add eax, JS_PROP_POOL
    push dword [eax + JP_NEXT]
    mov ecx, [eax + JP_KEY]
    mov dword [js_tmp_val1 + JV_TYPE], JST_STR
    mov [js_tmp_val1 + JV_DATA], ecx
    mov eax, ebx
    call js_arr_key_str
    mov ecx, eax
    mov eax, ebp
    mov edx, js_tmp_val1
    call js_obj_set
    inc ebx
    pop edi
    jmp .l
.d:
    pop edi
    mov dword [edi + JV_TYPE], JST_OBJ
    mov [edi + JV_DATA], ebp
    ret

jsn_obj_values:
    xor eax, eax
    call js_get_arg
    push edi
    mov eax, JSOK_ARRAY
    call js_obj_new
    mov ebp, eax
    cmp dword [esi + JV_TYPE], JST_OBJ
    jne .d
    mov eax, [esi + JV_DATA]
    imul esi, eax, JS_OBJ_SZ
    add esi, JS_OBJ_POOL
    mov edi, [esi + JO_HEAD_PROP]
    xor ebx, ebx
.l:
    cmp edi, -1
    je .d
    imul eax, edi, JS_PROP_SZ
    add eax, JS_PROP_POOL
    push dword [eax + JP_NEXT]
    lea edx, [eax + JP_VAL]
    mov eax, ebx
    call js_arr_key_str
    mov ecx, eax
    mov eax, ebp
    call js_obj_set
    inc ebx
    pop edi
    jmp .l
.d:
    pop edi
    mov dword [edi + JV_TYPE], JST_OBJ
    mov [edi + JV_DATA], ebp
    ret

jsn_obj_assign:
    xor eax, eax
    call js_get_arg
    push edi
    call js_val_copy
    mov ebp, [esi + JV_DATA]            ; target obj
    cmp dword [esi + JV_TYPE], JST_OBJ
    jne .d
    mov eax, 1
    call js_get_arg
    jnc .d
    cmp dword [esi + JV_TYPE], JST_OBJ
    jne .d
    mov eax, [esi + JV_DATA]
    imul esi, eax, JS_OBJ_SZ
    add esi, JS_OBJ_POOL
    mov edi, [esi + JO_HEAD_PROP]
.l:
    cmp edi, -1
    je .d
    imul eax, edi, JS_PROP_SZ
    add eax, JS_PROP_POOL
    push dword [eax + JP_NEXT]
    mov ecx, [eax + JP_KEY]
    lea edx, [eax + JP_VAL]
    mov eax, ebp
    call js_obj_set
    pop edi
    jmp .l
.d:
    pop edi
    ret

; --- JSON.stringify & JSON.parse ---
jsn_json_stringify:
    xor eax, eax
    call js_get_arg
    push edi
    mov edi, js_str_tmp_buf
    mov ebp, js_str_tmp_buf + 1000
    mov dword [js_json_depth], 0
    call js_json_write_val
    mov byte [edi], 0
    mov esi, js_str_tmp_buf
    call js_str_new_z
    pop edi
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

js_json_write_val:
    ; ESI = JS_VAL*, EDI = out ptr, EBP = end ptr
    pushad
    inc dword [js_json_depth]
    cmp dword [js_json_depth], 8
    ja .null
    mov eax, [esi + JV_TYPE]
    cmp eax, JST_NULL
    je .null
    cmp eax, JST_UNDEF
    je .null
    cmp eax, JST_BOOL
    je .bool
    cmp eax, JST_NUM
    je .num
    cmp eax, JST_STR
    je .str
    cmp eax, JST_OBJ
    je .obj
.null:
    mov esi, str_js_null
    call web_append_bounded
    jmp .out
.bool:
    mov eax, [esi + JV_DATA]
    mov esi, str_js_false
    test eax, eax
    jz .ba
    mov esi, str_js_true
.ba: call web_append_bounded
    jmp .out
.num:
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    call web_append_bounded
    jmp .out
.str:
    cmp edi, ebp
    jae .out
    mov byte [edi], '"'
    inc edi
    mov esi, [esi + JV_DATA]
    add esi, JS_STR_DATA
    call web_append_bounded
    cmp edi, ebp
    jae .out
    mov byte [edi], '"'
    inc edi
    jmp .out
.obj:
    mov ebx, [esi + JV_DATA]
    imul ecx, ebx, JS_OBJ_SZ
    add ecx, JS_OBJ_POOL
    cmp dword [ecx + JO_KIND], JSOK_ARRAY
    jne .plain
    cmp edi, ebp
    jae .out
    mov byte [edi], '['
    inc edi
    xor edx, edx
.al:
    cmp edx, [ecx + JO_ARR_LEN]
    jae .ae
    test edx, edx
    jz .as
    cmp edi, ebp
    jae .out
    mov byte [edi], ','
    inc edi
.as:
    mov eax, edx
    call js_arr_key_str
    push ecx
    push edx
    mov ecx, eax
    mov eax, ebx
    push edi
    mov edi, js_tmp_val1
    call js_obj_get
    pop edi
    mov esi, js_tmp_val1
    call js_json_write_val
    pop edx
    pop ecx
    inc edx
    jmp .al
.ae:
    cmp edi, ebp
    jae .out
    mov byte [edi], ']'
    inc edi
    jmp .out
.plain:
    cmp edi, ebp
    jae .out
    mov byte [edi], '{'
    inc edi
    mov esi, [ecx + JO_HEAD_PROP]
    xor edx, edx
.pl:
    cmp esi, -1
    je .pe
    test edx, edx
    jz .ps
    cmp edi, ebp
    jae .out
    mov byte [edi], ','
    inc edi
.ps:
    imul eax, esi, JS_PROP_SZ
    add eax, JS_PROP_POOL
    push dword [eax + JP_NEXT]
    push edx
    push eax
    cmp edi, ebp
    jae .pp_done
    mov byte [edi], '"'
    inc edi
    mov esi, [eax + JP_KEY]
    add esi, JS_STR_DATA
    call web_append_bounded
    mov word [edi], '":'
    add edi, 2
    pop eax
    push eax
    lea esi, [eax + JP_VAL]
    call js_json_write_val
.pp_done:
    pop eax
    pop edx
    pop esi
    inc edx
    jmp .pl
.pe:
    cmp edi, ebp
    jae .out
    mov byte [edi], '}'
    inc edi
.out:
    dec dword [js_json_depth]
    mov [esp + 0], edi                  ; preserve updated EDI
    popad
    ret

jsn_json_parse:
    xor eax, eax
    call js_get_arg
    jnc .u
    call js_val_to_str
    push edi
    sub esp, 48
    lea edi, [esp]
    call js_lex_save
    lea esi, [eax + JS_STR_DATA]
    mov [js_lex_src], esi
    mov [js_lex_pos], esi
    add esi, [eax + JS_STR_LEN]
    mov [js_lex_end], esi
    call js_lex_next
    mov edi, [esp + 48]
    call js_eval_primary
    mov esi, esp
    call js_lex_restore
    add esp, 48
    pop edi
    ret
.u:
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

; --- Date (CMOS RTC + PIT ticks) ---
jsn_date_now:
    call rtc_read
    movzx eax, byte [rtc_hour]
    imul eax, 3600
    movzx ebx, byte [rtc_min]
    imul ebx, 60
    add eax, ebx
    movzx ebx, byte [rtc_sec]
    add eax, ebx
    imul eax, 1000
    mov ebx, [pit_ticks]
    and ebx, 0x7F
    imul ebx, 10
    add eax, ebx
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret

; ----------------------------------------------------------------------------
; Constants, Keyword Table, Punctuation Table & Strings
; ----------------------------------------------------------------------------
align 8
js_const_pi:        dq 3.14159265358979323846
js_const_e:         dq 2.71828182845904523536
js_const_sqrt2:     dq 1.41421356237309504880
js_const_ln2:       dq 0.69314718055994530942
js_const_10:        dq 10.0
js_const_inf:       dq 0x7FF0000000000000
js_const_nan:       dq 0x7FF8000000000000
js_f32_2e9:         dd 2000000000.0
js_f32_half:        dd 0.5
js_i_10:            dd 10
js_i_16:            dd 16
js_i_1000000:       dd 1000000
js_i_2g:            dd 0x80000000

; 1-char punctuation table: char, JPUNC_*
js_p1_table:
    db '(', JPUNC_LPAREN, ')', JPUNC_RPAREN, '{', JPUNC_LBRACE, '}', JPUNC_RBRACE
    db '[', JPUNC_LBRACK, ']', JPUNC_RBRACK, ';', JPUNC_SEMI,   ',', JPUNC_COMMA
    db '.', JPUNC_DOT,    ':', JPUNC_COLON,  '?', JPUNC_QMARK,  '+', JPUNC_PLUS
    db '-', JPUNC_MINUS,  '*', JPUNC_STAR,   '/', JPUNC_SLASH,  '%', JPUNC_PCT
    db '!', JPUNC_BANG,   '~', JPUNC_TILDE,  '&', JPUNC_AMP,    '|', JPUNC_PIPE
    db '^', JPUNC_CARET,  '<', JPUNC_LT,     '>', JPUNC_GT,     '=', JPUNC_EQ
    db 0, 0

; Compact keyword table: id, len, chars
js_kw_table:
    db JKW_VAR,        3, "var"
    db JKW_LET,        3, "let"
    db JKW_CONST,      5, "const"
    db JKW_FUNCTION,   8, "function"
    db JKW_RETURN,     6, "return"
    db JKW_IF,         2, "if"
    db JKW_ELSE,       4, "else"
    db JKW_WHILE,      5, "while"
    db JKW_DO,         2, "do"
    db JKW_FOR,        3, "for"
    db JKW_IN,         2, "in"
    db JKW_OF,         2, "of"
    db JKW_SWITCH,     6, "switch"
    db JKW_CASE,       4, "case"
    db JKW_DEFAULT,    7, "default"
    db JKW_BREAK,      5, "break"
    db JKW_CONTINUE,   8, "continue"
    db JKW_TRY,        3, "try"
    db JKW_CATCH,      5, "catch"
    db JKW_FINALLY,    7, "finally"
    db JKW_THROW,      5, "throw"
    db JKW_NEW,        3, "new"
    db JKW_THIS,       4, "this"
    db JKW_TRUE,       4, "true"
    db JKW_FALSE,      5, "false"
    db JKW_NULL,       4, "null"
    db JKW_UNDEFINED,  9, "undefined"
    db JKW_TYPEOF,     6, "typeof"
    db JKW_VOID,       4, "void"
    db JKW_DELETE,     6, "delete"
    db JKW_INSTANCEOF, 10, "instanceof"
    db 0

str_js_empty:       db 0
str_js_comma:       db ",", 0
str_js_window:      db "window", 0
str_js_self:        db "self", 0
str_js_globalthis:  db "globalThis", 0
str_js_console:     db "console", 0
str_js_math:        db "Math", 0
str_js_json:        db "JSON", 0
str_js_date:        db "Date", 0
str_js_array:       db "Array", 0
str_js_object:      db "Object", 0
str_js_parse:       db "parse", 0
str_js_stringify:   db "stringify", 0
str_js_log:         db "log", 0
str_js_warn:        db "warn", 0
str_js_error:       db "error", 0
str_js_info:        db "info", 0
str_js_clear:       db "clear", 0
str_js_pi:          db "PI", 0
str_js_e:           db "E", 0
str_js_sqrt2:       db "SQRT2", 0
str_js_ln2:         db "LN2", 0
str_js_abs:         db "abs", 0
str_js_floor:       db "floor", 0
str_js_ceil:        db "ceil", 0
str_js_round:       db "round", 0
str_js_trunc:       db "trunc", 0
str_js_sqrt:        db "sqrt", 0
str_js_pow:         db "pow", 0
str_js_min:         db "min", 0
str_js_max:         db "max", 0
str_js_sin:         db "sin", 0
str_js_cos:         db "cos", 0
str_js_tan:         db "tan", 0
str_js_random:      db "random", 0
str_js_sign:        db "sign", 0
str_js_parseint:    db "parseInt", 0
str_js_parsefloat:  db "parseFloat", 0
str_js_isnan:       db "isNaN", 0
str_js_isfinite:    db "isFinite", 0
str_js_number:      db "Number", 0
str_js_string:      db "String", 0
str_js_boolean:     db "Boolean", 0
str_js_eval:        db "eval", 0
str_js_encuri:      db "encodeURIComponent", 0
str_js_decuri:      db "decodeURIComponent", 0
str_js_isarray:     db "isArray", 0
str_js_keys:        db "keys", 0
str_js_values:      db "values", 0
str_js_assign:      db "assign", 0
str_js_fromcharcode: db "fromCharCode", 0
str_js_now:         db "now", 0
str_js_nan:         db "NaN", 0
str_js_inf:         db "Infinity", 0
str_js_ninf:        db "-Infinity", 0
str_js_big:         db "1e9+", 0
str_js_true:        db "true", 0
str_js_false:       db "false", 0
str_js_null:        db "null", 0
str_js_undef:       db "undefined", 0
str_js_obj_str:     db "[object Object]", 0
str_js_fn_str:      db "[Function]", 0
str_js_length:      db "length", 0
str_js_tofixed:     db "toFixed", 0
str_js_tostring:    db "toString", 0
str_js_ty_undef:    db "undefined", 0
str_js_ty_obj:      db "object", 0
str_js_ty_bool:     db "boolean", 0
str_js_ty_num:      db "number", 0
str_js_ty_str:      db "string", 0
str_js_ty_fn:       db "function", 0
str_js_sm_upper:    db "toUpperCase", 0
str_js_sm_lower:    db "toLowerCase", 0
str_js_sm_trim:     db "trim", 0
str_js_sm_charat:   db "charAt", 0
str_js_sm_idxof:    db "indexOf", 0
str_js_sm_incl:     db "includes", 0
str_js_sm_sw:       db "startsWith", 0
str_js_sm_ew:       db "endsWith", 0
str_js_sm_slice:    db "slice", 0
str_js_sm_substr:   db "substring", 0
str_js_sm_split:    db "split", 0
str_js_sm_repl:     db "replace", 0
str_js_sm_rep:      db "repeat", 0
str_js_am_push:     db "push", 0
str_js_am_pop:      db "pop", 0
str_js_am_join:     db "join", 0
str_js_am_map:      db "map", 0
str_js_am_filter:   db "filter", 0
str_js_am_reduce:   db "reduce", 0
str_js_am_foreach:  db "forEach", 0
str_js_am_idxof:    db "indexOf", 0
str_js_am_incl:     db "includes", 0
str_js_am_rev:      db "reverse", 0
str_js_err_steps:   db "RangeError: step budget exceeded", 0
str_js_err_depth:   db "RangeError: call stack exceeded", 0
str_js_err_stk:     db "RangeError: value stack overflow", 0
str_js_err_syn:     db "SyntaxError: unexpected token", 0
