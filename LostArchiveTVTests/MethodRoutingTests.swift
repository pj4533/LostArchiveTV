//
//  MethodRoutingTests.swift
//  LostArchiveTVTests
//
//  How the ways that a video can be played in become the sources of the queue.
//

import Foundation
import Testing
@testable import LATV

struct MethodRoutingTests {
    typealias Settings = MethodRouter.Settings

    static let items = [("GasolineAge", ArchiveItem.gasolineAge), ("EvolutionOfTheOilIndustry", ArchiveItem.oilIndustry),
                        ("BestofCo99", ArchiveItem.bestOfComdex), ("schoolsw", ArchiveItem.schoolSoftware), ("Bangers", ArchiveItem.bangers)]

    private func metadata(_ item: String, _ files: [ArchiveFile], hasServers: Bool = true) -> ArchiveMetadata {
        var metadata = ArchiveMetadata(files: files, metadata: nil)
        guard hasServers else { return metadata }
        metadata.server = "dn800302.us.archive.org"
        metadata.dir = "/0/items/\(item)"
        metadata.alternates = .init(workable: [.init(server: "dn7.ca.archive.org", dir: "/5/items/\(item)")])
        return metadata
    }

    private func resolved(_ item: String, _ metadata: ArchiveMetadata, _ file: ArchiveFile, _ settings: Settings,
                          kinds: [String: MediaKind] = [:], servers: ServerRecord = ServerRecord()) throws -> ResolvedVideo {
        try VideoResolver.resolved(identifier: ArchiveIdentifier(identifier: item, collection: "test"), metadata: metadata, file: file,
                                   totalFiles: 1, startPosition: 0, servers: servers, settings: settings, kinds: kinds)
    }

    private static func relabelled(_ file: ArchiveFile) -> MediaKind {
        MediaKind(container: .mp4, level: .firstBytes, picture: .init("hvc1", tag: "hev1"), sound: ["mp4a.40.2"], fileBytes: file.byteCount, index: 32..<5000)
    }

    // MARK: - Only direct

    /// What release/1.2 (79d4a32) made of these items, written down from a run of it: every video with its copies, best first.
    private static let released = [
        "GasolineAge": [["GasolineAge.mp4", "GasolineAge.m4v"]],
        "EvolutionOfTheOilIndustry": [["EvolutionOfTheOilIndustry.mp4", "EvolutionOfTheOilIndustry.m4v"]],
        "BestofCo99": [["BestofCo99.mp4", "BestofCo99_512kb.mp4"], ["BestofCo99_64kb.mp4"], ["BestofCo99_256kb.mp4"], ["BestofCo99_edit.mp4"]],
        "schoolsw": [["schoolsw.mp4", "schoolsw_512kb.mp4"], ["schoolsw_64kb.mp4"], ["schoolsw_256kb.mp4"], ["schoolsw_edit.mp4"]],
        "Bangers": [["Bangers & Mash - Voodoo Elvis - 1080p.ia.mp4", "Bangers & Mash - Voodoo Elvis - 1080p.mp4"]],
    ]

    /// The choice of files is not a matter of the methods, and it did change once: copies that came with an upload are no videos of
    /// their own any more, but the last choice of theirs. Nothing else is different.
    @Test(arguments: items) func fileChoice_isThatOfTheRelease_butForUploadedCopies(item: (name: String, files: [ArchiveFile])) throws {
        let released = try #require(Self.released[item.name]), now = PlayableFileSelector.videos(in: item.files).map { $0.map(\.name) }
        let hasUploadedCopies = item.files.contains { PlayableFileSelector.soundApartFormats.contains($0.format ?? "") }
        #expect(now == (hasUploadedCopies ? [released.flatMap { $0 }] : released))
    }

    /// As the resolver made its sources before there were other methods: what is played, where from, and what is stored.
    private func before(_ item: String, _ metadata: ArchiveMetadata, _ file: ArchiveFile, _ servers: ServerRecord) throws -> [[String]] {
        let others = PlayableFileSelector.copies(of: file.name, in: metadata.files).filter { $0.name != file.name }
        return servers.ordered(try ([file] + others).flatMap { copy -> [PlaybackSource] in
            let download = try #require(ArchiveAddress.download(identifier: item, file: copy.name))
            return (ArchiveAddress.allDirect(metadata: metadata, file: copy.name) + [download]).map { .direct(file: copy, url: $0, download: download) }
        }).map(Self.described)
    }

    private static func described(_ source: PlaybackSource) -> [String] {
        [source.file.name, source.directURL?.absoluteString ?? "none", source.downloadURL.absoluteString]
    }

