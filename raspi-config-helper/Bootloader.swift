// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0 AND BSD-3-Clause
// The options, the messages and the help are those of Raspberry Pi's rpi-eeprom-config: see CREDITS.md.

import Foundation
import PiKit

/// Raspberry Pi's rpi-eeprom-config, which is a Python script on Linux: a new macOS has no Python. The arguments are the same, but for those about signed boot.
struct EEPROMConfig {
    /// The settings in force, or `nil` if they are not known whole.
    var settings: () -> Result<String, Failure>
    /// Runs a command that talks to the person itself, and gives its exit status.
    var run: ([String]) -> Int32
    /// What a command prints, or `nil` if it has failed.
    var output: ([String]) -> String?
    var isRoot: Bool
    var isRaspberryPi: Bool
    var editor: String

    struct Failure: Error, Equatable {
        var text: String
        init(_ text: String) { self.text = text }
    }

    var update = "/usr/local/bin/rpi-eeprom-update"

    static let usage = """
        usage: rpi-eeprom-config [-h] [-a APPLY] [-c CONFIG] [-e] [-o OUT] [-t TIMESTAMP] [eeprom]

        Bootloader EEPROM configuration tool for the Raspberry Pi 5.
        Operating modes:

        1. Outputs the current bootloader configuration to STDOUT if no arguments are
           specified OR the given output file if --out is specified.

           rpi-eeprom-config [--out boot.conf]

        2. Extracts the configuration file from the given 'eeprom' file and outputs
           the result to STDOUT or the output file if --output is specified.

           rpi-eeprom-config pieeprom.bin [--out boot.conf]

        3. Writes a new EEPROM image replacing the configuration file with the contents
           of the file specified by --config.

           rpi-eeprom-config --config boot.conf --out newimage.bin pieeprom.bin

           The new image file can be installed via rpi-eeprom-update
           sudo rpi-eeprom-update -d -f newimage.bin

        4. Applies a given config file to an EEPROM image and invokes rpi-eeprom-update
           to schedule an update of the bootloader when the system is rebooted.

           sudo rpi-eeprom-config --apply boot.conf [pieeprom.bin]

           If the 'eeprom' argument is not specified then the latest available image
           is selected by calling 'rpi-eeprom-update -l'.

        5. The '--edit' parameter behaves the same as '--apply' except that instead of
           applying a predefined configuration file a text editor is launched with the
           contents of the current EEPROM configuration.

           sudo -E rpi-eeprom-config --edit [pieeprom.bin]

           To cancel the pending update run 'sudo rpi-eeprom-update -r'

           The default text editor is nano and may be overridden by setting the 'EDITOR'
           environment variable and passing '-E' to 'sudo' to preserve the environment.

        Signed boot (--digest, --pubkey, --bootcode, --bootsys, --cacertder) is not on macOS.

        """

    private struct Options {
        var apply: String?, config: String?, out: String?, timestamp: String?, image: String?
        var edits = false

        init(_ arguments: [String]) throws(Failure) {
            var rest = arguments[...]
            while var word = rest.popFirst() {
                var value: String?
                if word.hasPrefix("--"), let equals = word.firstIndex(of: "=") {
                    value = String(word[word.index(after: equals)...])
                    word = String(word[..<equals])
                } else if word.hasPrefix("-"), !word.hasPrefix("--"), word.count > 2 {
                    value = String(word.dropFirst(2))
                    word = String(word.prefix(2))
                }
                func next() throws(Failure) -> String {
                    guard let found = value ?? rest.popFirst() else { throw Failure("argument \(word): expected one argument") }
                    return found
                }
                switch word {
                case "-a", "--apply": apply = try next()
                case "-c", "--config": config = try next()
                case "-o", "--out": out = try next()
                case "-t", "--timestamp": timestamp = try next()
                case "-e", "--edit": edits = true
                case "-d", "--digest", "-p", "--pubkey", "-b", "--bootcode", "-s", "--bootsys", "--cacertder", "-x", "--extract":
                    throw Failure("\(word) is for signed boot, which this command does not do on macOS")
                default:
                    guard !word.hasPrefix("-"), image == nil else { throw Failure("unrecognized arguments: \(word)") }
                    image = word
                }
            }
        }
    }

