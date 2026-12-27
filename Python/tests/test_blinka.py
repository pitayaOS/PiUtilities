# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""Adafruit's Blinka and libraries that stand on it, unchanged, on our modules. Skipped where Blinka is not installed; each library where that one is not."""
import ctypes
import errno
import gc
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
import leds
import simulation
from test_lgpio import eventually

sim, piheader = simulation.library, simulation.piheader

import piheader_start
piheader_start.begin()
sim.sim_start()                 # which board it is has to be known when Blinka is loaded

HAS_BLINKA = importlib.util.find_spec("adafruit_blinka") is not None
if HAS_BLINKA:
    for name in [name for name in os.environ if name.startswith("BLINKA_")]:
        del os.environ[name]
    os.environ["BLINKA_SKIP_DEPENDENCY_CHECK"] = "1"        # our gpiod is here as a folder, not as an installed package
    import board
    import busio
    import digitalio

CALL = ctypes.CFUNCTYPE(None)
sim.sim_at_call.argtypes = [ctypes.c_char_p, ctypes.c_uint32, ctypes.c_bool, CALL]


class Signal(ctypes.Structure):
    _fields_ = [("cycle", ctypes.c_uint64), ("pulse", ctypes.c_uint64), ("pin", ctypes.c_uint8), ("inverted", ctypes.c_uint8), ("reserved", ctypes.c_uint8 * 6)]


class Record(ctypes.Structure):
    _fields_ = [("select", ctypes.c_int), ("mode", ctypes.c_int), ("speed", ctypes.c_uint32), ("flags", ctypes.c_uint32), ("length", ctypes.c_uint32), ("selections", ctypes.c_uint32)]


class Part(ctypes.Structure):
    _fields_ = [("length", ctypes.c_uint32), ("speed", ctypes.c_uint32), ("pause", ctypes.c_uint32), ("flags", ctypes.c_uint32)]


sim.sim_spi_last.argtypes, sim.sim_spi_last.restype = [ctypes.c_char_p, ctypes.c_size_t], Record
sim.sim_spi_last_part.argtypes, sim.sim_spi_last_part.restype = [ctypes.c_size_t], Part


# Where our packages are installed, each Python starts with their hooks.
WITHOUT_HOOKS = """
import sys
sys.meta_path[:] = [finder for finder in sys.meta_path if type(finder).__module__ != "piheader_start"]
sys.modules.pop("piheader_start", None)
"""


@unittest.skipUnless(HAS_BLINKA, "Blinka is not installed")
class BlinkaCase(unittest.TestCase):
    def setUp(self):
        sim.sim_start()
        sim.sim_remove_flash()
        devices.failures.clear()
        self.addCleanup(lambda: self.assertEqual(devices.failures, []))
        self.addCleanup(sim.sim_start)

    def library(self, name):
        if importlib.util.find_spec(name.partition(".")[0]) is None:
            self.skipTest(f"{name} is not installed")
        return importlib.import_module(name)

    def pin(self, pin):
        made = digitalio.DigitalInOut(pin)
        self.addCleanup(made.deinit)
        return made

    def i2c(self, **named):
        bus = busio.I2C(board.SCL, board.SDA, **named)
        self.addCleanup(bus.deinit)
        return bus

    def spi(self):
        bus = busio.SPI(board.SCK, board.MOSI, board.MISO)
        self.addCleanup(bus.deinit)
        return bus

    def fails(self, number, function, *arguments, **named):
        with self.assertRaises(OSError) as caught:
            function(*arguments, **named)
        self.assertEqual(caught.exception.errno, number, caught.exception)
        return str(caught.exception)

    def holder(self, number):
        return piheader.look()[1][number].holder

    def signal(self, number):
        signal = Signal()
        return (signal.cycle, signal.pulse) if sim.sim_pwm(number, ctypes.byref(signal)) else None


class BoardTests(BlinkaCase):
    def test_board(self):
        import microcontroller
        self.assertEqual((board.board_id, board.D17, microcontroller.pin.D17), ("RASPBERRY_PI_5", 17, 17))
        self.assertIn("site-packages", board.__file__)

    def test_pins(self):
        led, button = self.pin(board.D17), self.pin(board.D4)
        led.switch_to_output(True)
        self.assertEqual((led.value, piheader.look()[1][17].level), (True, 1))
        led.value = False
        self.assertEqual(piheader.look()[1][17].level, 0)
        button.switch_to_input(digitalio.Pull.UP)
        self.assertTrue(button.value)
        sim.sim_drive(4, 0)
        self.assertFalse(button.value)
        button.pull = digitalio.Pull.DOWN
        sim.sim_drive(4, -1)
        self.assertFalse(button.value)
        led.deinit()
        self.assertEqual(self.holder(17), piheader.FREE)

    def test_a_pin_that_is_taken(self):
        sim.sim_occupy(17, b"other")
        with self.assertRaises(OSError) as caught:
            self.pin(board.D17).switch_to_output()
        self.assertEqual(caught.exception.errno, errno.EBUSY)
        self.assertIn("other", str(caught.exception))

    def test_keypad(self):
        import keypad
        keys = keypad.Keys((board.D5,), value_when_pressed=False, pull=True)
        self.addCleanup(keys.deinit)
        sim.sim_drive(5, 0)
        self.assertTrue(eventually(lambda: keys.events))
        self.assertTrue(keys.events.get().pressed)

    def test_without_gpiod(self):
        """No offer to fetch Linux's from PyPI"""
        from unittest import mock
        from adafruit_blinka import platform_dependencies
        from adafruit_blinka.agnostic import detector
        with mock.patch.dict(os.environ), mock.patch.object(platform_dependencies, "get_missing_platform_dependencies", return_value=["gpiod>=2.2.2,<3"]):
            del os.environ["BLINKA_SKIP_DEPENDENCY_CHECK"]
            with self.assertRaisesRegex(RuntimeError, "gpiod for macOS, which is not on PyPI"):
                platform_dependencies.install_missing_platform_dependencies(detector, input_func=lambda _: self.fail("asked"))

    def test_the_check_of_versions(self):
        """Without an exact match for NeoPixels Blinka asks for a newer Python. That does not help, and ours says what is the matter."""
        from unittest import mock
        from adafruit_blinka import platform_dependencies
        from adafruit_blinka.agnostic import detector
        with mock.patch.object(platform_dependencies, "get_unsupported_platform_dependency_message", return_value="a newer Python"):
            platform_dependencies.check_platform_dependency(detector, "adafruit_raspberry_pi5_neopixel_write")
            with self.assertRaisesRegex(RuntimeError, "a newer Python"):
                platform_dependencies.check_platform_dependency(detector, "something")

    def _elsewhere(self, code, **variables):
        """In a program of its own, on this Mac without the simulated header"""
        environment = {name: value for name, value in os.environ.items() if not name.startswith("BLINKA_")}
        environment.update(variables, PYTHONPATH=os.pathsep.join([os.path.dirname(os.path.abspath(piheader_start.__file__)), os.path.dirname(os.path.abspath(__file__)), *filter(None, sys.path)]))
        code = WITHOUT_HOOKS + code
        ran = subprocess.run([sys.executable, "-W", "ignore", "-c", code], env=environment, capture_output=True, text=True, timeout=60)
        self.assertEqual(ran.returncode, 0, ran.stderr)
        return ran.stdout

    def test_other_macs(self):
        """Without the header Blinka does what it did before, with nothing set and with a board on USB. So does a board on USB on a Pi."""
        code = """
import importlib, sys
assert not any("piheader" in type(finder).__module__ for finder in sys.meta_path)
is_pi, has_hooks = %r, %r
if is_pi: import simulation
if has_hooks:
    import piheader_start; piheader_start.begin()
def tell(name, function):
    try: print(name, function())
    except BaseException as error: print(name, type(error).__name__, " ".join(str(error).split()))
for name in "adafruit_platformdetect board busio digitalio pulseio neopixel_write neopixel neopixel_spi pwmio adafruit_extended_bus adafruit_blinka_raspberry_pi_pwm Adafruit_PureIO.smbus Adafruit_PureIO.spi".split():
    tell(name, lambda: importlib.import_module(name).__name__)
import adafruit_platformdetect as p; d = p.Detector(); print(d.chip.id, d.board.id)
tell("strip", lambda: importlib.import_module("neopixel").NeoPixel(1, 1, brightness=2))
class SPI:
    frequency = 6400000
    def try_lock(self): return True
    def unlock(self): pass
    def configure(self, **settings): print(settings)
    def write(self, data): print(len(data))
for count in (3, 3000): tell("strip on SPI", lambda: importlib.import_module("neopixel_spi").NeoPixel_SPI(SPI(), count).fill(1))
if not is_pi:
    tell("ours", lambda: importlib.import_module("adafruit_raspberry_pi5_neopixel_write"))
    import Adafruit_PureIO.smbus as s, Adafruit_PureIO.spi as t; print(s.ioctl, t.ioctl, "open" in vars(s), t.os)
"""
        usb = {"BLINKA_OS_AGNOSTIC": "1"}, {"BLINKA_FORCEBOARD": "FTDI_FT232H", "BLINKA_FORCECHIP": "FT232H"}, {"BLINKA_FORCEBOARD": "FTDI_FT232H"}
        for is_pi, variables in [(False, {}), *((is_pi, chosen) for is_pi in (False, True) for chosen in usb)]:
            with self.subTest(variables, is_pi=is_pi):
                self.assertEqual(self._elsewhere(code % (is_pi, True), **variables), self._elsewhere(code % (is_pi, False), **variables))

    def test_the_names_are_still_there(self):
        """What piheader/blinka.py changes. If a new version of Blinka fails here, look there first."""
        code = """
import importlib.util
names = {"adafruit_platformdetect": "Chip.id Detector.get_cpuinfo_field", "adafruit_blinka.microcontroller.generic_linux.raspberry_pi_pin": "_chip_paths Path",
         "adafruit_blinka.platform_dependencies": "install_missing_platform_dependencies get_missing_platform_dependencies check_platform_dependency",
         "adafruit_blinka.microcontroller.generic_linux.i2c": "I2C.__init__", "adafruit_blinka.microcontroller.generic_linux.spi": "SPI.__init__",
         "Adafruit_PureIO.smbus": "ioctl I2C_SLAVE I2C_RDWR I2C_M_RD", "Adafruit_PureIO.spi": "ioctl os SPI._IOC_MESSAGE SPI._IOC_TRANSFER_FORMAT SPI._IOC_WR_MODE SPI._IOC_WR_MAX_SPEED_HZ",
         "adafruit_blinka_raspberry_pi_pwm": "_engine_for"}
if importlib.util.find_spec("neopixel_spi"): names["neopixel_spi"] = "NeoPixel_SPI.__init__ NeoPixel_SPI._transmit __repo__"
for module, places in names.items():
    module = importlib.import_module(module)
    for place in places.split():
        thing = module
        for part in place.split("."): thing = getattr(thing, part)
import adafruit_blinka.microcontroller.bcm283x.pulseio as package, os
assert os.path.exists(os.path.join(os.path.dirname(package.__file__), "PulseIn.py"))
"""
        self._elsewhere(code, BLINKA_FORCEBOARD="RASPBERRY_PI_5", BLINKA_FORCECHIP="BCM2XXX", BLINKA_SKIP_DEPENDENCY_CHECK="1")


