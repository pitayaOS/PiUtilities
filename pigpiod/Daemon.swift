// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader

/// Who hears of edges and events: the second connection of a client, known by a number from 0 to 31.
final class Listener {
    let connection: Connection
    var pins: UInt32 = 0, events: UInt32 = 0
    /// All pins that it has listened to. They stay borrowed until it ends: a client that waits for one edge after the other stops listening in between.
    var borrowed: UInt32 = 0
    var number: UInt16 = 0
    /// The levels in the client's last report, or those it began with. Clients find an edge by comparing the next ones with these, so they change only for a pin of which something
    /// is known: a pin that nobody watches would give a false edge with the time of another one.
    var told: UInt32
    var lastTick = now(), lastSent = now()
    /// Something waits for the client to read.
    var isBehind = false

    init(_ connection: Connection, told: UInt32) {
        self.connection = connection
        self.told = told
    }

    /// The time for the next report. Never back: a client would take that for 71 minutes.
    func tick(_ time: UInt64) -> UInt32 {
        lastTick = max(lastTick, time)
        return UInt32(truncatingIfNeeded: lastTick)
    }
}

/// Wakes the thread for reports. The queue of edges cannot: whoever looks there for edges takes the call with them.
final class Waker: Sendable {
    let descriptor: Int32
    private let end: Int32

    init() throws {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { throw Refusal(.initFailed, String(cString: strerror(errno))) }
        (descriptor, end) = (ends[0], ends[1])
        for one in ends {
            _ = fcntl(one, F_SETFL, O_NONBLOCK)
            _ = fcntl(one, F_SETFD, FD_CLOEXEC)
        }
    }

    deinit {
        close(descriptor)
        close(end)
    }

    /// If the pipe is full it is awake already.
    func wake() { _ = write(end, "+", 1) }

    func rest() {
        var bytes = [UInt8](repeating: 0, count: 512)
        while read(descriptor, &bytes, bytes.count) == bytes.count {}
    }
}

/// What the clients of all connections share: the pins, who listens, and the open buses. The rules for reports are not quite pigpio's, as edges come from the driver here and
/// not from samples of all pins: an input is watched as soon as somebody makes it one, and every listener hears of every pin that is watched. So nobody misses an edge because
/// the pin changed while they were not waiting for it.
final class Daemon: @unchecked Sendable {
    static let listeners = 32
    private static let everySecond: UInt64 = 1_000_000

    let log: Log
    /// Pins that clients may change
    let permitted: UInt32
    let lock = NSLock()
    var pins = [Pin](repeating: Pin(), count: 32)
    var i2c: [Int: Device] = [:], spi: [Int: Device] = [:]
    private var listeners = [Listener?](repeating: nil, count: Daemon.listeners)
    private let queue: OpaquePointer
    private let waker: Waker
    private var reports = [ph_report](repeating: ph_report(), count: 256)
    /// The levels of watched pins, as they were reported last
    private var known: UInt32 = 0
    private var generation = ph_generation()
    private var nextTry: UInt64 = 0
    /// Reports, to all listeners together
    private var sent: UInt64 = 0
    private let signOfLife: UInt64
    private var isOver = false
    private let hasEnded = DispatchSemaphore(value: 0)

    /// After so many microseconds without a report a listener gets one that says nothing.
    init(log: Log, permitted: UInt32 = 0x0fff_fffc, signOfLife: UInt64 = 60_000_000) throws {
        self.log = log
        self.signOfLife = signOfLife
        waker = try Waker()
        self.permitted = permitted & 0x0fff_ffff
        var queue: OpaquePointer?
        let error = ph_queue_open(Int(PH_REPORTS), &queue)
        guard error == PH_OK, let queue else { throw Refusal(error, .initFailed) }
        self.queue = queue
    }

    // MARK: Commands

    func answer(_ request: Request, on connection: Connection) {
        guard let command = Command(rawValue: request.command) else { return }
        do {
            if let reply = try perform(command, request, connection) { connection.put(reply) }
        } catch {
            let refusal = error as? Refusal ?? Refusal(.initFailed, "\(error)")
            // Clients only show pigpio's words for the number, and some answers they do not even look at.
            if let reason = refusal.reason { log("\(command) \(request.first) \(request.second): \(reason)") }
            connection.put(request.answer(refusal.fault.rawValue))
        }
        connection.waitUntilSent()
    }

