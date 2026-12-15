/* A very small test harness: count, print the failures, carry on. */
#ifndef CHECK_H
#define CHECK_H
#include <math.h>
#include <stdio.h>

extern int checks, failures;

#define CHECK(cond)                                                          \
    do {                                                                     \
        checks++;                                                            \
        if (!(cond)) {                                                       \
            failures++;                                                      \
            printf("  FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond);         \
        }                                                                    \
    } while (0)

#define CLOSE(a, b, tol)                                                     \
    do {                                                                     \
        double a_ = (a), b_ = (b);                                           \
        checks++;                                                            \
        if (!(fabs(a_ - b_) <= (tol))) {                                     \
            failures++;                                                      \
            printf("  FAIL %s:%d  %s = %.10g, expected %.10g +- %g\n",       \
                   __FILE__, __LINE__, #a, a_, b_, (double)(tol));           \
        }                                                                    \
    } while (0)
#endif
