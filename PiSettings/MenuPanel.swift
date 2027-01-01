// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import AppKit
import PiKit
import SwiftUI

/// What opens from the menu bar, in the way of Apple's menus for Wi-Fi and Battery: a title with the value that matters most, then rows with
/// round icons, and one item that leads to the settings. A click on a row opens its pane; with the Option key held it shows more.
struct MenuPanel: View {
    var monitor: BoardMonitor
    var fan: FanController
    var speed: SpeedController
    var quit: () -> Void
    var openSettings: (Pane?) -> Void
    @State private var showsDetails: Bool
    @Environment(\.dismiss) private var dismiss

    init(monitor: BoardMonitor, fan: FanController, speed: SpeedController, showsDetails: Bool = false, quit: @escaping () -> Void, openSettings: @escaping (Pane?) -> Void) {
        self.monitor = monitor
        self.fan = fan
        self.speed = speed
        self.quit = quit
        self.openSettings = openSettings
        _showsDetails = State(initialValue: showsDetails)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            MenuDivider()
            if monitor.identity != nil {
                attention
                hardware
            }
            MenuItem(title: String(localized: "pitayaOS Settings…")) { open(nil) }
            // Always here: Command-Q closes only the window.
            MenuItem(title: String(localized: "Quit pitayaOS Settings"), detail: monitor.identity == nil ? nil : Wording.quitting(stopsFan: fan.isAvailable && fan.choice != .automatic), action: quit)
        }
        .padding(.vertical, 9)
        .frame(width: 308)
        .background {
            // Escape closes Apple's menus, but not this window by itself.
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
        .onAppear {
            showsDetails = showsDetails || NSEvent.modifierFlags.contains(.option)
            monitor.look(from: .menu, at: .init(parts: .full))
        }
        .onDisappear {
            showsDetails = false
            monitor.look(from: .menu, at: nil)
        }
    }

