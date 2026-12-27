# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""Sensors whose signals need exact times, as their makers' data sheets describe them: DS18B20 on 1-Wire, and HX711. They know nothing of the code that asks them."""
import ctypes
import threading
import time
import traceback

import devices
import simulation

sim = simulation.library
_WIRE = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_int, ctypes.c_bool)
_CLOCK = ctypes.CFUNCTYPE(None, ctypes.c_void_p, ctypes.c_bool, ctypes.c_uint64)
sim.sim_wire_device.argtypes = [ctypes.c_int, _WIRE, ctypes.c_void_p]
sim.sim_clock_device.argtypes = [ctypes.c_int, _CLOCK, ctypes.c_void_p]
sim.sim_timed_trouble.argtypes = [ctypes.c_int, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_bool]
sim.sim_timed_pieces.restype = ctypes.c_uint64
sim.sim_timed_away.argtypes = [ctypes.c_bool]
_kept = []                      # ctypes does not keep them
LATE, STUCK = 1, 2
_timers = []


def stop():
    """Chips of an earlier test move no pins any more."""
    for timer in _timers:
        timer.cancel()
        timer.join()
    _timers.clear()


def checksum(data):
    """X^8 + X^5 + X^4 + 1, bit by bit as the sheet draws it"""
    register = 0
    for byte in data:
        for place in range(8):
            feedback = (register ^ byte >> place) & 1
            register >>= 1
            if feedback:
                register ^= 0b10001100
    return register


