// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import PiKit

/// A switch of a driver, which forgets it at a restart, so this sets it again for each start of the driver.
@Observable
final class SwitchController {
    /// Which one it is.
    struct Feature: Sendable {
        /// What it is called where the choice is kept.
        let key: String
        let driverKey: String
        let openKey: String
        let look: @Sendable (Board) throws(BoardError) -> DriverSwitch
        let set: @Sendable (Board, Bool) throws(BoardError) -> Void

        /// Whether the board's green light flashes with the disks.
        static let statusLight = Feature(key: "StatusLightFollowsDisks", driverKey: "StatusLightDriver", openKey: "StatusLightIsOpen",
                                         look: { board throws(BoardError) in try board.statusLight() }, set: { board, isOn throws(BoardError) in try board.setStatusLight(followsDisks: isOn) })
        /// Whether the Wi-Fi driver restarts the chip by itself after 2.4 GHz.
        static let wifiRestart = Feature(key: "WiFiRestart", driverKey: "WiFiRestartDriver", openKey: "WiFiRestartIsOpen",
                                         look: { board throws(BoardError) in try board.wifi().automatic }, set: { board, isOn throws(BoardError) in try board.setWiFiRestart(isOn) })
    }

    /// What was chosen, here or by somebody else, as with raspi-config: the switch is the driver's and not this app's.
    private(set) var isOn: Bool
    /// It was on here, and then something else switched it off: the driver itself, or another program.
    private(set) var wasSwitchedOff = false
    /// `nil` before the first answer, and without one.
    private(set) var state: DriverSwitch?
    private(set) var error: BoardError?

    /// Without the driver there is nothing to choose.
    var isAvailable: Bool {
        switch error {
        case nil: state != nil
        case .driverMissing, .unsupported, .notRaspberryPi: false
        case .notPermitted, .timeout, .failed: true
        }
    }

    @ObservationIgnored private let feature: Feature
    @ObservationIgnored private let board: Board
    @ObservationIgnored private let defaults: UserDefaults
    /// The start of the driver that has got the choice. It may live longer than this app, and somebody may switch it meanwhile.
    @ObservationIgnored private var knownDriver: String?
    /// A person chose something, and it is not set yet. Kept too, as the app may end before it is.
    @ObservationIgnored private var isChosenAnew: Bool
    @ObservationIgnored private(set) var isWorking = false
    @ObservationIgnored private var needsWork = false

    init(_ feature: Feature, board: Board, defaults: UserDefaults = .standard) {
        self.feature = feature
        self.board = board
        self.defaults = defaults
        isOn = defaults.bool(forKey: feature.key)
        knownDriver = defaults.string(forKey: feature.driverKey)
        isChosenAnew = defaults.bool(forKey: feature.openKey)
    }

    func choose(_ isOn: Bool) {
        keep(isOn)
        wasSwitchedOff = false
        isChosenAnew = true
        defaults.set(true, forKey: feature.openKey)
        update()
    }

    /// Called every few seconds. To look needs no connection to the driver.
    func update() {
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
        let (feature, board, wanted, isAnew, knownDriver) = (feature, board, isOn, isChosenAnew, knownDriver)
        isChosenAnew = false
        let (state, error) = await Task.detached(priority: .utility) { () -> (DriverSwitch?, BoardError?) in
            var state: DriverSwitch?
            do throws(BoardError) {
                state = try feature.look(board)
                // Somebody may have switched it on before this app came. Only a person switches it off.
                let isDue = isAnew || wanted && state?.driver != knownDriver
                if isDue, state?.isOn != wanted {
                    try feature.set(board, wanted)
                    state?.isOn = wanted
                }
                return (state, nil)
            } catch {
                return (state, error)
            }
        }.value
        if self.state != state { self.state = state }
        if self.error != error { self.error = error }
        guard let state, error == nil else {
            // Tried again at the next update.
            isChosenAnew = isChosenAnew || isAnew
            return
        }
        if self.knownDriver != state.driver {
            self.knownDriver = state.driver
            defaults.set(state.driver, forKey: feature.driverKey)
        }
        // Not if a person has chosen something meanwhile: this answer is older.
        guard !isChosenAnew else {
            return
        }
        if isAnew {
            defaults.removeObject(forKey: feature.openKey)
        }
        if state.isOn != isOn {
            keep(state.isOn)
            wasSwitchedOff = !state.isOn
        }
    }

    private func keep(_ isOn: Bool) {
        self.isOn = isOn
        defaults.set(isOn, forKey: feature.key)
    }
}
