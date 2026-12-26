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
        var bits = Bits(set.dropFirst())
        let profile = bits.number(8)
        bits.skip(16)
        _ = bits.exp()
        var chroma = 1, depth = 8, isLossless = false
        if [44, 83, 86, 100, 110, 118, 122, 128, 134, 135, 138, 139, 244].contains(profile) {
            chroma = bits.exp()
            if chroma == 3 { bits.skip(1) }
            depth = bits.exp() + 8
            _ = bits.exp()
            isLossless = bits.flag()
            if bits.flag() {
                for list in 0..<(chroma == 3 ? 12 : 8) where bits.flag() { bits.skipScaling(list < 6 ? 16 : 64) }
            }
        }
        _ = bits.exp()
        switch bits.exp() {
        case 0: _ = bits.exp()
        case 1:
            bits.skip(1)
            _ = bits.exp()
            _ = bits.exp()
            for _ in 0..<min(255, bits.exp()) { _ = bits.exp() }
        default: break
        }
        _ = bits.exp()
        bits.skip(1)
        let width = (bits.exp() + 1) * 16, height = (bits.exp() + 1) * 16, framesOnly = bits.flag()
        guard !bits.isOver, chroma <= 3, depth <= 14 else { return }
        self.profile = profile
        self.chroma = chroma
        bitDepth = depth
        self.isLossless = isLossless
        isInterlaced = !framesOnly
        if self.width == 0 { (self.width, self.height) = (width, framesOnly ? height : height * 2) }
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

/// Reads single bits, and the numbers of variable length in H.264. Behind the end everything is zero, and `isOver` tells.
private struct Bits {
    private var bytes: [UInt8] = []
    private var place = 0
    private(set) var isOver = false

    init(_ data: Data) {
        var zeros = 0
        // Without the bytes that only keep a start code from appearing
        for byte in data.prefix(1024) {
            if zeros >= 2, byte == 3 {
                zeros = 0
                continue
            }
            zeros = byte == 0 ? zeros + 1 : 0
            bytes.append(byte)
        }
    }

    mutating func flag() -> Bool {
        guard place < bytes.count * 8 else {
            isOver = true
            return false
        }
        defer { place += 1 }
        return bytes[place / 8] >> (7 - UInt8(place % 8)) & 1 == 1
    }

    mutating func number(_ count: Int) -> Int { (0..<count).reduce(0) { value, _ in value << 1 | (flag() ? 1 : 0) } }

    mutating func skip(_ count: Int) { _ = number(count) }

    mutating func exp() -> Int {
        var zeros = 0
        while !flag() {
            zeros += 1
            // No number in these headers is that long
            guard zeros <= 32, !isOver else {
                isOver = true
                return 0
            }
        }
        return (1 << zeros) - 1 + number(zeros)
    }

    mutating func skipScaling(_ count: Int) {
        var last = 8, next = 8
        for _ in 0..<count {
            if next != 0 {
                let value = exp()
                next = (last + (value % 2 == 1 ? (value + 1) / 2 : -(value / 2))) & 255
            }
            if next != 0 { last = next }
        }
    }
}
