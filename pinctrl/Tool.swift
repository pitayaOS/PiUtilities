// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0 AND BSD-3-Clause
// The help is from Raspberry Pi's utils: see CREDITS.md.

import Foundation
import PiHeader

/// Raspberry Pi's pinctrl for the pins of the header, with the same output and the same way to read its arguments (utils/pinctrl, BSD-3-Clause, see
/// `Names.c` for the licence). What differs, because here the pins belong to a driver that several programs share:
///
/// - Only GPIO 0 to 27. The chip's other pins are none of a program's business.
/// - `set` takes the pin like every program, and is refused if somebody else has it. The pin then stays as it is, until the next one takes it.
/// - The chip's functions a0 to a8 cannot be set: macOS's drivers do that when a program opens a bus or starts PWM. `no` gives the pin back.
/// - What goes wrong with the driver is told on standard error, and in the exit status.
struct Tool {
    var print: (String) -> Void
    var complain: (String) -> Void
    /// Asked by `poll` after every look, for the tests.
    var goesOn: () -> Bool = { true }
    /// The pins of another board, for the tests.
    var lookAtPins: (inout [HeaderPin]) -> Int32 = { ph_look(&$0) }

    /// As the board calls them. With -c the original knows only the chip.
    static let pinNames = (0..<Int(kHeaderPins)).map { $0 == 0 ? "ID_SDA/GPIO0" : $0 == 1 ? "ID_SCL/GPIO1" : "GPIO\($0)" }

    var names = pinNames

    private enum Command { case get, set, level, poll, functions }
    /// What `set` was told, for each pin the same.
    private struct Change {
        enum Function { case gpio, input, output, nothing, other(Int) }
        var function: Function?
        var pull: Int32?
        var isHigh: Bool?
    }
    private struct Stop: Error {
        let status: Int32
    }

    /// Gives the exit status.
    func run(_ arguments: [String]) -> Int32 {
        do {
            try perform(arguments[...])
            return 0
        } catch {
            return (error as? Stop)?.status ?? 1
        }
    }

    private func stop(_ message: String, status: Int32 = 1) -> Stop {
        print(message + "\n")
        return Stop(status: status)
    }

    /// Something that the original cannot say.
    private func failure(_ message: String, status: Int32 = 1) -> Stop {
        complain("pinctrl: " + message + "\n")
        return Stop(status: status)
    }

    // MARK: Arguments

    private func perform(_ all: ArraySlice<String>) throws {
        var arguments = all, chip: String?, echoes = false, lists = false, isVerbose = false, byPlace = false, draws = false
        while let option = arguments.first, option.hasPrefix("-") {
            arguments.removeFirst()
            switch option {
            case "-c":
                guard let name = arguments.popFirst() else { throw stop("* chip name expected - use 'pinctrl -h' for help", status: 255) }
                chip = name
            case "-e": echoes = true
            case "-h":
                print(Self.usage)
                return
            case "-l": (lists, isVerbose) = (true, true)
            case "-p": byPlace = true
            case "-P": (byPlace, draws) = (true, true)
            case "-v": isVerbose = true
            default: throw stop("Unknown option '\(option)' - try \"pinctrl help\"")
            }
        }
        if chip != nil, names == Self.pinNames {
            var tool = self
            tool.names = (0..<Int(kHeaderPins)).map { "GPIO\($0)" }
            return try tool.perform(all)
        }
        if isVerbose { print("GPIO chips:\n") }
        if let chip, chip != "rp1" { throw stop("No GPIO chips found", status: 255) }
        if isVerbose { print("  rp1 (\(kHeaderPins) gpios)\n") }

        var command: Command?, isGuessed = false
        if let word = arguments.first {
            let commands: [String: Command] = ["get": .get, "set": .set, "level": .level, "lev": .level, "poll": .poll, "funcs": .functions]
            if word == "help" {
                print(Self.usage)
                return
            }
            command = commands[word]
            isGuessed = command == nil
            if !isGuessed { arguments.removeFirst() }
        } else {
            command = chip == nil ? .get : .functions
        }
        if lists { return }

        var chosen: Set<Int>?
        if !arguments.isEmpty {
            chosen = try selection(&arguments, byPlace: byPlace, isGuessed: isGuessed)
        } else if command == .set {
            throw stop("Need GPIO number to set")
        } else if command == .poll {
            throw stop("Need GPIO number to poll")
        }
        if command == .set, arguments.isEmpty { throw stop("Need a function or pull to set") }
        if command == .get || command == .functions, !arguments.isEmpty { throw stop("Too many arguments") }
        let what = command ?? (chip != nil ? .functions : arguments.isEmpty ? .get : .set)
        if draws {
            guard what == .get else { throw stop("The -P option is only supported with the \"get\" command") }
            guard chosen == nil else { throw stop("The -P option shows the whole header and does not accept a GPIO/pin list") }
        }
        let change = try change(arguments)

        // Numbers of places with -p, else of GPIOs.
        let numbers = (byPlace ? 1...Int(PH_PLACES) : 0...Int(kHeaderPins) - 1).filter { chosen?.contains($0) ?? true }
        switch what {
        case .functions: numbers.forEach { printFunctions(of: $0, byPlace: byPlace) }
        case .get where draws: try draw(look())
        case .get: try printStates(of: numbers, byPlace: byPlace)
        case .level:
            let pins = try look()
            print(numbers.map { level(of: $0, in: pins, byPlace: byPlace) }.joined(separator: " ") + "\n")
        case .set:
            var failed = false
            for number in numbers { failed = !set(number, to: change, byPlace: byPlace) || failed }
            if echoes { try printStates(of: numbers, byPlace: byPlace) }
            if failed { throw Stop(status: 1) }
        case .poll: try poll(numbers, byPlace: byPlace)
        }
    }

