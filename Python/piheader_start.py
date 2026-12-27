# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""Runs when Python starts, so it does as little as it can."""
import os
import sys


def _gpiozero(module):
    """gpiozero's own factories read the board's revision from Linux's files."""
    import piheader
    module.get_pi_revision = piheader.revision


def _gpiodevice(module):
    """gpiodevice, which Pimoroni's libraries use, looks for chips in /dev and for the board's name in Linux's files."""
    import types
    import piheader
    real = module.glob
    module.glob = types.SimpleNamespace(glob=lambda pattern: ["/dev/gpiochip0"] if pattern == module.CHIP_GLOB else real.glob(pattern))
    module.platform.pi.get_name = lambda: "Raspberry Pi 5" if piheader.look()[0] == piheader.OK else None


def _is_pi():
    try:
        import piheader
    except ImportError:
        return False
    return piheader.has_driver()


def _blinka(module):
    if _is_pi():
        import piheader.blinka
        piheader.blinka.CHANGES[module.__name__](module)


def _w1thermsensor(module):
    """w1thermsensor reads the files that Linux has for the sensors on its 1-Wire line."""
    if _is_pi():
        import piheader.w1
        piheader.w1.CHANGES[module.__name__](module)


class _Instead:
    """Loads a module of ours under the name of one that cannot work here."""

    def create_module(self, spec):
        return None

    def exec_module(self, module):
        import piheader.blinka
        piheader.blinka.INSTEAD[module.__name__](module)


class _Finder:
    """When one of these modules is loaded, it gets our answers instead of those of Linux's files. Its own files stay as they are."""
    # What each of Blinka's modules gets is in INSTEAD in piheader/blinka.py. Their names are here again so that blinka.py is loaded only when one of them is wanted.
    changes = {"gpiozero.pins.local": _gpiozero, "gpiodevice": _gpiodevice, "w1thermsensor.core": _w1thermsensor, "w1thermsensor.async_core": _w1thermsensor, **dict.fromkeys((
        "adafruit_platformdetect", "adafruit_blinka.platform_dependencies", "adafruit_blinka.microcontroller.generic_linux.raspberry_pi_pin",
        "adafruit_blinka.microcontroller.generic_linux.i2c", "adafruit_blinka.microcontroller.generic_linux.spi", "Adafruit_PureIO.smbus", "Adafruit_PureIO.spi",
        "adafruit_extended_bus", "adafruit_blinka_raspberry_pi_pwm", "adafruit_dht", "onewireio", "adafruit_onewire.bus",
        "adafruit_ds18x20", "adafruit_hx711.hx711", "neopixel", "neopixel_spi"), _blinka)}
    instead = {"adafruit_blinka.microcontroller.bcm283x.pulseio.PulseIn", "adafruit_raspberry_pi5_neopixel_write"}

    def __init__(self):
        self.busy = set()

    def find_spec(self, name, path=None, target=None):
        if name in self.instead and _is_pi():
            import importlib.machinery
            return importlib.machinery.ModuleSpec(name, _Instead())
        if name not in self.changes or name in self.busy:
            return None
        import importlib.util
        self.busy.add(name)
        try:
            spec = importlib.util.find_spec(name)
        finally:
            self.busy.discard(name)
        if spec is not None and hasattr(spec.loader, "exec_module"):        # Python 3.9's loader for zip files has none
            load = spec.loader.exec_module

            def exec_module(module):
                load(module)
                if module.__name__ == name:         # one loader serves all modules of a zip file
                    self.changes[name](module)
            spec.loader.exec_module = exec_module
        return spec


def begin():
    # gpiozero looks only for Linux's pins by itself. Who has chosen something else keeps it.
    os.environ.setdefault("GPIOZERO_PIN_FACTORY", "macos")
    sys.meta_path.insert(0, _Finder())
