# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""python3 -m unittest, with a debug build's libPiHeader in PIHEADER_LIBRARY."""
import concurrent.futures
import contextlib
import gc
import io
import os
import pty
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import simulation
import lgpio

sim = simulation.library


def eventually(is_so, seconds=3):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if is_so():
            return True
        time.sleep(0.001)
    return bool(is_so())            # once more: on a busy Mac this thread may have had no turn until now


class Test(unittest.TestCase):
    def setUp(self):
        sim.sim_start()
        lgpio.exceptions = True
        self.chip = lgpio.gpiochip_open(0)

    def tearDown(self):
        lgpio.exceptions = True
        with contextlib.suppress(lgpio.error):
            lgpio.gpiochip_close(self.chip)

    def pin(self, number):
        error, pins = lgpio._ph.look()
        self.assertEqual(error, 0)
        return pins[number]

    def fails(self, code, function, *arguments):
        """With exceptions, and without them as a number."""
        with self.assertRaises(lgpio.error) as caught:
            function(*arguments)
        self.assertTrue(caught.exception.value.startswith(lgpio._TEXTS[code]), caught.exception.value)
        lgpio.exceptions = False
        result = function(*arguments)
        lgpio.exceptions = True
        self.assertEqual(result[0] if isinstance(result, list) else result, code)
        return caught.exception.value


