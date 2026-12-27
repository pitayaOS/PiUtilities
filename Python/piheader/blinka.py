# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""What Adafruit's Blinka asks Linux, answered by macOS on a Raspberry Pi 5. Its packages stay as they are: piheader_start calls one of these functions for each of the
modules below when it has been loaded, and only where the header's driver answers. On other Macs, and with a USB adapter, nothing is changed.

Tried with Adafruit-Blinka 10.6.0, PlatformDetect 3.91.0, PureIO 1.1.13, Blinka-Raspberry-Pi-PWM 1.0.2 and extended-bus 1.0.2.
"""
import contextlib
import ctypes
import errno
import os
import re
import struct
import sys
import time
import types

import piheader as _ph
from piheader.spi import SpiDev, check_speed


def _is_chosen():
    """Not if Blinka works with a board on USB."""
    from adafruit_blinka.agnostic import detector
    return bool(detector.board.any_raspberry_pi_5_board)


# MARK: Which board

def _platformdetect(module):
    """It reads the revision from /proc/cpuinfo, and has no answer at all on macOS. What it finds by itself or in a BLINKA_ variable comes first."""
    chip_of, field_of = module.Chip.id.fget, module.Detector.get_cpuinfo_field

    def chip(self):
        found = chip_of(self)
        if found is None and os.environ.get("BLINKA_FORCEBOARD", "RASPBERRY_PI_5") == "RASPBERRY_PI_5":
            found = self._chip_id = "BCM2XXX"
        return found
    module.Chip.id = property(chip)
    module.Detector.get_cpuinfo_field = lambda self, field: f"{_ph.revision():x}" if field == "Revision" else field_of(self, field)


def _dependencies(module):
    """pip would fetch Linux's gpiod. So Blinka does not offer that, and says where ours is."""
    real = module.install_missing_platform_dependencies

    def check(detector, *arguments, **named):
        if os.environ.get("BLINKA_SKIP_DEPENDENCY_CHECK") != "1" and detector.board.any_raspberry_pi_5_board:
            if module.get_missing_platform_dependencies(detector):
                raise RuntimeError("Blinka needs the gpiod for macOS, which is not on PyPI. It is in the folder with piheader's package: "
                                   f"{sys.executable} -m pip install --no-index --find-links <that folder> gpiod")
            return False
        return real(detector, *arguments, **named)
    module.install_missing_platform_dependencies = check
    asked = module.check_platform_dependency

    def check_one(detector, import_name, *arguments):
        # It would ask for a newer Python, which does not help: ours says what is the matter.
        if import_name != "adafruit_raspberry_pi5_neopixel_write" or not detector.board.any_raspberry_pi_5_board:
            asked(detector, import_name, *arguments)
    module.check_platform_dependency = check_one


def _pin(module):
    """It looks for /dev/gpiochip*. The label and the number of lines come from our gpiod."""
    module._chip_paths = lambda: [module.Path("/dev/gpiochip0")]


# MARK: I2C, below Adafruit_PureIO.smbus: what open("/dev/i2c-1") and ioctl() are to it

class _NobodyThere(OSError, ValueError):
    """Scripts try a second address after a ValueError, which Adafruit's I2CDevice raises where nobody answers."""


class _I2CFile:
    handle = 0

    def __init__(self, name, *_, **__):
        number, handle = re.fullmatch(r"/dev/i2c-(\d+)", name), ctypes.c_int()
        result = _ph.library.ph_i2c_open(int(number[1]), 100000, 0, ctypes.byref(handle)) if number else _ph.NO_BUS
        if result in (_ph.NO_BUS, _ph.BAD_ARGUMENT):
            raise FileNotFoundError(errno.ENOENT, "No such bus", name)
        self._check(result, (_ph.holder_text(2) or _ph.holder_text(3)) if result == _ph.BUSY else None)
        self.handle, self.address, self.unsure = handle.value, 0, set()

    @staticmethod
    def _check(result, text=None):
        if result == _ph.NO_DRIVER:         # not ENOENT, which Blinka turns into "Make sure I2C is enabled"
            raise OSError(errno.ENODEV, _ph.error_text(result))
        if result != _ph.OK:
            raise _ph.os_error(result, text)

    def close(self):
        handle, self.handle = self.handle, 0
        if handle:
            _ph.library.ph_bus_close(handle)

    __del__ = close

    def fileno(self):
        return self

    def set_speed(self, speed):
        self._check(_ph.library.ph_i2c_set_up(self.handle, min(speed, 1000000), 0))

    def transfer(self, address, *parts):
        if sum(part if isinstance(part, int) else len(part) for part in parts) > _ph.I2C_BYTES:
            raise OSError(errno.EINVAL, f"One transfer can have {_ph.I2C_BYTES} bytes, those written and those read together.")
        result, read = _ph.i2c_transfer(self.handle, address, parts)
        text = f"No device answers at address 0x{address:02x}." if result == _ph.NO_DEVICE else None
        if address in self.unsure:
            self.unsure.discard(address)
            if text:
                raise _NobodyThere(_ph.EREMOTEIO, text)
        self._check(result, text)
        return read

    def read(self, count):
        return self.transfer(self.address, count)

    def write(self, data):
        data = memoryview(data).tobytes()       # as a file: no number, which bytes() would take for a length
        if data:
            self.transfer(self.address, data)
        else:
            self._ask()
        return len(data)

    def _ask(self):
        """Adafruit's I2CDevice writes nothing to learn whether a device is there. If the driver cannot send an address alone, a byte is read. Some sensors, such as SHT3x and
        SHT4x, refuse that until they have got a command. So no answer to it is no error: if nobody is there, the first real transfer says so."""
        result, _ = _ph.i2c_transfer(self.handle, self.address, [b""])
        if result == _ph.UNSUPPORTED:
            result, _ = _ph.i2c_transfer(self.handle, self.address, [1])
            if result == _ph.NO_DEVICE:
                self.unsure.add(self.address)
                return
        self._check(result, f"No device answers at address 0x{self.address:02x}." if result == _ph.NO_DEVICE else None)


