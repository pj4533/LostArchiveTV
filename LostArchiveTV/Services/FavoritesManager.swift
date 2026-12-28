//
//  FavoritesManager.swift
//  LostArchiveTV
//
//  Created by Claude on 4/24/25.
//

import Foundation
import SwiftUI
import OSLog
import AVKit

@MainActor
class FavoritesManager: ObservableObject {
    /// One for all windows. Each writes the whole list, so two of them would undo each other's changes.
    static let shared = FavoritesManager()
    
    @Published private(set) var favorites: [CachedVideo] = []
    // The key and the stored format are shared with released versions: do not change them.
    nonisolated static let favoritesKey = "com.lostarchivetv.favorites"
    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    
    /// Called after the user has added or removed a favorite
    var onUserChange: (() -> Void)?
    /// Called with what the user has removed, after that was saved. It is then removed from the user's other devices too.
    var onUserRemoval: (([SyncRemoval]) -> Void)?
    
    typealias StoredFavorite = LATV.StoredFavorite
    
    init(defaults: UserDefaults = .app) {
        self.defaults = defaults
        loadFavorites()
    }
    
    func loadFavorites() {
        Logger.metadata.debug("Loading favorites from UserDefaults")
        let storedFavorites = SavedList.load(StoredFavorite.self, forKey: Self.favoritesKey, from: defaults)
        let loadedFavorites = storedFavorites.compactMap(Self.video)
        
        // Favorites without a usable URL can't be shown, so the next save would drop them
        if loadedFavorites.count < storedFavorites.count {
            Logger.metadata.error("\(storedFavorites.count - loadedFavorites.count) favorites have no usable URL")
            SavedList.backUp(key: Self.favoritesKey, in: defaults)
        }
        
        // Sort favorites by timestamp (newest first)
        favorites = loadedFavorites.sorted { 
            // If first item has a date but second doesn't, first should come first
            if $0.addedToFavoritesAt != nil, $1.addedToFavoritesAt == nil {
                return true
            }
            
            // If second item has a date but first doesn't, second should come first
            if $0.addedToFavoritesAt == nil, $1.addedToFavoritesAt != nil {
                return false
            }
            
            // If both have dates, compare them (newest first)
            if let date1 = $0.addedToFavoritesAt, let date2 = $1.addedToFavoritesAt {
                return date1 > date2
            }
            
            // If both are nil, maintain original order
            return false
        }
        
        Logger.metadata.debug("Loaded \(self.favorites.count) favorite videos from UserDefaults (newest first)")
    }
    
