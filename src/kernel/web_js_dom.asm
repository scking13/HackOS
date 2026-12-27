; ============================================================================
; HackOS Navigator 95 - JavaScript DOM, Events, Timers & Self-Test
; ============================================================================

; DOM node struct in JS_DOM_NODES (128 B each, up to 512 nodes)
JD_TAG              equ 0                ; 16 B
JD_ID               equ 16               ; 32 B
JD_CLASS            equ 48               ; 32 B
JD_NAME             equ 80               ; 24 B
JD_OPEN_START       equ 104              ; dd (offset in JS_DOM_HTML_BUF)
JD_OPEN_END         equ 108              ; dd (offset right after '>')
JD_CLOSE_START      equ 112              ; dd (offset of '</tag>' or OPEN_END for void)
JD_CLOSE_END        equ 116              ; dd (offset right after '</tag>')
JD_CTRL_IDX         equ 120              ; dd (-1 if not a form control)
JD_FLAGS            equ 124              ; dd (bit0=void)

; Timer struct in JS_TIMER_POOL (256 B each, 32 slots)
JTM_ACTIVE          equ 0                ; db
JTM_INTERVAL        equ 1                ; db
JTM_ID              equ 4                ; dd
JTM_DELAY_TICKS     equ 8                ; dd
JTM_NEXT_TICK       equ 12               ; dd
JTM_FN_VAL          equ 16               ; 16 B
JTM_CODE            equ 32               ; 224 B

; Event listener struct in JS_EVT_POOL (64 B each, 128 slots)
JEV_USED            equ 0                ; db
JEV_KIND            equ 1                ; db (1=click,2=change,3=submit,4=load,5=DOMContentLoaded)
JEV_TARGET          equ 2                ; db (0=window,1=document,2=dom_id,3=ctrl)
JEV_HASH            equ 4                ; dd
JEV_CTRL            equ 8                ; dd
JEV_FN_VAL          equ 12               ; 16 B
JEV_ID_STR          equ 28               ; 32 B

; Hitbox struct in JS_HITBOX_POOL (24 B each, 64 slots)
JHB_X1              equ 0
JHB_Y1              equ 4
JHB_X2              equ 8
JHB_Y2              equ 12
JHB_DOM_IDX         equ 16
JHB_PAD             equ 20

; localStorage entry in JS_STORAGE_POOL (256 B each, 64 slots)
JSTG_USED           equ 0                ; db
JSTG_KEY            equ 4                ; 64 B
JSTG_VAL            equ 68               ; 188 B

; ----------------------------------------------------------------------------
; Browser Globals Registration (called by js_reset_runtime)
; ----------------------------------------------------------------------------
js_dom_init_globals:
    pushad
    ; document
    mov eax, JSOK_DOC
    call js_obj_new
    mov [js_doc_obj], eax
    mov ebx, eax
    mov esi, str_js_document
    call js_global_set_obj
    ; location
    mov eax, JSOK_LOC
    call js_obj_new
    mov [js_loc_obj], eax
    mov ebx, eax
    mov esi, str_js_location
    call js_global_set_obj
    ; history
    mov eax, JSOK_HIST
    call js_obj_new
    mov [js_hist_obj], eax
    mov ebx, eax
    mov esi, str_js_history
    call js_global_set_obj
    ; navigator
    mov eax, JSOK_NAV
    call js_obj_new
    mov [js_nav_obj], eax
    mov ebx, eax
    mov esi, str_js_navigator
    call js_global_set_obj
    ; localStorage
    mov eax, JSOK_STORAGE
    call js_obj_new
    mov [js_stor_obj], eax
    mov ebx, eax
    mov esi, str_js_localstorage
    call js_global_set_obj
    ; Global browser functions
    mov esi, str_js_alert
    mov edx, jsn_win_alert
    call js_global_set_native
    mov esi, str_js_confirm
    mov edx, jsn_win_confirm
    call js_global_set_native
    mov esi, str_js_prompt
    mov edx, jsn_win_prompt
    call js_global_set_native
    mov esi, str_js_settimeout
    mov edx, jsn_set_timeout
    call js_global_set_native
    mov esi, str_js_setinterval
    mov edx, jsn_set_interval
    call js_global_set_native
    mov esi, str_js_cleartimeout
    mov edx, jsn_clear_timer
    call js_global_set_native
    mov esi, str_js_clearinterval
    mov edx, jsn_clear_timer
    call js_global_set_native
    mov esi, str_js_addevent
    mov edx, jsn_win_addevent
    call js_global_set_native
    mov esi, str_js_scrollto
    mov edx, jsn_win_scrollto
    call js_global_set_native
    mov esi, str_js_scrollby
    mov edx, jsn_win_scrollby
    call js_global_set_native
    popad
    ret

; ----------------------------------------------------------------------------
; Date Object Helper (CMOS RTC)
; ----------------------------------------------------------------------------
js_dom_new_date:
    call rtc_read
    mov eax, JSOK_DATE
    call js_obj_new
    ret

; ----------------------------------------------------------------------------
; Dynamic Object Property Getters / Setters (DOM, document, location, etc.)
; js_dom_obj_get: EAX = obj_id, ECX = key JS_STR*, EDI = dst JS_VAL* -> CF=1 if handled
; ----------------------------------------------------------------------------
js_dom_obj_get:
    pushad
    mov ebx, eax
    imul esi, ebx, JS_OBJ_SZ
    add esi, JS_OBJ_POOL
    mov edx, [esi + JO_KIND]
    lea eax, [ecx + JS_STR_DATA]        ; key NUL-term
    mov [js_dom_tmp_key], eax
    mov [js_dom_tmp_obj], esi
    mov [js_dom_tmp_id], ebx

    cmp edx, JSOK_GLOBAL
    je .g_global
    cmp edx, JSOK_DOC
    je .g_doc
    cmp edx, JSOK_DOM
    je .g_dom
    cmp edx, JSOK_STYLE
    je .g_style
    cmp edx, JSOK_LOC
    je .g_loc
    cmp edx, JSOK_HIST
    je .g_hist
    cmp edx, JSOK_NAV
    je .g_nav
    cmp edx, JSOK_STORAGE
    je .g_stor
    cmp edx, JSOK_DATE
    je .g_date
    cmp edx, JSOK_CLASSLIST
    je .g_cl
    jmp .miss

.g_global:
    mov esi, eax
    push edi
    mov edi, str_js_scrolly
    call web_str_eq_ci
    pop edi
    jnc .gg1
    fild dword [web_scroll_y]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .hit
.gg1:
    push edi
    mov edi, str_js_innerw
    call web_str_eq_ci
    pop edi
    jnc .gg2
    fild dword [web_vp_w]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .hit
.gg2:
    push edi
    mov edi, str_js_innerh
    call web_str_eq_ci
    pop edi
    jnc .miss
    fild dword [web_vp_h]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .hit

.g_doc:
    mov esi, eax
    push edi
    mov edi, str_js_title
    call web_str_eq_ci
    pop edi
    jnc .gd1
    mov esi, web_page_title
    jmp .ret_zstr
.gd1:
    push edi
    mov edi, str_js_url_p
    call web_str_eq_ci
    pop edi
    jnc .gd2
    mov esi, web_url_buf
    jmp .ret_zstr
.gd2:
    push edi
    mov edi, str_js_domain
    call web_str_eq_ci
    pop edi
    jnc .gd3
    mov esi, web_host_buf
    jmp .ret_zstr
.gd3:
    push edi
    mov edi, str_js_ready
    call web_str_eq_ci
    pop edi
    jnc .gd4
    mov esi, str_js_complete
    cmp dword [js_doc_ready], 1
    je .ret_zstr
    mov esi, str_js_loading
    jmp .ret_zstr
.gd4:
    push edi
    mov edi, str_js_cookie
    call web_str_eq_ci
    pop edi
    jnc .gd5
    ; Build cookie header value (without "Cookie: ")
    call js_build_cookie_str
    jmp .ret_zstr
.gd5:
    push edi
    mov edi, str_js_body
    call web_str_eq_ci
    pop edi
    jnc .gd6
    mov esi, str_js_body
    call js_find_dom_by_tag
    jnc .ret_null
    call js_wrap_dom_node
    jmp .hit
.gd6:
    ; Document methods
    mov edx, jsn_doc_write
    push edi
    mov edi, str_js_write
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_doc_writeln
    push edi
    mov edi, str_js_writeln
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_doc_getelbyid
    push edi
    mov edi, str_js_getelbyid
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_doc_qs
    push edi
    mov edi, str_js_qs
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_doc_qsa
    push edi
    mov edi, str_js_qsa
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_doc_gettags
    push edi
    mov edi, str_js_gettags
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_doc_getcls
    push edi
    mov edi, str_js_getcls
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_doc_createel
    push edi
    mov edi, str_js_createel
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_doc_addevent
    push edi
    mov edi, str_js_addevent
    call web_str_eq_ci
    pop edi
    jc .ret_native
    jmp .miss

.g_loc:
    mov esi, eax
    push edi
    mov edi, str_js_href
    call web_str_eq_ci
    pop edi
    jnc .gl1
    mov esi, web_url_buf
    jmp .ret_zstr
.gl1:
    push edi
    mov edi, str_js_host
    call web_str_eq_ci
    pop edi
    jnc .gl2
    mov esi, web_host_buf
    jmp .ret_zstr
.gl2:
    push edi
    mov edi, str_js_pathname
    call web_str_eq_ci
    pop edi
    jnc .gl3
    mov esi, web_path_buf
    jmp .ret_zstr
.gl3:
    push edi
    mov edi, str_js_protocol
    call web_str_eq_ci
    pop edi
    jnc .gl4
    mov esi, str_js_proto_http
    cmp byte [web_cur_tls], 1
    jne .ret_zstr
    mov esi, str_js_proto_https
    jmp .ret_zstr
.gl4:
    mov edx, jsn_loc_reload
    push edi
    mov edi, str_js_reload
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_loc_assign
    push edi
    mov edi, str_js_assign_m
    call web_str_eq_ci
    pop edi
    jc .ret_native
    jmp .miss

.g_hist:
    mov esi, eax
    push edi
    mov edi, str_js_length
    call web_str_eq_ci
    pop edi
    jnc .gh1
    fild dword [web_hist_cnt]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .hit
