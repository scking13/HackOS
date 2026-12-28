#ifndef _HACKOS_DIRENT_H
#define _HACKOS_DIRENT_H

#include <stdint.h>

#define DT_UNKNOWN 0
#define DT_DIR     4
#define DT_REG     8

struct dirent {
    uint32_t d_ino;
    uint8_t  d_type;
    char     d_name[256];
};

typedef struct _HACK_DIR {
    uint32_t index;
    int      open;
    struct dirent ent;
} DIR;

DIR           *opendir(const char *name);
struct dirent *readdir(DIR *dirp);
int            closedir(DIR *dirp);
void           rewinddir(DIR *dirp);

#endif /* _HACKOS_DIRENT_H */
