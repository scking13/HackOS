#ifndef _HACKOS_MATH_H
#define _HACKOS_MATH_H

#define HUGE_VAL  (__builtin_huge_val())
#define INFINITY  (__builtin_inff())
#define NAN       (__builtin_nanf(""))
#define M_E       2.71828182845904523536
#define M_PI      3.14159265358979323846
#define M_PI_2    1.57079632679489661923
#define M_LN2     0.69314718055994530942
#define M_LN10    2.30258509299404568402

#define isnan(x)    ((x) != (x))
#define isinf(x)    ((x) == HUGE_VAL || (x) == -HUGE_VAL)
#define isfinite(x) (!isnan(x) && !isinf(x))

double fabs(double x);
double floor(double x);
double ceil(double x);
double trunc(double x);
double round(double x);
double fmod(double x, double y);
double sqrt(double x);
double sin(double x);
double cos(double x);
double tan(double x);
double asin(double x);
double acos(double x);
double atan(double x);
double atan2(double y, double x);
double sinh(double x);
double cosh(double x);
double tanh(double x);
double exp(double x);
double log(double x);
double log10(double x);
double log2(double x);
double pow(double x, double y);
double cbrt(double x);
double copysign(double x, double y);
double hypot(double x, double y);
double expm1(double x);
double log1p(double x);
double ldexp(double x, int exp);
double frexp(double x, int *exp);
double modf(double x, double *iptr);

float fabsf(float x);
float floorf(float x);
float ceilf(float x);
float fmodf(float x, float y);
float sqrtf(float x);
float powf(float x, float y);

#endif /* _HACKOS_MATH_H */
