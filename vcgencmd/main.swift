// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit

var source: any BoardSource = SystemBoard()
#if DEBUG
// Only for work on a Mac: a release build never answers with values that nobody has measured.
if ProcessInfo.processInfo.environment["VCGENCMD_SIMULATE"] != nil {
    source = SimulatedBoard()
}
#endif

let result = Tool(source: source).run(Array(CommandLine.arguments.dropFirst()))
fputs(result.output, stdout)
fputs(result.error, stderr)
exit(result.status)
