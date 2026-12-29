//
//  RowLoad.swift
//  LostArchiveTV
//

import AVFoundation

/// Loads the first seconds of the video of one list row. When its server is slow or fails, another one that holds the same
/// file gets a try beside it, and the first that is done is used.
///
/// A tap does not end it: the queue goes on with the very players that load here, see `PlaybackQueue+RowLoad`.
@MainActor
final class RowLoad {
    /// Seconds until the other server is asked as well, and half of that when the file is not even open. Of the rows whose server is
    /// not slow, nearly all are done by then.
    nonisolated static let usualPatience = 2.0

    /// The video, from the server that was first.
    private(set) var video: ResolvedVideo
    private(set) var first: AssetPrimer
    private(set) var second: (primer: AssetPrimer, source: PlaybackSource)?
    /// What the video starts with, by the player that decoded it.
    private var pictures: [ObjectIdentifier: LatePicture] = [:]

    private let patience: AssetPrimer.Patience
    private let secondAfter: Double
    private let onPicture: @MainActor (Data) -> Void
    private var isStopped = false
    private var result: CheckedContinuation<PrimedStart?, Never>?
    private var timer: Task<Void, Never>?

    /// Asked several times a second. Loading stops when the answer is no.
    var isWanted: () -> Bool = { true } { didSet { first.isWanted = isWanted } }
    /// Whether another server may be asked now.
    var mayAskSecond: () -> Bool = { true }

    /// The asset is of no use any more, either.
    var hasFailed: Bool { first.hasFailed && second?.primer.hasFailed ?? true }
    /// It ended by itself, without a result. Another attempt would end in the same way.
    var gaveUp: Bool { first.gaveUp || second?.primer.gaveUp ?? false }
    var bytes: Int64 { first.bytes + (second?.primer.bytes ?? 0) }

    /// - Parameter onPicture: gets what the video starts with. It can come a moment after the result.
    /// - Parameter film: of a video from the byte store, with an asset from it. The caller keeps the film.
    init(_ video: ResolvedVideo, patience: AssetPrimer.Patience = .init(), secondAfter: Double = usualPatience,
         film: (session: FilmSession, asset: AVURLAsset)? = nil,
         onPicture: @escaping @MainActor (Data) -> Void = { _ in }) {
        self.video = video
        self.patience = patience
        self.secondAfter = secondAfter
        self.onPicture = onPicture
        first = AssetPrimer(video.video, patience: patience, film: film)
    }

    /// - Returns: nil when the video cannot play, when nothing more comes, or when `stop` or a tap came first.
    func run() async -> PrimedStart? {
        guard !isStopped else { return nil }
        return await withCheckedContinuation { continuation in
            result = continuation
            start(first)
            timer = Task { [weak self, secondAfter] in
                do {
                    try await Task.sleep(for: .seconds(secondAfter / 2))
                    if self?.first.isOpened == false { self?.askSecond() }
                    try await Task.sleep(for: .seconds(secondAfter / 2))
                    self?.askSecond()
                } catch {}
            }
        }
    }

    /// Lets the players go at once. What has loaded stays in the asset.
    func stop() {
        guard !isStopped else { return }
        end(nil)
        first.stop()
        second?.primer.stop()
    }

    private func start(_ primer: AssetPrimer) {
        // The player's observer keeps this closure, so it must not keep the player
        let id = ObjectIdentifier(primer), late = LatePicture()
        pictures[id] = late
        Task {
            let primed = await primer.run { late.picture = $0 }
            self.primerEnded(primer, primed)
        }
    }

    /// The same file from another server that holds it. The permanent address is slow, and leads to one of these. A film from the
    /// byte store takes its bytes from all of them anyway.
    private func askSecond() {
        guard !isStopped, second == nil, let current = video.sources.first, current.method == .direct, mayAskSecond(),
              let source = video.sources.first(where: { $0.isDirect && $0.file.name == current.file.name && $0.directURL != current.directURL })
        else { return }
        let primer = AssetPrimer(video.video.playing(from: source), patience: patience)
        primer.isWanted = isWanted
        second = (primer, source)
        SwipeMetrics.event("row_second", ["id": video.video.identifier, "first": current.host, "second": source.host,
                                          "mb": String(format: "%.1f", Double(first.bytes) / 1_000_000)])
        start(primer)
    }

    private func primerEnded(_ primer: AssetPrimer, _ primed: PrimedStart?) {
        guard !isStopped else { return }
        guard let primed else {
            // Nobody wants it, or its server is no good
            if primer === first, primer.hasFailed || primer.gaveUp { askSecond() }
            let isOver = first.isOver && second?.primer.isOver ?? true
            return isOver ? end(nil) : ()
        }
        if let second, primer === second.primer {
            discard(first)
            first = primer
            video = video.leading(with: second.source, asset: primer.asset)
        } else if let second {
            discard(second.primer)
        }
        second = nil
        end(primed)
        // It can come later than the result, when this object is gone
        pictures[ObjectIdentifier(primer)]?.taker = onPicture
    }

    /// Nobody will use its asset. Its requests go on for a minute otherwise, also without a player.
    private func discard(_ primer: AssetPrimer) {
        primer.stop()
        primer.asset.cancelLoading()
    }

    private func end(_ primed: PrimedStart?) {
        isStopped = true
        timer?.cancel()
        result?.resume(returning: primed)
        result = nil
    }

    // MARK: - After a tap

    /// A player that goes on loading, with its picture when it is known, or soon.
    struct Player {
        let primer: AssetPrimer
        let picture: LatePicture
    }

    /// Gives the players to the queue, with everything that is on its way. Nil when none is left.
    func handOver() -> (lead: Player, other: (player: Player, source: PlaybackSource)?)? {
        guard !isStopped else { return nil }
        end(nil)
        if first.isOver, let second {
            guard !second.primer.isOver else { return nil }
            first = second.primer
            video = video.leading(with: second.source, asset: second.primer.asset)
            self.second = nil
        }
        guard !first.isOver else { return nil }
        let other = second.flatMap { $0.primer.isOver ? nil : (player: player($0.primer), source: $0.source) }
        return (player(first), other)
    }

    private func player(_ primer: AssetPrimer) -> Player { Player(primer: primer, picture: pictures[ObjectIdentifier(primer)] ?? LatePicture()) }
}

/// The first picture of a player that changes hands. It is made in the background, so it can come after that, and then the new owner gets it.
@MainActor
final class LatePicture {
    var picture: Data? { didSet { pass() } }
    var taker: (@MainActor (Data) -> Void)? { didSet { pass() } }

    private func pass() { if let picture { taker?(picture) } }
}

private extension ResolvedVideo {
    /// The same video with another source in front, which its asset was opened from.
    func leading(with source: PlaybackSource, asset: AVURLAsset) -> ResolvedVideo {
        var video = ResolvedVideo(video: video.playing(from: source, asset: asset), sources: [source] + sources.filter { $0 != source },
                                  stillFrames: stillFrames)
        video.isListed = isListed
        return video
    }
}
