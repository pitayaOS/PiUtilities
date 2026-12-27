// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The pictures of the boards that Info.plist declares, each for its model name. macOS knows it once the app was opened, but About This Mac showed it only after a restart (seen on a Pi with macOS 26.5).
enum ModelPicture {
    /// The name of the declared type. macOS keeps a type's picture by this name, also when the app is replaced, so every new picture needs a new one: count the number at its end up.
    static func type(for model: String, in declarations: [[String: Any]] = declared) -> String? {
        let own = declarations.first {
            let tags = $0["UTTypeTagSpecification"] as? [String: Any]
            return (tags?["com.apple.device-model-code"] as? [String])?.contains(model) ?? false
        }
        return own?["UTTypeIdentifier"] as? String
    }

    static var declared: [[String: Any]] {
        Bundle.main.object(forInfoDictionaryKey: "UTExportedTypeDeclarations") as? [[String: Any]] ?? []
    }

    /// Whether this is still the start of macOS in which the app was opened for the first time with this picture.
    /// - Parameters:
    ///   - start: what macOS calls this start.
    ///   - type: the type for this board; nil if there is no picture of it.
    static func waitsForRestart(start: String?, type: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let start, let type else {
            return false
        }
        let key = "PictureKnownInStart " + type
        guard let first = defaults.string(forKey: key) else {
            defaults.set(start, forKey: key)
            return true
        }
        return first == start
    }
}
