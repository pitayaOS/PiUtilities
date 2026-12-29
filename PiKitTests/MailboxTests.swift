// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Dispatch
import IOKit
import MailboxCalls
@testable import PiKit
import Synchronization
import Testing

/// Stands in for the driver, and notes whatever its contract forbids.
private final class PretendedDriver: MailboxDriver {
    struct State {
        var isThere = true
        /// What a driver that is there says at open.
        var errorAtOpen: kern_return_t?
        /// The driver's errors for the next calls, before it answers again.
        var errors: [kern_return_t] = []
        var refusal: String?
        /// Of `kMailboxReadWhole`, or `nil` for a driver that does not have it.
        var flags: UInt64?
        /// Of `kMailboxReadOpen`
        var knowsOpen = false, isRoot = false, openFlags: UInt64 = 0
        var board: [UInt64] = [0xd04171, 5000]
        var open: Set<io_connect_t> = []
        /// Connections of a driver that has ended.
        var dead: Set<io_connect_t> = []
        var running: [io_connect_t: Int] = [:]
        var opened: io_connect_t = 0
        var asked: [UInt64] = []
        var faults: [String] = []
    }

    let state = Mutex(State())
    let delay: useconds_t

    init(delay: useconds_t = 0) {
        self.delay = delay
    }

    func open(_ connection: inout io_connect_t) -> kern_return_t {
        if let error = state.withLock({ $0.errorAtOpen }) { return error }
        let number = state.withLock { state -> io_connect_t? in
            guard state.isThere else { return nil }
            state.opened += 1
            state.open.insert(state.opened)
            return state.opened
        }
        guard let number else { return kIOReturnNoDevice }
        connection = number
        return KERN_SUCCESS
    }

    func close(_ connection: io_connect_t) {
        state.withLock { state in
            if state.open.remove(connection) == nil { state.faults.append("closed twice") }
            if state.running[connection, default: 0] > 0 { state.faults.append("closed during a call") }
        }
    }

    func call(_ connection: io_connect_t, _ selector: UInt32, _ input: [UInt64], _ answer: inout MailboxAnswer) -> kern_return_t {
        state.withLock { state in
            if !state.open.contains(connection) { state.faults.append("a call on a closed connection") }
            state.running[connection, default: 0] += 1
        }
        if delay > 0 { usleep(delay) }
        return state.withLock { state in
            state.running[connection]! -= 1
            if state.dead.contains(connection) { return kern_return_t(0x1000_0003) }        // MACH_SEND_INVALID_DEST
            if selector == UInt32(kMailboxRead) { state.asked.append(input[0]) }
            if !state.errors.isEmpty { return state.errors.removeFirst() }
            switch Int(selector) {
            case kMailboxRead where input.count == 1 && answer.numbers.count == 2 && answer.bytes.count == kMailboxTextLimit:
                answer.numbers = [state.refusal == nil ? 0 : UInt64(UInt32(bitPattern: -1)), 12]
                answer.bytes = Array((state.refusal ?? "answer \(input[0])").utf8)
            case kMailboxReadWhole where input.count == 1 && answer.numbers.count == 3 && answer.bytes.count == kMailboxTextLimit:
                guard let flags = state.flags else { return kIOReturnUnsupported }       // a driver from before it
                answer.numbers = [state.refusal == nil ? 0 : UInt64(UInt32(bitPattern: -1)), 12, flags]
                answer.bytes = Array((state.refusal ?? (input[0] == UInt64(kMailboxBootloaderConfig) ? "[all]\nBOOT_ORDER=0xf416" : "2026/12/02 07:14:07\nversion 8f766213 (release)\ntimestamp 1796195647")).utf8)
            case kMailboxReadOpen where input.count == 1 && answer.numbers.count == 3 && answer.bytes.count == kMailboxTextLimit:
                guard state.knowsOpen else { return kIOReturnUnsupported }
                guard state.isRoot else { return kIOReturnNotPrivileged }
                guard [kMailboxBootloaderConfig, kMailboxBootloaderVersion].contains(Int(input[0])) else { return kIOReturnBadArgument }
                // With an error of the firmware's the flags are 0 all the same.
                answer.numbers = [state.refusal == nil ? 0 : UInt64(UInt32(bitPattern: -1)), 12, state.refusal == nil ? state.openFlags : 0]
                answer.bytes = Array((state.refusal ?? "# mine\nTFTP_IP=192.0.2.1\nBOOT_ORDER=0xf416").utf8)
            case kMailboxBoard where input.isEmpty && answer.numbers.count == 2 && answer.bytes.isEmpty:
                answer.numbers = state.board
            default:
                state.faults.append("a call against the contract")
                return kIOReturnBadArgument
            }
            return KERN_SUCCESS
        }
    }

    func end() {
        state.withLock { $0.dead.formUnion($0.open) }
    }
}

