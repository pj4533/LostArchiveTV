//
//  MediaKind.swift
//  LostArchiveTV
//

import Foundation

/// What is known about a file. Kept on disk between launches by `KindCache`.
struct MediaKind: Codable, Equatable, Sendable {
    enum Container: String, Codable, Sendable {
        case mp4, quickTime, transport, matroska, avi, windowsMedia, flash, ogg, mpegProgram, discImage, realMedia, unknown
    }

    enum Level: Int, Codable, Comparable, Sendable {
        /// From the metadata. The container is a guess: names and format words are often wrong.
        case metadata
        /// From the first bytes, and from the index or the last bytes where needed.
        case firstBytes
        /// From the rows of the index too: `soundGap` and `keyframeGap`.
        case index

        static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var container: Container
    var level: Level
    var picture: Picture?
    /// The sound tracks that are switched on, named like `Picture.format`. Empty when the file has none, or none is known (level 0).
    var sound: [String] = []
    /// Nil when the metadata does not say.
    var fileBytes: Int64?
    /// Where the index of an MP4 or QuickTime file lies.
    var index: Range<Int64>?
    /// Bytes that the file promises behind its end.
    var missingAtEnd: Int64 = 0
    /// Bytes between the sound and the picture of the same moment.
    var soundGap: Int64?
    /// Longest time between two keyframes, in seconds.
    var keyframeGap: Double?
    var findings: Set<Finding> = []

    /// The index comes after the picture and the sound.
    var isIndexAtEnd: Bool { index.map { $0.lowerBound > (fileBytes ?? .max) / 2 } ?? false }

    struct Picture: Codable, Hashable, Sendable {
        /// The codec, under one name in every container: as in `CarriedFormats` where MP4 has a name for it, such as `avc1`,
        /// `mp4v.20.0` or `mp4v.61` (MPEG-2). Otherwise a short word, such as `theora`.
        var format: String
        /// The mark in the file, where it says something else, such as `hev1`.
        var tag: String
        /// As the codec counts them.
        var profile: Int?
        /// 0 grey, 1 for 4:2:0, 2 for 4:2:2, 3 for 4:4:4.
        var chroma: Int?
        var bitDepth: Int?
        var isLossless: Bool?
        var isInterlaced: Bool?
        var width = 0
        var height = 0

        init(_ format: String, tag: String? = nil, width: Int = 0, height: Int = 0) {
            self.format = format
            self.tag = tag ?? format
            self.width = width
            self.height = height
        }
    }
}

/// Something about a file that decides how it can be played, besides its container and codecs.
enum Finding: String, Codable, Sendable {
    /// The file promises more than it holds. What is there can be played.
    case brokenOff
    /// Only the end of an upload arrived: the index is there, and what it lists first is not.
    case endOnly
    /// A web page lies over the first bytes.
    case startOverwritten
    /// Picture and sound without the index that says what is where. Every box was looked at.
    case noIndex
    /// Nothing but zeros where the file begins, and no index at its end.
    case zerosAtStart
    /// Many small indexes between the data, in place of one.
    case fragmented
    /// An index in a form that only QuickTime reads.
    case compressedIndex
    /// Packets with 4 more bytes for a time, as cameras and disc recorders write them.
    case timedPackets
    /// A disc of the PlayStation Portable.
    case pspDisc
    /// A few bytes, or an index that was cut off with nothing else in the file. Every box was looked at.
    case nothingInside
}

extension MediaKind.Picture {
    /// Marks that AVPlayer shows as a black picture, although it knows the codec.
    var isRelabelled: Bool { tag == "hev1" || tag == "avc3" }

    var isProRes: Bool { ["apch", "apcn", "apcs", "apco", "ap4h", "ap4x"].contains(format) }

    /// MPEG-4 Part 2 with tools that AVPlayer does not know.
    var isAdvancedSimple: Bool { format == "mp4v.20.15" }

    /// Whether only a try can tell that this device decodes it, see `DeviceDecoders`. False also for what nobody expects it to decode.
    var needsTest: Bool {
        if isLossless == true { return true }
        switch format {
        case "avc1": return ![nil, 66, 77, 88, 100].contains(profile) || (chroma ?? 1) != 1 || (bitDepth ?? 8) != 8
        case "hvc1": return ![nil, 1, 2, 3].contains(profile) || (chroma ?? 1) != 1 || (bitDepth ?? 8) > 10
        case "av01": return true
        default: return isProRes
        }
    }
}