.gh1:
    mov edx, jsn_hist_back
    push edi
    mov edi, str_js_back
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_hist_fwd
    push edi
    mov edi, str_js_forward
    call web_str_eq_ci
    pop edi
    jc .ret_native
    jmp .miss

.g_nav:
    mov esi, eax
    push edi
    mov edi, str_js_useragent
    call web_str_eq_ci
    pop edi
    jnc .gn1
    mov esi, str_js_ua_val
    jmp .ret_zstr
.gn1:
    push edi
    mov edi, str_js_platform
    call web_str_eq_ci
    pop edi
    jnc .miss
    mov esi, str_js_plat_val
    jmp .ret_zstr

.g_stor:
    mov esi, eax
    mov edx, jsn_stor_get
    push edi
    mov edi, str_js_getitem
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_stor_set
    push edi
    mov edi, str_js_setitem
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_stor_rem
    push edi
    mov edi, str_js_remitem
    call web_str_eq_ci
    pop edi
    jc .ret_native
    push edi
    mov edi, str_js_clear
    call web_str_eq_ci
    pop edi
    mov edx, jsn_stor_clear
    jc .ret_native
    jmp .miss

.g_date:
    mov esi, eax
    call rtc_read
    push edi
    mov edi, str_js_dt_yr
    call web_str_eq_ci
    pop edi
    jnc .dt1
    movzx eax, word [rtc_year]
    jmp .ret_int
.dt1:
    push edi
    mov edi, str_js_dt_mo
    call web_str_eq_ci
    pop edi
    jnc .dt2
    movzx eax, byte [rtc_month]
    dec eax
    jmp .ret_int
.dt2:
    push edi
    mov edi, str_js_dt_day
    call web_str_eq_ci
    pop edi
    jnc .dt3
    movzx eax, byte [rtc_day]
    jmp .ret_int
.dt3:
    push edi
    mov edi, str_js_dt_hr
    call web_str_eq_ci
    pop edi
    jnc .dt4
    movzx eax, byte [rtc_hour]
    jmp .ret_int
.dt4:
    push edi
    mov edi, str_js_dt_min
    call web_str_eq_ci
    pop edi
    jnc .dt5
    movzx eax, byte [rtc_min]
    jmp .ret_int
.dt5:
    push edi
    mov edi, str_js_dt_sec
    call web_str_eq_ci
    pop edi
    jnc .dt6
    movzx eax, byte [rtc_sec]
    jmp .ret_int
.dt6:
    mov edx, jsn_date_now
    push edi
    mov edi, str_js_dt_time
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_date_tostr
    push edi
    mov edi, str_js_tostring
    call web_str_eq_ci
    pop edi
    jc .ret_native
    jmp .miss

.g_style:
    ; Style object: read property from node's style="..." attribute
    mov ebx, [esi + JO_DOM_IDX]
    cmp ebx, -1
    je .ret_empty
    push edi
    mov edi, [js_dom_tmp_key]
    call js_dom_get_style_prop          ; EBX=dom_idx, EDI=prop -> EAX=JS_STR*
    pop edi
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    jmp .hit

.g_cl:
    mov esi, eax
    mov edx, jsn_cl_add
    push edi
    mov edi, str_js_cl_add
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_cl_rem
    push edi
    mov edi, str_js_cl_rem
    call web_str_eq_ci
    pop edi
    jc .ret_native
    mov edx, jsn_cl_tog
    push edi
    mov edi, str_js_cl_tog
    call web_str_eq_ci
    pop edi
    jc .ret_native
    jmp .miss

.g_dom:
    mov ebx, esi                        ; obj ptr
    mov edx, [ebx + JO_DOM_IDX]
    ; Dynamic DOM methods
    mov esi, eax
    push edx
    mov edx, jsn_dom_getattr
    push edi
    mov edi, str_js_getattr
    call web_str_eq_ci
    pop edi
    jc .ret_nat_p
    mov edx, jsn_dom_setattr
    push edi
    mov edi, str_js_setattr
    call web_str_eq_ci
    pop edi
    jc .ret_nat_p
    mov edx, jsn_dom_append
    push edi
    mov edi, str_js_appendchild
    call web_str_eq_ci
    pop edi
    jc .ret_nat_p
    mov edx, jsn_dom_remove
    push edi
    mov edi, str_js_remove
    call web_str_eq_ci
    pop edi
    jc .ret_nat_p
    mov edx, jsn_dom_addevent
    push edi
    mov edi, str_js_addevent
    call web_str_eq_ci
    pop edi
    jc .ret_nat_p
    pop edx
    ; Dynamic DOM properties
    push edi
    mov edi, str_js_style
    call web_str_eq_ci
    pop edi
    jnc .dm_id
    ; Create style proxy bound to dom_idx
    mov eax, JSOK_STYLE
    call js_obj_new
    imul ecx, eax, JS_OBJ_SZ
    add ecx, JS_OBJ_POOL
    mov [ecx + JO_DOM_IDX], edx
    mov dword [edi + JV_TYPE], JST_OBJ
    mov [edi + JV_DATA], eax
    jmp .hit
.dm_id:
    cmp edx, -1
    je .miss
    imul ebp, edx, JS_DOM_SZ
    add ebp, JS_DOM_NODES
    push edi
    mov edi, str_js_dom_id
    call web_str_eq_ci
    pop edi
    jnc .dm_tag
    lea esi, [ebp + JD_ID]
    jmp .ret_zstr
.dm_tag:
    push edi
    mov edi, str_js_tagname
    call web_str_eq_ci
    pop edi
    jnc .dm_cls
    lea esi, [ebp + JD_TAG]
    jmp .ret_zstr
.dm_cls:
    push edi
    mov edi, str_js_classname
    call web_str_eq_ci
    pop edi
    jnc .dm_ih
    lea esi, [ebp + JD_CLASS]
    jmp .ret_zstr
.dm_ih:
    push edi
    mov edi, str_js_innerhtml
    call web_str_eq_ci
    pop edi
    jc .do_ih
    push edi
    mov edi, str_js_textcontent
    call web_str_eq_ci
    pop edi
    jc .do_ih
    push edi
    mov edi, str_js_innertext
    call web_str_eq_ci
    pop edi
    jnc .dm_val
.do_ih:
    mov eax, [ebp + JD_OPEN_END]
    mov ecx, [ebp + JD_CLOSE_START]
    sub ecx, eax
    jns .ih_ok
    xor ecx, ecx
.ih_ok:
    lea esi, [JS_DOM_HTML_BUF + eax]
    call js_str_new
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    jmp .hit
.dm_val:
    push edi
    mov edi, str_js_value
    call web_str_eq_ci
    pop edi
    jnc .dm_chk
    ; If bound to a form control, read live WFC_VAL!
    mov ecx, [ebp + JD_CTRL_IDX]
    cmp ecx, -1
    je .dm_val_attr
    cmp ecx, [web_ctrl_cnt]
    jae .dm_val_attr
    imul esi, ecx, WEB_CTRL_SZ
    add esi, web_form_ctrls + WFC_VAL
    jmp .ret_zstr
.dm_val_attr:
    mov esi, str_js_value
    call js_dom_get_attr_str
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    jmp .hit
.dm_chk:
    push edi
    mov edi, str_js_checked
    call web_str_eq_ci
    pop edi
    jnc .miss
    mov ecx, [ebp + JD_CTRL_IDX]
    xor eax, eax
    cmp ecx, -1
    je .chk_st
    cmp ecx, [web_ctrl_cnt]
    jae .chk_st
    imul esi, ecx, WEB_CTRL_SZ
    add esi, web_form_ctrls
    movzx eax, byte [esi + WFC_CHK]
.chk_st:
    mov dword [edi + JV_TYPE], JST_BOOL
    mov [edi + JV_DATA], eax
    jmp .hit

.ret_nat_p:
    add esp, 4
.ret_native:
    mov dword [edi + JV_TYPE], JST_NATIVE
    mov [edi + JV_DATA], edx
    jmp .hit
.ret_zstr:
    call js_str_new_z
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    jmp .hit
.ret_empty:
    mov esi, str_js_empty
    jmp .ret_zstr
.ret_int:
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    jmp .hit
.ret_null:
    mov dword [edi + JV_TYPE], JST_NULL
    mov dword [edi + JV_DATA], 0
.hit:
    popad
    stc
    ret
.miss:
    popad
    clc
    ret

; Dynamic Object Setters: js_dom_obj_set(EAX=obj_id, ECX=key JS_STR*, EDX=JS_VAL*) -> CF=1 if handled
js_dom_obj_set:
    pushad
    mov ebx, eax
    imul esi, ebx, JS_OBJ_SZ
    add esi, JS_OBJ_POOL
    mov eax, [esi + JO_KIND]
    mov [js_dom_tmp_obj], esi
    mov [js_dom_tmp_id], ebx
    lea edi, [ecx + JS_STR_DATA]
    mov [js_dom_tmp_key], edi

    cmp eax, JSOK_DOC
    je .s_doc
    cmp eax, JSOK_LOC
    je .s_loc
    cmp eax, JSOK_DOM
    je .s_dom
    cmp eax, JSOK_STYLE
    je .s_style
    jmp .miss

.s_doc:
    push esi
    mov esi, edi
    mov edi, str_js_title
    call web_str_eq_ci
    pop esi
    jnc .miss
    mov esi, edx
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    mov edi, web_page_title
    mov ecx, 42
    call web_copy_bounded
    mov byte [gui_full_dirty], 1
    jmp .hit

.s_loc:
    push esi
    mov esi, edi
    mov edi, str_js_href
    call web_str_eq_ci
    pop esi
    jnc .miss
    mov esi, edx
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    mov edi, js_pend_nav_url
    mov ecx, 510
    call web_copy_bounded
    mov dword [js_pend_nav_kind], 1
    jmp .hit

.s_style:
    mov ebx, [esi + JO_DOM_IDX]
    cmp ebx, -1
    je .hit
    mov esi, edx
    call js_val_to_str
    mov edx, eax                        ; val JS_STR*
    mov edi, [js_dom_tmp_key]
    call js_dom_set_style_prop
    jmp .hit

.s_dom:
    mov ebx, [esi + JO_DOM_IDX]
    cmp ebx, -1
    je .miss
    imul ebp, ebx, JS_DOM_SZ
    add ebp, JS_DOM_NODES
    ; innerHTML / textContent / innerText
    mov esi, edi
    mov edi, str_js_innerhtml
    call web_str_eq_ci
    jc .do_ih
    mov edi, str_js_textcontent
    call web_str_eq_ci
    jc .do_ih
    mov edi, str_js_innertext
    call web_str_eq_ci
    jnc .sd_val
