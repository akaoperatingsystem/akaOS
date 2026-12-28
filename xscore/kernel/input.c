#include <xscore/input.h>
#include <xscore/process.h>
#include <xscore/thread.h>
#include <xscore/tty.h>
#include <xscore/smp.h>
#include <akaos/errno.h>
#include <stdint.h>

#define INPUT_EVENT_CAPACITY UINT64_C(512)

static struct akaos_input_event input_events[INPUT_EVENT_CAPACITY];
static volatile uint64_t input_next_sequence;
static volatile uint32_t input_clients;
static xscore_spinlock_t input_lock = XSCORE_SPINLOCK_INIT;

void xscore_input_initialize(void) {
    input_next_sequence = 0;
    input_clients = 0;
}

void xscore_input_client_open(void) {
    __atomic_add_fetch(&input_clients, 1U, __ATOMIC_ACQ_REL);
}

void xscore_input_client_close(void) {
    uint32_t current = __atomic_load_n(&input_clients, __ATOMIC_ACQUIRE);
    while (current != 0U &&
           !__atomic_compare_exchange_n(&input_clients, &current, current - 1U,
                                        0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) { }
}

int xscore_input_is_grabbed(void) {
    return __atomic_load_n(&input_clients, __ATOMIC_ACQUIRE) != 0U;
}

void xscore_input_publish(uint16_t type, uint16_t code, int32_t value) {
    uintptr_t saved = xscore_spin_lock_irqsave(&input_lock);
    uint64_t sequence = input_next_sequence;
    input_events[sequence % INPUT_EVENT_CAPACITY].type = type;
    input_events[sequence % INPUT_EVENT_CAPACITY].code = code;
    input_events[sequence % INPUT_EVENT_CAPACITY].value = value;
    __asm__ volatile("" ::: "memory");
    input_next_sequence = sequence + 1;
    xscore_spin_unlock_irqrestore(&input_lock, saved);
}

uint64_t xscore_input_open_cursor(void) {
    return input_next_sequence;
}

int xscore_input_ready(uint64_t cursor) {
    xscore_tty_poll_keyboard();
    uintptr_t saved = xscore_spin_lock_irqsave(&input_lock);
    uint64_t next = input_next_sequence;
    xscore_spin_unlock_irqrestore(&input_lock, saved);
    return cursor != next;
}

int64_t xscore_input_read_ready(uint64_t *cursor, void *buffer,
                                uint64_t length) {
    if (!cursor || !buffer) return -AKAOS_EFAULT;
    if (length < sizeof(struct akaos_input_event)) return -AKAOS_EINVAL;
    xscore_tty_poll_keyboard();

    uintptr_t saved = xscore_spin_lock_irqsave(&input_lock);
    uint64_t next = input_next_sequence;
    if (*cursor == next) {
        xscore_spin_unlock_irqrestore(&input_lock, saved);
        return -AKAOS_EAGAIN;
    }

    uint64_t oldest = next > INPUT_EVENT_CAPACITY
                          ? next - INPUT_EVENT_CAPACITY
                          : 0;
    if (*cursor < oldest) *cursor = oldest;

    uint64_t capacity = length / sizeof(struct akaos_input_event);
    uint64_t available = next - *cursor;
    uint64_t count = available < capacity ? available : capacity;
    struct akaos_input_event *destination = buffer;
    for (uint64_t index = 0; index < count; ++index) {
        destination[index] =
            input_events[(*cursor + index) % INPUT_EVENT_CAPACITY];
    }
    *cursor += count;
    xscore_spin_unlock_irqrestore(&input_lock, saved);
    return (int64_t)(count * sizeof(struct akaos_input_event));
}

int64_t xscore_input_read(uint64_t *cursor, void *buffer, uint64_t length) {
    for (;;) {
        int64_t result = xscore_input_read_ready(cursor, buffer, length);
        if (result != -AKAOS_EAGAIN) return result;
        if (xscore_process_signal_pending_current()) return -AKAOS_EINTR;
        xscore_thread_yield();
    }
}
