// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/// Why a value cannot be had.
public enum BoardError: Error, Hashable, Sendable {
    /// This computer is not a Raspberry Pi.
    case notRaspberryPi
    /// The driver that has the value is not loaded, or is too old to offer it.
    case driverMissing(String)
    /// The driver is there, but the firmware did not answer in time.
    case timeout
    /// The firmware does not know the request. With its own words, if it had some, such as `error=1 error_msg="Command not registered"`.
    case unsupported(String?)
    /// The driver is only for root and for the user who is logged in at the screen.
    case notPermitted
    /// Something else, with IOKit's number for it.
    case failed(Int32)
}
