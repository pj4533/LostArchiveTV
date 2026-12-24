//
//  AppRuntime.swift
//  LostArchiveTV
//

import Foundation

/// Facts about the process the app code is running in.
enum AppRuntime {
    /// True when the app was launched only to host the unit tests.
    ///
    /// The app itself then stays idle: no feed, no network loading and no analytics.
    static let isRunningTests: Bool = {
        let environment = ProcessInfo.processInfo.environment
        return ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
            .contains { environment[$0] != nil }
    }()
}

extension UserDefaults {
    /// Where the app keeps the user's data.
    ///
    /// This is `UserDefaults.standard`, except while hosting unit tests, when it is an empty
    /// throwaway domain. Running the tests on a real phone can therefore never change what its
    /// owner has saved, even if a test forgets to pass its own `UserDefaults`.
    static let app: UserDefaults = {
        guard AppRuntime.isRunningTests else { return .standard }

        let suiteName = "com.saygoodnight.LostArchiveTV.testhost"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("Refusing to run tests against the real UserDefaults")
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }()
}
