// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  PinError.swift
//
//  Why something did not work, in sentences.
//

public import Foundation
internal import PiHeader

/// Why something on the header did not work. Printed, it is a sentence that says why.
public enum PinError: Error, Hashable, Sendable {
    /// This is not a Raspberry Pi, or the header's driver is not loaded.
    case noDriver
    /// Somebody has the pin already, perhaps another object of this program.
    case inUse(pin: Int, by: PinStatus.Holder)
    /// Somebody has a pin of this bus, such as "I2C3", or macOS holds the bus back. For the buses of the header's usual pins it is `inUse` that says who.
    case busInUse(String)
    /// Only root, and who is logged in at the Pi's screen, may take pins.
    case notAllowed
    /// The driver ended, and with it the claim. The pin is again what it was before. This object never gets it back; make a new one.
    case lost
    /// There is no such pin, bus or value, or the hardware cannot do it. With a sentence that says which.
    case notPossible(String)
    /// Nobody answers at this I2C address.
    case noDevice(address: Int)
    /// No sensor answers on these pins. With a sentence that says what to check.
    case noSensor(String)
    /// macOS was too busy for the exact times that a sensor needs, for as long as it was to be tried.
    case tooBusy
    /// The bus did not bring the bytes over: the device refused one, holds the line or was too slow, or something disturbed them. The same for the signals of a sensor. To try again may help.
    case transferFailed(String)
    /// Something else, with PiHeader's number for it.
    case failed(Int32)

    init(_ error: Int32) {
        self = switch Int(error) {
        case PH_NO_DRIVER: .noDriver
        case PH_NOT_ALLOWED: .notAllowed
        case PH_NOT_CLAIMED: .lost
        case PH_BAD_ARGUMENT, PH_UNSUPPORTED, PH_NO_BUS: .notPossible(Self.text(error))
        case PH_NO_ANSWER, PH_TIMEOUT, PH_BUS_STUCK, PH_DISTURBED, PH_LINE_LOW: .transferFailed(Self.text(error))
        case PH_LATE: .tooBusy
        default: .failed(error)
        }
    }

    private static func text(_ error: Int32) -> String { String(cString: ph_error_text(error)) }
}

extension PinError: LocalizedError, CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .noDriver: Self.text(Int32(PH_NO_DRIVER))
        case .inUse(let pin, .thisProgram): "GPIO \(pin) is already in use in this program."
        case .inUse(let pin, .program(let name, let process)): "GPIO \(pin) is in use by \(name) (process \(process))."
        case .inUse(let pin, .bus(let name)): "GPIO \(pin) is in use by the \(name.hasPrefix("Serial") ? "serial port" : "bus") \(name)."
        case .inUse(let pin, .system(let name)): "GPIO \(pin) is in use by macOS (\(name))."
        case .inUse(let pin, _): "GPIO \(pin) was in use a moment ago."
        case .busInUse(let bus): "\(bus) or one of its pins is in use."
        case .notAllowed: Self.text(Int32(PH_NOT_ALLOWED))
        case .lost: "The header's driver ended, and the program lost the pin."
        case .tooBusy: "macOS is too busy for the sensor's exact times. Try again when less is running."
        case .notPossible(let why), .noSensor(let why), .transferFailed(let why): why
        case .noDevice(let address): "No device answers at the I2C address 0x\(String(address, radix: 16)). Check its wiring and power."
        case .failed(let error): "\(Self.text(error)) (\(error))"
        }
    }

    /// The same. Swift prints this one when an error ends a program.
    public var debugDescription: String { description }
    public var errorDescription: String? { description }
}
