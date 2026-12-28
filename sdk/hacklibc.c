/*
 * HackOS 95 - Tier 2 Freestanding C & POSIX Library (sdk/hacklibc.c)
 * Implements sdk/include/ on top of HackABI v1 so unmodified upstream C
 * packages (Lua, SQLite, TinyCC, Doom, Agnes, miniz, etc.) compile verbatim.
 */
#include "hacklibc.h"
#include <math.h>
#include <float.h>
#include <limits.h>
#include <inttypes.h>
#include <signal.h>
#include <locale.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/mman.h>
#include <dirent.h>
#include <sys/socket.h>
#include <netdb.h>
#include <arpa/inet.h>

const HackABI *g_os = NULL;
int errno = 0;
jmp_buf g_exit_jmp;
int g_exit_armed = 0;
int g_exit_code = 0;

static uint32_t g_rng_state = 0x13579BDFu;
static struct tm g_tm_buf;
static char g_tmpnam_buf[32];
static uint32_t g_tmp_seq = 0;

/* atexit handlers */
#define MAX_ATEXIT 16
static void (*g_atexit_fn[MAX_ATEXIT])(void);
static int g_atexit_cnt = 0;

/* Line-buffered stdio */
static FILE g_stdin_obj;
static FILE g_stdout_obj;
static FILE g_stderr_obj;
FILE *stdin  = &g_stdin_obj;
FILE *stdout = &g_stdout_obj;
FILE *stderr = &g_stderr_obj;

static char g_out_line[256];
static size_t g_out_len = 0;
static char g_err_line[256];
static size_t g_err_len = 0;

/* POSIX FD table (0/1/2 = stdio, 3..15 = HackFS FILE*) */
#define MAX_FDS 16
static FILE *g_fds[MAX_FDS];

/* getopt state */
char *optarg = NULL;
int optind = 1;
int opterr = 1;
int optopt = 0;
static int g_optpos = 0;

/* --- x86_64 host setjmp/longjmp for -nostdlib DLL tests --- */
#if defined(_WIN64) || defined(__x86_64__)
#ifdef HACKLIBC_HOST_TEST
void __main(void) {}
#endif
__asm__(
    ".text\n"
    ".globl setjmp\n"
    "setjmp:\n"
    "  movq %rbx,  0(%rcx)\n"
    "  movq %rbp,  8(%rcx)\n"
    "  movq %rdi, 16(%rcx)\n"
    "  movq %rsi, 24(%rcx)\n"
    "  movq %r12, 32(%rcx)\n"
    "  movq %r13, 40(%rcx)\n"
    "  movq %r14, 48(%rcx)\n"
    "  movq %r15, 56(%rcx)\n"
    "  leaq 8(%rsp), %rax\n"
    "  movq %rax, 64(%rcx)\n"
    "  movq (%rsp), %rax\n"
    "  movq %rax, 72(%rcx)\n"
    "  xorl %eax, %eax\n"
    "  ret\n"
    ".globl longjmp\n"
    "longjmp:\n"
    "  movl %edx, %eax\n"
    "  testl %eax, %eax\n"
    "  jnz 1f\n"
    "  movl $1, %eax\n"
    "1:\n"
    "  movq  0(%rcx), %rbx\n"
    "  movq  8(%rcx), %rbp\n"
    "  movq 16(%rcx), %rdi\n"
    "  movq 24(%rcx), %rsi\n"
    "  movq 32(%rcx), %r12\n"
    "  movq 40(%rcx), %r13\n"
    "  movq 48(%rcx), %r14\n"
    "  movq 56(%rcx), %r15\n"
    "  movq 64(%rcx), %rsp\n"
    "  jmp *72(%rcx)\n"
);
#endif

static void _flush_line(char *buf, size_t *len, uint32_t color) {
    if (*len == 0) return;
    buf[*len] = '\0';
    if (g_os && g_os->term_print) {
        g_os->term_print(buf, color);
    }
    *len = 0;
}

static void _std_putc(int is_err, char ch) {
    char *buf = is_err ? g_err_line : g_out_line;
    size_t *len = is_err ? &g_err_len : &g_out_len;
    uint32_t col = is_err ? TCOL_RED : TCOL_WHITE;
    if (ch == '\r') return;
    if (ch == '\n') {
        if (*len == 0) {
            if (g_os && g_os->term_print) g_os->term_print("", col);
        } else {
            _flush_line(buf, len, col);
        }
        return;
    }
    buf[(*len)++] = ch;
    if (*len >= 254) {
        _flush_line(buf, len, col);
    }
}

void hacklibc_flush_stdio(void) {
    _flush_line(g_out_line, &g_out_len, TCOL_WHITE);
    _flush_line(g_err_line, &g_err_len, TCOL_RED);
    if (g_os && g_os->term_flush) g_os->term_flush();
}

void hacklibc_init(const HackABI *os) {
    g_os = os;
    errno = 0;
    g_exit_armed = 0;
    g_exit_code = 0;
    g_atexit_cnt = 0;
    g_out_len = 0;
    g_err_len = 0;
    g_optpos = 0;
    optarg = NULL;
    optind = 1;
    opterr = 1;
    optopt = 0;

    memset(&g_stdin_obj, 0, sizeof(g_stdin_obj));
    memset(&g_stdout_obj, 0, sizeof(g_stdout_obj));
    memset(&g_stderr_obj, 0, sizeof(g_stderr_obj));
    g_stdin_obj.is_std = 1;  g_stdin_obj.can_read = 1;   g_stdin_obj.ungot = -1;
    g_stdout_obj.is_std = 2; g_stdout_obj.can_write = 1; g_stdout_obj.ungot = -1;
    g_stderr_obj.is_std = 3; g_stderr_obj.can_write = 1; g_stderr_obj.ungot = -1;
    for (int i = 0; i < MAX_FDS; i++) g_fds[i] = NULL;
    g_fds[0] = stdin;
    g_fds[1] = stdout;
    g_fds[2] = stderr;

    if (os && os->ticks_ms) {
        g_rng_state = os->ticks_ms() | 0x9E3779B9u;
    }
}

void hacklibc_shutdown_cli(void) {
    for (int i = g_atexit_cnt - 1; i >= 0; i--) {
        if (g_atexit_fn[i]) g_atexit_fn[i]();
    }
    g_atexit_cnt = 0;
    for (int i = 3; i < MAX_FDS; i++) {
        if (g_fds[i]) {
            fclose(g_fds[i]);
            g_fds[i] = NULL;
        }
    }
    hacklibc_flush_stdio();
}

/* Normalize Unix-style paths (./foo.txt, /tmp/foo.txt -> foo.txt) for flat HackFS */
static const char *_hackfs_norm_path(const char *path) {
    if (!path) return "";
    while (path[0] == '.' && path[1] == '/') path += 2;
    while (*path == '/') path++;
    const char *sl = strrchr(path, '/');
    if (sl && sl[1] != '\0') return sl + 1;
    return path;
}

/* --- Memory --- */
void *malloc(size_t size) {
    return (g_os && g_os->alloc) ? g_os->alloc((uint32_t)size) : NULL;
}

void *calloc(size_t count, size_t size) {
    uint32_t total = (uint32_t)(count * size);
    void *p = malloc(total);
    if (p) memset(p, 0, total);
    return p;
}

void *realloc(void *ptr, size_t size) {
    return (g_os && g_os->realloc) ? g_os->realloc(ptr, (uint32_t)size) : NULL;
}

void *reallocarray(void *ptr, size_t nmemb, size_t size) {
    if (size != 0 && nmemb > ((size_t)-1) / size) {
        errno = ENOMEM;
        return NULL;
    }
    return realloc(ptr, nmemb * size);
}

void free(void *ptr) {
    if (g_os && g_os->free && ptr) g_os->free(ptr);
}

void *memcpy(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    for (size_t i = 0; i < n; i++) d[i] = s[i];
    return dst;
}

void *memmove(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    if (d < s) {
        for (size_t i = 0; i < n; i++) d[i] = s[i];
    } else if (d > s) {
        for (size_t i = n; i > 0; i--) d[i - 1] = s[i - 1];
    }
    return dst;
}

void *memset(void *dst, int c, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    uint8_t v = (uint8_t)c;
    for (size_t i = 0; i < n; i++) d[i] = v;
    return dst;
}

int memcmp(const void *a, const void *b, size_t n) {
    const uint8_t *x = (const uint8_t *)a;
    const uint8_t *y = (const uint8_t *)b;
    for (size_t i = 0; i < n; i++) {
        if (x[i] != y[i]) return (int)x[i] - (int)y[i];
    }
    return 0;
}

void *memchr(const void *s, int c, size_t n) {
    const uint8_t *p = (const uint8_t *)s;
    uint8_t v = (uint8_t)c;
    for (size_t i = 0; i < n; i++) {
        if (p[i] == v) return (void *)(p + i);
    }
    return NULL;
}

/* --- Strings --- */
size_t strlen(const char *s) {
    size_t n = 0;
    while (s && s[n]) n++;
    return n;
}

size_t strnlen(const char *s, size_t maxlen) {
    size_t n = 0;
    while (s && n < maxlen && s[n]) n++;
    return n;
}

char *strcpy(char *dst, const char *src) {
    char *d = dst;
    while ((*d++ = *src++) != '\0') {}
    return dst;
}

char *strncpy(char *dst, const char *src, size_t n) {
    size_t i = 0;
    for (; i < n && src[i]; i++) dst[i] = src[i];
    for (; i < n; i++) dst[i] = '\0';
    return dst;
}

char *strcat(char *dst, const char *src) {
    char *d = dst + strlen(dst);
    while ((*d++ = *src++) != '\0') {}
    return dst;
}

char *strncat(char *dst, const char *src, size_t n) {
    char *d = dst + strlen(dst);
    size_t i = 0;
    for (; i < n && src[i]; i++) d[i] = src[i];
    d[i] = '\0';
    return dst;
}

