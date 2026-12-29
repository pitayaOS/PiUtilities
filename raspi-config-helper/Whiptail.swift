// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The part of the command whiptail that raspi-config uses, with its arguments and its ways to answer: macOS has no such command.
/// What was chosen or typed goes to the standard error, and the exit status is 0 for the first button, 1 for the second and 255 for the escape key.
struct Whiptail: Equatable {
    enum Kind: String { case menu, yesno, msgbox, inputbox, passwordbox }

    var kind: Kind
    var title = "", backTitle = ""
    var text: String
    var height: Int, width: Int
    var items: [MenuItem] = []
    var first = ""
    var isNo = false
    var ok: String?, cancel: String?

    /// `nil` if whiptail would not understand it either.
    init?(_ arguments: [String]) {
        var kind: Kind?, words: [String] = [], rest = arguments[...]
        while let word = rest.popFirst() {
            switch word {
            case "--title", "--backtitle", "--default-item", "--ok-button", "--cancel-button":
                guard let value = rest.popFirst() else { return nil }
                switch word {
                case "--title": title = value
                case "--backtitle": backTitle = value
                case "--default-item": first = value
                case "--ok-button": ok = value
                default: cancel = value
                }
            case "--defaultno": isNo = true
            default:
                if word.hasPrefix("--"), let found = Kind(rawValue: String(word.dropFirst(2))) {
                    guard kind == nil else { return nil }
                    kind = found
                } else {
                    words.append(word)
                }
            }
        }
        // whiptail itself makes new lines of the two characters \n, whatever the shell does with them.
        guard let kind, words.count >= 3, let height = Int(words[1]), let width = Int(words[2]) else { return nil }
        self.kind = kind
        text = words[0].replacingOccurrences(of: "\\n", with: "\n")
        self.height = height
        self.width = width
        let more = Array(words.dropFirst(3))
        switch kind {
        case .menu:
            guard more.count >= 3, more.count % 2 == 1, Int(more[0]) != nil else { return nil }
            items = stride(from: 1, to: more.count, by: 2).map { MenuItem(name: more[$0], about: more[$0 + 1]) }
        case .inputbox: first = more.first ?? ""
        default: break
        }
    }

    var box: Box {
        let both = [ok ?? "Ok", cancel ?? "Cancel"]
        return switch kind {
        case .menu: Box(title: title, text: text, content: .list(items, selected: items.firstIndex { $0.name == first } ?? 0), buttons: both)
        case .yesno: Box(title: title, text: text, buttons: ["Yes", "No"], button: isNo ? 1 : 0)
        case .msgbox: Box(title: title, text: text, buttons: [ok ?? "Ok"], button: 0)
        case .inputbox: Box(title: title, text: text, content: .field(first, isSecret: false), buttons: both)
        case .passwordbox: Box(title: title, text: text, content: .field("", isSecret: true), buttons: both)
        }
    }

    static func answer(_ box: Box, _ button: Int?) -> ToolResult {
        guard let button else { return ToolResult(status: 255) }
        guard button == 0 else { return ToolResult(status: 1) }
        return switch box.content {
        case .text: ToolResult()
        case .field(let value, _): ToolResult(error: value)
        case .list(let items, let selected): ToolResult(error: items[selected].name)
        }
    }

    func run() -> ToolResult {
        let terminal = Terminal()
        terminal.backTitle = backTitle
        terminal.height = height
        terminal.width = width
        let result = terminal.show(box)
        return Self.answer(result.box, result.button)
    }
}
