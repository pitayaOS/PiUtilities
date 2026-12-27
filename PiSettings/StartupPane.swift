// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import PiKit
import SwiftUI

/// How the Pi starts: macOS with its desktop or without, and the bootloader's settings, which it only shows.
struct StartupPane: View {
    var monitor: BoardMonitor
    var bootMode: BootModeController
    @State private var showsAll = false

    var body: some View {
        PaneHeader(symbol: "power", color: .teal, title: Pane.startup.title,
                   text: monitor.bootloader == nil ? String(localized: "Choose how macOS starts on your \(monitor.identity?.shortName ?? "").")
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
            Section {
                LabeledContent("Start from") {
                    Text(Wording.order(bootloader)).multilineTextAlignment(.trailing)
                }
                LabeledContent("Network install", value: Wording.networkInstall(bootloader.networkInstall(on: model)))
                LabeledContent("After shutdown", value: Wording.afterShutdown(bootloader.turnsPowerOff(on: model)))
            } footer: {
                Text("These are the settings that were used when your Raspberry Pi last started. Pi Settings can't change them. A shutdown from macOS might not follow the setting for it.").foregroundStyle(.secondary)
            }
            Section {
                if let date = bootloader.date {
                    LabeledContent("Bootloader", value: date)
                }
                LabeledContent("All settings") {
                    Button("Show…") { showsAll = true }
                }
            }
            .sheet(isPresented: $showsAll) { AllSettings(settings: bootloader.settings) }
        }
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
            case .notSafe: ProblemLabel(text: String(localized: "Pi Settings doesn't use \(SystemBootMode.path), because not only root can change it."), color: .orange)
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
                Text("The text console is a login without windows or a pointer. A change holds from the next start. To get back to the desktop, log in \(bootMode.status?.worksByHand == true ? String(localized: "there or over SSH") : String(localized: "over SSH")) and type:\n\(Text(bootMode.needsWayByHand ? SystemBootMode.wayBackByHand : SystemBootMode.wayBack).monospaced())")
                if bootMode.needsWayByHand, SystemBootMode.wayBackMayDoubleKeys {
                    Text("If each key comes twice after the restart, restart once more.")
                }
                // Typed by hand, nothing would refuse it.
                if bootMode.status?.autologin != nil, bootMode.mode == .console {
                    Text("To end the login without a password, type:\n\(Text("sudo \(SystemBootMode.path) console").monospaced())")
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
