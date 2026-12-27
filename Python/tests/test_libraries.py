# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""Libraries that others wrote, unchanged, on our modules. Each is skipped where it is not installed."""
import gc
import importlib
import io
import os
import pty
import sys
import threading
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import simulation
from test_lgpio import eventually

sim = simulation.library

import piheader_start
piheader_start.begin()



def library(name):
    try:
        return importlib.import_module(name)
    except ImportError:
        return None


GPIO, gpiozero, bme280, luma, serial, pynmea2, st7789, inky = map(library, ("RPi.GPIO", "gpiozero", "bme280", "luma.core", "serial", "pynmea2", "st7789", "inky"))


@unittest.skipUnless(GPIO, "rpi-lgpio is not installed")
class RPiGPIOTests(unittest.TestCase):
    def setUp(self):
        sim.sim_start()
        GPIO.setmode(GPIO.BCM)
        self.addCleanup(GPIO.cleanup)

    def test_board(self):
        self.assertEqual(GPIO.RPI_INFO["TYPE"], "Pi 5 Model B")

    def test_led(self):
        GPIO.setup(17, GPIO.OUT, initial=1)
        self.assertEqual((GPIO.input(17), GPIO.gpio_function(17)), (1, GPIO.OUT))
        GPIO.output(17, 0)
        self.assertEqual(GPIO.input(17), 0)
        GPIO.cleanup()
        self.assertEqual(simulation.piheader.look()[1][17].holder, 0)

    def test_button_that_bounces(self):
        sim.sim_drive(4, 1)
        heard = []
        GPIO.setup(4, GPIO.IN, pull_up_down=GPIO.PUD_UP)
        GPIO.add_event_detect(4, GPIO.FALLING, callback=heard.append, bouncetime=20)
        simulation.play(4, [(0, 0), (500, 1), (500, 0), (500, 1), (500, 0)])
        self.assertTrue(eventually(lambda: heard))
        time.sleep(0.05)
        self.assertEqual(heard, [4])

    def test_short_press_with_a_long_bouncetime(self):
        """The most usual button of all."""
        sim.sim_drive(4, 1)
        heard = []
        GPIO.setup(4, GPIO.IN, pull_up_down=GPIO.PUD_UP)
        GPIO.add_event_detect(4, GPIO.FALLING, callback=heard.append, bouncetime=60)
        for count in (1, 2):
            simulation.play(4, [(0, 0), (500, 1), (500, 0), (15000, 1)])
            self.assertTrue(eventually(lambda: len(heard) == count))
            time.sleep(0.08)
            self.assertEqual(heard, [4] * count)

    def test_pwm(self):
        GPIO.setup(18, GPIO.OUT)
        pwm = GPIO.PWM(18, 1000)
        pwm.start(30)
        self.assertTrue(sim.sim_pwm(18, None))
        pwm.stop()
        self.assertFalse(sim.sim_pwm(18, None))


@unittest.skipUnless(gpiozero, "gpiozero is not installed")
class GpiozeroTests(unittest.TestCase):
    def setUp(self):
        # gpiozero's lock for its pins is not recursive: if Python tidies up while it is held, and finds an old factory, gpiozero waits for itself for ever.
        gc.collect()
        gc.disable()
        self.addCleanup(gc.enable)
        sim.sim_start()
        from piheader.gpiozero import HeaderFactory
        self.factory = gpiozero.Device.pin_factory = HeaderFactory()
        self.addCleanup(self.factory.close)

    def test_board(self):
        self.assertEqual(gpiozero.pi_info().model, "5B")

    def test_its_own_factories(self):
        """Many scripts for the Pi 5 choose one."""
        from gpiozero.pins.lgpio import LGPIOFactory
        factories = [LGPIOFactory, lambda: LGPIOFactory(chip=0)]
        if GPIO:
            from gpiozero.pins.rpigpio import RPiGPIOFactory
            factories.append(RPiGPIOFactory)
        for make in factories:
            factory = make()
            with gpiozero.LED(12, pin_factory=factory) as led:
                led.on()
                self.assertEqual(simulation.piheader.look()[1][12].level, 1)
                self.assertEqual(factory.board_info.model, "5B")
            factory.close()

    def test_led_and_button(self):
        sim.sim_drive(4, 1)
        with gpiozero.LED(17) as led, gpiozero.Button(4, bounce_time=0.01) as button:
            button.when_pressed, button.when_released = led.on, led.off
            sim.sim_drive(4, 0)
            self.assertTrue(eventually(lambda: led.is_lit and button.is_pressed))
            sim.sim_drive(4, 1)
            self.assertTrue(eventually(lambda: not led.is_lit and not button.is_pressed))

    def test_rotary_encoder(self):
        with gpiozero.RotaryEncoder(17, 27, max_steps=0) as encoder:
            for direction in (1, -1):
                start = encoder.steps
                for turn in range(1, 6):
                    for pin, level in (((17, 0), (27, 0), (17, 1), (27, 1)) if direction == 1 else ((27, 0), (17, 0), (27, 1), (17, 1))):
                        sim.sim_drive(pin, level)
                        time.sleep(0.002)
                    self.assertTrue(eventually(lambda: abs(encoder.steps - start) == turn), encoder.steps)
                self.assertEqual(abs(encoder.steps), 5 if direction == 1 else 0)

    def test_converter_on_the_usual_pins(self):
        """MCP3008() without any pins, on a board without the flash."""
        import warnings
        sim.sim_remove_flash()
        sim.sim_spi_loop(True, 0)
        with warnings.catch_warnings():
            warnings.simplefilter("error")          # it would say that it takes ordinary pins instead
            with gpiozero.MCP3008(channel=0) as converter:
                before = sim.sim_transfers()
                self.assertTrue(0 <= converter.value <= 1)
                self.assertGreater(sim.sim_transfers(), before)
                self.assertEqual(simulation.piheader.look()[1][10].holder, simulation.piheader.BUS)

    def test_pwm(self):
        with gpiozero.PWMLED(18) as led:
            led.value = 0.4
            self.assertEqual(led.value, 0.4)
            self.assertTrue(sim.sim_pwm(18, None))
        self.assertFalse(sim.sim_pwm(18, None))


