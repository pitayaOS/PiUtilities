// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import PiKit
import Testing

struct BootloaderEditorTests {
    @Test func orders() throws {
        let codes = [([BootOrder.Step.nvme, .sdCard, .usbDrive], 0xf416), ([.nvme, .usbDrive, .sdCard], 0xf146), ([.sdCard, .nvme, .usbDrive], 0xf461), ([.sdCard, .usbDrive, .nvme], 0xf641), ([.usbDrive, .sdCard, .nvme], 0xf614), ([.usbDrive, .nvme, .sdCard], 0xf164)] as [([BootOrder.Step], UInt32)]
        for (drives, code) in codes {
            let order = try #require(BootloaderChange.Order(drives))
            #expect(order.rawValue == code && BootOrder(code: code).tried == drives && BootOrder(code: code).startsAgain)
        }
        for drives in [[], [.nvme], [.nvme, .nvme, .sdCard], [.nvme, .sdCard, .network], [.nvme, .sdCard, .usbDrive, .nvme]] as [[BootOrder.Step]] { #expect(BootloaderChange.Order(drives) == nil) }
    }

    /// The commands and the app are updated separately. The file is the one that the build puts beside the commands.
    @Test func whatTheCommandsCanDo() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "raspi-config/VERSION")
        #expect(try SystemBootloaderEditor.interface(of: String(contentsOf: file, encoding: .utf8)) == SystemBootloaderEditor.interface)
        #expect(SystemBootloaderEditor.interface(of: "9.0.0\n12\nmore\n") == 12)
        for text in [nil, "", "1.0.0", "1.0.0\n", "1.0.0\nx\n"] { #expect(SystemBootloaderEditor.interface(of: text) == nil) }
    }

    @Test func versions() {
        func list(_ names: String...) -> Data { Data(("[" + names.map { "{\"name\": \"\($0)\", \"size\": 1}" }.joined(separator: ", ") + "]").utf8) }
        #expect(SystemBootloaderEditor.newest(in: list("pieeprom-2026-12-02.bin", "pieeprom-2026-09-25.bin", "recovery.bin", "pieeprom-2027-13.bin")) == "2026-12-02")
        #expect(SystemBootloaderEditor.newest(in: list("recovery.bin")) == nil && SystemBootloaderEditor.newest(in: Data("<html>".utf8)) == nil)
        #expect(SystemBootloaderEditor.release(nil) == "default" && SystemBootloaderEditor.release("X=1\nFIRMWARE_RELEASE_STATUS=\"latest\"\n") == "latest" && SystemBootloaderEditor.release("# FIRMWARE_RELEASE_STATUS=\"latest\"") == "default")
    }

    /// What root's shell does, with stand-ins for the three commands: the change goes in as words, what waits is the base, and the settings are printed nowhere.
    @Test(arguments: [("", "BOOT_ORDER=0xf461\n# mine\n"), ("BOOT_ORDER=0xf164\n", "BOOT_ORDER=0xf164\n")]) func asRoot(waiting: String, base: String) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "editor-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let place = folder.path(percentEncoded: false)
        for (name, text) in ["config": "case \"$1\" in --apply) cat \"$2\" > \(place)/applied; echo \"$3\" >> \(place)/applied; cat \"$2\" ;; *) printf 'BOOT_ORDER=0xf461\\n# mine\\n' ;; esac",
                             "update": "case \"$1\" in -P) printf '\(waiting.replacing("\n", with: "\\n"))' ;; -L) echo /an/image ;; esac", "helper": "echo \"$*\"; cat"] {
            try "#!/bin/sh\n\(text)\n".write(toFile: place + "/" + name, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place + "/" + name)
        }
        let script = [(SystemBootloaderEditor.update, "update"), (SystemBootloaderEditor.config, "config"), (SystemBootloaderEditor.helper, "helper")].reduce(SystemBootloaderEditor.applying) { $0.replacing($1.0, with: place + "/" + $1.1) }
        let change = BootloaderChange.startFrom(try #require(BootloaderChange.Order([.nvme, .sdCard, .usbDrive])))
        let result = CommandResult(of: "/bin/sh", ["-c", script, "sh"] + change.words)
        #expect(result?.status == 0 && result?.output == "" && result?.error == "")
        #expect(try String(contentsOfFile: place + "/applied", encoding: .utf8) == "eeprom-change order 0xf416\n" + base + "/an/image\n")
        // Whatever goes wrong on the way, nothing is applied.
        try FileManager.default.removeItem(atPath: place + "/applied")
        for name in ["helper", "update"] {
            try "#!/bin/sh\necho no >&2; exit 1\n".write(toFile: place + "/" + name, atomically: false, encoding: .utf8)
            #expect(CommandResult(of: "/bin/sh", ["-c", script, "sh"] + change.words)?.status == 1 && !FileManager.default.fileExists(atPath: place + "/applied"))
        }
    }

