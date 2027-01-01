// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import IOKit
import Synchronization

/// A board that exists only in memory, for tests, previews and work on a Mac. It answers in the firmware's own form, so that everything above
/// the source runs as it does on a real board.
public final class SimulatedBoard: BoardSource {
    public struct State: Sendable {
        public var temperature = 40.6
        public var throttling: ThrottlingState = []
        public var clocks: [ClockDomain: Int] = [.arm: 2_400_027_136, .core: 910_007_424, .v3d: 1_150_012_416]
        /// As with the full speed switched on in macOS, on a chip of the revision D0.
        public var clockLimits = ClockLimits(arm: 2_400_000_000, graphics: 1_150_000_000, isFullSpeedWanted: true)
        public var voltages: [VoltageRail: Double] = [.core: 0.8658, .memoryController: 0.6, .memoryIO: 0.6, .memoryPhysical: 1.1]
        public var powerChannels = State.measuredChannels
        public var usbMaxCurrent = true
        public var fan: FanReading? = FanReading(rpm: 2794, level: 64.0 / 255, temperature: 40.6)
        /// The driver's own curve is the one of RP1Fan. `nil` is a driver without the calls.
        public var fanControl: FanControlState? = FanControlState(holder: .nobody, own: State.driversCurve, lowest: State.driversCurve)
        /// If set, the calls for the curve give it.
        public var fanControlError: BoardError?
        /// If set, a curve is refused with it, and the one before stays.
        public var setFanCurveError: BoardError?
        /// The lowest that RP1Fan allows: what Raspberry Pi documents for this fan (https://www.raspberrypi.com/documentation/computers/raspberry-pi.html), and a quarter below 50 degrees, where theirs stands still.
        public static let driversLowest = FanCurve([(0, 64), (50_000, 77), (60_000, 128), (67_500, 179), (75_000, 255)].map { FanCurve.Step(from: $0.0, speed: $0.1) })
        static let driversCurve = FanCurve([(0, 64), (50_000, 102), (57_000, 153), (64_000, 204), (70_000, 255)].map { FanCurve.Step(from: $0.0, speed: $0.1) })
        /// `nil` is a board without the light's driver.
        public var statusLight: DriverSwitch? = DriverSwitch(isOn: false, driver: "1")
        /// If set, the light cannot be switched, but still be looked at.
        public var setStatusLightError: BoardError?
        /// `nil` is an older Wi-Fi driver.
        public var wifi: WiFiReading? = WiFiReading(automatic: DriverSwitch(isOn: false, driver: "1", count: 0, failures: 0), band: .ghz5)
        /// What a restart is answered with.
        public var wifiRestartAnswer = WiFiRestartAnswer.accepted
        /// How often one looks after a restart until there is a network again; `nil` if it does not come back.
        public var looksUntilWiFi: Int? = 3
        /// The network goes away after the answer, and the chip is left as it is.
        public var losesWiFiBeforeRestart = false
        /// What the next looks after a restart find, the last one stays.
        public var bandsToCome: [WiFiReading.Band] = []
        /// If set, it cannot be switched or restarted, but still be looked at.
        public var setWiFiRestartError: BoardError?
        public var pcieLink: PCIeLink? = PCIeLink(generation: 3)
        /// As on a Pi 5.
        public var bootloader: BootloaderReading? = BootloaderReading(config: "[all]\nBOOT_UART=1\nBOOT_ORDER=0xf461\nNET_INSTALL_AT_POWER_ON=1", isCut: false, isOpen: true,
                                                                      version: "2026/12/02 07:14:07\nversion 8f766213c5769196abf8b8d03fc773c3c4b3ce1a (release)\ntimestamp 1796195647")
        public var startDrive: BootOrder.Step? = .nvme
        public var revision = BoardRevision(code: 0xd04171)
        public var supplyCurrent: Int? = 5000
        /// If set, the firmware gives this error for every request.
        public var firmwareError: BoardError?

        public init() {}

        /// A supply that is too weak, as it was a moment ago too.
        public static var undervoltage: State {
            var state = State()
            state.throttling = [.undervoltage, .frequencyCapped, .undervoltageOccurred, .frequencyCappingOccurred]
            state.clocks[.arm] = 1_500_019_456
            state.supplyCurrent = 3000
            state.usbMaxCurrent = false
            state.setInputVoltage(4.58)
            return state
        }

