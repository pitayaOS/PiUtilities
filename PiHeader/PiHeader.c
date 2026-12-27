// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#include "PiHeader.h"
#include "HeaderPort.h"
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define ALL_PINS ((1u << kHeaderPins) - 1)

typedef struct {
    ph_edge_handler handler;    // NULL: nobody watches this pin
    void *context;
    uint64_t watch;             // pins with the same number were given to ph_watch() together
    uint32_t pins;              // these
    uint64_t since;             // edges from before may still wait in the driver, for whatever watched the pin then
    int edges, mode;
    uint64_t debounce;          // in the units of mach_absolute_time()
    uint64_t quiet_until;       // PH_REPORT_FIRST
    bool pending;               // PH_REPORT_STEADY and PH_REPORT_QUIET: an edge that waits until its time is over
    uint64_t due;
    HeaderEvent edge;
    int reported;               // the level that was reported last
    bool has_begun;             // ph_watch() has said PH_OK, so the handler is told if the driver ends
    bool has_gap;               // the driver has lost edges, and the handler does not know it yet
    bool has_news;              // an edge has come since the watch began
} Watch;

// watching: changes of what is watched, one after the other. setup: opening and closing. state: the fields below, never held during a call that waits
static pthread_mutex_t watching = PTHREAD_MUTEX_INITIALIZER, setup = PTHREAD_MUTEX_INITIALIZER, state = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t delivered = PTHREAD_COND_INITIALIZER;
const HeaderPort *ph_port = &driver_port;
static io_connect_t gpio;
static uint64_t generation;                 // of the connection, whose number alone may come again. Changed with setup and state locked
static Watch watches[kHeaderPins];          // those of an older generation are gone
static Watch endings[kHeaderPins];          // gone with the driver, and their handlers are still to be told
static uint64_t last_watch;
static uint32_t delivering;                 // the pins of the watch whose handler runs now, or 0
static void *delivering_to;                 // the context of that handler
static uint64_t deliveries;                 // so many handlers were called so far
// The newest edge thread. It first waits until the one before it has ended, so that there is never more than one handler at a time
static pthread_t edge_thread;
static uint64_t edge_generation;
static bool has_edge_thread, edge_thread_ended, edge_thread_must_end;
static _Thread_local bool is_edge_thread;
static _Thread_local uint64_t handler_delay;
static volatile bool forked;

static void in_child(void) { forked = true; }
bool ph_is_forked(void) { return forked; }
__attribute__((constructor)) static void at_start(void) { pthread_atfork(NULL, NULL, in_child); }

static mach_timebase_info_data_t base;
static void read_base(void) { mach_timebase_info(&base); }
static mach_timebase_info_data_t timebase(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, read_base);
    return base;
}
uint64_t ph_nanoseconds(uint64_t time) {
    mach_timebase_info_data_t units = timebase();
    return (uint64_t)((__uint128_t)time * units.numer / units.denom);
}
static uint64_t ticks(uint64_t nanoseconds) {
    mach_timebase_info_data_t units = timebase();
    return (uint64_t)((__uint128_t)nanoseconds * units.denom / units.numer);
}

const char *ph_error_text(int error) {
    switch (error) {
    case PH_OK: return "No error.";
    case PH_NO_DRIVER: return "The driver RP1Header is not loaded, or this computer is not a Raspberry Pi 5.";
    case PH_BUSY: return "Another program or a driver is using this pin.";
    case PH_NOT_ALLOWED: return "Only the user who is logged in at the Pi's screen may use the pins. Over ssh, or when the Pi starts, use sudo.";
    case PH_NOT_CLAIMED: return "This program has not claimed the pin.";
    case PH_BAD_ARGUMENT: return "There is no such pin or bus, or a value is out of range.";
    case PH_UNSUPPORTED: return "This is not possible on this pin, or the header's driver cannot do it.";
    case PH_FORKED: return "This process was made by fork(), and the pins belong to the process that it was copied from.";
    case PH_NO_BUS: return "The header's driver does not offer this bus.";
    case PH_NO_DEVICE: return "No device answers at this I2C address.";
    case PH_NO_ANSWER: return "The I2C device did not accept a byte.";
    case PH_TIMEOUT: return "The transfer took too long.";
    case PH_BUS_STUCK: return "A device holds the I2C bus. Check its wiring and power.";
    case PH_DISTURBED: return "The I2C transfer was disturbed.";
    case PH_LATE: return "macOS was too busy for the sensor's exact times. Try again.";
    case PH_LINE_LOW: return "The 1-Wire line stays low, or rises too slowly. Check for a short, and for the resistor between the data line and 3.3 V: 4.7 kilohms are right.";
    default: return "The header's driver reported an error.";
    }
}

