; ============================================================================
; HackOS 95 - Handcrafted Cyberpunk Windows 95 Icon Set (v0.11)
; ============================================================================
; 1. draw_desktop_icon_art (EAX=x, EBX=y, ECX=icon_id 0..8) -> 32x32
; 2. draw_mini_icon        (EAX=x, EBX=y, ECX=icon_id 0..14) -> 14x14
; 3. draw_tray_wifi_icon   (EAX=x, EBX=y) -> 14x14
; 4. draw_tray_pen_icon    (EAX=x, EBX=y) -> 14x14
; 5. draw_tray_speaker_icon(EAX=x, EBX=y) -> 14x14
; ============================================================================

; ----------------------------------------------------------------------------
; draw_desktop_icon_art: EAX=x, EBX=y, ECX=icon_id (0..8)
;   0 = My X41T (Diagnostics)
;   1 = Cyber Web (Browser)
;   2 = Gemini AI
;   3 = Terminal
;   4 = HackFS (File Manager)
;   5 = Calendar (shows live RTC day!)
;   6 = Notepad
;   7 = Paintbrush
;   8 = Display Properties
; ----------------------------------------------------------------------------
draw_desktop_icon_art:
    pushad
    cmp ecx, 0
    je .d_x41t
    cmp ecx, 1
    je .d_web
    cmp ecx, 2
    je .d_gemini
    cmp ecx, 3
    je .d_term
    cmp ecx, 4
    je .d_files
    cmp ecx, 5
    je .d_cal
    cmp ecx, 6
    je .d_note
    cmp ecx, 7
    je .d_paint
    cmp ecx, 8
    je .d_display
    cmp ecx, 9
    je .d_greenhouse
    cmp ecx, 10
    je .d_perf
    cmp ecx, 11
    je .d_media
    cmp ecx, 12
    je .d_doom
    popad
    ret

; --- 12: HackDOOM (crimson/orange marine helmet + visor) ---
.d_doom:
    add eax, 4
    add ebx, 2
    mov ecx, 24
    mov edx, 26
    mov esi, 0x00881414
    call gfx_fill_rect
    mov esi, 0x00FF5020
    call gfx_rect_outline
    add eax, 4
    add ebx, 6
    mov ecx, 16
    mov edx, 8
    mov esi, 0x00FFC020
    call gfx_fill_rect
    add eax, 2
    add ebx, 12
    mov ecx, 12
    mov edx, 4
    mov esi, 0x00281010
    call gfx_fill_rect
    popad
    ret

; --- 0: My X41T (cyber-slate CRT/tablet) ---
.d_x41t:
    ; Outer monitor bezel
    mov [ico_x], eax
    mov [ico_y], ebx
    add eax, 2
    add ebx, 2
    mov ecx, 28
    mov edx, 22
    mov esi, 0x00263A4E
    call gfx_fill_rect
    mov edi, 0
    call gfx_bevel_95
    ; Dark glowing CRT screen
    add eax, 3
    add ebx, 3
    mov ecx, 22
    mov edx, 15
    mov esi, 0x00041422
    call gfx_fill_rect
    mov esi, 0x0000A8C0
    call gfx_rect_outline
    ; Tiny horizon bars inside screen
    add eax, 2
    add ebx, 8
    mov ecx, 18
    mov esi, 0x0000F0FF
    call gfx_hline
    add ebx, 3
    mov esi, 0x00FF2090
    call gfx_hline
    ; Power LED
    mov eax, [ico_x]
    add eax, 24
    mov ebx, [ico_y]
    add ebx, 21
    mov ecx, 3
    mov edx, 2
    mov esi, 0x0040F090
    call gfx_fill_rect
    ; Neck + beveled base stand
    mov eax, [ico_x]
    add eax, 11
    mov ebx, [ico_y]
    add ebx, 24
    mov ecx, 10
    mov edx, 3
    mov esi, 0x001B2A3A
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 6
    mov ebx, [ico_y]
    add ebx, 27
    mov ecx, 20
    mov edx, 4
    mov esi, 0x002E445C
    call gfx_fill_rect
    mov edi, 0
    call gfx_bevel_95
    popad
    ret

