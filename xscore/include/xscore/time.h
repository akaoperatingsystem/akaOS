#ifndef XSCORE_TIME_H
#define XSCORE_TIME_H

#include <stdint.h>

/* Seconds since 1970-01-01 00:00:00 UTC from the platform wall clock.
 * Returns zero when the platform has no readable real-time clock. */
uint64_t xscore_time_epoch_seconds(void);

/* Divide a 64-bit unsigned integer by a 32-bit divisor without compiler-rt
 * 64-bit libcalls on 32-bit freestanding kernels. */
static inline uint64_t xscore_divide_u64_u32(uint64_t dividend, uint32_t divisor,
                                             uint32_t *remainder_out) {
    if (divisor == 0U) {
        if (remainder_out) *remainder_out = 0U;
        return UINT64_MAX;
    }
#if __SIZEOF_POINTER__ >= 8
    uint64_t quotient = dividend / divisor;
    if (remainder_out) *remainder_out = (uint32_t)(dividend % divisor);
    return quotient;
#else
    uint64_t quotient = 0U;
    uint64_t remainder = 0U;
    for (int bit = 63; bit >= 0; --bit) {
        remainder = (remainder << 1) |
                    ((dividend >> (uint32_t)bit) & UINT64_C(1));
        if (remainder >= divisor) {
            remainder -= divisor;
            quotient |= UINT64_C(1) << (uint32_t)bit;
        }
    }
    if (remainder_out) *remainder_out = (uint32_t)remainder;
    return quotient;
#endif
}

#endif