.do_ih:
    mov esi, edx
    call js_val_to_str
    mov esi, [ebp + JD_OPEN_END]
    mov ecx, [ebp + JD_CLOSE_START]
    push eax
    lea edi, [eax + JS_STR_DATA]
    mov edx, [eax + JS_STR_LEN]
    call js_dom_splice
    pop eax
    jmp .hit
.sd_val:
    mov edi, str_js_value
    call web_str_eq_ci
    jnc .sd_chk
    mov esi, edx
    call js_val_to_str
    mov ecx, [ebp + JD_CTRL_IDX]
    cmp ecx, -1
    je .sd_val_ok
    cmp ecx, [web_ctrl_cnt]
    jae .sd_val_ok
    imul edi, ecx, WEB_CTRL_SZ
    add edi, web_form_ctrls + WFC_VAL
    push esi
    lea esi, [eax + JS_STR_DATA]
    mov ecx, 95
    call web_copy_bounded
    pop esi
    mov byte [gui_full_dirty], 1
.sd_val_ok:
    jmp .hit
.sd_chk:
    mov edi, str_js_checked
    call web_str_eq_ci
    jnc .miss
    mov esi, edx
    call js_val_to_bool
    mov ecx, [ebp + JD_CTRL_IDX]
    cmp ecx, -1
    je .hit
    cmp ecx, [web_ctrl_cnt]
    jae .hit
    imul edi, ecx, WEB_CTRL_SZ
    add edi, web_form_ctrls
    mov [edi + WFC_CHK], al
    mov byte [gui_full_dirty], 1
.hit:
    popad
    stc
    ret
.miss:
    popad
    clc
    ret

; ----------------------------------------------------------------------------
; DOM Indexing & Safe HTML Splicing
; ----------------------------------------------------------------------------
js_dom_reindex:
    pushad
    mov dword [js_dom_node_cnt], 0
    mov esi, JS_DOM_HTML_BUF
    mov ebp, esi
    add ebp, [html_body_len]
    xor ebx, ebx                        ; running form control index
.scan:
    cmp esi, ebp
    jae .done
    cmp byte [esi], '<'
    jne .nx
    mov al, [esi + 1]
    cmp al, '/'
    je .nx
    cmp al, '!'
    je .nx
    cmp al, '?'
    je .nx
    cmp al, 'A'
    jb .nx
    cmp al, 'z'
    ja .nx
    ; Open tag found at ESI
    mov eax, [js_dom_node_cnt]
    cmp eax, JS_DOM_MAX
    jae .done
    imul edi, eax, JS_DOM_SZ
    add edi, JS_DOM_NODES
    mov ecx, esi
    sub ecx, JS_DOM_HTML_BUF
    mov [edi + JD_OPEN_START], ecx
    mov dword [edi + JD_CTRL_IDX], -1
    mov dword [edi + JD_FLAGS], 0
    mov byte [edi + JD_ID], 0
    mov byte [edi + JD_CLASS], 0
    mov byte [edi + JD_NAME], 0
    ; Copy tag name (lowercase)
    push esi
    inc esi
    push edi
    mov ecx, 14
.tg:
    mov al, [esi]
    cmp al, '>'
    je .tgd
    cmp al, ' '
    je .tgd
    cmp al, '/'
    je .tgd
    cmp al, 9
    je .tgd
    cmp al, 10
    je .tgd
    cmp al, 13
    je .tgd
    cmp al, 'A'
    jb .tgs
    cmp al, 'Z'
    ja .tgs
    add al, 32
.tgs:
    test ecx, ecx
    jz .tg_sk
    mov [edi], al
    inc edi
    dec ecx
.tg_sk:
    inc esi
    jmp .tg
.tgd:
    mov byte [edi], 0
    pop edi
    ; Extract id=, class=, name=
    push edi
    push esi
    mov edi, str_wb_at_id
    call web_get_attr
    pop esi
    pop edi
    jnc .ck_cls
    push esi
    push edi
    add edi, JD_ID
    mov esi, edx
    cmp ecx, 30
    jbe .ic
    mov ecx, 30
.ic: rep movsb
    mov byte [edi], 0
    pop edi
    pop esi
.ck_cls:
    push edi
    push esi
    mov edi, str_wb_at_class
    call web_get_attr
    pop esi
    pop edi
    jnc .ck_nm
    push esi
    push edi
    add edi, JD_CLASS
    mov esi, edx
    cmp ecx, 30
    jbe .cc
    mov ecx, 30
.cc: rep movsb
    mov byte [edi], 0
    pop edi
    pop esi
.ck_nm:
    push edi
    push esi
    mov edi, str_wb_at_name
    call web_get_attr
    pop esi
    pop edi
    jnc .sk_end
    push esi
    push edi
    add edi, JD_NAME
    mov esi, edx
    cmp ecx, 22
    jbe .nc
    mov ecx, 22
.nc: rep movsb
    mov byte [edi], 0
    pop edi
    pop esi
.sk_end:
    call web_skip_tag_end
    mov ecx, esi
    sub ecx, JS_DOM_HTML_BUF
    mov [edi + JD_OPEN_END], ecx
    mov [edi + JD_CLOSE_START], ecx
    mov [edi + JD_CLOSE_END], ecx
    ; Track form control index (matching web_render.asm order!)
    push esi
    push edi
    lea esi, [edi + JD_TAG]
    mov edi, str_wb_tg_input
    call web_str_eq_ci
    jc .is_inp
    mov edi, str_wb_tg_button
    call web_str_eq_ci
    jc .is_ctrl
    mov edi, str_wb_tg_select
    call web_str_eq_ci
    jc .is_ctrl
    mov edi, str_wb_tg_textarea
    call web_str_eq_ci
    jc .is_ctrl
    jmp .not_ctrl
.is_inp:
    ; Check type="hidden" (does NOT allocate a form control!)
    mov esi, [esp + 8]
    inc esi
    mov edi, str_wb_at_type
    call web_get_attr
    jnc .is_ctrl
    mov esi, edx
    mov edi, str_wb_v_hidden
    call web_str_prefix_ci
    jc .not_ctrl
.is_ctrl:
    pop edi
    pop esi
    mov [edi + JD_CTRL_IDX], ebx
    inc ebx
    jmp .chk_void
.not_ctrl:
    pop edi
    pop esi
.chk_void:
    ; Find matching close tag if not void
    push esi
    push edi
    lea esi, [edi + JD_TAG]
    call js_is_void_tag
    pop edi
    pop esi
    jc .is_void
    call js_find_close_tag
    jmp .inc_node
.is_void:
    or dword [edi + JD_FLAGS], 1
.inc_node:
    inc dword [js_dom_node_cnt]
    pop esi
.nx:
    inc esi
    jmp .scan
.done:
    popad
    ret

js_is_void_tag:
    ; ESI = lowercase tag name -> CF=1 if void
    push edi
    mov edi, js_void_tags
.l:
    cmp byte [edi], 0
    je .no
    call web_str_eq_ci
    jc .yes
.nx:
    cmp byte [edi], 0
    je .nx2
    inc edi
    jmp .nx
.nx2:
    inc edi
    jmp .l
.yes: pop edi
    stc
    ret
.no: pop edi
    clc
    ret

js_find_close_tag:
    ; EDI = node ptr, ESI = pos right after open tag '>', EBP = end of HTML
    pushad
    mov edx, 1                          ; nesting depth
.l:
    cmp esi, ebp
    jae .d
    cmp byte [esi], '<'
    jne .nx
    cmp byte [esi + 1], '/'
    je .close
    push esi
    inc esi
    push edi
    add edi, JD_TAG
    call web_tag_match_ci
    pop edi
    pop esi
    jnc .nx
    inc edx
    jmp .nx
.close:
    push esi
    add esi, 2
    push edi
    add edi, JD_TAG
    call web_tag_match_ci
    pop edi
    pop esi
    jnc .nx
    dec edx
    jnz .nx
    mov eax, esi
    sub eax, JS_DOM_HTML_BUF
    mov [edi + JD_CLOSE_START], eax
    call web_skip_tag_end
    mov eax, esi
    sub eax, JS_DOM_HTML_BUF
    mov [edi + JD_CLOSE_END], eax
    jmp .d
.nx:
    inc esi
    jmp .l
.d:
    popad
    ret

; Safe splice in JS_DOM_HTML_BUF: replace [ESI..ECX) with EDI (len EDX)
js_dom_splice:
    pushad
    mov eax, [html_body_len]
    ; Clamp start/end
    cmp esi, eax
    jbe .s1
    mov esi, eax
.s1:
    cmp ecx, esi
    jae .s2
    mov ecx, esi
.s2:
    cmp ecx, eax
    jbe .s3
    mov ecx, eax
.s3:
    ; Compute new_len = esi + edx + (eax - ecx)
    mov ebx, eax
    sub ebx, ecx                        ; tail_len
    lea ebp, [esi + edx]
    add ebp, ebx
    cmp ebp, JS_DOM_HTML_MAX
    jbe .fit
    mov edx, JS_DOM_HTML_MAX
    sub edx, esi
    sub edx, ebx
    jns .fit2
    popad
    ret
.fit2:
    lea ebp, [esi + edx]
    add ebp, ebx
.fit:
    push ebx
    push ecx
    push edx
    push esi
    push edi
    ; Copy prefix -> JS_DOM_SCRATCH
    mov esi, JS_DOM_HTML_BUF
    mov ecx, [esp + 4]
    mov edi, JS_DOM_SCRATCH
    rep movsb
    ; Copy replacement
    pop esi                             ; EDI (repl ptr)
    pop ebx                             ; ESI (start)
    pop ecx                             ; EDX (repl len)
    rep movsb
    ; Copy tail
    pop ecx                             ; old end
    pop eax                             ; tail_len
    lea esi, [JS_DOM_HTML_BUF + ecx]
    mov ecx, eax
    rep movsb
    mov byte [edi], 0
    sub edi, JS_DOM_SCRATCH
    ; Copy back to JS_DOM_HTML_BUF
    mov esi, JS_DOM_SCRATCH
    mov ecx, edi
    mov [html_body_len], ecx
    mov dword [html_body_ptr], JS_DOM_HTML_BUF
    mov edi, JS_DOM_HTML_BUF
    rep movsb
    mov byte [edi], 0
    call js_dom_reindex
    mov byte [gui_full_dirty], 1
    popad
    ret

