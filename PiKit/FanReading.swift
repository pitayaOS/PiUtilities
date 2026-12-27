// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/// The state of the board's fan connector, as its driver publishes it.
public struct FanReading: Hashable, Sendable {
    /// Turns per minute.
    public var rpm: Int
    /// How fast the driver lets it run, from 0 to 1.
    public var level: Double
    public var fault: Fault?
    /// The processor's temperature by which the driver chooses the speed, in degrees Celsius.
    public var temperature: Double?

    /// In every one of these cases the driver runs the fan at full speed.
    public enum Fault: Hashable, Sendable {
        case noTemperature, implausibleTemperature, noRotation, implausibleRotation
        case other(String)
    }

    public init(rpm: Int, level: Double, fault: Fault? = nil, temperature: Double? = nil) {
        self.rpm = rpm
        self.level = level
        self.fault = fault
        self.temperature = temperature
    }

    /// From the properties of the fan's driver in the I/O Registry: `Temperature` in thousandths of a degree (0 for none), `FanLevel` of 255,
    /// `FanRPM`, and `FanFault` in words. `nil` until the driver's first update, which is when it has them all.
    public init?(properties: [String: Any]) {
        guard let rpm = properties["FanRPM"] as? Int, let level = properties["FanLevel"] as? Int, let fault = properties["FanFault"] as? String else {
            return nil
        }
        self.init(rpm: rpm, level: Double(min(max(level, 0), 255)) / 255)
        switch fault {
        case "none": break
        case "the temperature cannot be read": self.fault = .noTemperature
        case "the temperature makes no sense": self.fault = .implausibleTemperature
        case "the fan does not turn": self.fault = .noRotation
        case "the fan's speed makes no sense": self.fault = .implausibleRotation
        default: self.fault = .other(fault)
        }
        if let temperature = properties["Temperature"] as? Int, 1...125_000 ~= temperature,
           self.fault != .noTemperature, self.fault != .implausibleTemperature {
            self.temperature = Double(temperature) / 1000
        }
    }
}
