// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  BusDevices.swift
//
//  Devices on I2C and SPI. Each is an actor with a dispatch queue of its own: a transfer blocks that queue's thread and nothing else.
//

import Dispatch
internal import PiHeader

/// A device on an I2C bus.
///
///     let sensor = try I2CDevice(address: 0x76)
///     let id = try await sensor.read(1, from: 0xD0)[0]
///
/// Any number of devices and programs share a bus, each with its own speed. The bus has its pins, GPIO 2 and 3 for bus 1, as long as there is an object
/// for it. If the driver ends and comes back, the next transfer goes on by itself.
///
/// The device is an actor whose transfers wait on a thread of its own, on a slow bus for seconds. What belongs together goes into a method of an extension: there
/// no call needs `await`, so nothing from another task of the program comes between.
///
///     extension I2CDevice {
///         func measure() throws -> [UInt8] {
///             try write([0xF4, 0x25])
///             while try read(1, from: 0xF3)[0] & 8 != 0 {}
///             return try read(8, from: 0xF7)
///         }
///     }
///
/// Cancelling a task does not stop its transfers: the device may have acted on them, and a cancelled task must still be able to switch it off.
public actor I2CDevice {
    private nonisolated let queue = DispatchSerialQueue(label: "PiPins I2C", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let address: Int
    private let bus: Bus

    /// Opens the bus. It does not ask whether the device is there: the first transfer throws `PinError.noDevice` if it is not.
    ///
    /// - Parameters:
    ///   - address: 7 bits, as 0x76, without the bit for reading or writing that some data sheets add at the end.
    ///   - speed: In hertz, up to 1,000,000. Every device can do 100,000, most can do 400,000.
    public init(address: Int, bus number: Int = 1, speed: Int = 100_000) throws(PinError) {
        guard 0...127 ~= address else {
            throw .notPossible("An I2C address is a number from 0 to 0x7F.")
        }
        guard let index = Int32(exactly: number), let speed = UInt32(exactly: speed) else {
            throw .notPossible("There is no such bus or speed.")
        }
        self.address = address
        bus = try Bus("I2C\(number)", pins: number == 1 ? [2, 3] : []) { ph_i2c_open(index, speed, 0, &$0) }
    }

    /// Sends bytes, 8192 at most.
    public func write(_ bytes: [UInt8]) throws(PinError) {
        _ = try transfer(bytes, reading: 0)
    }

    /// Reads bytes. With a command, sends that first and keeps the bus in between, which is how most devices are told what is wanted.
    public func read(_ count: Int, after command: [UInt8] = []) throws(PinError) -> [UInt8] {
        guard count > 0 else {
            throw .notPossible("At least one byte has to be read.")
        }
        return try transfer(command, reading: count)
    }

    /// Reads bytes from a register on.
    public func read(_ count: Int, from register: UInt8) throws(PinError) -> [UInt8] {
        try read(count, after: [register])
    }

    private func transfer(_ bytes: [UInt8], reading count: Int) throws(PinError) -> [UInt8] {
        guard bytes.count <= kI2CBytes, count <= Int(kI2CBytes) - bytes.count else {
            throw .notPossible("One I2C transfer has at most \(kI2CBytes) bytes.")
        }
        var out = bytes, answer = [UInt8](repeating: 0, count: count)
        let error = out.withUnsafeMutableBufferPointer { out in
            answer.withUnsafeMutableBufferPointer { into in
                var messages: [ph_i2c_message] = []
                if !out.isEmpty || into.isEmpty {
                    messages.append(ph_i2c_message(bytes: out.baseAddress, length: UInt16(out.count), flags: 0, done: 0))
                }
                if !into.isEmpty {
                    messages.append(ph_i2c_message(bytes: into.baseAddress, length: UInt16(into.count), flags: UInt16(kI2CRead), done: 0))
                }
                return ph_i2c_transfer(bus.number, Int32(address), &messages, messages.count)
            }
        }
        guard error != PH_NO_DEVICE else {
            throw .noDevice(address: address)
        }
        try bus.check(error)
        return answer
    }
}

/// A device on an SPI bus, such as a display or a converter.
///
/// It shares its bus, has a thread of its own and keeps transfers together in an extension's method, all as `I2CDevice` does. An `OutputPin` needs no
/// `await` either, so there a display's data line changes exactly between two transfers.
public actor SPIDevice {
    private nonisolated let queue = DispatchSerialQueue(label: "PiPins SPI", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let bus: Bus
    private let writesOnly: Bool

    /// - Parameters:
    ///   - number: 0 or 1. Where a Pi has the flash chip for macOS's settings on SPI0, only 1 is there for programs.
    ///   - chipSelect: 0 or 1 on SPI0, 0 to 2 on SPI1, or `nil` if the device has none, or an `OutputPin` for it.
    ///   - mode: 0 to 3, from the device's data sheet.
    ///   - speed: In hertz, from 3052. The real one is never higher, and 50 MHz at most.
    ///   - writesOnly: Leaves the pin for incoming data free for other uses.
    public init(bus number: Int, chipSelect: Int?, mode: Int = 0, speed: Int, writesOnly: Bool = false) throws(PinError) {
        guard let index = Int32(exactly: number), let mode = Int32(exactly: mode), let speed = UInt32(exactly: speed), 0...2 ~= chipSelect ?? 0 else {
            throw .notPossible("There is no such bus, chip select, mode or speed.")
        }
        guard speed >= 3052 else { throw .notPossible("The clock of an SPI bus cannot be slower than 3052 Hz.") }
        self.writesOnly = writesOnly
        // Out, clock, in, and the chip selects.
        let all = number == 0 ? [10, 11, 9, 8, 7] : number == 1 ? [20, 21, 19, 18, 17, 16] : []
        let pins = all.enumerated().filter { $0.offset < 2 || ($0.offset == 2 && !writesOnly) || $0.offset - 3 == chipSelect }.map(\.element)
        bus = try Bus("SPI\(number)", pins: pins) {
            ph_spi_open(index, Int32(chipSelect ?? Int(kSPINoChipSelect)), mode, speed, UInt32(writesOnly ? kSPIOnlyWrites : 0), &$0)
        }
    }

    /// Sends bytes and drops what comes back. More than 65,536, or than 8 seconds take, go in several pieces, and the device is not selected for a moment
    /// between them. Displays do not mind.
    public func write(_ bytes: [UInt8]) throws(PinError) {
        // As many bytes as the bus has hertz are 8 seconds, and the driver takes no more than 10.
        let most = min(Int(kSPIBytes), max(1, Int(ph_bus_speed(bus.number))))
        for start in stride(from: 0, to: bytes.count, by: most) {
            try bus.check(bytes.withUnsafeBufferPointer { send($0[start..<min(start + most, $0.count)], into: nil) })
        }
    }

    /// Sends bytes and gives those that came back meanwhile, as many as were sent. To read only, send zeros. From 1 to 65,536 bytes, and no more than go over
    /// the bus in 10 seconds.
    public func transfer(_ bytes: [UInt8]) throws(PinError) -> [UInt8] {
        guard !writesOnly, 1...Int(kSPIBytes) ~= bytes.count else {
            throw .notPossible(writesOnly ? "This SPI device was opened only for writing." : "One SPI transfer has 1 to \(kSPIBytes) bytes.")
        }
        let speed = Int(ph_bus_speed(bus.number))
        guard bytes.count * 8 <= speed * Int(kSPILongest) else {
            throw .notPossible("One SPI transfer takes \(kSPILongest) seconds at most. That is \(speed * Int(kSPILongest) / 8) bytes at \(speed) hertz.")
        }
        var answer = bytes
        let error = answer.withUnsafeMutableBufferPointer { into in bytes.withUnsafeBufferPointer { send($0[...], into: into.baseAddress) } }
        try bus.check(error)
        return answer
    }

    private func send(_ bytes: Slice<UnsafeBufferPointer<UInt8>>, into answer: UnsafeMutablePointer<UInt8>?) -> Int32 {
        var part = ph_spi_part(write: UnsafeBufferPointer(rebasing: bytes).baseAddress, read: answer, length: UInt32(bytes.count), speed: 0, pause_us: 0, deselect: false)
        return ph_spi_transfer(bus.number, &part, 1, nil)
    }
}

/// A bus that is open for one device.
private final class Bus: Sendable {
    let number: Int32
    private let name: String
    private let mask: UInt32

    /// The pins are known here only to name who has them.
    init(_ name: String, pins: [Int], open: (inout Int32) -> Int32) throws(PinError) {
        self.name = name
        mask = pins.reduce(0) { $0 | 1 << UInt32($1) }
        var number: Int32 = 0
        let error = open(&number)
        guard error == PH_OK else { throw Self.error(error, name, mask) }
        self.number = number
    }

    /// Every transfer keeps the device and with it the bus, so none runs any more.
    deinit { ph_bus_close(number) }

    /// After the driver came back, a transfer opens the bus again, so it can also fail for the reasons that opening has.
    func check(_ error: Int32) throws(PinError) {
        guard error == PH_OK else { throw Self.error(error, name, mask) }
    }

    private static func error(_ error: Int32, _ name: String, _ mask: UInt32) -> PinError {
        error == PH_BUSY ? Header.holder(of: mask, for: name) ?? .busInUse(name) : PinError(error)
    }
}