@unittest.skipUnless(bme280, "RPi.bme280 is not installed")
class SensorTests(unittest.TestCase):
    def test_bme280(self):
        """The example of its documentation, with the numbers of the example in Bosch's data sheet: 25.08 degrees and 1006.53 hPa."""
        sim.sim_start()
        sim.sim_i2c_add(0x76, 64)
        calibration = [27504, 26435, -1000, 36477, -10685, 3024, 2855, 140, -7, 15500, -14600, 6000]
        pressure, temperature = (value << 4 for value in (415148, 519888))
        for place, data in ((0x88, b"".join((value & 0xffff).to_bytes(2, "little") for value in calibration)), (0xa1, b"\x4b"), (0xe1, b"\x6a\x01\x00\x13\x05\x00\x1e"),
                            (0xf7, pressure.to_bytes(3, "big") + temperature.to_bytes(3, "big") + b"\x6a\x00")):
            sim.sim_i2c_poke(0x76, place, data, len(data))
        import smbus2
        with smbus2.SMBus(1) as bus:
            data = bme280.sample(bus, 0x76, bme280.load_calibration_params(bus, 0x76))
        self.assertEqual((round(data.temperature, 2), round(data.pressure, 2)), (25.08, 1006.53))
        self.assertTrue(0 < data.humidity < 100, data.humidity)


@unittest.skipUnless(luma and library("luma.oled") and library("luma.lcd") and GPIO, "luma.oled, luma.lcd or rpi-lgpio is not installed")
class DisplayTests(unittest.TestCase):
    def setUp(self):
        sim.sim_start()

    def draw(self, device):
        from luma.core.render import canvas
        before = sim.sim_transfers()
        with canvas(device) as draw:
            draw.rectangle(device.bounding_box, outline="white", fill="red")
            draw.text((10, 10), "Hello World", fill="white")
        return sim.sim_transfers() - before

    def test_oled(self):
        from luma.core.interface.serial import i2c
        from luma.core.error import DeviceNotFoundError
        from luma.oled.device import ssd1306
        sim.sim_i2c_add(0x3c, 2000)
        device = ssd1306(i2c(port=1, address=0x3c))
        self.addCleanup(device.cleanup)
        self.assertGreater(self.draw(device), 0)
        self.assertRaises(DeviceNotFoundError, ssd1306, i2c(port=1, address=0x3d))

    def test_lcd_on_the_usual_pins(self):
        """Everything as in luma's documentation, on a board without the flash."""
        from luma.core.interface.serial import spi
        from luma.lcd.device import st7789
        sim.sim_remove_flash()
        device = st7789(spi())
        self.assertGreater(self.draw(device), 0)
        self.assertEqual([simulation.piheader.look()[1][pin].holder for pin in (8, 10, 18)], [simulation.piheader.BUS] * 2 + [simulation.piheader.APP])
        device.cleanup()

    def test_lcd(self):
        """On SPI1, with another pin for the backlight, as GPIO 18 is the bus's."""
        from luma.core.interface.serial import spi
        from luma.lcd.device import st7789
        device = st7789(spi(port=1, device=0, gpio_DC=24, gpio_RST=25, bus_speed_hz=40000000), gpio_LIGHT=12)
        self.assertGreater(self.draw(device), 0)
        self.assertEqual([simulation.piheader.look()[1][pin].holder for pin in (18, 20, 24)], [simulation.piheader.BUS] * 2 + [simulation.piheader.APP])
        device.cleanup()
        self.assertEqual([simulation.piheader.look()[1][pin].holder for pin in (18, 20, 24)], [0, 0, 0])


