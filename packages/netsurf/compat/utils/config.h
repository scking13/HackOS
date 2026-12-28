/*
 * HackOS 95 compat override for NetSurf's utils/config.h
 */
#ifndef NETSURF_UTILS_CONFIG_H_
#define NETSURF_UTILS_CONFIG_H_

#include <stddef.h>
#include <errno.h>

/* Extra POSIX errno values not yet in sdk/include/errno.h */
#ifndef EAFNOSUPPORT
#define EAFNOSUPPORT 97
#endif
#ifndef EAGAIN
#define EAGAIN 11
#endif
#ifndef EWOULDBLOCK
#define EWOULDBLOCK EAGAIN
#endif
#ifndef EINTR
#define EINTR 4
#endif
#ifndef ENAMETOOLONG
#define ENAMETOOLONG 36
#endif
#ifndef EXDEV
#define EXDEV 18
#endif
#ifndef ENFILE
#define ENFILE 23
#endif
#ifndef EMFILE
#define EMFILE 24
#endif
#ifndef EPIPE
#define EPIPE 32
#endif
#ifndef ELOOP
#define ELOOP 40
#endif

/* Features provided by HackOS sdk/hacklibc.c */
#define HAVE_STRNDUP
#define HAVE_STRTOULL
#define HAVE_MKDIR
#define HAVE_POSIX_INET_HEADERS
#define HAVE_INETATON
#define NO_IPV6

/* Features provided by NetSurf utils/utils.c fallback implementations */
#undef HAVE_STRCASESTR
char *strcasestr(const char *haystack, const char *needle);

#undef HAVE_STRCHRNUL
char *strchrnul(const char *s, int c);

#undef HAVE_STRPTIME
#undef HAVE_STRFTIME
#undef HAVE_SYS_SELECT
#undef HAVE_INETPTON
#undef HAVE_UTSNAME

#undef HAVE_REALPATH
char *realpath(const char *path, char *resolved_path);

#undef HAVE_SIGPIPE
#undef HAVE_STDOUT
#undef HAVE_MMAP
#undef WITH_MMAP
#undef HAVE_SCANDIR
#undef HAVE_DIRFD
#undef HAVE_UNLINKAT
#undef HAVE_FSTATAT
#undef HAVE_REGEX
#undef HAVE_EXECINFO

#ifndef NETSURF_BUILTIN_LOG_FILTER
#define NETSURF_BUILTIN_LOG_FILTER "(level:WARNING || cat:jserrors)"
#endif
#ifndef NETSURF_BUILTIN_VERBOSE_FILTER
#define NETSURF_BUILTIN_VERBOSE_FILTER "(level:VERBOSE || cat:jserrors)"
#endif

#endif /* NETSURF_UTILS_CONFIG_H_ */
