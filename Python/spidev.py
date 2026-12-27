# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""spidev for macOS on a Raspberry Pi 5: the calls of spidev (https://github.com/doceme/py-spidev), written from its README, on PiHeader instead of Linux's
/dev/spidev1.0.

What differs:

- Where macOS keeps its settings in a flash chip on SPI0, that bus is not free: use bus 1, on GPIO 16 to 21.
- The bus goes from 3052 Hz to 50 MHz. Slower is an error, and faster is 50 MHz. Without max_speed_hz it is 1 MHz. What is set before open() counts for the next one.
- 65536 bytes in one piece instead of 4096, but no transfer may take longer than 10 seconds. writebytes2() and xfer3() divide what is longer.
- A chip select can be open once at a time. On Linux several programs, or several SpiDev in one, can have it open together.
- bits_per_word is always 8. loop and threewire are not possible.
- The pin for data in is taken with the first transfer that reads. If the program itself uses it for something else, as displays do that only listen, zeros are read.
- If the program itself has the chip select's pin, it is the one that selects, also without no_cs = True.
"""
from piheader.spi import SpiDev

__version__ = "3.8"
__all__ = ["SpiDev"]
