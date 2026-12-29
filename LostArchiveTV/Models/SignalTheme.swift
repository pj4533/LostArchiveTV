import Foundation

enum SignalTheme: String, CaseIterable, Sendable {
    case television, sunset, jellyfish, flower, knot, saucer

    // Pick once for the entire process, including the initial library check.
    static let launch: Self = {
        let key = "PreviousLaunchArtwork"
        let previous = UserDefaults.app.string(forKey: key).flatMap(Self.init(rawValue:))
        let choice = pick(excluding: previous)
        UserDefaults.app.set(choice.rawValue, forKey: key)
        return choice
    }()

    static func pick(excluding previous: Self?) -> Self {
        allCases.filter { $0 != previous }.randomElement() ?? .television
    }
}
