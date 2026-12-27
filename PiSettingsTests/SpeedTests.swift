// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit
import Testing

struct SpeedTests {
    private func shown(_ change: (inout BoardReading) -> Void = { _ in }) -> ShownReading {
        var reading = Board(source: SimulatedBoard()).reading(.full)
        change(&reading)
        let shown = ShownReading()
        shown.show(reading)
        return shown
    }

    private func status(alerts: Set<BoardAlert> = [], _ change: (inout BoardReading) -> Void = { _ in }) -> SpeedStatus {
        SpeedStatus(shown(change), alerts: alerts, plan: nil)
    }

    @Test func whatTheBoardDoes() {
        #expect(status() == .standard)
        #expect(SpeedStatus(ShownReading(), alerts: [], plan: nil) == .reading)
        #expect(status { $0.clockLimits.arm = 2_800_000_000 } == .faster(2_800_000_000))
        #expect(status { $0.clockLimits.arm = 1_800_000_000 } == .slower(1_800_000_000))
        #expect(status { $0.clockLimits.arm = nil } == .unknown(isDriverMissing: false))
        #expect(status { $0.clockLimits = ClockLimits() } == .unknown(isDriverMissing: true))
        #expect(status { $0.clocks[.arm] = 1_500_019_456; $0.clockLimits = ClockLimits(isFullSpeedWanted: false) } == .notAsked(1_500_000_000))
        #expect(Wording.text(.faster(2_440_000_000))?.contains(Wording.speed(2400)) == false && Wording.limit(2_400_000_000) == Wording.speed(2400))
        #expect(status { $0.clocks[.arm] = 1_500_019_456 } == .below(1_500_000_000))
        #expect(status { $0.clocks[.arm] = 1_500_019_456; $0.clockLimits.isFullSpeedWanted = false } == .notAsked(1_500_000_000))
        // The alert says why.
        #expect(status(alerts: [.heat]) { $0.clocks[.arm] = 1_500_019_456 } == .standard)
        // No green check mark without an answer.
        #expect(status { $0.clocks = [:]; $0.firmwareError = .timeout } == .incomplete)
        #expect(status { $0.clocks = [:]; $0.clockLimits = ClockLimits(); $0.firmwareError = .driverMissing("x") } == .incomplete)
    }

    /// As on every real board: only the simulated one has a plan.
    @Test func withoutAPlanNothingCanBeChosen() {
        let speed = SpeedController()
        speed.choose(2600)
        speed.confirm(.trial(2600))
        speed.startCheck()
        #expect(!speed.isAvailable && speed.choices(shown()).isEmpty && speed.obstacle(shown()) == nil && speed.check == nil && speed.plan == nil)
    }

    @Test func whatStandsInTheWay() {
        let checked = SpeedController(simulating: SpeedStates.plan { _ in }, on: nil)
        #expect(checked.obstacle(shown()) == nil && checked.choices(shown()) == [2400, 2600])
        #expect(SpeedController(simulating: SpeedPlan(), on: nil).obstacle(shown()) == .notChecked)
        #expect(SpeedController(simulating: SpeedStates.plan { $0.finish(SpeedStates.check(2400, .wrongResult)) }, on: nil).obstacle(shown()) == .failed(.wrongResult, speed: 2400))
        #expect(SpeedController(simulating: SpeedStates.plan { $0.finish(SpeedStates.check(2400, highest: 78)) }, on: nil).obstacle(shown()) == .warm(78, speed: 2400))
        #expect(checked.obstacle(shown { $0.throttling = [.undervoltageOccurred] }) == .lowVoltage)
        #expect(checked.obstacle(shown { $0.clockLimits.arm = 2_700_000_000 }) == .setByHand)
        #expect(checked.obstacle(shown { $0.clockLimits.isFullSpeedWanted = false }) == .notAsked)
        // Before the first answer nothing is wrong yet, and only the standard speed can be chosen.
        #expect(checked.obstacle(ShownReading()) == .reading && checked.choices(ShownReading()) == [2400])
        #expect(checked.obstacle(shown { $0.clockLimits = ClockLimits() }) == .notAsked && checked.choices(shown { $0.clockLimits = ClockLimits() }) == [2400])
        for (outcome, obstacle) in [(SpeedPlan.Check.Outcome.tooHot, SpeedController.Obstacle.warm(82, speed: 2400)), (.lowVoltage, .lowVoltage), (.tooSlow, .failed(.tooSlow, speed: 2400)), (.unreadable, .notChecked)] {
            let plan = SpeedStates.plan { $0.finish(SpeedStates.check(2400, outcome, highest: 82)) }
            #expect(SpeedController(simulating: plan, on: nil).obstacle(shown()) == obstacle)
            // Whoever has waited for it is told what came out.
            guard case .failed(let check, _) = SpeedStatus(shown(), alerts: [], plan: plan) else { Issue.record("\(outcome)"); continue }
            #expect(check.outcome == outcome)
        }
        // The kept speed counts also while the board does not run at it.
        let warm = SpeedStates.plan { SpeedStates.trying(2600, &$0); $0.finish(SpeedStates.check(2600, highest: 78)); $0.keep(); $0.start(after: .shutdown, at: SpeedStates.day) }
        #expect(SpeedController(simulating: warm, on: nil).obstacle(shown()) == .warm(78, speed: 2600))
        // Whoever has a higher speed gets back, whatever stands in the way of another.
        let kept = SpeedController(simulating: SpeedStates.plan { SpeedStates.keep(2600, &$0) }, on: nil)
        #expect(kept.choices(shown { $0.throttling = [.undervoltageOccurred] }) == [2400, 2600])
        #expect(kept.choices(shown { $0.clockLimits.arm = 2_600_000_000 }) == [2400, 2600, 2800])
    }

