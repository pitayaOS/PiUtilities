// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit
import SwiftUI

/// The board's state in a few words and an icon.
struct BoardStatus: Equatable {
    var title: String
    var symbol: String
    var isAlert = false
    /// Everything has been asked, and all is well.
    var isNormal = false
    /// The menu bar shows the logo, and not `symbol`: nothing needs somebody's attention.
    var showsLogo = true

    /// `isComplete`: whether the firmware has been asked about supply and speed. Without its answer nobody knows that all is well.
    init(isRaspberryPi: Bool, alerts: Set<BoardAlert>, isComplete: Bool, fanFault: FanReading.Fault? = nil, isReading: Bool = false) {
        if !isRaspberryPi {
            title = String(localized: "Not a Raspberry Pi")
            symbol = "cpu"
            showsLogo = false
        } else if let alert = BoardAlert.allCases.first(where: alerts.contains) {       // the reason before the consequence
            title = alert.title
            symbol = alert.symbol
            isAlert = true
            showsLogo = false
        } else if isReading {
            title = String(localized: "Reading…")
            symbol = "cpu"
        } else if let fanFault {
            // No alert in the menu bar: a board without a fan says the same.
            title = fanFault == .noRotation ? String(localized: "Fan Not Spinning") : String(localized: "Check the Fan")
            symbol = "cpu"
        } else {
            isNormal = isComplete
            title = isComplete ? String(localized: "Normal") : String(localized: "No Known Problems")
            symbol = "cpu"
        }
    }
}

extension BoardAlert {
    var title: String {
        switch self {
        case .undervoltage: String(localized: "Low Voltage")
        case .heat: String(localized: "High Temperature")
        case .throttling: String(localized: "Processor Slowed Down")
        }
    }

    var symbol: String {
        switch self {
        case .undervoltage: "bolt.trianglebadge.exclamationmark.fill"
        case .heat: "thermometer.high"
        case .throttling: "tortoise.fill"
        }
    }

    var color: Color {
        switch self {
        case .undervoltage, .throttling: .orange
        case .heat: .red
        }
    }

    /// What it means and what helps.
    var advice: String {
        switch self {
        case .undervoltage: String(localized: "The power supply isn't delivering enough voltage. Use one made for Raspberry Pi 5 (5 V, 5 A), with a short cable.")
        case .heat: String(localized: "The processor slows down to protect itself. Make sure that the fan is spinning and that air can flow.")
        case .throttling: String(localized: "The processor is running slower than usual, because of heat or low voltage.")
        }
    }

    var notificationTitle: String {
        switch self {
        case .undervoltage: String(localized: "Your Raspberry Pi has low voltage")
        case .heat: String(localized: "Your Raspberry Pi is hot")
        case .throttling: String(localized: "Your Raspberry Pi has slowed down")
        }
    }

    func notificationText(_ reading: BoardReading) -> String {
        if self == .heat, let temperature = reading.temperature {
            return String(localized: "The processor is at \(Wording.temperature(temperature)). \(advice)")
        }
        return advice
    }
}

extension BoardReading {
    /// With what the last reading had of these parts, if this one has not asked for them: the values would vanish and come back otherwise.
    func keeping(_ parts: Board.Parts, of last: BoardReading) -> BoardReading {
        let kept = parts.subtracting(asked).intersection(last.asked)
        guard !kept.isEmpty else {
            return self
        }
        var reading = self
        if kept.contains(.processor) {
            (reading.clocks, reading.clockLimits, reading.coreVoltage, reading.pcieLink) = (last.clocks, last.clockLimits, last.coreVoltage, last.pcieLink)
        }
        if kept.contains(.power) {
            reading.powerChannels = last.powerChannels
        }
        reading.asked.formUnion(kept)
        reading.firmwareError = firmwareError ?? last.firmwareError
        return reading
    }
}

/// Values as text.
enum Wording {
    /// Below "Quit pitayaOS Settings" in the menu bar: what ends with it.
    static func quitting(stopsFan: Bool) -> String {
        stopsFan ? String(localized: "Stops notifications and fan control") : String(localized: "Stops notifications")
    }

    /// Below the switch for the icon.
    static func quitting(isIconShown: Bool) -> String {
        isIconShown ? String(localized: "When you quit pitayaOS Settings with ⌘Q, the icon stays and notifications keep coming. To stop both, click the icon and choose Quit pitayaOS Settings.")
            : String(localized: "Notifications come until you quit pitayaOS Settings.")
    }

    /// For the About panel. "Raspberry Pi" names the board, never this app: https://www.raspberrypi.com/trademark-rules/
    static let trademark = String(localized: "For Raspberry Pi 5. Not affiliated with or endorsed by Raspberry Pi Ltd.\n\nRaspberry Pi is a trademark of Raspberry Pi Ltd.")

