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
