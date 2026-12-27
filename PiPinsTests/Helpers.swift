// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader.Simulation
import PiPins
import Synchronization
import Testing

/// There is one header for each process, so one test runs at a time.
@Suite(.serialized) struct PinTests {}

func status(_ number: Int) throws -> PinStatus { try PinStatus.all()[number] }

/// What a call throws, or `nil`.
func error<Result: ~Copyable>(of call: () throws -> Result) -> PinError? {
    do {
        _ = try call()
        return nil
    } catch {
        return error as? PinError
    }
}

func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

/// Waits until something is so, three seconds at most.
func eventually(_ isSo: () throws -> Bool) async rethrows -> Bool {
    for _ in 0..<3000 {
        if try isSo() { return true }
        await pause(1)
    }
    return false
}

/// Waits until the count is reached. False if it stands still for two seconds.
func goesOn(until total: Int, _ count: () -> Int) async -> Bool {
    var last = count(), since = ContinuousClock.now
    while last < total {
        await pause(10)
        if count() != last { (last, since) = (count(), .now) }
        if ContinuousClock.now - since > .seconds(2) { return false }
    }
    return true
}

extension AsyncSequence {
    /// The first elements, or fewer if it ends before that.
    func first(_ count: Int) async throws -> [Element] {
        var elements: [Element] = []
        for try await element in self {
            elements.append(element)
            if elements.count == count { break }
        }
        return elements
    }
}
