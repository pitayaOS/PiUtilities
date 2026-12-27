// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One line for each thing that a client cannot be told in pigpio's words. The same line comes once a second at most: a script may ask for the same thing in a loop.
final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private let print: (String) -> Void
    private var last = "", lastTime = UInt64(0)

    init(print: @escaping (String) -> Void) { self.print = print }

    func callAsFunction(_ text: String) {
        lock.withLock {
            guard text != last || now() - lastTime > 1_000_000 else { return }
            (last, lastTime) = (text, now())
            print(text)
        }
    }

    /// For a file or standard error, with the time. A file of the server's own begins anew when it is large: a script may get a new error a thousand times a second, for weeks.
    static func lines(to file: Int32, limit: Int64? = nil) -> Log {
        Log { text in
            var time = time(nil), parts = tm()
            localtime_r(&time, &parts)
            let stamp = String(unsafeUninitializedCapacity: 32) { buffer in
                buffer.withMemoryRebound(to: CChar.self) { strftime($0.baseAddress!, $0.count, "%Y-%m-%d %H:%M:%S", &parts) }
            }
            let line = Array("\(stamp) \(text)\n".utf8)
            var state = stat()
            if let limit, fstat(file, &state) == 0, state.st_mode & S_IFMT == S_IFREG, state.st_size > limit { ftruncate(file, 0) }
            _ = Darwin.write(file, line, line.count)
        }
    }
}