        /// Hot, with a fan that does not turn.
        public static var overheated: State {
            var state = State()
            state.temperature = 84.2
            state.throttling = [.throttled, .throttlingOccurred]
            state.clocks[.arm] = 1_800_020_352
            state.pcieLink = PCIeLink(generation: 2, hasFallenBack: true)
            state.bootloader = BootloaderReading(config: "[all]\nBOOT_ORDER=0x21\nPOWER_OFF_ON_HALT=1\nWAIT_FOR_POWER_BUTTON=1\nSD_BOOT_MAX_RETRIES=-1\nCLIENT_IP=hidden", isCut: false, version: nil)
            state.fan = FanReading(rpm: 0, level: 1, fault: .noRotation, temperature: 84.2)
            state.fanControl?.holder = .stalled
            return state
        }

        /// As macOS on the Pi is without the mailbox's driver: the fan's driver, an old one, but no firmware.
        public static var withoutFirmware: State {
            var state = State()
            state.firmwareError = .driverMissing(SystemBoard.mailboxDriver)
            state.fanControl = nil
            state.statusLight = nil
            state.wifi = nil
            state.clockLimits = ClockLimits(graphics: 1_150_000_000)
            return state
        }

        /// The firmware answers, but the fan's driver isn't there.
        public static var withoutFan: State {
            var state = State()
            state.fan = nil
            return state
        }

        /// None of the drivers that pitayaOS Settings asks.
        public static var withoutDrivers: State {
            var state = withoutFirmware
            state.fan = nil
            state.pcieLink = nil
            state.clockLimits = ClockLimits()
            return state
        }

        /// One of the states above by its name; the normal one for every other name.
        public static func named(_ name: String) -> State {
            switch name {
            case "undervoltage": undervoltage
            case "overheated": overheated
            case "withoutFirmware": withoutFirmware
            case "withoutFan": withoutFan
            case "withoutDrivers": withoutDrivers
            default: State()
            }
        }

        public mutating func setInputVoltage(_ volts: Double) {
            for index in powerChannels.indices where powerChannels[index].name == PowerChannel.input {
                powerChannels[index].value = volts
            }
        }

        /// From a Pi 5 with a 5 A supply.
        static let measuredChannels: [PowerChannel] = [
            ("3V7_WL_SW_A", 0, 0.07612254), ("3V3_SYS_A", 1, 0.06733918), ("1V8_SYS_A", 2, 0.12589500), ("DDR_VDD2_A", 3, 0.00097593),
            ("DDR_VDDQ_A", 4, 0), ("1V1_SYS_A", 5, 0.24691030), ("0V8_SW_A", 6, 0.22446390), ("VDD_CORE_A", 7, 0.67867990),
            ("3V3_DAC_A", 17, 0), ("3V3_ADC_A", 18, 0), ("0V8_AON_A", 16, 0.00305250), ("HDMI_A", 22, 0.00818070),
            ("3V7_WL_SW_V", 8, 3.71555200), ("3V3_SYS_V", 9, 3.32209700), ("1V8_SYS_V", 10, 1.80512600), ("DDR_VDD2_V", 11, 1.10769100),
            ("DDR_VDDQ_V", 12, 0.60183090), ("1V1_SYS_V", 13, 1.10586000), ("0V8_SW_V", 14, 0.80146440), ("VDD_CORE_V", 15, 0.87274640),
            ("3V3_DAC_V", 20, 3.32325700), ("3V3_ADC_V", 21, 3.31409900), ("0V8_AON_V", 19, 0.80234350), ("HDMI_V", 23, 5.14560000),
            ("EXT5V_V", 24, 5.13890000), ("BATT_V", 25, 3.05811700),
        ].map { PowerChannel(name: $0.0, unit: $0.0.hasSuffix("_A") ? .current : .volt, number: $0.1, value: $0.2) }
    }

    private let state: Mutex<State>

    public init(_ state: State = State()) {
        self.state = Mutex(state)
    }

    public func update(_ change: @Sendable (inout State) -> Void) {
        state.withLock { change(&$0) }
    }

    private var now: State { state.withLock { $0 } }

    public func identity() throws(BoardError) -> BoardIdentity {
        BoardIdentity(modelIdentifier: "RaspberryPi5,1", usableMemory: (8 << 30) - (512 << 10), isSimulated: true)
    }

    public func complete(_ identity: inout BoardIdentity) throws(BoardError) {
        let now = now
        if let error = now.firmwareError {
            throw error
        }
        identity.revision = now.revision ?? identity.revision
        identity.supplyCurrent = now.supplyCurrent ?? identity.supplyCurrent
    }

    public func fan() throws(BoardError) -> FanReading {
        guard let fan = now.fan else {
            throw .driverMissing(SystemBoard.fanDriver)
        }
        // With an app's curve it turns faster: the Pi's own fan has some 8000 rpm at most.
        if fan.fault == nil, let control = now.fanControl, control.set != nil, let temperature = fan.temperature, control.level(at: temperature) > fan.level {
            let level = control.level(at: temperature)
            return FanReading(rpm: Int(8000 * level), level: level, temperature: temperature)
        }
        return fan
    }

