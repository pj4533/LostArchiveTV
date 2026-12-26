//
//  SampleEntry.swift
//  LostArchiveTV
//

import Foundation

/// The description of a track's pictures or sound (an entry of `stsd`), in the form in which AVPlayer takes it in fragments.
///
/// - `hev1` and `avc3` become `hvc1` and `avc1`. They only say that the parameter sets may also lie between the pictures. AVPlayer
///   shows nothing for them.
/// - MP3 in MP4 files is marked as a kind of AAC (`mp4a`), and AVPlayer is silent then. Under its QuickTime name `.mp3` it is heard.
/// - QuickTime wraps what a decoder needs to know about sound in further boxes. They are taken off.
struct SampleEntry: Equatable, Sendable {
    /// Names the codec in `CarriedFormats`: the tag, and for the tags `mp4a` and `mp4v`, which can mean many codecs, what is really
    /// inside. For example `avc1`, `mp4a.40.2` for ordinary AAC, or `mp4v.20.0` for the simple profile of MPEG-4 Part 2.
    let format: String
    /// The box as it goes into the header of the fragments.
    let box: Data
    /// Something has to be learned from the first sample, see `completed(from:)`.
    let isIncomplete: Bool
    /// How AAC says which channels it has. Only for that.
    let aacChannels: Int?
    /// So many seconds before its time AVPlayer plays this sound from fragments, although there is an edit list. HE-AAC that is named in
    /// the header: 962 samples, which its decoder needs for the upper half of the sound. MP3: 1058 samples, twice what its decoder needs
    /// to start, from the second fragment on. All others play in time.
    let isEarlyBy: Double

    private static let relabelled = ["hev1": "hvc1", "avc3": "avc1"]
    private static let pictureHeader = 86, soundHeader = 36

    /// - Parameter descriptions: the whole box `stsd` of a track. Its entries must all be the same.
    init(_ descriptions: Data, kind: MP4Track.Kind) throws {
        let list = MP4Bytes(descriptions), start = try list.u32(0) == 1 ? 24 : 16
        let entry = MP4Bytes(try list.part(start..<start + (try list.u32(start))))
        // A tool that edits a film can describe every piece of it anew. When nothing changes, one description will do.
        var next = start
        for _ in 0..<(try list.u32(start - 4)) {
            let length = try list.u32(next)
            guard length > 8, try list.part(next..<next + length) == entry.data else {
                throw MP4Error.unsupported("a track with several descriptions")
            }
            next += length
        }
        switch kind {
        case .picture: self = try Self.picture(entry)
        case .sound: self = try Self.sound(entry)
        case .other(let name): throw MP4Error.unsupported("a track of kind \(name)")
        }
    }

    private init(format: String, box: Data, isIncomplete: Bool = false, aacChannels: Int? = nil, isEarlyBy: Double = 0) {
        self.isEarlyBy = isEarlyBy
        self.aacChannels = aacChannels
        self.format = format
        self.box = box
        self.isIncomplete = isIncomplete
    }

    // MARK: - Pictures

    private static func picture(_ entry: MP4Bytes) throws -> SampleEntry {
        let tag = try entry.tag(4), name = relabelled[tag] ?? tag
        let parts = try children(of: entry, from: pictureHeader)
        // Some files end an entry with a few zeros, which are no box.
        let content = try entry.part(8..<pictureHeader) + parts.reduce(Data()) { $0 + $1.data }
        let box = MP4Build.box(name, content)
        switch name {
        case "avc1", "hvc1":
            let isAVC = name == "avc1"
            guard let config = parts.first(where: { $0.type == (isAVC ? "avcC" : "hvcC") }) else { throw MP4Error.damaged("\(tag) without a configuration") }
            let sets = try isAVC ? ParameterSets.hasAVC(config.body) : ParameterSets.hasHEVC(config.body)
            return SampleEntry(format: name, box: box, isIncomplete: !sets)
        case "mp4v":
            guard let config = parts.first(where: { $0.type == "esds" }) else { throw MP4Error.damaged("mp4v without a configuration") }
            let stream = try ElementaryStream(config.body)
            return SampleEntry(format: "mp4v.\(hex(stream.object))" + (stream.pictureProfile.map { ".\($0)" } ?? ""), box: box)
        default: return SampleEntry(format: name, box: box)
        }
    }

