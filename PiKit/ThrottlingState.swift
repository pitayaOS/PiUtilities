// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/// What the firmware reports about the power supply and the processor's speed: now, and at any time since the start.
/// The bits are those of `vcgencmd get_throttled`.
public struct ThrottlingState: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let undervoltage = Self(rawValue: 1 << 0)
    public static let frequencyCapped = Self(rawValue: 1 << 1)
    public static let throttled = Self(rawValue: 1 << 2)
    public static let softTemperatureLimit = Self(rawValue: 1 << 3)

    public static let undervoltageOccurred = Self(rawValue: 1 << 16)
    public static let frequencyCappingOccurred = Self(rawValue: 1 << 17)
    public static let throttlingOccurred = Self(rawValue: 1 << 18)
    public static let softTemperatureLimitOccurred = Self(rawValue: 1 << 19)

    /// The processor is slower than it would be, whatever the reason.
    public static let slowed: Self = [.frequencyCapped, .throttled, .softTemperatureLimit]
    public static let slowingOccurred: Self = [.frequencyCappingOccurred, .throttlingOccurred, .softTemperatureLimitOccurred]

    public var isUndervoltage: Bool { contains(.undervoltage) }
    public var isSlowed: Bool { !isDisjoint(with: .slowed) }
    public var hadUndervoltage: Bool { contains(.undervoltageOccurred) }
    public var wasSlowed: Bool { !isDisjoint(with: .slowingOccurred) }
}
