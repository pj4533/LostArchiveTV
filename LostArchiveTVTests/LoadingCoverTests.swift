//
//  LoadingCoverTests.swift
//  LostArchiveTVTests
//

import SwiftUI
import Testing
import UIKit
@testable import LATV

/// Issue #227: the full-screen animation, with the app's real screens below it.
extension QueueSuites.PlayerAccessibilityTests {
    private static let animation = "Loading video"

    private func isLoading(_ window: UIWindow) -> Bool { labels(window).contains(Self.animation) }

    /// A queue whose videos arrive when the gate opens.
    private func makeQueue(_ gate: ResponseGate, source: (any FeedSource)? = nil,
                           connectivity: AsyncStream<NetworkConditions>? = nil) async throws -> PlaybackQueue {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        var configuration = PlaybackQueue.Configuration.quick
        configuration.lookupDeadline = 30
        return PlaybackQueue(source: source ?? countingSource(), configuration: configuration,
                             connectivity: connectivity ?? AsyncStream { $0.yield(NetworkConditions()) }) {
            await gate.wait()
            return try await library.resolve($0)
        }
    }

    // MARK: - Home

    @Test
    func home_opensWithThePicture_andOnlyOnce() async throws {
        try await withAccessibility {
            // Arrange
            let gate = ResponseGate(), queue = try await makeQueue(gate)
            let window = try openWindow(ContentView(homeQueue: queue), size: nil)
            defer {
                close(window)
                queue.endSession()
            }

            // Nothing else can be reached
            await eventually("the animation") { labels(window) == [Self.animation] }
            let tabBar = CGPoint(x: window.bounds.midX, y: window.bounds.maxY - 45)
            @MainActor func isTabBarHit() -> Bool {
                var view = window.hitTest(tabBar, with: nil)
                while let next = view, !(next is UITabBar) { view = next.superview }
                return view != nil
            }
            await eventually("the tab bar is there") { tabs(window.rootViewController)?.tabBar.frame.contains(tabBar) == true }
            #expect(!isTabBarHit())

            // Act
            await gate.open()

            // Assert
            await eventually("opens") { labels(window).contains("Search") }
            #expect(queue.current?.isOnDisplay == true && queue.current?.isReady == true, "before there was a picture")
            await eventually("the tab bar can be used again", within: 2) { isTabBarHit() }
            await eventually("gone", within: 2) { !isLoading(window) }

            // Neither a video that has to load nor another tab brings it back
            queue.advance()
            queue.advance()
            let bar = try #require(tabs(window.rootViewController))
            select(1, in: bar)
            await always("not on another tab", for: 0.5) { !isLoading(window) }
            select(0, in: bar)
            await always("not on the way back", for: 0.7) { !isLoading(window) }
        }
    }

    private func tabs(_ controller: UIViewController?) -> UITabBarController? {
        controller as? UITabBarController ?? controller?.children.lazy.compactMap { tabs($0) }.first
    }

    private func select(_ tab: Int, in bar: UITabBarController) {
        if bar.tabs.indices.contains(tab) {
            let before = bar.selectedTab
            bar.selectedTab = bar.tabs[tab]
            bar.delegate?.tabBarController?(bar, didSelectTab: bar.tabs[tab], previousTab: before)
        } else if let screens = bar.viewControllers, screens.indices.contains(tab) {
            bar.selectedIndex = tab
            bar.delegate?.tabBarController?(bar, didSelect: screens[tab])
        }
    }

