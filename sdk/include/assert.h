/*
 * HackOS 95 - Freestanding assert.h shim
 */
#ifndef _HACKOS_ASSERT_H
#define _HACKOS_ASSERT_H

#include <stdlib.h>

#ifdef NDEBUG
#define assert(expr) ((void)0)
#else
#define assert(expr) do { if (!(expr)) abort(); } while (0)
#endif

#endif /* _HACKOS_ASSERT_H */
