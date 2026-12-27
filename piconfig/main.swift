// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit

var tool = Tool(board: SystemBoard(), mac: SystemMac(), bootMode: SystemBootMode(access: .own))
#if DEBUG
// Only for work on a Mac: a release build never gives answers that are not true.
if ProcessInfo.processInfo.environment["PICONFIG_SIMULATE"] != nil {
    tool = Tool(board: SimulatedBoard(), mac: SimulatedMac(), bootMode: SimulatedBootMode(), isRoot: true)
}
#endif

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty, isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 {
    let menu = Menu(tool: tool, read: { readLine() }, write: { print($0, terminator: ""); fflush(stdout) }, restart: {
        #if DEBUG
        if ProcessInfo.processInfo.environment["PICONFIG_SIMULATE"] != nil { print("(simulated: no restart)"); return }
        #endif
        let shutdown = Process()
        shutdown.executableURL = URL(filePath: "/sbin/shutdown")
        shutdown.arguments = ["-r", "now"]
        guard (try? shutdown.run()) != nil else {
            print("macOS did not restart.")
            return
        }
        shutdown.waitUntilExit()
    })
    if menu.run() { exit(0) }
}
let result = tool.run(arguments)
fputs(result.output, stdout)
fputs(result.error, stderr)
exit(result.status)
