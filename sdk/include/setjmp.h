#ifndef _HACKOS_SETJMP_H
#define _HACKOS_SETJMP_H

#include <stdint.h>

#if defined(_WIN64) || defined(__x86_64__)
typedef uint64_t jmp_buf[16];
#else
typedef uint32_t jmp_buf[8];
#endif

int  setjmp(jmp_buf env);
void longjmp(jmp_buf env, int val) __attribute__((noreturn));

#endif /* _HACKOS_SETJMP_H */
