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

        SharedViewModelProvider.shared.videoPlayerViewModel = self
        PreloadingIndicatorManager.shared.registerActiveProvider(self)
        followHealth()
        observeSettings()
        start()
    }

    private static func makeQueue() -> PlaybackQueue {
        let archiveService = ArchiveService()
        let resolver = VideoResolver(archiveService: archiveService)
        var configuration = PlaybackQueue.Configuration()
        configuration.feedName = "VideoPlayerViewModel"
        return PlaybackQueue(source: RandomFeedSource(archiveService: archiveService), configuration: configuration,
                             resolve: { try await resolver.resolve($0) })
    }

    // MARK: - Feed

    private func start() {
        feedQueue.start()
        watchLaunch()
    }

    /// The button on the error screen.
    func retry() {
        clearError()
        feedQueue.revalidate()
        watchLaunch()
    }

    private func watchLaunch() {
        launchWatch?.cancel()
        guard feedQueue.current == nil else { return }
        launchWatch = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.launchPatience)) } catch { return }
            guard let self, self.feedQueue.current == nil, self.errorMessage == nil else { return }
            self.showLaunchError("The Internet Archive is not responding. Still trying to load a video.")
        }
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
        case .exhausted:
            showLaunchError("No videos found for the home feed. Choose another preset in Settings.")
        case .ok where errorMessage != nil:
            clearError()
            isInitializing = true
            watchLaunch()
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
        Logger.metadata.info("Home feed settings changed: \(String(describing: change))")
    }

    // MARK: - Visibility

    /// The home feed is behind another tab or screen.
    func setHidden(_ isHidden: Bool) { feedQueue.setPaused(isHidden, reason: .hidden) }

    /// Another feed is about to play. Only the nearest videos keep their players meanwhile.
    func makeRoom() {
        setHidden(true)
        feedQueue.rest()
    }
}
