// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import PiPins
import Testing

extension PinTests { @Suite struct SensorTests {
    init() { sim_start() }

    private func failure<Result: Sendable>(of measure: () async throws -> Result) async -> PinError? {
        do {
            _ = try await measure()
            return nil
        } catch {
            return error as? PinError
        }
    }
    private func celsius(_ line: OneWireBus, _ sensor: OneWireBus.Sensor? = nil) async throws -> Double {
        try await line.temperature(of: sensor).converted(to: .celsius).value
    }

    // MARK: 1-Wire

    /// The sheet's own table of temperatures.
    @Test(arguments: [(0x07D0, 125), (0x0550, 85), (0x0191, 25.0625), (0x00A2, 10.125), (0x0008, 0.5), (0, 0), (0xFFF8, -0.5), (0xFF5E, -10.125), (0xFE6F, -25.0625), (0xFC90, -55)] as [(Int, Double)])
    func temperatures(raw: Int, degrees: Double) async throws {
        let model = LineModel(4, ThermometerModel(1))
        model.sensors[0].raw = raw
        let line = try OneWireBus()
        #expect(try await celsius(line) == degrees)
        #expect(model.sensors[0].conversions == (degrees == 85 ? 2 : 1), "85 is also what it says after its power was off")
    }

    @Test func itsPowerWentOffForAMoment() async throws {
        let model = LineModel(4, ThermometerModel(1))
        model.sensors[0].falters = 1
        #expect(try await celsius(try OneWireBus(4)) == 25.0625)
        withExtendedLifetime(model) {}
    }

    /// With less than 12 bits the lowest ones mean nothing.
    @Test(arguments: [(0x7F, 0x0197, 25.4375), (0x5F, 0x0197, 25.375), (0x3F, 0x0197, 25.25), (0x1F, 0x0197, 25), (0x1F, 0xFE69, -25.5)] as [(UInt8, Int, Double)])
    func resolutions(setting: UInt8, raw: Int, degrees: Double) async throws {
        let model = LineModel(4, ThermometerModel(1))
        (model.sensors[0].memory[4], model.sensors[0].raw) = (setting, raw)
        #expect(try await celsius(try OneWireBus(4)) == degrees)
        withExtendedLifetime(model) {}
    }

    /// A DS1825 and a MAX31850 have the same number for their kind.
    @Test func noThermocouples() async throws {
        let model = LineModel(4, ThermometerModel(1, kind: 0x3B)), line = try OneWireBus(4)
        #expect(try await celsius(line) == 25.0625)
        model.sensors[0].memory[4] = 0xFF
        guard case .notPossible(let why) = await failure(of: { try await line.temperature() }) else { Issue.record("a wrong format"); return }
        #expect(why.contains("thermocouples"))
    }

    /// A DS18S20 counts in halves, and says how far it is to the next one.
    @Test(arguments: [(0x0032, 12, 16, 25), (0x0033, 4, 16, 25.5), (0xFFCE, 12, 16, -25), (0xFFCD, 4, 16, -25.5), (0x0032, 0, 0, 25)] as [(Int, UInt8, UInt8, Double)])
    func anotherKind(raw: Int, left: UInt8, all: UInt8, degrees: Double) async throws {
        let model = LineModel(4, ThermometerModel(1, kind: 0x10))
        model.sensors[0].raw = raw
        (model.sensors[0].memory[6], model.sensors[0].memory[7]) = (left, all)
        #expect(try await celsius(try OneWireBus(4)) == degrees)
        withExtendedLifetime(model) {}
    }

    @Test func several() async throws {
        let model = LineModel(22, ThermometerModel(1), ThermometerModel(2), ThermometerModel(0x81), ThermometerModel(3, kind: 0x01))
        for (place, sensor) in model.sensors.enumerated() { sensor.raw = 16 * (20 + place) }
        let line = try OneWireBus(22), found = try await line.sensors()
        #expect(Set(found.map(\.description)) == ["28-000000000001", "28-000000000002", "28-000000000081", "01-000000000003"] && found.count == 4)
        for (place, name) in ["28-000000000001", "28-000000000002", "28-000000000081"].enumerated() {
            #expect(try await celsius(line, OneWireBus.Sensor(name)) == Double(20 + place))
        }
        #expect(model.sensors.map(\.conversions) == [1, 1, 1, 0])
        guard case .notPossible(let which) = await failure(of: { try await line.temperature() }) else { Issue.record("somebody was chosen"); return }
        #expect(which.contains("4 sensors"))
        guard case .notPossible = await failure(of: { try await line.temperature(of: OneWireBus.Sensor("01-000000000003")) }) else { Issue.record("no thermometer"); return }
        guard case .noSensor = await failure(of: { try await line.temperature(of: OneWireBus.Sensor("28-000000000007")) }) else { Issue.record("it is not there"); return }
    }