; Helpers: get/set inline style property on DOM node EBX
js_dom_get_style_prop:
    ; EBX = dom_idx, EDI = prop name -> EAX = JS_STR*
    pushad
    imul ebp, ebx, JS_DOM_SZ
    add ebp, JS_DOM_NODES
    mov esi, [ebp + JD_OPEN_START]
    add esi, JS_DOM_HTML_BUF
    inc esi
    mov edi, str_wb_at_style
    call web_get_attr
    jnc .empty
    ; Search for prop name inside edx..edx+ecx
    mov esi, edx
    mov ebx, [esp + 0]                  ; saved EDI (prop)
.l:
    test ecx, ecx
    jz .empty
    push edi
    mov edi, ebx
    call web_str_prefix_ci
    pop edi
    jc .got
    inc esi
    dec ecx
    jmp .l
.got:
    push esi
    mov esi, ebx
    call str_len
    pop esi
    add esi, eax
.sk:
    cmp byte [esi], ' '
    je .ska
    cmp byte [esi], ':'
    je .ska
    cmp byte [esi], 9
    jne .cp
.ska: inc esi
    jmp .sk
.cp:
    mov edi, js_str_tmp_buf
    mov ecx, 60
.cpl:
    lodsb
    test al, al
    jz .cpd
    cmp al, ';'
    je .cpd
    cmp al, '"'
    je .cpd
    cmp al, "'"
    je .cpd
    test ecx, ecx
    jz .cpl
    stosb
    dec ecx
    jmp .cpl
.cpd:
    mov byte [edi], 0
    mov esi, js_str_tmp_buf
    call js_str_new_z
    mov [esp + 28], eax
    popad
    ret
.empty:
    mov esi, str_js_empty
    call js_str_new_z
    mov [esp + 28], eax
    popad
    ret

js_dom_set_style_prop:
    ; EBX = dom_idx, EDI = prop name, EDX = val JS_STR*
    pushad
    mov [js_dom_tmp_key], edi
    mov [js_dom_tmp_id], edx
    imul ebp, ebx, JS_DOM_SZ
    add ebp, JS_DOM_NODES
    mov esi, [ebp + JD_OPEN_START]
    add esi, JS_DOM_HTML_BUF
    inc esi
    mov edi, str_wb_at_style
    call web_get_attr
    jc .repl_style
    ; No existing style= attr: build ' style="prop:val;"' and insert before '>'
    mov edi, js_str_tmp_buf
    push ebp
    mov ebp, js_str_tmp_buf + 900
    mov esi, str_js_style_eq
    call web_append_bounded
    mov esi, [js_dom_tmp_key]
    call web_append_bounded
    mov byte [edi], ':'
    inc edi
    mov eax, [js_dom_tmp_id]
    lea esi, [eax + JS_STR_DATA]
    call web_append_bounded
    mov word [edi], ';"'
    add edi, 2
    mov byte [edi], 0
    pop ebp
    mov esi, [ebp + JD_OPEN_END]
    dec esi
    mov ecx, esi
    mov edi, js_str_tmp_buf
    push esi
    mov esi, edi
    call str_len
    mov edx, eax
    pop esi
    call js_dom_splice
    popad
    ret
.repl_style:
    ; Replace existing style value (edx..edx+ecx) cleanly with 'prop:val;'
    push edx
    push ecx
    mov edi, js_str_tmp_buf
    push ebp
    mov ebp, js_str_tmp_buf + 900
    mov esi, [js_dom_tmp_key]
    call web_append_bounded
    mov byte [edi], ':'
    inc edi
    mov eax, [js_dom_tmp_id]
    lea esi, [eax + JS_STR_DATA]
    call web_append_bounded
    mov byte [edi], ';'
    inc edi
    mov byte [edi], 0
    pop ebp
    pop ecx
    pop edx
    mov esi, edx
    sub esi, JS_DOM_HTML_BUF            ; start offset
    add ecx, esi                        ; end offset
    mov edi, js_str_tmp_buf
    push esi
    mov esi, edi
    call str_len
    mov edx, eax
    pop esi
    call js_dom_splice
    popad
    ret

js_dom_get_attr_str:
    ; EBP = node ptr, ESI = attr name (without '=') -> EAX = JS_STR*
    pushad
    mov edi, js_str_tmp_buf
    push ebp
    mov ebp, js_str_tmp_buf + 60
    call web_append_bounded
    mov word [edi], '='
    pop ebp
    mov esi, [ebp + JD_OPEN_START]
    add esi, JS_DOM_HTML_BUF
    inc esi
    mov edi, js_str_tmp_buf
    call web_get_attr
    jnc .empty
    mov esi, edx
    call js_str_new
    mov [esp + 28], eax
    popad
    ret
.empty:
    mov esi, str_js_empty
    call js_str_new_z
    mov [esp + 28], eax
    popad
    ret

js_find_dom_by_id:
    ; ESI = id NUL-term -> CF=1, EAX = dom_idx
    push ecx
    push edx
    push edi
    xor ecx, ecx
.l:
    cmp ecx, [js_dom_node_cnt]
    jae .no
    imul edx, ecx, JS_DOM_SZ
    add edx, JS_DOM_NODES
    lea edi, [edx + JD_ID]
    call web_str_eq_ci
    jc .hit
    inc ecx
    jmp .l
.hit:
    mov eax, ecx
    pop edi
    pop edx
    pop ecx
    stc
    ret
.no:
    pop edi
    pop edx
    pop ecx
    clc
    ret

js_find_dom_by_tag:
    ; ESI = tag NUL-term -> CF=1, EAX = dom_idx
    push ecx
    push edx
    push edi
    xor ecx, ecx
.l:
    cmp ecx, [js_dom_node_cnt]
    jae .no
    imul edx, ecx, JS_DOM_SZ
    add edx, JS_DOM_NODES
    lea edi, [edx + JD_TAG]
    call web_str_eq_ci
    jc .hit
    inc ecx
    jmp .l
.hit:
    mov eax, ecx
    pop edi
    pop edx
    pop ecx
    stc
    ret
.no:
    pop edi
    pop edx
    pop ecx
    clc
    ret

js_wrap_dom_node:
    ; EAX = dom_idx, EDI = dst JS_VAL*
    push ebx
    push ecx
    mov ebx, eax
    mov eax, JSOK_DOM
    call js_obj_new
    imul ecx, eax, JS_OBJ_SZ
    add ecx, JS_OBJ_POOL
    mov [ecx + JO_DOM_IDX], ebx
    mov dword [edi + JV_TYPE], JST_OBJ
    mov [edi + JV_DATA], eax
    pop ecx
    pop ebx
    ret

js_build_cookie_str:
    ; Formats matching cookies into js_str_tmp_buf -> ESI = js_str_tmp_buf
    pushad
    mov edi, js_str_tmp_buf
    mov ebp, js_str_tmp_buf + 900
    xor ecx, ecx
    xor ebx, ebx
.l:
    cmp ecx, WEB_COOKIE_MAX
    jae .d
    imul edx, ecx, WEB_COOKIE_SZ
    add edx, web_cookies
    cmp byte [edx + WCK_USED], 1
    jne .nx
    cmp byte [edx + WCK_SECURE], 1
    jne .jck_dom
    cmp byte [web_cur_tls], 1
    jne .nx
.jck_dom:
    mov esi, web_host_buf
    push edi
    lea edi, [edx + WCK_DOMAIN]
    call web_domain_matches
    pop edi
    jnc .nx
    mov esi, web_path_buf
    push edi
    lea edi, [edx + WCK_PATH]
    call web_str_prefix_ci
    pop edi
    jnc .nx
    test ebx, ebx
    jz .em
    mov word [edi], '; '
    add edi, 2
.em:
    lea esi, [edx + WCK_NAME]
    call web_append_bounded
    mov byte [edi], '='
    inc edi
    lea esi, [edx + WCK_VAL]
    call web_append_bounded
    inc ebx
.nx:
    inc ecx
    jmp .l
.d:
    mov byte [edi], 0
    popad
    mov esi, js_str_tmp_buf
    ret

; ----------------------------------------------------------------------------
; Native Browser API Handlers
; ----------------------------------------------------------------------------
jsn_win_alert:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    push edi
    lea esi, [eax + JS_STR_DATA]
    mov edi, JS_ALERT_BUF
    mov ecx, 500
    call web_copy_bounded
    mov byte [web_js_alert_open], 1
    mov byte [gui_full_dirty], 1
    mov esi, str_js_alert_pfx
    mov edi, js_str_tmp_buf
    mov ebp, js_str_tmp_buf + 1000
    call web_append_bounded
    mov esi, JS_ALERT_BUF
    call web_append_bounded
    mov esi, js_str_tmp_buf
    mov al, 1
    call js_console_log_z
    pop edi
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_win_confirm:
    call jsn_win_alert
    mov dword [edi + JV_TYPE], JST_BOOL
    mov dword [edi + JV_DATA], 1
    ret

jsn_win_prompt:
    mov eax, 1
    call js_get_arg
    call js_val_to_str
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_win_scrollto:
    mov eax, 1
    call js_get_arg
    call js_val_to_int32
    test eax, eax
    jns .ok
    xor eax, eax
.ok:
    mov [web_scroll_y], eax
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_win_scrollby:
    mov eax, 1
    call js_get_arg
    call js_val_to_int32
    add eax, [web_scroll_y]
    test eax, eax
    jns .ok
    xor eax, eax
.ok:
    mov [web_scroll_y], eax
    call web_clamp_scroll
    mov byte [gui_full_dirty], 1
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_doc_write:
    xor ecx, ecx
.l:
    cmp ecx, [js_call_argc]
    jae .d
    mov eax, ecx
    call js_get_arg
    call js_val_to_str
    push ecx
    push edi
    mov edx, [js_doc_write_len]
    lea edi, [JS_DOC_WRITE_BUF + edx]
    mov ebp, JS_DOC_WRITE_BUF + JS_DOC_WRITE_MAX
    lea esi, [eax + JS_STR_DATA]
    call web_append_bounded
    sub edi, JS_DOC_WRITE_BUF
    mov [js_doc_write_len], edi
    pop edi
    pop ecx
    inc ecx
    jmp .l
