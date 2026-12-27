// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Dispatch
import PiHeader
import PiHeader.Simulation
import PiPins
import Testing

private var queueName: String { String(cString: __dispatch_queue_get_label(nil)) }

extension I2CDevice {
    fileprivate func nameOfItsQueue() -> String { queueName }
    fileprivate func increase(_ register: UInt8) throws {
        let value = try read(1, from: register)[0]
        try write([register, value &+ 1])
    }
}

extension SPIDevice {
    fileprivate func nameOfItsQueue() -> String { queueName }
    /// As a display wants it: its data line is low for the command and high for the data. Gives how often it was not.
    fileprivate func show(_ dataLine: OutputPin) throws -> Int {
        var wrong = 0
        try dataLine.turnOff()
        try write([0x2C])
        if dataLine.isOn { wrong += 1 }
        try dataLine.turnOn()
        try write([1, 2, 3])
        if !dataLine.isOn { wrong += 1 }
        return wrong
    }
}

extension PinTests { @Suite struct BusTests {
    init() { sim_start() }

    private func error<Result: Sendable>(ofTransfer transfer: () async throws -> Result) async -> PinError? {
        do {
            _ = try await transfer()
            return nil
        } catch {
            return error as? PinError
        }
    }

    @Test func i2c() async throws {
        sim_i2c_add(0x76, 32)
        var bytes: [UInt8] = [0x60, 0x61]
        sim_i2c_poke(0x76, 0xD0, &bytes, 2)
        do {
            let sensor = try I2CDevice(address: 0x76, speed: 400_000)
            #expect(try await sensor.read(2, from: 0xD0) == [0x60, 0x61])
            try await sensor.write([0x10, 7, 8])
            #expect(sim_i2c_peek(0x76, 0x10) == 7 && sim_i2c_peek(0x76, 0x11) == 8)
            var speed: UInt64 = 0, limit: UInt64 = 0
            sim_i2c_last(&speed, &limit)
            #expect(speed > 300_000 && speed <= 400_000)
            #expect(self.error(of: 2) == .inUse(pin: 2, by: .bus("I2C1")))
            sim_restart_driver()
            #expect(try await sensor.read(1, from: 0xD0) == [0x60], "it goes on after the driver came back")
        }
        #expect(try status(2).holder == .nobody)
    }

    private func error(of pin: Int) -> PinError? { PiPinsTests.error { try OutputPin(pin) } }

    @Test func i2cErrors() async throws {
        let nobody = try I2CDevice(address: 0x10)
        #expect(await error { try await nobody.read(1) } == .noDevice(address: 0x10))
        #expect("\(PinError.noDevice(address: 0x10))".contains("0x10"))
        #expect(await error { try await nobody.read(0) } != nil)
        #expect(await error { try await nobody.read(.max, after: [1]) } != nil)
        #expect(await error { try await nobody.write([UInt8](repeating: 0, count: 8193)) } != nil)
        sim_i2c_add(0x10, 32)
        sim_i2c_trouble(true, -1)
        guard case .transferFailed = await error(ofTransfer: { try await nobody.read(1) }) else {
            Issue.record("a bus that is stuck")
            return
        }
        #expect(PiPinsTests.error { try I2CDevice(address: 0x80) } != nil)
        #expect(PiPinsTests.error { try I2CDevice(address: 1, bus: 7) } != nil)
        #expect(PiPinsTests.error { try I2CDevice(address: 1, speed: -1) } != nil)
    }

    @Test func aPinInTheBusesWay() throws {
        let pin = try OutputPin(3)
        #expect(PiPinsTests.error { try I2CDevice(address: 1) } == .inUse(pin: 3, by: .thisProgram))
        try pin.turnOn()
    }

    /// Two transfers in a method of an extension: nothing of another task comes between.
    @Test func transfersThatBelongTogether() async throws {
        sim_i2c_add(0x76, 32)
        let device = try I2CDevice(address: 0x76), before = sim_i2c_peek(0x76, 0x10)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<100 { group.addTask { try await device.increase(0x10) } }
            try await group.waitForAll()
        }
        #expect(sim_i2c_peek(0x76, 0x10) == before &+ 100)