int ph_error_of(kern_return_t result) {
    switch (result) {
    case kIOReturnSuccess: return PH_OK;
    case kIOReturnNotFound: case kIOReturnNoDevice: case kIOReturnNotReady: case kIOReturnAborted: case MACH_SEND_INVALID_DEST: return PH_NO_DRIVER;
    case kIOReturnExclusiveAccess: return PH_BUSY;
    case kIOReturnNotPrivileged: case kIOReturnNotPermitted: return PH_NOT_ALLOWED;
    case kIOReturnNotOpen: return PH_NOT_CLAIMED;
    case kIOReturnBadArgument: return PH_BAD_ARGUMENT;
    case kIOReturnUnsupported: return PH_UNSUPPORTED;
    default: return PH_FAILED;
    }
}

uint64_t ph_generation(void) {
    // The lock may have been taken when the process was copied, by a thread that is not here.
    if (forked) return 0;
    pthread_mutex_lock(&state);
    uint64_t now = generation;
    pthread_mutex_unlock(&state);
    return now;
}

int ph_open_gpio(io_connect_t *connection, uint64_t *its_generation) {
    if (forked) return PH_FORKED;
    pthread_mutex_lock(&setup);
    kern_return_t result = gpio ? kIOReturnSuccess : ph_port->open(kHeaderGPIOService, NULL, &gpio);
    if (result != kIOReturnSuccess) gpio = 0;
    *connection = gpio;
    *its_generation = generation;
    pthread_mutex_unlock(&setup);
    return ph_error_of(result);
}

// With state locked: nobody will tell this handler any more that the driver has ended, so a queue hears it now
static void drop_ending(int pin) {
    if (endings[pin].handler && ph_is_queue(endings[pin].handler)) endings[pin].handler(NULL, 0, endings[pin].context);
    endings[pin] = (Watch){ 0 };
}

// With setup locked: what belonged to the connection is gone
static void next_generation(void) {
    ph_pulses_lost();
    if (gpio) ph_port->close(gpio);
    gpio = 0;
    pthread_mutex_lock(&state);
    generation++;
    // The edge thread tells the handlers: it wakes up because its connection is closed.
    for (int pin = 0; pin < kHeaderPins; pin++) if (watches[pin].has_begun) endings[pin] = watches[pin];
    memset(watches, 0, sizeof(watches));
    pthread_mutex_unlock(&state);
}

// With out, the call gives so many numbers. If the driver has ended, the connection is closed, so that the next call opens it anew
static int gpio_ask_for(uint32_t out_count, uint32_t selector, const uint64_t *in, uint32_t count, uint64_t *out, void *bytes, size_t *size, uint64_t *asked) {
    io_connect_t connection;
    uint64_t its_generation;
    int error = ph_open_gpio(&connection, &its_generation);
    if (error) return error;
    if (asked) *asked = its_generation;
    error = ph_error_of(ph_port->call(connection, selector, in, count, NULL, 0, out, out ? &out_count : NULL, bytes, size));
    if (error == PH_NO_DRIVER) {
        pthread_mutex_lock(&setup);
        if (generation == its_generation) next_generation();
        pthread_mutex_unlock(&setup);
    }
    return error;
}

static int gpio_ask(uint32_t selector, const uint64_t *in, uint32_t count, uint64_t *out, void *bytes, size_t *size, uint64_t *asked) {
    return gpio_ask_for(1, selector, in, count, out, bytes, size, asked);
}

int ph_gpio_call(uint32_t selector, const uint64_t *in, uint32_t count) { return gpio_ask(selector, in, count, NULL, NULL, NULL, NULL); }

int ph_ask_driver(void) {
    uint64_t levels;
    return gpio_ask(kGPIORead, NULL, 0, &levels, NULL, NULL, NULL);
}

static int set_edges(uint32_t pins, int edges) {
    uint64_t filter;
    return gpio_ask(kGPIOEdges, (uint64_t[]){ pins, (uint64_t)edges, 0 }, 3, &filter, NULL, NULL, NULL);
}

static bool are_pins(uint32_t pins) { return pins && !(pins & ~ALL_PINS); }

static int look(HeaderPin *pins, uint64_t *asked) {
    size_t size = kHeaderPins * sizeof(HeaderPin);
    int error = gpio_ask(kGPIOLook, NULL, 0, NULL, pins, &size, asked);
    return error ? error : size == kHeaderPins * sizeof(HeaderPin) ? PH_OK : PH_FAILED;
}

int ph_look(HeaderPin pins[kHeaderPins]) { return pins ? look(pins, NULL) : PH_BAD_ARGUMENT; }

