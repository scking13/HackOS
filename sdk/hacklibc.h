/*
 * HackOS 95 - Tier 2 Freestanding Mini C Library (sdk/hacklibc.h)
 * Includes sdk/include/ standard C + POSIX shims plus HackABI v1 helpers.
 */
#ifndef HACKLIBC_H
#define HACKLIBC_H

#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <time.h>
#include <errno.h>
#include <setjmp.h>
#include "hackos_abi.h"

extern const HackABI *g_os;
extern jmp_buf g_exit_jmp;
extern int g_exit_armed;
extern int g_exit_code;

void hacklibc_init(const HackABI *os);
void hacklibc_flush_stdio(void);
void hacklibc_shutdown_cli(void);
void term_printf(uint32_t color, const char *fmt, ...);

#endif /* HACKLIBC_H */
