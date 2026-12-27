//
//  PreloadingIndicatorManager.swift
//  LostArchiveTV
//

import Combine
import SwiftUI

/// Colours the edge of the screen: green while a swipe to the next video would play at once.
///
/// It follows the queue of the player on screen, which is the home feed unless a list player is open.
@MainActor
final class PreloadingIndicatorManager: ObservableObject {
    static let shared = PreloadingIndicatorManager()

    @Published private(set) var state: PreloadingState = .preloading

    private weak var homeQueue: PlaybackQueue?
    private var subscription: AnyCancellable?

    /// The home feed, shown whenever no list player is open.
    func registerHome(_ queue: PlaybackQueue) {
        homeQueue = queue
        follow(queue)
    }

    /// A list player opened on top of the home feed.
    func show(_ queue: PlaybackQueue) { follow(queue) }

    /// The list player closed.
    func showHome() {
        if let homeQueue { follow(homeQueue) } else { subscription = nil }
    }

    private func follow(_ queue: PlaybackQueue) {
        subscription = queue.$next
            .map { slot -> AnyPublisher<Bool, Never> in
                guard let slot else { return Just(false).eraseToAnyPublisher() }
                return slot.$state.combineLatest(slot.$isPrimed) { $0 == .ready || $1 }.eraseToAnyPublisher()
            }
            .switchToLatest()
            .removeDuplicates()
            .sink { [weak self] isReady in self?.state = isReady ? .preloaded : .preloading }
    }
}
