//
//  PictureShapes.swift
//  LostArchiveTV
//

import Foundation

/// Where the picture is in each file, for the views that show it without the black bars that are part of the file.
///
/// It measures the picture that every way of playing makes for `QueueSlot.picture`. Unless that one is lit up to its edges, it loads
/// a few of the Archive's small pictures, 40 to 220 kB. When they do not show the whole file either, it loads nearly all the
/// others, because a scene in another shape or a text in a bar can be anywhere. Kept in memory only, so that nothing wrong outlives
/// the launch.
@MainActor
final class PictureShapes {
    static let shared = PictureShapes()

    /// - Returns: nil when the server says that there is none.
    typealias Loader = @Sendable (URL) async throws -> Data?

    private struct Film {
        var evidence = PictureEvidence()
        var crop: PictureCrop?
        /// The small pictures that have not answered: a few, and then the others. Nil before anybody has asked for them.
        var missing: [[URL]]?
        var isLoading = false
    }

    private static let mostFilms = 300
    /// How many small pictures are looked at first, and in all. A text that is there for a twentieth of a film is in one of 60 with
    /// a chance of 95%.
    nonisolated private static let few = 8, mostSmall = 60
    /// How many small pictures are on their way at once, for one film and for how many films. The queue prepares many films at the
    /// same time. All together would be done after half a minute, and the next one no sooner than the last.
    private static let mostAtOnce = 3, mostFilmsAtOnce = 2

    private let load: Loader
    private var films: [VideoKey: Film] = [:]
    /// Oldest first.
    private var order: [VideoKey] = []
    private let slots = NSHashTable<QueueSlot>.weakObjects()
    private var filmsAtOnce = 0
    private var waiting: [(key: VideoKey, turn: CheckedContinuation<Void, Never>)] = []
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
        guard film.evidence.mayHaveBars, film.missing?.isEmpty != true else { return decide(key) }
        films[key]?.isLoading = true
        await waitForTurn(key)
        defer { endTurn() }
        if film.missing == nil {
            let addresses = await Self.measured { Self.smallPictures(of: video) }
            films[key]?.missing = [addresses.few, addresses.others].filter { !$0.isEmpty }
        }
        while films[key]?.evidence.mayHaveBars == true, let addresses = films[key]?.missing?.first {
            let missing = await load(addresses, for: key, ofShape: film.evidence.aspect)
            guard missing.isEmpty else {
                // Without an answer they are asked for again when the film has another picture
                films[key]?.missing?[0] = missing
                break
            }
            films[key]?.missing?.removeFirst()
        }
        films[key]?.isLoading = false
        decide(key)
    }

    private func waitForTurn(_ key: VideoKey) async {
        if filmsAtOnce < Self.mostFilmsAtOnce { return filmsAtOnce += 1 }
        await withCheckedContinuation { waiting.append((key, $0)) }
    }

    /// The nearest film was prepared first. But one that somebody has landed on comes before all others.
    private func endTurn() {
        guard !waiting.isEmpty else { return filmsAtOnce -= 1 }
        let visited = Set(slots.allObjects.filter(\.isVisited).compactMap { $0.video?.pictureKey })
        waiting.remove(at: waiting.firstIndex { visited.contains($0.key) } ?? 0).turn.resume()
    }

    /// - Returns: those without an answer.
    private func load(_ addresses: [URL], for key: VideoKey, ofShape aspect: Double) async -> [URL] {
        var missing = addresses, waiting = addresses[...]
        await withTaskGroup(of: (url: URL, isAnswered: Bool, bars: PictureBars?).self) { group in
            func addNext() {
                guard let url = waiting.popFirst() else { return }
                group.addTask { [load] in
                    do {
                        guard let data = try await load(url) else { return (url, true, nil) }
                        return (url, true, await Self.measured { PictureBars.small(data, ofShape: aspect) })
                    } catch {
                        return (url, false, nil)
                    }
                }
            }
            for _ in 0..<Self.mostAtOnce { addNext() }
            for await result in group {
                addNext()
                if result.isAnswered { missing.removeAll { $0 == result.url } }
                if let bars = result.bars { films[key]?.evidence.add(small: bars) }
            }
        }
        return missing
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

    /// - Returns: a few that are far apart, with the first two, because an opening can have another shape than the film. Then others,
    ///   evenly from the whole film.
    nonisolated static func smallPictures(of video: CachedVideo) -> (few: [URL], others: [URL]) {
        let frames = StillFrameSelector.frames(of: video.mp4File, in: video.metadata.files), count = frames.count
        let chosen = count <= mostSmall ? Array(0..<count) : (0..<mostSmall).map { $0 * (count - 1) / (mostSmall - 1) }
        let first = chosen.count <= few ? chosen
            : ([0, 1] + (1...(few - 3)).map { 1 + $0 * (chosen.count - 2) / (few - 2) } + [chosen.count - 1]).map { chosen[$0] }
        func address(_ index: Int) -> URL? {
            ArchiveAddress.direct(metadata: video.metadata, file: frames[index].name)
                ?? ArchiveAddress.download(identifier: video.identifier, file: frames[index].name)
        }
        return (first.compactMap(address), chosen.filter { !first.contains($0) }.compactMap(address))
    }

    nonisolated private static func measured<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { continuation in measuring.async { continuation.resume(returning: work()) } }
    }
}

extension CachedVideo {
    /// Another copy of the video can have other bars.
    fileprivate var pictureKey: VideoKey { VideoKey(item: identifier, file: mp4File.name) }
}
