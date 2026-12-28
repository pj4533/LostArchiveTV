//
//  PictureShapes.swift
//  LostArchiveTV
//

import Foundation

/// Where the picture is in each file, for the views that show it without the black bars that are part of the file.
///
/// It measures the picture that every way of playing makes for `QueueSlot.picture`. Only when that one shows bars does it load
/// a few of the Archive's small pictures, which prove that the whole film has them. That is about one film in seven, and 40 to
/// 220 kB for each. Kept in memory only, so that nothing wrong outlives the launch.
@MainActor
final class PictureShapes {
    static let shared = PictureShapes()

    /// - Returns: nil when the server says that there is none.
    typealias Loader = @Sendable (URL) async throws -> Data?

    private struct Film {
        var evidence = PictureEvidence()
        var crop: PictureCrop?
        /// The small pictures that have not answered. Nil before anybody has asked for them.
        var missing: [URL]?
        var isLoading = false
    }

    private static let mostFilms = 300
    nonisolated private static let mostSmall = 8

    private let load: Loader
    private var films: [VideoKey: Film] = [:]
    /// Oldest first.
    private var order: [VideoKey] = []
    private let slots = NSHashTable<QueueSlot>.weakObjects()
    /// One picture after the other, because several films can get theirs at the same moment. Not at a lower priority: on a busy
    /// device nothing was measured for half a minute, and the bars stayed.
    nonisolated private static let measuring = DispatchQueue(label: "PictureShapes", qos: .userInitiated)

    init(load: @escaping Loader = { try await StillFrameLoader.data(from: $0) }) { self.load = load }

    /// The slot is told whenever the crop of its file changes.
    func register(_ slot: QueueSlot) { slots.add(slot) }

    func crop(of video: CachedVideo?) -> PictureCrop? { video.flatMap { films[$0.pictureKey]?.crop } }

    /// - Parameter picture: decoded from this very file, whole and in its shape.
    func note(_ picture: Data, of video: CachedVideo) {
        Task {
            guard let found = await Self.measured({ PictureBars.decoded(picture) }) else { return }
            let key = video.pictureKey
            remember(key)
            films[key]?.evidence.add(decoded: found.bars, aspect: found.aspect)
            await lookFurther(key, video)
        }
    }

    /// Loads what is missing for a proof, and then decides.
    private func lookFurther(_ key: VideoKey, _ video: CachedVideo) async {
        guard let film = films[key], !film.isLoading else { return }
        guard film.evidence.showsBars, film.missing?.isEmpty != true else { return decide(key) }
        films[key]?.isLoading = true
        let addresses: [URL]
        if let missing = film.missing { addresses = missing } else { addresses = await Self.measured { Self.smallPictures(of: video) } }

        var missing = addresses
        let aspect = film.evidence.aspect
        await withTaskGroup(of: (URL, PictureBars?)?.self) { group in
            for url in addresses {
                group.addTask { [load] in
                    // Without an answer it is asked for again when the film has another picture
                    do {
                        guard let data = try await load(url) else { return (url, nil) }
                        return (url, await Self.measured { PictureBars.small(data, ofShape: aspect) })
                    } catch {
                        return nil
                    }
                }
            }
            for await case let (url, bars)? in group {
                missing.removeAll { $0 == url }
                if let bars { films[key]?.evidence.add(small: bars) }
            }
        }
        films[key]?.missing = missing
        films[key]?.isLoading = false
        decide(key)
    }

    private func decide(_ key: VideoKey) {
        guard let film = films[key], !film.isLoading else { return }
        let crop = film.missing?.isEmpty == true ? film.evidence.crop : nil
        guard crop != film.crop else { return }
        films[key]?.crop = crop
        SwipeMetrics.event("crop", ["id": key.item, "x": String(format: "%.4f", crop?.x ?? 0), "y": String(format: "%.4f", crop?.y ?? 0)])
        for slot in slots.allObjects where slot.video?.pictureKey == key { slot.updateCrop() }
    }

    private func remember(_ key: VideoKey) {
        guard films[key] == nil else { return }
        films[key] = Film()
        order.append(key)
        if order.count > Self.mostFilms { films[order.removeFirst()] = nil }
    }

    /// The first two, because an opening can have another shape than the film, the last one, and others from between.
    nonisolated static func smallPictures(of video: CachedVideo) -> [URL] {
        let frames = StillFrameSelector.frames(of: video.mp4File, in: video.metadata.files), count = frames.count
        let chosen = count <= mostSmall ? Array(0..<count)
            : [0, 1] + (1...(mostSmall - 3)).map { 1 + $0 * (count - 2) / (mostSmall - 2) } + [count - 1]
        return chosen.compactMap { index in
            ArchiveAddress.direct(metadata: video.metadata, file: frames[index].name)
                ?? ArchiveAddress.download(identifier: video.identifier, file: frames[index].name)
        }
    }

    nonisolated private static func measured<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { continuation in measuring.async { continuation.resume(returning: work()) } }
    }
}

extension CachedVideo {
    /// Another copy of the video can have other bars.
    fileprivate var pictureKey: VideoKey { VideoKey(item: identifier, file: mp4File.name) }
}