    @Test func changesAsWords() throws {
        for code in [0xf416, 0xf146, 0xf461, 0xf641, 0xf614, 0xf164] as [UInt32] {
            let words = ["order", "0x" + String(code, radix: 16)]
            #expect(BootloaderChange(words: words)?.words == words)
        }
        for words in [["network-install", "0"], ["network-install", "1"], ["after-shutdown", "0"], ["after-shutdown", "1"]] { #expect(BootloaderChange(words: words)?.words == words) }
        for words in [[], ["order"], ["order", "0xf41"], ["order", "0x461"], ["order", "0xf4161"], ["order", "0xf416; reboot"], ["after-shutdown", "2"], ["else", "1"], ["order", "0xf416", "x"]] { #expect(BootloaderChange(words: words) == nil) }
    }

    /// Shown with what the driver hides, and still changed in one line only. Without the word for it nothing hidden is allowed.
    @Test func hiddenLinesInWhatIsShown() throws {
        let change = BootloaderChange.startFrom(try #require(BootloaderChange.Order([.nvme, .sdCard, .usbDrive]))), pi = BootloaderChange.Circumstances(model: .pi5, startDrive: .nvme, usesSecureBoot: nil)
        let text = "#hidden\n[all]\nTFTP_IP=hidden\n\nBOOT_ORDER=0xf461\n"
        #expect(try change.applied(to: .init(text: text), on: pi, isFiltered: true) == text.replacing("0xf461", with: "0xf416"))
        #expect(throws: BootloaderChange.Refusal.hiddenLine) { try change.applied(to: .init(text: text), on: pi) }
        #expect(try change.applied(to: .init(text: text.replacing("#hidden", with: "# mine").replacing("TFTP_IP=hidden", with: "TFTP_IP=192.0.2.1")), on: pi).hasPrefix("# mine\n[all]\nTFTP_IP=192.0.2.1\n\nBOOT_ORDER=0xf416\n"))
    }

    /// The file that both scripts read as root is no program, but nobody else may be able to change it either.
    @Test func theSharedFile() throws {
        let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "shared-\(UUID())"), path = file.path(percentEncoded: false).replacing(/^\/var\//, with: "/private/var/")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for (mode, isSafe, isProgram) in [(0o644, true, false), (0o755, true, true), (0o664, false, false), (0o646, false, false)] {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
            #expect(SystemBootMode.isSafe(path, owner: getuid(), isProgram: false) == isSafe && SystemBootMode.isSafe(path, owner: getuid()) == isProgram)
        }
    }

    @Test func outcomes() {
        let request = BootloaderRequest(settings: "A=1\n", oldSettings: "A=0", oldVersion: "2026-12-02", started: 1)
        func outcome(_ text: String, _ day: String = "2026/12/02", started: Int = 2) -> BootloaderRequest.Outcome { request.outcome(started: started, reading: .init(config: text, isCut: false, version: day + " 00:00:00")) }
        #expect(outcome("A=0", started: 1) == .waiting && outcome("A=1") == .done && outcome("A=0\n\n") == .notDone && outcome("A=2") == .different && outcome("A=1", "2026/11/29") == .different)
        #expect(BootloaderRequest.systemStart > 1_700_000_000)
    }
}
