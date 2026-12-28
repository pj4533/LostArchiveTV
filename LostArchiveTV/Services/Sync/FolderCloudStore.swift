//
//  FolderCloudStore.swift
//  LostArchiveTV
//

#if DEBUG
import Foundation

/// Stands in for iCloud when sync is checked on screen: a folder on the Mac that several simulators share. Each value is a file.
/// What one device writes, the others see within a second. Deleting files by hand shows what happens when parts are missing.
///
/// Not in release builds.
@MainActor
final class FolderCloudStore: CloudStore {
    static let argument = "-SyncFolder"

    /// The folder after `-SyncFolder`, for launches like `simctl launch <device> <app> -SyncFolder /path/on/the/mac`
    static func folder(in arguments: [String]) -> URL? {
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }

    var onChange: ((CloudChange) -> Void)?
    private let folder: URL
    private var known: [String: Data] = [:]
    private var watch: Task<Void, Never>?

    init(folder: URL, interval: Duration = .seconds(1)) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        known = values()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                self?.look()
            }
        }
    }

    deinit { watch?.cancel() }

    func values() -> [String: Data] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.reduce(into: [:]) { values, file in
            // Files that are being written have a dot in front
            guard !file.lastPathComponent.hasPrefix(".") else { return }
            values[file.lastPathComponent] = try? Data(contentsOf: file)
        }
    }

    func set(_ data: Data?, forKey key: String) {
        let file = folder.appendingPathComponent(key)
        if let data { try? data.write(to: file, options: .atomic) } else { try? FileManager.default.removeItem(at: file) }
        known[key] = data
    }

    @discardableResult
    func synchronize() -> Bool { FileManager.default.fileExists(atPath: folder.path) }

    private func look() {
        let values = values()
        let keys = Set(values.keys).union(known.keys).filter { values[$0] != known[$0] }
        known = values
        if !keys.isEmpty { onChange?(.arrived(keys: keys.sorted())) }
    }
}
#endif
