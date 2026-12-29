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

    @Test func versions() {
        func list(_ names: String...) -> Data { Data(("[" + names.map { "{\"name\": \"\($0)\", \"size\": 1}" }.joined(separator: ", ") + "]").utf8) }
        #expect(SystemBootloaderEditor.newest(in: list("pieeprom-2026-12-02.bin", "pieeprom-2026-09-25.bin", "recovery.bin", "pieeprom-2027-13.bin")) == "2026-12-02")
        #expect(SystemBootloaderEditor.newest(in: list("recovery.bin")) == nil && SystemBootloaderEditor.newest(in: Data("<html>".utf8)) == nil)
        #expect(SystemBootloaderEditor.release(nil) == "default" && SystemBootloaderEditor.release("X=1\nFIRMWARE_RELEASE_STATUS=\"latest\"\n") == "latest" && SystemBootloaderEditor.release("# FIRMWARE_RELEASE_STATUS=\"latest\"") == "default")
    }

    /// The text that root's shell gets is the settings' own, whatever is in it. `/bin/echo` stands for both commands.
    @Test func settingsAsAnArgument() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "editor-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = folder.appending(path: "config"), update = folder.appending(path: "update")
        try "#!/bin/sh\n/bin/cat \"$2\"; echo \"image=$3\"\n".write(to: config, atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho /an/image\n".write(to: update, atomically: true, encoding: .utf8)
        for file in [config, update] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path(percentEncoded: false)) }
        let script = SystemBootloaderEditor.applying.replacing(SystemBootloaderEditor.update, with: update.path(percentEncoded: false)).replacing(SystemBootloaderEditor.config, with: config.path(percentEncoded: false))
        let text = "[all]\nX='$(id)' \\n %s \"\n"
        let result = CommandResult(of: "/bin/sh", ["-c", script, "sh", text])
        #expect(result?.output == text + "image=/an/image\n" && result?.status == 0)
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