    @Test
    func home_showsAnErrorAtOnce_andTheAnimationWhenItTriesAgain() async throws {
        try await withAccessibility {
            // Arrange
            let (connectivity, connection) = AsyncStream.makeStream(of: NetworkConditions.self)
            connection.yield(NetworkConditions(isSatisfied: false))
            let gate = ResponseGate(), queue = try await makeQueue(gate, connectivity: connectivity)
            let window = try openWindow(ContentView(homeQueue: queue), size: nil)
            defer {
                close(window)
                queue.endSession()
            }
            await eventually("the error") { labels(window).contains("Try Again") && labels(window).contains("Search") && !isLoading(window) }

            // Act
            let bar = try #require(tabs(window.rootViewController))
            select(1, in: bar)
            connection.yield(NetworkConditions())

            // Assert
            await always("it is about the home feed only", for: 0.5) { !isLoading(window) }
            select(0, in: bar)
            await eventually("the animation") { labels(window) == [Self.animation] }
            await gate.open()
            await eventually("the video") { labels(window).contains("Search") && !isLoading(window) && queue.isPlayingCurrent }
        }
    }

    /// As after a while in the background: there is a current video, but it is not ready, and neither an error nor the player's
    /// picture would end the animation. A list is used because its first video is the current one before it is ready.
    @Test
    func home_videoThatIsNotReadyAnyMore_doesNotKeepTheAnimation() async throws {
        try await withAccessibility {
            // Arrange
            let gate = ResponseGate()
            let queue = try await makeQueue(gate, source: ListFeedSource(items: { identifiers(["a", "b", "c"]) }))
            let window = try openWindow(ContentView(homeQueue: queue), size: nil)
            defer {
                close(window)
                queue.endSession()
            }

            // Act
            await eventually("the animation, over a video that is not ready") { labels(window) == [Self.animation] && queue.current != nil }

            // Assert
            await eventually("the player can be used", within: 9) { !isLoading(window) && labels(window).contains("Search") }
            #expect(queue.current?.isReady == false)
            await gate.open()
            await eventually("plays") { queue.isPlayingCurrent }
            #expect(!isLoading(window))
        }
    }

    @Observable @MainActor
    fileprivate final class Phase {
        var phase = FirstSignalPhase.waiting
        var isShown = true
    }

    private struct Covered: View {
        @Bindable var model: Phase
        let queue: PlaybackQueue
        var body: some View { Color.black.loadingCover($model.phase, theme: .saucer, until: queue, isShown: model.isShown) }
    }

    /// No page of a player is there, so nothing reports a picture. A video with sound only is like that.
    @Test(arguments: [false, true])
    func readyVideo_opensWithItsPicture_orAfterASecond(hasPicture: Bool) async throws {
        // Arrange
        let gate = ResponseGate(), queue = try await makeQueue(gate), model = Phase()
        queue.start()
        let window = try openWindow(Covered(model: model, queue: queue), size: nil)
        defer {
            close(window)
            queue.endSession()
        }
        await gate.open()
        await eventually("ready") { queue.current?.isReady == true }
        await always("waits for the picture", for: 0.4) { model.phase == .waiting }

        // Act
        if hasPicture {
            let slot = try #require(queue.current)
            slot.display.player = slot.player.map(ObjectIdentifier.init)
            await eventually("opens at once", within: 0.4) { model.phase == .revealing }
        }

        // Assert
        await eventually("opens", within: 2) { model.phase == .revealing }
        await eventually("gone", within: 2) { model.phase == .finished }
    }

    /// Another tab can be tapped as soon as the animation opens, or even in the same moment.
    @Test(arguments: [false, true])
    func animation_leftWhileItOpens_isOver(inTheSameMoment: Bool) async throws {
        try await withAccessibility {
            // Arrange
            let queue = try await makeQueue(ResponseGate()), model = Phase()
            let window = try openWindow(Covered(model: model, queue: queue), size: nil)
            defer {
                close(window)
                queue.endSession()
            }
            await eventually("the animation") { isLoading(window) }

            // Act
            model.phase = .revealing
            if !inTheSameMoment { try await Task.sleep(for: .milliseconds(150)) }
            #expect(model.phase == .revealing)
            model.isShown = false

            // Assert
            await eventually("over", within: 1) { model.phase == .finished }
            model.isShown = true
            await always("not once more", for: 0.6) { !isLoading(window) }
        }
    }

