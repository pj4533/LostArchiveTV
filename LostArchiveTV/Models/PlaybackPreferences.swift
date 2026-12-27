import Foundation

struct PlaybackPreferences {
    static let shared = PlaybackPreferences(defaults: .app)

    // Keys for storing the settings
    private static let startAtBeginningKey = "AlwaysStartVideosAtBeginning"
    private static let showBufferIndicatorsKey = "ShowBufferIndicators"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    // Check if we should always start videos at the beginning
    var alwaysStartAtBeginning: Bool {
        get { defaults.bool(forKey: Self.startAtBeginningKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.startAtBeginningKey) }
    }

    // Check if we should show buffer indicators
    var showBufferIndicators: Bool {
        get { defaults.bool(forKey: Self.showBufferIndicatorsKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.showBufferIndicatorsKey) }
    }
}
