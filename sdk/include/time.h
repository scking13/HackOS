#ifndef _HACKOS_TIME_H
#define _HACKOS_TIME_H

#include <stddef.h>
#include <stdint.h>

#if !defined(_TIME_T_DEFINED) && !defined(__time_t_defined)
#define _TIME_T_DEFINED
#define __time_t_defined
typedef int64_t time_t;
#endif

#if !defined(_CLOCK_T_DEFINED) && !defined(__clock_t_defined)
#define _CLOCK_T_DEFINED
#define __clock_t_defined
typedef uint32_t clock_t;
#endif

#define CLOCKS_PER_SEC 1000

struct tm {
    int tm_sec;
    int tm_min;
    int tm_hour;
    int tm_mday;
    int tm_mon;
    int tm_year;
    int tm_wday;
    int tm_yday;
    int tm_isdst;
};

time_t     time(time_t *tloc);
clock_t    clock(void);
double     difftime(time_t time1, time_t time0);
time_t     mktime(struct tm *tm);
struct tm *gmtime(const time_t *timep);
struct tm *localtime(const time_t *timep);
size_t     strftime(char *s, size_t max, const char *format, const struct tm *tm);

#endif /* _HACKOS_TIME_H */
