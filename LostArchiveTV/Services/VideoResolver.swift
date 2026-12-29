//
//  VideoResolver.swift
//  LostArchiveTV
//

import AVFoundation
import Foundation
import OSLog

/// One way to play a video: a copy of it, and how that reaches the player. With `.direct` that is one address.
struct PlaybackSource: Equatable, Sendable {
    let file: ArchiveFile
    let method: PlaybackMethod
    /// Where the player loads from now. Can name a server, so never store it. Nil unless the method is `.direct`.
    let directURL: URL?
    /// For the byte store: every address of the file, in the order to try them. They can name servers too. Empty for `.direct`.
    let mirrors: [URL]
    /// The permanent address of the same file, for favorites.
    let downloadURL: URL
    /// AVFoundation cannot read the file itself, or leaves its sound out. So a part of it can only be saved from the film.
    let needsPieces: Bool
    /// The player shows the picture and leaves the sound out, without a word. Better than nothing.
    var isSilent = false
    /// Tells the ways to play a video apart, also those of one file.
    let id: String

    private init(file: ArchiveFile, method: PlaybackMethod, directURL: URL?, mirrors: [URL], downloadURL: URL, needsPieces: Bool) {
        self.file = file
        self.method = method
        self.directURL = directURL
        self.mirrors = mirrors
        self.downloadURL = downloadURL
        self.needsPieces = needsPieces
        id = "\(method.rawValue)|\(file.name)|\(directURL?.absoluteString ?? "")"
    }

    /// The player loads the address itself.
    static func direct(file: ArchiveFile, url: URL, download: URL) -> PlaybackSource {
        PlaybackSource(file: file, method: .direct, directURL: url, mirrors: [], downloadURL: download, needsPieces: false)
    }

    /// From the byte store, see `FilmSession`.
    static func stored(file: ArchiveFile, method: PlaybackMethod, mirrors: [URL], download: URL, needsPieces: Bool = false) -> PlaybackSource {
        PlaybackSource(file: file, method: method, directURL: nil, mirrors: mirrors, downloadURL: download, needsPieces: needsPieces)
    }

    /// Straight from a server that holds the item, without the redirect of the permanent address.
    var isDirect: Bool { method == .direct && directURL != downloadURL }
    var isStored: Bool { method != .direct }

    /// All places that this one loads from.
    var addresses: [URL] { directURL.map { [$0] } ?? mirrors }
    /// For the log. The store takes the servers as they come, so there is no single host.
    var host: String { directURL.map { $0.host ?? "" } ?? method.rawValue }

    /// A new asset. That of a stored film only keeps its place.
    var asset: AVURLAsset { directURL.map(ArchiveAddress.asset(url:)) ?? ArchiveAddress.placeholderAsset }
    /// For `FilmSessions`.
    var film: FilmSource { FilmSource(file: file, method: method, mirrors: mirrors) }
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
    /// Of the first source, when somebody has prepared it. It comes with one owner, and that passes to whoever takes it.
    var session: FilmSession?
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
        return ResolvedVideo(video: described, sources: sources, stillFrames: stillFrames, primed: primed, isListed: isListed, session: session)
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
    /// Which of the possible places a video starts from, see `StartPositionPolicy`. `seconds` is how much of it those are in.
    var startShare: @Sendable (_ identifier: String, _ file: String, _ seconds: Double) -> Double = {
        StartPlaces.shared.share(for: "\($0)/\($1)", seconds: $2)
    }
    /// The ways of playing that are switched on. Read for each video.
    var routing: @Sendable () -> MethodRouter.Settings = { .app }
    /// What was found out about files before. Nothing is examined here: a lookup never waits for that.
    var kinds = KindCache.shared

    /// Picks one video of an item. Items with several videos avoid the ones already in the feed.
    func resolve(_ descriptor: FeedDescriptor) async throws -> ResolvedVideo {
        let identifier = descriptor.identifier
        try Self.refuseBlocked(identifier.identifier)
        let metadata = try await archiveService.fetchMetadata(for: identifier.identifier, refresh: descriptor.isRetry)
        return try await resolve(descriptor, in: metadata)
    }

