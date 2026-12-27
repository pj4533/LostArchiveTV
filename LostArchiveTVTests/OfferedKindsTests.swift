//
//  OfferedKindsTests.swift
//  LostArchiveTVTests
//
//  Which files of an item count as videos when methods for other kinds are switched on.
//

import Foundation
import Testing
@testable import LATV

struct OfferedKindsTests {
    typealias Settings = MethodRouter.Settings

    private static let today = Settings(), index = Settings(methods: [.direct, .indexed], indexed: Set(MethodRouter.IndexedCause.allCases))
    private static let copies = Settings(methods: [.direct, .indexed, .packagedCopy])
    private static let converts = Settings(methods: [.direct, .indexed, .packagedConvert])
    private static let both = Settings(methods: [.direct, .indexed, .packagedCopy, .packagedConvert])

    /// Every pair of format and name ending that the items of the app have for films, by a count of 4,698 items in December 2026.
    private static let copied = [("MPEG2-TS", "ts"), ("MPEG2-TS", "m2ts"), ("h.264/MPEG2-TS", "mts"), ("h.264/MPEG2-TS", "mpg"), ("Matroska", "mkv"),
                                 ("QuickTime", "mov"), ("256Kb QuickTime", "mov"), ("3GP", "3gp")]
    private static let converted = [("Ogg Video", "ogv"), ("Ogg Theora", "ogg"), ("MPEG2", "mpg"), ("MPEG2", "vob"), ("MPEG2", "m2p"), ("MPEG1", "mpeg"),
                                    ("Unknown", "vob"), ("Flash Video", "flv"), ("Windows Media", "wmv"), ("Windows Media", "asf"),
                                    ("Cinepack", "avi"), ("DivX", "avi"), ("WebM", "webm")]
    private static let never = [("MPEG-4 Audio", "m4a"), ("Ogg Vorbis", "ogg"), ("VBR MP3", "mp3"), ("Windows Media Audio", "wma"), ("Matroska", "mka"),
                                ("RAR", "rar"), ("Flash Authoring", "fla"), ("Shockwave Flash", "swf"), ("Text", "txt"), ("ISO Image", "iso"),
                                ("ISO Image", "cdr"), ("Thumbnail", "jpg"), ("Metadata", "xml")]

    private func isOffered(_ kind: (String, String), _ settings: Settings) -> Bool {
        !PlayableFileSelector.selectFiles(from: [archiveFile("film.\(kind.1)", kind.0)], settings: settings).isEmpty
    }

