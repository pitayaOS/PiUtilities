// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#include "PiHeader.h"
#include "HeaderPort.h"
#include <mach/mach_init.h>
#include <mach/mach_time.h>
#include <mach/thread_act.h>
#include <mach/thread_policy.h>
#include <pthread.h>

#define HARDWARE_PINS (1u << 12 | 1u << 13 | 1u << 14 | 1u << 15 | 1u << 18 | 1u << 19)

// One pin with software PWM. Times are those of mach_absolute_time()
typedef struct {
    uint64_t cycle, pulse;
    uint64_t next_cycle, next_pulse;    // from the next cycle on
    uint64_t start;                     // of this cycle, as it should have been
    uint64_t due;                       // when there is something to do; 0: begin as soon as the thread comes to it; UINT64_MAX: the level is steady
    bool high;                          // in the pulse
} Pulse;

// How the program had set up a pin that has PWM now, and what it wrote since
typedef struct {
    bool output, high;
    bool lent;                          // the hardware's PWM follows software's, for which the pin became an output that it was not
} Before;

// order: see HeaderPort.h; it also protects the connection for PWM. pulses_lock: the fields below. It is held while the thread writes to the pins, so
// that nothing is written any more when a pulse has been taken away
static pthread_mutex_t order = PTHREAD_MUTEX_INITIALIZER, pulses_lock;
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;
static io_connect_t pwm;
static Pulse pulses[kHeaderPins];
static Before befores[kHeaderPins];
static uint32_t claimed, hardware, software;    // pins
static io_connect_t pulse_connection;           // GPIO's, for the thread
static bool thread_runs;

__attribute__((constructor)) static void at_start(void) {
    // The thread has real-time priority; whoever holds the lock while it waits gets that too.
    pthread_mutexattr_t attributes;
    pthread_mutexattr_init(&attributes);
    pthread_mutexattr_setprotocol(&attributes, PTHREAD_PRIO_INHERIT);
    // In turns: otherwise the thread would take it again at once, before somebody who waits wakes up.
    pthread_mutexattr_setpolicy_np(&attributes, PTHREAD_MUTEX_POLICY_FAIRSHARE_NP);
    pthread_mutex_init(&pulses_lock, &attributes);
    pthread_mutexattr_destroy(&attributes);
}

static uint64_t ticks(uint64_t nanoseconds) {
    mach_timebase_info_data_t units;
    mach_timebase_info(&units);
    return (uint64_t)((__uint128_t)nanoseconds * units.denom / units.numer);
}

void ph_lock_order(void) { pthread_mutex_lock(&order); }
void ph_unlock_order(void) { pthread_mutex_unlock(&order); }

// MARK: The thread

static kern_return_t write_pins(uint32_t pins, uint32_t levels) {
    return ph_port->call(pulse_connection, kGPIOWrite, (uint64_t[]){ pins, levels & pins }, 2, NULL, 0, NULL, NULL, NULL, NULL);
}

// What is due now. Pins in rises and falls are to be written
static void step(Pulse *pulse, uint32_t pin, uint64_t now, uint32_t *rises, uint32_t *falls) {
    if (pulse->high) {
        pulse->high = false;
        pulse->due = pulse->start + pulse->cycle;
        *falls |= pin;
        return;
    }
    // A new cycle. Whoever comes more than a cycle late leaves out what is over.
    pulse->start = pulse->due ? pulse->due : now;
    if (now - pulse->start >= pulse->cycle) pulse->start = now - (now - pulse->start) % pulse->cycle;
    pulse->cycle = pulse->next_cycle;
    pulse->pulse = pulse->next_pulse;
    if (pulse->pulse == 0 || pulse->pulse == pulse->cycle) {
        pulse->due = UINT64_MAX;
        *(pulse->pulse ? rises : falls) |= pin;
        return;
    }
    pulse->high = true;
    *rises |= pin;
}

// The pin rose now. The pulse is counted from here and not from when it should have risen: a servo goes by its length
static void begin_pulse(Pulse *pulse, uint64_t now) {
    uint64_t late = now - pulse->start, most = pulse->cycle / 8;
    if (most > ticks(100000)) most = ticks(100000);
    // If the pulse does not fit into what is left of the cycle, the cycle begins anew. Only a pulse of nearly the whole cycle is shortened a little
    // instead, as it would otherwise do so all the time.
    if (late > pulse->cycle - pulse->pulse && late > most) pulse->start = now;
    uint64_t end = pulse->start + pulse->cycle;
    pulse->due = now + pulse->pulse < end ? now + pulse->pulse : end;
}

