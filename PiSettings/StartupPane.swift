// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import PiKit
import SwiftUI

/// How the Pi starts: macOS with its desktop or without, and the bootloader's settings and version.
struct StartupPane: View {
    var monitor: BoardMonitor
    var bootMode: BootModeController
    var editor: BootloaderController
    @State private var showsAll = false
    @State private var showsOrder = false

    var body: some View {
        PaneHeader(symbol: "power", color: .teal, title: Pane.startup.title,
                   text: monitor.bootloader == nil ? String(localized: "Choose how macOS starts on your \(monitor.identity?.shortName ?? "").")
                       : editor.isAvailable ? String(localized: "Choose where your \(monitor.identity?.shortName ?? "") starts from, and keep its bootloader up to date.")
                       : String(localized: "See where your \(monitor.identity?.shortName ?? "") starts from, and how its bootloader is set up."))
        let model = monitor.identity?.revision?.model
        if let warnings = monitor.bootloader?.warnings(on: model, startDrive: monitor.startDrive) {
            if !warnings.isEmpty {
                Section("Status") {
                    ForEach(warnings, id: \.self) { ProblemLabel(text: Wording.warning($0), color: .orange) }
                }
            }
        }
        if bootMode.isAvailable {
            BootModeSection(bootMode: bootMode)
        }
        if let bootloader = monitor.bootloader {
            let next = editor.next(bootloader), circumstances = BootloaderChange.Circumstances(model: model ?? .pi5, startDrive: monitor.startDrive, usesSecureBoot: monitor.usesSecureBoot)
            // Without the commands, or with settings that root can't read whole either, it only shows.
            let canChange = editor.isAvailable && bootloader.canBeChanged && model != nil
            Section {
                LabeledContent("Start from") {
                    Text(Wording.order(next)).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                }
                if canChange {
                    LabeledContent("Order") {
                        Button("Change…") { showsOrder = true }.disabled(editor.isLocked)
                    }
                }
                if canChange, let install = next.networkInstall(on: model), install == .atPowerOn || install == .withShiftKey {
                    Picker("Network install", selection: Binding(get: { install == .atPowerOn }, set: { value in Task { await editor.change(.networkInstall(atPowerOn: value), of: bootloader, on: circumstances) } })) {
                        Text(Wording.networkInstall(.atPowerOn)).tag(true)
                        Text(Wording.networkInstall(.withShiftKey)).tag(false)
                    }
                    .disabled(editor.isLocked)
                } else {
                    LabeledContent("Network install", value: Wording.networkInstall(next.networkInstall(on: model)))
                }
                if canChange, let turnsOff = next.turnsPowerOff(on: model) {
                    Picker("After shutdown", selection: Binding(get: { turnsOff }, set: { value in Task { await editor.change(.afterShutdown(turnsPowerOff: value), of: bootloader, on: circumstances) } })) {
                        Text("Turn Power Off").tag(true)
                        Text("Keep Power On").tag(false)
                    }
                    .disabled(editor.isLocked)
                } else {
                    LabeledContent("After shutdown", value: Wording.afterShutdown(next.turnsPowerOff(on: model)))
                }
                BootloaderProgress(editor: editor)
            } footer: {
                Text(canChange ? "Changes take effect after a restart. Keep the power connected then: the bootloader updates itself, and if the power fails during that, your Raspberry Pi might not start any more."
                     : editor.hasOtherCommands ? "These are the settings that were used when your Raspberry Pi last started. To change them here, install the version of the commands, such as raspi-config, that fits this version of pitayaOS Settings."
                     : "These are the settings that were used when your Raspberry Pi last started. pitayaOS Settings can't change them.").foregroundStyle(.secondary)
            }
            .task(id: bootloader) { editor.compare(with: bootloader) }
            .sheet(isPresented: $showsOrder) {
                OrderSheet(drives: next.order.flatMap { BootloaderChange.Order($0.tried)?.drives } ?? [.nvme, .sdCard, .usbDrive]) { order in
                    Task { await editor.change(.startFrom(order), of: bootloader, on: circumstances) }
                }
            }
            Section {
                if let date = bootloader.date {
                    LabeledContent("Bootloader") {
                        HStack {
                            Text(date)
                            if canChange, !editor.isWaiting {
                                switch editor.check {
                                case .newer(let version): Button("Update to \(version)…") { Task { await editor.update(to: version, from: bootloader) } }.disabled(editor.isWorking)
                                default: Button("Check for Update") { Task { await editor.look(from: bootloader) } }.disabled(editor.isWorking)
                                }
                            }
                        }
                    }
                    switch editor.check {
                    case .current: Text("This is the newest version.").foregroundStyle(.secondary)
                    case .noAnswer: ProblemLabel(text: String(localized: "Raspberry Pi's server didn't answer."), color: .orange)
                    case .newer, nil: EmptyView()
                    }
                }
                LabeledContent("All settings") {
                    Button("Show…") { showsAll = true }
                }
            }
            .sheet(isPresented: $showsAll) { AllSettings(settings: bootloader.settings) }
        }
    }
}

/// What waits for the restart, what has become of it, and what went wrong.
private struct BootloaderProgress: View {
    var editor: BootloaderController

    var body: some View {
        if editor.isWorking {
            LabeledContent("This can take some seconds.") { ProgressView().controlSize(.small) }.foregroundStyle(.secondary)
        }
        switch editor.outcome {
        case .waiting:
            LabeledContent {
                Button("Undo") { Task { await editor.cancel() } }.disabled(editor.isWorking)
            } label: {
                Text(editor.request?.version.map { String(localized: "Version \($0) will be installed after a restart.") } ?? String(localized: "The new settings take effect after a restart."))
            }
        case .notDone, .different:
            LabeledContent {
                Button("OK") { editor.forget() }
            } label: {
                ProblemLabel(text: editor.outcome == .notDone ? String(localized: "The bootloader wasn't changed. It has what it had before the restart.")
                             : String(localized: "The bootloader has other settings or another version than you asked for."), color: .orange)
            }
        case .done, nil: EmptyView()
        }
        if let failure = editor.failure {
            ProblemLabel(text: failure, color: .red)
        }
    }
}

