// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Observation
import PiKit
import UserNotifications

/// Sends the notifications. macOS asks for permission when the first one is due, and not before: only then somebody knows what for.
@Observable
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    enum Permission {
        case allowed
        /// Nothing has been due yet.
        case notAsked
        /// macOS has asked, and nobody has answered yet.
        case asked
        /// Turned off in System Settings, or by the answer.
        case denied

        /// While its question is open, macOS already says "denied" (seen on 26.5).
        init(_ status: UNAuthorizationStatus, isAsking: Bool) {
            self = switch status {
            case .denied, .notDetermined: isAsking ? .asked : status == .denied ? .denied : .notAsked
            default: .allowed
            }
        }
    }

    /// What somebody chose in a notification.
    enum Choice: Hashable {
        case open(Pane?), restartWiFi, muteWiFi

        init(notification: String, action: String) {
            self = switch (notification, action) {
            case (Notifier.wifi, Notifier.restartAction): .restartWiFi
            case (Notifier.wifi, Notifier.muteAction): .muteWiFi
            case (Notifier.wifi, _): .open(.wifi)
            default: .open(BoardAlert(rawValue: String(notification.dropFirst(Notifier.prefix.count)))?.pane)
            }
        }
    }

    private(set) var permission = Permission.allowed
    /// Whether an alert still lasts.
    @ObservationIgnored var isActive: (BoardAlert) -> Bool = { _ in true }
    /// Whether the hint for Wi-Fi still holds.
    @ObservationIgnored var isWiFiHintActive: () -> Bool = { true }
    @ObservationIgnored private let center: any NotificationSender
    @ObservationIgnored private let choose: (Choice) -> Void
    @ObservationIgnored private var question: Task<Void, Never>?
    @ObservationIgnored private var isStarted = false
    private nonisolated static let prefix = "alert.", wifi = "wifi", restartAction = "wifi.restart", muteAction = "wifi.mute"

    init(center: any NotificationSender = SystemNotifications(), choose: @escaping (Choice) -> Void) {
        self.center = center
        self.choose = choose
    }

    func start() {
        isStarted = true
        center.begin(delegate: self, categories: [UNNotificationCategory(identifier: Self.wifi, actions: [
            UNNotificationAction(identifier: Self.restartAction, title: String(localized: "Restart Wi-Fi")),
            UNNotificationAction(identifier: Self.muteAction, title: String(localized: "Don't Show Again")),
        ], intentIdentifiers: [])])
        Task { await refresh() }
    }

    func refresh() async {
        guard isStarted else {
            return                  // on a Mac that is no Raspberry Pi nobody is asked for permission
        }
        let status = await center.status()
        let permission = Permission(status, isAsking: question != nil)
        if self.permission != permission { self.permission = permission }
    }

    func deliver(_ alert: BoardAlert, reading: BoardReading) {
        let content = UNMutableNotificationContent()
        content.title = alert.notificationTitle
        content.body = alert.notificationText(reading)
        content.sound = .default
        // One identifier for each alert: a new one takes the place of the old.
        send(content, as: Self.prefix + alert.rawValue) { [weak self] in self?.isActive(alert) ?? false }
    }

    func deliverWiFiHint() {
        let content = UNMutableNotificationContent()
        content.title = Wording.wifiHintTitle
        content.body = Wording.wifiHintNotification
        content.categoryIdentifier = Self.wifi
        // Without a sound: nothing is in danger.
        send(content, as: Self.wifi) { [weak self] in self?.isWiFiHintActive() ?? false }
    }

    func removeWiFiHint() {
        center.remove(Self.wifi)
    }

    private func send(_ content: UNNotificationContent, as identifier: String, if isStillDue: @escaping () -> Bool) {
        Task {
            // The answer may take hours.
            if await hasAsked(), !isStillDue() {
                return
            }
            center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
    }

    /// Asks for permission if nobody has been asked yet, and waits for the answer. Gives whether it had to wait.
    private func hasAsked() async -> Bool {
        if question == nil {
            guard await center.status() == .notDetermined else {
                return false
            }
        }
        // Another one may have begun to ask meanwhile.
        let question = question ?? Task { await center.ask() }
        self.question = question
        await refresh()
        await question.value
        self.question = nil
        await refresh()
        return true
    }

    // Also while the app is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let (notification, action) = (response.notification.request.identifier, response.actionIdentifier)
        await MainActor.run { choose(Choice(notification: notification, action: action)) }
    }
}

/// macOS's part of it. In the tests something else stands in for it: without an app there is no notification center.
protocol NotificationSender: Sendable {
    func begin(delegate: any UNUserNotificationCenterDelegate, categories: Set<UNNotificationCategory>)
    func status() async -> UNAuthorizationStatus
    /// Returns when somebody has answered.
    func ask() async
    func add(_ request: UNNotificationRequest)
    func remove(_ identifier: String)
}

struct SystemNotifications: NotificationSender {
    func begin(delegate: any UNUserNotificationCenterDelegate, categories: Set<UNNotificationCategory>) {
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        center.setNotificationCategories(categories)
    }

    func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func ask() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func add(_ request: UNNotificationRequest) {
        UNUserNotificationCenter.current().add(request)
    }

    func remove(_ identifier: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}
