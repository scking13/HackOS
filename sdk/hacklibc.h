/*
 * HackOS 95 - Tier 2 Freestanding Mini C Library (sdk/hacklibc.h)
 * Includes the sdk/include/ standard C shims plus HackABI v1 helpers.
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
#include "hackos_abi.h"

extern const HackABI *g_os;

void hacklibc_init(const HackABI *os);
void term_printf(uint32_t color, const char *fmt, ...);

#endif /* HACKLIBC_H */
