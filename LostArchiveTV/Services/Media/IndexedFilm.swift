//
//  IndexedFilm.swift
//  LostArchiveTV
//

import Foundation
import OSLog

/// An MP4 or QuickTime film that is open: what is in it, and how it is cut. Makes any fragment of it from the rows and the samples
/// that belong to it, wherever they lie in the file.
struct IndexedFilm: Sendable {
    let index: MP4Index
    let plan: FragmentPlan
    /// The header of all fragments.
    let header: Data
    let picture: MP4SampleReader
    let sound: MP4SampleReader?
    /// Reads pictures and sound. The index is read through `index.source`.
    private let content: any ByteRangeReader
    private let tracks: [FragmentWriter.Track]

    /// Ranges with less than this between them are read as one.
    private static let smallGap: Int64 = 65_536
    private static let mostReads = 4

    /// Throws `MP4Error` for a film that cannot be played this way. That says nothing about other ways.
    ///
    /// - Parameters:
    ///   - pictures, sounds: what may be carried, for the tests of that. The app takes the defaults.
    init(index: MP4Index, content: any ByteRangeReader, limits: FragmentPlan.Limits = FragmentPlan.Limits(),
         pictures: Set<String>? = CarriedFormats.pictures, sounds: Set<String>? = CarriedFormats.sounds) async throws {
        let (pictureTrack, soundTrack) = try Self.choose(index)
        async let pictureReader = index.reader(for: pictureTrack)
        let soundReader: MP4SampleReader?
        if let soundTrack { soundReader = try await index.reader(for: soundTrack) } else { soundReader = nil }
        let picture = try await pictureReader

        var pictureEntry = try SampleEntry(pictureTrack.descriptions, kind: .picture)
        if let pictures, !pictures.contains(pictureEntry.format) { throw MP4Error.unsupported("pictures of kind \(pictureEntry.format)") }
        var soundEntry = try soundTrack.map { try SampleEntry($0.descriptions, kind: .sound) }
        if let sounds, let soundEntry, !sounds.contains(soundEntry.format) { throw MP4Error.unsupported("sound of kind \(soundEntry.format)") }

        var cut = try Self.track(pictureTrack, picture)
        let first = cut.firstKeyframe
        guard let place = try await picture.places(of: first..<first + 1).first else { throw MP4Error.damaged("no pictures") }
        guard place.place >= 0, place.size > 0, place.place <= index.fileBytes - place.size else { throw MP4Error.cut("the first picture") }
        cut.offset = try await picture.samples(first..<first + 1).first?.offset ?? 0
        if pictureEntry.isIncomplete {
            pictureEntry = try pictureEntry.completed(from: try await content.exactly(place.place..<place.place + place.size))
        }
        if let entry = soundEntry, entry.isIncomplete, let place = try await soundReader?.places(of: 0..<1).first {
            guard place.place >= 0, place.size > 0, place.place <= index.fileBytes - place.size else { throw MP4Error.cut("the first sound") }
            soundEntry = try entry.completed(from: try await content.exactly(place.place..<place.place + place.size))
        }
        var plan = try FragmentPlan(picture: cut, sound: try soundTrack.flatMap { track in try soundReader.map { try Self.track(track, $0) } },
                                    bytes: Double(index.fileBytes - Int64(index.place.count)), limits: limits)

        var tracks = [FragmentWriter.Track(id: pictureTrack.id, isPicture: true, timescale: pictureTrack.timescale, entry: pictureEntry,
                                           header: pictureTrack.header, shift: plan.pictureShift)]
        if let soundTrack, let soundEntry {
            tracks.append(.init(id: soundTrack.id, isPicture: false, timescale: soundTrack.timescale, entry: soundEntry,
                                header: soundTrack.header, shift: plan.soundShift))
        }
        plan = try await Self.existing(plan, index, picture, soundReader)
        self.index = index
        self.plan = plan
        self.picture = picture
        self.content = content
        self.tracks = tracks
        sound = soundReader
        header = try FragmentWriter(tracks: tracks).header()
    }

    // MARK: - Opening

    /// The picture and the sound that AVPlayer would play from the file itself. More than one of a kind cannot be carried, and nothing
    /// may be left out without anybody noticing.
    private static func choose(_ index: MP4Index) throws -> (MP4Track, MP4Track?) {
        for track in index.unreadable {
            if case .other = track.kind { continue }
            throw track.error
        }
        func heard(_ kind: MP4Track.Kind) throws -> MP4Track? {
            let all = index.tracks.filter { $0.kind == kind && $0.sampleCount > 0 }
            // Tracks of the same group are alternatives, for example languages. The first is played.
            var groups: Set<Int> = []
            let played = all.filter(\.isEnabled).filter { $0.alternateGroup == 0 || groups.insert($0.alternateGroup).inserted }
            guard played.count <= 1 else { throw MP4Error.unsupported("\(played.count) tracks of the same kind at once") }
            // Some writers switch on nothing. AVPlayer plays such films all the same.
            return played.first ?? all.first
        }
        guard let picture = try heard(.picture) else { throw MP4Error.unsupported("no pictures") }
        return (picture, try heard(.sound))
    }

    private static func track(_ track: MP4Track, _ reader: MP4SampleReader) throws -> FragmentPlan.Track {
        guard case .single(let delay, let start, let length) = track.edits else { throw MP4Error.unsupported("a film with several edits") }
        return FragmentPlan.Track(timescale: track.timescale, times: reader.times, keyframes: reader.keyframes, delay: delay, start: start, length: length)
    }

