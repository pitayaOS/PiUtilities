# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0 AND MIT
# I2cFunc and some short pieces are from smbus2 (https://github.com/kplindegaard/smbus2),
# Copyright (c) 2017, 2020 Karl-Petter Lindegaard, MIT licence: see CREDITS.md.

import ctypes
import errno
import operator
import re
from ctypes import POINTER, c_char, c_uint16, create_string_buffer, string_at
from enum import IntFlag

import piheader as _ph

I2C_M_RD = 1
I2C_SMBUS_BLOCK_MAX = 32

if not hasattr(errno, "EREMOTEIO"):
    errno.EREMOTEIO = _ph.EREMOTEIO    # for libraries that ask for it by its name when a device is missing


class I2cFunc(IntFlag):
    """What a bus can do."""
    I2C = 0x00000001
    ADDR_10BIT = 0x00000002
    PROTOCOL_MANGLING = 0x00000004
    SMBUS_PEC = 0x00000008
    NOSTART = 0x00000010
    SLAVE = 0x00000020
    SMBUS_BLOCK_PROC_CALL = 0x00008000
    SMBUS_QUICK = 0x00010000
    SMBUS_READ_BYTE = 0x00020000
    SMBUS_WRITE_BYTE = 0x00040000
    SMBUS_READ_BYTE_DATA = 0x00080000
    SMBUS_WRITE_BYTE_DATA = 0x00100000
    SMBUS_READ_WORD_DATA = 0x00200000
    SMBUS_WRITE_WORD_DATA = 0x00400000
    SMBUS_PROC_CALL = 0x00800000
    SMBUS_READ_BLOCK_DATA = 0x01000000
    SMBUS_WRITE_BLOCK_DATA = 0x02000000
    SMBUS_READ_I2C_BLOCK = 0x04000000
    SMBUS_WRITE_I2C_BLOCK = 0x08000000
    SMBUS_HOST_NOTIFY = 0x10000000

    SMBUS_BYTE = 0x00060000
    SMBUS_BYTE_DATA = 0x00180000
    SMBUS_WORD_DATA = 0x00600000
    SMBUS_BLOCK_DATA = 0x03000000
    SMBUS_I2C_BLOCK = 0x0c000000
    SMBUS_EMUL = 0x0eff0008


# All that SMBus.funcs may promise: no PEC. RP1 can send an address alone, as write_quick() does.
_FUNCTIONS = (I2cFunc.I2C | I2cFunc.SMBUS_QUICK | I2cFunc.SMBUS_BYTE | I2cFunc.SMBUS_BYTE_DATA | I2cFunc.SMBUS_WORD_DATA | I2cFunc.SMBUS_PROC_CALL | I2cFunc.SMBUS_BLOCK_DATA |
              I2cFunc.SMBUS_I2C_BLOCK | I2cFunc.SMBUS_BLOCK_PROC_CALL)


class i2c_msg(ctypes.Structure):
    """One message for SMBus.i2c_rdwr(). After a read it has the bytes: list(message), bytes(message) or message.buf."""
    _fields_ = [("addr", c_uint16), ("flags", c_uint16), ("len", c_uint16), ("buf", POINTER(c_char))]

    @staticmethod
    def read(address, length):
        return i2c_msg(address, I2C_M_RD, length, create_string_buffer(length))

    @staticmethod
    def write(address, buf):
        """The bytes as a list, as bytes, or as a string of characters up to 255."""
        buf = buf.encode("latin-1") if isinstance(buf, str) else bytes(buf)
        return i2c_msg(address, 0, len(buf), create_string_buffer(buf, len(buf)))

    def __bytes__(self):
        return string_at(self.buf, self.len)

    def __iter__(self):
        return iter(bytes(self))

    def __len__(self):
        return self.len

    def __str__(self):
        return bytes(self).decode(errors="ignore")

    def __repr__(self):
        return f"i2c_msg({self.addr},{self.flags},{bytes(self)!r})"


def _error(result, address=None):
    return _ph.os_error(result, f"No device answers at address 0x{address:02x}." if result == _ph.NO_DEVICE else None)


def _block(data):
    if len(data) > I2C_SMBUS_BLOCK_MAX:
        raise ValueError(f"Data length cannot exceed {I2C_SMBUS_BLOCK_MAX} bytes")
    return b"".join(map(_byte, data))


def _byte(value):
    """Of any whole number, also one of numpy."""
    return bytes([operator.index(value) & 0xff])


def _word(value):
    return (operator.index(value) & 0xffff).to_bytes(2, "little")


