// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import AppKit
import Carbon
import CoreAudio
import CoreWLAN

/// Settings that macOS keeps for each person, and that no command of macOS changes. raspi-config calls this as that person.
enum Person {
    static func run(_ word: String, _ value: String?) -> ToolResult? {
        func list(_ items: [MenuItem]) -> ToolResult {
            items.isEmpty ? ToolResult(status: 1) : ToolResult(output: items.map { "\($0.name)\t\($0.about)\n" }.joined())
        }
        func ends(_ error: String?) -> ToolResult { error.map { ToolResult(error: "raspi-config: \($0)\n", status: 1) } ?? ToolResult() }
        switch word {
        case "timezones": return list(TimeZone.knownTimeZoneIdentifiers.map { MenuItem(name: $0, about: " ") })
        case "locales": return list(locales)
        case "set-locale": return ends(setLocale(value ?? ""))
        case "keyboards": return list(keyboards.sorted { $0.value.name < $1.value.name }.map { MenuItem(name: $0.key, about: $0.value.name) })
        case "set-keyboard": return ends(setKeyboard(value ?? ""))
        case "set-system-keyboard": return ends(keep(systemKeyboard(value ?? ""), in: "com.apple.HIToolbox" as CFString))
        case "set-system-locale": return ends(keep(systemLocale(value ?? ""), in: kCFPreferencesAnyApplication))
        case "audio-outputs": return list(audioOutputs().enumerated().map { MenuItem(name: "\($0.offset)", about: $0.element.name) })
        case "set-audio-output": return ends(setAudioOutput(value ?? ""))
        case "browsers": return list(browsers().map { MenuItem(name: $0.word, about: $0.name) })
        case "get-browser":
            guard let url = NSWorkspace.shared.urlForApplication(toOpen: web) else { return ToolResult(status: 1) }
            return ToolResult(output: Self.word(for: url) + "\n")
        case "set-browser": return ends(setBrowser(value ?? ""))
        case "get-wifi-country":
            guard let code = CWWiFiClient.shared().interface()?.countryCode(), code.count == 2 else { return ToolResult(status: 1) }
            return ToolResult(output: code + "\n")
        default: return nil
        }
    }

    // MARK: Language and region

    /// As on Linux, `en_GB.UTF-8`, of what macOS knows with a country.
    private static var locales: [MenuItem] {
        let names = Locale(identifier: "en")
        return Set(Locale.availableIdentifiers.compactMap(locale)).sorted().map {
            MenuItem(name: $0 + ".UTF-8", about: names.localizedString(forIdentifier: $0) ?? $0)
        }
    }

    /// `en_GB` of `en_GB.UTF-8`, or `nil` if macOS does not have it.
    static func locale(_ word: String) -> String? {
        let name = String(word.prefix { $0 != "." && $0 != "@" })
        return name.wholeMatch(of: /[a-z]{2,3}_[A-Z]{2}/) != nil && Locale.availableIdentifiers.contains(name) ? name : nil
    }

    /// The new language first, and the others behind it.
    static func languages(_ now: [String], with locale: String) -> [String] {
        let new = locale.replacingOccurrences(of: "_", with: "-")
        return [new] + now.filter { $0 != new }
    }

