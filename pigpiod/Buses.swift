// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader

/// An open bus with the address or the chip select that a client chose. It stays open until a client closes it or the server ends, as in pigpio.
final class Device: @unchecked Sendable {
    let lock = NSLock()
    let bus: Int32
    var address: Int32 = 0
    /// Low bit first, which is done here
    var turnsSent = false, turnsReceived = false
    var isOpen = true

    init(bus: Int32) { self.bus = bus }
}

extension Daemon {
    private enum Part {
        case write([UInt8]), read(Int)
        /// The device says how many bytes there are, up to 32.
        case block
    }

    /// Runs without the server's lock: a transfer takes as long as it takes, and only who uses the same bus waits.
    private func with<Value>(_ number: UInt32, in devices: KeyPath<Daemon, [Int: Device]>, _ work: (Device) throws -> Value) throws -> Value {
        guard let device = lock.withLock({ self[keyPath: devices][Int(number)] }) else { throw Refusal(.badHandle) }
        return try device.lock.withLock {
            guard device.isOpen else { throw Refusal(.badHandle) }
            return try work(device)
        }
    }

    private func open(_ devices: ReferenceWritableKeyPath<Daemon, [Int: Device]>, room: Int, name: String, pins: [Int], _ opening: (UnsafeMutablePointer<Int32>) -> Int32, _ refusal: (Int32) -> Refusal) throws -> Int {
        try lock.withLock {
            guard let number = (0..<room).first(where: { self[keyPath: devices][$0] == nil }) else { throw Refusal(.noHandle) }
            var bus: Int32 = 0, error = opening(&bus)
            if error == PH_BUSY, letGo(of: pins) { error = opening(&bus) }
            guard error == PH_OK else {
                var refusal = refusal(error)
                if error == PH_BUSY, let found = try? look(), let pin = pins.first(where: { ![kPinFree, kPinLeft].contains(Int(found[$0].holder)) && !(Int(found[$0].holder) == kPinBus && found[$0].holderName == name) }) {
                    refusal.reason = "GPIO \(pin) is in use by \(found[pin].holderText)."
                }
                throw refusal
            }
            self[keyPath: devices][number] = Device(bus: bus)
            return number
        }
    }

    private func close(_ number: UInt32, in devices: ReferenceWritableKeyPath<Daemon, [Int: Device]>) throws {
        try with(number, in: devices) { device in
            device.isOpen = false
            ph_bus_close(device.bus)
        }
        lock.withLock { self[keyPath: devices][Int(number)] = nil }
    }

    // MARK: I2C

    func i2c(_ command: Command, _ request: Request) throws -> (Int32, [UInt8]) {
        let (first, second, extra) = (request.first, request.second, request.extra)
        func byte(_ value: UInt32) throws -> UInt8 {
            guard let byte = UInt8(exactly: value) else { throw Refusal(.badParameter) }
            return byte
        }
        func word(_ value: UInt32) throws -> [UInt8] {
            guard let word = UInt16(exactly: value) else { throw Refusal(.badParameter) }
            return word.bytes
        }
        func block() throws -> [UInt8] {
            guard 1...32 ~= extra.count else { throw Refusal(.badParameter) }
            return extra
        }
        func value(_ bytes: [UInt8]) -> Int32 { bytes.reversed().reduce(0) { $0 << 8 | Int32($1) } }

        switch command {
        case .I2CO:
            guard second <= 0x7f else { throw Refusal(.badI2CAddress) }
            guard try request.number() == 0 else { throw Refusal(.badFlags) }
            guard first <= 99 else { throw Refusal(.badI2CBus) }
            let number = try open(\.i2c, room: 512, name: "I2C1", pins: first == 1 ? [2, 3] : [], { ph_i2c_open(Int32(first), 100_000, 0, $0) }, { Refusal($0, $0 == PH_NO_BUS ? .badI2CBus : .i2cOpenFailed) })
            lock.withLock { i2c[number]?.address = Int32(second) }
            return (Int32(number), [])
        case .I2CC:
            try close(first, in: \.i2c)
            return (0, [])
        default: break
        }
        return try with(first, in: \.i2c) { device in
            func write(_ bytes: [UInt8]) throws -> (Int32, [UInt8]) {
                _ = try transfer(device, device.address, [.write(bytes)], .i2cWriteFailed)
                return (0, [])
            }
            func read(_ parts: Part...) throws -> [UInt8] { try transfer(device, device.address, parts, .i2cReadFailed) }
            func counted(_ bytes: [UInt8]) -> (Int32, [UInt8]) { (Int32(bytes.count), bytes) }

            switch command {
            case .I2CRD:
                guard second > 0 else { throw Refusal(.badParameter) }
                return try counted(read(.read(Int(second))))
            case .I2CWD:
                guard !extra.isEmpty else { throw Refusal(.badParameter) }
                return try write(extra)
            case .I2CWQ:
                guard second <= 1 else { throw Refusal(.badParameter) }
                guard second == 0 else { throw Refusal(.badSMBusCommand, "An address alone, for reading, is not possible.") }
                do {
                    return try write([])
                } catch let refusal as Refusal where refusal.fault == .badSMBusCommand {
                    throw Refusal(.badSMBusCommand, "This bus cannot send an address alone.")
                }
            case .I2CRS: return try (value(read(.read(1))), [])
            case .I2CWS: return try write([byte(second)])
            case .I2CRB: return try (value(read(.write([byte(second)]), .read(1))), [])
            case .I2CWB: return try write([byte(second), byte(request.number())])
            case .I2CRW: return try (value(read(.write([byte(second)]), .read(2))), [])
            case .I2CWW: return try write([byte(second)] + word(request.number()))
            case .I2CRK: return try counted(read(.write([byte(second)]), .block))
            case .I2CWK: return try write([byte(second), UInt8(block().count)] + extra)
            case .I2CRI:
                let count = try request.number()
                guard 1...32 ~= count else { throw Refusal(.badParameter) }
                return try counted(read(.write([byte(second)]), .read(Int(count))))
            case .I2CWI: return try write([byte(second)] + block())
            case .I2CPC: return try (value(read(.write([byte(second)] + word(request.number())), .read(2))), [])
            case .I2CPK: return try counted(read(.write([byte(second), UInt8(block().count)] + extra), .block))
            default: return try counted(runList(device, extra))
            }
        }
    }

