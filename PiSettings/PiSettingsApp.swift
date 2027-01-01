// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import AppKit
import PiKit
import SwiftUI
import WidgetKit

@main
struct PiSettingsApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra(isInserted: Binding(get: { delegate.icon.isShown }, set: { delegate.icon.isShown = $0 })) {
            MenuPanel(monitor: delegate.monitor, fan: delegate.fan, speed: delegate.speed, quit: delegate.quitFromIcon, openSettings: { delegate.openSettings($0) })
        } label: {
            let status = delegate.monitor.status
            (status.showsLogo ? Image("MenuBarLogo") : Image(systemName: status.symbol))
                .accessibilityLabel(Text("pitayaOS Settings: \(status.title)"))
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About pitayaOS Settings") { delegate.showAbout() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { delegate.openSettings() }
                    .keyboardShortcut(",")
            }
            // In the View menu, as in System Settings.
            CommandGroup(before: .toolbar) {
                Button("Back") { delegate.navigation.goBack() }
                    .keyboardShortcut("[").disabled(!delegate.navigation.canGoBack)
                Button("Forward") { delegate.navigation.goForward() }
                    .keyboardShortcut("]").disabled(!delegate.navigation.canGoForward)
                Divider()
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let preferences = AlertPreferences()
    let icon = MenuBarIcon()
    private(set) lazy var notifier = Notifier(choose: { [weak self] choice in self?.wifi.follow(choice) { self?.openSettings($0) } })
    private let board = Board(source: AppDelegate.source)
    private(set) lazy var fan = FanController(board: board)
    private(set) lazy var light = SwitchController(.statusLight, board: board)
    private(set) lazy var wifi = WiFiController(board: board)
    private(set) lazy var monitor = BoardMonitor(board: board, preferences: preferences, deliver: { [weak self] in
        self?.notifier.deliver($0, reading: $1)
    })
    private(set) lazy var bootMode = BootModeController(source: AppDelegate.bootModeSource)
    private(set) lazy var bootloader = BootloaderController(editor: AppDelegate.bootloaderEditor)
    private(set) lazy var speed = AppDelegate.speed(on: board)
    let pins = PinMonitor()
    let navigation = Navigation()
    private var window: NSWindow?
    private let sharedThrottling = SharedThrottling()
    private var hasSharedThrottling = false
    private var isQuittingFromIcon = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        monitor.alertsDidChange = { WidgetCenter.shared.reloadAllTimelines() }
        monitor.start()
        if let identity = monitor.identity {
            if !identity.isSimulated { monitor.pictureWaitsForRestart = ModelPicture.waitsForRestart(start: SystemBoard.startIdentifier, type: ModelPicture.type(for: SystemBoard.macModel)) }
            monitor.didRead = { [weak self] reading in
                self?.fan.update()
                self?.light.update()
                self?.wifi.update()
                if !identity.isSimulated { self?.shareWithWidget(reading) }
            }
            notifier.isActive = { [weak self] in self?.monitor.activeAlerts.contains($0) ?? false }
            wifi.tell(through: notifier)
            notifier.start()
        }
        // As a login item it starts quietly; opened by hand it shows its window.
        if MenuBarIcon.isLogin(NSAppleEventManager.shared().currentAppleEvent) {
            NSApp.setActivationPolicy(.accessory)
        } else {
            openSettings()
        }
    }

    /// The widget cannot ask the firmware itself. It reads this when macOS lets it, which the first value does not wait for.
    private func shareWithWidget(_ reading: BoardReading) {
        guard let throttling = reading.throttling, let sharedThrottling else {
            return
        }
        sharedThrottling.publish(throttling)
        if !hasSharedThrottling {
            hasSharedThrottling = true
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openSettings()
        return false
    }

    /// While the window is open, the app is in the Dock and has a menu bar like any other. It starts like that too, and not with LSUIElement: macOS does not make such an app active
    /// when somebody opens it, and the window would come up behind the others.
    func openSettings(_ pane: Pane? = nil) {
        if let pane {
            navigation.show(pane)
        }
        if window == nil {
            let window = SettingsWindow(monitor: monitor, fan: fan, light: light, wifi: wifi, bootMode: bootMode, bootloader: bootloader, speed: speed, pins: pins, icon: icon, preferences: preferences, notifier: notifier, navigation: navigation)
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("Settings")
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // macOS does not promise to make the app active. Without that its window would open behind the app in front.
        window?.orderFrontRegardless()
    }

    func quitFromIcon() {
        isQuittingFromIcon = true
        NSApp.terminate(nil)
        isQuittingFromIcon = false              // somebody has called it off
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let request = isQuittingFromIcon ? .icon : QuitRequest(event: NSAppleEventManager.shared().currentAppleEvent)
        guard request.closesOnlyWindow(isIconShown: icon.isShown) else {
            return .terminateNow
        }
        // Also "About pitayaOS Settings". What belongs to the icon lies above the normal windows.
        for window in NSApp.windows where window.isVisible && window.level == .normal && window.styleMask.contains(.titled) {
            window.close()
        }
        NSApp.setActivationPolicy(.accessory)
        return .terminateCancel
    }

    func showAbout() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let credits = NSAttributedString(string: Wording.trademark, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
        ])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }

    private static func speed(on board: Board) -> SpeedController {
        #if DEBUG
        // -SimulateSpeed YES: with the choice of a higher speed, which no real board has yet.
        if let simulated = board.source as? SimulatedBoard, UserDefaults.standard.bool(forKey: "SimulateSpeed") { return SpeedController(simulating: SpeedPlan(), on: simulated) }
        #endif
        return SpeedController()
    }

    private static var bootModeSource: any BootModeSource {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "SimulateBoard") != nil { return SimulatedBootMode() }
        #endif
        return SystemBootMode(access: .password(prompt: String(localized: "pitayaOS Settings wants to change how macOS starts.")))
    }

    private static var bootloaderEditor: any BootloaderEditing {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "SimulateBoard") != nil { return SimulatedBootloaderEditor() }
        #endif
        return SystemBootloaderEditor(prompt: String(localized: "pitayaOS Settings wants to change the bootloader of this Raspberry Pi."))
    }

    private static var source: any BoardSource {
        #if DEBUG
        // -SimulateBoard normal, undervoltage, overheated, withoutFirmware, withoutFan, withoutDrivers, or lively, whose values move a little as on a real board. A release build never shows values that nobody has measured.
        if let name = UserDefaults.standard.string(forKey: "SimulateBoard") {
            let board = SimulatedBoard(.named(name))
            PinMonitor.simulate()
            if name == "lively" {
                Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
                    board.update { state in
                        state.temperature = 44 + .random(in: -0.4...0.4)
                        state.fan = FanReading(rpm: 2790 + .random(in: -4...4), level: 64.0 / 255, temperature: state.temperature)
                        state.setInputVoltage(5.12 + .random(in: -0.004...0.004))
                    }
                }
            }
            return board
        }
        #endif
        return SystemBoard()
    }
}
