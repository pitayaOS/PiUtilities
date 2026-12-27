# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""gpiod for macOS on a Raspberry Pi 5.

The same classes and functions as the Python module of libgpiod 2 for Linux, on PiHeader instead of Linux's device files, so that scripts and libraries which use it run
unchanged. Written from the public documentation alone (https://libgpiod.readthedocs.io, and https://docs.kernel.org/userspace-api/gpio/ for what a setting means).

What differs:

- /dev/gpiochip0, and /dev/gpiochip4 as on a Pi 5 with an older Linux, are only names here. There is no such file, and both mean the header, whose lines 0 to 27 are its GPIO.
- When a request is released, or the script ends, its lines go back to what they were.
- Nobody tells of changes that other programs make: watch_line_info() and what belongs to it raise an OSError.
- Of another program's line get_line_info() knows the program's name, the direction and the pull. The consumer and the other settings are known only in the program itself.
- read_edge_events() always waits for an edge if there is none, also when the descriptor is non-blocking. wait_edge_events(0) tells whether there is one.
- An OSError has the reason in its text, such as who is using a line.
"""
import collections.abc
import ctypes
import dataclasses
import datetime
import enum
import errno
import itertools
import math
import operator
import os
import re
import select
import sys
import threading
import time
import weakref

import piheader as _ph

from . import line
from .line import Bias as _Bias, Clock as _Clock, Direction as _Direction, Drive as _Drive, Edge as _Edge, Value as _Value

__version__ = "2.6.0"
__all__ = ["Chip", "ChipClosedError", "ChipInfo", "EdgeEvent", "InfoEvent", "LineInfo", "LineRequest", "LineSettings", "RequestReleasedError", "is_gpiochip_device", "line",
           "request_lines"]

_NAMES = ["ID_SDA", "ID_SCL", *(f"GPIO{gpio}" for gpio in range(2, _ph.PINS))]
_PULLS = {_Bias.DISABLED: _ph.PULL_NONE, _Bias.PULL_UP: _ph.PULL_UP, _Bias.PULL_DOWN: _ph.PULL_DOWN}


class ChipClosedError(Exception):
    """The chip was closed before."""


class RequestReleasedError(Exception):
    """The request was released before."""


@dataclasses.dataclass(frozen=True)
class ChipInfo:
    name: str
    label: str
    num_lines: int


@dataclasses.dataclass
class LineSettings:
    """How a line is to be. A debounced line has a new value when its level has been steady for so long."""
    direction: _Direction = _Direction.AS_IS
    edge_detection: _Edge = _Edge.NONE
    bias: _Bias = _Bias.AS_IS
    drive: _Drive = _Drive.PUSH_PULL
    active_low: bool = False
    debounce_period: datetime.timedelta = datetime.timedelta(0)
    event_clock: _Clock = _Clock.MONOTONIC
    output_value: _Value = _Value.INACTIVE


class LineInfo:
    """What a line is at one moment."""
    __slots__ = ("offset", "name", "used", "consumer", "direction", "active_low", "bias", "drive", "edge_detection", "event_clock", "debounced", "debounce_period")

    def __init__(self, offset, name, used, consumer, direction, active_low, bias, drive, edge_detection, event_clock, debounced, debounce_period_us):
        values = (offset, name, used, consumer, _Direction(direction), active_low, _Bias(bias), _Drive(drive), _Edge(edge_detection), _Clock(event_clock), debounced,
                  datetime.timedelta(microseconds=debounce_period_us))
        for name, value in zip(self.__slots__, values):
            object.__setattr__(self, name, value)

    def __setattr__(self, name, value):
        raise dataclasses.FrozenInstanceError(f"cannot assign to field {name!r}")

    def __repr__(self):
        return f"LineInfo({', '.join(f'{name}={getattr(self, name)!r}' for name in self.__slots__)})"


@dataclasses.dataclass(frozen=True)
class EdgeEvent:
    """An edge. Its time is in nanoseconds, on the clock of time.monotonic_ns() or of time.time_ns(). Where edges were lost, their numbers are missing."""

    class Type(enum.Enum):
        RISING_EDGE = 1
        FALLING_EDGE = 2

    event_type: Type
    timestamp_ns: int
    line_offset: int
    global_seqno: int
    line_seqno: int

    def __post_init__(self):
        object.__setattr__(self, "event_type", self.Type(self.event_type))


@dataclasses.dataclass(frozen=True)
class InfoEvent:
    """Only here for its name: nobody makes one."""

    class Type(enum.Enum):
        LINE_REQUESTED = 1
        LINE_RELEASED = 2
        LINE_CONFIG_CHANGED = 3

    event_type: Type
    timestamp_ns: int
    line_info: LineInfo

    def __post_init__(self):
        object.__setattr__(self, "event_type", self.Type(self.event_type))


def _check(result, text=None):
    if result in (_ph.NO_DRIVER, _ph.NOT_CLAIMED):
        raise OSError(errno.ENODEV, "The header's driver has ended, and this request with it.")
    if result != _ph.OK:
        raise _ph.os_error(result, text)


def _seconds(timeout):
    return timeout.total_seconds() if isinstance(timeout, datetime.timedelta) else timeout


def _offset_of(identifier):
    """A name comes first, then a number, also one in a string."""
    if isinstance(identifier, str):
        if identifier in _NAMES:
            return _NAMES.index(identifier)
        if not re.fullmatch(r"\s*\d+\s*", identifier, re.ASCII) or int(identifier) >= _ph.PINS:
            raise FileNotFoundError(errno.ENOENT, f"The header has no line {identifier!r}")
        return int(identifier)
    offset = operator.index(identifier)
    if not 0 <= offset < _ph.PINS:
        raise OSError(errno.EINVAL, f"The header has no line {offset}")
    return offset


def _by_line(config):
    """{(what the caller calls it, offset): its settings}"""
    lines, seen = {}, set()
    for key, settings in config.items():
        for one in key if isinstance(key, collections.abc.Iterable) and not isinstance(key, str) else (key,):
            offset = _offset_of(one)
            if offset in seen:
                raise ValueError(f"line {one!r} is in the configuration twice")
            seen.add(offset)
            lines[one, offset] = settings
    return lines


class _Line:
    """A line of a request, with settings that are complete and allowed."""

    def __init__(self, offset, settings, value=None):
        settings = dataclasses.replace(settings)        # the caller may go on changing its own
        self.offset, self.bit, self.settings = offset, 1 << offset, settings
        self.value = _Value(settings.output_value if value is None else value)
        # Who wants edges, or the level when it is steady, wants an input.
        self.debounce = settings.debounce_period // datetime.timedelta(microseconds=1)
        if settings.direction == _Direction.AS_IS and (settings.edge_detection != _Edge.NONE or self.debounce):
            settings.direction = _Direction.INPUT
        self.is_output = settings.direction == _Direction.OUTPUT
        if self.is_output and (settings.edge_detection != _Edge.NONE or self.debounce):
            raise OSError(errno.EINVAL, f"Line {offset} cannot be an output and have edge detection or debouncing")
        if not 0 <= self.debounce <= 3600 * 1000000:
            raise OSError(errno.EINVAL, "The debounce period can be up to an hour")
        if settings.event_clock == _Clock.HTE:
            raise OSError(errno.EOPNOTSUPP, "The header has no hardware timestamps")

    def find_direction(self, pin):
        """For AS_IS. True if the pin can stay as it is: an output, or whatever can be read, such as a signal that somebody left running. The inputs of most pins are off until
        somebody uses them, and those have to become an input."""
        self.is_output = pin.function == 5 and bool(pin.output)
        if self.is_output:
            self.value = _Value(pin.latch ^ self.settings.active_low)
        return self.is_output or not pin.blind

    def level(self, value):
        """For the wire."""
        return (value == _Value.ACTIVE) != self.settings.active_low

    def set_up(self, value):
        """(direction, level): an open drain only pulls down, and an open source only up. Otherwise the line is an input."""
        level = self.level(value)
        is_quiet = self.settings.drive == (_Drive.OPEN_DRAIN if level else _Drive.OPEN_SOURCE)
        return _ph.OUTPUT if self.is_output and not is_quiet else _ph.INPUT, level

    @property
    def watched(self):
        """What the library has to look for: edges on the wire, and nanoseconds."""
        edges = self.settings.edge_detection.value
        if self.settings.active_low and edges in (1, 2):
            edges ^= 3
        return (edges, self.debounce * 1000) if edges or self.debounce else None


def _apply(groups):
    """Pins with the same direction and pull change in the same moment: {(direction, pull): [(bit, level)]}"""
    for (direction, pull), members in groups.items():
        _check(_ph.library.ph_set_up(sum(bit for bit, _ in members), direction, pull, sum(bit for bit, level in members if level)))


_held = weakref.WeakValueDictionary()       # by the offset, the request of this program
_numbers = itertools.count(1)


class _Use:
    """A call that uses the request, with its lock. release() may come in the middle, from a signal's handler, or while a thread waits: then the last call closes the queue."""

    def __init__(self, request):
        self.request = request

    def __enter__(self):
        self.request._calls += 1
        try:
            self.request._check()
        except BaseException:
            self.__exit__()
            raise

    def __exit__(self, *_):
        self.request._end_call()


class LineRequest:
    """Lines that this program has for itself, until release(). Made by request_lines()."""

    _queue = None

    def __init__(self, chip_name, lines, consumer, size):
        """Not for others, as on Linux."""
        # Released: nobody may use it any more. Over: it has nothing left. Ctrl-C may come in between, and then the next release() or the end of the object goes on.
        self._is_released = self._is_over = self._holds = False
        self._generation = None
        self._calls = 0
        self._lock = threading.RLock()
        self._chip_name, self._consumer, self._process, self._note = chip_name, consumer, os.getpid(), f"gpiod {next(_numbers)}"
        self._names = {name: offset for name, offset in lines}
        self._lines = {offset: made for (_, offset), made in lines.items()}
        self._past = {}         # by the offset, settings of before: [(when they ended, settings)]
        self._mask = sum(made.bit for made in self._lines.values())
        self._room = max(1, min(size or 16 * len(self._lines), _ph.REPORTS))
        try:
            self._claim()
            result, pins = _ph.look()
            _check(result)
            self._queue = ctypes.c_void_p()
            result = _ph.library.ph_queue_open(self._room, ctypes.byref(self._queue))
            if result == _ph.FAILED:
                raise OSError(ctypes.get_errno(), os.strerror(ctypes.get_errno()))
            _check(result)
            groups = {}
            for made in self._lines.values():
                if made.settings.direction == _Direction.AS_IS and made.find_direction(pins[made.offset]):
                    if made.settings.bias in _PULLS:
                        groups.setdefault((_ph.DIRECTION_AS_IS, _PULLS[made.settings.bias]), []).append((made.bit, False))
                else:
                    self._add_to(groups, made)
            _apply(groups)
            self._watch(self._lines.values())
        except BaseException:
            self.release()
            raise

    def _claim(self):
        for _ in range(3):
            with _ph.claiming:
                result, _ = _ph.look()
                if result != _ph.OK:
                    raise _ph.os_error(result)
                self._take()
                self._holds = True
                result = _ph.library.ph_claim(self._mask)
                self._generation = _ph.library.ph_generation()
                if all(_ph.user(offset) == self._note for offset in self._lines):
                    _check(result, next(filter(None, map(_ph.holder_text, self._lines)), None))
                    return
                # The driver has ended since, and may be back.
                self._let_go()
        _check(_ph.NO_DRIVER)

    def _take(self):
        """The library gives a program its own pins again, so the parts of a program have to agree among themselves."""
        is_free = {offset: _ph.take(offset, self._note) for offset in self._lines}
        _, pins = _ph.look()
        for offset in self._lines:
            if not is_free[offset] or pins[offset].holder == _ph.APP and pins[offset].process == self._process:
                raise OSError(errno.EBUSY, f"GPIO{offset} is in use by this program.")
            _held[offset] = self

    def _let_go(self):
        """Can be done again if Ctrl-C has cut it. The notes go last: until then nobody else in this program takes the lines."""
        if self._holds and self._generation in (None, _ph.library.ph_generation()):
            _ph.library.ph_release(self._mask)
        self._holds = False
        for offset in self._lines:
            if _ph.user(offset) in (self._note, None) and _held.get(offset) in (self, None):
                _held.pop(offset, None)
            _ph.let_go(offset, self._note)

    @staticmethod
    def _add_to(groups, made):
        direction, level = made.set_up(made.value)
        groups.setdefault((direction, _PULLS.get(made.settings.bias, _ph.PULL_AS_IS)), []).append((made.bit, level))

    def _watch(self, lines):
        groups = {}
        for made in lines:
            if made.watched:
                groups[made.watched] = groups.get(made.watched, 0) | made.bit
        for (edges, debounce), bits in groups.items():
            _check(_ph.library.ph_queue_watch(self._queue, bits, edges, debounce))

    def __enter__(self):
        self._check()
        return self

    def __exit__(self, *_):
        self.release()

    def __del__(self):
        if hasattr(self, "_past") and not sys.is_finalizing():
            # Nobody is here any more, but Ctrl-C may have come before somebody had counted back, or let go of the lock.
            self._calls, self._lock = 0, threading.RLock()
            self.release()
            self._close()

    def __repr__(self):
        return "<LineRequest released>" if self._is_released else f"<LineRequest of {self._chip_name}: {list(self._names)}>"

    def _check(self):
        if self._is_released:
            raise RequestReleasedError("this request was released")
        if self._process != os.getpid():
            raise _ph.os_error(_ph.FORKED)
        if _ph.library.ph_generation() != self._generation:
            _check(_ph.NO_DRIVER)

    def _locked(self):
        """The lock itself, as Python lets go of it whenever Ctrl-C comes. In a copy made by fork() a thread that is not there may have it for good, so that is asked before."""
        self._check()
        return self._lock

    def release(self):
        """The lines go back to what they were."""
        if self._process != os.getpid():
            # A copy made by fork(): the lines are the original's, and a thread that is not here may have the lock.
            self._is_released = self._is_over = True
            self._close()
            return
        with self._lock:
            if self._is_over:
                return
            self._is_released = True
            self._let_go()
            if self._calls:
                _ph.library.ph_queue_wake(self._queue)      # the last of them closes it
            else:
                self._close()
            self._is_over = True

    def _end_call(self):
        self._calls -= 1
        if self._is_released and not self._calls:
            self._close()

    def _close(self):
        queue = vars(self).pop("_queue", None)      # in one step: a signal's handler may do the same
        if queue:
            _ph.library.ph_queue_close(queue)

    @property
    def chip_name(self):
        self._check()
        return self._chip_name

    @property
    def lines(self):
        """As they were called in the request."""
        self._check()
        return list(self._names)

    @property
    def offsets(self):
        self._check()
        return list(self._lines)

    @property
    def num_lines(self):
        self._check()
        return len(self._lines)

    @property
    def fd(self):
        """For select, poll and asyncio: readable while edges wait. Read them with read_edge_events()."""
        with self._locked(), _Use(self):
            return _ph.library.ph_queue_descriptor(self._queue)

    def fileno(self):
        return self.fd

    def _line(self, name):
        offset = self._names.get(name)
        if offset is None:
            offset = _offset_of(name)
        if offset not in self._lines:
            raise OSError(errno.EINVAL, f"Line {name!r} is not in this request")
        return self._lines[offset]

    def get_value(self, line):
        return self.get_values([line])[0]

    def get_values(self, lines=None):
        """All of the same moment. Without a list, of every line in the request."""
        with self._locked(), _Use(self):
            chosen = list(self._lines.values()) if lines is None else [self._line(one) for one in lines]
            levels = ctypes.c_uint32()
            _check(_ph.library.ph_read(ctypes.byref(levels)))
            self._check()       # if the driver has ended, that call may have found a new one
            steady = _ph.library.ph_queue_levels(self._queue)
            return [_Value((steady if made.debounce else levels.value) >> made.offset & 1 ^ made.settings.active_low) for made in chosen]

    def set_value(self, line, value):
        self.set_values({line: value})

    def set_values(self, values):
        """All in the same moment, but those with an open drain or source follow."""
        with self._locked(), _Use(self):
            # The same line may be there by its name and its number: the last one counts.
            chosen = {made.offset: (made, _Value(value)) for made, value in ((self._line(one), value) for one, value in values.items())}.values()
            for made, _ in chosen:
                if not made.is_output:
                    raise PermissionError(errno.EPERM, f"Line {made.offset} is an input")
            plain = [(made.bit, made.level(value)) for made, value in chosen if made.settings.drive == _Drive.PUSH_PULL]
            if plain:
                _check(_ph.library.ph_write(sum(bit for bit, _ in plain), sum(bit for bit, level in plain if level)))
            groups = {}
            for made, value in chosen:
                made.value = value
                if made.settings.drive != _Drive.PUSH_PULL:
                    self._add_to(groups, made)
            _apply(groups)

    def reconfigure_lines(self, config):
        """Lines without settings, or whose settings have no direction, stay as they are. So do edges that wait to be read. Other lines are ignored."""
        known = {}
        for key, settings in config.items():
            for one in key if isinstance(key, collections.abc.Iterable) and not isinstance(key, str) else (key,):
                try:
                    if settings is not None and self._names.get(one, _offset_of(one)) in self._lines:
                        known[one] = settings
                except OSError:
                    pass
        with self._locked(), _Use(self):
            changed = [_Line(offset, settings) for (_, offset), settings in _by_line(known).items()]
            changed = [made for made in changed if made.settings.direction != _Direction.AS_IS]
            rewatched = [made for made in changed if made.watched != self._lines[made.offset].watched]
            ended = sum(made.bit for made in rewatched if self._lines[made.offset].watched)
            try:
                if ended:
                    _check(_ph.library.ph_unwatch(ended))
                groups = {}
                for made in changed:
                    self._add_to(groups, made)
                _apply(groups)
                now = time.monotonic_ns() - _ph.clock_offset()
                for made in changed:
                    before = self._lines[made.offset].settings
                    if (before.active_low, before.event_clock) != (made.settings.active_low, made.settings.event_clock):
                        past = self._past.setdefault(made.offset, [])
                        past.append((now, before))
                        del past[:-1000]        # if nobody ever reads
                    self._lines[made.offset] = made
                self._watch(rewatched)
            except OSError:
                if _ph.library.ph_generation() != self._generation:
                    _ph.library.ph_queue_wake(self._queue)      # who waits for edges has to hear it too
                raise

    def wait_edge_events(self, timeout=None):
        """Whether edges can be read. The timeout is in seconds, or a timedelta; None waits for ever."""
        timeout = _seconds(timeout)
        end = None if timeout is None else time.monotonic() + timeout
        with self._locked(), _Use(self):
            descriptor = _ph.library.ph_queue_descriptor(self._queue)
            self._calls += 1
        try:
            poll = select.poll()
            poll.register(descriptor, select.POLLIN)
            while True:
                left = 1 if end is None else min(max(end - time.monotonic(), 0), 1)
                is_ready = bool(poll.poll(math.ceil(left * 1000)))
                if is_ready and not self._is_released:
                    return True
                self._check()
                if end is not None and time.monotonic() >= end:
                    return False
        finally:
            with self._lock:
                self._end_call()

    def read_edge_events(self, max_events=None):
        """Waits for an edge if there is none, and gives those that are there, oldest first."""
        room = self._room if max_events is None else min(operator.index(max_events), self._room)
        if room < 1:
            raise ValueError("max_events has to be above 0")
        reports = (_ph.Report * room)()
        while True:
            with self._locked(), _Use(self):
                count = _ph.library.ph_queue_next(self._queue, reports, room)
                events = [self._event(one) for one in reports[:count] if not one.has_ended]
                if self._past and count < room:
                    long_ago = time.monotonic_ns() - _ph.clock_offset() - 10 ** 9       # nothing is on its way from then
                    self._past = {offset: kept for offset, past in self._past.items() if (kept := [one for one in past if one[0] > long_ago])}
                if events:
                    return events
                self._check()
            self.wait_edge_events()

    def _event(self, report):
        event = report.event
        time_ns = _ph.library.ph_nanoseconds(event.time) + report.delay_ns
        # Those that held when it came
        settings = next((one for end, one in self._past.get(event.pin, ()) if time_ns < end), self._lines[event.pin].settings)
        time_ns += _ph.clock_offset()
        if settings.event_clock == _Clock.REALTIME:
            time_ns += time.time_ns() - time.monotonic_ns()
        kind = EdgeEvent.Type.RISING_EDGE if event.level ^ settings.active_low else EdgeEvent.Type.FALLING_EDGE
        return EdgeEvent(kind, time_ns, event.pin, report.number, report.pin_number)


def _is_chip(path):
    return re.fullmatch(r"/dev/gpiochip[04]", os.fspath(path)) is not None


def is_gpiochip_device(path):
    """Whether it is one of the two names, and the header's driver is there."""
    return _is_chip(path) and _ph.look()[0] == _ph.OK


class Chip:
    """The header. Close it when it is not used any more; its requests go on."""

    def __init__(self, path):
        self._is_open = False
        self._path = os.fspath(path)
        if not _is_chip(path):
            raise OSError(errno.ENODEV if os.path.exists(path) else errno.ENOENT, "This is no GPIO chip. The header is /dev/gpiochip0", self._path)
        result, _ = _ph.look()
        if result != _ph.OK:
            raise _ph.os_error(result)
        self._is_open = True

    def __enter__(self):
        self._check()
        return self

    def __exit__(self, *_):
        self.close()

    def __repr__(self):
        return f"Chip({self._path!r})" if self._is_open else "<Chip closed>"

    def _check(self):
        if not self._is_open:
            raise ChipClosedError("this chip was closed")

    def close(self):
        self._is_open = False

    @property
    def path(self):
        self._check()
        return self._path

    def get_info(self):
        self._check()
        return ChipInfo(os.path.basename(self._path), "pinctrl-rp1", _ph.PINS)

    def line_offset_from_id(self, id):
        """The number of a line that has this name, such as "GPIO17", or this number."""
        self._check()
        return _offset_of(id)

    def get_line_info(self, line):
        self._check()
        offset = _offset_of(line)
        result, pins = _ph.look()
        if result != _ph.OK:
            raise _ph.os_error(result)
        pin, request = pins[offset], _held.get(offset)
        is_used = pin.holder not in (_ph.FREE, _ph.LEFT)
        bias = {_ph.PULL_NONE: _Bias.DISABLED, _ph.PULL_UP: _Bias.PULL_UP, _ph.PULL_DOWN: _Bias.PULL_DOWN}.get(pin.pull, _Bias.UNKNOWN)
        is_ours = request is not None and pin.holder == _ph.APP and pin.process == os.getpid() == request._process and _ph.user(offset) == request._note
        made = request._lines[offset] if is_ours else None
        settings = made.settings if made else LineSettings()
        consumer = request._consumer if made else pin.name.decode(errors="replace") if is_used else ""
        is_output = made.is_output if made else pin.output
        return LineInfo(offset, _NAMES[offset], is_used, consumer, _Direction.OUTPUT if is_output else _Direction.INPUT, settings.active_low, bias, settings.drive,
                        settings.edge_detection, settings.event_clock, bool(made and made.debounce), made.debounce if made else 0)

    def request_lines(self, config, consumer=None, event_buffer_size=None, output_values=None):
        """Takes lines for this program: {17: LineSettings(...), ("GPIO22", 23): None}"""
        self._check()
        values = {_offset_of(one): _Value(value) for one, value in (output_values or {}).items()}
        lines = {key: _Line(key[1], settings or LineSettings(), values.pop(key[1], None)) for key, settings in _by_line(config).items()}
        if not lines:
            raise ValueError("there are no lines in the configuration")
        if values:
            raise ValueError(f"line {next(iter(values))} has an output value and is not requested")
        return LineRequest(os.path.basename(self._path), lines, consumer or os.path.basename(sys.argv[0] if sys.argv else "") or "python", event_buffer_size)

    def _cannot_tell(self, *_, **__):
        """Nobody tells of changes that others make to a line."""
        self._check()
        raise OSError(errno.EOPNOTSUPP, "The header's driver does not tell when a line changes hands. get_line_info() says how it is now")

    watch_line_info = unwatch_line_info = wait_info_event = read_info_event = fileno = _cannot_tell
    fd = property(_cannot_tell)


def request_lines(path, config, consumer=None, event_buffer_size=None, output_values=None):
    """The same as Chip.request_lines(), without a Chip."""
    with Chip(path) as chip:
        return chip.request_lines(config, consumer, event_buffer_size, output_values)