int strcmp(const char *a, const char *b) {
    while (*a && (*a == *b)) { a++; b++; }
    return (int)(uint8_t)*a - (int)(uint8_t)*b;
}

int strncmp(const char *a, const char *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        if (a[i] != b[i] || !a[i]) return (int)(uint8_t)a[i] - (int)(uint8_t)b[i];
    }
    return 0;
}

int strcasecmp(const char *a, const char *b) {
    while (*a && (tolower((uint8_t)*a) == tolower((uint8_t)*b))) { a++; b++; }
    return tolower((uint8_t)*a) - tolower((uint8_t)*b);
}

int strncasecmp(const char *a, const char *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        int ca = tolower((uint8_t)a[i]);
        int cb = tolower((uint8_t)b[i]);
        if (ca != cb || !a[i]) return ca - cb;
    }
    return 0;
}

int strcoll(const char *a, const char *b) { return strcmp(a, b); }

size_t strxfrm(char *dst, const char *src, size_t n) {
    size_t len = strlen(src);
    if (n > 0) {
        size_t cp = len < n - 1 ? len : n - 1;
        memcpy(dst, src, cp);
        dst[cp] = '\0';
    }
    return len;
}

char *strchr(const char *s, int c) {
    char ch = (char)c;
    while (*s) {
        if (*s == ch) return (char *)s;
        s++;
    }
    return ch == '\0' ? (char *)s : NULL;
}

char *strrchr(const char *s, int c) {
    char ch = (char)c;
    const char *last = NULL;
    while (*s) {
        if (*s == ch) last = s;
        s++;
    }
    return ch == '\0' ? (char *)s : (char *)last;
}

char *strstr(const char *haystack, const char *needle) {
    if (!*needle) return (char *)haystack;
    size_t nlen = strlen(needle);
    while (*haystack) {
        if (*haystack == *needle && strncmp(haystack, needle, nlen) == 0) {
            return (char *)haystack;
        }
        haystack++;
    }
    return NULL;
}

char *strpbrk(const char *s, const char *accept) {
    for (; *s; s++) {
        if (strchr(accept, *s)) return (char *)s;
    }
    return NULL;
}

size_t strspn(const char *s, const char *accept) {
    size_t n = 0;
    while (s[n] && strchr(accept, s[n])) n++;
    return n;
}

size_t strcspn(const char *s, const char *reject) {
    size_t n = 0;
    while (s[n] && !strchr(reject, s[n])) n++;
    return n;
}

char *strtok_r(char *str, const char *delim, char **saveptr) {
    char *s = str ? str : *saveptr;
    if (!s) return NULL;
    s += strspn(s, delim);
    if (!*s) { *saveptr = NULL; return NULL; }
    char *end = s + strcspn(s, delim);
    if (*end) { *end = '\0'; *saveptr = end + 1; }
    else { *saveptr = NULL; }
    return s;
}

char *strtok(char *str, const char *delim) {
    static char *sp = NULL;
    return strtok_r(str, delim, &sp);
}

