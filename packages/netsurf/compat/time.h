/* HackOS NetSurf compat time.h wrapper: adds ctime/gmtime_r/localtime_r */
#ifndef _HACKOS_NS_COMPAT_TIME_H
#define _HACKOS_NS_COMPAT_TIME_H

#include_next <time.h>

char      *ctime(const time_t *timep);
struct tm *gmtime_r(const time_t *timep, struct tm *result);
struct tm *localtime_r(const time_t *timep, struct tm *result);

#endif /* _HACKOS_NS_COMPAT_TIME_H */