    func run(_ arguments: [String]) -> ToolResult {
        if arguments.contains("-h") || arguments.contains("--help") { return ToolResult(output: Self.usage) }
        let options: Options
        do { options = try Options(arguments) } catch { return ToolResult(error: "rpi-eeprom-config: error: \(error.text)\n", status: 2) }
        do {
            if options.edits || options.apply != nil {
                guard isRoot else { throw Failure("--edit/--apply must be run as root") }
                guard isRaspberryPi else { throw Failure("--edit/--apply must run on a Raspberry Pi 4 or Raspberry Pi 5") }
                return options.edits ? try edit(options.image) : try apply(options.apply!, image: options.image, from: options.apply!)
            }
            guard let path = options.image else {
                guard options.config == nil else { return ToolResult() }        // as the original: nothing to do without an image
                return try write(Data(try settings().get().utf8), to: options.out)
            }
            var image = try Self.image(at: path)
            guard options.config != nil || options.timestamp != nil else { return try write(image.settings, to: options.out) }
            if let time = options.timestamp {
                guard let number = UInt32(time) else { throw Failure("'\(time)' is not a time") }
                image = try Self.explained(path) { () throws(BootloaderImage.Fault) in try image.settingUpdateTime(number) }
            }
            if let config = options.config {
                let text = try Self.config(at: config)
                image = try Self.explained(path) { () throws(BootloaderImage.Fault) in try image.replacingSettings(with: text) }
            }
            return try write(image.data, to: options.out)
        } catch {
            return ToolResult(error: "ERROR: \((error as? Failure)?.text ?? error.localizedDescription)\n", status: 1)
        }
    }

    private func write(_ data: Data, to path: String?) throws -> ToolResult {
        if let path {
            do { try data.write(to: URL(filePath: path)) } catch { throw Failure("Failed to write '\(path)'") }
        } else {
            FileHandle.standardOutput.write(data)
        }
        return ToolResult()
    }

    private static func config(at path: String) throws -> Data {
        guard let text = FileManager.default.contents(atPath: path) else { throw Failure("config file '\(path)' not found") }
        return text
    }

    static func image(at path: String) throws -> BootloaderImage {
        guard let data = FileManager.default.contents(atPath: path) else { throw Failure("Failed to read '\(path)'") }
        return try explained(path) { () throws(BootloaderImage.Fault) in try BootloaderImage(data) }
    }

    private static func explained(_ path: String, _ work: () throws(BootloaderImage.Fault) -> BootloaderImage) throws -> BootloaderImage {
        do { return try work() } catch {
            let why = switch error {
            case .wrongSize(let size): "Expected size \(2 << 20) bytes, got actual size \(size) bytes"
            case .settingsNotPlain: "the config file has something else than plain ASCII text"
            case .textTooLong: "the config file is too large"
            case .signed: "it is for signed boot"
            case .otherBoard: "it is not for a Raspberry Pi 5"
            case .brokenSection, .dataBehindTheEnd: "EEPROM is corrupted"
            case .noSettings, .settingsTwice, .settingsShareSector, .noPlaceForKey, .noVersion: "it does not have the form that this command knows (\(error))"
            }
            throw Failure("\(path): \(why)")
        }
    }

    // MARK: On this Pi

    private func apply(_ config: String, image path: String?, from source: String) throws -> ToolResult {
        let text = try Self.config(at: config)
        let path = try path ?? {
            guard let latest = output([update, "-l"])?.trimmingCharacters(in: .whitespacesAndNewlines), !latest.isEmpty else { throw Failure("EEPROM image '' not found") }
            return latest
        }()
        let old = try Self.image(at: path)
        let image = try Self.explained(path) { () throws(BootloaderImage.Fault) in try old.replacingSettings(with: text) }
        guard image.settings == text else { throw Failure("the new image does not have the new settings") }

        let folder = FileManager.default.temporaryDirectory.appending(path: "rpi-eeprom-config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "pieeprom.upd")
        try image.data.write(to: file)
        let line = String(repeating: "#", count: 80)
        print("Updating bootloader EEPROM\n image: \(path)\nconfig_src: \(source)\nconfig: \(config)\n\(line)\n\(String(decoding: text, as: UTF8.self))\n\(line)")
        fflush(stdout)
        let status = run([update, "-d", "-i", "-f", file.path(percentEncoded: false)])
        guard status == 0 else { throw Failure("rpi-eeprom-update failed: \(status)") }
        return ToolResult()
    }

    private func edit(_ image: String?) throws -> ToolResult {
        // A pending update counts, so that one change can follow another before the restart.
        var source = "vcgencmd bootloader_config", current: String
        if let pending = output([update, "-P"])?.trimmingCharacters(in: .whitespacesAndNewlines), !pending.isEmpty {
            current = String(decoding: Data(pending.utf8), as: UTF8.self) + "\n"
            source = "pieeprom.upd"
        } else {
            current = try settings().get()
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "boot-\(UUID().uuidString).conf")
        guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data(current.utf8), attributes: [.posixPermissions: 0o600]) else { throw Failure("Failed to write a temporary file") }
        defer { try? FileManager.default.removeItem(at: file) }
        // Like git and crontab, EDITOR may carry arguments: the shell takes it apart.
        let status = run(["/bin/sh", "-c", "\(editor) \"$1\"", "rpi-eeprom-config", file.path(percentEncoded: false)])
        guard status == 0 else { throw Failure("Aborting update because '\(editor)' exited with code \(status).") }
        current = String(decoding: (try? Data(contentsOf: file)) ?? Data(), as: UTF8.self)
        guard current.split(separator: "\n", omittingEmptySubsequences: false).dropLast(current.hasSuffix("\n") ? 1 : 0).count >= 2 else { throw Failure("Aborting update because the config appears to be empty.") }
        return try apply(file.path(percentEncoded: false), image: image, from: source)
    }
}