int ph_claim(uint32_t pins) {
    if (!are_pins(pins)) return PH_BAD_ARGUMENT;
    if (forked) return PH_FORKED;
    ph_lock_order();
    uint64_t asked;
    int error = gpio_ask(kGPIOClaim, (uint64_t[]){ pins }, 1, NULL, NULL, NULL, &asked);
    if (!error) {
        pthread_mutex_lock(&setup);
        // Another thread may have found out meanwhile that the driver has ended.
        if (asked == generation) ph_pulses_claimed(pins);
        else error = PH_NO_DRIVER;
        pthread_mutex_unlock(&setup);
    }
    ph_unlock_order();
    return error;
}

int ph_set_up(uint32_t pins, int direction, int pull, uint32_t levels) {
    if (!are_pins(pins) || direction < kGPIOInput || direction > kGPIOAsIs || pull < kGPIOPullNone || pull > kGPIOPullAsIs) return PH_BAD_ARGUMENT;
    if (forked) return PH_FORKED;
    // Signals go on, so nothing else has to know of it.
    if (direction == kGPIOAsIs) return levels & pins ? PH_BAD_ARGUMENT : ph_gpio_call(kGPIOSetUp, (uint64_t[]){ pins, kGPIOAsIs, (uint64_t)pull, 0 }, 4);
    return ph_change_pins(kGPIOSetUp, (uint64_t[]){ pins, (uint64_t)direction, (uint64_t)pull, levels & pins }, 4);
}

int ph_read(uint32_t *levels) {
    if (!levels) return PH_BAD_ARGUMENT;
    uint64_t value = 0;
    int error = gpio_ask(kGPIORead, NULL, 0, &value, NULL, NULL, NULL);
    if (!error) *levels = (uint32_t)value;
    return error;
}

int ph_write(uint32_t pins, uint32_t levels) {
    if (!are_pins(pins)) return PH_BAD_ARGUMENT;
    if (forked) return PH_FORKED;
    // The order lock, as somebody may be starting or stopping PWM on these pins right now.
    ph_lock_order();
    uint32_t now = pins & ~ph_pulses_software();
    int error = now ? ph_gpio_call(kGPIOWrite, (uint64_t[]){ now, levels & now }, 2) : PH_OK;
    if (!error) ph_pulses_keep_levels(pins, levels);
    ph_unlock_order();
    return error;
}

int ph_keep(uint32_t pins, bool keep) {
    if (!are_pins(pins)) return PH_BAD_ARGUMENT;
    return ph_gpio_call(kGPIOKeep, (uint64_t[]){ pins, keep }, 2);
}

// MARK: Exact times

static bool is_pin(int pin) { return pin >= 0 && pin < kHeaderPins; }

static int timed(uint64_t kind, int data, uint32_t clock, int count, uint64_t bits, uint64_t *seen) {
    if (forked) return PH_FORKED;
    // The driver sees only the level that software's PWM has just now.
    ph_lock_order();
    bool has_pwm = ph_pulses_software() & (1u << data | clock);
    ph_unlock_order();
    if (has_pwm) return PH_BAD_ARGUMENT;
    uint64_t out[4] = { 0 };            // outcome, how many bits are done, what was seen, how long interrupts were off
    int error = gpio_ask_for(4, kGPIOTimed, (uint64_t[]){ kind, 1u << data, clock, (uint64_t)count, bits }, 5, out, NULL, NULL, NULL);
    if (error) return error;
    if (out[0] == kTimedLate) return PH_LATE;
    if (out[0] == kTimedStuck) return PH_LINE_LOW;
    if (out[0] != kTimedDone || (kind != kTimedReset && out[1] != (uint64_t)count)) return PH_FAILED;
    *seen = out[2];
    return PH_OK;
}

int ph_wire_reset(int pin, bool *answered) {
    uint64_t seen = 0;
    if (!is_pin(pin) || !answered) return PH_BAD_ARGUMENT;
    int error = timed(kTimedReset, pin, 0, 0, 0, &seen);
    if (!error) *answered = seen & 1;
    return error;
}

int ph_wire_bits(int pin, int count, uint64_t bits, uint64_t *seen) {
    uint64_t ignored;
    if (!is_pin(pin) || count < 1 || count > 64 || (count < 64 && bits >> count)) return PH_BAD_ARGUMENT;
    return timed(kTimedOneWire, pin, 0, count, bits, seen ? seen : &ignored);
}

int ph_clock_bits(int data, int clock, int count, uint32_t *seen) {
    uint64_t levels = 0;
    if (!is_pin(data) || !is_pin(clock) || data == clock || count < 1 || count > 32 || !seen) return PH_BAD_ARGUMENT;
    int error = timed(kTimedClocked, data, 1u << clock, count, 0, &levels);
    if (!error) *seen = (uint32_t)levels;
    return error;
}