; --- 1: Cyber Web (globe + neon meridian + magenta orbital ring) ---
.d_web:
    mov [ico_x], eax
    mov [ico_y], ebx
    ; Octagonal deep navy globe
    add eax, 7
    add ebx, 3
    mov ecx, 18
    mov edx, 26
    mov esi, 0x00061C38
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 4
    mov ebx, [ico_y]
    add ebx, 6
    mov ecx, 24
    mov edx, 20
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 3
    mov ebx, [ico_y]
    add ebx, 9
    mov ecx, 26
    mov edx, 14
    call gfx_fill_rect
    ; Outer neon cyan border approximation
    mov eax, [ico_x]
    add eax, 8
    mov ebx, [ico_y]
    add ebx, 3
    mov ecx, 16
    mov esi, 0x0000F0FF
    call gfx_hline
    add ebx, 25
    call gfx_hline
    mov eax, [ico_x]
    add eax, 3
    mov ebx, [ico_y]
    add ebx, 9
    mov edx, 14
    call gfx_vline
    add eax, 25
    call gfx_vline
    ; Cyan latitude & longitude grid lines
    mov eax, [ico_x]
    add eax, 5
    mov ebx, [ico_y]
    add ebx, 12
    mov ecx, 22
    mov esi, 0x0000A8CC
    call gfx_hline
    add ebx, 7
    call gfx_hline
    mov eax, [ico_x]
    add eax, 16
    mov ebx, [ico_y]
    add ebx, 4
    mov edx, 24
    call gfx_vline
    mov eax, [ico_x]
    add eax, 10
    mov ebx, [ico_y]
    add ebx, 6
    mov edx, 20
    call gfx_vline
    mov eax, [ico_x]
    add eax, 22
    call gfx_vline
    ; Hot magenta diagonal orbital ring
    mov eax, [ico_x]
    add eax, 2
    mov ebx, [ico_y]
    add ebx, 25
    mov ecx, [ico_x]
    add ecx, 29
    mov edx, [ico_y]
    add edx, 7
    mov esi, 0x00FF2090
    call gfx_draw_line
    inc ebx
    inc edx
    call gfx_draw_line
    ; Spark node on orbit
    mov eax, [ico_x]
    add eax, 26
    mov ebx, [ico_y]
    add ebx, 7
    mov ecx, 3
    mov edx, 3
    mov esi, 0x00FFFFFF
    call gfx_fill_rect
    popad
    ret

; --- 2: Gemini AI (glowing cyan diamond + magenta inner star) ---
.d_gemini:
    mov [ico_x], eax
    mov [ico_y], ebx
    ; Dark beveled core tile
    add eax, 2
    add ebx, 2
    mov ecx, 28
    mov edx, 28
    mov esi, 0x000A1024
    call gfx_fill_rect
    mov edi, 0
    call gfx_bevel_95
    ; Outer neon cyan diamond
    mov eax, [ico_x]
    add eax, 16
    mov ebx, [ico_y]
    add ebx, 5
    mov ecx, [ico_x]
    add ecx, 27
    mov edx, [ico_y]
    add edx, 16
    mov esi, 0x0000F0FF
    call gfx_draw_line
    mov eax, [ico_x]
    add eax, 27
    mov ebx, [ico_y]
    add ebx, 16
    mov ecx, [ico_x]
    add ecx, 16
    mov edx, [ico_y]
    add edx, 27
    call gfx_draw_line
    mov eax, [ico_x]
    add eax, 16
    mov ebx, [ico_y]
    add ebx, 27
    mov ecx, [ico_x]
    add ecx, 5
    mov edx, [ico_y]
    add edx, 16
    call gfx_draw_line
    mov eax, [ico_x]
    add eax, 5
    mov ebx, [ico_y]
    add ebx, 16
    mov ecx, [ico_x]
    add ecx, 16
    mov edx, [ico_y]
    add edx, 5
    call gfx_draw_line
    ; Inner magenta neural cross + glow core
    mov eax, [ico_x]
    add eax, 15
    mov ebx, [ico_y]
    add ebx, 7
    mov ecx, 2
    mov edx, 18
    mov esi, 0x00FF2090
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 7
    mov ebx, [ico_y]
    add ebx, 15
    mov ecx, 18
    mov edx, 2
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 12
    mov ebx, [ico_y]
    add ebx, 12
    mov ecx, 8
    mov edx, 8
    mov esi, 0x00FF60B8
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 14
    mov ebx, [ico_y]
    add ebx, 14
    mov ecx, 4
    mov edx, 4
    mov esi, 0x00FFFFFF
    call gfx_fill_rect
    ; Spark corner pixels
    mov eax, [ico_x]
    add eax, 7
    mov ebx, [ico_y]
    add ebx, 7
    mov ecx, 2
    mov edx, 2
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 23
    mov ebx, [ico_y]
    add ebx, 23
    call gfx_fill_rect
    popad
    ret

