// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import IOKit
import Testing

struct TextScreenTests {
    @Test func answers() {
        func status(_ ports: (Bool, IOReturn)...) -> Int32 {
            TextScreen { ports.map { port in .init(isSupported: port.0) { port.1 } } }.run().status
        }
        #expect(status((true, kIOReturnSuccess)) == 0)
        #expect(status((true, kIOReturnBusy)) == 75 && status((true, kIOReturnNotReady)) == 75, "it makes sense to ask again")
        #expect(status((true, kIOReturnNotPrivileged)) == 77)
        #expect(status((true, kIOReturnUnsupported)) == 69 && status((true, kIOReturnError)) == 69 && status() == 69)
        // One service for each connector: the first one may be the wrong one.
        #expect(status((false, kIOReturnUnsupported), (true, kIOReturnSuccess)) == 0 && status((false, kIOReturnUnsupported), (true, kIOReturnBusy)) == 75)
    }

    @Test func asksOnlyWhereItIsSupported() {
        var asked: [Int] = []
        let screen = TextScreen { (0 ..< 3).map { index in .init(isSupported: index == 1) { asked.append(index); return kIOReturnSuccess } } }
        #expect(screen.run() == ToolResult(status: 0) && asked == [1])
    }

    /// This Mac has no such driver, so nothing can change here.
    @Test func withoutTheDriver() {
        #expect(TextScreen().run().status == 69)
    }
}
