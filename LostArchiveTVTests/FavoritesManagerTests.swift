//
//  FavoritesManagerTests.swift
//  LostArchiveTVTests
//
//  Created by Claude on 5/2/25.
//

import Testing
@testable import LATV

@MainActor
struct FavoritesManagerTests {
    private let storage: TestDefaults
    
    init() throws {
        storage = try TestDefaults()
    }
    
    @Test
    func addFavorite_storesVideoWithTimestamp() {
        // Arrange
        let favoritesManager = FavoritesManager(defaults: storage.defaults)
        let video = CachedVideo.test("test123")
        
        // Act
        favoritesManager.addFavorite(video)
        
        // Assert
        #expect(favoritesManager.totalFavorites == 1)
        #expect(favoritesManager.isFavorite(video))
        #expect(favoritesManager.isFavoriteIdentifier("test123"))
        
        let addedVideo = favoritesManager.getFavorites().first
        #expect(addedVideo?.identifier == "test123")
        #expect(addedVideo?.addedToFavoritesAt != nil)
    }
    
    @Test
    func removeFavorite_removesVideoFromFavorites() {
        // Arrange
        let favoritesManager = FavoritesManager(defaults: storage.defaults)
        
        let video = CachedVideo.test("test123")
        favoritesManager.addFavorite(video)
        
        // Initial state verification
        #expect(favoritesManager.totalFavorites == 1)
        
        // Act
        favoritesManager.removeFavorite(video)
        
        // Assert
        #expect(favoritesManager.totalFavorites == 0)
        #expect(!favoritesManager.isFavorite(video))
        #expect(!favoritesManager.isFavoriteIdentifier("test123"))
        
        let retrievedFavorites = favoritesManager.getFavorites()
        #expect(retrievedFavorites.isEmpty)
    }
    
    @Test
    func toggleFavorite_addsWhenNotPresent() {
        // Arrange
        let favoritesManager = FavoritesManager(defaults: storage.defaults)
        
        let video = CachedVideo.test("test123")
        
        // Initial state verification
        #expect(!favoritesManager.isFavorite(video))
        
        // Act
        favoritesManager.toggleFavorite(video)
        
        // Assert
        #expect(favoritesManager.isFavorite(video))
    }
    
    @Test
    func toggleFavorite_removesWhenPresent() {
        // Arrange
        let favoritesManager = FavoritesManager(defaults: storage.defaults)
        
        let video = CachedVideo.test("test123")
        favoritesManager.addFavorite(video)
        
        // Initial state verification
        #expect(favoritesManager.isFavorite(video))
        
        // Act
        favoritesManager.toggleFavorite(video)
        
        // Assert
        #expect(!favoritesManager.isFavorite(video))
    }
    
    @Test
    func getFavorites_withPagination_returnsCorrectResults() {
        // Arrange
        let favoritesManager = FavoritesManager(defaults: storage.defaults)
        
        // Add 25 videos
        for i in 1...25 {
            let video = CachedVideo.test("test\(i)")
            favoritesManager.addFavorite(video)
        }
        
        // Initial state verification
        #expect(favoritesManager.totalFavorites == 25)
        
        // Act
        let firstPage = favoritesManager.getFavorites(page: 0, pageSize: 10)
        let secondPage = favoritesManager.getFavorites(page: 1, pageSize: 10)
        let thirdPage = favoritesManager.getFavorites(page: 2, pageSize: 10)
        
        // Assert
        #expect(firstPage.count == 10)
        #expect(secondPage.count == 10)
        #expect(thirdPage.count == 5)
        
        // Check that favorites are added at the beginning (newest first)
        // So test25 should be first, then test24, etc.
        #expect(firstPage[0].identifier == "test25")
        #expect(firstPage[9].identifier == "test16")
        #expect(secondPage[0].identifier == "test15")
        #expect(thirdPage[4].identifier == "test1")
    }
    
    @Test
    func hasMoreFavorites_returnsCorrectResult() {
        // Arrange
        let favoritesManager = FavoritesManager(defaults: storage.defaults)
        
        // Add 15 videos
        for i in 1...15 {
            let video = CachedVideo.test("test\(i)")
            favoritesManager.addFavorite(video)
        }
        
        // Act & Assert
        #expect(favoritesManager.hasMoreFavorites(currentCount: 0))
        #expect(favoritesManager.hasMoreFavorites(currentCount: 10))
        // Videos are added in reverse order, so when we reach the totalFavorites, 
        // hasMoreFavorites should return false
        #expect(!favoritesManager.hasMoreFavorites(currentCount: favoritesManager.totalFavorites))
    }
}
