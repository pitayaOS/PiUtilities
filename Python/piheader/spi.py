# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""SPI for the modules with well-known names, with the calls of spidev. What differs from Linux is described in spidev.py."""
import errno
import operator
import os
import re

import piheader as _ph

_MIRRORED = bytes(int(f"{value:08b}"[::-1], 2) for value in range(256))
_PINS = {0: ({0: 8, 1: 7}, (9, 10, 11)), 1: ({0: 18, 1: 17, 2: 16}, (19, 20, 21))}        # of the chip selects, and the others


def _bytes(values):
    if isinstance(values, (bytes, bytearray)):
        return bytes(values)
    return bytes([operator.index(value) & 0xff for value in values])


def check_speed(speed):
    # RP1Header 1.4.3 takes one hertz less, but this is what holds for every version.
    if speed < 3052:
        raise _ph.os_error(_ph.BAD_ARGUMENT, "The clock of this bus cannot be slower than 3052 Hz.")


class SpiDev:
    """A device on a bus: SpiDev(1, 0), or open(1, 0) later."""

    def __init__(self, bus=None, device=None):
        self._handle = 0
        self._reset()
        if bus is not None or device is not None:
            self.open(bus, device)

    def _reset(self):
        self._place = None
        self._lacks_select = self._has_data_in = False
        self._speed, self._mode, self._is_select_high, self._has_no_select, self._is_mirrored, self._reads_0 = 1000000, 0, False, False, False, False

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def __del__(self):
        if getattr(self, "_handle", 0):
            self.close()

    def open(self, bus, device):
        """The numbers of the bus and of its chip select, as in /dev/spidev1.0."""
        bus, device = operator.index(bus), operator.index(device)
        lacks_select = False
        try:
            handle = self._opened(bus, device, self._has_no_select)
        except OSError as failure:
            if failure.errno != errno.EBUSY or self._has_no_select or not self._has_itself(_PINS[bus][0][device]):
                raise
            handle = self._opened(bus, device, True)
            lacks_select = True
        self._place = bus, device
        self._exchange_bus(handle)
        self._lacks_select = lacks_select

    def open_path(self, path):
        """Linux's name for the two numbers."""
        match = re.fullmatch(r"/dev/spidev(\d{1,2})\.(\d{1,2})", str(path))
        if not match:
            raise FileNotFoundError(errno.ENOENT, "No such SPI device", str(path))
        self.open(int(match[1]), int(match[2]))

    def close(self):
        self._exchange_bus(0)
        self._reset()

    def _exchange_bus(self, handle):
        """In this order, so that another thread's transfer finds the new one when the old one is closed."""
        old, self._handle = self._handle, handle
        if old and old != handle:
            _ph.library.ph_bus_close(old)

    @staticmethod
    def _has_itself(number):
        """Whether this program has the pin, but not for the bus."""
        result, pins = _ph.look()
        return result == _ph.OK and pins[number].holder == _ph.APP and pins[number].process == os.getpid()

    def _opened(self, bus, device, has_no_select):
        """A chip select is open once at a time, so for the same one again the connection stays, and only takes its pins anew."""
        is_same = self._handle and self._place == (bus, device) and not (has_no_select or self._has_no_select or self._lacks_select)
        if device not in _PINS.get(bus, _PINS[1])[0]:
            raise _ph.os_error(_ph.NO_BUS, f"SPI{bus} has no chip select {device}.")
        handle = _ph.ctypes.c_int()

        def open_bus(reads):
            if is_same:
                handle.value = self._handle
                return _ph.library.ph_spi_set_up(handle, self._mode, self._speed, self._flags(self._is_select_high, reads))
            return _ph.library.ph_spi_open(bus, _ph.SPI_NO_SELECT if has_no_select else device, self._mode, self._speed, self._flags(self._is_select_high, reads),
                                           _ph.ctypes.byref(handle))
        # With data in first, so that it is said now if another program has that pin.
        result, has_data_in = open_bus(True), self._has_data_in
        if result == _ph.OK and not has_data_in:
            _ph.library.ph_spi_set_up(handle, self._mode, self._speed, self._flags(self._is_select_high, False))
        elif result == _ph.BUSY and self._has_itself(_PINS[bus][1][0]):
            result, self._has_data_in = open_bus(False), False
        if result == _ph.BUSY:
            raise _ph.os_error(result, self._who_has_it(bus, device, has_no_select))
        if result != _ph.OK:
            raise _ph.os_error(_ph.NO_BUS if result == _ph.BAD_ARGUMENT else result)
        return handle.value

    @staticmethod
    def _who_has_it(bus, device, has_no_select):
        selects, others = _PINS[bus]
        _, pins = _ph.look()
        for pin in others if has_no_select else (selects[device], *others):
            if pins[pin].holder == _ph.DRIVER and bus == 0:
                return _ph.holder_text(pin) + " Use SPI1: GPIO 20 is data out, 19 data in, 21 the clock, and 18, 17 and 16 are chip select 0, 1 and 2."
            if (pins[pin].holder, pins[pin].name) != (_ph.BUS, b"SPI%d" % bus) and _ph.holder_text(pin):
                return _ph.holder_text(pin)
        return None if has_no_select else f"Chip select {device} of SPI{bus} is open already, here or in another program."

    @staticmethod
    def _flags(is_select_high, reads):
        return (_ph.SPI_SELECT_HIGH if is_select_high else 0) | (0 if reads else _ph.SPI_ONLY_WRITES)

    def _set_up(self, mode=None, speed=None, is_select_high=None):
        mode = self._mode if mode is None else mode
        speed = self._speed if speed is None else speed
        is_select_high = self._is_select_high if is_select_high is None else is_select_high
        if self._handle:
            result = _ph.library.ph_spi_set_up(self._handle, mode, speed, self._flags(is_select_high, self._has_data_in))
            if result != _ph.OK:
                raise _ph.os_error(result)
        self._mode, self._speed, self._is_select_high = mode, speed, is_select_high

    # MARK: Settings

    @property
    def max_speed_hz(self):
        """The bus takes the next lower speed that it can."""
        return self._speed

    @max_speed_hz.setter
    def max_speed_hz(self, speed):
        speed = operator.index(speed)
        if not 0 < speed < 2 ** 32:
            raise ValueError("The speed is in Hz, above 0.")
        check_speed(speed)
        self._set_up(speed=speed)

    @property
    def mode(self):
        return self._mode

    @mode.setter
    def mode(self, mode):
        mode = operator.index(mode)
        if not 0 <= mode <= 3:
            raise ValueError("The mode is 0 to 3.")
        self._set_up(mode=mode)

    @property
    def cshigh(self):
        return self._is_select_high

    @cshigh.setter
    def cshigh(self, is_high):
        self._set_up(is_select_high=bool(is_high))

    @property
    def no_cs(self):
        """With True the pin of the chip select is free, for instance for gpiozero."""
        return self._has_no_select

    @no_cs.setter
    def no_cs(self, has_none):
        has_none = bool(has_none)
        if self._handle and has_none != (self._has_no_select or self._lacks_select):
            self._exchange_bus(self._opened(*self._place, has_none))
        self._has_no_select, self._lacks_select = has_none, False if has_none else self._lacks_select

    @property
    def lsbfirst(self):
        return self._is_mirrored

    @lsbfirst.setter
    def lsbfirst(self, is_first):
        self._is_mirrored = bool(is_first)

    @property
    def bits_per_word(self):
        return 8

    @bits_per_word.setter
    def bits_per_word(self, bits):
        self._check_bits(bits)

    @staticmethod
    def _check_bits(bits):
        if bits not in (0, 8):
            raise OSError(errno.EINVAL, "A word has 8 bits on this bus.")

    @property
    def loop(self):
        return False

    @loop.setter
    def loop(self, is_on):
        if is_on:
            raise OSError(errno.EINVAL, "RP1 cannot connect data out with data in. A wire can.")

    @property
    def threewire(self):
        return False

    @threewire.setter
    def threewire(self, is_on):
        if is_on:
            raise OSError(errno.EINVAL, "One wire for both directions is not possible on this bus.")

    @property
    def read0(self):
        """Has no meaning here: the chip select always goes back after a transfer."""
        return self._reads_0

    @read0.setter
    def read0(self, reads):
        self._reads_0 = bool(reads)

    # MARK: Transfers

    def _check_open(self):
        if not self._handle:
            raise OSError(errno.EBADF, "The bus is not open.")

    def _transfer(self, data, count, reads=True, speed=0, pause=0):
        """data may be None, for zeros."""
        self._check_open()
        if self._lacks_select and not self._has_itself(_PINS[self._place[0]][0][self._place[1]]):
            self._exchange_bus(self._opened(*self._place, False))      # or it says who has the pin now
            self._lacks_select = False
        if count > _ph.SPI_BYTES:
            raise ValueError(f"One transfer has {_ph.SPI_BYTES} bytes at most. writebytes2() and xfer3() take more.")
        if count < 1:
            return b""
        if speed:
            check_speed(speed)
        is_deaf = reads and not self._has_data_in and not self._take_data_in()
        if data is not None and self._is_mirrored:
            data = data.translate(_MIRRORED)
        while True:
            handle = self._handle
            self._check_open()
            result, read = _ph.spi_transfer(handle, data, count, reads and not is_deaf, speed, pause)
            # If another thread has closed this one, nothing was sent.
            if result != _ph.BAD_ARGUMENT or handle == self._handle:
                break
        if result == _ph.BAD_ARGUMENT:
            raise _ph.os_error(result, "The transfer would take longer than 10 seconds at this speed.")
        if result != _ph.OK:
            raise _ph.os_error(result)
        if is_deaf:
            return bytes(count)
        return read.translate(_MIRRORED) if self._is_mirrored else read

    def _take_data_in(self):
        """False if this program uses that pin for something else."""
        while True:
            handle = self._handle
            self._check_open()
            result = _ph.library.ph_spi_set_up(handle, self._mode, self._speed, self._flags(self._is_select_high, True))
            if result == _ph.OK:
                self._has_data_in = True
                return True
            if result == _ph.BUSY and self._has_itself(_PINS[self._place[0]][1][0]):
                return False
            if result != _ph.BAD_ARGUMENT or handle == self._handle:        # else another thread has exchanged it
                raise _ph.os_error(result, self._who_has_it(*self._place, self._has_no_select or self._lacks_select) if result == _ph.BUSY else None)

    def _pieces(self, data, speed=0):
        """Not longer than 5 seconds each, and of a size that cuts no pixel of a display in two."""
        real = 0
        while not real:
            self._check_open()
            real = _ph.library.ph_bus_speed(self._handle)
        size = min(_ph.SPI_BYTES, max(1, (min(speed, real) if speed else real) * 5 // 8))
        size -= size % 4096 if size > 4096 else size % 4 if size > 4 else 0
        for place in range(0, len(data), size):
            yield data[place:place + size]

    def _exchange(self, values, speed_hz, delay_usec, bits_per_word):
        self._check_bits(bits_per_word)
        data = _bytes(values)
        return list(self._transfer(data, len(data), True, speed_hz, delay_usec))

    def readbytes(self, n):
        """Sends zeros meanwhile."""
        return list(self._transfer(None, operator.index(n)))

    def writebytes(self, values):
        data = _bytes(values)
        self._transfer(data, len(data), reads=False)

    def writebytes2(self, values):
        """As many as you like, also anything with a buffer, such as an array of numpy. Longer ones go in pieces, and the chip select goes back in between."""
        try:
            data = memoryview(values).tobytes()
        except TypeError:
            data = _bytes(values)
        for piece in self._pieces(data):
            self._transfer(piece, len(piece), reads=False)

    def xfer(self, values, speed_hz=0, delay_usec=0, bits_per_word=0):
        """Sends them and gives what came back. The pause comes after them, before the chip select goes back."""
        return self._exchange(values, speed_hz, delay_usec, bits_per_word)

    def xfer2(self, values, speed_hz=0, delay_usec=0, bits_per_word=0):
        """The chip select stays active for all of them. With one list for each call that is the same as xfer()."""
        return self._exchange(values, speed_hz, delay_usec, bits_per_word)

    def xfer3(self, values, speed_hz=0, delay_usec=0, bits_per_word=0):
        """As many as you like, in pieces as with writebytes2()."""
        self._check_bits(bits_per_word)
        return [value for piece in self._pieces(_bytes(values), speed_hz) for value in self._transfer(piece, len(piece), True, speed_hz, delay_usec)]
