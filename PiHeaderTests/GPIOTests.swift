// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import Synchronization
import Testing

/// What the library told a handler: one entry for each call with edges, and how often it said that the driver has ended.
final class Heard: Sendable {
    let calls = Mutex<[[HeaderEvent]]>([])
    private let endings = Mutex(0)

    var ended: Int { endings.withLock { $0 } }

    var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
    var levels: [[UInt8]] { calls.withLock { $0.map { $0.map(\.level) } } }

    static let handler: ph_edge_handler = { events, count, context in
        let heard = Unmanaged<Heard>.fromOpaque(context!).takeUnretainedValue()
        if let events, count > 0 {
            heard.calls.withLock { $0.append(Array(UnsafeBufferPointer(start: events, count: count))) }
        } else {
            heard.endings.withLock { $0 += 1 }
        }
    }

    /// Waits until the handler was told that the driver has ended, two seconds at most.
    func waitForEnd() async -> Bool {
        for _ in 0..<2000 {
            if ended > 0 { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return false
    }

    var events: [HeaderEvent] { calls.withLock { $0.flatMap(\.self) } }
    func wait(forEvents count: Int) async -> Bool {
        for _ in 0..<2000 {
            if events.count >= count { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return false
    }

    /// Waits until there were this many calls, two seconds at most.
    func wait(for count: Int, milliseconds: Int = 2000) async -> Bool {
        for _ in 0..<milliseconds {
            if calls.withLock({ $0.count >= count }) { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return false
    }
}

func bit(_ pins: Int...) -> UInt32 { pins.reduce(0) { $0 | 1 << UInt32($1) } }
func look() -> [HeaderPin] {
    var pins = [HeaderPin](repeating: HeaderPin(), count: Int(kHeaderPins))
    #expect(ph_look(&pins) == PH_OK)
    return pins
}
func name(_ pin: HeaderPin) -> String { withUnsafeBytes(of: pin.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }

/// Something that two threads wait for, two seconds at most. Handlers and actions get no context of their own, so theirs are global.
final class Flag: Sendable {
    private let isSet = Mutex(false)
    var value: Bool { isSet.withLock { $0 } }
    func set(_ value: Bool = true) { isSet.withLock { $0 = value } }
    @discardableResult func wait(milliseconds: Int = 2000) -> Bool {
        for _ in 0..<milliseconds * 10 {
            if value { return true }
            usleep(100)
        }
        return value
    }
}

/// Runs on a thread of its own, which does not wait for the pool that the tests use.
func onAnotherThread(_ work: @escaping @Sendable () -> Void) -> Flag {
    let done = Flag()
    Thread.detachNewThread {
        work()
        done.set()
    }
    return done
}

private let handlerRuns = Flag(), handlerMayGoOn = Flag(), handlerIsDone = Flag(), other = Flag()
private let secondWatch = Heard()
private func resetFlags() { for flag in [handlerRuns, handlerMayGoOn, handlerIsDone, other] { flag.set(false) } }

/// There is one header for each process, so one test runs at a time.
@Suite(.serialized) struct HeaderTests {}

extension HeaderTests { @Suite struct GPIOTests {
    init() { sim_start() }

    @Test func everybodyMayLook() {
        sim_refuse(true)
        let pins = look()
        #expect(pins[14].holder == UInt8(kPinConsole) && name(pins[14]) == "console")
        #expect(pins[9].holder == UInt8(kPinDriver) && name(pins[9]) == "NVRAM flash")
        #expect(pins[2].blind == 1 && pins[2].pull == UInt8(kGPIOPullUp) && pins[2].level == 0, "its input is off")
        #expect(pins[14].blind == 0 && pins[14].level == 1)
        #expect(ph_claim(bit(17)) == PH_NOT_ALLOWED)
    }

    @Test func claimsAllOrNone() {
        sim_occupy(18, "blink")
        #expect(ph_claim(bit(17, 18)) == PH_BUSY)
        #expect(look()[17].holder == UInt8(kPinFree))
        #expect(name(look()[18]) == "blink")
        #expect(ph_claim(bit(14)) == PH_BUSY)
        sim_occupy(18, nil)
        #expect(ph_claim(bit(17, 18)) == PH_OK)
        #expect(look()[17].process == getpid())
        #expect(ph_claim(bit(17)) == PH_OK, "a process may claim its own pin again")
    }

    @Test func refusesWhatMakesNoSense() {
        #expect(ph_claim(0) == PH_BAD_ARGUMENT)
        #expect(ph_claim(1 << 28) == PH_BAD_ARGUMENT)
        #expect(ph_write(bit(17), 0) == PH_NOT_CLAIMED)
        #expect(ph_claim(bit(17)) == PH_OK)
        #expect(ph_set_up(bit(17), 3, 0, 0) == PH_BAD_ARGUMENT)
        #expect(ph_set_up(bit(17), 0, 4, 0) == PH_BAD_ARGUMENT)
        #expect(ph_watch(bit(17), 0, 0, 0, Heard.handler, nil) == PH_BAD_ARGUMENT)
        #expect(ph_watch(bit(17), 3, 0, 0, nil, nil) == PH_BAD_ARGUMENT)
    }

    @Test func writesOverAWire() {
        sim_connect(17, 27)
        #expect(ph_claim(bit(17, 27)) == PH_OK)
        #expect(ph_set_up(bit(27), Int32(kGPIOInput), Int32(kGPIOPullDown), 0) == PH_OK)
        #expect(ph_set_up(bit(17), Int32(kGPIOOutput), Int32(kGPIOPullNone), bit(17)) == PH_OK)
        var levels: UInt32 = 0
        #expect(ph_read(&levels) == PH_OK)
        #expect(levels & bit(17, 27) == bit(17, 27))
        #expect(ph_write(bit(17), 0) == PH_OK)
        #expect(ph_read(&levels) == PH_OK)
        #expect(levels & bit(17, 27) == 0)
    }

    @Test func pinsGoBackUnlessTheyAreToStay() {
        #expect(ph_claim(bit(17, 18)) == PH_OK)
        #expect(ph_set_up(bit(17, 18), Int32(kGPIOOutput), Int32(kGPIOPullNone), bit(17, 18)) == PH_OK)
        #expect(ph_keep(bit(18), true) == PH_OK)
        #expect(ph_release(bit(17, 18)) == PH_OK)
        let pins = look()
        #expect(pins[17].output == 0 && pins[17].function == 31 && pins[17].level == 0 && pins[17].pull == UInt8(kGPIOPullDown))
        #expect(pins[18].output == 1 && pins[18].function == 5 && pins[18].level == 1)
        #expect(pins[17].holder == UInt8(kPinFree))
        #expect(pins[18].holder == UInt8(kPinLeft) && pins[18].process == getpid())
    }

    /// Who claims a pin that was left gets it as it is, and can put it back.
    @Test func aPinThatWasLeft() {
        #expect(ph_claim(bit(18)) == PH_OK)
        #expect(ph_set_up(bit(18), Int32(kGPIOOutput), Int32(kGPIOPullNone), bit(18)) == PH_OK)
        #expect(ph_keep(bit(18), true) == PH_OK)
        #expect(ph_release(bit(18)) == PH_OK)
        #expect(ph_put_back(bit(18)) == PH_NOT_CLAIMED)

        #expect(ph_claim(bit(18)) == PH_OK)
        #expect(look()[18].output == 1 && look()[18].level == 1)
        #expect(ph_release(bit(18)) == PH_OK)
        #expect(look()[18].output == 1 && look()[18].holder == UInt8(kPinLeft))

        #expect(ph_claim(bit(18)) == PH_OK)
        #expect(ph_put_back(bit(18)) == PH_OK)
        #expect(look()[18].output == 0 && look()[18].holder == UInt8(kPinApp))
        #expect(ph_release(bit(18)) == PH_OK)
        #expect(look()[18].holder == UInt8(kPinFree) && look()[18].function == 31)
    }

    /// A pin that goes back is not watched any more, in the driver and here: whoever watched it hears nothing more, also not of the driver's end.
    @Test func aPinThatGoesBackIsNotWatched() async {
        let old = Heard(), new = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, old.context) == PH_OK)
        #expect(ph_put_back(bit(26, 27)) == PH_NOT_CLAIMED)
        sim_drive(27, 1)
        #expect(await old.wait(for: 1), "refused, so it is still watched")
        #expect(ph_put_back(bit(27)) == PH_OK)
        sim_drive(27, 0)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, new.context) == PH_OK)
        sim_drive(27, 1)
        #expect(await new.wait(for: 1))
        #expect(old.levels == [[1]] && new.levels == [[1]])
        // The driver's end is told to who watches now, and not to who did.
        sim_restart_driver()
        #expect(await new.waitForEnd())
        #expect(old.levels.count == 1 && old.ended == 0)
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, old.context) == PH_OK && ph_put_back(bit(27)) == PH_OK)
        sim_restart_driver()
        #expect(ph_claim(bit(27)) == PH_NO_DRIVER || look()[27].holder == UInt8(kPinApp))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(old.ended == 0)
    }

    @Test(arguments: 0..<20) func theDriverEndsAndComesBack(round: Int) async {
        let before = Heard(), after = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, before.context) == PH_OK)
        if round % 2 == 0 { sim_drive(27, 1) }
        sim_restart_driver()
        // Not claimed at once if the library's own thread was the first to notice.
        #expect([PH_NO_DRIVER, PH_NOT_CLAIMED].contains(Int(ph_write(bit(27), 0))))
        #expect(ph_write(bit(27), 0) == PH_NOT_CLAIMED, "the claims are lost, but the driver is found again")
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, after.context) == PH_OK)
        let old = before.levels.count
        sim_drive(27, 0)
        sim_drive(27, 1)
        #expect(await after.wait(for: round % 2 == 0 ? 2 : 1))
        #expect(before.levels.count == old)
        #expect(before.ended <= 1 && after.ended == 0)
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    /// Nobody calls the library meanwhile, as in a program that only waits for a button.
    @Test(arguments: [false, true]) func theHandlerHearsThatTheDriverEnded(isAway: Bool) async {
        let one = Heard(), two = Heard(), none = Heard()
        #expect(ph_claim(bit(4, 5, 6, 27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, one.context) == PH_OK)
        #expect(ph_watch(bit(5, 6), Int32(kGPIOEdgesBoth), 1_000_000, Int32(PH_REPORT_STEADY), Heard.handler, two.context) == PH_OK)
        #expect(ph_watch(bit(4), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, none.context) == PH_OK)
        #expect(ph_unwatch(bit(4)) == PH_OK)
        if isAway { sim_driver_away(true) } else { sim_restart_driver() }
        #expect(await one.waitForEnd())
        #expect(await two.waitForEnd())
        try? await Task.sleep(for: .milliseconds(20))
        #expect(one.ended == 1 && two.ended == 1 && none.ended == 0)
        #expect(ph_write(bit(27), 0) == (isAway ? PH_NO_DRIVER : PH_NOT_CLAIMED))
        sim_driver_away(false)
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, one.context) == PH_OK)
        sim_drive(27, 1)
        #expect(await one.wait(for: 1), "a new watch hears its edges")
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    /// Two of three rounds end the watch in the very moment in which the driver ends. Afterwards the context may be gone.
    @Test func nobodyHearsOfTheDriverAfterTheEnd() async {
        var told = 0
        for round in 0..<300 {
            let heard = Heard()
            guard ph_claim(bit(27)) == PH_OK, ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK else {
                Issue.record("no watch in round \(round)")
                return
            }
            let restarted = onAnotherThread { sim_restart_driver() }
            if round % 3 == 0 { _ = restarted.wait() }
            if round % 2 == 0 { ph_unwatch(bit(27)) } else { ph_release(bit(27)) }
            let count = heard.ended
            #expect(restarted.wait())
            usleep(200)
            #expect(heard.ended == count && count <= 1, "round \(round)")
            told += count
            // Whatever is left of a claim, and the connection that the restart may have ended after it.
            ph_release(bit(27))
            var levels: UInt32 = 0
            ph_read(&levels)
        }
        #expect(told < 300)
    }

    /// The library's thread is still busy with another handler, so the news waits; whoever has ended the watch meanwhile must not get it any more.
    @Test(arguments: [0, 1, 2]) func theNewsIsDroppedWithTheWatch(way: Int) async {
        resetFlags()
        let heard = Heard(), new = Heard(), control = Heard()
        let busy: ph_edge_handler = { _, count, _ in
            guard count > 0 else { return }
            handlerRuns.set()
            handlerMayGoOn.wait()
        }
        #expect(ph_claim(bit(4, 5, 27)) == PH_OK)
        #expect(ph_watch(bit(5), Int32(kGPIOEdgesBoth), 0, 0, busy, nil) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        #expect(ph_watch(bit(4), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, control.context) == PH_OK)
        sim_drive(5, 0)
        #expect(handlerRuns.wait())
        sim_restart_driver()
        #expect(ph_write(bit(27), 0) == PH_NO_DRIVER)
        switch way {
        case 0: #expect(ph_unwatch(bit(27)) == PH_OK)
        case 1: #expect(ph_release(bit(27)) == PH_NOT_CLAIMED)
        default:
            #expect(ph_claim(bit(27)) == PH_OK)
            #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, new.context) == PH_OK)
        }
        handlerMayGoOn.set()
        #expect(await control.waitForEnd())
        try? await Task.sleep(for: .milliseconds(20))
        #expect(heard.ended == 0 && new.ended == 0)
    }

    @Test func whoEndsAWatchWaitsForTheNewsToo() {
        resetFlags()
        let handler: ph_edge_handler = { _, count, _ in
            guard count == 0 else { return }
            handlerRuns.set()
            handlerMayGoOn.wait()
            handlerIsDone.set()
        }
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, handler, nil) == PH_OK)
        sim_restart_driver()
        #expect(handlerRuns.wait())
        let ended = onAnotherThread {
            ph_unwatch(1 << 27)
            other.set(handlerIsDone.value)
        }
        #expect(!ended.wait(milliseconds: 50), "it returned while the handler was running")
        handlerMayGoOn.set()
        #expect(ended.wait() && other.value)
    }

    /// Who called hears it from the result, and its context may be gone right after that.
    @Test func aWatchThatNeverBeganIsNotToldOfTheEnd() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOEdges), false) {
            sim_restart_driver()
            usleep(50_000)      // for the library's thread to notice
        }
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) != PH_OK)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(heard.ended == 0)
    }

    @Test func aHandlerMayWatchAgainWhenTheDriverEnded() async {
        resetFlags()
        let again = UInt(bitPattern: secondWatch.context), before = secondWatch.levels.count
        let handler: ph_edge_handler = { events, count, context in
            guard count == 0 else { return }
            other.set(ph_claim(1 << 27) == PH_OK && ph_watch(1 << 27, 3, 0, 0, Heard.handler, context) == PH_OK)
            handlerIsDone.set()
        }
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, handler, UnsafeMutableRawPointer(bitPattern: again)) == PH_OK)
        sim_restart_driver()
        #expect(handlerIsDone.wait() && other.value)
        sim_drive(27, 1)
        #expect(await secondWatch.wait(for: before + 1))
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    /// The driver keeps 4096 edges for a program that does not fetch them, and says how many more there were.
    @Test func aGapIsToldOnce() async {
        resetFlags()
        let heard = Heard()
        let busy: ph_edge_handler = { _, _, _ in
            handlerRuns.set()
            handlerMayGoOn.wait()
        }
        #expect(ph_claim(bit(5, 27)) == PH_OK)
        #expect(ph_watch(bit(5), Int32(kGPIOEdgesBoth), 0, 0, busy, nil) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        sim_drive(5, 0)
        #expect(handlerRuns.wait())
        sim_play(27, [UInt64](repeating: 1000, count: 5000), (0..<5000).map { Int32(($0 + 1) % 2) }, 5000)
        handlerMayGoOn.set()
        #expect(await heard.wait(for: 4096))
        for level in [1, 0, 1] { sim_drive(27, Int32(level)) }
        #expect(await heard.wait(for: 4099))
        #expect(ph_unwatch(bit(5, 27)) == PH_OK)
        let flags = heard.calls.withLock { $0.flatMap { $0 }.map(\.flags) }
        #expect(flags.count == 4099)
        #expect(flags.enumerated().filter { $1 != 0 }.map(\.offset) == [4096] && flags[4096] == UInt8(PH_EVENT_AFTER_GAP), "the first one behind the gap")
    }

    /// The change of before the gap still waits to be steady when the news of the gap comes, and it is not that one's.
    @Test func aGapWithDebouncing() async {
        resetFlags()
        let heard = Heard(), noisy = Heard()
        let busy: ph_edge_handler = { _, _, _ in
            handlerRuns.set()
            handlerMayGoOn.wait()
        }
        #expect(ph_claim(bit(5, 6, 27)) == PH_OK)
        #expect(ph_watch(bit(5), Int32(kGPIOEdgesBoth), 0, 0, busy, nil) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 1_000_000, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        #expect(ph_watch(bit(6), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, noisy.context) == PH_OK)
        sim_drive(5, 0)
        #expect(handlerRuns.wait())
        sim_drive(27, 1)
        sim_play(6, [UInt64](repeating: 1000, count: 5000), (0..<5000).map { Int32(($0 + 1) % 2) }, 5000)
        handlerMayGoOn.set()
        #expect(await heard.wait(for: 1))
        #expect(await noisy.wait(for: 4095))
        sim_drive(27, 0)
        #expect(await heard.wait(for: 2))
        #expect(ph_unwatch(bit(5, 6, 27)) == PH_OK)
        #expect(heard.calls.withLock { $0.map { $0.map(\.flags) } } == [[0], [UInt8(PH_EVENT_AFTER_GAP)]])
    }

    /// Two change together and a third a little later; all are steady before the thread comes round.
    @Test func steadyEdgesKeepTheirOrder() async {
        for _ in 0..<20 {
            let heard = Heard()
            #expect(ph_claim(bit(17, 18, 19, 20)) == PH_OK)
            #expect(ph_set_up(bit(17, 18, 19, 20), Int32(kGPIOInput), Int32(kGPIOPullDown), 0) == PH_OK)
            #expect(ph_watch(bit(17, 18, 19, 20), Int32(kGPIOEdgesBoth), 1_000_000, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
            sim_drive(20, 1)
            sim_drive_together(bit(17, 19), bit(17, 19))
            sim_drive(18, 1)
            #expect(await heard.wait(for: 3))
            #expect(ph_release(bit(17, 18, 19, 20)) == PH_OK)
            #expect(heard.calls.withLock { $0.map { $0.map(\.pin) } } == [[20], [17, 19], [18]])
            sim_drive_together(bit(17, 18, 19, 20), 0)
        }
    }

    /// The thread wakes so late that one pin has changed again. What ended the pause of that one ended the other's too, and they belong together.
    @Test(arguments: [false, true]) func steadyTogetherAlsoForALateThread(isTogether: Bool) async {
        let heard = Heard(), pins = bit(17, 19)
        #expect(ph_claim(pins) == PH_OK)
        #expect(ph_set_up(pins, Int32(kGPIOInput), Int32(kGPIOPullDown), 0) == PH_OK)
        sim_drive_together(pins, 0)
        #expect(ph_watch(pins, Int32(kGPIOEdgesBoth), 1_000_000, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        try? await Task.sleep(for: .milliseconds(20))
        // Between its look at the clock and its question to the driver.
        if isTogether {
            sim_at_call(kHeaderGPIOService, UInt32(kGPIOWait), false) {
                sim_drive_together(1 << 17 | 1 << 19, 1 << 17 | 1 << 19)
                usleep(3000)
                sim_drive(17, 0)
            }
        } else {
            sim_at_call(kHeaderGPIOService, UInt32(kGPIOWait), false) {
                sim_drive(19, 1)
                sim_drive(17, 1)
                usleep(3000)
                sim_drive(17, 0)
            }
        }
        // A bounce, so that it comes to its next question. In one step: held up between two, this thread would let go of the pin that the other one has just pressed.
        sim_play(17, [0, 1000], [1, 0], 2)
        #expect(await heard.wait(for: isTogether ? 2 : 3))
        #expect(ph_release(pins) == PH_OK)
        #expect(heard.calls.withLock { $0.map { $0.map(\.pin) } } == (isTogether ? [[17, 19], [17]] : [[19], [17], [17]]))
        sim_drive_together(pins, 0)
    }

    /// Pressed just when the watch begins: letting go must be told, or the program believes for ever that it is pressed.
    @Test(arguments: [false, true]) func aChangeWhileTheWatchBegins(after: Bool) async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        sim_at_call(kHeaderGPIOService, UInt32(after ? kGPIORead : kGPIOEdges), after) { sim_drive(27, 1) }
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 1_000_000, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        try? await Task.sleep(for: .milliseconds(10))
        let before = heard.levels.count
        sim_drive(27, 0)
        #expect(await heard.wait(for: before + 1))
        #expect(heard.levels.last == [0])
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    /// With a debounce time the driver has to watch both edges, and tells at once that the pin is at the other level by now. That is no bounce: the next
    /// press counts, however soon it comes.
    @Test(arguments: [kGPIOEdgesRising, kGPIOEdgesFalling]) func aPressRightAfterADebounceTimeWasSet(edges: Int) async {
        let heard = Heard(), pressed: Int32 = edges == kGPIOEdgesRising ? 1 : 0
        sim_drive(27, 1 - pressed)
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(edges), 0, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        sim_drive(27, pressed)
        #expect(await heard.wait(for: 1))
        sim_drive(27, 1 - pressed)
        #expect(ph_set_debounce(bit(27), 100_000_000) == PH_OK)
        // The library has taken what the driver told, and the time is not over.
        try? await Task.sleep(for: .milliseconds(10))
        sim_drive(27, pressed)
        #expect(await heard.wait(for: 2))
        #expect(heard.levels == [[UInt8(pressed)], [UInt8(pressed)]])
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    /// PWM by the hardware is heard at the other end of a wire, and ends there with the signal.
    @Test func aHardwareSignalOverAWire() async {
        let heard = Heard()
        sim_connect(12, 13)
        #expect(ph_claim(bit(12, 13)) == PH_OK)
        #expect(ph_set_up(bit(13), Int32(kGPIOInput), Int32(kGPIOPullDown), 0) == PH_OK)
        #expect(ph_watch(bit(13), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        #expect(ph_pwm(12, 1_000_000, 250_000, Int32(PH_PWM_HARDWARE)) == PH_OK && sim_pwm(12, nil))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(ph_pwm_stop(bit(12)) == PH_OK)
        try? await Task.sleep(for: .milliseconds(20))
        let edges = heard.calls.withLock { $0.flatMap { $0 } }
        #expect(edges.count >= 190 && edges.allSatisfy { $0.pin == 13 })
        // The first is the start of the signal, and the last can be its end.
        for (one, next) in zip(edges, edges.dropFirst()).dropLast() {
            let nanoseconds = Int(ph_nanoseconds(next.time) - ph_nanoseconds(one.time))
            #expect(one.level != next.level && abs(nanoseconds - (one.level == 1 ? 250_000 : 750_000)) < 200)
        }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(heard.calls.withLock { $0.flatMap { $0 } }.count == edges.count && sim_pwm(12, nil) == false)
        #expect(ph_unwatch(bit(13)) == PH_OK)
    }

    /// The driver switches a pin off for a moment that changes too often. What was missed lies on both sides of that event.
    @Test func tooManyEdges() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        sim_merge(27, 1, Int32(kEventTooMany))
        for level in [0, 1] { sim_drive(27, Int32(level)) }
        #expect(await heard.wait(for: 3))
        #expect(ph_unwatch(bit(27)) == PH_OK)
        #expect(heard.calls.withLock { $0.map { $0[0].flags } } == [UInt8(kEventTooMany), UInt8(PH_EVENT_AFTER_GAP), 0])
    }

    /// The pause belongs to the pin: whoever watches it anew meanwhile is told so at once, and in the end the level is right.
    @Test(arguments: [false, true]) func aRealPause(watchedAnew: Bool) async {
        let first = Heard(), second = Heard(), quiet = Heard()
        #expect(ph_claim(bit(22, 27)) == PH_OK)
        sim_limit_edges(100)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, first.context) == PH_OK)
        #expect(ph_watch(bit(22), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, quiet.context) == PH_OK)
        for edge in 1...101 { sim_drive(27, Int32(edge % 2)) }          // the last one is high, and too much
        #expect(await first.wait(forEvents: 101))
        if watchedAnew { #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, second.context) == PH_OK) }
        let heard = watchedAnew ? second : first, before = watchedAnew ? 1 : 101
        #expect(await heard.wait(forEvents: before))
        #expect(heard.events.last?.flags == UInt8(kEventTooMany) && heard.events.last?.level == 1)
        for level in [0, 1, 0] { sim_drive(27, Int32(level)) }
        sim_drive(22, 1)
        #expect(await quiet.wait(for: 1))
        #expect(heard.events.count == before && quiet.levels == [[1]])
        // The second is over.
        #expect(await heard.wait(forEvents: before + 1))
        #expect(heard.events.last?.flags == UInt8(kEventFound) | UInt8(PH_EVENT_AFTER_GAP) && heard.events.last?.level == 0)
        sim_drive(27, 1)
        #expect(await heard.wait(forEvents: before + 2))
        #expect(heard.events.last?.flags == 0 && heard.events.last?.level == 1)
        #expect(first.events.count == (watchedAnew ? 101 : 103))
    }

    /// The gap comes with a bounce that nobody hears of. The next change that is reported has to say it.
    @Test func aGapWithABounce() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 1_000_000, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        sim_merge(27, 0, Int32(kEventAfterLoss))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(heard.levels.isEmpty)
        sim_drive(27, 1)
        #expect(await heard.wait(for: 1))
        #expect(ph_unwatch(bit(27)) == PH_OK)
        #expect(heard.calls.withLock { $0.map { $0[0].flags } } == [UInt8(PH_EVENT_AFTER_GAP)])
    }

    /// The driver gives 256 events at once, which does not divide by three.
    @Test func aMomentIsNotCutInTwo() async {
        resetFlags()
        let heard = Heard(), three = bit(17, 18, 19)
        let busy: ph_edge_handler = { _, _, _ in
            handlerRuns.set()
            handlerMayGoOn.wait()
        }
        #expect(ph_claim(three | bit(5)) == PH_OK)
        #expect(ph_watch(bit(5), Int32(kGPIOEdgesBoth), 0, 0, busy, nil) == PH_OK)
        #expect(ph_watch(three, Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        sim_drive(5, 0)
        #expect(handlerRuns.wait())
        for i in 1...1000 { sim_drive_together(three, i % 2 == 1 ? three : 0) }
        handlerMayGoOn.set()
        #expect(await heard.wait(for: 1000))
        #expect(ph_unwatch(three | bit(5)) == PH_OK)
        #expect(heard.calls.withLock { $0.count == 1000 && $0.allSatisfy { $0.map(\.pin) == [17, 18, 19] && $0.allSatisfy { $0.flags == 0 } } })
    }

    /// The last edge is among the lost ones: a button must not stay pressed for ever.
    @Test(arguments: [false, true]) func theLastEdgeIsLost(isDebounced: Bool) async {
        resetFlags()
        let heard = Heard()
        let busy: ph_edge_handler = { _, _, _ in
            handlerRuns.set()
            handlerMayGoOn.wait()
        }
        #expect(ph_claim(bit(5, 27)) == PH_OK)
        #expect(ph_watch(bit(5), Int32(kGPIOEdgesBoth), 0, 0, busy, nil) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), isDebounced ? 10_000_000 : 0, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        sim_drive(5, 0)
        #expect(handlerRuns.wait())
        sim_play(27, [UInt64](repeating: 1000, count: 4097), (0..<4097).map { Int32(($0 + 1) % 2) }, 4097)
        handlerMayGoOn.set()
        #expect(await heard.wait(for: isDebounced ? 1 : 4097))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(ph_unwatch(bit(5, 27)) == PH_OK)
        #expect(heard.levels.count == (isDebounced ? 1 : 4097) && heard.levels.last == [1])
        #expect(heard.calls.withLock { $0.last![0].flags } == UInt8(kEventFound) | UInt8(PH_EVENT_AFTER_GAP))
    }

    /// The thread has the press already, still waiting for it to be steady, when the levels are read for the second time.
    @Test func aPressIsHeardBeforeTheWatchHasBegun() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOEdges), true) {
            sim_drive(27, 1)
            usleep(20_000)
        }
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 200_000_000, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        #expect(await heard.wait(for: 1))
        #expect(heard.levels == [[1]])
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    /// Two calls of the simulation are two moments, however fast they follow each other.
    @Test func eachDriveIsAMoment() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        for i in 1...2000 { sim_drive(27, Int32(i % 2)) }
        #expect(await heard.wait(for: 2000))
        #expect(heard.levels.count == 2000)
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    /// Rising and falling before the driver looked: only the level at the end is known.
    @Test func mergedEdges() async {
        let each = Heard(), first = Heard(), steady = Heard()
        #expect(ph_claim(bit(25, 26, 27)) == PH_OK)
        #expect(ph_watch(bit(25), Int32(kGPIOEdgesRising), 0, 0, Heard.handler, each.context) == PH_OK)
        #expect(ph_watch(bit(26), Int32(kGPIOEdgesRising), 1_000_000, Int32(PH_REPORT_FIRST), Heard.handler, first.context) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 1_000_000, Int32(PH_REPORT_STEADY), Heard.handler, steady.context) == PH_OK)
        sim_merge(25, 0, Int32(kEventMerged))
        sim_merge(26, 0, Int32(kEventMerged))
        sim_merge(27, 1, Int32(kEventMerged))
        #expect(await each.wait(for: 1))
        #expect(await first.wait(for: 1), "a pulse that was too short is an edge too")
        #expect(await steady.wait(for: 1))
        #expect(each.calls.withLock { $0[0][0].flags } == UInt8(kEventMerged))
        #expect(steady.calls.withLock { $0[0][0].flags } == 0, "a debounced button has missed nothing")
        #expect(ph_unwatch(bit(25, 26, 27)) == PH_OK)
    }

    @Test func edges() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesRising), 0, 0, Heard.handler, heard.context) == PH_OK)
        let before = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        for level in [1, 0, 1, 0] { sim_drive(27, Int32(level)) }
        #expect(await heard.wait(for: 2))
        #expect(ph_unwatch(bit(27)) == PH_OK)
        sim_drive(27, 1)
        #expect(heard.levels == [[1], [1]])
        let time = ph_nanoseconds(heard.calls.withLock { $0[0][0].time })
        #expect(time >= before - 1000 && time <= clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
    }

    /// A rotary encoder is counted wrongly if somebody makes up an order.
    @Test func edgesOfOneMomentComeTogether() async {
        let encoder = Heard(), button = Heard()
        #expect(ph_claim(bit(5, 6, 13)) == PH_OK)
        #expect(ph_watch(bit(5, 13), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, encoder.context) == PH_OK)
        #expect(ph_watch(bit(6), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, button.context) == PH_OK)
        sim_drive_together(bit(5, 6, 13), bit(13))
        #expect(await encoder.wait(for: 1))
        #expect(await button.wait(for: 1))
        #expect(encoder.calls.withLock { $0.map { $0.map(\.pin) } } == [[5, 13]])
        #expect(button.levels == [[0]])
        #expect(ph_unwatch(bit(5, 6, 13)) == PH_OK)
    }

    /// Pressed with three bounces, held for 50 ms, let go with two.
    private func bounce() {
        let ms: UInt64 = 1_000_000
        sim_play(27, [0, ms, ms, ms, ms, 50 * ms, ms, ms], [1, 0, 1, 0, 1, 0, 1, 0], 8)
    }

    @Test func reportsFirstAndThenIgnores() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 10_000_000, Int32(PH_REPORT_FIRST), Heard.handler, heard.context) == PH_OK)
        bounce()
        #expect(await heard.wait(for: 2))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(heard.levels == [[1], [0]])
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    @Test func reportsWhatIsSteady() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 10_000_000, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        bounce()
        #expect(await heard.wait(for: 2))
        #expect(heard.levels == [[1], [0]])
        // A short disturbance is none at all.
        sim_play(27, [0, 2_000_000], [1, 0], 2)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(heard.levels == [[1], [0]])
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    /// The input of a pin that nobody has set up is off. The pin is high as soon as it is on, so the first change is to low.
    @Test func watchesAPinThatIsNotSetUp() async {
        let heard = Heard()
        #expect(ph_claim(bit(4)) == PH_OK)
        var levels: UInt32 = .max
        #expect(ph_read(&levels) == PH_OK && levels & bit(4) == 0 && look()[4].blind == 1)
        #expect(ph_watch(bit(4), Int32(kGPIOEdgesBoth), 1_000_000, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        #expect(ph_read(&levels) == PH_OK && levels & bit(4) != 0 && look()[4].blind == 0)
        sim_drive(4, 0)
        #expect(await heard.wait(for: 1))
        #expect(heard.levels == [[0]])
        #expect(ph_release(bit(4)) == PH_OK)
        #expect(look()[4].blind == 1, "it goes back")
    }

    @Test func names() {
        #expect(String(cString: ph_function_name(9, 0)) == "SPI0_MISO" && String(cString: ph_function_name(27, 8)) == "SPI1_CE1")
        #expect(ph_function_name(0, 4) == nil && ph_function_name(28, 0) == nil && ph_function_name(0, 9) == nil && ph_function_name(-1, -1) == nil)
        let places = (1...Int32(PH_PLACES)).map(ph_pin_at_place)
        #expect(places.filter { $0 >= 0 }.sorted() == Array(0..<Int32(kHeaderPins)), "every pin once")
        #expect(places.filter { $0 == PH_PLACE_GROUND }.count == 8 && ph_pin_at_place(0) == PH_BAD_ARGUMENT && ph_pin_at_place(41) == PH_BAD_ARGUMENT)
        // Those that everybody knows.
        #expect(ph_pin_at_place(3) == 2 && ph_pin_at_place(11) == 17 && ph_pin_at_place(12) == 18 && ph_pin_at_place(40) == 21 && ph_pin_at_place(1) == PH_PLACE_3V3)
    }

    /// With both edges needed inside, only the wanted one comes out.
    @Test func steadyAndOnlyFalling() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesFalling), 10_000_000, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        bounce()
        #expect(await heard.wait(for: 1))
        #expect(heard.levels == [[0]])
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    /// RPi.GPIO's usual button: only the press is wanted, and it is shorter than the time for debouncing.
    @Test(arguments: [kGPIOEdgesFalling, kGPIOEdgesRising]) func quietAndOnlyOneEdge(edges: Int) async {
        let heard = Heard(), wanted = edges == kGPIOEdgesRising ? 1 : 0
        sim_drive(27, Int32(1 - wanted))
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(edges), 20_000_000, Int32(PH_REPORT_QUIET), Heard.handler, heard.context) == PH_OK)
        let start = ph_nanoseconds(mach_absolute_time())
        sim_play(27, [0, 1_000_000, 1_000_000, 3_000_000], [Int32(wanted), Int32(1 - wanted), Int32(wanted), Int32(1 - wanted)], 4)
        #expect(await heard.wait(for: 1))
        #expect(ph_nanoseconds(mach_absolute_time()) - start >= 22_000_000, "after the last press")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(heard.levels == [[UInt8(wanted)]])
        // The same level again, which PH_REPORT_STEADY would not tell; and the driver has seen only the level after it.
        sim_merge(27, Int32(1 - wanted), Int32(kEventMerged))
        #expect(await heard.wait(for: 2))
        #expect(heard.levels == [[UInt8(wanted)], [UInt8(wanted)]])
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    @Test func anotherDebounceTimeLosesNothing() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_set_debounce(bit(27), 1000) == PH_OK, "nobody watches it")
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesFalling), 0, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        sim_drive(27, 1)
        sim_drive(27, 0)
        #expect(await heard.wait(for: 1))
        // Now it needs both edges.
        #expect(ph_set_debounce(bit(27), 30_000_000) == PH_OK)
        sim_drive(27, 1)
        try? await Task.sleep(for: .milliseconds(60))
        sim_drive(27, 0)
        try? await Task.sleep(for: .milliseconds(5))
        // An edge waits, and is not forgotten.
        #expect(ph_set_debounce(bit(27), 10_000_000) == PH_OK)
        #expect(await heard.wait(for: 2))
        #expect(heard.levels == [[0], [0]])
        #expect(ph_set_debounce(0, 1) == PH_BAD_ARGUMENT && ph_set_debounce(bit(27), .max) == PH_BAD_ARGUMENT)
        #expect(ph_release(bit(27)) == PH_OK)
    }

    /// The falling edges between them are not wanted, and the driver tells them only since debouncing began.
    @Test func anotherDebounceTimeWithOneEdge() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesRising), 0, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        sim_drive(27, 1)
        #expect(await heard.wait(for: 1))
        sim_drive(27, 0)
        #expect(ph_set_debounce(bit(27), 10_000_000) == PH_OK)
        for press in 2...3 {
            sim_drive(27, 1)
            #expect(await heard.wait(for: press))
            sim_drive(27, 0)
            try? await Task.sleep(for: .milliseconds(30))
        }
        // To see that this was no press takes the falling edge.
        sim_play(27, [0, 1_000_000], [1, 0], 2)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(heard.levels == [[1], [1], [1]])
        #expect(ph_release(bit(27)) == PH_OK)
    }

    @Test func anotherDebounceTimeCountsAtOnce() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, Int32(PH_REPORT_STEADY), Heard.handler, heard.context) == PH_OK)
        sim_drive(27, 1)
        #expect(await heard.wait(for: 1))
        #expect(ph_set_debounce(bit(27), 20_000_000) == PH_OK)
        // It is high, and was told so: a short disturbance is no news.
        sim_play(27, [0, 1_000_000], [0, 1], 2)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(heard.levels == [[1]])
        // An edge that waits already waits for the new time.
        #expect(ph_set_debounce(bit(27), 200_000_000) == PH_OK)
        let start = ph_nanoseconds(mach_absolute_time())
        sim_drive(27, 0)
        try? await Task.sleep(for: .milliseconds(10))       // the library's thread has it by then
        #expect(ph_set_debounce(bit(27), 300_000_000) == PH_OK)
        #expect(await heard.wait(for: 2))
        #expect(heard.levels == [[1], [0]] && ph_nanoseconds(mach_absolute_time()) - start >= 300_000_000)
        #expect(ph_release(bit(27)) == PH_OK)
    }

    @Test func queuedReports() {
        var reports = [ph_report](repeating: ph_report(), count: 8)
        while ph_next_reports(&reports, 8, 0) > 0 {}
        let start = ph_nanoseconds(mach_absolute_time())
        #expect(ph_next_reports(&reports, 8, 5_000_000) == 0 && ph_nanoseconds(mach_absolute_time()) - start >= 5_000_000)
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, Int32(PH_REPORT_STEADY), ph_queue_reports, UnsafeMutableRawPointer(bitPattern: 77)) == PH_OK)
        sim_drive(27, 1)
        #expect(ph_next_reports(&reports, 8, .max) == 1)
        #expect(reports[0].event.pin == 27 && reports[0].event.level == 1 && reports[0].context == UnsafeMutableRawPointer(bitPattern: 77) && !reports[0].has_ended)
        #expect(reports[0].delay_ns == 0)
        #expect(ph_set_debounce(bit(27), 5_000_000) == PH_OK)
        sim_drive(27, 0)
        #expect(ph_next_reports(&reports, 8, .max) == 1 && abs(Int64(reports[0].delay_ns) - 5_000_000) < 100, "it says how long it waited")
        let before = ph_generation()
        sim_restart_driver()
        #expect(ph_next_reports(&reports, 8, .max) == 1 && reports[0].has_ended, "the driver's end")
        #expect(ph_generation() != before)
        // More than there is room for: the oldest go, but not the end.
        ph_queue_reports(nil, 0, UnsafeMutableRawPointer(bitPattern: 5))
        var event = HeaderEvent()
        for number in 0..<(PH_REPORTS + 10) {
            event.time = UInt64(number)
            ph_queue_reports(&event, 1, nil)
        }
        var times: [UInt64] = [], ends = 0, gaps = 0, count = 0
        repeat {
            count = ph_next_reports(&reports, 8, 0)
            for report in reports[..<count] {
                if report.has_ended { ends += 1 } else { times.append(report.event.time) }
                if Int32(report.event.flags) & Int32(PH_EVENT_AFTER_GAP) != 0 { gaps += 1 }
            }
        } while count > 0
        #expect(ends == 1 && gaps == 1 && times.last == UInt64(PH_REPORTS + 9) && times.count == Int(PH_REPORTS) - 1 && times == times.sorted())
    }

    /// A queue of one's own, of which poll() tells whether something is in it.
    private func open(_ room: Int = 16) -> OpaquePointer {
        var queue: OpaquePointer?
        #expect(ph_queue_open(room, &queue) == PH_OK)
        return queue!
    }

    private func isReadable(_ queue: OpaquePointer, within milliseconds: Int32 = 0) -> Bool {
        var one = pollfd(fd: ph_queue_descriptor(queue), events: Int16(POLLIN), revents: 0)
        return poll(&one, 1, milliseconds) == 1
    }

    private func next(_ queue: OpaquePointer, _ room: Int = 16) -> [ph_report] {
        var reports = [ph_report](repeating: ph_report(), count: room)
        return Array(reports[..<ph_queue_next(queue, &reports, room)])
    }

    /// Whether the queue comes to know these levels.
    private func has(_ queue: OpaquePointer, _ levels: UInt32) -> Bool {
        for _ in 0..<10_000 where ph_queue_levels(queue) != levels { usleep(100) }
        return ph_queue_levels(queue) == levels
    }

    @Test func aQueueOfOnesOwn() {
        let queue = open(4), other = open()
        #expect(ph_claim(bit(17) | bit(27)) == PH_OK)
        #expect(ph_queue_watch(queue, bit(17), Int32(kGPIOEdgesBoth), 0) == PH_OK && ph_queue_watch(other, bit(27), Int32(kGPIOEdgesRising), 0) == PH_OK)
        #expect(!isReadable(queue) && next(queue).isEmpty)
        sim_drive(17, 1)
        sim_drive(27, 1)
        #expect(isReadable(queue, within: 1000) && isReadable(other, within: 1000))
        sim_drive(17, 0)
        #expect(has(queue, 0))
        #expect(next(queue, 1).map(\.event.level) == [1] && isReadable(queue), "one is left")
        let last = next(queue)
        #expect(last.map(\.event.level) == [0] && last[0].number == 2 && last[0].pin_number == 2 && !isReadable(queue))
        #expect(next(other).map(\.event.pin) == [27])
        // Full: the oldest go, and their numbers are missing.
        for turn in 1...7 {
            sim_drive(17, Int32(turn % 2))
            #expect(has(queue, turn % 2 == 1 ? bit(17) : 0))
        }
        #expect(next(queue).map(\.number) == [6, 7, 8, 9] && !isReadable(queue))
        sim_restart_driver()
        #expect(isReadable(queue, within: 1000) && next(queue).map(\.has_ended) == [true])
        ph_queue_close(queue)
        ph_queue_close(other)
        var none: OpaquePointer?
        #expect(ph_queue_open(0, &none) == PH_BAD_ARGUMENT && ph_queue_open(Int(PH_REPORTS) + 1, &none) == PH_BAD_ARGUMENT && none == nil)
    }

    /// The edge thread is held up while the driver ends, so it still has the last report for each queue when they are closed. Tools/build.sh has freed memory overwritten.
    @Test func queuesClosedBeforeTheirLastReport() {
        final class Gate: @unchecked Sendable { let isHere = DispatchSemaphore(value: 0), goesOn = DispatchSemaphore(value: 0) }
        let gate = Gate()
        let hold: ph_edge_handler = { _, _, context in
            let gate = Unmanaged<Gate>.fromOpaque(context!).takeUnretainedValue()
            gate.isHere.signal()
            _ = gate.goesOn.wait(timeout: .now() + 5)
        }
        for _ in 0..<20 {
            #expect(ph_claim(bit(4)) == PH_OK && ph_watch(bit(4), Int32(kGPIOEdgesBoth), 0, 0, hold, Unmanaged.passUnretained(gate).toOpaque()) == PH_OK)
            let queues = (17...22).map { pin in
                let queue = open()
                #expect(ph_claim(bit(pin)) == PH_OK && ph_queue_watch(queue, bit(pin), Int32(kGPIOEdgesBoth), 0) == PH_OK)
                return queue
            }
            sim_restart_driver()
            #expect(gate.isHere.wait(timeout: .now() + 5) == .success)
            queues.forEach(ph_queue_close)
            gate.goesOn.signal()
        }
        // Closed at any moment, by several threads.
        for turn in 0..<300 {
            let queues = (17...20).map { pin in
                let queue = open()
                _ = ph_claim(bit(pin))
                _ = ph_queue_watch(queue, bit(pin), Int32(kGPIOEdgesBoth), 0)
                sim_drive(Int32(pin), Int32(turn % 2))
                return UInt(bitPattern: queue)
            }
            if turn % 2 == 0 { sim_restart_driver() }
            DispatchQueue.concurrentPerform(iterations: queues.count) { ph_queue_close(OpaquePointer(bitPattern: queues[$0])) }
        }
        (17...20).forEach { _ = ph_release(bit($0)) }
    }

    /// The driver tells edges that come together in one event, and here everybody gets those that they want.
    /// With one kind of edge nobody hears of the other, so what is certain counts: at least one.
    @Test func mergedEdgesInAQueue() {
        for (edges, expected) in [(kGPIOEdgesBoth, [[1, 0], [1], [0, 1, 0]]), (kGPIOEdgesRising, [[1], [1], [1]]), (kGPIOEdgesFalling, [[0], [], [0]])] {
            sim_start()
            let queue = open()
            #expect(ph_claim(bit(17)) == PH_OK && ph_queue_watch(queue, bit(17), Int32(edges), 0) == PH_OK)
            #expect(ph_queue_watch(queue, bit(17), 0, 0) == PH_BAD_ARGUMENT)
            var all: [[Int]] = []
            for (level, isMerged) in [(Int32(0), true), (1, false), (0, true)] {
                if isMerged { sim_merge(17, level, Int32(kEventMerged)) } else { sim_drive(17, level) }
                usleep(20_000)
                all.append(next(queue).map { Int($0.event.level) })
            }
            #expect(all == expected, "\(edges)")
            #expect(ph_release(bit(17)) == PH_OK)
            ph_queue_close(queue)
        }
    }

    @Test func steadyLevelsInAQueue() {
        let queue = open()
        #expect(ph_claim(bit(17)) == PH_OK)
        // Nobody wants the edges, only the level.
        #expect(ph_queue_watch(queue, bit(17), 0, 20_000_000) == PH_OK)
        sim_play(17, [0, 1_000_000, 1_000_000], [1, 0, 1], 3)
        #expect(ph_queue_levels(queue) == 0, "not steady yet")
        usleep(60_000)
        #expect(ph_queue_levels(queue) == bit(17) && !isReadable(queue))
        #expect(ph_queue_watch(queue, bit(17), Int32(kGPIOEdgesFalling), 20_000_000) == PH_OK && ph_queue_levels(queue) == bit(17))
        sim_play(17, [0, 1_000_000, 1_000_000], [0, 1, 0], 3)
        #expect(isReadable(queue, within: 1000))
        let reports = next(queue)
        #expect(reports.map(\.event.level) == [0] && abs(Int64(reports[0].delay_ns) - 20_000_000) < 100 && reports[0].number == 1)
        sim_drive(17, 1)
        usleep(60_000)
        #expect(ph_queue_levels(queue) == bit(17) && !isReadable(queue), "nobody wanted that edge, but the level is known")
        #expect(ph_release(bit(17)) == PH_OK)
        ph_queue_close(queue)
    }

    private enum Looks {
        nonisolated(unsafe) static var left = 0

        static func wait() {
            sim_at_call(kHeaderGPIOService, UInt32(kGPIORead), false) {
                Looks.left -= 1
                if Looks.left > 0 { Looks.wait() } else { sim_drive(17, 1) }
            }
        }
    }

    /// The pin is high only around one of the library's looks at the levels while the watch begins, whichever it is.
    @Test(arguments: 1...4) func aGlitchWhileAQueueBegins(look: Int) {
        Looks.left = look
        Looks.wait()
        let queue = open()
        #expect(ph_claim(bit(17)) == PH_OK)
        #expect(ph_queue_watch(queue, bit(17), Int32(kGPIOEdgesBoth), 20_000_000) == PH_OK)
        sim_drive(17, 0)
        usleep(60_000)
        #expect(ph_queue_levels(queue) == 0)
        #expect(ph_release(bit(17)) == PH_OK)
        ph_queue_close(queue)
    }

    @Test func aQueueThatIsRefused() {
        let queue = open(), other = open()
        #expect(ph_claim(bit(17)) == PH_OK && ph_queue_watch(queue, bit(17), Int32(kGPIOEdgesBoth), 0) == PH_OK)
        // Longer than an hour: the older watch goes on.
        #expect(ph_queue_watch(other, bit(17), Int32(kGPIOEdgesBoth), 3601 * 1_000_000_000) == PH_BAD_ARGUMENT)
        sim_drive(17, 1)
        #expect(isReadable(queue, within: 1000) && next(queue).map(\.event.level) == [1])
        // The driver does not let go of the pin, so the watch goes on until its queue is closed.
        sim_refuse(true)
        #expect(ph_release(bit(17)) != PH_OK)
        ph_queue_close(queue)
        sim_refuse(false)
        for turn in 0..<20 { sim_drive(17, Int32(turn % 2)) }
        usleep(20_000)
        #expect(next(other).isEmpty && ph_release(bit(17)) == PH_OK)
        ph_queue_close(other)
        #expect(ph_queue_levels(nil) == 0 && ph_queue_descriptor(nil) == -1 && ph_queue_watch(nil, 1, 1, 0) == PH_BAD_ARGUMENT)
        ph_queue_wake(nil)
    }

    /// Somebody else watches the pin before the edge thread could tell the older queue that the driver has ended, or it ends once more.
    @Test func aQueueAlwaysHearsOfTheEnd() {
        for turn in 0..<100 {
            let old = open(), new = open()
            #expect(ph_claim(bit(17)) == PH_OK && ph_queue_watch(old, bit(17), Int32(kGPIOEdgesBoth), 0) == PH_OK)
            sim_restart_driver()
            while ph_claim(bit(17)) != PH_OK {}
            #expect(ph_queue_watch(new, bit(17), Int32(kGPIOEdgesBoth), 0) == PH_OK)
            if turn % 2 == 0 { sim_restart_driver() }
            #expect(isReadable(old, within: 1000) && next(old).map(\.has_ended) == [true])
            #expect(turn % 2 == 1 || isReadable(new, within: 1000) && next(new).map(\.has_ended) == [true])
            ph_queue_close(old)
            ph_queue_close(new)
            _ = ph_release(bit(17))
        }
    }

    @Test func aHandlerMayEndItsOwnWatch() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        let once: ph_edge_handler = { events, count, context in
            Heard.handler(events, count, context)
            _ = ph_unwatch(1 << 27)
        }
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, once, heard.context) == PH_OK)
        sim_play(27, [0, 1000, 1000], [1, 0, 1], 3)
        #expect(await heard.wait(for: 1))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(heard.levels == [[1]])
    }

    /// After `ph_unwatch` or `ph_release` the context may be freed, so no call may come later, nor still run.
    @Test(arguments: [false, true]) func nothingComesAfterTheEnd(release: Bool) {
        for round in 0..<300 {
            #expect(ph_claim(bit(27)) == PH_OK)
            let calls = UnsafeMutablePointer<Int>.allocate(capacity: 1)
            calls.initialize(to: 0)
            let slow: ph_edge_handler = { _, _, context in
                let calls = context!.assumingMemoryBound(to: Int.self)
                calls.pointee += 1
                usleep(50)
                calls.pointee += 1
            }
            #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, slow, calls) == PH_OK)
            for step in 0..<4 { sim_drive(27, Int32((round + step) % 2)) }
            usleep(UInt32(round % 7) * 20)
            #expect((release ? ph_release(bit(27)) : ph_unwatch(bit(27))) == PH_OK)
            let after = calls.pointee
            #expect(after % 2 == 0, "a handler still ran")
            usleep(60)
            #expect(calls.pointee == after)
            calls.deallocate()
        }
    }

    /// Also when the handler has ended its watch itself, or another thread is ending it already.
    @Test(arguments: [0, 1, 2]) func whoEndsAWatchWaitsForTheHandler(way: Int) {
        resetFlags()
        #expect(ph_claim(bit(27)) == PH_OK)
        let once: ph_edge_handler = { _, _, _ in
            _ = ph_unwatch(1 << 27)
            handlerRuns.set()
            handlerMayGoOn.wait()
            handlerIsDone.set()
        }
        let slow: ph_edge_handler = { _, _, _ in
            handlerRuns.set()
            handlerMayGoOn.wait()
            handlerIsDone.set()
        }
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, way == 0 ? once : slow, nil) == PH_OK)
        sim_drive(27, 1)
        #expect(handlerRuns.wait())
        let first = way == 0 ? nil : onAnotherThread { _ = ph_unwatch(1 << 27) }
        if first != nil { usleep(20_000) }
        let ended = onAnotherThread {
            _ = way == 2 ? ph_release(1 << 27) : ph_unwatch(1 << 27)
            other.set(handlerIsDone.value)
        }
        #expect(!ended.wait(milliseconds: 30), "it did not wait")
        handlerMayGoOn.set()
        #expect(ended.wait() && other.value)
        if let first { #expect(first.wait()) }
    }

    /// The handler of the driver that has ended is still at work, and needs the library to go on.
    @Test func aHandlerThatOutlivesTheDriver() async {
        resetFlags()
        let after = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        let handler: ph_edge_handler = { _, _, _ in
            _ = ph_unwatch(1 << 27)
            handlerRuns.set()
            handlerMayGoOn.wait()
            _ = ph_write(1 << 5, 0)
            _ = ph_unwatch(1 << 6)
            handlerIsDone.set()
        }
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, handler, nil) == PH_OK)
        sim_drive(27, 1)
        #expect(handlerRuns.wait())
        sim_restart_driver()
        #expect(ph_write(bit(5), 0) == PH_NO_DRIVER)
        let context = UInt(bitPattern: after.context)
        let watched = onAnotherThread {
            _ = ph_unwatch(1 << 5)
            other.set(ph_claim(1 << 5) == PH_OK && ph_watch(1 << 5, 3, 0, 0, Heard.handler, UnsafeMutableRawPointer(bitPattern: context)) == PH_OK)
        }
        #expect(watched.wait() && other.value, "it hangs")
        sim_drive(5, 0)
        usleep(20_000)
        #expect(after.levels.isEmpty, "two handlers at once")
        handlerMayGoOn.set()
        #expect(handlerIsDone.wait())
        #expect(await after.wait(for: 1))
        #expect(ph_unwatch(bit(5)) == PH_OK)
    }

    /// The driver ends when the edges are on already, and the levels are read once more from the next one, where the pin is somebody else's.
    @Test func theDriverEndsBeforeTheWatchHasBegun() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOEdges), true) {
            sim_restart_driver()
            _ = ph_write(1 << 5, 0)
            _ = ph_claim(1 << 27)
        }
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_NO_DRIVER)
        #expect(ph_release(bit(27)) == PH_OK)
        #expect(!(await heard.wait(for: 1, milliseconds: 20)) && heard.ended == 0)
    }

    /// Another thread notices it, and may even have claimed the pin again.
    @Test(arguments: [false, true]) func theDriverEndsWhileAWatchBegins(isWatching: Bool) async {
        let heard = Heard()
        #expect(ph_claim(bit(6, 27)) == PH_OK)
        if isWatching { #expect(ph_watch(bit(6), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK) }
        sim_at_call(kHeaderGPIOService, UInt32(kGPIORead), true) {
            sim_restart_driver()
            _ = ph_write(1 << 5, 0)
            _ = ph_claim(1 << 27)
        }
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_NO_DRIVER)
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        sim_drive(27, 1)
        #expect(await heard.wait(for: 1), "no edge arrives")
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    /// An edge that waited in the driver while the thread was busy with another handler.
    @Test func aWatchHearsNothingFromBeforeItBegan() async {
        resetFlags()
        let old = Heard(), new = Heard()
        #expect(ph_claim(bit(5, 27)) == PH_OK)
        let busy: ph_edge_handler = { _, _, _ in
            handlerRuns.set()
            handlerMayGoOn.wait()
        }
        #expect(ph_watch(bit(5), Int32(kGPIOEdgesBoth), 0, 0, busy, nil) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, old.context) == PH_OK)
        sim_drive(5, 0)
        #expect(handlerRuns.wait())
        sim_drive(27, 1)
        #expect(ph_unwatch(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, new.context) == PH_OK)
        handlerMayGoOn.set()
        sim_drive(27, 0)
        #expect(await new.wait(for: 1))
        #expect(new.levels == [[0]] && old.levels.isEmpty)
        #expect(ph_unwatch(bit(5, 27)) == PH_OK)
    }

    @Test func twoWatchesOnOnePinAtOnce() async {
        let first = Heard()
        secondWatch.calls.withLock { $0 = [] }
        resetFlags()
        #expect(ph_claim(bit(27)) == PH_OK)
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOEdges), false) {
            _ = onAnotherThread { other.set(ph_watch(1 << 27, 2, 0, 0, Heard.handler, secondWatch.context) == PH_OK) }
            other.wait(milliseconds: 50)
        }
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesRising), 0, 0, Heard.handler, first.context) == PH_OK)
        #expect(other.wait())
        for level in [1, 0, 1, 0] { sim_drive(27, Int32(level)) }
        #expect(await secondWatch.wait(for: 2), "the later one is there, but hears nothing")
        #expect(first.levels.isEmpty)
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    /// What the library believes about its claims has to be what the driver knows.
    @Test func claimingWhileAnotherThreadReleases() {
        resetFlags()
        #expect(ph_claim(bit(18)) == PH_OK)
        sim_at_call(kHeaderGPIOService, UInt32(kGPIORelease), true) {
            _ = onAnotherThread { other.set(ph_claim(1 << 18) == PH_OK) }
            other.wait(milliseconds: 50)
        }
        #expect(ph_release(bit(18)) == PH_OK)
        #expect(other.wait())
        #expect(look()[18].holder == UInt8(kPinApp) && ph_pwm(18, 1_000_000, 0, 0) == PH_OK)
        #expect(ph_release(bit(18)) == PH_OK)
        // And the other way round.
        other.set(false)
        sim_at_call(kHeaderGPIOService, UInt32(kGPIOClaim), true) {
            _ = onAnotherThread { other.set(ph_release(1 << 18) == PH_OK) }
            other.wait(milliseconds: 50)
        }
        #expect(ph_claim(bit(18)) == PH_OK)
        #expect(other.wait())
        #expect(look()[18].holder == UInt8(kPinFree) && ph_pwm(18, 1_000_000, 0, 0) == PH_NOT_CLAIMED)
    }

    /// A signal that somebody left running is what the pin goes back to, whatever the next owner did with it.
    @Test(arguments: 0..<3) func aLeftSignalComesBack(use: Int) {
        #expect(ph_claim(bit(18)) == PH_OK && ph_pwm(18, 4_000_000, 1_000_000, Int32(PH_PWM_HARDWARE)) == PH_OK)
        #expect(ph_keep(bit(18), true) == PH_OK && ph_release(bit(18)) == PH_OK)
        #expect(ph_claim(bit(18)) == PH_OK)
        if use == 1 { #expect(ph_set_up(bit(18), Int32(kGPIOAsIs), Int32(kGPIOPullUp), 0) == PH_OK) }
        if use == 2 { #expect(ph_set_up(bit(18), Int32(kGPIOOutput), Int32(kGPIOPullAsIs), 0) == PH_OK && !sim_pwm(18, nil)) }
        #expect(ph_release(bit(18)) == PH_OK)
        var signal = PWMSignal()
        #expect(sim_pwm(18, &signal) && signal.pulse == 1_000_000 && look()[18].function == 3)
        // Unless somebody puts the pin back.
        #expect(ph_claim(bit(18)) == PH_OK && ph_put_back(bit(18)) == PH_OK && ph_release(bit(18)) == PH_OK)
        #expect(!sim_pwm(18, nil) && look()[18].function == 31)
    }

    /// The simulated wire, which the tests of other libraries need.
    @Test func aPullReachesTheOtherEndOfAWire() {
        sim_connect(22, 27)
        #expect(ph_claim(bit(22, 27)) == PH_OK && ph_set_up(bit(27), Int32(kGPIOInput), Int32(kGPIOPullNone), 0) == PH_OK)
        for (pull, level) in [(kGPIOPullUp, 1), (kGPIOPullDown, 0), (kGPIOPullUp, 1)] {
            #expect(ph_set_up(bit(22), Int32(kGPIOInput), Int32(pull), 0) == PH_OK)
            #expect(look()[22].level == UInt8(level) && look()[27].level == UInt8(level))
        }
        #expect(ph_release(bit(22, 27)) == PH_OK)
    }

    /// Software's signal and hardware's go on, and an input keeps what it would drive.
    @Test func onlyThePullIsSet() {
        #expect(ph_claim(bit(17, 18, 22)) == PH_OK)
        #expect(ph_pwm(17, 4_000_000, 1_000_000, Int32(PH_PWM_SOFTWARE)) == PH_OK && ph_pwm(18, 4_000_000, 1_000_000, Int32(PH_PWM_HARDWARE)) == PH_OK)
        #expect(ph_set_up(bit(22), Int32(kGPIOInput), Int32(kGPIOPullNone), bit(22)) == PH_OK)
        #expect(ph_set_up(bit(17, 18, 22), Int32(kGPIOAsIs), Int32(kGPIOPullUp), 0) == PH_OK)
        #expect(ph_pwm_kind(17) == Int32(PH_PWM_SOFTWARE) && ph_pwm_kind(18) == Int32(PH_PWM_HARDWARE) && sim_pwm(18, nil))
        let pins = look()
        #expect([17, 18, 22].allSatisfy { pins[$0].pull == UInt8(kGPIOPullUp) } && pins[22].output == 0 && pins[22].latch == 1)
        #expect(ph_set_up(bit(22), Int32(kGPIOAsIs), Int32(kGPIOPullUp), bit(22)) == PH_BAD_ARGUMENT)
        #expect(ph_release(bit(17, 18, 22)) == PH_OK)
    }

    @Test(arguments: [false, true]) func aRefusedReleaseEndsNoWatch(byTheDriver: Bool) async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        if byTheDriver { sim_fail_call(kHeaderGPIOService, UInt32(kGPIORelease), kIOReturnNotPrivileged, false) }
        #expect(byTheDriver ? ph_release(bit(27)) == PH_NOT_ALLOWED : ph_release(bit(22, 27)) == PH_NOT_CLAIMED)
        sim_drive(27, 1)
        #expect(await heard.wait(for: 1))
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    @Test func manyEdgesArriveInOrder() async {
        let heard = Heard()
        #expect(ph_claim(bit(27)) == PH_OK)
        #expect(ph_watch(bit(27), Int32(kGPIOEdgesBoth), 0, 0, Heard.handler, heard.context) == PH_OK)
        sim_play(27, [UInt64](repeating: 1000, count: 2000), (0..<2000).map { Int32(($0 + 1) % 2) }, 2000)
        #expect(await heard.wait(for: 2000))
        let events = heard.calls.withLock { $0.flatMap { $0 } }
        #expect(events.count == 2000)
        #expect(zip(events, events.dropFirst()).allSatisfy { $0.time < $1.time && $0.level != $1.level })
        #expect(ph_unwatch(bit(27)) == PH_OK)
    }

    @Test func withoutTheDriver() {
        sim_end()
        var pins = [HeaderPin](repeating: HeaderPin(), count: Int(kHeaderPins))
        #expect(ph_look(&pins) == PH_NO_DRIVER)
        #expect(ph_claim(bit(17)) == PH_NO_DRIVER)
        #expect(String(cString: ph_error_text(Int32(PH_NO_DRIVER))).contains("not a Raspberry Pi"))
    }
} }
