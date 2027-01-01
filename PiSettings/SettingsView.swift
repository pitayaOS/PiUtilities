// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import AppKit
import PiKit
import ServiceManagement
import SwiftUI

/// The window's content: only what is special to a Raspberry Pi, in the way of System Settings. The rest are links to System Settings itself.
struct SettingsView: View {
    var monitor: BoardMonitor
    var fan: FanController
    var light: SwitchController
    var wifi: WiFiController
    var bootMode: BootModeController
    var bootloader: BootloaderController
    var speed: SpeedController
    var pins: PinMonitor
    var icon: MenuBarIcon
    var preferences: AlertPreferences
    var notifier: Notifier
    var navigation: Navigation

    var body: some View {
        NavigationSplitView {
            sidebar
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: 232, ideal: 232, max: 232)     // last: another modifier around it hides it
        } detail: {
            Form {
                switch navigation.pane {
                case .overview: OverviewPane(monitor: monitor)
                case .power: PowerPane(monitor: monitor)
                case .cooling: CoolingPane(monitor: monitor, fan: fan, openGeneral: { navigation.show(.general) })
                case .speed: SpeedPane(monitor: monitor, speed: speed, open: navigation.show)
                case .wifi: WiFiPane(wifi: wifi, notifier: notifier, opensAtLogin: SMAppService.mainApp.status == .enabled, openGeneral: { navigation.show(.general) })
                case .startup: StartupPane(monitor: monitor, bootMode: bootMode, editor: bootloader)
                case .pins: PinsPane(monitor: pins)
                case .general: GeneralPane(icon: icon, light: light)
                case .notifications: NotificationsPane(shown: monitor.shown, preferences: preferences, notifier: notifier)
                }
            }
            .formStyle(.grouped)
            // Somebody may have changed it in Terminal meanwhile.
            .task { await bootMode.update() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await bootMode.update() }
            }
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button("Back", systemImage: "chevron.left", action: navigation.goBack)
                        .disabled(!navigation.canGoBack)
                    Button("Forward", systemImage: "chevron.right", action: navigation.goForward)
                        .disabled(!navigation.canGoForward)
                }
            }
        }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { navigation.pane }, set: { if let pane = $0 { navigation.show(pane) } })) {
            // The board has the place of the Apple Account.
            HStack(spacing: 10) {
                IconTile(symbol: "cpu", color: monitor.identity == nil ? .gray : .green, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Pane.overview.title).fontWeight(.semibold)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .tag(Pane.overview)
            if monitor.identity != nil {
                Section {
                    row(.power, "bolt.fill", .orange)
                    row(.cooling, "fan.fill", .blue)
                    row(.speed, "gauge.with.dots.needle.67percent", .purple)
                    if wifi.isAvailable || navigation.pane == .wifi {
                        row(.wifi, "wifi", .cyan)
                    }
                    if monitor.bootloader != nil || bootMode.isAvailable || navigation.pane == .startup {
                        row(.startup, "power", .teal)
                    }
                    // It stays while it is shown: the driver may only be away for a moment.
                    if pins.isAvailable || navigation.pane == .pins {
                        row(.pins, "cable.connector", .indigo)
                    }
                }
            }
            Section {
                row(.general, "gear", .gray)
                if monitor.identity != nil {
                    row(.notifications, "bell.badge.fill", .red)
                }
            }
        }
    }

    private var subtitle: String {
        guard let identity = monitor.identity else {
            return monitor.hasReading ? String(localized: "Not This Mac") : ""
        }
        return identity.isSimulated ? String(localized: "Simulated") : monitor.status.title
    }

    private func row(_ pane: Pane, _ symbol: String, _ color: Color) -> some View {
        Label {
            Text(pane.title)
        } icon: {
            IconTile(symbol: symbol, color: color)
        }
        .tag(pane)
    }
}

private struct OverviewPane: View {
    var monitor: BoardMonitor

