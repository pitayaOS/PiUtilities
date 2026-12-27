// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import PiKit

/// A fault of the Wi-Fi chip's own software: after 2.4 GHz with Bluetooth on, 5 GHz may be slow until the chip is restarted. The driver knows when that may be so, and does the restart.
@Observable
final class WiFiController {
    /// The restart that somebody asked for here.
    enum Restart: Hashable {
        case running
        /// The band is `nil` if the driver does not say it.
        case back(WiFiReading.Band?)
        case notBack
        /// The network went away before the driver could begin, so it left the chip as it was.
        case leftOut
        case refused(WiFiRestartAnswer)
        case failed(BoardError)
    }

    /// The driver does it by itself.
    let automatic: SwitchController
    private(set) var reading: WiFiReading?
    private(set) var restart: Restart?
    /// Whether a notification tells when 5 GHz may be slow.
    var notifies: Bool {
        didSet { defaults.set(!notifies, forKey: Self.mutedKey) }
    }

    var isAvailable: Bool { automatic.isAvailable }

    /// The page says it for as long as it lasts, but not without 5 GHz, where it does not matter. With the switch on, the driver restarts the chip some seconds after the link, or
    /// leaves this connection alone, as sound plays over Bluetooth or much is downloaded. Then the page says it too.
    var mayBeSlow: Bool { isSlowOn5GHz && restart != .running && (!automatic.isOn || isLeftAlone) }

    private var isSlowOn5GHz: Bool {
        guard let reading, reading.mayBeSlow else {
            return false
        }
        return reading.band == nil || reading.band == .ghz5
    }

    /// It has lasted longer than the driver takes to do something about it.
    private var isLeftAlone = false
    @ObservationIgnored private var slowSince: TimeInterval?
    @ObservationIgnored private let patience: TimeInterval

    /// The driver refuses it without a network.
    var canRestart: Bool { restart != .running && reading?.band != WiFiReading.Band.none }

    /// Sends the notification, and takes it back.
    @ObservationIgnored var tell: () -> Void = {}
    @ObservationIgnored var takeBack: () -> Void = {}

    @ObservationIgnored private let board: Board
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private(set) var isLooking = false
    private static let mutedKey = "WiFiHintOff"
    /// The start of the driver, and its count of restarts, when somebody got the hint. Kept, so that another start of this app does not tell it again.
    private static let toldKey = "WiFiHintTold"
    /// On a Pi it is back after 8 to 10 seconds, or later. After a minute the driver counts it as not back, too.
    private static let looksUntilRestarted = 7, looksUntilDown = 20, looksUntilSure = 3, looksUntilBack = 120

    init(board: Board, defaults: UserDefaults = .standard, interval: Duration = .milliseconds(500), patience: TimeInterval = 15) {
        automatic = SwitchController(.wifiRestart, board: board, defaults: defaults)
        self.board = board
        self.defaults = defaults
        self.interval = interval
        self.patience = patience
        notifies = !defaults.bool(forKey: Self.mutedKey)
    }

    /// Called every few seconds.
    func update() {
        automatic.update()
        guard !isLooking, restart != .running else {
            return
        }
        isLooking = true
        Task {
            await look()
            isLooking = false
            tellIfNew()
        }
    }

    private func look() async {
        let board = board
        let reading = await Task.detached(priority: .utility) { try? board.wifi() }.value
        if self.reading != reading { self.reading = reading }
        let now = ProcessInfo.processInfo.systemUptime
        slowSince = isSlowOn5GHz ? slowSince ?? now : nil
        let isLeftAlone = slowSince.map { now - $0 >= patience } ?? false
        if self.isLeftAlone != isLeftAlone { self.isLeftAlone = isLeftAlone }
        // Later than somebody has waited for it, or macOS was on another network for some seconds first.
        if let band = reading?.band, band != .none {
            switch restart {
            case .notBack: restart = .back(band)
            case .back(let old) where old != band: restart = .back(band)
            default: break
            }
        }
    }

    /// Once until the chip is restarted: with each loss of the network the driver takes it back, and says it again on the next one with 5 GHz. Whoever switches the notification on
    /// later hears of the next one: the page says it already.
    private func tellIfNew() {
        guard let reading else {
            return
        }
        let start = "\(reading.automatic.driver) \(reading.automatic.count ?? 0)"
        let told = defaults.string(forKey: Self.toldKey)
        if told != nil, told != start {
            defaults.removeObject(forKey: Self.toldKey)
            takeBack()
        }
        // With the switch on, the page alone says it.
        guard mayBeSlow, !automatic.isOn, !reading.automatic.isOn, told != start else {
            return
        }
        defaults.set(start, forKey: Self.toldKey)
        if notifies {
            tell()
        }
    }

    /// Gives whether the driver does it. How it ends, `restart` says later.
    @discardableResult
    func restartNow() async -> Bool {
        guard restart != .running else {
            return true
        }
        restart = .running
        let board = board
        let (result, count) = await Task.detached(priority: .userInitiated) { () -> (Restart, Int?) in
            do throws(BoardError) {
                let count = try board.wifi().automatic.count
                let answer = try board.restartWiFi()
                return (answer == .accepted ? .running : .refused(answer), count)
            } catch {
                return (.failed(error), nil)
            }
        }.value
        guard result == .running else {
            restart = result
            return false
        }
        takeBack()
        Task { await waitForWiFi(count: count) }
        return true
    }

    /// An old result says nothing to somebody who comes back.
    func forgetResult() {
        if restart != .running { restart = nil }
    }

    /// First the driver's count goes up, within 3 seconds or not at all. Until then the band is still the old one. The new one comes with the link, and goes away again if
    /// the password is refused.
    private func waitForWiFi(count: Int?) async {
        var isRestarted = count == nil, wasDown = false
        var last: WiFiReading.Band?, same = 0
        for number in 0..<Self.looksUntilBack {
            await look()
            if let reading {
                isRestarted = isRestarted || reading.automatic.count != count
                wasDown = wasDown || reading.band == WiFiReading.Band.none
                same = reading.band == last ? same + 1 : 1
                last = reading.band
                if isRestarted, last != WiFiReading.Band.none, wasDown && same >= Self.looksUntilSure || number >= Self.looksUntilDown {
                    restart = .back(last)
                    return
                }
            } else {
                same = 0
            }
            // A driver that is gone meanwhile has not said it.
            if !isRestarted, reading != nil, number >= Self.looksUntilRestarted {
                restart = .leftOut
                return
            }
            try? await Task.sleep(for: interval)
        }
        restart = .notBack
    }
}
