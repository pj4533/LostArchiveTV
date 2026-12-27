//
//  ArchiveService.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import Foundation
import OSLog

actor ArchiveService {
    private let dbService: DatabaseService
    private var collections: [ArchiveCollection] = []

    private let record: ControlRecord
    private let selection: IdentifierSelectionService

    /// - Parameters:
    ///   - record: hears of every complete answer of the metadata service.
    ///   - selection: picks from the active preset.
    init(record: ControlRecord = .shared, selection: IdentifierSelectionService = .shared) {
        self.record = record
        self.selection = selection
        self.dbService = DatabaseService.shared

        // Try to initialize database and collections
        do {
            try dbService.openDatabase()
            // Loaded once, and cached in DatabaseService
            collections = try dbService.loadCollections()
        } catch {
            Logger.metadata.error("Failed to initialize SQLite database: \(error.localizedDescription)")
        }
    }

    private func loadCollections() throws {
        collections = try dbService.loadCollections()
    }

    // MARK: - Metadata Loading

    /// One session for all metadata, so requests reuse connections.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        // Items move between servers, so old answers are not reused from disk. See `metadataLifetime`.
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// How long metadata is reused in memory. It names the server that holds the item, which can change.
    private static let metadataLifetime: TimeInterval = 30 * 60
    private static let metadataCacheLimit = 60
    private var metadataCache: [String: (metadata: ArchiveMetadata, date: Date)] = [:]

    /// - Parameter refresh: asks the server even when a recent answer is in memory, for when the address in that
    ///   answer did not work.
    func fetchMetadata(for identifier: String, refresh: Bool = false) async throws -> ArchiveMetadata {
        if !refresh, let cached = metadataCache[identifier], Date().timeIntervalSince(cached.date) < Self.metadataLifetime {
            return cached.metadata
        }
        guard let url = ArchiveAddress.metadata(identifier: identifier) else { throw NetworkError.invalidURL }
        Logger.network.debug("Fetching metadata from: \(url)")

        let start = CFAbsoluteTimeGetCurrent(), began = ProcessInfo.processInfo.systemUptime
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await Self.session.data(from: ArchiveAddress.loadable(url))
        } catch let urlError as URLError {
            Logger.network.error("Metadata request failed: \(urlError.localizedDescription)")
            switch urlError.code {
            case .cancelled:
                throw CancellationError()
            case .notConnectedToInternet:
                throw NetworkError.noInternetConnection
            case .timedOut:
                throw NetworkError.timeout
            default:
                throw NetworkError.connectionError(message: urlError.localizedDescription)
            }
        }
        let seconds = (CFAbsoluteTimeGetCurrent() - start).formatted(.number.precision(.fractionLength(3)))
        guard let http = response as? HTTPURLResponse else { throw NetworkError.invalidResponse }
        Logger.network.debug("Metadata response: HTTP \(http.statusCode), \(data.count) bytes, \(seconds) s")
        guard http.statusCode == 200 else {
            if [401, 403, 429].contains(http.statusCode) {
                await ArchiveThrottle.shared.note(status: http.statusCode, host: url.host ?? "", item: identifier, began: began)
            }
            throw NetworkError.serverError(statusCode: http.statusCode, message: "Metadata request failed")
        }

        let metadata: ArchiveMetadata
        do {
            metadata = try Self.decodeMetadata(data)
        } catch PlaybackFailure.itemIsDark {
            record.noteMetadata(of: identifier)
            throw PlaybackFailure.itemIsDark
        }
        if !metadata.files.isEmpty { record.noteMetadata(of: identifier) }
        if metadataCache.count >= Self.metadataCacheLimit,
           let oldest = metadataCache.min(by: { $0.value.date < $1.value.date })?.key {
            metadataCache[oldest] = nil
        }
        metadataCache[identifier] = (metadata, Date())
        return metadata
    }

    /// Asks about any other item. Its answer says whether the service works, see `ControlRecord`.
    func askAboutAnother(than identifier: String) async {
        // A few of the stored items are gone too, and some of those get no proper answer either
        for _ in 0..<3 {
            guard let other = randomIdentifierFromAnyCollection()?.identifier, other != identifier else { continue }
            let began = ProcessInfo.processInfo.systemUptime
            _ = try? await fetchMetadata(for: other, refresh: true)
            if Task.isCancelled || record.metadataTimes(besides: identifier).contains(where: { $0 >= began }) { return }
        }
    }

    /// Decodes a metadata answer. Archive.org answers HTTP 200 with `is_dark` for an item that was taken down, and with `{}` for
    /// an unknown one. A server in trouble does the latter too, so that alone says little. Any other answer without a file list
    /// comes from a server in trouble, even with HTTP 200: an error message, a maintenance page, or an answer that was cut off.
    static func decodeMetadata(_ data: Data) throws -> ArchiveMetadata {
        struct Availability: Decodable {
            struct AnyFile: Decodable {}
            let files: [AnyFile]?
            let error: String?
            let isDark: LenientFlag?

            enum CodingKeys: String, CodingKey {
                case files, error
                case isDark = "is_dark"
            }
        }
        if let answer = try? JSONDecoder().decode(Availability.self, from: data), answer.files == nil {
            if answer.isDark?.isSet == true { throw PlaybackFailure.itemIsDark }
            throw answer.error == nil ? PlaybackFailure.itemMissing : .badAnswer
        }
        do {
            return try JSONDecoder().decode(ArchiveMetadata.self, from: data)
        } catch {
            Logger.metadata.error("Could not decode metadata: \(error)")
            let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard answer?["files"] != nil else { throw PlaybackFailure.badAnswer }
            // A complete answer that the app cannot read. It will be the same next time.
            throw NetworkError.parsingError(message: error.localizedDescription)
        }
    }

    // MARK: - Home Feed Selection

    /// Picks random identifiers for the active preset, loading nothing but the picked rows.
    /// - Parameters:
    ///   - recent: identifiers already in the feed, oldest first. They come back only when a small preset has
    ///     nothing else left, least recently seen first.
    ///   - failed: identifiers that would not play. They are never picked: asking for them again and again helps nobody.
    /// - Returns: fewer than asked for, or none, when the preset has nothing else.
    func pickHomeIdentifiers(count: Int, recent: [String], failed: Set<String>) throws -> [ArchiveIdentifier] {
        if collections.isEmpty { try loadCollections() }
        let failed = failed.union(BlockedItems.all)
        var seen = recent
        var picked: [ArchiveIdentifier] = []
        for _ in 0..<count {
            guard let pick = pickHomeIdentifier(recent: seen, failed: failed) else { break }
            picked.append(pick)
            seen.append(pick.identifier)
        }
        return picked
    }

    private func pickHomeIdentifier(recent: [String], failed: Set<String>) -> ArchiveIdentifier? {
        var avoided = recent[...]
        while true {
            let excluded = failed.union(avoided)
            let pick = selection.selectRandomIdentifier(
                from: [], collections: collections, excluding: excluded
            ) ?? randomIdentifierFromAnyCollection()
            guard let pick else { return nil }
            if !excluded.contains(pick.identifier) { return pick }
            if avoided.isEmpty { return nil }
            // Everything in this preset was shown recently: allow the older half again.
            avoided = avoided.dropFirst((avoided.count + 1) / 2)
        }
    }

    /// For a preset with no content: any video of any collection, each video being equally likely.
    private func randomIdentifierFromAnyCollection() -> ArchiveIdentifier? {
        let sizes = collections.filter { !$0.excluded }.map { ($0.name, size(of: $0.name)) }
        let total = sizes.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return nil }
        var index = Int.random(in: 0..<total)
        for (name, size) in sizes {
            if index < size {
                do {
                    return try dbService.randomIdentifier(in: name)
                } catch {
                    Logger.metadata.error("Cannot pick a video from '\(name)': \(error.localizedDescription)")
                    return nil
                }
            }
            index -= size
        }
        return nil
    }

    /// 0 for a collection that cannot be read, so that the others are still used.
    private func size(of collection: String) -> Int {
        do {
            return try dbService.identifierCount(in: collection)
        } catch {
            Logger.metadata.error("Cannot count the videos of '\(collection)': \(error.localizedDescription)")
            return 0
        }
    }
    
    /// One file per distinct video, in a stable order. See `PlayableFileSelector`.
    /// - Parameter settings: the ways to play that are switched on. Without them, only files that iOS plays by itself.
    func findPlayableFiles(in metadata: ArchiveMetadata, settings: MethodRouter.Settings = .init()) -> [ArchiveFile] {
        let files = PlayableFileSelector.selectFiles(from: metadata.files, settings: settings)
        Logger.files.info("[\(metadata.metadata?.identifier ?? "unknown")] \(files.count) videos in \(metadata.files.count) files")
        return files
    }
    
    /// Picks a random file, but one under 10 minutes only 1 time in 100 when there are longer ones.
    /// Files without a duration are picked only when no file has one.
    func selectFilePreferringLongerDurations(from files: [ArchiveFile]) -> ArchiveFile? {
        guard files.count > 1 else { return files.first }
        let shortClipThreshold: Double = 600
        let known = files.filter { $0.duration != nil }
        let long = known.filter { ($0.duration ?? 0) >= shortClipThreshold }
        let short = known.filter { ($0.duration ?? 0) < shortClipThreshold }
        let allowShortClip = Double.random(in: 0..<1) < 0.01
        let preferred = long.isEmpty || (allowShortClip && !short.isEmpty) ? short : long
        return preferred.randomElement() ?? files.randomElement()
    }
    
    func getFileDownloadURL(for file: ArchiveFile, identifier: String) -> URL? {
        ArchiveAddress.download(identifier: identifier, file: file.name)
    }
}