class SMBus:
    """A bus, 1 for the usual one on GPIO 2 and 3, at 100 kHz. Programs can share it. force has no meaning here, as macOS has no drivers for devices on it."""

    def __init__(self, bus=None, force=False):
        self.fd = None
        self.funcs = I2cFunc(0)
        self.address = None
        self.force = force
        self._pec = 0
        if bus is not None:
            self.open(bus)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def __del__(self):
        # Linux's would leave its file open until the end. Here others could not use GPIO 2 and 3 for so long.
        if getattr(self, "fd", None):
            self.close()

    def open(self, bus):
        """The number, or Linux's name for it, such as /dev/i2c-1."""
        if isinstance(bus, int):
            number = bus
        elif isinstance(bus, str):
            match = re.fullmatch(r"/dev/i2c-(\d{1,2})", bus)
            if not match:
                raise FileNotFoundError(errno.ENOENT, "No such bus", bus)
            number = int(match[1])
        else:
            raise TypeError(f"Unexpected type(bus)={type(bus)}")
        self.close()
        handle = ctypes.c_int()
        result = _ph.library.ph_i2c_open(number, 100000, 0, ctypes.byref(handle))
        if result == _ph.BUSY and number == 1:
            raise OSError(errno.EBUSY, _ph.holder_text(2) or _ph.holder_text(3) or _ph.error_text(result))
        if result != _ph.OK:
            raise _error(_ph.NO_BUS if result == _ph.BAD_ARGUMENT else result)
        self.fd, self.funcs = handle.value, _FUNCTIONS

    def close(self):
        if self.fd:
            _ph.library.ph_bus_close(self.fd)
        self.fd = self.address = None
        self._pec = 0

    @property
    def pec(self):
        return self._pec

    @pec.setter
    def pec(self, enable):
        self.enable_pec(enable)

    def enable_pec(self, enable=True):
        raise OSError(errno.EOPNOTSUPP, "SMBUS_PEC is not a feature")

    def _transfer(self, address, *parts):
        """Bytes to write, or how many to read."""
        if not self.fd:
            raise OSError(errno.EBADF, "The bus is not open.")
        result, read = _ph.i2c_transfer(self.fd, address, parts)
        if result != _ph.OK:
            raise _error(result, address)
        self.address = address
        return read

    def write_quick(self, i2c_addr, force=None):
        """Fails if no device has this address."""
        try:
            self._transfer(i2c_addr, b"")
        except OSError as error:
            if error.errno != errno.EOPNOTSUPP:
                raise
            self._transfer(i2c_addr, 1)

    def read_byte(self, i2c_addr, force=None):
        return self._transfer(i2c_addr, 1)[0]

    def write_byte(self, i2c_addr, value, force=None):
        self._transfer(i2c_addr, _byte(value))

    def read_byte_data(self, i2c_addr, register, force=None):
        return self._transfer(i2c_addr, _byte(register), 1)[0]

    def write_byte_data(self, i2c_addr, register, value, force=None):
        self._transfer(i2c_addr, _byte(register) + _byte(value))

    def read_word_data(self, i2c_addr, register, force=None):
        """The device's first byte is the low one."""
        return int.from_bytes(self._transfer(i2c_addr, _byte(register), 2), "little")

    def write_word_data(self, i2c_addr, register, value, force=None):
        self._transfer(i2c_addr, _byte(register) + _word(value))

    def process_call(self, i2c_addr, register, value, force=None):
        return int.from_bytes(self._transfer(i2c_addr, _byte(register) + _word(value), 2), "little")

    @staticmethod
    def _told(block):
        """What a device gave whose block begins with its length."""
        if not 1 <= block[0] <= I2C_SMBUS_BLOCK_MAX:
            raise OSError(errno.EPROTO, "The device gave a block of a length that is not allowed.")
        return list(block[1:1 + block[0]])

    def read_block_data(self, i2c_addr, register, force=None):
        """The device says how many bytes follow, up to 32."""
        return self._told(self._transfer(i2c_addr, _byte(register), _ph.LENGTH_FROM_DEVICE))

    def write_block_data(self, i2c_addr, register, data, force=None):
        """The number of bytes goes before them, up to 32."""
        data = _block(data)
        self._transfer(i2c_addr, _byte(register) + bytes([len(data)]) + data)

    def block_process_call(self, i2c_addr, register, data, force=None):
        data = _block(data)
        return self._told(self._transfer(i2c_addr, _byte(register) + bytes([len(data)]) + data, _ph.LENGTH_FROM_DEVICE))

    def read_i2c_block_data(self, i2c_addr, register, length, force=None):
        """So many bytes from the register on, up to 32."""
        length = operator.index(length)
        if length > I2C_SMBUS_BLOCK_MAX:
            raise ValueError(f"Desired block length over {I2C_SMBUS_BLOCK_MAX} bytes")
        if length < 1:
            raise OSError(errno.EINVAL, "At least one byte has to be read.")
        return list(self._transfer(i2c_addr, _byte(register), length))

    def write_i2c_block_data(self, i2c_addr, register, data, force=None):
        self._transfer(i2c_addr, _byte(register) + _block(data))

    def i2c_rdwr(self, *i2c_msgs):
        """Up to 42 messages in one piece, with 8192 bytes together. What was read is in the messages afterwards."""
        if not self.fd:
            raise OSError(errno.EBADF, "The bus is not open.")
        if not 1 <= len(i2c_msgs) <= _ph.I2C_MESSAGES or any(message.flags & ~I2C_M_RD for message in i2c_msgs):
            raise OSError(errno.EINVAL, f"One call takes 1 to {_ph.I2C_MESSAGES} messages, and no flag but I2C_M_RD.")
        if sum(message.len for message in i2c_msgs) > _ph.I2C_BYTES:
            raise OSError(errno.EINVAL, f"The messages of one call can have {_ph.I2C_BYTES} bytes together, with those that say where to read.")
        first = 0
        while first < len(i2c_msgs):
            address, count = i2c_msgs[first].addr, 1
            while first + count < len(i2c_msgs) and i2c_msgs[first + count].addr == address:
                count += 1
            messages = (_ph.I2CMessage * count)()
            for message, given in zip(messages, i2c_msgs[first:first + count]):
                message.bytes, message.length = ctypes.cast(given.buf, ctypes.c_void_p), given.len
                message.flags = _ph.I2C_READ if given.flags & I2C_M_RD else 0
            result = _ph.library.ph_i2c_transfer(self.fd, address, messages, count)
            if result != _ph.OK:
                raise _error(result, address)
            first += count
