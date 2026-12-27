// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import IOKit
@testable import PiKit
import StatusLightCalls
import Synchronization
import Testing

/// Stands in for the light's driver, as `StatusLightCalls.h` has it.
private final class PretendedLightDriver: StatusLightDriver {
    struct State {
        var isThere = true
        var follows: Bool? = false
        var errorAtOpen: kern_return_t?
        var error: kern_return_t?
        var open: Set<io_connect_t> = []
        var opened: io_connect_t = 0
        var faults: [String] = []
    }

    let state = Mutex(State())

    func look() -> (id: String, followsDisks: Bool?)? { state.withLock { $0.isThere ? ("77", $0.follows) : nil } }

    func open(_ connection: inout io_connect_t) -> kern_return_t {
        let (result, number) = state.withLock { state -> (kern_return_t, io_connect_t) in
            guard state.isThere else { return (kIOReturnNoDevice, 0) }
            if let error = state.errorAtOpen { return (error, 0) }
            state.opened += 1
            state.open.insert(state.opened)
            return (KERN_SUCCESS, state.opened)
        }
        connection = number
        return result
    }

    func call(_ connection: io_connect_t, _ selector: UInt32, _ value: UInt64) -> kern_return_t {
        state.withLock { state in
            if !state.open.contains(connection) { state.faults.append("a call on a closed connection") }
            if let error = state.error { return error }
            guard selector == 1 else { return kIOReturnUnsupported }
            guard value <= 1 else { return kIOReturnBadArgument }
            state.follows = value == 1
            return KERN_SUCCESS
        }
    }

    func close(_ connection: io_connect_t) {
        state.withLock { if $0.open.remove(connection) == nil { $0.faults.append("closed twice, or never open") } }
    }
}

struct StatusLightTests {
    private let driver = PretendedLightDriver()
    private var link: StatusLightLink { StatusLightLink(driver: driver) }

    @Test func theContract() {
        #expect(kStatusLightService == SystemBoard.statusLightDriver && kStatusLightFollowsDisks == "Follows Disks" && kStatusLightFollowDisks == 1)
    }

    @Test func switching() throws {
        #expect(try link.state() == DriverSwitch(isOn: false, driver: "77"))
        #expect(driver.state.withLock { $0.opened } == 0, "to look opens nothing")
        try link.set(followsDisks: true)
        #expect(try link.state().isOn)
        try link.set(followsDisks: false)
        #expect(try !link.state().isOn)
        #expect(driver.state.withLock { $0.faults.isEmpty && $0.open.isEmpty && $0.opened == 2 })
    }

    @Test func errors() {
        let gone = BoardError.driverMissing(SystemBoard.statusLightDriver)
        for (code, error) in [(kIOReturnNotPrivileged, BoardError.notPermitted), (kIOReturnUnsupported, .unsupported(nil)), (kIOReturnNotReady, gone),
                              (MACH_SEND_INVALID_DEST, gone), (kIOReturnBadArgument, .failed(kIOReturnBadArgument))] {
            driver.state.withLock { ($0.error, $0.errorAtOpen) = (code, nil) }
            #expect(throws: error) { try link.set(followsDisks: true) }
            driver.state.withLock { ($0.error, $0.errorAtOpen) = (nil, code) }
            #expect(throws: error) { try link.set(followsDisks: true) }
        }
        #expect(driver.state.withLock { $0.faults.isEmpty && $0.open.isEmpty })
        driver.state.withLock { $0.follows = nil }
        #expect(throws: BoardError.unsupported(nil)) { try link.state() }
        driver.state.withLock { $0.isThere = false }
        #expect(throws: gone) { try link.state() }
        #expect(throws: gone) { try link.set(followsDisks: true) }
    }

    /// The real way to IOKit, on a Mac without the driver.
    @Test(.disabled(if: isOnRaspberryPi)) func board() throws {
        #expect(throws: BoardError.notRaspberryPi) { try SystemBoard(model: "Mac16,1").statusLight() }
        #expect(throws: BoardError.notRaspberryPi) { try SystemBoard(model: "Mac16,1").setStatusLight(followsDisks: true) }
        #expect(throws: BoardError.driverMissing(SystemBoard.statusLightDriver)) { try SystemBoard(model: "RaspberryPi5,1", light: StatusLightLink()).statusLight() }
        let board = SystemBoard(model: "RaspberryPi5,1", light: link)
        try board.setStatusLight(followsDisks: true)
        #expect(try board.statusLight().isOn)
    }
}
