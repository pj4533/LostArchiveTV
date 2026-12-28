//
//  FakeCloud.swift
//  LostArchiveTVTests
//

import Foundation
#if canImport(LATV)
@testable import LATV
#endif

/// The iCloud account of one person: what the server has, and every value it ever had.
@MainActor
final class FakeAccount {
    private(set) var history: [String: [Data]] = [:]
    private(set) var values: [String: Data] = [:]

    func store(_ data: Data?, forKey key: String) {
        values[key] = data
        if let data { history[key, default: []].append(data) }
    }
}

/// The iCloud store of one device. Nothing arrives by itself: a test delivers it, in whatever order and state it likes.
@MainActor
final class FakeCloud: CloudStore {
    var onChange: ((CloudChange) -> Void)?
    private(set) var account: FakeAccount
    private var local: [String: Data] = [:]
    /// Keys that were set and have not reached the account
    private var unsent: Set<String> = []
    /// Every write that was asked for, also those that were refused
    private(set) var writes: [String] = []
    /// Called after each write, to see what a kill at that moment would leave
    var onWrite: (() -> Void)?

    /// While false, writes stay on the device until `send` is called
    var isOnline = true
    /// Writes are lost without a word
    var ignoresWrites = false
    var isAvailable = true
    var byteLimit = 1_000_000
    var keyLimit = 1024

    init(_ account: FakeAccount) {
        self.account = account
    }

    // MARK: - CloudStore

    func values() -> [String: Data] { local }

    func set(_ data: Data?, forKey key: String) {
        writes.append(key)
        guard !ignoresWrites else { return }
        var after = local
        after[key] = data
        guard after.count <= keyLimit, after.reduce(0, { $0 + $1.key.utf8.count + $1.value.count }) <= byteLimit else {
            onChange?(.quota)
            return
        }
        local = after
        unsent.insert(key)
        if isOnline { send() }
        onWrite?()
    }

    /// True whatever happens, like the real one
    @discardableResult func synchronize() -> Bool { isAvailable }

    // MARK: - What a test does to it

    /// Brings waiting writes to the account.
    func send(_ keys: Set<String>? = nil) {
        for key in unsent where keys?.contains(key) != false {
            account.store(local[key], forKey: key)
            unsent.remove(key)
        }
    }

    /// Brings values from the account, all of them or some. With an `age` they are that many versions old.
    func receive(_ keys: [String]? = nil, age: Int = 0, notice: Bool = true) {
        let wanted = (keys ?? account.values.keys.sorted()).filter { !unsent.contains($0) }
        for key in wanted {
            let versions = account.history[key] ?? []
            if age > 0, !versions.isEmpty {
                local[key] = versions[max(0, versions.count - 1 - age)]
            } else {
                local[key] = account.values[key]
            }
        }
        if notice { onChange?(.arrived(keys: wanted)) }
    }

    /// Values are gone from the device, but not from the account.
    func forget(_ keys: [String]? = nil) {
        for key in keys ?? Array(local.keys) {
            local[key] = nil
            unsent.remove(key)
        }
    }

    /// Everything on the device is replaced by what an account has, and writes that were waiting are lost.
    func download(from account: FakeAccount? = nil, reason: CloudChange = .initialDownload) {
        self.account = account ?? self.account
        local = self.account.values
        unsent = []
        onChange?(reason)
    }

    func damage(_ key: String) {
        local[key] = local[key].map { $0.prefix(1) + Data("damaged".utf8) }
    }
}
