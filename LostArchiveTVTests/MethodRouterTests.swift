//
//  MethodRouterTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

/// The table of kinds and methods, with what the app really finds out about each clip.
struct MethodRouterTests {
    typealias Settings = MethodRouter.Settings

    /// A row of the table: a clip, what the metadata says of it, and the methods in their order.
    struct Row: Sendable, CustomTestStringConvertible {
        let id: String
        var clip: String?
        var format: String? = "MPEG4"
        var seconds = 600.0
        var bitsPerSecond = 1_000_000.0
        /// What a test of the decoder says.
        var decodes: Bool?
        /// What reading the index adds, or an index larger than that of any clip.
        var change: @Sendable (inout MediaKind) -> Void = { _ in }
        let methods: [PlaybackMethod]
        var testDescription: String { "\(id) \(clip ?? "metadata only")" }

        var file: ArchiveFile {
            ArchiveFile(name: "film.mp4", format: format, size: "\(Int64(seconds * bitsPerSecond / 8))", length: "\(seconds)")
        }

        func kind() async throws -> MediaKind {
            guard let clip else { return MediaKind(guessing: file) }
            var kind = try await MediaProbeTests.examine(try MediaProbeTests.clip(clip), name: clip)
            change(&kind)
            return kind
        }
    }

    private static let large: @Sendable (inout MediaKind) -> Void = { $0.index = 32..<6_000_000 }
    private static let copied: [PlaybackMethod] = [.packagedCopy, .packagedConvert]
    private static let ordinary: [PlaybackMethod] = [.direct, .indexed] + copied

