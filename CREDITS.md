# Credits

## Parts under a licence of their own

### raspberrypi/utils

Two parts follow programs in [raspberrypi/utils](https://github.com/raspberrypi/utils), which are under the BSD 3-Clause licence.

| Here | From |
|---|---|
| `PiHeader/Names.c`: the table with the names of the pins' functions. `pinctrl/Tool.swift`: the form of the output, and parts of the help | `pinctrl`. Copyright (c) 2023, Raspberry Pi Ltd. |
| `vcgencmd/Tool.swift`: the help | `vcgencmd`. Copyright (c) 2012, Broadcom Europe Ltd |

Their licence:

```
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:
    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above copyright
      notice, this list of conditions and the following disclaimer in the
      documentation and/or other materials provided with the distribution.
    * Neither the name of the copyright holder nor the
      names of its contributors may be used to endorse or promote products
      derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### smbus2

`Python/smbus2/smbus2.py` has parts of [smbus2](https://github.com/kplindegaard/smbus2): the table `I2cFunc` and some short pieces.

```
The MIT License (MIT)

Copyright (c) 2017, 2020 Karl-Petter Lindegaard

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### raspi-config

`raspi-config/raspi-config` is Raspberry Pi's [script](https://github.com/RPi-Distro/raspi-config), changed for macOS. It is under the MIT License, Copyright (c) 2012 Alex Bradbury: [raspi-config/LICENSE](raspi-config/LICENSE). [What was changed](raspi-config/PORTING.md).

### rpi-eeprom

`rpi-eeprom/rpi-eeprom-update` is Raspberry Pi's [script](https://github.com/raspberrypi/rpi-eeprom), changed for macOS. `raspi-config-helper/Bootloader.swift`, which is `rpi-eeprom-config`, is written anew after their Python script, and has its options, messages and help. Both are under the BSD 3-Clause licence, Copyright 2019, Raspberry Pi (Trading) Ltd.: [rpi-eeprom/LICENSE](rpi-eeprom/LICENSE). [What was changed](rpi-eeprom/PORTING.md). Their bootloader images, which that file also speaks of, are not here: the command fetches them from Raspberry Pi.

### When you hand out builds

The licences of `raspi-config` and `rpi-eeprom` are in `build/install/usr/local/share/doc`, and stay with the commands.

If you hand out `vcgencmd`, `pinctrl`, `pigpiod`, `PiPins.framework`, `libPiHeader.dylib`, the Python packages or pitayaOS Settings, these notices have to go with them.

## Projects whose interface this one has

Apart from the parts above, the code is our own. Names, numbers, results and some error texts are theirs, so that programs find what they expect.

| Here | Project | Licence | Used |
|---|---|---|---|
| `Python/lgpio.py` | [lg](https://github.com/joan2937/lg) | Unlicense | Documentation and source |
| `pigpiod` | [pigpio](https://github.com/joan2937/pigpio) | Unlicense | Documentation and source |
| `Python/smbus2` | [smbus2](https://github.com/kplindegaard/smbus2) | MIT, Copyright (c) 2017, 2020 Karl-Petter Lindegaard | Documentation and source |
| `Python/spidev.py` | [py-spidev](https://github.com/doceme/py-spidev) | MIT | Its README |
| `Python/smbus.py` | python-smbus | GPL | The public list of its calls. Its source was not used |
| `Python/gpiod` | [libgpiod](https://libgpiod.readthedocs.io) | LGPL | The public documentation. Its source was not used |
| `i2cdetect` | i2c-tools | GPL | The manual page. Its source was not used |
| `Python/piheader` | Adafruit's [Blinka](https://github.com/adafruit/Adafruit_Blinka), PureIO, onewire, ds18x20, hx711 and neopixel; [w1thermsensor](https://github.com/timofurrer/w1thermsensor) | MIT | Documentation and source |

## Libraries that this one supports

`Python/piheader` answers what these ask Linux. They stay unchanged and are not part of this project: [gpiozero](https://github.com/gpiozero/gpiozero) (BSD 3-Clause), [rpi-lgpio](https://github.com/waveform80/rpi-lgpio) (MIT), Adafruit's [Blinka](https://github.com/adafruit/Adafruit_Blinka), PlatformDetect, PureIO and CircuitPython libraries (MIT), [w1thermsensor](https://github.com/timofurrer/w1thermsensor) (MIT), Pimoroni's gpiodevice (MIT).

Sensors and strips of LEDs are written from their makers' data sheets. The meaning of the firmware's answers and of the board's revision codes is from [Raspberry Pi's documentation](https://www.raspberrypi.com/documentation/).

The pictures of the boards were modelled for this project and rendered with Blender. Sizes were measured in photos and in published drawings of the boards. None of those is included.

## Not under the Apache licence: the Pitaya name and logo

The Pitaya name and logo are not covered by the licence. All rights to them are reserved. These files are left out of it:

- `PiSettings/AppIcon.icon`, with its pictures `logo-color.png` and `logo-white.png`
- `PiSettings/Assets.xcassets/MenuBarLogo.imageset/MenuBarLogo.svg`

A version of your own needs its own icon: `PiSettings/LOGO.txt` says where to put it.
