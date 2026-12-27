#ifndef _HACKOS_SYS_STAT_H
#define _HACKOS_SYS_STAT_H

#include <sys/types.h>
#include <time.h>

#define S_IFMT   0xF000u
#define S_IFDIR  0x4000u
#define S_IFREG  0x8000u
#define S_IFCHR  0x2000u

#define S_ISDIR(m) (((m) & S_IFMT) == S_IFDIR)
#define S_ISREG(m) (((m) & S_IFMT) == S_IFREG)
#define S_ISCHR(m) (((m) & S_IFMT) == S_IFCHR)

struct stat {
    dev_t    st_dev;
    ino_t    st_ino;
    mode_t   st_mode;
    nlink_t  st_nlink;
    uid_t    st_uid;
    gid_t    st_gid;
    off_t    st_size;
    time_t   st_atime;
    time_t   st_mtime;
    time_t   st_ctime;
};

int stat(const char *path, struct stat *buf);
int fstat(int fd, struct stat *buf);
int mkdir(const char *path, mode_t mode);
int chmod(const char *path, mode_t mode);

#endif /* _HACKOS_SYS_STAT_H */
