// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader

/// What pigpio's clients send, by the numbers of pigpio.h (version 79, public domain).
enum Command: UInt32 {
    case MODES = 0, MODEG, PUD, READ, WRITE, PWM, PRS, PFS, SERVO, WDOG, BR1, BR2, BC1, BC2, BS1, BS2, TICK, HWVER
    case NO = 18, NB, NP, NC, PRG, PFG, PRRG, HELP, PIGPV, WVCLR, WVAG, WVAS, WVGO, WVGOR, WVBSY, WVHLT, WVSM, WVSP, WVSC, TRIG
    case PROC = 38, PROCD, PROCR, PROCS, SLRO, SLR, SLRC, PROCP, MICS, MILS, PARSE, WVCRE, WVDEL, WVTX, WVTXR, WVNEW
    case I2CO = 54, I2CC, I2CRD, I2CWD, I2CWQ, I2CRS, I2CWS, I2CRB, I2CWB, I2CRW, I2CWW, I2CRK, I2CWK, I2CRI, I2CWI, I2CPC, I2CPK
    case SPIO = 71, SPIC, SPIR, SPIW, SPIX, SERO, SERC, SERRB, SERWB, SERR, SERW, SERDA, GDC, GPW, HC, HP, CF1, CF2
    case BI2CC = 89, BI2CO, BI2CZ, I2CZ, WVCHA, SLRI, CGI, CSI, FG, FN, NOIB, WVTXM, WVTAT, PADS, PADG
    case FO = 104, FC, FR, FW, FS, FL, SHELL, BSPIC, BSPIO, BSPIX, BSCX, EVM, EVT, PROCU, WVCAP
    static let last = WVCAP.rawValue
}

/// The numbers that pigpio's clients know, and have a sentence for. Each is written out: without that Swift counts up.
enum Fault: Int32 {
    case initFailed = -1, badUserGPIO = -2, badGPIO = -3, badMode = -4, badLevel = -5, badPull = -6, badPulseWidth = -7, badDutyCycle = -8
    case badWatchdog = -15, badDutyRange = -21, badPathName = -23, noHandle = -24, badHandle = -25, notPermitted = -41, somePermitted = -42, badPulseLength = -46
    case inUse = -50, badMicroseconds = -64, badMilliseconds = -65, badWave = -66, i2cOpenFailed = -71, spiOpenFailed = -73, badI2CBus = -74, badI2CAddress = -75
    case badSPIChannel = -76, badFlags = -77, badSPISpeed = -78, badParameter = -81, i2cWriteFailed = -82, i2cReadFailed = -83, badSPICount = -84, unknownCommand = -88
    case spiTransferFailed = -89, notPWM = -92, notServo = -93, notClock = -94, notHardwarePWM = -95, badHardwareFrequency = -96, badHardwareDuty = -97
    case badI2CSegment = -106, badSMBusCommand = -107, badI2CWriteLength = -109, badI2CReadLength = -110, badI2CCommand = -111, deprecated = -120, badFilter = -125, badEvent = -143
    case noFileAccess = -137
}

/// The client hears the number, and the log the reason: pigpio's own words are all that a client can show.
struct Refusal: Error {
    let fault: Fault
    var reason: String?
    /// The driver had ended before it began, so it may be tried again.
    var isDriverGone = false

    init(_ fault: Fault, _ reason: String? = nil) {
        self.fault = fault
        self.reason = reason
    }

    /// From an error of libPiHeader. `fault` is for what is wrong with this call alone.
    init(_ error: Int32, _ fault: Fault) {
        self.fault = switch Int(error) {
        case PH_NO_DRIVER, PH_FORKED: .initFailed
        case PH_BUSY where fault == .notPermitted: .inUse
        case PH_NOT_ALLOWED: .notPermitted
        default: fault
        }
        reason = String(cString: ph_error_text(error))
        isDriverGone = [PH_NO_DRIVER, PH_NOT_CLAIMED].contains(Int(error))
    }
}

struct Request {
    static let size = 16
    let command: UInt32, first: UInt32, second: UInt32, length: UInt32
    var extra: [UInt8] = []

    init(command: UInt32, first: UInt32, second: UInt32, length: UInt32 = 0, extra: [UInt8] = []) {
        (self.command, self.first, self.second, self.length, self.extra) = (command, first, second, length, extra)
    }

    init(head: [UInt8]) {
        self.init(command: head.word(0), first: head.word(4), second: head.word(8), length: head.word(12))
    }

    /// No client sends such a thing. It may be a web browser or something else that has found the port.
    var isForeign: Bool { command > Command.last || length > 0xffff }

    /// A number behind the command. Without it pigpio takes whatever is there.
    func number(_ index: Int = 0) throws -> UInt32 {
        guard extra.count >= 4 * index + 4 else { throw Refusal(.badParameter) }
        return extra.word(4 * index)
    }

    func answer(_ result: Int32, _ data: [UInt8] = []) -> [UInt8] {
        [command, first, second, UInt32(bitPattern: result)].flatMap(\.bytes) + data
    }
}

extension FixedWidthInteger {
    var bytes: [UInt8] { withUnsafeBytes(of: littleEndian) { Array($0) } }
}

extension [UInt8] {
    func word(_ place: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(self[place + $1]) << (8 * $1) } }
}

/// Microseconds, the clock of every tick that a client hears. It goes round after 71.6 minutes, as in pigpio.
func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000 }