.d:
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_doc_writeln:
    call jsn_doc_write
    mov edx, [js_doc_write_len]
    cmp edx, JS_DOC_WRITE_MAX - 2
    jae .d
    mov byte [JS_DOC_WRITE_BUF + edx], 10
    mov byte [JS_DOC_WRITE_BUF + edx + 1], 0
    inc dword [js_doc_write_len]
.d: ret

jsn_doc_getelbyid:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    call js_find_dom_by_id
    jnc .null
    call js_wrap_dom_node
    ret
.null:
    mov dword [edi + JV_TYPE], JST_NULL
    mov dword [edi + JV_DATA], 0
    ret

jsn_doc_qs:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    cmp byte [esi], '#'
    jne .tag
    inc esi
    call js_find_dom_by_id
    jnc .null
    call js_wrap_dom_node
    ret
.tag:
    call js_find_dom_by_tag
    jnc .null
    call js_wrap_dom_node
    ret
.null:
    mov dword [edi + JV_TYPE], JST_NULL
    mov dword [edi + JV_DATA], 0
    ret

jsn_doc_qsa:
    push edi
    mov eax, JSOK_ARRAY
    call js_obj_new
    pop edi
    mov dword [edi + JV_TYPE], JST_OBJ
    mov [edi + JV_DATA], eax
    ret

jsn_doc_gettags:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    mov ebp, eax                        ; tag JS_STR*
    push edi
    mov eax, JSOK_ARRAY
    call js_obj_new
    mov [js_dom_tmp_id], eax
    xor ecx, ecx
    xor ebx, ebx
.l:
    cmp ecx, [js_dom_node_cnt]
    jae .d
    imul edx, ecx, JS_DOM_SZ
    add edx, JS_DOM_NODES
    lea esi, [edx + JD_TAG]
    lea edi, [ebp + JS_STR_DATA]
    call web_str_eq_ci
    jnc .nx
    mov eax, ecx
    mov edi, js_tmp_val1
    call js_wrap_dom_node
    mov eax, ebx
    call js_arr_key_str
    push ecx
    mov ecx, eax
    mov eax, [js_dom_tmp_id]
    mov edx, js_tmp_val1
    call js_obj_set
    pop ecx
    inc ebx
.nx:
    inc ecx
    jmp .l
.d:
    pop edi
    mov dword [edi + JV_TYPE], JST_OBJ
    mov eax, [js_dom_tmp_id]
    mov [edi + JV_DATA], eax
    ret

jsn_doc_getcls:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    mov ebp, eax
    push edi
    mov eax, JSOK_ARRAY
    call js_obj_new
    mov [js_dom_tmp_id], eax
    xor ecx, ecx
    xor ebx, ebx
.l:
    cmp ecx, [js_dom_node_cnt]
    jae .d
    imul edx, ecx, JS_DOM_SZ
    add edx, JS_DOM_NODES
    lea esi, [edx + JD_CLASS]
    lea edi, [ebp + JS_STR_DATA]
    call web_str_eq_ci
    jnc .nx
    mov eax, ecx
    mov edi, js_tmp_val1
    call js_wrap_dom_node
    mov eax, ebx
    call js_arr_key_str
    push ecx
    mov ecx, eax
    mov eax, [js_dom_tmp_id]
    mov edx, js_tmp_val1
    call js_obj_set
    pop ecx
    inc ebx
.nx:
    inc ecx
    jmp .l
.d:
    pop edi
    mov dword [edi + JV_TYPE], JST_OBJ
    mov eax, [js_dom_tmp_id]
    mov [edi + JV_DATA], eax
    ret

jsn_doc_createel:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    mov ebx, eax
    mov eax, JSOK_DOM
    call js_obj_new
    imul ecx, eax, JS_OBJ_SZ
    add ecx, JS_OBJ_POOL
    mov dword [ecx + JO_DOM_IDX], -1
    ; Store tag name in JO_DOM_ID_STR for appendChild
    push esi
    push edi
    lea esi, [ebx + JS_STR_DATA]
    lea edi, [ecx + JO_DOM_ID_STR]
    mov ecx, 30
    call web_copy_bounded
    pop edi
    pop esi
    mov dword [edi + JV_TYPE], JST_OBJ
    mov [edi + JV_DATA], eax
    ret

jsn_dom_getattr:
    mov ebx, [esi + JV_DATA]
    imul ebx, JS_OBJ_SZ
    add ebx, JS_OBJ_POOL
    mov ebx, [ebx + JO_DOM_IDX]
    cmp ebx, -1
    je .empty
    imul ebp, ebx, JS_DOM_SZ
    add ebp, JS_DOM_NODES
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    call js_dom_get_attr_str
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret
.empty:
    mov esi, str_js_empty
    call js_str_new_z
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

jsn_dom_setattr:
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_dom_append:
    ; parent.appendChild(child): serializes <tag>innerHTML</tag> before parent's close tag!
    pushad
    mov ebx, [esi + JV_DATA]
    imul ebx, JS_OBJ_SZ
    add ebx, JS_OBJ_POOL
    mov ebx, [ebx + JO_DOM_IDX]
    cmp ebx, -1
    je .d
    imul ebp, ebx, JS_DOM_SZ
    add ebp, JS_DOM_NODES
    xor eax, eax
    call js_get_arg
    jnc .d
    cmp dword [esi + JV_TYPE], JST_OBJ
    jne .d
    mov eax, [esi + JV_DATA]
    imul ecx, eax, JS_OBJ_SZ
    add ecx, JS_OBJ_POOL
    mov edi, js_str_tmp_buf
    mov byte [edi], '<'
    inc edi
    push ebp
    mov ebp, js_str_tmp_buf + 900
    lea esi, [ecx + JO_DOM_ID_STR]
    cmp byte [esi], 0
    jne .tn
    mov esi, str_js_div
.tn:
    call web_append_bounded
    mov byte [edi], '>'
    inc edi
    ; Read child's innerHTML/textContent prop if set
    push ecx
    push eax
    mov esi, str_js_textcontent
    call js_str_new_z
    mov ecx, eax
    pop eax
    push edi
    mov edi, js_tmp_val1
    call js_obj_get
    pop edi
    jc .got_txt
    pop ecx
    push ecx
    push eax
    mov esi, str_js_innerhtml
    call js_str_new_z
    mov ecx, eax
    pop eax
    push edi
    mov edi, js_tmp_val1
    call js_obj_get
    pop edi
    jnc .no_txt
.got_txt:
    mov esi, js_tmp_val1
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    call web_append_bounded
.no_txt:
    pop ecx
    mov word [edi], '</'
    add edi, 2
    lea esi, [ecx + JO_DOM_ID_STR]
    cmp byte [esi], 0
    jne .tn2
    mov esi, str_js_div
.tn2:
    call web_append_bounded
    mov byte [edi], '>'
    inc edi
    mov byte [edi], 0
    pop ebp
    ; Splice before parent JD_CLOSE_START
    mov esi, [ebp + JD_CLOSE_START]
    mov ecx, esi
    mov edi, js_str_tmp_buf
    push esi
    mov esi, edi
    call str_len
    mov edx, eax
    pop esi
    call js_dom_splice
.d:
    popad
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_dom_remove:
    mov ebx, [esi + JV_DATA]
    imul ebx, JS_OBJ_SZ
    add ebx, JS_OBJ_POOL
    mov ebx, [ebx + JO_DOM_IDX]
    cmp ebx, -1
    je .d
    imul ebp, ebx, JS_DOM_SZ
    add ebp, JS_DOM_NODES
    mov esi, [ebp + JD_OPEN_START]
    mov ecx, [ebp + JD_CLOSE_END]
    mov edi, str_js_empty
    xor edx, edx
    call js_dom_splice
.d:
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_win_addevent:
    mov bh, 0                           ; target=window
    jmp jsn_add_evt_common
jsn_doc_addevent:
    mov bh, 1                           ; target=document
    jmp jsn_add_evt_common
jsn_dom_addevent:
    mov bh, 2                           ; target=dom_id
jsn_add_evt_common:
    pushad
    mov eax, [js_evt_cnt]
    cmp eax, JS_EVT_MAX
    jae .d
    imul ebp, eax, JS_EVT_SZ
    add ebp, JS_EVT_POOL
    mov byte [ebp + JEV_USED], 1
    mov [ebp + JEV_TARGET], bh
    mov dword [ebp + JEV_CTRL], -1
    mov byte [ebp + JEV_ID_STR], 0
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    mov bl, 1
    mov edi, str_js_ev_click
    call web_str_eq_ci
    jc .ek
    mov bl, 2
    mov edi, str_js_ev_chg
    call web_str_eq_ci
    jc .ek
    mov bl, 3
    mov edi, str_js_ev_sub
    call web_str_eq_ci
    jc .ek
    mov bl, 4
    mov edi, str_js_ev_load
    call web_str_eq_ci
    jc .ek
    mov bl, 5
    mov edi, str_js_ev_dcl
    call web_str_eq_ci
    jc .ek
    mov bl, 1
.ek:
    mov [ebp + JEV_KIND], bl
    mov eax, 1
    call js_get_arg
    lea edi, [ebp + JEV_FN_VAL]
    call js_val_copy
    inc dword [js_evt_cnt]
.d:
    popad
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_cl_add:
jsn_cl_rem:
jsn_cl_tog:
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_loc_reload:
    mov dword [js_pend_nav_kind], 2
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret
jsn_loc_assign:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    push edi
    lea esi, [eax + JS_STR_DATA]
    mov edi, js_pend_nav_url
    mov ecx, 510
    call web_copy_bounded
    pop edi
    mov dword [js_pend_nav_kind], 1
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret
jsn_hist_back:
    mov dword [js_pend_nav_kind], 3
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret
jsn_hist_fwd:
    mov dword [js_pend_nav_kind], 4
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

; localStorage
jsn_stor_get:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    push edi
    lea esi, [eax + JS_STR_DATA]
    xor ecx, ecx
.l:
    cmp ecx, JS_STORAGE_MAX
    jae .nf
    imul edx, ecx, JS_STORAGE_SZ
    add edx, JS_STORAGE_POOL
    cmp byte [edx + JSTG_USED], 1
    jne .nx
    lea edi, [edx + JSTG_KEY]
    call web_str_eq_ci
    jnc .nx
    lea esi, [edx + JSTG_VAL]
    call js_str_new_z
    pop edi
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret
.nx: inc ecx
    jmp .l
