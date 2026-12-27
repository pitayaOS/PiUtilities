// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit
import Testing

/// What Raspberry Pi's own vcgencmd printed on a Pi 5, command by command, with its exit status.
private struct Recording {
    var output: [String: String] = [:]
    var status: [String: Int32] = [:]

    init() throws {
        let url = try #require(Bundle(for: Marker.self).url(forResource: "vcgencmd-pi5", withExtension: "txt"))
        var command: String?
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("=== ") {
                command = line.hasPrefix("=== vcgencmd ") ? String(line.dropFirst(13)) : nil
                if let command {
                    output[command] = ""
                }
            } else if let command, line.hasPrefix("exit ") {
                status[command] = Int32(line.dropFirst(5))
            } else if let command, line.hasSuffix("$") {
                output[command]! += line.dropLast() + "\n"      // `cat -A` ends each line with a $
            }
        }
    }
}

private final class Marker {}

struct ToolTests {
    private let tool = Tool(source: SimulatedBoard())

    /// The simulated board has this recording's values, so what we print must be the same, byte for byte.
    @Test(arguments: [
        "", "version", "measure_temp", "get_throttled", "measure_clock", "measure_clock arm", "measure_clock core", "measure_clock nonsense",
        "measure_volts", "measure_volts core", "measure_volts sdram_c", "measure_volts nonsense", "pmic_read_adc", "nonsense",
        "get_config usb_max_current_enable",
    ])
    func sameAsRaspberryPi(command: String) throws {
        let recording = try Recording()
        let result = tool.run(command.split(separator: " ").map(String.init))
        #expect(result.output == recording.output[command])
        #expect(result.status == recording.status[command])
    }

    @Test func onePowerChannel() throws {
        #expect(tool.run(["pmic_read_adc", "EXT5V_V"]).output == "     EXT5V_V volt(24)=5.13890000V\n")
        #expect(tool.run(["pmic_read_adc", "nonsense"]) == tool.run(["pmic_read_adc"]))
    }

    @Test func aPowerChannelWithoutAValue() {
        var state = SimulatedBoard.State()
        state.powerChannels.removeAll { $0.name == "EXT5V_V" }
        let tool = Tool(source: SimulatedBoard(state))
        #expect(tool.run(["pmic_read_adc", "EXT5V_V"]) == ToolResult(error: "vcgencmd: the power chip gave no value for EXT5V_V\n", status: 255))
        #expect(tool.run(["pmic_read_adc", "BATT_V"]).output == "      BATT_V volt(25)=3.05811700V\n")
        #expect(tool.run(["pmic_read_adc"]).output.split(separator: "\n").count == 25)
    }

    @Test func argumentsAreJoined() {
        #expect(tool.run(["measure_clock arm"]) == tool.run(["measure_clock", "arm"]))
        #expect(tool.run([" "]).output == Tool.usage)
    }

    @Test func undervoltage() {
        #expect(Tool(source: SimulatedBoard(.undervoltage)).run(["get_throttled"]).output == "throttled=0x30003\n")
    }

    @Test(arguments: ["nonsense", "otp_dump", "pmicwr 1 2", "set_logging", "MEASURE_TEMP", "-h", "--version"])
    func unknownCommandsFail(command: String) {
        let result = tool.run([command])
        #expect(result.output == "vc_gencmd_read_response returned -1\nerror=1 error_msg=\"Command not registered\"\n")
        #expect(result.status == 255)
        #expect(!result.error.isEmpty)
    }

    /// Everything in `commands` is answered, and nothing that the original has is left without a word.
    @Test func listOfCommands() throws {
        for command in Tool.commands where command != "measure_clock" && command != "get_config" {
            #expect(tool.run([command]).status == 0)
        }
        let original = try #require(try Recording().output["commands"]).dropFirst("commands=\"".count).dropLast("\"\n".count)
        #expect(Set(original.components(separatedBy: ", ")) == Set(Tool.commands).union(Tool.leftOut))
    }

    /// The firmware refuses: its own words, as the original prints them.
    @Test func refused() {
        var state = SimulatedBoard.State()
        state.firmwareError = .unsupported("error=1 error_msg=\"Command not registered\"")
        let result = Tool(source: SimulatedBoard(state)).run(["get_throttled"])
        #expect(result == ToolResult(output: "vc_gencmd_read_response returned -1\nerror=1 error_msg=\"Command not registered\"\n", status: 255))
        state.firmwareError = .unsupported(nil)
        #expect(Tool(source: SimulatedBoard(state)).run(["get_throttled"]).error == "vcgencmd: the firmware does not know this command\n")
    }

    /// Without the driver a script gets no output that it could take for a value.
    @Test func noDriver() {
        let result = Tool(source: SimulatedBoard(.withoutFirmware)).run(["get_throttled"])
        #expect(result == ToolResult(error: "vcgencmd: the driver \(SystemBoard.mailboxDriver) is not loaded\n", status: 255))
        #expect(Tool(source: SimulatedBoard(.withoutFirmware)).run(["pmic_read_adc", "EXT5V_V"]).output.isEmpty)
    }
}
