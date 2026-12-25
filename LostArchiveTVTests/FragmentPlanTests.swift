//
//  FragmentPlanTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

/// Where a film is cut. 25 pictures and 50 packets of sound a second, unless a test says otherwise.
struct FragmentPlanTests {
    private static func picture(_ count: Int = 1000, keys: [Int]?) throws -> FragmentPlan.Track {
        .init(timescale: 25, times: try MP4Times(words: [UInt32(count), 1], sampleCount: count), keyframes: keys)
    }

    private static func sound(_ count: Int = 2000) throws -> FragmentPlan.Track {
        .init(timescale: 50, times: try MP4Times(words: [UInt32(count), 1], sampleCount: count), keyframes: nil)
    }

    /// Everything is in exactly one piece, and the pieces follow each other without a gap.
    private static func expectWhole(_ plan: FragmentPlan, pictures: Range<Int>, sound: Range<Int>, _ keys: [Int]?) {
        #expect(plan.pieces.flatMap { Array($0.pictures) } == Array(pictures))
        #expect(plan.pieces.flatMap { Array($0.sound) } == Array(sound))
        #expect(plan.pieces.first?.start == 0)
        for (one, next) in zip(plan.pieces, plan.pieces.dropFirst()) { #expect(abs(one.start + one.length - next.start) < 1e-9) }
        if let keys { for piece in plan.pieces where !piece.pictures.isEmpty { #expect(keys.contains(piece.pictures.lowerBound)) } }
    }

    @Test func cuts_areAtKeyframes_andTheSoundFollows() throws {
        let keys = [0, 10, 60, 70, 180, 400, 401, 460, 900]
        let plan = try FragmentPlan(picture: try Self.picture(keys: keys), sound: try Self.sound(), bytes: 1_000_000)
        Self.expectWhole(plan, pictures: 0..<1000, sound: 0..<2000, keys)
        #expect(plan.pieces.map(\.pictures.lowerBound) == [0, 60, 180, 400, 460, 900])
        #expect(plan.pieces.map(\.sound.lowerBound) == [0, 120, 360, 800, 920, 1800])
        #expect(plan.pieces.map { ($0.length * 10).rounded() / 10 } == [2.4, 4.8, 8.8, 2.4, 17.6, 4])
    }

    /// AVPlayer needs two fragments before it starts, so those of a large film are short.
    @Test(arguments: [(1_000_000.0, 2.0), (60_000_000, 1.0), (400_000_000, 0.52)]) func largeFilm_hasShortFragments(bytes: Double, seconds: Double) throws {
        let plan = try FragmentPlan(picture: try Self.picture(keys: nil), sound: nil, bytes: bytes)
        Self.expectWhole(plan, pictures: 0..<1000, sound: 0..<0, nil)
        #expect(plan.pieces.dropLast().allSatisfy { abs($0.length - seconds) < 0.001 }, "\(plan.pieces[0].length)")
        #expect(plan.pieces.allSatisfy { $0.length >= seconds / 2 })
    }

    @Test func shortRest_belongsToTheFragmentBefore() throws {
        let plan = try FragmentPlan(picture: try Self.picture(110, keys: nil), sound: try Self.sound(220), bytes: 1000)
        Self.expectWhole(plan, pictures: 0..<110, sound: 0..<220, nil)
        #expect(plan.pieces.map(\.pictures.count) == [50, 60])
    }

    @Test func farKeyframes_areTakenAsLongAsTheyAreNotLarge() throws {
        let picture = try Self.picture(keys: [0, 750])
        #expect(try FragmentPlan(picture: picture, sound: nil, bytes: 5_000_000).pieces.count == 2)
        #expect(throws: MP4Error.self) { try FragmentPlan(picture: picture, sound: nil, bytes: 50_000_000) }
        #expect(throws: MP4Error.self) { try FragmentPlan(picture: try Self.picture(2000, keys: [0]), sound: nil, bytes: 5_000_000) }
    }

    // MARK: - Edits

    @Test func editThatHidesTheStart_beginsAtTheKeyframeBefore() throws {
        var picture = try Self.picture(keys: [0, 100, 200, 300]), sound = try Self.sound()
        (picture.start, sound.start) = (105, 210)
        let plan = try FragmentPlan(picture: picture, sound: sound, bytes: 1_000_000)
        #expect(plan.pieces[0].pictures.lowerBound == 100)
        // Picture 100 is shown at 0, and the packet of the same moment is heard then. Ten more come before, for the decoder.
        #expect(plan.pictureShift == -100)
        #expect(plan.soundShift == -200)
        #expect(plan.pieces[0].sound.lowerBound == 190)
        picture.start = 150
        #expect(throws: MP4Error.unsupported("a film that begins between keyframes")) { try FragmentPlan(picture: picture, sound: sound, bytes: 1_000_000) }
    }

    @Test func editThatEndsEarly_leavesTheRestOut() throws {
        var picture = try Self.picture(keys: Array(stride(from: 0, to: 1000, by: 50))), sound = try Self.sound()
        (picture.length, sound.length) = (500, 1000)
        let plan = try FragmentPlan(picture: picture, sound: sound, bytes: 1_000_000)
        Self.expectWhole(plan, pictures: 0..<500, sound: 0..<1000, picture.keyframes)
        #expect(plan.seconds.reduce(0, +) == 20)
    }

    @Test func pictureThatBeginsLater_keepsItsDistanceFromTheSound() throws {
        var picture = try Self.picture(keys: nil)
        picture.delay = 25
        let plan = try FragmentPlan(picture: picture, sound: try Self.sound(), bytes: 1_000_000)
        #expect(plan.pictureShift == 25 && plan.soundShift == 0)
        #expect(plan.pieces[0].start == 0 && plan.pieces[0].pictures == 0..<25 && plan.pieces[0].sound == 0..<100)
        // With nothing to hear, nobody waits for it
        let alone = try FragmentPlan(picture: picture, sound: nil, bytes: 1_000_000)
        #expect(alone.pictureShift == 0 && alone.pieces[0].pictures == 0..<50)
    }

    // MARK: - Lengths that differ

    @Test func longSound_getsFragmentsOfItsOwn() throws {
        let plan = try FragmentPlan(picture: try Self.picture(100, keys: nil), sound: try Self.sound(600), bytes: 100_000)
        Self.expectWhole(plan, pictures: 0..<100, sound: 0..<600, nil)
        #expect(plan.pieces.map(\.length) == [2, 2, 4, 4])
        #expect(plan.pieces.map(\.pictures.isEmpty) == [false, false, true, true])
        // A little more than the picture belongs to the last fragment
        let close = try FragmentPlan(picture: try Self.picture(100, keys: nil), sound: try Self.sound(300), bytes: 100_000)
        #expect(close.pieces.map(\.length) == [2, 4] && close.pieces[1].sound == 100..<300)
    }

    @Test func shortSound_leavesFragmentsWithoutAny() throws {
        let plan = try FragmentPlan(picture: try Self.picture(200, keys: nil), sound: try Self.sound(150), bytes: 100_000)
        Self.expectWhole(plan, pictures: 0..<200, sound: 0..<150, nil)
        #expect(plan.pieces.map(\.sound) == [0..<100, 100..<150, 150..<150, 150..<150])
    }

    @Test func piece_isFoundByItsTime() throws {
        let plan = try FragmentPlan(picture: try Self.picture(keys: nil), sound: nil, bytes: 100_000)
        #expect([-1, 0, 1.99, 2, 39.9, 100].map(plan.piece(at:)) == [0, 0, 0, 1, 19, 19])
        #expect(plan.prefix(3).pieces == Array(plan.pieces.prefix(3)))
    }
}