def _smbus(module):
    def ioctl(file, request, argument):
        if request == module.I2C_SLAVE:
            file.address = argument
        elif request == module.I2C_RDWR:
            messages = argument.msgs[:argument.nmsgs]
            if any(message.flags & ~module.I2C_M_RD or message.addr != messages[0].addr for message in messages):
                raise OSError(errno.EOPNOTSUPP, "Only plain reads and writes for one address are possible.")
            read = file.transfer(messages[0].addr, *(message.len if message.flags else ctypes.string_at(message.buf, message.len) for message in messages))
            for message in messages:
                if message.flags:
                    ctypes.memmove(message.buf, read[:message.len], message.len)
                    read = read[message.len:]
        else:
            raise OSError(errno.ENOTTY, "Not possible on this bus.")
        return 0
    module.open, module.ioctl = _I2CFile, ioctl


def _i2c(module):
    """Linux cannot set the speed, so Blinka warns and goes on. Here it can."""
    real = module.I2C.__init__

    def __init__(self, bus_num, mode=module.I2C.MASTER, baudrate=None):
        real(self, bus_num, mode)
        if baudrate is not None:
            if baudrate <= 0:
                raise ValueError("The frequency is in Hz, above 0.")
            self._i2c_bus._device.set_speed(int(baudrate))
    module.I2C.__init__ = __init__


# MARK: SPI, below Adafruit_PureIO.spi: what os.open("/dev/spidev1.0") and ioctl() are to it

class _SPIFile:
    def __init__(self, name):
        bus, select = map(int, re.fullmatch(r"/dev/spidev(\d+)\.(\d+)", name).groups())
        self.device, self.mode, self.speed = SpiDev(), 0, 0
        self.device.no_cs = select == _ph.SPI_NO_SELECT
        self.device.open(bus, 0 if select == _ph.SPI_NO_SELECT else select)

    def set_mode(self, mode):
        if mode & ~0x47:        # CPHA, CPOL, CS_HIGH, NO_CS
            raise OSError(errno.EINVAL, "This bus has only modes 0 to 3, a chip select that is active high, and none.")
        if mode != self.mode:   # each is a call into the driver, and Blinka sets it before every transfer
            self.device.mode, self.device.cshigh = mode & 3, bool(mode & 4)
            if (mode ^ self.mode) & 0x40:
                self.device.no_cs = bool(mode & 0x40)
            self.mode = mode