    var body: some View {
        let shown = monitor.shown
        if let identity = monitor.identity {
            PaneHeader(symbol: "cpu", color: .green, title: Pane.overview.title,
                       text: identity.isSimulated ? String(localized: "A simulated board: none of these values is measured.") : String(localized: "See how your \(identity.shortName) is doing."))
            StatusSection(monitor: monitor)
            Section("Processor") {
                ValueRow("Temperature") { Wording.temperature(shown.temperature) }
                // What the firmware does not tell is left out; the line under Status says why.
                let isAnswered = shown.firmwareError == nil
                if isAnswered || shown.armClock != nil {
                    ValueRow("Speed") { shown.text(Wording.frequency(shown.armClock), of: .processor) }
                }
                if isAnswered || shown.graphicsClock != nil {
                    ValueRow("Graphics Speed") { shown.text(Wording.graphics(shown.graphicsClock), of: .processor) }
                }
                if isAnswered || shown.coreVoltage != nil {
                    ValueRow("Core Voltage") { shown.text(Wording.voltage(shown.coreVoltage, digits: 3), of: .processor) }
                }
            }
            // Without the driver, or with nothing connected, there is nothing to say.
            if let link = shown.pcieLink {
                Section {
                    LabeledContent("Speed", value: Wording.pcieSpeed(link))
                } header: {
                    Text("PCI Express")
                } footer: {
                    if link.hasFallenBack {
                        ProblemLabel(text: String(localized: "The connection uses a slower speed, because the faster one didn't work reliably. Check the cable and the board that is connected."), color: .orange)
                    }
                }
            }
            Section {
                LabeledContent("Model", value: identity.name)
                if let revision = identity.revision {
                    LabeledContent("Revision", value: "1.\(revision.minor) (\(revision.description))")
                }
                LabeledContent("Memory", value: String(localized: "\(identity.memoryGigabytes) GB"))
                if let version = monitor.firmwareVersion {
                    LabeledContent("Firmware", value: "\(version.date) (\(version.hash))")
                }
            } header: {
                Text("About")
            } footer: {
                if monitor.pictureWaitsForRestart {
                    Text("About This Mac shows a picture of your Raspberry Pi after the next restart.").foregroundStyle(.secondary)
                }
            }
        } else if monitor.hasReading {
            PaneHeader(symbol: "cpu", color: .gray, title: String(localized: "Not a Raspberry Pi"),
                       text: String(localized: "pitayaOS Settings shows the state of a Raspberry Pi 5 that runs macOS."))
        }
    }
}

/// An alert with what it means and what helps.
struct AlertRow: View {
    var alert: BoardAlert

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(symbol: alert.symbol, color: alert.color, size: 23)
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title)
                Text(alert.advice).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// What is wrong now, what has been, and what cannot be told.
private struct StatusSection: View {
    var monitor: BoardMonitor

    var body: some View {
        Section("Status") {
            let alerts = BoardAlert.allCases.filter(monitor.activeAlerts.contains)
            ForEach(alerts, id: \.self) { AlertRow(alert: $0) }
            if alerts.isEmpty {
                let status = monitor.status
                Label {
                    Text(status.title)
                } icon: {
                    if status.isNormal {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if monitor.shown.fan?.fault != nil {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    } else {
                        Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                    }
                }
            }
            if let fault = monitor.shown.fan?.fault {
                Text(Wording.fanFault(fault)).font(.callout).foregroundStyle(.secondary)
            }
            let history = Wording.history(monitor.shown.throttling, without: monitor.activeAlerts)
            if !history.isEmpty {
                LabeledContent("Since Startup", value: history.formatted(.list(type: .and, width: .narrow)))
            }
            if let error = monitor.shown.firmwareError {
                Text(Wording.problem(error)).font(.callout).foregroundStyle(.secondary).help(Wording.details(error))
            }
        }
    }
}

private struct PowerPane: View {
    var monitor: BoardMonitor

