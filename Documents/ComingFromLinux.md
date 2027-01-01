# Coming from Linux

For people who have a project for Raspberry Pi OS and want to run it with macOS on a Raspberry Pi 5. The pins need the driver [RP1Header](https://github.com/pitayaOS/RP1/blob/main/Documents/RP1Header.md).

The tables use three marks:

- **On a Pi**: it has run on a real Raspberry Pi 5.
- **Simulated**: the unchanged library runs in this project's tests, on a simulated header.
- **Untested**: it follows from the design, and nobody has tried it.

## In short

- Scripts for **gpiozero, RPi.GPIO, lgpio, smbus2, smbus, spidev and gpiod** keep their code. So do scripts for [**pigpio**](pigpio.md), except for its waves, and most for **Adafruit's Blinka** (`import board`).
- **Pins go back to what they were when a script ends.** On Linux they often stay. Only `pigpiod` and `pinctrl set` leave them as they are.
- **Who may use the pins:** whoever is logged in at the Pi's screen, and root. If nobody is logged in there, use `sudo ~/pins/bin/python script.py`.
- **A serial port has another name**: `/dev/cu.Serial0` instead of `/dev/ttyAMA0`. See [Serial ports](#serial-ports).
- **SPI is as on Linux**, unless your Pi has a [flash chip for macOS](#a-flash-chip-or-a-console-on-the-header) on the header.

## What does not run

- Cameras, displays on the display connectors, and sound over I2S.
- USB serial adapters: macOS on the Pi has no driver for them.
- Programs that open Linux's own files, such as `/dev/gpiochip0`, `/dev/i2c-1`, `/sys/class/hwmon` or `/sys/bus/w1`. WiringPi is one of them. C programs can use `libPiHeader` instead.
- `sense_hat`, `rpi_ws281x`, and gpiod before version 2, with `get_line()`.
- gpiozero's `CPUTemperature` and `LoadAverage`. `vcgencmd measure_temp` tells the temperature.
- Of Blinka: `rotaryio`, `analogio`, `usb_hid`, `pulseio.PulseOut`, `countio`, `busio.UART` and open drain outputs.

## Installing

`Tools/build.sh` puts the packages into `build/wheels`, on any Mac with Apple silicon and Xcode. They are not on PyPI. Copy that folder to the Pi. You need Python 3.11 or later there, for example from python.org.

```sh
python3 -m venv ~/pins
~/pins/bin/pip install --no-index --force-reinstall --find-links wheels lgpio smbus2 smbus spidev gpiod
~/pins/bin/pip install gpiozero rpi-lgpio       # and what else your project needs
~/pins/bin/python script.py
```

Install the packages from `wheels` first. Otherwise pip fetches the Linux versions of them. For Adafruit's libraries, add `Adafruit-Blinka`, the libraries for your parts, and `Adafruit-Blinka-Raspberry-Pi-PWM` if you use `pwmio`.

`build/install` has the commands `raspi-config`, `vcgencmd`, `pinctrl`, `i2cdetect` and `pigpiod` as they belong on the Pi, in `/usr/local`. Copy the whole folder: `raspi-config` needs its helper in `/usr/local/libexec/PiUtilities`.

## Projects, and what to change in them

| Project | Library | | To change |
|---|---|---|---|
| An LED that blinks and dims | gpiozero | On a Pi | Nothing |
| A button | RPi.GPIO (rpi-lgpio), gpiozero | On a Pi | Nothing |
| Temperature and pressure, BME280 | RPi.bme280 with smbus2 | Simulated | Nothing |
| A small display, SSD1306 on I2C | luma.oled | Simulated | Nothing |
| A small display, ST7789 on SPI | luma.lcd, st7789 | Simulated | Nothing. With the flash chip: port 1, other wires, and `gpio_LIGHT` not on 18 |
| An e-paper display, Inky | inky | Simulated | Nothing. It does not run with the flash chip, as the library always opens SPI0 |
| A GPS receiver | pyserial with pynmea2 | Simulated | The port's name |

## Parts

| Part | With | | |
|---|---|---|---|
| Buttons, LEDs, motors | gpiozero | On a Pi | |
| Servos | `RPi.GPIO`, lgpio's `tx_servo`, `adafruit_motor` | On a Pi | Steadiest on GPIO 12, 13, 18 and 19, which have PWM in hardware. gpiozero has only about six positions with lgpio, on Linux too; [with pigpio](pigpio.md) it has 500 |
| BME680 | `adafruit_bme680` | On a Pi | |
| Other sensors and boards on I2C | smbus2, or Adafruit's library for it | Simulated | Blinka's `frequency=400000` is really used, up to 1 MHz. Linux ignores it. If a device fails, ask for 100000 |
| Devices on SPI | spidev, Blinka's `busio.SPI` | On a Pi | Blinka's `busio.SPI` selects no chip: name the pin in the library, such as `board.CE0`. A script that names none gets zeros |
| MCP3008, analogue inputs | gpiozero, `adafruit_mcp3xxx` | Simulated | With the flash chip, give gpiozero four other pins: `MCP3008(clock_pin=5, mosi_pin=6, miso_pin=13, select_pin=19)` |
| HC-SR04, distance | gpiozero, `adafruit_hcsr04` | Simulated | |
| DHT11, DHT22 | `adafruit_dht` | Simulated | If edges were lost there is an error, and the script has to ask again |
| APA102, DotStar | spidev, `adafruit_dotstar` | Simulated | |
| WS2812, NeoPixel | `neopixel` | Simulated | On GPIO 20 only, see [below](#neopixels) |
| DS18B20, temperature | `w1thermsensor`, `adafruit_ds18x20` | Simulated | See [below](#ds18b20) |
| HX711, scales | `piheader.scales`, `adafruit_hx711` | Simulated | See [below](#hx711) |
| Fast rotary encoders, stepper motors | gpiozero, lgpio | Untested | Do not expect an exact number of fast steps |
| Sending infrared | | | Not reliable |

### NeoPixels

```python
import board, neopixel
strip = neopixel.NeoPixel(board.D20, 30)
strip.fill((0, 40, 0))
```

- **The data wire goes to GPIO 20**, pin 38 of the header, as the data goes out over SPI1. Nothing else can use SPI1 meanwhile. `neopixel_spi` runs too, but also takes GPIO 19 and 21.
- **A strip on 5 V may not understand the Pi's 3.3 V.** A level shifter such as a 74AHCT125 between GPIO 20 and the strip helps. Never let 5 V reach a pin of the Pi.
- **The strip needs its own power supply**, unless it is very short: an LED can take 60 mA, or 80 with four colours. Connect its ground to the Pi's.
- 2,712 LEDs at most, or 2,034 with four colours.

### DS18B20

It needs RP1Header 1.5 or later. The sensor's wires go to ground, 3.3 V and GPIO 4, with a resistor of 4.7 kOhm between GPIO 4 and 3.3 V. Many modules have it already. All three wires are needed: "parasite power" does not work.

```python
from w1thermsensor import W1ThermSensor
print(W1ThermSensor().get_temperature())
```

Nothing has to be switched on in `config.txt`. For another pin, `export PIHEADER_W1_PIN=17` before the script; Adafruit's library takes the pin that the script names.

### HX711

It needs RP1Header 1.5 or later. **Feed the board with 3.3 V, not with 5 V.** Its data pin gives out what it is fed with, and 5 V can destroy the Pi.

```python
from piheader.scales import HX711
with HX711(data=5, clock=6) as scales:
    scales.zero()                       # nothing is on it
    input("Put something on it that weighs 100 g, then press Return: ")
    scales.unit = scales.weight(5) / 100
    print(scales.weight(5), "g")
```

`adafruit_hx711` gives values below zero as large numbers, on every computer: `(value + 2**31) % 2**32 - 2**31` makes them right. Libraries that move the clock themselves, such as `hx711` and `hx711py`, now and then give a wrong value.

## Serial ports

| On Linux | On macOS | GPIO |
|---|---|---|
| `/dev/ttyAMA0`, or `/dev/serial0` on older boards | `/dev/cu.Serial0`, unless macOS's console is there | 14 sends, 15 receives |
| `/dev/ttyAMA4`, with an overlay | `/dev/cu.Serial4`, without one | 12 sends, 13 receives |

- **"Resource busy"** can mean that another program has the port, that one of its pins is in use, or that you are neither logged in at the screen nor root. The page Pins in pitayaOS Settings shows who has the pins.
- **Speeds** go from 50 to 921,600 baud, and higher with other values that the chip's clock can make.
- **RTS and CTS** need `rtscts=True`, and take GPIO 17 and 16 on the first port. For the RTS of an RS-485 board, use a pin of its own with gpiozero.
- **Keep the port open.** Opening it again within two seconds of closing it has to wait, as on every Mac.

## Instead of an overlay

macOS does nothing with a `dtoverlay=` in `config.txt`. A program talks to the device instead.

| Overlay | Instead |
|---|---|
| `ssd1306`, `ssd1306-spi`, `sh1106-spi` | luma.oled. The display belongs to the script; it is no screen of macOS |
| `fbtft`, `piscreen`, `mipi-dbi-spi` | luma.lcd, in the same way |
| `i2c-sensor` | A library on smbus2 |
| `mcp3008`, `mcp3202` | gpiozero's `MCP3008` and `MCP3202` |
| `pwm`, `pwm-2chan`, `gpio-fan`, `gpio-led`, `gpio-key`, `rotary-encoder` | gpiozero |
| `gpio-shutdown` | A script that runs as root and calls `/sbin/shutdown -h now` |
| `w1-gpio`, `dht11` | The libraries in the table of parts |

## A flash chip, or a console, on the header

Some set-ups keep macOS's settings (its NVRAM) in an SPI flash chip that is wired to the header, on the pins 17 to 25. If you have not wired one, skip this. With the chip, SPI0 is taken, and a script uses bus 1: `SpiDev(1, 0)`, `spi(port=1, …)`, or `busio.SPI(board.SCK_1, board.MOSI_1, board.MISO_1)`.

| | SPI0 | SPI1 |
|---|---|---|
| Data out, data in, clock | GPIO 10, 9, 11 | GPIO 20, 19, 21 |
| Chip select | 0 is GPIO 8, 1 is GPIO 7 | 0 is GPIO 18, 1 is GPIO 17, 2 is GPIO 16 |

- Buttons, LEDs, or a display's reset and power cannot be on the pins of a bus in use. An e-paper HAT often has them on 17 and 18.
- A HAT cannot be plugged on while the chip or a console's cable is there. It needs wires.
- If macOS's console is on GPIO 14 and 15, the first serial port is not there. Use the second one.

## Starting with the Pi

macOS has no systemd: `launchd` starts programs. This example is untested. Save it as `~/Library/LaunchAgents/home.doorbell.plist`, with your own paths. It starts when you log in, and again whenever it ends.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>home.doorbell</string>
    <key>ProgramArguments</key>
    <array><string>/Users/me/pins/bin/python</string><string>/Users/me/doorbell.py</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>StandardErrorPath</key><string>/Users/me/Library/Logs/doorbell.log</string>
</dict>
</plist>
```

`launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/home.doorbell.plist` starts it at once. To run before anybody logs in, it has to be in `/Library/LaunchDaemons` and belong to root. It then runs as root, so nobody else should be able to change the script or its Python.
