// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Darwin.membership
import Foundation
import OpenDirectory

/// How macOS starts: with its desktop, or with a login in text and no windows, as Raspberry Pi OS can too.
public enum BootMode: String, CaseIterable, Sendable {
    case desktop, console
}

/// What the command `boot-mode` says, or macOS's own list if the command cannot be used.
public struct BootModeStatus: Hashable, Sendable {
    public enum Next: Hashable, Sendable {
        case set(BootMode)
        /// Only a part of it is set. Setting either one mends that.
        case mixed
        /// macOS's list of services cannot be read.
        case unknown
    }

    /// Why nothing can be chosen, although there is something to say.
    public enum Obstacle: Hashable, Sendable {
        /// The text console is set, and the command that did it is gone.
        case missing
        /// Somebody else than root can change the command.
        case notSafe
    }

    public var obstacle: Obstacle?
    /// How macOS will start.
    public var next: Next
    /// What runs at this moment, if it is one of the two.
    public var now: BootMode?
    /// Whether a keyboard will type at the text console with the next start: if that is one, or if it is chosen now. The loader that starts the Pi has
    /// to support it. It is asked for one start only, and `boot-mode` asks again some seconds after the login has appeared.
    public var hasKeyboard = false
    /// Whether the text console will be on the screen. With some boot arguments it is on the serial port only.
    public var hasScreen = true
    /// Whether it is possible with FileVault: the display driver has to give the screen back after the page for the password.
    public var worksWithFileVault = false
    /// Whether somebody can log in there by hand after the next start. Otherwise it takes SSH.
    public var worksByHand: Bool { hasKeyboard && hasScreen }
    /// Nobody is brought where no login by hand works. Whoever is there already may set it again: that can end an automatic login, and bring the keyboard back.
    public var allowsConsole: Bool { worksByHand || next == .set(.console) }
    /// Whether a person is shown any of this. If not the text console, then the way back, or that something is wrong.
    public var isOffered: Bool { allowsConsole || next != .set(.desktop) || now == .console || obstacle != nil }

    /// Whether the text console cannot be chosen with what stands against it.
    public func refusesConsole(_ concerns: [BootModeConcern]) -> Bool {
        !allowsConsole || standing(concerns).contains { $0.isObstacle(worksByHand: true) }
    }

    /// Those that really stand against it here.
    public func standing(_ concerns: [BootModeConcern]) -> [BootModeConcern] { concerns.filter { $0 != .fileVault || !worksWithFileVault } }
    /// Who is logged in without a password wherever a text login runs. Not known if there is an obstacle.
    public var autologin: String?

    public init(next: Next, now: BootMode?, hasKeyboard: Bool = false, hasScreen: Bool = true, worksWithFileVault: Bool = false, autologin: String? = nil, obstacle: Obstacle? = nil) {
        self.next = next
        self.now = now
        self.hasKeyboard = hasKeyboard
        self.hasScreen = hasScreen
        self.worksWithFileVault = worksWithFileVault
        self.autologin = autologin
        self.obstacle = obstacle
    }

    /// What draws windows, and is off with the text console. logind opens the login window.
    static let windowServices = ["com.apple.WindowServer", "com.apple.loginwindow", "com.apple.logind"]
    static let textService = "com.apple.getty"

    /// From `launchctl print-disabled system`. What is not in it is as Apple ships it: the text login off, the others on. `nil` if this is not its answer.
    init?(disabled: String, obstacle: Obstacle) {
        guard disabled.contains("disabled services = {") else {
            return nil
        }
        func isOn(_ name: String) -> Bool? {
            guard let line = disabled.split(separator: "\n").first(where: { $0.contains("\"\(name)\" =>") }) else {
                return nil
            }
            return line.hasSuffix("=> enabled") || line.hasSuffix("=> false")
        }
        let windows = Set(Self.windowServices.map { isOn($0) ?? true })
        // A text login beside the desktop may be somebody's own, on a serial port.
        self.init(next: windows == [true] ? .set(.desktop) : windows == [false] && isOn(Self.textService) == true ? .set(.console) : .mixed, now: nil, obstacle: obstacle)
    }

