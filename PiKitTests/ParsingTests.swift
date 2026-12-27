// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import PiKit
import Testing

struct ParsingTests {
    @Test func values() {
        #expect(FirmwareResponse.temperature("temp=40.6'C") == 40.6)
        #expect(FirmwareResponse.temperature("temp=-3.2'C\n") == -3.2)
        #expect(FirmwareResponse.frequency("frequency(0)=2400027136") == 2_400_027_136)
        #expect(FirmwareResponse.voltage("volt=0.8658V") == 0.8658)
        #expect(FirmwareResponse.usbMaxCurrent("usb_max_current_enable=1") == true)
        #expect(FirmwareResponse.usbMaxCurrent("usb_max_current_enable=0") == false)
        #expect(FirmwareResponse.throttling("throttled=0x0") == [])
        #expect(FirmwareResponse.throttling("throttled=0x50005") == [.undervoltage, .throttled, .undervoltageOccurred, .throttlingOccurred])
    }

    /// An answer in another form is no value: an error of the firmware, a part of an answer, nothing.
    @Test(arguments: ["", " ", "error=1 error_msg=\"Command not registered\"", "bad argument", "temp='C", "temp=nan'C", "temp=40.6", "throttled=0x",
                      "throttled=5", "throttled=0x1ffffffff", "frequency(0)=", "frequency(0", "volt=V", "volt=x V", "usb_max_current_enable=2"])
    func nonsense(text: String) {
        #expect(FirmwareResponse.temperature(text) == nil)
        #expect(FirmwareResponse.throttling(text) == nil)
        #expect(FirmwareResponse.frequency(text) == nil)
        #expect(FirmwareResponse.voltage(text) == nil)
        #expect(FirmwareResponse.usbMaxCurrent(text) == nil)
        #expect(FirmwareResponse.version(text) == nil)
        #expect(FirmwareResponse.powerChannels(text).isEmpty)
    }

    /// Every line of a real Pi 5's table is read, and written again the same.
    @Test func powerChannelsOfARealBoard() throws {
        let url = try #require(Bundle(for: Marker.self).url(forResource: "vcgencmd-pi5", withExtension: "txt"))
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { $0.dropLast() }.filter { $0.contains("current(") || $0.contains("volt(") }
        try #require(lines.count == 26 + 1 + 26)
        for line in lines {
            #expect(PowerChannel(line: line)?.line == String(line))
        }
    }

    @Test(arguments: ["EXT5V_V volt(24)=5.1A", "EXT5V_V volt(24)=V", "EXT5V_V volt()=5.1V", "volt(24)=5.1V", "A B volt(24)=5.1V", "EXT5V_V power(24)=5.1V", "EXT5V_V volt(24)=--5.1V", "EXT5V_V volt(24)=5.V", "EXT5V_V volt(24)=.1V",
                     "EXT5V_V volt(24)=5.1.2V", "EXT5V_V volt(-24)=5.1V", "EXT5V_V volt(24)5.1V", "EXT5V_V volt24=5.1V", "EXT5V_V volt(24)=5e1V", "EXT5V_V volt(24)=+5V", "EXT5V_V volt(24)=nanV", "EXT5V_V volt(24)="])
    func wrongPowerChannel(line: String) {
        #expect(PowerChannel(line: line) == nil)
    }

    @Test func version() {
        let version = FirmwareResponse.version("2026/05/11 12:20:02 \nCopyright (c) 2012 Broadcom\nversion 66f33f7e (release) (embedded)")
        #expect(version == FirmwareVersion(date: "2026-05-11", hash: "66f33f7e"))
    }

    @Test func revision() throws {
        let revision = try #require(BoardRevision(code: 0xd04171))
        #expect(revision.model == .pi5)
        #expect(revision.minor == 1)
        #expect(revision.memoryMegabytes == 8192)
        #expect(revision.description == "d04171")
        #expect(BoardRevision(code: 0x10) == nil)
        #expect(BoardRevision(code: 0xc03111)?.model == nil)       // a Pi 4
    }

