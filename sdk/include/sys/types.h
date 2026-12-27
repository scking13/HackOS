#ifndef _HACKOS_SYS_TYPES_H
#define _HACKOS_SYS_TYPES_H

#include <stddef.h>
#include <stdint.h>

#if !defined(_OFF_T_DEFINED)
#define _OFF_T_DEFINED
typedef long off_t;
#endif

#if !defined(_SSIZE_T_DEFINED)
#define _SSIZE_T_DEFINED
typedef long ssize_t;
#endif

typedef uint32_t mode_t;
typedef int32_t  pid_t;
typedef uint32_t uid_t;
typedef uint32_t gid_t;
typedef uint32_t dev_t;
typedef uint32_t ino_t;
typedef uint32_t nlink_t;

#endif /* _HACKOS_SYS_TYPES_H */
