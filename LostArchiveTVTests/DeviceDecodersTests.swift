//
//  DeviceDecodersTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
import VideoToolbox
@testable import LATV

/// With the real decoders of the machine that runs the tests.
struct DeviceDecodersTests {
    private static func test(_ name: String, with decoders: DeviceDecoders) async throws -> (DeviceDecoders.Answer, MediaKind.Picture) {
        let data = try MediaProbeTests.clip(name), kind = try await MediaProbeTests.examine(data)
        return (await decoders.test(kind, in: CountingReader(data)), try #require(kind.picture))
    }

    @Test(arguments: ["ordinary.mp4", "hevc-hev1.mp4", "h264-avc3.mp4", "h264-interlaced.mp4", "index-at-end.mp4"])
    func aPictureThatWasDecoded_isRemembered(name: String) async throws {
        let decoders = DeviceDecoders(), (answer, picture) = try await Self.test(name, with: decoders)
        #expect(answer == .decodes)
        #expect(decoders.knows(picture))
        // A larger one can still be too much
        var larger = picture
        larger.width = 3840
        #expect(!decoders.knows(larger))
        var deeper = picture
        deeper.bitDepth = 12
        #expect(!decoders.knows(deeper))
    }

    @Test func aKindWithoutADecoder_isSaidSo_andNotRemembered() async throws {
        let decoders = DeviceDecoders(), (answer, picture) = try await Self.test("mov-cinepak.mov", with: decoders)
        #expect(answer == .hasNoDecoder)
        #expect(!decoders.knows(picture))
    }

    /// The picture is to blame, not the device.
    @Test func aDamagedPicture_saysNothingAboutTheKind() async throws {
        var data = try MediaProbeTests.clip("ordinary.mp4")
        let kind = try await MediaProbeTests.examine(data), decoders = DeviceDecoders(), index = try #require(kind.index)
        data.replaceSubrange(Int(index.upperBound) + 8..<data.count, with: Data(repeating: 0xFF, count: data.count - Int(index.upperBound) - 8))
        #expect(await decoders.test(kind, in: CountingReader(data)) == .unknown)
        #expect(!decoders.knows(try #require(kind.picture)))
    }

    @Test func aFileThatCannotBeRead_isUnknown() async throws {
        #expect(try await Self.test("av1-fragments.mp4", with: DeviceDecoders()).0 == .unknown)
    }

    @Test func onlyAMissingDecoder_isANo() {
        let ordinary = MediaKind.Picture("avc1"), unusual = MediaKind.Picture("av01")
        func answer(_ status: OSStatus, _ picture: MediaKind.Picture) -> DeviceDecoders.Answer {
            DeviceDecoders.answer(to: FirstPicture.Failure.notDecoded(status), for: picture)
        }
        #expect(answer(kVTCouldNotFindVideoDecoderErr, ordinary) == .hasNoDecoder)
        for status in [kVTVideoDecoderMalfunctionErr, kVTVideoDecoderNotAvailableNowErr, kVTAllocationFailedErr] { #expect(answer(status, unusual) == .unknown) }
        for status in [kVTVideoDecoderBadDataErr, DeviceDecoders.badData] {
            #expect(answer(status, unusual) == .hasNoDecoder)
            #expect(answer(status, ordinary) == .unknown)
        }
        #expect(DeviceDecoders.answer(to: CancellationError(), for: unusual) == .unknown)
    }
}

extension QueueSuites {
    /// The answers are only worth something if AVPlayer agrees. It says nothing by itself: its clock runs over a black picture.
    @MainActor struct DecoderAnswerTests {
        @Test(arguments: ["ordinary.mp4", "h264-interlaced.mp4", "h264-444.mp4", "h264-10bit.mp4", "h264-lossless.mp4", "prores.mov"])
        func theAnswer_isWhatAVPlayerShows(name: String) async throws {
            let data = try MediaProbeTests.clip(name), kind = try await MediaProbeTests.examine(data), decoders = DeviceDecoders()
            let answer = await decoders.test(kind, in: CountingReader(data))
            let parts = name.split(separator: ".").map(String.init)
            let watched = try WatchedPlayer(AVURLAsset(url: try QueueTestClips.file(parts[0], type: parts[1])), isHeard: false)
            defer { watched.end() }
            watched.player.play()
            await eventually("moves", within: 20) { watched.time > 1.5 || watched.pictures > 0 || watched.isDead }

            #expect(answer == (watched.pictures > 0 ? .decodes : .hasNoDecoder), "\(watched.pictures) pictures")
            #expect(decoders.knows(try #require(kind.picture)) == (answer == .decodes))
        }
    }
}
