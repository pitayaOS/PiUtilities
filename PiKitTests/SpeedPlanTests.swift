// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit
import Testing

struct SpeedPlanTests {
    private let day = Date(timeIntervalSince1970: 1_798_106_400)

    private func check(_ speed: Int, _ outcome: SpeedPlan.Check.Outcome = .passed, work: Double? = nil) -> SpeedPlan.Check {
        .init(speed: speed, minutes: 15, date: day, outcome: outcome, work: work)
    }

    private func trying(_ speed: Int, from start: SpeedPlan = SpeedPlan()) -> SpeedPlan {
        var plan = start
        let isPrepared = plan.prepareTrial(of: speed)
        #expect(isPrepared)
        plan.start(after: .restart, at: day)
        return plan
    }

    private func keeping(_ speed: Int, from start: SpeedPlan = SpeedPlan()) -> SpeedPlan {
        var plan = trying(speed, from: start)
        plan.finish(check(speed))
        let isKept = plan.keep()
        #expect(isKept)
        return plan
    }

    private func keeps(_ plan: SpeedPlan) -> Bool {
        var plan = plan
        return plan.keep() || plan.kept != nil
    }

    private func canTry(_ speed: Int, _ plan: SpeedPlan) -> Bool {
        var plan = plan
        return plan.prepareTrial(of: speed)
    }

    @Test func atFirst() {
        let plan = SpeedPlan()
        #expect(plan.running == 2400 && plan.next == 2400 && plan.choices == [2400, 2600] && !plan.needsRestart && plan.notice == nil)
    }

    /// A person who does nothing gets the old speed back.
    @Test func aTrialIsForOneStart() {
        var plan = trying(2600)
        #expect(plan.running == 2600 && plan.trial == 2600 && plan.next == 2400 && !plan.needsRestart)
        plan.start(after: .restart, at: day)
        #expect(plan.running == 2400 && plan.trial == nil && plan.kept == nil && plan.notice == nil && plan.failures.isEmpty)
    }

    @Test func keptOnlyAfterACheckOfThisTrial() {
        var plan = trying(2600)
        #expect(!plan.canKeep && !keeps(plan))
        for outcome in [SpeedPlan.Check.Outcome.wrongResult, .tooHot, .lowVoltage, .tooSlow, .stopped, .unreadable] {
            var other = plan
            other.finish(check(2600, outcome))
            #expect(!keeps(other))
            #expect((other.failures[2600] != nil) == ![.stopped, .unreadable].contains(outcome))
        }
        plan.finish(check(2400))                // not of the speed that runs
        #expect(!plan.canKeep)
        plan.finish(check(2600))
        #expect(plan.canKeep)
        // Another trial needs another check.
        plan.start(after: .restart, at: day)
        #expect(!trying(2600, from: plan).canKeep)
    }

    @Test func aKeptSpeedComesBackWithEachRestart() {
        var plan = keeping(2600)
        #expect(plan.kept == 2600 && plan.trial == nil && plan.next == 2600 && !plan.needsRestart)
        for _ in 0..<3 {
            plan.start(after: .restart, at: day)
            #expect(plan.running == 2600 && plan.notice == nil)
        }
        plan.start(after: .shutdown, at: day)
        #expect(plan.running == 2400 && plan.notice == .switchedOff(kept: 2600) && plan.next == 2600 && plan.needsRestart)
        plan.start(after: .restart, at: day)
        #expect(plan.running == 2600)
    }

    /// Whatever has been done before: without an orderly restart it is the standard speed.
    @Test func afterACrashItIsAlwaysTheStandardSpeed() {
        var prepared = SpeedPlan()
        prepared.prepareTrial(of: 2600)
        for plan in [SpeedPlan(), prepared, trying(2600), keeping(2600), trying(2800, from: keeping(2600)), keeping(2800, from: keeping(2600))] {
            for ending in [SpeedPlan.Ending.shutdown, .lost(cameUp: true), .lost(cameUp: false)] {
                var plan = plan
                plan.start(after: ending, at: day)
                #expect(plan.running == 2400 && plan.trial == nil)
            }
        }
    }

    @Test func aTrialThatFails() {
        var plan = trying(2600)
        plan.start(after: .lost(cameUp: true), at: day)
        #expect(plan.notice == .trialStopped(2600, cameUp: true) && plan.failures[2600] == day && plan.next == 2400)
        plan.dismissNotice()
        #expect(plan.notice == nil && plan.choices == [2400, 2600])
        // It never came up.
        plan.prepareTrial(of: 2600)
        plan.start(after: .lost(cameUp: false), at: day)
        #expect(plan.notice == .trialStopped(2600, cameUp: false) && plan.trial == nil)
        // The restart was called off.
        plan.prepareTrial(of: 2600)
        plan.cancelTrial()
        plan.start(after: .restart, at: day)
        #expect(plan.running == 2400 && plan.trial == nil)
    }

    @Test func oneStepAfterTheOther() {
        var plan = SpeedPlan()
        #expect([2400, 2600, 2700, 2800, 3000].filter { canTry($0, plan) } == [2600])
        plan = keeping(2600)
        #expect(plan.choices == [2400, 2600, 2800] && [2400, 2600, 2700, 2800, 3000].filter { canTry($0, plan) } == [2800])
        plan = trying(2800, from: plan)
        #expect(plan.next == 2600 && !canTry(2800, plan))
        plan.start(after: .lost(cameUp: true), at: day)
        // The lower speed is still kept, and comes back with the next restart.
        #expect(plan.notice == .trialStopped(2800, cameUp: true) && plan.kept == 2600 && plan.next == 2600 && plan.choices == [2400, 2600, 2700, 2800])
        plan = keeping(2700, from: plan)
        #expect(plan.kept == 2700 && plan.choices.contains(2700))
    }

