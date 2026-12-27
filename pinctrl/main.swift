// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
#if DEBUG
import PiHeader.Simulation

// Only for work on a Mac: a header in memory, which is gone when the tool ends.
if ProcessInfo.processInfo.environment["PINCTRL_SIMULATE"] != nil {
    sim_start()
}
#endif

let tool = Tool(print: { fputs($0, stdout) }, complain: { fputs($0, stderr) })
// `poll` goes on for ever, and who reads it through a pipe wants to see each line at once.
if CommandLine.arguments.contains("poll") { setvbuf(stdout, nil, _IOLBF, 0) }
exit(tool.run(Array(CommandLine.arguments.dropFirst())))
