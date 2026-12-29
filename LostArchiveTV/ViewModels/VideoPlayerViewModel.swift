//
//  VideoPlayerViewModel.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import AVFoundation
import Combine
import OSLog
import SwiftUI

/// The home feed: random videos from the active preset. `PlaybackQueue` loads, plays and repairs them.
@MainActor
class VideoPlayerViewModel: QueueFeedViewModel {
    /// True until the first video is on screen.
    @Published var isInitializing = true

    private var pool: HomeFeedPool
    private var launchWatch: Task<Void, Never>?

    /// How long the loading screen stays alone before it says that something is wrong. Loading goes on.
    private static let launchPatience = 20.0

    /// - Parameter queue: the feed to play. Tests pass their own.
    override init(favoritesManager: FavoritesManager, queue: PlaybackQueue? = nil) {
        pool = .current()
        super.init(favoritesManager: favoritesManager, queue: queue ?? Self.makeQueue())

        PreloadingIndicatorManager.shared.registerHome(feedQueue)
        followHealth()
        followVerdicts()
        observeSettings()
        start()
    }

    private static func makeQueue() -> PlaybackQueue {
        let archiveService = ArchiveService()
        #if DEBUG
        if let fixed = FixedFeed.active {
            return makeQueue(fixed.source(), VideoResolver(archiveService: archiveService, startShare: { identifier, _, _ in FixedFeed.startShare(identifier) }))
        }
        #endif
        return makeQueue(RandomFeedSource(archiveService: archiveService), VideoResolver(archiveService: archiveService))
    }

    private static func makeQueue(_ source: RandomFeedSource, _ resolver: VideoResolver) -> PlaybackQueue {
        var configuration = PlaybackQueue.Configuration()
        configuration.feedName = "VideoPlayerViewModel"
        return PlaybackQueue(source: source, configuration: configuration,
                             resolve: { try await resolver.resolve($0) })
    }

    // MARK: - Feed

    private func start() {
        feedQueue.start()
        watchLaunch()
    }

    /// The button on the error screen.
    func retry() {
        feedQueue.revalidate(everything: true)
        startOver()
    }

    /// Back to the loading screen, unless a video is there already.
    private func startOver() {
        clearError()
        guard feedQueue.current == nil else { return }
        isInitializing = true
        watchLaunch()
    }

    private func watchLaunch() {
        launchWatch?.cancel()
        guard feedQueue.current == nil else { return }
        launchWatch = Task { [weak self] in
            for _ in 0..<Int(Self.launchPatience) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.feedQueue.current == nil, self.errorMessage == nil else { return }
                if self.isPresetGone(self.feedQueue.unplayable) { return self.showPresetGone() }
            }
            self?.showLaunchError("The Internet Archive is not responding. Still trying to load a video.")
        }
    }

    /// The preset has only single videos, and none of them can be played, so waiting will not help (issue #202).
    private func isPresetGone(_ unplayable: [String: Verdict]) -> Bool {
        pool.collections.isEmpty && !pool.identifiers.isEmpty && pool.identifiers.isSubset(of: BlockedItems.all.union(unplayable.keys))
    }

    private func showPresetGone() {
        showLaunchError("The videos in this preset are no longer available. Choose another preset in Settings.")
    }

    /// Some proofs take longer than `launchPatience`.
    private func followVerdicts() {
        feedQueue.$unplayable
            .sink { [weak self] unplayable in
                guard let self, self.feedQueue.current == nil, self.isPresetGone(unplayable) else { return }
                self.showPresetGone()
            }
            .store(in: &feedSubscriptions)
    }

    private func showLaunchError(_ message: String) {
        errorMessage = message
        isInitializing = false
    }

    private func followHealth() {
        feedQueue.$health
            .removeDuplicates()
            .sink { [weak self] health in self?.healthDidChange(health) }
            .store(in: &feedSubscriptions)
    }

    override func show(_ slot: QueueSlot?) {
        super.show(slot)
        guard slot != nil else { return }
        launchWatch?.cancel()
        if isInitializing { isInitializing = false }
    }

    private func healthDidChange(_ health: PlaybackQueue.Health) {
        guard feedQueue.current == nil else { return }
        switch health {
        case .offline:
            showLaunchError(NetworkError.noInternetConnection.localizedDescription)
        case .exhausted where isPresetGone(feedQueue.unplayable):
            showPresetGone()
        case .exhausted:
            showLaunchError("No videos found for the home feed. Choose another preset in Settings.")
        case .ok where errorMessage != nil && !isPresetGone(feedQueue.unplayable):
            startOver()
        case .ok, .recovering:
            break
        }
    }

    // MARK: - Settings

    private func observeSettings() {
        HomeFeedPool.settingsChanges()
            // One action in the settings can save several times
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.applySettings(.current()) }
            .store(in: &feedSubscriptions)
    }

    /// Brings the videos coming up in line with changed settings. The current one and the ones seen stay.
    func applySettings(_ new: HomeFeedPool) {
        let change = new.change(from: pool)
        pool = new
        switch change {
        case .none: return
        case .removed(let identifiers): identifiers.forEach(feedQueue.evict)
        case .replaced: feedQueue.reset(keepingCurrent: true)
        }
        // The error was about the old settings. Without a connection it still holds.
        if feedQueue.current == nil, feedQueue.health != .offline { startOver() }
        Logger.metadata.info("Home feed settings changed: \(String(describing: change))")
    }

    // MARK: - Visibility

    /// The home feed is behind another tab or screen.
    func setHidden(_ isHidden: Bool) { feedQueue.setPaused(isHidden, reason: .hidden) }

    /// Another feed is about to play. Only the current video keeps its player meanwhile.
    func makeRoom() {
        setHidden(true)
        feedQueue.rest()
    }

    /// The other feed is closed, but this one may still be behind a list.
    func takeRoomBack() { feedQueue.prepareReturn() }
}
