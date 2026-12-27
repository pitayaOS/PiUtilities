// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import PiKit

/// What the user chose for the fan. The driver keeps no curve for an app that has ended, so this sets it at every start, and again if the driver was away.
@Observable
final class FanController {
    enum Choice: String, CaseIterable {
        case automatic, quieter, cooler, fullSpeed

        /// Automatic is the driver's own, and Quieter the lowest that it allows, so neither stands here.
        var curve: FanCurve? {
            switch self {
            case .automatic, .quieter: nil
            case .cooler: FanCurve([.init(from: 0, speed: 102), .init(from: 45_000, speed: 153), .init(from: 52_000, speed: 204), .init(from: 60_000, speed: 255)])
            case .fullSpeed: FanCurve([.init(from: 0, speed: 255)])
            }
        }
    }

    /// Why the fan does not do what was chosen.
    enum Problem: Hashable {
        case notPermitted, anotherApp, stalled
        case failed(BoardError)
    }

    /// What a person chose. It is kept, also while the driver has no use for it.
    private var chosen: Choice
    /// What is in force of it: a driver that doesn't let the fan be quieter does what it does by itself.
    var choice: Choice { choices.contains(chosen) ? chosen : .automatic }
    var choices: [Choice] { Choice.allCases.filter { $0 != .quieter || state?.allowsQuieter ?? (chosen == .quieter) } }
    /// `nil` before the first answer, and without one.
    private(set) var state: FanControlState?
    private(set) var error: BoardError?
    /// The fan stood still with the chosen curve. The driver forgets that when it starts anew, so it is kept here until a person chooses again.
    private(set) var hasStalled: Bool

    /// False without the driver, and with a version of it that has no calls for the fan's curve. Then there is nothing to choose.
    var isAvailable: Bool {
        switch error {
        case nil: state != nil
        case .driverMissing, .unsupported, .notRaspberryPi: false
        case .notPermitted, .timeout, .failed: true
        }
    }

    var problem: Problem? {
        switch (error, state?.holder) {
        case (.notPermitted, _): .notPermitted
        case (let error?, _): isAvailable ? .failed(error) : nil
        case (nil, .anotherApp): .anotherApp
        case (nil, _) where hasStalled && choice != .automatic: .stalled
        default: nil
        }
    }

    @ObservationIgnored private let board: Board
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "FanCurve"
    private static let stalledKey = "FanCurveStalled"
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private(set) var isWorking = false
    @ObservationIgnored private var needsWork = false
    /// A person chose something, so it is set whatever the state is.
    @ObservationIgnored private var isChosenAnew = false
    /// A curve of this app's may be in force. Then `automatic` has to be made true first.
    @ObservationIgnored private var mayHold = false

    init(board: Board, defaults: UserDefaults = .standard) {
        self.board = board
        self.defaults = defaults
        chosen = defaults.string(forKey: Self.key).flatMap(Choice.init) ?? .automatic
        hasStalled = defaults.bool(forKey: Self.stalledKey)
    }

    func choose(_ choice: Choice) {
        chosen = choice
        defaults.set(choice.rawValue, forKey: Self.key)
        tryAgain()
    }

    func tryAgain() {
        setStalled(false)
        isChosenAnew = true
        work()
    }

    func beginViewing() {
        viewers += 1
        work()
    }

    func endViewing() {
        viewers = max(0, viewers - 1)
    }

    /// Called every few seconds. Nobody is asked while the driver does as it likes and nobody looks.
    func update() {
        if choice != .automatic || viewers > 0 || mayHold {
            work()
        }
    }

    private func work() {
        needsWork = true
        guard !isWorking else {
            return
        }
        isWorking = true
        Task {
            while needsWork {
                needsWork = false
                await step()
            }
            isWorking = false
        }
    }

    private func step() async {
        let (board, wanted, isQuieter, isAnew, hasStalled) = (board, chosen.curve, chosen == .quieter, isChosenAnew, hasStalled)
        isChosenAnew = false
        let (state, error) = await Task.detached(priority: .utility) { () -> (FanControlState?, BoardError?) in
            do throws(BoardError) {
                var curve = wanted
                if isQuieter {
                    let state = try board.fanControl()
                    curve = state.allowsQuieter ? state.lowest : nil
                }
                if !isAnew {
                    let state = try board.fanControl()
                    // Another app's curve, and one that the fan did not turn with, are for a person to decide.
                    let isDue = curve == nil ? state.holder == .thisApp : !hasStalled && (state.holder == .nobody || state.holder == .thisApp && state.set != curve)
                    guard isDue else {
                        return (state, nil)
                    }
                }
                try board.setFanCurve(curve)
                return (try board.fanControl(), nil)
            } catch {
                // A refused curve can leave an earlier one in force, so the driver is asked and nothing is assumed.
                return (try? board.fanControl(), error)
            }
        }.value
        if self.state != state { self.state = state }
        if self.error != error { self.error = error }
        // Not if a person has chosen something meanwhile: this answer is older.
        if state?.holder == .stalled, choice != .automatic, !isChosenAnew {
            setStalled(true)
        }
        if let state {
            mayHold = state.holder == .thisApp
        } else {
            mayHold = isAvailable && (mayHold || wanted != nil || isQuieter)
        }
    }

    private func setStalled(_ value: Bool) {
        if hasStalled != value {
            hasStalled = value
            defaults.set(value, forKey: Self.stalledKey)
        }
    }
}