    var body: some View {
        let shown = monitor.shown
        PaneHeader(symbol: "bolt.fill", color: .orange, title: Pane.power.title, text: String(localized: "See what the power supply delivers, and how that affects the USB ports."))
        Section {
            LabeledContent("Power Supply", value: Wording.supply(monitor.identity?.supplyCurrent))
            ValueRow("Input Voltage") { shown.text(Wording.voltage(shown.inputVoltage), of: .power) }
            if let throttling = shown.throttling {
                LabeledContent("Low Voltage Since Startup", value: throttling.hadUndervoltage ? String(localized: "Yes") : String(localized: "No"))
            }
            if let isMaximum = monitor.usbMaxCurrent {
                LabeledContent("Limit for All USB Ports", value: Wording.supply(isMaximum ? 1600 : 600))
            }
        } footer: {
            Text("With a power supply below 5 A, Raspberry Pi 5 limits the power for its USB ports. Drives that get their power over USB may not work.")
                .foregroundStyle(.secondary)
        }
        if let battery = shown.clockBatteryVoltage {
            Section {
                LabeledContent("Clock Battery", value: Wording.voltage(battery))
            } footer: {
                Text("Keeps the clock running when your Raspberry Pi has no power.").foregroundStyle(.secondary)
            }
        }
        if let error = shown.firmwareError {
            Section { Text(Wording.problem(error)).foregroundStyle(.secondary).help(Wording.details(error)) }
        }
    }
}

private struct CoolingPane: View {
    var monitor: BoardMonitor
    var fan: FanController
    var openGeneral: () -> Void

    var body: some View {
        let shown = monitor.shown
        PaneHeader(symbol: "fan.fill", color: .blue, title: Pane.cooling.title, text: String(localized: "See how warm the processor is, and how fast the fan is spinning."))
        Section {
            ValueRow("Temperature") { Wording.temperature(shown.temperature) }
        } footer: {
            Text("At \(Wording.temperature(AlertTracker.hot)), the processor slows down to protect itself.").foregroundStyle(.secondary)
        }
        Section {
            ValueRow("Fan") { Wording.fan(shown.fan) }
            FanPowerRow(shown: shown)
        } footer: {
            if let fault = shown.fan?.fault {
                ProblemLabel(text: Wording.fanFault(fault), color: .orange)
            } else if let error = shown.fanError {
                Text(Wording.fanProblem(error)).foregroundStyle(.secondary).help(Wording.details(error))
            } else if !fan.isAvailable {
                Text("The fan speeds up when the processor gets warmer.").foregroundStyle(.secondary)
            }
        }
        // Nobody would hear of a driver that has it if nobody asked.
        .onAppear(perform: fan.beginViewing)
        .onDisappear(perform: fan.endViewing)
        if fan.isAvailable {
            FanSection(fan: fan, shown: shown, opensAtLogin: SMAppService.mainApp.status == .enabled, openGeneral: openGeneral)
        }
    }
}

/// A row that changes while one looks at it. It is a view of its own, so that a new value makes only this one anew and not the whole pane.
struct ValueRow: View {
    var title: LocalizedStringKey
    var value: () -> String

    init(_ title: LocalizedStringKey, value: @escaping () -> String) {
        self.title = title
        self.value = value
    }

    var body: some View { LabeledContent(title, value: value()) }
}

private struct FanPowerRow: View {
    var shown: ShownReading

    var body: some View {
        if let fan = shown.fan {
            LabeledContent("Fan Power") {
                Gauge(value: fan.level) {
                    EmptyView()
                }
                .gaugeStyle(.accessoryLinearCapacity)
                .frame(width: 160)
                .accessibilityHidden(true)      // the number beside it says the same
                Text(Wording.percent(fan.level)).monospacedDigit().frame(width: 44, alignment: .trailing)
            }
        }
    }
}

/// The colour is in the symbol, so that the text can be read in both appearances.
struct ProblemLabel: View {
    var text: String
    var color: Color

    var body: some View {
        Label {
            Text(text).foregroundStyle(.primary)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color)
        }
    }
}

/// Below a switch that its driver did not take.
struct SwitchProblem: View {
    var controller: SwitchController
    var notPermitted: String
    var failed: String

