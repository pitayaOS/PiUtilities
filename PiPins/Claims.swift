// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  Claims.swift
//
//  Which object of the program has which pins, and who listens to them. Every call for a pin goes through here.
//

import Dispatch
internal import PiHeader
import Synchronization

/// The edges that were found in one moment.
struct Moment: Sendable {
    /// Counts what this listener was to get, so it sees from it that some are missing.
    var number = 0
    let edges: [(pin: Int, isHigh: Bool)]
    let time: SuspendingClock.Instant
    /// The driver merged edges, or some before this one are missing.
    let hasGap: Bool

    func changes(activeLow: Bool, isAfterGap: Bool) -> [InputPin.Change] {
        edges.sorted { $0.pin < $1.pin }.map { InputPin.Change(pin: $0.pin, isOn: $0.isHigh != activeLow, time: time, isAfterGap: isAfterGap || hasGap) }
    }
}

/// The pins of one object. They go back when the last one who uses them is gone: the object, or a sequence of its changes.
final class Claim: Sendable {
    let pins: [Int]
    private let holding: Holding

    init(_ pins: [Int], debounce: Duration = .zero) throws(PinError) {
        guard !pins.isEmpty, Set(pins).count == pins.count else {
            throw .notPossible("At least one pin is needed, and each only once.")
        }
        if let wrong = pins.first(where: { !(0..<Int(kHeaderPins) ~= $0) }) {
            throw .notPossible("There is no GPIO \(wrong). The header has GPIO 0 to 27.")
        }
        guard let time = debounce.wholeNanoseconds, debounce <= .seconds(3600) else {
            throw .notPossible("Debouncing takes from 0 to an hour.")
        }
        self.pins = pins
        holding = Holding(pins.reduce(0) { $0 | 1 << UInt32($1) }, debounce: time)
        // The object is complete from here on, so `deinit` also runs if this throws. The list of holdings knows whether there is something to give back.
        try Header.claim(holding)
    }

    convenience init(inputs pins: [Int], pull: InputPin.Pull, debounce: Duration) throws(PinError) {
        try self.init(pins, debounce: debounce)
        let pull = switch pull { case .none: kGPIOPullNone; case .up: kGPIOPullUp; case .down: kGPIOPullDown }
        try call { ph_set_up($0, Int32(kGPIOInput), Int32(pull), 0) }
    }

    deinit { Header.release(holding) }

    func call(_ function: (UInt32) -> Int32) throws(PinError) { try Header.call(holding, function) }
    /// For what takes longer: the program's other pins go on meanwhile. Only one thread may do this with the same claim.
    func callSlowly(_ function: () -> Int32) throws(PinError) { try Header.callSlowly(holding, function) }
    func levels() throws(PinError) -> UInt32 { try Header.levels(of: holding) }

    func listen(for duration: Duration?) -> AsyncThrowingStream<Moment, any Error> {
        let start = SuspendingClock.now
        let (stream, listener) = AsyncThrowingStream<Moment, any Error>.makeStream(bufferingPolicy: .bufferingNewest(Int(kGPIOEventsKept)))
        let number: Int, isFirst: Bool
        do throws(PinError) {
            (number, isFirst) = try Header.watch(holding, for: listener, from: start)
        } catch {
            listener.finish(throwing: error)
            return stream
        }
        // Whoever asks for more than some hundred years means for ever.
        guard let duration = duration.map({ max($0, .zero) }), let time = duration.wholeNanoseconds.flatMap(Int.init(exactly:)) else { return stream }
        // Before the watch nobody heard anything.
        let end = (isFirst ? .now : start) + duration
        // Changes from just before the end are still on their way, on a busy Pi for some milliseconds. The first one from after it ends the sequence too, so
        // this is for when nothing changes. What is debounced comes later by that time.
        // Strict, as macOS would let any other timer come up to a tenth later.
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: Holding.news)
        timer.schedule(deadline: .now() + .nanoseconds(time) + .nanoseconds(Int(holding.debounce)) + .milliseconds(50), leeway: .nanoseconds(0))
        timer.setEventHandler { [weak holding] in
            holding?.passOn()
            listener.finish()
        }
        timer.activate()
        holding.end(number, at: end, by: timer)
        return stream
    }
}

