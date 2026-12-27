// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The board's values at one moment. What could not be read is `nil` or missing.
public struct BoardReading: Hashable, Sendable {
    /// In degrees Celsius.
    public var temperature: Double?
    public var throttling: ThrottlingState?
    public var fan: FanReading?
    /// In hertz. 0 is a clock that is off, as the graphics processor's is while it has nothing to do.
    public var clocks: [ClockDomain: Int] = [:]
    public var clockLimits = ClockLimits()
    /// `nil` if nothing is connected, too.
    public var pcieLink: PCIeLink?
    /// In volts.
    public var coreVoltage: Double?
    public var powerChannels: [PowerChannel] = []
    /// What has been asked for besides the temperature, throttling and the fan.
    public var asked: Board.Parts = []
    public var isFull: Bool { asked == .full }
    /// Why the firmware could not be asked, if so.
    public var firmwareError: BoardError?
    /// Why there is nothing about the fan, if so.
    public var fanError: BoardError?

    public init(temperature: Double? = nil, throttling: ThrottlingState? = nil, fan: FanReading? = nil) {
        self.temperature = temperature
        self.throttling = throttling
        self.fan = fan
    }

    /// The 5 V that the board gets, in volts.
    public var inputVoltage: Double? { voltage(of: PowerChannel.input) }

    /// The clock's battery, in volts. `nil` without a battery: the connector then has a voltage near 0.
    public var clockBatteryVoltage: Double? { voltage(of: PowerChannel.clockBattery).flatMap { $0 < 0.5 ? nil : $0 } }

    private func voltage(of name: String) -> Double? {
        powerChannels.first { $0.name == name && $0.unit == .volt }?.value
    }
}

/// A Raspberry Pi: asks a source and gives the answers as numbers.
///
/// The calls may wait for the hardware, some seconds if it is slow. Do not make them on the main thread, but for `identity()`.
public struct Board: Sendable {
    public let source: any BoardSource

    public init(source: any BoardSource) {
        self.source = source
    }

    /// What a reading has besides the temperature, throttling and the fan. Ask only for what somebody sees: while the firmware thinks, a core of the
    /// processor waits for it. Measured on a Raspberry Pi 5: 0.4 ms for a reading without any of these.
    public struct Parts: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        /// The two clocks and their limits, the core voltage and the PCI Express connection. The firmware takes 10 ms to measure a clock that runs.
        public static let processor = Parts(rawValue: 1)
        /// What the power chip measures: 26 questions, 41 ms in all, and the first to fail when the firmware is slow.
        public static let power = Parts(rawValue: 2)

        /// What the menu bar item needs.
        public static let summary: Parts = []
        public static let full: Parts = [.processor, .power]
    }

    /// What macOS itself knows of the board. It does not wait.
    public func identity() throws(BoardError) -> BoardIdentity {
        try source.identity()
    }

    /// The same with the revision and the supply's current, as far as the firmware can be asked.
    public func completed(_ identity: BoardIdentity) -> BoardIdentity {
        var identity = identity
        try? source.complete(&identity)
        return identity
    }

    public func firmwareVersion() -> FirmwareVersion? {
        (try? source.response(to: .version)).flatMap(FirmwareResponse.version)
    }

    /// Whether config.txt lifts the limit for the current of the USB ports.
    public func usbMaxCurrent() -> Bool? {
        (try? source.response(to: .usbMaxCurrent)).flatMap(FirmwareResponse.usbMaxCurrent)
    }

    public func fanControl() throws(BoardError) -> FanControlState {
        try source.fanControl()
    }

    public func setFanCurve(_ curve: FanCurve?) throws(BoardError) {
        try source.setFanCurve(curve)
    }

    public func statusLight() throws(BoardError) -> DriverSwitch {
        try source.statusLight()
    }

    public func setStatusLight(followsDisks: Bool) throws(BoardError) {
        try source.setStatusLight(followsDisks: followsDisks)
    }

    public func wifi() throws(BoardError) -> WiFiReading {
        try source.wifi()
    }

    public func setWiFiRestart(_ isOn: Bool) throws(BoardError) {
        try source.setWiFiRestart(isOn)
    }

    public func restartWiFi() throws(BoardError) -> WiFiRestartAnswer {
        try source.restartWiFi()
    }

    /// Throws `unsupported` if there is no use in asking again.
    public func bootloader() throws(BoardError) -> BootloaderReading {
        try source.bootloader()
    }

    public func startRecord() -> StartRecord {
        source.startRecord()
    }

    public func reading(_ parts: Parts) -> BoardReading {
        var reading = BoardReading()
        reading.temperature = ask(.temperature, for: &reading, FirmwareResponse.temperature)
        reading.throttling = ask(.throttling, for: &reading, FirmwareResponse.throttling)
        do throws(BoardError) {
            reading.fan = try source.fan()
        } catch {
            reading.fanError = error
        }
        if parts.contains(.processor) {
            reading.asked.insert(.processor)
            reading.pcieLink = (try? source.pcieLink()) ?? nil
            reading.clockLimits = source.clockLimits()
            for domain in [ClockDomain.arm, .v3d] {
                // The firmware also answers 0 for a clock that it does not know, but it knows these.
                reading.clocks[domain] = ask(.clock(domain), for: &reading, FirmwareResponse.frequency)
            }
            reading.coreVoltage = ask(.voltage(.core), for: &reading, FirmwareResponse.voltage)
        }
        if parts.contains(.power) {
            addPowerChannels(to: &reading)
        }
        return reading
    }

    /// Adds the part `power` to a reading.
    public func addPowerChannels(to reading: inout BoardReading) {
        reading.powerChannels = ask(.powerChannels, for: &reading, FirmwareResponse.powerChannels) ?? []
        reading.asked.insert(.power)
    }

    private func ask<Value>(_ request: FirmwareRequest, for reading: inout BoardReading, _ parse: (String) -> Value?) -> Value? {
        // A firmware that has just not answered is left in peace until the next reading. Each question could take seconds.
        guard reading.firmwareError != .timeout else {
            return nil
        }
        do {
            return parse(try source.response(to: request))
        } catch {
            if reading.firmwareError == nil || error == .timeout {
                reading.firmwareError = error
            }
            return nil
        }
    }
}
