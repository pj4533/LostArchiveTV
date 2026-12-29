/// Owned by the root window, independent of player replacement and Settings.
enum FirstSignalPhase {
    case waiting, revealing, finished

    // The player publishes a new session only after resolving a playable visit.
    // Appending visits, wrapping, retries and swipes retain that session ID.
    mutating func searchChanged(active: Bool, ready: Bool, hasPicture: Bool) {
        self = active ? .waiting : .finished
        update(ready: ready, hasPicture: hasPicture)
    }

    func isVisible(hasError: Bool) -> Bool {
        self != .finished && !hasError
    }

    mutating func update(ready: Bool, hasPicture: Bool) {
        // A completed player can also be marked ready, even with no frame.
        guard self == .waiting, ready, hasPicture else { return }
        self = .revealing
    }
}