    static let table: [Row] = [
        .init(id: "A1", clip: "ordinary.mp4", methods: ordinary),
        .init(id: "A1 not examined", methods: ordinary),
        .init(id: "A1 90 minutes", clip: "ordinary.mp4", seconds: 5400, methods: ordinary),
        .init(id: "A2 not examined", seconds: 6000, methods: [.indexed, .direct] + copied),
        .init(id: "A2", clip: "ordinary.mp4", change: large, methods: [.indexed, .direct] + copied),
        .init(id: "A2 sound that cannot be carried", clip: "carried-flac.mp4", change: large, methods: [.direct] + copied),
        .init(id: "A3", clip: "index-at-end.mp4", methods: ordinary),
        .init(id: "A3 large", clip: "index-at-end.mp4", change: large, methods: [.indexed, .direct] + copied),
        .init(id: "A4 not examined", format: "64Kb MPEG4", methods: [.indexed, .packagedCopy, .direct, .packagedConvert]),
        .init(id: "A4 HiRes", clip: "sound-apart.mp4", format: "HiRes MPEG4", methods: [.indexed, .packagedCopy, .direct, .packagedConvert]),
        .init(id: "A4 from the index", clip: "sound-apart.mp4", change: { $0.soundGap = 4_000_000 },
              methods: [.indexed, .packagedCopy, .direct, .packagedConvert]),
        .init(id: "A4 MPEG-4 Part 2", clip: "mpeg4-part2.mp4", format: "256Kb MPEG4", methods: [.indexed, .packagedConvert, .direct]),
        .init(id: "A5", clip: "one-keyframe.mp4", seconds: 6000, change: { $0.keyframeGap = 40 }, methods: [.direct] + copied),
        .init(id: "A5 heavy", clip: "uneven-keyframes.mp4", bitsPerSecond: 8_000_000, change: { $0.keyframeGap = 10.4 }, methods: [.direct] + copied),
        .init(id: "A5 groups that fit", clip: "uneven-keyframes.mp4", change: { $0.keyframeGap = 10.4 }, methods: ordinary),
        .init(id: "A6 not examined", bitsPerSecond: 4_000_000, methods: [.indexed, .direct] + copied),
        .init(id: "A6", clip: "ordinary.mp4", bitsPerSecond: 14_000_000, methods: [.indexed, .direct] + copied),
        .init(id: "A7", clip: "h264-interlaced.mp4", methods: ordinary),
        .init(id: "A8", clip: "carried-none.mp4", methods: ordinary),
        .init(id: "A9", clip: "mpeg4-part2.mp4", methods: [.direct, .indexed, .packagedConvert]),
        .init(id: "A10", clip: "slow-pictures.mp4", methods: ordinary),
        .init(id: "B1", clip: "ts-as-mp4.mp4", methods: [.transport] + copied),
        .init(id: "B1 other sound", clip: "ts-as-mp4.mp4", change: { $0.sound = ["mp2"] }, methods: copied),
        .init(id: "B2", clip: "mpeg4-asp.mp4", methods: [.direct, .packagedConvert]),
        .init(id: "B3", clip: "h264-444.mp4", methods: ordinary),
        .init(id: "B3 decoded", clip: "h264-lossless.mp4", decodes: true, methods: ordinary),
        .init(id: "B3 not decoded", clip: "h264-10bit.mp4", decodes: false, methods: [.packagedConvert]),
        .init(id: "B5", clip: "hevc-hev1.mp4", methods: [.indexed] + copied),
        .init(id: "B5 avc3", clip: "h264-avc3.mp4", methods: [.indexed] + copied),
        .init(id: "B5 other sound", clip: "hevc-hev1.mp4", change: { $0.sound = ["mp4a.dd"] }, methods: copied),
        .init(id: "B5 one of three sounds", clip: "hevc-hev1.mp4", change: { $0.sound = ["mp4a.40.2", "fLaC"] }, methods: copied),
        .init(id: "B6", clip: "av1-fragments.mp4", methods: copied),
        .init(id: "B6 decoded", clip: "av1-fragments.mp4", decodes: true, methods: [.packagedCopy, .direct, .packagedConvert]),
        .init(id: "B6 not decoded", clip: "av1-fragments.mp4", decodes: false, methods: [.packagedConvert]),
        .init(id: "B7", clip: "avi-xvid.avi", methods: [.packagedConvert]),
        .init(id: "B8", clip: "unknown-sound.mp4", methods: copied + [.direct]),
        .init(id: "B8 MP3", clip: "mp3-in-mp4.mp4", methods: [.indexed] + copied + [.direct]),
        .init(id: "C1", clip: "mov-h264.mov", format: "QuickTime", methods: ordinary),
        .init(id: "C1 Motion JPEG", clip: "mov-mjpeg-ulaw.mov", format: "QuickTime", methods: [.direct, .indexed, .packagedConvert]),
        .init(id: "C1 large", clip: "mov-h264.mov", format: "QuickTime", change: large, methods: [.indexed, .direct] + copied),
        .init(id: "C1 large, other sound", clip: "mov-h264.mov", format: "QuickTime", change: { large(&$0); $0.sound = ["fl32"] },
              methods: [.packagedCopy, .direct, .packagedConvert]),
        .init(id: "C2", clip: "mkv-h264.mkv", format: "Matroska", methods: copied),
        .init(id: "C3", clip: "ts-hevc-latm.m2ts", format: "MPEG2-TS", methods: copied),
        .init(id: "C4", clip: "mpeg2-ps.mpg", format: "MPEG2", methods: [.packagedConvert]),
        .init(id: "C4d", clip: "dvd-image.iso", format: "ISO Image", methods: [.packagedConvert]),
        .init(id: "C4p", clip: "dvd-image.iso", format: "ISO Image", change: { $0.findings = [.pspDisc] }, methods: copied),
        .init(id: "C5", clip: "avi-xvid.avi", format: "DivX", methods: [.packagedConvert]),
        .init(id: "C5 H.264", clip: "avi-xvid.avi", format: "Cinepack", change: { $0.picture = .init("avc1") }, methods: copied),
        .init(id: "C6", clip: "wmv2.wmv", format: "Windows Media", methods: [.packagedConvert]),
        .init(id: "C7 H.264", clip: "flv-h264.flv", format: "Flash Video", methods: copied),
        .init(id: "C7 H.263", clip: "flv-h263.flv", format: "Flash Video", methods: [.packagedConvert]),
        .init(id: "C8 VP9", clip: "vp9-webm.webm", format: "WebM", methods: [.packagedConvert]),
        .init(id: "C8 Theora", clip: "theora-ogv.ogv", format: "Ogg Video", methods: [.packagedConvert]),
        .init(id: "C8 AV1", clip: "vp9-webm.webm", format: "WebM", decodes: true, change: { $0.picture = .init("av01") }, methods: copied),
        .init(id: "C8 AV1 not decoded", clip: "vp9-webm.webm", decodes: false, change: { $0.picture = .init("av01") }, methods: [.packagedConvert]),
        .init(id: "C9 Cinepak", clip: "mov-cinepak.mov", format: "QuickTime", methods: [.packagedConvert]),
        .init(id: "C9 TIFF", clip: "mov-tiff.mov", format: "QuickTime", methods: [.packagedConvert]),
        .init(id: "C9p", clip: "prores.mov", format: "QuickTime", decodes: true, methods: [.direct, .packagedConvert]),
        .init(id: "C9p not decoded", clip: "prores.mov", format: "QuickTime", decodes: false, methods: [.packagedConvert]),
        .init(id: "C10", clip: "rm-rv10.rm", format: "Real Media", methods: [.packagedConvert]),
        .init(id: "D1", clip: "cut-off.mp4", methods: ordinary),
        .init(id: "D2", clip: "end-only.mov", methods: [.indexed] + copied),
        .init(id: "D3", clip: "start-overwritten.mov", methods: [.indexed] + copied),
        .init(id: "D4", clip: "no-index.mp4", methods: [.packagedCopy]),
    ]

