// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One of the changes that pitayaOS Settings offers. It works on the text of the settings alone.
public enum BootloaderChange: Hashable, Sendable {
    /// The SD card, NVMe and USB, one after the other, and then from the beginning again.
    public struct Order: Hashable, Sendable {
        public let drives: [BootOrder.Step]
        var rawValue: UInt32 { drives.reversed().reduce(0xf) { $0 << 4 | ($1 == .sdCard ? 1 : $1 == .usbDrive ? 4 : 6) } }

        /// `nil` unless each of the three is there once.
        public init?(_ drives: [BootOrder.Step]) {
            guard drives.count == 3, Set(drives) == [.sdCard, .usbDrive, .nvme] else {
                return nil
            }
            self.drives = drives
        }

        private init(all drives: [BootOrder.Step]) { self.drives = drives }
        /// As raspi-config has them.
        static let sdCardFirst = Order(all: [.sdCard, .nvme, .usbDrive]), nvmeFirst = Order(all: [.nvme, .usbDrive, .sdCard])
    }

    /// As words, for the command that carries it out as root.
    public var words: [String] {
        switch self {
        case .startFrom(let order): ["order", "0x" + String(order.rawValue, radix: 16)]
        case .networkInstall(let atPowerOn): ["network-install", atPowerOn ? "1" : "0"]
        case .afterShutdown(let turnsPowerOff): ["after-shutdown", turnsPowerOff ? "1" : "0"]
        }
    }

    public init?(words: [String]) {
        guard words.count == 2 else {
            return nil
        }
        switch (words[0], words[1]) {
        case ("order", let code):
            guard let order = BootOrder(text: code), order.startsAgain, let drives = Order(order.tried), drives.rawValue == order.code else {
                return nil
            }
            self = .startFrom(drives)
        case ("network-install", "0"), ("network-install", "1"): self = .networkInstall(atPowerOn: words[1] == "1")
        case ("after-shutdown", "0"), ("after-shutdown", "1"): self = .afterShutdown(turnsPowerOff: words[1] == "1")
        default: return nil
        }
    }

    case startFrom(Order)
    case networkInstall(atPowerOn: Bool)
    case afterShutdown(turnsPowerOff: Bool)

    public enum Refusal: Error, Hashable {
        /// Not all of the settings are known.
        case incomplete
        /// The driver keeps a line back, which would be lost.
        case hiddenLine
        /// Something else than plain ASCII, such as the line ends of Windows.
        case notPlain
        /// A part that applies only to some boards or at some times.
        case conditionalPart
        /// One of the settings that count here is there twice, or is not written as in the documentation.
        case unclearLine(String)
        /// `SD_BOOT_MAX_RETRIES` or `NET_BOOT_MAX_RETRIES`: whoever set it had something in mind.
        case limitedRetries
        /// Nobody would see why the Pi does not start.
        case displayIsOff
        /// It would stay off after a power cut.
        case waitsForPowerButton
        /// The settings would have to be signed. A Pi of which it is not known is taken for one without: with it the firmware would not have started a macOS that nobody has signed.
        case secureBoot
        case startDriveUnknown
        /// The drive that the bootloader starts from would not be in the order.
        case startDriveMissing
        case alreadySo
        /// It could not be read back whole.
        case tooLong
        /// Another line keeps the change from doing what it says.
        case noEffect
    }

    /// What has to be known of the Pi besides its settings.
    public struct Circumstances: Hashable, Sendable {
        var model: BoardRevision.Model
        /// Where the bootloader loaded this system from.
        var startDrive: BootOrder.Step?
        var usesSecureBoot: Bool?

        public init(model: BoardRevision.Model, startDrive: BootOrder.Step?, usesSecureBoot: Bool?) {
            (self.model, self.startDrive, self.usesSecureBoot) = (model, startDrive, usesSecureBoot)
        }
    }

    /// An answer of the firmware has at most 227 characters, and one that is as long as that may be cut.
    static let longestText = 226

    /// The settings that this change may touch.
    var keys: Set<String> {
        switch self {
        case .startFrom: ["BOOT_ORDER"]
        case .networkInstall: ["NET_INSTALL_AT_POWER_ON", "NET_INSTALL_ENABLED"]
        case .afterShutdown: ["POWER_OFF_ON_HALT"]
        }
    }

    /// Those that decide whether a change is safe and what it does.
    private static let watched = ["BOOT_ORDER", "NET_INSTALL_AT_POWER_ON", "NET_INSTALL_ENABLED", "NET_INSTALL_KEYBOARD_WAIT", "POWER_OFF_ON_HALT", "WAKE_ON_GPIO",
                                  "WAIT_FOR_POWER_BUTTON", "DISABLE_HDMI", "SD_BOOT_MAX_RETRIES", "NET_BOOT_MAX_RETRIES"]

