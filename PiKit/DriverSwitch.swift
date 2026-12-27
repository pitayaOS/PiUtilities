// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import IOKit

/// A switch that a driver has, and forgets when macOS restarts.
public struct DriverSwitch: Hashable, Sendable {
    public var isOn: Bool
    /// Identifies this run of the driver. If it changes, the driver has started anew and forgotten what was set. No two runs have the same, not even after a restart of macOS.
    public var driver: String
    /// How often the driver has done since its start what the switch is for, if it counts that.
    public var count: Int?
    /// How often of these it did not end well.
    public var failures: Int?

    public init(isOn: Bool, driver: String, count: Int? = nil, failures: Int? = nil) {
        self.isOn = isOn
        self.driver = driver
        self.count = count
        self.failures = failures
    }

    /// IOKit counts anew at every start of macOS.
    private static let session = SystemBoard.systemString("kern.bootsessionuuid") ?? UUID().uuidString

    /// Names this start of a driver.
    static func identifier(of service: io_service_t) -> String? {
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS ? "\(session) \(id)" : nil
    }
}
