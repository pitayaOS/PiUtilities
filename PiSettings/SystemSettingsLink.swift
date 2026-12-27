// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

/// A place in System Settings, with the icon that it has there.
struct SystemSettingsLink: Identifiable {
    var title: String
    var symbol: String
    var color: Color
    /// The bundle identifier of the pane, and an anchor in it.
    var target: String

    var id: String { target }
    var url: URL { URL(string: "x-apple.systempreferences:\(target)")! }

    func open() {
        NSWorkspace.shared.open(url)
    }

    static let notifications = Self(title: String(localized: "Notifications"), symbol: "bell.badge.fill", color: .red, target: "com.apple.Notifications-Settings.extension")

    /// What raspi-config has and macOS has too.
    static let forRaspberryPiOwners = [
        Self(title: String(localized: "SSH (Remote Login)"), symbol: "terminal.fill", color: .gray, target: "com.apple.Sharing-Settings.extension?Services_RemoteLogin"),
        Self(title: String(localized: "VNC (Screen Sharing)"), symbol: "rectangle.on.rectangle", color: .gray, target: "com.apple.Sharing-Settings.extension?Services_ScreenSharing"),
        Self(title: String(localized: "Host Name"), symbol: "network", color: .gray, target: "com.apple.Sharing-Settings.extension"),
        Self(title: String(localized: "Wi-Fi"), symbol: "wifi", color: .blue, target: "com.apple.wifi-settings-extension"),
        Self(title: String(localized: "Network and Proxies"), symbol: "globe", color: .blue, target: "com.apple.Network-Settings.extension"),
        Self(title: String(localized: "Password and Automatic Login"), symbol: "person.2.fill", color: .blue, target: "com.apple.Users-Groups-Settings.extension"),
        Self(title: String(localized: "Language and Region"), symbol: "textformat", color: .blue, target: "com.apple.Localization-Settings.extension"),
        Self(title: String(localized: "Time Zone"), symbol: "calendar.badge.clock", color: .blue, target: "com.apple.Date-Time-Settings.extension"),
        Self(title: String(localized: "Keyboard"), symbol: "keyboard.fill", color: .gray, target: "com.apple.Keyboard-Settings.extension"),
        Self(title: String(localized: "Sound"), symbol: "speaker.wave.3.fill", color: .pink, target: "com.apple.Sound-Settings.extension"),
        Self(title: String(localized: "Screen Blanking"), symbol: "lock.fill", color: .black, target: "com.apple.Lock-Screen-Settings.extension"),
    ]
}
