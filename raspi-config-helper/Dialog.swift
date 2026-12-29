// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

struct MenuItem: Equatable {
    var name: String
    var about: String
}

enum Key: Equatable {
    case up, down, left, right, tab, backTab, enter, escape, erase, pageUp, pageDown, home, end
    case character(Character)

    /// The next key in what the Terminal has sent, and how many bytes it takes. `nil` if more has to come.
    static func first(in bytes: [UInt8]) -> (key: Key?, length: Int)? {
        guard let byte = bytes.first else { return nil }
        switch byte {
        case 0x1b:
            guard bytes.count > 1 else { return nil }
            guard bytes[1] == UInt8(ascii: "[") || bytes[1] == UInt8(ascii: "O") else { return (.escape, 1) }
            guard let end = bytes.dropFirst(2).firstIndex(where: { (0x40...0x7e).contains($0) }) else { return nil }
            let key: Key? = switch String(decoding: bytes[2...end], as: UTF8.self) {
            case "A": .up
            case "B": .down
            case "C": .right
            case "D": .left
            case "Z": .backTab
            case "H", "1~", "7~": .home
            case "F", "4~", "8~": .end
            case "5~": .pageUp
            case "6~": .pageDown
            default: nil
            }
            return (key, end + 1)
        case 0x0d, 0x0a: return (.enter, 1)
        case 0x09: return (.tab, 1)
        case 0x7f, 0x08: return (.erase, 1)
        case 0x03: return (.escape, 1)          // Control-C: as Cancel, so that the Terminal is always put back
        case 0..<0x20: return (nil, 1)
        case 0..<0x80: return (.character(Character(UnicodeScalar(byte))), 1)
        default:
            let length = byte >= 0xf0 ? 4 : byte >= 0xe0 ? 3 : 2
            guard bytes.count >= length else { return nil }
            return (String(bytes: bytes[0..<length], encoding: .utf8)?.first.map(Key.character), length)
        }
    }
}

/// One box: what is in it, and what the keys do. It knows nothing of the Terminal.
struct Box: Equatable {
    enum Content: Equatable {
        case text
        case list([MenuItem], selected: Int)
        case field(String, isSecret: Bool)
    }

    var title = ""
    var text = ""
    var content = Content.text
    var buttons: [String]
    /// The button in use, or `nil` while the list or the field has the keys.
    var button: Int?

    enum Outcome: Equatable { case button(Int), escape }

    mutating func press(_ key: Key) -> Outcome? {
        let hasContent = content != .text
        switch key {
        case .escape: return .escape
        case .enter: return .button(button ?? 0)
        case .tab: button = button.map { $0 + 1 < buttons.count ? $0 + 1 : hasContent ? nil : 0 } ?? 0
        case .backTab: button = button.map { $0 > 0 ? $0 - 1 : hasContent ? nil : buttons.count - 1 } ?? buttons.count - 1
        default:
            if let now = button {
                switch key {
                case .left, .up: button = now > 0 ? now - 1 : key == .up && hasContent ? nil : now
                case .right, .down: button = min(now + 1, buttons.count - 1)
                case .character(" "): return .button(now)
                default: break
                }
                return nil
            }
            switch content {
            case .text: break
            case .list(let items, let selected):
                var next = selected
                switch key {
                case .up: next -= 1
                case .down: next += 1
                case .pageUp: next -= 10
                case .pageDown: next += 10
                case .home: next = 0
                case .end: next = items.count - 1
                case .right: button = 0
                case .character(let typed):
                    // The next one that begins with it, as in whiptail.
                    let order = Array(items.indices[(selected + 1)...]) + Array(items.indices[...selected])
                    next = order.first { items[$0].name.lowercased().hasPrefix(typed.lowercased()) } ?? selected
                default: break
                }
                content = .list(items, selected: min(max(next, 0), items.count - 1))
            case .field(var value, let isSecret):
                switch key {
                case .erase: _ = value.popLast()
                case .down: button = 0
                case .character(let typed): value.append(typed)
                default: break
                }
                content = .field(value, isSecret: isSecret)
            }
        }
        return nil
    }

    // MARK: Drawing

    enum Style: Equatable { case plain, title, selected, field }
    struct Run: Equatable { var text: String; var style = Style.plain }

    static func wrapped(_ text: String, _ width: Int) -> [String] {
        text.components(separatedBy: "\n").flatMap { line -> [String] in
            var lines = [""]
            for word in line.split(separator: " ", omittingEmptySubsequences: false) {
                var word = String(word)
                if !lines[lines.count - 1].isEmpty, lines[lines.count - 1].count + 1 + word.count > width { lines.append("") }
                while word.count > width { lines[lines.count - 1] = String(word.prefix(width)); word.removeFirst(width); lines.append("") }
                lines[lines.count - 1] += (lines[lines.count - 1].isEmpty ? "" : " ") + word
            }
            return lines
        }
    }

    private static func fitted(_ text: String, _ width: Int) -> String {
        text.count > width ? String(text.prefix(max(width, 0))) : text + String(repeating: " ", count: width - text.count)
    }