    /// `nil` if this is not its answer. The first two lines are always there. An older one says nothing about the next start's keyboard, and then there is none, and nothing about the screen.
    init?(output: String) {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 2, lines[0].hasPrefix("next: "), lines[1].hasPrefix("now: ") else {
            return nil
        }
        switch lines[0].dropFirst(6) {
        case "mixed": next = .mixed
        case "unknown": next = .unknown
        case let word:
            guard let mode = BootMode(rawValue: String(word)) else {
                return nil
            }
            next = .set(mode)
        }
        now = BootMode(rawValue: String(lines[1].dropFirst(5)))
        hasKeyboard = lines.dropFirst(2).contains("keyboard-next: on")
        hasScreen = !lines.dropFirst(2).contains("screen: off")
        worksWithFileVault = lines.dropFirst(2).contains("filevault: on")
        let user = lines.dropFirst(2).first { $0.hasPrefix("autologin: ") }?.dropFirst(11)
        autologin = next == .set(.desktop) || user == "off" ? nil : user.map(String.init)        // the way back by hand leaves it there, and nothing reads it
    }
}

public enum BootModeError: Error, Hashable, Sendable {
    /// Nobody gave a password.
    case cancelled
    case needsRoot
    case failed(String)
}

/// What stands against the text console: it can be hard to get back in. Without a keyboard that types there and a screen that shows it, SSH is the only way that everybody has.
public enum BootModeConcern: Hashable, CaseIterable, Sendable {
    /// Neither SSH nor the text console lets anybody in without a password.
    case noPassword
    case noRemoteLogin
    /// Remote Login is on, but not for this account.
    case notAllowed
    /// It was started by root, and nobody knows who will want to log in.
    case unknownUser
    /// It is on, or macOS did not say. Whether the text console is possible with it, the display driver decides: `BootModeStatus.worksWithFileVault`.
    case fileVault

    /// Whoever goes on would be locked out.
    public func isObstacle(worksByHand: Bool) -> Bool {
        switch self {
        case .noPassword, .unknownUser, .fileVault: true
        case .noRemoteLogin, .notAllowed: !worksByHand
        }
    }
}

public protocol BootModeSource: Sendable {
    /// `nil` if this Mac has no such choice, and starts its desktop. It asks launchd, so not on the main thread.
    func status() -> BootModeStatus?
    /// From the next start on, until it is changed. It may wait for a person who types a password, and takes some seconds after that. `autologin` is an account that the text console logs in without its password,
    /// for whoever is at the screen, the keyboard or the serial port, and after each logout too. Without a name nobody is, also if somebody was before.
    func set(_ mode: BootMode, autologin: String?) throws(BootModeError)
    /// `triesPassword`: whether to find out if the account has none. That counts as a failed login if it has one, so only when somebody has chosen the text console.
    func concerns(for user: String?, triesPassword: Bool) -> [BootModeConcern]
}

extension BootModeSource {
    public func set(_ mode: BootMode) throws(BootModeError) {
        try set(mode, autologin: nil)
    }
}

/// The command `boot-mode`, which belongs to root and does the work. It is a script, in the folder boot-mode of this repository.
///
/// `boot-mode status` prints first `next: desktop`, `console`, `mixed` or `unknown`, then `now: ` with one of the two modes or another word. After these there can be
/// `keyboard-next: on`, `screen: off`, `filevault: on` and `autologin: ` with a user or `off`. `boot-mode desktop` and `boot-mode console [--autologin <user>]` set what comes from
/// the next start on, until it is changed. They end with 0, with 2 for wrong arguments, 4 without root, and otherwise with the reason as an error.
///
/// The loader is the program that starts macOS on the Pi. If macOS's settings (nvram) have `pitaya-text-` and the first 8 letters of this macOS's
/// volume group with the value 1, it marks the next start of this macOS for the kernel, and that one alone, and turns on
/// the keyboard and the screen for the text console. It says that it can with `pitaya-text` in the device tree's node `/chosen`. In a marked start launchd leaves Apple's window
/// services off, and treats root as with System Integrity Protection off.
public struct SystemBootMode: BootModeSource {
    /// On a Mac where /usr/local belongs to a user it is not used, as that user could change it.
    public static let path = "/usr/local/libexec/PiUtilities/boot-mode"
    /// What brings the desktop back with the next start, in one line. At the text console itself the menus of raspi-config are easier: their name has one sign that is not a letter.
    public static let wayBack = "sudo raspi-config nonint do_boot_target B2"
    /// The same if the command is gone, or if others can change it: nobody should run it with sudo then.
    /// The last line can fail, and then each key may come twice on the desktop. The next restart is right again.
    public static var wayBackMayDoubleKeys: Bool { wayBackByHand.contains("pitaya-text") }
    public static var wayBackByHand: String { wayBackByHand(words: words(chosen: SystemBoard.deviceTree("/chosen"), settings: SystemBoard.deviceTree("/options"))) }