.nf: pop edi
    mov dword [edi + JV_TYPE], JST_NULL
    mov dword [edi + JV_DATA], 0
    ret

jsn_stor_set:
    pushad
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    push eax                            ; key
    mov eax, 1
    call js_get_arg
    call js_val_to_str
    pop ebx                             ; key
    mov ebp, eax                        ; val
    ; Find existing or free slot
    mov ecx, 0
    mov edi, -1
.l:
    cmp ecx, JS_STORAGE_MAX
    jae .use
    imul edx, ecx, JS_STORAGE_SZ
    add edx, JS_STORAGE_POOL
    cmp byte [edx + JSTG_USED], 1
    jne .nf
    lea esi, [ebx + JS_STR_DATA]
    push edi
    lea edi, [edx + JSTG_KEY]
    call web_str_eq_ci
    pop edi
    jc .write
    jmp .nx
.nf:
    cmp edi, -1
    jne .nx
    mov edi, ecx
.nx: inc ecx
    jmp .l
.use:
    cmp edi, -1
    je .d
    imul edx, edi, JS_STORAGE_SZ
    add edx, JS_STORAGE_POOL
.write:
    mov byte [edx + JSTG_USED], 1
    lea esi, [ebx + JS_STR_DATA]
    lea edi, [edx + JSTG_KEY]
    mov ecx, 62
    call web_copy_bounded
    lea esi, [ebp + JS_STR_DATA]
    lea edi, [edx + JSTG_VAL]
    mov ecx, 186
    call web_copy_bounded
.d: popad
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_stor_rem:
    xor eax, eax
    call js_get_arg
    call js_val_to_str
    push edi
    lea esi, [eax + JS_STR_DATA]
    xor ecx, ecx
.l:
    cmp ecx, JS_STORAGE_MAX
    jae .d
    imul edx, ecx, JS_STORAGE_SZ
    add edx, JS_STORAGE_POOL
    cmp byte [edx + JSTG_USED], 1
    jne .nx
    lea edi, [edx + JSTG_KEY]
    call web_str_eq_ci
    jnc .nx
    mov byte [edx + JSTG_USED], 0
    jmp .d
.nx: inc ecx
    jmp .l
.d: pop edi
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_stor_clear:
    push edi
    mov edi, JS_STORAGE_POOL
    xor eax, eax
    mov ecx, (JS_STORAGE_MAX * JS_STORAGE_SZ) / 4
    rep stosd
    pop edi
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

jsn_date_tostr:
    call rtc_read
    push edi
    mov edi, js_str_tmp_buf
    movzx eax, byte [rtc_hour]
    call fmt_dec2
    add edi, 2
    mov byte [edi], ':'
    inc edi
    movzx eax, byte [rtc_min]
    call fmt_dec2
    add edi, 2
    mov byte [edi], ':'
    inc edi
    movzx eax, byte [rtc_sec]
    call fmt_dec2
    add edi, 2
    mov byte [edi], 0
    mov esi, js_str_tmp_buf
    call js_str_new_z
    pop edi
    mov dword [edi + JV_TYPE], JST_STR
    mov [edi + JV_DATA], eax
    ret

; ----------------------------------------------------------------------------
; Timers (setTimeout / setInterval / clearTimeout / web_js_poll)
; ----------------------------------------------------------------------------
jsn_set_timeout:
    mov bl, 0
    jmp jsn_timer_alloc
jsn_set_interval:
    mov bl, 1
jsn_timer_alloc:
    pushad
    xor ecx, ecx
.l:
    cmp ecx, JS_TIMER_MAX
    jae .full
    imul ebp, ecx, JS_TIMER_SZ
    add ebp, JS_TIMER_POOL
    cmp byte [ebp + JTM_ACTIVE], 0
    je .found
    inc ecx
    jmp .l
.found:
    mov byte [ebp + JTM_ACTIVE], 1
    mov [ebp + JTM_INTERVAL], bl
    mov eax, [js_next_timer_id]
    mov [ebp + JTM_ID], eax
    inc dword [js_next_timer_id]
    mov [ebp + JTM_CODE], byte 0
    ; Delay ms -> PIT ticks (10 ms/tick, min 5 ticks = 50 ms)
    mov eax, 1
    call js_get_arg
    call js_val_to_int32
    xor edx, edx
    mov ecx, 10
    div ecx
    cmp eax, 5
    jae .d_ok
    mov eax, 5
.d_ok:
    mov [ebp + JTM_DELAY_TICKS], eax
    add eax, [pit_ticks]
    mov [ebp + JTM_NEXT_TICK], eax
    ; Callback: func or string
    xor eax, eax
    call js_get_arg
    lea edi, [ebp + JTM_FN_VAL]
    call js_val_copy
    cmp dword [esi + JV_TYPE], JST_STR
    jne .inc
    mov eax, [esi + JV_DATA]
    lea esi, [eax + JS_STR_DATA]
    lea edi, [ebp + JTM_CODE]
    mov ecx, 220
    call web_copy_bounded
.inc:
    inc dword [js_active_timers]
    mov eax, [ebp + JTM_ID]
    mov [esp + 28], eax
    popad
    mov [js_fpu_i64_tmp], eax
    fild dword [js_fpu_i64_tmp]
    fstp qword [edi + JV_DATA]
    mov dword [edi + JV_TYPE], JST_NUM
    ret
.full:
    popad
    mov dword [edi + JV_TYPE], JST_NUM
    mov dword [edi + JV_DATA], 0
    mov dword [edi + JV_HI], 0
    ret

jsn_clear_timer:
    xor eax, eax
    call js_get_arg
    call js_val_to_int32
    xor ecx, ecx
.l:
    cmp ecx, JS_TIMER_MAX
    jae .d
    imul edx, ecx, JS_TIMER_SZ
    add edx, JS_TIMER_POOL
    cmp byte [edx + JTM_ACTIVE], 1
    jne .nx
    cmp [edx + JTM_ID], eax
    jne .nx
    mov byte [edx + JTM_ACTIVE], 0
    cmp dword [js_active_timers], 0
    je .d
    dec dword [js_active_timers]
    jmp .d
.nx: inc ecx
    jmp .l
.d:
    mov dword [edi + JV_TYPE], JST_UNDEF
    ret

js_clear_all_timers:
    pushad
    mov edi, JS_TIMER_POOL
    xor eax, eax
    mov ecx, (JS_TIMER_MAX * JS_TIMER_SZ) / 4
    rep stosd
    mov dword [js_active_timers], 0
    popad
    ret

; Called from main_loop in entry.asm
web_js_poll:
    cmp dword [js_active_timers], 0
    je .ret
    cmp byte [web_js_enabled], 1
    jne .ret
    pushad
    mov edx, [pit_ticks]
    xor ecx, ecx
.l:
    cmp ecx, JS_TIMER_MAX
    jae .done
    imul ebp, ecx, JS_TIMER_SZ
    add ebp, JS_TIMER_POOL
    cmp byte [ebp + JTM_ACTIVE], 1
    jne .nx
    mov eax, edx
    sub eax, [ebp + JTM_NEXT_TICK]
    js .nx                              ; not expired yet
    ; Fire timer!
    cmp byte [ebp + JTM_INTERVAL], 1
    je .rearm
    mov byte [ebp + JTM_ACTIVE], 0
    cmp dword [js_active_timers], 0
    je .fire
    dec dword [js_active_timers]
    jmp .fire
.rearm:
    mov eax, edx
    add eax, [ebp + JTM_DELAY_TICKS]
    mov [ebp + JTM_NEXT_TICK], eax
.fire:
    push ecx
    push edx
    push ebp
    cmp byte [ebp + JTM_CODE], 0
    je .fire_fn
    lea esi, [ebp + JTM_CODE]
    call js_eval_z
    jmp .fired
.fire_fn:
    lea esi, [ebp + JTM_FN_VAL]
    mov edx, js_cur_this
    xor eax, eax
    xor ecx, ecx
    mov edi, js_last_result
    call js_call_value
.fired:
    pop ebp
    pop edx
    pop ecx
    mov byte [gui_full_dirty], 1
    call js_run_pending_nav
.nx:
    inc ecx
    jmp .l
.done:
    popad
.ret:
    ret

js_run_pending_nav:
    mov eax, [js_pend_nav_kind]
    test eax, eax
    jz .r
    mov dword [js_pend_nav_kind], 0
    cmp eax, 1
    jne .r2
    mov esi, js_pend_nav_url
    call web_navigate_str
    ret
.r2: cmp eax, 2
    jne .r3
    call web_reload_current
    ret
.r3: cmp eax, 3
    jne .r4
    call web_hist_go_back
    ret
.r4:
    call web_hist_go_fwd
.r: ret

; ----------------------------------------------------------------------------
; Page <script> Execution Pipeline (web_js_on_page_loaded)
; ----------------------------------------------------------------------------
web_js_on_page_loaded:
    pushad
    cmp byte [web_js_enabled], 1
    jne .done
    cmp byte [web_view_mode], WEB_VIEW_HTML
    jne .done
    ; Do not truncate large modern HTML pages (> JS_DOM_HTML_MAX)!
    mov eax, [html_body_len]
    cmp eax, JS_DOM_HTML_MAX
    ja .done
    mov [web_orig_body_len], eax
    push dword [html_body_ptr]
    push eax
    call js_reset_runtime
    pop eax
    pop esi
    mov edi, JS_DOM_HTML_BUF
    mov ecx, eax
    rep movsb
    mov byte [edi], 0
    mov dword [html_body_ptr], JS_DOM_HTML_BUF
    mov [html_body_len], eax
    call js_dom_reindex

    ; Scan JS_DOM_HTML_BUF for <script ...>...</script>
    mov esi, JS_DOM_HTML_BUF
    mov dword [js_ext_loaded_cnt], 0
.scan:
    mov al, [esi]
    test al, al
    jz .after_scripts
    cmp al, '<'
    jne .snx
    cmp byte [esi + 1], '/'
    je .snx
    push esi
    inc esi
    mov edi, str_wb_tg_script
    call web_tag_match_ci
    pop esi
    jnc .snx
    ; Check type= attribute (skip non-JS)
    push esi
    inc esi
    mov edi, str_wb_at_type
    call web_get_attr
    pop esi
    jnc .chk_src
    push esi
    mov esi, edx
    mov edi, str_js_type_json
    call web_str_prefix_ci
    pop esi
    jc .skip_script
