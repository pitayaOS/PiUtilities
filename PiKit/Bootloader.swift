// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The drives and other ways to start that the bootloader tries, one after the other.
/// https://www.raspberrypi.com/documentation/computers/raspberry-pi.html#BOOT_ORDER
public struct BootOrder: Hashable, Sendable {
    public enum Step: Hashable, Sendable {
        case sdCard, network, usbDevice, usbDrive, nvme, http
        /// Nothing is tried any more until the power is off.
        case stop
        /// From the beginning again.
        case restart
        case unknown(Int)

        init(digit: UInt32) {
            self = switch digit {
            case 1: .sdCard
            case 2: .network
            case 3: .usbDevice
            case 4: .usbDrive
            case 6: .nvme
            case 7: .http
            case 0xe: .stop
            case 0xf: .restart
            default: .unknown(Int(digit))       // 0 is outdated, and 5 does not exist on a Pi 5
            }
        }
    }

    public let code: UInt32

    public init(code: UInt32) {
        self.code = code
    }

    /// Such as `0xf461`. It has at most eight digits.
    init?(text: String) {
        let isHexadecimal = text.lowercased().hasPrefix("0x")
        guard let code = UInt32(isHexadecimal ? String(text.dropFirst(2)) : text, radix: isHexadecimal ? 16 : 10) else {
            return nil
        }
        self.code = code
    }

    /// What applies without the setting: SD card and USB drive, but no NVMe.
    public static let standard = BootOrder(code: 0xf41)

    /// From the last digit to the first.
    public var steps: [Step] {
        var steps: [Step] = [], rest = code
        repeat {
            steps.append(Step(digit: rest & 0xf))
            rest >>= 4
        } while rest != 0
        return steps
    }

    /// What is tried before it stops or begins again.
    public var tried: [Step] { Array(steps.prefix { $0 != .stop && $0 != .restart }) }
    public var startsAgain: Bool { steps.first { $0 == .stop || $0 == .restart } == .restart }
}

/// The settings that the bootloader had at the last start. They only show; there is no way to change them.
public struct BootloaderSettings: Hashable, Sendable {
    /// As they are, but for what the driver keeps back.
    public let text: String
    /// Not all of it was handed over. Then nothing can be said of a setting that is missing.
    public let isCut: Bool

    public init(text: String, isCut: Bool = false) {
        self.text = text
        self.isCut = isCut
    }

    public enum Value: Hashable, Sendable {
        case missing
        case text(String)
        /// It has one, and the driver does not say which.
        case hidden
        /// It is in a part that applies only to some boards or at some times, or may be in the part that is missing.
        case unclear
    }

    public func value(of key: String) -> Value {
        var value = Value.missing
        var section = Section.all
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("[") {
                section = Section(line)
                if section == .configTxt {
                    break               // from here on it is for config.txt
                }
            } else if line == "hidden" {
                // A whole line that the driver keeps back: perhaps this setting, written in an unusual way. One that comes after it counts.
                if section == .all || section == .sometimes { value = .unclear }
            } else if let equals = line.firstIndex(of: "="), line[..<equals].trimmingCharacters(in: .whitespaces) == key {
                switch section {
                case .all:
                    let text = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                    value = text == "hidden" ? .hidden : .text(text)
                case .sometimes: return .unclear
                case .never, .configTxt: break
                }
            }
        }
        return isCut ? .unclear : value         // a later line could say something else
    }

    private enum Section {
        case all, never, sometimes, configTxt

        init(_ line: String) {
            self = switch line.lowercased() {
            case "[all]": .all
            case "[none]": .never
            case "[config.txt]": .configTxt
            default: .sometimes
            }
        }
    }

    /// `nil` if it is not clear, or no number.
    func number(of key: String, standard: Int?) -> Int? {
        switch value(of: key) {
        case .missing: standard
        case .text(let text): Self.number(text)
        case .hidden, .unclear: nil
        }
    }

    /// Also `0x1`, and `0xffffffff` for -1, as the numbers have 32 bits.
    private static func number(_ text: String) -> Int? {
        text.lowercased().hasPrefix("0x") ? UInt32(text.dropFirst(2), radix: 16).map { Int(Int32(bitPattern: $0)) } : Int(text)
    }
}

