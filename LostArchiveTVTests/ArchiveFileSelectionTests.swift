//
//  ArchiveFileSelectionTests.swift
//  LostArchiveTVTests
//
//  File choice, addresses and metadata answers, checked against real archive.org items.
//

import AVFoundation
import Foundation
import Testing
@testable import LATV

func archiveFile(_ name: String, _ format: String, size: Int? = 1_000_000, length: String? = "100",
                 original: String? = nil) -> ArchiveFile {
    ArchiveFile(name: name, format: format, size: size.map(String.init), length: length, original: original)
}

/// Real items, fetched in December 2026. Sizes and lengths are theirs.
enum ArchiveItem {
    static let gasolineAge = [
        archiveFile("GasolineAge.m4v", "MPEG4", size: 1_575_632_725, length: "809.48"),
        archiveFile("GasolineAge.mp4", "h.264", size: 84_112_294, length: "809.48", original: "GasolineAge.m4v"),
        archiveFile("GasolineAge.ogv", "Ogg Video", size: 59_977_890, length: "809.48", original: "GasolineAge.m4v"),
    ]
    /// The upload promises 1983 s but broke off after 397 s. It cannot be decoded beyond that point.
    static let oilIndustry = [
        archiveFile("EvolutionOfTheOilIndustry.m4v", "MPEG4", size: 158_063_321, length: "1982.72"),
        archiveFile("EvolutionOfTheOilIndustry.mp4", "h.264", size: 40_944_308, length: "397.47",
                    original: "EvolutionOfTheOilIndustry.m4v"),
    ]
    /// Computer Chronicles: besides the copies the Archive made, three that came with the upload, with all sound
    /// behind all pictures. `_edit` is the largest of them.
    static let bestOfComdex = [
        archiveFile("BestofCo99.mp4", "h.264", size: 178_781_956, length: "1715.38", original: "BestofCo99.mpeg"),
        archiveFile("BestofCo99.mpeg", "MPEG2", size: 709_613_772, length: "1715.34"),
        archiveFile("BestofCo99_256kb.mp4", "256Kb MPEG4", size: 74_928_557, length: "1715.31"),
        archiveFile("BestofCo99_512kb.mp4", "512Kb MPEG4", size: 124_743_811, length: "1715.38", original: "BestofCo99.mpeg"),
        archiveFile("BestofCo99_64kb.mp4", "64Kb MPEG4", size: 33_325_939, length: "1715.31"),
        archiveFile("BestofCo99_edit.mp4", "HiRes MPEG4", size: 274_024_580, length: "1715.31"),
    ]
    static let schoolSoftware = [
        archiveFile("schoolsw.mp4", "h.264", size: 177_799_220, length: "1721.25", original: "schoolsw.mpeg"),
        archiveFile("schoolsw.mpeg", "MPEG2", size: 1_140_325_196, length: "1721.18"),
        archiveFile("schoolsw_256kb.mp4", "256Kb MPEG4", size: 75_122_498, length: "1721.19"),
        archiveFile("schoolsw_512kb.mp4", "512Kb MPEG4", size: 125_045_494, length: "1721.22", original: "schoolsw.mpeg"),
        archiveFile("schoolsw_64kb.mp4", "64Kb MPEG4", size: 33_346_894, length: "1721.19"),
        archiveFile("schoolsw_edit.mp4", "HiRes MPEG4", size: 218_258_984, length: "1721.19"),
    ]
    static let bangers = [
        archiveFile("Bangers & Mash - Voodoo Elvis - 1080p.ia.mp4", "h.264 IA", size: 29_407_521, length: "300.89",
                    original: "Bangers & Mash - Voodoo Elvis - 1080p.mp4"),
        archiveFile("Bangers & Mash - Voodoo Elvis - 1080p.mp4", "MPEG4", size: 1_075_454_146, length: "300.87"),
    ]
}

