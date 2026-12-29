// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import AppKit
import Carbon
import CryptoKit
import Testing

@MainActor struct QuitTests {
    @Test func whoAsks() {
        #expect(QuitRequest(event: nil) == .menu)
        #expect(QuitRequest(bundleOfSender: "com.apple.dock", hasReason: false) == .dock)
        for sender in [nil, "com.apple.loginwindow", "com.apple.ActivityMonitor", "com.apple.installer"] {
            #expect(QuitRequest(bundleOfSender: sender, hasReason: false) == .other)
        }
    }

    /// Whoever sends it: with a reason it is a log-out, a restart or a shutdown.
    @Test(arguments: [kAEQuitAll, kAEShutDown, kAERestart, kAEReallyLogOut]) func neverInTheWayOfALogOut(reason: OSType) {
        for sender in ["com.apple.dock", "com.apple.loginwindow"] {
            #expect(QuitRequest(bundleOfSender: sender, hasReason: true) == .other)
        }
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication), targetDescriptor: nil,
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        #expect(QuitRequest(event: event) == .other)
        event.setAttribute(NSAppleEventDescriptor(enumCode: reason), forKeyword: AEKeyword(kAEQuitReason))
        #expect(QuitRequest(event: event) == .other)
    }

    @Test func whatStays() {
        for request in [QuitRequest.menu, .dock] {
            #expect(request.closesOnlyWindow(isIconShown: true) && !request.closesOnlyWindow(isIconShown: false))
        }
        for request in [QuitRequest.icon, .other] {
            #expect(!request.closesOnlyWindow(isIconShown: true) && !request.closesOnlyWindow(isIconShown: false))
        }
    }

    @Test func atLoginOnlyTheIcon() {
        func opened(_ id: Int = Int(kAEOpenApplication), of group: Int = Int(kCoreEventClass), by reason: OSType?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(group), eventID: AEEventID(id), targetDescriptor: nil,
                                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let reason { event.setParam(NSAppleEventDescriptor(enumCode: reason), forKeyword: AEKeyword(keyAEPropData)) }
            return event
        }
        #expect(MenuBarIcon.isLogin(opened(by: OSType(keyAELaunchedAsLogInItem))))
        #expect(!MenuBarIcon.isLogin(opened(by: nil)))
        #expect(!MenuBarIcon.isLogin(opened(by: OSType(keyAELaunchedAsServiceItem))))
        #expect(!MenuBarIcon.isLogin(opened(Int(kAEReopenApplication), by: OSType(keyAELaunchedAsLogInItem))))
        #expect(!MenuBarIcon.isLogin(opened(of: Int(kAEMiscStandards), by: OSType(keyAELaunchedAsLogInItem))))
        #expect(!MenuBarIcon.isLogin(nil))
    }

    @Test func theIconIsRemembered() {
        let defaults = TestDefaults()
        let icon = MenuBarIcon(defaults: defaults.values)
        #expect(icon.isShown)
        icon.isShown = false
        #expect(!MenuBarIcon(defaults: defaults.values).isShown)
        icon.isShown = true
        #expect(MenuBarIcon(defaults: defaults.values).isShown)
    }

    /// The sentence is there in the first start of macOS with the app, however often the app is opened, and never again.
    @Test func thePictureWaitsForOneRestart() {
        let defaults = TestDefaults()
        #expect(!ModelPicture.waitsForRestart(start: nil, type: "1", defaults: defaults.values))
        for (start, type, waits) in [("A", "1", true), ("A", "1", true), ("B", "1", false), ("B", "2", true), ("B", "2", true), ("C", "2", false), ("C", "1", false)] {
            #expect(ModelPicture.waitsForRestart(start: start, type: type, defaults: defaults.values) == waits)
        }
    }

    @Test func noPictureNoRestart() {
        let defaults = TestDefaults()
        #expect(!ModelPicture.waitsForRestart(start: "a", type: nil, defaults: defaults.values))
    }

    /// Each board finds the type with its own picture. macOS keeps a picture by the type's name, so on a Mac that knows the old one a new picture under the old name is never seen.
    @Test(arguments: [("RaspberryPi5,1", "single-board-computer-3", "SingleBoardComputer.icns"), ("RaspberryPi5,2", "compute-module-1", "ComputeModule.icns"),
                      ("RaspberryPi5,5", "compute-module-1", "ComputeModule.icns"), ("RaspberryPi5,3", "keyboard-computer-1", "KeyboardComputer.icns"),
                      ("RaspberryPi5,4", "keyboard-computer-lit-1", "KeyboardComputerLit.icns"),
                      ("VirtualMac2,1", "single-board-computer-3", "SingleBoardComputer.icns")])
    func everyBoardHasItsPicture(model: String, name: String, file: String) throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "PiSettings")
        let info = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: folder.appending(path: "Info.plist")), format: nil) as? [String: Any])
        let types = try #require(info["UTExportedTypeDeclarations"] as? [[String: Any]])
        let type = try #require(ModelPicture.type(for: model, in: types))
        #expect(type == "io.xcr.PiSettings." + name && ModelPicture.type(for: "RaspberryPi5,9", in: types) == nil)
        let own = try #require(types.first { $0["UTTypeIdentifier"] as? String == type })
        #expect((own["UTTypeIcons"] as? [String: Any])?["UTTypeIconFile"] as? String == file && own["UTTypeConformsTo"] as? [String] == ["com.apple.mac"])
        // It names the board. macOS can take the word for the name of a new Mac: "Anna's Raspberry Pi".
        #expect(own["UTTypeDescription"] as? String == "Raspberry Pi")
        // A new picture: a new line here, never a changed one.
        let pictures = ["single-board-computer-2": "0c3e9264", "single-board-computer-3": "e71a36da", "compute-module-1": "481e0ce5",
                        "keyboard-computer-1": "26b585ec", "keyboard-computer-lit-1": "572a1404"]
        let picture = SHA256.hash(data: try Data(contentsOf: folder.appending(path: file))).prefix(4).map { String(format: "%02x", $0) }.joined()
        #expect(pictures[name] == picture)
    }
}