void ph_be_punctual(void) {
    thread_time_constraint_policy_data_t policy = { .period = 0, .computation = (uint32_t)ticks(50000), .constraint = (uint32_t)ticks(100000), .preemptible = 1 };
    thread_policy_set(pthread_mach_thread_np(pthread_self()), THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&policy, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
}

static void *make_pulses(void *unused) {
    (void)unused;
    pthread_setname_np("PiHeader PWM");
    ph_be_punctual();

    const uint64_t near = ticks(1000000);
    int rounds = 0;     // without a pause
    pthread_mutex_lock(&pulses_lock);
    for (;;) {
        uint32_t rises = 0, falls = 0;
        uint64_t now = mach_absolute_time();
        for (int pin = 0; pin < kHeaderPins; pin++) {
            if ((software >> pin & 1) && pulses[pin].due <= now) step(&pulses[pin], 1u << pin, now, &rises, &falls);
        }
        if (rises | falls) {
            if (write_pins(rises | falls, rises) != kIOReturnSuccess) {
                // All or none: one pin that is not ours any more must not end the others.
                for (int pin = 0; pin < kHeaderPins; pin++) {
                    if (((rises | falls) >> pin & 1) && write_pins(1u << pin, rises) != kIOReturnSuccess) software &= ~(1u << pin);
                }
            }
            now = mach_absolute_time();
            for (int pin = 0; pin < kHeaderPins; pin++) {
                if ((rises & software & 1u << pin) && pulses[pin].high) begin_pulse(&pulses[pin], now);
            }
        }
        uint64_t due = UINT64_MAX;
        for (int pin = 0; pin < kHeaderPins; pin++) if ((software >> pin & 1) && pulses[pin].due < due) due = pulses[pin].due;
        now = mach_absolute_time();
        rounds = due > now ? 0 : rounds + 1;
        if (due == UINT64_MAX) {
            pthread_cond_wait(&changed, &pulses_lock);
        } else if (due > now + near) {
            // A long wait can be interrupted, a short one is exact.
            uint64_t left = ph_nanoseconds(due - now - near / 2);
            struct timespec time = { (time_t)(left / 1000000000), (long)(left % 1000000000) };
            pthread_cond_timedwait_relative_np(&changed, &pulses_lock, &time);
        } else {
            // Unlocked in every round, so that somebody can stop what is too much for this Mac.
            pthread_mutex_unlock(&pulses_lock);
            if (due > now) mach_wait_until(due);
            else if (rounds % 32 == 0) mach_wait_until(now + ticks(50000));    // macOS takes real-time priority away from whoever never waits
            pthread_mutex_lock(&pulses_lock);
        }
    }
    return NULL;
}

// MARK: Software. With order locked

// Takes the pulses away from the thread and gives their pins; the pins keep the level that they have at this moment
static uint32_t pause_pulses(uint32_t pins) {
    pthread_mutex_lock(&pulses_lock);
    pins &= software;
    software &= ~pins;
    pthread_mutex_unlock(&pulses_lock);
    return pins;
}

static void resume_pulses(uint32_t pins) {
    pthread_mutex_lock(&pulses_lock);
    pins &= claimed;
    for (int pin = 0; pin < kHeaderPins; pin++) if ((pins >> pin & 1) && pulses[pin].due == UINT64_MAX) pulses[pin].due = 0;    // writes its level again
    software |= pins;
    pthread_cond_signal(&changed);
    pthread_mutex_unlock(&pulses_lock);
}

// These pins as the program had set them up
static int restore(uint32_t pins) {
    uint32_t outputs = 0, levels = 0;
    pthread_mutex_lock(&pulses_lock);
    for (int pin = 0; pin < kHeaderPins; pin++) {
        if (befores[pin].output) outputs |= 1u << pin;
        if (befores[pin].high) levels |= 1u << pin;
    }
    pthread_mutex_unlock(&pulses_lock);
    outputs &= pins;
    pins &= ~outputs;
    int error = outputs ? ph_gpio_call(kGPIOSetUp, (uint64_t[]){ outputs, kGPIOOutput, kGPIOPullAsIs, levels & outputs }, 4) : PH_OK;
    if (!error && pins) error = ph_gpio_call(kGPIOSetUp, (uint64_t[]){ pins, kGPIOInput, kGPIOPullAsIs, levels & pins }, 4);
    return error;
}

static bool are_claimed(uint32_t pins) {
    pthread_mutex_lock(&pulses_lock);
    bool are = !(pins & ~claimed);
    pthread_mutex_unlock(&pulses_lock);
    return are;
}

static int remember(int pin) {
    HeaderPin pins[kHeaderPins];
    int error = ph_look(pins);
    if (error) return error;
    pthread_mutex_lock(&pulses_lock);
    befores[pin] = (Before){ .output = pins[pin].output, .high = pins[pin].latch };
    pthread_mutex_unlock(&pulses_lock);
    return PH_OK;
}

static bool start_thread(void) {
    pthread_mutex_lock(&pulses_lock);
    if (!thread_runs) {
        pthread_t thread;
        thread_runs = pthread_create(&thread, NULL, make_pulses, NULL) == 0;
        if (thread_runs) pthread_detach(thread);
    }
    bool runs = thread_runs;
    pthread_mutex_unlock(&pulses_lock);
    return runs;
}

// On a pin without PWM, or with the hardware's, which setting up ends
static int start_software(int pin, uint64_t cycle, uint64_t pulse, bool from_hardware) {
    uint32_t bit = 1u << pin;
    if (!start_thread()) return PH_FAILED;
    int error = from_hardware ? PH_OK : remember(pin);
    // A pin that is to be high all the time does not go low first.
    if (!error) error = ph_gpio_call(kGPIOSetUp, (uint64_t[]){ bit, kGPIOOutput, kGPIOPullAsIs, pulse == cycle ? bit : 0 }, 4);
    io_connect_t connection;
    uint64_t generation;
    if (!error) error = ph_open_gpio(&connection, &generation);
    if (error) return error;
    pthread_mutex_lock(&pulses_lock);
    // If the driver has ended meanwhile, the claim is gone.
    if (claimed & bit) {
        pulses[pin] = (Pulse){ .cycle = cycle, .pulse = pulse, .next_cycle = cycle, .next_pulse = pulse, .due = 0 };
        befores[pin].lent = false;
        pulse_connection = connection;
        hardware &= ~bit;
        software |= bit;
        pthread_cond_signal(&changed);
    } else {
        error = PH_NO_DRIVER;
    }
    pthread_mutex_unlock(&pulses_lock);
    return error;
}

// False if there is none on this pin
static bool change_software(int pin, uint64_t cycle, uint64_t pulse) {
    pthread_mutex_lock(&pulses_lock);
    bool runs = software >> pin & 1;
    if (runs) {
        pulses[pin].next_cycle = cycle;
        pulses[pin].next_pulse = pulse;
        if (pulses[pin].due == UINT64_MAX) pulses[pin].due = 0;
        pthread_cond_signal(&changed);
    }
    pthread_mutex_unlock(&pulses_lock);
    return runs;
}

// MARK: Hardware. With order locked

static void close_pwm(void) {
    if (pwm) ph_port->close(pwm);
    pwm = 0;
}

// PWM's service can end by itself, and the claims are GPIO's. A repeated call does no harm: the same values again change nothing
static int pwm_call(uint32_t pins, uint32_t selector, const uint64_t *in, uint32_t count, const void *bytes, size_t size) {
    int error = PH_NO_DRIVER;
    for (int attempt = 0; attempt < 2 && error == PH_NO_DRIVER; attempt++) {
        kern_return_t result = pwm ? kIOReturnSuccess : ph_port->open(kHeaderPWMService, NULL, &pwm);
        if (result != kIOReturnSuccess) {
            pwm = 0;
            error = ph_error_of(result);
            break;
        }
        error = ph_error_of(ph_port->call(pwm, selector, in, count, bytes, size, NULL, NULL, NULL, NULL));
        if (error == PH_NO_DRIVER) close_pwm();
    }
    if (error == PH_NO_DRIVER || error == PH_NOT_CLAIMED) {
        // Perhaps GPIO's service has ended, and nobody has noticed yet that the claims are gone.
        int other = ph_ask_driver();
        if (other) return other;
        if (!are_claimed(pins)) return PH_NO_DRIVER;
    }
    return error;
}

static int start_hardware(int pin, uint64_t cycle, uint64_t pulse, int runs) {
    uint32_t bit = 1u << pin, paused = 0;
    int error = runs ? PH_OK : remember(pin);
    if (error) return error;
    // If the hardware refuses, software goes on where it was.
    if (runs == PH_PWM_SOFTWARE) paused = pause_pulses(bit);
    PWMSignal signal = { .cycle = cycle, .pulse = pulse, .pin = (uint8_t)pin };
    error = pwm_call(bit, kPWMSet, NULL, 0, &signal, sizeof(signal));
    if (error) {
        resume_pulses(paused);
        return error;
    }
    pthread_mutex_lock(&pulses_lock);
    bool ours = claimed & bit, output = befores[pin].output, high = befores[pin].high;
    if (ours) {
        hardware |= bit;
        if (paused) befores[pin].lent = !output;
    }
    pthread_mutex_unlock(&pulses_lock);
    if (!ours) return PH_NO_DRIVER;     // it ended just now, and the signal with the claim
    // Under the signal, the level for afterwards; so far it is one of software's.
    return paused && output ? ph_gpio_call(kGPIOWrite, (uint64_t[]){ bit, high ? bit : 0 }, 2) : PH_OK;
}

static int stop_hardware(uint32_t pins) {
    uint32_t lent = 0;
    pthread_mutex_lock(&pulses_lock);
    pins &= hardware;
    for (int pin = 0; pin < kHeaderPins; pin++) if ((pins >> pin & 1) && befores[pin].lent) lent |= 1u << pin;
    pthread_mutex_unlock(&pulses_lock);
    uint32_t others = pins & ~lent, stopped = 0;
    int error = others ? pwm_call(others, kPWMStop, (uint64_t[]){ others }, 1, NULL, 0) : PH_OK;
    // If PWM's service has ended, it may know nothing of the signal. Setting the pins up again ends it in any case.
    if ((error == PH_NO_DRIVER || error == PH_NOT_CLAIMED) && are_claimed(others)) error = restore(others);
    if (!error) stopped = others;
    if (!error && lent) {
        error = restore(lent);
        if (!error) stopped |= lent;
    }
    // Only now: a stop that failed can be tried again.
    pthread_mutex_lock(&pulses_lock);
    hardware &= ~stopped;
    pthread_mutex_unlock(&pulses_lock);
    return error;
}

// Signals that ran when this program claimed their pins, because an earlier one had left them so
static int stop_left(uint32_t pins) {
    pthread_mutex_lock(&pulses_lock);
    pins &= claimed & ~hardware & ~software & HARDWARE_PINS;
    pthread_mutex_unlock(&pulses_lock);
    if (!pins) return PH_OK;
    HeaderPin all[kHeaderPins];
    int error = ph_look(all);
    for (int pin = 0; pin < kHeaderPins && !error; pin++) {
        uint32_t bit = 1u << pin;
        if (!(pins & bit) || all[pin].function != (pin < 18 ? 0 : 3)) continue;
        error = pwm_call(bit, kPWMStop, (uint64_t[]){ bit }, 1, NULL, 0);
        // The pin is PWM's and has no signal, or the service has ended and its signals with it.
        if ((error == PH_NOT_CLAIMED || error == PH_NO_DRIVER) && are_claimed(bit)) error = PH_OK;
    }
    return error;
}

// MARK: For the library's other files

void ph_pulses_claimed(uint32_t pins) {
    pthread_mutex_lock(&pulses_lock);
    claimed |= pins;
    pthread_mutex_unlock(&pulses_lock);
}

uint32_t ph_pulses_software(void) {
    pthread_mutex_lock(&pulses_lock);
    uint32_t pins = software;
    pthread_mutex_unlock(&pulses_lock);
    return pins;
}

void ph_pulses_keep_levels(uint32_t pins, uint32_t levels) {
    pthread_mutex_lock(&pulses_lock);
    for (int pin = 0; pin < kHeaderPins; pin++) if (pins >> pin & 1) befores[pin].high = levels >> pin & 1;
    pthread_mutex_unlock(&pulses_lock);
}

int ph_change_pins(uint32_t selector, const uint64_t *in, uint32_t count) {
    uint32_t pins = (uint32_t)in[0];
    pthread_mutex_lock(&order);
    // The driver takes all pins or none, so with one that is not claimed it refuses, and nothing is to change here either.
    uint32_t paused = are_claimed(pins) ? pause_pulses(pins) : 0;
    // A pin that is released and stays as it is gets the level that was written to it, not one from the middle of a pulse.
    int error = selector == kGPIORelease ? restore(paused) : PH_OK;
    if (!error) error = ph_gpio_call(selector, in, count);
    if (error) {
        resume_pulses(paused);
    } else {
        pthread_mutex_lock(&pulses_lock);
        hardware &= ~pins;
        if (selector == kGPIORelease) claimed &= ~pins;
        pthread_mutex_unlock(&pulses_lock);
    }
    pthread_mutex_unlock(&order);
    return error;
}

void ph_pulses_lost(void) {
    pthread_mutex_lock(&pulses_lock);
    claimed = hardware = software = 0;
    pthread_mutex_unlock(&pulses_lock);
}

void ph_pulses_reset(void) {
    pthread_mutex_lock(&order);
    ph_pulses_lost();
    close_pwm();
    pthread_mutex_unlock(&order);
}

// MARK: The interface

int ph_pwm_kind(int pin) {
    if (pin < 0 || pin >= kHeaderPins || ph_is_forked()) return 0;
    pthread_mutex_lock(&pulses_lock);
    int kind = hardware >> pin & 1 ? PH_PWM_HARDWARE : software >> pin & 1 ? PH_PWM_SOFTWARE : 0;
    pthread_mutex_unlock(&pulses_lock);
    return kind;
}

static int set_pwm(int pin, uint64_t cycle, uint64_t pulse, int kind) {
    if (!are_claimed(1u << pin)) return PH_NOT_CLAIMED;
    int runs = ph_pwm_kind(pin);
    if (kind == PH_PWM_ANY && runs) kind = runs;

    if (kind != PH_PWM_SOFTWARE && (HARDWARE_PINS >> pin & 1)) {
        int error = start_hardware(pin, cycle, pulse, runs);
        // Its signal may be in use on the other pin that has it, or this driver has no PWM.
        // One that runs in the hardware says that there is PWM, and its service is only away for a moment.
        if (kind == PH_PWM_HARDWARE && runs != PH_PWM_HARDWARE && error == PH_NO_DRIVER && are_claimed(1u << pin)) return PH_UNSUPPORTED;
        if (kind == PH_PWM_HARDWARE || (error != PH_BUSY && error != PH_UNSUPPORTED && error != PH_NO_DRIVER)) return error;
        if (!are_claimed(1u << pin)) return PH_NO_DRIVER;
    } else if (kind == PH_PWM_HARDWARE) {
        return PH_UNSUPPORTED;
    }

    if (cycle < PH_PWM_SOFTWARE_SHORTEST) return PH_UNSUPPORTED;
    uint64_t cycle_ticks = ticks(cycle), pulse_ticks = pulse == cycle ? cycle_ticks : ticks(pulse);
    return change_software(pin, cycle_ticks, pulse_ticks) ? PH_OK : start_software(pin, cycle_ticks, pulse_ticks, runs == PH_PWM_HARDWARE);
}

int ph_pwm(int pin, uint64_t cycle_ns, uint64_t pulse_ns, int kind) {
    if (pin < 0 || pin >= kHeaderPins || cycle_ns < kPWMShortest || cycle_ns > kPWMLongest || pulse_ns > cycle_ns ||
        kind < PH_PWM_ANY || kind > PH_PWM_SOFTWARE) return PH_BAD_ARGUMENT;
    if (ph_is_forked()) return PH_FORKED;
    pthread_mutex_lock(&order);
    int error = set_pwm(pin, cycle_ns, pulse_ns, kind);
    pthread_mutex_unlock(&order);
    return error;
}

int ph_pwm_stop(uint32_t pins) {
    if (!pins || pins >> kHeaderPins) return PH_BAD_ARGUMENT;
    if (ph_is_forked()) return PH_FORKED;
    pthread_mutex_lock(&order);
    int error = stop_left(pins);
    if (!error) error = stop_hardware(pins);
    uint32_t paused = pause_pulses(pins);
    int other = restore(paused);
    if (other) resume_pulses(paused);
    pthread_mutex_unlock(&order);
    return error ? error : other;
}
