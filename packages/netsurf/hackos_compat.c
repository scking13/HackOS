/*
 * HackOS 95 - Minimal compatibility shims for upstream NetSurf 3.11.
 *
 * Only implements symbols NOT already provided by sdk/hacklibc.c or
 * NetSurf's own utils/utils.c fallbacks.
 */
#include "hacklibc.h"
#include <sys/stat.h>
#include <sys/select.h>
#include <unistd.h>
#include <zlib.h>
#include <iconv.h>

/* --- Minimal iconv pass-through (UTF-8 / ASCII / Latin-1) --- */
iconv_t iconv_open(const char *tocode, const char *fromcode) {
    (void)tocode; (void)fromcode;
    return (iconv_t)1;
}

size_t iconv(iconv_t cd, char **inbuf, size_t *inbytesleft, char **outbuf, size_t *outbytesleft) {
    (void)cd;
    if (!inbuf || !*inbuf || !inbytesleft || !outbuf || !*outbuf || !outbytesleft) {
        return 0;
    }
    size_t n = (*inbytesleft < *outbytesleft) ? *inbytesleft : *outbytesleft;
    if (n > 0) {
        memcpy(*outbuf, *inbuf, n);
        *inbuf += n;
        *inbytesleft -= n;
        *outbuf += n;
        *outbytesleft -= n;
    }
    if (*inbytesleft > 0) {
        errno = E2BIG;
        return (size_t)-1;
    }
    return 0;
}

int iconv_close(iconv_t cd) {
    (void)cd;
    return 0;
}

/* --- Assertion failure helper (avoids local `bool abort` clash) --- */
void hackos_ns_assert_fail(const char *expr, const char *file, int line) {
    (void)expr; (void)file; (void)line;
    abort();
}

/* --- Minimal zlib stubs (Messages are embedded uncompressed) --- */
int inflateInit2(z_stream *strm, int windowBits) {
    (void)strm;
    (void)windowBits;
    return Z_DATA_ERROR;
}

int inflate(z_stream *strm, int flush) {
    (void)strm;
    (void)flush;
    return Z_DATA_ERROR;
}

int inflateEnd(z_stream *strm) {
    (void)strm;
    return Z_OK;
}

gzFile gzopen(const char *path, const char *mode) {
    return (gzFile)fopen(path, mode ? mode : "rb");
}

char *gzgets(gzFile file, char *buf, int len) {
    if (!file || !buf || len <= 0) return NULL;
    return fgets(buf, len, (FILE *)file);
}

int gzclose(gzFile file) {
    if (!file) return -1;
    return fclose((FILE *)file);
}

/* --- Minimal select() stub --- */
int select(int nfds, fd_set *rfds, fd_set *wfds, fd_set *efds, struct timeval *timeout) {
    (void)nfds;
    (void)rfds;
    (void)wfds;
    (void)efds;
    (void)timeout;
    return 0;
}

/* --- POSIX helpers occasionally referenced by NetSurf / libnsutils --- */
int lstat(const char *path, struct stat *buf) {
    return stat(path, buf);
}

struct tm *gmtime_r(const time_t *timep, struct tm *result) {
    struct tm *t = gmtime(timep);
    if (!t || !result) return NULL;
    *result = *t;
    return result;
}

struct tm *localtime_r(const time_t *timep, struct tm *result) {
    struct tm *t = localtime(timep);
    if (!t || !result) return NULL;
    *result = *t;
    return result;
}

char *ctime(const time_t *timep) {
    static char buf[32];
    static const char *wdays[] = {"Sun","Mon","Tue","Wed","Thu","Fri","Sat"};
    static const char *mons[]  = {"Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"};
    struct tm *t = localtime(timep);
    if (!t) return "Thu Jan 01 00:00:00 1970\n";
    int wd = (t->tm_wday >= 0 && t->tm_wday < 7) ? t->tm_wday : 0;
    int mo = (t->tm_mon >= 0 && t->tm_mon < 12) ? t->tm_mon : 0;
    snprintf(buf, sizeof(buf), "%s %s %2d %02d:%02d:%02d %d\n",
             wdays[wd], mons[mo], t->tm_mday, t->tm_hour, t->tm_min, t->tm_sec, t->tm_year + 1900);
    return buf;
}

ssize_t pread(int fd, void *buf, size_t count, off_t offset) {
    off_t cur = lseek(fd, 0, SEEK_CUR);
    if (cur < 0) return -1;
    if (lseek(fd, offset, SEEK_SET) < 0) return -1;
    ssize_t r = read(fd, buf, count);
    lseek(fd, cur, SEEK_SET);
    return r;
}

ssize_t pwrite(int fd, const void *buf, size_t count, off_t offset) {
    off_t cur = lseek(fd, 0, SEEK_CUR);
    if (cur < 0) return -1;
    if (lseek(fd, offset, SEEK_SET) < 0) return -1;
    ssize_t w = write(fd, buf, count);
    lseek(fd, cur, SEEK_SET);
    return w;
}

int fnmatch(const char *pattern, const char *string, int flags) {
    (void)flags;
    if (!pattern || !string) return 1;
    while (*pattern && *string) {
        if (*pattern == '*') {
            pattern++;
            if (!*pattern) return 0;
            while (*string) {
                if (fnmatch(pattern, string, 0) == 0) return 0;
                string++;
            }
            return 1;
        } else if (*pattern == '?' || *pattern == *string) {
            pattern++;
            string++;
        } else {
            return 1;
        }
    }
    while (*pattern == '*') pattern++;
    return (*pattern == '\0' && *string == '\0') ? 0 : 1;
}

#ifndef HAVE_STRFTIME
/* Upstream NetSurf calls strftime in a few non-critical places */
#endif

#if defined(__MINGW32__) || defined(__MINGW64__) || defined(HACKLIBC_HOST_TEST)
/* Extra compiler-emitted helpers if needed on -nostdlib host DLL */
#endif
