// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import AppKit
import Carbon
import Observation

/// Whether the icon is in the menu bar. It is, unless somebody has turned it off, here or by dragging it out with the Command key held.
@Observable
final class MenuBarIcon {
    var isShown: Bool {
        didSet { if isShown != oldValue { defaults.set(!isShown, forKey: Self.key) } }
    }
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "MenuBarIconOff"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isShown = !defaults.bool(forKey: Self.key)
    }

    /// Whether macOS has opened the app because somebody has logged in. Then only the icon is wanted.
    /// - Parameter event: the Apple event with which the app was opened
    static func isLogin(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventClass == kCoreEventClass && event?.eventID == kAEOpenApplication && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

/// Who wants the app to quit. The window and the icon are two things for a person: quitting the settings does not end the watching and the alerts.
enum QuitRequest: Hashable {
    /// The app's own menu, and Command-Q.
    case menu
    /// The Dock's menu, and Command-Q while switching apps.
    case dock
    /// "Quit pitayaOS Settings" below the icon.
    case icon
    /// Logging out, restarting, an installer, a script, Activity Monitor. Nothing of ours may stand in their way.
    case other

    /// - Parameter event: the Apple event that is being handled. Without one it comes from the app itself.
    init(event: NSAppleEventDescriptor?) {
        guard let event else {
            self = .menu
            return
        }
        let sender = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        let hasReason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil || event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        self.init(bundleOfSender: sender.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }, hasReason: hasReason)
    }

    /// - Parameter hasReason: macOS names one when somebody logs out, restarts or shuts down.
    init(bundleOfSender: String?, hasReason: Bool) {
        self = bundleOfSender == "com.apple.dock" && !hasReason ? .dock : .other
    }

    /// Whether only the window closes. Without the icon nobody would see that the app still runs.
    func closesOnlyWindow(isIconShown: Bool) -> Bool {
        switch self {
        case .menu, .dock: isIconShown
        case .icon, .other: false
        }
    }
}
