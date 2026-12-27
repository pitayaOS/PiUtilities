// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  Sensors.swift
//
//  Sensors whose signals need exact times, which the driver keeps: thermometers on 1-Wire, and the HX711 of scales. Written from their data sheets.
//  Python/piheader/wire.py and scales.py do the same.
//

import Dispatch
public import Foundation
internal import PiHeader

extension Claim {
    /// `PH_OK`, or the two that are for a sensor's code to decide: `PH_LATE` and `PH_TIMEOUT`.
    fileprivate func callTimed(_ function: () -> Int32) throws(PinError) -> Int32 {
        var result = Int32(PH_OK)
        try callSlowly {
            result = function()
            return result == PH_LATE || result == PH_TIMEOUT || result == PH_UNSUPPORTED ? Int32(PH_OK) : result
        }
        guard result != PH_UNSUPPORTED else { throw .notPossible("Sensors with exact times need a newer driver for the header: RP1Header 1.5.0 or later.") }
        return result
    }
}

/// Until when something is tried again if macOS is too busy for it.
private struct Patience {
    var end = SuspendingClock.now
    private var pause: UInt32 = 1000

    init(_ limit: Duration) { end += limit }

    /// Whether there is time for another try.
    func check() throws(PinError) {
        guard SuspendingClock.now < end else { throw .tooBusy }
    }

    mutating func rest() throws(PinError) {
        try check()
        usleep(pause)
        pause = min(2 * pause, 50_000)          // it is not to keep macOS busy itself
    }
}