; --- 3: Terminal (dark-steel CRT + bright emerald >_ prompt) ---
.d_term:
    mov [ico_x], eax
    mov [ico_y], ebx
    add eax, 2
    add ebx, 4
    mov ecx, 28
    mov edx, 24
    mov esi, 0x001D2D3E
    call gfx_fill_rect
    mov edi, 0
    call gfx_bevel_95
    add eax, 3
    add ebx, 3
    mov ecx, 22
    mov edx, 18
    mov esi, 0x00040E0C
    call gfx_fill_rect
    mov esi, 0x00288868
    call gfx_rect_outline
    ; Emerald >_ glyph
    add eax, 3
    add ebx, 1
    mov cl, '>'
    mov esi, 0x0040F090
    call gfx_draw_char
    add eax, 8
    mov cl, '_'
    call gfx_draw_char
    popad
    ret

; --- 4: HackFS (golden-amber Win95 3D folder + cyan data stripe) ---
.d_files:
    mov [ico_x], eax
    mov [ico_y], ebx
    ; Folder top tab
    add eax, 3
    add ebx, 6
    mov ecx, 12
    mov edx, 5
    mov esi, 0x00D89800
    call gfx_fill_rect
    mov edi, 0
    call gfx_bevel_95
    ; Folder main body
    mov eax, [ico_x]
    add eax, 3
    mov ebx, [ico_y]
    add ebx, 10
    mov ecx, 26
    mov edx, 18
    mov esi, 0x00F4C028
    call gfx_fill_rect
    mov esi, 0x00402A00
    call gfx_rect_outline
    ; Raised highlight across front flap
    add eax, 1
    add ebx, 1
    mov ecx, 24
    mov esi, 0x00FFF098
    call gfx_hline
    ; Neon cyan data-bus accent stripe
    add ebx, 12
    mov ecx, 24
    mov edx, 2
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    popad
    ret

; --- 5: Calendar (live 2-digit RTC day!) ---
.d_cal:
    mov [ico_x], eax
    mov [ico_y], ebx
    add eax, 3
    add ebx, 4
    mov ecx, 26
    mov edx, 25
    mov esi, 0x00EEF6FF
    call gfx_fill_rect
    mov esi, 0x00102030
    call gfx_rect_outline
    ; Hot magenta header bar
    inc eax
    inc ebx
    mov ecx, 24
    mov edx, 7
    mov esi, 0x00FF2090
    call gfx_fill_rect
    ; Twin silver binding rings
    mov eax, [ico_x]
    add eax, 8
    mov ebx, [ico_y]
    add ebx, 2
    mov ecx, 3
    mov edx, 5
    mov esi, 0x00C8D8E8
    call gfx_fill_rect
    add eax, 13
    call gfx_fill_rect
    ; Live RTC day (2 digits)
    mov al, [rtc_day]
    mov edi, ico_num_buf
    call fmt_dec2
    mov eax, [ico_x]
    add eax, 8
    mov ebx, [ico_y]
    add ebx, 12
    mov esi, ico_num_buf
    mov edi, 0x00081828
    call gfx_draw_string_bold
    popad
    ret

; --- 6: Notepad (lined pad + cobalt header + diagonal stylus) ---
.d_note:
    mov [ico_x], eax
    mov [ico_y], ebx
    add eax, 5
    add ebx, 3
    mov ecx, 22
    mov edx, 26
    mov esi, 0x00E8F2FA
    call gfx_fill_rect
    mov esi, 0x00102030
    call gfx_rect_outline
    ; Cobalt header bar
    inc eax
    inc ebx
    mov ecx, 20
    mov edx, 6
    mov esi, 0x000068B8
    call gfx_fill_rect
    ; Ruled lines
    add eax, 3
    add ebx, 9
    mov ecx, 14
    mov esi, 0x006080A0
    call gfx_hline
    add ebx, 4
    call gfx_hline
    add ebx, 4
    call gfx_hline
    add ebx, 4
    mov ecx, 10
    call gfx_hline
    ; Diagonal yellow/cyan stylus
    mov eax, [ico_x]
    add eax, 17
    mov ebx, [ico_y]
    add ebx, 24
    mov ecx, [ico_x]
    add ecx, 29
    mov edx, [ico_y]
    add edx, 10
    mov esi, 0x00FFB800
    call gfx_draw_line
    inc eax
    inc ecx
    mov esi, 0x0000F0FF
    call gfx_draw_line
    popad
    ret