static int clock_new_bits(int data, int clock, int count, uint64_t newest_ns, uint64_t limit_ns, uint32_t *seen) {
    uint64_t its_generation = ph_generation(), start = mach_absolute_time(), high = 0;      // high: just before the last look that found it high, or 0
    bool has_clocked = false, is_unsure = false;            // is_unsure: about the gain
    for (;;) {
        uint64_t now = mach_absolute_time();
        uint32_t levels, found;
        int error = ph_read(&levels);
        if (error) return error;
        // The driver has ended and is back, and another part of the program may have claimed the same pins since.
        if (ph_generation() != its_generation) return PH_NOT_CLAIMED;
        if (levels >> data & 1) {
            high = now;
            if (ph_nanoseconds(now - start) >= limit_ns) return PH_TIMEOUT;
            nanosleep(&(struct timespec){ .tv_nsec = 500000 }, NULL);
            continue;
        }
        if (has_clocked && !high) return PH_LATE;           // after a whole word it is high: this one was not whole, or the next is there already
        error = ph_clock_bits(data, clock, count, &found);
        if (error) return error;
        if (found >> (count - 1) & 1) {
            if (high && ph_nanoseconds(mach_absolute_time() - high) >= newest_ns) return PH_LATE;
            if (!high || is_unsure) {
                // An old word may have been overtaken by a new one, and then nobody knows how many pulses were counted. They choose the channel and gain, so the next word is not sure either.
                is_unsure = !high;
                has_clocked = true;
                high = 0;
                continue;
            }
        }
        *seen = found;
        return PH_OK;
    }
}

typedef struct { int data, clock, count, error; uint64_t newest_ns, limit_ns; uint32_t seen; } NewBits;
static void *clock_new_bits_in_time(void *argument) {
    NewBits *asked = argument;
    ph_be_punctual();
    asked->error = clock_new_bits(asked->data, asked->clock, asked->count, asked->newest_ns, asked->limit_ns, &asked->seen);
    return NULL;
}

// On a thread of its own, which begins in time when others are busy. The caller's could not be what it was before afterwards
int ph_clock_new_bits(int data, int clock, int count, uint64_t newest_ns, uint64_t limit_ns, uint32_t *seen) {
    if (!is_pin(data) || !is_pin(clock) || data == clock || count < 1 || count > 32 || !seen) return PH_BAD_ARGUMENT;
    if (forked) return PH_FORKED;
    NewBits asked = { .data = data, .clock = clock, .count = count, .newest_ns = newest_ns, .limit_ns = limit_ns };
    pthread_t thread;
    int cancels;
    pthread_setcancelstate(PTHREAD_CANCEL_DISABLE, &cancels);       // that thread writes into this one's stack
    if (pthread_create(&thread, NULL, clock_new_bits_in_time, &asked)) {
        asked.error = clock_new_bits(data, clock, count, newest_ns, limit_ns, &asked.seen);
    } else {
        pthread_join(thread, NULL);
    }
    pthread_setcancelstate(cancels, NULL);
    if (!asked.error) *seen = asked.seen;
    return asked.error;
}

// MARK: Edges

typedef struct { HeaderEvent event; uint64_t watch; uint32_t pins; ph_edge_handler handler; void *context; uint64_t delay; } Ready;
static Ready ready_for(const Watch *watch, const HeaderEvent *event, uint64_t delay) {
    return (Ready){ *event, watch->watch, watch->pins, watch->handler, watch->context, delay };
}
uint64_t ph_handler_delay(void) { return handler_delay; }

static bool wanted(const Watch *watch, int level) {
    return watch->edges & (level ? kGPIOEdgesRising : kGPIOEdgesFalling);
}

// With state locked: takes an event in. True if it is to be reported now
static bool take(Watch *watch, HeaderEvent *event) {
    if (!watch->handler || event->time < watch->since) return false;
    watch->has_news = true;
    // Of merged edges only the last level is known, and the wanted one may have been among them.
    bool is_wanted = wanted(watch, event->level) || event->flags & (kEventMerged | kEventTooMany);
    // After too many edges the pin is not watched for a moment, so the next one has a gap before it as well.
    bool is_before_gap = event->flags & kEventTooMany;
    if (!watch->debounce || watch->mode == PH_REPORT_FIRST) {
        bool is_news = is_wanted && !(watch->debounce && event->time < watch->quiet_until);
        if (is_news) watch->quiet_until = event->time + watch->debounce;
        if (is_news && watch->has_gap) event->flags |= PH_EVENT_AFTER_GAP;
        watch->has_gap = is_before_gap || (watch->has_gap && !is_news);
        watch->reported = event->level;         // for a debounce time that comes later
        return is_news;
    }
    if (watch->mode == PH_REPORT_QUIET) {
        // An edge that was on its way when only the others were wanted
        if (!is_wanted) return false;
        // After merged edges the level may be another one already.
        if (watch->edges != kGPIOEdgesBoth) event->level = watch->edges == kGPIOEdgesRising;
    }
    // A debounce time was set, and since then the driver looks at both edges: the pin had gone back at some time before. That is where it starts from, no bounce.
    if (event->flags & kEventFound && !is_wanted && !watch->pending && !watch->has_gap) {
        watch->reported = event->level;
        return false;
    }
    // It has been at the other level since the last report: that edge is not wanted, and without debouncing the driver did not tell.
    if (watch->edges != kGPIOEdgesBoth && !watch->pending && event->level == watch->reported && !(event->flags & (kEventMerged | kEventTooMany))) watch->reported = !event->level;
    if (watch->has_gap || (watch->pending && watch->edge.flags & PH_EVENT_AFTER_GAP)) event->flags |= PH_EVENT_AFTER_GAP;
    watch->has_gap = is_before_gap;
    watch->pending = true;
    watch->edge = *event;
    // Edges that came too fast to be told apart are what debouncing is for: nobody misses them.
    watch->edge.flags &= (uint8_t)~kEventMerged;
    watch->due = event->time + watch->debounce;
    return false;
}

