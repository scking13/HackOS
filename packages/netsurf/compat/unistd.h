/* HackOS NetSurf compat unistd.h wrapper: adds pread/pwrite prototypes */
#ifndef _HACKOS_NS_COMPAT_UNISTD_H
#define _HACKOS_NS_COMPAT_UNISTD_H

#include_next <unistd.h>

ssize_t pread(int fd, void *buf, size_t count, off_t offset);
ssize_t pwrite(int fd, const void *buf, size_t count, off_t offset);

#endif /* _HACKOS_NS_COMPAT_UNISTD_H */
