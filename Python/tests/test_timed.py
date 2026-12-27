# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""1-Wire and the HX711: our own classes, and the libraries for them, unchanged, on sensors that are simulated after their data sheets."""
import asyncio
import errno
import importlib
import importlib.util
import os
import signal
import subprocess
import sys
import threading
import time
import unittest
import warnings

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import devices
import sensors
import simulation

sim, piheader = simulation.library, simulation.piheader

import piheader_start
piheader_start.begin()
sim.sim_start()
for name in [name for name in os.environ if name.startswith("BLINKA_")]:
    del os.environ[name]
os.environ["BLINKA_SKIP_DEPENDENCY_CHECK"] = "1"

from piheader import busy, scales, w1, wire


def holder(pin):
    return piheader.look()[1][pin].holder


CALL = sensors.ctypes.CFUNCTYPE(None)
sim.sim_at_call.argtypes = [sensors.ctypes.c_char_p, sensors.ctypes.c_uint32, sensors.ctypes.c_bool, CALL]


class TimedCase(unittest.TestCase):
    def setUp(self):
        sim.sim_start()
        w1._known.clear()
        devices.failures.clear()
        self.addCleanup(lambda: self.assertEqual(devices.failures, []))
        self.addCleanup(sim.sim_start)
        self.addCleanup(sensors.stop)

    def library(self, name):
        if importlib.util.find_spec(name.partition(".")[0]) is None:
            self.skipTest(f"{name} is not installed")
        return importlib.import_module(name)

    def assertForked(self, use):
        child = os.fork()
        if not child:
            code = 1
            try:
                signal.alarm(5)
                use()
            except OSError as error:
                code = 0 if "fork" in str(error) else 2
            finally:
                os._exit(code)
        self.assertEqual(os.waitpid(child, 0)[1], 0)

    def soon(self, seconds=0.2):
        """Its ten seconds are too long for a test."""
        limit, busy.LIMIT = busy.LIMIT, seconds
        self.addCleanup(setattr, busy, "LIMIT", limit)

    def assertBusy(self, error, number=errno.EIO):
        self.assertIsInstance(error.exception, busy.Busy)
        self.assertEqual(error.exception.errno, number)
        self.assertIn("busy", str(error.exception))


def at_line(number, use, action):
    """Uses something, and does the action before the line of scales.py that is the number-th to run, as a signal's handler may. False if there are not so many."""
    left = [number]

    def trace(frame, event, _):
        if frame.f_code.co_filename != scales.__file__:
            return None
        if event == "line":
            left[0] -= 1
            if not left[0]:
                action()
        return trace
    before = sys.gettrace()
    sys.settrace(trace)
    try:
        use()
    finally:
        sys.settrace(before)
    return left[0] <= 0


class InOtherThread:
    """Another thread has the lock for so long."""

    def __init__(self, lock):
        self.lock, self.has, self.ends = lock, threading.Event(), threading.Event()

    def __enter__(self):
        def hold():
            with self.lock:
                self.has.set()
                self.ends.wait()
        self.thread = threading.Thread(target=hold)
        self.thread.start()
        self.has.wait()

    def __exit__(self, *_):
        self.ends.set()
        self.thread.join()


