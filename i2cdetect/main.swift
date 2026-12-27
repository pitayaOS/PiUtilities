// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
#if DEBUG
import PiHeader.Simulation

// Only for work on a Mac: a header in memory, with a display and a sensor on its bus.
if ProcessInfo.processInfo.environment["I2CDETECT_SIMULATE"] != nil {
    sim_start()
    sim_i2c_add(0x3c, 32)
    sim_i2c_add(0x76, 32)
}
#endif

let tool = Tool(print: { fputs($0, stdout) }, complain: { fputs($0, stderr) }, answer: { readLine() })
exit(tool.run(Array(CommandLine.arguments.dropFirst())))