    func resolve(_ descriptor: FeedDescriptor, in metadata: ArchiveMetadata) async throws -> ResolvedVideo {
        let identifier = descriptor.identifier
        try Self.refuseBlocked(identifier.identifier)
        let settings = routing(), files = await archiveService.findPlayableFiles(in: metadata, settings: settings)
        let known = await known(of: files, identifier.identifier, metadata, settings)
        var left = files, reason: PlaybackFailure?
        while let file = await choose(from: left, for: descriptor) {
            let start = StartPositionPolicy.startPosition(duration: file.duration, startsAtBeginning: startsAtBeginning(),
                                                          share: startShare(identifier.identifier, file.name, StartPositionPolicy.latestStart(duration: file.duration ?? 0)))
            do {
                return try Self.resolved(identifier: identifier, metadata: metadata, file: file, totalFiles: files.count,
                                         startPosition: start, servers: servers, settings: settings, kinds: known)
            } catch PlaybackFailure.needs(let need) where descriptor.chosenFile == nil {
                // This build cannot play the video. The item can hold others that it can.
                reason = reason ?? .needs(need)
                left.removeAll { $0.name == file.name }
            }
        }
        throw reason ?? PlayableFileSelector.reasonForNothing(in: metadata.files, enabled: settings.methods)
    }

    /// The queue takes it for a video that this build has no way to play: it is passed over at once, and never asked for again.
    private static func refuseBlocked(_ identifier: String) throws {
        if BlockedItems.contains(identifier) { throw PlaybackFailure.needs(.method([])) }
    }

