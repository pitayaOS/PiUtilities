# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""Simulated devices on I2C and SPI that need more than registers, for the tests of libraries that others wrote. From the makers' data sheets."""
import ctypes
import struct
import traceback

import simulation

sim = simulation.library
_I2C = ctypes.CFUNCTYPE(ctypes.c_size_t, ctypes.c_void_p, ctypes.c_bool, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t)
_SPI = ctypes.CFUNCTYPE(None, ctypes.c_void_p, ctypes.c_int, ctypes.POINTER(ctypes.c_uint8), ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t)
sim.sim_i2c_device.argtypes = [ctypes.c_int, _I2C, ctypes.c_void_p]
sim.sim_spi_device.argtypes = [ctypes.c_int, _SPI, ctypes.c_void_p]
_NOT_THERE = ctypes.c_size_t(-1).value
_kept = []                      # ctypes does not keep them
failures = []                   # and it swallows their exceptions


def add_i2c(address, device):
    """The device has write(bytes), which may give how many it took, and read(count)."""
    def answer(_, reads, data, length):
        try:
            if reads:
                for place, value in enumerate(device.read(length)[:length]):
                    data[place] = value
                return length
            taken = device.write(bytes(data[:length]))
            return length if taken is None else taken
        except OSError:
            return _NOT_THERE
        except Exception:
            failures.append(traceback.format_exc())
            return _NOT_THERE
    _kept.append(_I2C(answer))
    sim.sim_i2c_device(address, _kept[-1], None)
    return device


def add_spi(bus, answer):
    """answer(chip select, bytes) gives the bytes that come back, or None for zeros."""
    def called(_, select, sent, received, length):
        try:
            for place, value in enumerate((answer(select, ctypes.string_at(sent, length)) or b"")[:length]):
                received[place] = value
        except Exception:
            failures.append(traceback.format_exc())
    _kept.append(_SPI(called))
    sim.sim_spi_device(bus, _kept[-1], None)


def registers(address, contents, accepts=32):
    """A device with 256 plain registers"""
    sim.sim_i2c_add(address, accepts)
    for place, data in contents.items():
        sim.sim_i2c_poke(address, place, data, len(data))


def register(address, place, count=1):
    return bytes(sim.sim_i2c_peek(address, place + i) for i in range(count))


class Words:
    """ADS1115: the first byte says which register, and each has 16 bits."""

    def __init__(self, start, written=None):
        self.words, self.place, self.written = dict(start), 0, written

    def write(self, data):
        if data:
            self.place = data[0]
        if len(data) >= 3:
            self.words[self.place] = data[1] << 8 | data[2]
            if self.written:
                self.written(self)

    def read(self, count):
        return (struct.pack(">H", self.words.get(self.place, 0)) * (count // 2 + 1))[:count]


def sensirion(value):
    """A word and its checksum, as SHT3x and SHT4x send them: polynomial 0x31, from 0xff"""
    data, check = struct.pack(">H", value), 0xFF
    for byte in data:
        check ^= byte
        for _ in range(8):
            check = (check << 1 ^ 0x31 if check & 0x80 else check << 1) & 0xFF
    return data + bytes([check])


class Commands:
    """SHT3x, SHT4x: a command, and its answer. Without one the device does not answer to a read."""

    def __init__(self, answers, size):
        self.answers, self.size, self.now = answers, size, None

    def write(self, data):
        if data:
            self.now = self.answers.get(data[:self.size])

    def read(self, count):
        if self.now is None:
            raise OSError
        return (self.now + b"\xff" * count)[:count]


class Seesaw:
    """Two bytes say where."""

    def __init__(self, start):
        self.answers, self.place, self.log = start, b"", []

    def write(self, data):
        self.place = data[:2]
        if len(data) > 2:
            self.log.append((data[:2], data[2:]))

    def read(self, count):
        return (self.answers.get(self.place, b"") + b"\xff" * count)[:count]


class Display:
    """Takes everything and keeps it."""

    def __init__(self):
        self.log = []

    def write(self, data):
        self.log.append(data)

    def read(self, count):
        return bytes(count)


class PN532:
    """Each read begins with a byte that says whether it is ready, then comes a frame from its start."""

    def __init__(self, card):
        self.card, self.queue = card, []

    @staticmethod
    def _frame(data):
        data = b"\xd5" + data
        return b"\0\0\xff" + bytes([len(data), -len(data) & 255]) + data + bytes([-sum(data) & 255, 0])

    def write(self, data):
        if len(data) < 8:
            return
        command = data[data.index(b"\xff") + 4]
        answer = {0x02: b"\x03\x32\x01\x06\x07", 0x14: b"\x15", 0x4A: b"\x4b\x01\x01\x00\x04\x08" + bytes([len(self.card)]) + self.card if self.card else None}.get(command)
        self.queue = [b"\0\0\xff\0\xff\0"] + ([self._frame(answer)] if answer else [])

    def read(self, count):
        if not self.queue:
            return bytes(count)
        data = b"\1" + self.queue[0]
        if count > 1:
            self.queue.pop(0)
        return (data + bytes(count))[:count]