class GPIOTests(Test):
    def test_modes(self):
        self.assertEqual(lgpio.gpio_get_mode(self.chip, 17), 0x10000)
        self.assertEqual(lgpio.gpio_claim_input(self.chip, 17, lgpio.SET_PULL_UP), 0)
        self.assertEqual(lgpio.gpio_get_mode(self.chip, 17), 1 | 32 | 256 | 0x10000)
        self.assertEqual(self.pin(17).pull, 2)
        lgpio.gpio_claim_output(self.chip, 17, 1, lgpio.SET_PULL_NONE)
        self.assertEqual(lgpio.gpio_get_mode(self.chip, 17), 1 | 2 | 128 | 512)
        lgpio.gpio_claim_alert(self.chip, 17, lgpio.FALLING_EDGE)
        self.assertEqual(lgpio.gpio_get_mode(self.chip, 17), 1 | 1024 | 0x10000 | 262144)
        lgpio.gpio_free(self.chip, 17)
        self.assertEqual(lgpio.gpio_get_mode(self.chip, 17), 0x10000)
        self.assertEqual(self.pin(17).function, 31, "as it was")
        self.assertEqual(lgpio.gpio_get_mode(self.chip, 9) & 1, 1, "macOS has it")

    def test_what_lgpio_does_without_saying_so(self):
        sim.sim_drive(5, 1)
        self.assertEqual(lgpio.gpio_read(self.chip, 5), 1)
        self.assertTrue(lgpio.gpio_get_mode(self.chip, 5) & 256, "reading claims")
        lgpio.gpio_write(self.chip, 5, 1)
        self.assertTrue(lgpio.gpio_get_mode(self.chip, 5) & 512, "writing makes it an output")
        lgpio.gpio_claim_output(self.chip, 5, 0)
        self.assertEqual(lgpio.gpio_read(self.chip, 5), 1, "an output stays as it is")
        lgpio.gpio_claim_input(self.chip, 6, lgpio.SET_PULL_UP)
        lgpio.gpio_claim_input(self.chip, 6, lgpio.SET_PULL_DOWN)
        self.assertEqual(lgpio.gpio_read(self.chip, 6), 1, "and so does an input")

    def test_errors_say_why(self):
        sim.sim_occupy(17, b"blink")
        self.assertIn("GPIO17 is in use by blink (process 4321).", self.fails(lgpio.GPIO_BUSY, lgpio.gpio_claim_output, self.chip, 17))
        self.fails(lgpio.GPIO_NOT_ALLOCATED, lgpio.gpio_free, self.chip, 17)
        for number in (28, -1):
            self.fails(lgpio.BAD_GPIO_NUMBER, lgpio.gpio_read, self.chip, number)
        self.fails(lgpio.CANNOT_OPEN_CHIP, lgpio.gpiochip_open, 1)
        self.fails(lgpio.BAD_HANDLE, lgpio.gpio_read, 77, 4)
        self.assertEqual(self.fails(lgpio.BAD_HANDLE, lgpio.gpio_get_chip_info, 77), "unknown handle")
        sim.sim_refuse(True)
        self.assertIn("sudo", self.fails(lgpio.NO_PERMISSIONS, lgpio.gpio_claim_input, self.chip, 4))
        sim.sim_refuse(False)
        sim.sim_driver_away(True)
        self.assertIn("driver RP1Header is not loaded", self.fails(lgpio.CANNOT_OPEN_CHIP, lgpio.gpiochip_open, 0))
        sim.sim_driver_away(False)
        self.assertEqual(lgpio.error_text(-79), "GPIO busy")
        self.assertEqual(lgpio.error_text(-4000), "unknown error")

    def test_chips(self):
        self.assertEqual(lgpio.gpio_get_chip_info(self.chip), [0, 28, "gpiochip0", "pinctrl-rp1"])
        other = lgpio.gpiochip_open(4)
        lgpio.gpio_claim_output(self.chip, 17)
        self.fails(lgpio.GPIO_BUSY, lgpio.gpio_claim_input, other, 17)
        lgpio.gpio_claim_output(other, 18)
        lgpio.gpiochip_close(self.chip)
        self.assertEqual((self.pin(17).holder, self.pin(18).holder), (0, 1), "only its own")
        lgpio.gpiochip_close(other)
        self.fails(lgpio.BAD_HANDLE, lgpio.gpiochip_close, other)

    def test_groups(self):
        pins = [22, 5, 6]
        lgpio.group_claim_output(self.chip, pins, [1, 0])
        self.assertEqual([self.pin(pin).level for pin in pins], [1, 0, 0])
        self.assertEqual(lgpio.group_write(self.chip, 22, 0b110, 0b011), 3)
        self.assertEqual(lgpio.group_read(self.chip, 22), [3, 0b010])
        self.fails(lgpio.NOT_GROUP_LEADER, lgpio.group_write, self.chip, 5, 1)
        self.fails(lgpio.NOT_GROUP_LEADER, lgpio.gpio_free, self.chip, 5)
        self.fails(lgpio.GPIO_BUSY, lgpio.gpio_claim_input, self.chip, 5)
        self.fails(lgpio.INVALID_GROUP_ALERT, lgpio.gpio_claim_alert, self.chip, 5, lgpio.BOTH_EDGES)
        lgpio.gpio_write(self.chip, 6, 1)
        self.assertEqual(lgpio.group_read(self.chip, 22)[1], 0b110)
        lgpio.group_free(self.chip, 22)
        self.assertEqual([self.pin(pin).holder for pin in pins], [0, 0, 0])
        lgpio.gpio_claim_input(self.chip, 5)
        self.fails(lgpio.GPIO_BUSY, lgpio.group_claim_input, self.chip, pins)
        self.assertEqual(self.pin(22).holder, 0, "all or none")

    def test_active_low_and_open_drain(self):
        lgpio.gpio_claim_output(self.chip, 17, 1, lgpio.SET_ACTIVE_LOW)
        self.assertEqual((self.pin(17).level, lgpio.gpio_read(self.chip, 17)), (0, 1))
        lgpio.gpio_write(self.chip, 17, 0)
        self.assertEqual((self.pin(17).level, lgpio.gpio_read(self.chip, 17)), (1, 0))
        lgpio.gpio_claim_output(self.chip, 5, 1, lgpio.SET_OPEN_DRAIN | lgpio.SET_PULL_UP)
        self.assertEqual((self.pin(5).output, self.pin(5).level), (0, 1), "it does not drive high")
        lgpio.gpio_write(self.chip, 5, 0)
        self.assertEqual((self.pin(5).output, self.pin(5).level), (1, 0))
        self.assertEqual(lgpio.tx_pwm(self.chip, 5, 1000, 50), 9)
        self.assertEqual(sim.ph_pwm_kind(5), 0, "the library would drive both levels")
        self.assertTrue(eventually(lambda: self.pin(5).output == 0) and eventually(lambda: self.pin(5).output == 1))
        lgpio.tx_pwm(self.chip, 5, 0, 0)

    def test_numbers_of_a_gpio_that_is_busy(self):
        """As the original has them, and the text says who has it."""
        sim.sim_occupy(5, b"blink")
        for code, function, arguments in [
            (lgpio.GPIO_BUSY, lgpio.gpio_claim_input, ()), (lgpio.GPIO_BUSY, lgpio.gpio_write, (1,)), (lgpio.GPIO_NOT_ALLOCATED, lgpio.gpio_read, ()),
            (lgpio.BAD_EVENT_REQUEST, lgpio.gpio_claim_alert, (3,)), (lgpio.GPIO_NOT_AN_OUTPUT, lgpio.tx_pwm, (100, 50)),
            (lgpio.GPIO_NOT_AN_OUTPUT, lgpio.tx_wave, ([lgpio.pulse(1, 1, 10)],)),
        ]:
            self.assertIn("blink", self.fails(code, function, self.chip, 5, *arguments))

    def test_handles_are_true(self):
        self.assertGreater(self.chip, 0)

    def test_the_driver_ends(self):
        """Everything is free again, and can be claimed anew."""
        lgpio.gpio_claim_output(self.chip, 17, 1)
        lgpio.gpio_claim_input(self.chip, 5, lgpio.SET_PULL_UP)
        lgpio.tx_pwm(self.chip, 22, 100, 50)
        lgpio.tx_pulse(self.chip, 23, 500, 500, 0, 100000)
        sim.sim_restart_driver()
        with contextlib.suppress(lgpio.error):
            lgpio.gpio_get_mode(self.chip, 17)      # somebody has to notice it
        self.assertEqual([lgpio.tx_busy(self.chip, pin, 0) for pin in (22, 23)], [0, 0])
        self.fails(lgpio.GPIO_NOT_ALLOCATED, lgpio.gpio_free, self.chip, 22)
        lgpio.gpio_claim_output(self.chip, 17, 1)
        lgpio.gpio_claim_input(self.chip, 5, lgpio.SET_PULL_UP)
        self.assertEqual((self.pin(17).level, lgpio.gpio_read(self.chip, 5)), (1, 1))
        lgpio.tx_pwm(self.chip, 22, 100, 50)
        lgpio.gpiochip_close(self.chip)
        self.assertEqual([self.pin(pin).holder for pin in (5, 17, 22)], [0, 0, 0])

    def test_a_claim_is_the_first_to_notice_the_end(self):
        """It is a new claim then, and stays one."""
        # Before the first alert, whose thread would notice it sooner.
        sim.sim_restart_driver()
        lgpio.gpio_claim_output(self.chip, 5, 1)
        lgpio.gpio_write(self.chip, 5, 0)
        self.assertEqual((self.pin(5).holder, self.pin(5).level), (1, 0), "nobody had it before")
        lgpio.tx_pwm(self.chip, 27, 100, 50)
        lgpio.gpio_claim_output(self.chip, 17, 0)
        sim.sim_restart_driver()
        heard = []
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
        self.addCleanup(lgpio.callback(self.chip, 27, func=lambda *all: heard.append(all)).cancel)
        lgpio.gpio_set_debounce_micros(self.chip, 27, 0)
        sim.sim_drive(27, 1)
        self.assertTrue(eventually(lambda: heard), "it is still watched")
        lgpio.gpio_free(self.chip, 27)
        self.assertEqual(self.pin(27).holder, 0)
        for claim in (lambda: lgpio.gpio_claim_output(self.chip, 17, 1), lambda: lgpio.gpio_claim_input(self.chip, 17, lgpio.SET_PULL_UP)):
            lgpio.gpio_free(self.chip, 17) if self.pin(17).holder else None
            claim()
            sim.sim_restart_driver()
            claim()
            self.assertEqual((self.pin(17).holder, self.pin(17).level), (1, 1), "claimed and set again at once")
            sim.sim_restart_driver()
            sim.sim_driver_away(True)
            self.assertRaises(lgpio.error, claim)
            sim.sim_driver_away(False)

    def test_notes_from_before_the_end(self):
        """They are no reason to refuse a claim when nobody has noticed the end of the driver yet."""
        other = lgpio.gpiochip_open(0)
        self.addCleanup(lgpio.gpiochip_close, other)
        lgpio.group_claim_output(self.chip, [5, 6], [1, 1])
        lgpio.gpio_claim_output(self.chip, 17, 1)
        for claim in (lambda: lgpio.group_claim_output(self.chip, [5, 6], [1, 1]), lambda: lgpio.gpio_claim_input(self.chip, 5),
                      lambda: lgpio.gpio_claim_output(other, 17, 1)):
            self.assertRaises(lgpio.error, claim)
            sim.sim_restart_driver()
            claim()
            lgpio.gpiochip_close(self.chip)
            self.chip = lgpio.gpiochip_open(0)
            lgpio.gpio_free(other, 17) if self.pin(17).holder else None
            lgpio.group_claim_output(self.chip, [5, 6], [1, 1])
            lgpio.gpio_claim_output(self.chip, 17, 1)
        sim.sim_restart_driver()
        lgpio.gpio_claim_alert(self.chip, 6, lgpio.BOTH_EDGES)

    def test_interrupted_while_it_forgets(self):
        lgpio.gpio_claim_output(self.chip, 17, 0)
        sim.sim_restart_driver()
        lgpio._ph.look()
        with mock.patch.object(type(lgpio._objects[self.chip & 0xffff].lines[0]), "clear", side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
            lgpio.gpio_get_mode(self.chip, 5)
        lgpio.gpio_write(self.chip, 17, 1)
        self.assertEqual((self.pin(17).holder, self.pin(17).level), (1, 1))

    def test_interrupted_signals(self):
        """After Ctrl-C a signal can always be stopped."""
        before = signal.signal(signal.SIGALRM, signal.default_int_handler)
        self.addCleanup(signal.signal, signal.SIGALRM, before)
        for round in range(3000):
            try:
                signal.setitimer(signal.ITIMER_REAL, 0.00002 + round % 100 * 0.000003)
                while True:
                    lgpio.tx_pwm(self.chip, 22, 1000, 50)
                    lgpio.tx_pwm(self.chip, 22, 1000, 20)
                    lgpio.tx_pwm(self.chip, 22, 0, 0) if round % 2 else None
            except KeyboardInterrupt:
                pass
            while sys.version_info < (3, 10) and lgpio._lock._is_owned():
                lgpio._lock.release()
            is_noted = lgpio.tx_busy(self.chip, 22, lgpio.TX_PWM)
            if is_noted:
                lgpio.tx_pwm(self.chip, 22, 0, 0)
            self.assertEqual((lgpio._ph.library.ph_pwm_kind(22), lgpio.tx_busy(self.chip, 22, lgpio.TX_PWM)), (0, 0), f"round {round}, noted: {is_noted}")
        lgpio.tx_pwm(self.chip, 22, 1000, 50)
        self.assertNotEqual(lgpio._ph.library.ph_pwm_kind(22), 0)

    def test_interrupted_in_the_middle(self):
        """Ctrl-C comes wherever it wants. Freeing or claiming again has to work then."""
        before = signal.signal(signal.SIGALRM, signal.default_int_handler)
        self.addCleanup(signal.signal, signal.SIGALRM, before)
        interruptions = 0
        for round in range(1500):
            try:
                signal.setitimer(signal.ITIMER_REAL, 0.00002 + round % 50 * 0.000004)
                while True:
                    lgpio.gpio_claim_output(self.chip, 17, 1)
                    lgpio.gpio_free(self.chip, 17)
            except KeyboardInterrupt:
                interruptions += 1
            # In Python 3.9 Ctrl-C can come between a lock and its "with", for every lock there is, and then it stays locked.
            while sys.version_info < (3, 10) and lgpio._lock._is_owned():
                lgpio._lock.release()
            if round % 2:
                lgpio.gpio_claim_output(self.chip, 17, 1)
                lgpio.gpio_write(self.chip, 17, 1)
                self.assertEqual(self.pin(17).holder, 1)
            with contextlib.suppress(lgpio.error):
                lgpio.gpio_free(self.chip, 17)
            self.assertEqual(self.pin(17).holder, 0)
        self.assertEqual(interruptions, 1500)


class SignalTests(Test):
    def test_pwm(self):
        self.assertEqual(lgpio.tx_pwm(self.chip, 18, 1000, 25), 9)
        signal = (simulation.ctypes.c_uint64 * 3)()
        self.assertTrue(sim.sim_pwm(18, signal), "the hardware does it")
        self.assertEqual(list(signal)[:2], [1000000, 250000])
        self.assertEqual(lgpio.tx_pwm(self.chip, 18, 2000, 50), 8)
        sim.sim_pwm(18, signal)
        self.assertEqual(list(signal)[:2], [500000, 250000])
        self.assertEqual((lgpio.tx_busy(self.chip, 18, lgpio.TX_PWM), lgpio.tx_busy(self.chip, 18, lgpio.TX_WAVE)), (1, 0))
        lgpio.tx_pwm(self.chip, 18, 0, 0)
        self.assertFalse(sim.sim_pwm(18, None))
        self.assertEqual((lgpio.tx_busy(self.chip, 18, 0), lgpio.gpio_read(self.chip, 18)), (0, 0))
        self.fails(lgpio.BAD_PWM_MICROS, lgpio.tx_pwm, self.chip, 18, 0, 0)
        lgpio.tx_pwm(self.chip, 18, 100, 100)
        lgpio.tx_pwm(self.chip, 18, 0, 0)
        self.assertEqual(lgpio.gpio_read(self.chip, 18), 1, "a steady level stays")
        lgpio.tx_pwm(self.chip, 17, 100, 50)
        self.assertEqual(sim.ph_pwm_kind(17), 2)
        lgpio.gpio_claim_input(self.chip, 17)
        self.assertEqual((sim.ph_pwm_kind(17), lgpio.tx_busy(self.chip, 17, 0)), (0, 0))

    def test_limits(self):
        for code, function, arguments in [
            (lgpio.BAD_PWM_FREQ, lgpio.tx_pwm, (0.05, 50)), (lgpio.BAD_PWM_FREQ, lgpio.tx_pwm, (10001, 50)), (lgpio.BAD_PWM_DUTY, lgpio.tx_pwm, (100, 101)),
            (lgpio.BAD_SERVO_FREQ, lgpio.tx_servo, (1500, 30)), (lgpio.BAD_SERVO_WIDTH, lgpio.tx_servo, (400,)), (lgpio.BAD_PWM_MICROS, lgpio.tx_pulse, (4, 4)),
        ]:
            self.fails(code, function, self.chip, 17, *arguments)
        lgpio.tx_servo(self.chip, 18, 1500)
        signal = (simulation.ctypes.c_uint64 * 3)()
        sim.sim_pwm(18, signal)
        self.assertEqual(list(signal)[:2], [20000000, 1500000])

    def count_rises(self, pin, expected):
        sim.sim_connect(pin, 27)
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.RISING_EDGE)
        return lgpio.callback(self.chip, 27)

    def test_a_number_of_pulses(self):
        """Stepper motors count them."""
        counter = self.count_rises(22, 25)
        self.assertEqual(lgpio.tx_pulse(self.chip, 22, 200, 300, 0, 20), 9)
        self.assertEqual(lgpio.tx_pulse(self.chip, 22, 200, 300, 0, 5), 8)
        self.assertEqual(lgpio.tx_room(self.chip, 22, lgpio.TX_PWM), 8)
        self.assertTrue(eventually(lambda: not lgpio.tx_busy(self.chip, 22, lgpio.TX_PWM)))
        self.assertTrue(eventually(lambda: counter.tally() == 25), counter.tally())
        time.sleep(0.02)
        self.assertEqual((counter.tally(), lgpio.gpio_read(self.chip, 22)), (25, 0))

    def test_queue(self):
        for room in range(9, -1, -1):
            self.assertEqual(lgpio.tx_pulse(self.chip, 22, 20000, 20000, 0, 50), room)
        self.fails(lgpio.TX_QUEUE_FULL, lgpio.tx_pulse, self.chip, 22, 20000, 20000, 0, 50)
        lgpio.tx_pulse(self.chip, 22, 0, 0)
        self.assertEqual(lgpio.tx_room(self.chip, 22, lgpio.TX_PWM), 10)

    def test_endless_after_counted_and_back(self):
        lgpio.tx_pulse(self.chip, 22, 500, 500, 0, 3)
        lgpio.tx_pulse(self.chip, 22, 300, 700)
        self.assertTrue(eventually(lambda: sim.ph_pwm_kind(22) == 2), "the library goes on")
        lgpio.tx_pulse(self.chip, 22, 500, 500, 0, 3)
        self.assertEqual(sim.ph_pwm_kind(22), 0)
        self.assertTrue(eventually(lambda: not lgpio.tx_busy(self.chip, 22, lgpio.TX_PWM)))

    def test_what_the_library_cannot(self):
        """Too fast for its thread, so Python does it as well as it can, also after another signal."""
        self.assertEqual(lgpio.tx_pulse(self.chip, 17, 25, 25), 9)
        self.assertEqual((sim.ph_pwm_kind(17), lgpio.tx_busy(self.chip, 17, 0)), (0, 1))
        self.assertEqual(lgpio.tx_pulse(self.chip, 17, 5000, 5000), 8)
        self.assertTrue(eventually(lambda: sim.ph_pwm_kind(17) == 2), "and back")
        self.assertEqual(lgpio.tx_pulse(self.chip, 17, 25, 25), 8)
        self.assertEqual(sim.ph_pwm_kind(17), 0)
        counter = self.count_rises(22, 0)
        lgpio.tx_pulse(self.chip, 22, 20, 30, 0, 2000)      # it must not be over before the next call, however busy the Mac is
        self.assertEqual(lgpio.tx_pulse(self.chip, 22, 20, 30), 8)
        self.assertTrue(eventually(lambda: counter.tally() > 2050))
        lgpio.tx_pulse(self.chip, 22, 0, 0)
        self.assertEqual(lgpio.tx_busy(self.chip, 22, 0), 0)

    def test_interrupted_before_the_thread(self):
        """The next signal has to be made, and nothing seems to run."""
        for name in ("Thread", "Thread.start"):
            for is_second in (False, True):
                lgpio.tx_pulse(self.chip, 22, 500, 500) if is_second else None
                if is_second:       # its thread hands it over to the library, and ends
                    lgpio.tx_pulse(self.chip, 22, 100, 100, 0, 3)
                    lgpio.tx_pulse(self.chip, 22, 500, 500)
                    self.assertTrue(eventually(lambda: sim.ph_pwm_kind(22)))
                with mock.patch(f"lgpio.threading.{name}", side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
                    lgpio.tx_pulse(self.chip, 22, 100, 100, 0, 3)
                self.assertEqual(lgpio.tx_busy(self.chip, 22, 0), 0, (name, is_second))
                counter = self.count_rises(22, 0)
                lgpio.tx_pulse(self.chip, 22, 100, 100, 0, 3)
                self.assertTrue(eventually(lambda: not lgpio.tx_busy(self.chip, 22, 0)))
                self.assertTrue(eventually(lambda: counter.tally() == 3), (name, is_second, counter.tally()))
                counter.cancel()

    def test_stopped_in_the_pulse(self):
        """Also what a thread of Python makes is low then."""
        for cycles, flags in ((1000, 0), (0, lgpio.SET_OPEN_SOURCE)):
            lgpio.gpio_claim_output(self.chip, 22, 0, flags)
            lgpio.tx_pulse(self.chip, 22, 200000, 200000, 0, cycles)
            self.assertTrue(eventually(lambda: self.pin(22).level == 1))
            lgpio.tx_pulse(self.chip, 22, 0, 0)
            self.assertEqual((self.pin(22).output and self.pin(22).level, lgpio.tx_busy(self.chip, 22, 0)), (0, 0))
            lgpio.gpio_free(self.chip, 22)

    def test_wave(self):
        counter = self.count_rises(5, 3)
        lgpio.group_claim_output(self.chip, [22, 5])
        steps = [lgpio.pulse(0b10, 0b11, 300), lgpio.pulse(0b01, 0b11, 300)] * 3
        self.assertEqual(lgpio.tx_wave(self.chip, 22, steps), 9)
        self.assertTrue(eventually(lambda: not lgpio.tx_busy(self.chip, 22, lgpio.TX_WAVE)))
        self.assertTrue(eventually(lambda: counter.tally() == 3), counter.tally())
        self.assertEqual(lgpio.group_read(self.chip, 22)[1], 0b01)


class AlertTests(Test):
    def setUp(self):
        super().setUp()
        self.heard = []
        self.addCleanup(lgpio._notify_thread.callbacks.clear)

    def hear(self, chip, gpio, level, tick):
        self.heard.append((gpio, level, tick))

    def levels(self):
        return [level for _, level, _ in self.heard]

    def test_edges_and_times(self):
        before = time.monotonic_ns()
        for edges, expected in [(lgpio.BOTH_EDGES, [1, 0]), (lgpio.RISING_EDGE, [1]), (lgpio.FALLING_EDGE, [0])]:
            self.heard.clear()
            sim.sim_drive(27, 0)
            lgpio.gpio_claim_alert(self.chip, 27, edges)
            callback = lgpio.callback(self.chip, 27, func=self.hear)
            sim.sim_drive(27, 1)
            sim.sim_drive(27, 0)
            self.assertTrue(eventually(lambda: len(self.heard) == len(expected)))
            callback.cancel()
            self.assertEqual(self.levels(), expected)
        self.assertTrue(before < self.heard[0][2] <= time.monotonic_ns(), "the clock of time.monotonic()")

    def test_active_low(self):
        sim.sim_drive(27, 1)
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.RISING_EDGE, lgpio.SET_ACTIVE_LOW)
        lgpio.callback(self.chip, 27, func=self.hear)
        sim.sim_drive(27, 0)
        sim.sim_drive(27, 1)
        self.assertTrue(eventually(lambda: self.heard))
        time.sleep(0.01)
        self.assertEqual(self.levels(), [1])

    def test_merged(self):
        """A pulse that the driver tells in one event is there and back again."""
        sim.sim_drive(27, 0)
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
        lgpio.callback(self.chip, 27, func=self.hear)
        sim.sim_merge(27, 0, 1)
        sim.sim_merge(27, 1, 1)
        self.assertTrue(eventually(lambda: len(self.heard) == 5))
        self.assertEqual(self.levels(), [1, 0, 1, 0, 1])

    def test_debounce(self):
        sim.sim_drive(27, 1)
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
        lgpio.gpio_set_debounce_micros(self.chip, 27, 20000)
        lgpio.callback(self.chip, 27, func=self.hear)
        begin = time.monotonic_ns()
        simulation.play(27, [(0, 0), (1000, 1), (1000, 0), (1000, 1), (1000, 0)])
        self.assertTrue(eventually(lambda: self.heard))
        time.sleep(0.03)
        self.assertEqual(self.levels(), [0])
        self.assertGreaterEqual(self.heard[0][2] - begin, 24000000, "the time is when it was steady")
        self.fails(lgpio.BAD_DEBOUNCE_MICS, lgpio.gpio_set_debounce_micros, self.chip, 27, 5000001)

    def test_short_pulse_and_one_edge(self):
        """If only one edge is wanted, the other does not count, however soon it comes."""
        for edge, level in [(lgpio.RISING_EDGE, 1), (lgpio.FALLING_EDGE, 0)]:
            self.heard.clear()
            sim.sim_drive(27, 1 - level)
            lgpio.gpio_claim_alert(self.chip, 27, edge)
            lgpio.gpio_set_debounce_micros(self.chip, 27, 20000)
            callback = lgpio.callback(self.chip, 27, func=self.hear)
            for count in (1, 2):
                simulation.play(27, [(0, level), (1000, 1 - level), (1000, level), (3000, 1 - level)])
                self.assertTrue(eventually(lambda: len(self.heard) == count))
            time.sleep(0.03)
            self.assertEqual(self.levels(), [level, level])
            callback.cancel()

    def test_another_debounce_time_loses_nothing(self):
        """What waits behind a slow callback, and an edge that is just becoming steady."""
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
        goes_on = threading.Event()
        lgpio.callback(self.chip, 27, func=lambda *all: (self.hear(*all), goes_on.wait(3)))
        for level in (1, 0, 1, 0, 1):
            sim.sim_drive(27, level)
        self.assertTrue(eventually(lambda: self.heard))
        lgpio.gpio_set_debounce_micros(self.chip, 27, 40000)
        goes_on.set()
        self.assertTrue(eventually(lambda: len(self.heard) == 5))
        sim.sim_drive(27, 0)
        time.sleep(0.005)
        lgpio.gpio_set_debounce_micros(self.chip, 27, 20000)
        self.assertTrue(eventually(lambda: len(self.heard) == 6))
        self.assertEqual(self.levels(), [1, 0, 1, 0, 1, 0])

    def test_another_debounce_time_changes_nothing_that_waits(self):
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
        goes_on = threading.Event()
        lgpio.callback(self.chip, 27, func=lambda *all: (self.hear(*all), goes_on.wait(3)))
        sim.sim_drive(27, 1)
        self.assertTrue(eventually(lambda: self.heard))
        sim.sim_merge(27, 1, 1)
        time.sleep(0.02)
        sim.sim_drive(27, 0)
        time.sleep(0.02)
        lgpio.gpio_set_debounce_micros(self.chip, 27, 1000000)
        now = time.monotonic_ns()
        goes_on.set()
        self.assertTrue(eventually(lambda: len(self.heard) == 4))
        self.assertEqual(self.levels(), [1, 0, 1, 0], "the merged edges are there and back")
        self.assertTrue(all(tick < now for *_, tick in self.heard))

    def test_watchdog(self):
        for is_first in (True, False):
            self.heard.clear()
            lgpio.gpio_free(self.chip, 27) if lgpio.gpio_get_mode(self.chip, 27) & 1024 else None
            sim.sim_drive(27, 0)
            lgpio.gpio_set_watchdog_micros(self.chip, 27, 20000 if is_first else 0)
            lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
            callback = lgpio.callback(self.chip, 27, func=self.hear)
            time.sleep(0.04)
            self.assertEqual(self.levels(), [], "only an edge starts it")
            sim.sim_drive(27, 1)
            self.assertTrue(eventually(lambda: self.heard))
            time.sleep(0.01)
            lgpio.gpio_set_watchdog_micros(self.chip, 27, 20000)    # the thread may wait for ever by now
            self.assertTrue(eventually(lambda: len(self.heard) == 2))
            lgpio.gpio_set_watchdog_micros(self.chip, 27, 20000)
            time.sleep(0.04)
            self.assertEqual(self.levels(), [1, lgpio.TIMEOUT], "once until something happens")
            self.assertEqual(self.heard[1][2] - self.heard[0][2], 20000000)
            callback.cancel()

    def test_watchdog_and_a_slow_callback(self):
        """The signal never stops, so there is no silence, only a callback that is late."""
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
        lgpio.gpio_set_watchdog_micros(self.chip, 27, 100000)
        lgpio.callback(self.chip, 27, func=lambda *all: (self.hear(*all), time.sleep(0.2 if len(self.heard) == 2 else 0)))
        for count in range(40):
            sim.sim_drive(27, 1 - count % 2)
            time.sleep(0.01)
        self.assertTrue(eventually(lambda: len(self.heard) >= 40))
        edges = [tick for _, level, tick in self.heard[:40] if level != lgpio.TIMEOUT]
        gaps = [later - earlier for earlier, later in zip(edges, edges[1:])]
        if max(gaps) < 90000000:    # else this Mac was too busy, and the silence real
            self.assertNotIn(lgpio.TIMEOUT, self.levels()[:40])

    def test_a_callback_that_fails(self):
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.RISING_EDGE)
        lgpio.callback(self.chip, 27, func=lambda *_: 1 / 0)
        lgpio.callback(self.chip, 27, func=self.hear)
        with contextlib.redirect_stderr(io.StringIO()) as output:
            sim.sim_drive(27, 1)
            self.assertTrue(eventually(lambda: self.heard))
        self.assertIn("ZeroDivisionError", output.getvalue())

    def test_a_callback_that_exits(self):
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
        lgpio.callback(self.chip, 27, func=lambda *_: sys.exit(1))
        lgpio.callback(self.chip, 27, func=self.hear)
        with contextlib.redirect_stderr(io.StringIO()) as output:
            sim.sim_drive(27, 1)
            sim.sim_drive(27, 0)
            self.assertTrue(eventually(lambda: len(self.heard) == 2))
        self.assertIn("SystemExit", output.getvalue())

    def test_nothing_of_a_merged_event_after_the_end(self):
        def once(chip, gpio, level, tick):
            self.heard.append((gpio, level, tick))
            lgpio.gpio_free(self.chip, 27)
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
        lgpio.callback(self.chip, 27, func=once)
        sim.sim_merge(27, 1, 1)
        self.assertTrue(eventually(lambda: self.heard))
        time.sleep(0.02)
        self.assertEqual(len(self.heard), 1)

    def test_a_callback_may_do_everything(self):
        """Also end its own alert, while the signal goes on."""
        def once(chip, gpio, level, tick):
            lgpio.gpio_claim_output(self.chip, 17, 1)
            lgpio.gpio_free(self.chip, 27)
            self.heard.append((gpio, level, tick))
        for _ in range(50):
            self.heard.clear()
            lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
            callback = lgpio.callback(self.chip, 27, func=once)
            for level in (1, 0, 1, 0):
                sim.sim_drive(27, level)
            self.assertTrue(eventually(lambda: self.heard))
            time.sleep(0.001)
            self.assertEqual(len(self.heard), 1)
            callback.cancel()

    def test_ending_alerts_under_a_fast_signal(self):
        """Whoever ends one waits for the library's thread, which wants Python's lock."""
        is_over = threading.Event()

        def signal():
            level = 0
            while not is_over.is_set():
                level ^= 1
                sim.sim_drive(27, level)
        thread = threading.Thread(target=signal)
        thread.start()
        try:
            for _ in range(300):
                lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
                lgpio.gpio_free(self.chip, 27)
        finally:
            is_over.set()
            thread.join()

    def test_objects_that_are_collected_under_a_fast_signal(self):
        """Python collects them on any of its threads, and theirs use lgpio at their end, as RPi.GPIO's PWM does."""
        class Motor:
            def __init__(self, chip):
                self.chip, self.me = chip, self

            def __del__(self):
                lgpio.tx_pwm(self.chip, 22, 0, 0) if lgpio.tx_busy(self.chip, 22, 0) else None
        is_over = threading.Event()

        def signal():
            level = 0
            while not is_over.is_set():
                level ^= 1
                sim.sim_drive(27, level)
        thread = threading.Thread(target=signal)
        before = gc.get_threshold()
        gc.set_threshold(50)
        thread.start()
        try:
            for _ in range(300):
                motors = [Motor(self.chip) for _ in range(5)]
                lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
                del motors
                time.sleep(0.0005)
                lgpio.gpio_free(self.chip, 27)
        finally:
            is_over.set()
            thread.join()
            gc.set_threshold(*before)
            gc.collect()        # while the handle is still open

    def test_the_driver_ends(self):
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
        sim.sim_restart_driver()

        def is_free():
            try:
                return not lgpio.gpio_get_mode(self.chip, 27) & 1024
            except lgpio.error:
                return False        # the first call after its end says so, and the next one looks for it anew
        self.assertTrue(eventually(is_free))
        lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES)
        lgpio.callback(self.chip, 27, func=self.hear)
        sim.sim_drive(27, 1)
        self.assertTrue(eventually(lambda: self.heard))

    def test_pipes(self):
        folder = os.getcwd()
        with tempfile.TemporaryDirectory() as other:
            os.chdir(other)
            try:
                notify = lgpio.notify_open()
                with open(f".lgd-nfy{notify}", "rb") as file:
                    lgpio.gpio_claim_alert(self.chip, 27, lgpio.BOTH_EDGES, 0, notify)
                    sim.sim_drive(27, 1)
                    self.assertEqual(struct.unpack("QBBBBI", file.read(16))[1:], (0, 27, 1, 0, 0))
                lgpio.notify_close(notify)
                self.assertEqual(os.listdir(other), [])
            finally:
                os.chdir(folder)


