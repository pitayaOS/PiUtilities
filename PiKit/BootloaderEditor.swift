// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Changes what the bootloader has in its chip. Nothing holds before the next start: the bootloader updates itself then.
public protocol BootloaderEditing: Sendable {
    /// Whether the commands for it are there, and only root can change them.
    var isAvailable: Bool { get }
    /// They are there, but older or newer than what this app can call. They and the app are updated separately.
    var hasOtherCommands: Bool { get }
    /// Only this changes. Root reads all of the settings anew for it, also those that the driver hides here. It may wait for a person who types a password.
    func apply(_ change: BootloaderChange) throws(BootModeError)
    /// The newest version, with the settings as they are.
    func updateVersion() throws(BootModeError)
    /// Takes back what waits for the next start.
    func cancel() throws(BootModeError)
    /// The day of Raspberry Pi's newest version, such as "2026-12-02". It asks their server. `nil` if it did not answer.
    func newestVersion() async -> String?
}

/// With the commands rpi-eeprom-config and rpi-eeprom-update, as somebody would do it in the Terminal.
public struct SystemBootloaderEditor: BootloaderEditing {
    static let update = "/usr/local/bin/rpi-eeprom-update", config = "/usr/local/bin/rpi-eeprom-config", helper = "/usr/local/libexec/PiUtilities/raspi-config-helper",
        partition = "/usr/local/libexec/PiUtilities/start-partition.sh"

    /// What this app calls, by the second line of the commands' version file.
    static let interface = 1
    static let version = "/usr/local/libexec/PiUtilities/version"

    private let prompt: String

    /// `prompt`: what macOS says when it asks for the password of an administrator.
    public init(prompt: String) {
        self.prompt = prompt
    }

    public var isAvailable: Bool {
        [Self.update, Self.config, Self.helper].allSatisfy { SystemBootMode.isSafe($0, owner: 0) } && SystemBootMode.isSafe(Self.partition, owner: 0, isProgram: false)
    }

    public var hasOtherCommands: Bool { isAvailable && Self.interface(of: try? String(contentsOfFile: Self.version, encoding: .utf8)) != Self.interface }

    /// The first commands had no such file, and nothing that this app could call.
    static func interface(of version: String?) -> Int? {
        let lines = version?.split(separator: "\n", omittingEmptySubsequences: false) ?? []
        return lines.count > 1 ? Int(lines[1]) : nil
    }

    /// What waits for the restart is the base, or what the bootloader has. The files are root's own, and the settings are printed nowhere.
    static let applying = """
        set -e
        old="$(/usr/bin/mktemp)"
        new="$(/usr/bin/mktemp)"
        trap '/bin/rm -f "$old" "$new"' EXIT
        \(update) -P > "$old"
        [ -s "$old" ] || \(config) > "$old"
        \(helper) eeprom-change "$@" < "$old" > "$new"
        image="$(\(update) -L)"
        \(config) --apply "$new" "$image" > /dev/null
        """

    public func apply(_ change: BootloaderChange) throws(BootModeError) { try run(["/bin/sh", "-c", Self.applying, "sh"] + change.words) }
    public func updateVersion() throws(BootModeError) { try run([Self.update, "-a"]) }
    public func cancel() throws(BootModeError) { try run([Self.update, "-r"]) }

    private func run(_ words: [String]) throws(BootModeError) {
        guard isAvailable else {
            throw .failed("\(Self.update) is not there, or somebody else than root can change it.")
        }
        guard let result = CommandResult(of: "/usr/bin/osascript", SystemBootMode.question(words, prompt)) else {
            throw .failed("macOS cannot ask for the password.")
        }
        if result.status != 0 { throw SystemBootMode.reason(result.error) }
    }

    /// Which of Raspberry Pi's two lines the owner has chosen, with raspi-config.
    static func release(_ defaults: String?) -> String {
        defaults?.contains(/(?m)^FIRMWARE_RELEASE_STATUS="?(latest|stable|beta)"?\s*$/) == true ? "latest" : "default"
    }

