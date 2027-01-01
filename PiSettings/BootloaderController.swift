// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import PiKit

/// Changes the bootloader's settings and version for the next start, and says after it what became of that.
@Observable
final class BootloaderController {
    enum Check: Hashable {
        case current
        case newer(String)
        case noAnswer
    }

    /// What was asked for, until it is done or somebody has read that it wasn't.
    private(set) var request: BootloaderRequest?
    private(set) var outcome: BootloaderRequest.Outcome?
    private(set) var isWorking = false
    private(set) var failure: String?
    private(set) var check: Check?

    var isAvailable: Bool { editor.isAvailable && !editor.hasOtherCommands }
    /// Then nothing can be changed here, and the page says why.
    var hasOtherCommands: Bool { editor.hasOtherCommands }
    /// Something waits for the restart. What is shown is still the old.
    var isWaiting: Bool { request != nil && outcome == .waiting }

    /// A version that waits for the restart would be lost with a change of the settings: there is room for one image.
    var isLocked: Bool { isWorking || isWaiting && request?.version != nil }

    @ObservationIgnored private let editor: any BootloaderEditing
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let started: Int
    private static let key = "BootloaderRequest"

    init(editor: any BootloaderEditing, defaults: UserDefaults = .standard, started: Int = BootloaderRequest.systemStart) {
        (self.editor, self.defaults, self.started) = (editor, defaults, started)
        request = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(BootloaderRequest.self, from: $0) }
        if request?.started == started { outcome = .waiting }
    }

    /// With what the bootloader had at this start.
    func compare(with reading: BootloaderReading) {
        guard let request else {
            return
        }
        outcome = request.outcome(started: started, reading: reading)
        // It is as wanted, and the page shows it.
        if outcome == .done { forget() }
    }

    func forget() {
        keep(nil)
    }

    private func keep(_ new: BootloaderRequest?) {
        request = new
        outcome = new == nil ? nil : .waiting
        defaults.set(new.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key)
    }

    /// The settings that the next start will have: one change can follow another before it.
    func next(_ reading: BootloaderReading) -> BootloaderReading {
        guard isWaiting, let settings = request?.settings else {
            return reading
        }
        var next = reading
        next.settings = BootloaderSettings(text: settings)
        return next
    }

    func change(_ change: BootloaderChange, of reading: BootloaderReading, on pi: BootloaderChange.Circumstances) async {
        guard !isLocked else {
            return
        }
        failure = nil
        // Settings are written as a whole, so what nobody can read would be lost. Root reads them anew, also what is hidden here.
        guard reading.canBeChanged else {
            failure = String(localized: "pitayaOS Settings can't read all of the bootloader's settings, so it can't change one without losing others.")
            return
        }
        let text: String
        do throws(BootloaderChange.Refusal) {
            text = try change.applied(to: next(reading).settings, on: pi, isFiltered: !reading.isWhole)
        } catch {
            if error != .alreadySo { failure = Wording.text(error) }
            return
        }
        // Back to what the bootloader has: then nothing should wait.
        if isWaiting, request?.version == nil, BootloaderRequest(oldSettings: text, oldVersion: reading.date, started: started - 1).outcome(started: started, reading: reading) == .done {
            await cancel()
            return
        }
        await work(BootloaderRequest(settings: text, oldSettings: reading.settings.text, oldVersion: reading.date, started: started)) { [editor] () throws(BootModeError) in try editor.apply(change) }
    }

    func update(to version: String, from reading: BootloaderReading) async {
        await work(BootloaderRequest(version: version, oldSettings: reading.settings.text, oldVersion: reading.date, started: started)) { [editor] () throws(BootModeError) in try editor.updateVersion() }
    }

    func cancel() async {
        await work(nil) { [editor] () throws(BootModeError) in try editor.cancel() }
    }

    private func work(_ new: BootloaderRequest?, _ job: @escaping @Sendable () throws(BootModeError) -> Void) async {
        guard !isWorking else {
            return
        }
        isWorking = true
        failure = nil
        let error = await Task.detached { () -> BootModeError? in
            do throws(BootModeError) {
                try job()
                return nil
            } catch {
                return error
            }
        }.value
        switch error {
        case nil: keep(new)
        case .cancelled?: break
        case .needsRoot?: failure = String(localized: "This needs the password of an administrator.")
        case .failed(let why)?: failure = why
        }
        isWorking = false
    }

    /// Asks Raspberry Pi's server, so only when somebody wants to know.
    func look(from reading: BootloaderReading) async {
        guard !isWorking, let date = reading.date else {
            return
        }
        isWorking = true
        failure = nil
        let newest = await editor.newestVersion()
        check = newest.map { $0 > date ? .newer($0) : .current } ?? .noAnswer
        isWorking = false
    }
}

extension Wording {
    static func text(_ refusal: BootloaderChange.Refusal) -> String {
        switch refusal {
        case .incomplete, .hiddenLine: String(localized: "pitayaOS Settings can't read all of the bootloader's settings, so it can't change one without losing others.")
        case .notPlain: String(localized: "The bootloader's settings have characters that pitayaOS Settings doesn't know.")
        case .conditionalPart: String(localized: "Some of the bootloader's settings hold only at some times. Change them in Terminal with sudo rpi-eeprom-config --edit.")
        case .unclearLine(let name): String(localized: "The setting \(name) is there twice, or written in an unusual way. Change it in Terminal with sudo rpi-eeprom-config --edit.")
        case .limitedRetries: String(localized: "Somebody has set how often the bootloader tries a drive. Change the settings in Terminal with sudo rpi-eeprom-config --edit.")
        case .displayIsOff: String(localized: "The bootloader's display is turned off, so nobody would see why your Raspberry Pi doesn't start.")
        case .waitsForPowerButton: String(localized: "With this, your Raspberry Pi would stay off after a power failure until you press its power button.")
        case .secureBoot: String(localized: "This Raspberry Pi uses secure boot, which needs signed settings.")
        case .startDriveUnknown, .startDriveMissing: String(localized: "pitayaOS Settings doesn't know that your Raspberry Pi would still find the drive with macOS.")
        case .alreadySo: String(localized: "It's set to this already.")
        case .tooLong: String(localized: "The settings would be too long to be read back.")
        case .noEffect: String(localized: "Another setting keeps this from having an effect.")
        }
    }

    /// As the first word of a line.
    static func name(_ drive: BootOrder.Step) -> String {
        let name = step(drive)
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}