    private func perform(_ command: Command, _ request: Request, _ connection: Connection) throws -> [UInt8]? {
        let (first, second) = (request.first, request.second)
        func result(_ value: Int32 = 0) -> [UInt8] { request.answer(value) }
        func unsigned(_ value: UInt32) -> [UInt8] { result(Int32(bitPattern: value)) }

        switch command {
        case .MODES, .PUD:
            // A client that asks for edges next must know the level before that. It hears of it on its other connection, so it gets a moment.
            let (pin, before) = try withPins { (command == .MODES ? try setMode(first, second) : try setPull(first, second), sent) }
            if let pin { settle(pin, before) }
            return result()
        case .MODEG: return try result(Int32(withPins { try mode(first) }))
        case .READ: return try result(withPins { try read(first) })
        case .WRITE: try withPins { try write(first, second) }
        case .BR1:
            let levels = (try? withPins { try look().levels }) ?? { log("BR1: there is no header, so all pins are 0"); return 0 }()
            connection.levels = levels
            return unsigned(levels)
        case .BC1, .BS1: try withPins { try writeBank(first, command == .BS1 ? first : 0) }
        // GPIO 32 to 53, which the header does not have
        case .BR2: return result()
        case .BC2, .BS2: guard first == 0 else { throw Refusal(.somePermitted) }

        case .PWM: try withPins { try setPWM(first, second) }
        case .PRS: return try result(withPins { try setRange(first, second) })
        case .PFS: return try result(withPins { try setFrequency(first, second) })
        case .SERVO: try withPins { try setServo(first, second) }
        case .HP: try withPins { try setHardwarePWM(first, second, request.number()) }
        case .PRG, .PFG, .PRRG, .GDC, .GPW: return try result(Int32(withPins { try setting(command, first) }))
        case .TRIG: try trigger(first, second, request.number())

        case .FG:
            try withPins {
                let pin = try user(first)
                guard second <= 300_000 else { throw Refusal(.badFilter) }
                if pins[pin].isWatched { try check(ph_set_debounce(1 << pin, UInt64(second) * 1000)) }
                pins[pin].filter = second
            }
        case .WDOG:
            try withPins {
                let pin = try user(first)
                guard second <= 60_000 else { throw Refusal(.badWatchdog) }
                (pins[pin].watchdog, pins[pin].lastReport) = (UInt64(second) * 1000, now())
            }
            waker.wake()
        case .NOIB:
            try lock.withLock {
                // One for each connection, as in pigpio
                for number in listeners.indices where listeners[number]?.connection === connection { listeners[number] = nil }
                guard let number = listeners.firstIndex(where: { $0 == nil }) else { throw Refusal(.noHandle, "32 clients are listening already") }
                fetch()
                listeners[number] = Listener(connection, told: connection.levels ?? (try? look().levels) ?? 0)
                // The answer goes before the first report.
                connection.put(result(Int32(number)))
                // A pin may have changed since BR1, or not yet be reported because of a filter. Better now than as a false edge before the next one.
                tell(pins.indices.reduce(0) { $0 | (pins[$1].isWatched ? 1 << $1 : 0) }, known)
            }
            waker.wake()
            return nil
        case .NB, .NP: try withPins { try listen(first, command == .NB ? second : 0) }
        case .NC:
            try lock.withLock {
                listeners[try handle(first)] = nil
                pins.indices.forEach(unwatchIfUnwanted)
                giveBack()
            }
        case .EVM: try lock.withLock { listeners[try handle(first)]?.events = second }
        case .EVT:
            guard first < 32 else { throw Refusal(.badEvent) }
            lock.withLock {
                fetch()
                for listener in listeners.compactMap({ $0 }) where listener.events >> first & 1 != 0 { send(listener, flags: 128 | UInt16(first), tick: now()) }
            }

        case .TICK: return unsigned(UInt32(truncatingIfNeeded: now()))
        case .HWVER: return unsigned(Self.revision)
        case .PIGPV: return result(79)
        case .HELP, .CGI: break
        case .MICS:
            guard first <= 1_000_000 else { throw Refusal(.badMicroseconds) }
            usleep(first)
        case .MILS:
            guard first <= 60_000 else { throw Refusal(.badMilliseconds) }
            Thread.sleep(forTimeInterval: Double(first) / 1000)

        case .I2CO, .I2CC, .I2CRD, .I2CWD, .I2CWQ, .I2CRS, .I2CWS, .I2CRB, .I2CWB, .I2CRW, .I2CWW, .I2CRK, .I2CWK, .I2CRI, .I2CWI, .I2CPC, .I2CPK, .I2CZ:
            let (value, data) = try i2c(command, request)
            return request.answer(value, data)
        case .SPIO, .SPIC, .SPIR, .SPIW, .SPIX:
            let (value, data) = try spi(command, request)
            return request.answer(value, data)

        // Scripts tidy up with these, and there is truly no wave.
        case .WVCLR, .WVNEW, .WVHLT, .WVBSY: break
        case .WVTAT: return result(9999)
        case .WVDEL: throw Refusal(.badWave)
        case .WVGO, .WVGOR: throw Refusal(.deprecated)
        case .WVAG, .WVAS, .WVCRE, .WVCAP, .WVTX, .WVTXR, .WVTXM, .WVCHA, .WVSM, .WVSP, .WVSC:
            throw Refusal(.unknownCommand, "Waves need exact times, which macOS cannot promise. A steady signal comes from hardware_PWM on GPIO 12, 13, 18 or 19, serial data from a serial port.")
        case .HC: throw Refusal(.notClock, "Use hardware_PWM, up to 1 MHz on GPIO 12, 13, 18 and 19.")
        case .NO: throw Refusal(.badPathName, "macOS cannot have a pipe /dev/pigpio0.")
        case .FO, .FL: throw Refusal(.noFileAccess, "pigpiod for macOS opens no files.")
        case .FC, .FR, .FW, .FS: throw Refusal(.badHandle)
        case .SHELL, .CF1, .CF2, .CSI: throw Refusal(.unknownCommand, "pigpiod for macOS runs no other programs and has no functions of its own.")
        case .PROC, .PROCD, .PROCR, .PROCS, .PROCP, .PROCU, .PARSE: throw Refusal(.unknownCommand, "Scripts inside of pigpiod are not possible on macOS. Do the same in your program.")
        case .FN: throw Refusal(.unknownCommand, "There is no noise filter on macOS. Use set_glitch_filter.")
        case .SERO, .SERC, .SERRB, .SERWB, .SERR, .SERW, .SERDA: throw Refusal(.unknownCommand, "Open the serial port in your program, such as /dev/cu.usbserial-1 with pyserial.")
        case .SLRO, .SLR, .SLRC, .SLRI: throw Refusal(.unknownCommand, "Reading serial data on any pin needs exact times. Use a serial port.")
        case .BI2CC, .BI2CO, .BI2CZ: throw Refusal(.unknownCommand, "I2C is possible on GPIO 2 and 3, with i2c_open.")
        case .BSPIC, .BSPIO, .BSPIX: throw Refusal(.unknownCommand, "SPI is possible on its own pins, with spi_open.")
        case .BSCX, .PADS, .PADG: throw Refusal(.unknownCommand, "This is not possible with macOS on a Raspberry Pi 5.")
        }
        return result()
    }

