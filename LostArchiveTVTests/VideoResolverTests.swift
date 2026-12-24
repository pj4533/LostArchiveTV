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

struct VideoResolverTests {
    private let identifier = ArchiveIdentifier(identifier: "GasolineAge", collection: "avgeeks")
    private let metadata = ArchiveMetadata(files: ArchiveItem.gasolineAge, metadata: nil,
                                           server: "dn800302.us.archive.org", dir: "/0/items/GasolineAge")

    @Test
    func sources_goFromDirectToPermanentToOtherCopies() throws {
        let resolved = try VideoResolver.resolved(identifier: identifier, metadata: metadata, file: ArchiveItem.gasolineAge[1],
                                                  totalFiles: 1, startPosition: 0)
        #expect(resolved.sources.map(\.playURL.absoluteString) == [
            "https://dn800302.us.archive.org/0/items/GasolineAge/GasolineAge.mp4",
            "https://archive.org/download/GasolineAge/GasolineAge.mp4",
            "https://dn800302.us.archive.org/0/items/GasolineAge/GasolineAge.m4v",
            "https://archive.org/download/GasolineAge/GasolineAge.m4v",
        ])
        #expect(resolved.video.asset.url == resolved.sources.first?.playURL)
        #expect(resolved.stillFrames.map(\.absoluteString) == ["https://archive.org/services/img/GasolineAge"])
    }

    @Test
    func storedAddress_neverNamesAServer() throws {
        let resolved = try VideoResolver.resolved(identifier: identifier, metadata: metadata, file: ArchiveItem.gasolineAge[1],
                                                  totalFiles: 1, startPosition: 0)
        for source in resolved.sources {
            #expect(resolved.video.playing(from: source).videoURL.host == "archive.org")
            #expect(resolved.video.playing(from: source).videoURL.path.hasPrefix("/download/GasolineAge/"))
        }
    }

    @Test
    func missingServer_playsThePermanentAddress() throws {
        let plain = ArchiveMetadata(files: ArchiveItem.gasolineAge, metadata: nil)
        let resolved = try VideoResolver.resolved(identifier: identifier, metadata: plain, file: ArchiveItem.gasolineAge[1],
                                                  totalFiles: 1, startPosition: 0)
        #expect(resolved.sources.allSatisfy { $0.playURL == $0.downloadURL })
        #expect(resolved.sources.count == 2)
    }
}
