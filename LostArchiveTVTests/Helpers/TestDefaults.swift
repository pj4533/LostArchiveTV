import Foundation
import Testing
@testable import LATV

/// A private, empty `UserDefaults` domain for one test. It is deleted when this object goes away.
///
/// Tests must never use `UserDefaults.standard`: on a real phone that holds the owner's data.
final class TestDefaults {
    let defaults: UserDefaults
    private let suiteName = "\(TestDefaults.prefix)\(UUID().uuidString)"
    private static let prefix = "LATVTests-"

    /// The system leaves an empty file behind for each deleted domain. Removes those of earlier runs, once.
    private static let removeLeftovers: Void = {
        let files = FileManager.default
        guard let library = files.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let preferences = library.appendingPathComponent("Preferences")
        let names = (try? files.contentsOfDirectory(atPath: preferences.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            try? files.removeItem(at: preferences.appendingPathComponent(name))
        }
    }()

    init() throws {
        Self.removeLeftovers
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }

    /// A domain for objects that outlive the function that makes them. The next test run deletes it.
    static func scratch() throws -> UserDefaults {
        removeLeftovers
        return try #require(UserDefaults(suiteName: "\(prefix)\(UUID().uuidString)"))
    }

    /// How many times this exact value is stored, under any key, alone or inside an array.
    func copies(of value: Any) -> Int {
        let stored = defaults.persistentDomain(forName: suiteName) ?? [:]
        return stored.values
            .flatMap { ($0 as? [Any]) ?? [$0] }
            .filter { ($0 as? NSObject) == (value as? NSObject) }
            .count
    }

    /// Stores a fixture file exactly as it is, the way an earlier version of the app left it.
    func store(fixture name: String, forKey key: String) throws {
        defaults.set(try Fixture.data(name), forKey: key)
    }
}

extension FavoritesManager {
    /// Favorites in a place of their own, so that no other test sees them.
    static func isolated() throws -> FavoritesManager { FavoritesManager(defaults: try TestDefaults.scratch()) }
}

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(
            Bundle(for: TestDefaults.self).url(forResource: name, withExtension: "json"),
            "Missing fixture \(name).json"
        )
        return try Data(contentsOf: url)
    }
}
