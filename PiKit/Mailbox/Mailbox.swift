// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import IOKit
internal import MailboxCalls
import Synchronization

/// Asks the firmware through the driver BroadcomBCM2712Mailbox. `MailboxCalls.h` is the driver's contract, a copy of its file.
///
/// Every call may wait for some seconds. Any number of threads may ask at the same time.
final class Mailbox: Sendable {
    /// Closed when nobody uses it any more: closing waits for the calls that still run on it, and must not hit a number that somebody still uses.
    private final class Connection: Sendable {
        let number: io_connect_t
        private let driver: any MailboxDriver

        init(_ number: io_connect_t, to driver: any MailboxDriver) {
            self.number = number
            self.driver = driver
        }

        deinit { driver.close(number) }
    }

    private let driver: any MailboxDriver
    private let connection = Mutex<Connection?>(nil)

    init(driver: any MailboxDriver = SystemMailboxDriver()) {
        self.driver = driver
    }

    /// The firmware's words.
    func answer(to request: FirmwareRequest) throws(BoardError) -> String {
        let answer = try call(UInt32(kMailboxRead), [UInt64(request.number)], numbers: 2, bytes: Int(kMailboxTextLimit))
        let text = String(decoding: answer.bytes, as: UTF8.self)
        guard Int32(truncatingIfNeeded: answer.numbers[0]) == 0 else {
            throw .unsupported(text)
        }
        return text
    }

    /// The firmware's words, and whether they are all of them. A driver from before this gives `unsupported`.
    func wholeAnswer(to request: FirmwareRequest) throws(BoardError) -> (text: String, isCut: Bool, isOpen: Bool) {
        try whole(kMailboxReadWhole, request)
    }

    /// The bootloader's settings or version with nothing hidden, for root alone. **It can hold somebody's addresses: never into a log, a report or the message of an error.**
    func openAnswer(to request: FirmwareRequest) throws(BoardError) -> (text: String, isCut: Bool, isOpen: Bool) {
        try whole(kMailboxReadOpen, request)
    }

    /// Whether the driver has the call for root. Nothing is asked of the firmware for it.
    func hasOpenAnswers() -> Bool {
        do throws(BoardError) {
            _ = try call(UInt32(kMailboxReadOpen), [UInt64(kMailboxTemperature)], numbers: 3, bytes: Int(kMailboxTextLimit))
        } catch .unsupported {
            return false
        } catch {}
        return true
    }

    private func whole(_ selector: Int, _ request: FirmwareRequest) throws(BoardError) -> (text: String, isCut: Bool, isOpen: Bool) {
        let answer = try call(UInt32(selector), [UInt64(request.number)], numbers: 3, bytes: Int(kMailboxTextLimit))
        let text = String(decoding: answer.bytes, as: UTF8.self)
        guard Int32(truncatingIfNeeded: answer.numbers[0]) == 0 else {
            throw .unsupported(text)
        }
        // Other flags may come, so only 0 is whole and open.
        return (text, answer.numbers[2] & UInt64(kMailboxPerhapsCut) != 0, answer.numbers[2] == 0)
    }

    /// The revision code, and what the supply can give in milliamperes. 0 is "not known".
    func board() throws(BoardError) -> (revision: UInt32, supplyCurrent: Int) {
        let numbers = try call(UInt32(kMailboxBoard), [], numbers: 2, bytes: 0).numbers
        return (UInt32(truncatingIfNeeded: numbers[0]), Int(truncatingIfNeeded: numbers[1]))
    }

