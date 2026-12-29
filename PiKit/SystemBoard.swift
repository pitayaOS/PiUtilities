// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import IOKit

/// The board that macOS runs on.
///
/// The firmware's values come through the driver `mailboxDriver`. Without it, and for an app in the App Sandbox, which may not open it, they are
/// missing, but for the temperature, which the fan's driver measures at the same sensor.
public struct SystemBoard: BoardSource {
    // The drivers that PiKit asks, by their classes in the I/O Registry
    public static let mailboxDriver = "BroadcomBCM2712Mailbox"
    public static let fanDriver = "RP1Fan"
    public static let pcieDriver = "BroadcomBCM2712PCIe"
    public static let statusLightDriver = "BroadcomBCM2712StatusLight"
    public static let wifiDriver = "InfineonCYW43455"
    /// Its class for the chip on SDIO. Apple's Wi-Fi core demands this name.
    static let wifiClass = "AppleBCMWLANBusInterfaceSDIO"
    public static let clocksDriver = "BroadcomBCM2712Clocks"
    static let graphicsDriver = "BroadcomV3D71Accelerator"
    /// What these drivers were called before. `service(of:)` finds them under both names.
    static let formerNames = [mailboxDriver: "BCM2712Mailbox", clocksDriver: "BCM2712Clocks", fanDriver: "RaspberryPiRP1Fan"]

    private let model: String
    private let mailbox: Mailbox
    private let fanLink: FanLink
    private let light: StatusLightLink
    private let wifiLink: WiFiLink
    /// What the fan's driver publishes.
    private let fanProperties: @Sendable () throws(BoardError) -> [String: Any]
    /// The same of the driver for the external PCI Express connector.
    private let linkProperties: @Sendable () throws(BoardError) -> [String: Any]

    public init() {
        self.init(model: Self.boardModel(for: Self.macModel) { driver in
            let service = Self.service(of: driver)
            defer { if service != IO_OBJECT_NULL { IOObjectRelease(service) } }
            return service != IO_OBJECT_NULL
        })
    }

    /// What macOS calls this Mac. On a Raspberry Pi it can be the name of a virtual Mac: see `boardModel(for:isLoaded:)`.
    public static var macModel: String { systemString("hw.model") ?? "" }

    /// Every virtual Mac has this name, and so has a Raspberry Pi whose macOS was installed with Apple's own installer.
    static let virtualMac = "VirtualMac2,1"
    /// Each of these drivers needs hardware that only a board with a BCM2712 has. One is enough: a driver that is missing is told by its name.
    static let boardDrivers = [mailboxDriver, clocksDriver, fanDriver, pcieDriver]

    /// The name of the board for macOS's name of the Mac. A virtual Mac with a driver of the board is a Raspberry Pi. It gets the name that macOS had for every
    /// board with a BCM2712, as only the firmware knows which one it is.
    static func boardModel(for macModel: String, isLoaded: (String) -> Bool) -> String {
        macModel == virtualMac && boardDrivers.contains(where: isLoaded) ? "RaspberryPi5,1" : macModel
    }

    init(model: String, mailbox: Mailbox = Mailbox(), fanLink: FanLink = FanLink(), light: StatusLightLink = StatusLightLink(), wifi: WiFiLink = WiFiLink(), fanProperties: @escaping @Sendable () throws(BoardError) -> [String: Any] = Self.publishedFanProperties,
         linkProperties: @escaping @Sendable () throws(BoardError) -> [String: Any] = Self.publishedLinkProperties) {
        self.model = model
        self.fanProperties = fanProperties
        self.linkProperties = linkProperties
        self.mailbox = mailbox
        self.fanLink = fanLink
        self.light = light
        wifiLink = wifi
    }

    public func identity() throws(BoardError) -> BoardIdentity {
        try requireRaspberryPi()
        return BoardIdentity(modelIdentifier: model, usableMemory: ProcessInfo.processInfo.physicalMemory)
    }

    public func complete(_ identity: inout BoardIdentity) throws(BoardError) {
        try requireRaspberryPi()
        let board = try mailbox.board()
        identity.revision = BoardRevision(code: board.revision) ?? identity.revision
        identity.supplyCurrent = board.supplyCurrent > 0 ? board.supplyCurrent : identity.supplyCurrent
    }

    public func response(to request: FirmwareRequest) throws(BoardError) -> String {
        try requireRaspberryPi()
        do {
            return try mailbox.answer(to: request)
        } catch {
            if request == .temperature, let temperature = try? fan().temperature {
                return "temp=" + String(format: "%.1f", temperature) + "'C"
            }
            throw error
        }
    }

    public func fan() throws(BoardError) -> FanReading {
        try requireRaspberryPi()
        guard let reading = FanReading(properties: try fanProperties()) else {
            throw .driverMissing(Self.fanDriver)
        }
        return reading
    }

    public func fanControl() throws(BoardError) -> FanControlState {
        try requireRaspberryPi()
        return try fanLink.state()
    }

    public func setFanCurve(_ curve: FanCurve?) throws(BoardError) {
        try requireRaspberryPi()
        try fanLink.set(curve)
    }

    public func statusLight() throws(BoardError) -> DriverSwitch {
        try requireRaspberryPi()
        return try light.state()
    }

