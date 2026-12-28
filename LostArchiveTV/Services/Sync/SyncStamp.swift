//
//  SyncStamp.swift
//  LostArchiveTV
//
//  The smallest parts of what is synced. Joining them gives the same result in every order, however often it is done.
//

import Foundation

/// Names one turning on of sync on one device: 8 characters from a-z and 0-9.
typealias DeviceID = String

/// Orders two edits of one field. It is not a date: `count` is only higher than everything seen before.
struct Stamp: Codable, Hashable, Comparable {
    var count: Int
    var device: DeviceID

    static func < (left: Stamp, right: Stamp) -> Bool {
        (left.count, left.device) < (right.count, right.device)
    }
}

/// Whether something is in a list. A removal only covers the additions that it has seen.
struct Presence: Codable, Equatable {
    /// The last addition of each device that is not removed
    private(set) var added: [DeviceID: Int]
    /// The last addition of each device that was removed
    private(set) var removed: [DeviceID: Int]

    private enum CodingKeys: String, CodingKey {
        case added = "a", removed = "r"
    }

    init(added: [DeviceID: Int] = [:], removed: [DeviceID: Int] = [:]) {
        self.removed = removed
        self.added = added.filter { $0.value > removed[$0.key] ?? 0 }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(added: try container.decodeIfPresent([DeviceID: Int].self, forKey: .added) ?? [:],
                  removed: try container.decodeIfPresent([DeviceID: Int].self, forKey: .removed) ?? [:])
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if !added.isEmpty { try container.encode(added, forKey: .added) }
        if !removed.isEmpty { try container.encode(removed, forKey: .removed) }
    }

    var isPresent: Bool { !added.isEmpty }
    var isRemoved: Bool { added.isEmpty && !removed.isEmpty }
    var firstAdded: Stamp? { added.map { Stamp(count: $0.value, device: $0.key) }.min() }
    var lastRemoved: Int? { removed.values.max() }

    mutating func add(_ stamp: Stamp) {
        join(Presence(added: [stamp.device: stamp.count]))
    }

    mutating func remove() {
        join(Presence(removed: added))
    }

    mutating func join(_ other: Presence) {
        self = Presence(added: added.merging(other.added, uniquingKeysWith: max),
                        removed: removed.merging(other.removed, uniquingKeysWith: max))
    }

    /// Every count in here, for `SyncState.highestCount` and `isValid`
    var counts: [Int] { Array(added.values) + Array(removed.values) }
}

/// A value that can be edited. The later stamp wins. With equal stamps the larger value wins, so that all devices agree.
struct Field<Value: Codable & Equatable & Comparable>: Codable, Equatable {
    var value: Value
    var stamp: Stamp

    private enum CodingKeys: String, CodingKey {
        case value = "v", stamp = "s"
    }

    mutating func join(_ other: Field) {
        if (stamp, value) < (other.stamp, other.value) { self = other }
    }
}

/// Something in a list, with its details.
struct Entry<Value: Codable & Equatable & Comparable>: Codable, Equatable {
    var presence: Presence
    var field: Field<Value>

    private enum CodingKeys: String, CodingKey {
        case presence = "p", field = "f"
    }

    mutating func join(_ other: Entry) {
        presence.join(other.presence)
        field.join(other.field)
    }
}

/// Hands out stamps that are higher than everything in a state.
///
/// The clock is not trusted. It only keeps the counts from starting again when a device has lost its state.
struct Ticker {
    private(set) var count: Int
    let device: DeviceID

    init(after state: SyncState, now: Date, device: DeviceID) {
        let milliseconds = min(max(now.timeIntervalSince1970 * 1000, 0), Double(SyncState.countLimit / 2))
        count = max(state.highestCount, Int(milliseconds))
        self.device = device
    }

    mutating func next() -> Stamp {
        count += 1
        return Stamp(count: count, device: device)
    }
}
