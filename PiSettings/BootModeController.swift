// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import PiKit

/// Whether macOS starts with its desktop or with the text console. It shows what is set, and not what was last clicked.
@Observable
final class BootModeController {
    /// What a person has to know before the change.
    struct Question: Hashable {
        var status: BootModeStatus
        var concerns: [BootModeConcern]
        /// False if the person would be locked out.
        var canGoOn: Bool { !status.refusesConsole(concerns) }
    }

    struct Failure: Hashable {
        var mode: BootMode
        var error: BootModeError
        /// It stopped half way.
        var hasChanged: Bool
    }

    /// `nil` before the first answer, and on a Mac without the choice.
    private(set) var status: BootModeStatus?
    private(set) var isWorking = false
    /// macOS asks for the password, or the command works, which can take a while.
    private(set) var isChanging = false
    private(set) var failure: Failure?
    /// Why nobody could log in at the next start, if the text console is set.
    private(set) var obstacles: [BootModeConcern] = []
    var question: Question?

    /// Whether the command that brings the desktop back cannot be used, or has just failed.
    var needsWayByHand: Bool { status?.obstacle != nil || failure?.mode == .desktop && mode != .desktop }
    /// What can be chosen. The desktop always, so that everybody gets back.
    var choices: [BootMode] { BootMode.allCases.filter { $0 == .desktop || status?.allowsConsole == true } }

    /// Also while there is only a failure to tell.
    var isAvailable: Bool { status?.isOffered == true || failure != nil }

    var mode: BootMode? {
        if case .set(let mode) = status?.next { mode } else { nil }
    }

    /// What is still running until the next start, if that is something else.
    var old: BootMode? {
        guard let mode, let now = status?.now, now != mode else {
            return nil
        }
        return now
    }

    @ObservationIgnored private let source: any BootModeSource
    @ObservationIgnored private let user: String
    /// A question makes sense only on the page where somebody has chosen something.
    @ObservationIgnored private var isShown = false

    init(source: any BootModeSource, user: String = NSUserName()) {
        self.source = source
        self.user = user
    }

    func appear() {
        isShown = true
    }

    func disappear() {
        isShown = false
        question = nil
    }

    /// Somebody may have changed it elsewhere.
    func update() async {
        guard !isWorking else {
            return
        }
        let old = status
        await read()
        if status != old, !isWorking { failure = nil }
    }

    private func read() async {
        let (status, concerns) = await Task.detached { [source, user] in
            let status = source.status()
            return (status, status?.next == .set(.console) ? source.concerns(for: user, triesPassword: false) : [])
        }.value
        if self.status != status { self.status = status }
        let obstacles = (status?.standing(concerns) ?? concerns).filter { $0.isObstacle(worksByHand: status?.worksByHand == true) }
        if self.obstacles != obstacles { self.obstacles = obstacles }
    }

    /// The desktop is set at once. Before the text console there is a question.
    func choose(_ mode: BootMode) async {
        guard !isWorking else {
            return
        }
        isWorking = true
        failure = nil
        await read()                            // what is shown may be old
        guard mode != self.mode, status?.obstacle == nil else {
            isWorking = false
            return
        }
        switch mode {
        case .desktop: await change(to: .desktop)
        case .console:
            let new = await askAnew(triesPassword: true)
            if isShown { question = new }
        }
        isWorking = false
    }

    /// The person has read the question and goes on.
    func confirm() async {
        guard !isWorking else {
            return
        }
        isWorking = true
        question = nil
        // The alert may have been there for a long time.
        await read()
        let now = await askAnew(triesPassword: false)
        if now.canGoOn {
            await change(to: .console)
        } else if isShown {
            question = now
        }
        isWorking = false
    }

    private func askAnew(triesPassword: Bool) async -> Question {
        let concerns = await Task.detached { [source, user] in source.concerns(for: user, triesPassword: triesPassword) }.value
        return Question(status: status ?? BootModeStatus(next: .unknown, now: nil), concerns: concerns)
    }

    private func change(to mode: BootMode) async {
        isChanging = true
        defer { isChanging = false }
        let before = status?.next
        let error = await Task.detached { [source] () -> BootModeError? in
            do throws(BootModeError) {
                try source.set(mode)
                return nil
            } catch {
                return error
            }
        }.value
        await read()
        if let error, error != .cancelled { failure = Failure(mode: mode, error: error, hasChanged: status?.next != before) }
    }
}

