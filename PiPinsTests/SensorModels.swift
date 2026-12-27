// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Dispatch
import Foundation
import PiHeader.Simulation
import Synchronization

/// Sensors as their makers' data sheets describe them. They know nothing of the code that asks them.
///
/// A DS18B20: a machine that gets bits, answers a reset, and says bits when it is asked for them.
final class ThermometerModel {
    private enum State { case off, rom, match, search, command, says, measures }

    let address: [UInt8]
    var raw = 0x0191                    // 25.0625 degrees
    var memory: [UInt8] = [0x50, 0x05, 75, 70, 0x7F, 0xFF, 0x0C, 0x10]      // 85 degrees until it has measured
    var isThere = true, hasPower = true, isSilent = false
    /// So many commands to measure do not reach it, so many answers have a wrong bit, and so many looks find it still measuring.
    var deaf = 0, spoiled = 0, takes = 2
    /// So many searches hear one bit of its address wrongly, and at this bit somebody pulls it out.
    var noise = 0, leavesAt: Int?
    /// So many times its power goes off for a moment while it measures.
    var falters = 0
    private(set) var conversions = 0
    private var state = State.off, bits: [Bool] = [], out: [Bool] = [], place = 0, left = 0

    init(_ number: UInt8, kind: UInt8 = 0x28) {
        let body = [kind, number, 0, 0, 0, 0, 0]
        address = body + [Self.checksum(body)]
    }

    /// Bit by bit, as the sheet draws it.
    static func checksum(_ bytes: [UInt8]) -> UInt8 {
        var register: UInt8 = 0
        for byte in bytes {
            for place in 0..<8 {
                let feedback = (register ^ byte >> UInt8(place)) & 1
                register >>= 1
                if feedback == 1 { register ^= 0b1000_1100 }
            }
        }
        return register
    }

    func reset() -> Bool {
        (state, bits, out) = (.rom, [], [])
        return isThere
    }

    /// Whether it leaves the line alone.
    func slot(_ sent: Bool) -> Bool {
        guard isThere else { return true }
        switch state {
        case .off: return true
        case .search:
            let step = place % 3
            if place / 3 == leavesAt {
                isThere = false
                return true
            }
            let bit = (address[place / 24] >> UInt8(place / 3 % 8) & 1 == 1) != (place / 3 == 20 && noise > 0)
            if place / 3 == 20, step == 2, noise > 0 { noise -= 1 }
            place += 1
            if step < 2 { return bit != (step == 1) }
            if sent != bit { state = .off } else if place == 192 { state = .command }
        case .says: return out.isEmpty ? true : out.removeFirst()
        case .measures:
            left -= 1
            if left == 0, falters > 0 {
                falters -= 1
                (state, memory[0], memory[1]) = (.off, 0x50, 0x05)
                return true
            }
            if left == 0 { (memory[0], memory[1]) = (UInt8(raw & 0xFF), UInt8(raw >> 8 & 0xFF)) }
            return left <= 0
        case .match:
            bits.append(sent)
            if bits.count == 64 { (state, bits) = (bits == Self.bits(address) ? .command : .off, []) }
        case .rom, .command:
            bits.append(sent)
            guard bits.count == 8 else { return true }
            let value = bits.enumerated().reduce(0) { $0 | ($1.element ? 1 : 0) << $1.offset }
            bits = []
            if state == .rom {
                (state, place) = ([0xF0: .search, 0x55: .match, 0xCC: .command][value] ?? .off, 0)
            } else {
                begin(value)
            }
        }
        return true
    }

    private func begin(_ command: Int) {
        state = .off
        switch command {
        case 0x44 where deaf > 0: deaf -= 1
        case 0x44:
            conversions += 1
            (state, left) = (.measures, takes)
        case 0xBE:
            var bytes = memory + [Self.checksum(memory)]
            if spoiled > 0 {
                spoiled -= 1
                bytes[0] ^= 4
            }
            (state, out) = (.says, isSilent ? Array(repeating: false, count: 72) : Self.bits(bytes))
        case 0xB4: (state, out) = (.says, [hasPower])
        default: break
        }
    }