    /// The plan without what an upload that broke off does not have. Only a place or two are looked at when the film is complete.
    private static func existing(_ plan: FragmentPlan, _ index: MP4Index, _ picture: MP4SampleReader, _ sound: MP4SampleReader?) async throws -> FragmentPlan {
        var isWhole = true
        for reader in [picture, sound].compactMap({ $0 }) where reader.track.chunks.count > 0 {
            let last = try await reader.chunks.places(reader.track.chunks.count - 1..<reader.track.chunks.count).first ?? 0
            if last >= index.fileBytes { isWhole = false }
        }
        guard !isWhole else { return plan }
        func exists(_ piece: FragmentPlan.Piece) async throws -> Bool {
            for (reader, samples) in [(picture, piece.pictures), (sound, piece.sound)] where !samples.isEmpty {
                guard let place = try await reader?.places(of: samples.upperBound - 1..<samples.upperBound).first else { continue }
                if place.place < 0 || place.place > index.fileBytes - place.size { return false }
            }
            return true
        }
        var low = 0, high = plan.pieces.count
        while low < high {
            let middle = (low + high) / 2
            if try await exists(plan.pieces[middle]) { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { throw MP4Error.cut("everything after the index") }
        Logger.network.notice("Of \(plan.pieces.count) fragments, \(low) are in the file")
        return plan.prefix(low)
    }

    // MARK: - Fragments

    /// The bytes of a fragment. The same for the same number, always.
    func fragment(_ number: Int) async throws -> Data {
        let piece = plan.pieces[number]
        async let sounds = sound?.samples(piece.sound) ?? []
        let pictures = try await picture.samples(piece.pictures)
        let samples = [pictures, try await sounds]
        var runs: [FragmentWriter.Run] = []
        for (track, samples) in zip(tracks, samples) {
            let times = track.isPicture ? picture.times : sound?.times, range = track.isPicture ? piece.pictures : piece.sound
            // A picture without bytes means that the one before stays. AVPlayer takes no such picture, so the one before lasts longer.
            let held = samples.filter { $0.size > 0 }
            if let missing = held.first(where: { !index.holds($0) }) { throw MP4Error.cut("sample \(missing.number) of track \(track.id)") }
            runs.append(FragmentWriter.Run(track: track, samples: held, end: times?.time(of: range.upperBound) ?? 0))
        }
        var data = try FragmentWriter.head(piece: number, runs: runs)
        try await append(runs.flatMap(\.samples), to: &data)
        return data
    }

    private struct Read: Sendable {
        var range: Range<Int64>
        var data = Data()
    }

    /// Adds the bytes of the samples in the order given, whatever their order in the file.
    private func append(_ samples: [MP4Sample], to data: inout Data) async throws {
        var reads: [Read] = []
        for sample in samples.sorted(by: { $0.place < $1.place }) {
            let end = sample.place + Int64(sample.size)
            if let last = reads.last, sample.place - last.range.upperBound < Self.smallGap {
                reads[reads.count - 1].range = last.range.lowerBound..<max(last.range.upperBound, end)
            } else {
                reads.append(Read(range: sample.place..<end))
            }
        }
        reads = try await load(reads)
        data.reserveCapacity(data.count + samples.reduce(0) { $0 + $1.size })
        let starts = reads.map(\.range.lowerBound)
        for sample in samples {
            let read = reads[starts.countUpTo(sample.place) - 1], first = read.data.startIndex + Int(sample.place - read.range.lowerBound)
            data.append(read.data[first..<first + sample.size])
        }
    }

    private func load(_ reads: [Read]) async throws -> [Read] {
        let content = content
        return try await withThrowingTaskGroup(of: Read.self) { group in
            var next = 0, found: [Read] = []
            func add() {
                guard next < reads.count else { return }
                let read = reads[next]
                next += 1
                group.addTask { try await Self.filled(read, from: content) }
            }
            for _ in 0..<Self.mostReads { add() }
            while let read = try await group.next() {
                found.append(read)
                add()
            }
            return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
        }
    }

    /// Not written inside the closure of the task, see `MP4Index.parse`.
    private static func filled(_ read: Read, from content: any ByteRangeReader) async throws -> Read {
        Read(range: read.range, data: try await content.exactly(read.range))
    }

    /// The picture that a film shows first when it starts in this piece. Reads one picture, not the fragment.
    func firstPicture(of number: Int) async throws -> FirstPicture {
        let piece = plan.pieces[number]
        guard let track = tracks.first, let place = try await picture.places(of: piece.pictures.lowerBound..<piece.pictures.lowerBound + 1).first else {
            throw MP4Error.damaged("no picture at \(piece.start)")
        }
        let sample = try await content.exactly(place.place..<place.place + place.size)
        return try await FirstPicture.decode(sample, entry: track.entry.box, header: track.header, seconds: piece.start)
    }
}

extension MP4Track {
    var isEnabled: Bool { (try? MP4Bytes(header).u8(11)).map { $0 & 1 == 1 } ?? true }

    /// Tracks with the same number, other than 0, are alternatives.
    var alternateGroup: Int {
        let bytes = MP4Bytes(header)
        return (try? bytes.u16(bytes.u8(8) == 1 ? 54 : 42)) ?? 0
    }
}
