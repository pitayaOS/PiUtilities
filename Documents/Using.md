# Using PiUtilities

## Drivers

On a Pi, most of it needs drivers, which are projects of their own. Without a driver, the commands say that it is missing, and Pi Settings leaves out the pages that need it.

| | Driver |
|---|---|
| Temperature, throttling, clocks, voltages, and the bootloader's settings | [BroadcomBCM2712Mailbox](https://github.com/pitayaOS/BroadcomBCM2712/blob/main/Documents/BroadcomBCM2712Mailbox.md) |
| Highest processor speed that is set | [BroadcomBCM2712Clocks](https://github.com/pitayaOS/BroadcomBCM2712/blob/main/Documents/BroadcomBCM2712Clocks.md) |
| Fan speed | [RP1Fan](https://github.com/pitayaOS/RP1/blob/main/Documents/RP1Fan.md) |
| Speed of PCI Express | [BroadcomBCM2712PCIe](https://github.com/pitayaOS/BroadcomBCM2712/blob/main/Documents/BroadcomBCM2712PCIe.md) |
| Restart of the Wi-Fi chip, when 5 GHz is slow | [InfineonCYW43455](https://github.com/pitayaOS/InfineonCYW43455) |
| GPIO, PWM, I2C and SPI, with a sensor on I2C and a microcontroller on SPI | [RP1Header](https://github.com/pitayaOS/RP1/blob/main/Documents/RP1Header.md) |

## Limits

- Nothing here changes the processor's speed.
- The bootloader is changed only if all of its settings can be read, which needs a new BroadcomBCM2712Mailbox, and only on a Pi that starts from the drive with macOS, with no second drive of the same kind.
- **If the power fails while the bootloader updates itself after a restart, the Pi may not start any more.** That is so on Raspberry Pi OS too, without its A/B updates. A card made with Raspberry Pi Imager restores it.
- If Raspberry Pi OS has set up A/B updates of the bootloader on this Pi, a change from macOS takes them away again. The next A/B update there sets them up anew. The settings stay.
- macOS cannot keep exact times for a program. pigpio's waves are refused with an error; lgpio's waves run, but their times are only rough.
- With `sudo`, `raspi-config` sets the keyboard and the language for the login window and for new accounts too. That has not been tried on a Raspberry Pi yet.
- macOS always starts with its desktop. A start with a text console, as Raspberry Pi OS has it, is not possible yet.
- Changing the Wi-Fi network from the Pi itself has been tried on one, but not over a connection that uses the same Wi-Fi, and not with hidden networks or ones with WPA3 only.
- Cameras, displays on the display connectors and sound over I2S are not supported.
- The green light does not flash with the disks.

## The commands on a Pi

`build/install` has them as they belong there, in `/usr/local`. This copies them, with the right owner:

```sh
tar -C build/install/usr/local -cf - bin libexec share | ssh you@your-pi.local 'cat > commands.tar'
ssh -t you@your-pi.local 'sudo mkdir -p /usr/local && sudo tar -C /usr/local -xf commands.tar --uid 0 --gid 0 && rm commands.tar'
```

The Terminal finds them by itself. In a command that `ssh` gives to the Pi, write the whole path, such as `ssh you@your-pi.local /usr/local/bin/vcgencmd measure_temp`.

## Without a Pi

It builds and its tests run on any Mac with Apple silicon.

To try it without a Pi, run the scheme "Pi Settings" in Xcode: it shows a simulated board. `Tools/build.sh test` also makes debug builds of the commands, which can do the same:

```sh
PINCTRL_SIMULATE=1 build/DerivedData/Build/Products/Debug/pinctrl
```

`VCGENCMD_SIMULATE`, `I2CDETECT_SIMULATE`, `RASPI_CONFIG_SIMULATE` and `PIGPIOD_SIMULATE` work in the same way.

Pi Settings also gives macOS a picture of the board, for About This Mac. `Tools/remove_pi_settings.sh` deletes the app and takes the picture back.

Tests with other people's Python libraries are skipped unless those are installed. [libraries.txt](../Python/tests/libraries.txt) says how.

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
