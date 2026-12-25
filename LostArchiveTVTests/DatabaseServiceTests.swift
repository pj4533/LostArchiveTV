//
//  DatabaseServiceTests.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

struct DatabaseServiceTests {
    private let database = DatabaseService.shared

    @Test
    func randomIdentifier_comesFromTheCollection_andAvoidsRecentOnes() throws {
        try database.openDatabase()
        let all = Set(try database.loadIdentifiersForCollection("avgeeks").map(\.identifier))
        #expect(try database.identifierCount(in: "avgeeks") == all.count)
        let recent = Set(all.shuffled().prefix(all.count / 2))
        for _ in 0..<50 {
            let pick = try #require(try database.randomIdentifier(in: "avgeeks", excluding: recent))
            #expect(all.contains(pick.identifier) && !recent.contains(pick.identifier) && pick.collection == "avgeeks")
        }
    }

    @Test
    func randomIdentifier_ofAnUnknownCollection_fails() throws {
        try database.openDatabase()
        #expect(throws: (any Error).self) { try database.randomIdentifier(in: "no \" such") }
    }

    /// The home feed picks videos while others are loading, so these must not disturb each other.
    @Test
    func database_canBeUsedFromManyThreads() async throws {
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<40 {
                group.addTask { try self.database.openDatabase(); return try self.database.randomIdentifier(in: "avgeeks") != nil }
            }
            for try await isFound in group { #expect(isFound) }
        }
    }
}