char *strdup(const char *s) {
    size_t n = strlen(s) + 1;
    char *p = (char *)malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

char *strndup(const char *s, size_t n) {
    size_t l = strnlen(s, n);
    char *p = (char *)malloc(l + 1);
    if (p) { memcpy(p, s, l); p[l] = '\0'; }
    return p;
}

char *strerror(int errnum) {
    switch (errnum) {
    case 0:       return "Success";
    case EPERM:   return "Operation not permitted";
    case ENOENT:  return "No such file or directory";
    case EIO:     return "I/O error";
    case EBADF:   return "Bad file descriptor";
    case ENOMEM:  return "Out of memory";
    case EACCES:  return "Permission denied";
    case EEXIST:  return "File exists";
    case EINVAL:  return "Invalid argument";
    case ENOSPC:  return "No space left";
    case EDOM:    return "Math domain error";
    case ERANGE:  return "Result out of range";
    default:      return "Error";
    }
}

/* --- Formatting (full ANSI flags/width/precision/float/64-bit) --- */
static void _emit(char *buf, size_t size, size_t *pos, char ch) {
    if (buf && *pos + 1 < size) buf[*pos] = ch;
    (*pos)++;
}

static void _emit_pad(char *buf, size_t size, size_t *pos,
                      const char *pfx, const char *body, size_t body_len,
                      int width, int zero_pad, int left_align) {
    size_t pfx_len = pfx ? strlen(pfx) : 0;
    size_t total = pfx_len + body_len;
    int pad = (width > (int)total) ? (width - (int)total) : 0;
    if (!left_align && !zero_pad) { while (pad-- > 0) _emit(buf, size, pos, ' '); }
    for (size_t i = 0; i < pfx_len; i++) _emit(buf, size, pos, pfx[i]);
    if (!left_align && zero_pad) { while (pad-- > 0) _emit(buf, size, pos, '0'); }
    for (size_t i = 0; i < body_len; i++) _emit(buf, size, pos, body[i]);
    if (left_align) { while (pad-- > 0) _emit(buf, size, pos, ' '); }
}

static size_t _fmt_u64(char *tmp, uint64_t v, uint32_t base, int upper) {
    const char *digs = upper ? "0123456789ABCDEF" : "0123456789abcdef";
    char rev[64];
    size_t n = 0;
    if (v == 0) { tmp[0] = '0'; return 1; }
    while (v > 0 && n < 63) {
        rev[n++] = digs[v % base];
        v /= base;
    }
    for (size_t i = 0; i < n; i++) tmp[i] = rev[n - 1 - i];
    return n;
}

static size_t _fmt_float(char *tmp, double val, int prec, int spec, int alt_form) {
    if (prec < 0) prec = 6;
    if (prec > 12) prec = 12;
    size_t n = 0;
    if (isnan(val)) { strcpy(tmp, "nan"); return 3; }
    if (isinf(val)) { strcpy(tmp, "inf"); return 3; }
    if (val < 0.0) val = -val;

    int upper = (spec == 'E' || spec == 'F' || spec == 'G');
    int exp_mode = (spec == 'e' || spec == 'E');
    int g_mode = (spec == 'g' || spec == 'G');
    int exp10 = 0;

    if (g_mode && val != 0.0) {
        double a = val;
        while (a >= 10.0 && exp10 < 308) { a /= 10.0; exp10++; }
        while (a < 1.0 && exp10 > -308)  { a *= 10.0; exp10--; }
        if (exp10 < -4 || exp10 >= (prec ? prec : 1)) {
            exp_mode = 1;
            prec = prec > 0 ? prec - 1 : 0;
        } else {
            int p = (prec > 0 ? prec : 1) - (exp10 + 1);
            prec = p < 0 ? 0 : p;
        }
    }

    if (exp_mode) {
        exp10 = 0;
        if (val != 0.0) {
            while (val >= 10.0 && exp10 < 308) { val /= 10.0; exp10++; }
            while (val < 1.0 && exp10 > -308)  { val *= 10.0; exp10--; }
        }
    }

    double round_add = 0.5;
    for (int i = 0; i < prec; i++) round_add *= 0.1;
    val += round_add;
    if (exp_mode && val >= 10.0) { val *= 0.1; exp10++; }

    uint64_t ipart = (uint64_t)val;
    double frac = val - (double)ipart;
    n += _fmt_u64(tmp + n, ipart, 10, 0);

    if (prec > 0 || alt_form) {
        size_t dot_pos = n;
        tmp[n++] = '.';
        for (int i = 0; i < prec; i++) {
            frac *= 10.0;
            int d = (int)frac;
            if (d < 0) d = 0;
            if (d > 9) d = 9;
            tmp[n++] = (char)('0' + d);
            frac -= (double)d;
        }
        if (g_mode && !alt_form) {
            while (n > dot_pos + 1 && tmp[n - 1] == '0') n--;
            if (n == dot_pos + 1) n = dot_pos;
        }
    }

    if (exp_mode) {
        tmp[n++] = upper ? 'E' : 'e';
        if (exp10 < 0) { tmp[n++] = '-'; exp10 = -exp10; }
        else { tmp[n++] = '+'; }
        if (exp10 < 10) tmp[n++] = '0';
        n += _fmt_u64(tmp + n, (uint64_t)exp10, 10, 0);
    }
    tmp[n] = '\0';
    return n;
}

int vsnprintf(char *buf, size_t size, const char *fmt, va_list ap) {
    size_t pos = 0;
    while (*fmt) {
        if (*fmt != '%') { _emit(buf, size, &pos, *fmt++); continue; }
        fmt++;
        int left = 0, plus = 0, spc = 0, alt = 0, zpad = 0;
        for (;;) {
            if (*fmt == '-') left = 1;
            else if (*fmt == '+') plus = 1;
            else if (*fmt == ' ') spc = 1;
            else if (*fmt == '#') alt = 1;
            else if (*fmt == '0') zpad = 1;
            else break;
            fmt++;
        }
        if (left) zpad = 0;

        int width = 0;
        if (*fmt == '*') {
            width = va_arg(ap, int);
            if (width < 0) { left = 1; zpad = 0; width = -width; }
            fmt++;
        } else {
            while (*fmt >= '0' && *fmt <= '9') {
                if (width < 4096) width = width * 10 + (*fmt - '0');
                fmt++;
            }
        }

        int prec = -1;
        if (*fmt == '.') {
            fmt++;
            prec = 0;
            if (*fmt == '*') { prec = va_arg(ap, int); fmt++; }
            else {
                while (*fmt >= '0' && *fmt <= '9') {
                    if (prec < 4096) prec = prec * 10 + (*fmt - '0');
                    fmt++;
                }
            }
        }

        int len_mod = 0; /* 0=int, 1=l, 2=ll, 3=z */
        if (*fmt == 'h') { fmt++; if (*fmt == 'h') fmt++; }
        else if (*fmt == 'l') { fmt++; len_mod = 1; if (*fmt == 'l') { fmt++; len_mod = 2; } }
        else if (*fmt == 'z' || *fmt == 'j' || *fmt == 't') { fmt++; len_mod = 3; }

        char tmp[128];
        char pfx[4];
        pfx[0] = '\0';
        char sp = *fmt;
        switch (sp) {
        case '%':
            _emit(buf, size, &pos, '%');
            break;
        case 'c':
            tmp[0] = (char)va_arg(ap, int);
            _emit_pad(buf, size, &pos, NULL, tmp, 1, width, 0, left);
            break;
        case 's': {
            const char *s = va_arg(ap, const char *);
            if (!s) s = "(null)";
            size_t sl = (prec >= 0) ? strnlen(s, (size_t)prec) : strlen(s);
            _emit_pad(buf, size, &pos, NULL, s, sl, width, 0, left);
            break;
        }
        case 'd':
        case 'i': {
            int64_t v = (len_mod == 2) ? va_arg(ap, int64_t)
                      : (len_mod == 1) ? (int64_t)va_arg(ap, long)
                      : (len_mod == 3) ? (int64_t)va_arg(ap, ptrdiff_t)
                      : (int64_t)va_arg(ap, int);
            uint64_t u = (uint64_t)v;
            if (v < 0) { pfx[0] = '-'; pfx[1] = '\0'; u = (uint64_t)(-u); }
            else if (plus) { pfx[0] = '+'; pfx[1] = '\0'; }
            else if (spc) { pfx[0] = ' '; pfx[1] = '\0'; }
            size_t n = (prec == 0 && u == 0) ? 0 : _fmt_u64(tmp, u, 10, 0);
            int zp = (prec >= 0) ? 0 : zpad;
            while ((int)n < prec && n < sizeof(tmp)) {
                memmove(tmp + 1, tmp, n);
                tmp[0] = '0'; n++;
            }
            _emit_pad(buf, size, &pos, pfx, tmp, n, width, zp, left);
            break;
        }
        case 'u':
        case 'o':
        case 'x':
        case 'X': {
            uint64_t u = (len_mod == 2) ? va_arg(ap, uint64_t)
                       : (len_mod == 1) ? (uint64_t)va_arg(ap, unsigned long)
                       : (len_mod == 3) ? (uint64_t)va_arg(ap, size_t)
                       : (uint64_t)va_arg(ap, unsigned int);
            uint32_t base = (sp == 'u') ? 10u : (sp == 'o') ? 8u : 16u;
            int upper = (sp == 'X');
            if (alt && u != 0) {
                if (sp == 'o') { pfx[0] = '0'; pfx[1] = '\0'; }
                else if (sp == 'x') { strcpy(pfx, "0x"); }
                else if (sp == 'X') { strcpy(pfx, "0X"); }
            }
            size_t n = (prec == 0 && u == 0) ? 0 : _fmt_u64(tmp, u, base, upper);
            int zp = (prec >= 0) ? 0 : zpad;
            while ((int)n < prec && n < sizeof(tmp)) {
                memmove(tmp + 1, tmp, n);
                tmp[0] = '0'; n++;
            }
            _emit_pad(buf, size, &pos, pfx, tmp, n, width, zp, left);
            break;
        }
        case 'p': {
            uintptr_t pv = (uintptr_t)va_arg(ap, void *);
            strcpy(pfx, "0x");
            size_t n = _fmt_u64(tmp, (uint64_t)pv, 16, 0);
            _emit_pad(buf, size, &pos, pfx, tmp, n, width, zpad, left);
            break;
        }
        case 'f': case 'F': case 'e': case 'E': case 'g': case 'G': {
            double dv = va_arg(ap, double);
            if (dv < 0.0) { pfx[0] = '-'; pfx[1] = '\0'; }
            else if (plus) { pfx[0] = '+'; pfx[1] = '\0'; }
            else if (spc) { pfx[0] = ' '; pfx[1] = '\0'; }
            size_t n = _fmt_float(tmp, dv, prec, sp, alt);
            _emit_pad(buf, size, &pos, pfx, tmp, n, width, zpad, left);
            break;
        }
        case 'n': {
            int *ip = va_arg(ap, int *);
            if (ip) *ip = (int)pos;
            break;
        }
        default:
            _emit(buf, size, &pos, '%');
            if (sp) _emit(buf, size, &pos, sp);
            break;
        }
        if (*fmt) fmt++;
    }
    if (buf && size > 0) buf[pos < size ? pos : size - 1] = '\0';
    return (int)pos;
}

int snprintf(char *buf, size_t size, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    int r = vsnprintf(buf, size, fmt, ap);
    va_end(ap); return r;
}

int vsprintf(char *buf, const char *fmt, va_list ap) {
    return vsnprintf(buf, 0x7FFFFFFFu, fmt, ap);
}

int sprintf(char *buf, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    int r = vsnprintf(buf, 0x7FFFFFFFu, fmt, ap);
    va_end(ap); return r;
}

int vfprintf(FILE *stream, const char *fmt, va_list ap) {
    if (!stream) return -1;
    char stack_buf[512];
    va_list ap2;
    va_copy(ap2, ap);
    int n = vsnprintf(stack_buf, sizeof(stack_buf), fmt, ap);
    if (n >= (int)sizeof(stack_buf)) {
        char *dyn = (char *)malloc((size_t)n + 1);
        if (dyn) {
            vsnprintf(dyn, (size_t)n + 1, fmt, ap2);
            fwrite(dyn, 1, (size_t)n, stream);
            free(dyn);
            va_end(ap2);
            return n;
        }
    }
    va_end(ap2);
    if (n > 0) fwrite(stack_buf, 1, (size_t)(n < (int)sizeof(stack_buf) ? n : (int)sizeof(stack_buf) - 1), stream);
    return n;
}

int fprintf(FILE *stream, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    int r = vfprintf(stream, fmt, ap);
    va_end(ap); return r;
}

int vprintf(const char *fmt, va_list ap) { return vfprintf(stdout, fmt, ap); }

int printf(const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    int r = vfprintf(stdout, fmt, ap);
    va_end(ap); return r;
}

void term_printf(uint32_t color, const char *fmt, ...) {
    if (!g_os || !g_os->term_print) return;
    char line[256];
    va_list ap; va_start(ap, fmt);
    vsnprintf(line, sizeof(line), fmt, ap);
    va_end(ap);
    g_os->term_print(line, color);
}

/* --- sscanf --- */
int vsscanf(const char *str, const char *fmt, va_list ap) {
    int assigned = 0;
    const char *s = str;
    while (*fmt) {
        if (isspace((uint8_t)*fmt)) {
            while (isspace((uint8_t)*s)) s++;
            fmt++;
            continue;
        }
        if (*fmt != '%') {
            if (*s != *fmt) break;
            s++; fmt++;
            continue;
        }
        fmt++;
        int suppress = 0;
        if (*fmt == '*') { suppress = 1; fmt++; }
        int width = 0;
        while (isdigit((uint8_t)*fmt)) { width = width * 10 + (*fmt - '0'); fmt++; }
        int is_long = 0;
        if (*fmt == 'l') { is_long = 1; fmt++; if (*fmt == 'l') { is_long = 2; fmt++; } }
        char sp = *fmt++;
        if (sp == '%') { if (*s != '%') break; s++; continue; }
        if (sp != 'c' && sp != '[') while (isspace((uint8_t)*s)) s++;
        if (!*s && sp != 'n') break;

        if (sp == 'd' || sp == 'i' || sp == 'u' || sp == 'x' || sp == 'X' || sp == 'o') {
            int base = (sp == 'x' || sp == 'X') ? 16 : (sp == 'o') ? 8 : (sp == 'i') ? 0 : 10;
            char *end = NULL;
            if (sp == 'd' || sp == 'i') {
                long long v = strtoll(s, &end, base);
                if (end == s) break;
                if (!suppress) {
                    if (is_long == 2) *va_arg(ap, long long *) = v;
                    else if (is_long == 1) *va_arg(ap, long *) = (long)v;
                    else *va_arg(ap, int *) = (int)v;
                    assigned++;
                }
            } else {
                unsigned long long v = strtoull(s, &end, base);
                if (end == s) break;
                if (!suppress) {
                    if (is_long == 2) *va_arg(ap, unsigned long long *) = v;
                    else if (is_long == 1) *va_arg(ap, unsigned long *) = (unsigned long)v;
                    else *va_arg(ap, unsigned int *) = (unsigned int)v;
                    assigned++;
                }
            }
            s = end;
        } else if (sp == 'f' || sp == 'e' || sp == 'g' || sp == 'F') {
            char *end = NULL;
            double v = strtod(s, &end);
            if (end == s) break;
            if (!suppress) {
                if (is_long) *va_arg(ap, double *) = v;
                else *va_arg(ap, float *) = (float)v;
                assigned++;
            }
            s = end;
        } else if (sp == 's') {
            char *dst = suppress ? NULL : va_arg(ap, char *);
            int cnt = 0;
            while (*s && !isspace((uint8_t)*s) && (width == 0 || cnt < width)) {
                if (dst) dst[cnt] = *s;
                s++; cnt++;
            }
            if (dst) { dst[cnt] = '\0'; assigned++; }
        } else if (sp == 'c') {
            char *dst = suppress ? NULL : va_arg(ap, char *);
            int n = width > 0 ? width : 1;
            for (int i = 0; i < n && *s; i++) {
                if (dst) dst[i] = *s;
                s++;
            }
            if (dst) assigned++;
        } else if (sp == 'n') {
            if (!suppress) *va_arg(ap, int *) = (int)(s - str);
        } else {
            break;
        }
    }
    return assigned;
}

int sscanf(const char *str, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    int r = vsscanf(str, fmt, ap);
    va_end(ap); return r;
}

/* --- Character / Line I/O --- */
int putchar(int c) {
    _std_putc(0, (char)c);
    return (unsigned char)c;
}

int puts(const char *s) {
    if (s) while (*s) _std_putc(0, *s++);
    _std_putc(0, '\n');
    return 0;
}

int getchar(void) { return EOF; }

int fputc(int c, FILE *stream) {
    if (!stream || !stream->can_write) return EOF;
    if (stream->is_std == 2 || stream->is_std == 3) {
        _std_putc(stream->is_std == 3, (char)c);
        return (unsigned char)c;
    }
    unsigned char ch = (unsigned char)c;
    return (fwrite(&ch, 1, 1, stream) == 1) ? ch : EOF;
}

int putc(int c, FILE *stream) { return fputc(c, stream); }

int fputs(const char *s, FILE *stream) {
    if (!stream || !s) return EOF;
    size_t n = strlen(s);
    return (fwrite(s, 1, n, stream) == n) ? 0 : EOF;
}

int fgetc(FILE *stream) {
    if (!stream || !stream->can_read || stream->is_std) {
        if (stream) stream->eof_flag = 1;
        return EOF;
    }
    if (stream->ungot >= 0) {
        int c = stream->ungot;
        stream->ungot = -1;
        return c;
    }
    if (stream->pos >= stream->len) {
        stream->eof_flag = 1;
        return EOF;
    }
    return stream->buf[stream->pos++];
}

int getc(FILE *stream) { return fgetc(stream); }

int ungetc(int c, FILE *stream) {
    if (!stream || c == EOF) return EOF;
    stream->ungot = (unsigned char)c;
    stream->eof_flag = 0;
    return stream->ungot;
}

char *fgets(char *s, int size, FILE *stream) {
    if (!s || size <= 0 || !stream) return NULL;
    int i = 0;
    while (i < size - 1) {
        int c = fgetc(stream);
        if (c == EOF) {
            if (i == 0) return NULL;
            break;
        }
        s[i++] = (char)c;
        if (c == '\n') break;
    }
    s[i] = '\0';
    return s;
}

/* --- Buffered FILE* over HackFS --- */
FILE *fopen(const char *path, const char *mode) {
    if (!g_os || !path || !mode) { errno = EINVAL; return NULL; }
    int can_r = 0, can_w = 0, trunc = 0, append = 0;
    if (mode[0] == 'r') {
        can_r = 1;
        if (strchr(mode, '+')) can_w = 1;
    } else if (mode[0] == 'w') {
        can_w = 1; trunc = 1;
        if (strchr(mode, '+')) can_r = 1;
    } else if (mode[0] == 'a') {
        can_w = 1; append = 1;
        if (strchr(mode, '+')) can_r = 1;
    } else {
        errno = EINVAL; return NULL;
    }

    const char *norm = _hackfs_norm_path(path);
    FILE *f = (FILE *)calloc(1, sizeof(FILE));
    if (!f) { errno = ENOMEM; return NULL; }
    strncpy(f->name, norm, sizeof(f->name) - 1);
    f->can_read = can_r;
    f->can_write = can_w;
    f->ungot = -1;

    if (!trunc) {
        HackFSStat st;
        if (g_os->fs_stat(f->name, &st) == 0) {
            uint32_t alloc_sz = st.size > 0 ? ((st.size + 511u) & ~511u) : 64u;
            f->cap = alloc_sz;
            f->buf = (uint8_t *)malloc(f->cap);
            if (!f->buf) { free(f); errno = ENOMEM; return NULL; }
            int rd = g_os->fs_read(f->name, f->buf, alloc_sz);
            if (rd < 0) { free(f->buf); free(f); errno = EIO; return NULL; }
            f->len = (size_t)rd;
        } else if (!can_w) {
            free(f); errno = ENOENT; return NULL;
        }
    }
    if (!f->buf) {
        f->cap = 256;
        f->buf = (uint8_t *)malloc(f->cap);
        if (!f->buf) { free(f); errno = ENOMEM; return NULL; }
    }
    f->pos = append ? f->len : 0;
    if (trunc) f->dirty = 1;
    return f;
}

FILE *freopen(const char *path, const char *mode, FILE *stream) {
    if (!path) return stream;
    if (stream && !stream->is_std) fclose(stream);
    return fopen(path, mode);
}

FILE *tmpfile(void) {
    FILE *f = (FILE *)calloc(1, sizeof(FILE));
    if (!f) { errno = ENOMEM; return NULL; }
    snprintf(f->name, sizeof(f->name), "_tmp%u.dat", ++g_tmp_seq);
    f->cap = 256;
    f->buf = (uint8_t *)malloc(f->cap);
    if (!f->buf) { free(f); errno = ENOMEM; return NULL; }
    f->can_read = 1; f->can_write = 1; f->is_tmp = 1; f->ungot = -1;
    return f;
}

char *tmpnam(char *s) {
    char *dst = s ? s : g_tmpnam_buf;
    snprintf(dst, L_tmpnam, "_tmp%u.dat", ++g_tmp_seq);
    return dst;
}

size_t fread(void *ptr, size_t size, size_t nmemb, FILE *stream) {
    if (!stream || !ptr || !stream->can_read || stream->is_std || size == 0 || nmemb == 0) return 0;
    size_t want = size * nmemb;
    uint8_t *dst = (uint8_t *)ptr;
    size_t got = 0;
    if (stream->ungot >= 0 && want > 0) {
        dst[got++] = (uint8_t)stream->ungot;
        stream->ungot = -1;
    }
    size_t avail = (stream->pos < stream->len) ? (stream->len - stream->pos) : 0;
    size_t take = (want - got) < avail ? (want - got) : avail;
    if (take > 0) {
        memcpy(dst + got, stream->buf + stream->pos, take);
        stream->pos += take;
        got += take;
    }
    if (got < want) stream->eof_flag = 1;
    return got / size;
}

size_t fwrite(const void *ptr, size_t size, size_t nmemb, FILE *stream) {
    if (!stream || !ptr || !stream->can_write || size == 0 || nmemb == 0) return 0;
    size_t n = size * nmemb;
    if (stream->is_std == 2 || stream->is_std == 3) {
        const char *cp = (const char *)ptr;
        int is_err = (stream->is_std == 3);
        for (size_t i = 0; i < n; i++) _std_putc(is_err, cp[i]);
        return nmemb;
    }
    size_t need = stream->pos + n;
    if (need > stream->cap) {
        size_t ncap = stream->cap ? stream->cap * 2 : 256;
        while (ncap < need) ncap *= 2;
        uint8_t *nb = (uint8_t *)realloc(stream->buf, ncap);
        if (!nb) { errno = ENOMEM; stream->err_flag = 1; return 0; }
        stream->buf = nb;
        stream->cap = ncap;
    }
    memcpy(stream->buf + stream->pos, ptr, n);
    stream->pos += n;
    if (stream->pos > stream->len) stream->len = stream->pos;
    stream->dirty = 1;
    return nmemb;
}

int fseek(FILE *stream, long offset, int whence) {
    if (!stream || stream->is_std) return -1;
    long np = 0;
    if (whence == SEEK_SET) np = offset;
    else if (whence == SEEK_CUR) np = (long)stream->pos + offset;
    else if (whence == SEEK_END) np = (long)stream->len + offset;
    else return -1;
    if (np < 0) return -1;
    stream->pos = (size_t)np;
    stream->ungot = -1;
    stream->eof_flag = 0;
    return 0;
}

long ftell(FILE *stream) {
    if (!stream || stream->is_std) return -1;
    long p = (long)stream->pos;
    if (stream->ungot >= 0 && p > 0) p--;
    return p;
}

int fseeko(FILE *stream, long offset, int whence) { return fseek(stream, offset, whence); }
long ftello(FILE *stream) { return ftell(stream); }
int fgetpos(FILE *stream, fpos_t *pos) { if (!pos) return -1; *pos = ftell(stream); return (*pos < 0) ? -1 : 0; }
int fsetpos(FILE *stream, const fpos_t *pos) { return pos ? fseek(stream, *pos, SEEK_SET) : -1; }
void rewind(FILE *stream) { if (stream) { fseek(stream, 0, SEEK_SET); stream->err_flag = 0; } }

int fflush(FILE *stream) {
    if (!stream) { hacklibc_flush_stdio(); return 0; }
    if (stream->is_std == 2) { _flush_line(g_out_line, &g_out_len, TCOL_WHITE); return 0; }
    if (stream->is_std == 3) { _flush_line(g_err_line, &g_err_len, TCOL_RED); return 0; }
    if (stream->dirty && stream->can_write && !stream->is_tmp && g_os && g_os->fs_write) {
        if (g_os->fs_write(stream->name, stream->buf, (uint32_t)stream->len) != 0) {
            errno = EIO; stream->err_flag = 1; return EOF;
        }
        stream->dirty = 0;
    }
    return 0;
}

int fclose(FILE *stream) {
    if (!stream) return EOF;
    if (stream->is_std) { fflush(stream); return 0; }
    int rc = fflush(stream);
    free(stream->buf);
    free(stream);
    return rc;
}

int feof(FILE *stream) { return stream ? stream->eof_flag : 0; }
int ferror(FILE *stream) { return stream ? stream->err_flag : 0; }
void clearerr(FILE *stream) { if (stream) { stream->eof_flag = 0; stream->err_flag = 0; } }
int setvbuf(FILE *stream, char *buf, int mode, size_t size) { (void)stream;(void)buf;(void)mode;(void)size; return 0; }
void setbuf(FILE *stream, char *buf) { (void)stream;(void)buf; }

int remove(const char *path) {
    if (!g_os || !g_os->fs_delete || !path) return -1;
    return g_os->fs_delete(_hackfs_norm_path(path));
}

int rename(const char *oldpath, const char *newpath) {
    if (!g_os || !oldpath || !newpath) return -1;
    FILE *src = fopen(oldpath, "rb");
    if (!src) return -1;
    FILE *dst = fopen(newpath, "wb");
    if (!dst) { fclose(src); return -1; }
    if (src->len > 0) fwrite(src->buf, 1, src->len, dst);
    int rc = fclose(dst);
    fclose(src);
    if (rc == 0) remove(oldpath);
    return rc;
}

void perror(const char *s) {
    if (s && s[0]) fprintf(stderr, "%s: %s\n", s, strerror(errno));
    else fprintf(stderr, "%s\n", strerror(errno));
}

int fileno(FILE *stream) {
    if (!stream) return -1;
    if (stream->is_std) return stream->is_std - 1;
    for (int i = 3; i < MAX_FDS; i++) if (g_fds[i] == stream) return i;
    return -1;
}

FILE *fdopen(int fd, const char *mode) {
    (void)mode;
    if (fd < 0 || fd >= MAX_FDS) return NULL;
    return g_fds[fd];
}

/* --- POSIX FD Layer --- */
int open(const char *path, int oflag, ...) {
    if (!path) { errno = EINVAL; return -1; }
    int fd = -1;
    for (int i = 3; i < MAX_FDS; i++) {
        if (!g_fds[i]) { fd = i; break; }
    }
    if (fd < 0) { errno = ENOMEM; return -1; }
    const char *mode = "rb";
    int acc = oflag & O_ACCMODE;
    if (acc == O_WRONLY) mode = (oflag & O_APPEND) ? "ab" : "wb";
    else if (acc == O_RDWR) {
        if (oflag & O_TRUNC) mode = "w+b";
        else if (oflag & O_APPEND) mode = "a+b";
        else if (oflag & O_CREAT) {
            HackFSStat st;
            mode = (g_os && g_os->fs_stat(_hackfs_norm_path(path), &st) == 0) ? "r+b" : "w+b";
        } else mode = "r+b";
    }
    FILE *f = fopen(path, mode);
    if (!f) return -1;
    g_fds[fd] = f;
    return fd;
}

ssize_t read(int fd, void *buf, size_t count) {
    if (fd < 0 || fd >= MAX_FDS || !g_fds[fd]) { errno = EBADF; return -1; }
    if (fd == 0) return 0;
    return (ssize_t)fread(buf, 1, count, g_fds[fd]);
}

ssize_t write(int fd, const void *buf, size_t count) {
    if (fd < 0 || fd >= MAX_FDS || !g_fds[fd]) { errno = EBADF; return -1; }
    return (ssize_t)fwrite(buf, 1, count, g_fds[fd]);
}

int close(int fd) {
    if (fd >= 100 && fd < 108) {
        if (g_os && g_os->count >= 52 && g_os->sock_close) {
            return g_os->sock_close(fd - 100);
        }
        return -1;
    }
    if (fd < 3 || fd >= MAX_FDS || !g_fds[fd]) { errno = EBADF; return -1; }
    int rc = fclose(g_fds[fd]);
    g_fds[fd] = NULL;
    return rc;
}

off_t lseek(int fd, off_t offset, int whence) {
    if (fd < 3 || fd >= MAX_FDS || !g_fds[fd]) { errno = EBADF; return -1; }
    if (fseek(g_fds[fd], (long)offset, whence) != 0) return -1;
    return (off_t)ftell(g_fds[fd]);
}

int unlink(const char *path) { return remove(path); }

int access(const char *path, int mode) {
    (void)mode;
    if (!g_os || !path) return -1;
    HackFSStat st;
    return g_os->fs_stat(_hackfs_norm_path(path), &st) == 0 ? 0 : -1;
}

int stat(const char *path, struct stat *buf) {
    if (!g_os || !path || !buf) return -1;
    HackFSStat st;
    if (g_os->fs_stat(_hackfs_norm_path(path), &st) != 0) { errno = ENOENT; return -1; }
    memset(buf, 0, sizeof(*buf));
    buf->st_mode = S_IFREG | 0644;
    buf->st_size = (off_t)st.size;
    buf->st_nlink = 1;
    return 0;
}

int fstat(int fd, struct stat *buf) {
    if (fd < 0 || fd >= MAX_FDS || !g_fds[fd] || !buf) { errno = EBADF; return -1; }
    memset(buf, 0, sizeof(*buf));
    if (fd < 3) { buf->st_mode = S_IFCHR | 0666; return 0; }
    buf->st_mode = S_IFREG | 0644;
    buf->st_size = (off_t)g_fds[fd]->len;
    buf->st_nlink = 1;
    return 0;
}

int mkdir(const char *path, mode_t mode) {
    (void)mode;
    if (!path) { errno = EINVAL; return -1; }
    if (g_os && g_os->count >= 45 && g_os->fs_mkdir) {
        if (g_os->fs_mkdir(path) == 0) return 0;
        errno = EIO;
        return -1;
    }
    return 0;
}
int rmdir(const char *path) {
    if (!path) { errno = EINVAL; return -1; }
    if (g_os && g_os->count >= 47 && g_os->fs_rmdir) {
        if (g_os->fs_rmdir(path) == 0) return 0;
        errno = ENOENT;
        return -1;
    }
    return -1;
}
int chmod(const char *path, mode_t mode) { (void)path;(void)mode; return 0; }

/* --- POSIX Directory Streams (HackABI v2) --- */
DIR *opendir(const char *name) {
    (void)name;
    if (!g_os || !g_os->fs_list) { errno = ENOENT; return NULL; }
    DIR *d = (DIR *)calloc(1, sizeof(DIR));
    if (!d) { errno = ENOMEM; return NULL; }
    d->index = 0;
    d->open = 1;
    return d;
}

struct dirent *readdir(DIR *dirp) {
    if (!dirp || !dirp->open || !g_os || !g_os->fs_list) return NULL;
    HackFSEntry e;
    if (g_os->fs_list(dirp->index, &e) != 0) return NULL;
    dirp->index++;
    dirp->ent.d_ino = dirp->index;
    dirp->ent.d_type = (e.flags & 0x10u) ? DT_DIR : DT_REG;
    strncpy(dirp->ent.d_name, e.name, 31);
    dirp->ent.d_name[31] = '\0';
    return &dirp->ent;
}

int closedir(DIR *dirp) {
    if (!dirp) return -1;
    dirp->open = 0;
    free(dirp);
    return 0;
}

void rewinddir(DIR *dirp) {
    if (dirp) dirp->index = 0;
}

/* --- POSIX Sockets & DNS (HackABI v2, fds mapped to 100..107) --- */
static char     g_host_name_buf[128];
static uint32_t g_host_addr_val;
static char    *g_host_addr_list[2];
static char    *g_host_aliases[1] = { NULL };
static struct hostent g_hostent_buf;

int inet_aton(const char *cp, struct in_addr *inp) {
    if (!cp || !inp) return 0;
    uint32_t oct[4] = {0, 0, 0, 0};
    int idx = 0;
    const char *p = cp;
    while (*p && idx < 4) {
        if (*p < '0' || *p > '9') return 0;
        uint32_t v = 0;
        while (*p >= '0' && *p <= '9') {
            v = v * 10u + (uint32_t)(*p - '0');
            if (v > 255u) return 0;
            p++;
        }
        oct[idx++] = v;
        if (*p == '.') p++;
        else if (*p != '\0') return 0;
    }
    if (idx != 4 || *p != '\0') return 0;
    inp->s_addr = oct[0] | (oct[1] << 8) | (oct[2] << 16) | (oct[3] << 24);
    return 1;
}

uint32_t inet_addr(const char *cp) {
    struct in_addr a;
    if (!inet_aton(cp, &a)) return 0xFFFFFFFFu;
    return a.s_addr;
}

struct hostent *gethostbyname(const char *name) {
    if (!name || !g_os || g_os->count < 48 || !g_os->net_resolve) return NULL;
    uint32_t ip_be = 0;
    if (g_os->net_resolve(name, &ip_be) != 0) return NULL;
    strncpy(g_host_name_buf, name, sizeof(g_host_name_buf) - 1);
    g_host_name_buf[sizeof(g_host_name_buf) - 1] = '\0';
    g_host_addr_val = ip_be;
    g_host_addr_list[0] = (char *)&g_host_addr_val;
    g_host_addr_list[1] = NULL;
    g_hostent_buf.h_name = g_host_name_buf;
    g_hostent_buf.h_aliases = g_host_aliases;
    g_hostent_buf.h_addrtype = AF_INET;
    g_hostent_buf.h_length = 4;
    g_hostent_buf.h_addr_list = g_host_addr_list;
    return &g_hostent_buf;
}

int socket(int domain, int type, int protocol) {
    (void)protocol;
    if (domain != AF_INET || type != SOCK_STREAM) { errno = EAFNOSUPPORT; return -1; }
    if (!g_os || g_os->count < 52 || !g_os->sock_connect) { errno = ENOTSUP; return -1; }
    return 100; /* placeholder until connect() assigns kernel fd 1..7 */
}

int connect(int sockfd, const struct sockaddr *addr, socklen_t addrlen) {
    (void)addrlen;
    if (!addr || !g_os || g_os->count < 52 || !g_os->sock_connect) { errno = ENOTSUP; return -1; }
    if (sockfd < 100 || sockfd >= 108) { errno = EBADF; return -1; }
    const struct sockaddr_in *sin = (const struct sockaddr_in *)addr;
    uint16_t port_ho = ntohs(sin->sin_port);
    int kfd = g_os->sock_connect(sin->sin_addr.s_addr, (uint32_t)port_ho);
    if (kfd < 0) { errno = ECONNREFUSED; return -1; }
    return 0;
}

ssize_t send(int sockfd, const void *buf, size_t len, int flags) {
    (void)flags;
    if (sockfd < 100 || sockfd >= 108 || !g_os || g_os->count < 50 || !g_os->sock_send) {
        errno = EBADF; return -1;
    }
    return (ssize_t)g_os->sock_send(sockfd - 100, buf, (uint32_t)len);
}

ssize_t recv(int sockfd, void *buf, size_t len, int flags) {
    (void)flags;
    if (sockfd < 100 || sockfd >= 108 || !g_os || g_os->count < 51 || !g_os->sock_recv) {
        errno = EBADF; return -1;
    }
    return (ssize_t)g_os->sock_recv(sockfd - 100, buf, (uint32_t)len, 5000u);
}

int shutdown(int sockfd, int how) {
    (void)how;
    return close(sockfd);
}

int setsockopt(int sockfd, int level, int optname, const void *optval, socklen_t optlen) {
    (void)sockfd; (void)level; (void)optname; (void)optval; (void)optlen;
    return 0;
}

int getsockopt(int sockfd, int level, int optname, void *optval, socklen_t *optlen) {
    (void)sockfd; (void)level; (void)optname;
    if (optval && optlen && *optlen >= 4) { *(int *)optval = 0; *optlen = 4; }
    return 0;
}

int gettimeofday(struct timeval *tv, void *tz) {
    (void)tz;
    if (!tv) return 0;
    uint32_t ms = (g_os && g_os->ticks_ms) ? g_os->ticks_ms() : 0;
    tv->tv_sec = (long)(ms / 1000u);
    tv->tv_usec = (long)((ms % 1000u) * 1000u);
    return 0;
}

int mprotect(void *addr, size_t len, int prot) {
    (void)addr; (void)len; (void)prot;
    return 0;
}

int execvp(const char *file, char *const argv[]) {
    (void)file; (void)argv;
    errno = ENOTSUP;
    return -1;
}
char *getcwd(char *buf, size_t size) {
    if (!buf || size < 2) return NULL;
    if (g_os && g_os->count >= 46 && g_os->fs_getcwd) {
        if (g_os->fs_getcwd(buf, (uint32_t)size) >= 0) return buf;
    }
    strcpy(buf, "/");
    return buf;
}
int chdir(const char *path) {
    if (!path) { errno = EINVAL; return -1; }
    if (g_os && g_os->count >= 44 && g_os->fs_chdir) {
        if (g_os->fs_chdir(path) == 0) return 0;
        errno = ENOENT;
        return -1;
    }
    return 0;
}
int isatty(int fd) { return (fd >= 0 && fd <= 2) ? 1 : 0; }
unsigned int sleep(unsigned int seconds) { if (g_os && g_os->sleep_ms) g_os->sleep_ms(seconds * 1000u); return 0; }
int usleep(unsigned int usec) { if (g_os && g_os->sleep_ms) g_os->sleep_ms((usec + 999u) / 1000u); return 0; }
int fsync(int fd) { return (fd >= 3 && fd < MAX_FDS && g_fds[fd]) ? fflush(g_fds[fd]) : 0; }
int ftruncate(int fd, off_t length) {
    if (fd < 3 || fd >= MAX_FDS || !g_fds[fd] || length < 0) return -1;
    g_fds[fd]->len = (size_t)length;
    g_fds[fd]->dirty = 1;
    return 0;
}

int getopt(int argc, char *const argv[], const char *optstring) {
    if (optind >= argc || !argv[optind] || argv[optind][0] != '-' || argv[optind][1] == '\0') return -1;
    if (strcmp(argv[optind], "--") == 0) { optind++; return -1; }
    if (g_optpos == 0) g_optpos = 1;
    char c = argv[optind][g_optpos++];
    const char *p = strchr(optstring, c);
    if (!p || c == ':') {
        optopt = c;
        if (argv[optind][g_optpos] == '\0') { optind++; g_optpos = 0; }
        return '?';
    }
    if (p[1] == ':') {
        if (argv[optind][g_optpos] != '\0') {
            optarg = (char *)&argv[optind][g_optpos];
            optind++; g_optpos = 0;
        } else if (optind + 1 < argc) {
            optarg = (char *)argv[++optind];
            optind++; g_optpos = 0;
        } else {
            optopt = c; optind++; g_optpos = 0;
            return (optstring[0] == ':') ? ':' : '?';
        }
    } else if (argv[optind][g_optpos] == '\0') {
        optind++; g_optpos = 0;
    }
    return c;
}

/* --- stdlib --- */
void abort(void) {
    fprintf(stderr, "[ABORT] Package aborted.\n");
    hacklibc_flush_stdio();
    if (g_exit_armed) { g_exit_code = 134; longjmp(g_exit_jmp, 1); }
#ifdef HACKLIBC_HOST_TEST
    __builtin_trap();
#else
    for (;;) {}
#endif
}

void exit(int status) {
    if (g_exit_armed) {
        g_exit_code = status;
        longjmp(g_exit_jmp, 1);
    }
    hacklibc_shutdown_cli();
    abort();
}

void _Exit(int status) {
    if (g_exit_armed) {
        g_exit_code = status;
        longjmp(g_exit_jmp, 1);
    }
    abort();
}

int atexit(void (*func)(void)) {
    if (!func || g_atexit_cnt >= MAX_ATEXIT) return -1;
    g_atexit_fn[g_atexit_cnt++] = func;
    return 0;
}

int abs(int x) { return x < 0 ? -x : x; }
long labs(long x) { return x < 0 ? -x : x; }
long long llabs(long long x) { return x < 0 ? -x : x; }
div_t div(int n, int d) { div_t r = { n / d, n % d }; return r; }
ldiv_t ldiv(long n, long d) { ldiv_t r = { n / d, n % d }; return r; }
lldiv_t lldiv(long long n, long long d) { lldiv_t r = { n / d, n % d }; return r; }

unsigned long long strtoull(const char *nptr, char **endptr, int base) {
    const char *s = nptr;
    while (isspace((uint8_t)*s)) s++;
    int neg = 0;
    if (*s == '-') { neg = 1; s++; }
    else if (*s == '+') s++;
    if ((base == 0 || base == 16) && s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) {
        base = 16; s += 2;
    } else if (base == 0 && s[0] == '0') {
        base = 8;
    } else if (base == 0) {
        base = 10;
    }
    unsigned long long val = 0;
    int any = 0;
    for (;;) {
        unsigned char c = (unsigned char)*s;
        int d = -1;
        if (c >= '0' && c <= '9') d = c - '0';
        else if (c >= 'a' && c <= 'z') d = c - 'a' + 10;
        else if (c >= 'A' && c <= 'Z') d = c - 'A' + 10;
        if (d < 0 || d >= base) break;
        val = val * (unsigned long long)base + (unsigned long long)d;
        any = 1; s++;
    }
    if (endptr) *endptr = (char *)(any ? s : nptr);
    return neg ? (unsigned long long)(-(long long)val) : val;
}

long long strtoll(const char *nptr, char **endptr, int base) {
    return (long long)strtoull(nptr, endptr, base);
}

unsigned long strtoul(const char *nptr, char **endptr, int base) {
    return (unsigned long)strtoull(nptr, endptr, base);
}

long strtol(const char *nptr, char **endptr, int base) {
    return (long)strtoull(nptr, endptr, base);
}

intmax_t strtoimax(const char *nptr, char **endptr, int base) { return (intmax_t)strtoll(nptr, endptr, base); }
uintmax_t strtoumax(const char *nptr, char **endptr, int base) { return (uintmax_t)strtoull(nptr, endptr, base); }

double strtod(const char *nptr, char **endptr) {
    const char *s = nptr;
    while (isspace((uint8_t)*s)) s++;
    int neg = 0;
    if (*s == '-') { neg = 1; s++; }
    else if (*s == '+') s++;
    double val = 0.0;
    int any = 0;
    while (isdigit((uint8_t)*s)) { val = val * 10.0 + (*s - '0'); s++; any = 1; }
    if (*s == '.') {
        s++;
        double f = 0.1;
        while (isdigit((uint8_t)*s)) { val += (*s - '0') * f; f *= 0.1; s++; any = 1; }
    }
    if (any && (*s == 'e' || *s == 'E')) {
        const char *es = s++;
        int eneg = 0;
        if (*s == '-') { eneg = 1; s++; }
        else if (*s == '+') s++;
        int ev = 0, eany = 0;
        while (isdigit((uint8_t)*s)) { if (ev < 308) ev = ev * 10 + (*s - '0'); s++; eany = 1; }
        if (!eany) s = es;
        else {
            double mul = 1.0;
            double b = eneg ? 0.1 : 10.0;
            while (ev > 0) { if (ev & 1) mul *= b; b *= b; ev >>= 1; }
            val *= mul;
        }
    }
    if (endptr) *endptr = (char *)(any ? s : nptr);
    return neg ? -val : val;
}

float strtof(const char *nptr, char **endptr) { return (float)strtod(nptr, endptr); }
long double strtold(const char *nptr, char **endptr) { return (long double)strtod(nptr, endptr); }
double atof(const char *s) { return strtod(s, NULL); }
int atoi(const char *s) { return (int)strtol(s, NULL, 10); }
long atol(const char *s) { return strtol(s, NULL, 10); }
long long atoll(const char *s) { return strtoll(s, NULL, 10); }

void srand(unsigned int seed) { g_rng_state = seed ? seed : 0x13579BDFu; }
int rand(void) { g_rng_state = g_rng_state * 1664525u + 1013904223u; return (int)((g_rng_state >> 8) & 0x7FFFFFFFu); }
char *getenv(const char *name) { (void)name; return NULL; }
int system(const char *command) { (void)command; return -1; }

static void _swap_bytes(uint8_t *a, uint8_t *b, size_t n) {
    for (size_t i = 0; i < n; i++) { uint8_t t = a[i]; a[i] = b[i]; b[i] = t; }
}

void qsort(void *base, size_t nmemb, size_t size, int (*compar)(const void *, const void *)) {
    uint8_t *b = (uint8_t *)base;
    if (!b || !compar || nmemb < 2 || size == 0) return;
    for (size_t gap = nmemb / 2; gap > 0; gap /= 2) {
        for (size_t i = gap; i < nmemb; i++) {
            for (size_t j = i; j >= gap; j -= gap) {
                if (compar(b + (j - gap) * size, b + j * size) <= 0) break;
                _swap_bytes(b + (j - gap) * size, b + j * size, size);
            }
        }
    }
}

void *bsearch(const void *key, const void *base, size_t nmemb, size_t size,
              int (*compar)(const void *, const void *)) {
    const uint8_t *b = (const uint8_t *)base;
    size_t lo = 0, hi = nmemb;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        int cmp = compar(key, b + mid * size);
        if (cmp == 0) return (void *)(b + mid * size);
        if (cmp < 0) hi = mid; else lo = mid + 1;
    }
    return NULL;
}

