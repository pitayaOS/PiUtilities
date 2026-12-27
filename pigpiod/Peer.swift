// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Finds out who is at the other end of a connection within this Mac. TCP does not tell, so it looks which program has the other end. macOS shows an ordinary user only their own
/// programs: whoever is not found is somebody else.
struct Peer: Sendable {
    /// The users whose programs may come in
    var users: @Sendable () -> Set<uid_t>

    /// The driver gives pins to who is logged in at the screen, and to root. The server must not pass that on to others.
    static let usual = Peer {
        guard geteuid() == 0 else { return [geteuid()] }
        var users: Set<uid_t> = [0], console = stat()
        if stat("/dev/console", &console) == 0 { users.insert(console.st_uid) }
        // Who may use sudo has root's rights already, also on a Pi without a screen.
        if let name = ProcessInfo.processInfo.environment["SUDO_UID"], let user = uid_t(name) { users.insert(user) }
        return users
    }

    func isAdmitted(_ socket: Int32) -> Bool {
        guard let here = Address(of: socket, getsockname), let there = Address(of: socket, getpeername) else { return false }
        return users().contains { user in
            Self.list(Int32.self) { proc_listpids(UInt32(PROC_UID_ONLY), user, $0, $1) }.contains { $0 > 0 && Self.has($0, from: there, to: here) }
        }
    }

    private static func has(_ process: pid_t, from: Address, to: Address) -> Bool {
        list(proc_fdinfo.self) { proc_pidinfo(process, PROC_PIDLISTFDS, 0, $0, $1) }.contains { file in
            guard file.proc_fdtype == PROX_FDTYPE_SOCKET else { return false }
            var socket = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(process, file.proc_fd, PROC_PIDFDSOCKETINFO, &socket, size) == size, socket.psi.soi_kind == SOCKINFO_TCP else { return false }
            // The ports alone would not do: the same number may belong to somebody else on the other address.
            let ends = socket.psi.soi_proto.pri_tcp.tcpsi_ini
            return Self.is(from, withUnsafeBytes(of: ends.insi_laddr, Array.init), ends.insi_lport, ends.insi_vflag)
                && Self.is(to, withUnsafeBytes(of: ends.insi_faddr, Array.init), ends.insi_fport, ends.insi_vflag)
        }
    }

    /// The host has 16 bytes, and an address of IPv4 is the last four of them.
    static func `is`(_ address: Address, _ host: [UInt8], _ port: Int32, _ family: UInt8) -> Bool {
        UInt16(truncatingIfNeeded: port).byteSwapped == address.port && Int32(family) & (address.isIPv4 ? INI_IPV4 : INI_IPV6) != 0 && host.suffix(address.host.count) == address.host
    }

    /// Lists of libproc: the size is asked for first, and more may have come since.
    private static func list<Element>(_: Element.Type, _ get: (UnsafeMutableRawPointer?, Int32) -> Int32) -> [Element] {
        let size = MemoryLayout<Element>.stride, needed = Int(get(nil, 0))
        guard needed > 0 else { return [] }
        return [Element](unsafeUninitializedCapacity: needed / size + 32) { buffer, count in
            count = max(0, Int(get(buffer.baseAddress, Int32(buffer.count * size)))) / size
        }
    }
}
