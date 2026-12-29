// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation

/// Which bootloader it is. An image names the same two things as the running bootloader's answer to `bootloader_version`.
public struct BootloaderVersion: Hashable, Sendable {
    /// Seconds since 1970.
    public var buildTime: Int
    /// The first eight digits.
    public var hash: String

    init(buildTime: Int, hash: String) {
        self.buildTime = buildTime
        self.hash = hash
    }

    /// From lines such as `version 8f766213… (release)` and `timestamp 1796195647`.
    public init?(answer: String) {
        var values: [Substring: Substring] = [:]
        for line in answer.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            if words.count >= 2, values.updateValue(words[1], forKey: words[0]) != nil {
                return nil
            }
        }
        guard let time = values["timestamp"].flatMap({ Int($0) }), let hash = values["version"]?.prefix(8), hash.wholeMatch(of: /[0-9a-f]{8}/) != nil else {
            return nil
        }
        self.init(buildTime: time, hash: String(hash))
    }
}

/// The content of a Pi 5's whole EEPROM, as Raspberry Pi hands it out. It is written from what their script rpi-eeprom-config (BSD-3-Clause) says about the form.
///
/// It is a chain of sections: a mark and a length of four bytes each, the highest first, then the content, up to the next multiple of eight.
/// What can be changed is in files, sections with a name. The settings, `bootconf.txt`, have a sector for themselves, as a sector is what the chip erases at once.
public struct BootloaderImage: Hashable, Sendable {
    public enum Fault: Error, Hashable {
        /// Also the image for a Pi 4, which has a quarter of the size.
        case wrongSize(Int)
        case brokenSection(at: Int)
        case dataBehindTheEnd
        case noSettings
        /// Something else than plain ASCII.
        case settingsNotPlain
        /// In both of its parts, for instance. Then it is not known which one counts.
        case settingsTwice
        /// Something else is in their sector, so it cannot be erased.
        case settingsShareSector
        /// It has a key or a signature for secure boot.
        case signed
        /// The places for them are missing, so it cannot be said that they are empty.
        case noPlaceForKey
        case noVersion
        case otherBoard
        case textTooLong
    }

    static let size = 2 << 20
    static let sectorSize = 4096
    /// The mark and the length, the name with twelve bytes, and four that are zero.
    private static let fileHeaderSize = 24
    private static let settingsName = "bootconf.txt"
    /// The first of the two parts, or the only one. The second is empty in every image.
    private static let firstPart = 0x10000..<0x107000

    private struct Section: Hashable {
        static let end: UInt32 = 0xffff_ffff, padding: UInt32 = 0x55aa_feef, file: UInt32 = 0x55aa_f11f

        var mark: UInt32
        var offset: Int
        var end: Int
        var name: String?

        static func isMark(_ mark: UInt32) -> Bool { mark & 0xffff_f00f == 0x55aa_f00f }
    }

    public let data: Data
    public let version: BootloaderVersion
    /// `MFG_VER`: a board takes none that is lower than its own. 0 if the image does not say it.
    public let manufacturingVersion: Int
    /// Where the times of the last update are, one in each part.
    private let updateTimes: [Int]
    /// Where the settings begin.
    let settingsOffset: Int
    /// As they are in the image.
    public let settings: Data
    /// Where the padding behind the settings ends, or `nil` if the image has nothing at all behind them.
    private let paddingEnd: Int?

    public init(_ image: Data) throws(Fault) {
        let data = Data(image)          // so that it begins at 0
        guard data.count == Self.size else {
            throw .wrongSize(data.count)
        }
        let sections = try Self.sections(of: data)
        let files = sections.filter { $0.mark == Section.file }

        for name in ["pubkey.bin", "bootconf.sig"] {
            // Raspberry Pi's images have the room, filled with zeros.
            guard files.contains(where: { $0.name == name }) else {
                throw .noPlaceForKey
            }
            for file in files where file.name == name && data[(file.offset + Self.fileHeaderSize)..<file.end].contains(where: { $0 != 0 }) { throw .signed }
        }

        guard let index = sections.firstIndex(where: { $0.name == Self.settingsName }) else {
            throw .noSettings
        }
        guard files.count(where: { $0.name == Self.settingsName }) == 1 else {
            throw .settingsTwice
        }
        let section = sections[index]
        guard Self.firstPart.contains(section.offset) else {
            throw .noSettings
        }
        let sectorEnd = section.offset + Self.sectorSize
        guard section.offset % Self.sectorSize == 0, section.end <= sectorEnd, sectorEnd <= Self.size - Self.sectorSize else {
            throw .settingsShareSector
        }
        if index + 1 < sections.count {
            let next = sections[index + 1]
            guard next.mark == Section.padding, next.end >= sectorEnd else {
                throw .settingsShareSector
            }
            paddingEnd = next.end
        } else {
            paddingEnd = nil
        }
        settingsOffset = section.offset
        settings = data[(section.offset + Self.fileHeaderSize)..<section.end]
        guard settings.allSatisfy({ (0x20...0x7e).contains($0) || $0 == 0x0a }) else {
            throw .settingsNotPlain
        }

        let programs = data[..<section.offset]
        guard let time = Self.word(behind: "BUILD_TIMESTAMP=", ofAtLeast: 9, in: programs).flatMap({ Int($0) }), let hash = Self.word(behind: "VERSION:", ofAtLeast: 8, in: programs) else {
            throw .noVersion
        }
        let version = BootloaderVersion(buildTime: time, hash: String(hash.prefix(8)))
        // Since September 2026 an image says which chip it is for: "VERSIONINFO 2026/12/02 07:14:07 8f766213 R 2712 MFG03".
        for file in files where file.name == "versioninfo" {
            let words = String(decoding: data[(file.offset + Self.fileHeaderSize)..<file.end], as: UTF8.self).split(separator: " ")
            guard words.contains("2712") else {
                throw .otherBoard
            }
            guard words.contains(where: { $0.hasPrefix(version.hash) }) else {
                throw .noVersion
            }
        }
        updateTimes = files.filter { $0.name == "updatetime" && $0.end >= $0.offset + Self.fileHeaderSize + 8 }.map { $0.offset + Self.fileHeaderSize }
        manufacturingVersion = programs.range(of: Data("MFG_VER: ".utf8)).flatMap { Int(String(decoding: programs[$0.upperBound...].prefix(9).prefix { (0x30...0x39).contains($0) }, as: UTF8.self)) } ?? 0
        self.data = data
        self.version = version
    }

