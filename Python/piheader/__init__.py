# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""The pins of the Raspberry Pi 5's header on macOS: libPiHeader for Python.

lgpio and the other modules with well-known names stand on this one. Everything in a process has to share one copy of the library, as it is the library that
knows which pins the process has. What the functions do is described in PiHeader.h.
"""
import ctypes
import errno
import operator
import os
import threading
import time
from ctypes import POINTER, c_bool, c_char, c_char_p, c_int, c_int32, c_size_t, c_uint8, c_uint16, c_uint32, c_uint64, c_void_p

__version__ = "0.1"

PINS = 28
OK, NO_DRIVER, BUSY, NOT_ALLOWED, NOT_CLAIMED, BAD_ARGUMENT, UNSUPPORTED, FORKED, FAILED, NO_BUS, NO_DEVICE, NO_ANSWER, TIMEOUT, BUS_STUCK, DISTURBED, LATE, LINE_LOW = range(0, -17, -1)
INPUT, OUTPUT, DIRECTION_AS_IS = 0, 1, 2
PULL_NONE, PULL_DOWN, PULL_UP, PULL_AS_IS = 0, 1, 2, 3
REPORT_FIRST, REPORT_STEADY, REPORT_QUIET = 0, 1, 2
FOR_EVER = 2 ** 64 - 1
PWM_ANY, PWM_HARDWARE, PWM_SOFTWARE = 0, 1, 2
EVENT_MERGED, EVENT_TOO_MANY, EVENT_FOUND, EVENT_AFTER_GAP = 1, 2, 8, 128
FREE, APP, BUS, DRIVER, CONSOLE, LEFT = range(6)
I2C_READ, I2C_LENGTH_FROM_DEVICE = 1, 2
I2C_MESSAGES, I2C_BYTES = 42, 8192
SPI_BYTES = 65536
REPORTS = 65536
SPI_ONLY_WRITES, SPI_SELECT_HIGH, SPI_NO_CLOCK, SPI_NO_SELECT = 1, 2, 4, 255
EREMOTEIO = 121                 # Linux's number for a device that does not answer. macOS has none


class Pin(ctypes.Structure):
    _fields_ = [("function", c_uint8), ("output", c_uint8), ("level", c_uint8), ("pull", c_uint8), ("holder", c_uint8), ("keep", c_uint8), ("blind", c_uint8),
                ("latch", c_uint8), ("process", c_int32), ("name", c_char * 16)]


class Event(ctypes.Structure):
    _fields_ = [("time", c_uint64), ("pin", c_uint8), ("level", c_uint8), ("flags", c_uint8), ("reserved", c_uint8 * 5)]


class I2CMessage(ctypes.Structure):
    _fields_ = [("bytes", c_void_p), ("length", c_uint16), ("flags", c_uint16), ("done", c_uint16)]


class SPIPart(ctypes.Structure):
    _fields_ = [("write", c_void_p), ("read", c_void_p), ("length", c_uint32), ("speed", c_uint32), ("pause_us", c_uint32), ("deselect", c_bool)]


class Report(ctypes.Structure):
    _fields_ = [("event", Event), ("context", c_void_p), ("delay_ns", c_uint64), ("number", c_uint32), ("pin_number", c_uint32), ("has_ended", c_bool)]


# No Python code should run on the library's own thread, as whoever ends a watch waits for it: queue_reports is a handler in C, and ph_next_reports() fetches from it.
EdgeHandler = ctypes.CFUNCTYPE(None, POINTER(Event), c_size_t, c_void_p)


def _load():
    # The variable is for tests, with a debug build of the library.
    path = os.environ.get("PIHEADER_LIBRARY") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "libPiHeader.dylib")
    try:
        library = ctypes.CDLL(path, use_errno=True)
    except OSError as error:
        raise ImportError(f"piheader needs macOS on a Raspberry Pi 5: {error}") from None
    functions = {
        "ph_error_text": (c_char_p, c_int),
        "ph_look": (c_int, POINTER(Pin)),
        "ph_claim": (c_int, c_uint32),
        "ph_release": (c_int, c_uint32),
        "ph_set_up": (c_int, c_uint32, c_int, c_int, c_uint32),
        "ph_read": (c_int, POINTER(c_uint32)),
        "ph_write": (c_int, c_uint32, c_uint32),
        "ph_keep": (c_int, c_uint32, c_bool),
        "ph_put_back": (c_int, c_uint32),
        "ph_watch": (c_int, c_uint32, c_int, c_uint64, c_int, EdgeHandler, c_void_p),
        "ph_set_debounce": (c_int, c_uint32, c_uint64),
        "ph_unwatch": (c_int, c_uint32),
        "ph_next_reports": (c_size_t, POINTER(Report), c_size_t, c_uint64),
        "ph_generation": (c_uint64,),
        "ph_queue_open": (c_int, c_size_t, POINTER(c_void_p)),
        "ph_queue_close": (None, c_void_p),
        "ph_queue_watch": (c_int, c_void_p, c_uint32, c_int, c_uint64),
        "ph_queue_levels": (c_uint32, c_void_p),
        "ph_queue_next": (c_size_t, c_void_p, POINTER(Report), c_size_t),
        "ph_queue_wake": (None, c_void_p),
        "ph_queue_descriptor": (c_int, c_void_p),
        "ph_wire_reset": (c_int, c_int, POINTER(c_bool)),
        "ph_wire_bits": (c_int, c_int, c_int, c_uint64, POINTER(c_uint64)),
        "ph_clock_bits": (c_int, c_int, c_int, c_int, POINTER(c_uint32)),
        "ph_clock_new_bits": (c_int, c_int, c_int, c_int, c_uint64, c_uint64, POINTER(c_uint32)),
        "ph_pwm": (c_int, c_int, c_uint64, c_uint64, c_int),
        "ph_pwm_stop": (c_int, c_uint32),
        "ph_pwm_kind": (c_int, c_int),
        "ph_bus_speed": (c_uint32, c_int),
        "ph_bus_close": (c_int, c_int),
        "ph_i2c_exists": (c_int, c_int),
        "ph_i2c_open": (c_int, c_int, c_uint32, c_uint32, POINTER(c_int)),
        "ph_i2c_set_up": (c_int, c_int, c_uint32, c_uint32),
        "ph_i2c_transfer": (c_int, c_int, c_int, POINTER(I2CMessage), c_size_t),
        "ph_spi_open": (c_int, c_int, c_int, c_int, c_uint32, c_uint32, POINTER(c_int)),
        "ph_spi_set_up": (c_int, c_int, c_int, c_uint32, c_uint32),
        "ph_spi_transfer": (c_int, c_int, POINTER(SPIPart), c_size_t, POINTER(c_uint32)),
        "ph_nanoseconds": (c_uint64, c_uint64),
    }
    for name, (result, *arguments) in functions.items():
        function = getattr(library, name)
        function.restype, function.argtypes = result, arguments
    return library


library = _load()
queue_reports = EdgeHandler(("ph_queue_reports", library))


def error_text(error):
    return library.ph_error_text(error).decode()


def look():
    """An error, and all pins, for everybody and without claiming one."""
    pins = (Pin * PINS)()
    result = library.ph_look(pins)
    if result == NO_DRIVER:         # perhaps it ended and is back, and this call was the first to notice
        result = library.ph_look(pins)
    return result, pins


def holder_text(number):
    """Who has the pin, as a sentence, or None."""
    error, pins = look()
    if error or not 0 <= number < PINS or pins[number].holder in (FREE, LEFT):
        return None
    pin, name = pins[number], pins[number].name.decode(errors="replace")
    bus = "serial port" if name.startswith("Serial") else "bus"
    who = f"{name} (process {pin.process})" if pin.holder == APP else f"the {bus} {name}" if pin.holder == BUS else f"macOS ({name})"
    return f"GPIO{number} is in use by {who}."


# Claims are not counted, so one part of a program could take a pin from another one. Modules that can say so note here which pins are theirs, and all look and claim with
# this lock.
_users = {}
claiming = threading.RLock()


def _begin_child():
    global claiming
    claiming = threading.RLock()


_has_answered = False


def has_driver():
    """Whether this Mac has a header: the driver has answered this program once. It may be away for a moment, and a copy made by fork() cannot ask it."""
    global _has_answered
    _has_answered = _has_answered or look()[0] == OK
    return _has_answered


os.register_at_fork(before=has_driver, after_in_child=_begin_child)


def take(gpio, name):
    """Whether the pin is this one's now: nobody else in this program had it, or only until the driver ended."""
    entry = library.ph_generation(), name
    if _users.setdefault(gpio, entry)[0] != entry[0]:
        _users[gpio] = entry
    return _users.get(gpio) == entry


