// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import IOKit

/// What the Wi-Fi driver says about one fault: once the chip was on 2.4 GHz with Bluetooth on, its firmware may be slow on 5 GHz until the chip is restarted.
public struct WiFiReading: Hashable, Sendable {
    public enum Band: Int, Sendable {
        /// No network.
        case none = 0
        case ghz2 = 2
        case ghz5 = 5
    }

    /// Whether the driver restarts the chip by itself when it may be slow. Its count is of all these restarts, those that somebody asked for too, and its failures are those after
    /// which macOS was not back on the same network within a minute. Two of its own in a row, and the driver switches this off.
    public var automatic: DriverSwitch
    /// The conditions of the fault were met since the chip started, and there is a network on 5 GHz. Nobody has measured a speed.
    public var mayBeSlow: Bool
    /// `nil` if the driver does not say it.
    public var band: Band?

    public init(automatic: DriverSwitch, mayBeSlow: Bool = false, band: Band? = nil) {
        self.automatic = automatic
        self.mayBeSlow = mayBeSlow
        self.band = band
    }
}

/// What the driver says when it is asked to restart the chip.
public enum WiFiRestartAnswer: Sendable {
    /// Wi-Fi goes down a moment later.
    case accepted
    /// No network is joined, or the chip is just starting. Without a network macOS sends the chip nothing, and would notice the restart only much later.
    case notReady
    /// Less than half a minute since the last one.
    case tooSoon
}

/// Asks the driver through properties of its service. They are all there from the first version that has the switch. Root may set them, and the user at the screen.
struct WiFiLink: Sendable {
    /// False after each start of macOS, and otherwise as somebody has set it.
    static let automaticKey = "RestartAfter2GHz"
    static let countKey = "RestartsAfter2GHz"
    static let failuresKey = "RestartsNotBack"
    static let mayBeSlowKey = "MayBeSlowAfter2GHz"
    static let bandKey = "Band"
    /// Only to be set, to true.
    static let restartKey = "RestartNow"

    var driver: any WiFiDriver = SystemWiFiDriver()

    func reading() throws(BoardError) -> WiFiReading {
        guard let found = driver.look() else {
            throw .driverMissing(SystemBoard.wifiDriver)
        }
        let properties = found.properties
        guard let isOn = properties[Self.automaticKey] as? Bool else {
            throw .unsupported(nil)
        }
        return WiFiReading(automatic: DriverSwitch(isOn: isOn, driver: found.id, count: properties[Self.countKey] as? Int, failures: properties[Self.failuresKey] as? Int),
                           mayBeSlow: properties[Self.mayBeSlowKey] as? Bool ?? false, band: (properties[Self.bandKey] as? Int).flatMap(WiFiReading.Band.init))
    }

    func setAutomatic(_ isOn: Bool) throws(BoardError) {
        try check(set(Self.automaticKey, to: isOn))
    }

    func restart() throws(BoardError) -> WiFiRestartAnswer {
        switch try set(Self.restartKey, to: true) {
        case kIOReturnNotReady: return .notReady
        case kIOReturnBusy: return .tooSoon
        case let result:
            try check(result)
            return .accepted
        }
    }

    /// An older driver is not asked at all.
    private func set(_ key: String, to value: Bool) throws(BoardError) -> kern_return_t {
        _ = try reading()
        return driver.set(key, to: value)
    }

    private func check(_ result: kern_return_t) throws(BoardError) {
        switch result {
        case KERN_SUCCESS: return
        case kIOReturnNotPrivileged, kIOReturnNotPermitted: throw .notPermitted
        case kIOReturnUnsupported: throw .unsupported(nil)
        case kIOReturnNoDevice: throw .driverMissing(SystemBoard.wifiDriver)
        case let result: throw isEndOfDriver(result) ? .driverMissing(SystemBoard.wifiDriver) : .failed(result)
        }
    }
}

/// IOKit's part of it. In the tests something else stands in for the driver.
protocol WiFiDriver: Sendable {
    /// `nil` if there is no driver. Of the properties only those of `WiFiLink`, as far as they are there.
    func look() -> (id: String, properties: [String: Any])?
    /// `kIOReturnNoDevice` if there is no driver.
    func set(_ key: String, to value: Bool) -> kern_return_t
}

struct SystemWiFiDriver: WiFiDriver {
    /// Another one for tests: they must not find a real driver, and change its setting.
    var className = SystemBoard.wifiClass
    private static let keys = [WiFiLink.automaticKey, WiFiLink.countKey, WiFiLink.failuresKey, WiFiLink.mayBeSlowKey, WiFiLink.bandKey]

    func look() -> (id: String, properties: [String: Any])? {
        let service = SystemBoard.service(named: [className])
        guard service != IO_OBJECT_NULL else {
            return nil
        }
        defer { IOObjectRelease(service) }
        return DriverSwitch.identifier(of: service).map { ($0, SystemBoard.properties(Self.keys, of: service)) }
    }

    func set(_ key: String, to value: Bool) -> kern_return_t {
        let service = SystemBoard.service(named: [className])
        guard service != IO_OBJECT_NULL else {
            return kIOReturnNoDevice
        }
        defer { IOObjectRelease(service) }
        return IORegistryEntrySetCFProperty(service, key as CFString, value ? kCFBooleanTrue : kCFBooleanFalse)
    }
}
