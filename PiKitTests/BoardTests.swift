// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import IOKit
@testable import PiKit
import Testing

/// On a Raspberry Pi with its drivers, a test must not expect that they are missing, and must not change their settings.
let isOnRaspberryPi = (try? SystemBoard().identity()) != nil

struct BoardTests {
    @Test func fullReading() throws {
        let board = Board(source: SimulatedBoard())
        let reading = board.reading(.full)
        #expect(reading.temperature == 40.6)
        #expect(reading.throttling == [])
        #expect(reading.fan?.rpm == 2794)
        #expect(reading.pcieLink == PCIeLink(generation: 3))
        #expect(reading.clocks[.arm] == 2_400_027_136)
        #expect(reading.coreVoltage == 0.8658)
        #expect(reading.inputVoltage == 5.1389)
        #expect(reading.clockBatteryVoltage == 3.058117)
        #expect(reading.firmwareError == nil)
        #expect(board.firmwareVersion()?.hash == "66f33f7e")
        #expect(board.usbMaxCurrent() == true)
        #expect(try board.identity().revision == nil)
        let identity = board.completed(try board.identity())
        #expect(identity.name == "Raspberry Pi 5 Model B")
        #expect(identity.memoryGigabytes == 8)
        #expect(identity.supplyCurrent == 5000)
    }

    @Test func summaryLeavesOutTheRest() {
        let reading = Board(source: SimulatedBoard()).reading(.summary)
        #expect(reading.temperature != nil && reading.throttling != nil && reading.fan != nil)
        #expect(reading.clocks.isEmpty && reading.powerChannels.isEmpty && reading.coreVoltage == nil && reading.pcieLink == nil)
    }

    /// The board without the mailbox's driver.
    @Test func withoutFirmware() throws {
        let board = Board(source: SimulatedBoard(.withoutFirmware))
        let reading = board.reading(.full)
        #expect(reading.temperature == 40.6)
        #expect(reading.throttling == nil)
        #expect(reading.inputVoltage == nil)
        #expect(reading.clocks.isEmpty)
        #expect(reading.firmwareError == .driverMissing(SystemBoard.mailboxDriver))
        #expect(board.completed(try board.identity()).name == "Raspberry Pi 5")
        #expect(board.firmwareVersion() == nil)
    }

    @Test func noClockBattery() {
        let source = SimulatedBoard()
        source.update { state in
            for index in state.powerChannels.indices where state.powerChannels[index].name == PowerChannel.clockBattery {
                state.powerChannels[index].value = 0.0008547
            }
        }
        #expect(Board(source: source).reading(.full).clockBatteryVoltage == nil)
    }

    /// A Mac that is no Raspberry Pi has no values at all, rather than wrong ones.
    @Test func anotherMac() {
        let source = SystemBoard(model: "Mac16,5")
        #expect(throws: BoardError.notRaspberryPi) { try source.identity() }
        #expect(throws: BoardError.notRaspberryPi) { try source.fan() }
        #expect(throws: BoardError.notRaspberryPi) { try source.response(to: .temperature) }
        var identity = BoardIdentity(modelIdentifier: "Mac16,5", usableMemory: 0)
        #expect(throws: BoardError.notRaspberryPi) { try source.complete(&identity) }
        #expect(Board(source: source).reading(.full).firmwareError == .notRaspberryPi)
    }

    /// Apple's own installer makes a Raspberry Pi a VirtualMac2,1. Only a driver of the board tells it from a virtual Mac.
    @Test func aRaspberryPiUnderTheNameOfAVirtualMac() throws {
        func model(_ name: String, _ loaded: String...) -> String { SystemBoard.boardModel(for: name) { loaded.contains($0) } }
        for driver in ["BroadcomBCM2712Mailbox", "BroadcomBCM2712Clocks", "RP1Fan", "BroadcomBCM2712PCIe"] {
            #expect(model("VirtualMac2,1", driver) == "RaspberryPi5,1")
        }
        #expect(model("VirtualMac2,1") == "VirtualMac2,1")
        #expect(model("VirtualMac2,1", "Another") == "VirtualMac2,1")
        #expect(model("Mac16,5", "BroadcomBCM2712Mailbox") == "Mac16,5")
        #expect(model("RaspberryPi5,3") == "RaspberryPi5,3")
        #expect(throws: BoardError.notRaspberryPi) { try SystemBoard(model: model("VirtualMac2,1")).identity() }
        #expect(try SystemBoard(model: model("VirtualMac2,1", "RP1Fan")).identity().name == "Raspberry Pi 5")
    }

    /// Drivers that were renamed, on a Pi with the new one, with the old one, with both, and with neither.
    @Test(arguments: [
        (SystemBoard.mailboxDriver, "BroadcomBCM2712Mailbox", "BCM2712Mailbox"), (SystemBoard.clocksDriver, "BroadcomBCM2712Clocks", "BCM2712Clocks"),
        (SystemBoard.fanDriver, "RP1Fan", "RaspberryPiRP1Fan"),
    ])
    func findsADriverUnderItsNewOrOldName(driver: String, new: String, old: String) {
        func found(_ registry: [String: io_service_t]) -> io_service_t { SystemBoard.service(of: driver) { registry[$0] ?? IO_OBJECT_NULL } }
        #expect(found([new: 1]) == 1)
        #expect(found([old: 2]) == 2)
        #expect(found([new: 1, old: 2]) == 1)
        #expect(found(["Another": 3]) == IO_OBJECT_NULL)
    }

    /// In the real registry, with a class that every Mac has. A driver that kept its name has no other one.
    @Test func asksTheRegistry() {
        let service = SystemBoard.service(of: "IOPlatformExpertDevice")
        #expect(service != IO_OBJECT_NULL)
        IOObjectRelease(service)
        #expect(SystemBoard.service(of: "NoSuchDriver") == IO_OBJECT_NULL)
        #expect(SystemBoard.formerNames.count == 3)
    }

    /// On a Raspberry Pi without our drivers, as this Mac would be under another name.
    @Test(.disabled(if: isOnRaspberryPi)) func noDrivers() throws {
        let source = SystemBoard(model: "RaspberryPi5,1")
        #expect(try source.identity().name == "Raspberry Pi 5")
        #expect(throws: BoardError.driverMissing(SystemBoard.fanDriver)) { try source.fan() }
        #expect(throws: BoardError.driverMissing(SystemBoard.mailboxDriver)) { try source.response(to: .temperature) }
        #expect(Board(source: source).reading([]).fanError == .driverMissing(SystemBoard.fanDriver))
    }

    @Test func limitsOfTheClocks() {
        let all = ClockLimits(clocks: ["ARM Largest (Hz)": 2_400_000_000, "Full Clocks Wanted": true], graphics: ["V3DClockHz": 1_150_000_000])
        #expect(all == ClockLimits(arm: 2_400_000_000, graphics: 1_150_000_000, isFullSpeedWanted: true))
        // 0 is a rate that the driver does not know yet.
        #expect(ClockLimits(clocks: ["ARM Largest (Hz)": 0, "Full Clocks Wanted": false], graphics: [:]) == ClockLimits(isFullSpeedWanted: false))
        #expect(ClockLimits(clocks: [:], graphics: [:]) == ClockLimits())
        #expect(SystemBoard(model: "Mac16,1").clockLimits() == ClockLimits())
    }
}
