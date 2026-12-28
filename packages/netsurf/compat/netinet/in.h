/* Minimal netinet/in.h shim for HackOS NetSurf port */
#ifndef _HACKOS_NETINET_IN_H
#define _HACKOS_NETINET_IN_H

#include <sys/socket.h>
#include <arpa/inet.h>

#ifndef INADDR_ANY
#define INADDR_ANY  ((uint32_t)0x00000000u)
#endif
#ifndef INADDR_NONE
#define INADDR_NONE ((uint32_t)0xFFFFFFFFu)
#endif
#ifndef INET_ADDRSTRLEN
#define INET_ADDRSTRLEN 16
#endif
#ifndef AF_INET6
#define AF_INET6 10
#endif

#endif /* _HACKOS_NETINET_IN_H */