    static func newest(in list: Data) -> String? {
        struct File: Decodable { var name: String }
        let files = (try? JSONDecoder().decode([File].self, from: list)) ?? []
        return files.compactMap { $0.name.wholeMatch(of: /pieeprom-(\d{4}-\d{2}-\d{2})\.bin/).map { String($0.1) } }.max()
    }

    public func newestVersion() async -> String? {
        let release = Self.release(try? String(contentsOfFile: "/etc/default/rpi-eeprom-update", encoding: .utf8))
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/raspberrypi/rpi-eeprom/contents/firmware-2712/\(release)")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("curl", forHTTPHeaderField: "User-Agent")          // nothing about this Mac
        guard let (data, response) = try? await URLSession(configuration: .ephemeral).data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else {
            return nil
        }
        return Self.newest(in: data)
    }
}

/// What was asked of the bootloader, kept over the restart to see what became of it.
public struct BootloaderRequest: Codable, Hashable, Sendable {
    /// The settings that were wanted, or `nil` if only the version was to change.
    public var settings: String?
    /// The day of the version that was wanted, if it was to change.
    public var version: String?
    /// The settings and the version from before.
    public var oldSettings: String
    public var oldVersion: String?
    /// When macOS had started then: another time means that there was a restart.
    public var started: Int

    public init(settings: String? = nil, version: String? = nil, oldSettings: String, oldVersion: String?, started: Int) {
        (self.settings, self.version, self.oldSettings, self.oldVersion, self.started) = (settings, version, oldSettings, oldVersion, started)
    }

    public enum Outcome: Hashable, Sendable {
        /// The restart has not been yet.
        case waiting
        case done
        /// Everything is as it was: the bootloader did not take the update.
        case notDone
        /// Something else is there now. Linux may have changed it, or another person.
        case different
    }

    /// - Parameter reading: what the bootloader had at this start.
    public func outcome(started: Int, reading: BootloaderReading) -> Outcome {
        guard started != self.started else {
            return .waiting
        }
        func lines(_ text: String) -> [String] {
            var lines = text.components(separatedBy: "\n")
            while lines.last == "" { lines.removeLast() }
            return lines
        }
        let found = lines(reading.settings.text)
        let hasSettings = found == lines(settings ?? oldSettings), hasVersion = reading.date == version ?? oldVersion
        if hasSettings, hasVersion { return .done }
        return found == lines(oldSettings) && reading.date == oldVersion ? .notDone : .different
    }

    /// When macOS has started, in seconds since 1970.
    public static var systemStart: Int {
        var time = timeval(), size = MemoryLayout<timeval>.size
        return sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0 ? Int(time.tv_sec) : 0
    }
}

#if DEBUG
/// For the tests, and for work on a Mac.
public final class SimulatedBootloaderEditor: BootloaderEditing, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = [], _error: BootModeError?, _newest: String?

    public init(newest: String? = "2026-12-02") { _newest = newest }

    public var isAvailable: Bool { true }
    private var _hasOtherCommands = false
    public var hasOtherCommands: Bool {
        get { lock.withLock { _hasOtherCommands } }
        set { lock.withLock { _hasOtherCommands = newValue } }
    }
    public var calls: [String] { lock.withLock { _calls } }
    public var error: BootModeError? {
        get { lock.withLock { _error } }
        set { lock.withLock { _error = newValue } }
    }
    public var newest: String? {
        get { lock.withLock { _newest } }
        set { lock.withLock { _newest = newValue } }
    }

    private func call(_ text: String) throws(BootModeError) {
        let error = lock.withLock { () -> BootModeError? in
            _calls.append(text)
            return _error
        }
        if let error { throw error }
    }

    public func apply(_ change: BootloaderChange) throws(BootModeError) { try call(change.words.joined(separator: " ")) }
    public func updateVersion() throws(BootModeError) { try call("update") }
    public func cancel() throws(BootModeError) { try call("cancel") }
    public func newestVersion() async -> String? { newest }
}
#endif
