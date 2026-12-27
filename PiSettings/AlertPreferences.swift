// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import PiKit

/// Which alerts the user wants a notification for. All of them, unless they say otherwise.
@Observable
final class AlertPreferences {
    private var off: Set<BoardAlert>
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "AlertsOff"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        off = Set((defaults.stringArray(forKey: Self.key) ?? []).compactMap(BoardAlert.init))
    }

    func isOn(_ alert: BoardAlert) -> Bool {
        !off.contains(alert)
    }

    subscript(alert: BoardAlert) -> Bool {
        get { isOn(alert) }
        set {
            if newValue { off.remove(alert) } else { off.insert(alert) }
            defaults.set(off.map(\.rawValue).sorted(), forKey: Self.key)
        }
    }
}
