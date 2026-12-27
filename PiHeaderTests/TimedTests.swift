// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import Testing

/// What a simulated device heard, and what it says.
private final class Device: @unchecked Sendable {
    var isThere = true
    var says: [Bool] = []           // for each bit of 1-Wire: the line stays high
    var heard: [Bool] = []
    var resets = 0
    var word: UInt32 = 0            // of a chip with a clock, the first bit highest
    var highs: [UInt64] = []
    var pulses = 0
    var pointer: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
    static func of(_ context: UnsafeMutableRawPointer?) -> Device { Unmanaged<Device>.fromOpaque(context!).takeUnretainedValue() }
}
private let wire: sim_wire_answer = { context, kind, bit in
    let device = Device.of(context)
    if kind == Int32(kTimedReset) { device.resets += 1; return device.isThere }
    device.heard.append(bit)
    return device.says.isEmpty ? true : device.says.removeFirst()
}
private let clocked: sim_clock_answer = { context, level, lasted in
    let device = Device.of(context)
    if !level { device.highs.append(lasted); return }
    device.pulses += 1
    sim_drive(5, Int32(device.word >> (32 - UInt32(device.pulses)) & 1))
}

extension HeaderTests { @Suite struct TimedTests {
    private let device = Device()
    init() { sim_start() }

    private func claimWire(_ pin: Int32 = 4) {
        #expect(ph_claim(bit(Int(pin))) == PH_OK)
        #expect(ph_set_up(bit(Int(pin)), Int32(kGPIOInput), Int32(kGPIOPullUp), 0) == PH_OK)
        sim_wire_device(pin, wire, device.pointer)
    }
    private func claimClock() {
        #expect(ph_claim(bit(5) | bit(6)) == PH_OK)
        #expect(ph_set_up(bit(5), Int32(kGPIOInput), Int32(kGPIOPullUp), 0) == PH_OK)
        #expect(ph_set_up(bit(6), Int32(kGPIOOutput), Int32(kGPIOPullNone), 0) == PH_OK)
        sim_clock_device(6, clocked, device.pointer)
    }

    @Test func aResetSaysWhetherSomebodyAnswers() {
        claimWire()
        var answered = false
        #expect(ph_wire_reset(4, &answered) == PH_OK && answered)
        device.isThere = false
        #expect(ph_wire_reset(4, &answered) == PH_OK && !answered)
        #expect(device.resets == 2 && sim_timed_pieces() == 2)
        withExtendedLifetime(device) {}
    }

    @Test(arguments: [1, 2, 8, 63, 64] as [Int32]) func bitsGoFirstToLast(count: Int32) {
        claimWire()
        let all: UInt64 = count == 64 ? .max : (1 << UInt64(count)) - 1, bits = 0x8f31_0000_5aa5_c301 & all
        var seen: UInt64 = 0
        #expect(ph_wire_bits(4, count, bits, &seen) == PH_OK)
        #expect(device.heard == (0..<count).map { bits >> UInt64($0) & 1 == 1 } && seen == bits, "nobody pulled, so it is what was sent")
        device.says = (0..<count).map { $0 % 3 == 0 }
        #expect(ph_wire_bits(4, count, all, &seen) == PH_OK)
        #expect(seen == (0..<UInt64(count)).reduce(UInt64(0)) { $0 | ($1 % 3 == 0 ? 1 << $1 : 0) })
        #expect(ph_wire_bits(4, 1, 0, nil) == PH_OK, "who only writes need not look")
        withExtendedLifetime(device) {}
    }

    @Test(arguments: [1, 24, 25, 27, 32] as [Int32]) func aClockGivesTheBits(count: Int32) {
        claimClock()
        device.word = 0xa5c3_1e87
        var seen: UInt32 = 0
        #expect(ph_clock_bits(5, 6, count, &seen) == PH_OK)
        #expect(seen == (0..<UInt32(count)).reduce(0) { $0 | (0xa5c3_1e87 >> (31 - $1) & 1) << $1 })
        #expect(device.pulses == count && device.highs.allSatisfy { $0 < 50_000 })
        #expect(look()[6].level == 0 && look()[6].latch == 0 && look()[5].output == 0, "as they were set up")
        withExtendedLifetime(device) {}
    }

