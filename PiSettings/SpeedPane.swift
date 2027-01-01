// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import PiKit
import SwiftUI

/// How fast the processor and the graphics run, and what holds them back. Where a speed can be chosen, also that.
struct SpeedPane: View {
    var monitor: BoardMonitor
    @Bindable var speed: SpeedController
    var open: (Pane) -> Void
    @State private var showsWayBack = false

    var body: some View {
        let shown = monitor.shown, plan = speed.plan
        PaneHeader(symbol: "gauge.with.dots.needle.67percent", color: .purple, title: Pane.speed.title,
                   text: String(localized: "See how fast your \(monitor.identity?.shortName ?? "") runs, and what holds it back."))
        Section {
            ForEach(BoardAlert.allCases.filter(monitor.activeAlerts.contains), id: \.self) { AlertRow(alert: $0) }
            let status = SpeedStatus(shown, alerts: monitor.activeAlerts, plan: plan, isChecking: speed.check != nil)
            // With an alert, nothing is said to be right.
            if status != .standard || monitor.activeAlerts.isEmpty { StatusRow(status: status, isSeen: SpeedStatus.isSeen(shown, alerts: monitor.activeAlerts, plan: plan)) }
            if let error = shown.firmwareError {
                Text(Wording.problem(error)).font(.callout).foregroundStyle(.secondary).help(Wording.details(error))
            }
            if case .passed(let check, _) = status {
                if let gain = plan?.gain(of: check) {
                    LabeledContent("Work Done", value: String(localized: "\(Wording.percent(abs(gain))) \(gain < 0 ? String(localized: "less") : String(localized: "more")) than at \(Wording.speed(SpeedPlan.standard))"))
                }
                LabeledContent("Highest Temperature", value: heat(check))
            }
            if speed.check == nil { buttons(for: status) }
        } header: {
            Text("Status")
        } footer: {
            if plan?.trial != nil, plan?.trialCheck == nil, speed.check == nil {
                Text("The check takes \(Wording.minutes(speed.minutes).lowercased()). Save your work first, and don't work meanwhile. If your Raspberry Pi freezes for more than a minute, unplug it for ten seconds.").foregroundStyle(.secondary)
            }
        }
        .alert(speed.question.map(Wording.title) ?? "", isPresented: Binding(get: { speed.question != nil }, set: { if !$0 { speed.question = nil } }), presenting: speed.question) { question in
            // As a destructive one it does not answer to the Return key. Escape cancels.
            Button(Wording.button(question), role: .destructive) { speed.confirm(question) }
            Button(question == .restart ? "Later" : "Cancel", role: .cancel) {}
        } message: { question in
            if let plan { Text(Wording.text(question, plan: plan, supply: monitor.identity?.supplyCurrent)) }
        }
        processor(shown)
        if plan != nil { check }
        // Without the drivers there is nothing to say. The limit first: with it, a new measured value draws only its own row again.
        if shown.clockLimits.graphics != nil || shown.graphicsClock != nil {
            Section {
                ValueRow("Speed Now") { shown.text(Wording.graphics(shown.graphicsClock), of: .processor) }
                if shown.clockLimits.graphics != nil {
                    ValueRow("Highest Speed") { Wording.graphics(shown.clockLimits.graphics) }
                }
            } header: {
                Text("Graphics")
            } footer: {
                if plan != nil {
                    Text("pitayaOS Settings doesn't change this speed. Mistakes at a higher one can be nothing more than wrong pictures, which nobody reports.").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func processor(_ shown: ShownReading) -> some View {
        let plan = speed.plan, obstacle = speed.obstacle(shown)
        Section {
            // Not during a trial, and not beside a question that has to be answered first.
            if let plan, plan.trial == nil, !plan.needsDecision {
                let choices = speed.choices(shown)
                Picker("Processor speed", selection: Binding(get: { plan.kept ?? SpeedPlan.standard }, set: { speed.choose($0) })) {
                    ForEach(choices, id: \.self) { Text(Wording.choice($0)).tag($0) }
                }
                .disabled(choices.count < 2 || speed.check != nil)
                if let obstacle, obstacle != .reading, speed.check == nil {
                    HStack {
                        if obstacle == .notChecked {
                            // The first step, and nothing wrong.
                            Label { Text(Wording.text(obstacle)) } icon: { Image(systemName: "info.circle.fill").foregroundStyle(.blue) }
                        } else {
                            ProblemLabel(text: Wording.text(obstacle), color: .orange)
                        }
                        if let pane = obstacle.pane {
                            Spacer()
                            Button("Open \(pane.title)") { open(pane) }
                        }
                    }
                }
            }
            ValueRow("Speed Now") { shown.text(Wording.frequency(shown.armClock), of: .processor) }
            if plan == nil, shown.clockLimits.arm != nil {
                ValueRow("Highest Speed") { Wording.limit(shown.clockLimits.arm) }
            }
            ValueRow("Temperature") { Wording.temperature(shown.temperature) }
            if plan != nil {
                LabeledContent("If your Raspberry Pi doesn't start") { Button("Show…") { showsWayBack = true } }
            }
        } header: {
            Text("Processor")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if plan?.kept != nil, plan?.trial == nil, plan?.needsDecision == false {
                    Text("Choose Standard to go back. After your Raspberry Pi was unplugged or switched off, it runs at \(Wording.speed(SpeedPlan.standard)) until you restart it.")
                } else if plan != nil {
                    Text("Not every Raspberry Pi can run faster. A speed that is too high can make it freeze, and can damage files. Heavy work gets faster, everyday work hardly changes.")
                    if plan?.trial == nil, plan?.needsDecision == false {
                        Text("You can try a speed first. Running faster than standard is called overclocking.")
                    }
                } else {
                    Text("\(Wording.speed(SpeedPlan.standard)) is the standard speed of the processor. Running faster is called overclocking. pitayaOS Settings can't change the speed.")
                }
            }
            .foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showsWayBack) { WayBackSheet() }
    }

    @ViewBuilder private var check: some View {
        if let running = speed.check {
            Section("Check") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Checking \(Wording.speed(running.speed))")
                        Spacer()
                        Text(running.minutesLeft == 1 ? "1 minute left" : "\(running.minutesLeft) minutes left").foregroundStyle(.secondary).monospacedDigit()
                    }
                    HStack(spacing: 12) {
                        ProgressView(value: Double(running.minutes - running.minutesLeft), total: Double(running.minutes)).accessibilityLabel(Text("Check"))
                        Button("Stop", action: speed.stopCheck)
                    }
                }
                LabeledContent("Highest Temperature", value: Wording.temperature(running.highestTemperature))
            }
        } else {
            Section {
                Picker("Length", selection: $speed.minutes) {
                    ForEach([15, 60], id: \.self) { Text(Wording.minutes($0)).tag($0) }
                }
                if speed.plan?.trial == nil {
                    LabeledContent("Check this speed") { Button("Start", action: speed.startCheck) }
                    if let last = speed.plan.flatMap({ $0.checks[$0.running] }), last.outcome == .passed {
                        LabeledContent("Last Check", value: String(localized: "\(Wording.speed(last.speed)): No Problems Found, \(Wording.day(last.date))"))
                    }
                }
            } header: {
                Text("Check")
            } footer: {
                Text("The check uses the whole processor. The fan gets loud, and other apps get slower.").foregroundStyle(.secondary)
            }
        }
    }

