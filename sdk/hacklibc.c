/*
 * HackOS 95 - Tier 2 Freestanding Mini C Library (sdk/hacklibc.c)
 * Implements sdk/include/ standard C shims on top of HackABI v1.
 */
#include "hacklibc.h"
#include <math.h>

const HackABI *g_os = 0;
int errno = 0;
static uint32_t g_rng_state = 0x13579BDFu;
static struct tm g_tm_buf;

void hacklibc_init(const HackABI *os) {
    g_os = os;
    errno = 0;
    if (os && os->ticks_ms) {
        g_rng_state = os->ticks_ms() | 0x9E3779B9u;
    }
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

char *strdup(const char *s) {
    size_t n = strlen(s) + 1;
    char *p = (char *)malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

/* --- Formatting & Console --- */
static void _emit(char *buf, size_t size, size_t *pos, char ch) {
    if (buf && *pos + 1 < size) buf[*pos] = ch;
    (*pos)++;
}

static void _emit_padded(char *buf, size_t size, size_t *pos,
                         const char *sign, const char *body, size_t body_len,
                         int width, int zero_pad, int left_align) {
    size_t sign_len = sign ? strlen(sign) : 0;
    size_t total = sign_len + body_len;
    int pad = (width > (int)total) ? (width - (int)total) : 0;

    if (!left_align && !zero_pad) {
        while (pad-- > 0) _emit(buf, size, pos, ' ');
    }
    for (size_t i = 0; i < sign_len; i++) _emit(buf, size, pos, sign[i]);
    if (!left_align && zero_pad) {
        while (pad-- > 0) _emit(buf, size, pos, '0');
    }
    for (size_t i = 0; i < body_len; i++) _emit(buf, size, pos, body[i]);
    if (left_align) {
        while (pad-- > 0) _emit(buf, size, pos, ' ');
    }
}

static size_t _fmt_uint_buf(char *tmp, uint32_t v, uint32_t base, int upper) {
    const char *digs = upper ? "0123456789ABCDEF" : "0123456789abcdef";
    char rev[32];
    size_t n = 0;
    if (v == 0) {
        tmp[0] = '0';
        return 1;
    }
    while (v > 0 && n < 31) {
        rev[n++] = digs[v % base];
        v /= base;
    }
    for (size_t i = 0; i < n; i++) tmp[i] = rev[n - 1 - i];
    return n;
}

int vsnprintf(char *buf, size_t size, const char *fmt, va_list ap) {
    size_t pos = 0;
    while (*fmt) {
        if (*fmt != '%') {
            _emit(buf, size, &pos, *fmt++);
            continue;
        }
        fmt++;
        /* Optional flags: '-', '0' */
        int left_align = 0;
        int zero_pad = 0;
        while (*fmt == '-' || *fmt == '0') {
            if (*fmt == '-') left_align = 1;
            else if (*fmt == '0') zero_pad = 1;
            fmt++;
        }
        if (left_align) zero_pad = 0;
        /* Optional decimal minimum width */
        int width = 0;
        while (*fmt >= '0' && *fmt <= '9') {
            if (width < 1024) width = width * 10 + (*fmt - '0');
            fmt++;
        }
        /* Skip optional simple length modifier 'l' / 'h' / 'z' */
        while (*fmt == 'l' || *fmt == 'h' || *fmt == 'z') fmt++;

        char tmp[32];
        switch (*fmt) {
        case '%':
            _emit(buf, size, &pos, '%');
            break;
        case 'c': {
            tmp[0] = (char)va_arg(ap, int);
            _emit_padded(buf, size, &pos, NULL, tmp, 1, width, 0, left_align);
            break;
        }
        case 's': {
            const char *s = va_arg(ap, const char *);
            if (!s) s = "(null)";
            _emit_padded(buf, size, &pos, NULL, s, strlen(s), width, 0, left_align);
            break;
        }
        case 'd':
        case 'i': {
            int32_t v = va_arg(ap, int32_t);
            const char *sign = NULL;
            uint32_t u = (uint32_t)v;
            if (v < 0) { sign = "-"; u = (uint32_t)(-u); }
            size_t n = _fmt_uint_buf(tmp, u, 10, 0);
            _emit_padded(buf, size, &pos, sign, tmp, n, width, zero_pad, left_align);
            break;
        }
        case 'u': {
            size_t n = _fmt_uint_buf(tmp, va_arg(ap, uint32_t), 10, 0);
            _emit_padded(buf, size, &pos, NULL, tmp, n, width, zero_pad, left_align);
            break;
        }
        case 'x': {
            size_t n = _fmt_uint_buf(tmp, va_arg(ap, uint32_t), 16, 0);
            _emit_padded(buf, size, &pos, NULL, tmp, n, width, zero_pad, left_align);
            break;
        }
        case 'X': {
            size_t n = _fmt_uint_buf(tmp, va_arg(ap, uint32_t), 16, 1);
            _emit_padded(buf, size, &pos, NULL, tmp, n, width, zero_pad, left_align);
            break;
        }
        case 'p': {
            size_t n = _fmt_uint_buf(tmp, (uint32_t)(uintptr_t)va_arg(ap, void *), 16, 0);
            _emit_padded(buf, size, &pos, "0x", tmp, n, width, zero_pad, left_align);
            break;
        }
        default:
            _emit(buf, size, &pos, '%');
            if (*fmt) _emit(buf, size, &pos, *fmt);
            break;
        }
        if (*fmt) fmt++;
    }
    if (buf && size > 0) {
        buf[pos < size ? pos : size - 1] = '\0';
    }
    return (int)pos;
}

int snprintf(char *buf, size_t size, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int r = vsnprintf(buf, size, fmt, ap);
    va_end(ap);
    return r;
}

int sprintf(char *buf, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int r = vsnprintf(buf, 0x7FFFFFFFu, fmt, ap);
    va_end(ap);
    return r;
}

void term_printf(uint32_t color, const char *fmt, ...) {
    if (!g_os || !g_os->term_print) return;
    char line[128];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof(line), fmt, ap);
    va_end(ap);
    g_os->term_print(line, color);
}

int printf(const char *fmt, ...) {
    if (!g_os || !g_os->term_print) return 0;
    char line[128];
    va_list ap;
    va_start(ap, fmt);
    int r = vsnprintf(line, sizeof(line), fmt, ap);
    va_end(ap);
    g_os->term_print(line, TCOL_WHITE);
    return r;
}

int puts(const char *s) {
    if (!g_os || !g_os->term_print) return EOF;
    g_os->term_print(s ? s : "", TCOL_WHITE);
    return 0;
}

int putchar(int c) {
    if (!g_os || !g_os->term_print) return EOF;
    char s[2];
    s[0] = (char)c;
    s[1] = '\0';
    g_os->term_print(s, TCOL_WHITE);
    return (unsigned char)c;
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
        errno = EINVAL;
        return NULL;
    }

    FILE *f = (FILE *)calloc(1, sizeof(FILE));
    if (!f) { errno = ENOMEM; return NULL; }
    strncpy(f->name, path, sizeof(f->name) - 1);
    f->can_read = can_r;
    f->can_write = can_w;

    if (!trunc) {
        HackFSStat st;
        if (g_os->fs_stat(f->name, &st) == 0) {
            f->cap = st.size > 0 ? st.size : 64;
            f->buf = (uint8_t *)malloc(f->cap);
            if (!f->buf) { free(f); errno = ENOMEM; return NULL; }
            int rd = g_os->fs_read(f->name, f->buf, st.size);
            if (rd < 0) { free(f->buf); free(f); errno = EIO; return NULL; }
            f->len = (size_t)rd;
        } else if (!can_w) {
            free(f);
            errno = ENOENT;
            return NULL;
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

size_t fread(void *ptr, size_t size, size_t nmemb, FILE *stream) {
    if (!stream || !ptr || !stream->can_read || size == 0 || nmemb == 0) return 0;
    size_t want = size * nmemb;
    size_t avail = (stream->pos < stream->len) ? (stream->len - stream->pos) : 0;
    if (want > avail) want = avail;
    size_t items = want / size;
    if (items > 0) {
        memcpy(ptr, stream->buf + stream->pos, items * size);
        stream->pos += items * size;
    }
    return items;
}

size_t fwrite(const void *ptr, size_t size, size_t nmemb, FILE *stream) {
    if (!stream || !ptr || !stream->can_write || size == 0 || nmemb == 0) return 0;
    size_t n = size * nmemb;
    size_t need = stream->pos + n;
    if (need > stream->cap) {
        size_t ncap = stream->cap ? stream->cap * 2 : 256;
        while (ncap < need) ncap *= 2;
        uint8_t *nb = (uint8_t *)realloc(stream->buf, ncap);
        if (!nb) { errno = ENOMEM; return 0; }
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
    if (!stream) return -1;
    long np = 0;
    if (whence == SEEK_SET) np = offset;
    else if (whence == SEEK_CUR) np = (long)stream->pos + offset;
    else if (whence == SEEK_END) np = (long)stream->len + offset;
    else return -1;
    if (np < 0) return -1;
    stream->pos = (size_t)np;
    return 0;
}

long ftell(FILE *stream) {
    return stream ? (long)stream->pos : -1;
}

int fclose(FILE *stream) {
    if (!stream) return EOF;
    int rc = 0;
    if (stream->dirty && stream->can_write && g_os && g_os->fs_write) {
        if (g_os->fs_write(stream->name, stream->buf, (uint32_t)stream->len) != 0) {
            errno = EIO;
            rc = EOF;
        }
    }
    free(stream->buf);
    free(stream);
    return rc;
}

int remove(const char *path) {
    if (!g_os || !g_os->fs_delete || !path) return -1;
    return g_os->fs_delete(path);
}

/* --- stdlib --- */
void abort(void) {
    if (g_os && g_os->term_print) {
        g_os->term_print("[ABORT] Package aborted.", TCOL_RED);
    }
#ifdef HACKLIBC_HOST_TEST
    __builtin_trap();
#else
    for (;;) {}
#endif
}

void exit(int status) {
    (void)status;
    abort();
}

int abs(int x) { return x < 0 ? -x : x; }
long labs(long x) { return x < 0 ? -x : x; }

unsigned long strtoul(const char *nptr, char **endptr, int base) {
    const char *s = nptr;
    while (isspace((uint8_t)*s)) s++;
    int neg = 0;
    if (*s == '-') { neg = 1; s++; }
    else if (*s == '+') { s++; }

    if ((base == 0 || base == 16) && s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) {
        base = 16;
        s += 2;
    } else if (base == 0 && s[0] == '0') {
        base = 8;
    } else if (base == 0) {
        base = 10;
    }

    unsigned long val = 0;
    int any = 0;
    for (;;) {
        unsigned char c = (unsigned char)*s;
        int d = -1;
        if (c >= '0' && c <= '9') d = c - '0';
        else if (c >= 'a' && c <= 'z') d = c - 'a' + 10;
        else if (c >= 'A' && c <= 'Z') d = c - 'A' + 10;
        if (d < 0 || d >= base) break;
        val = val * (unsigned long)base + (unsigned long)d;
        any = 1;
        s++;
    }
    if (endptr) *endptr = (char *)(any ? s : nptr);
    return neg ? (unsigned long)(-(long)val) : val;
}

long strtol(const char *nptr, char **endptr, int base) {
    return (long)strtoul(nptr, endptr, base);
}

int atoi(const char *s) { return (int)strtol(s, NULL, 10); }
long atol(const char *s) { return strtol(s, NULL, 10); }

void srand(uint32_t seed) {
    g_rng_state = seed ? seed : 0x13579BDFu;
}

uint32_t rand(void) {
    g_rng_state = g_rng_state * 1664525u + 1013904223u;
    return (g_rng_state >> 8) & 0x7FFFFFFFu;
}

static void _swap_bytes(uint8_t *a, uint8_t *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        uint8_t t = a[i];
        a[i] = b[i];
        b[i] = t;
    }
}

void qsort(void *base, size_t nmemb, size_t size,
           int (*compar)(const void *, const void *)) {
    uint8_t *b = (uint8_t *)base;
    if (!b || !compar || nmemb < 2 || size == 0) return;
    /* Shellsort: zero recursion, safe on tight OS stacks */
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
        if (cmp < 0) hi = mid;
        else lo = mid + 1;
    }
    return NULL;
}

/* --- time.h --- */
static int _is_leap(int y) { return ((y % 4 == 0) && (y % 100 != 0)) || (y % 400 == 0); }

time_t time(time_t *tloc) {
    if (!g_os || !g_os->rtc_get) {
        if (tloc) *tloc = 0;
        return 0;
    }
    static const uint16_t mdays[12] = { 0,31,59,90,120,151,181,212,243,273,304,334 };
    HackRTC r;
    g_os->rtc_get(&r);
    int32_t days = 0;
    for (int y = 1970; y < (int)r.year; y++) days += _is_leap(y) ? 366 : 365;
    if (r.month >= 1 && r.month <= 12) {
        days += mdays[r.month - 1];
        if (r.month > 2 && _is_leap(r.year)) days++;
    }
    days += (int)r.day - 1;
    time_t t = days * 86400 + (int)r.hour * 3600 + (int)r.min * 60 + (int)r.sec;
    if (tloc) *tloc = t;
    return t;
}

clock_t clock(void) {
    return (g_os && g_os->ticks_ms) ? (clock_t)g_os->ticks_ms() : 0;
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

struct tm *localtime(const time_t *timep) {
    return gmtime(timep);
}

/* --- math.h (pure portable fallbacks) --- */
double fabs(double x) { return x < 0.0 ? -x : x; }

double floor(double x) {
    long long i = (long long)x;
    return (x < (double)i) ? (double)(i - 1) : (double)i;
}

double ceil(double x) {
    long long i = (long long)x;
    return (x > (double)i) ? (double)(i + 1) : (double)i;
}

double fmod(double x, double y) {
    if (y == 0.0) return 0.0;
    long long q = (long long)(x / y);
    return x - (double)q * y;
}

double sqrt(double x) {
    if (x <= 0.0) return 0.0;
    double g = x > 1.0 ? x : 1.0;
    for (int i = 0; i < 24; i++) g = 0.5 * (g + x / g);
    return g;
}

/* --- 32-bit libgcc 64-bit integer division helpers (freestanding) --- */
#if !defined(__x86_64__) && !defined(_WIN64)
uint64_t __udivmoddi4(uint64_t num, uint64_t den, uint64_t *rem_p) {
    uint64_t quot = 0, qbit = 1;
    if (den == 0) { if (rem_p) *rem_p = 0; return 0; }
    while ((int64_t)den >= 0) { den <<= 1; qbit <<= 1; }
    while (qbit) {
        if (den <= num) { num -= den; quot += qbit; }
        den >>= 1;
        qbit >>= 1;
    }
    if (rem_p) *rem_p = num;
    return quot;
}

uint64_t __udivdi3(uint64_t a, uint64_t b) { return __udivmoddi4(a, b, NULL); }
uint64_t __umoddi3(uint64_t a, uint64_t b) { uint64_t r = 0; __udivmoddi4(a, b, &r); return r; }

int64_t __divdi3(int64_t a, int64_t b) {
    int neg = 0;
    uint64_t ua = (a < 0) ? (neg = !neg, (uint64_t)(-a)) : (uint64_t)a;
    uint64_t ub = (b < 0) ? (neg = !neg, (uint64_t)(-b)) : (uint64_t)b;
    uint64_t q = __udivmoddi4(ua, ub, NULL);
    return neg ? -(int64_t)q : (int64_t)q;
}

int64_t __moddi3(int64_t a, int64_t b) {
    int neg = (a < 0);
    uint64_t ua = neg ? (uint64_t)(-a) : (uint64_t)a;
    uint64_t ub = (b < 0) ? (uint64_t)(-b) : (uint64_t)b;
    uint64_t r = 0;
    __udivmoddi4(ua, ub, &r);
    return neg ? -(int64_t)r : (int64_t)r;
}
#endif