    @Test(arguments: items, [true, false])
    func directOnly_givesExactlyTodaysSources(item: (name: String, files: [ArchiveFile]), hasServers: Bool) throws {
        let metadata = metadata(item.name, item.files, hasServers: hasServers), videos = PlayableFileSelector.selectFiles(from: item.files)
        // Whatever is known of the files and whichever causes are on, nobody asks the router
        let kinds = Dictionary(uniqueKeysWithValues: item.files.map { ($0.name, Self.relabelled($0)) })
        let settings = Settings(methods: [.direct], indexed: Set(MethodRouter.IndexedCause.allCases))
        // Servers that are not known yet take turns, so both records have to see the same videos
        let servers = ServerRecord(), old = ServerRecord()
        #expect(!videos.isEmpty)
        for file in videos + videos {
            let expected = try before(item.name, metadata, file, old)
            let video = try resolved(item.name, metadata, file, settings, kinds: kinds, servers: servers)
            #expect(video.sources.map(Self.described) == expected)
            #expect(expected.count >= (hasServers ? 3 : 1))
            #expect(video.sources.allSatisfy { $0.method == .direct && $0.mirrors.isEmpty && !$0.needsPieces })
            #expect(video.video.asset.url.absoluteString == expected.first?[1] && video.video.videoURL.absoluteString == expected.first?[2])
            #expect(video.video.mp4File.name == expected.first?[0] && Set(video.sources.map(\.id)).count == expected.count)
        }
    }

    /// The switches reach the queue and the resolver.
    @Test func thisBuild_playsWhatIsSwitchedOn() {
        let settings = PlaybackSwitches.settings(arguments: [], hasExternalRoute: false)
        #expect(settings.methods.count > 1)
        #expect(PlaybackQueue.Configuration().methods == settings.methods)
        let routing = VideoResolver(archiveService: ArchiveService()).routing()
        #expect(routing.methods == settings.methods && routing.indexed == settings.indexed)
    }

    // MARK: - With other methods

    /// Each copy is tried in all its ways before the next one, and all of them ask the faster server first.
    @Test func indexed_comesAfterAllAddressesOfItsFile() throws {
        let item = "GasolineAge", metadata = metadata(item, ArchiveItem.gasolineAge)
        let servers = ServerRecord()
        for (host, seconds) in [("dn800302.us.archive.org", 9.0), ("dn7.ca.archive.org", 1)] {
            for _ in 0..<3 { try servers.note(#require(URL(string: "https://\(host)/a.mp4")), seconds: seconds, duration: 60) }
        }
        let video = try resolved(item, metadata, ArchiveItem.gasolineAge[1], Settings(methods: [.direct, .indexed], heavyFrom: .infinity), servers: servers)
        #expect(video.sources.map { "\($0.file.name) \($0.host)" } == [
            "GasolineAge.mp4 dn7.ca.archive.org", "GasolineAge.mp4 dn800302.us.archive.org", "GasolineAge.mp4 archive.org", "GasolineAge.mp4 indexed",
            "GasolineAge.m4v dn7.ca.archive.org", "GasolineAge.m4v dn800302.us.archive.org", "GasolineAge.m4v archive.org", "GasolineAge.m4v indexed",
        ])
        let stored = try #require(video.sources.first { $0.isStored })
        #expect(stored.mirrors.map(\.host) == ["dn7.ca.archive.org", "dn800302.us.archive.org", "archive.org"], "The faster server first, as for the player")
        #expect(stored.directURL == nil && !stored.isDirect && !stored.needsPieces && stored.downloadURL == stored.mirrors.last)
    }

    /// A stored film must never be played by its address: AVPlayer would show some of them black, without an error.
    @Test func storedFilmFirst_hasAnAssetThatCannotLoad() async throws {
        let file = ArchiveItem.gasolineAge[1], metadata = metadata("GasolineAge", [file])
        let settings = Settings(methods: [.direct, .indexed], indexed: [.relabelled])
        let video = try resolved("GasolineAge", metadata, file, settings, kinds: [file.name: Self.relabelled(file)])
        #expect(video.sources.map(\.method) == [.indexed])
        #expect(video.sources.first?.needsPieces == true, "The trim screen cannot read this file")
        #expect(video.video.asset.url.isFileURL)
        #expect(video.video.videoURL.absoluteString == "https://archive.org/download/GasolineAge/GasolineAge.mp4", "This is what a favorite stores")
        await #expect(throws: (any Error).self) { _ = try await video.video.asset.load(.tracks) }
    }

    @Test func soundThatThePlayerLeavesOut_needsPiecesToo() throws {
        let file = ArchiveItem.gasolineAge[1]
        var kind = Self.relabelled(file)
        kind.picture = .init("avc1")
        #expect(MethodRouter.isReadWhole(kind) && MethodRouter.isReadWhole(nil))
        kind.sound = [".mp3"]
        #expect(!MethodRouter.isReadWhole(kind))
        kind.container = .quickTime
        #expect(MethodRouter.isReadWhole(kind))
        kind.container = .matroska
        #expect(!MethodRouter.isReadWhole(kind))
    }

