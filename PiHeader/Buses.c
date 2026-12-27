// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#include "PiHeader.h"
#include "HeaderPort.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { BUSES = 256 };        // more than there are I2C addresses and chip selects

// A bus that a program has opened. Its number is made of its place and a count, so that the number of a closed one is not taken for another's
typedef struct {
    pthread_mutex_t lock;       // held during a transfer
    int number;                 // 0: closed
    bool is_spi;
    char name[8];
    uint64_t settings[4];
    uint32_t setting_count, set_up;     // set_up: the selector for the settings
    uint32_t speed;             // the real one
    io_connect_t connection;    // 0: to be opened at the next transfer
} Bus;

static Bus buses[BUSES] = { [0 ... BUSES - 1] = { .lock = PTHREAD_MUTEX_INITIALIZER } };
static pthread_mutex_t places = PTHREAD_MUTEX_INITIALIZER;      // protects the two below
static bool taken[BUSES];
static int last_count;

// Locks the bus, or gives NULL if there is none with this number
static Bus *find(int number) {
    if (number <= 0) return NULL;
    Bus *bus = &buses[number % BUSES];
    pthread_mutex_lock(&bus->lock);
    if (bus->number == number) return bus;
    pthread_mutex_unlock(&bus->lock);
    return NULL;
}

static void disconnect(Bus *bus) {
    if (bus->connection) ph_port->close(bus->connection);
    bus->connection = 0;
}

enum { I2C_FASTEST = 1000000 };

static int apply(Bus *bus, const uint64_t *settings) {
    uint64_t speed = 0;
    uint32_t count = 1;
    int error = ph_error_of(ph_port->call(bus->connection, bus->set_up, settings, bus->setting_count, NULL, 0, &speed, &count, NULL, NULL));
    if (!error) {
        bus->speed = (uint32_t)speed;
        memcpy(bus->settings, settings, bus->setting_count * sizeof(*settings));
    }
    return error;
}

static int connect_bus(Bus *bus) {
    if (bus->connection) return PH_OK;
    kern_return_t result = ph_port->open(bus->is_spi ? kHeaderSPIService : kHeaderI2CService, bus->name, &bus->connection);
    if (result != kIOReturnSuccess) {
        bus->connection = 0;
        if (result != kIOReturnNotFound) return ph_error_of(result);
        int error = ph_ask_driver();
        return error ? error : PH_NO_BUS;
    }
    uint64_t settings[4];
    memcpy(settings, bus->settings, sizeof(settings));
    int error = apply(bus, settings);
    if (error) disconnect(bus);
    return error;
}

static int open_bus(bool is_spi, int number, const uint64_t *settings, uint32_t setting_count, int *opened) {
    if (ph_is_forked()) return PH_FORKED;
    pthread_mutex_lock(&places);
    int place = 0;
    while (place < BUSES && taken[place]) place++;
    if (place < BUSES) taken[place] = true;
    // The count begins again after 1000000, so that count * BUSES + place is always above 0 and fits into an int.
    int count = last_count = last_count % 1000000 + 1;
    pthread_mutex_unlock(&places);
    if (place == BUSES) return PH_FAILED;

    Bus *bus = &buses[place];
    pthread_mutex_lock(&bus->lock);
    bus->is_spi = is_spi;
    snprintf(bus->name, sizeof(bus->name), is_spi ? "SPI%d" : "I2C%d", number);
    bus->set_up = is_spi ? kSPISetUp : kI2CSetUp;
    bus->setting_count = setting_count;
    memcpy(bus->settings, settings, setting_count * sizeof(*settings));
    int error = connect_bus(bus);
    if (!error) *opened = bus->number = count * BUSES + place;
    pthread_mutex_unlock(&bus->lock);
    if (error) {
        pthread_mutex_lock(&places);
        taken[place] = false;
        pthread_mutex_unlock(&places);
    }
    return error;
}

static int change_settings(int number, bool is_spi, uint64_t settings[4]) {
    if (ph_is_forked()) return PH_FORKED;
    Bus *bus = find(number);
    if (!bus) return PH_BAD_ARGUMENT;
    int error = PH_BAD_ARGUMENT;
    if (bus->is_spi == is_spi) {
        if (is_spi) settings[0] = bus->settings[0];     // the chip select stays
        error = connect_bus(bus);
        if (!error) error = apply(bus, settings);
        if (error == PH_NO_DRIVER) disconnect(bus);
    }
    pthread_mutex_unlock(&bus->lock);
    return error;
}

