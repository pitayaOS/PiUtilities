// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import Testing

private let read = UInt16(kI2CRead), byDevice = UInt16(kI2CRead | kI2CLengthFromDevice)

/// One transfer. Bytes to be written, or how many to read; what was read and how far each message came.
private func transfer(_ bus: Int32, _ address: Int32, _ messages: [(bytes: [UInt8], flags: UInt16)]) -> (error: Int32, bytes: [[UInt8]], done: [UInt16]) {
    let buffers = messages.map { message in
        let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(message.bytes.count, 1))
        _ = buffer.initialize(from: message.bytes)
        return buffer
    }
    defer { buffers.forEach { $0.deallocate() } }
    var list = zip(messages, buffers).map { ph_i2c_message(bytes: $1.baseAddress, length: UInt16($0.bytes.count), flags: $0.flags, done: 99) }
    let error = ph_i2c_transfer(bus, address, &list, list.count)
    return (error, zip(messages, buffers).map { Array($1.prefix($0.bytes.count)) }, list.map(\.done))
}

private func openI2C() -> Int32 {
    var bus: Int32 = 0
    #expect(ph_i2c_open(1, 400_000, 0, &bus) == PH_OK)
    return bus
}

private func openSPI(_ chipSelect: Int32 = 0, mode: Int32 = 0, speed: UInt32 = 1_000_000, flags: Int = 0) -> Int32 {
    var bus: Int32 = 0
    #expect(ph_spi_open(1, chipSelect, mode, speed, UInt32(flags), &bus) == PH_OK)
    return bus
}

private func exchange(_ bus: Int32, _ bytes: [UInt8]) -> (error: Int32, bytes: [UInt8]) {
    var answer = [UInt8](repeating: 0xEE, count: bytes.count)
    let error = bytes.withUnsafeBufferPointer { out in
        answer.withUnsafeMutableBufferPointer { into in
            var part = ph_spi_part(write: out.baseAddress, read: into.baseAddress, length: UInt32(bytes.count), speed: 0, pause_us: 0, deselect: false)
            return ph_spi_transfer(bus, &part, 1, nil)
        }
    }
    return (error, answer)
}

extension HeaderTests { @Suite struct I2CTests {
    init() {
        sim_start()
        sim_i2c_add(0x76, 32)
    }

    @Test func writesAndReadsRegisters() {
        let bus = openI2C()
        #expect(ph_bus_speed(bus) == 400_000)
        #expect(transfer(bus, 0x76, [([0xF4, 0x27, 0xA0], 0)]).error == PH_OK)
        #expect(sim_i2c_peek(0x76, 0xF4) == 0x27 && sim_i2c_peek(0x76, 0xF5) == 0xA0)
        let answer = transfer(bus, 0x76, [([0xF4], 0), ([0, 0], read)])
        #expect(answer.error == PH_OK && answer.bytes[1] == [0x27, 0xA0] && answer.done == [1, 2])
        #expect(ph_bus_close(bus) == PH_OK)
    }

    @Test func theBusHasItsPinsWhileItIsOpen() {
        let first = openI2C(), second = openI2C()
        #expect(first != second)
        #expect(name(look()[2]) == "I2C1" && look()[3].holder == UInt8(kPinBus))
        #expect(ph_claim(bit(2)) == PH_BUSY)
        #expect(ph_bus_close(first) == PH_OK)
        #expect(look()[2].holder == UInt8(kPinBus))
        #expect(ph_bus_close(second) == PH_OK)
        #expect(look()[2].holder == UInt8(kPinFree))
        #expect(ph_claim(bit(2)) == PH_OK)
        var bus: Int32 = 0
        #expect(ph_i2c_open(1, 100_000, 0, &bus) == PH_BUSY)
    }