/* --- Signal & Locale --- */
sighandler_t signal(int signum, sighandler_t handler) { (void)signum;(void)handler; return SIG_DFL; }
int raise(int sig) { (void)sig; return 0; }

static struct lconv g_lconv = { ".", "", "", "", "", "", "", "", "", "", 127, 127, 127, 127, 127, 127, 127, 127 };
char *setlocale(int category, const char *locale) { (void)category;(void)locale; return "C"; }
struct lconv *localeconv(void) { return &g_lconv; }

/* --- Time --- */
static int _is_leap(int y) { return ((y % 4 == 0) && (y % 100 != 0)) || (y % 400 == 0); }

time_t time(time_t *tloc) {
    if (!g_os || !g_os->rtc_get) { if (tloc) *tloc = 0; return 0; }
    static const uint16_t mdays[12] = { 0,31,59,90,120,151,181,212,243,273,304,334 };
    HackRTC r;
    g_os->rtc_get(&r);
    int64_t days = 0;
    for (int y = 1970; y < (int)r.year; y++) days += _is_leap(y) ? 366 : 365;
    if (r.month >= 1 && r.month <= 12) {
        days += mdays[r.month - 1];
        if (r.month > 2 && _is_leap(r.year)) days++;
    }
    days += (int)r.day - 1;
    time_t t = days * 86400 + (int64_t)r.hour * 3600 + (int64_t)r.min * 60 + (int64_t)r.sec;
    if (tloc) *tloc = t;
    return t;
}