def _spi(module):
    spi = module.SPI
    names = {getattr(spi, name)[1]: name[5:] for name in vars(spi) if name.startswith(("_IOC_RD_", "_IOC_WR_"))}

    def ioctl(file, request, argument, _=False):
        if request == spi._IOC_MESSAGE:
            write, read, length, speed, pause, bits, *_ = struct.unpack(spi._IOC_TRANSFER_FORMAT, argument)
            file.device._check_bits(bits)
            result = file.device._transfer(ctypes.string_at(write, length) if write else None, length, bool(read), speed or file.speed, pause)
            if read:
                ctypes.memmove(read, result, length)
            return length
        name = names[request]
        if name.startswith("RD_"):
            argument[0] = {"RD_MAX_SPEED_HZ": file.speed or file.device.max_speed_hz, "RD_BITS_PER_WORD": 8, "RD_MODE": file.mode, "RD_MODE32": file.mode}.get(name, 0)
        else:
            value = struct.unpack("=" + ("I" if len(argument) == 4 else "B"), argument)[0]
            if name == "WR_MAX_SPEED_HZ":
                if not value:
                    raise OSError(errno.EINVAL, "The speed is in Hz, above 0.")
                check_speed(value)
                file.speed = value          # goes with each transfer, without a call of its own
            elif name in ("WR_MODE", "WR_MODE32"):
                file.set_mode(value)
            elif name == "WR_BITS_PER_WORD":
                file.device._check_bits(value)
            elif value:
                raise OSError(errno.EINVAL, "Not possible on this bus.")
        return 0

    def answered(*arguments):
        try:
            return ioctl(*arguments)
        except FileNotFoundError as error:      # the driver is away. Blinka would print "check if SPI is enabled in kernel!"
            raise OSError(errno.ENODEV, error.strerror) from None

    def exists(name):
        return re.fullmatch(r"/dev/spidev[01]\.([012]|255)", name) is not None
    module.ioctl = answered
    module.os = types.SimpleNamespace(open=lambda name, _: _SPIFile(name), O_RDWR=os.O_RDWR, environ=os.environ, path=types.SimpleNamespace(exists=exists))


def _bus_spi(module):
    """busio.SPI() selects nobody, as in CircuitPython: the library does that with a pin. On Linux the kernel moves CE0 all the same."""
    real, real_init = module.SPI.__init__, module.SPI.init
    module.SPI.__init__ = lambda self, portid: real(self, portid if isinstance(portid, tuple) else (portid, _ph.SPI_NO_SELECT))

    def init(self, *arguments, **named):
        """This is configure(), after which the library selects its device. Blinka hands the mode on only with the transfer, and the device would take the clock's move for an edge."""
        real_init(self, *arguments, **named)
        # The transfer sets it again and says what is wrong. An error here would leave the bus locked for good, as SPIDevice has no way out of configure().
        with contextlib.suppress(OSError):
            self._spi.mode = self.mode
    module.SPI.init = init


def _extended_bus(module):
    """Whether /dev/i2c-1 or /dev/spidev1.0 is there"""
    def exists(name):
        i2c = re.fullmatch(r"/dev/i2c-(\d+)", name)
        return _ph.library.ph_i2c_exists(int(i2c[1])) == _ph.OK if i2c else re.fullmatch(r"/dev/spidev[01]\.[012]", name) is not None
    module.path = types.SimpleNamespace(exists=exists)
    # It asks for 400000 where the script names nothing, and Linux ignores that. Here it would be used.
    module.ExtendedI2C.__init__.__defaults__ = (100000,)


# MARK: What needs exact times

def _pwm(module):
    from piheader.pulses import PWMEngine
    module._engine_for = PWMEngine


def _dht(module):
    """use_pulseio=False, which Adafruit's example has for a Pi, is only for Linux. PulseIn is the way that works here."""
    real = module.DHTBase.__init__

    def __init__(self, dht11, pin, trig_wait, use_pulseio, **named):
        real(self, dht11, pin, trig_wait, use_pulseio or _is_chosen(), **named)
    module.DHTBase.__init__ = __init__


def _onewireio(module):
    """Blinka's own is an empty shell."""
    if _is_chosen():
        from piheader.wire import OneWire
        module.OneWire = OneWire


def _limited(function):
    """One limit for all that belongs to it"""
    import functools
    from piheader import busy

    @functools.wraps(function)
    def limited(*arguments, **named):
        with busy.within():
            return function(*arguments, **named)
    return limited


def _onewire_bus(module):
    """One late bit, and the search begins anew at the same place."""
    from piheader import wire
    real = module.OneWireBus._search_rom
    module.OneWireBus._search_rom = lambda self, *arguments: wire.repeat(lambda: real(self, *arguments))
    module.OneWireBus.scan = _limited(module.OneWireBus.scan)


def _ds18x20(module):
    """Each command begins with a reset, so it can be repeated. And a sensor has to show that it measures: its old value would look like a new one."""
    from piheader import wire
    sensor = module.DS18X20
    sensor.temperature = property(_limited(sensor.temperature.fget), doc=sensor.temperature.__doc__)
    real_read, real_write = sensor._read_scratch, sensor._write_scratch
    sensor._read_scratch = lambda self, *arguments: wire.not_empty(wire.repeat(lambda: real_read(self, *arguments)))
    sensor._write_scratch = lambda self, *arguments: wire.repeat(lambda: real_write(self, *arguments))
    real_convert, real_start = sensor._convert_temp, sensor.start_temperature_read

    def begin(self):
        """The line, or None for a bus of another library, such as a DS2482 on I2C"""
        line = getattr(getattr(self._device, "_bus", None), "_ow", None)
        if not isinstance(line, wire.Line):
            return None
        if not getattr(self, "_has_power", False):
            line.check_power(bytes(self._address.rom))
            self._has_power = True
        line.begin(bytes(self._address.rom))
        return line

    def _convert_temp(self, timeout=1):
        start, line = time.monotonic(), begin(self)
        if line is None:
            return real_convert(self, timeout)
        if timeout > 0 and not line.wait(timeout):
            raise RuntimeError("Timeout waiting for conversion to complete.")
        return time.monotonic() - start

    def start_temperature_read(self):
        return real_start(self) if begin(self) is None else module._CONVERSION_DELAY[self.resolution]
    sensor._convert_temp, sensor.start_temperature_read = _convert_temp, start_temperature_read


