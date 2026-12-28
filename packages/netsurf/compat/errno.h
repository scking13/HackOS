/* HackOS NetSurf compat errno.h wrapper: adds POSIX errno codes missing in sdk/include/errno.h */
#ifndef _HACKOS_NS_COMPAT_ERRNO_H
#define _HACKOS_NS_COMPAT_ERRNO_H

#include_next <errno.h>

#ifndef E2BIG
#define E2BIG 7
#endif
#ifndef EILSEQ
#define EILSEQ 84
#endif
#ifndef EAFNOSUPPORT
#define EAFNOSUPPORT 97
#endif
#ifndef ECONNREFUSED
#define ECONNREFUSED 111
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

#endif /* _HACKOS_NS_COMPAT_ERRNO_H */
