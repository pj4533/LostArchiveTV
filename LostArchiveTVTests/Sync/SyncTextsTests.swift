import Foundation
import Testing
@testable import LATV

/// The numbers in these texts are what the user decides by.
struct SyncTextsTests {
    private func preview(_ here: SyncLists, _ cloud: SyncLists) throws -> SyncPreview {
        let set = DeviceSet("device00", .started(cloud, device: "device00"))
        let decision = SyncStart.decide(lists: here, sets: [set], mine: SyncState(), isFirst: true, reading: try CloudReading([set]),
                                        alfWasDeleted: false, device: "device01", now: syncTestDate)
        guard case .ask(let preview) = decision else {
            Issue.record("Nothing is asked")
            throw CancellationError()
        }
        return preview
    }

    private func text(_ choice: SyncChoice, _ preview: SyncPreview) throws -> String {
        SyncTexts.effect(choice, of: try #require(preview.outcomes[choice]), in: preview, kind: "iPhone")
    }

    @Test
    func eachChoice_saysWhatItRemoves() throws {
        let preview = try preview(.of([.sync("a", "Cars", videos: ["v1", "v2", "v3"]), .sync("b", "Mine")], favorites: ["f1", "f2", "both"]),
                                  .of([.sync("c", "cars", videos: ["v1"]), .sync("d", "Boats", videos: ["w"])], favorites: ["g", "both"]))

        #expect(preview.offered == [.merge, .useCloud, .useDevice])
        #expect(try text(.merge, preview) == "Keeps everything from both. Nothing is removed. Joins presets with the same name: “Cars”.")
        #expect(try text(.useCloud, preview).hasPrefix("Removes from this iPhone: 1 preset, 2 favorites, and 2 videos in other presets. Adds: 1 preset and 1 favorite."))
        #expect(try text(.useDevice, preview).hasPrefix("Removes from iCloud and from your other devices: 1 preset and 1 favorite. Each device keeps a copy"))
        let confirmation = SyncTexts.confirmation(.useDevice, of: try #require(preview.outcomes[.useDevice]), in: preview, kind: "iPhone")
        #expect(confirmation.contains("Presets removed: “Boats”."))
        #expect(confirmation.hasSuffix("A device that would lose a lot asks first. If it keeps everything, all of it comes back here too."))
    }

    @Test
    func aChoiceThatRemovesNothing_isNotOffered() throws {
        let preview = try preview(.of(favorites: ["a"]), .of(favorites: ["a", "b"]))
        #expect(preview.offered == [.merge, .useDevice])
        #expect(SyncTexts.missing(in: preview, kind: "iPhone")?.contains("everything on this iPhone is also in iCloud") == true)
        #expect(try #require(preview.outcomes[.merge]).lists.sameContent(as: try #require(preview.outcomes[.useCloud]).lists))
    }

    /// Here nothing is removed either, but the name is another one.
    @Test
    func aChoiceThatOnlyChangesANames_isOffered() throws {
        let preview = try preview(.of([.sync("p", "Mine", videos: ["v"])]), .of([.sync("p", "Theirs", videos: ["v"])]))
        #expect(preview.offered == [.merge, .useCloud])
        #expect(try text(.useCloud, preview) == "Removes nothing. Names and details are those in iCloud.")
    }

    @Test
    func whatWasJoined_isNotCalledRemoved() {
        let old = SyncLists.of([.sync("z", "Cars", videos: ["v"])]), new = SyncLists.of([.sync("a", "Cars", videos: ["v", "w"])])
        let changes = SyncChanges(from: old, to: new, joins: ["z": "a"])
        #expect(SyncTexts.done(changes) == "Added from iCloud: 1 video in other presets. Joined presets with the same name: “Cars”.")
    }

    /// Nobody is asked about a single preset, so the text has to say which one went.
    @Test
    func aRemovedPreset_isNamed() {
        let old = SyncLists.of([.sync("a", "Space"), .sync("b", "Cars")], favorites: ["f", "g"])
        let changes = SyncChanges(from: old, to: .of([.sync("b", "Cars")], favorites: ["f"]))
        #expect(SyncTexts.done(changes) == "Removed here: 1 preset (“Space”) and 1 favorite.")
    }

    @Test
    func keepThem_saysWhatWasKeptAndBroughtBack() {
        let old = SyncLists.of([.sync("p", "P"), .sync("q", "Q")], favorites: (0..<12).map { "f\($0)" })
        let removes = SyncChanges(from: old, to: .of([.sync("q", "Q")]))
        #expect(SyncTexts.kept(SyncHold(removes: removes, already: [], from: ["iPad"]))
            == "Kept 1 preset and 12 favorites. All of it is put back on your other devices too.")
        #expect(SyncTexts.kept(SyncHold(removes: removes, already: [.preset("r"), .favorite("x")], from: ["iPad"]))
            == "Kept 1 preset and 12 favorites. Brought back 1 preset and 1 favorite that went before. All of it is put back on your other devices too.")
    }

    @Test
    func longListsOfNames_areCutShort() {
        #expect(SyncTexts.names(["A"]) == "“A”")
        #expect(SyncTexts.names(["A", "B", "C", "D", "E"]) == "“A”, “B”, “C”, and 2 more")
    }

    @Test
    func aHeldRemoval_saysWhoAndWhat() {
        let old = SyncLists.of([.sync("p", "P"), .sync("q", "Q")], favorites: (0..<12).map { "f\($0)" })
        let hold = SyncHold(removes: SyncChanges(from: old, to: .nothing), already: [.favorite("x"), .favorite("y")], from: ["iPad"])
        #expect(SyncTexts.confirmation(hold, kind: "iPhone").hasSuffix(" from this iPhone. A copy is kept on this iPhone."))
        // Videos of a preset that has gone are not counted besides it
        let more = SyncHold(removes: hold.removes, already: [.preset("r"), .video("v", preset: "r"), .video("v", preset: "s"), .video("w", preset: "s")], from: ["iPad"])
        #expect(SyncTexts.hold(more, kind: "iPhone").contains(" 1 preset and 2 videos went before that."))
        #expect(SyncTexts.hold(hold, kind: "iPhone")
            == "Your iPad removed 2 presets and 12 favorites. They are still on this iPhone. Presets: “P” and “Q”. 2 favorites went before that. “Keep Them” brings these back too. “Keep Them” also puts all of it back on your other devices.")
    }
}