    public func setStatusLight(followsDisks: Bool) throws(BoardError) {
        try requireRaspberryPi()
        try light.set(followsDisks: followsDisks)
    }

    public func wifi() throws(BoardError) -> WiFiReading {
        try requireRaspberryPi()
        return try wifiLink.reading()
    }

    public func setWiFiRestart(_ isOn: Bool) throws(BoardError) {
        try requireRaspberryPi()
        try wifiLink.setAutomatic(isOn)
    }

    public func restartWiFi() throws(BoardError) -> WiFiRestartAnswer {
        try requireRaspberryPi()
        return try wifiLink.restart()
    }

    public func pcieLink() throws(BoardError) -> PCIeLink? {
        try requireRaspberryPi()
        return PCIeLink(properties: try linkProperties())
    }

    public func clockLimits() -> ClockLimits {
        guard (try? requireRaspberryPi()) != nil else {
            return ClockLimits()
        }
        // Single properties: the graphics driver publishes a great deal more.
        return ClockLimits(clocks: Self.published([ClockLimits.armKey, ClockLimits.wantedKey], by: Self.clocksDriver), graphics: Self.published([ClockLimits.graphicsKey], by: Self.graphicsDriver))
    }

    /// The mailbox's driver has these questions from 1.0.0d4 on.
    public func bootloader() throws(BoardError) -> BootloaderReading {
        try requireRaspberryPi()
        let settings = try mailbox.wholeAnswer(to: .bootloaderSettings)
        // Without the version the settings are still worth showing.
        let version = try? mailbox.wholeAnswer(to: .bootloaderVersion)
        var reading = BootloaderReading(config: settings.text, isCut: settings.isCut, isOpen: settings.isOpen, version: version?.text)
        if !reading.isWhole, !settings.isCut { reading.canBeChanged = mailbox.hasOpenAnswers() }
        return reading
    }

    /// The driver has a call for it from 1.0.0d5 on. With an older one it is what everybody gets.
    public func openBootloaderSettings() throws(BoardError) -> BootloaderReading {
        try requireRaspberryPi()
        do throws(BoardError) {
            let settings = try mailbox.openAnswer(to: .bootloaderSettings)
            return BootloaderReading(config: settings.text, isCut: settings.isCut, isOpen: settings.isOpen, version: nil)
        } catch .unsupported(nil) {
            return try bootloader()
        }
    }

    public func startRecord() -> StartRecord {
        let chosen = Self.deviceTree("/chosen")["bootloader-fields"] as? Data
        return StartRecord(properties: Self.deviceTree("/chosen/bootloader"), fields: chosen)
    }

    /// The properties of a node, or nothing if there is none.
    static func deviceTree(_ path: String) -> [String: Any] {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:\(path)")
        guard entry != IO_OBJECT_NULL else {
            return [:]
        }
        defer { IOObjectRelease(entry) }
        var properties: Unmanaged<CFMutableDictionary>?
        IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0)
        return properties?.takeRetainedValue() as? [String: Any] ?? [:]
    }

    /// These properties of a driver, as far as it is there and has them.
    private static func published(_ keys: [String], by driver: String) -> [String: Any] {
        let service = service(of: driver)
        guard service != IO_OBJECT_NULL else {
            return [:]
        }
        defer { IOObjectRelease(service) }
        return properties(keys, of: service)
    }

    /// Single ones, as some drivers publish a great deal more.
    static func properties(_ keys: [String], of service: io_service_t) -> [String: Any] {
        keys.reduce(into: [:]) { $0[$1] = IORegistryEntryCreateCFProperty(service, $1 as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
    }

    private static func publishedLinkProperties() throws(BoardError) -> [String: Any] {
        let service = service(of: pcieDriver)
        guard service != IO_OBJECT_NULL else {
            throw .driverMissing(pcieDriver)
        }
        defer { IOObjectRelease(service) }
        // Until its first look at the link the driver has no such property.
        return IORegistryEntryCreateCFProperty(service, "Link" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] ?? [:]
    }

    private static func publishedFanProperties() throws(BoardError) -> [String: Any] {
        let service = service(of: fanDriver)
        guard service != IO_OBJECT_NULL else {
            throw .driverMissing(fanDriver)
        }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        let result = IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0)
        guard result == KERN_SUCCESS, let values = properties?.takeRetainedValue() as? [String: Any] else {
            throw .failed(result)
        }
        return values
    }

    /// The driver with this class, or else with the one it had before, or IO_OBJECT_NULL. To be released.
    static func service(of driver: String, find: (String) -> io_service_t = registered) -> io_service_t {
        let service = find(driver)
        guard service == IO_OBJECT_NULL, let formerName = formerNames[driver] else {
            return service
        }
        return find(formerName)
    }

    private static func registered(_ className: String) -> io_service_t {
        IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(className))
    }

    private func requireRaspberryPi() throws(BoardError) {
        guard model.hasPrefix("RaspberryPi") else {
            throw .notRaspberryPi
        }
    }

    /// What macOS calls this start. Another one has another name.
    public static var startIdentifier: String? { systemString("kern.bootsessionuuid") }

    static func systemString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else {
            return nil
        }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}