class DS18B20:
    """One sensor: a machine that gets bits. It answers a reset, takes commands for its address or for all, and says bits when it is asked for them."""

    def __init__(self, number=1, degrees=23.0625, kind=0x28, takes=0.02, has_power=True):
        body = bytes([kind]) + number.to_bytes(6, "little")
        self.address = body + bytes([checksum(body)])
        self.degrees, self.takes, self.has_power = degrees, takes, has_power
        self.limits, self.resolution, self.stored = [75, 70], 12, None
        self.value = 85 * 16                # what it says before it has measured
        self.conversions, self.ready_at, self.is_there, self.spoil = 0, 0, True, 0
        self.deaf = 0                       # so many commands to measure do not reach it
        self._measured = None               # what it will say when it is done
        self.commands = []
        self.noise = 0                      # so many bits of its address are said wrongly
        self.leaves_at = None               # the place in a search at which somebody pulls it out
        self.obeys = self.stores = True
        self._state, self._bits, self._out = "off", [], []

    def scratchpad(self):
        data = (self.value & 0xFFFF).to_bytes(2, "little") + bytes([*self.limits, self.resolution - 9 << 5 | 0x1F, 0xFF, 0x0C, 0x10])
        data += bytes([checksum(data)])
        if self.spoil:
            self.spoil -= 1
            data = bytes([data[0] ^ 4]) + data[1:]
        return data

    def reset(self):
        self._state, self._bits, self._out = "address", [], []
        return self.is_there

    def _byte(self):
        if len(self._bits) < 8:
            return None
        value = sum(bit << place for place, bit in enumerate(self._bits))
        self._bits = []
        return value

    def slot(self, sent):
        """Whether it leaves the line alone. A master that reads sends a 1."""
        if not self.is_there or self._state == "off":
            return True
        if self._state == "search":
            place, step = divmod(self._place, 3)
            self._place += 1
            bit = self.address[place // 8] >> place % 8 & 1
            if place == self.leaves_at:
                self.is_there = False
                return True
            if place == 20 and step == 0 and self.noise:
                self.noise -= 1
                self._turned = True
            if place == 20 and getattr(self, "_turned", False):
                bit ^= 1
                self._turned = step < 2
            if step < 2:
                return bool(bit ^ step)
            if sent != bit:
                self._state = "off"
            elif place == 63:
                self._state = "command"
            return True
        if self._state == "says":
            if self._out:
                return bool(self._out.pop(0))
            return True
        if self._state == "measures":
            return self._is_done()
        self._bits.append(int(sent))
        if self._state == "match":
            if len(self._bits) == 64:
                is_mine = bytes(sum(self._bits[start + place] << place for place in range(8)) for start in range(0, 64, 8)) == self.address
                self._state, self._bits = "command" if is_mine else "off", []
            return True
        value = self._byte()
        if value is None:
            return True
        if self._state == "address":
            self._state, self._place = {0xF0: "search", 0x55: "match", 0xCC: "command"}.get(value, "off"), 0
        elif self._state == "command":
            self.commands.append(value)
            self._command(value)
        elif self._state == "takes":
            self._taken.append(value)
            if len(self._taken) == 3 and self.obeys:
                self.limits, self.resolution, self._state = self._taken[:2], (self._taken[2] >> 5 & 3) + 9, "off"
        return True

    def _is_done(self):
        """The register changes only by a measurement, and only when that is over."""
        if time.monotonic() < self.ready_at:
            return False
        if self._measured is not None:
            self.value, self._measured = self._measured, None
        return True

    def _command(self, value):
        self._state = "off"
        if value == 0x44 and self.deaf:
            self.deaf -= 1
        elif value == 0x44 and self.has_power:
            self.conversions += 1
            step = 1 << 12 - self.resolution
            self._measured = round(self.degrees * 16) // step * step
            self.ready_at, self._state = time.monotonic() + self.takes, "measures"
        elif value == 0xBE:
            self._is_done()
            self._out, self._state = [byte >> place & 1 for byte in self.scratchpad() for place in range(8)], "says"
        elif value == 0x4E:
            self._taken, self._state = [], "takes"
        elif value == 0x48:
            if self.stores:
                self.stored = [*self.limits, self.resolution]
        elif value == 0xB8:
            self.limits, self.resolution = (self.stored or [75, 70, 12])[:2], (self.stored or [75, 70, 12])[2]
        elif value == 0xB4:
            self._out, self._state = [int(self.has_power)], "says"


def add_wire(pin, *found):
    """All of them on one line: who pulls it low wins."""
    def answer(_, kind, bit):
        try:
            if kind == 1:
                return any([sensor.reset() for sensor in found])
            return all([sensor.slot(bit) for sensor in found])
        except Exception:
            devices.failures.append(traceback.format_exc())
            return True
    _kept.append(_WIRE(answer))
    sim.sim_wire_device(pin, _kept[-1], None)
    return found[0] if found else None


class HX711:
    """Pages 4 and 5 of its sheet. `values` are its next ones for each channel and gain, the last of them for good."""
    PERIOD, SETTLES = 0.004, 0.012          # its real ones are 100 and 400 ms, or 12.5 and 50

    def __init__(self, data, clock, **values):
        self.data, self.values, self.words = data, {25: [0], 26: [0], 27: [0]}, []
        self.values.update({{"a128": 25, "b32": 26, "a64": 27}[name]: list(value) for name, value in values.items()})
        self.restarts, self.gain, self.is_there, self.slow = 0, 25, True, 0
        self._clock = _CLOCK(self._called)
        _kept.append(self._clock)
        sim.sim_clock_device(clock, self._clock, None)
        self._begin()

    def _called(self, _, level, lasted):
        try:
            self._edge(level, lasted)
        except Exception:
            devices.failures.append(traceback.format_exc())

    def _edge(self, level, lasted):
        if level:
            # Whether this is a pulse or the way to switch it off is known only when the clock falls. Its bit is there at once.
            bit = self._word() >> 23 - self.pulses & 1 if self.pulses < 24 else 1
            if self._has_value():
                sim.sim_drive(self.data, bit)
            return
        if lasted > 50000:                  # the sheet promises both only below 50 us and from 60 on. In between a program must not rely on either
            self.restarts += 1
            self._begin()
            return
        assert self._has_value(), "a pulse although there is no value"
        self.pulses += 1
        if self.pulses == 5 and self.slow:              # somebody else has the processor, until a new value takes this one's place
            self.slow -= 1
            time.sleep(0.015)
            self.overtaken_by = self._word() ^ 0xFFF
            # The sheet does not say what happens then. The worst that a program could meet: it counts anew, and has too few pulses then for another gain than 128, as far as the sheet says.
            self.pulses, self.next_gain = 0, 25
            self._later(self.PERIOD)
        assert self.pulses <= 27, "more than 27 pulses"
        if self.pulses == 24:
            self.words.append((self.gain, self._word()))
            if len(self.values[self.gain]) > 1 and self.overtaken_by is None:
                self.values[self.gain].pop(0)
        elif self.pulses >= 25:
            # Whether more follow is known only later, so each of them sets what the next value is of.
            self.next_gain = self.pulses
            self._later(self.PERIOD if self.pulses == self.gain else self.SETTLES)

    def _word(self):
        return self.values[self.gain][0] & 0xFFFFFF if self.overtaken_by is None else self.overtaken_by

    def _has_value(self):
        return self.pulses > 0 or self.overtaken_by is not None or time.monotonic() >= self.ready_at

    def _later(self, seconds):
        self.ready_at = time.monotonic() + seconds
        _timers.append(threading.Timer(seconds, self._ready, [self.ready_at]))
        _timers[-1].start()

    def _begin(self):
        """After its power came on: channel A with a gain of 128. Its data line is high until the first value is there."""
        self.next_gain, self.pulses, self.overtaken_by = 25, 0, None
        sim.sim_drive(self.data, 1)
        self._later(self.SETTLES)

    def _ready(self, which):
        if which == self.ready_at and self.is_there:
            self.gain, self.pulses, self.overtaken_by = self.next_gain, 0, None
            sim.sim_drive(self.data, 0)

    def lose_power(self, seconds):
        """Its data line has a pull-up in the Pi. Afterwards it is as new."""
        self._begin()
        self._later(seconds)
