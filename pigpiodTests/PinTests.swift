// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
import PiHeader.Simulation
import Testing

extension AllTests { @Suite final class PinTests: ServerCase {
    private lazy var client = Client(port: port)

    init() throws { try super.init() }

    @Test func versionAndBoard() {
        #expect(client.call(.PIGPV) == Reply(79))
        // The fields of a revision code that say Pi 5
        #expect(client.call(.HWVER).result >> 4 & 0xffff == 0x0417 && client.call(.HWVER).result >> 23 == 1)
        let tick = UInt32(bitPattern: client.call(.TICK).result), time = UInt32(truncatingIfNeeded: clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000)
        #expect(time &- tick < 1_000_000)
        #expect(client.call(.BR2) == Reply(0) && client.call(.MICS, 10) == Reply(0) && client.call(.MILS, 1) == Reply(0))
    }

    @Test func modesAndLevels() {
        #expect(client.call(.MODEG, 17) == Reply(0) && client.call(.MODES, 17, 1) == Reply(0) && client.call(.MODEG, 17) == Reply(1))
        #expect(client.call(.WRITE, 17, 1) == Reply(0) && pin(17).level == 1 && client.call(.READ, 17) == Reply(1))
        #expect(client.call(.BR1).result >> 17 & 1 == 1)
        #expect(client.call(.MODES, 17, 0) == Reply(0) && pin(17).output == 0)
        #expect(client.call(.WRITE, 17, 0) == Reply(0) && pin(17).output == 1 && pin(17).level == 0, "writing makes it an output")
        // One that was never touched: its input is off until somebody reads it.
        sim_drive(22, 1)
        #expect(pin(22).blind == 1 && client.call(.READ, 22) == Reply(1))
        #expect(client.call(.PUD, 22, 2) == Reply(0) && pin(22).pull == kGPIOPullUp)
        #expect(client.call(.PUD, 22, 1) == Reply(0) && pin(22).pull == kGPIOPullDown)
    }

    @Test func aPinThatIsMadeAnOutputKeepsItsLevel() {
        client.call(.WRITE, 17, 1)
        client.call(.MODES, 17, 0)
        client.call(.MODES, 17, 1)
        #expect(pin(17).output == 1 && pin(17).level == 1)
    }

    @Test func otherFunctions() {
        #expect(client.call(.MODES, 2, 4) == Reply(0) && client.call(.MODES, 10, 4) == Reply(0) && client.call(.MODES, 20, 3) == Reply(0))
        #expect(pin(2).holder == kPinFree, "the bus takes it when it is opened")
        #expect(client.call(.MODES, 17, 4) == Reply(.notPermitted) && lines.has("GPIO 17 another function"))
        #expect(client.call(.MODEG, 14) == Reply(4), "the console")
        #expect(client.call(.MODES, 12, 3) == Reply(0) && client.call(.MODES, 16, 7) == Reply(0) && client.call(.MODES, 12, 5) == Reply(.notPermitted))
        let bus = client.call(.I2CO, 1, 0x50, number: 0)
        #expect(bus == Reply(0) && client.call(.MODEG, 2) == Reply(4) && client.call(.WRITE, 2, 1) == Reply(.inUse))
        #expect(client.call(.MODES, 18, 2) == Reply(0) && client.call(.MODES, 12, 4) == Reply(0) && client.call(.HP, 18, 1000, number: 500_000) == Reply(0))
        #expect(client.call(.MODEG, 18) == Reply(2) && client.call(.MODES, 18, 2) == Reply(0) && client.call(.GDC, 18) == Reply(500_000), "putting back what it had")
    }

    @Test func aDriverWithoutPWM() {
        sim_pwm_away(true)
        client.call(.WRITE, 12, 1)
        #expect(client.call(.HP, 12, 1000, number: 500_000) == Reply(.notHardwarePWM) && lines.has("no PWM in hardware") && pin(12).level == 1)
        #expect(client.call(.PWM, 12, 128) == Reply(0) && client.call(.GDC, 12) == Reply(128) && ph_pwm_kind(12) == PH_PWM_SOFTWARE)
        #expect(client.call(.SERVO, 12, 1500) == Reply(0) && client.call(.GPW, 12) == Reply(1500))
        #expect(client.call(.HP, 12, 1000, number: 500_000) == Reply(.notHardwarePWM) && client.call(.GPW, 12) == Reply(1500) && ph_pwm_kind(12) == PH_PWM_SOFTWARE, "the servo goes on")
        sim_pwm_away(false)
        #expect(client.call(.HP, 12, 1000, number: 500_000) == Reply(0) && client.call(.GPW, 12) == Reply(.notServo) && ph_pwm_kind(12) == PH_PWM_HARDWARE, "software gives way to it")
        #expect(client.call(.HP, 12, 0, number: 0) == Reply(0) && ph_pwm_kind(12) == 0)
    }

