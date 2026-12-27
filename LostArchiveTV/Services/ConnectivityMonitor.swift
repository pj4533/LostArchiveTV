//
//  ConnectivityMonitor.swift
//  LostArchiveTV
//

import Foundation
import Network

/// What the queue needs to know about the network.
struct NetworkConditions: Equatable, Sendable {
    var isSatisfied = true
    /// Cellular or a personal hotspot.
    var isExpensive = false
    /// Low Data Mode.
    var isConstrained = false

    /// How many videos to keep loaded ahead: all on wifi, 2 on cellular, 1 in Low Data Mode.
    func lookahead(maximum: Int) -> Int {
        if isConstrained { return min(1, maximum) }
        if isExpensive { return min(2, maximum) }
        return maximum
    }

    /// How many videos to prime, see `PlaybackQueue`. Most cost about 3 MB, so fewer where data costs money. Four were used up by
    /// four quick swipes there, and then every swipe waited.
    func primed(maximum: Int) -> Int {
        if isConstrained { return 0 }
        if isExpensive { return min(8, maximum) }
        return maximum
    }

    /// Seconds without a swipe after which the next and previous videos stop downloading. Later on wifi, where only the memory
    /// counts, because one with a player starts a little faster than one that has to get it back.
    func dwell(_ usual: Double, onWifi: Double = .infinity) -> Double {
        if isConstrained { return 0 }
        return isExpensive ? usual : onWifi
    }

    /// How many videos may load at the same time.
    func parallel(maximum: Int) -> Int {
        if isConstrained { return min(1, maximum) }
        if isExpensive { return min(4, maximum) }
        return maximum
    }

    /// Neither metered nor in Low Data Mode, such as wifi at home.
    var isGenerous: Bool { !isExpensive && !isConstrained }
}

enum ConnectivityMonitor {
    /// The current conditions, then every change, until the stream is dropped.
    static func conditions() -> AsyncStream<NetworkConditions> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            #if DEBUG
            // The simulator has the network of the Mac. See `--network` in scripts/swipetest.py.
            if let name = ProcessInfo.processInfo.environment["SIMULATED_NETWORK"] {
                continuation.yield(NetworkConditions(isExpensive: name == "cellular", isConstrained: name == "low"))
                return
            }
            #endif
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                continuation.yield(NetworkConditions(isSatisfied: path.status == .satisfied,
                                                     isExpensive: path.isExpensive,
                                                     isConstrained: path.isConstrained))
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "com.saygoodnight.LostArchiveTV.connectivity"))
        }
    }
}