// Not in Wording.swift, which the widget has too.
extension Wording {
    static func name(_ mode: BootMode) -> String {
        switch mode {
        case .desktop: String(localized: "Desktop")
        case .console: String(localized: "Text Console")
        }
    }

    static func text(_ failure: BootModeController.Failure) -> String {
        let why = switch failure.error {
        case .cancelled: ""
        case .needsRoot: String(localized: "This needs the password of an administrator.")
        case .failed(let why): why
        }
        return failure.hasChanged ? String(localized: "This didn't work completely. \(why)") : String(localized: "This wasn't changed. \(why)")
    }

    static func text(_ concern: BootModeConcern) -> String {
        switch concern {
        case .noPassword: String(localized: "Your account has no password, and neither SSH nor the text console lets anybody in without one. Set one in System Settings, under Users & Groups.")
        case .noRemoteLogin: String(localized: "Remote Login, which is SSH, is off. Turn it on in System Settings, under General > Sharing.")
        case .notAllowed: String(localized: "Remote Login, which is SSH, is on, but not for your account. Add it in System Settings, under General > Sharing.")
        case .unknownUser: String(localized: "Nobody knows which account you will log in with.")
        case .fileVault: String(localized: "FileVault is on, or macOS doesn't say that it is off. The text console isn't possible with it here, because the display driver can't give the screen back after the page for the password.")
        }
    }

    /// How a person gets in at the text console.
    static func login(_ status: BootModeStatus) -> String {
        if status.next == .unknown {
            String(localized: "macOS doesn't say how it will start.")
        } else if !status.hasScreen {
            String(localized: "The text console doesn't come to the screen, because of how this Mac starts: only to the serial port.")
        } else if status.hasKeyboard {
            String(localized: "It is a login without windows. A keyboard on USB works there, always with the US layout. Type your password as on a US keyboard, whatever is printed on yours: with a German one, y and z are swapped, and - is the key to the right of 0. Characters such as ä or ß can't be typed.")
        } else if status.next == .set(.console) {
            String(localized: "As it is now, no keyboard will work at the text console after the next start. You would need SSH to log in.")
        } else {
            String(localized: "A keyboard doesn't work at the text console, because the loader that starts this Raspberry Pi doesn't support it.")
        }
    }

    /// Said to everybody before they choose it: it is less strict.
    static var protection: String {
        String(localized: "In a start with the text console, root can do more than macOS normally allows: switch off, stop and signal Apple's own services, as with System Integrity Protection off. Not every effect of that has been checked. The next start with the desktop is as strict as always.\n\nBackground services that don't come from Apple may not start there: macOS refuses those that are signed only on the Mac they were built on. They run again with the desktop.\n\nWhile macOS starts, its messages, network addresses among them, are on the screen before anybody has logged in.")
    }

    /// In words that can be followed at the text console, with nothing but a monitor and a keyboard.
    static func wayBack(byHand: Bool) -> String {
        byHand ? String(localized: "To get back to the desktop, log in there or over SSH, type “sudo raspi-config” and press Return. Choose System Options, Boot and Desktop, then Finish, and let it restart.")
            : String(localized: "To get back to the desktop, log in over SSH, type “sudo raspi-config” and press Return. Choose System Options, Boot and Desktop, then Finish, and let it restart.")
    }

    static func text(_ question: BootModeController.Question) -> String {
        // Where nobody is brought anyway, SSH does not help.
        let concerns = question.status.standing(question.concerns).filter { question.status.allowsConsole || $0.isObstacle(worksByHand: true) }
        let fileVault = question.concerns.contains(.fileVault) ? [String(localized: "FileVault is on. Its page for the password comes first, and after it you log in once more at the text console, there with the US layout.\n\nThis is experimental: with FileVault, only a single start with the text console has been tried. If the text login doesn't appear after the password, restart, and the desktop should come. Or go back over SSH.")] : []
        let last = question.canGoOn ? fileVault + [protection, wayBack(byHand: true)] : []
        return ([login(question.status)] + concerns.map(text) + last).joined(separator: "\n\n")
    }
}