    /// The first time a person decides, the second time the speed is given up.
    @Test func aKeptSpeedThatStops() {
        var plan = keeping(2600)
        plan.start(after: .lost(cameUp: true), at: day)
        #expect(plan.notice == .keptStopped(2600, isSecond: false) && plan.kept == 2600 && plan.next == 2400)
        plan.dismissNotice()
        #expect(plan.notice != nil)
        var stays = plan
        stays.chooseStandard()
        #expect(stays.kept == nil && stays.notice == nil && !stays.needsRestart)
        // Nobody has decided: it does not come back by itself.
        var undecided = plan
        for ending in [SpeedPlan.Ending.restart, .shutdown, .lost(cameUp: true), .lost(cameUp: false), .restart] {
            undecided.start(after: ending, at: day)
            #expect(undecided.running == 2400 && undecided.kept == 2600 && undecided.notice == .keptStopped(2600, isSecond: false), "the question stays, and can be answered")
        }
        plan.useKeptAgain()
        #expect(plan.needsRestart && plan.notice == nil)
        plan.start(after: .restart, at: day + 86400)
        #expect(plan.running == 2600)
        var later = plan
        later.start(after: .lost(cameUp: true), at: day + 31 * 86400)
        #expect(later.notice == .keptStopped(2600, isSecond: false) && later.kept == 2600)
        plan.start(after: .lost(cameUp: true), at: day + 20 * 86400)
        #expect(plan.notice == .keptStopped(2600, isSecond: true) && plan.kept == nil && plan.next == 2400 && plan.failures[2600] != nil)
        plan.dismissNotice()
        #expect(plan.notice == nil)
    }

    /// Whoever restarts before looking at the page is told all the same.
    @Test func noticesStayUntilTheyAreRead() {
        var plan = trying(2600)
        plan.start(after: .lost(cameUp: true), at: day)
        plan.start(after: .restart, at: day)
        #expect(plan.notice == .trialStopped(2600, cameUp: true))
        var again = plan
        again.prepareTrial(of: 2600)
        again.start(after: .restart, at: day)
        #expect(again.notice == nil && again.trial == 2600)
        plan.dismissNotice()
        plan.start(after: .restart, at: day)
        #expect(plan.notice == nil)
        // The one about the power is only about this start.
        plan = keeping(2600)
        plan.start(after: .shutdown, at: day)
        plan.start(after: .restart, at: day)
        #expect(plan.notice == nil && plan.running == 2600)
    }

    @Test func aKeptSpeedThatFailsALaterCheck() {
        var plan = keeping(2600)
        plan.finish(check(2600, .wrongResult))
        #expect(plan.kept == nil && plan.next == 2400 && plan.needsRestart && plan.failures[2600] != nil)
        for outcome in [SpeedPlan.Check.Outcome.tooHot, .lowVoltage, .tooSlow] {
            plan = keeping(2600)
            plan.finish(check(2600, outcome))
            #expect(plan.kept == 2600 && plan.failures[2600] != nil)
        }
        plan = SpeedPlan()
        plan.finish(check(2400, .tooHot))
        #expect(plan.failures.isEmpty)
    }

    /// What does not work at 2.6 GHz does not work at 2.8 either.
    @Test func aLowerSpeedThatFailsEndsTheHigherOne() {
        let high = keeping(2800, from: keeping(2600))
        for outcome in [SpeedPlan.Check.Outcome.wrongResult, .tooHot] {
            var plan = trying(2600, from: high)
            #expect(plan.next == 2800)
            plan.finish(check(2600, outcome))
            #expect(plan.kept == nil && plan.next == 2400)
        }
        var plan = trying(2600, from: high)
        plan.start(after: .lost(cameUp: true), at: day)
        #expect(plan.kept == nil && plan.next == 2400 && plan.notice == .trialStopped(2600, cameUp: true))
    }

    @Test func aNewCheckForgetsTheOneBefore() {
        var plan = trying(2600)
        plan.finish(check(2600))
        plan.beginCheck()
        #expect(!plan.canKeep)
        plan = keeping(2600)
        plan.beginCheck()
        #expect(plan.checks[2600] != nil)
    }

    /// The restart to the kept speed never got as far as macOS.
    @Test func aKeptSpeedThatDoesNotStart() {
        var plan = keeping(2600)
        plan.start(after: .shutdown, at: day)
        plan.start(after: .lost(cameUp: false), at: day)
        #expect(plan.notice == .keptStopped(2600, isSecond: false) && plan.running == 2400)
        // A power cut at the standard speed says nothing about the higher one.
        plan = keeping(2600)
        plan.start(after: .shutdown, at: day)
        plan.start(after: .lost(cameUp: true), at: day)
        #expect(plan.notice == .switchedOff(kept: 2600) && plan.next == 2600)
    }

    @Test func gain() {
        var plan = SpeedPlan()
        let fast = check(2600, work: 107)
        #expect(plan.gain(of: fast) == nil)
        plan.finish(check(2400, work: 100))
        #expect(abs((plan.gain(of: fast) ?? 0) - 0.07) < 0.0001)
        #expect(plan.gain(of: check(2400, work: 100)) == nil && plan.gain(of: check(2600)) == nil)
    }
}
