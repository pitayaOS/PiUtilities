// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  InputPin.swift
//
//  The pins that a program listens to, and their changes as an AsyncSequence.
//

internal import PiHeader

/// A pin that the program listens to: a button, a motion sensor, a signal from another device. Never connect more than 3.3 V.
///
///     let button = try InputPin(button: 27)
///     for try await change in button.changes() where change.isOn {
///         print("Pressed")
///     }
///
/// The pin is yours for as long as the object or one of its sequences of changes exists. If a script wants the pin for something else after it has left a
/// loop with `break`, the loop belongs into a function: at the top level of a script Swift keeps a loop's sequence until the program ends.
public final class InputPin: Sendable {
    /// What the pin shows while nothing drives it: a weak connection to 3.3 V (`up`), to ground (`down`), or none, and then its level is random.
    public enum Pull: Hashable, Sendable { case none, up, down }

    /// One change of a pin.
    public struct Change: Hashable, Sendable {
        /// The pin's GPIO number.
        public let pin: Int
        /// Whether the pin is on since then.
        public let isOn: Bool
        /// When it happened. The driver takes the time, so it is exact even if the program hears of it later. With debouncing it is that of the last bounce.
        public let time: SuspendingClock.Instant
        /// Whether changes just before this one are missing, because they came faster than macOS or this loop took them. Do not measure across it.
        public let isAfterGap: Bool
    }

    private let claim: Claim
    private let activeLow: Bool

    /// A button or switch between the pin and ground, without any other parts. It is on while it is pressed, and its bouncing is not reported.
    public convenience init(button number: Int) throws(PinError) {
        try self.init(number, pull: .up, activeLow: true, debounce: .milliseconds(10))
    }

    /// Takes the pin and makes it an input.
    ///
    /// - Parameters:
    ///   - number: The GPIO number, 0 to 27, not the pin's place on the header.
    ///   - pull: What the pin shows while nothing drives it.
    ///   - activeLow: Whether "on" is 0 V instead of 3.3 V.
    ///   - debounce: A change is reported when the pin has been steady for so long. 0 reports every one at once.
    public init(_ number: Int, pull: Pull, activeLow: Bool = false, debounce: Duration = .zero) throws(PinError) {
        self.activeLow = activeLow
        claim = try Claim(inputs: [number], pull: pull, debounce: debounce)
    }

    /// Whether the pin is on at this moment, bouncing or not.
    public var isOn: Bool {
        get throws(PinError) { try (claim.levels() != 0) != activeLow }
    }

    /// The changes from this call on, and not only from the beginning of the loop: ask first, then do what causes them.
    ///
    /// Each call gives a sequence of its own for one loop, and each of them gets every change. It ends when the task is cancelled or the time is over, and
    /// with `PinError.lost` if the driver ends.
    ///
    /// - Parameter duration: How long to listen. `nil`: until the task is cancelled. No change from after this time is given, so they can be counted; but if the
    ///   pin is quiet, the sequence ends a twentieth of a second later, and with debouncing by that time later too, as there may still be some from before.
    public func changes(for duration: Duration? = nil) -> PinChanges<Change> {
        PinChanges(claim, for: duration) { [activeLow] in $0.changes(activeLow: activeLow, isAfterGap: $1).last }
    }
}

/// Several inputs that belong together, such as the two contacts of a rotary encoder.
///
/// Pins can change in the same moment, and then nobody knows which one was first. Two `InputPin`s would hide that; here such changes come together.
public final class InputPins: Sendable {
    private let claim: Claim
    private let activeLow: Bool

    /// Takes all of the pins or, if one of them cannot be had, none. The parameters are those of `InputPin`.
    public init(_ numbers: [Int], pull: InputPin.Pull, activeLow: Bool = false, debounce: Duration = .zero) throws(PinError) {
        self.activeLow = activeLow
        claim = try Claim(inputs: numbers, pull: pull, debounce: debounce)
    }

    /// The GPIO numbers of the pins that are on, all read in the same moment.
    public var pinsOn: Set<Int> {
        get throws(PinError) {
            let high = try claim.levels()
            return Set(claim.pins.filter { (high >> UInt32($0) & 1 == 1) != activeLow })
        }
    }

    /// The changes from this call on, as `InputPin` gives them. Those that were found in the same moment are one element, in the order of their numbers.
    public func changes(for duration: Duration? = nil) -> PinChanges<[InputPin.Change]> {
        PinChanges(claim, for: duration) { [activeLow] in $0.changes(activeLow: activeLow, isAfterGap: $1) }
    }
}

/// What an input hears, one after the other. If nobody fetches them, the newest 4096 are kept, and the next one says that there is a gap before it.
public struct PinChanges<Element: Sendable>: AsyncSequence, Sendable {
    public typealias Failure = PinError

    /// The pins stay claimed while somebody listens.
    private let claim: Claim
    private let moments: AsyncThrowingStream<Moment, any Error>
    private let element: @Sendable (Moment, Bool) -> Element?

    init(_ claim: Claim, for duration: Duration?, element: @escaping @Sendable (Moment, Bool) -> Element?) {
        self.claim = claim
        self.element = element
        moments = claim.listen(for: duration)
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(claim: claim, moments: moments.makeAsyncIterator(), element: element)
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        /// `nil` when it is over. Swift never destroys the iterator of a loop in the top-level code of a script, and the pin would stay claimed.
        var claim: Claim?
        var moments: AsyncThrowingStream<Moment, any Error>.Iterator
        var expected = 0
        let element: @Sendable (Moment, Bool) -> Element?

        public mutating func next() async throws(PinError) -> Element? { try await next(isolation: nil) }

        /// On the caller's actor, which is free while it waits.
        public mutating func next(isolation actor: isolated (any Actor)?) async throws(PinError) -> Element? {
            // Swift's stream would throw its error again.
            guard claim != nil else { return nil }
            do {
                while let moment = try await moments.next(isolation: actor) {
                    let isAfterGap = moment.number != expected
                    expected = moment.number + 1
                    if let element = element(moment, isAfterGap) { return element }
                }
                claim = nil
                return nil
            } catch {
                claim = nil
                throw error as? PinError ?? .failed(Int32(PH_FAILED))
            }
        }
    }
}