    @Test func errorsAreToldApart() {
        let bus = openI2C()
        #expect(transfer(bus, 0x40, [([0], 0)]).error == PH_NO_DEVICE)
        sim_i2c_add(0x40, 2)
        let refused = transfer(bus, 0x40, [([1], 0), ([1, 2, 3], 0), ([0], read)])
        #expect(refused.error == PH_NO_ANSWER && refused.done == [1, 2, 0])
        sim_i2c_trouble(true, -1)
        #expect(transfer(bus, 0x76, [([0], 0)]).error == PH_BUS_STUCK)
        sim_i2c_trouble(false, 3)
        sim_i2c_poke(0x76, 0, [7, 8, 9, 10], 4)
        let disturbed = transfer(bus, 0x76, [([0], 0), ([0xEE, 0xEE, 0xEE, 0xEE], read)])
        #expect(disturbed.error == PH_DISTURBED && disturbed.done == [1, 2])
        #expect(disturbed.bytes[1] == [7, 8, 0xEE, 0xEE], "only what was read is changed")
        sim_i2c_trouble(false, -1)
        #expect(transfer(bus, 0x76, [([0], 0)]).error == PH_OK)
    }

    @Test func severalReadsInOneTransfer() {
        let bus = openI2C()
        sim_i2c_poke(0x76, 0, [7, 8, 9, 10, 11], 5)
        let answer = transfer(bus, 0x76, [([0], 0), ([0, 0], read), ([3], 0), ([0, 0], read)])
        #expect(answer.error == PH_OK && answer.bytes[1] == [7, 8] && answer.bytes[3] == [10, 11] && answer.done == [1, 2, 1, 2])
    }

    @Test func theDeviceTellsTheLength() {
        let bus = openI2C()
        sim_i2c_poke(0x76, 0x10, [3, 11, 12, 13, 14], 5)
        let answer = transfer(bus, 0x76, [([0x10], 0), ([UInt8](repeating: 0, count: 33), byDevice)])
        #expect(answer.error == PH_OK && answer.done == [1, 4] && Array(answer.bytes[1].prefix(5)) == [3, 11, 12, 13, 0])
    }

    @Test func addressAlone() {
        let bus = openI2C()
        sim_i2c_allow_address_alone(false)
        #expect(transfer(bus, 0x76, [([], 0)]).error == PH_UNSUPPORTED)
        sim_i2c_allow_address_alone(true)
        #expect(transfer(bus, 0x76, [([], 0)]).error == PH_OK)
        #expect(transfer(bus, 0x20, [([], 0)]).error == PH_NO_DEVICE)
    }

    @Test func refusesWhatMakesNoSense() {
        let bus = openI2C(), spi = openSPI()
        let nowhere = transfer(bus, 128, [([0], 0), ([0], 0)]), wrong = transfer(bus, 0x76, [([0], 8), ([0], 0)])
        #expect(nowhere.error == PH_BAD_ARGUMENT && nowhere.done == [0, 0] && wrong.done == [0, 0])
        #expect(transfer(bus, 0x76, []).error == PH_BAD_ARGUMENT)
        #expect(transfer(bus, 0x76, [([], read)]).error == PH_BAD_ARGUMENT)
        #expect(transfer(bus, 0x76, [([0], byDevice), ([0], 0)]).error == PH_BAD_ARGUMENT)
        #expect(transfer(bus, 0x76, [([0], 8)]).error == PH_BAD_ARGUMENT)
        #expect(transfer(bus, 0x76, [([UInt8](repeating: 0, count: 8193), read)]).error == PH_BAD_ARGUMENT)
        #expect(transfer(bus, 0x76, [([UInt8](repeating: 0, count: 8192), read)]).error == PH_OK)
        #expect(transfer(bus, 0x76, .init(repeating: ([0], 0), count: 43)).error == PH_BAD_ARGUMENT)
        #expect(transfer(bus, 0x76, .init(repeating: ([0], 0), count: 42)).error == PH_OK)
        #expect(transfer(spi, 0x76, [([0], 0)]).error == PH_BAD_ARGUMENT)
        var other: Int32 = 0
        #expect(ph_i2c_open(7, 100_000, 0, &other) == PH_NO_BUS)
        #expect(ph_i2c_open(1, 0, 0, &other) == PH_BAD_ARGUMENT)
        #expect(ph_i2c_set_up(bus, 100_000, 1001) == PH_BAD_ARGUMENT)
        #expect(ph_bus_speed(bus) == 400_000, "a refused setting changes nothing")
        #expect(ph_i2c_set_up(bus, 3_400_000, 0) == PH_OK && ph_bus_speed(bus) == 1_000_000)
        #expect(ph_i2c_open(1, 3_400_000, 0, &other) == PH_OK && ph_bus_speed(other) == 1_000_000 && ph_bus_close(other) == PH_OK)
        #expect(ph_bus_close(bus) == PH_OK)
        #expect(ph_bus_close(bus) == PH_BAD_ARGUMENT)
        let next = openI2C()
        #expect(next != bus && transfer(bus, 0x76, [([0], 0)]).error == PH_BAD_ARGUMENT, "an old number is nobody's")
    }

