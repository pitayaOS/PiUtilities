// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import PiPins
import Synchronization
import Testing

private let edgesWereSwitched = Atomic(false)
private let theEnd = Mutex(SuspendingClock.now)
private let thePin = Mutex<InputPin?>(nil), theChanges = Mutex<PinChanges<InputPin.Change>?>(nil)

extension PinTests { @Suite struct InputTests {
    init() { sim_start() }

    @Test func aButton() async throws {
        sim_drive(27, 1)
        let button = try InputPin(button: 27), one = button.changes(), two = button.changes()
        #expect(try !button.isOn && status(27).pull == .up && !status(27).isOutput)
        // It bounces for 400 microseconds and is let go 20 milliseconds later.
        sim_play(27, [0, 200_000, 200_000, 20_000_000], [0, 1, 0, 1], 4)
        let first = try await one.first(2), second = try await two.first(2)
        #expect(first.map(\.isOn) == [true, false] && first.allSatisfy { $0.pin == 27 && !$0.isAfterGap })
        #expect(first == second, "every sequence gets every change")
        #expect((first[1].time - first[0].time) == .milliseconds(20) || abs((first[1].time - first[0].time) / .milliseconds(20) - 1) < 0.001)
    }

    @Test func levels() throws {
        let up = try InputPin(5, pull: .up), down = try InputPin(6, pull: .down), low = try InputPin(12, pull: .up, activeLow: true)
        #expect(try up.isOn && !down.isOn && !low.isOn)
        sim_drive(5, 0); sim_drive(6, 1); sim_drive(12, 0)
        #expect(try !up.isOn && down.isOn && low.isOn)
    }

    /// The driver takes the times, so a distance sensor can be measured with them. 5.83 ms there and back are one metre.
    @Test func timesAreTheDrivers() async throws {
        let echo = try InputPin(24, pull: .down), before = SuspendingClock.now, answers = echo.changes(for: .seconds(2))
        sim_play(24, [100_000, 5_830_904], [1, 0], 2)
        let edges = try await answers.first(2)
        #expect(edges.map(\.isOn) == [true, false])
        #expect(edges[0].time >= before && edges[1].time <= .now)
        #expect(abs((edges[1].time - edges[0].time) / .seconds(1) * 343 / 2 - 1) < 0.001)
    }

    @Test func listeningEndsWithItsTime() async throws {
        let pin = try InputPin(24, pull: .down)
        #expect(try await pin.changes(for: .milliseconds(30)).first(1).isEmpty)
        #expect(try await pin.changes(for: .zero).first(1).isEmpty)
        #expect(try await pin.changes(for: .seconds(-1)).first(1).isEmpty)
    }

    /// Nobody may make up an order: a rotary encoder would be counted wrongly.
    @Test func changesOfOneMomentComeTogether() async throws {
        let knob = try InputPins([13, 6], pull: .down), turns = knob.changes(for: .seconds(2))
        sim_drive_together(1 << 6 | 1 << 13, 1 << 6 | 1 << 13)
        sim_drive(13, 0)
        let found = try await turns.first(2)
        #expect(found.map { $0.map(\.pin) } == [[6, 13], [13]] && found[0].allSatisfy(\.isOn) && !found[1][0].isOn)
        #expect(try knob.pinsOn == [6])
    }

    @Test func aSlowLoopIsToldOfTheGap() async throws {
        let pin = try InputPin(5, pull: .down), slow = pin.changes(), quick = pin.changes(), seen = Atomic(0)
        let task = Task { for try await _ in quick { seen.add(1, ordering: .relaxed) } }
        for part in 1...5 {
            sim_play(5, [UInt64](repeating: 1000, count: 1000), (0..<1000).map { Int32(($0 + 1) % 2) }, 1000)
            #expect(await eventually { seen.load(ordering: .relaxed) == part * 1000 })
        }
        let gaps = try await slow.first(4096).map(\.isAfterGap)
        #expect(gaps.count == 4096 && gaps[0] && !gaps.dropFirst().contains(true))
        task.cancel()
    }

