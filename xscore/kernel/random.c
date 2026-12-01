#include <xscore/random.h>
#include <xscore/smp.h>
#include <xscore/time.h>
#include <xscore/timer.h>
#include <akaos/errno.h>
#include <stddef.h>
#include <stdint.h>

static xscore_spinlock_t random_lock = XSCORE_SPINLOCK_INIT;
static uint64_t random_state[2];
static int random_seeded = 0;

static uint64_t splitmix64_next(uint64_t *x) {
    uint64_t z = (*x += UINT64_C(0x9e3779b97f4a7c15));
    z = (z ^ (z >> 30U)) * UINT64_C(0xbf58476d1ce4e5b9);
    z = (z ^ (z >> 27U)) * UINT64_C(0x94d049bb133111eb);
    return z ^ (z >> 31U);
}

static uint64_t read_hardware_cycle_entropy(void) {
#if defined(__x86_64__) || defined(__i386__)
    uint32_t lo = 0U, hi = 0U;
    __asm__ volatile("rdtsc" : "=a"(lo), "=d"(hi));
    return ((uint64_t)hi << 32U) | (uint64_t)lo;
#elif defined(__aarch64__)
    uint64_t cnt = 0U;
    __asm__ volatile("mrs %0, cntvct_el0" : "=r"(cnt));
    return cnt;
#elif defined(__riscv) && (__riscv_xlen == 64)
    uint64_t cycles = 0U;
    __asm__ volatile("rdtime %0" : "=r"(cycles));
    return cycles;
#else
    return 0U;
#endif
}

static uint64_t xorshift128plus_next_locked(void) {
    if (!random_seeded) {
        uint64_t seed = UINT64_C(0x5a4f3b2c1d0e9f8a);
        seed ^= read_hardware_cycle_entropy();
        seed ^= xscore_timer_ticks() * UINT64_C(0x9e3779b97f4a7c15);
        seed ^= xscore_time_epoch_seconds() * UINT64_C(0x517cc1b727220a95);
        seed ^= (uint64_t)(uintptr_t)&random_state;
        random_state[0] = splitmix64_next(&seed);
        random_state[1] = splitmix64_next(&seed);
        if (random_state[0] == 0U && random_state[1] == 0U) {
            random_state[0] = UINT64_C(0x243f6a8885a308d3);
            random_state[1] = UINT64_C(0x13198a2e03707344);
        }
        random_seeded = 1;
    } else {
        uint64_t mix = read_hardware_cycle_entropy() ^ xscore_timer_ticks();
        random_state[0] ^= splitmix64_next(&mix);
    }
    uint64_t s1 = random_state[0];
    const uint64_t s0 = random_state[1];
    const uint64_t result = s0 + s1;
    random_state[0] = s0;
    s1 ^= s1 << 23U;
    random_state[1] = s1 ^ s0 ^ (s1 >> 18U) ^ (s0 >> 5U);
    return result ^ (result >> 27U);
}

#if defined(__x86_64__) || defined(__i386__)
static int x86_rdrand_available(void) {
    uint32_t eax = 0U, ebx = 0U, ecx = 0U, edx = 0U;
    __asm__ volatile("cpuid" : "=a"(eax), "=b"(ebx), "=c"(ecx), "=d"(edx)
                     : "a"(0U), "c"(0U));
    if (eax < 1U) return 0;
    __asm__ volatile("cpuid" : "=a"(eax), "=b"(ebx), "=c"(ecx), "=d"(edx)
                     : "a"(1U), "c"(0U));
    return (ecx & (UINT32_C(1) << 30U)) != 0U;
}
#endif

#if defined(__x86_64__)
static int x86_rdrand64(uint64_t *value) {
    for (unsigned attempt = 0; attempt < 10U; ++attempt) {
        unsigned char ready = 0U;
        uint64_t sample = 0U;
        __asm__ volatile("rdrand %0; setc %1"
                         : "=r"(sample), "=qm"(ready));
        if (ready) {
            *value = sample;
            return 1;
        }
    }
    return 0;
}
#elif defined(__i386__)
static int x86_rdrand32(uint32_t *value) {
    for (unsigned attempt = 0; attempt < 10U; ++attempt) {
        unsigned char ready = 0U;
        uint32_t sample = 0U;
        __asm__ volatile("rdrand %0; setc %1"
                         : "=r"(sample), "=qm"(ready));
        if (ready) {
            *value = sample;
            return 1;
        }
    }
    return 0;
}
#endif

int64_t xscore_random_read(void *buffer, size_t length) {
    if (length == 0U) return 0;
    if (!buffer) return -AKAOS_EFAULT;
    if (length > (size_t)INT64_MAX) return -AKAOS_EINVAL;
    uint8_t *destination = (uint8_t *)buffer;
    size_t offset = 0U;
#if defined(__x86_64__)
    if (x86_rdrand_available()) {
        while (offset < length) {
            uint64_t sample = 0U;
            if (!x86_rdrand64(&sample)) break;
            size_t count = length - offset;
            if (count > sizeof(sample)) count = sizeof(sample);
            const uint8_t *bytes = (const uint8_t *)&sample;
            for (size_t index = 0U; index < count; ++index)
                destination[offset + index] = bytes[index];
            offset += count;
        }
        if (offset == length) return (int64_t)offset;
    }
#elif defined(__i386__)
    if (x86_rdrand_available()) {
        while (offset < length) {
            uint32_t sample = 0U;
            if (!x86_rdrand32(&sample)) break;
            size_t count = length - offset;
            if (count > sizeof(sample)) count = sizeof(sample);
            const uint8_t *bytes = (const uint8_t *)&sample;
            for (size_t index = 0U; index < count; ++index)
                destination[offset + index] = bytes[index];
            offset += count;
        }
        if (offset == length) return (int64_t)offset;
    }
#endif
    uintptr_t flags = xscore_spin_lock_irqsave(&random_lock);
    while (offset < length) {
        uint64_t sample = xorshift128plus_next_locked();
        size_t count = length - offset;
        if (count > sizeof(sample)) count = sizeof(sample);
        const uint8_t *bytes = (const uint8_t *)&sample;
        for (size_t index = 0U; index < count; ++index)
            destination[offset + index] = bytes[index];
        offset += count;
    }
    xscore_spin_unlock_irqrestore(&random_lock, flags);
    return (int64_t)offset;
}
