// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import Testing

private let written = Flag()

extension HeaderTests { @Suite struct PWMTests {
    static let ms: UInt64 = 1_000_000
    static let any = Int32(PH_PWM_ANY), hardware = Int32(PH_PWM_HARDWARE), software = Int32(PH_PWM_SOFTWARE)
    init() { sim_start() }

    private func claimOutput(_ pins: UInt32, high: UInt32 = 0) {
        #expect(ph_claim(pins) == PH_OK)
        #expect(ph_set_up(pins, Int32(kGPIOOutput), Int32(kGPIOPullNone), high) == PH_OK)
    }
    private func hardwareSignal(_ pin: Int32) -> (cycle: UInt64, pulse: UInt64)? {
        var signal = PWMSignal()
        return sim_pwm(pin, &signal) ? (signal.cycle, signal.pulse) : nil
    }
    /// The pulses and the cycles of what a watch heard, in nanoseconds.
    private func measure(_ heard: Heard) -> (pulses: [UInt64], cycles: [UInt64]) {
        let events = heard.calls.withLock { $0.flatMap { $0 } }.map { (time: ph_nanoseconds($0.time), level: $0.level) }
        let rises = events.filter { $0.level == 1 }.map(\.time)
        let pulses = zip(events, events.dropFirst()).filter { $0.0.level == 1 && $0.1.level == 0 }.map { $0.1.time - $0.0.time }
        return (pulses, zip(rises, rises.dropFirst()).map { $0.1 - $0.0 })
    }
    private func middle(_ values: [UInt64]) -> UInt64 { values.isEmpty ? 0 : values.sorted()[values.count / 2] }

    @Test func theHardwareDoesItWhereItCan() {
        claimOutput(bit(18), high: bit(18))
        #expect(ph_pwm(18, 20 * Self.ms, 1_500_000, Self.any) == PH_OK)
        #expect(ph_pwm_kind(18) == Self.hardware)
        #expect(hardwareSignal(18)! == (20 * Self.ms, 1_500_000))
        #expect(ph_pwm(18, 20 * Self.ms, 2_000_000, Self.any) == PH_OK)
        #expect(hardwareSignal(18)!.pulse == 2_000_000)
        #expect(ph_pwm_stop(bit(18)) == PH_OK)
        #expect(ph_pwm_kind(18) == 0 && hardwareSignal(18) == nil)
        #expect(look()[18].output == 1 && look()[18].function == 5 && look()[18].level == 1, "as it was set up")
    }

    /// As RP1Header does: what is reserved has to be 0. The other tests show that the library sends it so.
    @Test func theDriverRefusesWhatIsReserved() {
        claimOutput(bit(18))
        var signal = PWMSignal()
        (signal.cycle, signal.pulse, signal.pin) = (Self.ms, 1000, 18)
        for place in 0..<6 {
            var wrong = signal
            withUnsafeMutableBytes(of: &wrong.reserved) { $0[place] = 1 }
            #expect(sim_pwm_set(&wrong, 1) == kIOReturnBadArgument, "place \(place)")
        }
        var wrong = signal
        wrong.inverted = 2
        #expect(sim_pwm_set(&wrong, 1) == kIOReturnBadArgument && hardwareSignal(18) == nil)
        signal.inverted = 1
        #expect(sim_pwm_set(&signal, 1) == kIOReturnSuccess && hardwareSignal(18)!.pulse == 1000)
    }

    @Test func refusesWhatMakesNoSense() {
        #expect(ph_pwm(18, Self.ms, 0, Self.any) == PH_NOT_CLAIMED)
        claimOutput(bit(17, 18))
        #expect(ph_pwm(28, Self.ms, 0, Self.any) == PH_BAD_ARGUMENT)
        #expect(ph_pwm(-1, Self.ms, 0, Self.any) == PH_BAD_ARGUMENT)
        #expect(ph_pwm(18, Self.ms, Self.ms + 1, Self.any) == PH_BAD_ARGUMENT)
        #expect(ph_pwm(18, 999, 0, Self.any) == PH_BAD_ARGUMENT)
        #expect(ph_pwm(17, Self.ms, 0, Self.hardware) == PH_UNSUPPORTED)
        #expect(ph_pwm(17, 50_000, 0, Self.any) == PH_UNSUPPORTED, "too fast for software")
        #expect(ph_pwm(18, 50_000, 0, Self.any) == PH_OK, "but not for the hardware")
        #expect(ph_pwm_stop(bit(17)) == PH_OK, "without PWM nothing happens")
    }