/// What the script rpi-eeprom-update asks.
enum BootloaderFacts {
    static func run(_ words: [String], board: any BoardSource) -> ToolResult? {
        func answer(_ text: String?) -> ToolResult { text.map { ToolResult(output: $0 + "\n") } ?? ToolResult(status: 1) }
        switch words.first {
        case "bootloader-time":
            return answer((try? board.bootloader())?.version.flatMap(BootloaderVersion.init(answer:)).map { String($0.buildTime) }
                ?? StartRecord.number("build-timestamp", at: "/chosen/bootloader").map(String.init))
        case "min-boot-ver": return answer(StartRecord.number("rpi-min-boot-ver", at: "/chosen").map(String.init) ?? "0")
        case "boot-mode": return answer(StartRecord.number("boot-mode", at: "/chosen/bootloader").map(String.init))
        case "image-time", "image-mfg-ver", "image-config":
            do {
                let image = try EEPROMConfig.image(at: words.dropFirst().first ?? "")
                return switch words[0] {
                case "image-time": answer(String(image.version.buildTime))
                case "image-mfg-ver": answer(String(image.manufacturingVersion))
                default: ToolResult(output: String(decoding: image.settings, as: UTF8.self))
                }
            } catch {
                return ToolResult(error: "ERROR: \((error as? EEPROMConfig.Failure)?.text ?? "")\n", status: 1)
            }
        case "eeprom-change": return change(Array(words.dropFirst()), String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self), board)
        default: return nil
        }
    }

    /// The settings with one change, for pitayaOS Settings. Its errors say nothing of what is in them.
    static func change(_ words: [String], _ text: String, _ board: any BoardSource) -> ToolResult {
        func fails(_ why: String) -> ToolResult { ToolResult(error: "\(why)\n", status: 1) }
        guard let change = BootloaderChange(words: words) else { return fails("This change is not known.") }
        guard var identity = try? board.identity(), (try? board.complete(&identity)) != nil, let model = identity.revision?.model else { return fails("The firmware did not say which board this is.") }
        let start = board.startRecord()
        do throws(BootloaderChange.Refusal) {
            return ToolResult(output: try change.applied(to: BootloaderSettings(text: text), on: .init(model: model, startDrive: start.drive, usesSecureBoot: start.usesSecureBoot)))
        } catch {
            return switch error {
            case .alreadySo: ToolResult(output: text)
            case .hiddenLine, .incomplete: fails("Not all of the bootloader's settings can be read, so they can't be changed without losing some.")
            case .conditionalPart, .unclearLine, .limitedRetries, .notPlain, .noEffect: fails("The bootloader's settings are written in an unusual way. Change them in Terminal with: sudo rpi-eeprom-config --edit")
            case .displayIsOff: fails("The bootloader's display is turned off, so nobody would see why this Raspberry Pi doesn't start.")
            case .waitsForPowerButton: fails("This Raspberry Pi would stay off after a power failure until somebody presses its power button.")
            case .secureBoot: fails("This Raspberry Pi uses secure boot, which needs signed settings.")
            case .startDriveUnknown, .startDriveMissing: fails("It is not certain that this Raspberry Pi would still find the drive with macOS.")
            case .tooLong: fails("The settings would be too long to be read back.")
            }
        }
    }

    /// The bootloader's settings as the base for a change: whole, and with nothing hidden.
    static func settings(_ board: any BoardSource, isRoot: Bool) -> Result<String, EEPROMConfig.Failure> {
        do {
            let reading = isRoot ? try board.openBootloaderSettings() : try board.bootloader()
            guard reading.isWhole else {
                return .failure(.init(!isRoot && reading.canBeChanged ? "some of the bootloader's settings are shown to root alone. Try: sudo rpi-eeprom-config"
                    : "the firmware or its driver did not hand over all of the bootloader's settings, so they can't be changed without losing some"))
            }
            return .success(reading.settings.text + "\n")
        } catch .unsupported {
            return .failure(.init("the driver BroadcomBCM2712Mailbox of this Mac cannot read the bootloader's settings yet"))
        } catch {
            return .failure(.init(Tool.explanation(of: error)))
        }
    }
}
