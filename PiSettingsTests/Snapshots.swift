// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import AppKit
import PiKit
import SwiftUI
import Testing

/// Draws the menu's panel and the window's panes into PNG files, to be looked at: `Tools/build.sh snapshots <folder>`.
/// Materials are missing in them, so the sidebar's selection is black.
struct Snapshots {
    private nonisolated static let folder = ProcessInfo.processInfo.environment["SNAPSHOTS"]

    @Test(.enabled(if: folder != nil))
    func draw() async throws {
        let state = try #require(ProcessInfo.processInfo.environment["SNAPSHOT_STATE"])
        _ = NSApplication.shared
        let folder = URL(filePath: try #require(Self.folder))
        let hasFirmware = !["withoutFirmware", "withoutDrivers", "anotherMac"].contains(state)
        let source: any BoardSource = state == "anotherMac" ? SystemBoard() : SimulatedBoard(.named(state))
        // Of its own: the states are drawn side by side, each by a process.
        let store = TestDefaults(), defaults = store.values
        defer { withExtendedLifetime(store) {} }
        let preferences = AlertPreferences(defaults: defaults)
        let monitor = BoardMonitor(board: Board(source: source), preferences: preferences) { _, _ in }
        // As the window: a picture of the menu tells the monitor when it goes, and later pictures would be without the processor's values.
        monitor.look(from: .window, at: .init(parts: .full))
        monitor.start()
        while monitor.identity != nil ? !monitor.reading.isFull || hasFirmware && (monitor.usbMaxCurrent == nil || monitor.bootloader == nil) : !monitor.hasReading { try await Task.sleep(for: .milliseconds(20)) }

        // Two and a half hours after a line of the axis: its label has only just room, and must not end in three dots.
        let time = try #require(Calendar.current.date(bySettingHour: 14, minute: 31, second: 0, of: .now))
        var entry = BoardEntry(date: time, identity: monitor.identity, reading: monitor.reading)
        if let temperature = monitor.reading.temperature {
            // Invented, to see the line with a gap in it.
            for quarter in stride(from: 44, through: 0, by: -1) where !(20...30).contains(quarter) {
                entry.history.add(temperature + 6 * sin(Double(quarter) / 5) * (quarter == 0 ? 0 : 1), at: entry.date - Double(quarter) * 900)
            }
        }
        for isWide in [false, true] {
            let size = NSSize(width: isWide ? 364 : 170, height: 170)
            let widget = BoardWidgetView(entry: entry, isWide: isWide).padding(16).frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor))
            try await save(widget, size: size, to: folder.appending(path: "\(state)-widget\(isWide ? "-wide" : "").png"))
        }
        // In a state without firmware there is no driver for the pins either.
        if hasFirmware { PinMonitor.simulate() }
        let pins = PinMonitor()
        pins.isWindowVisible = true
        while !pins.isAvailable, pins.error == nil { try await Task.sleep(for: .milliseconds(20)) }
        if pins.isAvailable {
            let view = Form { PinsPane(monitor: pins, selection: 11) }.formStyle(.grouped)
            try await save(view, size: NSSize(width: 508, height: 1000), to: folder.appending(path: "\(state)-pins-selected.png"))
        }
        let notifier = Notifier(choose: { _ in })
        // The fan as somebody has chosen it: in one state another curve, in the overheated one a curve that the fan did not turn with, and in the last an old driver.
        defaults.set(state == "normal" ? "automatic" : "cooler", forKey: "FanCurve")
        defaults.removeObject(forKey: "FanCurveStalled")
        let fan = FanController(board: Board(source: source), defaults: defaults)
        fan.beginViewing()
        while monitor.identity != nil, fan.state == nil, fan.error == nil { try await Task.sleep(for: .milliseconds(20)) }
        // The simulated fan has got its curve, and the next look would find it at another speed. That look comes sooner or later, so it is made here.
        if monitor.identity != nil {
            monitor.take(Board(source: source).reading(.full), at: 0)
        }
        monitor.pictureWaitsForRestart = state == "undervoltage"
        for showsDetails in [false, true] {
            let menu = MenuPanel(monitor: monitor, fan: fan, speed: SpeedController(), showsDetails: showsDetails, quit: {}) { _ in }.background(Color(nsColor: .windowBackgroundColor))
            try await save(menu, size: nil, to: folder.appending(path: "\(state)-menu\(showsDetails ? "-option" : "").png"))
        }
        // Chosen in one state, and refused in another.
        defaults.set(state != "normal", forKey: "StatusLightFollowsDisks")
        for key in ["StatusLightDriver", "StatusLightIsOpen"] { defaults.removeObject(forKey: key) }
        if state == "overheated" { (source as? SimulatedBoard)?.update { $0.setStatusLightError = .notPermitted } }
        let light = SwitchController(.statusLight, board: Board(source: source), defaults: defaults)
        light.update()
        // On in one state, and refused in the one where the light is.
        if ["undervoltage", "overheated"].contains(state) { defaults.set(true, forKey: "WiFiRestart") }
        if state == "undervoltage" { (source as? SimulatedBoard)?.update { $0.wifi?.automatic.count = 2 } }
        if state == "overheated" { (source as? SimulatedBoard)?.update { $0.setWiFiRestartError = .notPermitted } }
        let wifi = WiFiController(board: Board(source: source), defaults: defaults, interval: .milliseconds(5))
        wifi.update()
        while monitor.identity != nil, wifi.isLooking || wifi.automatic.isWorking { try await Task.sleep(for: .milliseconds(20)) }
        while monitor.identity != nil, light.state == nil, light.error == nil { try await Task.sleep(for: .milliseconds(20)) }
        let bootMode = BootModeController(source: SimulatedBootMode(state == "normal" ? .init(next: .set(.desktop), now: .desktop, hasKeyboard: true) : state == "overheated" ? .init(next: .set(.console), now: .desktop, hasKeyboard: true, autologin: "pi") : state == "undervoltage" ? .init(next: .mixed, now: .desktop) : state == "withoutFirmware" ? .init(next: .set(.console), now: nil, obstacle: .notSafe) : .init(next: .set(.console), now: .desktop), concerns: [.noRemoteLogin]))
        await bootMode.update()
        // Nothing in one state; another order waits for the restart in another, and in the next the bootloader did not take it.
        let bootloader = BootloaderController(editor: SimulatedBootloaderEditor(newest: "2027-01-08"), defaults: defaults, started: 100)
        if let reading = monitor.bootloader, let order = BootloaderChange.Order([.nvme, .sdCard, .usbDrive]) {
            switch state {
            case "normal": await bootloader.look(from: reading)
            default: await bootloader.change(.startFrom(order), of: reading, on: .init(model: .pi5, startDrive: .nvme, usesSecureBoot: nil))
            }
            if state == "normal" { try await save(OrderSheet(drives: [.nvme, .sdCard, .usbDrive]) { _ in }.background(Color(nsColor: .windowBackgroundColor)), size: nil, to: folder.appending(path: "normal-order.png")) }
        }
        for pane in Pane.allCases where monitor.identity != nil || pane == .overview || pane == .general {
            let view = SettingsView(monitor: monitor, fan: fan, light: light, wifi: wifi, bootMode: bootMode, bootloader: bootloader, speed: SpeedController(), pins: pins, icon: MenuBarIcon(defaults: TestDefaults().values), preferences: preferences, notifier: notifier, navigation: Navigation(pane: pane))
            try await save(view, size: NSSize(width: 740, height: pane == .overview ? 1000 : pane == .cooling ? 860 : 700), to: folder.appending(path: "\(state)-\(pane).png"))
        }
        if state == "normal", let simulated = source as? SimulatedBoard {
            func picture(_ name: String) async throws {
                let view = SettingsView(monitor: monitor, fan: fan, light: light, wifi: wifi, bootMode: bootMode, bootloader: bootloader, speed: SpeedController(), pins: pins, icon: MenuBarIcon(defaults: TestDefaults().values), preferences: preferences, notifier: notifier, navigation: Navigation(pane: .wifi))
                try await save(view, size: NSSize(width: 740, height: 860), to: folder.appending(path: "wifi-\(name).png"))
            }
            simulated.update { $0.wifi?.mayBeSlow = true }
            while !wifi.mayBeSlow { wifi.update(); try await Task.sleep(for: .milliseconds(20)) }
            try await picture("may-be-slow")
            // The driver does it by itself, and gives up, as the Mac did not come back to its network.
            wifi.automatic.choose(true)
            while wifi.automatic.state?.isOn != true { try await Task.sleep(for: .milliseconds(20)) }
            simulated.update { $0.wifi = WiFiReading(automatic: DriverSwitch(isOn: false, driver: "1", count: 3, failures: 2), band: .ghz5) }
            while wifi.automatic.isOn { wifi.update(); try await Task.sleep(for: .milliseconds(20)) }
            try await picture("gave-up")
            for (name, looks) in [("back", 3), ("not-back", nil)] as [(String, Int?)] {
                simulated.update { $0.looksUntilWiFi = looks }
                await wifi.restartNow()
                while wifi.restart == .running { try await Task.sleep(for: .milliseconds(20)) }
                try await picture(name)
            }
            // When the window before is gone, it forgets its result.
            while wifi.restart != nil { try await Task.sleep(for: .milliseconds(20)) }
            try await picture("no-network")
            simulated.update { ($0.wifiRestartAnswer, $0.wifi!.band) = (.tooSoon, .ghz5) }
            // The window before forgets its result only when it is gone.
            try await Task.sleep(for: .milliseconds(300))
            await wifi.restartNow()
            try await picture("too-soon")
        }
        if state == "normal", let simulated = source as? SimulatedBoard {
            simulated.update { $0.fanControl?.lowest = SimulatedBoard.State.driversLowest }
            fan.choose(.quieter)
            while fan.state?.set == nil { try await Task.sleep(for: .milliseconds(20)) }
            let quieter = SettingsView(monitor: monitor, fan: fan, light: light, wifi: wifi, bootMode: bootMode, bootloader: bootloader, speed: SpeedController(), pins: pins, icon: MenuBarIcon(defaults: TestDefaults().values), preferences: preferences, notifier: notifier, navigation: Navigation(pane: .cooling))
            try await save(quieter, size: NSSize(width: 740, height: 860), to: folder.appending(path: "normal-cooling-quieter.png"))
            simulated.update { $0.fanControlError = .notPermitted }
            fan.choose(.fullSpeed)
            while fan.error == nil { try await Task.sleep(for: .milliseconds(20)) }
            let view = SettingsView(monitor: monitor, fan: fan, light: light, wifi: wifi, bootMode: bootMode, bootloader: bootloader, speed: SpeedController(), pins: pins, icon: MenuBarIcon(defaults: TestDefaults().values), preferences: preferences, notifier: notifier, navigation: Navigation(pane: .cooling))
            try await save(view, size: NSSize(width: 740, height: 860), to: folder.appending(path: "normal-cooling-refused.png"))
        }
        if state == "normal", let simulated = source as? SimulatedBoard {
            for (name, speed) in SpeedStates.all(on: simulated) {
                let running = speed.plan?.running ?? 2400
                simulated.update { ($0.clocks[.arm], $0.clockLimits.arm) = (running * 1_000_000, running * 1_000_000) }
                monitor.take(Board(source: simulated).reading(.full), at: 0)
                let view = SettingsView(monitor: monitor, fan: fan, light: light, wifi: wifi, bootMode: bootMode, bootloader: bootloader, speed: speed, pins: pins, icon: MenuBarIcon(defaults: TestDefaults().values), preferences: preferences, notifier: notifier, navigation: Navigation(pane: .speed))
                try await save(view, size: NSSize(width: 740, height: 960), to: folder.appending(path: "speed-\(name).png"))
                if name == "trying" {
                    let menu = MenuPanel(monitor: monitor, fan: fan, speed: speed, quit: {}) { _ in }.background(Color(nsColor: .windowBackgroundColor))
                    try await save(menu, size: nil, to: folder.appending(path: "speed-menu.png"))
                }
            }
            try await save(WayBackSheet().background(Color(nsColor: .windowBackgroundColor)), size: nil, to: folder.appending(path: "speed-way-back.png"))
            for (name, question) in [("try", SpeedController.Question.trial(2600)), ("keep", .keep(2600))] {
                // SwiftUI shows its alerts as these.
                let alert = NSAlert()
                alert.messageText = Wording.title(question)
                alert.informativeText = Wording.text(question, plan: SpeedPlan(), supply: 3000)
                let button = alert.addButton(withTitle: Wording.button(question))
                (button.hasDestructiveAction, button.keyEquivalent) = (true, "")
                alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
                alert.layout()
                let content = try #require(alert.window.contentView)
                alert.window.appearance = NSAppearance(named: .aqua)
                let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                content.cacheDisplay(in: content.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "speed-alert-\(name).png"))
            }
        }
        monitor.look(from: .window, at: nil)
    }

    private func save(_ view: some View, size: NSSize?, to url: URL) async throws {
        let host = NSHostingController(rootView: view)
        // Without a title bar: macOS moves a window that has one back onto the screen.
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["SNAPSHOT_DARK"] == nil ? .aqua : .darkAqua)
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.setContentSize(size ?? host.view.fittingSize)
        window.orderBack(nil)
        try #require(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        try await Task.sleep(for: .milliseconds(400))
        let content = try #require(window.contentView)
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
        window.orderOut(nil)
    }
}
