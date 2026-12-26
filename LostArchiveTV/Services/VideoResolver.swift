//
//  VideoResolver.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation
import OSLog

/// One place a video can be played from: a copy of it, on one address.
struct PlaybackSource: Equatable, Sendable {
    let file: ArchiveFile
    /// Where to stream from now. Can name a server, so never store it.
    let playURL: URL
    /// The permanent address of the same file, for favorites.
    let downloadURL: URL

    /// Straight from a server that holds the item, without the redirect of the permanent address.
    var isDirect: Bool { playURL != downloadURL }
}

/// A video together with every other way to play it.
struct ResolvedVideo {
    /// Set up for the first source.
    let video: CachedVideo
    /// All sources, best first. They all hold the same video.
    let sources: [PlaybackSource]
    /// Pictures to show until the video plays, best first: a frame near the start, then the item's picture.
    var stillFrames: [URL] = []
    /// The video's asset holds its first seconds already.
    var primed: PrimedStart?
    /// Its first seconds are on their way, for the row that was tapped.
    var rowLoad: RowLoad?
    /// The sources come from the item's list of files, and not only from an address that was stored long ago.
    var isListed = true
}

extension ResolvedVideo {
    /// The same video under the title and description of the list it is in. Without them it keeps its own.
    func described(title: String?, description: String?) -> ResolvedVideo {
        let own = video.metadata
        let item = ItemMetadata(identifier: own.metadata?.identifier ?? video.identifier, title: title ?? own.metadata?.title,
                                description: description ?? own.metadata?.description)
        var metadata = ArchiveMetadata(files: own.files, metadata: item)
        metadata.server = own.server
        metadata.dir = own.dir
        metadata.alternates = own.alternates
        let described = video.replacing(asset: video.asset, startPosition: video.startPosition, metadata: metadata)
        described.prepareText()
        return ResolvedVideo(video: described, sources: sources, stillFrames: stillFrames, primed: primed, isListed: isListed)
    }
}

/// Turns a feed entry into a playable video. The single place for file choice, addresses and start position.
///
/// The asset plays straight from the item's server when the metadata names one. `videoURL` is always the
/// permanent `/download/` address: that is what favorites store, and what the queue falls back to.
struct VideoResolver: Sendable {
    let archiveService: ArchiveService
    var servers = ServerRecord.shared
    var startsAtBeginning: @Sendable () -> Bool = { PlaybackPreferences.shared.alwaysStartAtBeginning }
    /// Which of the possible places a video starts from, see `StartPositionPolicy`.
    var startShare: @Sendable (_ identifier: String) -> Double = { _ in .random(in: 0..<1) }

    /// Picks one video of an item. Items with several videos avoid the ones already in the feed.
    func resolve(_ descriptor: FeedDescriptor) async throws -> ResolvedVideo {
        let identifier = descriptor.identifier
        let metadata = try await archiveService.fetchMetadata(for: identifier.identifier, refresh: descriptor.isRetry)
        let files = await archiveService.findPlayableFiles(in: metadata)
        guard let file = await choose(from: files, for: descriptor) else { throw PlayableFileSelector.reasonForNothing(in: metadata.files) }
        let start = StartPositionPolicy.startPosition(duration: file.duration, startsAtBeginning: startsAtBeginning(),
                                                      share: startShare(identifier.identifier))
        return try Self.resolved(identifier: identifier, metadata: metadata, file: file, totalFiles: files.count,
                                 startPosition: start, servers: servers)
    }

    private func choose(from files: [ArchiveFile], for descriptor: FeedDescriptor) async -> ArchiveFile? {
        if let chosen = descriptor.chosenFile, let same = files.first(where: { $0.name == chosen }) { return same }
        let unseen = files.filter { !descriptor.avoidedFiles.contains($0.name) }
        return await archiveService.selectFilePreferringLongerDurations(from: unseen.isEmpty ? files : unseen)
    }

    /// Prepares a stored favorite: the same video and start position, with a current address and file count.
    /// If the metadata cannot be read, the stored address is used as it is. When that has failed too, an answer without a list
    /// of files is passed on, because only then can the item be found to be gone.
    func resolve(favorite: CachedVideo, isRetry: Bool = false) async throws -> ResolvedVideo {
        let identifier = favorite.identifier
        let start = startsAtBeginning() ? 0 : favorite.startPosition
        let name = ArchiveAddress.fileName(inDownloadURL: favorite.videoURL, identifier: identifier)
        let metadata: ArchiveMetadata
        do {
            metadata = try await archiveService.fetchMetadata(for: identifier, refresh: isRetry)
        } catch PlaybackFailure.itemIsDark {
            throw PlaybackFailure.itemIsDark
        } catch PlaybackFailure.itemMissing where isRetry {
            throw PlaybackFailure.itemMissing
        } catch {
            try Task.checkCancellation()
            Logger.metadata.warning("No metadata for favorite \(identifier), using its stored address")
            return Self.stored(favorite, name: name, start: start, totalFiles: favorite.totalFiles)
        }

        if metadata.files.isEmpty, isRetry { throw PlaybackFailure.itemMissing }
        let count = PlayableFileSelector.selectFiles(from: metadata.files).count
        guard let file = Self.file(ofFavorite: name, in: metadata.files) else {
            var stored = Self.stored(favorite, name: name, start: start, totalFiles: max(count, 1))
            // The list is complete, and says that the file is gone
            stored.isListed = !metadata.files.isEmpty
            return stored
        }
        if file.isPrivate { throw PlaybackFailure.everyVideoPrivate }
        let current = try Self.resolved(
            identifier: ArchiveIdentifier(identifier: identifier, collection: favorite.collection),
            metadata: metadata, file: file, totalFiles: max(count, 1), startPosition: start,
            servers: servers)
        return ResolvedVideo(
            video: favorite.replacing(asset: current.video.asset, startPosition: start, totalFiles: max(count, 1),
                                      videoURL: current.video.videoURL, mp4File: file),
            sources: current.sources, stillFrames: current.stillFrames)
    }

