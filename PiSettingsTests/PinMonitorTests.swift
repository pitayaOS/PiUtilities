// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader.Simulation
import PiPins
import Synchronization
import Testing

/// There is one simulated header for each process, so one test runs at a time.
@Suite(.serialized) struct PinMonitorTests {
    private func eventually(_ isSo: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if isSo() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func thePaneComesAndGoesWithTheDriver() async {
        sim_start()
        defer { sim_end() }
        sim_driver_away(true)
        let monitor = PinMonitor()
        #expect(!monitor.isAvailable && monitor.error == nil, "nobody has looked yet")
        monitor.isWindowVisible = true
        #expect(await eventually { monitor.error == .noDriver })
        #expect(!monitor.isAvailable)
        monitor.isWindowVisible = false
        sim_driver_away(false)
        monitor.isWindowVisible = true
        #expect(await eventually { monitor.isAvailable })
        #expect(monitor.pins.count == 28)
    }

    /// Once a second, and only while the pane and the window can be seen.
    @Test func looksOnlyWhileSomebodySees() async throws {
        let looks = Atomic(0)
        let monitor = PinMonitor { () throws(PinError) in
            looks.add(1, ordering: .relaxed)
            return []
        }
        func count() -> Int { looks.load(ordering: .relaxed) }
        monitor.isPaneShown = true
        try await Task.sleep(for: .milliseconds(50))
        #expect(count() == 0, "the window is not there")
        monitor.isWindowVisible = true
        #expect(await eventually { count() == 1 })
        #expect(await eventually { count() == 2 }, "nobody looks again")
        monitor.isWindowVisible = false
        let last = count()
        try await Task.sleep(for: .milliseconds(1400))
        #expect(count() <= last + 1, "at most the look that was under way")
        monitor.isPaneShown = false
        monitor.isWindowVisible = true
        #expect(await eventually { count() > last })
        let one = count()
        try await Task.sleep(for: .milliseconds(1400))
        #expect(count() == one, "without the pane one look is enough")
    }

    /// Also while another pane is shown, as the row in the sidebar depends on it.
    @Test func aMissingDriverIsLookedForAgain() async throws {
        let isMissing = Atomic(true), looks = Atomic(0)
        let monitor = PinMonitor(patience: 0.1) { () throws(PinError) in
            looks.add(1, ordering: .relaxed)
            if isMissing.load(ordering: .relaxed) { throw .noDriver }
            return []
        }
        monitor.isWindowVisible = true
        #expect(await eventually { looks.load(ordering: .relaxed) >= 3 && monitor.error == .noDriver })
        isMissing.store(false, ordering: .relaxed)
        #expect(await eventually { monitor.error == nil })
        let last = looks.load(ordering: .relaxed)
        try await Task.sleep(for: .milliseconds(400))
        #expect(looks.load(ordering: .relaxed) == last, "it is there, and nobody sees the pins")
    }

    @Test func whoUsesWhat() async throws {
        PinMonitor.simulate()
        defer { sim_end() }
        let pins = try PinStatus.all()
        let users = PinUser.all(of: pins)
        #expect(users.first { $0.name == "python3" }?.numbers == [17, 27])
        #expect(users.first { $0.name == "I2C1" }?.numbers == [2, 3])
        #expect(users.first { $0.name == "macOS (NVRAM flash)" }?.numbers == [8, 9, 10, 11])
        #expect(Set(users.flatMap(\.numbers)).count == users.flatMap(\.numbers).count)
        #expect(HeaderPlace.pin(17).look(in: pins) == .usedHigh && HeaderPlace.pin(22).look(in: pins) == .used && HeaderPlace.pin(5).look(in: pins) == .free)
        #expect(pins[17].functionTitle == "Output" && pins[27].functionTitle == "Input" && pins[2].functionTitle == "SDA1" && pins[5].functionTitle == "None")
        #expect(pins[8].functionTitle == "Output" && pins[9].functionTitle == "SPI0_MISO", "the flash's chip select has no function, and is driven")
        #expect(pins[5].levelTitle == Wording.notAvailable )
        // Nobody has pin 24, but somebody left it on.
        #expect(PinUser.left(in: pins).map(\.numbers) == [[24]] && !users.contains { $0.numbers.contains(24) })
        #expect(HeaderPlace.pin(24).look(in: pins) == .left && pins[24].holder.title == "Not in Use" && pins[24].holder.setter != nil)
    }
}
