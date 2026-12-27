# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""1-Wire on any pin of the header, for temperature sensors such as the DS18B20. The driver keeps the exact times. Written from the DS18B20's data sheet and
CircuitPython's documentation, with the sources of Adafruit's onewire and ds18x20 and of w1thermsensor (all MIT) at hand.

The sensor needs three wires: ground, data and 3.3 V, and a resistor of 4.7 kOhm between data and 3.3 V. Feeding it by the data line does not work here.
"""
import errno
import sys
import threading
import time

import piheader as _ph
from piheader.busy import Failed, Late, repeat, within
from piheader.pulses import _Claim, _check

SEARCH, MATCH, SKIP = 0xF0, 0x55, 0xCC
CONVERT, READ, WRITE, STORE, RECALL, POWER = 0x44, 0xBE, 0x4E, 0x48, 0xB8, 0xB4
_TRIES = 10
_MOST = 100                     # sensors on one line


class Nobody(Failed):
    """No sensor answers."""

    def __init__(self, text="No 1-Wire sensor answers. Check its three wires and the resistor between data and 3.3 V."):
        super().__init__(errno.ENODEV, text)


def crc(data):
    """0 for bytes that end with their right checksum"""
    found = 0
    for byte in data:
        found ^= byte
        for _ in range(8):
            found = found >> 1 ^ (0x8C if found & 1 else 0)
    return found


def not_empty(data):
    """Nothing but zeros has a right checksum, and would be 0 degrees. No sensor says that: some bits are always ones."""
    if not any(data):
        raise Failed(errno.EIO, "The 1-Wire sensor says nothing but zeros. Check its three wires and the resistor between data and 3.3 V.")
    return data


class Line:
    """The pin, and what one can do on it."""
    _claim = None

    def __init__(self, pin):
        self._lock = threading.RLock()
        self._claim = _Claim(pin, "1-Wire")
        try:
            # The chip's own resistor is far weaker than the one that the sensor asks for, but does no harm beside it.
            _check(_ph.library.ph_set_up(self._claim.mask, _ph.INPUT, _ph.PULL_UP, 0))
        except BaseException:
            self.deinit()
            raise

    def deinit(self):
        claim, self._claim = self._claim, None
        if claim:
            claim.release()

    def __del__(self):
        if not sys.is_finalizing():
            self.deinit()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.deinit()

    def _number(self):
        claim = self._claim
        if claim is None:
            raise ValueError("This pin has been given back. Create a new object for it.")
        claim.check()
        return claim.number

    @staticmethod
    def _done(result):
        if result == _ph.LATE:
            raise Late()
        _check(result, "1-Wire needs a newer driver for the header: RP1Header 1.5.0 or later." if result == _ph.UNSUPPORTED else None)

    def answers(self):
        """The reset, and whether anybody answers it. It is where everything begins, so it may be repeated here."""
        answered, number = _ph.c_bool(), self._number()
        repeat(lambda: self._done(_ph.library.ph_wire_reset(number, _ph.ctypes.byref(answered))))
        return answered.value

    def bits(self, count, bits):
        """Sends them, bit 0 first, and gives what was seen. To read, send ones."""
        seen = _ph.c_uint64()
        self._done(_ph.library.ph_wire_bits(self._number(), count, bits, _ph.ctypes.byref(seen)))
        return seen.value

    def write(self, data):
        for start in range(0, len(data), 8):
            part = data[start:start + 8]
            self.bits(8 * len(part), int.from_bytes(part, "little"))

    def read(self, count):
        found = b""
        while len(found) < count:
            size = min(count - len(found), 8)
            found += self.bits(8 * size, (1 << 8 * size) - 1).to_bytes(size, "little")
        return found

    def ask(self, address, command, count=0):
        """A reset, the sensor's address or None if it is the only one, what it is to do, and so many bytes that it says."""
        def one():
            if not self.answers():
                raise Nobody()
            self.write((bytes([SKIP]) if address is None else bytes([MATCH]) + address) + command)
            return self.read(count)
        self._number()                      # first, as in a copy made by fork() a thread that is not here may have the lock
        with self._lock:
            return repeat(one)

    def search(self):
        """The addresses of all sensors, eight bytes each. The first byte is the kind."""
        found, last, split = [], 0, -1
        self._number()
        with self._lock, within():
            while len(found) < _MOST:
                address, split = self._search_one(last, split)
                if address is None:
                    break
                last, name = address, address.to_bytes(8, "little")
                if name not in found:       # one that was pulled out meanwhile leads to another a second time
                    found.append(name)
                if split < 0:
                    break
        return found

    def _search_one(self, last, split):
        """The next address after the last one, and the last place where a 1 is still to be looked at. A wrong checksum is noise, or somebody came or went meanwhile."""
        for _ in range(_TRIES):
            address, following = repeat(lambda: self._walk(last, split))
            if address is None or not crc(address.to_bytes(8, "little")) and address:
                return address, following
        raise Failed(errno.EIO, "The answers on the 1-Wire line are disturbed. Check the wires and the resistor between data and 3.3 V.")

    def _walk(self, last, split):
        if not self.answers():
            return None, -1
        self.write(bytes([SEARCH]))
        address, following = 0, -1
        for place in range(64):
            two = self.bits(2, 3)               # all of them say the bit, and then its opposite
            if two == 3:
                return 0, -1                    # nobody is left: it is asked again
            one = two == 1
            if two == 0:                        # there are some with 0 and some with 1
                one = place == split or place < split and bool(last >> place & 1)
                if not one:
                    following = place
            self.bits(1, one)
            address |= one << place
        return address, following

    # MARK: DS18B20 and its like

    def scratchpad(self, address):
        """What the sensor remembers, nine bytes. If the checksum stays wrong they are given all the same: crc() tells."""
        for _ in range(_TRIES):
            data = self.ask(address, bytes([READ]), 9)
            if data == b"\xff" * 9:
                raise Nobody("This 1-Wire sensor does not answer any more.")
            if not crc(data) and any(data):
                break
        return not_empty(data)

    def check_power(self, address):
        if not self.ask(address, bytes([POWER]), 1)[0] & 1:
            raise RuntimeError("This 1-Wire sensor gets its power from the data line, which does not work here. Connect its third wire, VDD, to 3.3 V.")

    def begin(self, address):
        """Begins to measure. No checksum protects this command, and a sensor that has not got it would give its old value as a new one. So it has to say once that it is not done."""
        self._number()
        with self._lock, within():
            for _ in range(_TRIES):
                self.ask(address, bytes([CONVERT]))
                if not self.look():
                    return
        raise Failed(errno.EIO, "The 1-Wire sensor does not begin to measure. Check its three wires and the resistor between data and 3.3 V.")

    def look(self):
        """Whether the sensor that has got the last command says that it is done. If macOS was late nothing is lost: it says the same again."""
        return repeat(lambda: bool(self.bits(1, 1)))

    def convert(self, address, limit=1.0):
        """Measures, and waits until that is done. False if it takes longer."""
        self._number()
        with self._lock, within():
            self.begin(address)
            return self.wait(limit)

    def wait(self, limit):
        """Until the sensor that has got the last command is done"""
        end = time.monotonic() + limit
        while True:
            is_over = time.monotonic() > end
            if self.look():
                return True
            if is_over:
                return False
            time.sleep(0.005)


class OneWire(Line):
    """What CircuitPython's onewireio.OneWire is"""

    def reset(self):
        """False if somebody answers"""
        return not self.answers()

    def read_bit(self):
        return bool(self.bits(1, 1))

    def write_bit(self, value):
        self.bits(1, bool(value))
