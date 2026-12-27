/*
 * HackOS 95 - Freestanding errno.h shim
 */
#ifndef _HACKOS_ERRNO_H
#define _HACKOS_ERRNO_H

#ifdef errno
#undef errno
#endif
extern int errno;

#define ENOENT 2
#define EIO    5
#define ENOMEM 12
#define EINVAL 22
#define EDOM   33
#define ERANGE 34

#endif /* _HACKOS_ERRNO_H */