    /// Noise, and a sensor that is pulled out in the middle: nobody is in the list who does not exist.
    @Test func troubleInASearch() async throws {
        let model = LineModel(4, ThermometerModel(1), ThermometerModel(2)), line = try OneWireBus(4)
        model.sensors[0].noise = 3
        #expect(Set(try await line.sensors().map(\.description)) == ["28-000000000001", "28-000000000002"])
        for sensor in model.sensors { sensor.noise = 1000 }
        guard case .transferFailed(let why) = await failure(of: { try await line.sensors() }) else { Issue.record("a list out of noise"); return }
        #expect(why.contains("disturbed"))
        for sensor in model.sensors { sensor.noise = 0 }
        for place in 0..<64 {
            (model.sensors[1].leavesAt, model.sensors[1].isThere) = (place, true)
            let found = try await line.sensors().map(\.description)
            #expect(found.contains("28-000000000001") && Set(found).isSubset(of: ["28-000000000001", "28-000000000002"]) && Set(found).count == found.count, "pulled out at \(place)")
        }
    }

    @Test func names() throws {
        let sensor = try #require(OneWireBus.Sensor("28-0000012345ab"))
        #expect(sensor.description == "28-0000012345ab" && sensor.kind == 0x28)
        #expect(OneWireBus.Sensor("28-0000012345AB") == sensor)
        for wrong in ["", "28", "28-", "28-12345ab", "2-00000012345ab", "28-0000012345ag", "28-0000012345ab-", "+8-0000012345ab", "28 0000012345ab"] {
            #expect(OneWireBus.Sensor(wrong) == nil, "\(wrong)")
        }
    }

    @Test func nobody() async throws {
        let line = try OneWireBus(4)
        #expect(try await line.sensors().isEmpty)
        guard case .noSensor(let why) = await failure(of: { try await line.temperature() }) else { Issue.record("a temperature from nobody"); return }
        #expect(why.contains("resistor"))
    }

    /// Wherever macOS is too late, whether the sensor has got it or not: the temperature is right all the same.
    @Test(arguments: [true, false]) func lateAnywhere(arrives: Bool) async throws {
        let model = LineModel(4, ThermometerModel(1), ThermometerModel(2)), line = try OneWireBus(4)
        model.sensors[1].raw = 0x0550
        let sensor = try #require(OneWireBus.Sensor("28-000000000001"))
        var before = sim_timed_pieces()
        #expect(try await celsius(line, sensor) == 25.0625)
        let count = UInt32(sim_timed_pieces() - before)
        #expect(count > 300)
        for place in 0..<count {
            // An old value that would be taken for a new one is seen.
            model.sensors[0].raw = Int(place) + 1
            sim_timed_trouble(Int32(kTimedLate), place, 1, arrives)
            #expect(try await celsius(line, sensor) == Double(place + 1) / 16, "late at \(place)")
        }
        before = sim_timed_pieces()
        _ = try await line.sensors()
        for place in 0..<UInt32(sim_timed_pieces() - before) {
            sim_timed_trouble(Int32(kTimedLate), place, 1, arrives)
            #expect(try await line.sensors().count == 2, "late at \(place)")
        }
    }

