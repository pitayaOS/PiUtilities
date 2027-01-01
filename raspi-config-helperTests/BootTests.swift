// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

@testable import PiKit
import Testing

struct BootTests {
    private let desktop = BootModeStatus(next: .set(.desktop), now: .desktop, hasKeyboard: true), console = BootModeStatus(next: .set(.console), now: .console, hasKeyboard: true)

    private func run(_ words: [String], _ source: SimulatedBootMode, automaticLogin: String?? = .some(nil), isRoot: Bool = true) -> ToolResult {
        Tool(board: SimulatedBoard(), mac: SimulatedMac(automaticLogin: automaticLogin), bootMode: source, isRoot: isRoot, user: "pi").run(["nonint"] + words)
    }

    @Test func withFileVault() {
        for works in [false, true] {
            let source = SimulatedBootMode(.init(next: .set(.desktop), now: .desktop, hasKeyboard: true, worksWithFileVault: works), concerns: [.fileVault])
            let result = run(["do_boot_behaviour", "B1"], source)
            #expect((result.status == 0) == works && source.calls.isEmpty == !works && result.error.contains(Tool.withFileVault) == works && result.error.contains("experimental") == works && result.error.contains("not possible with it here") == !works)
        }
    }

    @Test func questions() {
        #expect(run(["get_boot_cli"], .init(desktop)).output == "1\n" && run(["get_boot_cli"], .init(console)).output == "0\n" && run(["get_boot_cli"], .init(nil)).output == "1\n")
        for next in [BootModeStatus.Next.mixed, .unknown] {
            for question in ["get_boot_cli", "get_autologin", "get_autologin_cli"] {
                let result = run([question], .init(.init(next: next, now: .desktop)), automaticLogin: "pi")
                #expect(result.status == 69 && result.output.isEmpty)
            }
        }
        // The text console has its own, whatever is set for the desktop.
        let alone = BootModeStatus(next: .set(.console), now: .console, autologin: "pi")
        #expect(run(["get_autologin"], .init(alone)).output == "0\n" && run(["get_autologin_cli"], .init(alone)).output == "0\n" && run(["get_autologin_desktop"], .init(alone)).output == "1\n")
        #expect(run(["get_autologin_cli"], .init(desktop), automaticLogin: "pi").output == "1\n" && run(["get_autologin_cli"], .init(nil)).output == "1\n")
        #expect(run(["get_autologin_cli"], .init(.init(next: .set(.console), now: nil, obstacle: .notSafe))).status == 69, "that cannot be told")
        #expect(run(["get_autologin"], .init(console), automaticLogin: "pi").output == "1\n" && run(["get_autologin_desktop"], .init(console), automaticLogin: "pi").output == "0\n")
        #expect(run(["get_autologin"], .init(desktop), automaticLogin: "pi").output == "0\n" && run(["get_autologin_cli"], .init(console)).output == "1\n")
    }

    @Test(arguments: [("do_boot_behaviour", "B1", BootMode.console), ("do_boot_behaviour", "B1 Console", .console), ("do_boot_behaviour", "B3", .desktop), ("do_boot_target", "B1", .console), ("do_boot_target", "B2", .desktop)])
    func sets(name: String, word: String, mode: BootMode) {
        let source = SimulatedBootMode(mode == .desktop ? console : desktop)
        let result = run([name, word], source)
        #expect(result.status == 0 && result.output.isEmpty && source.calls == [mode] && source.state?.next == .set(mode))
        #expect(result.error.contains(Tool.wayBack) == (mode == .console), "how to get back")
        #expect(result.error.contains("raspi-config: \(Tool.aboutTheProtection)\n") == (mode == .console), "raspi-config takes this very line out if it has asked before")
        #expect(run(["about_text_console"], source).output == Tool.aboutTheProtection + "\n" && Tool.aboutTheProtection.contains("network addresses") && !Tool.aboutTheProtection.contains("\n"))
        #expect(run([name, word], source).status == 0 && source.calls.count == 1, "it is set already")
        #expect(run([name, word], source, isRoot: false).status == 0)
    }

