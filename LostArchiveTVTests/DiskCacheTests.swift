import Foundation
import os
import Testing
@testable import LATV

/// A folder for one test, deleted with this object.
final class TestFolder: Sendable {
    let url = URL.temporaryDirectory.appending(path: "LATVTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    deinit { try? FileManager.default.removeItem(at: url) }

    var bytesOfPieces: Int {
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        return (files?.allObjects as? [URL] ?? []).filter { $0.lastPathComponent != "info.json" }.reduce(0) { sum, file in
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            return sum + (values?.isRegularFile == true ? values?.fileSize ?? 0 : 0)
        }
    }
}

struct DiskCacheTests {
    private static func piece(_ byte: UInt8, _ count: Int = 1000) -> Data { Data(repeating: byte, count: count) }

    @Test func pieces_surviveTheApp_andKeepTheirFilm() async {
        let folder = TestFolder()
        let first = DiskCache(folder: folder.url)
        #expect(await first.write(Self.piece(1), "0", of: "a", size: 5000, version: "v1"))
        #expect(await first.write(Self.piece(2), "3", of: "a", size: 5000))
        #expect(await first.write(Self.piece(3), "start-1", of: "b", size: 7000))

        let second = DiskCache(folder: folder.url)
        #expect(await second.open("a", size: 5000, version: "v1") == .init(size: 5000, names: ["0", "3"]))
        #expect(await second.open("a", size: nil, version: nil) == .init(size: 5000, names: ["0", "3"]))
        #expect(await second.read("3", of: "a") == Self.piece(2))
        #expect(await second.read("start-1", of: "b") == Self.piece(3))
        #expect(await second.read("1", of: "a") == nil)
        #expect(await second.bytes == 3000)
        #expect(await second.bytes(of: "a") == 2000)
    }

    @Test(arguments: [(Int64(5001), "v1"), (Int64(5000), "v2")])
    func anotherSizeOrVersion_dropsTheFilm(size: Int64, version: String) async {
        let folder = TestFolder()
        let cache = DiskCache(folder: folder.url)
        await cache.write(Self.piece(1), "0", of: "a", size: 5000, version: "v1")
        #expect(await cache.write(Self.piece(9), "1", of: "a", size: 5001) == false, "Two contents never mix")
        #expect(await cache.open("a", size: size, version: version) == .init())
        #expect(await cache.read("0", of: "a") == nil)
        #expect(folder.bytesOfPieces == 0)
    }

    @Test func limit_dropsTheOnesNotUsedForLongest() async {
        let folder = TestFolder()
        let cache = DiskCache(folder: folder.url, mostBytes: 10_000)
        for index in 0..<10 { await cache.write(Self.piece(UInt8(index)), "\(index)", of: "film\(index)", size: 1000) }
        #expect(await cache.read("0", of: "film0") != nil)
        await cache.write(Self.piece(10), "10", of: "film10", size: 1000)
        #expect(await cache.bytes <= 10_000)
        #expect(folder.bytesOfPieces == (await cache.bytes))
        #expect(await cache.read("0", of: "film0") != nil, "Just used")
        #expect(await cache.read("1", of: "film1") == nil)
        #expect(await cache.read("10", of: "film10") != nil)
    }

    @Test func littleFreeSpace_lowersTheLimit() async {
        let folder = TestFolder()
        let free = OSAllocatedUnfairLock(initialState: Int64(60_000))
        let cache = DiskCache(folder: folder.url, freeSpace: { _ in free.withLock { $0 } })
        for index in 0..<10 { await cache.write(Self.piece(1), "\(index)", of: "a", size: 10_000) }
        #expect(await cache.bytes <= 3000, "5% of 60 kB")
        free.withLock { $0 = 0 }
        let full = DiskCache(folder: TestFolder().url, freeSpace: { _ in free.withLock { $0 } })
        #expect(await full.write(Self.piece(1), "0", of: "a", size: 1000) == false)
    }

    @Test func emptiedOrDamagedFolder_isNoticed() async throws {
        let folder = TestFolder()
        let cache = DiskCache(folder: folder.url)
        await cache.write(Self.piece(1), "0", of: "a", size: 5000)
        await cache.write(Self.piece(2), "1", of: "a", size: 5000)
        try Self.piece(1, 10).write(to: folder.url.appending(path: "a/0"))
        #expect(await cache.read("0", of: "a") == nil, "Cut short")
        // The system empties the caches folder while the app runs
        try FileManager.default.removeItem(at: folder.url)
        #expect(await cache.read("1", of: "a") == nil)
        #expect(await cache.bytes == 0)
        #expect(await cache.write(Self.piece(3), "2", of: "a", size: 5000), "And it goes on")
        #expect(await cache.read("2", of: "a") == Self.piece(3))
    }

    @Test func freeSpace_isKnown() throws {
        #expect(try #require(FreeSpace.bytes(at: URL.cachesDirectory)) > 0)
    }
}
