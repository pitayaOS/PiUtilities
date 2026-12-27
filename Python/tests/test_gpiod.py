# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""gpiod on the simulated header."""
import asyncio
import ctypes
import errno
import gc
import linecache
import os
import resource
import select
import signal
import subprocess
import sys
import threading
import time
import unittest
import warnings
from datetime import timedelta
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import simulation
from test_lgpio import eventually

import gpiod
import lgpio
from gpiod import EdgeEvent, LineSettings
from gpiod.line import Bias, Clock, Direction, Drive, Edge, Value

sim, ph = simulation.library, simulation.piheader
CHIP = "/dev/gpiochip0"
RISING, FALLING = EdgeEvent.Type.RISING_EDGE, EdgeEvent.Type.FALLING_EDGE
OUT = LineSettings(direction=Direction.OUTPUT)


def pin(number):
    return ph.look()[1][number]


class GpiodTests(unittest.TestCase):
    def setUp(self):
        sim.sim_start()

    def request(self, config, **more):
        request = gpiod.request_lines(CHIP, config=config, **more)
        self.addCleanup(request.release)
        return request

    def fails(self, number, function, *arguments, **names):
        with self.assertRaises(OSError) as caught:
            function(*arguments, **names)
        self.assertEqual(caught.exception.errno, number, caught.exception)
        return str(caught.exception)

    def events(self, request, count):
        """(kind, line) of so many edges."""
        found = []
        while len(found) < count and request.wait_edge_events(1):
            found += request.read_edge_events()
        return [(one.event_type, one.line_offset) for one in found]

    def test_chip(self):
        for path in (CHIP, "/dev/gpiochip4"):
            self.assertTrue(gpiod.is_gpiochip_device(path))
            with gpiod.Chip(path) as chip:
                info = chip.get_info()
                self.assertEqual((info.name, info.label, info.num_lines, chip.path), (path[5:], "pinctrl-rp1", 28, path))
                self.assertEqual([chip.line_offset_from_id(one) for one in ("GPIO17", 17, "17", "ID_SDA")], [17, 17, 17, 0])
                self.fails(errno.ENOENT, chip.line_offset_from_id, "GPIO99")
                self.fails(errno.ENOENT, chip.line_offset_from_id, "28")
                self.fails(errno.EINVAL, chip.line_offset_from_id, 28)
                self.fails(errno.EINVAL, chip.line_offset_from_id, -1)
                self.fails(errno.EOPNOTSUPP, chip.watch_line_info, 17)
                self.fails(errno.EOPNOTSUPP, chip.unwatch_line_info, line=17)
                self.fails(errno.EOPNOTSUPP, chip.wait_info_event, timeout=1)
                self.fails(errno.EOPNOTSUPP, lambda: chip.fd)
            for use in (chip.get_info, chip.__enter__, lambda: chip.path, lambda: chip.get_line_info(1), lambda: chip.request_lines({1: None})):
                self.assertRaises(gpiod.ChipClosedError, use)
        self.assertFalse(gpiod.is_gpiochip_device("/dev/null"))
        self.fails(errno.ENODEV, gpiod.Chip, "/dev/null")
        self.fails(errno.ENOENT, gpiod.Chip, "/dev/gpiochip1")

    def test_without_the_driver(self):
        sim.sim_driver_away(True)
        self.addCleanup(sim.sim_driver_away, False)
        self.assertFalse(gpiod.is_gpiochip_device(CHIP))
        self.assertIn("driver RP1Header is not loaded", self.fails(errno.ENOENT, gpiod.Chip, CHIP))

    def test_blink(self):
        """The example of gpiod's page."""
        with gpiod.request_lines(CHIP, consumer="blink-example", config={5: LineSettings(direction=Direction.OUTPUT, output_value=Value.ACTIVE)}) as request:
            self.assertEqual((pin(5).output, pin(5).level, request.get_value(5)), (1, 1, Value.ACTIVE))
            request.set_value(5, Value.INACTIVE)
            self.assertEqual((pin(5).level, request.get_value(5)), (0, Value.INACTIVE))
        self.assertEqual((pin(5).holder, pin(5).output), (ph.FREE, 0))
        for use in (lambda: request.get_value(5), request.__enter__, lambda: request.fd, lambda: request.lines, request.read_edge_events, lambda: request.wait_edge_events(0)):
            self.assertRaises(gpiod.RequestReleasedError, use)
        request.release()

    def test_names_and_several_lines(self):
        request = self.request({("GPIO17", 27): OUT, "GPIO4": LineSettings(bias=Bias.PULL_UP, direction=Direction.INPUT), 22: None}, output_values={"GPIO27": Value.ACTIVE})
        self.assertEqual((request.lines, request.offsets, request.num_lines, request.chip_name), (["GPIO17", 27, "GPIO4", 22], [17, 27, 4, 22], 4, "gpiochip0"))
        self.assertEqual(request.get_values(), [Value.INACTIVE, Value.ACTIVE, Value.ACTIVE, Value.INACTIVE])
        request.set_values({17: Value.ACTIVE, "GPIO27": Value.INACTIVE})
        self.assertEqual(request.get_values([27, "GPIO17"]), [Value.INACTIVE, Value.ACTIVE])
        self.assertIn("input", self.fails(errno.EPERM, request.set_value, 4, Value.ACTIVE))
        self.fails(errno.EINVAL, request.get_value, 5)

    def test_wrong_configurations(self):
        for config in ({}, {17: OUT, "GPIO17": OUT}):
            self.assertRaises(ValueError, gpiod.request_lines, CHIP, config)
        self.assertRaises(ValueError, gpiod.request_lines, CHIP, {17: OUT}, output_values={18: Value.ACTIVE})
        for settings, number in ((LineSettings(Direction.OUTPUT, Edge.BOTH), errno.EINVAL), (LineSettings(Direction.OUTPUT, debounce_period=timedelta(1e-3)), errno.EINVAL),
                                 (LineSettings(debounce_period=timedelta(days=1)), errno.EINVAL), (LineSettings(event_clock=Clock.HTE), errno.EOPNOTSUPP)):
            self.fails(number, gpiod.request_lines, CHIP, {17: settings})
        self.assertEqual(pin(17).holder, ph.FREE)

    def test_active_low(self):
        request = self.request({17: LineSettings(direction=Direction.OUTPUT, active_low=True, output_value=Value.ACTIVE),
                                27: LineSettings(edge_detection=Edge.RISING, bias=Bias.PULL_UP, active_low=True)})
        self.assertEqual((pin(17).level, request.get_values()), (0, [Value.ACTIVE, Value.INACTIVE]))
        request.set_value(17, Value.INACTIVE)
        self.assertEqual(pin(17).level, 1)
        sim.sim_drive(27, 0)            # logical: it rises
        self.assertEqual(self.events(request, 1), [(RISING, 27)])
        sim.sim_drive(27, 1)
        self.assertFalse(request.wait_edge_events(0.02))

    def test_drive(self):
        request = self.request({17: LineSettings(Direction.OUTPUT, drive=Drive.OPEN_DRAIN, bias=Bias.PULL_UP, output_value=Value.ACTIVE),
                                27: LineSettings(Direction.OUTPUT, drive=Drive.OPEN_SOURCE, bias=Bias.PULL_DOWN), 22: OUT})
        self.assertEqual([(pin(one).output, pin(one).level) for one in (17, 27)], [(0, 1), (0, 0)])
        request.set_values({17: Value.INACTIVE, 27: Value.ACTIVE, 22: Value.ACTIVE})
        self.assertEqual([(pin(one).output, pin(one).level) for one in (17, 27, 22)], [(1, 0), (1, 1), (1, 1)])
        request.set_values({17: Value.ACTIVE, 27: Value.INACTIVE})
        self.assertEqual([(pin(one).output, pin(one).pull) for one in (17, 27)], [(0, ph.PULL_UP), (0, ph.PULL_DOWN)])

    def test_as_it_is(self):
        """An output that somebody left stays one, and other lines can be read."""
        ph.library.ph_claim(1 << 17)
        ph.library.ph_set_up(1 << 17, ph.OUTPUT, ph.PULL_AS_IS, 1 << 17)
        ph.library.ph_keep(1 << 17, True)
        ph.library.ph_release(1 << 17)
        sim.sim_drive(27, 1)
        request = self.request({(17, 27): None})
        self.assertEqual(([pin(17).output, pin(17).level], request.get_values()), ([1, 1], [Value.ACTIVE] * 2))
        request.set_value(17, Value.INACTIVE)
        self.assertEqual(pin(17).level, 0)
        self.fails(errno.EPERM, request.set_value, 27, Value.ACTIVE)

    def test_a_signal_can_be_read(self):
        """Asking for a line as it is ends no PWM that somebody left running."""
        self.assertEqual((ph.library.ph_claim(1 << 12), ph.library.ph_pwm(12, 10 ** 7, 5 * 10 ** 6, ph.PWM_ANY), ph.library.ph_keep(1 << 12, True), ph.library.ph_release(1 << 12)), (0, 0, 0, 0))
        self.assertTrue(sim.sim_pwm(12, None))
        request = self.request({12: None})
        self.assertTrue(sim.sim_pwm(12, None))
        self.assertTrue(eventually(lambda: request.get_value(12) == Value.ACTIVE) and eventually(lambda: request.get_value(12) == Value.INACTIVE))
        self.fails(errno.EPERM, request.set_value, 12, Value.ACTIVE)

    def test_a_line_by_two_names(self):
        for drive in (Drive.PUSH_PULL, Drive.OPEN_DRAIN):
            settings = LineSettings(Direction.OUTPUT, drive=drive, bias=Bias.PULL_UP, output_value=Value.ACTIVE)
            with gpiod.request_lines(CHIP, {17: settings}) as one, gpiod.request_lines(CHIP, {18: settings}):
                one.set_values({17: Value.ACTIVE, "GPIO17": Value.INACTIVE})
                self.assertEqual((pin(17).level, pin(18).level), (0, 1), "the last one counts")
                one.set_values({"GPIO17": Value.INACTIVE, 17: Value.ACTIVE})
                self.assertEqual((pin(17).level, pin(18).level), (1, 1))

    def test_no_descriptors(self):
        soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
        taken = []
        resource.setrlimit(resource.RLIMIT_NOFILE, (64, hard))
        try:
            with self.assertRaises(OSError):
                while True:
                    taken.append(os.dup(0))
            self.assertIn("Too many open files", self.fails(errno.EMFILE, gpiod.request_lines, CHIP, {17: OUT}))
        finally:
            for one in taken:
                os.close(one)
            resource.setrlimit(resource.RLIMIT_NOFILE, (soft, hard))
        self.request({17: OUT})

    def test_info(self):
        self.request({17: LineSettings(edge_detection=Edge.BOTH, bias=Bias.PULL_UP, debounce_period=timedelta(milliseconds=5), active_low=True), 27: OUT}, consumer="bell")
        sim.sim_occupy(4, b"blink")
        with gpiod.Chip(CHIP) as chip:
            info = chip.get_line_info("GPIO17")
            self.assertEqual((info.offset, info.name, info.used, info.consumer, info.direction, info.bias, info.active_low, info.edge_detection, info.debounced, info.debounce_period),
                             (17, "GPIO17", True, "bell", Direction.INPUT, Bias.PULL_UP, True, Edge.BOTH, True, timedelta(milliseconds=5)))
            self.assertEqual([(one.used, one.consumer, one.direction) for one in map(chip.get_line_info, (27, 4, 9, 5))],
                             [(True, "bell", Direction.OUTPUT), (True, "blink", Direction.INPUT), (True, "NVRAM flash", Direction.INPUT), (False, "", Direction.INPUT)])
            with self.assertRaises(AttributeError):
                info.used = False

    def test_busy(self):
        sim.sim_occupy(4, b"blink")
        self.assertIn("GPIO4 is in use by blink", self.fails(errno.EBUSY, gpiod.request_lines, CHIP, {(5, 4): None}))
        self.assertEqual(pin(5).holder, ph.FREE)
        request = self.request({17: OUT})
        self.assertIn("this program", self.fails(errno.EBUSY, gpiod.request_lines, CHIP, {(5, 17): None}))
        # lgpio in the same program: neither takes a pin from the other one.
        chip = lgpio.gpiochip_open(0)
        self.addCleanup(lgpio.gpiochip_close, chip)
        with self.assertRaisesRegex(lgpio.error, "GPIO busy: GPIO17 is in use by gpiod"):
            lgpio.gpio_claim_output(chip, 17)
        lgpio.gpio_claim_output(chip, 27)
        self.fails(errno.EBUSY, gpiod.request_lines, CHIP, {27: OUT})
        lgpio.gpio_free(chip, 27)
        self.request({(5, 27): OUT})
        request.release()
        lgpio.gpio_claim_output(chip, 17)

    def test_edges(self):
        request = self.request({17: LineSettings(edge_detection=Edge.BOTH), 27: LineSettings(edge_detection=Edge.FALLING, event_clock=Clock.REALTIME)})
        self.assertFalse(request.wait_edge_events(0))
        start, start_real = time.monotonic_ns(), time.time_ns()
        for number, level in ((17, 1), (27, 1), (17, 0), (27, 0)):
            sim.sim_drive(number, level)
        self.assertTrue(eventually(lambda: ph.library.ph_queue_levels(request._queue) == 0))
        first = request.read_edge_events(1)
        rest = request.read_edge_events()
        self.assertEqual([(one.event_type, one.line_offset, one.global_seqno, one.line_seqno) for one in first + rest], [(RISING, 17, 1, 1), (FALLING, 17, 2, 2), (FALLING, 27, 3, 1)])
        self.assertTrue(start <= first[0].timestamp_ns <= rest[0].timestamp_ns <= time.monotonic_ns())
        self.assertTrue(start_real - 10 ** 6 <= rest[1].timestamp_ns <= time.time_ns() + 10 ** 6)
        self.assertFalse(request.wait_edge_events(timedelta(milliseconds=5)))
        self.assertRaises(ValueError, request.read_edge_events, 0)

    def test_overflow(self):
        """The oldest go, and their numbers are missing. By default there is room for 16."""
        for size, room in ((None, 16), (3, 3)):
            request = self.request({17: LineSettings(edge_detection=Edge.BOTH)}, event_buffer_size=size)
            simulation.play(17, [(50, turn % 2) for turn in range(1, 21)])
            self.assertTrue(eventually(lambda: pin(17).level == ph.library.ph_queue_levels(request._queue) >> 17 & 1))
            time.sleep(0.02)
            self.assertEqual([one.line_seqno for one in request.read_edge_events()], list(range(21 - room, 21)))
            request.release()

    def test_debounce(self):
        request = self.request({17: LineSettings(edge_detection=Edge.RISING, debounce_period=timedelta(milliseconds=20))})
        start = time.monotonic_ns()
        simulation.play(17, [(0, 1), (500, 0), (500, 1)])
        self.assertEqual((pin(17).level, request.get_value(17)), (1, Value.INACTIVE))
        event, = request.read_edge_events()
        self.assertEqual((event.event_type, request.get_value(17)), (RISING, Value.ACTIVE))
        self.assertGreater(event.timestamp_ns - start, 20 * 10 ** 6)
        sim.sim_drive(17, 0)
        self.assertTrue(eventually(lambda: request.get_value(17) == Value.INACTIVE))
        self.assertFalse(request.wait_edge_events(0))

    def test_poll_and_asyncio(self):
        request = self.request({17: LineSettings(edge_detection=Edge.BOTH)})
        self.assertEqual(select.select([request], [], [], 0)[0], [])
        sim.sim_drive(17, 1)
        self.assertEqual(select.select([request], [], [], 1)[0], [request])

        async def two():
            found, loop = asyncio.Queue(), asyncio.get_running_loop()
            loop.add_reader(request.fd, lambda: [found.put_nowait(one.event_type) for one in request.read_edge_events()])
            loop.call_later(0.01, sim.sim_drive, 17, 0)
            result = [await asyncio.wait_for(found.get(), 1) for _ in range(2)]
            loop.remove_reader(request.fd)
            return result
        self.assertEqual(asyncio.run(two()), [RISING, FALLING])

    def test_reconfigure(self):
        request = self.request({17: LineSettings(edge_detection=Edge.BOTH), 27: OUT})
        sim.sim_drive(17, 1)
        self.assertTrue(request.wait_edge_events(1))
        # Only the pull changes: the edges go on, and the one that waits stays.
        request.reconfigure_lines({17: LineSettings(edge_detection=Edge.BOTH, bias=Bias.PULL_UP), 27: None, 5: OUT})
        sim.sim_drive(17, 0)
        self.assertEqual((self.events(request, 2), pin(17).pull, pin(27).output, pin(5).holder), ([(RISING, 17), (FALLING, 17)], ph.PULL_UP, 1, ph.FREE))
        request.reconfigure_lines({27: LineSettings(edge_detection=Edge.RISING), 17: LineSettings(Direction.OUTPUT, output_value=Value.ACTIVE)})
        sim.sim_drive(27, 1)
        self.assertEqual((self.events(request, 1), pin(17).output, pin(17).level), ([(RISING, 27)], 1, 1))
        request.reconfigure_lines({(17, 27): LineSettings(Direction.INPUT)})
        sim.sim_drive(27, 0)
        self.assertEqual((request.wait_edge_events(0.02), pin(17).output), (False, 0))
        request.reconfigure_lines({17: LineSettings(output_value=Value.ACTIVE)})        # no direction, so nothing changes
        self.assertEqual(pin(17).output, 0)
        request.reconfigure_lines({("LED", 40, 17): OUT, "40": OUT})                    # what is not in the request is ignored
        self.assertEqual(pin(17).output, 1)

    def test_edges_keep_their_settings(self):
        """An edge that waits is told as it was when it came."""
        request = self.request({17: LineSettings(edge_detection=Edge.BOTH)})
        for step, settings in enumerate((LineSettings(edge_detection=Edge.BOTH, active_low=True), LineSettings(edge_detection=Edge.BOTH, event_clock=Clock.REALTIME),
                                         LineSettings(edge_detection=Edge.BOTH))):
            sim.sim_drive(17, (step + 1) % 2)
            self.assertTrue(eventually(lambda: sim.ph_queue_levels(request._queue) == (step + 1) % 2 << 17))
            request.reconfigure_lines({17: settings})
        sim.sim_drive(17, 0)
        self.assertTrue(eventually(lambda: sim.ph_queue_levels(request._queue) == 0))
        events, now = request.read_edge_events(), time.monotonic_ns()
        self.assertEqual([one.event_type for one in events], [RISING, RISING, RISING, FALLING])
        self.assertEqual([abs(one.timestamp_ns - now) < 10 ** 10 for one in events], [True, True, False, True])
        time.sleep(1.05)
        sim.sim_drive(17, 1)
        self.assertEqual((self.events(request, 1), request._past), ([(RISING, 17)], {}), "what no edge needs is forgotten")

    def test_settings_are_copied(self):
        settings = LineSettings(Direction.OUTPUT)
        request = self.request({17: settings})
        settings.active_low = True
        request.set_value(17, Value.ACTIVE)
        self.assertEqual(pin(17).level, 1)

    def test_nobody_keeps_a_request(self):
        """As on Linux, a request that is forgotten lets go of its lines."""
        request = gpiod.request_lines(CHIP, {17: OUT})
        self.assertEqual(pin(17).holder, ph.APP)
        del request
        gc.collect()
        self.assertEqual(pin(17).holder, ph.FREE)
        self.request({17: OUT})

    def test_release_wakes_who_waits(self):
        request, heard = self.request({17: LineSettings(edge_detection=Edge.BOTH)}), []

        def wait():
            try:
                request.read_edge_events()
            except gpiod.RequestReleasedError as error:
                heard.append(error)
        threads = [threading.Thread(target=wait) for _ in range(3)]
        for thread in threads:
            thread.start()
        self.assertTrue(eventually(lambda: request._calls == 3))
        start = time.monotonic()
        request.release()
        for thread in threads:
            thread.join(2)
        self.assertEqual((len(heard), request._queue), (3, None))
        self.assertLess(time.monotonic() - start, 0.5, "they are woken, and need not look themselves")

    def test_the_driver_ends(self):
        request = self.request({17: LineSettings(edge_detection=Edge.BOTH), 27: OUT})
        threading.Timer(0.02, sim.sim_restart_driver).start()
        self.fails(errno.ENODEV, request.read_edge_events)
        for use in (request.get_values, lambda: request.set_value(27, Value.ACTIVE), lambda: request.wait_edge_events(0)):
            self.fails(errno.ENODEV, use)
        # The old one lets go of nothing that a new one has, whoever has it.
        self.request({17: OUT})
        request.release()
        self.assertEqual(pin(17).holder, ph.APP)
        chip = lgpio.gpiochip_open(0)
        self.addCleanup(lgpio.gpiochip_close, chip)
        self.assertRaises(lgpio.error, lgpio.gpio_claim_output, chip, 17)
        lgpio.gpio_claim_output(chip, 27)

    def test_repr_after_the_end(self):
        request = self.request({17: OUT})
        sim.sim_restart_driver()
        ph.look()
        self.assertIn("[17]", repr(request))

    def test_an_end_that_nobody_noticed(self):
        """Without edges only the next call finds out, and the driver may be back by then."""
        for use in (lambda: gpiod.is_gpiochip_device(CHIP), lambda: gpiod.Chip(CHIP), lambda: self.request({22: OUT})):
            sim.sim_restart_driver()
            self.assertTrue(use())
        chip = gpiod.Chip(CHIP)
        for number, selector in ((17, None), (4, 1), (5, 2)):          # also just before one of the calls: kGPIOLook, kGPIOClaim
            if selector is None:
                sim.sim_restart_driver()
            else:
                self.at_call(selector, sim.sim_restart_driver)
            request = chip.request_lines({number: LineSettings(Direction.OUTPUT, output_value=Value.ACTIVE)})
            self.addCleanup(request.release)
            self.assertEqual((ph.user(number), pin(number).level), (request._note, 1))
            handle = lgpio.gpiochip_open(0)
            self.addCleanup(lgpio.gpiochip_close, handle)
            self.assertRaises(lgpio.error, lgpio.gpio_claim_output, handle, number, 0)
            request.set_value(number, Value.INACTIVE)

    def at_call(self, selector, action):
        """Runs it just before the next call of the driver with this number."""
        function = ctypes.CFUNCTYPE(None)(action)
        self.addCleanup(lambda: function)       # as long as the test
        sim.sim_at_call.argtypes = [ctypes.c_char_p, ctypes.c_uint32, ctypes.c_bool, ctypes.c_void_p]
        sim.sim_at_call(b"RP1GPIO", selector, False, ctypes.cast(function, ctypes.c_void_p))

    def waiter(self, request):
        """A thread that waits for an edge, and the numbers of its errors."""
        heard = []

        def wait():
            try:
                request.read_edge_events()
            except OSError as error:
                heard.append(error.errno)
        thread = threading.Thread(target=wait, daemon=True)
        thread.start()
        self.assertTrue(eventually(lambda: request._calls == 1))
        return thread, heard

    def test_who_waits_hears_of_the_end(self):
        """Also if the lines are requested again before the library's thread could tell it, or the driver ends in the middle of a change."""
        settings = LineSettings(edge_detection=Edge.BOTH)
        for _ in range(100):
            with gpiod.request_lines(CHIP, {17: settings}) as old:
                thread, heard = self.waiter(old)
                sim.sim_restart_driver()
                with gpiod.request_lines(CHIP, {17: settings}):
                    thread.join(3)
                    self.assertEqual(heard, [errno.ENODEV])
        for selector in (7, 4):         # kGPIOEdges, and kGPIOSetUp when the old edges are off already
            with gpiod.request_lines(CHIP, {17: settings}) as request:
                thread, heard = self.waiter(request)
                self.at_call(selector, sim.sim_restart_driver)
                start = time.monotonic()
                self.fails(errno.ENODEV, request.reconfigure_lines, {17: LineSettings(edge_detection=Edge.RISING)})
                thread.join(3)
                self.assertLess(time.monotonic() - start, 0.5)
                self.assertEqual(heard, [errno.ENODEV])

    def test_info_after_the_end(self):
        old = self.request({17: LineSettings(Direction.OUTPUT, active_low=True)}, consumer="mine")
        sim.sim_restart_driver()
        sim.sim_occupy(17, b"blink")
        with gpiod.Chip(CHIP) as chip:
            info = chip.get_line_info(17)
            self.assertEqual((info.consumer, info.direction, info.active_low), ("blink", Direction.INPUT, False))
        old.release()

    def test_lgpio_in_the_same_moment(self):
        """gpiod takes the line after lgpio has looked and before it claims."""
        chip, taken = lgpio.gpiochip_open(0), []
        self.addCleanup(lgpio.gpiochip_close, chip)

        def look(*_):
            taken.append(self.request({17: LineSettings(Direction.OUTPUT, output_value=Value.ACTIVE)}))
        with mock.patch.object(lgpio, "_refusal", look):
            self.assertRaises(lgpio.error, lgpio.gpio_claim_output, chip, 17, 0)
        self.assertEqual((pin(17).holder, pin(17).level, taken[0].get_value(17)), (ph.APP, 1, Value.ACTIVE))

    def test_release_in_a_signal_handler(self):
        """It comes in the middle of a call that uses the request."""
        for name in ("ph_read", "ph_queue_levels", "ph_queue_descriptor", "ph_queue_next"):
            request = self.request({17: LineSettings(edge_detection=Edge.BOTH)})
            real, lines = getattr(ph.library, name), []

            def call(*arguments):
                if not lines:
                    lines.append(name)
                    signal.raise_signal(signal.SIGUSR1)
                return real(*arguments)

            def let_go(*_):
                request.release()
                kept.append(request._queue is not None)
            before, kept = signal.signal(signal.SIGUSR1, let_go), []
            try:
                with mock.patch.object(ph.library, name, call):
                    try:
                        request.get_value(17)
                        request.read_edge_events()
                    except gpiod.RequestReleasedError:
                        pass
            finally:
                signal.signal(signal.SIGUSR1, before)
            self.assertEqual((lines, kept, request._queue, pin(17).holder), ([name], [True], None, ph.FREE), "the call that it cut may still use the queue")

    def test_interrupted_anywhere(self):
        """Ctrl-C before any line of the module: what was requested is let go of when nobody has it any more."""
        def interrupt(at):
            """Whether there was such a line."""
            count = 0

            def trace(frame, event, _):
                nonlocal count
                if frame.f_code.co_filename != gpiod.__file__ or frame.f_code.co_name == "__del__":
                    return None
                # At the end of a block its with comes once more, and there Python lets no signal in before the lock is free.
                if event == "line" and not linecache.getline(gpiod.__file__, frame.f_lineno).lstrip().startswith("with "):
                    count += 1
                    if count == at:
                        sys.settrace(None)
                        raise KeyboardInterrupt
                return trace
            sys.settrace(trace)
            try:
                with gpiod.request_lines(CHIP, {17: LineSettings(Direction.OUTPUT, output_value=Value.ACTIVE), 27: LineSettings(edge_detection=Edge.BOTH)}) as request:
                    request.get_values()
            except KeyboardInterrupt:
                return True
            finally:
                sys.settrace(None)
            return False
        at = 1
        while interrupt(at):
            gc.collect()
            self.assertEqual(([pin(number).holder for number in (17, 27)], ph.user(17), ph.user(27)), ([ph.FREE] * 2, None, None), f"line {at}")
            is_free = []

            def ask():
                if ph.claiming.acquire(timeout=1):
                    ph.claiming.release()
                    is_free.append(True)
            thread = threading.Thread(target=ask)
            thread.start()
            thread.join()
            self.assertTrue(is_free, f"line {at}")
            at += 1
        self.assertGreater(at, 100)

    def test_what_an_ended_driver_leaves(self):
        """The notes about whose a pin is end with it, also while the old request is still there."""
        old = self.request({17: OUT})
        sim.sim_restart_driver()
        self.assertTrue(eventually(lambda: ph.look()[0] == ph.OK and pin(17).holder == ph.FREE))
        self.fails(errno.ENODEV, old.get_values)
        chip = lgpio.gpiochip_open(0)
        self.addCleanup(lgpio.gpiochip_close, chip)
        lgpio.gpio_claim_output(chip, 17)
        old.release()
        self.assertEqual(pin(17).holder, ph.APP)

    def test_reconfigure_while_an_edge_waits(self):
        """It is not steady yet, and only the pull changes."""
        request = self.request({17: LineSettings(edge_detection=Edge.BOTH, debounce_period=timedelta(milliseconds=50))})
        sim.sim_drive(17, 1)
        time.sleep(0.01)
        request.reconfigure_lines({17: LineSettings(edge_detection=Edge.BOTH, debounce_period=timedelta(milliseconds=50), bias=Bias.PULL_UP)})
        self.assertEqual((self.events(request, 1), pin(17).pull), ([(RISING, 17)], ph.PULL_UP))

    def test_the_end_of_the_program(self):
        """Requests that are there, released or forgotten while the driver ends with the program. Freed memory is overwritten, so that using it is a crash."""
        script = """
import sys
sys.path.insert(0, sys.argv[1])
import simulation, gpiod
from gpiod.line import Edge
turn = int(sys.argv[2])
settings = gpiod.LineSettings(edge_detection=Edge.BOTH)
for _ in range(100):
    requests = [gpiod.request_lines("/dev/gpiochip0", {line: settings}) for line in (4, 17, 22, 27)]
    simulation.library.sim_drive(17, 1)
    simulation.library.sim_restart_driver()
    if turn == 0:
        for request in requests: request.release()
    del requests
    request = None
kept = [gpiod.request_lines("/dev/gpiochip0", {line: settings}) for line in (4, 17, 22, 27)]
if turn < 2: simulation.library.sim_restart_driver()
"""
        for turn in range(3):
            result = subprocess.run([sys.executable, "-c", script, os.path.dirname(os.path.abspath(__file__)), str(turn)], capture_output=True, text=True, timeout=60,
                                    env={**os.environ, "MallocScribble": "1"})
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_after_fork_with_a_busy_thread(self):
        """It may have the request's lock in the moment of the copy, where nobody lets go of it."""
        request, end = self.request({17: OUT}), threading.Event()

        def ask():
            while not end.is_set():
                request.get_value(17)
        thread = threading.Thread(target=ask)
        thread.start()
        try:
            for _ in range(10):
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore", DeprecationWarning)
                    child = os.fork()
                if not child:
                    try:
                        request.release()
                    finally:
                        os._exit(0)
                # Who waits for a lock never ends. One that ends has taken 50 s on a busy Mac, where nothing of low priority had a turn.
                ended = eventually(lambda: os.waitpid(child, os.WNOHANG)[0], 60)
                if not ended:
                    os.kill(child, signal.SIGKILL)
                    os.waitpid(child, 0)
                self.assertTrue(ended)
        finally:
            end.set()
            thread.join()

    def test_after_fork(self):
        request = self.request({17: LineSettings(edge_detection=Edge.BOTH)})
        child = os.fork()
        if not child:
            code = 1
            try:
                try:
                    request.get_value(17)
                except OSError:
                    request.release()
                    code = 0
            finally:
                os._exit(code)
        self.assertEqual(os.waitpid(child, 0)[1], 0)
        sim.sim_drive(17, 1)
        self.assertEqual((self.events(request, 1), pin(17).holder), ([(RISING, 17)], ph.APP))


if __name__ == "__main__":
    unittest.main()