// With state locked: the time of the edge that waits is over. True if that is to be reported
static bool is_news(Watch *watch) {
    watch->pending = false;
    bool changed = watch->edge.level != watch->reported || watch->mode == PH_REPORT_QUIET;
    watch->reported = watch->edge.level;
    if (changed && wanted(watch, watch->edge.level)) return true;
    // Then the next one says it.
    if (watch->edge.flags & PH_EVENT_AFTER_GAP) watch->has_gap = true;
    return false;
}

// Calls the handlers in the order of time, for each watch once with all of its events of the same time
static void deliver(Ready *ready, size_t count) {
    // Edges that waited until they were steady were found by their pins. Nearly sorted, and those of the same time keep their order
    for (size_t i = 1; i < count; i++) {
        Ready moved = ready[i];
        size_t place = i;
        for (; place && ready[place - 1].event.time > moved.event.time; place--) ready[place] = ready[place - 1];
        ready[place] = moved;
    }
    for (size_t first = 0; first < count; first++) {
        if (!ready[first].watch) continue;
        uint64_t watch = ready[first].watch, time = ready[first].event.time, delay = ready[first].delay;
        HeaderEvent together[kHeaderPins];
        size_t number = 0;
        for (size_t i = first; i < count && ready[i].event.time == time && number < kHeaderPins; i++) {
            if (ready[i].watch != watch || ready[i].delay != delay) continue;
            together[number++] = ready[i].event;
            ready[i].watch = 0;
        }
        pthread_mutex_lock(&state);
        // Somebody may have ended the watch since, also a handler that ran just now.
        size_t left = 0;
        for (size_t i = 0; i < number; i++) if (watches[together[i].pin].watch == watch) together[left++] = together[i];
        if (left) { delivering = ready[first].pins; delivering_to = ready[first].context; deliveries++; }
        pthread_mutex_unlock(&state);
        if (!left) continue;
        handler_delay = ph_nanoseconds(delay);
        ready[first].handler(together, left, ready[first].context);
        handler_delay = 0;
        pthread_mutex_lock(&state);
        delivering = 0;
        pthread_cond_broadcast(&delivered);
        pthread_mutex_unlock(&state);
    }
}

// Calls the handlers whose watches are gone with the driver, for each watch once
static void deliver_endings(void) {
    for (;;) {
        Watch ended = { 0 };
        uint32_t pins = 0;
        pthread_mutex_lock(&state);
        for (int pin = 0; pin < kHeaderPins; pin++) {
            if (!endings[pin].handler || (ended.handler && endings[pin].watch != ended.watch)) continue;
            ended = endings[pin];
            endings[pin] = (Watch){ 0 };
            pins |= 1u << pin;
        }
        if (pins) { delivering = pins; delivering_to = ended.context; deliveries++; }
        pthread_mutex_unlock(&state);
        if (!pins) return;
        ended.handler(NULL, 0, ended.context);
        pthread_mutex_lock(&state);
        delivering = 0;
        pthread_cond_broadcast(&delivered);
        pthread_mutex_unlock(&state);
    }
}

typedef struct { io_connect_t connection; uint64_t generation; pthread_t before; bool has_before; } EdgeThread;

// The driver has ended, or the connection was closed
static void *end_edge_thread(uint64_t its_generation) {
    pthread_mutex_lock(&setup);
    // While nobody uses the pins, this thread is the first to know that the driver has ended. Without it nobody would hear of edges any more.
    if (generation == its_generation && !edge_thread_must_end) next_generation();
    pthread_mutex_unlock(&setup);
    pthread_mutex_lock(&state);
    if (edge_generation == its_generation) edge_thread_ended = true;
    pthread_mutex_unlock(&state);
    deliver_endings();
    return NULL;
}

