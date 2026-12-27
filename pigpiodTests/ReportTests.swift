// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import Testing

private func play(_ pin: Int32, _ changes: [(microseconds: UInt64, level: Int32)]) {
    sim_play(pin, changes.map { $0.microseconds * 1000 }, changes.map(\.level), changes.count)
}

extension AllTests { @Suite final class ReportTests: ServerCase {
    private lazy var client = Client(port: port)
    private lazy var listening = Listening(port: port)

    init() throws { try super.init() }

    @Test func edgesHaveTheTimeOfTheInterrupt() throws {
        client.call(.MODES, 17, 0)
        #expect(listening.listen(17) == Reply(0))
        play(17, [(0, 1), (3000, 0), (2000, 1)])
        let edges = try (0..<3).map { _ in try #require(listening.edge(17)) }
        #expect(edges.map(\.level) == [1, 0, 1] && edges[1].tick - edges[0].tick == 3000 && edges[2].tick - edges[1].tick == 2000)
        let tick = UInt32(bitPattern: client.call(.TICK).result)
        #expect(tick &- edges[2].tick < 1_000_000, "the same clock, and never ahead")
    }

    /// The pull changes the level. Clients compare with what they know, so without a word about that the first press looks like no change.
    @Test(arguments: 1...10) func firstPressAfterThePullIsSwitchedOn(_: Int) {
        _ = listening
        let button = listening.commands
        button.call(.MODES, 17, 0)
        button.call(.PUD, 17, 2)
        // It is there before the answer.
        #expect(listening.rest(17, milliseconds: 0) == [1])
        listening.listen(17)
        sim_drive(17, 0)
        sim_drive(17, 1)
        #expect(listening.edges(17, 2) == [0, 1] && listening.rest(17).isEmpty)
    }

    /// The same without set_mode: the chip's own pull tells the level, as nobody can read the pin yet.
    @Test func pinThatNobodySetUp() {
        #expect(pin(5).blind == 1 && pin(5).pull == kGPIOPullUp && pin(17).pull == kGPIOPullDown)
        listening.listen(5, 17)
        sim_drive(5, 0)
        #expect(listening.edges(5, 1) == [0])
        sim_drive(17, 1)
        #expect(listening.edges(17, 1) == [1])
        #expect(!lines.has("was not set up"))
    }

    /// Its level is wrong in what the client knows. The edge itself is told, whatever the other one before it.
    @Test func pinThatNobodySetUpAndThatIsHeld() {
        sim_drive(17, 1)
        listening.listen(17)
        #expect(lines.has("GPIO 17 was not set up"))
        // Another pin's report must not bring a false edge.
        listening.commands.call(.MODES, 22, 0)
        sim_drive(22, 1)
        #expect(listening.edges(22, 1) == [1])
        sim_drive(17, 0)
        #expect(listening.edges(17, 2) == [1, 0])
    }

    /// `while True: pi.wait_for_edge(17, FALLING_EDGE)`, and the button is let go while nobody waits
    @Test func waitingInALoop() {
        let commands = listening.commands
        commands.call(.MODES, 17, 0)
        commands.call(.PUD, 17, 2)
        listening.rest(17)
        for _ in 0..<20 {
            listening.listen(17)
            sim_drive(17, 0)
            #expect(listening.edges(17, 1) == [0])
            listening.listen()
            sim_drive(17, 1)
            #expect(listening.edges(17, 1) == [1])
        }
    }

    @Test func aRefusedPinDoesNotSilenceTheOthers() {
        sim_occupy(22, "other")
        #expect(listening.listen(17, 22) == Reply(.inUse) && lines.has("Nobody hears of edges on GPIO 22: GPIO 22 is in use by other"))
        sim_drive(17, 1)
        #expect(listening.edges(17, 1) == [1])
    }

    /// They may come in more than one report, as each pin is watched for itself.
    @Test func pinsThatChangeTogetherHaveOneTime() throws {
        for pin in [17, 22, 27] { client.call(.MODES, pin, 0) }
        listening.listen(17, 22, 27)
        sim_drive_together(1 << 17 | 1 << 22 | 1 << 27, 1 << 17 | 1 << 27)
        let first = try #require(listening.reports.report())
        var last = first
        while last.level(17) == 0 || last.level(27) == 0 { last = try #require(listening.reports.report()) }
        #expect(last.tick == first.tick && last.level(22) == 0 && listening.reports.isQuiet())
    }

    @Test func outputsThatAreSetTogether() throws {
        for pin in [17, 22] { client.call(.WRITE, pin, 0) }
        listening.listen(17, 22)
        #expect(client.call(.BS1, 1 << 17 | 1 << 22) == Reply(0))
        let first = try #require(listening.reports.report())
        var last = first
        while last.level(17) == 0 || last.level(22) == 0 { last = try #require(listening.reports.report()) }
        #expect(last.tick == first.tick)
    }

    /// Every client compares with the last word it has got, so it needs a right one.
    @Test func everybodyKnowsWhatWasWritten() {
        let other = Listening(port: port)
        listening.commands.call(.WRITE, 17, 1)
        #expect(other.edges(17, 1) == [1])
        other.listen(17)
        listening.commands.call(.WRITE, 17, 0)
        #expect(other.edges(17, 1) == [0] && other.rest(17).isEmpty)
    }

    /// Its first word is right, also if something happened while it connected.
    @Test func whoConnectsWhileAPinChanges() throws {
        client.call(.MODES, 17, 0)
        client.call(.FG, 17, 100_000)
        listening.listen(17)
        sim_drive(17, 1)
        let late = Listening(port: port)
        late.listen(17)
        #expect(late.edges(17, 2) == [0, 1])
        client.call(.FG, 17, 0)
        let commands = Client(port: port), reports = Client(port: port)
        #expect(reports.call(.BR1).result >> 17 & 1 == 1)
        sim_drive(17, 0)
        #expect(listening.edges(17, 2) == [1, 0])
        let handle = Int(reports.call(.NOIB).result)
        let now = try #require(reports.report())
        commands.call(.NB, handle, 1 << 17)
        sim_drive(17, 1)
        let next = try #require(reports.report())
        #expect(now.level(17) == 0 && next.level(17) == 1 && next.tick > now.tick && reports.isQuiet())
    }

    @Test func aSignalThatNobodyWantsAnyMore() {
        client.call(.PWM, 17, 128)
        let other = Listening(port: port)
        do {
            let short = Listening(port: port)
            short.listen(17)
            #expect(short.edges(17, 4).count == 4)
        }
        #expect(eventually { other.rest(17, milliseconds: 0); return other.reports.isQuiet(milliseconds: 50) }, "its connection has ended")
        listening.listen(17)
        #expect(listening.edges(17, 4).count == 4)
        // As pigpio.py does it: edges may come before the answer, so nobody waits for that.
        listening.reports.send(Client.frame(Command.NC.rawValue, UInt32(listening.handle), 0, []))
        #expect(eventually { other.rest(17, milliseconds: 0); return other.reports.isQuiet(milliseconds: 50) }, "it said that it is done")
    }

    @Test func edgesThatCameTooFast() throws {
        client.call(.MODES, 17, 0)
        listening.listen(17)
        // Up and down again before anybody looked: both are told, at the same time.
        sim_merge(17, 0, Int32(kEventMerged))
        let up = try #require(listening.reports.report()), down = try #require(listening.reports.report())
        #expect(up.level(17) == 1 && down.level(17) == 0 && up.tick == down.tick && down.number == up.number + 1)
        // Lost ones leave a gap in the numbers.
        sim_merge(17, 1, Int32(kEventAfterLoss))
        let next = try #require(listening.reports.report())
        #expect(next.level(17) == 1 && next.number == down.number + 2 && listening.reports.isQuiet())
    }

    @Test func everyListenerHearsOfEveryWatchedPin() throws {
        let other = Listening(port: port)
        listening.listen(17)
        sim_drive(17, 1)
        #expect(listening.edges(17, 1) == [1])
        #expect(try #require(other.reports.report()).level(17) == 1)
        // And who begins later begins with the right level.
        let late = Listening(port: port)
        late.listen(17)
        sim_drive(17, 0)
        #expect(late.edges(17, 1) == [0])
    }

    /// Listening borrows a pin until the client ends. It keeps the pin between two callbacks, or it would miss what happens there.
    @Test func aPinThatWasOnlyListenedToGoesBack() {
        do {
            let short = Listening(port: port)
            short.listen(17, 22)
            short.commands.call(.MODES, 22, 0)
            short.listen()
            #expect(pin(17).holder == kPinApp && pin(22).holder == kPinApp)
            sim_drive(17, 1)
            short.listen(17)
            sim_drive(17, 0)
            #expect(short.edges(17, 2) == [1, 0])
        }
        #expect(eventually { pin(17).holder == kPinFree })
        #expect(pin(22).holder == kPinApp, "this one was set")
    }

    /// The client ends while the driver is away: nobody needs the pin when it comes back.
    @Test func aBorrowedPinDoesNotComeBack() {
        listening.listen(27)
        do {
            let short = Listening(port: port)
            short.listen(17)
            sim_driver_away(true)
            sim_restart_driver()
            #expect(eventually { client.call(.WRITE, 22, 1) == Reply(.initFailed) })
        }
        usleep(50_000)
        sim_driver_away(false)
        #expect(eventually { pin(27).holder == kPinApp } && pin(17).holder == kPinFree)
    }

    @Test func outputs() {
        listening.commands.call(.WRITE, 17, 1)
        listening.listen(17)
        listening.commands.call(.WRITE, 17, 0)
        #expect(listening.edges(17, 2) == [1, 0], "the first is what was written before")
        listening.commands.call(.WRITE, 17, 1)
        #expect(listening.edges(17, 1) == [1])
    }

    /// PWM on a pin that was an input once: nobody listens, so nobody gets thousands of reports.
    @Test func outputsThatNobodyWantsAreQuiet() {
        listening.commands.call(.MODES, 17, 0)
        listening.commands.call(.PWM, 17, 128)
        _ = listening.rest(17)
        #expect(listening.reports.isQuiet(milliseconds: 50))
        listening.listen(17)
        #expect(listening.edges(17, 4).count == 4)
    }

    @Test func glitchFilter() throws {
        client.call(.MODES, 17, 0)
        client.call(.FG, 17, 1000)
        listening.listen(17)
        func time() -> UInt32 { UInt32(truncatingIfNeeded: clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000) }
        let before = time()
        play(17, [(0, 1), (300, 0), (300, 1)])
        let after = time()
        let edge = try #require(listening.edge(17))
        #expect(edge.level == 1 && listening.rest(17).isEmpty)
        // Its time is when it had been steady for so long: 600 us, and the filter's 1000. On a busy Mac there may be much between the two looks at the clock.
        #expect(edge.tick &- before >= 1600 && edge.tick &- before <= after &- before + 1000, "\(edge.tick &- before) of \(after &- before)")
        client.call(.FG, 17, 0)
        play(17, [(0, 0), (50, 1)])
        #expect(listening.edges(17, 2) == [0, 1])
    }

    @Test func watchdog() throws {
        let other = Listening(port: port)
        client.call(.MODES, 17, 0)
        listening.listen(17)
        let start = UInt32(bitPattern: client.call(.TICK).result)
        #expect(client.call(.WDOG, 17, 20) == Reply(0))
        let ticks = try (0..<5).map { _ in
            let report = try #require(listening.reports.report())
            #expect(report.flags == 32 | 17)
            return report.tick
        }
        #expect(ticks[4] &- start >= 100_000 && zip(ticks, ticks.dropFirst()).allSatisfy(<))
        #expect(client.call(.WDOG, 17, 0) == Reply(0))
        _ = listening.rest(17)
        #expect(listening.reports.isQuiet(milliseconds: 60) && other.reports.isQuiet(), "only for those who listen to the pin")
        // An edge begins the time anew.
        client.call(.WDOG, 17, 200)
        usleep(100_000)
        sim_drive(17, 1)
        let edge = try #require(listening.reports.report()), silence = try #require(listening.reports.report())
        #expect(edge.flags == 0 && silence.flags == 32 | 17 && silence.tick - edge.tick >= 200_000)
    }

    @Test func events() throws {
        #expect(client.call(.EVT, 5) == Reply(0) && listening.reports.isQuiet())
        #expect(client.call(.EVM, listening.handle, 1 << 5) == Reply(0) && client.call(.EVT, 5) == Reply(0) && client.call(.EVT, 6) == Reply(0))
        #expect(try #require(listening.reports.report()).flags == 128 | 5 && listening.reports.isQuiet())
    }

    /// pigpio.py ends its listening on the second connection, and its thread waits for the answer there.
    @Test func theEndIsAnsweredOnTheSecondConnection() {
        listening.listen(17)
        #expect(listening.reports.call(.NC, listening.handle) == Reply(0))
        sim_drive(17, 1)
        #expect(listening.reports.isQuiet() && listening.reports.call(.PIGPV) == Reply(79), "and the connection stays")
        #expect(client.call(.NB, listening.handle, 1) == Reply(.badHandle))
    }

    @Test func thirtyTwoListeners() {
        var clients = (0..<32).map { _ in Client(port: port) }
        #expect(clients.map { $0.call(.NOIB).result } == Array(0..<32))
        #expect(client.call(.NOIB) == Reply(.noHandle))
        #expect(clients[3].call(.NOIB) == Reply(3), "a connection has one, and the old one ends")
        clients.remove(at: 7)
        #expect(eventually { client.call(.NOIB) == Reply(7) })
    }

    @Test func aClientThatDoesNotReadHoldsNobodyUp() {
        let lazy = Client(port: port)
        lazy.call(.NOIB)
        client.call(.EVM, 0, 1)
        client.call(.EVM, listening.handle, 2)
        // More than the socket and the server keep for it
        let one = Client.frame(Command.EVT.rawValue, 0, 0, [])
        for _ in 0..<200 {
            client.send((0..<1000).flatMap { _ in one })
            #expect(client.receive(16_000).count == 16_000)
        }
        #expect(lines.has("does not fetch its reports"))
        client.call(.EVT, 1)
        let own = listening.reports.report()
        #expect(own?.flags == 129)
        // What it misses shows in the numbers, and what it gets is whole.
        var numbers: [UInt16] = []
        while !lazy.isQuiet(milliseconds: 200), let report = lazy.report() {
            #expect(report.flags == 128)
            numbers.append(report.number)
        }
        #expect(numbers.count > 80_000 && numbers.count < 200_000, "\(numbers.count)")
        client.call(.EVT, 0)
        #expect(lazy.report()?.number != numbers.last! &+ 1)
    }

    // MARK: The driver ends

    @Test func inputsComeBackAndOutputsDoNot() throws {
        client.call(.MODES, 17, 0)
        client.call(.PUD, 17, 2)
        client.call(.WRITE, 22, 1)
        client.call(.PWM, 18, 100)
        listening.listen(17)
        sim_restart_driver()
        #expect(eventually { pin(17).holder == kPinApp && pin(17).pull == kGPIOPullUp })
        #expect(lines.has("driver has ended") && pin(22).holder == kPinFree && pin(22).output == 0 && pin(18).holder == kPinFree)
        sim_drive(17, 0)
        #expect(listening.edges(17, 1) == [0])
        #expect(client.call(.GDC, 18) == Reply(.notPWM))
        #expect(client.call(.BS1, 1 << 22) == Reply(.somePermitted) && lines.has("GPIO 22 is no output any more"))
        #expect(client.call(.WRITE, 22, 1) == Reply(0) && pin(22).level == 1 && client.call(.BC1, 1 << 22) == Reply(0) && client.call(.PWM, 18, 50) == Reply(0))
    }

    /// A script for HC-SR04 sets the modes once, and then only asks for pulses.
    @Test func triggerAfterTheEnd() {
        client.call(.MODES, 17, 1)
        listening.listen(17)
        for _ in 0..<2 {
            sim_restart_driver()
            for _ in 0..<2 {
                #expect(client.call(.TRIG, 17, 10, number: 1) == Reply(0) && pin(17).output == 1)
                #expect(listening.edges(17, 2) == [1, 0])
            }
        }
    }

    @Test func aPullAloneComesBack() {
        client.call(.PUD, 17, 2)
        #expect(client.call(.READ, 17) == Reply(1))
        sim_restart_driver()
        #expect(client.call(.READ, 17) == Reply(1))
        #expect(eventually { pin(17).pull == kGPIOPullUp })
        // It does not take a command for this very pin.
        sim_restart_driver()
        client.call(.READ, 22)
        #expect(eventually { pin(17).pull == kGPIOPullUp && pin(17).holder == kPinApp })
    }

    @Test func ticksNeverGoBack() {
        let listener = Listener(Connection(socket(AF_INET, SOCK_STREAM, 0)), told: 0), start = listener.lastTick
        #expect(listener.tick(start + 10) == UInt32(truncatingIfNeeded: start + 10))
        #expect(listener.tick(start + 5) == UInt32(truncatingIfNeeded: start + 10))
        // They begin again at 0 after 71 minutes, and that is not back.
        let end = (start >> 32 + 1) << 32
        #expect(listener.tick(end - 1) == .max && listener.tick(end) == 0)
        listener.connection.end()
    }

    /// It sleeps when nothing happens, also after it has been woken.
    @Test func idlenessCostsNothing() {
        client.call(.WDOG, 17, 1000)
        client.call(.WDOG, 17, 0)
        let isIdle = (0..<5).contains { _ in
            let before = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            usleep(200_000)
            return clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - before < 20_000_000
        }
        #expect(isIdle)
    }

    @Test func aWatchedOutputIsHeardAgain() throws {
        client.call(.WRITE, 17, 0)
        listening.listen(17)
        sim_driver_away(true)
        sim_restart_driver()
        #expect(eventually { client.call(.WRITE, 17, 1) == Reply(.initFailed) })
        sim_driver_away(false)
        var ticks: [UInt32] = []
        for level in [1, 0, 1] {
            #expect(eventually { client.call(.WRITE, 17, level) == Reply(0) })
            let edge = try #require(listening.edge(17))
            #expect(edge.level == level)
            ticks.append(edge.tick)
            usleep(2000)
        }
        #expect(ticks[0] < ticks[1] && ticks[1] < ticks[2])
        client.call(.PWM, 17, 128)
        #expect(listening.edges(17, 4).allSatisfy { $0 != nil })
    }

    @Test func theFilterComesBack() {
        client.call(.MODES, 17, 0)
        client.call(.FG, 17, 20_000)
        listening.listen(17)
        sim_restart_driver()
        #expect(eventually { pin(17).holder == kPinApp })
        play(17, [(0, 1), (1000, 0)])
        #expect(listening.rest(17, milliseconds: 60).isEmpty)
    }

    /// The first command after it finds the driver again by itself.
    @Test(arguments: [Command.WRITE, .MODES, .PUD, .PWM, .SERVO]) func firstCommandAfterTheEnd(command: Command) {
        client.call(command, 22, 1)
        sim_restart_driver()
        #expect(client.call(command, 22, command == .SERVO ? 1500 : 1) == Reply(0) && pin(22).holder == kPinApp)
    }

    @Test func whileTheDriverIsAway() {
        listening.listen(17)
        sim_driver_away(true)
        sim_restart_driver()
        #expect(eventually { client.call(.WRITE, 22, 1) == Reply(.initFailed) })
        #expect(client.call(.BR1) == Reply(0) && client.call(.TICK).result != 0 && client.call(.READ, 17) == Reply(.initFailed))
        #expect(listening.listen(17, 27) == Reply(.initFailed), "noted all the same")
        sim_driver_away(false)
        #expect(eventually { pin(17).holder == kPinApp && pin(27).holder == kPinApp })
        sim_drive(27, 1)
        #expect(listening.edges(27, 1) == [1])
    }
} }

extension AllTests { @Suite final class SignOfLifeTests: ServerCase {
    init() throws { try super.init(signOfLife: 50_000) }

    @Test func signOfLife() throws {
        let listening = Listening(port: port)
        let first = try #require(listening.reports.report()), second = try #require(listening.reports.report())
        #expect(first.flags == 64 && second.flags == 64 && second.tick - first.tick >= 50_000)
    }
} }
