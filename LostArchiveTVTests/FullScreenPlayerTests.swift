//
//  FullScreenPlayerTests.swift
//  LostArchiveTVTests
//

import AVKit
import Mixpanel
import SwiftUI
import Testing
import UIKit
@testable import LATV

/// Issues #212 and #215: a phone on its side and an iPad, with the whole app around the player.
extension QueueSuites.PlayerAccessibilityTests {
    /// Windows in which one tap leaves only the picture: a phone on its side, and an iPad both ways.
    enum Wide: CaseIterable {
        case iPadOnItsSide, iPadUpright, phone
        var size: CGSize {
            switch self {
            case .phone: CGSize(width: 874, height: 402)
            case .iPadOnItsSide: CGSize(width: 1210, height: 834)
            case .iPadUpright: CGSize(width: 834, height: 1210)
            }
        }
    }

    /// Turns the phone without turning the simulator. Nil leaves the window as large as its screen.
    func openWindow(_ view: some View, size: CGSize? = Wide.phone.size) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        if let size { window.frame = CGRect(origin: .zero, size: size) }
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return window
    }

    func close(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    func labels(_ window: UIWindow) -> [String] { elements(in: window).compactMap(\.accessibilityLabel) }

    private func tap(_ window: UIWindow) {
        #expect(elements(in: window).first { $0.accessibilityLabel == Self.tapLayer }?.accessibilityActivate() == true)
    }

    /// How many pixels beside a 4:3 picture are lit: those of the coloured edge, how many of them are green, and all the others.
    private struct Light {
        var edge = 0, green = 0, rest = 0
    }

    private func light(_ window: UIWindow) throws -> Light {
        let size = window.bounds.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        let image = try #require(picture.cgImage)
        let width = image.width
        var pixels = [UInt8](repeating: 0, count: width * image.height * 4)
        let context = try #require(CGContext(data: &pixels, width: width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(origin: .zero, size: size))
        let film = AVMakeRect(aspectRatio: CGSize(width: 4, height: 3), insideRect: window.bounds).insetBy(dx: -2, dy: -2)
        // The edge follows the round corners of the screen
        let inside = UIBezierPath(roundedRect: window.bounds.insetBy(dx: 10, dy: 10), cornerRadius: max(0, ScreenCorners.radius - 10))
        var light = Light()
        for index in 0..<(width * image.height) {
            let red = Int(pixels[index * 4]), green = Int(pixels[index * 4 + 1]), blue = Int(pixels[index * 4 + 2])
            let place = CGPoint(x: index % width, y: index / width)
            guard red * 3 + green * 6 + blue > 240, !film.contains(place) else { continue }
            if inside.contains(place) {
                light.rest += 1
            } else {
                light.edge += 1
                if green > 2 * max(red, blue) { light.green += 1 }
            }
        }
        return light
    }

    private func hidesHomeIndicator(_ window: UIWindow) -> Bool {
        var controller = window.rootViewController
        while let next = controller?.presentedViewController ?? controller?.childForHomeIndicatorAutoHidden { controller = next }
        return controller?.prefersHomeIndicatorAutoHidden == true
    }

    /// One tap leaves nothing but the picture and the coloured edge, and another brings everything back.
    private func checkTaps(_ window: UIWindow, needs: [String]) async throws {
        // The system names its picture later than the rest
        await eventually("all there") { (needs + ["Video"]).allSatisfy(labels(window).contains) }
        @MainActor func light() -> Light { (try? self.light(window)) ?? Light() }
        await eventually("fades in") { let light = light(); return light.edge > 100 && light.rest > 500 }
        let before = labels(window)
        // What is only there for a keyboard
        #expect(!before.contains("Show Controls"))

        tap(window)
        await always("the edge does not even fade", for: 1) { light().edge > 100 }
        await eventually("nothing else") { Set(labels(window)) == [Self.tapLayer, "Video"] }
        await eventually("dark but for the edge") { let light = light(); return light.edge > 100 && light.rest == 0 }
        await eventually("no home indicator") { hidesHomeIndicator(window) }

        tap(window)
        await eventually("everything is back") { labels(window) == before }
        let missing = Set(before).subtracting(labels(window)), new = Set(labels(window)).subtracting(before)
        #expect(missing.isEmpty && new.isEmpty, "missing \(missing), new \(new)")
        await eventually("lit again") { let light = light(); return light.edge > 100 && light.rest > 500 }
    }

    @Test(arguments: Wide.allCases)
    func home_oneTapLeavesOnlyThePictureAndTheEdge(wide: Wide) async throws {
        try await withAccessibility {
            let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
            let queue = makeQueue(countingSource(), library)
            let window = try openWindow(ContentView(homeQueue: queue), size: wide.size)
            defer {
                close(window)
                queue.endSession()
            }
            await eventually("playing, and the loading animation is over") {
                queue.isPlayingCurrent && queue.readyAhead(2) && !labels(window).contains("Loading video")
            }
            try await checkTaps(window, needs: ["Home", "Search", "Favorites", "Settings", "Pause"])
        }
    }

    /// An iPad turns, or its window gets another size, while the UI is hidden.
    @Test
    func anotherSize_keepsThePlayer() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
        let queue = model.feedQueue, ui = PlayerUIState()
        let window = try openWindow(SwipeablePlayerView(viewModel: model).environment(ui), size: Wide.iPadOnItsSide.size)
        defer {
            close(window)
            queue.endSession()
        }
        @MainActor func surface() -> AVPlayerViewController? {
            Self.players(in: window.rootViewController).first { $0.player != nil && $0.player === queue.current?.player }
        }
        await eventually("playing") { queue.isPlayingCurrent && queue.readyAhead(1) && surface() != nil && ui.canHide }
        let controller = try #require(surface()), player = try #require(controller.player)
        ui.toggle()

        for size in [Wide.iPadUpright.size, CGSize(width: 600, height: 800), CGSize(width: 792, height: 486), Wide.iPadOnItsSide.size] {
            window.frame.size = size
            await eventually("as large as the window") { controller.view.convert(controller.view.bounds, to: window) == window.bounds }
            #expect(surface() === controller && controller.player === player && queue.isPlayingCurrent)
            #expect(ui.isHidden && !controller.showsPlaybackControls, "who only watches goes on only watching")
        }

        // Too narrow for the UI to lie on the picture
        window.frame.size = CGSize(width: 400, height: 800)
        await eventually("the system's controls") { controller.showsPlaybackControls && !ui.isHidden }
        window.frame.size = Wide.iPadOnItsSide.size
        await eventually("wide again") { ui.canHide && !controller.showsPlaybackControls }
        #expect(!ui.isHidden && surface() === controller && controller.player === player && queue.isPlayingCurrent)
    }

    /// A list's player has no tab bar that comes back with the UI, so nothing told it of the new window again.
    @Test
    func list_resizedWhileHidden_keepsClearOfTheNewEdges() async throws {
        try await withAccessibility {
            let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
            let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
            let queue = model.feedQueue, ui = PlayerUIState()
            let window = try openWindow(SwipeablePlayerView(viewModel: model, isPresented: .constant(true)).environment(ui),
                                        size: Wide.iPadOnItsSide.size)
            defer {
                close(window)
                queue.endSession()
            }
            @MainActor func place(_ label: String) -> CGRect? { elements(in: window).first { $0.accessibilityLabel == label }?.accessibilityFrame }
            await eventually("playing") { queue.isPlayingCurrent && ui.canHide && place("Pause") != nil && place("Back") != nil }
            let controls = try #require(place("Pause")), back = try #require(place("Back"))

            ui.toggle()
            await eventually("hidden") { place("Pause") == nil }
            window.rootViewController?.additionalSafeAreaInsets = UIEdgeInsets(top: 30, left: 0, bottom: 40, right: 0)
            window.layoutIfNeeded()
            ui.toggle()
            await eventually("above the new edge") { place("Pause").map { abs($0.minY - (controls.minY - 40)) < 1 } == true }
            #expect(place("Back").map { abs($0.minY - (back.minY + 30)) < 1 } == true)
        }
    }

    /// The bar of an iPad is not there from the start, or everything would move up when the system takes it away for the first
    /// video. Nothing is said about it otherwise: that would put it on the home feed of a phone.
    @Test
    func statusBar_isNotOnAWidePlayer() async throws {
        let ui = PlayerUIState()
        let window = try openWindow(Color.black.hidesSystemUIWithPlayerUI().environment(ui), size: Wide.iPadUpright.size)
        defer { close(window) }
        @MainActor func isHidden() -> Bool {
            var controller = window.rootViewController
            while let next = controller?.childForStatusBarHidden { controller = next }
            return controller?.prefersStatusBarHidden == true
        }
        await always("there", for: 0.3) { !isHidden() }
        ui.isWide = true
        await eventually("gone") { isHidden() }
        // The lists of the other tabs have it
        ui.set(.screen, true)
        await eventually("there again") { !isHidden() }
        ui.set(.screen, false)
        await eventually("gone again") { isHidden() }
    }

    @Observable @MainActor
    fileprivate final class Shown { var isPlayer = true }

    private struct PlayerOrError: View {
        let model: QueueFeedViewModel
        let shown: Shown
        var body: some View {
            if shown.isPlayer { SwipeablePlayerView(viewModel: model) } else { Color.black }
        }
    }

    /// Without a connection the error screen comes instead of the player. Upright it had no clock when the phone had been on its side.
    @Test
    func aPlayerThatIsGone_isNotWide() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
        defer { model.feedQueue.endSession() }
        let ui = PlayerUIState(), shown = Shown()
        let window = try openWindow(PlayerOrError(model: model, shown: shown).environment(ui), size: Wide.iPadUpright.size)
        defer { close(window) }
        await eventually("wide") { ui.isWide }
        shown.isPlayer = false
        await eventually("gone") { !ui.isWide }
        shown.isPlayer = true
        await eventually("wide again") { ui.isWide }
    }

    private struct List: View {
        let model: ListFeedViewModel
        @State var isPresented = false

        var body: some View {
            Color.black
                .listPlayer(isPresented: $isPresented, viewModel: model)
                .onAppear { isPresented = true }
        }
    }

    @Test(arguments: Wide.allCases)
    func list_oneTapLeavesOnlyThePictureAndTheEdge_alsoWithANotice(wide: Wide) async throws {
        try await withAccessibility {
            let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
            let model = ListFeedViewModel(feedName: "test", source: ListFeedSource(items: { identifiers(["a", "b", "c"]) }),
                                          favoritesManager: try .isolated(), configuration: .quick,
                                          connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { try await library.resolve($0) }
            model.play(at: 0)
            let window = try openWindow(List(model: model), size: wide.size)
            defer {
                close(window)
                model.close()
                PreloadingIndicatorManager.shared.showHome()
            }
            await eventually("playing") { model.feedQueue.isPlayingCurrent && model.feedQueue.readyAhead(2) }
            try await checkTaps(window, needs: ["Back", "Pause", "Open on Archive.org"])

            // Saved to a preset, and tapped before the notice has gone by itself
            NotificationCenter.default.post(name: .identifierSaved, object: nil,
                                            userInfo: ["title": "A film", "presetName": String?.some("Mine") as Any, "isDuplicate": false])
            await eventually("the notice is there") { labels(window).contains("Dismiss") }
            tap(window)
            await eventually("not even that", within: 1) { Set(labels(window)) == [Self.tapLayer, "Video"] }
        }
    }

    /// Issue #226: who only watches also sees whether the next video is ready.
    @Test
    func edge_tellsOfTheNextVideo_whileTheUIIsHidden() async throws {
        try await withAccessibility {
            // Arrange
            let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30), ["stuck": .never])
            let model = ListFeedViewModel(feedName: "test", source: ListFeedSource(items: { identifiers(["a", "b", "stuck"]) }),
                                          favoritesManager: try .isolated(), configuration: .quick,
                                          connectivity: AsyncStream { $0.yield(NetworkConditions()) }) { try await library.resolve($0) }
            model.play(at: 0)
            let queue = model.feedQueue, window = try openWindow(List(model: model))
            defer {
                close(window)
                model.close()
                PreloadingIndicatorManager.shared.showHome()
            }
            @MainActor func light() -> Light { (try? self.light(window)) ?? Light() }
            @MainActor func isHidden() -> Bool { Set(labels(window)) == [Self.tapLayer, "Video"] }
            await eventually("playing") { queue.isPlayingCurrent && queue.readyAhead(1) && labels(window).contains("Pause") }
            tap(window)
            await eventually("hidden") { isHidden() }
            // Until what hides has faded
            try await Task.sleep(for: .seconds(0.5))
            await eventually("ready") { let light = light(); return light.edge > 100 && light.green == light.edge }

            // Act and assert
            queue.advance()
            await eventually("loading") { let light = light(); return light.edge > 100 && light.green == 0 }
            queue.goBack()
            await eventually("ready again") { let light = light(); return light.edge > 100 && light.green == light.edge }

            // The device turns
            window.frame.size = Wide.iPadUpright.size
            await eventually("round the new window") { let light = light(); return light.edge > 1000 && light.green == light.edge && light.rest == 0 }
            #expect(isHidden())
        }
    }

    /// While the device turned, the pulsing edge already had its new shape and lay across the picture.
    @Test(arguments: [PreloadingState.preloading, .preloaded])
    func edge_whileTheDeviceTurns(state: PreloadingState) async throws {
        let upright = CGSize(width: Wide.phone.size.height, height: Wide.phone.size.width)
        let window = try openWindow(ZStack { Color.black; RetroEdgePreloadIndicator(state: state) }.ignoresSafeArea(), size: upright)
        defer { close(window) }
        @MainActor func edge() -> Int { (try? light(window))?.edge ?? 0 }
        await eventually("there") { edge() > 100 }
        for size in [Wide.phone.size, upright] {
            window.frame.size = size
            window.layoutIfNeeded()
            if state == .preloading {
                await eventually("not in its new shape before the screen has it", within: 1) { edge() == 0 }
            } else {
                await always("turns with the screen", for: 0.5) { edge() > 100 }
            }
            await eventually("there again") { edge() > 100 }
        }
    }

    /// The new screen for a phone on its side had put the clock there.
    @Test
    func upright_homeHasNoStatusBar() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let queue = makeQueue(countingSource(), library)
        let window = try openWindow(ContentView(homeQueue: queue), size: nil)
        defer {
            close(window)
            queue.endSession()
        }
        await eventually("playing") { queue.isPlayingCurrent }
        await eventually("no clock") { window.windowScene?.statusBarManager?.isStatusBarHidden == true }
        await always("still none", for: 0.5) { window.windowScene?.statusBarManager?.isStatusBarHidden == true }
    }

    /// On an iPad, the list had 320 points of 1210, and a button that made it go away.
    @Test
    func favorites_haveTheWholeWidth() async throws {
        let favorites = try FavoritesManager.isolated()
        favorites.addFavorite(.test("a"))
        let model = FavoritesFeedViewModel(favoritesManager: favorites, favoritesViewModel: FavoritesViewModel(favoritesManager: favorites))
        let window = try openWindow(FavoritesFeedView(viewModel: model), size: Wide.iPadOnItsSide.size)
        window.traitOverrides.horizontalSizeClass = .regular
        defer { close(window) }
        @MainActor func list(in view: UIView) -> UIView? { view is UICollectionView ? view : view.subviews.lazy.compactMap { list(in: $0) }.first }
        await eventually("the list is there") { list(in: window)?.bounds.width == 1210 }
        await always("and nothing beside it", for: 0.5) { list(in: window)?.bounds.width == 1210 }
    }

    /// Another device can add favorites while somebody reads the list.
    @Test
    func favorites_stayInTheirPlace_whenOthersComeAboveThem() async throws {
        // Arrange - more than one page
        let favorites = try FavoritesManager.isolated()
        for number in (0..<30).reversed() { favorites.addFavorite(.test("old\(number)")) }
        let model = FavoritesFeedViewModel(favoritesManager: favorites, favoritesViewModel: FavoritesViewModel(favoritesManager: favorites))
        let window = try openWindow(FavoritesFeedView(viewModel: model), size: nil)
        defer { close(window) }
        @MainActor func find(in view: UIView) -> UICollectionView? { view as? UICollectionView ?? view.subviews.lazy.compactMap { find(in: $0) }.first }
        @MainActor func top(of name: String) -> CGFloat? {
            elements(in: window).first { $0.accessibilityLabel?.contains("Title \(name),") == true }?.accessibilityFrame.minY
        }
        try await withAccessibility {
            await eventually("the list is there") { top(of: "old0") != nil }
            let list = try #require(find(in: window))
            list.contentOffset.y += 730
            await eventually("scrolled") { top(of: "old8") != nil && top(of: "old0") == nil }
            try await Task.sleep(for: .seconds(0.5))
            let shown = try #require((0..<30).map { "old\($0)" }.first { (top(of: $0) ?? 0) > list.adjustedContentInset.top })
            let place = try #require(top(of: shown))

            // Act - more than a page comes, and a row that is not on screen goes
            for number in 0..<25 { favorites.addFavorite(.test("new\(number)")) }
            favorites.removeFavorite(.test("old1"))

            // Assert
            await eventually("they are in the list") { model.items.contains { $0.cachedVideo.identifier == "new0" } }
            await eventually("\(shown) is where it was") { top(of: shown).map { abs($0 - place) < 2 } ?? false }
            await always("and stays there", for: 0.5) { top(of: shown).map { abs($0 - place) < 2 } ?? false }

            // At the top, what is new is to be seen
            list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
            await eventually("at the top") { top(of: "new24") != nil }
            try await Task.sleep(for: .seconds(0.5))
            favorites.addFavorite(.test("newest"))
            await eventually("the newest is shown") { (top(of: "newest") ?? -1) > 0 }
        }
    }

    // MARK: - Keyboard

    @Observable @MainActor
    fileprivate final class Front { var isCovered = false }

    private struct Home: View {
        let model: VideoPlayerViewModel
        let ui: PlayerUIState
        let front: Front
        var body: some View { HomeTab(viewModel: model, isCovered: front.isCovered).environment(ui) }
    }

    @Test
    func keys_areForWhatIsInFront() async throws {
        let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
        let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
        let queue = model.feedQueue, ui = PlayerUIState(), front = Front()
        let window = try openWindow(Home(model: model, ui: ui, front: front), size: Wide.iPadUpright.size)
        defer {
            close(window)
            queue.endSession()
        }
        @MainActor func keys() -> [UIKeyCommand] { window.rootViewController?.keyCommands ?? [] }
        @MainActor func press(_ key: String) {
            guard let command = keys().first(where: { $0.input == key }), let action = command.action,
                  let target = window.rootViewController?.view.target(forAction: action, withSender: command) else {
                Issue.record("no key \(key)")
                return
            }
            #expect(UIApplication.shared.sendAction(action, to: target, from: command, for: nil))
        }
        await eventually("playing") { queue.isPlayingCurrent && queue.readyAhead(1) && ui.canHide && keys().count == 6 }

        // They work without the UI, and leave it as it is
        ui.toggle()
        press(" ")
        await eventually("paused") { queue.current?.player?.rate == 0 }
        press(" ")
        await eventually("plays on") { queue.isPlayingCurrent }
        let first = queue.current
        press(UIKeyCommand.inputDownArrow)
        await eventually("the next one") { queue.current !== first && queue.isPlayingCurrent }
        press(UIKeyCommand.inputUpArrow)
        await eventually("back") { queue.current === first }
        #expect(ui.isHidden)
        press(UIKeyCommand.inputEscape)
        #expect(!ui.isHidden)

        // Space in the list of favorites had started the home feed
        front.isCovered = true
        await eventually("no keys") { keys().isEmpty }
        front.isCovered = false
        await eventually("keys again") { keys().count == 6 }
        ui.set(.settings, true)
        await eventually("no keys") { keys().isEmpty }
        ui.set(.settings, false)
        await eventually("keys again") { keys().count == 6 }
        // A space in the name of a preset
        model.isShowingPresetSelection = true
        await eventually("no keys") { keys().isEmpty }
        model.isShowingPresetSelection = false
    }

    /// The keys as they come and go with the app's own screens. In the settings, a space is one in the name of a preset.
    @Test
    func keys_endWithTheSettingsAndTheOtherTabs() async throws {
        try await withAccessibility {
            // The settings button counts its taps. This sends nothing.
            Mixpanel.initialize(token: "tests", optOutTrackingByDefault: true)
            let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30)), queue = makeQueue(countingSource(), library)
            let window = try openWindow(ContentView(homeQueue: queue), size: Wide.iPadUpright.size)
            defer {
                close(window)
                queue.endSession()
            }
            @MainActor func keys() -> Int { window.rootViewController?.keyCommands?.count ?? 0 }
            @MainActor func press(_ label: String) {
                #expect(elements(in: window).first { $0.accessibilityLabel == label }?.accessibilityActivate() == true)
            }
            @MainActor func tabs(_ controller: UIViewController?) -> UITabBarController? {
                controller as? UITabBarController ?? controller?.children.lazy.compactMap { tabs($0) }.first
            }
            /// What UIKit does for a tap.
            @MainActor func select(_ tab: Int) {
                guard let bar = tabs(window.rootViewController) else { return _ = Issue.record("no tabs") }
                if bar.tabs.indices.contains(tab) {
                    let before = bar.selectedTab
                    bar.selectedTab = bar.tabs[tab]
                    bar.delegate?.tabBarController?(bar, didSelectTab: bar.tabs[tab], previousTab: before)
                } else if let screens = bar.viewControllers, screens.indices.contains(tab) {
                    bar.selectedIndex = tab
                    bar.delegate?.tabBarController?(bar, didSelect: screens[tab])
                }
            }
            await eventually("playing") { queue.isPlayingCurrent && queue.readyAhead(1) && keys() == 6 }
            select(1)
            await eventually("not in the list") { keys() == 0 }
            select(0)
            await eventually("keys again") { keys() == 6 }
            press("Settings")
            await eventually("not in the settings") { window.rootViewController?.presentedViewController != nil && keys() == 0 }
        }
    }

    /// The first video can arrive behind the settings that were opened from the error screen.
    @Test
    func keys_areNotThereBehindTheSettingsOfTheErrorScreen() async throws {
        try await withAccessibility {
            let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
            let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
            let queue = model.feedQueue, ui = PlayerUIState()
            let window = try openWindow(Home(model: model, ui: ui, front: Front()), size: Wide.iPadUpright.size)
            defer {
                close(window)
                queue.endSession()
            }
            @MainActor func keys() -> Int { window.rootViewController?.keyCommands?.count ?? 0 }
            await eventually("the player is there") { queue.isPlayingCurrent && keys() == 6 }
            model.errorMessage = "Nothing there"
            await eventually("no player") { labels(window).contains("Try Again") && keys() == 0 }
            #expect(elements(in: window).first { $0.accessibilityLabel == "Settings" }?.accessibilityActivate() == true)
            await eventually("open") { window.rootViewController?.presentedViewController != nil }

            model.errorMessage = nil
            await eventually("the player is there") { ui.canHide && !Self.players(in: window.rootViewController).isEmpty }
            await always("without keys", for: 0.5) { keys() == 0 }
            window.rootViewController?.dismiss(animated: false)
            await eventually("keys") { keys() == 6 }
        }
    }

    // MARK: - Trimming

    /// Beside another app, a window of an iPad can be as low as a phone on its side.
    @Test
    func trimScreen_isLaidOutForItsHeight() async throws {
        try await withAccessibility {
            // The screen deletes what it was given
            let clip = URL.temporaryDirectory.appending(path: "trim-\(UUID()).mp4")
            try FileManager.default.copyItem(at: try await QueueTestClips.shared.clip(seconds: 30), to: clip)
            let trim = VideoTrimView(videoURL: clip, currentTime: .zero, duration: CMTime(seconds: 30, preferredTimescale: 600))
            let window = try openWindow(trim, size: Wide.iPadUpright.size)
            defer { close(window) }
            await eventually("with a title") { labels(window).contains("Adjust clip") && labels(window).contains("Save") }
            window.frame.size = CGSize(width: 792, height: 440)
            await eventually("all for the video") { !labels(window).contains("Adjust clip") && labels(window).contains("Save") }
            window.frame.size = Wide.iPadOnItsSide.size
            await eventually("with a title again") { labels(window).contains("Adjust clip") }
        }
    }

    private struct TrimSheet: View {
        let isWholeWindow: Bool
        var body: some View {
            Color.black.sheet(isPresented: .constant(true)) {
                Color.red.presentationSizing(TrimSheetSize(isWholeWindow: isWholeWindow))
            }
        }
    }

    /// On an iPad on its side the clip was in the middle, with the player left and right of it. A phone gives every sheet its whole
    /// width.
    @Test(.enabled("only an iPad has narrow sheets") { await MainActor.run { UIDevice.current.userInterfaceIdiom == .pad } })
    func trimScreen_isAsWideAsAnIPad() async throws {
        let window = try openWindow(TrimSheet(isWholeWindow: true), size: Wide.iPadOnItsSide.size)
        defer { close(window) }
        await eventually("open") { window.rootViewController?.presentedViewController?.view.bounds.width == 1210 }
    }

    // MARK: - Controls

    /// After a swipe away and back, before the pages were at rest, the time stood still.
    @Test
    func timeLine_goesOnAfterASwipeAwayAndBack() async throws {
        try await withAccessibility {
            let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
            let model = VideoPlayerViewModel(favoritesManager: try .isolated(), queue: makeQueue(countingSource(), library))
            let queue = model.feedQueue
            defer { queue.endSession() }
            queue.start()
            await eventually("playing") { queue.isPlayingCurrent && queue.readyAhead(1) && model.playbackManager.videoDuration > 0 }
            // The pager leaves the controls with the video that they had
            let window = try openWindow(WidePlayerControls(viewModel: model, slot: try #require(queue.current)))
            defer { close(window) }
            @MainActor func time() -> String? { elements(in: window).first { $0.accessibilityLabel == "Position" }?.accessibilityValue }
            await eventually("there") { time() != nil }

            queue.advance()
            try await Task.sleep(for: .milliseconds(200))
            queue.goBack()
            await eventually("on screen again") { queue.isPlayingCurrent }
            try await Task.sleep(for: .milliseconds(200))

            let before = time()
            await eventually("goes on from \(before ?? "nothing")", within: 4) { time() != before }
        }
    }

    /// A favorite knows where it should start. The row said "0:05" of "0:00".
    @Test
    func timeLine_ofAVideoThatCannotPlay_isEmpty() async throws {
        try await withAccessibility {
            let queue = makeQueue(countingSource(), Library(good: URL(fileURLWithPath: "/none")))
            let slot = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: "odd", collection: "test")))
            slot.resumeTime = 5
            slot.state = .setAside(.memory)
            let window = try openWindow(WidePlayerControls(viewModel: VideoPlayerViewModel(favoritesManager: try .isolated(), queue: queue), slot: slot))
            defer {
                close(window)
                queue.endSession()
            }
            @MainActor func time() -> String? { elements(in: window).first { $0.accessibilityLabel == "Position" }?.accessibilityValue }
            await eventually("there") { time() != nil }
            #expect(time() == "0:00 of 0:00")
        }
    }

    // MARK: - Touches

    /// Is told about every touch that what lies on it lets through.
    private struct Below: UIViewRepresentable {
        let view: UIView
        func makeUIView(context: Context) -> UIView { view }
        func updateUIView(_ view: UIView, context: Context) {}
    }

    /// Where a view does not take touches, of a window of 400 by 400.
    /// - Parameter isEnough: looks again until this is so, for some seconds. A view needs a moment to appear.
    private func openPlaces(_ view: some View, wait: Double = 0, until isEnough: (Int, Int) -> Bool = { _, _ in true }) async throws -> (Int, of: Int) {
        let below = UIView()
        let window = try openWindow(ZStack { Below(view: below); view }.ignoresSafeArea())
        defer { close(window) }
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        window.layoutIfNeeded()
        try await Task.sleep(for: .seconds(0.2 + wait))
        let places = stride(from: 5, to: 400, by: 10).flatMap { x in stride(from: 5, to: 400, by: 10).map { CGPoint(x: x, y: $0) } }
        var open = 0
        for _ in 0..<50 {
            open = places.filter { window.hitTest($0, with: nil) === below }.count
            if isEnough(open, places.count) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return (open, places.count)
    }

    /// In the middle of the screen, where people tap to hide the UI.
    @Test
    func whyAVideoCannotPlay_isNotInTheWayOfATap() async throws {
        // Before iOS 27 a hit test does not tell of SwiftUI's buttons. Real taps were tried there by hand.
        guard #available(iOS 27.0, *) else { return }
        let slot = QueueSlot(descriptor: FeedDescriptor(identifier: ArchiveIdentifier(identifier: "gone", collection: "test")))
        slot.state = .setAside(.memory)
        let text = try await openPlaces(SlotStatusView(slot: slot, isOffline: false, tryAnother: nil), wait: 0.6)
        #expect(text.0 == text.of)
        let button = try await openPlaces(SlotStatusView(slot: slot, isOffline: false, tryAnother: {}), until: { $0 < $1 })
        #expect(button.0 < button.of && button.0 > button.of * 9 / 10, "only the button")
    }

    @Test
    func whatNobodySees_takesNoTouches() async throws {
        // Before iOS 27 a hit test does not tell of SwiftUI's buttons. Real taps were tried there by hand.
        guard #available(iOS 27.0, *) else { return }
        let ui = PlayerUIState()
        let part = Button { } label: { Color.white }.hidesWithPlayerUI().environment(ui)
        #expect(try await openPlaces(part, until: { open, _ in open == 0 }).0 == 0)
        ui.isWide = true
        ui.toggle()
        let hidden = try await openPlaces(part)
        #expect(hidden.0 == hidden.of)
        ui.toggle()
        // The phone is being turned. For longer than it takes to look, also on a busy Mac.
        ui.beginTurn(for: .seconds(60))
        let turning = try await openPlaces(part)
        #expect(ui.isTurning && turning.0 == turning.of)
    }

    // MARK: - The system's own full screen

    /// Stands in for UIKit, which gives no way to break off an animation.
    private final class Transition: NSObject, UIViewControllerTransitionCoordinator {
        let isCancelled: Bool
        init(isCancelled: Bool) { self.isCancelled = isCancelled }

        let isAnimated = true, presentationStyle = UIModalPresentationStyle.fullScreen, initiallyInteractive = true
        let isInterruptible = true, isInteractive = false, transitionDuration = 0.3, percentComplete: CGFloat = 0
        let completionVelocity: CGFloat = 1, completionCurve = UIView.AnimationCurve.linear
        let containerView = UIView(), targetTransform = CGAffineTransform.identity
        func viewController(forKey key: UITransitionContextViewControllerKey) -> UIViewController? { nil }
        func view(forKey key: UITransitionContextViewKey) -> UIView? { nil }
        func animate(alongsideTransition animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
                     completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil) -> Bool {
            completion?(self)
            return true
        }
        func animateAlongsideTransition(in view: UIView?, animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
                                        completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil) -> Bool { false }
        func notifyWhenInteractionEnds(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
        func notifyWhenInteractionChanges(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
    }

    /// Sideways, the system's controls stay for its own full screen, but not when that was never reached.
    @Test(arguments: [false, true])
    func fullScreenBrokenOff_isNone(isCancelled: Bool) {
        let controller = AVPlayerViewController()
        let coordinator = PlayerSurface.Coordinator(PlayerSurface(player: AVPlayer(), controls: .active, isWide: true) {})
        coordinator.playerViewController(controller, willBeginFullScreenPresentationWithAnimationCoordinator: Transition(isCancelled: isCancelled))
        coordinator.update(controller)
        #expect(controller.showsPlaybackControls == !isCancelled)
        coordinator.playerViewController(controller, willEndFullScreenPresentationWithAnimationCoordinator: Transition(isCancelled: false))
        #expect(!controller.showsPlaybackControls)
    }

    /// A film without its black bars fills its view. The system's full screen has another shape, where that would cut the picture.
    @Test(arguments: [false, true])
    func theSystemsFullScreen_showsTheWholeFile(isCancelled: Bool) {
        let controller = AVPlayerViewController()
        let coordinator = PlayerSurface.Coordinator(PlayerSurface(player: AVPlayer(), controls: .active, isWide: false, fills: true) {})
        coordinator.update(controller)
        #expect(controller.videoGravity == .resizeAspectFill)
        coordinator.playerViewController(controller, willBeginFullScreenPresentationWithAnimationCoordinator: Transition(isCancelled: isCancelled))
        #expect(controller.videoGravity == (isCancelled ? .resizeAspectFill : .resizeAspect))
        coordinator.update(controller)
        #expect(controller.videoGravity == (isCancelled ? .resizeAspectFill : .resizeAspect))
        coordinator.playerViewController(controller, willEndFullScreenPresentationWithAnimationCoordinator: Transition(isCancelled: false))
        #expect(controller.videoGravity == .resizeAspectFill)
    }
}