    /// What is known of these videos and their copies, by file name.
    private func known(of files: [ArchiveFile], _ item: String, _ metadata: ArchiveMetadata, _ settings: MethodRouter.Settings) async -> [String: MediaKind] {
        guard settings.methods != [.direct] else { return [:] }
        var found: [String: MediaKind] = [:]
        // The files are grouped once: a recording of a day can have 700 of them
        let names = Set(files.map(\.name))
        let copies = PlayableFileSelector.videos(in: metadata.files, settings: settings).filter { $0.contains { names.contains($0.name) } }.joined()
        for file in files + copies where found[file.name] == nil {
            found[file.name] = await kinds.kind(of: StoreFile(identifier: item, file: file, metadata: metadata))
        }
        return found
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
        try Self.refuseBlocked(identifier)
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
            return try await stored(favorite, name: name, start: start, totalFiles: favorite.totalFiles)
        }
        return try await resolve(favorite: favorite, in: metadata, isRetry: isRetry)
    }

    /// The same with the answer of the Archive.
    func resolve(favorite: CachedVideo, in metadata: ArchiveMetadata, isRetry: Bool = false) async throws -> ResolvedVideo {
        let identifier = favorite.identifier, start = startsAtBeginning() ? 0 : favorite.startPosition
        let name = ArchiveAddress.fileName(inDownloadURL: favorite.videoURL, identifier: identifier)
        if metadata.files.isEmpty, isRetry { throw PlaybackFailure.itemMissing }
        let settings = routing(), count = PlayableFileSelector.selectFiles(from: metadata.files, settings: settings).count
        guard let file = Self.file(ofFavorite: name, known: favorite.mp4File, in: metadata.files, settings: settings) else {
            var stored = try await stored(favorite, name: name, start: start, totalFiles: max(count, 1))
            // The list is complete, and says that the file is gone
            stored.isListed = !metadata.files.isEmpty
            return stored
        }
        if file.isPrivate { throw PlaybackFailure.everyVideoPrivate }
        let current = try Self.resolved(
            identifier: ArchiveIdentifier(identifier: identifier, collection: favorite.collection),
            metadata: metadata, file: file, totalFiles: max(count, 1), startPosition: start,
            servers: servers, settings: settings, kinds: await known(of: [file], identifier, metadata, settings))
        // With the list of files, which a stored favorite has not. Its small pictures are in there. The texts stay as they were stored.
        var listed = ArchiveMetadata(files: metadata.files, metadata: favorite.metadata.metadata ?? metadata.metadata)
        (listed.server, listed.dir, listed.alternates) = (metadata.server, metadata.dir, metadata.alternates)
        return ResolvedVideo(
            video: favorite.replacing(asset: current.video.asset, startPosition: start, totalFiles: max(count, 1),
                                      videoURL: current.video.videoURL, mp4File: file, metadata: listed),
            sources: current.sources, stillFrames: current.stillFrames)
    }

    /// The stored file, or a copy of the same video when it is gone. If neither exists, an item with one video leaves
    /// no doubt. With several, any choice could be the wrong video.
    /// - Parameter known: the file as it was when it became a favorite.
    static func file(ofFavorite name: String?, known: ArchiveFile? = nil, in files: [ArchiveFile],
                     settings: MethodRouter.Settings = .init()) -> ArchiveFile? {
        if let name {
            let same = files.first { $0.name == name }
            if let same, !same.isPrivate { return same }
            let missing = ArchiveFile(name: name, format: known?.format, size: nil, length: known?.length)
            if let copy = PlayableFileSelector.copies(ofMissing: missing, in: files, settings: settings).first ?? same { return copy }
        }
        let videos = PlayableFileSelector.selectFiles(from: files, settings: settings)
        return videos.count == 1 ? videos.first : nil
    }

    private func stored(_ favorite: CachedVideo, name: String?, start: Double, totalFiles: Int) async throws -> ResolvedVideo {
        // Rebuilt from the name, because older versions of the app stored addresses unescaped
        let url = name.flatMap { ArchiveAddress.download(identifier: favorite.identifier, file: $0) } ?? favorite.videoURL
        let file = favorite.mp4File, settings = routing(), direct = PlaybackSource.direct(file: file, url: url, download: url)
        var known: [String: MediaKind] = [:]
        if settings.methods != [.direct] {
            known[file.name] = await kinds.kind(of: PlaybackSource.stored(file: file, method: .indexed, mirrors: [url], download: url)
                .film.stored(identifier: favorite.identifier))
        }
        let sources = try Self.routed([file], direct: [direct], settings: settings, kinds: known) { _ in ([url], url) }
        return ResolvedVideo(
            video: favorite.replacing(asset: sources.first?.asset ?? direct.asset, startPosition: start, totalFiles: totalFiles),
            sources: sources,
            stillFrames: [ArchiveAddress.itemPicture(identifier: favorite.identifier)].compactMap { $0 }, isListed: false)
    }

    /// - Parameter file: the copy to play first. The other copies of the same video follow, best first. Each comes from
    ///   the server that is faster at the moment, then from the other one.
    /// - Parameters:
    ///   - settings: the ways of playing that are switched on.
    ///   - kinds: what is known of the copies, by file name.
    /// - Throws: `.needs` when no way that is switched on plays the video.
    static func resolved(identifier: ArchiveIdentifier, metadata: ArchiveMetadata, file: ArchiveFile, totalFiles: Int,
                         startPosition: Double, servers: ServerRecord, settings: MethodRouter.Settings = .init(),
                         kinds: [String: MediaKind] = [:]) throws -> ResolvedVideo {
        let id = identifier.identifier
        let copies = [file] + PlayableFileSelector.copies(of: file.name, in: metadata.files, settings: settings).filter { $0.name != file.name }
        func places(_ copy: ArchiveFile) -> (all: [URL], download: URL)? {
            guard let download = ArchiveAddress.download(identifier: id, file: copy.name) else { return nil }
            return (ArchiveAddress.allDirect(metadata: metadata, file: copy.name) + [download], download)
        }
        let direct = servers.ordered(copies.flatMap { copy -> [PlaybackSource] in
            places(copy).map { places in places.all.map { .direct(file: copy, url: $0, download: places.download) } } ?? []
        })
        let sources = try routed(copies, direct: direct, settings: settings, kinds: kinds, places: places)
        guard let first = sources.first else { throw PlaybackFailure.fileMissing }

        let frame = StillFrameSelector.frame(of: file, near: startPosition, in: metadata.files).flatMap {
            ArchiveAddress.direct(metadata: metadata, file: $0.name) ?? ArchiveAddress.download(identifier: id, file: $0.name)
        }
        let video = CachedVideo(identifier: id, collection: identifier.collection, metadata: metadata,
                                mp4File: first.file, videoURL: first.downloadURL,
                                asset: first.asset, startPosition: startPosition,
                                addedToFavoritesAt: nil, totalFiles: totalFiles)
        video.prepareText()
        return ResolvedVideo(video: video, sources: sources,
                             stillFrames: [frame, ArchiveAddress.itemPicture(identifier: id)].compactMap { $0 })
    }

    /// Every way to play these copies of one video, best first.
    ///
    /// - Parameters:
    ///   - direct: the addresses that the player can load itself, in the order to try them. As long as no other method is switched on,
    ///     they are the answer, and nobody else is asked.
    ///   - places: all addresses of a file for the byte store, and the permanent one.
    static func routed(_ copies: [ArchiveFile], direct: [PlaybackSource], settings: MethodRouter.Settings, kinds: [String: MediaKind],
                       places: (ArchiveFile) -> (all: [URL], download: URL)?) throws -> [PlaybackSource] {
        guard settings.methods != [.direct] else { return direct }
        let decodes: (MediaKind.Picture) -> Bool? = { DeviceDecoders.shared.knows($0) ? true : nil }
        switch MethodRouter.routes(for: copies, kinds: kinds, settings: settings, decodes: decodes) {
        case .play(let routes):
            return routes.flatMap { route -> [PlaybackSource] in
                guard route.method != .direct else {
                    return direct.filter { $0.file.name == route.file.name }.map {
                        var source = $0
                        source.isSilent = route.isSilent
                        return source
                    }
                }
                guard let (all, download) = places(route.file) else { return [] }
                // The servers in the order in which the player would try them: the one that is faster at the moment comes first here too
                let known = direct.filter { $0.file.name == route.file.name }.compactMap(\.directURL)
                let mirrors = known + all.filter { !known.contains($0) }
                return [.stored(file: route.file, method: route.method, mirrors: mirrors, download: download,
                                needsPieces: route.method != .indexed || !MethodRouter.isReadWhole(kinds[route.file.name]))]
            }
        case .setAside(let need): throw PlaybackFailure.needs(need)
        // Looks empty. Proving that takes the whole file, so for now it is only a video that no way plays.
        case .nothing: throw PlaybackFailure.needs(.method([]))
        }
    }
}

extension CachedVideo {
    /// The same video from another source. Everything but the address stays as it was.
    /// - Parameter asset: when it was opened from that source already.
    func playing(from source: PlaybackSource, asset: AVURLAsset? = nil) -> CachedVideo {
        replacing(asset: asset ?? source.asset, startPosition: startPosition,
                  videoURL: source.downloadURL, mp4File: source.file)
    }

    /// Cleans the title and description up now, in the background. The main thread finds them ready.
    fileprivate func prepareText() { _ = (title, description) }

    /// The same video from another start.
    func starting(at place: Double) -> CachedVideo { replacing(asset: asset, startPosition: place) }

    fileprivate func replacing(asset: AVURLAsset, startPosition: Double, totalFiles: Int? = nil, videoURL: URL? = nil,
                               mp4File: ArchiveFile? = nil, metadata: ArchiveMetadata? = nil) -> CachedVideo {
        CachedVideo(identifier: identifier, collection: collection, metadata: metadata ?? self.metadata,
                    mp4File: mp4File ?? self.mp4File, videoURL: videoURL ?? self.videoURL, asset: asset,
                    startPosition: startPosition, addedToFavoritesAt: addedToFavoritesAt,
                    totalFiles: totalFiles ?? self.totalFiles)
    }
}
