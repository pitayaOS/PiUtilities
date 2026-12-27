# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""smbus2 for macOS on a Raspberry Pi 5: the calls of smbus2 (https://github.com/kplindegaard/smbus2, MIT), on PiHeader instead of Linux's /dev/i2c-1.

What differs:

- An error is an OSError with the number that Linux gives: 121 if no device answers. errno.EREMOTEIO is
  added, as macOS has no name for it.
- write_quick() reads a byte if the bus cannot send an address alone. PEC is not possible.
- i2c_rdwr() with messages to several addresses sends them one address after the other, with a stop in between. All messages of one
  call have 8192 bytes together at most, where Linux counts each one alone.
"""
from .smbus2 import I2cFunc, SMBus, i2c_msg

__version__ = "0.6.1"
__all__ = ["SMBus", "i2c_msg", "I2cFunc"]