    /// Revision codes, model identifiers and names. A Raspberry Pi 500+ is a 500 with 16 GB.
    @Test(arguments: [(0xd04171, "RaspberryPi5,1", "Raspberry Pi 5"), (0xb04171, "RaspberryPi5,1", "Raspberry Pi 5"), (0xe04171, "RaspberryPi5,1", "Raspberry Pi 5"), (0xd04180, "RaspberryPi5,2", "Raspberry Pi Compute Module 5"),
                      (0xd04190, "RaspberryPi5,3", "Raspberry Pi 500"), (0xe04190, "RaspberryPi5,4", "Raspberry Pi 500+"), (0xd041a0, "RaspberryPi5,5", "Raspberry Pi Compute Module 5 Lite")] as [(UInt32, String, String)])
    func boardNames(_ code: UInt32, _ identifier: String, _ name: String) throws {
        let revision = try #require(BoardRevision(code: code))
        #expect(revision.modelIdentifier == identifier)
        #expect(BoardIdentity(modelIdentifier: identifier, revision: revision, usableMemory: 0).shortName == name)
        // Without the firmware's answer, macOS's own name says as much.
        #expect(BoardIdentity(modelIdentifier: identifier, usableMemory: 0).shortName == name)
        #expect(BoardRevision(code: 0xc03111)?.modelIdentifier == nil && BoardIdentity(modelIdentifier: "RaspberryPi5,9", usableMemory: 0).name == "Raspberry Pi 5")
    }

    @Test func memoryWithoutRevision() {
        func gigabytes(_ usable: UInt64) -> Int { BoardIdentity(modelIdentifier: "RaspberryPi5,1", usableMemory: usable).memoryGigabytes }
        #expect(gigabytes((8 << 30) - (512 << 10)) == 8)
        #expect(gigabytes(8 << 30) == 8)
        #expect(gigabytes((16 << 30) - (512 << 10)) == 16)
        #expect(gigabytes((2 << 30) - (100 << 20)) == 2)
        #expect(gigabytes(0) == 1)
    }
}

final class Marker {}

struct PCIeTests {
    /// The property `Link`, as the driver BroadcomBCM2712PCIe publishes it in the I/O Registry.
    private func published(_ generation: Int, fellBack: Bool = false) -> [String: Any] {
        ["Generation": generation, "Failed Tries at the Start": 0, "Generation Allowed": 3, "Generation Wanted": fellBack ? 2 : 3, "Lanes": 1, "Looks": 30, "Looks With Errors": 0, "Fell Back": fellBack]
    }

    @Test func registry() {
        #expect(PCIeLink(properties: published(3)) == PCIeLink(generation: 3))
        #expect(PCIeLink(properties: published(2, fellBack: true)) == PCIeLink(generation: 2, hasFallenBack: true))
        #expect(PCIeLink(generation: 2).gigatransfers == 5 && PCIeLink(generation: 3).gigatransfers == 8)
    }

    /// It wanted to be slower, and the link did not follow: nothing is said of a slower speed then.
    @Test func fallBackInVain() {
        #expect(PCIeLink(properties: published(3, fellBack: true)) == PCIeLink(generation: 3))
    }

    /// 0: no link. 15: a register that nobody answers for.
    @Test(arguments: [0, 15, -1]) func notTold(generation: Int) {
        #expect(PCIeLink(properties: published(generation)) == nil && PCIeLink(properties: [:]) == nil)
    }

    @Test(.disabled(if: isOnRaspberryPi)) func fromTheDriver() throws {
        let source = SystemBoard(model: "RaspberryPi5,1", linkProperties: { ["Generation": 2, "Fell Back": false] })
        #expect(try source.pcieLink() == PCIeLink(generation: 2))
        #expect(throws: BoardError.driverMissing(SystemBoard.pcieDriver)) { try SystemBoard(model: "RaspberryPi5,1").pcieLink() }
        #expect(throws: BoardError.notRaspberryPi) { try SystemBoard(model: "Mac16,1", linkProperties: { ["Generation": 2] }).pcieLink() }
    }
}

struct FanTests {
    private func reading(_ temperature: Int, _ level: Int, _ rpm: Int, _ fault: String) -> FanReading? {
        FanReading(properties: ["Temperature": temperature, "FanLevel": level, "FanRPM": rpm, "FanFault": fault, "IOClass": SystemBoard.fanDriver])
    }

    @Test func registry() {
        #expect(reading(49600, 64, 2794, "none") == FanReading(rpm: 2794, level: 64.0 / 255, temperature: 49.6))
        #expect(reading(49600, 255, 0, "the fan does not turn") == FanReading(rpm: 0, level: 1, fault: .noRotation, temperature: 49.6))
        #expect(reading(49600, 255, 1, "something new")?.fault == .other("something new"))
    }

    @Test func temperatureThatIsNone() {
        #expect(reading(0, 255, 9000, "the temperature cannot be read") == FanReading(rpm: 9000, level: 1, fault: .noTemperature))
        #expect(reading(300_000, 255, 9000, "the temperature makes no sense") == FanReading(rpm: 9000, level: 1, fault: .implausibleTemperature))
        #expect(reading(0, 64, 2794, "none")?.temperature == nil)
    }

    /// The driver is published before its first update.
    @Test func beforeTheFirstUpdate() {
        #expect(FanReading(properties: ["IOClass": SystemBoard.fanDriver]) == nil)
    }
}
