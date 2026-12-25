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

    /// How many videos beyond those to open, so that they load quickly later. That costs about 1 MB each.
    func extraOpened(maximum: Int) -> Int {
        if isConstrained { return 0 }
        if isExpensive { return min(1, maximum) }
        return maximum
    }

    /// How many videos to prime, see `PlaybackQueue`. Most cost about 3 MB, so only where data is free.
    func primed(maximum: Int) -> Int { isGenerous ? maximum : 0 }

    /// How many videos may load at the same time.
    func parallel(maximum: Int) -> Int {
        if isConstrained { return min(1, maximum) }
        if isExpensive { return min(2, maximum) }
        return maximum
    }

    /// Neither metered nor in Low Data Mode, such as wifi at home.
    var isGenerous: Bool { !isExpensive && !isConstrained }
}

enum ConnectivityMonitor {
    /// The current conditions, then every change, until the stream is dropped.
    static func conditions() -> AsyncStream<NetworkConditions> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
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