class WireTests(TimedCase):
    def line(self, *found, pin=4):
        sensors.add_wire(pin, *found)
        line = wire.Line(pin)
        self.addCleanup(line.deinit)
        return line

    def test_checksum(self):
        # The sheet's own example of an address, in the maker's note on the checksum
        self.assertEqual(wire.crc(bytes.fromhex("02 1c b8 01 00 00 00 a2")), 0)
        self.assertNotEqual(wire.crc(bytes.fromhex("02 1c b8 01 00 00 01 a2")), 0)

    def test_nobody(self):
        line = self.line()
        self.assertFalse(line.answers())
        self.assertEqual(line.search(), [])
        with self.assertRaises(wire.Nobody) as error:
            line.scratchpad(None)
        self.assertEqual(error.exception.errno, errno.ENODEV)

    def test_finds_all_of_them(self):
        # Numbers that part at the first bit, at the last and in between
        numbers = [0, 1, 2, 3, 0x800000000000, 0x800000000001, 0xFFFFFFFFFFFF, 0x0000A5000000, 0x5A5A5A5A5A5A]
        found = [sensors.DS18B20(number) for number in numbers] + [sensors.DS18B20(7, kind=0x10), sensors.DS18B20(7, kind=0x22)]
        line = self.line(*found)
        self.assertEqual(sorted(line.search()), sorted(sensor.address for sensor in found))
        self.assertEqual(len(line.search()), len(found), "each once")

    def test_noise_during_a_search(self):
        sensor = sensors.DS18B20(0x123456)
        line = self.line(sensor)
        sensor.noise = 3
        self.assertEqual(line.search(), [sensor.address])
        self.assertEqual(sensor.noise, 0)
        sensor.noise = 10 ** 6
        with self.assertRaisesRegex(OSError, "disturbed"):
            line.search()

    def test_pulled_out_during_a_search(self):
        sensor = sensors.DS18B20()
        line = self.line(sensor)
        sensor.leaves_at = 30
        self.assertEqual(line.search(), [])
        other = sensors.DS18B20(2)
        line.deinit()
        sensor.is_there = True
        self.assertEqual(self.line(sensor, other).search(), [other.address])

    def test_pulled_out_while_another_stays(self):
        gone, stays = sensors.DS18B20(1), sensors.DS18B20(2)
        line = self.line(gone, stays)
        gone.is_there = False
        with self.assertRaises(wire.Nobody):
            line.scratchpad(gone.address)
        self.assertEqual(wire.crc(line.scratchpad(stays.address)), 0)

    def test_late_while_it_measures(self):
        line = self.line(sensors.DS18B20(degrees=30, takes=0.05))
        sim.sim_timed_trouble(sensors.LATE, 18, 3, True)        # after 1 reset, 16 bits, and the first look
        start = time.monotonic()
        self.assertTrue(line.convert(None))
        self.assertGreaterEqual(time.monotonic() - start, 0.05)
        self.assertEqual(line.scratchpad(None)[:2], (30 * 16).to_bytes(2, "little"))

    def test_an_old_value_is_not_a_new_one(self):
        """Nothing protects the command to measure. Who has not got it has its old value, with a right checksum."""
        sensor = sensors.DS18B20(degrees=20)
        line = self.line(sensor)
        self.assertTrue(line.convert(None))
        sensor.degrees, sensor.deaf = 60, 3
        self.assertTrue(line.convert(None))
        self.assertEqual(line.scratchpad(None)[:2], (60 * 16).to_bytes(2, "little"))
        sensor.deaf = 10 ** 6
        with self.assertRaisesRegex(OSError, "does not begin"):
            line.convert(None)
        # Nobody knows whether it has begun if macOS was too late each time that it looked.
        sensor.degrees, sensor.deaf = 40, 1
        sim.sim_timed_trouble(sensors.LATE, 17, 10, True)
        self.assertTrue(line.convert(None))
        self.assertEqual(line.scratchpad(None)[:2], (40 * 16).to_bytes(2, "little"))

    def test_each_task_has_its_own_limit(self):
        async def poll(seconds, rests):
            with busy.within(seconds):
                await asyncio.sleep(rests)

        async def both():
            await asyncio.gather(poll(0.01, 0.05), poll(0.02, 0.1))
            return busy._end.get()
        self.assertIsNone(asyncio.run(both()))
        self.assertIsNone(busy._end.get())

    def test_a_copy_of_the_program(self):
        """A thread that is not in the copy had the lock."""
        line = self.line(sensors.DS18B20())
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            with InOtherThread(line._lock):
                for use in (line.search, lambda: line.convert(None), lambda: line.scratchpad(None)):
                    self.assertForked(use)

    def test_nothing_but_zeros(self):
        """They have a right checksum, and would be 0 degrees."""
        line = self.line(sensors.DS18B20(degrees=20))
        ask, line.ask = line.ask, lambda address, command, count=0: bytes(count) if command[0] == wire.READ else ask(address, command, count)
        with self.assertRaisesRegex(OSError, "zeros"):
            line.scratchpad(None)

    def test_nobody_measures(self):
        with self.assertRaises(wire.Nobody):
            self.line().convert(None)

    def test_measures(self):
        for degrees in (23.0625, 0, -0.0625, -10.125, -55, 125, 85):
            sensor = sensors.DS18B20(degrees=degrees)
            line = self.line(sensor)
            address, = line.search()
            line.check_power(address)
            self.assertTrue(line.convert(address))
            data = line.scratchpad(address)
            self.assertEqual(int.from_bytes(data[:2], "little", signed=True) / 16, degrees)
            line.deinit()

    def test_only_the_one_that_is_meant(self):
        one, two = sensors.DS18B20(1, 10), sensors.DS18B20(2, 20)
        line = self.line(one, two)
        self.assertTrue(line.convert(two.address))
        self.assertEqual((one.conversions, two.conversions), (0, 1))
        self.assertEqual(line.scratchpad(two.address)[:2], (20 * 16).to_bytes(2, "little"))

    def test_too_slow_to_measure(self):
        line = self.line(sensors.DS18B20(takes=5))
        start = time.monotonic()
        self.assertFalse(line.convert(None, limit=0.05))
        self.assertLess(time.monotonic() - start, 1)

    def test_late_anywhere(self):
        """At each single place of a measurement macOS may be late, whether the sensor has got that bit or not. The result is right all the same."""
        sensor = sensors.DS18B20(5, 21.5, takes=0.002)
        line = self.line(sensor)

        def all_of_it():
            address, = line.search()
            self.assertTrue(line.convert(address))
            return line.scratchpad(address)
        before = sim.sim_timed_pieces()
        right = all_of_it()
        count = sim.sim_timed_pieces() - before
        self.assertGreater(count, 64 * 3)
        for arrives in (False, True):
            for place in range(count):
                sim.sim_timed_trouble(sensors.LATE, place, 1, arrives)
                self.assertEqual(all_of_it(), right, (place, arrives))

    def test_always_late(self):
        self.soon()
        line = self.line(sensors.DS18B20())
        sim.sim_timed_trouble(sensors.LATE, 0, 10 ** 6, True)
        with self.assertRaises(OSError) as error:
            line.search()
        self.assertBusy(error)

    def test_how_long_it_tries(self):
        line = self.line(sensors.DS18B20())
        self.assertEqual(busy.LIMIT, 10, "as the documents say")
        sim.sim_timed_trouble(sensors.LATE, 0, 10 ** 6, True)
        limit = busy.LIMIT
        self.soon(0.1)
        for outer, inner, expected in ((0, 5, 0), (0.3, 5, 0.3), (5, 0.3, 0.3), (0.3, None, 0.3), (None, None, 0.1), (None, 5, 0.1)):
            for use in (line.search, lambda: line.convert(None), lambda: line.ask(None, bytes([wire.READ]), 9)):
                start = time.monotonic()
                with self.assertRaises(busy.Busy), busy.within(outer), busy.within(inner):
                    use()
                took = time.monotonic() - start
                self.assertTrue(expected <= took < expected + 0.25, (outer, inner, took))
        busy.LIMIT = limit
        sim.sim_timed_trouble(sensors.LATE, 0, 40, True)
        self.assertEqual(len(line.search()), 1, "many in a row are no error as long as there is time")
        sim.sim_timed_trouble(sensors.LATE, 0, 1, True)
        with busy.within(0):
            self.assertRaises(busy.Busy, line.search)
        self.assertEqual(len(line.search()), 1, "nothing is left of the limit")

    def test_a_short(self):
        line = self.line(sensors.DS18B20())
        sim.sim_drive(4, 0)
        with self.assertRaises(OSError) as error:
            line.search()
        self.assertIn("resistor", str(error.exception))

    def test_a_wrong_checksum_is_asked_again(self):
        sensor = sensors.DS18B20()
        line = self.line(sensor)
        sensor.spoil = 3
        self.assertEqual(wire.crc(line.scratchpad(sensor.address)), 0)
        sensor.spoil = 100
        self.assertNotEqual(wire.crc(line.scratchpad(sensor.address)), 0)

    def test_without_its_third_wire(self):
        line = self.line(sensors.DS18B20(has_power=False))
        with self.assertRaises(RuntimeError) as error:
            line.check_power(None)
        self.assertIn("third wire", str(error.exception))

    def test_the_pin(self):
        line = self.line()
        self.assertEqual(holder(4), piheader.APP)
        self.assertEqual(piheader.look()[1][4].pull, piheader.PULL_UP)
        with self.assertRaises(ValueError):
            wire.Line(4)
        line.deinit()
        line.deinit()
        self.assertEqual(holder(4), piheader.FREE)
        with self.assertRaises(ValueError):
            line.answers()
        sim.sim_occupy(4, b"other")
        with self.assertRaises(OSError) as error:
            wire.Line(4)
        self.assertEqual(error.exception.errno, errno.EBUSY)
        self.assertIn("other", str(error.exception))

    def test_an_older_driver(self):
        line = self.line()
        sim.sim_timed_away(True)
        with self.assertRaises(OSError) as error:
            line.answers()
        self.assertEqual(error.exception.errno, errno.EOPNOTSUPP)
        self.assertIn("1.5.0", str(error.exception))

    def test_the_driver_ends(self):
        line = self.line()
        sim.sim_restart_driver()
        for _ in range(2):
            with self.assertRaises(OSError):
                line.answers()
        line.deinit()
        self.line().answers()


