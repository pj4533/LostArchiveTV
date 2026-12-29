//
//  KeyValueCloudStore.swift
//  LostArchiveTV
//

import Foundation

/// iCloud's key-value store. This is the only file that names it.
///
/// It does not use CloudKit: without that entitlement, asking for a container stops the app.
@MainActor
final class KeyValueCloudStore: CloudStore {
    var onChange: ((CloudChange) -> Void)?
    private let store: NSUbiquitousKeyValueStore
    private var observer: NSObjectProtocol?

    /// Nil while tests run: on a real phone the store holds the owner's data.
    init?() {
        guard !AppRuntime.isRunningTests else { return nil }
        store = .default
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: .main
        ) { [weak self] notification in
            let change = Self.change(from: notification.userInfo)
            MainActor.assumeIsolated { self?.onChange?(change) }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func values() -> [String: Data] {
        store.dictionaryRepresentation.compactMapValues { $0 as? Data }
    }

    func set(_ data: Data?, forKey key: String) {
        if let data {
            store.set(data, forKey: key)
        } else {
            store.removeObject(forKey: key)
        }
    }

    @discardableResult
    func synchronize() -> Bool {
        store.synchronize()
    }

    nonisolated static func change(from userInfo: [AnyHashable: Any]?) -> CloudChange {
        let keys = userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
        switch userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int {
        case NSUbiquitousKeyValueStoreInitialSyncChange: return .initialDownload
        case NSUbiquitousKeyValueStoreQuotaViolationChange: return .quota
        case NSUbiquitousKeyValueStoreAccountChange: return .account
        default: return .arrived(keys: keys)
        }
    }
}
