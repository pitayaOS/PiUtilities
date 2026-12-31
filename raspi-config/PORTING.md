# raspi-config for macOS

`raspi-config` is Raspberry Pi's [script](https://github.com/RPi-Distro/raspi-config), at commit 22cea75, changed for macOS. It is under the [MIT License](LICENSE), as theirs is. It does not come from Raspberry Pi.

**The same:** the menus and their order, the texts, `raspi-config nonint <word> <arguments>` with the same words and arguments, `batch`, `--expand-rootfs`, the answers (0 is on, 1 is off), and that the menu needs `sudo`.

**Different:**

| | |
|---|---|
| What has no counterpart | The menu shows one sentence about why. With `nonint` it is an error with the exit status 69, and nothing is changed |
| `do_change_pass` | macOS asks for the old password too, so that the login keychain gets the new one |
| `do_boot_target`, `do_boot_behaviour` | The text console is macOS's own text login, without its windows. `boot-mode` switches it, in the folder of that name. It is refused without a loader and a kernel that can do it, for an account without a password, and with FileVault. In such a start `launchd` treats root as if System Integrity Protection were off |
| `do_autologin`, `do_boot_behaviour` | macOS asks for the password of the account when it switches the automatic login on |
| `do_hostname` | It holds at once, without a restart |
| `do_wifi_ssid_passphrase` | `join-wifi.sh` does it, with macOS's own `networksetup`. The network is kept for every account and joined at the login window too. A wrong password doesn't replace one that works. It can take up to three minutes, and if it fails, the Mac goes back to the network it was on. raspi-config hands the password on in no argument and in no file. With `nonint` it is a part of your own command, and there others on the Mac can see it while it runs, as on Raspberry Pi OS. The menu doesn't have that |
| `do_change_timezone` | Also switches off that macOS sets the time zone by the place, as it would take the chosen one back |
| `do_blanking 0` | Ten minutes, as on Raspberry Pi OS, unless a time is set already |
| `do_configure_keyboard`, `do_change_locale` | With `sudo` they hold for the whole Mac, as on Linux: for the login window, for new accounts, and for whoever is logged in. Before there is an account, for all that comes |
| `do_configure_keyboard` | Takes the layout, such as `gb`, and chooses the one of macOS's for a PC keyboard, where macOS has one. Without it, as for `ch`, `dk` or `no`, the letters are right and some signs are on other keys than on Linux. macOS has no variants or models. The layouts of Apple's own keyboards are in System Settings, Keyboard |
| `do_audio` | The number is that of macOS's outputs, which the menu lists |
| `do_browser` | Takes the name of an installed browser, such as `safari` or `firefox`. macOS asks the person at the screen |
| `do_proxy` | For `http`, `https`, `all` and `no`. For the network service with the way out |
| `do_usb_current` | Changes its one line in `config.txt`, on the partition that the Raspberry Pi started from, and keeps the old file as `config.txt.old`. If a part for some boards or some times, such as `[pi5]`, has the line too, nothing is changed. `get_usb_current` says what the firmware has now, so it follows after the restart |
| `do_i2c`, `do_spi`, `do_serial_hw` | Always on. Switching them off is an error |
| `do_vnc 0` | macOS may let others only watch until a person allows more in System Settings |
| `do_boot_order`, `do_boot_rom`, `do_network_install_ui`, `do_power_off_on_halt` | They call `rpi-eeprom-config` and `rpi-eeprom-update`, as on Linux. One change can follow another before the restart. If Raspberry Pi has no image of the version that runs, a script gets an error, and the menu asks before it takes another version |

`raspi-config-helper` stands for what macOS lacks: the boxes of `whiptail`, the answers of the drivers, and the settings that only a program can change.
