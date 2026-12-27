// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import Testing

private struct Result: Equatable {
    var status: Int32 = 0
    var output = "", complaints = ""
}

@Suite(.serialized) struct ToolTests {
    init() {
        sim_start()
        sim_i2c_add(0x3c, 32)
        sim_i2c_add(0x50, 32)
        sim_i2c_add(0x76, 32)
    }

    private func run(_ command: String, answer: String? = nil) -> Result {
        var result = Result()
        let tool = Tool(print: { result.output += $0 }, complain: { result.complaints += $0 }, answer: { answer })
        result.status = tool.run(command.split(separator: " ").map(String.init))
        return result
    }

    /// Each line ends with a blank, as scripts and tutorials know it.
    private static let table = """
             0  1  2  3  4  5  6  7  8  9  a  b  c  d  e  f
        00:                         -- -- -- -- -- -- -- -- 
        10: -- -- -- -- -- -- -- -- -- -- -- -- -- -- -- -- 
        20: -- -- -- -- -- -- -- -- -- -- -- -- -- -- -- -- 
        30: -- -- -- -- -- -- -- -- -- -- -- -- 3c -- -- -- 
        40: -- -- -- -- -- -- -- -- -- -- -- -- -- -- -- -- 
        50: 50 -- -- -- -- -- -- -- -- -- -- -- -- -- -- -- 
        60: -- -- -- -- -- -- -- -- -- -- -- -- -- -- -- -- 
        70: -- -- -- -- -- -- 76 --                         

        """

    @Test(arguments: ["-y 1", "-r -y 1", "1 -yr", "-y i2c-1", "-y /dev/i2c-1", "-y 1 0x08 0x77", "-y 1 8 119"], [false, true])
    func table(command: String, canSendAnAddressAlone: Bool) {
        sim_i2c_allow_address_alone(canSendAnAddressAlone)
        #expect(run(command) == Result(output: Self.table))
        #expect(pin(2).holder == kPinFree, "the bus is closed again")
    }

    @Test func nameFromTheList() {
        var output = ""
        let tool = Tool(print: { output += $0 }, complain: { _ in }, answer: { nil })
        #expect(tool.run(["-y", "RP1 I2C1"]) == 0 && output == Self.table)
    }

    @Test func addressAlone() {
        sim_i2c_allow_address_alone(false)
        #expect(run("-y -q 1").complaints.contains("Try -r"))
        sim_i2c_allow_address_alone(true)
        #expect(run("-y -q 1") == Result(output: Self.table))
        // The device's place for the next read moves only if a byte was read.
        sim_i2c_poke(0x50, 0, [1, 2, 3], 3)
        #expect(run("-y -q 1 0x50 0x50").status == 0 && readByte(0x50) == 1)
        #expect(run("-y 1 0x50 0x50").status == 0 && readByte(0x50) == 3, "a memory is read, not written to")
        for (range, count) in [("0x50 0x51", 2), ("0x30 0x37", 8), ("0x37 0x38", 3)] {
            let before = sim_transfers()
            #expect(run("-y 1 " + range).status == 0 && sim_transfers() - before == count, "no trial at a memory: \(range)")
        }
    }

    @Test func otherAddresses() {
        let some = run("-y 1 0x3b 0x3d").output.split(separator: "\n")
        #expect(some.count == 9 && some[4] == "30:                                  -- 3c --       " && some[1] == "00:" + String(repeating: " ", count: 49))
        let all = run("-y -a 1").output.split(separator: "\n")
        #expect(all[1] == "00: " + String(repeating: "-- ", count: 16) && all[8] == "70: -- -- -- -- -- -- 76 -- -- -- -- -- -- -- -- -- ")
    }

    @Test(arguments: [("", true), ("y", true), (" Yes ", true), ("n", false), ("what", false), (nil, false)] as [(String?, Bool)])
    func question(answer: String?, goesOn: Bool) {
        let before = sim_transfers(), result = run("1", answer: answer)
        #expect(result.complaints.contains("0x08 to 0x77") && result.complaints.contains("[Y/n] ") && result.output == (goesOn ? Self.table : ""))
        #expect((result.status == 0) == goesOn && (sim_transfers() != before) == goesOn)
    }

    @Test(arguments: [
        ("", "which bus?"), ("-y", "which bus?"), ("-y x", "no bus"), ("-y 100", "no bus"), ("-y -1", "unknown option"), ("-y 1 3", "two addresses"), ("-z 1", "unknown option"),
        ("-q -r 1", "only one"), ("-y 1 0x03 0x77", "0x08 to 0x77"), ("-y 1 0x20 0x10", "lower one first"), ("-y 1 a b", "addresses are"), ("-y -a 1 0 0x80", "0x00 to 0x7f"),
        ("-y 7", "I2C7: The header's driver does not offer this bus."),
    ]) func refuses(command: String, text: String) {
        let result = run(command)
        #expect(result.status == 1 && result.output == "" && result.complaints.contains(text), "\(result.complaints)")
    }

    @Test func troubles() {
        sim_i2c_trouble(true, -1)
        #expect(run("-y 1").complaints == "i2cdetect: I2C1: A device holds the I2C bus. Check its wiring and power.\n")
        sim_i2c_trouble(false, -1)
        sim_occupy(3, "blink")
        #expect(run("-y 1").complaints == "i2cdetect: I2C1: GPIO3 is in use by blink (process 4321).\n")
        sim_occupy(3, nil)
        sim_refuse(true)
        #expect(run("-y 1").complaints.contains("sudo"))
        sim_refuse(false)
        sim_driver_away(true)
        #expect(run("-y 1").complaints.contains("not loaded") && run("-l").complaints.contains("not loaded"))
        sim_driver_away(false)
    }

    @Test func list() {
        #expect(run("-l") == Result(output: "i2c-1\ti2c       \tRP1 I2C1                        \tI2C adapter\n"))
        // It opens nothing, so nobody's pins change for it.
        sim_occupy(2, "blink")
        sim_refuse(true)
        #expect(run("-l").output.hasPrefix("i2c-1\t"))
        sim_refuse(false)
        sim_occupy(2, nil)
        #expect(run("-V").status == 0 && run("-V").output.contains("0.1"))
        #expect(run("-h") == Result(output: Tool.usage))
    }

    private func pin(_ number: Int) -> HeaderPin {
        var pins = [HeaderPin](repeating: HeaderPin(), count: Int(kHeaderPins))
        #expect(ph_look(&pins) == PH_OK)
        return pins[number]
    }

    private func readByte(_ address: Int32) -> UInt8 {
        var bus: Int32 = 0, byte: UInt8 = 0
        #expect(ph_i2c_open(1, 100_000, 0, &bus) == PH_OK)
        withUnsafeMutablePointer(to: &byte) {
            var message = ph_i2c_message(bytes: $0, length: 1, flags: UInt16(kI2CRead), done: 0)
            #expect(ph_i2c_transfer(bus, address, &message, 1) == PH_OK)
        }
        ph_bus_close(bus)
        return byte
    }
}
