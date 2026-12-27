// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit

/// What the command prints, and its exit status.
struct ToolResult: Equatable {
    var output = ""
    var error = ""
    var status: Int32 = 0
}

/// The questions of raspi-config that scripts ask: `nonint get_…` and `nonint is_…`. It changes only how macOS starts, and what the green light does.
///
/// Answers have raspi-config's form, in which 0 is yes or on, and 1 is no or off, but for `get_is_live`, where it is the other way round. What has no answer on macOS prints nothing on the standard output, says
/// why on the other one, and ends with `notHere`: a script must not take a guess for an answer.
struct Tool {
    var board: any BoardSource
    var mac: any MacSource
    var bootMode: any BootModeSource
    var isRoot = geteuid() == 0
    /// Who will want to log in: with sudo not root.
    var user = SystemMac.person

    /// Not 1, which is the "no" of the questions that answer by their exit status.
    static let notHere: Int32 = 69          // EX_UNAVAILABLE in sysexits.h
    static let wrongUsage: Int32 = 64       // EX_USAGE
    static let unknown: Int32 = 127         // as the shell in raspi-config has it for a function that does not exist

    enum Answer: Equatable {
        case text(String)
        /// Printed as 0 for on and 1 for off.
        case isOn(Bool)
        /// Prints nothing: the exit status is the answer.
        case isTrue(Bool)
        case notHere(String)
    }

    static let questions = [
        "get_hostname", "get_ssh", "get_vnc", "get_boot_cli", "get_autologin", "get_autologin_cli", "get_autologin_desktop", "list_wlan_interfaces",
        "get_i2c", "get_spi", "get_serial_hw", "get_serial_cons", "get_pci", "get_usb_current", "get_leds", "get_pi_type", "get_is_live",
        "is_pi", "is_64bit", "is_live", "is_pifive", "is_cmfive", "is_pi500", "is_pihundred", "is_pione", "is_pitwo", "is_pithree", "is_pifour", "is_pizero", "is_cmfour",
        "has_nvme", "gpu_has_mmu",
    ]

    /// raspi-config's other questions, with the reason why there is no answer.
    static let leftOut: [String: String] = {
        let linux = "it is a part of Linux that macOS does not have"
        let file = "macOS does not read config.txt, and this command does not show what is in it"
        let settings = "see System Settings"
        return [
            "get_can_expand": "see Disk Utility", "get_config_var": file, "get_overscan": file, "get_overscan_kms": linux, "get_blanking": settings,
            "get_wifi_country": "macOS chooses the country for Wi-Fi by itself", "get_rpi_connect": "Raspberry Pi Connect is not made for macOS",
            "get_pi4video": "it is for Raspberry Pi 4", "get_composite": "macOS has no driver for composite video", 
            "get_fan": "a fan on a GPIO pin has no driver; the one on the fan connector is in Pi Settings", "get_fan_gpio": "a fan on a GPIO pin has no driver",
            "get_fan_temp": "a fan on a GPIO pin has no driver", "get_browser": settings, "get_bootloader_filename": "this command does not look at the bootloader",
            "get_ab_firmware": "this command does not look at the bootloader", "get_boot_splash": linux, "get_camera": "macOS has no driver for the camera connector",
            "get_onewire": "1-Wire has no switch here, a script names its pin", "get_legacy": "macOS has no driver for the camera connector", "get_net_names": linux,
            "get_vnc_resolution": settings, "get_wifi_power_save": "macOS decides that by itself", "get_link_local_fallback": "macOS always does that by itself",
            "get_overlay_now": linux, "get_overlay_conf": linux, "get_bootro_now": linux, "get_bootro_conf": linux, "get_proxy": settings,
            "get_squeekboard": linux, "get_squeek_output": linux, "get_sudo_pass": "this command does not look at how sudo is set up", "get_installed": linux,
            "get_package_version": linux, "get_json_string_val": linux, "is_ssh": "this command does not look at who started it", "is_kms": linux, "is_pulseaudio": linux, "is_labwc": linux,
            "is_wayland": linux, "is_installed": linux, "is_uname_current": linux,
            "has_analog": "macOS has no driver for analogue sound", "has_composite_video": "macOS has no driver for composite video", "can_configure": linux, "deb_ver": linux,
        ]
    }()

