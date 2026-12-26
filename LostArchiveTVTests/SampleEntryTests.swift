//
//  SampleEntryTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

/// How the descriptions of pictures and sound are changed on their way into fragments, and the silence that can stand for sound.
struct SampleEntryTests {
    private static func entry(_ name: String, _ kind: MP4Track.Kind) async throws -> SampleEntry {
        let data = try Data(contentsOf: try MP4Suites.MP4IndexTests.clip(name)), index = try await MP4Suites.MP4IndexTests.open(data)
        return try SampleEntry(try #require(index.tracks.first { $0.kind == kind }).descriptions, kind: kind)
    }

    @Test(arguments: [
        ("h264-avc3.mp4", MP4Track.Kind.picture, "avc1", "avcC"), ("hevc-hev1.mp4", .picture, "hvc1", "hvcC"),
        ("carried-hevc.mp4", .picture, "hvc1", "hvcC"), ("carried-aac.mov", .sound, "mp4a.40.2", "esds"), ("carried-aac.mp4", .sound, "mp4a.40.2", "esds"),
        ("carried-mpeg4.mp4", .picture, "mp4v.20.0", "esds"), ("mpeg4-asp.mp4", .picture, "mp4v.20.15", "esds"), ("carried-mjpeg.mp4", .picture, "mp4v.6c", "esds"),
        ("carried-ac3.mp4", .sound, "ac-3", "dac3"),
    ])
    func description_hasItsNameAndWhatTheDecoderNeeds(clip: String, kind: MP4Track.Kind, format: String, config: String) async throws {
        let entry = try await Self.entry(clip, kind)
        #expect(entry.format == format)
        #expect(String(decoding: entry.box[4..<8], as: UTF8.self) == format.prefix(4))
        #expect(try MP4Bytes(entry.box).u32(0) == entry.box.count)
        #expect(entry.box.range(of: Data(config.utf8)) != nil)
        // AVPlayer does not look into the box in which QuickTime hides it
        #expect(entry.box.range(of: Data("wave".utf8)) == nil)
    }

    @Test func mp3InMP4_getsItsOwnName_butNotMP2() async throws {
        let entry = try await Self.entry("carried-mp3.mp4", .sound), older = try await Self.entry("carried-mp2.mp4", .sound)
        #expect(entry.format == ".mp3" && entry.isIncomplete)
        #expect(try entry.completed(from: Data([0xFF, 0xFB, 0x50, 0xC4])).isIncomplete == false)
        #expect(throws: MP4Error.self) { try older.completed(from: Data([0xFF, 0xFD, 0x14, 0xC4])) }
        #expect(throws: MP4Error.self) { try entry.completed(from: Data([0, 0, 0, 0])) }
    }

    /// A film marked `avc3` can have its parameter sets in front of the pictures only. The header needs them.
    @Test(arguments: ["h264-avc3.mp4", "hevc-hev1.mp4"]) func missingParameterSets_comeFromTheFirstPicture(name: String) async throws {
        // Arrange: the same description, with the sets taken out and put in front of a picture
        let whole = try await Self.entry(name, .picture), isAVC = whole.format == "avc1"
        let type = isAVC ? "avcC" : "hvcC", place = try #require(whole.box.range(of: Data(type.utf8))), length = try MP4Bytes(whole.box).u32(place.lowerBound - 4)
        let config = MP4Bytes(whole.box.subdata(in: place.upperBound..<place.lowerBound - 4 + length))
        let units = try isAVC ? Self.avcSets(config) : Self.hevcSets(config)
        try #require(units.count >= (isAVC ? 2 : 3))
        let empty = isAVC ? try config.part(0..<5) + Data([0xE0, 0]) : try config.part(0..<22) + Data([0])
        let header = try MP4Bytes(whole.box).part(8..<86)
        let bare = MP4Build.box(isAVC ? "avc3" : "hev1", header, MP4Build.box(type, empty))
        let stsd = MP4Build.full("stsd", MP4Build.number(1, 4), bare)
        let picture = units.reduce(Data()) { $0 + MP4Build.number($1.count, 4) + $1 } + MP4Build.number(5000, 4) + Data(count: 5000)

        // Act
        let entry = try SampleEntry(stsd, kind: .picture)
        #expect(entry.isIncomplete)
        let completed = try entry.completed(from: picture)

        // Assert: Apple reads the same size out of it, which only the sets know
        #expect(!completed.isIncomplete)
        #expect(completed.format == whole.format)
        for unit in units { #expect(completed.box.range(of: unit) != nil) }
        let again = try SampleEntry(MP4Build.full("stsd", MP4Build.number(1, 4), completed.box), kind: .picture)
        #expect(!again.isIncomplete)
        #expect(throws: MP4Error.self) { try entry.completed(from: MP4Build.number(5000, 4) + Data(count: 5000)) }
    }

    private static func avcSets(_ config: MP4Bytes) throws -> [Data] {
        var place = 6, sets: [Data] = []
        for round in 0..<2 {
            let count = round == 0 ? try config.u8(5) & 31 : try config.u8(place)
            if round == 1 { place += 1 }
            for _ in 0..<count {
                let length = try config.u16(place)
                sets.append(try config.part(place + 2..<place + 2 + length))
                place += 2 + length
            }
        }
        return sets
    }

    private static func hevcSets(_ config: MP4Bytes) throws -> [Data] {
        var place = 23, sets: [Data] = []
        for _ in 0..<(try config.u8(22)) {
            let type = try config.u8(place) & 63, count = try config.u16(place + 1)
            place += 3
            for _ in 0..<count {
                let length = try config.u16(place)
                if (32...34).contains(type) { sets.append(try config.part(place + 2..<place + 2 + length)) }
                place += 2 + length
            }
        }
        return sets
    }

    @Test func severalDescriptions_onlyWhenTheyAreTheSame() async throws {
        let one = try await Self.entry("carried-aac.mp4", .sound).box
        var other = one
        other[one.count - 1] ^= 1
        #expect(try SampleEntry(MP4Build.full("stsd", MP4Build.number(2, 4), one, one), kind: .sound).format == "mp4a.40.2")
        #expect(throws: MP4Error.unsupported("a track with several descriptions")) {
            try SampleEntry(MP4Build.full("stsd", MP4Build.number(2, 4), one, other), kind: .sound)
        }
    }

    // MARK: - Silence

    /// Apple's decoder makes silence of it, also right after a loud tone.
    @Test(arguments: ["carried-aac.mp4", "carried-aac-surround.mp4", "carried-mp3.mp4", "carried-mp3-half.mp4", "carried-little.mov", "carried-big.mov",
                      "carried-ulaw.mov", "carried-alaw.mov"])
    func silence_isSilent(name: String) async throws {
        let data = try Data(contentsOf: try MP4Suites.MP4IndexTests.clip(name)), index = try await MP4Suites.MP4IndexTests.open(data)
        let track = try #require(index.tracks.first { $0.kind == .sound }), entry = try SampleEntry(track.descriptions, kind: .sound)
        let reader = try await index.reader(for: track), end = reader.times.firstSample(from: track.timescale * 11 / 10)
        // Until the middle of the first tone, then as much silence
        let loud = try await reader.samples(0..<end).map { data.subdata(in: Int($0.place)..<Int($0.place) + $0.size) }
        let quiet = try loud.map { try #require(entry.silence(like: $0)) }

        let (values, rate) = try Self.decoded(loud + quiet, entry)
        try #require(abs(Double(values.count) / rate - 2.2) < 0.2, "\(values.count) at \(rate)")
        #expect(values.prefix(values.count / 2).map(abs).max() ?? 0 > 0.2)
        #expect(values.suffix(values.count / 3).map(abs).max() ?? 1 < 0.001)
    }

    /// Before iOS 27 nobody can listen to a film in fragments. At least there is a decoder for these kinds, and it takes the description.
    @Test(arguments: ["carried-aac.mov", "carried-ac3.mp4", "carried-eac3.mp4", "carried-mp3.mov", "carried-opus.mp4"])
    func descriptionAndPackets_areUnderstood(name: String) async throws {
        let data = try Data(contentsOf: try MP4Suites.MP4IndexTests.clip(name)), index = try await MP4Suites.MP4IndexTests.open(data)
        let track = try #require(index.tracks.first { $0.kind == .sound }), entry = try SampleEntry(track.descriptions, kind: .sound)
        let packets = try await index.reader(for: track).samples(0..<Int.max).map { data.subdata(in: Int($0.place)..<Int($0.place) + $0.size) }
        let (values, rate) = try Self.decoded(packets, entry)
        #expect(abs(Double(values.count) / rate - 4) < 0.3, "\(values.count) at \(rate)")
        #expect(values.map(abs).max() ?? 0 > 0.2)
    }

    /// Every arrangement of channels.
    @Test(arguments: [(1, 1), (2, 2), (3, 3), (5, 5), (6, 6), (7, 8)]) func silentAAC_canBeDecoded(arrangement: Int, channels: Int) throws {
        let config = Data([0x12, UInt8(arrangement << 3)])
        let decoder = MP4Build.box("    ", Data([0x40, 0x15]) + Data(count: 11), Data([5, 2]) + config).dropFirst(8)
        let esds = MP4Build.full("esds", Data([3, UInt8(decoder.count + 8), 0, 1, 0, 4, UInt8(decoder.count)]) + decoder + Data([6, 1, 2]))
        let box = MP4Build.box("mp4a", Data(count: 6), MP4Build.number(1, 2), Data(count: 8), MP4Build.number(channels, 2), MP4Build.number(16, 2), Data(count: 4),
                               MP4Build.number(44_100 << 16, 4), esds)
        let entry = try SampleEntry(MP4Build.full("stsd", MP4Build.number(1, 4), box), kind: .sound)
        let silence = try #require(entry.silence(like: Data()))
        let (values, _) = try Self.decoded([Data](repeating: silence, count: 8), entry)
        #expect(values.count >= 5 * 1024)
        #expect(values.allSatisfy { $0 == 0 })
    }

    /// Zeros have no right checksum, so the frame may not promise one.
    @Test func silentMP3_hasNoChecksum() async throws {
        let entry = try await Self.entry("carried-mp3.mp4", .sound)
        #expect(entry.silence(like: Data([0xFF, 0xFA, 0x50, 0xC4]) + Data(repeating: 7, count: 100)) == Data([0xFF, 0xFB, 0x50, 0xC4]) + Data(count: 100))
    }

    @Test func silenceOfOtherKinds_isNotKnown() async throws {
        for name in ["carried-ac3.mp4", "carried-eac3.mp4", "carried-alac.mp4", "carried-opus.mp4", "carried-ima.mov"] {
            #expect(try await Self.entry(name, .sound).silence(like: Data(count: 500)) == nil)
        }
    }

    /// The first channel of what Apple's decoder makes of packets, and its rate.
    private static func decoded(_ packets: [Data], _ entry: SampleEntry) throws -> ([Float], Double) {
        var format: CMAudioFormatDescription?
        let status = try entry.box.withUnsafeBytes { raw in
            let base = try #require(raw.bindMemory(to: UInt8.self).baseAddress)
            return CMAudioFormatDescriptionCreateFromBigEndianSoundDescriptionData(
                allocator: nil, bigEndianSoundDescriptionData: base, size: entry.box.count,
                flavor: entry.format.hasPrefix("mp4a") || ["ac-3", "ec-3", "alac", "Opus"].contains(entry.format) ? .isoFamily : .quickTimeMovie, formatDescriptionOut: &format)
        }
        try #require(status == noErr)
        let input = AVAudioFormat(cmAudioFormatDescription: try #require(format)), isPlain = input.streamDescription.pointee.mBytesPerPacket > 0
        // In its own arrangement of channels. Mixing is not the point here
        let output = try input.channelLayout.map { AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.sampleRate, interleaved: false, channelLayout: $0) }
            ?? #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.sampleRate, channels: input.channelCount, interleaved: false))
        let converter = try #require(AVAudioConverter(from: input, to: output))
        let decoded = try #require(AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 400_000))
        // PCM is one long row of tiny packets
        let parts = isPlain ? [packets.reduce(into: Data()) { $0 += $1 }] : packets
        var sent = 0, failure: NSError?
        let result = converter.convert(to: decoded, error: &failure) { _, status in
            guard sent < parts.count else { status.pointee = .endOfStream; return nil }
            let part = parts[sent], count = isPlain ? packets.count : 1
            sent += 1
            let buffer: AVAudioBuffer
            if isPlain, let pcm = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(count)), let data = pcm.mutableAudioBufferList.pointee.mBuffers.mData {
                pcm.frameLength = AVAudioFrameCount(count)
                part.copyBytes(to: data.assumingMemoryBound(to: UInt8.self), count: part.count)
                buffer = pcm
            } else {
                let packed = AVAudioCompressedBuffer(format: input, packetCapacity: AVAudioPacketCount(count), maximumPacketSize: isPlain ? part.count / count : part.count)
                part.copyBytes(to: packed.data.assumingMemoryBound(to: UInt8.self), count: part.count)
                packed.byteLength = UInt32(part.count)
                packed.packetCount = AVAudioPacketCount(count)
                packed.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(part.count))
                buffer = packed
            }
            status.pointee = .haveData
            return buffer
        }
        try #require(failure == nil && result != .error, "\(String(describing: failure))")
        return (Array(UnsafeBufferPointer(start: decoded.floatChannelData?[0], count: Int(decoded.frameLength))), input.sampleRate)
    }
}
