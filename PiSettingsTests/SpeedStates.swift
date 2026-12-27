// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit

/// Each state of the page for the speed, reached as a person would reach it.
enum SpeedStates {
    static let day = Date(timeIntervalSince1970: 1_798_106_400)     // 24 December 2026

    static func check(_ speed: Int, _ outcome: SpeedPlan.Check.Outcome = .passed, highest: Double? = nil, minutes: Int = 15) -> SpeedPlan.Check {
        .init(speed: speed, minutes: minutes, date: day, outcome: outcome, highestTemperature: highest ?? 66 + Double(speed - 2400) / 60, work: speed == 2400 ? 100 : 108)
    }

    static func plan(_ steps: (inout SpeedPlan) -> Void) -> SpeedPlan {
        var plan = SpeedPlan()
        plan.finish(check(2400))
        steps(&plan)
        return plan
    }

    static func trying(_ speed: Int, _ plan: inout SpeedPlan) {
        plan.prepareTrial(of: speed)
        plan.start(after: .restart, at: day)
    }

    static func keep(_ speed: Int, _ plan: inout SpeedPlan) {
        trying(speed, &plan)
        plan.finish(check(speed))
        plan.keep()
    }

    static func all(on board: SimulatedBoard) -> [(String, SpeedController)] {
        func state(_ name: String, check: SpeedController.RunningCheck? = nil, _ steps: (inout SpeedPlan) -> Void) -> (String, SpeedController) {
            (name, SpeedController(simulating: plan(steps), on: nil, check: check))
        }
        return [
            ("not-checked", SpeedController(simulating: SpeedPlan(), on: nil)),
            state("choice") { _ in },
            state("checking", check: .init(speed: 2400, minutes: 15, minutesLeft: 9, highestTemperature: 58)) { _ in },
            state("trying") { trying(2600, &$0) },
            state("passed") { trying(2600, &$0); $0.finish(check(2600)) },
            state("mistake") { trying(2600, &$0); $0.finish(check(2600, .wrongResult)) },
            state("too-hot") { trying(2600, &$0); $0.finish(check(2600, .tooHot, highest: 80)) },
            state("kept") { keep(2600, &$0) },
            state("switched-off") { keep(2600, &$0); $0.start(after: .shutdown, at: day) },
            state("trial-failed") { keep(2600, &$0); trying(2800, &$0); $0.start(after: .lost(cameUp: true), at: day) },
            state("stopped") { keep(2600, &$0); $0.start(after: .lost(cameUp: true), at: day) },
            state("back-to-standard") { keep(2600, &$0); $0.chooseStandard() },
        ]
    }
}
