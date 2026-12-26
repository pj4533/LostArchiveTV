//
//  ServerRaceTests.swift
//  LostArchiveTVTests
//
//  Most items are on two servers, and either can be the faster one.
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

struct ServerRecordTests {
    private final class Clock: @unchecked Sendable { var time = 1000.0 }

    private func source(_ server: String, _ file: String = "a.mp4") throws -> PlaybackSource {
        let permanent = try #require(URL(string: "https://archive.org/download/a/\(file)"))
        return PlaybackSource.direct(file: ArchiveFile(name: file, format: "h.264", size: nil, length: nil),
                              url: server.isEmpty ? permanent : try #require(URL(string: "https://\(server).archive.org/0/\(file)")),
                              download: permanent)
    }

    @Test
    func groups_areReadFromTheHost() throws {
        #expect(ServerRecord.group(of: try #require(try source("dn800302.us").directURL)) == "us")
        #expect(ServerRecord.group(of: try #require(try source("dn710701.ca").directURL)) == "ca")
        #expect(ServerRecord.group(of: try #require(try source("").directURL)) == nil)
    }

    /// As it happened on one evening: first the item's own servers were faster, two hours later the ones with a copy.
    @Test
    func order_followsTheServersThatAreFasterNow() throws {
        let clock = Clock()
        let record = ServerRecord(now: { clock.time })
        let own = try source("dn1.us"), copy = try source("dn2.ca"), permanent = try source("")
        func note(_ us: Double, _ ca: Double) throws {
            for _ in 0..<3 {
                record.note(try #require(own.directURL), seconds: us, duration: 600)
                record.note(try #require(copy.directURL), seconds: ca, duration: 600)
            }
        }
        try note(1.7, 2.2)
        for _ in 0..<4 { #expect(record.ordered([own, copy, permanent]) == [own, copy, permanent]) }
        clock.time += 2 * 3600
        try note(4.2, 2.4)
        for _ in 0..<4 { #expect(record.ordered([own, copy, permanent]) == [copy, own, permanent]) }
        #expect(record.usualSeconds(duration: 600).map { abs($0 - 2.4) < 0.01 } == true)
    }

    @Test
    func unknownServers_takeTurns_andOldKnowledgeIsForgotten() throws {
        let clock = Clock()
        let record = ServerRecord(now: { clock.time })
        let sources = [try source("dn1.us"), try source("dn2.ca"), try source("")]
        func firsts() -> Set<String?> { Set((0..<4).map { _ in record.ordered(sources)[0].directURL?.host }) }
        #expect(firsts().count == 2 && record.usualSeconds(duration: 60) == nil)
        for _ in 0..<2 { record.note(try #require(sources[0].directURL), seconds: 1, duration: 60) }
        #expect(firsts().count == 2, "the other one still has to show what it can do")
        for _ in 0..<2 { record.note(try #require(sources[1].directURL), seconds: 9, duration: 60) }
        #expect(firsts() == ["dn1.us.archive.org"])
        clock.time += 600
        #expect(firsts().count == 2)
    }

    /// A long film takes longer to load from any server. That says nothing against the one it came from.
    @Test
    func longFilms_doNotCountAgainstTheirServer() throws {
        let record = ServerRecord()
        let own = try source("dn1.us"), copy = try source("dn2.ca")
        for _ in 0..<3 {
            record.note(try #require(own.directURL), seconds: 6, duration: 5400)
            record.note(try #require(copy.directURL), seconds: 3, duration: 60)
        }
        #expect(record.ordered([copy, own]) == [own, copy])
    }

    @Test
    func copiesOfAVideo_keepTheirOrder() throws {
        let record = ServerRecord()
        let sources = [try source("dn1.us"), try source("dn2.ca"), try source(""), try source("dn1.us", "b.mp4"),
                       try source("dn2.ca", "b.mp4"), try source("", "b.mp4")]
        for _ in 0..<4 { #expect(record.ordered(sources).map(\.file.name) == sources.map(\.file.name)) }
    }
}

extension SideBySideSuites {
@MainActor
struct ServerRaceTests {
    /// The first part of the path stands for the group of servers.
    fileprivate func configuration(_ change: (inout PlaybackQueue.Configuration) -> Void = { _ in }) -> PlaybackQueue.Configuration {
        var configuration = PlaybackQueue.Configuration.quick
        configuration.servers = ServerRecord(group: { $0.pathComponents.count > 2 ? $0.pathComponents[1] : nil })
        configuration.rivalAfter = 0.4
        configuration.stallDeadline = 30
        configuration.directStallDeadline = 30
        configuration.slowAfter = 30
        change(&configuration)
        return configuration
    }

    fileprivate func queue(_ library: Library, _ configuration: PlaybackQueue.Configuration, _ conditions: NetworkConditions = .init(),
                           first: String = "a") -> PlaybackQueue {
        makeQueue(ListFeedSource(items: { identifiers([first, "odd"] + (0..<20).map { "b\($0)" }) }), library, configuration,
                  connectivity: AsyncStream { $0.yield(conditions) })
    }

    @Test
    func lateLoad_getsARival_andTheLoserStops() async throws {
        let server = try await TestVideoServer.start(serving: try await QueueTestClips.shared.clip(seconds: 120))
        defer { server.stop() }
        let library = Library(good: try QueueTestClips.file("ordinary"), [
            "odd": .mirrored([try server.url("paced-9000"), try server.url("ok")], fallback: try server.url("permanent")),
        ])
        let queue = queue(library, configuration())
        queue.start()
        await eventually("ready from the other server", within: 5) { queue.next?.isReady == true }
        let odd = try #require(queue.next), expected = try server.url("ok")
        #expect(odd.source?.directURL == expected && odd.attempts == 0 && odd.rival == nil)
        #expect(await library.lookupCount("odd") == 1)
        try await Task.sleep(for: .seconds(2.5))
        let sent = server.sentBytes(path: "/paced-9000/clip.mp4")
        await always("the slow one is let go", for: 1) { server.sentBytes(path: "/paced-9000/clip.mp4") == sent }
        #expect(queue.advance() === odd && queue.isPlayingCurrent)
        queue.endSession()
    }

    /// Leaving the first one for good would have made it worse.
    @Test
    func rivalThatIsSlower_changesNothing() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, [
            "odd": .mirrored([try server.url("slow-0.5"), try server.url("silent")], fallback: try server.url("permanent")),
        ])
        let queue = queue(library, configuration())
        queue.start()
        await eventually("a second source is asked") { server.behavioursSeen.contains("silent") }
        await eventually("ready") { queue.next?.isReady == true }
        let expected = try server.url("slow-0.5")
        #expect(queue.next?.source?.directURL == expected && queue.next?.rival == nil && queue.next?.attempts == 0)
        queue.endSession()
    }

    @Test
    func onlyAFewVideosHaveARivalAtOnce() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        var entries: [String: Library.Entry] = [:]
        for index in 0..<20 {
            entries["b\(index)"] = .mirrored([try server.url("silent", "\(index).mp4"), try server.url("silent", "copy\(index).mp4")],
                                             fallback: try server.url("permanent"))
        }
        let queue = queue(Library(good: good, entries), configuration())
        queue.start()
        func rivals() -> Int { queue.allSlots.filter { $0.rival != nil }.count }
        await eventually("some") { rivals() == queue.configuration.rivals }
        await always("never more", for: 1.5) { rivals() <= queue.configuration.rivals }
        queue.endSession()
    }

    @Test(arguments: [NetworkConditions(isExpensive: true), NetworkConditions(isConstrained: true)])
    func onMeteredNetworks_onlyTheVideoOnScreenGetsARival_andLate(conditions: NetworkConditions) async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, [
            "a": .mirrored([try server.url("paced-9000", "a.mp4"), try server.url("ok", "a.mp4")], fallback: try server.url("permanent")),
            "odd": .mirrored([try server.url("paced-9000"), try server.url("ok")], fallback: try server.url("permanent")),
        ])
        let queue = queue(library, configuration { $0.stallDeadline = 1.5 }, conditions)
        await eventually("network known") { queue.network == conditions }
        queue.start()
        let began = ProcessInfo.processInfo.systemUptime
        await eventually("plays from the other server") { queue.isPlayingCurrent && queue.current?.isReady == true }
        #expect(ProcessInfo.processInfo.systemUptime - began > 1.5)
        let expected = try server.url("ok", "a.mp4")
        #expect(queue.current?.source?.directURL == expected)
        await always("the next one waits", for: 1) { queue.next?.rival == nil }
        queue.endSession()
    }
}
}

extension QueueSuites {
/// The second server has to win within half a second.
@MainActor
@Suite(.serialized)
struct ServerRaceSpeedTests {
    private let base = SideBySideSuites.ServerRaceTests()

    @Test
    func firstSourceThatFails_leavesTheSlotToTheRival() async throws {
        let good = try await QueueTestClips.shared.clip(seconds: 30)
        let server = try await TestVideoServer.start(serving: good)
        defer { server.stop() }
        let library = Library(good: good, [
            "odd": .mirrored([try server.url("silent"), try server.url("slow-0.6")], fallback: try server.url("permanent")),
        ])
        let queue = base.queue(library, base.configuration { $0.stallDeadline = 1 })
        queue.start()
        await eventually("ready") { queue.next?.isReady == true }
        #expect(server.requestCount("silent") == 1 && !server.behavioursSeen.contains("permanent"))
        #expect(await library.lookupCount("odd") == 1)
        queue.endSession()
    }
}
}
