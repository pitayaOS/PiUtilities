// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/// Where the values come from: the drivers of a real board, or a simulated one for tests and previews.
///
/// The calls may wait for the hardware, some seconds if it is slow. Do not make them on the main thread, but for `identity()`.
public protocol BoardSource: Sendable {
    /// What macOS itself knows of the board. It does not wait.
    func identity() throws(BoardError) -> BoardIdentity

    /// Adds what only the firmware knows, the revision and the supply's current, and leaves alone what it does not know either.
    func complete(_ identity: inout BoardIdentity) throws(BoardError)

    /// The firmware's answer, word for word and without a newline at the end.
    func response(to request: FirmwareRequest) throws(BoardError) -> String

    /// The fan connector's state.
    func fan() throws(BoardError) -> FanReading

    /// Whose curve the fan follows. `unsupported` if the driver has no calls for it.
    func fanControl() throws(BoardError) -> FanControlState

    /// Sets a curve of this app's, until the app ends; `nil` ends it before. The fan is never slower than the driver's lowest curve.
    func setFanCurve(_ curve: FanCurve?) throws(BoardError)

    /// Whether the green light flashes with the disks. The driver is missing on a board whose light it does not know.
    func statusLight() throws(BoardError) -> DriverSwitch

    /// It holds until macOS restarts, also without this app. Root may do it, and the user at the screen.
    func setStatusLight(followsDisks: Bool) throws(BoardError)

    /// Whether 5 GHz may be slow after 2.4 GHz, and what the driver does about it. `unsupported` if the driver knows nothing of it.
    func wifi() throws(BoardError) -> WiFiReading

    /// As with the light, it holds until macOS restarts, and root may do it, and the user at the screen. The driver may switch it off by itself.
    func setWiFiRestart(_ isOn: Bool) throws(BoardError)

    /// Restarts the Wi-Fi chip now. The network is gone for some seconds, and macOS may choose another one.
    func restartWiFi() throws(BoardError) -> WiFiRestartAnswer

    /// The bootloader's settings at the last start. `unsupported` as long as the driver has no question for them.
    func bootloader() throws(BoardError) -> BootloaderReading
    /// The settings with nothing hidden, for root alone. **Never into a log or the message of an error**: they can hold addresses.
    func openBootloaderSettings() throws(BoardError) -> BootloaderReading

    /// What the loader handed on of the start.
    func startRecord() -> StartRecord

    /// The highest speeds, as far as their drivers are there. It does not ask the firmware.
    func clockLimits() -> ClockLimits

    /// The external PCI Express connector's state, or `nil` while its driver has not told it. With nothing connected the driver is missing.
    func pcieLink() throws(BoardError) -> PCIeLink?
}

extension BoardSource {
    /// Where nothing is hidden from anybody
    public func openBootloaderSettings() throws(BoardError) -> BootloaderReading { try bootloader() }
}