    @Test func automaticLogin() {
        // What only System Settings can do is said, and what can be done is done.
        for (word, user, isDone) in [("B4", nil, false), ("B4", "pi", true), ("B3", "pi", false), ("B3", nil, true)] as [(String, String?, Bool)] {
            let source = SimulatedBootMode(console)
            let result = run(["do_boot_behaviour", word], source, automaticLogin: .some(user))
            #expect(source.calls == [.desktop] && result.status == (isDone ? 0 : 69) && result.error.contains("Users & Groups") != isDone, "\(word)")
        }
        #expect(run(["do_boot_target", "B2"], .init(console), automaticLogin: "pi").status == 0, "that one does not ask for it")
        let source = SimulatedBootMode(desktop)
        let unknown = run(["do_boot_behaviour", "B3"], source, automaticLogin: .none)
        #expect(unknown.status == 69 && unknown.error.contains("cannot be read"))
    }

    @Test func automaticLoginAtTheConsole() {
        let source = SimulatedBootMode(desktop)
        let result = run(["do_boot_behaviour", "B2"], source)
        #expect(result.status == 0 && result.error.contains("pi will be logged in without a password") && source.state?.next == .set(.console) && source.state?.autologin == "pi")
        #expect(run(["do_boot_behaviour", "B2"], source, isRoot: false).error.contains("without a password") && source.calls.count == 1, "it is set already")
        // The other name does not ask for the login, so it stays.
        #expect(run(["do_boot_target", "B1"], source).error.contains("without a password") && source.calls.count == 1)
        #expect(!run(["do_boot_behaviour", "B1"], source).error.contains("without a password") && source.calls.count == 2 && source.state?.autologin == nil)
        #expect(run(["do_boot_behaviour", "B2"], source).status == 0 && source.calls.count == 3 && source.state?.autologin == "pi")
        source.state?.autologin = "somebody"
        #expect(run(["do_boot_behaviour", "B2"], source).status == 0 && source.state?.autologin == "pi")
        #expect(run(["do_boot_behaviour", "B3"], source).status == 0 && source.state?.autologin == nil)
        #expect(run(["do_boot_target", "B1"], source).status == 0 && source.state?.autologin == nil)
        source.concerns = [.noPassword]
        #expect(run(["do_boot_behaviour", "B1"], source).status == 0, "it is set already, so nobody tries the password")
        let refused = run(["do_boot_behaviour", "B2"], source)
        #expect(refused.status == 69 && refused.error.contains("set already") && source.state?.autologin == nil)
        let nobody = Tool(board: SimulatedBoard(), mac: SimulatedMac(), bootMode: source, isRoot: true, user: nil).run(["nonint", "do_boot_behaviour", "B2"])
        #expect(nobody.status == 69 && nobody.error.contains("which account") && source.state?.autologin == nil)
    }

