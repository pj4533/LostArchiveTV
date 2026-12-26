//
//  FragmentPlan.swift
//  LostArchiveTV
//

import Foundation

/// How a film is cut into fragments. Each begins with a keyframe, and the sound is cut at the same moments.
///
/// Times are seconds of the film as the user sees it, after the edits of both tracks.
struct FragmentPlan: Equatable, Sendable {
    struct Piece: Equatable, Sendable {
        let pictures: Range<Int>
        let sound: Range<Int>
        let start: Double
        let length: Double
    }

    struct Limits: Sendable {
        /// Fragments last about as long as this many bytes, within `seconds`. Short ones start sooner. AVPlayer needs two.
        var bytes = 1_500_000.0
        var seconds = 0.5...2.0
        /// The longest distance between keyframes. A film with a single one would be one fragment, loaded whole before anything shows.
        var longest = 60.0
        var mostBytes = 8_000_000.0
        /// The most that may show although an edit hides it, because it has to be decoded.
        var lead = 1.0
        /// Sound that goes on after the picture for longer than this gets fragments of its own.
        var tail = 4.0
        /// A damaged index can promise years of film, or millions of fragments. The longest real films last about a day.
        var longestFilm = 48.0 * 3600
        var mostPieces = 100_000
    }

    /// Everything about a track that decides where to cut.
    struct Track: Sendable {
        let timescale: Int64
        let times: MP4Times
        /// Nil when playing can begin at every sample.
        var keyframes: [Int]?
        var delay: Int64 = 0
        var start: Int64 = 0
        var length: Int64?
        /// How much later than decoded a keyframe is shown. Taken from the first one that is shown.
        var offset: Int64 = 0

        /// The first keyframe that the film needs.
        var firstKeyframe: Int {
            let first = min(times.firstSample(from: start), max(0, times.sampleCount - 1))
            guard let keyframes else { return first }
            return keyframes[..<keyframes.countUpTo(first)].last ?? 0
        }

        /// The sample behind the last one that is shown.
        var end: Int {
            guard let length else { return times.sampleCount }
            let end = times.firstSample(from: start + length - offset)
            // Two clocks round differently, and nobody misses the last picture unless it is gone
            return times.sampleCount - end <= 2 ? times.sampleCount : end
        }
    }

    let pieces: [Piece]
    /// Added to a time of the picture, or of the sound, to get the time in the film, in units of the track.
    let pictureShift: Int64
    let soundShift: Int64

    var seconds: [Double] { pieces.map(\.length) }

