//
//  TestClipTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

struct TestClipTests {
    /// Xcode decides by the extension what to do with a file. One it does not copy would fail only where it is used.
    @Test(arguments: [
        "av1-fragments.mp4", "avi-xvid.avi", "dvd-image.iso", "end-only.mov", "flv-h263.flv", "flv-h264.flv", "flv-vp6.flv",
        "h264-10bit.mp4", "h264-avc3.mp4", "h264-interlaced.mp4", "h264-lossless.mp4", "hevc-hev1-opus.mp4",
        "mkv-h264.mkv", "mkv-late-ac3.mkv", "mkv-late-ac3-mpeg4.mkv", "mkv-he-aac.mkv", "ts-he-aac.m2ts", "mkv-late-eac3.mkv", "mov-cinepak.mov", "mov-h264.mov", "mov-mjpeg-ulaw.mov", "mov-tiff.mov", "mp3-in-mp4.mp4",
        "mpeg2-ps.mpg", "mpeg4-asp.mp4", "no-index.mp4", "prores.mov", "rm-rv10.rm", "slow-pictures.mp4",
        "start-overwritten.mov", "theora-ogv.ogv", "ts-as-mp4.mp4", "ts-hevc-latm.m2ts", "ts-keyframes-10s.mp4",
        "ts-late-aac.m2ts", "ts-late-ac3.m2ts", "ts-late-ac3-mpeg2.m2ts", "ts-late-mp2.m2ts", "ts-no-sound.m2ts",
        "vp9-webm.webm", "wmv2.wmv", "wrong-length.mp4",
    ])
    func everyClip_reachesTheTests(name: String) throws {
        let parts = name.split(separator: ".").map(String.init)
        let url = try QueueTestClips.file(parts[0], type: parts[1])
        #expect(try Data(contentsOf: url).count > 1000)
    }
}