def user(gpio):
    """Who has noted that the pin is theirs, or None."""
    generation, name = _users.get(gpio, (None, None))
    return name if generation == library.ph_generation() else None


def let_go(gpio, name=None):
    if name is None or _users.get(gpio, (None, None))[1] == name:
        _users.pop(gpio, None)


def _clock_offset():
    now = ctypes.CDLL(None).mach_absolute_time
    now.restype, now.argtypes = c_uint64, []
    best = None
    for _ in range(5):
        before = time.monotonic_ns()
        moment = library.ph_nanoseconds(now())
        after = time.monotonic_ns()
        if before <= moment <= after:
            return 0
        if best is None or after - before < best[0]:
            best = after - before, (before + after) // 2 - moment
    return best[1]


_offset = _clock_offset()


def clock_offset():
    """What time.monotonic_ns() is ahead of the events' clock: nothing, but before Python 3.10 it counted from the start of the process."""
    return _offset


def os_error(result, text=None):
    """For modules whose errors are Linux's: scripts compare their numbers."""
    number = {
        NO_DRIVER: errno.ENOENT, NO_BUS: errno.ENOENT, BUSY: errno.EBUSY, NOT_ALLOWED: errno.EACCES, BAD_ARGUMENT: errno.EINVAL, UNSUPPORTED: errno.EOPNOTSUPP,
        NO_DEVICE: EREMOTEIO, NO_ANSWER: EREMOTEIO, TIMEOUT: errno.ETIMEDOUT, BUS_STUCK: errno.ETIMEDOUT, DISTURBED: errno.EAGAIN, LATE: errno.EAGAIN,
    }.get(result, errno.EIO)
    return OSError(number, text or error_text(result))


