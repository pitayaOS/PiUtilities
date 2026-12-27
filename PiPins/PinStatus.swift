// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  PinStatus.swift
//
//  Looking at the pins without having them.
//

import Darwin
internal import PiHeader

/// What a pin is at the moment. Everybody may look, without having the pin.
public struct PinStatus: Hashable, Sendable, Identifiable {
    /// Who has a pin.
    public enum Holder: Hashable, Sendable {
        case nobody
        /// Nobody, but this program wanted it to stay as it is when it let go of it. It may have ended since.
        case leftBy(String)
        /// Another object of this program, or its C or Python code.
        case thisProgram
        /// The name may be cut off after 15 bytes.
        case program(String, process: Int32)
        /// Such as "I2C1". Which programs use it is not known; this one may be among them.
        case bus(String)
        /// A driver of macOS or the console, by the driver's name for it, such as "NVRAM flash".
        case system(String)
    }

    /// The GPIO number.
    public let id: Int
    /// `nil` if the pin's input is switched off, as it is on most pins that nobody uses: then nobody can read it.
    public let isHigh: Bool?
    public let isOutput: Bool
    public let pull: InputPin.Pull
    /// The chip's number for what the pin does: 5 is GPIO, 31 is nothing.
    public let function: Int
    public let holder: Holder

    /// All 28 pins, by their numbers.
    public static func all() throws(PinError) -> [PinStatus] {
        let (error, pins) = Header.look()
        guard error == PH_OK else { throw PinError(error) }
        return pins
    }

    init(_ number: Int, _ pin: HeaderPin) {
        let name = withUnsafeBytes(of: pin.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        id = number
        isHigh = pin.blind != 0 ? nil : pin.level != 0
        isOutput = pin.output != 0
        pull = Int(pin.pull) == kGPIOPullUp ? .up : Int(pin.pull) == kGPIOPullDown ? .down : .none
        function = Int(pin.function)
        holder = switch Int(pin.holder) {
        case kPinFree: .nobody
        case kPinLeft: .leftBy(name)
        case kPinApp: pin.process == getpid() ? .thisProgram : .program(name, process: pin.process)
        case kPinBus: .bus(name)
        default: .system(name)
        }
    }
}