    // MARK: - Lists

    private struct Player: View {
        let model: ListFeedViewModel
        @State var isPresented = false

        var body: some View {
            Color.black
                .listPlayer(isPresented: $isPresented, viewModel: model)
                .onAppear { isPresented = true }
        }
    }

    /// - Parameter slow: the videos that wait for the gate.
    private func openList(_ gate: ResponseGate, slow: Set<String>, connectivity: AsyncStream<NetworkConditions>? = nil,
                          _ body: @MainActor (UIWindow, ListFeedViewModel) async throws -> Void) async throws {
        try await withAccessibility {
            let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
            var configuration = PlaybackQueue.Configuration.quick
            configuration.lookupDeadline = 30
            let model = ListFeedViewModel(feedName: "test", source: ListFeedSource(items: { identifiers(["a", "b", "c"]) }),
                                          favoritesManager: try .isolated(), configuration: configuration,
                                          connectivity: connectivity ?? AsyncStream { $0.yield(NetworkConditions()) }) {
                if slow.contains($0.identifier.identifier) { await gate.wait() }
                return try await library.resolve($0)
            }
            model.play(at: 0)
            let window = try openWindow(Player(model: model), size: nil)
            defer {
                close(window)
                model.close()
                PreloadingIndicatorManager.shared.showHome()
            }
            try await body(window, model)
        }
    }

    @Test
    func list_slowVideo_opensFromTheAnimation_andBackIsAlwaysThere() async throws {
        let gate = ResponseGate()
        try await openList(gate, slow: ["a"]) { window, model in
            await eventually("the animation, and the way back") { Set(labels(window)) == [Self.animation, "Back"] }
            await gate.open()
            await eventually("opens") { labels(window).contains("Open on Archive.org") }
            #expect(model.feedQueue.current?.isOnDisplay == true)
            await eventually("gone", within: 2) { !isLoading(window) }
        }
    }

    @Test
    func list_backLeavesTheAnimation() async throws {
        let gate = ResponseGate()
        try await openList(gate, slow: ["a", "b", "c"]) { window, _ in
            await eventually("the animation") { isLoading(window) }
            #expect(elements(in: window).first { $0.accessibilityLabel == "Back" }?.accessibilityActivate() == true)
            await eventually("closed") { window.rootViewController?.presentedViewController == nil }
        }
        await gate.open()
    }

    @Test
    func list_quickVideo_andSwipes_haveNoAnimation() async throws {
        let gate = ResponseGate()
        try await openList(gate, slow: ["b"]) { window, model in
            await eventually("ready", within: 5) {
                #expect(!isLoading(window))
                return model.feedQueue.isPlayingCurrent && labels(window).contains("Back")
            }
            model.showNextVideo()
            #expect(model.feedQueue.current?.identifier == "b")
            await always("only the small spinner", for: 0.8) { !isLoading(window) && model.feedQueue.current?.isReady == false }
        }
        await gate.open()
    }

    enum Interruption: CaseIterable { case swipe, offline }

    /// The keys of a keyboard still work, and the player says that there is no connection.
    @Test(arguments: Interruption.allCases)
    func list_animationEnds_whenItIsNotAboutTheVideoAnyMore(how: Interruption) async throws {
        let gate = ResponseGate(), (connectivity, connection) = AsyncStream.makeStream(of: NetworkConditions.self)
        connection.yield(NetworkConditions())
        try await openList(gate, slow: ["a", "b", "c"], connectivity: connectivity) { window, model in
            await eventually("the animation") { isLoading(window) }
            switch how {
            case .swipe: model.showNextVideo()
            case .offline: connection.yield(NetworkConditions(isSatisfied: false))
            }
            await eventually("gone", within: 3) { !isLoading(window) && labels(window).contains("Open on Archive.org") }
            await always("for good", for: 0.6) { !isLoading(window) }
            guard how == .offline else { return }
            connection.yield(NetworkConditions())
            await always("also when the connection is back", for: 0.6) { !isLoading(window) }
        }
        await gate.open()
    }

