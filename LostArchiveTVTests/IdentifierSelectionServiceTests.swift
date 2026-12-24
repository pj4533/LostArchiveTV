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
}