    /// Only what came after a look that found the line high is new.
    @Test func waitsForANewValue() async {
        claimClock()
        device.word = 0x8000_00ff                   // the last of 25 bits is a one, as an HX711's is
        var seen: UInt32 = 0
        let limit: UInt64 = 50_000_000, newest: UInt64 = 11_000_000
        #expect(ph_clock_new_bits(5, 6, 25, newest, limit, &seen) == PH_TIMEOUT && device.pulses == 0, "the line stays high")
        sim_drive(5, 0)
        #expect(ph_clock_new_bits(5, 6, 25, newest, limit, &seen) == PH_TIMEOUT && device.pulses == 25, "an old one is clocked out")
        let later = Task.detached { usleep(5000); sim_drive(5, 0) }
        device.pulses = 0
        #expect(ph_clock_new_bits(5, 6, 25, newest, 2_000_000_000, &seen) == PH_OK && seen == 1 | 1 << 24 && device.pulses == 25)
        await later.value
        device.pulses = 0
        let next = Task.detached { usleep(5000); sim_drive(5, 0) }
        #expect(ph_clock_new_bits(5, 6, 25, 0, 2_000_000_000, &seen) == PH_LATE, "it is not new enough")
        await next.value
        (device.word, device.pulses) = (0, 0)
        sim_drive(5, 0)
        #expect(ph_clock_new_bits(5, 6, 25, newest, limit, &seen) == PH_OK && seen == 0, "low after the last pulse: no such chip")
        #expect(ph_clock_new_bits(5, 5, 25, newest, limit, &seen) == PH_BAD_ARGUMENT && ph_clock_new_bits(5, 6, 0, newest, limit, &seen) == PH_BAD_ARGUMENT)
        withExtendedLifetime(device) {}
    }

    /// What came too late is an error, and never a value.
    @Test func lateAndStuckAreErrors() {
        claimWire()
        var seen: UInt64 = 77, answered = true
        sim_timed_trouble(Int32(kTimedLate), 3, 1, false)
        #expect(ph_wire_bits(4, 8, 0xff, &seen) == PH_LATE && seen == 77 && device.heard.count == 3)
        #expect(ph_wire_bits(4, 8, 0xff, &seen) == PH_OK && seen == 0xff, "only once")
        sim_timed_trouble(Int32(kTimedLate), 0, 1, true)
        #expect(ph_wire_reset(4, &answered) == PH_LATE && answered, "nothing is said about it")
        sim_drive(4, 0)
        #expect(ph_wire_reset(4, &answered) == PH_LINE_LOW && ph_wire_bits(4, 1, 1, &seen) == PH_LINE_LOW)
        sim_drive(4, -1)
        #expect(ph_wire_reset(4, &answered) == PH_OK)
        #expect(String(cString: ph_error_text(Int32(PH_LATE))).contains("busy") && String(cString: ph_error_text(Int32(PH_LINE_LOW))).contains("resistor"))
        withExtendedLifetime(device) {}
    }

