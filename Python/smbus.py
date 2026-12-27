# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""smbus for macOS on a Raspberry Pi 5, on our smbus2: the older module has the same calls, but read_i2c_block_data() reads 32 bytes if nobody says how many."""
import smbus2


class SMBus(smbus2.SMBus):
    def __init__(self, bus=-1):
        super().__init__(None if bus is None or bus == -1 else bus)

    def read_i2c_block_data(self, i2c_addr, register, length=32):
        return super().read_i2c_block_data(i2c_addr, register, length)