    @Test func goesOnWhenTheDriverComesBack() {
        let bus = openI2C()
        #expect(ph_i2c_set_up(bus, 50_000, 60) == PH_OK)
        sim_restart_driver()
        let before = sim_transfers()
        #expect(transfer(bus, 0x76, [([5, 6], 0)]).error == PH_OK)
        #expect(sim_transfers() == before + 1 && ph_bus_speed(bus) == 50_000)
        var speed: UInt64 = 0, limit: UInt64 = 0
        sim_i2c_last(&speed, &limit)
        #expect(speed == 50_000 && limit == 60, "the driver was not told again")
    }

    /// The driver had ended before the call: nothing was sent.
    @Test func aTransferThatNeverBeganIsRepeated() {
        let bus = openI2C(), before = sim_transfers()
        sim_fail_call(kHeaderI2CService, UInt32(kI2CTransfer), kIOReturnNotReady, false)
        #expect(transfer(bus, 0x76, [([5, 6], 0)]).error == PH_OK)
        #expect(sim_transfers() == before + 1 && sim_i2c_peek(0x76, 5) == 6)
    }

    @Test func eachServiceEndsByItself() {
        #expect(ph_claim(bit(17)) == PH_OK)
        let bus = openI2C()
        sim_restart_service(kHeaderI2CService)
        #expect(transfer(bus, 0x76, [([5, 6], 0)]).error == PH_OK)
        #expect(ph_write(bit(17), 0) == PH_OK, "the claims are GPIO's")
        sim_restart_service(kHeaderGPIOService)
        #expect(transfer(bus, 0x76, [([5, 7], 0)]).error == PH_OK && sim_i2c_peek(0x76, 5) == 7)
        #expect(ph_write(bit(17), 0) == PH_NO_DRIVER)
        #expect(transfer(bus, 0x76, [([5, 8], 0)]).error == PH_OK)
    }

    /// Whatever the device got may have done something, so nobody but the program may decide to send it again.
    @Test func aTransferThatWasCutOffIsNotRepeated() {
        let bus = openI2C(), before = sim_transfers()
        sim_fail_call(kHeaderI2CService, UInt32(kI2CTransfer), kIOReturnAborted, true)
        #expect(transfer(bus, 0x76, [([5, 6], 0)]).error == PH_NO_DRIVER)
        #expect(sim_transfers() == before + 1)
        #expect(transfer(bus, 0x76, [([5, 7], 0)]).error == PH_OK)
        #expect(sim_transfers() == before + 2 && sim_i2c_peek(0x76, 5) == 7)
    }

