// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/// The wires between the page "Wi-Fi" and its notification.
extension WiFiController {
    /// From now on the hint comes as a notification, too, and goes with the restart of the chip.
    func tell(through notifier: Notifier) {
        // The one belongs to the other for as long as the app runs, but not longer.
        notifier.isWiFiHintActive = { [weak self] in self?.mayBeSlow ?? false }
        tell = { [weak notifier] in notifier?.deliverWiFiHint() }
        takeBack = { [weak notifier] in notifier?.removeWiFiHint() }
    }

    /// What somebody chose in a notification, also in one of another kind. `open` shows the window with this page, or as it was.
    func follow(_ choice: Notifier.Choice, open: @escaping (Pane?) -> Void) {
        switch choice {
        case .open(let pane): open(pane)
        case .muteWiFi: notifies = false
        case .restartWiFi:
            Task {
                // Nobody would hear otherwise that nothing happens.
                if await !restartNow() { open(.wifi) }
            }
        }
    }
}
