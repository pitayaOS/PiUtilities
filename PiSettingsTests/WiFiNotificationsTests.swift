// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit
import Testing
import UserNotifications

/// From the driver to the notification and back, as the app is wired. Only macOS's notification center and the driver are pretended.
struct WiFiNotificationsTests {
    private let source = SimulatedBoard(), center = PretendedCenter(), defaults = TestDefaults()

    /// The app from its start on.
    private final class App {
        let wifi: WiFiController, notifier: Notifier
        var opened: [Pane?] = []

        init(_ tests: WiFiNotificationsTests) {
            let wifi = WiFiController(board: Board(source: tests.source), defaults: tests.defaults.values, interval: .milliseconds(1))
            self.wifi = wifi
            notifier = Notifier(center: tests.center) { _ in }
            wifi.tell(through: notifier)
            notifier.start()
        }

        /// A click on the notification or on one of its buttons, by the names that macOS hands back.
        func choose(_ action: String) {
            wifi.follow(Notifier.Choice(notification: "wifi", action: action)) { self.opened.append($0) }
        }
    }

    private var now: PretendedCenter.State { center.state.withLock { $0 } }
    private func until(_ isTrue: () -> Bool) async throws { while !isTrue() { try await Task.sleep(for: .milliseconds(2)) } }
    /// What the app does every few seconds, and time for a notification that should not come.
    private func rounds(_ app: App) async throws {
        for _ in 0..<4 { app.wifi.update(); try await until { !app.wifi.isLooking && !app.wifi.automatic.isWorking } }
        try await Task.sleep(for: .milliseconds(30))
    }
    private func slow(_ mayBeSlow: Bool = true) { source.update { $0.wifi?.mayBeSlow = mayBeSlow } }

    /// One, also after the app was quit and opened, and Wi-Fi was off and on.
    @Test(.timeLimit(.minutes(1))) func one() async throws {
        center.answer(.authorized)
        let app = App(self)
        try await rounds(app)
        #expect(now.added.isEmpty)
        slow()
        try await rounds(app)
        #expect(now.shown == ["wifi": Wording.wifiHintTitle] && now.questions == 0 && app.opened.isEmpty)
        let next = App(self)
        try await rounds(next)
        for mayBeSlow in [false, true] { slow(mayBeSlow); try await rounds(next) }
        #expect(now.added == ["wifi"] && now.shown.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func restarts() async throws {
        center.answer(.authorized)
        let app = App(self)
        slow()
        try await rounds(app)
        app.choose("wifi.restart")
        try await until { app.wifi.restart == .back(.ghz5) }
        try await rounds(app)
        #expect(!app.wifi.mayBeSlow && app.wifi.reading?.automatic.count == 1)
        #expect(now.shown.isEmpty && app.opened.isEmpty, "it goes, and no window comes")
        slow()
        try await rounds(app)
        #expect(now.added == ["wifi", "wifi"], "the next time it is told again")
    }

    /// The window comes, with the reason.
    @Test(.timeLimit(.minutes(1))) func cannotRestart() async throws {
        center.answer(.authorized)
        let app = App(self)
        slow()
        try await rounds(app)
        source.update { $0.wifiRestartAnswer = .tooSoon }
        app.choose("wifi.restart")
        try await until { !app.opened.isEmpty }
        #expect(app.opened == [.wifi] && app.wifi.restart == .refused(.tooSoon) && now.shown.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func neverAgain() async throws {
        center.answer(.authorized)
        let app = App(self)
        slow()
        try await rounds(app)
        app.choose("wifi.mute")
        #expect(!app.wifi.notifies && app.opened.isEmpty)
        // After the next restart of the chip, and of the app.
        source.update { $0.wifi?.automatic.count = 1 }
        try await rounds(app)
        let next = App(self)
        source.update { $0.wifi?.automatic.count = 2 }
        try await rounds(next)
        #expect(now.added.count == 1 && next.wifi.mayBeSlow && !next.wifi.notifies, "the page still says it")
    }

    @Test(.timeLimit(.minutes(1))) func opensThePage() async throws {
        let app = App(self)
        app.choose(UNNotificationDefaultActionIdentifier)
        #expect(app.opened == [.wifi] && app.wifi.restart == nil && app.wifi.notifies)
    }

    /// Somebody restarts Wi-Fi on the page while macOS still asks. When they allow it, there is nothing left to tell.
    @Test(.timeLimit(.minutes(1))) func answeredTooLate() async throws {
        let app = App(self)
        slow()
        try await rounds(app)
        #expect(now.isOpen && app.notifier.permission == .asked)
        #expect(await app.wifi.restartNow())
        try await until { app.wifi.restart != .running }
        center.answer(.authorized)
        try await until { app.notifier.permission == .allowed }
        try await rounds(app)
        #expect(now.added.isEmpty && now.questions == 1)
    }

    /// The hint on the page does not need the permission.
    @Test(.timeLimit(.minutes(1))) func denied() async throws {
        center.answer(.denied)
        let app = App(self)
        slow()
        try await rounds(app)
        #expect(app.wifi.mayBeSlow && app.notifier.permission == .denied && now.questions == 0 && now.added.isEmpty)
    }
}
