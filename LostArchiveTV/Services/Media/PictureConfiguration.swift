//
//  PictureConfiguration.swift
//  LostArchiveTV
//

import Foundation

/// Reads what a codec says about its own pictures: profile, colours, bits, fields. What cannot be read stays unknown.
extension MediaKind.Picture {
    /// The box `avcC`, which Matroska and Flash hold too.
    mutating func readAVC(_ config: Data) {
        let bytes = MP4Bytes(config)
        guard let profile = try? bytes.u8(1) else { return }
        self.profile = profile
        guard let count = try? bytes.u8(5) & 31, count > 0, let length = try? bytes.u16(6),
              let set = try? bytes.part(8..<8 + length) else { return }
        readAVCSet(set)
    }

    /// A sequence parameter set, with the byte that names it (H.264, 7.3.2.1.1).
    mutating func readAVCSet(_ set: Data) {
        guard let set = AVCSequence(set), set.chroma <= 3, set.depth <= 14 else { return }
        profile = set.profile
        chroma = set.chroma
        bitDepth = set.depth
        isLossless = set.isLossless
        isInterlaced = !set.framesOnly
        if width == 0 { (width, height) = (set.width, set.height) }
    }

    /// The box `hvcC`, which Matroska holds too.
    mutating func readHEVC(_ config: Data) {
        let bytes = MP4Bytes(config)
        guard let profile = try? bytes.u8(1) & 31, let chroma = try? bytes.u8(16) & 3, let depth = try? bytes.u8(17) & 7 else { return }
        self.profile = profile
        self.chroma = chroma
        bitDepth = depth + 8
    }

    /// The box `av1C`.
    mutating func readAV1(_ config: Data) {
        let bytes = MP4Bytes(config)
        guard let first = try? bytes.u8(1), let flags = try? bytes.u8(2) else { return }
        profile = first >> 5
        bitDepth = flags & 0x40 == 0 ? 8 : flags & 0x20 == 0 ? 10 : 12
        chroma = flags & 0x10 != 0 ? 0 : flags & 0x08 == 0 ? 3 : flags & 0x04 == 0 ? 2 : 1
    }

    /// The headers in front of MPEG-1 and MPEG-2 pictures, from the code `000001B3` on.
    static func mpeg(_ data: Data) -> Self? {
        let bytes = MP4Bytes(data)
        guard let size = try? bytes.u32(4) >> 8 else { return nil }
        var picture = Self("mp4v.6a", width: size >> 12, height: size & 0xFFF)
        // Only MPEG-2 has this extension, and it follows at once
        if let extra = data.range(of: Data([0, 0, 1, 0xB5])), let flags = try? bytes.u16(extra.upperBound - data.startIndex), flags >> 12 == 1 {
            picture.format = "mp4v.61"
            picture.tag = picture.format
            picture.isInterlaced = flags & 8 == 0
        }
        return picture
    }

    /// The four letters that AVI, Windows Media and others use for a codec.
    static func windows(_ code: String, width: Int, height: Int) -> Self {
        let format = switch code.uppercased() {
        case "H264", "X264", "AVC1", "DAVC": "avc1"
        case "HEVC", "H265", "HVC1", "HEV1": "hvc1"
        case "XVID", "DIVX", "DX50", "FMP4", "MP4V", "M4S2", "MP4S", "3IV2": "mp4v.20"
        case "DIV3", "DIV4", "MP41", "MP42", "MP43", "COL1", "AP41": "msmpeg4"
        case "DVSD", "DV25", "DVHD", "DVSL", "CDVC": "dv"
        case "MJPG": "jpeg"
        case "MPG1", "MPEG": "mp4v.6a"
        case "MPG2": "mp4v.61"
        case "AV01": "av01"
        case "VP80": "vp08"
        case "VP90": "vp09"
        default: code.lowercased()
        }
        return Self(format, tag: code, width: width, height: height)
    }
}
