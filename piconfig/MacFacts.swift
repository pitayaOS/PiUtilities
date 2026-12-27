// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import IOKit
import PiKit
import SystemConfiguration

/// What macOS itself knows, apart from the board. `nil` is always "cannot be told", never "off".
protocol MacSource {
    /// The name in the local network, without `.local`.
    var hostName: String? { get }
    /// The user who is logged in at the start without a password, or `.some(nil)` if there is none.
    var automaticLogin: String?? { get }
    var wifiInterfaces: [String]? { get }
    /// Whether macOS starts this service when somebody asks for it.
    func isOn(_ service: SharingService) -> Bool?
    /// The buses and serial ports of the header, or `nil` without its driver.
    var header: HeaderPorts? { get }
}

/// The buses and serial ports that the header's driver offers.
struct HeaderPorts: Equatable {
    // As in PiHeader/HeaderCalls.h. A test compares them.
    static let driver = "RP1GPIO", i2c = "RP1I2C", spi = "RP1SPIBus", serial = "RP1Serial"
    static let nameProperty = "HeaderName", heldBackProperty = "HeldBack"

    struct Port: Equatable {
        /// The class of its service.
        var kind: String
        var name: String
        /// Who else has it, if somebody has.
        var heldBack: String?
    }

    var ports: [Port] = []

    func hasFree(_ kind: String, _ name: String? = nil) -> Bool {
        ports.contains { $0.kind == kind && $0.heldBack == nil && (name == nil || $0.name == name) }
    }
}

struct SystemMac: MacSource {
    /// The account of who started this, also with sudo. From a root shell or a job of root: who is logged in at the screen. `nil` if that is root too, or nobody.
    static var person: String? {
        let names = [ProcessInfo.processInfo.environment["SUDO_USER"], NSUserName(), SCDynamicStoreCopyConsoleUser(nil, nil, nil) as String?]
        return names.compactMap(\.self).first { !["", "root", "loginwindow"].contains($0) }
    }

    var hostName: String? { SCDynamicStoreCopyLocalHostName(nil) as String? }

    var automaticLogin: String?? {
        let url = URL(filePath: "/Library/Preferences/com.apple.loginwindow.plist")
        guard let data = try? Data(contentsOf: url), let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        // The password is in the other file. Without it the login window asks for one.
        return .some(Self.automaticLogin(user: values["autoLoginUser"] as? String, hasPassword: FileManager.default.fileExists(atPath: "/etc/kcpassword")))
    }

    static func automaticLogin(user: String?, hasPassword: Bool) -> String? {
        hasPassword && user?.isEmpty == false ? user : nil
    }

    var wifiInterfaces: [String]? {
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else {
            return nil
        }
        return all.filter { SCNetworkInterfaceGetInterfaceType($0) == kSCNetworkInterfaceTypeIEEE80211 }.compactMap { SCNetworkInterfaceGetBSDName($0) as String? }
    }

    func isOn(_ service: SharingService) -> Bool? { service.isOn }

    var header: HeaderPorts? {
        guard !services(HeaderPorts.driver).isEmpty else {
            return nil
        }
        var header = HeaderPorts()
        for kind in [HeaderPorts.i2c, HeaderPorts.spi, HeaderPorts.serial] {
            for properties in services(kind) {
                if let name = properties[HeaderPorts.nameProperty] as? String {
                    header.ports.append(.init(kind: kind, name: name, heldBack: properties[HeaderPorts.heldBackProperty] as? String))
                }
            }
        }
        return header
    }

    /// The properties of every service of a class.
    private func services(_ name: String) -> [[String: Any]] {
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var all: [[String: Any]] = []
        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            var properties: Unmanaged<CFMutableDictionary>?
            let result = IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0)
            all.append(result == KERN_SUCCESS ? properties?.takeRetainedValue() as? [String: Any] ?? [:] : [:])
        }
        return all
    }
}

#if DEBUG
/// For the tests, and for work on a Mac.
struct SimulatedMac: MacSource {
    var hostName: String? = "raspberrypi"
    var automaticLogin: String?? = .some(nil)
    var wifiInterfaces: [String]? = ["en0"]
    var on: [SharingService: Bool] = [.remoteLogin: true, .screenSharing: false]
    var header: HeaderPorts? = HeaderPorts(ports: [
        .init(kind: HeaderPorts.i2c, name: "I2C1"),
        .init(kind: HeaderPorts.spi, name: "SPI0", heldBack: "NVRAM flash"),
        .init(kind: HeaderPorts.serial, name: "Serial0", heldBack: "the kernel's console"),
        .init(kind: HeaderPorts.serial, name: "Serial4"),
    ])

    func isOn(_ service: SharingService) -> Bool? { on[service] }
}
#endif
