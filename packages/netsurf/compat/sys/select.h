/* Minimal sys/select.h shim for HackOS NetSurf port */
#ifndef _HACKOS_SYS_SELECT_H
#define _HACKOS_SYS_SELECT_H

#include <sys/time.h>
#include <stdint.h>

#ifndef FD_SETSIZE
#define FD_SETSIZE 32
#endif

typedef struct {
    uint32_t fds_bits[1];
} fd_set;

#define FD_ZERO(s)    do { (s)->fds_bits[0] = 0u; } while (0)
#define FD_SET(fd,s)  do { if ((fd) >= 0 && (fd) < 32) (s)->fds_bits[0] |= (1u << (fd)); } while (0)
#define FD_CLR(fd,s)  do { if ((fd) >= 0 && (fd) < 32) (s)->fds_bits[0] &= ~(1u << (fd)); } while (0)
#define FD_ISSET(fd,s) (((fd) >= 0 && (fd) < 32) ? (((s)->fds_bits[0] & (1u << (fd))) != 0) : 0)

int select(int nfds, fd_set *rfds, fd_set *wfds, fd_set *efds, struct timeval *timeout);

#endif /* _HACKOS_SYS_SELECT_H */
