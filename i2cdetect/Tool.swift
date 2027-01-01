// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader

/// Finds the devices on an I2C bus, with the arguments and the table that i2cdetect on Linux is known for. It is written from the description of its use, not from
/// its source, which is GPL.
struct Tool {
    var print: (String) -> Void
    var complain: (String) -> Void
    /// A line that the user types, for the question before the search.
    var answer: () -> String?

    private struct Stop: Error {
        let message: String
    }

    private enum Way { case usual, write, read }

    /// Gives the exit status.
    func run(_ arguments: [String]) -> Int32 {
        do {
            try perform(arguments)
            return 0
        } catch {
            complain("i2cdetect: " + ((error as? Stop)?.message ?? "\(error)") + "\n")
            return 1
        }
    }

    private func perform(_ arguments: [String]) throws {
        var way = Way.usual, asks = true, all = false, words: [String] = []
        for argument in arguments {
            guard argument.hasPrefix("-"), argument.count > 1 else {
                words.append(argument)
                continue
            }
            for option in argument.dropFirst() {
                switch option {
                case "y": asks = false
                case "a": all = true
                case "q" where way != .read: way = .write
                case "r" where way != .write: way = .read
                case "q", "r": throw Stop(message: "only one of -q and -r is possible")
                case "l":
                    try list()
                    return
                case "V":
                    print("i2cdetect 0.1 of pitayaOS Settings, for macOS\n")
                    return
                case "h":
                    print(Self.usage)
                    return
                default: throw Stop(message: "unknown option \"-\(option)\"\n" + Self.usage)
                }
            }
        }
        guard words.count == 1 || words.count == 3 else { throw Stop(message: (words.isEmpty ? "which bus?" : "a bus, or a bus and two addresses") + "\n" + Self.usage) }
        guard let bus = Self.bus(words[0]) else { throw Stop(message: "\"\(words[0])\" is no bus") }
        var addresses = all ? 0...0x7f : 0x08...0x77
        if words.count == 3 {
            guard let first = Self.number(words[1]), let last = Self.number(words[2]), addresses.contains(first), addresses.contains(last), first <= last else {
                throw Stop(message: String(format: "the addresses are from 0x%02x to 0x%02x, the lower one first", addresses.lowerBound, addresses.upperBound))
            }
            addresses = first...last
        }
        if asks {
            // Not into the table, which may go to a file or another program.
            complain(String(format: "This talks to every address from 0x%02x to 0x%02x on bus %d. A few devices do something when they are\nspoken to, or lose data. ",
                         addresses.lowerBound, addresses.upperBound, bus) + "Go on? [Y/n] ")
            // Without anybody who could say yes, it is a no.
            guard let line = answer(), ["", "y", "yes"].contains(line.trimmingCharacters(in: .whitespaces).lowercased()) else { throw Stop(message: "nothing was done") }
        }
        try search(bus, addresses, way)
    }

    private static func bus(_ word: String) -> Int32? {
        // Also the name that -l shows
        let name = word.hasPrefix("/dev/") ? String(word.dropFirst(5)) : word.hasPrefix("RP1 I2C") ? String(word.dropFirst(7)) : word
        guard let number = Int32(name.hasPrefix("i2c-") ? String(name.dropFirst(4)) : name), (0...99).contains(number) else { return nil }
        return number
    }

    /// 0x1a, or decimal
    private static func number(_ word: String) -> Int? {
        word.lowercased().hasPrefix("0x") ? Int(word.dropFirst(2), radix: 16) : Int(word)
    }

    // MARK: The bus

    private func open(_ number: Int32) throws -> Int32 {
        var bus: Int32 = 0
        let error = ph_i2c_open(number, 100_000, 0, &bus)
        guard error == PH_OK else { throw Stop(message: "I2C\(number): " + reason(error, bus: number)) }
        return bus
    }

