//
//  SyncFiles.swift
//  LostArchiveTV
//
//  What sync keeps on the device: its memory, and copies of the lists from before a change.
//

import Foundation

enum SyncCopyKind: String, Codable {
    /// From before sync was turned on for the first time. Only the user deletes it.
    case first
    /// From before an answer of the user
    case choice
    /// From before a removal that came from another device
    case routine
}

/// The raw lists of one moment, exactly as they were stored, so damaged entries are in them too.
struct SyncCopy: Identifiable {
    var id: String
    var made: Date
    var kind: SyncCopyKind
    var reason: String
    var counts: SyncCounts
    var presets: Data?
    var favorites: Data?
    var useDefault: Bool?
}

enum SyncFilesError: Error {
    /// The file does not hold what was written
    case copyDiffers
    case memoryIsNewer
    case memoryIsDamaged
}

struct SyncFiles {
    /// How many copies of the kinds `choice` and `routine` are kept
    static let copiesKept = 10

    private let folder: URL
    private var memoryFile: URL { folder.appendingPathComponent("memory.json") }
    private var copiesFolder: URL { folder.appendingPathComponent("copies", isDirectory: true) }
    private static let copyExtension = "plist"

    init(folder: URL) {
        self.folder = folder
    }

    // MARK: - Memory

    private struct MemoryVersion: Decodable {
        let format: Int
    }

    /// Nil when nothing was saved yet. A failure never means that sync is off.
    func loadMemory() -> Result<SyncMemory?, Error> {
        Result {
            let data: Data
            do {
                data = try Data(contentsOf: memoryFile)
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            }
            let version = try JSONDecoder().decode(MemoryVersion.self, from: data)
            guard version.format <= SyncMemory.currentFormat else { throw SyncFilesError.memoryIsNewer }
            let memory = try JSONDecoder().decode(SyncMemory.self, from: data)
            guard memory.state.isValid, memory.incoming?.isValid != false else { throw SyncFilesError.memoryIsDamaged }
            return memory
        }
    }

    func save(_ memory: SyncMemory) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(memory).write(to: memoryFile, options: .atomic)
    }

    // MARK: - Copies

    private struct StoredCopy: Codable, Equatable {
        var made: Date
        var kind: SyncCopyKind
        var reason: String
        var presetCount: Int
        var favoriteCount: Int
        var presets: Data?
        var favorites: Data?
        var useDefault: Bool?
    }

    /// Writes a copy and reads it back. Nothing may be changed when this throws.
    func keepCopy(presets: Data?, favorites: Data?, useDefault: Bool?, kind: SyncCopyKind, reason: String, now: Date) throws {
        let copy = StoredCopy(
            made: now, kind: kind, reason: reason,
            presetCount: Self.count(FeedPreset.self, in: presets),
            favoriteCount: Self.count(StoredFavorite.self, in: favorites),
            presets: presets, favorites: favorites, useDefault: useDefault
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(copy)

        try FileManager.default.createDirectory(at: copiesFolder, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let file = file(ofCopy: id)
        try data.write(to: file, options: .atomic)

        let written = try PropertyListDecoder().decode(StoredCopy.self, from: Data(contentsOf: file))
        guard written.presets == presets, written.favorites == favorites, written.useDefault == useDefault else {
            try? FileManager.default.removeItem(at: file)
            throw SyncFilesError.copyDiffers
        }
        removeOldCopies(of: kind, besides: id)
    }

    /// Newest first
    func copies() -> [SyncCopy] {
        let files = (try? FileManager.default.contentsOfDirectory(at: copiesFolder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == Self.copyExtension }
            .compactMap { file in
                guard let data = try? Data(contentsOf: file),
                      let copy = try? PropertyListDecoder().decode(StoredCopy.self, from: data) else { return nil }
                return SyncCopy(id: file.deletingPathExtension().lastPathComponent, made: copy.made, kind: copy.kind,
                                reason: copy.reason,
                                counts: SyncCounts(presets: copy.presetCount, favorites: copy.favoriteCount),
                                presets: copy.presets, favorites: copy.favorites, useDefault: copy.useDefault)
            }
            .sorted { ($0.made, $0.id) > ($1.made, $1.id) }
    }

    func delete(_ copy: SyncCopy) {
        try? FileManager.default.removeItem(at: file(ofCopy: copy.id))
    }

    private func file(ofCopy id: String) -> URL {
        copiesFolder.appendingPathComponent(id).appendingPathExtension(Self.copyExtension)
    }

    /// The new copy always stays, also when the clock was set back and the others look newer.
    private func removeOldCopies(of kind: SyncCopyKind, besides new: String) {
        guard kind != .first else { return }
        copies().filter { $0.kind == kind && $0.id != new }.dropFirst(Self.copiesKept - 1).forEach(delete)
    }

    private static func count<Element: SalvageDecodable>(_ type: Element.Type, in data: Data?) -> Int {
        guard let data else { return 0 }
        return (try? JSONDecoder().decode([SavedList.Salvaged<Element>].self, from: data))?.compactMap(\.value).count ?? 0
    }
}
