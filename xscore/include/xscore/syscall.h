#ifndef XSCORE_SYSCALL_H
#define XSCORE_SYSCALL_H

#include <akaos/syscall.h>
#include <stdint.h>

#if defined(__i386__) || defined(__arm__) || (defined(__riscv) && __riscv_xlen == 32)
#define XSCORE_SYSCALL_EXIT_TO_KERNEL UINT64_C(0x7FFFFFFF)
#else
#define XSCORE_SYSCALL_EXIT_TO_KERNEL UINT64_C(0x8000000000000000)
#endif

#define XSCORE_SYSCALL_NOT_HANDLED (~UINT64_C(0))

uint64_t xscore_syscall_dispatch(uint64_t number, uint64_t argument0,
                                 uint64_t argument1, uint64_t argument2);
uint64_t xscore_syscall_fast_dispatch(uint64_t number, uint64_t argument0,
                                      uint64_t argument1, uint64_t argument2);
uint64_t xscore_syscall_last_exit_status(void);
void xscore_syscall_prepare_process(void);
void xscore_syscall_futex_timer_tick(void);
#define XSCORE_POLL_KIND_CONSOLE   (UINT32_C(1) << 0)
#define XSCORE_POLL_KIND_INPUT     (UINT32_C(1) << 1)
#define XSCORE_POLL_KIND_PIPE      (UINT32_C(1) << 2)
#define XSCORE_POLL_KIND_PTY       (UINT32_C(1) << 3)
#define XSCORE_POLL_KIND_SOCKET    (UINT32_C(1) << 4)
#define XSCORE_POLL_KIND_NET       (UINT32_C(1) << 5)
#define XSCORE_POLL_KIND_SIGNALFD  (UINT32_C(1) << 6)
#define XSCORE_POLL_KIND_AUDIO     (UINT32_C(1) << 7)
#define XSCORE_POLL_KIND_OTHER     (UINT32_C(1) << 8)
#define XSCORE_POLL_KIND_ANY       UINT32_C(0xFFFFFFFF)

#define XSCORE_POLL_HASH_BITS      56U
#define XSCORE_POLL_BIT_CONSOLE    (UINT64_C(1) << 56)
#define XSCORE_POLL_BIT_INPUT      (UINT64_C(1) << 57)
#define XSCORE_POLL_BIT_SIGNALFD   (UINT64_C(1) << 58)
#define XSCORE_POLL_BIT_AUDIO      (UINT64_C(1) << 59)
#define XSCORE_POLL_BIT_NET        (UINT64_C(1) << 60)
#define XSCORE_POLL_BIT_OTHER      (UINT64_C(1) << 61)
#define XSCORE_POLL_BITS_ALL       UINT64_C(0xFFFFFFFFFFFFFFFF)

static inline uint64_t xscore_poll_object_bit(uint32_t kind, uint64_t object_id) {
    uint64_t mixed = ((uint64_t)kind * UINT64_C(0x9E3779B97F4A7C15)) ^
                     ((object_id + UINT64_C(1)) * UINT64_C(0xBF58476D1CE4E5B9));
    uint32_t folded = (uint32_t)(mixed >> 8) ^ (uint32_t)(mixed >> 40);
    return UINT64_C(1) << (folded % XSCORE_POLL_HASH_BITS);
}

void xscore_syscall_poll_wake_waiters(void);
void xscore_syscall_poll_wake_filtered(uint32_t kind_mask, uint64_t tag_bits);

#endif