    /// The driver has a queue too, and it runs over when the C library's thread does not come round.
    @Test func gapsInTheDriverAreToldToo() async throws {
        let pin = try InputPin(5, pull: .down), changes = pin.changes()
        #expect(ph_claim(1 << 6) == PH_OK)
        #expect(ph_watch(1 << 6, Int32(kGPIOEdgesBoth), 0, 0, { _, _, _ in usleep(100_000) }, nil) == PH_OK)
        sim_drive(6, 0)
        usleep(20_000)
        sim_play(5, [UInt64](repeating: 1000, count: 5001), (0..<5001).map { Int32(($0 + 1) % 2) }, 5001)
        await pause(200)
        // 4096 changes, then the driver has found the level that it is at now, and then one more. The loop has room for 4096, so two are gone.
        sim_drive(5, 0)
        await pause(50)
        let gaps = try await changes.first(4096).map(\.isAfterGap)
        #expect(gaps.count == 4096)
        #expect(gaps.enumerated().filter(\.element).map(\.offset) == [0, 4094])
    }

    @Test func nobodyListensAnyMore() async throws {
        let pin = try InputPin(4, pull: .down)
        let task = Task { for try await _ in pin.changes() {} }
        await pause(20)
        task.cancel()
        _ = try? await task.value
        await pause(50)
        let again = pin.changes(for: .seconds(2))
        sim_drive(4, 1)
        let first = try await again.first(1)
        #expect(first.count == 1 && first[0].isOn && !first[0].isAfterGap)
    }

    @Test func whoComesLaterHasNoGap() async throws {
        let pin = try InputPin(4, pull: .down), early = pin.changes(for: .seconds(2))
        sim_drive(4, 1)
        #expect(try await early.first(1).count == 1)
        let late = pin.changes(for: .seconds(2))
        sim_drive(4, 0)
        #expect(try await late.first(1).map(\.isAfterGap) == [false])
    }

