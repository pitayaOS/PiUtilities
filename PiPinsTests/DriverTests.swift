// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import PiPins
import Synchronization
import Testing

extension PinTests { @Suite struct DriverTests {
    init() { sim_start() }

    /// As in every wiring diagram.
    @Test func theHeader() {
        let places = HeaderPlace.all
        #expect(places.count == 40 && places[0] == .power3V3 && places[1] == .power5V && places[5] == .ground && places[10] == .pin(17) && places[39] == .pin(21))
        #expect(Set(places.compactMap { if case .pin(let number) = $0 { number } else { nil } }) == Set(0..<28))
        #expect(places.count { $0 == .ground } == 8 && places.count { $0 == .power3V3 } == 2 && places.count { $0 == .power5V } == 2)
    }

    @Test func withoutTheDriver() async throws {
        sim_driver_away(true)
        #expect(error { try OutputPin(17) } == .noDriver)
        #expect(error { try PinStatus.all() } == .noDriver)
        #expect(error { try I2CDevice(address: 0x76) } == .noDriver)
        sim_driver_away(false)
        let led = try OutputPin(17)
        try led.turnOn()
        sim_end()
        #expect("\(PinError.noDriver)".contains("not a Raspberry Pi"))
        #expect(error { try led.turnOff() } == .lost)
        #expect(error { try OutputPin(17) } == .noDriver)
    }

    /// Whichever call is the first to notice.
    @Test func whatIsLostStaysLost() throws {
        let button = try InputPin(button: 27), led = try OutputPin(17), lights = try OutputPins([5, 6])
        sim_restart_driver()
        _ = try PinStatus.all()
        #expect(error { try button.isOn } == .lost, "a level of a pin that is not ours is worth nothing")
        #expect(error { try led.turnOn() } == .lost && !led.isOn)
        #expect(error { try led.dim(to: 0.5) } == .lost)
        #expect(error { try lights.turn(on: [5]) } == .lost)
    }

    @Test func theOldObjectCannotTouchTheNewOnesPin() async throws {
        var old: OutputPin? = try OutputPin(17), oldButton: InputPin? = try InputPin(button: 27)
        sim_restart_driver()
        let new = try OutputPin(17), button = try InputPin(button: 27), changes = button.changes(for: .seconds(2))
        #expect(error { try old?.turnOn() } == .lost)
        #expect(try status(17).isHigh == false && !new.isOn)
        (old, oldButton) = (nil, nil)
        #expect(oldButton == nil && old == nil)
        #expect(try status(17).holder == .thisProgram && status(27).holder == .thisProgram)
        sim_drive(27, 0)
        #expect(try await changes.first(1).map(\.isOn) == [true], "its watch goes on")
    }

    /// Nobody calls anything meanwhile: the news comes from the driver.
    @Test(arguments: [false, true]) func aWaitingLoopHearsThatTheDriverEnded(isAway: Bool) async throws {
        let pin = try InputPin(5, pull: .up), one = pin.changes(), two = pin.changes(for: .seconds(5))
        let first = Task { try await one.first(1) }, second = Task { try await two.first(1) }
        await pause(20)
        let start = ContinuousClock.now
        if isAway { sim_driver_away(true) } else { sim_restart_driver() }
        for task in [first, second] {
            do {
                _ = try await task.value
                Issue.record("the loop ended without an error")
            } catch {
                #expect(error as? PinError == .lost)
            }
        }
        #expect(ContinuousClock.now - start < .milliseconds(500))
        #expect(error { try pin.isOn } == .lost)
        do {
            _ = try await pin.changes().first(1)
            Issue.record("a lost pin can be listened to")
        } catch {
            #expect(error as? PinError == .lost)
        }
    }

    @Test func theDriverRestartsAllTheTime() async throws {
        let stop = Atomic(false), stopped = Atomic(0)
        Thread.detachNewThread {
            var level: Int32 = 0
            while !stop.load(ordering: .relaxed) {
                level ^= 1
                sim_drive(27, level)
                usleep(20)
            }
            stopped.add(1, ordering: .relaxed)
        }
        Thread.detachNewThread {
            while !stop.load(ordering: .relaxed) {
                usleep(3000)
                sim_restart_driver()
            }
            stopped.add(1, ordering: .relaxed)
        }
        let unexpected = await withTaskGroup(of: [String].self) { group in
            for _ in 0..<8 {
                group.addTask {
                    var unexpected: [String] = []
                    for round in 0..<100 {
                        do {
                            let pin = try InputPin(27, pull: .down), changes = pin.changes(for: .milliseconds(1))
                            let task = Task { for try await _ in changes {} }
                            if round % 2 == 0 { task.cancel() }
                            _ = try pin.isOn
                            _ = await task.result
                        } catch {
                            if ![.lost, .noDriver, .inUse(pin: 27, by: .thisProgram)].contains(error as? PinError) { unexpected.append("\(error)") }
                        }
                    }
                    return unexpected
                }
            }
            return await group.reduce([], +)
        }
        #expect(unexpected.isEmpty)
        stop.store(true, ordering: .relaxed)
        #expect(await eventually { stopped.load(ordering: .relaxed) == 2 })
        #expect(await eventually { (try? InputPin(27, pull: .down)) != nil }, "nobody has the pin afterwards")
    }
} }
