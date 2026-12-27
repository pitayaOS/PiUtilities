// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit
import Testing

struct WiFiControllerTests {
    private let source = SimulatedBoard()
    private let defaults = TestDefaults()

    /// What the app would have done.
    private final class Told {
        var hints = 0
        var taken = 0
    }

    private func controller(_ told: Told = Told()) -> WiFiController {
        let wifi = WiFiController(board: Board(source: source), defaults: defaults.values, interval: .milliseconds(1))
        wifi.tell = { told.hints += 1 }
        wifi.takeBack = { told.taken += 1 }
        return wifi
    }

    private func until(_ isTrue: () -> Bool) async throws { while !isTrue() { try await Task.sleep(for: .milliseconds(2)) } }
    private func rounds(_ wifi: WiFiController) async throws { for _ in 0..<4 { wifi.update(); try await until { !wifi.isLooking && !wifi.automatic.isWorking } } }

    /// Once for each time that it begins, also over a restart of the app.
    @Test(.timeLimit(.minutes(1))) func theHint() async throws {
        let told = Told(), wifi = controller(told)
        try await rounds(wifi)
        #expect(wifi.isAvailable && !wifi.mayBeSlow && told.hints == 0)
        source.update { $0.wifi?.mayBeSlow = true }
        try await rounds(wifi)
        #expect(wifi.mayBeSlow && told.hints == 1)
        let next = controller(told)
        try await rounds(next)
        #expect(next.mayBeSlow && told.hints == 1)
        // The network was gone for a moment, and the chip still has the fault.
        for mayBeSlow in [false, true] {
            source.update { $0.wifi?.mayBeSlow = mayBeSlow }
            try await rounds(next)
            #expect(next.mayBeSlow == mayBeSlow && told.hints == 1 && told.taken == 0)
        }
        // Somebody restarted the chip.
        source.update { $0.wifi?.mayBeSlow = false; $0.wifi?.automatic.count = 1 }
        try await rounds(next)
        #expect(!next.mayBeSlow && told.hints == 1 && told.taken == 1)
        source.update { $0.wifi?.mayBeSlow = true }
        try await rounds(next)
        #expect(told.hints == 2)
        // After a restart of macOS nobody has seen the false between.
        source.update { $0.wifi?.automatic = DriverSwitch(isOn: false, driver: "2", count: 1, failures: 0) }
        try await rounds(next)
        #expect(told.hints == 3 && told.taken == 2)
    }

    /// Not where 5 GHz does not matter.
    @Test(.timeLimit(.minutes(1))) func onlyOn5GHz() async throws {
        let told = Told(), wifi = controller(told)
        for band in [WiFiReading.Band.ghz2, .none] {
            source.update { $0.wifi?.mayBeSlow = true; $0.wifi?.band = band }
            try await rounds(wifi)
            #expect(!wifi.mayBeSlow && told.hints == 0)
        }
        source.update { $0.wifi?.band = nil }
        try await rounds(wifi)
        #expect(wifi.mayBeSlow && told.hints == 1, "a driver that does not say the band")
        source.update { $0.wifi?.band = .ghz2 }
        try await rounds(wifi)
        source.update { $0.wifi?.band = .ghz5 }
        try await rounds(wifi)
        #expect(told.hints == 1)
    }

    @Test(.timeLimit(.minutes(1))) func muted() async throws {
        let told = Told(), wifi = controller(told)
        #expect(wifi.notifies)
        wifi.notifies = false
        source.update { $0.wifi?.mayBeSlow = true }
        try await rounds(wifi)
        #expect(wifi.mayBeSlow && told.hints == 0, "the page still says it")
        let next = controller(told)
        #expect(!next.notifies)
        next.notifies = true
        try await rounds(next)
        #expect(told.hints == 0 && controller().notifies, "the next one, not this one")
        source.update { $0.wifi?.automatic.count = 1 }
        try await rounds(next)
        #expect(told.hints == 1)
    }

    /// Then the driver takes care of it.
    @Test(.timeLimit(.minutes(1))) func noHintWithTheSwitch() async throws {
        let told = Told(), wifi = controller(told)
        wifi.automatic.choose(true)
        source.update { $0.wifi?.mayBeSlow = true }
        try await rounds(wifi)
        #expect(!wifi.mayBeSlow && told.hints == 0)
        // It gives up.
        source.update { $0.wifi?.automatic = DriverSwitch(isOn: false, driver: "1", count: 2, failures: 2) }
        try await rounds(wifi)
        #expect(wifi.mayBeSlow && wifi.automatic.wasSwitchedOff && told.hints == 1)
    }

    /// Sound played over Bluetooth, so the driver left this connection alone, and does not come back to it.
    @Test(.timeLimit(.minutes(1))) func leftAloneByTheDriver() async throws {
        let told = Told(), wifi = WiFiController(board: Board(source: source), defaults: defaults.values, interval: .milliseconds(1), patience: 0.2)
        wifi.tell = { told.hints += 1 }
        wifi.automatic.choose(true)
        source.update { $0.wifi?.mayBeSlow = true }
        let start = ContinuousClock.now
        try await rounds(wifi)
        #expect(!wifi.mayBeSlow || .now - start > .milliseconds(200))
        while !wifi.mayBeSlow { try await rounds(wifi) }
        #expect(ContinuousClock.now - start >= .milliseconds(200) && told.hints == 0, "on the page alone")
        // Another network is another chance.
        source.update { $0.wifi?.mayBeSlow = false }
        try await rounds(wifi)
        source.update { $0.wifi?.mayBeSlow = true }
        let again = ContinuousClock.now
        try await rounds(wifi)
        #expect(!wifi.mayBeSlow || .now - again > .milliseconds(200))
    }