    init(picture: Track, sound: Track?, bytes: Double, limits: Limits = Limits()) throws {
        let scale = Double(picture.timescale), first = picture.firstKeyframe, end = picture.end
        guard end > first else { throw MP4Error.damaged("no pictures") }
        let shift = picture.delay - picture.start
        // Film before the start of the edit cannot be hidden, so the clock begins earlier
        let hidden = max(0, -(picture.times.time(of: first) + picture.offset + shift))
        guard Double(hidden) / scale <= limits.lead else { throw MP4Error.unsupported("a film that begins between keyframes") }
        // Without sound there is nothing before the first picture either
        let empty = sound == nil ? max(0, picture.times.time(of: first) + picture.offset + shift) : 0
        let pictureShift = shift + hidden - empty
        self.pictureShift = pictureShift
        func shown(_ sample: Int) -> Double { Double(picture.times.time(of: sample) + picture.offset + pictureShift) / scale }

        let filmEnd = Double(picture.times.time(of: end) + picture.offset + pictureShift) / scale
        let rate = bytes / max(1, filmEnd)
        let wanted = min(max(limits.bytes / max(1, rate), limits.seconds.lowerBound), limits.seconds.upperBound)
        guard filmEnd <= limits.longestFilm, filmEnd / wanted < Double(limits.mostPieces) else {
            throw MP4Error.tooLarge("a film of \(Int(filmEnd / 3600)) hours")
        }
        var cuts = [first], starts = [0.0]
        func cut(at sample: Int) {
            let time = shown(sample)
            guard time - starts[starts.count - 1] >= wanted - 0.001 else { return }
            cuts.append(sample)
            starts.append(time)
        }
        if let keyframes = picture.keyframes {
            for keyframe in keyframes where keyframe > first && keyframe < end { cut(at: keyframe) }
        } else {
            // From cut to cut. A damaged index can count billions of samples
            var sample = first
            while true {
                let next = (starts[starts.count - 1] + wanted - 0.001) * scale
                sample = max(sample + 1, picture.times.firstSample(from: Int64(next.rounded(.up)) - picture.offset - pictureShift))
                guard sample < end else { break }
                cut(at: sample)
            }
        }
        // A last fragment of two pictures is not worth a request
        if cuts.count > 2, filmEnd - starts[starts.count - 1] < wanted / 2 {
            cuts.removeLast()
            starts.removeLast()
        }
        cuts.append(end)
        starts.append(filmEnd)
        let longest = zip(starts, starts.dropFirst()).map { $1 - $0 }.max() ?? 0
        guard longest <= limits.longest, longest * rate <= max(limits.mostBytes, 2 * limits.bytes) else {
            throw MP4Error.unsupported("\(Int(longest)) seconds between keyframes")
        }

        guard let sound, sound.times.sampleCount > 0 else {
            soundShift = 0
            pieces = Self.pieces(cuts, starts, sound: [Int](repeating: 0, count: cuts.count))
            return
        }
        let soundScale = Double(sound.timescale), soundEnd = sound.end
        let soundShift = sound.delay - sound.start + Int64((Double(hidden) / scale * soundScale).rounded())
        self.soundShift = soundShift
        func packet(from seconds: Double) -> Int {
            min(soundEnd, sound.times.firstSample(from: Int64((seconds * soundScale).rounded()) - soundShift))
        }
        // The decoder needs a little sound from before the start
        let firstPacket = packet(from: -0.2)
        var packets = [firstPacket] + starts.dropFirst().dropLast().map { max(firstPacket, packet(from: $0)) }
        let last = Double(sound.times.time(of: soundEnd) + soundShift) / soundScale
        guard last <= limits.longestFilm else { throw MP4Error.tooLarge("\(Int(last / 3600)) hours of sound") }
        if last > filmEnd + limits.tail {
            // The picture stands still, or ends, and the sound goes on
            packets.append(packet(from: filmEnd))
            var start = filmEnd + limits.tail
            while start < last - limits.tail / 2 {
                cuts.append(end)
                starts.append(start)
                packets.append(packet(from: start))
                start += limits.tail
            }
            cuts.append(end)
            starts.append(last)
        } else {
            starts[starts.count - 1] = max(filmEnd, last)
        }
        packets.append(soundEnd)
        pieces = Self.pieces(cuts, starts, sound: packets)
    }

    private static func pieces(_ cuts: [Int], _ starts: [Double], sound: [Int]) -> [Piece] {
        (0..<cuts.count - 1).map {
            Piece(pictures: cuts[$0]..<cuts[$0 + 1], sound: sound[$0]..<max(sound[$0], sound[$0 + 1]), start: starts[$0],
                  length: starts[$0 + 1] - starts[$0])
        }
    }

    private init(_ plan: FragmentPlan, count: Int) {
        pieces = Array(plan.pieces.prefix(count))
        pictureShift = plan.pictureShift
        soundShift = plan.soundShift
    }

    /// The film up to a piece. For an upload that broke off.
    func prefix(_ count: Int) -> FragmentPlan { FragmentPlan(self, count: count) }

    /// The piece that holds a moment.
    func piece(at seconds: Double) -> Int {
        var low = 0, high = pieces.count
        while low < high {
            let middle = (low + high) / 2
            if pieces[middle].start <= seconds { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }
}
