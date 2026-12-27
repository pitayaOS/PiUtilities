// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Only for tests and work on a Mac: a release build never answers with pins that do not exist.
#if DEBUG

#include "SimulatedHeader.h"
#include "HeaderPort.h"
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define ALL_PINS ((1u << kHeaderPins) - 1)
enum { KEPT = kGPIOEventsKept };

typedef struct {
    bool runs;
    PWMSignal signal;
    uint64_t start;             // in ticks of mach_absolute_time
    uint8_t under_function, under_output;      // what the pin was set up as before
} Signal;

typedef struct {
    HeaderPin pin, before;      // before: what it was when the process claimed it
    HeaderPin first;            // what it was before anybody took it
    int outside;                // -1: nothing connected
    int latch;                  // what the pin drives as an output
    int wire;                   // the pin at the other end, or -1
    int edges;
    int known;                  // the level that the program knows from its last event
    bool has_missed;            // an event of this pin was dropped
    bool paused;                // after too many edges. It belongs to the pin, whoever watches it
    uint32_t counted;           // edges since `second`, a time
    uint64_t second;
    Signal pwm;
    Signal left_pwm;            // what ran when the process claimed the pin
} Pin;

enum { GPIO, PWM, I2C, SPI };
typedef struct {
    bool alive;
    int service;
    char bus[8];
    uint32_t claims;            // pins
    uint64_t settings[4];
    bool is_set_up;
} Connection;
enum { CONNECTIONS = 300, FIRST = 0x51 };

typedef struct {
    bool there;
    uint8_t memory[256], next;
    size_t accepts;             // bytes of one write
    sim_i2c_answer answer;      // instead of the memory
    void *context;
} Device;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t buses = PTHREAD_MUTEX_INITIALIZER;       // one transfer at a time, also while a device answers without the other lock. Always taken before that one
static pthread_cond_t news = PTHREAD_COND_INITIALIZER;
static Pin pins[kHeaderPins];
static HeaderEvent queue[KEPT];
static size_t first, waiting;
static uint64_t lost;
static bool has_lost;           // and the next event says so
static uint64_t newest;         // the time of the last event
static bool stopped, refused, waits;
static Connection connections[CONNECTIONS];
static int opened;              // so many so far: a number does not come again
static io_connect_t gpio_connection;            // the one that gets events, or 0
static io_connect_t numbers_of[CONNECTIONS];
static Device devices[128];
static bool stuck, address_alone, looped, has_flash;
static int disturbed_after = -1;
static uint32_t gaps, transfers;
static uint8_t sent[kSPIBytes], received[kSPIBytes];
static sim_spi_answer spi_answers[2];
static void *spi_contexts[2];
static sim_spi_record record;
static SPIPart last_parts[kSPIParts];
static int rests[2];            // of each SPI bus's clock
static uint64_t i2c_settings[2];
static bool away, pwm_away;
static struct { int service; uint32_t selector; bool after; void (*action)(void); } moment;
static struct { int service; uint32_t selector; kern_return_t error; bool is_done, is_set; } failure;
static uint64_t slow_rises, slow_others;
static uint32_t most_edges;     // of a pin in a second, or 0

static mach_timebase_info_data_t units;
static pthread_mutex_t pieces = PTHREAD_MUTEX_INITIALIZER;      // one piece of kGPIOTimed, or one change of a clock, at a time. Always taken before the first lock
static struct { sim_wire_answer answer; void *context; } wires[kHeaderPins];
static struct { sim_clock_answer answer; void *context; bool level; uint64_t since; } clocks[kHeaderPins];
static struct { int outcome; uint32_t after, count; bool arrives; } trouble;
static uint64_t pieces_done;
static bool timed_away;

// The pin whose signal by the hardware this pin has, by itself or over a wire, or -1
static int signal_at(int number) {
    const Pin *pin = &pins[number];
    if (pin->pwm.runs) return number;
    return pin->wire >= 0 && pins[pin->wire].pwm.runs && !pin->pin.output && pin->outside < 0 ? pin->wire : -1;
}

static int signal_level(const Signal *signal, uint64_t time) {
    uint64_t passed = time > signal->start ? (time - signal->start) * units.numer / units.denom : 0;
    return (passed % signal->signal.cycle < signal->signal.pulse) != (signal->signal.inverted != 0);
}

// How the clock of an SPI bus rests on this pin, or -1. What it does during a transfer is not simulated
static int rest_at(int number) {
    if ((number != 11 && number != 21) || pins[number].pin.holder != kPinBus) return -1;
    return rests[number == 21];
}

static int level_at(int number, uint64_t time) {
    Pin *pin = &pins[number];
    if (pin->pin.blind) return 0;
    int source = signal_at(number);
    if (source >= 0) return signal_level(&pins[source].pwm, time);
    int rest = rest_at(number);
    if (rest >= 0) return rest;
    if (pin->pin.output) return pin->latch;
    if (pin->outside >= 0) return pin->outside;
    const Pin *other = pin->wire >= 0 ? &pins[pin->wire] : NULL;
    if (other && rest_at(pin->wire) >= 0) return rest_at(pin->wire);
    if (other && other->pin.output) return other->latch;
    // Without a pull of its own the wire brings the other end's. Against each other they would give something in between; its own counts here.
    int pull = pin->pin.pull == kGPIOPullNone && other ? other->pin.pull : pin->pin.pull;
    return pull == kGPIOPullUp ? 1 : pull == kGPIOPullDown ? 0 : pin->pin.level;
}

static int level_of(int number) { return level_at(number, mach_absolute_time()); }

// With the lock held. When the queue is full the event is dropped, and the next one that has room says so
static void store(int pin, uint64_t time, int flags) {
    newest = time;
    pins[pin].has_missed = waiting == KEPT;
    if (waiting == KEPT) { has_lost = true; return; }
    pins[pin].known = pins[pin].pin.level;
    queue[(first + waiting++) % KEPT] = (HeaderEvent){ .time = time, .pin = (uint8_t)pin, .level = pins[pin].pin.level,
                                                       .flags = (uint8_t)(flags | (has_lost ? kEventAfterLoss : 0)) };
    has_lost = false;
}

// With the lock held. Two calls one after the other are two moments, but the clock ticks only every 42 ns
static uint64_t next_moment(void) {
    uint64_t now;
    do now = mach_absolute_time(); while (now <= newest);
    return now;
}

static uint64_t a_second(void) {
    return 1000000000ull * units.denom / units.numer;
}

// The level at which a pin is found, if the program does not know it and has asked for the edge that leads there
static void find(int pin) {
    int level = pins[pin].pin.level;
    pins[pin].has_missed = false;
    if (level != pins[pin].known && (pins[pin].edges & (level ? kGPIOEdgesRising : kGPIOEdgesFalling))) store(pin, next_moment(), kEventFound);
}

// With the lock held: ends the pauses that are over. Gives the time of the next end, or UINT64_MAX
static uint64_t end_pauses(void) {
    uint64_t next = UINT64_MAX, now = mach_absolute_time();
    for (int i = 0; i < kHeaderPins; i++) {
        if (!pins[i].paused) continue;
        uint64_t end = pins[i].second + a_second();
        if (end > now) { next = end < next ? end : next; continue; }
        pins[i].paused = false;
        pins[i].counted = 0;
        pins[i].second = now;
        find(i);
    }
    return next;
}

