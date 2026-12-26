//
//  PlayerAccessibilityTests.swift
//  LostArchiveTVTests
//

import SwiftUI
import Testing
import UIKit
@testable import LATV

extension QueueSuites {
/// Issue #166. Reads the screen the way VoiceOver does.
@MainActor
@Suite(.serialized)
struct PlayerAccessibilityTests {
    /// Every element that is not hidden, in order.
    private func elements(in object: NSObject, depth: Int = 0) -> [NSObject] {
        guard depth < 60, !object.accessibilityElementsHidden else { return [] }
        if object.isAccessibilityElement { return [object] }
        var children = (object.accessibilityElements ?? []).compactMap { $0 as? NSObject }
        if children.isEmpty, let view = object as? UIView { children = view.subviews.filter { !$0.isHidden } }
        return children.flatMap { elements(in: $0, depth: depth + 1) }
    }

    /// SwiftUI describes its views only while something like VoiceOver is on. There is no public way to say so.
    private func withAccessibility(_ body: @MainActor () async throws -> Void) async throws {
        typealias Get = @convention(c) () -> Int32
        typealias Set = @convention(c) (Int32) -> Void
        let library = try #require(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let get = unsafeBitCast(try #require(dlsym(library, "_AXSAutomationEnabled")), to: Get.self)
        let set = unsafeBitCast(try #require(dlsym(library, "_AXSSetAutomationEnabled")), to: Set.self)
        let before = get()
        set(1)
        defer { set(before) }
        try await body()
    }

    @Test
    func player_canBeUsedWithVoiceOver() async throws {
        try await withAccessibility {
            // Arrange
            let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
            let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
            let queue = model.feedQueue
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: SwipeablePlayerView(viewModel: model))
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                queue.endSession()
            }
            @MainActor func labels() -> [String] { elements(in: window).compactMap(\.accessibilityLabel) }
            @MainActor func element(_ label: String?) -> NSObject? { elements(in: window).first { $0.accessibilityLabel == label } }
            @MainActor func title() -> NSObject? { element(queue.current?.identifier) }
            await eventually("playing") { queue.isPlayingCurrent && queue.readyAhead(2) }
            await eventually("described") { title()?.accessibilityValue == "Playing" }

            // Assert - names for everything, details before buttons, and nothing of the other videos
            let buttons = ["Settings", "Add to Favorites", "Save to Preset", "Play from Beginning", "Similar Videos",
                           "Trim and Save Clip", "Open on Archive.org"]
            #expect(labels().filter(buttons.contains) == buttons)
            #expect(labels().filter { $0 == "Next Video" }.count == 1)
            let others = queue.deck.pages.map(\.slot.identifier).filter { $0 != queue.current?.identifier }
            #expect(!others.isEmpty && others.allSatisfy { !labels().contains($0) })
            let titlePlace = try #require(labels().firstIndex(of: queue.current?.identifier ?? ""))
            #expect(titlePlace < (try #require(labels().firstIndex(of: "Settings"))))

            // Act and assert - the buttons
            let first = queue.current
            #expect(element("Next Video")?.accessibilityActivate() == true)
            await eventually("moved on") { queue.current !== first && title()?.accessibilityValue == "Playing" }
            #expect(element("Previous Video")?.accessibilityActivate() == true)
            await eventually("moved back") { queue.current === first && title() != nil }
            // VoiceOver's swipe up and down on the title
            title()?.accessibilityIncrement()
            await eventually("moved on") { queue.current !== first && title() != nil }
            title()?.accessibilityDecrement()
            await eventually("moved back") { queue.current === first && title() != nil }

            // Pages that were on screen before are not read either
            for _ in 0..<2 {
                let last = queue.current
                #expect(element("Next Video")?.accessibilityActivate() == true)
                await eventually("moved on") { queue.current !== last && title()?.accessibilityValue == "Playing" }
            }
            let left = queue.deck.pages.map(\.slot.identifier).filter { $0 != queue.current?.identifier }
            await eventually("only the current one") { left.allSatisfy { !labels().contains($0) } }
            #expect(labels().filter { $0 == "Next Video" }.count == 1 && labels().filter(buttons.contains) == buttons)

            await model.pausePlayback()
            await eventually("says so") { title()?.accessibilityValue == "Paused" }
        }
    }

    // MARK: - Videos from the byte store

    /// Nothing new is said or shown for them. Each state is read from the direct video and from the stored one.
    private struct Heard: Equatable {
        /// What the title says after its name.
        var state: String?
        /// The buttons, and whether each can be used.
        var buttons: [String]
        var explanations: [String]
    }

