# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

import errno
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import simulation
import smbus
import smbus2
from smbus2 import SMBus, i2c_msg

sim = simulation.library


class SMBusTests(unittest.TestCase):
    def setUp(self):
        sim.sim_start()
        sim.sim_i2c_add(0x50, 64)
        sim.sim_i2c_poke(0x50, 0x10, bytes([3, 0xaa, 0xbb, 0xcc]), 4)
        self.bus = SMBus(1)
        self.addCleanup(self.bus.close)

    def memory(self, place, count):
        return [sim.sim_i2c_peek(0x50, place + index) for index in range(count)]

    def fails(self, number, function, *arguments):
        with self.assertRaises(OSError) as caught:
            function(*arguments)
        self.assertEqual(caught.exception.errno, number, caught.exception)
        return caught.exception

    def test_registers(self):
        bus = self.bus
        self.assertEqual(bus.read_byte_data(0x50, 0x11), 0xaa)
        self.assertEqual(bus.read_word_data(0x50, 0x11), 0xbbaa)
        self.assertEqual(bus.read_i2c_block_data(0x50, 0x10, 4), [3, 0xaa, 0xbb, 0xcc])
        self.assertEqual(bus.read_block_data(0x50, 0x10), [0xaa, 0xbb, 0xcc])
        bus.write_byte_data(0x50, 0x20, 0x155)
        bus.write_word_data(0x50, 0x21, 0x1234)
        bus.write_i2c_block_data(0x50, 0x23, [7, -1])
        bus.write_block_data(0x50, 0x25, [97, 98], force=True)
        self.assertEqual(self.memory(0x20, 8), [0x55, 0x34, 0x12, 7, 255, 2, 97, 98], "too large a number is cut, as in the original")
        bus.write_byte(0x50, 0x20)
        self.assertEqual(bus.read_byte(0x50), 0x55)
        self.assertEqual(bus.process_call(0x50, 0x30, 0x0102), int.from_bytes(self.memory(0x32, 2), "little"))
        self.assertEqual(self.memory(0x30, 2), [2, 1])

    def test_other_whole_numbers(self):
        """numpy's have an __index__ too, but not all that a Python int has."""
        class Whole:
            def __init__(self, value): self.value = value
            def __index__(self): return self.value
        self.bus.write_word_data(Whole(0x50), Whole(0x20), Whole(-2))
        self.bus.write_byte_data(0x50, 0x22, Whole(-3))
        self.bus.write_i2c_block_data(0x50, 0x23, [Whole(-4), Whole(5)])
        self.assertEqual(self.memory(0x20, 5), [0xfe, 0xff, 0xfd, 0xfc, 5])
        self.assertEqual(self.bus.read_i2c_block_data(0x50, Whole(0x23), Whole(2)), [0xfc, 5])
        self.assertRaises(TypeError, self.bus.write_byte, 0x50, 1.5)

    def test_lengths(self):
        piheader = simulation.piheader
        for length in (-2, -60000, 8193):
            self.assertEqual(piheader.i2c_transfer(self.bus.fd, 0x50, [length]), (piheader.BAD_ARGUMENT, b""))
        self.bus.i2c_rdwr(i2c_msg.write(0x50, [0, 0]), i2c_msg.read(0x50, 8190))
        self.assertIn("8192 bytes together", str(self.fails(errno.EINVAL, self.bus.i2c_rdwr, i2c_msg.write(0x50, [0, 0]), i2c_msg.read(0x50, 8191))))

    def test_messages(self):
        register, answer = i2c_msg.write(0x50, [0x10]), i2c_msg.read(0x50, 4)
        self.bus.i2c_rdwr(register, answer)
        self.assertEqual((list(answer), bytes(answer), len(answer), answer.buf[0]), ([3, 0xaa, 0xbb, 0xcc], b"\x03\xaa\xbb\xcc", 4, b"\x03"))
        self.assertEqual((repr(i2c_msg.write(5, "a\xff")), str(i2c_msg.write(5, b"a\xffb"))), ("i2c_msg(5,0,b'a\\xff')", "ab"))
        sim.sim_i2c_add(0x51, 64)
        sim.sim_i2c_poke(0x51, 9, b"\x77", 1)
        other = i2c_msg.read(0x51, 1)
        before = sim.sim_transfers()
        self.bus.i2c_rdwr(register, answer, i2c_msg.write(0x51, [9]), other)
        self.assertEqual((list(answer)[0], list(other), sim.sim_transfers() - before), (3, [0x77], 2))
        self.fails(errno.EINVAL, self.bus.i2c_rdwr)
        self.fails(errno.EINVAL, self.bus.i2c_rdwr, *[i2c_msg.read(0x50, 1)] * 43)

    def test_errors(self):
        self.assertIn("0x23", str(self.fails(121, self.bus.read_byte, 0x23)))
        self.fails(errno.EREMOTEIO, self.bus.read_byte, 0x23)
        self.fails(errno.EINVAL, self.bus.read_byte, 0x80)
        self.fails(errno.EPROTO, self.bus.read_block_data, 0x50, 0x11)
        self.fails(errno.EINVAL, self.bus.read_i2c_block_data, 0x50, 0, 0)
        self.assertRaises(ValueError, self.bus.read_i2c_block_data, 0x50, 0, 33)
        self.assertRaises(ValueError, self.bus.write_i2c_block_data, 0x50, 0, [0] * 33)
        sim.sim_i2c_trouble(True, -1)
        with self.assertRaises(TimeoutError):
            self.bus.read_byte(0x50)
        self.assertRaises(FileNotFoundError, SMBus, 7)
        self.assertRaises(FileNotFoundError, SMBus, -1)
        self.assertRaises(FileNotFoundError, SMBus, "/dev/i2c-x")
        self.assertRaises(TypeError, SMBus, 1.0)
        self.bus.close()
        self.fails(errno.EBADF, self.bus.read_byte, 0x50)
        sim.sim_occupy(3, b"blink")
        self.assertIn("GPIO3 is in use by blink", str(self.fails(errno.EBUSY, SMBus, 1)))
        sim.sim_occupy(3, None)
        sim.sim_refuse(True)
        self.assertRaises(PermissionError, SMBus, 1)

    def test_quick(self):
        for is_possible in (False, True):
            sim.sim_i2c_allow_address_alone(is_possible)
            self.bus.write_quick(0x50)
            self.fails(121, self.bus.write_quick, 0x51)

    def test_opening_and_closing(self):
        holder = lambda: simulation.piheader.look()[1][2].holder
        with SMBus("/dev/i2c-1") as second:
            self.assertTrue(second.fd and second.funcs & smbus2.I2cFunc.I2C and second.funcs & smbus2.I2cFunc.SMBUS_QUICK)
            self.assertFalse(second.funcs & smbus2.I2cFunc.SMBUS_PEC)
            self.bus.close()
            self.assertEqual(holder(), simulation.piheader.BUS)
        self.assertEqual((second.fd, holder()), (None, 0))
        third = SMBus()
        self.assertIsNone(third.fd)
        third.open(1)
        del third
        self.assertEqual(holder(), 0, "nobody has it any more")
        with self.assertRaises(OSError):
            self.bus.pec = True
        self.assertEqual(self.bus.pec, 0)

    def test_smbus(self):
        bus = smbus.SMBus(1)
        self.assertEqual(bus.read_i2c_block_data(0x50, 0x10), self.memory(0x10, 32))
        self.assertEqual(bus.read_i2c_block_data(0x50, 0x10, 2), [3, 0xaa])
        bus.close()
        self.assertIsNone(smbus.SMBus().fd)


if __name__ == "__main__":
    unittest.main()
