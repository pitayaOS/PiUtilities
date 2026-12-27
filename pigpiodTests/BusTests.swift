// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import Testing

extension AllTests { @Suite final class BusTests: ServerCase {
    private lazy var client = Client(port: port)

    init() throws {
        try super.init()
        sim_i2c_add(0x50, 40)
    }

    private func open(_ address: Int = 0x50) -> Int { Int(client.call(.I2CO, 1, address, number: 0).result) }

    @Test func i2cDevice() {
        let handle = open()
        #expect(handle == 0 && open() == 1 && client.call(.I2CC, 0) == Reply(0) && client.call(.I2CC, 0) == Reply(.badHandle) && open() == 0, "the lowest free number")
        #expect(client.call(.I2CWD, handle, 0, [0x10, 1, 2, 3]) == Reply(0) && client.call(.I2CWS, handle, 0x10) == Reply(0))
        #expect(client.call(.I2CRD, handle, 3) == Reply(3, [1, 2, 3]) && client.call(.I2CWS, handle, 0x11) == Reply(0) && client.call(.I2CRS, handle) == Reply(2))
        #expect(client.call(.I2CRB, handle, 0x12) == Reply(3) && client.call(.I2CRW, handle, 0x10) == Reply(0x0201))
        #expect(client.call(.I2CWB, handle, 0x20, number: 0xab) == Reply(0) && client.call(.I2CWW, handle, 0x21, number: 0xbeef) == Reply(0))
        #expect((0x20...0x22).map { sim_i2c_peek(0x50, $0) } == [0xab, 0xef, 0xbe])
        #expect(client.call(.I2CRI, handle, 0x20, number: 3) == Reply(3, [0xab, 0xef, 0xbe]) && client.call(.I2CWI, handle, 0x30, [7, 8]) == Reply(0))
        #expect(client.call(.I2CWK, handle, 0x40, [5, 6]) == Reply(0) && client.call(.I2CRK, handle, 0x40) == Reply(2, [5, 6]), "with its length before it")
        #expect(client.call(.I2CPC, handle, 0x50, number: 0x0102) == Reply(0) && sim_i2c_peek(0x50, 0x50) == 2)
        // The device answers from the place behind what was written: the length, and so many bytes.
        sim_i2c_poke(0x50, 0x62, [2, 7, 8], 3)
        #expect(client.call(.I2CPK, handle, 0x60, [1]) == Reply(2, [7, 8]) && sim_i2c_peek(0x50, 0x60) == 1)
        #expect(client.call(.I2CRK, handle, 0x90) == Reply(.i2cReadFailed), "a length of 0")
    }

    @Test func i2cErrors() {
        #expect(client.call(.I2CO, 1, 0x80, number: 0) == Reply(.badI2CAddress) && client.call(.I2CO, 1, 0x50, number: 1) == Reply(.badFlags))
        #expect(client.call(.I2CO, 7, 0x50, number: 0) == Reply(.badI2CBus) && client.call(.I2CO, 1, 0x50) == Reply(.badParameter))
        let nobody = open(0x51), handle = open(), before = lines.all.count
        #expect(client.call(.I2CRS, nobody) == Reply(.i2cReadFailed) && client.call(.I2CWS, nobody, 1) == Reply(.i2cWriteFailed) && lines.all.count == before)
        #expect(client.call(.I2CWS, handle, 256) == Reply(.badParameter) && client.call(.I2CRD, handle, 0) == Reply(.badParameter) && client.call(.I2CWD, handle) == Reply(.badParameter))
        #expect(client.call(.I2CWI, handle, 0, [UInt8](repeating: 0, count: 33)) == Reply(.badParameter) && client.call(.I2CRI, handle, 0, number: 33) == Reply(.badParameter))
        #expect(client.call(.I2CRD, handle, 9000) == Reply(.badParameter) && lines.has("8192 bytes"))
        sim_i2c_allow_address_alone(false)
        #expect(client.call(.I2CWQ, handle, 0) == Reply(.badSMBusCommand) && client.call(.I2CWQ, handle, 1) == Reply(.badSMBusCommand))
        sim_i2c_allow_address_alone(true)
        #expect(client.call(.I2CWQ, handle, 0) == Reply(0) && client.call(.I2CWQ, nobody, 0) == Reply(.i2cWriteFailed))
        sim_i2c_trouble(true, -1)
        #expect(client.call(.I2CRS, handle) == Reply(.i2cReadFailed) && lines.has(String(cString: ph_error_text(Int32(PH_BUS_STUCK)))))
    }