    /// A counter: a write sets it, and takes two bytes at most; each read gives the next number, and pulls GPIO 17 up as an interrupt line would.
    @Test func aDeviceThatIsAFunction() {
        var number: UInt8 = 0
        withUnsafeMutablePointer(to: &number) { number in
            sim_i2c_device(0x20, { context, reads, bytes, length in
                let number = context!.assumingMemoryBound(to: UInt8.self)
                guard reads else {
                    if length == 1, bytes![0] == 99 { return -1 }         // SIM_NOT_THERE, as Swift reads it
                    if length > 0 { number.pointee = bytes![0] }
                    return min(length, 2)
                }
                number.pointee += 1
                bytes![0] = number.pointee
                sim_drive(17, 1)
                return length
            }, number)
            let bus = openI2C()
            #expect(ph_claim(bit(17)) == PH_OK && ph_set_up(bit(17), Int32(kGPIOInput), Int32(kGPIOPullDown), 0) == PH_OK)
            var levels: UInt32 = 0
            #expect(ph_read(&levels) == PH_OK && levels & bit(17) == 0)
            let both = transfer(bus, 0x20, [([5], 0), ([0, 0, 0], read)])
            #expect(both.error == PH_OK && both.bytes[1] == [6, 0xFF, 0xFF] && both.done == [1, 3])
            #expect(ph_read(&levels) == PH_OK && levels & bit(17) != 0)
            let long = transfer(bus, 0x20, [([1, 2, 3], 0)])
            #expect(long.error == PH_NO_ANSWER && long.done == [2])
            #expect(transfer(bus, 0x20, [([99], 0)]).error == PH_NO_DEVICE)
            #expect(transfer(bus, 0x20, [([0, 0, 0, 0], byDevice)]).bytes[0] == [2, 0xFF, 0xFF, 0])
            sim_i2c_device(0x20, nil, nil)
            #expect(transfer(bus, 0x20, [([5], 0)]).error == PH_NO_DEVICE)
        }
    }

    /// As on most boards: SPI0 has its usual pins, and two chip selects.
    @Test func withoutTheFlash() {
        sim_remove_flash()
        sim_spi_loop(true, 0)
        #expect((7...11).allSatisfy { look()[$0].holder == UInt8(kPinFree) })
        var bus: Int32 = 0
        #expect(ph_spi_open(0, 2, 0, 1_000_000, 0, &bus) == PH_BAD_ARGUMENT)
        for (chipSelect, pins) in [(Int32(0), [8, 9, 10, 11]), (1, [7, 9, 10, 11])] {
            #expect(ph_spi_open(0, chipSelect, 0, 1_000_000, 0, &bus) == PH_OK)
            #expect((0..<Int(kHeaderPins)).filter { look()[$0].holder == UInt8(kPinBus) } == pins)
            #expect(exchange(bus, [1, 2, 3]).bytes == [1, 2, 3] && sim_spi_last(nil, 0).chip_select == chipSelect)
            #expect(ph_bus_close(bus) == PH_OK)
        }
    }

    /// RP1Header: one connection is one device.
    @Test func aChipSelectIsOpenOnce() {
        var first: Int32 = 0, second: Int32 = 0
        #expect(ph_spi_open(1, 0, 0, 1_000_000, 0, &first) == PH_OK)
        #expect(ph_spi_open(1, 0, 0, 1_000_000, 0, &second) == PH_BUSY)
        #expect(ph_spi_open(1, 1, 0, 1_000_000, 0, &second) == PH_OK && ph_bus_close(second) == PH_OK)
        #expect(ph_spi_open(1, Int32(kSPINoChipSelect), 0, 1_000_000, 0, &second) == PH_OK && ph_bus_close(second) == PH_OK)
        #expect(ph_spi_set_up(first, 3, 500_000, 0) == PH_OK, "its own does not count")
        #expect(ph_bus_close(first) == PH_OK)
        #expect(ph_spi_open(1, 0, 0, 1_000_000, 0, &second) == PH_OK && ph_bus_close(second) == PH_OK)
    }