    /// Where macOS has the switch for what a `do_…` of raspi-config changes.
    static let switches = [
        "do_hostname": "General > Sharing > Local hostname", "do_ssh": "General > Sharing > Remote Login", "do_vnc": "General > Sharing > Screen Sharing",
        "do_autologin": "Users & Groups", "do_change_pass": "Users & Groups", "do_change_timezone": "General > Date & Time",
        "do_change_locale": "General > Language & Region", "do_configure_keyboard": "Keyboard", "do_wifi_ssid_passphrase": "Wi-Fi", "do_audio": "Sound",
        "do_resolution": "Displays", "do_blanking": "Lock Screen", "do_browser": "Desktop & Dock", "do_proxy": "Network", "do_update": "General > Software Update",
    ]

    static let usage = """
        Usage: piconfig nonint <question>
               piconfig batch <question> ...
               sudo piconfig nonint do_boot_behaviour B1|B2|B3|B4
               sudo piconfig nonint do_leds 0|1

        Answers questions about this Raspberry Pi in the way of raspi-config, for scripts. It changes
        only two things: how macOS starts, and what the green light does. The first needs the script
        /Library/PiUtilities/boot-mode, and the second the driver BroadcomBCM2712StatusLight. Neither
        is part of PiUtilities, and the driver does not exist yet. Without arguments piconfig shows a
        menu for how macOS starts, if the script is there.

        get_...    prints the answer. Where it is a switch, 0 is on and 1 is off.
                   get_is_live is the other way round, as in raspi-config
        is_...     prints nothing: the exit status is 0 for yes and 1 for no
        batch      prints one line for each question, with its name before the answer

        get_pci tells whether the connector runs at generation 3 now, and get_spi whether any
        SPI bus of the header is free. If macOS keeps its settings in a flash chip on the header's
        SPI0, only bus 1 can be.

        do_boot_behaviour holds from the next start on. B1 is the text console, and B2 the same with
        the account that types this logged in without its password, for whoever is at the screen, the
        keyboard or the serial port. B3 is the desktop, and B4 the desktop with somebody logged in,
        which has its switch in System Settings, Users & Groups.
        do_boot_target is the same with B1 for the text console and B2 for the desktop. If the text
        console is set already, B1 leaves an automatic login there as it is.

        do_leds 0 lets the green light flash when a disk is busy, and 1 lets it do what it did before.
        It holds until macOS restarts. Pi Settings takes it over when it is open, and sets it again
        when it opens at login.

        Exit status:
           0    answered, or done
           1    the "no" of is_..., or do_... has failed; the reason is printed as an error
          64    wrong arguments
          69    there is no answer on this Mac, or not all could be done; the reason is printed as an error
          77    it needs sudo
         127    there is no such question

        Questions:

        """ + questions.map { "  \($0)\n" }.joined()

    func run(_ arguments: [String]) -> ToolResult {
        switch arguments.first {
        case nil, "help", "--help", "-h":
            return ToolResult(output: Self.usage)
        case "nonint" where arguments.count > 1 && Self.choices[arguments[1]] != nil:
            return choose(arguments[1], arguments.dropFirst(2).first ?? "")
        case "nonint" where arguments.count > 1 && arguments[1] == Self.lightChoice:
            return chooseLight(arguments.dropFirst(2).first ?? "")
        case "nonint" where arguments.count > 1:
            // More arguments than a question needs do no harm in raspi-config either.
            return result(of: arguments[1])
        case "batch" where arguments.count > 1:
            var all = ToolResult()
            for question in arguments.dropFirst() {
                let one = result(of: question)
                all.output += question + " " + (one.output.isEmpty ? "\n" : one.output.split(separator: "\n").joined(separator: " ") + "\n")
                all.error += one.error
                // The "no" of an is_… is an answer. It cannot be seen in a batch, and in raspi-config neither.
                if one.status > 1 { all.status = max(all.status, one.status) }
            }
            return all
        case "nonint", "batch":
            return ToolResult(error: "piconfig: which question? See piconfig --help\n", status: Self.wrongUsage)
        case let word?:
            return ToolResult(error: "piconfig: '\(word)' is not known. See piconfig --help\n", status: Self.wrongUsage)
        }
    }

