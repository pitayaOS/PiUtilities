// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

/// The window: as wide as System Settings, and only its height can be changed.
final class SettingsWindow: NSWindow {
    private static let width: CGFloat = 740
    private let navigation: Navigation
    private let monitor: BoardMonitor
    private let pins: PinMonitor
    /// It is not opened again: the next one is a new window.
    private var isClosed = false

    init(monitor: BoardMonitor, fan: FanController, light: SwitchController, wifi: WiFiController, bootMode: BootModeController, bootloader: BootloaderController, speed: SpeedController, pins: PinMonitor, icon: MenuBarIcon, preferences: AlertPreferences, notifier: Notifier, navigation: Navigation) {
        self.navigation = navigation
        self.monitor = monitor
        self.pins = pins
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 625), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        let host = NSHostingController(rootView: SettingsView(monitor: monitor, fan: fan, light: light, wifi: wifi, bootMode: bootMode, bootloader: bootloader, speed: speed, pins: pins, icon: icon, preferences: preferences, notifier: notifier, navigation: navigation))
        host.sceneBridgingOptions = .toolbars
        host.sizingOptions = []
        contentViewController = host
        contentMinSize = NSSize(width: Self.width, height: 420)
        contentMaxSize = NSSize(width: Self.width, height: 2000)
        setContentSize(NSSize(width: Self.width, height: 625))
        // Every pane has its name in its header; the title says the same for Mission Control, the Window menu and VoiceOver.
        titleVisibility = .hidden
        showTitle()
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(mayHaveVanished), name: name, object: self)
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(mayHaveVanished), name: name, object: nil)
        }
    }

    @objc private func mayHaveVanished(_ notification: Notification) {
        if notification.name == NSWindow.willCloseNotification {
            isClosed = true
        }
        tellWhatIsSeen()
    }

    /// Somebody looks at the values only while the window can be seen: not in the Dock, not behind others, not closed. While another app is in front they
    /// are not as urgent.
    private func tellWhatIsSeen() {
        let isVisible = !isClosed && occlusionState.contains(.visible)
        monitor.look(from: .window, at: isVisible ? .init(parts: navigation.pane.parts, isDistant: !NSApp.isActive) : nil)
        if pins.isWindowVisible != isVisible { pins.isWindowVisible = isVisible }
    }

    /// SwiftUI's own way (sceneBridgingOptions with .title, and navigationTitle) leaves the window "Untitled".
    private func showTitle() {
        title = withObservationTracking {
            navigation.pane.title
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.showTitle()
                self?.tellWhatIsSeen()
            }
        }
    }
}