    private enum Case: CaseIterable { case ready, paused, loading, cannotBePlayed }

    @Test(arguments: [Case.ready, .paused, .loading, .cannotBePlayed])
    private func storedVideo_readsLikeADirectOne(_ wanted: Case) async throws {
        try await withAccessibility {
            let direct = try await hear(wanted, method: .direct), stored = try await hear(wanted, method: .indexed)

            #expect(stored == direct)
            #expect(stored.state == [.ready: "Playing", .paused: "Paused", .loading: "Loading", .cannotBePlayed: "Not available"][wanted])
            #expect(stored.explanations == (wanted == .cannotBePlayed ? ["This video cannot be played"] : []))
            #expect(stored.buttons.count == 7)
        }
    }

    /// Plays one video in a list, which keeps its place whatever happens to it, and reads the screen once it is in the wanted state.
    private func hear(_ wanted: Case, method: PlaybackMethod) async throws -> Heard {
        // A kind that this way cannot play, a film that gets the start of its file and no more, or one that is all there
        let isRefused = wanted == .cannotBePlayed, isLate = wanted == .loading
        let films = try await FilmScene(isRefused ? "carried-flac.mp4" : "ordinary.mp4", script: { _ in isLate ? .stop(Self.head) : .content })
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: isRefused ? try QueueTestClips.file("hevc-hev1", type: "mp4") : good)
        defer { server.stop() }
        let address = try server.url(isLate ? "silent" : "ok", "film.mp4")
        let file = ArchiveFile(name: "film.mp4", format: "h.264", size: nil, length: nil)
        let source: PlaybackSource = method == .direct ? .direct(file: file, url: address, download: address)
            : .stored(file: file, method: method, mirrors: [try films.web.url()], download: address)

        var configuration = PlaybackQueue.Configuration.quick
        configuration.films = films.films
        configuration.methods = [method]
        // A silent server must still be loading when the screen is read
        if isLate { configuration.stallDeadline = 60; configuration.directStallDeadline = 60 }
        let queue = PlaybackQueue(source: ListFeedSource(items: { identifiers(["odd"]) }), configuration: configuration,
                                  connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { descriptor in
            let video = CachedVideo(identifier: "odd", collection: "test", metadata: ArchiveMetadata(files: [], metadata: nil),
                                    mp4File: file, videoURL: address, asset: source.asset, startPosition: 0,
                                    addedToFavoritesAt: nil, totalFiles: 1)
            return ResolvedVideo(video: video, sources: [source])
        }
        let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: queue)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: SwipeablePlayerView(viewModel: model))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            queue.endSession()
        }
        queue.start()

        switch wanted {
        case .ready, .paused:
            await eventually("playing") { queue.current?.isReady == true && queue.isPlayingCurrent }
            if wanted == .paused { await model.pausePlayback() }
        case .loading:
            // A film that waits for bytes, with its player, and a file that nothing comes of
            await eventually("late") {
                guard let slot = queue.current, slot.player != nil, slot.state == .buffering else { return false }
                return method == .direct || queue.isStarved(slot)
            }
        case .cannotBePlayed:
            await eventually("set aside") { queue.current?.isSetAside == true }
        }
        @MainActor func read() -> Heard {
            let all = elements(in: window)
            let buttons = ["Settings", "Add to Favorites", "Save to Preset", "Play from Beginning", "Similar Videos",
                           "Trim and Save Clip", "Open on Archive.org"]
            return Heard(state: all.first { $0.accessibilityLabel == "odd" }?.accessibilityValue,
                         buttons: all.compactMap { element in
                             guard let label = element.accessibilityLabel, buttons.contains(label) else { return nil }
                             return element.accessibilityTraits.contains(.notEnabled) ? "\(label), dimmed" : label
                         },
                         explanations: all.compactMap(\.accessibilityLabel).filter { $0.hasPrefix("This video") })
        }
        // The screen follows the queue a moment later
        var heard = read(), since = Date()
        await eventually("described") {
            let now = read()
            if now != heard { (heard, since) = (now, Date()) }
            return heard.state != nil && Date().timeIntervalSince(since) > 1
        }
        if wanted == .loading { #expect(queue.current?.state == .buffering && queue.current?.attempts == 0) }
        return heard
    }

    /// Enough of `ordinary.mp4` for its index, and too little to start.
    private nonisolated static let head = 12_000
}
}
