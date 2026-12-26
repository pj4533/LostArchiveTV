//
//  ExternalRouteTests.swift
//  LostArchiveTVTests
//

import AVFoundation
import Combine
import Foundation
import os
import Testing
@testable import LATV

/// A test cannot connect an Apple TV, so it says what the outputs are.
struct ExternalRouteTests {
    private let outputs = OSAllocatedUnfairLock<[AVAudioSession.Port]>(initialState: [.builtInSpeaker])
    private let center = NotificationCenter()

    private func route() -> ExternalRoute {
        ExternalRoute(outputs: { [outputs] in outputs.withLock { $0 } }, center: center)
    }

    private func change(to ports: [AVAudioSession.Port]) {
        outputs.withLock { $0 = ports }
        center.post(name: AVAudioSession.routeChangeNotification, object: nil)
    }

    @Test func onlyAirPlay_isAnExternalRoute() {
        let route = route()
        #expect(!route.hasExternalRoute)
        for ports: [AVAudioSession.Port] in [[.headphones], [.bluetoothA2DP], [.HDMI], []] {
            change(to: ports)
            #expect(!route.hasExternalRoute, "\(ports)")
        }
        change(to: [.airPlay])
        #expect(route.hasExternalRoute)
        change(to: [.builtInSpeaker])
        #expect(!route.hasExternalRoute)
    }

    @Test func aRouteThatIsThereAlready_isSeen() {
        outputs.withLock { $0 = [.airPlay] }
        #expect(route().hasExternalRoute)
    }

    @Test func changes_areToldOnce() {
        let route = route()
        var told: [Bool] = []
        let observation = route.changes.sink { told.append($0) }
        for ports: [AVAudioSession.Port] in [[.headphones], [.airPlay], [.airPlay], [.builtInSpeaker]] { change(to: ports) }
        #expect(told == [true, false])
        observation.cancel()
    }
}
