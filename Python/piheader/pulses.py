# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""PWM and pulse input for Adafruit's Blinka, written from CircuitPython's documentation and with Blinka's sources (MIT) at hand."""
import collections
import contextlib
import ctypes
import errno
import itertools
import operator
import os
import sys
import threading
import time

import piheader as _ph

_numbers = itertools.count(1)


def _check(result, text=None):
    if result != _ph.OK:
        raise _ph.os_error(result, text)


class _Claim:
    """A pin that belongs to one object of this program."""

    def __init__(self, pin, what):
        self.number, self.note, self.mask = operator.index(getattr(pin, "id", pin)), f"{what} {next(_numbers)}", 0
        if not 0 <= self.number < _ph.PINS:
            raise ValueError(f"The header has no GPIO{self.number}.")
        with _ph.claiming:
            result, pins = _ph.look()
            _check(result)
            holder = pins[self.number]
            if holder.holder == _ph.APP and holder.process == os.getpid() or not _ph.take(self.number, self.note):
                raise ValueError(f"GPIO{self.number} is in use by this program.")
            result = _ph.library.ph_claim(1 << self.number)
            if result != _ph.OK:
                _ph.let_go(self.number, self.note)
                _check(result, _ph.holder_text(self.number))
            self.mask, self.generation = 1 << self.number, _ph.library.ph_generation()

    def check(self):
        if _ph.library.ph_generation() != self.generation:
            if _ph.look()[0] == _ph.FORKED:
                raise _ph.os_error(_ph.FORKED)
            raise OSError(errno.ENODEV, "The header's driver has ended, and what it did with it.")

    def release(self):
        with _ph.claiming:
            mask, self.mask = self.mask, 0
            if mask and _ph.user(self.number) == self.note:
                _ph.library.ph_release(mask)
            _ph.let_go(self.number, self.note)