def _hx711(module):
    """It asks for interrupts to be switched off, which Blinka does not have. The driver does it, for the pins of the header."""
    from piheader import scales
    real = module.read_fast

    def read_fast(clock_pin, data_pin, size):
        import digitalio
        if not _is_chosen() or not all(isinstance(pin, digitalio.DigitalInOut) for pin in (clock_pin, data_pin)):
            return real(clock_pin, data_pin, size)
        word = scales.read_word(data_pin._pin.id, clock_pin._pin.id, size)
        return (word + 1 << size - 24) - 1              # the bits after the value are ones
    module.read_fast = read_fast
    module.HX711.read_channel_blocking = _limited(module.HX711.read_channel_blocking)


def _colours(strip):
    return len(strip.get("pixel_order") or ()) or strip.get("bpp", 3)


def _is_adafruits(module):
    return "adafruit" in getattr(module, "__repo__", "")        # and not a file of one's own that has this name


def _neopixel(module):
    """It says at once which pin works, and not with the first picture."""
    if not _is_adafruits(module):
        return
    from piheader import strips
    real = module.NeoPixel.__init__

    def __init__(self, pin, n, **named):
        if _is_chosen():
            strips.check_pin(getattr(pin, "id", pin))
            strips.check_length(n * _colours(named))
        real(self, pin, n, **named)
    module.NeoPixel.__init__ = __init__


def _neopixel_spi(module):
    """Blinka cuts what it sends into pieces of 4096 bytes, and a strip takes the pause between two for the end."""
    if not _is_adafruits(module):
        return
    from piheader import strips
    strip = module.NeoPixel_SPI
    real, real_transmit = strip.__init__, strip._transmit

    def __init__(self, spi, n, **named):
        if _is_chosen():
            named.setdefault("frequency", strips.SPEED)         # its own gives 640 ns for a 1, and some strips ask for 650
            named.setdefault("reset_time", strips.REST)         # 80 us are too short for the newer ones
        real(self, spi, n, **named)
        if _is_chosen():
            strips.check_length(len(self._spibuf) // 8, rests=2 * len(self._reset))
            self._spi.spi._spi._spi.chunk_size = _ph.SPI_BYTES  # below SPIDevice, busio and Blinka's SPI: that of Adafruit_PureIO

    def _transmit(self, buffer):
        if _is_chosen():
            strips.until_whole(lambda: real_transmit(self, buffer))
        else:
            real_transmit(self, buffer)
    strip.__init__, strip._transmit = __init__, _transmit


CHANGES = {
    "adafruit_platformdetect": _platformdetect,
    "adafruit_blinka.platform_dependencies": _dependencies,
    "adafruit_blinka.microcontroller.generic_linux.raspberry_pi_pin": _pin,
    "adafruit_blinka.microcontroller.generic_linux.i2c": _i2c,
    "adafruit_blinka.microcontroller.generic_linux.spi": _bus_spi,
    "Adafruit_PureIO.smbus": _smbus,
    "Adafruit_PureIO.spi": _spi,
    "adafruit_extended_bus": _extended_bus,
    "adafruit_blinka_raspberry_pi_pwm": _pwm,
    "adafruit_dht": _dht,
    "onewireio": _onewireio,
    "adafruit_onewire.bus": _onewire_bus,
    "adafruit_ds18x20": _ds18x20,
    "adafruit_hx711.hx711": _hx711,
    "neopixel": _neopixel,
    "neopixel_spi": _neopixel_spi,
}


# MARK: Modules that ours stand in for

def _pulse_in(module):
    """Blinka's own starts a program for Linux."""
    from piheader.pulses import PulseIn
    module.PulseIn = PulseIn


def _neopixel_write(module):
    from piheader import strips
    module.neopixel_write = strips.write


INSTEAD = {
    "adafruit_blinka.microcontroller.bcm283x.pulseio.PulseIn": _pulse_in,
    "adafruit_raspberry_pi5_neopixel_write": _neopixel_write,
}
