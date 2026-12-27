// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import PiKit

/// What somebody does with the processor's speed. Choosing a higher one is a prototype: it needs a `SpeedPlan`, which only debug builds with the simulated board
/// have (`-SimulateBoard normal -SimulateSpeed YES`). Without one, as on every real board, the page only shows how fast the processor runs.
@Observable
final class SpeedController {
    enum Question: Hashable {
        case trial(Int), keep(Int), restart
    }

    struct RunningCheck: Hashable {
        var speed: Int
        var minutes: Int
        var minutesLeft: Int
        var highestTemperature: Double?
    }

    /// Why no higher speed can be tried now.
    enum Obstacle: Hashable {
        case setByHand, notAsked, lowVoltage, notChecked
        /// Nobody knows yet, and the page says so as its status.
        case reading
        /// The last check at this speed.
        case failed(SpeedPlan.Check.Outcome, speed: Int)
        case warm(Double, speed: Int)

        var pane: Pane? {
            switch self {
            case .lowVoltage: .power
            case .warm: .cooling
            default: nil
            }
        }
    }

    private(set) var plan: SpeedPlan?
    private(set) var check: RunningCheck?
    var question: Question?
    var minutes = 15

    /// Another speed can be chosen.
    var isAvailable: Bool { plan != nil }

    init() {}

    func obstacle(_ shown: ShownReading) -> Obstacle? {
        guard let plan else {
            return nil
        }
        if !shown.asked.contains(.processor) { return .reading }
        if let limit = shown.clockLimits.arm, abs(limit / 1_000_000 - plan.running) > 1 { return .setByHand }
        // Also without the driver: the processor falls to 1.5 GHz a minute after the start, and a check would test only that.
        if shown.clockLimits.isFullSpeedWanted != true { return .notAsked }
        if shown.throttling?.hadUndervoltage == true { return .lowVoltage }
        // Also the kept speed, when the board does not run at it.
        for check in Set([SpeedPlan.standard, plan.running, plan.kept ?? plan.running]).sorted(by: >).compactMap({ plan.checks[$0] }) {
            switch check.outcome {
            case .lowVoltage: return .lowVoltage
            case .wrongResult, .tooSlow: return .failed(check.outcome, speed: check.speed)
            case .passed, .tooHot:
                if let highest = check.highestTemperature, highest > SpeedPlan.warmest { return .warm(highest, speed: check.speed) }
            case .stopped, .unreadable: break
            }
        }
        return plan.checks[SpeedPlan.standard]?.outcome == .passed ? nil : .notChecked
    }

    /// The way back to the standard speed is always among them.
    func choices(_ shown: ShownReading) -> [Int] {
        guard let plan else {
            return []
        }
        return plan.choices.filter { $0 == SpeedPlan.standard || $0 == plan.kept || obstacle(shown) == nil }
    }

    /// The standard speed is set at once. Before a higher one there is a question.
    func choose(_ speed: Int) {
        if speed == SpeedPlan.standard {
            plan?.chooseStandard()
        } else if speed != plan?.kept {
            question = .trial(speed)
        }
    }

    func confirm(_ question: Question) {
        self.question = nil
        switch question {
        case .trial(let speed): if plan?.prepareTrial(of: speed) == true { restart() }
        case .keep: plan?.keep()
        case .restart: restart()
        }
    }

    func useKeptAgain() {
        plan?.useKeptAgain()
        question = .restart
    }

    func stayAtStandard() { plan?.chooseStandard() }
    func dismissNotice() { plan?.dismissNotice() }

    #if DEBUG
    // A pretended Pi: it restarts at once, and an hour of a check takes seconds.
    @ObservationIgnored private var board: SimulatedBoard?
    @ObservationIgnored private var work: Task<Void, Never>?

    init(simulating plan: SpeedPlan, on board: SimulatedBoard?, check: RunningCheck? = nil) {
        (self.plan, self.board, self.check) = (plan, board, check)
        showSpeed()
    }

    func simulateStart(after ending: SpeedPlan.Ending, at date: Date = .now) {
        work?.cancel()
        check = nil
        plan?.start(after: ending, at: date)
        showSpeed()
    }

    private func showSpeed() {
        guard let speed = plan?.running else {
            return
        }
        board?.update { state in
            state.clocks[.arm] = speed * 1_000_000 + 27_136
            state.clockLimits.arm = speed * 1_000_000
        }
    }
    #endif

    private func restart() {
        #if DEBUG
        simulateStart(after: .restart)
        #endif
    }

    func startCheck() {
        #if DEBUG
        guard let speed = plan?.running, check == nil else {
            return
        }
        plan?.beginCheck()
        let highest = 66 + Double(speed - SpeedPlan.standard) / 60
        check = RunningCheck(speed: speed, minutes: minutes, minutesLeft: minutes)
        work = Task {
            for left in stride(from: minutes, to: 0, by: -1) {
                check?.minutesLeft = left
                check?.highestTemperature = highest - Double(left) / 4
                guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
            }
            // This pretended board calculates wrongly at 2.8 GHz.
            finish(speed == 2800 ? .wrongResult : .passed, highest: highest)
        }
        #endif
    }

    func stopCheck() {
        #if DEBUG
        work?.cancel()
        finish(.stopped, highest: check?.highestTemperature)
        #endif
    }

    private func finish(_ outcome: SpeedPlan.Check.Outcome, highest: Double?) {
        guard let check else {
            return
        }
        self.check = nil
        // A check of the standard speed that was stopped takes nothing away from the one before.
        if outcome == .stopped, plan?.trial == nil { return }
        plan?.finish(.init(speed: check.speed, minutes: check.minutes, date: .now, outcome: outcome, highestTemperature: highest, work: Double(check.speed) * 0.98))
    }
}
