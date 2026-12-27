# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""The simulated header of a debug build, for tests on any Mac. PIHEADER_LIBRARY names that library."""
import ctypes
import faulthandler
import os
import signal
import sys

# A crash prints where it was and ends the process with an error, as every test needs it. Without this macOS opens a window for it, as Homebrew's Python is an app.
_libc = ctypes.CDLL(None)
_libc.signal.argtypes, _libc.signal.restype = [ctypes.c_int, ctypes.c_void_p], ctypes.c_void_p
for _number in (signal.SIGSEGV, signal.SIGBUS, signal.SIGABRT, signal.SIGILL, signal.SIGTRAP, signal.SIGFPE):
    _libc.signal(_number, ctypes.cast(_libc._exit, ctypes.c_void_p))
faulthandler.enable()

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
# Where our packages are installed, Python has already started with their hooks. The tests are for those beside them.
sys.meta_path[:] = [finder for finder in sys.meta_path if type(finder).__module__ != "piheader_start"]
sys.modules.pop("piheader_start", None)
import piheader

library = piheader.library
library.sim_play.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_uint64), ctypes.POINTER(ctypes.c_int), ctypes.c_size_t]
library.sim_occupy.argtypes = library.sim_occupy_by_bus.argtypes = [ctypes.c_int, ctypes.c_char_p]
library.sim_i2c_poke.argtypes = [ctypes.c_int, ctypes.c_uint8, ctypes.c_char_p, ctypes.c_size_t]
library.sim_i2c_add.argtypes = [ctypes.c_int, ctypes.c_size_t]
library.sim_i2c_peek.argtypes, library.sim_i2c_peek.restype = [ctypes.c_int, ctypes.c_uint8], ctypes.c_uint8
library.sim_spi_loop.argtypes = [ctypes.c_bool, ctypes.c_uint32]
for name in ("sim_refuse", "sim_driver_away", "sim_pwm_away", "sim_i2c_allow_address_alone"):
    getattr(library, name).argtypes = [ctypes.c_bool]
library.sim_pwm.argtypes, library.sim_pwm.restype = [ctypes.c_int, ctypes.c_void_p], ctypes.c_bool


def play(pin, changes):
    """Level changes with a pause in microseconds before each: [(pause, level), …]"""
    count = len(changes)
    library.sim_play(pin, (ctypes.c_uint64 * count)(*(pause * 1000 for pause, _ in changes)), (ctypes.c_int * count)(*(level for _, level in changes)), count)


library.sim_start()
