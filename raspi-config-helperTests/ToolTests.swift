// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import PiKit
import Testing

struct ToolTests {
    private func ask(_ question: String, _ mac: SimulatedMac = SimulatedMac(), _ state: SimulatedBoard.State = .init()) -> ToolResult {
        Tool(board: SimulatedBoard(state), mac: mac, bootMode: SimulatedBootMode(nil)).run(["nonint", question])
    }

    private let on = ToolResult(output: "0\n"), off = ToolResult(output: "1\n")

    private func isNotHere(_ result: ToolResult) -> Bool {
        result.output.isEmpty && result.error.hasPrefix("raspi-config: ") && result.error.hasSuffix("\n") && result.status == 69
    }

    @Test func sharing() {
        #expect(ask("get_hostname") == ToolResult(output: "raspberrypi\n"))
        #expect(ask("get_ssh") == on && ask("get_vnc") == off)
        var mac = SimulatedMac()
        mac.on = [.screenSharing: true]
        mac.hostName = nil
        #expect(ask("get_vnc", mac) == on && isNotHere(ask("get_ssh", mac)) && isNotHere(ask("get_hostname", mac)))
    }

    @Test func automaticLogin() {
        #expect(ask("get_autologin") == off && ask("get_autologin_desktop") == off && ask("get_autologin_cli") == off && ask("get_boot_cli") == off)
        var mac = SimulatedMac()
        mac.automaticLogin = .some("pi")
        #expect(ask("get_autologin", mac) == on && ask("get_autologin_desktop", mac) == on && ask("get_autologin_cli", mac) == off)
        #expect(SystemMac.automaticLogin(user: "pi", hasPassword: true) == "pi" && SystemMac.automaticLogin(user: "pi", hasPassword: false) == nil)
        #expect(SystemMac.automaticLogin(user: "", hasPassword: true) == nil && SystemMac.automaticLogin(user: nil, hasPassword: true) == nil)
        mac.automaticLogin = nil
        #expect(isNotHere(ask("get_autologin", mac)))
    }

    @Test func wifi() {
        var mac = SimulatedMac()
        #expect(ask("list_wlan_interfaces") == ToolResult(output: "en0\n"))
        mac.wifiInterfaces = ["en0", "en1"]
        #expect(ask("list_wlan_interfaces", mac) == ToolResult(output: "en0\nen1\n"))
        mac.wifiInterfaces = []
        #expect(ask("list_wlan_interfaces", mac) == ToolResult())
        mac.wifiInterfaces = nil
        #expect(isNotHere(ask("list_wlan_interfaces", mac)))
    }

