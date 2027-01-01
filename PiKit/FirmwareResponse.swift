// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Reads the firmware's answers. Every function gives `nil` for text that is not in the expected form, never a guess.
public enum FirmwareResponse {
    /// `temp=40.6'C`, in degrees Celsius.
    public static func temperature(_ text: String) -> Double? {
        number(in: text, after: "temp=", before: "'C")
    }

    /// `throttled=0x50005`
    public static func throttling(_ text: String) -> ThrottlingState? {
        guard let digits = value(in: text, after: "throttled=0x", before: "") else {
            return nil
        }
        return UInt32(digits, radix: 16).map(ThrottlingState.init(rawValue:))
    }

    /// `frequency(0)=2400027136`, in hertz. 0 means that the firmware does not know the clock, or that it is off.
    public static func frequency(_ text: String) -> Int? {
        guard text.hasPrefix("frequency("), let equals = text.firstIndex(of: "=") else {
            return nil
        }
        return Int(text[text.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `volt=0.8658V`
    public static func voltage(_ text: String) -> Double? {
        number(in: text, after: "volt=", before: "V")
    }

    /// The table of `pmic_read_adc`. Lines in another form are left out.
    public static func powerChannels(_ text: String) -> [PowerChannel] {
        text.split(whereSeparator: \.isNewline).compactMap(PowerChannel.init(line:))
    }

    /// `usb_max_current_enable=1`
    public static func usbMaxCurrent(_ text: String) -> Bool? {
        switch value(in: text, after: "usb_max_current_enable=", before: "") {
        case "1": true
        case "0": false
        default: nil
        }
    }

    /// The first and the last of the three lines of `version`.
    public static func version(_ text: String) -> FirmwareVersion? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = lines.first, let last = lines.last(where: { $0.hasPrefix("version ") }),
              let hash = last.split(separator: " ").dropFirst().first,
              let date = first.split(separator: " ").first, date.split(separator: "/").count == 3 else {
            return nil
        }
        return FirmwareVersion(date: date.replacingOccurrences(of: "/", with: "-"), hash: String(hash))
    }

    private static func value(in text: String, after prefix: String, before suffix: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(prefix), text.hasSuffix(suffix), text.count > prefix.count + suffix.count else {
            return nil
        }
        return String(text.dropFirst(prefix.count).dropLast(suffix.count))
    }

    private static func number(in text: String, after prefix: String, before suffix: String) -> Double? {
        guard let number = value(in: text, after: prefix, before: suffix).flatMap({ Double($0) }), number.isFinite else {
            return nil
        }
        return number
    }
}

public struct FirmwareVersion: Hashable, Sendable {
    /// Such as `2026-05-11`.
    public var date: String
    /// Such as `66f33f7e`.
    public var hash: String
}

/// One value that the board's power chip measures, such as `EXT5V_V volt(24)=5.13890000V`.
public struct PowerChannel: Hashable, Sendable {
    public enum Unit: String, Sendable {
        case current, volt

        var symbol: Character { self == .current ? "A" : "V" }
    }

    public var name: String
    public var unit: Unit
    public var number: Int
    public var value: Double

    /// The 5 V that the board gets.
    public static let input = "EXT5V_V"
    /// The battery that keeps the clock running.
    public static let clockBattery = "BATT_V"
    /// All that the power chip of a Raspberry Pi 5 measures. One that could not be read is missing from the firmware's table.
    public static let names = Set(SimulatedBoard.State.measuredChannels.map(\.name))

    init(name: String, unit: Unit, number: Int, value: Double) {
        self.name = name
        self.unit = unit
        self.number = number
        self.value = value
    }

    public init?(line: some StringProtocol) {
        // By hand: pitayaOS Settings reads 26 of these every few seconds, and a regular expression took a good part of its time on a Pi.
        let parts = line.split(separator: " ")
        guard parts.count == 2, let open = parts[1].firstIndex(of: "("), let unit = Unit(rawValue: String(parts[1][..<open])) else {
            return nil
        }
        let sides = parts[1][open...].dropFirst().split(separator: ")=", maxSplits: 1, omittingEmptySubsequences: false)
        guard sides.count == 2, sides[1].last == unit.symbol else {
            return nil
        }
        func isWhole(_ text: some StringProtocol) -> Bool { !text.isEmpty && text.utf8.allSatisfy { 48...57 ~= $0 } }
        let amount = sides[1].dropLast(), halves = amount.drop(while: { $0 == "-" }).split(separator: ".", omittingEmptySubsequences: false)
        guard isWhole(sides[0]), halves.count <= 2, halves.allSatisfy({ isWhole($0) }), let number = Int(sides[0]), let value = Double(amount) else {
            return nil
        }
        self.init(name: String(parts[0]), unit: unit, number: number, value: value)
    }

    /// The line as the firmware writes it: the name with 12 characters at least, the value with 8 decimals.
    public var line: String {
        let padding = String(repeating: " ", count: max(0, 12 - name.count))
        return "\(padding)\(name) \(unit.rawValue)(\(number))=" + String(format: "%.8f", value) + String(unit.symbol)
    }
}