clock_t clock(void) { return (g_os && g_os->ticks_ms) ? (clock_t)g_os->ticks_ms() : 0; }
double difftime(time_t t1, time_t t0) { return (double)(t1 - t0); }

time_t mktime(struct tm *tm) {
    if (!tm) return -1;
    static const uint16_t mdays[12] = { 0,31,59,90,120,151,181,212,243,273,304,334 };
    int y = tm->tm_year + 1900;
    int64_t days = 0;
    for (int i = 1970; i < y; i++) days += _is_leap(i) ? 366 : 365;
    if (tm->tm_mon >= 0 && tm->tm_mon < 12) {
        days += mdays[tm->tm_mon];
        if (tm->tm_mon > 1 && _is_leap(y)) days++;
    }
    days += tm->tm_mday - 1;
    return days * 86400 + (int64_t)tm->tm_hour * 3600 + (int64_t)tm->tm_min * 60 + (int64_t)tm->tm_sec;
}

struct tm *gmtime(const time_t *timep) {
    (void)timep;
    memset(&g_tm_buf, 0, sizeof(g_tm_buf));
    if (g_os && g_os->rtc_get) {
        HackRTC r;
        g_os->rtc_get(&r);
        g_tm_buf.tm_year = (int)r.year - 1900;
        g_tm_buf.tm_mon  = (int)r.month - 1;
        g_tm_buf.tm_mday = (int)r.day;
        g_tm_buf.tm_hour = (int)r.hour;
        g_tm_buf.tm_min  = (int)r.min;
        g_tm_buf.tm_sec  = (int)r.sec;
    }
    return &g_tm_buf;
}

