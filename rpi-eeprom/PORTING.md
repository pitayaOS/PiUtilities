# The bootloader's commands for macOS

`rpi-eeprom-update` is Raspberry Pi's [script](https://github.com/raspberrypi/rpi-eeprom), at commit 21f50c3, changed for macOS. `rpi-eeprom-config` is a Python script on Linux, and written anew here, as a new macOS has no Python. The [license](LICENSE) is theirs, BSD-3-Clause. Neither comes from Raspberry Pi.

```bash
sudo rpi-eeprom-config --edit     # the settings, such as BOOT_ORDER
sudo rpi-eeprom-update            # is there a newer version?
sudo rpi-eeprom-update -a         # take it
sudo rpi-eeprom-update -r         # change your mind before the restart
```

**The same:** the options, but for those below, what they print, the exit statuses, and how it works: two files on the partition that the Raspberry Pi starts from, and the bootloader updates itself from them at the next start.

**Different:**

| | |
|---|---|
| The images | Come from Raspberry Pi's repository, as there is no package. They lie in `/usr/local/lib/firmware`, and are only used if nobody but root can change that folder and those above it. With `sudo`, `rpi-eeprom-update` looks for a newer one, in a list that it keeps for an hour. If it can't look, it says that it is not known whether there is one, with the exit status 2. A file that is not as their list says is not used |
| Settings that can't be read whole | Then nothing is written, as the rest would be lost. Linux stops if it can't read them at all, but does not see that something is missing |
| An update that waits for the restart | Its settings are kept when another one follows, and `-a` leaves it alone if there is no newer version. Linux starts again from what the bootloader has |
| The start partition | Is looked for anew each time: the EFI partition with a `config.txt` on the drive with macOS. If the Raspberry Pi started from another kind of drive, or if there is a second drive of the same kind, such as two USB drives, nothing is written |
| Both files | Are written under other names, and get their own only after the partition was mounted anew and they were read from it. They stay there after the restart, until the next `-a` or `-r`. All of the settings are in them, and FAT has no owners: whoever can read the mounted partition can read them, as on Raspberry Pi OS |
| `-b` | Mounts the partition, and leaves it mounted |
| `-L`, `-P` | Only here: the image of the version that runs or waits, and the settings of an update that waits |
| `-u`, `-i` | `-u` is an error, as there is no VL805. `-i` does nothing, as there is no package to check |
| A/B updates, `flashrom`, `recovery.bin` | Not here. An update from macOS leaves one whole image: `rpi-eeprom-ab partition-status` says afterwards that A/B partitioning is not being used, until Linux makes the next A/B update |
| Signed boot, Raspberry Pi 4 | Not here |

**If the power fails while the bootloader updates itself, the Raspberry Pi may not start any more.** That is so on Linux too with this kind of update. Raspberry Pi Imager makes an SD card that brings the bootloader back: Misc utility images, Bootloader.

The parts of [LICENSE](LICENSE) about `firmware-2711` and `firmware-2712` are for Raspberry Pi's images, which are not here.
