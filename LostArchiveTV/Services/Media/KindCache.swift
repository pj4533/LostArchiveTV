//
//  KindCache.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// Remembers between launches what files are, so that a video that comes again needs no look at its first bytes.
///
/// It holds no names of items or files. The system may delete it at any time.
actor KindCache {
    /// While the app hosts tests, nothing of what they make up may stay for the app.
    static let shared = AppRuntime.isRunningTests ? KindCache(url: URL.temporaryDirectory.appending(path: "MediaKinds-\(UUID().uuidString).json")) : KindCache()

    /// Raise this when `MediaProbe` learns something new. What an older version found is then forgotten.
    private static let format = 1

    private struct Contents: Codable {
        var format: Int
        var entries: [String: Entry]
    }

    private struct Entry: Codable {
        var kind: MediaKind
        var version: String?
        var lastUse: Date
    }

    private let url: URL
    private let most: Int
    private let delay: Double
    private var entries: [String: Entry]?
    private var saving: Task<Void, Never>?

    /// - Parameters:
    ///   - most: how many files. One takes about 300 bytes.
    ///   - delay: seconds from a change until it is written.
    init(url: URL = URL.cachesDirectory.appending(path: "MediaKinds.json"), most: Int = 3000, delay: Double = 5) {
        self.url = url
        self.most = most
        self.delay = delay
    }

    /// Nil also when the file has another size or version by now.
    func kind(of file: StoreFile) -> MediaKind? {
        load()
        guard let entry = entries?[file.key], isSame(entry, file) else { return nil }
        // Written with the next change. It only matters when there are too many.
        entries?[file.key]?.lastUse = Date()
        return entry.kind
    }

    /// Guesses are not kept, and what was known better stays.
    func note(_ kind: MediaKind, of file: StoreFile) {
        guard kind.level > .metadata else { return }
        load()
        if let old = entries?[file.key], isSame(old, file), old.kind.level > kind.level { return }
        entries?[file.key] = Entry(kind: kind, version: file.version, lastUse: Date())
        if let count = entries?.count, count > most { forgetOldest(count - most * 9 / 10) }
        guard saving == nil else { return }
        saving = Task {
            try? await Task.sleep(for: .seconds(delay))
            save()
        }
    }

    /// Writes at once what is not written yet, for example when the user leaves the app.
    func save() {
        saving?.cancel()
        saving = nil
        guard let entries else { return }
        do {
            try JSONEncoder().encode(Contents(format: Self.format, entries: entries)).write(to: url, options: .atomic)
        } catch {
            Logger.caching.error("Could not keep the kinds of files: \(error.localizedDescription)")
        }
    }

    private func isSame(_ entry: Entry, _ file: StoreFile) -> Bool {
        if let size = file.size, let known = entry.kind.fileBytes, size != known { return false }
        if let version = file.version, let known = entry.version, version != known { return false }
        return true
    }

    private func forgetOldest(_ count: Int) {
        let oldest = (entries ?? [:]).sorted { $0.value.lastUse < $1.value.lastUse }.prefix(count)
        for (key, _) in oldest { entries?[key] = nil }
    }

    private func load() {
        guard entries == nil else { return }
        let contents = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Contents.self, from: $0) }
        entries = contents?.format == Self.format ? contents?.entries : [:]
    }
}