    private static func bits(_ bytes: [UInt8]) -> [Bool] { bytes.flatMap { byte in (0..<8).map { byte >> UInt8($0) & 1 == 1 } } }
}

/// All that hang on one line: who pulls it low wins. It has to live as long as somebody asks.
final class LineModel {
    let sensors: [ThermometerModel]

    init(_ pin: Int32, _ sensors: ThermometerModel...) {
        self.sensors = sensors
        sim_wire_device(pin, { context, kind, bit in
            let all = Unmanaged<LineModel>.fromOpaque(context!).takeUnretainedValue().sensors
            return kind == 1 ? !all.filter { $0.reset() }.isEmpty : all.map { $0.slot(bit) }.allSatisfy(\.self)
        }, Unmanaged.passUnretained(self).toOpaque())
    }
}

/// An HX711, pages 4 and 5 of its sheet, but a hundred times as fast to settle. The number of pulses chooses what the next value is of.
final class ScalesModel: Sendable {
    struct State {
        var words: [Int: UInt32] = [25: 0x123456, 26: 0xFEDCBA, 27: 0x000777]
        /// Its next words of channel A, before that one.
        var queue: [UInt32] = []
        var pulses = 0, next = 25, of = 25, restarts = 0, wrong = 0
        /// Counts what was begun, so that only the last one comes.
        var turn = 0
        var isReady = false, isThere = true
        /// Milliseconds from one word to the next, and after another input or a restart. Its real ones are 100 and 400, or 12.5 and 50.
        var period = 4, settles = 12
    }
    let state = Mutex(State())
    private let data: Int32

    init(data: Int32, clock: Int32) {
        self.data = data
        sim_clock_device(clock, { context, level, lasted in
            Unmanaged<ScalesModel>.fromOpaque(context!).takeUnretainedValue().edge(level, lasted)
        }, Unmanaged.passUnretained(self).toOpaque())
        begin()
    }

    /// After its power came on: channel A, 128 times. Its data line is high until the first value is there.
    func begin(after milliseconds: Int? = nil) {
        let settles = state.withLock { state in
            (state.next, state.pulses, state.isReady) = (25, 0, false)
            return state.settles
        }
        sim_drive(data, 1)
        later(milliseconds ?? settles)
    }

    private func later(_ milliseconds: Int) {
        let turn = state.withLock { state in
            state.isReady = false
            state.turn += 1
            return state.turn
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [weak self] in
            guard let self else { return }
            let isLast = state.withLock { state in
                guard state.turn == turn, state.isThere else { return false }
                (state.of, state.pulses, state.isReady) = (state.next, 0, true)
                return true
            }
            if isLast { sim_drive(data, 0) }
        }
    }

    private func edge(_ level: Bool, _ lasted: UInt64) {
        if level {
            let bit = state.withLock { state -> Int32? in
                guard state.isReady || state.pulses > 0 else { return nil }
                let word = state.of == 25 ? state.queue.first ?? state.words[25]! : state.words[state.of]!
                return state.pulses < 24 ? Int32(word >> UInt32(23 - state.pulses) & 1) : 1
            }
            if let bit { sim_drive(data, bit) }
            return
        }
        guard lasted <= 50_000 else {
            state.withLock { $0.restarts += 1 }
            return begin()
        }
        let wait = state.withLock { state -> Int? in
            if !state.isReady && state.pulses == 0 { state.wrong += 1 }
            state.pulses += 1
            guard state.pulses >= 25 else { return nil }
            state.next = state.pulses
            if state.pulses == 25, state.of == 25, !state.queue.isEmpty { state.queue.removeFirst() }
            return state.pulses == state.of ? state.period : state.settles
        }
        if let wait { later(wait) }
    }
}
