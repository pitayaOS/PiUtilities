// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit
import Testing

struct WidgetTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func historyKeepsTwelveHours() {
        var history = TemperatureHistory()
        for quarter in 0..<100 {
            history.add(50, at: start + Double(quarter) * 900)
        }
        #expect(history.samples.count == 49)
        #expect(history.segments.count == 1)
    }

    @Test func gapsBreakTheLine() {
        var history = TemperatureHistory()
        history.add(50, at: start)
        history.add(51, at: start + 900)
        history.add(nil, at: start + 1800)
        history.add(52, at: start + 900 + TemperatureHistory.longestStep + 1)
        #expect(history.segments.map { $0.map(\.temperature) } == [[50, 51], [52]])
    }

    /// A label too close to the right edge would be cut to three dots, so it is left out.
    @Test func labelsHaveRoom() {
        #expect(!TemperatureChart.hasRoom(at: start - 41 * 60, until: start) && !TemperatureChart.hasRoom(at: start - 2 * 3600, until: start))
        #expect(TemperatureChart.hasRoom(at: start - 3 * 3600, until: start) && TemperatureChart.hasRoom(at: start - TemperatureHistory.span, until: start))
    }

    @Test func twoWidgetsAreOneSample() {
        var history = TemperatureHistory()
        history.add(50, at: start)
        history.add(51, at: start + 1)
        #expect(history.samples.map(\.temperature) == [51])
    }

    @Test func aClockSetBack() {
        var history = TemperatureHistory()
        history.add(50, at: start + 7200)
        history.add(51, at: start)
        #expect(history.samples.map(\.temperature) == [51])
    }

    /// The sandbox keeps the widget from the firmware. pitayaOS Settings tells it.
    @Test func throttlingFromPiSettings() throws {
        let store = TestDefaults(), defaults = store.values, name = "io.xcr.PiSettingsTests.\(UUID().uuidString)"
        defer { withExtendedLifetime(store) {} }
        let pi = BoardProvider(board: Board(source: SimulatedBoard(.withoutFirmware)), sharedThrottling: SharedThrottling(name: name))
        #expect(pi.entry(at: start, defaults: defaults).reading.throttling == nil)
        do {
            let app = try #require(SharedThrottling(name: name))
            app.publish([.undervoltage, .undervoltageOccurred])
            #expect(pi.entry(at: start, defaults: defaults).reading.throttling == [.undervoltage, .undervoltageOccurred])
        }
        // What the board says itself counts for more.
        let own = BoardProvider(board: Board(source: SimulatedBoard()), sharedThrottling: pi.sharedThrottling)
        #expect(own.entry(at: start, defaults: defaults).reading.throttling == [])
    }

    @Test func entries() throws {
        let store = TestDefaults(), defaults = store.values
        defer { withExtendedLifetime(store) {} }
        let pi = BoardProvider(board: Board(source: SimulatedBoard(.named("normal"))))
        let first = pi.entry(at: start, defaults: defaults)
        #expect(first.identity != nil && first.reading.temperature != nil)
        #expect(pi.entry(at: start + 900, defaults: defaults).history.samples.count == 2)

        guard !isOnRaspberryPi else { return }
        let another = BoardProvider(board: Board(source: SystemBoard())).entry(at: start, defaults: defaults)
        #expect(another.identity == nil && another.history.samples.isEmpty)
    }
}
