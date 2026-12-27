// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  PiHeader.h
//
//  The pins of the Raspberry Pi 5's header, for programs in any language. One process, one owner: everything in a process that uses this library
//  shares the pins that it has claimed. Every function may be called from every thread.
//

#ifndef PiHeader_h
#define PiHeader_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "HeaderCalls.h"

#ifdef __cplusplus
extern "C" {
#endif

#define PH_EXPORT __attribute__((visibility("default")))

// What every function returns: PH_OK or one of the errors, which are below zero
enum {
    PH_OK = 0,
    PH_NO_DRIVER = -1,          // not a Raspberry Pi, or its driver is not loaded. If it ended: every claim is lost, and the next call looks for it anew
    PH_BUSY = -2,               // somebody else has the pin; ph_look() says who
    PH_NOT_ALLOWED = -3,        // only for root and for who is logged in at the Pi's screen
    PH_NOT_CLAIMED = -4,
    PH_BAD_ARGUMENT = -5,
    PH_UNSUPPORTED = -6,
    PH_FORKED = -7,             // the process is a copy made by fork(), and the pins belong to the original
    PH_FAILED = -8,
    PH_NO_BUS = -9,             // the driver does not offer this bus
    PH_NO_DEVICE = -10,         // I2C: nobody answered to the address
    PH_NO_ANSWER = -11,         // I2C: the device refused a byte
    PH_TIMEOUT = -12,
    PH_BUS_STUCK = -13,         // I2C: a device holds the line
    PH_DISTURBED = -14,         // I2C: somebody else drove the line in the middle, or noise
    PH_LATE = -15,              // exact times: macOS was too slow for the sensor, and nothing that it said counts. Begin anew
    PH_LINE_LOW = -16,          // 1-Wire: the line does not go high by itself, or too slowly
};

// A sentence for people, in English
PH_EXPORT const char *ph_error_text(int error);

// All pins, for everybody and without claiming one
PH_EXPORT int ph_look(HeaderPin pins[kHeaderPins]);

// Pins are masks, bit 0 for GPIO 0. Claiming takes all of them or none. Claims are not counted: a pin that the process has already may be claimed again,
// and one ph_release() lets go of it for everybody in the process
PH_EXPORT int ph_claim(uint32_t pins);
PH_EXPORT int ph_release(uint32_t pins);
// The levels are those that the pins drive, or would drive as outputs. With kGPIOAsIs only the pull is set, and the levels are 0
PH_EXPORT int ph_set_up(uint32_t pins, int direction, int pull, uint32_t levels);
// The levels of all pins, claimed or not. 0 where the pin's input is switched off, as it is on most pins that nobody has set up; ph_look() tells that
PH_EXPORT int ph_read(uint32_t *levels);
PH_EXPORT int ph_write(uint32_t pins, uint32_t levels);
// These pins stay as they are when the program ends. Otherwise they go back to what they were
PH_EXPORT int ph_keep(uint32_t pins, bool keep);
// Claimed pins that another program left as they were go back to what they were before anybody took them, and stay claimed. Nobody watches
// them any more, as after ph_unwatch()
PH_EXPORT int ph_put_back(uint32_t pins);

enum {
    PH_REPORT_FIRST = 0,        // report an edge at once, then ignore the pin for the time given
    PH_REPORT_STEADY = 1,       // report an edge when the level has been steady for the time given
    PH_REPORT_QUIET = 2,        // report a wanted edge when no other wanted one has come for the time given, whatever the level is by then
};

// In an event's flags, beside the driver's kEventMerged, kEventTooMany and kEventFound: edges before this one are missing, perhaps of this pin, as they came faster than
// they were fetched
enum { PH_EVENT_AFTER_GAP = 128 };

// Gets the edges of one watch that were found together: their times are equal, and nobody knows their order. Called on the library's own thread.
// Without events, count 0 and events NULL, it is the last call: the driver has ended, and this watch and the claim on its pins with it
typedef void (*ph_edge_handler)(const HeaderEvent *events, size_t count, void *context);

// Watches claimed pins, instead of whatever watched them before
PH_EXPORT int ph_watch(uint32_t pins, int edges, uint64_t debounce_ns, int debounce_mode, ph_edge_handler handler, void *context);
// Another time for debouncing, and the watches go on: no edge that was heard is lost. One that waits already waits for the new time
PH_EXPORT int ph_set_debounce(uint32_t pins, uint64_t debounce_ns);
// When it returns, the handler is not running any more and will not be called again; from inside a handler it returns at once
PH_EXPORT int ph_unwatch(uint32_t pins);

typedef struct {
    HeaderEvent event;
    void *context;
    uint64_t delay_ns;          // the debounce time that was over when it was reported, or 0 if that was at once
    uint32_t number;            // in a queue of ph_queue_open(): 1 for its first report, and then one more for each. Where some are missing, so are their numbers
    uint32_t pin_number;        // the same for this pin alone
    bool has_ended;             // the last one of this context: there is no event
} ph_report;

// For languages whose code should not run on the library's thread: this is a handler for ph_watch(), which puts everything into one queue for the process.
// Somebody may also call it, to wake up who waits
PH_EXPORT void ph_queue_reports(const HeaderEvent *events, size_t count, void *context);
// Waits for reports, UINT64_MAX for ever, and gives their number: 0 if none came in time, and at once after fork(). Only the newest PH_REPORTS wait; the first one after a gap says so
PH_EXPORT size_t ph_next_reports(ph_report *reports, size_t room, uint64_t limit_ns);
enum { PH_REPORTS = 65536 };

// A queue of one's own, beside the one for the process. When it is full the oldest report goes
typedef struct ph_queue ph_queue;
PH_EXPORT int ph_queue_open(size_t room, ph_queue **queue);             // 1 to PH_REPORTS. After PH_FAILED errno says why: no memory or no descriptor
// Ends what is watched for it. Nobody else may be using it any more
PH_EXPORT void ph_queue_close(ph_queue *queue);
// As ph_watch(), and the reports go to this queue. When the driver tells several edges in one, each wanted one gets a report. With a debounce time an edge is reported when
// the level has been steady for so long; then edges may also be 0, for ph_queue_levels() alone
PH_EXPORT int ph_queue_watch(ph_queue *queue, uint32_t pins, int edges, uint64_t debounce_ns);
// The levels of these pins as the queue knows them: with a debounce time the last steady ones
PH_EXPORT uint32_t ph_queue_levels(ph_queue *queue);
// Does not wait
PH_EXPORT size_t ph_queue_next(ph_queue *queue, ph_report *reports, size_t room);
// Puts a report into it that has ended, to wake up who waits for its descriptor
PH_EXPORT void ph_queue_wake(ph_queue *queue);
// Readable as long as reports wait, for poll(). It is only to be looked at: whoever reads from it spoils that
PH_EXPORT int ph_queue_descriptor(const ph_queue *queue);

// Another number each time the driver has ended, and every claim and signal with it
PH_EXPORT uint64_t ph_generation(void);

// MARK: Signals with exact times, on claimed pins
//
// For sensors that a program would be too late for. The driver keeps the times, and tells what came too late for the sensor as PH_LATE, never as a wrong value. The data pin has been
// set up as an input with the pull that it wants, and the clock as an output that is low; that is also how they are after each call, whatever it returns. Else, and while a pin
// has PWM, it is PH_BAD_ARGUMENT. Nobody should watch these pins meanwhile. A call takes up to 6 ms, longer while others use pins, and ph_clock_new_bits() as long as it waits for a
// value. None of them begins anew by itself.
// Drivers before RP1Header 1.5.0 cannot do it: PH_UNSUPPORTED

// 1-Wire's reset, and whether somebody answered it. That nobody did is certain too
PH_EXPORT int ph_wire_reset(int pin, bool *answered);
// 1 to 64 bits of 1-Wire, bit 0 first. To read, send ones; what was seen may be NULL. Pauses between two calls may be as long as one likes, but after PH_LATE the sensor needs a
// reset: nobody knows whether it has got the bit. The data line is only ever pulled low, so the sensor needs its power on a wire of its own
PH_EXPORT int ph_wire_bits(int pin, int count, uint64_t bits, uint64_t *seen);
// 1 to 32 pulses on the clock, high for some microseconds each, and the data pin's level after each one, bit 0 for the first. For the HX711, which is off after 60 us.
// After PH_LATE it is in the middle of its word
PH_EXPORT int ph_clock_bits(int data, int clock, int count, uint32_t *seen);
// The same for an HX711's value that is new: waits until the data pin goes from high to low, which is how the chip says so, and begins at once. A value that waited already is clocked out
// and does not count, and neither does the one after it, whose gain is not sure. PH_LATE also if there were more than newest_ns from its coming to its last bit, as the next one may have come in between: how many pulses the chip has counted is not
// known then, and the clock has to be high for 100 us, so that it begins anew. PH_TIMEOUT after limit_ns without a value. If the data pin is low after the last pulse, that is given at
// once: it is no such chip
PH_EXPORT int ph_clock_new_bits(int data, int clock, int count, uint64_t newest_ns, uint64_t limit_ns, uint32_t *seen);

// MARK: PWM, on claimed pins

enum {
    PH_PWM_ANY = 0,             // by the hardware where the pin can and its signal is free, else by software; a running one stays what it is
    PH_PWM_HARDWARE = 1,        // GPIO 12, 13, 18 and 19, and 14 and 15 where the console is not on them. 14 and 18 have the same signal, 15 and 19 too.
                                // PH_UNSUPPORTED if the driver has the pins but no PWM
    PH_PWM_SOFTWARE = 2,        // every pin: a thread switches it, so its edges come some microseconds late, and more when macOS is busy
};
#define PH_PWM_SOFTWARE_SHORTEST 100000ull      // nanoseconds, the shortest cycle in software

// Starts the signal, or changes a running one at the end of its cycle. A pulse of 0 or of the whole cycle is a steady level. While it runs, ph_write()
// sets the level that the pin has after it, and ph_set_up() ends it. If this fails, a signal that ran before goes on. Software gives up regular cycles
// before it shortens a pulse, for instance if there are too many of them. In the hardware, if cycle and pulse change together, one cycle in between may have
// the new length and the old pulse, or the other way round
PH_EXPORT int ph_pwm(int pin, uint64_t cycle_ns, uint64_t pulse_ns, int kind);
// The pins are again as they were set up. Pins without PWM are no error. It also ends a signal of the hardware's that an earlier program left on a pin
// (ph_keep()), once this one has claimed it
PH_EXPORT int ph_pwm_stop(uint32_t pins);
// PH_PWM_HARDWARE, PH_PWM_SOFTWARE, or 0 if there is none. Only what this program runs
PH_EXPORT int ph_pwm_kind(int pin);

// MARK: I2C and SPI. A bus that is open has a number above zero. It has its pins as long as somebody has it open. If the driver ended and came back,
// the next transfer opens the bus again by itself. One transfer at a time for each number; others wait

// Of the last ph_i2c_set_up() or ph_spi_set_up(), in Hz: never more than asked for. 0 if there is no such bus open
PH_EXPORT uint32_t ph_bus_speed(int bus);
// Waits for a transfer that is running
PH_EXPORT int ph_bus_close(int bus);

typedef struct {
    uint8_t *bytes;             // to be written, or where to put what is read
    uint16_t length;
    uint16_t flags;             // 0, or kI2CRead, or that and kI2CLengthFromDevice
    uint16_t done;              // set by ph_i2c_transfer(): the bytes that went over the bus, also after an error; not if the number of messages is wrong
} ph_i2c_message;

// The number is that of the bus, 1 for the usual one on GPIO 2 and 3. Speed in Hz, 1 MHz at most. The limit, in milliseconds on top of what the bytes need, is for slow
// devices; 0 is the driver's own
PH_EXPORT int ph_i2c_open(int number, uint32_t speed, uint32_t limit_ms, int *bus);
// PH_OK if the driver offers this bus. It is not opened for it, and its pins stay as they are
PH_EXPORT int ph_i2c_exists(int number);
PH_EXPORT int ph_i2c_set_up(int bus, uint32_t speed, uint32_t limit_ms);
// All messages in one piece, with a repeated start between them: up to kI2CMessages, with kI2CBytes together
PH_EXPORT int ph_i2c_transfer(int bus, int address, ph_i2c_message *messages, size_t count);

typedef struct {
    const uint8_t *write;       // NULL: zeros
    uint8_t *read;              // NULL: what comes back is not wanted
    uint32_t length;
    uint32_t speed;             // Hz, 0: the bus's. Slower than 3052 is PH_BAD_ARGUMENT here
    uint32_t pause_us;          // after this part
    bool deselect;              // chip select up for a moment before the next part
} ph_spi_part;

// Chip select 0 to 2, or kSPINoChipSelect; mode 0 to 3; speed from 3052 Hz, slower is PH_UNSUPPORTED, and above 50 MHz it is 50; flags kSPIOnlyWrites, kSPISelectHigh, kSPINoClock
PH_EXPORT int ph_spi_open(int number, int chip_select, int mode, uint32_t speed, uint32_t flags, int *bus);
PH_EXPORT int ph_spi_set_up(int bus, int mode, uint32_t speed, uint32_t flags);
// All parts in one piece, with the chip selected: up to kSPIParts, with kSPIBytes together. gaps may be NULL; it tells how often the clock stood still in
// the middle because macOS was busy, which only devices without a clock line mind
PH_EXPORT int ph_spi_transfer(int bus, const ph_spi_part *parts, size_t count, uint32_t *gaps);

// MARK: Names, which need no driver

// What the pin is with this function of the chip, 0 to 8, such as "SPI0_MISO"; NULL if it is nothing. 5 is GPIO, "SYS_RIO..."
PH_EXPORT const char *ph_function_name(int pin, int function);

enum { PH_PLACES = 40, PH_PLACE_GROUND = -100, PH_PLACE_3V3 = -101, PH_PLACE_5V = -102 };
// The GPIO number at a place of the header, 1 to 40, or what else is there
PH_EXPORT int ph_pin_at_place(int place);

// An event's time in nanoseconds, on the clock of clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
PH_EXPORT uint64_t ph_nanoseconds(uint64_t event_time);

#ifdef __cplusplus
}
#endif

#endif /* PiHeader_h */