/// What the page about starting shows.
public struct BootloaderReading: Hashable, Sendable {
    public var settings: BootloaderSettings
    /// Such as "2026-12-02".
    public var date: String?
    /// The firmware's words about its version.
    public var version: String?
    /// Whether these are all of the settings, with nothing hidden. Only then they may be the base for a change: they are written as a whole.
    public var isWhole = false
    /// Whether root could change them: something may be hidden here that root can read.
    public var canBeChanged = false

    public init(settings: BootloaderSettings, date: String? = nil) {
        self.settings = settings
        self.date = date
    }

    /// With the answers to `bootloader_config` and `bootloader_version`.
    public init(config: String, isCut: Bool, isOpen: Bool = false, version: String?) {
        self.init(settings: BootloaderSettings(text: config, isCut: isCut))
        self.version = version
        isWhole = isOpen && !isCut
        canBeChanged = isWhole
        if let day = version?.split(whereSeparator: \.isWhitespace).first, day.wholeMatch(of: /\d{4}\/\d{2}\/\d{2}/) != nil {
            date = String(day.replacing("/", with: "-"))
        }
    }

    /// `nil` if it is not clear.
    public var order: BootOrder? {
        switch settings.value(of: "BOOT_ORDER") {
        case .missing: .standard
        case .text(let text): BootOrder(text: text)
        case .hidden, .unclear: nil
        }
    }
    public var isOrderStandard: Bool { settings.value(of: "BOOT_ORDER") == .missing }

    public enum NetworkInstall: Sendable {
        /// When power comes on, but not at a restart.
        case atPowerOn
        case withShiftKey
        /// It does not look for the key, and offers it if no drive has a system.
        case withoutSystem
        case off
    }

    public func networkInstall(on model: BoardRevision.Model?) -> NetworkInstall? {
        guard let hidesDisplay = settings.number(of: "DISABLE_HDMI", standard: 0), let atPowerOn = settings.number(of: "NET_INSTALL_AT_POWER_ON", standard: 0),
              let isEnabled = settings.number(of: "NET_INSTALL_ENABLED", standard: model.map { $0.isComputeModule ? 0 : 1 } ?? -1) else {
            return nil
        }
        if hidesDisplay != 0 { return .off }
        if atPowerOn == 1 { return .atPowerOn }
        guard isEnabled >= 0, let wait = settings.number(of: "NET_INSTALL_KEYBOARD_WAIT", standard: 900) else {
            return nil
        }
        if isEnabled == 0 { return .off }
        if wait != 0 { return .withShiftKey }
        return order.map { $0.tried.contains(.usbDrive) ? .withoutSystem : .off }
    }

    /// Whether the bootloader is set to turn the power off after a halt. It is not known whether a shutdown of macOS is one for it.
    public func turnsPowerOff(on model: BoardRevision.Model?) -> Bool? {
        guard let turnsOff = powerOffOnHalt(on: model),
              let wakes = settings.number(of: "WAKE_ON_GPIO", standard: 0) else {
            return nil
        }
        // Raspberry Pi's documentation says both that this one prevents it and that a Pi 5 does not look at it.
        return turnsOff == 0 ? false : wakes == 0 ? true : nil
    }

    private func powerOffOnHalt(on model: BoardRevision.Model?) -> Int? {
        settings.number(of: "POWER_OFF_ON_HALT", standard: model.map { $0 == .pi5 ? 0 : 1 })
    }

    /// The first one that is tried without end: another computer always, the SD card and the network if they are set to it.
    private func endless(in order: BootOrder) -> BootOrder.Step? {
        order.tried.first { step in
            switch step {
            case .usbDevice: true
            case .sdCard: settings.number(of: "SD_BOOT_MAX_RETRIES", standard: 0).map { $0 < 0 } ?? false
            case .network: settings.number(of: "NET_BOOT_MAX_RETRIES", standard: 0).map { $0 < 0 } ?? false
            default: false
            }
        }
    }

