// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The temperatures that the widget has measured in the last hours.
nonisolated struct TemperatureHistory: Equatable {
    struct Sample: Codable, Hashable {
        var date: Date
        /// In degrees Celsius.
        var temperature: Double
    }

    static let span: TimeInterval = 12 * 3600
    /// Longer than this without a value, and nobody knows what was between: the line breaks.
    static let longestStep: TimeInterval = 90 * 60
    /// Two widgets on the desktop ask at the same time.
    private static let shortestStep: TimeInterval = 60
    private static let key = "TemperatureHistory"

    private(set) var samples: [Sample] = []

    init() {}

    init(defaults: UserDefaults) {
        samples = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Sample].self, from: $0) } ?? []
    }

    func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(samples), forKey: Self.key)
    }

    mutating func add(_ temperature: Double?, at date: Date) {
        // What is later than now was noted before somebody corrected the clock. A Pi without a battery starts with a wrong one.
        samples.removeAll { $0.date > date || $0.date < date - Self.span }
        guard let temperature else {
            return
        }
        if let last = samples.last, date.timeIntervalSince(last.date) < Self.shortestStep {
            samples.removeLast()
        }
        samples.append(Sample(date: date, temperature: temperature))
    }

    /// The parts without a gap.
    var segments: [[Sample]] {
        samples.reduce(into: []) { segments, sample in
            if let last = segments.last?.last, sample.date.timeIntervalSince(last.date) <= Self.longestStep {
                segments[segments.count - 1].append(sample)
            } else {
                segments.append([sample])
            }
        }
    }
}