/// A 1-Wire line on any pin, for thermometers such as the DS18B20.
///
///     let line = try OneWireBus(4)
///     print(try await line.temperature())
///
/// A sensor needs three wires: ground, data and 3.3 V, and a resistor of 4.7 kΩ between data and 3.3 V. Power over the data line does not work here. Several
/// sensors can share the line; then each is asked by its number:
///
///     for sensor in try await line.sensors() {
///         print(sensor, try await line.temperature(of: sensor))
///     }
///
/// It is an actor whose calls wait on a thread of its own, up to a second for a temperature, and longer if macOS is too busy: then it tries again for ten seconds. Cancelling a task does not stop them. It needs RP1Header 1.5.0 or later.
public actor OneWireBus {
    /// The number that a sensor has from its maker. No other one has it.
    public struct Sensor: Hashable, Sendable, LosslessStringConvertible {
        /// As it goes over the line, the first bit lowest: the kind, 6 bytes of its own, and a checksum.
        let address: UInt64

        /// What it is: 0x28 for a DS18B20.
        public var kind: UInt8 { UInt8(truncatingIfNeeded: address) }
        /// As Linux writes it, such as "28-0000012345ab".
        public var description: String {
            let own = String(address >> 8 & 0xFFFF_FFFF_FFFF, radix: 16)
            return String(kind >> 4, radix: 16) + String(kind & 15, radix: 16) + "-" + String(repeating: "0", count: 12 - own.count) + own
        }

        /// From what `description` gives, for a program that knows its sensors.
        public init?(_ description: String) {
            let parts = description.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].count == 2, parts[1].count == 12, parts.allSatisfy({ $0.allSatisfy { $0.isHexDigit && $0.isASCII } }),
                  let kind = UInt64(parts[0], radix: 16), let own = UInt64(parts[1], radix: 16) else {
                return nil
            }
            let body = own << 8 | kind
            address = body | UInt64(OneWireBus.checksum(OneWireBus.bytes(body, 7))) << 56
        }

        init(address: UInt64) { self.address = address }
    }

    /// What ended an exchange on the line.
    private enum Interruption: Error {
        /// macOS was too busy for the exact times. It has to begin anew, with a reset.
        case late
        case failed(PinError)
    }
    private enum Command {
        static let search: UInt64 = 0xF0, match: UInt64 = 0x55, convert: UInt64 = 0x44, read: UInt64 = 0xBE, power: UInt64 = 0xB4
    }
    private static let tries = 10, mostSensors = 100
    /// DS18S20, DS1822, DS18B20, DS1825 and DS28EA00: they measure in the same way.
    private static let thermometers: Set<UInt8> = [0x10, 0x22, 0x28, 0x3B, 0x42]
    private static let advice = "Check its three wires and the resistor between data and 3.3 V."

    private nonisolated let queue = DispatchSerialQueue(label: "PiPins 1-Wire", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let claim: Claim
    private let pin: Int32
    private var patience = Patience(.zero)

    /// Takes the pin. It does not ask whether a sensor is there.
    ///
    /// - Parameter number: The GPIO number, 0 to 27. Raspberry Pi OS uses GPIO 4 if nothing else is said.
    public init(_ number: Int = 4) throws(PinError) {
        // The chip's own resistor is far weaker than the one that the sensor asks for, but does no harm beside it.
        claim = try Claim(inputs: [number], pull: .up, debounce: .zero)
        pin = Int32(number)
    }

    /// All sensors that answer, none if there is nobody.
    ///
    /// - Parameter limit: For so long it tries again if macOS is too busy for the exact times. `.zero` throws `PinError.tooBusy` at once.
    public func sensors(within limit: Duration = .seconds(10)) throws(PinError) -> [Sensor] {
        patience = Patience(limit)
        return try search()
    }

    private func search() throws(PinError) -> [Sensor] {
        var found: [Sensor] = [], last: UInt64 = 0, split = -1
        while found.count < Self.mostSensors {
            guard let next = try findSensor(after: last, split) else { break }
            // One that was pulled out meanwhile leads to another a second time.
            if !found.contains(Sensor(address: next.address)) { found.append(Sensor(address: next.address)) }
            (last, split) = next
            if split < 0 { break }
        }
        return found
    }

    /// Measures, which takes up to 0.75 seconds.
    ///
    /// - Parameters:
    ///   - sensor: Which one. It can be left out if there is only one on the line.
    ///   - limit: For so long it tries again if macOS is too busy for the exact times. The time of measuring counts too. `.zero` throws `PinError.tooBusy` at once.
    public func temperature(of sensor: Sensor? = nil, within limit: Duration = .seconds(10)) throws(PinError) -> Measurement<UnitTemperature> {
        patience = Patience(limit)
        let sensor = if let sensor { sensor } else { try onlySensor() }
        guard Self.thermometers.contains(sensor.kind) else {
            throw .notPossible("The 1-Wire device \(sensor) is no thermometer that PiPins knows.")
        }
        guard try ask(sensor, Command.power, 1)[0] & 1 == 1 else {
            throw .notPossible("The 1-Wire sensor gets its power from the data line, which does not work here. Connect its third wire, VDD, to 3.3 V.")
        }
        try measure(sensor)
        var memory = try self.memory(of: sensor)
        guard sensor.kind != 0x3B || memory[4] >> 7 == 0 else {
            // The same kind as a DS1825, but another format, with faults in it.
            throw .notPossible("The 1-Wire device \(sensor) is a converter for thermocouples (MAX31850), which PiPins does not know.")
        }
        var degrees = Self.degrees(sensor, memory)
        if degrees == 85 {
            // That is also what a sensor says that has lost its power meanwhile. Twice in a row is hardly that.
            try measure(sensor)
            memory = try self.memory(of: sensor)
            degrees = Self.degrees(sensor, memory)
        }
        return Measurement(value: degrees, unit: .celsius)
    }

    private static func degrees(_ sensor: Sensor, _ memory: [UInt8]) -> Double {
        let bits = UInt16(memory[0]) | UInt16(memory[1]) << 8, value = Double(Int16(bitPattern: bits))
        // A DS18S20 counts in halves of a degree, and says by two more numbers how far it is between them.
        if sensor.kind == 0x10 {
            return memory[7] == 0 ? value / 2 : (value / 2).rounded(.down) - 0.25 + Double(Int(memory[7]) - Int(memory[6])) / Double(memory[7])
        }
        // With less than 12 bits its lowest ones mean nothing.
        return Double(Int16(bitPattern: bits & .max << UInt16(3 - memory[4] >> 5 & 3))) / 16
    }

    private func onlySensor() throws(PinError) -> Sensor {
        let all = try search()
        guard let one = all.first else { throw Self.nobody }
        guard all.count == 1 else { throw .notPossible("There are \(all.count) sensors on this 1-Wire line. Say which one is meant.") }
        return one
    }

    /// No checksum protects this command, and a sensor that has not got it would give its old value as a new one. So it has to say once that it is not done.
    private func measure(_ sensor: Sensor) throws(PinError) {
        for _ in 0..<Self.tries {
            _ = try ask(sensor, Command.convert, 0)
            guard try !isDone() else { continue }
            let end = SuspendingClock.now + .seconds(1)
            while true {
                let isOver = SuspendingClock.now > end
                if try isDone() { return }
                guard !isOver else { throw .transferFailed("The 1-Wire sensor does not finish measuring. \(Self.advice)") }
                usleep(5000)
            }
        }
        // Another one on the line may have answered the resets. Then this one is not there, and that is what it says.
        _ = try memory(of: sensor)
        throw .transferFailed("The 1-Wire sensor does not begin to measure. \(Self.advice)")
    }

    /// Whether the sensor that has got the last command says that it is done. If macOS was late nothing is lost: it says the same again.
    private func isDone() throws(PinError) -> Bool {
        try again { () throws(Interruption) in try exchange(1, 1) == 1 }
    }

    /// The nine bytes that a sensor remembers.
    private func memory(of sensor: Sensor) throws(PinError) -> [UInt8] {
        for _ in 0..<Self.tries {
            let bytes = try ask(sensor, Command.read, 9)
            guard bytes.contains(where: { $0 != 0xFF }) else { throw Self.nobody }
            // Nothing but zeros has a right checksum too, and would be 0 degrees. No sensor says that: some of its bits are always ones.
            if Self.checksum(bytes) == 0, bytes.contains(where: { $0 != 0 }) { return bytes }
        }
        throw Self.disturbed
    }

    // MARK: On the line

    private static let nobody = PinError.noSensor("No 1-Wire sensor answers. \(advice)")
    private static let disturbed = PinError.transferFailed("The answers on the 1-Wire line are disturbed. \(advice)")

    /// A reset, the sensor's number, what it is to do, and so many bytes that it says.
    private func ask(_ sensor: Sensor, _ command: UInt64, _ count: Int) throws(PinError) -> [UInt8] {
        try again { () throws(Interruption) in
            guard try reset() else { throw .failed(Self.nobody) }
            _ = try exchange(8, Command.match)
            _ = try exchange(64, sensor.address)
            _ = try exchange(8, command)
            var bytes: [UInt8] = []
            while bytes.count < count {
                let size = min(count - bytes.count, 8)
                bytes += Self.bytes(try exchange(8 * size, .max >> UInt64(64 - 8 * size)), size)
            }
            return bytes
        }
    }

    /// The next number after the last one, and the last place where a 1 is still to be looked at, or -1. A wrong checksum is noise, or somebody came or went.
    private func findSensor(after last: UInt64, _ split: Int) throws(PinError) -> (address: UInt64, split: Int)? {
        for _ in 0..<Self.tries {
            guard let next = try again({ () throws(Interruption) in try walk(last, split) }) else { return nil }
            if next.address != 0, Self.checksum(Self.bytes(next.address, 8)) == 0 { return next }
        }
        throw Self.disturbed
    }

    private func walk(_ last: UInt64, _ split: Int) throws(Interruption) -> (address: UInt64, split: Int)? {
        guard try reset() else { return nil }
        _ = try exchange(8, Command.search)
        var address: UInt64 = 0, following = -1
        for place in 0..<64 {
            // All of them say the bit, and then its opposite.
            let two = try exchange(2, 3)
            guard two != 3 else { return (0, -1) }                      // nobody is left: it is asked again
            var isOne = two == 1
            if two == 0 {                                               // there are some with 0 and some with 1
                isOne = place == split || (place < split && last >> UInt64(place) & 1 == 1)
                if !isOne { following = place }
            }
            _ = try exchange(1, isOne ? 1 : 0)
            address |= (isOne ? 1 : 0) << UInt64(place)
        }
        return (address, following)
    }

    private func again<Result>(_ action: () throws(Interruption) -> Result) throws(PinError) -> Result {
        while true {
            do throws(Interruption) {
                return try action()
            } catch {
                if case .failed(let error) = error { throw error }
                try patience.rest()
            }
        }
    }

    private func reset() throws(Interruption) -> Bool {
        var isAnswered = false
        try call { ph_wire_reset(pin, &isAnswered) }
        return isAnswered
    }

    /// Sends bits, the first one lowest, and gives what was seen. To read, send ones.
    private func exchange(_ count: Int, _ bits: UInt64) throws(Interruption) -> UInt64 {
        var seen: UInt64 = 0
        try call { ph_wire_bits(pin, Int32(count), bits, &seen) }
        return seen
    }

    private func call(_ function: () -> Int32) throws(Interruption) {
        let result: Int32
        do throws(PinError) {
            result = try claim.callTimed(function)
        } catch {
            throw .failed(error)
        }
        guard result == PH_OK else { throw .late }
    }

    static func bytes(_ bits: UInt64, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: bits >> UInt64(8 * $0)) } }

    /// 0 for bytes that end with their right checksum.
    static func checksum(_ bytes: [UInt8]) -> UInt8 {
        bytes.reduce(0) { sum, byte in (0..<8).reduce(sum ^ byte) { sum, _ in sum >> 1 ^ (sum & 1 == 1 ? 0x8C : 0) } }
    }
}