    /// raspi-config's names for the ways to start. It looks at the first two letters only.
    static let choices: [String: [String: (mode: BootMode, isLoggedIn: Bool?)]] = [
        "do_boot_behaviour": ["B1": (.console, false), "B2": (.console, true), "B3": (.desktop, false), "B4": (.desktop, true)],
        "do_boot_target": ["B1": (.console, nil), "B2": (.desktop, nil)],
    ]
    static let lightChoice = "do_leds"
    static let needsRoot: Int32 = 77        // EX_NOPERM
    /// How a person gets in at the text console.
    static func aboutTheKeyboard(_ status: BootModeStatus) -> String {
        status.next == .unknown ? "macOS does not say how it will start"
            : !status.hasScreen ? "The text console does not come to the screen, because of the boot arguments: only to the serial port"
            : status.hasKeyboard ? "A keyboard on USB works at the text console, always with the US layout. Type your password as on a US keyboard, whatever is printed on yours: with a German one, y and z are swapped. Letters with dots or accents cannot be typed"
            : status.next == .set(.console) ? "As it is now, no keyboard will work at the text console after the next start. It would take SSH to log in"
            : "A keyboard does not work at the text console on this Raspberry Pi yet"
    }

    /// Why nobody is brought to the text console, and how those who have it get back. `nil` if nothing stands against it.
    static func refusal(_ status: BootModeStatus, _ concerns: [BootModeConcern]) -> [String]? {
        guard status.refusesConsole(concerns) else {
            return nil
        }
        let wayBack: [String] = switch status.next {
        case .set(.console): ["But the text console is set already. To get back: \(SystemBootMode.wayBack)"]
        case .set(.desktop): status.now == .console ? ["The desktop is set. It comes with a restart"] : []
        case .mixed, .unknown: ["But it is not clear how macOS will start. For the desktop: \(SystemBootMode.wayBack)"]
        }
        // Where nobody is brought anyway, SSH does not help.
        return [aboutTheKeyboard(status)] + concerns.filter { status.allowsConsole || $0.isObstacle(worksByHand: true) }.map(text) + ["So nothing was changed"] + wayBack
    }

    static func aboutTheLogin(_ user: String) -> String {
        "\(user) will be logged in without a password, for whoever is at the screen, the keyboard or the serial port, and after each logout too"
    }

    private static func aboutTheLoginThatStays(_ status: BootModeStatus?) -> [String] {
        status?.autologin.map { [aboutTheLogin($0)] } ?? []
    }

    static func text(_ concern: BootModeConcern) -> String {
        switch concern {
        case .noPassword: "This account has no password, and neither SSH nor the text console lets anybody in without one. Set one in System Settings, Users & Groups."
        case .noRemoteLogin: "Remote Login, which is SSH, is off. Turn it on in System Settings, General > Sharing."
        case .notAllowed: "Remote Login, which is SSH, is on, but not for this account. Add it in System Settings, General > Sharing."
        case .unknownUser: "Root started this, and nobody knows which account will log in. Start it with sudo from that account."
        case .fileVault: "FileVault is on, or macOS does not say that it is off. The text console is not tested with FileVault, and is not switched on with it."
        }
    }

    static func text(_ obstacle: BootModeStatus.Obstacle, _ next: BootModeStatus.Next) -> [String] {
        let why = obstacle == .missing ? "\(SystemBootMode.path) is missing" : "\(SystemBootMode.path) is not used, because not only root can change it"
        return next == .set(.desktop) ? [why] : [why, "The text console is set, at least in part. To get back, type these lines and restart:"] + byHand
            + ["If an automatic login was set there, it still works. These lines leave it in /etc/gettytab, and it works again if the text login is switched on"]
    }

