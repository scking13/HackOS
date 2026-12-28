/* HackOS NetSurf compat assert.h: avoids local `bool abort` shadowing abort() */
#ifndef _HACKOS_NS_COMPAT_ASSERT_H
#define _HACKOS_NS_COMPAT_ASSERT_H

#ifdef NDEBUG
#define assert(expr) ((void)0)
#else
void hackos_ns_assert_fail(const char *expr, const char *file, int line);
#define assert(expr) do { if (!(expr)) hackos_ns_assert_fail(#expr, __FILE__, __LINE__); } while (0)
#endif

#endif /* _HACKOS_NS_COMPAT_ASSERT_H */