; --- 7: Paintbrush (palette board with neon color wells + brush) ---
.d_paint:
    mov [ico_x], eax
    mov [ico_y], ebx
    add eax, 3
    add ebx, 5
    mov ecx, 26
    mov edx, 22
    mov esi, 0x00D8C8B0
    call gfx_fill_rect
    mov edi, 0
    call gfx_bevel_95
    ; Vivid paint wells
    mov eax, [ico_x]
    add eax, 6
    mov ebx, [ico_y]
    add ebx, 9
    mov ecx, 6
    mov edx, 6
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    add eax, 8
    mov esi, 0x00FF2090
    call gfx_fill_rect
    add eax, 8
    mov esi, 0x0040F090
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 8
    mov ebx, [ico_y]
    add ebx, 17
    mov esi, 0x00FFB800
    call gfx_fill_rect
    add eax, 9
    mov esi, 0x003080FF
    call gfx_fill_rect
    ; Brush handle
    mov eax, [ico_x]
    add eax, 18
    mov ebx, [ico_y]
    add ebx, 26
    mov ecx, [ico_x]
    add ecx, 29
    mov edx, [ico_y]
    add edx, 3
    mov esi, 0x00704020
    call gfx_draw_line
    inc eax
    inc ecx
    mov esi, 0x00A06030
    call gfx_draw_line
    popad
    ret

; --- 8: Display Properties (mini Win95 monitor + cyan-magenta gradient) ---
.d_display:
    mov [ico_x], eax
    mov [ico_y], ebx
    add eax, 2
    add ebx, 3
    mov ecx, 28
    mov edx, 22
    mov esi, 0x0024364A
    call gfx_fill_rect
    mov edi, 0
    call gfx_bevel_95
    ; Gradient screen
    add eax, 3
    add ebx, 3
    mov ecx, 22
    mov edx, 13
    mov esi, 0x0000F0FF
    mov edi, 0x00FF2090
    call gfx_hgradient_rect
    ; Mini taskbar inside screen
    add ebx, 13
    mov edx, 3
    mov esi, 0x001B2A3A
    call gfx_fill_rect
    ; Stand
    mov eax, [ico_x]
    add eax, 8
    mov ebx, [ico_y]
    add ebx, 26
    mov ecx, 16
    mov edx, 4
    mov esi, 0x002E445C
    call gfx_fill_rect
    mov edi, 0
    call gfx_bevel_95
    popad
    ret

; --- 9: Greenhouse Smart Hub (peaked glasshouse + emerald sprout) ---
.d_greenhouse:
    mov [ico_x], eax
    mov [ico_y], ebx
    ; Glasshouse body
    add eax, 4
    add ebx, 13
    mov ecx, 24
    mov edx, 16
    mov esi, 0x00071B14
    call gfx_fill_rect
    mov esi, 0x0022C55E
    call gfx_rect_outline
    ; Horizontal mullion
    add ebx, 8
    mov esi, 0x00186B3A
    call gfx_hline
    ; Peaked roof fill & ridge lines
    mov eax, [ico_x]
    add eax, 8
    mov ebx, [ico_y]
    add ebx, 9
    mov ecx, 16
    mov edx, 4
    mov esi, 0x000B2A1E
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 2
    mov ebx, [ico_y]
    add ebx, 13
    mov ecx, [ico_x]
    add ecx, 16
    mov edx, [ico_y]
    add edx, 3
    mov esi, 0x004ADE80
    call gfx_draw_line
    mov eax, [ico_x]
    add eax, 16
    mov ebx, [ico_y]
    add ebx, 3
    mov ecx, [ico_x]
    add ecx, 30
    mov edx, [ico_y]
    add edx, 13
    mov esi, 0x004ADE80
    call gfx_draw_line
    ; Bright central sprout stem & leaves
    mov eax, [ico_x]
    add eax, 15
    mov ebx, [ico_y]
    add ebx, 16
    mov ecx, 2
    mov edx, 11
    mov esi, 0x004ADE80
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 10
    mov ebx, [ico_y]
    add ebx, 17
    mov ecx, 5
    mov edx, 3
    mov esi, 0x0022C55E
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 17
    mov ebx, [ico_y]
    add ebx, 15
    mov ecx, 5
    mov edx, 3
    mov esi, 0x004ADE80
    call gfx_fill_rect
    popad
    ret

