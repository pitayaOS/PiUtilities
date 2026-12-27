// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A higher speed for the processor: what is on trial, what is kept, and what each way of starting makes of it.
///
/// This is only the logic, for the simulated board: PiKit has no way to set a real one's speed. It relies on one thing: a higher speed is used only by a
/// start that comes after an orderly restart. After a crash or without power the board runs at its standard speed.
public struct SpeedPlan: Hashable, Sendable {
    /// All speeds are in megahertz.
    public static let standard = 2400
    static let first = 2600, second = 2800
    /// Only for a board that has failed with `second`.
    static let between = 2700
    /// Above this at the present speed, a higher one would soon be slowed down by the heat.
    public static let warmest = 75.0
    static let memory: TimeInterval = 30 * 86400

    public struct Check: Hashable, Sendable {
        public enum Outcome: Hashable, Sendable {
            case passed, wrongResult, tooHot, lowVoltage, tooSlow
            /// These two say nothing about the speed.
            case stopped, unreadable

            /// The speed is too high for this board, its supply or its cooler.
            public var isFailure: Bool { [.wrongResult, .tooHot, .lowVoltage, .tooSlow].contains(self) }
        }

        public var speed: Int
        public var minutes: Int
        public var date: Date
        public var outcome: Outcome
        public var highestTemperature: Double?
        /// How much was calculated in a second, in a unit that only serves to compare.
        public var work: Double?

        public init(speed: Int, minutes: Int, date: Date, outcome: Outcome, highestTemperature: Double? = nil, work: Double? = nil) {
            (self.speed, self.minutes, self.date, self.outcome, self.highestTemperature, self.work) = (speed, minutes, date, outcome, highestTemperature, work)
        }
    }

    /// How the time before this start ended.
    public enum Ending: Hashable, Sendable {
        case restart, shutdown
        /// A crash, a reset or no power: nobody can tell them apart. `cameUp`: whether macOS had started at the speed that was due.
        case lost(cameUp: Bool)
    }

    public enum Notice: Hashable, Sendable {
        case switchedOff(kept: Int)
        case trialStopped(Int, cameUp: Bool)
        /// The second time in 30 days the speed is given up.
        case keptStopped(Int, isSecond: Bool)

        /// It is only about this start. The others stay until somebody has read them.
        var isPassing: Bool { if case .switchedOff = self { true } else { false } }
    }

    /// The speed since this start.
    public private(set) var running = standard
    public private(set) var trial: Int?
    public private(set) var kept: Int?
    public private(set) var checks: [Int: Check] = [:]
    public private(set) var failures: [Int: Date] = [:]
    public private(set) var notice: Notice?
    /// To be tried after the restart that comes now.
    private var prepared: Int?
    /// The kept speed is not used until a person has decided: the board has stopped with it.
    private var isOnHold = false
    private var stops: [Int: [Date]] = [:]

    public init() {}

    /// What an orderly restart leads to.
    public var next: Int { prepared ?? (isOnHold ? nil : kept) ?? Self.standard }

    /// The board has stopped at the kept speed, and a person has to say what becomes of it.
    public var needsDecision: Bool { isOnHold }

    /// Another speed is set than the one that runs. A trial is meant to end, and says so itself.
    public var needsRestart: Bool { trial == nil && next != running }

    /// The higher step only after the lower one has been kept.
    public var choices: [Int] {
        var speeds: Set = [Self.standard, Self.first]
        if let kept {
            speeds.formUnion([kept, Self.second])
            if failures[Self.second] != nil { speeds.insert(Self.between) }
        }
        return speeds.sorted()
    }

    /// The last check of the speed on trial, made in this trial.
    public var trialCheck: Check? { trial.flatMap { checks[$0] } }
    public var canKeep: Bool { trialCheck?.outcome == .passed }

    /// How much more was calculated than at the standard speed, such as 0.08. `nil` without both checks.
    public func gain(of check: Check) -> Double? {
        guard let work = check.work, let standard = checks[Self.standard]?.work, standard > 0, check.speed != Self.standard else {
            return nil
        }
        return work / standard - 1
    }

    /// Before the restart. False if the speed is not one to be tried.
    @discardableResult
    public mutating func prepareTrial(of speed: Int) -> Bool {
        guard trial == nil, speed > Self.standard, speed != kept, choices.contains(speed) else {
            return false
        }
        prepared = speed
        return true
    }

    /// The restart did not come.
    public mutating func cancelTrial() {
        prepared = nil
    }

    public mutating func start(after ending: Ending, at date: Date) {
        let (due, before, tried, wasPrepared, old) = (next, running, trial, prepared != nil, notice)
        (running, trial, prepared, notice) = (Self.standard, nil, nil, nil)
        switch ending {
        case .restart:
            running = due
            if wasPrepared {
                trial = due
                checks[due] = nil           // an older one says nothing about this trial
            }
        case .shutdown:
            break
        case .lost(let cameUp):
            let speed = cameUp ? before : due
            if cameUp ? tried != nil : wasPrepared {
                fail(speed, at: date)
                notice = .trialStopped(speed, cameUp: cameUp)
            } else if speed > Self.standard, speed == kept {
                let recent = (stops[speed] ?? []).filter { date.timeIntervalSince($0) < Self.memory } + [date]
                stops[speed] = recent
                notice = .keptStopped(speed, isSecond: recent.count > 1)
                isOnHold = true
                if recent.count > 1 {
                    fail(speed, at: date, isKeptToo: true)
                }
            }
        }
        guard notice == nil, trial == nil else {
            return
        }
        // Nobody may have seen the last one yet.
        if isOnHold, let kept {
            notice = .keptStopped(kept, isSecond: false)
        } else if let old, !old.isPassing {
            notice = old
        } else if ending != .restart, let kept {
            notice = .switchedOff(kept: kept)
        }
    }

    public mutating func finish(_ check: Check) {
        guard check.speed == running else {
            return
        }
        checks[check.speed] = check
        if check.outcome.isFailure, check.speed > Self.standard {
            // With wrong results nobody shall come back to it by the restart that is asked for. Heat and low voltage are for the person to decide.
            fail(check.speed, at: check.date, isKeptToo: check.outcome == .wrongResult)
        }
    }

    /// A trial is not judged by the check before this one.
    public mutating func beginCheck() {
        if trial != nil { checks[running] = nil }
    }

    /// Only after a check of this trial that found nothing.
    @discardableResult
    public mutating func keep() -> Bool {
        guard canKeep, let speed = trial else {
            return false
        }
        (kept, trial, isOnHold) = (speed, nil, false)
        failures[speed] = nil
        stops[speed] = nil
        return true
    }

    public mutating func chooseStandard() {
        (kept, prepared, notice, isOnHold) = (nil, nil, nil, false)
    }

    /// After a stop at the kept speed.
    public mutating func useKeptAgain() {
        (isOnHold, notice) = (false, nil)
    }

    public mutating func dismissNotice() {
        // A stop at the kept speed wants a decision.
        if !needsDecision { notice = nil }
    }

    /// What a speed does not do well, a higher one does not either.
    private mutating func fail(_ speed: Int, at date: Date, isKeptToo: Bool = false) {
        failures[speed] = date
        if let kept, kept > speed || kept == speed && isKeptToo {
            (self.kept, isOnHold) = (nil, false)
        }
    }
}