    public func fanControl() throws(BoardError) -> FanControlState {
        let now = now
        if let error = now.fanControlError {
            throw error
        }
        guard now.fan != nil else {
            throw .driverMissing(SystemBoard.fanDriver)
        }
        guard let control = now.fanControl else {
            throw .unsupported(nil)
        }
        return control
    }

    public func setFanCurve(_ curve: FanCurve?) throws(BoardError) {
        let control = try fanControl()
        if let error = now.setFanCurveError {
            throw error
        }
        let isRefused = curve?.isValid == false
        state.withLock { state in
            if let curve, !isRefused {
                state.fanControl?.holder = .thisApp
                state.fanControl?.set = curve
            } else if control.holder == .thisApp {
                state.fanControl?.holder = .nobody
                state.fanControl?.set = nil
            }
        }
        if isRefused {
            throw .failed(kIOReturnBadArgument)
        }
    }

    public func statusLight() throws(BoardError) -> DriverSwitch {
        guard let light = now.statusLight else {
            throw .driverMissing(SystemBoard.statusLightDriver)
        }
        return light
    }

    public func setStatusLight(followsDisks: Bool) throws(BoardError) {
        _ = try statusLight()
        if let error = now.setStatusLightError {
            throw error
        }
        state.withLock { $0.statusLight?.isOn = followsDisks }
    }

    public func wifi() throws(BoardError) -> WiFiReading {
        let reading = state.withLock { state in
            if !state.bandsToCome.isEmpty { state.wifi?.band = state.bandsToCome.removeFirst() }
            return state.wifi
        }
        guard let reading else {
            throw .unsupported(nil)
        }
        return reading
    }

    public func setWiFiRestart(_ isOn: Bool) throws(BoardError) {
        try requireWiFi()
        state.withLock { $0.wifi?.automatic.isOn = isOn }
    }

    public func restartWiFi() throws(BoardError) -> WiFiRestartAnswer {
        try requireWiFi()
        return state.withLock { state in
            if state.wifi?.band == WiFiReading.Band.none, state.wifiRestartAnswer == .accepted {
                return .notReady
            }
            if state.wifiRestartAnswer == .accepted {
                if !state.losesWiFiBeforeRestart {
                    state.wifi?.automatic.count? += 1
                    state.wifi?.mayBeSlow = false
                }
                // As the driver does it: at first still the old one.
                state.bandsToCome = [state.wifi?.band ?? .none, .none] + (state.looksUntilWiFi.map { Array(repeating: .none, count: $0) + [.ghz5] } ?? [])
            }
            return state.wifiRestartAnswer
        }
    }

    private func requireWiFi() throws(BoardError) {
        guard now.wifi != nil else {
            throw .unsupported(nil)
        }
        if let error = now.setWiFiRestartError {
            throw error
        }
    }

    public func bootloader() throws(BoardError) -> BootloaderReading {
        let now = now
        if let error = now.firmwareError {
            throw error
        }
        guard let bootloader = now.bootloader else {
            throw .unsupported(nil)
        }
        return bootloader
    }

    public func startRecord() -> StartRecord {
        StartRecord(drive: now.startDrive)
    }

    public func clockLimits() -> ClockLimits { now.clockLimits }

    public func pcieLink() throws(BoardError) -> PCIeLink? {
        guard let link = now.pcieLink else {
            throw .driverMissing(SystemBoard.pcieDriver)      // as it is with nothing connected
        }
        return link
    }

    public func response(to request: FirmwareRequest) throws(BoardError) -> String {
        let now = now
        if let error = now.firmwareError {
            // As SystemBoard does it.
            if request == .temperature, let temperature = now.fan?.temperature {
                return "temp=" + String(format: "%.1f", temperature) + "'C"
            }
            throw error
        }
        return switch request {
        case .temperature: "temp=" + String(format: "%.1f", now.temperature) + "'C"
        case .throttling: "throttled=0x" + String(now.throttling.rawValue, radix: 16)
        case .clock(let domain): "frequency(0)=\(now.clocks[domain] ?? 0)"
        case .voltage(let rail): "volt=" + String(format: "%.4f", now.voltages[rail] ?? 0) + "V"
        case .powerChannels: now.powerChannels.map(\.line).joined(separator: "\n")
        case .version: "2026/05/11 12:20:02 \nCopyright (c) 2012 Broadcom\nversion 66f33f7e (release) (embedded)"
        case .usbMaxCurrent: "usb_max_current_enable=\(now.usbMaxCurrent ? 1 : 0)"
        case .bootloaderSettings: now.bootloader?.settings.text ?? ""
        case .bootloaderVersion: now.bootloader?.version ?? ""
        }
    }
}
