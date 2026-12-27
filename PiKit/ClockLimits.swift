// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/// The highest speeds that the firmware allows, as two drivers have asked for them. They come from config.txt, or are the board's own.
///
/// The standard speed of the graphics differs between boards: 960 MHz, but 1150 MHz with the chip's revision D0 and a bootloader from 2026-04-30 on. So no
/// number stands here for it.
public struct ClockLimits: Hashable, Sendable {
    /// In hertz. `nil` without the driver, or if the firmware has not told it.
    public var arm: Int?
    /// The rate that the graphics driver got when it asked for the highest. It is not measured.
    public var graphics: Int?
    /// Whether the driver asks for the highest speed. If not, the firmware lets the processor fall to 1.5 GHz about a minute after the start.
    public var isFullSpeedWanted: Bool?

    public init(arm: Int? = nil, graphics: Int? = nil, isFullSpeedWanted: Bool? = nil) {
        self.arm = arm
        self.graphics = graphics
        self.isFullSpeedWanted = isFullSpeedWanted
    }

    /// From what the drivers of the clocks and of the graphics publish. 0 is a rate that is not known.
    init(clocks: [String: Any], graphics: [String: Any]) {
        func rate(_ value: Any?) -> Int? { (value as? Int).flatMap { $0 > 0 ? $0 : nil } }
        self.init(arm: rate(clocks[Self.armKey]), graphics: rate(graphics[Self.graphicsKey]), isFullSpeedWanted: clocks[Self.wantedKey] as? Bool)
    }

    static let armKey = "ARM Largest (Hz)"
    static let wantedKey = "Full Clocks Wanted"
    static let graphicsKey = "V3DClockHz"
}
