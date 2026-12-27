# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""Strips of LEDs that take their data on one wire without a clock: WS2812, SK6812 and their like, which Adafruit calls NeoPixels. The bytes go over SPI1's data out, GPIO 20.

How long the wire is high says what a bit is. By the data sheets of WS2812B (also V5 and 2020), WS2815B, SK6812 and SKC6812 all of them take 250 to 380 ns for a 0 and 650 to 750 ns
for a 1. Eight bits of SPI at 200 MHz / 34 make one of the strip's: two of them high are 340 ns, four are 680 ns.
"""
import errno
import os
import threading

import piheader as _ph

PIN = 20
_BUS = 1
SPEED = 5900000                    # gives 5,882,352. Asking for that number itself would give less with some versions of the driver
REST = 300e-6                      # seconds without a pulse, after which a strip shows what it got; the newer ones want more than 280
_TRIES = 10
_BITS = [bytes(0b11110000 if value >> bit & 1 else 0b11000000 for bit in range(7, -1, -1)) for value in range(256)]


def check_pin(number):
    if number != PIN:
        raise NotImplementedError(f"On macOS NeoPixels work on GPIO 20 only, pin 38 of the header, and not on GPIO {number}. Connect the strip's data there and use board.D20.")


def check_length(count, per_byte=8, rests=2 * 222):
    """The bytes of the picture. It has to go in one piece, as every pause could be taken for its end."""
    most = (_ph.SPI_BYTES - rests) // per_byte
    if count > most:
        raise ValueError(f"The strip is too long: {most // 3} LEDs with three colours are possible, or {most // 4} with four.")


def until_whole(send):
    """Calls it again if macOS was too busy to keep the data coming, as the strip then may have got something else."""
    for _ in range(_TRIES):
        send()
        if not _ph.last_transfer.gaps:
            return
    raise OSError(errno.EIO, f"macOS is too busy: the data for the strip had gaps {_TRIES} times in a row, so its colours may be wrong.")


# There is only one pin, so one lock for all. The same thread can take it again: a script's handler for Ctrl-C switches the strip off in the middle of a picture.
_lock = threading.RLock()


def _begin_child():
    global _lock
    _lock = threading.RLock()


os.register_at_fork(after_in_child=_begin_child)


class StripPin:
    """Stands where Blinka's DigitalInOut has its pin. The bus has the pin from the first picture on, until somebody wants it as a plain pin again."""

    def __init__(self, pin):
        self._handle = _ph.ctypes.c_int()       # the library writes into it, so that it is not lost if Ctrl-C comes just then
        self._pin, self.id = pin, pin.id

    def show(self, data):
        """write() has the lock."""
        check_length(len(data))
        if not self._handle.value:
            self._pin.deinit()
            self._open()
        rest = bytes(int(_ph.library.ph_bus_speed(self._handle) * REST / 8) + 1)
        data = rest + b"".join(map(_BITS.__getitem__, bytes(data))) + rest
        until_whole(lambda: self._send(data))

    def _open(self):
        result = _ph.library.ph_spi_open(_BUS, _ph.SPI_NO_SELECT, 0, SPEED, _ph.SPI_ONLY_WRITES | _ph.SPI_NO_CLOCK, _ph.ctypes.byref(self._handle))
        if result != _ph.OK:
            raise _ph.os_error(result, _ph.holder_text(PIN) if result == _ph.BUSY else None)

    def _send(self, data):
        if not self._handle.value:              # a handler has given the pin back meanwhile
            _ph.last_transfer.gaps = 0
            return
        result, _ = _ph.spi_transfer(self._handle, data, len(data), reads=False)
        if result != _ph.OK:
            raise _ph.os_error(result)

    def _close(self):
        """Whether the bus had the pin."""
        with _lock:
            handle, self._handle.value = self._handle.value, 0
            if handle:
                _ph.library.ph_bus_close(handle)
        return bool(handle)

    def init(self, *arguments, **named):
        with _lock:
            self._close()
            self._pin.init(*arguments, **named)

    def value(self, value=None):
        with _lock:
            if self._close():
                self._pin.init(self._pin.OUT)
            return self._pin.value(value)

    def deinit(self):
        with _lock:
            self._close()
            self._pin.deinit()

    def __del__(self):
        self._close()


def write(gpio, data):
    """What neopixel_write() is: gpio is a DigitalInOut."""
    with _lock:
        if gpio._pin is None:
            raise ValueError("The pin has been given back with deinit().")
        check_pin(gpio._pin.id)
        if not isinstance(gpio._pin, StripPin):
            gpio._pin = StripPin(gpio._pin)
        gpio._pin.show(data)