    /// The numbers are those of UART0 and UART5 in the data sheet of the Raspberry Pi 4's chip.
    @Test func aSerialPortHasThePin() {
        for (pin, port, mode) in [(12, "Serial4", 3), (13, "Serial4", 3), (14, "Serial4", 3), (14, "Serial0", 4), (15, "Serial0", 4), (16, "Serial0", 7), (17, "Serial0", 7), (16, "SPI1", 3)] {
            sim_occupy_by_bus(Int32(pin), port)
            #expect(client.call(.MODEG, pin) == Reply(Int32(mode)), "\(port) on GPIO \(pin)")
        }
        #expect(client.call(.WRITE, 12, 1) == Reply(.inUse) && lines.has("GPIO 12 is in use by the serial port Serial4"))
    }

    /// From pigpio.h, and not from the server's own list: clients take everything from 0 up for success.
    @Test func numbersOfTheErrors() {
        for (command, first, second, number) in [(Command.READ, 54, 0, -3), (.MODES, 4, 8, -4), (.MODES, 54, 0, -3), (.WRITE, 4, 2, -5), (.PUD, 4, 3, -6), (.SERVO, 4, 499, -7), (.PWM, 4, 256, -8),
                                                 (.GDC, 32, 0, -2), (.WDOG, 4, 60_001, -15), (.PRS, 4, 24, -21), (.NC, 32, 0, -25), (.MODES, 1, 0, -41), (.BC2, 1, 0, -42), (.MICS, 1_000_001, 0, -64),
                                                 (.MILS, 60_001, 0, -65), (.HP, 4, 1000, -81), (.WVAG, 0, 0, -88), (.GDC, 4, 0, -92), (.GPW, 4, 0, -93), (.HC, 4, 0, -94), (.FG, 4, 300_001, -125),
                                                 (.FO, 0, 0, -137), (.EVT, 32, 0, -143)] {
            #expect(client.call(command, first, second).result == number, "\(command) \(first) \(second)")
        }
        let others: [(Fault, Int32)] = [(.initFailed, -1), (.badPathName, -23), (.noHandle, -24), (.badPulseLength, -46), (.inUse, -50), (.badWave, -66), (.i2cOpenFailed, -71), (.spiOpenFailed, -73), (.badI2CBus, -74),
            (.badI2CAddress, -75), (.badSPIChannel, -76), (.badFlags, -77), (.badSPISpeed, -78), (.i2cWriteFailed, -82), (.i2cReadFailed, -83), (.badSPICount, -84), (.spiTransferFailed, -89), (.notHardwarePWM, -95),
            (.badHardwareFrequency, -96), (.badHardwareDuty, -97), (.badI2CSegment, -106), (.badSMBusCommand, -107), (.badI2CWriteLength, -109), (.badI2CReadLength, -110), (.badI2CCommand, -111), (.deprecated, -120)]
        for (fault, number) in others { #expect(fault.rawValue == number, "\(fault)") }
    }

    /// pigpio's gpio_status.py asks for the mode and the level of 0 to 31. Other programs can have the pins after that.
    @Test func everyPinHasAnAnswer() {
        for pin in 0...53 { #expect(client.call(.MODEG, pin).result >= 0 && client.call(.READ, pin).result >= 0, "\(pin)") }
        #expect(client.call(.MODEG, 28) == Reply(0) && client.call(.READ, 53) == Reply(0))
        #expect((0..<Int(kHeaderPins)).allSatisfy { pin($0).holder != kPinApp })
    }

    @Test func aPinThatWasOnlyReadGoesBack() {
        sim_drive(22, 1)
        #expect(client.call(.READ, 22) == Reply(1) && pin(22).holder == kPinFree && pin(22).blind == 1)
        // One that was set stays, also when it is read.
        client.call(.PUD, 22, 1)
        #expect(client.call(.READ, 22) == Reply(1) && pin(22).holder == kPinApp && pin(22).pull == kGPIOPullDown)
    }

    /// Permission first, then the number of the pin, then the value, as in pigpio
    @Test(arguments: [
        (Command.MODES, 0, 9, Fault.notPermitted), (.MODES, 28, 0, .notPermitted), (.MODES, 53, 0, .notPermitted), (.MODES, 54, 0, .badGPIO), (.MODES, -1, 0, .badGPIO), (.MODES, 4, 8, .badMode),
        (.PUD, 1, 0, .notPermitted), (.PUD, 54, 0, .badGPIO), (.PUD, 4, 3, .badPull), (.WRITE, 1, 0, .notPermitted), (.WRITE, 54, 0, .badGPIO), (.WRITE, 4, 2, .badLevel),
        (.READ, 54, 0, .badGPIO), (.MODEG, 54, 0, .badGPIO), (.PWM, 32, 0, .notPermitted), (.PWM, 54, 0, .badUserGPIO), (.PWM, 4, 256, .badDutyCycle),
        (.PRS, 4, 24, .badDutyRange), (.PRS, 4, 40_001, .badDutyRange), (.SERVO, 4, 499, .badPulseWidth), (.SERVO, 4, 2501, .badPulseWidth), (.SERVO, 0, 1500, .notPermitted),
        (.GDC, 4, 0, .notPWM), (.GPW, 4, 0, .notServo), (.GDC, 32, 0, .badUserGPIO), (.WDOG, 32, 0, .badUserGPIO), (.WDOG, 4, 60_001, .badWatchdog), (.FG, 4, 300_001, .badFilter),
        (.NB, 0, 1, .badHandle), (.NC, 32, 0, .badHandle), (.EVM, -1, 0, .badHandle), (.EVT, 32, 0, .badEvent), (.MICS, 1_000_001, 0, .badMicroseconds), (.MILS, 60_001, 0, .badMilliseconds),
        (.HP, 4, 1000, .badParameter), (.BC2, 1, 0, .somePermitted), (.BS2, 1 << 21, 0, .somePermitted), (.I2CC, 0, 0, .badHandle), (.SPIX, 0, 0, .badHandle),
    ])
    func errors(command: Command, first: Int, second: Int, fault: Fault) {
        #expect(client.call(command, first, second) == Reply(fault), "\(command) \(first) \(second)")
        #expect((0..<Int(kHeaderPins)).allSatisfy { pin($0).holder != kPinApp }, "and no pin was taken")
    }

    @Test(arguments: [
        (Command.WVAG, Fault.unknownCommand, "Waves"), (.WVAS, .unknownCommand, "Waves"), (.WVCRE, .unknownCommand, "Waves"), (.WVTX, .unknownCommand, "Waves"), (.WVCHA, .unknownCommand, "Waves"),
        (.WVGO, .deprecated, ""), (.WVDEL, .badWave, ""), (.PROC, .unknownCommand, "Scripts"), (.SHELL, .unknownCommand, "no other programs"), (.FO, .noFileAccess, "no files"), (.FL, .noFileAccess, "no files"),
        (.FR, .badHandle, ""), (.NO, .badPathName, "pipe"), (.HC, .notClock, "hardware_PWM"), (.SERO, .unknownCommand, "pyserial"), (.SLRO, .unknownCommand, "serial port"), (.FN, .unknownCommand, "glitch"),
        (.BI2CO, .unknownCommand, "i2c_open"), (.BSPIO, .unknownCommand, "spi_open"), (.BSCX, .unknownCommand, "not possible"), (.PADS, .unknownCommand, "not possible"), (.CF1, .unknownCommand, "functions"),
    ])
    func whatIsNotPossibleSaysSoAtOnce(command: Command, fault: Fault, reason: String) {
        #expect(client.call(command, 4, 9600) == Reply(fault))
        #expect(reason.isEmpty ? lines.all.isEmpty : lines.has(reason), "\(lines.all) and not \(reason)")
    }

    @Test func tidyingUpWavesIsNoError() {
        for command in [Command.WVCLR, .WVNEW, .WVHLT, .WVBSY, .HELP, .CGI] { #expect(client.call(command) == Reply(0)) }
        #expect(client.call(.WVTAT) == Reply(9999))
    }

    @Test func banks() {
        client.call(.MODES, 17, 1)
        client.call(.MODES, 22, 1)
        #expect(client.call(.BS1, 1 << 17 | 1 << 22) == Reply(0) && pin(17).level == 1 && pin(22).level == 1)
        #expect(client.call(.BC1, 1 << 17) == Reply(0) && pin(17).level == 0 && pin(22).level == 1)
        #expect(client.call(.BS1, 1 << 17 | 1) == Reply(.somePermitted) && pin(17).level == 1, "those that are possible are set all the same")
        sim_occupy(23, "other")
        client.call(.MODES, 24, 1)
        #expect(client.call(.BS1, 1 << 23 | 1 << 24) == Reply(.somePermitted) && pin(24).level == 1 && lines.has("GPIO 23 is in use by other"))
        #expect(client.call(.BC2, 0) == Reply(0) && client.call(.BS2, 0) == Reply(0))
        // On an input it is only for later.
        client.call(.MODES, 25, 0)
        client.call(.BS1, 1 << 25)
        #expect(pin(25).output == 0 && pin(25).latch == 1)
    }

    @Test func pinsOfOthers() {
        sim_occupy(17, "other")
        for command in [Command.MODES, .PUD, .WRITE, .PWM, .SERVO] { #expect(client.call(command, 17, 0) == Reply(.inUse), "\(command)") }
        #expect(lines.has("GPIO 17 is in use by other (process"))
        #expect(client.call(.READ, 17).result != 1)
        sim_refuse(true)
        #expect(client.call(.MODES, 22, 1) == Reply(.notPermitted) && lines.has(String(cString: ph_error_text(Int32(PH_NOT_ALLOWED)))))
    }

    private func signal(_ pin: Int32) -> (cycle: UInt64, pulse: UInt64)? {
        var signal = PWMSignal()
        return sim_pwm(pin, &signal) ? (signal.cycle, signal.pulse) : nil
    }

    @Test func frequencies() {
        for (asked, given, range) in [(0, 10, 20_000), (10, 10, 20_000), (15, 20, 10_000), (800, 800, 250), (900, 1000, 200), (7000, 8000, 25), (6000, 8000, 25), (100_000, 8000, 25)] {
            #expect(client.call(.PFS, 18, asked) == Reply(Int32(given)) && client.call(.PFG, 18) == Reply(Int32(given)) && client.call(.PRRG, 18) == Reply(Int32(range)), "\(asked)")
        }
        // The table in pigpio's description of set_PWM_frequency, for its usual steps of 5 microseconds
        for (frequency, range) in [(8000, 25), (4000, 50), (2000, 100), (1600, 125), (1000, 200), (800, 250), (500, 400), (400, 500), (320, 625), (250, 800), (200, 1000), (160, 1250), (100, 2000),
                                   (80, 2500), (50, 4000), (40, 5000), (20, 10_000), (10, 20_000)] {
            #expect(client.call(.PFS, 18, frequency) == Reply(Int32(frequency)) && client.call(.PRRG, 18) == Reply(Int32(range)), "\(frequency)")
        }
        #expect(client.call(.PRG, 17) == Reply(255) && client.call(.PFG, 17) == Reply(800) && client.call(.PRRG, 17) == Reply(250))
        #expect(pin(18).holder == kPinFree, "asking takes no pin")
    }

    @Test func pwm() throws {
        #expect(client.call(.PWM, 18, 51) == Reply(0) && client.call(.GDC, 18) == Reply(51) && client.call(.MODEG, 18) == Reply(1))
        #expect(try #require(signal(18)) == (1_250_000, 250_000))
        // The ratio stays, and the answer is the real range.
        #expect(client.call(.PRS, 18, 1000) == Reply(250) && client.call(.GDC, 18) == Reply(200) && client.call(.PRG, 18) == Reply(1000))
        #expect(client.call(.PFS, 18, 50) == Reply(50))
        #expect(try #require(signal(18)) == (20_000_000, 4_000_000))
        #expect(client.call(.MODES, 18, 1) == Reply(0) && signal(18) != nil, "the same mode again leaves it alone")
        #expect(client.call(.PWM, 18, 0) == Reply(0) && client.call(.GDC, 18) == Reply(0) && pin(18).level == 0, "0 is still PWM")
        #expect(client.call(.WRITE, 18, 1) == Reply(0) && signal(18) == nil && pin(18).level == 1 && client.call(.GDC, 18) == Reply(.notPWM))
        client.call(.PWM, 18, 500)
        #expect(client.call(.MODES, 18, 0) == Reply(0) && signal(18) == nil && client.call(.GDC, 18) == Reply(.notPWM))
        #expect(client.call(.PWM, 17, 128) == Reply(0) && ph_pwm_kind(17) == PH_PWM_SOFTWARE)
    }

    @Test func servo() throws {
        #expect(client.call(.SERVO, 12, 1500) == Reply(0) && client.call(.GPW, 12) == Reply(1500) && client.call(.GDC, 12) == Reply(.notPWM))
        #expect(try #require(signal(12)) == (20_000_000, 1_500_000))
        #expect(client.call(.SERVO, 12, 0) == Reply(0) && client.call(.GPW, 12) == Reply(0) && pin(12).level == 0)
        #expect(client.call(.PWM, 12, 10) == Reply(0) && client.call(.GPW, 12) == Reply(.notServo))
    }

    @Test func hardwarePWM() throws {
        #expect(client.call(.HP, 18, 38_000, number: 330_000) == Reply(0))
        #expect(try #require(signal(18)) == (26_316, 8_684))
        #expect(client.call(.GDC, 18) == Reply(330_000) && client.call(.PRG, 18) == Reply(1_000_000) && client.call(.PFG, 18) == Reply(38_000))
        #expect(client.call(.HP, 18, 0, number: 0) == Reply(0) && signal(18) == nil && client.call(.GDC, 18) == Reply(.notPWM))
        #expect(client.call(.HP, 17, 1000, number: 1) == Reply(.notHardwarePWM) && client.call(.HP, 18, 1_000_001, number: 1) == Reply(.badHardwareFrequency))
        #expect(client.call(.HP, 18, 1000, number: 1_000_001) == Reply(.badHardwareDuty) && client.call(.HP, 1, 1000, number: 1) == Reply(.notPermitted))
    }

    @Test func trigger() {
        let listening = Listening(port: port)
        client.call(.MODES, 17, 1)
        listening.listen(17)
        #expect(client.call(.TRIG, 17, 50, number: 1) == Reply(0))
        let ends = [listening.edge(17), listening.edge(17)]
        #expect(ends.map(\.?.level) == [1, 0] && ends[1]!.tick - ends[0]!.tick >= 50)
        #expect(client.call(.TRIG, 17, 0, number: 1) == Reply(.badPulseLength) && client.call(.TRIG, 17, 101, number: 1) == Reply(.badPulseLength))
        #expect(client.call(.TRIG, 17, 10, number: 2) == Reply(.badLevel) && client.call(.TRIG, 17, 10) == Reply(.badParameter))
    }

    /// Clients come and go: "pigs w 17 1" is over at once. When the server ends the pins go back.
    @Test func pinsStayWhenAClientLeaves() {
        do {
            let short = Client(port: port)
            short.call(.WRITE, 17, 1)
            short.call(.PWM, 18, 100)
        }
        usleep(20_000)
        #expect(pin(17).output == 1 && pin(17).level == 1 && signal(18) != nil && client.call(.GDC, 18) == Reply(100))
    }
} }

extension AllTests { @Suite final class PermittedPinTests: ServerCase {
    init() throws { try super.init(permitted: 1 << 1 | 1 << 17) }

    @Test func mask() {
        let client = Client(port: port)
        #expect(client.call(.WRITE, 1, 1) == Reply(0) && client.call(.WRITE, 17, 1) == Reply(0) && client.call(.WRITE, 18, 1) == Reply(.notPermitted))
        #expect(client.call(.READ, 18) == Reply(0) && client.call(.BS1, 1 << 17 | 1 << 18) == Reply(.somePermitted) && pin(18).latch == 0)
        #expect(pin(18).holder == kPinFree, "reading takes no pin")
    }
} }