static void *watch_edges(void *given) {
    EdgeThread mine = *(EdgeThread *)given;
    free(given);
    is_edge_thread = true;
    pthread_setname_np("PiHeader edges");
    if (mine.has_before) pthread_join(mine.before, NULL);
    static HeaderEvent events[kHeaderPins + kGPIOEventsAtOnce];
    static Ready ready[2 * (kHeaderPins + kGPIOEventsAtOnce) + kHeaderPins];    // an event can end a pause, and be reported itself
    size_t held = 0;            // at the beginning of events, from the time before
    for (;;) {
        pthread_mutex_lock(&state);
        bool ends = edge_thread_must_end || mine.generation != generation;
        uint64_t due = UINT64_MAX, now = mach_absolute_time();
        for (int pin = 0; pin < kHeaderPins; pin++) if (watches[pin].pending && watches[pin].due < due) due = watches[pin].due;
        pthread_mutex_unlock(&state);
        if (ends) return end_edge_thread(mine.generation);

        // At least a nanosecond: 0 would mean not to wait, which is right only when an edge is due, or here already.
        uint64_t limit = held ? 0 : due == UINT64_MAX ? UINT64_MAX : due <= now ? 0 : ph_nanoseconds(due - now) + 1;
        uint64_t numbers[2] = { 0, 0 };
        uint32_t number_count = 2;
        size_t size = kGPIOEventsAtOnce * sizeof(HeaderEvent);
        kern_return_t result = ph_port->call(mine.connection, kGPIOWait, &limit, 1, NULL, 0, numbers, &number_count, events + held, &size);
        if (result != kIOReturnSuccess) return end_edge_thread(mine.generation);
        size_t count = size / sizeof(HeaderEvent), found = 0;
        if (numbers[0] < count) count = (size_t)numbers[0];
        bool is_full = count == kGPIOEventsAtOnce;
        count += held;
        held = 0;

        pthread_mutex_lock(&state);
        if (mine.generation != generation) {
            count = 0;          // what is watched now is not meant by these
        } else if (is_full) {
            // More may be waiting in the driver, also of the last one's moment, and those belong together.
            uint64_t last = events[count - 1].time;
            for (; held < kHeaderPins && events[count - 1].time == last; held++) count--;
        }
        for (size_t i = 0; i < count; i++) {
            if (events[i].pin >= kHeaderPins) continue;
            if (events[i].flags & kEventAfterLoss) {
                // The driver does not say on which pins, and this may not be the first edge after it for every watch.
                for (int pin = 0; pin < kHeaderPins; pin++) watches[pin].has_gap = watches[pin].handler != NULL;
                events[i].flags &= (uint8_t)~kEventAfterLoss;
            }
            Watch *watch = &watches[events[i].pin];
            // A pause between two edges that was long enough counts, even if this thread comes late.
            if (watch->pending && watch->due <= events[i].time && is_news(watch)) ready[found++] = ready_for(watch, &watch->edge, watch->due - watch->edge.time);
            if (take(watch, &events[i])) ready[found++] = ready_for(watch, &events[i], 0);
        }
        // All until the last one are here, and those from before the call unless this lot was full. What became steady later is for the next time.
        uint64_t known = is_full ? 0 : now;
        if (count && events[count - 1].time > known) known = events[count - 1].time;
        for (int pin = 0; pin < kHeaderPins && mine.generation == generation; pin++) {
            Watch *watch = &watches[pin];
            if (watch->pending && watch->due <= known && is_news(watch)) ready[found++] = ready_for(watch, &watch->edge, watch->due - watch->edge.time);
        }
        pthread_mutex_unlock(&state);
        deliver(ready, found);
        memmove(events, events + count, held * sizeof(HeaderEvent));
    }
}

// With setup locked, and a connection
static int start_edge_thread(void) {
    pthread_mutex_lock(&state);
    bool runs = has_edge_thread && !edge_thread_ended && edge_generation == generation;
    if (!runs) {
        EdgeThread *next = malloc(sizeof(EdgeThread));
        if (next) *next = (EdgeThread){ gpio, generation, edge_thread, has_edge_thread };
        pthread_attr_t attributes;
        pthread_attr_init(&attributes);
        pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INTERACTIVE, 0);
        runs = next && pthread_create(&edge_thread, &attributes, watch_edges, next) == 0;
        pthread_attr_destroy(&attributes);
        if (runs) {
            has_edge_thread = true;
            edge_thread_ended = false;
            edge_generation = generation;
        } else {
            if (next) edge_thread = next->before;
            free(next);
        }
    }
    pthread_mutex_unlock(&state);
    return runs ? PH_OK : PH_FAILED;
}

