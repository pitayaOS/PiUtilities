// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import PiPins
import SwiftUI

/// The header as it lies on the board, what a pin does, and who uses the pins. Only for looking.
struct PinsPane: View {
    var monitor: PinMonitor
    /// A place of the header, 1 to 40.
    @State private var selection: Int?

    init(monitor: PinMonitor, selection: Int? = nil) {
        self.monitor = monitor
        _selection = State(initialValue: selection)
    }

    var body: some View {
        PaneHeader(symbol: "cable.connector", color: .indigo, title: Pane.pins.title,
                   text: String(localized: "See what the 40 pins of the header are doing, and which apps are using them."))
            .onAppear { monitor.isPaneShown = true }
            .onDisappear { monitor.isPaneShown = false }
        if monitor.isAvailable {
            Section {
                HeaderDrawing(pins: monitor.pins, selection: $selection)
            } footer: {
                Text("This is the header with the USB ports on the right.").foregroundStyle(.secondary)
            }
            if let selection {
                PinSection(place: selection, pins: monitor.pins)
            }
            usersSection
            leftSection
        } else if let error = monitor.error {
            Section { Text(error.paneText).foregroundStyle(.secondary).help(error.description) }
        }
    }

    private var usersSection: some View {
        Section {
            let users = PinUser.all(of: monitor.pins)
            if users.isEmpty {
                Text("No pins are in use.").foregroundStyle(.secondary)
            }
            ForEach(users) { user in
                LabeledContent(user.name, value: user.pins)
            }
        } header: {
            Text("In Use")
        } footer: {
            Text("Only one app at a time can use a pin. Apps can share a bus, such as I2C.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var leftSection: some View {
        let users = PinUser.left(in: monitor.pins)
        if !users.isEmpty {
            Section {
                ForEach(users) { user in
                    LabeledContent(user.name, value: user.pins)
                }
            } header: {
                Text("Still Set")
            } footer: {
                Text("Apps that are no longer using these pins left them as they are. Any app can use them.").foregroundStyle(.secondary)
            }
        }
    }
}

/// Whoever has pins or has left some set, with all of theirs.
struct PinUser: Identifiable, Equatable {
    let id: PinStatus.Holder
    let numbers: [Int]

    var name: String { id.setter ?? id.title }
    var pins: String { String(localized: "GPIO \(numbers.map(String.init).formatted(.list(type: .and, width: .narrow)))") }

    /// In the order of their first pins.
    static func all(of pins: [PinStatus]) -> [PinUser] {
        grouped(pins.filter { $0.holder.isUser })
    }

    /// Nobody has these pins, but they are not as they were at the start.
    static func left(in pins: [PinStatus]) -> [PinUser] {
        grouped(pins.filter { $0.holder.setter != nil })
    }

    private static func grouped(_ pins: [PinStatus]) -> [PinUser] {
        var users: [PinUser] = []
        for pin in pins {
            if let index = users.firstIndex(where: { $0.id == pin.holder }) {
                users[index] = PinUser(id: pin.holder, numbers: users[index].numbers + [pin.id])
            } else {
                users.append(PinUser(id: pin.holder, numbers: [pin.id]))
            }
        }
        return users
    }
}

/// What one place of the header is.
private struct PinSection: View {
    var place: Int
    var pins: [PinStatus]

    var body: some View {
        let kind = HeaderPlace.all[place - 1]
        Section(kind.title) {
            LabeledContent("Place on the Header", value: place.formatted())
            if let pin = kind.status(in: pins) {
                LabeledContent("Function", value: pin.functionTitle)
                LabeledContent("Level", value: pin.levelTitle)
                LabeledContent("Resistor", value: pin.pullTitle)
                LabeledContent("Used By", value: pin.holder.title)
                if let setter = pin.holder.setter {
                    LabeledContent("Set By", value: setter)
                }
            }
        }
    }
}

/// Two rows of twenty. Place 1 is at the left of the lower row, as on the board.
private struct HeaderDrawing: View {
    var pins: [PinStatus]
    @Binding var selection: Int?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 2) {
                row(evens: true)
                row(evens: false)
            }
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()          // the ring around a pin shows it
            .onMoveCommand(perform: move)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Header"))
            VStack(spacing: 6) {
                legend([.power5V, .power3V3, .ground])
                legend([.used, .usedHigh, .left, .free])
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)      // each pin says it in words
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private func legend(_ looks: [PinLook]) -> some View {
        HStack(spacing: 14) {
            ForEach(looks, id: \.self) { look in
                HStack(spacing: 5) {
                    PinDot(look: look)
                    Text(look.title)
                }
            }
        }
    }

    private func row(evens: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<20, id: \.self) { column in
                cell(column * 2 + (evens ? 2 : 1), isLabelAbove: evens)
            }
        }
    }

    private func cell(_ place: Int, isLabelAbove: Bool) -> some View {
        let kind = HeaderPlace.all[place - 1], pin = kind.status(in: pins)
        let label = Text(kind.label).font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary)
        return VStack(spacing: 3) {
            if isLabelAbove { label }
            PinDot(look: kind.look(in: pins))
                .padding(3)
                .overlay { Circle().strokeBorder(ringColor(place), lineWidth: 2) }
            if !isLabelAbove { label }
        }
        .frame(width: 22)
        .contentShape(.rect)
        .onTapGesture {
            selection = place
            isFocused = true
        }
        .help(kind.title)
        .accessibilityElement()
        .accessibilityLabel(Text("Place \(place), \(kind.title)"))
        .accessibilityValue(Text(pin.map { "\($0.functionTitle), \($0.levelTitle), \(kind.look(in: pins) == .left ? PinLook.left.title : $0.holder.title)" } ?? ""))
        .accessibilityAddTraits(selection == place ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { selection = place }
        .accessibilitySortPriority(Double(-place))
    }

    /// Around the selected pin. Before one is selected, the focus is at the place where the arrow keys begin.
    private func ringColor(_ place: Int) -> Color {
        place != selection ?? (isFocused ? 1 : nil) ? .clear : isFocused ? .accentColor : .gray
    }

    private func move(_ direction: MoveCommandDirection) {
        guard let place = selection else {
            selection = 1
            return
        }
        let next = switch direction {
        case .left: place - 2
        case .right: place + 2
        case .up: place + place % 2         // from an odd place to the even one above it
        case .down: place - (1 - place % 2)
        @unknown default: place
        }
        if HeaderPlace.all.indices.contains(next - 1) { selection = next }
    }
}

