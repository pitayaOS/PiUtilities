// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import PiHeader

/// What the server knows of one pin, because clients may ask for it.
struct Pin {
    enum Use { case plain, pwm, servo, hardware }
    var use = Use.plain
    /// In the range for PWM, microseconds for a servo, millionths for the hardware
    var duty: UInt32 = 0
    var range: UInt32 = 255
    var frequency = PWMTable.usual
    var hardwareFrequency: UInt32 = 0

    var isClaimed = false, isOutput = false, isWatched = false
    /// Taken only to read it or to listen to it, and to be given back.
    var isBorrowed = false
    /// The driver has ended while the pin drove something. It does not begin again by itself, as that may be a motor.
    var isLost = false
    /// Watched before the driver ended, and to be watched again.
    var isMissed = false
    var pull = Int32(kGPIOPullAsIs)
    /// Microseconds
    var filter: UInt32 = 0
    var watchdog: UInt64 = 0, lastReport: UInt64 = 0
}

/// pigpio's PWM has 18 frequencies. They come from its steps of 5 microseconds, and clients compare what they get with what they asked for.
enum PWMTable {
    /// In 125 microseconds
    static let cycles: [UInt64] = [1, 2, 4, 5, 8, 10, 16, 20, 25, 32, 40, 50, 80, 100, 160, 200, 400, 800]
    static let frequencies: [UInt32] = [8000, 4000, 2000, 1600, 1000, 800, 500, 400, 320, 250, 200, 160, 100, 80, 50, 40, 20, 10]
    static let usual = 5

    static func nearest(_ frequency: UInt32) -> Int {
        frequencies.indices.min { abs(Int64(frequencies[$0]) - Int64(frequency)) < abs(Int64(frequencies[$1]) - Int64(frequency)) }!
    }
    static func cycle(_ index: Int) -> UInt64 { cycles[index] * 125_000 }
    static func realRange(_ index: Int) -> Int32 { Int32(cycles[index] * 25) }
}

/// Functions of the chip that pigpio's numbers for modes can tell: those that the same bus or signal has on a Raspberry Pi 4.
enum Mode {
    static let input: UInt32 = 0, output: UInt32 = 1, alt0: UInt32 = 4
    private static let alt3: UInt32 = 7, alt4: UInt32 = 3, alt5: UInt32 = 2

    static func ofBus(_ pin: Int) -> UInt32? {
        switch pin {
        case 2, 3, 7...11: alt0
        case 16...21: alt4
        default: nil
        }
    }
    /// The console's port has 14 and 15, and 16 and 17 for RTS and CTS. The second one has 12 and 13, and could have 14 and 15 for those.
    static func ofSerial(_ pin: Int, _ port: String? = nil) -> UInt32? {
        switch pin {
        case 12, 13: alt4
        case 14, 15: port == "Serial4" ? alt4 : alt0
        case 16, 17: alt3
        default: nil
        }
    }
    static func ofPWM(_ pin: Int) -> UInt32? {
        switch pin {
        case 12, 13: alt0
        case 18, 19: alt5
        default: nil
        }
    }
}

func look() throws -> [HeaderPin] {
    var pins = [HeaderPin](repeating: HeaderPin(), count: Int(kHeaderPins))
    let error = ph_look(&pins)
    guard error == PH_OK else { throw Refusal(error, .initFailed) }
    return pins
}

extension [HeaderPin] {
    /// A pin whose input is off counts as its pull: that is what it will be when somebody switches the input on, as on every pin of a Raspberry Pi 4.
    var levels: UInt32 {
        indices.reduce(0) { word, pin in
            let isHigh = self[pin].blind != 0 ? Int(self[pin].pull) == kGPIOPullUp : self[pin].level != 0
            return word | (isHigh ? 1 : 0) << pin
        }
    }
}

extension HeaderPin {
    var holderName: String { withUnsafeBytes(of: name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
    var isOnSerialPort: Bool { Int(holder) == kPinBus && holderName.hasPrefix("Serial") }
    var holderText: String {
        switch Int(holder) {
        case kPinApp: "\(holderName) (process \(process))"
        case kPinBus: "the \(isOnSerialPort ? "serial port" : "bus") \(holderName)"
        default: "macOS (\(holderName))"
        }
    }
}
