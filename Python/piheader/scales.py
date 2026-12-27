# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""The HX711, which measures the load cells of scales. The driver moves its clock, as a pause of 60 microseconds switches it off. Written from its data sheet.

    from piheader.scales import HX711
    with HX711(data=5, clock=6) as scales:
        scales.zero()                       # nothing is on it
        scales.unit = 412.5                 # so many steps are one gram, or whatever you like
        print(scales.weight())

Feed the board with 3.3 V and not with 5 V: its data pin gives out what it is fed with.
"""
import errno
import statistics
import sys
import threading
import time

import piheader as _ph
from piheader.busy import check, rest, within
from piheader.pulses import _Claim, _check

PULSES = {128: 25, 32: 26, 64: 27}          # gain: how many. 128 and 64 are channel A, 32 is channel B
_TRIES = 10
_NEW = 11_000_000                           # ns. At 80 values in a second the next one comes after 12.5 ms
_PATIENCE = 2.0                             # it needs 0.4 after its power came on, or after another gain
# Seconds. From one word to the next it takes 0.1, or 0.0125 if its board is set to 80 values in a second. After a loss of power the chip is
# silently back on channel A with gain 128, and its next value takes four times as long. So with another gain, a value that comes later than this after the one before it is not trusted.
_PAUSE, _SHORT_PAUSE = 0.24, 0.03


def _next(data, clock, pulses):
    """Clocks out its next new value. PiHeader's error and the levels. In steps, so that Ctrl-C has a chance."""
    start, levels = time.monotonic(), _ph.c_uint32()
    while True:
        result = _ph.library.ph_clock_new_bits(data, clock, pulses, _NEW, 250_000_000, _ph.ctypes.byref(levels))
        if result == _ph.TIMEOUT:
            if time.monotonic() - start > _PATIENCE:
                raise TimeoutError(errno.ETIMEDOUT, f"The HX711 has no value: its data pin, GPIO{data}, stays high. Check its wires and its power.")
            continue
        if result != _ph.LATE:
            _check(result, "The HX711 needs a newer driver for the header: RP1Header 1.5.0 or later." if result == _ph.UNSUPPORTED else None)
        return result, levels.value


def restart(clock):
    """Off and on again. It then begins with a word, and with a gain of 128."""
    try:
        _check(_ph.library.ph_write(1 << clock, 1 << clock))
        time.sleep(0.0002)
    finally:
        _check(_ph.library.ph_write(1 << clock, 0))


def _read_word(data, clock, pulses, is_sure, last, pause):
    """The next new value, 24 bits, when it was read, and how long the next one may take. is_sure: the chip stands at the beginning of a word. last: when the word before it was read, which had
    as many pulses, or None if the caller knows that this one has the right gain."""
    wrong = again = 0
    while wrong < _TRIES:
        if not is_sure:
            again = 0
            restart(clock)
            start, last = time.monotonic(), None
            # It begins with a gain of 128. The pulses of the first word choose what the second one is of.
            if pulses != PULSES[128]:
                if _next(data, clock, pulses)[0] != _ph.OK:
                    rest()
                    continue
                last = time.monotonic()
                pause = _PAUSE if last - start > 0.2 else _SHORT_PAUSE
            is_sure = True
        result, levels = _next(data, clock, pulses)
        before, last = last, time.monotonic()
        if result != _ph.OK:
            is_sure = False
            rest()
        elif levels >> 24 != (1 << pulses - 24) - 1:            # after its word it holds the line high
            is_sure = False
            wrong += 1
        elif pulses == PULSES[128] or before is None or last - before <= pause:
            return int(f"{levels & 0xFFFFFF:024b}"[::-1], 2), last, pause
        else:
            # Too late: the chip may have lost its power, and this value may have the wrong gain. It is dropped. Its pulses have set the gain again, so the next value is right, though it
            # may be slow once. A third late one in a row means that macOS is busy.
            again += 1
            if again > 2:
                check()
    raise OSError(errno.EIO, f"What GPIO{data} says is no HX711's word. Check the wires, and that data and clock are not swapped.")


def read_word(data, clock, pulses):
    """For a caller that has chosen the gain by itself"""
    with within():
        return _read_word(data, clock, pulses, True, None, _PAUSE)[0]


class HX711:
    """One chip on two pins. Several threads may use the same one."""
    _data = _clock = None

    def __init__(self, data, clock, gain=128):
        if gain not in PULSES:
            raise ValueError("The gain is 128 or 64, which is channel A, or 32, which is channel B.")
        self._lock, self._pulses, self.offset, self.unit = threading.RLock(), PULSES[gain], 0, 1
        self._is_sure = False           # what the chip was doing: an earlier program may have ended in the middle of a word
        self._last, self._pause = 0, _PAUSE
        self._data = _Claim(data, "HX711")
        try:
            self._clock = _Claim(clock, "HX711")
            _check(_ph.library.ph_set_up(self._data.mask, _ph.INPUT, _ph.PULL_UP, 0))
            _check(_ph.library.ph_set_up(self._clock.mask, _ph.OUTPUT, _ph.PULL_NONE, 0))
        except BaseException:
            self.close()
            raise

    def close(self):
        """The clock goes back to what the pin was before. Where that has a pull-up, as GPIO 0 to 8 have after a start, the chip switches itself off."""
        claims, self._data, self._clock = (self._data, self._clock), None, None
        for claim in claims:
            if claim:
                claim.release()

    def __del__(self):
        if not sys.is_finalizing():
            self.close()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def _pins(self):
        data, clock = self._data, self._clock
        if data is None or clock is None:
            raise ValueError("This HX711 has been closed. Create a new one.")
        data.check()
        return data.number, clock.number

    def _read(self):
        data, clock = self._pins()
        # Whatever ends this, Ctrl-C too: the next one begins with a restart. So does one from a signal's handler in the middle of this one.
        was_sure, self._is_sure = self._is_sure, False
        with within():
            value, self._last, self._pause = _read_word(data, clock, self._pulses, was_sure, self._last, self._pause)
        self._is_sure = True
        if value in (0x7FFFFF, 0x800000):
            raise OSError(errno.ERANGE, "The HX711's input is out of its range. Check the load cell's four wires.")
        return value - (1 << 24 if value >> 23 else 0)

    def read(self, count=1):
        """What the chip says, -8388607 to 8388606. Of several values the middle one. If macOS is too busy, it tries again, ten seconds for each value: piheader.busy tells more."""
        if count < 1:
            raise ValueError("count is 1 at least.")
        self._pins()                        # first, as in a copy made by fork() a thread that is not here may have the lock
        with self._lock:
            return round(statistics.median(self._read() for _ in range(count)))

    def zero(self, count=5):
        """What is on the scales now counts as nothing."""
        self.offset = self.read(count)

    def weight(self, count=1):
        return (self.read(count) - self.offset) / self.unit
