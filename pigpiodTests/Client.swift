// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import Testing

/// What a client gets for a command: the number, and the bytes behind it.
struct Reply: Equatable, CustomStringConvertible {
    var result: Int32
    var data: [UInt8] = []

    init(_ result: Int32, _ data: [UInt8] = []) { (self.result, self.data) = (result, data) }
    /// The numbers themselves are compared in PinTests.
    init(_ fault: Fault) { result = fault.rawValue }
    var description: String { "\(result) \(data)" }
}

struct Report: Equatable, CustomStringConvertible {
    var number: UInt16, flags: UInt16, tick: UInt32, levels: UInt32
    func level(_ pin: Int) -> Int { Int(levels >> pin & 1) }
    var description: String { "#\(number) flags \(flags) tick \(tick) levels \(String(levels, radix: 2))" }
}

/// Speaks the protocol byte by byte, with nothing of the server's own code but the numbers of the commands.
final class Client {
    let socket: Int32

    init(port: UInt16, isIPv6: Bool = false) {
        socket = Darwin.socket(isIPv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        var limit = timeval(tv_sec: 2, tv_usec: 0), yes: Int32 = 1, size: Int32 = 1 << 16
        setsockopt(socket, SOL_SOCKET, SO_RCVBUF, &size, 4)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4)
        let address = Address.own(port)[isIPv6 ? 1 : 0].storage
        let result = address.withUnsafeBytes { connect(socket, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) }
        #expect(result == 0, "connect: \(errno)")
    }

    deinit { close(socket) }

    func send(_ bytes: [UInt8]) { _ = Darwin.send(socket, bytes, bytes.count, 0) }

    /// Fewer bytes if the server closes the connection or says nothing for 2 seconds
    func receive(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let done = recv(socket, &bytes, count, MSG_WAITALL)
        return Array(bytes.prefix(max(done, 0)))
    }

    static func frame(_ command: UInt32, _ first: UInt32, _ second: UInt32, _ extra: [UInt8]) -> [UInt8] {
        [command, first, second, UInt32(extra.count)].flatMap(\.bytes) + extra
    }

    @discardableResult func call(_ command: Command, _ first: Int = 0, _ second: Int = 0, _ extra: [UInt8] = []) -> Reply {
        let (first, second) = (UInt32(truncatingIfNeeded: first), UInt32(truncatingIfNeeded: second))
        send(Self.frame(command.rawValue, first, second, extra))
        let head = receive(16)
        guard head.count == 16 else { return Reply(.min) }
        #expect(head.word(0) == command.rawValue && head.word(4) == first && head.word(8) == second)
        let result = Int32(bitPattern: head.word(12))
        let hasData: [Command] = [.I2CRD, .I2CRK, .I2CRI, .I2CPK, .I2CZ, .SPIR, .SPIX]
        return Reply(result, hasData.contains(command) && result > 0 ? receive(Int(result)) : [])
    }

    @discardableResult func call(_ command: Command, _ first: Int, _ second: Int, number: UInt32) -> Reply { call(command, first, second, number.bytes) }

    func report() -> Report? {
        let bytes = receive(12)
        guard bytes.count == 12 else { return nil }
        let head = bytes.word(0)
        return Report(number: UInt16(truncatingIfNeeded: head), flags: UInt16(head >> 16), tick: bytes.word(4), levels: bytes.word(8))
    }

    /// Whether nothing comes for so long
    func isQuiet(milliseconds: Int32 = 30) -> Bool {
        var one = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
        return poll(&one, 1, milliseconds) == 0
    }
}

/// Two connections, as every client with callbacks has. It finds edges in the reports as pigpio.py does.
final class Listening {
    let commands: Client, reports: Client
    let handle: Int
    private var levels: UInt32

    init(port: UInt16) {
        commands = Client(port: port)
        reports = Client(port: port)
        levels = UInt32(bitPattern: reports.call(.BR1).result)
        handle = Int(reports.call(.NOIB).result)
        #expect(handle >= 0)
    }

    @discardableResult func listen(_ pins: Int...) -> Reply { commands.call(.NB, handle, pins.reduce(0) { $0 | 1 << $1 }) }

    /// The next edges of a pin, or nil where a report does not come
    func edges(_ pin: Int, _ count: Int) -> [Int?] { (0..<count).map { _ in edge(pin)?.level } }

    func edge(_ pin: Int) -> (level: Int, tick: UInt32)? {
        while let report = reports.report() {
            guard report.flags == 0 else { continue }
            let changed = levels ^ report.levels
            levels = report.levels
            if changed >> pin & 1 != 0 { return (report.level(pin), report.tick) }
        }
        return nil
    }

    /// Reads what has come, and gives the edges in it. Without a time it does not wait, as the thread of a client that had time to read before.
    @discardableResult func rest(_ pin: Int, milliseconds: Int32 = 30) -> [Int] {
        var found: [Int] = []
        while !reports.isQuiet(milliseconds: milliseconds), let report = reports.report() {
            if (levels ^ report.levels) >> pin & 1 != 0 { found.append(report.level(pin)) }
            levels = report.levels
        }
        return found
    }
}

/// The lines of the log
final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
    func has(_ text: String) -> Bool { all.contains { $0.contains(text) } }
}

func pin(_ number: Int) -> HeaderPin {
    var pins = [HeaderPin](repeating: HeaderPin(), count: Int(kHeaderPins))
    ph_look(&pins)
    return pins[number]
}

func eventually(_ isSo: () -> Bool) -> Bool {
    for _ in 0..<5000 {
        if isSo() { return true }
        usleep(1000)
    }
    return false
}

/// The simulated header without the flash chip, and a server on a free port
class ServerCase {
    let lines = Lines()
    let server: Server
    var port: UInt16 { server.port }

    init(permitted: UInt32 = 0x0fff_fffc, signOfLife: UInt64 = 60_000_000, admits: @escaping @Sendable (Int32) -> Bool = { _ in true }) throws {
        sim_start()
        sim_remove_flash()
        let log = Log(print: lines.add)
        server = try Server(port: 0, daemon: Daemon(log: log, permitted: permitted, signOfLife: signOfLife), log: log, admits: admits)
        server.start()
    }

    deinit { server.stop() }
}

/// One after the other, as they share the simulated header.
@Suite(.serialized) struct AllTests {}