/// The three drives, to be put in order with buttons, which a keyboard and VoiceOver reach as well.
struct OrderSheet: View {
    @State var drives: [BootOrder.Step]
    var choose: (BootloaderChange.Order) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Start From").font(.headline)
            Text("Your Raspberry Pi tries these one after the other, and starts from the first that has a system.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(Array(drives.enumerated()), id: \.element) { index, drive in
                    if index > 0 { Divider() }
                    HStack {
                        Text("\(index + 1)").foregroundStyle(.secondary).monospacedDigit()
                        Text(Wording.name(drive))
                        Spacer()
                        Button("Move Up", systemImage: "chevron.up") { drives.swapAt(index, index - 1) }.disabled(index == 0)
                        Button("Move Down", systemImage: "chevron.down") { drives.swapAt(index, index + 1) }.disabled(index == drives.count - 1)
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).padding(10)
                    .accessibilityElement(children: .contain).accessibilityLabel(Wording.name(drive))
                }
            }
            .background(.background, in: .rect(cornerRadius: 6))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use This Order") {
                    if let order = BootloaderChange.Order(drives) { choose(order) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

private struct BootModeSection: View {
    var bootMode: BootModeController

    var body: some View {
        Section {
            Picker("macOS starts with", selection: Binding(get: { bootMode.mode }, set: { mode in if let mode { Task { await bootMode.choose(mode) } } })) {
                ForEach(bootMode.choices, id: \.self) { Text(Wording.name($0)).tag(BootMode?.some($0)) }
                if bootMode.mode == nil {
                    Text("Not Clear").tag(BootMode?.none)
                }
            }
            .disabled(bootMode.isWorking || bootMode.status?.obstacle != nil)
            if bootMode.isChanging {
                LabeledContent("This can take some seconds.") { ProgressView().controlSize(.small) }.foregroundStyle(.secondary)
            }
            if let old = bootMode.old {
                LabeledContent("Until the next start", value: Wording.name(old))
            }
            if let user = bootMode.status?.autologin {
                LabeledContent("Logged in at the text console without a password", value: user)
            }
            switch bootMode.status?.next {
            case .set(.console): if let status = bootMode.status, status.obstacle == nil, !status.worksByHand { ProblemLabel(text: Wording.login(status), color: .orange) }
            case .set, nil: EmptyView()
            case .mixed: ProblemLabel(text: bootMode.choices.count > 1 ? String(localized: "Only a part of this is set. Choose one to set it again.") : String(localized: "Only a part of this is set. Choose Desktop to mend it."), color: .orange)
            case .unknown: ProblemLabel(text: String(localized: "macOS doesn't say how it will start."), color: .orange)
            }
            switch bootMode.status?.obstacle {
            case .missing: ProblemLabel(text: String(localized: "The command that sets this is missing: \(SystemBootMode.path)"), color: .orange)
            case .notSafe: ProblemLabel(text: String(localized: "pitayaOS Settings doesn't use \(SystemBootMode.path), because not only root can change it."), color: .orange)
            case nil: EmptyView()
            }
            if bootMode.status?.obstacle != nil, bootMode.mode != .desktop {
                ProblemLabel(text: String(localized: "If an automatic login was set at the text console, it still works. The commands below leave it in /etc/gettytab, and it works again if the text login is switched on."), color: .orange)
            }
            ForEach(bootMode.obstacles, id: \.self) { ProblemLabel(text: Wording.text($0), color: .orange) }
            if let failure = bootMode.failure {
                ProblemLabel(text: Wording.text(failure), color: .red)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("The text console is a login without windows or a pointer. A change holds from the next start until you change it again.")
                if bootMode.needsWayByHand {
                    Text("To get back to the desktop, log in \(bootMode.status?.worksByHand == true ? String(localized: "there or over SSH") : String(localized: "over SSH")), type these lines, and restart:\n\(Text(SystemBootMode.wayBackByHand).monospaced())")
                } else {
                    Text(Wording.wayBack(byHand: bootMode.status?.worksByHand == true))
                }
                if bootMode.needsWayByHand, SystemBootMode.wayBackMayDoubleKeys {
                    Text("If each key comes twice after the restart, restart once more.")
                }
                // Typed by hand, nothing would refuse it.
                if bootMode.status?.autologin != nil, bootMode.mode == .console {
                    Text("To end the login without a password, type:\n\(Text("sudo raspi-config nonint do_boot_behaviour B1").monospaced())")
                }
            }
            .foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .task { await bootMode.update() }
        .onAppear { bootMode.appear() }
        .onDisappear { bootMode.disappear() }
        .alert(bootMode.question?.canGoOn == false ? "You couldn't log in at the text console" : "Start with the text console?",
               isPresented: Binding(get: { bootMode.question != nil }, set: { if !$0 { bootMode.question = nil } }), presenting: bootMode.question) { question in
            if question.canGoOn {
                Button("Use Text Console") { Task { await bootMode.confirm() } }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { question in
            Text(Wording.text(question))
        }
    }
}

private struct AllSettings: View {
    var settings: BootloaderSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Bootloader Settings").font(.headline)
            ScrollView {
                Text(settings.text).font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .background(.background, in: .rect(cornerRadius: 6))
            if settings.isCut {
                ProblemLabel(text: String(localized: "This isn't all of it: the settings are longer than what can be read."), color: .orange)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420, height: 320)
    }
}
