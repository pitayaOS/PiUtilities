# Using pitayaOS Settings

## Drivers

On a Pi, most of it needs drivers, which are projects of their own. Without a driver, the commands say that it is missing, and pitayaOS Settings leaves out the pages that need it.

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
- The text console, which is macOS without its desktop, needs a loader and a kernel that can start with it. Without them, `raspi-config` refuses it and pitayaOS Settings doesn't show it. With FileVault it also needs a display driver that can give the screen back.
- Changing the Wi-Fi network from the Pi itself has been tried on one, but not over a connection that uses the same Wi-Fi, and not with hidden networks or ones with WPA3 only.
- Cameras, displays on the display connectors and sound over I2S are not supported.
- The green light does not flash with the disks.

## Starting without the desktop

macOS can start with a login in text, as Raspberry Pi OS can. It is off unless you choose it.

**What you give up:** in a start with the text console, root can do more than macOS normally allows. macOS's `launchd` treats it as if System Integrity Protection were off, so root can switch off, stop and signal Apple's own services. Not every effect of that has been checked. What the kernel itself protects stays protected, such as macOS's own folders, and the next start with the desktop is as strict as always. Anybody who is root can ask for such a start. And background services that don't come from Apple may not start there: macOS refuses those that are signed only on the Mac they were built on, as by `swift build` or Homebrew. They run again with the desktop. Whether it refuses those with a Developer ID has not been tried. While macOS starts, its messages, network addresses among them, are on the screen before anybody has logged in.

To choose it, open pitayaOS Settings, "Startup", and set "macOS starts with" to the text console. `sudo raspi-config`, System Options, Boot has it too, or in one line `sudo raspi-config nonint do_boot_target B1`. After a restart macOS starts that way each time, until you go back.

- **The way back:** pitayaOS Settings needs the desktop. At the text console, with only a monitor and a keyboard, log in, type `sudo raspi-config`, choose System Options, Boot and Desktop, then Finish, and let it restart. Over SSH it is the same, or in one line: `sudo raspi-config nonint do_boot_target B2`.
- If the power goes in the first seconds of a start, the desktop can come once in its place. The text login is on behind it, on the serial port too, and so is an automatic login there. The start after that has the text console again, unless you choose the desktop.
- If macOS stops before the login appears, the next start can have the text console once more, as the choice is used up only when macOS saves its settings. After two such starts in a row without the power going off, the desktop comes. If you pull the plug each time it does not, and no key helps against that yet. It has not been seen so far.
- With FileVault the text console is experimental: only a single start with it has been tried. If the text login doesn't appear after the password, restart, and the desktop should come, or go back over SSH. FileVault's page for the password comes first, as always. After it the text console takes the screen, and you log in there once more. That takes a display driver that can give the screen back; without one it is refused, and then go back to the desktop before you turn on FileVault. At the page you have your own keyboard layout, at the text console the US one: a password with letters such as ä works at the page alone.
- The keyboard always has the US layout there. Type your password as on a US keyboard, whatever is printed on yours: with a German one, y and z are swapped, and - is the key to the right of 0. Letters such as ä or ß can't be typed. Nothing is shown while you type a password, so try such letters first where the login asks for the name.
- An account without a password can't log in there.
- The letters are small on a 4K display. macOS's kernel has one size only.
- It counts for this macOS only, not for another one on the same drive.
- Don't set `pitaya-text-…` in macOS's settings by hand. With it alone the desktop comes, and there each key arrives twice, so no password can be typed. Restart from the menu then, and the next start is right again.

What it takes from a loader that starts macOS on a Pi: if macOS's settings (nvram) have `pitaya-text-` and the first 8 letters of the volume group that it starts, as in `/chosen/apfs-preboot-uuid`, with the one byte `1`, it puts `text-start`, a 1 of 32 bits with the lowest byte first, into the device tree's node `/chosen` for the kernel, passes the boot arguments `hid-legacy-shim=1 -v vcmirror=1`, and takes the word out of the settings that it hands to macOS. It does all of that or nothing. In each start in which it could do so and macOS can save its settings, it sets `pitaya-text` in `/chosen` to a 2 of 32 bits. The kernel says with `sysctl kern.text_start` that it knows `text-start`.

## The commands on a Pi

`build/install` has them as they belong there, in `/usr/local`. This copies them, with the right owner:

```sh
tar -C build/install/usr/local -cf - bin libexec share | ssh you@your-pi.local 'cat > commands.tar'
ssh -t you@your-pi.local 'sudo mkdir -p /usr/local && sudo tar -C /usr/local -xf commands.tar --uid 0 --gid 0 && rm commands.tar'
```

The Terminal finds them by itself. In a command that `ssh` gives to the Pi, write the whole path, such as `ssh you@your-pi.local /usr/local/bin/vcgencmd measure_temp`.

## Without a Pi

It builds and its tests run on any Mac with Apple silicon.

To try it without a Pi, run the scheme "pitayaOS Settings" in Xcode: it shows a simulated board. `Tools/build.sh test` also makes debug builds of the commands, which can do the same:

```sh
PINCTRL_SIMULATE=1 build/DerivedData/Build/Products/Debug/pinctrl
```

`VCGENCMD_SIMULATE`, `I2CDETECT_SIMULATE`, `RASPI_CONFIG_SIMULATE` and `PIGPIOD_SIMULATE` work in the same way.

pitayaOS Settings also gives macOS a picture of the board, for About This Mac. `Tools/remove_pi_settings.sh` deletes the app and takes the picture back.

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
