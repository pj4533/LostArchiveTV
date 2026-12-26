//
//  ProofTests.swift
//  LostArchiveTVTests
//
//  What it takes to say that a video cannot be played at all.
//

import Foundation
import Testing
@testable import LATV

struct ProofTests {
    // MARK: - Metadata

    private func proof(empty times: [Double], controls: [Double], isBlocked: Bool = false) -> Proof.Reason? {
        Proof.from(metadata: MetadataEvidence(answers: times.map { .empty(at: $0) }, controls: controls, isBlocked: isBlocked))?.reason
    }

    @Test
    func emptyAnswerTwiceInASecond_isNotProof() {
        #expect(proof(empty: [100], controls: [100.5]) == nil)
        #expect(proof(empty: [100, 101], controls: [100.5]) == nil)
        #expect(proof(empty: [100, 129], controls: [110]) == nil)
    }

    @Test
    func emptyAnswers_countOnlyWhileTheServiceWorksForAnotherItem() {
        #expect(proof(empty: [100, 131], controls: []) == nil)
        #expect(proof(empty: [100, 131], controls: [99, 132]) == nil, "not between the two")
        #expect(proof(empty: [100, 131], controls: [110], isBlocked: true) == nil)
        #expect(proof(empty: [100, 131], controls: [110]) == .takenDown)
    }

    @Test
    func whatTheMetadataSaysItself_isProofAtOnce() {
        #expect(Proof.from(metadata: MetadataEvidence(answers: [.dark]))?.reason == .takenDown)
        #expect(Proof.from(metadata: MetadataEvidence(answers: [.noVideo]))?.reason == .noVideoInItem)
        #expect(Proof.from(metadata: MetadataEvidence(answers: [.allPrivate]))?.reason == .everyVideoPrivate)
        #expect(Proof.from(metadata: MetadataEvidence()) == nil)
    }

    // MARK: - Servers

    private func proof(_ first: [String: Int?], _ last: [String: Int?], at times: (Double, Double) = (100, 131), listings: [Double] = [110],
                       served: [String: [Double]] = [:], isBlocked: Bool = false) -> Proof.Reason? {
        func look(_ time: Double, _ statuses: [String: Int?]) -> StatusEvidence.Look {
            StatusEvidence.Look(at: time, statuses: Dictionary(uniqueKeysWithValues: statuses.compactMap { host, status in
                URL(string: "https://\(host)/a.mp4").map { ($0, status) }
            }))
        }
        return Proof.from(statuses: StatusEvidence(looks: [look(times.0, first), look(times.1, last)], listings: listings, served: served,
                                                   isBlocked: isBlocked))?.reason
    }

    @Test
    func fileThatNoServerHas_isGone_onlyWhenAskedTwice() {
        let missing: [String: Int?] = ["a": 404, "b": 410]
        #expect(proof(missing, missing) == .goneEverywhere(statuses: [404, 410]))
        #expect(proof(missing, missing, at: (100, 101), listings: [100.5]) == nil)
        #expect(proof(missing, missing, listings: []) == nil, "the item may have moved")
        #expect(proof(missing, missing, listings: [99, 140]) == nil)
        #expect(proof(missing, missing, isBlocked: true) == nil)
        #expect(proof([:], [:]) == nil)
    }

    @Test(arguments: [nil, 200, 206, 400, 416, 429, 500, 503] as [Int?])
    func anyOtherAnswer_leavesTheQuestionOpen(status: Int?) {
        #expect(proof(["a": 404, "b": status], ["a": 404, "b": 404]) == nil)
        #expect(proof(["a": 404, "b": 404], ["a": 404, "b": status]) == nil)
    }

    @Test(arguments: [401, 403])
    func refusal_countsOnlyWhereTheSameServerServesAnotherItem(status: Int) {
        let refused: [String: Int?] = ["a": status, "b": 404]
        #expect(proof(refused, refused) == nil)
        #expect(proof(refused, refused, served: ["b": [110]]) == nil, "another server")
        #expect(proof(refused, refused, served: ["a": [99, 132]]) == nil, "at another time")
        #expect(proof(refused, refused, served: ["a": [110]]) == .goneEverywhere(statuses: [status, 404].sorted()))
    }

    // MARK: - Bytes and pictures

    @Test
    func failedDecoding_isNoProof_whileAWayIsMissing() {
        let all: Set<PlaybackMethod> = [.direct, .indexed, .packagedCopy, .packagedConvert]
        func reason(_ tried: Set<PlaybackMethod>, places: Int = 3, another: Bool = true, enabled: Set<PlaybackMethod>) -> Proof.Reason? {
            Proof.from(decoding: DecodeEvidence(tried: ["a.mp4": tried], places: places, didDecodeAnother: another), enabled: enabled)?.reason
        }
        #expect(reason([.direct], enabled: [.direct]) == nil)
        #expect(reason([.direct, .indexed], enabled: all) == nil)
        #expect(reason(all, places: 2, enabled: all) == nil)
        #expect(reason(all, another: false, enabled: all) == nil)
        #expect(reason(all, enabled: all) != nil)
    }

