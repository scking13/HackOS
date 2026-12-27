/*
 * HackOS 95 - Tier 2 Freestanding Mini C Library (sdk/hacklibc.c)
 */
#include "hacklibc.h"

const HackABI *g_os = 0;
static uint32_t g_rng_state = 0x13579BDFu;

void hacklibc_init(const HackABI *os) {
    g_os = os;
    if (os && os->ticks_ms) {
        g_rng_state = os->ticks_ms() | 0x9E3779B9u;
    }
}

void *malloc(size_t size) {
    return (g_os && g_os->alloc) ? g_os->alloc((uint32_t)size) : 0;
}

void *calloc(size_t count, size_t size) {
    uint32_t total = (uint32_t)(count * size);
    void *p = malloc(total);
    if (p) memset(p, 0, total);
    return p;
}

void *realloc(void *ptr, size_t size) {
    return (g_os && g_os->realloc) ? g_os->realloc(ptr, (uint32_t)size) : 0;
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

size_t strlen(const char *s) {
    size_t n = 0;
    while (s && s[n]) n++;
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

static void _emit(char *buf, size_t size, size_t *pos, char ch) {
    if (buf && *pos + 1 < size) buf[*pos] = ch;
    (*pos)++;
}

static void _emit_uint(char *buf, size_t size, size_t *pos, uint32_t v, uint32_t base, int upper) {
    char tmp[16];
    const char *digs = upper ? "0123456789ABCDEF" : "0123456789abcdef";
    int n = 0;
    if (v == 0) {
        tmp[n++] = '0';
    } else {
        while (v > 0 && n < 15) {
            tmp[n++] = digs[v % base];
            v /= base;
        }
    }
    while (n > 0) _emit(buf, size, pos, tmp[--n]);
}

int vsnprintf(char *buf, size_t size, const char *fmt, va_list ap) {
    size_t pos = 0;
    while (*fmt) {
        if (*fmt != '%') {
            _emit(buf, size, &pos, *fmt++);
            continue;
        }
        fmt++;
        switch (*fmt) {
        case '%': _emit(buf, size, &pos, '%'); break;
        case 'c': _emit(buf, size, &pos, (char)va_arg(ap, int)); break;
        case 's': {
            const char *s = va_arg(ap, const char *);
            if (!s) s = "(null)";
            while (*s) _emit(buf, size, &pos, *s++);
            break;
        }
        case 'd':
        case 'i': {
            int32_t v = va_arg(ap, int32_t);
            uint32_t u = (uint32_t)v;
            if (v < 0) { _emit(buf, size, &pos, '-'); u = (uint32_t)(-v); }
            _emit_uint(buf, size, &pos, u, 10, 0);
            break;
        }
        case 'u': _emit_uint(buf, size, &pos, va_arg(ap, uint32_t), 10, 0); break;
        case 'x': _emit_uint(buf, size, &pos, va_arg(ap, uint32_t), 16, 0); break;
        case 'X': _emit_uint(buf, size, &pos, va_arg(ap, uint32_t), 16, 1); break;
        default:
            _emit(buf, size, &pos, '%');
            _emit(buf, size, &pos, *fmt);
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

void term_printf(uint32_t color, const char *fmt, ...) {
    if (!g_os || !g_os->term_print) return;
    char line[128];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof(line), fmt, ap);
    va_end(ap);
    g_os->term_print(line, color);
}

void srand(uint32_t seed) {
    g_rng_state = seed ? seed : 0x13579BDFu;
}

uint32_t rand(void) {
    g_rng_state = g_rng_state * 1664525u + 1013904223u;
    return (g_rng_state >> 8) & 0x7FFFFFFFu;
}