/// What the C library's thread and the list of all claims know of a claim. It does not refer to the claim, so neither of them can be the one that ends it.
final class Holding: Sendable {
    typealias Listener = AsyncThrowingStream<Moment, any Error>.Continuation

    /// All listeners are woken here, and nobody ever waits for this queue. To wake a task takes its lock, and Swift holds that while it cancels the task and runs
    /// the program's `onCancel`, which may be waiting for the list's lock to switch a pin. So whoever has that lock, or is awaited by somebody who has it, as
    /// the C library's thread is, must not wake a task himself.
    static let news = DispatchQueue(label: "PiPins news", qos: .userInteractive)

    private struct Hearing {
        let stream: Listener
        let start: SuspendingClock.Instant
        var end: SuspendingClock.Instant?
        var timer: (any DispatchSourceTimer)?
        var count = 0
    }
    private struct State {
        var isLost = false, isWatched = false
        var listeners: [Int: Hearing] = [:]
        /// On their way to the listeners, at most twice as many as one of them keeps.
        var waiting: [(moment: Moment, listeners: [(stream: Listener, number: Int)])] = []
        /// Their time is over, and all of theirs is in `waiting`.
        var ended: [Listener] = []
        var lastListener = 0
    }

    let mask: UInt32
    let debounce: UInt64
    /// The C library's thread takes this lock, and Swift does while it cancels a task. So nobody calls the C library or a listener with it.
    private let state = Mutex(State())

    init(_ mask: UInt32, debounce: UInt64) {
        self.mask = mask
        self.debounce = debounce
    }

    /// These two are changed only with the list's lock.
    var isLost: Bool { get { state.withLock { $0.isLost } } set { state.withLock { $0.isLost = newValue } } }
    var isWatched: Bool { get { state.withLock { $0.isWatched } } set { state.withLock { $0.isWatched = newValue } } }
    var isHeard: Bool { state.withLock { !$0.listeners.isEmpty } }

    /// With the list locked: otherwise the listener could hear the rest of a watch that is just being ended, then the next one, and nothing of the hole between.
    func add(_ listener: Listener, from start: SuspendingClock.Instant) -> Int {
        state.withLock { state in
            state.lastListener += 1
            let number = state.lastListener
            // Not in here: Swift holds the lock of the task that is being cancelled during this call, and `ph_unwatch()` waits for a handler that is at work.
            listener.onTermination = { [weak self] _ in
                guard let self, remove(number) else { return }
                DispatchQueue.global(qos: .utility).async { Header.unwatchIfUnheard(self) }
            }
            state.listeners[number] = Hearing(stream: listener, start: start)
            return number
        }
    }

    /// The listener gets nothing from after the end, however late the timer is: whoever counts pulses for a second wants those of a second. The timer ends with
    /// the listener, also if that is gone already.
    func end(_ number: Int, at end: SuspendingClock.Instant, by timer: any DispatchSourceTimer) {
        state.withLock { state in
            guard state.listeners[number] != nil else { return timer.cancel() }
            state.listeners[number]?.end = end
            state.listeners[number]?.timer = timer
        }
    }

    /// True if it was the last one.
    private func remove(_ number: Int) -> Bool {
        state.withLock { state in
            state.listeners.removeValue(forKey: number)?.timer?.cancel()
            return state.listeners.isEmpty
        }
    }