    @Test func softwareKeepsPulseAndCycle() async {
        let heard = Heard()
        claimOutput(bit(17))
        #expect(ph_watch(bit(17), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        #expect(ph_pwm(17, 10 * Self.ms, 2 * Self.ms, Self.any) == PH_OK)
        #expect(ph_pwm_kind(17) == Self.software)
        #expect(await heard.wait(for: 80))
        #expect(ph_unwatch(bit(17)) == PH_OK)       // before the stop, which may cut a pulse
        #expect(ph_pwm_stop(bit(17)) == PH_OK)
        let (pulses, cycles) = measure(heard)
        #expect(pulses.allSatisfy { $0 >= 1_990_000 }, "never shorter than asked for: \(pulses)")
        // The middle one, as this Mac may be busy.
        #expect(middle(pulses) < 2_300_000 && (9_700_000...10_300_000).contains(middle(cycles)), "\(middle(pulses)) \(middle(cycles))")
        // One rise after the other may be late, but that must not add up. Late by more than what is left of the cycle, it may begin anew, on a busy Mac.
        let late = cycles.reduce(into: [Int64(0)]) { $0.append($0.last! + Int64($1) - Int64(10 * Self.ms)) }
        if cycles.allSatisfy({ $0 < 11 * Self.ms }) {
            #expect(late.suffix(10).min()! < 40_000, "the cycles drift: \(late)")
        }
    }

    @Test func softwareChangesAtTheEndOfACycle() async throws {
        let heard = Heard()
        claimOutput(bit(17))
        #expect(ph_watch(bit(17), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        #expect(ph_pwm(17, 40 * Self.ms, 12 * Self.ms, Self.any) == PH_OK)
        try #require(await heard.wait(for: 1))
        #expect(ph_pwm(17, 16 * Self.ms, 4 * Self.ms, Self.any) == PH_OK)
        try #require(await heard.wait(for: 12))
        #expect(ph_unwatch(bit(17)) == PH_OK)
        let (pulses, cycles) = measure(heard)
        // This test may come late itself, so the change comes after any of the pulses; but none is in between.
        let change = try #require(pulses.firstIndex { $0 < 11_990_000 }, "it never changed: \(pulses)")
        #expect(change > 0, "the pulse that had begun was cut off: \(pulses)")
        #expect(pulses[change...].allSatisfy { $0 >= 3_990_000 && $0 < 11_990_000 }, "\(pulses)")
        #expect(cycles.prefix(change).allSatisfy { $0 > 39 * Self.ms }, "a cycle was cut off: \(cycles)")
        #expect((15 * Self.ms...17 * Self.ms).contains(middle(Array(cycles[change...]))), "\(cycles)")
    }

    @Test func nothingAndAllAreSteady() async {
        let heard = Heard()
        claimOutput(bit(17))
        #expect(ph_watch(bit(17), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        #expect(ph_pwm(17, Self.ms, Self.ms, Self.any) == PH_OK)
        #expect(await heard.wait(for: 1))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(heard.levels == [[1]])
        #expect(ph_pwm(17, Self.ms, 0, Self.any) == PH_OK)
        #expect(await heard.wait(for: 2))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(heard.levels == [[1], [0]])
        #expect(ph_pwm(17, 4 * Self.ms, 2 * Self.ms, Self.any) == PH_OK)
        #expect(await heard.wait(for: 8), "it goes on after a steady level")
        #expect(ph_unwatch(bit(17)) == PH_OK)
    }