// With the lock held
static void settle_at(uint64_t time) {
    for (int i = 0; i < kHeaderPins; i++) {
        int level = level_at(i, time);
        if (level == pins[i].pin.level) continue;
        pins[i].pin.level = (uint8_t)level;
        if (pins[i].paused) continue;
        if (most_edges && pins[i].edges) {
            if (time - pins[i].second >= a_second()) { pins[i].second = time; pins[i].counted = 0; }
            if (++pins[i].counted > most_edges) {
                pins[i].paused = true;
                store(i, time, kEventTooMany);
                continue;
            }
        }
        if (!(pins[i].edges & (level ? kGPIOEdgesRising : kGPIOEdgesFalling))) continue;
        if (waiting == KEPT) lost++;
        store(i, time, 0);
    }
    pthread_cond_broadcast(&news);
}

static uint64_t signals_done;   // so far the hardware's signals have made their edges

// The next time at which such a signal changes a pin that somebody watches, or UINT64_MAX
static uint64_t next_change(void) {
    uint64_t next = UINT64_MAX;
    for (int i = 0; i < kHeaderPins; i++) {
        int source = pins[i].edges ? signal_at(i) : -1;
        if (source < 0) continue;
        const Signal *signal = &pins[source].pwm;
        uint64_t cycle = signal->signal.cycle, pulse = signal->signal.pulse;
        if (!pulse || pulse == cycle) continue;
        uint64_t passed = signals_done > signal->start ? (signals_done - signal->start) * units.numer / units.denom : 0;
        uint64_t change = passed - passed % cycle + (passed % cycle < pulse ? pulse : cycle);
        uint64_t time = signal->start + (change * units.denom + units.numer - 1) / units.numer;
        next = time < next ? time : next;
    }
    return next;
}

// With the lock held, after every change. The edges of the hardware's signals until then come first, each with its exact time
static void settle(uint64_t time) {
    for (uint64_t next; (next = next_change()) <= time; signals_done = next) settle_at(next);
    signals_done = time > signals_done ? time : signals_done;
    settle_at(time);
}

static bool has_ticker;

// While the hardware makes a signal somebody has to look: half a millisecond late, but the times in the events are right
static void *tick(void *unused) {
    for (bool runs = true; runs;) {
        mach_wait_until(mach_absolute_time() + a_second() / 2000);
        pthread_mutex_lock(&lock);
        uint64_t now = mach_absolute_time();
        if (next_change() <= now) settle(now);
        runs = false;
        for (int i = 0; i < kHeaderPins; i++) runs |= pins[i].pwm.runs;
        has_ticker = runs;
        pthread_mutex_unlock(&lock);
    }
    return unused;
}

static void start_ticker(void) {
    pthread_t thread;
    if (has_ticker || pthread_create(&thread, NULL, tick, NULL)) return;
    has_ticker = true;
    pthread_detach(thread);
}

static uint32_t all_claims(void) {
    uint32_t all = 0;
    for (int i = 0; i < CONNECTIONS; i++) if (connections[i].alive) all |= connections[i].claims;
    return all;
}

static bool is_ours(int pin) { return pins[pin].pin.holder == kPinApp && pins[pin].pin.process == getpid(); }

// Whether every pin is free, or held in the same way by this process already
static bool can_take(uint32_t mask, int holder, const char *name) {
    for (int i = 0; i < kHeaderPins; i++) {
        HeaderPin *pin = &pins[i].pin;
        if (!(mask >> i & 1) || pin->holder == kPinFree || pin->holder == kPinLeft) continue;
        if (holder == kPinApp ? !is_ours(i) : pin->holder != holder || strcmp(pin->name, name)) return false;
    }
    return true;
}

static void take(Connection *connection, uint32_t mask, int holder, const char *name) {
    for (int i = 0; i < kHeaderPins; i++) {
        HeaderPin *pin = &pins[i].pin;
        if (!(mask >> i & 1)) continue;
        if (pin->holder == kPinFree || pin->holder == kPinLeft) {
            pin->latch = pins[i].latch != 0;
            if (pin->holder == kPinFree) pins[i].first = *pin;
            pins[i].before = *pin;
            pins[i].left_pwm = pins[i].pwm;
            pin->holder = (uint8_t)holder;
            pin->keep = 0;
            pin->process = holder == kPinApp ? getpid() : 0;
            strlcpy(pin->name, name, sizeof(pin->name));
        }
        connection->claims |= 1u << i;
    }
}

static void end_pwm(int pin) {
    if (!pins[pin].pwm.runs) return;
    settle(mach_absolute_time());
    pins[pin].pwm.runs = false;
    pins[pin].pin.function = pins[pin].pwm.under_function;
    pins[pin].pin.output = pins[pin].pwm.under_output;
    // The input stays on. Only the end of the claim and kGPIOPutBack switch it off again.
}

static int channel(int pin) { return pin == 12 ? 0 : pin == 13 ? 1 : pin == 14 || pin == 18 ? 2 : pin == 15 || pin == 19 ? 3 : -1; }

// Whether another pin has the hardware's channel of this one
static bool is_channel_busy(int pin) {
    for (int other = 0; other < kHeaderPins; other++) if (other != pin && pins[other].pwm.runs && channel(other) == channel(pin)) return true;
    return false;
}

static void let_go(Connection *connection, uint32_t mask) {
    mask &= connection->claims;
    connection->claims &= ~mask;
    if (connection->service == GPIO) for (int i = 0; i < kHeaderPins; i++) if (mask >> i & 1) pins[i].edges = 0;
    mask &= ~all_claims();
    // First all signals end, so that the order of the pins makes no difference for those that come back.
    for (int i = 0; i < kHeaderPins; i++) if ((mask >> i & 1) && !pins[i].pin.keep) end_pwm(i);
    for (int i = 0; i < kHeaderPins; i++) {
        if (!(mask >> i & 1)) continue;
        HeaderPin before = pins[i].before;
        if (pins[i].pin.keep) {
            before = pins[i].pin;
            before.keep = 0;
            before.holder = kPinLeft;
        } else {
            pins[i].latch = before.latch;
            pins[i].pwm = pins[i].left_pwm;
            if (pins[i].pwm.runs && is_channel_busy(i)) {       // then it is over for good, and does not start by itself later
                pins[i].pwm.runs = false;
                before.function = pins[i].pwm.under_function;
                before.output = pins[i].pwm.under_output;
            }
        }
        before.level = pins[i].pin.level;
        pins[i].pin = before;
    }
    settle(mach_absolute_time());
}

static int service_of(const char *name) {
    return !strcmp(name, kHeaderGPIOService) ? GPIO : !strcmp(name, kHeaderPWMService) ? PWM : !strcmp(name, kHeaderI2CService) ? I2C :
           !strcmp(name, kHeaderSPIService) ? SPI : -1;
}

/// For what a test plans: with a wrong name it would never happen, and the test would pass without it.
static int planned_service(const char *name) {
    int service = service_of(name);
    if (service < 0) { fprintf(stderr, "the simulated header has no service %s\n", name); abort(); }
    return service;
}

static bool sim_exists(const char *service, const char *name) {
    int number = service_of(service);
    pthread_mutex_lock(&lock);
    bool is_here = !away && !(number == PWM && pwm_away);
    pthread_mutex_unlock(&lock);
    if (number < I2C) return is_here && number >= 0 && !name;
    return is_here && name && (number == I2C ? !strcmp(name, "I2C1") : !strcmp(name, "SPI0") || !strcmp(name, "SPI1"));
}