    /// The words in macOS's settings that can ask for a start with the text console: this macOS's own, and the one that an older loader looks for. Each if the loader takes it or if it is there.
    /// The loader says so with 32 bits, the lowest byte first. 2: it does all that such a start takes, and only then `boot-mode` sets the word. 1: an older one, which turns the keyboard on and no more.
    static func words(chosen: [String: Any], settings: [String: Any]) -> [String] {
        let loader = chosen["pitaya-text"] as? Data
        let group = (chosen["apfs-preboot-uuid"] as? Data).map { String(decoding: $0.prefix(8), as: UTF8.self) }.flatMap { $0.count == 8 && $0.allSatisfy(\.isHexDigit) ? $0 : nil }
        return [(group.map { "pitaya-text-" + $0 }, Data([2, 0, 0, 0])), ("pitaya-text", Data([1, 0, 0, 0]))].compactMap { word, taken in
            word.flatMap { loader == taken || settings[$0] != nil ? $0 : nil }
        }
    }

    /// boot-mode.keys.plist is a job for launchd that some versions of boot-mode install, for a keyboard. The words ask for the keyboard at the text console, where the desktop would get each key twice.
    static func wayBackByHand(words: [String]) -> String {
        (BootModeStatus.windowServices.map { "sudo launchctl enable system/" + $0 }
            + ["sudo launchctl disable system/" + BootModeStatus.textService, "sudo rm -f /Library/LaunchDaemons/boot-mode.keys.plist"]
            + words.map { "sudo nvram -d " + $0 } + (words.isEmpty ? [] : ["sudo nvram -s"])).joined(separator: "\n")
    }

    public enum Access: Hashable, Sendable {
        /// This process is root, or it does not work.
        case own
        /// macOS asks for the password of an administrator, with this text.
        case password(prompt: String)
    }

    private let path: String
    private let access: Access
    private let owner: uid_t

    public init(access: Access) {
        self.init(access: access, path: Self.path, owner: 0)
    }

    init(access: Access, path: String, owner: uid_t) {
        self.access = access
        self.path = path
        self.owner = owner
    }

    public func status() -> BootModeStatus? {
        var info = stat()
        let isThere = lstat(path, &info) == 0
        guard isThere, Self.isSafe(path, owner: owner), let result = CommandResult(of: path, ["status"]) else {
            // What was set stays, also without the command.
            let status = CommandResult(of: "/bin/launchctl", ["print-disabled", "system"]).flatMap { BootModeStatus(disabled: $0.output, obstacle: isThere ? .notSafe : .missing) }
            return !isThere && status?.next == .set(.desktop) ? nil : status
        }
        return BootModeStatus(output: result.output) ?? BootModeStatus(next: .unknown, now: nil)
    }

    public func set(_ mode: BootMode, autologin: String?) throws(BootModeError) {
        try run([mode.rawValue] + (mode == .console && autologin != nil ? ["--autologin", autologin!] : []))
    }