    @Test func eachMethod_bringsItsOwnKinds_andNoOthers() {
        for kind in Self.copied + Self.converted + Self.never {
            #expect(!isOffered(kind, Self.today) && !isOffered(kind, Self.index), "\(kind)")
        }
        for kind in Self.copied { #expect(isOffered(kind, Self.copies) && isOffered(kind, Self.converts) && isOffered(kind, Self.both), "\(kind)") }
        for kind in Self.converted { #expect(!isOffered(kind, Self.copies) && isOffered(kind, Self.converts) && isOffered(kind, Self.both), "\(kind)") }
        for kind in Self.never { #expect(!isOffered(kind, Self.both), "\(kind)") }
    }

    /// Without a packaged method the choice is what it always was, file by file and copy by copy.
    @Test(arguments: MethodRoutingTests.items) func withoutAPackagedMethod_nothingChanges(item: (name: String, files: [ArchiveFile])) {
        let files = item.files + [archiveFile("extra.mkv", "Matroska"), archiveFile("extra.mov", "QuickTime"), archiveFile("extra.rm", "Real Media")]
        #expect(PlayableFileSelector.videos(in: files, settings: Self.index) == PlayableFileSelector.videos(in: item.files))
        #expect(PlayableFileSelector.videos(in: files) == PlayableFileSelector.videos(in: item.files))
    }

    /// The upload is another copy of the video, and the last one to be tried.
    @Test func uploadOfAnotherKind_isTheLastCopy_andNoVideoOfItsOwn() {
        let files = [archiveFile("film.mkv", "Matroska", size: 5_000), archiveFile("film.mp4", "h.264", size: 90_000, original: "film.mkv"),
                     archiveFile("film.ogv", "Ogg Video", size: 4_000, original: "film.mkv"),
                     archiveFile("film_512kb.mp4", "512Kb MPEG4", size: 70_000, original: "film.mkv")]
        #expect(PlayableFileSelector.videos(in: files, settings: Self.both).map { $0.map(\.name) } == [["film.mp4", "film_512kb.mp4", "film.mkv", "film.ogv"]])
        #expect(PlayableFileSelector.videos(in: files, settings: Self.copies).map { $0.map(\.name) } == [["film.mp4", "film_512kb.mp4", "film.mkv"]])
        #expect(PlayableFileSelector.copies(of: "film.mkv", in: files, settings: Self.both).first?.name == "film.mp4")
    }

    /// A file that is too heavy for one connection is the last choice among those, too.
    @Test func heavyUpload_isBehindItsLighterCopy() {
        let files = [archiveFile("film.mov", "QuickTime", size: 2_500_000_000), archiveFile("film.ogv", "Ogg Video", size: 60_000_000, original: "film.mov")]
        #expect(PlayableFileSelector.videos(in: files, settings: Self.both).map { $0.map(\.name) } == [["film.ogv", "film.mov"]])
    }

    @Test func otherVideoOfAnItem_isOfferedBesideThoseThatPlay() {
        let files = [archiveFile("one.mp4", "h.264"), archiveFile("two.mkv", "Matroska"), archiveFile("three.avi", "Cinepack")]
        #expect(PlayableFileSelector.selectFiles(from: files, settings: Self.both).map(\.name) == ["one.mp4", "three.avi", "two.mkv"])
    }

    @Test func realMedia_isOnlyForItemsWithoutAnotherVideo() {
        let real = [archiveFile("a.rm", "Real Media"), archiveFile("b.rm", "256Kb Real Media")]
        func names(_ files: [ArchiveFile], _ settings: Settings) -> [String] { PlayableFileSelector.selectFiles(from: files, settings: settings).map(\.name) }
        #expect(names(real, Self.both) == ["a.rm", "b.rm"] && names(real, Self.converts) == ["a.rm", "b.rm"])
        #expect(names(real, Self.copies).isEmpty)
        #expect(names(real + [archiveFile("film.mp4", "h.264")], Self.both) == ["film.mp4"])
        #expect(names(real + [archiveFile("film.wmv", "Windows Media")], Self.both) == ["film.wmv"])
        // Files that nobody can play are no other video
        #expect(names(real + [archiveFile("film.mp4", "h.264", size: 0), archiveFile("disc.iso", "ISO Image")], Self.both) == ["a.rm", "b.rm"])
    }

    // MARK: - Through the lookup

    private func resolver(_ settings: Settings) -> VideoResolver {
        let kinds = KindCache(url: URL.temporaryDirectory.appending(path: "\(UUID().uuidString).json"), delay: 60)
        return VideoResolver(archiveService: ArchiveService(), servers: ServerRecord(), startsAtBeginning: { true }, routing: { settings }, kinds: kinds)
    }

    private let entry = FeedDescriptor(identifier: ArchiveIdentifier(identifier: "item", collection: "test"))

    @Test func lookup_makesSourcesForWhatIsOffered() async throws {
        let files = [archiveFile("film.mkv", "Matroska")], metadata = ArchiveMetadata(files: files, metadata: nil)
        let video = try await resolver(Self.copies).resolve(entry, in: metadata)
        #expect(video.sources.map(\.method) == [.packagedCopy] && video.sources.allSatisfy(\.needsPieces) && video.video.totalFiles == 1)
        #expect(video.video.videoURL.absoluteString == "https://archive.org/download/item/film.mkv", "This is what a favorite stores")
        for settings in [Self.today, Self.index] {
            await #expect(throws: PlaybackFailure.needs(.method(Set(PlaybackMethod.allCases).subtracting(settings.methods)))) {
                _ = try await resolver(settings).resolve(entry, in: metadata)
            }
        }
    }

    /// The upload stays the last resort of a video that has a copy for iOS.
    @Test func lookup_triesTheUploadAfterItsCopies() async throws {
        let files = [archiveFile("film.mkv", "Matroska"), archiveFile("film.mp4", "h.264", original: "film.mkv")]
        let sources = try await resolver(Settings(methods: [.direct, .packagedCopy])).resolve(entry, in: ArchiveMetadata(files: files, metadata: nil)).sources
        #expect(sources.map { "\($0.file.name) \($0.method)" } == ["film.mp4 direct", "film.mp4 packagedCopy", "film.mkv packagedCopy"])
    }

    /// Proven to be without a video from its list of files alone, so nothing is loaded for it.
    @Test(arguments: [today, index, both]) func itemWithoutAVideo_isKnownAtOnce(settings: Settings) async throws {
        let files = [archiveFile("a.mp3", "VBR MP3"), archiveFile("a.ogg", "Ogg Vorbis"), archiveFile("a.m4a", "MPEG-4 Audio"), archiveFile("a.txt", "Text"),
                     archiveFile("a.png", "PNG"), archiveFile("a_meta.xml", "Metadata")]
        await #expect(throws: PlaybackFailure.noVideoInItem) {
            _ = try await resolver(settings).resolve(entry, in: ArchiveMetadata(files: files, metadata: nil))
        }
    }

    @Test func favorite_followsTheSameRule() {
        let files = [archiveFile("film.mkv", "Matroska"), archiveFile("notes.txt", "Text")]
        // Its file was replaced by one of another name
        #expect(VideoResolver.file(ofFavorite: "old.mkv", in: files, settings: Self.copies)?.name == "film.mkv")
        #expect(VideoResolver.file(ofFavorite: "old.mkv", in: files) == nil)
        let known = archiveFile("film.mp4", "h.264")
        #expect(VideoResolver.file(ofFavorite: "film.mp4", known: known, in: files, settings: Self.copies)?.name == "film.mkv", "The copy is gone")
    }

    /// A recording of a race: hundreds of files, each a video of its own.
    @Test func itemWithHundredsOfFiles_isLookedUpQuickly() async throws {
        let files = (0..<800).flatMap { [archiveFile("part \($0).ts", "MPEG2-TS"), archiveFile("part \($0).jpg", "Thumbnail"), archiveFile("part \($0).txt", "Text")] }
        let start = ContinuousClock.now
        let video = try await resolver(Self.both).resolve(entry, in: ArchiveMetadata(files: files, metadata: nil))
        #expect(video.video.totalFiles == 800)
        let time = ContinuousClock.now - start
        #expect(time < .seconds(3), "\(time)")
    }
}
