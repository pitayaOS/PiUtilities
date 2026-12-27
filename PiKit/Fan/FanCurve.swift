// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
internal import FanCalls

/// How fast the fan is from which temperature on.
public struct FanCurve: Hashable, Sendable {
    public struct Step: Hashable, Sendable {
        /// Thousandths of a degree Celsius, and parts of 255: the driver's own units.
        public let from: Int32, speed: UInt32

        public init(from: Int32, speed: UInt32) {
            self.from = from
            self.speed = speed
        }

        public var temperature: Double { Double(from) / 1000 }
        /// From 0 to 1.
        public var level: Double { Double(speed) / 255 }
    }

    public let steps: [Step]

    public init(_ steps: [Step]) {
        self.steps = steps
    }

    /// While it gets warmer. When it gets cooler, a step ends some degrees later.
    public func level(at temperature: Double) -> Double {
        (steps.last { $0.temperature <= temperature } ?? steps.first)?.level ?? 0
    }

    /// The driver's rules, from `FanCalls.h`. It checks them itself; this is for the simulated board and the tests.
    var isValid: Bool {
        guard 1...Int(kFanSteps) ~= steps.count, steps[0].from == 0, steps.allSatisfy({ 64...255 ~= $0.speed }) else {
            return false
        }
        return zip(steps, steps.dropFirst()).allSatisfy { $1.from - $0.from > 5000 && $1.from <= 85000 && $1.speed >= $0.speed }
    }

    init?(_ curve: FanCalls.FanCurve) {
        guard 1...UInt32(kFanSteps) ~= curve.count else {
            return nil
        }
        steps = withUnsafeBytes(of: curve.steps) { bytes in
            bytes.bindMemory(to: FanStep.self).prefix(Int(curve.count)).map { Step(from: $0.from, speed: $0.speed) }
        }
    }

    /// Steps after the eighth are left out, and the count still tells of them: the driver then refuses it.
    var forDriver: FanCalls.FanCurve {
        var curve = FanCalls.FanCurve()
        curve.count = UInt32(steps.count)
        withUnsafeMutableBytes(of: &curve.steps) { bytes in
            let places = bytes.bindMemory(to: FanStep.self)
            for (index, step) in steps.prefix(places.count).enumerated() {
                places[index] = FanStep(from: step.from, speed: step.speed)
            }
        }
        return curve
    }
}

/// Whose curve the fan follows.
public struct FanControlState: Hashable, Sendable {
    public enum Holder: Hashable, Sendable {
        /// The driver's own curve is in force.
        case nobody
        case thisApp, anotherApp
        /// As `nobody`: the fan stood still at a speed that only an app's curve asked for, so the driver gave that curve up.
        case stalled
    }

    public var holder: Holder
    /// What the driver does by itself.
    public var own: FanCurve
    /// The fan is never slower than this, whatever an app sets.
    public var lowest: FanCurve
    /// The app's curve that is in force.
    public var set: FanCurve?

    public init(holder: Holder, own: FanCurve, lowest: FanCurve, set: FanCurve? = nil) {
        self.holder = holder
        self.own = own
        self.lowest = lowest
        self.set = set
    }

    init?(_ look: FanLook) {
        guard let own = FanCurve(look.own), let lowest = FanCurve(look.lowest) else {
            return nil
        }
        let holder: Holder = switch Int(look.state) {
        case kFanMine: .thisApp
        case kFanOther: .anotherApp
        case kFanStalled: .stalled
        default: .nobody
        }
        self.init(holder: holder, own: own, lowest: lowest, set: FanCurve(look.set))
    }

    /// Whether an app may let the fan be slower than the driver does by itself, at any temperature. Up to RaspberryPiRP1Fan 1.6 it may not.
    public var allowsQuieter: Bool {
        (own.steps + lowest.steps).contains { lowest.level(at: $0.temperature) < own.level(at: $0.temperature) }
    }

    /// The speed that is asked for at this temperature, from 0 to 1.
    public func level(at temperature: Double) -> Double {
        set.map { max($0.level(at: temperature), lowest.level(at: temperature)) } ?? own.level(at: temperature)
    }
}
