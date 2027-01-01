# pitayaOS Settings

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Documents/Images/PiSettings-dark.png">
  <img src="Documents/Images/PiSettings-light.png" alt="Two windows of pitayaOS Settings: the 40 pins of the header with who uses them, and the processor's temperature with the fan's curve">
</picture>

Tools for macOS on a Raspberry Pi 5: an app that shows how the board is doing, the commands that Raspberry Pi owners know, and the pins of the header for Swift, C and Python.

| | |
|---|---|
| **pitayaOS Settings** | An app in the manner of System Settings, with a menu bar icon and a widget: temperature, power supply, fan, clocks, Wi-Fi, where the Pi starts from, and the 40 pins with who uses them |
| `vcgencmd`, `pinctrl`, `i2cdetect` | The commands known from Raspberry Pi OS. `vcgencmd` has only those that read |
| `raspi-config` | Raspberry Pi's own tool, changed to work with macOS: the same menus, words and arguments. [What differs](raspi-config/PORTING.md) |
| `rpi-eeprom-config`, `rpi-eeprom-update` | The bootloader's settings, such as the start order, and its version, as on Raspberry Pi OS. [What differs](rpi-eeprom/PORTING.md) |
| `pigpiod` | Speaks pigpio's protocol, for programs on the same Mac |
| `Python` | `lgpio`, `smbus2`, `smbus`, `spidev` and `gpiod`. gpiozero, `RPi.GPIO` and Adafruit's Blinka run on them unchanged |
| `PiPins`, `PiHeader`, `PiKit` | The pins for Swift, the pins for C, and the state of the board for Swift |

[Documents/Using.md](Documents/Using.md) has the drivers that it needs on a Pi, its limits, and how to use the pins in your own program. [Coming from Linux](Documents/ComingFromLinux.md) says which projects run, and what to change in them. [pigpio](Documents/pigpio.md) has a page of its own.

## Build

You need macOS 26.5 and Xcode 27.3, on a Mac with Apple silicon.

```sh
Tools/build.sh          # the app into build/ReleaseData/Build/Products/Release, the commands into build/install, and Python packages into build/wheels
Tools/build.sh test     # all tests
```

The builds are signed "ad hoc". They run on your Mac, and on the Pi if you copy them there: [how](Documents/Using.md#the-commands-on-a-pi). To hand out builds, choose your team in Xcode.

## Licence

Apache 2.0, see [LICENSE](LICENSE), but for Raspberry Pi's scripts: `raspi-config/raspi-config` is under the [MIT License](raspi-config/LICENSE), and `rpi-eeprom/rpi-eeprom-update` under [BSD-3-Clause](rpi-eeprom/LICENSE). Files with parts of theirs say so at the top. [CREDITS.md](CREDITS.md) names the parts and projects of others.

**The Pitaya name and logo are not covered by the licence.** All rights to them are reserved. A version of your own needs its own icon: put it in the place of `PiSettings/AppIcon.icon` and of `MenuBarLogo.svg` in `PiSettings/Assets.xcassets`, under the same names.

Raspberry Pi is a trademark of Raspberry Pi Ltd. `raspi-config`, `rpi-eeprom-config` and `rpi-eeprom-update` are their tools, changed here to work with macOS, and keep their names. This project is not affiliated with or endorsed by Raspberry Pi Ltd.
