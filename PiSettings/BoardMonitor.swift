// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import PiKit

/// Reads the board again and again: every five seconds for the menu bar's icon, and besides that only what can be seen. Every two seconds only while
/// somebody works with it: the fan's driver has nothing new more often than that, and a window behind others can wait.
@Observable
final class BoardMonitor {
    private(set) var identity: BoardIdentity?
    private(set) var firmwareVersion: FirmwareVersion?
    private(set) var usbMaxCurrent: Bool?
    private(set) var bootloader: BootloaderReading?
    private(set) var usesSecureBoot: Bool?
    /// Where the bootloader loaded this system from, if the loader says it.
    private(set) var startDrive: BootOrder.Step?
    /// What the views show.
    let shown = ShownReading()
    /// The newest, as exact as it came. No view shall look at this: each reading would draw all of it again.
    @ObservationIgnored private(set) var reading = BoardReading()
    /// Apart from the reading, as the icon in the menu bar needs nothing else and is costly to draw.
    private(set) var status = BoardStatus(isRaspberryPi: true, alerts: [], isComplete: false, isReading: true)
    private(set) var activeAlerts: Set<BoardAlert> = []
    /// False until the first answer, so that nothing is called missing too early.
    private(set) var hasReading = false

    /// Called with every reading, before anybody hears of its alerts.
    @ObservationIgnored var didRead: (BoardReading) -> Void = { _ in }
    /// About This Mac shows the picture of this computer only after the next restart.
    var pictureWaitsForRestart = false
    /// Called when an alert begins or ends.
    @ObservationIgnored var alertsDidChange: () -> Void = {}

    @ObservationIgnored private let board: Board
    @ObservationIgnored private let preferences: AlertPreferences
    @ObservationIgnored private let deliver: (BoardAlert, BoardReading) -> Void
    @ObservationIgnored private var tracker = AlertTracker()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var isAskingForFacts = false
    /// The driver has no question for them, so there is no use in asking again.
    @ObservationIgnored private var hasNoBootloader = false
    /// When the firmware was last asked for what stays the same, by `systemUptime`.
    @ObservationIgnored private var askedForFacts = -TimeInterval.infinity
    @ObservationIgnored private var sights: [Viewer: Sight] = [:]
    /// The parts that the reading under way ends with.
    @ObservationIgnored private var awaited: Board.Parts = []
    /// Somebody began to look at a part while a reading without it was under way.
    @ObservationIgnored private var needsAnother = false
    /// When the parts were last asked for.
    @ObservationIgnored private var askedForParts = -TimeInterval.infinity
    @ObservationIgnored private let factsInterval: TimeInterval

    init(board: Board, preferences: AlertPreferences, factsInterval: TimeInterval = 10, deliver: @escaping (BoardAlert, BoardReading) -> Void) {
        self.factsInterval = factsInterval
        self.board = board
        self.preferences = preferences
        self.deliver = deliver
    }

    /// On a Mac that is no Raspberry Pi nothing is read.
    func start() {
        identity = try? board.identity()
        guard identity != nil else {
            hasReading = true
            status = BoardStatus(isRaspberryPi: false, alerts: [], isComplete: false)
            return
        }
        schedule()
        read()
        askForFacts()
    }

