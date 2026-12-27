/*
 * HackOS 95 - Freestanding stdlib.h shim (backed by sdk/hacklibc.c)
 */
#ifndef _HACKOS_STDLIB_H
#define _HACKOS_STDLIB_H

#include <stddef.h>
#include <stdint.h>

#ifndef NULL
#define NULL ((void *)0)
#endif

#define RAND_MAX 0x7FFFFFFF

void *malloc(size_t size);
void *calloc(size_t count, size_t size);
void *realloc(void *ptr, size_t size);
void  free(void *ptr);

void abort(void);
void exit(int status);

int           atoi(const char *s);
long          atol(const char *s);
long          strtol(const char *nptr, char **endptr, int base);
unsigned long strtoul(const char *nptr, char **endptr, int base);

int  abs(int x);
long labs(long x);

void     srand(uint32_t seed);
uint32_t rand(void);

void  qsort(void *base, size_t nmemb, size_t size,
            int (*compar)(const void *, const void *));
void *bsearch(const void *key, const void *base, size_t nmemb, size_t size,
              int (*compar)(const void *, const void *));

#endif /* _HACKOS_STDLIB_H */