// Nothing is watched on these pins any more, or only what ended with the driver is forgotten. Gives the number of the call to a handler of theirs that
// is still running, or 0
static uint64_t forget(uint32_t pins, bool only_endings) {
    pthread_mutex_lock(&state);
    for (int pin = 0; pin < kHeaderPins; pin++) {
        if (!(pins >> pin & 1)) continue;
        drop_ending(pin);
        if (!only_endings) watches[pin] = (Watch){ 0 };
    }
    // Also if somebody else had ended the watch before, such as the handler itself: it may still be at work.
    uint64_t running = delivering & pins ? deliveries : 0;
    pthread_mutex_unlock(&state);
    return running;
}

// Without any lock, as the handler may use the library. A handler cannot wait for itself
static void wait_for_handler(uint64_t running) {
    if (!running || is_edge_thread) return;
    pthread_mutex_lock(&state);
    while (delivering && deliveries == running) pthread_cond_wait(&delivered, &state);
    pthread_mutex_unlock(&state);
}

// With watching locked
static int end_watch(uint32_t pins, uint64_t *running) {
    pthread_mutex_lock(&state);
    uint32_t watched = 0;
    for (int pin = 0; pin < kHeaderPins; pin++) if ((pins >> pin & 1) && watches[pin].handler) watched |= 1u << pin;
    pthread_mutex_unlock(&state);
    int error = watched ? set_edges(watched, kGPIOEdgesNone) : PH_OK;
    *running = forget(pins, false);
    return error;
}

int ph_unwatch(uint32_t pins) {
    if (!are_pins(pins)) return PH_BAD_ARGUMENT;
    if (forked) return PH_FORKED;
    uint64_t running;
    pthread_mutex_lock(&watching);
    int error = end_watch(pins, &running);
    pthread_mutex_unlock(&watching);
    wait_for_handler(running);
    return error;
}

void ph_forget_context(void *context) {
    if (forked) return;
    uint64_t running;
    pthread_mutex_lock(&watching);
    pthread_mutex_lock(&state);
    uint32_t pins = 0;
    for (int pin = 0; pin < kHeaderPins; pin++) {
        if (watches[pin].handler && watches[pin].context == context) pins |= 1u << pin;
        // The driver has ended, and the edge thread has not come to tell it yet.
        if (endings[pin].handler && endings[pin].context == context) endings[pin] = (Watch){ 0 };
    }
    pthread_mutex_unlock(&state);
    if (pins) end_watch(pins, &running);
    // Nothing leads to it any more, but its handler may be at work right now.
    pthread_mutex_lock(&state);
    running = delivering && delivering_to == context ? deliveries : 0;
    pthread_mutex_unlock(&state);
    pthread_mutex_unlock(&watching);
    wait_for_handler(running);
}

uint32_t ph_watch_levels(uint32_t pins) {
    uint32_t levels = 0;
    pthread_mutex_lock(&state);
    for (int pin = 0; pin < kHeaderPins; pin++) if ((pins >> pin & 1) && watches[pin].reported) levels |= 1u << pin;
    pthread_mutex_unlock(&state);
    return levels;
}

int ph_release(uint32_t pins) {
    if (!are_pins(pins)) return PH_BAD_ARGUMENT;
    if (forked) return PH_FORKED;
    uint64_t running = 0;
    pthread_mutex_lock(&watching);
    int error = ph_change_pins(kGPIORelease, (uint64_t[]){ pins }, 1);
    // The driver has switched the edges off with it. If it refused, everything goes on as it was.
    // Not claimed: perhaps the driver was away meanwhile, and nobody may be told of that after this call.
    if (!error || error == PH_NO_DRIVER || error == PH_NOT_CLAIMED) running = forget(pins, error == PH_NOT_CLAIMED);
    pthread_mutex_unlock(&watching);
    wait_for_handler(running);
    return error;
}

int ph_put_back(uint32_t pins) {
    if (!are_pins(pins)) return PH_BAD_ARGUMENT;
    if (forked) return PH_FORKED;
    uint64_t running = 0;
    pthread_mutex_lock(&watching);
    int error = ph_change_pins(kGPIOPutBack, (uint64_t[]){ pins }, 1);
    // The driver has switched the edges off with it, so the watch here has to end too. If it refused, everything goes on as it was.
    if (!error) running = forget(pins, false);
    pthread_mutex_unlock(&watching);
    wait_for_handler(running);
    return error;
}

static int needed_edges(const Watch *watch) { return watch->debounce && watch->mode == PH_REPORT_STEADY ? kGPIOEdgesBoth : watch->edges; }

