//
//  DeviceDecodersTests.swift
//  LostArchiveTVTests
//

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
        #expect(DeviceDecoders.answer(to: FirstPicture.Failure.noDecoder(kVTCouldNotFindVideoDecoderErr)) == .hasNoDecoder)
        for status in [kVTVideoDecoderBadDataErr, kVTVideoDecoderMalfunctionErr, kVTVideoDecoderNotAvailableNowErr, kVTAllocationFailedErr] {
            #expect(DeviceDecoders.answer(to: FirstPicture.Failure.notDecoded(status)) == .unknown)
        }
        #expect(DeviceDecoders.answer(to: CancellationError()) == .unknown)
    }

    /// What a decoder says here is only good for this machine. It must be an answer, and the same as before.
    @Test(arguments: ["h264-444.mp4", "h264-10bit.mp4", "h264-lossless.mp4", "prores.mov"])
    func unusualKinds_getAnAnswer(name: String) async throws {
        let decoders = DeviceDecoders(), (answer, picture) = try await Self.test(name, with: decoders)
        print("DECODERS \(name) \(answer)")
        #expect(answer != .unknown)
        #expect(decoders.knows(picture) == (answer == .decodes))
    }
}