uint32_t ph_bus_speed(int number) {
    if (ph_is_forked()) return 0;
    Bus *bus = find(number);
    if (!bus) return 0;
    uint32_t speed = bus->speed;
    pthread_mutex_unlock(&bus->lock);
    return speed;
}

static void close_found(Bus *bus) {
    disconnect(bus);
    bus->number = 0;
    pthread_mutex_unlock(&bus->lock);
    pthread_mutex_lock(&places);
    taken[bus - buses] = false;
    pthread_mutex_unlock(&places);
}

int ph_bus_close(int number) {
    if (ph_is_forked()) return PH_FORKED;
    Bus *bus = find(number);
    if (!bus) return PH_BAD_ARGUMENT;
    close_found(bus);
    return PH_OK;
}

void ph_buses_reset(void) {
    for (int place = 0; place < BUSES; place++) {
        pthread_mutex_lock(&buses[place].lock);
        if (buses[place].number) close_found(&buses[place]);
        else pthread_mutex_unlock(&buses[place].lock);
    }
}

// With the bus locked
static int transfer(Bus *bus, uint32_t selector, const uint64_t *in, uint32_t in_count, const void *bytes, size_t size, uint64_t out[3], void *read, size_t read_size) {
    for (int attempt = 0;; attempt++) {
        int error = connect_bus(bus);
        if (error) return error;
        uint32_t out_count = 3;
        size_t got = read_size;
        kern_return_t result = ph_port->call(bus->connection, selector, in, in_count, bytes, size, out, &out_count, read_size ? read : NULL, read_size ? &got : NULL);
        error = ph_error_of(result);
        if (error == PH_NO_DRIVER) disconnect(bus);
        // Once more only if it is certain that nothing was sent: the device may have acted on what it got.
        if ((result == MACH_SEND_INVALID_DEST || result == kIOReturnNotReady) && !attempt) continue;
        if (error) return error;
        switch (out[0]) {
        case kTransferDone: return got == read_size ? PH_OK : PH_FAILED;
        case kTransferNoDevice: return PH_NO_DEVICE;
        case kTransferNoAnswer: return PH_NO_ANSWER;
        case kTransferTimeout: return PH_TIMEOUT;
        case kTransferBusStuck: return PH_BUS_STUCK;
        case kTransferDisturbed: return PH_DISTURBED;
        default: return PH_FAILED;
        }
    }
}

// MARK: I2C

int ph_i2c_open(int number, uint32_t speed, uint32_t limit_ms, int *bus) {
    if (!bus || number < 0 || number > 99 || !speed) return PH_BAD_ARGUMENT;
    return open_bus(false, number, (uint64_t[]){ speed < I2C_FASTEST ? speed : I2C_FASTEST, limit_ms }, 2, bus);
}

int ph_i2c_exists(int number) {
    if (number < 0 || number > 99) return PH_BAD_ARGUMENT;
    if (ph_is_forked()) return PH_FORKED;
    char name[8];
    snprintf(name, sizeof(name), "I2C%d", number);
    return ph_port->exists(kHeaderI2CService, name) ? PH_OK : ph_port->exists(kHeaderGPIOService, NULL) ? PH_NO_BUS : PH_NO_DRIVER;
}

int ph_i2c_set_up(int bus, uint32_t speed, uint32_t limit_ms) {
    if (!speed) return PH_BAD_ARGUMENT;
    return change_settings(bus, false, (uint64_t[4]){ speed < I2C_FASTEST ? speed : I2C_FASTEST, limit_ms });
}