    @Test func i2cList() {
        let handle = open(), before = sim_transfers()
        sim_i2c_poke(0x50, 0x10, [1, 2, 3, 4], 4)
        #expect(client.call(.I2CZ, handle, 0, [7, 1, 0x10, 6, 2, 7, 1, 0x13, 6, 1, 0]) == Reply(3, [1, 2, 4]) && sim_transfers() - before == 1, "in one piece")
        #expect(client.call(.I2CZ, handle, 0, [4, 0x50, 1, 7, 1, 0, 0x10, 3, 1, 6, 2, 0, 0, 6, 9]) == Reply(2, [1, 2]) && sim_transfers() - before == 3, "long numbers, a cut, and an end")
        #expect(client.call(.I2CZ, handle, 0, [7, 2, 0x30, 9]) == Reply(0) && sim_i2c_peek(0x50, 0x30) == 9)
        for (list, fault) in [([6, 0], Fault.badI2CReadLength), ([7, 2, 1], .badI2CWriteLength), ([8], .badI2CCommand), ([5, 1, 0], .badI2CSegment), ([6], .badI2CCommand), ([4, 0x80], .badI2CAddress),
                              ([7, 1, 0x30, 4, 0x51, 6, 1], .badI2CSegment)] as [([UInt8], Fault)] {
            #expect(client.call(.I2CZ, handle, 0, list) == Reply(fault), "\(list)")
        }
        #expect(sim_transfers() - before == 4, "a wrong list sends nothing")
        sim_i2c_add(0x51, 40)
        sim_i2c_poke(0x51, 0x10, [99], 1)
        #expect(client.call(.I2CZ, handle, 0, [4, 0x51, 7, 1, 0x10, 6, 1, 0]) == Reply(1, [99]), "another device")
    }

    @Test func aBusTakesPlainPinsThatNobodyListensTo() {
        client.call(.MODES, 2, 0)
        client.call(.MODES, 3, 0)
        #expect(pin(2).holder == kPinApp && open() == 0 && pin(2).holder == kPinBus)
        #expect(client.call(.MODES, 2, 0) == Reply(.inUse), "and not back")
        client.call(.I2CC, 0)
        client.call(.MODES, 2, 0)
        let listening = Listening(port: port)
        listening.listen(2)
        #expect(open() == Fault.i2cOpenFailed.rawValue && lines.has("GPIO 2 is in use by"))
    }

    @Test func aBusTakesNoServo() {
        client.call(.SERVO, 2, 1500)
        #expect(open() == Fault.i2cOpenFailed.rawValue && client.call(.GPW, 2) == Reply(1500))
    }

    /// More than the socket takes at once
    @Test func answersThatWaitForTheClient() {
        let handle = open(), count = 100
        for _ in 0..<count { client.send(Client.frame(Command.I2CRD.rawValue, UInt32(handle), 8000, [])) }
        usleep(100_000)
        for place in 0..<count {
            guard client.receive(16).word(12) == 8000, client.receive(8000).count == 8000 else { Issue.record("answer \(place)"); return }
        }
    }

    @Test func busesComeBackWithTheDriver() {
        let handle = open()
        sim_restart_driver()
        #expect(eventually { client.call(.I2CWB, handle, 0x10, number: 5) == Reply(0) } && sim_i2c_peek(0x50, 0x10) == 5)
    }

    // MARK: SPI

    private func openSPI(_ channel: Int = 0, speed: Int = 1_000_000, flags: UInt32 = 0) -> Reply { client.call(.SPIO, channel, speed, number: flags) }