class BusTests(Test):
    def test_i2c(self):
        sim.sim_i2c_add(0x50, 32)
        sim.sim_i2c_poke(0x50, 0x10, bytes([3, 0xaa, 0xbb, 0xcc]), 4)
        bus = lgpio.i2c_open(1, 0x50)
        self.assertEqual(lgpio.i2c_read_byte_data(bus, 0x11), 0xaa)
        self.assertEqual(lgpio.i2c_read_word_data(bus, 0x11), 0xbbaa)
        self.assertEqual(lgpio.i2c_read_i2c_block_data(bus, 0x10, 4), [4, bytearray([3, 0xaa, 0xbb, 0xcc])])
        self.assertEqual(lgpio.i2c_read_block_data(bus, 0x10), [3, bytearray([0xaa, 0xbb, 0xcc])])
        lgpio.i2c_write_byte_data(bus, 0x20, 0x55)
        lgpio.i2c_write_word_data(bus, 0x21, 0x1234)
        lgpio.i2c_write_i2c_block_data(bus, 0x23, [7, 8])
        lgpio.i2c_write_block_data(bus, 0x25, b"ab")
        self.assertEqual([sim.sim_i2c_peek(0x50, place) for place in range(0x20, 0x28)], [0x55, 0x34, 0x12, 7, 8, 2, 97, 98])
        lgpio.i2c_write_byte(bus, 0x20)
        self.assertEqual(lgpio.i2c_read_byte(bus), 0x55)
        lgpio.i2c_write_device(bus, [0x21])
        self.assertEqual(lgpio.i2c_read_device(bus, 2), [2, bytearray([0x34, 0x12])])
        self.assertEqual(lgpio.i2c_zip(bus, [5, 1, 0x23, 4, 2, 0]), [2, bytearray([7, 8])])
        self.assertEqual(lgpio.i2c_zip(bus, [2, 0x50, 5, 1, 0x20, 1, 4, 1, 0]), [1, bytearray([0x55])])
        self.fails(lgpio.BAD_I2C_CMD, lgpio.i2c_zip, bus, [9])
        self.fails(lgpio.BAD_I2C_WLEN, lgpio.i2c_zip, bus, [5, 9, 1])
        lgpio.i2c_close(bus)
        self.fails(lgpio.BAD_HANDLE, lgpio.i2c_read_byte, bus)
        self.assertEqual(self.pin(2).holder, 0)

    def test_i2c_errors(self):
        bus = lgpio.i2c_open(1, 0x23)
        self.assertIn("No device answers", self.fails(lgpio.I2C_READ_FAILED, lgpio.i2c_read_byte_data, bus, 0))
        self.fails(lgpio.I2C_WRITE_FAILED, lgpio.i2c_write_byte, bus, 0)
        self.fails(lgpio.I2C_WRITE_FAILED, lgpio.i2c_write_quick, bus, 0)
        sim.sim_i2c_allow_address_alone(False)
        self.fails(lgpio.BAD_SMBUS_CMD, lgpio.i2c_write_quick, bus, 0)
        sim.sim_i2c_allow_address_alone(True)
        for function, arguments in [(lgpio.i2c_write_byte, (256,)), (lgpio.i2c_read_i2c_block_data, (0, 33)), (lgpio.i2c_write_block_data, (0, []))]:
            self.fails(lgpio.BAD_I2C_PARAM, function, bus, *arguments)
        self.fails(lgpio.BAD_I2C_BUS, lgpio.i2c_open, 9, 0x50)
        self.fails(lgpio.BAD_I2C_ADDR, lgpio.i2c_open, 1, 0x80)
        lgpio.i2c_close(bus)
        lgpio.gpio_claim_output(self.chip, 3)
        self.fails(lgpio.I2C_OPEN_FAILED, lgpio.i2c_open, 1, 0x50)

    def test_spi(self):
        sim.sim_spi_loop(True, 0)
        bus = lgpio.spi_open(1, 0, 1000000, lgpio.SPI_MODE_3)
        self.assertEqual(lgpio.spi_xfer(bus, [1, 2, 0, 3]), [4, bytearray([1, 2, 0, 3])])
        self.assertEqual(lgpio.spi_write(bus, b"\x00\x01"), 2)
        self.assertEqual(lgpio.spi_read(bus, 3), [3, bytearray(3)])
        self.fails(lgpio.BAD_SPI_COUNT, lgpio.spi_read, bus, 0)
        lgpio.spi_close(bus)
        self.fails(lgpio.SPI_OPEN_FAILED, lgpio.spi_open, 0, 0, 1000000)

    def test_serial(self):
        ours, theirs = pty.openpty()
        port = lgpio.serial_open(os.ttyname(theirs), 115200)
        self.assertEqual(lgpio.serial_read(port), [0, bytearray()])
        self.fails(lgpio.SERIAL_READ_NO_DATA, lgpio.serial_read_byte, port)
        os.write(ours, b"\r\x00\xff!")
        self.assertTrue(eventually(lambda: lgpio.serial_data_available(port) == 4))
        self.assertEqual(lgpio.serial_read_byte(port), 13)
        self.assertEqual(lgpio.serial_read(port), [3, bytearray(b"\x00\xff!")])
        lgpio.serial_write(port, "a\nb")
        lgpio.serial_write_byte(port, 255)
        self.assertEqual(os.read(ours, 10), b"a\nb\xff")
        lgpio.serial_close(port)
        self.fails(lgpio.BAD_SERIAL_SPEED, lgpio.serial_open, "/dev/null", 12345)
        self.fails(lgpio.SERIAL_OPEN_FAILED, lgpio.serial_open, "/dev/cu.nothing", 9600)
        os.close(ours)
        os.close(theirs)

    def test_fast_serial(self):
        """A pseudo terminal does not know macOS's call for these speeds, so that is where the real thing ends here."""
        ours, theirs = pty.openpty()
        self.addCleanup(os.close, ours)
        self.addCleanup(os.close, theirs)
        name, files = os.ttyname(theirs), len(os.listdir("/dev/fd"))
        self.assertIn("921600", self.fails(lgpio.BAD_SERIAL_SPEED, lgpio.serial_open, name, 921600))
        self.assertEqual(len(os.listdir("/dev/fd")), files, "the port is closed again")
        with mock.patch.object(lgpio.fcntl, "ioctl") as ioctl:
            lgpio.serial_close(lgpio.serial_open(name, 921600))
            self.assertEqual([call.args[1:] for call in ioctl.call_args_list], [(0x80085402, (921600).to_bytes(8, "little"))])
            ioctl.reset_mock()
            lgpio.serial_close(lgpio.serial_open(name, 230400))
            ioctl.assert_not_called()

    def test_a_serial_port_has_the_pin(self):
        sim.sim_occupy_by_bus(12, b"Serial4")
        self.assertIn("GPIO12 is in use by the serial port Serial4.", self.fails(lgpio.GPIO_BUSY, lgpio.gpio_claim_output, self.chip, 12))
        sim.sim_occupy_by_bus(12, b"I2C5")
        self.assertIn("GPIO12 is in use by the bus I2C5.", self.fails(lgpio.GPIO_BUSY, lgpio.gpio_claim_output, self.chip, 12))