    private func at(_ megahertz: Int, _ change: (inout BoardReading) -> Void = { _ in }) -> ShownReading {
        shown { ($0.clocks[.arm], $0.clockLimits.arm) = (megahertz * 1_000_000, megahertz * 1_000_000); change(&$0) }
    }

    /// A check mark only for what is seen, and never beside a failed check.
    @Test func noGreenCheckMarkBesideAProblem() {
        let kept = SpeedStates.plan { SpeedStates.keep(2600, &$0) }
        #expect(SpeedStatus(at(2600), alerts: [], plan: kept) == .kept(SpeedStates.check(2600), 2600) && SpeedStatus.isSeen(at(2600), alerts: [], plan: kept))
        #expect(!SpeedStatus.isSeen(at(2600), alerts: [.heat], plan: kept))
        #expect(!SpeedStatus.isSeen(at(2600) { $0.clocks[.arm] = 1_500_000_000 }, alerts: [], plan: kept))
        #expect(!SpeedStatus.isSeen(at(2600) { $0.clocks = [:]; $0.firmwareError = .timeout }, alerts: [], plan: kept))
        #expect(SpeedStatus(at(3000), alerts: [], plan: kept) == .faster(3_000_000_000) && !SpeedStatus.isSeen(at(3000), alerts: [], plan: kept))
        for outcome in [SpeedPlan.Check.Outcome.wrongResult, .tooHot, .lowVoltage, .tooSlow, .unreadable] {
            var plan = kept
            plan.finish(SpeedStates.check(2600, outcome))
            guard case .failed = SpeedStatus(at(2600), alerts: [], plan: plan) else { Issue.record("\(outcome)"); continue }
        }
    }

    /// The speed that runs until the restart is our own, and nobody has set it by hand.
    @Test func backToStandard() {
        let plan = SpeedStates.plan { SpeedStates.keep(2600, &$0); $0.chooseStandard() }
        let status = SpeedStatus(at(2600), alerts: [], plan: plan)
        #expect(status == .until(2600, then: 2400) && Wording.text(status)?.contains("config.txt") == false)
    }

    /// After every way of starting there is something to press, or nothing to decide.
    @Test func noDeadEnd() {
        let endings: [SpeedPlan.Ending] = [.restart, .shutdown, .lost(cameUp: true), .lost(cameUp: false)]
        var plans = [SpeedStates.plan { SpeedStates.keep(2600, &$0) }, SpeedStates.plan { SpeedStates.keep(2600, &$0); SpeedStates.keep(2800, &$0) }, SpeedStates.plan { SpeedStates.trying(2600, &$0) }]
        for _ in 0..<4 {
            plans = Array(Set(plans.flatMap { plan in endings.map { var next = plan; next.start(after: $0, at: SpeedStates.day); return next } }))
            for plan in plans {
                #expect(!plan.needsDecision || plan.notice == .keptStopped(plan.kept ?? 0, isSecond: false))
                var answered = plan
                answered.chooseStandard()
                #expect(!answered.needsDecision && answered.notice == nil && answered.next == 2400 && answered.choices.count > 1)
            }
        }
    }

