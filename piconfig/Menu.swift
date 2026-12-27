// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit

/// What the command shows to a person who starts it without words, as raspi-config does. It needs no more than lines of text, so it works on the text console and over SSH.
struct Menu {
    var tool: Tool
    var read: () -> String?
    var write: (String) -> Void
    var restart: () -> Void

    /// False if there is nothing to choose on this Mac.
    func run() -> Bool {
        guard tool.bootMode.status()?.isOffered == true else {
            return false
        }
        write("piconfig\n\n")
        // Read again each time: also what has failed may have changed something.
        while let status = tool.bootMode.status() {
            if let obstacle = status.obstacle {
                write(Tool.text(obstacle, status.next).joined(separator: "\n") + "\n")
                return true
            }
            write(Self.text(status) + "\n\n" + (status.allowsConsole ? "  1  Start with the text console\n  2  Start with the text console, and log in automatically\n" : "") + "  3  Start with the desktop\n  q  Quit\n\n")
            guard tool.isRoot else {
                write("To change it, start this with sudo.\n")
                return true
            }
            let mode: BootMode
            var autologin: String?
            switch ask("Your choice: ") {
            case "1" where status.allowsConsole: mode = .console
            case "2" where status.allowsConsole:
                mode = .console
                autologin = tool.user
            case "3": mode = .desktop
            case nil, "q", "": return true
            default: continue
            }
            if mode == .console {
                let concerns = tool.bootMode.concerns(for: tool.user, triesPassword: true)
                if let refusal = Tool.refusal(status, concerns) {
                    write("\n" + refusal.map(Self.sentence).joined(separator: "\n") + "\n\n")
                    continue
                }
                write("\n" + ([Tool.aboutTheKeyboard(status)] + (autologin.map { [Tool.aboutTheLogin($0)] } ?? []) + concerns.map(Tool.text)).map(Self.sentence).joined(separator: "\n") + "\n")
                guard isYes("\nStart with the text console from the next start on? [y/N] ") else {
                    write("\nNothing was changed.\n\n")
                    continue
                }
            }
            write("\nThis can take some seconds.\n")
            do throws(BootModeError) {
                try tool.bootMode.set(mode, autologin: autologin)
            } catch {
                write("\n" + Tool.text(error, for: mode).joined(separator: "\n") + "\n\n")
                continue
            }
            write("\nDone. It holds from the next start on.\n" + (mode == .console ? "To get back, start this again, or type: \(SystemBootMode.wayBack)\n" : ""))
            if isYes("Restart now? [y/N] ") {
                restart()
                return true
            }
            write("\n")
        }
        return true
    }

    private static func sentence(_ text: String) -> String {
        text.hasSuffix(".") || text.hasSuffix(SystemBootMode.wayBack) ? text : text + "."
    }

    private func isYes(_ question: String) -> Bool {
        ["y", "yes"].contains(ask(question))
    }

    /// `nil` at the end of the input.
    private func ask(_ question: String) -> String? {
        write(question)
        return read()?.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func text(_ status: BootModeStatus) -> String {
        let login = status.autologin.map { " There, \($0) is logged in without a password." } ?? ""
        switch status.next {
        case .set(let mode):
            let name = mode == .desktop ? "its desktop" : "the text console"
            return (status.now == nil || status.now == mode ? "macOS starts with \(name)." : "macOS will start with \(name) the next time.")
                + (mode == .console && !status.worksByHand ? "\n" + Tool.aboutTheKeyboard(status) + "." : "") + login
        case .mixed: return "Only a part of it is set. Choose how macOS should start." + (login.isEmpty ? "" : " There may be a text login." + login)
        case .unknown: return "macOS does not say how it will start."
        }
    }
}