    private func call(_ selector: UInt32, _ input: [UInt64], numbers: Int, bytes: Int) throws(BoardError) -> MailboxAnswer {
        var isSecondTry = false
        while true {
            let connection = try currentConnection()
            var answer = MailboxAnswer(numbers: Array(repeating: 0, count: numbers), bytes: Array(repeating: 0, count: bytes))
            let result = withExtendedLifetime(connection) { driver.call(connection.number, selector, input, &answer) }
            switch result {
            case KERN_SUCCESS where answer.numbers.count == numbers:
                return answer
            case kIOReturnTimeout:
                throw .timeout
            case kIOReturnUnsupported:
                throw .unsupported(nil)
            case kIOReturnNotPrivileged:
                throw .notPermitted
            case kIOReturnBadArgument:
                // Right by the contract, so the driver is from before it.
                throw .driverMissing(SystemBoard.mailboxDriver)
            case let result where isEndOfDriver(result):
                self.connection.withLock { current in
                    if current === connection {
                        current = nil
                    }
                }
                // Perhaps there is a new one already. To ask twice does no harm: every request only reads.
                guard !isSecondTry else {
                    throw .driverMissing(SystemBoard.mailboxDriver)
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
            let result = driver.open(&number)
            guard result == KERN_SUCCESS else {
                // Unsupported: a driver that is just ending.
                return .failure(result == kIOReturnNoDevice || result == kIOReturnUnsupported || isEndOfDriver(result) ? .driverMissing(SystemBoard.mailboxDriver) : .failed(result))
            }
            let new = Connection(number, to: driver)
            current = new
            return .success(new)
        }
        return try result.get()
    }
}

struct MailboxAnswer: Equatable {
    var numbers: [UInt64]
    var bytes: [UInt8]
}

/// IOKit's part of it. In the tests something else stands in for the driver.
protocol MailboxDriver: Sendable {
    /// `kIOReturnNoDevice` if there is no driver.
    func open(_ connection: inout io_connect_t) -> kern_return_t
    /// The answer comes with the room that there is for it, and is as long as the driver says afterwards.
    func call(_ connection: io_connect_t, _ selector: UInt32, _ input: [UInt64], _ answer: inout MailboxAnswer) -> kern_return_t
    func close(_ connection: io_connect_t)
}

struct SystemMailboxDriver: MailboxDriver {
    func open(_ connection: inout io_connect_t) -> kern_return_t {
        let service = SystemBoard.service(of: SystemBoard.mailboxDriver)
        guard service != IO_OBJECT_NULL else {
            return kIOReturnNoDevice
        }
        defer { IOObjectRelease(service) }
        return IOServiceOpen(service, mach_task_self_, 0, &connection)
    }

    func call(_ connection: io_connect_t, _ selector: UInt32, _ input: [UInt64], _ answer: inout MailboxAnswer) -> kern_return_t {
        var numberCount = UInt32(answer.numbers.count)
        var size = answer.bytes.count
        // Without room for text the driver must not see any, not even one of no length.
        let result = size == 0
            ? IOConnectCallScalarMethod(connection, selector, input, UInt32(input.count), &answer.numbers, &numberCount)
            : IOConnectCallMethod(connection, selector, input, UInt32(input.count), nil, 0, &answer.numbers, &numberCount, &answer.bytes, &size)
        if result == KERN_SUCCESS {
            answer.numbers.removeLast(answer.numbers.count - min(Int(numberCount), answer.numbers.count))
            answer.bytes.removeLast(answer.bytes.count - min(size, answer.bytes.count))
        }
        return result
    }

    func close(_ connection: io_connect_t) {
        IOServiceClose(connection)
    }
}

extension FirmwareRequest {
    /// The driver's number for it.
    var number: Int {
        switch self {
        case .temperature: kMailboxTemperature
        case .throttling: kMailboxThrottled
        case .clock(let domain):
            switch domain {
            case .arm: kMailboxClockArm
            case .core: kMailboxClockCore
            case .h264: kMailboxClockH264
            case .isp: kMailboxClockIsp
            case .v3d: kMailboxClockV3d
            case .uart: kMailboxClockUart
            case .pwm: kMailboxClockPwm
            case .emmc: kMailboxClockEmmc
            case .pixel: kMailboxClockPixel
            case .vec: kMailboxClockVec
            case .hdmi: kMailboxClockHdmi
            case .dpi: kMailboxClockDpi
            }
        case .voltage(let rail):
            switch rail {
            case .core: kMailboxVoltsCore
            case .memoryController: kMailboxVoltsSdramC
            case .memoryIO: kMailboxVoltsSdramI
            case .memoryPhysical: kMailboxVoltsSdramP
            }
        case .powerChannels: kMailboxPowerChip
        case .version: kMailboxFirmwareVersion
        case .usbMaxCurrent: kMailboxUsbMaxCurrent
        case .bootloaderSettings: kMailboxBootloaderConfig
        case .bootloaderVersion: kMailboxBootloaderVersion
        }
    }
}
