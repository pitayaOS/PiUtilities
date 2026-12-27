# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""lgpio for macOS on a Raspberry Pi 5.

The same functions as the lgpio module for Linux (http://abyz.me.uk/lg/py_lgpio.html), on PiHeader instead of Linux's device files, so that scripts and libraries
which use it run unchanged. Constants and error texts are from lgpio, which is in the public domain. It also does what lgpio does without saying so, as others rely on that:
reading or writing a free GPIO claims it, and claiming an input or output again as the same changes nothing.

What differs:

- The chip is number 0 or 4, and has the header's 28 GPIO.
- PWM without a number of cycles is made by the hardware where the pin can, and else by a thread of the library. pulse_offset does not count.
- Waves and pulses with a number of cycles are made by a thread of Python: their number is right, their times are only rough.
- When a script ends, its GPIO go back to what they were.
- An exception has the reason in its text, such as who is using a GPIO. A callback that fails does not end the others.
"""
import atexit
import collections
import ctypes
import fcntl
import operator
import os
import struct
import sys
import termios
import threading
import time
import traceback
import tty as _tty

import piheader as _ph

# rpi-lgpio wants to know which board this is, and asks Linux if nobody has said it.
os.environ.setdefault("RPI_LGPIO_REVISION", format(_ph.revision(), "x"))

LGPIO_PY_VERSION = 0x00020200

exceptions = True

OFF = LOW = CLEAR = 0
ON = HIGH = SET = 1
TIMEOUT = 2
GROUP_ALL = 0xffffffffffffffff

SET_ACTIVE_LOW, SET_OPEN_DRAIN, SET_OPEN_SOURCE = 4, 8, 16
SET_PULL_UP, SET_PULL_DOWN, SET_PULL_NONE = 32, 64, 128
# Their names before 0.2
SET_BIAS_PULL_UP, SET_BIAS_PULL_DOWN, SET_BIAS_DISABLE = SET_PULL_UP, SET_PULL_DOWN, SET_PULL_NONE

RISING_EDGE, FALLING_EDGE, BOTH_EDGES = 1, 2, 3
TX_PWM, TX_WAVE = 0, 1
SPI_MODE_0, SPI_MODE_1, SPI_MODE_2, SPI_MODE_3 = range(4)

_ERRORS = (
    ("OKAY", 0, "No error"),
    ("INIT_FAILED", -1, "initialisation failed"),
    ("BAD_MICROS", -2, "micros not 0-999999"),
    ("BAD_PATHNAME", -3, "can not open pathname"),
    ("NO_HANDLE", -4, "no handle available"),
    ("BAD_HANDLE", -5, "unknown handle"),
    ("BAD_SOCKET_PORT", -6, "socket port not 1024-32000"),
    ("NOT_PERMITTED", -7, "GPIO operation not permitted"),
    ("SOME_PERMITTED", -8, "one or more GPIO not permitted"),
    ("BAD_SCRIPT", -9, "invalid script"),
    ("BAD_TX_TYPE", -10, "bad tx type for GPIO and group"),
    ("GPIO_IN_USE", -11, "GPIO already in use"),
    ("BAD_PARAM_NUM", -12, "script parameter id not 0-9"),
    ("DUP_TAG", -13, "script has duplicate tag"),
    ("TOO_MANY_TAGS", -14, "script has too many tags"),
    ("BAD_SCRIPT_CMD", -15, "illegal script command"),
    ("BAD_VAR_NUM", -16, "script variable id not 0-149"),
    ("NO_SCRIPT_ROOM", -17, "no more room for scripts"),
    ("NO_MEMORY", -18, "can not allocate temporary memory"),
    ("SOCK_READ_FAILED", -19, "socket read failed"),
    ("SOCK_WRIT_FAILED", -20, "socket write failed"),
    ("TOO_MANY_PARAM", -21, "too many script parameters (> 10)"),
    ("SCRIPT_NOT_READY", -22, "script initialising"),
    ("BAD_TAG", -23, "script has unresolved tag"),
    ("BAD_MICS_DELAY", -24, "bad MICS delay (too large)"),
    ("BAD_MILS_DELAY", -25, "bad MILS delay (too large)"),
    ("I2C_OPEN_FAILED", -26, "can not open I2C device"),
    ("SERIAL_OPEN_FAILED", -27, "can not open serial device"),
    ("SPI_OPEN_FAILED", -28, "can not open SPI device"),
    ("BAD_I2C_BUS", -29, "bad I2C bus"),
    ("BAD_I2C_ADDR", -30, "bad I2C address"),
    ("BAD_SPI_CHANNEL", -31, "bad SPI channel"),
    ("BAD_I2C_FLAGS", -32, "bad I2C open flags"),
    ("BAD_SPI_FLAGS", -33, "bad SPI open flags"),
    ("BAD_SERIAL_FLAGS", -34, "bad serial open flags"),
    ("BAD_SPI_SPEED", -35, "bad SPI speed"),
    ("BAD_SERIAL_DEVICE", -36, "bad serial device name"),
    ("BAD_SERIAL_SPEED", -37, "bad serial baud rate"),
    ("BAD_FILE_PARAM", -38, "bad file parameter"),
    ("BAD_I2C_PARAM", -39, "bad I2C parameter"),
    ("BAD_SERIAL_PARAM", -40, "bad serial parameter"),
    ("I2C_WRITE_FAILED", -41, "i2c write failed"),
    ("I2C_READ_FAILED", -42, "i2c read failed"),
    ("BAD_SPI_COUNT", -43, "bad SPI count"),
    ("SERIAL_WRITE_FAILED", -44, "ser write failed"),
    ("SERIAL_READ_FAILED", -45, "ser read failed"),
    ("SERIAL_READ_NO_DATA", -46, "ser read no data available"),
    ("UNKNOWN_COMMAND", -47, "unknown command"),
    ("SPI_XFER_FAILED", -48, "spi xfer/read/write failed"),
    ("BAD_POINTER", -49, "bad (NULL) pointer"),
    ("MSG_TOOBIG", -50, "socket/pipe message too big"),
    ("BAD_MALLOC_MODE", -51, "bad memory allocation mode"),
    ("TOO_MANY_SEGS", -52, "too many I2C transaction segments"),
    ("BAD_I2C_SEG", -53, "an I2C transaction segment failed"),
    ("BAD_SMBUS_CMD", -54, "SMBus command not supported by driver"),
    ("BAD_I2C_WLEN", -55, "bad I2C write length"),
    ("BAD_I2C_RLEN", -56, "bad I2C read length"),
    ("BAD_I2C_CMD", -57, "bad I2C command"),
    ("FILE_OPEN_FAILED", -58, "file open failed"),
    ("BAD_FILE_MODE", -59, "bad file mode"),
    ("BAD_FILE_FLAG", -60, "bad file flag"),
    ("BAD_FILE_READ", -61, "bad file read"),
    ("BAD_FILE_WRITE", -62, "bad file write"),
    ("FILE_NOT_ROPEN", -63, "file not open for read"),
    ("FILE_NOT_WOPEN", -64, "file not open for write"),
    ("BAD_FILE_SEEK", -65, "bad file seek"),
    ("NO_FILE_MATCH", -66, "no files match pattern"),
    ("NO_FILE_ACCESS", -67, "no permission to access file"),
    ("FILE_IS_A_DIR", -68, "file is a directory"),
    ("BAD_SHELL_STATUS", -69, "bad shell return status"),
    ("BAD_SCRIPT_NAME", -70, "bad script name"),
    ("CMD_INTERRUPTED", -71, "Python socket command interrupted"),
    ("BAD_EVENT_REQUEST", -72, "bad event request"),
    ("BAD_GPIO_NUMBER", -73, "bad GPIO number"),
    ("BAD_GROUP_SIZE", -74, "bad group size"),
    ("BAD_LINEINFO_IOCTL", -75, "bad lineinfo IOCTL"),
    ("BAD_READ", -76, "bad GPIO read"),
    ("BAD_WRITE", -77, "bad GPIO write"),
    ("CANNOT_OPEN_CHIP", -78, "can not open gpiochip"),
    ("GPIO_BUSY", -79, "GPIO busy"),
    ("GPIO_NOT_ALLOCATED", -80, "GPIO not allocated"),
    ("NOT_A_GPIOCHIP", -81, "not a gpiochip"),
    ("NOT_ENOUGH_MEMORY", -82, "not enough memory"),
    ("POLL_FAILED", -83, "GPIO poll failed"),
    ("TOO_MANY_GPIOS", -84, "too many GPIO"),
    ("UNEGPECTED_ERROR", -85, "unexpected error"),
    ("BAD_PWM_MICROS", -86, "bad PWM micros"),
    ("NOT_GROUP_LEADER", -87, "GPIO not the group leader"),
    ("SPI_IOCTL_FAILED", -88, "SPI iOCTL failed"),
    ("BAD_GPIOCHIP", -89, "bad gpiochip"),
    ("BAD_CHIPINFO_IOCTL", -90, "bad chipinfo IOCTL"),
    ("BAD_CONFIG_FILE", -91, "bad configuration file"),
    ("BAD_CONFIG_VALUE", -92, "bad configuration value"),
    ("NO_PERMISSIONS", -93, "no permission to perform action"),
    ("BAD_USERNAME", -94, "bad user name"),
    ("BAD_SECRET", -95, "bad secret for user"),
    ("TX_QUEUE_FULL", -96, "TX queue full"),
    ("BAD_CONFIG_ID", -97, "bad configuration id"),
    ("BAD_DEBOUNCE_MICS", -98, "bad debounce microseconds"),
    ("BAD_WATCHDOG_MICS", -99, "bad watchdog microseconds"),
    ("BAD_SERVO_FREQ", -100, "bad servo frequency"),
    ("BAD_SERVO_WIDTH", -101, "bad servo pulsewidth"),
    ("BAD_PWM_FREQ", -102, "bad PWM frequency"),
    ("BAD_PWM_DUTY", -103, "bad PWM dutycycle"),
    ("GPIO_NOT_AN_OUTPUT", -104, "GPIO not set as an output"),
    ("INVALID_GROUP_ALERT", -105, "can not set a group to alert"),
)
globals().update({name: code for name, code, _ in _ERRORS})
_TEXTS = {code: text for _, code, text in _ERRORS}


class error(Exception):
    def __init__(self, value):
        super().__init__(value)
        self.value = value

    def __str__(self):
        return repr(self.value)


class pulse:
    """The levels for the GPIO of a group that are in the mask, and the microseconds until the next pulse."""

    def __init__(self, group_bits, group_mask, pulse_delay):
        self.group_bits = group_bits
        self.group_mask = group_mask
        self.pulse_delay = pulse_delay


class _Failure(Exception):
    """Ends a call with one of lgpio's error numbers."""

    def __init__(self, code, reason=None):
        self.code, self.reason = code, reason


# The last error of each thread, so that error_text() can give its reason.
_last = threading.local()


def _failed(failure):
    _last.code, _last.reason = failure.code, failure.reason
    if exceptions:
        raise error(error_text(failure.code)) from None
    return failure.code


def _call(function):
    """A public function that gives a number, or an error number."""
    def call(*arguments, **names):
        try:
            result = function(*arguments, **names)
        except _Failure as failure:
            return _failed(failure)
        return 0 if result is None else result
    return _named(call, function)


def _list_call(*empty):
    """A public function that gives a list with a number at the beginning. After an error the rest is empty."""
    def decorate(function):
        def call(*arguments, **names):
            try:
                return function(*arguments, **names)
            except _Failure as failure:
                return [_failed(failure), *(bytearray() if one is bytearray else one for one in empty)]
        return _named(call, function)
    return decorate


def _named(call, function):
    call.__name__ = call.__qualname__ = function.__name__
    call.__doc__, call.__wrapped__ = function.__doc__, function
    return call


def _check(result, code, gpio=None):
    """Turns an error of PiHeader into one of lgpio's, with PiHeader's sentence as the reason."""
    if result == _ph.OK:
        return
    if result == _ph.BUSY:
        raise _Failure(code, gpio is not None and _ph.holder_text(gpio) or _ph.error_text(result))
    raise _Failure({_ph.NOT_ALLOWED: NO_PERMISSIONS}.get(result, code), _ph.error_text(result))


def error_text(errnum):
    text = _TEXTS.get(errnum, "unknown error")
    reason = getattr(_last, "reason", None) if getattr(_last, "code", None) == errnum else None
    return f"{text}: {reason}" if reason else text


def u2i(uint32):
    """A 32 bit number as one with a sign."""
    uint32 &= 0xffffffff
    return uint32 - (1 << 32) if uint32 >> 31 else uint32


def _bytes(data):
    if isinstance(data, str):
        return data.encode("latin-1")
    if isinstance(data, (bytes, bytearray, list, tuple)):
        return bytes(data)
    raise error("can't convert to bytes")


def get_module_version():
    return "lgpio.py_{}.{}.{}.{}".format(*LGPIO_PY_VERSION.to_bytes(4, "big"))


# MARK: Handles. Chips, buses, serial ports and notifications share their numbers

_lock = threading.RLock()       # never held while a callback runs
_objects = {}


def _add(thing):
    with _lock:
        # Never 0: the original has that itself, and scripts ask "if handle".
        handle = next(number for number in range(1, len(_objects) + 2) if number not in _objects)
        _objects[handle] = thing
        return handle


def _get(handle, kind):
    thing = _objects.get(handle)
    if not isinstance(thing, kind):
        raise _Failure(BAD_HANDLE)
    return thing


def _remove(handle, kind):
    with _lock:
        thing = _get(handle, kind)
        del _objects[handle]
        return thing


# MARK: GPIO

_IS_INPUT, _IS_OUTPUT, _IS_ALERT, _IS_GROUP = 1, 2, 4, 8


class _Line:
    """What this program did with a GPIO."""

    def __init__(self, gpio):
        self.gpio, self.bit = gpio, 1 << gpio
        self.debounce = self.watchdog = 0       # microseconds; they stay when the GPIO is freed
        self.clear()

    def clear(self):
        self.mode, self.flags, self.edges = 0, 0, 0
        self.group = [self]                     # the leader first
        self.tx = {}                            # by kind, what is running
        self.watch = None

    @property
    def is_inverted(self):
        return bool(self.flags & SET_ACTIVE_LOW)


class _Chip:
    def __init__(self, number):
        self.number = number
        self.lines = [_Line(gpio) for gpio in range(_ph.PINS)]

    def line(self, gpio):
        if not 0 <= gpio < len(self.lines):
            raise _Failure(BAD_GPIO_NUMBER)
        return self.lines[gpio]


_generation = _ph.library.ph_generation()


def _chip(handle):
    chip = _get(handle & 0xffff, _Chip)
    _forget_if_ended()
    return chip


def _forget_if_ended():
    """When the driver has ended, everything that this program had is gone. True if that is news."""
    global _generation
    if _ph.library.ph_generation() == _generation:
        return False
    with _lock:
        generation = _ph.library.ph_generation()
        if generation == _generation:
            return False            # another thread was faster, and may have claimed something since
        for chip in [thing for thing in _objects.values() if isinstance(thing, _Chip)]:
            for line in chip.lines:
                for tx in list(line.tx.values()):
                    tx.end()
                line.clear()
        _watches.clear()
        _generation = generation    # last: if Ctrl-C comes before it, the next call forgets the rest
    return True


def _has_ended():
    """Asks the driver, for the moment before something is refused because of what this module has noted."""
    _ph.look()
    return _forget_if_ended()


def _has(line):
    """Whether it is still ours. Ctrl-C can end a call in the middle, so that only the driver knows."""
    result, pins = _ph.look()
    return result == _ph.OK and pins[line.gpio].holder == _ph.APP and pins[line.gpio].process == os.getpid()


def _pull(flags):
    return _ph.PULL_UP if flags & SET_PULL_UP else _ph.PULL_DOWN if flags & SET_PULL_DOWN else _ph.PULL_NONE if flags & SET_PULL_NONE else _ph.PULL_AS_IS


def _refusal(chip, lines):
    """Why this program cannot claim them, because of what it has itself."""
    others = [other for other in _objects.values() if isinstance(other, _Chip) and other is not chip]
    for line in lines:
        user = _ph.user(line.gpio)
        if user:
            return f"GPIO{line.gpio} is in use by {user.split()[0]} in this program."
        if any(other.lines[line.gpio].mode for other in others):
            return f"GPIO{line.gpio} is claimed with another handle."
        if len(lines) > 1 and line.mode:
            return f"GPIO{line.gpio} is claimed already."
        if line.mode & _IS_GROUP:
            return f"GPIO{line.gpio} belongs to a group."
    return None


def _claim(chip, lines, mode, flags, levels=None, edges=0):
    """Sets them up in one step if they are free or ours already: they are not let go of in between."""
    if len(set(lines)) != len(lines):
        raise _Failure(UNEGPECTED_ERROR, "A GPIO is in the group twice.")
    refusal = _refusal(chip, lines)
    if refusal and not _has_ended():
        raise _Failure(GPIO_BUSY, refusal)
    mask = sum(line.bit for line in lines)
    try:
        for line in lines:
            _stop(line)
            line.clear()
        for _ in range(3):
            _forget_if_ended()
            for line in lines:
                # Before the claim: if Ctrl-C comes in the middle, freeing it still lets go of it.
                line.mode, line.flags, line.edges = mode | (_IS_GROUP if len(lines) > 1 else 0), flags, edges
                line.group = list(lines)
            with _ph.claiming:
                # Another module may have taken one just now.
                result = _ph.BUSY if any(_ph.user(line.gpio) for line in lines) else _ph.library.ph_claim(mask)
            if _ph.library.ph_generation() == _generation:
                break
            # The driver ended just now, or nobody had noticed it until this call. It may be back.
            result = _ph.NO_DRIVER
        if result == _ph.BUSY:
            reasons = [reason for reason in (_ph.holder_text(line.gpio) for line in lines) if reason]
            raise _Failure(GPIO_BUSY, reasons[0] if reasons else _ph.error_text(result))
        _check(result, UNEGPECTED_ERROR)
        if mode == _IS_OUTPUT:
            for index, line in enumerate(lines):
                _drive(line, bool(levels[index]), _pull(flags))
        else:
            _check(_ph.library.ph_set_up(mask, _ph.INPUT, _pull(flags), 0), UNEGPECTED_ERROR)
    except BaseException:
        with _ph.claiming:
            # Not one that another module has taken just now.
            mask = sum(line.bit for line in lines if not _ph.user(line.gpio))
            if mask:
                _ph.library.ph_release(mask)
        for line in lines:
            line.clear()
        raise


def _drive(line, level, pull=_ph.PULL_AS_IS):
    """An open drain only pulls down, and an open source only up: otherwise the GPIO is an input."""
    level ^= line.is_inverted
    is_quiet = line.flags & SET_OPEN_DRAIN and level or line.flags & SET_OPEN_SOURCE and not level
    levels = line.bit if level else 0
    _check(_ph.library.ph_set_up(line.bit, _ph.INPUT if is_quiet else _ph.OUTPUT, pull, levels), BAD_WRITE)


def _write(line, level):
    if line.flags & (SET_OPEN_DRAIN | SET_OPEN_SOURCE):
        _drive(line, bool(level))
    else:
        _check(_ph.library.ph_write(line.bit, line.bit if bool(level) ^ line.is_inverted else 0), BAD_WRITE)


def _levels():
    levels = ctypes.c_uint32()
    _check(_ph.library.ph_read(ctypes.byref(levels)), BAD_READ)
    return levels.value


def _level(line, levels):
    return levels >> line.gpio & 1 ^ line.is_inverted


def _stop(line):
    """Ends signals and alerts of the GPIO, which stays claimed."""
    for tx in list(line.tx.values()):
        try:
            tx.stop()
        except _Failure:
            pass
    if line.watch is not None:
        _watches.pop(line.watch, None)
        line.watch = None
        _ph.library.ph_unwatch(line.bit)


def _free(line):
    if line.group[0] is not line:
        raise _Failure(NOT_GROUP_LEADER)
    group = line.group
    for member in group:
        _stop(member)
    _ph.library.ph_release(sum(member.bit for member in group))
    for member in group:
        member.clear()


@_call
def gpiochip_open(gpiochip):
    """The number of the chip is 0, or 4 as on a Pi 5 with an older Linux."""
    if gpiochip < 0:
        raise _Failure(BAD_GPIOCHIP)
    if gpiochip not in (0, 4):
        raise _Failure(CANNOT_OPEN_CHIP)
    _check(_ph.look()[0], CANNOT_OPEN_CHIP)
    return _add(_Chip(gpiochip)) | gpiochip << 16


@_call
def gpiochip_close(handle):
    """Frees all GPIO of this handle."""
    with _lock:
        chip = _chip(handle)
        _remove(handle & 0xffff, _Chip)
        for line in chip.lines:
            if line.mode and line.group[0] is line:
                _free(line)


@_list_call(0, "", "")
def gpio_get_chip_info(handle):
    """0, the number of GPIO, name and label."""
    chip = _chip(handle)
    return [0, len(chip.lines), f"gpiochip{chip.number}", "pinctrl-rp1"]


def _mode(chip, line, pin):
    if line.mode:
        kernel = 1 | line.flags & 0xfc | (2 if line.mode & _IS_OUTPUT else 0x10000) | line.edges << 17
        return kernel | line.mode << 8
    is_used = pin.holder not in (_ph.FREE, _ph.LEFT)
    return is_used | (2 if pin.output else 0x10000)


@_list_call(0, 0, "", "")
def gpio_get_line_info(handle, gpio):
    """0, the GPIO, its mode, its name and who has it."""
    with _lock:
        chip = _chip(handle)
        line = chip.line(gpio)
        result, pins = _ph.look()
        _check(result, BAD_LINEINFO_IOCTL)
        name = {0: "ID_SDA", 1: "ID_SCL"}.get(gpio, f"GPIO{gpio}")
        user = "lg" if line.mode else pins[gpio].name.decode(errors="replace") if pins[gpio].holder not in (_ph.FREE, _ph.LEFT) else ""
        return [0, gpio, _mode(chip, line, pins[gpio]), name, user]


@_call
def gpio_get_mode(handle, gpio):
    """1 somebody has it, 2 output, 4 active low, 8 open drain, 16 open source, 32 pull up, 64 pull down, 128 no pull; claimed with this handle as input 256,
    output 512, alert 1024, group 2048; 65536 input, 131072 rising edges, 262144 falling edges."""
    with _lock:
        chip = _chip(handle)
        line = chip.line(gpio)
        result, pins = _ph.look()
        _check(result, BAD_LINEINFO_IOCTL)
        return _mode(chip, line, pins[gpio])


def _instead_of_busy(code, function, *arguments, **names):
    """Only claiming an input or an output, and writing, say that a GPIO is busy. The others have an error of their own, and here its text says who has it."""
    try:
        function(*arguments, **names)
    except _Failure as failure:
        raise _Failure(code, failure.reason) if failure.code == GPIO_BUSY else failure


def _claim_input(chip, gpio, flags):
    line = chip.line(gpio)
    if not (line.mode & _IS_INPUT and _has(line)):
        _claim(chip, [line], _IS_INPUT, flags)


def _claim_output(chip, gpio, level, flags):
    line = chip.line(gpio)
    if not (line.mode & _IS_OUTPUT and _has(line)):
        _claim(chip, [line], _IS_OUTPUT, flags, [level])


@_call
def gpio_claim_input(handle, gpio, lFlags=0):
    """An input stays as it is: free it first to change its flags."""
    with _lock:
        _claim_input(_chip(handle), gpio, lFlags)


@_call
def gpio_claim_output(handle, gpio, level=0, lFlags=0):
    """An output stays as it is, with its level."""
    with _lock:
        _claim_output(_chip(handle), gpio, level, lFlags)


@_call
def group_claim_input(handle, gpio, lFlags=0):
    """The first one of the list is the group's leader, and stands for the group in other calls."""
    with _lock:
        chip = _chip(handle)
        if len(gpio) == 1:
            _claim_input(chip, gpio[0], lFlags)
        elif len(gpio):
            _claim(chip, [chip.line(one) for one in gpio], _IS_INPUT, lFlags)


@_call
def group_claim_output(handle, gpio, levels=[0], lFlags=0):
    """Levels that are missing are 0."""
    with _lock:
        chip = _chip(handle)
        levels = list(levels) + [0] * (len(gpio) - len(levels))
        if len(gpio) == 1:
            _claim_output(chip, gpio[0], levels[0], lFlags)
        elif len(gpio):
            _claim(chip, [chip.line(one) for one in gpio], _IS_OUTPUT, lFlags, levels)


@_call
def gpio_free(handle, gpio):
    """The GPIO, or the group that it leads, goes back to what it was."""
    with _lock:
        line = _chip(handle).line(gpio)
        if not line.mode:
            raise _Failure(GPIO_NOT_ALLOCATED)
        _free(line)


@_call
def group_free(handle, gpio):
    return gpio_free.__wrapped__(handle, gpio)


@_call
def gpio_read(handle, gpio):
    """A free GPIO is claimed as an input first."""
    with _lock:
        chip = _chip(handle)
        line = chip.line(gpio)
        if not line.mode:
            _instead_of_busy(GPIO_NOT_ALLOCATED, _claim_input, chip, gpio, 0)
        return _level(line, _levels())


@_call
def gpio_write(handle, gpio, level):
    """A GPIO that is no output becomes one, unless it belongs to a group."""
    with _lock:
        chip = _chip(handle)
        line = chip.line(gpio)
        if line.mode & _IS_OUTPUT:
            _write(line, level)
        elif line.mode & _IS_GROUP:
            raise _Failure(GPIO_NOT_AN_OUTPUT)
        else:
            _claim_output(chip, gpio, level, 0)


def _leader(handle, gpio):
    line = _chip(handle).line(gpio)
    if line.group[0] is not line:
        raise _Failure(NOT_GROUP_LEADER)
    if not line.mode:
        raise _Failure(GPIO_NOT_ALLOCATED)
    return line


@_list_call(0)
def group_read(handle, gpio):
    """The size of the group and its levels, bit 0 for the leader."""
    with _lock:
        group, levels = _leader(handle, gpio).group, _levels()
        return [len(group), sum(_level(line, levels) << index for index, line in enumerate(group))]


def _write_group(group, bits, mask):
    chosen = [(line, bits >> index & 1) for index, line in enumerate(group) if mask >> index & 1]
    if any(line.flags & (SET_OPEN_DRAIN | SET_OPEN_SOURCE) for line, _ in chosen):
        for line, level in chosen:
            _write(line, level)
    elif chosen:
        # All in the same moment.
        levels = sum(line.bit for line, level in chosen if bool(level) ^ line.is_inverted)
        _check(_ph.library.ph_write(sum(line.bit for line, _ in chosen), levels), BAD_WRITE)


@_call
def group_write(handle, gpio, group_bits, group_mask=GROUP_ALL):
    with _lock:
        line = _leader(handle, gpio)
        if not line.mode & _IS_OUTPUT:
            raise _Failure(BAD_WRITE)
        _write_group(line.group, group_bits, group_mask)
        return len(line.group)


# MARK: PWM and waves

_TX_ROOM = 10
_settings = {0: 0, 1: 10}       # debug level, and the shortest cycle of PWM in microseconds


class _Tx:
    """A signal and what follows it. The library makes PWM without an end, and a thread of Python everything else."""

    def __init__(self, line, kind):
        self.line, self.kind, self.thread = line, kind, None
        self.entries = collections.deque()
        self.is_active, self.is_in_library = True, False
        line.tx[kind] = self

    def add(self, entry):
        """Behind the others, but an endless signal ends for it. Gives the room that is left."""
        if self.kind == TX_PWM and len(self.entries) > 1 and self.entries[-1][2] < 0:
            self.entries.pop()
        if len(self.entries) >= _TX_ROOM:
            raise _Failure(TX_QUEUE_FULL)
        if self.is_in_library:
            before = self.entries[0]
            self.entries[0] = entry
            try:
                if not self._hand_over():
                    _ph.library.ph_pwm_stop(self.line.bit)
                    self.is_in_library = False
                    self._start()
            except _Failure:
                if self.is_active:
                    self.entries = collections.deque([before])
                raise
            return _TX_ROOM - 2
        self.entries.append(entry)
        if len(self.entries) == 1:
            try:
                if not self._hand_over():
                    self._start()
            except _Failure:
                self.end()
                raise
        return _TX_ROOM - len(self.entries)

    def _start(self):
        self.thread = threading.Thread(target=self._pulses if self.kind == TX_PWM else self._wave, name="lgpio signal", daemon=True)
        self.thread.start()

    def is_running(self):
        """Not if Ctrl-C came before it had begun."""
        return self.is_active and (self.is_in_library or self.thread is not None and self.thread.is_alive())

    def _goes_on(self):
        """For its thread. Another one takes over if Ctrl-C has cut the start of this one."""
        return self.is_active and self.thread is threading.current_thread()

    def _hand_over(self):
        """False if the library cannot make it: it has an end, is too fast or slow for it, or the GPIO must not drive both levels."""
        if self.kind != TX_PWM or self.entries[0][2] >= 0 or self.line.flags & (SET_OPEN_DRAIN | SET_OPEN_SOURCE):
            return False
        on, off, _ = self.entries[0]
        high = off if self.line.is_inverted else on
        # Before the call, as Ctrl-C may come right after it.
        had_one, self.is_in_library = self.is_in_library, True
        result = _ph.library.ph_pwm(self.line.gpio, (on + off) * 1000, high * 1000, _ph.PWM_ANY)
        if result != _ph.OK:
            self.is_in_library = had_one
        if result in (_ph.UNSUPPORTED, _ph.BAD_ARGUMENT):
            return False
        _check(result, BAD_PWM_MICROS)
        return True

    def end(self):
        self.is_active = self.is_in_library = False
        if self.line.tx.get(self.kind) is self:
            del self.line.tx[self.kind]
        self.entries.clear()

    def stop(self):
        """The level is what a steady signal had, and else low. Ctrl-C may cut it anywhere: the signal is forgotten only when it has ended, and can be stopped again."""
        try:
            if self.kind == TX_PWM and self.entries:
                on, off, _ = self.entries[0]
                _write(self.line, on and not off)
        except _Failure:
            _ph.library.ph_pwm_stop(self.line.bit)
            self.end()
            raise
        if self.is_in_library:
            _ph.library.ph_pwm_stop(self.line.bit)
        self.end()

    def _pulses(self):
        due = time.monotonic()
        tried = None                # the endless signal that the library has refused
        while True:
            with _lock:
                if not self._goes_on():
                    return
                while self.is_active and (self.entries[0][2] == 0 or self.entries[0][2] < 0 and len(self.entries) > 1):
                    self.entries.popleft()
                    if not self.entries:
                        self.end()
                if not self.is_active:
                    return
                entry = self.entries[0]
                on, off, cycles = entry
                try:
                    if cycles > 0:
                        entry[2] -= 1
                    elif tried is not entry:
                        if self._hand_over():
                            return
                        tried = entry
                    _write(self.line, on > 0)
                except _Failure:
                    return self.end()
            if on:
                due = _wait(due, on)
                with _lock:
                    if not self._goes_on():
                        return
                    try:
                        if off or entry[2] == 0:
                            _write(self.line, 0)
                    except _Failure:
                        return self.end()
            due = _wait(due, off)

    def _wave(self):
        due = time.monotonic()
        while True:
            with _lock:
                if not self._goes_on():
                    return
                pulses = self.entries[0]
            for bits, mask, delay in pulses:
                with _lock:
                    if not self._goes_on():
                        return
                    try:
                        _write_group(self.line.group, bits, mask)
                    except _Failure:
                        return self.end()
                due = _wait(due, delay)
            with _lock:
                if not self._goes_on():
                    return
                self.entries.popleft()
                if not self.entries:
                    return self.end()


def _wait(due, microseconds):
    """Until so long after the last moment. If that is over already, the next one counts from now, so that no pulse becomes shorter than it should be."""
    due += microseconds / 1e6
    left = due - time.monotonic()
    if left > 0:
        time.sleep(left)
        return due
    return time.monotonic()


def _output(chip, gpio):
    line = chip.line(gpio)
    if not line.mode & _IS_OUTPUT:
        if line.mode & _IS_GROUP and not _has_ended():
            raise _Failure(GPIO_NOT_AN_OUTPUT)
        _instead_of_busy(GPIO_NOT_AN_OUTPUT, _claim_output, chip, gpio, 0, 0)
    return line


def _signal(line, kind):
    """Not one whose begin or end was cut by Ctrl-C."""
    with _lock:
        tx = line.tx.get(kind)
        if tx and not tx.is_running():
            tx.end()
            return None
        return tx


def _tx_pulse(handle, gpio, on, off, cycles):
    with _lock:
        chip = _chip(handle)
        tx = _signal(chip.line(gpio), TX_PWM)
        if on == 0 and off == 0 and tx:
            return tx.stop()
        if on < 0 or off < 0 or on + off <= _settings[1]:
            raise _Failure(BAD_PWM_MICROS)
        return (tx or _Tx(_output(chip, gpio), TX_PWM)).add([on, off, cycles if cycles > 0 else -1])


@_call
def tx_pulse(handle, gpio, pulse_on, pulse_off, pulse_offset=0, pulse_cycles=0):
    """Microseconds high and low, so many times or for ever. Both 0 ends it. Gives the room for more, which come one after another."""
    return _tx_pulse(handle, gpio, int(pulse_on), int(pulse_off), int(pulse_cycles))


@_call
def tx_pwm(handle, gpio, pwm_frequency, pwm_duty_cycle, pulse_offset=0, pulse_cycles=0):
    """0.1 to 10000 Hz and 0 to 100 %. 0 Hz ends it."""
    if pwm_frequency == 0:
        return _tx_pulse(handle, gpio, 0, 0, 0)
    if not 0.1 <= pwm_frequency <= 10000:
        raise _Failure(BAD_PWM_FREQ)
    if not 0 <= pwm_duty_cycle <= 100:
        raise _Failure(BAD_PWM_DUTY)
    cycle = int(1e6 / pwm_frequency + 0.5)
    on = int(pwm_duty_cycle / 100 * cycle + 0.5)
    return _tx_pulse(handle, gpio, on, cycle - on, int(pulse_cycles))


@_call
def tx_servo(handle, gpio, pulse_width, servo_frequency=50, pulse_offset=0, pulse_cycles=0):
    """500 to 2500 microseconds, 40 to 500 times a second. A width of 0 ends it."""
    if pulse_width == 0:
        return _tx_pulse(handle, gpio, 0, 0, 0)
    if not 40 <= servo_frequency <= 500:
        raise _Failure(BAD_SERVO_FREQ)
    cycle = int(1e6 / servo_frequency + 0.5)
    if not 500 <= pulse_width <= min(2500, cycle):
        raise _Failure(BAD_SERVO_WIDTH)
    return _tx_pulse(handle, gpio, int(pulse_width), cycle - int(pulse_width), int(pulse_cycles))


@_call
def tx_wave(handle, gpio, pulses):
    """A list of pulse for the group that the GPIO leads. Gives the room for more."""
    if not len(pulses):
        return 0
    with _lock:
        line = _output(_chip(handle), gpio)
        return (_signal(line, TX_WAVE) or _Tx(line, TX_WAVE)).add([(one.group_bits, one.group_mask, one.pulse_delay) for one in pulses])


def _tx_of(handle, gpio, kind):
    if kind not in (TX_PWM, TX_WAVE):
        raise _Failure(BAD_TX_TYPE)
    return _signal(_chip(handle).line(gpio), kind)


@_call
def tx_busy(handle, gpio, kind):
    with _lock:
        return int(_tx_of(handle, gpio, kind) is not None)


@_call
def tx_room(handle, gpio, kind):
    with _lock:
        tx = _tx_of(handle, gpio, kind)
        return _TX_ROOM - len(tx.entries) if tx else _TX_ROOM


# MARK: Alerts

_watches = {}                   # by their numbers, which are never used again: what comes from an old one is dropped
_watch_count = 0


def _begin_watch(chip, line):
    global _watch_count
    _watch_count += 1
    line.watch = _watch_count
    _watches[line.watch] = (chip, line)
    line.last_level = _level(line, _levels())
    # An edge starts the watchdog, so there is nothing to guard yet.
    line.last_report, line.is_watchdog_over = 0, True
    # Which edge is a rising one depends on the active level; the library knows only the wire's.
    edges = line.edges if not line.is_inverted or line.edges == BOTH_EDGES else line.edges ^ BOTH_EDGES
    # If only one is wanted, the other one does not count, however soon it comes: else a short press of a button would be none.
    mode = _ph.REPORT_STEADY if edges == BOTH_EDGES else _ph.REPORT_QUIET
    result = _ph.library.ph_watch(line.bit, edges, line.debounce * 1000, mode, _ph.queue_reports, line.watch)
    if result != _ph.OK:
        _watches.pop(line.watch, None)
        line.watch = None
        _check(result, BAD_EVENT_REQUEST)


def _wake():
    """The thread of the callbacks may be waiting for longer than it should now."""
    if _notify_thread.thread is not None:
        _ph.queue_reports(None, 0, 0)


@_call
def gpio_claim_alert(handle, gpio, eFlags, lFlags=0, notify_handle=None):
    """Changes of the GPIO go to its callbacks, or to a handle of notify_open()."""
    with _lock:
        chip = _chip(handle)
        line = chip.line(gpio)
        if line.mode & _IS_GROUP and not _has_ended():
            raise _Failure(INVALID_GROUP_ALERT)
        _instead_of_busy(BAD_EVENT_REQUEST, _claim, chip, [line], _IS_ALERT, lFlags, edges=eFlags & BOTH_EDGES)
        line.notify = notify_handle
        if line.edges:
            _begin_watch(chip, line)
        _notify_thread.begin()


@_call
def gpio_set_debounce_micros(handle, gpio, debounce_micros):
    """With both edges, a change is reported when the level has been steady for so long, up to 5 seconds; with one, when it has not come again for so long."""
    with _lock:
        chip = _chip(handle)
        if not 0 <= debounce_micros <= 5000000:
            raise _Failure(BAD_DEBOUNCE_MICS)
        line = chip.line(gpio)
        line.debounce = int(debounce_micros)
        if line.watch is not None:
            _check(_ph.library.ph_set_debounce(line.bit, line.debounce * 1000), BAD_EVENT_REQUEST)


@_call
def gpio_set_watchdog_micros(handle, gpio, watchdog_micros):
    """If there is no other report for so long after one, up to 5 minutes, there is one with the level TIMEOUT."""
    with _lock:
        chip = _chip(handle)
        if not 0 <= watchdog_micros <= 300000000:
            raise _Failure(BAD_WATCHDOG_MICS)
        chip.line(gpio).watchdog = int(watchdog_micros)
    _wake()


class _CallbackThread:
    """Calls all callbacks, one after another."""

    def __init__(self):
        self.callbacks = []
        self.thread = None

    def begin(self):
        with _lock:
            if self.thread is None:
                self.thread = threading.Thread(target=self._run, name="lgpio callbacks", daemon=True)
                self.thread.start()

    def append(self, callback):
        with _lock:
            self.callbacks.append(callback)

    def remove(self, callback):
        with _lock:
            if callback in self.callbacks:
                self.callbacks.remove(callback)

    def _run(self):
        reports = (_ph.Report * 64)()
        while True:
            count = _ph.library.ph_next_reports(reports, len(reports), self._patience())
            for one in reports[:count]:
                watch, event = one.context, one.event
                if not watch:
                    continue
                if one.has_ended:
                    with _lock:
                        if watch in _watches:
                            _forget_if_ended()
                    continue
                with _lock:
                    if watch not in _watches:
                        continue
                    levels, tick = self._levels(_watches[watch][1], event, one.delay_ns)
                for level in levels:
                    self._report(watch, level, tick)
            if not count:
                # Only now: before, edges may have waited that a slow callback held up.
                self._look_for_silence()

    @staticmethod
    def _levels(line, event, delay):
        level = event.level ^ line.is_inverted
        tick = _ph.library.ph_nanoseconds(event.time) + _ph.clock_offset() + delay
        levels = [level]
        if event.flags & _ph.EVENT_MERGED:
            # The driver tells several changes in one, and lgpio's users want each: there and back, or once more than that.
            levels = [1 - level, level] if line.last_level == level else [level, 1 - level, level]
        line.last_level = level
        return [one for one in levels if line.edges & (RISING_EDGE if one else FALLING_EDGE)], tick

    def _report(self, watch, level, tick):
        with _lock:
            if watch not in _watches:
                return              # a callback has ended it just now
            chip, line = _watches[watch]
            line.last_report, line.is_watchdog_over = tick, level == TIMEOUT
            callbacks = [one for one in self.callbacks if (one.chip, one.gpio) == (chip.number, line.gpio)] if line.notify is None else []
            pipe = _objects.get(line.notify) if line.notify is not None else None
        if isinstance(pipe, _Notify):
            pipe.send(tick, chip.number, line.gpio, level)
        for one in callbacks:
            try:
                one.func(chip.number, line.gpio, level, tick)
            except BaseException:   # also sys.exit(), which ends only its own thread, and that would be all callbacks
                traceback.print_exc()

    @staticmethod
    def _dues():
        return [(line.last_report + line.watchdog * 1000, watch) for watch, (_, line) in _watches.items() if line.watchdog and not line.is_watchdog_over]

    def _patience(self):
        with _lock:
            dues = self._dues()
        return max(0, min(dues)[0] - time.monotonic_ns()) if dues else _ph.FOR_EVER

    def _look_for_silence(self):
        with _lock:
            silent = [due for due in self._dues() if due[0] <= time.monotonic_ns()]
        for due, watch in sorted(silent):
            self._report(watch, TIMEOUT, due)


_notify_thread = _CallbackThread()


class _callback_ADT:
    def __init__(self, gpiochip, gpio, edge, func):
        self.chip, self.gpio, self.edge, self.func = gpiochip, gpio, edge, func


class _callback:
    def __init__(self, chip, gpio, edge=RISING_EDGE, func=None):
        self.count = 0
        self.callb = _callback_ADT(chip, gpio, edge, func or self._tally)
        _notify_thread.append(self.callb)

    def cancel(self):
        _notify_thread.remove(self.callb)

    def _tally(self, chip, gpio, level, tick):
        self.count += 1

    def tally(self):
        return self.count

    def reset_tally(self):
        self.count = 0


def callback(handle, gpio, edge=RISING_EDGE, func=None):
    """Calls func(chip, gpio, level, tick) for each report of a GPIO that gpio_claim_alert() watches; that decides about the edges too. tick is in nanoseconds, on
    the clock of time.monotonic_ns(). Without a function it only counts, for tally()."""
    return _callback(handle >> 16, gpio, edge, func)


class _Notify:
    """A pipe with a name in the current folder, from which any program can read the reports."""

    def __init__(self):
        self.path = self.file = None
        self.is_paused = False

    def open(self, handle):
        path = os.path.abspath(f".lgd-nfy{handle}")
        if os.path.exists(path):
            os.unlink(path)
        os.mkfifo(path, 0o664)
        self.path, self.file = path, os.open(path, os.O_RDWR | os.O_NONBLOCK)

    def send(self, tick, chip, gpio, level):
        if not self.is_paused:
            try:
                os.write(self.file, struct.pack("QBBBBI", tick, chip, gpio, level, 0, 0))
            except OSError:
                pass            # nobody reads, and the pipe is full or gone

    def close(self, removes=True):
        os.close(self.file)
        if removes and os.path.exists(self.path):
            os.unlink(self.path)


@_call
def notify_open():
    """Gives a handle for gpio_claim_alert(). The reports are in the pipe .lgd-nfy and that number, 16 bytes each: QBBBBI for tick, chip, GPIO, level, flags."""
    with _lock:
        notify = _Notify()
        handle = _add(notify)
        try:
            notify.open(handle)
        except OSError as failure:
            del _objects[handle]
            raise _Failure(BAD_PATHNAME, str(failure))
        return handle


@_call
def notify_pause(handle):
    _get(handle, _Notify).is_paused = True


@_call
def notify_resume(handle):
    _get(handle, _Notify).is_paused = False


@_call
def notify_close(handle):
    _remove(handle, _Notify).close()


# MARK: I2C


class _Bus:
    def __init__(self, number, address=None):
        self.number, self.address = number, address


class _I2C(_Bus):
    pass


class _SPI(_Bus):
    pass


def _transfer(bus, *parts, code, address=None):
    """Bytes are written, a number is how many to read. Gives all that was read."""
    result, read = _ph.i2c_transfer(bus.number, bus.address if address is None else address, parts)
    if result == _ph.UNSUPPORTED:
        raise _Failure(BAD_SMBUS_CMD, _ph.error_text(result))
    _check(result, code)
    return read


def _byte(value, limit=0xff):
    value = operator.index(value)
    if not 0 <= value <= limit:
        raise _Failure(BAD_I2C_PARAM)
    return value.to_bytes(1 if limit == 0xff else 2, "little")


def _block(data):
    data = _bytes(data)
    if not 1 <= len(data) <= 32:
        raise _Failure(BAD_I2C_PARAM)
    return data


def _told(block):
    """What a device gave whose block begins with its length."""
    if block[0] > 32:
        raise _Failure(I2C_READ_FAILED)
    return [block[0], bytearray(block[1:1 + block[0]])]


@_call
def i2c_open(i2c_bus, i2c_address, i2c_flags=0):
    """A device on a bus, at 100 kHz. The usual bus is 1, on GPIO 2 and 3."""
    if not 0 <= i2c_address <= 0x7f:
        raise _Failure(BAD_I2C_ADDR)
    if i2c_flags:
        raise _Failure(BAD_I2C_FLAGS)
    number = ctypes.c_int()
    result = _ph.library.ph_i2c_open(i2c_bus, 100000, 0, ctypes.byref(number))
    _check(result, I2C_OPEN_FAILED if result == _ph.BUSY else BAD_I2C_BUS)
    return _add(_I2C(number.value, i2c_address))


@_call
def i2c_close(handle):
    _ph.library.ph_bus_close(_remove(handle, _I2C).number)


@_call
def i2c_write_quick(handle, bit):
    if bit not in (0, 1):
        raise _Failure(BAD_I2C_PARAM)
    if bit:
        raise _Failure(BAD_SMBUS_CMD, "RP1 cannot read without a byte.")
    _transfer(_get(handle, _I2C), b"", code=I2C_WRITE_FAILED)


@_call
def i2c_write_byte(handle, byte_val):
    _transfer(_get(handle, _I2C), _byte(byte_val), code=I2C_WRITE_FAILED)


@_call
def i2c_read_byte(handle):
    return _transfer(_get(handle, _I2C), 1, code=I2C_READ_FAILED)[0]


@_call
def i2c_write_byte_data(handle, reg, byte_val):
    _transfer(_get(handle, _I2C), _byte(reg) + _byte(byte_val), code=I2C_WRITE_FAILED)


@_call
def i2c_write_word_data(handle, reg, word_val):
    _transfer(_get(handle, _I2C), _byte(reg) + _byte(word_val, 0xffff), code=I2C_WRITE_FAILED)


@_call
def i2c_read_byte_data(handle, reg):
    return _transfer(_get(handle, _I2C), _byte(reg), 1, code=I2C_READ_FAILED)[0]


@_call
def i2c_read_word_data(handle, reg):
    return int.from_bytes(_transfer(_get(handle, _I2C), _byte(reg), 2, code=I2C_READ_FAILED), "little")


@_call
def i2c_process_call(handle, reg, word_val):
    return int.from_bytes(_transfer(_get(handle, _I2C), _byte(reg) + _byte(word_val, 0xffff), 2, code=I2C_READ_FAILED), "little")


@_call
def i2c_write_block_data(handle, reg, data):
    data = _block(data)
    _transfer(_get(handle, _I2C), _byte(reg) + bytes([len(data)]) + data, code=I2C_WRITE_FAILED)


@_list_call(bytearray)
def i2c_read_block_data(handle, reg):
    return _told(_transfer(_get(handle, _I2C), _byte(reg), _ph.LENGTH_FROM_DEVICE, code=I2C_READ_FAILED))


@_list_call(bytearray)
def i2c_block_process_call(handle, reg, data):
    data = _block(data)
    return _told(_transfer(_get(handle, _I2C), _byte(reg) + bytes([len(data)]) + data, _ph.LENGTH_FROM_DEVICE, code=I2C_READ_FAILED))


@_call
def i2c_write_i2c_block_data(handle, reg, data):
    _transfer(_get(handle, _I2C), _byte(reg) + _block(data), code=I2C_WRITE_FAILED)


@_list_call(bytearray)
def i2c_read_i2c_block_data(handle, reg, count):
    if not 1 <= count <= 32:
        raise _Failure(BAD_I2C_PARAM)
    return [count, bytearray(_transfer(_get(handle, _I2C), _byte(reg), count, code=I2C_READ_FAILED))]


@_list_call(bytearray)
def i2c_read_device(handle, count):
    if not 1 <= count <= 65536:
        raise _Failure(BAD_I2C_PARAM)
    return [count, bytearray(_transfer(_get(handle, _I2C), count, code=I2C_READ_FAILED))]


@_call
def i2c_write_device(handle, data):
    data = _bytes(data)
    if not 1 <= len(data) <= 65536:
        raise _Failure(BAD_I2C_PARAM)
    _transfer(_get(handle, _I2C), data, code=I2C_WRITE_FAILED)


@_list_call(bytearray)
def i2c_zip(handle, data):
    """Several transfers in one list: 0 end, 1 the next number has two bytes, 2 address, 3 flags, 4 read so many, 5 write so many and their bytes. Without another
    address in between they go over the bus in one piece."""
    data, bus = _bytes(data), _get(handle, _I2C)
    if not data:
        raise _Failure(BAD_POINTER)
    place, address, is_long = 0, bus.address, False
    pieces = []                 # an address, and the parts for it

    def number(code, size):
        nonlocal place
        if place + size > len(data):
            raise _Failure(code)
        place += size
        return int.from_bytes(data[place - size:place], "little")

    while place < len(data) and data[place] != 0:
        command, size, is_long = data[place], 2 if is_long else 1, False
        place += 1
        if command == 1:
            is_long = True
        elif command == 2:
            address = number(BAD_I2C_CMD, size)
        elif command == 3:
            if number(BAD_I2C_CMD, 2) & ~1:
                raise _Failure(BAD_I2C_SEG, "Flags are not possible with this driver.")
        elif command in (4, 5):
            code = BAD_I2C_RLEN if command == 4 else BAD_I2C_WLEN
            part = number(code, size)
            if command == 5:
                if place + part > len(data):
                    raise _Failure(code)
                place += part
                part = data[place - part:place]
            if not pieces or pieces[-1][0] != address or len(pieces[-1][1]) == _ph.I2C_MESSAGES:
                pieces.append((address, []))
            pieces[-1][1].append(part)
        else:
            raise _Failure(BAD_I2C_CMD)
    read = bytearray()
    for address, parts in pieces:
        read += _transfer(bus, *parts, code=BAD_I2C_SEG, address=address)
    return [len(read), read]


# MARK: SPI


@_call
def spi_open(spi_device, spi_channel, baud, spi_flags=0):
    """The flags are the mode, 0 to 3."""
    number = ctypes.c_int()
    result = _ph.library.ph_spi_open(spi_device, spi_channel, spi_flags & 3, baud, 0, ctypes.byref(number))
    _check(result, SPI_OPEN_FAILED)
    return _add(_SPI(number.value))


@_call
def spi_close(handle):
    _ph.library.ph_bus_close(_remove(handle, _SPI).number)


def _spi_transfer(handle, count, data=None, reads=True):
    if not 1 <= count <= _ph.SPI_BYTES:
        raise _Failure(BAD_SPI_COUNT)
    result, read = _ph.spi_transfer(_get(handle, _SPI).number, data, count, reads)
    _check(result, SPI_XFER_FAILED)
    return bytearray(read)


@_list_call(bytearray)
def spi_read(handle, count):
    return [count, _spi_transfer(handle, count)]


@_call
def spi_write(handle, data):
    data = _bytes(data)
    _spi_transfer(handle, len(data), data, reads=False)
    return len(data)


@_list_call(bytearray)
def spi_xfer(handle, data):
    data = _bytes(data)
    return [len(data), _spi_transfer(handle, len(data), data)]


# MARK: Serial

# Those of Linux for which macOS's termios has no constant. macOS sets them, and any other, with a call of its own.
_FAST = (460800, 500000, 576000, 921600, 1000000, 1152000, 1500000, 2000000, 2500000, 3000000, 3500000, 4000000)
_IOSSIOSPEED = 0x80085402       # _IOW('T', 2, speed_t), from IOKit/serial/ioss.h


class _Serial:
    def __init__(self, file):
        self.file = file


@_call
def serial_open(tty, baud, ser_flags=0):
    """8 bits, no parity, one stop bit. macOS names the ports /dev/cu.…"""
    if ser_flags:
        raise _Failure(BAD_SERIAL_FLAGS)
    speed = getattr(termios, f"B{baud}", None)
    if speed is None and baud not in _FAST:
        raise _Failure(BAD_SERIAL_SPEED)
    try:
        file = os.open(tty, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    except OSError as failure:
        raise _Failure(SERIAL_OPEN_FAILED, str(failure))
    try:
        _tty.setraw(file)
        settings = termios.tcgetattr(file)
        settings[2] = settings[2] & ~termios.CSTOPB | termios.CLOCAL | termios.CREAD
        settings[4] = settings[5] = termios.B230400 if speed is None else speed
        settings[6][termios.VMIN] = settings[6][termios.VTIME] = 0
        termios.tcsetattr(file, termios.TCSANOW, settings)
    except termios.error as failure:
        os.close(file)
        raise _Failure(SERIAL_OPEN_FAILED, str(failure))
    if speed is None:
        try:
            fcntl.ioctl(file, _IOSSIOSPEED, struct.pack("L", baud))
        except OSError as failure:
            os.close(file)
            raise _Failure(BAD_SERIAL_SPEED, f"the port cannot do {baud}: {failure}")
    return _add(_Serial(file))


@_call
def serial_close(handle):
    os.close(_remove(handle, _Serial).file)


def _serial_read(handle, count):
    try:
        data = os.read(_get(handle, _Serial).file, count)
    except BlockingIOError:
        data = b""
    except OSError as failure:
        raise _Failure(SERIAL_READ_FAILED, str(failure))
    if not data:
        raise _Failure(SERIAL_READ_NO_DATA)
    return data


@_call
def serial_read_byte(handle):
    return _serial_read(handle, 1)[0]


@_list_call(bytearray)
def serial_read(handle, count=1000):
    """What is there already, at most so many bytes."""
    if count < 1:
        raise _Failure(BAD_SERIAL_PARAM)
    try:
        data = _serial_read(handle, count)
    except _Failure as failure:
        if failure.code != SERIAL_READ_NO_DATA:
            raise
        data = b""
    return [len(data), bytearray(data)]


@_call
def serial_write(handle, data):
    data, file = memoryview(_bytes(data)), _get(handle, _Serial).file
    if not len(data):
        raise _Failure(BAD_SERIAL_PARAM)
    while len(data):
        try:
            data = data[os.write(file, data):]
        except BlockingIOError:
            time.sleep(0.001)
        except OSError as failure:
            raise _Failure(SERIAL_WRITE_FAILED, str(failure))


@_call
def serial_write_byte(handle, byte_val):
    if not 0 <= byte_val <= 255:
        raise _Failure(BAD_SERIAL_PARAM)
    return serial_write.__wrapped__(handle, bytes([byte_val]))


@_call
def serial_data_available(handle):
    """The number of bytes that can be read."""
    import array
    count = array.array("i", [0])
    try:
        fcntl.ioctl(_get(handle, _Serial).file, termios.FIONREAD, count)
    except OSError as failure:
        raise _Failure(SERIAL_READ_FAILED, str(failure))
    return count[0]


# MARK: Settings


@_list_call(0)
def get_internal(config_id):
    if config_id not in _settings:
        raise _Failure(BAD_CONFIG_ID)
    return [0, _settings[config_id]]


@_call
def set_internal(config_id, config_value):
    """1 is the shortest cycle of PWM in microseconds, up to 1000. 0, lgpio's debug level, does nothing here."""
    if config_id not in _settings:
        raise _Failure(BAD_CONFIG_ID)
    if config_id == 1 and not 0 <= config_value <= 1000:
        raise _Failure(BAD_CONFIG_VALUE)
    _settings[config_id] = config_value


class _EndLock:
    """While Python ends, a thread that had the lock may be gone for good, and nobody must wait for it: the pins go back only when the process ends."""

    def __init__(self, lock, is_finalizing=sys.is_finalizing):
        self.lock, self.is_finalizing = lock, is_finalizing

    def __enter__(self):
        try:
            self.lock.acquire(timeout=0.1 if self.is_finalizing() else -1)
        except RuntimeError:
            pass

    def __exit__(self, *_):
        try:
            self.lock.release()
        except RuntimeError:
            pass


@atexit.register
def _end():
    """Other modules may still use the pins in their own last functions."""
    global _lock
    with _lock:
        signals = [tx for chip in _objects.values() if isinstance(chip, _Chip) for line in chip.lines for tx in line.tx.values() if tx.thread]
        for tx in signals:
            tx.end()
        for thing in list(_objects.values()):
            if isinstance(thing, _Notify):
                thing.close()
        _lock = _EndLock(_lock)
    for tx in signals:
        if tx.thread.is_alive():
            tx.thread.join(0.1)


def _begin_child():
    """After fork() the pins belong to the parent alone, and none of its threads is here. Whoever tries hears that from the library."""
    global _lock
    _lock = threading.RLock()
    _notify_thread.thread = None
    _watches.clear()
    for thing in list(_objects.values()):
        if isinstance(thing, _Chip):
            for line in thing.lines:
                for tx in list(line.tx.values()):
                    tx.end()
                line.watch = None
        elif isinstance(thing, _Notify):
            thing.close(removes=False)
    for handle in [handle for handle, thing in _objects.items() if isinstance(thing, _Notify)]:
        del _objects[handle]


os.register_at_fork(after_in_child=_begin_child)