struct PlayableFileSelectorTests {
    @Test
    func choosesTheStreamingCopy_andCountsOneVideo() {
        #expect(PlayableFileSelector.selectFiles(from: ArchiveItem.gasolineAge).map(\.name) == ["GasolineAge.mp4"])
        #expect(PlayableFileSelector.selectFiles(from: ArchiveItem.oilIndustry).map(\.name) == ["EvolutionOfTheOilIndustry.mp4"])
        #expect(PlayableFileSelector.selectFiles(from: ArchiveItem.bangers).map(\.name)
                == ["Bangers & Mash - Voodoo Elvis - 1080p.ia.mp4"])
    }

    @Test
    func withoutOriginalField_groupsByName() {
        let files = [archiveFile("X.m4v", "MPEG4"), archiveFile("X.mp4", "h.264"), archiveFile("X.ia.mp4", "h.264 IA"),
                     archiveFile("X_512kb.mp4", "512Kb MPEG4")]
        #expect(PlayableFileSelector.videos(in: files).map { $0.map(\.name) }
                == [["X.ia.mp4", "X.mp4", "X.m4v", "X_512kb.mp4"]])
    }

    /// The app used to take these for four videos, and picked one of them at random.
    @Test(arguments: [("BestofCo99", ArchiveItem.bestOfComdex), ("schoolsw", ArchiveItem.schoolSoftware)])
    func uploadedCopies_areTheSameVideo_andTheLastChoice(name: String, files: [ArchiveFile]) {
        let videos = PlayableFileSelector.videos(in: files)
        #expect(videos.count == 1)
        #expect(videos.first?.map(\.name)
                == ["", "_512kb", "_64kb", "_256kb", "_edit"].map { "\(name)\($0).mp4" })
    }

    /// The names mean other things too. Without a file of the plain name they are videos of their own.
    @Test
    func uploadMarkers_withoutTheBaseName_stayApart() {
        let files = [archiveFile("Talk_edit.mp4", "MPEG4"), archiveFile("Set_64kb.mp4", "MPEG4"), archiveFile("Set_256kb.mp4", "MPEG4")]
        #expect(PlayableFileSelector.selectFiles(from: files).map(\.name) == ["Set_64kb.mp4", "Set_256kb.mp4", "Talk_edit.mp4"])
    }

    /// The plain name may belong to a file that does not play.
    @Test
    func theBaseName_canBeThatOfAnyFile() {
        let files = [archiveFile("Film.mpeg", "MPEG2"), archiveFile("Film_edit.mp4", "HiRes MPEG4"),
                     archiveFile("Film_512kb.mp4", "512Kb MPEG4", size: 9_000_000, original: "Film.mpeg")]
        #expect(PlayableFileSelector.videos(in: files).map { $0.map(\.name) } == [["Film_512kb.mp4", "Film_edit.mp4"]])
    }

    /// An upload that is slow to start is better than a copy that may not start at all, but not one that broke off.
    @Test
    func soundApartCopies_goBehindHugeOnes_andBeforeCutShortOnes() {
        let huge = archiveFile("Film.mp4", "MPEG4", size: 3_000_000_000, length: "600")
        let apart = archiveFile("Film_edit.mp4", "HiRes MPEG4", size: 200_000_000, length: "600")
        let short = archiveFile("Film.ia.mp4", "h.264 IA", size: 4_000_000, length: "60", original: "Film.mp4")
        #expect(PlayableFileSelector.videos(in: [short, apart, huge]).first?.map(\.name)
                == ["Film.mp4", "Film_edit.mp4", "Film.ia.mp4"])
    }

    /// A favorite whose uploaded copy was removed is found again through the other copies.
    @Test
    func missingUploadedCopy_isReplacedByTheSameVideo() {
        let name = "BestofCo99_64kb.mp4", known = ArchiveItem.bestOfComdex.first { $0.name == name }
        let files = ArchiveItem.bestOfComdex.filter { $0.name != name } + ArchiveItem.gasolineAge
        #expect(VideoResolver.file(ofFavorite: name, known: known, in: files)?.name == "BestofCo99.mp4")
        // By its name alone it could be anything
        #expect(VideoResolver.file(ofFavorite: name, in: files) == nil)
    }

    /// A cut of an interview beside the whole one. As a copy it would never be offered, and it would be played in place of the whole one
    /// when that one fails.
    @Test
    func uploadWithAnotherLength_isAVideoOfItsOwn() {
        let whole = archiveFile("Interview.mp4", "MPEG4", size: 900_000_000, length: "3600")
        for ending in ["_edit", "_64kb", "_256kb"] {
            let cut = archiveFile("Interview\(ending).mp4", "MPEG4", size: 150_000_000, length: "600")
            #expect(PlayableFileSelector.videos(in: [cut, whole]).map { $0.map(\.name) } == [[whole.name], [cut.name]])
            #expect(PlayableFileSelector.copies(of: whole.name, in: [cut, whole]).map(\.name) == [whole.name])
            // Its own copies stay with it, whether the upload is still in the list or not
            let small = archiveFile("Interview\(ending).ia.mp4", "h.264 IA", length: "600.1", original: cut.name)
            #expect(PlayableFileSelector.videos(in: [cut, whole, small]).map(\.count) == [1, 2])
            #expect(PlayableFileSelector.videos(in: [whole, small]).map(\.count) == [1, 1])
            // The favorite is gone, and what is left is another video
            let other = archiveFile("Talk.mp4", "MPEG4", length: "60")
            #expect(VideoResolver.file(ofFavorite: cut.name, known: cut, in: [whole, other]) == nil)
            // Nobody knows how long it is
            #expect(PlayableFileSelector.videos(in: [archiveFile(cut.name, "MPEG4", length: nil), whole]).count == 2)
            // The same film once more
            #expect(PlayableFileSelector.videos(in: [archiveFile(cut.name, "MPEG4", length: "3605"), whole]).count == 1)
        }
    }

    @Test
    func resultDoesNotDependOnInputOrder() {
        let files = ArchiveItem.gasolineAge + ArchiveItem.bangers
            + [2, 10, 1].flatMap { [archiveFile("Part \($0).mpg", "MPEG2"), archiveFile("Part \($0).mp4", "h.264", original: "Part \($0).mpg")] }
        let expected = PlayableFileSelector.selectFiles(from: files).map(\.name)
        #expect(expected == ["Bangers & Mash - Voodoo Elvis - 1080p.ia.mp4", "GasolineAge.mp4", "Part 1.mp4", "Part 2.mp4", "Part 10.mp4"])
        for _ in 0..<30 {
            #expect(PlayableFileSelector.selectFiles(from: files.shuffled()).map(\.name) == expected)
        }
    }

    @Test
    func hugeOriginal_isTheLastChoiceButStillAChoice() {
        let huge = archiveFile("Film.mp4", "MPEG4", size: 3_000_000_000, length: "600")
        let small = archiveFile("Film_512kb.mp4", "512Kb MPEG4", size: 40_000_000, length: "600", original: "Film.mp4")
        #expect(PlayableFileSelector.selectFiles(from: [huge, small]).map(\.name) == ["Film_512kb.mp4"])
        #expect(PlayableFileSelector.selectFiles(from: [huge]).map(\.name) == ["Film.mp4"])
    }

    @Test
    func emptyAndCutShortCopies_areAvoided() {
        let original = archiveFile("Film.mp4", "MPEG4", size: 60_000_000, length: "600")
        let empty = archiveFile("Film.ia.mp4", "h.264 IA", size: 0, length: "600", original: "Film.mp4")
        let short = archiveFile("Film.ia.mp4", "h.264 IA", size: 4_000_000, length: "60", original: "Film.mp4")
        #expect(PlayableFileSelector.selectFiles(from: [original, empty]).map(\.name) == ["Film.mp4"])
        #expect(PlayableFileSelector.copies(of: "Film.mp4", in: [original, short]).map(\.name) == ["Film.mp4", "Film.ia.mp4"])
    }

    @Test
    func copies_holdOnlyTheSameVideo() {
        let files = ArchiveItem.gasolineAge + ArchiveItem.bangers
        #expect(PlayableFileSelector.copies(of: "GasolineAge.mp4", in: files).map(\.name) == ["GasolineAge.mp4", "GasolineAge.m4v"])
        #expect(PlayableFileSelector.copies(of: "nothing.mp4", in: files).isEmpty)
    }

    @Test(arguments: [("1724.14", 1724.14), ("4:05", 245.0), ("1:02:03", 3723), ("0", nil), ("", nil), ("abc", nil), ("1:2:3:4", nil)] as [(String, Double?)])
    func duration_readsEveryArchiveFormat(length: String, expected: Double?) {
        #expect(archiveFile("a.mp4", "h.264", length: length).duration == expected)
    }

    @Test
    func fileCount_usesTheSameGrouping() {
        #expect(PlayableFileSelector.selectFiles(from: ArchiveItem.gasolineAge + ArchiveItem.bangers).count == 2)
    }
}