    private static var byHand: [String] {
        SystemBootMode.wayBackByHand.split(separator: "\n").map(String.init) + (SystemBootMode.wayBackMayDoubleKeys ? ["If each key comes twice after that, restart once more"] : [])
    }

    /// After the command that brings the desktop back has failed itself.
    static func text(_ error: BootModeError, for mode: BootMode) -> [String] {
        guard case .failed = error, mode == .desktop else {
            return [text(error)]
        }
        return [text(error), "If it fails again, type these lines and restart:"] + byHand
    }

    static func text(_ error: BootModeError) -> String {
        switch error {
        case .cancelled: "Nothing was changed."
        case .needsRoot: "It needs sudo."
        case .failed(let why): why
        }
    }

    /// Who may do it the driver decides: root, and the user at the screen.
    private func chooseLight(_ word: String) -> ToolResult {
        guard let followsDisks = ["0": true, "1": false][word] else {
            return ToolResult(error: "piconfig: do_leds needs 0, to flash when a disk is busy, or 1\n", status: Self.wrongUsage)
        }
        do {
            try board.setStatusLight(followsDisks: followsDisks)
            return ToolResult()
        } catch .notPermitted {
            return ToolResult(error: "piconfig: it needs sudo: sudo piconfig nonint do_leds \(word)\n", status: Self.needsRoot)
        } catch .failed(let code) {
            return ToolResult(error: "piconfig: \(Self.explanation(of: .failed(code)))\n", status: 1)
        } catch {
            return ToolResult(error: "piconfig: do_leds is not here: \(Self.explanation(of: error))\n", status: Self.notHere)
        }
    }

    private func choose(_ name: String, _ word: String) -> ToolResult {
        func ends(_ status: Int32, _ lines: [String]) -> ToolResult {
            ToolResult(error: lines.map { "piconfig: \($0)\n" }.joined(), status: status)
        }
        guard let choice = Self.choices[name]?[String(word.prefix(2))] else {
            return ends(Self.wrongUsage, ["\(name) needs one of \(Self.choices[name]!.keys.sorted().joined(separator: ", "))"])
        }
        let status = bootMode.status()
        var notes: [String] = []
        if status == nil, choice.mode == .console {
            return ends(Self.notHere, ["\(name) is not here: \(SystemBootMode.path) is not installed"])
        }
        // Without the command, and with nothing left of it, macOS has its desktop anyway.
        if let status {
            let autologin = choice.mode == .console && choice.isLoggedIn == true ? user : nil
            // do_boot_target leaves the login as it is.
            let isSet = status.next == .set(choice.mode) && (choice.mode == .desktop || choice.isLoggedIn == nil || (choice.isLoggedIn == true) == (status.autologin != nil) && status.autologin == autologin)
            if let obstacle = status.obstacle, !isSet || choice.mode == .console {
                return ends(Self.notHere, Self.text(obstacle, status.next))
            }
            guard isSet || isRoot else {
                return ends(Self.needsRoot, ["it needs sudo: sudo piconfig nonint \(name) \(word)"])
            }
            if choice.mode == .console {
                let concerns = bootMode.concerns(for: user, triesPassword: !isSet)
                if let refusal = Self.refusal(status, concerns) {
                    return ends(Self.notHere, refusal + Self.aboutTheLoginThatStays(status))
                }
                notes = [Self.aboutTheKeyboard(status)] + ((isSet ? status.autologin : autologin).map { [Self.aboutTheLogin($0)] } ?? []) + concerns.map(Self.text) + ["To get back: \(SystemBootMode.wayBack)"]
            }
            if !isSet {
                do throws(BootModeError) {
                    try bootMode.set(choice.mode, autologin: autologin)
                } catch {
                    return ends(error == .needsRoot ? Self.needsRoot : 1, Self.text(error, for: choice.mode) + Self.aboutTheLoginThatStays(bootMode.status()))
                }
            }
        }
        // The desktop's own login is a thing for System Settings: it needs the password.
        if choice.mode == .desktop, let isLoggedIn = choice.isLoggedIn, mac.automaticLogin.map({ $0 != nil }) != isLoggedIn {
            guard mac.automaticLogin != nil else {
                return ends(Self.notHere, notes + ["the desktop is set. Whether somebody is logged in automatically cannot be read"])
            }
            return ends(Self.notHere, notes + ["the desktop is set, but not that \(isLoggedIn ? "somebody" : "nobody") is logged in automatically. The switch is in System Settings, Users & Groups"])
        }
        return ends(0, notes)
    }

