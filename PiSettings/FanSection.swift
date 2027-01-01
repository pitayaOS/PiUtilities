// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Charts
import PiKit
import SwiftUI

/// Lets the user choose how eager the fan is. It is only there if the fan's driver can do it.
struct FanSection: View {
    var fan: FanController
    var shown: ShownReading
    var opensAtLogin: Bool
    var openGeneral: () -> Void

    var body: some View {
        Section {
            Picker("Fan control", selection: Binding(get: { fan.choice }, set: fan.choose)) {
                ForEach(fan.choices, id: \.self) { Text($0.title) }
            }
            if let state = fan.state {
                FanCurveChart(state: state, shown: shown).frame(height: 120).padding(.vertical, 4)
            }
            if let problem = fan.problem {
                HStack {
                    ProblemLabel(text: problem.text, color: .orange).help(problem.details)
                    if fan.choice != .automatic {
                        Spacer()
                        Button("Try Again", action: fan.tryAgain)
                    }
                }
            }
        } footer: {
            // With a problem, the fan does not do what the choice says.
            if fan.problem == nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text(fan.choice.explanation)
                    if fan.choice != .automatic, !opensAtLogin {
                        HStack {
                            Text("To keep it after a restart, let pitayaOS Settings open at login.")
                            Button("Open General", action: openGeneral)
                        }
                    }
                }
                .foregroundStyle(.secondary)
            }
        }
    }
}

extension FanController.Choice {
    var title: String {
        switch self {
        case .automatic: String(localized: "Automatic")
        case .quieter: String(localized: "Quieter")
        case .cooler: String(localized: "Cooler")
        case .fullSpeed: String(localized: "Full Speed")
        }
    }

    var explanation: String {
        switch self {
        case .automatic: String(localized: "The fan speeds up when the processor gets warmer.")
        case .quieter: String(localized: "The fan speeds up later, and the processor gets warmer. This applies while pitayaOS Settings is running.")
        case .cooler: String(localized: "The fan speeds up earlier, which is louder. This applies while pitayaOS Settings is running.")
        case .fullSpeed: String(localized: "The fan always runs at full speed. This applies while pitayaOS Settings is running.")
        }
    }
}

extension FanController.Problem {
    var text: String {
        switch self {
        case .notPermitted: String(localized: "pitayaOS Settings isn't allowed to control the fan.")
        case .anotherApp: String(localized: "Another app is controlling the fan.")
        case .stalled: String(localized: "The fan stopped spinning at this speed, so it runs automatically again.")
        case .failed: String(localized: "The fan control isn't working right now.")
        }
    }

    var details: String {
        switch self {
        case .notPermitted: Wording.details(.notPermitted)
        case .failed(let error): Wording.details(error)
        case .anotherApp, .stalled: ""
        }
    }
}

/// How fast the fan is asked to run at each temperature, with a line where the processor is now.
private struct FanCurveChart: View {
    var state: FanControlState
    var shown: ShownReading
    private static let range = 30.0...90.0

    var body: some View {
        // Where any of the curves has a step. Between two of them nothing changes.
        let starts = [state.own, state.lowest, state.set].compactMap { $0 }.flatMap(\.steps).map(\.temperature).filter(Self.range.contains)
        let places = Set(starts + [Self.range.lowerBound, Self.range.upperBound]).sorted()
        Chart {
            ForEach(places, id: \.self) { place in
                LineMark(x: .value("Temperature", place), y: .value("Fan Power", state.level(at: place)))
            }
            .interpolationMethod(.stepEnd)
            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .foregroundStyle(.tint)
            if let temperature = shown.temperature, Self.range.contains(temperature) {
                RuleMark(x: .value("Now", temperature)).lineStyle(StrokeStyle(lineWidth: 1.5)).foregroundStyle(Color.secondary)
                    .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) { Text("Now").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .chartXScale(domain: Self.range)
        .chartYScale(domain: 0...1)
        .chartXAxis {
            AxisMarks(preset: .aligned, values: [40, 50, 60, 70, 80]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                AxisValueLabel { Text(Wording.temperature(value.as(Double.self))) }
            }
        }
        .chartYAxis {
            AxisMarks(values: [0, 0.5, 1]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                AxisValueLabel { Text(Wording.percent(value.as(Double.self) ?? 0)) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Fan power by temperature"))
        .accessibilityValue(Text(places.dropLast().map { "\(Wording.temperature($0)): \(Wording.percent(state.level(at: $0)))" }.joined(separator: ", ")))
    }
}