struct ArchiveAddressTests {
    private func metadata(server: String?, dir: String?) -> ArchiveMetadata {
        ArchiveMetadata(files: [], metadata: nil, server: server, dir: dir)
    }

    @Test
    func names_areEscaped() {
        let address = { ArchiveAddress.download(identifier: "item", file: $0)?.absoluteString }
        #expect(address("Edition #1.mp4") == "https://archive.org/download/item/Edition%20%231.mp4")
        #expect(address("What?.mp4") == "https://archive.org/download/item/What%3F.mp4")
        #expect(address("100%.mp4") == "https://archive.org/download/item/100%25.mp4")
        #expect(address("disc 1/a+b&c.mp4") == "https://archive.org/download/item/disc%201/a%2Bb%26c.mp4")
        #expect(address("Köln.mp4") == "https://archive.org/download/item/K%C3%B6ln.mp4")
        #expect(address("") == nil)
    }

    @Test
    func direct_usesServerAndFolder() {
        let good = metadata(server: "dn800302.us.archive.org", dir: "/0/items/GasolineAge")
        #expect(ArchiveAddress.direct(metadata: good, file: "a #1.mp4")?.absoluteString
                == "https://dn800302.us.archive.org/0/items/GasolineAge/a%20%231.mp4")
    }

    @Test
    func direct_isNilForMissingOrForeignServers() {
        for (server, dir) in [(nil, "/0/items/a"), ("ia1.us.archive.org", nil), ("ia1.us.archive.org", ""), ("ia1.us.archive.org", "0/items"),
                              ("example.com", "/0/items/a"), ("archive.org.example.com", "/0/items/a"),
                              ("example.com/archive.org", "/0/a"), ("user@archive.org", "/0/a")] as [(String?, String?)] {
            #expect(ArchiveAddress.direct(metadata: metadata(server: server, dir: dir), file: "a.mp4") == nil)
        }
    }

    @Test
    func allDirect_listsEveryServerOnce_andOnlyArchiveHosts() {
        var item = metadata(server: "dn1.us.archive.org", dir: "/0/items/a")
        #expect(ArchiveAddress.allDirect(metadata: item, file: "a.mp4").count == 1)
        item.alternates = .init(workable: [.init(server: "dn1.us.archive.org", dir: "/0/items/a"),
                                           .init(server: "example.com", dir: "/0/items/a"),
                                           .init(server: "dn7.ca.archive.org", dir: "/5/items/a")])
        #expect(ArchiveAddress.allDirect(metadata: item, file: "a 1.mp4").map(\.absoluteString)
                == ["https://dn1.us.archive.org/0/items/a/a%201.mp4", "https://dn7.ca.archive.org/5/items/a/a%201.mp4"])
    }

    @Test
    func cookie_goesOnlyToArchiveHostsOverHTTPS() throws {
        for address in ["https://archive.org/download/a/a.mp4", "https://dn800302.us.archive.org/0/items/a/a.mp4"] {
            let url = try #require(URL(string: address))
            #expect(ArchiveAddress.headers(for: url, cookie: "session") == ["Cookie": "session"])
            #expect(ArchiveAddress.headers(for: url, cookie: "").isEmpty)
            #expect(ArchiveAddress.headers(for: url, cookie: nil).isEmpty)
        }
        for address in ["http://archive.org/a.mp4", "https://example.com/a.mp4", "https://notarchive.org/a.mp4", "https://archive.org.example.com/a.mp4"] {
            let url = try #require(URL(string: address))
            #expect(ArchiveAddress.headers(for: url, cookie: "session").isEmpty)
        }
    }

    @Test
    func fileName_survivesTheRoundTrip() throws {
        for name in ["Edition #1.mp4", "What?.mp4", "100%.mp4", "disc 1/a+b&c.mp4", "Köln.mp4"] {
            let url = try #require(ArchiveAddress.download(identifier: "item", file: name))
            #expect(ArchiveAddress.fileName(inDownloadURL: url, identifier: "item") == name)
        }
        // How older versions of the app stored it
        let old = try #require(URL(string: "https://archive.org/download/item/Edition#1.mp4"))
        #expect(ArchiveAddress.fileName(inDownloadURL: old, identifier: "item") == "Edition#1.mp4")
    }
}