    private static func setLocale(_ word: String) -> String? {
        guard let name = locale(word) else { return "macOS does not have the locale '\(word)'" }
        let place = (kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let now = CFPreferencesCopyValue("AppleLanguages" as CFString, place.0, place.1, place.2) as? [String] ?? []
        CFPreferencesSetValue("AppleLocale" as CFString, name as CFString, place.0, place.1, place.2)
        CFPreferencesSetValue("AppleLanguages" as CFString, languages(now, with: name) as CFArray, place.0, place.1, place.2)
        return CFPreferencesSynchronize(place.0, place.1, place.2) ? nil : "macOS did not keep the language"
    }

    // MARK: Keyboard

    struct Layout: Equatable {
        /// macOS's name for it in its settings. The names mislead: "Italian" is a typewriter's QZERTY, and "Turkish" the F layout.
        var inner: String
        /// macOS's number for it, which its settings have.
        var number: Int
        var name: String
        /// The end of macOS's identifier: the name without spaces and dots.
        var id: String { inner.filter { $0 != " " && $0 != "." } }
        /// As macOS's settings have it.
        var entry: [String: Any] { ["InputSourceKind": "Keyboard Layout", "KeyboardLayout ID": number, "KeyboardLayout Name": inner] }
    }

    /// Linux's word for a layout, and the one of macOS's that comes closest on the same keyboard. A Pi mostly has one for PCs, so with "gb" Shift-2 is a quotation mark, and with "de" the @ is on Q.
    /// For some countries, such as "ch", "dk", "no", "be" and "pt", macOS has none for PCs: the letters are right, and some signs are elsewhere. On Linux "ie" is the British one, and "si" the Croatian one.
    static let keyboards: [String: Layout] = [
        "us": .init(inner: "U.S.", number: 0, name: "English (US)"), "gb": .init(inner: "British-PC", number: 250, name: "English (UK)"), "au": .init(inner: "Australian", number: 15, name: "English (Australia)"),
        "ie": .init(inner: "British-PC", number: 250, name: "English (Ireland)"), "de": .init(inner: "German-DIN-2137", number: -18133, name: "German"), "at": .init(inner: "German-DIN-2137", number: -18133, name: "German (Austria)"),
        "ch": .init(inner: "Swiss German", number: 19, name: "German (Switzerland)"), "fr": .init(inner: "French-PC", number: 60, name: "French"), "be": .init(inner: "Belgian", number: 6, name: "Belgian"),
        "ca": .init(inner: "CanadianFrench-PC", number: -19336, name: "French (Canada)"), "es": .init(inner: "Spanish - ISO", number: 87, name: "Spanish"), "latam": .init(inner: "Latin American", number: 89, name: "Spanish (Latin America)"),
        "it": .init(inner: "Italian - Pro", number: 223, name: "Italian"), "pt": .init(inner: "Portuguese", number: 10, name: "Portuguese"), "br": .init(inner: "Brazilian-ABNT2", number: 128, name: "Portuguese (Brazil)"),
        "nl": .init(inner: "Dutch", number: 26, name: "Dutch"), "dk": .init(inner: "Danish", number: 9, name: "Danish"), "no": .init(inner: "Norwegian", number: 12, name: "Norwegian"),
        "se": .init(inner: "Swedish - Pro", number: 7, name: "Swedish"), "fi": .init(inner: "Finnish", number: 17, name: "Finnish"), "is": .init(inner: "Icelandic", number: -21, name: "Icelandic"),
        "pl": .init(inner: "Polish Pro", number: 30788, name: "Polish"), "cz": .init(inner: "Czech", number: -14193, name: "Czech"), "sk": .init(inner: "Slovak", number: -11013, name: "Slovak"),
        "hu": .init(inner: "Hungarian", number: 30763, name: "Hungarian"), "ro": .init(inner: "Romanian-Standard", number: -38, name: "Romanian"), "hr": .init(inner: "Croatian-PC", number: -69, name: "Croatian"),
        "si": .init(inner: "Croatian-PC", number: -69, name: "Slovenian"), "rs": .init(inner: "Serbian", number: 19521, name: "Serbian"), "bg": .init(inner: "Bulgarian", number: 19528, name: "Bulgarian"),
        "gr": .init(inner: "Greek", number: -18944, name: "Greek"), "tr": .init(inner: "Turkish-QWERTY-PC", number: -36, name: "Turkish"), "ru": .init(inner: "RussianWin", number: 19458, name: "Russian"),
        "ua": .init(inner: "Ukrainian-PC", number: -2354, name: "Ukrainian"), "ee": .init(inner: "Estonian", number: 30764, name: "Estonian"), "lv": .init(inner: "Latvian", number: 30765, name: "Latvian"),
        "lt": .init(inner: "Lithuanian", number: 30761, name: "Lithuanian"), "il": .init(inner: "Hebrew-PC", number: -18433, name: "Hebrew"),
    ]

    private static func setKeyboard(_ word: String) -> String? {
        guard let layout = keyboards[word] else { return "macOS has no keyboard layout for '\(word)' that this command knows. It is in System Settings, Keyboard" }
        let filter = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String] as CFDictionary
        let all = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] ?? []
        let wanted = "com.apple.keylayout." + layout.id
        guard let source = all.first(where: {
            TISGetInputSourceProperty($0, kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } == wanted
        }) else { return "this macOS has no keyboard layout \(layout.id)" }
        guard TISEnableInputSource(source) == noErr, TISSelectInputSource(source) == noErr else { return "macOS did not take the keyboard layout" }
        return nil
    }

    // MARK: For everybody

    /// What root can set for the whole Mac: the login window, new accounts, and Apple's setup have it from there. `nil` if macOS doesn't have it.
    static func systemKeyboard(_ word: String) -> [String: Any]? {
        guard let layout = keyboards[word], let us = keyboards["us"] else { return nil }
        // Without Latin letters nobody could type a password or a name, so the US layout comes second.
        let all = ["ru", "ua", "bg", "rs", "gr", "il"].contains(word) ? [layout.entry, us.entry] : [layout.entry]
        return ["AppleCurrentKeyboardLayoutInputSourceID": "com.apple.keylayout." + layout.id, "AppleEnabledInputSources": all, "AppleSelectedInputSources": [layout.entry], "AppleInputSourceHistory": [layout.entry]]
    }

    static func systemLocale(_ word: String) -> [String: Any]? {
        guard let name = locale(word) else { return nil }
        let now = CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication, kCFPreferencesAnyUser, kCFPreferencesCurrentHost) as? [String] ?? []
        return ["AppleLocale": name, "AppleLanguages": languages(now, with: name)]
    }

    /// Into /Library/Preferences, and read back from there.
    private static func keep(_ values: [String: Any]?, in domain: CFString) -> String? {
        guard let values else { return "macOS does not have it, or this command does not know it" }
        guard geteuid() == 0 else { return "it needs sudo" }
        let (user, host) = (kCFPreferencesAnyUser, kCFPreferencesCurrentHost)
        for (key, value) in values { CFPreferencesSetValue(key as CFString, value as CFPropertyList, domain, user, host) }
        guard CFPreferencesSynchronize(domain, user, host) else { return "macOS did not keep it" }
        let isKept = values.allSatisfy { key, value in CFPreferencesCopyValue(key as CFString, domain, user, host).map { CFEqual($0, value as CFPropertyList) } ?? false }
        guard isKept else { return "macOS did not keep it" }
        let file = "/Library/Preferences/\(domain == kCFPreferencesAnyApplication ? ".GlobalPreferences" : domain as String).plist"
        return isForAll(file) ? nil : "it is set, but not everybody can read \(file)"
    }

    /// Whether everybody can read it, if need be after a change. macOS may write a new file a little later, and then its rights are those of whoever made it.
    static func isForAll(_ file: String, tries: Int = 20) -> Bool {
        for attempt in 0..<tries {
            if attempt > 0 { usleep(100_000) }
            guard let mode = try? FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int else { continue }
            if mode & 0o444 == 0o444 || chmod(file, 0o644) == 0 { return true }
        }
        return false
    }

    // MARK: Sound

    private static func property(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func audioOutputs() -> [(id: AudioDeviceID, name: String)] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = property(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.compactMap { device in
            var streams = property(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput), length: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &length) == noErr, length > 0 else { return nil }
            var named = property(kAudioObjectPropertyName), name: Unmanaged<CFString>?, room = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(device, &named, 0, nil, &room, &name) == noErr, let name else { return nil }
            return (device, name.takeRetainedValue() as String)
        }
    }

    private static func setAudioOutput(_ word: String) -> String? {
        let outputs = audioOutputs()
        guard let index = Int(word), outputs.indices.contains(index) else { return "there is no audio output '\(word)'" }
        var device = outputs[index].id, address = property(kAudioHardwarePropertyDefaultOutputDevice)
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &device)
        return status == noErr ? nil : "macOS did not take the audio output"
    }

    // MARK: Browser

    private static let web = URL(string: "https://www.example.com")!

    /// `chromium` of "Chromium.app", and `googlechrome` of "Google Chrome.app".
    static func word(for application: URL) -> String {
        application.deletingPathExtension().lastPathComponent.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func browsers() -> [(word: String, name: String, url: URL)] {
        var seen: Set<String> = []
        return NSWorkspace.shared.urlsForApplications(toOpen: web).compactMap {
            seen.insert(word(for: $0)).inserted ? (word(for: $0), $0.deletingPathExtension().lastPathComponent, $0) : nil
        }
    }

    private static func setBrowser(_ word: String) -> String? {
        guard let browser = browsers().first(where: { $0.word == word }) else { return "there is no browser '\(word)' on this Mac" }
        // macOS asks the person, and answers when they have.
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failed = true
        NSWorkspace.shared.setDefaultApplication(at: browser.url, toOpenURLsWithScheme: "https") { error in
            failed = error != nil
            done.signal()
        }
        return done.wait(timeout: .now() + 120) == .success && !failed ? nil : "macOS did not change the browser"
    }
}