    private static let everyCause = Set(MethodRouter.IndexedCause.allCases)

    private static let everySet: [Set<PlaybackMethod>] = (0..<1 << PlaybackMethod.allCases.count).map { bits in
        Set(PlaybackMethod.allCases.enumerated().filter { bits >> $0.offset & 1 == 1 }.map(\.element))
    }

    /// With each set of methods: those of the row that are enabled, in its order. With none of them the video is set aside, and says
    /// what it waits for.
    @Test(arguments: table) func everyKind_getsItsMethods(row: Row) async throws {
        let file = row.file, kind = try await row.kind()
        for enabled in Self.everySet {
            let routing = MethodRouter.routes(for: [file], kinds: [file.name: kind], settings: Settings(methods: enabled, offersDiscImages: true, indexed: Self.everyCause)) { _ in row.decodes }
            let expected = row.methods.filter(enabled.contains)
            if expected.isEmpty {
                #expect(routing == .setAside(.method(Set(row.methods))), "\(enabled)")
            } else if case .play(let routes) = routing {
                #expect(routes.map(\.method) == expected, "\(enabled)")
                #expect(routes.allSatisfy { $0.file == file })
            } else {
                Issue.record("\(routing) with \(enabled)")
            }
        }
    }

    /// Only the direct method, as in the first releases: what AVPlayer plays today is still offered to it.
    @Test func withTheDirectMethodAlone_nothingIsLost() async throws {
        for row in Self.table where row.id.hasPrefix("A") {
            let kind = try await row.kind()
            #expect(MethodRouter.routes(for: [row.file], kinds: ["film.mp4": kind], settings: Settings()) == .play([PlaybackRoute(file: row.file, method: .direct)]), "\(row.id)")
        }
    }

    @Test func soundThatIsLeftOut_isMarked() async throws {
        let file = Self.file("film.mp4")
        for (clip, isSilent) in [("unknown-sound.mp4", true), ("mp3-in-mp4.mp4", true), ("carried-mp3.mov", false), ("ordinary.mp4", false)] {
            let kind = try await MediaProbeTests.examine(try MediaProbeTests.clip(clip))
            guard case .play(let routes) = MethodRouter.routes(for: [file], kinds: [file.name: kind], settings: Self.all) else { Issue.record("\(clip)"); continue }
            #expect(routes.filter(\.isSilent).map(\.method) == (isSilent ? [.direct] : []), "\(clip)")
        }
    }