class EndTests(unittest.TestCase):
    """Whole scripts, as it is their end that counts."""

    def run_script(self, text, seconds=20):
        header = "import os, sys, threading, time, types\nimport simulation, lgpio\nsim = simulation.library\nh = lgpio.gpiochip_open(0)\n"
        environment = {**os.environ, "PYTHONPATH": os.path.dirname(os.path.abspath(__file__))}
        with tempfile.TemporaryDirectory() as folder:
            return subprocess.run([sys.executable, "-c", header + text], env=environment, cwd=folder, timeout=seconds, capture_output=True, text=True)

    def test_signals_at_the_end(self):
        """A signal's thread may have the lock when Python ends, and an object still wants to stop its PWM."""
        script = """
class PWM:
    def __init__(self): lgpio.tx_pwm(h, 22, 100, 50)
    def __del__(self, stop=lgpio.tx_pwm, h=h): stop(h, 22, 0, 0)
pwm = PWM()
for pin in (5, 6, 12, 13): lgpio.tx_pulse(h, pin, 15, 15, 0, 10 ** 9)
time.sleep(0.02)
def switch(write=lgpio.gpio_write, read=lgpio.gpio_read):
    while True: write(h, 23, not read(h, 23))
threading.Thread(target=types.FunctionType(switch.__code__, {"h": h}, argdefs=switch.__defaults__), daemon=True).start()     # as from another module, which lives longer
time.sleep(0.02)
print("done")
"""
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            for result in pool.map(lambda _: self.run_script(script), range(12)):
                self.assertEqual((result.returncode, result.stdout), (0, "done\n"), result.stderr)

    def test_no_python_on_the_library_s_thread(self):
        """Whoever ends a watch waits for that thread, and Python code there could wait for the one who waits."""
        address = lambda function: simulation.ctypes.cast(function, simulation.ctypes.c_void_p).value
        self.assertEqual(address(lgpio._ph.queue_reports), address(sim.ph_queue_reports))

    def test_fork(self):
        script = """
pipe = lgpio.notify_open()
lgpio.tx_pulse(h, 22, 20, 20, 0, 10 ** 9)
for _ in range(40):
    child = os.fork()
    if not child:
        if lgpio._ph.library.ph_generation(): sys.exit(5)      # it asked without a lock
        try: lgpio.gpio_claim_output(h, 5)
        except lgpio.error as error: sys.exit(0 if "fork" in str(error) else 3)
        sys.exit(4)
    assert os.waitpid(child, 0)[1] == 0
# Another thread has the lock at that moment, and is not there in the child.
held = threading.Event()
def hold():
    with lgpio._lock:
        held.set()
        time.sleep(0.3)
threading.Thread(target=hold).start()
held.wait()
child = os.fork()
if not child:
    try: lgpio.gpio_claim_output(h, 5)
    except lgpio.error as error: os._exit(0 if "fork" in str(error) else 3)
    os._exit(4)
end = time.monotonic() + 5
while (ended := os.waitpid(child, os.WNOHANG))[0] == 0 and time.monotonic() < end: time.sleep(0.01)
if not ended[0]: os.kill(child, 9)
assert ended == (child, 0), ended
print(os.listdir("."), lgpio.tx_busy(h, 22, 0))
"""
        result = self.run_script(script)
        self.assertEqual((result.returncode, result.stdout), (0, "['.lgd-nfy2'] 1\n"), result.stderr)


class RestTests(Test):
    def test_versions_and_settings(self):
        self.assertEqual(lgpio.get_module_version(), "lgpio.py_0.2.2.0")
        self.assertEqual(lgpio.get_internal(1), [0, 10])
        self.fails(lgpio.BAD_CONFIG_VALUE, lgpio.set_internal, 1, 1001)
        self.fails(lgpio.BAD_CONFIG_ID, lgpio.get_internal, 5)
        self.assertEqual(lgpio.u2i(4294967272), -24)

    def test_revision(self):
        self.assertEqual(lgpio._ph.revision() >> 4 & 0xff, 0x17)
        self.assertIn(lgpio._ph.revision() >> 20 & 7, range(2, 7))


if __name__ == "__main__":
    unittest.main()