    /// On the C library's thread, one call at a time. No code of the program runs here, and no task is woken.
    func hear(_ events: UnsafeBufferPointer<HeaderEvent>) {
        guard let first = events.first else {
            // The driver has ended. Not from this thread: whoever has the list's lock may be waiting for it.
            DispatchQueue.global(qos: .userInitiated).async { Header.lose(self) }
            return
        }
        let edges = events.map { (pin: Int($0.pin), isHigh: $0.level != 0) }, hasGap = events.contains { $0.flags != 0 }
        // Swift's clock and the driver's times are the same clock.
        let time = SuspendingClock().systemEpoch + .nanoseconds(Int64(ph_nanoseconds(first.time)))
        let isFirst = state.withLock { state in
            let isIdle = state.waiting.isEmpty && state.ended.isEmpty
            var listeners: [(stream: Listener, number: Int)] = []
            for (key, listener) in state.listeners {
                if let end = listener.end, time > end {
                    state.ended.append(listener.stream)
                    state.listeners.removeValue(forKey: key)?.timer?.cancel()
                } else if time + .nanoseconds(Int64(debounce)) >= listener.start {
                    // Not what was still on its way when it began. A change is one when it has become steady.
                    listeners.append((listener.stream, listener.count))
                    state.listeners[key]?.count += 1
                }
            }
            // Faster than they can be passed on: the oldest are lost, as in a listener that is not asked. The numbers show it.
            if state.waiting.count == 2 * Int(kGPIOEventsKept) { state.waiting.removeFirst(Int(kGPIOEventsKept)) }
            if !listeners.isEmpty { state.waiting.append((Moment(edges: edges, time: time, hasGap: hasGap), listeners)) }
            return isIdle && !(state.waiting.isEmpty && state.ended.isEmpty)
        }
        if isFirst { Self.news.async { self.passOn() } }
    }

    /// Only on the queue for news.
    func passOn() {
        let (waiting, ended) = state.withLock { state in
            defer { (state.waiting, state.ended) = ([], []) }
            return (state.waiting, state.ended)
        }
        for (var moment, listeners) in waiting {
            for listener in listeners {
                moment.number = listener.number
                listener.stream.yield(moment)
            }
        }
        for listener in ended { listener.finish() }
    }

    /// After the changes that came before.
    func finish(_ error: PinError) {
        let listeners = state.withLock { $0.listeners.values.map(\.stream) }
        Self.news.async { for listener in listeners { listener.finish(throwing: error) } }
    }
}

/// The process's claims. The C library does not count them: a second claim of a pin succeeds, and one release ends both. And after the driver has ended it
/// knows only that a claim is gone, not whose it was. So every call for a pin goes through here.
enum Header {
    /// Held during the calls, so that no pin changes its owner between the question whose it is and the call. Some of them wait for a handler of ours, which
    /// is safe because a handler never takes this lock, and never waits for somebody who does.
    private static let table = Mutex<[Holding]>([])

    static func claim(_ new: Holding) throws(PinError) {
        try table.withLock { table throws(PinError) in
            let (error, pins) = findLost(in: table)
            guard error == PH_OK else { throw PinError(error) }
            // Also what C or Python code of this process has: it would lose the pin when our object ends.
            if let ours = pins.first(where: { new.mask >> UInt32($0.id) & 1 == 1 && $0.holder == .thisProgram }) {
                throw .inUse(pin: ours.id, by: .thisProgram)
            }
            let result = ph_claim(new.mask)
            guard result == PH_OK else {
                throw result == PH_BUSY ? holder(of: new.mask) ?? .failed(result) : PinError(result)
            }
            table.append(new)
        }
    }

    static func release(_ holding: Holding) {
        table.withLock { table in
            // Not there: the claim was refused, and the pins are somebody else's.
            guard let place = table.firstIndex(where: { $0 === holding }) else { return }
            unwatch(holding)
            if !holding.isLost { ph_release(holding.mask) }
            table.remove(at: place)
        }
    }

    static func call(_ holding: Holding, _ function: (UInt32) -> Int32) throws(PinError) {
        try table.withLock { table throws(PinError) in try call(holding, in: table, function) }
    }

    /// Without the lock. Only when the driver has ended may the pins go to another object of the program meanwhile, and then what the function has got does not count.
    static func callSlowly(_ holding: Holding, _ function: () -> Int32) throws(PinError) {
        guard !holding.isLost else { throw .lost }
        let error = function()
        guard error != PH_OK || holding.isLost else { return }
        try call(holding) { _ in error }
    }

    private static func call(_ holding: Holding, in table: [Holding], _ function: (UInt32) -> Int32) throws(PinError) {
        guard !holding.isLost else { throw .lost }
        let error = function(holding.mask)
        switch Int(error) {
        case PH_OK: return
        case PH_NO_DRIVER, PH_NOT_CLAIMED:
            _ = findLost(in: table)
            // Not lost: only PWM's driver has ended.
            throw holding.isLost ? .lost : .notPossible("The header's driver has no hardware for this now.")
        case PH_BUSY: throw .notPossible("Another pin is using the hardware that this needs.")
        default: throw PinError(error)
        }
    }

