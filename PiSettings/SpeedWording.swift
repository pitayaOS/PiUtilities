// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit

/// What the card at the top of the page says.
enum SpeedStatus: Hashable {
    case reading
    case standard, faster(Int), slower(Int), notAsked(Int), below(Int), unknown(isDriverMissing: Bool)
    /// The firmware does not answer: the line below says why.
    case incomplete
    case trying(Int, then: Int), passed(SpeedPlan.Check, then: Int), failed(SpeedPlan.Check, then: Int)
    case kept(SpeedPlan.Check?, Int)
    /// Another speed is set for the next start.
    case until(Int, then: Int)
    case notice(SpeedPlan.Notice, now: Int, then: Int)

    init(_ shown: ShownReading, alerts: Set<BoardAlert>, plan: SpeedPlan?, isChecking: Bool = false) {
        self = plan.flatMap { Self.of($0, shown, isChecking: isChecking) } ?? Self.of(shown, alerts)
    }

    /// `nil` if the plan has nothing to say, and the board itself does.
    private static func of(_ plan: SpeedPlan, _ shown: ShownReading, isChecking: Bool) -> SpeedStatus? {
        if let notice = plan.notice {
            return .notice(notice, now: plan.running, then: plan.next)
        }
        let check = isChecking ? nil : plan.checks[plan.running]
        if let trial = plan.trial {
            guard let check else {
                return .trying(trial, then: plan.next)
            }
            return check.outcome == .passed ? .passed(check, then: plan.next) : .failed(check, then: plan.next)
        }
        if let limit = shown.clockLimits.arm, !plan.runs(at: limit) {
            return nil
        }
        if let check, check.outcome != .passed, check.outcome != .stopped {
            return .failed(check, then: plan.next)
        }
        if plan.needsRestart {
            return .until(plan.running, then: plan.next)
        }
        return plan.kept.map { .kept(plan.checks[$0], $0) }
    }

    private static func of(_ shown: ShownReading, _ alerts: Set<BoardAlert>) -> SpeedStatus {
        let standard = SpeedPlan.standard * 1_000_000, limits = shown.clockLimits
        if !shown.asked.contains(.processor) {
            return .reading
        }
        if let limit = limits.arm, abs(limit - standard) > 1_000_000 {
            return limit > standard ? .faster(limit) : .slower(limit)
        }
        guard let now = shown.armClock, shown.firmwareError == nil else {
            return .incomplete
        }
        let isSlow = now < standard / 20 * 19 && alerts.isEmpty
        if isSlow, limits.isFullSpeedWanted == false {
            return .notAsked(now)
        }
        // The driver says at once what it wants, and the highest speed only when the firmware has answered.
        if limits.arm == nil {
            return .unknown(isDriverMissing: limits.isFullSpeedWanted == nil)
        }
        return isSlow ? .below(now) : .standard
    }

    /// Whether the board is seen to do what the plan says. Only then there is a green check mark.
    static func isSeen(_ shown: ShownReading, alerts: Set<BoardAlert>, plan: SpeedPlan?) -> Bool {
        guard let plan else {
            return true                         // the status comes from the board itself
        }
        guard alerts.isEmpty, shown.firmwareError == nil, let now = shown.armClock, now >= plan.running * 950_000 else {
            return false
        }
        return shown.clockLimits.arm.map(plan.runs) ?? true
    }
}

extension SpeedPlan {
    /// Whether this highest speed of the firmware's, in hertz, is the one of this plan.
    func runs(at limit: Int) -> Bool { abs(limit - running * 1_000_000) <= 1_000_000 }
}

extension Wording {
    /// Of a speed that can be chosen, in megahertz: "2.6 GHz".
    static func speed(_ megahertz: Int) -> String { frequency(megahertz * 1_000_000) }

