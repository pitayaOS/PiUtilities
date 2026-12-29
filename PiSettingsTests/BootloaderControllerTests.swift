// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiKit
import Testing

struct BootloaderControllerTests {
    private let settings = "[all]\nBOOT_UART=1\nBOOT_ORDER=0xf461\nNET_INSTALL_AT_POWER_ON=1"
    private let pi = BootloaderChange.Circumstances(model: .pi5, startDrive: .nvme, usesSecureBoot: nil)
    private let editor = SimulatedBootloaderEditor(), defaults = TestDefaults()

    private func reading(_ text: String? = nil, date: String = "2026-12-02", isOpen: Bool = true) -> BootloaderReading {
        BootloaderReading(config: text ?? settings, isCut: false, isOpen: isOpen, version: date.replacing("-", with: "/") + " 07:14:07\nversion 8f766213 (release)")
    }

    private func open(started: Int = 100) -> BootloaderController { BootloaderController(editor: editor, defaults: defaults.values, started: started) }
    private func order(_ drives: BootOrder.Step...) throws -> BootloaderChange { .startFrom(try #require(BootloaderChange.Order(drives))) }

    /// NVMe before the others, and what is shown before the restart and after it.
    @Test func startOrder() async throws {
        let wanted = settings.replacing("0xf461", with: "0xf416") + "\n"
        var controller = open()
        await controller.change(try order(.nvme, .sdCard, .usbDrive), of: reading(), on: pi)
        #expect(editor.calls == ["order 0xf416"] && controller.next(reading()).settings.text == wanted && controller.isWaiting && !controller.isLocked && controller.next(reading()).order == BootOrder(code: 0xf416))
        // One more change goes on top of the first.
        await controller.change(.networkInstall(atPowerOn: false), of: reading(), on: pi)
        let both = wanted.replacing("POWER_ON=1", with: "POWER_ON=0") + "NET_INSTALL_ENABLED=1\n"
        #expect(editor.calls.last == "network-install 0")
        let last = controller.next(reading()).settings.text
        #expect(last == both || last == wanted.replacing("POWER_ON=1", with: "POWER_ON=0"))
        // The app is opened again, before the restart and after it.
        controller = open()
        controller.compare(with: reading())
        #expect(controller.outcome == .waiting)
        controller = open(started: 200)
        #expect(controller.outcome == nil && !controller.isWaiting && controller.next(reading()) == reading())
        controller.compare(with: reading(last))
        #expect(controller.request == nil && open(started: 300).request == nil, "done, and nothing more to say")
    }

    /// Somebody has a comment and an address in there. The page shows what it may, and root changes one line.
    @Test func hiddenLines() async throws {
        func hidden(_ order: String) -> BootloaderReading {
            var reading = reading("#hidden\nTFTP_IP=hidden\nBOOT_ORDER=\(order)", isOpen: false)
            reading.canBeChanged = true
            return reading
        }
        await open().change(try order(.nvme, .sdCard, .usbDrive), of: hidden("0xf461"), on: pi)
        #expect(editor.calls == ["order 0xf416"])
        let controller = open(started: 200)
        controller.compare(with: hidden("0xf416"))
        #expect(controller.request == nil, "what the driver shows after the restart is what was expected")
    }

    @Test func notTaken() async throws {
        await open().change(try order(.nvme, .sdCard, .usbDrive), of: reading(), on: pi)
        var controller = open(started: 200)
        controller.compare(with: reading())
        #expect(controller.outcome == .notDone)
        controller = open(started: 200)
        controller.compare(with: reading("BOOT_ORDER=0xf1"))
        #expect(controller.outcome == .different)
        controller.forget()
        #expect(open(started: 200).request == nil)
    }

    @Test func commandsOfAnotherVersion() {
        let controller = open()
        #expect(controller.isAvailable && !controller.hasOtherCommands)
        editor.hasOtherCommands = true
        #expect(!controller.isAvailable && controller.hasOtherCommands)
    }

    @Test func undo() async throws {
        let controller = open()
        await controller.change(try order(.nvme, .sdCard, .usbDrive), of: reading(), on: pi)
        await controller.cancel()
        #expect(editor.calls.last == "cancel" && !controller.isWaiting && controller.next(reading()) == reading())
        // The old order chosen by hand is an undo, too.
        await controller.change(try order(.nvme, .sdCard, .usbDrive), of: reading(), on: pi)
        await controller.change(try order(.sdCard, .nvme, .usbDrive), of: reading(), on: pi)
        #expect(editor.calls.last == "cancel" && !controller.isWaiting)
    }

    @Test func nothingIsWritten() async throws {
        let controller = open(), change = try order(.nvme, .sdCard, .usbDrive)
        await controller.change(change, of: reading(isOpen: false), on: pi)
        #expect(controller.failure != nil && editor.calls.isEmpty, "root could not read them either")
        await controller.change(change, of: reading("BOOT_ORDER=0xf461\n[gpio4=1]\nX=1"), on: pi)
        #expect(controller.failure?.contains("rpi-eeprom-config") == true)
        await controller.change(try order(.sdCard, .nvme, .usbDrive), of: reading(), on: pi)
        #expect(controller.failure == nil && editor.calls.isEmpty, "it is so already")
        // The person takes the password's question away, or it goes wrong.
        editor.error = .cancelled
        await controller.change(change, of: reading(), on: pi)
        #expect(controller.failure == nil && !controller.isWaiting && !controller.isWorking)
        editor.error = .failed("no room")
        await controller.change(change, of: reading(), on: pi)
        #expect(controller.failure == "no room" && !controller.isWaiting && open().request == nil)
    }

    @Test func newVersion() async throws {
        let controller = open()
        await controller.look(from: reading())
        #expect(controller.check == .current)
        editor.newest = nil
        await controller.look(from: reading())
        #expect(controller.check == .noAnswer)
        editor.newest = "2027-01-08"
        await controller.look(from: reading())
        #expect(controller.check == .newer("2027-01-08") && editor.calls.isEmpty, "looking changes nothing")
        await controller.update(to: "2027-01-08", from: reading())
        #expect(editor.calls == ["update"] && controller.isWaiting && controller.isLocked)
        await controller.change(try order(.nvme, .sdCard, .usbDrive), of: reading(), on: pi)
        #expect(editor.calls == ["update"], "the update would be lost")
        var after = open(started: 200)
        after.compare(with: reading(date: "2027-01-08"))
        #expect(after.request == nil)
        after = open(started: 200)
        #expect(after.request == nil)
    }
}