    @Test func afterSoftwareThePinIsAsItWas() async {
        claimOutput(bit(17), high: bit(17))
        #expect(ph_claim(bit(22)) == PH_OK)
        #expect(ph_set_up(bit(22), Int32(kGPIOInput), Int32(kGPIOPullUp), 0) == PH_OK)
        #expect(ph_pwm(17, 4 * Self.ms, Self.ms, Self.any) == PH_OK)
        #expect(ph_pwm(22, 4 * Self.ms, Self.ms, Self.any) == PH_OK)
        #expect(ph_pwm_stop(bit(17, 22)) == PH_OK)
        #expect(look()[17].output == 1 && look()[17].level == 1)
        #expect(look()[22].output == 0 && look()[22].pull == UInt8(kGPIOPullUp) && look()[22].level == 1)
        // What is written meanwhile is for afterwards.
        #expect(ph_pwm(17, 4 * Self.ms, 0, Self.any) == PH_OK)
        try? await Task.sleep(for: .milliseconds(20))       // the thread has written its level by now
        #expect(ph_write(bit(17), 0) == PH_OK)
        #expect(ph_write(bit(17), bit(17)) == PH_OK)
        #expect(look()[17].level == 0)
        try? await Task.sleep(for: .milliseconds(10))
        #expect(look()[17].level == 0)
        #expect(ph_pwm_stop(bit(17)) == PH_OK)
        #expect(look()[17].level == 1)
    }

    @Test(arguments: [18, 17]) func settingUpAndReleasingEndIt(pin: Int) async {
        claimOutput(bit(pin))
        #expect(ph_pwm(Int32(pin), Self.ms, Self.ms / 2, Self.any) == PH_OK)
        #expect(ph_set_up(bit(pin), Int32(kGPIOOutput), Int32(kGPIOPullNone), bit(pin)) == PH_OK)
        #expect(ph_pwm_kind(Int32(pin)) == 0 && hardwareSignal(Int32(pin)) == nil)
        for _ in 0..<20 {
            #expect(look()[pin].level == 1)
            try? await Task.sleep(for: .microseconds(300))
        }
        #expect(ph_pwm(Int32(pin), Self.ms, Self.ms / 2, Self.any) == PH_OK)
        #expect(ph_release(bit(pin)) == PH_OK)
        #expect(ph_pwm_kind(Int32(pin)) == 0 && hardwareSignal(Int32(pin)) == nil)
        #expect(look()[pin].holder == UInt8(kPinFree) && look()[pin].output == 0)
        #expect(ph_pwm(Int32(pin), Self.ms, 0, Self.any) == PH_NOT_CLAIMED)
    }

    @Test func aPinThatStaysKeepsItsHardwareSignal() {
        claimOutput(bit(18))
        #expect(ph_pwm(18, Self.ms, 1000, Self.any) == PH_OK)
        #expect(ph_keep(bit(18), true) == PH_OK)
        #expect(ph_release(bit(18)) == PH_OK)
        #expect(hardwareSignal(18) != nil && look()[18].holder == UInt8(kPinLeft))
        #expect(ph_claim(bit(18)) == PH_OK)
        #expect(ph_put_back(bit(18)) == PH_OK)
        #expect(hardwareSignal(18) == nil && look()[18].output == 0)
    }

    /// Whoever takes over a pin with a motor on it can stop the motor, also with others in the same call.
    @Test func stopsWhatAnEarlierProgramLeft() {
        claimOutput(bit(12, 18))
        #expect(ph_pwm(12, Self.ms, 1000, Self.hardware) == PH_OK && ph_pwm(18, Self.ms, 1000, Self.hardware) == PH_OK)
        #expect(ph_keep(bit(12, 18), true) == PH_OK && ph_release(bit(12, 18)) == PH_OK)
        #expect(ph_claim(bit(4, 12, 13)) == PH_OK)
        #expect(ph_pwm_stop(bit(4, 12, 13)) == PH_OK)
        #expect(hardwareSignal(12) == nil && look()[12].output == 1)
        #expect(ph_pwm_stop(bit(18)) == PH_OK && hardwareSignal(18) != nil, "not claimed, so it is somebody else's")
        #expect(ph_claim(bit(18)) == PH_OK)
        sim_pwm_away(true)
        #expect(ph_pwm_stop(bit(18)) == PH_OK)
    }

