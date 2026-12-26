//
//  MediaHead.swift
//  LostArchiveTV
//

import Foundation

/// The first bytes of a file, and what they say about containers other than MP4. Names and format words are not asked: half of the
/// rare kinds in the Archive have a wrong one.
struct MediaHead {
    let bytes: [UInt8]
    let data: Data

    init(_ data: Data) {
        self.data = Data(data)
        bytes = [UInt8](data)
    }

    func has(_ text: String, at place: Int) -> Bool { has(Array(text.utf8), at: place) }

    func has(_ wanted: [UInt8], at place: Int) -> Bool {
        place >= 0 && place + wanted.count <= bytes.count && zip(wanted, bytes[place...]).allSatisfy { $0 == $1 }
    }

    /// Zero behind the end. Whoever reads far checks the place first.
    func byte(_ place: Int) -> Int { bytes.indices.contains(place) ? Int(bytes[place]) : 0 }
    func big(_ place: Int, _ width: Int) -> Int { (0..<width).reduce(0) { $0 << 8 | byte(place + $1) } }
    func little(_ place: Int, _ width: Int) -> Int { (0..<width).reversed().reduce(0) { $0 << 8 | byte(place + $1) } }

    func text(_ place: Int, _ count: Int) -> String {
        guard place >= 0, place + count <= bytes.count else { return "" }
        return String(decoding: bytes[place..<place + count].filter { $0 >= 32 && $0 < 127 }, as: UTF8.self)
    }

    func find(_ wanted: [UInt8], from start: Int = 0) -> Int? {
        guard start < data.count else { return nil }
        return data.range(of: Data(wanted), in: start..<data.count)?.lowerBound
    }

    // MARK: - Containers

    /// The boxes with which MP4 and QuickTime files begin.
    var isMP4: Bool {
        guard big(0, 4) >= 8 || big(0, 4) <= 1 else { return false }
        return ["ftyp", "moov", "mdat", "wide", "free", "skip", "pnot", "styp"].contains(text(4, 4))
    }

    var isWebPage: Bool {
        let start = String(decoding: bytes.prefix(512), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return start.hasPrefix("<") && ["<html", "<!doctype html", "<head", "<?xml"].contains { start.contains($0) }
    }

    var isZero: Bool { !bytes.contains { $0 != 0 } }

    /// What the bytes themselves show. Nil for MP4, for damage, and for what nobody here knows.
    var kind: MediaKind? {
        if has([0x1A, 0x45, 0xDF, 0xA3], at: 0) { return matroska }
        if has("RIFF", at: 0), has("AVI ", at: 8) { return avi }
        if has([0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11], at: 0) { return windowsMedia }
        if has("FLV", at: 0) { return flash }
        if has("OggS", at: 0) { return ogg }
        if has(".RMF", at: 0) { return realMedia }
        if let disc { return disc }
        if has([0, 0, 1, 0xBA], at: 0) || has([0, 0, 1, 0xB3], at: 0) { return program }
        return transport
    }

    func kind(_ container: MediaKind.Container, _ picture: MediaKind.Picture?, _ sound: [String]) -> MediaKind {
        MediaKind(container: container, level: .firstBytes, picture: picture, sound: sound)
    }
}
