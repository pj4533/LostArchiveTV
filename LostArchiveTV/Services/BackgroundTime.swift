//
//  BackgroundTime.swift
//  LostArchiveTV
//

import UIKit

/// Keeps the app running for a short while after the user leaves it, so that work they wait for can finish.
@MainActor
enum BackgroundTime {
    static func extend<Result>(_ name: String, during work: () async throws -> Result) async rethrows -> Result {
        let ending = Ending()
        ending.identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
            MainActor.assumeIsolated { ending.end() }
        }
        defer { ending.end() }
        return try await work()
    }

    /// The system ends an app that keeps a task open too long, so whoever comes first ends it.
    @MainActor
    private final class Ending {
        var identifier = UIBackgroundTaskIdentifier.invalid

        func end() {
            guard identifier != .invalid else { return }
            UIApplication.shared.endBackgroundTask(identifier)
            identifier = .invalid
        }
    }
}