; --- 10: Performance Monitor (dark CRT gauge + neon oscilloscope waveform) ---
.d_perf:
    mov [ico_x], eax
    mov [ico_y], ebx
    add eax, 2
    add ebx, 4
    mov ecx, 28
    mov edx, 24
    mov esi, 0x001B2A3A
    call gfx_fill_rect
    mov edi, 0
    call gfx_bevel_95
    add eax, 3
    add ebx, 3
    mov ecx, 22
    mov edx, 18
    mov esi, 0x0004121E
    call gfx_fill_rect
    mov esi, 0x0000A8C0
    call gfx_rect_outline
    ; Horizontal gridline
    add ebx, 9
    mov esi, 0x0010384C
    call gfx_hline
    ; Neon spike bars
    mov eax, [ico_x]
    add eax, 7
    mov ebx, [ico_y]
    add ebx, 17
    mov ecx, 2
    mov edx, 6
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    add eax, 4
    sub ebx, 6
    mov edx, 12
    mov esi, 0x0040F090
    call gfx_fill_rect
    add eax, 4
    add ebx, 3
    mov edx, 9
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    add eax, 4
    sub ebx, 5
    mov edx, 14
    mov esi, 0x00FF2090
    call gfx_fill_rect
    add eax, 4
    add ebx, 7
    mov edx, 7
    mov esi, 0x0040F090
    call gfx_fill_rect
    popad
    ret

; --- 11: Media Player 95 (neon speaker + play triangle) ---
.d_media:
    mov [ico_x], eax
    mov [ico_y], ebx
    add eax, 2
    add ebx, 3
    mov ecx, 28
    mov edx, 26
    mov esi, 0x001B1632
    call gfx_fill_rect
    mov edi, 0
    call gfx_bevel_95
    add eax, 3
    add ebx, 3
    mov ecx, 22
    mov edx, 20
    mov esi, 0x00090616
    call gfx_fill_rect
    mov esi, 0x00FF2090
    call gfx_rect_outline
    ; Glowing cyan play triangle
    mov eax, [ico_x]
    add eax, 12
    mov ebx, [ico_y]
    add ebx, 10
    mov ecx, 2
    mov edx, 12
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    add eax, 2
    add ebx, 2
    mov edx, 8
    call gfx_fill_rect
    add eax, 2
    add ebx, 2
    mov edx, 4
    call gfx_fill_rect
    add eax, 2
    add ebx, 1
    mov edx, 2
    call gfx_fill_rect
    popad
    ret

; ----------------------------------------------------------------------------
; draw_mini_icon: EAX=x, EBX=y, ECX=icon_id (0..15) -> 14x14 crisp icon
;   0=AppHub, 1=Cal, 2=Diag, 3=Note, 4=Paint, 5=Term, 6=Web, 7=Files, 8=Gemini
;   9=Cyber-95 4-Pane Start Flag
;   10=Show Desktop
;   11=Settings/Display
;   12=Run...
;   13=Shut Down/Power
;   14=About/Info
; ----------------------------------------------------------------------------
draw_mini_icon:
    pushad
    mov [ico_x], eax
    mov [ico_y], ebx
    cmp ecx, 0
    je .m_hub
    cmp ecx, 18
    je .m_doom
    cmp ecx, 1
    je .m_cal
    cmp ecx, 2
    je .m_diag
    cmp ecx, 3
    je .m_note
    cmp ecx, 4
    je .m_paint
    cmp ecx, 5
    je .m_term
    cmp ecx, 6
    je .m_web
    cmp ecx, 7
    je .m_files
    cmp ecx, 8
    je .m_gemini
    cmp ecx, 9
    je .m_flag95
    cmp ecx, 10
    je .m_showdesk
    cmp ecx, 11
    je .m_settings
    cmp ecx, 12
    je .m_run
    cmp ecx, 13
    je .m_power
    cmp ecx, 14
    je .m_about
    cmp ecx, 15
    je .m_greenhouse
    cmp ecx, 16
    je .m_perf
    cmp ecx, 17
    je .m_media
    cmp ecx, 19
    je .m_pkg
    popad
    ret

.m_pkg:
    add eax, 1
    add ebx, 2
    mov ecx, 12
    mov edx, 10
    mov esi, 0x001E4A5C
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    call gfx_rect_outline
    add ebx, 4
    mov esi, 0x00FFB800
    call gfx_hline
    add eax, 5
    sub ebx, 4
    mov edx, 10
    call gfx_vline
    popad
    ret