        let display = try SPIDevice(bus: 1, chipSelect: 0, speed: 1_000_000, writesOnly: true), dataLine = try OutputPin(25)
        let wrong = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    var wrong = 0
                    for _ in 0..<50 { wrong += try await display.show(dataLine) }
                    return wrong
                }
            }
            return try await group.reduce(0, +)
        }
        #expect(wrong == 0)
    }

    /// A transfer can take ten seconds. Swift's own threads are few, and all other tasks need them.
    @Test func transfersHaveTheirOwnThread() async throws {
        #expect(await (try I2CDevice(address: 0x76)).nameOfItsQueue() == "PiPins I2C")
        #expect(await (try SPIDevice(bus: 1, chipSelect: 0, speed: 4000)).nameOfItsQueue() == "PiPins SPI")
    }

    /// The driver refuses what takes longer than ten seconds.
    @Test func aSlowDevice() async throws {
        let device = try SPIDevice(bus: 1, chipSelect: 0, speed: 4000), before = sim_transfers()
        try await device.write([UInt8](repeating: 7, count: 10000))
        #expect(sim_transfers() - before >= 3)
        #expect(try await device.transfer([UInt8](repeating: 0, count: 5000)).count == 5000)
        #expect("\(await error { try await device.transfer([UInt8](repeating: 0, count: 5001)) }!)".contains("5000 bytes at 4000 hertz"))
    }

    @Test func aDeviceForEachAddress() throws {
        let devices = try (0...127).map { try I2CDevice(address: $0) }
        #expect(devices.count == 128)
    }

    /// The bus has GPIO 18 for the first device already, and that is in nobody's way.
    @Test func theErrorNamesWhoIsInTheWay() throws {
        let one = try SPIDevice(bus: 1, chipSelect: 0, speed: 4000, writesOnly: true)
        sim_occupy(19, "blink")
        #expect(PiPinsTests.error { try SPIDevice(bus: 1, chipSelect: 0, speed: 4000) } == .inUse(pin: 19, by: .program("blink", process: 4321)))
        _ = one
    }

    @Test func spi() async throws {
        sim_spi_loop(true, 0)
        let device = try SPIDevice(bus: 1, chipSelect: 1, mode: 3, speed: 1_000_000)
        #expect(try await device.transfer([1, 2, 3]) == [1, 2, 3])
        let last = sim_spi_last(nil, 0)
        #expect(last.chip_select == 1 && last.mode == 3 && last.length == 3)
        let before = sim_transfers()
        try await device.write([UInt8](repeating: 7, count: 153_600))
        #expect(sim_transfers() - before == 3, "in pieces of at most 65,536 bytes")
        try await device.write([])
        #expect(await error { try await device.transfer([]) } != nil)
        #expect(await error { try await device.transfer([UInt8](repeating: 0, count: 65_537)) } != nil)
    }

    @Test func spiWithoutTheUnusedPins() async throws {
        let display = try SPIDevice(bus: 1, chipSelect: nil, speed: 1_000_000, writesOnly: true)
        let free = try OutputPins([16, 17, 18, 19])
        try await display.write([1])
        #expect(free.pinsOn.isEmpty && error(of: 20) == .inUse(pin: 20, by: .bus("SPI1")))
        #expect(await error { try await display.transfer([1]) } != nil)
    }

    @Test func spiErrors() {
        #expect(PiPinsTests.error { try SPIDevice(bus: 0, chipSelect: 0, speed: 4000) } == .inUse(pin: 8, by: .system("NVRAM flash")))
        for chipSelect in [-1, 3, 255] { #expect(PiPinsTests.error { try SPIDevice(bus: 1, chipSelect: chipSelect, speed: 4000) } != nil) }
        #expect(PiPinsTests.error { try SPIDevice(bus: 1, chipSelect: 0, mode: 4, speed: 4000) } != nil)
        #expect(PiPinsTests.error { try SPIDevice(bus: 1, chipSelect: 0, speed: 3000) } == .notPossible("The clock of an SPI bus cannot be slower than 3052 Hz."))
        #expect(PiPinsTests.error { try SPIDevice(bus: 1, chipSelect: 0, speed: .max) } != nil)
        #expect(PiPinsTests.error { try SPIDevice(bus: .max, chipSelect: 0, speed: 4000) } != nil)
    }
} }