class PWMEngine:
    """What adafruit_blinka_raspberry_pi_pwm's PWMOut wants of an engine"""

    def __init__(self, pin, frequency, duty_cycle):
        self.closed = True
        self._claim = _Claim(pin, "PWMOut")
        self.closed = False
        try:
            self.configure(frequency, duty_cycle)
        except BaseException:
            self.close()
            raise

    def configure(self, frequency, duty_cycle):
        self.check()
        cycle = round(10 ** 9 / frequency)
        result = _ph.library.ph_pwm(self._claim.number, cycle, cycle * duty_cycle // 65535, _ph.PWM_ANY)
        if result in (_ph.UNSUPPORTED, _ph.BAD_ARGUMENT):
            raise ValueError(f"GPIO{self._claim.number} cannot have PWM of {frequency} Hz: 1 to 10000 on most pins, "
                             "up to 1000000 on GPIO 12, 13, 18 and 19 where the hardware makes it.")
        _check(result)

    def check(self):
        self._claim.check()

    def close(self):
        if not self.closed:
            self.closed = True
            self._claim.release()


class PulseIn:
    """Lengths of pulses in microseconds, from the times that the driver took in the interrupt. If edges were lost, the next look at the pulses raises RuntimeError once:
    a length that nobody knows is never given. Several threads, and a signal's handler, may look at the same one."""
    _claim = _queue = None

    def __init__(self, pin, maxlen=2, idle_state=False):
        self._lock, self._is_fetching, self._process = threading.RLock(), False, os.getpid()
        maxlen = operator.index(maxlen)
        if not 1 <= maxlen <= _ph.REPORTS - 2:
            raise ValueError(f"maxlen is 1 to {_ph.REPORTS - 2}.")
        self._maxlen, self._idle = maxlen, 1 if idle_state else 0
        self._pulses, self._start, self._lost, self._paused = collections.deque(maxlen=maxlen), None, None, True
        self._is_unknown = False        # whether the newest pulse began at a time that nobody knows
        self._claim = _Claim(pin, "PulseIn")
        try:
            queue, self._room = ctypes.c_void_p(), max(maxlen + 2, 1024)
            _check(_ph.library.ph_queue_open(self._room, ctypes.byref(queue)))
            self._queue, self._reports = queue, (_ph.Report * self._room)()
            self._set_input()
            self.resume()
        except BaseException:
            self.deinit()
            raise

    def deinit(self):
        if self._claim is None and self._queue is None:
            return
        if self._process != os.getpid():
            self._end()                 # a copy made by fork(): a thread that is not here may have the lock
        else:
            with self._lock:
                self._end()

    def _end(self):
        claim, self._claim = self._claim, None
        if claim:
            claim.release()
        queue, self._queue = self._queue, None
        if queue:
            _ph.library.ph_queue_close(queue)

    def __del__(self):
        if not sys.is_finalizing():
            self.deinit()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.deinit()

    def _check(self):
        if self._claim is None:
            raise ValueError("This PulseIn has been deinitialized. Create a new one.")
        self._claim.check()

    @contextlib.contextmanager
    def _use(self):
        self._check()                   # first, as in a copy made by fork() a thread that is not here may have the lock
        with self._lock:
            self._check()               # again, as another thread may have ended it
            yield

    def _set_input(self):
        # An idle level that is high comes from a resistor. The chip's own helps where there is none.
        _check(_ph.library.ph_set_up(self._claim.mask, _ph.INPUT, _ph.PULL_UP if self._idle else _ph.PULL_AS_IS, 0))

    def _next(self):
        for report in self._reports[:_ph.library.ph_queue_next(self._queue, self._reports, self._room)]:
            if report.has_ended:
                raise OSError(errno.ENODEV, "The header's driver has ended.")
            yield _ph.library.ph_nanoseconds(report.event.time), report.event.level, report.event.flags

    def _watch(self):
        for _ in self._next():
            pass                    # from before
        _check(_ph.library.ph_queue_watch(self._queue, self._claim.mask, 3, 0))

    def _fetch(self):
        if self._is_fetching:
            return                      # a signal's handler looks, and this very thread is in the middle of it
        self._is_fetching = True
        try:
            self._sort()
        finally:
            self._is_fetching = False

    def _sort(self):
        for moment, level, flags in self._next():
            if flags & (_ph.EVENT_MERGED | _ph.EVENT_TOO_MANY | _ph.EVENT_FOUND | _ph.EVENT_AFTER_GAP):
                self._pulses.clear()
                self._lost, self._start = "The signal is too fast" if flags & _ph.EVENT_TOO_MANY else "Edges came faster than macOS could take them", moment
                self._is_unknown = bool(flags & (_ph.EVENT_MERGED | _ph.EVENT_TOO_MANY | _ph.EVENT_FOUND))
            elif self._start is not None:
                self._pulses.append(min(round((moment - self._start) / 1000), 65535))
                self._start = moment
                if len(self._pulses) == self._maxlen:
                    # So many have come since that the lost ones would be gone anyway. The first may have begun with the lost edge: then it takes one more.
                    if self._is_unknown:
                        self._is_unknown = False
                    else:
                        self._lost = None
            elif level != self._idle:
                self._start = moment

    def _look(self):
        with self._use():
            if not self._paused:
                self._fetch()
            lost = self._lost
            if lost:
                self.clear()
                raise RuntimeError(f"Pulses were lost: {lost}. Try again.")

    def pause(self):
        with self._use():
            if not self._paused:
                _check(_ph.library.ph_unwatch(self._claim.mask))
                self._fetch()
                self._paused = True

    def resume(self, trigger_duration=0):
        """The trigger is a pulse of so many microseconds that the pin sends first, away from the idle level. It may be longer, never shorter."""
        trigger_duration = operator.index(trigger_duration)
        if not 0 <= trigger_duration <= 65535:
            raise ValueError("trigger_duration is 0 to 65535 microseconds.")
        with self._use():
            self._resume(trigger_duration)

    def _resume(self, trigger_duration):
        if not self._paused:
            if not trigger_duration:
                return
            self.pause()
        self._start = None
        if trigger_duration:
            try:
                _check(_ph.library.ph_set_up(self._claim.mask, _ph.OUTPUT, _ph.PULL_AS_IS, 0 if self._idle else self._claim.mask))
                end = time.monotonic_ns() + trigger_duration * 1000
                # Before the pin is let go, as the answer may come some microseconds later. The edge back to idle begins no pulse.
                self._watch()
                while (left := end - time.monotonic_ns()) > 0:
                    time.sleep(left / 10 ** 9)
            finally:
                self._set_input()
        else:
            self._watch()
        self._paused = False

    def clear(self):
        with self._use():
            if not self._paused:
                self._fetch()
            self._start = self._lost = None         # the next pulse is a whole one, and not the rest of one that was cut, or of a stray one
            self._pulses.clear()

    def popleft(self):
        self._look()
        if not self._pulses:
            raise IndexError("pop from an empty PulseIn")
        return self._pulses.popleft()

    @property
    def maxlen(self):
        return self._maxlen

    @property
    def paused(self):
        return self._paused

    def __len__(self):
        self._look()
        return len(self._pulses)

    def __bool__(self):
        return len(self) > 0

    def __getitem__(self, index):
        self._look()
        return list(self._pulses)[index]
