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

    private enum Place: Equatable {
        case metadata, host(String)
        /// The address of a file that leads to a server which has it.
        case permanent
    }

    /// Where the files of an item are.
    private struct Known {
        let item: String
        let direct: [URL]
        let permanent: [URL]
    }

    private struct Entry {
        let place: Place
        let item: String
        let time: Double
    }

    private static let lifetime = 10 * 60.0
    private static let most = 300

    private let now: @Sendable () -> Double
    private let entries = Mutex<[Entry]>([])
    /// The latest last. These do not grow old: whoever uses one asks the server again.
    private let known = Mutex<[Known]>([])

    init(now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) { self.now = now }

    /// The metadata service gave a complete answer about this item.
    func noteMetadata(of item: String) { note(.metadata, item) }

    /// This host served a file of this item.
    func noteFile(of item: String, host: String) { note(.host(host), item) }

    /// The permanent address of a file of this item led to the file.
    func notePermanent(of item: String) { note(.permanent, item) }

    func metadataTimes(besides item: String) -> [Double] { times(.metadata, besides: item) }

    func fileTimes(host: String, besides item: String) -> [Double] { times(.host(host), besides: item) }

    func permanentTimes(besides item: String) -> [Double] { times(.permanent, besides: item) }

    /// Remembers where the files of an item are, in case that one of these servers refuses another item.
    func noteAddresses(of item: String, _ sources: [PlaybackSource]) {
        let found = Known(item: item, direct: sources.filter(\.isDirect).compactMap(\.directURL), permanent: sources.prefix(1).map(\.downloadURL))
        known.withLock { known in
            known.removeAll { $0.item == item }
            known.append(found)
            if known.count > Self.most { known.removeFirst() }
        }
    }

    /// Files of other items on this server, first those of the items that some server gave out lately.
    func addresses(on host: String, besides item: String) -> [(item: String, url: URL)] {
        addresses(besides: item) { ($0.direct + $0.permanent).first { $0.host == host } }
    }

    func permanentAddresses(besides item: String) -> [(item: String, url: URL)] { addresses(besides: item) { $0.permanent.first } }

    private func addresses(besides item: String, _ url: (Known) -> URL?) -> [(item: String, url: URL)] {
        let served = entries.withLock { Set($0.filter { $0.place != .metadata }.map(\.item)) }
        let found = known.withLock { $0.reversed().filter { $0.item != item }.compactMap { known in url(known).map { (item: known.item, url: $0) } } }
        return found.filter { served.contains($0.item) } + found.filter { !served.contains($0.item) }
    }

    private func note(_ place: Place, _ item: String) {
        let time = now()
        entries.withLock { entries in
            entries.removeAll { time - $0.time > Self.lifetime }
            entries.append(Entry(place: place, item: item, time: time))
            if entries.count > Self.most { entries.removeFirst(entries.count - Self.most) }
        }
    }

    private func times(_ place: Place, besides item: String) -> [Double] {
        entries.withLock { $0.filter { $0.place == place && $0.item != item }.map(\.time) }
    }
}