    private func heat(_ check: SpeedPlan.Check) -> String {
        let now = Wording.temperature(check.highestTemperature)
        guard let standard = speed.plan?.checks[SpeedPlan.standard]?.highestTemperature else {
            return now
        }
        return String(localized: "\(now) (\(Wording.temperature(standard)) at \(Wording.speed(SpeedPlan.standard)))")
    }

    @ViewBuilder private func buttons(for status: SpeedStatus) -> some View {
        let restart = Button("Restart…") { speed.question = .restart }
        switch status {
        case .trying:
            ButtonRow { Button("Go Back…") { speed.question = .restart }; Button("Start Check", action: speed.startCheck) }
        case .passed(let check, _):
            ButtonRow { Button("Go Back…") { speed.question = .restart }; Button("Keep \(Wording.speed(check.speed))…") { speed.question = .keep(check.speed) } }
        case .failed(let check, let next):
            let isLeaving = next != check.speed
            if isLeaving || check.outcome != .wrongResult, isLeaving || check.outcome != .tooSlow {
                ButtonRow {
                    switch check.outcome {
                    case .tooHot: Button("Open \(Pane.cooling.title)") { open(.cooling) }
                    case .lowVoltage: Button("Open \(Pane.power.title)") { open(.power) }
                    case .stopped, .unreadable: Button("Start Check", action: speed.startCheck)
                    case .passed, .wrongResult, .tooSlow: EmptyView()
                    }
                    if isLeaving { restart }
                }
            }
        case .until, .notice(.switchedOff, _, _):
            ButtonRow { restart }
        case .notice(.keptStopped(let kept, isSecond: false), _, _):
            ButtonRow { Button("Stay at \(Wording.speed(SpeedPlan.standard))", action: speed.stayAtStandard); Button("Use \(Wording.speed(kept)) Again…", action: speed.useKeptAgain) }
        case .notice:
            ButtonRow { Button("OK", action: speed.dismissNotice) }
        default:
            EmptyView()
        }
    }
}

private struct ButtonRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack {
            Spacer()
            content
        }
    }
}

private struct StatusRow: View {
    var status: SpeedStatus
    var isSeen: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon.name).foregroundStyle(icon.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(Wording.title(status))
                if let text = Wording.text(status) {
                    Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var icon: (name: String, color: Color) {
        switch status {
        case .standard: ("checkmark.circle.fill", .green)
        case .passed, .kept: isSeen ? ("checkmark.circle.fill", .green) : ("info.circle.fill", .blue)
        case .trying: ("play.circle.fill", .blue)
        case .faster, .slower, .notAsked, .below, .until, .notice(.switchedOff, _, _): ("info.circle.fill", .blue)
        case .failed(let check, _) where check.outcome == .stopped: ("info.circle.fill", .blue)
        case .failed, .notice: ("exclamationmark.triangle.fill", .orange)
        case .reading, .unknown, .incomplete: ("questionmark.circle", .secondary)
        }
    }
}

/// To be printed or photographed before anything is tried.
struct WayBackSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("If Your Raspberry Pi Doesn't Start").font(.headline)
            ForEach(Array(Wording.wayBack.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                    Text(step).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            HStack {
                Text("Take a picture of this before you try a speed.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
