// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import IOKit

/// `show-text-console`: asks the display driver for the screen, for the kernel's text. `boot-mode` does it as root before it draws the login.
///
/// With FileVault, macOS's window system draws the page for the password before a start with the text console goes on. Its last picture would stay on the screen, and the login would run unseen behind it.
struct TextScreen {
    /// One connector for a display. The driver has a service for each, and the kernel's text is at one of them.
    struct Port {
        /// The driver says that it can do it here.
        var isSupported: Bool
        /// What the driver answers.
        var ask: () -> IOReturn
    }

    var ports: () -> [Port] = Self.published

    static let done: Int32 = 0
    /// EX_TEMPFAIL: the window system has not gone yet, or the display did not answer just then. It makes sense to ask again.
    static let notYet: Int32 = 75

    func run() -> ToolResult {
        let answers = ports().filter(\.isSupported).map { $0.ask() }
        if answers.contains(kIOReturnSuccess) {
            return ToolResult(status: Self.done)
        }
        if answers.contains(where: { [kIOReturnBusy, kIOReturnNotReady].contains($0) }) {
            return ToolResult(error: "raspi-config: the screen is still in use, or the display does not answer\n", status: Self.notYet)
        }
        if answers.contains(kIOReturnNotPrivileged) {
            return ToolResult(error: "raspi-config: it needs root\n", status: Tool.needsRoot)
        }
        return ToolResult(error: "raspi-config: the display driver cannot give the screen to the text console\n", status: Tool.notHere)
    }

    private static func published() -> [Port] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("BroadcomBCM2712Display"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var all: [Port] = []
        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            // The command ends right after this, so nothing is released.
            let isSupported = IORegistryEntryCreateCFProperty(service, "Text Console Supported" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool == true
            all.append(Port(isSupported: isSupported) { IORegistryEntrySetCFProperty(service, "Text Console" as CFString, kCFBooleanTrue) })
        }
        return all
    }
}
