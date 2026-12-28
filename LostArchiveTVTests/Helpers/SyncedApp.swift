//
//  SyncedApp.swift
//  LostArchiveTVTests
//

import Foundation
import Testing
@testable import LATV

/// Tells before and after everything that is saved, so that a test can keep what a kill at that moment would leave.
final class WatchedDefaults: UserDefaults {
    var onSave: (() -> Void)?
    private(set) var saves: [String] = []

    override func set(_ value: Any?, forKey key: String) {
        onSave?()
        saves.append(key)
        super.set(value, forKey: key)
        onSave?()
    }
}

/// The app on one device with its real stores and its real sync, and with a stand-in for iCloud.
@MainActor
final class SyncedApp {
    /// Everything that survives a kill
    struct Disk {
        var presets: Data?
        var favorites: Data?
        var flags: [String: Bool]
        var files: [String: Data]
        var cloud: [String: Data]
    }

    let kind: String
    let account: FakeAccount
    let cloud: FakeCloud
    let defaults: WatchedDefaults
    let folder: URL
    let timing: ICloudSync.Timing
    var vendor: String?
    var isUnlocked = true
    var now = syncTestDate
    private(set) var cloudsMade = 0

    private(set) var preferences: HomeFeedPreferences
    private(set) var presets: PresetManager
    private(set) var favorites: FavoritesManager
    private(set) var sync: ICloudSync

    /// Quick enough for tests, except what a test wants to wait for
    nonisolated static let quick = ICloudSync.Timing(quiet: 0.05, longestQuiet: 0.2, writeGap: 0, look: 0.15, lookQuiet: 0.02, foreign: 0.1, activation: 0.01)

    init(_ kind: String, _ lists: SyncLists = .nothing, account: FakeAccount, timing: ICloudSync.Timing = SyncedApp.quick) throws {
        self.kind = kind
        self.account = account
        self.timing = timing
        vendor = "vendor-\(kind)-\(UUID().uuidString)"
        cloud = FakeCloud(account)
        _ = try TestDefaults.scratch()
        defaults = try #require(WatchedDefaults(suiteName: "LATVTests-\(UUID().uuidString)"))
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SyncedApp-\(UUID().uuidString)")
        if !lists.presets.isEmpty { defaults.set(try JSONEncoder().encode(lists.presets), forKey: HomeFeedPreferences.presetsKey) }
        if !lists.favorites.isEmpty { defaults.set(try JSONEncoder().encode(lists.favorites), forKey: FavoritesManager.favoritesKey) }
        (preferences, presets, favorites) = Self.stores(defaults)
        // Replaced at once: the real one needs `self`
        sync = ICloudSync(cloud: { nil }, files: SyncFiles(folder: folder), preferences: preferences, presets: presets, favorites: favorites,
                          vendor: { nil }, kind: kind)
        launch()
    }

    /// The app after a kill at that moment, with the same account
    convenience init(_ kind: String, _ disk: Disk, account: FakeAccount, vendor: String?) throws {
        try self.init(kind, account: account)
        self.vendor = vendor
        defaults.set(disk.presets, forKey: HomeFeedPreferences.presetsKey)
        defaults.set(disk.favorites, forKey: FavoritesManager.favoritesKey)
        for (key, value) in disk.flags { defaults.set(value, forKey: key) }
        for (name, data) in disk.files {
            let file = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        for (key, value) in disk.cloud { cloud.set(value, forKey: key) }
        launch()
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private static func stores(_ defaults: UserDefaults) -> (HomeFeedPreferences, PresetManager, FavoritesManager) {
        let preferences = HomeFeedPreferences(defaults: defaults)
        return (preferences, PresetManager(preferences: preferences), FavoritesManager(defaults: defaults))
    }

    /// Starts the app again. Everything that was only in memory is gone.
    func launch() {
        (preferences, presets, favorites) = Self.stores(defaults)
        sync = ICloudSync(
            cloud: { [weak self] in
                self?.cloudsMade += 1
                return self?.cloud
            },
            files: SyncFiles(folder: folder), preferences: preferences, presets: presets, favorites: favorites,
            vendor: { [weak self] in self?.vendor }, kind: kind, prefix: syncTestPrefix, timing: timing,
            now: { [weak self] in self?.now ?? syncTestDate }, isProtectedDataAvailable: { [weak self] in self?.isUnlocked ?? false }
        )
    }

    var disk: Disk {
        let flags = [HomeFeedPreferences.hasAddedALFPresetKey, HomeFeedPreferences.useDefaultKey, HomeFeedPreferences.hasMigratedLegacyIdentifiersKey]
            .filter { defaults.object(forKey: $0) != nil }
            .map { ($0, defaults.bool(forKey: $0)) }
        let names = (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String]) ?? []
        let files = names.compactMap { name in (try? Data(contentsOf: folder.appendingPathComponent(name))).map { (name, $0) } }
        return Disk(presets: preferences.storedPresets, favorites: favorites.storedData, flags: Dictionary(uniqueKeysWithValues: flags),
                    files: Dictionary(uniqueKeysWithValues: files), cloud: cloud.values())
    }

    // MARK: - What the user does

    var lists: SyncLists { sync.lists }

    func heart(_ identifier: String) {
        favorites.addFavorite(.test(identifier))
    }

    func unheart(_ identifier: String) {
        guard let video = favorites.favorites.first(where: { $0.identifier == identifier }) else { return }
        favorites.removeFavorite(video)
    }

    /// Turns sync on and waits until something is asked or done.
    func turnOn(sourceLocation: SourceLocation = #_sourceLocation) async {
        sync.turnOn()
        await settle(sourceLocation: sourceLocation)
    }

    func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("The look into iCloud ends", sourceLocation: sourceLocation) {
            if case .looking = self.sync.offer { false } else { true }
        }
    }

    /// Turns sync on with nothing in iCloud.
    func startAlone() async throws {
        await turnOn()
        try #require(asks == .nothingFound)
        sync.startWithThisDevice()
        try #require(sync.status == .on)
    }

    /// Turns sync on and answers.
    func join(_ choice: SyncChoice = .merge) async throws {
        cloud.receive()
        await turnOn()
        if let preview { sync.choose(choice, basis: preview.basis) }
        try #require(sync.status == .on)
    }

    func receiveAndCycle(_ trigger: SyncTrigger = .user) {
        cloud.receive(notice: false)
        sync.cycle(trigger)
    }

    // MARK: - What the user sees

    enum Asks: Equatable { case nothing, looking, nothingFound, question, incomplete, failed(ICloudSync.Failure) }

    var asks: Asks {
        switch sync.offer {
        case nil: .nothing
        case .looking: .looking
        case .nothingFound: .nothingFound
        case .ask(let preview): preview.isIncomplete ? .incomplete : .question
        case .failed(let failure): .failed(failure)
        }
    }

    var preview: SyncPreview? {
        if case .ask(let preview) = sync.offer { return preview }
        return nil
    }

    var memory: SyncMemory? { try? SyncFiles(folder: folder).loadMemory().get() }
    var copies: [SyncCopy] { SyncFiles(folder: folder).copies() }
}

/// Lets all apps of one account hear of each other until nothing moves any more.
@MainActor
func exchange(_ apps: SyncedApp..., rounds: Int = 3) {
    for _ in 0..<rounds { apps.forEach { $0.receiveAndCycle() } }
}