    /// No bus is one thing, no driver another: a program may wait for the driver.
    @Test func looksForABusWithoutOpeningIt() {
        #expect(ph_i2c_exists(1) == PH_OK)
        #expect(ph_i2c_exists(7) == PH_NO_BUS)
        #expect(ph_i2c_exists(-1) == PH_BAD_ARGUMENT && ph_i2c_exists(100) == PH_BAD_ARGUMENT)
        sim_occupy(2, "another")
        var bus: Int32 = 0
        #expect(ph_i2c_open(1, 100_000, 0, &bus) == PH_BUSY)
        #expect(ph_i2c_exists(1) == PH_OK, "also if another program has its pins")
        sim_driver_away(true)
        #expect(ph_i2c_exists(1) == PH_NO_DRIVER && ph_i2c_exists(7) == PH_NO_DRIVER)
    }

    @Test func whileTheDriverIsAway() {
        #expect(ph_claim(bit(17)) == PH_OK)
        let bus = openI2C()
        sim_driver_away(true)
        var other: Int32 = 0
        #expect(transfer(bus, 0x76, [([0], 0)]).error == PH_NO_DRIVER)
        #expect(transfer(bus, 0x76, [([0], 0)]).error == PH_NO_DRIVER)
        #expect(ph_i2c_open(1, 100_000, 0, &other) == PH_NO_DRIVER)
        #expect(ph_spi_open(1, 0, 0, 1_000_000, 0, &other) == PH_NO_DRIVER)
        sim_driver_away(false)
        #expect(transfer(bus, 0x76, [([0], 0)]).error == PH_OK)
    }

    @Test func eachTransferIsWhole() async {
        sim_i2c_add(0x50, 32)
        let first = openI2C(), second = openI2C()
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    let bus = worker % 2 == 0 ? first : second, place = UInt8(worker * 8)
                    for round in 0..<200 {
                        let value = UInt8((round + worker) % 256)
                        #expect(transfer(bus, 0x50, [([place, value, value], 0)]).error == PH_OK)
                        #expect(transfer(bus, 0x50, [([place], 0), ([0, 0], read)]).bytes[1] == [value, value])
                    }
                }
            }
        }
    }

    @Test func manyBusesOpenAndClose() async {
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<100 {
                        let bus = openI2C()
                        #expect(transfer(bus, 0x76, [([0], 0)]).error == PH_OK)
                        #expect(ph_bus_close(bus) == PH_OK)
                    }
                }
            }
        }
        #expect(look()[2].holder == UInt8(kPinFree))
    }
} }

extension HeaderTests { @Suite struct SPITests {
    init() { sim_start() }

    /// It answers with what it got plus its chip select, once for each time that it is selected: the first byte of the answer counts those.
    @Test func aDeviceThatIsAFunction() {
        var calls: UInt8 = 0
        withUnsafeMutablePointer(to: &calls) { calls in
            sim_spi_device(1, { context, chipSelect, sent, received, length in
                let calls = context!.assumingMemoryBound(to: UInt8.self)
                calls.pointee += 1
                for i in 1..<length { received![i] = sent![i] &+ UInt8(chipSelect) }
                received![0] = calls.pointee
            }, calls)
            let bus = openSPI(2)
            #expect(exchange(bus, [1, 2, 3]).bytes == [1, 4, 5])
            for (deselect, expected) in [(false, [UInt8(2), 4, 5, 6]), (true, [3, 4, 4, 6])] {
                var answer = [UInt8](repeating: 0xEE, count: 4)
                let bytes: [UInt8] = [1, 2, 3, 4]
                bytes.withUnsafeBufferPointer { out in
                    answer.withUnsafeMutableBufferPointer { into in
                        let parts = [0, 2].map { ph_spi_part(write: out.baseAddress! + $0, read: into.baseAddress! + $0, length: 2, speed: 0, pause_us: 0, deselect: deselect) }
                        #expect(ph_spi_transfer(bus, parts, 2, nil) == PH_OK)
                    }
                }
                #expect(answer == expected)
            }
            sim_spi_device(1, nil, nil)
            #expect(exchange(bus, [1, 2]).bytes == [0, 0])
        }
    }