    /// i2c_zip(): several transfers from one list of commands. The whole list is looked at before anything is sent.
    private func runList(_ device: Device, _ commands: [UInt8]) throws -> [UInt8] {
        var rest = commands[...], isLong = false, address = device.address, total = 0
        var pieces: [(address: Int32, parts: [Part])] = [], parts: [Part] = []
        func cut() {
            if !parts.isEmpty { pieces.append((address, parts)) }
            parts = []
        }
        func number() throws -> Int {
            defer { isLong = false }
            guard let low = rest.popFirst() else { throw Refusal(.badI2CCommand) }
            guard isLong else { return Int(low) }
            guard let high = rest.popFirst() else { throw Refusal(.badI2CCommand) }
            return Int(high) << 8 | Int(low)
        }
        list: while let command = rest.popFirst() {
            switch command {
            case 0: break list
            case 1: isLong = true
            case 2, 3: cut()
            case 4:
                let next = try Int32(number())
                guard next <= 0x7f else { throw Refusal(.badI2CAddress) }
                guard parts.isEmpty || next == address else { throw Refusal(.badI2CSegment, "One transfer cannot have two addresses. End it before the next one.") }
                address = next
            case 5:
                guard let low = rest.popFirst(), let high = rest.popFirst() else { throw Refusal(.badI2CCommand) }
                guard low == 0, high == 0 else { throw Refusal(.badI2CSegment, "Only plain reads and writes are possible.") }
            case 6:
                let count = try number()
                total += count
                guard count > 0, total <= 32767 else { throw Refusal(.badI2CReadLength) }
                parts.append(.read(count))
            case 7:
                let count = try number()
                guard count > 0, count <= rest.count else { throw Refusal(.badI2CWriteLength) }
                parts.append(.write(Array(rest.prefix(count))))
                rest = rest.dropFirst(count)
            default: throw Refusal(.badI2CCommand)
            }
            if parts.count == kI2CMessages { cut() }
        }
        cut()
        return try pieces.flatMap { piece in
            let onlyWrites = piece.parts.allSatisfy { if case .write = $0 { true } else { false } }
            return try transfer(device, piece.address, piece.parts, onlyWrites ? .i2cWriteFailed : .i2cReadFailed)
        }
    }