    private func result(of question: String) -> ToolResult {
        switch answer(to: question) {
        case .text(let text): ToolResult(output: text + "\n")
        case .isOn(let isOn): ToolResult(output: isOn ? "0\n" : "1\n")
        case .isTrue(let isTrue): ToolResult(status: isTrue ? 0 : 1)
        case .notHere(let why): ToolResult(error: "piconfig: \(question) is not here: \(why)\n", status: Self.notHere)
        case nil: ToolResult(error: "piconfig: there is no question '\(question)'\n", status: Self.unknown)
        }
    }

    /// `nil` if raspi-config does not know the question either.
    func answer(to question: String) -> Answer? {
        switch question {
        case "get_hostname": return mac.hostName.map(Answer.text) ?? .notHere("this Mac has no name in the local network")
        case "get_ssh": return mac.isOn(.remoteLogin).map(Answer.isOn) ?? .notHere("macOS did not say whether Remote Login is on")
        case "get_vnc": return mac.isOn(.screenSharing).map(Answer.isOn) ?? .notHere("macOS did not say whether Screen Sharing is on")
        case "get_boot_cli": return start { mode, _ in .isOn(mode == .console) }
        case "get_autologin_cli": return start { mode, status in mode == .console ? Self.textLogin(status) : .isOn(false) }
        case "get_autologin_desktop": return automaticLogin
        // As in raspi-config: of the way in which it starts.
        case "get_autologin": return start { mode, status in mode == .console ? Self.textLogin(status) : automaticLogin }
        case "list_wlan_interfaces":
            guard let interfaces = mac.wifiInterfaces else {
                return .notHere("macOS did not list its network interfaces")
            }
            return interfaces.isEmpty ? .isTrue(true) : .text(interfaces.joined(separator: "\n"))
        case "get_i2c": return header { .isOn($0.hasFree(HeaderPorts.i2c, "I2C1")) }
        case "get_spi": return header { .isOn($0.hasFree(HeaderPorts.spi)) }
        case "get_serial_hw": return header { .isOn($0.ports.contains { Self.isFirstPort($0) && ($0.heldBack == nil || Self.isConsole($0)) }) }
        case "get_serial_cons": return header { .isOn($0.ports.contains { Self.isFirstPort($0) && Self.isConsole($0) }) }
        case "get_pci": return ask { () throws(BoardError) in try board.pcieLink().map { .isOn($0.generation == 3) } ?? .notHere("the driver has not said how fast the PCI Express connector runs") }
        case "get_usb_current":
            return ask { () throws(BoardError) in FirmwareResponse.usbMaxCurrent(try board.response(to: .usbMaxCurrent)).map(Answer.isOn) ?? .notHere("the firmware gave no answer that makes sense") }
        // raspi-config's 1 is a light that is always on. Here it does what it did before.
        case "get_leds": return ask { () throws(BoardError) in .isOn(try board.statusLight().isOn) }
        case "get_pi_type": return .text(isRaspberryPi ? isPi5 ? "5" : "-1" : "-1")
        case "get_is_live": return .text("0")
        case "is_live": return .isTrue(false)
        case "is_pi": return .isTrue(isRaspberryPi)
        case "is_64bit": return .isTrue(true)
        // raspi-config asks for no more than the processor either.
        case "is_pifive", "has_nvme", "gpu_has_mmu": return .isTrue(isPi5)
        case "is_pione", "is_pitwo", "is_pithree", "is_pifour", "is_pizero", "is_cmfour": return .isTrue(false)      // macOS runs on none of them
        case "is_cmfive": return model { $0 == .computeModule5 || $0 == .computeModule5Lite }
        case "is_pi500", "is_pihundred": return model { $0 == .pi500 }
        default:
            if let why = Self.leftOut[question] {
                return .notHere(why)
            }
            guard ["do_", "set_", "clear_", "enable_", "disable_"].contains(where: question.hasPrefix) else {
                return nil
            }
            if Self.choices[question] != nil || question == Self.lightChoice {
                return .notHere("batch only asks questions. It works with nonint")
            }
            return .notHere("this command does not change that" + (Self.switches[question].map { ". The switch is in System Settings, " + $0 } ?? ""))
        }
    }