    @Test func refused() {
        let source = SimulatedBootMode(desktop)
        for words in [["do_boot_behaviour"], ["do_boot_behaviour", "B5"], ["do_boot_target", "B3"], ["do_boot_behaviour", "console"]] { #expect(run(words, source).status == 1) }
        #expect(run(["do_boot_behaviour", "B1"], source, isRoot: false).status == 77 && source.calls.isEmpty)
        for concern in BootModeConcern.allCases.filter { $0.isObstacle(worksByHand: true) } {
            source.concerns = [concern]
            for words in [["do_boot_behaviour", "B1"], ["do_boot_behaviour", "B2"], ["do_boot_target", "B1"]] {
                let result = run(words, source)
                #expect(result.status == 69 && result.error.contains("nothing was changed") && source.calls.isEmpty, "\(words) \(concern)")
            }
        }
        source.concerns = [.noRemoteLogin]
        #expect(run(["do_boot_behaviour", "B1"], source).error.contains("Remote Login") && source.calls == [.console])
        source.error = .failed("no luck")
        #expect(run(["do_boot_behaviour", "B3"], source).error.hasPrefix("raspi-config: no luck\n") && run(["do_boot_behaviour", "B3"], source).status == 1)
        #expect(Tool(board: SimulatedBoard(), mac: SimulatedMac(), bootMode: source).run(["batch", "do_boot_behaviour"]).status == 69)
    }

    @Test func withoutTheCommand() {
        #expect(run(["do_boot_behaviour", "B1"], .init(nil)).status == 69 && run(["do_boot_behaviour", "B3"], .init(nil)).status == 0 && run(["do_boot_behaviour", "B3"], .init(nil), isRoot: false).status == 0)
    }

    /// What was set stays without the command, and nobody is told that it is the desktop.
    @Test func theCommandIsGone() {
        for obstacle in [BootModeStatus.Obstacle.missing, .notSafe] {
            let source = SimulatedBootMode(.init(next: .set(.console), now: nil, obstacle: obstacle))
            #expect(run(["get_boot_cli"], source).output == "0\n")
            for words in [["do_boot_behaviour", "B3"], ["do_boot_behaviour", "B1"], ["do_boot_target", "B2"]] {
                let result = run(words, source)
                #expect(result.status == 69 && result.error.contains(obstacle == .missing ? "missing" : "not only root") && result.error.contains("launchctl disable") && source.calls.isEmpty)
                #expect(!result.error.contains(SystemBootMode.wayBack), "nobody is told to run it with sudo")
            }
            #expect(source.calls.isEmpty)
        }
        let source = SimulatedBootMode(.init(next: .set(.desktop), now: nil, obstacle: .notSafe))
        #expect(run(["do_boot_behaviour", "B3"], source).status == 0 && run(["do_boot_behaviour", "B1"], source).error.contains("not only root") && source.calls.isEmpty)
    }

    @Test func lockedOutLater() {
        let source = SimulatedBootMode(.init(next: .set(.console), now: .desktop), concerns: [.noRemoteLogin])
        let result = run(["do_boot_behaviour", "B1"], source)
        #expect(result.status == 0 && result.error.contains("no keyboard will work") && result.error.contains("Remote Login") && result.error.contains(SystemBootMode.wayBack) && source.calls.isEmpty && !result.error.contains("will be logged in"))
        // A login that stays is named, whatever was asked.
        source.state?.autologin = "pi"
        source.concerns = [.fileVault]
        #expect(run(["do_boot_behaviour", "B1"], source).error.contains("set already"))
        for words in [["do_boot_behaviour", "B1"], ["do_boot_behaviour", "B2"], ["do_boot_target", "B1"]] {
            let result = run(words, source)
            #expect(result.status == 69 && result.error.contains("pi will be logged in without a password") && source.calls.isEmpty, "\(words)")
        }
        source.concerns = []
        source.state?.hasKeyboard = true
        source.error = .failed("no luck")
        let failed = run(["do_boot_behaviour", "B1"], source)
        #expect(failed.status == 1 && failed.error.contains("no luck") && failed.error.contains("pi will be logged in"))
    }

    @Test func withAKeyboard() {
        let source = SimulatedBootMode(.init(next: .set(.desktop), now: .desktop, hasKeyboard: true), concerns: [.noPassword])
        #expect(run(["do_boot_behaviour", "B1"], source).status == 69 && source.calls.isEmpty)
        source.concerns = [.noRemoteLogin]
        let result = run(["do_boot_behaviour", "B1"], source)
        #expect(result.status == 0 && result.error.contains("Remote Login") && source.calls == [.console])
        source.state?.next = .set(.desktop)
        #expect(run(["do_boot_behaviour", "B1"], source).status == 0 && source.calls.count == 2)
    }

    /// Whatever SSH could do. Nothing is said about it either, as it would not help.
    @Test func withoutAKeyboard() {
        let source = SimulatedBootMode(.init(next: .set(.desktop), now: .desktop))
        for concerns in [[], [BootModeConcern.noRemoteLogin]] {
            source.concerns = concerns
            for words in [["do_boot_behaviour", "B1"], ["do_boot_behaviour", "B2"], ["do_boot_target", "B1"]] {
                let result = run(words, source)
                #expect(result.status == 69 && result.error.contains("does not work at the text console on this Raspberry Pi yet") && !result.error.contains("SSH") && source.calls.isEmpty)
            }
        }
        // Half set: only the way back is there, and it is said.
        for (next, now) in [(BootModeStatus.Next.mixed, BootMode.console), (.unknown, .console), (.unknown, nil)] as [(BootModeStatus.Next, BootMode?)] {
            source.state = .init(next: next, now: now)
            let result = run(["do_boot_behaviour", "B1"], source)
            #expect(result.status == 69 && result.error.contains("nothing was changed") && result.error.hasSuffix("For the desktop: \(SystemBootMode.wayBack)\n") && result.error.contains("A keyboard does not") == (next == .mixed))
            #expect(source.calls.isEmpty)
        }
        #expect(run(["do_boot_target", "B2"], source).status == 0 && source.calls == [.desktop])
        // The desktop is set, and only the restart is missing.
        source.state = .init(next: .set(.desktop), now: .console)
        #expect(run(["do_boot_behaviour", "B1"], source).error.contains("comes with a restart"))
    }

    /// It is read at the text console itself, which has no other characters.
    @Test func plainCharacters() {
        var all = Tool.usage
        for state in [desktop, console, .init(next: .set(.console), now: .console), .init(next: .mixed, now: .console), .init(next: .set(.console), now: nil, obstacle: .missing)] {
            for word in ["B1", "B2", "B3", "B4"] { all += run(["do_boot_behaviour", word], .init(state, concerns: BootModeConcern.allCases)).error + run(["do_boot_behaviour", word], .init(state)).error }
        }
        #expect(all.filter { !$0.isASCII }.isEmpty)
    }

    /// The note for the next start is not there yet, or could not be written: setting it again mends that, and can end a login.
    @Test func setAlreadyWithoutAKeyboard() {
        let source = SimulatedBootMode(.init(next: .set(.console), now: .console, autologin: "pi"), concerns: [.noRemoteLogin])
        let result = run(["do_boot_behaviour", "B1"], source)
        #expect(result.status == 0 && result.error.contains("As it is now") && result.error.contains("Remote Login") && source.calls == [.console] && source.state?.autologin == nil)
    }

    /// Also the command for the way back can fail, for one if the note cannot be taken back.
    @Test func theWayBackFails() {
        let source = SimulatedBootMode(console)
        source.error = .failed("no luck")
        for text in [run(["do_boot_behaviour", "B3"], source).error, run(["do_boot_target", "B2"], source).error] {
            #expect(text.contains("no luck") && text.contains("sudo launchctl disable system/com.apple.getty"))
        }
        #expect(!run(["do_boot_behaviour", "B2"], source).error.contains("launchctl"))
        // Copied as it stands, so nothing may follow it.
        source.concerns = [.noPassword]
    }

    /// A keyboard is of no use if nobody sees the login.
    @Test func withoutTheScreen() {
        let source = SimulatedBootMode(.init(next: .set(.desktop), now: .desktop, hasKeyboard: true, hasScreen: false), concerns: [.noRemoteLogin])
        for choice in ["B1", "B2"] {
            let result = run(["do_boot_behaviour", choice], source)
            #expect(result.status == 69 && result.error.contains("does not come to the screen") && source.calls.isEmpty)
        }
        source.state?.next = .mixed
        #expect(source.calls.isEmpty)
    }

    @Test func nobodyKnowsWho() {
        let source = SimulatedBootMode(desktop)
        let result = Tool(board: SimulatedBoard(), mac: SimulatedMac(), bootMode: source, isRoot: true, user: nil).run(["nonint", "do_boot_behaviour", "B1"])
        #expect(result.status == 69 && result.error.contains("which account") && source.calls.isEmpty)
        #expect(SystemMac.person != "root")
    }
}