    var body: some View {
        if let error = controller.error {
            HStack {
                ProblemLabel(text: error == .notPermitted ? notPermitted : failed, color: .orange)
                    .help(Wording.details(error))
                Spacer()
                Button("Try Again") { controller.choose(controller.isOn) }
            }
        }
    }
}

private struct GeneralPane: View {
    var icon: MenuBarIcon
    var light: SwitchController
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var needsApproval = SMAppService.mainApp.status == .requiresApproval
    @State private var loginError: String?

    var body: some View {
        PaneHeader(symbol: "gear", color: .gray, title: Pane.general.title,
                   text: String(localized: "Choose how pitayaOS Settings starts, and find what you know from raspi-config in System Settings."))
        Section {
            Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin))
        } footer: {
            if needsApproval {
                HStack {
                    Text("pitayaOS Settings is turned off under Login Items.").foregroundStyle(.secondary)
                    Button("Allow in System Settings…") { SMAppService.openSystemSettingsLoginItems() }
                }
            } else if let loginError {
                ProblemLabel(text: loginError, color: .red)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginError = nil
            showLoginStatus()
        }
        Section {
            Toggle("Show in menu bar", isOn: Binding(get: { icon.isShown }, set: { icon.isShown = $0 }))
        } footer: {
            Text(Wording.quitting(isIconShown: icon.isShown)).foregroundStyle(.secondary)
        }
        if light.isAvailable {
            Section {
                Toggle("Flash status light when a disk is busy", isOn: Binding(get: { light.isOn }, set: light.choose))
                SwitchProblem(controller: light, notPermitted: String(localized: "pitayaOS Settings isn't allowed to change the light."), failed: String(localized: "The light can't be changed right now."))
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("This is the green light on your Raspberry Pi.")
                    if light.isOn, light.error == nil, !opensAtLogin {
                        Text("To keep it after a restart, let pitayaOS Settings open at login.")
                    }
                }
                .foregroundStyle(.secondary)
            }
        }
        Section("In System Settings") {
            ForEach(SystemSettingsLink.forRaspberryPiOwners) { link in
                LinkRow(symbol: link.symbol, color: link.color, title: link.title, action: link.open)
            }
        }
    }

    private func setOpensAtLogin(_ isOn: Bool) {
        do {
            loginError = nil
            if isOn {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginError = error.localizedDescription
        }
        showLoginStatus()
    }

    private func showLoginStatus() {
        opensAtLogin = SMAppService.mainApp.status == .enabled
        needsApproval = SMAppService.mainApp.status == .requiresApproval
    }
}

private struct NotificationsPane: View {
    var shown: ShownReading
    var preferences: AlertPreferences
    var notifier: Notifier

    var body: some View {
        PaneHeader(symbol: "bell.badge.fill", color: .red, title: Pane.notifications.title,
                   text: String(localized: "Get a notification when one of these starts. The icon in the menu bar shows it for as long as it lasts."))
        Section {
            ForEach(BoardAlert.allCases, id: \.self) { alert in
                Toggle(isOn: Binding(get: { preferences[alert] }, set: { preferences[alert] = $0 })) {
                    HStack(spacing: 12) {
                        IconTile(symbol: alert.symbol, color: alert.color, size: 23)
                        Text(alert.title)
                    }
                }
                .disabled(shown.obstacle(to: alert) != nil)
            }
            .disabled(notifier.permission == .denied)
        } footer: {
            if notifier.permission != .denied, let error = BoardAlert.allCases.lazy.compactMap(shown.obstacle).first {
                Text(Wording.dimmedAlerts(error)).foregroundStyle(.secondary).help(Wording.details(error))
            }
            switch notifier.permission {
            case .allowed: EmptyView()
            case .notAsked: Text("macOS asks for your permission when the first notification is due.").foregroundStyle(.secondary)
            case .asked, .denied: PermissionNote(permission: notifier.permission)
            }
        }
        .followsPermission(of: notifier)
    }
}
