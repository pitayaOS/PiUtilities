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
        case "keyboards": return list(keyboards.sorted { $0.value < $1.value }.map { MenuItem(name: $0.key, about: $0.value) })
        case "set-keyboard": return ends(setKeyboard(value ?? ""))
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

    /// Linux's word for a layout, and the name of macOS's own.
    static let keyboards = [
        "us": "U.S.", "gb": "British", "de": "German", "fr": "French", "es": "Spanish - ISO", "it": "Italian", "pt": "Portuguese", "br": "Brazilian", "nl": "Dutch",
        "be": "Belgian", "ch": "Swiss German", "at": "Austrian", "dk": "Danish", "no": "Norwegian", "se": "Swedish", "fi": "Finnish", "is": "Icelandic", "pl": "Polish Pro",
        "cz": "Czech", "sk": "Slovak", "hu": "Hungarian", "ro": "Romanian", "hr": "Croatian", "si": "Slovenian", "rs": "Serbian", "bg": "Bulgarian", "gr": "Greek",
        "tr": "Turkish", "ru": "Russian", "ua": "Ukrainian", "ee": "Estonian", "lv": "Latvian", "lt": "Lithuanian", "ie": "Irish", "il": "Hebrew", "ca": "Canadian - CSA",
        "latam": "Latin American", "au": "Australian",
    ]

    private static func setKeyboard(_ word: String) -> String? {
        guard let name = keyboards[word] else { return "macOS has no keyboard layout for '\(word)' that this command knows. It is in System Settings, Keyboard" }
        let filter = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String] as CFDictionary
        let all = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] ?? []
        // By the last part of its identifier, which is in English in every language of macOS.
        let wanted = "com.apple.keylayout." + identifier(name)
        guard let source = all.first(where: {
            TISGetInputSourceProperty($0, kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } == wanted
        }) else { return "this macOS has no keyboard layout \(name)" }
        guard TISEnableInputSource(source) == noErr, TISSelectInputSource(source) == noErr else { return "macOS did not take the keyboard layout" }
        return nil
    }

    static func identifier(_ name: String) -> String {
        switch name {
        case "U.S.": "US"
        case "Swiss German": "SwissGerman"
        case "Polish Pro": "PolishPro"
        default: name.replacingOccurrences(of: " ", with: "")
        }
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
