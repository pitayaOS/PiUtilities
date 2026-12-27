// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A socket of a client. Its thread reads; answers come from that thread, reports from another one, and each goes out whole.
final class Connection: @unchecked Sendable {
    enum Outcome { case isSent, waits, hasNoRoom }

    /// Reports that wait for a client that does not read, in bytes
    private static let room = 1 << 20

    let socket: Int32
    /// What this connection was told by BR1. Clients begin their comparing with it.
    var levels: UInt32?
    private let lock = NSLock()
    private var waiting: [UInt8] = [], isOver = false

    init(_ socket: Int32) {
        self.socket = socket
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        _ = fcntl(socket, F_SETFD, FD_CLOEXEC)
        var yes: Int32 = 1, size: Int32 = 1 << 17
        // Else macOS keeps megabytes for a client that does not read.
        setsockopt(socket, SOL_SOCKET, SO_SNDBUF, &size, 4)
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4)
        setsockopt(socket, SOL_SOCKET, SO_KEEPALIVE, &yes, 4)
        setsockopt(socket, IPPROTO_TCP, TCP_NODELAY, &yes, 4)
    }

    /// Waits for so many bytes; nil if the client has gone, or the time in milliseconds for all of them is over.
    func read(_ count: Int, limit: Int32 = -1) -> [UInt8]? {
        let end = now() + UInt64(max(limit, 0)) * 1000
        var bytes = [UInt8](repeating: 0, count: count), done = 0
        while done < count {
            let read = bytes.withUnsafeMutableBytes { recv(socket, $0.baseAddress! + done, count - done, 0) }
            if read > 0 {
                done += read
            } else if read < 0, errno == EAGAIN {
                var one = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
                let time = now()
                if poll(&one, 1, limit < 0 ? -1 : Int32((max(end, time) - time + 999) / 1000)) == 0 { return nil }
            } else if read == 0 || errno != EINTR {
                return nil
            }
        }
        return bytes
    }

    var isClosedByClient: Bool {
        var one = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
        return poll(&one, 1, 0) > 0 && one.revents & Int16(POLLHUP) != 0
    }

    /// Does not wait. Clients read an answer's first 16 bytes with one call, so they have to go out with one.
    @discardableResult func put(_ bytes: [UInt8], isReport: Bool = false) -> Outcome {
        lock.withLock {
            if isReport, waiting.count > Self.room { return .hasNoRoom }
            waiting += bytes
            sendSome()
            return waiting.isEmpty ? .isSent : .waits
        }
    }

    /// Sends what the socket takes, and says whether something is left.
    func push() -> Bool {
        lock.withLock {
            sendSome()
            return !waiting.isEmpty
        }
    }

    func waitUntilSent() {
        while push() {
            var one = pollfd(fd: socket, events: Int16(POLLOUT), revents: 0)
            poll(&one, 1, -1)
        }
    }

    private func sendSome() {
        var done = 0
        while done < waiting.count, !isOver {
            let sent = waiting.withUnsafeBytes { send(socket, $0.baseAddress! + done, $0.count - done, 0) }
            if sent > 0 { done += sent } else if errno == EAGAIN { break } else if errno != EINTR { isOver = true }
        }
        if isOver || done == waiting.count { waiting.removeAll(keepingCapacity: waiting.count < 1 << 16) } else if done > 0 { waiting.removeFirst(done) }
    }

    func end() {
        lock.withLock {
            isOver = true
            waiting = []
            close(socket)
        }
    }
}

struct Failure: Error {
    let message: String
}

/// Listens on this Mac's own addresses, 127.0.0.1 and ::1, and on no others: the protocol has no password.
final class Server: @unchecked Sendable {
    static let connections = 64
    /// Connections that nobody has looked at yet, and refused ones that have not ended. They take none of the places above, or a stranger could keep those.
    private static let unknown = 16

    let port: UInt16
    private let daemon: Daemon
    private let log: Log
    /// Whether the program at the other end may use the pins
    private let admits: @Sendable (Int32) -> Bool
    private let sockets: [Int32]
    private let lock = NSLock(), checking = NSLock()
    private var clients: Set<Int32> = [], isOver = false
    private var admitted = 0, refused = 0
    private let hasEnded = DispatchSemaphore(value: 0)

    /// Port 0 is any free one, for tests.
    init(port: UInt16, daemon: Daemon, log: Log, admits: @escaping @Sendable (Int32) -> Bool) throws {
        (self.daemon, self.log, self.admits) = (daemon, log, admits)
        // Binding alone does not tell: it also works beside a program that listens on all addresses, and would take its visitors away.
        for address in Address.own(port) where port != 0 && address.isAnswering {
            throw Failure(message: "Port \(port) is in use, perhaps by another pigpiod or by Jupyter. Choose another one with -p, and tell the clients: PIGPIO_PORT=8889")
        }
        for attempt in 1... {
            let first = try Address.own(port)[0].listen()
            let real = Address.port(of: first)
            do {
                let second = try Address.own(real)[1].listen(isOptional: true)
                (sockets, self.port) = ([first, second].filter { $0 >= 0 }, real)
                return
            } catch {
                close(first)
                if port != 0 || attempt == 10 { throw error }
            }
        }
        fatalError()
    }

    func start() {
        for socket in sockets { thread("clients") { self.accept(from: socket) } }
        thread("reports", .userInteractive) { self.daemon.report() }
    }

    /// For tests: a server otherwise ends with its process.
    func stop() {
        lock.withLock { isOver = true }
        // A last visitor wakes each thread. Only then may the numbers of the sockets be used again.
        for address in Address.own(port).prefix(sockets.count) { _ = address.isAnswering }
        sockets.forEach { _ in hasEnded.wait() }
        sockets.forEach { close($0) }
        while lock.withLock({ clients.forEach { shutdown($0, SHUT_RDWR) }; return !clients.isEmpty }) { usleep(100) }
        daemon.end()
    }

