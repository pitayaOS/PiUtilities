// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import PiKit
import SwiftUI
import WidgetKit

/// Temperature, fan and state on the desktop, and in the wide size the temperature's last hours.
///
/// macOS decides when a widget may measure again, about every quarter of an hour at best. So it always says when it did.
struct BoardWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Board", provider: BoardProvider()) { entry in
            BoardWidgetContainer(entry: entry)
        }
        .configurationDisplayName("pitayaOS Settings")
        .description("See the temperature and the fan of your Raspberry Pi.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

nonisolated struct BoardEntry: TimelineEntry {
    var date: Date
    var identity: BoardIdentity?
    var reading = BoardReading()
    var history = TemperatureHistory()
}

/// Asks the board itself, so that the widget is right even when pitayaOS Settings does not run. The sandbox lets it read the I/O Registry, but not ask the
/// firmware: what only that knows comes from pitayaOS Settings, while it runs.
nonisolated struct BoardProvider: TimelineProvider {
    var board = Board(source: SystemBoard())
    var sharedThrottling = SharedThrottling()
    static let interval: TimeInterval = 15 * 60

    /// macOS draws bars in place of the values.
    func placeholder(in context: Context) -> BoardEntry {
        BoardEntry(date: .now, identity: BoardIdentity(modelIdentifier: "RaspberryPi5,1", usableMemory: 0))
    }

    func getSnapshot(in context: Context, completion: @escaping (BoardEntry) -> Void) {
        completion(entry(at: .now, defaults: .standard))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BoardEntry>) -> Void) {
        let entry = entry(at: .now, defaults: .standard)
        // Another Mac does not turn into a Raspberry Pi.
        completion(Timeline(entries: [entry], policy: entry.identity == nil ? .never : .after(entry.date + Self.interval)))
    }

    func entry(at date: Date, defaults: UserDefaults) -> BoardEntry {
        guard let identity = try? board.identity() else {
            return BoardEntry(date: date)
        }
        var reading = board.reading(.summary)
        reading.throttling = reading.throttling ?? sharedThrottling?.throttling
        var history = TemperatureHistory(defaults: defaults)
        history.add(reading.temperature, at: date)
        history.save(to: defaults)
        return BoardEntry(date: date, identity: identity, reading: reading, history: history)
    }
}

private struct BoardWidgetContainer: View {
    var entry: BoardEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        BoardWidgetView(entry: entry, isWide: family == .systemMedium)
            .containerBackground(.background, for: .widget)
    }
}