static kern_return_t sim_open(const char *service, const char *name, io_connect_t *connection) {
    int number = service_of(service);
    if (number < 0 || (number < I2C) != !name) return kIOReturnNotFound;
    if (number == I2C && strcmp(name, "I2C1")) return kIOReturnNotFound;
    if (number == SPI && strcmp(name, "SPI0") && strcmp(name, "SPI1")) return kIOReturnNotFound;
    pthread_mutex_lock(&lock);
    kern_return_t result = away || (number == PWM && pwm_away) ? kIOReturnNotFound : number == SPI && !strcmp(name, "SPI0") && has_flash ? kIOReturnExclusiveAccess : kIOReturnSuccess;
    int place = 0;
    while (place < CONNECTIONS && connections[place].alive) place++;
    if (!result && place == CONNECTIONS) result = kIOReturnNoResources;
    if (!result && number == I2C) result = refused ? kIOReturnNotPrivileged : can_take(1 << 2 | 1 << 3, kPinBus, name) ? kIOReturnSuccess : kIOReturnExclusiveAccess;
    if (!result) {
        connections[place] = (Connection){ .alive = true, .service = number };
        if (name) strlcpy(connections[place].bus, name, sizeof(connections[place].bus));
        *connection = numbers_of[place] = (io_connect_t)(FIRST + ++opened * CONNECTIONS + place);
        if (number == GPIO) { gpio_connection = *connection; stopped = false; }
        if (number == I2C) connections[place].settings[0] = 100000;
        if (number == I2C) {
            take(&connections[place], 1 << 2 | 1 << 3, kPinBus, name);
            for (int i = 2; i <= 3; i++) { pins[i].pin.function = 3; pins[i].pin.pull = kGPIOPullUp; pins[i].pin.blind = 0; }
            settle(mach_absolute_time());
        }
    }
    pthread_mutex_unlock(&lock);
    return result;
}

static Connection *found(io_connect_t number) {
    if (number < FIRST + CONNECTIONS || (number - FIRST) / CONNECTIONS > (unsigned)opened) return NULL;
    int place = (int)((number - FIRST) % CONNECTIONS);
    return connections[place].alive && numbers_of[place] == number ? &connections[place] : NULL;
}

static void end_connection(io_connect_t number) {
    Connection *connection = found(number);
    if (!connection) return;
    let_go(connection, ALL_PINS);
    connection->alive = false;
    if (number == gpio_connection) {
        gpio_connection = 0;    // ends a call that waits
        waiting = 0;
        lost = 0;
        has_lost = false;
        pthread_cond_broadcast(&news);
    }
}

static void sim_close(io_connect_t connection) {
    pthread_mutex_lock(&lock);
    end_connection(connection);
    pthread_mutex_unlock(&lock);
}

static kern_return_t wait_for_events(uint64_t limit, uint64_t *numbers, HeaderEvent *events, size_t *size) {
    if (*size < sizeof(HeaderEvent)) return kIOReturnBadArgument;
    if (waits) return kIOReturnBusy;
    io_connect_t mine = gpio_connection;
    waits = true;
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (;;) {
        uint64_t pause = end_pauses();
        if (waiting || stopped || !limit || mine != gpio_connection) break;
        if (limit == UINT64_MAX && pause == UINT64_MAX) {
            pthread_cond_wait(&news, &lock);
        } else {
            uint64_t passed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
            if (passed >= limit) break;
            uint64_t left = limit - passed, now = mach_absolute_time(), until = pause == UINT64_MAX ? pause : pause > now ? ph_nanoseconds(pause - now) + 1 : 1;
            if (until < left) left = until;
            struct timespec time = { (time_t)(left / 1000000000), (long)(left % 1000000000) };
            pthread_cond_timedwait_relative_np(&news, &lock, &time);
        }
    }
    waits = false;
    if (mine != gpio_connection) return kIOReturnAborted;
    size_t count = 0, room = *size / sizeof(HeaderEvent);
    if (room > kGPIOEventsAtOnce) room = kGPIOEventsAtOnce;
    if (stopped) stopped = false;
    else for (; waiting && count < room; waiting--) { events[count++] = queue[first]; first = (first + 1) % KEPT; }
    *size = count * sizeof(HeaderEvent);
    numbers[0] = count;
    numbers[1] = lost;
    lost = 0;
    // There is room again: whoever has missed the last change of a pin hears of its level.
    for (int i = 0; i < kHeaderPins && waiting < KEPT; i++) {
        if (pins[i].has_missed && !pins[i].paused) find(i);
    }
    return kIOReturnSuccess;
}

// The number of scalars that each selector takes, and gives
static const uint32_t takes[kGPIOSelectors] = { 0, 0, 1, 1, 4, 0, 2, 3, 1, 0, 2, 1, 5 }, gives[kGPIOSelectors] = { 2, 0, 0, 0, 0, 1, 0, 1, 2, 0, 0, 0, 4 };

static kern_return_t answer(Connection *connection, uint32_t selector, const uint64_t *in, uint64_t *out, void *bytes, size_t *size) {
    uint32_t mask = takes[selector] && selector != kGPIOWait ? (uint32_t)in[0] : 0;
    bool names_pins = takes[selector] && selector != kGPIOWait;
    if (names_pins && (!in[0] || in[0] & ~(uint64_t)ALL_PINS)) return kIOReturnBadArgument;
    if (names_pins && refused) return kIOReturnNotPrivileged;
    for (int i = 0; i < kHeaderPins && names_pins && selector != kGPIOClaim; i++) if ((mask >> i & 1) && !is_ours(i)) return kIOReturnNotOpen;
    switch (selector) {
    case kHeaderInterface: out[0] = kHeaderVersion; out[1] = timed_away ? kGPIOTimed : kGPIOSelectors; return kIOReturnSuccess;
    case kGPIOLook:
        if (*size < sizeof(HeaderPin) * kHeaderPins) return kIOReturnBadArgument;
        for (int i = 0; i < kHeaderPins; i++) {
            ((HeaderPin *)bytes)[i] = pins[i].pin;
            ((HeaderPin *)bytes)[i].latch = pins[i].latch != 0;
        }
        *size = sizeof(HeaderPin) * kHeaderPins;
        return kIOReturnSuccess;
    case kGPIOClaim:
        if (!can_take(mask, kPinApp, "")) return kIOReturnExclusiveAccess;
        take(connection, mask, kPinApp, getprogname());
        return kIOReturnSuccess;
    case kGPIORelease: let_go(connection, mask); return kIOReturnSuccess;
    case kGPIOSetUp:
        if (in[1] > kGPIOAsIs || in[2] > kGPIOPullAsIs || in[3] & ~(uint64_t)(in[1] == kGPIOAsIs ? 0 : mask)) return kIOReturnBadArgument;
        for (int i = 0; i < kHeaderPins; i++) {
            if (!(mask >> i & 1)) continue;
            if (in[2] != kGPIOPullAsIs) pins[i].pin.pull = (uint8_t)in[2];
            if (in[1] == kGPIOAsIs) continue;
            end_pwm(i);
            pins[i].latch = in[3] >> i & 1;
            pins[i].pin.function = 5;
            pins[i].pin.blind = 0;
            pins[i].pin.output = in[1] == kGPIOOutput;
        }
        settle(mach_absolute_time());
        return kIOReturnSuccess;
    case kGPIORead:
        out[0] = 0;
        for (int i = 0; i < kHeaderPins; i++) out[0] |= (uint64_t)(signal_at(i) >= 0 ? level_of(i) : pins[i].pin.level) << i;
        return kIOReturnSuccess;
    case kGPIOWrite:
        if (in[1] & ~(uint64_t)mask) return kIOReturnBadArgument;
        for (int i = 0; i < kHeaderPins; i++) if (mask >> i & 1) pins[i].latch = in[1] >> i & 1;
        settle(mach_absolute_time());
        return kIOReturnSuccess;
    case kGPIOEdges:
        if (in[1] > kGPIOEdgesBoth) return kIOReturnBadArgument;
        if (in[2]) return kIOReturnUnsupported;
        end_pauses();
        // Switching the input on is no edge.
        for (int i = 0; i < kHeaderPins; i++) if ((mask >> i & 1) && in[1]) pins[i].pin.blind = 0;
        for (int i = 0; i < kHeaderPins; i++) if ((mask >> i & 1) && !pins[i].edges) pins[i].pin.level = (uint8_t)level_of(i);
        for (int i = 0; i < kHeaderPins; i++) {
            if (!(mask >> i & 1)) continue;
            bool was_watched = pins[i].edges;
            int level = pins[i].pin.level;
            pins[i].edges = (int)in[1];
            pins[i].has_missed = false;
            // An edge that nobody had asked for until now
            if (!was_watched) pins[i].known = (uint8_t)level;
            if (!was_watched && in[1] && pins[i].paused) store(i, next_moment(), kEventTooMany);        // the others have heard it already
            if (was_watched && !pins[i].paused) find(i);
        }
        pthread_cond_broadcast(&news);
        out[0] = 0;
        return kIOReturnSuccess;
    case kGPIOWait: return wait_for_events(in[0], out, bytes, size);
    case kGPIOStop: stopped = true; pthread_cond_broadcast(&news); return kIOReturnSuccess;
    case kGPIOKeep:
        for (int i = 0; i < kHeaderPins; i++) if (mask >> i & 1) pins[i].pin.keep = in[1] != 0;
        return kIOReturnSuccess;
    case kGPIOPutBack:
        for (int i = 0; i < kHeaderPins; i++) {
            if (!(mask >> i & 1)) continue;
            end_pwm(i);
            pins[i].edges = 0;          // for every connection of the process
            pins[i].before = pins[i].first;
            pins[i].left_pwm.runs = false;
            pins[i].pin.function = pins[i].first.function;
            pins[i].pin.output = pins[i].first.output;
            pins[i].latch = pins[i].first.latch;
            pins[i].pin.pull = pins[i].first.pull;
            pins[i].pin.blind = pins[i].first.blind;
        }
        settle(mach_absolute_time());
        return kIOReturnSuccess;
    default: return kIOReturnUnsupported;
    }
}

