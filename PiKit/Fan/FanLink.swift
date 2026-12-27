// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

internal import FanCalls
import IOKit
import Synchronization

/// Sets a fan curve through the fan's driver. `FanCalls.h` is the driver's contract, a copy of its file.
///
/// The curve belongs to the connection, so there is one, and it stays open until the app ends or the driver does.
final class FanLink: Sendable {
    /// Closed when no call runs on it any more.
    private final class Connection: Sendable {
        let number: io_connect_t
        private let driver: any FanDriver

        init(_ number: io_connect_t, to driver: any FanDriver) {
            self.number = number
            self.driver = driver
        }

        deinit { driver.close(number) }
    }

    private let driver: any FanDriver
    private let connection = Mutex<Connection?>(nil)

    init(driver: any FanDriver = SystemFanDriver()) {
        self.driver = driver
    }

    func state() throws(BoardError) -> FanControlState {
        let bytes = try call(UInt32(kFanLook), [], room: MemoryLayout<FanLook>.size)
        guard bytes.count == MemoryLayout<FanLook>.size, let state = FanControlState(bytes.withUnsafeBytes { $0.loadUnaligned(as: FanLook.self) }) else {
            throw .unsupported(nil)
        }
        return state
    }

    /// `nil` ends this app's curve.
    func set(_ curve: FanCurve?) throws(BoardError) {
        if let curve {
            _ = try call(UInt32(kFanSet), withUnsafeBytes(of: curve.forDriver) { Array($0) }, room: 0)
        } else {
            _ = try call(UInt32(kFanReset), [], room: 0)
        }
    }

    private func call(_ selector: UInt32, _ input: [UInt8], room: Int) throws(BoardError) -> [UInt8] {
        var isSecondTry = false
        while true {
            let connection = try currentConnection()
            var output = [UInt8](repeating: 0, count: room)
            let result = withExtendedLifetime(connection) { driver.call(connection.number, selector, input, &output) }
            switch result {
            case KERN_SUCCESS:
                return output
            case kIOReturnNotPrivileged:
                throw .notPermitted
            case kIOReturnUnsupported:
                throw .unsupported(nil)
            case let result where isEndOfDriver(result):
                self.connection.withLock { current in
                    if current === connection {
                        current = nil
                    }
                }
                // Perhaps there is a new one already. Every call can be made twice.
                guard !isSecondTry else {
                    throw .driverMissing(SystemBoard.fanDriver)
                }
                isSecondTry = true
            default:
                throw .failed(result)
            }
        }
    }

    private func currentConnection() throws(BoardError) -> Connection {
        let result = connection.withLock { current -> Result<Connection, BoardError> in
            if let current {
                return .success(current)
            }
            var number: io_connect_t = 0
            switch driver.open(&number) {
            case KERN_SUCCESS:
                let new = Connection(number, to: driver)
                current = new
                return .success(new)
            case kIOReturnNotPrivileged:
                return .failure(.notPermitted)
            case kIOReturnUnsupported:
                return .failure(.unsupported(nil))          // a driver from before the calls
            case let result:
                return .failure(result == kIOReturnNoDevice || isEndOfDriver(result) ? .driverMissing(SystemBoard.fanDriver) : .failed(result))
            }
        }
        return try result.get()
    }
}

/// `kIOReturnNotReady`, or one of Mach's errors for messages: whom they were for is gone.
func isEndOfDriver(_ result: kern_return_t) -> Bool {
    result == kIOReturnNotReady || 0x1000_0000...0x1000_ffff ~= result || result == MIG_SERVER_DIED
}

/// IOKit's part of it. In the tests something else stands in for the driver.
protocol FanDriver: Sendable {
    /// `kIOReturnNoDevice` if there is no driver.
    func open(_ connection: inout io_connect_t) -> kern_return_t
    /// The output comes with the room that there is for it, and is as long as the driver says afterwards.
    func call(_ connection: io_connect_t, _ selector: UInt32, _ input: [UInt8], _ output: inout [UInt8]) -> kern_return_t
    func close(_ connection: io_connect_t)
}

struct SystemFanDriver: FanDriver {
    func open(_ connection: inout io_connect_t) -> kern_return_t {
        let service = SystemBoard.service(named: SystemBoard.fanDriverNames)
        guard service != IO_OBJECT_NULL else {
            return kIOReturnNoDevice
        }
        defer { IOObjectRelease(service) }
        return IOServiceOpen(service, mach_task_self_, 0, &connection)
    }

    func call(_ connection: io_connect_t, _ selector: UInt32, _ input: [UInt8], _ output: inout [UInt8]) -> kern_return_t {
        guard !output.isEmpty else {
            return input.isEmpty ? IOConnectCallScalarMethod(connection, selector, nil, 0, nil, nil) : IOConnectCallStructMethod(connection, selector, input, input.count, nil, nil)
        }
        var size = output.count
        let result = IOConnectCallStructMethod(connection, selector, nil, 0, &output, &size)
        if result == KERN_SUCCESS {
            output.removeLast(output.count - min(size, output.count))
        }
        return result
    }

    func close(_ connection: io_connect_t) {
        IOServiceClose(connection)
    }
}
