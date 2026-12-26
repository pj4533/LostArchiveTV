//
//  MediaHead+Containers.swift
//  LostArchiveTV
//

import Foundation

/// Only what decides about playing: which codecs are inside. Everything else is for the packager.
extension MediaHead {
    // MARK: - Matroska and WebM

    var matroska: MediaKind {
        var picture: MediaKind.Picture?, sound: [String] = []
        for track in tracksOfMatroska() {
            let codec = track.text(0x86) ?? ""
            if track.number(0x83) == 1, picture == nil {
                let size = track.children(0xE0)
                picture = Self.picture(codec, private: track.data(0x63A2), width: size?.number(0xB0) ?? 0, height: size?.number(0xBA) ?? 0)
                if size?.number(0x9A) == 1 { picture?.isInterlaced = true }
            } else if track.number(0x83) == 2 {
                sound.append(Self.sound(codec, private: track.data(0x63A2)))
            }
        }
        return kind(.matroska, picture, sound)
    }

    private func tracksOfMatroska() -> [Elements] {
        let file = Elements(self, 0..<bytes.count)
        // Tags or fonts can lie in front of the tracks, so far that these bytes do not reach them
        guard let segment = file.places.first(where: { $0.id == 0x1853_8067 }),
              let tracks = Elements(self, segment.body).places.first(where: { $0.id == 0x1654_AE6B }) else { return [] }
        return Elements(self, tracks.body).places.filter { $0.id == 0xAE }.map { Elements(self, $0.body) }
    }

    private static func picture(_ codec: String, private config: Data?, width: Int, height: Int) -> MediaKind.Picture {
        if codec == "V_MS/VFW/FOURCC" { return .windows(config.map { MediaHead($0).text(16, 4) } ?? "", width: width, height: height) }
        let names = ["V_MPEG4/ISO/AVC": "avc1", "V_MPEGH/ISO/HEVC": "hvc1", "V_AV1": "av01", "V_VP8": "vp08", "V_VP9": "vp09", "V_THEORA": "theora",
                     "V_MPEG4/ISO/ASP": "mp4v.20", "V_MPEG4/ISO/SP": "mp4v.20", "V_MPEG4/ISO/AP": "mp4v.20", "V_MPEG4/MS/V3": "msmpeg4",
                     "V_MPEG2": "mp4v.61", "V_MPEG1": "mp4v.6a", "V_MJPEG": "jpeg"]
        var picture = MediaKind.Picture(names[codec] ?? codec, tag: codec, width: width, height: height)
        if let config {
            switch picture.format {
            case "avc1": picture.readAVC(config)
            case "hvc1": picture.readHEVC(config)
            case "av01": picture.readAV1(config)
            default: break
            }
        }
        return picture
    }

    private static func sound(_ codec: String, private config: Data?) -> String {
        if codec == "A_MS/ACM" { return windowsSound(config.map { MediaHead($0).little(0, 2) } ?? 0) }
        if codec.hasPrefix("A_AAC") { return "mp4a.40.2" }
        if codec.hasPrefix("A_PCM") { return "pcm" }
        if codec.hasPrefix("A_DTS") { return "dts" }
        return ["A_AC3": "ac-3", "A_EAC3": "ec-3", "A_OPUS": "Opus", "A_VORBIS": "vorbis", "A_MPEG/L3": ".mp3", "A_MPEG/L2": "mp2", "A_FLAC": "fLaC",
                "A_ALAC": "alac"][codec] ?? codec
    }

    /// The elements inside a part of a Matroska file.
    private struct Elements {
        let head: MediaHead
        private(set) var places: [(id: Int, body: Range<Int>)] = []