class I2CTests(BlinkaCase):
    def test_transfers(self):
        devices.registers(0x50, {0: bytes(range(256))})
        bus, answer = self.i2c(), bytearray(4)
        before = sim.sim_transfers()
        bus.writeto_then_readfrom(0x50, b"\x10", answer, in_start=1)
        self.assertEqual((bytes(answer), sim.sim_transfers() - before), (b"\0\x10\x11\x12", 1))        # in one piece, with a repeated start
        bus.writeto(0x50, bytes([0x20, 7, 8]))
        self.assertEqual(devices.register(0x50, 0x20, 2), b"\x07\x08")
        bus.readfrom_into(0x50, answer)
        self.assertEqual(bytes(answer), b"\x22\x23\x24\x25")
        self.assertEqual(bus.scan(), [0x50])
        self.assertIn("8192 bytes", self.fails(errno.EINVAL, bus.writeto_then_readfrom, 0x50, b"\0\0", bytearray(8192)))
        bus.writeto_then_readfrom(0x50, b"\0\0", bytearray(8190))

    def test_errors(self):
        devices.registers(0x50, {}, accepts=2)
        bus = self.i2c()
        self.assertIn("0x51", self.fails(121, bus.writeto, 0x51, b"\0"))
        self.fails(121, bus.writeto, 0x50, b"123")
        sim.sim_i2c_trouble(True, -1)
        self.fails(errno.ETIMEDOUT, bus.writeto, 0x50, b"\0")
        sim.sim_i2c_trouble(False, -1)
        sim.sim_driver_away(True)
        sim.sim_restart_driver()
        self.fails(errno.ENODEV, bus.writeto, 0x50, b"\0")
        self.fails(errno.ENODEV, self.i2c)                  # and not "Make sure I2C is enabled"
        sim.sim_driver_away(False)
        bus.writeto(0x50, b"\0")
        smbus = self.library("Adafruit_PureIO.smbus")
        for number in (7, 100):
            self.fails(errno.ENOENT, smbus.SMBus, number)

    def test_the_second_address(self):
        """`try: Sensor(i2c, 0x77)`, and after a ValueError 0x76. If the driver cannot send an address alone, that comes with the first real transfer."""
        device = self.library("adafruit_bus_device.i2c_device")
        devices.registers(0x76, {})
        for can_ask in (True, False):
            sim.sim_i2c_allow_address_alone(can_ask)
            bus = self.i2c()
            with self.subTest(can_ask):
                with self.assertRaises(ValueError) as caught, device.I2CDevice(bus, 0x77) as sensor:
                    sensor.write(b"\0")
                if not can_ask:
                    self.assertEqual(caught.exception.errno, 121)
                    with self.assertRaises(OSError) as caught:
                        sensor.i2c.writeto(0x77, b"\0")
                    self.assertNotIsInstance(caught.exception, ValueError)          # afterwards it is a fault like any other
                with device.I2CDevice(bus, 0x76) as sensor:
                    sensor.write(b"\0")

    def test_a_driver_that_is_away_when_the_bus_is_made(self):
        """Blinka loads its modules for buses only then."""
        BoardTests._elsewhere(self, """
import simulation, piheader, piheader_start
piheader_start.begin()
import board, busio
sim = simulation.library
sim.sim_driver_away(True); sim.sim_restart_driver()
assert piheader.look()[0] == piheader.NO_DRIVER
for make in board.I2C, board.SPI:
    try: make()
    except OSError as error: assert "driver" in str(error), error
    else: raise SystemExit("made")
sim.sim_driver_away(False); sim.sim_remove_flash()
board.I2C(), board.SPI()
""", BLINKA_SKIP_DEPENDENCY_CHECK="1")

    def test_a_device_must_be_there(self):
        """Adafruit's I2CDevice asks with an empty write, which the driver may not be able to send. Then a device that refuses to be read must not count as missing."""
        device = self.library("adafruit_bus_device.i2c_device")
        sim.sim_i2c_allow_address_alone(True)
        with self.assertRaises(ValueError):
            device.I2CDevice(self.i2c(), 0x51)
        devices.registers(0x51, {})
        device.I2CDevice(self.i2c(), 0x51)
        sim.sim_i2c_allow_address_alone(False)
        device.I2CDevice(self.i2c(), 0x51)
        with device.I2CDevice(self.i2c(), 0x52) as missing:
            self.assertIn("0x52", self.fails(121, missing.write, b"\0"))
        self.assertEqual(self.i2c().scan(), [0x51])
        sim.sim_i2c_trouble(True, -1)
        with self.assertRaises(ValueError):
            device.I2CDevice(self.i2c(), 0x51)
        sim.sim_i2c_trouble(False, -1)

    def test_speed(self):
        devices.registers(0x50, {})
        speed, limit = ctypes.c_uint64(), ctypes.c_uint64()
        with warnings.catch_warnings():
            warnings.simplefilter("error")                  # Blinka's, that this has no effect
            for asked, real in ((100000, 100000), (400000, 400000), (3000000, 1000000), (2 ** 32 + 1, 1000000)):
                self.i2c(frequency=asked).writeto(0x50, b"\0")
                sim.sim_i2c_last(ctypes.byref(speed), ctypes.byref(limit))
                self.assertEqual(speed.value, real)

    def test_extended_bus(self):
        extended = self.library("adafruit_extended_bus")
        devices.registers(0x50, {5: b"\x07"})
        bus, answer = extended.ExtendedI2C(1), bytearray(1)
        bus.writeto_then_readfrom(0x50, b"\x05", answer)
        self.assertEqual(answer, b"\x07")
        speed = ctypes.c_uint64()
        for made, expected in ((bus, 100000), (extended.ExtendedI2C(1, 400000), 400000)):         # Linux's speed where the script names none
            made.writeto(0x50, b"\x05")
            sim.sim_i2c_last(ctypes.byref(speed), ctypes.byref(ctypes.c_uint64()))
            self.assertEqual(speed.value, expected)
        with self.assertRaises(ValueError):
            extended.ExtendedI2C(7)
        spi = extended.ExtendedSPI(1, 2)
        spi.try_lock()
        spi.write(b"1")
        self.assertEqual(sim.sim_spi_last(None, 0).select, 2)


