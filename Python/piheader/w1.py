# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""The folder /sys/bus/w1/devices for w1thermsensor, without a file system: what it lists and opens there comes from the sensors on the 1-Wire line.

On Linux config.txt says which pin that is, and it is GPIO 4 if nothing else is said. Here the variable PIHEADER_W1_PIN says it. The pin is taken only while somebody reads, so several
programs can use the same sensors.
"""
import contextlib
import errno
import io
import os
import threading
import time

import piheader as _ph
from piheader import wire
from piheader.busy import within

PIN = 4
_PATIENCE = 15                  # seconds that another program may keep the line: more than busy.LIMIT
_PAUSE = 0.03                   # and that this one leaves it free after each use, so that a program that reads without a pause does not keep all others out
_lock = threading.RLock()
_known = {}                     # name: address, of those that were seen
_freed = 0.0                    # when this program let go of the line


def _begin_child():
    global _lock
    _lock = threading.RLock()


os.register_at_fork(after_in_child=_begin_child)


def pin():
    text = os.environ.get("PIHEADER_W1_PIN", str(PIN))
    if not text.isdecimal() or int(text) >= _ph.PINS:
        raise ValueError(f"PIHEADER_W1_PIN is the number of a GPIO, 0 to {_ph.PINS - 1}, and not {text!r}.")
    return int(text)


@contextlib.contextmanager
def _line():
    global _freed
    with _lock:
        time.sleep(max(0, min(_PAUSE, _freed + _PAUSE - time.monotonic())))
        end = time.monotonic() + _PATIENCE
        while True:
            try:
                line = wire.Line(pin())
                break
            except OSError as error:
                if error.errno != errno.EBUSY or time.monotonic() > end:
                    raise
            time.sleep(0.005)
        try:
            with line, within():
                yield line
        finally:
            _freed = time.monotonic()


def _name(address):
    """As Linux writes it: the kind, and the number with its highest digits first, without the checksum"""
    return f"{address[0]:02x}-{address[6:0:-1].hex()}"


def search():
    with _line() as line:
        found = {_name(address): address for address in line.search()}
    _known.clear()
    _known.update(found)
    return list(found)


def _find(name):
    address = _known.get(name)
    if address is None:
        search()
        address = _known.get(name)
    if address is None:
        raise FileNotFoundError(errno.ENOENT, "There is no such 1-Wire sensor", name)
    return address


def millidegrees(address, data):
    """DS18S20 counts in steps of half a degree, and says by two more numbers how far it is between them."""
    value = int.from_bytes(data[:2], "little", signed=True)
    if address[0] == 0x10 and data[7]:
        return (value >> 1) * 1000 - 250 + 1000 * (data[7] - data[6]) // data[7]
    if address[0] == 0x10:
        return value * 1000 // 2
    return (value & -1 << 3 - (data[4] >> 5 & 3)) * 1000 // 16         # with less than 12 bits its lowest ones mean nothing


def read(name):
    """The two lines of w1_slave"""
    address = _find(name)
    try:
        with _line() as line:
            line.check_power(address)
            if not line.convert(address):
                raise OSError(errno.ETIMEDOUT, "The 1-Wire sensor does not finish measuring.")
            data = line.scratchpad(address)
    except wire.Nobody:
        _known.pop(name, None)
        raise
    shown = data.hex(" ")
    return f"{shown} : crc={data[8]:02x} {'NO' if wire.crc(data) else 'YES'}\n{shown} t={millidegrees(address, data)}\n"


def set_resolution(name, bits, persist=False):
    """How exactly it measures, 9 to 12 bits. With persist the sensor also knows it after its power was off; its memory for that can be written some 50,000 times."""
    address = _find(name)
    with _line() as line:
        data = line.scratchpad(address)
        if wire.crc(data):
            raise OSError(errno.EIO, "The sensor's answer was disturbed.")
        # Its two limits for an alarm are written along, and stay.
        wanted = bytes([data[2], data[3], bits - 9 << 5 | 0x1F])
        line.ask(address, bytes([wire.WRITE]) + wanted)
        if line.scratchpad(address)[2:5] != wanted:
            raise OSError(errno.EIO, "The sensor did not take the resolution.")
        if persist:
            line.ask(address, bytes([wire.STORE]))
            is_done = line.wait(0.1)
            line.ask(address, bytes([wire.RECALL]))         # what it has stored, instead of what it was told
            if not (is_done and line.wait(0.1)) or line.scratchpad(address)[2:5] != wanted:
                raise OSError(errno.EIO, "The sensor did not store the resolution.")


class _File:
    def __init__(self, folder):
        self._folder = folder

    def __str__(self):
        return f"{self._folder}/w1_slave"

    def exists(self):
        with contextlib.suppress(FileNotFoundError):
            return bool(_find(self._folder.name))
        return False


class _Folder:
    def __init__(self, name):
        self.name = name

    def __str__(self):
        return f"/sys/bus/w1/devices/{self.name}"

    def __truediv__(self, name):
        if name != "w1_slave":
            raise FileNotFoundError(errno.ENOENT, "Only w1_slave is here", f"{self}/{name}")
        return _File(self)


class _Devices:
    def __str__(self):
        return "/sys/bus/w1/devices"

    def is_dir(self):
        return True

    exists = is_dir

    def iterdir(self):
        return iter([_Folder(name) for name in search()])

    def __truediv__(self, name):
        return _Folder(str(name))


# MARK: What w1thermsensor gets

def core(module):
    sensor = module.W1ThermSensor

    class NotReady(module.SensorNotReadyError):
        def __init__(self, text):
            module.W1ThermSensorError.__init__(self, text)
            self.sensor = None

    class Devices(_Devices):
        """Its errors are the library's, with our words: scripts wait for those."""

        def iterdir(self):
            try:
                return super().iterdir()
            except OSError as error:
                raise module.NoSensorFoundError(f"The 1-Wire line cannot be searched. {error.strerror}") from error

    def open_file(self, mode="r", *_, **__):
        if mode not in ("r", "rt"):
            raise PermissionError(errno.EACCES, "This is no file: it can only be read", str(self))
        try:
            return io.StringIO(read(self._folder.name))
        except (wire.Nobody, FileNotFoundError):
            raise                               # the library says that it cannot find it
        except OSError as error:
            raise NotReady(f"The 1-Wire sensor {self._folder.name} cannot be read now. {error.strerror}") from error
    _File.open = open_file
    sensor.BASE_DIRECTORY = Devices()

    def choose(self, resolution, persist=False):
        if not 9 <= resolution <= 12:
            raise ValueError(f"The given sensor resolution '{resolution}' is out of range (9-12)")
        try:
            set_resolution(self.slave_prefix + self.id, resolution, persist)
        except OSError as error:
            raise module.W1ThermSensorError(f"Failed to change resolution to {resolution} bit: {error}") from error
        return True
    sensor.set_resolution = choose


def async_core(module):
    """It would open the file itself."""
    import asyncio

    async def get_raw_sensor_strings(self):
        return await asyncio.get_running_loop().run_in_executor(None, module.W1ThermSensor.get_raw_sensor_strings, self)
    module.AsyncW1ThermSensor.get_raw_sensor_strings = get_raw_sensor_strings


CHANGES = {"w1thermsensor.core": core, "w1thermsensor.async_core": async_core}
