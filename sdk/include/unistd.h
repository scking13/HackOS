#ifndef _HACKOS_UNISTD_H
#define _HACKOS_UNISTD_H

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#define STDIN_FILENO  0
#define STDOUT_FILENO 1
#define STDERR_FILENO 2

#ifndef SEEK_SET
#define SEEK_SET 0
#define SEEK_CUR 1
#define SEEK_END 2
#endif

#define F_OK 0
#define X_OK 1
#define W_OK 2
#define R_OK 4

extern char *optarg;
extern int optind;
extern int opterr;
extern int optopt;

ssize_t read(int fd, void *buf, size_t count);
ssize_t write(int fd, const void *buf, size_t count);
int     close(int fd);
off_t   lseek(int fd, off_t offset, int whence);
int     unlink(const char *path);
int     rmdir(const char *path);
int     access(const char *path, int mode);
char   *getcwd(char *buf, size_t size);
int     chdir(const char *path);
int     isatty(int fd);
unsigned int sleep(unsigned int seconds);
int     usleep(unsigned int usec);
int     getopt(int argc, char *const argv[], const char *optstring);
int     fsync(int fd);
int     ftruncate(int fd, off_t length);
int     execvp(const char *file, char *const argv[]);

#endif /* _HACKOS_UNISTD_H */
