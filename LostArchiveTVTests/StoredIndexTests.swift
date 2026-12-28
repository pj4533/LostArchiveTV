//
//  StoredIndexTests.swift
//  LostArchiveTVTests
//

import Foundation
import os
import Testing
@testable import LATV

extension QueueSuites {
/// Reading an index in small parts through the byte store.
/// By itself: it counts requests, and on a busy Mac the store asks again.
@Suite(.timeLimit(.minutes(1)))
struct StoredIndexTests {
    private static let content = RangeServer.content(3_000_000)

    private static func store() -> RangeStore {
        var configuration = RangeStore.Configuration()
        configuration.silence = 3
        configuration.delays = [0, 0.1, 0.2]
        return RangeStore(configuration: configuration, throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
    }

    private static func reader(_ server: RangeServer, _ store: RangeStore = store()) throws -> StoredIndex {
        let file = StoreFile(identifier: UUID().uuidString, name: "film.mp4", mirrors: [try server.url()], size: Int64(content.count))
        return StoredIndex(StoredFile(store: store, file: file) { .current }, size: Int64(content.count))
    }

    @Test func smallParts_loadPagesOnce() async throws {
        let server = try await RangeServer(Self.content), index = try Self.reader(server), page = Int(StoredIndex.pageBytes)
        for range in [5..<20, page - 3..<page + 3, page + 100..<page + 200, 2_500_000..<2_500_010] {
            let bytes = try await index.bytes(Int64(range.lowerBound)..<Int64(range.upperBound))
            #expect(bytes == Self.content.subdata(in: range))
        }
        #expect(server.sentBytes == 3 * page)
        #expect(server.requests.count == 3)
    }

    @Test func readersAtTheSameTime_shareARequest() async throws {
        let server = try await RangeServer(Self.content, delay: 0.1), index = try Self.reader(server)
        async let one = index.bytes(100..<200), two = index.bytes(150..<300)
        #expect(try await one == Self.content.subdata(in: 100..<200))
        #expect(try await two == Self.content.subdata(in: 150..<300))
        #expect(server.requests.count == 1)
    }

    /// Pictures and sound are read in blocks, which are kept for the player.
    @Test func whatIsNotTheIndex_isReadInBlocks() async throws {
        let server = try await RangeServer(Self.content), index = try Self.reader(server)
        await index.indexIs(at: 0..<100_000)
        #expect(try await index.bytes(2_000_000..<2_000_100) == Self.content.subdata(in: 2_000_000..<2_000_100))
        #expect(server.sentBytes == Int(RangeStore.blockBytes))
    }

    /// The quick request fails, and the store knows how to wait.
    @Test(arguments: [RangeServer.Reply.status(503), .cut(100), .whole]) func trouble_isLeftToTheStore(reply: RangeServer.Reply) async throws {
        let isFirst = OSAllocatedUnfairLock(initialState: true)
        let server = try await RangeServer(Self.content) { _ in isFirst.withLock { first in defer { first = false }; return first ? reply : .content } }
        let index = try Self.reader(server)
        #expect(try await index.bytes(1_000_000..<1_000_100) == Self.content.subdata(in: 1_000_000..<1_000_100))
        #expect(server.requests.count >= 2)
    }
}
}
