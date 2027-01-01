# pigpio

pigpio's own server cannot drive a Raspberry Pi 5. The `pigpiod` of pitayaOS Settings has the same name and speaks the same protocol, so `pigpio.py` stays unchanged. It has run on a real Pi 5.

```sh
pigpiod
~/pins/bin/pip install pigpio
~/pins/bin/python script.py
```

[Coming from Linux](ComingFromLinux.md#installing) says how to install it, and what `~/pins` is.

- **Without sudo.** Only programs of the user who has started `pigpiod` are let in. If nobody is logged in at the Pi's screen, start both with `sudo`. A `pigpiod` that runs as root also serves the user at the screen, and who has started it.
- **Only on this Mac.** The protocol has no password, so `pigpiod` cannot be reached from other computers.
- **Pins stay as a script has left them**, as on Linux, until `pigpiod` ends. `killall pigpiod` puts them all back. A pin that a script only reads or listens to goes back when the script ends.
- **Say what a pin is before you listen to it**, with `set_mode()` and `set_pull_up_down()`. Otherwise it may give one false edge at first.
- **The log** is `~/Library/Logs/pigpiod.log`, or `/Library/Logs/pigpiod.log` for root. Look there when a script gets an error, or when a callback is never called. `pigpiod -g` stays in the terminal and prints the log.
- **If port 8888 is taken**, as by Jupyter, use `export PIGPIO_PORT=8889` for `pigpiod` and the script.

| Function | |
|---|---|
| Modes, pulls, levels, callbacks, `wait_for_edge`, watchdogs, events, `set_glitch_filter` | Run |
| `set_PWM_…`, `set_servo_pulsewidth` | Run on every pin, with pigpio's 18 frequencies from 10 to 8000 Hz |
| `hardware_PWM` | GPIO 12, 13, 18 and 19, up to 1 MHz |
| `gpio_trigger` | Runs. The pulse may be longer than asked, never shorter |
| `i2c_…`, `spi_…` | Run, I2C on bus 1 only |
| `set_mode` with `ALT0` to `ALT5` | Changes nothing: opening a bus or a serial port does that. A function that the pin does not have is refused |
| Waves, `bb_…` (serial, I2C and SPI on any pin), `set_noise_filter`, `hardware_clock`, scripts inside of pigpiod | Refused with an error |
| `file_…`, `shell`, `serial_…`, `notify_open`, `set_pad_strength` | Refused with an error. For serial ports use pyserial |
| `bsc_…`, `custom_…` | Refused with the number -88, and no exception |

gpiozero runs on it with `GPIOZERO_PIN_FACTORY=pigpio`. That is worth it for servos: they have 500 positions there, and about six with lgpio.

C programs that use `pigpio.h` do not run, as that works on the chip's registers. There is no `pigs`; `pinctrl set 17 op dh` switches a pin on.