    /// A list of numbers, names and ranges, which may go on in the next argument after a comma or hyphen. `nil` if it chooses nothing, which means all.
    private func selection(_ arguments: inout ArraySlice<String>, byPlace: Bool, isGuessed: Bool) throws -> Set<Int>? {
        var text = Substring(arguments.removeFirst()), isUntouched = true, chosen: Set<Int> = []
        func wrong() -> Stop { stop(isGuessed && isUntouched ? "Unknown command \"\(text)\"" : "Unknown GPIO \"\(text)\"") }

        func number() throws -> Int {
            let word = text.prefix { $0 != "-" && $0 != "," }
            // As sscanf reads it: our own output has a space before the small numbers.
            var digits = word.drop { " \t\n\u{B}\u{C}\r".contains($0) }
            if digits.first == "+" { digits.removeFirst() }
            let limit = byPlace ? Int(PH_PLACES) + 1 : Int(kHeaderPins)
            var number: Int
            if !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) {
                guard let value = Int(digits), value < limit else { throw wrong() }
                number = value
            } else {
                guard let pin = names.firstIndex(where: { $0.split(separator: "/").contains(word) }) else { throw wrong() }
                number = pin
                if byPlace { number = (1...Int(PH_PLACES)).first { ph_pin_at_place(Int32($0)) == pin }! }
            }
            text = text.dropFirst(word.count)
            isUntouched = false
            return number
        }
        func next(after signs: String) {
            guard text.isEmpty, let sign = arguments.first?.first, signs.contains(sign) else { return }
            text = Substring(arguments.removeFirst())
            isUntouched = true
        }