        init(_ head: MediaHead, _ range: Range<Int>) {
            self.head = head
            var place = range.lowerBound
            while place < range.upperBound, places.count < 1000 {
                let first = head.bytes[place], width = first.leadingZeroBitCount + 1
                guard width <= 4, place + width < range.upperBound else { break }
                let id = head.big(place, width), at = place + width
                let sizeWidth = head.bytes[at].leadingZeroBitCount + 1
                guard sizeWidth <= 8, at + sizeWidth <= range.upperBound else { break }
                let mask = (1 << (7 * sizeWidth)) - 1, size = head.big(at, sizeWidth) & mask, start = at + sizeWidth
                // All bits set: as long as what is around it. The same for what does not end within these bytes.
                let end = size == mask || size > range.upperBound - start ? range.upperBound : start + size
                places.append((id, start..<end))
                place = end
            }
        }

        private func body(_ id: Int) -> Range<Int>? { places.first { $0.id == id }?.body }
        func number(_ id: Int) -> Int? { body(id).flatMap { $0.count <= 7 ? head.big($0.lowerBound, $0.count) : nil } }
        func text(_ id: Int) -> String? { body(id).map { head.text($0.lowerBound, $0.count) } }
        func data(_ id: Int) -> Data? { body(id).map { head.data.subdata(in: $0) } }
        func children(_ id: Int) -> Elements? { body(id).map { Elements(head, $0) } }
    }

    // MARK: - AVI and Windows Media

    var avi: MediaKind {
        var picture: MediaKind.Picture?, sound: [String] = [], place = 0
        while let at = find(Array("strh".utf8), from: place) {
            place = at + 8 + little(at + 4, 4)
            guard let format = find(Array("strf".utf8), from: min(place, bytes.count)), format - place < 1024 else { break }
            switch text(at + 8, 4) {
            case "vids" where picture == nil:
                // The word in the second header names the decoder that the writer had in mind, and is the better known one
                let code = text(format + 24, 4)
                picture = .windows(code.isEmpty ? text(at + 12, 4) : code, width: little(format + 12, 4), height: abs(little(format + 16, 4)))
            case "auds": sound.append(Self.windowsSound(little(format + 8, 2)))
            default: break
            }
            place = format
        }
        return kind(.avi, picture, sound)
    }

    var windowsMedia: MediaKind {
        let stream: [UInt8] = [0x91, 0x07, 0xDC, 0xB7, 0xB7, 0xA9, 0xCF, 0x11, 0x8E, 0xE6, 0x00, 0xC0, 0x0C, 0x20, 0x53, 0x65]
        var pictures: [MediaKind.Picture] = [], sound: [String] = [], place = 0
        while let at = find(stream, from: place) {
            place = at + 16
            // The kind of stream, then 54 bytes further on what is special for the kind
            let special = at + 78
            if has([0xC0, 0xEF, 0x19, 0xBC], at: at + 24) {
                pictures.append(.windows(text(special + 27, 4), width: little(special, 4), height: little(special + 4, 4)))
            } else if has([0x40, 0x9E, 0x69, 0xF8], at: at + 24) {
                sound.append(Self.windowsSound(little(special, 2)))
            }
        }
        // A cover is a stream of its own with one picture
        return kind(.windowsMedia, pictures.first { $0.format != "jpeg" } ?? pictures.first, sound)
    }

    private static func windowsSound(_ number: Int) -> String {
        switch number {
        case 0x55: ".mp3"
        case 0x50: "mp2"
        case 0x2000: "ac-3"
        case 0x2001: "dts"
        case 0xFF, 0x1600, 0x1610: "mp4a.40.2"
        case 1, 3: "pcm"
        case 6: "alaw"
        case 7: "ulaw"
        case 0x160...0x163: "wma"
        default: "wav.\(String(number, radix: 16))"
        }
    }

    // MARK: - Flash

