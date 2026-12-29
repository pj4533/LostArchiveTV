import Testing
import Foundation
@testable import LATV

/// Issue #138: saved favorites must survive when some or all of them can't be read.
@MainActor
struct FavoritesPersistenceTests {
    private let storage: TestDefaults
    private let key = FavoritesManager.favoritesKey
    
    private static let goodEntry = """
    {"identifier":"good","collection":"c","title":"T","description":"D","videoURLString":"https://archive.org/download/good/a.mp4","startPosition":5,"timestamp":1}
    """
    private static let oldEntry = """
    {"identifier":"old","collection":"c","title":"T","description":"D","videoURLString":"https://archive.org/download/old/a.mp4","startPosition":5}
    """
    
    init() throws {
        storage = try TestDefaults()
    }
    
    @Test(arguments: [
        #"[{"identifier":1}]"#,                         // wrong type
        #"[{"identifier":"a","collection":"c"}]"#,       // missing fields
        #"{"version":2,"items":[]}"#,                    // a different layout
        #"[{"identifier":"a","#,                         // cut short
        ""
    ])
    func undecodableFavorites_surviveTheNextSave(stored: String) {
        // Arrange
        let original = Data(stored.utf8)
        storage.defaults.set(original, forKey: key)
        
        // Act
        let manager = FavoritesManager(defaults: storage.defaults)
        manager.addFavorite(.test("new"))
        
        // Assert
        #expect(storage.copies(of: original) == 1)
        #expect(FavoritesManager(defaults: storage.defaults).favorites.map(\.identifier) == ["new"])
    }
    
    @Test
    func valueThatIsNotData_survivesTheNextSave() {
        storage.defaults.set("not data", forKey: key)
        
        FavoritesManager(defaults: storage.defaults).addFavorite(.test("new"))
        
        #expect(storage.copies(of: "not data") == 1)
    }
    
    @Test(arguments: [#"{"identifier":1}"#, "null", "7", "[]"])
    func readableFavorites_areKeptWhenOneIsBad(badEntry: String) {
        // Arrange
        let original = Data("[\(Self.oldEntry),\(badEntry),\(Self.goodEntry)]".utf8)
        storage.defaults.set(original, forKey: key)
        
        // Act & Assert - the readable ones are shown
        let manager = FavoritesManager(defaults: storage.defaults)
        #expect(manager.favorites.map(\.identifier) == ["good", "old"])
        #expect(manager.favorites.first?.startPosition == 5)
        
        // ...and saved, while the original stays available
        manager.addFavorite(.test("new"))
        #expect(FavoritesManager(defaults: storage.defaults).favorites.map(\.identifier) == ["new", "good", "old"])
        #expect(storage.copies(of: original) == 1)
    }
    
    @Test
    func favoriteWithUnusableURL_survivesTheNextSave() {
        // Arrange - decodes fine, but can't be shown and so would be left out of the next save
        let badURL = #"{"identifier":"x","collection":"c","title":"T","description":"D","videoURLString":"","startPosition":5}"#
        let original = Data("[\(badURL),\(Self.goodEntry)]".utf8)
        storage.defaults.set(original, forKey: key)
        
        // Act
        let manager = FavoritesManager(defaults: storage.defaults)
        manager.addFavorite(.test("new"))
        
        // Assert
        #expect(manager.favorites.map(\.identifier) == ["new", "good"])
        #expect(storage.copies(of: original) == 1)
    }
    
    @Test
    func everyDistinctUndecodableValue_isKeptOnce() {
        // Arrange
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        
        // Act - several managers read the same data, as in the app
        for value in [first, first, second] {
            storage.defaults.set(value, forKey: key)
            _ = FavoritesManager(defaults: storage.defaults)
            _ = FavoritesManager(defaults: storage.defaults)
        }
        FavoritesManager(defaults: storage.defaults).addFavorite(.test("new"))
        
        // Assert
        #expect(storage.copies(of: first) == 1)
        #expect(storage.copies(of: second) == 1)
    }
    
    @Test
    func loadingReadableFavorites_changesNothing() {
        let original = Data("[\(Self.goodEntry)]".utf8)
        storage.defaults.set(original, forKey: key)
        
        _ = FavoritesManager(defaults: storage.defaults)
        
        #expect(storage.defaults.data(forKey: key) == original)
        #expect(storage.copies(of: original) == 1)
    }
    
    /// JSON can't hold these numbers, so one such favorite used to stop every later save.
    @Test(arguments: [Double.nan, .infinity])
    func favoriteWithInvalidStartPosition_doesNotBlockSaving(position: Double) {
        let manager = FavoritesManager(defaults: storage.defaults)
        
        manager.addFavorite(.test("invalid", startPosition: position))
        manager.addFavorite(.test("later", startPosition: 3))
        
        let reloaded = FavoritesManager(defaults: storage.defaults).favorites
        #expect(reloaded.map(\.identifier) == ["later", "invalid"])
        #expect(reloaded.map(\.startPosition) == [3, 0])
    }
}
