//
//  ControlRecord.swift
//  LostArchiveTV
//

import Foundation
import Synchronization

/// Remembers when the Internet Archive last did for one item what it may refuse for another.
///
/// A service in trouble answers as if items did not exist, and a client that is blocked is refused everything. So an empty
/// answer or a refusal only counts when another item was served in the meantime, see `Proof`.
final class ControlRecord: Sendable {
    static let shared = ControlRecord()

    private struct Entry {
        /// Nil for the metadata service.
        let host: String?
        let item: String
        let time: Double
    }

    private static let lifetime = 10 * 60.0
    private static let most = 300

    private let now: @Sendable () -> Double
    private let entries = Mutex<[Entry]>([])

    init(now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) { self.now = now }

    /// The metadata service gave a complete answer about this item.
    func noteMetadata(of item: String) { note(nil, item) }

    /// This host served a file of this item.
    func noteFile(of item: String, host: String) { note(host, item) }

    func metadataTimes(besides item: String) -> [Double] { times(nil, besides: item) }

    func fileTimes(host: String, besides item: String) -> [Double] { times(host, besides: item) }

    private func note(_ host: String?, _ item: String) {
        let time = now()
        entries.withLock { entries in
            entries.removeAll { time - $0.time > Self.lifetime }
            entries.append(Entry(host: host, item: item, time: time))
            if entries.count > Self.most { entries.removeFirst(entries.count - Self.most) }
        }
    }

    private func times(_ host: String?, besides item: String) -> [Double] {
        entries.withLock { $0.filter { $0.host == host && $0.item != item }.map(\.time) }
    }
}