// MARK: Exact times

static bool is_one(uint64_t mask) { return mask && !(mask & (mask - 1)) && !(mask & ~(uint64_t)ALL_PINS); }

// With the lock held: whether the pins are this process's, and set up as they have to be
static kern_return_t can_time(int data, int clock) {
    if (!is_ours(data) || (clock >= 0 && !is_ours(clock))) return kIOReturnNotOpen;
    const Pin *in = &pins[data], *out = clock >= 0 ? &pins[clock] : NULL;
    bool good = in->pin.function == 5 && !in->pin.output && !in->pin.blind && !in->pwm.runs;
    if (out) good = good && out->pin.function == 5 && out->pin.output && !out->pin.blind && !out->latch && !out->pwm.runs;
    return good ? kIOReturnSuccess : kIOReturnBadArgument;
}

// With the lock held, which is free while a device is asked
static void move_clock(int pin, bool level, uint64_t lasted) {
    clocks[pin].level = level;
    clocks[pin].since = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    sim_clock_answer answer = clocks[pin].answer;
    void *context = clocks[pin].context;
    pthread_mutex_unlock(&lock);
    if (answer) answer(context, level, lasted);
    pthread_mutex_lock(&lock);
}

// With the lock held, which is free between two pieces, as the driver's is
static kern_return_t timed(Connection *connection, const uint64_t *in, uint64_t *out) {
    uint64_t kind = in[0], count = in[3], bits = in[4];
    bool good = is_one(in[1]);
    if (kind == kTimedReset) good = good && !in[2] && !count && !bits;
    else if (kind == kTimedOneWire) good = good && !in[2] && count >= 1 && count <= 64 && (count == 64 || !(bits >> count));
    else if (kind == kTimedClocked) good = good && is_one(in[2]) && in[2] != in[1] && count >= 1 && count <= 32 && !bits;
    else good = false;
    if (!good) return kIOReturnBadArgument;
    int data = __builtin_ctz((uint32_t)in[1]), clock = in[2] ? __builtin_ctz((uint32_t)in[2]) : -1;
    uint64_t done = 0, seen = 0, longest = 0;
    int outcome = kTimedDone;
    kern_return_t result = kIOReturnSuccess;
    do {
        pthread_mutex_unlock(&lock);
        pthread_mutex_lock(&pieces);
        pthread_mutex_lock(&lock);
        result = connection->alive ? can_time(data, clock) : kIOReturnAborted;
        if (result == kIOReturnSuccess) {
            pieces_done++;
            bool fails = trouble.count && !trouble.after;
            if (trouble.after) trouble.after--;
            else if (trouble.count) trouble.count--;
            if (fails) outcome = trouble.outcome;
            bool arrives = !fails || trouble.arrives, is_one_sent = bits >> done & 1, level = false;
            if (kind != kTimedClocked && !level_of(data)) {
                outcome = kTimedStuck;
            } else if (kind == kTimedClocked && arrives) {
                move_clock(clock, true, 0);
                move_clock(clock, false, 4000);
                level = level_of(data);
                longest = 4000;
            } else if (arrives) {
                sim_wire_answer answer = wires[data].answer;
                void *context = wires[data].context;
                pthread_mutex_unlock(&lock);
                level = answer ? answer(context, (int)kind, is_one_sent) : kind == kTimedOneWire;
                pthread_mutex_lock(&lock);
                if (kind == kTimedOneWire) level = level && is_one_sent;
                if (is_one_sent) longest = 15000;
            }
            if (outcome == kTimedDone) {
                seen |= (uint64_t)level << done;
                done += kind != kTimedReset;
            }
        }
        pthread_mutex_unlock(&pieces);
    } while (result == kIOReturnSuccess && outcome == kTimedDone && done < count);
    if (result != kIOReturnSuccess) return result;
    out[0] = (uint64_t)outcome;
    out[1] = done;
    out[2] = seen;
    out[3] = longest;
    return kIOReturnSuccess;
}

// After a call that may have moved a pin: the devices whose clock it is hear of it
static void tell_clocks(void) {
    pthread_mutex_lock(&pieces);
    pthread_mutex_lock(&lock);
    for (int i = 0; i < kHeaderPins; i++) {
        bool level = pins[i].pin.output && pins[i].latch;
        if (clocks[i].answer && level != clocks[i].level) move_clock(i, level, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - clocks[i].since);
    }
    pthread_mutex_unlock(&lock);
    pthread_mutex_unlock(&pieces);
}

static kern_return_t gpio_call(Connection *connection, uint32_t selector, const uint64_t *in, uint32_t in_count, const void *bytes, size_t byte_count,
                              uint64_t *out, uint32_t *out_count, void *bytes_out, size_t *byte_count_out) {
    if (selector >= (timed_away ? kGPIOTimed : kGPIOSelectors)) return kIOReturnUnsupported;
    bool gives_bytes = selector == kGPIOLook || selector == kGPIOWait;
    // As strict as the kernel is about counts.
    if (in_count != takes[selector] || bytes || byte_count || (out_count ? *out_count : 0) != gives[selector] ||
        (gives_bytes ? !bytes_out || !byte_count_out : bytes_out || byte_count_out)) return kIOReturnBadArgument;
    return selector == kGPIOTimed ? timed(connection, in, out) : answer(connection, selector, in, out, bytes_out, byte_count_out);
}

