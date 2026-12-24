import Foundation
import Testing
@testable import LATV

/// A private, empty `UserDefaults` domain for one test. It is deleted when this object goes away.
///
/// Tests must never use `UserDefaults.standard`: on a real phone that holds the owner's data.
final class TestDefaults {
    let defaults: UserDefaults
    private let suiteName = "LATVTests-\(UUID().uuidString)"

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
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

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(
            Bundle(for: TestDefaults.self).url(forResource: name, withExtension: "json"),
            "Missing fixture \(name).json"
        )
        return try Data(contentsOf: url)
    }
}
