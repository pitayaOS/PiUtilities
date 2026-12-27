// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/// What stays the same while the board runs.
public struct BoardIdentity: Hashable, Sendable {
    /// As macOS has it, such as `RaspberryPi5,1`.
    public var modelIdentifier: String
    public var revision: BoardRevision?
    /// The memory that macOS has, in bytes. A little less than what is on the board.
    public var usableMemory: UInt64
    /// What the power supply can deliver, in milliamperes: 5000, or 3000 for most USB-C supplies.
    public var supplyCurrent: Int?
    public var isSimulated: Bool

    public init(modelIdentifier: String, revision: BoardRevision? = nil, usableMemory: UInt64, supplyCurrent: Int? = nil, isSimulated: Bool = false) {
        self.modelIdentifier = modelIdentifier
        self.revision = revision
        self.usableMemory = usableMemory
        self.supplyCurrent = supplyCurrent
        self.isSimulated = isSimulated
    }

    /// Such as "Raspberry Pi 5 Model B", or "Raspberry Pi 5" while the revision is not known.
    public var name: String {
        if let name = revision?.name {
            return name
        }
        // The first one was also macOS's name for every board with a BCM2712, so it does not say which model it is.
        if modelIdentifier != "RaspberryPi5,1", let known = BoardRevision.identifiers.first(where: { $0.identifier == modelIdentifier }) {
            return known.name
        }
        return modelIdentifier.hasPrefix("RaspberryPi5,") ? "Raspberry Pi 5" : "Raspberry Pi"
    }

    /// The name that people use: "Raspberry Pi 5".
    public var shortName: String {
        name.replacing(" Model B", with: "")
    }

    /// The memory on the board in gigabytes. Without a revision it is the next power of two above what macOS has.
    public var memoryGigabytes: Int {
        if let memory = revision?.memoryMegabytes, memory >= 1024 {
            return memory / 1024
        }
        var gigabytes = 1
        while gigabytes < 1024, UInt64(gigabytes) << 30 < usableMemory {
            gigabytes *= 2
        }
        return gigabytes
    }
}

/// A board's revision code, in the form that Raspberry Pi has used since the Pi 2.
/// https://www.raspberrypi.com/documentation/computers/raspberry-pi.html#raspberry-pi-revision-codes
public struct BoardRevision: Hashable, Sendable, CustomStringConvertible {
    public let code: UInt32

    /// `nil` for the old codes, which are plain numbers. No board with a BCM2712 has one.
    public init?(code: UInt32) {
        guard code & (1 << 23) != 0 else {
            return nil
        }
        self.code = code
    }

    /// The boards with a BCM2712.
    public enum Model: UInt32, Sendable {
        case pi5 = 0x17
        case computeModule5 = 0x18
        case pi500 = 0x19
        case computeModule5Lite = 0x1a

        public var name: String {
            switch self {
            case .pi5: "Raspberry Pi 5 Model B"
            case .computeModule5: "Raspberry Pi Compute Module 5"
            case .pi500: "Raspberry Pi 500"
            case .computeModule5Lite: "Raspberry Pi Compute Module 5 Lite"
            }
        }
    }

    public var model: Model? { Model(rawValue: code >> 4 & 0xff) }

    /// macOS's names for the boards with a BCM2712. The memory and the stepping do not change them.
    /// Raspberry Pi 500 and 500+ have the same type in their revision code, and only their memory tells them apart.
    static let identifiers: [(identifier: String, model: Model, name: String)] = [
        ("RaspberryPi5,1", .pi5, Model.pi5.name), ("RaspberryPi5,2", .computeModule5, Model.computeModule5.name), ("RaspberryPi5,3", .pi500, Model.pi500.name),
        ("RaspberryPi5,4", .pi500, "Raspberry Pi 500+"), ("RaspberryPi5,5", .computeModule5Lite, Model.computeModule5Lite.name)
    ]

    private var known: (identifier: String, model: Model, name: String)? {
        guard let model else {
            return nil
        }
        let isPlus = model == .pi500 && memoryMegabytes >= 16_384
        return Self.identifiers.first { $0.model == model && (model != .pi500 || ($0.identifier == "RaspberryPi5,4") == isPlus) }
    }

    /// Such as "Raspberry Pi 5 Model B".
    public var name: String? { known?.name }

    /// What macOS calls this board, such as `RaspberryPi5,1`.
    public var modelIdentifier: String? { known?.identifier }

    /// The last part of "1.1".
    public var minor: Int { Int(code & 0xf) }

    public var memoryMegabytes: Int { 256 << Int(code >> 20 & 0x7) }

    /// The code as Raspberry Pi writes it, such as `d04171`.
    public var description: String { String(code, radix: 16) }
}