    @Test(.timeLimit(.minutes(1))) func restarting() async throws {
        let told = Told(), wifi = controller(told)
        source.update { $0.wifi?.mayBeSlow = true }
        try await rounds(wifi)
        #expect(await wifi.restartNow())
        #expect(wifi.restart == .running && !wifi.mayBeSlow && told.taken == 1)
        #expect(await wifi.restartNow(), "the same one")
        try await until { wifi.restart != .running }
        #expect(wifi.restart == .back(.ghz5) && wifi.reading?.automatic.count == 1 && told.hints == 1)
        wifi.forgetResult()
        #expect(wifi.restart == nil)
    }

    /// The link comes before the password is accepted, and may go away again.
    @Test(.timeLimit(.minutes(1))) func aLinkThatFails() async throws {
        let wifi = controller()
        #expect(await wifi.restartNow())
        source.update { $0.bandsToCome = [.ghz5, .ghz5, .ghz5, .ghz5, .none, .ghz5, .ghz5, .none, .none, .ghz2] }
        try await until { wifi.restart != .running }
        #expect(wifi.restart == .back(.ghz2))
        // macOS goes on to a better one, and then the network goes away: that is no news of the restart.
        for band in [WiFiReading.Band.ghz5, .none] {
            source.update { $0.wifi?.band = band }
            try await rounds(wifi)
            #expect(wifi.restart == .back(.ghz5))
        }
    }

    @Test(.timeLimit(.minutes(1))) func doesNotComeBack() async throws {
        let wifi = controller()
        source.update { $0.looksUntilWiFi = nil }
        #expect(await wifi.restartNow())
        wifi.forgetResult()
        #expect(wifi.restart == .running, "it still runs")
        try await until { wifi.restart != .running }
        #expect(wifi.restart == .notBack && wifi.reading?.band == WiFiReading.Band.none)
        try await rounds(wifi)
        #expect(wifi.restart == .notBack)
        source.update { $0.wifi?.band = .ghz2 }
        try await rounds(wifi)
        #expect(wifi.restart == .back(.ghz2), "later than somebody has waited")
    }

    /// The driver refuses it then, and the button is dimmed.
    @Test(.timeLimit(.minutes(1))) func withoutANetwork() async throws {
        let wifi = controller()
        source.update { $0.wifi?.band = WiFiReading.Band.none }
        try await rounds(wifi)
        #expect(!wifi.canRestart)
        #expect(await !wifi.restartNow(), "it can go between the look and the click")
        #expect(wifi.restart == .refused(.notReady))
        for band in [WiFiReading.Band.ghz2, .ghz5, nil] {
            source.update { $0.wifi?.band = band }
            try await rounds(wifi)
            #expect(wifi.canRestart)
        }
    }

    /// The chip was not restarted, so nobody may read that all is well.
    @Test(.timeLimit(.minutes(1))) func theNetworkGoesAfterTheAnswer() async throws {
        let wifi = controller()
        source.update { $0.losesWiFiBeforeRestart = true; $0.wifi?.mayBeSlow = true }
        #expect(await wifi.restartNow())
        #expect(!wifi.canRestart)
        try await until { wifi.restart != .running }
        #expect(wifi.restart == .leftOut && wifi.mayBeSlow)
        // Nor if it does not come back: the chip is not to blame.
        source.update { ($0.looksUntilWiFi, $0.bandsToCome) = (nil, []) }
        #expect(await wifi.restartNow())
        try await until { wifi.restart != .running }
        #expect(wifi.restart == .leftOut)
    }

    @Test(.timeLimit(.minutes(1))) func refused() async throws {
        let wifi = controller()
        for answer in [WiFiRestartAnswer.notReady, .tooSoon] {
            source.update { $0.wifiRestartAnswer = answer }
            #expect(await !wifi.restartNow())
            #expect(wifi.restart == .refused(answer))
        }
        source.update { $0.setWiFiRestartError = .notPermitted }
        #expect(await !wifi.restartNow())
        #expect(try wifi.restart == .failed(.notPermitted) && source.wifi().automatic.count == 0)
    }

    /// An older driver, and none at all.
    @Test(.timeLimit(.minutes(1))) func withoutTheDriver() async throws {
        source.update { $0.wifi = nil }
        let told = Told(), wifi = controller(told)
        try await rounds(wifi)
        #expect(!wifi.isAvailable && !wifi.mayBeSlow && wifi.reading == nil)
        #expect(await !wifi.restartNow())
        guard !isOnRaspberryPi else { return }
        let another = WiFiController(board: Board(source: SystemBoard()), defaults: defaults.values)
        try await rounds(another)
        #expect(!another.isAvailable && told.hints == 0)
    }

    /// The driver goes away under the restart: it does not run forever.
    @Test(.timeLimit(.minutes(1))) func theDriverGoesAway() async throws {
        let wifi = controller()
        source.update { $0.looksUntilWiFi = nil }
        #expect(await wifi.restartNow())
        source.update { $0.wifi = nil }
        try await until { wifi.restart != .running }
        #expect(wifi.restart == .notBack)
    }
}
