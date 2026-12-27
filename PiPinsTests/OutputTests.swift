// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import PiHeader
import PiHeader.Simulation
import PiPins
import Testing

extension PinTests { @Suite struct OutputTests {
    init() { sim_start() }

    @Test func aPinIsOursWhileTheObjectExists() throws {
        let before = try status(17)
        #expect(before.isHigh == nil && before.pull == .down && before.holder == .nobody)
        do {
            let led = try OutputPin(17)
            #expect(try status(17).holder == .thisProgram && status(17).isOutput && status(17).isHigh == false && !led.isOn)
            try led.turnOn()
            #expect(try status(17).isHigh == true && led.isOn)
            try led.toggle()
            #expect(try status(17).isHigh == false && !led.isOn)
            try led.turn(on: true)
            #expect(try status(17).isHigh == true)
            try led.turnOff()
            #expect(try status(17).isHigh == false)
        }
        #expect(try status(17) == before)
    }

    @Test func activeLow() throws {
        let relay = try OutputPin(22, activeLow: true), other = try OutputPin(23, on: true, activeLow: true)
        #expect(try status(22).isHigh == true && !relay.isOn && status(23).isHigh == false && other.isOn)
        try relay.turnOn()
        #expect(try status(22).isHigh == false && relay.isOn)
    }

    @Test func staysAtTheEnd() throws {
        do { _ = try OutputPin(25, on: true, staysAtEnd: true) }
        let left = try status(25)
        guard case .leftBy(let name) = left.holder else {
            Issue.record("\(left)")
            return
        }
        #expect(left.isHigh == true && left.isOutput && !name.isEmpty)
    }

    @Test func aPinInUse() throws {
        let led = try OutputPin(17, on: true)
        #expect(error { try OutputPin(17) } == .inUse(pin: 17, by: .thisProgram))
        #expect(try status(17).isHigh == true, "the refused object has changed nothing")
        try led.turnOff()

        sim_occupy(23, "blink")
        let refused = error { try OutputPins([5, 23]) }
        #expect(refused == .inUse(pin: 23, by: .program("blink", process: 4321)))
        #expect(refused?.description == "GPIO 23 is in use by blink (process 4321).")
        #expect(PinError.inUse(pin: 12, by: .bus("Serial4")).description == "GPIO 12 is in use by the serial port Serial4.")
        #expect(PinError.inUse(pin: 2, by: .bus("I2C1")).description == "GPIO 2 is in use by the bus I2C1.")
        #expect(try status(5).holder == .nobody, "all or none")

        #expect(error { try OutputPin(9) } == .inUse(pin: 9, by: .system("NVRAM flash")))
        #expect(error { try InputPin(button: 14) } == .inUse(pin: 14, by: .system("console")))
    }

    /// The C library does not count claims, so our object would take the pin from the C code when it ends.
    @Test func aPinThatCCodeHas() throws {
        #expect(ph_claim(1 << 24) == PH_OK)
        #expect(error { try OutputPin(24) } == .inUse(pin: 24, by: .thisProgram))
        #expect(try status(24).holder == .thisProgram)
    }

    @Test func whatCannotBe() {
        #expect(error { try OutputPin(28) } == .notPossible("There is no GPIO 28. The header has GPIO 0 to 27."))
        #expect(error { try OutputPin(-1) } != nil)
        #expect(error { try OutputPin(.max) } != nil)
        #expect(error { try OutputPins([]) } != nil)
        #expect(error { try OutputPins([4, 4]) } != nil)
        sim_refuse(true)
        #expect(error { try OutputPin(4) } == .notAllowed)
        #expect("\(PinError.notAllowed)".contains("sudo"))
    }

    @Test func severalAtOnce() throws {
        let lights = try OutputPins([4, 17, 13]), relays = try OutputPins([27, 24], activeLow: true)
        #expect(try lights.pinsOn == [] && status(27).isHigh == true && status(24).isHigh == true)
        try lights.turn(on: [4, 13])
        try relays.turn(on: [24])
        let all = try PinStatus.all()
        #expect(all[4].isHigh == true && all[17].isHigh == false && all[13].isHigh == true && all[27].isHigh == true && all[24].isHigh == false)
        #expect(lights.pinsOn == [4, 13])
        #expect(error { try lights.turn(on: [5]) } != nil)
        #expect(lights.pinsOn == [4, 13])
        try lights.turn(on: [17])
        #expect(try status(17).isHigh == true && status(4).isHigh == false)
    }