struct tm *localtime(const time_t *timep) { return gmtime(timep); }

size_t strftime(char *s, size_t max, const char *format, const struct tm *tm) {
    if (!s || max == 0 || !format || !tm) return 0;
    size_t pos = 0;
    while (*format && pos + 1 < max) {
        if (*format != '%') { s[pos++] = *format++; continue; }
        format++;
        char tmp[16];
        const char *ins = tmp;
        switch (*format++) {
        case 'Y': snprintf(tmp, sizeof(tmp), "%04d", tm->tm_year + 1900); break;
        case 'm': snprintf(tmp, sizeof(tmp), "%02d", tm->tm_mon + 1); break;
        case 'd': snprintf(tmp, sizeof(tmp), "%02d", tm->tm_mday); break;
        case 'H': snprintf(tmp, sizeof(tmp), "%02d", tm->tm_hour); break;
        case 'M': snprintf(tmp, sizeof(tmp), "%02d", tm->tm_min); break;
        case 'S': snprintf(tmp, sizeof(tmp), "%02d", tm->tm_sec); break;
        case 'F': snprintf(tmp, sizeof(tmp), "%04d-%02d-%02d", tm->tm_year + 1900, tm->tm_mon + 1, tm->tm_mday); break;
        case 'T': snprintf(tmp, sizeof(tmp), "%02d:%02d:%02d", tm->tm_hour, tm->tm_min, tm->tm_sec); break;
        case '%': ins = "%"; break;
        default:  tmp[0] = '\0'; break;
        }
        while (*ins && pos + 1 < max) s[pos++] = *ins++;
    }
    s[pos] = '\0';
    return pos;
}

