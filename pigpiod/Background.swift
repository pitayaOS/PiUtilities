// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The server goes on when the command has ended, as people know it: "pigpiod; python3 script.py". It starts itself anew, as the header's library does not go along with fork().
enum Background {
    /// The log's size in bytes
    static let room: Int64 = 1 << 20
    private static let mark = "PIGPIOD_IN_BACKGROUND", descriptor: Int32 = 3

    static var isHere: Bool { ProcessInfo.processInfo.environment[mark] != nil }

    static var logFile: String { (geteuid() == 0 ? "" : NSHomeDirectory()) + "/Library/Logs/pigpiod.log" }

    /// Gives the exit status, when the server is ready or has failed.
    static func start() -> Int32 {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0, let program = Bundle.main.executablePath else { return failed("it cannot start itself in the background. Use -g") }
        try? FileManager.default.createDirectory(atPath: (logFile as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // It begins anew when it is large.
        let isLarge = ((try? FileManager.default.attributesOfItem(atPath: logFile))?[.size] as? Int64 ?? 0) > room
        let log = open(logFile, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | (isLarge ? O_TRUNC : 0), 0o644)
        guard log >= 0 else { return failed("\(logFile) cannot be written: \(String(cString: strerror(errno)))") }

        var files: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&files)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&files)
            posix_spawnattr_destroy(&attributes)
        }
        // Without its terminal, and without what else the command had open.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
        for (from, to) in [(log, Int32(1)), (log, 2), (ends[1], descriptor)] { posix_spawn_file_actions_adddup2(&files, from, to) }
        posix_spawn_file_actions_addchdir(&files, "/")

        let arguments = CommandLine.arguments.map { strdup($0) } + [nil]
        let environment = (ProcessInfo.processInfo.environment.map { "\($0)=\($1)" } + [mark + "=1"]).map { strdup($0) } + [nil]
        var process: pid_t = 0
        let error = posix_spawn(&process, program, &files, &attributes, arguments, environment)
        close(ends[1])
        guard error == 0 else { return failed(String(cString: strerror(error))) }
        // One byte says that it is ready, anything else is what went wrong. If it ends without a word, the log may know.
        let answer = String(decoding: FileHandle(fileDescriptor: ends[0]).readDataToEndOfFile(), as: UTF8.self)
        return answer == "+" ? 0 : failed(answer.isEmpty ? "it ended at once. See \(logFile)" : answer)
    }

    static func tellReady(_ problem: String? = nil) {
        guard isHere else { return }
        let answer = Array((problem ?? "+").utf8)
        _ = write(descriptor, answer, answer.count)
        close(descriptor)
    }

    private static func failed(_ message: String) -> Int32 {
        fputs("pigpiod: \(message)\n", stderr)
        return 1
    }
}
