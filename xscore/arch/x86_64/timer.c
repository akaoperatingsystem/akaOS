#include <xscore/timer.h>
#include <xscore/apic.h>
#include <xscore/sched.h>
#include <xscore/serial.h>
#include <xscore/smp.h>
#include <stddef.h>
#include <stdint.h>

/*
 * APIC timer register offsets (duplicated from apic.c for locality).
 */
#define APIC_REG_LVT_TIMER      0x320
#define APIC_REG_TIMER_INITIAL   0x380
#define APIC_REG_TIMER_CURRENT   0x390
#define APIC_REG_TIMER_DIVIDE    0x3E0

/* LVT timer mode bits */
#define APIC_TIMER_PERIODIC      (1U << 17)
#define APIC_TIMER_MASKED        (1U << 16)

/* PIT constants for calibration */
#define PIT_FREQUENCY            1193182U
#define PIT_CHANNEL2_DATA        0x42
#define PIT_COMMAND              0x43
#define PIT_GATE                 0x61

/* Calibration: measure APIC ticks over ~20 ms using PIT channel 2 */
#define CALIBRATION_PIT_COUNT    23864U  /* ~20 ms at 1.193182 MHz */

/* APIC base address — must match the one resolved in apic.c */
extern volatile uint32_t *apic_base;

static volatile uint64_t monotonic_ticks;
static uint32_t timer_hz;
static uint32_t apic_ticks_per_interrupt;

static inline void out8(uint16_t port, uint8_t value) {
    __asm__ volatile("outb %0, %1" : : "a"(value), "Nd"(port));
}

static inline uint8_t in8(uint16_t port) {
    uint8_t value;
    __asm__ volatile("inb %1, %0" : "=a"(value) : "Nd"(port));
    return value;
}

static void apic_timer_write(uint32_t offset, uint32_t value) {
    apic_base[offset / 4] = value;
}

static uint32_t apic_timer_read(uint32_t offset) {
    return apic_base[offset / 4];
}

/*
 * Calibrate APIC timer frequency using PIT channel 2 as a reference.
 * PIT channel 2 is used because it doesn't require IRQ routing.
 *
 * Returns APIC timer ticks per second.
 */
static uint32_t calibrate_apic_sample(void) {
    /* Set APIC timer divider to 16 */
    apic_timer_write(APIC_REG_TIMER_DIVIDE, 0x03);

    /* Drop PIT channel 2 gate before programming mode/count so counting
     * begins only when the gate rises right after APIC timer start. */
    uint8_t gate = in8(PIT_GATE);
    gate = (uint8_t)(gate & 0xFC); /* disable speaker and gate */
    out8(PIT_GATE, gate);

    /* Channel 2, mode 0 (interrupt on terminal count), binary */
    out8(PIT_COMMAND, 0xB0);
    out8(PIT_CHANNEL2_DATA, (uint8_t)(CALIBRATION_PIT_COUNT & 0xFF));
    out8(PIT_CHANNEL2_DATA, (uint8_t)(CALIBRATION_PIT_COUNT >> 8));

    /* Start APIC timer with maximum initial count and raise PIT gate together */
    apic_timer_write(APIC_REG_TIMER_INITIAL, 0xFFFFFFFF);
    out8(PIT_GATE, (uint8_t)(gate | 0x01));

    /* Wait for PIT channel 2 output to go high (bit 5 of port 0x61) */
    while ((in8(PIT_GATE) & 0x20) == 0) {
        __asm__ volatile("pause");
    }

    /* Read how many APIC ticks elapsed */
    uint32_t elapsed = 0xFFFFFFFF - apic_timer_read(APIC_REG_TIMER_CURRENT);

    /* Stop APIC timer */
    apic_timer_write(APIC_REG_TIMER_INITIAL, 0);
    out8(PIT_GATE, gate);

    /* elapsed ticks happened in ~20 ms, so ticks_per_second = elapsed * 50 */
    return elapsed * 50U;
}

static uint32_t calibrate_apic_timer(void) {
    uint32_t samples[3];
    for (int i = 0; i < 3; ++i) {
        samples[i] = calibrate_apic_sample();
    }
    /* Take median of 3 samples so transient VM scheduling pauses cannot
     * under- or over-calibrate the periodic tick period. */
    if (samples[0] > samples[1]) {
        uint32_t tmp = samples[0]; samples[0] = samples[1]; samples[1] = tmp;
    }
    if (samples[1] > samples[2]) {
        uint32_t tmp = samples[1]; samples[1] = samples[2]; samples[2] = tmp;
    }
    if (samples[0] > samples[1]) {
        uint32_t tmp = samples[0]; samples[0] = samples[1]; samples[1] = tmp;
    }
    uint32_t tps = samples[1];
    {
        char buf[64];
        const char *prefix = "[INFO] APIC timer base ticks/sec=";
        size_t pos = 0;
        while (prefix[pos]) { buf[pos] = prefix[pos]; ++pos; }
        char digits[12];
        size_t d = 0;
        uint32_t v = tps;
        if (v == 0) digits[d++] = '0';
        while (v > 0 && d < sizeof(digits)) { digits[d++] = (char)('0' + (v % 10U)); v /= 10U; }
        while (d > 0) buf[pos++] = digits[--d];
        buf[pos++] = '\n';
        buf[pos] = '\0';
        xscore_serial_write(buf);
    }
    return tps;
}

int xscore_timer_initialize(void) {
    uint32_t ticks_per_second = calibrate_apic_timer();
    if (ticks_per_second == 0) return 0;

    timer_hz = XSCORE_TIMER_DEFAULT_HZ;
    apic_ticks_per_interrupt = ticks_per_second / timer_hz;
    if (apic_ticks_per_interrupt == 0) apic_ticks_per_interrupt = 1;

    monotonic_ticks = 0;

    /* Set divider to 16 */
    apic_timer_write(APIC_REG_TIMER_DIVIDE, 0x03);

    /* Configure LVT timer: periodic mode, vector XSCORE_IRQ_TIMER */
    apic_timer_write(APIC_REG_LVT_TIMER,
                     APIC_TIMER_PERIODIC | XSCORE_IRQ_TIMER);

    /* Start periodic interrupts */
    apic_timer_write(APIC_REG_TIMER_INITIAL, apic_ticks_per_interrupt);

    return 1;
}

void xscore_timer_ap_initialize(void) {
    if (apic_ticks_per_interrupt == 0) return;
    apic_timer_write(APIC_REG_TIMER_DIVIDE, 0x03);
    apic_timer_write(APIC_REG_LVT_TIMER,
                     APIC_TIMER_PERIODIC | XSCORE_IRQ_TIMER);
    apic_timer_write(APIC_REG_TIMER_INITIAL, apic_ticks_per_interrupt);
}

uint64_t xscore_timer_ticks(void) {
    return monotonic_ticks;
}

uint32_t xscore_timer_frequency(void) {
    return timer_hz;
}

void xscore_timer_interrupt(void) {
    if (xscore_smp_is_bsp()) {
        ++monotonic_ticks;
    }
    xscore_sched_timer_tick();
    xscore_apic_eoi();
}
