//
//  MediaHead+Streams.swift
//  LostArchiveTV
//

import Foundation

/// Broadcast containers. They have no header: what is inside is said again and again between the data, or has to be seen in the data.
extension MediaHead {
    // MARK: - Transport streams

    /// Where the first packet begins, and how long packets are.
    private var packets: (start: Int, length: Int)? {
        for (start, length) in [(0, 188), (4, 192)] where isPacket(start, length) { return (start, length) }
        // A recording can begin in the middle of a packet
        for start in 1..<188 where isPacket(start, 188) { return (start, 188) }
        return nil
    }

    private func isPacket(_ start: Int, _ length: Int) -> Bool {
        let count = min(5, (bytes.count - start) / length)
        return count >= 3 && (0..<count).allSatisfy { bytes[start + $0 * length] == 0x47 }
    }

    var transport: MediaKind? {
        guard let packets else { return nil }
        var parts: [Int: Data] = [:], starts: [Int: Int] = [:]
        for place in stride(from: packets.start, through: bytes.count - 188, by: packets.length) where bytes[place] == 0x47 {
            let id = big(place + 1, 2) & 0x1FFF, flags = byte(place + 3)
            let from = place + 4 + (flags & 0x20 != 0 ? 1 + byte(place + 4) : 0)
            guard flags & 0x10 != 0, from < place + 188 else { continue }
            // Only from the first beginning of something on
            if byte(place + 1) & 0x40 != 0 { starts[id, default: 0] += 1 }
            if starts[id] != nil { parts[id, default: Data()] += data[from..<place + 188] }
        }

        var streams: [(id: Int, name: String?)] = []
        if let programs = parts[0].map(MediaHead.init) {
            let table = 1 + programs.byte(0)
            // The first entry can lead to a list of channels instead of a programme
            let first = stride(from: table + 8, to: table + 24, by: 4).first { programs.big($0, 2) > 0 && programs.byte($0 + 2) & 0xE0 == 0xE0 }
            if let first, let list = parts[programs.big(first + 2, 2) & 0x1FFF] { streams = MediaHead(list).streamsOfProgramme }
        }
        // The tables can be seconds apart. Until then there is only the data.
        if streams.isEmpty { streams = parts.keys.sorted().filter { $0 > 0 }.map { ($0, nil) } }

        var picture: MediaKind.Picture?, sound: [String] = []
        for stream in streams {
            let content = MediaHead(parts[stream.id] ?? Data())
            let isPicture = stream.name.map { Self.pictures.contains($0) } ?? (content.has([0, 0, 1], at: 0) && content.byte(3) & 0xF0 == 0xE0)
            let isSound = stream.name != nil && !isPicture || content.has([0, 0, 1], at: 0) && (content.byte(3) & 0xE0 == 0xC0 || content.byte(3) == 0xBD)
            if isPicture, picture == nil {
                picture = content.seenPicture(stream.name)
            } else if isSound, let name = stream.name ?? content.seenSound {
                sound.append(name)
            }
        }
        var kind = kind(.transport, picture, sound)
        if packets.length == 192 { kind.findings.insert(.timedPackets) }
        return kind
    }

    private static let pictures: Set<String> = ["mp4v.6a", "mp4v.61", "mp4v.20", "avc1", "hvc1", "vc-1"]

    /// The table that lists the streams of a programme. Those that are neither picture nor sound are left out.
    private var streamsOfProgramme: [(id: Int, name: String?)] {
        let table = 1 + byte(0)
        guard byte(table) == 2 else { return [] }
        let end = min(bytes.count, table + 3 + (big(table + 1, 2) & 0xFFF) - 4)
        var place = table + 12 + (big(table + 10, 2) & 0xFFF), found: [(id: Int, name: String?)] = []
        while place + 5 <= end {
            let length = big(place + 3, 2) & 0xFFF
            let names = [0x01: "mp4v.6a", 0x02: "mp4v.61", 0x03: "mp2", 0x04: "mp2", 0x0F: "mp4a.40.2", 0x10: "mp4v.20", 0x11: "mp4a.latm", 0x1B: "avc1",
                         0x24: "hvc1", 0x81: "ac-3", 0x82: "dts", 0x87: "ec-3", 0xEA: "vc-1"]
            var name = names[byte(place)]
            if byte(place) == 6 { name = described(place + 5..<min(end, place + 5 + length)) }
            if let name { found.append((big(place + 1, 2) & 0x1FFF, name)) }
            place += 5 + length
        }
        return found
    }

