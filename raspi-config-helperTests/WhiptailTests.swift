// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing

struct WhiptailTests {
    private let menu = ["--title", "T", "--menu", "Boot Options", "18", "80", "11", "--cancel-button", "Back", "--ok-button", "Select", "B1 Console", "Text console", "B2 Desktop", "Desktop GUI", "C3", ""]

    private func press(_ arguments: [String], _ keys: Key...) -> ToolResult? {
        guard var box = Whiptail(arguments)?.box else { return nil }
        for key in keys {
            switch box.press(key) {
            case nil: continue
            case .escape: return Whiptail.answer(box, nil)
            case .button(let index): return Whiptail.answer(box, index)
            }
        }
        return nil
    }

    @Test func menus() {
        #expect(press(menu, .enter) == ToolResult(error: "B1 Console") && press(menu, .down, .enter) == ToolResult(error: "B2 Desktop"))
        #expect(press(menu, .up, .enter)?.error == "B1 Console" && press(menu, .end, .down, .enter)?.error == "C3" && press(menu, .end, .home, .enter)?.error == "B1 Console")
        #expect(press(menu, .tab, .tab, .enter) == ToolResult(status: 1) && press(menu, .down, .right, .enter)?.error == "B2 Desktop" && press(menu, .right, .right, .enter)?.status == 1)
        #expect(press(menu, .escape) == ToolResult(status: 255) && press(menu, .tab, .tab, .tab, .down, .enter)?.error == "B2 Desktop")
        #expect(press(menu, .character("c"), .enter)?.error == "C3" && press(menu, .character("b"), .enter)?.error == "B2 Desktop" && press(menu, .character("x"), .enter)?.error == "B1 Console")
        #expect(press(["--default-item", "C3"] + menu, .enter)?.error == "C3")
        #expect(Whiptail(menu)?.box.buttons == ["Select", "Back"])
    }

    @Test func others() {
        let question = ["--yesno", "Really?", "20", "60", "2"], field = ["--inputbox", "Name", "20", "60", "pi"], secret = ["--passwordbox", "Secret", "20", "60"]
        #expect(press(question, .enter) == ToolResult() && press(question + ["--defaultno"], .enter) == ToolResult(status: 1) && press(question + ["--defaultno"], .left, .enter) == ToolResult())
        #expect(press(["--msgbox", "Done", "20", "60", "1"], .enter) == ToolResult() && press(["--msgbox", "Done", "20", "60"], .tab, .enter) == ToolResult())
        #expect(press(field, .erase, .character("5"), .enter) == ToolResult(error: "p5") && press(field, .tab, .tab, .enter)?.status == 1 && press(field, .character(" "), .enter)?.error == "pi ")
        #expect(press(secret, .character("ü"), .character("$"), .enter) == ToolResult(error: "ü$"))
        let text = Whiptail(["--msgbox", "one\\ntwo", "20", "60"])?.text
        #expect(text == "one\ntwo")
    }

    @Test func wrongCalls() {
        for words in [[], ["--menu"], ["--menu", "a", "1", "2", "3", "x"], ["--menu", "a", "1", "2", "3"], ["--yesno", "a", "b", "c"], ["--title"], ["--yesno", "--msgbox", "a", "1", "2"]] { #expect(Whiptail(words) == nil) }
    }

    @Test func keys() {
        func all(_ text: String) -> [Key?] {
            var bytes = Array(text.utf8), keys: [Key?] = []
            while let (key, length) = Key.first(in: bytes) { keys.append(key); bytes.removeFirst(length) }
            return keys
        }
        #expect(all("\u{1b}[A\u{1b}OB\u{1b}[C\u{1b}[D\t\u{1b}[Z\r\u{7f}ä€") == [.up, .down, .right, .left, .tab, .backTab, .enter, .erase, .character("ä"), .character("€")])
        #expect(all("\u{1b}[5~\u{1b}[6~\u{1b}[H\u{1b}[4~\u{1b}[15~x\u{3}") == [.pageUp, .pageDown, .home, .end, nil, .character("x"), .escape])
        #expect(Key.first(in: [0x1b]) == nil && Key.first(in: [0x1b, 0x5b]) == nil && Key.first(in: [0xc3]) == nil && Key.first(in: [0x1b, 0x61])?.key == .escape)
    }

    /// Nothing sticks out of the box, whatever its size, and the buttons and the chosen line are always there.
    @Test func drawing() throws {
        let items = (0..<430).map { MenuItem(name: "Item \($0)", about: String(repeating: "long ", count: 30)) }
        for (width, height) in [(18, 6), (58, 18), (118, 16)] {
            for selected in [0, 1, 200, 429] {
                let box = Box(text: String(repeating: "Some words here. ", count: 40), content: .list(items, selected: selected), buttons: ["Ok", "Cancel"])
                let lines = box.lines(width: width, height: height)
                let isWide = lines.allSatisfy { $0.map(\.text.count).reduce(0, +) >= width }
                #expect(lines.count <= height && isWide)
                let chosen = lines.joined().first { $0.style == .selected }?.text ?? ""
                #expect(chosen.hasPrefix("Item \(selected)".prefix(width - 4)))
                #expect(lines.joined().contains { $0.text == "<Ok>" })
            }
        }
        let secret = Box(text: "", content: .field("abc", isSecret: true), buttons: ["Ok"]).lines(width: 40, height: 10).joined().map(\.text).joined()
        #expect(secret.contains("***_") && !secret.contains("abc"))
        #expect(Box.wrapped("one two three", 7) == ["one two", "three"] && Box.wrapped("abcdefgh", 3) == ["abc", "def", "gh"] && Box.wrapped("a\n\nb", 9) == ["a", "", "b"])
    }

    @Test func words() {
        #expect(Person.locale("en_GB.UTF-8") == "en_GB" && Person.locale("de_DE") == "de_DE" && Person.locale("xx_YY") == nil && Person.locale("en; rm") == nil && Person.locale("") == nil)
        #expect(Person.languages(["de-DE", "en-GB"], with: "en_GB") == ["en-GB", "de-DE"] && Person.languages([], with: "fr_FR") == ["fr-FR"])
        #expect(Person.word(for: URL(filePath: "/Applications/Google Chrome.app")) == "googlechrome")
    }
}