    @Test func spi() {
        sim_spi_loop(true, 0)
        // gpiozero sends the size of a word also for the first bus.
        #expect(openSPI(1, flags: 8 << 16 | 3) == Reply(0))
        #expect(client.call(.SPIX, 0, 0, [1, 2, 3]) == Reply(3, [1, 2, 3]))
        var sent = [UInt8](repeating: 0, count: 3)
        let last = sim_spi_last(&sent, 3)
        #expect(last.chip_select == 1 && last.mode == 3 && last.speed == 1_000_000 && sent == [1, 2, 3])
        #expect(client.call(.SPIW, 0, 0, [9, 8]) == Reply(2) && client.call(.SPIR, 0, 4) == Reply(4, [0, 0, 0, 0]) && client.call(.SPIR, 0, 0) == Reply(0) && client.call(.SPIX, 0) == Reply(0))
        #expect(client.call(.SPIC, 0) == Reply(0) && pin(9).holder == kPinFree)
    }

    @Test func spiFlags() {
        sim_spi_loop(true, 0)
        // The second bus: low bit first when sending, then both ways
        #expect(openSPI(2, flags: 1 << 8 | 1 << 14) == Reply(0) && client.call(.SPIX, 0, 0, [0x01, 0x03]) == Reply(2, [0x80, 0xc0]))
        #expect(client.call(.SPIC, 0) == Reply(0) && openSPI(2, flags: 1 << 8 | 1 << 14 | 1 << 15) == Reply(0) && client.call(.SPIX, 0, 0, [0x01, 0x03]) == Reply(2, [0x01, 0x03]))
        #expect(sim_spi_last(nil, 0).chip_select == 2)
        // The chip select high, and none
        #expect(openSPI(0, flags: 1 << 2) == Reply(1) && client.call(.SPIW, 1, 0, [1]) == Reply(1) && sim_spi_last(nil, 0).flags & UInt32(kSPISelectHigh) != 0)
        #expect(client.call(.SPIC, 1) == Reply(0) && openSPI(0, flags: 1 << 5) == Reply(1) && client.call(.SPIW, 1, 0, [1]) == Reply(1) && sim_spi_last(nil, 0).chip_select == kSPINoChipSelect)
        #expect(pin(8).holder == kPinFree)
        // Each chip select has bits of its own.
        #expect(client.call(.SPIC, 1) == Reply(0) && openSPI(1, flags: 1 << 3) == Reply(1) && client.call(.SPIW, 1, 0, [1]) == Reply(1) && sim_spi_last(nil, 0).flags & UInt32(kSPISelectHigh) != 0)
        #expect(client.call(.SPIC, 1) == Reply(0) && openSPI(1, flags: 1 << 6) == Reply(1) && client.call(.SPIW, 1, 0, [1]) == Reply(1) && sim_spi_last(nil, 0).chip_select == kSPINoChipSelect)
    }

    @Test func spiErrors() {
        #expect(openSPI(2) == Reply(.badSPIChannel) && openSPI(3, flags: 1 << 8) == Reply(.badSPIChannel) && openSPI(speed: 31_999) == Reply(.badSPISpeed) && openSPI(speed: 125_000_001) == Reply(.badSPISpeed))
        #expect(openSPI(flags: 1 << 9) == Reply(.badFlags) && openSPI(flags: 1 << 22) == Reply(.badFlags) && openSPI(flags: 1 << 8 | 9 << 16) == Reply(.badFlags))
        #expect(openSPI(speed: 32_000) == Reply(0) && client.call(.SPIR, 0, 65_535) == Reply(.badSPICount) && lines.has("10 seconds"))
        sim_occupy_by_bus(17, "Serial0")
        #expect(openSPI(1, flags: 1 << 8) == Reply(.spiOpenFailed) && lines.has("GPIO 17 is in use by the serial port Serial0"))
        sim_start()
        #expect(openSPI(1) == Reply(.spiOpenFailed) && lines.has("GPIO 9 is in use by macOS"), "the flash chip has the bus: \(lines.all)")
    }
} }
