import Foundation
import Testing
@testable import LATV

/// The library is not in git, so these tests are skipped in a copy that was built without it.
@Suite(.enabled(if: PackagerLibrary.isIncluded, "run scripts/packager/build.sh to test with the packager"))
struct PackagerLibraryTests {
    private func names(_ kind: String) throws -> Set<String> {
        let lines = try #require(PackagerLibrary.configuration).split(separator: "\n")
        let line = try #require(lines.first { $0.hasPrefix(kind + ":") })
        return Set(line.dropFirst(kind.count + 1).split { $0 == " " || $0 == "," }.map(String.init))
    }

    /// The app may only ship with FFmpeg under LGPL 2.1.
    @Test
    func library_isUnderLGPL() throws {
        let text = try #require(PackagerLibrary.configuration)

        #expect(text.contains("licence: LGPL version 2.1 or later"))
        for forbidden in ["enable-gpl", "enable-nonfree", "enable-version3", "libx264", "libx265"] {
            #expect(!text.contains(forbidden))
        }
    }

    /// The text goes into the app, so it must not tell where the library was built.
    @Test
    func library_namesNoFolderOfTheMac() throws {
        let text = try #require(PackagerLibrary.configuration)

        for folder in ["/Users/", "/private/", "/var/", "/Applications/", "/Volumes/"] {
            #expect(!text.contains(folder))
        }
    }

    /// Without these texts the app must not contain the library.
    @Test
    func app_carriesTheLicences() throws {
        let text = try #require(Acknowledgements.text(in: .main))

        #expect(text.contains("FFmpeg") && text.contains("dav1d"))
        #expect(text.contains("GNU LESSER GENERAL PUBLIC LICENSE\n                       Version 2.1, February 1999"))
        #expect(text.contains("END OF TERMS AND CONDITIONS"))
        #expect(text.contains("Copyright © 2018-2025, VideoLAN and dav1d authors"))
        // Where the source is, for a reader who has only the app
        #expect(text.contains("(https://github.com/pj4533/LostArchiveTV/blob/main/ThirdParty/sources.lock)"))
        #expect(!text.contains("](.."))
    }

    @Test
    func library_readsEveryKindOfFilm() throws {
        let readers = try names("readers")
        #expect(readers.isSuperset(of: ["mov", "mp4", "matroska", "webm", "avi", "asf", "flv", "ogg", "rm",
                                        "mpeg", "mpegts", "mpegvideo", "dv", "oma"]))

        let decoders = try names("decoders")
        #expect(decoders.isSuperset(of: ["h264", "hevc", "libdav1d", "vp8", "vp9", "theora", "mpeg1video", "mpeg2video",
                                         "mpeg4", "msmpeg4v2", "wmv1", "wmv2", "wmv3", "vc1", "flv", "vp6", "vp6f",
                                         "cinepak", "svq1", "svq3", "qtrle", "dvvideo", "mjpeg", "tiff", "prores",
                                         "rv10", "rv20", "rv30", "rv40"]))
        #expect(decoders.isSuperset(of: ["aac", "aac_latm", "ac3", "eac3", "dca", "mp2", "mp3", "vorbis", "opus", "wmav2",
                                         "cook", "sipr", "atrac3plus", "qdm2", "nellymoser", "pcm_mulaw", "adpcm_ima_qt"]))

        #expect(try names("encoders") == ["aac_at", "ac3", "eac3", "h264_videotoolbox"])
    }
}
