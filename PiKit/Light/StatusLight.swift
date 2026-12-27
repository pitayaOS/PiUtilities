// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import IOKit
internal import StatusLightCalls

/// Lets the board's green light flash while a disk is busy. Off, it does what it did before its driver came. The red one, for the power, is never touched.
///
/// `StatusLightCalls.h` is the driver's contract, a copy of its file.
///
/// The setting is the driver's, so the connection is closed at once.
struct StatusLightLink: Sendable {
    var driver: any StatusLightDriver = SystemStatusLightDriver()

    func state() throws(BoardError) -> DriverSwitch {
        guard let found = driver.look() else {
            throw .driverMissing(SystemBoard.statusLightDriver)
        }
        guard let followsDisks = found.followsDisks else {
            throw .unsupported(nil)
        }
        return DriverSwitch(isOn: followsDisks, driver: found.id)
    }

    func set(followsDisks: Bool) throws(BoardError) {
        var connection: io_connect_t = 0
        try check(driver.open(&connection))
        defer { driver.close(connection) }
        try check(driver.call(connection, UInt32(kStatusLightFollowDisks), followsDisks ? 1 : 0))
    }

    private func check(_ result: kern_return_t) throws(BoardError) {
        switch result {
        case KERN_SUCCESS: return
        case kIOReturnNotPrivileged: throw .notPermitted
        case kIOReturnUnsupported: throw .unsupported(nil)
        case kIOReturnNoDevice: throw .driverMissing(SystemBoard.statusLightDriver)
        case let result: throw isEndOfDriver(result) ? .driverMissing(SystemBoard.statusLightDriver) : .failed(result)
        }
    }
}

/// IOKit's part of it. In the tests something else stands in for the driver.
protocol StatusLightDriver: Sendable {
    /// `nil` if there is no driver. Without its property, `followsDisks` is `nil`.
    func look() -> (id: String, followsDisks: Bool?)?
    /// `kIOReturnNoDevice` if there is no driver.
    func open(_ connection: inout io_connect_t) -> kern_return_t
    func call(_ connection: io_connect_t, _ selector: UInt32, _ value: UInt64) -> kern_return_t
    func close(_ connection: io_connect_t)
}

struct SystemStatusLightDriver: StatusLightDriver {
    func look() -> (id: String, followsDisks: Bool?)? {
        let service = SystemBoard.service(named: [SystemBoard.statusLightDriver])
        guard service != IO_OBJECT_NULL else {
            return nil
        }
        defer { IOObjectRelease(service) }
        return DriverSwitch.identifier(of: service).map { ($0, SystemBoard.properties([kStatusLightFollowsDisks], of: service)[kStatusLightFollowsDisks] as? Bool) }
    }

    func open(_ connection: inout io_connect_t) -> kern_return_t {
        let service = SystemBoard.service(named: [SystemBoard.statusLightDriver])
        guard service != IO_OBJECT_NULL else {
            return kIOReturnNoDevice
        }
        defer { IOObjectRelease(service) }
        return IOServiceOpen(service, mach_task_self_, 0, &connection)
    }

    func call(_ connection: io_connect_t, _ selector: UInt32, _ value: UInt64) -> kern_return_t {
        var value = value
        return IOConnectCallScalarMethod(connection, selector, &value, 1, nil, nil)
    }

    func close(_ connection: io_connect_t) {
        IOServiceClose(connection)
    }
}