.m_doom:
    add eax, 2
    add ebx, 1
    mov ecx, 10
    mov edx, 11
    mov esi, 0x00901818
    call gfx_fill_rect
    mov esi, 0x00FF5020
    call gfx_rect_outline
    add eax, 2
    add ebx, 3
    mov ecx, 6
    mov edx, 3
    mov esi, 0x00FFC020
    call gfx_fill_rect
    popad
    ret

.m_hub:
    add eax, 1
    add ebx, 1
    mov ecx, 5
    mov edx, 5
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    add eax, 7
    mov esi, 0x00FF2090
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 1
    add ebx, 7
    mov esi, 0x0040F090
    call gfx_fill_rect
    add eax, 7
    mov esi, 0x00FFB800
    call gfx_fill_rect
    popad
    ret

.m_cal:
    add eax, 1
    add ebx, 1
    mov ecx, 12
    mov edx, 12
    mov esi, 0x00E8F2FA
    call gfx_fill_rect
    mov esi, 0x00102030
    call gfx_rect_outline
    mov edx, 4
    mov esi, 0x00FF2090
    call gfx_fill_rect
    add eax, 3
    add ebx, 6
    mov ecx, 2
    mov edx, 2
    mov esi, 0x00103050
    call gfx_fill_rect
    add eax, 4
    call gfx_fill_rect
    popad
    ret

.m_diag:
    add eax, 1
    add ebx, 2
    mov ecx, 12
    mov edx, 10
    mov esi, 0x00041422
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    call gfx_rect_outline
    add eax, 2
    add ebx, 4
    mov ecx, 8
    mov esi, 0x0040F090
    call gfx_hline
    add ebx, 2
    mov esi, 0x00FF2090
    call gfx_hline
    popad
    ret

.m_note:
    add eax, 2
    add ebx, 1
    mov ecx, 10
    mov edx, 12
    mov esi, 0x00E8F2FA
    call gfx_fill_rect
    mov esi, 0x00102030
    call gfx_rect_outline
    mov edx, 3
    mov esi, 0x000068B8
    call gfx_fill_rect
    add eax, 2
    add ebx, 5
    mov ecx, 6
    mov esi, 0x00507090
    call gfx_hline
    add ebx, 3
    call gfx_hline
    popad
    ret

.m_paint:
    add eax, 1
    add ebx, 2
    mov ecx, 12
    mov edx, 10
    mov esi, 0x00D8C8B0
    call gfx_fill_rect
    mov esi, 0x00202020
    call gfx_rect_outline
    add eax, 2
    add ebx, 2
    mov ecx, 3
    mov edx, 3
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    add eax, 5
    mov esi, 0x00FF2090
    call gfx_fill_rect
    add ebx, 4
    mov esi, 0x0040F090
    call gfx_fill_rect
    popad
    ret

.m_term:
    add eax, 1
    add ebx, 2
    mov ecx, 12
    mov edx, 10
    mov esi, 0x00040E0C
    call gfx_fill_rect
    mov esi, 0x0040F090
    call gfx_rect_outline
    add eax, 3
    add ebx, 4
    mov ecx, 2
    mov edx, 2
    call gfx_fill_rect
    add eax, 3
    add ebx, 3
    mov ecx, 4
    mov edx, 1
    call gfx_fill_rect
    popad
    ret

.m_web:
    add eax, 2
    add ebx, 2
    mov ecx, 10
    mov edx, 10
    mov esi, 0x00082850
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    call gfx_rect_outline
    add ebx, 5
    mov ecx, 10
    call gfx_hline
    mov eax, [ico_x]
    add eax, 7
    mov ebx, [ico_y]
    add ebx, 2
    mov edx, 10
    call gfx_vline
    ; Magenta diagonal orbit
    mov eax, [ico_x]
    add eax, 1
    mov ebx, [ico_y]
    add ebx, 11
    mov ecx, [ico_x]
    add ecx, 12
    mov edx, [ico_y]
    add edx, 2
    mov esi, 0x00FF2090
    call gfx_draw_line
    popad
    ret

.m_files:
    add eax, 1
    add ebx, 2
    mov ecx, 6
    mov edx, 3
    mov esi, 0x00D89800
    call gfx_fill_rect
    add ebx, 2
    mov ecx, 12
    mov edx, 8
    mov esi, 0x00F4C028
    call gfx_fill_rect
    mov esi, 0x00402800
    call gfx_rect_outline
    add eax, 1
    add ebx, 5
    mov ecx, 10
    mov esi, 0x0000F0FF
    call gfx_hline
    popad
    ret

