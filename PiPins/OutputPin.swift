// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  OutputPin.swift
//
//  The pins that a program switches.
//

internal import PiHeader
import Synchronization

/// A pin that the program switches: a light, a relay board, a motor driver's input.
///
///     let led = try OutputPin(17)
///     try led.turnOn()
///
/// The pin is yours for as long as the object exists. Then, or when the program ends in whatever way, it goes back to what it was before. It gives a few
/// milliamperes: enough for an LED with its resistor, not for a motor or a relay's coil.
///
/// Keep several pins in an `OutputPins`, or in a property of an object. A local array or dictionary will not do: Swift may let go of it, and so of the pins,
/// right after its last use, and does so in optimized programs only. A local constant for one pin is usually kept to the end of its scope.
/// Where it has to be, use `withExtendedLifetime`.
public final class OutputPin: Sendable {
    private let claim: Claim
    private let activeLow: Bool
    private let state: Mutex<(isOn: Bool, isPulsing: Bool)>

    /// Takes the pin and makes it an output.
    ///
    /// - Parameters:
    ///   - number: The GPIO number, 0 to 27. It is not the pin's place on the header: GPIO 17 is the header's pin 11.
    ///   - isOn: What the pin does from the first moment.
    ///   - activeLow: Whether "on" is 0 V instead of 3.3 V, as many relay boards want it.
    ///   - staysAtEnd: Whether the pin stays as it is when the object or the program ends, also after a crash. The hardware's pulses go on then. Those that a
    ///     thread makes cannot: the pin is off afterwards, or after a crash as it was in that moment.
    public init(_ number: Int, on isOn: Bool = false, activeLow: Bool = false, staysAtEnd: Bool = false) throws(PinError) {
        self.activeLow = activeLow
        state = Mutex((isOn, false))
        claim = try Claim([number])
        try claim.call { ph_set_up($0, Int32(kGPIOOutput), Int32(kGPIOPullNone), isOn != activeLow ? $0 : 0) }
        if staysAtEnd {
            try claim.call { ph_keep($0, true) }
        }
    }

    /// What the program last asked for. A dimmed light is on.
    public var isOn: Bool { state.withLock { $0.isOn } }

    public func turnOn() throws(PinError) { try turn { _ in true } }
    public func turnOff() throws(PinError) { try turn { _ in false } }
    public func toggle() throws(PinError) { try turn { !$0 } }
    /// On or off, by a value that the program has already.
    public func turn(on isOn: Bool) throws(PinError) { try turn { _ in isOn } }

    private func turn(_ change: (Bool) -> Bool) throws(PinError) {
        try state.withLock { state throws(PinError) in
            let isOn = change(state.isOn)
            try claim.call { ph_write($0, isOn != activeLow ? $0 : 0) }
            if state.isPulsing {
                // Until here the level was only the one for afterwards.
                try claim.call { ph_pwm_stop($0) }
            }
            state = (isOn, false)
        }
    }

    /// Dims a light, or slows a motor down, by switching the pin 200 times a second.
    ///
    /// - Parameter brightness: The part of the time that the pin is on, 0 to 1. What is beyond counts as 0 or 1.
    public func dim(to brightness: Double) throws(PinError) {
        let cycle = Duration.milliseconds(5)
        try pulse(for: cycle * (brightness > 0 ? min(brightness, 1) : 0), every: cycle)
    }

    /// Switches the pin on again and again, always for the same time, until it is told something else. This is what servos want:
    ///
    ///     try servo.pulse(for: .microseconds(1500), every: .milliseconds(20))
    ///
    /// The Pi's hardware does it on GPIO 12, 13, 18 and 19, and on 14 and 15 if they are free; 18 shares its signal with 14, and 19 with 15. On other pins,
    /// or if the signal is taken, a thread does it: some microseconds late, more when macOS is busy, and with cycles of 100 microseconds or longer.
    ///
    /// - Parameters:
    ///   - width: How long the pin is on. 0 and the whole cycle are a steady level.
    ///   - cycle: From one start to the next, 1 microsecond to 80 seconds. A new value begins when the running cycle is over.
    ///   - requiresHardware: Throws `PinError.notPossible` rather than let a thread do it.
    public func pulse(for width: Duration, every cycle: Duration, requiresHardware: Bool = false) throws(PinError) {
        guard let cycleTime = cycle.wholeNanoseconds, let onTime = width.wholeNanoseconds, onTime <= cycleTime else {
            throw .notPossible("A pulse is at least 0 long, and no longer than its cycle.")
        }
        try state.withLock { state throws(PinError) in
            let pin = Int32(claim.pins[0]), kind = Int32(requiresHardware ? PH_PWM_HARDWARE : PH_PWM_ANY)
            try claim.call { _ in ph_pwm(pin, cycleTime, activeLow ? cycleTime - onTime : onTime, kind) }
            state = (onTime > 0, true)
            // The level for afterwards: a motor that was stopped or slowed down must not start when the object ends.
            let isOnAtEnd = onTime == cycleTime
            try claim.call { ph_write($0, isOnAtEnd != activeLow ? $0 : 0) }
        }
    }
}

/// Several outputs that change in the same moment, such as a bar of lights or the four of a stepper motor.
///
///     let lights = try OutputPins([5, 6, 13])
///     try lights.turn(on: [5, 13])
public final class OutputPins: Sendable {
    private let claim: Claim
    private let activeLow: Bool
    private let state = Mutex<Set<Int>>([])

    /// Takes all of the pins or, if one of them cannot be had, none. They are off at first. The parameters are those of `OutputPin`.
    public init(_ numbers: [Int], activeLow: Bool = false, staysAtEnd: Bool = false) throws(PinError) {
        self.activeLow = activeLow
        claim = try Claim(numbers)
        try claim.call { ph_set_up($0, Int32(kGPIOOutput), Int32(kGPIOPullNone), activeLow ? $0 : 0) }
        if staysAtEnd {
            try claim.call { ph_keep($0, true) }
        }
    }

    /// The GPIO numbers of the pins that the program last asked to be on.
    public var pinsOn: Set<Int> { state.withLock { $0 } }

    /// Turns these pins on, by their GPIO numbers, and all others of this object off.
    public func turn(on pins: Set<Int>) throws(PinError) {
        guard pins.isSubset(of: claim.pins) else {
            throw .notPossible("Only pins that this object has can be turned on.")
        }
        let high = pins.reduce(UInt32(0)) { $0 | 1 << UInt32($1) }
        try state.withLock { state throws(PinError) in
            try claim.call { ph_write($0, activeLow ? ~high : high) }
            state = pins
        }
    }
}
