// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import AppKit
import PiKit
import SwiftUI

/// What macOS's own Wi-Fi settings cannot have: a fault of this board's chip, and a restart of the chip.
struct WiFiPane: View {
    var wifi: WiFiController
    var notifier: Notifier
    var opensAtLogin: Bool
    var openGeneral: () -> Void
    @State private var asks = false

    var body: some View {
        PaneHeader(symbol: "wifi", color: .cyan, title: Pane.wifi.title, text: String(localized: "Restart Wi-Fi, and choose what happens when 5 GHz may be slow."))
        if wifi.isAvailable {
            if wifi.mayBeSlow {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Wording.wifiHintTitle)
                            Text(Wording.wifiHint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            restart
            automatic
            notification
        } else {
            Section { Text("This isn't available, because the Wi-Fi driver is missing or too old.").foregroundStyle(.secondary) }
        }
    }

    private var restart: some View {
        Section {
            if let band = wifi.reading?.band {
                LabeledContent("Current Band", value: Wording.band(band))
            }
            LabeledContent {
                Button("Restart Wi-Fi…") { asks = true }
                    .disabled(!wifi.canRestart)
            } label: {
                if wifi.restart == .running {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Wi-Fi is restarting…")
                    }
                } else {
                    Text("Wi-Fi Chip")
                }
            }
            if let result = wifi.restart, let text = Wording.result(result) {
                if case .back = result {
                    Label { Text(text) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                } else {
                    ProblemLabel(text: text, color: .orange)
                }
            }
        } footer: {
            // Not beside a result, which says what to do.
            if wifi.reading?.band == WiFiReading.Band.none, wifi.restart == nil {
                Text("To restart Wi-Fi, join a network first.").foregroundStyle(.secondary)
            }
        }
        .alert("Restart Wi-Fi?", isPresented: $asks) {
            Button("Restart Wi-Fi") { Task { await wifi.restartNow() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Wording.wifiRestartQuestion)
        }
        .onDisappear(perform: wifi.forgetResult)
    }

    private var automatic: some View {
        let choice = wifi.automatic
        return Section {
            Toggle("Keep 5 GHz fast", isOn: Binding(get: { choice.isOn }, set: choice.choose))
            if let count = choice.state?.count, choice.isOn || count > 0 {
                LabeledContent("Restarts Since Startup", value: count.formatted())
            }
            if let failures = choice.state?.failures, failures > 0 {
                LabeledContent("Without Returning to the Same Network", value: failures.formatted())
            }
            SwitchProblem(controller: choice, notPermitted: String(localized: "pitayaOS Settings isn't allowed to change this."), failed: String(localized: "This can't be changed right now."))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if choice.wasSwitchedOff, choice.state?.failures ?? 0 > 0 {
                    ProblemLabel(text: String(localized: "This was turned off, because your Mac didn't return to the same network after Wi-Fi restarted."), color: .orange)
                }
                Text(Wording.wifiAutomatic)
                if choice.isOn, choice.error == nil {
                    if opensAtLogin {
                        Text("After a restart of your Mac, this is off until you log in.")
                    } else {
                        HStack {
                            Text("To keep it on after a restart of your Mac, let pitayaOS Settings open at login.")
                            Button("Open General", action: openGeneral)
                        }
                    }
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private var notification: some View {
        Section {
            Toggle("Notify me when 5 GHz may be slow", isOn: Binding(get: { wifi.notifies }, set: { wifi.notifies = $0 }))
                .disabled(wifi.automatic.isOn || notifier.permission == .denied)
        } footer: {
            if wifi.automatic.isOn {
                Text("There are no notifications while Keep 5 GHz fast is on.").foregroundStyle(.secondary)
            } else if notifier.permission == .denied || notifier.permission == .asked {
                PermissionNote(permission: notifier.permission)
            } else {
                Text("Notifications come only while pitayaOS Settings is running.").foregroundStyle(.secondary)
            }
        }
        .followsPermission(of: notifier)
    }
}

/// What keeps notifications from coming, and where to change it.
struct PermissionNote: View {
    var permission: Notifier.Permission

    var body: some View {
        HStack {
            Text(permission == .asked ? "macOS asks whether pitayaOS Settings may send notifications. You find the question in Notification Center." : "Notifications are turned off for pitayaOS Settings.")
                .foregroundStyle(.secondary)
            Button("Open System Settings…") { SystemSettingsLink.notifications.open() }
        }
    }
}

extension View {
    /// Looks again when somebody comes back from System Settings.
    func followsPermission(of notifier: Notifier) -> some View {
        task { await notifier.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await notifier.refresh() }
            }
    }
}

// Not with the other words: the widgets have those too, but no controller.
extension Wording {
    /// How the restart ended that somebody asked for, `nil` as long as it runs.
    static func result(_ restart: WiFiController.Restart) -> String? {
        switch restart {
        case .running: nil
        case .back(.some(let band)): String(localized: "Wi-Fi is back, on \(Self.band(band)).")
        case .back(nil): String(localized: "Wi-Fi was restarted.")
        case .notBack: String(localized: "Wi-Fi hasn't connected again. Check the Wi-Fi menu. If no networks appear, restart your Mac.")
        case .refused(.tooSoon): String(localized: "Wi-Fi was restarted a moment ago. Try again in half a minute.")
        case .refused: String(localized: "Wi-Fi can restart only while your Mac is connected to a network. Join one, then try again.")
        case .leftOut: String(localized: "Your Mac lost its network before Wi-Fi could restart. Try again.")
        case .failed(.notPermitted): String(localized: "pitayaOS Settings isn't allowed to restart Wi-Fi.")
        case .failed: String(localized: "Wi-Fi couldn't be restarted.")
        }
    }
}