/* --- Portable Freestanding libm --- */
double fabs(double x) { return x < 0.0 ? -x : x; }
float  fabsf(float x) { return x < 0.0f ? -x : x; }
double floor(double x) { long long i = (long long)x; return (x < (double)i) ? (double)(i - 1) : (double)i; }
float  floorf(float x) { return (float)floor((double)x); }
double ceil(double x) { long long i = (long long)x; return (x > (double)i) ? (double)(i + 1) : (double)i; }
float  ceilf(float x) { return (float)ceil((double)x); }
double trunc(double x) { return (double)(long long)x; }
double round(double x) { return x >= 0.0 ? floor(x + 0.5) : ceil(x - 0.5); }
double fmod(double x, double y) { if (y == 0.0) return 0.0; long long q = (long long)(x / y); return x - (double)q * y; }
float  fmodf(float x, float y) { return (float)fmod((double)x, (double)y); }

double sqrt(double x) {
    if (x < 0.0) return NAN;
    if (x == 0.0) return 0.0;
    double g = x > 1.0 ? x : 1.0;
    for (int i = 0; i < 32; i++) g = 0.5 * (g + x / g);
    return g;
}
float sqrtf(float x) { return (float)sqrt((double)x); }

double modf(double x, double *iptr) {
    double i = trunc(x);
    if (iptr) *iptr = i;
    return x - i;
}

double ldexp(double x, int exp) {
    if (x == 0.0) return 0.0;
    double mul = (exp >= 0) ? 2.0 : 0.5;
    int e = (exp >= 0) ? exp : -exp;
    while (e > 0) { if (e & 1) x *= mul; mul *= mul; e >>= 1; }
    return x;
}

double frexp(double x, int *exp) {
    int e = 0;
    if (x == 0.0) { if (exp) *exp = 0; return 0.0; }
    int neg = (x < 0.0);
    if (neg) x = -x;
    while (x >= 1.0 && e < 1024) { x *= 0.5; e++; }
    while (x < 0.5 && e > -1024) { x *= 2.0; e--; }
    if (exp) *exp = e;
    return neg ? -x : x;
}

double sin(double x) {
    x = fmod(x, 2.0 * M_PI);
    if (x > M_PI) x -= 2.0 * M_PI;
    if (x < -M_PI) x += 2.0 * M_PI;
    double term = x, sum = x;
    for (int n = 1; n <= 12; n++) {
        term *= -x * x / (double)((2 * n) * (2 * n + 1));
        sum += term;
    }
    return sum;
}

double cos(double x) { return sin(x + M_PI_2); }
double tan(double x) { double c = cos(x); return c == 0.0 ? HUGE_VAL : sin(x) / c; }

double atan(double x) {
    int neg = (x < 0.0);
    if (neg) x = -x;
    int inv = (x > 1.0);
    if (inv) x = 1.0 / x;
    int half = (x > 0.414213562373095);
    if (half) x = (x - 1.0) / (x + 1.0);
    double x2 = x * x, term = x, sum = x;
    for (int n = 1; n <= 16; n++) {
        term *= -x2;
        sum += term / (double)(2 * n + 1);
    }
    if (half) sum += M_PI / 4.0;
    if (inv) sum = M_PI_2 - sum;
    return neg ? -sum : sum;
}

double atan2(double y, double x) {
    if (x > 0.0) return atan(y / x);
    if (x < 0.0 && y >= 0.0) return atan(y / x) + M_PI;
    if (x < 0.0 && y < 0.0)  return atan(y / x) - M_PI;
    if (y > 0.0) return M_PI_2;
    if (y < 0.0) return -M_PI_2;
    return 0.0;
}

double asin(double x) { return (x < -1.0 || x > 1.0) ? NAN : atan2(x, sqrt(1.0 - x * x)); }
double acos(double x) { return (x < -1.0 || x > 1.0) ? NAN : atan2(sqrt(1.0 - x * x), x); }

double exp(double x) {
    if (x > 709.0) return HUGE_VAL;
    if (x < -709.0) return 0.0;
    int k = (int)floor(x / M_LN2 + 0.5);
    double r = x - (double)k * M_LN2;
    double term = 1.0, sum = 1.0;
    for (int n = 1; n <= 18; n++) { term *= r / (double)n; sum += term; }
    return ldexp(sum, k);
}