.m_gemini:
    add eax, 1
    add ebx, 1
    mov ecx, 12
    mov edx, 12
    mov esi, 0x000A1024
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    call gfx_rect_outline
    ; Inner magenta neural star
    add eax, 5
    add ebx, 2
    mov ecx, 2
    mov edx, 8
    mov esi, 0x00FF2090
    call gfx_fill_rect
    mov eax, [ico_x]
    add eax, 3
    mov ebx, [ico_y]
    add ebx, 6
    mov ecx, 8
    mov edx, 2
    call gfx_fill_rect
    add eax, 3
    dec ebx
    mov ecx, 2
    mov edx, 4
    mov esi, 0x00FFFFFF
    call gfx_fill_rect
    popad
    ret

; --- 9: Cyber-95 4-Pane Start Flag ---
.m_flag95:
    ; Dark border backing behind 4 crisp panes
    add eax, 1
    add ebx, 1
    mov ecx, 12
    mov edx, 12
    mov esi, 0x00050A10
    call gfx_fill_rect
    ; TL: Neon Cyan
    add eax, 1
    add ebx, 1
    mov ecx, 4
    mov edx, 4
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    ; TR: Hot Magenta
    add eax, 6
    mov esi, 0x00FF2090
    call gfx_fill_rect
    ; BL: Emerald
    mov eax, [ico_x]
    add eax, 2
    add ebx, 6
    mov esi, 0x0040F090
    call gfx_fill_rect
    ; BR: Amber
    add eax, 6
    mov esi, 0x00FFB800
    call gfx_fill_rect
    popad
    ret

; --- 10: Show Desktop ---
.m_showdesk:
    add eax, 1
    add ebx, 2
    mov ecx, 12
    mov edx, 10
    mov esi, 0x000E2838
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    call gfx_rect_outline
    add ebx, 8
    mov ecx, 12
    mov edx, 2
    mov esi, 0x00FF2090
    call gfx_fill_rect
    popad
    ret

; --- 11: Settings / Display ---
.m_settings:
    add eax, 1
    add ebx, 1
    mov ecx, 12
    mov edx, 9
    mov esi, 0x0024364A
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    mov edx, 5
    add eax, 2
    add ebx, 2
    mov ecx, 8
    mov edi, 0x00FF2090
    call gfx_hgradient_rect
    mov eax, [ico_x]
    add eax, 4
    mov ebx, [ico_y]
    add ebx, 11
    mov ecx, 6
    mov edx, 2
    mov esi, 0x006080A0
    call gfx_fill_rect
    popad
    ret

; --- 12: Run... ---
.m_run:
    add eax, 1
    add ebx, 2
    mov ecx, 12
    mov edx, 10
    mov esi, 0x000A1A2A
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    call gfx_rect_outline
    add eax, 1
    add ebx, 1
    mov ecx, 10
    mov edx, 2
    mov esi, 0x000080C0
    call gfx_fill_rect
    add eax, 2
    add ebx, 4
    mov ecx, 6
    mov edx, 2
    mov esi, 0x0040F090
    call gfx_fill_rect
    popad
    ret

; --- 13: Shut Down / Power ---
.m_power:
    add eax, 2
    add ebx, 2
    mov ecx, 10
    mov edx, 10
    mov esi, 0x002A0818
    call gfx_fill_rect
    mov esi, 0x00FF2070
    call gfx_rect_outline
    add eax, 4
    add ebx, 2
    mov ecx, 2
    mov edx, 5
    mov esi, 0x00FF60A0
    call gfx_fill_rect
    popad
    ret

; --- 14: About / Info ---
.m_about:
    add eax, 2
    add ebx, 2
    mov ecx, 10
    mov edx, 10
    mov esi, 0x00003464
    call gfx_fill_rect
    mov esi, 0x0000F0FF
    call gfx_rect_outline
    add eax, 4
    add ebx, 2
    mov ecx, 2
    mov edx, 2
    mov esi, 0x00FFFFFF
    call gfx_fill_rect
    add ebx, 3
    mov edx, 4
    call gfx_fill_rect
    popad
    ret