    @Test
    func onlyACompleteLookAtTheBytes_showsThatNothingIsInside() {
        #expect(Proof.from(bytes: ByteEvidence(finding: .nothingInside, isComplete: true))?.reason == .nothingInside(.nothingInside))
        #expect(Proof.from(bytes: ByteEvidence(finding: .nothingInside, isComplete: false)) == nil)
        #expect(Proof.from(bytes: ByteEvidence(finding: .zerosAtStart, isComplete: true)) == nil)
    }

    // MARK: - Lists of files

    private func file(_ name: String, _ format: String?, size: String? = "1000000", isPrivate: Bool = false) -> ArchiveFile {
        ArchiveFile(name: name, format: format, size: size, length: nil, private: isPrivate ? LenientFlag(true) : nil)
    }

    @Test
    func itemWithoutAPlayableFile_isToldFromOneThatTheAppCannotPlayYet() {
        let extras = [file("a_meta.xml", "Metadata"), file("__ia_thumb.jpg", "Item Tile"), file("a_archive.torrent", "Archive BitTorrent"),
                      file("talk.mp3", "VBR MP3"), file("notes.txt", "Text")]
        func reason(_ files: [ArchiveFile]) -> PlaybackFailure { PlayableFileSelector.reasonForNothing(in: extras + files) }
        #expect(PlayableFileSelector.reasonForNothing(in: []) == .itemMissing)
        #expect(reason([]) == .noVideoInItem)
        #expect(reason([file("a.mp4", "MPEG4", isPrivate: true), file("b.mpg", "MPEG2", isPrivate: true)]) == .everyVideoPrivate)
        #expect(reason([file("a.mp4", "h.264", size: "0")]) == .noVideoInItem)
        for (name, format) in [("a.mov", "QuickTime"), ("a.avi", "Cinepack"), ("a.iso", "ISO Image"), ("a.wmv", "Windows Media"), ("a.mxf", "Unknown"), ("a", nil)] {
            guard case .needs(.method(let missing)) = reason([file("b.mp4", "MPEG4", isPrivate: true), file(name, format)]) else {
                Issue.record("\(name) could be a video")
                continue
            }
            #expect(!missing.isEmpty && !missing.contains(.direct))
        }
    }

    // MARK: - Controls

    @Test
    func controls_areAboutOtherItems_andTheRightServer() {
        let record = ControlRecord(now: { 50 })
        record.noteMetadata(of: "a")
        record.noteFile(of: "a", host: "one")
        #expect(record.metadataTimes(besides: "a").isEmpty && record.metadataTimes(besides: "b") == [50])
        #expect(record.fileTimes(host: "one", besides: "b") == [50])
        #expect(record.fileTimes(host: "one", besides: "a").isEmpty && record.fileTimes(host: "two", besides: "b").isEmpty)
    }
}

@MainActor
struct HomeSourceWithoutChoiceTests {
    /// "One unavailable item preset asked for metadata 109 times in 90 s"
    @Test
    func videoThatWillNotPlay_isNotOfferedAgain_untilThatChanges() async throws {
        let source = RandomFeedSource(retryDelay: 0.02) { count, _, _ in await identifiers(Array(repeating: "gone", count: count)) }
        var context = FeedContext(failed: ["gone"])
        for _ in 0..<20 {
            #expect(source.descriptor(after: nil, context: context) == nil)
            try await Task.sleep(for: .milliseconds(10))
        }
        context.failed = []
        await eventually("offered") { source.descriptor(after: nil, context: context)?.identifier.identifier == "gone" }
    }

    @Test
    func videoThatWasPutBack_comesFirstWhenItIsDue_andNotBefore() async throws {
        let source = RandomFeedSource(retryDelay: 0.02, returnDelays: (0.3, 60)) { count, _, _ in await identifiers((0..<count).map { "v\($0)" } + ["slow"]) }
        source.putBack(ArchiveIdentifier(identifier: "slow", collection: "test"))
        let start = Date()
        var name: String?
        await eventually("comes back") {
            name = source.descriptor(after: nil, context: FeedContext())?.identifier.identifier ?? name
            return name == "slow"
        }
        #expect(Date().timeIntervalSince(start) > 0.25)
        source.putBack(ArchiveIdentifier(identifier: "slow", collection: "test"))
        await always("waits longer the second time", for: 0.5) { source.descriptor(after: nil, context: FeedContext())?.identifier.identifier != "slow" }
    }
}