    /// The simulated board has the flash chip for macOS's settings on SPI0, and the console on the first serial port.
    @Test func header() {
        #expect(ask("get_i2c") == on && ask("get_spi") == off && ask("get_serial_hw") == on && ask("get_serial_cons") == on)
        var mac = SimulatedMac()
        mac.header?.ports = [.init(kind: HeaderPorts.i2c, name: "I2C3"), .init(kind: HeaderPorts.spi, name: "SPI1"), .init(kind: HeaderPorts.serial, name: "Serial0")]
        #expect(ask("get_i2c", mac) == off && ask("get_spi", mac) == on && ask("get_serial_hw", mac) == on && ask("get_serial_cons", mac) == off)
        mac.header?.ports = [.init(kind: HeaderPorts.i2c, name: "I2C1", heldBack: "somebody"), .init(kind: HeaderPorts.serial, name: "Serial4")]
        #expect(ask("get_i2c", mac) == off && ask("get_serial_hw", mac) == off && ask("get_serial_cons", mac) == off)
        // The driver took it away after an error: its name stays, the port is gone.
        mac.header?.ports = [.init(kind: HeaderPorts.serial, name: "Serial0", heldBack: "it has failed")]
        #expect(ask("get_serial_hw", mac) == off && ask("get_serial_cons", mac) == off)
        mac.header = nil
        for question in ["get_i2c", "get_spi", "get_serial_hw", "get_serial_cons"] { #expect(isNotHere(ask(question, mac))) }
    }

    @Test func board() {
        var state = SimulatedBoard.State()
        #expect(ask("get_pci") == on && ask("get_usb_current") == on)
        state.pcieLink?.generation = 2
        state.usbMaxCurrent = false
        #expect(ask("get_pci", SimulatedMac(), state) == off && ask("get_usb_current", SimulatedMac(), state) == off)
        state.pcieLink = nil
        #expect(ask("get_pci", SimulatedMac(), state).error.contains("nothing is connected"))
        let silent = Tool(board: SystemBoard(model: "RaspberryPi5,1", linkProperties: { [:] }), mac: SimulatedMac(), bootMode: SimulatedBootMode(nil)).run(["nonint", "get_pci"])
        #expect(isNotHere(silent) && silent.error.contains("has not said"))
        #expect(isNotHere(ask("get_pci", SimulatedMac(), state)) && isNotHere(ask("get_usb_current", SimulatedMac(), .withoutFirmware)))
    }

    @Test func light() {
        let board = SimulatedBoard()
        let tool = Tool(board: board, mac: SimulatedMac(), bootMode: SimulatedBootMode(nil), isRoot: false)
        func run(_ words: String...) -> ToolResult { tool.run(["nonint"] + words) }
        #expect(run("get_leds") == off && run("do_leds", "0") == ToolResult() && run("get_leds") == on)
        #expect(run("do_leds", "1") == ToolResult() && run("get_leds") == off)
        for words in [["do_leds"], ["do_leds", "2"], ["do_leds", "on"]] { #expect(tool.run(["nonint"] + words).status == 64) }
        #expect(tool.run(["batch", "do_leds"]).status == 69)
        for (error, status) in [(BoardError.notPermitted, 77), (.failed(5), 1), (.unsupported(nil), 69)] as [(BoardError, Int32)] {
            board.update { $0.setStatusLightError = error }
            #expect(run("do_leds", "0").status == status && run("do_leds", "0").error.hasPrefix("raspi-config: ") && run("get_leds") == off)
        }
        board.update { $0.statusLight = nil }
        #expect(isNotHere(run("get_leds")) && isNotHere(run("do_leds", "0")))
        #expect(Tool(board: SystemBoard(model: "Mac16,1"), mac: SimulatedMac(), bootMode: SimulatedBootMode(nil)).run(["nonint", "do_leds", "0"]).error.contains("not a Raspberry Pi"))
    }

    /// The exit status is the answer, as for the shell's `if`.
    @Test func model() {
        func status(_ question: String, _ state: SimulatedBoard.State = .init()) -> Int32 {
            let result = ask(question, SimulatedMac(), state)
            #expect(result.output.isEmpty)
            return result.status
        }
        #expect(status("is_pi") == 0 && status("is_pifive") == 0 && status("is_64bit") == 0 && status("has_nvme") == 0 && status("gpu_has_mmu") == 0)
        for question in ["is_pione", "is_pitwo", "is_pithree", "is_pifour", "is_pizero", "is_cmfour", "is_cmfive", "is_pi500", "is_pihundred", "is_live"] { #expect(status(question) == 1) }
        #expect(ask("get_pi_type").output == "5\n" && ask("get_is_live").output == "0\n")
        for (code, questions) in [(0xd04180, ["is_cmfive"]), (0xd041a0, ["is_cmfive"]), (0xd04190, ["is_pi500", "is_pihundred"])] as [(UInt32, [String])] {
            var state = SimulatedBoard.State()
            state.revision = BoardRevision(code: code)
            for question in ["is_cmfive", "is_pi500", "is_pihundred"] { #expect(status(question, state) == (questions.contains(question) ? 0 : 1)) }
            #expect(status("is_pifive", state) == 0)
        }
        #expect(status("is_cmfive", .withoutFirmware) == 69 && status("is_pifive", .withoutFirmware) == 0)
    }

    @Test func anotherMac() {
        let tool = Tool(board: SystemBoard(model: "Mac16,1"), mac: SimulatedMac(), bootMode: SimulatedBootMode(nil))
        #expect(tool.run(["nonint", "get_pi_type"]).output == "-1\n" && tool.run(["nonint", "is_pi"]).status == 1 && tool.run(["nonint", "is_cmfive"]).status == 1)
        for question in ["get_i2c", "get_pci", "get_usb_current"] { #expect(tool.run(["nonint", question]).error.contains("not a Raspberry Pi")) }
        #expect(tool.run(["nonint", "get_ssh"]) == on)
    }

    /// Every question is answered or refused, and none both.
    @Test func everyQuestion() {
        #expect(Set(Tool.questions).count == Tool.questions.count && Set(Tool.questions).isDisjoint(with: Tool.leftOut.keys))
        for question in Tool.questions { #expect(ask(question).status <= 1, "\(question)") }
        for question in Tool.leftOut.keys { #expect(isNotHere(ask(question)), "\(question)") }
        #expect(ask("get_nonsense").status == 127 && ask("get_nonsense").output.isEmpty)
    }

    @Test func changesNothing() {
        #expect(isNotHere(ask("do_i2c")) && isNotHere(ask("set_config_var")) && ask("do_ssh").error.contains("Remote Login"))
    }

    @Test func batch() {
        let tool = Tool(board: SimulatedBoard(), mac: SimulatedMac(), bootMode: SimulatedBootMode(nil))
        #expect(tool.run(["batch", "get_ssh", "get_vnc", "is_pi500"]) == ToolResult(output: "get_ssh 0\nget_vnc 1\nis_pi500 \n"))
        let result = tool.run(["batch", "get_onewire", "get_i2c"])
        #expect(result.output == "get_onewire \nget_i2c 0\n" && result.status == 69 && result.error.contains("get_onewire"))
    }

    @Test func usage() {
        let tool = Tool(board: SimulatedBoard(), mac: SimulatedMac(), bootMode: SimulatedBootMode(nil))
        #expect(tool.run([]).output == Tool.usage && tool.run(["--help"]) == tool.run([]))
        for words in [["nonint"], ["batch"], ["--expand-rootfs"]] { #expect(tool.run(words).status == 64 && tool.run(words).output.isEmpty) }
        #expect(tool.run(["nonint", "get_i2c", "more"]) == on)
    }

    /// The driver's names, against the contract.
    @Test func names() throws {
        let header = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../PiHeader/HeaderCalls.h"), encoding: .utf8)
        for (constant, value) in [("kHeaderGPIOService", HeaderPorts.driver), ("kHeaderI2CService", HeaderPorts.i2c), ("kHeaderSPIService", HeaderPorts.spi),
                                  ("kHeaderSerialService", HeaderPorts.serial), ("kHeaderNameProperty", HeaderPorts.nameProperty), ("kHeaderHeldBackProperty", HeaderPorts.heldBackProperty)] {
            #expect(header.contains("#define \(constant) \"\(value)\""))
        }
    }

    /// On whatever Mac the tests run: the ways to ask macOS work, and nothing is held against what it says.
    @Test func thisMac() {
        let mac = SystemMac()
        #expect(mac.hostName?.isEmpty == false && mac.wifiInterfaces != nil && mac.automaticLogin != nil)
        #expect(mac.isOn(.remoteLogin) != nil && mac.isOn(.screenSharing) != nil)
    }
}
