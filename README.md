# PiUtilities

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Documents/Images/PiSettings-dark.png">
  <img src="Documents/Images/PiSettings-light.png" alt="Two windows of Pi Settings: the 40 pins of the header with who uses them, and the processor's temperature with the fan's curve">
</picture>

Tools for macOS on a Raspberry Pi 5: an app that shows how the board is doing, the commands that Raspberry Pi owners know, and the pins of the header for Swift, C and Python.

**On a Pi, most of it needs drivers, which are projects of their own.** Without them it builds, the tests run on any Mac with Apple silicon, and debug builds show a simulated board. On a Pi without a driver, the commands say that it is missing, and Pi Settings leaves out the pages that need it.

How macOS gets onto a Raspberry Pi 5 is not part of this project. The [kernel](https://github.com/pitayaOS/xnu), the [device trees](https://github.com/pitayaOS/DeviceTrees) and the drivers [in the table below](#what-works) are public. **The loader is not public yet**, and without it macOS does not start on a Pi.

## What is in it

| | |
|---|---|
| **Pi Settings** | An app in the manner of System Settings, with a menu bar icon and a widget: temperature, power supply, fan, clocks, Wi-Fi, and the 40 pins with who uses them |
| `vcgencmd`, `pinctrl`, `i2cdetect` | The commands known from Raspberry Pi OS. `vcgencmd` has only those that read |
| `piconfig` | Answers the questions that scripts ask `raspi-config`, such as `piconfig nonint get_i2c`. It can also choose how macOS starts, with a script that is not public yet |
| `pigpiod` | Speaks pigpio's protocol, for programs on the same Mac |
| `Python` | `lgpio`, `smbus2`, `smbus`, `spidev` and `gpiod`. gpiozero, `RPi.GPIO` and Adafruit's Blinka run on them unchanged |
| `PiPins`, `PiHeader`, `PiKit` | The pins for Swift, the pins for C, and the state of the board for Swift |

[Coming from Linux](Documents/ComingFromLinux.md) says which projects run, and what to change in them. [pigpio](Documents/pigpio.md) has a page of its own.

## What works

Seen on a Raspberry Pi 5 with macOS 26.5:

| | Driver |
|---|---|
| Temperature, throttling, clocks, voltages | [BroadcomBCM2712Mailbox](https://github.com/pitayaOS/BroadcomBCM2712/blob/main/Documents/BroadcomBCM2712Mailbox.md) |
| Highest processor speed that is set | [BroadcomBCM2712Clocks](https://github.com/pitayaOS/BroadcomBCM2712/blob/main/Documents/BroadcomBCM2712Clocks.md) |
| Fan speed | [RP1Fan](https://github.com/pitayaOS/RP1/blob/main/Documents/RP1Fan.md) |
| Speed of PCI Express | [BroadcomBCM2712PCIe](https://github.com/pitayaOS/BroadcomBCM2712/blob/main/Documents/BroadcomBCM2712PCIe.md) |
| Restart of the Wi-Fi chip, when 5 GHz is slow | [InfineonCYW43455](https://github.com/pitayaOS/InfineonCYW43455) |
| GPIO, PWM, I2C and SPI, with a sensor on I2C and a microcontroller on SPI | [RP1Header](https://github.com/pitayaOS/RP1/blob/main/Documents/RP1Header.md) |

Not tried on a Pi, or missing:

| | |
|---|---|
| Displays, NeoPixels | Run in the tests only, on a simulated header |
| DS18B20 and HX711 | Tried with a microcontroller that plays the sensor, not with a real one |
| A quieter curve for the fan, "Cooler" in Pi Settings | Not tried |
| Notifications, opening at login | Not tried |
| Choice of desktop or text console | Not tried. Needs a script that is not public |
| Green light that flashes with the disks | The driver does not exist yet |
| The bootloader's settings | Shown for the simulated board only |
| Compute Module 5, Raspberry Pi 500 and 500+ | Not tried |

## Limits

- Nothing here changes the bootloader's settings, `config.txt` or the processor's speed.
- macOS cannot keep exact times for a program. pigpio's waves are refused with an error; lgpio's waves run, but their times are only rough.
- Cameras, displays on the display connectors and sound over I2S are not supported.

## Build

You need macOS 26.5 and Xcode 27.3, on a Mac with Apple silicon.

```sh
Tools/build.sh          # into build/ReleaseData/Build/Products/Release, and Python packages into build/wheels
Tools/build.sh test     # all tests
```

The builds are signed "ad hoc". They run on your Mac, and on the Pi if you copy them there with `scp`. To hand out builds, choose your team in Xcode.

**Up to commit 5a857ac, Pi Settings did not start if it was built from here:** macOS refused to load the app's own libraries. If you built it before, please build it again.

To try it without a Pi, run the scheme "Pi Settings" in Xcode: it shows a simulated board. `Tools/build.sh test` also makes debug builds of the commands, which can do the same:

```sh
PINCTRL_SIMULATE=1 build/DerivedData/Build/Products/Debug/pinctrl
```

`VCGENCMD_SIMULATE`, `I2CDETECT_SIMULATE`, `PICONFIG_SIMULATE` and `PIGPIOD_SIMULATE` work in the same way.

Pi Settings also gives macOS a picture of the board, for About This Mac. `Tools/remove_pi_settings.sh` deletes the app and takes the picture back.

Tests with other people's Python libraries are skipped unless those are installed. [libraries.txt](Python/tests/libraries.txt) says how.

## Use the pins in your own program

```swift
import PiPins

let led = try OutputPin(17)
try led.turnOn()
try await Task.sleep(for: .seconds(1))
```

```c
#include "PiHeader.h"

int error = ph_claim(1u << 17);
if (!error) error = ph_set_up(1u << 17, kGPIOOutput, kGPIOPullAsIs, 1u << 17);
if (error) puts(ph_error_text(error));
```

Swift needs `PiPins.framework` and `libPiHeader.dylib` beside it. C needs the dylib, and `PiHeader.h` and `HeaderCalls.h` from the folder `PiHeader`. Pins go back to what they were when the program ends.

## Licence

Apache 2.0, see [LICENSE](LICENSE). [CREDITS.md](CREDITS.md) names the parts and projects of others.

**The Pitaya name and logo are not covered by the licence.** All rights to them are reserved. A version of your own needs its own icon: put it in the place of `PiSettings/AppIcon.icon` and of `MenuBarLogo.svg` in `PiSettings/Assets.xcassets`, under the same names.

Raspberry Pi is a trademark of Raspberry Pi Ltd. This project is not affiliated with or endorsed by Raspberry Pi Ltd.