// With watching locked, and nothing watched on these pins
static int begin_watch(uint32_t pins, const Watch *watch, uint64_t *running) {
    uint64_t levels = 0, asked, asked_again, number = 0;
    int error = gpio_ask(kGPIORead, NULL, 0, &levels, NULL, NULL, &asked);
    if (error) return error;
    pthread_mutex_lock(&setup);
    if (asked == generation) {
        pthread_mutex_lock(&state);
        number = ++last_watch;
        for (int pin = 0; pin < kHeaderPins; pin++) {
            if (!(pins >> pin & 1)) continue;
            watches[pin] = *watch;
            watches[pin].watch = number;
            watches[pin].since = mach_absolute_time();
            watches[pin].reported = levels >> pin & 1;
        }
        pthread_mutex_unlock(&state);
        error = start_edge_thread();
    } else {
        error = PH_NO_DRIVER;       // it ended meanwhile, and the claims with it
    }
    pthread_mutex_unlock(&setup);
    // To see whether a level is steady takes both edges, whichever are wanted.
    if (!error) error = set_edges(pins, needed_edges(watch));
    // Again: the level may have changed before the edges were on, and a pin that nobody has set up can be read only since then.
    if (!error) error = gpio_ask(kGPIORead, NULL, 0, &levels, NULL, NULL, &asked_again);
    if (!error) {
        pthread_mutex_lock(&state);
        for (int pin = 0; pin < kHeaderPins; pin++) {
            if (!(pins >> pin & 1)) continue;
            // It ended meanwhile, and who called hears it from the result.
            if (watches[pin].watch != number || asked_again != asked) error = PH_NO_DRIVER;
            else if (!watches[pin].has_news) watches[pin].reported = levels >> pin & 1;
        }
        for (int pin = 0; pin < kHeaderPins && !error; pin++) if (pins >> pin & 1) watches[pin].has_begun = true;
        pthread_mutex_unlock(&state);
    }
    if (error) {
        uint64_t mine = forget(pins, false);
        if (mine) *running = mine;
    }
    return error;
}

int ph_watch(uint32_t pins, int edges, uint64_t debounce_ns, int debounce_mode, ph_edge_handler handler, void *context) {
    if (!are_pins(pins) || !handler || edges < kGPIOEdgesRising || edges > kGPIOEdgesBoth || debounce_ns > 3600ull * 1000000000 ||
        debounce_mode < PH_REPORT_FIRST || debounce_mode > PH_REPORT_QUIET) return PH_BAD_ARGUMENT;
    if (forked) return PH_FORKED;
    Watch watch = { .handler = handler, .context = context, .pins = pins, .edges = edges, .mode = debounce_mode, .debounce = ticks(debounce_ns) };
    uint64_t running;
    pthread_mutex_lock(&watching);
    int error = end_watch(pins, &running);
    if (!error) error = begin_watch(pins, &watch, &running);
    pthread_mutex_unlock(&watching);
    wait_for_handler(running);
    return error;
}

int ph_set_debounce(uint32_t pins, uint64_t debounce_ns) {
    if (!are_pins(pins) || debounce_ns > 3600ull * 1000000000) return PH_BAD_ARGUMENT;
    if (forked) return PH_FORKED;
    int error = PH_OK;
    pthread_mutex_lock(&watching);
    for (int pin = 0; pin < kHeaderPins && !error; pin++) {
        if (!(pins >> pin & 1)) continue;
        pthread_mutex_lock(&state);
        Watch *watch = &watches[pin];
        int before = needed_edges(watch), after = before;
        if (watch->handler) {
            watch->debounce = ticks(debounce_ns);
            if (watch->pending) watch->due = watch->edge.time + watch->debounce;
            after = needed_edges(watch);
        }
        pthread_mutex_unlock(&state);
        if (after != before) error = set_edges(1u << pin, after);
    }
    pthread_mutex_unlock(&watching);
    return error;
}

void ph_use_port(const HeaderPort *new_port) {
    ph_buses_reset();
    ph_pulses_reset();
    wait_for_handler(forget(ALL_PINS, false));
    pthread_mutex_lock(&watching);
    pthread_mutex_lock(&setup);
    pthread_mutex_lock(&state);
    bool runs = has_edge_thread;
    edge_thread_must_end = true;
    pthread_mutex_unlock(&state);
    if (runs && gpio) ph_port->call(gpio, kGPIOStop, NULL, 0, NULL, 0, NULL, NULL, NULL, NULL);
    // Not while waiting for the thread, which takes it at its end.
    pthread_mutex_unlock(&setup);
    if (runs) pthread_join(edge_thread, NULL);
    pthread_mutex_lock(&setup);
    next_generation();
    pthread_mutex_lock(&state);
    memset(endings, 0, sizeof(endings));
    has_edge_thread = edge_thread_must_end = false;
    pthread_mutex_unlock(&state);
    ph_port = new_port;
    pthread_mutex_unlock(&setup);
    pthread_mutex_unlock(&watching);
}
