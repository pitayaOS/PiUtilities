// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0 AND BSD-3-Clause
// The help is from Raspberry Pi's utils: see CREDITS.md.

import Foundation
import PiKit

/// What vcgencmd prints, and its exit status.
struct ToolResult: Equatable {
    var output = ""
    var error = ""
    var status: Int32 = 0
}

/// Raspberry Pi's vcgencmd, with the commands that only read and that scripts use. Output and exit status are the same, also where the
/// original is odd: a clock that does not exist has the frequency 0, and a power channel that does not exist gives them all. One that does
/// exist, but could not be read, is an error: a script must not take another channel's value for it.
struct Tool {
    var source: any BoardSource

    static let usage = """
        Usage: vcgencmd command [ params ]
        Send a command to the VideoCore and print the result.

        Without any argument this information is shown.

        Use the command 'vcgencmd commands' to get a list of available commands

        Exit status:
           0    command completed successfully
         else   VideoCore returned an error

        For further documentation please see
        https://www.raspberrypi.com/documentation/computers/os.html#vcgencmd


        """

    /// Those that this tool answers, in the firmware's order.
    static let commands = ["commands", "measure_clock", "measure_temp", "measure_volts", "get_config", "get_throttled", "version", "pmic_read_adc", "bootloader_config", "bootloader_version"]

    /// Those that the firmware also knows. They write, or show what is not needed here.
    static let leftOut: Set = [
        "set_logging", "cache_flush", "codec_enabled", "get_mem", "get_rsts", "get_hvs_asserts",
        "pmicrd", "pmicwr", "read_ring_osc", "readmr", "otp_dump", "power_monitor",
    ]

    func run(_ arguments: [String]) -> ToolResult {
        // The original joins its arguments, so `vcgencmd "measure_clock arm"` works too.
        let words = arguments.joined(separator: " ").split(separator: " ").map(String.init)
        guard let command = words.first else {
            return ToolResult(output: Self.usage)
        }
        let parameter = words.dropFirst().first

        switch command {
        case "commands":
            return ToolResult(output: "commands=\"" + Self.commands.joined(separator: ", ") + "\"\n")
        case "measure_temp":
            return ask(.temperature)
        case "get_throttled":
            return ask(.throttling)
        case "version":
            return ask(.version)
        case "bootloader_config", "bootloader_version":
            return bootloader(command == "bootloader_config")
        case "measure_clock":
            guard let parameter else {
                return Self.firmwareError(2, "Invalid arguments")
            }
            return ClockDomain(rawValue: parameter).map { ask(.clock($0)) } ?? ToolResult(output: "frequency(0)=0\n")
        case "measure_volts":
            return VoltageRail(rawValue: parameter ?? "core").map { ask(.voltage($0)) } ?? ToolResult(output: "bad argument\n")
        case "pmic_read_adc":
            return powerChannels(only: parameter)
        case "get_config":
            guard parameter == "usb_max_current_enable" else {
                return ToolResult(error: "vcgencmd: get_config only knows usb_max_current_enable on macOS\n", status: 255)
            }
            return ask(.usbMaxCurrent)
        default:
            var result = Self.firmwareError(1, "Command not registered")
            result.error = Self.leftOut.contains(command)
                ? "vcgencmd: '\(command)' is not available on macOS\n"
                : "vcgencmd: unknown command '\(command)'\n"
            return result
        }
    }

    private func ask(_ request: FirmwareRequest) -> ToolResult {
        do {
            return ToolResult(output: try source.response(to: request) + "\n")
        } catch .unsupported(let words?) {
            return ToolResult(output: "vc_gencmd_read_response returned -1\n\(words)\n", status: 255)
        } catch {
            return ToolResult(error: "vcgencmd: \(Self.explanation(of: error))\n", status: 255)
        }
    }

    /// What the driver hides, or the firmware could not hand over whole, is said as an error: the text is no base for a change then.
    private func bootloader(_ asksForSettings: Bool) -> ToolResult {
        do {
            let reading = try source.bootloader()
            if asksForSettings {
                return ToolResult(output: reading.settings.text + "\n", error: reading.isWhole ? "" : "vcgencmd: these are not all of the bootloader's settings, or some are hidden\n")
            }
            return reading.version.map { ToolResult(output: $0 + "\n") } ?? ToolResult(error: "vcgencmd: the firmware did not say its bootloader's version\n", status: 255)
        } catch {
            return ToolResult(error: "vcgencmd: \(Self.explanation(of: error))\n", status: 255)
        }
    }

    private func powerChannels(only name: String?) -> ToolResult {
        var result = ask(.powerChannels)
        if let name, let line = result.output.split(separator: "\n").first(where: { $0.split(separator: " ").first.map(String.init) == name }) {
            result.output = line + "\n"
        } else if let name, result.status == 0, PowerChannel.names.contains(name) {
            return ToolResult(error: "vcgencmd: the power chip gave no value for \(name)\n", status: 255)
        }
        return result
    }

    private static func firmwareError(_ number: Int, _ message: String) -> ToolResult {
        ToolResult(output: "vc_gencmd_read_response returned -1\nerror=\(number) error_msg=\"\(message)\"\n", status: 255)
    }

    private static func explanation(of error: BoardError) -> String {
        switch error {
        case .notRaspberryPi: "this Mac is not a Raspberry Pi"
        case .driverMissing(let name): "the driver \(name) is not loaded"
        case .timeout: "the firmware did not answer"
        case .unsupported: "the firmware does not know this command"
        case .notPermitted: "only root and the user at the screen may ask the driver"
        case .failed(let code): "the driver reported error 0x" + String(UInt32(bitPattern: code), radix: 16)
        }
    }
}
