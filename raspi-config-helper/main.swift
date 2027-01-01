// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit

// What the script raspi-config can't do itself: the boxes of whiptail, the answers of the drivers, and the settings that only a program can change.
var tool = Tool(board: SystemBoard(), mac: SystemMac(), bootMode: SystemBootMode(access: .own))
#if DEBUG
// Only for work on a Mac: a release build never gives answers that are not true.
if ProcessInfo.processInfo.environment["RASPI_CONFIG_SIMULATE"] != nil {
    tool = Tool(board: SimulatedBoard(), mac: SimulatedMac(), bootMode: SimulatedBootMode(), isRoot: true)
}
#endif

func eepromConfig(_ board: any BoardSource) -> EEPROMConfig {
    func start(_ words: [String], output: Pipe) -> Process? {
        let process = Process()
        process.executableURL = URL(filePath: words[0])
        process.arguments = Array(words.dropFirst())
        process.standardOutput = output
        return (try? process.run()).map { process }
    }
    return EEPROMConfig(settings: { BootloaderFacts.settings(board, isRoot: geteuid() == 0) }, run: { words in
        // Not a Process: that one gets a process group of its own, and an editor in it no keys.
        var pid: pid_t = 0, status: Int32 = 0
        var list: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { list.forEach { free($0) } }
        guard posix_spawn(&pid, words[0], nil, nil, &list, environ) == 0 else { return 127 }
        while waitpid(pid, &status, 0) < 0 { guard errno == EINTR else { return 127 } }
        return status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
    }, output: { words in
        let pipe = Pipe()
        guard let process = start(words, output: pipe) else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }, isRoot: geteuid() == 0, isRaspberryPi: (try? board.identity())?.modelIdentifier.hasPrefix("RaspberryPi") == true,
       editor: ProcessInfo.processInfo.environment["EDITOR"].flatMap { $0.isEmpty ? nil : $0 } ?? "nano")
}

var config = eepromConfig(tool.board)
#if DEBUG
if let update = ProcessInfo.processInfo.environment["RASPI_CONFIG_SIMULATED_UPDATE"] { (config.isRoot, config.isRaspberryPi, config.update) = (true, true, update) }
#endif

let arguments = Array(CommandLine.arguments.dropFirst())
let result: ToolResult = if arguments.first == "whiptail" {
    Whiptail(Array(arguments.dropFirst()))?.run() ?? ToolResult(error: "raspi-config: whiptail was called in a way that it does not know\n", status: 255)
} else if arguments == ["show-text-console"] {
    TextScreen().run()
} else if arguments.first == "rpi-eeprom-config" {
    config.run(Array(arguments.dropFirst()))
} else if let answer = BootloaderFacts.run(arguments, board: tool.board) {
    answer
} else if let word = arguments.first, let answer = Person.run(word, arguments.dropFirst().first) {
    answer
} else {
    tool.run(arguments)
}
fputs(result.output, stdout)
fputs(result.error, stderr)
exit(result.status)