    /// The firmware's highest speed, as exact as it was set: 2.44 GHz is not 2.4.
    static func limit(_ hertz: Int?) -> String {
        guard let hertz else {
            return notAvailable
        }
        return Measurement(value: Double(hertz) / 1e9, unit: UnitFrequency.gigahertz)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1...3))))
    }

    static func choice(_ megahertz: Int) -> String {
        megahertz == SpeedPlan.standard ? String(localized: "Standard (\(speed(megahertz)))") : speed(megahertz)
    }

    static func day(_ date: Date) -> String { date.formatted(.dateTime.day().month(.wide)) }

    static func minutes(_ count: Int) -> String { count == 60 ? String(localized: "1 Hour") : String(localized: "\(count) Minutes") }

    static func title(_ status: SpeedStatus) -> String {
        switch status {
        case .reading: String(localized: "Reading…")
        case .standard: String(localized: "Standard Speed")
        case .faster: String(localized: "Faster Than Standard")
        case .slower: String(localized: "Slower Than Standard")
        case .notAsked, .below: String(localized: "Slower Than Possible")
        case .unknown: String(localized: "Highest Speed Not Known")
        case .incomplete: String(localized: "Not Clear")
        case .trying(let speed, _): String(localized: "Trying \(Self.speed(speed))")
        case .passed(let check, _): String(localized: "No Problems Found in \(minutes(check.minutes)) at \(speed(check.speed))")
        case .failed(let check, _): title(check)
        case .kept(_, let speed): String(localized: "Overclocked to \(Self.speed(speed))")
        case .until(let now, _), .notice(.switchedOff, let now, _): String(localized: "Running at \(speed(now))")
        case .notice(_, let now, _): String(localized: "Back at \(speed(now))")
        }
    }

    private static func title(_ check: SpeedPlan.Check) -> String {
        switch check.outcome {
        case .passed: ""
        case .wrongResult: String(localized: "The Check Found a Mistake")
        case .tooHot: String(localized: "Too Hot for \(speed(check.speed))")
        case .lowVoltage: String(localized: "Too Little Voltage for \(speed(check.speed))")
        case .tooSlow: String(localized: "\(speed(check.speed)) Wasn't Reached")
        case .stopped: String(localized: "Check Stopped")
        case .unreadable: String(localized: "Check Ended")
        }
    }

    static func text(_ status: SpeedStatus) -> String? {
        let normal = speed(SpeedPlan.standard)
        switch status {
        case .reading, .standard, .incomplete: return nil
        case .faster(let limit), .slower(let limit): return String(localized: "The highest speed is \(Self.limit(limit)). It was set by hand in config.txt, and pitayaOS Settings doesn't change that.")
        case .notAsked(let now): return String(localized: "macOS isn't asking for the full speed on this Raspberry Pi, so the processor runs at \(frequency(now)). Nothing is broken.")
        case .below(let now): return String(localized: "The processor runs at \(frequency(now)) at the moment. The reason isn't known.")
        case .unknown(let isDriverMissing): return isDriverMissing ? String(localized: "It can't be read, because the driver \(SystemBoard.clocksDriver) is missing.") : String(localized: "The firmware hasn't told it yet.")
        case .trying(_, let next), .until(_, let next): return String(localized: "Until the next restart. Then your Raspberry Pi runs at \(speed(next)) again.")
        case .passed(_, let next): return String(localized: "It can still fail later. If you don't choose, your Raspberry Pi runs at \(speed(next)) again after the next restart.")
        case .failed(let check, _): return text(check)
        case .kept(let check, _): return check.map { String(localized: "Checked for \(minutes($0.minutes).lowercased()) on \(day($0.date)).") }
        case .notice(.switchedOff(let kept), _, _): return String(localized: "Your Raspberry Pi was switched off. It uses \(speed(kept)) again after a restart.")
        case .notice(.trialStopped(let tried, let cameUp), let now, let next):
            let text = cameUp ? String(localized: "Your Raspberry Pi stopped while it was trying \(speed(tried)). That speed is probably too high. If something looks damaged, run First Aid in Disk Utility.")
                : String(localized: "Your Raspberry Pi didn't start at \(speed(tried)), or it was unplugged.")
            return next == now ? text : text + " " + String(localized: "It uses \(speed(next)) again after a restart.")
        case .notice(.keptStopped(let kept, let isSecond), _, _):
            return isSecond ? String(localized: "This was the second time that your Raspberry Pi stopped at \(speed(kept)), so that speed is probably too high. It stays at \(normal).")
                : String(localized: "Your Raspberry Pi stopped unexpectedly while it ran at \(speed(kept)). A power cut looks the same.")
        }
    }

    private static func text(_ check: SpeedPlan.Check) -> String {
        switch check.outcome {
        case .passed: ""
        case .wrongResult where check.speed == SpeedPlan.standard:
            String(localized: "The processor calculated wrongly at standard speed. Something else is wrong, so don't choose a higher speed.")
        case .wrongResult: String(localized: "The processor calculated wrongly at \(speed(check.speed)). Restart soon, because files can be damaged.")
        case .tooHot: String(localized: "The processor reached \(temperature(check.highestTemperature)), where it slows down by itself. Better cooling helps, a higher speed doesn't.")
        case .lowVoltage: String(localized: "The power supply didn't deliver enough, so the processor slowed down.")
        case .tooSlow: String(localized: "The processor ran slower, and the reason isn't known.")
        case .stopped: String(localized: "Without a finished check, \(speed(check.speed)) can't be kept.")
        case .unreadable: String(localized: "The temperature or the voltage couldn't be read.")
        }
    }

    static func text(_ obstacle: SpeedController.Obstacle) -> String {
        switch obstacle {
        case .setByHand: String(localized: "The speed was set by hand in config.txt. pitayaOS Settings doesn't change that.")
        case .reading: String(localized: "Reading…")
        case .notAsked: String(localized: "macOS isn't asking for the full speed on this Raspberry Pi, so a higher speed would change nothing.")
        case .lowVoltage: String(localized: "The voltage was too low since the last start. A higher speed needs more power.")
        case .failed(.wrongResult, let speed): String(localized: "The last check found a mistake at \(Self.speed(speed)).")
        case .failed(_, let speed): String(localized: "The processor didn't reach \(Self.speed(speed)) in the last check.")
        case .notChecked: String(localized: "Check the standard speed first.")
        case .warm(let temperature, let speed): String(localized: "The processor reached \(Self.temperature(temperature)) at \(Self.speed(speed)). It needs better cooling first.")
        }
    }

    static func title(_ question: SpeedController.Question) -> String {
        switch question {
        case .trial(let speed): String(localized: "Try \(Self.speed(speed))?")
        case .keep(let speed): String(localized: "Keep \(Self.speed(speed))?")
        case .restart: String(localized: "Restart now?")
        }
    }

    static func button(_ question: SpeedController.Question) -> String {
        switch question {
        case .trial: String(localized: "Restart and Try")
        case .keep(let speed): String(localized: "Keep \(Self.speed(speed))")
        case .restart: String(localized: "Restart")
        }
    }

    /// The warnings. Neither says "stable" or "safe": no check can show that.
    static func text(_ question: SpeedController.Question, plan: SpeedPlan, supply: Int?) -> String {
        let normal = speed(SpeedPlan.standard)
        switch question {
        case .trial(let speed):
            var lines = [String(localized: "Your Raspberry Pi restarts and runs at this speed until the next restart. Not every board can do it. If yours can't, macOS may freeze or not start, and files may be damaged, even without a crash. Back up first, and save your work."),
                         String(localized: "If it freezes, or the screen stays black for five minutes, unplug it for ten seconds. It then starts at \(normal). Take a picture of this: you can't read it here when the screen is black.")]
            if let date = plan.failures[speed] {
                lines.append(String(localized: "This speed didn't work on \(day(date))."))
            }
            if let supply, supply > 0, supply < 5000 {
                lines.append(String(localized: "Your power supply gives \(Self.supply(supply)). A higher speed may need more."))
            }
            return lines.joined(separator: "\n\n")
        case .keep(let speed):
            return [String(localized: "Your Raspberry Pi then uses this speed after each restart. The check found no problems, but they can still come later."),
                    String(localized: "Unplugging it for ten seconds brings back \(normal). After it was unplugged or switched off, it needs one restart to use \(Self.speed(speed)) again.")].joined(separator: "\n\n")
        case .restart:
            return String(localized: "Your Raspberry Pi then runs at \(speed(plan.next)). Save your work first.")
        }
    }

    static let wayBack: [String] = [
        String(localized: "Unplug the power, wait ten seconds, and plug it in again. It then starts at \(speed(SpeedPlan.standard)), whatever you have chosen here."),
        String(localized: "If it still doesn't start, a file may be damaged. Connect the drive that it starts from to another computer. On its partition FIRMWARE, put config-before-speed.txt in the place of config.txt."),
        String(localized: "A Mac doesn't show that partition by itself. Open Terminal, type diskutil list, and look for FIRMWARE. Then type sudo diskutil mount and the name at the end of that line, such as disk4s1."),
        String(localized: "If that doesn't help either, you need your backup."),
    ]
}
