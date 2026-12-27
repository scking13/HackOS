/*
 * HackOS 95 - Freestanding stdio.h shim (backed by sdk/hacklibc.c)
 */
#ifndef _HACKOS_STDIO_H
#define _HACKOS_STDIO_H

#include <stddef.h>
#include <stdarg.h>
#include <stdint.h>

#define EOF      (-1)
#define SEEK_SET 0
#define SEEK_CUR 1
#define SEEK_END 2

typedef struct _hackos_file {
    char     name[32];
    uint8_t *buf;
    size_t   len;
    size_t   cap;
    size_t   pos;
    int      dirty;
    int      can_read;
    int      can_write;
} FILE;

int vsnprintf(char *buf, size_t size, const char *fmt, va_list ap);
int snprintf(char *buf, size_t size, const char *fmt, ...);
int sprintf(char *buf, const char *fmt, ...);
int printf(const char *fmt, ...);
int puts(const char *s);
int putchar(int c);

FILE  *fopen(const char *path, const char *mode);
size_t fread(void *ptr, size_t size, size_t nmemb, FILE *stream);
size_t fwrite(const void *ptr, size_t size, size_t nmemb, FILE *stream);
int    fseek(FILE *stream, long offset, int whence);
long   ftell(FILE *stream);
int    fclose(FILE *stream);
int    remove(const char *path);

#endif /* _HACKOS_STDIO_H */
