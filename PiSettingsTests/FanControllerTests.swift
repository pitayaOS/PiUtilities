// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import IOKit
import PiKit
import Synchronization
import Testing

struct FanControllerTests {
    private let source = SimulatedBoard()
    private let defaults = TestDefaults()

    private func controller() -> FanController { FanController(board: Board(source: source), defaults: defaults.values) }
    private func until(_ isTrue: () -> Bool) async throws { while !isTrue() { try await Task.sleep(for: .milliseconds(2)) } }
    /// Long enough for some rounds, to see that nothing happens.
    private func rounds(_ fan: FanController) async throws { for _ in 0..<5 { fan.update(); try await until { !fan.isWorking } } }
    private var set: FanCurve? { try? source.fanControl().set }

    /// The driver refuses a curve that breaks its rules, and one below its lowest would not be what the page says.
    @Test func everyChoiceIsACurveThatTheDriverTakes() throws {
        let own = try source.fanControl().own
        for choice in FanController.Choice.allCases {
            guard let curve = choice.curve else { continue }
            #expect(throws: Never.self) { try source.setFanCurve(curve) }
            #expect((0...90).allSatisfy { curve.level(at: Double($0)) >= own.level(at: Double($0)) }, "\(choice)")
            #expect((0...90).contains { curve.level(at: Double($0)) > own.level(at: Double($0)) }, "\(choice)")
            #expect(curve.level(at: 75) == 1, "full speed before the firmware slows the processor down at 80 degrees")
        }
        #expect(FanController.Choice.automatic.curve == nil && FanController.Choice.quieter.curve == nil)
    }

    /// Up to RaspberryPiRP1Fan 1.6 it would do nothing, so it is not there. What was chosen counts again with a driver that can do it.
    @Test(.timeLimit(.minutes(1))) func quieterNeedsADriverThatAllowsIt() async throws {
        defaults.values.set("quieter", forKey: "FanCurve")
        let fan = controller()
        fan.update()
        try await until { fan.state != nil }
        try await rounds(fan)
        #expect(set == nil && fan.choice == .automatic && fan.choices == [.automatic, .cooler, .fullSpeed] && fan.problem == nil)
        source.update { $0.fanControl?.lowest = SimulatedBoard.State.driversLowest }
        let next = controller()
        next.update()
        try await until { next.state?.holder == .thisApp }
        #expect(set == SimulatedBoard.State.driversLowest && next.choice == .quieter && next.choices == FanController.Choice.allCases)
        #expect(next.state?.level(at: 58) == 77.0 / 255 && next.state?.level(at: 80) == 1)
        // A later driver may find that the chip gets too warm, and allow less.
        let raised = FanCurve([.init(from: 0, speed: 64), .init(from: 50_000, speed: 90), .init(from: 70_000, speed: 255)])
        source.update { $0.fanControl?.lowest = raised }
        next.update()
        try await until { next.state?.set == raised }
        #expect(next.choice == .quieter && next.problem == nil)
        next.choose(.automatic)
        try await until { next.state?.holder == .nobody }
        #expect(set == nil && next.state?.level(at: 58) == 153.0 / 255)
    }

    @Test(.timeLimit(.minutes(1))) func choosing() async throws {
        let fan = controller()
        #expect(fan.choice == .automatic && !fan.isAvailable)
        fan.choose(.cooler)
        try await until { fan.state?.holder == .thisApp }
        #expect(set == FanController.Choice.cooler.curve && fan.isAvailable && fan.problem == nil)
        fan.choose(.fullSpeed)
        fan.choose(.cooler)
        fan.choose(.fullSpeed)
        try await until { fan.state?.set == FanController.Choice.fullSpeed.curve }
        #expect(set == FanController.Choice.fullSpeed.curve, "the last one counts")
        fan.choose(.automatic)
        try await until { fan.state?.holder == .nobody }
        #expect(set == nil)
    }

