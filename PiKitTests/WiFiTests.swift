// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import IOKit
@testable import PiKit
import Synchronization
import Testing

/// Stands in for the Wi-Fi driver.
private final class PretendedWiFiDriver: WiFiDriver {
    struct State {
        var isThere = true
        var properties: [String: any Sendable] = ["RestartAfter2GHz": false, "RestartsAfter2GHz": 0, "RestartsNotBack": 0, "MayBeSlowAfter2GHz": false, "Band": 5]
        var error: kern_return_t?
        var calls = 0
        var restarts = 0
    }

    let state = Mutex(State())

    func look() -> (id: String, properties: [String: Any])? { state.withLock { $0.isThere ? ("88", $0.properties as [String: Any]) : nil } }

    func set(_ key: String, to value: Bool) -> kern_return_t {
        state.withLock { state in
            state.calls += 1
            guard state.isThere else { return kIOReturnNoDevice }
            if let error = state.error { return error }
            if key == "RestartNow", value { state.restarts += 1; return KERN_SUCCESS }
            guard key == "RestartAfter2GHz" else { return kIOReturnBadArgument }
            state.properties[key] = value
            return KERN_SUCCESS
        }
    }
}

struct WiFiTests {
    private let driver = PretendedWiFiDriver()
    private var link: WiFiLink { WiFiLink(driver: driver) }

    @Test func switching() throws {
        #expect(try link.reading().automatic == DriverSwitch(isOn: false, driver: "88", count: 0, failures: 0))
        try link.setAutomatic(true)
        driver.state.withLock { ($0.properties["RestartsAfter2GHz"], $0.properties["RestartsNotBack"]) = (4, 1) }
        #expect(try link.reading().automatic == DriverSwitch(isOn: true, driver: "88", count: 4, failures: 1))
        try link.setAutomatic(false)
        #expect(try link.reading().automatic == DriverSwitch(isOn: false, driver: "88", count: 4, failures: 1))
        driver.state.withLock { ($0.properties["RestartsAfter2GHz"], $0.properties["RestartsNotBack"]) = (nil, nil) }
        #expect(try link.reading().automatic == DriverSwitch(isOn: false, driver: "88"))
    }

    @Test func whatItSays() throws {
        #expect(try link.reading().band == .ghz5 && !link.reading().mayBeSlow)
        for (number, band) in [(0, WiFiReading.Band.none), (2, .ghz2), (5, .ghz5), (6, nil), (nil, nil)] as [(Int?, WiFiReading.Band?)] {
            driver.state.withLock { ($0.properties["Band"], $0.properties["MayBeSlowAfter2GHz"]) = (number, true) }
            #expect(try link.reading().band == band && link.reading().mayBeSlow)
        }
    }

    @Test func restarting() throws {
        #expect(try link.restart() == .accepted && driver.state.withLock { $0.restarts } == 1)
        for (code, answer) in [(kIOReturnNotReady, WiFiRestartAnswer.notReady), (kIOReturnBusy, .tooSoon)] {
            driver.state.withLock { $0.error = code }
            #expect(try link.restart() == answer)
        }
        for (code, error) in [(kIOReturnNotPrivileged, BoardError.notPermitted), (kIOReturnNoDevice, .driverMissing(SystemBoard.wifiDriver)), (kIOReturnBadArgument, .failed(kIOReturnBadArgument))] {
            driver.state.withLock { $0.error = code }
            #expect(throws: error) { try link.restart() }
        }
        let calls = driver.state.withLock { $0.properties["RestartAfter2GHz"] = nil; return $0.calls }
        #expect(throws: BoardError.unsupported(nil)) { try link.restart() }
        #expect(driver.state.withLock { $0.calls == calls && $0.restarts == 1 }, "an older driver is not asked")
    }

    @Test func errors() {
        let gone = BoardError.driverMissing(SystemBoard.wifiDriver)
        for (code, error) in [(kIOReturnNotPrivileged, BoardError.notPermitted), (kIOReturnNotPermitted, .notPermitted), (kIOReturnUnsupported, .unsupported(nil)), (kIOReturnNoDevice, gone),
                              (kIOReturnNotReady, gone), (kIOReturnBadArgument, .failed(kIOReturnBadArgument))] {
            driver.state.withLock { $0.error = code }
            #expect(throws: error) { try link.setAutomatic(true) }
        }
        #expect(driver.state.withLock { $0.properties["RestartAfter2GHz"] as? Bool } == false)
        // An older driver is not asked at all, nor one whose property is something else.
        for value in [nil, "yes"] as [(any Sendable)?] {
            let calls = driver.state.withLock { ($0.error, $0.properties["RestartAfter2GHz"]) = (nil, value); return $0.calls }
            #expect(throws: BoardError.unsupported(nil)) { try link.reading() }
            #expect(throws: BoardError.unsupported(nil)) { try link.setAutomatic(true) }
            #expect(driver.state.withLock { $0.calls } == calls)
        }
        driver.state.withLock { $0.isThere = false }
        #expect(throws: gone) { try link.reading() }
        #expect(throws: gone) { try link.setAutomatic(true) }
    }

    /// The real way to IOKit, with the name of a driver that no computer has.
    @Test func board() throws {
        let nobody = SystemWiFiDriver(className: "NoSuchDriver")
        #expect(throws: BoardError.notRaspberryPi) { try SystemBoard(model: "Mac16,1").wifi() }
        #expect(throws: BoardError.notRaspberryPi) { try SystemBoard(model: "Mac16,1").setWiFiRestart(true) }
        #expect(throws: BoardError.driverMissing(SystemBoard.wifiDriver)) { try SystemBoard(model: "RaspberryPi5,1", wifi: WiFiLink(driver: nobody)).wifi() }
        #expect(nobody.set("RestartAfter2GHz", to: true) == kIOReturnNoDevice)
        let board = SystemBoard(model: "RaspberryPi5,1", wifi: link)
        #expect(throws: BoardError.notRaspberryPi) { try SystemBoard(model: "Mac16,1").restartWiFi() }
        #expect(try board.restartWiFi() == .accepted)
        try board.setWiFiRestart(true)
        #expect(try board.wifi().automatic.isOn)
    }
}