    var flash: MediaKind {
        var picture: MediaKind.Picture?, sound: [String] = [], place = max(9, big(5, 4)) + 4
        while place + 16 < bytes.count, picture == nil || sound.isEmpty {
            let type = byte(place) & 31, body = place + 11, first = byte(body), length = big(place + 1, 3)
            if type == 9, picture == nil, length > 0 {
                picture = flashPicture(body, first, length)
            } else if type == 8, sound.isEmpty, length > 0 {
                sound = [[2: ".mp3", 14: ".mp3", 10: "mp4a.40.2", 7: "alaw", 8: "ulaw", 0: "pcm", 3: "pcm", 11: "speex"][first >> 4] ?? "flash.\(first >> 4)"]
            } else if ![8, 9, 18].contains(type) {
                break
            }
            place = body + length + 4
        }
        return kind(.flash, picture, sound)
    }

    private func flashPicture(_ body: Int, _ first: Int, _ length: Int) -> MediaKind.Picture {
        // Newer files write out the name of the codec
        if first & 0x80 != 0 { return .windows(text(body + 1, 4), width: 0, height: 0) }
        var picture = MediaKind.Picture([2: "flv1", 3: "flashsv", 4: "vp6", 5: "vp6", 6: "flashsv", 7: "avc1"][first & 15] ?? "flash.\(first & 15)")
        if first & 15 == 7, byte(body + 1) == 0, body + length <= bytes.count, length > 5 { picture.readAVC(data.subdata(in: body + 5..<body + length)) }
        return picture
    }

    // MARK: - Ogg and RealMedia

    var ogg: MediaKind {
        var picture: MediaKind.Picture?, sound: [String] = [], place = 0
        // Every stream begins with a page of its own, before any other page
        while has("OggS", at: place), byte(place + 5) & 2 != 0 {
            let count = byte(place + 26), start = place + 27 + count
            if has([0x80] + Array("theora".utf8), at: start) {
                picture = picture ?? .init("theora", width: big(start + 14, 3), height: big(start + 17, 3))
            } else if has([1] + Array("video".utf8), at: start) {
                picture = picture ?? .windows(text(start + 9, 4), width: little(start + 45, 4), height: little(start + 49, 4))
            } else if has("BBCD", at: start) {
                picture = picture ?? .init("dirac")
            } else if has([1] + Array("vorbis".utf8), at: start) {
                sound.append("vorbis")
            } else if has("OpusHead", at: start) {
                sound.append("Opus")
            } else if has([0x7F] + Array("FLAC".utf8), at: start) {
                sound.append("fLaC")
            } else if has("Speex", at: start) {
                sound.append("speex")
            }
            place = start + (0..<count).reduce(0) { $0 + byte(place + 27 + $1) }
        }
        return kind(.ogg, picture, sound)
    }

    var realMedia: MediaKind {
        var picture: MediaKind.Picture?
        if let at = find(Array("VIDORV".utf8)) {
            picture = .init(text(at + 4, 4).lowercased(), width: big(at + 8, 2), height: big(at + 10, 2))
        }
        // The word for the codec stands somewhere in the header, whose form changed with every version
        let words = ["cook", "sipr", "atrc", "28_8", "14_4", "dnet", "raac", "racp"]
        let sound = find([0x2E, 0x72, 0x61, 0xFD]).map { at -> [String] in
            let near = String(decoding: bytes[at..<min(bytes.count, at + 160)], as: UTF8.self)
            // The first version has no such word. It only knows one codec
            return [words.first { near.contains($0) } ?? "14_4"]
        }
        return kind(.realMedia, picture, sound ?? [])
    }

    // MARK: - Disc images

    /// ISO 9660 or UDF. In front of its table of contents a disc has 16 empty sectors.
    var disc: MediaKind? {
        // Sectors of 2048 bytes, or whole ones of 2352 with 16 or 24 bytes in front of the content
        for start in [32_768, 16 * 2352 + 16, 16 * 2352 + 24] where ["CD001", "BEA01", "NSR02", "NSR03"].contains(text(start + 1, 5)) {
            var kind = kind(.discImage, nil, [])
            let system = text(start + 8, 32)
            if system.hasPrefix("PSP") || system.hasPrefix("UMD") { kind.findings.insert(.pspDisc) }
            return kind
        }
        return nil
    }
}