    /// Asks for what stays the same while the board runs, until all of it is known: the firmware may not have answered the first time.
    private func askForFacts() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let identity, !isAskingForFacts, now - askedForFacts >= factsInterval,
              identity.revision == nil || identity.supplyCurrent == nil || firmwareVersion == nil || usbMaxCurrent == nil || (bootloader == nil && !hasNoBootloader) else {
            return
        }
        isAskingForFacts = true
        askedForFacts = now
        let (board, version, maximum) = (board, firmwareVersion, usbMaxCurrent)
        Task {
            // Off the main thread: the firmware may take its time.
            let facts = await Task.detached(priority: .utility) {
                (board.completed(identity), version ?? board.firmwareVersion(), maximum ?? board.usbMaxCurrent())
            }.value
            await askForBootloader()
            isAskingForFacts = false
            if (self.identity, firmwareVersion, usbMaxCurrent) != facts {
                (self.identity, firmwareVersion, usbMaxCurrent) = facts
            }
        }
    }

    private func askForBootloader() async {
        guard bootloader == nil, !hasNoBootloader else {
            return
        }
        let board = board
        let (answer, record) = await Task.detached(priority: .utility) { () -> (Result<BootloaderReading, BoardError>, StartRecord) in
            do throws(BoardError) {
                return (.success(try board.bootloader()), board.startRecord())
            } catch {
                return (.failure(error), StartRecord(drive: nil))
            }
        }.value
        switch answer {
        case .success(let reading): (bootloader, startDrive, usesSecureBoot) = (reading, record.drive, record.usesSecureBoot)
        case .failure(.unsupported): hasNoBootloader = true
        case .failure: break
        }
    }

    enum Viewer { case menu, window }

    /// What somebody sees of the board.
    struct Sight: Hashable {
        var parts: Board.Parts
        /// In the window of an app that is not in front.
        var isDistant = false
    }

    /// Tells what can be seen in the menu or in the window from now on: `nil` when it is gone.
    func look(from viewer: Viewer, at sight: Sight?) {
        let (oldParts, oldInterval, wasWatched) = (parts, interval, !sights.isEmpty)
        sights[viewer] = sight
        guard identity != nil else {
            return
        }
        if interval != oldInterval {
            schedule()
        }
        if !sights.isEmpty, !wasWatched || interval < oldInterval || !parts.isSubset(of: oldParts) {
            read()
        }
    }

    var interval: TimeInterval { sights.values.contains { !$0.isDistant } ? 2 : 5 }
    /// They are dear, so they are read less often than the rest: on a Pi 5 a core is busy for 10 ms with each clock, and for 41 ms with the power chip.
    /// The menu asks for all of them, and is seldom open for long.
    var partsInterval: TimeInterval { sights[.window]?.isDistant == false ? 6 : 10 }

    private var parts: Board.Parts { sights.values.reduce(into: []) { $0.formUnion($1.parts) } }

    // A timer of the run loop and not Task.sleep, which wakes at the wrong time on a kernel for the Pi whose timebase is not 24 MHz.
    private func schedule() {
        timer?.invalidate()
        let interval = interval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
        timer.tolerance = interval / 5
        RunLoop.main.add(timer, forMode: .common)       // also while a menu is open
        self.timer = timer
    }

    private func read() {
        let parts = parts
        guard !isReading else {
            needsAnother = needsAnother || !parts.isSubset(of: awaited)
            return                                      // the last question is still unanswered
        }
        isReading = true
        awaited = parts
        let board = board
        if !sights.isEmpty {
            askForFacts()
        }
        let now = ProcessInfo.processInfo.systemUptime
        // All of them together, and the timer may be a little early.
        let due = !parts.isSubset(of: reading.asked) || now - askedForParts >= partsInterval - 1 ? parts : []
        if !due.isEmpty {
            askedForParts = now
        }
        Task {
            let reading = await Task.detached(priority: .utility) { board.reading(due.subtracting(.power)) }.value
            take(reading.keeping(parts, of: self.reading), at: ProcessInfo.processInfo.systemUptime)
            if due.contains(.power) {
                // Nothing else waits for the power chip, which may take seconds.
                show(await Task.detached(priority: .utility) {
                    var reading = reading
                    board.addPowerChannels(to: &reading)
                    return reading
                }.value)
            }
            isReading = false
            if needsAnother {
                needsAnother = false
                read()
            }
        }
    }

    private func show(_ reading: BoardReading) {
        self.reading = reading
        shown.show(reading)
    }

    func take(_ reading: BoardReading, at time: TimeInterval) {
        show(reading)
        didRead(reading)
        if !hasReading {
            hasReading = true
        }
        let begun = tracker.update(with: reading, at: time, wanted: Set(BoardAlert.allCases.filter(preferences.isOn)))
        if activeAlerts != tracker.active {
            activeAlerts = tracker.active
            alertsDidChange()
        }
        let status = BoardStatus(isRaspberryPi: true, alerts: activeAlerts, isComplete: reading.throttling != nil, fanFault: reading.fan?.fault)
        if self.status != status {
            self.status = status
        }
        for alert in begun {
            deliver(alert, reading)
        }
    }
}