    private static func sections(of data: Data) throws(Fault) -> [Section] {
        func number(at offset: Int) -> UInt32 { data[offset..<(offset + 4)].reduce(0) { $0 << 8 | UInt32($1) } }
        var sections: [Section] = [], offset = 0
        while true {
            // The last sector is the bootloader's own notebook.
            guard offset + 8 <= size - sectorSize else {
                throw .brokenSection(at: offset)
            }
            let mark = number(at: offset)
            if mark == Section.end, !sections.isEmpty {
                break
            }
            let end = offset + 8 + Int(number(at: offset + 4))
            guard Section.isMark(mark), end <= size - sectorSize else {
                throw .brokenSection(at: offset)
            }
            var section = Section(mark: mark, offset: offset, end: end)
            if mark == Section.file {
                guard end >= offset + fileHeaderSize else {
                    throw .brokenSection(at: offset)
                }
                section.name = String(decoding: data[(offset + 8)..<(offset + 20)].prefix { $0 != 0 }, as: UTF8.self)
            }
            sections.append(section)
            offset = (end + 7) & ~7
        }
        guard data[offset...] == Data(repeating: 0xff, count: size - offset) else {
            throw .dataBehindTheEnd
        }
        return sections
    }

    /// A number with a zero behind it. The same text can be there once more, broken into pieces, as parts of an image are compressed. `nil` if there is none, or not the same one everywhere.
    private static func word(behind text: String, ofAtLeast count: Int, in data: Data) -> String? {
        var words: Set<String> = [], rest = data
        while let range = rest.range(of: Data(text.utf8)) {
            rest = rest[range.upperBound...]
            let digits = rest.prefix(64).prefix { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
            if digits.count >= count, digits.endIndex < rest.endIndex, rest[digits.endIndex] == 0 { words.insert(String(decoding: digits, as: UTF8.self)) }
        }
        return words.count == 1 ? words.first : nil
    }

    /// Changes one sector and nothing else. With the text that was in it the image is what it was.
    public func replacingSettings(with text: Data) throws(Fault) -> BootloaderImage {
        func bytes(_ number: UInt32) -> Data { withUnsafeBytes(of: number.bigEndian) { Data($0) } }
        // Behind it there is room for the head of the padding.
        guard text.count <= Self.sectorSize - Self.fileHeaderSize - 16 else {
            throw .textTooLong
        }
        var sector = bytes(Section.file) + bytes(UInt32(text.count + Self.fileHeaderSize - 8)) + data[(settingsOffset + 8)..<(settingsOffset + Self.fileHeaderSize)] + text
        sector += Data(repeating: 0xff, count: -sector.count & 7)
        if let paddingEnd {
            sector += bytes(Section.padding) + bytes(UInt32(paddingEnd - (settingsOffset + sector.count) - 8))
        }
        sector += Data(repeating: 0xff, count: Self.sectorSize - sector.count)
        var new = data
        new.replaceSubrange(settingsOffset..<(settingsOffset + Self.sectorSize), with: sector)
        return try BootloaderImage(new)
    }

    /// With the time of an update in it, as rpi-eeprom-config writes it: the number and all its bits turned round, the lowest byte first.
    public func settingUpdateTime(_ time: UInt32) throws(Fault) -> BootloaderImage {
        var new = data
        let bytes = [~time, time].flatMap { number in withUnsafeBytes(of: number.littleEndian) { Array($0) } }
        for offset in updateTimes.isEmpty ? [Self.size - 8] : updateTimes { new.replaceSubrange(offset..<(offset + 8), with: bytes) }
        return try BootloaderImage(new)
    }

    /// The numbers of the sectors that are not the same in both.
    func differingSectors(from other: Data) -> [Int] {
        guard other.count == data.count else {
            return Array(0..<(Self.size / Self.sectorSize))
        }
        let other = Data(other)
        return (0..<(Self.size / Self.sectorSize)).filter { sector in
            let range = (sector * Self.sectorSize)..<((sector + 1) * Self.sectorSize)
            return data[range] != other[range]
        }
    }
}

extension Data {
    var sha256: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}
