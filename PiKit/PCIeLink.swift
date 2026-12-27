// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/// The board's external PCI Express connector, for an NVMe drive for example, as its driver publishes it. The one inside, for the USB ports and the header, has no driver that tells.
public struct PCIeLink: Hashable, Sendable {
    /// The speed that it runs at now, from 1 on.
    public var generation: Int
    /// The driver has taken a slower speed than it was meant to, because of errors at the faster one or because that did not start.
    public var hasFallenBack: Bool

    public init(generation: Int, hasFallenBack: Bool = false) {
        self.generation = generation
        self.hasFallenBack = hasFallenBack
    }

    /// From the property `Link` of the driver in the I/O Registry. `nil` while it has not told the speed. With nothing connected there is no driver either: it leaves again.
    public init?(properties: [String: Any]) {
        guard let generation = properties["Generation"] as? Int, 1...6 ~= generation else {
            return nil
        }
        // It says so before it tries: the link may still run faster than the driver wants it to.
        let isSlower = generation <= properties["Generation Wanted"] as? Int ?? generation
        self.init(generation: generation, hasFallenBack: isSlower && properties["Fell Back"] as? Bool ?? false)
    }

    /// In thousand millions of transfers a second on each lane. `nil` for a generation that is not known here.
    public var gigatransfers: Double? {
        [1: 2.5, 2: 5, 3: 8, 4: 16][generation]
    }
}