    static let notAvailable = String(localized: "Not Available")

    static func temperature(_ celsius: Double?) -> String {
        guard let celsius else {
            return notAvailable
        }
        return Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    static func step(_ step: BootOrder.Step) -> String {
        switch step {
        case .sdCard: String(localized: "SD card")
        case .network: String(localized: "network")
        case .usbDevice: String(localized: "another computer over USB")
        case .usbDrive: String(localized: "USB drive")
        case .nvme: String(localized: "NVMe drive")
        case .http: String(localized: "web server")
        case .stop: String(localized: "stop")
        case .restart: String(localized: "start over")
        case .unknown(let digit): String(localized: "unknown (\(digit))")
        }
    }

    /// Such as "SD card, then NVMe drive, then USB drive".
    static func order(_ bootloader: BootloaderReading) -> String {
        guard let order = bootloader.order else {
            return unclear
        }
        guard let first = order.tried.first else {
            return String(localized: "Nothing")
        }
        let start = step(first)
        let text = order.tried.dropFirst().reduce(start.prefix(1).uppercased() + start.dropFirst()) { String(localized: "\($0), then \(step($1))") }
        return bootloader.isOrderStandard ? String(localized: "\(text) (default)") : text
    }

    /// Hidden, cut off, or only for some cases. All settings, which can be shown, say more.
    static let unclear = String(localized: "Can't Be Determined")

    static func networkInstall(_ setting: BootloaderReading.NetworkInstall?) -> String {
        switch setting {
        case .atPowerOn: String(localized: "Offered When Power Comes On")
        case .withShiftKey: String(localized: "Only with the Shift Key")
        case .withoutSystem: String(localized: "Only If No System Is Found")
        case .off: String(localized: "Off")
        case nil: unclear
        }
    }

    static func afterShutdown(_ turnsPowerOff: Bool?) -> String {
        switch turnsPowerOff {
        case true?: String(localized: "Set to Turn Power Off")
        case false?: String(localized: "Set to Keep Power On")
        case nil: unclear
        }
    }

    static func warning(_ warning: BootloaderReading.Warning) -> String {
        switch warning {
        case .startDriveIsMissing(let drive): String(localized: "The \(step(drive)), which your Raspberry Pi started from, isn't in the list for the next start.")
        case .mayNotStartOver: String(localized: "If your Raspberry Pi can't start from any of these, it might not try them again.")
        case .triesForEver(.usbDevice): String(localized: "Your Raspberry Pi waits for another computer without end, so it doesn't get to what comes after it.")
        case .triesForEver(let drive): String(localized: "Your Raspberry Pi never stops trying the \(step(drive)), so it doesn't get to what comes after it.")
        case .staysOffAfterPowerCut: String(localized: "After a power failure, your Raspberry Pi stays off until you press its power button.")
        case .canHang: String(localized: "This version of the bootloader can hang when it starts from an NVMe or USB drive. Raspberry Pi has a newer one.")
        }
    }

    static func pcieSpeed(_ link: PCIeLink) -> String {
        guard let speed = link.gigatransfers else {
            return String(localized: "Generation \(link.generation)")
        }
        return String(localized: "Generation \(link.generation) (\(speed.formatted()) GT/s)")
    }

    static func voltage(_ volts: Double?, digits: Int = 2) -> String {
        guard let volts else {
            return notAvailable
        }
        return Measurement(value: volts, unit: UnitElectricPotentialDifference.volts)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(digits))))
    }

    static func frequency(_ hertz: Int?) -> String {
        guard let hertz else {
            return notAvailable
        }
        guard hertz > 0 else {
            return String(localized: "Off")
        }
        let isGigahertz = hertz >= 1_000_000_000
        return Measurement(value: Double(hertz) / (isGigahertz ? 1e9 : 1e6), unit: isGigahertz ? UnitFrequency.gigahertz : .megahertz)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(isGigahertz ? 1 : 0))))
    }

    /// Always in megahertz, as people know the speed of the graphics.
    static func graphics(_ hertz: Int?) -> String {
        guard let hertz else {
            return notAvailable
        }
        return hertz == 0 ? String(localized: "Off") : Measurement(value: Double(hertz) / 1e6, unit: UnitFrequency.megahertz)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    static func fan(_ fan: FanReading?) -> String {
        guard let fan else {
            return notAvailable
        }
        switch fan.fault {
        case .noRotation: return String(localized: "Not Spinning")
        case .implausibleRotation: return String(localized: "Speed Unknown")
        // The last digit changes with every reading and tells nobody anything.
        default: return String(localized: "\((fan.rpm + 5) / 10 * 10) rpm")
        }
    }

    static func percent(_ share: Double) -> String {
        share.formatted(.percent.precision(.fractionLength(0)))
    }

    static func fanProblem(_ error: BoardError) -> String {
        if case .driverMissing(let driver) = error { return String(localized: "The fan isn't available, because the driver \(driver) is missing.") }
        return String(localized: "The fan couldn't be read.")
    }

    static func fanFault(_ fault: FanReading.Fault) -> String {
        switch fault {
        case .noRotation: String(localized: "The fan isn't spinning, or no fan is connected.")
        case .implausibleRotation: String(localized: "The fan's speed can't be measured, so the fan runs at full speed.")
        case .noTemperature, .implausibleTemperature: String(localized: "The temperature can't be measured, so the fan runs at full speed.")
        case .other(let text): String(localized: "The fan has a problem: \(text)")
        }
    }

    static func supply(_ milliamperes: Int?) -> String {
        guard let milliamperes else {
            return notAvailable
        }
        return Measurement(value: Double(milliamperes) / 1000, unit: UnitElectricCurrent.amperes)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }

    /// What the firmware has noted since the Pi started, but for the alerts that last: those are shown anyway.
    static func history(_ throttling: ThrottlingState?, without active: Set<BoardAlert> = []) -> [String] {
        guard let throttling else {
            return []
        }
        var lines: [String] = []
        if throttling.hadUndervoltage, !active.contains(.undervoltage) {
            lines.append(String(localized: "Low Voltage"))
        }
        if throttling.wasSlowed, !active.contains(.throttling) {
            lines.append(String(localized: "Processor Slowed Down"))
        }
        return lines
    }

    static func problem(_ error: BoardError) -> String {
        switch error {
        case .notRaspberryPi: String(localized: "This Mac isn't a Raspberry Pi.")
        case .driverMissing(let driver): String(localized: "Some values aren't available, because the driver \(driver) is missing.")
        case .timeout: String(localized: "Some values aren't available right now.")
        case .unsupported: String(localized: "Some values aren't available on this Raspberry Pi.")
        case .notPermitted: String(localized: "pitayaOS Settings isn't allowed to read some values.")
        case .failed: String(localized: "Some values couldn't be read.")
        }
    }

    // "May be": the driver knows that the conditions were met. Nobody measures a speed, and a slow network can have other reasons.
    static var wifiHintTitle: String { String(localized: "5 GHz Wi-Fi may be slow") }
    static var wifiHint: String {
        unbroken(String(localized: "Your Mac was on a 2.4 GHz network with Bluetooth on. After that, a fault in the Wi-Fi chip's own software can make downloads on 5 GHz slow. Restarting Wi-Fi fixes it."))
    }
    /// With the two buttons "Restart Wi-Fi" and "Don't Show Again".
    static var wifiHintNotification: String {
        String(localized: "A fault in the Wi-Fi chip can slow it down after a stay on 2.4 GHz. Restarting Wi-Fi fixes that, and interrupts calls and downloads for some seconds.")
    }
    static var wifiRestartQuestion: String {
        String(localized: "Wi-Fi drops for about 10 seconds, sometimes longer. Calls and downloads are interrupted. Your Mac usually returns to the same network, but may join another one that it knows.")
    }
    static var wifiAutomatic: String {
        unbroken(String(localized: "A workaround for a fault in the Wi-Fi chip: after a stay on 2.4 GHz with Bluetooth on, 5 GHz can be slow. With this on, Wi-Fi restarts when you're back on 5 GHz. It drops for about 10 seconds, sometimes longer, which interrupts calls. Your Mac usually returns to the same network, but may join another one that it knows. Wi-Fi doesn't restart while sound plays over Bluetooth or a large download runs."))
    }
    /// "Wi-Fi" is not to be cut at the end of a line.
    private static func unbroken(_ text: String) -> String { text.replacing("Wi-Fi", with: "Wi\u{2011}Fi") }

    static func band(_ band: WiFiReading.Band) -> String {
        switch band {
        case .none: String(localized: "Not Connected")
        case .ghz2: String(localized: "2.4 GHz")
        case .ghz5: String(localized: "5 GHz")
        }
    }

    /// Below the switches for the alerts, some of which are dimmed.
    static func dimmedAlerts(_ error: BoardError) -> String {
        if case .driverMissing(let driver) = error { return String(localized: "Dimmed notifications aren't available, because the driver \(driver) is missing.") }
        return problem(error)
    }

    /// For whoever looks into it: the help text of the lines above.
    static func details(_ error: BoardError) -> String {
        switch error {
        case .notRaspberryPi: ""
        case .driverMissing(let name): String(localized: "Missing driver: \(name)")
        case .timeout: String(localized: "The firmware didn't answer in time.")
        case .unsupported: String(localized: "The firmware doesn't know every request.")
        case .notPermitted: String(localized: "The driver only answers the user who is logged in at the screen.")
        case .failed(let code): String(localized: "The driver reported error 0x\(String(UInt32(bitPattern: code), radix: 16)).")
        }
    }
}
