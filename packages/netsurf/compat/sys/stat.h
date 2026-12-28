/* HackOS NetSurf compat sys/stat.h wrapper: adds POSIX permission bits & lstat */
#ifndef _HACKOS_NS_COMPAT_SYS_STAT_H
#define _HACKOS_NS_COMPAT_SYS_STAT_H

#include_next <sys/stat.h>

#ifndef S_IRWXU
#define S_IRWXU 0700
#endif
#ifndef S_IRUSR
#define S_IRUSR 0400
#endif
#ifndef S_IWUSR
#define S_IWUSR 0200
#endif
#ifndef S_IXUSR
#define S_IXUSR 0100
#endif
#ifndef S_IRGRP
#define S_IRGRP 0040
#endif
#ifndef S_IROTH
#define S_IROTH 0004
#endif

int lstat(const char *path, struct stat *buf);

#endif /* _HACKOS_NS_COMPAT_SYS_STAT_H */
