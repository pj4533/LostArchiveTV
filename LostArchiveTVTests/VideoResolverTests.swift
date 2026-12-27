//
//  VideoResolverTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

struct StillFrameSelectorTests {
    private let frames = [1, 90, 150, 210].map {
        archiveFile("GasolineAge.thumbs/GasolineAge_\(String(format: "%06d", $0)).jpg", "Thumbnail", length: nil, original: "GasolineAge.m4v")
    }

    @Test
    func choosesTheFrameNearestTheStart() {
        let files = ArchiveItem.gasolineAge + frames
        let frame = { StillFrameSelector.frame(of: ArchiveItem.gasolineAge[1], near: $0, in: files)?.name }
        #expect(frame(0) == "GasolineAge.thumbs/GasolineAge_000001.jpg")
        #expect(frame(140) == "GasolineAge.thumbs/GasolineAge_000150.jpg")
        #expect(frame(5000) == "GasolineAge.thumbs/GasolineAge_000210.jpg")
    }

    @Test
    func neverShowsAnotherVideo() {
        #expect(StillFrameSelector.frame(of: ArchiveItem.bangers[0], near: 90, in: ArchiveItem.gasolineAge + ArchiveItem.bangers + frames) == nil)
    }
}

struct FavoriteFileTests {
    @Test
    func missingFile_isReplacedOnlyWhenThereIsNoDoubt() {
        let one = ArchiveItem.gasolineAge, several = ArchiveItem.gasolineAge + ArchiveItem.bangers
        #expect(VideoResolver.file(ofFavorite: "GasolineAge.mp4", in: several)?.name == "GasolineAge.mp4")
        #expect(VideoResolver.file(ofFavorite: "renamed.mp4", in: one) == PlayableFileSelector.selectFiles(from: one).first)
        #expect(VideoResolver.file(ofFavorite: "renamed.mp4", in: several) == nil)
        #expect(VideoResolver.file(ofFavorite: "renamed.mp4", in: []) == nil)
    }
}

struct VideoResolverTests {
    private let identifier = ArchiveIdentifier(identifier: "GasolineAge", collection: "avgeeks")
    private let metadata = ArchiveMetadata(files: ArchiveItem.gasolineAge, metadata: nil,
                                           server: "dn800302.us.archive.org", dir: "/0/items/GasolineAge")

    @Test
    func sources_goFromDirectToPermanentToOtherCopies() throws {
        let resolved = try VideoResolver.resolved(identifier: identifier, metadata: metadata, file: ArchiveItem.gasolineAge[1],
                                                  totalFiles: 1, startPosition: 0, servers: ServerRecord())
        #expect(resolved.sources.map(\.directURL?.absoluteString) == [
            "https://dn800302.us.archive.org/0/items/GasolineAge/GasolineAge.mp4",
            "https://archive.org/download/GasolineAge/GasolineAge.mp4",
            "https://dn800302.us.archive.org/0/items/GasolineAge/GasolineAge.m4v",
            "https://archive.org/download/GasolineAge/GasolineAge.m4v",
        ])
        #expect(resolved.video.asset.url == resolved.sources.first?.directURL)
        #expect(resolved.stillFrames.map(\.absoluteString) == ["https://archive.org/services/img/GasolineAge"])
    }

    @Test
    func sources_includeTheServerWithACopy_beforeThePermanentAddress_theFasterOneFirst() throws {
        var mirrored = metadata
        mirrored.alternates = .init(workable: [.init(server: "dn7.ca.archive.org", dir: "/5/items/GasolineAge")])
        let own = "dn800302.us.archive.org", copy = "dn7.ca.archive.org"
        for order in [[own, copy], [copy, own]] {
            let servers = ServerRecord()
            for (index, host) in order.enumerated() {
                let url = try #require(URL(string: "https://\(host)/a.mp4"))
                for _ in 0..<3 { servers.note(url, seconds: Double(1 + index), duration: 60) }
            }
            let resolved = try VideoResolver.resolved(identifier: identifier, metadata: mirrored, file: ArchiveItem.gasolineAge[1],
                                                      totalFiles: 1, startPosition: 0, servers: servers)
            #expect(resolved.sources.map(\.directURL?.host) == order + ["archive.org"] + order + ["archive.org"])
            #expect(resolved.sources.allSatisfy { $0.downloadURL.host == "archive.org" })
        }
    }

    @Test
    func storedAddress_neverNamesAServer() throws {
        let resolved = try VideoResolver.resolved(identifier: identifier, metadata: metadata, file: ArchiveItem.gasolineAge[1],
                                                  totalFiles: 1, startPosition: 0, servers: ServerRecord())
        for source in resolved.sources {
            #expect(resolved.video.playing(from: source).videoURL.host == "archive.org")
            #expect(resolved.video.playing(from: source).videoURL.path.hasPrefix("/download/GasolineAge/"))
        }
    }

    @Test
    func missingServer_playsThePermanentAddress() throws {
        let plain = ArchiveMetadata(files: ArchiveItem.gasolineAge, metadata: nil)
        let resolved = try VideoResolver.resolved(identifier: identifier, metadata: plain, file: ArchiveItem.gasolineAge[1],
                                                  totalFiles: 1, startPosition: 0, servers: ServerRecord())
        #expect(resolved.sources.allSatisfy { $0.directURL == $0.downloadURL })
        #expect(resolved.sources.count == 2)
    }
}
