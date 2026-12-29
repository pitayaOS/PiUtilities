// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import PiKit
import Testing

struct BootloaderTests {
    private func reading(_ lines: String..., isCut: Bool = false, date: String? = nil) -> BootloaderReading {
        BootloaderReading(settings: BootloaderSettings(text: lines.joined(separator: "\n"), isCut: isCut), date: date)
    }

    /// Common orders, such as those that raspi-config sets, and unusual ones.
    @Test func order() {
        #expect(BootOrder(code: 0xf461).steps == [.sdCard, .nvme, .usbDrive, .restart])
        #expect(BootOrder(code: 0xf146).tried == [.nvme, .usbDrive, .sdCard])
        #expect(BootOrder(code: 0xf416).tried == [.nvme, .sdCard, .usbDrive])
        #expect(BootOrder(code: 0xf461).startsAgain && !BootOrder(code: 0x461).startsAgain && !BootOrder(code: 0xe41).startsAgain)
        #expect(BootOrder(code: 0xf4e1).tried == [.sdCard] && !BootOrder(code: 0xf4e1).startsAgain, "what comes after a stop is never reached")
        #expect(BootOrder(code: 0xf85).tried == [.unknown(5), .unknown(8)] && BootOrder(code: 0).steps == [.unknown(0)])
        #expect(BootOrder(code: 0xffffffff).steps.count == 8)
        #expect(BootOrder(text: "0xF461")?.code == 0xf461 && BootOrder(text: "62561")?.code == 0xf461)
        for text in ["", "0x", "nvme", "0x1f4614614", "-1", "0xf4 61"] { #expect(BootOrder(text: text) == nil, "\(text)") }
    }

    @Test func values() {
        let settings = BootloaderSettings(text: "BOOT_UART=1\n# BOOT_ORDER=0xf1\n\n[all]\n BOOT_ORDER = 0xf41 \nBOOT_ORDER=0xf461\r\nMAC_ADDRESS=hidden\n[none]\nPSU_MAX_CURRENT=5000\n[gpio8=0]\nPARTITION=2\n[config.txt]\nHDMI_DELAY=0")
        #expect(settings.value(of: "BOOT_UART") == .text("1") && settings.value(of: "BOOT_ORDER") == .text("0xf461"), "the last one counts")
        #expect(settings.value(of: "MAC_ADDRESS") == .hidden && settings.value(of: "PARTITION") == .unclear)
        #expect(settings.value(of: "PSU_MAX_CURRENT") == .missing && settings.value(of: "HDMI_DELAY") == .missing && settings.value(of: "BOOT") == .missing)
        #expect(BootloaderSettings(text: "PARTITION=1\n[hidden]\nPARTITION=2").value(of: "PARTITION") == .unclear)
    }

    /// What comes behind the cut could say anything, so nothing is taken for certain.
    @Test func cut() {
        let cut = reading("[all]", "BOOT_ORDER=0xf461", isCut: true, date: "2026-11-29")
        #expect(cut.order == nil && cut.networkInstall(on: .pi5) == nil && cut.turnsPowerOff(on: .pi5) == nil && cut.warnings(on: .pi5, startDrive: .nvme).isEmpty)
    }

    /// Without the line there is no NVMe in the order, though the images that Raspberry Pi hands out have a line with it.
    @Test func standardOrder() {
        #expect(reading("").order == .standard && reading("").isOrderStandard && !BootOrder.standard.tried.contains(.nvme))
        #expect(reading("BOOT_ORDER=what").order == nil && !reading("BOOT_ORDER=0xf41").isOrderStandard)
    }

    @Test func networkInstall() {
        #expect(reading("NET_INSTALL_AT_POWER_ON=1", "NET_INSTALL_ENABLED=0").networkInstall(on: .pi5) == .atPowerOn, "it overrides the other")
        #expect(reading("").networkInstall(on: .pi5) == .withShiftKey && reading("").networkInstall(on: .computeModule5) == .off)
        #expect(reading("NET_INSTALL_ENABLED=0").networkInstall(on: .pi5) == .off && reading("NET_INSTALL_ENABLED=1").networkInstall(on: nil) == .withShiftKey)
        #expect(reading("NET_INSTALL_AT_POWER_ON=1", "DISABLE_HDMI=1").networkInstall(on: .pi5) == .off)
        #expect(reading("NET_INSTALL_KEYBOARD_WAIT=0").networkInstall(on: .pi5) == .withoutSystem && reading("NET_INSTALL_KEYBOARD_WAIT=750").networkInstall(on: .pi5) == .withShiftKey)
        #expect(reading("NET_INSTALL_KEYBOARD_WAIT=0", "BOOT_ORDER=0xf1").networkInstall(on: .pi5) == .off && reading("NET_INSTALL_KEYBOARD_WAIT=0", "BOOT_ORDER=hidden").networkInstall(on: .pi5) == nil)
        #expect(reading("").networkInstall(on: nil) == nil && reading("NET_INSTALL_ENABLED=hidden").networkInstall(on: .pi5) == nil)
    }

    @Test func shutdown() {
        #expect(reading("").turnsPowerOff(on: .pi5) == false && reading("").turnsPowerOff(on: .pi500) == true && reading("").turnsPowerOff(on: .computeModule5Lite) == true)
        #expect(reading("POWER_OFF_ON_HALT=1").turnsPowerOff(on: .pi5) == true && reading("POWER_OFF_ON_HALT=0").turnsPowerOff(on: .pi500) == false)
        #expect(reading("POWER_OFF_ON_HALT=1", "WAKE_ON_GPIO=1").turnsPowerOff(on: .pi5) == nil && reading("").turnsPowerOff(on: nil) == nil)
    }

    @Test func warnings() {
        func warnings(_ lines: String, _ drive: BootOrder.Step? = .nvme, date: String? = nil) -> [BootloaderReading.Warning] { reading(lines, date: date).warnings(on: .pi5, startDrive: drive) }
        #expect(warnings("BOOT_ORDER=0xf461").isEmpty && warnings("BOOT_ORDER=0xf21", nil).isEmpty)
        #expect(warnings("BOOT_ORDER=0xf21") == [.startDriveIsMissing(.nvme)] && warnings("") == [.startDriveIsMissing(.nvme)])
        #expect(warnings("BOOT_ORDER=0x461") == [.mayNotStartOver] && warnings("BOOT_ORDER=0xe461") == [.mayNotStartOver])
        #expect(warnings("BOOT_ORDER=0x61\nSD_BOOT_MAX_RETRIES=-1") == [.triesForEver(.sdCard)], "one that never ends does not stop either")
        #expect(warnings("BOOT_ORDER=0xf1\nSD_BOOT_MAX_RETRIES=-1", .sdCard).isEmpty, "nothing comes after it")
        #expect(warnings("BOOT_ORDER=0xf431", .usbDrive) == [.triesForEver(.usbDevice)] && warnings("BOOT_ORDER=0x341", .sdCard).isEmpty)
        #expect(warnings("BOOT_ORDER=0xf461", .usbDevice).isEmpty, "a jumper chooses it")
        #expect(warnings("BOOT_ORDER=0xf461\nSD_BOOT_MAX_RETRIES=-1\nNET_BOOT_MAX_RETRIES=-1") == [.triesForEver(.sdCard)], "the network is not in the order")
        #expect(warnings("BOOT_ORDER=0xf6\nPOWER_OFF_ON_HALT=1\nWAIT_FOR_POWER_BUTTON=1") == [.staysOffAfterPowerCut])
        #expect(warnings("BOOT_ORDER=0xf6\nPOWER_OFF_ON_HALT=1\nWAIT_FOR_POWER_BUTTON=1\nWAKE_ON_GPIO=1") == [.staysOffAfterPowerCut])
        #expect(warnings("BOOT_ORDER=0xf6\nWAIT_FOR_POWER_BUTTON=1").isEmpty)
        #expect(warnings("BOOT_ORDER=0xf461", date: "2026-11-29") == [.canHang] && warnings("BOOT_ORDER=0xf1", .sdCard, date: "2026-11-29").isEmpty)
    }

    @Test func version() {
        #expect(BootloaderReading(config: "", isCut: false, version: "2026/12/02 07:14:07\nversion 8f766213 (release)").date == "2026-12-02")
        for text in [nil, "", "error=1 error_msg=\"Command not registered\"", "2026/12"] { #expect(BootloaderReading(config: "", isCut: false, version: text).date == nil) }
    }

    @Test func startRecord() {
        #expect(StartRecord(properties: ["boot-mode": Data([0, 0, 0, 6])], fields: nil).drive == .nvme && StartRecord(properties: ["boot-mode": Data([0, 0, 0, 1])], fields: nil).drive == .sdCard)
        for data in [Data([6, 0, 0, 0]), Data([6]), Data(), Data([0, 0, 0, 15]), Data([0, 0, 0, 0])] { #expect(StartRecord(properties: ["boot-mode": data], fields: nil).drive == nil) }
        #expect(StartRecord(properties: [:], fields: nil).drive == nil)
    }

    /// `false` lets a card be written, so everything that is not a clear no from both witnesses has to be something else.
    @Test func secureBoot() {
        // As a Pi 5 has it that was started from its card. The text for the version is made up.
        let started = ["name": Data("bootloader\0".utf8), "boot-mode": Data([0, 0, 0, 1]), "partition": Data([0, 0, 0, 1]), "build-timestamp": Data([0x6a, 0x01, 0xbb, 0x62]),
                      "update-timestamp": Data(count: 4), "version": Data((String(repeating: "0", count: 40) + "\0").utf8)]
        #expect(StartRecord(properties: started, fields: nil) == StartRecord(drive: .sdCard, usesSecureBoot: nil))

        let all = "boot-mode,partition,signed,build-timestamp,update-timestamp,version,boot_img_sha256"
        func secure(_ changes: [String: Data] = [:], fields: String? = all + "\0") -> Bool? {
            var properties = started
            for (name, value) in changes { properties[name] = value }
            return StartRecord(properties: properties, fields: fields.map { Data($0.utf8) }).usesSecureBoot
        }
        #expect(secure() == false && secure(fields: all) == false && secure(["signed": Data(count: 4)]) == false)
        // The loader does not say that it has looked for one of the two.
        for fields in [nil, "", "\0", "signed\0", "boot_img_sha256\0", "unsigned,boot_img_sha256\0", "signed,boot_img\0", "signed;boot_img_sha256\0", "signed\0,boot_img_sha256\0"] {
            #expect(secure(fields: fields) == nil, "\(fields ?? "none")")
        }
        // One of them says yes, whatever else is missing.
        for signed in [[0, 0, 0, 1], [0, 0, 0, 8], [0x80, 0, 0, 0]] as [[UInt8]] { #expect(secure(["signed": Data(signed)]) == true && secure(["signed": Data(signed)], fields: nil) == true) }
        for image in [Data(count: 32), Data("0a".utf8), Data()] { #expect(secure(["boot_img_sha256": image]) == true && secure(["boot_img_sha256": image, "signed": Data(count: 4)], fields: nil) == true) }
        // Something is wrong with it, or the bootloader is too old to name its image: that of 2025-01-22 is the first.
        for signed in [Data(), Data([0]), Data(count: 5)] { #expect(secure(["signed": signed]) == nil) }
        #expect(secure(["build-timestamp": Data([0x67, 0x90, 0x38, 0xf2])]) == nil && secure(["build-timestamp": Data([0x67, 0x90, 0x38, 0xf3])]) == false)
        #expect(StartRecord(properties: started.filter { $0.key != "build-timestamp" }, fields: Data(all.utf8)).usesSecureBoot == nil && secure(["build-timestamp": Data([0x6a])]) == nil)
        #expect(StartRecord(properties: [:], fields: Data(all.utf8)) == StartRecord(drive: nil), "no node")
    }

    /// What the driver really hands over: a line that it keeps back may be the setting itself, such as "BOOT_ORDER = 0xf416".
    @Test func linesThatAreHidden() {
        func reading(_ text: String) -> BootloaderReading { BootloaderReading(config: text, isCut: false, version: nil) }
        for text in ["hidden", "[all]\nBOOT_UART=1\nhidden", "BOOT_ORDER=0xf461\nhidden", "[hidden]\nhidden", "[pi5]\nhidden\n[all]"] {
            #expect(reading(text).order == nil && reading(text).warnings(on: .pi5, startDrive: .nvme).isEmpty, "\(text)")
        }
        #expect(reading("hidden\nBOOT_ORDER=0xf416").order == BootOrder(code: 0xf416) && reading("[none]\nhidden\n[all]\nBOOT_UART=1").order == .standard)
        #expect(reading("SOMETHING=hidden").order == .standard && reading("BOOT_UART=1\n[config.txt]\nhidden").order == .standard)
    }

    @Test func hexadecimalNumbers() {
        func reading(_ text: String) -> BootloaderReading { BootloaderReading(config: text, isCut: false, version: nil) }
        #expect(reading("POWER_OFF_ON_HALT=0x1").turnsPowerOff(on: .pi5) == true && reading("POWER_OFF_ON_HALT=0x0").turnsPowerOff(on: .computeModule5) == false)
        #expect(reading("POWER_OFF_ON_HALT=1\nWAIT_FOR_POWER_BUTTON=0x1").warnings(on: .pi5, startDrive: nil) == [.staysOffAfterPowerCut])
        #expect(reading("BOOT_ORDER=0xf461\nSD_BOOT_MAX_RETRIES=0xffffffff").warnings(on: .pi5, startDrive: .nvme) == [.triesForEver(.sdCard)])
        #expect(reading("POWER_OFF_ON_HALT=0x").turnsPowerOff(on: .pi5) == nil && reading("POWER_OFF_ON_HALT=0x100000000").turnsPowerOff(on: .pi5) == nil)
    }

    /// Without the driver there is no page. MailboxTests has what an older one says.
    @Test func withoutTheDriver() {
        #expect(throws: BoardError.driverMissing(SystemBoard.mailboxDriver)) { try SystemBoard(model: "RaspberryPi5,1").bootloader() }
        #expect(throws: BoardError.notRaspberryPi) { try SystemBoard(model: "Mac16,1").bootloader() }
        #expect(SystemBoard(model: "Mac16,1").startRecord().drive == nil)
    }
}