    /// Nil when the address is unusable
    private static func video(from storedFavorite: StoredFavorite) -> CachedVideo? {
        guard let videoURL = URL(string: storedFavorite.videoURLString) else { return nil }
        
        var options: [String: Any] = [:]
        if EnvironmentService.shared.hasArchiveCookie {
            let headers: [String: String] = [
               "Cookie": EnvironmentService.shared.archiveCookie
            ]
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        // Create an asset from the URL
        let asset = AVURLAsset(url: videoURL, options: options)
        
        // Create metadata objects
        let metadata = ArchiveMetadata(
            files: [],
            metadata: ItemMetadata(
                identifier: storedFavorite.identifier,
                title: storedFavorite.title,
                description: storedFavorite.description
            )
        )
        
        // Create basic MP4 file representation
        let mp4File = ArchiveFile(
            name: storedFavorite.identifier,
            format: "h.264",
            size: "",
            length: nil
        )
        
        // Create cached video (Use default of 1 for totalFiles since we don't store this in UserDefaults)
        return CachedVideo(
            identifier: storedFavorite.identifier,
            collection: storedFavorite.collection,
            metadata: metadata,
            mp4File: mp4File,
            videoURL: videoURL,
            asset: asset,
            startPosition: storedFavorite.startPosition,
            addedToFavoritesAt: storedFavorite.timestamp,
            totalFiles: 1 // Will be updated when video is played
        )
    }
    
    /// A favorite as it is saved
    private static func stored(_ video: CachedVideo) -> StoredFavorite {
        StoredFavorite(
            identifier: video.identifier,
            collection: video.collection,
            // As the Archive wrote them. Views clean them up for display.
            title: video.metadata.metadata?.title ?? video.title,
            description: video.metadata.metadata?.description ?? video.description,
            videoURLString: video.videoURL.absoluteString,
            // JSON can't hold NaN or infinity, and one bad number would stop every favorite from being saved
            startPosition: video.startPosition.isFinite ? video.startPosition : 0,
            timestamp: video.addedToFavoritesAt
        )
    }
    
    @discardableResult
    func saveFavorites() -> Bool {
        let storedFavorites = self.storedFavorites
        do {
            defaults.set(try encoder.encode(storedFavorites), forKey: Self.favoritesKey)
            Logger.metadata.debug("Saved \(storedFavorites.count) favorites to UserDefaults")
            return true
        } catch {
            Logger.metadata.error("Failed to save favorites: \(error)")
            return false
        }
    }
    
    // MARK: - Sync
    
    /// The list as it is saved
    var storedFavorites: [StoredFavorite] { favorites.map(Self.stored) }
    
    /// The bytes as they are stored, with whatever is damaged in them
    var storedData: Data? { defaults.data(forKey: Self.favoritesKey) }
    
    /// Puts another list, newest first, in the place of the present one. Publishes and saves once, and not at all when
    /// it is the same. Reports nothing.
    /// - Returns: False when it could not be saved. Nothing is changed then.
    func apply(_ stored: [StoredFavorite]) -> Bool {
        let old = favorites
        let present = Dictionary(old.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        let new = stored.compactMap { favorite -> CachedVideo? in
            // One that stays the same keeps its object, with all that was loaded for it
            if let video = present[favorite.identifier], [Self.stored(video)].isSame(as: [favorite]) { return video }
            return Self.video(from: favorite)
        }
        guard !new.map(Self.stored).isSame(as: old.map(Self.stored)) else { return true }
        favorites = new
        guard saveFavorites() else {
            favorites = old
            return false
        }
        return true
    }
    
    /// Puts back bytes from a copy, exactly as they were
    func replaceStoredData(_ data: Data?) {
        defaults.set(data, forKey: Self.favoritesKey)
        loadFavorites()
    }
    
    // MARK: - Hearts
    
    func addFavorite(_ video: CachedVideo) {
        if !isFavorite(video) {
            // Create a new video with the current timestamp
            let videoWithTimestamp = CachedVideo(
                identifier: video.identifier,
                collection: video.collection,
                metadata: video.metadata,
                mp4File: video.mp4File,
                videoURL: video.videoURL,
                asset: video.asset,
                startPosition: video.startPosition,
                addedToFavoritesAt: Date(),
                totalFiles: video.totalFiles
            )
            // Insert at the beginning to maintain newest-first order
            favorites.insert(videoWithTimestamp, at: 0)
            saveFavorites()
            Logger.metadata.debug("Added video to favorites: \(video.identifier)")
            onUserChange?()
        }
    }
    
    func removeFavorite(_ video: CachedVideo) {
        guard isFavorite(video) else { return }
        favorites.removeAll { $0.identifier == video.identifier }
        saveFavorites()
        Logger.metadata.debug("Removed video from favorites: \(video.identifier)")
        onUserRemoval?([.favorite(video.identifier)])
        onUserChange?()
    }
    
    func isFavorite(_ video: CachedVideo) -> Bool {
        return favorites.contains { $0.identifier == video.identifier }
    }
    
    func isFavoriteIdentifier(_ identifier: String) -> Bool {
        return favorites.contains { $0.identifier == identifier }
    }
    
    func toggleFavorite(_ video: CachedVideo) {
        if isFavorite(video) {
            removeFavorite(video)
        } else {
            addFavorite(video)
        }
    }
    
    // New pagination support methods
    func getFavorites(page: Int = 0, pageSize: Int = 20) -> [CachedVideo] {
        // Favorites are already in newest-first order since we reversed them in loadFavorites
        let startIndex = page * pageSize
        let endIndex = min(startIndex + pageSize, favorites.count)
        
        if startIndex >= favorites.count {
            return []
        }
        
        return Array(favorites[startIndex..<endIndex])
    }
    
    var totalFavorites: Int {
        return favorites.count
    }
    
    func hasMoreFavorites(currentCount: Int) -> Bool {
        return currentCount < favorites.count
    }
}

private extension [StoredFavorite] {
    func isSame(as other: [StoredFavorite]) -> Bool {
        SyncLists(presets: [], favorites: self).sameFavoritesStored(as: SyncLists(presets: [], favorites: other))
    }
}
