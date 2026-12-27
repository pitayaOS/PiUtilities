# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""pigpio.py, unchanged, and gpiozero with it, against our pigpiod on the simulated header. The debug build of pigpiod is beside PIHEADER_LIBRARY, or PIGPIOD names it.
Skipped where pigpio.py is not installed. pigpiod's own tests are in pigpiodTests."""
import contextlib
import errno
import importlib.util
import io
import os
import signal
import socket
import subprocess
import tempfile
import threading
import time
import unittest

SERVER = os.environ.get("PIGPIOD") or os.path.join(os.path.dirname(os.environ.get("PIHEADER_LIBRARY", "")), "pigpiod")
HAS_PIGPIO = importlib.util.find_spec("pigpio") is not None
if HAS_PIGPIO:
    import pigpio
# Wires from pin to pin, and what else pigpiod/main.swift sets up: a memory on I2C at 0x50, and SPI whose answer is what was sent
ENVIRONMENT = {**{name: value for name, value in os.environ.items() if not name.startswith("PIGPIO_")}, "PIGPIOD_SIMULATE": "17-27 6-13"}


def eventually(function):
    for _ in range(500):
        if function():
            return True
        time.sleep(0.01)
    return False


def free_port():
    """One that pigpiod takes, which goes to 32000 as on Linux"""
    for port in range(20000 + os.getpid() % 10000, 32000):
        with contextlib.suppress(OSError), socket.socket() as one:
            one.bind(("127.0.0.1", port))
            return port


@unittest.skipUnless(HAS_PIGPIO and os.path.exists(SERVER), "pigpio.py or the debug build of pigpiod is not there")
class PigpioCase(unittest.TestCase):
    options = ()

    def setUp(self):
        self.port, self.log = free_port(), []
        self.server = subprocess.Popen([SERVER, "-g", "-p", str(self.port), *self.options], env=ENVIRONMENT, stderr=subprocess.PIPE, text=True)
        self.addCleanup(self.end)
        self.assertIn(f"ready on port {self.port}", self.server.stderr.readline())
        self.reader = threading.Thread(target=lambda: self.log.extend(self.server.stderr))
        self.reader.start()

    def end(self):
        self.server.terminate()
        self.server.wait(10)
        self.reader.join()
        self.server.stderr.close()

    def connect(self):
        pi = pigpio.pi("localhost", self.port)
        self.assertTrue(pi.connected)
        self.stop_later(pi, pi.stop)
        return pi

    def stop_later(self, pi, stop):
        """Its thread has to be done before the server ends, or it prints an error."""
        def stop_safely():
            # pigpio.py's own race: if an edge comes just when stop() begins, its thread closes the socket before stop() has used it.
            try:
                stop()
            except OSError as error:
                if error.errno != errno.EBADF:
                    raise
                stop()
        self.addCleanup(pi._notify.join, 5)
        self.addCleanup(stop_safely)