    public enum Warning: Hashable, Sendable {
        /// The drive that this start came from would not be found the next time.
        case startDriveIsMissing(BootOrder.Step)
        /// The order does not say that it begins again. What the bootloader does then is not documented.
        case mayNotStartOver
        /// It never comes to what is next in the order.
        case triesForEver(BootOrder.Step)
        case staysOffAfterPowerCut
        /// This version can hang while it starts from NVMe or USB.
        case canHang
    }

    /// `startDrive`: where the bootloader loaded this system from, if that is known.
    public func warnings(on model: BoardRevision.Model?, startDrive: BootOrder.Step?) -> [Warning] {
        var warnings: [Warning] = []
        if let order {
            // A start from another computer is mostly chosen by a jumper, and not by the order.
            if let startDrive, startDrive != .usbDevice, !order.tried.contains(startDrive) { warnings.append(.startDriveIsMissing(startDrive)) }
            if let endless = endless(in: order) {
                if order.tried.last != endless { warnings.append(.triesForEver(endless)) }
            } else if !order.startsAgain {
                warnings.append(.mayNotStartOver)
            }
            if date == "2026-11-29", order.tried.contains(.nvme) || order.tried.contains(.usbDrive) { warnings.append(.canHang) }
        }
        if powerOffOnHalt(on: model) == 1, settings.number(of: "WAIT_FOR_POWER_BUTTON", standard: 0) == 1 { warnings.append(.staysOffAfterPowerCut) }
        return warnings
    }
}

extension StartRecord {
    /// A property of the device tree with one number, such as `/chosen` and `rpi-min-boot-ver`. `nil` without it.
    public static func number(_ property: String, at path: String) -> UInt32? {
        (SystemBoard.deviceTree(path)[property] as? Data).flatMap { $0.count == 4 ? $0.reduce(0) { $0 << 8 | UInt32($1) } : nil }
    }
}

extension BoardRevision.Model {
    var isComputeModule: Bool { self == .computeModule5 || self == .computeModule5Lite }
}

/// What the loader hands on of how the bootloader came to it, in the device tree's node `/chosen/bootloader`, in the firmware's own form.
public struct StartRecord: Hashable, Sendable {
    public var drive: BootOrder.Step?
    /// Whether anything speaks for it. `false` only if both witnesses, the version and what the firmware reports, say no, and `nil` if one of them cannot be asked.
    public var usesSecureBoot: Bool?

    public init(drive: BootOrder.Step?, usesSecureBoot: Bool? = nil) {
        self.drive = drive
        self.usesSecureBoot = usesSecureBoot
    }

    /// The first bootloader that says from which signed image it started: that of 2025-01-22.
    private static let namesImageSince: UInt32 = 1_737_505_011

    /// - Parameters:
    ///   - properties: what the loader has copied from the firmware. Numbers have four bytes, the highest first, as in every device tree.
    ///   - fields: `bootloader-fields`, the names that the loader has looked for. One that is not in the properties was not in the firmware's either.
    init(properties: [String: Any], fields: Data?) {
        func number(_ name: String) -> UInt32? {
            (properties[name] as? Data).flatMap { $0.count == 4 ? $0.reduce(0) { $0 << 8 | UInt32($1) } : nil }
        }
        let names = Set(String(decoding: fields?.prefix { $0 != 0 } ?? Data(), as: UTF8.self).split(separator: ",").map(String.init))
        // "If Secure Boot is enabled, this bit-field will be non-zero", says the documentation. A Pi without it has no such property.
        let isSigned = properties["signed"] == nil ? names.contains("signed") ? false : nil : number("signed").map { $0 != 0 }
        if isSigned == true || properties["boot_img_sha256"] != nil {
            usesSecureBoot = true
        } else if isSigned == false, names.contains("boot_img_sha256"), let time = number("build-timestamp"), time >= Self.namesImageSince {
            usesSecureBoot = false
        }
        if let mode = number("boot-mode") {
            let step = BootOrder.Step(digit: mode)
            switch step {
            case .unknown, .stop, .restart: break
            default: drive = step
            }
        }
    }
}
