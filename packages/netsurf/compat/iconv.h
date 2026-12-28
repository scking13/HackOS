/* Minimal iconv.h pass-through shim for HackOS NetSurf port */
#ifndef _HACKOS_ICONV_SHIM_H
#define _HACKOS_ICONV_SHIM_H

#include <stddef.h>

typedef void *iconv_t;

iconv_t iconv_open(const char *tocode, const char *fromcode);
size_t  iconv(iconv_t cd, char **inbuf, size_t *inbytesleft, char **outbuf, size_t *outbytesleft);
int     iconv_close(iconv_t cd);

#endif /* _HACKOS_ICONV_SHIM_H */
