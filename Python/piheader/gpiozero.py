# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""gpiozero's pins on macOS: its own factory for lgpio, on our lgpio. It only needs to be told which board this is."""
from gpiozero.pins.lgpio import LGPIOFactory

import piheader


class HeaderFactory(LGPIOFactory):
    def _get_revision(self):
        return piheader.revision()