@unittest.skipUnless(serial and pynmea2, "pyserial or pynmea2 is not installed")
class SerialTests(unittest.TestCase):
    def test_gps_receiver(self):
        """The example of pynmea2's documentation. The port is a pseudo terminal, which macOS treats as it treats a serial port."""
        ours, theirs = pty.openpty()
        self.addCleanup(os.close, ours)
        self.addCleanup(os.close, theirs)
        with serial.Serial(os.ttyname(theirs), 9600, timeout=5.0) as port:
            lines = io.TextIOWrapper(io.BufferedRWPair(port, port))
            os.write(ours, b"$GPGGA,184353.07,1929.045,S,02410.506,E,1,04,2.6,100.00,M,-33.9,M,,0000*6D\r\n")
            message = pynmea2.parse(lines.readline())
            self.assertEqual((round(message.latitude, 4), round(message.longitude, 4), message.altitude), (-19.4841, 24.1751, 100.0))
            port.write(b"$PMTK220,1000*1F\r\n")
            self.assertEqual(os.read(ours, 100), b"$PMTK220,1000*1F\r\n")
            port.timeout = 0.05
            self.assertEqual(port.read(1), b"", "nothing more comes")
            lines.detach()


@unittest.skipUnless(st7789 and inky, "st7789 and inky are not installed")
class PimoroniTests(unittest.TestCase):
    """What Pimoroni makes stands on gpiod, gpiodevice and spidev."""

    def setUp(self):
        sim.sim_start()

    def holders(self, *pins):
        return [simulation.piheader.look()[1][pin].holder for pin in pins]

    def test_st7789(self):
        from PIL import Image
        for bus, select, command in ((1, 18, 25), (0, 8, 25), (0, 8, 9)):       # the last one is in the maker's examples: the bus's data in
            if bus == 0:
                sim.sim_remove_flash()
            display = st7789.ST7789(port=bus, cs=0, dc=command, backlight=13)
            before = sim.sim_transfers()
            display.display(Image.new("RGB", (240, 240), "red"))
            self.assertGreater(sim.sim_transfers(), before)
            self.assertEqual(self.holders(command, 13, select), [simulation.piheader.APP] * 2 + [simulation.piheader.BUS])
            del display
            gc.collect()
            self.assertEqual(self.holders(command, 13, select), [simulation.piheader.FREE] * 3)

    def test_e_paper(self):
        """It selects the display itself, and waits for an edge of the pin that says busy."""
        sim.sim_remove_flash()
        display = inky.InkyPHAT("black")
        display.set_pixel(0, 0, 1)
        end = threading.Event()

        def be_busy():
            while not end.is_set():
                for level in (1, 0):
                    sim.sim_drive(17, level)
                    time.sleep(0.02)
        thread = threading.Thread(target=be_busy)
        thread.start()
        try:
            display.show()
        finally:
            end.set()
            thread.join()
        self.assertGreater(sim.sim_transfers(), 0)

    def test_every_e_paper(self):
        """Some of the library's displays say no_cs = True, and some do not."""
        sizes = {"jd79661": (250, 122), "jd79668": (400, 300), "e673": (800, 480), "e640": (600, 400), "ssd1683": (400, 300), "ssd2683": (400, 300), "uc8159": (600, 448),
                 "ac073tc1a": (800, 480), "el133uf1": (1600, 1200)}
        for name, size in sizes.items():
            with self.subTest(name):
                sim.sim_start()
                sim.sim_remove_flash()
                display = importlib.import_module(f"inky.inky_{name}").Inky(resolution=size)
                display._busy_wait = lambda *_, **__: None
                before = sim.sim_transfers()
                display.setup()
                display._send_command(0x12)
                self.assertGreater(sim.sim_transfers(), before)
                del display
                gc.collect()

    def test_e_paper_in_a_callback(self):
        """A button of gpiozero that draws: what waits for the display must not be what calls the callbacks."""
        if not gpiozero:
            self.skipTest("gpiozero is not installed")
        import gpiod
        import gpiodevice
        from piheader.gpiozero import HeaderFactory
        factory = gpiozero.Device.pin_factory = HeaderFactory()
        self.addCleanup(factory.close)
        settings = gpiod.LineSettings(edge_detection=gpiod.line.Edge.FALLING)
        heard = []
        with gpiod.request_lines("/dev/gpiochip0", {27: settings}) as request, gpiozero.Button(4) as button:
            sim.sim_drive(27, 1)
            button.when_pressed = lambda: heard.append(gpiodevice.wait_for_edge(request, 27, 2))
            sim.sim_drive(4, 0)
            time.sleep(0.02)
            sim.sim_drive(27, 0)
            self.assertTrue(eventually(lambda: heard))
            self.assertEqual(heard[0].line_offset, 27)

    def test_flash(self):
        with self.assertRaisesRegex(SystemExit, "claimed by NVRAM flash"):
            inky.InkyPHAT("black").show()


if __name__ == "__main__":
    unittest.main()
