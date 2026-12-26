//
//  ExternalRoute.swift
//  LostArchiveTV
//

import AVFoundation
import Combine
import OSLog

/// Whether AirPlay is in use. An Apple TV cannot reach the server inside this app, so films then go to it directly where they
/// can, see `MethodRouter.Settings.hasExternalRoute`.
final class ExternalRoute: @unchecked Sendable {
    static let shared = ExternalRoute()

    private let outputs: @Sendable () -> [AVAudioSession.Port]
    private let lock = NSLock()
    private let subject = CurrentValueSubject<Bool, Never>(false)
    private var observation: AnyCancellable?

    /// - Parameter outputs: the kinds of the outputs that the sound goes to now.
    init(outputs: @escaping @Sendable () -> [AVAudioSession.Port] = { AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType) },
         center: NotificationCenter = .default) {
        self.outputs = outputs
        // Observed first, so that a change during the first look is not lost
        observation = center.publisher(for: AVAudioSession.routeChangeNotification).sink { [weak self] _ in self?.look() }
        look()
    }

    var hasExternalRoute: Bool { subject.value }

    /// Says when the answer changes, and not at once. It can say so on any thread.
    var changes: AnyPublisher<Bool, Never> { subject.dropFirst().eraseToAnyPublisher() }

    private func look() {
        lock.withLock {
            let isExternal = outputs().contains(.airPlay)
            guard isExternal != subject.value else { return }
            Logger.videoPlayback.info("External route: \(isExternal)")
            subject.send(isExternal)
        }
    }
}
