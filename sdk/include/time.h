/*
 * HackOS 95 - Freestanding time.h shim (backed by g_os->rtc_get / ticks_ms)
 */
#ifndef _HACKOS_TIME_H
#define _HACKOS_TIME_H

#include <stdint.h>

#if !defined(_TIME_T_DEFINED) && !defined(__time_t_defined)
typedef int32_t  time_t;
#define _TIME_T_DEFINED
#define __time_t_defined
#endif
typedef uint32_t clock_t;

#define CLOCKS_PER_SEC 1000u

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
struct tm *gmtime(const time_t *timep);
struct tm *localtime(const time_t *timep);

#endif /* _HACKOS_TIME_H */
