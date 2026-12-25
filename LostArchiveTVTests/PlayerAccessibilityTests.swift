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
}
}
