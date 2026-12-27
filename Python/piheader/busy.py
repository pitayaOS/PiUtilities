# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""What happens if macOS is too busy for a sensor's exact times: it is asked again, for ten seconds. Who wants to hear of each time says so:

    from piheader.busy import Busy, within
    with within(0):                 # or another number of seconds
        try:
            print(scales.read())
        except Busy:
            print("too late")

That goes for all that is read inside, also by the libraries of others, and the time of measuring counts too. Do not use yield inside.
"""
import contextlib
import contextvars
import errno
import time

import piheader as _ph

LIMIT = 10.0
_end = contextvars.ContextVar("end", default=None)         # each thread has its own, and each task of asyncio


class Late(OSError):
    """macOS was too busy for the exact times. The sensor has to begin anew."""

    def __init__(self):
        super().__init__(errno.EAGAIN, _ph.error_text(_ph.LATE))


class Failed(OSError, RuntimeError):
    """It did not work this time. CircuitPython's libraries raise RuntimeError then, and scripts wait for that one."""


class Busy(Failed):
    """It was too late each time, for as long as it was to be tried."""

    def __init__(self):
        super().__init__(errno.EIO, "macOS is too busy for the sensor's exact times. Try again when less is running.")


@contextlib.contextmanager
def within(seconds=None):
    """All that is read inside is tried again for so long together, and not longer than what is around it allows. Without a number that is what counts, or ten seconds if there is nothing."""
    before = _end.get()
    end = time.monotonic() + (LIMIT if seconds is None else seconds)
    if before is not None:
        end = before if seconds is None else min(before, end)
    # A generator and not a class: if Ctrl-C comes just before the block or after it, this one still puts the limit back when it is freed.
    _end.set(end)
    try:
        yield
    finally:
        _end.set(before)


def check():
    """Whether there is time for another try. Inside of within()"""
    if time.monotonic() >= _end.get():
        raise Busy() from None


def rest(seconds=0.001):
    check()
    time.sleep(seconds)


def repeat(action):
    """Calls it again if macOS was too busy. It has to begin with a reset."""
    pause = 0.001
    with within():
        while True:
            try:
                return action()
            except Late:
                rest(pause)
                pause = min(2 * pause, 0.05)            # it is not to keep macOS busy itself
