// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Darwin
import notify

/// The firmware's word on the power supply and the processor's speed, on its way from pitayaOS Settings to its widget: macOS demands the App Sandbox for a
/// widget, and that keeps it from the mailbox's driver.
///
/// It is the state of a Darwin notification, 64 bits that macOS keeps for as long as somebody holds the notification's name. So it is gone when Pi
/// Settings ends, it needs no app group, and nothing is written to the disk. Other programs of the same user could set it too: use it only to show it.
public final class SharedThrottling: Sendable {
    /// pitayaOS Settings reads every five seconds. What is older than this nobody vouches for.
    static let longestAge: UInt32 = 60

    private let token: Int32

    /// `nil` if macOS gives no notification.
    public init?(name: String = "io.xcr.PiSettings.throttling") {
        var token: Int32 = 0
        // Names that begin like this belong to one user.
        guard notify_register_check("user.uid.\(getuid()).\(name)", &token) == NOTIFY_STATUS_OK else {
            return nil
        }
        self.token = token
    }

    deinit { notify_cancel(token) }

    public func publish(_ throttling: ThrottlingState) {
        publish(throttling, at: Self.now)
    }

    /// `nil` if pitayaOS Settings does not run, or has had no answer from the firmware lately.
    public var throttling: ThrottlingState? { throttling(at: Self.now) }

    func publish(_ throttling: ThrottlingState, at time: UInt32) {
        notify_set_state(token, UInt64(time) << 32 | UInt64(throttling.rawValue))
    }

    func throttling(at now: UInt32) -> ThrottlingState? {
        var state: UInt64 = 0
        guard notify_get_state(token, &state) == NOTIFY_STATUS_OK, state != 0 else {
            return nil
        }
        let time = UInt32(state >> 32)
        guard time <= now, now - time <= Self.longestAge else {
            return nil
        }
        return ThrottlingState(rawValue: UInt32(truncatingIfNeeded: state))
    }

    /// Seconds since the start, the same for every program, and set by nobody.
    private static var now: UInt32 { UInt32(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000_000) }
}
