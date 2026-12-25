//
//  DiskCache.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// Pieces of films on disk, in the caches folder: at most 250 MB, or 5% of the free space if that is less.
///
/// Each film has a folder and each piece a file of its own, written in one step, so the app can be ended at any moment. The
/// pieces not used for longest go first. Whatever is missing or damaged is loaded again.
actor DiskCache {
    static let shared = DiskCache()

    /// What is known about a film whose pieces are here.
    struct Contents: Equatable, Sendable {
        var size: Int64?
        var names: Set<String> = []
    }

    private struct Info: Codable, Equatable {
        var size: Int64
        var version: String?
    }

    private struct Piece {
        var bytes: Int
        var lastUse: Date
    }

    private struct Film {
        var info: Info
        var pieces: [String: Piece] = [:]
    }

    private static let infoName = "info.json"

    private let folder: URL
    private let mostBytes: Int
    private let share: Double
    private let freeSpace: @Sendable (URL) -> Int64?
    private var films: [String: Film]?
    private(set) var bytes = 0
    private var limit = 0
    /// Bytes that may still be written before the free space is read again.
    private var unchecked = 0

    init(folder: URL = URL.cachesDirectory.appending(path: "MediaStore", directoryHint: .isDirectory),
         mostBytes: Int = 250_000_000, share: Double = 0.05,
         freeSpace: @escaping @Sendable (URL) -> Int64? = { FreeSpace.bytes(at: $0) }) {
        self.folder = folder
        self.mostBytes = mostBytes
        self.share = share
        self.freeSpace = freeSpace
    }

    /// What is here of a film. Pieces of another size or version of it are deleted.
    func open(_ key: String, size: Int64?, version: String?) -> Contents {
        load()
        guard let film = films?[key] else { return Contents() }
        let isSame = (size == nil || size == film.info.size) &&
            (version == nil || film.info.version == nil || version == film.info.version)
        guard isSame else {
            Logger.caching.info("A film has changed, its pieces on disk are deleted")
            remove(key)
            return Contents()
        }
        return Contents(size: film.info.size, names: Set(film.pieces.keys))
    }

    func read(_ name: String, of key: String) -> Data? {
        load()
        guard let piece = films?[key]?.pieces[name] else { return nil }
        let url = url(name, of: key)
        guard let data = try? Data(contentsOf: url), data.count == piece.bytes else {
            // The system may empty the caches folder at any time
            forget(name, of: key)
            return nil
        }
        let now = Date()
        // Kept in the file too, for the next launch. Not on every use, which would write all the time
        if now.timeIntervalSince(piece.lastUse) > 60 {
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        }
        films?[key]?.pieces[name]?.lastUse = now
        return data
    }

    /// - Parameters:
    ///   - name: letters, digits and `-`.
    ///   - size: of the film the piece belongs to. A piece of another size than the ones here is not kept.
    /// - Returns: false when it was not kept.
    @discardableResult
    func write(_ data: Data, _ name: String, of key: String, size: Int64, version: String? = nil) -> Bool {
        load()
        if let film = films?[key], film.info.size != size { return false }
        updateLimit(adding: data.count)
        guard data.count <= limit else { return false }
        do {
            if films?[key] == nil {
                let info = Info(size: size, version: version)
                try FileManager.default.createDirectory(at: folder.appending(path: key), withIntermediateDirectories: true)
                try JSONEncoder().encode(info).write(to: url(Self.infoName, of: key), options: .atomic)
                films?[key] = Film(info: info)
            }
            try data.write(to: url(name, of: key), options: .atomic)
        } catch {
            Logger.caching.error("Could not keep a piece of a film on disk: \(error.localizedDescription)")
            // Most likely the disk is full or the folder was deleted. Look at both again
            if (error as? CocoaError)?.code == .fileWriteOutOfSpace { shrink(to: bytes / 2) }
            films = nil
            return false
        }
        bytes += data.count - (films?[key]?.pieces[name]?.bytes ?? 0)
        films?[key]?.pieces[name] = Piece(bytes: data.count, lastUse: Date())
        // A little more than needed, so that not every piece makes this look for the oldest
        if bytes > limit { shrink(to: limit * 9 / 10) }
        return films?[key]?.pieces[name] != nil
    }

    func bytes(of key: String) -> Int {
        load()
        return films?[key]?.pieces.values.reduce(0) { $0 + $1.bytes } ?? 0
    }

    func remove(_ key: String) {
        load()
        bytes -= bytes(of: key)
        films?[key] = nil
        try? FileManager.default.removeItem(at: folder.appending(path: key))
    }

    // MARK: - Limit

    private func updateLimit(adding count: Int) {
        unchecked -= count
        guard unchecked <= 0 else { return }
        unchecked = 16_000_000
        // What is here already would be free without it. Counting it keeps the limit steady while the folder fills
        let free = freeSpace(folder.deletingLastPathComponent()).map { Double($0) + Double(bytes) }
        limit = min(mostBytes, free.map { Int($0 * share) } ?? mostBytes)
    }

    private func shrink(to target: Int) {
        let all = (films ?? [:]).flatMap { key, film in film.pieces.map { (key: key, name: $0.key, use: $0.value.lastUse) } }
        for piece in all.sorted(by: { $0.use < $1.use }) {
            guard bytes > target else { break }
            try? FileManager.default.removeItem(at: url(piece.name, of: piece.key))
            forget(piece.name, of: piece.key)
        }
    }

    private func forget(_ name: String, of key: String) {
        bytes -= films?[key]?.pieces.removeValue(forKey: name)?.bytes ?? 0
        if films?[key]?.pieces.isEmpty == true { remove(key) }
    }

    // MARK: - Files

    private func url(_ name: String, of key: String) -> URL { folder.appending(path: key).appending(path: name) }

    /// Reads the names, sizes and times of what earlier launches left, once.
    private func load() {
        guard films == nil else { return }
        var found: [String: Film] = [:]
        bytes = 0
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        for film in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let key = film.lastPathComponent
            guard let data = try? Data(contentsOf: url(Self.infoName, of: key)),
                  let info = try? JSONDecoder().decode(Info.self, from: data) else {
                try? files.removeItem(at: film)
                continue
            }
            var entry = Film(info: info)
            for piece in (try? files.contentsOfDirectory(at: film, includingPropertiesForKeys: Array(keys))) ?? []
            where piece.lastPathComponent != Self.infoName {
                guard let values = try? piece.resourceValues(forKeys: keys), let size = values.fileSize else { continue }
                entry.pieces[piece.lastPathComponent] = Piece(bytes: size, lastUse: values.contentModificationDate ?? .distantPast)
                bytes += size
            }
            found[key] = entry
        }
        films = found
        unchecked = 0
    }
}
