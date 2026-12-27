// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import Synchronization
import Testing

extension AllTests { @Suite final class ServerTests: ServerCase {
    init() throws { try super.init() }

    @Test func piecesAndSeveralAtOnce() {
        let client = Client(port: port)
        let frame = Client.frame(Command.TRIG.rawValue, 17, 10, UInt32(1).bytes)
        for byte in frame {
            client.send([byte])
            usleep(200)
        }
        #expect(client.receive(16) == Array(frame.prefix(12)) + Int32(0).bytes)
        client.send((0..<3).flatMap { _ in Client.frame(Command.PIGPV.rawValue, 0, 0, []) })
        #expect(client.receive(48).count == 48)
        // The longest, with something behind it that nobody asked for
        #expect(client.call(.PIGPV, 0, 0, [UInt8](repeating: 1, count: 65_535)) == Reply(79))
    }

    @Test(arguments: [
        Client.frame(0, 0, 0, [UInt8](repeating: 0, count: 65_536)), Client.frame(119, 0, 0, []), Client.frame(.max, 0, 0, []),
        Array("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), Array("POST /api HTTP/1.1\r\n\r\n".utf8), [0x16, 3, 1, 2, 0, 1, 0, 1, 0xfc, 3, 3, 7, 0, 0, 0, 0],
    ]) func whoSpeaksSomethingElseIsPutOut(bytes: [UInt8]) {
        let client = Client(port: port)
        client.send(bytes)
        #expect(client.receive(1).isEmpty && lines.has("does not speak"))
    }

    @Test func aFrameThatNeverEndsHoldsNobodyUp() {
        let half = Client(port: port), other = Client(port: port)
        half.send(Array(Client.frame(4, 17, 1, [1, 2, 3]).dropLast()))
        #expect(other.call(.WRITE, 17, 1) == Reply(0))
        let slow = Client(port: port)
        slow.send(Client.frame(Command.MILS.rawValue, 300, 0, []))
        #expect(slow.isQuiet(milliseconds: 100) && other.call(.PIGPV) == Reply(79) && slow.receive(16).count == 16)
    }

    @Test func bothAddresses() {
        #expect(Client(port: port).call(.PIGPV) == Reply(79) && Client(port: port, isIPv6: true).call(.PIGPV) == Reply(79))
    }

    /// Instead of a password: nobody outside of this Mac can even connect.
    @Test func nowhereElse() {
        let listening = (0..<256).filter { Address.port(of: $0) == port && Address(of: $0, getpeername) == nil }.compactMap { Address(of: $0, getsockname)?.host }
        #expect(Set(listening) == [[127, 0, 0, 1], [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]])
    }

    @Test func sixtyFourConnections() {
        var clients = (0..<Server.connections).map { _ in Client(port: port) }
        #expect(clients.allSatisfy { $0.call(.PIGPV) == Reply(79) })
        #expect(Client(port: port).receive(1).isEmpty && lines.has("64 connections already"))
        clients.removeLast()
        #expect(eventually { Client(port: port).call(.PIGPV) == Reply(79) })
    }

    // MARK: The port

    /// A socket that listens there, as Jupyter's would
    private func occupy(_ family: Int32, everywhere: Bool) -> (socket: Int32, port: UInt16) {
        let one = socket(family, SOCK_STREAM, 0)
        var address = Address.own(0)[family == AF_INET ? 0 : 1].storage, yes: Int32 = 1
        if everywhere { for place in family == AF_INET ? 4..<8 : 8..<24 { address[place] = 0 } }
        setsockopt(one, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
        #expect(address.withUnsafeBytes { bind(one, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) } == 0 && listen(one, 5) == 0)
        return (one, Address.port(of: one))
    }

    @Test(arguments: [(AF_INET, true), (AF_INET, false), (AF_INET6, true), (AF_INET6, false)]) func portInUse(family: Int32, everywhere: Bool) throws {
        let (socket, port) = occupy(family, everywhere: everywhere)
        let log = Log { _ in }, daemon = try Daemon(log: log)
        let failure = #expect(throws: Failure.self) { try Server(port: port, daemon: daemon, log: log, admits: { _ in true }) }
        #expect(failure?.message.contains("Port \(port) is in use") == true)
        close(socket)
        // And neither of the two addresses was kept.
        for address in Address.own(port) { #expect(!address.isAnswering) }
    }

    // MARK: Who is it?

    private func admitted(_ client: Client, _ peer: Peer) -> Bool {
        let there = Address(of: client.socket, getsockname)!
        // The server's end of the same connection, which is in this process too
        return (0..<256).contains { file in Address(of: file, getpeername) == there && peer.isAdmitted(file) }
    }

    @Test func programsOfTheSameUser() {
        let four = Client(port: port), six = Client(port: port, isIPv6: true)
        #expect(four.call(.PIGPV) == Reply(79) && six.call(.PIGPV) == Reply(79))
        for client in [four, six] {
            #expect(admitted(client, .usual) && admitted(client, Peer { [geteuid(), 4242] }))
            #expect(!admitted(client, Peer { [4242] }) && !admitted(client, Peer { [] }))
        }
    }

    /// An honest client on 127.0.0.1 and a stranger on ::1 with the same port number: the stranger's own program is not found, and the honest one's must not count.
    @Test func theSamePortOnTheOtherAddress() throws {
        let honest = Client(port: port), there = Address(of: honest.socket, getsockname)!
        #expect(honest.call(.PIGPV) == Reply(79))
        // From a program that has gone: nobody has this end any more, but the server still has its own.
        let six = socket(AF_INET6, SOCK_STREAM, 0)
        var yes: Int32 = 1
        // The number may have been somebody's a moment ago.
        setsockopt(six, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
        let from = Address.own(there.port)[1].storage, to = Address.own(port)[1].storage
        try #require(from.withUnsafeBytes { bind(six, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) } == 0)
        try #require(to.withUnsafeBytes { connect(six, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) } == 0)
        let address = Address(of: six, getsockname)!
        #expect(eventually { (0..<256).contains { Address(of: $0, getpeername) == address } })
        let ours = try #require((0..<256).first { Address(of: $0, getpeername) == address }), copy = dup(ours)
        #expect(Peer.usual.isAdmitted(copy))
        shutdown(six, SHUT_RDWR)
        close(six)
        #expect(!Peer.usual.isAdmitted(copy))
        close(copy)
    }

    /// Each part counts: a program of the user may have the same ports on another address, or in the other family.
    @Test func whichEndItIs() {
        let four = Address.own(8888)[0], six = Address.own(8888)[1], port = Int32(UInt16(8888).byteSwapped)
        let own = [UInt8](repeating: 0, count: 12) + [127, 0, 0, 1], other = [UInt8](repeating: 0, count: 12) + [192, 168, 0, 7], ownSix = [UInt8](repeating: 0, count: 15) + [1]
        #expect(Peer.is(four, own, port, UInt8(INI_IPV4)) && Peer.is(six, ownSix, port, UInt8(INI_IPV6)))
        #expect(!Peer.is(four, other, port, UInt8(INI_IPV4)) && !Peer.is(four, own, port + 1, UInt8(INI_IPV4)) && !Peer.is(four, own, port, UInt8(INI_IPV6)))
        #expect(!Peer.is(six, own, port, UInt8(INI_IPV6)) && !Peer.is(six, ownSix, port, UInt8(INI_IPV4)))
    }

    @Test func strangersAreTurnedAway() throws {
        let lines = Lines(), log = Log(print: lines.add)
        let server = try Server(port: 0, daemon: Daemon(log: log), log: log, admits: { Peer { [4242] }.isAdmitted($0) })
        server.start()
        do {
            // pigpio.py can only tell the reason if its first command went out before the end.
            let client = Client(port: server.port)
            #expect(client.isQuiet(milliseconds: 100))
            #expect(client.call(.WRITE, 17, 1) == Reply(.min))
            #expect(lines.has("Refused a program") && pin(17).holder == kPinFree)
        }
        server.stop()
    }

    /// However many they are, and however slowly they talk: a program that may come in finds a place.
    @Test func strangersTakeNoPlaces() throws {
        let log = Log { _ in }, letsIn = Mutex(false)
        let server = try Server(port: 0, daemon: Daemon(log: log), log: log, admits: { _ in letsIn.withLock { $0 } })
        server.start()
        do {
            let slow = Client(port: server.port), others = (0..<Server.connections + 10).map { _ in Client(port: server.port) }
            var sent = 0, byte: UInt8 = 0
            while sent < 16, recv(slow.socket, &byte, 1, MSG_DONTWAIT) != 0 {
                slow.send([0])
                sent += 1
                if sent == 1 {
                    usleep(100_000)
                    letsIn.withLock { $0 = true }
                    #expect(Client(port: server.port).call(.PIGPV) == Reply(79))
                }
                usleep(150_000)
            }
            #expect(sent < 14, "one second for the whole request, not for each byte")
            withExtendedLifetime(others) {}
        }
        server.stop()
    }

    /// A second pigpiod does the first, to see whether the port is taken. In the log it must not look like a problem with sudo.
    @Test func whoLeavesAtOnce() throws {
        let lines = Lines(), log = Log(print: lines.add), slowly = Peer.usual
        let server = try Server(port: 0, daemon: Daemon(log: log), log: log, admits: { usleep(20_000); return slowly.isAdmitted($0) })
        server.start()
        do { _ = Client(port: server.port) }
        usleep(50_000)
        #expect(lines.all.isEmpty)
        do { Client(port: server.port).send(Client.frame(Command.WRITE.rawValue, 17, 1, [])) }
        #expect(eventually { lines.has("without waiting") } && !lines.has("Refused") && pin(17).holder == kPinFree)
        server.stop()
    }
} }

@Suite struct OptionTests {
    @Test func options() throws {
        #expect(try Options([]).port == 8888 && Options([]).pins == 0x0fff_fffc && !Options([]).staysInFront)
        let options = try Options(["-gl", "-p", "8889", "-x0xFF", "-s", "5", "-t0", "-m"])
        #expect(options.staysInFront && options.port == 8889 && options.pins == 0xff && options.remarks.count == 3)
        #expect(try Options(["-x", "-1"]).pins == .max && Options(["-v"]).showsVersion && Options(["-h"]).showsUsage && Options(["--help"]).showsUsage)
        // As in pigpio the variable wins, as the clients go by it.
        #expect(try Options(["-p", "9000"], environment: ["PIGPIO_PORT": "9001"]).port == 9001 && Options([], environment: ["PIGPIO_PORT": ""]).port == 8888)
    }

    @Test(arguments: [["-p"], ["-p", "80"], ["-p", "x"], ["-p", "32001"], ["-n", "192.0.2.7"], ["-k"], ["-z"], ["17"], ["-x", "pins"]]) func refused(arguments: [String]) {
        #expect(throws: Failure.self) { try Options(arguments) }
    }

    @Test func theSameLineComesOnceASecond() {
        let lines = Lines(), log = Log(print: lines.add)
        for _ in 0..<100 { log("one") }
        log("two")
        log("one")
        #expect(lines.all == ["one", "two", "one"])
        usleep(1_050_000)
        log("one")
        #expect(lines.all.count == 4)
    }

    @Test func aFileBeginsAnewWhenItIsLarge() throws {
        let path = NSTemporaryDirectory() + "pigpiod-\(UUID().uuidString).log", file = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        defer {
            close(file)
            unlink(path)
        }
        let limited = Log.lines(to: file, limit: 1000), unlimited = Log.lines(to: file)
        for number in 0..<100 { limited("line \(number)") }
        let text = try String(contentsOfFile: path, encoding: .utf8)
        #expect(text.count < 1100 && text.hasSuffix(" line 99\n") && !text.contains("\0"))
        for number in 0..<100 { unlimited("line \(number)") }
        #expect(try String(contentsOfFile: path, encoding: .utf8).count > 2500)
    }
}