// MARK: PWM

static kern_return_t pwm_call(uint32_t selector, const uint64_t *in, uint32_t in_count, const void *bytes, size_t size) {
    if (refused) return kIOReturnNotPrivileged;
    if (selector == kPWMSet) {
        size_t count = size / sizeof(PWMSignal);
        const PWMSignal *signals = bytes;
        if (in_count || !bytes || !count || count > 4 || size % sizeof(PWMSignal)) return kIOReturnBadArgument;
        for (size_t i = 0; i < count; i++) {
            if (signals[i].pin >= kHeaderPins || channel(signals[i].pin) < 0 || signals[i].cycle < kPWMShortest || signals[i].cycle > kPWMLongest ||
                signals[i].pulse > signals[i].cycle || signals[i].inverted > 1) return kIOReturnBadArgument;
            for (size_t j = 0; j < sizeof(signals[i].reserved); j++) if (signals[i].reserved[j]) return kIOReturnBadArgument;
            if (!is_ours(signals[i].pin)) return kIOReturnNotOpen;
            for (size_t j = 0; j < i; j++) if (signals[j].pin != signals[i].pin && channel(signals[j].pin) == channel(signals[i].pin)) return kIOReturnBadArgument;
            if (is_channel_busy(signals[i].pin)) return kIOReturnExclusiveAccess;
        }
        uint64_t now = mach_absolute_time();
        settle(now);
        for (size_t i = 0; i < count; i++) {
            Pin *pin = &pins[signals[i].pin];
            if (!pin->pwm.runs) {
                pin->pwm.under_function = pin->pin.function;
                pin->pwm.under_output = pin->pin.output;
                pin->pwm.start = now;
            }
            pin->pwm.runs = true;
            pin->pwm.signal = signals[i];
            pin->pin.function = signals[i].pin >= 18 ? 3 : 0;
            pin->pin.output = 1;
            pin->pin.blind = 0;
        }
        settle(now);
        start_ticker();
        return kIOReturnSuccess;
    }
    if (selector == kPWMStop) {
        if (in_count != 1 || bytes || size || !in[0] || in[0] & ~(uint64_t)ALL_PINS) return kIOReturnBadArgument;
        for (int i = 0; i < kHeaderPins; i++) if ((in[0] >> i & 1) && (!is_ours(i) || !pins[i].pwm.runs)) return kIOReturnNotOpen;
        for (int i = 0; i < kHeaderPins; i++) if (in[0] >> i & 1) end_pwm(i);
        settle(mach_absolute_time());
        return kIOReturnSuccess;
    }
    return kIOReturnUnsupported;
}

// MARK: I2C, with devices that have 256 registers: the first byte of a write says which one, and it goes on from there

static void i2c_transfer(int address, const I2CMessage *messages, size_t count, const uint8_t *writes, uint8_t *reads, uint64_t *out) {
    Device *device = &devices[address];
    out[0] = kTransferDone;
    if (stuck) { out[0] = kTransferBusStuck; return; }
    if (!device->there) { out[0] = kTransferNoDevice; return; }
    int total = 0;
    for (size_t i = 0; i < count; i++) {
        size_t length = messages[i].length;
        out[1] = i;
        out[2] = 0;
        if (device->answer) {
            bool is_read = messages[i].flags & kI2CRead;
            uint8_t bytes[kI2CBytes];
            if (!is_read) memcpy(bytes, writes, length);
            else memset(bytes, 0xFF, length);           // nobody pulls the line down
            sim_i2c_answer answer = device->answer;
            void *context = device->context;
            pthread_mutex_unlock(&lock);
            size_t taken = answer(context, is_read, bytes, length);
            pthread_mutex_lock(&lock);
            if (taken == SIM_NOT_THERE) { out[0] = kTransferNoDevice; return; }
            if (!is_read && taken < length) { out[0] = kTransferNoAnswer; out[2] = taken; return; }
            if (is_read) {
                if ((messages[i].flags & kI2CLengthFromDevice) && (size_t)bytes[0] + 1 < length) length = (size_t)bytes[0] + 1;
                memcpy(reads, bytes, length);
                reads += messages[i].length;
            } else {
                writes += length;
            }
            out[2] = length;
            continue;
        }
        for (size_t byte = 0; byte < length; byte++) {
            if (disturbed_after >= 0 && total++ >= disturbed_after) { out[0] = kTransferDisturbed; return; }
            if (messages[i].flags & kI2CRead) {
                reads[byte] = device->memory[device->next++];
                if (!byte && (messages[i].flags & kI2CLengthFromDevice) && (size_t)reads[0] + 1 < length) length = (size_t)reads[0] + 1;
            } else {
                if (byte >= device->accepts) { out[0] = kTransferNoAnswer; return; }
                if (byte) device->memory[device->next++] = writes[byte];
                else device->next = writes[0];
            }
            out[2]++;
        }
        if (messages[i].flags & kI2CRead) reads += messages[i].length;
        else writes += length;
    }
}

static kern_return_t i2c_call(Connection *connection, uint32_t selector, const uint64_t *in, uint32_t in_count, const uint8_t *bytes, size_t size,
                              uint64_t *out, uint32_t out_count, uint8_t *read, size_t *read_size) {
    if (selector == kI2CSetUp) {
        if (in_count != 2 || bytes || size || out_count != 1 || read || !in[0] || in[0] > 1000000 || in[1] > 1000) return kIOReturnBadArgument;
        memcpy(connection->settings, in, 2 * sizeof(*in));
        out[0] = in[0];
        return kIOReturnSuccess;
    }
    if (selector != kI2CTransfer) return kIOReturnUnsupported;
    if (in_count != 2 || out_count != 3 || in[0] > 127 || !in[1] || in[1] > kI2CMessages || size < in[1] * sizeof(I2CMessage)) return kIOReturnBadArgument;
    I2CMessage messages[kI2CMessages];
    size_t count = (size_t)in[1], written = 0, wanted = 0;
    memcpy(messages, bytes, count * sizeof(I2CMessage));
    for (size_t i = 0; i < count; i++) {
        bool reads = messages[i].flags & kI2CRead;
        if (messages[i].flags & ~(kI2CRead | kI2CLengthFromDevice) || (!messages[i].length && (reads || count > 1)) ||
            ((messages[i].flags & kI2CLengthFromDevice) && (!reads || i + 1 < count))) return kIOReturnBadArgument;
        *(reads ? &wanted : &written) += messages[i].length;
    }
    if (written + wanted > kI2CBytes || size != count * sizeof(I2CMessage) + written || (read_size ? *read_size : 0) != wanted || (wanted && !read)) return kIOReturnBadArgument;
    if (!messages[0].length && !address_alone) return kIOReturnUnsupported;
    if (wanted) memset(read, 0, wanted);
    out[0] = out[1] = out[2] = 0;
    transfers++;
    memcpy(i2c_settings, connection->settings, sizeof(i2c_settings));
    i2c_transfer((int)in[0], messages, count, bytes + count * sizeof(I2CMessage), read, out);
    return kIOReturnSuccess;
}

// MARK: SPI

