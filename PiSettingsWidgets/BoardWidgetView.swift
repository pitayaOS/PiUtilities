// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Charts
import PiKit
import SwiftUI
import WidgetKit

struct BoardWidgetView: View {
    var entry: BoardEntry
    var isWide: Bool

    var body: some View {
        if entry.identity != nil {
            HStack(spacing: 16) {
                values
                if isWide {
                    TemperatureChart(history: entry.history, end: entry.date)
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "cpu").font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
                Text("This Mac isn't a Raspberry Pi.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var values: some View {
        let alerts = alerts
        let status = BoardStatus(isRaspberryPi: true, alerts: alerts, isComplete: entry.reading.throttling != nil,
                                 fanFault: entry.reading.fan?.fault)
        let color = BoardAlert.allCases.first(where: alerts.contains)?.color
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("Temperature").font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Image(systemName: status.symbol).font(.callout).foregroundStyle(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                    .widgetAccentable().accessibilityHidden(true)
            }
            Text(Wording.temperature(entry.reading.temperature))
                .font(entry.reading.temperature == nil ? .title3 : .system(size: 38, weight: .regular)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength: 0)
            Group {
                Text(status.title).foregroundStyle(status.isAlert ? .primary : .secondary)
                Text("Fan: \(Wording.fan(entry.reading.fan))").foregroundStyle(.secondary)
                Text("At \(entry.date.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
            }
            .font(.caption).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: isWide ? 128 : .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var alerts: Set<BoardAlert> {
        var tracker = AlertTracker()
        _ = tracker.update(with: entry.reading, at: 0)
        return tracker.active
    }
}

/// One line, broken where nobody has measured. The scale stays the same, so that a calm day looks calm.
struct TemperatureChart: View {
    var history: TemperatureHistory
    var end: Date

    var body: some View {
        let temperatures = history.samples.map(\.temperature)
        Chart {
            ForEach(Array(history.segments.enumerated()), id: \.offset) { index, samples in
                ForEach(samples, id: \.self) { sample in
                    LineMark(x: .value("Time", sample.date), y: .value("Temperature", sample.temperature), series: .value("Part", index))
                }
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if let last = history.samples.last {
                PointMark(x: .value("Time", last.date), y: .value("Temperature", last.temperature)).symbolSize(50)
            }
        }
        .foregroundStyle(.tint)
        .chartXScale(domain: (end - TemperatureHistory.span)...end, range: .plotDimension(endPadding: 5))
        .chartYScale(domain: min(30, temperatures.min() ?? 30)...max(90, temperatures.max() ?? 90))
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 4)) { value in
                AxisGridLine()
                if let date = value.as(Date.self), Self.hasRoom(at: date, until: end) {
                    AxisValueLabel(format: .dateTime.hour())
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: [40, 60, 80]) { value in
                AxisGridLine()
                AxisValueLabel { Text(verbatim: "\(value.as(Int.self) ?? 0)°") }
            }
        }
        .widgetAccentable()
        .accessibilityLabel(Text("Temperature in the Last 12 Hours"))
    }

    /// Whether a label such as "10 AM", which begins at its line, fits before the axis ends. It would be cut to dots.
    static func hasRoom(at date: Date, until end: Date) -> Bool {
        end.timeIntervalSince(date) >= 2.5 * 3600
    }
}