struct MailboxTests {
    /// In the contract's order, whose numbers begin at 0.
    private static let requests: [FirmwareRequest] = [.temperature, .throttling]
        + [ClockDomain.arm, .core, .h264, .isp, .v3d, .uart, .pwm, .emmc, .pixel, .vec, .hdmi, .dpi].map(FirmwareRequest.clock)
        + [VoltageRail.core, .memoryController, .memoryIO, .memoryPhysical].map(FirmwareRequest.voltage)
        + [.powerChannels, .version, .usbMaxCurrent, .bootloaderSettings, .bootloaderVersion]

    /// The bootloader's settings may be the base for a change only if the driver says nothing against it.
    @Test func bootloaderSettings() throws {
        let driver = PretendedDriver(), board = SystemBoard(model: "RaspberryPi5,1", mailbox: Mailbox(driver: driver))
        #expect(throws: BoardError.unsupported(nil)) { try board.bootloader() }
        for (flags, isWhole, isCut) in [(0, true, false), (1, false, true), (2, false, false), (3, false, true), (4, false, false)] as [(UInt64, Bool, Bool)] {
            driver.state.withLock { $0.flags = flags }
            let reading = try board.bootloader()
            #expect(reading.isWhole == isWhole && reading.settings.isCut == isCut && reading.settings.text == "[all]\nBOOT_ORDER=0xf416" && reading.date == "2026-12-02")
            #expect(reading.version.flatMap(BootloaderVersion.init(answer:)) == BootloaderVersion(buildTime: 1_796_195_647, hash: "8f766213"))
        }
        driver.state.withLock { $0.refusal = "error=1" }
        #expect(throws: BoardError.unsupported("error=1")) { try board.bootloader() }
        let faults = driver.state.withLock { $0.faults }
        #expect(faults.isEmpty)
    }

    /// What is hidden from everybody else, for root alone, and what an older driver makes of it.
    @Test func openSettings() throws {
        let driver = PretendedDriver(), board = SystemBoard(model: "RaspberryPi5,1", mailbox: Mailbox(driver: driver))
        driver.state.withLock { $0.flags = 2 }
        let old = try board.openBootloaderSettings()
        let shown = try board.bootloader()
        #expect(!old.isWhole && old == shown && !old.canBeChanged, "a driver without the call")

        driver.state.withLock { $0.knowsOpen = true }
        #expect(throws: BoardError.notPermitted) { try board.openBootloaderSettings() }
        let filtered = try board.bootloader()
        #expect(filtered.canBeChanged && !filtered.isWhole, "root could")
        driver.state.withLock { $0.flags = 3 }
        let cut = try board.bootloader()
        #expect(!cut.canBeChanged, "cut for root as well")

        driver.state.withLock { ($0.isRoot, $0.flags) = (true, 2) }
        let open = try board.openBootloaderSettings()
        #expect(open.isWhole && open.settings.text == "# mine\nTFTP_IP=192.0.2.1\nBOOT_ORDER=0xf416")
        let byRoot = try board.bootloader()
        #expect(byRoot.canBeChanged && !byRoot.isWhole)
        driver.state.withLock { $0.openFlags = 1 }
        let long = try board.openBootloaderSettings()
        #expect(!long.isWhole)
        // The flags are 0, and still it is not the settings.
        driver.state.withLock { ($0.refusal, $0.openFlags) = ("error=1 error_msg=\"Command not registered\"", 0) }
        #expect(throws: BoardError.self) { try board.openBootloaderSettings() }
        let faults = driver.state.withLock { $0.faults }
        #expect(faults.isEmpty)
    }

    @Test func numbersOfTheRequests() {
        #expect(Self.requests.map(\.number) == Array(0..<kMailboxConfigArmFreq))
        #expect(kMailboxService == SystemBoard.mailboxDriver && kMailboxServiceBefore == SystemBoard.formerNames[SystemBoard.mailboxDriver])
    }