/// How a place looks in the drawing.
enum PinLook: Hashable {
    case power5V, power3V3, ground, used, usedHigh, left, free

    var title: String {
        switch self {
        case .power5V: String(localized: "5 V")
        case .power3V3: String(localized: "3.3 V")
        case .ground: String(localized: "Ground")
        case .used: String(localized: "In Use")
        case .usedHigh: String(localized: "In Use, High")
        case .left: String(localized: "Still Set")
        case .free: String(localized: "Not in Use")
        }
    }

    var color: AnyShapeStyle {
        switch self {
        case .power5V: AnyShapeStyle(.red)
        case .power3V3: AnyShapeStyle(.orange)
        case .ground: AnyShapeStyle(.secondary)
        case .used, .usedHigh: AnyShapeStyle(.blue)
        case .left, .free: AnyShapeStyle(.quaternary)
        }
    }
}

private struct PinDot: View {
    var look: PinLook

    var body: some View {
        Circle().fill(look.color).frame(width: 14, height: 14)
            .overlay {
                if look == .usedHigh { Circle().fill(.white).frame(width: 6, height: 6) }
                if look == .left { Circle().strokeBorder(.blue, lineWidth: 2) }
            }
    }
}

extension HeaderPlace {
    var title: String {
        switch self {
        case .pin(let number): String(localized: "GPIO \(number)")
        case .ground: String(localized: "Ground")
        case .power3V3: String(localized: "3.3 V")
        case .power5V: String(localized: "5 V")
        }
    }

    /// Beside the pin, where there is room for two letters.
    var label: String {
        switch self {
        case .pin(let number): number.formatted()
        case .ground: "–"
        case .power3V3: "3V"
        case .power5V: "5V"
        }
    }

    func status(in pins: [PinStatus]) -> PinStatus? {
        guard case .pin(let number) = self else {
            return nil
        }
        return pins.first { $0.id == number }
    }

    func look(in pins: [PinStatus]) -> PinLook {
        switch self {
        case .ground: return .ground
        case .power3V3: return .power3V3
        case .power5V: return .power5V
        case .pin:
            guard let pin = status(in: pins), pin.holder.isUser else {
                return status(in: pins)?.holder.setter == nil ? .free : .left
            }
            return pin.isHigh == true ? .usedHigh : .used
        }
    }
}

extension PinStatus {
    /// A driver may also move a pin that has no function, as the flash's does with its chip select.
    var functionTitle: String {
        isGPIO || functionName == nil && isOutput ? isOutput ? String(localized: "Output") : String(localized: "Input") : functionName ?? String(localized: "None")
    }

    var levelTitle: String {
        switch isHigh {
        case true?: String(localized: "High")
        case false?: String(localized: "Low")
        case nil: Wording.notAvailable
        }
    }

    var pullTitle: String {
        switch pull {
        case .up: String(localized: "Pull-Up")
        case .down: String(localized: "Pull-Down")
        case .none: String(localized: "None")
        }
    }
}

extension PinStatus.Holder {
    /// Whoever set the pin and has left it so. Nobody has it now.
    var setter: String? {
        if case .leftBy(let name) = self { name } else { nil }
    }
    var isUser: Bool { self != .nobody && setter == nil }

    var title: String {
        switch self {
        case .nobody, .leftBy: String(localized: "Not in Use")
        case .thisProgram: String(localized: "pitayaOS Settings")
        case .program(let name, _): name
        case .bus(let name): name
        case .system(let name): String(localized: "macOS (\(name))")
        }
    }
}

extension PinError {
    /// In place of the drawing. What it is exactly is in the help text.
    var paneText: String {
        self == .noDriver ? String(localized: "The pins aren't available, because the driver RP1Header is missing.") : String(localized: "The pins couldn't be read.")
    }
}