.chk_src:
    ; Find end of open <script ...> tag
    push esi
    inc esi
    mov edi, str_wb_at_src
    call web_get_attr
    mov ebx, 0
    jnc .no_src
    mov ebx, 1
    mov [js_sc_src_p], edx
    mov [js_sc_src_l], ecx
.no_src:
    pop esi
    call web_skip_tag_end
    mov [js_sc_body_s], esi
    ; Find </script> (case-insensitive)
.find_end:
    mov al, [esi]
    test al, al
    jz .after_scripts
    cmp al, '<'
    jne .fenx
    cmp byte [esi + 1], '/'
    jne .fenx
    push esi
    add esi, 2
    mov edi, str_wb_tg_script
    call web_tag_match_ci
    pop esi
    jc .got_end
.fenx:
    inc esi
    jmp .find_end
.got_end:
    mov [js_sc_body_e], esi
    call web_skip_tag_end
    mov [js_sc_after], esi
    mov dword [js_doc_write_len], 0
    test ebx, ebx
    jz .run_inline
    ; External <script src="..."> (up to 4 scripts)
    cmp dword [js_ext_loaded_cnt], 4
    jae .after_one
    inc dword [js_ext_loaded_cnt]
    call js_load_ext_script
    jmp .after_one
.run_inline:
    mov esi, [js_sc_body_s]
    mov ecx, [js_sc_body_e]
    sub ecx, esi
    jle .after_one
    call js_eval_buf
.after_one:
    ; Splice any document.write output right after </script>
    mov eax, [js_doc_write_len]
    test eax, eax
    jz .cont_scan
    mov esi, [js_sc_after]
    sub esi, JS_DOM_HTML_BUF
    mov ecx, esi
    mov edi, JS_DOC_WRITE_BUF
    mov edx, eax
    call js_dom_splice
    add esi, edx
    add esi, JS_DOM_HTML_BUF
    mov [js_sc_after], esi
.cont_scan:
    mov esi, [js_sc_after]
    jmp .scan
.skip_script:
    call web_skip_tag_end
    jmp .scan
.snx:
    inc esi
    jmp .scan

.after_scripts:
    mov dword [js_doc_ready], 1
    call js_dom_reindex
    ; Fire DOMContentLoaded & load listeners
    mov bl, 5
    call js_fire_evt_kind
    mov bl, 4
    call js_fire_evt_kind
    call js_run_pending_nav
    mov byte [gui_full_dirty], 1
.done:
    popad
    ret

js_load_ext_script:
    pushad
    cmp byte [web_offline_mode], 1
    je .done
    mov esi, [js_sc_src_p]
    mov ecx, [js_sc_src_l]
    call web_resolve_url
    cmp byte [web_res_url], 0
    je .done
    ; file:// or http:// / https://
    mov esi, web_res_url
    mov edi, str_web_file_pfx
    call web_str_prefix_ci
    jnc .net
    add esi, 7
    mov edi, IMG_BODY_BUF
    mov ecx, 65536
    call fs_read_file
    jnc .done
    mov esi, IMG_BODY_BUF
    mov ecx, eax
    call js_eval_buf
    jmp .done
.net:
    mov byte [web_img_use_tls], 0
    mov word [web_img_port], 80
    mov edi, str_web_https
    call web_str_prefix_ci
    jnc .nh
    mov byte [web_img_use_tls], 1
    mov word [web_img_port], 443
    add esi, 8
    jmp .host
.nh:
    mov edi, str_web_http
    call web_str_prefix_ci
    jnc .done
    add esi, 7
.host:
    mov edi, web_img_host_buf
    mov ecx, WEB_HOST_MAX - 2
.hl: lodsb
    test al, al
    jz .hd
    cmp al, '/'
    je .hd
    cmp al, ':'
    je .hd
    stosb
    dec ecx
    jnz .hl
.hd: mov byte [edi], 0
    dec esi
    cmp byte [esi], '/'
    je .p
    mov word [web_img_path_buf], 0x002F
    jmp .dns
.p: mov edi, web_img_path_buf
    mov ecx, WEB_URL_MAX
    call web_copy_bounded
.dns:
    mov esi, web_img_host_buf
    call net_parse_ipv4
    jc .ip
    call net_dns_resolve
    jnc .done
.ip:
    mov [http_req_ip], eax
    mov ax, [web_img_port]
    mov [http_req_port], ax
    mov al, [web_img_use_tls]
    mov [http_req_use_tls], al
    mov dword [http_req_method], str_http_m_get
    mov dword [http_req_host], web_img_host_buf
    mov dword [http_req_path], web_img_path_buf
    mov dword [http_req_hdrs], 0
    mov dword [http_req_body], 0
    mov dword [http_req_body_len], 0
    mov dword [http_req_timeout], 450
    mov dword [http_raw_dst], IMG_RAW_BUF
    mov dword [http_body_dst], IMG_BODY_BUF
    call net_http_request
    jnc .done
    mov esi, IMG_BODY_BUF
    mov ecx, [http_last_body_len]
    call js_eval_buf
.done:
    popad
    ret

; ----------------------------------------------------------------------------
; Event Dispatchers
; ----------------------------------------------------------------------------
js_fire_evt_kind:
    ; BL = JEV_KIND
    pushad
    xor ecx, ecx
.l:
    cmp ecx, [js_evt_cnt]
    jae .d
    imul ebp, ecx, JS_EVT_SZ
    add ebp, JS_EVT_POOL
    cmp byte [ebp + JEV_USED], 1
    jne .nx
    cmp [ebp + JEV_KIND], bl
    jne .nx
    push ecx
    lea esi, [ebp + JEV_FN_VAL]
    mov edx, js_cur_this
    xor eax, eax
    xor ecx, ecx
    mov edi, js_last_result
    call js_call_value
    pop ecx
.nx: inc ecx
    jmp .l
.d: popad
    ret

; js_dispatch_ctrl_click: EAX = ctrl_idx -> CF=1 if default prevented / handled
js_dispatch_ctrl_click:
    pushad
    cmp byte [web_js_enabled], 1
    jne .no
    ; Find DOM node with JD_CTRL_IDX == EAX
    xor ecx, ecx
.l:
    cmp ecx, [js_dom_node_cnt]
    jae .no
    imul ebp, ecx, JS_DOM_SZ
    add ebp, JS_DOM_NODES
    cmp [ebp + JD_CTRL_IDX], eax
    je .hit
    inc ecx
    jmp .l