# Instead of a number of bytes to read: a block whose first byte, from the device, says how many follow, 32 at most.
LENGTH_FROM_DEVICE = -1


def i2c_transfer(bus, address, parts):
    """All parts in one piece: bytes are written, a number is how many to read. An error, and everything that was read."""
    address = operator.index(address)
    if not 0 <= address <= 127 or not 1 <= len(parts) <= I2C_MESSAGES:
        return BAD_ARGUMENT, b""
    messages, buffers = (I2CMessage * len(parts))(), []
    for message, part in zip(messages, parts):
        is_write = isinstance(part, (bytes, bytearray))
        length = len(part) if is_write else 33 if part == LENGTH_FROM_DEVICE else operator.index(part)
        if not 0 <= length <= I2C_BYTES:
            return BAD_ARGUMENT, b""
        buffer = (c_uint8 * max(length, 1)).from_buffer_copy(part or b"\0") if is_write else (c_uint8 * max(length, 1))()
        buffers.append(buffer)
        message.bytes, message.length = ctypes.addressof(buffer), length
        message.flags = 0 if is_write else I2C_READ | (I2C_LENGTH_FROM_DEVICE if part == LENGTH_FROM_DEVICE else 0)
    result = library.ph_i2c_transfer(bus, address, messages, len(parts))
    return result, b"".join(bytes(buffer)[:message.length] for buffer, message in zip(buffers, messages) if message.flags & I2C_READ)


# How often the clock stood still in this thread's last transfer on SPI, because macOS was busy. Only devices without a clock line mind.
last_transfer = threading.local()


def spi_transfer(bus, data, count, reads=True, speed=0, pause=0):
    """Sends data, or zeros if that is None. An error, and what was read."""
    gaps = c_uint32()
    buffer = (c_uint8 * count)() if reads else None
    part = SPIPart(ctypes.cast(ctypes.c_char_p(data), c_void_p) if data is not None else None, ctypes.addressof(buffer) if reads else None, count, speed, pause)
    result = library.ph_spi_transfer(bus, ctypes.byref(part), 1, ctypes.byref(gaps))
    last_transfer.gaps = gaps.value
    return result, bytes(buffer) if reads else b""


def revision():
    """The board's revision code as Linux has it, for libraries that want to know which Pi this is. Only a Pi 5 has this header."""
    memory, size = c_uint64(), c_size_t(8)
    ctypes.CDLL(None).sysctlbyname(b"hw.memsize", ctypes.byref(memory), ctypes.byref(size), None, c_size_t(0))
    # macOS may have a little less than what is on the board: 1, 2, 4, 8 or 16 GB.
    code = next((n for n in range(2, 6) if memory.value <= 256 << 20 << n), 6)
    return 1 << 23 | code << 20 | 4 << 12 | 0x17 << 4
