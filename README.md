# PiUtilities

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Documents/Images/PiSettings-dark.png">
  <img src="Documents/Images/PiSettings-light.png" alt="Two windows of Pi Settings: the 40 pins of the header with who uses them, and the processor's temperature with the fan's curve">
</picture>

Tools for macOS on a Raspberry Pi 5: an app that shows how the board is doing, the commands that Raspberry Pi owners know, and the pins of the header for Swift, C and Python.

| | |
|---|---|
| **Pi Settings** | An app in the manner of System Settings, with a menu bar icon and a widget: temperature, power supply, fan, clocks, Wi-Fi, and the 40 pins with who uses them |
| `vcgencmd`, `pinctrl`, `i2cdetect` | The commands known from Raspberry Pi OS. `vcgencmd` has only those that read |
| `piconfig` | Answers the questions that scripts ask `raspi-config`, such as `piconfig nonint get_i2c`. It can also choose how macOS starts |
| `pigpiod` | Speaks pigpio's protocol, for programs on the same Mac |
| `Python` | `lgpio`, `smbus2`, `smbus`, `spidev` and `gpiod`. gpiozero, `RPi.GPIO` and Adafruit's Blinka run on them unchanged |
| `PiPins`, `PiHeader`, `PiKit` | The pins for Swift, the pins for C, and the state of the board for Swift |

[Documents/Using.md](Documents/Using.md) has the drivers that it needs on a Pi, its limits, and how to use the pins in your own program. [Coming from Linux](Documents/ComingFromLinux.md) says which projects run, and what to change in them. [pigpio](Documents/pigpio.md) has a page of its own.

## Build

You need macOS 26.5 and Xcode 27.3, on a Mac with Apple silicon.

```sh
Tools/build.sh          # into build/ReleaseData/Build/Products/Release, and Python packages into build/wheels
Tools/build.sh test     # all tests
```

The builds are signed "ad hoc". They run on your Mac, and on the Pi if you copy them there with `scp`. To hand out builds, choose your team in Xcode.

## Licence

Apache 2.0, see [LICENSE](LICENSE). [CREDITS.md](CREDITS.md) names the parts and projects of others.

**The Pitaya name and logo are not covered by the licence.** All rights to them are reserved. A version of your own needs its own icon: put it in the place of `PiSettings/AppIcon.icon` and of `MenuBarLogo.svg` in `PiSettings/Assets.xcassets`, under the same names.

Raspberry Pi is a trademark of Raspberry Pi Ltd. This project is not affiliated with or endorsed by Raspberry Pi Ltd.