class PigpioTests(PigpioCase):
    def test_connection(self):
        pi = self.connect()
        self.assertEqual((pi.get_pigpio_version(), pi.get_hardware_revision() >> 4 & 0xffff), (79, 0x0417))
        self.assertLess(pigpio.tickDiff(pi.get_current_tick(), pi.get_current_tick()), 1000000)

    def test_levels(self):
        pi = self.connect()
        pi.set_mode(17, pigpio.OUTPUT)
        pi.set_mode(27, pigpio.INPUT)
        pi.write(17, 1)
        self.assertEqual((pi.get_mode(17), pi.read(17), pi.read(27), pi.read_bank_1() >> 27 & 1), (pigpio.OUTPUT, 1, 1, 1))
        pi.clear_bank_1(1 << 17)
        self.assertEqual(pi.read(27), 0)

    def heard(self, pi, *arguments):
        """The edges that come from now on"""
        edges = []
        callback = pi.callback(*arguments, lambda pin, level, tick: edges.append((level, tick)))
        self.addCleanup(callback.cancel)
        return edges

    def test_a_button(self):
        """Pressed and let go: 17 is the finger."""
        pi = self.connect()
        pi.write(17, 1)
        pi.set_mode(27, pigpio.INPUT)
        pi.set_pull_up_down(27, pigpio.PUD_UP)
        both, falling, count = self.heard(pi, 27, pigpio.EITHER_EDGE), self.heard(pi, 27, pigpio.FALLING_EDGE), pi.callback(27, pigpio.FALLING_EDGE)
        for _ in range(3):
            pi.write(17, 0)
            time.sleep(0.01)
            pi.write(17, 1)
        self.assertTrue(eventually(lambda: len(both) >= 6))
        self.assertEqual(([level for level, _ in both], [level for level, _ in falling], count.tally()), ([0, 1] * 3, [0] * 3, 3))
        self.assertTrue(all(pigpio.tickDiff(both[place][1], both[place + 1][1]) >= 10000 for place in (0, 2, 4)))

    def test_wait_for_edge(self):
        pi = self.connect()
        pi.write(17, 0)
        pi.set_mode(27, pigpio.INPUT)
        self.assertFalse(pi.wait_for_edge(27, pigpio.RISING_EDGE, 0.05))
        threading.Timer(0.05, pi.write, (17, 1)).start()
        self.assertTrue(pi.wait_for_edge(27, pigpio.RISING_EDGE, 5))

    def test_watchdog(self):
        pi = self.connect()
        pi.set_mode(27, pigpio.INPUT)
        edges = self.heard(pi, 27, pigpio.EITHER_EDGE)
        pi.set_watchdog(27, 20)
        self.assertTrue(eventually(lambda: len(edges) >= 3))
        pi.set_watchdog(27, 0)
        self.assertEqual({level for level, _ in edges}, {pigpio.TIMEOUT})

    def test_events(self):
        pi, seen = self.connect(), []
        pi.event_callback(5, lambda event, tick: seen.append(event))
        pi.event_trigger(5)
        self.assertTrue(eventually(lambda: seen == [5]))

    def test_pwm_and_servo(self):
        pi = self.connect()
        self.assertEqual((pi.set_PWM_frequency(17, 1000), pi.set_PWM_range(17, 100)), (1000, 200))
        pi.set_mode(27, pigpio.INPUT)
        edges = self.heard(pi, 27, pigpio.EITHER_EDGE)
        pi.set_PWM_dutycycle(17, 25)
        self.assertEqual((pi.get_PWM_dutycycle(17), pi.get_PWM_frequency(17)), (25, 1000))
        self.assertTrue(eventually(lambda: len(edges) >= 20))
        pi.set_servo_pulsewidth(18, 1500)
        self.assertEqual(pi.get_servo_pulsewidth(18), 1500)
        pi.hardware_PWM(12, 38000, 330000)
        self.assertEqual((pi.get_PWM_frequency(12), pi.get_PWM_dutycycle(12)), (38000, 330000))

    def test_i2c(self):
        pi = self.connect()
        with self.assertRaisesRegex(pigpio.error, "I2C read failed"):
            pi.i2c_read_byte(pi.i2c_open(1, 0x51))
        device = pi.i2c_open(1, 0x50)
        pi.i2c_write_i2c_block_data(device, 0x10, [1, 2, 3])
        self.assertEqual(pi.i2c_read_i2c_block_data(device, 0x10, 3), (3, bytearray(b"\1\2\3")))
        self.assertEqual((pi.i2c_read_byte_data(device, 0x11), pi.i2c_read_word_data(device, 0x10)), (2, 0x0201))
        self.assertEqual(pi.i2c_zip(device, [7, 1, 0x11, 6, 2, 0]), (2, bytearray(b"\2\3")))
        pi.i2c_close(device)

    def test_spi(self):
        pi = self.connect()
        device = pi.spi_open(0, 1000000, 0)
        self.assertEqual((pi.spi_xfer(device, b"abc"), pi.spi_write(device, b"abc")), ((3, bytearray(b"abc")), 3))
        pi.spi_close(device)

    def test_what_is_not_possible_says_so(self):
        pi = self.connect()
        for text, function in (("unknown command", lambda: pi.wave_add_generic([pigpio.pulse(1, 0, 10)])), ("unknown command", lambda: pi.shell("ls")),
                               ("unknown command", lambda: pi.serial_open("/dev/ttyAMA0", 9600)), ("unknown command", lambda: pi.bb_serial_read_open(4, 9600)),
                               ("no permission", lambda: pi.set_mode(1, 1)), ("no permission", lambda: pi.file_open("/etc/passwd", pigpio.FILE_READ)),
                               ("GPIO not 0-53", lambda: pi.set_mode(54, 1)), ("mode not", lambda: pi.set_mode(4, 8)), ("level not 0-1", lambda: pi.write(4, 2)), ("pud not", lambda: pi.set_pull_up_down(4, 3)),
                               ("pulsewidth not", lambda: pi.set_servo_pulsewidth(4, 3000)), ("dutycycle not", lambda: pi.set_PWM_dutycycle(4, 256)), ("GPIO not 0-31", lambda: pi.set_watchdog(40, 10))):
            with self.subTest(text), self.assertRaises(pigpio.error) as caught:
                function()
            self.assertIn(text, str(caught.exception))
        self.assertTrue(eventually(lambda: any("Waves" in line for line in self.log)), self.log)

    def test_a_script_that_ends(self):
        """Its outputs stay, as on Linux: scripts that set a pin and end count on that."""
        first = pigpio.pi("localhost", self.port)
        first.write(17, 1)
        first.stop()
        pi = self.connect()
        self.assertEqual((pi.get_mode(17), pi.read(17)), (pigpio.OUTPUT, 1))