    /// 14 and 18 share a channel. A signal that was left comes back when its pin is let go, but only if the other pin does not have the channel in that moment.
    /// If it has, the signal is over for good: a motor must not start later because somebody lets go of another pin.
    @Test(arguments: [[bit(14), bit(18)], [bit(18), bit(14)], [bit(14) | bit(18)]]) func aSignalThatWasLeftAndAChannelThatIsTaken(releases: [UInt32]) {
        sim_remove_console()
        claimOutput(bit(14))
        #expect(ph_pwm(14, Self.ms, 1000, Self.hardware) == PH_OK)
        #expect(ph_keep(bit(14), true) == PH_OK && ph_release(bit(14)) == PH_OK)
        #expect(ph_claim(bit(14) | bit(18)) == PH_OK)
        #expect(ph_pwm_stop(bit(14)) == PH_OK)
        #expect(ph_set_up(bit(18), Int32(kGPIOOutput), Int32(kGPIOPullAsIs), 0) == PH_OK)
        #expect(ph_pwm(18, Self.ms, 2000, Self.hardware) == PH_OK)
        for pins in releases { #expect(ph_release(pins) == PH_OK) }
        let comesBack = releases.first != bit(14)
        #expect((hardwareSignal(14) != nil) == comesBack && hardwareSignal(18) == nil)
        #expect(look()[14].holder == UInt8(kPinLeft) && look()[14].output == 1)
        #expect((look()[14].function == 0) == comesBack, "the function tells the two apart")
        // Putting it back ends it in every case.
        #expect(ph_claim(bit(14)) == PH_OK && ph_put_back(bit(14)) == PH_OK && hardwareSignal(14) == nil)
    }

    @Test func fromOneKindToTheOther() {
        claimOutput(bit(18), high: bit(18))
        #expect(ph_pwm(18, Self.ms, Self.ms / 4, Self.software) == PH_OK)
        #expect(ph_pwm_kind(18) == Self.software && hardwareSignal(18) == nil)
        #expect(ph_pwm(18, Self.ms, Self.ms / 2, Self.any) == PH_OK)
        #expect(ph_pwm_kind(18) == Self.software, "a running one stays what it is")
        #expect(ph_pwm(18, Self.ms, Self.ms / 2, Self.hardware) == PH_OK)
        #expect(ph_pwm_kind(18) == Self.hardware && hardwareSignal(18) != nil)
        #expect(ph_pwm(18, Self.ms, Self.ms / 2, Self.software) == PH_OK)
        #expect(ph_pwm_kind(18) == Self.software && hardwareSignal(18) == nil)
        #expect(ph_pwm_stop(bit(18)) == PH_OK)
        #expect(look()[18].output == 1 && look()[18].level == 1)
    }

    @Test func manyPinsAtOnce() async {
        let pins = [4, 5, 6, 17, 22, 23, 24, 25, 26, 27]
        let heard = pins.map { _ in Heard() }
        for (pin, heard) in zip(pins, heard) {
            claimOutput(bit(pin))
            #expect(ph_watch(bit(pin), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
            #expect(ph_pwm(Int32(pin), UInt64(pin) * Self.ms, UInt64(pin) * Self.ms / 4, Self.any) == PH_OK)
        }
        for (pin, heard) in zip(pins, heard) {
            #expect(await heard.wait(for: 8))
            let (pulses, cycles) = measure(heard), wanted = UInt64(pin) * Self.ms / 4
            #expect(pulses.allSatisfy { $0 >= wanted - 10_000 } && middle(pulses) < wanted + 500_000, "GPIO \(pin): \(pulses), not \(wanted)")
            #expect(middle(cycles) > wanted * 4 - 500_000 && middle(cycles) < wanted * 4 + 500_000, "GPIO \(pin): \(cycles), not \(wanted * 4)")
        }
        #expect(ph_release(pins.reduce(0) { $0 | 1 << UInt32($1) }) == PH_OK)
    }

    @Test(arguments: [18, 17]) func theDriverEndsAndComesBack(pin: Int) async {
        claimOutput(bit(pin))
        #expect(ph_pwm(Int32(pin), Self.ms, Self.ms / 2, Self.any) == PH_OK)
        sim_restart_driver()
        #expect(ph_write(bit(4), 0) == PH_NO_DRIVER)
        #expect(ph_pwm_kind(Int32(pin)) == 0)
        #expect(ph_pwm(Int32(pin), Self.ms, Self.ms / 2, Self.any) == PH_NOT_CLAIMED)
        let heard = Heard()
        claimOutput(bit(pin))
        #expect(ph_watch(bit(pin), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        #expect(ph_pwm(Int32(pin), Self.ms, Self.ms / 2, Self.any) == PH_OK)
        if pin == 18 { #expect(hardwareSignal(18) != nil) } else { #expect(await heard.wait(for: 4)) }
        #expect(ph_unwatch(bit(pin)) == PH_OK)
    }

    /// An LED that a button switches: the handler runs on the library's own thread.
    @Test func fromInsideAHandler() async {
        claimOutput(bit(17))
        #expect(ph_claim(bit(27)) == PH_OK)
        let handler: ph_edge_handler = { events, _, _ in
            _ = events![0].level == 1 ? ph_pwm(17, 1_000_000, 500_000, 0) : ph_release(1 << 17)
        }
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, handler, nil) == PH_OK)
        sim_drive(27, 1)
        for _ in 0..<2000 where ph_pwm_kind(17) == 0 { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(ph_pwm_kind(17) == Self.software)
        sim_drive(27, 0)
        for _ in 0..<2000 where look()[17].holder != UInt8(kPinFree) { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(look()[17].holder == UInt8(kPinFree))
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    // MARK: When the driver refuses, everything goes on as it was

    @Test(arguments: [0, 1, 2]) func aRefusedCallEndsNothing(call: Int) async {
        let heard = Heard()
        claimOutput(bit(17, 18))
        #expect(ph_pwm(17, 4 * Self.ms, Self.ms, Self.any) == PH_OK)
        #expect(ph_pwm(18, 4 * Self.ms, Self.ms, Self.any) == PH_OK)
        let pins = bit(17, 18, 22)      // nobody has claimed 22
        #expect((call == 0 ? ph_set_up(pins, 1, 0, 0) : call == 1 ? ph_put_back(pins) : ph_release(pins)) == PH_NOT_CLAIMED)
        #expect(ph_pwm_kind(17) == Self.software && ph_pwm_kind(18) == Self.hardware && hardwareSignal(18) != nil)
        // The driver may also refuse what the library expects to work.
        sim_fail_call(kHeaderGPIOService, UInt32([kGPIOSetUp, kGPIOPutBack, kGPIORelease][call]), kIOReturnNotPrivileged, false)
        #expect((call == 0 ? ph_set_up(bit(17, 18), 1, 0, 0) : call == 1 ? ph_put_back(bit(17, 18)) : ph_release(bit(17, 18))) == PH_NOT_ALLOWED)
        #expect(ph_pwm_kind(17) == Self.software && ph_pwm_kind(18) == Self.hardware && hardwareSignal(18) != nil)
        #expect(ph_watch(bit(17), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        #expect(await heard.wait(for: 6), "the pulses do not go on")
        #expect(ph_unwatch(bit(17)) == PH_OK)
        #expect(ph_pwm_stop(bit(17, 18)) == PH_OK)
        #expect(hardwareSignal(18) == nil && look()[17].level == 0 && look()[18].level == 0)
    }

    @Test func aStopThatFailedCanBeRepeated() {
        claimOutput(bit(17, 18))
        #expect(ph_pwm(18, Self.ms, 1000, Self.any) == PH_OK)
        sim_fail_call(kHeaderPWMService, UInt32(kPWMStop), kIOReturnError, false)
        #expect(ph_pwm_stop(bit(18)) == PH_FAILED && ph_pwm_kind(18) == Self.hardware)
        #expect(ph_pwm_stop(bit(18)) == PH_OK && hardwareSignal(18) == nil && ph_pwm_kind(18) == 0)
        #expect(ph_pwm(17, Self.ms, 0, Self.any) == PH_OK)
        sim_fail_call(kHeaderGPIOService, UInt32(kGPIOSetUp), kIOReturnError, false)
        #expect(ph_pwm_stop(bit(17)) == PH_FAILED && ph_pwm_kind(17) == Self.software)
        #expect(ph_pwm_stop(bit(17)) == PH_OK && ph_pwm_kind(17) == 0)
    }

    @Test func softwareGoesOnIfTheHardwareRefuses() async {
        let heard = Heard()
        claimOutput(bit(18), high: bit(18))
        #expect(ph_pwm(18, 4 * Self.ms, Self.ms, Self.software) == PH_OK)
        sim_fail_call(kHeaderPWMService, UInt32(kPWMSet), kIOReturnExclusiveAccess, false)
        #expect(ph_pwm(18, 4 * Self.ms, Self.ms, Self.hardware) == PH_BUSY)
        #expect(ph_pwm_kind(18) == Self.software)
        #expect(ph_watch(bit(18), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        #expect(await heard.wait(for: 6))
        #expect(ph_unwatch(bit(18)) == PH_OK)
        #expect(ph_pwm_stop(bit(18)) == PH_OK && look()[18].level == 1)
    }

    /// If the signal is not to be had, software makes it.
    @Test func anyFallsBackToSoftware() {
        claimOutput(bit(18))
        sim_fail_call(kHeaderPWMService, UInt32(kPWMSet), kIOReturnExclusiveAccess, false)
        #expect(ph_pwm(18, 4 * Self.ms, Self.ms, Self.any) == PH_OK && ph_pwm_kind(18) == Self.software)
    }

    /// The driver has the pins, but no PWM.
    @Test func aDriverWithoutPWM() async {
        sim_pwm_away(true)
        claimOutput(bit(12))
        #expect(ph_pwm(12, 4 * Self.ms, Self.ms, Self.hardware) == PH_UNSUPPORTED && ph_pwm_kind(12) == 0)
        #expect(ph_write(bit(12), bit(12)) == PH_OK && look()[12].level == 1, "the claim is still there")
        #expect(ph_pwm(12, 4 * Self.ms, Self.ms, Self.any) == PH_OK && ph_pwm_kind(12) == Self.software)
        #expect(ph_pwm(12, 4 * Self.ms, Self.ms, Self.hardware) == PH_UNSUPPORTED && ph_pwm_kind(12) == Self.software, "what runs goes on")
        #expect(ph_pwm_stop(bit(12)) == PH_OK && look()[12].level == 1)
        sim_driver_away(true)
        #expect(ph_pwm(12, 4 * Self.ms, Self.ms, Self.hardware) == PH_NO_DRIVER)
        sim_driver_away(false)
    }

    /// It is there, as a signal runs, and comes back.
    @Test func pwmIsAwayForAMoment() {
        claimOutput(bit(12))
        #expect(ph_pwm(12, 4 * Self.ms, Self.ms, Self.any) == PH_OK && ph_pwm_kind(12) == Self.hardware)
        sim_pwm_away(true)
        #expect(ph_pwm(12, 4 * Self.ms, 2 * Self.ms, Self.any) == PH_NO_DRIVER && ph_pwm(12, 4 * Self.ms, 2 * Self.ms, Self.hardware) == PH_NO_DRIVER)
        sim_pwm_away(false)
        #expect(ph_pwm(12, 4 * Self.ms, 2 * Self.ms, Self.any) == PH_OK && hardwareSignal(12)?.pulse == 2 * Self.ms)
    }

    /// As the driver does it: the level can be read from the first signal until the claim ends.
    @Test func theInputStaysOnAfterTheSignal() {
        #expect(look()[18].blind == 1 && ph_claim(bit(18)) == PH_OK && look()[18].blind == 1)
        #expect(ph_pwm(18, 4 * Self.ms, Self.ms, Self.hardware) == PH_OK && look()[18].blind == 0)
        #expect(ph_pwm_stop(bit(18)) == PH_OK && look()[18].blind == 0 && look()[18].function == 31)
        #expect(ph_release(bit(18)) == PH_OK && look()[18].blind == 1)
    }

    @Test func anInputStaysAnInputThroughBothKinds() {
        #expect(ph_claim(bit(18)) == PH_OK)
        #expect(ph_set_up(bit(18), Int32(kGPIOInput), Int32(kGPIOPullUp), 0) == PH_OK)
        #expect(ph_pwm(18, Self.ms, 1000, Self.software) == PH_OK)
        #expect(ph_pwm(18, Self.ms, 1000, Self.hardware) == PH_OK)
        #expect(ph_pwm_stop(bit(18)) == PH_OK)
        #expect(look()[18].output == 0 && look()[18].pull == UInt8(kGPIOPullUp) && hardwareSignal(18) == nil)
        #expect(ph_pwm(18, Self.ms, 1000, Self.hardware) == PH_OK)
        #expect(ph_pwm(18, Self.ms, 1000, Self.software) == PH_OK)
        #expect(ph_pwm_stop(bit(18)) == PH_OK)
        #expect(look()[18].output == 0 && look()[18].pull == UInt8(kGPIOPullUp))
    }

    @Test func aLevelWrittenDuringTheHardwaresIsForAfterwards() {
        claimOutput(bit(18))
        #expect(ph_pwm(18, Self.ms, 0, Self.hardware) == PH_OK)
        #expect(ph_write(bit(18), bit(18)) == PH_OK)
        #expect(ph_pwm(18, Self.ms, 0, Self.software) == PH_OK)
        #expect(ph_pwm(18, Self.ms, 0, Self.hardware) == PH_OK)
        #expect(ph_pwm_stop(bit(18)) == PH_OK)
        #expect(look()[18].output == 1 && look()[18].level == 1)
    }

    // MARK: At the same time, or when the driver ends

    /// The first call after it is one for PWM: it must not take the pin again for a connection of its own.
    @Test(arguments: [true, false]) func pwmIsTheFirstToNoticeThatTheDriverEnded(before: Bool) {
        claimOutput(bit(18))
        if before { #expect(ph_pwm(18, Self.ms, 1000, Self.any) == PH_OK) }
        sim_restart_driver()
        #expect(ph_pwm(18, Self.ms, 1000, Self.any) == PH_NO_DRIVER)
        #expect(hardwareSignal(18) == nil && look()[18].holder == UInt8(kPinFree) && ph_pwm_kind(18) == 0)
        #expect(ph_pwm(18, Self.ms, 1000, Self.any) == PH_NOT_CLAIMED)
        claimOutput(bit(18))
        #expect(ph_pwm(18, Self.ms, 1000, Self.any) == PH_OK && hardwareSignal(18) != nil)
        #expect(ph_release(bit(18)) == PH_OK)
        #expect(hardwareSignal(18) == nil && look()[18].holder == UInt8(kPinFree))
    }

    /// Each service can end by itself.
    @Test(arguments: [false, true]) func onlyPWMsServiceEnds(changes: Bool) {
        claimOutput(bit(18), high: bit(18))
        #expect(ph_pwm(18, Self.ms, 1000, Self.any) == PH_OK)
        sim_restart_service(kHeaderPWMService)
        #expect(hardwareSignal(18) == nil)
        if changes {
            #expect(ph_pwm(18, Self.ms, 2000, Self.any) == PH_OK)
            #expect(hardwareSignal(18)?.pulse == 2000)
        }
        #expect(ph_pwm_stop(bit(18)) == PH_OK)
        #expect(ph_pwm_kind(18) == 0 && hardwareSignal(18) == nil && look()[18].output == 1 && look()[18].level == 1)
        #expect(ph_write(bit(18), 0) == PH_OK, "the claim is still there")
    }

    @Test(arguments: [false, true]) func onlyGPIOsServiceEnds(stops: Bool) {
        claimOutput(bit(18))
        #expect(ph_pwm(18, Self.ms, 1000, Self.any) == PH_OK)
        sim_restart_service(kHeaderGPIOService)
        #expect((stops ? ph_pwm_stop(bit(18)) : ph_pwm(18, Self.ms, 2000, Self.any)) == PH_NO_DRIVER)
        #expect(ph_pwm_kind(18) == 0 && hardwareSignal(18) == nil && look()[18].holder == UInt8(kPinFree))
        claimOutput(bit(18))
        #expect(ph_pwm(18, Self.ms, 1000, Self.any) == PH_OK && hardwareSignal(18) != nil)
    }

    @Test func theDriverEndsRightAfterTheSignalBegan() {
        claimOutput(bit(18))
        sim_at_call(kHeaderPWMService, UInt32(kPWMSet), true) {
            sim_restart_driver()
            var levels: UInt32 = 0
            _ = ph_read(&levels)        // finds out, as another thread might
        }
        #expect(ph_pwm(18, Self.ms, 1000, Self.any) == PH_NO_DRIVER)
        #expect(ph_pwm_kind(18) == 0 && hardwareSignal(18) == nil)
    }

    /// Whichever comes first, the written level is the one afterwards, and none disturbs the signal.
    @Test(arguments: [false, true]) func writingWhilePWMStartsOrStops(stops: Bool) async {
        written.set(false)
        claimOutput(bit(17))
        if stops { #expect(ph_pwm(17, Self.ms, 0, Self.any) == PH_OK) }
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOSetUp), false) {
            _ = onAnotherThread { written.set(ph_write(1 << 17, 1 << 17) == PH_OK) }
            written.wait(milliseconds: 50)
        }
        if !stops {
            #expect(ph_pwm(17, Self.ms, 0, Self.any) == PH_OK)
            #expect(written.wait())
            try? await Task.sleep(for: .milliseconds(20))
            #expect(look()[17].level == 0, "the write reached the pin")
        }
        #expect(ph_pwm_stop(bit(17)) == PH_OK)
        #expect(written.wait())
        #expect(look()[17].level == 1, "the write is lost")
    }

    // MARK: Pulses

    @Test func highAllTheTimeHasNoGap() async {
        let heard = Heard()
        claimOutput(bit(17, 18), high: bit(17, 18))
        #expect(ph_watch(bit(17), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        #expect(ph_pwm(17, Self.ms, Self.ms, Self.any) == PH_OK)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(heard.levels.isEmpty)
        #expect(ph_unwatch(bit(17)) == PH_OK)
    }

    /// While the thread is waiting for the edge of another pin.
    @Test func theFirstPulseIsWhole() async throws {
        claimOutput(bit(17, 22))
        #expect(ph_pwm(22, 2 * Self.ms, Self.ms, Self.any) == PH_OK)
        var firsts: [UInt64] = []
        for round in 0..<60 {
            let heard = Heard()
            #expect(ph_watch(bit(17), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
            usleep(UInt32(round * 37 % 1000))
            #expect(ph_pwm(17, Self.ms, 700_000, Self.any) == PH_OK)
            try #require(await heard.wait(for: 2))
            #expect(ph_unwatch(bit(17)) == PH_OK)
            #expect(ph_pwm_stop(bit(17)) == PH_OK)
            firsts.append(try #require(measure(heard).pulses.first))
        }
        #expect(firsts.allSatisfy { $0 >= 690_000 }, "\(firsts)")
    }

    /// As when somebody stops the program for a moment, or macOS is very busy: a servo must not get a pulse that is too short.
    @Test func aLateThreadCutsNoPulse() async throws {
        let heard = Heard()
        claimOutput(bit(17))
        #expect(ph_watch(bit(17), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        #expect(ph_pwm(17, 5 * Self.ms, 1_500_000, Self.any) == PH_OK)
        for round in 0..<40 {
            sim_at_call(kHeaderGPIOService, UInt32(kGPIOWrite), false) { usleep(UInt32.random(in: 3000...6000)) }
            usleep(UInt32(8000 + round * 71))
        }
        #expect(ph_unwatch(bit(17)) == PH_OK)
        let (pulses, _) = measure(heard)
        try #require(pulses.count > 40)
        #expect(pulses.allSatisfy { $0 >= 1_490_000 }, "\(pulses.sorted().prefix(10))")
    }

    /// The driver's call that raises the pin takes its time.
    @Test func aPulseIsCountedFromItsRise() async {
        let heard = Heard()
        claimOutput(bit(17))
        sim_slow_writes(400_000, 0)
        #expect(ph_watch(bit(17), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        #expect(ph_pwm(17, 5 * Self.ms, Self.ms, Self.any) == PH_OK)
        #expect(await heard.wait(for: 20))
        #expect(ph_unwatch(bit(17)) == PH_OK)
        #expect(measure(heard).pulses.allSatisfy { $0 >= 990_000 }, "\(measure(heard).pulses)")
    }

    /// More than this Mac can do: the signals get slower, but the library still answers.
    @Test(arguments: [40_000, 200_000] as [UInt64], 0..<3) func tooMuchCanBeStopped(eachWrite: UInt64, round: Int) {
        let list = [4, 5, 6, 12, 13, 16, 17, 22, 23, 24], pins = list.reduce(0) { $0 | bit($1) }
        claimOutput(pins)
        sim_slow_writes(eachWrite, eachWrite)
        let done = onAnotherThread {
            // One after the other, so that they are out of step and some edge is always due.
            for (index, pin) in list.enumerated() {
                _ = ph_pwm(Int32(pin), 100_000 + UInt64(pin) * 1370, 50_000, 2)
                usleep(UInt32(150 + index * 37))
            }
            for _ in 0..<40 {
                _ = ph_pwm_kind(17)
                usleep(1000)
            }
            _ = ph_pwm_stop(pins)
        }
        let isDone = done.wait(milliseconds: 1000)      // it takes a tenth of that
        sim_slow_writes(0, 0)       // so that a library that hangs does not hold up the other tests
        #expect(isDone)
        #expect(done.wait(milliseconds: 5000) && ph_pwm_kind(17) == 0)
    }
} }