class SPITests(BlinkaCase):
    def test_transfers(self):
        sim.sim_spi_loop(True, 0)
        spi, answer = self.spi(), bytearray(3)
        self.assertTrue(spi.try_lock())
        spi.configure(baudrate=2000000, polarity=1, phase=1)
        spi.write_readinto(b"abc", answer)
        record = sim.sim_spi_last(None, 0)
        self.assertEqual((bytes(answer), record.mode, sim.sim_spi_last_part(0).speed, record.select), (b"abc", 3, 2000000, piheader.SPI_NO_SELECT))
        spi.readinto(answer, write_value=0x55)
        self.assertEqual(bytes(answer), b"\x55\x55\x55")
        spi.unlock()

    def test_the_clock_rests_before_the_select(self):
        """A device takes a move of the clock for an edge once it is selected."""
        device = self.library("adafruit_bus_device.spi_device")
        spi, select, seen = self.spi(), self.pin(board.D5), []
        clock = lambda: piheader.look()[1][11].level

        class Select:
            """The pin, and what the clock was when it moved"""
            def switch_to_output(self, value):
                select.switch_to_output(value)

            value = property(lambda _: select.value, lambda _, level: (seen.append((level, clock())), setattr(select, "value", level)))
        for polarity, phase in ((1, 1), (0, 0), (1, 0), (0, 1)):
            seen.clear()
            with device.SPIDevice(spi, Select(), polarity=polarity, phase=phase) as bus:
                bus.write(b"1")
            self.assertEqual((seen, sim.sim_spi_last(None, 0).mode), ([(False, polarity), (True, polarity)], polarity * 2 + phase))

    def test_the_bus_is_free_after_a_failure(self):
        device = self.library("adafruit_bus_device.spi_device")
        spi = self.spi()
        connected = device.SPIDevice(spi, self.pin(board.D5), polarity=1, phase=1)
        sim.sim_fail_call(b"RP1SPIBus", 1, -536870206, False)          # the mode is refused once: the transfer sets it again
        with connected as bus:
            bus.write(b"1")
        self.assertEqual(sim.sim_spi_last(None, 0).mode, 3)
        sim.sim_driver_away(True)
        sim.sim_restart_driver()
        with self.assertRaises(OSError):
            with device.SPIDevice(spi, None) as bus:
                bus.write(b"1")
        self.assertTrue(spi.try_lock(), "nobody holds it any more")
        spi.unlock()
        sim.sim_driver_away(False)
        sim.sim_remove_flash()

    def test_when_the_driver_ends(self):
        import contextlib
        import io
        spi = self.spi()
        spi.try_lock()
        sim.sim_driver_away(True)
        sim.sim_restart_driver()
        with contextlib.redirect_stdout(io.StringIO()) as printed:
            for function in (spi.write, spi.readinto):
                self.assertIn("driver", self.fails(errno.ENODEV, function, bytearray(1)))
        self.assertEqual(printed.getvalue(), "")            # and not "check if SPI is enabled in kernel!"
        sim.sim_driver_away(False)
        sim.sim_remove_flash()
        spi.write(b"1")

    def test_much_and_slowly(self):
        """No piece of it takes longer than the driver allows for one."""
        got = []
        devices.add_spi(0, lambda select, data: got.append(data))
        spi, data = self.spi(), bytes(range(256)) * 256
        spi.try_lock()
        for speed in (10000, 24000000):
            got.clear()
            spi.configure(baudrate=speed)
            spi.write(data)
            self.assertEqual(b"".join(got), data)

    def test_too_slow(self):
        spi = self.spi()
        spi.try_lock()
        spi.configure(baudrate=1000)
        self.assertIn("3052", self.fails(errno.EINVAL, spi.write, b"1"))
        spi.configure(baudrate=4000)
        spi.write(b"1")

    def test_with_the_flash_chip(self):
        sim.sim_start()
        self.assertIn("Use SPI1", self.fails(errno.EBUSY, self.spi))
        spi = busio.SPI(board.SCK_1, board.MOSI_1, board.MISO_1)
        spi.try_lock()
        spi.write(b"1")