    @Test func refusesWhatMakesNoSense() {
        var seen: UInt64 = 0, levels: UInt32 = 0, answered = false
        #expect(ph_wire_reset(4, &answered) == PH_NOT_CLAIMED)
        claimWire()
        claimClock()
        for pin in [-1, 28, 32] as [Int32] {
            #expect(ph_wire_reset(pin, &answered) == PH_BAD_ARGUMENT && ph_wire_bits(pin, 1, 1, &seen) == PH_BAD_ARGUMENT)
            #expect(ph_clock_bits(pin, 6, 25, &levels) == PH_BAD_ARGUMENT && ph_clock_bits(5, pin, 25, &levels) == PH_BAD_ARGUMENT)
        }
        #expect(ph_wire_reset(4, nil) == PH_BAD_ARGUMENT && ph_clock_bits(5, 6, 25, nil) == PH_BAD_ARGUMENT)
        for count in [0, -1, 65] as [Int32] { #expect(ph_wire_bits(4, count, 0, &seen) == PH_BAD_ARGUMENT) }
        #expect(ph_wire_bits(4, 3, 8, &seen) == PH_BAD_ARGUMENT, "more bits than it says")
        for count in [0, -1, 33] as [Int32] { #expect(ph_clock_bits(5, 6, count, &levels) == PH_BAD_ARGUMENT) }
        #expect(ph_clock_bits(5, 5, 25, &levels) == PH_BAD_ARGUMENT)
        #expect(sim_timed_pieces() == 0)
        // The pins have to be set up for it.
        #expect(ph_wire_reset(6, &answered) == PH_BAD_ARGUMENT, "an output")
        #expect(ph_write(bit(6), bit(6)) == PH_OK && ph_clock_bits(5, 6, 25, &levels) == PH_BAD_ARGUMENT, "the clock is high")
        #expect(ph_claim(bit(7)) == PH_OK && ph_wire_reset(7, &answered) == PH_BAD_ARGUMENT, "claimed, and nothing more")
        withExtendedLifetime(device) {}
    }

    @Test func notWhileAPinHasPWM() {
        claimClock()
        var levels: UInt32 = 0
        #expect(ph_pwm(6, 1_000_000_000, 0, Int32(PH_PWM_SOFTWARE)) == PH_OK)
        #expect(ph_clock_bits(5, 6, 25, &levels) == PH_BAD_ARGUMENT, "its level is low just now, but not for good")
        #expect(ph_pwm_stop(bit(6)) == PH_OK && ph_clock_bits(5, 6, 25, &levels) == PH_OK)
        withExtendedLifetime(device) {}
    }

    @Test func anOlderDriverCannotDoIt() {
        claimWire()
        sim_timed_away(true)
        var answered = false
        #expect(ph_wire_reset(4, &answered) == PH_UNSUPPORTED && ph_wire_bits(4, 1, 1, nil) == PH_UNSUPPORTED)
        #expect(look()[4].holder == kPinApp, "and the claim is still there")
        withExtendedLifetime(device) {}
    }

    @Test func theDriverEnds() {
        claimWire()
        var answered = false
        sim_restart_driver()
        #expect(ph_wire_reset(4, &answered) == PH_NO_DRIVER && ph_wire_reset(4, &answered) == PH_NOT_CLAIMED)
        claimWire()
        #expect(ph_wire_reset(4, &answered) == PH_OK && answered)
        withExtendedLifetime(device) {}
    }

    /// Two lines at once: each gets its own bits.
    @Test func severalThreadsTakeTurns() async {
        let other = Device()
        claimWire()
        #expect(ph_claim(bit(17)) == PH_OK && ph_set_up(bit(17), Int32(kGPIOInput), Int32(kGPIOPullUp), 0) == PH_OK)
        sim_wire_device(17, wire, other.pointer)
        await withTaskGroup(of: Bool.self) { group in
            for (pin, bits) in [(4, 0x55aa), (17, 0x0ff0)] as [(Int32, UInt64)] {
                group.addTask { (0..<200).allSatisfy { _ in var seen: UInt64 = 0; return ph_wire_bits(pin, 16, bits, &seen) == PH_OK && seen == bits } }
            }
            for await good in group { #expect(good) }
        }
        #expect(device.heard.count == 3200 && other.heard.count == 3200)
        withExtendedLifetime((device, other)) {}
    }

    /// Any call that moves a clock is heard, with the time that it was high: that is how an HX711 is switched off.
    @Test func aClockHearsPlainWrites() {
        claimClock()
        #expect(ph_write(bit(6), bit(6)) == PH_OK)
        usleep(300)
        #expect(ph_write(bit(6), 0) == PH_OK)
        #expect(device.pulses == 1 && device.highs.count == 1 && device.highs[0] >= 300_000)
        withExtendedLifetime(device) {}
    }
} }