    /// Looks instead of reading: `ph_read()` goes on giving levels when the pin is not ours any more.
    static func levels(of holding: Holding) throws(PinError) -> UInt32 {
        try table.withLock { table throws(PinError) in
            let (error, pins) = findLost(in: table)
            guard !holding.isLost else { throw .lost }
            guard error == PH_OK else { throw PinError(error) }
            return pins.reduce(0) { $1.isHigh == true ? $0 | 1 << UInt32($1.id) : $0 } & holding.mask
        }
    }

    /// One watch for all listeners of the pins, as a second one would replace the first. Gives the listener's number, and whether the watch began for it.
    static func watch(_ holding: Holding, for listener: Holding.Listener, from start: SuspendingClock.Instant) throws(PinError) -> (Int, isFirst: Bool) {
        try table.withLock { table throws(PinError) in
            let number = holding.add(listener, from: start)
            guard !holding.isWatched || holding.isLost else { return (number, false) }
            // The list keeps the holding until the watch is over.
            let context = Unmanaged.passUnretained(holding).toOpaque()
            try call(holding, in: table) { mask in
                ph_watch(mask, Int32(kGPIOEdgesBoth), holding.debounce, Int32(PH_REPORT_STEADY), { events, count, context in
                    guard let context else { return }
                    Unmanaged<Holding>.fromOpaque(context).takeUnretainedValue().hear(UnsafeBufferPointer(start: events, count: count))
                }, context)
            }
            holding.isWatched = true
            return (number, true)
        }
    }

    static func unwatchIfUnheard(_ holding: Holding) {
        table.withLock { _ in
            if !holding.isHeard { unwatch(holding) }
        }
    }

    /// With the list locked. No handler runs for these pins after it.
    private static func unwatch(_ holding: Holding) {
        guard holding.isWatched else { return }
        ph_unwatch(holding.mask)
        holding.isWatched = false
    }

    /// The C library has said that the driver ended, and that this watch is over.
    static func lose(_ holding: Holding) {
        table.withLock { _ in
            holding.isWatched = false
            lost(holding)
        }
    }

    /// With the list locked.
    private static func lost(_ holding: Holding) {
        guard !holding.isLost else { return }
        holding.isLost = true
        unwatch(holding)
        holding.finish(.lost)
    }

    /// Looks at the pins, and tells everybody who has lost theirs. They stay lost, even if the pin is free: a motor must not start again without anybody
    /// deciding it. Their watches end here, before somebody can claim the pins anew: afterwards nothing of theirs may touch them.
    private static func findLost(in table: [Holding]) -> (error: Int32, pins: [PinStatus]) {
        let (error, pins) = look()
        guard error == PH_OK || error == PH_NO_DRIVER else { return (error, []) }
        let ours = pins.reduce(UInt32(0)) { $1.holder == .thisProgram ? $0 | 1 << UInt32($1.id) : $0 }
        for holding in table where holding.mask & ~ours != 0 {
            lost(holding)
        }
        return (error, pins)
    }

    static func look() -> (error: Int32, pins: [PinStatus]) {
        var pins = [HeaderPin](repeating: HeaderPin(), count: Int(kHeaderPins))
        var error = ph_look(&pins)
        // Perhaps this call was the first to notice that the driver had ended, and it is back already.
        if error == PH_NO_DRIVER { error = ph_look(&pins) }
        return (error, error == PH_OK ? pins.enumerated().map(PinStatus.init) : [])
    }

    /// Who has one of these pins. A bus does not stand in its own way.
    static func holder(of mask: UInt32, for bus: String? = nil) -> PinError? {
        for pin in look().pins where mask >> UInt32(pin.id) & 1 == 1 {
            switch pin.holder {
            case .nobody, .leftBy: continue
            case .bus(let name) where name == bus: continue
            default: return .inUse(pin: pin.id, by: pin.holder)
            }
        }
        return nil
    }
}

extension Duration {
    /// `nil` if it is below 0 or beyond some 500 years.
    var wholeNanoseconds: UInt64? {
        let (seconds, rest) = components
        guard self >= .zero, seconds < 1 << 34 else { return nil }
        return UInt64(seconds) * 1_000_000_000 + UInt64(rest / 1_000_000_000)
    }
}
