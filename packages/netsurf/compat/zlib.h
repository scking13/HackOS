/* Minimal zlib.h shim for NetSurf utils/hashtable.c (uncompressed Messages) */
#ifndef _HACKOS_ZLIB_H
#define _HACKOS_ZLIB_H

#include <stddef.h>
#include <stdint.h>

#define Z_NULL       0
#define Z_OK         0
#define Z_STREAM_END 1
#define Z_DATA_ERROR (-3)
#define Z_NO_FLUSH   0
#define MAX_WBITS    15

typedef void *(*alloc_func)(void *opaque, unsigned int items, unsigned int size);
typedef void  (*free_func)(void *opaque, void *address);

typedef struct z_stream_s {
    uint8_t     *next_in;
    unsigned int avail_in;
    unsigned long total_in;
    uint8_t     *next_out;
    unsigned int avail_out;
    unsigned long total_out;
    char        *msg;
    void        *state;
    alloc_func   zalloc;
    free_func    zfree;
    void        *opaque;
    int          data_type;
    unsigned long adler;
    unsigned long reserved;
} z_stream;

typedef void *gzFile;

int    inflateInit2(z_stream *strm, int windowBits);
int    inflate(z_stream *strm, int flush);
int    inflateEnd(z_stream *strm);
gzFile gzopen(const char *path, const char *mode);
char  *gzgets(gzFile file, char *buf, int len);
int    gzclose(gzFile file);

#endif /* _HACKOS_ZLIB_H */
