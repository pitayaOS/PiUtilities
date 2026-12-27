// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import Testing

private final class Marker {}

/// What Raspberry Pi's own pinctrl printed on a Pi 5.
private func recording(_ number: String) throws -> String {
    let url = try #require(Bundle(for: Marker.self).url(forResource: "pinctrl-\(number)", withExtension: "txt"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// That board's pins, as our driver would tell them.
private func recordedPins() throws -> [HeaderPin] {
    try recording("01").split(separator: "\n").prefix(Int(kHeaderPins)).map { line in
        let words = line.split(separator: " ")
        var pin = HeaderPin()
        let function = words[1]
        pin.function = function == "no" ? 31 : function == "ip" || function == "op" ? 5 : UInt8(function.dropFirst())!
        pin.output = function == "op" ? 1 : 0
        pin.latch = function == "op" && words[2] == "dh" ? 1 : 0
        let pull = words[function == "op" ? 3 : 2], level = words[function == "op" ? 5 : 4]
        pin.pull = UInt8(pull == "pu" ? kGPIOPullUp : pull == "pd" ? kGPIOPullDown : kGPIOPullNone)
        (pin.level, pin.blind) = (level == "hi" ? 1 : 0, level == "--" ? 1 : 0)
        return pin
    }
}

private struct Result: Equatable {
    var status: Int32 = 0
    var output = "", complaints = ""
}

@Suite(.serialized) struct ToolTests {
    init() { sim_start() }

    private func run(_ command: String, pins: [HeaderPin]? = nil) -> Result {
        var result = Result()
        var tool = Tool(print: { result.output += $0 }, complain: { result.complaints += $0 })
        if let pins {
            tool.lookAtPins = {
                $0 = pins
                return Int32(PH_OK)
            }
        }
        result.status = tool.run(command.split(separator: " ").map(String.init))
        return result
    }

    private func pin(_ number: Int) -> HeaderPin {
        var pins = [HeaderPin](repeating: HeaderPin(), count: Int(kHeaderPins))
        #expect(ph_look(&pins) == PH_OK)
        return pins[number]
    }

    @Test(arguments: [
        ("-p", "02"), ("-P", "03"), ("get 2,14,17", "04"), ("lev 0-27", "05"), ("-p lev", "06"), ("funcs 0-27", "07"), ("foo", "10"),
        // The same in other words.
        ("2,14,17", "04"), ("get 17,2 ,14", "04"), ("level", "05"), ("funcs", "07"), ("-p get 1-40", "02"),
    ])
    func sameAsRaspberryPi(command: String, number: String) throws {
        let result = run(command, pins: try recordedPins())
        #expect(result == Result(status: command == "foo" ? 1 : 0, output: try recording(number)))
    }

    /// The original goes on with the chip's other pins.
    @Test func allPins() throws {
        let expected = try recording("01").split(separator: "\n").prefix(Int(kHeaderPins)).map { $0 + "\n" }.joined()
        #expect(run("", pins: try recordedPins()) == Result(output: expected))
        #expect(run("get", pins: try recordedPins()).output == expected)
    }

    @Test func lists() {
        func numbers(_ list: String) -> [Int] { run("get " + list).output.split(separator: "\n").map { Int($0.prefix(2).trimmingCharacters(in: .whitespaces))! } }
        #expect(numbers("4") == [4])
        #expect(numbers("21-18") == [18, 19, 20, 21])
        #expect(numbers("ID_SDA,GPIO9-11") == [0, 9, 10, 11])
        #expect(numbers("4 ,6 -8") == [4, 6, 7, 8])
        #expect(numbers("4,4") == [4])
        #expect(run("-p get GPIO17").output.hasPrefix("11: "))
        #expect(run("-p funcs 1-8").output.split(separator: "\n").count == 4, "power has no functions")
    }

    @Test(arguments: [
        ("get 28", "Unknown GPIO \"28\"\n"), ("get 4,", "Unknown GPIO \"\"\n"), ("get 4,x", "Unknown GPIO \"x\"\n"), ("4x", "Unknown command \"4x\"\n"),
        ("get 99999999999999999999", "Unknown GPIO \"99999999999999999999\"\n"), ("-p get 41", "Unknown GPIO \"41\"\n"),
        ("set", "Need GPIO number to set\n"), ("poll", "Need GPIO number to poll\n"), ("set 4", "Need a function or pull to set\n"),
        ("get 4 5", "Too many arguments\n"), ("set 4 up", "Unknown argument \"up\"\n"), ("set 4 a9", "Unknown argument \"a9\"\n"),
        ("-x", "Unknown option '-x' - try \"pinctrl help\"\n"), ("-P lev", "The -P option is only supported with the \"get\" command\n"),
        ("-P get 4", "The -P option shows the whole header and does not accept a GPIO/pin list\n"),
        ("-p set 1 op", "Pin 1 cannot be set\n"),
    ])
    func mistakes(command: String, message: String) {
        #expect(run(command) == Result(status: 1, output: message))
    }

    @Test func help() {
        let help = run("help")
        #expect(help.status == 0 && help.output.contains("pinctrl set 17 ip pd") && help.output.contains("\"no pd\" is refused") && help.output == run("-h").output)
        #expect(!help.output.contains("\\"))
        #expect(run("-l") == Result(output: "GPIO chips:\n  rp1 (28 gpios)\n"))
        #expect(run("-c bcm2835 funcs") == Result(status: 255, output: "No GPIO chips found\n"))
        // With -c the names are the chip's, not the board's.
        let functions = run("funcs").output
        #expect(run("-c rp1").output == functions.replacing("ID_SDA/", with: "").replacing("ID_SCL/", with: "") && functions.contains("ID_SDA/GPIO0"))
        #expect(run("-c rp1 funcs ID_SDA") == Result(status: 1, output: "Unknown GPIO \"ID_SDA\"\n") && run("ID_SDA").status == 0)
        #expect(run("-c").status == 255)
    }

    @Test func setsAndLeaves() {
        #expect(run("set 17 op pn dh") == Result())
        #expect(run("get 17").output == "17: op dh pn | hi // GPIO17 = output\n")
        #expect(pin(17).holder == UInt8(kPinLeft), "it stays when the tool has ended")
        #expect(run("17 dl") == Result())
        #expect(run("17").output == "17: op dl pn | lo // GPIO17 = output\n")
        #expect(run("17 pu") == Result() && pin(17).output == 1 && pin(17).level == 0 && pin(17).pull == UInt8(kGPIOPullUp), "only the pull has changed")
        #expect(run("-e set 17 ip").output == "17: ip    pu | hi // GPIO17 = input\n")
        #expect(run("17 op") == Result() && pin(17).level == 0)
        #expect(run("17 dh") == Result() && run("17 ip pd") == Result() && pin(17).level == 0)
        #expect(run("-e set 17 op").output == "17: op dh pd | hi // GPIO17 = output\n", "the chip remembers what it drove last")
        #expect(run("17 no") == Result())
        #expect(pin(17).holder == UInt8(kPinFree) && pin(17).function == 31 && pin(17).pull == UInt8(kGPIOPullDown) && pin(17).blind == 1)
        #expect(run("-p -e set 11 a5 pu").output == "11: ip    pu | hi // GPIO17 = input\n", "a5 is GPIO")
        #expect(run("4,6 op dh") == Result() && run("lev 4-6").output == "1 - 1\n")
    }

    /// An output that is high stays high while something else about it is set.
    @Test func keepsTheLevel() {
        #expect(run("17 op dh") == Result())
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOSetUp), true) {
            var levels: UInt32 = 0
            ph_read(&levels)
            wasHigh = levels >> 17 & 1 == 1
        }
        #expect(run("17 op pd") == Result())
        #expect(wasHigh && pin(17).level == 1 && pin(17).pull == UInt8(kGPIOPullDown))
    }

    /// Whatever the pin does, only its pull changes.
    @Test func onlyThePull() {
        #expect(run("-e set 17 pu").output == "17: no    pu | -- // GPIO17 = none\n")
        #expect(ph_claim(1 << 18) == PH_OK && ph_pwm(18, 1_000_000, 500_000, Int32(PH_PWM_HARDWARE)) == PH_OK && ph_keep(1 << 18, true) == PH_OK && ph_release(1 << 18) == PH_OK)
        #expect(sim_pwm(18, nil))
        let result = run("-e set 18 pd")
        #expect(result.output.hasPrefix("18: a3    pd | ") && result.status == 0)
        #expect(sim_pwm(18, nil), "the signal goes on")
    }

    /// Our own output has a space before the small numbers, and a script may cut the number out with it.
    @Test func numbersWithSpaces() {
        var output = ""
        let tool = Tool(print: { output += $0 }, complain: { output += $0 })
        #expect(tool.run(["get", " 4, 5,+6"]) == 0 && output == run("get 4-6").output)
        output = ""
        #expect(tool.run(["get", "4 "]) == 1 && output == "Unknown GPIO \"4 \"\n")
    }

    /// Two scripts at once: the other one lets go just when this one has been refused.
    @Test func inUseUntilJustNow() {
        sim_occupy(17, "pinctrl")
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOClaim), true) { sim_occupy(17, nil) }
        #expect(run("set 17 op dh") == Result() && pin(17).level == 1)
    }

    @Test func refuses() {
        #expect(run("17 dh") == Result(status: 1, output: "Can't set pin value, not an output\n"))
        #expect(pin(17).function == 31 && pin(17).holder == UInt8(kPinFree), "nothing has changed")
        #expect(run("17 op a3").complaints.contains("cannot be set to a3"))
        #expect(run("2 a3").complaints.contains("(SDA1)"))
        #expect(run("17 no pu").status == 1)
        sim_occupy(17, "blink")
        #expect(run("17 op") == Result(status: 1, complaints: "pinctrl: GPIO17 is in use by blink (process 4321).\n"))
        #expect(run("9 op").complaints == "pinctrl: GPIO9 is in use by macOS (NVRAM flash).\n")
        sim_occupy_by_bus(12, "Serial4")
        #expect(run("12 op").complaints == "pinctrl: GPIO12 is in use by the serial port Serial4.\n")
        #expect(run("17,18 op dh").status == 1 && pin(18).level == 1, "the others are set all the same, as with the original")
        sim_refuse(true)
        #expect(run("4 op").complaints.contains("sudo"))
        #expect(run("get 4").status == 0, "everybody may look")
    }

    @Test func withoutTheDriver() {
        sim_driver_away(true)
        let result = run("get")
        #expect(result.status == 255 && result.output.isEmpty && result.complaints.contains("driver RP1Header is not loaded"))
        #expect(run("set 4 op").status == 1)
        #expect(run("poll 4").status == 255)
        #expect(run("funcs 4").status == 0 && run("help").status == 0)
    }

    @Test func polls() {
        #expect(run("4,17 ip pd") == Result())
        var output = "", rounds = 0
        var tool = Tool(print: { output += $0 }, complain: { output += $0 })
        tool.goesOn = {
            rounds += 1
            if rounds == 3 { sim_drive(17, 1) }
            if rounds == 5 { sim_drive_together(1 << 4 | 1 << 17, 1 << 4) }
            return rounds < 7
        }
        #expect(tool.run(["poll", "4,17,18"]) == 0)
        let lines = output.split(separator: "\n").map(String.init)
        #expect(lines.filter { !$0.hasPrefix("+") } == [
            " 4: lo // GPIO4", "17: lo // GPIO17", "17: hi // GPIO17", " 4: hi // GPIO4", "17: lo // GPIO17",
        ])
        #expect(lines.filter { $0.hasPrefix("+") && $0.hasSuffix("us") }.count == 2 && lines[2].hasPrefix("+"))
        #expect(pin(18).holder == UInt8(kPinFree), "it takes no pin")
    }
}

/// Actions of the simulated header get no context.
nonisolated(unsafe) private var wasHigh = false
