// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  HeaderPlace.swift
//
//  The 40 places of the header, as they are printed in every wiring diagram. This needs no driver.
//

internal import PiHeader

/// What is at one of the 40 places of the header. Place 1 is the one with the square pad; the odd ones are in one row, the even ones in the other, which is
/// nearer to the board's edge.
public enum HeaderPlace: Hashable, Sendable {
    /// With its GPIO number.
    case pin(Int)
    case ground, power3V3, power5V

    /// The places 1 to 40, in this order.
    public static let all: [HeaderPlace] = (1...Int32(PH_PLACES)).map { place in
        switch Int(ph_pin_at_place(place)) {
        case PH_PLACE_GROUND: .ground
        case PH_PLACE_3V3: .power3V3
        case PH_PLACE_5V: .power5V
        case let pin: .pin(pin)
        }
    }
}

extension PinStatus {
    /// Whether the pin is an ordinary input or output, and not one of a bus or another part of the chip.
    public var isGPIO: Bool { function == 5 }

    /// What the chip calls the pin's function, such as "SPI0_MISO". `nil` for GPIO, and if the pin has none.
    public var functionName: String? {
        isGPIO ? nil : ph_function_name(Int32(id), Int32(function)).map { String(cString: $0) }
    }
}