class W1ThermSensorTests(TimedCase):
    def setUp(self):
        super().setUp()
        self.module = self.library("w1thermsensor")

    def test_reads(self):
        sensor = sensors.add_wire(4, sensors.DS18B20(0x588806A, 23.0625))
        found = self.module.W1ThermSensor()
        self.assertEqual((found.id, found.type), ("00000588806a", self.module.Sensor.DS18B20))
        self.assertEqual(found.get_temperature(), 23.0625)
        self.assertAlmostEqual(found.get_temperature(self.module.Unit.DEGREES_F), 73.5125)
        sensor.degrees = -10.125
        self.assertEqual(found.get_temperature(), -10.125)
        self.assertEqual(holder(4), piheader.FREE, "for other programs, between two readings")

    def test_the_two_lines(self):
        """As in w1thermsensor's readme and everywhere: the bytes, their checksum, and thousandths of a degree"""
        sensors.add_wire(4, sensors.DS18B20(1, 23.125))
        first, second = w1.read("28-000000000001").splitlines()
        self.assertRegex(first, r"^72 01 4b 46 7f ff 0c 10 (..) : crc=\1 YES$")
        self.assertRegex(second, r"^72 01 4b 46 7f ff 0c 10 .. t=23125$")

    def test_several(self):
        found = [sensors.DS18B20(1, 10), sensors.DS18B20(2, 20), sensors.DS18B20(3, 30, kind=0x22)]
        sensors.add_wire(4, *found)
        read = {sensor.id: sensor.get_temperature() for sensor in self.module.W1ThermSensor.get_available_sensors()}
        self.assertEqual(read, {"000000000001": 10, "000000000002": 20, "000000000003": 30})
        only = self.module.W1ThermSensor.get_available_sensors([self.module.Sensor.DS1822])
        self.assertEqual([sensor.id for sensor in only], ["000000000003"])
        self.assertEqual(self.module.W1ThermSensor(self.module.Sensor.DS18B20, "000000000002").get_temperature(), 20)

    def test_nobody(self):
        sensors.add_wire(4)
        with self.assertRaises(self.module.NoSensorFoundError):
            self.module.W1ThermSensor(self.module.Sensor.DS18B20, "000000000009")

    def test_unplugged_and_back(self):
        sensor = sensors.add_wire(4, sensors.DS18B20(1, 10))
        found = self.module.W1ThermSensor()
        sensor.is_there = False
        with self.assertRaises(self.module.NoSensorFoundError):
            found.get_temperature()
        self.assertFalse(found.exists())
        sensor.is_there = True
        self.assertEqual(found.get_temperature(), 10)

    def test_one_of_two_is_unplugged(self):
        one, two = sensors.DS18B20(1, 10), sensors.DS18B20(2, 20)
        sensors.add_wire(4, one, two)
        found = {sensor.id: sensor for sensor in self.module.W1ThermSensor.get_available_sensors()}
        two.is_there = False
        self.assertEqual(len(self.module.W1ThermSensor.get_available_sensors()), 1)
        self.assertEqual([found[name].exists() for name in sorted(found)], [True, False])

    def test_without_its_third_wire(self):
        sensors.add_wire(4, sensors.DS18B20(1, has_power=False))
        with self.assertRaisesRegex(RuntimeError, "third wire"):
            self.module.W1ThermSensor().get_temperature()

    def test_noise_is_not_a_temperature(self):
        sensor = sensors.add_wire(4, sensors.DS18B20(1, 10))
        found = self.module.W1ThermSensor()
        sensor.spoil = 10 ** 6
        with self.assertRaises(self.module.SensorNotReadyError):
            found.get_temperature()

    def test_resolution(self):
        sensor = sensors.add_wire(4, sensors.DS18B20(1, 10.0625))
        found = self.module.W1ThermSensor()
        self.assertEqual(found.get_resolution(), 12)
        self.assertTrue(found.set_resolution(9))
        self.assertEqual((sensor.resolution, sensor.limits, sensor.stored), (9, [75, 70], None))
        self.assertEqual((found.get_resolution(), found.get_temperature()), (9, 10))
        self.assertTrue(found.set_resolution(11, persist=True))
        self.assertEqual((sensor.stored, found.get_resolution()), ([75, 70, 11], 11))
        sensor.stores = False
        with self.assertRaisesRegex(self.module.W1ThermSensorError, "did not store"):
            found.set_resolution(10, persist=True)
        sensor.stores = True
        with self.assertRaises(ValueError):
            found.set_resolution(13)
        sensor.obeys = False
        with self.assertRaises(self.module.W1ThermSensorError):
            found.set_resolution(9)

    def test_ds18s20(self):
        address = sensors.DS18B20(1, kind=0x10).address
        for value, remain, expected in ((0x32, 0x0C, 25000), (0x32, 0x04, 25500), (0xFFCE, 0x10, -25250)):
            data = value.to_bytes(2, "little") + bytes([75, 70, 0xFF, 0xFF, remain, 0x10])
            self.assertEqual(w1.millidegrees(address, data), expected)

    def test_bits_that_mean_nothing(self):
        address = sensors.DS18B20(1).address
        for resolution, expected in ((12, 25437), (11, 25375), (10, 25250), (9, 25000)):
            for value, sign in ((0x0197, 1), (-0x0197 & 0xFFFF, -1)):
                said = w1.millidegrees(address, value.to_bytes(2, "little") + bytes([75, 70, resolution - 9 << 5 | 0x1F, 0xFF, 0x0C, 0x10]))
                self.assertEqual(said, expected if sign > 0 else {12: -25438, 11: -25500, 10: -25500, 9: -25500}[resolution])

    def test_another_pin(self):
        sensors.add_wire(17, sensors.DS18B20(1, 10))
        os.environ["PIHEADER_W1_PIN"] = "17"
        self.addCleanup(os.environ.pop, "PIHEADER_W1_PIN")
        self.assertEqual(self.module.W1ThermSensor().get_temperature(), 10)
        for wrong in ("28", "-1", "GPIO4", ""):
            os.environ["PIHEADER_W1_PIN"] = wrong
            with self.assertRaises(ValueError):
                w1.search()

    def test_waits_for_another_program(self):
        sensors.add_wire(4, sensors.DS18B20(1, 10))
        sim.sim_occupy(4, b"other")
        threading.Timer(0.1, sim.sim_occupy, [4, None]).start()
        self.assertEqual(self.module.W1ThermSensor().get_temperature(), 10)

    def test_programs_take_turns(self):
        """Another one that reads without a pause looks for the free line every 5 ms. It gets a chance after each reading of ours."""
        sensors.add_wire(4, sensors.DS18B20(1, 10))
        found = self.module.W1ThermSensor()
        free, ends = [], threading.Event()

        def look():
            while not ends.is_set():
                free.append(holder(4) == piheader.FREE)
                time.sleep(0.005)
        thread = threading.Thread(target=look)
        thread.start()
        for _ in range(10):
            found.get_temperature()
        ends.set()
        thread.join()
        gaps = sum(now and not before for before, now in zip(free, free[1:]))
        self.assertGreaterEqual(gaps, 8, "some may fall between two looks on a busy Mac")

    def test_trouble_is_an_error_of_the_library(self):
        """Scripts wait for its own errors, and ours say what is the matter."""
        sensors.add_wire(4, sensors.DS18B20(1, 10))
        found = self.module.W1ThermSensor()
        self.soon()
        patience, w1._PATIENCE = w1._PATIENCE, 0.05
        self.addCleanup(setattr, w1, "_PATIENCE", patience)

        def short():
            sim.sim_drive(4, 0)

        def late():
            sim.sim_timed_trouble(sensors.LATE, 0, 10 ** 6, True)

        def taken():
            sim.sim_occupy(4, b"other")
        for begins, ends, text in ((short, lambda: sim.sim_drive(4, -1), "resistor"), (late, lambda: sim.sim_timed_trouble(0, 0, 0, True), "busy"),
                                   (taken, lambda: sim.sim_occupy(4, None), "other")):
            begins()
            with self.assertRaisesRegex(self.module.NoSensorFoundError, text):
                self.module.W1ThermSensor()
            with self.assertRaisesRegex(self.module.SensorNotReadyError, text):
                found.get_temperature()
            ends()
            self.assertEqual(found.get_temperature(), 10)

    def test_the_asynchronous_one(self):
        import asyncio
        import types
        sensors.add_wire(4, sensors.DS18B20(1, 10))
        if importlib.util.find_spec("aiofiles") is None:        # it only looks whether that is there
            sys.modules["aiofiles"] = types.ModuleType("aiofiles")
            self.addCleanup(sys.modules.pop, "aiofiles")
        self.assertEqual(asyncio.run(self.module.AsyncW1ThermSensor().get_temperature()), 10)


