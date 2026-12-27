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
    /// What stands where the sound is missing. Nil when that is nowhere, or for less than a fragment.
    private let silence: SilentPackets?
    /// How much later than decoded the plan takes every keyframe to be shown, see `FragmentPlan.Track.offset`.
    private let keyframeDelay: Int64

    /// Ranges with less than this between them are read as one.
    private static let smallGap: Int64 = 65_536
    private static let mostReads = 4
    /// Everything is held in memory before it goes out. More than this only a damaged index asks for: at 100 Mbit/s, 2 s are 25 MB.
    static let mostFragment: Int64 = 32 << 20
    static let mostSample: Int64 = 16 << 20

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
        cut.offset = try await picture.samples(first..<first + 1).first?.offset ?? 0
        if pictureEntry.isIncomplete {
            pictureEntry = try pictureEntry.completed(from: try await content.exactly(try Self.range(of: place, index, "the first picture")))
        } else {
            _ = try Self.range(of: place, index, "the first picture")
        }
        if let entry = soundEntry, entry.isIncomplete, let place = try await soundReader?.places(of: 0..<1).first {
            soundEntry = try entry.completed(from: try await content.exactly(try Self.range(of: place, index, "the first sound")))
        }
        var plan = try FragmentPlan(picture: cut, sound: try soundTrack.flatMap { track in try soundReader.map { try Self.track(track, $0) } },
                                    bytes: Double(index.fileBytes - Int64(index.place.count)), limits: limits)

        var tracks = [FragmentWriter.Track(id: pictureTrack.id, isPicture: true, timescale: pictureTrack.timescale, entry: pictureEntry,
                                           header: pictureTrack.header, shift: plan.pictureShift)]
        if let soundTrack, let soundEntry {
            tracks.append(.init(id: soundTrack.id, isPicture: false, timescale: soundTrack.timescale, entry: soundEntry,
                                header: soundTrack.header, shift: plan.soundShift + Int64((soundEntry.isEarlyBy * Double(soundTrack.timescale)).rounded())))
        }
        plan = try await Self.existing(plan, index, picture, soundReader)
        silence = try await Self.silence(for: soundEntry, soundReader, plan, index, content)
        if soundReader != nil, silence == nil, plan.pieces.contains(where: { $0.sound.isEmpty }) {
            throw MP4Error.unsupported("sound of kind \(soundEntry?.format ?? "") that is shorter than the picture")
        }
        // Keyframes far apart, and every moment of uncompressed sound a sample. Better known now than when the player asks for it
        if let most = plan.pieces.map(\.sound.count).max(), most > MP4SampleReader.mostSamples {
            throw MP4Error.tooLarge("a fragment with \(most) samples of sound")
        }
        // AVPlayer would close its pauses and play the rest of the sound that much earlier
        if let soundReader, silence == nil, let first = plan.pieces.first, let last = plan.pieces.last,
           SoundLayout.isEarlyWithoutSilence(soundReader.times, sound: first.sound.lowerBound..<last.sound.upperBound, timescale: soundReader.track.timescale) {
            throw MP4Error.unsupported("sound of kind \(soundEntry?.format ?? "") with a pause")
        }
        self.index = index
        self.plan = plan
        keyframeDelay = cut.offset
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

    /// Where one sample lies, when it is in the file and small enough to be read on its own.
    private static func range(of sample: MP4SampleReader.Place, _ index: MP4Index, _ name: String) throws -> Range<Int64> {
        guard sample.place >= 0, sample.size > 0, sample.place <= index.fileBytes - sample.size else { throw MP4Error.cut(name) }
        guard sample.size <= mostSample else { throw MP4Error.tooLarge("\(name) with \(sample.size) bytes") }
        return sample.place..<sample.place + sample.size
    }

    private static func track(_ track: MP4Track, _ reader: MP4SampleReader) throws -> FragmentPlan.Track {
        guard case .single(let delay, let start, let length) = track.edits else { throw MP4Error.unsupported("a film with several edits") }
        return FragmentPlan.Track(timescale: track.timescale, times: reader.times, keyframes: reader.keyframes, delay: delay, start: start, length: length)
    }

    /// The plan without what an upload that broke off does not have. When the last piece is there, the film is complete.
    private static func existing(_ plan: FragmentPlan, _ index: MP4Index, _ picture: MP4SampleReader, _ sound: MP4SampleReader?) async throws -> FragmentPlan {
        // The last sample of each track up to the end of the piece, also when the piece itself has none of that track: a piece can only
        // exist when the ones before it do
        func exists(_ piece: FragmentPlan.Piece) async throws -> Bool {
            for (reader, samples) in [(picture, piece.pictures), (sound, piece.sound)] where samples.upperBound > 0 {
                guard let place = try await reader?.places(of: samples.upperBound - 1..<samples.upperBound).first else { continue }
                if place.place < 0 || place.place > index.fileBytes - place.size { return false }
            }
            return true
        }
        guard let last = plan.pieces.last, try await !exists(last) else { return plan }
        var low = 0, high = plan.pieces.count - 1
        while low < high {
            let middle = (low + high) / 2
            if try await exists(plan.pieces[middle]) { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { throw MP4Error.cut("everything after the index") }
        Logger.network.notice("Of \(plan.pieces.count) fragments, \(low) are in the file")
        return plan.prefix(low)
    }

    private static func silence(for entry: SampleEntry?, _ reader: MP4SampleReader?, _ plan: FragmentPlan, _ index: MP4Index,
                                _ content: any ByteRangeReader) async throws -> SilentPackets? {
        guard let entry, let reader, let sample = try await reader.samples(0..<1).first, index.holds(sample), sample.size > 0, sample.size <= mostSample,
              let first = plan.pieces.first, let last = plan.pieces.last else { return nil }
        // Only MP3 needs to see it, and there it has been read already
        let packet = entry.format == ".mp3" ? try await content.exactly(sample.place..<sample.place + Int64(sample.size)) : Data(count: sample.size)
        guard let silence = entry.silence(like: packet) else { return nil }
        let sound = first.sound.lowerBound..<last.sound.upperBound
        guard let layout = SoundLayout(reader.times, sound: sound, timescale: reader.track.timescale) else { throw MP4Error.damaged("no order in the times of the sound") }
        return SilentPackets(packet: silence, layout: layout, sound: sound, mostBytes: mostFragment, moment: reader.track.timescale / 5)
    }

    // MARK: - Fragments

    /// The bytes of a fragment. The same for the same number, always.
    func fragment(_ number: Int) async throws -> Data {
        let piece = plan.pieces[number]
        async let sounds = sound?.samples(piece.sound) ?? []
        // Sound that goes on after the last picture has to have a picture all the same: the nearest one that needs no other
        let shown = piece.pictures.isEmpty ? picture.keyframe(atOrBefore: piece.pictures.lowerBound - 1) : piece.pictures.lowerBound
        let pictures = try await picture.samples(shown..<max(shown + 1, piece.pictures.upperBound))
        var runs: [FragmentWriter.Run] = []
        for (track, samples) in zip(tracks, [pictures, try await sounds]) {
            // A picture without bytes means that the one before stays. AVPlayer takes no such picture, so the one before lasts longer.
            var held = samples.filter { $0.size > 0 }
            if let missing = held.first(where: { !index.holds($0) }) { throw MP4Error.cut("sample \(missing.number) of track \(track.id)") }
            // The next piece begins at the same moment, to the last digit
            func time(_ seconds: Double) -> Int64 { Int64((seconds * Double(track.timescale)).rounded()) - track.shift }
            let start = time(piece.start)
            var end = time(number + 1 < plan.pieces.count ? plan.pieces[number + 1].start : piece.start + piece.length)
            if !track.isPicture, let sound {
                if let silence {
                    (held, end) = try silence.filled(samples, piece.sound, from: start, to: end)
                } else {
                    end = sound.times.time(of: piece.sound.upperBound)
                }
            } else if !piece.pictures.isEmpty {
                end = picture.times.time(of: piece.pictures.upperBound)
            } else if let still = held.first {
                held = [still.moved(to: start - still.offset, duration: end - start)]
                end -= still.offset
            }
            runs.append(FragmentWriter.Run(track: track, samples: held, end: end))
        }
        let bytes = runs.reduce(Int64(0)) { $0 + $1.samples.reduce(0) { $0 + Int64($1.size) } }
        guard bytes <= Self.mostFragment else { throw MP4Error.tooLarge("a fragment of \(bytes) bytes") }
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
        for sample in samples.sorted(by: { $0.place < $1.place }) where sample.place != SilentPackets.nowhere {
            let end = sample.place + Int64(sample.size)
            if let last = reads.last, sample.place - last.range.upperBound < Self.smallGap {
                reads[reads.count - 1].range = last.range.lowerBound..<max(last.range.upperBound, end)
            } else {
                reads.append(Read(range: sample.place..<end))
            }
        }
        guard reads.reduce(0, { $0 + Int64($1.range.count) }) <= 2 * Self.mostFragment else { throw MP4Error.tooLarge("a scattered fragment") }
        reads = try await load(reads)
        data.reserveCapacity(data.count + samples.reduce(0) { $0 + $1.size })
        let starts = reads.map(\.range.lowerBound)
        for sample in samples {
            if sample.place == SilentPackets.nowhere, let silence {
                data.append(silence.packet)
                continue
            }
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
        let shown = piece.pictures.isEmpty ? picture.keyframe(atOrBefore: piece.pictures.lowerBound - 1) : piece.pictures.lowerBound
        guard let track = tracks.first, let place = try await picture.places(of: shown..<shown + 1).first else {
            throw MP4Error.damaged("no picture at \(piece.start)")
        }
        let sample = try await content.exactly(try Self.range(of: place, index, "the picture at \(piece.start)"))
        let late = piece.pictures.isEmpty ? 0 : try await shownAfterStart(shown, in: piece, timescale: track.timescale)
        return try await FirstPicture.decode(sample, entry: track.entry.box, header: track.header, seconds: piece.start + late)
    }

    /// How long after the start of its piece a keyframe is shown. Mostly it is the first picture of the piece, and this is 0.
    ///
    /// Where groups of pictures are open, as most encoders of HEVC leave them, a few pictures that come after the keyframe in the
    /// file are shown before it, and they need the group before to be decoded. The piece begins with them, because that is when
    /// the one before ends. A player that starts there asks for the piece before, which nobody has loaded for it: the first player of
    /// such a film took 0.7 to 2 seconds to open where others take 0.06, and the picture it then showed was not the one that was
    /// decoded here.
    private func shownAfterStart(_ keyframe: Int, in piece: FragmentPlan.Piece, timescale: Int64) async throws -> Double {
        guard timescale > 0, let delay = try await picture.samples(keyframe..<keyframe + 1).first?.offset else { return 0 }
        // Never outside the piece, whatever a damaged index says
        return min(max(0, Double(delay - keyframeDelay) / Double(timescale)), max(0, piece.length - 0.001))
    }
}

extension MP4Sample {
    func moved(to time: Int64, duration: Int64) -> MP4Sample {
        MP4Sample(number: number, time: time, duration: duration, offset: offset, place: place, size: size, isKey: isKey, description: description)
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