    @Test func alwaysLateOrLow() async throws {
        let model = LineModel(4, ThermometerModel(1)), line = try OneWireBus(4)
        sim_timed_trouble(Int32(kTimedLate), 0, 100_000, true)
        for limit in [Duration.zero, .milliseconds(200)] {
            let time = await ContinuousClock().measure { #expect(await failure(of: { try await line.temperature(within: limit) }) == .tooBusy) }
            #expect(time >= limit && time < limit + .milliseconds(500))
        }
        #expect(await failure(of: { try await line.sensors(within: .zero) }) == .tooBusy)
        #expect(PinError.tooBusy.description.contains("too busy"))
        sim_timed_trouble(Int32(kTimedStuck), 0, 100_000, true)
        guard case .transferFailed(let low) = await failure(of: { try await line.temperature() }) else { Issue.record("a value from a line that stays low"); return }
        #expect(low.contains("4.7"))
        sim_timed_trouble(Int32(kTimedDone), 0, 0, true)
        #expect(try await celsius(line) == 25.0625)
        withExtendedLifetime(model) {}
    }

    @Test func whatASensorCanDoWrong() async throws {
        let sensor = ThermometerModel(1), model = LineModel(4, sensor), line = try OneWireBus(4)
        (sensor.deaf, sensor.spoiled) = (3, 3)
        #expect(try await celsius(line) == 25.0625, "it is asked again")
        // Nobody knows whether it has begun if macOS was too late each time that it looked.
        (sensor.raw, sensor.deaf) = (0x0320, 1)
        let only = OneWireBus.Sensor("28-000000000001")
        sim_timed_trouble(Int32(kTimedLate), 170, 10, true)
        #expect(try await celsius(line, only) == 50, "and not the old value")
        sensor.deaf = 100
        guard case .transferFailed(let deaf) = await failure(of: { try await line.temperature() }) else { Issue.record("an old value"); return }
        #expect(deaf.contains("does not begin"))
        (sensor.deaf, sensor.spoiled) = (0, 100)
        guard case .transferFailed(let disturbed) = await failure(of: { try await line.temperature() }) else { Issue.record("a wrong checksum"); return }
        #expect(disturbed.contains("disturbed"))
        (sensor.spoiled, sensor.isSilent) = (0, true)
        guard case .transferFailed = await failure(of: { try await line.temperature() }) else { Issue.record("nothing but zeros"); return }
        (sensor.isSilent, sensor.takes) = (false, 1_000_000)
        guard case .transferFailed(let slow) = await failure(of: { try await line.temperature() }) else { Issue.record("it was not done"); return }
        #expect(slow.contains("does not finish"))
        (sensor.takes, sensor.hasPower) = (2, false)
        guard case .notPossible(let power) = await failure(of: { try await line.temperature() }) else { Issue.record("without power"); return }
        #expect(power.contains("VDD"))
        withExtendedLifetime(model) {}
    }

    @Test func thePinAndTheDriver() async throws {
        #expect(error(of: { try OneWireBus(28) }) == .notPossible("There is no GPIO 28. The header has GPIO 0 to 27."))
        do {
            let model = LineModel(4, ThermometerModel(1)), line = try OneWireBus(4)
            #expect(error(of: { try OneWireBus(4) }) == .inUse(pin: 4, by: .thisProgram))
            sim_restart_driver()
            #expect(await failure(of: { try await line.temperature() }) == .lost)
            withExtendedLifetime(model) {}
        }
        #expect(try status(4).holder == .nobody)
        sim_timed_away(true)
        let old = try OneWireBus(4), scales = try HX711(data: 5, clock: 6)
        sim_drive(5, 0)
        for failure in [await failure(of: { try await old.sensors() }), await failure(of: { try await scales.value() })] {
            guard case .notPossible(let why) = failure else { Issue.record("an old driver: \(String(describing: failure))"); return }
            #expect(why.contains("1.5.0"))
        }
    }

    // MARK: HX711

    @Test(arguments: [(HX711.Input.a128, 0x123456), (.b32, 0xFEDCBA - 0x1000000), (.a64, 0x777)]) func eachInput(input: HX711.Input, value: Int) async throws {
        let model = ScalesModel(data: 5, clock: 6), scales = try HX711(data: 5, clock: 6, input: input)
        for _ in 0..<6 { #expect(try await scales.value() == value) }
        #expect(model.state.withLock { $0.restarts <= 3 && $0.wrong == 0 }, "one at the beginning, and perhaps some on a busy Mac")
    }

    @Test func theMiddleOne() async throws {
        let model = ScalesModel(data: 5, clock: 6), scales = try HX711(data: 5, clock: 6)
        #expect(try await scales.value(middleOf: 5) == 0x123456)
        // Again if a busy Mac was too late for one of them, as then it is gone.
        for _ in 0..<10 {
            let restarts = model.state.withLock { state in
                state.queue = [9000, 1000, 10, 1001, 9001]
                return state.restarts
            }
            let value = try await scales.value(middleOf: 5)
            guard model.state.withLock({ $0.restarts }) == restarts else { continue }
            #expect(value == 1001)
            break
        }
        guard case .notPossible = await failure(of: { try await scales.value(middleOf: 0) }) else { Issue.record("no value"); return }
        for word in [0x7FFFFF, 0x800000] as [UInt32] {
            model.state.withLock { $0.words[25] = word }
            guard case .transferFailed(let why) = await failure(of: { try await scales.value() }) else { Issue.record("beyond its range"); return }
            #expect(why.contains("range"))
        }
        model.state.withLock { $0.words[25] = 0x7FFFFE }
        #expect(try await scales.value() == 8_388_606)
    }

    /// Late at each pulse of what it reads, with another input than the one that it begins with.
    @Test func lateScales() async throws {
        let model = ScalesModel(data: 5, clock: 6), scales = try HX711(data: 5, clock: 6, input: .b32)
        #expect(try await scales.value() == 0xFEDCBA - 0x1000000)
        for place in 0..<UInt32(60) {
            sim_timed_trouble(Int32(kTimedLate), place, 1, place % 2 == 0)
            for _ in 0..<2 { #expect(try await scales.value() == 0xFEDCBA - 0x1000000, "late at \(place)") }
        }
        sim_timed_trouble(Int32(kTimedLate), 0, 100_000, true)
        for limit in [Duration.zero, .milliseconds(200)] {
            let time = await ContinuousClock().measure { #expect(await failure(of: { try await scales.value(within: limit) }) == .tooBusy) }
            #expect(time >= limit && time < limit + .milliseconds(500))
        }
        // Many in a row are no error as long as there is time.
        sim_timed_trouble(Int32(kTimedLate), 0, 30, true)
        #expect(try await scales.value() == 0xFEDCBA - 0x1000000)
        sim_timed_trouble(Int32(kTimedLate), 0, 1, true)
        #expect(await failure(of: { try await scales.value(within: .zero) }) == .tooBusy, "each one is told")
        #expect(try await scales.value() == 0xFEDCBA - 0x1000000)
        withExtendedLifetime(model) {}
    }

    /// Also in the word after a restart, whose pulses choose the input of the next one.
    @Test func lateAtTheBeginning() async throws {
        for place in 0..<UInt32(56) {
            let model = ScalesModel(data: 5, clock: 6), scales = try HX711(data: 5, clock: 6, input: .a64)
            sim_timed_trouble(Int32(kTimedLate), place, 1, place % 2 == 0)
            for _ in 0..<2 { #expect(try await scales.value() == 0x777, "late at \(place)") }
            withExtendedLifetime(model) {}
        }
    }

    /// A new value came while the old one was read, as there are 80 in a second: nobody knows of which one the bits are.
    @Test func overtaken() async throws {
        let model = ScalesModel(data: 5, clock: 6), scales = try HX711(data: 5, clock: 6)
        #expect(try await scales.value() == 0x123456)
        let restarts = model.state.withLock { $0.restarts }
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOTimed), false) { usleep(12_000) }
        #expect(try await scales.value() == 0x123456)
        #expect(model.state.withLock { $0.restarts } > restarts)
    }

    /// It measures channel A again, and does not say so. With 80 values in a second it is there again after 50 ms, and those may be over in part when somebody asks.
    @Test(arguments: [(HX711.Input.b32, 0xFEDCBA - 0x1000000), (.a64, 0x777)]) func itsPowerWasOff(input: HX711.Input, value: Int) async throws {
        let model = ScalesModel(data: 5, clock: 6), scales = try HX711(data: 5, clock: 6, input: input)
        #expect(try await scales.value() == value)
        for (off, wait) in [(400, 0), (50, 0), (50, 25), (50, 40), (50, 100)] {
            model.begin(after: off)
            await pause(wait)
            for _ in 0..<2 { #expect(try await scales.value() == value, "off for \(off) ms, asked after \(wait)") }
        }
    }

    /// With the real times of a board that is set to 80 values in a second.
    @Test func aFastBoard() async throws {
        let model = ScalesModel(data: 5, clock: 6)
        model.state.withLock { ($0.period, $0.settles) = (12, 50) }
        let scales = try HX711(data: 5, clock: 6, input: .b32)
        #expect(try await scales.value() == 0xFEDCBA - 0x1000000)
        for late in [0, 1, 4, 6, 8] as [UInt32] {
            // The first one is too old, and then some are late. The pauses between the tries may not make the next ones old again.
            await pause(300)
            sim_timed_trouble(Int32(kTimedLate), 78, late, true)
            let start = ContinuousClock.now
            #expect(try await scales.value() == 0xFEDCBA - 0x1000000)
            #expect(.now - start < .seconds(3), "\(late) late")
        }
        // Its power was off for a moment: two words are too old, and that is not macOS's fault. A busy Mac may be late by itself, so one of some has to do.
        var results: [PinError?] = []
        for _ in 0..<5 {
            _ = try await scales.value()
            model.begin()
            await pause(25)
            results.append(await failure(of: {
                let value = try await scales.value(within: .zero)
                #expect(value == 0xFEDCBA - 0x1000000)
            }))
        }
        #expect(results.contains(nil))
    }

    /// The limit is for each value, not for all of them together.
    @Test func manyValues() async throws {
        let model = ScalesModel(data: 5, clock: 6), scales = try HX711(data: 5, clock: 6)
        _ = try await scales.value()
        sim_timed_trouble(Int32(kTimedLate), 25 * 90 + 3, 1, true)
        #expect(try await scales.value(middleOf: 100, within: .milliseconds(200)) == 0x123456)
        #expect(sim_timed_pieces() > 25 * 100)
        withExtendedLifetime(model) {}
    }

    /// The driver has ended and is back, and somebody else has the pins before the old object notices: it says so, and does not move the clock of the new one.
    @Test func theNewOnesPinsAreNotTheOldOnes() async throws {
        for _ in 0..<20 {
            let model = ScalesModel(data: 5, clock: 6), old = try HX711(data: 5, clock: 6)
            _ = try await old.value()
            model.begin(after: 100)
            async let result = failure(of: { try await old.value() })
            await pause(20)
            sim_restart_driver()
            _ = try PinStatus.all()
            let new = try HX711(data: 5, clock: 6)
            #expect(try await new.value() == 0x123456)
            #expect(await result == .lost)
            withExtendedLifetime(model) {}
        }
    }

    /// The same in the last moment, when the word is there already.
    @Test func lostInTheLastMoment() async throws {
        let model = ScalesModel(data: 5, clock: 6), scales = try HX711(data: 5, clock: 6)
        _ = try await scales.value()
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOTimed), true) {
            sim_restart_driver()
            _ = try? OutputPin(17)
        }
        #expect(await failure(of: { try await scales.value() }) == .lost)
        withExtendedLifetime(model) {}
    }

    /// It waits two seconds for a chip that is not there, and the program's other pins do not wait with it.
    @Test func noChip() async throws {
        let scales = try HX711(data: 5, clock: 6), led = try OutputPin(17)
        async let result = failure(of: { try await scales.value() })
        await pause(50)
        var longest = Duration.zero
        for _ in 0..<100 {
            longest = max(longest, try SuspendingClock().measure { try led.toggle() })
            await pause(5)
        }
        #expect(longest < .milliseconds(100))
        guard case .noSensor(let why) = await result else { Issue.record("a value from nobody"); return }
        #expect(why.contains("GPIO 5"))
        sim_drive(5, 0)
        guard case .transferFailed(let noChip) = await failure(of: { try await scales.value() }) else { Issue.record("a pin that is always low"); return }
        #expect(noChip.contains("swapped"))
    }

    @Test func theDriverEndsWhileItWaits() async throws {
        let scales = try HX711(data: 5, clock: 6)
        async let result = failure(of: { try await scales.value() })
        await pause(100)
        sim_restart_driver()
        #expect(await result == .lost)
        #expect(error(of: { try HX711(data: 7, clock: 7) }) == .notPossible("At least one pin is needed, and each only once."))
    }
} }
