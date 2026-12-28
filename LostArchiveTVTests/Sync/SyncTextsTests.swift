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
    }

    @Test
    func aChoiceThatRemovesNothing_isNotOffered() throws {
        let preview = try preview(.of(favorites: ["a"]), .of(favorites: ["a", "b"]))
        #expect(preview.offered == [.merge, .useDevice])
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
        #expect(SyncTexts.hold(hold, kind: "iPhone")
            == "Your iPad removed 2 presets and 12 favorites. They are still on this iPhone. Presets: “P” and “Q”. 2 favorites went before that. “Keep Them” brings these back too.")
    }
}
