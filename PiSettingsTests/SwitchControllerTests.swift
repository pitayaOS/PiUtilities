// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit
import Testing

struct SwitchControllerTests {
    private let source = SimulatedBoard()
    private let defaults = TestDefaults()

    private func controller() -> SwitchController { SwitchController(.statusLight, board: Board(source: source), defaults: defaults.values) }
    private func until(_ isTrue: () -> Bool) async throws { while !isTrue() { try await Task.sleep(for: .milliseconds(2)) } }
    /// Long enough for some rounds, to see that nothing happens.
    private func rounds(_ light: SwitchController) async throws { for _ in 0..<5 { light.update(); try await until { !light.isWorking } } }
    private var isSet: Bool? { try? source.statusLight().isOn }

    @Test(.timeLimit(.minutes(1))) func choosing() async throws {
        let light = controller()
        #expect(!light.isAvailable && !light.isOn)
        light.update()
        try await until { light.isAvailable }
        light.choose(true)
        #expect(light.isOn)
        try await until { light.state?.isOn == true }
        #expect(isSet == true && light.error == nil)
        light.choose(false)
        light.choose(true)
        light.choose(false)
        try await rounds(light)
        #expect(isSet == false && !light.isOn, "the last one counts")
    }

    /// The driver forgets it at a restart.
    @Test(.timeLimit(.minutes(1))) func setsItAgain() async throws {
        let first = controller()
        first.choose(true)
        try await until { isSet == true }
        source.update { $0.statusLight = DriverSwitch(isOn: false, driver: "2") }
        first.update()
        try await until { isSet == true }
        source.update { $0.statusLight = nil }
        try await rounds(first)
        #expect(!first.isAvailable && first.isOn)
        source.update { $0.statusLight = DriverSwitch(isOn: false, driver: "3") }
        let second = controller()
        #expect(second.isOn)
        second.update()
        try await until { isSet == true }
    }