    private func transfer(_ device: Device, _ address: Int32, _ parts: [Part], _ fault: Fault) throws -> [UInt8] {
        let lengths = parts.map { part in
            switch part {
            case .write(let bytes): bytes.count
            case .read(let count): count
            case .block: 33
            }
        }
        guard lengths.reduce(0, +) <= kI2CBytes else { throw Refusal(.badParameter, "One transfer has \(kI2CBytes) bytes at most.") }
        var bytes = zip(parts, lengths).flatMap { part, length in if case .write(let bytes) = part { bytes } else { [UInt8](repeating: 0, count: length) } }
        var result: [UInt8] = []
        let error = bytes.withUnsafeMutableBufferPointer { buffer in
            var place = 0
            var messages = zip(parts, lengths).map { part, length in
                defer { place += length }
                let flags = switch part {
                case .write: 0
                case .read: kI2CRead
                case .block: kI2CRead | kI2CLengthFromDevice
                }
                return ph_i2c_message(bytes: buffer.baseAddress.map { $0 + place }, length: UInt16(length), flags: UInt16(flags), done: 0)
            }
            let error = ph_i2c_transfer(device.bus, address, &messages, messages.count)
            place = 0
            for (part, length) in zip(parts, lengths) {
                switch part {
                case .write: break
                case .read: result += buffer[place..<place + length]
                case .block:
                    let count = Int(buffer[place])
                    // As on Linux, whose drivers take this for an error of the device
                    if error == PH_OK, !(1...32 ~= count) { return Int32(PH_DISTURBED) }
                    result += buffer[place + 1..<place + 1 + min(count, 32)]
                }
                place += length
            }
            return error
        }
        if error == PH_UNSUPPORTED { throw Refusal(error, .badSMBusCommand) }
        // An address that does not answer is what every search for devices meets, and no news for the log.
        if error == PH_NO_DEVICE { throw Refusal(fault) }
        try check(error, fault)
        return result
    }

    // MARK: SPI

    func spi(_ command: Command, _ request: Request) throws -> (Int32, [UInt8]) {
        let (first, second) = (request.first, request.second)
        switch command {
        case .SPIO:
            let flags = try request.number(), isSecond = flags >> 8 & 1 != 0
            guard first <= (isSecond ? 2 : 1) else { throw Refusal(.badSPIChannel) }
            guard 32_000...125_000_000 ~= second else { throw Refusal(.badSPISpeed) }
            let wordSize = flags >> 16 & 63
            guard flags < 1 << 22, flags >> 9 & 1 == 0, !isSecond || [0, 8].contains(wordSize) else {
                throw Refusal(.badFlags, "SPI has words of 8 bits and separate wires for both directions.")
            }
            let selectsItself = flags >> (5 + first) & 1 == 0, isHigh = flags >> (2 + first) & 1 != 0
            let select = [isSecond ? 18 : 8, isSecond ? 17 : 7, 16][Int(first)]
            let number = try open(\.spi, room: 32, name: isSecond ? "SPI1" : "SPI0", pins: (isSecond ? [19, 20, 21] : [9, 10, 11]) + (selectsItself ? [select] : []), {
                ph_spi_open(isSecond ? 1 : 0, selectsItself ? Int32(first) : Int32(kSPINoChipSelect), Int32(flags & 3), second, UInt32(selectsItself && isHigh ? kSPISelectHigh : 0), $0)
            }, { Refusal($0, .spiOpenFailed) })
            // The first bus has no such setting in pigpio, and gpiozero sends it all the same.
            lock.withLock {
                spi[number]?.turnsSent = isSecond && flags >> 14 & 1 != 0
                spi[number]?.turnsReceived = isSecond && flags >> 15 & 1 != 0
            }
            return (Int32(number), [])
        case .SPIC:
            try close(first, in: \.spi)
            return (0, [])
        case .SPIR:
            guard second <= kSPIBytes else { throw Refusal(.badSPICount) }
            let read = try with(first, in: \.spi) { try exchange($0, nil, Int(second), reads: true) }
            return (Int32(read.count), read)
        case .SPIW:
            _ = try with(first, in: \.spi) { try exchange($0, request.extra, request.extra.count, reads: false) }
            return (Int32(request.extra.count), [])
        default:
            let read = try with(first, in: \.spi) { try exchange($0, request.extra, request.extra.count, reads: true) }
            return (Int32(read.count), read)
        }
    }

    private func exchange(_ device: Device, _ sent: [UInt8]?, _ count: Int, reads: Bool) throws -> [UInt8] {
        guard count > 0 else { return [] }
        func turned(_ bytes: [UInt8]) -> [UInt8] {
            bytes.map { byte in (0..<8).reduce(0) { $0 | (byte >> $1 & 1) << (7 - $1) } }
        }
        let sent = device.turnsSent ? sent.map(turned) : sent
        var received = [UInt8](repeating: 0, count: reads ? count : 0)
        let error = received.withUnsafeMutableBufferPointer { received in
            func transfer(_ sent: UnsafePointer<UInt8>?) -> Int32 {
                var part = ph_spi_part(write: sent, read: reads ? received.baseAddress : nil, length: UInt32(count), speed: 0, pause_us: 0, deselect: false)
                return ph_spi_transfer(device.bus, &part, 1, nil)
            }
            return sent?.withUnsafeBufferPointer { transfer($0.baseAddress) } ?? transfer(nil)
        }
        if error == PH_BAD_ARGUMENT { throw Refusal(.badSPICount, "At this speed the transfer would take more than \(kSPILongest) seconds.") }
        try check(error, .spiTransferFailed)
        return device.turnsReceived ? turned(received) : received
    }
}
