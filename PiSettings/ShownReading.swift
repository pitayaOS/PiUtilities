// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import PiKit

/// The newest reading, value by value and as exact as it is shown. So a view is made anew only when one of the values that it shows looks different:
/// Observation tells nobody of a value that is set to what it was.
@Observable
final class ShownReading {
    private(set) var temperature: Double?
    private(set) var throttling: ThrottlingState?
    private(set) var fan: FanReading?
    private(set) var armClock: Int?
    private(set) var graphicsClock: Int?
    private(set) var clockLimits = ClockLimits()
    private(set) var coreVoltage: Double?
    private(set) var inputVoltage: Double?
    private(set) var clockBatteryVoltage: Double?
    private(set) var pcieLink: PCIeLink?
    private(set) var firmwareError: BoardError?
    private(set) var fanError: BoardError?
    private(set) var asked: Board.Parts = []

    func show(_ reading: BoardReading) {
        temperature = Self.rounded(reading.temperature, 1)
        throttling = reading.throttling
        fan = reading.fan.map { fan in
            // As Wording.fan and Wording.percent show it. The driver's temperature is not shown.
            FanReading(rpm: (fan.rpm + 5) / 10 * 10, level: (fan.level * 100).rounded() / 100, fault: fan.fault)
        }
        armClock = Self.rounded(reading.clocks[.arm])
        graphicsClock = reading.clocks[.v3d].map { ($0 + 500_000) / 1_000_000 * 1_000_000 }
        clockLimits = reading.clockLimits
        coreVoltage = Self.rounded(reading.coreVoltage, 1000)
        inputVoltage = Self.rounded(reading.inputVoltage, 100)
        clockBatteryVoltage = Self.rounded(reading.clockBatteryVoltage, 100)
        pcieLink = reading.pcieLink
        firmwareError = reading.firmwareError
        fanError = reading.fanError
        asked = reading.asked
    }

    /// A dash for what has not been asked for yet: only then can somebody say that a value is not available.
    func text(_ value: String, of part: Board.Parts) -> String {
        value == Wording.notAvailable && !asked.contains(part) ? "–" : value
    }

    /// Why this alert can never come here: what it goes by is missing, and not only this time.
    func obstacle(to alert: BoardAlert) -> BoardError? {
        guard let firmwareError, alert == .heat ? temperature == nil : throttling == nil else {
            return nil
        }
        return switch firmwareError {
        case .driverMissing, .unsupported, .notPermitted, .notRaspberryPi: firmwareError
        case .timeout, .failed: nil
        }
    }

    private static func rounded(_ value: Double?, _ parts: Double) -> Double? {
        value.map { ($0 * parts).rounded(.toNearestOrEven) / parts }
    }

    /// Tenths of a gigahertz, or whole megahertz. The graphics have only the latter: their 1150 MHz are neither 1.1 nor 1.2 GHz.
    private static func rounded(_ hertz: Int?) -> Int? {
        hertz.map { hertz in
            let step = hertz >= 1_000_000_000 ? 100_000_000 : 1_000_000
            return (hertz + step / 2) / step * step
        }
    }
}
