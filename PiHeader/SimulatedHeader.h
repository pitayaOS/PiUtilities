// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  SimulatedHeader.h
//
//  A header that exists only in memory and answers the driver's calls as HeaderCalls.h describes them, for tests and work on a Mac. It has the
//  pins of a Pi 5 whose console is on GPIO 14 and 15 and whose NVRAM flash is on 8 to 11. Only in debug builds.
//

#ifndef SimulatedHeader_h
#define SimulatedHeader_h

#include "PiHeader.h"

#ifdef __cplusplus
extern "C" {
#endif

// Everything as after a start, and the library uses the simulated header from now on. The board has the flash chip for macOS's settings on SPI0
PH_EXPORT void sim_start(void);
// The usual board, which has no such chip: SPI0 and its pins are free
PH_EXPORT void sim_remove_flash(void);
// macOS's console is off: GPIO 14 and 15 are free
PH_EXPORT void sim_remove_console(void);
// The library uses the driver again
PH_EXPORT void sim_end(void);

// What is connected to a pin from outside: 0, 1, or -1 for nothing
PH_EXPORT void sim_drive(int pin, int level);
// The same several times, with these pauses before each change: a button that bounces. The times of the edges are exact, however busy the Mac is. It returns
// when it is over
PH_EXPORT void sim_play(int pin, const uint64_t *pauses_ns, const int *levels, size_t count);
// A wire between two pins. A signal that the hardware makes at one end has its edges at the other, with their exact times
PH_EXPORT void sim_connect(int pin, int other);
// The pin changes more than once before the driver looks, and ends at this level: one event with these flags, such as kEventMerged
PH_EXPORT void sim_merge(int pin, int level, int flags);
// After so many edges within a second a pin pauses until that second is over, as the driver does it with its own limits. 0, as at first: never
PH_EXPORT void sim_limit_edges(uint32_t count);
// Several inputs change in the same moment
PH_EXPORT void sim_drive_together(uint32_t pins, uint32_t levels);
// Another program has the pin, or lets go of it if the name is NULL
PH_EXPORT void sim_occupy(int pin, const char *program);
// The same for a bus or a serial port, such as "Serial4": macOS opens those itself, so the library has no call for them
PH_EXPORT void sim_occupy_by_bus(int pin, const char *bus);
// Every call that takes a pin is refused, as for somebody who is not logged in at the screen
PH_EXPORT void sim_refuse(bool refuse);
// The driver ends and comes back: every connection is dead, and every pin is let go
PH_EXPORT void sim_restart_driver(void);
// Only one of the services does, named as in HeaderCalls.h. PWM's takes its signals with it
PH_EXPORT void sim_restart_service(const char *service);
// While it is away, its services are not found
PH_EXPORT void sim_driver_away(bool away);
// A driver that has the pins but no PWM
PH_EXPORT void sim_pwm_away(bool away);

// MARK: What happens rarely, at the exact moment. A service is named as in HeaderCalls.h

// The next call with this selector runs the action first, or after it is done, on the caller's thread and without a lock of the simulation
PH_EXPORT void sim_at_call(const char *service, uint32_t selector, bool after, void (*action)(void));
// The next call with this selector ends with this error, and has done its work all the same or not
PH_EXPORT void sim_fail_call(const char *service, uint32_t selector, int error, bool is_done);
// Every write to pins takes so long before they change: one that raises a pin, and the others
PH_EXPORT void sim_slow_writes(uint64_t rises_ns, uint64_t others_ns);

// MARK: Signals with exact times. The functions are called one at a time and without a lock of the simulation, so they may move pins, but they cannot call the library

// A 1-Wire line, for all that hangs on it: it is called for each reset (kTimedReset), and says whether somebody answers, and for each bit that is sent (kTimedOneWire), and says
// whether nobody pulls the line low, which counts for a 1
typedef bool (*sim_wire_answer)(void *context, int kind, bool bit);
PH_EXPORT void sim_wire_device(int pin, sim_wire_answer answer, void *context);
// A device with a clock: it is called for each change of the level that this pin drives, by kGPIOTimed and by any other call, and is told for how long the level before it lasted. Those of
// kGPIOTimed have the driver's times, however busy the Mac is
typedef void (*sim_clock_answer)(void *context, bool level, uint64_t lasted_ns);
PH_EXPORT void sim_clock_device(int pin, sim_clock_answer answer, void *context);
// After so many more pieces, each of them a reset or a bit, this many end with kTimedLate or kTimedStuck. The device has got them all the same, or not
PH_EXPORT void sim_timed_trouble(int outcome, uint32_t after, uint32_t count, bool arrives);
// So many pieces were there since sim_start()
PH_EXPORT uint64_t sim_timed_pieces(void);
// A driver without kGPIOTimed, as before RP1Header 1.5.0
PH_EXPORT void sim_timed_away(bool away);

// Whether the hardware makes PWM on this pin, and which
PH_EXPORT bool sim_pwm(int pin, PWMSignal *signal);
// kPWMSet as it is, for signals that the library never sends.
PH_EXPORT int sim_pwm_set(const PWMSignal *signals, size_t count);

// On I2C1: a device with 256 registers. The first byte of a write says which one, and it goes on from there. It takes so many bytes in one write
PH_EXPORT void sim_i2c_add(int address, size_t accepts);
PH_EXPORT void sim_i2c_poke(int address, uint8_t place, const uint8_t *bytes, size_t count);
PH_EXPORT uint8_t sim_i2c_peek(int address, uint8_t place);
// On I2C1: a device that is a function. It is asked once for each message: for a write the bytes are what came, and it gives back how many it took; for a read it fills
// them in. SIM_NOT_THERE is a device that does not answer to its address now. It is called without a lock of the simulation, so it may move pins, but it cannot use a bus
typedef size_t (*sim_i2c_answer)(void *context, bool reads, uint8_t *bytes, size_t length);
#define SIM_NOT_THERE SIZE_MAX
PH_EXPORT void sim_i2c_device(int address, sim_i2c_answer answer, void *context);
// A device holds the line; or the transfer is disturbed after so many bytes, -1 for never
PH_EXPORT void sim_i2c_trouble(bool is_stuck, int disturbed_after);
// The settings that the last transfer had, as the driver knows them
PH_EXPORT void sim_i2c_last(uint64_t *speed, uint64_t *limit_ms);
// Whether the controller can send an address without a byte after it. RP1 can, and so can this at first; the driver may still
// refuse it on a board where it finds otherwise
PH_EXPORT void sim_i2c_allow_address_alone(bool allow);

// On SPI: a wire from data out to data in, and how many gaps each transfer reports
PH_EXPORT void sim_spi_loop(bool loop, uint32_t gaps);
// The same for SPI0 or SPI1: it is called for each time that the chip is selected, with all bytes of it. Without a chip select of the bus, chip_select is kSPINoChipSelect
typedef void (*sim_spi_answer)(void *context, int chip_select, const uint8_t *sent, uint8_t *received, size_t length);
PH_EXPORT void sim_spi_device(int bus, sim_spi_answer answer, void *context);
typedef struct { int chip_select, mode; uint32_t speed, flags, length, selections; } sim_spi_record;
// The last transfer, and what was sent in it
PH_EXPORT sim_spi_record sim_spi_last(uint8_t *bytes, size_t size);
// What the driver was told about one part of it
PH_EXPORT SPIPart sim_spi_last_part(size_t index);
// So many transfers on I2C and SPI reached their bus
PH_EXPORT uint32_t sim_transfers(void);

#ifdef __cplusplus
}
#endif

#endif /* SimulatedHeader_h */
