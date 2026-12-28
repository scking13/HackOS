#ifndef _HACKOS_ARPA_INET_H
#define _HACKOS_ARPA_INET_H

#include <stdint.h>
#include <sys/socket.h>

static inline uint16_t htons(uint16_t v) {
    return (uint16_t)((v >> 8) | (v << 8));
}
static inline uint16_t ntohs(uint16_t v) { return htons(v); }
static inline uint32_t htonl(uint32_t v) {
    return ((v & 0x000000FFu) << 24) |
           ((v & 0x0000FF00u) << 8)  |
           ((v & 0x00FF0000u) >> 8)  |
           ((v & 0xFF000000u) >> 24);
}
static inline uint32_t ntohl(uint32_t v) { return htonl(v); }

int      inet_aton(const char *cp, struct in_addr *inp);
uint32_t inet_addr(const char *cp);

#endif /* _HACKOS_ARPA_INET_H */
