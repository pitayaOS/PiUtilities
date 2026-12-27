// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit
import Testing
import UserNotifications

struct NotifierTests {
    private let center = PretendedCenter()
    private func until(_ isTrue: () -> Bool) async throws { while !isTrue() { try await Task.sleep(for: .milliseconds(1)) } }
    private var now: PretendedCenter.State { center.state.withLock { $0 } }

    private func started() async throws -> Notifier {
        let notifier = Notifier(center: center) { _ in }
        notifier.start()
        await notifier.refresh()
        return notifier
    }

    /// Only when the first notification is due.
    @Test(.timeLimit(.minutes(1))) func asksWhenItIsDue() async throws {
        let notifier = try await started()
        #expect(now.questions == 0 && notifier.permission == .notAsked && now.categories == ["wifi": ["Restart Wi-Fi", "Don't Show Again"]])
        notifier.deliverWiFiHint()
        try await until { now.isOpen && notifier.permission == .asked }
        notifier.deliver(.undervoltage, reading: BoardReading())
        #expect(now.added.isEmpty)
        center.answer(.authorized)
        try await until { now.added.count == 2 }
        #expect(now.questions == 1 && Set(now.added) == ["wifi", "alert.undervoltage"])
        try await until { notifier.permission == .allowed }
        notifier.deliver(.heat, reading: BoardReading())
        try await until { now.added.count == 3 }
        #expect(now.questions == 1)
    }

    /// What is over when somebody answers is not told any more.
    @Test(.timeLimit(.minutes(1))) func overMeanwhile() async throws {
        let notifier = try await started()
        (notifier.isWiFiHintActive, notifier.isActive) = ({ false }, { $0 == .heat })
        notifier.deliverWiFiHint()
        notifier.deliver(.undervoltage, reading: BoardReading())
        notifier.deliver(.heat, reading: BoardReading())
        try await until { now.isOpen }
        center.answer(.authorized)
        try await until { !now.added.isEmpty && notifier.permission == .allowed }
        try await Task.sleep(for: .milliseconds(50))
        #expect(now.added == ["alert.heat"])
    }

    @Test(.timeLimit(.minutes(1))) func refused() async throws {
        let notifier = try await started()
        notifier.deliverWiFiHint()
        try await until { now.isOpen }
        center.answer(.denied)
        try await until { notifier.permission == .denied }
        notifier.deliverWiFiHint()
        try await Task.sleep(for: .milliseconds(50))
        #expect(now.questions == 1 && now.added.isEmpty)
        notifier.removeWiFiHint()
        #expect(now.removed == ["wifi"])
    }

    @Test func choices() {
        #expect(Notifier.Choice(notification: "wifi", action: "wifi.restart") == .restartWiFi)
        #expect(Notifier.Choice(notification: "wifi", action: "wifi.mute") == .muteWiFi)
        #expect(Notifier.Choice(notification: "wifi", action: UNNotificationDefaultActionIdentifier) == .open(.wifi))
        #expect(Notifier.Choice(notification: "alert.heat", action: UNNotificationDefaultActionIdentifier) == .open(.cooling))
        #expect(Notifier.Choice(notification: "alert.undervoltage", action: "wifi.restart") == .open(.power))
        #expect(Notifier.Choice(notification: "other", action: "") == .open(nil))
    }
}
