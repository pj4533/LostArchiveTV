//
//  FullScreenPlayerTests.swift
//  LostArchiveTVTests
//

import AVKit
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
    private func openWindow(_ view: some View, size: CGSize? = Wide.phone.size) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        if let size { window.frame = CGRect(origin: .zero, size: size) }
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return window
    }

    private func close(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func labels(_ window: UIWindow) -> [String] { elements(in: window).compactMap(\.accessibilityLabel) }

    private func tap(_ window: UIWindow) {
        #expect(elements(in: window).first { $0.accessibilityLabel == Self.tapLayer }?.accessibilityActivate() == true)
    }

    /// Which parts of the screen beside a 4:3 picture are lit: the first pixels at the left edge, and all the others.
    private func light(_ window: UIWindow) throws -> (edge: Int, rest: Int) {
        let size = window.bounds.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        let image = try #require(picture.cgImage)
        var gray = [UInt8](repeating: 0, count: image.width * image.height)
        let context = try #require(CGContext(data: &gray, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(origin: .zero, size: size))
        let film = AVMakeRect(aspectRatio: CGSize(width: 4, height: 3), insideRect: window.bounds).insetBy(dx: -2, dy: -2)
        let lit = gray.indices.filter { gray[$0] > 24 }.map { CGPoint(x: $0 % image.width, y: $0 / image.width) }.filter { !film.contains($0) }
        return (lit.filter { $0.x < 6 }.count, lit.filter { $0.x >= 6 }.count)
    }

    private func hidesHomeIndicator(_ window: UIWindow) -> Bool {
        var controller = window.rootViewController
        while let next = controller?.presentedViewController ?? controller?.childForHomeIndicatorAutoHidden { controller = next }
        return controller?.prefersHomeIndicatorAutoHidden == true
    }

    /// One tap leaves nothing but the picture, and another brings everything back.
    private func checkTaps(_ window: UIWindow, needs: [String]) async throws {
        // The system names its picture later than the rest
        await eventually("all there") { (needs + ["Video"]).allSatisfy(labels(window).contains) }
        var light = try light(window)
        await eventually("fades in") { light = (try? self.light(window)) ?? light; return light.edge > 100 && light.rest > 500 }
        let before = labels(window)
        // What is only there for a keyboard
        #expect(!before.contains("Show Controls"))

        tap(window)
        await eventually("nothing else") { Set(labels(window)) == [Self.tapLayer, "Video"] }
        await eventually("dark") { light = (try? self.light(window)) ?? light; return light == (0, 0) }
        await eventually("no home indicator") { hidesHomeIndicator(window) }

        tap(window)
        await eventually("everything is back") { labels(window) == before }
        let missing = Set(before).subtracting(labels(window)), new = Set(labels(window)).subtracting(before)
        #expect(missing.isEmpty && new.isEmpty, "missing \(missing), new \(new)")
        await eventually("lit again") { light = (try? self.light(window)) ?? light; return light.edge > 100 && light.rest > 500 }
    }

    @Test(arguments: Wide.allCases)
    func home_oneTapLeavesOnlyThePicture(wide: Wide) async throws {
        try await withAccessibility {
            let library = Library(good: try await QueueTestClips.shared.clip(seconds: 30))
            let queue = makeQueue(countingSource(), library)
            let window = try openWindow(ContentView(homeQueue: queue), size: wide.size)
            defer {
                close(window)
                queue.endSession()
            }
            await eventually("playing") { queue.isPlayingCurrent && queue.readyAhead(2) }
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

    /// The bar of an iPad goes with the rest. Nothing is said about it otherwise: that would put it on the home feed of a phone.
    @Test
    func statusBar_goesWithTheUI() async throws {
        let ui = PlayerUIState()
        ui.isWide = true
        let window = try openWindow(Color.black.hidesSystemUIWithPlayerUI().environment(ui), size: Wide.iPadUpright.size)
        defer { close(window) }
        @MainActor func isHidden() -> Bool {
            var controller = window.rootViewController
            while let next = controller?.childForStatusBarHidden { controller = next }
            return controller?.prefersStatusBarHidden == true
        }
        await always("there", for: 0.3) { !isHidden() }
        ui.toggle()
        await eventually("gone") { isHidden() }
        ui.toggle()
        await eventually("there again") { !isHidden() }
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
    func list_oneTapLeavesOnlyThePicture_alsoWithANotice(wide: Wide) async throws {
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
}