    /// As with raspi-config: the app takes it over, and keeps it for the next start.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func somebodyElseSwitches(_ isOn: Bool) async throws {
        let light = controller()
        light.choose(!isOn)
        try await rounds(light)
        try source.setStatusLight(followsDisks: isOn)
        try await rounds(light)
        #expect(isSet == isOn && light.isOn == isOn && controller().isOn == isOn)
    }

    /// The driver goes on without the app, and the app does not undo it when it comes back.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func somebodyElseSwitchesWithoutTheApp(_ isOn: Bool) async throws {
        let first = controller()
        first.choose(!isOn)
        try await rounds(first)
        try source.setStatusLight(followsDisks: isOn)
        let second = controller()
        try await rounds(second)
        #expect(isSet == isOn && second.isOn == isOn)
    }

    /// The app may end before it is allowed.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func refusedUntilTheNextStart(_ isOn: Bool) async throws {
        let first = controller()
        first.choose(!isOn)
        try await rounds(first)
        source.update { $0.setStatusLightError = .notPermitted }
        first.choose(isOn)
        try await rounds(first)
        source.update { $0.setStatusLightError = nil }
        let second = controller()
        #expect(second.isOn == isOn)
        try await rounds(second)
        #expect(isSet == isOn && second.isOn == isOn)
        // It is done, so from now on others count again.
        try source.setStatusLight(followsDisks: !isOn)
        let third = controller()
        try await rounds(third)
        #expect(isSet == !isOn && third.isOn == !isOn)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func aChoiceDuringACall(_ isOn: Bool) async throws {
        let slow = FanControllerTests.SlowBoard()
        try slow.board.setStatusLight(followsDisks: isOn)
        let light = SwitchController(.statusLight, board: Board(source: slow), defaults: defaults.values)
        light.choose(!isOn)
        try await until { slow.waiting.load(ordering: .relaxed) == 1 }
        light.choose(isOn)
        slow.isSlow.store(false, ordering: .relaxed)
        slow.gate.signal()
        try await rounds(light)
        #expect(try light.isOn == isOn && slow.board.statusLight().isOn == isOn)
    }

    @Test(.timeLimit(.minutes(1))) func onBeforeTheApp() async throws {
        try source.setStatusLight(followsDisks: true)
        let light = controller()
        try await rounds(light)
        #expect(isSet == true && light.isOn)
    }

    /// The choice is not lost, and holds as soon as it can.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func refused(_ isOn: Bool) async throws {
        try source.setStatusLight(followsDisks: !isOn)
        source.update { $0.setStatusLightError = .notPermitted }
        let light = controller()
        light.choose(isOn)
        try await rounds(light)
        #expect(isSet == !isOn && light.isOn == isOn && light.error == .notPermitted && light.isAvailable)
        source.update { $0.setStatusLightError = nil }
        try await rounds(light)
        #expect(isSet == isOn && light.isOn == isOn && light.error == nil)
    }

    /// At login with another user at the screen.
    @Test(.timeLimit(.minutes(1))) func refusedAtTheStart() async throws {
        defaults.values.set(true, forKey: "StatusLightFollowsDisks")
        source.update { $0.setStatusLightError = .notPermitted }
        let light = controller()
        try await rounds(light)
        #expect(isSet == false && light.isOn)
        source.update { $0.setStatusLightError = nil }
        try await rounds(light)
        #expect(isSet == true && light.isOn)
    }

    /// The same with another switch: each has its own choice.
    @Test(.timeLimit(.minutes(1))) func wifi() async throws {
        let light = controller(), wifi = SwitchController(.wifiRestart, board: Board(source: source), defaults: defaults.values)
        wifi.choose(true)
        try await rounds(wifi)
        try await rounds(light)
        #expect(try source.wifi().automatic.isOn && wifi.isOn && wifi.state?.count == 0 && isSet == false && !light.isOn)
        light.choose(true)
        wifi.choose(false)
        try await rounds(wifi)
        try await rounds(light)
        #expect(try !source.wifi().automatic.isOn && isSet == true)
        // After a restart of macOS, and with a count that goes on.
        wifi.choose(true)
        try await rounds(wifi)
        source.update { $0.wifi?.automatic = DriverSwitch(isOn: false, driver: "2", count: 3) }
        let next = SwitchController(.wifiRestart, board: Board(source: source), defaults: defaults.values)
        #expect(next.isOn && !next.isAvailable)
        try await rounds(next)
        #expect(try source.wifi().automatic.isOn && next.isOn && next.state?.count == 3)
        source.update { $0.setWiFiRestartError = .notPermitted }
        next.choose(false)
        try await rounds(next)
        #expect(next.error == .notPermitted && next.isAvailable && !next.isOn)
        // An older driver has no such switch, and the choice stays for the next one.
        source.update { ($0.wifi, $0.setWiFiRestartError) = (nil, nil) }
        try await rounds(next)
        #expect(!next.isAvailable && next.error == .unsupported(nil))
    }

    /// The Wi-Fi driver does that if the Mac does not come back to its network. It is not set again, now or later, until a person does it.
    @Test(.timeLimit(.minutes(1))) func switchedOffByTheDriver() async throws {
        let wifi = SwitchController(.wifiRestart, board: Board(source: source), defaults: defaults.values)
        wifi.choose(true)
        try await rounds(wifi)
        #expect(!wifi.wasSwitchedOff)
        source.update { $0.wifi?.automatic = DriverSwitch(isOn: false, driver: "1", count: 2, failures: 2) }
        try await rounds(wifi)
        #expect(try !source.wifi().automatic.isOn && !wifi.isOn && wifi.wasSwitchedOff)
        let next = SwitchController(.wifiRestart, board: Board(source: source), defaults: defaults.values)
        try await rounds(next)
        #expect(try !source.wifi().automatic.isOn && !next.isOn)
        wifi.choose(true)
        try await rounds(wifi)
        #expect(try source.wifi().automatic.isOn && wifi.isOn && !wifi.wasSwitchedOff)
        wifi.choose(false)
        try await rounds(wifi)
        #expect(!wifi.wasSwitchedOff, "a person did it")
    }

    @Test(.timeLimit(.minutes(1))) func withoutTheDriver() async throws {
        source.update { $0.statusLight = nil }
        let light = controller()
        try await rounds(light)
        #expect(!light.isAvailable && light.error == .driverMissing(SystemBoard.statusLightDriver))
    }
}
