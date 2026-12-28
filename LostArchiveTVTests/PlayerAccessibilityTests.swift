//
//  PlayerAccessibilityTests.swift
//  LostArchiveTVTests
//

import AVKit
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
    func elements(in object: NSObject, depth: Int = 0) -> [NSObject] {
        guard depth < 60, !object.accessibilityElementsHidden else { return [] }
        if object.isAccessibilityElement { return [object] }
        var children = (object.accessibilityElements ?? []).compactMap { $0 as? NSObject }
        if children.isEmpty, let view = object as? UIView { children = view.subviews.filter { !$0.isHidden } }
        return children.flatMap { elements(in: $0, depth: depth + 1) }
    }

    /// SwiftUI describes its views only while something like VoiceOver is on. There is no public way to say so.
    func withAccessibility(_ body: @MainActor () async throws -> Void) async throws {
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

    // MARK: - A phone on its side

    @Observable @MainActor
    fileprivate final class Turn {
        /// Not when the error screen has taken its place.
        var hasPlayer = true
    }

    private struct Turned: View {
        let model: VideoPlayerViewModel
        let ui: PlayerUIState
        let turn: Turn

        var body: some View {
            if turn.hasPlayer {
                SwipeablePlayerView(viewModel: model)
                    .environment(ui)
            }
        }
    }

    /// Beside it, the system calls its picture "Video".
    static let tapLayer = "Show or Hide Controls"
    private static let playerControls = ["Pause", "Skip Back 10 Seconds", "Skip Forward 10 Seconds", "Position", "Playback Speed", "AirPlay"]

    /// Issue #212.
    @Test
    func sideways_oneTapHidesEverything_andAnotherBringsItBack() async throws {
        try await withAccessibility {
            // Arrange
            let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
            let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
            let queue = model.feedQueue, ui = PlayerUIState(), turn = Turn()
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 874, height: 402)
            window.rootViewController = UIHostingController(rootView: Turned(model: model, ui: ui, turn: turn))
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
                queue.endSession()
            }
            @MainActor func labels() -> [String] { elements(in: window).compactMap(\.accessibilityLabel) }
            @MainActor func element(_ label: String) -> NSObject? { elements(in: window).first { $0.accessibilityLabel == label } }
            @MainActor func surface() -> AVPlayerViewController? {
                Self.players(in: window.rootViewController).first { $0.player != nil && $0.player === queue.current?.player }
            }
            await eventually("playing") { queue.isPlayingCurrent && queue.readyAhead(2) && surface() != nil }
            let title = try #require(queue.current?.identifier)
            // The system names its AirPlay button later than the rest
            await eventually("described, \(labels())") { ([title] + Self.playerControls).allSatisfy(labels().contains) }
            let before = labels(), controller = try #require(surface()), player = try #require(controller.player)
            let place = controller.view.convert(controller.view.bounds, to: window)

            // Assert - ours, each once, and none of the system's
            for label in Self.playerControls + ["Settings", "Trim and Save Clip"] { #expect(before.filter { $0 == label }.count == 1, "\(label)") }
            #expect(!controller.showsPlaybackControls && !controller.allowsVideoFrameAnalysis)
            #expect(place.midX == 437 && place.minY == 0 && place.height == 402)

            // Act - a tap
            #expect(element(Self.tapLayer)?.accessibilityActivate() == true)

            // Assert - nothing is left but the video, which is the same in the same place
            #expect(ui.isHidden)
            await eventually("nothing else, but \(labels())") { labels().sorted() == [Self.tapLayer, "Video"] }
            #expect(surface() === controller && controller.player === player && queue.isPlayingCurrent)
            #expect(controller.view.convert(controller.view.bounds, to: window) == place)

            // Act and assert - the next video has no UI either
            queue.advance()
            await eventually("the next one plays") { queue.current?.player !== player && queue.isPlayingCurrent }
            await always("still nothing", for: 0.7) { labels().allSatisfy([Self.tapLayer, "Video"].contains) }
            queue.goBack()
            await eventually("back") { surface() === controller && queue.isPlayingCurrent }

            // Act and assert - another tap
            await eventually("there") { element(Self.tapLayer) != nil }
            #expect(element(Self.tapLayer)?.accessibilityActivate() == true)
            await eventually("everything is back") { labels() == before }

            // Act and assert - upright, with the controls of the system
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            await eventually("upright") { controller.showsPlaybackControls }
            #expect(surface() === controller && controller.player === player && queue.isPlayingCurrent)
            #expect(element("Position") == nil && element("Settings") != nil)

            // Act and assert - the error screen needs the tab bar
            window.frame = CGRect(x: 0, y: 0, width: 874, height: 402)
            await eventually("on its side again") { ui.canHide }
            ui.toggle()
            #expect(ui.isHidden)
            turn.hasPlayer = false
            await eventually("shown") { !ui.isHidden }
        }
    }

    @Test
    func systemControls_areOnlyThereUpright() {
        let upright = PlayerSurface.settings(.active, isWide: false), wide = PlayerSurface.settings(.active, isWide: true)
        #expect(upright.controls && upright.nowPlaying && upright.frameAnalysis)
        #expect(!wide.controls && wide.nowPlaying && !wide.frameAnalysis)
        let moving = PlayerSurface.settings(.moving, isWide: false), none = PlayerSurface.settings(.none, isWide: false)
        #expect(moving.controls && !moving.nowPlaying && !none.controls)
    }

    static func players(in controller: UIViewController?) -> [AVPlayerViewController] {
        guard let controller else { return [] }
        return (controller as? AVPlayerViewController).map { [$0] } ?? controller.children.flatMap { players(in: $0) }
    }

    @Test
    func ownControls_doWhatTheSystemsDo() async throws {
        // Arrange
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
        let queue = model.feedQueue
        defer { queue.endSession() }
        queue.start()
        await eventually("playing") { queue.isPlayingCurrent && model.playbackManager.videoDuration > 0 }
        let player = try #require(queue.current?.player), remote = PlayerRemote(model)
        remote.follow(player)
        await eventually("seen") { remote.isPlaying }

        // A pause is the user's: it stays when the feed was hidden meanwhile
        await remote.playOrPause()
        await eventually("paused") { !remote.isPlaying && player.rate == 0 }
        queue.setPaused(true, reason: .hidden)
        queue.setPaused(false, reason: .hidden)
        await always("paused", for: 0.5) { player.rate == 0 }

        // Quick skips add up, and stop at the ends
        remote.seek(to: 2)
        remote.skip(10)
        remote.skip(10)
        #expect(remote.target == 22)
        await eventually("there") { remote.target == nil }
        #expect(abs(player.currentTime().seconds - 22) < 0.2 && player.rate == 0)
        remote.skip(-60)
        #expect(remote.target == 0)
        await eventually("there") { remote.target == nil }

        // A new speed does not start it. It lasts, and so does silence.
        remote.setSpeed(1.5)
        remote.toggleSound()
        #expect(player.rate == 0 && player.isMuted)
        await remote.playOrPause()
        #expect(player.rate == 1.5 && player.isMuted)
        await eventually("shown") { remote.isPlaying && remote.isMuted && remote.speed == 1.5 }
        await remote.playOrPause()
        await remote.playOrPause()
        #expect(player.rate == 1.5 && player.isMuted)
        remote.toggleSound()
        await remote.playOrPause()
        await remote.playOrPause()
        #expect(!player.isMuted)
    }

    /// The controls said 1.5x and silent, and the queue played at normal speed and with sound.
    @Test
    func speedAndSilence_stayWithTheVideo() async throws {
        // Arrange
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
        let queue = model.feedQueue
        defer { queue.endSession() }
        queue.start()
        await eventually("playing") { queue.isPlayingCurrent && queue.readyAhead(1) }
        let slot = try #require(queue.current), player = try #require(slot.player), remote = PlayerRemote(model)
        remote.follow(player)
        remote.setSpeed(1.5)
        remote.toggleSound()
        await eventually("shown") { remote.isPlaying && remote.isMuted && remote.speed == 1.5 }
        @MainActor func isAsChosen() -> Bool { slot.player?.rate == 1.5 && slot.player?.isMuted == true }

        // Act and assert - a sheet, or another app
        queue.setPaused(true, reason: .hidden)
        queue.setPaused(false, reason: .hidden)
        #expect(isAsChosen())
        // The preset sheet
        await model.pausePlayback()
        await model.resumePlayback()
        #expect(isAsChosen())
        // Double speed while a finger is held
        model.setTemporaryPlaybackRate(rate: 2)
        #expect(player.rate == 2)
        model.resetPlaybackRate()
        #expect(isAsChosen())
        // "Play from Beginning"
        model.restartVideo()
        await eventually("from the beginning") { player.currentTime().seconds < 1 && isAsChosen() }

        // Another video is not concerned, and the controls do not show what the queue does to the one that is left
        model.resetPlaybackRate()
        queue.advance()
        #expect(player.isMuted && player.rate == 0)
        await always("the controls stay as they are", for: 0.3) { remote.isPlaying && remote.speed == 1.5 }
        #expect(queue.current?.player?.rate == 1 && queue.current?.player?.isMuted == false)
        // One that has no player yet, or never gets one
        remote.follow(nil)
        #expect(!remote.isPlaying && !remote.isMuted && remote.speed == 1)
        queue.goBack()
        #expect(isAsChosen())

        // The queue needs another player for it
        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        await eventually("goes on with another one") { slot.player != nil && slot.player !== player && isAsChosen() }

        // With sound again
        remote.follow(slot.player)
        remote.toggleSound()
        await eventually("shown") { !remote.isMuted }
        queue.advance()
        #expect(slot.player?.isMuted == true)
        await always("not muted", for: 0.3) { !remote.isMuted }
        queue.goBack()
        #expect(slot.player?.isMuted == false)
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
