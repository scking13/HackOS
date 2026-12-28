#ifndef _HACKOS_NETDB_H
#define _HACKOS_NETDB_H

#include <sys/socket.h>

struct hostent {
    char  *h_name;
    char **h_aliases;
    int    h_addrtype;
    int    h_length;
    char **h_addr_list;
};

#define h_addr h_addr_list[0]

struct hostent *gethostbyname(const char *name);

#endif /* _HACKOS_NETDB_H */
