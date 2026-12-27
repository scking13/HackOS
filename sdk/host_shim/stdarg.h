/* Host-only freestanding stdarg.h for tools/build_repo.py --host-test */
#ifndef _HACKOS_HOST_STDARG_H
#define _HACKOS_HOST_STDARG_H

typedef __builtin_va_list va_list;
typedef __builtin_va_list __gnuc_va_list;

#define va_start(v, l) __builtin_va_start(v, l)
#define va_end(v)      __builtin_va_end(v)
#define va_arg(v, l)   __builtin_va_arg(v, l)
#define va_copy(d, s)  __builtin_va_copy(d, s)

#endif /* _HACKOS_HOST_STDARG_H */