    private func thread(_ name: String, _ quality: QualityOfService = .userInitiated, _ work: @escaping @Sendable () -> Void) {
        let thread = Thread(block: work)
        (thread.name, thread.qualityOfService) = (name, quality)
        thread.start()
    }

    private func accept(from socket: Int32) {
        defer { hasEnded.signal() }
        while true {
            let client = Darwin.accept(socket, nil, nil)
            if lock.withLock({ isOver }) { return _ = close(client) }
            guard client >= 0 else {
                // Too many open files, or the client has gone already.
                usleep(10_000)
                continue
            }
            // Each of them is soon looked at. The next ones wait in the socket's own queue.
            while lock.withLock({ !isOver && clients.count - admitted - refused >= Self.unknown }) { usleep(1000) }
            guard lock.withLock({ !isOver && clients.insert(client).inserted }) else { return _ = close(client) }
            thread("client") {
                let connection = Connection(client)
                self.serve(connection)
                // Out of the list first: its number may be another one's as soon as it is closed.
                self.lock.withLock { _ = self.clients.remove(client) }
                connection.end()
            }
        }
    }

    private func serve(_ connection: Connection) {
        // One at a time: for a stranger it looks at every program of the user.
        guard checking.withLock({ admits(connection.socket) }) else {
            // The other end is not to be found if it has closed. A second pigpiod does that, which only looks whether the port is taken.
            guard !connection.isClosedByClient else {
                if connection.read(Request.size, limit: 0) != nil { log("A program ended its connection without waiting for the answer. pigpiod could not see whose it was, and did nothing.") }
                return
            }
            log(geteuid() == 0 ? "Refused a program. This pigpiod runs as root, and only lets in root, the user at the screen, and who started it with sudo. Others need sudo for their scripts."
                : "Refused a program that does not run as the same user as pigpiod. Start scripts and pigpiod both without sudo.")
            guard lock.withLock({
                if refused < Self.unknown { refused += 1; return true }
                return false
            }) else { return }
            // pigpio.py says that the permission may be missing if it could send something, and otherwise that nobody is there.
            _ = connection.read(Request.size, limit: 1000)
            lock.withLock { refused -= 1 }
            return
        }
        guard lock.withLock({
            if admitted < Self.connections { admitted += 1; return true }
            return false
        }) else { return log("There are \(Self.connections) connections already, and no more are possible.") }
        defer {
            lock.withLock { admitted -= 1 }
            daemon.forget(connection)
        }
        while let head = connection.read(Request.size) {
            var request = Request(head: head)
            guard !request.isForeign else {
                log("Closed a connection that does not speak pigpio's protocol.")
                return
            }
            if request.length > 0 {
                guard let extra = connection.read(Int(request.length)) else { return }
                request.extra = extra
            }
            daemon.answer(request, on: connection)
        }
    }
}

/// An address and a port, of IPv4 or IPv6
struct Address: Equatable {
    var storage: [UInt8]

    static func own(_ port: UInt16) -> [Address] {
        var four = sockaddr_in()
        (four.sin_len, four.sin_family, four.sin_port) = (UInt8(MemoryLayout<sockaddr_in>.size), sa_family_t(AF_INET), port.bigEndian)
        four.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var six = sockaddr_in6()
        (six.sin6_len, six.sin6_family, six.sin6_port, six.sin6_addr) = (UInt8(MemoryLayout<sockaddr_in6>.size), sa_family_t(AF_INET6), port.bigEndian, in6addr_loopback)
        return [withUnsafeBytes(of: four) { Address(storage: Array($0)) }, withUnsafeBytes(of: six) { Address(storage: Array($0)) }]
    }

    /// The address at one end of a connected socket
    init?(of socket: Int32, _ get: (Int32, UnsafeMutablePointer<sockaddr>?, UnsafeMutablePointer<socklen_t>?) -> Int32) {
        var storage = sockaddr_storage(), length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let result = withUnsafeMutablePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { get(socket, $0, &length) } }
        guard result == 0 else { return nil }
        self.storage = withUnsafeBytes(of: storage) { Array($0.prefix(Int(length))) }
    }

    init(storage: [UInt8]) { self.storage = storage }

    static func port(of socket: Int32) -> UInt16 { Address(of: socket, getsockname)?.port ?? 0 }

    var isIPv4: Bool { storage[1] == AF_INET }
    var port: UInt16 { UInt16(storage[2]) << 8 | UInt16(storage[3]) }
    /// 4 or 16 bytes
    var host: ArraySlice<UInt8> { isIPv4 ? storage[4..<8] : storage[8..<24] }

    private func with(_ call: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        storage.withUnsafeBytes { call($0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) }
    }

    /// Whether some program listens there
    var isAnswering: Bool {
        let one = socket(Int32(storage[1]), SOCK_STREAM, 0)
        defer { close(one) }
        return one >= 0 && with { connect(one, $0, $1) } == 0
    }

    /// -1 if it is optional and this Mac does not have the address
    fileprivate func listen(isOptional: Bool = false) throws -> Int32 {
        let one = socket(Int32(storage[1]), SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(one, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
        _ = fcntl(one, F_SETFD, FD_CLOEXEC)
        if one >= 0, with({ bind(one, $0, $1) }) == 0, Darwin.listen(one, SOMAXCONN) == 0 { return one }
        let error = errno
        if one >= 0 { close(one) }
        if isOptional, [EADDRNOTAVAIL, EAFNOSUPPORT].contains(error) { return -1 }
        throw Failure(message: "Port \(port) cannot be opened: \(String(cString: strerror(error))).")
    }
}
