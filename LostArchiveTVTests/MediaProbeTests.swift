//
//  MediaProbeTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

/// What a file is, from its first bytes. The table holds every clip, so a new one fails until somebody says what it is.
@Suite(.timeLimit(.minutes(2)))
struct MediaProbeTests {
    struct Expected: Sendable {
        var container: MediaKind.Container
        /// Codec, and the mark in the file where it is another.
        var picture: String?
        var sound: [String] = []
        var findings: Set<Finding> = []
        var isInterlaced: Bool?
        var needsTest = false
        /// Further places that have to be looked at besides the first 64 kB.
        var places = 0
    }

    static let table: [String: Expected] = [
        "av1-fragments.mp4": .init(container: .mp4, picture: "av01", sound: ["mp4a.40.2"], findings: [.fragmented], needsTest: true),
        "avi-msmpeg4.avi": .init(container: .avi, picture: "msmpeg4/MP43", sound: [".mp3"]),
        "avi-xvid.avi": .init(container: .avi, picture: "mp4v.20/xvid", sound: [".mp3"]),
        "carried-aac-surround.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "carried-aac.mov": .init(container: .quickTime, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "carried-aac.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "carried-ac3.mp4": .init(container: .mp4, picture: "avc1", sound: ["ac-3"], isInterlaced: false),
        "carried-alac.mp4": .init(container: .mp4, picture: "avc1", sound: ["alac"], isInterlaced: false),
        "carried-alaw.mov": .init(container: .quickTime, picture: "avc1", sound: ["alaw"], isInterlaced: false),
        "carried-big.mov": .init(container: .quickTime, picture: "avc1", sound: ["twos"], isInterlaced: false),
        "carried-eac3.mp4": .init(container: .mp4, picture: "avc1", sound: ["ec-3"], isInterlaced: false),
        "carried-flac.mp4": .init(container: .mp4, picture: "avc1", sound: ["fLaC"], isInterlaced: false),
        "carried-he-aac-v2.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "carried-he-aac.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "carried-hevc.mp4": .init(container: .mp4, picture: "hvc1", sound: ["mp4a.40.2"]),
        "carried-ima.mov": .init(container: .quickTime, picture: "avc1", sound: ["ima4"], isInterlaced: false),
        "carried-little.mov": .init(container: .quickTime, picture: "avc1", sound: ["sowt"], isInterlaced: false),
        "carried-long-sound.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "carried-mjpeg.mov": .init(container: .quickTime, picture: "jpeg", sound: ["mp4a.40.2"]),
        "carried-mjpeg.mp4": .init(container: .mp4, picture: "mp4v.6c/mp4v", sound: ["mp4a.40.2"]),
        "carried-mp2.mp4": .init(container: .mp4, picture: "avc1", sound: [".mp3"], isInterlaced: false),
        "carried-mp3-half.mp4": .init(container: .mp4, picture: "avc1", sound: [".mp3"], isInterlaced: false),
        "carried-mp3.mov": .init(container: .quickTime, picture: "avc1", sound: [".mp3"], isInterlaced: false),
        "carried-mp3.mp4": .init(container: .mp4, picture: "avc1", sound: [".mp3"], isInterlaced: false),
        "carried-mpeg4.mp4": .init(container: .mp4, picture: "mp4v.20.0/mp4v", sound: ["mp4a.40.2"]),
        "carried-no-edit.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "carried-none.mp4": .init(container: .mp4, picture: "avc1", isInterlaced: false),
        "carried-opus.mp4": .init(container: .mp4, picture: "avc1", sound: ["Opus"], isInterlaced: false),
        "carried-short-ac3.mp4": .init(container: .mp4, picture: "avc1", sound: ["ac-3"], isInterlaced: false),
        "carried-short-sound.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "carried-ulaw.mov": .init(container: .quickTime, picture: "avc1", sound: ["ulaw"], isInterlaced: false),
        "cut-off.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], findings: [.brokenOff], isInterlaced: false),
        "dvd-image.iso": .init(container: .discImage),
        "end-only.mov": .init(container: .quickTime, picture: "avc1", sound: ["mp4a.40.2"], findings: [.endOnly], isInterlaced: false),
        "flash-and-beep.mkv": .init(container: .matroska, picture: "avc1/V_MPEG4/ISO/AVC", sound: ["mp4a.40.2"], isInterlaced: false),
        "flash-and-beep.wmv": .init(container: .windowsMedia, picture: "wmv2/WMV2", sound: ["wma"]),
        "flv-h263.flv": .init(container: .flash, picture: "flv1", sound: [".mp3"]),
        "flv-h264.flv": .init(container: .flash, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "flv-vp6.flv": .init(container: .flash, picture: "vp6", sound: [".mp3"]),
        "h264-10bit.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false, needsTest: true),
        "h264-444.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false, needsTest: true),
        "h264-avc3.mp4": .init(container: .mp4, picture: "avc1/avc3", sound: ["mp4a.40.2"], isInterlaced: false),
        "h264-interlaced.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: true),
        "h264-lossless.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false, needsTest: true),
        "he-aac-holes.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "hevc-hev1-opus.mp4": .init(container: .mp4, picture: "hvc1/hev1", sound: ["Opus"]),
        "hevc-hev1.mp4": .init(container: .mp4, picture: "hvc1/hev1", sound: ["mp4a.40.2"]),
        "index-at-end.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false, places: 1),
        "large-index.mp4": .init(container: .mp4, picture: "avc1", isInterlaced: false),
        "late-start.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "mkv-he-aac.mkv": .init(container: .matroska, picture: "avc1/V_MPEG4/ISO/AVC", sound: ["mp4a.40.2"], isInterlaced: false),
        "ts-he-aac.m2ts": .init(container: .transport, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "mkv-late-ac3.mkv": .init(container: .matroska, picture: "avc1/V_MPEG4/ISO/AVC", sound: ["ac-3"], isInterlaced: false),
        "mkv-late-ac3-mpeg4.mkv": .init(container: .matroska, picture: "mp4v.20/V_MPEG4/ISO/ASP", sound: ["ac-3"]),
        "mkv-late-eac3.mkv": .init(container: .matroska, picture: "avc1/V_MPEG4/ISO/AVC", sound: ["ec-3"], isInterlaced: false),
        "mkv-h264.mkv": .init(container: .matroska, picture: "avc1/V_MPEG4/ISO/AVC", sound: ["mp4a.40.2"], isInterlaced: false),
        "mov-cinepak.mov": .init(container: .quickTime, picture: "cvid", sound: ["ima4"]),
        "mov-h264.mov": .init(container: .quickTime, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "mov-mjpeg-ulaw.mov": .init(container: .quickTime, picture: "jpeg", sound: ["ulaw"]),
        "mov-svq1.mov": .init(container: .quickTime, picture: "SVQ1", sound: ["ulaw"]),
        "mov-tiff.mov": .init(container: .quickTime, picture: "tiff", sound: ["sowt"]),
        "mp3-in-mp4.mp4": .init(container: .mp4, picture: "avc1", sound: [".mp3"], isInterlaced: false),
        "mpeg1-ps.mpg": .init(container: .mpegProgram, picture: "mp4v.6a", sound: ["mp2"]),
        "mpeg2-ps.mpg": .init(container: .mpegProgram, picture: "mp4v.61", sound: ["mp2"], isInterlaced: true),
        "mpeg4-asp.mp4": .init(container: .mp4, picture: "mp4v.20.15/mp4v", sound: ["mp4a.40.2"]),
        "mpeg4-turned.mp4": .init(container: .mp4, picture: "mp4v.20.0/mp4v", sound: ["mp4a.40.2"]),
        "mpeg4-part2.mp4": .init(container: .mp4, picture: "mp4v.20.0/mp4v", sound: ["mp4a.40.2"]),
        "no-index.mp4": .init(container: .mp4, findings: [.noIndex]),
        "one-keyframe.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "ordinary.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "prores.mov": .init(container: .quickTime, picture: "apcs", sound: ["sowt"], needsTest: true),
        "rm-rv10.rm": .init(container: .realMedia, picture: "rv10", sound: ["14_4"]),
        "slow-pictures.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "sound-apart.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "start-overwritten.mov": .init(container: .quickTime, picture: "avc1", sound: ["mp4a.40.2"], findings: [.startOverwritten], isInterlaced: false),
        "theora-ogv.ogv": .init(container: .ogg, picture: "theora", sound: ["vorbis"]),
        "ts-as-mp4.mp4": .init(container: .transport, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "ts-late-aac.m2ts": .init(container: .transport, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "ts-late-ac3.m2ts": .init(container: .transport, picture: "avc1", sound: ["ac-3"], isInterlaced: false),
        "ts-late-ac3-mpeg2.m2ts": .init(container: .transport, picture: "mp4v.61", sound: ["ac-3"], isInterlaced: false),
        "ts-late-mp2.m2ts": .init(container: .transport, picture: "avc1", findings: [.timedPackets], isInterlaced: false),
        "ts-no-sound.m2ts": .init(container: .transport, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "ts-hevc-latm.m2ts": .init(container: .transport, picture: "hvc1", sound: ["mp4a.latm"]),
        "ts-keyframes-10s.mp4": .init(container: .transport, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "uneven-keyframes.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
        "unknown-sound.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.dd"], isInterlaced: false),
        "vp8-webm.webm": .init(container: .matroska, picture: "vp08/V_VP8", sound: ["vorbis"]),
        "vp9-webm.webm": .init(container: .matroska, picture: "vp09/V_VP9", sound: ["Opus"]),
        "wmv1.wmv": .init(container: .windowsMedia, picture: "wmv1/WMV1", sound: ["wma"]),
        "wmv2.wmv": .init(container: .windowsMedia, picture: "wmv2/WMV2", sound: ["wma"]),
        "wrong-length.mp4": .init(container: .mp4, picture: "avc1", sound: ["mp4a.40.2"], isInterlaced: false),
    ]

    static func clip(_ name: String) throws -> Data {
        let parts = name.split(separator: ".").map(String.init)
        return try Data(contentsOf: QueueTestClips.file(parts[0], type: parts[1]))
    }

    /// The name says nothing, so that only the bytes can.
    static func examine(_ data: Data, name: String = "film", from reader: CountingReader? = nil) async throws -> MediaKind {
        let data = Data(data), file = ArchiveFile(name: name, format: nil, size: "\(data.count)", length: nil)
        return try await MediaProbe.examine(reader ?? CountingReader(data), size: Int64(data.count), guess: MediaKind(guessing: file))
    }

    // MARK: - Every clip

    @Test func theTable_holdsEveryClip() throws {
        let bundle = Bundle(for: TestVideoServer.self), kinds = Set(Self.table.keys.compactMap { $0.split(separator: ".").last.map(String.init) })
        let clips = kinds.flatMap { bundle.urls(forResourcesWithExtension: $0, subdirectory: nil) ?? [] }.map(\.lastPathComponent)
        #expect(Set(clips) == Set(Self.table.keys))
    }

    @Test(arguments: table.keys.sorted())
    func everyClip_isToldApartByItsFirstBytes(name: String) async throws {
        // Arrange
        let expected = try #require(Self.table[name]), data = try Self.clip(name), reader = CountingReader(data)

        // Act: the end-only clips say nothing about QuickTime any more, except in their name
        let kind = try await Self.examine(data, name: expected.findings.isDisjoint(with: [.endOnly, .startOverwritten]) ? "film" : name, from: reader)

        // Assert
        #expect(kind.level == .firstBytes)
        #expect(kind.container == expected.container)
        #expect(kind.picture.map { $0.tag == $0.format ? $0.format : "\($0.format)/\($0.tag)" } == expected.picture)
        #expect(kind.sound == expected.sound)
        #expect(kind.findings == expected.findings)
        #expect(kind.picture?.isInterlaced == expected.isInterlaced)
        #expect(kind.picture?.needsTest ?? false == expected.needsTest)
        #expect(kind.fileBytes == Int64(data.count))
        let isBoxed = [.mp4, .quickTime].contains(kind.container) && !kind.findings.contains(.noIndex)
        #expect((kind.index != nil) == isBoxed)
        // What was read before is here already, so each of the others is a request
        var read: [Range<Int64>] = []
        for next in await reader.reads where !read.contains(where: { $0.lowerBound <= next.lowerBound && $0.upperBound >= next.upperBound }) { read.append(next) }
        #expect(read.first == 0..<min(MediaProbe.headBytes, Int64(data.count)))
        #expect(read.count == 1 + expected.places)
    }

    @Test func whatACodecSaysOfItself_isRead() async throws {
        func picture(_ name: String) async throws -> MediaKind.Picture { try #require(try await Self.examine(try Self.clip(name)).picture) }
        let deep = try await picture("h264-10bit.mp4"), full = try await picture("h264-444.mp4"), lossless = try await picture("h264-lossless.mp4")
        #expect(deep.profile == 110 && deep.chroma == 1 && deep.bitDepth == 10)
        #expect(full.profile == 244 && full.chroma == 3 && full.bitDepth == 8)
        #expect(full.isLossless == false)
        #expect(lossless.profile == 244 && lossless.chroma == 1 && lossless.bitDepth == 8)
        #expect(lossless.isLossless == true)
        for name in ["ordinary.mp4", "ts-as-mp4.mp4", "mpeg2-ps.mpg", "vp9-webm.webm", "avi-xvid.avi", "wmv2.wmv", "rm-rv10.rm", "theora-ogv.ogv"] {
            let size = try await picture(name)
            #expect(size.width == 128 && size.height == 96, "\(name)")
        }
    }

    /// After two zeros, a 3 can stand that means nothing.
    @Test func paddingInAParameterSet_isLeftOut() throws {
        let clip = try Self.clip("h264-interlaced.mp4"), start = try #require(clip.range(of: Data([0x67, 0x64, 0]))).lowerBound
        let rest = clip.subdata(in: start + 4..<start + 40)
        var picture = MediaKind.Picture("avc1")
        picture.readAVCSet(Data([0x67, 0x64, 0, 0, 3]) + rest)
        #expect(picture.width == 128 && picture.height == 96)
        #expect(picture.isInterlaced == true)
    }

    @Test func missingBytes_areCounted() async throws {
        let whole = try Self.clip("ordinary.mp4")
        #expect(try await Self.examine(whole.dropLast(10_000)).missingAtEnd == 10_000)
        #expect(try await Self.examine(whole).missingAtEnd == 0)
    }

    // MARK: - Damage without a clip

    @Test func anIndexThatWasCutOff_withNothingElse_isNothing() async throws {
        let kind = try await Self.examine(try Self.clip("ordinary.mp4").prefix(6000))
        #expect(kind.findings == [.brokenOff, .nothingInside])
        #expect(try await Self.examine(Data(repeating: 7, count: 40)).findings == [.nothingInside])
    }

    /// There is picture and sound, and only the index was cut. That is no proof of anything.
    @Test func anIndexThatWasCutOff_behindTheFilm_isAMissingIndex() async throws {
        let kind = try await Self.examine(try Self.clip("index-at-end.mp4").dropLast(5000))
        #expect(kind.findings == [.brokenOff, .noIndex])
    }

    @Test func zeros_areNoVerdictAboutTheRest() async throws {
        #expect(try await Self.examine(Data(count: 200_000)).findings == [.zerosAtStart])
        // A disc begins with 32 kB of them
        #expect(try await Self.examine(try Self.clip("dvd-image.iso")).findings == [])
        let end = Data(count: 200_000) + (try Self.clip("end-only.mov"))
        #expect(try await Self.examine(end).findings == [.endOnly])
    }

    @Test func aDiscOfThePlayStation_isToldFromADVD() async throws {
        var disc = try Self.clip("dvd-image.iso")
        disc.replaceSubrange(32_776..<32_784, with: Data("PSP GAME".utf8))
        #expect(try await Self.examine(disc).findings == [.pspDisc])
    }

    @Test func noise_isUnknown() async throws {
        let kind = try await Self.examine(RangeServer.content(2_000_000))
        #expect(kind == MediaKind(container: .unknown, level: .firstBytes, fileBytes: 2_000_000))
    }

    /// Recordings begin anywhere, and their tables can be seconds away.
    @Test(arguments: ["ts-as-mp4.mp4", "ts-hevc-latm.m2ts"])
    func aTransportStreamWithoutTables_isKnownByItsData(name: String) async throws {
        let data = try Self.clip(name), whole = try await Self.examine(data)
        var bare = Data()
        for start in stride(from: 0, to: data.count, by: 188) {
            let packet = data.subdata(in: start..<start + 188), id = Int(packet[1] & 0x1F) << 8 | Int(packet[2])
            if id != 0, id != 0x1000 { bare.append(packet) }
        }
        try #require(bare.count < data.count)
        let kind = try await Self.examine(bare.dropFirst(100))
        #expect(kind.container == .transport)
        #expect(kind.picture?.format == whole.picture?.format)
        #expect(kind.sound == whole.sound)
    }

    /// Four bytes more in front of each packet, which AVPlayer does not take.
    @Test func timedPackets_areNoticed() async throws {
        let data = try Self.clip("ts-as-mp4.mp4")
        let timed = stride(from: 0, to: data.count, by: 188).reduce(into: Data()) { $0 += Data([0, 1, 2, 3]) + data.subdata(in: $1..<$1 + 188) }
        let kind = try await Self.examine(timed)
        #expect(kind.findings == [.timedPackets])
        #expect(kind.picture?.format == "avc1")
    }

    /// Sizes and places in a file are only claims.
    @Test func changedAndCutFiles_neverEndTheApp() async throws {
        var state: UInt64 = 99
        func random(_ below: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % max(1, below)
        }
        for name in Self.table.keys.sorted() {
            let clip = try Self.clip(name)
            for round in 0..<25 {
                var data = round % 3 == 0 ? clip.prefix(random(min(clip.count, 70_000))) : clip
                data = Data(data)
                for _ in 0..<(round % 3 == 1 ? 3 : 60) where !data.isEmpty {
                    data[random(min(data.count, round % 2 == 0 ? 600 : 6000))] = [0, 0xFF, 0x7F, 0x80, UInt8(random(256))][random(5)]
                }
                _ = try await Self.examine(data)
            }
        }
    }

    // MARK: - From a server

    private static func store() -> RangeStore {
        var configuration = RangeStore.Configuration()
        // These tests count requests. A machine that stands still while the whole suite starts must not add any
        configuration.silence = 20
        configuration.silenceAlone = 20
        configuration.delays = [0, 0.1, 0.2]
        return RangeStore(configuration: configuration, throttle: ArchiveThrottle(), disk: nil, cookie: { nil })
    }

    private static let film = ArchiveFile(name: "film.mp4", format: "MPEG4", size: nil, length: nil)

    private static func stored(_ server: RangeServer, size: Int) throws -> StoreFile {
        StoreFile(identifier: UUID().uuidString, name: "film.mp4", mirrors: [try server.url()], size: Int64(size))
    }

    @Test func anIndexInFront_takesOneRequestOf64kB() async throws {
        let data = try Self.clip("ordinary.mp4"), server = try await RangeServer(data)
        let kind = await MediaProbe().kind(of: Self.film, stored: try Self.stored(server, size: data.count), store: Self.store())
        #expect(kind.picture?.format == "avc1")
        #expect(server.requests.map(\.range) == [0..<65_536])
    }

    @Test func anIndexAtTheEnd_takesOneMore() async throws {
        let data = try Self.clip("index-at-end.mp4"), server = try await RangeServer(data)
        let kind = await MediaProbe().kind(of: Self.film, stored: try Self.stored(server, size: data.count), store: Self.store())
        #expect(kind.isIndexAtEnd)
        #expect(kind.sound == ["mp4a.40.2"])
        #expect(server.requests.count == 2)
    }

    /// The second track is described half an index away from the first.
    @Test func anIndexOfMegabytes_isNotLoaded() async throws {
        let film = try await RepeatedFilm.long(), server = try await RangeServer(film.data)
        let kind = await MediaProbe().kind(of: Self.film, stored: try Self.stored(server, size: film.data.count), store: Self.store())
        #expect(kind.index == Int64(film.index.lowerBound)..<Int64(film.index.upperBound))
        #expect(kind.sound == ["mp4a.40.2"])
        #expect(server.requests.count <= 4)
        #expect(server.sentBytes < 150_000)
    }

    @Test func oldMetadata_isNoObstacle() async throws {
        let data = try Self.clip("mkv-h264.mkv"), server = try await RangeServer(data)
        let kind = await MediaProbe().kind(of: Self.film, stored: try Self.stored(server, size: data.count + 1000), store: Self.store())
        #expect(kind.container == .matroska)
        #expect(kind.fileBytes == Int64(data.count))
    }

    @Test func aServerThatRefuses_leavesWhatTheMetadataSays() async throws {
        let server = try await RangeServer(Data(count: 100_000)) { _ in .status(403) }
        let kind = await MediaProbe().kind(of: Self.film, stored: try Self.stored(server, size: 100_000), store: Self.store())
        #expect(kind == MediaKind(guessing: Self.film))
        #expect(kind.level == .metadata)
    }

    @Test func aSilentServer_isGivenUp() async throws {
        let server = try await RangeServer(Data(count: 100_000)) { _ in .silence }, began = ContinuousClock.now
        let kind = await MediaProbe(patience: 0.5).kind(of: Self.film, stored: try Self.stored(server, size: 100_000), store: Self.store())
        #expect(kind.level == .metadata)
        #expect(began.duration(to: .now) < .seconds(5))
        try await Self.untilNobodyAsks(server)
    }

    /// Stuck in the first request, and in the one for the end of the file.
    @Test(arguments: [0, 1]) func aCancelledProbe_returnsAndStopsLoading(answered: Int) async throws {
        let data = try Self.clip("index-at-end.mp4"), server = try await RangeServer(data) { $0.number < answered ? .content : .silence }
        let file = try Self.stored(server, size: data.count), store = Self.store()
        let probe = Task { await MediaProbe(patience: 600).kind(of: Self.film, stored: file, store: store) }
        while server.requests.count <= answered { try await Task.sleep(for: .milliseconds(10)) }

        probe.cancel()
        let began = ContinuousClock.now, kind = await probe.value

        #expect(kind.level == .metadata)
        #expect(began.duration(to: .now) < .seconds(5))
        try await Self.untilNobodyAsks(server)
    }

    private static func untilNobodyAsks(_ server: RangeServer) async throws {
        for _ in 0..<500 where server.openCount > 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(server.openCount == 0)
    }

    // MARK: - From the metadata

    @Test(arguments: [
        ("a.mp4", "h.264", .mp4), ("a.ts", "h.264/MPEG2-TS", .transport), ("a.avi", "Cinepack", .avi), ("a.mov", "QuickTime", .quickTime),
        ("a.mp4", nil, .mp4), ("a.MKV", nil, .matroska), ("a.rm", "64Kb Real Media", .realMedia), ("a.cdr", "ISO Image", .discImage),
        ("a.txt", "Text", .unknown),
    ] as [(String, String?, MediaKind.Container)])
    func withoutTheBytes_theFormatWordHasToDo(name: String, format: String?, container: MediaKind.Container) {
        let kind = MediaKind(guessing: ArchiveFile(name: name, format: format, size: "5", length: nil))
        #expect(kind == MediaKind(container: container, level: .metadata, fileBytes: 5))
    }
}
