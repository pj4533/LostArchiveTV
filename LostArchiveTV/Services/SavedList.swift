//
//  SavedList.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// An element of a saved list that can be read on its own when the list as a whole can't be.
protocol SalvageDecodable: Decodable {
    /// Reads as much as possible from a damaged entry. Defaults to normal decoding.
    init(salvagingFrom decoder: Decoder) throws
}

extension SalvageDecodable {
    init(salvagingFrom decoder: Decoder) throws {
        try self.init(from: decoder)
    }
}

/// Reads JSON lists of user data from `UserDefaults` without ever losing what can't be read.
///
/// The caller usually saves the list again later, which replaces the stored value. So when anything
/// can't be read, the stored value is first copied to `backupKey(for:)`, where it is never removed.
enum SavedList {
    private static let logger = Logger(subsystem: "com.saygoodnight.LostArchiveTV", category: "SavedList")

    /// Holds an array with every distinct value that could not be read completely.
    static func backupKey(for key: String) -> String {
        return key + ".undecodable"
    }

    /// The saved list, or just its readable entries if some are damaged. Empty if nothing is saved.
    static func load<Element: SalvageDecodable>(_ type: Element.Type, forKey key: String, from defaults: UserDefaults) -> [Element] {
        guard let stored = defaults.object(forKey: key) else { return [] }

        guard let data = stored as? Data else {
            logger.error("Saved value for \(key, privacy: .public) is not data")
            backUp(key: key, in: defaults)
            return []
        }

        do {
            return try JSONDecoder().decode([Element].self, from: data)
        } catch {
            backUp(key: key, in: defaults)
            let salvaged = (try? JSONDecoder().decode([Salvaged<Element>].self, from: data))?.compactMap(\.value) ?? []
            logger.error("Could not decode \(key, privacy: .public), salvaged \(salvaged.count) entries: \(error)")
            return salvaged
        }
    }

    /// Copies the stored value to the backup key, unless the same value is already there.
    static func backUp(key: String, in defaults: UserDefaults) {
        guard let stored = defaults.object(forKey: key) as? NSObject else { return }

        var backups = defaults.array(forKey: backupKey(for: key)) ?? []
        guard !backups.contains(where: { stored.isEqual($0) }) else { return }

        backups.append(stored)
        defaults.set(backups, forKey: backupKey(for: key))
    }

    /// Decodes to nil instead of failing, so one bad entry does not spoil the rest of a list.
    struct Salvaged<Element: SalvageDecodable>: Decodable {
        let value: Element?

        init(from decoder: Decoder) throws {
            value = try? Element(salvagingFrom: decoder)
        }
    }
}