    @Test func sendsAndReceives() {
        sim_spi_loop(true, 0)
        let bus = openSPI(1, mode: 3, speed: 3_000_000)
        #expect(ph_bus_speed(bus) <= 3_000_000 && ph_bus_speed(bus) > 2_900_000)
        #expect(exchange(bus, [1, 2, 3]).bytes == [1, 2, 3])
        let last = sim_spi_last(nil, 0)
        #expect(last.chip_select == 1 && last.mode == 3 && last.length == 3 && last.selections == 1)
        let much = (0..<65536).map { UInt8(truncatingIfNeeded: $0 &* 7) }
        #expect(exchange(bus, much).bytes == much)
        #expect(exchange(bus, much + [0]).error == PH_BAD_ARGUMENT)
    }

    @Test func severalParts() {
        sim_spi_loop(true, 5)
        let bus = openSPI()
        let command: [UInt8] = [0x9F]
        var answer = [UInt8](repeating: 0xEE, count: 3), gaps: UInt32 = 0
        let error = command.withUnsafeBufferPointer { command in
            answer.withUnsafeMutableBufferPointer { answer in
                let parts = [ph_spi_part(write: command.baseAddress, read: nil, length: 1, speed: 500_000, pause_us: 10, deselect: true),
                             ph_spi_part(write: nil, read: answer.baseAddress, length: 3, speed: 0, pause_us: 0, deselect: true)]
                return ph_spi_transfer(bus, parts, 2, &gaps)
            }
        }
        var sent = [UInt8](repeating: 0xEE, count: 4)
        #expect(error == PH_OK && answer == [0, 0, 0] && gaps == 5)
        #expect(sim_spi_last(&sent, 4).selections == 2 && sent == [0x9F, 0, 0, 0])
        let told = (0..<2).map { sim_spi_last_part($0) }
        #expect(told.map(\.speed) == [500_000, 0] && told.map(\.pause) == [10, 0] && told.map(\.length) == [1, 3])
        #expect(told.map(\.flags) == [UInt32(kSPIWrite | kSPIDeselectAfter), UInt32(kSPIRead | kSPIDeselectAfter)])
    }

    @Test func aSpeedThatWasToldGivesItselfAgain() {
        let bus = openSPI()
        for (asked, real) in [(49_000_000, 33_333_333), (33_333_333, 33_333_333), (8_333_333, 8_333_333), (8_300_000, 7_692_307), (2_400_000, 2_380_952), (4_000_000_000, 50_000_000), (3051, 3051)] {
            #expect(ph_spi_set_up(bus, 0, UInt32(asked), 0) == PH_OK)
            #expect(ph_bus_speed(bus) == real)
        }
        #expect(ph_spi_set_up(bus, 0, 3050, 0) == PH_UNSUPPORTED && ph_spi_set_up(bus, 0, 0, 0) == PH_BAD_ARGUMENT)
        var part = ph_spi_part(write: nil, read: nil, length: 1, speed: 3050, pause_us: 0, deselect: false)
        #expect(ph_spi_transfer(bus, &part, 1, nil) == PH_BAD_ARGUMENT, "for a part it is another error")
        part.speed = 3051
        #expect(ph_spi_transfer(bus, &part, 1, nil) == PH_OK)
        #expect(ph_bus_speed(bus) == 3051, "refused, so all stays as it was")
        #expect(ph_bus_close(bus) == PH_OK)
    }

    @Test func theClockRestsAsTheModeWants() {
        let none = Int32(kSPINoChipSelect), first = openSPI(none)
        #expect(look()[21].level == 0)
        #expect(ph_spi_set_up(first, 3, 1_000_000, 0) == PH_OK)
        #expect(look()[21].level == 1)
        // As the driver says it: another connection that has the bus set up keeps the clock where it is, until its own next transfer.
        let second = openSPI(none, mode: 0)
        #expect(look()[21].level == 1)
        #expect(exchange(second, [1]).error == PH_OK && look()[21].level == 0)
        #expect(exchange(first, [1]).error == PH_OK && look()[21].level == 1)
        #expect(ph_spi_set_up(second, 2, 1_000_000, 0) == PH_OK)
        #expect(ph_bus_close(first) == PH_OK)
        #expect(look()[21].level == 1)
        #expect(ph_spi_set_up(second, 1, 1_000_000, 0) == PH_OK)
        #expect(look()[21].level == 0)
        // Refused: nothing moves.
        #expect(ph_spi_set_up(second, 7, 1_000_000, 0) == PH_BAD_ARGUMENT && look()[21].level == 0)
        #expect(ph_bus_close(second) == PH_OK)
    }