    private var automaticLogin: Answer {
        mac.automaticLogin.map { .isOn($0 != nil) } ?? .notHere("the login window's settings cannot be read")
    }

    private static func textLogin(_ status: BootModeStatus?) -> Answer {
        status?.obstacle == nil ? .isOn(status?.autologin != nil) : .notHere("\(SystemBootMode.path) cannot be asked")
    }

    /// Without the command macOS starts its desktop.
    private func start(_ answer: (BootMode, BootModeStatus?) -> Answer) -> Answer {
        let status = bootMode.status()
        return switch status?.next {
        case nil: answer(.desktop, status)
        case .set(let mode): answer(mode, status)
        case .mixed: .notHere("only a part of how macOS starts is set. do_boot_behaviour sets it anew")
        case .unknown: .notHere("macOS did not say how it will start")
        }
    }

    private static func isFirstPort(_ port: HeaderPorts.Port) -> Bool {
        port.kind == HeaderPorts.serial && port.name == "Serial0"
    }

    private static func isConsole(_ port: HeaderPorts.Port) -> Bool {
        port.heldBack?.contains("console") == true
    }

    private var modelIdentifier: String { (try? board.identity().modelIdentifier) ?? "" }
    private var isRaspberryPi: Bool { modelIdentifier.hasPrefix("RaspberryPi") }
    /// The family, as in raspi-config: with the Compute Module 5 and Raspberry Pi 500.
    private var isPi5: Bool { modelIdentifier.hasPrefix("RaspberryPi5,") }

    /// Which board of the family it is only the firmware knows.
    private func model(_ matches: (BoardRevision.Model) -> Bool) -> Answer {
        guard isRaspberryPi else {
            return .isTrue(false)
        }
        return ask { () throws(BoardError) in
            var identity = try board.identity()
            try board.complete(&identity)
            return identity.revision?.model.map { .isTrue(matches($0)) } ?? .notHere("the firmware did not say which board this is")
        }
    }

    private func header(_ answer: (HeaderPorts) -> Answer) -> Answer {
        guard isRaspberryPi else {
            return .notHere("this Mac is not a Raspberry Pi")
        }
        return mac.header.map(answer) ?? .notHere("the driver for the header's pins is not loaded")
    }

    private func ask(_ question: () throws(BoardError) -> Answer) -> Answer {
        do {
            return try question()
        } catch {
            return .notHere(Self.explanation(of: error))
        }
    }

    private static func explanation(of error: BoardError) -> String {
        switch error {
        case .notRaspberryPi: "this Mac is not a Raspberry Pi"
        // This one leaves again if nobody answers at the connector.
        case .driverMissing(SystemBoard.pcieDriver): "nothing is connected to the PCI Express connector, or the driver \(SystemBoard.pcieDriver) is not loaded"
        case .driverMissing(let name): "the driver \(name) is not loaded"
        case .timeout: "the firmware did not answer"
        case .unsupported: "the firmware does not know this"
        case .notPermitted: "only root and the user at the screen may ask the driver"
        case .failed(let code): "the driver reported error 0x" + String(UInt32(bitPattern: code), radix: 16)
        }
    }
}
