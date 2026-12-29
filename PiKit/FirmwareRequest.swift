// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/// A clock that the firmware can measure.
public enum ClockDomain: String, CaseIterable, Sendable {
    case arm, core, h264, isp, v3d, uart, pwm, emmc, pixel, vec, hdmi, dpi
}

/// A voltage that the firmware can measure, apart from those of the power chip.
public enum VoltageRail: String, CaseIterable, Sendable {
    case core
    case memoryController = "sdram_c"
    case memoryIO = "sdram_i"
    case memoryPhysical = "sdram_p"
}

/// The questions that the firmware may be asked. All of them only read, and there is no way to send other text.
public enum FirmwareRequest: Hashable, Sendable {
    case temperature
    case throttling
    case clock(ClockDomain)
    case voltage(VoltageRail)
    case powerChannels
    case version
    case usbMaxCurrent
    /// What the bootloader had at the last start. The driver hides what it does not know to be harmless: see `BoardSource.bootloader()`.
    case bootloaderSettings
    case bootloaderVersion

    /// The firmware's own name for the request, as vcgencmd takes it.
    public var command: String {
        switch self {
        case .temperature: "measure_temp"
        case .throttling: "get_throttled"
        case .clock(let domain): "measure_clock \(domain.rawValue)"
        case .voltage(let rail): "measure_volts \(rail.rawValue)"
        case .powerChannels: "pmic_read_adc"
        case .version: "version"
        case .usbMaxCurrent: "get_config usb_max_current_enable"
        case .bootloaderSettings: "bootloader_config"
        case .bootloaderVersion: "bootloader_version"
        }
    }
}
