// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Observation
import PiKit

/// The panes of the window.
enum Pane: String, CaseIterable, Hashable {
    case overview, power, cooling, speed, wifi, startup, pins, general, notifications

    var title: String {
        switch self {
        case .overview: String(localized: "Overview")
        case .power: String(localized: "Power")
        case .cooling: String(localized: "Cooling")
        case .speed: String(localized: "Speed")
        case .wifi: String(localized: "Wi-Fi")
        case .startup: String(localized: "Startup")
        case .pins: String(localized: "Pins")
        case .general: String(localized: "General")
        case .notifications: String(localized: "Notifications")
        }
    }

    /// What it shows of the board besides temperature, throttling and the fan. Nothing else is asked for.
    var parts: Board.Parts {
        switch self {
        case .overview, .speed: .processor
        case .power: .power
        case .cooling, .wifi, .startup, .pins, .general, .notifications: .summary
        }
    }
}

/// Which pane is shown, and those before and after it, for the two arrows.
@Observable
final class Navigation {
    private(set) var pane: Pane
    private var back: [Pane] = []
    private var forward: [Pane] = []

    init(pane: Pane = .overview) {
        self.pane = pane
    }

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    func show(_ next: Pane) {
        guard next != pane else {
            return
        }
        back.append(pane)
        forward = []
        pane = next
    }

    func goBack() {
        guard let last = back.popLast() else {
            return
        }
        forward.append(pane)
        pane = last
    }

    func goForward() {
        guard let next = forward.popLast() else {
            return
        }
        back.append(pane)
        pane = next
    }
}

extension BoardAlert {
    /// Where the window shows more about it.
    var pane: Pane {
        switch self {
        case .undervoltage: .power
        case .heat: .cooling
        case .throttling: .speed
        }
    }
}