    /// AVFoundation cannot open a file whose start is missing, although its pictures and its sound are of the usual kind.
    @Test(arguments: [Finding.endOnly, .startOverwritten, .noIndex]) func restoredFilm_needsPiecesToo(finding: Finding) throws {
        let file = ArchiveItem.gasolineAge[1], metadata = metadata("GasolineAge", [file])
        var kind = Self.relabelled(file)
        kind.picture = .init("avc1")
        kind.findings = [finding]
        #expect(!MethodRouter.isReadWhole(kind))
        let settings = Settings(methods: [.direct, .indexed, .packagedCopy])
        let sources = try resolved("GasolineAge", metadata, file, settings, kinds: [file.name: kind]).sources
        #expect(!sources.isEmpty && sources.allSatisfy { $0.isStored && $0.needsPieces })
        // A file that broke off can be opened, and what is there of it can be trimmed
        kind.findings = [.brokenOff]
        #expect(MethodRouter.isReadWhole(kind))
    }

    @Test func videoWithoutAWay_waitsForOne() throws {
        let file = ArchiveItem.gasolineAge[1], metadata = metadata("GasolineAge", [file])
        #expect(throws: PlaybackFailure.needs(.method([.packagedCopy, .packagedConvert]))) {
            try resolved("GasolineAge", metadata, file, Settings(methods: [.direct, .indexed]), kinds: [file.name: Self.relabelled(file)])
        }
    }

    // MARK: - The whole resolver

    private func resolver(_ settings: Settings, _ kinds: KindCache) -> VideoResolver {
        VideoResolver(archiveService: ArchiveService(), servers: ServerRecord(), startsAtBeginning: { true }, routing: { settings }, kinds: kinds)
    }

    /// What was found out about a file before counts, and an item is not given up for one of its videos.
    @Test func knownKind_movesTheVideo_andAnotherVideoOfTheItemPlays() async throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).json"), kinds = KindCache(url: url, delay: 60)
        let first = archiveFile("one.mp4", "h.264"), second = archiveFile("two.mp4", "h.264"), metadata = metadata("item", [first, second])
        await kinds.note(Self.relabelled(first), of: StoreFile(identifier: "item", file: first, metadata: metadata))
        let any = FeedDescriptor(identifier: ArchiveIdentifier(identifier: "item", collection: "test"))
        var one = any
        one.chosenFile = "one.mp4"

        // Switched on, the film goes through the store
        let on = resolver(Settings(methods: [.direct, .indexed], indexed: [.relabelled]), kinds)
        #expect(try await on.resolve(one, in: metadata).sources.map(\.method) == [.indexed])
        // Without its way it waits, and only the video that was asked for
        let off = resolver(Settings(methods: [.direct, .indexed]), kinds)
        await #expect(throws: PlaybackFailure.needs(.method([.packagedCopy, .packagedConvert]))) { try await off.resolve(one, in: metadata) }
        for _ in 0..<12 { #expect(try await off.resolve(any, in: metadata).video.mp4File.name == "two.mp4") }
        // And with everything off, it is played as ever
        #expect(try await resolver(Settings(), kinds).resolve(one, in: metadata).sources.allSatisfy { $0.method == .direct })
    }

    // MARK: - Failures of a stored film

    /// None of them may prove anything against a video by itself, and two of them are none.
    @Test func filmErrors_becomeFailuresOfTheQueue() throws {
        let one = try #require(URL(string: "https://archive.org/a")), two = try #require(URL(string: "https://archive.org/b"))
        let table: [(any Error, PlaybackFailure?)] = [
            (MP4Error.unsupported("x"), .wrongMethod), (FirstPicture.Failure.notDecoded(-1), .decodeFailed), (FilmFailure.noResources, .noResources),
            (RangeStoreError.refused([one: 404, two: 410]), .fileMissing), (RangeStoreError.refused([one: 404, two: 403]), .refused(403)),
            (RangeStoreError.changed(size: 5), .badAnswer), (URLError(.badURL), .unknown("NSURLErrorDomain_-1000")),
            (CancellationError(), nil), (MediaServer.Failure.suspended, nil), (FirstPicture.Failure.noDecoder(-1), nil),
        ]
        for (error, failure) in table { #expect(PlaybackFailure(film: error) == failure, "\(error)") }
        #expect(PlaybackFailure.wrongMethod.isAboutTheWay && PlaybackFailure.needs(.method([.indexed])).isAboutTheWay)
        #expect(!PlaybackFailure.fileMissing.isAboutTheWay && !PlaybackFailure.noResources.isAboutTheWay && !PlaybackFailure.timedOut.isAboutTheWay)
    }
}
