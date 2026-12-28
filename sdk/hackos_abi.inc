; ============================================================================
; HackOS 95 - HackABI v2 NASM SDK Include
; Byte-identical offsets matching sdk/hackos_abi.h
; ============================================================================

HABI_MAGIC              equ 0x49424148  ; "HABI"
HABI_VERSION            equ 2
HABI_COUNT              equ 60

; Mouse/button flags passed in on_click(..., buttons)
BTN_LEFT                equ 1
BTN_RIGHT               equ 2
BTN_DRAG                equ 4
BTN_UP                  equ 8
BTN_MOVE                equ 16

; Cursor IDs for ABI_UI_SET_CURSOR
CURSOR_ARROW            equ 0
CURSOR_HAND             equ 1
CURSOR_IBEAM            equ 2
CURSOR_WAIT             equ 3

; HackABI table header + function pointer offsets
ABI_MAGIC               equ 0x00
ABI_VER                 equ 0x04
ABI_CNT                 equ 0x06
ABI_TICKS_MS            equ (8 + 0 * 4)
ABI_UPTIME_SEC          equ (8 + 1 * 4)
ABI_RTC_GET             equ (8 + 2 * 4)
ABI_SLEEP_MS            equ (8 + 3 * 4)
ABI_THEME_COLOR         equ (8 + 4 * 4)
ABI_SCREEN_INFO         equ (8 + 5 * 4)
ABI_REQUEST_REDRAW      equ (8 + 6 * 4)
ABI_SYS_INFO            equ (8 + 7 * 4)
ABI_ALLOC               equ (8 + 8 * 4)
ABI_FREE                equ (8 + 9 * 4)
ABI_REALLOC             equ (8 + 10 * 4)
ABI_MEM_STATS           equ (8 + 11 * 4)
ABI_GFX_FILL_RECT       equ (8 + 12 * 4)
ABI_GFX_RECT_OUTLINE    equ (8 + 13 * 4)
ABI_GFX_HLINE           equ (8 + 14 * 4)
ABI_GFX_VLINE           equ (8 + 15 * 4)
ABI_GFX_DRAW_LINE       equ (8 + 16 * 4)
ABI_GFX_DRAW_STRING     equ (8 + 17 * 4)
ABI_GFX_DRAW_STR_TRUNC  equ (8 + 18 * 4)
ABI_GFX_BLIT_ARGB       equ (8 + 19 * 4)
ABI_GFX_BLIT_SCALED     equ (8 + 20 * 4)
ABI_UI_DRAW_BTN         equ (8 + 21 * 4)
ABI_UI_DRAW_PANEL       equ (8 + 22 * 4)
ABI_UI_DRAW_STATUS_BAR  equ (8 + 23 * 4)
ABI_WIN_GET_CLIENT      equ (8 + 24 * 4)
ABI_WIN_SET_TITLE       equ (8 + 25 * 4)
ABI_WIN_CLOSE           equ (8 + 26 * 4)
ABI_TERM_PRINT          equ (8 + 27 * 4)
ABI_TERM_FLUSH          equ (8 + 28 * 4)
ABI_CLIP_GET            equ (8 + 29 * 4)
ABI_CLIP_SET            equ (8 + 30 * 4)
ABI_FS_READ             equ (8 + 31 * 4)
ABI_FS_WRITE            equ (8 + 32 * 4)
ABI_FS_DELETE           equ (8 + 33 * 4)
ABI_FS_STAT             equ (8 + 34 * 4)
ABI_FS_LIST             equ (8 + 35 * 4)
ABI_HTTP_GET            equ (8 + 36 * 4)
ABI_SHA256              equ (8 + 37 * 4)
ABI_SOUND_BEEP          equ (8 + 38 * 4)
ABI_AUDIO_PLAY_MEM      equ (8 + 39 * 4)
ABI_AUDIO_SET_SINK      equ (8 + 40 * 4)
ABI_AUDIO_PULL_PCM      equ (8 + 41 * 4)
ABI_AUDIO_CTL           equ (8 + 42 * 4)
; HackABI v2 entries (43..59)
ABI_FS_CHDIR            equ (8 + 43 * 4)
ABI_FS_MKDIR            equ (8 + 44 * 4)
ABI_FS_GETCWD           equ (8 + 45 * 4)
ABI_FS_RMDIR            equ (8 + 46 * 4)
ABI_NET_RESOLVE         equ (8 + 47 * 4)
ABI_SOCK_CONNECT        equ (8 + 48 * 4)
ABI_SOCK_SEND           equ (8 + 49 * 4)
ABI_SOCK_RECV           equ (8 + 50 * 4)
ABI_SOCK_CLOSE          equ (8 + 51 * 4)
ABI_HTTP_REQUEST        equ (8 + 52 * 4)
ABI_PROGRESS_BEGIN      equ (8 + 53 * 4)
ABI_PROGRESS_UPDATE     equ (8 + 54 * 4)
ABI_PROGRESS_END        equ (8 + 55 * 4)
ABI_UI_DRAW_PROGRESS    equ (8 + 56 * 4)
ABI_SCHED_YIELD         equ (8 + 57 * 4)
ABI_UI_SET_CURSOR       equ (8 + 58 * 4)
ABI_KEY_IS_DOWN         equ (8 + 59 * 4)

; HackAppVTable offsets (passed to app_init)
VT_ON_DRAW              equ 0
VT_ON_KEY               equ 4
VT_ON_CLICK             equ 8
VT_ON_WHEEL             equ 12
VT_ON_POLL              equ 16
VT_ON_CLOSE             equ 20

; Theme color indices
THM_DESKTOP             equ 0
THM_FRAME               equ 3
THM_BTN_BG              equ 8
THM_BTN_FG              equ 9
THM_ACCENT              equ 20
THM_ACCENT2             equ 21
THM_PANEL_BG            equ 22
THM_PANEL_FG            equ 23
THM_CELL_BG             equ 24
THM_CELL_DIM            equ 25
THM_GRID_LINE           equ 26
THM_SEL_BG              equ 28

; Terminal colors
TCOL_WHITE              equ 0
TCOL_CYAN               equ 1
TCOL_GREEN              equ 2
TCOL_AMBER              equ 3
TCOL_RED                equ 4
TCOL_MAGENTA            equ 5
TCOL_BLUE               equ 6
TCOL_GRAY               equ 7

; Keys
KEY_LEFT                equ 0x81
KEY_RIGHT               equ 0x82
KEY_UP                  equ 0x83
KEY_DOWN                equ 0x84
KEY_ESC                 equ 0x1B
KEY_BS                  equ 0x08
KEY_ENTER               equ 0x0A