    /// The stored file, or a copy of the same video when it is gone. If neither exists, an item with one video leaves
    /// no doubt. With several, any choice could be the wrong video.
    static func file(ofFavorite name: String?, in files: [ArchiveFile]) -> ArchiveFile? {
        if let name {
            let same = files.first { $0.name == name }
            if let same, !same.isPrivate { return same }
            if let copy = PlayableFileSelector.copies(ofMissing: name, in: files).first ?? same { return copy }
        }
        let videos = PlayableFileSelector.selectFiles(from: files)
        return videos.count == 1 ? videos.first : nil
    }

    private static func stored(_ favorite: CachedVideo, name: String?, start: Double, totalFiles: Int) -> ResolvedVideo {
        // Rebuilt from the name, because older versions of the app stored addresses unescaped
        let url = name.flatMap { ArchiveAddress.download(identifier: favorite.identifier, file: $0) } ?? favorite.videoURL
        return ResolvedVideo(
            video: favorite.replacing(asset: ArchiveAddress.asset(url: url), startPosition: start, totalFiles: totalFiles),
            sources: [PlaybackSource(file: favorite.mp4File, playURL: url, downloadURL: url)],
            stillFrames: [ArchiveAddress.itemPicture(identifier: favorite.identifier)].compactMap { $0 }, isListed: false)
    }

    /// - Parameter file: the copy to play first. The other copies of the same video follow, best first. Each comes from
    ///   the server that is faster at the moment, then from the other one.
    static func resolved(identifier: ArchiveIdentifier, metadata: ArchiveMetadata, file: ArchiveFile, totalFiles: Int,
                         startPosition: Double, servers: ServerRecord) throws -> ResolvedVideo {
        let id = identifier.identifier
        let others = PlayableFileSelector.copies(of: file.name, in: metadata.files).filter { $0.name != file.name }
        let sources = servers.ordered(([file] + others).flatMap { copy -> [PlaybackSource] in
            guard let download = ArchiveAddress.download(identifier: id, file: copy.name) else { return [] }
            return (ArchiveAddress.allDirect(metadata: metadata, file: copy.name) + [download])
                .map { PlaybackSource(file: copy, playURL: $0, downloadURL: download) }
        })
        guard let first = sources.first else { throw PlaybackFailure.fileMissing }

        let frame = StillFrameSelector.frame(of: file, near: startPosition, in: metadata.files).flatMap {
            ArchiveAddress.direct(metadata: metadata, file: $0.name) ?? ArchiveAddress.download(identifier: id, file: $0.name)
        }
        let video = CachedVideo(identifier: id, collection: identifier.collection, metadata: metadata,
                                mp4File: first.file, videoURL: first.downloadURL,
                                asset: ArchiveAddress.asset(url: first.playURL), startPosition: startPosition,
                                addedToFavoritesAt: nil, totalFiles: totalFiles)
        video.prepareText()
        return ResolvedVideo(video: video, sources: sources,
                             stillFrames: [frame, ArchiveAddress.itemPicture(identifier: id)].compactMap { $0 })
    }
}

extension CachedVideo {
    /// The same video from another source. Everything but the address stays as it was.
    /// - Parameter asset: when it was opened from that source already.
    func playing(from source: PlaybackSource, asset: AVURLAsset? = nil) -> CachedVideo {
        replacing(asset: asset ?? ArchiveAddress.asset(url: source.playURL), startPosition: startPosition,
                  videoURL: source.downloadURL, mp4File: source.file)
    }

    /// Cleans the title and description up now, in the background. The main thread finds them ready.
    fileprivate func prepareText() { _ = (title, description) }

    fileprivate func replacing(asset: AVURLAsset, startPosition: Double, totalFiles: Int? = nil, videoURL: URL? = nil,
                               mp4File: ArchiveFile? = nil, metadata: ArchiveMetadata? = nil) -> CachedVideo {
        CachedVideo(identifier: identifier, collection: collection, metadata: metadata ?? self.metadata,
                    mp4File: mp4File ?? self.mp4File, videoURL: videoURL ?? self.videoURL, asset: asset,
                    startPosition: startPosition, addedToFavoritesAt: addedToFavoritesAt,
                    totalFiles: totalFiles ?? self.totalFiles)
    }
}