class AdafruitWireTests(TimedCase):
    def setUp(self):
        super().setUp()
        self.library("adafruit_blinka")
        self.board, self.bus = self.library("board"), self.library("adafruit_onewire.bus")
        self.module = self.library("adafruit_ds18x20")

    def open(self, *found):
        sensors.add_wire(4, *found)
        bus = self.bus.OneWireBus(self.board.D4)
        self.addCleanup(bus._ow.deinit)
        return bus

    def test_as_in_its_example(self):
        sensor = sensors.DS18B20(0x1234, -10.125)
        bus = self.open(sensor)
        address, = bus.scan()
        self.assertEqual(bytes(address.rom), sensor.address)
        found = self.module.DS18X20(bus, address)
        self.assertEqual(found.temperature, -10.125)
        found.resolution = 9
        self.assertEqual((found.resolution, sensor.resolution), (9, 9))
        self.assertEqual(found.start_temperature_read(), 0.09375)
        time.sleep(0.03)
        self.assertEqual(found.read_temperature(), -10.5)

    def test_several(self):
        found = [sensors.DS18B20(number, number) for number in (1, 2, 3, 0x800000000000 - 1)]
        found[3].degrees = 40
        bus = self.open(*found)
        self.assertEqual(sorted(self.module.DS18X20(bus, address).temperature for address in bus.scan()), [1, 2, 3, 40])

    def test_nobody(self):
        bus = self.open()
        self.assertFalse(bus.reset())
        with self.assertRaises(self.bus.OneWireError):
            bus.reset(required=True)
        self.assertEqual(bus.scan(), [])

    def test_late_anywhere(self):
        sensor = sensors.DS18B20(5, 21.5, takes=0.002)
        bus = self.open(sensor)

        def all_of_it():
            address, = bus.scan()
            return self.module.DS18X20(bus, address).temperature
        before = sim.sim_timed_pieces()
        self.assertEqual(all_of_it(), 21.5)
        count = sim.sim_timed_pieces() - before
        for place in range(count):
            sim.sim_timed_trouble(sensors.LATE, place, 1, place % 2 == 0)
            self.assertEqual(all_of_it(), 21.5, place)

    def test_too_slow_and_without_power(self):
        bus = self.open(sensors.DS18B20(1, takes=5))
        with self.assertRaisesRegex(RuntimeError, "Timeout"):
            self.module.DS18X20(bus, bus.scan()[0]).temperature
        bus._ow.deinit()
        bus = self.open(sensors.DS18B20(1, has_power=False))
        with self.assertRaisesRegex(RuntimeError, "third wire"):
            self.module.DS18X20(bus, bus.scan()[0]).temperature
        with self.assertRaisesRegex(RuntimeError, "third wire"):
            self.module.DS18X20(bus, bus.scan()[0]).start_temperature_read()

    def test_nothing_but_zeros(self):
        bus = self.open(sensors.DS18B20(1, 20))
        found = self.module.DS18X20(bus, bus.scan()[0])
        self.assertEqual(found.temperature, 20)
        bus.readinto = lambda buffer, **_: buffer.__setitem__(slice(None), bytes(len(buffer)))
        with self.assertRaisesRegex(RuntimeError, "zeros"):
            found.read_temperature()

    def test_a_late_resolution(self):
        bus = self.open(sensors.DS18B20(1, 20))
        found = self.module.DS18X20(bus, bus.scan()[0])
        for after in range(0, 40, 3):
            sim.sim_timed_trouble(sensors.LATE, after, 1, True)
            found.resolution = bits = 9 + after % 4
            sim.sim_timed_trouble(0, 0, 0, True)
            self.assertEqual(found.resolution, bits)

    def test_scripts_wait_for_runtime_errors(self):
        sensor = sensors.DS18B20(1, 10)
        bus = self.open(sensor)
        found = self.module.DS18X20(bus, bus.scan()[0])
        self.assertEqual(found.temperature, 10)
        sensor.is_there = False
        for use in (lambda: found.temperature, found.start_temperature_read, found.read_temperature, lambda: found.resolution):
            self.assertRaises(RuntimeError, use)
        sensor.is_there, sensor.degrees, sensor.deaf = True, 60, 2
        self.assertEqual(found.temperature, 60)
        self.soon()
        sim.sim_timed_trouble(sensors.LATE, 0, 10 ** 6, True)
        start = time.monotonic()
        self.assertRaises(RuntimeError, lambda: found.temperature)
        self.assertLess(time.monotonic() - start, 0.39, "once for all that belongs to a temperature")

    def test_bit_by_bit(self):
        """What CircuitPython documents for onewireio"""
        import onewireio
        sensors.add_wire(17, sensors.DS18B20())
        with onewireio.OneWire(self.board.D17) as line:
            self.assertIs(line.reset(), False)
            for place in range(8):
                line.write_bit(0xCC >> place & 1)
            for place in range(8):
                line.write_bit(0xB4 >> place & 1)
            self.assertIs(line.read_bit(), True)
        self.assertEqual(holder(17), piheader.FREE)
        with self.assertRaises(ValueError):
            line.reset()


