//
//  KindCacheTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

struct KindCacheTests {
    private let url = FileManager.default.temporaryDirectory.appending(path: "kinds-\(UUID().uuidString).json")

    private func file(_ name: String = "film.mp4", size: Int64? = 1000, version: String? = "1") -> StoreFile {
        StoreFile(identifier: "item", name: name, mirrors: [], size: size, version: version)
    }

    private var kind: MediaKind {
        var picture = MediaKind.Picture("avc1", width: 640, height: 480)
        picture.isInterlaced = true
        return MediaKind(container: .mp4, level: .firstBytes, picture: picture, sound: ["mp4a.40.2"], fileBytes: 1000, index: 32..<900,
                         missingAtEnd: 5, findings: [.brokenOff])
    }

    @Test func theNextLaunch_knowsIt() async {
        let cache = KindCache(url: url)
        await cache.note(kind, of: file())
        await cache.save()
        #expect(await KindCache(url: url).kind(of: file()) == kind)
        #expect(await KindCache(url: url).kind(of: file("other.mp4")) == nil)
    }

    @Test func aChange_isWrittenByItself() async throws {
        let cache = KindCache(url: url, delay: 0.05)
        await cache.note(kind, of: file())
        for _ in 0..<500 where !FileManager.default.fileExists(atPath: url.path) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await KindCache(url: url).kind(of: file()) == kind)
    }

    @Test func aFileThatWasReplaced_isUnknown() async {
        let cache = KindCache(url: url)
        await cache.note(kind, of: file())
        #expect(await cache.kind(of: file(size: 1001)) == nil)
        #expect(await cache.kind(of: file(version: "2")) == nil)
        // Metadata without them says nothing about a change
        #expect(await cache.kind(of: file(size: nil, version: nil)) == kind)
    }

    @Test func aGuess_isNotKept_andTheBetterKnowledgeStays() async {
        let cache = KindCache(url: url)
        await cache.note(MediaKind(container: .mp4, level: .metadata), of: file())
        #expect(await cache.kind(of: file()) == nil)
        var better = kind
        better.level = .index
        better.soundGap = 4_000_000
        await cache.note(better, of: file())
        await cache.note(kind, of: file())
        #expect(await cache.kind(of: file()) == better)
    }

    @Test func tooMany_dropTheOldest() async {
        let cache = KindCache(url: url, most: 10)
        for number in 0..<10 { await cache.note(kind, of: file("\(number)")) }
        _ = await cache.kind(of: file("0"))
        await cache.note(kind, of: file("10"))
        #expect(await cache.kind(of: file("0")) != nil)
        #expect(await cache.kind(of: file("1")) == nil)
        #expect(await cache.kind(of: file("10")) != nil)
    }

    @Test(arguments: ["no JSON", #"{"format":0,"entries":{}}"#]) func anUnreadableFile_isStartedAnew(text: String) async throws {
        try Data(text.utf8).write(to: url)
        let cache = KindCache(url: url)
        #expect(await cache.kind(of: file()) == nil)
        await cache.note(kind, of: file())
        await cache.save()
        #expect(await KindCache(url: url).kind(of: file()) == kind)
    }
}