        while true {
            let first = try number()
            next(after: "-,")
            var last = first
            if text.first == "-" {
                text.removeFirst()
                isUntouched = false
                last = try number()
            }
            chosen.formUnion(min(first, last)...max(first, last))
            next(after: ",")
            guard let comma = text.first else { return chosen }
            guard comma == "," else { throw wrong() }
            text.removeFirst()
            isUntouched = false
        }
    }

    private func change(_ words: ArraySlice<String>) throws -> Change {
        var change = Change()
        for word in words {
            switch word {
            case "dh": change.isHigh = true
            case "dl": change.isHigh = false
            case "gp": change.function = .gpio
            case "ip": change.function = .input
            case "op": change.function = .output
            case "no": change.function = .nothing
            case "pu": change.pull = Int32(kGPIOPullUp)
            case "pd": change.pull = Int32(kGPIOPullDown)
            case "pn": change.pull = Int32(kGPIOPullNone)
            default:
                guard word.count == 2, word.first == "a", let number = word.last?.wholeNumberValue, word.last!.isASCII, number <= 8 else {
                    throw stop("Unknown argument \"\(word)\"")
                }
                change.function = number == 5 ? .gpio : .other(number)
            }
        }
        return change
    }

    // MARK: Looking

    private func look() throws -> [HeaderPin] {
        var pins = [HeaderPin](repeating: HeaderPin(), count: Int(kHeaderPins))
        let error = lookAtPins(&pins)
        guard error == PH_OK else { throw failure(String(cString: ph_error_text(error)), status: 255) }
        return pins
    }

    /// The pin's number, or what is at that place of the header.
    private enum Place { case pin(Int), other(name: String, sign: String) }
    private func place(_ number: Int, byPlace: Bool) -> Place {
        guard byPlace else { return .pin(number) }
        return switch ph_pin_at_place(Int32(number)) {
        case Int32(PH_PLACE_GROUND): .other(name: "gnd", sign: "G")
        case Int32(PH_PLACE_5V): .other(name: "5v", sign: "5")
        case Int32(PH_PLACE_3V3): .other(name: "3v3", sign: "3")
        case let pin: .pin(Int(pin))
        }
    }

    private func name(of pin: Int, byPlace: Bool) -> String {
        byPlace ? "GPIO\(pin)" : names[pin]
    }

    /// The short word and the long one.
    private func function(of pin: HeaderPin, number: Int) -> (String, String) {
        switch pin.function {
        case 5: pin.output != 0 ? ("op", "output") : ("ip", "input")
        case 0...8: ("a\(pin.function)", ph_function_name(Int32(number), Int32(pin.function)).map { String(cString: $0) } ?? "-")
        case 31: ("no", "none")
        default: ("??", "-")
        }
    }

    private func pull(of pin: HeaderPin) -> String {
        Int(pin.pull) == kGPIOPullUp ? "pu" : Int(pin.pull) == kGPIOPullDown ? "pd" : "pn"
    }

    /// Nobody can read a pin whose input is off.
    private func level(of pin: HeaderPin) -> String { pin.blind != 0 ? "--" : pin.level != 0 ? "hi" : "lo" }

    private func printStates(of numbers: [Int], byPlace: Bool) throws {
        let pins = try look()
        for number in numbers {
            let start = padded("\(number)", to: 2) + ": "
            switch place(number, byPlace: byPlace) {
            case .other(let name, _): print(start + name + "\n")
            case .pin(let index):
                let pin = pins[index], (short, long) = function(of: pin, number: index)
                let drive = short == "op" ? (pin.latch != 0 ? "dh" : "dl") : "  "
                print(start + "\(short) \(drive) \(pull(of: pin)) | \(level(of: pin)) // \(name(of: index, byPlace: byPlace)) = \(long)\n")
            }
        }
    }

    private func level(of number: Int, in pins: [HeaderPin], byPlace: Bool) -> String {
        switch place(number, byPlace: byPlace) {
        case .other(_, let sign): sign
        case .pin(let pin): pins[pin].blind != 0 ? "-" : pins[pin].level != 0 ? "1" : "0"
        }
    }

    private func printFunctions(of number: Int, byPlace: Bool) {
        guard case .pin(let pin) = place(number, byPlace: byPlace) else { return }
        let functions = (0...8).map { ph_function_name(Int32(pin), $0).map { String(cString: $0) } ?? "-" }
        print((["\(number)", name(of: pin, byPlace: byPlace)] + functions).joined(separator: ", ") + "\n")
    }

    /// The header as it lies on the board, seen from above.
    private func draw(_ pins: [HeaderPin]) {
        let cells = (1...Int(PH_PLACES)).map { number in
            switch place(number, byPlace: true) {
            case .other(let name, _): return name
            case .pin(let index):
                let pin = pins[index], (short, _) = function(of: pin, number: index), name = "GPIO\(index)"
                return number % 2 == 1 ? "\(level(of: pin)) \(pull(of: pin)) \(short) \(padded(name, to: 6))"
                    : "\(name.padding(toLength: 6, withPad: " ", startingAt: 0)) \(short) \(pull(of: pin)) \(level(of: pin))"
            }
        }
        let width = cells.map(\.count).max()!, inside = 2 * width + 13
        let hole = String(repeating: " ", count: inside - 2) + "O |\n"
        print(String(repeating: "-", count: inside) + ".\n" + hole)
        for row in 0..<cells.count / 2 {
            let (left, right) = (2 * row + 1, 2 * row + 2), number = padded("\(left)", to: 2)
            print(" " + padded(cells[left - 1], to: width) + (left == 1 ? " [\(number)]" : " (\(number))") + "-(\(padded("\(right)", to: 2))) "
                + cells[right - 1].padding(toLength: width, withPad: " ", startingAt: 0) + " |\n")
        }
        print(hole)
    }

    private func padded(_ text: String, to width: Int) -> String {
        String(repeating: " ", count: max(0, width - text.count)) + text
    }

    /// Looks again and again without a pause, as the original does, and takes no pin. So it can miss what is shorter than the time between two looks.
    private func poll(_ numbers: [Int], byPlace: Bool) throws {
        let pins = numbers.compactMap { number in
            if case .pin(let pin) = place(number, byPlace: byPlace) { (number: number, pin: pin) } else { nil }
        }
        guard !pins.isEmpty else { return }
        // A pin that cannot be read says nothing until it can.
        var known = pins.map { _ in "--" }, idleSince: UInt64?
        repeat {
            let now = try look(), levels = pins.map { level(of: now[$0.pin]) }
            let changed = pins.indices.filter { known[$0] != levels[$0] }
            if changed.isEmpty {
                idleSince = idleSince ?? clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            } else {
                if let idleSince { print("+\((clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - idleSince) / 1000)us\n") }
                idleSince = nil
                for index in changed { print("\(padded("\(pins[index].number)", to: 2)): \(levels[index]) // \(names[pins[index].pin])\n") }
            }
            known = levels
        } while goesOn()
    }

    // MARK: Setting

    /// False if it did not work, and then it has said why.
    private func set(_ number: Int, to change: Change, byPlace: Bool) -> Bool {
        guard case .pin(let pin) = place(number, byPlace: byPlace) else {
            print("Pin \(number) cannot be set\n")
            return false
        }
        do {
            try set(pin, to: change)
            return true
        } catch {
            return false
        }
    }

    private func set(_ pin: Int, to change: Change) throws {
        if case .other(let function) = change.function {
            let name = ph_function_name(Int32(pin), Int32(function)).map { " (\(String(cString: $0)))" } ?? ""
            throw failure("GPIO\(pin) cannot be set to a\(function)\(name). macOS's drivers do that when a program opens a bus or starts PWM.")
        }
        let mask = UInt32(1) << UInt32(pin)
        try take(mask, pin)
        // It stays as it is then, unless something failed or it is given back.
        defer { ph_release(mask) }
        func check(_ error: Int32) throws {
            guard error == PH_OK else { throw failure("GPIO\(pin): " + String(cString: ph_error_text(error))) }
        }

        let before = try look()[pin], isGPIO = before.function == 5, wasOutput = isGPIO && before.output != 0
        var isOutput = wasOutput
        switch change.function {
        case .nothing:
            guard change.pull == nil, change.isHigh == nil else { throw failure("GPIO\(pin): \"no\" gives the pin back as it was, so it goes with nothing else.") }
            try check(ph_put_back(mask))
            try check(ph_keep(mask, false))
            return
        case .input: isOutput = false
        case .output: isOutput = true
        case .gpio, .other, nil: break
        }
        // Before anything is changed; the original has changed the function by now.
        guard change.isHigh == nil || isOutput else { throw stop("Can't set pin value, not an output") }

        if isGPIO, isOutput == wasOutput, change.pull == nil {
            if let isHigh = change.isHigh { try check(ph_write(mask, isHigh ? mask : 0)) }
        } else if change.function == nil, change.isHigh == nil {
            // Whatever the pin does, it goes on doing it.
            try check(ph_set_up(mask, Int32(kGPIOAsIs), change.pull ?? Int32(kGPIOPullAsIs), 0))
        } else {
            // The chip remembers the level that was driven last, and an output begins with it.
            let isHigh = change.isHigh ?? (before.latch != 0)
            try check(ph_set_up(mask, Int32(isOutput ? kGPIOOutput : kGPIOInput), change.pull ?? Int32(kGPIOPullAsIs), isHigh ? mask : 0))
        }
        try check(ph_keep(mask, true))
    }

    private func take(_ mask: UInt32, _ pin: Int) throws {
        var holder = HeaderPin()
        // Whoever had it may have let go of it meanwhile, such as another pinctrl.
        for _ in 0..<10 {
            let error = ph_claim(mask)
            guard error != PH_OK else { return }
            guard error == PH_BUSY else { throw failure("GPIO\(pin): " + String(cString: ph_error_text(error))) }
            holder = try look()[pin]
            guard [kPinFree, kPinLeft].contains(Int(holder.holder)) else { break }
        }
        let name = withUnsafeBytes(of: holder.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard ![kPinFree, kPinLeft].contains(Int(holder.holder)) else { throw failure("GPIO\(pin) was in use a moment ago. Try again.") }
        let who = Int(holder.holder) == kPinApp ? "\(name) (process \(holder.process))" : Int(holder.holder) == kPinBus ? "the \(name.hasPrefix("Serial") ? "serial port" : "bus") \(name)" : "macOS (\(name))"
        throw failure("GPIO\(pin) is in use by \(who).")
    }
}

