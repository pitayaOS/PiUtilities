// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit
import Testing

struct AlertTrackerTests {
    private func reading(_ temperature: Double? = 50, _ throttling: ThrottlingState? = []) -> BoardReading {
        BoardReading(temperature: temperature, throttling: throttling)
    }

    @Test func nothing() {
        var tracker = AlertTracker()
        #expect(tracker.update(with: reading(), at: 0) == [])
        #expect(tracker.active.isEmpty)
    }

    @Test func toldOnceWhileItLasts() {
        var tracker = AlertTracker()
        #expect(tracker.update(with: reading(50, .undervoltage), at: 0) == [.undervoltage])
        for time in stride(from: 5.0, to: 600, by: 5) {
            #expect(tracker.update(with: reading(50, [.undervoltage, .undervoltageOccurred]), at: time) == [])
            #expect(tracker.active == [.undervoltage])
        }
    }

    /// A supply at its limit drops out for moments: one alert.
    @Test func flickering() {
        var tracker = AlertTracker()
        var told = 0
        for step in 0..<100 {
            let now: ThrottlingState = step.isMultiple(of: 3) ? [.undervoltage, .undervoltageOccurred] : .undervoltageOccurred
            told += tracker.update(with: reading(50, now), at: Double(step) * 5).count
        }
        #expect(told == 1)
    }

    @Test func toldAgainAfterAQuietPeriod() {
        var tracker = AlertTracker()
        _ = tracker.update(with: reading(50, [.undervoltage, .undervoltageOccurred]), at: 0)
        _ = tracker.update(with: reading(50, .undervoltageOccurred), at: 59)
        #expect(tracker.active == [.undervoltage])
        _ = tracker.update(with: reading(50, .undervoltageOccurred), at: 60)
        #expect(tracker.active.isEmpty)
        #expect(tracker.update(with: reading(50, [.undervoltage, .undervoltageOccurred]), at: 65) == [.undervoltage])
    }

    /// Shorter than the time between two readings: only the firmware's memory shows it.
    @Test func betweenTwoReadings() {
        var tracker = AlertTracker()
        #expect(tracker.update(with: reading(), at: 0) == [])
        #expect(tracker.update(with: reading(50, .undervoltageOccurred), at: 5) == [.undervoltage])
        #expect(tracker.update(with: reading(50, .undervoltageOccurred), at: 10) == [])
        #expect(tracker.update(with: reading(50, .undervoltageOccurred), at: 65) == [])
        #expect(tracker.active.isEmpty)
    }

    /// What happened before the app started is no news.
    @Test func history() {
        var tracker = AlertTracker()
        #expect(tracker.update(with: reading(50, [.undervoltageOccurred, .throttlingOccurred]), at: 0) == [])
        #expect(tracker.active.isEmpty)
    }

    @Test func throttlingWithAKnownReasonIsNotToldTwice() {
        var tracker = AlertTracker()
        #expect(tracker.update(with: reading(50, [.undervoltage, .frequencyCapped]), at: 0) == [.undervoltage])
        #expect(tracker.active == [.undervoltage, .throttling])

        var hot = AlertTracker()
        #expect(hot.update(with: reading(79, .throttled), at: 0) == [.heat])
        #expect(hot.update(with: reading(84, .throttled), at: 5) == [])

        var unexplained = AlertTracker()
        #expect(unexplained.update(with: reading(50, .throttled), at: 0) == [.throttling])
    }

    @Test func heatHasHysteresis() {
        var tracker = AlertTracker()
        #expect(tracker.update(with: reading(79.9), at: 0) == [])
        #expect(tracker.update(with: reading(80), at: 5) == [.heat])
        #expect(tracker.update(with: reading(76), at: 100) == [])
        #expect(tracker.active == [.heat])
        _ = tracker.update(with: reading(74.9), at: 160)
        #expect(tracker.active.isEmpty)
        #expect(tracker.update(with: reading(76), at: 165) == [])
    }

    /// Heat works without the firmware's bits, as long as they cannot be read.
    @Test func withoutThrottlingBits() {
        var tracker = AlertTracker()
        #expect(tracker.update(with: reading(85, nil), at: 0) == [.heat])
    }

    /// A reading that fails ends nothing and begins nothing.
    @Test func unknown() {
        var tracker = AlertTracker()
        _ = tracker.update(with: reading(85, .undervoltage), at: 0)
        #expect(tracker.update(with: reading(nil, nil), at: 500) == [])
        #expect(tracker.active == [.undervoltage, .heat])
        #expect(tracker.update(with: reading(85, .undervoltage), at: 505) == [])
    }

    /// But nobody goes on for ever about what was measured long ago.
    @Test func unknownForLong() {
        var tracker = AlertTracker()
        _ = tracker.update(with: reading(85, .undervoltage), at: 0)
        _ = tracker.update(with: reading(nil, nil), at: 599)
        #expect(tracker.active == [.undervoltage, .heat])
        _ = tracker.update(with: reading(85, nil), at: 600)
        #expect(tracker.active == [.heat])
    }

    @Test func throttlingIsToldIfItsReasonIsNot() {
        var tracker = AlertTracker()
        #expect(tracker.update(with: reading(84, .throttled), at: 0, wanted: [.throttling]) == [.throttling])
        #expect(tracker.active == [.heat, .throttling])
    }
}