    private func open(_ pane: Pane?) {
        dismiss()
        openSettings(pane)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text("pitayaOS Settings").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                if let temperature = monitor.shown.temperature {
                    Text(Wording.temperature(temperature)).monospacedDigit().foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Temperature: \(Wording.temperature(temperature))"))
                }
            }
            .padding(.bottom, 2)
            ForEach(headerLines, id: \.self) { line in
                Text(line).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, MenuMetrics.margin)
    }

    private var headerLines: [String] {
        guard let identity = monitor.identity else {
            return [monitor.hasReading ? String(localized: "This Mac isn't a Raspberry Pi.") : String(localized: "Reading…")]
        }
        var lines = [String(localized: "Model: \(identity.shortName)"), String(localized: "Status: \(monitor.status.title)")]
        if identity.isSimulated {
            lines.append(String(localized: "Simulated Values"))
        }
        let history = Wording.history(monitor.shown.throttling, without: monitor.activeAlerts)
        if !history.isEmpty {
            lines.append(String(localized: "Since Startup: \(history.formatted(.list(type: .and, width: .narrow)))"))
        }
        if showsDetails {
            if let revision = identity.revision {
                lines.append(String(localized: "Revision: 1.\(revision.minor) (\(revision.description))"))
            }
            if let version = monitor.firmwareVersion {
                lines.append(String(localized: "Firmware: \(version.date)"))
            }
        }
        return lines
    }

    /// The alerts that last, in colour and with what helps.
    @ViewBuilder private var attention: some View {
        let alerts = BoardAlert.allCases.filter(monitor.activeAlerts.contains)
        let status = attentionToSpeed
        if !alerts.isEmpty || status != nil {
            MenuHeading(title: String(localized: "Needs Attention"))
            ForEach(alerts, id: \.self) { alert in
                MenuRow(symbol: alert.symbol, color: alert.color, title: alert.title, details: [alert.advice]) { open(alert.pane) }
            }
            if let status {
                MenuRow(symbol: "gauge.with.dots.needle.67percent", color: .orange, title: Wording.title(status), details: [Wording.text(status) ?? ""]) { open(.speed) }
            }
            MenuDivider()
        }
    }

    /// A speed on trial, and one that the board has stopped with. A kept one is nothing that needs anybody.
    private var attentionToSpeed: SpeedStatus? {
        guard speed.plan != nil else {
            return nil
        }
        let status = SpeedStatus(monitor.shown, alerts: monitor.activeAlerts, plan: speed.plan, isChecking: speed.check != nil)
        return switch status {
        case .trying, .passed, .failed, .notice(.trialStopped, _, _), .notice(.keptStopped, _, _): status
        default: nil
        }
    }

    @ViewBuilder private var hardware: some View {
        let shown = monitor.shown
        MenuHeading(title: String(localized: "Hardware"))
        MenuRow(symbol: "fan.fill", color: shown.fan?.fault == nil ? nil : .orange, title: String(localized: "Fan"), value: Wording.fan(shown.fan),
                details: fanDetails(shown.fan)) { open(.cooling) }
        // What the firmware alone knows is left out as long as it cannot be asked.
        if shown.firmwareError == nil || shown.armClock != nil {
            // A dash until the first full reading, so that the rows keep their places.
            MenuRow(symbol: "cpu", title: String(localized: "Processor"), value: shown.armClock.map { Wording.frequency($0) } ?? "–",
                    details: showsDetails ? [String(localized: "Graphics: \(Wording.graphics(shown.graphicsClock))"),
                                             String(localized: "Core Voltage: \(Wording.voltage(shown.coreVoltage, digits: 3))")] : []) { open(.speed) }
        }
        if shown.firmwareError == nil || shown.inputVoltage != nil {
            MenuRow(symbol: "bolt.fill", title: String(localized: "Power"), value: shown.inputVoltage.map { Wording.voltage($0) } ?? "–",
                    details: showsDetails ? powerDetails(shown) : []) { open(.power) }
        }
        if let error = shown.firmwareError {
            Text(Wording.problem(error)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, MenuMetrics.margin).padding(.vertical, 4)
        }
        MenuDivider()
    }

    private func fanDetails(_ fan: FanReading?) -> [String] {
        guard let fan else {
            return []
        }
        if let fault = fan.fault {
            return [Wording.fanFault(fault)]
        }
        return showsDetails ? [String(localized: "Fan Power: \(Wording.percent(fan.level))")] : []
    }

    private func powerDetails(_ shown: ShownReading) -> [String] {
        var lines = [String(localized: "Power Supply: \(Wording.supply(monitor.identity?.supplyCurrent))")]
        if let battery = shown.clockBatteryVoltage {
            lines.append(String(localized: "Clock Battery: \(Wording.voltage(battery))"))
        }
        return lines
    }
}

/// The measures of Apple's menus.
private enum MenuMetrics {
    static let margin: CGFloat = 14
    static let icon: CGFloat = 26
    /// Between the edge and what lights up under the pointer.
    static let highlightInset: CGFloat = 5
}

private struct MenuDivider: View {
    var body: some View {
        Divider().padding(.horizontal, MenuMetrics.margin).padding(.vertical, 6)
    }
}

private struct MenuHeading: View {
    var title: String

    var body: some View {
        Text(title).fontWeight(.semibold).foregroundStyle(.secondary)
            .padding(.horizontal, MenuMetrics.margin).padding(.top, 2).padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A round icon, a name, a value at the right, and lines below the name. Grey, unless the colour says something.
private struct MenuRow: View {
    var symbol: String
    var color: Color?
    var title: String
    var value: String?
    var details: [String] = []
    var action: () -> Void

    var body: some View {
        MenuButton(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(color == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
                    .frame(width: MenuMetrics.icon, height: MenuMetrics.icon)
                    .background(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.quaternary), in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(title)
                        Spacer()
                        if let value {
                            Text(value).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .frame(minHeight: MenuMetrics.icon)
                    ForEach(details, id: \.self) { line in
                        Text(line).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, 3)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// An item with words only.
private struct MenuItem: View {
    var title: String
    var detail: String?
    var action: () -> Void

    var body: some View {
        MenuButton(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
        }
    }
}

/// Lights up under the pointer.
private struct MenuButton<Label: View>: View {
    var action: () -> Void
    @ViewBuilder var label: Label
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            label
                .padding(.horizontal, MenuMetrics.margin - MenuMetrics.highlightInset)
                .background(isHovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, MenuMetrics.highlightInset)
        .onHover { isHovered = $0 }
    }
}