// 200 MHz by an even number, at most 65534, and 50 MHz at most. As RP1Header reckons: a speed that was told gives the same one again. 0: it cannot be that slow
static uint64_t spi_speed(uint64_t wanted) {
    if (wanted < 200000000 / 65534) return 0;
    uint64_t divisor = wanted >= 50000000 ? 4 : 200000000 / (wanted + 1) + 1;
    return 200000000 / (divisor + divisor % 2);
}

static kern_return_t spi_call(Connection *connection, uint32_t selector, const uint64_t *in, uint32_t in_count, const uint8_t *bytes, size_t size,
                              uint64_t *out, uint32_t out_count, uint8_t *read, size_t *read_size) {
    if (selector == kSPISetUp) {
        bool is_first = !strcmp(connection->bus, "SPI0");
        if (in_count != 4 || bytes || size || out_count != 1 || read || (in[0] > (is_first ? 1 : 2) && in[0] != kSPINoChipSelect) || in[1] > 3 || !in[2] || in[3] > 7) return kIOReturnBadArgument;
        if (!spi_speed(in[2])) return kIOReturnUnsupported;
        if (refused) return kIOReturnNotPrivileged;
        int select = is_first ? 8 : 18, out_pin = is_first ? 10 : 20;
        uint32_t needed = 1u << out_pin | (in[3] & kSPIOnlyWrites ? 0 : 1u << (out_pin - 1)) | (in[3] & kSPINoClock ? 0 : 1u << (out_pin + 1)) |
                          (in[0] <= 2 ? 1u << (select - in[0]) : 0);
        if (!can_take(needed, kPinBus, connection->bus)) return kIOReturnExclusiveAccess;
        // As the driver says it: one connection is one device.
        for (int i = 0; i < CONNECTIONS && in[0] <= 2; i++) {
            const Connection *other = &connections[i];
            if (other != connection && other->alive && (other->claims >> (select - in[0]) & 1) && !strcmp(other->bus, connection->bus)) return kIOReturnExclusiveAccess;
        }
        let_go(connection, connection->claims & ~needed);
        take(connection, needed, kPinBus, connection->bus);
        for (int i = 7; i <= 21; i++) if (needed >> i & 1) { pins[i].pin.function = i <= select ? 5 : 0; pins[i].pin.blind = 0; }
        memcpy(connection->settings, in, sizeof(connection->settings));
        connection->is_set_up = true;
        // Nothing runs now, as each call waits here for the one before. A connection that is only open does not count.
        bool is_alone = true;
        for (int i = 0; i < CONNECTIONS; i++) {
            const Connection *other = &connections[i];
            is_alone &= other == connection || !other->alive || !other->is_set_up || strcmp(other->bus, connection->bus);
        }
        if (is_alone) rests[!is_first] = in[1] >> 1 & 1;
        settle(mach_absolute_time());
        out[0] = connection->settings[2] = spi_speed(in[2]);
        return kIOReturnSuccess;
    }
    if (selector != kSPITransfer) return kIOReturnUnsupported;
    if (!connection->is_set_up) return kIOReturnNotOpen;
    if (in_count != 1 || out_count != 3 || !in[0] || in[0] > kSPIParts || size < in[0] * sizeof(SPIPart)) return kIOReturnBadArgument;
    SPIPart parts[kSPIParts];
    size_t count = (size_t)in[0], length = 0, written = 0, wanted = 0;
    double seconds = 0;
    memcpy(parts, bytes, count * sizeof(SPIPart));
    for (size_t i = 0; i < count; i++) {
        if (parts[i].flags > 7 || parts[i].length > kSPIBytes || (parts[i].speed && !spi_speed(parts[i].speed))) return kIOReturnBadArgument;
        length += parts[i].length;
        if (parts[i].flags & kSPIWrite) written += parts[i].length;
        if (parts[i].flags & kSPIRead) wanted += parts[i].length;
        seconds += parts[i].length * 8.0 / (parts[i].speed ? parts[i].speed : (double)connection->settings[2]) + parts[i].pause / 1e6;
    }
    if (length > kSPIBytes || seconds > kSPILongest || size != count * sizeof(SPIPart) + written || (read_size ? *read_size : 0) != wanted || (wanted && !read)) return kIOReturnBadArgument;
    rests[connection->bus[3] - '0'] = connection->settings[1] >> 1 & 1;      // before the chip select
    settle(mach_absolute_time());
    const uint8_t *next = bytes + count * sizeof(SPIPart);
    record = (sim_spi_record){ .chip_select = (int)connection->settings[0], .mode = (int)connection->settings[1], .speed = (uint32_t)connection->settings[2],
                               .flags = (uint32_t)connection->settings[3], .length = (uint32_t)length, .selections = 1 };
    memcpy(last_parts, parts, count * sizeof(SPIPart));
    size_t position = 0;
    for (size_t i = 0; i < count; i++) {
        if (parts[i].flags & kSPIWrite) { memcpy(sent + position, next, parts[i].length); next += parts[i].length; }
        else memset(sent + position, 0, parts[i].length);
        if ((parts[i].flags & kSPIDeselectAfter) && i + 1 < count) record.selections++;
        position += parts[i].length;
    }
    // A device, a wire from data out to data in, or nothing that answers.
    int bus = connection->bus[3] - '0', chip_select = record.chip_select;
    sim_spi_answer answer = spi_answers[bus];
    void *context = spi_contexts[bus];
    if (answer) {
        memset(received, 0, length);
        pthread_mutex_unlock(&lock);
        // It sees one piece for each time that it is selected.
        for (size_t i = 0, start = 0, end = 0; i < count; i++) {
            end += parts[i].length;
            if (i + 1 < count && !(parts[i].flags & kSPIDeselectAfter)) continue;
            if (end > start) answer(context, chip_select, sent + start, received + start, end - start);
            start = end;
        }
        pthread_mutex_lock(&lock);
    }
    position = 0;
    for (size_t i = 0; i < count; i++) {
        if (parts[i].flags & kSPIRead) {
            if (answer) memcpy(read, received + position, parts[i].length);
            else if (looped) memcpy(read, sent + position, parts[i].length);
            else memset(read, 0, parts[i].length);
            read += parts[i].length;
        }
        position += parts[i].length;
    }
    transfers++;
    out[0] = kTransferDone;
    out[1] = length;
    out[2] = gaps;
    return kIOReturnSuccess;
}

static kern_return_t call(io_connect_t number, uint32_t selector, const uint64_t *in, uint32_t in_count, const void *bytes, size_t byte_count,
                              uint64_t *out, uint32_t *out_count, void *bytes_out, size_t *byte_count_out) {
    pthread_mutex_lock(&lock);
    Connection *connection = found(number);
    bool is_bus = connection && connection->service >= I2C;
    if (is_bus) {
        pthread_mutex_unlock(&lock);
        pthread_mutex_lock(&buses);
        pthread_mutex_lock(&lock);
        connection = found(number);
    }
    kern_return_t result = MACH_SEND_INVALID_DEST;
    bool fails = connection && failure.is_set && failure.service == connection->service && failure.selector == selector;
    if (fails) failure.is_set = false;
    if (fails && !failure.is_done) {
        result = failure.error;
        pthread_mutex_unlock(&lock);
        if (is_bus) pthread_mutex_unlock(&buses);
        return result;
    }
    uint32_t room = out_count ? *out_count : 0;
    if (connection && connection->service == GPIO) {
        result = gpio_call(connection, selector, in, in_count, bytes, byte_count, out, out_count, bytes_out, byte_count_out);
    } else if (connection && connection->service == PWM) {
        result = room || bytes_out || byte_count_out ? kIOReturnBadArgument : pwm_call(selector, in, in_count, bytes, byte_count);
    } else if (connection) {
        result = (connection->service == I2C ? i2c_call : spi_call)(connection, selector, in, in_count, bytes, byte_count, out, room, bytes_out, byte_count_out);
    }
    if (fails) result = failure.error;
    pthread_mutex_unlock(&lock);
    if (is_bus) pthread_mutex_unlock(&buses);
    return result;
}

