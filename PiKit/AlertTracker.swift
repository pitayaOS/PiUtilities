// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What a Raspberry Pi's owner should know about.
public enum BoardAlert: String, CaseIterable, Sendable {
    case undervoltage, heat, throttling
}

/// Turns readings into alerts: which last now, and which have just begun.
///
/// An alert lasts until its cause has been gone for `quietPeriod`, so that a supply at its limit, which drops out for a moment again and
/// again, is one alert and not one every few seconds.
public struct AlertTracker: Sendable {
    /// Where the firmware begins to slow the processor down, in degrees Celsius.
    public static let hot = 80.0
    /// Below this it is no longer hot.
    public static let cooledDown = 75.0
    public static let quietPeriod: TimeInterval = 60
    /// After this time without a value nobody can say that an alert still lasts.
    public static let longestUnknown: TimeInterval = 600

    public private(set) var active: Set<BoardAlert> = []
    private var lastSeen: [BoardAlert: TimeInterval] = [:]
    private var lastKnown: [BoardAlert: TimeInterval] = [:]
    private var lastThrottling: ThrottlingState?

    public init() {}

    /// Takes a reading, and returns the alerts to tell the user about: those that have just begun, but no throttling whose reason they are told.
    ///
    /// `wanted` are the alerts that the user wants to be told about.
    /// `time` is in seconds, from a clock that nobody sets, such as `ProcessInfo.systemUptime`.
    public mutating func update(with reading: BoardReading, at time: TimeInterval, wanted: Set<BoardAlert> = Set(BoardAlert.allCases)) -> [BoardAlert] {
        var begun: Set<BoardAlert> = []
        for alert in BoardAlert.allCases {
            guard let isPresent = isPresent(alert, in: reading) else {
                // Not known this time: what lasted lasts, for a while.
                if let known = lastKnown[alert], time - known >= Self.longestUnknown {
                    active.remove(alert)
                    lastSeen[alert] = nil
                }
                continue
            }
            lastKnown[alert] = time
            if isPresent {
                lastSeen[alert] = time
                if active.insert(alert).inserted {
                    begun.insert(alert)
                }
            } else if let seen = lastSeen[alert], time - seen >= Self.quietPeriod {
                active.remove(alert)
                lastSeen[alert] = nil
            }
        }
        lastThrottling = reading.throttling ?? lastThrottling
        if !active.intersection(wanted).isDisjoint(with: [.undervoltage, .heat]) {
            begun.remove(.throttling)
        }
        return BoardAlert.allCases.filter(begun.intersection(wanted).contains)
    }

    private func isPresent(_ alert: BoardAlert, in reading: BoardReading) -> Bool? {
        // What the firmware noted between the last reading and this one. What it had noted before the first is history.
        let new = reading.throttling.flatMap { now in lastThrottling.map { now.subtracting($0) } } ?? []
        switch alert {
        case .undervoltage:
            return reading.throttling.map { $0.isUndervoltage || new.hadUndervoltage }
        case .throttling:
            return reading.throttling.map { $0.isSlowed || new.wasSlowed }
        case .heat:
            return reading.temperature.map { temperature in
                let isSlowedByHeat = reading.throttling.map { $0.isSlowed && !$0.isUndervoltage } ?? false
                return temperature >= Self.hot || temperature >= Self.cooledDown && (active.contains(.heat) || isSlowedByHeat)
            }
        }
    }
}
