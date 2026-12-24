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

    // Cache for all loaded identifiers
    private var cachedIdentifiers: [ArchiveIdentifier]?
    // Cache for collection-specific identifiers
    private var collectionIdentifiersCache: [String: [ArchiveIdentifier]] = [:]

    init() {
        self.dbService = DatabaseService.shared

        // Try to initialize database and collections
        do {
            try dbService.openDatabase()
            try loadCollections()
        } catch {
            Logger.metadata.error("Failed to initialize SQLite database: \(error.localizedDescription)")
        }
    }

    deinit {
        // We no longer close the database here since it's a shared instance
    }

    private func loadCollections() throws {
        // Load collections once during initialization - they'll be cached in DatabaseService
        collections = try dbService.loadCollections()
    }

    // Method to clear all caches when preferences change
    func clearIdentifierCaches() {
        Logger.metadata.debug("Clearing all identifier caches")
        cachedIdentifiers = nil
        collectionIdentifiersCache.removeAll()
    }

    // MARK: - Metadata Loading
    func loadArchiveIdentifiers() async throws -> [ArchiveIdentifier] {
        // Return cached identifiers if available
        if let cachedIdentifiers = cachedIdentifiers {
            Logger.metadata.debug("Using cached identifiers (\(cachedIdentifiers.count) identifiers)")
            return cachedIdentifiers
        }

        Logger.metadata.debug("Loading archive identifiers from SQLite database")

        // Ensure collections are loaded
        if collections.isEmpty {
            try loadCollections()
        }

        var identifiers: [ArchiveIdentifier] = []

        // Load identifiers from each collection (excluding those marked as excluded)
        for collection in collections where !collection.excluded {
            let collectionIdentifiers = try dbService.loadIdentifiersForCollection(collection.name)
            identifiers.append(contentsOf: collectionIdentifiers)

            // Cache the collection identifiers
            collectionIdentifiersCache[collection.name] = collectionIdentifiers
        }

        if identifiers.isEmpty {
            Logger.metadata.error("No identifiers found in the database")
            throw NSError(domain: "ArchiveService", code: 5, userInfo: [NSLocalizedDescriptionKey: "No identifiers found in the database"])
        }

        let nonExcludedCollectionsCount = collections.filter { !$0.excluded }.count
        Logger.metadata.info("Loaded \(identifiers.count) identifiers from \(nonExcludedCollectionsCount) non-excluded collections")

        // Cache the full identifier list
        cachedIdentifiers = identifiers

        return identifiers
    }
    
    func loadIdentifiersForCollection(_ collectionName: String) async throws -> [ArchiveIdentifier] {
        // Check if we have these identifiers cached
        if let cachedCollectionIdentifiers = collectionIdentifiersCache[collectionName] {
            Logger.metadata.debug("Using cached identifiers for collection: \(collectionName) (\(cachedCollectionIdentifiers.count) identifiers)")
            return cachedCollectionIdentifiers
        }

        Logger.metadata.debug("Loading archive identifiers for collection: \(collectionName)")

        let identifiers = try dbService.loadIdentifiersForCollection(collectionName)

        if identifiers.isEmpty {
            Logger.metadata.warning("No identifiers found for collection: \(collectionName)")
        } else {
            Logger.metadata.info("Loaded \(identifiers.count) identifiers from collection \(collectionName)")
        }

        // Cache the identifiers for this collection
        collectionIdentifiersCache[collectionName] = identifiers

        return identifiers
    }
    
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

        let start = CFAbsoluteTimeGetCurrent()
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await Self.session.data(from: url)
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
            throw NetworkError.serverError(statusCode: http.statusCode, message: "Metadata request failed")
        }

        let metadata = try Self.decodeMetadata(data)
        if metadataCache.count >= Self.metadataCacheLimit,
           let oldest = metadataCache.min(by: { $0.value.date < $1.value.date })?.key {
            metadataCache[oldest] = nil
        }
        metadataCache[identifier] = (metadata, Date())
        return metadata
    }

    /// Decodes a metadata answer. Archive.org answers HTTP 200 with `{}` for an unknown item, and without a
    /// `files` list for one that was taken down.
    static func decodeMetadata(_ data: Data) throws -> ArchiveMetadata {
        struct Availability: Decodable {
            struct AnyFile: Decodable {}
            let files: [AnyFile]?
            let error: String?
        }
        if let answer = try? JSONDecoder().decode(Availability.self, from: data), answer.files == nil {
            // An error message says that the server is in trouble, not that the item is gone
            throw answer.error == nil ? PlaybackFailure.itemUnavailable : .unknown("metadataError")
        }
        do {
            return try JSONDecoder().decode(ArchiveMetadata.self, from: data)
        } catch {
            Logger.metadata.error("Could not decode metadata: \(error)")
            throw NetworkError.parsingError(message: error.localizedDescription)
        }
    }

    // MARK: - Home Feed Selection

    /// Picks random identifiers for the active preset, loading nothing but the picked rows.
    /// - Parameters:
    ///   - recent: identifiers already in the feed, oldest first. They come back only when a small preset has
    ///     nothing else left, least recently seen first.
    ///   - failed: identifiers that would not play. They are the very last resort.
    func pickHomeIdentifiers(count: Int, recent: [String], failed: Set<String>) throws -> [ArchiveIdentifier] {
        if collections.isEmpty { try loadCollections() }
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
            let pick = IdentifierSelectionService.shared.selectRandomIdentifier(
                from: [], collections: collections, excluding: excluded
            ) ?? randomIdentifierFromAnyCollection()
            guard let pick else { return nil }
            if !excluded.contains(pick.identifier) || avoided.isEmpty { return pick }
            // Everything in this preset was shown recently: allow the older half again.
            avoided = avoided.dropFirst((avoided.count + 1) / 2)
        }
    }

    /// For a preset with no content: any video of any collection, each video being equally likely.
    private func randomIdentifierFromAnyCollection() -> ArchiveIdentifier? {
        let sizes = collections.filter { !$0.excluded }.map { ($0.name, (try? dbService.identifierCount(in: $0.name)) ?? 0) }
        let total = sizes.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return nil }
        var index = Int.random(in: 0..<total)
        for (name, size) in sizes {
            if index < size { return try? dbService.randomIdentifier(in: name) }
            index -= size
        }
        return nil
    }
    
    func getRandomIdentifier(from identifiers: [ArchiveIdentifier]) -> ArchiveIdentifier? {
        // Delegate the selection logic to the dedicated IdentifierSelectionService
        // This provides a clear centralized place for all identifier selection logic
        return IdentifierSelectionService.shared.selectRandomIdentifier(
            from: identifiers,
            collections: collections
        )
    }
    
    /// One file per distinct video, in a stable order. See `PlayableFileSelector`.
    func findPlayableFiles(in metadata: ArchiveMetadata) -> [ArchiveFile] {
        let files = PlayableFileSelector.selectFiles(from: metadata.files)
        Logger.files.info("[\(metadata.metadata?.identifier ?? "unknown")] \(files.count) videos in \(metadata.files.count) files")
        return files
    }
    
    /// Selects a file from an array of playable files, deprioritizing very short clips
    /// - Parameter files: Array of playable files (already filtered by format priority)
    /// - Returns: A selected file, with reduced likelihood of selecting clips under 1 minute
    func selectFilePreferringLongerDurations(from files: [ArchiveFile]) -> ArchiveFile? {
        guard !files.isEmpty else {
            Logger.metadata.error("Cannot select file from empty array")
            return nil
        }
        
        // If only one file, return it
        if files.count == 1 {
            return files.first
        }
        
        // Extract durations for files that have them
        var filesWithDuration: [(file: ArchiveFile, duration: Double)] = []
        
        for file in files {
            if let duration = file.duration {
                filesWithDuration.append((file: file, duration: duration))
            }
        }
        
        // If no files have duration info, fall back to random selection
        if filesWithDuration.isEmpty {
            Logger.metadata.info("No duration information available, using random selection")
            return files.randomElement()
        }
        
        // Define threshold for "very short" clips (600 seconds = 10 minutes)
        let shortClipThreshold: Double = 600.0
        
        // Separate files into "normal" and "very short" categories
        let normalDurationFiles = filesWithDuration.filter { $0.duration >= shortClipThreshold }
        let shortClipFiles = filesWithDuration.filter { $0.duration < shortClipThreshold }
        
        // If we have normal-length files, almost always pick from those (99% chance)
        // but very occasionally allow short clips (1% chance)
        if !normalDurationFiles.isEmpty {
            // Determine if we should select from normal-length files or short clips
            let allowShortClip = Double.random(in: 0..<1.0) < 0.01 // 1% chance to allow short clips
            
            if allowShortClip && !shortClipFiles.isEmpty {
                // Select a random short clip
                let selectedShortClip = shortClipFiles.randomElement()!
                Logger.metadata.info("Selected short clip with duration \(selectedShortClip.duration)s (randomly allowed)")
                return selectedShortClip.file
            } else {
                // Select a random normal-length file (all treated with equal weight)
                let selectedNormalFile = normalDurationFiles.randomElement()!
                Logger.metadata.info("Selected normal-length file with duration \(selectedNormalFile.duration)s")
                return selectedNormalFile.file
            }
        } else {
            // All files are short clips, just pick randomly from what we have
            let selectedFile = filesWithDuration.randomElement()!
            Logger.metadata.info("All files are short clips, selected file with duration \(selectedFile.duration)s")
            return selectedFile.file
        }
    }
    
    func getFileDownloadURL(for file: ArchiveFile, identifier: String) -> URL? {
        ArchiveAddress.download(identifier: identifier, file: file.name)
    }
    
    func estimateDuration(fromFile file: ArchiveFile) -> Double {
        // Assume 30 minutes when the metadata has no usable length
        file.duration ?? 1800
    }
}
