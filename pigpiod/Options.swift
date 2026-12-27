// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The arguments of pigpiod on Linux. Some have nothing to act on here, and some would open what this one keeps shut.
struct Options: Equatable {
    static let usualPort: UInt16 = 8888

    var port = Options.usualPort
    var staysInFront = false, showsVersion = false, showsUsage = false
    var pins: UInt32 = 0x0fff_fffc
    var remarks: [String] = []

    init(_ arguments: [String], environment: [String: String] = [:]) throws {
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            guard argument.hasPrefix("-"), argument.count > 1 else { throw Failure(message: "unknown argument \"\(argument)\"\n" + Self.usage) }
            if argument == "--help" { showsUsage = true; continue }
            var letters = argument.dropFirst()
            while let letter = letters.popFirst() {
                func value() throws -> String {
                    defer { letters = "" }
                    if !letters.isEmpty { return String(letters) }
                    guard let next = rest.popFirst() else { throw Failure(message: "-\(letter) needs a value\n" + Self.usage) }
                    return next
                }
                switch letter {
                case "g": staysInFront = true
                case "l": break
                case "v", "V": showsVersion = true
                case "h", "?": showsUsage = true
                case "p": port = try Self.port(value())
                case "x":
                    let text = try value()
                    guard let mask = Self.number(text) else { throw Failure(message: "-x needs a mask of GPIO numbers, such as 0x0FFFFFFC, and not \"\(text)\"") }
                    pins = UInt32(truncatingIfNeeded: mask)
                case "a", "b", "c", "d", "e", "s", "t":
                    _ = try value()
                    remarks.append("-\(letter) has no effect: it is about memory, clocks and DMA, which pigpiod for macOS does not use.")
                case "f", "m": remarks.append("-\(letter) has no effect on macOS.")
                case "n": throw Failure(message: "-n is not possible: pigpiod for macOS only serves programs on this Mac, as its protocol has no password.")
                case "k": throw Failure(message: "-k is not possible: the socket is the only way to pigpiod for macOS.")
                default: throw Failure(message: "unknown option \"-\(letter)\"\n" + Self.usage)
                }
            }
        }
        // As in pigpio this wins, so that clients and server agree.
        if let text = environment["PIGPIO_PORT"], !text.isEmpty { port = try Self.port(text) }
    }

    private static func port(_ text: String) throws -> UInt16 {
        guard let port = UInt16(text), 1024...32000 ~= port else { throw Failure(message: "the port is a number from 1024 to 32000, and not \"\(text)\"") }
        return port
    }

    /// Decimal, or 0x and hexadecimal
    private static func number(_ text: String) -> Int64? {
        text.lowercased().hasPrefix("0x") ? Int64(text.dropFirst(2), radix: 16) : Int64(text)
    }

    static let usage = """
        Use: pigpiod [-g] [-p port] [-x mask]
             pigpiod -v

        Lets programs on this Mac that use pigpio, such as pigpio.py, control the
        pins of a Raspberry Pi 5's header. It goes on in the background until it is
        ended with: killall pigpiod

          -g       stay in the foreground, and show the log
          -p port  1024 to 32000 instead of 8888. PIGPIO_PORT does the same, also
                   for the programs
          -x mask  the GPIOs that programs may change, instead of 0x0FFFFFFC. They
                   may read the others and listen to them
          -v       show the version of pigpio that it stands for

        In the background the log is Library/Logs/pigpiod.log, in your home folder
        or for root at the top of the disk.
        """
}