    @Test func fromTheChoiceToTheTrial() {
        let board = SimulatedBoard()
        let speed = SpeedController(simulating: SpeedStates.plan { _ in }, on: board)
        speed.choose(2600)
        // Nothing before the person has read the warning.
        #expect(speed.question == .trial(2600) && speed.plan?.running == 2400)
        speed.confirm(.trial(2600))
        #expect(speed.question == nil && speed.plan?.trial == 2600 && board.clockLimits().arm == 2_600_000_000)
        speed.confirm(.keep(2600))
        #expect(speed.plan?.kept == nil)
        speed.confirm(.restart)
        #expect(speed.plan?.running == 2400 && board.clockLimits().arm == 2_400_000_000)
        speed.choose(2400)
        #expect(speed.question == nil)
    }

    @Test func aCheckThatIsStopped() {
        let speed = SpeedController(simulating: SpeedStates.plan { _ in }, on: nil)
        speed.startCheck()
        #expect(speed.check?.speed == 2400)
        speed.stopCheck()
        #expect(speed.check == nil && speed.plan?.checks[2400]?.outcome == .passed, "the one before still counts")
        let trying = SpeedController(simulating: SpeedStates.plan { SpeedStates.trying(2600, &$0) }, on: nil)
        trying.startCheck()
        trying.stopCheck()
        #expect(trying.plan?.trialCheck?.outcome == .stopped && trying.plan?.canKeep == false)
        trying.startCheck()
        #expect(SpeedStatus(shown(), alerts: [], plan: trying.plan, isChecking: true) == .trying(2600, then: 2400) && trying.plan?.trialCheck == nil)
        trying.stopCheck()
    }

    /// What has to be in the warning before the first restart, and what no text may promise.
    @Test func warnings() {
        let text = Wording.text(.trial(2600), plan: SpeedPlan(), supply: 5000)
        for words in ["freeze", "not start", "files may be damaged", "Back up", "unplug", "Take a picture"] { #expect(text.contains(words)) }
        #expect(!text.contains("power supply") && Wording.text(.trial(2600), plan: SpeedPlan(), supply: 3000).contains("3"))
        #expect(!text.contains("didn't work"))
        let failed = SpeedStates.plan { SpeedStates.trying(2600, &$0); $0.start(after: .lost(cameUp: true), at: SpeedStates.day) }
        #expect(Wording.text(.trial(2600), plan: failed, supply: nil).contains("didn't work on"))
        var all = Wording.wayBack + [text, Wording.text(.keep(2600), plan: SpeedPlan(), supply: nil), Wording.text(.restart, plan: SpeedPlan(), supply: nil)]
        for (_, speed) in SpeedStates.all(on: SimulatedBoard()) {
            let status = SpeedStatus(shown(), alerts: [], plan: speed.plan)
            all += [Wording.title(status), Wording.text(status) ?? ""]
        }
        for text in all { #expect(!text.localizedCaseInsensitiveContains("stable") && !text.localizedCaseInsensitiveContains("safe")) }
    }

    /// Where the speed goes when nobody does anything is said as it is.
    @Test func whatComesNext() throws {
        let higher = SpeedStates.plan { SpeedStates.keep(2600, &$0); SpeedStates.trying(2800, &$0) }
        #expect(try #require(Wording.text(SpeedStatus(shown(), alerts: [], plan: higher))).contains(Wording.speed(2600)))
        #expect(Wording.text(.restart, plan: higher, supply: nil).contains(Wording.speed(2600)))
        var failed = higher
        failed.start(after: .lost(cameUp: true), at: SpeedStates.day)
        #expect(try #require(Wording.text(SpeedStatus(shown(), alerts: [], plan: failed))).contains("uses \(Wording.speed(2600)) again"))
    }

    @Test func megahertzForTheGraphics() {
        #expect(shown { $0.clocks[.v3d] = 1_150_012_416 }.graphicsClock == 1_150_000_000)
        #expect(Wording.graphics(1_150_000_000).filter(\.isNumber) == "1150" && Wording.graphics(nil) == Wording.notAvailable)
    }
}
