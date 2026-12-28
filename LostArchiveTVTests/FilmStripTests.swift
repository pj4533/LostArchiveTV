//
//  FilmStripTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Testing
import UIKit
@testable import LATV

struct FilmStripTilesTests {
    private typealias Key = FilmStripTiles.Key

    @Test
    func pictures_areAlwaysWideEnough() {
        for span in stride(from: 5.6, through: 20_000, by: 37) {
            let scale = span / 334
            let width = exp2(Double(FilmStripTiles.level(secondsPerPoint: scale))) / scale
            #expect(width >= 48 && width <= 96.001)
        }
    }

    @Test
    func visiblePictures_beginInTheMiddle_andStayInTheVideo() {
        let keys = FilmStripTiles.visible(in: TimelineViewport(lower: -2, upper: 3.5), width: 334, duration: 10)
        #expect(Set(keys.map(\.index)) == [0, 1, 2, 3] && keys.first?.index == 0)
        let end = FilmStripTiles.visible(in: TimelineViewport(lower: 5, upper: 10), width: 334, duration: 9.5, margin: 2)
        #expect(Set(end.map(\.index)) == Set(3...9) && end.first?.index == 7)
        #expect(FilmStripTiles.visible(in: .whole(0), width: 334, duration: 0).isEmpty)
    }

    @Test(arguments: [(8.0, 0, 8), (60, 1, 30), (600, 4, 38), (10_800, 8, 43)])
    func wholeVideo_needsFewPictures(duration: Double, level: Int, count: Int) {
        #expect(FilmStripTiles.baseLevel(duration: duration) == level && FilmStripTiles.base(duration: duration).count == count)
    }

    @Test
    func fallbacks_showTheSamePlace() {
        #expect(FilmStripTiles.fallbacks(for: Key(level: 5, index: 100), duration: 10_800).map(\.level) == [6, 7, 8])
        #expect(FilmStripTiles.fallbacks(for: Key(level: 5, index: 100), duration: 10_800).last == Key(level: 8, index: 12))
        #expect(FilmStripTiles.fallbacks(for: Key(level: 8, index: 3), duration: 10_800).isEmpty)
        // Seen in the simulator: the last piece of the whole video was empty. Its middle lies behind the end.
        #expect(FilmStripTiles.fallbacks(for: Key(level: 11, index: 5), duration: 10_800) == [Key(level: 8, index: 42)])
    }
}

extension QueueSuites {
/// The pictures of the strip, from a real video
@MainActor
struct FilmStripCacheTests {
    private typealias Key = FilmStripTiles.Key

    /// 90 seconds: two seconds for each picture of the base, one for the closer ones
    private func cache(duration: Double = 90) async throws -> FilmStripCache {
        FilmStripCache(asset: AVURLAsset(url: try await QueueTestClips.shared.clip(seconds: duration)), duration: duration, scale: 1)
    }

    @Test
    func wholeVideo_isAlwaysThere_andCloserPicturesFollow() async throws {
        // Arrange
        let cache = try await cache()
        #expect(cache.image(for: Key(level: 0, index: 20)) == nil)
        #expect(await eventually { cache.hasWholeVideo })
        #expect(cache.keys.count == 45 && cache.failed.isEmpty)
        let coarse = try #require(cache.image(for: Key(level: 0, index: 20)))

        // Act
        let wanted = (15..<30).map { Key(level: 0, index: $0) }
        cache.want(wanted)

        // Assert
        #expect(await eventually { cache.keys.isSuperset(of: wanted) })
        #expect(cache.image(for: Key(level: 0, index: 20)) !== coarse && coarse.height <= 48)

        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(cache.keys.count == 60, "what is on screen stays")
        cache.want([Key(level: 0, index: 1)])
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(cache.keys.count(where: { $0.level == 1 }) == 45 && cache.keys.count < 48)

        cache.close()
        #expect(cache.keys.isEmpty)
        await always("empty", for: 0.3) { cache.keys.isEmpty }
    }

    @Test
    func picturesThatWereNotDrawnForLongest_goFirst() async throws {
        let cache = try await cache(duration: 240) // 8 seconds for each picture of the base
        #expect(await eventually { cache.hasWholeVideo })
        let first = (0..<FilmStripCache.limit).map { Key(level: 0, index: $0) }
        cache.want(first)
        #expect(await eventually { cache.keys.isSuperset(of: first) })
        _ = cache.image(for: first[0])
        cache.want([Key(level: 0, index: 200), Key(level: 0, index: 201)])
        #expect(await eventually { cache.keys.contains(Key(level: 0, index: 201)) && cache.keys.contains(Key(level: 0, index: 200)) })
        #expect(cache.keys.contains(first[0]) && cache.keys.count(where: { $0.level == 0 }) == FilmStripCache.limit)
        #expect(cache.hasWholeVideo)
        cache.close()
    }

    @Test
    func damagedPlace_isAskedForOnlyOnce() async throws {
        // Arrange - no picture of this file can be made
        let asset = AVURLAsset(url: URL(fileURLWithPath: "/none.mp4"))
        var groups = 0
        let cache = FilmStripCache(duration: 90) {
            groups += 1
            return AVAssetImageGenerator(asset: asset)
        }
        #expect(await eventually { cache.hasWholeVideo })
        let missing = Key(level: 0, index: 80)

        // Act
        cache.want([missing])
        #expect(await eventually(timeout: .seconds(5)) { cache.failed.contains(missing) })
        #expect(groups == 2)
        cache.want([missing])

        // Assert
        #expect(groups == 2)
        cache.close()
    }

    /// In the background every picture may fail, and the strip kept its gaps.
    @Test
    func picturesThatFailed_areMadeWhenTheAppIsBack() async throws {
        // Arrange - a file that cannot be read stands for the background
        let readable = AVURLAsset(url: try await QueueTestClips.shared.clip(seconds: 90))
        let unreadable = AVURLAsset(url: URL(fileURLWithPath: "/none.mp4"))
        var isInBackground = true
        let cache = FilmStripCache(duration: 90) { AVAssetImageGenerator(asset: isInBackground ? unreadable : readable) }
        let wanted = (15..<20).map { Key(level: 0, index: $0) }
        cache.want(wanted)
        #expect(await eventually { cache.failed.count == 50 && cache.keys.isEmpty })

        // Act
        isInBackground = false
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)

        // Assert
        #expect(await eventually { cache.keys.count == 50 && cache.failed.isEmpty })
        #expect(cache.keys.isSuperset(of: wanted))
        cache.close()
    }
}
}