struct MetadataAnswerTests {
    private func decode(_ json: String) throws -> ArchiveMetadata { try ArchiveService.decodeMetadata(Data(json.utf8)) }

    @Test
    func removedItem_isToldFromAnEmptyAnswer() {
        for dark in ["true", #""true""#] {
            #expect(throws: PlaybackFailure.itemIsDark) {
                try decode(#"{"created":1,"d1":"ia1.us.archive.org","dir":"/1/items/a","is_dark":\#(dark)}"#)
            }
        }
        // A service in trouble answers like that too
        for json in ["{}", #"{"created":1,"is_dark":false}"#] { #expect(throws: PlaybackFailure.itemMissing) { try decode(json) } }
    }

    @Test
    func unreadableAnswers_areNotTakenForRemovedItems() {
        for json in ["", "<html>Busy</html>", #"{"files":[{"size":"1"}]}"#, #"{"error":"try again"}"#] {
            let error = #expect(throws: (any Error).self) { try decode(json) }
            #expect(PlaybackFailure(error).subject == .trouble, "\(json)")
        }
    }

    /// The queue asks again without limit after a bad answer. It counts the others as evidence against the item.
    @Test
    func answersOfAServerInTrouble_areNoEvidenceAgainstTheItem() {
        for json in ["", "<html>Busy</html>", "[]", "null", #"{"error":"try again"}"#, #"{"files":[{"name":"a.mp4","#] {
            #expect(throws: PlaybackFailure.badAnswer, "\(json)") { try decode(json) }
        }
        let error = #expect(throws: (any Error).self) { try decode(#"{"files":[{"size":"1"}]}"#) }
        #expect(PlaybackFailure(error) == .unknown("unreadable"))
    }

    @Test
    func otherServers_areRead_andNeverMakeAnItemUnplayable() throws {
        let item = #"{"server":"ia1.us.archive.org","dir":"/1/items/a","files":[],"alternate_locations":"#
        let good = try decode(item + #"{"servers":[],"workable":[{"server":"dn7.ca.archive.org","dir":"/0/items/a"}]}}"#)
        #expect(good.alternates?.workable == [.init(server: "dn7.ca.archive.org", dir: "/0/items/a")])
        for odd in ["[]", "null", #""none""#, #"{"workable":{}}"#, #"{"workable":[{"server":1}]}"#] {
            #expect(try decode(item + odd + "}").alternates?.workable.isEmpty ?? true, "\(odd)")
        }
    }

    @Test
    func replacementMarks_areRead_andNeverMakeAnItemUnreadable() throws {
        let json = #"{"files":[{"name":"a.mp4","mtime":"1670666998","sha1":"2691659a","source":"derivative"},"#
            + #"{"name":"b.mp4","mtime":1670666998,"sha1":["x"],"source":null},{"name":"c.mp4"}]}"#
        let files = try ArchiveService.decodeMetadata(Data(json.utf8)).files
        #expect(files.map(\.mtime?.value) == ["1670666998", nil, nil])
        #expect(files.map(\.sha1?.value) == ["2691659a", nil, nil])
        #expect(files.map(\.source?.value) == ["derivative", nil, nil])
        // As favorites store it
        #expect(try JSONDecoder().decode([ArchiveFile].self, from: JSONEncoder().encode(files)).first == files.first)
    }

    @Test
    func repeatedFields_doNotMakeAnItemUnplayable() throws {
        let metadata = try decode(#"{"server":"ia1.us.archive.org","dir":"/1/items/a","files":[{"name":"a.mp4","format":"h.264","original":"a.avi"}],"metadata":{"identifier":"a","title":["One","Two"],"description":["x","y"]}}"#)
        #expect(metadata.metadata?.title == "One\nTwo")
        #expect(metadata.server == "ia1.us.archive.org")
        #expect(metadata.files.first?.original == "a.avi")
    }
}

/// Files that the metadata already shows to be of no use. Lengths and sizes of real items.
struct FileOfNoUseTests {
    /// The upload promises 888 s, but holds the 144 s that its copy has. The larger one used to be chosen.
    @Test
    func uploadThatBrokeOff_goesBehindItsShorterCopy() {
        let robotics = [
            archiveFile("lets_talk_robotics_1998.mp4", "MPEG4", size: 35_841_428, length: "887.65"),
            archiveFile("lets_talk_robotics_1998_512kb.mp4", "512Kb MPEG4", size: 11_526_636, length: "144.37",
                        original: "lets_talk_robotics_1998.mp4"),
        ]
        #expect(PlayableFileSelector.copies(of: robotics[0].name, in: robotics).map(\.name)
                == ["lets_talk_robotics_1998_512kb.mp4", "lets_talk_robotics_1998.mp4"])
        #expect(PlayableFileSelector.selectFiles(from: ArchiveItem.oilIndustry).map(\.name) == ["EvolutionOfTheOilIndustry.mp4"])
        #expect(PlayableFileSelector.selectFiles(from: [robotics[0]]).count == 1, "better than nothing")
    }

    /// `WTXF_20141010_210000_FOX_29_News_at_Five`, like most TV recordings: every server answers 401 or 403.
    @Test(arguments: [#""true""#, "true"])
    func privateFiles_areNotOffered(mark: String) throws {
        let json = #"{"files":[{"name":"news.mp4","format":"h.264","size":"100","length":"60","private":"# + mark + "}]}"
        let files = try ArchiveService.decodeMetadata(Data(json.utf8)).files
        #expect(files.count == 1 && PlayableFileSelector.selectFiles(from: files).isEmpty)
    }

    /// Only the upload of `youtube-2pudyiPBqvI` is private. And an odd mark must not make an item unreadable.
    @Test
    func publicCopies_ofPrivateFiles_stillPlay() throws {
        let json = #"{"files":[{"name":"a.mkv","format":"Matroska","private":"true"},"#
            + #"{"name":"a.mp4","format":"h.264","original":"a.mkv"},{"name":"b.mp4","format":"h.264","private":{"x":1}}]}"#
        let files = try ArchiveService.decodeMetadata(Data(json.utf8)).files
        #expect(PlayableFileSelector.selectFiles(from: files).map(\.name) == ["a.mp4", "b.mp4"])
    }
}