    /// What may be carried is said in one place, and tests have looked at and listened to it.
    @Test func onlyTestedKinds_areIndexed() async throws {
        var kind = try await MediaProbeTests.examine(try MediaProbeTests.clip("hevc-hev1.mp4"))
        for sound in CarriedFormats.sounds.union(["mp4a.dd", "mp4a.40.5", "fLaC", "lpcm", "unreadable"]) {
            kind.sound = [sound]
            let ways = MethodRouter.ways(of: kind, Self.file("a.mp4"), Self.all, decodes: true)
            #expect(ways.contains(.indexed) == CarriedFormats.sounds.contains(sound), "\(sound)")
        }
        for start in ["mp4a.40.2", "ac-3", "ec-3"] { #expect(CarriedFormats.sounds.contains(start)) }
    }

    // MARK: - Causes

    /// A film with one reason to be indexed, and its methods without and with that cause.
    struct Cause: Sendable, CustomTestStringConvertible {
        let cause: MethodRouter.IndexedCause
        let row: Row
        /// What it gets while the cause is off.
        let without: [PlaybackMethod]
        var testDescription: String { "\(cause)" }
    }

    static let causes: [Cause] = [
        .init(cause: .soundApart, row: .init(id: "A4", format: "64Kb MPEG4", methods: [.indexed, .packagedCopy, .direct, .packagedConvert]),
              without: ordinary),
        .init(cause: .relabelled, row: .init(id: "B5", clip: "hevc-hev1.mp4", methods: [.indexed] + copied), without: copied),
        .init(cause: .silentSound, row: .init(id: "B8", clip: "mp3-in-mp4.mp4", methods: [.indexed] + copied + [.direct]), without: ordinary),
        .init(cause: .heavy, row: .init(id: "A6", clip: "ordinary.mp4", bitsPerSecond: 14_000_000, methods: [.indexed, .direct] + copied),
              without: ordinary),
        .init(cause: .largeIndex, row: .init(id: "A2", clip: "ordinary.mp4", change: large, methods: [.indexed, .direct] + copied),
              without: ordinary),
        // No ProRes clip can be carried yet, so this is what the metadata of one would say
        .init(cause: .proRes, row: .init(id: "ProRes", change: { $0.picture = .init("apch") }, methods: [.indexed, .direct, .packagedConvert]),
              without: [.direct, .indexed, .packagedConvert]),
    ]

    @Test(arguments: causes) func cause_putsIndexedFirst_onlyWhenSwitchedOn(_ test: Cause) async throws {
        var kind = try await test.row.kind()
        if test.row.clip == nil { test.row.change(&kind) }
        func ways(_ causes: Set<MethodRouter.IndexedCause>) -> [PlaybackMethod] {
            MethodRouter.ways(of: kind, test.row.file, Settings(indexed: causes), decodes: true)
        }
        #expect(ways([test.cause]) == test.row.methods)
        #expect(ways([]) == test.without)
        #expect(ways(Self.everyCause.subtracting([test.cause])) == test.without, "another cause moves it")
    }

    /// Fragments are then only what starts beside a slow direct load, or after it has failed.
    @Test func withNoCause_noFilmThatPlaysDirectly_isIndexedFirst() async throws {
        for row in Self.table where row.methods.contains(.direct) && row.methods.contains(.indexed) {
            let kind = try await row.kind()
            let routing = MethodRouter.routes(for: [row.file], kinds: ["film.mp4": kind], settings: Settings(methods: [.direct, .indexed])) { _ in row.decodes }
            guard case .play(let routes) = routing else { Issue.record("\(row.id)"); continue }
            #expect(routes.map(\.method) == [.direct, .indexed], "\(row.id)")
        }
    }

    // MARK: - Several copies

    private static let all = Settings(methods: Set(PlaybackMethod.allCases), offersDiscImages: true, indexed: everyCause)

    private static func file(_ name: String, format: String? = "MPEG4") -> ArchiveFile { ArchiveFile(name: name, format: format, size: "1000000", length: "60") }

    private static func order(_ copies: [(name: String, clip: String?)], _ settings: Settings = all) async throws -> [String] {
        var kinds: [String: MediaKind] = [:]
        for copy in copies { if let clip = copy.clip { kinds[copy.name] = try await MediaProbeTests.examine(try MediaProbeTests.clip(clip), name: clip) } }
        guard case .play(let routes) = MethodRouter.routes(for: copies.map { file($0.name) }, kinds: kinds, settings: settings) else { return [] }
        return routes.map { "\($0.file.name) \($0.method)" }
    }

    @Test func aCopyThatPlays_goesBeforeOneThatIsConverted() async throws {
        for clip in ["mpeg4-asp.mp4", "avi-xvid.avi"] {
            let order = try await Self.order([("film.mp4", clip), ("film_512kb.mp4", nil)])
            #expect(order.first == "film_512kb.mp4 direct", "\(clip)")
            #expect(order.last == "film.mp4 packagedConvert", "\(clip)")
        }
    }

    /// A file that does not play as it is, although everything said so: its other copies are tried as files before anything is
    /// packaged. A favorite keeps the very file that was saved as its first copy, and took 4 to 5 seconds that way for a video
    /// whose next copy plays in less than 2.
    @Test func theOtherCopies_goBeforeWhatIsPackagedAfterAFile() async throws {
        let order = try await Self.order([("film.mp4", nil), ("film_512kb.mp4", nil)])
        #expect(order == ["film.mp4 direct", "film.mp4 indexed", "film_512kb.mp4 direct", "film_512kb.mp4 indexed",
                          "film.mp4 packagedCopy", "film.mp4 packagedConvert", "film_512kb.mp4 packagedCopy", "film_512kb.mp4 packagedConvert"])
        // Not those that are packaged in any case: a copy for iOS still goes first in all its ways
        let files = [Self.file("film.mp4"), Self.file("film.mkv", format: "Matroska")]
        guard case .play(let routes) = MethodRouter.routes(for: files, kinds: [:], settings: Settings(methods: [.direct, .packagedCopy])) else { Issue.record("no way"); return }
        #expect(routes.map { "\($0.file.name) \($0.method)" } == ["film.mp4 direct", "film.mp4 packagedCopy", "film.mkv packagedCopy"])
        // With one copy, and with the direct way alone, there is nothing to change
        #expect(try await Self.order([("film.mp4", nil)]) == ["film.mp4 direct", "film.mp4 indexed", "film.mp4 packagedCopy", "film.mp4 packagedConvert"])
        #expect(try await Self.order([("film.mp4", nil), ("film_512kb.mp4", nil)], Settings()) == ["film.mp4 direct", "film_512kb.mp4 direct"])
    }

    /// The Archive calls the pictures "MPEG4" and "h.264", whatever file they are in. A name that says AVI or Windows Media knows the
    /// file better, and such a film is converted at once: as a file it kept its player and its place for as long as the player took
    /// to read most of it, and in a feed of such films 183 of 208 swipes found a film that was not prepared.
    @Test func nameOfAnotherKind_countsMoreThanTheWordForItsPictures() {
        func ways(_ name: String, _ format: String) -> [PlaybackMethod] {
            let file = Self.file(name, format: format)
            return MethodRouter.ways(of: MediaKind(guessing: file), file, Self.all, decodes: nil)
        }
        for name in ["film.avi", "Trailer.divx", "film.wmv", "film.flv", "film.mpg", "film.ogv", "film.rm"] {
            #expect(ways(name, "MPEG4") == [.packagedConvert], "\(name)")
            #expect(ways(name, "h.264") == [.packagedConvert], "\(name)")
        }
        #expect(MediaKind(guessing: Self.file("Trailer.divx", format: "MPEG4")).container == .avi)
        #expect(ways("film.mkv", "h.264") == Self.copied && ways("film.ts", "MPEG4") == Self.copied)
        // The names of files that iOS reads, and names that say nothing, leave the word as it was
        for name in ["film.mp4", "film.m4v", "film.mov", "film", "film.512kb"] {
            #expect(MediaKind(guessing: Self.file(name, format: "MPEG4")).container == .mp4, "\(name)")
            #expect(ways(name, "MPEG4").first == .direct, "\(name)")
        }
        // A word that names a container still counts more than the name
        #expect(MediaKind(guessing: Self.file("film.avi", format: "Matroska")).container == .matroska)
        #expect(MediaKind(guessing: Self.file("film.mp4", format: "Cinepack")).container == .avi)
        // WebM is made for pictures that are converted
        #expect(ways("film.webm", "WebM") == [.packagedConvert] && ways("film.mkv", "WebM") == [.packagedConvert])
        #expect(ways("film.mkv", "Matroska") == Self.copied)
        // Without a method that plays such a file, it is tried as a file, like before: the name may be wrong
        let odd = Self.file("film.avi"), usual = Self.file("film.mp4")
        func methods(_ file: ArchiveFile, _ enabled: Set<PlaybackMethod>) -> [PlaybackMethod] {
            guard case .play(let routes) = MethodRouter.routes(for: [file], kinds: [:], settings: Settings(methods: enabled)) else { return [] }
            return routes.map(\.method)
        }
        #expect(methods(odd, [.direct]) == [.direct])
        #expect(methods(odd, [.direct, .indexed, .packagedCopy]) == methods(usual, [.direct, .indexed, .packagedCopy]))
        #expect(methods(odd, [.direct, .indexed, .packagedCopy]).contains(.packagedCopy))
        #expect(MethodRouter.routes(for: [odd], kinds: [:], settings: Settings(methods: [.direct, .packagedConvert])) == .play([PlaybackRoute(file: odd, method: .packagedConvert)]))
        // What was read from the file is no guess
        let read = MediaKind(container: .avi, level: .firstBytes)
        #expect(MethodRouter.routes(for: [odd], kinds: [odd.name: read], settings: Settings(methods: [.direct, .indexed])) == .setAside(.method([.packagedConvert])))
    }

    @Test func aWholeCopy_goesBeforeADamagedOne() async throws {
        let order = try await Self.order([("film.mp4", "cut-off.mp4"), ("other.mp4", "ordinary.mp4"), ("asp.mp4", "mpeg4-asp.mp4")])
        #expect(order.first == "other.mp4 direct")
        #expect(order.firstIndex(of: "asp.mp4 direct") ?? 9 < order.firstIndex(of: "film.mp4 direct") ?? 0)
    }

    @Test func otherwise_theOrderOfTheCopiesStays() async throws {
        let order = try await Self.order([("b.mp4", "ordinary.mp4"), ("a.mp4", "ordinary.mp4")], Settings(methods: [.direct, .indexed]))
        #expect(order == ["b.mp4 direct", "b.mp4 indexed", "a.mp4 direct", "a.mp4 indexed"])
    }

    @Test func aCopyWithoutAWay_doesNotSetTheVideoAside() async throws {
        #expect(try await Self.order([("film.mp4", "hevc-hev1.mp4"), ("film_512kb.mp4", nil)], Settings()) == ["film_512kb.mp4 direct"])
    }

    @Test func nothingInAnyCopy_isEvidence_andNotAPlace() async throws {
        let empty = MediaKind(container: .mp4, level: .firstBytes, findings: [.nothingInside]), files = [Self.file("a.mp4"), Self.file("b.mp4")]
        #expect(MethodRouter.routes(for: files, kinds: ["a.mp4": empty, "b.mp4": empty], settings: Self.all) == .nothing(.nothingInside))
        guard case .play(let routes) = MethodRouter.routes(for: files, kinds: ["a.mp4": empty], settings: Self.all) else { Issue.record("b is there"); return }
        #expect(Set(routes.map(\.file.name)) == ["b.mp4"])
        let unknown = MediaKind(container: .mp4, level: .firstBytes, findings: [.zerosAtStart])
        #expect(MethodRouter.routes(for: files, kinds: ["a.mp4": empty, "b.mp4": unknown], settings: Self.all) == .setAside(.method([])))
        #expect(MethodRouter.routes(for: [], kinds: [:], settings: Self.all) == .setAside(.method([])))
    }

    // MARK: - Settings

    @Test func discs_haveASwitchOfTheirOwn() async throws {
        let file = Self.file("disc.iso", format: "ISO Image"), kind = try await MediaProbeTests.examine(try MediaProbeTests.clip("dvd-image.iso"))
        var settings = Self.all
        settings.offersDiscImages = false
        #expect(MethodRouter.routes(for: [file], kinds: [file.name: kind], settings: settings) == .setAside(.method([.packagedConvert])))
    }

    /// An Apple TV cannot reach this app's server, so everything that can go to it directly does.
    @Test func router_prefersDirect_whileAnExternalRouteIsActive() async throws {
        var settings = Self.all
        settings.hasExternalRoute = true
        for row in Self.table where row.id.hasPrefix("A") || row.id == "C1" || row.id.hasPrefix("C1 ") {
            let kind = try await row.kind()
            #expect(MethodRouter.ways(of: kind, row.file, settings, decodes: true).first == .direct, "\(row.id)")
        }
        let relabelled = try await MediaProbeTests.examine(try MediaProbeTests.clip("hevc-hev1.mp4"))
        #expect(!MethodRouter.ways(of: relabelled, Self.file("a.mp4"), settings, decodes: true).contains(.direct))
        // Sound that direct would leave out is worth more than the picture on the television
        let silent = try await MediaProbeTests.examine(try MediaProbeTests.clip("mp3-in-mp4.mp4"))
        #expect(MethodRouter.ways(of: silent, Self.file("a.mp4"), settings, decodes: true).first == .indexed)
    }

    @Test func otherKinds_areOfferedWithTheirMethod() {
        func isOffered(_ name: String, _ format: String, _ methods: Set<PlaybackMethod>, discs: Bool = false) -> Bool {
            PlayableFileSelector.isPlayable(Self.file(name, format: format), Settings(methods: methods, offersDiscImages: discs))
        }
        #expect(isOffered("a.mp4", "MPEG4", [.direct]))
        for (name, format) in [("a.mov", "QuickTime"), ("a.mkv", "Matroska"), ("a.wmv", "Windows Media"), ("a.txt", "Text")] {
            #expect(!isOffered(name, format, [.direct]), "\(name)")
        }
        // Only the packaged methods bring new kinds, so that switching on the index changes nothing about what is offered
        #expect(!isOffered("a.mov", "QuickTime", [.direct, .indexed]))
        #expect(isOffered("a.mov", "QuickTime", [.direct, .packagedCopy]))
        #expect(!isOffered("a.wmv", "Windows Media", [.direct, .indexed]))
        #expect(isOffered("a.wmv", "Windows Media", [.direct, .packagedConvert]))
        #expect(!isOffered("a.txt", "Text", Set(PlaybackMethod.allCases)))
        #expect(!isOffered("a.iso", "ISO Image", Set(PlaybackMethod.allCases)))
        #expect(isOffered("a.iso", "ISO Image", Set(PlaybackMethod.allCases), discs: true))
        var secret = Self.file("a.mkv", format: "Matroska")
        secret.private = LenientFlag(true)
        #expect(!PlayableFileSelector.isPlayable(secret, Self.all))
    }

    // MARK: - Time

    @Test func expectedSeconds_followTheMeasurements() async throws {
        func seconds(_ method: PlaybackMethod, _ clip: String, usual: Double? = nil) async throws -> Double {
            let kind = try await MediaProbeTests.examine(try MediaProbeTests.clip(clip))
            return MethodRouter.expectedSeconds(PlaybackRoute(file: Self.file("a.mp4"), method: method), kind: kind, usual: usual)
        }
        #expect(try await seconds(.direct, "ordinary.mp4", usual: 7.8) == 7.8)
        #expect(try await seconds(.direct, "ordinary.mp4") > 2)
        #expect(try await seconds(.indexed, "ordinary.mp4") == 3)
        #expect(try await seconds(.indexed, "index-at-end.mp4") == 4)
        #expect(try await seconds(.packagedCopy, "ts-hevc-latm.m2ts") == 5)
        #expect(try await seconds(.packagedCopy, "mkv-h264.mkv") == 2)
        #expect(try await seconds(.packagedConvert, "mpeg2-ps.mpg") == 10)
        #expect(try await seconds(.packagedConvert, "wmv2.wmv") == 3)
    }
}