    // MARK: - Search

    enum End: CaseIterable { case results, noResults, error, cancelled }

    @Test(arguments: End.allCases)
    func search_waitsWithTheAnimation(end: End) async throws {
        try await withAccessibility {
            // Arrange
            let gate = ResponseGate()
            let backend = try await SearchBackend(total: end == .noResults ? 0 : 30) { _ in
                await gate.wait()
                return end == .error ? LocalServer.Response(status: 400) : nil
            }
            let player = SearchViewModel(favoritesManager: try .isolated(), connectivity: AsyncStream { $0.yield(NetworkConditions()) },
                                         resolve: { _ in throw PlaybackFailure.itemIsDark })
            let model = SearchFeedViewModel(searchManager: backend.searchManager, searchViewModel: player)
            let window = try openWindow(SearchFeedView(viewModel: model), size: nil)
            defer { close(window) }
            await eventually("nothing to wait for yet") { labels(window).contains("Filters") && !isLoading(window) }

            // Act
            model.searchQuery = "trains"
            let search = Task { await model.search() }
            await eventually("the animation, and the search field") { isLoading(window) && labels(window).contains("Filters") }
            if end == .cancelled {
                model.searchQuery = ""
                await model.search()
            }
            await gate.open()
            await search.value

            // Assert
            let result = switch end {
            case .results: "trains-0"
            case .noResults: "No results found"
            case .error: "Search failed"
            case .cancelled: "Search for videos"
            }
            await eventually("\(result)", within: 5) { labels(window).contains { $0.contains(result) } }
            // Only a list opens from the centre
            await eventually("gone", within: end == .results ? 2 : 0.3) { !isLoading(window) }

            guard end == .results else { return }
            await model.refreshItems()
            await always("a list that is refreshed stays", for: 0.3) { !isLoading(window) }
        }
    }
}

@MainActor
struct SignalThemeTests {
    @Test
    func eachWait_hasAnotherDesign() {
        var last = SignalTheme.next()
        for _ in 0..<30 {
            let next = SignalTheme.next()
            #expect(next != last)
            last = next
        }
    }

    /// In the settings of the app, which are empty ones here.
    @Test
    func designOfTheLaunch_isRemembered() {
        let launch = SignalTheme.launch
        #expect(UserDefaults.app.string(forKey: "PreviousLaunchArtwork") == launch.rawValue)
    }

    /// Upright and on its side, on a phone and on an iPad.
    @Test(arguments: SignalTheme.allCases, [CGSize(width: 402, height: 874), CGSize(width: 874, height: 402),
                                            CGSize(width: 834, height: 1210), CGSize(width: 1210, height: 834)])
    func design_fillsTheScreen_andOpensFromTheCentre(theme: SignalTheme, size: CGSize) throws {
        func alpha(_ progress: Double) throws -> (inside: Int, corners: [Int]) {
            let renderer = ImageRenderer(content: SignalArtwork(time: 1, progress: progress, still: false, theme: theme)
                .frame(width: size.width, height: size.height))
            let image = try #require(renderer.cgImage), width = image.width, height = image.height
            #expect(width == Int(size.width) && height == Int(size.height))
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(origin: .zero, size: size))
            func at(_ x: Int, _ y: Int) -> Int { Int(pixels[(y * width + x) * 4 + 3]) }
            return (at(width / 2, height / 2), [at(1, 1), at(width - 2, 1), at(1, height - 2), at(width - 2, height - 2)])
        }
        let before = try alpha(0), during = try alpha(0.4)
        #expect(before.inside == 255 && before.corners == [255, 255, 255, 255])
        #expect(during.inside == 0 && during.corners.allSatisfy { $0 == 255 }, "\(during)")
    }
}