class PulseTests(BlinkaCase):
    def setUp(self):
        super().setUp()
        self.pulseio, self.pwmio = self.library("pulseio"), self.library("pwmio")

    def pulses(self, *arguments, **named):
        made = self.pulseio.PulseIn(*arguments, **named)
        self.addCleanup(made.deinit)
        return made

    def pwm(self, *arguments, **named):
        self.library("adafruit_blinka_raspberry_pi_pwm")
        made = self.pwmio.PWMOut(*arguments, **named)
        self.addCleanup(made.deinit)
        return made

    def test_pwm(self):
        pwm = self.pwm(board.D18, frequency=50, duty_cycle=0x8000)
        self.assertEqual(self.signal(18), (20000000, 20000000 * 0x8000 // 65535))
        pwm.duty_cycle = 65535
        self.assertEqual(self.signal(18), (20000000, 20000000))
        pwm.frequency = 1000
        self.assertEqual(self.signal(18), (1000000, 1000000))
        with self.assertRaisesRegex(ValueError, "GPIO18 is in use by this program"):
            self.pwm(board.D18)
        pwm.deinit()
        self.assertEqual((self.signal(18), self.holder(18)), (None, piheader.FREE))

    def test_pwm_in_software(self):
        self.pwm(board.D17, duty_cycle=30000)
        self.assertEqual(piheader.library.ph_pwm_kind(17), piheader.PWM_SOFTWARE)
        with self.assertRaisesRegex(ValueError, "38000 Hz"):
            self.pwm(board.D5, frequency=38000)
        self.assertEqual(self.holder(5), piheader.FREE)
        sim.sim_occupy(6, b"other")
        self.assertIn("other", self.fails(errno.EBUSY, self.pwm, board.D6))
        self.assertIsNone(piheader.user(6))

    def test_pwm_when_the_driver_ends(self):
        pwm = self.pwm(board.D18)
        sim.sim_restart_driver()
        eventually(lambda: piheader.library.ph_read(ctypes.c_uint32()) != piheader.OK)
        with self.assertRaises(OSError) as caught:
            pwm.duty_cycle = 1
        self.assertEqual(caught.exception.errno, errno.ENODEV)
        self.pwm(board.D18)

    def test_servo(self):
        servo = self.library("adafruit_motor.servo")
        servo.Servo(self.pwm(board.D12, frequency=50)).angle = 90
        self.assertAlmostEqual(self.signal(12)[1], 1500000, delta=1000)

    def raises(self, kind, function, *arguments):
        try:
            function(*arguments)
        except kind:
            return True

    def heard(self, pulses, count):
        self.assertTrue(eventually(lambda: len(pulses) >= count), count)
        return pulses[:]

    def test_pulses(self):
        pulses = self.pulses(board.D17, maxlen=5)
        self.assertEqual((len(pulses), bool(pulses), pulses.paused, pulses.maxlen), (0, False, False, 5))
        simulation.play(17, [(0, 1), (100, 0), (200, 1), (300, 0)])
        self.assertEqual(self.heard(pulses, 3), [100, 200, 300])
        self.assertEqual((pulses[0], pulses[-1], pulses.popleft(), len(pulses)), (100, 300, 100, 2))
        pulses.pause()
        simulation.play(17, [(0, 1), (50, 0)])
        self.assertEqual((pulses.paused, pulses[:]), (True, [200, 300]))
        pulses.clear()
        for function in (pulses.popleft, lambda: pulses[0]):
            with self.assertRaises(IndexError):
                function()
        pulses.resume()
        simulation.play(17, [(0, 1), (100000, 0)])
        self.assertEqual(self.heard(pulses, 1), [65535])
        pulses.clear()
        simulation.play(17, [(0, 1)] + [(10 * place, place % 2 ^ 1) for place in range(1, 9)])
        self.assertTrue(eventually(lambda: pulses[-1:] == [80]))
        self.assertEqual(pulses[:], [40, 50, 60, 70, 80])
        pulses.deinit()
        with self.assertRaises(ValueError):
            len(pulses)
        self.assertEqual(self.holder(17), piheader.FREE)

    def test_the_first_pulse_is_a_whole_one(self):
        """Idle is high here, and the watch begins in the middle of a pulse."""
        sim.sim_drive(17, 0)
        pulses = self.pulses(board.D17, maxlen=5, idle_state=True)
        self.assertEqual(piheader.look()[1][17].pull, piheader.PULL_UP)
        simulation.play(17, [(0, 1), (70, 0), (80, 1)])
        self.assertEqual(self.heard(pulses, 1), [80])

    def test_lost_edges_give_an_error_and_no_pulse(self):
        for flags in (piheader.EVENT_MERGED, piheader.EVENT_TOO_MANY, piheader.EVENT_FOUND):
            with self.subTest(flags), self.pulses(board.D17, maxlen=4) as pulses:
                simulation.play(17, [(0, 1), (100, 0)])
                self.heard(pulses, 1)
                sim.sim_merge(17, 1, flags)

                def raises():
                    try:
                        len(pulses)
                    except RuntimeError as error:
                        return "Pulses were lost" in str(error)
                self.assertTrue(eventually(raises))
                sim.sim_drive(17, 0)
                time.sleep(0.02)
                raises()            # where the queue was full, the next edge says so as well
                simulation.play(17, [(100, 1), (200, 0)])
                self.assertEqual(self.heard(pulses, 1), [200])          # once, and it goes on with a whole pulse
                sim.sim_drive(17, 0)

    def test_a_pulse_that_began_with_a_lost_edge(self):
        """It takes one more to push that out."""
        for flags in (piheader.EVENT_MERGED, piheader.EVENT_FOUND):
            for maxlen in (1, 2, 3):
                with self.subTest(flags=flags, maxlen=maxlen), self.pulses(board.D17, maxlen=maxlen) as pulses:
                    for more in (0, 1):
                        sim.sim_drive(17, 0)
                        time.sleep(0.01)
                        pulses.clear()
                        sim.sim_merge(17, 1, flags)
                        simulation.play(17, [(100 * place, place % 2 ^ 1) for place in range(1, maxlen + more + 1)])
                        time.sleep(0.03)
                        if more:
                            self.assertEqual(pulses[:], [100 * place for place in range(2, maxlen + 2)])
                        else:
                            with self.assertRaisesRegex(RuntimeError, "Pulses were lost"):
                                pulses[:]

    def test_a_stray_pulse_before_clear(self):
        """As adafruit_hcsr04 does it after an error: clear(), and resume() on one that was never paused"""
        pulses = self.pulses(board.D17)
        sim.sim_drive(17, 1)
        time.sleep(0.02)
        pulses.clear()
        pulses.resume()
        simulation.play(17, [(0, 0), (300, 1), (500, 0)])
        self.assertEqual(self.heard(pulses, 1), [500])

    def test_the_trigger(self):
        """Away from the idle level, and not shorter than asked"""
        sim.sim_connect(17, 27)
        for idle in (False, True):
            with self.subTest(idle), self.pulses(board.D17, idle_state=idle) as pulses, self.pulses(board.D27, idle_state=idle) as other:
                sim.sim_drive(27, -1)
                pulses.pause()
                other.clear()
                pulses.resume(3000)
                self.assertGreaterEqual(self.heard(other, 1)[0], 2999)          # each is rounded
                self.assertEqual(len(pulses), 0)

    def test_pause_lets_go_of_the_edges(self):
        pulses = self.pulses(board.D17)
        pulses.pause()
        sim.sim_drive(17, 1)
        time.sleep(0.01)
        self.assertEqual(piheader.library.ph_queue_next(pulses._queue, pulses._reports, pulses._room), 0)

    def test_a_look_in_the_middle_of_another(self):
        """As test_threads_and_signals, but surely in the moment that matters: some of the edges are sorted, and new ones are there."""
        for from_thread in (False, True):
            with self.subTest(from_thread=from_thread), self.pulses(board.D17, maxlen=9) as pulses:
                real, seen, threads = pulses._next, [], []

                def fetched():
                    for place, edge in enumerate(real()):
                        yield edge
                        if place == 1 and not threads:
                            simulation.play(17, [(400, 1), (500, 0)])
                            time.sleep(0.03)
                            threads.append(threading.Thread(target=lambda: seen.append(len(pulses))))
                            if from_thread:
                                threads[0].start()
                                threads[0].join(0.05)
                            else:
                                len(pulses)
                simulation.play(17, [(0, 1), (100, 0), (200, 1), (300, 0)])
                time.sleep(0.03)
                pulses._next = fetched
                len(pulses)
                if from_thread:
                    threads[0].join()
                    self.assertGreaterEqual(seen[0], 3)         # it has waited, and not seen half of them
                found = pulses[:]
                self.assertEqual((len(found), found[:3], found[4]), (5, [100, 200, 300], 500))

    def test_threads_and_signals(self):
        """Everybody may look, and each length is right."""
        widths = [20 + place % 90 for place in range(600)]
        pulses, end, seen = self.pulses(board.D17, maxlen=2000), threading.Event(), []

        def look():
            while not end.is_set():
                len(pulses)
        before = signal.signal(signal.SIGALRM, lambda *_: seen.append(len(pulses)))
        self.addCleanup(signal.signal, signal.SIGALRM, before)
        threads = [threading.Thread(target=look) for _ in range(3)]
        for thread in threads:
            thread.start()
        signal.setitimer(signal.ITIMER_REAL, 0.0005, 0.0005)
        player = threading.Thread(target=simulation.play, args=(17, [(0, 1)] + [(width, place % 2) for place, width in enumerate(widths)]))
        player.start()
        try:
            self.assertTrue(eventually(lambda: len(pulses) >= len(widths)))
        finally:
            signal.setitimer(signal.ITIMER_REAL, 0)
            end.set()
            for thread in (*threads, player):
                thread.join()
        self.assertEqual(pulses[:], widths)
        self.assertTrue(seen)

    def test_after_fork(self):
        pulses, pwm = self.pulses(board.D17), self.pwm(board.D18)
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", DeprecationWarning)
            child = os.fork()
        if not child:
            code = 1
            try:
                said = 0
                for function in (lambda: len(pulses), pulses.clear, lambda: setattr(pwm, "duty_cycle", 5)):
                    try:
                        function()
                    except OSError as error:
                        said += "fork()" in str(error)
                pulses.deinit()
                code = 0 if said == 3 else 2
            finally:
                os._exit(code)
        self.assertEqual(os.waitpid(child, 0)[1], 0)
        self.assertEqual((self.holder(17), self.holder(18)), (piheader.APP, piheader.APP))

    def test_wrong_arguments(self):
        with self.assertRaises(TypeError):
            self.pulseio.PulseIn(board.D17, max_len=3)
        ran = []
        before, sys.unraisablehook = sys.unraisablehook, ran.append
        try:
            with self.assertRaises(TypeError):
                self.pulseio.PulseIn()
        finally:
            sys.unraisablehook = before
        self.assertEqual(ran, [])

    def test_lgpio_names_who_has_the_pin(self):
        import lgpio
        self.pwm(board.D18)
        chip = lgpio.gpiochip_open(0)
        self.addCleanup(lgpio.gpiochip_close, chip)
        with self.assertRaisesRegex(lgpio.error, "in use by PWMOut in this program"):
            lgpio.gpio_claim_output(chip, 18)

    def test_so_many_since_that_the_lost_ones_do_not_matter(self):
        pulses = self.pulses(board.D17, maxlen=3)
        sim.sim_merge(17, 0, piheader.EVENT_MERGED)
        simulation.play(17, [(0, 1), (100, 0), (200, 1), (300, 0)])
        time.sleep(0.05)
        self.assertEqual(pulses[:], [100, 200, 300])

    def test_pulses_when_the_driver_ends(self):
        pulses = self.pulses(board.D17)
        sim.sim_restart_driver()

        def ended():
            try:
                len(pulses)
            except OSError as error:
                return error.errno == errno.ENODEV
        self.assertTrue(eventually(ended))
        from unittest import mock
        with self.pulses(board.D27) as other:
            sim.sim_restart_driver()
            with mock.patch.object(other._claim, "check"):          # it ends just between the two looks
                self.assertTrue(eventually(lambda: self.raises(OSError, len, other)))
        pulses.deinit()
        self.pulses(board.D17)

    def sensor(self, data):
        """A DHT that answers inside the very call that lets go of the pin, so that nothing depends on how busy the Mac is"""
        changes = [(0, 0), (80, 1), (80, 0)]
        for bit in "".join(f"{byte:08b}" for byte in data):
            changes += [(50, 1), (70 if bit == "1" else 26, 0)]
        changes.append((50, 1))

        def pulled():
            self.start = time.monotonic_ns()
            sim.sim_at_call(b"RP1GPIO", 4, True, self.released)

        def released():
            if time.monotonic_ns() - self.start >= 1000000:         # the data sheet's shortest start signal. Else it says nothing
                simulation.play(4, changes)
                sim.sim_drive(4, -1)
        self.released, self.pulled = CALL(released), CALL(pulled)
        sim.sim_at_call(b"RP1GPIO", 4, True, self.pulled)

    def test_dht(self):
        dht = self.library("adafruit_dht")
        sensor = dht.DHT22(board.D4)
        self.addCleanup(sensor.exit)
        for data, expected in (((1, 0x54, 1, 0x26, 0x7C), (29.4, 34.0)), ((1, 0x54, 0x80, 0x65, 0x3A), (-10.1, 34.0))):
            self.sensor(data)
            sensor._last_called = 0
            self.assertEqual((sensor.temperature, sensor.humidity), expected)
        self.sensor((1, 0x54, 1, 0x26, 0x7D))
        sensor._last_called = 0
        with self.assertRaisesRegex(RuntimeError, "[Cc]hecksum"):
            sensor.temperature
        sensor.exit()
        sensor = dht.DHT22(board.D4, use_pulseio=False)         # as in Adafruit's example for a Pi
        self.addCleanup(sensor.exit)
        self.sensor((1, 0x54, 1, 0x26, 0x7C))
        self.assertEqual(sensor.temperature, 29.4)

    def test_distance(self):
        def answer(centimeters):
            while sensor._echo.paused:          # as the real one, which answers after it was asked
                time.sleep(0.001)
            simulation.play(24, [(0, 1), (round(centimeters / 0.017), 0)])

        # On a busy Mac the thread that answers may come later than the usual 0.1 seconds.
        with self.library("adafruit_hcsr04").HCSR04(trigger_pin=board.D23, echo_pin=board.D24, timeout=10) as sensor:
            for centimeters in (5, 100, 400):
                echo = threading.Thread(target=answer, args=(centimeters,), daemon=True)
                echo.start()
                self.assertAlmostEqual(sensor.distance, centimeters, delta=0.02)
                echo.join()


class StripTests(BlinkaCase):
    """NeoPixels on GPIO 20: Adafruit's library unchanged, and a strip that only sees the wire"""

    def setUp(self):
        super().setUp()
        self.neopixel, self.neopixel_spi = self.library("neopixel"), self.library("neopixel_spi")
        self.answers = []
        for bus in (0, 1):
            self.addCleanup(sim.sim_spi_device, bus, devices._SPI(), None)

    def spi_1(self):
        """The bus that a Pi has free under macOS"""
        bus = busio.SPI(board.SCK_1, board.MOSI_1, board.MISO_1)
        self.addCleanup(bus.deinit)
        return bus

    def shown(self, sheet=None):
        """What the last transfer made each kind of strip show."""
        buffer = ctypes.create_string_buffer(piheader.SPI_BYTES)
        record = sim.sim_spi_last(buffer, len(buffer))
        self.assertEqual(sim.sim_spi_last_part(0).length, record.length, "all in one part")
        seen = [leds.pictures(buffer.raw[:record.length], record.speed, sheet) for sheet in ([sheet] if sheet else leds.SHEETS)]
        self.assertTrue(all(one == seen[0] for one in seen), "the kinds differ")
        return seen[0]

    def strip(self, *arguments, **named):
        strip = self.neopixel.NeoPixel(board.D20, *arguments, **named)
        self.addCleanup(lambda: strip.pin._pin and strip.deinit())
        return strip

    def test_colours(self):
        strip = self.strip(3, auto_write=False)
        strip[0], strip[1], strip[2] = (1, 2, 3), 0xff0080, (0x55, 0xaa, 0)
        before = sim.sim_transfers()
        strip.show()
        self.assertEqual((self.shown(), sim.sim_transfers() - before), ([bytes([2, 1, 3, 0, 0xff, 0x80, 0xaa, 0x55, 0])], 1))
        for order, sent in (("RGB", b"\1\2\3"), ("GRBW", b"\2\1\3\4"), ((1, 0, 2, 3), b"\2\1\3\4")):
            strip.pin.deinit()
            strip = self.strip(1, pixel_order=order)
            strip[0] = (1, 2, 3, 4)[:len(order)]
            self.assertEqual(self.shown(), [sent])
        strip.fill((255, 255, 255, 255))
        strip.brightness = 0.5
        self.assertEqual(self.shown(), [bytes([127] * 4)])

    def test_every_byte(self):
        import neopixel_write
        pin = self.pin(board.D20)
        for data in (bytes(range(256)), bytearray(b"\xff\0"), b"\0", memoryview(b"abc")):
            neopixel_write.neopixel_write(pin, data)
            self.assertEqual(self.shown(), [bytes(data)])

    def test_the_wire(self):
        """The bits last what the strips' data sheets want, and only GPIO 20 is taken."""
        self.strip(1).fill(1)
        record = sim.sim_spi_last(None, 0)
        self.assertEqual((record.select, record.mode, record.speed), (piheader.SPI_NO_SELECT, 0, 5882352))
        buffer = ctypes.create_string_buffer(record.length)
        sim.sim_spi_last(buffer, len(buffer))
        self.assertEqual({(round(high), round(low)) for high, low in leds.pulses(buffer.raw, record.speed)[1][:-1]}, {(340, 1020)})
        self.assertEqual([self.holder(number) for number in (16, 17, 18, 19, 20, 21)], [piheader.FREE] * 4 + [piheader.BUS, piheader.FREE])
        self.pin(board.D21).switch_to_output(True)      # the others can be used

    def test_the_pin_comes_back(self):
        strip = self.strip(2)
        self.assertEqual(self.holder(20), piheader.APP)
        strip.fill(5)
        self.assertEqual(self.holder(20), piheader.BUS)
        strip.deinit()
        self.assertEqual((self.shown(), self.holder(20)), ([bytes(6)], piheader.FREE), "dark first")

        import neopixel_write
        pin = self.pin(board.D20)
        for use in (lambda: pin.switch_to_output(True), lambda: setattr(pin, "value", True)):
            pin.switch_to_output()
            neopixel_write.neopixel_write(pin, b"123")
            use()
            self.assertEqual((self.holder(20), pin.value), (piheader.APP, True))
        neopixel_write.neopixel_write(pin, b"123")
        pin.switch_to_input(digitalio.Pull.UP)
        self.assertEqual((self.holder(20), pin.value), (piheader.APP, True))
        neopixel_write.neopixel_write(pin, b"456")
        self.assertEqual(self.shown(), [b"456"])
        pin.deinit()
        self.assertEqual(self.holder(20), piheader.FREE)
        with self.assertRaisesRegex(ValueError, "deinit"):
            neopixel_write.neopixel_write(pin, b"123")

        with self.neopixel.NeoPixel(board.D20, 1) as strip:
            strip[0] = 7
        self.assertEqual(self.holder(20), piheader.FREE)
        strip = self.neopixel.NeoPixel(board.D20, 1)
        strip[0] = 7
        del strip
        gc.collect()
        self.assertEqual(self.holder(20), piheader.FREE)

    def test_other_pins(self):
        import neopixel_write
        for pin in (board.D18, board.D10, board.D12, board.D21):
            with self.assertRaisesRegex(NotImplementedError, f"GPIO 20 only, pin 38 .* not on GPIO {pin.id}\\."):
                self.neopixel.NeoPixel(pin, 1)
            self.assertEqual(self.holder(pin.id), piheader.FREE)
        with self.assertRaisesRegex(NotImplementedError, "GPIO 20 only"):
            neopixel_write.neopixel_write(self.pin(board.D21), b"123")
        self.assertEqual(self.holder(21), piheader.APP, "still what it was")
        with self.assertRaisesRegex(ValueError, "too long"):
            neopixel_write.neopixel_write(self.pin(board.D20), bytes(8137))
        self.assertEqual(self.holder(20), piheader.APP)

    def test_length(self):
        strip = self.strip(2712, auto_write=False)
        strip.fill(0x123456)
        strip.show()
        self.assertEqual(self.shown("WS2815B-V1"), [bytes([0x34, 0x12, 0x56]) * 2712])
        strip.deinit()
        for count, more in ((2713, {}), (2035, {"bpp": 4}), (2035, {"pixel_order": "GRBW"})):
            with self.assertRaisesRegex(ValueError, "2712 LEDs with three colours are possible, or 2034 with four"):
                self.neopixel.NeoPixel(board.D20, count, **more)
        self.assertEqual(self.holder(20), piheader.FREE)
        self.strip(2034, bpp=4).fill(1)

    def gaps(self, times):
        """The next transfers have gaps, so many times. How many there were is in the list."""
        calls = []

        @devices._SPI
        def answer(*_):
            calls.append(1)
            sim.sim_spi_loop(False, 1 if len(calls) <= times else 0)
        self.watch(answer)
        return calls

    def watch(self, answer):
        """It has to live as long as the strips, which send a last picture when they are given back."""
        self.answers.append(answer)
        for bus in (0, 1):
            sim.sim_spi_device(bus, answer, None)

    def test_gaps(self):
        strip, calls = self.strip(1), self.gaps(2)
        strip[0] = 1
        self.assertEqual((len(calls), self.shown()), (3, [b"\0\0\1"]), "sent until it was whole")
        calls = self.gaps(9)
        strip[0] = 2
        self.assertEqual(len(calls), 10)
        calls = self.gaps(10)
        self.assertIn("too busy", self.fails(errno.EIO, strip.fill, 3))
        self.assertEqual(len(calls), 10)
        strip.fill(4)
        self.assertEqual((len(calls), self.shown()), (11, [b"\0\0\4"]), "and it goes on")

        bus = self.neopixel_spi.NeoPixel_SPI(self.spi_1(), 1)
        calls = self.gaps(1)
        bus.fill(5)
        self.assertEqual(len(calls), 2)
        self.gaps(10)
        self.fails(errno.EIO, bus.fill, 6)

        # Another thread's transfer says nothing about this one's.
        piheader.last_transfer.gaps = 7
        other = self.spi()
        thread = threading.Thread(target=lambda: other.try_lock() and (other.write(b"1"), other.unlock()))
        thread.start()
        thread.join()
        self.assertEqual(piheader.last_transfer.gaps, 7)

    def test_troubles(self):
        strip = self.strip(1)
        # The strip gives its pin back before the bus takes it, and just then somebody else can be faster.
        occupied = CALL(lambda: sim.sim_occupy(20, b"thief"))
        self.answers.append(occupied)
        sim.sim_at_call(b"RP1GPIO", 3, True, occupied)
        self.assertIn("thief", self.fails(errno.EBUSY, strip.fill, 1))
        sim.sim_occupy(20, None)
        strip.fill(1)
        self.assertEqual(self.shown(), [b"\0\0\1"])
        sim.sim_driver_away(True)
        with self.assertRaises(OSError):
            strip.fill(2)
        sim.sim_driver_away(False)
        strip.fill(3)
        self.assertEqual(self.shown(), [b"\0\0\3"], "the driver came back")

    def test_threads(self):
        """Each picture arrives whole, whoever sends it."""
        import neopixel_write
        pin, seen = self.pin(board.D20), []

        @devices._SPI
        def answer(_, __, sent, ___, length):
            seen.append(leds.pictures(ctypes.string_at(sent, length), 5882352, "WS2815B-V1"))
        self.watch(answer)
        threads = [threading.Thread(target=lambda n=n: [neopixel_write.neopixel_write(pin, bytes([n] * 30)) for _ in range(20)]) for n in range(4)]
        for thread in threads: thread.start()
        for thread in threads: thread.join()
        self.assertEqual(sorted(seen), sorted([[bytes([n] * 30)] for n in range(4)] * 20))

    def test_pin_and_picture_together(self):
        """Who wants the plain pin while a picture is being sent gets it when the picture is whole."""
        import neopixel_write
        pin, begun, held, failures = self.pin(board.D20), threading.Event(), [], []
        pin.switch_to_output()

        @devices._SPI
        def answer(*_):
            begun.set()
            time.sleep(0.05)
            held.append(self.holder(20))
            sim.sim_spi_loop(False, 1 if len(held) == 1 else 0)
        self.watch(answer)

        def write():
            try:
                neopixel_write.neopixel_write(pin, b"123")
            except Exception as error:
                failures.append(error)
        thread = threading.Thread(target=write)
        thread.start()
        begun.wait(5)
        pin.value = True
        thread.join()
        self.assertEqual((failures, held, self.holder(20), pin.value), ([], [piheader.BUS] * 2, piheader.APP, True))

        # Several first pictures at once
        self.watch(devices._SPI())
        for _ in range(20):
            pin.switch_to_output()
            barrier = threading.Barrier(4)
            threads = [threading.Thread(target=lambda: (barrier.wait(), write())) for _ in range(4)]
            for thread in threads: thread.start()
            for thread in threads: thread.join()
        self.assertEqual(failures, [])

    def test_ctrl_c(self):
        """In another Python, as a mistake here ends in waiting for ever. A handler that switches the strip off comes in the middle of a picture; usleep() is the strip, so that no
        Python runs below the driver."""
        code = """
import sys; sys.path.insert(0, %r)
import ctypes, os, signal, threading, time
import devices, simulation, piheader_start
piheader_start.begin()
sim, piheader = simulation.library, simulation.piheader
sim.sim_start()
import board, neopixel
def slow(microseconds): sim.sim_spi_device(1, ctypes.cast(ctypes.CDLL(None).usleep, devices._SPI), microseconds)
seen = []
def off(*_):
    seen.append(1); sim.sim_spi_loop(False, 0); %s
signal.signal(signal.SIGALRM, off)
strip = neopixel.NeoPixel(board.D20, 1)
slow(50000)
sim.sim_spi_loop(False, 1)          # the picture that is interrupted has a gap too, so it is sent again if there is still a pin for it
signal.setitimer(signal.ITIMER_REAL, 0.01)
strip.fill(1)
assert seen == [1]
assert piheader.look()[1][20].holder == %s

strip.pin.deinit()
strip = neopixel.NeoPixel(board.D20, 1)
thread = threading.Thread(target=strip.fill, args=(1,)); thread.start(); time.sleep(0.01)
child = os.fork()
if not child:
    try: strip.fill(2)
    except OSError as error: os._exit(7 if "fork" in str(error) else 8)
    os._exit(9)
assert os.waitstatus_to_exitcode(os.waitpid(child, 0)[1]) == 7
thread.join(); strip.fill(3); slow(None); sim.sim_spi_device(1, devices._SPI(), None)

# Ctrl-C while the bus is being opened: it is not lost.
def interrupt(): os.kill(os.getpid(), signal.SIGINT)
strip.pin.deinit()
strip = neopixel.NeoPixel(board.D20, 1)
call = ctypes.CFUNCTYPE(None)
sim.sim_at_call.argtypes = [ctypes.c_char_p, ctypes.c_uint32, ctypes.c_bool, ctypes.c_void_p]
raise_ = ctypes.CDLL(None).pause
signal.signal(signal.SIGALRM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt))
sim.sim_at_call(b"RP1SPIBus", 1, True, ctypes.cast(raise_, ctypes.c_void_p))
signal.setitimer(signal.ITIMER_REAL, 0.02)
try: strip.fill(1); raise SystemExit("not interrupted")
except KeyboardInterrupt: pass
strip.pin.deinit()
assert piheader.look()[1][20].holder == piheader.FREE
neopixel.NeoPixel(board.D20, 1).fill(4)
"""
        folder = os.path.dirname(os.path.abspath(__file__))
        for handler, holder in (("strip.fill(0)", "piheader.BUS"), ("strip.deinit()", "piheader.FREE")):
            with self.subTest(handler):
                BoardTests._elsewhere(self, code % (folder, handler, holder), BLINKA_SKIP_DEPENDENCY_CHECK="1")

    def test_over_spi(self):
        """neopixel_spi has the clock's pin and the others of the bus too. Its picture goes in one piece, also if it is long."""
        bus = self.spi_1()
        for count, more in ((2712, {}), (2607, {"reset_time": 2e-3})):
            with self.assertRaisesRegex(ValueError, f"too long: {count} LEDs with three"):
                self.neopixel_spi.NeoPixel_SPI(bus, count + 1, **more)
            strip = self.neopixel_spi.NeoPixel_SPI(bus, count, auto_write=False, **more)
            strip.fill(0x123456)
            before = sim.sim_transfers()
            strip.show()
            self.assertEqual((sim.sim_transfers() - before, sim.sim_spi_last_part(0).speed), (1, 5900000))
        self.neopixel_spi.NeoPixel_SPI(bus, 2).fill(0x123456)
        buffer = ctypes.create_string_buffer(piheader.SPI_BYTES)
        record = sim.sim_spi_last(buffer, len(buffer))
        for sheet in leds.SHEETS:
            self.assertEqual(leds.pictures(buffer.raw[:record.length], 5882352, sheet), [bytes([0x34, 0x12, 0x56]) * 2], sheet)
        strip = self.neopixel_spi.NeoPixel_SPI(bus, 1, reset_time=80e-6, frequency=6400000)
        self.assertEqual((len(strip._reset), strip._spi.baudrate), (64, 6400000), "who names them gets them")


class HookTests(BlinkaCase):
    """piheader_start's hooks and the programs of others"""

    def test_a_file_of_ones_own(self):
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            for text in ("def show(data): pass", "class NeoPixel:\n    def __init__(self, count): self.count = count\nassert NeoPixel(3).count == 3"):
                with open(os.path.join(folder, "neopixel.py"), "w") as file:
                    file.write(text)
                BoardTests._elsewhere(self, f"""
import sys; sys.path.insert(0, {folder!r})
import simulation, piheader_start
piheader_start.begin()
import neopixel
assert neopixel.__file__.startswith({folder!r})
if hasattr(neopixel, "NeoPixel"): neopixel.NeoPixel(3)
""", BLINKA_SKIP_DEPENDENCY_CHECK="1")

    def test_packages_in_a_zip_file(self):
        import shutil
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            for name in ("adafruit_platformdetect", "Adafruit_PureIO"):
                shutil.copytree(os.path.dirname(importlib.import_module(name).__file__), os.path.join(folder, "packages", name))
            path = shutil.make_archive(os.path.join(folder, "all"), "zip", os.path.join(folder, "packages"))
            for start in ("", "import simulation"):
                BoardTests._elsewhere(self, f"""
import sys; sys.path.insert(0, {path!r})
{start}
import piheader_start
piheader_start.begin()
import adafruit_platformdetect, Adafruit_PureIO.smbus, Adafruit_PureIO.spi
assert ".zip" in adafruit_platformdetect.__file__ and ".zip" in Adafruit_PureIO.spi.__file__
if {bool(start)} and sys.version_info >= (3, 10): assert adafruit_platformdetect.Detector().board.id == "RASPBERRY_PI_5"
""")

    def test_a_copy_made_by_fork(self):
        """Not a Raspberry Pi where the original is none, and one where it is."""
        for start, expected in (("", None), ("import simulation", "RASPBERRY_PI_5")):
            self.assertEqual(BoardTests._elsewhere(self, f"""
import os, sys
{start}
import piheader_start, smbus2
piheader_start.begin()
if os.fork(): sys.exit(os.waitstatus_to_exitcode(os.wait()[1]))
import adafruit_platformdetect
print(adafruit_platformdetect.Detector().board.id)
"""), f"{expected}\n")


class LibraryTests(BlinkaCase):
    """The expected numbers come from the makers' data sheets."""

    def test_bme680(self):
        """Registers that give 29.4 degrees, 34 % and 983.6 hPa by the formulas in Bosch's data sheet (BST-BME680-DS001, 3.3)."""
        bme680 = self.library("adafruit_bme680")
        contents = {0x02: "10", 0x1D: "80", 0x1F: "5c6300", 0x22: "7b8520", 0x25: "5400", 0x2A: "d3f6", 0x8A: "0064", 0x8E: "7c92", 0x94: "8813", 0xD0: "61", 0xE1: "400032", 0xE9: "0064"}
        devices.registers(0x77, {place: bytes.fromhex(data) for place, data in contents.items()})
        sensor = bme680.Adafruit_BME680_I2C(self.i2c())
        self.assertAlmostEqual(sensor.temperature, 29.40, delta=0.01)
        self.assertAlmostEqual(sensor.relative_humidity, 34.0, delta=0.01)
        self.assertAlmostEqual(sensor.pressure, 983.6, delta=0.01)
        self.assertEqual(sensor.gas, 100000)
        self.assertEqual((devices.register(0x77, 0xE0), devices.register(0x77, 0x72), devices.register(0x77, 0x74, 2)), (b"\xb6", b"\x02", b"\x8d\x08"))
        sim.sim_i2c_poke(0x77, 0xD0, b"\x60", 1)
        with self.assertRaises(RuntimeError):
            bme680.Adafruit_BME680_I2C(self.i2c())

    def test_bme280(self):
        basic = self.library("adafruit_bme280.basic")
        calibration = [27504, 26435, -1000, 36477, -10685, 3024, 2855, 140, -7, 15500, -14600, 6000]
        measured = (415148 << 4).to_bytes(3, "big") + (519888 << 4).to_bytes(3, "big") + b"\x6a\x00"
        devices.registers(0x77, {0xD0: b"\x60", 0x88: b"".join((value & 65535).to_bytes(2, "little") for value in calibration), 0xA1: b"\x4b",
                                 0xE1: bytes.fromhex("6a01001305001e"), 0xF7: measured})
        sensor = basic.Adafruit_BME280_I2C(self.i2c())
        self.assertAlmostEqual(sensor.temperature, 25.08, delta=0.01)
        self.assertAlmostEqual(sensor.pressure, 1006.53, delta=0.01)

    def test_ads1115(self):
        library = self.library("adafruit_ads1x15")
        channels = {4: 0x4000, 5: 0x2000, 6: 0x7FFF, 7: 0xFFFF, 0: 0xE000}

        def written(device):
            if device.place == 1:
                device.words[0] = channels[device.words[1] >> 12 & 7]
                device.words[1] |= 0x8000
        devices.add_i2c(0x48, devices.Words({0: 0, 1: 0x8583, 2: 0x8000, 3: 0x7FFF}, written))
        converter, pin = library.ADS1115(self.i2c()), library.ads1x15.Pin
        voltages = [library.AnalogIn(converter, place).voltage for place in (pin.A0, pin.A1, pin.A2, pin.A3)] + [library.AnalogIn(converter, pin.A0, pin.A1).voltage]
        for voltage, expected in zip(voltages, (2.048, 1.024, 4.095875, -0.000125, -1.024)):
            self.assertAlmostEqual(voltage, expected, places=6)

    def test_sht(self):
        sht31d, sht4x = self.library("adafruit_sht31d"), self.library("adafruit_sht4x")
        words = devices.sensirion(27857), devices.sensirion(22282), devices.sensirion(20972)
        device = devices.add_i2c(0x44, devices.Commands({b"\x24\x00": words[0] + words[1]}, 2))
        sensor = sht31d.SHT31D(self.i2c())
        self.assertAlmostEqual(sensor.temperature, 29.387, delta=0.001)
        self.assertAlmostEqual(sensor.relative_humidity, 34.0, delta=0.001)
        device.answers[b"\x24\x00"] = bytes(6)
        with self.assertRaisesRegex(RuntimeError, "CRC"):
            sensor.temperature
        devices.add_i2c(0x44, devices.Commands({b"\xfd": words[0] + words[2], b"\x89": words[0] + words[1]}, 1))
        temperature, humidity = sht4x.SHT4x(self.i2c()).measurements
        self.assertAlmostEqual(temperature, 29.387, delta=0.001)
        self.assertAlmostEqual(humidity, 34.0, delta=0.01)

    def test_servo_hat(self):
        servokit = self.library("adafruit_servokit")
        devices.registers(0x40, {})
        kit = servokit.ServoKit(channels=16, i2c=self.i2c())
        self.assertEqual(devices.register(0x40, 0xFE), b"\x79")             # 50 Hz
        for angle, expected in ((0, "00009900"), (90, "00003301"), (180, "0000cd01")):
            kit.servo[0].angle = angle
            kit.servo[15].angle = angle
            self.assertEqual((devices.register(0x40, 6, 4).hex(), devices.register(0x40, 0x42, 4).hex()), (expected, expected))

    def test_motor_hat(self):
        motorkit = self.library("adafruit_motorkit")
        from adafruit_motor import stepper
        devices.registers(0x60, {})
        kit = motorkit.MotorKit(i2c=self.i2c())
        kit.motor1.throttle = 0.5
        self.assertEqual([devices.register(0x60, 6 + 4 * channel, 4).hex() for channel in (8, 9, 10)], ["00100000", "0000ff07", "00000010"])
        self.assertEqual([kit.stepper2.onestep(style=stepper.SINGLE) for _ in range(4)], [16, 32, 48, 64])

    def test_trellis(self):
        trellis = self.library("adafruit_neotrellis.neotrellis").NeoTrellis
        device = devices.add_i2c(0x2E, devices.Seesaw({b"\x00\x01": b"\x55", b"\x00\x02": (3954 << 16 | 0x1234).to_bytes(4, "big"), b"\x10\x04": b"\x01", b"\x10\x10": b"\x03"}))
        pad, pressed = trellis(self.i2c()), []
        pad.activate_key(0, trellis.EDGE_RISING)
        pad.callbacks[0] = lambda event: pressed.append(event.number)
        pad.sync()
        pad.pixels[0] = (255, 0, 0)
        self.assertEqual(pressed, [0])
        self.assertIn((b"\x0e\x04", "000000ff00"), [(place, data[:5].hex()) for place, data in device.log])

    def test_card_reader(self):
        library = self.library("adafruit_pn532.i2c")
        device = devices.add_i2c(0x24, devices.PN532(bytes.fromhex("04a1b2c3")))
        reader = library.PN532_I2C(self.i2c())
        self.assertEqual((reader.firmware_version, reader.read_passive_target(timeout=1).hex()), ((50, 1, 6, 7), "04a1b2c3"))
        device.card = b""
        self.assertIsNone(reader.read_passive_target(timeout=0.1))

    def test_oled(self):
        ssd1306 = self.library("adafruit_ssd1306")
        image, draw = self.library("PIL.Image"), self.library("PIL.ImageDraw")
        device = devices.add_i2c(0x3C, devices.Display())
        display, picture = ssd1306.SSD1306_I2C(128, 64, self.i2c(), addr=0x3C), image.new("1", (128, 64))
        draw.Draw(picture).rectangle((0, 0, 9, 7), fill=255)
        display.image(picture)
        display.show()
        self.assertEqual((len(device.log[-1]), device.log[-1][:12].hex()), (1025, "40" + "ff" * 10 + "00"))

    def test_displayio(self):
        self.library("adafruit_displayio_ssd1306")
        import adafruit_displayio_ssd1306
        import displayio
        import i2cdisplaybus
        self.addCleanup(displayio.release_displays)
        displayio.release_displays()
        device = devices.add_i2c(0x3C, devices.Display())
        display = adafruit_displayio_ssd1306.SSD1306(i2cdisplaybus.I2CDisplayBus(self.i2c(), device_address=0x3C), width=128, height=32, auto_refresh=False)
        group, square, colors = displayio.Group(), displayio.Bitmap(8, 8, 2), displayio.Palette(2)
        square.fill(1)
        colors[1] = 0xFFFFFF
        group.append(displayio.TileGrid(square, pixel_shader=colors))
        display.root_group = group
        display.refresh()
        data = b"".join(write[1:] for write in device.log if write[0] == 0x40)
        self.assertEqual((len(data), data[:9].hex()), (512, "ff" * 8 + "00"))

    def test_color_display(self):
        """Its library selects the chip itself, on the pin that the bus could use for that."""
        st7789, image = self.library("adafruit_rgb_display.st7789"), self.library("PIL.Image")
        select, command, log = self.pin(board.CE0), self.pin(board.D25), []
        devices.add_spi(0, lambda number, data: log.append((number, piheader.look()[1][8].level, piheader.look()[1][25].level, data)))
        display = st7789.ST7789(self.spi(), cs=select, dc=command, rst=None, baudrate=24000000, width=135, height=240, x_offset=53, y_offset=40)
        log.clear()
        display.image(image.new("RGB", (135, 240), (255, 0, 0)))
        self.assertEqual({(number, selected) for number, selected, _, _ in log}, {(piheader.SPI_NO_SELECT, 0)})
        commands, data = [b"".join(sent for _, _, is_data, sent in log if is_data == kind) for kind in (0, 1)]
        self.assertEqual((commands.hex(), data[:8].hex(), data[8:]), ("2a2b2c", "003500bb00280117", b"\xf8\x00" * 135 * 240))

    def test_mcp3008(self):
        mcp3008, analog = self.library("adafruit_mcp3xxx.mcp3008"), self.library("adafruit_mcp3xxx.analog_in")
        values, select = [0, 512, 1023, 341, 0, 0, 0, 0], self.pin(board.D5)

        def answer(_, data):
            if piheader.look()[1][5].level == 0:
                value = values[data[1] >> 4 & 7]
                return bytes([0, value >> 8, value & 255])
        devices.add_spi(0, answer)
        converter = mcp3008.MCP3008(self.spi(), select)
        self.assertEqual([analog.AnalogIn(converter, channel).value for channel in range(4)], [0, 32800, 65535, 21845])

    def test_dotstar(self):
        strip, got = self.library("adafruit_dotstar"), []
        devices.add_spi(0, lambda select, data: got.append(data))
        with strip.DotStar(board.SCK, board.MOSI, 3, brightness=1.0, auto_write=False) as pixels:
            pixels[0], pixels[2] = (255, 0, 0), (0, 0, 255)
            pixels.show()
            self.assertTrue(got[-1].hex().startswith("00000000ff0000ffff000000ffff0000"), got[-1].hex())


if __name__ == "__main__":
    unittest.main()
