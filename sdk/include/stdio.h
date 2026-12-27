#ifndef _HACKOS_STDIO_H
#define _HACKOS_STDIO_H

#include <stddef.h>
#include <stdarg.h>
#include <stdint.h>

#ifndef NULL
#define NULL ((void *)0)
#endif

#ifndef EOF
#define EOF (-1)
#endif

#ifndef SEEK_SET
#define SEEK_SET 0
#define SEEK_CUR 1
#define SEEK_END 2
#endif

#define BUFSIZ 512
#define _IOFBF 0
#define _IOLBF 1
#define _IONBF 2
#define FILENAME_MAX 64
#define FOPEN_MAX 16
#define L_tmpnam 32

typedef long fpos_t;

typedef struct _hack_file {
    char     name[64];
    uint8_t *buf;
    size_t   len;
    size_t   cap;
    size_t   pos;
    int      dirty;
    int      can_read;
    int      can_write;
    int      is_std;     /* 0=file, 1=stdin, 2=stdout, 3=stderr */
    int      is_tmp;     /* 1=RAM-only tmpfile */
    int      eof_flag;
    int      err_flag;
    int      ungot;      /* -1 if none, else 0..255 */
} FILE;

extern FILE *stdin;
extern FILE *stdout;
extern FILE *stderr;

/* Formatted I/O */
int vsnprintf(char *buf, size_t size, const char *fmt, va_list ap);
int snprintf(char *buf, size_t size, const char *fmt, ...);
int sprintf(char *buf, const char *fmt, ...);
int vsprintf(char *buf, const char *fmt, va_list ap);
int vprintf(const char *fmt, va_list ap);
int printf(const char *fmt, ...);
int vfprintf(FILE *stream, const char *fmt, va_list ap);
int fprintf(FILE *stream, const char *fmt, ...);
int vsscanf(const char *str, const char *fmt, va_list ap);
int sscanf(const char *str, const char *fmt, ...);

/* Character / line I/O */
int   puts(const char *s);
int   putchar(int c);
int   getchar(void);
int   fputs(const char *s, FILE *stream);
int   fputc(int c, FILE *stream);
int   putc(int c, FILE *stream);
int   fgetc(FILE *stream);
int   getc(FILE *stream);
int   ungetc(int c, FILE *stream);
char *fgets(char *s, int size, FILE *stream);

/* File operations */
FILE  *fopen(const char *path, const char *mode);
FILE  *freopen(const char *path, const char *mode, FILE *stream);
FILE  *fdopen(int fd, const char *mode);
FILE  *tmpfile(void);
char  *tmpnam(char *s);
size_t fread(void *ptr, size_t size, size_t nmemb, FILE *stream);
size_t fwrite(const void *ptr, size_t size, size_t nmemb, FILE *stream);
int    fseek(FILE *stream, long offset, int whence);
long   ftell(FILE *stream);
int    fseeko(FILE *stream, long offset, int whence);
long   ftello(FILE *stream);
int    fgetpos(FILE *stream, fpos_t *pos);
int    fsetpos(FILE *stream, const fpos_t *pos);
void   rewind(FILE *stream);
int    fflush(FILE *stream);
int    fclose(FILE *stream);
int    feof(FILE *stream);
int    ferror(FILE *stream);
void   clearerr(FILE *stream);
int    setvbuf(FILE *stream, char *buf, int mode, size_t size);
void   setbuf(FILE *stream, char *buf);
int    remove(const char *path);
int    rename(const char *oldpath, const char *newpath);
void   perror(const char *s);
int    fileno(FILE *stream);

#endif /* _HACKOS_STDIO_H */