.hit:
    mov esi, str_js_onclick
    call js_dom_get_attr_str
    cmp dword [eax + JS_STR_LEN], 0
    je .no
    ; Unescape basic entities (&quot; -> ", &apos; -> ', &amp; -> &, &lt;, &gt;)
    lea esi, [eax + JS_STR_DATA]
    mov edi, js_str_tmp_buf
    mov ebp, js_str_tmp_buf + 900
    call js_unescape_html_attr
    mov esi, js_str_tmp_buf
    call js_eval_z
    call js_run_pending_nav
    mov byte [gui_full_dirty], 1
    ; Return false?
    cmp dword [js_last_result + JV_TYPE], JST_BOOL
    jne .no
    cmp dword [js_last_result + JV_DATA], 0
    jne .no
    popad
    stc
    ret
.no:
    popad
    clc
    ret

js_dispatch_ctrl_change:
    pushad
    cmp byte [web_js_enabled], 1
    jne .d
    xor ecx, ecx
.l:
    cmp ecx, [js_dom_node_cnt]
    jae .d
    imul ebp, ecx, JS_DOM_SZ
    add ebp, JS_DOM_NODES
    cmp [ebp + JD_CTRL_IDX], eax
    je .hit
    inc ecx
    jmp .l
.hit:
    mov esi, str_js_onchange
    call js_dom_get_attr_str
    cmp dword [eax + JS_STR_LEN], 0
    je .d
    lea esi, [eax + JS_STR_DATA]
    mov edi, js_str_tmp_buf
    mov ebp, js_str_tmp_buf + 900
    call js_unescape_html_attr
    mov esi, js_str_tmp_buf
    call js_eval_z
    call js_run_pending_nav
    mov byte [gui_full_dirty], 1
.d: popad
    ret

js_dispatch_form_submit:
    pushad
    cmp byte [web_js_enabled], 1
    jne .no
    popad
    clc
    ret
.no: popad
    clc
    ret

js_dispatch_link_click:
    pop eax
    push eax
    ret

js_eval_url:
    ; ESI = code after "javascript:"
    pushad
    cmp byte [web_js_enabled], 1
    jne .d
    mov edi, js_str_tmp_buf
    mov ecx, 900
    call web_urldecode_bounded
    mov esi, js_str_tmp_buf
    call js_eval_z
    call js_run_pending_nav
    mov byte [gui_full_dirty], 1
.d: popad
    ret

js_dispatch_dom_click:
    ; EAX = screen x, EBX = screen y -> CF=1 if hit
    pushad
    cmp byte [web_js_enabled], 1
    jne .no
    xor ecx, ecx
.l:
    cmp ecx, [js_hitbox_cnt]
    jae .no
    imul edx, ecx, JHB_SZ
    add edx, JS_HITBOX_POOL
    cmp eax, [edx + JHB_X1]
    jl .nx
    cmp eax, [edx + JHB_X2]
    jg .nx
    cmp ebx, [edx + JHB_Y1]
    jl .nx
    cmp ebx, [edx + JHB_Y2]
    jg .nx
    mov edx, [edx + JHB_DOM_IDX]
    imul ebp, edx, JS_DOM_SZ
    add ebp, JS_DOM_NODES
    mov esi, str_js_onclick
    call js_dom_get_attr_str
    cmp dword [eax + JS_STR_LEN], 0
    je .nx
    lea esi, [eax + JS_STR_DATA]
    mov edi, js_str_tmp_buf
    mov ebp, js_str_tmp_buf + 900
    call js_unescape_html_attr
    mov esi, js_str_tmp_buf
    call js_eval_z
    call js_run_pending_nav
    mov byte [gui_full_dirty], 1
    popad
    stc
    ret
.nx: inc ecx
    jmp .l
.no: popad
    clc
    ret
JHB_SZ              equ JS_HITBOX_SZ

js_unescape_html_attr:
    ; ESI -> EDI bounded by EBP
    pushad
.l:
    cmp edi, ebp
    jae .d
    mov al, [esi]
    test al, al
    jz .d
    cmp al, '&'
    jne .st
    call web_decode_entity
.st:
    mov [edi], al
    inc edi
    inc esi
    jmp .l
.d:
    mov byte [edi], 0
    popad
    ret

; ----------------------------------------------------------------------------
; Boot-Time 12-Test Self-Test (js_selftest)
; ----------------------------------------------------------------------------
js_selftest:
    pushad
    mov dword [js_selftest_mask], 0
    mov byte [js_selftest_ok], 0
    call js_reset_runtime

    ; T0: Arithmetic & float precedence
    mov esi, str_jst_0
    mov edi, str_jsr_0
    mov ebx, 1
    call js_st_check
    ; T1: var/let/const/++
    mov esi, str_jst_1
    mov edi, str_jsr_1
    mov ebx, 2
    call js_st_check
    ; T2: Strings
    mov esi, str_jst_2
    mov edi, str_jsr_2
    mov ebx, 4
    call js_st_check
    ; T3: Control flow / switch
    mov esi, str_jst_3
    mov edi, str_jsr_3
    mov ebx, 8
    call js_st_check
    ; T4: Recursion + closures (fib(10)==55)
    mov esi, str_jst_4
    mov edi, str_jsr_4
    mov ebx, 16
    call js_st_check
    ; T5: Arrow functions + array map/filter/reduce
    mov esi, str_jst_5
    mov edi, str_jsr_5
    mov ebx, 32
    call js_st_check
    ; T6: Objects + for..in + Object.keys
    mov esi, str_jst_6
    mov edi, str_jsr_6
    mov ebx, 64
    call js_st_check
    ; T7: Math x87 builtins
    mov esi, str_jst_7
    mov edi, str_jsr_7
    mov ebx, 128
    call js_st_check
    ; T8: JSON.parse / JSON.stringify
    mov esi, str_jst_8
    mov edi, str_jsr_8
    mov ebx, 256
    call js_st_check
    ; T9: try / catch / throw
    mov esi, str_jst_9
    mov edi, str_jsr_9
    mov ebx, 512
    call js_st_check
    ; T10: typeof / === / ?? / && / ||
    mov esi, str_jst_10
    mov edi, str_jsr_10
    mov ebx, 1024
    call js_st_check
    ; T11: DOM document.write + getElementById + innerHTML
    mov esi, str_jst_11_html
    push edi
    mov edi, JS_DOM_HTML_BUF
    call copy_z_adv
    mov byte [edi], 0
    sub edi, JS_DOM_HTML_BUF
    mov [html_body_len], edi
    pop edi
    call js_dom_reindex
    mov esi, str_jst_11
    mov edi, str_jsr_11
    mov ebx, 2048
    call js_st_check

    cmp dword [js_selftest_mask], 0x0FFF
    jne .done
    mov byte [js_selftest_ok], 1
.done:
    call js_reset_runtime
    popad
    ret

js_st_check:
    ; ESI = code, EDI = expected str, EBX = mask bit
    pushad
    call js_eval_z
    cmp dword [js_err_flag], 0
    jne .fail
    mov esi, js_last_result
    call js_val_to_str
    lea esi, [eax + JS_STR_DATA]
    call web_str_eq_ci
    jnc .fail
    or [js_selftest_mask], ebx
.fail:
    popad
    ret

; Static self-test status (persists outside JS_RAM_BASE across js_reset_runtime!)
js_selftest_mask:   dd 0
js_selftest_ok:     db 0

; State slots inside JS_STATE_BASE
js_dom_tmp_key      equ (JS_STATE_BASE + 0xA10)
js_dom_tmp_obj      equ (JS_STATE_BASE + 0xA14)
js_dom_tmp_id       equ (JS_STATE_BASE + 0xA18)
js_ext_loaded_cnt   equ (JS_STATE_BASE + 0xA1C)
js_sc_src_p         equ (JS_STATE_BASE + 0xA20)
js_sc_src_l         equ (JS_STATE_BASE + 0xA24)
js_sc_body_s        equ (JS_STATE_BASE + 0xA28)
js_sc_body_e        equ (JS_STATE_BASE + 0xA2C)
js_sc_after         equ (JS_STATE_BASE + 0xA30)

; Void tags NUL-separated list
js_void_tags:
    db "br",0,"hr",0,"img",0,"input",0,"meta",0,"link",0
    db "area",0,"base",0,"col",0,"embed",0,"param",0,"source",0,"track",0,"wbr",0,0

str_js_document:    db "document", 0
str_js_location:    db "location", 0
str_js_history:     db "history", 0
str_js_navigator:   db "navigator", 0
str_js_localstorage: db "localStorage", 0
str_js_alert:       db "alert", 0
str_js_confirm:     db "confirm", 0
str_js_prompt:      db "prompt", 0
str_js_settimeout:  db "setTimeout", 0
str_js_setinterval: db "setInterval", 0
str_js_cleartimeout: db "clearTimeout", 0
str_js_clearinterval: db "clearInterval", 0
str_js_addevent:    db "addEventListener", 0
str_js_scrollto:    db "scrollTo", 0
str_js_scrollby:    db "scrollBy", 0
str_js_scrolly:     db "scrollY", 0
str_js_innerw:      db "innerWidth", 0
str_js_innerh:      db "innerHeight", 0
str_js_title:       db "title", 0
str_js_url_p:       db "URL", 0
str_js_domain:      db "domain", 0
str_js_ready:       db "readyState", 0
str_js_complete:    db "complete", 0
str_js_loading:     db "loading", 0
str_js_cookie:      db "cookie", 0
str_js_body:        db "body", 0
str_js_write:       db "write", 0
str_js_writeln:     db "writeln", 0
str_js_getelbyid:   db "getElementById", 0
str_js_qs:          db "querySelector", 0
str_js_qsa:         db "querySelectorAll", 0
str_js_gettags:     db "getElementsByTagName", 0
str_js_getcls:      db "getElementsByClassName", 0
str_js_createel:    db "createElement", 0
str_js_href:        db "href", 0
str_js_host:        db "host", 0
str_js_pathname:    db "pathname", 0
str_js_protocol:    db "protocol", 0
str_js_proto_http:  db "http:", 0
str_js_proto_https: db "https:", 0
str_js_reload:      db "reload", 0
str_js_assign_m:    db "assign", 0
str_js_back:        db "back", 0
str_js_forward:     db "forward", 0
str_js_useragent:   db "userAgent", 0
str_js_ua_val:      db "HackOS-Navigator/95", 0
str_js_platform:    db "platform", 0
str_js_plat_val:    db "HackOS-x86", 0
str_js_getitem:     db "getItem", 0
str_js_setitem:     db "setItem", 0
str_js_remitem:     db "removeItem", 0
str_js_dt_yr:       db "getFullYear", 0
str_js_dt_mo:       db "getMonth", 0
str_js_dt_day:      db "getDate", 0
str_js_dt_hr:       db "getHours", 0
str_js_dt_min:      db "getMinutes", 0
str_js_dt_sec:      db "getSeconds", 0
str_js_dt_time:     db "getTime", 0
str_js_style:       db "style", 0
str_js_style_eq:    db ' style="', 0
str_js_cl_add:      db "add", 0
str_js_cl_rem:      db "remove", 0
str_js_cl_tog:      db "toggle", 0
str_js_getattr:     db "getAttribute", 0
str_js_setattr:     db "setAttribute", 0
str_js_appendchild: db "appendChild", 0
str_js_remove:      db "remove", 0
str_js_dom_id:      db "id", 0
str_js_tagname:     db "tagName", 0
str_js_classname:   db "className", 0
str_js_innerhtml:   db "innerHTML", 0
str_js_textcontent: db "textContent", 0
str_js_innertext:   db "innerText", 0
str_js_value:       db "value", 0
str_js_checked:     db "checked", 0
str_js_div:         db "div", 0
str_js_onclick:     db "onclick", 0
str_js_onchange:    db "onchange", 0
str_js_ev_click:    db "click", 0
str_js_ev_chg:      db "change", 0
str_js_ev_sub:      db "submit", 0
str_js_ev_load:     db "load", 0
str_js_ev_dcl:      db "DOMContentLoaded", 0
str_js_type_json:   db "application/json", 0
str_js_alert_pfx:   db "[alert] ", 0

; Self-test vectors
str_jst_0:          db "(2+3)*4+1.5", 0
str_jsr_0:          db "21.5", 0
str_jst_1:          db "var a=5;let b=3;const c=2;a++;a+b+c", 0
str_jsr_1:          db "11", 0
str_jst_2:          db "'hi'+' '+'js'.toUpperCase()", 0
str_jsr_2:          db "hi JS", 0
str_jst_3:          db "var x=2,r=0;switch(x){case 1:r=10;break;case 2:r=42;break;default:r=9;}r", 0
str_jsr_3:          db "42", 0
str_jst_4:          db "function fib(n){return n<2?n:fib(n-1)+fib(n-2);}fib(10)", 0
str_jsr_4:          db "55", 0
str_jst_5:          db "[1,2,3,4].map(x=>x*x).filter(x=>x>3).reduce((a,b)=>a+b,0)", 0
str_jsr_5:          db "29", 0
str_jst_6:          db "var o={a:1,b:2},s=0;for(var k in o)s+=o[k];s+Object.keys(o).length", 0
str_jsr_6:          db "5", 0
str_jst_7:          db "Math.sqrt(144)+Math.floor(2.9)+Math.abs(-5)", 0
str_jsr_7:          db "19", 0
str_jst_8:          db "JSON.stringify(JSON.parse('[1,2,3]'))", 0
str_jsr_8:          db "[1,2,3]", 0
str_jst_9:          db "var r='';try{throw 'boom';}catch(e){r=e;}r", 0
str_jsr_9:          db "boom", 0
str_jst_10:         db "(typeof 5)+':'+(1===1)+':'+(null??7)", 0
str_jsr_10:         db "number:true:7", 0
str_jst_11_html:    db '<div id="t">old</div>', 0
str_jst_11:         db "document.getElementById('t').innerHTML='new';document.getElementById('t').innerHTML", 0
str_jsr_11:         db "new", 0
