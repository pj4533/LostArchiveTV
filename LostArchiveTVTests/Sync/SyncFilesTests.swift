import Foundation
import Testing
@testable import LATV

final class SyncFilesTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SyncFilesTests-\(UUID().uuidString)")
    private lazy var files = SyncFiles(folder: folder)
    private let presets = Data(#"[{"id":"p","name":"Cars","enabledCollections":[],"savedIdentifiers":[],"isSelected":true},{"damaged":1}]"#.utf8)

    deinit { try? FileManager.default.removeItem(at: folder) }

    private var memory: SyncMemory {
        let lists = SyncLists.of([.sync("p", "Cars", videos: ["v"])], favorites: ["f"])
        let outcome = SyncStart.apply(.merge, lists: lists, cloud: SyncState(), mine: SyncState(), isFirst: true, seeds: .keep,
                                      alfWasDeleted: false, device: "device00", now: syncTestDate)
        return SyncMemory(turningOn: outcome, after: nil, device: "device00", vendor: "v", joining: [], reset: "r", now: syncTestDate)
    }

    @Test
    func memory_isReadAsItWasSaved() throws {
        #expect(try files.loadMemory().get() == nil)
        var memory = memory
        memory.incoming = memory.state
        memory.window?.removed = [.favorite("a"), .preset("b"), .video("c", preset: "d"), .collection("e", preset: "f")]
        memory.pause = .account
        try files.save(memory)
        #expect(try files.loadMemory().get() == memory)
    }

    /// Unreadable is not the same as nothing: sync would start again and forget what was deleted.
    @Test
    func aDamagedOrNewerMemory_isAnError() throws {
        try files.save(memory)
        let file = folder.appendingPathComponent("memory.json")
        let good = try String(decoding: Data(contentsOf: file), as: UTF8.self)
        for bad in ["", "{", "{}", good.replacingOccurrences(of: #""format":1"#, with: #""format":2"#), good.replacingOccurrences(of: #""count":"#, with: #""count":-"#)] {
            #expect(bad != good)
            try Data(bad.utf8).write(to: file)
            #expect(throws: (any Error).self) { try self.files.loadMemory().get() }
        }
    }

    @Test
    func aCopy_hasTheExactBytes_alsoOfDamagedEntries() throws {
        try files.keepCopy(presets: presets, favorites: nil, useDefault: false, kind: .first, reason: "before turning on", now: syncTestDate)
        let copy = try #require(files.copies().first)
        #expect(copy.presets == presets)
        #expect(copy.favorites == nil)
        #expect(copy.useDefault == false)
        #expect(copy.counts == SyncCounts(presets: 1, favorites: 0))
        #expect(copy.reason == "before turning on" && copy.made == syncTestDate && copy.kind == .first)
        files.delete(copy)
        #expect(files.copies().isEmpty)
    }

    @Test
    func copiesOfOneKind_doNotPushOutOthers() throws {
        // Arrange and act
        func keep(_ kind: SyncCopyKind, _ day: Int) throws {
            try files.keepCopy(presets: nil, favorites: nil, useDefault: nil, kind: kind, reason: "\(day)", now: syncTestDate.addingTimeInterval(Double(day) * 86_400))
        }
        try keep(.first, 0)
        for day in 1...3 { try keep(.choice, day) }
        for day in 4...30 { try keep(.routine, day) }

        // Assert
        let copies = files.copies()
        #expect(copies.map(\.made) == copies.map(\.made).sorted(by: >))
        #expect(copies.filter { $0.kind == .routine }.map(\.reason) == (21...30).reversed().map(String.init))
        #expect(copies.filter { $0.kind == .choice }.count == 3)
        #expect(copies.filter { $0.kind == .first }.count == 1)

        // The newest one stays even when the clock was set back
        try keep(.routine, -5)
        #expect(files.copies().contains { $0.reason == "-5" })
        #expect(files.copies().filter { $0.kind == .routine }.count == 10)
    }

    @Test
    func aCopyThatCannotBeWritten_isAnError() throws {
        try Data().write(to: folder)
        #expect(throws: (any Error).self) {
            try self.files.keepCopy(presets: self.presets, favorites: nil, useDefault: nil, kind: .choice, reason: "", now: syncTestDate)
        }
        #expect(throws: (any Error).self) { try self.files.save(self.memory) }
    }
}