    /// The settings as they would be written, with one newline at the end. Every line that is not about this change stays as it is and where it is.
    /// `isFiltered`: they are only to be shown, and to be compared with what the driver says later. Lines that it hides are left alone then.
    public func applied(to settings: BootloaderSettings, on pi: Circumstances, isFiltered: Bool = false) throws(Refusal) -> String {
        try Self.check(settings, on: pi, isFiltered: isFiltered)
        // By what they mean and not by how they are written: the chip is not rewritten for nothing.
        guard !isInForce(in: settings, on: pi.model) else {
            throw .alreadySo
        }
        var lines = Self.lines(settings.text)
        for (key, value) in edits(of: settings, on: pi.model) {
            let line = "\(key)=\(value)"
            if let index = lines.firstIndex(where: { $0.hasPrefix(key + "=") }) {
                lines[index] = line
            } else {
                lines.append(line)
            }
        }
        let text = Self.text(lines), after = BootloaderSettings(text: text)
        guard text.utf8.count <= Self.longestText else {
            throw .tooLong
        }
        guard isInForce(in: after, on: pi.model) else {
            throw .noEffect
        }

        let reading = BootloaderReading(settings: after)
        guard let order = reading.order else {
            throw .unclearLine("BOOT_ORDER")
        }
        guard let drive = pi.startDrive, drive != .usbDevice, order.tried.contains(drive) else {
            throw .startDriveMissing
        }
        // What cannot be read counts as "yes".
        if self == .afterShutdown(turnsPowerOff: true), after.number(of: "WAIT_FOR_POWER_BUTTON", standard: 0) != 0 { throw .waitsForPowerButton }
        return text
    }

    /// Whether the page would say what this change is for.
    private func isInForce(in settings: BootloaderSettings, on model: BoardRevision.Model) -> Bool {
        let reading = BootloaderReading(settings: settings)
        return switch self {
        case .startFrom(let order): reading.order?.code == order.rawValue
        case .networkInstall(let atPowerOn): reading.networkInstall(on: model) == (atPowerOn ? .atPowerOn : .withShiftKey)
        case .afterShutdown(let turnsPowerOff): reading.turnsPowerOff(on: model) == turnsPowerOff
        }
    }

    private func edits(of settings: BootloaderSettings, on model: BoardRevision.Model) -> [(String, String)] {
        switch self {
        case .startFrom(let order): return [("BOOT_ORDER", "0x" + String(order.rawValue, radix: 16))]
        case .networkInstall(atPowerOn: true): return [("NET_INSTALL_AT_POWER_ON", "1")]
        case .networkInstall(atPowerOn: false):
            var edits: [(String, String)] = []
            if settings.value(of: "NET_INSTALL_AT_POWER_ON") != .missing { edits.append(("NET_INSTALL_AT_POWER_ON", "0")) }
            // It is on unless a line says no, but for a Compute Module.
            if settings.value(of: "NET_INSTALL_ENABLED") != .missing || model.isComputeModule { edits.append(("NET_INSTALL_ENABLED", "1")) }
            return edits
        case .afterShutdown(let turnsPowerOff): return [("POWER_OFF_ON_HALT", turnsPowerOff ? "1" : "0")]
        }
    }

    private static func check(_ settings: BootloaderSettings, on pi: Circumstances, isFiltered: Bool) throws(Refusal) {
        guard !settings.isCut else {
            throw .incomplete
        }
        guard settings.text.utf8.allSatisfy({ (0x20...0x7e).contains($0) || $0 == 0x0a }) else {
            throw .notPlain
        }
        guard pi.usesSecureBoot != true else {
            throw .secureBoot
        }
        guard pi.startDrive != nil else {
            throw .startDriveUnknown
        }
        var seen: Set<String> = []
        for line in lines(settings.text) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let name = trimmed.prefix { $0 != "=" }.trimmingCharacters(in: .whitespaces).uppercased()
            if name == "SIGNED_BOOT" { throw .secureBoot }
            if isFiltered, trimmed == "hidden" { continue }
            if !isFiltered, trimmed == "hidden" || trimmed == "[hidden]" || trimmed.hasSuffix("=hidden") { throw .hiddenLine }
            if trimmed.hasPrefix("#") { continue }
            if trimmed.hasPrefix("[") {
                guard line == "[all]" else {
                    throw .conditionalPart
                }
            }
            if let key = watched.first(where: { $0 == name }) {
                // Whether the bootloader takes "boot_order = 0xf41" is not documented, nor what "0x1" is to it for the others.
                let isNumber = line.wholeMatch(of: /[A-Z_]+=-?[0-9]+/) != nil || key == "BOOT_ORDER" && line.wholeMatch(of: /BOOT_ORDER=0x[0-9a-fA-F]+/) != nil
                guard isNumber, seen.insert(key).inserted else {
                    throw .unclearLine(key)
                }
            }
        }
        // They are written too, on the way back.
        guard text(lines(settings.text)).utf8.count <= longestText else {
            throw .tooLong
        }
        if seen.contains("SD_BOOT_MAX_RETRIES") || seen.contains("NET_BOOT_MAX_RETRIES") { throw .limitedRetries }
        guard settings.number(of: "DISABLE_HDMI", standard: 0) == 0 else {
            throw .displayIsOff
        }
    }

    static func text(_ lines: [String]) -> String { lines.map { $0 + "\n" }.joined() }

    /// Without the empty ones at the end, which the driver does not hand over either.
    static func lines(_ text: String) -> [String] {
        var lines = text.components(separatedBy: "\n")
        while lines.last == "" { lines.removeLast() }
        return lines
    }
}
