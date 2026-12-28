#ifndef _HACKOS_ERRNO_H
#define _HACKOS_ERRNO_H

#ifdef errno
#undef errno
#endif
extern int errno;

#define EPERM   1
#define ENOENT  2
#define EIO     5
#define EBADF   9
#define ENOMEM  12
#define EACCES  13
#define EEXIST  17
#define ENOTDIR 20
#define EISDIR  21
#define EINVAL  22
#define ENOSPC  28
#define EDOM    33
#define ERANGE  34
#define ENOTSUP      95
#define EAFNOSUPPORT 97
#define ECONNREFUSED 111

#endif /* _HACKOS_ERRNO_H */