class ScalesTests(TimedCase):
    def open(self, gain=128, **values):
        self.chip = sensors.HX711(5, 6, **values)
        opened = scales.HX711(5, 6, gain)
        self.addCleanup(opened.close)
        return opened

    def test_reads(self):
        found = self.open(a128=[1, 2, -3, 8388606, -8388607, 77])
        self.assertEqual([found.read() for _ in range(6)], [1, 2, -3, 8388606, -8388607, 77])
        self.assertEqual(self.chip.restarts, 1, "only for the first one")

    def test_each_gain(self):
        for gain, name, value in ((128, "a128", 128), (64, "a64", 64), (32, "b32", 32)):
            sensors.stop()
            found = self.open(gain, a128=[128], a64=[64], b32=[32])
            self.assertEqual([found.read(), found.read()], [value, value])
            found.close()
        with self.assertRaises(ValueError):
            scales.HX711(5, 6, 100)

    def test_weighs(self):
        found = self.open(a128=[1000] * 6 + [5000, 9000, 5000, 5000])
        found.zero()
        found.unit = 400
        self.assertEqual(found.weight(5), 10, "the middle one, and not the 9000")

    def test_an_old_value_does_not_count(self):
        found = self.open(a128=[1, 2, 3, 4])
        self.assertEqual(found.read(), 1)
        time.sleep(0.05)
        self.assertEqual(found.read(), 4, "the 2 has waited, nobody knows for how long, and may have chosen another gain for the 3")

    def test_late_anywhere(self):
        """The chip then stands in the middle of its word. It is switched off and on, and has its gain again."""
        found = self.open(64, a128=[128], a64=[-64])
        self.assertEqual(found.read(), -64)
        for arrives in (False, True):
            for place in (0, 1, 12, 23, 24, 25, 26):
                sim.sim_timed_trouble(sensors.LATE, place, 1, arrives)
                self.assertEqual(found.read(), -64, (place, arrives))
        self.assertIn(self.chip.restarts - 15, range(4), "one when it began and one for each place, and perhaps a few more on a busy Mac, which really is late then")

    def test_a_new_value_in_the_middle(self):
        """It took longer than from one value to the next, so nobody knows of which one the bits are. Before the first pulse that is no better."""
        found = self.open(a128=[1000])
        self.assertEqual(found.read(), 1000)
        chip = self.chip

        def pause():
            time.sleep(0.015)
            chip.values[25].insert(0, 1000 ^ 0xFFF)     # what the bits would be of
        action = CALL(pause)
        sim.sim_at_call(b"RP1GPIO", 12, False, action)
        self.assertEqual(found.read(), 1000)
        self.assertEqual(len(chip.values[25]), 1, "the wrong one was read and thrown away")
        self.assertEqual(found.read(), 1000)
        self.chip.slow = 1
        self.assertEqual(found.read(), 1000)
        self.assertEqual(self.chip.slow, 0)

    def test_an_old_value_is_overtaken(self):
        """It waited, nobody knows for how long, and the next one comes in the middle of it. Then the chip's gain is not known either."""
        for gain, values, value in ((128, {"a128": [1000], "a64": [500]}, 1000), (64, {"a128": [1000], "a64": [500]}, 500), (64, {"a128": [1000], "a64": [500 ^ 0xFFFFFF]}, ~500),
                                    (32, {"a128": [1000], "b32": [30]}, 30)):
            sensors.stop()
            found = self.open(gain, **values)
            for _ in range(3):
                self.assertEqual(found.read(), value)
                time.sleep(0.03)
                self.chip.slow = 1
                self.assertEqual([found.read(), found.read()], [value, value], gain)
                self.assertEqual(self.chip.slow, 0)
            found.close()

    def test_a_new_value_is_overtaken(self):
        """As above, but it did not wait. The one after it would be of channel A with a gain of 128. The
        zeros at the end are ones in the new value, as the first check would find a zero."""
        for gain, value in ((64, 0x1F0), (32, 0x20)):
            sensors.stop()
            found = self.open(gain, a128=[1000], a64=[0x1F0], b32=[0x20])
            for _ in range(3):
                self.assertEqual(found.read(), value)
                self.chip.slow = 1
                self.assertEqual([found.read(), found.read()], [value, value], gain)
            found.close()

    def test_data_and_clock_are_joined(self):
        """The data pin is low whenever somebody looks."""
        joined = sensors._CLOCK(lambda _, level, lasted: sim.sim_drive(5, level))
        sim.sim_clock_device(6, joined, None)
        self.addCleanup(sim.sim_clock_device, 6, sensors._CLOCK(), None)
        found = scales.HX711(5, 6)
        self.addCleanup(found.close)
        sim.sim_drive(5, 0)
        with self.assertRaisesRegex(OSError, "no HX711's word"):
            found.read()

    def test_no_restart_without_a_reason(self):
        """It costs 0.4 seconds."""
        found = self.open(64, a128=[1000], a64=[500])
        for pause in (0, 0, 0.03, 0, 0.03, 0.03, 0):
            time.sleep(pause)
            self.assertEqual(found.read(), 500)
        self.assertLessEqual(self.chip.restarts, 2, "one when it began, and perhaps one on a busy Mac")

    def test_always_late(self):
        for gain in (128, 64):
            sensors.stop()
            found = self.open(gain, a128=[1], a64=[1])
            found.read()
            sim.sim_timed_trouble(sensors.LATE, 0, 10 ** 6, False)
            for limit in (0, 0.3):
                start = time.monotonic()
                with self.assertRaises(OSError) as error, busy.within(limit):
                    found.read()
                self.assertBusy(error)
                self.assertTrue(limit <= time.monotonic() - start < limit + 0.25)
            sim.sim_timed_trouble(sensors.LATE, 0, 30, False)
            self.assertEqual(found.read(), 1, "many in a row are no error as long as there is time")
            sim.sim_timed_trouble(sensors.LATE, 0, 1, False)
            with busy.within(0):
                self.assertRaises(busy.Busy, found.read)
            self.assertEqual(found.read(), 1)
            found.close()

    def test_many_values(self):
        """The limit is for each of them."""
        found = self.open(a128=[1])
        found.read()
        self.soon(0.2)
        sim.sim_timed_trouble(sensors.LATE, 25 * 90 + 3, 1, True)
        self.assertEqual(found.read(100), 1)

    def test_a_fast_board(self):
        """Its real times when it is set to 80 values in a second. The pauses between the tries may not make the next words too old."""
        self.addCleanup(setattr, sensors.HX711, "PERIOD", sensors.HX711.PERIOD)
        self.addCleanup(setattr, sensors.HX711, "SETTLES", sensors.HX711.SETTLES)
        sensors.HX711.PERIOD, sensors.HX711.SETTLES = 0.0125, 0.05
        found = self.open(32, a128=[1], b32=[2])
        self.assertEqual(found.read(), 2)
        for late in 0, 1, 4, 6, 8:
            time.sleep(0.3)
            sim.sim_timed_trouble(sensors.LATE, 78, late, True)
            start = time.monotonic()
            self.assertEqual(found.read(), 2)
            self.assertLess(time.monotonic() - start, 3, late)

        def after_a_loss():
            self.assertEqual(found.read(), 2)
            self.chip.lose_power(0.05)
            time.sleep(0.025)
            with busy.within(0):
                try:
                    return found.read() == 2
                except busy.Busy:
                    return False
        self.assertTrue(any(after_a_loss() for _ in range(5)), "two words are too old then, and that is not macOS's fault")

    def test_after_its_power_was_off(self):
        """It is at a gain of 128 again, and does not say so."""
        for gain, value in ((64, 64), (32, 32), (128, 128)):
            sensors.stop()
            found = self.open(gain, a128=[128], a64=[64], b32=[32])
            self.assertEqual(found.read(), value)
            self.chip.lose_power(0.3)
            self.assertEqual([found.read(), found.read()], [value, value], "it came back while somebody waited")
            patience, scales._PATIENCE = scales._PATIENCE, 0.1
            self.chip.lose_power(0.6)
            self.assertRaises(TimeoutError, found.read)
            scales._PATIENCE = patience
            self.assertEqual([found.read(), found.read()], [value, value], "it came back after an error")
            found.close()

    def test_ctrl_c(self):
        """Wherever it comes, the next value is right, and has the right gain."""
        found = self.open(64, a128=[128], a64=[64])
        found.read()

        def interrupt():
            raise KeyboardInterrupt
        for number in range(1, 1000):
            sim.sim_timed_trouble(sensors.LATE, 0, 1, True)     # so that there is a restart too
            try:
                if not at_line(number, found.read, interrupt):
                    break
            except KeyboardInterrupt:
                pass
            sim.sim_timed_trouble(0, 0, 0, True)
            self.assertEqual(found.read(), 64, number)
        self.assertGreater(number, 30)

    def test_a_handler_reads_too(self):
        found, seen, read = self.open(64, a128=[128], a64=[64]), [], []
        found.read()
        for number in range(1, 1000):
            sim.sim_timed_trouble(sensors.LATE, 0, 1, True)
            if not at_line(number, lambda: read.append(found.read()), lambda: seen.append(found.read())):
                break
        self.assertGreater(len(seen), 30)
        self.assertEqual((set(seen), set(read)), ({64}, {64}))

    def test_its_power_was_off_for_a_moment(self):
        """A board that is set to 80 values in a second is there again after 50 ms, and that may be over in part when somebody asks."""
        for gain, value in ((64, 64), (32, 32)):
            for pause in (0, 0.02, 0.04, 0.1):
                sensors.stop()
                found = self.open(gain, a128=[128], a64=[64], b32=[32])
                self.assertEqual(found.read(), value)
                self.chip.lose_power(0.05)
                time.sleep(pause)
                self.assertEqual([found.read(), found.read()], [value, value], (gain, pause))
                found.close()

    def test_a_copy_of_the_program(self):
        found = self.open(a128=[1])
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            with InOtherThread(found._lock):
                self.assertForked(found.read)

    def test_not_an_hx711(self):
        found = self.open(a128=[1])
        sim.sim_clock_device(6, sensors._CLOCK(0), None)
        self.chip.is_there = False
        sim.sim_drive(5, 0)
        with self.assertRaisesRegex(OSError, "no HX711"):
            found.read()

    def test_no_chip(self):
        found = scales.HX711(5, 6)
        self.addCleanup(found.close)
        patience, scales._PATIENCE = scales._PATIENCE, 0.05
        self.addCleanup(setattr, scales, "_PATIENCE", patience)
        with self.assertRaises(TimeoutError) as error:
            found.read()
        self.assertIn("GPIO5", str(error.exception))

    def test_out_of_range(self):
        for value in (0x7FFFFF, 0x800000):
            sensors.stop()
            found = self.open(a128=[value])
            with self.assertRaises(OSError) as error:
                found.read()
            self.assertEqual(error.exception.errno, errno.ERANGE)
            found.close()

    def test_the_pins(self):
        found = self.open(a128=[1])
        self.assertEqual((holder(5), holder(6)), (piheader.APP, piheader.APP))
        with self.assertRaises(ValueError):
            scales.HX711(17, 6)
        self.assertEqual(holder(17), piheader.FREE, "the first pin is not kept when the second is in use")
        found.close()
        self.assertEqual((holder(5), holder(6)), (piheader.FREE, piheader.FREE))
        with self.assertRaises(ValueError):
            found.read()

    def test_adafruits(self):
        self.library("adafruit_blinka")
        module, board, digitalio = self.library("adafruit_hx711.hx711"), self.library("board"), self.library("digitalio")
        analog = self.library("adafruit_hx711.analog_in")
        self.chip = sensors.HX711(5, 6, a128=[123456], a64=[64], b32=[32])
        data, clock = digitalio.DigitalInOut(board.D5), digitalio.DigitalInOut(board.D6)
        self.addCleanup(data.deinit)
        self.addCleanup(clock.deinit)
        data.direction, clock.direction = digitalio.Direction.INPUT, digitalio.Direction.OUTPUT
        found = module.HX711(data, clock)
        self.assertEqual(analog.AnalogIn(found, module.HX711.CHAN_A_GAIN_128).value, 123456)
        self.assertEqual(found.read(module.HX711.CHAN_A_GAIN_64), 64)
        self.assertEqual(found.read(module.HX711.CHAN_B_GAIN_32), 32)
        sim.sim_timed_trouble(sensors.LATE, 7, 1, True)
        self.assertEqual(found.read(module.HX711.CHAN_B_GAIN_32), 32)
        self.assertEqual(module.read_fast(clock, data, 26), 32 << 2 | 3, "all the bits, as the library's own would give them")


class ElsewhereTests(unittest.TestCase):
    def test_nothing_changes_on_another_mac(self):
        """There w1thermsensor and Blinka stay what they are, and nothing says otherwise."""
        code = """
import sys; sys.path[:0] = [%r, %r]
import simulation
simulation.library.sim_end()
import piheader_start; piheader_start.begin()
import os; os.environ["W1THERMSENSOR_NO_KERNEL_MODULE"] = "1"
import importlib.util
if importlib.util.find_spec("w1thermsensor"):
    import w1thermsensor
    print(type(w1thermsensor.W1ThermSensor.BASE_DIRECTORY).__module__.partition(".")[0])
else:
    print("pathlib")
""" % (os.path.dirname(os.path.abspath(__file__)), os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
        done = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True)
        self.assertEqual((done.stdout.strip(), done.stderr), ("pathlib", ""))


if __name__ == "__main__":
    unittest.main()