// The action that is meant for this moment, which comes once
static void (*action_for(int service, uint32_t selector, bool after))(void) {
    pthread_mutex_lock(&lock);
    void (*action)(void) = moment.action && moment.service == service && moment.selector == selector && moment.after == after ? moment.action : NULL;
    if (action) moment.action = NULL;
    pthread_mutex_unlock(&lock);
    return action;
}

static kern_return_t sim_call(io_connect_t number, uint32_t selector, const uint64_t *in, uint32_t in_count, const void *bytes, size_t byte_count,
                              uint64_t *out, uint32_t *out_count, void *bytes_out, size_t *byte_count_out) {
    pthread_mutex_lock(&lock);
    Connection *connection = found(number);
    int service = connection ? connection->service : -1;
    uint64_t slow = service == GPIO && selector == kGPIOWrite && in_count == 2 ? (in[1] ? slow_rises : slow_others) : 0;
    pthread_mutex_unlock(&lock);
    void (*action)(void) = action_for(service, selector, false);
    if (action) action();
    // As a call into the kernel does, it keeps the processor busy.
    for (uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); slow && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start < slow;) {}
    kern_return_t result = call(number, selector, in, in_count, bytes, byte_count, out, out_count, bytes_out, byte_count_out);
    if (service == GPIO && selector != kGPIOTimed && selector != kGPIOWait) tell_clocks();
    action = action_for(service, selector, true);
    if (action) action();
    return result;
}

static const HeaderPort simulated_port = { sim_open, sim_exists, sim_close, sim_call };

void sim_start(void) {
    ph_use_port(&simulated_port);
    pthread_mutex_lock(&lock);
    mach_timebase_info(&units);
    signals_done = 0;
    memset(rests, 0, sizeof(rests));
    for (int i = 0; i < kHeaderPins; i++) {
        // GPIO 0 to 8 are pulled up after a start, the others down. None has a function, and their inputs are off.
        HeaderPin pin = { .function = 31, .pull = i <= 8 ? kGPIOPullUp : kGPIOPullDown, .blind = i < 8 || (i > 11 && i != 14 && i != 15) };
        if (i >= 8 && i <= 11) { pin.holder = kPinDriver; pin.function = i == 8 ? 31 : 0; pin.output = i == 8; strlcpy(pin.name, "NVRAM flash", sizeof(pin.name)); }
        if (i == 14 || i == 15) { pin.holder = kPinConsole; pin.function = 4; pin.pull = kGPIOPullUp; strlcpy(pin.name, "console", sizeof(pin.name)); }
        pins[i] = (Pin){ .pin = pin, .outside = -1, .latch = i == 8, .wire = -1 };
        pins[i].pin.level = (uint8_t)level_of(i);
    }
    first = waiting = 0;
    lost = 0;
    has_lost = false;
    has_flash = true;
    stopped = refused = stuck = looped = away = pwm_away = failure.is_set = false;
    address_alone = true;
    moment.action = NULL;
    slow_rises = slow_others = most_edges = 0;
    memset(wires, 0, sizeof(wires));
    memset(clocks, 0, sizeof(clocks));
    memset(&trouble, 0, sizeof(trouble));
    pieces_done = 0;
    timed_away = false;
    memset(last_parts, 0, sizeof(last_parts));
    memset(i2c_settings, 0, sizeof(i2c_settings));
    disturbed_after = -1;
    gaps = transfers = 0;
    record = (sim_spi_record){ 0 };
    memset(spi_answers, 0, sizeof(spi_answers));
    memset(devices, 0, sizeof(devices));
    pthread_mutex_unlock(&lock);
}

void sim_remove_console(void) {
    pthread_mutex_lock(&lock);
    for (int i = 14; i <= 15; i++) pins[i].pin = (HeaderPin){ .pull = kGPIOPullDown, .function = pins[27].pin.function, .blind = pins[27].pin.blind };
    pthread_mutex_unlock(&lock);
}

void sim_remove_flash(void) {
    pthread_mutex_lock(&lock);
    has_flash = false;
    for (int i = 8; i <= 11; i++) {
        pins[i] = (Pin){ .pin = { .function = 31, .pull = i <= 8 ? kGPIOPullUp : kGPIOPullDown, .blind = 1 }, .outside = -1, .wire = -1 };
        pins[i].pin.level = (uint8_t)level_of(i);
    }
    pthread_mutex_unlock(&lock);
}

void sim_end(void) { ph_use_port(&driver_port); }

static bool is_pin(int pin) { return pin >= 0 && pin < kHeaderPins; }

void sim_wire_device(int pin, sim_wire_answer answer, void *context) {
    if (!is_pin(pin)) return;
    pthread_mutex_lock(&pieces);
    pthread_mutex_lock(&lock);
    wires[pin].answer = answer;
    wires[pin].context = context;
    pthread_mutex_unlock(&lock);
    pthread_mutex_unlock(&pieces);
}

void sim_clock_device(int pin, sim_clock_answer answer, void *context) {
    if (!is_pin(pin)) return;
    pthread_mutex_lock(&pieces);
    pthread_mutex_lock(&lock);
    clocks[pin].answer = answer;
    clocks[pin].context = context;
    clocks[pin].level = pins[pin].pin.output && pins[pin].latch;
    clocks[pin].since = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    pthread_mutex_unlock(&lock);
    pthread_mutex_unlock(&pieces);
}

void sim_timed_trouble(int outcome, uint32_t after, uint32_t count, bool arrives) {
    pthread_mutex_lock(&lock);
    trouble.outcome = outcome;
    trouble.after = after;
    trouble.count = count;
    trouble.arrives = arrives;
    pthread_mutex_unlock(&lock);
}

uint64_t sim_timed_pieces(void) {
    pthread_mutex_lock(&lock);
    uint64_t done = pieces_done;
    pthread_mutex_unlock(&lock);
    return done;
}

void sim_timed_away(bool is_away) {
    pthread_mutex_lock(&lock);
    timed_away = is_away;
    pthread_mutex_unlock(&lock);
}

void sim_drive(int pin, int level) {
    if (!is_pin(pin)) return;
    pthread_mutex_lock(&lock);
    pins[pin].outside = level;
    settle(next_moment());
    pthread_mutex_unlock(&lock);
}

void sim_drive_together(uint32_t mask, uint32_t levels) {
    pthread_mutex_lock(&lock);
    for (int i = 0; i < kHeaderPins; i++) if (mask >> i & 1) pins[i].outside = levels >> i & 1;
    settle(next_moment());
    pthread_mutex_unlock(&lock);
}

void sim_play(int pin, const uint64_t *pauses_ns, const int *levels, size_t count) {
    if (!is_pin(pin)) return;
    uint64_t time = mach_absolute_time(), end = time;
    for (size_t i = 1; i < count; i++) end += pauses_ns[i] * units.denom / units.numer;
    mach_wait_until(end);
    pthread_mutex_lock(&lock);
    // All of them were meanwhile, so their times are exact.
    for (size_t i = 0; i < count; i++) {
        if (i) time += pauses_ns[i] * units.denom / units.numer;
        pins[pin].outside = levels[i];
        settle(time);
    }
    pthread_mutex_unlock(&lock);
}

