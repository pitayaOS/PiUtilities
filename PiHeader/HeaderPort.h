// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  HeaderPort.h
//
//  The way to whoever answers the calls of HeaderCalls.h: the driver, or the simulated header.
//

#ifndef HeaderPort_h
#define HeaderPort_h

#include "PiHeader.h"
#include <IOKit/IOKitLib.h>
#include <stdbool.h>

typedef struct {
    // The name is that of a bus, or NULL
    kern_return_t (*open)(const char *service, const char *name, io_connect_t *connection);
    // Whether there is one that could be opened, which changes nothing
    bool (*exists)(const char *service, const char *name);
    void (*close)(io_connect_t connection);
    kern_return_t (*call)(io_connect_t connection, uint32_t selector, const uint64_t *scalars, uint32_t scalar_count, const void *bytes, size_t byte_count,
                          uint64_t *scalars_out, uint32_t *scalar_count_out, void *bytes_out, size_t *byte_count_out);
} HeaderPort;

extern const HeaderPort driver_port;

// Lets go of everything and goes on with another port. For tests
void ph_use_port(const HeaderPort *port);

// MARK: What the library's files share
//
// Locks are taken in this order: watching, order, setup, then state or pulses. A bus's own lock comes before setup. Nobody waits for a handler with a lock.

extern const HeaderPort *ph_port;
int ph_error_of(kern_return_t result);
bool ph_is_forked(void);
// The connection for GPIO, opened if need be. Each has its own generation: when the driver has ended, everything of the old one is lost
int ph_open_gpio(io_connect_t *connection, uint64_t *generation);
// Whether the driver answers on that connection, which ph_open_gpio() alone does not tell
int ph_ask_driver(void);
// For the handler that runs on this thread: so many nanoseconds after its edges it was to be called
uint64_t ph_handler_delay(void);
// Ends every watch with this context, and what is left of those that ended with the driver. When it returns, no handler gets the context any more
void ph_forget_context(void *context);
// The levels that these watched pins had last for their watches: with a debounce time the steady ones
uint32_t ph_watch_levels(uint32_t pins);
// Reports.c. The handler of a queue of ph_queue_open(). It takes no other lock, and who waits for that queue has to hear that the driver has ended
bool ph_is_queue(ph_edge_handler handler);
int ph_gpio_call(uint32_t selector, const uint64_t *in, uint32_t count);

// Pulses.c. The thread that calls it is woken at the time that it has asked for, as those that play sound
void ph_be_punctual(void);
// order: changes of what a pin is, one after the other
void ph_lock_order(void);
void ph_unlock_order(void);
// With order locked
void ph_pulses_claimed(uint32_t pins);
uint32_t ph_pulses_software(void);
void ph_pulses_keep_levels(uint32_t pins, uint32_t levels);     // for after the PWM
// Takes order itself. kGPIOSetUp, kGPIOPutBack or kGPIORelease, which end PWM. If the driver refuses, the PWM goes on
int ph_change_pins(uint32_t selector, const uint64_t *in, uint32_t count);
// The connection is dead: nothing is claimed any more. With setup locked
void ph_pulses_lost(void);
void ph_pulses_reset(void);

// Buses.c
void ph_buses_reset(void);

#endif /* HeaderPort_h */