    /// At the next start of the app, and after the driver was away.
    @Test(.timeLimit(.minutes(1))) func setsItAgain() async throws {
        let first = controller()
        first.choose(.cooler)
        try await until { first.state?.holder == .thisApp }
        try source.setFanCurve(nil)
        first.update()
        try await until { set != nil }

        try source.setFanCurve(nil)
        let second = controller()
        #expect(second.choice == .cooler)
        second.update()
        try await until { second.state?.holder == .thisApp }
        #expect(set == FanController.Choice.cooler.curve)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [(FanControlState.Holder.anotherApp, FanController.Problem.anotherApp), (.stalled, .stalled)])
    func onlyAPersonDecides(_ holder: FanControlState.Holder, _ problem: FanController.Problem) async throws {
        defaults.values.set("cooler", forKey: "FanCurve")
        source.update { $0.fanControl?.holder = holder }
        let fan = controller()
        try await rounds(fan)
        #expect(set == nil && fan.problem == problem)
        fan.tryAgain()
        try await until { fan.state?.holder == .thisApp }
        #expect(fan.problem == nil && set != nil)
    }

    @Test(.timeLimit(.minutes(1))) func aRefusalIsShown() async throws {
        source.update { $0.fanControlError = .notPermitted }
        let fan = controller()
        fan.choose(.cooler)
        try await until { fan.error != nil }
        #expect(fan.isAvailable && fan.problem == .notPermitted && fan.choice == .cooler)
        source.update { $0.fanControlError = .failed(kIOReturnNoResources) }
        fan.update()
        try await until { fan.problem == .failed(.failed(kIOReturnNoResources)) }
        source.update { $0.fanControlError = nil }
        fan.update()
        try await until { fan.state?.holder == .thisApp }
        #expect(fan.problem == nil)
    }

    @Test(.timeLimit(.minutes(1))) func anOlderDriver() async throws {
        source.update { $0.fanControl = nil }
        let fan = controller()
        fan.beginViewing()
        try await until { fan.error != nil }
        #expect(!fan.isAvailable && fan.problem == nil)
    }

    /// Neither a new driver nor an app that starts anew makes the fan stand still once more.
    @Test(.timeLimit(.minutes(1))) func aStallIsRemembered() async throws {
        defaults.values.set("cooler", forKey: "FanCurve")
        source.update { $0.fanControl?.holder = .stalled }
        let first = controller()
        first.update()
        try await until { first.problem == .stalled }
        source.update { $0.fanControl?.holder = .nobody }
        try await rounds(first)
        #expect(set == nil && first.problem == .stalled)
        let second = controller()
        try await rounds(second)
        #expect(set == nil && second.problem == .stalled)
        second.choose(.fullSpeed)
        try await until { second.state?.holder == .thisApp }
        #expect(second.problem == nil && !controller().hasStalled)
    }

    @Test(.timeLimit(.minutes(1))) func aRefusedChangeLeavesTheCurveBefore() async throws {
        let fan = controller()
        fan.choose(.fullSpeed)
        try await until { fan.state?.holder == .thisApp }
        source.update { $0.setFanCurveError = .notPermitted }
        fan.choose(.cooler)
        try await until { fan.error != nil }
        #expect(fan.problem == .notPermitted && fan.state?.set == FanController.Choice.fullSpeed.curve)
    }

    @Test(.timeLimit(.minutes(1))) func automaticIsTriedUntilItIsTrue() async throws {
        let fan = controller()
        fan.choose(.fullSpeed)
        try await until { fan.state?.holder == .thisApp }
        source.update { $0.fanControlError = .timeout }
        fan.choose(.automatic)
        try await until { fan.error != nil }
        source.update { $0.fanControlError = nil }
        #expect(set != nil)
        fan.update()
        try await until { fan.state?.holder == .nobody }
        #expect(set == nil && fan.problem == nil)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [FanController.Choice.automatic, .fullSpeed])
    func aChoiceDuringACall(_ choice: FanController.Choice) async throws {
        let slow = SlowBoard()
        let fan = FanController(board: Board(source: slow), defaults: defaults.values)
        fan.choose(.cooler)
        try await until { slow.waiting.load(ordering: .relaxed) == 1 }
        fan.choose(choice)
        #expect(slow.waiting.load(ordering: .relaxed) == 1, "one call at a time")
        slow.isSlow.store(false, ordering: .relaxed)
        slow.gate.signal()
        try await until { fan.state.map { $0.set == choice.curve } ?? false }
        #expect(try slow.board.fanControl().set == choice.curve)
    }

    /// Its first curve, or the first switching of its light, takes until the test lets it go on.
    final class SlowBoard: BoardSource {
        let board = SimulatedBoard()
        let gate = DispatchSemaphore(value: 0)
        let isSlow = Atomic(true)
        let waiting = Atomic(0)
        func statusLight() throws(BoardError) -> DriverSwitch { try board.statusLight() }
        func wifi() throws(BoardError) -> WiFiReading { try board.wifi() }
        func setWiFiRestart(_ isOn: Bool) throws(BoardError) { try board.setWiFiRestart(isOn) }
        func restartWiFi() throws(BoardError) -> WiFiRestartAnswer { try board.restartWiFi() }
        private func wait() {
            if isSlow.load(ordering: .relaxed) {
                waiting.add(1, ordering: .relaxed)
                gate.wait()
            }
        }
        func setStatusLight(followsDisks: Bool) throws(BoardError) {
            wait()
            try board.setStatusLight(followsDisks: followsDisks)
        }
        func setFanCurve(_ curve: FanCurve?) throws(BoardError) {
            wait()
            try board.setFanCurve(curve)
        }
        func fanControl() throws(BoardError) -> FanControlState { try board.fanControl() }
        func identity() throws(BoardError) -> BoardIdentity { try board.identity() }
        func clockLimits() -> ClockLimits { board.clockLimits() }
        func fan() throws(BoardError) -> FanReading { try board.fan() }
        func pcieLink() throws(BoardError) -> PCIeLink? { try board.pcieLink() }
        func complete(_ identity: inout BoardIdentity) throws(BoardError) { try board.complete(&identity) }
        func response(to request: FirmwareRequest) throws(BoardError) -> String { try board.response(to: request) }
        func startRecord() -> StartRecord { board.startRecord() }
        func bootloader() throws(BoardError) -> BootloaderReading { try board.bootloader() }
    }

    /// Automatic needs nobody to ask.
    @Test func quiet() async throws {
        let fan = controller()
        try await rounds(fan)
        #expect(fan.state == nil && fan.error == nil)
        fan.beginViewing()
        try await until { fan.state != nil }
        fan.endViewing()
        source.update { $0.fanControlError = .timeout }
        try await rounds(fan)
        #expect(fan.error == nil)
    }
}
