#ifndef _HACKOS_STDLIB_H
#define _HACKOS_STDLIB_H

#include <stddef.h>
#include <stdint.h>

#ifndef NULL
#define NULL ((void *)0)
#endif

#define EXIT_SUCCESS 0
#define EXIT_FAILURE 1
#define RAND_MAX     0x7FFFFFFF

typedef struct { int quot; int rem; } div_t;
typedef struct { long quot; long rem; } ldiv_t;
typedef struct { long long quot; long long rem; } lldiv_t;

void *malloc(size_t size);
void *calloc(size_t count, size_t size);
void *realloc(void *ptr, size_t size);
void *reallocarray(void *ptr, size_t nmemb, size_t size);
void  free(void *ptr);

void  abort(void) __attribute__((noreturn));
void  exit(int status) __attribute__((noreturn));
void  _Exit(int status) __attribute__((noreturn));
int   atexit(void (*func)(void));

int   abs(int x);
long  labs(long x);
long long llabs(long long x);
div_t   div(int numer, int denom);
ldiv_t  ldiv(long numer, long denom);
lldiv_t lldiv(long long numer, long long denom);

int                atoi(const char *s);
long               atol(const char *s);
long long          atoll(const char *s);
double             atof(const char *s);
long               strtol(const char *nptr, char **endptr, int base);
unsigned long      strtoul(const char *nptr, char **endptr, int base);
long long          strtoll(const char *nptr, char **endptr, int base);
unsigned long long strtoull(const char *nptr, char **endptr, int base);
double             strtod(const char *nptr, char **endptr);
float              strtof(const char *nptr, char **endptr);
long double        strtold(const char *nptr, char **endptr);

void     srand(unsigned int seed);
int      rand(void);
char    *getenv(const char *name);
int      system(const char *command);

void  qsort(void *base, size_t nmemb, size_t size,
            int (*compar)(const void *, const void *));
void *bsearch(const void *key, const void *base, size_t nmemb, size_t size,
              int (*compar)(const void *, const void *));

#endif /* _HACKOS_STDLIB_H */
