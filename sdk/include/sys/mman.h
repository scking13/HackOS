#ifndef _HACKOS_SYS_MMAN_H
#define _HACKOS_SYS_MMAN_H

#include <stddef.h>

#define PROT_NONE      0x0
#define PROT_READ      0x1
#define PROT_WRITE     0x2
#define PROT_EXEC      0x4

#define MAP_SHARED     0x01
#define MAP_PRIVATE    0x02
#define MAP_ANONYMOUS  0x20
#define MAP_FAILED     ((void *)-1)

int mprotect(void *addr, size_t len, int prot);

#endif /* _HACKOS_SYS_MMAN_H */
