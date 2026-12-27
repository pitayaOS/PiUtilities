# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

import array
import ctypes
import errno
import os
import sys
import threading
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lgpio
import simulation
from spidev import SpiDev

sim = simulation.library


class Record(ctypes.Structure):
    _fields_ = [("select", ctypes.c_int), ("mode", ctypes.c_int), ("speed", ctypes.c_uint32), ("flags", ctypes.c_uint32), ("length", ctypes.c_uint32), ("selections", ctypes.c_uint32)]


class Part(ctypes.Structure):
    _fields_ = [("length", ctypes.c_uint32), ("speed", ctypes.c_uint32), ("pause", ctypes.c_uint32), ("flags", ctypes.c_uint32)]


sim.sim_spi_last.argtypes, sim.sim_spi_last.restype = [ctypes.c_char_p, ctypes.c_size_t], Record
sim.sim_spi_last_part.argtypes, sim.sim_spi_last_part.restype = [ctypes.c_size_t], Part


class SpiDevTests(unittest.TestCase):
    def setUp(self):
        sim.sim_start()
        sim.sim_spi_loop(True, 0)
        self.spi = SpiDev(1, 0)
        self.addCleanup(self.spi.close)

    def last(self):
        """The last transfer, and its bytes"""
        buffer = ctypes.create_string_buffer(65536)
        record = sim.sim_spi_last(buffer, 65536)
        return record, buffer.raw[:record.length]

    def holders(self):
        return [simulation.piheader.look()[1][pin].holder for pin in range(16, 22)]

    def fails(self, number, function, *arguments):
        with self.assertRaises(OSError) as caught:
            function(*arguments)
        self.assertEqual(caught.exception.errno, number, caught.exception)
        return str(caught.exception)

    def test_transfers(self):
        spi = self.spi
        for function in (spi.xfer, spi.xfer2, spi.xfer3):
            for values in ([1, 2, 0x1ff], (1, 2, 255), b"\x01\x02\xff", array.array("H", [1, 2, 255])):
                self.assertEqual(function(values), [1, 2, 255])
        given = [1, 2, 3]
        spi.xfer2(given, 5000, 20, 8)
        part = sim.sim_spi_last_part(0)
        self.assertEqual((given, part.speed, part.pause), ([1, 2, 3], 5000, 20))
        self.assertEqual(spi.readbytes(3), [0, 0, 0])
        self.assertIsNone(spi.writebytes([9, 8]))
        self.assertEqual((self.last()[1], sim.sim_spi_last_part(0).flags), (b"\x09\x08", 2), "nothing is read")
        self.assertEqual((spi.xfer2([]), spi.readbytes(0)), ([], []))
        self.assertRaises(TypeError, spi.xfer2, [1.5])
        self.assertRaises(ValueError, spi.xfer2, bytes(65537))

    def test_long_ones(self):
        data = bytes(range(256)) * 600         # a small display's picture
        before = sim.sim_transfers()
        self.spi.max_speed_hz = 10000000
        self.spi.writebytes2(data)
        self.assertEqual((sim.sim_transfers() - before, self.last()[1]), (3, data[131072:]))
        self.spi.writebytes2(array.array("H", [0x1234, 0xabcd]))
        self.assertEqual(self.last()[1], b"\x34\x12\xcd\xab", "the memory as it is")
        self.spi.writebytes2([1, 2])
        self.assertEqual(self.last()[1], b"\x01\x02")
        self.assertEqual(self.spi.xfer3(data), list(data))
        # 10 seconds are the longest that a transfer may take.
        self.spi.max_speed_hz = 5000
        self.assertIn("10 seconds", self.fails(errno.EINVAL, self.spi.writebytes, bytes(20000)))
        self.spi.writebytes2(bytes(20000))
        self.assertEqual(self.spi.xfer3(bytes(100000), 1000000), [0] * 100000)

    def test_settings(self):
        spi = self.spi
        self.assertEqual((spi.mode, spi.max_speed_hz, spi.bits_per_word, spi.cshigh, spi.no_cs, spi.lsbfirst, spi.loop, spi.threewire, spi.read0), (0, 1000000, 8) + (False,) * 6)
        spi.mode, spi.max_speed_hz, spi.cshigh, spi.bits_per_word, spi.read0, spi.loop = 0b11, 7800000, True, 8, True, False
        spi.xfer([1])
        record = self.last()[0]
        self.assertEqual((record.select, record.mode, record.flags & 2), (0, 3, 2))
        self.assertTrue(7000000 < record.speed <= 7800000, record.speed)
        spi.lsbfirst = True
        self.assertEqual(spi.xfer([1, 0xf0]), [1, 0xf0])
        self.assertEqual(self.last()[1], b"\x80\x0f")
        for name, value in (("mode", 4), ("mode", -1), ("max_speed_hz", 0)):
            self.assertRaises(ValueError, setattr, spi, name, value)
        for name, value in (("bits_per_word", 16), ("loop", True), ("threewire", True)):
            self.fails(errno.EINVAL, setattr, spi, name, value)
        self.assertEqual((spi.mode, spi.max_speed_hz), (3, 7800000))

    def test_without_chip_select(self):
        bus = simulation.piheader.BUS
        self.assertEqual(self.holders(), [0, 0, bus, 0, bus, bus], "nobody has read yet")
        self.spi.xfer([1])
        self.assertEqual(self.holders(), [0, 0, bus, bus, bus, bus])
        self.spi.mode = 2
        self.spi.no_cs = True
        self.assertEqual(self.holders(), [0, 0, 0, bus, bus, bus], "GPIO18 is free")
        self.spi.xfer([1])
        self.assertEqual((self.last()[0].select, self.last()[0].mode, self.spi.no_cs), (255, 2, True))
        sim.sim_occupy(18, b"blink")
        self.assertIn("GPIO18 is in use by blink", self.fails(errno.EBUSY, setattr, self.spi, "no_cs", False))
        self.assertEqual((self.spi.no_cs, self.spi.xfer([7])), (True, [7]))
        sim.sim_occupy(18, None)
        self.spi.no_cs = False
        self.spi.xfer([1])
        self.assertEqual(self.last()[0].select, 0)

    def test_the_clock_rests_as_the_mode_wants(self):
        spi, clock = self.spi, lambda: simulation.piheader.look()[1][21].level
        self.assertEqual(clock(), 0)
        for mode in (3, 1, 2, 0, 3):
            spi.mode = mode
            self.assertEqual(clock(), mode >> 1, mode)
        # The new connection is there before the old one closes, so the clock stays.
        sim.sim_connect(21, 25)
        chip = lgpio.gpiochip_open(0)
        self.addCleanup(lgpio.gpiochip_close, chip)
        heard = []
        lgpio.gpio_claim_alert(chip, 25, lgpio.BOTH_EDGES)
        listening = lgpio.callback(chip, 25, lgpio.BOTH_EDGES, lambda *event: heard.append(event[2]))
        self.addCleanup(listening.cancel)
        for has_none in (True, False):
            spi.no_cs = has_none
            self.assertEqual(clock(), 1)
        spi.mode = 0
        time.sleep(0.1)
        self.assertEqual(heard, [0], "only the change of the mode")

    def test_without_the_flash(self):
        """As on most boards."""
        sim.sim_remove_flash()
        for device, pin in ((0, 8), (1, 7)):
            with SpiDev(0, device) as spi:
                self.assertEqual((spi.xfer([1, 2]), self.last()[0].select), ([1, 2], device))
                self.assertEqual([number for number, one in enumerate(simulation.piheader.look()[1]) if one.holder == simulation.piheader.BUS and number < 12], sorted((pin, 9, 10, 11)))
        sim.sim_occupy(10, b"blink")
        message = self.fails(errno.EBUSY, SpiDev, 0, 0)
        self.assertTrue("GPIO10 is in use by blink" in message and "SPI1" not in message, message)
        self.assertRaises(FileNotFoundError, SpiDev, 0, 2)

    def test_own_chip_select(self):
        """The script has claimed the pin before it opens the bus, and says no_cs only then or never."""
        self.spi.close()
        chip = lgpio.gpiochip_open(0)
        self.addCleanup(lgpio.gpiochip_close, chip)
        for _ in range(2):
            lgpio.gpio_claim_output(chip, 18, 1)
            self.spi.open(1, 0)
            self.assertEqual((self.spi.xfer([4]), self.last()[0].select, self.holders()[2]), ([4], 255, simulation.piheader.APP))
            self.spi.mode = 1
            self.spi.no_cs = True
            self.assertEqual((self.spi.xfer([5]), self.last()[0].select, self.last()[0].mode, self.holders()[2]), ([5], 255, 1, simulation.piheader.APP))
            self.spi.close()
        self.spi.open(1, 0)
        lgpio.gpio_free(chip, 18)
        self.assertEqual((self.spi.xfer([6]), self.last()[0].select), ([6], 0), "the pin is free again, so the bus takes it")
        self.assertEqual(self.holders()[2], simulation.piheader.BUS)

    def test_own_data_in(self):
        """A display only listens, so its maker uses that pin for something else, such as data or command."""
        app, bus = simulation.piheader.APP, simulation.piheader.BUS
        chip = lgpio.gpiochip_open(0)
        self.addCleanup(lgpio.gpiochip_close, chip)
        self.spi.writebytes([1])
        lgpio.gpio_claim_output(chip, 19, 1)
        self.spi.writebytes2([1, 2])
        self.assertEqual((self.last()[1], self.holders()), (b"\x01\x02", [0, 0, bus, app, bus, bus]))
        self.assertEqual((self.spi.xfer([5, 6]), self.last()[1]), ([0, 0], b"\x05\x06"), "sent, and nobody hears the answer")
        self.spi.open(1, 0)         # also when the pin is taken first
        self.spi.mode = 1
        self.spi.writebytes([3])
        self.assertEqual((self.last()[0].mode, self.last()[1]), (1, b"\x03"))
        lgpio.gpio_free(chip, 19)
        self.assertEqual((self.spi.xfer([7]), self.holders()[3]), ([7], bus))
        self.spi.close()
        self.spi.open(1, 0)
        sim.sim_occupy(19, b"blink")
        self.spi.writebytes([1])
        self.assertIn("GPIO19 is in use by blink", self.fails(errno.EBUSY, self.spi.xfer, [1]))
        self.spi.close()
        self.assertIn("GPIO19 is in use by blink", self.fails(errno.EBUSY, self.spi.open, 1, 0))

    def test_a_chip_select_is_open_once(self):
        """The driver has one device for each connection. Opening the same one again is no second one."""
        self.spi.mode, self.spi.max_speed_hz = 3, 500_000
        self.spi.open(1, 0)
        self.assertEqual((self.spi.xfer([7]), self.last()[0].mode), ([7], 3))
        other = SpiDev()
        self.addCleanup(other.close)
        self.assertIn("Chip select 0 of SPI1 is open already", self.fails(errno.EBUSY, other.open, 1, 0))
        other.open(1, 1)
        self.assertEqual((self.spi.xfer([8]), other.xfer([9])), ([8], [9]))
        self.spi.close()
        other.open(1, 0)
        self.assertEqual(other.xfer([10]), [10])

    def test_other_threads(self):
        """A bus that is exchanged under a transfer is no error, and a closed one says so."""
        errors, goes_on = [], True

        def write():
            while goes_on:
                try:
                    self.spi.writebytes2([1, 2, 3])
                except OSError as error:
                    errors.append(error)
                    if error.errno == errno.EBADF:
                        return
        threads = [threading.Thread(target=write, daemon=True) for _ in range(2)]
        for thread in threads:
            thread.start()
        end = time.monotonic() + 0.5
        while time.monotonic() < end:
            self.spi.no_cs = not self.spi.no_cs
            self.spi.open(1, 1)
        self.assertEqual(errors, [])
        self.spi.close()
        for thread in threads:
            thread.join(5)
        self.assertEqual([error.errno for error in errors], [errno.EBADF] * 2)

    def test_opening_and_closing(self):
        with SpiDev() as second:
            second.max_speed_hz = 2000000
            second.open_path("/dev/spidev1.1")
            second.xfer([1])
            self.assertEqual((self.last()[0].select, second.max_speed_hz), (1, 2000000))
            second.open(1, 2)
            second.xfer([1])
            self.assertEqual((self.last()[0].select, self.holders()[1]), (2, 0))
            self.spi.close()
            self.spi.close()
            self.assertEqual(self.spi.max_speed_hz, 1000000)
            self.fails(errno.EBADF, self.spi.xfer, [1])
        self.assertEqual(self.holders(), [0] * 6)
        third = SpiDev(1, 0)
        del third
        self.assertEqual(self.holders(), [0] * 6)

    def test_too_slow(self):
        for function in (lambda: setattr(self.spi, "max_speed_hz", 3000), lambda: self.spi.xfer2([1], 1000), lambda: setattr(SpiDev(), "max_speed_hz", 500)):
            self.assertIn("3052", self.fails(errno.EINVAL, function))
        self.spi.max_speed_hz = 3052
        self.assertEqual(self.spi.xfer2([7]), [7])
        self.assertIn("10 seconds", self.fails(errno.EINVAL, self.spi.xfer2, [0] * 5000))

    def test_errors(self):
        message = self.fails(errno.EBUSY, SpiDev, 0, 0)
        self.assertTrue("NVRAM flash" in message and "SPI1" in message, message)
        for bus, device in ((7, 0), (0, 2), (-1, 0), (1, 3), (1, -1)):
            self.assertRaises(FileNotFoundError, SpiDev, bus, device)
        for path in ("/dev/spidev1", "/dev/spi/by-path/x"):
            self.assertRaises(FileNotFoundError, SpiDev().open_path, path)
        self.assertRaises(TypeError, SpiDev, 1)
        self.spi.close()
        sim.sim_occupy(20, b"blink")
        self.assertIn("GPIO20 is in use by blink", self.fails(errno.EBUSY, SpiDev, 1, 0))
        sim.sim_occupy(20, None)
        sim.sim_occupy_by_bus(17, b"Serial0")
        self.assertIn("GPIO17 is in use by the serial port Serial0", self.fails(errno.EBUSY, SpiDev, 1, 1))
        sim.sim_refuse(True)
        self.assertRaises(PermissionError, SpiDev, 1, 0)


if __name__ == "__main__":
    unittest.main()