    /// If the driver ended meanwhile and is back, another try finds it: its services for pins and for PWM notice that one after the other.
    private func withPins<Value>(_ work: () throws -> Value) throws -> Value {
        try lock.withLock {
            for _ in 0..<2 {
                noteEnd()
                do { return try work() } catch let refusal as Refusal where refusal.isDriverGone {}
            }
            noteEnd()
            return try work()
        }
    }

    /// The revision code as Linux has it. Only a Pi 5 has this header; macOS may have a little less than the memory that is on the board.
    private static let revision: UInt32 = {
        var memory: UInt64 = 0, size = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &memory, &size, nil, 0)
        let code = (2..<6).first { memory <= UInt64(1) << (28 + $0) } ?? 6
        return 1 << 23 | UInt32(code) << 20 | 4 << 12 | 0x17 << 4
    }()

    // MARK: Pins, all with the lock held

    func check(_ error: Int32, _ fault: Fault = .notPermitted) throws {
        guard error == PH_OK else { throw Refusal(error, fault) }
    }

    /// A pin that a client may change. pigpio looks at the permission first.
    private func mine(_ gpio: UInt32, _ fault: Fault = .badUserGPIO) throws -> Int {
        guard gpio <= 53 else { throw Refusal(fault) }
        guard gpio < 32, permitted >> gpio & 1 != 0 else { throw Refusal(.notPermitted) }
        return Int(gpio)
    }

    /// A pin that a client may ask about
    private func user(_ gpio: UInt32) throws -> Int {
        guard gpio < 32 else { throw Refusal(.badUserGPIO) }
        return Int(gpio)
    }

    /// The server keeps the pins that clients have set until it ends: clients come and go, and share them. Those that they only read or listen to are borrowed.
    private func claim(_ pin: Int, borrowing: Bool = false) throws {
        if !borrowing {
            pins[pin].isBorrowed = false
        } else if !pins[pin].isClaimed, !pins[pin].isMissed, !pins[pin].isLost {
            pins[pin].isBorrowed = true
        }
        guard !pins[pin].isClaimed else { return }
        guard pin < kHeaderPins else { throw Refusal(.notPermitted) }
        let error = ph_claim(1 << pin)
        if error == PH_BUSY, let holder = try? look()[pin].holderText {
            throw Refusal(.inUse, "GPIO \(pin) is in use by \(holder).")
        }
        try check(error)
        pins[pin].isClaimed = true
    }

    /// Lets go of plain pins nobody listens to, for a bus that needs them: the last one who wants a pin gets it, as in pigpio.
    func letGo(of wanted: [Int]) -> Bool {
        let bits = wanted.reduce(UInt32(0)) { $0 | (pins[$1].isClaimed && pins[$1].use == .plain && !isWanted($1) ? 1 << $1 : 0) }
        guard bits != 0, ph_release(bits) == PH_OK else { return false }
        for pin in wanted where bits >> pin & 1 != 0 { (pins[pin].isClaimed, pins[pin].isOutput, pins[pin].isWatched, pins[pin].isBorrowed) = (false, false, false, false) }
        return true
    }

    /// Borrowed pins go back when no listener needs them any more, so that other programs can have them.
    private func giveBack() {
        let needed = listeners.reduce(UInt32(0)) { $0 | ($1?.borrowed ?? 0) }
        let bits = pins.indices.reduce(UInt32(0)) { $0 | (pins[$1].isBorrowed ? 1 << $1 : 0) } & ~needed
        let claimed = pins.indices.reduce(UInt32(0)) { $0 | (pins[$1].isClaimed ? 1 << $1 : 0) } & bits
        // Without the driver noteEnd() finds that they are free.
        guard bits != 0, claimed == 0 || ph_release(claimed) == PH_OK else { return }
        for pin in pins.indices where bits >> pin & 1 != 0 { (pins[pin].isClaimed, pins[pin].isWatched, pins[pin].isMissed, pins[pin].isBorrowed) = (false, false, false, false) }
    }

    private func isWanted(_ pin: Int) -> Bool { listeners.contains { ($0?.pins ?? 0) >> pin & 1 != 0 } }

    private func watch(_ pin: Int) throws {
        guard !pins[pin].isWatched else { return }
        try check(ph_queue_watch(queue, 1 << pin, Int32(kGPIOEdgesBoth), UInt64(pins[pin].filter) * 1000))
        (pins[pin].isWatched, pins[pin].isMissed) = (true, false)
        known = known & ~(1 << pin) | ph_queue_levels(queue) & 1 << pin
    }

    private func becomesOutput(_ pin: Int, _ use: Pin.Use) {
        (pins[pin].use, pins[pin].isOutput, pins[pin].isLost, pins[pin].isMissed) = (use, true, false, false)
        if isWanted(pin), !pins[pin].isWatched {
            // Its listeners have waited since the driver ended. What was written just now is an edge for them.
            try? watch(pin)
            if pins[pin].isWatched { tell(1 << pin, known, tick: now()) }
        }
        unwatchIfUnwanted(pin)
    }

    /// An output that nobody listens to need not be watched: with PWM that would be thousands of reports.
    private func unwatchIfUnwanted(_ pin: Int) {
        if pins[pin].isOutput, pins[pin].isWatched, !isWanted(pin), ph_unwatch(1 << pin) == PH_OK { pins[pin].isWatched = false }
    }

    /// Gives the pin if its level may have changed by this.
    private func setMode(_ gpio: UInt32, _ mode: UInt32) throws -> Int? {
        let pin = try mine(gpio, .badGPIO)
        guard mode <= 7 else { throw Refusal(.badMode) }
        guard mode <= Mode.output else {
            // Scripts give a bus its pins like this. Here it takes them when it is opened.
            if [Mode.ofBus(pin), Mode.ofSerial(pin), Mode.ofPWM(pin)].contains(mode) { return nil }
            throw Refusal(.notPermitted, "pigpiod cannot give GPIO \(pin) another function. macOS's drivers do that, for example when a bus is opened.")
        }
        let isOutput = mode == Mode.output
        if isOutput, pins[pin].isOutput, pins[pin].use == .pwm || pins[pin].use == .servo { return nil }
        try claim(pin)
        let latch = try look()[pin].latch
        try check(ph_set_up(1 << pin, isOutput ? Int32(kGPIOOutput) : Int32(kGPIOInput), Int32(kGPIOPullAsIs), latch != 0 ? 1 << pin : 0))
        if isOutput {
            becomesOutput(pin, .plain)
        } else {
            (pins[pin].use, pins[pin].isOutput, pins[pin].isLost) = (.plain, false, false)
            try watch(pin)
        }
        return pin
    }

    private func setPull(_ gpio: UInt32, _ pull: UInt32) throws -> Int? {
        let pin = try mine(gpio, .badGPIO)
        guard pull <= 2 else { throw Refusal(.badPull) }
        try claim(pin)
        try check(ph_set_up(1 << pin, Int32(kGPIOAsIs), Int32(pull), 0))
        pins[pin].pull = Int32(pull)
        return pin
    }

    private func mode(_ gpio: UInt32) throws -> UInt32 {
        guard gpio <= 53 else { throw Refusal(.badGPIO) }
        // The header does not have the others. Programs that show all pins ask for them.
        guard gpio < kHeaderPins else { return Mode.input }
        let pin = Int(gpio), found = try look()[pin]
        if [.pwm, .servo].contains(pins[pin].use) { return Mode.output }
        if [5, 31].contains(found.function) { return found.output != 0 ? Mode.output : Mode.input }
        // The console is ALT0 on every Raspberry Pi. What else there may be has no number, but no program expects an error.
        guard Int(found.holder) == kPinBus else { return Mode.ofPWM(pin) ?? Mode.alt0 }
        return (found.isOnSerialPort ? Mode.ofSerial(pin, found.holderName) : Mode.ofBus(pin)) ?? Mode.alt0
    }

    private func read(_ gpio: UInt32) throws -> Int32 {
        guard gpio <= 53 else { throw Refusal(.badGPIO) }
        guard gpio < kHeaderPins else { return 0 }
        let pin = Int(gpio)
        var found = try look()[pin]
        if found.blind != 0 {
            // 0 would be no answer, as nobody can read it before its input is on.
            try claim(pin, borrowing: true)
            defer { giveBack() }
            try check(ph_set_up(1 << pin, found.output != 0 ? Int32(kGPIOOutput) : Int32(kGPIOInput), pins[pin].pull, found.latch != 0 ? 1 << pin : 0))
            found = try look()[pin]
        }
        return Int32(found.level)
    }

    private func write(_ gpio: UInt32, _ level: UInt32) throws {
        let pin = try mine(gpio, .badGPIO)
        guard level <= 1 else { throw Refusal(.badLevel) }
        if pins[pin].isOutput, pins[pin].use == .plain {
            try check(ph_write(1 << pin, level << pin))
        } else {
            try claim(pin)
            try check(ph_set_up(1 << pin, Int32(kGPIOOutput), Int32(kGPIOPullAsIs), level << pin))
            becomesOutput(pin, .plain)
        }
        noteWritten(1 << pin, level << pin)
    }

    /// The level of an output that is not watched. The edge of one that is comes from the driver, with its time.
    private func noteWritten(_ bits: UInt32, _ levels: UInt32) {
        tell(pins.indices.reduce(0) { $0 | (pins[$1].isOutput && pins[$1].use == .plain && !pins[$1].isWatched ? bits & 1 << $1 : 0) }, levels)
    }

    private func writeBank(_ bits: UInt32, _ levels: UInt32) throws {
        var possible = bits & permitted, reason: String?
        for pin in pins.indices where possible >> pin & 1 != 0 {
            do {
                // It would change nothing that anybody sees.
                if pins[pin].isLost { throw Refusal(.notPermitted, "GPIO \(pin) is no output any more since the header's driver ended.") }
                try claim(pin)
            } catch let refusal as Refusal where !refusal.isDriverGone {
                possible &= ~(1 << pin)
                reason = refusal.reason
            }
        }
        if possible != 0 { try check(ph_write(possible, levels & possible)) }
        noteWritten(possible, levels)
        guard possible == bits else { throw Refusal(.somePermitted, reason) }
    }

    private func setting(_ command: Command, _ gpio: UInt32) throws -> UInt32 {
        let pin = pins[try user(gpio)]
        switch command {
        case .PRG: return pin.use == .hardware ? 1_000_000 : pin.range
        case .PFG: return pin.use == .hardware ? pin.hardwareFrequency : PWMTable.frequencies[pin.frequency]
        case .PRRG: return UInt32(PWMTable.realRange(pin.frequency))
        case .GDC:
            guard pin.use == .pwm || pin.use == .hardware else { throw Refusal(.notPWM) }
        default:
            guard pin.use == .servo else { throw Refusal(.notServo) }
        }
        return pin.duty
    }

    private func start(_ pin: Int, cycle: UInt64, pulse: UInt64, _ use: Pin.Use) throws {
        // A running signal is only changed in memory, and that works also when the driver has just ended.
        if pins[pin].isClaimed { _ = try look() }
        try claim(pin)
        let error = ph_pwm(Int32(pin), cycle, pulse, use == .hardware ? Int32(PH_PWM_HARDWARE) : Int32(PH_PWM_ANY))
        if use == .hardware, error == PH_UNSUPPORTED {
            throw Refusal(.notHardwarePWM, "The header's driver has no PWM in hardware. set_PWM_dutycycle and set_servo_pulsewidth run without it.")
        }
        try check(error, use == .hardware ? .badHardwareFrequency : .notPermitted)
        if pins[pin].use != use { becomesOutput(pin, use) }
    }

    private func setPWM(_ gpio: UInt32, _ duty: UInt32) throws {
        let pin = try mine(gpio)
        guard duty <= pins[pin].range else { throw Refusal(.badDutyCycle) }
        let cycle = PWMTable.cycle(pins[pin].frequency)
        try start(pin, cycle: cycle, pulse: cycle * UInt64(duty) / UInt64(pins[pin].range), .pwm)
        pins[pin].duty = duty
    }

    private func setRange(_ gpio: UInt32, _ range: UInt32) throws -> Int32 {
        let pin = try mine(gpio)
        guard 25...40_000 ~= range else { throw Refusal(.badDutyRange) }
        let before = pins[pin]
        pins[pin].range = range
        if before.use == .pwm {
            do { try setPWM(gpio, UInt32(UInt64(before.duty) * UInt64(range) / UInt64(before.range))) } catch { pins[pin].range = before.range; throw error }
        }
        return PWMTable.realRange(pins[pin].frequency)
    }

    private func setFrequency(_ gpio: UInt32, _ frequency: UInt32) throws -> Int32 {
        let pin = try mine(gpio), before = pins[pin].frequency
        pins[pin].frequency = PWMTable.nearest(frequency)
        if pins[pin].use == .pwm {
            do { try setPWM(gpio, pins[pin].duty) } catch { pins[pin].frequency = before; throw error }
        }
        return Int32(PWMTable.frequencies[pins[pin].frequency])
    }

    private func setServo(_ gpio: UInt32, _ width: UInt32) throws {
        let pin = try mine(gpio)
        guard width == 0 || 500...2500 ~= width else { throw Refusal(.badPulseWidth) }
        try start(pin, cycle: 20_000_000, pulse: UInt64(width) * 1000, .servo)
        pins[pin].duty = width
    }

    private func setHardwarePWM(_ gpio: UInt32, _ frequency: UInt32, _ duty: UInt32) throws {
        let pin = try mine(gpio, .badGPIO)
        guard Mode.ofPWM(pin) != nil else { throw Refusal(.notHardwarePWM) }
        guard duty <= 1_000_000 else { throw Refusal(.badHardwareDuty) }
        guard frequency <= 1_000_000 else { throw Refusal(.badHardwareFrequency, "The hardware makes up to 1 MHz.") }
        guard frequency > 0 else {
            if pins[pin].use == .hardware {
                try check(ph_pwm_stop(1 << pin))
                pins[pin].use = .plain
                pins[pin].isOutput = try look()[pin].output != 0
            }
            return
        }
        let cycle = (1_000_000_000 + UInt64(frequency) / 2) / UInt64(frequency)
        try start(pin, cycle: cycle, pulse: cycle * UInt64(duty) / 1_000_000, .hardware)
        (pins[pin].duty, pins[pin].hardwareFrequency) = (duty, frequency)
    }

    /// The pulse is never shorter than asked for. It may be longer, as in pigpio, when something else has the processor.
    private func trigger(_ gpio: UInt32, _ length: UInt32, _ level: UInt32) throws {
        let pin = try withPins {
            let pin = try mine(gpio)
            guard level <= 1 else { throw Refusal(.badLevel) }
            guard 1...100 ~= length else { throw Refusal(.badPulseLength) }
            try claim(pin)
            if pins[pin].isLost {
                try check(ph_set_up(1 << pin, Int32(kGPIOOutput), Int32(kGPIOPullAsIs), (1 - level) << pin))
                becomesOutput(pin, .plain)
            }
            try check(ph_write(1 << pin, level << pin))
            return pin
        }
        let end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + UInt64(length) * 1000
        while clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < end {}
        try check(ph_write(1 << pin, (1 - level) << pin))
        lock.withLock { noteWritten(1 << pin, (1 - level) << pin) }
    }

    // MARK: Reports, with the lock held

    private func handle(_ number: UInt32) throws -> Int {
        guard number < Self.listeners, listeners[Int(number)] != nil else { throw Refusal(.badHandle) }
        return Int(number)
    }

    /// A client sends all its pins each time, and does not look at the answer. So those that are possible are watched, and one that is not does not silence the others.
    private func listen(_ number: UInt32, _ wanted: UInt32) throws {
        let listener = listeners[try handle(number)]!
        listener.pins = wanted
        listener.borrowed |= wanted
        var problem: Refusal?
        for pin in 0..<Int(kHeaderPins) where wanted >> pin & 1 != 0 && !pins[pin].isWatched {
            do {
                try claim(pin, borrowing: true)
                try watch(pin)
                if (listener.told ^ known) >> pin & 1 != 0 {
                    log("GPIO \(pin) was not set up, and its level was not known. Its first edge may be reported twice; set_mode() before callback() prevents that.")
                }
            } catch let refusal as Refusal {
                if refusal.isDriverGone, ph_generation() != generation { throw refusal }
                if refusal.isDriverGone { (pins[pin].isMissed, nextTry) = (true, now() + Self.everySecond) }
                log("Nobody hears of edges on GPIO \(pin): \(refusal.reason ?? "it is not possible")")
                problem = problem ?? Refusal(refusal.fault)
            }
        }
        if nextTry != 0 { waker.wake() }
        if let problem { throw problem }
    }

    private func send(_ listener: Listener, flags: UInt16, tick: UInt64) {
        listener.lastSent = now()
        sent += 1
        let report = listener.number.bytes + flags.bytes + listener.tick(tick).bytes + listener.told.bytes
        let outcome = listener.connection.put(report, isReport: true)
        if outcome == .hasNoRoom { log("A client does not fetch its reports, and misses some.") }
        if outcome != .isSent, !listener.isBehind {
            // The thread for reports sends the rest as soon as the client reads again.
            listener.isBehind = true
            waker.wake()
        }
        // Those that it misses show in the numbers.
        listener.number &+= 1
    }

    /// Every listener hears of these levels that has not yet. Without a time it is no edge that anybody waits for, and the ticks of real ones stay as they are.
    private func tell(_ bits: UInt32, _ levels: UInt32, tick: UInt64? = nil) {
        for listener in listeners.compactMap({ $0 }) {
            let word = listener.told & ~bits | levels & bits
            guard word != listener.told else { continue }
            listener.told = word
            send(listener, flags: 0, tick: tick ?? listener.lastTick)
        }
    }

    private func tellLevel(of pin: Int) {
        fetch()
        if let levels = pins[pin].isWatched ? known : try? look().levels { tell(1 << pin, levels) }
    }

    /// Without the lock. Another mode or pull may change the level, and that edge is only on its way. The answer waits until it has been told, and then a moment more.
    private func settle(_ pin: Int, _ before: UInt64) {
        let end = now() + 20_000
        while true {
            let (isSettled, hasTold) = lock.withLock {
                tellLevel(of: pin)
                let isKnown = !pins[pin].isWatched || pins[pin].filter != 0 || (((try? look().levels) ?? known) ^ known) >> pin & 1 == 0
                return (isKnown, sent != before)
            }
            if isSettled || now() > end {
                if hasTold { usleep(2000) }
                return
            }
            usleep(100)
        }
    }

    /// Hands on what the driver has told
    private func fetch() {
        while true {
            let count = ph_queue_next(queue, &reports, reports.count)
            guard count > 0 else { return }
            var next = 0
            while next < count {
                let time = reports[next].event.time
                var bits: UInt32 = 0, before: UInt32 = 0, between: UInt32 = 0, after: UInt32 = 0, delay: UInt64 = 0
                // Pins that were found together make one report.
                while next < count, reports[next].event.time == time, bits >> reports[next].event.pin & 1 == 0 || reports[next].has_ended {
                    let report = reports[next], flags = Int(report.event.flags), pin = Int(report.event.pin)
                    next += 1
                    if report.has_ended { continue }
                    let bit: UInt32 = 1 << pin, level = report.event.level != 0 ? bit : 0
                    // Edges are missing, which the numbers show.
                    if flags & Int(kEventAfterLoss | kEventTooMany | PH_EVENT_AFTER_GAP) != 0 { for listener in listeners { listener?.number &+= 1 } }
                    guard pins[pin].isWatched else { continue }
                    bits |= bit
                    after |= level
                    delay = report.delay_ns
                    // Not only one edge: there may have been two, and the level is what it was.
                    let isVague = flags & Int(kEventMerged | kEventFound | kEventAfterLoss | kEventTooMany | PH_EVENT_AFTER_GAP) != 0
                    before |= isVague ? known & bit : level ^ bit
                    between |= flags & Int(kEventMerged) != 0 && known & bit == level ? level ^ bit : isVague ? known & bit : level ^ bit
                    pins[pin].lastReport = (ph_nanoseconds(time) + delay) / 1000
                }
                guard bits != 0 else { continue }
                let tick = (ph_nanoseconds(time) + delay) / 1000
                known = known & ~bits | after
                // Usually only the last of these is news.
                for levels in [before, between, after] { tell(bits, levels, tick: tick) }
            }
        }
    }

    /// Runs on a thread of its own, until end().
    func report() {
        defer { hasEnded.signal() }
        while true {
            // First this: what is asked for afterwards wakes it again.
            waker.rest()
            if lock.withLock({ isOver }) { return }
            var waiting = [ph_queue_descriptor(queue), waker.descriptor].map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }, next = UInt64.max
            lock.withLock {
                fetch()
                noteEnd()
                bringBack()
                let time = now()
                for pin in pins.indices where pins[pin].watchdog != 0 {
                    if time >= pins[pin].lastReport + pins[pin].watchdog {
                        for listener in listeners.compactMap({ $0 }) where listener.pins >> pin & 1 != 0 { send(listener, flags: 32 | UInt16(pin), tick: time) }
                        pins[pin].lastReport += pins[pin].watchdog
                        if time >= pins[pin].lastReport + pins[pin].watchdog { pins[pin].lastReport = time }
                    }
                    next = min(next, pins[pin].lastReport + pins[pin].watchdog)
                }
                for listener in listeners.compactMap({ $0 }) {
                    if time > listener.lastSent + signOfLife { send(listener, flags: 64, tick: time) }
                    next = min(next, listener.lastSent + signOfLife + 1000)
                    listener.isBehind = listener.connection.push()
                    if listener.isBehind { waiting.append(pollfd(fd: listener.connection.socket, events: Int16(POLLOUT), revents: 0)) }
                }
                if nextTry != 0 { next = min(next, nextTry) }
            }
            let time = now()
            poll(&waiting, nfds_t(waiting.count), next == .max ? -1 : next <= time ? 0 : Int32(min((next - time + 999) / 1000, 60_000)))
        }
    }

    /// Lets go of everything. A server that ends with its process needs none of this.
    func end() {
        lock.withLock { isOver = true }
        waker.wake()
        hasEnded.wait()
        lock.withLock {
            ph_queue_close(queue)
            _ = ph_release(pins.indices.reduce(0) { $0 | (pins[$1].isClaimed ? 1 << $1 : 0) })
            for device in Array(i2c.values) + spi.values { ph_bus_close(device.bus) }
        }
    }

    /// The connection has ended, and with it what it listened to. Pins and buses stay: a client may come only to set them.
    func forget(_ connection: Connection) {
        lock.withLock {
            for number in listeners.indices where listeners[number]?.connection === connection { listeners[number] = nil }
            pins.indices.forEach(unwatchIfUnwanted)
            giveBack()
        }
    }

    // MARK: When the header's driver ends, with the lock held

    private func noteEnd() {
        guard ph_generation() != generation else { return }
        generation = ph_generation()
        guard pins.contains(where: \.isClaimed) else { return }
        log("The header's driver has ended, and what it did with the pins. Inputs come back with it; outputs, PWM and servos wait for their next command.")
        for pin in pins.indices where pins[pin].isClaimed {
            let isInputWithPull = !pins[pin].isOutput && pins[pin].use == .plain && pins[pin].pull != Int32(kGPIOPullAsIs)
            if pins[pin].isWatched || isInputWithPull { (pins[pin].isMissed, nextTry) = (true, now()) }
            pins[pin].isLost = pins[pin].isOutput || pins[pin].use != .plain
            (pins[pin].isClaimed, pins[pin].isWatched, pins[pin].isOutput, pins[pin].use) = (false, false, false, .plain)
        }
        if nextTry != 0 { waker.wake() }
    }

    private func bringBack() {
        guard nextTry != 0, now() >= nextTry else { return }
        nextTry = 0
        giveBack()
        for pin in pins.indices where pins[pin].isMissed {
            do {
                try claim(pin, borrowing: pins[pin].isBorrowed)
                if !pins[pin].isLost { try check(ph_set_up(1 << pin, Int32(kGPIOInput), pins[pin].pull, 0)) }
                try watch(pin)
                tellLevel(of: pin)
            } catch {
                nextTry = now() + Self.everySecond
            }
        }
    }
}
