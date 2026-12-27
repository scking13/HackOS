/*
 * HackOS 95 - Tier 2 Freestanding Mini C Library (sdk/hacklibc.h)
 * Maps standard C memory, string, formatting, and PRNG routines onto HackABI v1.
 */
#ifndef HACKLIBC_H
#define HACKLIBC_H

#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include "hackos_abi.h"

extern const HackABI *g_os;

void hacklibc_init(const HackABI *os);

void *malloc(size_t size);
void *calloc(size_t count, size_t size);
void *realloc(void *ptr, size_t size);
void  free(void *ptr);

void *memcpy(void *dst, const void *src, size_t n);
void *memmove(void *dst, const void *src, size_t n);
void *memset(void *dst, int c, size_t n);
int   memcmp(const void *a, const void *b, size_t n);

size_t strlen(const char *s);
char  *strcpy(char *dst, const char *src);
char  *strncpy(char *dst, const char *src, size_t n);
int    strcmp(const char *a, const char *b);
int    strncmp(const char *a, const char *b, size_t n);

int  vsnprintf(char *buf, size_t size, const char *fmt, va_list ap);
int  snprintf(char *buf, size_t size, const char *fmt, ...);
void term_printf(uint32_t color, const char *fmt, ...);

void     srand(uint32_t seed);
uint32_t rand(void);

#endif /* HACKLIBC_H */
