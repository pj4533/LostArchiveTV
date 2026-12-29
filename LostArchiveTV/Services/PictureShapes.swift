//
//  PictureShapes.swift
//  LostArchiveTV
//

import Foundation

/// Where the picture is in each file, for the views that show it without the black bars that are part of the file.
///
/// It measures the picture that every way of playing makes for `QueueSlot.picture`. Unless that one is lit up to its edges, it loads
/// a few of the Archive's small pictures, 40 to 220 kB, and decides. When they do not show the whole file either, it loads nearly all
/// the others, because a scene in another shape or a text in a bar can be anywhere, and the first of these brings the whole file back.
/// Kept in memory only, so that nothing wrong outlives the launch.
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
        /// The few have answered, which is enough to decide.
        var isSampled = false
        var isLoading = false
        /// Whether a list row still wants to know.
        var isWanted: (@MainActor () -> Bool)?
    }

    private static let mostFilms = 300
    /// How many small pictures are looked at first, and in all. A text that is there for a twentieth of a film is in one of 60 with
    /// a chance of 95%.
    nonisolated private static let few = 8, mostSmall = 60
    /// How many small pictures are on their way at once, for one film and in all. The queue prepares many films at the same time. All
    /// together would be done after half a minute, and the next one no sooner than the last.
    private static let mostOfOne = 3, mostAtOnce = 6

    private let load: Loader
    /// How long to wait before the small pictures without an answer are asked for again. One that stays away keeps the whole file.
    private let pauses: [Duration]
    private var films: [VideoKey: Film] = [:]
    /// Oldest first.
    private var order: [VideoKey] = []
    private let slots = NSHashTable<QueueSlot>.weakObjects()
    private var onTheirWay = 0
    private var filmsBegun = 0
    /// Pictures that wait for their turn. False when nobody wants it any more.
    private var waiting: [(key: VideoKey, began: Int, turn: CheckedContinuation<Bool, Never>)] = []
    /// One picture after the other, because several films can get theirs at the same moment. Not at a lower priority: on a busy
    /// device nothing was measured for half a minute, and the bars stayed.
    nonisolated private static let measuring = DispatchQueue(label: "PictureShapes", qos: .userInitiated)

    init(pauses: [Duration] = [.seconds(1), .seconds(4), .seconds(15), .seconds(60)], load: @escaping Loader = { try await StillFrameLoader.data(from: $0) }) {
        self.pauses = pauses
        self.load = load
    }

    /// The slot is told whenever the crop of its file changes.
    func register(_ slot: QueueSlot) { slots.add(slot) }

    func crop(of video: CachedVideo?) -> PictureCrop? { video.flatMap { films[$0.pictureKey]?.crop } }

    /// - Parameters:
    ///   - picture: decoded from this very file, whole and in its shape.
    ///   - isWanted: whether to go on, when no slot has the file.
    func note(_ picture: Data, of video: CachedVideo, isWanted: (@MainActor () -> Bool)? = nil) {
        Task {
            guard let found = await Self.measured({ PictureBars.decoded(picture) }) else { return }
            let key = video.pictureKey
            remember(key)
            if let isWanted { films[key]?.isWanted = isWanted }
            films[key]?.evidence.add(decoded: found.bars, aspect: found.aspect)
            await lookFurther(key, video)
        }
    }

    /// Of a picture that is about to be shown. It can only end a crop.
    func note(_ bars: PictureBars, of video: CachedVideo) {
        let key = video.pictureKey
        guard let film = films[key], film.crop?.cuts(bars) == true else { return }
        films[key]?.evidence.add(decoded: bars, aspect: film.evidence.aspect)
        decide(key)
    }

    /// Loads what is missing for a proof, and then decides.
    private func lookFurther(_ key: VideoKey, _ video: CachedVideo) async {
        // Also while the others load: this picture can be the one that shows something in a bar
        decide(key)
        guard let film = films[key], !film.isLoading, film.evidence.mayHaveBars, film.missing?.isEmpty != true else { return }
        films[key]?.isLoading = true
        filmsBegun += 1
        let began = filmsBegun
        var pauses = pauses[...]
        // A favorite whose files could not be listed now can have them later
        if film.missing == nil, !video.metadata.files.isEmpty {
            let addresses = await Self.measured { Self.smallPictures(of: video) }
            films[key]?.missing = [addresses.few, addresses.others].filter { !$0.isEmpty }
        }
        while films[key]?.evidence.mayHaveBars == true, let addresses = films[key]?.missing?.first {
            let missing = await load(addresses, for: key, began, ofShape: film.evidence.aspect)
            if missing.isEmpty {
                films[key]?.missing?.removeFirst()
                films[key]?.isSampled = true
                decide(key)
                continue
            }
            films[key]?.missing?[0] = missing
            // The last pause again and again, as long as somebody has the film: the network can come back at any time
            guard distances()[key] != nil, let pause = pauses.first else { break }
            if pauses.count > 1 { pauses.removeFirst() }
            try? await Task.sleep(for: pause)
        }
        films[key]?.isLoading = false
    }

    // MARK: - Taking turns

    /// How far away the films are that somebody has. A list row counts as the farthest.
    private func distances() -> [VideoKey: Int] {
        var distances = films.compactMapValues { $0.isWanted?() == true ? Int.max : nil }
        for slot in slots.allObjects {
            guard let key = slot.video?.pictureKey else { continue }
            distances[key] = min(distances[key] ?? .max, slot.distance)
        }
        return distances
    }

    /// Every picture waits for itself, so a film that somebody lands on does not wait until others have all of theirs.
    private func waitForTurn(_ key: VideoKey, _ began: Int) async -> Bool {
        guard distances()[key] != nil else { return false }
        if onTheirWay < Self.mostAtOnce {
            onTheirWay += 1
            return true
        }
        return await withCheckedContinuation { waiting.append((key, began, $0)) }
    }

    /// The nearest film goes on, and of two at the same distance the one that began first. Those that nobody has any more end.
    private func endTurn() {
        onTheirWay -= 1
        guard !waiting.isEmpty else { return }
        let distances = distances(), gone = waiting.filter { distances[$0.key] == nil }
        waiting.removeAll { distances[$0.key] == nil }
        gone.forEach { $0.turn.resume(returning: false) }
        func rank(_ index: Int) -> (Int, Int) { (distances[waiting[index].key] ?? .max, waiting[index].began) }
        guard let next = waiting.indices.min(by: { rank($0) < rank($1) }) else { return }
        onTheirWay += 1
        waiting.remove(at: next).turn.resume(returning: true)
    }

    private typealias Answer = (url: URL, isAnswered: Bool, bars: PictureBars?)

    private func answer(_ url: URL, for key: VideoKey, _ began: Int, ofShape aspect: Double) async -> Answer {
        guard await waitForTurn(key, began) else { return (url, false, nil) }
        defer { endTurn() }
        do {
            guard let data = try await load(url) else { return (url, true, nil) }
            return (url, true, await Self.measured { PictureBars.small(data, ofShape: aspect) })
        } catch {
            return (url, false, nil)
        }
    }

    /// - Returns: those without an answer.
    private func load(_ addresses: [URL], for key: VideoKey, _ began: Int, ofShape aspect: Double) async -> [URL] {
        var missing = addresses, waiting = addresses[...]
        await withTaskGroup(of: Answer.self) { group in
            func addNext() {
                guard let url = waiting.popFirst() else { return }
                group.addTask { await self.answer(url, for: key, began, ofShape: aspect) }
            }
            for _ in 0..<Self.mostOfOne { addNext() }
            for await result in group {
                addNext()
                if result.isAnswered { missing.removeAll { $0 == result.url } }
                if let bars = result.bars {
                    films[key]?.evidence.add(small: bars)
                    decide(key)
                }
            }
        }
        return missing
    }

    // MARK: - What is known

    private func decide(_ key: VideoKey) {
        guard let film = films[key], film.isSampled else { return }
        let crop = film.evidence.crop
        guard crop != film.crop else { return }
        films[key]?.crop = crop
        SwipeMetrics.event("crop", ["id": key.item, "x": String(format: "%.4f", crop?.x ?? 0), "y": String(format: "%.4f", crop?.y ?? 0)])
        for slot in slots.allObjects where slot.video?.pictureKey == key { slot.updateCrop() }
    }

    private func remember(_ key: VideoKey) {
        guard films[key] == nil else { return }
        films[key] = Film()
        order.append(key)
        guard order.count > Self.mostFilms else { return }
        // Not one that somebody has. Its slot would keep the crop, and nothing could end that any more.
        let distances = distances()
        if let oldest = order.firstIndex(where: { distances[$0] == nil && $0 != key }) { films[order.remove(at: oldest)] = nil }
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
