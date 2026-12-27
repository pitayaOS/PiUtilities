// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit

/// Some tests expect a Mac that is none.
nonisolated let isOnRaspberryPi = (try? SystemBoard().identity()) != nil

/// Settings of a test's own, gone with it. In the temporary folder, as macOS leaves an empty file behind for each.
final class TestDefaults {
    let name = FileManager.default.temporaryDirectory.appending(path: "io.xcr.PiSettingsTests.\(UUID().uuidString)").path(percentEncoded: false)
    lazy var values = UserDefaults(suiteName: name)!
    deinit { UserDefaults.standard.removePersistentDomain(forName: name) }
}