    /// European stations name sound in the notes to a stream. Subtitles come this way too.
    private func described(_ range: Range<Int>) -> String? {
        var place = range.lowerBound
        while place + 2 <= range.upperBound {
            if let name = [0x6A: "ac-3", 0x7A: "ec-3", 0x7B: "dts", 0x7C: "mp4a.latm"][byte(place)] { return name }
            place += 2 + byte(place + 1)
        }
        return nil
    }

    // MARK: - Program streams

    var program: MediaKind {
        var picture: MediaKind.Picture?, sound: [String] = [], place = 0, stream = Data()
        if has([0, 0, 1, 0xB3], at: 0) { return kind(.mpegProgram, .mpeg(data), []) }
        while let at = find([0, 0, 1], from: place), at + 9 < bytes.count {
            let code = byte(at + 3)
            place = at + 4
            guard code >= 0xBC else { continue }
            let length = big(at + 4, 2)
            // Behind the times that stand in front of the content. MPEG-1 has another header there, which is short.
            let content = byte(at + 6) & 0xC0 == 0x80 ? at + 9 + byte(at + 8) : at + 6
            place = at + 6 + length
            let end = min(bytes.count, place)
            guard content < end else { continue }
            if code & 0xF0 == 0xE0 {
                stream += data[content..<end]
            } else if code & 0xE0 == 0xC0 {
                if !sound.contains("mp2") { sound.append("mp2") }
            } else if code == 0xBD {
                let name = switch byte(content) {
                case 0x80...0x87: "ac-3"
                case 0x88...0x8F: "dts"
                case 0xA0...0xA7: "pcm"
                default: ""
                }
                if !name.isEmpty, !sound.contains(name) { sound.append(name) }
            }
        }
        picture = MediaHead(stream).seenPicture(nil)
        return kind(.mpegProgram, picture, sound)
    }

    // MARK: - From the data itself

    /// - Parameter name: the codec, when a table says it.
    private func seenPicture(_ name: String?) -> MediaKind.Picture? {
        if name == nil || name == "mp4v.61" || name == "mp4v.6a", let at = find([0, 0, 1, 0xB3]) { return .mpeg(data.subdata(in: at..<bytes.count)) }
        var place = 0, votes = ["avc1": 0, "hvc1": 0], picture = name.map { MediaKind.Picture($0) }
        while let at = find([0, 0, 1], from: place), at + 5 < bytes.count {
            place = at + 3
            let first = byte(place), second = byte(place + 1)
            // The headers of the container itself have codes from BC on
            guard first < 0x80 else { continue }
            // HEVC names a unit in 16 bits, of which these are fixed. It begins each picture with 46 01, and H.264 with 09.
            if [0x40, 0x42, 0x44, 0x46].contains(first), second == 1 { votes["hvc1", default: 0] += 1 }
            if first == 9 || first == 0x67 || first == 0x27 || first == 0x68 || first == 0x28 { votes["avc1", default: 0] += 1 }
            if picture?.format ?? "avc1" == "avc1", first & 31 == 7 {
                var found = picture ?? .init("avc1")
                found.readAVCSet(data.subdata(in: place..<min(bytes.count, place + 256)))
                if found.profile != nil { picture = found }
            }
        }
        guard name == nil else { return picture }
        let best = votes.max { $0.value < $1.value }
        guard let best, best.value > 0 else { return nil }
        return best.key == picture?.format ? picture : .init(best.key)
    }

    private var seenSound: String? {
        let start = 9 + byte(8)
        if has([0x0B, 0x77], at: start) { return "ac-3" }
        let word = big(start, 2)
        if word & 0xFFF6 == 0xFFF0 { return "mp4a.40.2" }
        if word & 0xFFE0 == 0x56E0 { return "mp4a.latm" }
        return word & 0xFFE0 == 0xFFE0 ? "mp2" : nil
    }
}