    /// The pin is watched once for all, and a second listener must not start that anew: the change that is waiting to be steady would be forgotten.
    @Test func aSecondListenerDisturbsNoOne() async throws {
        let pin = try InputPin(4, pull: .down, debounce: .milliseconds(40)), one = pin.changes(for: .seconds(2))
        sim_drive(4, 1)
        let two = pin.changes(for: .seconds(2))
        for changes in [one, two] { #expect(try await changes.first(1).map(\.isOn) == [true]) }
    }

    /// The last listener goes, which ends the watch a little later, and a new one comes meanwhile.
    @Test func oneGoesAndAnotherComes() async throws {
        let pin = try InputPin(4, pull: .down)
        for round in 1...50 {
            do { _ = pin.changes() }
            let next = pin.changes(for: .seconds(1))
            await pause(1)
            sim_drive(4, Int32(round % 2))
            #expect(try await next.first(1).count == 1, "round \(round)")
        }
    }

    /// The same, but in the worst moment: the watch is just being ended, and the pin changes while it is.
    @Test func aNewListenerHearsNoHole() async throws {
        let pin = try InputPin(4, pull: .down)
        thePin.withLock { $0 = pin }
        defer { thePin.withLock { $0 = nil } }
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOEdges), true) {
            // The first watch has begun. Now its end:
            sim_at_call(kHeaderGPIOService, UInt32(kGPIOEdges), false) {
                Thread.detachNewThread {
                    let changes = thePin.withLock { $0 }?.changes(for: .milliseconds(200))
                    theChanges.withLock { $0 = changes }
                }
                usleep(20_000)
                sim_drive(4, 1)
                usleep(5000)
                // Before the next watch begins:
                sim_at_call(kHeaderGPIOService, UInt32(kGPIOEdges), false) { sim_drive(4, 0) }
            }
        }
        do { _ = pin.changes() }
        #expect(await eventually { theChanges.withLock { $0 != nil } })
        let changes = try #require(theChanges.withLock { changes in
            defer { changes = nil }
            return changes
        })
        sim_drive(4, 1)
        var heard: [Bool] = []
        for try await change in changes { heard.append(change.isOn) }
        #expect(heard == [true], "on, and on again, with a hole that nobody tells of")
    }

    /// Whoever counts a fast signal gets every change from the call until the end, and none from before or after, also beside another listener.
    @Test func everythingFromItsTime() async throws {
        let pin = try InputPin(27, pull: .down), all = pin.changes(), stop = Atomic(false), hasStopped = Atomic(false)
        let everything = Task {
            var times: [SuspendingClock.Instant] = [], gaps = 0
            for try await change in all {
                times.append(change.time)
                if change.isAfterGap { gaps += 1 }
            }
            return (times, gaps)
        }
        Thread.detachNewThread {
            var level: Int32 = 0
            while !stop.load(ordering: .relaxed) {
                level ^= 1
                sim_drive(27, level)
                usleep(100)
            }
            hasStopped.store(true, ordering: .relaxed)
        }
        var rounds: [(asked: SuspendingClock.Instant, begun: SuspendingClock.Instant, times: [SuspendingClock.Instant])] = []
        for _ in 0..<150 {
            let asked = SuspendingClock.now, changes = pin.changes(for: .milliseconds(5)), begun = SuspendingClock.now
            var times: [SuspendingClock.Instant] = []
            for try await change in changes { times.append(change.time) }
            rounds.append((asked, begun, times))
        }
        stop.store(true, ordering: .relaxed)
        #expect(await eventually { hasStopped.load(ordering: .relaxed) })
        everything.cancel()
        let (times, gaps) = try await everything.value
        #expect(gaps == 0)
        #expect(rounds.allSatisfy { round in round.times.allSatisfy { $0 >= round.asked && $0 <= round.begun + .milliseconds(5) } })
        let missing = rounds.map { round in Set(times.filter { $0 >= round.begun && $0 <= round.asked + .milliseconds(5) }).subtracting(round.times).count }
        #expect(missing.allSatisfy { $0 == 0 }, "\(missing.filter { $0 > 0 })")
    }

    /// A pin that nothing is connected to would wake the program again and again.
    @Test func theDriverWatchesOnlyForListeners() async throws {
        let pin = try InputPin(4, pull: .down)
        var changes: PinChanges<InputPin.Change>? = pin.changes()
        edgesWereSwitched.store(false, ordering: .relaxed)
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOEdges), true) { edgesWereSwitched.store(true, ordering: .relaxed) }
        await pause(20)
        #expect(changes != nil && !edgesWereSwitched.load(ordering: .relaxed))
        changes = nil
        #expect(await eventually { edgesWereSwitched.load(ordering: .relaxed) })
        #expect(try status(4).holder == .thisProgram, "the pin is still ours")
    }

    /// As the iterator of a loop in a script does, which Swift never destroys there.
    @Test func anIteratorThatIsOverLetsGo() async throws {
        var ended = try InputPin(12, pull: .down).changes(for: .milliseconds(5)).makeAsyncIterator()
        #expect(try status(12).holder == .thisProgram)
        #expect(try await ended.next() == nil)
        #expect(try await eventually { try status(12).holder == .nobody })
        #expect(try await ended.next() == nil)

        var lost = try InputPin(12, pull: .down).changes().makeAsyncIterator()
        sim_restart_driver()
        do {
            _ = try await lost.next()
            Issue.record("the driver has ended")
        } catch {
            #expect(error == .lost)
        }
        let again = try OutputPin(12)
        #expect(try await lost.next() == nil && !again.isOn)
    }

    @Test func aSequenceKeepsItsPin() async throws {
        var changes: PinChanges<InputPin.Change>? = try InputPin(12, pull: .down).changes(for: .seconds(2))
        #expect(try status(12).holder == .thisProgram)
        sim_drive(12, 1)
        #expect(try await changes?.first(1).count == 1)
        changes = nil
        #expect(try await eventually { try status(12).holder == .nobody })
    }

    @MainActor @Test func onTheMainActor() async throws {
        let button = try InputPin(button: 27), changes = button.changes(for: .seconds(2))
        sim_drive(27, 0)
        var isOn = false
        for try await change in changes {
            MainActor.assertIsolated()
            isOn = change.isOn
            break
        }
        #expect(isOn)
    }

    @Test func whatCannotBe() {
        #expect(error { try InputPin(4, pull: .up, debounce: .seconds(-1)) } != nil)
        #expect(error { try InputPin(4, pull: .up, debounce: .seconds(3601)) } != nil)
        #expect(error { try InputPins([], pull: .up) } != nil)
    }

    /// 100 changes a second for half a second. macOS lets an ordinary timer come a tenth later, and that would count for more.
    @Test func theTimeIsExact() async throws {
        let pin = try InputPin(27, pull: .down)
        let changes = pin.changes(for: .milliseconds(500)), start = SuspendingClock.now
        let source = Task.detached {
            var level: Int32 = 0
            while !Task.isCancelled {
                level ^= 1
                sim_drive(27, level)
                usleep(1000)
            }
        }
        var last = start
        for try await change in changes { last = change.time }
        let took = SuspendingClock.now - start
        source.cancel()
        _ = await source.value
        #expect(last - start <= .milliseconds(500) && last - start > .milliseconds(450))
        #expect(took < .milliseconds(530), "\(took)")
    }

    /// With a quiet pin only the timer ends the sequence. macOS lets an ordinary one come a tenth later.
    @Test func aQuietPinEndsInTimeToo() async throws {
        let pin = try InputPin(27, pull: .down), start = SuspendingClock.now
        #expect(try await pin.changes(for: .seconds(2)).first(1).isEmpty)
        let took = SuspendingClock.now - start
        #expect(took >= .seconds(2) && took < .milliseconds(2150), "\(took)")
    }

    /// The pin changes in time, but the program hears of it only when the time is over.
    @Test func aChangeOnItsWayAtTheEnd() async throws {
        let pin = try InputPin(27, pull: .down), changes = pin.changes(for: .milliseconds(200)), end = SuspendingClock.now + .milliseconds(200)
        theEnd.withLock { $0 = end }
        await pause(20)
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOWait), true) {
            let end = theEnd.withLock { $0 }
            while SuspendingClock.now < end + .milliseconds(10) { usleep(1000) }
        }
        sim_drive(27, 1)
        #expect(SuspendingClock.now < end)
        #expect(try await changes.first(1).map(\.isOn) == [true])
    }

    /// It is in time, though it becomes steady only after the end.
    @Test func aDebouncedChangeJustBeforeTheEnd() async throws {
        let pin = try InputPin(27, pull: .down, debounce: .milliseconds(200)), changes = pin.changes(for: .milliseconds(100)), end = SuspendingClock.now + .milliseconds(100)
        await pause(20)
        sim_drive(27, 1)
        #expect(SuspendingClock.now < end)
        #expect(try await changes.first(1).map(\.isOn) == [true])
    }

    /// It was steady before the second one listens, and only the library's thread is late.
    @Test func nothingSteadyFromBeforeTheCall() async throws {
        let pin = try InputPin(27, pull: .down, debounce: .milliseconds(100)), one = pin.changes(for: .seconds(2))
        sim_drive(27, 1)
        let steady = SuspendingClock.now + .milliseconds(100)
        theEnd.withLock { $0 = steady }
        await pause(20)
        // The library waits until the level is steady. It hears of that 50 ms later.
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOWait), true) {
            let steady = theEnd.withLock { $0 }
            while SuspendingClock.now < steady + .milliseconds(50) { usleep(1000) }
        }
        #expect(SuspendingClock.now < steady)
        while SuspendingClock.now < steady + .milliseconds(5) { await pause(1) }
        let two = pin.changes(for: .seconds(2))
        #expect(try await one.first(1).map(\.isOn) == [true])
        sim_drive(27, 0)
        #expect(try await two.first(1).map(\.isOn) == [false])
    }

    /// The timer is always a little late, and with a fast signal there are changes in that little.
    @Test func nothingFromAfterTheTime() async throws {
        let pin = try InputPin(27, pull: .down)
        let source = Task.detached {
            var level: Int32 = 0
            while !Task.isCancelled {
                level ^= 1
                sim_drive(27, level)
            }
        }
        var count = 0, late = 0
        for _ in 0..<20 {
            let changes = pin.changes(for: .milliseconds(10)), begun = SuspendingClock.now
            for try await change in changes {
                count += 1
                if change.time > begun + .milliseconds(10) { late += 1 }
            }
        }
        source.cancel()
        _ = await source.value
        #expect(count > 1000 && late == 0, "\(count), \(late)")
    }

    /// `onCancel` runs while Swift holds the task's lock, and here it wants a pin. Nobody who has the pins may be waiting for that task.
    @Test(arguments: [false, true]) func cancellingSwitchesAnOutput(restarts: Bool) async throws {
        let stop = Atomic(false), hasStopped = Atomic(false), count = Atomic(0), total = restarts ? 500 : 10_000
        Thread.detachNewThread {
            var level: Int32 = 0
            while !stop.load(ordering: .relaxed) {
                level ^= 1
                // Not faster: only a task that waits for the next change can be woken in the moment of its end.
                if !restarts { sim_drive(27, level) }
                usleep(15)
            }
            hasStopped.store(true, ordering: .relaxed)
        }
        Task.detached {
            while count.load(ordering: .relaxed) < total, !stop.load(ordering: .relaxed) {
                guard let motor = try? OutputPin(17), let pin = try? InputPin(27, pull: .none) else { continue }
                let changes = pin.changes()
                let task = Task {
                    try await withTaskCancellationHandler { for try await _ in changes {} } onCancel: { try? motor.turnOff() }
                }
                usleep(UInt32.random(in: 0..<30))
                if restarts {
                    let isOver = Atomic(false)
                    Thread.detachNewThread {
                        sim_restart_driver()
                        _ = try? OutputPin(5)
                        isOver.store(true, ordering: .releasing)
                    }
                    usleep(UInt32.random(in: 0..<40))
                    task.cancel()
                    while !isOver.load(ordering: .acquiring) { await Task.yield() }
                } else {
                    task.cancel()
                }
                _ = await task.result
                count.add(1, ordering: .relaxed)
            }
        }
        #expect(await goesOn(until: total) { count.load(ordering: .relaxed) }, "it hangs")
        stop.store(true, ordering: .relaxed)
        #expect(await eventually { hasStopped.load(ordering: .relaxed) })
    }

    /// Swift holds the task's lock while it cancels, and the C library waits for its handler when a watch ends: together they could wait for ever.
    @Test func cancellingWhileEdgesArrive() async throws {
        let stop = Atomic(false), hasStopped = Atomic(false), count = Atomic(0), total = 3000
        Thread.detachNewThread {
            var level: Int32 = 0
            while !stop.load(ordering: .relaxed) {
                level ^= 1
                sim_drive(27, level)
            }
            hasStopped.store(true, ordering: .relaxed)
        }
        Task.detached {
            for round in 0..<total {
                guard let pin = try? InputPin(27, pull: .none) else { return }
                let changes = pin.changes(), task = Task { for try await _ in changes {} }
                if round % 2 == 0 { await Task.yield() }
                task.cancel()
                _ = await task.result
                count.add(1, ordering: .relaxed)
            }
        }
        #expect(await goesOn(until: total) { count.load(ordering: .relaxed) }, "it hangs")
        stop.store(true, ordering: .relaxed)
        #expect(await eventually { hasStopped.load(ordering: .relaxed) })
    }
} }
