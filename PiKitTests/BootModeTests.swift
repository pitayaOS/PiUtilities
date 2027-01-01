// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import PiKit
import Testing

struct BootModeTests {
    /// A folder that only this user can change, with a command in it.
    private func command(_ script: String) throws -> (path: String, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "boot mode's \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let url = URL(filePath: "/private" + folder.path(percentEncoded: false).replacing(/^\/private/, with: "")).appending(path: "boot-mode")
        try Data(("#!/bin/sh\n" + script).utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        return (url.path(percentEncoded: false), url.deletingLastPathComponent())
    }

    private func source(_ path: String, _ access: SystemBootMode.Access = .own) -> SystemBootMode {
        SystemBootMode(access: access, path: path, owner: getuid())
    }

    @Test(arguments: [("next: desktop\nnow: desktop\n", BootModeStatus(next: .set(.desktop), now: .desktop)), ("next: console\nnow: desktop\ncom.apple.getty: on\n", .init(next: .set(.console), now: .desktop)),
                      ("next: desktop\nnow: desktop\nclean prompt: off\nkeyboard: off\nkeyboard-next: on\n", .init(next: .set(.desktop), now: .desktop, hasKeyboard: true)), ("next: desktop\nnow: desktop\nkeyboard: on\nkeyboard-next: off\n", .init(next: .set(.desktop), now: .desktop)), ("next: desktop\nnow: desktop\nkeyboard: on\n", .init(next: .set(.desktop), now: .desktop)),
                      ("next: desktop\nnow: desktop\nkeyboard-next: on\nscreen: off\nautologin: off\n", .init(next: .set(.desktop), now: .desktop, hasKeyboard: true, hasScreen: false)),
                      ("next: desktop\nnow: desktop\nkeyboard-next: on\nscreen: on\n", .init(next: .set(.desktop), now: .desktop, hasKeyboard: true)),
                      ("next: mixed\nnow: neither\n", .init(next: .mixed, now: nil)), ("next: unknown\nnow: console", .init(next: .unknown, now: .console)),
                      ("", nil), ("console\nnow: desktop\n", nil), ("next: window\nnow: desktop\n", nil), ("now: desktop\nnext: desktop\n", nil), ("next: desktop", nil)] as [(String, BootModeStatus?)])
    func answers(output: String, status: BootModeStatus?) {
        #expect(BootModeStatus(output: output) == status)
    }

    /// The tool's own words.
    @Test func automaticLogin() throws {
        func status(_ next: String, _ user: String) -> String {
            "next: \(next)\nnow: console\ncom.apple.getty: on\ncom.apple.WindowServer: off\ncom.apple.loginwindow: off\ncom.apple.logind: off\nclean prompt: on\nkeyboard: off\nkeyboard-next: off\nscreen: on\nautologin: \(user)\nmessages: off\n"
        }
        #expect(BootModeStatus(output: status("console", "pi")) == BootModeStatus(next: .set(.console), now: .console, autologin: "pi"))
        #expect(BootModeStatus(output: status("console", "off"))?.autologin == nil && BootModeStatus(output: status("mixed", "pi"))?.autologin == "pi")
        #expect(BootModeStatus(output: status("desktop", "pi"))?.autologin == nil, "left behind by the way back by hand, and nothing reads it")
        let (path, folder) = try command("echo \"$@\" > \"$0.done\"; [ \"$3\" != 'a b' ] || exit 2\n")
        defer { try? FileManager.default.removeItem(at: folder) }
        func words() throws -> String { try String(contentsOfFile: path + ".done", encoding: .utf8) }
        try source(path).set(.console, autologin: "pi")
        #expect(try words() == "console --autologin pi\n")
        try source(path).set(.console)
        #expect(try words() == "console\n")
        try source(path).set(.desktop, autologin: "pi")
        #expect(try words() == "desktop\n")
        #expect(throws: BootModeError.failed("\(path) does not take: console --autologin a b")) { try source(path).set(.console, autologin: "a b") }
        // Each word stays one, whatever is in it.
        let odd = "it's \"$HOME\" \\ `id`"
        let result = try #require(CommandResult(of: "/usr/bin/osascript", SystemBootMode.question([path, "console", "--autologin", odd], "?").map { $0.replacing(" with administrator privileges", with: "") }))
        #expect(try result.status == 0 && words() == "console --autologin \(odd)\n")
    }

    /// `status` ends with 1 or 3 where nothing is clear, and says so in words.
    @Test func asksTheCommand() throws {
        let (path, folder) = try command("[ \"$1\" = status ] && { printf 'next: mixed\\nnow: desktop\\nmore: text\\n'; echo trouble >&2; exit 3; }\n[ \"$1\" = console ] || { echo 'boot-mode: it did not work' >&2; exit 1; }\ntouch \"$0.done\"\n")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(source(path).status() == BootModeStatus(next: .mixed, now: .desktop))
        #expect(throws: BootModeError.failed("boot-mode: it did not work")) { try source(path).set(.desktop) }
        #expect(!FileManager.default.fileExists(atPath: path + ".done"))
        try source(path).set(.console)
        #expect(FileManager.default.fileExists(atPath: path + ".done"))
    }

    @Test func needsRoot() throws {
        let (path, folder) = try command("[ \"$1\" = status ] || exit 4\n")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(source(path).status() == BootModeStatus(next: .unknown, now: nil), "there, but says nothing")
        #expect(throws: BootModeError.needsRoot) { try source(path).set(.desktop) }
    }

    /// What others can change is never run as root, and is as if it were not there.
    @Test func onlyWhatBelongsToRoot() throws {
        let (path, folder) = try command("printf 'next: desktop\\nnow: desktop\\n'; touch \"$0.done\"\n")
        let files = FileManager.default, folderPath = folder.path(percentEncoded: false)
        defer { try? files.removeItem(at: folder) }
        #expect(SystemBootMode.isSafe(path, owner: getuid()) && !SystemBootMode.isSafe(path, owner: 0) && !SystemBootMode.isSafe(folderPath, owner: getuid()) && !SystemBootMode.isSafe(path + "2", owner: getuid()))
        #expect(SystemBootMode.isSafe("/usr/bin/true", owner: 0) && !SystemBootMode.isSafe("/etc/hosts", owner: 0) && !SystemBootMode.isSafe("/tmp", owner: 0))
        for (item, mode) in [(path, 0o775), (path, 0o757), (path, 0o644), (folderPath, 0o775), (folderPath, 0o777)] {
            let before = try #require(files.attributesOfItem(atPath: item)[.posixPermissions])
            try files.setAttributes([.posixPermissions: mode], ofItemAtPath: item)
            #expect(source(path).status() == BootModeStatus(next: .set(.desktop), now: nil, obstacle: .notSafe) && !SystemBootMode.isSafe(path, owner: getuid()), "\(item) \(String(mode, radix: 8))")
            #expect(throws: BootModeError.self) { try source(path).set(.desktop) }
            #expect(!files.fileExists(atPath: path + ".done"))
            try files.setAttributes([.posixPermissions: before], ofItemAtPath: item)
        }
        // The mode shows nothing of these.
        for (item, entry, isSafe) in [(path, "everyone allow write,append", false), (folderPath, "everyone allow add_file,delete_child", false), (folderPath, "everyone allow writesecurity", false),
                                      (path, "everyone allow read,execute", true), (path, "everyone deny write", true)] {
            #expect(CommandResult(of: "/bin/chmod", ["+a", entry, item])?.status == 0)
            #expect(SystemBootMode.isSafe(path, owner: getuid()) == isSafe, "\(entry)")
            #expect(CommandResult(of: "/bin/chmod", ["-N", item])?.status == 0)
            #expect(SystemBootMode.isSafe(path, owner: getuid()))
        }
        try files.createSymbolicLink(atPath: folderPath + "/link", withDestinationPath: path)
        #expect(!SystemBootMode.isSafe(folderPath + "/link", owner: getuid()))
    }

    /// The script that macOS runs after its question for the password. Here without that question, so it runs as this user.
    @Test func theQuestionForThePassword() throws {
        let (path, folder) = try command("[ \"$#\" = 1 ] && [ \"$1\" = console ] && { touch \"$0.done\"; exit 0; }\necho \"boot-mode: it did not work (yet)\" >&2; exit 1\n")
        defer { try? FileManager.default.removeItem(at: folder) }
        let prompt = "He said \"no\" & 'yes' \\ $(touch x)"
        let real = SystemBootMode.question([path, "console"], prompt)
        #expect(real.contains { $0.hasSuffix("with administrator privileges") } && Array(real.suffix(3)) == [prompt, path, "console"])
        func run(_ mode: BootMode) throws -> CommandResult {
            try #require(CommandResult(of: "/usr/bin/osascript", SystemBootMode.question([path, mode.rawValue], prompt).map { $0.replacing(" with administrator privileges", with: "") }))
        }
        #expect(try run(.console).status == 0 && FileManager.default.fileExists(atPath: path + ".done"))
        let refused = try run(.desktop)
        #expect(refused.status == 1 && SystemBootMode.reason(refused.error) == .failed("boot-mode: it did not work (yet)"))
        #expect(SystemBootMode.reason("0:88: execution error: User canceled. (-128)\n") == .cancelled)
        let two = CommandResult(of: "/usr/bin/osascript", ["-e", "do shell script \"echo one >&2; echo two >&2; exit 1\""])
        #expect(two.map { SystemBootMode.reason($0.error) } == .failed("one\ntwo"))
    }

    /// On whatever Mac the tests run: the ways to ask macOS work. The account's password is not tried here.
    @Test func thisMac() {
        #expect(SharingService.remoteLogin.isOn != nil && SharingService.screenSharing.isOn != nil)
        #expect(source("/nowhere/boot-mode").status() == nil, "this Mac has its desktop")
        #expect(!SystemBootMode.mayUseSSH("nobody of this name"))
        #expect(source("/nowhere").concerns(for: nil, triesPassword: true).contains(.unknownUser))
        #expect([0, 1].contains(CommandResult(of: "/usr/bin/fdesetup", ["isactive"])?.status))
        #expect(CommandResult(of: "/nowhere", []) == nil && CommandResult(of: "/bin/sh", ["-c", "kill -9 $$"])?.status == nil)
    }

    @Test func obstacles() {
        #expect(BootModeConcern.allCases.allSatisfy { $0.isObstacle(worksByHand: false) })
        // FileVault: what the display driver can do decides, and nothing else.
        for works in [false, true] {
            let status = BootModeStatus(output: "next: desktop\nnow: desktop\nkeyboard-next: on\nscreen: on\nfilevault: \(works ? "on" : "off")\n")
            #expect(status?.worksWithFileVault == works && status?.refusesConsole([.fileVault]) == !works && status?.standing([.fileVault, .noRemoteLogin]) == (works ? [.noRemoteLogin] : [.fileVault, .noRemoteLogin]))
            #expect(status?.refusesConsole([.fileVault, .noPassword]) == true)
        }
        #expect(BootModeConcern.allCases.filter { $0.isObstacle(worksByHand: true) } == [.noPassword, .unknownUser, .fileVault])
        for (keyboard, screen) in [(true, true), (true, false), (false, true), (false, false)] {
            let status = BootModeStatus(next: .set(.desktop), now: nil, hasKeyboard: keyboard, hasScreen: screen)
            #expect(status.worksByHand == (keyboard && screen) && status.isOffered == status.worksByHand && status.refusesConsole([]) != status.worksByHand)
            #expect(!BootModeStatus(next: .set(.console), now: nil, hasKeyboard: keyboard, hasScreen: screen).refusesConsole([.noRemoteLogin, .notAllowed]), "it is set already")
            #expect(BootModeStatus(next: .mixed, now: nil, hasKeyboard: keyboard, hasScreen: screen).refusesConsole([]) != (keyboard && screen))
        }
        for concern in BootModeConcern.allCases {
            #expect(BootModeStatus(next: .set(.console), now: .console, hasKeyboard: true).refusesConsole([concern]) == concern.isObstacle(worksByHand: true))
        }
        #expect(BootModeStatus(next: .set(.desktop), now: .console).isOffered, "only a restart is missing")
        for next in [BootModeStatus.Next.set(.console), .mixed, .unknown] { #expect(BootModeStatus(next: next, now: nil).isOffered) }
        #expect(BootModeStatus(next: .set(.desktop), now: nil, obstacle: .notSafe).isOffered)
    }

    @Test func byHand() {
        let lines = """
            sudo launchctl enable system/com.apple.WindowServer
            sudo launchctl enable system/com.apple.loginwindow
            sudo launchctl enable system/com.apple.logind
            sudo launchctl disable system/com.apple.getty
            sudo rm -f /Library/LaunchDaemons/boot-mode.keys.plist
            """
        #expect(SystemBootMode.wayBackByHand == lines && !SystemBootMode.wayBackMayDoubleKeys, "this Mac's loader says nothing of a keyboard")
        #expect(SystemBootMode.wayBackByHand(words: []) == lines)
        #expect(SystemBootMode.wayBackByHand(words: ["pitaya-text-47719F50", "pitaya-text"]) == lines + "\nsudo nvram -d pitaya-text-47719F50\nsudo nvram -d pitaya-text\nsudo nvram -s")
    }

    @Test func loader() {
        let group = Data("47719F50-5527-44A3-9F59-8170528D8C14\0".utf8), own = "pitaya-text-47719F50"
        func words(_ loader: [UInt8]?, _ settings: [String] = [], group: Data? = group) -> [String] {
            var chosen: [String: Any] = [:]
            chosen["pitaya-text"] = loader.map { Data($0) }
            chosen["apfs-preboot-uuid"] = group
            return SystemBootMode.words(chosen: chosen, settings: Dictionary(uniqueKeysWithValues: settings.map { ($0, Data("1".utf8)) }))
        }
        #expect(words([2, 0, 0, 0]) == [own] && words([1, 0, 0, 0]) == ["pitaya-text"])
        for bytes in [[0, 0, 0, 0], [0, 0, 0, 1], [0, 0, 0, 2], [3, 0, 0, 0], [2], [], [2, 0, 0, 0, 0]] as [[UInt8]] { #expect(words(bytes).isEmpty) }
        #expect(words(nil).isEmpty && words(nil, [own, "pitaya-text", "pitaya-text-00000000"]) == [own, "pitaya-text"], "what is left, but not another macOS's")
        for other in [nil, Data(), Data("4771".utf8), Data("4771 F50-".utf8)] as [Data?] { #expect(words([2, 0, 0, 0], group: other).isEmpty) }
    }

    /// The command says its own words for the keyboard, and the app looks for the same.
    @Test func sameWords() throws {
        let script = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "boot-mode/boot-mode"), encoding: .utf8)
        for word in ["pitaya-text", "com.apple.getty", "keyboard-next: ", "screen: ", "autologin: ", "boot-mode.keys.plist"] + BootModeStatus.windowServices { #expect(script.contains(word), "\(word)") }
    }

    /// What was set stays without the command.
    @Test func macOSsOwnList() {
        func status(_ lines: String...) -> BootModeStatus? { BootModeStatus(disabled: "\n\tdisabled services = {\n" + lines.map { "\t\t\($0)\n" }.joined() + "\t}\n", obstacle: .missing) }
        let windows = "\"com.apple.WindowServer\" =>", login = "\"com.apple.loginwindow\" =>", opener = "\"com.apple.logind\" =>", text = "\"com.apple.getty\" =>"
        #expect(status()?.next == .set(.desktop) && status(windows + " enabled", login + " enabled", opener + " enabled", text + " disabled")?.next == .set(.desktop))
        #expect(status(text + " enabled")?.next == .set(.desktop), "somebody's own, on a serial port")
        #expect(status(windows + " disabled", login + " disabled", opener + " disabled", text + " enabled") == BootModeStatus(next: .set(.console), now: nil, obstacle: .missing))
        #expect(status(windows + " true", login + " true", opener + " true", text + " false")?.next == .set(.console))
        #expect(status(windows + " disabled")?.next == .mixed && status(windows + " disabled", login + " false")?.next == .mixed)
        #expect(status(opener + " disabled")?.next == .mixed, "without it no login window comes")
        #expect(status(windows + " disabled", login + " disabled", opener + " disabled")?.next == .mixed, "neither of the two")
        #expect(BootModeStatus(disabled: "Could not contact launchd", obstacle: .missing) == nil)
    }
}