double log(double x) {
    if (x < 0.0) return NAN;
    if (x == 0.0) return -HUGE_VAL;
    int e = 0;
    double m = frexp(x, &e);
    if (m < 0.7071067811865476) { m *= 2.0; e--; }
    double t = (m - 1.0) / (m + 1.0), t2 = t * t, term = t, sum = t;
    for (int n = 1; n <= 18; n++) { term *= t2; sum += term / (double)(2 * n + 1); }
    return 2.0 * sum + (double)e * M_LN2;
}

double log10(double x) { return log(x) / M_LN10; }
double log2(double x)  { return log(x) / M_LN2; }
double sinh(double x)  { return 0.5 * (exp(x) - exp(-x)); }
double cosh(double x)  { return 0.5 * (exp(x) + exp(-x)); }
double tanh(double x)  { double e = exp(2.0 * x); return (e - 1.0) / (e + 1.0); }

double pow(double x, double y) {
    if (y == 0.0) return 1.0;
    if (x == 0.0) return y > 0.0 ? 0.0 : HUGE_VAL;
    if (y == floor(y) && fabs(y) < 1e9) {
        long long iy = (long long)y;
        int neg = (iy < 0);
        if (neg) iy = -iy;
        double res = 1.0, b = x;
        while (iy > 0) { if (iy & 1) res *= b; b *= b; iy >>= 1; }
        return neg ? 1.0 / res : res;
    }
    if (x < 0.0) return NAN;
    return exp(y * log(x));
}
float powf(float x, float y) { return (float)pow((double)x, (double)y); }

double copysign(double x, double y) {
    union { double d; uint64_t u; } ux = { x }, uy = { y };
    ux.u = (ux.u & 0x7FFFFFFFFFFFFFFFULL) | (uy.u & 0x8000000000000000ULL);
    return ux.d;
}

double cbrt(double x) {
    if (x == 0.0 || isnan(x) || isinf(x)) return x;
    int neg = (x < 0.0);
    if (neg) x = -x;
    int e = 0;
    double m = frexp(x, &e);
    int q = e / 3;
    int r = e - q * 3;
    double g = ldexp(m, r);
    if (g < 0.5) g = 0.5;
    g = 0.5 * (g + 1.0);
    g = ldexp(g, q);
    for (int i = 0; i < 12; i++) {
        double g2 = g * g;
        if (g2 == 0.0) break;
        g = (2.0 * g + x / g2) / 3.0;
    }
    return neg ? -g : g;
}

double hypot(double x, double y) {
    x = fabs(x);
    y = fabs(y);
    if (isinf(x) || isinf(y)) return HUGE_VAL;
    if (isnan(x) || isnan(y)) return NAN;
    if (x < y) { double t = x; x = y; y = t; }
    if (x == 0.0) return 0.0;
    double r = y / x;
    return x * sqrt(1.0 + r * r);
}

double expm1(double x) {
    if (fabs(x) < 1e-5) return x + 0.5 * x * x + (x * x * x) / 6.0;
    return exp(x) - 1.0;
}

double log1p(double x) {
    if (x < -1.0) return NAN;
    if (x == -1.0) return -HUGE_VAL;
    if (fabs(x) < 1e-5) return x - 0.5 * x * x + (x * x * x) / 3.0;
    return log(1.0 + x);
}

/* --- 32-bit libgcc helpers (freestanding i386) --- */
#if (!defined(__x86_64__) && !defined(_WIN64)) || defined(HACKLIBC_CHECK_LIBGCC32)
uint64_t __udivmoddi4(uint64_t num, uint64_t den, uint64_t *rem_p) {
    uint64_t quot = 0, qbit = 1;
    if (den == 0) { if (rem_p) *rem_p = 0; return 0; }
    while ((int64_t)den >= 0) { den <<= 1; qbit <<= 1; }
    while (qbit) {
        if (den <= num) { num -= den; quot += qbit; }
        den >>= 1; qbit >>= 1;
    }
    if (rem_p) *rem_p = num;
    return quot;
}
int64_t __divmoddi4(int64_t a, int64_t b, int64_t *rem_p) {
    int neg_q = (a < 0) ^ (b < 0);
    int neg_r = (a < 0);
    uint64_t ua = (a < 0) ? (0ULL - (uint64_t)a) : (uint64_t)a;
    uint64_t ub = (b < 0) ? (0ULL - (uint64_t)b) : (uint64_t)b;
    uint64_t r = 0;
    uint64_t q = __udivmoddi4(ua, ub, &r);
    if (rem_p) *rem_p = neg_r ? (int64_t)(0ULL - r) : (int64_t)r;
    return neg_q ? (int64_t)(0ULL - q) : (int64_t)q;
}
uint64_t __udivdi3(uint64_t a, uint64_t b) { return __udivmoddi4(a, b, NULL); }
uint64_t __umoddi3(uint64_t a, uint64_t b) { uint64_t r = 0; __udivmoddi4(a, b, &r); return r; }
int64_t __divdi3(int64_t a, int64_t b) { return __divmoddi4(a, b, NULL); }
int64_t __moddi3(int64_t a, int64_t b) { int64_t r = 0; __divmoddi4(a, b, &r); return r; }
uint64_t __ashldi3(uint64_t a, int b) {
    if (b >= 64) return 0;
    if (b <= 0) return a;
    uint32_t lo = (uint32_t)a, hi = (uint32_t)(a >> 32);
    if (b >= 32) { hi = lo << (b - 32); lo = 0; }
    else { hi = (hi << b) | (lo >> (32 - b)); lo <<= b; }
    return ((uint64_t)hi << 32) | lo;
}
uint64_t __lshrdi3(uint64_t a, int b) {
    if (b >= 64) return 0;
    if (b <= 0) return a;
    uint32_t lo = (uint32_t)a, hi = (uint32_t)(a >> 32);
    if (b >= 32) { lo = hi >> (b - 32); hi = 0; }
    else { lo = (lo >> b) | (hi << (32 - b)); hi >>= b; }
    return ((uint64_t)hi << 32) | lo;
}
int64_t __ashrdi3(int64_t a, int b) {
    if (b <= 0) return a;
    if (b >= 64) return (a < 0) ? -1 : 0;
    uint32_t lo = (uint32_t)a;
    int32_t hi = (int32_t)(a >> 32);
    if (b >= 32) { lo = (uint32_t)(hi >> (b - 32)); hi = (hi < 0) ? -1 : 0; }
    else { lo = (lo >> b) | ((uint32_t)hi << (32 - b)); hi >>= b; }
    return ((int64_t)hi << 32) | lo;
}
int __ucmpdi2(uint64_t a, uint64_t b) { return a < b ? 0 : (a > b ? 2 : 1); }
int __cmpdi2(int64_t a, int64_t b) { return a < b ? 0 : (a > b ? 2 : 1); }
int __popcountsi2(unsigned int x) {
    int c = 0;
    while (x) { x &= (x - 1); c++; }
    return c;
}
int __popcountdi2(uint64_t x) {
    return __popcountsi2((unsigned int)x) + __popcountsi2((unsigned int)(x >> 32));
}
int __clzsi2(unsigned int x) {
    int n = 0;
    if (x == 0) return 32;
    while ((x & 0x80000000u) == 0) { x <<= 1; n++; }
    return n;
}
int __clzdi2(uint64_t x) {
    unsigned int hi = (unsigned int)(x >> 32);
    return hi ? __clzsi2(hi) : (32 + __clzsi2((unsigned int)x));
}
int __ctzsi2(unsigned int x) {
    int n = 0;
    if (x == 0) return 32;
    while ((x & 1u) == 0) { x >>= 1; n++; }
    return n;
}
int __ctzdi2(uint64_t x) {
    unsigned int lo = (unsigned int)x;
    return lo ? __ctzsi2(lo) : (32 + __ctzsi2((unsigned int)(x >> 32)));
}
int __ffssi2(int x) { return x ? (__ctzsi2((unsigned int)x) + 1) : 0; }
int __ffsdi2(int64_t x) { return x ? (__ctzdi2((uint64_t)x) + 1) : 0; }
int __paritysi2(unsigned int x) { return __popcountsi2(x) & 1; }
int __paritydi2(uint64_t x) { return __popcountdi2(x) & 1; }
uint32_t __bswapsi2(uint32_t x) {
    return ((x & 0x000000FFu) << 24) |
           ((x & 0x0000FF00u) << 8)  |
           ((x & 0x00FF0000u) >> 8)  |
           ((x & 0xFF000000u) >> 24);
}
uint64_t __bswapdi2(uint64_t x) {
    return ((uint64_t)__bswapsi2((uint32_t)x) << 32) |
           (uint64_t)__bswapsi2((uint32_t)(x >> 32));
}
uint64_t __fixunsdfdi(double a) {
    if (a <= 0.0) return 0;
    if (a >= 9223372036854775808.0) {
        return (uint64_t)(int64_t)(a - 9223372036854775808.0) | 0x8000000000000000ULL;
    }
    return (uint64_t)(int64_t)a;
}
uint64_t __fixunssfdi(float a) {
    return __fixunsdfdi((double)a);
}
uint64_t __fixunsxfdi(long double a) {
    if (a <= 0.0L) return 0;
    if (a >= 9223372036854775808.0L) {
        return (uint64_t)(int64_t)(a - 9223372036854775808.0L) | 0x8000000000000000ULL;
    }
    return (uint64_t)(int64_t)a;
}
double __floatundidf(uint64_t a) {
    int64_t s = (int64_t)a;
    double d = (double)s;
    return (s < 0) ? (d + 18446744073709551616.0) : d;
}
float __floatundisf(uint64_t a) {
    return (float)__floatundidf(a);
}
#endif