    private func run(_ words: [String]) throws(BootModeError) {
        guard Self.isSafe(path, owner: owner) else {
            throw .failed("\(path) is not there, or somebody else than root can change it.")
        }
        switch access {
        case .own:
            guard let result = CommandResult(of: path, words) else {
                throw .failed("\(path) does not run.")
            }
            switch result.status {
            case 0: return
            case 2: throw .failed("\(path) does not take: \(words.joined(separator: " "))")
            case 4: throw .needsRoot
            default: throw .failed(result.error.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        case .password(let prompt):
            guard let result = CommandResult(of: "/usr/bin/osascript", Self.question([path] + words, prompt)) else {
                throw .failed("macOS cannot ask for the password.")
            }
            if result.status != 0 {
                throw Self.reason(result.error)
            }
        }
    }

    /// The command and the texts are arguments, so nothing in them can be taken for a part of the script.
    static func question(_ words: [String], _ prompt: String) -> [String] {
        ["on run argv", "set command to \"\"", "repeat with i from 2 to count argv", "set command to command & quoted form of (item i of argv) & space", "end repeat",
         "do shell script command with prompt (item 1 of argv) with administrator privileges", "end run"].flatMap { ["-e", $0] } + [prompt] + words
    }

    /// From "…: execution error: boot-mode: it did not work (1)". AppleScript ends lines in its own way.
    static func reason(_ error: String) -> BootModeError {
        if error.contains("(-128)") {
            return .cancelled
        }
        let text = error.components(separatedBy: "execution error: ").last ?? error
        return .failed(text.replacing(/\s*\(-?\d+\)\s*$/, with: "").replacing("\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// It will run as root. So nobody else may be able to put something in its place: not in the file, and not in a folder above it.
    static func isSafe(_ path: String, owner: uid_t, isProgram: Bool = true) -> Bool {
        var url = URL(filePath: path)
        var isFile = true
        while true {
            var info = stat()
            guard lstat(url.path(percentEncoded: false), &info) == 0, info.st_uid == 0 || info.st_uid == owner, info.st_mode & 0o022 == 0,
                  info.st_mode & S_IFMT == (isFile ? S_IFREG : S_IFDIR), info.st_mode & 0o100 != 0 || isFile && !isProgram, !letsOthersWrite(url.path(percentEncoded: false)) else {
                return false
            }
            guard url.pathComponents.count > 1 else {
                return true
            }
            url.deleteLastPathComponent()
            isFile = false
        }
    }

    /// An access control list can allow what the mode does not show.
    private static func letsOthersWrite(_ path: String) -> Bool {
        guard let list = acl_get_link_np(path, ACL_TYPE_EXTENDED) else {
            return errno != ENOENT              // that is: there is none
        }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        var entry: acl_entry_t?, next = ACL_FIRST_ENTRY.rawValue
        while acl_get_entry(list, next, &entry) == 0, let entry {
            next = ACL_NEXT_ENTRY.rawValue
            var tag = ACL_UNDEFINED_TAG, permissions: acl_permset_t?
            guard acl_get_tag_type(entry, &tag) == 0, acl_get_permset(entry, &permissions) == 0, let permissions else {
                return true
            }
            if tag == ACL_EXTENDED_ALLOW, [ACL_WRITE_DATA, ACL_APPEND_DATA, ACL_DELETE, ACL_DELETE_CHILD, ACL_WRITE_SECURITY, ACL_CHANGE_OWNER].contains(where: { acl_get_perm_np(permissions, $0) != 0 }) {
                return true
            }
        }
        return false
    }

    public func concerns(for user: String?, triesPassword: Bool) -> [BootModeConcern] {
        var all: [BootModeConcern] = []
        if let user {
            if triesPassword, Self.hasNoPassword(user) { all.append(.noPassword) }
            if SharingService.remoteLogin.isOn != true { all.append(.noRemoteLogin) } else if !Self.mayUseSSH(user) { all.append(.notAllowed) }
        } else {
            all.append(.unknownUser)
        }
        if CommandResult(of: "/usr/bin/fdesetup", ["isactive"])?.status != 1 { all.append(.fileVault) }        // 1 is a clear no
        return all
    }

    /// Remote Login may be for some people only.
    static func mayUseSSH(_ user: String) -> Bool {
        guard let entry = getpwnam(user) else {
            return false
        }
        var id: uuid_t = UUID_NULL, isMember: Int32 = 0
        guard withUnsafeMutableBytes(of: &id, { mbr_uid_to_uuid(entry.pointee.pw_uid, $0.baseAddress!.assumingMemoryBound(to: UInt8.self)) }) == 0 else {
            return false
        }
        let result = withUnsafeBytes(of: &id) { mbr_check_service_membership($0.baseAddress!.assumingMemoryBound(to: UInt8.self), "ssh", &isMember) }
        return result == ENOENT || result == 0 && isMember != 0         // ENOENT: there is no list, so everybody may
    }

    /// Tries the empty one, as macOS has no question for it.
    private static func hasNoPassword(_ user: String) -> Bool {
        guard let node = try? ODNode(session: .default(), type: ODNodeType(kODNodeTypeLocalNodes)),
              let record = try? node.record(withRecordType: kODRecordTypeUsers, name: user, attributes: nil) else {
            return false
        }
        return (try? record.verifyPassword("")) != nil
    }
}

/// A service that System Settings has under Sharing.
public enum SharingService: String, Sendable {
    case remoteLogin = "com.openssh.sshd"
    case screenSharing = "com.apple.screensharing"

    /// Whether macOS starts it when somebody asks for it. `nil` if that cannot be told.
    public var isOn: Bool? {
        switch CommandResult(of: "/bin/launchctl", ["print", "system/" + rawValue])?.status {
        case 0: true
        case 113: false                     // there is no such service: Sharing takes it away when it is switched off
        default: nil
        }
    }
}

/// What a command of macOS printed, and how it ended.
struct CommandResult {
    var output: String
    var error: String
    /// `nil` if a signal ended it.
    var status: Int32?

    init?(of path: String, _ arguments: [String]) {
        let process = Process(), output = Pipe(), error = Pipe()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = error
        guard (try? process.run()) != nil else {
            return nil
        }
        // None of them prints more than a pipe holds on the second one.
        self.output = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        self.error = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        status = process.terminationReason == .exit ? process.terminationStatus : nil
    }
}

#if DEBUG
/// For the tests, and for work on a Mac.
public final class SimulatedBootMode: BootModeSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _state: BootModeStatus?
    private var _error: BootModeError?
    private var _concerns: [BootModeConcern]
    private var _calls: [BootMode] = []
    private var _failsWith: BootModeStatus?

    public init(_ state: BootModeStatus? = BootModeStatus(next: .set(.desktop), now: .desktop, hasKeyboard: true), concerns: [BootModeConcern] = []) {
        _state = state
        _concerns = concerns
    }

    public var state: BootModeStatus? {
        get { lock.withLock { _state } }
        set { lock.withLock { _state = newValue } }
    }
    /// What `set` fails with.
    public var error: BootModeError? {
        get { lock.withLock { _error } }
        set { lock.withLock { _error = newValue } }
    }
    public var concerns: [BootModeConcern] {
        get { lock.withLock { _concerns } }
        set { lock.withLock { _concerns = newValue } }
    }
    /// What a call leaves behind that fails half way.
    public var failsWith: BootModeStatus? {
        get { lock.withLock { _failsWith } }
        set { lock.withLock { _failsWith = newValue } }
    }
    public var calls: [BootMode] { lock.withLock { _calls } }

    public func status() -> BootModeStatus? { state }
    public func concerns(for user: String?, triesPassword: Bool) -> [BootModeConcern] {
        user == nil ? [.unknownUser] : concerns.filter { triesPassword || $0 != .noPassword }
    }

    public func set(_ mode: BootMode, autologin: String?) throws(BootModeError) {
        let error = lock.withLock { () -> BootModeError? in
            _calls.append(mode)
            if let _failsWith { _state = _failsWith }
            if _error == nil {
                _state?.next = .set(mode)
                _state?.autologin = mode == .console ? autologin : nil
            }
            return _error
        }
        if let error { throw error }
    }
}
#endif
