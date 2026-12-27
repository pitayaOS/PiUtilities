// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import PiKit
import Testing

struct SharedThrottlingTests {
    private let name = "io.xcr.PiKitTests.\(UUID().uuidString)"

    @Test func fromOneToTheOther() throws {
        let reader = try #require(SharedThrottling(name: name))
        #expect(reader.throttling == nil)
        let writer = try #require(SharedThrottling(name: name))
        writer.publish([.throttled, .undervoltageOccurred])
        #expect(reader.throttling == [.throttled, .undervoltageOccurred])
        // "All is well" is a value too.
        writer.publish([])
        #expect(reader.throttling == [])
    }

    @Test func tooOld() throws {
        let shared = try #require(SharedThrottling(name: name))
        shared.publish(.undervoltage, at: 1000)
        #expect(shared.throttling(at: 1000 + SharedThrottling.longestAge) == .undervoltage)
        #expect(shared.throttling(at: 1001 + SharedThrottling.longestAge) == nil)
        #expect(shared.throttling(at: 999) == nil)
    }

    @Test func goneWithItsLastHolder() throws {
        try #require(SharedThrottling(name: name)).publish(.undervoltage)
        #expect(try #require(SharedThrottling(name: name)).throttling == nil)
    }
}