    /// The same description with what only the first sample can tell: the parameter sets, when they lie in front of the pictures, and
    /// whether sound marked as MP3 is not an older kind, which has the same mark.
    func completed(from sample: Data) throws -> SampleEntry {
        guard isIncomplete else { return self }
        if format == ".mp3" {
            let head = try MP4Bytes(sample).u16(0)
            guard head & 0xFFE0 == 0xFFE0, head >> 1 & 3 == 1 else { throw MP4Error.unsupported("sound marked as MP3 that is something else") }
            return SampleEntry(format: format, box: box, isEarlyBy: isEarlyBy)
        }
        let entry = MP4Bytes(box), isAVC = format == "avc1", type = isAVC ? "avcC" : "hvcC"
        let parts = try Self.children(of: entry, from: Self.pictureHeader).map { part in
            guard part.type == type else { return part.data }
            return MP4Build.box(type, try isAVC ? ParameterSets.completeAVC(part.body, from: sample) : ParameterSets.completeHEVC(part.body, from: sample))
        }
        return SampleEntry(format: format, box: MP4Build.box(format, try entry.part(8..<Self.pictureHeader) + parts.reduce(Data(), +)))
    }

    // MARK: - Sound

    private static func sound(_ entry: MP4Bytes) throws -> SampleEntry {
        let tag = try entry.tag(4), version = try entry.u16(16)
        let header = soundHeader + (version == 1 ? 16 : version == 2 ? 36 : 0)
        var parts = try children(of: entry, from: header), isWrapped = false
        if let wave = parts.first(where: { $0.type == "wave" }) {
            parts = try children(of: MP4Bytes(wave.data), from: 8) + parts.filter { $0.type != "wave" }
            isWrapped = true
        }
        var format = tag, channels: Int?, early = 0.0
        if tag == "mp4a" {
            guard let config = parts.first(where: { $0.type == "esds" }) else { throw MP4Error.damaged("mp4a without a configuration") }
            let stream = try ElementaryStream(config.body)
            if [0x69, 0x6B].contains(stream.object) {
                return SampleEntry(format: ".mp3", box: MP4Build.box(".mp3", try plainHeader(entry, version)), isIncomplete: true, isEarlyBy: try mp3IsEarlyBy(entry))
            }
            channels = stream.channels
            early = stream.upperHalfRate.map { 962 / Double($0) } ?? 0
            format += ".\(hex(stream.object))" + (stream.audioType.map { ".\($0)" } ?? "")
        }
        guard version > 0 || isWrapped else { return SampleEntry(format: format, box: entry.data, aacChannels: channels, isEarlyBy: early) }
        guard let config = parts.first(where: { ["esds", "dac3", "dec3", "alac", "dOps"].contains($0.type) }) else {
            // Nothing to be known about it, as with MP3
            guard tag == ".mp3" else { return SampleEntry(format: format, box: entry.data) }
            return SampleEntry(format: format, box: MP4Build.box(tag, try plainHeader(entry, version)), isEarlyBy: try mp3IsEarlyBy(entry))
        }
        return SampleEntry(format: format, box: MP4Build.box(tag, try plainHeader(entry, version) + config.data), aacChannels: channels, isEarlyBy: early)
    }

    private static func mp3IsEarlyBy(_ entry: MP4Bytes) throws -> Double {
        let rate = try entry.u16(32)
        return rate >= 8000 ? 1058 / Double(rate) : 0
    }

    /// The fields of an ordinary sound entry, from those of a QuickTime one.
    private static func plainHeader(_ entry: MP4Bytes, _ version: Int) throws -> Data {
        var channels = try entry.u16(24), rate = try entry.u32(32)
        if version == 2 {
            channels = try entry.u32(48)
            // Rates of more than 16 bits do not fit, and the configuration has the right one
            rate = Int(min(65_535, max(0, Double(bitPattern: UInt64(bitPattern: try entry.i64(40)))))) << 16
        }
        return Data(count: 6) + MP4Build.number(1, 2) + Data(count: 8) + MP4Build.number(channels, 2) + MP4Build.number(16, 2)
            + Data(count: 4) + MP4Build.number(rate, 4)
    }