; --- 15: Greenhouse Smart Hub ---
.m_greenhouse:
    add eax, 2
    add ebx, 5
    mov ecx, 10
    mov edx, 7
    mov esi, 0x00071B14
    call gfx_fill_rect
    mov esi, 0x0022C55E
    call gfx_rect_outline
    ; Peaked roof
    mov eax, [ico_x]
    add eax, 1
    mov ebx, [ico_y]
    add ebx, 5
    mov ecx, [ico_x]
    add ecx, 7
    mov edx, [ico_y]
    add edx, 1
    mov esi, 0x004ADE80
    call gfx_draw_line
    mov eax, [ico_x]
    add eax, 7
    mov ebx, [ico_y]
    add ebx, 1
    mov ecx, [ico_x]
    add ecx, 13
    mov edx, [ico_y]
    add edx, 5
    call gfx_draw_line
    ; Sprout inside
    mov eax, [ico_x]
    add eax, 6
    mov ebx, [ico_y]
    add ebx, 6
    mov ecx, 2
    mov edx, 5
    mov esi, 0x004ADE80
    call gfx_fill_rect
    popad
    ret

; --- 16: Performance Monitor (14x14 mini bar meter) ---
.m_perf:
    add eax, 1
    add ebx, 1
    mov ecx, 12
    mov edx, 12
    mov esi, 0x0004121E
    call gfx_fill_rect
    mov esi, 0x0000A8C0
    call gfx_rect_outline
    mov eax, [ico_x]
    add eax, 3
    mov ebx, [ico_y]
    add ebx, 7
    mov ecx, 2
    mov edx, 4
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    add eax, 3
    sub ebx, 4
    mov edx, 8
    mov esi, 0x0040F090
    call gfx_fill_rect
    add eax, 3
    add ebx, 2
    mov edx, 6
    mov esi, 0x00FF2090
    call gfx_fill_rect
    popad
    ret

; --- 17: Media Player 95 (14x14 mini play badge) ---
.m_media:
    add eax, 1
    add ebx, 1
    mov ecx, 12
    mov edx, 12
    mov esi, 0x00160A24
    call gfx_fill_rect
    mov esi, 0x00FF2090
    call gfx_rect_outline
    mov eax, [ico_x]
    add eax, 5
    mov ebx, [ico_y]
    add ebx, 4
    mov ecx, 2
    mov edx, 6
    mov esi, 0x0000F0FF
    call gfx_fill_rect
    add eax, 2
    add ebx, 1
    mov edx, 4
    call gfx_fill_rect
    add eax, 2
    add ebx, 1
    mov edx, 2
    call gfx_fill_rect
    popad
    ret

; ----------------------------------------------------------------------------
; System Tray 14x14 Status Icons
; ----------------------------------------------------------------------------
draw_tray_wifi_icon:
    pushad
    mov esi, 0x00FFB800                 ; amber = disconnected
    cmp byte [wifi_connected], 1
    je .wf_on
    cmp byte [nic_present], 1
    jne .wf_bars
.wf_on:
    mov esi, 0x0040F090                 ; emerald = online
.wf_bars:
    ; 4 ascending bars
    add eax, 1
    add ebx, 9
    mov ecx, 2
    mov edx, 3
    call gfx_fill_rect
    add eax, 3
    sub ebx, 2
    add edx, 2
    call gfx_fill_rect
    add eax, 3
    sub ebx, 2
    add edx, 2
    call gfx_fill_rect
    add eax, 3
    sub ebx, 2
    add edx, 2
    call gfx_fill_rect
    popad
    ret

draw_tray_pen_icon:
    pushad
    mov esi, 0x00506880                 ; muted steel = absent
    cmp byte [wacom_found], 1
    jne .pn_d
    mov esi, 0x0000F0FF                 ; glowing cyan = detected
.pn_d:
    mov ecx, eax
    add ecx, 11
    mov edx, ebx
    add edx, 2
    add ebx, 11
    add eax, 2
    call gfx_draw_line
    inc eax
    inc ecx
    call gfx_draw_line
    popad
    ret

draw_tray_speaker_icon:
    pushad
    mov esi, [thm_btn_fg]
    add eax, 2
    add ebx, 5
    mov ecx, 3
    mov edx, 4
    call gfx_fill_rect
    add eax, 3
    sub ebx, 2
    mov ecx, 2
    mov edx, 8
    call gfx_fill_rect
    ; Sound waves
    add eax, 4
    add ebx, 2
    mov ecx, 1
    mov edx, 4
    mov esi, [thm_accent]
    call gfx_fill_rect
    add eax, 2
    sub ebx, 1
    mov edx, 6
    call gfx_fill_rect
    popad
    ret

ico_x:       dd 0
ico_y:       dd 0
ico_num_buf: times 8 db 0
