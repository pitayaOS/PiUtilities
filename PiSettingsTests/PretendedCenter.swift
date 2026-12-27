// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Synchronization
import UserNotifications

/// Stands in for macOS's notification center, with somebody who answers when the test lets them.
final class PretendedCenter: NotificationSender {
    struct State {
        var status = UNAuthorizationStatus.notDetermined
        var answer = UNAuthorizationStatus.authorized
        var questions = 0
        var isOpen = false
        var added: [String] = []
        /// What can still be seen, and its title.
        var shown: [String: String] = [:]
        var removed: [String] = []
        var categories: [String: [String]] = [:]
    }

    let state = Mutex(State())

    func begin(delegate: any UNUserNotificationCenterDelegate, categories: Set<UNNotificationCategory>) {
        let names = Dictionary(uniqueKeysWithValues: categories.map { ($0.identifier, $0.actions.map(\.title)) })
        state.withLock { $0.categories = names }
    }

    /// As macOS 26.5: while the question is open, it says "denied".
    func status() async -> UNAuthorizationStatus { state.withLock { $0.isOpen ? .denied : $0.status } }

    func ask() async {
        state.withLock { ($0.questions, $0.isOpen) = ($0.questions + 1, true) }
        while state.withLock({ $0.isOpen }) { try? await Task.sleep(for: .milliseconds(1)) }
    }

    func answer(_ status: UNAuthorizationStatus) { state.withLock { ($0.status, $0.isOpen) = (status, false) } }

    func add(_ request: UNNotificationRequest) {
        let (id, title) = (request.identifier, request.content.title)
        state.withLock { if $0.status == .authorized { $0.added.append(id); $0.shown[id] = title } }
    }

    func remove(_ identifier: String) { state.withLock { $0.removed.append(identifier); $0.shown[identifier] = nil } }
}