class GPIOZeroTests(PigpioCase):
    def setUp(self):
        if importlib.util.find_spec("gpiozero") is None:
            self.skipTest("gpiozero is not installed")
        super().setUp()
        from gpiozero.pins.pigpio import PiGPIOFactory
        self.factory = PiGPIOFactory("localhost", self.port)
        self.stop_later(self.factory.connection, self.factory.close)

    def test_devices(self):
        from gpiozero import LED, Button, PWMLED, Servo, MCP3008
        pressed = threading.Event()
        with LED(17, initial_value=True, pin_factory=self.factory) as finger, Button(27, pin_factory=self.factory) as button:
            button.when_pressed = pressed.set
            self.assertFalse(button.is_pressed)
            finger.off()
            self.assertTrue(pressed.wait(5))
            self.assertTrue(button.is_pressed)
        with PWMLED(18, pin_factory=self.factory) as led, Servo(12, pin_factory=self.factory) as servo:
            led.value = 0.25
            servo.mid()
            self.assertAlmostEqual(led.value, 0.25, places=2)
            self.assertAlmostEqual(servo.value, 0, places=2)
        with MCP3008(0, pin_factory=self.factory) as converter:
            self.assertGreaterEqual(converter.raw_value, 0)


class OptionTests(PigpioCase):
    options = ("-x", "0x0E")

    def test_the_mask(self):
        pi = self.connect()
        self.assertEqual(pi.write(2, 1), 0)
        with self.assertRaisesRegex(pigpio.error, "no permission"):
            pi.write(17, 1)


class ServerTests(PigpioCase):
    def test_who_may_come_in(self):
        """The finished program looks who it is: here nobody, as the client has gone before it could look."""
        self.server.send_signal(signal.SIGSTOP)
        with socket.create_connection(("127.0.0.1", self.port)) as client:
            client.sendall(bytes([26] + [0] * 15))
        self.server.send_signal(signal.SIGCONT)
        self.assertTrue(eventually(lambda: any("could not see whose" in line for line in self.log)), self.log)

    def run_server(self, *arguments, **variables):
        return subprocess.run([SERVER, *arguments], env={**ENVIRONMENT, **variables}, capture_output=True, text=True, timeout=30)

    def test_in_the_background(self):
        with tempfile.TemporaryDirectory() as home:
            port, log = free_port(), os.path.join(home, "Library/Logs/pigpiod.log")
            started = self.run_server("-p", str(port), HOME=home, CFFIXED_USER_HOME=home)
            found = subprocess.run(["/usr/bin/pgrep", "-f", f"pigpiod -p {port}$"], capture_output=True, text=True).stdout.split()
            try:
                self.assertEqual((started.returncode, started.stdout, started.stderr, len(found)), (0, "", "", 1))
                pi = pigpio.pi("localhost", port)
                self.assertTrue(pi.connected)                       # at once, as it was ready before the command ended
                pi.stop()
                with open(log) as file:
                    self.assertIn("ready on port", file.read())
                again = self.run_server("-p", str(port), HOME=home, CFFIXED_USER_HOME=home)
                self.assertEqual((again.returncode, "in use" in again.stderr), (1, True), again.stderr)
                self.assertEqual(os.getsid(int(found[0])), int(found[0]))           # the terminal may be closed
                with open(log) as file:
                    lines = file.read().splitlines()
                self.assertEqual([("ready" in line, "in use" in line) for line in lines], [(True, False), (False, True)], lines)      # nothing about sudo
            finally:
                for process in found:
                    os.kill(int(process), signal.SIGTERM)

    def test_with_everything_closed(self):
        """As some scripts start it: `pigpiod >&- 2>&-`"""
        with tempfile.TemporaryDirectory() as home:
            port = free_port()
            ran = subprocess.run(["/bin/sh", "-c", f'"{SERVER}" -p {port} <&- >&- 2>&-'], env={**ENVIRONMENT, "HOME": home, "CFFIXED_USER_HOME": home}, timeout=30)
            found = subprocess.run(["/usr/bin/pgrep", "-f", f"pigpiod -p {port}$"], capture_output=True, text=True).stdout.split()
            for process in found:
                os.kill(int(process), signal.SIGTERM)
            self.assertEqual((ran.returncode, len(found)), (0, 1))

    def test_without_a_header(self):
        environment = {name: value for name, value in ENVIRONMENT.items() if name != "PIGPIOD_SIMULATE"}
        ran = subprocess.run([SERVER, "-g", "-p", str(free_port())], env=environment, capture_output=True, text=True, timeout=30)
        self.assertEqual((ran.returncode, "driver" in ran.stderr), (1, True), ran.stderr)

    def test_the_variable_for_the_port(self):
        self.assertIn("in use", self.run_server("-g", "-p", "1024", PIGPIO_PORT=str(self.port)).stderr)

    def test_when_nobody_is_there(self):
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertFalse(pigpio.pi("localhost", free_port()).connected)


if __name__ == "__main__":
    unittest.main()