    @Test func dimming() throws {
        var signal = PWMSignal()
        let led = try OutputPin(18)
        try led.dim(to: 0.25)
        #expect(sim_pwm(18, &signal) && signal.cycle == 5_000_000 && signal.pulse == 1_250_000 && led.isOn)
        for (asked, pulse) in [(7, 5_000_000), (-1, 0), (.nan, 0)] as [(Double, UInt64)] {
            try led.dim(to: asked)
            #expect(sim_pwm(18, &signal) && signal.pulse == pulse && led.isOn == (pulse > 0))
        }
        try led.dim(to: 0.5)
        try led.toggle()
        #expect(try !sim_pwm(18, nil) && status(18).isHigh == false && !led.isOn, "a dimmed light is on")
        try led.dim(to: 0.5)
        try led.turnOn()
        #expect(try !sim_pwm(18, nil) && status(18).isHigh == true)
    }

    @Test func dimmingActiveLow() throws {
        var signal = PWMSignal()
        let led = try OutputPin(18, activeLow: true)
        try led.dim(to: 0.25)
        #expect(sim_pwm(18, &signal) && signal.pulse == 3_750_000)
        try led.turnOff()
        #expect(try status(18).isHigh == true)
    }

    /// Whoever makes the signal, the hardware on 18 or a thread on 17: what was stopped must not start when the object ends.
    @Test(arguments: [17, 18], [false, true]) func afterASignal(number: Int, activeLow: Bool) throws {
        for (brightness, isOn) in [(0, false), (1, true)] as [(Double, Bool)] {
            do {
                let motor = try OutputPin(number, activeLow: activeLow, staysAtEnd: true)
                try motor.turn(on: !isOn)
                try motor.dim(to: brightness)
            }
            #expect(try status(number).isHigh == (isOn != activeLow))
        }
        do {
            let motor = try OutputPin(number, activeLow: activeLow), watcher = try InputPin(22, pull: .none)
            sim_connect(Int32(number), 22)
            try motor.turnOn()
            try motor.dim(to: 0)
            #expect(try watcher.isOn == activeLow)
        }
        if number == 17 {
            do {
                let motor = try OutputPin(17, activeLow: activeLow, staysAtEnd: true)
                try motor.dim(to: 0.5)
            }
            #expect(try status(17).isHigh == activeLow, "a thread's signal ends with the object, and then the pin is off")
        }
    }

    @Test func pulses() throws {
        var signal = PWMSignal()
        let servo = try OutputPin(18)
        try servo.pulse(for: .microseconds(1500), every: .milliseconds(20))
        #expect(sim_pwm(18, &signal) && signal.cycle == 20_000_000 && signal.pulse == 1_500_000)
        for (width, cycle) in [(2, 1), (-1, 1), (0, 1_000_000)] as [(Int64, Int64)] {
            #expect(error { try servo.pulse(for: .seconds(width), every: .seconds(cycle)) } != nil)
        }
        #expect(sim_pwm(18, &signal) && signal.pulse == 1_500_000, "a refused change leaves the signal alone")

        let other = try OutputPin(17)
        #expect(error { try other.pulse(for: .milliseconds(1), every: .milliseconds(20), requiresHardware: true) } != nil)
        #expect(error { try other.pulse(for: .microseconds(5), every: .microseconds(20)) } != nil, "too fast for a thread")
        #expect(!other.isOn)
        try other.dim(to: 0.5)
        #expect(ph_pwm_kind(17) == PH_PWM_SOFTWARE)
        try other.turnOff()
        #expect(ph_pwm_kind(17) == 0)
    }

    @Test func onlyTheDriverForPWMEnded() throws {
        /// Refuses two calls, as the library opens the service anew once by itself. 0xe00002d8 is kIOReturnNotReady.
        func end() {
            sim_at_call(kHeaderPWMService, UInt32(kPWMSet), true) { sim_fail_call(kHeaderPWMService, UInt32(kPWMSet), Int32(bitPattern: 0xe000_02d8), false) }
            sim_fail_call(kHeaderPWMService, UInt32(kPWMSet), Int32(bitPattern: 0xe000_02d8), false)
        }
        let led = try OutputPin(18)
        end()
        let refused = error { try led.pulse(for: .milliseconds(1), every: .milliseconds(20), requiresHardware: true) }
        #expect(refused != nil && refused != .lost && !led.isOn)
        end()
        try led.dim(to: 0.5)
        #expect(ph_pwm_kind(18) == PH_PWM_SOFTWARE, "a thread does it instead")
        try led.turnOn()
        #expect(try status(18).isHigh == true && status(18).holder == .thisProgram)
    }
} }