    @Test func answers() throws {
        let driver = PretendedDriver()
        do {
            let mailbox = Mailbox(driver: driver)
            for (number, request) in Self.requests.enumerated() {
                #expect(try mailbox.answer(to: request) == "answer \(number)")
            }
            #expect(try mailbox.board() == (0xd04171, 5000))
        }
        driver.state.withLock { #expect($0.opened == 1 && $0.open.isEmpty && $0.faults.isEmpty) }
    }

    @Test func refusal() {
        let driver = PretendedDriver()
        driver.state.withLock { $0.refusal = "error=1 error_msg=\"Command not registered\"" }
        #expect(throws: BoardError.unsupported("error=1 error_msg=\"Command not registered\"")) { try Mailbox(driver: driver).answer(to: .version) }
    }

    @Test(arguments: [
        (kIOReturnTimeout, BoardError.timeout), (kIOReturnUnsupported, .unsupported(nil)), (kIOReturnBadArgument, .driverMissing("BroadcomBCM2712Mailbox")),
        (kIOReturnNoSpace, .failed(kIOReturnNoSpace)),
    ])
    func errors(code: kern_return_t, error: BoardError) throws {
        let driver = PretendedDriver()
        let mailbox = Mailbox(driver: driver)
        driver.state.withLock { $0.errors = [code] }
        #expect(throws: error) { try mailbox.answer(to: .temperature) }
        // Asked once, and the connection is still good.
        #expect(try mailbox.answer(to: .temperature) == "answer 0")
        driver.state.withLock { #expect($0.asked.count == 2 && $0.opened == 1) }
    }

    @Test func aNewDriver() throws {
        let driver = PretendedDriver()
        let mailbox = Mailbox(driver: driver)
        _ = try mailbox.board()
        driver.end()
        #expect(try mailbox.answer(to: .throttling) == "answer 1")
        driver.state.withLock { $0.errors = [kIOReturnNotReady] }
        #expect(try mailbox.answer(to: .throttling) == "answer 1")
        driver.state.withLock { #expect($0.opened == 3 && $0.open == [3] && $0.faults.isEmpty) }

        // Gone for good, and back later.
        driver.end()
        driver.state.withLock { $0.isThere = false }
        #expect(throws: BoardError.driverMissing(SystemBoard.mailboxDriver)) { try mailbox.answer(to: .throttling) }
        driver.state.withLock { #expect($0.open.isEmpty); $0.isThere = true }
        #expect(try mailbox.answer(to: .throttling) == "answer 1")
    }

    /// Found, but just ending; and one that macOS does not let us open, as in the App Sandbox.
    @Test(arguments: [
        (kIOReturnUnsupported, BoardError.driverMissing("BroadcomBCM2712Mailbox")), (kIOReturnNotReady, .driverMissing("BroadcomBCM2712Mailbox")),
        (kIOReturnNotPermitted, .failed(kIOReturnNotPermitted)),
    ])
    func noConnection(code: kern_return_t, error: BoardError) throws {
        let driver = PretendedDriver()
        let mailbox = Mailbox(driver: driver)
        driver.state.withLock { $0.errorAtOpen = code }
        #expect(throws: error) { try mailbox.answer(to: .temperature) }
        driver.state.withLock { $0.errorAtOpen = nil }
        #expect(try mailbox.answer(to: .temperature) == "answer 0")
    }

    /// One that always ends is asked twice and not for ever.
    @Test func endsAgainAndAgain() {
        let driver = PretendedDriver()
        driver.state.withLock { $0.errors = Array(repeating: kIOReturnNotReady, count: 10) }
        #expect(throws: BoardError.driverMissing(SystemBoard.mailboxDriver)) { try Mailbox(driver: driver).answer(to: .throttling) }
        driver.state.withLock { #expect($0.asked.count == 2) }
    }

    /// Many threads on one connection, while the driver ends again and again: nobody closes under another's call.
    @Test func manyThreads() {
        let driver = PretendedDriver(delay: 200)
        do {
            let mailbox = Mailbox(driver: driver)
            DispatchQueue.concurrentPerform(iterations: 16) { thread in
                for round in 0..<100 {
                    if thread == 0, round % 5 == 0 { driver.end() }
                    let number = (thread + round) % Self.requests.count
                    if let answer = try? mailbox.answer(to: Self.requests[number]), answer != "answer \(number)" {
                        driver.state.withLock { $0.faults.append("another's answer") }
                    }
                }
            }
        }
        driver.state.withLock { #expect($0.faults.isEmpty && $0.open.isEmpty && $0.opened > 1) }
    }

    @Test func board() throws {
        let driver = PretendedDriver()
        let board = Board(source: SystemBoard(model: "RaspberryPi5,1", mailbox: Mailbox(driver: driver)))
        let identity = board.completed(try board.identity())
        #expect(identity.name == "Raspberry Pi 5 Model B" && identity.memoryGigabytes == 8 && identity.supplyCurrent == 5000)
        // 0 is "not known", and takes nothing away.
        driver.state.withLock { $0.board = [0, 0] }
        #expect(board.completed(identity) == identity)
        #expect(board.completed(try board.identity()).supplyCurrent == nil)
    }

    /// The fan's driver measures at the same sensor, and stands in for the firmware with this one value.
    @Test func temperatureWithoutTheFirmware() throws {
        let driver = PretendedDriver()
        let source = SystemBoard(model: "RaspberryPi5,1", mailbox: Mailbox(driver: driver), fanProperties: {
            ["FanRPM": 2794, "FanLevel": 64, "FanFault": "none", "Temperature": 41_250]
        })
        #expect(try source.response(to: .temperature) == "answer 0")
        driver.state.withLock { $0.errors = [kIOReturnTimeout, kIOReturnTimeout] }
        #expect(try source.response(to: .temperature) == "temp=41.2'C")
        #expect(throws: BoardError.timeout) { try source.response(to: .throttling) }
    }

    /// After a question without an answer the rest of the reading asks nothing: each could take seconds.
    @Test func silence() {
        let driver = PretendedDriver()
        driver.state.withLock { $0.errors = [KERN_SUCCESS, kIOReturnTimeout] }
        let reading = Board(source: SystemBoard(model: "RaspberryPi5,1", mailbox: Mailbox(driver: driver))).reading(.full)
        #expect(reading.firmwareError == .timeout && reading.isFull && reading.throttling == nil)
        driver.state.withLock { #expect($0.asked == [0, 1]) }
    }
}