void sim_merge(int pin, int level, int flags) {
    if (!is_pin(pin)) return;
    pthread_mutex_lock(&lock);
    pins[pin].outside = level;
    pins[pin].pin.level = (uint8_t)level_of(pin);
    if (pins[pin].edges) store(pin, next_moment(), flags);
    pthread_cond_broadcast(&news);
    pthread_mutex_unlock(&lock);
}

void sim_connect(int pin, int other) {
    if (!is_pin(pin) || !is_pin(other)) return;
    pthread_mutex_lock(&lock);
    pins[pin].wire = other;
    pins[other].wire = pin;
    settle(mach_absolute_time());
    pthread_mutex_unlock(&lock);
}

static void occupy(int pin, int holder, const char *name) {
    if (!is_pin(pin)) return;
    pthread_mutex_lock(&lock);
    pins[pin].pin.holder = name ? holder : kPinFree;
    pins[pin].pin.process = name && holder == kPinApp ? 4321 : 0;
    strlcpy(pins[pin].pin.name, name ? name : "", sizeof(pins[pin].pin.name));
    if (holder == kPinBus) pins[pin].pin.function = name ? 4 : 31;      // some function that is not GPIO
    pthread_mutex_unlock(&lock);
}

void sim_occupy(int pin, const char *program) { occupy(pin, kPinApp, program); }
void sim_occupy_by_bus(int pin, const char *bus) { occupy(pin, kPinBus, bus); }

void sim_refuse(bool refuse) {
    pthread_mutex_lock(&lock);
    refused = refuse;
    pthread_mutex_unlock(&lock);
}

void sim_restart_driver(void) {
    pthread_mutex_lock(&lock);
    for (int i = 0; i < CONNECTIONS; i++) if (connections[i].alive) end_connection(numbers_of[i]);
    pthread_mutex_unlock(&lock);
}

void sim_restart_service(const char *name) {
    int service = service_of(name);
    pthread_mutex_lock(&lock);
    for (int i = 0; i < CONNECTIONS; i++) if (connections[i].alive && connections[i].service == service) end_connection(numbers_of[i]);
    for (int i = 0; i < kHeaderPins && service == PWM; i++) end_pwm(i);
    settle(mach_absolute_time());
    pthread_mutex_unlock(&lock);
}

void sim_driver_away(bool is_away) {
    pthread_mutex_lock(&lock);
    away = is_away;
    for (int i = 0; i < CONNECTIONS && away; i++) if (connections[i].alive) end_connection(numbers_of[i]);
    pthread_mutex_unlock(&lock);
}

void sim_pwm_away(bool is_away) {
    if (is_away) sim_restart_service(kHeaderPWMService);
    pthread_mutex_lock(&lock);
    pwm_away = is_away;
    pthread_mutex_unlock(&lock);
}

void sim_at_call(const char *service, uint32_t selector, bool after, void (*action)(void)) {
    pthread_mutex_lock(&lock);
    moment.service = planned_service(service);
    moment.selector = selector;
    moment.after = after;
    moment.action = action;
    pthread_mutex_unlock(&lock);
}

void sim_fail_call(const char *service, uint32_t selector, int error, bool is_done) {
    pthread_mutex_lock(&lock);
    failure.service = planned_service(service);
    failure.selector = selector;
    failure.error = error;
    failure.is_done = is_done;
    failure.is_set = true;
    pthread_mutex_unlock(&lock);
}

void sim_slow_writes(uint64_t rises_ns, uint64_t others_ns) {
    pthread_mutex_lock(&lock);
    slow_rises = rises_ns;
    slow_others = others_ns;
    pthread_mutex_unlock(&lock);
}

void sim_limit_edges(uint32_t count) {
    pthread_mutex_lock(&lock);
    most_edges = count;
    pthread_mutex_unlock(&lock);
}

int sim_pwm_set(const PWMSignal *signals, size_t count) {
    pthread_mutex_lock(&lock);
    kern_return_t result = pwm_call(kPWMSet, NULL, 0, signals, count * sizeof(PWMSignal));
    pthread_mutex_unlock(&lock);
    return result;
}

bool sim_pwm(int pin, PWMSignal *signal) {
    if (!is_pin(pin)) return false;
    pthread_mutex_lock(&lock);
    bool runs = pins[pin].pwm.runs;
    if (runs && signal) *signal = pins[pin].pwm.signal;
    pthread_mutex_unlock(&lock);
    return runs;
}

static bool is_address(int address) { return address >= 0 && address < 128; }

void sim_i2c_add(int address, size_t accepts) {
    if (!is_address(address)) return;
    pthread_mutex_lock(&lock);
    devices[address] = (Device){ .there = true, .accepts = accepts };
    pthread_mutex_unlock(&lock);
}

void sim_i2c_device(int address, sim_i2c_answer answer, void *context) {
    if (!is_address(address)) return;
    pthread_mutex_lock(&lock);
    devices[address] = (Device){ .there = answer != NULL, .answer = answer, .context = context };
    pthread_mutex_unlock(&lock);
}

void sim_spi_device(int bus, sim_spi_answer answer, void *context) {
    if (bus < 0 || bus > 1) return;
    pthread_mutex_lock(&lock);
    spi_answers[bus] = answer;
    spi_contexts[bus] = context;
    pthread_mutex_unlock(&lock);
}

void sim_i2c_poke(int address, uint8_t place, const uint8_t *bytes, size_t count) {
    if (!is_address(address)) return;
    pthread_mutex_lock(&lock);
    for (size_t i = 0; i < count; i++) devices[address].memory[(place + i) % 256] = bytes[i];
    pthread_mutex_unlock(&lock);
}

uint8_t sim_i2c_peek(int address, uint8_t place) {
    if (!is_address(address)) return 0;
    pthread_mutex_lock(&lock);
    uint8_t byte = devices[address].memory[place];
    pthread_mutex_unlock(&lock);
    return byte;
}

void sim_i2c_trouble(bool is_stuck, int is_disturbed_after) {
    pthread_mutex_lock(&lock);
    stuck = is_stuck;
    disturbed_after = is_disturbed_after;
    pthread_mutex_unlock(&lock);
}

void sim_i2c_last(uint64_t *speed, uint64_t *limit_ms) {
    pthread_mutex_lock(&lock);
    *speed = i2c_settings[0];
    *limit_ms = i2c_settings[1];
    pthread_mutex_unlock(&lock);
}

void sim_i2c_allow_address_alone(bool allow) {
    pthread_mutex_lock(&lock);
    address_alone = allow;
    pthread_mutex_unlock(&lock);
}

void sim_spi_loop(bool loop, uint32_t with_gaps) {
    pthread_mutex_lock(&lock);
    looped = loop;
    gaps = with_gaps;
    pthread_mutex_unlock(&lock);
}

sim_spi_record sim_spi_last(uint8_t *bytes, size_t size) {
    pthread_mutex_lock(&lock);
    sim_spi_record last = record;
    if (bytes) memcpy(bytes, sent, size < last.length ? size : last.length);
    pthread_mutex_unlock(&lock);
    return last;
}

SPIPart sim_spi_last_part(size_t index) {
    pthread_mutex_lock(&lock);
    SPIPart part = index < kSPIParts ? last_parts[index] : (SPIPart){ 0 };
    pthread_mutex_unlock(&lock);
    return part;
}

uint32_t sim_transfers(void) {
    pthread_mutex_lock(&lock);
    uint32_t count = transfers;
    pthread_mutex_unlock(&lock);
    return count;
}

#endif