/// The HX711, which measures the load cells of scales, on two pins.
///
///     let scales = try HX711(data: 5, clock: 6)
///     let empty = try await scales.value(middleOf: 5)
///     let weight = Double(try await scales.value() - empty) / 412.5     // so many steps are one gram: find out yours with a known weight
///
/// Feed its board with 3.3 V and not with 5 V: the data pin gives out what the board is fed with.
///
/// It is an actor whose calls wait on a thread of its own, usually 0.1 seconds for a value, and up to 0.4 after a pause. If macOS is too busy it tries again for ten seconds. Cancelling a task does not stop them. It needs RP1Header 1.5.0 or later.
public actor HX711 {
    /// Which pair of the chip's inputs is measured, and how much it is amplified.
    public enum Input: Sendable {
        /// Channel A, 128 times. This is what most boards for scales use.
        case a128
        case a64
        /// Channel B, 32 times.
        case b32

        fileprivate var pulses: Int32 {
            switch self {
            case .a128: 25
            case .b32: 26
            case .a64: 27
            }
        }
    }

    private static let tries = 10
    /// Nanoseconds. At 80 values in a second the next one comes after 12.5 ms.
    private static let newest: UInt64 = 11_000_000
    /// It needs 0.4 seconds after its power came on, or after another input.
    private static let silence = Duration.seconds(2)
    /// From one word to the next it takes 100 ms, or 12.5 if its board is set to 80 values in a second. After its power was off it takes four times as long, and then the word is of channel A
    /// again, without a sign of that. So a word counts for another input only if it came sooner after the one before it than this.
    private static let pauses = (slow: Duration.milliseconds(240), fast: Duration.milliseconds(30))

    private nonisolated let queue = DispatchSerialQueue(label: "PiPins HX711", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let claim: Claim
    private let data: Int, clock: Int
    private let pulses: Int32
    /// Whether the chip stands at the beginning of a word. At first nobody knows: an earlier program may have ended in the middle of one.
    private var isSure = false
    /// When its last word was read, and how long the next one may take.
    private var last = ContinuousClock.now, pause = pauses.slow

    /// Takes the pins. It does not ask whether the chip is there.
    public init(data: Int, clock: Int, input: Input = .a128) throws(PinError) {
        claim = try Claim([data, clock])
        (self.data, self.clock, pulses) = (data, clock, input.pulses)
        try claim.call { _ in ph_set_up(1 << UInt32(data), Int32(kGPIOInput), Int32(kGPIOPullUp), 0) }
        try claim.call { _ in ph_set_up(1 << UInt32(clock), Int32(kGPIOOutput), Int32(kGPIOPullNone), 0) }
    }

    /// What the chip measures next, -8,388,607 to 8,388,606. Only differences between two values mean something.
    ///
    /// - Parameters:
    ///   - count: Measures so often and gives the middle value, which leaves out what a knock on the table did.
    ///   - limit: For so long it tries again for each value if macOS is too busy for the exact times. `.zero` throws `PinError.tooBusy` at once.
    public func value(middleOf count: Int = 1, within limit: Duration = .seconds(10)) throws(PinError) -> Int {
        guard count > 0 else { throw .notPossible("At least one value has to be measured.") }
        var values: [Int] = []
        for _ in 0..<count {
            var patience = Patience(limit)
            values.append(try next(&patience))
        }
        return values.sorted()[count / 2]
    }

    private func next(_ patience: inout Patience) throws(PinError) -> Int {
        // Whatever ends this, the next one begins with a restart.
        let wasSure = isSure
        isSure = false
        let word = try readWord(isSure: wasSure, &patience)
        isSure = true
        guard word != 0x7FFFFF, word != 0x800000 else {
            throw .transferFailed("The HX711's input is out of its range. Check the load cell's four wires.")
        }
        return Int(word) - (word >> 23 == 1 ? 1 << 24 : 0)
    }

    private func readWord(isSure: Bool, _ patience: inout Patience) throws(PinError) -> UInt32 {
        var isSure = isSure, wrong = 0, old = 0
        while wrong < Self.tries {
            if !isSure {
                old = 0
                try restart()
                // It begins with channel A, 128 times. The pulses of the first word choose what the second one is of.
                if pulses != Input.a128.pulses {
                    let start = ContinuousClock.now
                    guard try clockOut() != nil else {
                        try patience.rest()
                        continue
                    }
                    last = .now
                    pause = last - start > .milliseconds(200) ? Self.pauses.slow : Self.pauses.fast
                }
                isSure = true
            }
            guard let levels = try clockOut() else {
                isSure = false
                try patience.rest()
                continue
            }
            let before = last
            last = .now
            // After its word it holds the line high.
            guard levels >> 24 == 1 << UInt32(pulses - 24) - 1 else {
                isSure = false
                wrong += 1
                continue
            }
            if pulses == Input.a128.pulses || last - before <= pause {
                return (0..<24).reduce(0) { $0 << 1 | levels >> $1 & 1 }
            }
            // It may have been off. But this word has chosen the input of the next one. That one takes longer if the input was another one. If a third is too late, macOS was busy.
            old += 1
            if old > 2 { try patience.check() }
        }
        throw .transferFailed("What GPIO \(data) says is no HX711's word. Check the wires, and that data and clock are not swapped.")
    }

    /// The levels of its next new value, the first bit lowest, or `nil` if macOS was too late for it.
    private func clockOut() throws(PinError) -> UInt32? {
        let end = SuspendingClock.now + Self.silence
        var levels: UInt32 = 0, result = Int32(PH_OK)
        repeat {
            result = try claim.callTimed { ph_clock_new_bits(Int32(data), Int32(clock), pulses, Self.newest, 250_000_000, &levels) }
            // It only looks at the pin while it waits, and that also works when the pin is not ours any more.
            if result == PH_TIMEOUT { _ = try claim.levels() }
            guard result != PH_TIMEOUT || SuspendingClock.now < end else {
                throw .noSensor("The HX711 has no value: its data pin, GPIO \(data), stays high. Check its wires and its power.")
            }
        } while result == PH_TIMEOUT
        return result == PH_LATE ? nil : levels
    }

    /// Off and on again.
    private func restart() throws(PinError) {
        try claim.call { _ in ph_write(1 << UInt32(clock), 1 << UInt32(clock)) }
        usleep(200)
        try claim.call { _ in ph_write(1 << UInt32(clock), 0) }
    }
}