extension Tool {
    static let usage = """

        Running pinctrl with the help argument prints this help.
        pinctrl can get and print the state of a GPIO (or all GPIOs)
        and can be used to set the function, pulls and value of a GPIO.
        Everybody may look. "set" is for who is logged in at the screen, and
        for root. It is refused if a program or a driver is using the GPIO.
        What it has set stays until another program uses the GPIO, or macOS
        restarts.
        Use:
          pinctrl [-p] [-P] [-v] get [GPIO]
        OR
          pinctrl [-p] [-v] [-e] set <GPIO> [options]
        OR
          pinctrl [-p] [-v] poll <GPIO>
        OR
          pinctrl [-p] [-v] funcs [GPIO]
        OR
          pinctrl [-p] [-v] lev [GPIO]
        OR
          pinctrl -c <chip> [funcs] [GPIO]
        OR
          pinctrl -l

        GPIO is a comma-separated list of GPIO names, numbers or ranges (without
        spaces), e.g. 4 or 18-21 or ID_SDA,9-11. There are 0 to 27, those of the
        40-way header.

        Note that omitting [GPIO] from "pinctrl get" prints all GPIOs.
        If the -p option is given, GPIO numbers are replaced by pin numbers on the
        40-way header. The -P option is like -p, but for "get" with no GPIO given it
        draws the whole header as ASCII art, laid out as it appears on the board, so
        the physical position of each pin is obvious.
        If the -v option is given, the output is more verbose. Including the
        -e option in a "set" causes pinctrl to echo back the new pin states.
        pinctrl funcs will dump all the possible GPIO alt functions in CSV format
        or if [GPIO] is specified the alternate funcs just for that specific GPIO.
        The only chip for the -c option is rp1. The -l option lists it.

        Valid [options] for pinctrl set are:
          ip      set GPIO as input
          op      set GPIO as output
          no      give the GPIO back: it is as it was before anybody used it,
                  also its pull, so this one goes alone: "no pd" is refused
          pu      set GPIO in-pad pull up
          pd      set GPIO in-pad pull down
          pn      set GPIO pull none (no pull)
          dh      set GPIO to drive high (1) level (only valid if set to be an output)
          dl      set GPIO to drive low (0) level (only valid if set to be an output)
        The alt functions a0-a8 cannot be set: macOS's drivers do that when a
        program opens a bus or starts PWM.
        Examples:
          pinctrl get              Prints state of all GPIOs one per line
          pinctrl get 10           Prints state of GPIO10
          pinctrl get 10,11        Prints state of GPIO10 and GPIO11
          pinctrl -e set 17 pu     Enable GPIO17 ~50k in-pad pull up, echoing the result
          pinctrl set 17 op        Set GPIO17 to be an output
          pinctrl set 17 dl        Set GPIO17 to output low/zero (must already be set as an output)
          pinctrl set 17 ip pd     Set GPIO17 to input with pull down
          pinctrl set 20 op pn dh  Set GPIO20 to output with no pull and driving high
          pinctrl set 17 no        Give GPIO17 back
          pinctrl lev 4            Prints the level (1 or 0) of GPIO4

        """
}