int ph_i2c_transfer(int number, int address, ph_i2c_message *messages, size_t count) {
    if (!messages || !count || count > kI2CMessages) return PH_BAD_ARGUMENT;
    for (size_t i = 0; i < count; i++) messages[i].done = 0;
    if (address < 0 || address > 127) return PH_BAD_ARGUMENT;
    size_t written = 0, read = 0;
    for (size_t i = 0; i < count; i++) {
        ph_i2c_message *message = &messages[i];
        bool reads = message->flags & kI2CRead, by_device = message->flags & kI2CLengthFromDevice;
        if (message->flags & ~(kI2CRead | kI2CLengthFromDevice) || (by_device && (!reads || i + 1 < count)) ||
            (message->length ? !message->bytes : reads || count > 1)) return PH_BAD_ARGUMENT;
        *(reads ? &read : &written) += message->length;
    }
    if (written + read > kI2CBytes) return PH_BAD_ARGUMENT;
    if (ph_is_forked()) return PH_FORKED;

    uint8_t out[kI2CMessages * sizeof(I2CMessage) + kI2CBytes], in[kI2CBytes];
    size_t size = count * sizeof(I2CMessage);
    for (size_t i = 0; i < count; i++) {
        I2CMessage head = { .length = messages[i].length, .flags = messages[i].flags };
        memcpy(out + i * sizeof(head), &head, sizeof(head));
        if (messages[i].flags & kI2CRead || !messages[i].length) continue;
        memcpy(out + size, messages[i].bytes, messages[i].length);
        size += messages[i].length;
    }
    Bus *bus = find(number);
    if (!bus) return PH_BAD_ARGUMENT;
    uint64_t result[3] = { 0 };
    bool sent = false;
    int error = PH_BAD_ARGUMENT;
    if (!bus->is_spi) {
        error = transfer(bus, kI2CTransfer, (uint64_t[]){ (uint64_t)address, count }, 2, out, size, result, in, read);
        sent = !error || error <= PH_NO_DEVICE;
    }
    pthread_mutex_unlock(&bus->lock);
    if (!sent) return error;

    const uint8_t *next = in;
    for (size_t i = 0; i < count; i++) {
        size_t done = i < result[1] ? messages[i].length : i == result[1] ? (size_t)result[2] : 0;
        if (done > messages[i].length) return PH_FAILED;
        messages[i].done = (uint16_t)done;
        if (!(messages[i].flags & kI2CRead)) continue;
        memcpy(messages[i].bytes, next, done);
        next += messages[i].length;
    }
    return error;
}

// MARK: SPI

static bool spi_is_possible(int mode, uint32_t speed, uint32_t flags) {
    return mode >= 0 && mode <= 3 && speed && !(flags & ~(uint32_t)(kSPIOnlyWrites | kSPISelectHigh | kSPINoClock));
}

int ph_spi_open(int number, int chip_select, int mode, uint32_t speed, uint32_t flags, int *bus) {
    if (!bus || number < 0 || number > 99 || ((chip_select < 0 || chip_select > 2) && chip_select != kSPINoChipSelect) || !spi_is_possible(mode, speed, flags)) return PH_BAD_ARGUMENT;
    return open_bus(true, number, (uint64_t[]){ (uint64_t)chip_select, (uint64_t)mode, speed, flags }, 4, bus);
}

int ph_spi_set_up(int bus, int mode, uint32_t speed, uint32_t flags) {
    if (!spi_is_possible(mode, speed, flags)) return PH_BAD_ARGUMENT;
    return change_settings(bus, true, (uint64_t[4]){ 0, (uint64_t)mode, speed, flags });
}

int ph_spi_transfer(int number, const ph_spi_part *parts, size_t count, uint32_t *gaps) {
    if (gaps) *gaps = 0;
    if (!parts || !count || count > kSPIParts) return PH_BAD_ARGUMENT;
    size_t length = 0, written = 0, read = 0;
    for (size_t i = 0; i < count; i++) {
        if (parts[i].length > kSPIBytes) return PH_BAD_ARGUMENT;
        length += parts[i].length;
        if (parts[i].write) written += parts[i].length;
        if (parts[i].read) read += parts[i].length;
    }
    if (!length || length > kSPIBytes) return PH_BAD_ARGUMENT;
    if (ph_is_forked()) return PH_FORKED;

    size_t size = count * sizeof(SPIPart);
    uint8_t *out = malloc(size + written), *in = read ? malloc(read) : NULL;
    int error = PH_FAILED;
    if (out && (in || !read)) {
        for (size_t i = 0; i < count; i++) {
            SPIPart head = { .length = parts[i].length, .speed = parts[i].speed, .pause = parts[i].pause_us,
                             .flags = (parts[i].read ? kSPIRead : 0) | (parts[i].write ? kSPIWrite : 0) | (parts[i].deselect ? kSPIDeselectAfter : 0) };
            memcpy(out + i * sizeof(head), &head, sizeof(head));
            if (parts[i].write) memcpy(out + size, parts[i].write, parts[i].length);
            if (parts[i].write) size += parts[i].length;
        }
        uint64_t result[3] = { 0 };
        Bus *bus = find(number);
        error = PH_BAD_ARGUMENT;
        if (bus) {
            if (bus->is_spi) error = transfer(bus, kSPITransfer, (uint64_t[]){ count }, 1, out, size, result, in, read);
            pthread_mutex_unlock(&bus->lock);
        }
        const uint8_t *next = in;
        for (size_t i = 0; i < count && !error; i++) {
            if (!parts[i].read) continue;
            memcpy(parts[i].read, next, parts[i].length);
            next += parts[i].length;
        }
        if (gaps && !error) *gaps = (uint32_t)result[2];
    }
    free(out);
    free(in);
    return error;
}