    @Test func takesOnlyThePinsItNeeds() {
        let bus = openSPI(0, flags: kSPIOnlyWrites)
        #expect(look()[18].holder == UInt8(kPinBus) && look()[20].holder == UInt8(kPinBus) && look()[21].holder == UInt8(kPinBus))
        #expect(ph_claim(bit(19)) == PH_OK, "data in is free for a display's data/command line")
        let second = openSPI(Int32(kSPINoChipSelect), flags: kSPIOnlyWrites | kSPINoClock)
        #expect(ph_bus_close(bus) == PH_OK)
        #expect(look()[20].holder == UInt8(kPinBus) && look()[21].holder == UInt8(kPinFree) && look()[18].holder == UInt8(kPinFree))
        #expect(ph_spi_set_up(second, 0, 1_000_000, 0) == PH_BUSY, "now data in is needed, and the program has it")
        #expect(exchange(second, [1]).error == PH_OK, "it goes on as it was")
        #expect(ph_bus_close(second) == PH_OK)
    }

    @Test func refusesWhatMakesNoSense() {
        var bus: Int32 = 0
        #expect(ph_spi_open(0, 0, 0, 1_000_000, 0, &bus) == PH_BUSY, "held back for the flash")
        #expect(ph_spi_open(3, 0, 0, 1_000_000, 0, &bus) == PH_NO_BUS)
        #expect(ph_spi_open(1, 3, 0, 1_000_000, 0, &bus) == PH_BAD_ARGUMENT)
        #expect(ph_spi_open(1, 0, 4, 1_000_000, 0, &bus) == PH_BAD_ARGUMENT)
        #expect(ph_spi_open(1, 0, 0, 0, 0, &bus) == PH_BAD_ARGUMENT)
        #expect(ph_spi_open(1, 0, 0, 1_000_000, 8, &bus) == PH_BAD_ARGUMENT)
        #expect(ph_spi_open(1, 0, 0, 3000, 0, &bus) == PH_UNSUPPORTED, "the clock cannot be that slow")
        bus = openSPI(speed: 4000)
        #expect(exchange(bus, []).error == PH_BAD_ARGUMENT)
        #expect(exchange(bus, [UInt8](repeating: 0, count: 6000)).error == PH_BAD_ARGUMENT, "12 seconds")
        #expect(ph_spi_transfer(bus, nil, 1, nil) == PH_BAD_ARGUMENT)
        sim_refuse(true)
        var other: Int32 = 0
        #expect(ph_spi_open(1, 1, 0, 1_000_000, 0, &other) == PH_NOT_ALLOWED)
    }

    @Test func settingsAndTheChipSelectSurviveTheDriver() {
        let bus = openSPI(2, mode: 1)
        #expect(ph_spi_set_up(bus, 2, 500_000, UInt32(kSPISelectHigh)) == PH_OK)
        sim_restart_driver()
        #expect(exchange(bus, [1]).error == PH_OK)
        let last = sim_spi_last(nil, 0)
        #expect(last.chip_select == 2 && last.mode == 2 && last.speed == 500_000 && last.flags == UInt32(kSPISelectHigh))
    }

    @Test func withoutTheDriver() {
        let bus = openSPI()
        sim_end()
        #expect(exchange(bus, [1]).error == PH_BAD_ARGUMENT)
        var other: Int32 = 0
        #expect(ph_spi_open(1, 0, 0, 1_000_000, 0, &other) == PH_NO_DRIVER)
    }
} }