    /// The lines between the borders, each `width` characters wide, and no more than `height`.
    func lines(width: Int, height: Int) -> [[Run]] {
        let inner = width - 2
        func line(_ text: String, _ style: Style = .plain) -> [Run] { [Run(text: " "), Run(text: Self.fitted(text, inner), style: style), Run(text: " ")] }
        var top = text.isEmpty ? [] : Self.wrapped(text, inner)
        var middle: [[Run]] = []
        let ending = 3                          // an empty line, the buttons, an empty line
        switch content {
        case .text: break
        case .field(let value, let isSecret):
            let shown = isSecret ? String(repeating: "*", count: value.count) : value
            middle = [line(""), line(String(shown.suffix(inner - 1)) + (button == nil ? "_" : ""), .field)]
        case .list(let items, let selected):
            top = Array(top.prefix(max(height - ending - 4, 0)))
            let room = min(max(height - ending - top.count - 2, 1), items.count)
            let first = min(max(selected - room / 2, 0), items.count - room)
            let names = (items.map(\.name.count).max() ?? 0) + 2
            middle = [line("")]
            for index in first..<(first + room) {
                let more = index == first && first > 0 ? "^" : index == first + room - 1 && first + room < items.count ? "v" : " "
                middle.append(line(Self.fitted(Self.fitted(items[index].name, names) + items[index].about, inner - 2) + " " + more, index == selected ? .selected : .plain))
            }
        }
        // What does not fit is cut in the text and never in the buttons.
        top = Array(top.prefix(max(height - ending - middle.count, 0)))
        let labels = buttons.map { "<\($0)>" }, gap = max((inner - labels.map(\.count).reduce(0, +)) / (labels.count + 1), 1)
        var row = [Run(text: " ")], used = 0
        for (index, label) in labels.enumerated() {
            row += [Run(text: String(repeating: " ", count: gap)), Run(text: label, style: button == index ? .selected : .plain)]
            used += gap + label.count
        }
        row.append(Run(text: String(repeating: " ", count: max(inner - used, 0) + 1)))
        return top.map { line($0) } + middle + [line(""), row, line("")]
    }
}

/// The boxes in a Terminal, over SSH as well. It only needs cursor movement and colours of a VT100 with ANSI colours.
final class Terminal {
    private var before = termios(), isOpen = false, bytes: [UInt8] = []
    var backTitle = ""
    /// As the script asks for it, with the borders.
    var height = 20, width = 60
    private let hasLines = ["LC_ALL", "LC_CTYPE", "LANG"].compactMap { ProcessInfo.processInfo.environment[$0] }.first { !$0.isEmpty }?.uppercased().contains("UTF-8") == true

    private func open() {
        guard !isOpen else { return }
        tcgetattr(STDIN_FILENO, &before)
        var raw = before
        cfmakeraw(&raw)
        raw.c_oflag |= tcflag_t(OPOST)
        withUnsafeMutableBytes(of: &raw.c_cc) { $0[Int(VMIN)] = 0; $0[Int(VTIME)] = 1 }
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        isOpen = true
        put("\u{1b}[?25l")
    }

    private func close() {
        guard isOpen else { return }
        put("\u{1b}[0m\u{1b}[2J\u{1b}[H\u{1b}[?25h")
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &before)
        isOpen = false
    }

    private func put(_ text: String) { FileHandle.standardOutput.write(Data(text.utf8)) }

    /// `nil` if the Terminal has gone.
    private func key() -> Key? {
        var silent = 0
        while true {
            if let (key, length) = Key.first(in: bytes) {
                bytes.removeFirst(length)
                if let key { return key }
                continue
            }
            var buffer = [UInt8](repeating: 0, count: 64)
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            if count > 0 {
                bytes += buffer[0..<count]
            } else if count < 0, errno != EINTR {
                return nil
            } else if !bytes.isEmpty {
                // Nothing came after it: the escape key itself, or half a character.
                let isEscape = bytes[0] == 0x1b
                bytes = []
                if isEscape { return .escape }
            } else if count == 0 {
                silent += 1
                if silent % 20 == 0, tcgetpgrp(STDIN_FILENO) < 0 { return nil }
            }
        }
    }

    private func draw(_ box: Box) {
        var size = winsize()
        let isKnown = ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_col > 0 && size.ws_row > 0
        let columns = isKnown ? Int(size.ws_col) : 80, rows = isKnown ? Int(size.ws_row) : 24
        let width = max(min(self.width, columns), 20), height = max(min(self.height, rows - 1), 6)
        let lines = box.lines(width: width - 2, height: height - 2)
        let left = max((columns - width) / 2, 0), top = max((rows - lines.count - 2) / 2, 1)
        let (h, v, corners) = hasLines ? ("─", "│", ["┌", "┐", "└", "┘"]) : ("-", "|", ["+", "+", "+", "+"])
        let back = "\u{1b}[0;37;44m", window = "\u{1b}[0;30;47m"
        func style(_ style: Box.Style) -> String {
            switch style {
            case .plain: window
            case .title: "\u{1b}[0;31;47m"
            case .selected: "\u{1b}[0;1;37;41m"
            case .field: "\u{1b}[0;37;44m"
            }
        }
        var text = back + "\u{1b}[2J\u{1b}[H" + String(backTitle.prefix(columns))
        func go(_ row: Int) { text += "\u{1b}[\(top + row + 1);\(left + 1)H" }
        go(0)
        let title = box.title.isEmpty ? "" : " " + String(box.title.prefix(width - 6)) + " "
        let before = (width - 2 - title.count) / 2
        text += window + corners[0] + String(repeating: h, count: before) + style(.title) + title + window + String(repeating: h, count: width - 2 - title.count - before) + corners[1]
        for (index, line) in lines.enumerated() {
            go(index + 1)
            text += window + v + line.map { style($0.style) + $0.text }.joined() + window + v
        }
        go(lines.count + 1)
        text += window + corners[2] + String(repeating: h, count: width - 2) + corners[3] + back
        put(text)
    }

    /// The box as it was when a button was pressed, and which one. `nil` is the escape key.
    func show(_ box: Box) -> (box: Box, button: Int?) {
        open()
        defer { close() }
        var box = box
        while true {
            draw(box)
            guard let key = key() else { return (box, nil) }
            switch box.press(key) {
            case nil: continue
            case .escape: return (box, nil)
            case .button(let index): return (box, index)
            }
        }
    }
}
