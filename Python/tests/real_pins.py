# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""For gpiozero's own tests of real pins, on the simulated header, whose GPIO 22 and 27 are connected as they ask for. In the folder of its source:

    PYTHONPATH=<this folder> PIHEADER_LIBRARY=<a debug build's> python3 -m pytest -o addopts= -p real_pins tests/test_real_pins.py -k macos

Its other factories are Linux's. Its tests for SPI need SPI0, so the board is one without the flash.
"""
import gc
import time

import pytest

import simulation
import lgpio

# gpiozero takes a lock that is no RLock, and closes old objects when Python collects them: in the middle of it that waits for ever, on Linux too. Seen with 3.9.
gc.disable()
simulation.library.sim_connect(22, 27)
simulation.library.sim_remove_flash()
simulation.library.sim_spi_loop(True, 0)
_read = lgpio.gpio_read


def _slow_read(handle, gpio):
    """One of the tests reads 20,000 times and expects that this takes many cycles of 100 Hz. In memory it is too fast for that."""
    end = time.perf_counter_ns() + 5000
    while time.perf_counter_ns() < end:
        pass
    return _read(handle, gpio)


lgpio.gpio_read = _slow_read


@pytest.fixture
def no_default_factory():
    from gpiozero import Device
    saved, Device.pin_factory = Device.pin_factory, None
    yield
    Device.pin_factory = saved
