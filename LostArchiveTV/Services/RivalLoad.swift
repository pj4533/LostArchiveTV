//
//  RivalLoad.swift
//  LostArchiveTV
//

import AVFoundation

/// A second attempt to load a video while the first one goes on: from another server, or in another way.
///
/// Leaving a slow server for another one throws away what has arrived, and the other may be no faster. Here the first
/// one that can play is used, and the other is let go. See `PlaybackQueue+Race`.
///
/// A rival that plays a film from the byte store is one of the owners of its `FilmSession`, until a slot takes the film over or
/// the rival is stopped. Its player exists only once the film is made as far as a start needs, see `PlaybackQueue+Films`.
@MainActor
final class RivalLoad {
    let source: PlaybackSource
    private(set) var asset: AVURLAsset?
    private(set) var player: AVPlayer?
    private(set) var observer: PlayerItemObserver?
    /// The film, while the rival is the one who keeps it.
    private(set) var session: FilmSession?
    let began: Double
    /// Where it was told to start. The keyframe that it takes can be another place.
    let start: Double
    private(set) var isPositioned: Bool
    private(set) var isReady = false
    private(set) var bytes: Int64 = 0
    /// What its video starts with. It is there before the slot has the player.
    let picture: LatePicture
    private var isStopped = false
    private var toldPriority: StorePriority?
    private let onChange: @MainActor (RivalLoad, PlaybackFailure?) -> Void
    private var opening: Task<Void, Never>?
    /// How exactly the player has to hit `start`, when it was told before there was a player.
    private var tolerance: (before: CMTime, after: CMTime)?

    /// - Parameter onChange: called once when it can play, and with a reason when it cannot.
    init(source: PlaybackSource, start: Double, onChange: @escaping @MainActor (RivalLoad, PlaybackFailure?) -> Void) {
        self.source = source
        self.start = start
        self.onChange = onChange
        picture = LatePicture()
        began = ProcessInfo.processInfo.systemUptime
        isPositioned = start == 0
        play(source.asset)
    }

    /// Goes on with what a list row has begun.
    /// - Parameter picture: gets its first picture, or has it.
    init(_ primer: AssetPrimer, source: PlaybackSource, picture: LatePicture, onChange: @escaping @MainActor (RivalLoad, PlaybackFailure?) -> Void) {
        self.source = source
        self.onChange = onChange
        self.picture = picture
        picture.taker = nil
        start = primer.start
        began = primer.began
        asset = primer.asset
        player = primer.player
        isPositioned = primer.isPositioned
        bytes = primer.bytes
        listen(to: primer.observer)
        primer.handOver { [weak self] finished in self?.seekEnded(finished) }
        primer.observer.report()
    }

    /// The same video as a film from the byte store.
    ///
    /// - Parameter session: of `source`. The rival becomes one of its owners.
    init(source: PlaybackSource, start: Double, session: FilmSession, onChange: @escaping @MainActor (RivalLoad, PlaybackFailure?) -> Void) {
        self.source = source
        self.start = start
        self.onChange = onChange
        self.session = session
        picture = LatePicture()
        began = ProcessInfo.processInfo.systemUptime
        isPositioned = start == 0
        session.retain()
        opening = Task { [weak self] in
            let result: Result<AVURLAsset, Error>
            // A player asks for one piece and then waits, so the film is made here until a start has enough
            do { result = .success(try await session.reopened(at: start)) } catch { result = .failure(error) }
            guard let self, !self.isStopped, !Task.isCancelled else { return }
            self.opening = nil
            switch result {
            case .success(let asset):
                self.play(asset)
                if let tolerance = self.tolerance { self.seek(toleranceBefore: tolerance.before, toleranceAfter: tolerance.after) }
            // The app left the screen, which is no failure of anything. `.noResources` is the one reason that is not noted.
            case .failure(let error): self.onChange(self, PlaybackFailure(film: error) ?? .noResources)
            }
        }
    }

    private func play(_ asset: AVURLAsset) {
        let item = AVPlayerItem(asset: asset), player = AVPlayer(playerItem: item)
        // Or the player wants most of a minute of the film before it is ready, see `StoredFilmPlayback.configure`
        if session != nil { FilmSession.configure(item, rate: 1) }
        player.isMuted = true
        self.asset = asset
        self.player = player
        listen(to: PlayerItemObserver(item: item, start: start, isStored: session != nil) { _ in })
    }

    private func listen(to observer: PlayerItemObserver) {
        observer.handler = { [weak self, session] event in
            guard let self, !self.isStopped else { return }
            switch event {
            case .failed(let failure): self.onChange(self, failure)
            case .changed(let snapshot):
                self.bytes = session?.heldBytes ?? snapshot.bytes
                // A film is ready by what the store holds, and a file by what its player says
                let isEnough = session?.isReady(snapshot, at: snapshot.time) ?? SlotReadiness.isReady(snapshot)
                guard self.isPositioned, !self.isReady, isEnough else { return }
                self.isReady = true
                self.onChange(self, nil)
            }
        }
        observer.onPicture = { [picture] in picture.picture = $0 }
        self.observer = observer
    }

    func seek(toleranceBefore: CMTime, toleranceAfter: CMTime) {
        guard start > 0 else { return }
        guard let observer else {
            tolerance = (toleranceBefore, toleranceAfter)
            return
        }
        observer.seek(to: start, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter) { [weak self] in self?.seekEnded($0) }
    }

    private func seekEnded(_ finished: Bool) {
        guard finished, !isStopped else { return }
        isPositioned = true
        observer?.playheadMoved(start: start)
    }

    /// A film loads as urgently as the slot that it is for.
    func use(_ priority: StorePriority) {
        guard let session, toldPriority != priority else { return }
        toldPriority = priority
        session.use(priority)
    }

    /// The film goes to the slot that takes the player, and with it the rival's place among its owners.
    func handOverSession() -> FilmSession? {
        defer { session = nil }
        return session
    }

    /// - Parameter keepsPlayer: when a slot takes the player over.
    func stop(keepsPlayer: Bool = false) {
        isStopped = true
        opening?.cancel()
        opening = nil
        // Unless a slot has it now
        session?.release()
        session = nil
        guard !keepsPlayer else { return }
        observer?.invalidate()
        player?.replaceCurrentItem(with: nil)
    }
}
