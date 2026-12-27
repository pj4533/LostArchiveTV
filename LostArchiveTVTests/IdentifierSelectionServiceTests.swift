import Testing
import Foundation
@testable import LATV

struct IdentifierSelectionServiceTests {
    private let storage: TestDefaults
    private let preferences: HomeFeedPreferences
    
    init() throws {
        storage = try TestDefaults()
        preferences = HomeFeedPreferences(defaults: storage.defaults)
        preferences.setUseDefaultCollections(false)
        preferences.addPreset(.test("P", collections: [], identifiers: [.test("A"), .test("B"), .test("C")], selected: true))
    }
    
    /// A new service each time also covers relaunching the app in the middle of a round.
    private func draw(_ count: Int) -> [String] {
        (0..<count).compactMap { _ in
            IdentifierSelectionService(defaults: storage.defaults, preferences: preferences, database: .shared)
                .selectRandomIdentifier(from: [], collections: [])?.identifier
        }
    }
    
    @Test
    func everyItemIsUsedOncePerRound() {
        #expect(draw(3).sorted() == ["A", "B", "C"])
        #expect(draw(3).sorted() == ["A", "B", "C"])
    }
    
    @Test
    func changingThePresetStartsANewRound() {
        _ = draw(2)
        
        preferences.updatePreset(.test("P", collections: [], identifiers: [.test("D"), .test("E")], selected: true))
        
        #expect(draw(2).sorted() == ["D", "E"])
    }
    
    @Test
    func emptyPresetFallsBackToAnyIdentifier() {
        preferences.updatePreset(.test("P", collections: [], selected: true))
        let service = IdentifierSelectionService(defaults: storage.defaults, preferences: preferences, database: .shared)
        let fallback = ArchiveIdentifier(identifier: "any", collection: "c")
        
        #expect(service.selectRandomIdentifier(from: [fallback], collections: []) == fallback)
    }
    
    /// Issue #142: the pools were changed by several threads at once, which lost entries or crashed.
    @Test
    func selection_canBeUsedFromManyThreads() {
        let names = (0..<200).map { "I\($0)" }
        preferences.updatePreset(.test("P", collections: [], identifiers: names.map { .test($0) }, selected: true))
        let service = IdentifierSelectionService(defaults: storage.defaults, preferences: preferences, database: .shared)
        let picks = PickedNames()
        
        DispatchQueue.concurrentPerform(iterations: names.count) { _ in
            picks.add(service.selectRandomIdentifier(from: [], collections: [])?.identifier)
        }
        
        #expect(picks.names.sorted() == names.sorted(), "every entry once")
    }
}

private final class PickedNames: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var names: [String] = []
    
    func add(_ name: String?) { lock.withLock { names += [name].compactMap { $0 } } }
}