    // MARK: - Boxes

    private struct Part {
        let type: String
        /// With its header.
        let data: Data
        var body: MP4Bytes { MP4Bytes(data.subdata(in: data.startIndex + 8..<data.endIndex)) }
    }

    private static func children(of box: MP4Bytes, from start: Int) throws -> [Part] {
        var found: [Part] = [], place = start
        while place <= box.count - 8 {
            let length = try box.u32(place)
            guard length >= 8, length <= box.count - place else { break }
            found.append(Part(type: try box.tag(place + 4), data: try box.part(place..<place + length)))
            place += length
        }
        return found
    }

    private static func hex(_ value: Int) -> String { String(format: "%02x", value) }
}

/// What `esds` says about a stream.
struct ElementaryStream: Equatable {
    /// The codec, for example 0x40 for AAC, 0x6B for MP3 and 0x20 for MPEG-4 Part 2.
    let object: Int
    /// The kind of AAC, for example 2 for the ordinary one.
    let audioType: Int?
    /// The number of its arrangement of channels, which up to 6 is how many there are. 0 when it is described elsewhere.
    let channels: Int?
    /// The profile of MPEG-4 Part 2: 0 for the simple one, 15 for the advanced simple one, which AVPlayer does not know.
    let pictureProfile: Int?
    /// The rate of HE-AAC, which is slow AAC with a description of the upper half of the sound, when the header says that it is that.
    let upperHalfRate: Int?

    init(_ body: MP4Bytes) throws {
        var place = 4
        func open(_ tag: Int) throws {
            guard try body.u8(place) == tag else { throw MP4Error.damaged("esds without descriptor \(tag)") }
            place += 1
            for _ in 0..<4 {
                defer { place += 1 }
                if try body.u8(place) < 128 { break }
            }
        }
        try open(3)
        let flags = try body.u8(place + 2)
        place += 3 + (flags & 0x80 != 0 ? 2 : 0) + (flags & 0x20 != 0 ? 2 : 0)
        if flags & 0x40 != 0 { place += 1 + (try body.u8(place)) }
        try open(4)
        object = try body.u8(place)
        place += 13
        guard object == 0x40 || object == 0x20 else {
            (audioType, channels, pictureProfile, upperHalfRate) = (nil, nil, nil, nil)
            return
        }
        // Without the decoder's configuration neither can be played
        try open(5)
        if object == 0x20 {
            let start = try body.part(place..<body.count).range(of: Data([0, 0, 1, 0xB0]))?.upperBound
            pictureProfile = try start.map { try body.u8(place + $0) >> 4 }
            (audioType, channels, upperHalfRate) = (nil, nil, nil)
        } else {
            let first = try body.u16(place), type = first >> 11
            audioType = type == 31 ? 32 + (first >> 5 & 63) : type
            // The rate comes between them, as a number of four bits. 15 means that it is written out.
            channels = type < 31 && first >> 7 & 15 != 15 ? first >> 3 & 15 : nil
            pictureProfile = nil
            upperHalfRate = Self.upperHalfRate(try body.part(place..<body.count))
        }
    }

    /// It is said in front (kinds 5 and 29), or behind the description of the slow half (11 bits that are 0x2B7).
    private static func upperHalfRate(_ configuration: Data) -> Int? {
        let bytes = [UInt8](configuration.prefix(8))
        func bits(_ from: Int, _ count: Int) -> Int {
            (from..<from + count).reduce(0) { $0 << 1 | ($1 / 8 < bytes.count ? Int(bytes[$1 / 8] >> (7 - $1 % 8)) & 1 : 0) }
        }
        let type = bits(0, 5), rates = [96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8000, 7350]
        let isFirst = type == 5 || type == 29, isBehind = type == 2 && bits(16, 11) == 0x2B7 && bits(27, 5) == 5 && bits(32, 1) == 1
        guard bits(5, 4) < 13, isFirst || isBehind else { return nil }
        let rate = bits(isFirst ? 13 : 33, 4)
        let written = bits(isFirst ? 17 : 37, 24)
        return rate < rates.count ? rates[rate] : rate == 15 && written >= 7350 ? written : nil
    }
}