    private func reason(_ error: Int32, bus: Int32) -> String {
        // The pins of the others depend on what has them.
        if error == PH_BUSY, bus == 1 {
            var pins = [HeaderPin](repeating: HeaderPin(), count: Int(kHeaderPins))
            if ph_look(&pins) == PH_OK, let pin = [2, 3].first(where: { ![kPinFree, kPinLeft, kPinBus].contains(Int(pins[$0].holder)) }) {
                let name = withUnsafeBytes(of: pins[pin].name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                return "GPIO\(pin) is in use by " + (Int(pins[pin].holder) == kPinApp ? "\(name) (process \(pins[pin].process))." : "macOS (\(name)).")
            }
        }
        return String(cString: ph_error_text(error))
    }

    private func list() throws {
        for number: Int32 in 0...9 {
            let error = ph_i2c_exists(number)
            switch Int(error) {
            case PH_OK: break
            case PH_NO_BUS: continue
            default: throw Stop(message: String(cString: ph_error_text(error)))
            }
            print("i2c-\(number)\ti2c       \tRP1 I2C\(number)                        \tI2C adapter\n")
        }
    }

    private func search(_ number: Int32, _ addresses: ClosedRange<Int>, _ way: Way) throws {
        let bus = try open(number)
        defer { ph_bus_close(bus) }
        // Memories take an address alone for the begin of a write, and some lose data by it. This is where they usually are.
        func isMemory(_ address: Int) -> Bool { (0x30...0x37).contains(address) || (0x50...0x5f).contains(address) }
        // Whether the bus can send an address without a byte is known only after the first one.
        var way = way
        let trial = way == .usual ? addresses.first { !isMemory($0) } : way == .write ? addresses.lowerBound : nil
        if let trial, try probe(bus, number, trial, reads: false) == nil {
            guard way == .usual else { throw Stop(message: "this bus cannot send an address alone. Try -r") }
            way = .read
        }
        print("     0  1  2  3  4  5  6  7  8  9  a  b  c  d  e  f\n")
        for row in stride(from: 0, to: 0x80, by: 16) {
            var line = String(format: "%02x: ", row)
            for address in row..<row + 16 {
                guard addresses.contains(address) else {
                    line += "   "
                    continue
                }
                let reads = way == .read || way == .usual && isMemory(address)
                line += try probe(bus, number, address, reads: reads) == true ? String(format: "%02x ", address) : "-- "
            }
            print(line + "\n")
        }
    }

    /// Whether a device answers; nil if the bus cannot ask in this way.
    private func probe(_ bus: Int32, _ number: Int32, _ address: Int, reads: Bool) throws -> Bool? {
        var byte: UInt8 = 0
        let error = withUnsafeMutablePointer(to: &byte) {
            var message = ph_i2c_message(bytes: $0, length: reads ? 1 : 0, flags: UInt16(reads ? kI2CRead : 0), done: 0)
            return ph_i2c_transfer(bus, Int32(address), &message, 1)
        }
        switch Int(error) {
        case PH_OK: return true
        case PH_UNSUPPORTED where !reads: return nil
        // Somebody disturbs it at this address, or holds the clock for too long: no device that could be used.
        case PH_NO_DEVICE, PH_NO_ANSWER, PH_TIMEOUT, PH_DISTURBED: return false
        default: throw Stop(message: "I2C\(number): " + reason(error, bus: number))
        }
    }

    static let usage = """
        Use:
          i2cdetect [-y] [-a] [-q|-r] <bus> [<first> <last>]
          i2cdetect -l
          i2cdetect -V

        Shows which addresses answer on an I2C bus. The usual bus is 1, on GPIO 2
        and 3: i2cdetect -y 1

          -y  do not ask before it begins
          -a  also the addresses that are kept for other things: 0x00 to 0x7f
              instead of 0x08 to 0x77
          -q  send the address alone
          -r  read a byte
              Without these it sends the address alone if the bus can do that,
              but reads a byte where memories usually are
          -l  list the buses
          -V  show the version

        """
}
